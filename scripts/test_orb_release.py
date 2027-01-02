#!/usr/bin/env python3
"""Offline tests for scripts/orb_release.py (no network, no GitHub)."""
import http.client
import io
import json
import platform
import re
import ssl
import subprocess
import struct
import sys
import tempfile
import unittest
import urllib.error
import zipfile
from email.message import Message
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import orb_release as r  # noqa: E402

TREE = "a" * 40


def x86_elf(isa: int | None = 3, prop: int = 0xC0008002) -> bytes:
    # Minimal ELF64 with a PT_NOTE containing a single GNU property.
    ident = b"\x7fELF\x02\x01\x01".ljust(16, b"\0")
    header = struct.pack("<16sHHIQQQIHHHHHH", ident, 3, 62, 1, 0, 64, 0, 0, 64, 56, 1, 0, 0, 0)
    if isa is None:
        return header + struct.pack("<II6Q", 1, 4, 0, 0, 0, 120, 120, 4096)  # PT_LOAD only
    note = struct.pack("<III4sIIII", 4, 16, 5, b"GNU\0", prop, 4, isa, 0)
    return header + struct.pack("<II6Q", 4, 4, 120, 0, 0, len(note), len(note), 8) + note


def fake_root(tmp: Path) -> Path:
    root = tmp / "repo"
    (root / "lean").mkdir(parents=True)
    (root / "lean" / "lean-toolchain").write_text("leanprover/lean4:v4.36.0\n")
    (root / "lean" / "turbo-lean-revision").write_text("rev\n")
    for rel in r.RELEASE_BINS.values():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(x86_elf())
    return root


def artifact_zip(src: Path, dest: Path, extra: dict | None = None) -> Path:
    with zipfile.ZipFile(dest, "w") as z:
        for f in src.iterdir():
            z.write(f, f.name)
        for name, data in (extra or {}).items():
            z.writestr(name, data)
    return dest


class LeanRuntimeBitScan(unittest.TestCase):
    def test_exact_runtime_symbol_and_encoding(self):
        raw = b"f3 48 0f bc d1"
        name = b"lean_int_trailing_zeros"
        self.assertTrue(r._baseline_bit_scan(name, raw))
        self.assertFalse(r._baseline_bit_scan(name + b"_copy", raw))
        self.assertFalse(r._baseline_bit_scan(b"main", raw))
        self.assertFalse(r._baseline_bit_scan(name, b"f3 48 0f bc d0"))


    def test_cadical_nonzero_scan(self):
        raw = b"f3 0f bc c8"
        name = b"_ZN7CaDiCaL6Solver26transition_to_steady_stateEv"
        self.assertTrue(r._baseline_bit_scan(name, raw))
        self.assertFalse(r._baseline_bit_scan(name + b"_copy", raw))
        self.assertFalse(r._baseline_bit_scan(name, b"f3 48 0f bc d1"))
        self.assertFalse(r._baseline_bit_scan(b"lean_int_trailing_zeros", raw))


class FakeGitHub(r.GitHub):
    def __init__(self, zip_path: Path, head_repo_id: int = 1, run_path: str = r.WORKFLOW_PATH):
        super().__init__("tok", repo="o/orb", opener=object())
        self.zip_path, self.head_repo_id, self.run_path = zip_path, head_repo_id, run_path

    def get_json(self, path):
        if "/actions/artifacts" in path:
            return {"artifacts": [{
                "name": f"orb-release-x86_64-{TREE}", "expired": False, "created_at": "2026-11-30T00:00:00Z",
                "archive_download_url": "https://api.github.com/x/zip",
                "workflow_run": {"id": 7, "repository_id": 1, "head_repository_id": self.head_repo_id}}]}
        return {"path": self.run_path, "html_url": "https://github.com/o/orb/actions/runs/7",
                "head_repository": {"full_name": "o/orb"}, "repository": {"full_name": "o/orb"}}

    def download(self, url, dest, limit=r.MAX_ZIP_BYTES):
        dest.write_bytes(self.zip_path.read_bytes())


@unittest.skipUnless(sys.platform == "linux" and platform.machine() == "x86_64", "Linux x86-64 ELF")
class InstructionChecks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.binary = Path(tmp.name) / "probe"

    def compile(self, source):
        # Only GNU ld writes the baseline ISA note; the lean.ci image defaults to mold.
        subprocess.run(["cc", "-fuse-ld=bfd", "-march=x86-64", "-mtune=generic", "-O2",
                        "-nostdlib", "-Wl,-e,main", "-Wl,-z,x86-64-baseline", "-x", "c", "-", "-o", self.binary],
                       check=True, text=True, input=source)

    def test_baseline_note_does_not_hide_unconditional_bmi(self):
        self.compile("int main(void) { return 0; }")
        r.check_release_isa("portable", self.binary)
        self.compile('int main(void) { __asm__ volatile ("blsr %edi, %eax"); return 0; }')
        notes = subprocess.check_output(["readelf", "-n", self.binary], text=True, env={"LC_ALL": "C"})
        self.assertRegex(notes, r"(?m)x86 ISA needed: x86-64-baseline\s*$")
        with self.assertRaisesRegex(r.ReleaseError, "node.*main.*blsr"):
            r.check_release_isa("node", self.binary)

    def test_evex_and_apx_encodings_with_baseline_note_are_rejected(self):
        # Raw machine-code encodings stay portable across older/newer GNU assemblers while
        # testing exact decoded instruction boundaries (EVEX 0x62 and APX REX2 0xd5, including
        # legacy FS segment override 0x64 before REX2 and cases where objdump omits {evex}/{rex2}).
        fixtures = {
            "evex_vpaddd_ymm": ".byte 0x62, 0xf1, 0x75, 0x28, 0xfe, 0xd0",  # {evex} vpaddd %ymm0,%ymm1,%ymm2
            "apx_rex2_add": ".byte 0xd5, 0x00, 0x01, 0xc1",                 # {rex2 0x0} add %eax,%ecx
            "apx_r16d_add": ".byte 0xd5, 0x40, 0x01, 0xc1",                 # add %r16d,%ecx
            "apx_r17_mov": ".byte 0xd5, 0x48, 0x89, 0xc8",                  # mov %r17,%rax
            "apx_fs_r16_add": ".byte 0x64, 0xd5, 0x48, 0x03, 0x00",         # add %fs:(%rax),%r16
            "apx_evex_ndd_add": ".byte 0x62, 0xf4, 0x6c, 0x18, 0x01, 0xc1", # add %eax,%ecx,%edx
            "apx_evex_nf_add": ".byte 0x62, 0xf4, 0x7c, 0x0c, 0x01, 0xc1",  # {nf} add %eax,%ecx
        }
        for label, insn_bytes in fixtures.items():
            with self.subTest(label=label):
                self.compile(f'int main(void) {{ __asm__ volatile ("{insn_bytes}"); return 0; }}')
                notes = subprocess.check_output(["readelf", "-n", self.binary], text=True, env={"LC_ALL": "C"})
                self.assertRegex(notes, r"(?m)x86 ISA needed: x86-64-baseline\s*$")
                with self.assertRaisesRegex(r.ReleaseError, r"node has a non-baseline x86 instruction: main\b"):
                    r.check_release_isa("node", self.binary)

    def test_dispatch_exception_is_scoped_to_library_variant(self):
        for symbol in ("__memcpy_avx_unaligned_erms", "__gmpn_mul_1_zen", "orb_unsafe_avx2"):
            self.compile('void ' + symbol + '(void) { __asm__ volatile ("mulx %eax, %edi, %esi"); }'
                         'int main(void) { return 0; }')
            if symbol.startswith("orb"):
                with self.assertRaisesRegex(r.ReleaseError, symbol + ".*mulx"):
                    r.check_release_isa("node", self.binary)
            else:
                r.check_release_isa("node", self.binary)

    def test_missing_or_empty_disassembly_fails_closed(self):
        self.binary.write_bytes(x86_elf())
        with self.assertRaisesRegex(r.ReleaseError, "objdump"):
            r.check_release_isa("empty", self.binary)
        with patch.dict("os.environ", {"PATH": ""}), self.assertRaisesRegex(r.ReleaseError, "objdump"):
            r.check_release_instructions("missing", self.binary)


class PackageRoundTrip(unittest.TestCase):
    def setUp(self):
        # Synthetic PT_NOTE fixtures have no executable sections.
        self.enterContext(patch.object(r, "check_release_instructions"))
        self.tmp = Path(tempfile.mkdtemp())
        self.root = fake_root(self.tmp)
        self.out = self.tmp / "out"
        self.manifest = r.package(self.out, TREE, "c" * 40, root=self.root, arch="x86_64")

    def test_fetch_verifies_and_unpacks_executables(self):
        gh = FakeGitHub(artifact_zip(self.out, self.tmp / "a.zip"))
        dest = self.tmp / "releases" / TREE
        doc = r.fetch(gh, TREE, dest, "x86_64")
        self.assertEqual(doc["commit"], "c" * 40)
        for name in r.RELEASE_BINS:
            self.assertTrue((dest / name).stat().st_mode & 0o100, name)
            self.assertEqual(r.sha256_file(dest / name), self.manifest["binaries"][name])

    def test_aarch64_release_carries_only_the_worker(self):
        out = self.tmp / "arm"
        with self.assertRaisesRegex(r.ReleaseError, "expected an aarch64 ELF"):
            r.package(out, TREE, "c" * 40, root=self.root, arch="aarch64")
        for rel in r.AARCH64_BINS.values():
            (self.root / rel).write_bytes(b"\x7fELF\x02\x01" + bytes(12) + b"\xb7\x00" + rel.encode())
        with patch.object(r, "check_release_isa", side_effect=AssertionError("x86 inspection")):
            manifest = r.package(out, TREE, "c" * 40, root=self.root, arch="aarch64")
            self.assertEqual(set(manifest["binaries"]), {"sandboxed-node", "orb-node-test", "sandboxed-mcp", "orb-privd"})
            self.assertEqual(r.verify_and_unpack(out, self.tmp / "installed-arm", TREE, "aarch64")["arch"], "aarch64")
        self.assertFalse((self.tmp / "installed-arm" / "orb-core").exists())
        with self.assertRaisesRegex(r.ReleaseError, "arch"):
            r.verify_and_unpack(out, self.tmp / "installed-x86", TREE, "x86_64")

    def test_a_bad_build_is_never_hidden_by_another_one(self):
        good = artifact_zip(self.out, self.tmp / "good.zip")
        bad = artifact_zip(self.out, self.tmp / "bad.zip", {"evil": "x"})

        class Two(FakeGitHub):
            def __init__(self, answers):
                super().__init__(good)
                self.answers = answers

            def get_json(self, path):
                doc = super().get_json(path)
                if "artifacts" in doc:
                    doc["artifacts"] = [{**doc["artifacts"][0], "created_at": f"2026-11-30T00:00:0{9 - n}Z"}
                                        for n in range(len(self.answers))]
                return doc

            def download(self, url, dest, limit=r.MAX_ZIP_BYTES):
                answer = self.answers.pop(0)
                if isinstance(answer, Exception):
                    raise answer
                dest.write_bytes(answer.read_bytes())

        for second in (good, r.Unreachable("timeout")):
            with self.subTest(second=second), self.assertRaisesRegex(r.ReleaseError, "unexpected artifact contents"):
                r.fetch(Two([bad, second]), TREE, self.tmp / "x", "x86_64")

    def test_builds_of_failed_runs_do_not_hide_an_older_good_one(self):
        class Many(FakeGitHub):
            def get_json(self, path):
                doc = super().get_json(path)
                if "artifacts" in doc:
                    one = doc["artifacts"][0]
                    doc["artifacts"] = [{**one, "created_at": f"2026-11-30T00:00:0{n}Z", "workflow_run": {**one["workflow_run"], "id": n}}
                                        for n in range(6)]
                return doc

            def gate_passed(self, run):
                self.asked = getattr(self, "asked", 0) + 1
                return self.asked == 6

        gh = Many(artifact_zip(self.out, self.tmp / "a.zip"))
        self.assertEqual(r.fetch(gh, TREE, self.tmp / "y", "x86_64", gated=True)["tree"], TREE)

    def test_fetch_rechecks_legacy_release_before_replacing_destination(self):
        node = self.root / r.RELEASE_BINS["sandboxed-node"]
        node.write_bytes(x86_elf(7))
        with patch.object(r, "check_release_isa"):
            r.package(self.out, TREE, "c" * 40, root=self.root, arch="x86_64")
        dest = self.tmp / "installed"
        dest.mkdir()
        (dest / node.name).write_bytes(b"previous")
        with self.assertRaisesRegex(r.ReleaseError, "sandboxed-node.*x86-64-v3"):
            r.verify_and_unpack(self.out, dest, TREE, "x86_64")
        self.assertEqual((dest / node.name).read_bytes(), b"previous")

    def test_tampered_tar_is_rejected(self):
        tar = self.out / r.TAR_NAME
        tar.write_bytes(tar.read_bytes()[:-1] + b"x")
        gh = FakeGitHub(artifact_zip(self.out, self.tmp / "a.zip"))
        with self.assertRaisesRegex(r.ReleaseError, "checksum"):
            r.fetch(gh, TREE, self.tmp / "releases" / TREE, "x86_64")
        self.assertFalse((self.tmp / "releases" / TREE).exists())

    def test_other_tree_arch_and_members_are_rejected(self):
        gh = FakeGitHub(artifact_zip(self.out, self.tmp / "a.zip"))
        with self.assertRaisesRegex(r.ReleaseError, "tree"):
            r.fetch(gh, "b" * 40, self.tmp / "d1", "x86_64")
        with self.assertRaisesRegex(r.ReleaseError, "arch"):
            r.fetch(gh, TREE, self.tmp / "d2", "aarch64")
        gh = FakeGitHub(artifact_zip(self.out, self.tmp / "b.zip", {"../evil": "x"}))
        with self.assertRaisesRegex(r.ReleaseError, "unexpected artifact contents"):
            r.fetch(gh, TREE, self.tmp / "d3", "x86_64")

    def test_fork_and_foreign_workflow_runs_are_ignored(self):
        z = artifact_zip(self.out, self.tmp / "a.zip")
        with self.assertRaisesRegex(r.ReleaseError, "no artifact"):
            r.fetch(FakeGitHub(z, head_repo_id=2), TREE, self.tmp / "d", "x86_64")
        with self.assertRaisesRegex(r.ReleaseError, "not this repository"):
            r.fetch(FakeGitHub(z, run_path=".github/workflows/evil.yml"), TREE, self.tmp / "d", "x86_64")

    def test_rejects_node_isa_above_ivy_bridge_before_writing_release(self):
        for mask in (7, 8, 16):  # baseline + v2 + v3, v4, unrecognized future ISA
            with self.subTest(mask=mask):
                (self.root / r.RELEASE_BINS["sandboxed-node"]).write_bytes(x86_elf(mask))
                out = self.tmp / f"bad-{mask}"
                with self.assertRaisesRegex(r.ReleaseError, "sandboxed-node.*Ivy Bridge"):
                    r.package(out, TREE, "c" * 40, root=self.root, arch="x86_64")
                self.assertFalse((out / r.MANIFEST).exists())
                self.assertFalse((out / r.TAR_NAME).exists())

    def test_rejects_mixed_cache_with_a_compatible_node(self):
        for name in sorted(set(r.RELEASE_BINS) - {"sandboxed-node"}):
            with self.subTest(name=name):
                binary = self.root / r.RELEASE_BINS[name]
                binary.write_bytes(x86_elf(4))
                with self.assertRaisesRegex(r.ReleaseError, f"{name}.*x86-64-v3"):
                    r.package(self.tmp / "mixed", TREE, "c" * 40, root=self.root, arch="x86_64")
                binary.write_bytes(x86_elf())

    def test_isa_used_is_not_a_loader_requirement(self):
        (self.root / r.RELEASE_BINS["sandboxed-node"]).write_bytes(x86_elf(7, 0xC0010002))
        r.package(self.tmp / "used", TREE, "c" * 40, root=self.root, arch="x86_64")

    def test_elf_without_an_isa_note_is_allowed(self):
        (self.root / r.RELEASE_BINS["sandboxed-node"]).write_bytes(x86_elf(None))
        r.package(self.tmp / "no-note", TREE, "c" * 40, root=self.root, arch="x86_64")

    def test_missing_inspector_blocks_x86_packaging(self):
        with patch.dict("os.environ", {"PATH": ""}):
            with self.assertRaisesRegex(r.ReleaseError, "GNU readelf"):
                r.package(self.tmp / "no-readelf", TREE, "c" * 40, root=self.root, arch="x86_64")

    def test_wrong_architecture_fails_inspection(self):
        (self.root / r.RELEASE_BINS["sandboxed-node"]).write_bytes(b"not an ELF")
        with self.assertRaisesRegex(r.ReleaseError, "sandboxed-node"):
            r.package(self.tmp / "invalid", TREE, "c" * 40, root=self.root, arch="x86_64")
        # An x86-64 build must not reach an aarch64 node either.
        (self.root / r.RELEASE_BINS["sandboxed-node"]).write_bytes(x86_elf())
        with self.assertRaisesRegex(r.ReleaseError, "expected an aarch64 ELF for sandboxed-node"):
            r.package(self.tmp / "arm", TREE, "c" * 40, root=self.root, arch="aarch64")

    def test_missing_binary_fails_packaging(self):
        for name in ("orb-privd", "sandboxed-node"):
            with self.subTest(name=name):
                binary = self.root / r.RELEASE_BINS[name]
                binary.unlink()
                with self.assertRaisesRegex(r.ReleaseError, f"missing built binary .*{name}"):
                    r.package(self.tmp / "out2", TREE, "c" * 40, root=self.root, arch="x86_64")
                binary.write_bytes(x86_elf())


class CoreRelease(unittest.TestCase):
    """`fetch --rev`: which commit's build a deploy may install, and what each failure means."""

    DOMAINS = ('[[domain]]\nname = "worker"\npaths = ["lean/node/*"]\njobs = ["test", "node-aarch64"]\n'
               '[[domain]]\nname = "lean"\npaths = ["lean/*"]\njobs = ["test"]\n'
               '[[domain]]\nname = "ci"\npaths = ["ci/*"]\nfull = true\n'
               '[[domain]]\nname = "notes"\npaths = ["notes/*"]\njobs = []\n')

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.git("init", "-q", "-b", "master")
        self.commit({"ci/domains.toml": self.DOMAINS, "lean/Core.lean": "1", "notes/a.md": "1"})

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", *args],
            cwd=self.root, text=True).strip()

    def commit(self, files: dict) -> str:
        for name, text in files.items():
            path = self.root / name
            if text is None:
                path.unlink()
                continue
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "c")
        return self.git("rev-parse", "HEAD")

    def fetched(self, published: dict, arch: str = "x86_64"):
        """The commit whose build is installed. `published` maps a commit to what its lookup raises."""
        rev, asked = self.git("rev-parse", "HEAD"), []
        trees = {r.tree_of(c, cwd=self.root): (c, error) for c, error in published.items()}

        def fetch(gh, tree, dest, arch, gated=False):
            self.assertTrue(gated)
            asked.append(tree)
            commit, error = trees.get(tree, (None, r.NoRelease("none")))
            if error:
                raise error
            return {"commit": commit}

        with patch.object(r, "fetch", fetch), patch("sys.stderr", io.StringIO()):
            return r.fetch_commit(None, rev, self.root / "out", arch, root=self.root)["commit"], len(asked)

    def test_a_commit_without_lean_changes_uses_the_build_it_was_tested_with(self):
        built = self.commit({"lean/Core.lean": "2"})
        for n in range(30):
            self.commit({"notes/a.md": f"v{n}"})
        self.assertEqual(self.fetched({built: None}), (built, 31))
        exact = self.commit({"notes/a.md": "last"})
        self.assertEqual(self.fetched({built: None, exact: None}), (exact, 1), "its own build comes first")

    def test_a_lean_change_never_reaches_back_past_itself(self):
        old = self.commit({"notes/a.md": "2"})
        for change in ({"lean/Core.lean": "2"}, {"lean/New.lean": "1"}, {"lean/Core.lean": None},
                       {"ci/domains.toml": self.DOMAINS + "\n"}, {"unclaimed.txt": "1"}):
            with self.subTest(change=change):
                self.git("reset", "-q", "--hard", old)
                self.commit(change)
                self.commit({"notes/a.md": "3"})
                with self.assertRaises(r.NoRelease):
                    self.fetched({old: None})

    def test_an_arm_worker_is_rebuilt_only_for_its_own_sources(self):
        old = self.commit({"notes/a.md": "2"})
        self.commit({"lean/Core.lean": "2"})
        self.assertEqual(self.fetched({old: None}, "aarch64"), (old, 2))
        with self.assertRaises(r.NoRelease):
            self.fetched({old: None})
        self.commit({"lean/node/Runner.lean": "1"})
        with self.assertRaises(r.NoRelease):
            self.fetched({old: None}, "aarch64")

    def test_moving_a_lean_file_away_counts_as_a_lean_change(self):
        old = self.git("rev-parse", "HEAD")
        self.git("mv", "lean/Core.lean", "notes/Core.lean")
        self.commit({})
        with self.assertRaises(r.NoRelease):
            self.fetched({old: None})

    def test_a_bad_or_unreachable_release_ends_the_search(self):
        old = self.commit({"notes/a.md": "2"})
        new = self.commit({"notes/a.md": "3"})
        for error in (r.ReleaseError("checksum mismatch"), r.Unreachable("timeout")):
            with self.subTest(error=error), self.assertRaises(type(error)) as caught:
                self.fetched({new: error, old: None})
            self.assertNotIsInstance(caught.exception, r.NoRelease)

    def test_binaries_wait_for_the_other_required_checks(self):
        class Runs(r.GitHub):
            def __init__(self, jobs):
                super().__init__("tok", opener=object())
                self.jobs = jobs

            def get_json(self, path):
                return {"jobs": [{"name": n, "conclusion": c} for n, c in self.jobs]}

        run = {"id": 1, "status": "in_progress", "conclusion": None}
        self.assertTrue(Runs([]).gate_passed({"id": 1, "status": "completed", "conclusion": "success"}))
        for jobs, passed in ([[("Test", "success")], False], [[("Test", "success"), ("CI OK", None)], False],
                             [[("CI OK", "failure")], False], [[("Advisory", "failure"), ("CI OK", "success")], True]):
            with self.subTest(jobs=jobs):
                self.assertEqual(Runs(jobs).gate_passed(run), passed)

    def test_every_file_compiled_into_the_binaries_makes_ci_build_them_again(self):
        root = Path(__file__).resolve().parents[1]
        import ci_plan
        domains, embedded = ci_plan.load_domains(), set()
        for package in ("Orb", "LeanMesh", "OrbNetLeaf", "OrbBin", "OrbNode", "OrbCore"):
            for source in (root / "lean" / package).rglob("*.lean"):
                if ".lake" in source.parts:
                    continue
                embedded.add(source.relative_to(root))
                for name in re.findall(r'include_(?:str|bytes)\s+"([^"]+)"', source.read_text()):
                    embedded.add((source.parent / name).resolve().relative_to(root))
        self.assertIn(Path("orb/src/modelSuccessors.json"), embedded)
        missed = [str(p) for p in embedded if "test" not in ci_plan.plan([p.as_posix()], domains)["jobs"]]
        self.assertEqual(missed, [])


class ExitCodes(unittest.TestCase):
    def run_fetch(self, opener) -> int:
        gh = r.GitHub("secret", repo="o/orb", opener=opener)
        with tempfile.TemporaryDirectory() as tmp, patch.object(r, "GitHub", return_value=gh), \
                patch.dict("os.environ", {"GH_TOKEN": "secret"}), patch("sys.stderr", io.StringIO()):
            return r.main(["fetch", "--tree", TREE, "--dest", str(Path(tmp) / "d")])

    def test_only_a_missing_release_or_an_unreachable_github_is_worth_retrying(self):
        def http(code, headers=()):
            message = Message()
            for key, value in headers:
                message[key] = value
            return urllib.error.HTTPError("https://api.github.com/x", code, "x", message, io.BytesIO())

        class Broken(io.BytesIO):
            def __init__(self, error):
                super().__init__()
                self.error = error

            def read(self, *_):
                raise self.error

        certificate = ssl.SSLCertVerificationError("self-signed certificate")
        # OpenSSL sets `reason` to a string on the errors it raises itself.
        certificate.reason = "CERTIFICATE_VERIFY_FAILED"

        cases = [(urllib.error.URLError("no route"), 75), (TimeoutError("slow"), 75), (http(502), 75), (http(429), 75),
                 (http(403, [("X-RateLimit-Remaining", "0")]), 75), (http(403), 1), (http(401), 1), (http(404), 1),
                 (http(403, [("Retry-After", "60"), ("X-RateLimit-Remaining", "4000")]), 75),
                 (io.BytesIO(b'{"artifacts": []}'), 75), (Broken(TimeoutError("read timed out")), 75),
                 (Broken(ssl.SSLEOFError("unexpected EOF")), 75), (urllib.error.URLError(ssl.SSLEOFError("EOF")), 75),
                 (urllib.error.URLError(certificate), 1), (Broken(certificate), 1)]
        for answer, code in cases:
            class Opener:
                def open(self, req, timeout=None):
                    if isinstance(answer, Exception):
                        raise answer
                    return answer
            with self.subTest(answer=repr(answer)):
                self.assertEqual(self.run_fetch(Opener()), code)


class CutOffDownload(unittest.TestCase):
    def download(self, sent: bytes) -> bytes:
        """A real HTTP response, whose connection closes after `sent`."""
        class Socket:
            def makefile(self, *_):
                return io.BytesIO(sent)

        class Opener:
            def open(self, req, timeout=None):
                response = http.client.HTTPResponse(Socket())
                response.begin()
                return response

        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "a.zip"
            r.GitHub("secret", repo="o/orb", opener=Opener()).download("https://api.github.com/x", dest)
            return dest.read_bytes()

    def test_a_download_that_ends_early_is_worth_retrying(self):
        head = b"HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\n"
        self.assertEqual(self.download(head + b"zipdata"), b"zipdata")
        for partial in (b"", b"zip"):
            with self.subTest(partial=partial), self.assertRaises(r.Unreachable):
                self.download(head + partial)

    def test_a_download_of_unknown_length_is_still_accepted(self):
        self.assertEqual(self.download(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nzipdata"), b"zipdata")
        chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n7\r\nzipdata\r\n0\r\n\r\n"
        self.assertEqual(self.download(chunked), b"zipdata")


class TokenHandling(unittest.TestCase):
    def test_redirect_is_followed_without_the_token(self):
        seen = []

        class Opener:
            def open(self, req, timeout=None):
                seen.append((req.full_url, req.get_header("Authorization")))
                if req.full_url.startswith("https://api.github.com/"):
                    hdrs = Message()
                    hdrs["Location"] = "https://blob.example/signed?sig=1"
                    raise urllib.error.HTTPError(req.full_url, 302, "Found", hdrs, io.BytesIO())
                return io.BytesIO(b"zipdata")

        with tempfile.TemporaryDirectory() as tmp:
            gh = r.GitHub("secret", repo="o/orb", opener=Opener())
            gh.download("https://api.github.com/repos/o/orb/actions/artifacts/1/zip", Path(tmp) / "a.zip")
            self.assertEqual((Path(tmp) / "a.zip").read_bytes(), b"zipdata")
        self.assertEqual(seen[0][1], "Bearer secret")
        self.assertEqual(seen[1], ("https://blob.example/signed?sig=1", None))

    def test_token_is_never_sent_off_api_host(self):
        gh = r.GitHub("secret", repo="o/orb", opener=object())
        with self.assertRaisesRegex(r.ReleaseError, "refusing"):
            gh._request("https://evil.example/x", auth=True)


if __name__ == "__main__":
    unittest.main()
