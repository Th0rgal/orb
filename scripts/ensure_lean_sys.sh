#!/usr/bin/env bash
# Materialize the pinned `lean-sys` package before an offline-aware builder runs.
#
# turbo-lean validates a package in a sandbox that forbids network transport, so
# Lake cannot fetch `lean-sys` itself there (`fatal: transport 'https' not allowed`).
# Seeding `.lake/packages/lean-sys` from a local checkout (or one pinned clone)
# keeps turbo-lean's Lake materialization offline and deterministic.
#
# Usage: source this file, then call `ensure_lean_sys_pkg <package-dir> <repo-root>`.
set -euo pipefail

ensure_lean_sys_pkg() {
  local pkg_parent="$1"
  local root_dir="${2:-$pkg_parent}"
  local manifest="$pkg_parent/lake-manifest.json"
  local pkg_dir="$pkg_parent/.lake/packages/lean-sys"
  if [[ -f "$pkg_dir/lakefile.lean" && ! -e "$pkg_dir/.git" ]]; then
    return 0
  fi
  if [[ ! -f "$manifest" ]]; then
    return 0
  fi
  local rev
  rev="$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(next((p.get("rev","") for p in m.get("packages",[]) if p.get("name","").strip("«»")=="lean-sys"), ""))' "$manifest" 2>/dev/null || true)"
  if [[ -z "$rev" ]]; then
    return 0
  fi
  mkdir -p "$pkg_parent/.lake/packages"
  [[ "$rev" =~ ^[0-9a-f]{40}$ ]] || { echo "Invalid lean-sys revision" >&2; return 1; }
  if [[ -d "$pkg_dir/.git" && -f "$pkg_dir/lakefile.lean" ]] &&
     [[ "$(git -C "$pkg_dir" rev-parse --verify HEAD 2>/dev/null || true)" == "$rev" ]]; then
    return 0
  fi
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
    "$root_dir/lean/.lake/packages/lean-sys" \
    "$root_dir/lean/OrbBin/.lake/packages/lean-sys" \
    "$root_dir/lean/OrbNode/.lake/packages/lean-sys" \
    "$root_dir/lean/OrbCore/.lake/packages/lean-sys" \
    "$root_dir/lean/OrbLocald/.lake/packages/lean-sys" \
    "$root_dir/lean/OrbNetLeaf/.lake/packages/lean-sys" \
    "${common_root:+$common_root/lean/.lake/packages/lean-sys}" \
    "${common_root:+$common_root/lean/OrbCore/.lake/packages/lean-sys}"; do
    if [[ -n "$cand" && -d "$cand/.git" ]] && git -C "$cand" cat-file -e "$rev^{commit}" 2>/dev/null; then
      seed="$cand"
      break
    fi
  done
  # An offline Lake checkout can be detached with no advertised refs.
  # Fetch the pinned object explicitly. A plain clone can be empty in that case.
  local upstream=https://github.com/lfglabs-dev/lean-sys.git
  if [[ ! -d "$pkg_dir/.git" ]]; then
    git init --quiet "$pkg_dir"
    git -C "$pkg_dir" remote add origin "$upstream"
  fi
  if ! git -C "$pkg_dir" cat-file -e "$rev^{commit}" 2>/dev/null; then
    # A partial clone may know the commit but lack blobs needed by upload-pack.
    if [[ -z "$seed" ]] || ! git -C "$pkg_dir" fetch --quiet --no-tags --depth=1 "$seed" "$rev"; then
      git -C "$pkg_dir" fetch --quiet --no-tags --depth=1 "$upstream" "$rev" || return 1
    fi
  fi
  git -C "$pkg_dir" checkout --quiet --detach "$rev"
  test -f "$pkg_dir/lakefile.lean"
}
