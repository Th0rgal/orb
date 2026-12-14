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
      When all blocking checks on the batch PR are green: rebase-merge it, so master gets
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
# Match exact workflow and check names. Unknown jobs remain blocking.
ADVISORY = {
    ("CI", "Orb performance (advisory)"),
    ("CI", "android-lint / Android lint (advisory)"),
}


def run(*cmd: str, capture: bool = True, check: bool = True) -> str:
    res = subprocess.run(cmd, text=True, capture_output=capture, check=False)
    if check and res.returncode != 0:
        raise SystemExit(f"{' '.join(cmd)} failed:\n{res.stderr or res.stdout}")
    return (res.stdout or "").strip()


def gh_json(*args: str):
    return json.loads(run("gh", *args))


def pr_info(number: int) -> dict:
    return gh_json("pr", "view", str(number), "--json",
                   "number,title,state,isDraft,headRefOid,headRefName,baseRefName,mergeable,body,reviewDecision")


def prepare(numbers: list[int]) -> None:
    if run("git", "status", "--porcelain"):
        raise SystemExit("working tree not clean")
    if len(set(numbers)) != len(numbers):
        raise SystemExit("duplicate batch member")
    prs = [pr_info(n) for n in numbers]
    for pr in prs:
        if pr["state"] != "OPEN" or pr["isDraft"] or pr["baseRefName"] != BASE:
            raise SystemExit(f"#{pr['number']} is not an open, ready PR against {BASE}")
    run("git", "fetch", "--quiet", REMOTE, f"refs/heads/{BASE}:refs/remotes/{REMOTE}/{BASE}", *[f"pull/{p['number']}/head" for p in prs])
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
            run("git", "commit", "--quiet", "-m", f"{pr['title']} (#{pr['number']})",
                "-m", f"Orb-Member: {pr['number']} {pr['headRefOid']}")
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


def verify_members(head: str, numbers: list[int]) -> dict[int, str]:
    """Bind the reviewed members and each intermediate tree to the current base."""
    run("git", "fetch", "--quiet", REMOTE, f"refs/heads/{BASE}:refs/remotes/{REMOTE}/{BASE}", *[f"pull/{n}/head" for n in numbers])
    parent = run("git", "rev-parse", f"{REMOTE}/{BASE}")
    commits = run("git", "rev-list", "--reverse", f"{parent}..{head}").splitlines()
    if len(commits) != len(numbers) or len(set(numbers)) != len(numbers):
        raise SystemExit("batch membership changed")
    heads = {}
    for number, commit in zip(numbers, commits):
        member = pr_info(number)
        sha = member["headRefOid"]
        if (member["state"] != "OPEN" or member["isDraft"] or member["baseRefName"] != BASE
                or member["reviewDecision"] in ("CHANGES_REQUESTED", "REVIEW_REQUIRED")):
            raise SystemExit(f"#{number} is no longer ready")
        fields = run("git", "show", "-s",
            "--format=%P%n%T%n%(trailers:key=Orb-Member,valueonly)", commit).split("\n", 2)
        if len(fields) != 3:
            raise SystemExit("missing member receipt, prepare a fresh batch")
        prior, tree, receipt = fields
        if prior != parent or receipt != f"{number} {sha}":
            raise SystemExit(f"base or member #{number} changed, prepare a fresh batch")
        if run("git", "merge-tree", "--write-tree", parent, sha) != tree:
            raise SystemExit(f"unexpected changes in batch commit for #{number}")
        heads[number] = sha
        parent = commit
    return heads


def verify_gate_run(check: dict, batch: int, head: str) -> None:
    link = re.fullmatch(r"https://github[.]com/Th0rgal/orb/actions/runs/([0-9]+)/job/[0-9]+",
                        check.get("link") or "", re.IGNORECASE)
    if not link:
        raise SystemExit("unrecognized CI OK job link")
    run_info = gh_json("api", f"repos/{{owner}}/{{repo}}/actions/runs/{link[1]}")
    if (run_info["path"] != ".github/workflows/ci.yml" or run_info["event"] != "pull_request"
            or run_info["head_sha"] != head
            or not any(p["number"] == batch for p in run_info["pull_requests"])):
        raise SystemExit("CI OK does not match the batch workflow and head")


def land(batch: int) -> None:
    pr = pr_info(batch)
    if (pr["state"] != "OPEN" or pr["isDraft"] or pr["baseRefName"] != BASE
            or not re.fullmatch(r"Batch:( #\d+)+", pr["title"])):
        raise SystemExit(f"#{batch} is not an open batch PR")
    if pr["reviewDecision"] in ("CHANGES_REQUESTED", "REVIEW_REQUIRED"):
        raise SystemExit("batch review is outstanding")
    checks = gh_json("pr", "checks", str(batch), "--json", "name,state,bucket,workflow,link")
    pending = []
    for c in checks:
        if c["bucket"] in ("pass", "skipping"):
            continue
        if (c.get("workflow"), c["name"]) in ADVISORY:
            print(f"Advisory: {c['name']} {c['state']}", file=sys.stderr)
        else:
            pending.append(c["name"])
    gates = [c for c in checks if c.get("workflow") == "CI" and c["name"] == "CI OK"]
    if pending or len(gates) != 1 or gates[0]["state"] != "SUCCESS":
        raise SystemExit(f"#{batch} is not green yet: {', '.join(pending) or 'missing successful CI OK'}")
    verify_gate_run(gates[0], batch, pr["headRefOid"])
    run("git", "fetch", "--quiet", REMOTE, f"pull/{batch}/head")
    members = verify_members(pr["headRefOid"], [int(n) for n in re.findall(r"#(\d+)", pr["title"])])
    # Only GitHub can reject a base advance between the final read and merge.
    rules = gh_json("api", f"repos/{{owner}}/{{repo}}/rules/branches/{BASE}")
    if not any(r["type"] == "required_status_checks"
               and r["parameters"].get("strict_required_status_checks_policy")
               and any(c["context"] == "CI OK" and c.get("integration_id") == 15368
                       for c in r["parameters"]["required_status_checks"]) for r in rules):
        raise SystemExit("strict GitHub Actions CI OK rule missing")
    run("gh", "pr", "merge", str(batch), "--rebase", "--match-head-commit", pr["headRefOid"], capture=False)
    run("git", "fetch", "--quiet", REMOTE, f"refs/heads/{BASE}:refs/remotes/{REMOTE}/{BASE}")
    merged = gh_json("pr", "view", str(batch), "--json", "state,mergeCommit")
    if merged["state"] != "MERGED" or not merged["mergeCommit"]:
        raise SystemExit("batch merge not confirmed, leaving members open")
    tip = merged["mergeCommit"]["oid"]
    run("git", "merge-base", "--is-ancestor", tip, f"{REMOTE}/{BASE}")
    landed = run("git", "log", "--first-parent", "--format=%H %T", f"-{len(members)}", tip).splitlines()
    tested = run("git", "log", "--first-parent", "--format=%T", f"-{len(members)}", pr["headRefOid"]).splitlines()
    if [line.split()[1] for line in landed] != tested:
        raise SystemExit("landed trees differ from tested batch, leaving members open")
    for (n, expected), line in zip(members.items(), reversed(landed)):
        if pr_info(n)["headRefOid"] != expected:
            print(f"#{n} changed during landing, leaving it open", file=sys.stderr)
            continue
        note = f"Landed on `{BASE}` as {line.split()[0]} via batch #{batch}, tested together in one CI run."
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
