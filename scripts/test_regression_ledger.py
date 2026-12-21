#!/usr/bin/env python3
"""Unit tests for scripts/check_regression_ledger.py."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
MODULE_PATH = Path(__file__).resolve().parent / "check_regression_ledger.py"

SPEC = importlib.util.spec_from_file_location("check_regression_ledger", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
ledger = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ledger)


def _sample_ledger(rows: str) -> str:
    return (
        "# Bug & Regression Ledger\n\n"
        "## Ledger\n\n"
        "| ID | Area | Bug / Symptom | Root Cause | Spec / Guarantee | Regression Test |\n"
        "| --- | --- | --- | --- | --- | --- |\n"
        f"{rows}\n\n"
        "## Adding an Entry\n"
    )


class RegressionLedgerTests(unittest.TestCase):
    def _write_files(self, root: Path, *rels: str) -> None:
        for rel in rels:
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("ok\n", encoding="utf-8")

    def test_valid_ledger_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_files(
                root,
                "specs/example.md",
                "orb/tests/example.test.ts",
                "lean/OrbCore/ExampleTests.lean",
            )
            text = _sample_ledger(
                "| REG-001 | desktop | Card duplicated | Missing dedup | `specs/example.md` | `orb/tests/example.test.ts` |\n"
                "| REG-002 | core | Stale lease | Missing fence | `specs/example.md` | `lean/OrbCore/ExampleTests.lean` |"
            )
            entries, errors = ledger.validate_ledger_text(text, root)
            self.assertEqual(errors, [])
            self.assertEqual([e["id"] for e in entries], ["REG-001", "REG-002"])

    def test_missing_path_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_files(root, "specs/exists.md")
            text = _sample_ledger(
                "| REG-001 | proxy | Broken cooldown | Stale cache | `specs/exists.md` | `orb/tests/missing.test.ts` |"
            )
            _, errors = ledger.validate_ledger_text(text, root)
            self.assertTrue(any("does not exist" in e and "orb/tests/missing.test.ts" in e for e in errors))

    def test_duplicate_id_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_files(root, "specs/a.md", "orb/tests/a.test.ts")
            text = _sample_ledger(
                "| REG-001 | desktop | First bug | First cause | `specs/a.md` | `orb/tests/a.test.ts` |\n"
                "| REG-001 | android | Second bug | Second cause | `specs/a.md` | `orb/tests/a.test.ts` |"
            )
            _, errors = ledger.validate_ledger_text(text, root)
            self.assertTrue(any("duplicate entry ID 'REG-001'" in e for e in errors))

    def test_invalid_area_and_empty_fields_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_files(root, "specs/a.md", "orb/tests/a.test.ts")
            text = _sample_ledger(
                "| REG-001 | ios |  |  | `specs/a.md` | `orb/tests/a.test.ts` |"
            )
            _, errors = ledger.validate_ledger_text(text, root)
            self.assertTrue(any("invalid Area 'ios'" in e for e in errors))
            self.assertTrue(any("Bug / Symptom must be non-empty" in e for e in errors))
            self.assertTrue(any("Root Cause must be non-empty" in e for e in errors))

    def test_real_ledger_valid(self) -> None:
        real_ledger = REPO_ROOT / "docs" / "REGRESSION_LEDGER.md"
        entries, errors = ledger.validate_ledger(real_ledger, REPO_ROOT)
        self.assertEqual(errors, [], msg="\n".join(errors))
        self.assertGreaterEqual(len(entries), 8)


if __name__ == "__main__":
    unittest.main()
