"""Check an immutable CAS conflict against the actual scoped publisher outputs."""
from pathlib import Path
import json
import sqlite3
import sys


def outputs(home, domain):
    # Both stores were created empty for this job. Compare the pinned client's
    # imported action → output records, not commit IDs or build timing metadata.
    database = (home / "state.db").resolve().as_uri() + "?mode=ro"
    with sqlite3.connect(database, uri=True) as db:
        return list(db.execute("""
            SELECT a.action_key, a.toolchain_githash, ao.rel_path, b.blob_hash, b.kind, b.size_bytes
            FROM actions a
            JOIN action_outputs ao ON ao.action_key = a.action_key
            JOIN blobs b ON b.blob_hash = ao.blob_hash
            WHERE a.kind = 'module_unit' AND a.status = 'completed'
              AND a.trust_domain = ? AND b.trust_domain = ?
            ORDER BY a.action_key, ao.rel_path
        """, (domain, domain)))


def verify(stage, publisher, readback):
    report = json.loads((stage / "push.json").read_text())["cas"]
    scope = set(json.loads((stage / "scope.json").read_text())["actions"])
    expected = [row for row in outputs(publisher, "trusted") if row[0] in scope]
    if (len({row[0] for row in expected}) != report["modules"] or
            len({row[3] for row in expected}) != report["blobs"] or
            outputs(readback, "untrusted") != expected):
        raise SystemExit("Immutable CAS publication differs from the tested module outputs")
    print("Existing CAS publication matches all tested module outputs")


if __name__ == "__main__":
    verify(*map(Path, sys.argv[1:]))
