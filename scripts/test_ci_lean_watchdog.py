#!/usr/bin/env python3
"""Offline tests for scripts/ci_lean_watchdog.py (no network)."""
import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_lean_watchdog as w  # noqa: E402

NOW = datetime(2026, 12, 1, 10, 0, tzinfo=timezone.utc)
STALE = timedelta(minutes=30)


def job(name, status, labels, minutes_ago, runner=""):
    created = (NOW - timedelta(minutes=minutes_ago)).isoformat().replace("+00:00", "Z")
    return {"name": name, "status": status, "labels": labels, "created_at": created, "runner_name": runner}


class Decide(unittest.TestCase):
    def test_replays_the_1_dec_stranded_test_job(self):
        # Run 46548967300: siblings done, Test (lean-8vcpu) queued 9 h without a runner.
        jobs = [job("Plan", "completed", ["lean-2vcpu-ubuntu-2604"], 545, "boost-jit-21fff9f2"),
                job("Policy Lint", "completed", ["lean-4vcpu-ubuntu-2604"], 545, "boost-jit-72385be9"),
                job("Test", "queued", ["lean-8vcpu-ubuntu-2604"], 545)]
        verdict, stuck = w.decide({"run_attempt": 1}, jobs, NOW, STALE, 3)
        self.assertEqual(verdict, "rescue")
        self.assertEqual([j["name"] for j in stuck], ["Test"])

    def test_young_hosted_or_claimed_jobs_are_left_alone(self):
        for j in (job("Test", "queued", ["lean-8vcpu-ubuntu-2604"], 10),
                  job("Docker", "queued", ["ubuntu-latest"], 120),
                  job("Test", "queued", ["lean-8vcpu-ubuntu-2604"], 120, "boost-jit-1")):
            self.assertEqual(w.decide({"run_attempt": 1}, [j], NOW, STALE, 3)[0], "ok")

    def test_never_cancels_running_work(self):
        jobs = [job("Test", "queued", ["lean-8vcpu-ubuntu-2604"], 60),
                job("Orb Desktop Shell", "in_progress", ["ubuntu-24.04"], 60, "GitHub Actions 1")]
        self.assertEqual(w.decide({"run_attempt": 1}, jobs, NOW, STALE, 3)[0], "wait")

    def test_gives_up_at_the_attempt_cap(self):
        jobs = [job("Test", "queued", ["lean-8vcpu-ubuntu-2604"], 60)]
        self.assertEqual(w.decide({"run_attempt": 3}, jobs, NOW, STALE, 3)[0], "give-up")

    def test_retries_transient_502_from_github_api(self):
        import io
        import urllib.error
        from unittest import mock

        calls = []

        def fake_urlopen(req, timeout=60):
            calls.append(req.full_url)
            if len(calls) < 3:
                raise urllib.error.HTTPError(req.full_url, 502, "Bad Gateway", {}, io.BytesIO(b""))
            resp = io.BytesIO(b'{"jobs": []}')
            resp.__enter__ = lambda s=resp: s
            resp.__exit__ = lambda *_: False
            return resp

        gh = w.GitHub("tok", "Th0rgal/orb", sleep=lambda _: None)
        with mock.patch("urllib.request.urlopen", side_effect=fake_urlopen):
            self.assertEqual(gh.jobs({"id": 42, "run_attempt": 1}), [])
        self.assertEqual(len(calls), 3)


if __name__ == "__main__":
    unittest.main()
