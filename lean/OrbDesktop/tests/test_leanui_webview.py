#!/usr/bin/env python3
"""Integration tests for LeanUI.WebView (zero-GTK WPE/SW WebView shim & Lean API)."""

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
LEAN_UI = ROOT / "lean" / "OrbDesktop" / ".lake" / "packages" / "lean-ui"
if not (LEAN_UI / "c" / "lean_ui_webview.c").is_file():
    subprocess.run(["bash", str(ROOT / "scripts" / "ensure_lean_ui.sh")], cwd=ROOT, check=True)
C_DIR = LEAN_UI / "c"


class LeanUIWebViewTests(unittest.TestCase):
    def test_01_webview_c_shims_under_220_loc(self):
        for name in ("lean_ui_webview.c", "lean_ui_webview_ipc.c", "lean_ui_webview_spawn.c"):
            p = C_DIR / name
            self.assertTrue(p.exists(), f"missing {p}")
            loc = len(p.read_text(encoding="utf-8").splitlines())
            self.assertLessEqual(loc, 220, f"{name} has {loc} lines (> 220)")

    def test_02_no_gtk_dependency_in_webview_shims(self):
        for name in ("lean_ui_webview.c", "lean_ui_webview_ipc.c", "lean_ui_webview_spawn.c"):
            src = (C_DIR / name).read_text(encoding="utf-8")
            self.assertNotIn("gtk/gtk.h", src)
            self.assertNotIn("webkit2/webkit2.h", src)

    def test_03_native_binary_self_test_includes_webview(self):
        bin_path = os.environ.get(
            "ORB_LEANUI_TEST_BINARY",
            str(ROOT / "target" / "native" / "orb-desktop-native"),
        )
        if not os.path.exists(bin_path):
            self.skipTest(f"orb-desktop-native not built at {bin_path}")
        env = os.environ.copy()
        env["ORB_WEBVIEW_BACKEND"] = "software"
        res = subprocess.run([bin_path, "--self-test"], env=env, capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        self.assertIn("orb-desktop self-test: ok", res.stdout)


if __name__ == "__main__":
    unittest.main()
