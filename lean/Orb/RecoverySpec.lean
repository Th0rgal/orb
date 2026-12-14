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
  account : String
  mission : String
  generation : UInt64
  job : String
  epoch : UInt64
  projection : String
  deriving DecidableEq

structure Row where
  scope : Scope
  seq : UInt64
  revision : UInt64
  text : String
  deriving DecidableEq

/-- Local exact-key lookup in the materialized rows. -/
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


/-! ## From a canonical history to a materialized client view

The authority's immutable history may include unrelated projections, attempts
and revisions. A canonical answer has precisely one row at its terminal key.
A client prefix can have *any subset* of these records, including no body.
Only ranges, never the number or maximum sequence of rows, attest coverage. -/

structure History where
  scope : Scope
  answer : Answer
  records : List Row

/-- Independent specification. Select from authoritative records only,
    without looking at page bounds, cached rows, action codes or preview. -/
def History.named (h : History) : List Row :=
  h.records.filter fun r => decide (r.seq = h.answer.message ∧
    r.revision = h.answer.revision ∧ r.scope = h.scope)

structure Cache where
  cursor : UInt64
  records : List Row
  deriving DecidableEq

structure Page where
  scope : Scope
  version : UInt8
  lo : UInt64
  hi : UInt64
  records : List Row

def Page.validFor (p : Page) (h : History) : Prop := p.version = 1 ∧ p.scope = h.scope

/-- Check the proposed cache, then install payloads only if the production
    step sets its commit bit. Reconcile from the committed rows separately,
    exactly as for a cold restart. -/
def accept (h : History) (c : Cache) (p : Page) : Cache :=
  let a := h.answer
  let body := lookup h.scope a (c.records ++ p.records)
  let code := recoverAnswerStep p.version (if p.scope = h.scope then 1 else 0)
    1 0 c.cursor p.lo p.hi a.terminal a.message a.revision
    ((body.map Row.seq).getD 0) ((body.map Row.revision).getD 0)
  if (code &&& 16) != 0 then ⟨p.hi, c.records ++ p.records⟩ else c

def play (h : History) (c : Cache) (pages : List Page) : Cache :=
  pages.foldl (accept h) c

theorem accept_iff (h : History) (c : Cache) (p : Page) :
    accept h c p = if p.version = 1 ∧ p.scope = h.scope ∧ p.lo = c.cursor ∧ c.cursor < p.hi
      then ⟨p.hi, c.records ++ p.records⟩ else c := by
  have nz : h.answer.message ≠ 0 := by
    have pos := h.answer.positive
    intro he
    simp [he] at pos
  have body : ∀ r, lookup h.scope h.answer (c.records ++ p.records) = some r →
      r.seq = h.answer.message ∧ r.revision = h.answer.revision :=
    fun r found => (lookup_sound _ _ _ found).2.2
  dsimp only [accept]
  cases found : lookup h.scope h.answer (c.records ++ p.records)
  case' some r =>
    obtain ⟨msg, rev⟩ := body r found
    simp only [Option.map_some, Option.getD_some, msg, rev]
  all_goals
    simp [recoverAnswerStep, nz, UInt64.not_lt.mpr h.answer.ordered]
    by_cases hv : p.version = 1 <;> by_cases hs : p.scope = h.scope <;> simp [hv, hs]
    by_cases hl : c.cursor < p.hi <;> by_cases he : p.lo = c.cursor <;>
      simp [hl, he] <;> (repeat' split) <;>
        simp_all <;> grind

/-- Interleave arbitrary other scopes in any order. Removing them from
    the delivery stream preserves both the cursor and materialized rows. -/
theorem scope_filter (h : History) (c : Cache) (pages : List Page) :
    play h c pages = play h c (pages.filter fun p => decide (p.scope = h.scope)) := by
  induction pages generalizing c with
  | nil => rfl
  | cons p rest ih =>
    by_cases same : p.scope = h.scope
    · simpa [play, same] using ih (accept h c p)
    · have unchanged : accept h c p = c := by simp [accept_iff, same]
      simpa [play, same, unchanged] using ih c

/-- Replaying even a nonempty payload is idempotent on *both* fields. -/
theorem replay_records (h : History) (c : Cache) (p : Page) :
    accept h (accept h c p) p = accept h c p := by
  simp only [accept_iff]
  split <;> simp_all

theorem split_records (h : History) (c : Cache) (k t : UInt64)
    (left right : List Row) (lk : c.cursor < k) (kt : k < t) :
    accept h (accept h c ⟨h.scope, 1, c.cursor, k, left⟩) ⟨h.scope, 1, k, t, right⟩ =
      accept h c ⟨h.scope, 1, c.cursor, t, left ++ right⟩ := by
  simp [accept_iff, lk, kt, UInt64.lt_trans lk kt]

/-- Every mixed trace has a contiguous accepted subtrace for this scope.
    Unknown versions, holes and other projections may contain arbitrary rows. -/
theorem trace_safe (h : History) (c : Cache) (pages : List Page)
    (prefixRows : c.records ⊆ h.records)
    (honest : ∀ p ∈ pages, p.validFor h → p.records ⊆ h.records) :
    let result := play h c pages
    result.records ⊆ h.records ∧
      ∃ used : List Page, used.Sublist pages ∧
        (∀ p ∈ used, p.validFor h) ∧ Chain c.cursor (used.map fun p => (p.lo, p.hi)) result.cursor := by
  induction pages generalizing c with
  | nil => exact ⟨prefixRows, [], .slnil, by simp, .empty _⟩
  | cons p rest ih =>
    have tail := fun q hq => honest q (List.mem_cons_of_mem p hq)
    change (play h (accept h c p) rest).records ⊆ h.records ∧ _
    simp only [play, List.foldl_cons, accept_iff]
    split
    · rename_i yes
      obtain ⟨v, s, lo, lt⟩ := yes
      have valid : p.validFor h := ⟨v, s⟩
      obtain ⟨sub, used, inc, allowed, chain⟩ := ih ⟨p.hi, c.records ++ p.records⟩
        (List.append_subset.mpr ⟨prefixRows, honest p (by simp) valid⟩) tail
      refine ⟨sub, p :: used, .cons_cons p inc, ?_, ?_⟩
      · intro q mem
        rcases List.mem_cons.mp mem with rfl | m
        · exact valid
        · exact allowed q m
      · rw [List.map_cons, lo]
        exact .next (UInt64.le_of_lt lt) chain
    · obtain ⟨sub, used, inc, allowed, chain⟩ := ih c prefixRows tail
      exact ⟨sub, used, .cons p inc, allowed, chain⟩

/-- If the storage authority has one immutable row for this key, a successful
    local lookup is that row, regardless of record order and duplicates. -/
theorem lookup_refines (h : History) (r : Row) (canonical : h.named = [r])
    (rows : List Row) (faithful : rows ⊆ h.records) :
    lookup h.scope h.answer rows = if r ∈ rows then some r else none := by
  have named : r ∈ h.named := by rw [canonical]; simp
  obtain ⟨_, key⟩ := List.mem_filter.mp named
  obtain ⟨msg, rev, scope⟩ := of_decide_eq_true key
  cases found : lookup h.scope h.answer rows with
  | none =>
    have absent := List.find?_eq_none.mp (show rows.find? _ = none from found)
    have no : r ∉ rows := fun mem => absent r mem (decide_eq_true ⟨scope, msg, rev⟩)
    simp [no]
  | some body =>
    obtain ⟨mem, s, m, v⟩ := lookup_sound _ _ _ found
    have inAuthority : body ∈ h.named :=
      List.mem_filter.mpr ⟨faithful mem, decide_eq_true ⟨m, v, s⟩⟩
    rw [canonical, List.mem_singleton] at inAuthority
    subst body
    simp [mem]

/-- Observable safety and progress for arbitrary finite deliveries. The
    right side depends only on the canonical row, stored membership and
    coverage. No premise asserts a successful lookup in the client. -/
theorem display_iff_committed (h : History) (r : Row) (canonical : h.named = [r])
    (c : Cache) (pages : List Page)
    (prefixRows : c.records ⊆ h.records)
    (honest : ∀ p ∈ pages, p.validFor h → p.records ⊆ h.records) (text : String) :
    let result := play h c pages
    visible h.scope h.scope h.answer result.cursor result.records = some text ↔
      h.answer.terminal ≤ result.cursor ∧ r ∈ result.records ∧ text = r.text := by
  have faithful := (trace_safe h c pages prefixRows honest).1
  dsimp only
  rw [matches_history, lookup_refines h r canonical _ faithful]
  split <;> simp_all [eq_comm]
  intro le
  exact (UInt64.not_lt.mpr le ‹_ < _›).elim

/-- Honest adjacent pages may have no records at all for a filtered view. -/
theorem contiguous_cursor (h : History) (c : Cache) (pages : List Page) (t : UInt64)
    (same : ∀ p ∈ pages, p.validFor h)
    (chain : Chain c.cursor (pages.map fun p => (p.lo, p.hi)) t) :
    (play h c pages).cursor = t := by
  induction pages generalizing c with
  | nil => cases chain; rfl
  | cons p rest ih =>
    obtain ⟨v, s⟩ := same p (by simp)
    have tail := fun q hq => same q (List.mem_cons_of_mem p hq)
    simp only [List.map_cons] at chain
    have cons : ∀ {start l u : UInt64} {xs : List (UInt64 × UInt64)},
        Chain start ((l, u) :: xs) t → l = start ∧ start ≤ u ∧ Chain u xs t := by
      intro start l u xs hc
      cases hc with | next le sub => exact ⟨rfl, le, sub⟩
    obtain ⟨lo, le, restChain⟩ := cons chain
    change (play h (accept h c p) rest).cursor = t
    apply ih _ tail
    rw [accept_iff]
    by_cases lt : c.cursor < p.hi
    · simpa [v, s, lo, lt] using restChain
    · have eq := UInt64.le_antisymm le (UInt64.not_lt.mp lt)
      simpa [lt, eq] using restChain

/-- Arrival of the separately requested body. Keep an existing match,
    otherwise install the returned records. -/
def materialize (s : Scope) (a : Answer) (c : Cache) (reply : List Row) : Cache :=
  if (lookup s a c.records).isSome then c else { c with records := c.records ++ reply }

/-- Once the covered suffix and the requested authoritative body have been
    delivered, the reducer displays exactly the canonical text. The starting
    cache may have lost the body, even if its cursor was already caught up. -/
theorem finite_history_recovery (h : History) (r : Row) (canonical : h.named = [r])
    (c : Cache) (pages : List Page) (t : UInt64)
    (prefixRows : c.records ⊆ h.records)
    (valid : ∀ p ∈ pages, p.validFor h ∧ p.records ⊆ h.records)
    (chain : Chain c.cursor (pages.map fun p => (p.lo, p.hi)) t)
    (enough : h.answer.terminal ≤ t) :
    let final := materialize h.scope h.answer (play h c pages) h.named
    final.cursor = t ∧
      visible h.scope h.scope h.answer final.cursor final.records = some r.text ∧
      materialize h.scope h.answer final h.named = final := by
  have sub := (trace_safe h c pages prefixRows (fun p mem _ => (valid p mem).2)).1
  have pos := contiguous_cursor h c pages t (fun p mem => (valid p mem).1) chain
  have named : r ∈ h.named := by rw [canonical]; simp
  have auth : r ∈ h.records := (List.mem_filter.mp named).1
  have appended : (play h c pages).records ++ [r] ⊆ h.records :=
    List.append_subset.mpr ⟨sub, by simpa using auth⟩
  dsimp only
  by_cases present : r ∈ (play h c pages).records <;>
    simp [materialize, canonical, lookup_refines h r canonical _ sub, present,
      matches_history, pos, enough, lookup_refines h r canonical _ appended]

/- The production decoder receives no authority to infer a missing body
   from a high-water mark, or to let a different attempt supply it. -/
private def view : Scope := ⟨"account", "sample", 1, "a", 3, "transcript"⟩
private def other : Scope := { view with generation := 2, job := "b" }
private def answer : Answer := ⟨94, 93, 2, by decide, by decide⟩
private def saved : Row := ⟨view, 93, 2, "saved"⟩

private def stale : Row := { saved with scope := other, text := "stale" }
private def wrong : Row := { saved with revision := 1, text := "preview" }
private def history : History := ⟨view, answer, [stale, wrong, saved]⟩
private def start : Cache := ⟨84, []⟩
private def gap : Page := ⟨view, 1, 85, 94, [saved]⟩
private def sparse : Page := ⟨view, 1, 84, 92, []⟩
private def suffixPage : Page := ⟨view, 1, 92, 94, [wrong]⟩
private def caught : Cache := play history start [sparse, suffixPage]

/-- Witness all conditional progress premises, including the empty sparse page.
    The revision in the last range is *not* the referenced body. -/
theorem named_body_recovery :
    let final := materialize view answer caught history.named
    final.cursor = 94 ∧ visible view view answer final.cursor final.records = some "saved" ∧
      materialize view answer final history.named = final := by
  apply finite_history_recovery history saved (by decide) start [sparse, suffixPage] 94
  · exact List.nil_subset _
  · simp [Page.validFor, sparse, suffixPage, history]
  · exact .next (by decide) (.next (by decide) (.empty _))
  · decide

theorem no_prefix_shortcut :
    play history start [gap, { sparse with version := 2 }, { sparse with scope := other },
      { sparse with scope := { view with projection := "inbox" } }] = start ∧
    visible view view answer caught.cursor caught.records = none := by decide

private def appendAgain (c : Cache) (p : Page) : Cache :=
  { c with records := c.records ++ p.records }

theorem rejects_duplicate_commit :
    appendAgain caught suffixPage ≠ accept history caught suffixPage := by decide

private def withoutScope (rows : List Row) : Option String :=
  (rows.find? (fun row => row.seq == answer.message && row.revision == answer.revision)).map Row.text

theorem rejects_foreign_attempt :
    withoutScope history.records ≠ visible view view answer 94 history.records := by decide

/-- A reducer that suppresses every display action cannot satisfy the
    same witness. This quantifies over *all* such implementations. -/
theorem rejects_permanent_recovery (mutant : Cache → Option String)
    (stuck : ∀ c, mutant c = none) :
    let final := materialize view answer caught history.named
    mutant final ≠ visible view view answer final.cursor final.records := by
  dsimp only
  rw [stuck]
  decide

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
    (accept history start gap).cursor = 84 ∧
    visible view view answer (maxSeen 84 gap.hi) [saved] ≠
      visible view view answer (accept history start gap).cursor [saved] := by decide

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

/-! ## Exact scalar representation

Reference actions have no bits. A rejected request has no action and can
never commit a range. The outcome of a covered, materialized answer takes
priority over exhaustion, including the last allowed request. -/

inductive Action where
  | pending | fetchPage | fetchBody | display | noOutput | failed | cancelled | retry
  deriving DecidableEq

abbrev Decision := Option (Action × Bool)

def Action.tag : Action → UInt8
  | .pending => 1
  | .fetchPage => 2
  | .fetchBody => 3
  | .display => 4
  | .noOutput => 5
  | .failed => 6
  | .cancelled => 7
  | .retry => 8

def pack : Decision → UInt8
  | none => 0
  | some (a, write) => if write then a.tag + 16 else a.tag

def decode (code : UInt8) : Decision := do
  if code ≥ 32 then none else
    let a : Action ← match code &&& 15 with
      | 1 => some .pending
      | 2 => some .fetchPage
      | 3 => some .fetchBody
      | 4 => some .display
      | 5 => some .noOutput
      | 6 => some .failed
      | 7 => some .cancelled
      | 8 => some .retry
      | _ => none
    return (a, (code &&& 16) != 0)

theorem action_roundtrip (d : Decision) : decode (pack d) = d := by
  rcases d with _ | ⟨a, write⟩
  · decide
  · cases a <;> cases write <;> decide

/-- Validity stated positively. Replaying a range ending at or below
    coverage is harmless. Only an adjacent range can extend it. -/
abbrev Admitted (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) : Prop :=
  v = 1 ∧ scope = 1 ∧ kind ≤ 4 ∧ spent ≤ 1 ∧ lo ≤ hi ∧ (hi ≤ c ∨ lo = c) ∧
  (row ≠ 0 ∨ rr = 0) ∧
  ((kind = 1 ∧ 0 < m ∧ m ≤ t) ∨
   (kind ≠ 1 ∧ m = 0 ∧ rev = 0 ∧ (kind = 0 ↔ t = 0)))

def answerAction (spent : UInt8) (watermark t m rev row rr : UInt64) : Action :=
  if t ≤ watermark ∧ (row, rr) = (m, rev) then .display
  else if spent = 1 then .retry
  else if t ≤ watermark then .fetchBody
  else .fetchPage

def decision (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) : Decision :=
  if Admitted v scope kind spent c lo hi t m rev row rr then
    let action : Action :=
      if kind = 1 then answerAction spent (max c hi) t m rev row rr
      else if kind = 0 then .pending
      else if kind = 2 then .noOutput
      else if kind = 3 then .failed
      else .cancelled
    some (action, decide (c < hi))
  else none

theorem packed_decision (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) :
    recoverAnswerStep v scope kind spent c lo hi t m rev row rr =
      pack (decision v scope kind spent c lo hi t m rev row rr) := by
  unfold recoverAnswerStep
  dsimp only
  generalize ht : (if kind == 1 then m == 0 || m > t else
    m != 0 || rev != 0 || ((kind == 0) != (t == 0))) = invalid
  have zero : ((kind == 0) = (t == 0)) ↔ (kind = 0 ↔ t = 0) := by
    rw [Bool.eq_iff_iff]
    simp
  split
  next bad =>
    have denied : ¬Admitted v scope kind spent c lo hi t m rev row rr := by
      subst invalid
      by_cases ans : kind = 1 <;> simp [Admitted, ans, zero, UInt64.lt_iff_toNat_lt,
        UInt64.le_iff_toNat_le, UInt8.le_iff_toNat_le, UInt8.lt_iff_toNat_lt,
        ← UInt64.toNat_inj, ← UInt8.toNat_inj] at bad ⊢ <;> omega
    unfold decision
    simp only [denied, ↓reduceIte]
    rfl
  next good =>
    have valid : Admitted v scope kind spent c lo hi t m rev row rr := by
      subst invalid
      by_cases ans : kind = 1 <;> simp [Admitted, ans, zero, UInt64.lt_iff_toNat_lt,
        UInt64.le_iff_toNat_le, UInt8.le_iff_toNat_le, UInt8.lt_iff_toNat_lt,
        ← UInt64.toNat_inj, ← UInt8.toNat_inj] at good ⊢ <;> omega
    unfold decision
    rw [ite_eq_left valid]
    have choices : kind = 0 ∨ kind = 1 ∨ kind = 2 ∨ kind = 3 ∨ kind = 4 := by
      have bounded := valid.2.2.1
      simp [← UInt8.toNat_inj, UInt8.le_iff_toNat_le] at bounded ⊢
      omega
    have watermark : max c hi = if c < hi then hi else c := by
      rw [UInt64.max_def]
      split <;> split <;> simp_all [← UInt64.toNat_inj, UInt64.le_iff_toNat_le,
        UInt64.lt_iff_toNat_lt] <;> omega
    rcases choices with h | h | h | h | h <;> subst kind <;>
      simp [pack, Action.tag, watermark]
    simp only [answerAction]
    by_cases advance : c < hi <;> simp [advance] <;>
      (repeat' split) <;> simp_all <;> grind

theorem decode_decision (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) :
    decode (recoverAnswerStep v scope kind spent c lo hi t m rev row rr) =
      decision v scope kind spent c lo hi t m rev row rr := by
  rw [packed_decision, action_roundtrip]

/-- No valid packed action can wrap to refusal or spill into reserved bits. -/
theorem valid_tag (a : Action) (write : Bool) :
    let code := pack (some (a, write))
    0 < code ∧ code ≤ 24 ∧ (code &&& 15) = a.tag ∧ ((code &&& 16) != 0) = write := by
  cases a <;> cases write <;> decide

/-- All four ABI discriminants and every range and body field are arbitrary.
    Malformed evidence yields the literal zero code, not just a failed decoder. -/
theorem admitted_iff (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) :
    recoverAnswerStep v scope kind spent c lo hi t m rev row rr ≠ 0 ↔
      Admitted v scope kind spent c lo hi t m rev row rr := by
  rw [packed_decision]
  unfold decision
  split
  next ok =>
    refine iff_of_true ?_ ok
    intro eq
    apply UInt8.not_le.mpr (valid_tag _ _).1
    exact UInt8.le_of_eq eq
  next bad => exact iff_of_false (by decide) bad

theorem commit_bit_iff (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) :
    (recoverAnswerStep v scope kind spent c lo hi t m rev row rr &&& 16) ≠ 0 ↔
      Admitted v scope kind spent c lo hi t m rev row rr ∧ c < hi := by
  rw [packed_decision]
  unfold decision
  split
  next ok =>
    rw [← bne_iff_ne, (valid_tag _ _).2.2.2, decide_eq_true_eq]
    exact (and_iff_right ok).symm
  next bad => simp only [bad, false_and]; decide

/-- Exact cursor after consuming the exported commit bit on every kind
    of event. In particular it cannot regress or advance on a replay. -/
theorem committed_watermark (v scope kind spent : UInt8) (c lo hi t m rev row rr : UInt64) :
    let code := recoverAnswerStep v scope kind spent c lo hi t m rev row rr
    (if (code &&& 16) ≠ 0 then hi else c) =
      if Admitted v scope kind spent c lo hi t m rev row rr then max c hi else c := by
  dsimp only
  simp only [commit_bit_iff, UInt64.max_def]
  by_cases ok : Admitted v scope kind spent c lo hi t m rev row rr
  · rw [ite_eq_left ok]
    simp only [and_iff_right ok]
    split <;> split <;> simp_all [← UInt64.toNat_inj, UInt64.lt_iff_toNat_lt,
      UInt64.le_iff_toNat_le] <;> omega
  · simp only [ok, false_and, ↓reduceIte]

end Orb.RecoverySpec
