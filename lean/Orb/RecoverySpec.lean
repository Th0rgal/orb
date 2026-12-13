/- Terminal answer recovery. Assumptions at the storage boundary are in
   docs/specs/answer-recovery.md. No network liveness is assumed. -/
import Orb.Kernel

namespace Orb.RecoverySpec

open Orb.Kernel

/-- Two allowed encodings for display, depending on whether rows must first be committed. -/
def displays (code : UInt8) : Prop := code = 4 ∨ code = 20

/-- No branch, including malformed wire inputs, can certify a preview.
    Compare the admitted range to the terminal, independently of the action code. -/
theorem display_safe (v scope kind spent : UInt8)
    (cursor lo hi t m rev row rr : UInt64)
    (h : displays (recoverAnswerStep v scope kind spent cursor lo hi t m rev row rr)) :
    v = 1 ∧ scope = 1 ∧ kind = 1 ∧ 0 < m ∧ m ≤ t ∧ row = m ∧ rr = rev ∧
    (t ≤ cursor ∨ (lo = cursor ∧ t ≤ hi)) := by
  by_cases hk : kind = 1
  · simp [recoverAnswerStep, displays, hk] at h
    split at h
    · simp at h
    next valid =>
      simp only [not_or] at valid
      (repeat' split at h) <;> try contradiction
      all_goals
        simp [not_or, UInt64.lt_iff_toNat_lt, UInt64.le_iff_toNat_le,
          ← UInt64.toNat_inj, ← UInt8.toNat_inj] at *
        omega
  · simp [recoverAnswerStep, displays, hk] at h
    split at h
    · simp at h
    next valid =>
      simp only [not_or] at valid
      obtain ⟨⟨⟨⟨⟨_, bounded⟩, _⟩, _⟩, _⟩, _⟩ := valid
      have lt : kind ≤ 4 := UInt8.not_lt.mp bounded
      have cases : kind = 0 ∨ kind = 2 ∨ kind = 3 ∨ kind = 4 := by
        simp [← UInt8.toNat_inj, UInt8.le_iff_toNat_le] at hk lt ⊢
        omega
      rcases cases with hc | hc | hc | hc
        <;> simp [hc] at h
        <;> split at h
        <;> simp at h

/-- For an admitted decision the terminal outcome is neither lost nor invented.
    Compare the action bits consumed by clients, independently of page progress. -/
theorem outcome_iff (v scope kind spent : UInt8)
    (c lo hi t m rev row rr : UInt64)
    (ok : recoverAnswerStep v scope kind spent c lo hi t m rev row rr ≠ 0) :
    let action := recoverAnswerStep v scope kind spent c lo hi t m rev row rr &&& 15
    (action = 5 ↔ kind = 2) ∧ (action = 6 ↔ kind = 3) ∧ (action = 7 ↔ kind = 4) := by
  by_cases hk : kind = 1
  · subst kind
    simp [recoverAnswerStep]
    (repeat' split) <;> decide
  · simp [recoverAnswerStep, hk] at ok
    have choices : kind = 0 ∨ kind = 2 ∨ kind = 3 ∨ kind = 4 := by
      have bounded := ok.2.2.1
      simp [← UInt8.toNat_inj, UInt8.le_iff_toNat_le] at bounded hk ⊢
      omega
    rcases choices with h | h | h | h <;> subst kind <;> simp [recoverAnswerStep] at ok ⊢
    all_goals split
    all_goals try (split <;> decide)
    all_goals simp_all <;> grind

/-- Exhaustion requires manual retry exactly when a text reply is still
    missing range coverage or the matching immutable row. -/
theorem retry_iff (v scope kind spent : UInt8)
    (c lo hi t m rev row rr : UInt64)
    (ok : recoverAnswerStep v scope kind spent c lo hi t m rev row rr ≠ 0) :
    (recoverAnswerStep v scope kind spent c lo hi t m rev row rr &&& 15) = 8 ↔
      kind = 1 ∧ spent = 1 ∧ ((c < t ∧ hi < t) ∨ row ≠ m ∨ rr ≠ rev) := by
  by_cases hk : kind = 1
  · subst kind
    simp [recoverAnswerStep] at ok ⊢
    split
    · grind
    · by_cases less : c < hi <;> simp [less]
      all_goals (repeat' split) <;> simp_all <;> grind
  · simp [recoverAnswerStep, hk] at ok
    have choices : kind = 0 ∨ kind = 2 ∨ kind = 3 ∨ kind = 4 := by
      have bounded := ok.2.2.1
      simp [← UInt8.toNat_inj, UInt8.le_iff_toNat_le] at bounded hk ⊢
      omega
    rcases choices with h | h | h | h <;> subst kind <;> simp [recoverAnswerStep]
    all_goals (repeat' split) <;> decide

/-- The cursor read back after a successful transaction. Failed transactions
    retain the old cursor. This function consumes the ABI commit bit. -/
def commit (cursor hi : UInt64) (code : UInt8) : UInt64 :=
  if 16 ≤ code then hi else cursor

theorem commit_safe (v scope kind spent : UInt8) (cursor lo hi t m rev row rr : UInt64)
    (h : commit cursor hi (recoverAnswerStep v scope kind spent cursor lo hi t m rev row rr) ≠ cursor) :
    v = 1 ∧ scope = 1 ∧ lo = cursor ∧ cursor < hi := by
  simp [recoverAnswerStep, commit] at h
  split at h <;> split at h <;> try simp at h
  all_goals
    rename_i valid
    simp only [not_or, Decidable.not_not] at valid
    split at h
    · rename_i hlt
      obtain ⟨⟨⟨⟨⟨⟨version, inScope⟩, _⟩, _⟩, _, noGap⟩, _⟩, _⟩ := valid
      exact ⟨version, inScope, Decidable.byContradiction (fun he => noGap ⟨hlt, he⟩), hlt⟩
    · (repeat' split at h) <;> simp at h

/-- A fixed immutable answer reference in one scoped history. -/
structure Answer where
  terminal : UInt64
  message : UInt64
  revision : UInt64
  positive : 0 < message
  ordered : message ≤ terminal

/-- During range replay it is safe to fetch the body separately. -/
def applyPage (a : Answer) (cursor lo hi : UInt64) : UInt64 :=
  commit cursor hi (recoverAnswerStep 1 1 1 0 cursor lo hi a.terminal a.message a.revision 0 0)

theorem advance (a : Answer) (c h : UInt64) (le : c ≤ h) :
    applyPage a c c h = h := by
  have pos := a.positive
  have ord := a.ordered
  have nz : a.message ≠ 0 := by intro he; simp [he] at pos
  simp [applyPage, commit, recoverAnswerStep, UInt64.not_lt.mpr le,
    UInt64.not_lt.mpr ord, nz]
  split
  · (repeat' split) <;> simp_all
  · rename_i no
    have eq := UInt64.le_antisymm le (UInt64.not_lt.mp no)
    simp [eq]

theorem replay (a : Answer) (c l h : UInt64) (old : h ≤ c) :
    applyPage a c l h = c := by
  apply Decidable.byContradiction
  intro changed
  exact UInt64.not_lt.mpr old (commit_safe _ _ _ _ _ _ _ _ _ _ _ _ changed).2.2.2

theorem split_page (a : Answer) (l k h : UInt64) (lk : l ≤ k) (kh : k ≤ h) :
    applyPage a (applyPage a l l k) k h = applyPage a l l h := by
  rw [advance _ _ _ lk, advance _ _ _ kh, advance _ _ _ (UInt64.le_trans lk kh)]


/-- The list contains the *attested bounds*, never maxima of received rows.
    The start of each subsequent range is the end of the last. -/
inductive Chain : UInt64 → List (UInt64 × UInt64) → UInt64 → Prop
  | empty (c : UInt64) : Chain c [] c
  | next {c h t : UInt64} {rest : List (UInt64 × UInt64)} :
      c ≤ h → Chain h rest t → Chain c ((c, h) :: rest) t

def deliver (a : Answer) (cursor : UInt64) (pages : List (UInt64 × UInt64)) : UInt64 :=
  pages.foldl (fun c p => applyPage a c p.1 p.2) cursor

theorem catches_up (a : Answer) {c endSeq : UInt64} {pages : List (UInt64 × UInt64)}
    (chain : Chain c pages endSeq) : deliver a c pages = endSeq := by
  induction chain with
  | empty => rfl
  | next le _ ih => simpa only [deliver, List.foldl_cons, advance _ _ _ le] using ih

/-- Only fully materialized immutable rows belong in this history.
    Treat conflicting payloads for a single key as an upstream storage error. -/
structure Scope where
  mission : String
  attempt : String
  epoch : UInt64
  projection : String
  deriving DecidableEq

structure Row where
  scope : Scope
  seq : UInt64
  revision : UInt64
  text : String

/-- Independent reference lookup in one immutable history. -/
def lookup (s : Scope) (a : Answer) (rows : List Row) : Option Row :=
  rows.find? (fun r => decide (r.scope = s ∧ r.seq = a.message ∧ r.revision = a.revision))

/-- The adapter reconciles after committing rows, with no outstanding page.
    The scope check here binds a terminal notice to the current view. -/
def visible (s notice : Scope) (a : Answer) (c : UInt64) (rows : List Row) : Option String :=
  let r := lookup s a rows
  let code := recoverAnswerStep 1 (if s = notice then 1 else 0) 1 0 c c c
    a.terminal a.message a.revision ((r.map Row.seq).getD 0) ((r.map Row.revision).getD 0)
  if code == 4 then r.map Row.text else none

theorem isolated (s notice : Scope) (a : Answer) (c : UInt64) (rows : List Row)
    (stale : s ≠ notice) : visible s notice a c rows = none := by
  simp [visible, stale, recoverAnswerStep]

theorem lookup_sound (s : Scope) (a : Answer) (rows : List Row) {r : Row}
    (found : lookup s a rows = some r) :
    r ∈ rows ∧ r.scope = s ∧ r.seq = a.message ∧ r.revision = a.revision := by
  have hit := List.find?_some (show rows.find? _ = some r from found)
  exact ⟨List.mem_of_find?_eq_some found, of_decide_eq_true hit⟩

theorem matches_history (s : Scope) (a : Answer) (c : UInt64) (rows : List Row) :
    visible s s a c rows =
      if a.terminal ≤ c then (lookup s a rows).map Row.text else none := by
  unfold visible
  cases h : lookup s a rows with
  | none => simp
  | some r =>
    obtain ⟨_, _, msg, rev⟩ := lookup_sound s a rows h
    have nz : a.message ≠ 0 := by
      have pos := a.positive
      intro he
      simp [he] at pos
    by_cases enough : a.terminal ≤ c
    · simp [recoverAnswerStep, msg, rev, nz, UInt64.not_lt.mpr a.ordered, enough,
        UInt64.not_lt.mpr enough]
    · simp [recoverAnswerStep, msg, rev, nz, UInt64.not_lt.mpr a.ordered, enough,
        UInt64.not_le.mp enough]

/-- Recovery is conditional on actual delivery of both coverage and the named
    body. No retry policy or fairness assumption appears in the conclusion. -/
theorem recovery (s : Scope) (a : Answer) {c endSeq : UInt64}
    {pages : List (UInt64 × UInt64)} (chain : Chain c pages endSeq)
    (enough : a.terminal ≤ endSeq) (rows : List Row) (r : Row)
    (found : lookup s a rows = some r) :
    visible s s a (deliver a c pages) rows = some r.text := by
  simp [catches_up a chain, matches_history, enough, found]


/- The production decoder receives no authority to infer a missing body
   from a high-water mark, or to let a different attempt supply it. -/
private def view : Scope := ⟨"sample", "a", 3, "transcript"⟩
private def other : Scope := { view with attempt := "b" }
private def answer : Answer := ⟨94, 93, 2, by decide, by decide⟩
private def saved : Row := ⟨view, 93, 2, "saved"⟩

theorem delayed_suffix :
    deliver answer 0 [(0, 84), (84, 94), (84, 94)] = 94 ∧
    visible view view answer (deliver answer 0 [(0, 84)]) [saved] = none ∧
    visible view view answer (deliver answer 0 [(0, 84), (84, 94)]) [saved] = some "saved" := by
  decide

theorem mismatched_body :
    visible view view answer 94 [] = none ∧
    visible view view answer 94 [{saved with scope := other}, {saved with revision := 1},
      {saved with seq := 92}] = none := by decide

/-- Mutant treats seeing a row as evidence for coverage. -/
private def maxSeen (c observed : UInt64) : UInt64 := max c observed

theorem rejects_max_seen :
    visible view view answer (maxSeen 84 94) [saved] ≠ visible view view answer 84 [saved] := by
  decide

/-- Mutant looks up a sequence while ignoring revision. -/
private def bySequence (a : Answer) (rows : List Row) : Option String :=
  (rows.find? (fun row => row.seq == a.message)).map Row.text

theorem rejects_wrong_revision :
    let rows := [{ saved with revision := 1 }]
    bySequence answer rows ≠ visible view view answer 94 rows := by decide

/-- Terminal kinds must not trigger unbounded lookup of a nonexistent message. -/
theorem explicit_outcomes :
    recoverAnswerStep 1 1 2 0 84 84 84 94 0 0 0 0 = 5 ∧
    recoverAnswerStep 1 1 3 0 84 84 84 94 0 0 0 0 = 6 ∧
    recoverAnswerStep 1 1 4 0 84 84 84 94 0 0 0 0 = 7 := by decide

/-- Distinguish automatic continuation from user-initiated retry. -/
theorem requests :
    recoverAnswerStep 1 1 1 0 84 84 84 94 93 2 93 2 = 2 ∧
    recoverAnswerStep 1 1 1 0 84 84 94 94 93 2 0 0 = 19 ∧
    recoverAnswerStep 1 1 1 1 94 94 94 94 93 2 0 0 = 8 ∧
    recoverAnswerStep 1 1 1 0 94 94 94 94 93 2 0 0 = 3 ∧
    recoverAnswerStep 1 1 1 0 84 84 94 94 93 2 93 2 = 20 := by decide

theorem invalid_evidence :
    recoverAnswerStep 2 1 1 0 84 84 94 94 93 2 93 2 = 0 ∧
    recoverAnswerStep 1 0 1 0 84 84 94 94 93 2 93 2 = 0 ∧
    recoverAnswerStep 1 1 1 0 84 85 94 94 93 2 93 2 = 0 ∧
    recoverAnswerStep 1 1 1 0 84 84 80 94 93 2 93 2 = 0 := by decide

end Orb.RecoverySpec
