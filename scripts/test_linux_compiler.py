"""Exercise the actual native compiler setup without compiling Lean."""
import os
import platform
import re
import shutil
import sys
from pathlib import Path
import subprocess
import tempfile
import unittest

ACTION = Path(__file__).resolve().parents[1] / ".github/actions/setup-turbo-lean"
COMPILER = ACTION / "linux-compiler.sh"


class SocketInterrupt(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "linux", "Linux node signal regression")
    def test_interrupted_socket_wait(self):
        src = ACTION.parents[2] / "lean/OrbNode/tests/socket_interrupt.c"
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "socket_interrupt"
            subprocess.run(["cc", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                            str(src), "-o", str(exe)], check=True)
            subprocess.run([exe], check=True, timeout=5)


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
            self.assertIn("-x c - -o ", call)
            self.assertIn("-march=x86-64 -mtune=generic", call)
            self.assertGreater(call.index("-march="), call.index("-o "))
        self.assertEqual((self.root / "env").read_text().strip(), f"LEAN_CC={self.root}/orb-cc/clang")
        self.assertEqual((self.root / "path").read_text().strip(), f"{self.root}/orb-cc/path")

    @unittest.skipUnless(platform.machine() == "x86_64" and Path("/usr/bin/clang").exists(),
                         "requires the Linux CI compilers")
    def test_feature_overrides_cannot_survive_the_wrapper(self):
        (self.root / "ccache").write_text('#!/bin/sh\nexec "$@"\n')
        result = self.setup_compilers()
        self.assertEqual(result.returncode, 0, result.stderr)
        for driver in ("clang", "path/cc"):
            macros = subprocess.check_output(
                [self.root / "orb-cc" / driver, "-mavx2", "-mavx512f", "-mbmi", "-mbmi2",
                 "-mfma", "-mf16c", "-mlzcnt", "-mmovbe", "-dM", "-E", "-x", "c", "-"],
                env=self.env, input="", text=True)
            self.assertIn("#define __SSE2__ 1", macros)
            self.assertNotRegex(macros, r"#define __(?:AVX\w*|BMI2?|FMA|F16C|LZCNT|MOVBE)__")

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


# Check only our own objects. Linked libraries may contain CPU-dispatched
# implementations that are never executed on an Ivy Bridge machine.
ROOT = ACTION.parents[2]
CABI = ROOT / "shared/orb-spec/cabi"
UNSAFE_INSTRUCTION = re.compile(
    r"^\s*[0-9a-f]+:\s+(?:v\w+|k\w+|(?:andn|bextr|blsi|blsmsk|blsr|bzhi|mulx|"
    r"pdep|pext|rorx|sarx|shlx|shrx|tzcnt|lzcnt|movbe)[bwlq]?)\b|\bzmm\d+\b",
    re.MULTILINE | re.IGNORECASE,
)


class PortableX86(unittest.TestCase):
    def test_build_inputs(self):
        unsafe = re.compile(
            r"(?:-march|-mcpu|-mtune|target-cpu)(?:=|\s+)(?!(?:x86-64|generic|armv8-a|mvp)(?![\w-]))"
            r"|-(?:mavx|mbmi|mfma|mlzcnt|mmovbe|mabm|msse[34]|mssse3)"
            r"|(?:-mattr|target-feature)s?=[^\s]*\+(?:avx|bmi|fma|lzcnt|movbe)"
        )
        tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT, text=True)
        for name in tracked.rstrip("\0").split("\0"):
            path = ROOT / name
            if (path.name in {"lakefile.lean", "lakefile.toml", "Dockerfile", "Makefile", "config.toml"}
                    or path.suffix in {".sh", ".nix", ".yml", ".rs", ".c", ".h"}
                    or (path.is_relative_to(ROOT / "scripts") and not path.name.startswith("test_")
                        and path.suffix in {"", ".py"})):
                with self.subTest(path=path):
                    self.assertNotRegex(path.read_text(errors="replace"), unsafe)
        ir = (CABI / "orb_kernel_leannative_x86_64.ll").read_text()
        self.assertNotRegex(ir, r'llvm\.x86\.|"(?:target-cpu|target-features|tune-cpu)"=')

    def test_detector(self):
        for op in ("vperm2i128", "mulx", "shlx", "shrx", "sarx", "bzhi", "pdep", "pext",
                   "vfmadd132pd", "andn", "blsr", "movbe", "lzcnt", "kmovw", "op %zmm15"):
            self.assertRegex(f"  13f:  {op} %eax", UNSAFE_INSTRUCTION)
        self.assertNotRegex("  123:  call 0 <version>\n  ab:  andnps %xmm0,%xmm1", UNSAFE_INSTRUCTION)

    @unittest.skipUnless(platform.machine().lower() in {"x86_64", "amd64"} and shutil.which("objdump"),
                         "needs x86-64 objdump")
    def test_baseline_objects(self):
        sys.path.insert(0, str(ROOT / "scripts"))
        self.addCleanup(sys.path.pop, 0)
        from gen_orb_kernel_leannative_ll import X86_FLAGS
        self.assertEqual(X86_FLAGS, ["-march=x86-64", "-mtune=generic"])
        with tempfile.TemporaryDirectory() as tmp:
            # Lean's bundled clang lacks standalone C resource headers.
            clang = "/usr/bin/clang" if Path("/usr/bin/clang").exists() else "clang"
            objects = []
            sources = [*CABI.glob("*.c"), CABI / "orb_kernel_leannative_x86_64.ll"]
            for source in sources:
                obj = Path(tmp) / (source.name + ".o")
                subprocess.run([clang, "--target=x86_64-unknown-linux-gnu", *X86_FLAGS,
                                "-ffreestanding", "-O3", "-fPIC", "-c", source, "-o", obj], check=True)
                objects.append(obj)
            # policy-lint installs the pinned Lean distribution on PATH.
            # Standalone kernel checks can also run without Lean installed.
            lean = shutil.which("lean")
            if lean and platform.system() == "Linux":
                include = Path(lean).parent.parent / "include"
                if (include / "lean/lean.h").exists():
                    node = Path(tmp) / "orb_node_posix.o"
                    subprocess.run([clang, *X86_FLAGS, "-std=gnu11", "-O3", "-fPIC", "-I", include,
                                    "-c", ROOT / "lean/OrbNode/c/orb_node_posix.c", "-o", node], check=True)
                    objects.append(node)
            android = ROOT / "android_dashboard/app/src"
            objects.extend([android / "main/jniLibs/x86_64/liborb_kernel.so",
                            android / "test/resources/jni/liborb_kernel.so"])
            for obj in objects:
                with self.subTest(obj=obj):
                    asm = subprocess.check_output(["objdump", "-d", "--no-show-raw-insn", obj], text=True)
                    self.assertRegex(asm, r"(?m)^\s*[0-9a-f]+:\s+[a-z]")
                    match = UNSAFE_INSTRUCTION.search(asm)
                    if match:
                        self.fail(f"{obj}: unexpected instruction {match.group().strip()}")
