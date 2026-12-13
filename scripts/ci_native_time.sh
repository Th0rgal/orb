#!/usr/bin/env bash
# Last CCACHE_PREFIX component, after compile-one. Never print on the compiler
# streams (ccache can replay stderr on hits). Only report Lake output labels.
start=$EPOCHREALTIME
"$@"
rc=$?
end=$EPOCHREALTIME

# Keep measurement failures, including a full filesystem, advisory.
(
  out=
  while (( $# > 1 )); do
    if [[ $1 == -o ]]; then out=$2; break; fi
    shift
  done
  [[ $out =~ (^|/)\.lake/build/(ir/[a-zA-Z0-9_/-]+\.c\.o(\.export)?|bin/[a-zA-Z0-9_-]+)$ ]] || exit 0
  label=${BASH_REMATCH[2]}
  start=${start//[.,]/}
  end=${end//[.,]/}
  [[ $start =~ ^[0-9]{16}$ && $end =~ ^[0-9]{16}$ && $end -ge $start ]] || exit 0
  printf '{"output":"%s","start_us":%s,"duration_us":%d,"status":%d}\n' \
    "$label" "$start" "$((end - start))" "$rc" >> "$RUNNER_TEMP/orb-ci-timing/native.jsonl"
) 2>/dev/null || :
exit "$rc"
