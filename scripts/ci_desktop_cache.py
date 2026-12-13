#!/usr/bin/env python3
"""Stage and validate the Linux desktop binary pair.

Digests catch corruption and stale inputs. Producer trust remains the job of
the workflow's cache scope and run receipts. This never certifies test results.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile

BINS = ("orb-locald", "sandboxed-mcp")
MANIFEST = "manifest.json"


def metadata(directory, inputs, target):
    hashes = {}
    for name in BINS:
        with (directory / name).open("rb") as binary:
            hashes[name] = hashlib.file_digest(binary, "sha256").hexdigest()
    return {"schema": "desktop-bins-v2", "inputs": inputs, "target": target, "sha256": hashes}


def pack(directory, source, inputs, target):
    # Publish a new directory. Never overwrite an entry through a restored link.
    if directory.exists() or directory.is_symlink():
        with tempfile.TemporaryDirectory(dir=directory.parent) as tmp:
            directory.rename(Path(tmp) / "restored")
    directory.mkdir(parents=True)
    for name in BINS:
        path = source / name
        if not path.is_file() or not os.access(path, os.X_OK) or not path.stat().st_size:
            raise ValueError(f"missing executable {name}")
        shutil.copyfile(path, directory / name)
    (directory / MANIFEST).write_text(json.dumps(metadata(directory, inputs, target), sort_keys=True))


def restore(directory, dest, inputs, target):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest) as tmp:
        stage = Path(tmp)
        try:
            if directory.is_symlink() or {p.name for p in directory.iterdir()} != {*BINS, MANIFEST}:
                raise ValueError("unexpected files")
            for name in (*BINS, MANIFEST):
                info = (directory / name).lstat()
                if not stat.S_ISREG(info.st_mode) or not info.st_size:
                    raise ValueError("missing or non-regular file")
                if name == MANIFEST and info.st_size > 4096:
                    raise ValueError("oversized manifest")
            receipt = json.loads((directory / MANIFEST).read_bytes())
            for name in BINS:
                shutil.copyfile(directory / name, stage / name)
            if receipt != metadata(stage, inputs, target):
                raise ValueError("incompatible metadata or damaged binary")
        except (OSError, ValueError, RecursionError) as error:
            print(f"::notice::Desktop binary restore rejected ({type(error).__name__})")
            return False
        for name in BINS:
            (stage / name).chmod(0o755)
            (stage / name).replace(dest / name)
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("pack", "restore"))
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    inputs = os.environ["DESKTOP_BUILD_HASH"]
    target = f"{os.environ['RUNNER_OS']}-{os.environ['RUNNER_ARCH']}-ubuntu24"
    if not re.fullmatch("[0-9a-f]{64}", inputs):
        parser.error("missing desktop input identity")
    binaries = Path("target/debug")
    if args.action == "pack":
        pack(args.directory, binaries, inputs, target)
    else:
        hit = restore(args.directory, binaries, inputs, target)
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("usable=" + str(hit).lower(), file=out)


if __name__ == "__main__":
    main()
