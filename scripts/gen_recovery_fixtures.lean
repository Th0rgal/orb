import Orb.Kernel

-- Decimal words are strings to retain all 64 bits in both TypeScript and Kotlin.
private def sample (name : String) (version scope kind spent : UInt8)
    (cursor lo hi t m rev body bodyRev : UInt64) : String :=
  let verdict := Orb.Kernel.recoverAnswerStep version scope kind spent
    cursor lo hi t m rev body bodyRev
  let words := [cursor, lo, hi, t, m, rev, body, bodyRev].map (fun n => s!"\"{n}\"")
  s!"\{\"name\":\"{name}\",\"tags\":[{version},{scope},{kind},{spent}],\"words\":[{",".intercalate words}],\"code\":{verdict}}"

def main : IO Unit := do
  let top : UInt64 := 18446744073709551615
  let cases := [
    sample "pending" 1 1 0 0 0 0 84 0 0 0 0 0,
    sample "pending-replayed" 1 1 0 0 84 84 84 0 0 0 0 0,
    sample "early-notice" 1 1 1 0 84 84 84 94 93 2 0 0,
    sample "body-ahead-of-coverage" 1 1 1 0 84 84 84 94 93 2 93 2,
    sample "hole" 1 1 1 0 84 85 94 94 93 2 93 2,
    sample "reversed" 1 1 1 0 84 84 80 94 93 2 93 2,
    sample "sparse-range" 1 1 1 0 84 84 90 94 93 2 0 0,
    sample "covered-missing-body" 1 1 1 0 90 90 94 94 93 2 0 0,
    sample "wrong-revision" 1 1 1 0 94 94 94 94 93 2 93 1,
    sample "wrong-body" 1 1 1 0 94 94 94 94 93 2 91 2,
    sample "exhausted" 1 1 1 1 94 94 94 94 93 2 0 0,
    sample "exhausted-advancing" 1 1 1 1 84 84 90 94 93 2 0 0,
    sample "manual-retry" 1 1 1 0 94 94 94 94 93 2 0 0,
    sample "recovered" 1 1 1 0 94 94 94 94 93 2 93 2,
    sample "combined" 1 1 1 0 84 84 94 94 93 2 93 2,
    sample "duplicate" 1 1 1 0 94 84 94 94 93 2 93 2,
    sample "old-page" 1 1 1 0 94 84 88 94 93 2 93 2,
    sample "stale-scope" 1 0 1 0 84 84 94 94 93 2 93 2,
    sample "unknown-version" 2 1 1 0 84 84 94 94 93 2 93 2,
    sample "bad-kind" 1 1 255 0 84 84 94 94 93 2 93 2,
    sample "bad-flag" 1 1 1 2 84 84 94 94 93 2 93 2,
    sample "invalid-reference" 1 1 1 0 84 84 94 94 95 2 95 2,
    sample "no-output" 1 1 2 0 84 84 84 94 0 0 0 0,
    sample "failed" 1 1 3 0 84 84 84 94 0 0 0 0,
    sample "cancelled" 1 1 4 0 84 84 84 94 0 0 0 0,
    sample "no-output-advancing" 1 1 2 0 84 84 94 94 0 0 0 0,
    sample "failed-advancing" 1 1 3 0 84 84 94 94 0 0 0 0,
    sample "cancelled-advancing" 1 1 4 0 84 84 94 94 0 0 0 0,
    sample "unsigned-maximum" 1 1 1 0 84 84 top top top top top top,
    sample "adjacent-large-revisions" 1 1 1 0 top top top top top top top (top - 1)
  ]
  IO.println ("{\"cases\":[\n" ++ ",\n".intercalate cases ++ "\n]}")
