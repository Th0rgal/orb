#!/usr/bin/env bash
# Build all native Lean 4 binaries (`lean/OrbBin`, `lean/OrbNode`, `lean/OrbCore`, `lean/OrbLocald`)
# and stage them into `--out-dir <dir>` (repeatable) or by default into
# `target/debug` and `target/release` directories.
#
# Usage:
#   ./scripts/build_orb_bins.sh [--target-arch <native|aarch64|x86_64>] [--no-telemetry] [--ensure-lean] [--with-tests] [--audit] [--out-dir <dir>]... [--only <bin>]...
set -euo pipefail
export TURBO_LEAN_TELEMETRY=off LEAN_NATIVE_TELEMETRY=off

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ENSURE_LEAN=0
WITH_TESTS=0
AUDIT=0
OUT_DIRS=()
ONLY_BINS=()
TARGET_ARCH="${ORB_TARGET_ARCH-native}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-arch)
      [[ $# -ge 2 && "$2" != --* ]] || { echo "error: --target-arch requires an architecture" >&2; exit 2; }
      TARGET_ARCH="$2"
      shift 2
      ;;
    --no-telemetry)
      # turbo-lean telemetry is already disabled for every build.
      shift
      ;;
    --ensure-lean)
      ENSURE_LEAN=1
      shift
      ;;
    --audit)
      AUDIT=1
      shift
      ;;
    --with-tests)
      WITH_TESTS=1
      shift
      ;;
    --out-dir)
      [[ $# -ge 2 ]] || { echo "error: --out-dir requires an argument" >&2; exit 2; }
      OUT_DIRS+=("$2")
      shift 2
      ;;
    --only)
      [[ $# -ge 2 ]] || { echo "error: --only requires a binary name" >&2; exit 2; }
      ONLY_BINS+=("$2")
      shift 2
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

# Lean's runtime, package C shims and cached objects must all match the host.
# A C compiler with an aarch64 backend alone is not a Lean cross toolchain.
normalize_arch() {
  case "$1" in
    aarch64|arm64) echo aarch64 ;;
    x86_64|amd64) echo x86_64 ;;
    *) echo "error: unsupported architecture: $1 (use native, aarch64 or x86_64)" >&2; return 2 ;;
  esac
}
HOST_ARCH="$(normalize_arch "$(uname -m)")"
if [[ "$TARGET_ARCH" == native ]]; then
  TARGET_ARCH="$HOST_ARCH"
else
  TARGET_ARCH="$(normalize_arch "$TARGET_ARCH")"
fi
if [[ "$TARGET_ARCH" != "$HOST_ARCH" ]]; then
  echo "error: cannot build $TARGET_ARCH on $HOST_ARCH: cross compilation is unsupported; run this script natively on a host with architecture $TARGET_ARCH (dgx-spark for aarch64 Linux). No host binaries were built or staged." >&2
  exit 2
fi
export ORB_TARGET_ARCH="$TARGET_ARCH"
echo "Building for $(uname -s)/$TARGET_ARCH (native toolchain)" >&2

# Check actual artifacts as well as the requested host, including cached builds
# and LEAN_CC overrides. Reject foreign binaries before copying them to output.
verify_binary_arch() {
  [[ "$(uname -s)" == Linux ]] || return 0
  local path="$1" expected header
  case "$TARGET_ARCH" in
    aarch64) expected="b700" ;;
    x86_64)  expected="3e00" ;;
    *) echo "error: $path: unsupported Linux target arch $TARGET_ARCH" >&2; return 1 ;;
  esac
  header="$(od -An -tx1 -N20 "$path" 2>/dev/null | tr -d ' \t\n')"
  if [[ ${#header} -ne 40 || "${header:0:12}" != "7f454c460201" || "${header:36:4}" != "$expected" ]]; then
    echo "error: $path: expected 64-bit little-endian Linux $TARGET_ARCH ELF; refusing to stage" >&2
    return 1
  fi
}

if [[ -z "${LEAN_CC:-}" && ( -n "${NIX_CC:-}" || -e /etc/NIXOS ) ]]; then
  if command -v clang >/dev/null 2>&1; then
    export LEAN_CC="$(command -v clang)"
  elif command -v cc >/dev/null 2>&1; then
    export LEAN_CC="$(command -v cc)"
  fi
elif [[ -n "${LEAN_CC:-}" && "${LEAN_CC}" != /* ]] && command -v "${LEAN_CC}" >/dev/null 2>&1; then
  export LEAN_CC="$(command -v "${LEAN_CC}")"
fi

# Discover `lake` on common toolchain paths before optionally bootstrapping.
for candidate_dir in \
  "${LEAN_BIN_DIR:-}" \
  "$HOME/.local/lean-4.37.1/bin" \
  "/opt/lean-4.37.1/bin" \
  "$HOME/.elan/bin" \
  "/root/.local/lean-4.37.1/bin" \
  "/root/.elan/bin"
do
  if [[ -n "$candidate_dir" && -x "$candidate_dir/lake" ]]; then
    export PATH="$candidate_dir:$PATH"
    break
  fi
done

if [[ -n "${LEAN_CC:-}" && -x "${LEAN_CC}" ]]; then
  export PATH="$(dirname "${LEAN_CC}"):$PATH"
fi

if [[ "$(uname -s)" == "Darwin" ]]; then
  for ossl_dir in "/opt/homebrew/opt/openssl@3" "/usr/local/opt/openssl@3"; do
    if [[ -d "$ossl_dir/include" && -d "$ossl_dir/lib" ]]; then
      export CPATH="${CPATH:+$CPATH:}$ossl_dir/include"
      export LIBRARY_PATH="${LIBRARY_PATH:+$LIBRARY_PATH:}$ossl_dir/lib"
      break
    fi
  done
fi

if ! command -v lake >/dev/null 2>&1; then
  if [[ "$ENSURE_LEAN" == "1" ]]; then
    os_name="$(uname -s)"
    arch_name="$(uname -m)"
    lean_dest="${HOME:-/tmp}/.local/lean-4.37.1"
    if [[ ! -x "$lean_dest/bin/lake" ]]; then
      if [[ "$os_name" == "Linux" && "$arch_name" == "x86_64" ]]; then
        lean_url="https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-linux.tar.zst"
        lean_sha256="dd354d8f12414de3ca9c53290c70c38f4272bd6d6c9b659da24fd3438873bea1"
        lean_ext=".tar.zst"
      elif [[ "$os_name" == "Linux" && "$HOST_ARCH" == "aarch64" ]]; then
        lean_url="https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-linux_aarch64.tar.zst"
        lean_sha256="58a922df91f3ffb084639f0cacc2cf370716c520a41d26c2a4da7e22fc31078f"
        lean_ext=".tar.zst"
      elif [[ "$os_name" == "Darwin" && "$arch_name" == "arm64" ]]; then
        lean_url="https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-darwin_aarch64.tar.zst"
        lean_sha256="0df6123af7fc756bd9f5688afebf700f1bf6412d997e581b27e341afb45c8a75"
        lean_ext=".tar.zst"
      elif [[ "$os_name" == "Darwin" && "$arch_name" == "x86_64" ]]; then
        lean_url="https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-darwin.tar.zst"
        lean_sha256="ec5de78c1ee5749b68de230e7181211d99ab79517b674d63f05ddeee94682b27"
        lean_ext=".tar.zst"
      else
        echo "error: --ensure-lean automatic bootstrap unsupported on $os_name/$arch_name" >&2
        exit 1
      fi
      mkdir -p "$(dirname "$lean_dest")"
      lean_archive="$(mktemp "/tmp/lean-4.37.1-XXXXXX${lean_ext}")"
      lean_stage="$(mktemp -d "${lean_dest}.stage.XXXXXX")"
      cleanup_bootstrap() {
        rm -f "$lean_archive"
        rm -rf "$lean_stage"
      }
      trap cleanup_bootstrap EXIT
      curl --retry 5 --retry-all-errors -fsSL "$lean_url" -o "$lean_archive"
      if command -v sha256sum >/dev/null 2>&1; then
        echo "${lean_sha256}  ${lean_archive}" | sha256sum -c -
      else
        echo "${lean_sha256}  ${lean_archive}" | shasum -a 256 -c -
      fi
      tar --zstd -xf "$lean_archive" --strip-components=1 -C "$lean_stage"
      rm -rf "$lean_dest"
      mv "$lean_stage" "$lean_dest"
      rm -f "$lean_archive"
      trap - EXIT
    fi
    export PATH="$lean_dest/bin:$PATH"
  else
    echo "error: Lean 4 'lake' not found on PATH (pass --ensure-lean to bootstrap v4.37.1)" >&2
    exit 1
  fi
fi

# CI already supplies pinned compilers. Cover local builds, deployment
# fallback, Docker and Nix too. Lean and Orb shims use LEAN_CC, while the
# pinned lean-sys Lakefile invokes cc directly. Keep these native wrappers
# scoped to this build, away from the wasm and Android cross compilers.
if [[ "$TARGET_ARCH" == x86_64 && "$(uname -s)" == Linux ]]; then
  compiler_dir="$(mktemp -d "${TMPDIR:-/tmp}/orb-cc.XXXXXXXX")"
  trap 'rm -rf -- "$compiler_dir"' EXIT
  write_native_compiler() {
    local output="$1" driver="$2"
    local -a args=("$driver")
    # Lean ships clang's builtin headers outside its normal resource dir.
    # LEAN_CC overrides bypass leanc's bundled toolchain setup.
    local headers="${driver%/*}/../include/clang"
    if [[ -f "$headers/stddef.h" ]]; then
      args+=(-isystem "$headers" -fbracket-depth=4096)
    fi
    {
      printf '#!%s\nexec' "$BASH"
      printf ' %q' "${args[@]}"
      # The CPU target alone does not reset earlier explicit feature switches.
      printf ' "$@" -march=x86-64 -mtune=generic -mno-avx -mno-avx2 -mno-avx512f -mno-bmi -mno-bmi2 -mno-fma -mno-f16c -mno-lzcnt -mno-movbe\n'
    } > "$output"
    chmod 755 "$output"
  }
  write_native_compiler "$compiler_dir/cc" "$(command -v cc)"
  write_native_compiler "$compiler_dir/clang" "${LEAN_CC:-$(command -v clang || command -v cc)}"
  export LEAN_CC="$compiler_dir/clang" CC="$compiler_dir/cc"
  export PATH="$compiler_dir:$PATH"
fi

ALL_BINS=(
  "fido-agent-proxy"
  "orb-privd"
  "orb-sudo"
  "lean-mesh"
  "palomactl"
  "sandboxed-mcp"
  "workspace-mcp"
  "desktop-mcp"
  "automation-manager-mcp"
  "sandboxed-node"
  "orb-core"
  "orb-locald"
)

if [[ ${#ONLY_BINS[@]} -gt 0 ]]; then
  BINS_TO_STAGE=()
  for req_bin in "${ONLY_BINS[@]}"; do
    if [[ "$req_bin" == "sandboxed-sh" ]]; then
      BINS_TO_STAGE+=("orb-core")
    else
      BINS_TO_STAGE+=("$req_bin")
    fi
  done
else
  BINS_TO_STAGE=("${ALL_BINS[@]}")
fi

ORB_NET_LEAF_TARGETS=()
ORB_CLIENT_TARGETS=()
ORB_BIN_TARGETS=()
ORB_NODE_TARGETS=()
ORB_CORE_TARGETS=()
ORB_LOCALD_TARGETS=()
ORB_DESKTOP_TARGETS=()
for bin in "${BINS_TO_STAGE[@]}"; do
  if [[ "$bin" == "orb-net-leaf-test" ]]; then
    ORB_NET_LEAF_TARGETS+=("orb-net-leaf-test")
  elif [[ "$bin" == "orb-client-test" ]]; then
    ORB_CLIENT_TARGETS+=("orb-client-test")
  elif [[ "$bin" == "sandboxed-node" ]]; then
    ORB_NODE_TARGETS+=("orb-node")
  elif [[ "$bin" == "orb-node-test" ]]; then
    ORB_NODE_TARGETS+=("orb-node-test")
  elif [[ "$bin" == "orb-core" || "$bin" == "orb-core-test" || "$bin" == "orb-spec-runner" || "$bin" == "orb-airvpn-sidecar-test" ]]; then
    ORB_CORE_TARGETS+=("$bin")
  elif [[ "$bin" == "orb-locald" || "$bin" == "orb-locald-test" ]]; then
    ORB_LOCALD_TARGETS+=("$bin")
  elif [[ "$bin" == "orb-desktop-native" ]]; then
    ORB_DESKTOP_TARGETS+=("$bin")
  elif [[ "$bin" == "lean-mesh" ]]; then
    ORB_BIN_TARGETS+=("lean-mesh-cli")
  else
    ORB_BIN_TARGETS+=("$bin")
  fi
done

ensure_lean_sys_pkg() {
  local pkg_parent="$1"
  local manifest="$pkg_parent/lake-manifest.json"
  local pkg_dir="$pkg_parent/.lake/packages/lean-sys"
  if [[ -f "$pkg_dir/lakefile.lean" ]]; then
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
  rm -rf "$pkg_dir"
  local common_root=""
  if command -v git >/dev/null 2>&1; then
    local git_common
    git_common="$(git -C "$ROOT_DIR" rev-parse --git-common-dir 2>/dev/null || true)"
    if [[ -n "$git_common" ]]; then
      common_root="$(cd "$ROOT_DIR" && cd "$git_common/.." 2>/dev/null && pwd || true)"
    fi
  fi
  local seed=""
  for cand in \
    "$ROOT_DIR/lean/.lake/packages/lean-sys" \
    "$ROOT_DIR/lean/OrbCore/.lake/packages/lean-sys" \
    "$ROOT_DIR/lean/OrbLocald/.lake/packages/lean-sys" \
    "${common_root:+$common_root/lean/.lake/packages/lean-sys}" \
    "${common_root:+$common_root/lean/OrbCore/.lake/packages/lean-sys}"; do
    if [[ -n "$cand" && -d "$cand/.git" && -f "$cand/lakefile.lean" ]]; then
      seed="$cand"
      break
    fi
  done
  if [[ -n "$seed" ]]; then
    git clone --quiet "$seed" "$pkg_dir"
  else
    git clone --quiet https://github.com/lfglabs-dev/lean-sys.git "$pkg_dir"
  fi
  (cd "$pkg_dir" && git checkout --quiet "$rev")
}

# CI only. Keep the command outside any conditional so errexit still applies
# inside package builds. A failed operation must never record a finished phase.
time_native_phase() {
  local phase="$1"
  shift
  if [[ "${ORB_NATIVE_TIMINGS:-0}" == 1 ]]; then
    python3 "$ROOT_DIR/scripts/ci_phase_timing.py" begin "$phase"
  fi
  "$@"
  if [[ "${ORB_NATIVE_TIMINGS:-0}" == 1 ]]; then
    python3 "$ROOT_DIR/scripts/ci_phase_timing.py" end "$phase"
  fi
}

run_self_test() {
  time_native_phase "suite-${1##*/}" "$@"
}

run_lean_pkg_build() {
  time_native_phase "package-${1##*/}" build_lean_package "$@"
}

build_lean_package() {
  local pkg_dir="$1"
  shift
  ensure_lean_sys_pkg "$pkg_dir"
  if [[ -f "$ROOT_DIR/scripts/ensure_lean_ui.py" ]]; then
    python3 "$ROOT_DIR/scripts/ensure_lean_ui.py" "$pkg_dir"
  fi
  (
    cd "$pkg_dir"
    # LIBRARY_PATH is a compiler search path here, but Orb's runtime reads it
    # as the Library checkout. Do not leak the linker's value to self-tests.
    if [[ -n "${LEAN_CC:-}" ]] && command -v lean >/dev/null 2>&1; then
      local lean_prefix
      lean_prefix="$(lean --print-prefix)"
      if [[ ":${LIBRARY_PATH:-}:" != *":$lean_prefix/lib:"* ]]; then
        export LIBRARY_PATH="${LIBRARY_PATH:+$LIBRARY_PATH:}$lean_prefix/lib"
      fi
    fi
    if [[ "${ORB_SKIP_TURBO_LEAN:-0}" != "1" ]] && command -v turbo-lean >/dev/null 2>&1; then
      local -a tl_flags=(--max-memory-mb "${ORB_TURBO_LEAN_MAX_MB:-6144}")
      if [[ -n "${TURBO_LEAN_HOME:-}" ]]; then
        tl_flags+=(--cache-dir "${TURBO_LEAN_HOME}")
      fi
      local status=0
      local tl_jobs="${ORB_TURBO_LEAN_JOBS:-${RAYON_NUM_THREADS:-2}}"
      if (( AUDIT )); then set -- --audit "$@"; fi
      if [[ "${GITHUB_ACTIONS:-}" == true && -d .lake/build && ! -L .lake && ! -L .lake/build ]]; then
        local scratch
        scratch="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/orb-link.XXXXXXXX")"
        trap 'rm -rf -- "$scratch"' EXIT
        RAYON_NUM_THREADS="$tl_jobs" TURBO_LEAN_EMIT_C=1 \
          "$ROOT_DIR/scripts/turbo_lean.sh" "${tl_flags[@]}" build "$@" 2>&1 | tee "$scratch/build.log" || status=$?
        # Lean may reuse a generated specialization from another package.
        # If its owner changed, a warm Lake retry links the same stale caller.
        # Quarantine this package only, before the existing single retry.
        if [[ "$status" -ne 0 ]] && grep -Eq '(undefined reference to|undefined symbol:).*lp_.*_spec__[0-9]+' "$scratch/build.log"; then
          echo "WARNING: unresolved Lean specialization in ${pkg_dir##*/}; retrying with a clean package" >&2
          mv -- .lake/build "$scratch/stale-build"
        fi
      else
        RAYON_NUM_THREADS="$tl_jobs" TURBO_LEAN_EMIT_C=1 \
          "$ROOT_DIR/scripts/turbo_lean.sh" "${tl_flags[@]}" build "$@" || status=$?
      fi
      if [[ "$status" -ne 0 ]]; then
        if (( AUDIT )); then exit "$status"; fi
        echo "WARNING: turbo-lean build failed in ${pkg_dir##*/} (exit $status); falling back to raw lake build" >&2
        LEAN_NUM_THREADS=1 SANDBOXED_ALLOW_RAW_LAKE=1 lake build "$@" -- -DwarningAsError=true
      fi
    else
      local fallback_reason="turbo-lean not found on PATH"
      if [[ "${ORB_SKIP_TURBO_LEAN:-0}" == "1" ]]; then
        fallback_reason="ORB_SKIP_TURBO_LEAN=1"
      fi
      if (( AUDIT )); then
        echo "error: audited builds require turbo-lean" >&2
        exit 1
      fi
      if [[ "${ORB_ALLOW_RAW_LAKE_FALLBACK:-0}" != "1" ]]; then
        echo "error: ${fallback_reason} in ${pkg_dir##*/}; raw Lake fallback requires ORB_ALLOW_RAW_LAKE_FALLBACK=1" >&2
        exit 1
      fi
      echo "WARNING: ${fallback_reason} in ${pkg_dir##*/}; explicitly allowed uncached raw lake build" >&2
      LEAN_NUM_THREADS=1 SANDBOXED_ALLOW_RAW_LAKE=1 lake build "$@" -- -DwarningAsError=true
    fi
  )
}

use_turbo_lean() {
  [[ "${ORB_SKIP_TURBO_LEAN:-0}" != "1" ]] && command -v turbo-lean >/dev/null 2>&1
}

# turbo-lean writes a workspace-scoped `lake_inputs_digest` (including the root
# project's `canonical_config_digest` whenever any package declares `extern_libs`)
# into `.lake/build/.turbo_verified_sources.json`. When a downstream package
# imports an upstream path dependency read-only, a mismatched manifest entry
# blocks warm adoption before Lake `.trace` verification runs. Clearing those
# manifests after building an upstream package lets downstream builds verify and
# adopt the freshly emitted Lake `.trace`/`.hash` sidecars directly.
clear_turbo_verified_manifests() {
  local pkg_dir="$1"
  if [[ -d "$pkg_dir/.lake" ]]; then
    find "$pkg_dir/.lake" -name .turbo_verified_sources.json -delete
  fi
}

run_lean_dep_build() {
  local pkg_dir="$1"
  shift
  if use_turbo_lean && [[ -f "$pkg_dir/lakefile.lean" ]]; then
    run_lean_pkg_build "$pkg_dir" "$@"
    clear_turbo_verified_manifests "$pkg_dir"
  fi
}

# With --with-tests, each package builds its binaries and its test executables in one
# turbo-lean run: a second run with a different target set rebuilds the whole package.
if [[ "$WITH_TESTS" == "1" ]]; then
  ORB_NET_LEAF_TARGETS+=("orb-net-leaf-test")
  ORB_BIN_TARGETS+=("orb-bin-test")
  ORB_NODE_TARGETS+=("orb-node-test")
  ORB_CORE_TARGETS+=("orb-core-test" "orb-spec-runner" "orb-airvpn-sidecar-test")
  ORB_LOCALD_TARGETS+=("orb-locald-test")
fi

# The release verifier must be able to rebuild host-sensitive imports.
# A common root keeps every native package inside its writable workspace.
if (( AUDIT )); then
  if (( ${#ORB_DESKTOP_TARGETS[@]} )); then
    echo "error: the release workspace excludes OrbDesktop" >&2
    exit 2
  fi
  targets=(Orb LeanMesh LeanSys OrbNetLeaf OrbBin OrbNode OrbCore OrbLocald OrbClient
    "${ORB_NET_LEAF_TARGETS[@]}" "${ORB_BIN_TARGETS[@]}" "${ORB_NODE_TARGETS[@]}"
    "${ORB_CORE_TARGETS[@]}" "${ORB_LOCALD_TARGETS[@]}" "${ORB_CLIENT_TARGETS[@]}")
  if (( WITH_TESTS )); then targets+=(orb-client-test); fi
  run_lean_pkg_build "$ROOT_DIR" "${targets[@]}"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    { echo 'targets<<END_TARGETS'; printf '%s\n' "${targets[@]}"; echo END_TARGETS; } >> "$GITHUB_OUTPUT"
  fi
else
# turbo-lean never compiles or publishes into outside-project path dependencies
# (`require ... from ".."` / `"../..."`). Pre-build required upstream libraries
# in topological order before any package that imports them.
NEED_ORB_SPEC=0
NEED_ORB_NET_LEAF=0
NEED_LEAN_MESH=0
NEED_ORB_BIN_LIB=0
NEED_ORB_NODE_LIB=0
if [[ "${ORB_SKIP_UPSTREAM_DEP_BUILDS:-0}" != "1" ]] && use_turbo_lean; then
  if [[ ${#ORB_BIN_TARGETS[@]} -gt 0 || ${#ORB_NODE_TARGETS[@]} -gt 0 || ${#ORB_CORE_TARGETS[@]} -gt 0 || ${#ORB_LOCALD_TARGETS[@]} -gt 0 || ${#ORB_DESKTOP_TARGETS[@]} -gt 0 ]]; then
    NEED_ORB_SPEC=1
  fi
  if [[ ${#ORB_BIN_TARGETS[@]} -gt 0 || ${#ORB_NODE_TARGETS[@]} -gt 0 || ${#ORB_CORE_TARGETS[@]} -gt 0 || ${#ORB_LOCALD_TARGETS[@]} -gt 0 ]]; then
    NEED_ORB_NET_LEAF=1
    NEED_LEAN_MESH=1
  fi
  if [[ ${#ORB_NODE_TARGETS[@]} -gt 0 || ${#ORB_CORE_TARGETS[@]} -gt 0 || ${#ORB_LOCALD_TARGETS[@]} -gt 0 ]]; then
    NEED_ORB_BIN_LIB=1
  fi
  if [[ ${#ORB_CORE_TARGETS[@]} -gt 0 ]]; then
    NEED_ORB_NODE_LIB=1
  fi
fi

if [[ "$NEED_ORB_SPEC" == "1" ]]; then
  run_lean_dep_build "$ROOT_DIR/lean" Orb
fi

if [[ "$NEED_LEAN_MESH" == "1" ]]; then
  run_lean_dep_build "$ROOT_DIR/lean/LeanMesh" LeanMesh
fi

if [[ "$NEED_ORB_NET_LEAF" == "1" && -f "$ROOT_DIR/lean/OrbNetLeaf/lakefile.lean" ]]; then
  # Build full `LeanSys` (including `LeanSys` / `LeanSys.Store` imported by
  # OrbNode/OrbCore/OrbLocald) alongside `OrbNetLeaf` in one invocation.
  if [[ ${#ORB_NET_LEAF_TARGETS[@]} -gt 0 ]]; then
    ORB_NET_LEAF_TARGETS=("LeanSys" "OrbNetLeaf" "${ORB_NET_LEAF_TARGETS[@]}")
  else
    ORB_NET_LEAF_TARGETS=("LeanSys" "OrbNetLeaf")
  fi
fi
if [[ ${#ORB_NET_LEAF_TARGETS[@]} -gt 0 ]]; then
  run_lean_pkg_build "$ROOT_DIR/lean/OrbNetLeaf" "${ORB_NET_LEAF_TARGETS[@]}"
  if [[ "$NEED_ORB_NET_LEAF" == "1" ]]; then
    clear_turbo_verified_manifests "$ROOT_DIR/lean/OrbNetLeaf"
  fi
fi

if [[ ${#ORB_CLIENT_TARGETS[@]} -gt 0 ]]; then
  run_lean_pkg_build "$ROOT_DIR/lean/OrbClient" "${ORB_CLIENT_TARGETS[@]}"
fi

if [[ ( "$NEED_ORB_BIN_LIB" == "1" || "${ORB_BUILD_PACKAGE_LIBS:-0}" == "1" ) && ${#ORB_BIN_TARGETS[@]} -gt 0 && -f "$ROOT_DIR/lean/OrbBin/lakefile.lean" ]] && use_turbo_lean; then
  ORB_BIN_TARGETS=("OrbBin" "${ORB_BIN_TARGETS[@]}")
elif [[ "$NEED_ORB_BIN_LIB" == "1" && ${#ORB_BIN_TARGETS[@]} -eq 0 && -f "$ROOT_DIR/lean/OrbBin/lakefile.lean" ]] && use_turbo_lean; then
  ORB_BIN_TARGETS=("OrbBin")
fi
if [[ ${#ORB_BIN_TARGETS[@]} -gt 0 ]]; then
  run_lean_pkg_build "$ROOT_DIR/lean/OrbBin" "${ORB_BIN_TARGETS[@]}"
  if [[ "$NEED_ORB_BIN_LIB" == "1" || "${ORB_BUILD_PACKAGE_LIBS:-0}" == "1" ]]; then
    clear_turbo_verified_manifests "$ROOT_DIR/lean/OrbBin"
  fi
fi

if [[ ( "$NEED_ORB_NODE_LIB" == "1" || "${ORB_BUILD_PACKAGE_LIBS:-0}" == "1" ) && ${#ORB_NODE_TARGETS[@]} -gt 0 && -f "$ROOT_DIR/lean/OrbNode/lakefile.lean" ]] && use_turbo_lean; then
  ORB_NODE_TARGETS=("OrbNode" "${ORB_NODE_TARGETS[@]}")
elif [[ "$NEED_ORB_NODE_LIB" == "1" && ${#ORB_NODE_TARGETS[@]} -eq 0 && -f "$ROOT_DIR/lean/OrbNode/lakefile.lean" ]] && use_turbo_lean; then
  ORB_NODE_TARGETS=("OrbNode")
fi
if [[ ${#ORB_NODE_TARGETS[@]} -gt 0 ]]; then
  run_lean_pkg_build "$ROOT_DIR/lean/OrbNode" "${ORB_NODE_TARGETS[@]}"
  if [[ "$NEED_ORB_NODE_LIB" == "1" || "${ORB_BUILD_PACKAGE_LIBS:-0}" == "1" ]]; then
    clear_turbo_verified_manifests "$ROOT_DIR/lean/OrbNode"
  fi
fi

if [[ ${#ORB_CORE_TARGETS[@]} -gt 0 ]]; then
  run_lean_pkg_build "$ROOT_DIR/lean/OrbCore" "${ORB_CORE_TARGETS[@]}"
fi

if [[ ${#ORB_LOCALD_TARGETS[@]} -gt 0 ]]; then
  run_lean_pkg_build "$ROOT_DIR/lean/OrbLocald" "${ORB_LOCALD_TARGETS[@]}"
fi

if [[ ${#ORB_DESKTOP_TARGETS[@]} -gt 0 ]]; then
  (
    cd "$ROOT_DIR/lean/OrbDesktop"
    if [[ -z "${LEAN_CC:-}" && -x /usr/bin/clang ]]; then
      export LEAN_CC=/usr/bin/clang
    fi
    run_lean_pkg_build "$ROOT_DIR/lean/OrbDesktop" "${ORB_DESKTOP_TARGETS[@]}"
  )
fi

fi

if [[ ${#OUT_DIRS[@]} -eq 0 ]]; then
  target_base="${CARGO_TARGET_DIR:-$ROOT_DIR/target}"
  OUT_DIRS=("$target_base/debug" "$target_base/release")
fi

LAKE_NET_LEAF_BIN_DIR="$ROOT_DIR/lean/OrbNetLeaf/.lake/build/bin"
LAKE_CLIENT_BIN_DIR="$ROOT_DIR/lean/OrbClient/.lake/build/bin"
LAKE_DESKTOP_BIN_DIR="$ROOT_DIR/lean/OrbDesktop/.lake/build/bin"
LAKE_BIN_DIR="$ROOT_DIR/lean/OrbBin/.lake/build/bin"
LAKE_NODE_BIN_DIR="$ROOT_DIR/lean/OrbNode/.lake/build/bin"
LAKE_CORE_BIN_DIR="$ROOT_DIR/lean/OrbCore/.lake/build/bin"
LAKE_LOCALD_BIN_DIR="$ROOT_DIR/lean/OrbLocald/.lake/build/bin"
for out_dir in "${OUT_DIRS[@]}"; do
  mkdir -p "$out_dir"
  for bin in "${BINS_TO_STAGE[@]}"; do
    if [[ "$bin" == "orb-net-leaf-test" ]]; then
      src="$LAKE_NET_LEAF_BIN_DIR/$bin"
    elif [[ "$bin" == "orb-client-test" ]]; then
      src="$LAKE_CLIENT_BIN_DIR/$bin"
    elif [[ "$bin" == "sandboxed-node" || "$bin" == "orb-node-test" ]]; then
      src="$LAKE_NODE_BIN_DIR/$bin"
    elif [[ "$bin" == "orb-core" || "$bin" == "orb-core-test" || "$bin" == "orb-spec-runner" || "$bin" == "orb-airvpn-sidecar-test" ]]; then
      src="$LAKE_CORE_BIN_DIR/$bin"
    elif [[ "$bin" == "orb-locald" || "$bin" == "orb-locald-test" ]]; then
      src="$LAKE_LOCALD_BIN_DIR/$bin"
    elif [[ "$bin" == "orb-desktop-native" ]]; then
      src="$LAKE_DESKTOP_BIN_DIR/$bin"
    else
      src="$LAKE_BIN_DIR/$bin"
    fi
    if [[ ! -x "$src" ]]; then
      echo "error: expected built binary missing at $src" >&2
      exit 1
    fi
    verify_binary_arch "$src"
    # Startup objects and warm build trees may predate our compiler flags.
    if [[ "$TARGET_ARCH" == x86_64 && "$(uname -s)" == Linux ]]; then
      python3 "$ROOT_DIR/scripts/orb_release.py" check-x86-isa "$src"
    fi
    elab_syms="$(nm -u "$src" 2>/dev/null | grep -c lean_elab || true)"
    if [[ "$elab_syms" -ne 0 ]]; then
      echo "error: production binary $src links lean_elab ($elab_syms symbols)" >&2
      exit 1
    fi
    install -m 0755 "$src" "$out_dir/$bin"
    if [[ "$(uname -s)" == "Linux" && -n "${LD_LIBRARY_PATH:-}" ]] && command -v patchelf >/dev/null 2>&1; then
      patchelf --add-rpath "${LD_LIBRARY_PATH}" "$out_dir/$bin" 2>/dev/null || true
    fi
    if [[ "$bin" == "orb-core" ]]; then
      ln -sfn orb-core "$out_dir/sandboxed-sh"
    fi
  done
done

if [[ "$WITH_TESTS" == "1" ]]; then
  run_self_test "$ROOT_DIR/lean/OrbNetLeaf/.lake/build/bin/orb-net-leaf-test"
  run_self_test "$ROOT_DIR/lean/OrbBin/.lake/build/bin/orb-bin-test"
  run_self_test "$ROOT_DIR/lean/OrbNode/.lake/build/bin/orb-node-test"
  if (( ! AUDIT )); then run_lean_pkg_build "$ROOT_DIR/lean/OrbClient" orb-client-test; fi
  run_self_test "$ROOT_DIR/lean/OrbClient/.lake/build/bin/orb-client-test"
  run_self_test "$ROOT_DIR/lean/OrbCore/.lake/build/bin/orb-core-test"
  run_self_test "$ROOT_DIR/lean/OrbCore/.lake/build/bin/orb-spec-runner" --fixtures "$ROOT_DIR/shared/orb-spec/fixtures"
  run_self_test "$ROOT_DIR/lean/OrbLocald/.lake/build/bin/orb-locald-test"
fi
