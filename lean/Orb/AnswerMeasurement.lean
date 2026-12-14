/- One selected foreground open. See docs/specs/answer-recovery.md.
   This observer has no authority over delivery, cursors or retries. -/
namespace Orb.AnswerMeasurement

/-- Session-local, injective epochs. Zero denotes missing evidence. -/
structure Key where
  scope : UInt64
  navigation : UInt64
  deriving DecidableEq

structure View where
  active : Bool
  inView : Bool
  deriving DecidableEq

/-- The host compares exact objects, never sequence numbers or rendered strings. -/
structure Frame where
  view : View
  attested : Bool
  fullBody : Bool
  checked : UInt64
  rendered : UInt64
  deriving DecidableEq

inductive Outcome where
  | confirmedBody | noOutput | retry | refusedStale | timeout
  | abandoned | terminalFailure | cancelled | unobserved
  deriving DecidableEq

structure Sample where
  outcome : Outcome
  resultMs : Option UInt64 := none
  bodyMs : Option UInt64 := none
  deriving DecidableEq

inductive Signal where
  | body (frame : Frame)
  | retry (view : View)
  | refused (view : View)
  | noOutput (view : View)
  | failure (view : View)
  | cancelled (view : View)
  | depart
  | lost
  | deadline (view : View) (covered : Bool)
  deriving DecidableEq

structure Event where
  key : Key
  elapsedUs : UInt64
  signal : Signal
  deriving DecidableEq

inductive Pending where
  | waiting | retry | refused
  deriving DecidableEq

structure Open where
  key : Key
  deadlineMs : UInt64
  firstMs : Option UInt64 := none
  pending : Pending := .waiting
  deriving DecidableEq

structure Decision where
  next : Option Open
  finish : Option Sample
  deriving DecidableEq

/-- The prevalidated plan supplies a deadline on one of the time histogram
    edges. This upper bound also keeps elapsed-time arithmetic in range. -/
def begin (scope navigation deadlineMs : UInt64) : Option Open :=
  if scope = 0 ∨ navigation = 0 ∨ deadlineMs = 0 ∨ deadlineMs > 60000 then none
  else some { key := ⟨scope, navigation⟩, deadlineMs }

def View.visible (v : View) : Bool := v.active && v.inView

def Frame.exact (f : Frame) : Bool :=
  f.view.visible && f.attested && f.fullBody && f.checked != 0 && f.checked == f.rendered

def close (sample : Sample) : Decision := ⟨none, some sample⟩

def keep (s : Open) : Decision := ⟨some s, none⟩

/-- Elapsed time is rounded only after checking the half-open observation window. -/
def elapsedMs (us : UInt64) : UInt64 := (us + 999) / 1000

def observe (s : Open) (us : UInt64) (v : View) : Option UInt64 :=
  s.firstMs.orElse fun _ => if v.visible then some (elapsedMs us) else none

def expire (s : Open) (v : View) (covered : Bool) : Decision :=
  if !covered || !v.visible then close { outcome := .unobserved }
  else match s.pending with
    | .waiting => close { outcome := .timeout }
    | .retry => close ⟨.retry, s.firstMs, none⟩
    | .refused => close ⟨.refusedStale, s.firstMs, none⟩

/-- The timer owns the deadline, including an exact tie. Host observations
    arrive in monotonic order. A lost observer cannot certify a timeout. -/
def step (current : Option Open) (e : Event) : Decision :=
  match current with
  | none => ⟨none, none⟩
  | some s =>
    if s.key ≠ e.key then keep s
    else match e.signal with
      | .lost => close { outcome := .unobserved }
      | .deadline v covered =>
        if e.elapsedUs < s.deadlineMs * 1000 then keep s else expire s v covered
      | signal =>
        if e.elapsedUs ≥ s.deadlineMs * 1000 then keep s
        else match signal with
          | .body f =>
            if f.exact then close ⟨.confirmedBody, observe s e.elapsedUs f.view, some (elapsedMs e.elapsedUs)⟩
            else keep s
          | .retry v =>
            if v.visible then keep { s with firstMs := observe s e.elapsedUs v, pending := .retry }
            else keep s
          | .refused v => keep { s with firstMs := observe s e.elapsedUs v, pending := .refused }
          | .noOutput v => close ⟨.noOutput, observe s e.elapsedUs v, none⟩
          | .failure v => close ⟨.terminalFailure, observe s e.elapsedUs v, none⟩
          | .cancelled v => close ⟨.cancelled, observe s e.elapsedUs v, none⟩
          | .depart => close { outcome := .abandoned }
          | _ => keep s

end Orb.AnswerMeasurement
