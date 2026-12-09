#!/usr/bin/env python3
"""Materialize the LeanUI revision from the Lake manifest for offline builders."""

import fcntl
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def git(repo, *args, check=True):
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=check, stdout=subprocess.PIPE, text=True
    )


def seed_for(rev, upstream):
    common = git(ROOT, "rev-parse", "--path-format=absolute", "--git-common-dir", check=False)
    roots = [ROOT]
    if common.returncode == 0:
        roots.append(Path(common.stdout.strip()).parent)
    for root in roots:
        for seed in (root.parent / "lean-ui", root / "lean/OrbDesktop/.lake/packages/lean-ui"):
            if (seed / ".git").exists() and git(seed, "rev-parse", "--verify", "--quiet", rev + "^{commit}", check=False).returncode == 0:
                return str(seed)
    return upstream


def materialize(package):
    manifest = package / "lake-manifest.json"
    if not manifest.exists():
        return
    entries = json.loads(manifest.read_text())["packages"]
    entry = next((p for p in entries if p["name"].strip("«»") == "lean-ui"), None)
    if entry is None or entry["type"] == "path":
        # Nix supplies a fixed-output source and rewrites this to a path dependency.
        return
    rev = entry["rev"]
    upstream = entry["url"]
    if entry["type"] != "git" or not re.fullmatch(r"[0-9a-f]{40}", rev):
        raise SystemExit(f"Invalid lean-ui pin in {manifest}")

    packages = package / ".lake/packages"
    packages.mkdir(parents=True, exist_ok=True)
    target = packages / "lean-ui"
    with (packages / ".lean-ui.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if target.exists() or target.is_symlink():
            if target.is_symlink() or not (target / ".git").exists():
                raise SystemExit(f"Cannot verify {target}. Move it aside and rerun.")
            if git(target, "status", "--porcelain").stdout:
                raise SystemExit(f"Local changes in {target}. Preserve them before updating.")
            if git(target, "config", "--get", "remote.origin.url", check=False).stdout.strip() != upstream:
                git(target, "config", "remote.origin.url", upstream)
            if git(target, "rev-parse", "HEAD").stdout.strip() != rev:
                if git(target, "rev-parse", "--verify", "--quiet", rev + "^{commit}", check=False).returncode:
                    git(target, "fetch", "--quiet", "--no-tags", seed_for(rev, upstream), rev)
                git(target, "checkout", "--quiet", "--detach", rev)
        else:
            with tempfile.TemporaryDirectory(dir=packages) as tmp:
                staged = Path(tmp) / "lean-ui"
                staged.mkdir()
                git(staged, "init", "--quiet")
                git(staged, "remote", "add", "origin", upstream)
                git(staged, "fetch", "--quiet", "--no-tags", seed_for(rev, upstream), rev)
                git(staged, "checkout", "--quiet", "--detach", rev)
                staged.rename(target)
        if not (target / "lean/lakefile.lean").is_file():
            raise SystemExit(f"Missing LeanUI lakefile at revision {rev}")


if __name__ == "__main__":
    materialize(Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "lean/OrbDesktop")
