#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "${ORB_PREBUILT_BINS:-0}" == "1" && -x target/debug/orb-core ]]; then
  echo "== Harness contract tests: using prebuilt target/debug/orb-core =="
else
  echo "== Harness contract tests: building pure-Lean orb-core =="
  ./scripts/build_orb_bins.sh --ensure-lean --out-dir target/debug --only orb-core
fi

echo "== Harness contract tests: shared CLI, OpenCode SSE, event parser & native Vibe ACP =="
./target/debug/orb-core --harness-contract-tests

echo "== Harness contract tests: Python Vibe ACP bridge =="
python3 -m unittest discover -s tests -p test_vibe_bridge.py

node --test lean/OrbBin/harness/compaction/*.test.mjs

python3 scripts/test_native_goal_approval.py
python3 scripts/test_codex_provision.py

echo "Harness contract tests passed."
