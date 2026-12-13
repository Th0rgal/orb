"""scripts/ops/orb-deploy-canary: how it finds dev Core's secret and missions DB.

The first live run (30 Nov 2026) stopped at "cannot authenticate": the DB sits under the hidden
`.sandboxed-sh` directory, which a `**` glob skips, and two DBs exist there. The canary must read
the dev unit's own EnvironmentFiles and open the DB Core opens, and never print the secret.
"""
import contextlib
import hashlib
import hmac
import importlib.machinery
import importlib.util
import io
import os
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader("orb_deploy_canary", str(Path(__file__).parent / "ops/orb-deploy-canary"))
spec = importlib.util.spec_from_loader(loader.name, loader)
canary = importlib.util.module_from_spec(spec)
loader.exec_module(canary)

SECRET = "jwt-secret-fixture-must-never-print"


def make_db(path: Path, admin: bool = True) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE users (id TEXT, role TEXT, disabled INTEGER, session_epoch INTEGER)")
    if admin:
        con.execute("INSERT INTO users VALUES ('dev-admin', 'admin', 0, 7)")
    con.commit()
    con.close()


class DevAuthResolution(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.work = self.root / "var/lib/sandboxed-sh-dev"
        core_env, dev_env = self.root / "core.env", self.root / "dev.env"
        core_env.write_text("JWT_TTL_DAYS=30\nSANDBOXED_SINGLE_TENANT_USER_ID=prod\n")
        # The overlay wins, as systemd applies later EnvironmentFiles last.
        dev_env.write_text(f'JWT_SECRET="{SECRET}"\nWORKING_DIR={self.work}\nSANDBOXED_SINGLE_TENANT_USER_ID=dev\n')
        self.shown = f"{core_env} (ignore_errors=no) {dev_env} (ignore_errors=no) {self.root}/missing.env (ignore_errors=yes)"
        self.env = patch.dict(os.environ, {}, clear=False)
        self.env.start()
        for key in ("ORB_CANARY_ENV_FILES", "ORB_CANARY_MISSIONS_DB"):
            os.environ.pop(key, None)

    def tearDown(self):
        self.env.stop()
        self.tmp.cleanup()

    def unit(self, prop):
        return {"EnvironmentFiles": self.shown, "WorkingDirectory": "/root"}.get(prop, "")

    def test_reads_the_units_env_files_in_order(self):
        with patch.object(canary, "unit_show", self.unit):
            self.assertEqual(canary.env_value("JWT_SECRET"), SECRET)
            self.assertEqual(canary.env_value("SANDBOXED_SINGLE_TENANT_USER_ID"), "dev")

    def test_picks_the_db_core_opens_under_the_hidden_data_dir(self):
        data = self.work / ".sandboxed-sh/missions"
        make_db(data / "missions-prod.db")
        make_db(data / "missions-dev.db")
        with patch.object(canary, "unit_show", self.unit):
            self.assertEqual(canary.missions_db(), str(data / "missions-dev.db"))
            payload, sig = canary.admin_token().rsplit(".", 1)
        self.assertTrue(payload.startswith("orb-jwt-v2:dev-admin:admin:7:"))
        self.assertEqual(sig, hmac.new(SECRET.encode(), payload.encode(), hashlib.sha256).hexdigest())

    def test_root_missions_db_wins_when_non_empty(self):
        make_db(self.work / ".sandboxed-sh/missions.db")
        make_db(self.work / ".sandboxed-sh/missions/missions-dev.db")
        with patch.object(canary, "unit_show", self.unit):
            self.assertEqual(canary.missions_db(), str(self.work / ".sandboxed-sh/missions.db"))

    def test_missing_db_names_what_is_missing_without_the_secret(self):
        out = io.StringIO()
        with patch.object(canary, "unit_show", self.unit), contextlib.redirect_stdout(out), \
                contextlib.redirect_stderr(out):
            with self.assertRaises(SystemExit) as stop:
                canary.admin_token()
        message = str(stop.exception) + out.getvalue()
        self.assertIn("dev missions DB", message)
        self.assertNotIn("JWT_SECRET in", message)
        self.assertNotIn(SECRET, message)

    def test_explicit_overrides_still_win(self):
        other = self.root / "other.db"
        make_db(other)
        os.environ["ORB_CANARY_MISSIONS_DB"] = str(other)
        os.environ["ORB_CANARY_ENV_FILES"] = str(self.root / "dev.env")
        with patch.object(canary, "unit_show", lambda prop: ""):
            self.assertEqual(canary.missions_db(), str(other))
            self.assertEqual(canary.env_files(), [str(self.root / "dev.env")])

    def test_without_systemd_falls_back_to_the_standard_files(self):
        with patch.object(canary, "unit_show", lambda prop: ""):
            self.assertEqual(canary.env_files(), canary.DEFAULT_ENV_FILES)


class RunPlan(unittest.TestCase):
    """What the first full run (20261130T214419Z-4ee715) got wrong about dev, not about Core."""

    RELEASE = "90c5a5c8701c"
    NODES = [{"id": "ashur", "status": "online", "capacity_total": 10, "active_jobs": 0, "build": None,
              "binary_sha256": {"sandboxed-node": "c7a3366a080b"}},
             {"id": "old-agent", "status": "online", "capacity_total": 10, "active_jobs": 1, "build": "e555842",
              "binary_sha256": {"sandboxed-node": "930c79ca13fa"}},
             {"id": "nippur", "status": "online", "capacity_total": 6, "active_jobs": 0, "build": "e555842",
              "binary_sha256": {"sandboxed-node": "90c5a5c8701c"}},
             {"id": "dgx-spark", "status": "online", "capacity_total": 1, "active_jobs": 0, "build": "e555842",
              "binary_sha256": {"sandboxed-node": "a456b36f7028"}},
             {"id": "federation", "status": "offline"}]

    def test_remote_cells_use_a_node_on_cores_release_and_say_why(self):
        with patch.object(canary, "NODE", ""):
            node, note = canary.remote_node(self.NODES, self.RELEASE)
            self.assertEqual(node, "nippur")  # on the release, though old-agent has more free slots
            self.assertIn("runs Core's node release", note)
            # Without a manifest: a node reporting its build, then the most free slots.
            node, note = canary.remote_node(self.NODES)
            self.assertEqual(node, "old-agent")
            self.assertIn("NOT on Core's node release (sandboxed-node 930c79ca13fa)", note)
            self.assertIsNone(canary.remote_node([], self.RELEASE)[0])
        with patch.object(canary, "NODE", "uruk"):
            node, why = canary.remote_node(self.NODES, self.RELEASE)
            self.assertIsNone(node)
            self.assertIn("not an online remote node", why)
        with patch.object(canary, "NODE", "federation"):
            self.assertIsNone(canary.remote_node(self.NODES)[0])
        with patch.object(canary, "NODE", "ashur"):
            self.assertEqual(canary.remote_node(self.NODES, self.RELEASE), ("ashur", "ORB_CANARY_NODE"))
        with patch.object(canary, "NODE", "none"):
            self.assertIsNone(canary.remote_node(self.NODES)[0])

    def test_each_cooling_fault_has_its_own_account(self):
        clean = {canary.fault_model(m).split("/")[0] for m in ("fault-ok", "fault-stall-3000")}
        cooling = [canary.fault_model(m).split("/")[0] for m in canary.ERR_PROVIDERS]
        self.assertEqual(clean, {canary.PROVIDER})
        self.assertEqual(len(set(cooling)), len(cooling))
        self.assertNotIn(canary.PROVIDER, cooling)
        for name in cooling:  # Core addresses a custom provider by the alphanumeric slug of its name
            self.assertTrue(name.isalnum() and name.islower(), name)

    def test_impact_accumulates_and_unknown_paths_escalate(self):
        for paths in ([], ["orb/src/view.ts", str(Path("docs") / "note.md")]):
            self.assertEqual(canary.impact(paths), (["codex"], False))
        self.assertEqual(canary.impact(["lean/OrbCore/pi/orb-extension/index.ts"]), (["codex", "pi"], False))
        self.assertEqual(canary.impact(["lean/OrbCore/OrbCore/antigravity_workspace_turn.py"]),
                         (["codex", "antigravity"], False))
        self.assertEqual(canary.impact(["deploy/new", "orb/src/view.ts"], True),
                         (list(canary.DETERMINISTIC) + ["antigravity"], True))
        self.assertEqual(canary.promotion_plan("missing", "unknown"),
                         (list(canary.DETERMINISTIC) + ["antigravity"], True))

    def test_complete_production_diff_includes_earlier_and_deleted_paths(self):
        with tempfile.TemporaryDirectory() as repo, contextlib.chdir(repo):
            def git(*args):
                return subprocess.check_output(["git", "-c", "user.name=Test", "-c", "user.email=t@example.org",
                                                "-c", "commit.gpgsign=false", *args], text=True).strip()
            git("init", "--quiet")
            path = Path("lean/OrbCore/OrbCore/Control.lean")
            path.parent.mkdir(parents=True)
            path.write_text("Antigravity")
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            path.unlink()
            git("commit", "-qam", "remove shared Antigravity code")
            Path("docs").mkdir()
            (Path("docs") / "note.md").write_text("doc")
            git("add", ".")
            git("commit", "-qm", "docs")
            self.assertEqual(canary.promotion_plan(base, git("rev-parse", "HEAD")),
                             (list(canary.DETERMINISTIC) + ["antigravity"], True))

    def test_live_quota_is_unverified_and_other_failures_block(self):
        def run(outcome, retry=(201, {"id": "m"}, {}), harness="antigravity"):
            res = canary.Result()
            with patch.object(canary, "create", side_effect=[(201, {"id": "m"}, {}), retry]), \
                    patch.object(canary, "wait_first_turn", return_value=outcome):
                canary.launch_matrix(res, [], [("remote", "uruk")], [harness])
            return res
        quota = ("error", "status=failed Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 94h8m59s).")
        result = run(quota)
        self.assertEqual(result.failed, 0)
        self.assertIn("unverified:", result.lines[0])
        self.assertEqual(run(quota, harness="codex").failed, 1)
        self.assertEqual(run(("error", "status=failed 429")).failed, 1)
        self.assertEqual(run(("error", "status=failed invalid credentials")).failed, 1)
        self.assertEqual(run(("turn", "OK")).failed, 0)
        for retry in [(502, {}, {}), (200, {}, {}), (201, {"id": "other"}, {})]:
            self.assertEqual(run(("turn", "OK"), retry).failed, 1)

    def test_native_crash_blocks_deployment_even_after_reply_or_cleanup(self):
        reply = {"event_type": "assistant_message", "content": canary.REPLY_TEXT}
        crash = {"event_type": "error", "content": "codex exited with code 132"}
        cleanup = {"event_type": "error", "content": "cleanup error"}
        for page in ([crash, cleanup], [reply, crash], [reply, cleanup, crash],
                     [reply, {"event_type": "error", "content": "Remote job failed (exit_code=139)"}],
                     [reply, {"event_type": "error", "content": "x" * 250 + " SIGABRT " + SECRET}]):
            def api(method, path, **kwargs):
                if "/events?" in path:
                    return 200, page, {"X-Has-More": "false"}
                return 200, {"status": "failed"}, {}
            with self.subTest(page=page), contextlib.ExitStack() as stack:
                for name, result in dict(admin_token="", wait_health={"build": "a" * 40},
                                         remote_node=("nippur", "fixture"), ghost_check=None, cleanup=None,
                                         create=(201, {"id": "m"}, {}), ensure_fault_provider=True,
                                         promotion_plan=(["codex"], False)).items():
                    stack.enter_context(patch.object(canary, name, return_value=result))
                stack.enter_context(patch.object(canary, "call", api))
                out = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
                self.assertEqual(canary.main(["--no-restart", "--sha", "a" * 40, "--deployed", "b" * 40]), 42)
                self.assertNotIn(SECRET, out.getvalue())

    def test_drain_past_reply_before_passing_and_retry_missing_page(self):
        reply = {"sequence": 8, "event_type": "assistant_message", "content": canary.REPLY_TEXT}
        crash = {"sequence": 10, "event_type": "error", "content": "native SIGSEGV"}
        for more in ("true", "false"):
            with self.subTest(more=more), patch.object(canary.time, "sleep"), patch.object(
                    canary, "call", side_effect=[
                        (200, {"status": "completed" if more == "true" else "active"}, {}),
                        (200, [reply], {"X-Has-More": more}),
                        (200, {"status": "completed"}, {}), (503, {}, {}),
                        (200, {"status": "completed"}, {}), (200, [crash], {"x-has-more": "false"}),
                    ]) as api:
                self.assertEqual(canary.wait_first_turn("m", 2), ("error", "SIGSEGV"))
                for i, cursor in ((1, 0), (3, 8), (5, 8)):
                    self.assertIn(f"since_seq={cursor}&", api.call_args_list[i].args[1])

    def test_reply_mentioning_signal_is_not_a_crash_and_survives_status_lag(self):
        reply = {"sequence": 8, "event_type": "assistant_message", "content": canary.REPLY_TEXT + " SIGILL"}
        with patch.object(canary.time, "sleep"), patch.object(canary, "call", side_effect=[
                (200, {"status": "active"}, {}), (200, [reply], {}),
                (200, {"status": "completed"}, {}), (200, [], {})]):
            self.assertEqual(canary.wait_first_turn("m", 2), ("turn", reply["content"]))

    def test_nonadvancing_page_never_certifies_reply(self):
        reply = {"event_type": "assistant_message", "content": canary.REPLY_TEXT}
        with patch.object(canary, "call", side_effect=[
                (200, {"status": "completed"}, {}), (200, [reply], {"X-Has-More": "true"})]):
            self.assertEqual(canary.wait_first_turn("m", 2)[0], "error")

    def test_antigravity_turn_counts_any_reply(self):
        reply = [{"event_type": "assistant_message", "content": "Ready whenever you are!"}]
        with patch.object(canary, "turn_page", lambda mid, since: (reply, False)), \
                patch.object(canary, "call", lambda *a, **k: (200, {"status": "awaiting_user"}, {})), \
                patch.object(canary.time, "sleep", lambda s: None):
            self.assertEqual(canary.wait_first_turn("m", 0.01, any_reply=True)[0], "turn")
            self.assertEqual(canary.wait_first_turn("m", 0.01)[0], "timeout")


if __name__ == "__main__":
    unittest.main()
