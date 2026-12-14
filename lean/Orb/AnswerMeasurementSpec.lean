import Orb.AnswerMeasurement

namespace Orb.AnswerMeasurement

theorem foreign_ignored (s : Open) (e : Event) (h : e.key ≠ s.key) :
    step (some s) e = ⟨some s, none⟩ := by
  simp [step, Ne.symm h, keep]

theorem closed_stable (e : Event) : step none e = ⟨none, none⟩ := rfl

theorem finish_closes (s : Option Open) (e : Event) (r : Sample)
    (h : (step s e).finish = some r) : (step s e).next = none := by
  cases s with
  | none => simp [step] at h
  | some s =>
    rcases e with ⟨k, t, sig⟩
    cases sig <;> simp only [step, expire, keep, close] at *
    all_goals (repeat' split) <;> simp_all

theorem no_duplicate (s : Option Open) (e f : Event) (r : Sample)
    (h : (step s e).finish = some r) :
    step (step s e).next f = ⟨none, none⟩ := by
  rw [finish_closes s e r h, closed_stable]

theorem confirmed_iff (s : Open) (e : Event) :
    ((step (some s) e).finish.map Sample.outcome = some .confirmedBody) ↔
      e.key = s.key ∧ e.elapsedUs < s.deadlineMs * 1000 ∧
      ∃ f, e.signal = .body f ∧ f.view.active = true ∧ f.view.inView = true ∧
        f.attested = true ∧ f.fullBody = true ∧ f.checked ≠ 0 ∧ f.checked = f.rendered := by
  rcases e with ⟨k, t, sig⟩
  cases sig <;> simp [step, expire, keep, close, Frame.exact, View.visible]
  all_goals (repeat' split) <;> simp_all [and_assoc] <;> grind

theorem timeout_iff (s : Open) (e : Event) :
    ((step (some s) e).finish.map Sample.outcome = some .timeout) ↔
      e.key = s.key ∧ s.deadlineMs * 1000 ≤ e.elapsedUs ∧
      s.pending = .waiting ∧ ∃ v, e.signal = .deadline v true ∧ v.active = true ∧ v.inView = true := by
  rcases e with ⟨k, t, sig⟩
  cases sig <;> simp [step, expire, keep, close, View.visible]
  all_goals (repeat' split) <;> simp_all <;> grind

/-- A timer for a live operation always closes it. Missing measurements
    retain the provisional unobserved count rather than fabricating a result. -/
theorem deadline_settles (s : Open) (t : UInt64) (v : View) (covered : Bool)
    (due : s.deadlineMs * 1000 ≤ t) :
    ∃ r, step (some s) ⟨s.key, t, .deadline v covered⟩ = ⟨none, some r⟩ ∧
      (r.outcome = .unobserved ↔ covered = false ∨ v.active = false ∨ v.inView = false) := by
  simp [step, UInt64.not_lt.mpr due, expire, close, View.visible]
  all_goals (repeat' split) <;> simp_all

/-- Retry time is the first usable result, even if a body arrives later. -/
theorem retry_then_body (s : Open) (t u : UInt64) (f : Frame)
    (fresh : s.firstMs = none) (ordered : t ≤ u)
    (timely : u < s.deadlineMs * 1000) (exact : f.exact = true) :
    let retry := step (some s) ⟨s.key, t, .retry ⟨true, true⟩⟩
    retry.finish = none ∧ step retry.next ⟨s.key, u, .body f⟩ =
      ⟨none, some ⟨.confirmedBody, some (elapsedMs t), some (elapsedMs u)⟩⟩ := by
  have early := UInt64.lt_of_le_of_lt ordered timely
  simp [step, UInt64.not_le.mpr early, UInt64.not_le.mpr timely, exact, keep, close, observe, fresh, View.visible]

/-- Continuing an open may fill its first usable time, never replace it. -/
theorem first_preserved (s next : Open) (e : Event) (ms : UInt64)
    (seen : s.firstMs = some ms) (h : (step (some s) e).next = some next) :
    next.firstMs = some ms ∧ next.key = s.key ∧ next.deadlineMs = s.deadlineMs := by
  rcases e with ⟨k, t, sig⟩
  cases sig <;> simp only [step, expire, keep, close] at h
  all_goals (repeat' split at h) <;> simp_all [observe] <;> grind

end Orb.AnswerMeasurement

namespace Orb.AnswerMeasurement.Examples

private def key : Key := ⟨9007199254740993, 18446744073709551615⟩
private def active : View := ⟨true, true⟩
private def frame : Frame := ⟨active, true, true, 9007199254740993, 9007199254740993⟩
private def fresh := begin key.scope key.navigation 10
private def event (t : UInt64) (sig : Signal) : Event := ⟨key, t, sig⟩
private def due := event 10000 (.deadline active true)
private def settled (outcome : Outcome) (resultMs bodyMs : Option UInt64 := none) : Decision :=
  ⟨none, some ⟨outcome, resultMs, bodyMs⟩⟩

example : begin 0 1 10 = none ∧ begin 1 0 10 = none ∧
    begin 1 1 0 = none ∧ begin 1 1 60001 = none := by decide
example : step fresh (event 0 (.body frame)) = settled .confirmedBody (some 0) (some 0) := by decide
example : step fresh (event 9999 (.body frame)) = settled .confirmedBody (some 10) (some 10) := by decide
example : step fresh (event 10000 (.body frame)) = ⟨fresh, none⟩ := by decide
example : step fresh (event 9999 (.deadline active true)) = ⟨fresh, none⟩ := by decide
example : step fresh due = settled .timeout := by decide
example : step fresh (event 10001 (.deadline active false)) = settled .unobserved := by decide
example : step fresh (event 10000 (.deadline ⟨false, true⟩ true)) = settled .unobserved := by decide
example : step fresh (event 10000 (.deadline ⟨true, false⟩ true)) = settled .unobserved := by decide
example : step fresh (event 5 .lost) = settled .unobserved := by decide
example : step fresh (event 4 .depart) = settled .abandoned := by decide
example : step fresh (event 9001 (.failure active)) = settled .terminalFailure (some 10) := by decide
example : step fresh (event 1001 (.cancelled active)) = settled .cancelled (some 2) := by decide
example : step fresh (event 1000 (.noOutput active)) = settled .noOutput (some 1) := by decide
example : step fresh (event 1 (.failure ⟨false, true⟩)) = settled .terminalFailure := by decide
example : step fresh ⟨⟨9007199254740992, key.navigation⟩, 1, .body frame⟩ = ⟨fresh, none⟩ := by decide
example : step fresh ⟨⟨key.scope, 1⟩, 1, .lost⟩ = ⟨fresh, none⟩ := by decide
example : step fresh (event 3 (.body { frame with rendered := 9007199254740992 })) = ⟨fresh, none⟩ := by decide
example : step fresh (event 3 (.body { frame with rendered := 0, checked := 0 })) = ⟨fresh, none⟩ := by decide
example : step fresh (event 3 (.body { frame with view := ⟨false, true⟩ })) = ⟨fresh, none⟩ := by decide
example : step fresh (event 3 (.body { frame with view := ⟨true, false⟩ })) = ⟨fresh, none⟩ := by decide
example : step fresh (event 3 (.body { frame with fullBody := false })) = ⟨fresh, none⟩ := by decide
example : step fresh (event 3 (.body { frame with attested := false })) = ⟨fresh, none⟩ := by decide

private def refused := (step fresh (event 300 (.refused ⟨false, false⟩))).next
private def retry := (step refused (event 1200 (.retry active))).next
private def repeated := (step retry (event 7000 (.retry active))).next
private def recovered := step repeated (event 8010 (.body frame))
example : step refused due = settled .refusedStale := by decide
example : step repeated due = settled .retry (some 2) := by decide
example : recovered = settled .confirmedBody (some 2) (some 9) := by decide
example : step recovered.next due = ⟨none, none⟩ := by decide
example : step retry (event 8000 .depart) = settled .abandoned := by decide
example : step retry (event 10001 (.deadline active false)) = settled .unobserved := by decide

/-- Mutant: a recycled same-text row inherits the checked token. -/
private def byText (f : Frame) : Decision :=
  step fresh (event 3 (.body { f with rendered := f.checked }))

theorem kill_recycled_row :
    let copy := { frame with rendered := 9007199254740992 }
    (byText copy).finish = some ⟨.confirmedBody, some 1, some 1⟩ ∧
    step fresh (event 3 (.body copy)) = ⟨fresh, none⟩ ∧
    step fresh (event 3 (.body frame)) = settled .confirmedBody (some 1) (some 1) := by decide

end Orb.AnswerMeasurement.Examples
