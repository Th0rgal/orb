import Orb.Kernel

namespace Orb.Kernel
namespace SnapshotProof

/-- Specification of a host observation, independent of JSON integer widths. -/
def observation (old incoming : Option Int) : UInt8 :=
  match old, incoming with
  | some a, some b => if b < a then 1 else if a < b then 2 else 0
  | _, _ => 0

theorem bounded (a b : Option Int) : observation a b ≤ 2 := by
  cases a <;> cases b <;> simp [observation]
  split <;> first | decide | split <;> decide

/-- No revision or timestamp, even if newer, can resurrect an older run. -/
theorem olderRunRejected (a b : Int) (h : b < a) (r t : UInt8) :
    snapshotAdmitted (observation (some a) (some b)) r t = 0 := by
  simp [observation, h, snapshotAdmitted]

/-- A new run can reset both its revision and clock. -/
theorem newerRunAccepted (a b : Int) (h : a < b) (r r' t t' : Option Int) :
    snapshotAdmitted (observation (some a) (some b)) (observation r r') (observation t t') = 1 := by
  simp [observation, h, Int.not_lt.mpr (Int.le_of_lt h), snapshotAdmitted]
  exact ⟨bounded r r', bounded t t'⟩

theorem olderRevisionRejected (a b : Int) (h : b < a) (t : UInt8) :
    snapshotAdmitted 0 (observation (some a) (some b)) t = 0 := by
  simp [observation, h, snapshotAdmitted]

theorem timeBreaksTie (a b : Int) :
    snapshotAdmitted 0 0 (observation (some a) (some b)) = 1 ↔ a ≤ b := by
  by_cases h : b < a
  · simp [observation, h, snapshotAdmitted, Int.not_le.mpr h]
  · by_cases k : a < b <;> simp [observation, h, k, snapshotAdmitted, Int.not_lt.mp h]

/-- A missing comparison passes control to the next field, so this is a
    pairwise admission predicate and not a transitive ordering on partial rows. -/
theorem admits_iff (g r t : UInt8) :
    snapshotAdmitted g r t = 1 ↔ g ≤ 2 ∧ r ≤ 2 ∧ t ≤ 2 ∧
      (g = 2 ∨ (g = 0 ∧ r = 2) ∨ (g = 0 ∧ r = 0 ∧ t ≠ 1)) := by
  simp [snapshotAdmitted]
  grind

end SnapshotProof
end Orb.Kernel
