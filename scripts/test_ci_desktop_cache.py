"""Disposable Linux desktop cache corruption and restore-policy regressions."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("ci_desktop_cache.py").resolve()


class DesktopPair(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.bins = self.root / "target/debug"
        self.bins.mkdir(parents=True)
        self.cache = self.root / "cache"
        self.output = self.root / "output"
        self.reference = {"orb-locald": b"#!/bin/sh\necho locald\n",
                          "sandboxed-mcp": b"#!/bin/sh\necho mcp\n"}
        self.build()
        self.invoke("pack")
        for name in self.reference:
            (self.bins / name).unlink()

    def build(self):
        for name, data in self.reference.items():
            (self.bins / name).write_bytes(data)
            (self.bins / name).chmod(0o755)

    def invoke(self, action, **overrides):
        self.output.write_text("")
        env = dict(os.environ, GITHUB_OUTPUT=str(self.output), RUNNER_OS="Linux", RUNNER_ARCH="X64",
                   DESKTOP_BUILD_HASH="a" * 64)
        run = subprocess.run([sys.executable, SCRIPT, action, self.cache], cwd=self.root,
                             env=env | overrides, check=True, capture_output=True, text=True)
        if action == "restore":
            outcome = self.output.read_text().strip()
            self.assertIn(outcome, ("usable=true", "usable=false"))
            if outcome == "usable=false":
                self.assertIn("restore rejected", run.stdout)
            return outcome == "usable=true"

    def test_artifact_transport_loses_permissions_only(self):
        for name in self.reference:
            (self.cache / name).chmod(0o644)
        self.assertTrue(self.invoke("restore"))
        for name, data in self.reference.items():
            self.assertEqual((self.bins / name).read_bytes(), data)
            self.assertTrue(os.access(self.bins / name, os.X_OK))

    def test_one_bit_in_second_file_rebuilds_both_before_republishing(self):
        path = self.cache / "sandboxed-mcp"
        broken = bytearray(path.read_bytes())
        broken[-1] ^= 1
        path.write_bytes(broken)
        self.assertFalse(self.invoke("restore"))
        self.assertEqual(list(self.bins.iterdir()), [])
        self.build()
        self.invoke("pack")
        self.assertTrue(self.invoke("restore"))
        for name, data in self.reference.items():
            self.assertEqual((self.cache / name).read_bytes(), data)

    def test_bad_cache_then_clean_promotion_then_repeat_pack(self):
        promotion = self.root / "promotion"
        shutil.copytree(self.cache, promotion)
        (self.cache / "sandboxed-mcp").write_bytes(b"damaged")
        self.assertFalse(self.invoke("restore"))
        self.assertEqual(list(self.bins.iterdir()), [])
        cache, self.cache = self.cache, promotion
        self.assertTrue(self.invoke("restore"))
        self.cache = cache
        self.invoke("pack")
        self.invoke("pack")
        for name, data in self.reference.items():
            self.assertEqual((self.cache / name).read_bytes(), data)

    def test_other_inputs_architecture_or_os_do_not_cross(self):
        for change in ({"RUNNER_OS": "macOS"}, {"RUNNER_ARCH": "ARM64"}, {"DESKTOP_BUILD_HASH": "b" * 64}):
            self.assertFalse(self.invoke("restore", **change))
        self.assertEqual(list(self.bins.iterdir()), [])

    def test_links_missing_files_and_bad_metadata_are_misses(self):
        target = self.cache / "orb-locald"
        target.unlink()
        self.assertFalse(self.invoke("restore"))
        outside = self.root / "outside"
        outside.write_bytes(self.reference[target.name])
        target.symlink_to(outside)
        self.assertFalse(self.invoke("restore"))
        target.unlink()
        target.write_bytes(outside.read_bytes())
        (self.cache / "manifest.json").write_bytes(b"not-json")
        self.assertFalse(self.invoke("restore"))
        self.assertEqual(list(self.bins.iterdir()), [])

    def test_workflow_requires_validated_restore_before_skipping_build(self):
        text = (SCRIPT.parents[1] / ".github/workflows/ci.yml").read_text()
        job = text.split("\n  orb-desktop-shell:", 1)[1].split("\n  orb-macos-shell:", 1)[0]
        self.assertIn("steps.checked-cache.outputs.usable != 'true' && steps.checked-promotion.outputs.usable != 'true'", job)
        self.assertEqual(job.count("ci_desktop_cache.py restore"), 2)
        self.assertIn("if: steps.desktop-plan.outputs.rebuild == 'true'", job)
        self.assertEqual(job.count("run_orb_desktop_shell == 'true' || steps.desktop-plan.outputs.rebuild == 'true'"), 3)
        save = job.split("Package verified desktop binaries", 1)[1].split("actions/cache/save@v5", 1)[1]
        self.assertIn("github.event_name == 'push' && github.ref == 'refs/heads/master'", save)
        self.assertIn("steps.desktop-bins.outputs.cache-hit != 'true'", save)
        self.assertNotIn("outputs.rebuild", save)
        self.assertIn("env.ORB_COLD_PROJECT != '1'", save)
        self.assertEqual(job.split("id: desktop-plan", 1)[0].count("env.ORB_COLD_PROJECT != '1'"), 2)
        self.assertNotIn("tar -xf", job)


if __name__ == "__main__":
    unittest.main()
