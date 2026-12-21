#!/usr/bin/env python3
"""Offline, dry-run-first retirement of one operator-named Elan release."""
import argparse
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import subprocess
import sys
import time
import uuid

# Operator installs these two files together under a root-owned path. Run
# with -I as the *worker*, never run a binary from inside a writable cache.
if __name__ == "__main__" and os.geteuid() == 0:
    sys.exit("run as the dedicated sandboxed-node service user")
sys.path.insert(0, str(Path(__file__).resolve().parent))
import scratch_gc as gc  # noqa: E402

RELEASE = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+")


def manager_resident(proc):
    # User scope workers require lingering systemd and its PAM helper. These
    # specific manager processes do not execute jobs. An application scope,
    # even with the same comm, is never exempt.
    uid = os.geteuid()
    group = f"0::/user.slice/user-{uid}.slice/user@{uid}.service/init.scope"
    return ((proc / "comm").read_text().strip() in {"systemd", "(sd-pam)"}
            and group in (proc / "cgroup").read_text().splitlines())


def retained_release(tools, entry, name):
    if (entry.name == name or not entry.name.startswith("leanprover--lean4---")
            or not RELEASE.fullmatch(entry.name.split("---")[-1])):
        return False
    if entry.is_dir(follow_symlinks=False):
        return True
    if not entry.is_symlink():
        return False
    # bootstrap_baremetal_worker.sh links read-only base releases here.
    expected = Path("/opt/orb/elan/toolchains") / entry.name
    if os.readlink(entry.name, dir_fd=tools) != str(expected):
        return False
    try:
        meta = expected.lstat()
        return (stat.S_ISDIR(meta.st_mode) and meta.st_uid == 0
                and not (meta.st_mode & 0o022) and (expected / "bin/lean").is_file())
    except OSError:
        return False


def offline():
    status = subprocess.run(
        ["/usr/bin/systemctl", "show", "sandboxed-node.service",
         "-p", "LoadState", "-p", "ActiveState"],
        check=True, capture_output=True, timeout=5, text=True)
    if set(status.stdout.splitlines()) != {"LoadState=loaded", "ActiveState=inactive"}:
        raise RuntimeError("stop and drain the node before maintenance")
    for proc in Path("/proc").iterdir():
        if not proc.name.isdecimal() or int(proc.name) == os.getpid():
            continue
        try:
            if proc.stat().st_uid == os.geteuid() and not manager_resident(proc):
                raise RuntimeError("worker account still has live processes")
        except FileNotFoundError:
            continue


def verify_pin(parent, name, release):
    fd = os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=parent)
    with os.fdopen(fd, "rb") as stream:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise RuntimeError("unsafe pin file")
        data = stream.read(1024 * 1024 + 1)
        if len(data) > 1024 * 1024 or release.lstrip("v").encode() in data:
            raise RuntimeError("toolchain pinned or pin file too large")
        if name == "lean-toolchain":
            spec = data.decode("utf8").strip().split(":")[-1]
            if not RELEASE.fullmatch(spec):
                raise RuntimeError("unresolved toolchain alias")


def preserve_pins(root, release):
    def fail(error):
        raise error
    # Include paused checkouts, nested projects, overrides and copied worktrees.
    for _, dirs, files, parent in os.fwalk(root, onerror=fail, follow_symlinks=False):
        if "lean-toolchain" in dirs:
            raise RuntimeError("ambiguous dependency pin")
        if "lean-toolchain" in files:
            verify_pin(parent, "lean-toolchain", release)


def retire(path, release, apply=False):
    if not RELEASE.fullmatch(release):
        raise ValueError("specify one canonical stable release such as v4.33.1")
    if os.geteuid() == 0:
        raise RuntimeError("root maintenance forbidden")
    offline()
    name = "leanprover--lean4---" + release
    with gc.directory(None, str(path)) as work, gc.directory(work, "caches") as caches, \
            gc.directory(caches, "elan") as elan, gc.directory(elan, "toolchains") as tools, \
            gc.directory(tools, name) as release_fd:
        st = os.fstat(release_fd)
        if st.st_mtime > time.time() - 30 * 86400:
            raise RuntimeError("installation younger than 30 days")
        verify_pin(elan, "settings.toml", release)
        if release.lstrip("v") in os.environ.get("ELAN_TOOLCHAIN", ""):
            raise RuntimeError("operator environment pins release")
        with gc.directory(release_fd, "bin") as binaries:
            if not stat.S_ISREG(os.stat("lean", dir_fd=binaries, follow_symlinks=False).st_mode):
                raise RuntimeError("missing Lean executable")
        with os.scandir(tools) as entries:
            if not any(retained_release(tools, e, name) for e in entries):
                raise RuntimeError("preserve the last installed release")
        size = gc.walk(release_fd, time.monotonic() + 120)
        preserve_pins(path.parent if path.name == "work" else path, release)
        db = sqlite3.connect(f"file:/proc/self/fd/{work}/jobs.db?mode=rw", uri=True, timeout=1)
        with db:
            db.execute("BEGIN IMMEDIATE")
            offline()
            if db.execute("""SELECT 1 FROM jobs WHERE state IS NULL OR state NOT IN
                    ('completed','succeeded','failed','cancelled','retired') LIMIT 1""").fetchone():
                raise RuntimeError("unsettled node jobs")
            if apply:
                target = ".retire-toolchain-" + str(uuid.uuid4())
                os.rename(name, target, src_dir_fd=tools, dst_dir_fd=tools)
                if gc.ident(os.stat(target, dir_fd=tools, follow_symlinks=False)) != gc.ident(st):
                    raise RuntimeError("installation replaced")
                os.fsync(tools)
        if apply:
            gc.walk(release_fd, time.monotonic() + 180, True)
            gc.rmdir(tools, target, gc.ident(st))
            os.fsync(tools)
        return {"release": release, "applied": apply, "allocated_bytes": size}


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--work-dir", required=True, type=Path)
    cli.add_argument("--release", required=True)
    cli.add_argument("--apply", action="store_true")
    args = cli.parse_args()
    print(json.dumps(retire(args.work_dir, args.release, args.apply)))
