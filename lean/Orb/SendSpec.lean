import Orb.Kernel
import Orb.Send

namespace Orb.Send

/-- Only a keyed confirmation can move an unaccepted entry to accepted. -/
theorem acceptance_requires_identity (i : Intent) (p : Phase) (ev : Evidence)
    (openEntry : p ≠ .accepted) (h : (reconcile i p ev).phase = .accepted) :
    i.key.scope ≠ "" ∧ i.key.messageId ≠ "" ∧ ev = .confirmed i.key := by
  cases ev <;> simp only [reconcile] at h
  all_goals (repeat' split at h) <;> simp_all [not_or]

/-- A single event cannot confirm two distinct sends, even with identical payloads. -/
theorem one_echo_one_send (a b : Intent) (pa pb : Phase) (ev : Evidence)
    (ha : pa ≠ .accepted) (hb : pb ≠ .accepted)
    (ca : (reconcile a pa ev).phase = .accepted)
    (cb : (reconcile b pb ev).phase = .accepted) : a.key = b.key := by
  exact Evidence.confirmed.inj ((acceptance_requires_identity a pa ev ha ca).2.2.symm.trans
    (acceptance_requires_identity b pb ev hb cb).2.2)

/-- Unrelated observations leave even a rejected entry unchanged. -/
theorem foreign_ignored (i : Intent) (p : Phase) (k : Key) (other : k ≠ i.key) :
    reconcile i p (.confirmed k) = ⟨p, none⟩ ∧
    reconcile i p (.refused k) = ⟨p, none⟩ ∧
    reconcile i p (.uncertain k) = ⟨p, none⟩ := by
  simp [reconcile, other]

/-- Progress after any earlier failure, conditional on delivery of exact evidence. -/
theorem confirmation_settles (i : Intent) (p : Phase) (openEntry : p ≠ .accepted)
    (scope : i.key.scope ≠ "") (id : i.key.messageId ≠ "") :
    reconcile i p (.confirmed i.key) = ⟨.accepted, some i.draft⟩ := by
  simp [reconcile, openEntry, scope, id]

/-- Neither a duplicate receipt nor a stale failure can issue another delete. -/
theorem accepted_stable (i : Intent) (ev : Evidence) :
    reconcile i .accepted ev = ⟨.accepted, none⟩ := by
  simp [reconcile]

/-- A successful delete identifies both the accepted intent and the *current*
    draft. Failed, uncertain and unkeyed observations cannot clear anything. -/
theorem clear_safe (i : Intent) (p : Phase) (ev : Evidence) (current : DraftRef)
    (h : afterClear (reconcile i p ev) (some current) = none) :
    p ≠ .accepted ∧ ev = .confirmed i.key ∧ current = i.draft := by
  simp [afterClear] at h
  cases ev <;> simp only [reconcile] at h
  all_goals (repeat' split at h) <;> simp_all [not_or]

theorem replacement_survives (i : Intent) (p : Phase) (ev : Evidence) (current : DraftRef)
    (changed : current ≠ i.draft) :
    afterClear (reconcile i p ev) (some current) = some current := by
  have keep := fun h => changed (clear_safe i p ev current h).2.2
  unfold afterClear at *
  split <;> simp_all

theorem matching_draft_cleared (i : Intent) (p : Phase) (openEntry : p ≠ .accepted)
    (scope : i.key.scope ≠ "") (id : i.key.messageId ≠ "") :
    afterClear (reconcile i p (.confirmed i.key)) (some i.draft) = none := by
  rw [confirmation_settles i p openEntry scope id]
  simp [afterClear]

def Phase.code : Phase → UInt8
  | .pending => 0
  | .uncertain => 1
  | .rejected => 2
  | .accepted => 3

def Evidence.tags (i : Intent) : Evidence → UInt8 × UInt8
  | .unkeyed => (0, 0)
  | .confirmed k => (1, if k = i.key then 1 else 0)
  | .refused k => (2, if k = i.key then 1 else 0)
  | .uncertain k => (3, if k = i.key then 1 else 0)

/-- Encode the exact identity comparisons at the boundary, retaining both revisions. -/
def scalar (i : Intent) (p : Phase) (ev : Evidence) (current : Option DraftRef) : UInt8 :=
  let (kind, same) := ev.tags i
  Orb.Kernel.sendReconcileStep 1 p.code kind
    (if i.key.scope = "" ∨ i.key.messageId = "" then 0 else 1) same
    (if current.map DraftRef.scope = some i.key.scope then 1 else 0)
    i.revision ((current.map DraftRef.revision).getD 0)

def outcome (d : Decision) (current : Option DraftRef) : UInt8 :=
  d.phase.code + (if current.isSome && (afterClear d current).isNone then 4 else 0)

private theorem cleared (p : Phase) (i : Intent) (current : Option DraftRef) :
    outcome ⟨p, some i.draft⟩ current =
    p.code + (if current.map DraftRef.scope = some i.key.scope ∧
        i.revision = (current.map DraftRef.revision).getD 0 then 4 else 0) := by
  cases current with
  | none => simp [outcome]
  | some d =>
    cases d
    simp [outcome, afterClear, Intent.draft]
    split <;> simp_all [eq_comm]

private theorem kept (p : Phase) (current : Option DraftRef) :
    outcome ⟨p, none⟩ current = p.code := by
  cases current <;> simp [outcome, afterClear]

set_option maxHeartbeats 1400000 in
/-- Full output equivalence for all strings, evidence, phases and draft revisions. -/
theorem scalar_refines (i : Intent) (p : Phase) (ev : Evidence) (current : Option DraftRef) :
    scalar i p ev current = outcome (reconcile i p ev) current := by
  cases ev <;> cases p <;>
    simp [scalar, Evidence.tags, Orb.Kernel.sendReconcileStep, Phase.code, reconcile,
      apply_ite (outcome · current), kept, cleared] <;>
    (repeat' split) <;> simp_all

theorem invalid_scalar_refused (v p ev valid same scopedDraft : UInt8) (r d : UInt64)
    (bad : v ≠ 1 ∨ p > 3 ∨ ev > 3 ∨ valid > 1 ∨ same > 1 ∨ scopedDraft > 1) :
    Orb.Kernel.sendReconcileStep v p ev valid same scopedDraft r d = 255 := by
  rcases bad with h | h | h | h | h | h <;> simp [Orb.Kernel.sendReconcileStep, h]

/-- The wire result authorizing acceptance and draft deletion is returned
    exactly for a valid matching confirmation of an open send with the
    current draft in scope at the submitted revision. Covers arbitrary tags,
    including malformed requests and duplicate confirmations. -/
theorem send_reconcile_clear_iff
    (version phase evidence validKey sameKey draftInScope : UInt8)
    (revision draftRevision : UInt64) :
    Orb.Kernel.sendReconcileStep version phase evidence validKey sameKey draftInScope
      revision draftRevision = 7 ↔
    version = 1 ∧ phase < 3 ∧ evidence = 1 ∧ validKey = 1 ∧ sameKey = 1 ∧
      draftInScope = 1 ∧ revision = draftRevision := by
  simp [Orb.Kernel.sendReconcileStep]
  (repeat' split) <;> simp [← UInt8.toNat_inj, UInt8.lt_iff_toNat_lt, ← UInt64.toNat_inj] at * <;> omega

namespace Regression

/-- An echo for an earlier submission can confirm it without clearing the
replacement draft. Adjacent revisions starting at 2^53 must remain distinct. -/
theorem wire_preserves_replacement :
    Orb.Kernel.sendReconcileStep 1 0 1 1 1 1 9007199254740992 9007199254740993 = 3 := by decide

private def a : Intent := ⟨⟨"account/mission", "a"⟩, 9007199254740992⟩
private def b : Intent := ⟨⟨"account/mission", "b"⟩, 9007199254740993⟩

/-- A 409, a failed retry, a late echo and another stale response. The two
    adjacent revisions would alias if round-tripped through a JS number. -/
theorem late_echo :
    let conflict := reconcile a .pending (.uncertain a.key)
    let refused := reconcile a conflict.phase (.refused a.key)
    let echo := reconcile a refused.phase (.confirmed a.key)
    conflict.phase = .uncertain ∧ refused.phase = .rejected ∧
    echo.phase = .accepted ∧ afterClear echo (some b.draft) = some b.draft ∧
    afterClear echo (some a.draft) = none ∧
    reconcile a echo.phase (.confirmed a.key) = ⟨.accepted, none⟩ ∧
    reconcile a echo.phase (.refused a.key) = ⟨.accepted, none⟩ := by decide

/-- Mutate only the evidence used for a later unkeyed turn with matching text. -/
private def byText (i : Intent) (sameText : Bool) (baseline seq : Nat) : Decision :=
  reconcile i .pending (if sameText && seq > baseline then .confirmed i.key else .unkeyed)

theorem kill_content_match :
    (byText a true 20 21).phase = .accepted ∧ (byText b true 20 21).phase = .accepted ∧
    (reconcile a .pending .unkeyed).phase = .pending ∧
    (reconcile b .pending .unkeyed).phase = .pending ∧
    (reconcile a .pending (.confirmed a.key)).phase = .accepted ∧
    (reconcile b .pending (.confirmed a.key)).phase = .pending := by decide

/-- Removing the revision comparison loses the newer draft in the same scope. -/
private def clearByScope (d : Decision) (current : DraftRef) : Option DraftRef :=
  if d.clear.map DraftRef.scope = some current.scope then none else some current

theorem kill_scope_only :
    let d := reconcile a .uncertain (.confirmed a.key)
    clearByScope d b.draft = none ∧ afterClear d (some b.draft) = some b.draft := by decide

end Regression
end Orb.Send
