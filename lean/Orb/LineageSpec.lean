import Orb.Lineage

namespace Orb.Lineage

/-- A worker, even with a newer model, is never evidence of a transfer.
    Insert the worker at any position in a replay. -/
theorem child_invisible (before after : List Fact) (parent child : MissionId)
    (cut : MissionId → Nat) (start : MissionId) (budget : Nat) :
    resolve (before ++ .child parent child :: after) cut start budget =
      resolve (before ++ after) cut start budget := by
  have same (id r : Nat) : select id r (before ++ .child parent child :: after) =
      select id r (before ++ after) := by
    induction before with
    | nil => rfl
    | cons h t ih => cases h <;> simp only [List.cons_append, select, ih]
  unfold resolve
  simp only [same]

/-- Every visible successor or explicit clear has an actual source record
    in the bounded history, even when other sources reuse revision numbers. -/
theorem backed_by_record (facts : List Fact) (id limit rev : Nat) (next : Option MissionId)
    (h : select id limit facts = some ⟨rev, .known next⟩) :
    .confirmed id rev next ∈ facts ∧ rev ≤ limit := by
  induction facts with
  | nil => contradiction
  | cons head tail ih =>
    cases head with
    | child => exact ⟨List.mem_cons_of_mem _ (ih h).1, (ih h).2⟩
    | confirmed s r dest =>
      simp only [select] at h
      cases prior : select id limit tail <;> grind [record]

/-- A late older edge cannot undo a newer decision, including an explicit
    reopen. This holds even when the changed source is deep in the chain. -/
theorem late_record_invisible (facts : List Fact) (cut : MissionId → Nat)
    (source start budget r : Nat) (next : Option MissionId) (winner : Entry)
    (saved : select source (cut source) facts = some winner) (late : r < winner.revision) :
    resolve (.confirmed source r next :: facts) cut start budget =
      resolve facts cut start budget := by
  have same (id : MissionId) :
      select id (cut id) (.confirmed source r next :: facts) = select id (cut id) facts := by
    by_cases h : source = id
    · subst id
      simp [select, saved, record, Nat.not_lt_of_ge (Nat.le_of_lt late), Nat.ne_of_gt late]
    · simp [select, h]
  unfold resolve
  simp only [same]

/-- Every hop must be justified by an explicit commitment. The final row
    must explicitly have no successor. No ID may recur on a successful path. -/
inductive ConfirmedPath (facts : List Fact) (cut : MissionId → Nat) :
    List MissionId → MissionId → MissionId → Prop where
  | stop {seen id r} (fresh : id ∉ seen)
      (source : .confirmed id r none ∈ facts) (inView : r ≤ cut id) :
      ConfirmedPath facts cut seen id id
  | step {seen id r next last} (fresh : id ∉ seen)
      (source : .confirmed id r (some next) ∈ facts) (inView : r ≤ cut id)
      (rest : ConfirmedPath facts cut (id :: seen) next last) :
      ConfirmedPath facts cut seen id last

theorem current_has_confirmed_path (facts : List Fact) (cut : MissionId → Nat)
    (seen : List MissionId) (start last budget : Nat)
    (result : walk (fun id => select id (cut id) facts) seen start budget = .current last) :
    ConfirmedPath facts cut seen start last := by
  induction budget generalizing start seen with
  | zero => rw [walk] at result; split at result <;> contradiction
  | succ n ih =>
    rw [walk] at result
    split at result
    · contradiction
    rename_i fresh
    split at result
    · contradiction
    · contradiction
    next r chosen =>
      obtain ⟨mem, bound⟩ := backed_by_record _ _ _ _ _ chosen
      cases result
      exact .stop fresh mem bound
    next r next chosen =>
      obtain ⟨mem, bound⟩ := backed_by_record _ _ _ _ _ chosen
      exact .step fresh mem bound (ih _ _ result)

/-- A closed set of links, including any cycle, cannot resolve to a current
    mission even when it exceeds the caller's inspection budget. -/
theorem closed_chain_never_current (lookup : MissionId → Option Entry)
    (inside : MissionId → Prop)
    (closed : ∀ id, inside id → ∃ r next, lookup id = some ⟨r, .known (some next)⟩ ∧ inside next)
    (seen : List MissionId) (start last budget : Nat) (member : inside start) :
    walk lookup seen start budget ≠ .current last := by
  induction budget generalizing start seen with
  | zero => rw [walk]; split <;> simp
  | succ n ih =>
    obtain ⟨r, next, h, hnext⟩ := closed start member
    rw [walk]
    split
    · simp
    · simp only [h]
      exact ih _ _ hnext

private theorem record_swap (r s : Nat) (x y : Option MissionId) (old : Option Entry) :
    record r x (record s y old) = record s y (record r x old) := by
  cases old <;> grind [record]

theorem select_permutation (source limit : Nat) {a b : List Fact} (p : a.Perm b) :
    select source limit a = select source limit b := by
  induction p with
  | nil => rfl
  | cons h _ ih => cases h <;> simp only [select, ih]
  | swap x y rest =>
    cases x <;> cases y <;> simp only [select]
    split <;> split <;> simp_all [record_swap]
  | trans _ _ left right => exact left.trans right

/-- Reordered snapshots and delayed patches give the same visible result.
    In particular, contradictory observations cannot be ordered into a winner. -/
theorem replay_permutation {a b : List Fact} (p : a.Perm b)
    (cut : MissionId → Nat) (start budget : Nat) :
    resolve a cut start budget = resolve b cut start budget := by
  unfold resolve
  simp only [select_permutation _ _ p]

/-- Every in-view fact is strictly older than the chosen edge, or agrees
    at that exact revision. Applies equally to a chosen clear. -/
theorem newest_undisputed (facts : List Fact) (source limit rev r : Nat)
    (chosen other : Option MissionId)
    (h : select source limit facts = some ⟨rev, .known chosen⟩)
    (mem : .confirmed source r other ∈ facts) (visible : r ≤ limit) :
    r < rev ∨ (r = rev ∧ other = chosen) := by
  obtain ⟨left, right, rfl⟩ := List.append_of_mem mem
  rw [select_permutation _ _ List.perm_middle] at h
  simp only [select, visible, and_self, ↓reduceIte] at h
  cases prior : select source limit (left ++ right) <;> grind [record]

/-- A real, uncontested latest record wins regardless of delivery order. -/
theorem newest_selected (facts : List Fact) (source limit rev : Nat) (chosen : Option MissionId)
    (existsRecord : .confirmed source rev chosen ∈ facts) (visible : rev ≤ limit)
    (newest : ∀ r other, .confirmed source r other ∈ facts → r ≤ limit →
      r < rev ∨ (r = rev ∧ other = chosen)) :
    select source limit facts = some ⟨rev, .known chosen⟩ := by
  obtain ⟨left, right, rfl⟩ := List.append_of_mem existsRecord
  rw [select_permutation _ _ List.perm_middle]
  have wins (rest : List Fact) (subset : rest ⊆ left ++ right) :
      select source limit (.confirmed source rev chosen :: rest) = some ⟨rev, .known chosen⟩ := by
    induction rest with
    | nil => simp [select, record, visible]
    | cons h t ih =>
      rw [select_permutation _ _ (List.Perm.swap h (.confirmed source rev chosen) t)]
      have tail := ih (fun _ m => subset (List.mem_cons_of_mem _ m))
      cases h with
      | child => exact tail
      | confirmed s r next =>
        rw [select, tail]
        split
        next valid =>
          obtain ⟨rfl, bound⟩ := valid
          have mem := subset List.mem_cons_self
          have order := newest r next (by simp at mem ⊢; grind) bound
          grind [record]
        · rfl
  exact wins _ (fun _ h => h)

/-- The latest visible commitment agrees across all records at that revision.
    Defined on the snapshot alone, without assuming the selector succeeds. -/
def Latest (facts : List Fact) (cut : MissionId → Nat) (id : MissionId)
    (next : Option MissionId) : Prop :=
  ∃ rev, .confirmed id rev next ∈ facts ∧ rev ≤ cut id ∧
    ∀ r other, .confirmed id r other ∈ facts → r ≤ cut id →
      r < rev ∨ (r = rev ∧ other = next)

/-- Count every row needed, including the terminal clear. -/
inductive CompleteChain (facts : List Fact) (cut : MissionId → Nat) :
    List MissionId → MissionId → MissionId → Nat → Prop where
  | stop {seen id} (fresh : id ∉ seen) (clear : Latest facts cut id none) :
      CompleteChain facts cut seen id id 1
  | step {seen id next last rows} (fresh : id ∉ seen) (edge : Latest facts cut id (some next))
      (rest : CompleteChain facts cut (id :: seen) next last rows) :
      CompleteChain facts cut seen id last (rows + 1)

private theorem walk_complete {facts : List Fact} {cut : MissionId → Nat}
    {seen : List MissionId} {start last rows budget : Nat}
    (chain : CompleteChain facts cut seen start last rows) (enough : rows ≤ budget) :
    walk (fun id => select id (cut id) facts) seen start budget = .current last := by
  induction chain generalizing budget with
  | stop fresh clear =>
    obtain ⟨rev, mem, bound, wins⟩ := clear
    cases budget with
    | zero => omega
    | succ => simp [walk, fresh, newest_selected _ _ _ _ _ mem bound wins]
  | step fresh edge _ ih =>
    obtain ⟨rev, mem, bound, wins⟩ := edge
    cases budget with
    | zero => omega
    | succ n =>
      simp only [walk, ite_eq_right fresh, newest_selected _ _ _ _ _ mem bound wins]
      exact ih (budget := n) (by omega)

/-- No hidden hop limit may truncate a fully evidenced chain. -/
theorem resolve_complete {facts : List Fact} {cut : MissionId → Nat}
    {start last rows budget : Nat}
    (chain : CompleteChain facts cut [] start last rows) (enough : rows ≤ budget) :
    resolve facts cut start budget = .current last :=
  walk_complete chain enough

/- Concrete histories exercise the executable resolver. Agent labels are
   deliberately absent: the UI joins them only after selecting an identity. -/
private def workers : List Fact :=
  .confirmed 1 4 none :: ([2,3,4,5,6,7,8,9] : List Nat).map (.child 1)

private def transfer : List Fact :=
  [.confirmed 1 5 (some 2), .confirmed 2 1 (some 10), .confirmed 10 1 none] ++ workers

theorem workers_are_not_transfers :
    resolve workers (fun _ => 5) 1 3 = .current 1 := by decide

theorem two_hop_transfer :
    resolve transfer (fun _ => 5) 1 3 = .current 10 := by decide

private def fourRows : List Fact :=
  [.confirmed 1 1 (some 2), .confirmed 2 1 (some 3), .confirmed 3 1 (some 4), .confirmed 4 1 none]

theorem four_rows_reachable : CompleteChain fourRows (fun _ => 1) [] 1 4 4 := by
  refine .step (next := 2) (by decide) ?_ (.step (next := 3) (by decide) ?_
    (.step (next := 4) (by decide) ?_ (.stop (by decide) ?_)))
  all_goals
    refine ⟨1, by decide, by decide, ?_⟩
    intro r other mem _
    simp [fourRows] at mem
    grind

/-- A three-row cap would still pass every shorter successful example. -/
theorem rejects_three_row_cap :
    resolve fourRows (fun _ => 1) 1 4 = .current 4 ∧
    resolve fourRows (fun _ => 1) 1 (min 4 3) = .incomplete 4 := by decide

theorem as_of_source_revision :
    resolve transfer (fun id => if id = 1 then 4 else 5) 1 3 = .current 1 := by decide

theorem clear_beats_delayed_link :
    resolve (.confirmed 1 5 (some 2) :: .confirmed 1 6 none :: transfer)
      (fun _ => 6) 1 3 = .current 1 := by decide

theorem equal_revision_disagreement :
    resolve (.confirmed 1 5 none :: transfer) (fun _ => 5) 1 3 = .conflict 1 := by decide

theorem conflicting_successors :
    resolve (.confirmed 1 5 (some 9) :: transfer) (fun _ => 5) 1 3 = .conflict 1 := by decide

theorem repaired_conflict :
    resolve (.confirmed 1 5 (some 9) :: .confirmed 1 6 none :: transfer)
      (fun _ => 6) 1 3 = .current 1 := by decide

theorem cycle_at_budget_boundary :
    resolve (.confirmed 10 2 (some 1) :: transfer) (fun _ => 5) 1 3 = .conflict 1 := by decide

theorem missing_successor :
    resolve [.confirmed 1 3 (some 7), .child 1 7] (fun _ => 3) 1 2 = .incomplete 7 := by decide

theorem truncated_chain :
    resolve transfer (fun _ => 5) 1 2 = .incomplete 10 := by decide

end Orb.Lineage
