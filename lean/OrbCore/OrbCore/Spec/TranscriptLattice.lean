import Std

namespace OrbCore.TranscriptLattice

inductive Presentation where
  | user | automatic_reminder | child_settled | background_wake
  deriving DecidableEq, Repr

inductive Key where
  | raw (seq : Nat)
  | spine (seq : Nat)
  | row (identity : String)
  | finalized (identity : String)
  | historyStart (seq : Nat)

abbrev Content := Key → Nat

def join (left right : Content) : Content := fun key => max (left key) (right key)

def Extends (before after : Content) : Prop := ∀ key, before key ≤ after key

theorem idem (state : Content) : join state state = state := by
  funext key; exact Nat.max_self _

theorem comm (left right : Content) : join left right = join right left := by
  funext key; exact Nat.max_comm _ _

theorem assoc (left middle right : Content) :
    join (join left middle) right = join left (join middle right) := by
  funext key; exact Nat.max_assoc _ _ _

theorem grows (left right : Content) : Extends left (join left right) :=
  fun _ => Nat.le_max_left _ _

theorem raw_coverage (left right : Content) (seq : Nat) (covered : left (.raw seq) > 0) :
    join left right (.raw seq) > 0 :=
  Nat.lt_of_lt_of_le covered (grows left right (.raw seq))

theorem stays_final (left right : Content) (identity : String) (finished : left (.finalized identity) > 0) :
    join left right (.finalized identity) > 0 :=
  Nat.lt_of_lt_of_le finished (grows left right (.finalized identity))

theorem monotone {left right newerLeft newerRight : Content}
    (first : Extends left newerLeft) (second : Extends right newerRight) :
    Extends (join left right) (join newerLeft newerRight) := by
  intro key
  have := first key
  have := second key
  unfold join
  omega

def turns (state : Content) (nonQueuedIds : List String) : Nat :=
  nonQueuedIds.countP fun identity => state (.finalized identity) > 0

theorem turns_never_shrink (left right : Content) (ids : List String) :
    turns left ids ≤ turns (join left right) ids := by
  unfold turns
  induction ids with
  | nil => simp
  | cons identity rest ih =>
    have := grows left right (.finalized identity)
    simp only [List.countP_cons, decide_eq_true_eq]
    split <;> split <;> omega

def visibleClass (registry : String → Presentation) (state : Content) (identity : String) :=
  if state (.row identity) > 0 then some (registry identity) else none

theorem classification_immutable (registry : String → Presentation) (left right : Content)
    (identity : String) (visible : left (.row identity) > 0) :
    visibleClass registry (join left right) identity = visibleClass registry left identity := by
  simp [visibleClass, visible, Nat.lt_of_lt_of_le visible (grows left right (.row identity))]

structure Context where
  epoch : Nat
  revision : Nat
  used : Nat
  capacity : Nat
  deriving DecidableEq, Repr

def update (current incoming : Context) : Context :=
  if current.epoch < incoming.epoch ||
      (current.epoch == incoming.epoch && current.revision < incoming.revision) then incoming else current

theorem updates_iff (current incoming : Context) :
    update current incoming ≠ current ↔ current.epoch < incoming.epoch ∨
      (current.epoch = incoming.epoch ∧ current.revision < incoming.revision) := by
  simp [update]
  grind

end OrbCore.TranscriptLattice
