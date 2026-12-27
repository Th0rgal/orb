#!/usr/bin/env python3
"""Unit and differential regression tests for scripts/gen_orb_kernel_leannative_ll.py."""
from __future__ import annotations

import ctypes
import json
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import gen_orb_kernel_leannative_ll as gen_ll  # noqa: E402


class TestLeanNativeLl(unittest.TestCase):
    def test_scalar_import_rejects_wrong_target_unknown_calls_and_dropped_probes(self) -> None:
        functions = [{"name": "orb_foo", "params": [{"type": "uint64_t"}]}]
        header = 'target triple = "aarch64-unknown-linux-gnu"\n'
        module = header + "define ccc i64 @l_probe__orb__foo(i64 %v0) {\n  ret i64 %v0\n}\n"
        self.assertIn("@probe_orb_foo", gen_ll.scalar_probes([module], functions, "aarch64"))
        for parts in ([], [header], [module, module], [module.replace("aarch64", "x86_64")],
                      [module.replace("i64 %v0)", "i32 %v0)")],
                      [module.replace("ret i64", "call void @external()\n  ret i64")]):
            with self.subTest(parts=parts), self.assertRaises(ValueError):
                gen_ll.scalar_probes(parts, functions, "aarch64")

    def test_scalar_import_accepts_only_the_unsigned_widening_call(self) -> None:
        functions = [{"name": "orb_foo", "params": [{"type": "uint64_t"}]}]
        module = ('target triple = "aarch64-unknown-linux-gnu"\n'
                  "define ccc i64 @l_probe__orb__foo(i64 %v0) {\n  %b = trunc i64 %v0 to i8\n"
                  "  %w = call i32 @lean_native_rt_uint8_to_uint32(ARG)\n"
                  "  %r = zext i32 %w to i64\n  ret i64 %r\n}\n")
        for arg in ("i8 %b", "i8 zeroext %b"):
            with self.subTest(arg=arg):
                self.assertIn("%w = zext i8 %b to i32",
                              gen_ll.scalar_probes([module.replace("ARG", arg)], functions, "aarch64"))
        for bad in (module.replace("ARG", "i8 signext %b"),
                    module.replace("ARG", "i8 zeroext %b").replace("uint8_to_uint32", "box")):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                gen_ll.scalar_probes([bad], functions, "aarch64")

    @unittest.skipUnless(sys.platform == "linux", "the Android kernel uses freestanding ELF")
    def test_packaged_kernel_matches_lean_recovery_vectors(self) -> None:
        abi = {"aarch64": "arm64-v8a", "arm64": "arm64-v8a", "x86_64": "x86_64"}.get(platform.machine())
        if not abi:
            self.skipTest("no packaged ABI for this host")
        so = ROOT / "android_dashboard/app/src/main/jniLibs" / abi / "liborb_kernel.so"
        kernel = ctypes.CDLL(str(so)).orb_recover_answer_step
        kernel.argtypes = [ctypes.c_uint8] * 4 + [ctypes.c_uint64] * 8
        kernel.restype = ctypes.c_uint8
        cases = json.loads((ROOT / "shared/orb-spec/fixtures/answer-recovery.json").read_text())["cases"]
        self.assertTrue(cases)
        for case in cases:
            with self.subTest(name=case["name"]):
                self.assertEqual(kernel(*case["tags"], *map(int, case["words"])), case["code"])

    @unittest.skipUnless(sys.platform == "linux", "the Android kernel uses freestanding ELF")
    def test_packaged_jni_matches_lean_send_vectors(self) -> None:
        abi = {"aarch64": "arm64-v8a", "arm64": "arm64-v8a", "x86_64": "x86_64"}.get(platform.machine())
        if not abi:
            self.skipTest("no packaged ABI for this host")
        so = ROOT / "android_dashboard/app/src/main/jniLibs" / abi / "liborb_kernel.so"
        kernel = ctypes.CDLL(str(so)).Java_sh_sandboxed_dashboard_orb_OrbKernel_orbSendReconcileStep
        kernel.argtypes = [ctypes.c_void_p] * 2 + [ctypes.c_int32] * 6 + [ctypes.c_int64] * 2
        kernel.restype = ctypes.c_int32
        cases = json.loads((ROOT / "shared/orb-spec/fixtures/send-reconciliation.json").read_text())["cases"]
        self.assertTrue(cases)
        for case in cases:
            with self.subTest(name=case["name"]):
                self.assertEqual(kernel(None, None, *case["tags"], *map(int, case["words"])), case["code"])
        # Invalid flags must be refused before narrowing, even when the low byte matches.
        for index in range(6):
            args = [1, 0, 1, 1, 1, 1, 0, 0]
            args[index] += 256
            self.assertEqual(kernel(None, None, *args), 255)

    def test_committed_ll_check_passes(self) -> None:
        self.assertEqual(gen_ll.check_ir_files(), 0)

    def test_zero_heap_or_external_runtime_declarations_in_committed_ll(self) -> None:
        for ll_path in (gen_ll.OUT_X86_64, gen_ll.OUT_AARCH64):
            text = ll_path.read_text()
            self.assertNotIn("declare noalias ptr @malloc", text)
            self.assertNotIn("declare void @free", text)
            self.assertNotIn("declare void @llvm.memcpy", text)
            self.assertNotIn('"target-cpu"=', text)
            self.assertNotIn('"target-features"=', text)

    def test_negative_symbol_hygiene_rejects_undefined_and_extra_exports(self) -> None:
        clang = shutil.which("clang")
        self.assertIsNotNone(clang)
        expected = {fn["name"] for fn in gen_ll.load_manifest()}
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            bad_ll = tmp_dir / "bad_extra.ll"
            bad_ll.write_text(
                gen_ll.OUT_X86_64.read_text()
                + "\ndefine dso_local i64 @unexpected_rogue_export() {\n  ret i64 42\n}\n"
            )
            bad_obj = tmp_dir / "bad_extra.o"
            subprocess.run(
                [
                    clang,
                    "--target=x86_64-unknown-linux-gnu",
                    "-Wno-override-module",
                    "-O2",
                    "-fPIC",
                    "-c",
                    str(bad_ll),
                    "-o",
                    str(bad_obj),
                ],
                check=True,
            )
            with self.assertRaises(AssertionError):
                gen_ll.verify_object_symbols(bad_obj, expected, macos=False)

            undef_ll = tmp_dir / "bad_undef.ll"
            undef_ll.write_text(
                gen_ll.OUT_X86_64.read_text()
                + "\ndeclare i64 @rogue_external_import()\n"
                + "define dso_local i64 @rogue_caller() {\n"
                + "  %v = call i64 @rogue_external_import()\n"
                + "  ret i64 %v\n}\n"
            )
            undef_obj = tmp_dir / "bad_undef.o"
            subprocess.run(
                [
                    clang,
                    "--target=x86_64-unknown-linux-gnu",
                    "-Wno-override-module",
                    "-O0",
                    "-fPIC",
                    "-c",
                    str(undef_ll),
                    "-o",
                    str(undef_obj),
                ],
                check=True,
            )
            with self.assertRaises(AssertionError):
                gen_ll.verify_object_symbols(undef_obj, expected, macos=False)

    def test_stamp_matches_sources(self) -> None:
        stamp = json.loads(gen_ll.STAMP_JSON.read_text())
        self.assertEqual(stamp, gen_ll.compute_stamp_payload())


if __name__ == "__main__":
    unittest.main()
