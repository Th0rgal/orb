#!/usr/bin/env python3
"""Test several ready PRs once, as their merged result, then land them together.

GitHub's merge queue is not available on user-owned repositories, so this is
the batch procedure (docs/ci/batch-merge.md):

  batch_merge.py prepare 2354 2355 2358
      Branch `batch/<timestamp>` from origin/master with one squash commit per PR
      (its title + " (#N)", as GitHub's squash merge writes it), push it and open
      a "Batch: #2354 #2355 #2358" PR. CI tests the combined tree once and
      publishes its binaries for that tree (orb_release.py).

  batch_merge.py land <batch-pr>
      When every check on the batch PR is green: rebase-merge it, so master gets
      the same per-PR commits and the tree CI tested (when master did not move),
      then close each member PR with a link to its commit on master.

A PR that does not apply cleanly stops `prepare`; land it alone or rebase it.
Nothing is pushed to master except through the batch PR's own merge.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time

REMOTE = "origin"
BASE = "master"


def run(*cmd: str, capture: bool = True, check: bool = True) -> str:
    res = subprocess.run(cmd, text=True, capture_output=capture, check=False)
    if check and res.returncode != 0:
        raise SystemExit(f"{' '.join(cmd)} failed:\n{res.stderr or res.stdout}")
    return (res.stdout or "").strip()


def gh_json(*args: str):
    return json.loads(run("gh", *args))


def pr_info(number: int) -> dict:
    return gh_json("pr", "view", str(number), "--json",
                   "number,title,state,isDraft,headRefOid,headRefName,baseRefName,mergeable,body")


def prepare(numbers: list[int]) -> None:
    if run("git", "status", "--porcelain"):
        raise SystemExit("working tree not clean")
    prs = [pr_info(n) for n in numbers]
    for pr in prs:
        if pr["state"] != "OPEN" or pr["isDraft"] or pr["baseRefName"] != BASE:
            raise SystemExit(f"#{pr['number']} is not an open, ready PR against {BASE}")
    run("git", "fetch", "--quiet", REMOTE, BASE, *[f"pull/{p['number']}/head" for p in prs])
    base_sha = run("git", "rev-parse", f"{REMOTE}/{BASE}")
    branch = f"batch/{time.strftime('%Y%m%d-%H%M%S')}"
    start = run("git", "rev-parse", "--abbrev-ref", "HEAD")
    run("git", "switch", "--quiet", "-c", branch, base_sha)
    try:
        for pr in prs:
            # A squash merge applies exactly the PR's own changes onto the batch so far.
            res = subprocess.run(["git", "merge", "--squash", pr["headRefOid"]], text=True, capture_output=True)
            if res.returncode != 0:
                run("git", "reset", "--hard", "--quiet", check=False)
                raise SystemExit(f"#{pr['number']} does not apply on the batch:\n{res.stdout}{res.stderr}")
            run("git", "commit", "--quiet", "-m", f"{pr['title']} (#{pr['number']})")
    except SystemExit:
        run("git", "switch", "--quiet", start, check=False)
        run("git", "branch", "-D", branch, check=False)
        raise
    run("git", "push", "--quiet", "-u", REMOTE, branch)
    refs = " ".join(f"#{p['number']}" for p in prs)
    body = "\n".join([
        f"Batch of {refs}, one commit per PR on `{BASE}` at `{base_sha[:12]}`.",
        "",
        "CI tests the combined tree once. Land with `scripts/batch_merge.py land <this PR>`;",
        "do not squash this PR (that would fold the member PRs into one commit).",
        "",
        *[f"- #{p['number']} {p['title']}" for p in prs],
    ])
    url = run("gh", "pr", "create", "--base", BASE, "--head", branch, "--title", f"Batch: {refs}", "--body", body)
    run("git", "switch", "--quiet", start, check=False)
    print(url)


def land(batch: int) -> None:
    pr = gh_json("pr", "view", str(batch), "--json", "number,title,state,headRefOid,body,commits,baseRefName")
    if pr["state"] != "OPEN" or not pr["title"].startswith("Batch: "):
        raise SystemExit(f"#{batch} is not an open batch PR")
    checks = gh_json("pr", "checks", str(batch), "--json", "name,state,bucket")
    pending = [c["name"] for c in checks if c["bucket"] not in ("pass", "skipping")]
    if not checks or pending:
        raise SystemExit(f"#{batch} is not green yet: {', '.join(pending) or 'no checks reported'}")
    members = [int(n) for n in re.findall(r"#(\d+)", pr["title"])]
    run("gh", "pr", "merge", str(batch), "--rebase", "--match-head-commit", pr["headRefOid"], capture=False)
    run("git", "fetch", "--quiet", REMOTE, BASE)
    log = run("git", "log", "--format=%H %s", f"-{len(members) + 20}", f"{REMOTE}/{BASE}")
    for n in members:
        sha = next((line.split()[0] for line in log.splitlines() if line.endswith(f"(#{n})")), None)
        note = f"Landed on `{BASE}` as {sha} via batch #{batch}, tested together in one CI run." if sha \
            else f"Landed on `{BASE}` via batch #{batch}."
        run("gh", "pr", "close", str(n), "--comment", note, capture=False)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("prepare")
    p.add_argument("prs", nargs="+", type=int)
    p = sub.add_parser("land")
    p.add_argument("batch", type=int)
    args = ap.parse_args()
    if args.cmd == "prepare":
        prepare(args.prs)
    else:
        land(args.batch)
    return 0


if __name__ == "__main__":
    sys.exit(main())
