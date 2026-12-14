/- One journal entry per logical send. See docs/specs/send-reconciliation.md. -/
namespace Orb.Send

/-- Exact, opaque identifiers. The scope includes the account and mission. -/
structure Key where
  scope : String
  messageId : String
  deriving DecidableEq

structure Intent where
  key : Key
  revision : UInt64

/-- The expected value of a conditional delete in the client draft store. -/
structure DraftRef where
  scope : String
  revision : UInt64
  deriving DecidableEq

def Intent.draft (i : Intent) : DraftRef := ⟨i.key.scope, i.revision⟩

inductive Phase where
  | pending
  | uncertain
  | rejected
  | accepted
  deriving DecidableEq

/-- Receipts and canonical echoes carry the same positive evidence.
    An ambiguous 409 is uncertain. An unkeyed transcript row proves nothing. -/
inductive Evidence where
  | confirmed (key : Key)
  | refused (key : Key)
  | uncertain (key : Key)
  | unkeyed
  deriving DecidableEq

structure Decision where
  phase : Phase
  clear : Option DraftRef := none
  deriving DecidableEq

def reconcile (i : Intent) (phase : Phase) (ev : Evidence) : Decision :=
  if phase = .accepted ∨ i.key.scope = "" ∨ i.key.messageId = "" then
    { phase }
  else
    match ev with
    | .confirmed k => if k = i.key then ⟨.accepted, some i.draft⟩ else { phase }
    | .refused k => if k = i.key then { phase := .rejected } else { phase }
    | .uncertain k =>
      if k = i.key ∧ phase = .pending then { phase := .uncertain } else { phase }
    | .unkeyed => { phase }

/-- Compare with the draft at commit, even if it changed after the decision. -/
def afterClear (decision : Decision) (current : Option DraftRef) : Option DraftRef :=
  if decision.clear = current then none else current

end Orb.Send
