import Orb.AnswerMeasurementWireSpec

open Orb.AnswerMeasurement Orb.AnswerMeasurement.Wire

-- Derive the expected value from the typed observer, never the ABI implementation.
private def sample (name : String) (s : Open) (us : UInt64) (sig : Signal)
    (k : Key := s.key) : String :=
  let i := input sig
  let tags := s!"1,{phase s.pending},{i.kind},{i.flags}"
  let words := [s.deadlineMs, slot s.firstMs, s.key.scope, s.key.navigation, k.scope, k.navigation,
    us, i.checked, i.rendered]
  let w := ",".intercalate (words.map fun x => s!"\"{x}\"")
  let code := result (step (some s) ⟨k,us,sig⟩)
  s!"\{\"name\":\"{name}\",\"tags\":[{tags}],\"words\":[{w}],\"code\":{code}}"

def main : IO Unit := do
  let top : UInt64 := 18446744073709551615
  let n : UInt64 := 9007199254740992
  let s : Open := { key := ⟨top,n⟩, deadlineMs := 60000 }
  let r := { s with pending := .retry, firstMs := some 0 }
  let f := { s with pending := .refused, firstMs := some 60000 }
  let v : View := ⟨true,true⟩
  let off : View := ⟨true,false⟩
  let b : Frame := ⟨v,true,true,top,top⟩
  let cases := [
    sample "instant" s 0 (.body b),
    sample "round-up" s 1001 (.body b),
    sample "before-edge" s 59999999 (.body b),
    sample "at-edge" s 60000000 (.body b),
    sample "elapsed-max" s top (.body b),
    sample "retry-before-body" r 42 (.body b),
    sample "old-frame" s 42 (.body { b with checked := n, rendered := n+1 }),
    sample "missing-token" s 42 (.body { b with checked := 0, rendered := 0 }),
    sample "offscreen" s 42 (.body { b with view := off }),
    sample "background" s 42 (.body { b with view := ⟨false,true⟩ }),
    sample "unattested" s 42 (.body { b with attested := false }),
    sample "partial" s 42 (.body { b with fullBody := false }),
    sample "other-navigation" s 42 (.body b) ⟨top,n+1⟩,
    sample "other-scope" r 42 .lost ⟨top-1,n⟩,
    sample "retry" s 0 (.retry v),
    sample "hidden-retry" s 42 (.retry off),
    sample "hidden-refusal" s 42 (.refused off),
    sample "refusal" r 1234 (.refused v),
    sample "no-output" s 1000 (.noOutput v),
    sample "failed" r 2000 (.failure v),
    sample "cancelled" s 1 (.cancelled off),
    sample "depart" r 32 .depart,
    sample "lost" r top .lost,
    sample "early" s 59999999 (.deadline v true),
    sample "timeout" s 60000000 (.deadline v true),
    sample "not-covered" r 60000000 (.deadline v false),
    sample "not-visible" s top (.deadline off true),
    sample "retry-expired" r top (.deadline v true),
    sample "refused-expired" f top (.deadline v true)
  ]
  IO.println ("{\"cases\":[\n" ++ ",\n".intercalate cases ++ "\n]}")
