"""Filesystem adapter for the worker's retired-scratch receipts (Linux only)."""
import contextlib
import json
import os
import re
import sqlite3
import stat
import sys
import time

DIRECTORY = os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW
UUID = r"[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}"
CLAIM = re.compile(r"[.]retire-(" + UUID + ")-" + UUID)
BATCH = 64


def ident(st):
    return f"{st.st_dev}:{st.st_ino}"


def mount(fd):
    with open(f"/proc/self/fdinfo/{fd}", encoding="ascii") as info:
        for line in info:
            if line.startswith("mnt_id:"):
                return int(line.split()[1])
    raise OSError("no mount identity")


@contextlib.contextmanager
def directory(parent, name, expected=None):
    fd = os.open(name, DIRECTORY, dir_fd=parent)
    try:
        st = os.fstat(fd)
        if expected is not None and ident(st) != expected:
            raise OSError("directory identity changed")
        if st.st_uid != os.geteuid() or st.st_mode & stat.S_IWOTH:
            raise OSError("unsafe owner or permissions")
        if parent is not None and mount(parent) != mount(fd):
            raise OSError("nested mount")
        yield fd
    finally:
        os.close(fd)


def walk(fd, deadline, remove=False, depth=0):
    size = 0
    if depth > 128:
        raise OSError("excessive nesting")
    with os.scandir(fd) as entries:
        for entry in entries:
            if time.monotonic() > deadline:
                raise TimeoutError
            st = os.stat(entry.name, dir_fd=fd, follow_symlinks=False)
            if stat.S_ISDIR(st.st_mode):
                with directory(fd, entry.name, ident(st)) as child:
                    size += walk(child, deadline, remove, depth + 1)
                if remove:
                    rmdir(fd, entry.name, ident(st))
            else:
                if st.st_nlink == 1:
                    size += st.st_blocks * 512
                if remove:
                    os.unlink(entry.name, dir_fd=fd)
    return size


def rmdir(parent, name, expected):
    if ident(os.stat(name, dir_fd=parent, follow_symlinks=False)) != expected:
        raise OSError("directory replaced")
    os.rmdir(name, dir_fd=parent)


def free(fd):
    fs = os.fstatvfs(fd)
    return fs.f_bavail * fs.f_frsize


def collect(db, parent, now, grace, cursor, deadline):
    rows = db.execute("""
        SELECT rowid, id, retired_name, parent_identity, directory_identity,
               CAST(strftime('%s',retired_at) AS INTEGER), node_boot_epoch, claim_seq
          FROM node_scratch WHERE retired_name IS NOT NULL AND rowid > ?
         ORDER BY rowid LIMIT ?
    """, (cursor, BATCH)).fetchall()
    result = dict(aged=0, fresh=0, remaining=0, reclaimed=0, cursor=0, refused=0)
    # Do not let a small first batch erase fresh scratch ahead of older batches.
    result["pending_aged"] = bool(db.execute("""
        SELECT 1 FROM node_scratch WHERE retired_name IS NOT NULL
          AND CAST(strftime('%s',retired_at) AS INTEGER) <= ? LIMIT 1
    """, (now - 21600,)).fetchone())
    before = free(parent)
    removed = 0
    for rid, sid, name, pid, did, retired, epoch, seq in rows:
        result["cursor"] = rid
        match = CLAIM.fullmatch(name)
        if (not match or match[1] != sid or pid != ident(os.fstat(parent))
                or not retired or retired > now or epoch <= 0 or not isinstance(seq, int) or seq == 0):
            result["refused"] += 1
            continue
        age = now - retired
        try:
            try:
                root = os.stat(name, dir_fd=parent, follow_symlinks=False)
            except FileNotFoundError:
                root = None
            if root is not None:
                with directory(parent, name, did) as fd:
                    if grace < 0:
                        result["aged" if age >= 21600 else "fresh"] += walk(fd, deadline)
                        continue
                    if age < grace * 3600:
                        result["remaining"] += walk(fd, deadline)
                        continue
                    # Re-check the immutable claim just before removal. A job that
                    # reuses a UUID receives a different, non-retired directory.
                    if not db.execute("""SELECT 1 FROM node_scratch WHERE id=?
                            AND retired_name=? AND directory_identity=? AND parent_identity=?
                            AND node_boot_epoch=? AND claim_seq=? AND retired_at IS NOT NULL""",
                            (sid, name, did, pid, epoch, seq)).fetchone():
                        raise OSError("lost claim")
                    removed += walk(fd, deadline, True)
                rmdir(parent, name, did)
            if grace >= 0:
                os.fsync(parent)
                db.execute("""UPDATE node_scratch SET retired_name=NULL
                    WHERE id=? AND retired_name=? AND directory_identity=?
                    AND parent_identity=? AND node_boot_epoch=? AND claim_seq=?
                    AND retired_at IS NOT NULL""", (sid, name, did, pid, epoch, seq))
        except TimeoutError:
            break
        except OSError:
            result["refused"] += 1
    else:
        if len(rows) < BATCH:
            result["cursor"] = 0
    result["reclaimed"] = min(removed, max(0, free(parent) - before))
    return result


if __name__ == "__main__":
    path, now, grace, cursor = sys.argv[1:]
    with directory(None, path) as work, directory(work, ".scratch") as parent:
        db = sqlite3.connect(f"file:/proc/self/fd/{work}/jobs.db?mode=rw", uri=True,
                             timeout=1, isolation_level=None)
        print(json.dumps(collect(db, parent, int(now), int(grace), int(cursor),
                                 time.monotonic() + 20)))
