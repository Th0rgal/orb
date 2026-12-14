"""Use actual Git trees with a local bare remote. Never contact GitHub."""
import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import batch_merge as batch


class BatchTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmp.name)
        git = self.git
        git("init", "--bare", "remote")
        git("init", "-b", "master", "local")
        os.chdir("local")
        git("config", "user.name", "test")
        git("config", "user.email", "test@example.invalid")
        git("config", "commit.gpgsign", "false")
        git("remote", "add", "origin", "../remote")
        git("commit", "--allow-empty", "-m", "base")
        git("push", "origin", "master")
        git("switch", "-c", "member")
        Path("change").write_text("expected")
        git("add", "change")
        git("commit", "-m", "feature")
        self.sha = git("rev-parse", "HEAD")
        git("push", "origin", "HEAD:refs/pull/7/head")
        git("switch", "-c", "batch", "master")
        git("merge", "--squash", "member")
        git("commit", "-m", "test (#7)", "-m", f"Orb-Member: 7 {self.sha}")
        self.member = dict(state="OPEN", isDraft=False, baseRefName="master",
                           reviewDecision="", headRefOid=self.sha)
        mock = patch.object(batch, "pr_info", return_value=self.member)
        mock.start()
        self.addCleanup(mock.stop)

    def git(self, *args):
        return batch.run("git", *args)

    def verify(self):
        return batch.verify_members(self.git("rev-parse", "HEAD"), [7])

    def test_exact_member(self):
        self.assertEqual(self.verify(), {7: self.sha})

    def test_member_moved(self):
        self.member["headRefOid"] = self.git("rev-parse", "master")
        with self.assertRaisesRegex(SystemExit, "changed"):
            self.verify()

    def test_member_blocked(self):
        for key, value in [("isDraft", True), ("state", "CLOSED"), ("baseRefName", "dev"),
                           ("reviewDecision", "CHANGES_REQUESTED")]:
            with self.subTest(key=key), patch.dict(self.member, {key: value}):
                with self.assertRaisesRegex(SystemExit, "no longer ready"):
                    self.verify()

    def test_base_changed(self):
        self.git("push", "origin", "member:master")
        with self.assertRaisesRegex(SystemExit, "changed"):
            self.verify()

    def test_extra_content(self):
        Path("change").write_text("unexpected")
        self.git("commit", "-a", "--amend", "--no-edit")
        with self.assertRaisesRegex(SystemExit, "unexpected changes"):
            self.verify()

    def test_missing_receipt(self):
        self.git("commit", "--amend", "-m", "test (#7)")
        with self.assertRaisesRegex(SystemExit, "missing member receipt"):
            self.verify()

    def simulate_land(self, *, changed=False, wrong_tree=False, strict=True, extra=()):
        head = self.git("rev-parse", "HEAD")
        self.git("push", "origin", "HEAD:refs/pull/10/head")
        info = dict(self.member, title="Batch: #7", headRefOid=head)
        statuses = [dict(name="CI OK", workflow="CI", state="SUCCESS", bucket="pass",
                         link="https://github.com/Th0rgal/orb/actions/runs/123/job/456"), *extra]
        real = batch.run
        closed = []

        def intercept(*args, **kwargs):
            if args[:3] == ("gh", "pr", "merge"):
                self.assertEqual(args[-1], head)
                if wrong_tree:
                    Path("change").write_text("different")
                    self.git("commit", "-a", "--amend", "--no-edit")
                self.git("push", "origin", "HEAD:master")
                if changed:
                    self.member["headRefOid"] = head
            elif args[:3] == ("gh", "pr", "close"):
                closed.append(args[3])
            else:
                return real(*args, **kwargs)

        def response(*args):
            if args[0] == "api" and args[1].endswith("/actions/runs/123"):
                return dict(path=".github/workflows/ci.yml", event="pull_request",
                            head_sha=head, pull_requests=[dict(number=10)])
            if args[0] == "api":
                return [{"type": "required_status_checks", "parameters": {
                    "strict_required_status_checks_policy": strict,
                    "required_status_checks": [{"context": "CI OK", "integration_id": 15368}]}}]
            if args[1] == "checks":
                return statuses
            return dict(state="MERGED", mergeCommit=dict(oid=self.git("rev-parse", "HEAD")))

        with patch.object(batch, "pr_info", side_effect=lambda n: info if n == 10 else self.member), \
                patch.object(batch, "gh_json", side_effect=response), patch.object(batch, "run", side_effect=intercept):
            batch.land(10)
        return closed

    def test_advisory_jobs_do_not_block(self):
        extra = [
            dict(workflow="CI", name="Orb performance (advisory)", state="FAILURE", bucket="fail"),
            dict(workflow="CI", name="android-lint / Android lint (advisory)", state="IN_PROGRESS", bucket="pending"),
        ]
        with patch("sys.stderr", new_callable=io.StringIO) as log:
            self.assertEqual(self.simulate_land(extra=extra), ["7"])
        for check in extra:
            self.assertIn(f"Advisory: {check['name']} {check['state']}", log.getvalue())

    def test_unrecognized_failures_stay_blocking(self):
        for workflow, name in [("Other", "Orb performance (advisory)"),
                               ("CI", "Orb performance"), ("CI", "Test (advisory)"),
                               ("CI", "android-apk / Verify unsigned release")]:
            with self.subTest(workflow=workflow, name=name):
                with self.assertRaisesRegex(SystemExit, "not green"):
                    self.simulate_land(extra=[dict(workflow=workflow, name=name, state="FAILURE", bucket="fail")])

    def test_wrong_workflow_cannot_supply_required_gate(self):
        self.member["title"] = "Batch: #7"
        checks = [dict(workflow="Other", name="CI OK", state="SUCCESS", bucket="pass")]
        with patch.object(batch, "gh_json", return_value=checks):
            with self.assertRaisesRegex(SystemExit, "missing successful CI OK"):
                batch.land(10)

    def test_batch_review_is_required(self):
        for decision in ("CHANGES_REQUESTED", "REVIEW_REQUIRED"):
            with patch.dict(self.member, reviewDecision=decision):
                with self.assertRaisesRegex(SystemExit, "review is outstanding"):
                    self.simulate_land()

    def test_wrong_candidate_or_gate_path(self):
        check = dict(link="https://github.com/Th0rgal/orb/actions/runs/123/job/456")
        valid = dict(path=".github/workflows/ci.yml", event="pull_request",
                     head_sha=self.sha, pull_requests=[dict(number=10)])
        for mutation in [dict(path="other.yml"), dict(head_sha="stale"), dict(event="push"),
                         dict(pull_requests=[]), dict(pull_requests=[dict(number=11)])]:
            with self.subTest(mutation=mutation), patch.object(batch, "gh_json", return_value=valid | mutation):
                with self.assertRaisesRegex(SystemExit, "does not match"):
                    batch.verify_gate_run(check, 10, self.sha)
        with self.assertRaisesRegex(SystemExit, "unrecognized"):
            batch.verify_gate_run(dict(link="https://example.org/actions/runs/123/job/456"), 10, self.sha)

    def test_missing_strict_rule(self):
        with self.assertRaisesRegex(SystemExit, "strict GitHub Actions"):
            self.simulate_land(strict=False)

    def test_closes_verified_member(self):
        self.assertEqual(self.simulate_land(), ["7"])

    def test_keeps_updated_member_open(self):
        self.assertEqual(self.simulate_land(changed=True), [])

    def test_wrong_landed_tree(self):
        with self.assertRaisesRegex(SystemExit, "landed trees differ"):
            self.simulate_land(wrong_tree=True)

    def test_missing_or_skipped_gate(self):
        self.member["title"] = "Batch: #7"
        for name in ["Plan", "CI OK"]:
            checks = [dict(name=name, state="SKIPPED", bucket="skipping")]
            with patch.object(batch, "gh_json", return_value=checks):
                with self.assertRaisesRegex(SystemExit, "missing successful CI OK"):
                    batch.land(10)


if __name__ == "__main__":
    unittest.main()
