/- Mission versions. See docs/specs/confirmed-lineage.md for the Core trust boundary. -/
namespace Orb.Lineage

/-- Interned injectively in one authorized view. No numeric ordering on identities. -/
abbrev MissionId := Nat

/-- A confirmed record is a committed Core fact for the source mission.
    None explicitly clears a previous transfer. An omitted field supplies no record. -/
inductive Fact where
  | child (parent child : MissionId)
  | confirmed (source : MissionId) (revision : Nat) (next : Option MissionId)
  deriving DecidableEq, Repr

inductive Edge where
  | known (next : Option MissionId)
  | conflict
  deriving DecidableEq, Repr

structure Entry where
  revision : Nat
  edge : Edge
  deriving DecidableEq, Repr

/-- Only disagreement at the newest revision is unresolved. A later authoritative
    update can repair it. A duplicate delivery at the same revision is harmless. -/
def record (revision : Nat) (next : Option MissionId) (old : Option Entry) : Option Entry :=
  match old with
  | none => some ⟨revision, .known next⟩
  | some e =>
    if e.revision < revision then some ⟨revision, .known next⟩
    else if e.revision = revision ∧ e.edge ≠ .known next then some ⟨revision, .conflict⟩
    else some e

/-- The ceiling is source-specific. State revisions across missions are incomparable. -/
def select (source : MissionId) (ceiling : Nat) : List Fact → Option Entry
  | [] => none
  | .child _ _ :: rest => select source ceiling rest
  | .confirmed s r next :: rest =>
    let prior := select source ceiling rest
    if s = source ∧ r ≤ ceiling then record r next prior else prior

inductive Resolution where
  | current (id : MissionId)
  | incomplete (id : MissionId)
  | conflict (id : MissionId)
  deriving DecidableEq, Repr

/-- Budget counts rows we may inspect. A repeated ID always signals a cycle.
    Missing evidence never silently promotes an intermediate mission. -/
def walk (lookup : MissionId → Option Entry) (seen : List MissionId) (id : MissionId) :
    Nat → Resolution
  | 0 => if id ∈ seen then .conflict id else .incomplete id
  | fuel + 1 =>
    if id ∈ seen then .conflict id
    else match lookup id with
      | none => .incomplete id
      | some ⟨_, .conflict⟩ => .conflict id
      | some ⟨_, .known none⟩ => .current id
      | some ⟨_, .known (some next)⟩ => walk lookup (id :: seen) next fuel

def resolve (facts : List Fact) (ceiling : MissionId → Nat) (start : MissionId)
    (budget : Nat) : Resolution :=
  walk (fun id => select id (ceiling id) facts) [] start budget

end Orb.Lineage
