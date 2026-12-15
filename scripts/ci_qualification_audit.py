"""Offline qualification checks. No GitHub calls, publishing or telemetry.

compare COLD WARM takes two directories containing CI's verified.json,
qualification.json (mode, toolchain_hash, target) and bin/{orb-locald,sandboxed-mcp}.
Compare actual bytes by relative name, ignoring archive order, mtimes and run IDs.
This verifies offline evidence consistency across the supplied build receipts.
It cannot establish producer identity or prove how the builds ran.

probe COLD ARCHIVE --producer SCOPE --consumer SCOPE checks a ZIP of the
desktop cache directory plus identity.json (tree_hash, toolchain_hash).
Supply pr/master scopes from the workflow. A miss requires a cold build.

economics JOBS.json ... reads Actions jobs responses only with explicit opt-in.
Percentiles use nearest ranks. Optional per-job annotations: cache_hit (boolean), runner_class and
usd_per_hour (estimated compute rate). Missing measurements stay unknown.
"""
import argparse
import contextlib
from collections import defaultdict
from datetime import datetime
import json
import math
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import zipfile
import zlib

if __package__:
    from . import ci_desktop_cache as cache, ci_plan
else:
    import ci_desktop_cache as cache
    import ci_plan


def evidence(root, mode):
    receipt = json.loads((root / "verified.json").read_text())
    info = json.loads((root / "qualification.json").read_text())
    if (not ci_plan.valid_receipt(receipt, "ci", "Th0rgal/orb") or
            "orb-desktop-shell" not in receipt["jobs"] or receipt.get("desktop_run_id") != receipt["run_id"]):
        raise ValueError("invalid CI receipt")
    if (not isinstance(info, dict) or info.get("mode") != mode or
            not isinstance(info.get("toolchain_hash"), str) or
            not re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", info["toolchain_hash"]) or
            not isinstance(info.get("target"), str) or not info["target"].strip()):
        raise ValueError("invalid qualification identity")
    directory = root / "bin"
    if directory.is_symlink() or set(p.name for p in directory.iterdir()) != set(cache.BINS):
        raise ValueError("unexpected binary inventory")
    for name in cache.BINS:
        path = directory / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size or not os.access(path, os.X_OK):
            raise ValueError(f"invalid executable {name}")
    inputs = {k: receipt[k] for k in ("tree_hash", "orb_build_hash", "domain_hashes", "desktop_build_hash")}
    outputs = cache.metadata(directory, receipt["desktop_build_hash"], info["target"])
    return ((receipt["run_id"], receipt["run_attempt"]),
            dict(inputs, jobs=sorted(receipt["jobs"]), unaffected=sorted(receipt["unaffected"]),
                 toolchain_hash=info["toolchain_hash"], outputs=outputs,
                 sizes={name: (directory / name).stat().st_size for name in cache.BINS}))


def compare(cold, warm):
    first, expected = evidence(cold, "cold")
    second, actual = evidence(warm, "warm")
    if first == second:
        raise ValueError("expected independent runs")
    for key in expected:
        if expected[key] != actual[key]:
            raise ValueError(f"cold/warm mismatch in {key}")
    return expected


def restore_candidate(archive, dest, expected, *, producer, consumer):
    """Audit an archived desktop pair against cold evidence in a scratch directory.

    Scopes come from the caller's trusted workflow context, never the archive.
    A miss leaves the destination untouched for a normal cold build.
    """
    if (producer, consumer) not in {("master", "master"), ("master", "pr"), ("pr", "pr")}:
        return False
    names = {*cache.BINS, cache.MANIFEST, "identity.json"}
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp)
        try:
            with zipfile.ZipFile(archive) as source:
                if sorted(source.namelist()) != sorted(names):
                    return False
                identity = {k: expected[k] for k in ("tree_hash", "toolchain_hash")}
                if source.getinfo("identity.json").file_size > 4096 or json.loads(source.read("identity.json")) != identity:
                    return False
                if source.getinfo(cache.MANIFEST).file_size > 4096:
                    return False
                if any(source.getinfo(name).file_size != expected["sizes"][name] for name in cache.BINS):
                    return False
                for name in (*cache.BINS, cache.MANIFEST):
                    with source.open(name) as src, (stage / name).open("wb") as out:
                        shutil.copyfileobj(src, out)
            outputs = expected["outputs"]
            if cache.metadata(stage, expected["desktop_build_hash"], outputs["target"]) != outputs:
                return False
        except (OSError, ValueError, RuntimeError, EOFError, zipfile.BadZipFile, zlib.error, RecursionError):
            return False
        return cache.restore(stage, dest, expected["desktop_build_hash"], outputs["target"])


def percentiles(values):
    ordered = sorted(values)
    return {f"p{p}": ordered[math.ceil(p * len(ordered) / 100) - 1] for p in (50, 95, 99)}


def summarize(jobs):
    groups = defaultdict(list)
    for job in jobs:
        if job.get("conclusion") == "skipped" or not all(job.get(k) for k in ("created_at", "started_at", "completed_at")):
            continue
        created, started, ended = (datetime.fromisoformat(job[k]) for k in ("created_at", "started_at", "completed_at"))
        if not created <= started <= ended:
            raise ValueError("invalid job chronology")
        runner = job.get("runner_class") or ",".join(sorted(job.get("labels") or [])) or "unknown"
        groups[runner].append((job, (started - created).total_seconds(), (ended - started).total_seconds()))

    report = {}
    for runner, rows in groups.items():
        seconds = [duration for _, _, duration in rows]
        hits = [j["cache_hit"] for j, _, _ in rows if isinstance(j.get("cache_hit"), bool)]
        rates = [j.get("usd_per_hour") for j, _, _ in rows]
        if any(r is not None and (type(r) not in (int, float) or not math.isfinite(r) or r < 0) for r in rates):
            raise ValueError("invalid compute rate")
        report[runner] = {
            "jobs": len(rows),
            "queue_seconds": percentiles([q for _, q, _ in rows]),
            "execution_seconds": percentiles(seconds),
            "cache_samples": len(hits),
            "cache_hit_rate": sum(hits) / len(hits) if hits else None,
            "cancelled_waste_seconds": sum(s for j, _, s in rows if j.get("conclusion") == "cancelled"),
            "runner_minutes": sum(seconds) / 60,
            "estimated_compute_usd": None if None in rates else sum(r * s for r, s in zip(rates, seconds)) / 3600,
        }
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    pair = commands.add_parser("compare")
    pair.add_argument("cold", type=Path)
    pair.add_argument("warm", type=Path)
    probe = commands.add_parser("probe")
    probe.add_argument("cold", type=Path)
    probe.add_argument("archive", type=Path)
    for role in ("producer", "consumer"):
        probe.add_argument(f"--{role}", required=True, choices=["pr", "master"])
    stats = commands.add_parser("economics")
    stats.add_argument("snapshots", type=Path, nargs="+")
    stats.add_argument("--enable-diagnostics", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.command == "compare":
            result = compare(args.cold, args.warm)
        elif args.command == "probe":
            _, expected = evidence(args.cold, "cold")
            with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(sys.stderr):
                hit = restore_candidate(args.archive, Path(tmp), expected,
                                        producer=args.producer, consumer=args.consumer)
            result = {"usable": hit, "cold_build_required": not hit}
        elif args.enable_diagnostics or os.getenv("ORB_CI_OPT_IN_ECONOMICS") == "1":
            result = summarize(job for path in args.snapshots for job in json.loads(path.read_text())["jobs"])
        else:
            return
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
