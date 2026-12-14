#!/usr/bin/env python3
"""Select the CI jobs a change needs, from ci/domains.toml (stdlib only).

Conservative by construction: a path no domain claims, a change to CI itself,
an unverified push to master, the nightly schedule, a manual dispatch, or a diff that
cannot be computed all select every job.

    scripts/ci_plan.py --base <sha> [--head HEAD] [--event pull_request] [--ref <ref>]
    scripts/ci_plan.py --paths-file changed.txt
    scripts/ci_plan.py ... --github-output "$GITHUB_OUTPUT" --summary "$GITHUB_STEP_SUMMARY"
"""
import argparse
import fnmatch
import hashlib
import io
import itertools
import json
import os
import re
import subprocess
import sys
import time
import tomllib
import urllib.request
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOMAINS = ROOT / "ci" / "domains.toml"
# Jobs that run whatever changed (cheap and always informative).
ALWAYS = ("fmt",)
FULL_REFS = {"master", "main", "refs/heads/master", "refs/heads/main"}
NULL_SHA = "0" * 40


def load_domains(path=DOMAINS):
    with open(path, "rb") as f:
        domains = tomllib.load(f)["domain"]
    for d in domains:
        if not d.get("full") and "jobs" not in d:
            raise ValueError(f"domain {d['name']!r} needs `jobs` or `full = true`")
        if d.get("overlay") and (d.get("full") or not d.get("jobs")):
            raise ValueError(f"overlay domain {d['name']!r} needs `jobs` and cannot be `full`")
    return domains


def all_jobs(domains):
    jobs = set(ALWAYS)
    for d in domains:
        jobs.update(d.get("jobs", ()))
    return sorted(jobs)


def _matches(path, domain):
    return any(fnmatch.fnmatchcase(path, pat) for pat in domain["paths"])


def claim(path, domains):
    """The first non-overlay domain matching `path`: the one that owns it."""
    for d in domains:
        if not d.get("overlay") and _matches(path, d):
            return d
    return None


def overlays(path, domains):
    """Overlay domains add their jobs to any path they match, owned or not."""
    return [d for d in domains if d.get("overlay") and _matches(path, d)]


def plan(paths, domains, event="pull_request", ref="", force_reason=None):
    """Return the plan dict for the changed `paths`."""
    reasons = []
    if force_reason:
        reasons.append(force_reason)
    if event in {"schedule", "workflow_dispatch"}:
        reasons.append(f"event {event} runs everything")
    if event == "push" and ref in FULL_REFS:
        reasons.append(f"push to {ref} runs everything")

    claimed, overlaid, unclaimed, jobs = {}, {}, [], set(ALWAYS)
    for p in paths:
        for o in overlays(p, domains):
            overlaid.setdefault(o["name"], []).append(p)
            jobs.update(o["jobs"])
        d = claim(p, domains)
        if d is None:
            unclaimed.append(p)
            continue
        claimed.setdefault(d["name"], []).append(p)
        if d.get("full"):
            reasons.append(f"{p} is CI input ({d['name']})")
        jobs.update(d.get("jobs", ()))
    if unclaimed:
        reasons.append(f"{len(unclaimed)} path(s) not in any domain")

    full = bool(reasons)
    selected = all_jobs(domains) if full else sorted(jobs)
    return {
        "full": full,
        "reasons": reasons,
        "jobs": selected,
        "skipped": sorted(set(all_jobs(domains)) - set(selected)),
        "domains": {k: sorted(v) for k, v in sorted(claimed.items())},
        "overlays": {k: sorted(v) for k, v in sorted(overlaid.items())},
        "unclaimed": sorted(unclaimed),
        "changed": len(paths),
    }


def changed_paths(base, head):
    """Paths changed on `head` since its merge-base with `base`, or None."""
    if not base or base == NULL_SHA:
        return None
    try:
        mb = subprocess.check_output(
            ["git", "merge-base", base, head], cwd=ROOT, text=True,
            stderr=subprocess.DEVNULL).strip()
        out = subprocess.check_output(
            ["git", "diff", "--name-only", "--no-renames", "-z", mb, head],
            cwd=ROOT, text=True)
    except subprocess.CalledProcessError:
        return None
    return [p for p in out.split("\0") if p]


# Receipts are scoped to one workflow: CI OK does not certify Kernel ABI.
WORKFLOWS = {"ci": "ci.yml", "kernel-abi": "kernel-abi.yml"}
RECEIPT_VERSION = 2
BROWSER_SHARDS = range(1, 7)


def tree_inputs(head="HEAD", domains=None, root=ROOT):
    """Hash tracked Git objects, including names, modes, deletions and gitlinks.

    These are input hashes, not hashes of a dirty working directory. The build
    hash includes CI configuration as well as all Orb sources and dependencies.
    """
    domains = load_domains() if domains is None else domains
    tree = subprocess.check_output(
        ["git", "rev-parse", f"{head}^{{tree}}"], cwd=root, text=True).strip()
    entries = subprocess.check_output(["git", "ls-tree", "-rz", tree], cwd=root)
    grouped = {d["name"]: [] for d in domains if not d.get("overlay")}
    build = []
    desktop_build = []
    for entry in entries.split(b"\0"):
        if not entry:
            continue
        path = entry.split(b"\t", 1)[1].decode("utf-8", "surrogateescape")
        domain = claim(path, domains)
        if domain:
            grouped[domain["name"]].append(entry)
        if path.startswith("orb/") or (domain and domain.get("full")):
            build.append(entry)
        if ((path.startswith("lean/") and not path.startswith("lean/OrbDesktop/"))
                or path.startswith("shared/") or (domain and domain.get("full"))
                or path in {"scripts/build_orb_bins.sh", "scripts/ci_harden_ubuntu_apt.sh"}):
            desktop_build.append(entry)
    def digest(items):
        return hashlib.sha256(b"\0".join(items)).hexdigest()
    return {"tree_hash": tree,
            "domain_hashes": {k: digest(v) for k, v in grouped.items()},
            "orb_build_hash": digest(build), "desktop_build_hash": digest(desktop_build)}


def workflow_jobs(domains, workflow):
    if workflow == "kernel-abi":
        return {"wf:kernel-abi"}
    return {j for j in all_jobs(domains) if not j.startswith("wf:")}


def valid_receipt(receipt, workflow, repository):
    def hash_value(value, lengths):
        return isinstance(value, str) and len(value) in lengths and bool(re.fullmatch("[0-9a-f]+", value))

    def run_id(value):
        return isinstance(value, str) and bool(re.fullmatch(r"[1-9][0-9]{0,19}", value))

    def jobs(value):
        return (isinstance(value, list) and all(isinstance(j, str) for j in value)
                and len(set(value)) == len(value))

    return (isinstance(receipt, dict)
            and type(receipt.get("version")) is int and receipt["version"] == RECEIPT_VERSION
            and receipt.get("workflow") == workflow
            and receipt.get("repository") == repository
            and jobs(receipt.get("jobs")) and jobs(receipt.get("unaffected"))
            and set(receipt["jobs"]).isdisjoint(receipt["unaffected"])
            and hash_value(receipt.get("tree_hash"), (40, 64))
            and hash_value(receipt.get("orb_build_hash"), (64,))
            and hash_value(receipt.get("desktop_build_hash"), (64,))
            and isinstance(receipt.get("domain_hashes"), dict)
            and all(hash_value(h, (64,)) for h in receipt["domain_hashes"].values())
            and run_id(receipt.get("run_id"))
            and type(receipt.get("run_attempt")) is int and receipt["run_attempt"] > 0
            and all(receipt.get(k, "") == "" or run_id(receipt[k])
                    for k in ("dist_run_id", "desktop_run_id")))


def github_get(repository, token, path, binary=False):
    """Read only from this repository's API; never log credentials."""
    url = f"https://api.github.com/repos/{repository}/{path}"
    request = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    })
    # urllib strips Authorization on redirects only if explicitly requested.
    # Artifact downloads redirect to signed blob URLs: do not forward our token.
    class Redirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            redirected = super().redirect_request(req, fp, code, msg, headers, newurl)
            redirected.remove_header("Authorization")
            return redirected
    with urllib.request.build_opener(Redirect()).open(request, timeout=5) as response:
        data = response.read(1024 * 1024 + 1)
    if len(data) > 1024 * 1024:
        raise ValueError("verification API response exceeds 1 MiB")
    return data if binary else json.loads(data)


# Misses cost a normal run. One broken endpoint or artifact must not hide
# valid evidence from a different run.
LOOKUP_ERRORS = (OSError, ValueError, KeyError, TypeError, AttributeError,
                 RuntimeError, EOFError, zipfile.BadZipFile, zlib.error)


def green_receipts(repository, token, workflow, get=None, *, inputs=None, hint=None):
    """Read immutable Actions evidence. Restored cache bytes never prove a pass."""
    get = get or (lambda path, binary=False: github_get(repository, token, path, binary))
    receipts = []
    tree = inputs["tree_hash"] if inputs else None
    deadline = time.monotonic() + 25

    def runs(source, query=""):
        filename = WORKFLOWS[source]
        try:
            rows = get(f"actions/workflows/{filename}/runs?{query}status=success&per_page=20")["workflow_runs"]
        except LOOKUP_ERRORS:
            return []
        eligible = []
        for run in rows if isinstance(rows, list) else []:
            if not isinstance(run, dict):
                continue
            if (run.get("status") != "completed" or run.get("conclusion") != "success"
                    or run.get("path") != f".github/workflows/{filename}"
                    or run.get("event") not in ("pull_request", "push")
                    or (run["event"] == "push" and run.get("head_branch") not in ("master", "main"))
                    or not all(isinstance(run.get(key), dict) and run[key].get("full_name") == repository
                               for key in ("repository", "head_repository"))
                    or not isinstance(run.get("head_commit"), dict)
                    or (workflow == "kernel-abi" and tree and run["head_commit"].get("tree_id") != tree)
                    or type(run.get("id")) is not int or type(run.get("run_attempt")) is not int
                    or str(run["id"]) == os.environ.get("GITHUB_RUN_ID")):
                continue
            eligible.append(run)
        return sorted(eligible, key=lambda r: (r["head_commit"].get("tree_id") != tree, str(r["id"]) != hint))

    # Kernel certificates can belong to standalone or reusable runs. Interleave
    # the two lists so a page of unrelated PRs cannot consume the entire budget.
    sources = [runs(workflow)]
    if workflow == "kernel-abi":
        sources.append(runs("ci", "event=pull_request&"))
    for run in itertools.chain.from_iterable(itertools.zip_longest(*sources)):
        if time.monotonic() >= deadline:
            break
        if run is None:
            continue
        try:
            artifacts = get(f"actions/runs/{run['id']}/artifacts?per_page=100")["artifacts"]
            matches = [a for a in artifacts if a.get("name") == f"{workflow}-verification"]
            if len(matches) != 1:
                continue
            artifact = matches[0]
            producer = artifact["workflow_run"]
            if (artifact.get("expired") is not False or producer["id"] != run["id"]
                    or not (producer["repository_id"] == producer["head_repository_id"] == run["repository"]["id"])
                    or type(artifact["id"]) is not int or time.monotonic() >= deadline):
                continue
            raw = get(f"actions/artifacts/{artifact['id']}/zip", binary=True)
            if artifact.get("digest") != "sha256:" + hashlib.sha256(raw).hexdigest():
                continue
            with zipfile.ZipFile(io.BytesIO(raw)) as archive:
                if archive.namelist() != ["verified.json"]:
                    continue
                info = archive.getinfo("verified.json")
                if info.file_size > 1024 * 1024:
                    continue
                receipt = json.loads(archive.read(info))
            # PRs test a synthetic merge. If its tree differs from the head
            # recorded independently by GitHub, conservatively run again.
            if (valid_receipt(receipt, workflow, repository)
                    and receipt["tree_hash"] == run["head_commit"].get("tree_id")
                    and receipt["run_id"] == str(run["id"])
                    and receipt["run_attempt"] == run["run_attempt"]
                    and (run["event"] != "pull_request" or all(
                        receipt.get(k, "") in ("", receipt["run_id"])
                        for k in ("dist_run_id", "desktop_run_id")))):
                # A cross-tree artifact can supply build bytes, never test
                # results. Recompute its claimed inputs from local Git objects.
                # A missing PR tree or a modified build definition is a miss.
                if tree and receipt["tree_hash"] != tree:
                    if not any(receipt.get(run_key) and receipt[build_key] == inputs[build_key]
                               for run_key, build_key in (("dist_run_id", "orb_build_hash"),
                                                          ("desktop_run_id", "desktop_build_hash"))):
                        continue
                    try:
                        actual = tree_inputs(receipt["tree_hash"])
                    except subprocess.CalledProcessError:
                        continue
                    if any(receipt[k] != v for k, v in actual.items()):
                        continue
                receipts.append(receipt)
        except LOOKUP_ERRORS:
            continue
    return receipts


def reuse_verified(result, inputs, receipts, workflow, repository):
    """Reuse only jobs actually certified on this exact tree, in this workflow."""
    reused = set()
    unaffected = set()
    allowed = workflow_jobs(load_domains(), workflow)
    dist_run_id = ""
    desktop_run_id = ""
    for receipt in receipts:
        if not valid_receipt(receipt, workflow, repository):
            continue
        if receipt["tree_hash"] == inputs["tree_hash"]:
            if any(receipt[k] != inputs[k] for k in ("domain_hashes", "orb_build_hash", "desktop_build_hash")):
                continue
            reused.update(set(receipt["jobs"]) & set(result["jobs"]) & allowed - set(ALWAYS))
            unaffected.update(set(receipt.get("unaffected", [])) & set(result["jobs"]) & allowed - set(ALWAYS))
        if (not dist_run_id and receipt.get("orb_build_hash") == inputs["orb_build_hash"]
                and receipt.get("dist_run_id")):
            dist_run_id = str(receipt["dist_run_id"])
        if (not desktop_run_id and receipt.get("desktop_build_hash") == inputs["desktop_build_hash"]
                and receipt.get("desktop_run_id")):
            desktop_run_id = str(receipt["desktop_run_id"])
    result = {**result, **inputs, "reused": sorted(reused),
              "unaffected": sorted(unaffected), "dist_run_id": dist_run_id,
              "desktop_run_id": desktop_run_id}
    result["jobs"] = sorted(set(result["jobs"]) - reused - unaffected)
    result["skipped"] = sorted(set(result["skipped"]) | reused | unaffected)
    return result


def ready_candidate(pr):
    """Refresh readiness only. Never substitute newer commits for those tested."""
    live = github_get(os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_TOKEN"],
                      f"pulls/{pr['number']}")
    if (live["number"] != pr["number"] or live["state"] != "open" or live["draft"] is not False
            or any(live[ref]["sha"] != pr[ref]["sha"] for ref in ("head", "base"))):
        raise ValueError("PR is not ready on the tested base and head")
    return {**pr, "draft": live["draft"]}


def check_candidate(result, needs, workflow, event, sha, domains, pr=None):
    """Validate the checked-out candidate before issuing any receipt.

    The PR event carries the two parents of GitHub's synthetic merge. Strict
    branch protection must separately invalidate the check if the base moves.
    """
    checkout = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if checkout != sha or any(result.get(key) != value for key, value in tree_inputs().items()):
        raise ValueError("plan does not match the checkout")
    selected = set(result["jobs"])
    if event == "pull_request":
        parents = subprocess.check_output(
            ["git", "show", "-s", "--format=%P", "HEAD"], cwd=ROOT, text=True).split()
        if pr["draft"] is not False or parents != [pr["base"]["sha"], pr["head"]["sha"]]:
            raise ValueError("expected a ready PR merge of the event base and head")
        paths = changed_paths(parents[0], sha)
        expected = set(plan(paths, domains)["jobs"]) if paths is not None else set(all_jobs(domains))
        # Allow a conservative full fallback, never a narrower PR plan.
        if not expected <= selected or result.get("reused") or result.get("unaffected"):
            raise ValueError("PR plan omits required checks or reuses results")
    audit = event in {"schedule", "workflow_dispatch"}
    if audit and (selected != set(all_jobs(domains)) or result.get("reused") or result.get("unaffected")):
        raise ValueError("a full audit requires all jobs without reuse")
    if workflow != "ci":
        return
    if event == "pull_request" or audit:
        for job in sorted(selected):
            if job.startswith("wf:"):
                called = needs.get(job[3:], {})
                if called.get("result") != "success" or called.get("outputs", {}).get("verified_sha") != sha:
                    raise ValueError(f"{job} did not verify this candidate")
                if job == "wf:android-apk" and called["outputs"].get("release_sha") != sha:
                    raise ValueError("unsigned Android release did not verify this candidate")
    if event != "pull_request" and "orb-performance" in selected and (
            needs.get("orb-performance", {}).get("result") != "success"
            or os.environ.get("PERFORMANCE_VERIFIED") != "true"):
        raise ValueError("missing required performance verification")
    if selected & {"orb-browser", "orb-unit", "orb-performance"} or result.get("dist_run_id"):
        if needs.get("orb-build", {}).get("result") != "success":
            raise ValueError("missing required Orb build")
    if "orb-browser" in selected:
        outputs = needs.get("orb-browser", {}).get("outputs", {})
        for shard in BROWSER_SHARDS:
            if outputs.get(f"shard_{shard}") != sha:
                raise ValueError(f"browser shard {shard} did not verify this candidate")


def verification_receipt(result, needs, workflow, repository, run_id, run_attempt,
                         performance_verified=False):
    """Only successful jobs count; report-only performance failures never do."""
    allowed = workflow_jobs(load_domains(), workflow)
    passed = {j for j, value in needs.items() if value.get("result") == "success"}
    if workflow == "kernel-abi" and "kernel-abi" in passed:
        passed.add("wf:kernel-abi")
    if workflow == "ci" and not performance_verified:
        passed.discard("orb-performance")
    # A successful impact-scoped PR also certifies that jobs outside its plan
    # were unrelated to that tree's change. Preserve that routing decision on
    # an identical master tree instead of reverting to the push/full fallback.
    selected = set(result["jobs"]) & allowed
    unexpected_skips = {j for j in selected if j not in passed}
    unexpected_skips.discard("orb-performance")  # report-only on PRs
    if needs.get("plan", {}).get("result") != "success" or unexpected_skips:
        raise ValueError("cannot certify a failed plan or skipped required job")
    unaffected = allowed - selected - set(result.get("reused", []))
    passed &= selected
    passed |= set(result.get("reused", []))
    receipt = {"version": RECEIPT_VERSION, "workflow": workflow,
               "repository": repository, "run_id": str(run_id), "run_attempt": int(run_attempt),
               "tree_hash": result["tree_hash"], "domain_hashes": result["domain_hashes"],
               "orb_build_hash": result["orb_build_hash"], "jobs": sorted(passed & allowed),
               "unaffected": sorted(unaffected), "dist_run_id": "",
               "desktop_build_hash": result["desktop_build_hash"], "desktop_run_id": ""}
    if workflow == "ci" and needs.get("orb-build", {}).get("result") == "success":
        receipt["dist_run_id"] = str(run_id)
    elif workflow == "ci":
        receipt["dist_run_id"] = result.get("dist_run_id", "")
    if workflow == "ci" and needs.get("orb-desktop-shell", {}).get("result") == "success":
        receipt["desktop_run_id"] = str(run_id)
    elif workflow == "ci":
        receipt["desktop_run_id"] = result.get("desktop_run_id", "")
    return receipt


def summary_markdown(result, report_only):
    mode = "report only: every job still runs" if report_only else "enforced"
    lines = [f"### CI plan ({mode})", ""]
    if result["full"]:
        lines.append("**Full fallback before verified-tree reuse:** " + "; ".join(result["reasons"]))
    else:
        lines.append(f"{result['changed']} changed path(s).")
    if result.get("tree_hash"):
        lines += ["", f"Tree: `{result['tree_hash']}`"]
    if result.get("reused"):
        lines += ["", "Previously passed on this exact tree: " + ", ".join(result["reused"])]
    if result.get("unaffected"):
        lines += ["", "Previously certified unrelated on this exact tree: " + ", ".join(result["unaffected"])]
    lines += ["", "| Job | Planned |", "| --- | --- |"]
    for j in result["jobs"]:
        lines.append(f"| `{j}` | run |")
    for j in result["skipped"]:
        lines.append(f"| `{j}` | skip |")
    if result["domains"]:
        lines += ["", "Domains: " + ", ".join(
            f"`{k}` ({len(v)})" for k, v in result["domains"].items())]
    if result.get("overlays"):
        lines += ["", "Overlays: " + ", ".join(
            f"`{k}` ({len(v)})" for k, v in result["overlays"].items())]
    if result["unclaimed"]:
        lines += ["", "Unclaimed (add them to `ci/domains.toml`):", ""]
        lines += [f"- `{p}`" for p in result["unclaimed"][:50]]
    return "\n".join(lines) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--event", default="pull_request")
    ap.add_argument("--ref", default="")
    ap.add_argument("--paths-file", help="newline-separated changed paths")
    ap.add_argument("--github-output")
    ap.add_argument("--summary")
    ap.add_argument("--report-only", action="store_true")
    ap.add_argument("--workflow", choices=WORKFLOWS, default="ci")
    ap.add_argument("--receipt", help="exact-tree receipt restored by actions/cache")
    ap.add_argument("--hashes-only", action="store_true")
    ap.add_argument("--write-receipt", help="write evidence from CI_PLAN and CI_NEEDS")
    args = ap.parse_args(argv)

    domains = load_domains()
    if args.write_receipt:
        result = json.loads(os.environ["CI_PLAN"])
        needs = json.loads(os.environ["CI_NEEDS"])
        event = os.environ["GITHUB_EVENT_NAME"]
        pr = None
        if event == "pull_request":
            pr = ready_candidate(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())["pull_request"])
        check_candidate(result, needs, args.workflow, event, os.environ["GITHUB_SHA"], domains, pr)
        receipt = verification_receipt(
            result, needs,
            args.workflow, os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_RUN_ID"],
            os.environ["GITHUB_RUN_ATTEMPT"], os.environ.get("PERFORMANCE_VERIFIED") == "true")
        destination = Path(args.write_receipt)
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(json.dumps(receipt, indent=2) + "\n")
        return
    inputs = tree_inputs(args.head, domains)
    if args.hashes_only:
        if args.github_output:
            with open(args.github_output, "a") as f:
                for key in ("tree_hash", "orb_build_hash", "desktop_build_hash"):
                    f.write(f"{key}={inputs[key]}\n")
        json.dump(inputs, sys.stdout, indent=2)
        return
    force = None
    if args.paths_file:
        paths = [l.strip() for l in Path(args.paths_file).read_text().splitlines() if l.strip()]
    else:
        paths = changed_paths(args.base, args.head)
        if paths is None:
            force, paths = "diff against base unavailable", []
    result = plan(paths, domains, args.event, args.ref, force)
    receipts = []
    repository, token = os.environ.get("GITHUB_REPOSITORY", ""), os.environ.get("GITHUB_TOKEN", "")
    if (args.event == "push" and args.ref in FULL_REFS and not args.report_only
            and os.environ.get("ORB_COLD_PROJECT") != "1"):
        hint = None
        if args.receipt:
            try:
                with Path(args.receipt).open("rb") as f:
                    data = f.read(1024 * 1024 + 1)
                cached = json.loads(data) if len(data) <= 1024 * 1024 else None
                if valid_receipt(cached, args.workflow, repository) and cached["tree_hash"] == inputs["tree_hash"]:
                    hint = cached["run_id"]
            except (OSError, ValueError, RecursionError):
                pass
        if repository and token:
            try:
                receipts.extend(green_receipts(repository, token, args.workflow, inputs=inputs, hint=hint))
            except (OSError, ValueError, KeyError):
                print("Verification lookup unavailable; running checks without API reuse.", file=sys.stderr)
    result = reuse_verified(result, inputs, receipts, args.workflow, repository)

    if args.github_output:
        with open(args.github_output, "a") as f:
            f.write(f"full={'true' if result['full'] else 'false'}\n")
            f.write(f"jobs={json.dumps(result['jobs'])}\n")
            for key in ("tree_hash", "orb_build_hash", "desktop_build_hash", "dist_run_id", "desktop_run_id"):
                f.write(f"{key}={result[key]}\n")
            f.write(f"verification={json.dumps(result, separators=(',', ':'))}\n")
            for j in all_jobs(domains):
                key = "run_" + j.replace(":", "_").replace("-", "_")
                f.write(f"{key}={'true' if j in result['jobs'] else 'false'}\n")
    if args.summary:
        with open(args.summary, "a") as f:
            f.write(summary_markdown(result, args.report_only))
    json.dump(result, sys.stdout, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
