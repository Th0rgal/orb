#!/usr/bin/env bash
# Install native compiler entry points before restoring any Lake or C objects.
# The content of this file participates in every native cache key.
set -euo pipefail

dir="$RUNNER_TEMP/orb-cc"
mkdir -p "$dir"
flags=
if [[ "$(uname -m)" == x86_64 ]]; then
  flags='-march=x86-64 -mtune=generic -mno-avx -mno-avx2 -mno-avx512f -mno-bmi -mno-bmi2 -mno-fma -mno-f16c -mno-lzcnt -mno-movbe'
  # lean-sys calls cc directly. Expose just cc to other jobs' build steps,
  # leaving the bundled clang on PATH for non-native targets (e.g. wasm).
  mkdir -p "$dir/path"
  printf '%s\n' '#!/bin/sh' "exec /usr/bin/ccache /usr/bin/cc \"\$@\" $flags" > "$dir/path/cc"
  chmod 755 "$dir/path/cc"
  echo "$dir/path" >> "$GITHUB_PATH"
fi

# Lean emits deeply nested C for long do blocks (SelfTest/Proxy.c).
printf '%s\n' '#!/bin/sh' "exec /usr/bin/ccache /usr/bin/clang -fbracket-depth=4096 \"\$@\" $flags" > "$dir/clang"
chmod 755 "$dir/clang"
echo "LEAN_CC=$dir/clang" >> "$GITHUB_ENV"

if [[ -n "$flags" ]]; then
  # The host CRT can raise the ELF ISA floor even with an explicit -march.
  # Check the final link using the same two entry points that build our code.
  for compiler in "$dir/clang" "$dir/path/cc"; do
    "$compiler" -x c - -o "$dir/probe" <<'C'
#if !defined(__x86_64__) || defined(__SSE3__) || defined(__AVX__)
#error expected baseline x86-64 compiler
#endif
int main(void) { return 0; }
C
    notes=$(LC_ALL=C readelf -n "$dir/probe")
    if ! grep -Eq 'x86 ISA needed: x86-64-baseline[[:space:]]*$' <<< "$notes" ||
        grep -Eq 'x86 ISA needed: .*x86-64-v[[:digit:]]' <<< "$notes"; then
      echo "error: $compiler did not link a baseline x86-64 executable. Check the runner CRT." >&2
      echo "$notes" >&2
      exit 1
    fi
  done
fi
