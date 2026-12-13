"""Exercise the actual native compiler setup without compiling Lean."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ACTION = Path(__file__).resolve().parents[1] / ".github/actions/setup-turbo-lean"
COMPILER = ACTION / "linux-compiler.sh"


class NativeCompiler(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = dict(os.environ, PATH=f"{self.root}:{os.environ['PATH']}",
                        RUNNER_TEMP=tmp.name, GITHUB_PATH=str(self.root / "path"),
                        GITHUB_ENV=str(self.root / "env"), ARCH="x86_64",
                        NOTE="x86 ISA needed: x86-64-baseline")
        for cmd, body in {
            "uname": 'echo "$ARCH"',
            "readelf": 'test "$1" = -n || exit 1; echo "$NOTE"',
            "ccache": 'echo "$@" >> "$RUNNER_TEMP/calls"; cat >/dev/null',
        }.items():
            tool = self.root / cmd
            tool.write_text("#!/bin/sh\n" + body + "\n")
            tool.chmod(0o755)

    def setup_compilers(self):
        script = COMPILER.read_text().replace("/usr/bin/ccache", "ccache")
        return subprocess.run(["bash", "-c", script], env=self.env, text=True, capture_output=True)

    def test_both_entry_points_link_at_baseline(self):
        result = self.setup_compilers()
        self.assertEqual(result.returncode, 0, result.stderr)
        clang, cc = (self.root / "calls").read_text().splitlines()
        self.assertTrue(clang.startswith("/usr/bin/clang -fbracket-depth=4096 "))
        self.assertTrue(cc.startswith("/usr/bin/cc "))
        for call in (clang, cc):
            self.assertIn("-march=x86-64 -mtune=generic -x c - -o ", call)
        self.assertEqual((self.root / "env").read_text().strip(), f"LEAN_CC={self.root}/orb-cc/clang")
        self.assertEqual((self.root / "path").read_text().strip(), f"{self.root}/orb-cc/path")

    def test_optional_isa_used_is_not_a_loader_requirement(self):
        self.env["NOTE"] = "x86 ISA needed: x86-64-baseline\nx86 ISA used: x86-64-v3"
        result = self.setup_compilers()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_incompatible_or_unconfirmed_crt_fails_before_restore(self):
        for note in ("", "x86 ISA needed: x86-64-baseline, x86-64-v2, x86-64-v3",
                     "x86 ISA needed: x86-64-baseline\nx86 ISA needed: x86-64-v4"):
            with self.subTest(note=note):
                self.env["NOTE"] = note
                result = self.setup_compilers()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("runner CRT", result.stderr)

    def test_arm_keeps_its_compiler_target(self):
        self.env["ARCH"] = "aarch64"
        result = self.setup_compilers()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("-march", (self.root / "orb-cc/clang").read_text())
        self.assertFalse((self.root / "path").exists())

    def test_all_native_restore_prefixes_include_the_producer(self):
        setup = (ACTION / "action.yml").read_text()
        self.assertLess(setup.index("bash .github/actions/setup-turbo-lean/linux-compiler.sh"),
                        setup.index("- name: Restore native C compiler cache"))
        for family in ("lean-build-", "orb-cc-v2-"):
            keys = [line for line in setup.splitlines() if family in line]
            self.assertTrue(keys)
            for key in keys:
                self.assertIn("hashFiles('.github/actions/setup-turbo-lean/linux-compiler.sh')", key)
