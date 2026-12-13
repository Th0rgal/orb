#!/usr/bin/env python3
"""Time CI setup phases and prove which Lean compile actions the caches served.

In a job (state in $RUNNER_TEMP/orb-ci-timing):

  begin PHASE                      remember the start time
  end PHASE [--cache C] [--bytes-path P]... [--bytes N]
                                   append one JSON line to phases.jsonl:
                                   job, run, phase, seconds, bytes, cache
  summary [--title T]              write the rows not yet reported to
                                   $GITHUB_STEP_SUMMARY as a table
  consumer --build-log F [--pull-json F] [--bin-dir D]
                                   per package and binary: modules served by
                                   cas.lean.ci, by the local CAS/.lake, rebuilt

Offline, on a downloaded job log (`gh api .../actions/jobs/<id>/logs`):

  from-log LOG [--jobs-json F]     the same phase rows and consumer table,
                                   from the runner's per-step duration markers

docs/ci/latency.md records what these numbers showed.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import sys
import time
from pathlib import Path

# Setup sub-steps, by display name prefix, as the runner logs them.
PHASES = [
    ("Install pinned Lean", "lean-toolchain"),
    ("Restore cached turbo-lean release binary", "turbo-lean-restore"),
    ("Verify or build pinned turbo-lean release binary", "turbo-lean-build"),
    ("Configure validated native object cache", "ccache-install"),
    ("Restore native C compiler cache", "ccache-restore"),
    ("Restore and save native C compiler cache", "ccache-restore"),
    ("Restore Lean CAS and Lake artifacts", "lean-cas-restore"),
    ("Restore and save Lean CAS and Lake artifacts", "lean-cas-restore"),
]

TS = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ")
CONE = re.compile(
    r"\[turbo-lean\] BUILT TARGET CONE (\S+) \((\d+) modules: (\d+) reused, (\d+) cached, (\d+) compiled in (\d+) ms\)"
)
MODULE_BUILDER = re.compile(r"\[turbo-lean\]\[profile\] module_builder: .*\bcompiled=(\d+) cached=(\d+)\)")
BUILT_CACHED = re.compile(r"\[turbo-lean\] BUILT & CACHED (\S+) \(")
FALLBACK = re.compile(r"WARNING: turbo-lean build failed in (\S+) \(exit")
LAKE_BUILT = re.compile(r"\[\d+/\d+\] Built ")
LAKE_DONE = re.compile(r"Build completed successfully \((\d+) jobs\)")


def state_dir() -> Path:
    d = Path(os.environ.get("RUNNER_TEMP") or "/tmp") / "orb-ci-timing"
    d.mkdir(parents=True, exist_ok=True)
    return d


def tree_bytes(patterns: list[str]) -> int:
    total = 0
    for pattern in patterns:
        for root in glob.glob(os.path.expanduser(pattern), recursive=True):
            if os.path.isfile(root):
                total += os.lstat(root).st_size
                continue
            for dirpath, _, files in os.walk(root):
                for name in files:
                    try:
                        total += os.lstat(os.path.join(dirpath, name)).st_size
                    except OSError:
                        pass
    return total


def row(phase: str, seconds: float, nbytes: int | None, cache: str | None) -> dict:
    return {
        "job": os.environ.get("GITHUB_JOB", ""),
        "run_id": os.environ.get("GITHUB_RUN_ID", ""),
        "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT", ""),
        "runner": os.environ.get("RUNNER_NAME", ""),
        "phase": phase,
        "seconds": round(seconds, 1),
        "bytes": nbytes,
        "cache": cache or None,
    }


def cmd_begin(args) -> None:
    (state_dir() / f"{args.phase}.start").write_text(repr(time.time()))


def cmd_end(args) -> None:
    start_file = state_dir() / f"{args.phase}.start"
    try:
        seconds = time.time() - float(start_file.read_text())
    except (OSError, ValueError):
        print(f"ci_phase_timing: no begin for {args.phase}", file=sys.stderr)
        return
    start_file.unlink()
    nbytes = args.bytes if args.bytes is not None else (tree_bytes(args.bytes_path) if args.bytes_path else None)
    cache = {"true": "hit", "false": "miss"}.get(args.cache or "", args.cache)
    if cache == "" or cache == "-":
        cache = None
    with (state_dir() / "phases.jsonl").open("a") as f:
        f.write(json.dumps(row(args.phase, seconds, nbytes, cache)) + "\n")


def human(n: int | None) -> str:
    if n is None:
        return ""
    for unit in ("B", "KiB", "MiB", "GiB"):
        if n < 1024 or unit == "GiB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024
    return ""


def phase_table(rows: list[dict]) -> str:
    lines = ["| Phase | Seconds | Bytes | Cache |", "| --- | ---: | ---: | --- |"]
    for r in rows:
        lines.append(f"| `{r['phase']}` | {r['seconds']:.1f} | {human(r['bytes'])} | {r['cache'] or ''} |")
    # Packages and suites can overlap inside build. Without its duration the total is unknown.
    outer = [r for r in rows if not r["phase"].startswith(("package-", "suite-"))]
    if len(outer) == len(rows) or any(r["phase"] == "build" for r in outer):
        lines.append(f"| **total** | **{sum(r['seconds'] for r in outer):.1f}** | | |")
    return "\n".join(lines)


def write_summary(text: str) -> None:
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as f:
            f.write(text + "\n\n")
    print(text)


def cmd_summary(args) -> None:
    d = state_dir()
    jsonl = d / "phases.jsonl"
    rows = [json.loads(l) for l in jsonl.read_text().splitlines() if l.strip()] if jsonl.exists() else []
    done_file = d / "reported"
    done = int(done_file.read_text() or 0) if done_file.exists() else 0
    if len(rows) > done:
        write_summary(f"### {args.title}\n\n{phase_table(rows[done:])}")
        done_file.write_text(str(len(rows)))


def parse_build(lines) -> list[dict]:
    """One entry per package build, in log order."""
    pkgs: list[dict] = []
    last_mb = None
    lake: dict | None = None
    for raw in lines:
        line = TS.sub("", raw.rstrip("\n"))
        if lake is not None:
            if LAKE_BUILT.search(line):
                lake["compiled"] += 1
                continue
            m = LAKE_DONE.search(line)
            if m:
                lake["total"] = int(m.group(1))
                lake["local"] = lake["total"] - lake["compiled"]
                pkgs.append(lake)
                lake = None
            continue
        m = CONE.search(line)
        if m:
            name, total, reused, cached, compiled, _ = m.groups()
            pkgs.append({"package": name, "engine": "turbo-lean", "total": int(total),
                         "cas": int(cached), "local": int(reused), "compiled": int(compiled)})
            continue
        m = MODULE_BUILDER.search(line)
        if m:
            last_mb = (int(m.group(1)), int(m.group(2)))
            continue
        m = BUILT_CACHED.search(line)
        if m and last_mb:
            compiled, cached = last_mb
            pkgs.append({"package": m.group(1), "engine": "turbo-lean", "total": compiled + cached,
                         "cas": cached, "local": 0, "compiled": compiled})
            last_mb = None
            continue
        m = FALLBACK.search(line)
        if m:
            # Lake prints only the jobs it ran; the rest replayed from .lake.
            lake = {"package": m.group(1), "engine": "lake fallback", "total": 0,
                    "cas": 0, "local": 0, "compiled": 0}
    return pkgs


def binaries_by_package(bin_dir: str | None) -> dict[str, list[str]]:
    out: dict[str, list[str]] = {}
    if not bin_dir or not os.path.isdir(bin_dir):
        return out
    for name in sorted(os.listdir(bin_dir)):
        for built in glob.glob(f"lean/*/.lake/build/bin/{name}"):
            out.setdefault(built.split("/")[1], []).append(name)
            break
    return out


def consumer_report(pkgs: list[dict], pull: dict | None, fresh_cas: bool | None, bins: dict) -> str:
    cas = (pull or {}).get("cas") or {}
    if pull is None:
        source = "no cas.lean.ci pull ran; `cached` modules came from the local CAS"
    elif fresh_cas:
        source = ("the pull ran into an empty CAS, so every `cached` module was served by cas.lean.ci "
                  f"({cas.get('selected_modules', pull.get('modules_materialized', 0))} modules selected, "
                  f"{cas.get('downloaded_blobs', pull.get('imported_blobs', 0))} blobs downloaded)")
    else:
        source = ("the pull added to a CAS restored from actions/cache, so `cached` is an upper bound on what "
                  f"cas.lean.ci served ({cas.get('selected_modules', pull.get('modules_materialized', 0))} modules "
                  f"selected, {cas.get('downloaded_blobs', pull.get('imported_blobs', 0))} blobs downloaded)")
    lines = [
        "### Consumer build: compile actions served vs rebuilt",
        "",
        f"Source: {source}. Actions are turbo-lean modules, or Lake jobs for a package that fell back to Lake. "
        "`Local` = up to date in a restored `.lake` tree (turbo-lean `reused`, Lake jobs it did not print as built).",
        "",
        "| Package | Binaries | Engine | Actions | Cached (CAS) | Local | Rebuilt |",
        "| --- | --- | --- | ---: | ---: | ---: | ---: |",
    ]
    totals = [0, 0, 0, 0]
    for p in pkgs:
        b = ", ".join(f"`{x}`" for x in bins.get(p["package"], [])) or "—"
        lines.append(f"| {p['package']} | {b} | {p['engine']} | {p['total']} | {p['cas']} | {p['local']} | {p['compiled']} |")
        for i, k in enumerate(("total", "cas", "local", "compiled")):
            totals[i] += p[k]
    lines.append(f"| **all** | | | **{totals[0]}** | **{totals[1]}** | **{totals[2]}** | **{totals[3]}** |")
    if pull is not None and pull.get("status") == "failed":
        lines[2] = (f"Source: the cas.lean.ci pull failed ({pull.get('error') or 'see its step log'}), so `cached` "
                    "modules came from the local CAS. " + lines[2].split(". ", 1)[1])
    return "\n".join(lines)


def cmd_consumer(args) -> None:
    pull = None
    if args.pull_json and os.path.exists(args.pull_json):
        try:
            pull = json.loads(Path(args.pull_json).read_text())
        except json.JSONDecodeError:
            pull = {"status": "failed", "error": "no JSON report"}
    fresh = (state_dir() / "cas-pull.fresh").exists()
    with open(args.build_log, errors="replace") as f:
        pkgs = parse_build(f)
    report = consumer_report(pkgs, pull, fresh, binaries_by_package(args.bin_dir))
    write_summary(report)
    with (state_dir() / "consumer.jsonl").open("a") as f:
        for p in pkgs:
            f.write(json.dumps({**row("consumer", 0, None, None), **p, "pull": bool(pull), "fresh_cas": fresh}) + "\n")


def cmd_mark_fresh(args) -> None:
    """Before a pull: note whether TURBO_LEAN_HOME holds no blobs yet."""
    home = os.environ.get("TURBO_LEAN_HOME", "")
    if not home or tree_bytes([os.path.join(home, "blobs")]) == 0:
        (state_dir() / "cas-pull.fresh").write_text("1")


START = re.compile(r"##\[start-action display=(.*?);id=([^\]]*)")
END = re.compile(r"##\[end-action id=.*?;outcome=(\w+);.*duration_ms=(\d+)")
CACHE_SIZE = re.compile(r"Cache Size: ~\d+ MB \((\d+) B\)")


def cmd_from_log(args) -> None:
    text = Path(args.log).read_text(errors="replace").splitlines()
    rows: list[dict] = []
    current = None
    size = None
    for raw in text:
        line = TS.sub("", raw)
        m = START.search(line)
        if m:
            current = next((p for prefix, p in PHASES if m.group(1).startswith(prefix)), None)
            if current is None and "install.sh" in m.group(1):
                current = "cache-client-install"
            # Post steps (cache saves) run under a generated `__<uuid>.` id.
            if current and re.match(r"__[0-9a-f]{8}-", m.group(2)):
                current = current.replace("-restore", "") + "-save"
            size, cache = None, None
            continue
        m = CACHE_SIZE.search(line)
        if m and current:
            size = int(m.group(1))
        if current and "Cache hit for restore-key" in line:
            cache = "partial"
        elif current and "Cache hit for:" in line:
            cache = "hit"
        elif current and "Cache not found" in line:
            cache = "miss"
        m = END.search(line)
        if m and current:
            if m.group(1) != "skipped":
                if cache is None and current.endswith("-restore"):
                    cache = "miss"
                rows.append({"phase": current, "seconds": int(m.group(2)) / 1000, "bytes": size, "cache": cache})
            current = None
    if args.jobs_json:
        job = json.loads(Path(args.jobs_json).read_text())
        from datetime import datetime
        for step in job.get("steps", []):
            name = step["name"]
            phase = ("cas-pull" if "modules from lean.ci" in name
                     else "build" if name.startswith("Build all") else None)
            if phase and step.get("completed_at") and step.get("conclusion") != "skipped":
                t = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
                rows.append({"phase": phase, "seconds": (t(step["completed_at"]) - t(step["started_at"])).total_seconds(),
                             "bytes": None, "cache": step.get("conclusion")})
    print(phase_table(rows))
    print()
    print(consumer_report(parse_build(text), None, None, {}))
    if args.json:
        print(json.dumps(rows))


def main(argv=None) -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("begin"); p.add_argument("phase"); p.set_defaults(fn=cmd_begin)
    p = sub.add_parser("end"); p.add_argument("phase")
    p.add_argument("--cache"); p.add_argument("--bytes", type=int)
    p.add_argument("--bytes-path", action="append", default=[]); p.set_defaults(fn=cmd_end)
    p = sub.add_parser("summary"); p.add_argument("--title", default="Setup phases"); p.set_defaults(fn=cmd_summary)
    p = sub.add_parser("mark-fresh"); p.set_defaults(fn=cmd_mark_fresh)
    p = sub.add_parser("consumer"); p.add_argument("--build-log", required=True)
    p.add_argument("--pull-json"); p.add_argument("--bin-dir"); p.set_defaults(fn=cmd_consumer)
    p = sub.add_parser("from-log"); p.add_argument("log"); p.add_argument("--jobs-json")
    p.add_argument("--json", action="store_true"); p.set_defaults(fn=cmd_from_log)
    args = ap.parse_args(argv)
    try:
        args.fn(args)
    except Exception as exc:  # Timing must never fail a CI job.
        print(f"ci_phase_timing {args.cmd}: {exc}", file=sys.stderr)


if __name__ == "__main__":
    main()
