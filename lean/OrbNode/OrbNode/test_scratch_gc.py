"""Replay the exact embedded storage adapter against disposable SQLite receipts."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid

import scratch_gc as gc


@unittest.skipUnless(sys.platform == "linux", "mount identity requires procfs")
class ScratchLifecycle(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.parent = self.work / ".scratch"
        self.parent.mkdir()
        self.db = sqlite3.connect(self.work / "jobs.db", isolation_level=None)
        self.addCleanup(self.db.close)
        self.db.execute("""CREATE TABLE node_scratch(
            id TEXT PRIMARY KEY, retired_name TEXT, parent_identity TEXT,
            directory_identity TEXT, retired_at TEXT, node_boot_epoch INTEGER,
            claim_seq INTEGER)""")
        self.now = 1800000000

    def claim(self, age):
        sid = str(uuid.uuid4())
        name = f".retire-{sid}-{uuid.uuid4()}"
        root = self.parent / name
        root.mkdir()
        (root / "tmp").mkdir()
        (root / "tmp" / "obj").write_bytes(b"x" * 8192)
        stamp = None if age is None else time.strftime(
            "%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.now - age))
        self.db.execute("INSERT INTO node_scratch VALUES (?,?,?,?,?,?,?)", (
            sid, name, gc.ident(self.parent.stat()), gc.ident(root.stat()), stamp, 1, -5))
        return root

    def sweep(self, grace, cursor=0):
        with gc.directory(None, str(self.parent)) as p:
            return gc.collect(self.db, p, self.now, grace, cursor, time.monotonic() + 2)

    @unittest.skipIf(os.geteuid() == 0, "offline retirement prohibits root")
    @patch("retire_elan.offline")
    def test_explicit_idle_elan_retirement(self, offline):
        from retire_elan import retire

        self.db.execute("CREATE TABLE jobs (state TEXT)")
        self.db.execute("INSERT INTO jobs VALUES ('running')")
        home = self.work / "caches" / "elan"
        tools = home / "toolchains"
        release = tools / "leanprover--lean4---v4.33.1"
        (release / "bin").mkdir(parents=True)
        (release / "bin" / "lean").write_text("no execution")
        os.utime(release, (1, 1))
        (tools / "leanprover--lean4---v4.37.1").mkdir()
        settings = home / "settings.toml"
        settings.write_text('default_toolchain = "leanprover/lean4:v4.37.1"')
        with self.assertRaisesRegex(RuntimeError, "unsettled"):
            retire(self.work, "v4.33.1", True)
        self.db.execute("UPDATE jobs SET state='completed'")
        repo = self.work / "paused" / "src"
        repo.mkdir(parents=True)
        (repo / "lean-toolchain").write_text("leanprover/lean4:v4.33.1")
        with self.assertRaisesRegex(RuntimeError, "pinned"):
            retire(self.work, "v4.33.1", True)
        (repo / "lean-toolchain").write_text("leanprover/lean4:v4.37.1")
        self.assertFalse(retire(self.work, "v4.33.1")["applied"])
        self.assertTrue(release.exists())
        self.assertTrue(retire(self.work, "v4.33.1", True)["applied"])
        self.assertFalse(release.exists())
        self.assertTrue((tools / "leanprover--lean4---v4.37.1").exists())
        self.assertGreaterEqual(offline.call_count, 4)

    def test_fresh_first_page_is_not_global_pressure_evidence(self):
        self.claim(60)
        self.claim(6 * 3600)
        with patch.object(gc, "BATCH", 1):
            first = self.sweep(-1)
        self.assertEqual(first["aged"], 0)
        self.assertTrue(first["pending_aged"])

    def test_linger_exempts_only_manager_identity(self):
        from retire_elan import manager_resident
        proc = self.work / "process"
        proc.mkdir()
        uid = os.geteuid()
        (proc / "comm").write_text("(sd-pam)")
        (proc / "cgroup").write_text(f"0::/user.slice/user-{uid}.slice/user@{uid}.service/init.scope")
        self.assertTrue(manager_resident(proc))
        (proc / "comm").write_text("lean")
        self.assertFalse(manager_resident(proc))
        (proc / "comm").write_text("systemd")
        (proc / "cgroup").write_text("0::/job.scope")
        self.assertFalse(manager_resident(proc))

    def test_age_and_actual_adapter(self):
        old = self.claim(72 * 3600)
        fresh = self.claim(6 * 3600 - 1)
        active = self.claim(None)
        external = self.work / "saved"
        external.write_text("persistent")
        (old / "link").symlink_to(external)
        untouched = self.parent / "job-new-owner"
        untouched.mkdir()
        stats = self.sweep(-1)
        self.assertGreater(stats["aged"], 0)
        self.assertGreater(stats["fresh"], 0)
        cmd = [sys.executable, "-I", "-c", Path(gc.__file__).read_text(),
               str(self.work), str(self.now), "72", "0"]
        self.assertGreater(json.loads(subprocess.check_output(cmd))["remaining"], 0)
        self.assertFalse(old.exists())
        self.sweep(6)
        self.assertTrue(fresh.exists())
        self.sweep(0)
        self.assertFalse(fresh.exists())
        self.assertTrue(active.exists())
        self.assertTrue(untouched.exists())
        self.assertEqual(external.read_text(), "persistent")

    def test_replacement_bad_claim_and_mount(self):
        changed = self.claim(900000)
        changed.rename(self.parent / "moved")
        changed.mkdir()
        external = self.claim(900000)
        self.db.execute("UPDATE node_scratch SET retired_name='../escape' WHERE retired_name=?",
                        (external.name,))
        mount = self.claim(900000)
        with patch.object(gc, "mount", side_effect=[1, 2]):
            self.assertEqual(self.sweep(0)["refused"], 3)
        self.assertTrue(changed.exists())
        self.assertTrue(external.exists())
        self.assertTrue(mount.exists())

    def test_restart_after_remove_and_cursor(self):
        removed = self.claim(900000)
        (removed / "tmp" / "obj").unlink()
        (removed / "tmp").rmdir()
        removed.rmdir()
        self.claim(None)
        last = self.claim(900000)
        with patch.object(gc, "BATCH", 2):
            first = self.sweep(0)
            self.assertTrue(last.exists())
            self.sweep(0, first["cursor"])
        self.assertFalse(last.exists())
        self.assertEqual(self.db.execute(
            "SELECT count(*) FROM node_scratch WHERE retired_name IS NOT NULL").fetchone()[0], 1)


if __name__ == "__main__":
    unittest.main()
