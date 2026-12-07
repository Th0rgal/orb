#!/usr/bin/env python3
"""Re-run workflow runs whose lean.ci job never got a runner.

lean.ci boots a just-in-time runner when GitHub sends a `workflow_job` queued
webhook, and its controller only retries jobs it already tracks. A job lost on
that path stays queued forever: on 1 Dec CI run 46548967300's `Test`
(lean-8vcpu) waited 9 h with no runner while master's 8vcpu `Test`, queued
27 min later, got one in 19 s.

Cancelling and re-running the run gives every unfinished job a new GitHub job
id and a fresh webhook, which is what unblocked it by hand. This script does
that for a run when:

- one of its jobs asks for a `lean-*` label, is still queued with no runner,
  and was created more than --stale-minutes ago;
- none of its jobs is running (a cancel would throw away their work; the next
  tick looks again);
- the run is on attempt < --max-attempt (at most two rescues per run).

A run already at the attempt cap is reported and fails the watchdog run, so a
red check says lean.ci needs a look. Only this repository's own runs are
considered (fork runs never ask for lean labels). Needs GITHUB_TOKEN with
`actions: write`. --dry-run only reports.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

API = "https://api.github.com"


def parse_time(value: str | None) -> datetime | None:
    return datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None


class GitHub:
    def __init__(self, token: str, repo: str, sleep=time.sleep):
        self.token, self.repo, self.sleep = token, repo, sleep

    def call(self, method: str, path: str, retries: int = 4) -> dict:
        for attempt in range(retries):
            req = urllib.request.Request(f"{API}/repos/{self.repo}{path}", method=method, headers={
                "Accept": "application/vnd.github+json", "Authorization": f"Bearer {self.token}",
                "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "orb-lean-watchdog"})
            try:
                with urllib.request.urlopen(req, timeout=60) as resp:
                    body = resp.read()
                return json.loads(body) if body else {}
            except urllib.error.HTTPError as e:
                if 500 <= e.code < 600 and attempt + 1 < retries:
                    self.sleep(2 ** attempt)
                    continue
                raise
            except (urllib.error.URLError, TimeoutError):
                if attempt + 1 < retries:
                    self.sleep(2 ** attempt)
                    continue
                raise
        return {}

    def active_runs(self) -> list[dict]:
        runs = []
        for status in ("queued", "in_progress"):
            for page in range(1, 6):
                doc = self.call("GET", f"/actions/runs?status={status}&per_page=100&page={page}")
                batch = doc.get("workflow_runs") or []
                runs += batch
                if len(batch) < 100:
                    break
        return runs

    def jobs(self, run: dict) -> list[dict]:
        doc = self.call("GET", f"/actions/runs/{run['id']}/attempts/{run.get('run_attempt', 1)}/jobs?per_page=100")
        return doc.get("jobs") or []

    def status(self, run_id: int) -> str:
        return self.call("GET", f"/actions/runs/{run_id}").get("status", "")

    def cancel(self, run_id: int) -> None:
        self.call("POST", f"/actions/runs/{run_id}/cancel")

    def rerun_failed(self, run_id: int) -> None:
        self.call("POST", f"/actions/runs/{run_id}/rerun-failed-jobs")


def is_lean(job: dict) -> bool:
    return any(label.startswith("lean-") for label in job.get("labels") or [])


def stranded(job: dict, now: datetime, stale: timedelta) -> bool:
    created = parse_time(job.get("created_at"))
    return (is_lean(job) and job.get("status") == "queued" and not job.get("runner_name")
            and created is not None and now - created > stale)


def decide(run: dict, jobs: list[dict], now: datetime, stale: timedelta, max_attempt: int) -> tuple[str, list[dict]]:
    """Return (verdict, stranded jobs): rescue, wait (a job is running), give-up, or ok."""
    stuck = [j for j in jobs if stranded(j, now, stale)]
    if not stuck:
        return "ok", []
    if any(j.get("status") == "in_progress" for j in jobs):
        return "wait", stuck
    if run.get("run_attempt", 1) >= max_attempt:
        return "give-up", stuck
    return "rescue", stuck


def wait_completed(gh: GitHub, run_id: int, timeout: float = 180, sleep=time.sleep) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if gh.status(run_id) == "completed":
            return True
        sleep(5)
    return False


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--stale-minutes", type=float, default=30)
    p.add_argument("--max-attempt", type=int, default=3)
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args(argv)
    token, repo = os.environ.get("GITHUB_TOKEN"), os.environ.get("GITHUB_REPOSITORY")
    if not token or not repo:
        print("ci_lean_watchdog: GITHUB_TOKEN and GITHUB_REPOSITORY are required", file=sys.stderr)
        return 2
    gh, now = GitHub(token, repo), datetime.now(timezone.utc)
    stale = timedelta(minutes=args.stale_minutes)
    summary, failed = [], False
    try:
        runs = gh.active_runs()
    except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError) as e:
        code = getattr(e, "code", None)
        if code is None or 500 <= code < 600:
            print(f"ci_lean_watchdog: transient GitHub API error listing runs ({e}); next tick retries")
            return 0
        raise
    for run in runs:
        if (run.get("head_repository") or {}).get("full_name") != repo:
            continue
        try:
            run_jobs = gh.jobs(run)
        except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError) as e:
            code = getattr(e, "code", None)
            if code is None or 500 <= code < 600:
                print(f"ci_lean_watchdog: transient GitHub API error reading run {run['id']} ({e}); next tick retries")
                continue
            raise
        verdict, stuck = decide(run, run_jobs, now, stale, args.max_attempt)
        if verdict == "ok":
            continue
        names = ", ".join(f"{j['name']} ({','.join(j.get('labels') or [])}, queued since {j['created_at']})" for j in stuck)
        line = f"{verdict}: {run.get('name')} run {run['id']} attempt {run.get('run_attempt', 1)} — {names}"
        if verdict == "give-up":
            failed = True
        if verdict == "rescue" and not args.dry_run:
            try:
                gh.cancel(run["id"])
                if not wait_completed(gh, run["id"]):
                    line += " — cancel did not complete; next tick retries"
                else:
                    gh.rerun_failed(run["id"])
                    line += " — cancelled and re-ran"
            except urllib.error.HTTPError as e:
                failed = True
                line += f" — GitHub refused: HTTP {e.code}"
        print(line)
        summary.append(f"- {run.get('html_url', run['id'])}: {line}")
    out = os.environ.get("GITHUB_STEP_SUMMARY")
    if out and summary:
        with open(out, "a") as f:
            f.write("### lean.ci jobs without a runner\n\n" + "\n".join(summary) + "\n")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
