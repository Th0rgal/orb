#!/usr/bin/env python3
"""Offline tests for scripts/orb_release.py (no network, no GitHub)."""
import io
import json
import sys
import tempfile
import unittest
import urllib.error
import zipfile
from email.message import Message
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import orb_release as r  # noqa: E402

TREE = "a" * 40


def fake_root(tmp: Path) -> Path:
    root = tmp / "repo"
    (root / "lean").mkdir(parents=True)
    (root / "lean" / "lean-toolchain").write_text("leanprover/lean4:v4.35.0\n")
    (root / "lean" / "turbo-lean-revision").write_text("rev\n")
    for name, rel in r.RELEASE_BINS.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(f"#!/bin/sh\necho {name}\n".encode())
    return root


def artifact_zip(src: Path, dest: Path, extra: dict | None = None) -> Path:
    with zipfile.ZipFile(dest, "w") as z:
        for f in src.iterdir():
            z.write(f, f.name)
        for name, data in (extra or {}).items():
            z.writestr(name, data)
    return dest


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


class PackageRoundTrip(unittest.TestCase):
    def setUp(self):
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

    def test_missing_binary_fails_packaging(self):
        (self.root / r.RELEASE_BINS["orb-privd"]).unlink()
        with self.assertRaisesRegex(r.ReleaseError, "missing built binary"):
            r.package(self.tmp / "out2", TREE, "c" * 40, root=self.root, arch="x86_64")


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
