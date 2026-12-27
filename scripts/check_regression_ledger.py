#!/usr/bin/env python3
"""Validate docs/REGRESSION_LEDGER.md schema, IDs, areas, and referenced paths."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

EXPECTED_HEADER = [
    "ID",
    "Area",
    "Bug / Symptom",
    "Root Cause",
    "Spec / Guarantee",
    "Regression Test",
]
VALID_AREAS = {"core", "desktop", "android", "proxy", "native"}
ID_RE = re.compile(r"^REG-\d{3,}$")
BACKTICK_PATH_RE = re.compile(r"`([^`]+)`")
SEPARATOR_CELL_RE = re.compile(r"^:?-{3,}:?$")


def _split_md_row(line: str) -> list[str]:
    stripped = line.strip()
    if stripped.startswith("|"):
        stripped = stripped[1:]
    if stripped.endswith("|"):
        stripped = stripped[:-1]
    return [cell.strip() for cell in stripped.split("|")]


def _is_separator_row(cells: list[str]) -> bool:
    return bool(cells) and all(SEPARATOR_CELL_RE.match(c.replace(" ", "")) for c in cells)


def _extract_ledger_rows(text: str) -> tuple[list[list[str]], list[str]]:
    errors: list[str] = []
    lines = text.splitlines()

    in_ledger = False
    header_found = False
    separator_found = False
    rows: list[list[str]] = []

    for line_no, raw in enumerate(lines, 1):
        stripped = raw.strip()
        if stripped.startswith("## "):
            heading = stripped[3:].strip()
            if heading == "Ledger":
                in_ledger = True
                continue
            if in_ledger:
                break
        if not in_ledger or not stripped.startswith("|"):
            continue

        cells = _split_md_row(stripped)
        if not header_found:
            if cells != EXPECTED_HEADER:
                errors.append(
                    f"line {line_no}: expected header {EXPECTED_HEADER}, got {cells}"
                )
            header_found = True
            continue
        if not separator_found:
            if not _is_separator_row(cells) or len(cells) != len(EXPECTED_HEADER):
                errors.append(
                    f"line {line_no}: expected {len(EXPECTED_HEADER)}-column separator row, got {cells}"
                )
            separator_found = True
            continue
        if len(cells) != len(EXPECTED_HEADER):
            errors.append(
                f"line {line_no}: expected {len(EXPECTED_HEADER)} columns, got {len(cells)}: {cells}"
            )
            continue
        rows.append(cells)

    if not in_ledger:
        errors.append("missing '## Ledger' section")
    elif not header_found:
        errors.append("missing ledger table header in '## Ledger' section")
    elif not separator_found:
        errors.append("missing ledger table separator row in '## Ledger' section")
    elif not rows:
        errors.append("ledger table contains no entries")

    return rows, errors


def _validate_paths(
    entry_id: str, column_name: str, cell: str, repo_root: Path
) -> list[str]:
    errors: list[str] = []
    paths = [m.strip() for m in BACKTICK_PATH_RE.findall(cell) if m.strip()]
    if not paths:
        errors.append(
            f"{entry_id}: {column_name} must contain at least one backticked repo-relative path"
        )
        return errors

    root_resolved = repo_root.resolve()
    for rel in paths:
        if rel.startswith("/") or ".." in Path(rel).parts:
            errors.append(
                f"{entry_id}: {column_name} path must be repo-relative without '..': {rel}"
            )
            continue
        target = (repo_root / rel).resolve()
        try:
            target.relative_to(root_resolved)
        except ValueError:
            errors.append(
                f"{entry_id}: {column_name} path escapes repo root: {rel}"
            )
            continue
        if not target.exists():
            errors.append(
                f"{entry_id}: {column_name} path does not exist: {rel}"
            )
    return errors


def validate_ledger_text(text: str, repo_root: Path) -> tuple[list[dict[str, str]], list[str]]:
    rows, errors = _extract_ledger_rows(text)
    entries: list[dict[str, str]] = []
    seen_ids: set[str] = set()

    for cells in rows:
        entry_id, area, symptom, root_cause, spec_cell, test_cell = cells
        if not ID_RE.match(entry_id):
            errors.append(f"invalid entry ID '{entry_id}' (expected REG-NNN)")
        elif entry_id in seen_ids:
            errors.append(f"duplicate entry ID '{entry_id}'")
        seen_ids.add(entry_id)

        if area not in VALID_AREAS:
            errors.append(
                f"{entry_id}: invalid Area '{area}' (expected one of {sorted(VALID_AREAS)})"
            )
        if not symptom:
            errors.append(f"{entry_id}: Bug / Symptom must be non-empty")
        if not root_cause:
            errors.append(f"{entry_id}: Root Cause must be non-empty")

        errors.extend(_validate_paths(entry_id, "Spec / Guarantee", spec_cell, repo_root))
        errors.extend(_validate_paths(entry_id, "Regression Test", test_cell, repo_root))

        entries.append(
            {
                "id": entry_id,
                "area": area,
                "symptom": symptom,
                "root_cause": root_cause,
                "spec": spec_cell,
                "test": test_cell,
            }
        )

    return entries, errors


def validate_ledger(ledger_path: Path, repo_root: Path) -> tuple[list[dict[str, str]], list[str]]:
    if not ledger_path.is_file():
        return [], [f"ledger file not found: {ledger_path}"]
    return validate_ledger_text(ledger_path.read_text(encoding="utf-8"), repo_root)


def main(argv: list[str] | None = None) -> int:
    default_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=default_root,
        help="Repository root directory (defaults to parent of scripts/).",
    )
    parser.add_argument(
        "--ledger",
        type=Path,
        default=None,
        help="Path to REGRESSION_LEDGER.md (defaults to <root>/docs/REGRESSION_LEDGER.md).",
    )
    args = parser.parse_args(argv)
    repo_root = args.root.resolve()
    ledger_path = (args.ledger or (repo_root / "docs" / "REGRESSION_LEDGER.md")).resolve()

    entries, errors = validate_ledger(ledger_path, repo_root)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(f"OK: validated {len(entries)} entries in {ledger_path.relative_to(repo_root) if ledger_path.is_relative_to(repo_root) else ledger_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
