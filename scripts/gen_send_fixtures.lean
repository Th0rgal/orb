import Orb.SendSpec

open Orb.Send

-- Expected results come from the typed journal, independently of scalar lowering.
private def sample (name : String) (i : Intent) (p : Phase) (ev : Evidence)
    (draft : Option DraftRef) : String :=
  let (kind, same) := ev.tags i
  let valid := if i.key.scope = "" ∨ i.key.messageId = "" then 0 else 1
  let inScope := if draft.map DraftRef.scope = some i.key.scope then 1 else 0
  let rev := (draft.map DraftRef.revision).getD 0
  let code := outcome (reconcile i p ev) draft
  let tags := s!"1,{p.code},{kind},{valid},{same},{inScope}"
  s!"\{\"name\":\"{name}\",\"tags\":[{tags}],\"words\":[\"{i.revision}\",\"{rev}\"],\"code\":{code}}"

def main : IO Unit := do
  let i : Intent := ⟨⟨"account/mission", "α"⟩, 9007199254740992⟩
  let missing : Intent := ⟨⟨"account/mission", ""⟩, 0⟩
  let top := { i with revision := 18446744073709551615 }
  let d := some i.draft
  let cases := [
    sample "receipt" i .pending (.confirmed i.key) d,
    sample "conflict" i .pending (.uncertain i.key) d,
    sample "refusal" i .uncertain (.refused i.key) d,
    sample "late-echo" i .rejected (.confirmed i.key) d,
    sample "stale-failure" i .accepted (.refused i.key) d,
    sample "duplicate" i .accepted (.confirmed i.key) d,
    sample "adjacent-revision" i .uncertain (.confirmed i.key) (some ⟨i.key.scope, i.revision + 1⟩),
    sample "wrong-draft" i .pending (.confirmed i.key) (some ⟨"other", i.revision⟩),
    sample "absent-draft" i .pending (.confirmed i.key) none,
    sample "unkeyed" i .pending .unkeyed d,
    sample "other-id" i .pending (.confirmed ⟨i.key.scope, "β"⟩) d,
    sample "other-scope" i .uncertain (.confirmed ⟨"other", i.key.messageId⟩) d,
    sample "empty-id" missing .pending (.confirmed missing.key) (some missing.draft),
    sample "unsigned-maximum" top .uncertain (.confirmed top.key) (some top.draft),
    sample "uncertain-after-rejection" i .rejected (.uncertain i.key) d,
    sample "foreign-refusal" i .pending (.refused missing.key) d
  ]
  IO.println ("{\"cases\":[\n" ++ ",\n".intercalate cases ++ "\n]}")
