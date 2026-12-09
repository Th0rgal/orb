#!/usr/bin/env bash
# Materialize the pinned `lean-ui` package before an offline-aware builder runs.
#
# turbo-lean validates packages in a sandbox that forbids network transport, so
# Lake cannot fetch `lean-ui` itself there (`fatal: transport 'https' not allowed`).
# Seeding `.lake/packages/lean-ui` from a local checkout (or one pinned clone)
# keeps turbo-lean's Lake materialization offline and deterministic.
#
# Usage:
#   source scripts/ensure_lean_ui.sh && ensure_lean_ui_pkg <package-dir> <repo-root>
#   ./scripts/ensure_lean_ui.sh [<package-dir>]
set -euo pipefail

ensure_lean_ui_pkg() {
  local pkg_parent="$1"
  local root_dir="${2:-$pkg_parent}"
  local manifest="$pkg_parent/lake-manifest.json"
  local pkg_dir="$pkg_parent/.lake/packages/lean-ui"
  if [[ -f "$pkg_dir/lean/lakefile.lean" ]]; then
    return 0
  fi
  if [[ ! -f "$manifest" ]]; then
    return 0
  fi
  local rev
  rev="$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(next((p.get("rev","") for p in m.get("packages",[]) if p.get("name","").strip("«»")=="lean-ui"), ""))' "$manifest" 2>/dev/null || true)"
  if [[ -z "$rev" ]]; then
    return 0
  fi
  mkdir -p "$pkg_parent/.lake/packages"
  rm -rf "$pkg_dir"
  local common_root=""
  if command -v git >/dev/null 2>&1; then
    local git_common
    git_common="$(git -C "$root_dir" rev-parse --git-common-dir 2>/dev/null || true)"
    if [[ -n "$git_common" ]]; then
      common_root="$(cd "$root_dir" && cd "$git_common/.." 2>/dev/null && pwd || true)"
    fi
  fi
  local seed=""
  local cand
  for cand in \
    "$root_dir/../lean-ui" \
    "$root_dir/lean/OrbDesktop/.lake/packages/lean-ui" \
    "${common_root:+$common_root/../lean-ui}" \
    "${common_root:+$common_root/lean/OrbDesktop/.lake/packages/lean-ui}"; do
    if [[ -n "$cand" && -d "$cand/.git" ]] && git -C "$cand" cat-file -e "${rev}^{commit}" 2>/dev/null; then
      seed="$cand"
      break
    fi
  done
  if [[ -n "$seed" ]]; then
    git clone --quiet "$seed" "$pkg_dir"
  else
    git clone --quiet https://github.com/Th0rgal/lean-ui.git "$pkg_dir"
  fi
  (cd "$pkg_dir" && git checkout --quiet "$rev")
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
  root_dir="$(cd -- "$script_dir/.." && pwd)"
  target_pkg="${1:-$root_dir/lean/OrbDesktop}"
  ensure_lean_ui_pkg "$target_pkg" "$root_dir"
fi
