import Orb.AnswerMeasurementSpec
import Orb.Kernel

/- The scalar boundary is independent of host clocks and instrumentation.
   Times use zero for absence so the zero-ms observation remains observable. -/
namespace Orb.AnswerMeasurement.Wire

def slot : Option UInt64 → UInt64
  | none => 0
  | some t => t + 1

def phase : Pending → UInt8
  | .waiting => 0
  | .retry => 1
  | .refused => 2

def tag : Outcome → UInt64
  | .confirmedBody => 4
  | .noOutput => 5
  | .retry => 6
  | .refusedStale => 7
  | .timeout => 8
  | .abandoned => 9
  | .terminalFailure => 10
  | .cancelled => 11
  | .unobserved => 12

def result : Decision → UInt64
  | ⟨some s, none⟩ => (phase s.pending).toUInt64 + 1 + slot s.firstMs * 256
  | ⟨none, some s⟩ => tag s.outcome + slot s.resultMs * 256 + slot s.bodyMs * 16777216
  | _ => 255

structure Input where
  kind : UInt8
  flags : UInt8
  checked : UInt64 := 0
  rendered : UInt64 := 0

def view (v : View) : UInt8 := (if v.active then 1 else 0) + (if v.inView then 2 else 0)

def input : Signal → Input
  | .body f => ⟨0, view f.view + (if f.attested then 4 else 0) + (if f.fullBody then 8 else 0),
      f.checked, f.rendered⟩
  | .retry v => ⟨1, view v, 0, 0⟩
  | .refused v => ⟨2, view v, 0, 0⟩
  | .noOutput v => ⟨3, view v, 0, 0⟩
  | .failure v => ⟨4, view v, 0, 0⟩
  | .cancelled v => ⟨5, view v, 0, 0⟩
  | .depart => ⟨6, 0, 0, 0⟩
  | .lost => ⟨7, 0, 0, 0⟩
  | .deadline v covered => ⟨8, view v + (if covered then 16 else 0), 0, 0⟩

/-- Admissible retained state. Refusal may have been offscreen. -/
structure Valid (s : Open) : Prop where
  scope : s.key.scope ≠ 0
  navigation : s.key.navigation ≠ 0
  nonzero : s.deadlineMs ≠ 0
  bounded : s.deadlineMs ≤ 60000
  first : ∀ t, s.firstMs = some t → t ≤ s.deadlineMs
  waiting : s.pending = .waiting → s.firstMs = none
  retry : s.pending = .retry → s.firstMs ≠ none

/-- Every successful initialization satisfies the scalar refinement invariant. -/
theorem valid_begin (scope navigation deadline : UInt64) (s : Open)
    (started : begin scope navigation deadline = some s) : Valid s := by
  unfold begin at started
  split at started
  · contradiction
  · rename_i ok
    simp only [not_or, UInt64.not_lt] at ok
    cases started
    exact ⟨ok.1, ok.2.1, ok.2.2.1, ok.2.2.2, by simp, by simp, by simp⟩

private theorem elapsed_bound (s : Open) (us : UInt64)
    (early : us < s.deadlineMs * 1000) : elapsedMs us ≤ s.deadlineMs := by
  unfold elapsedMs
  rw [UInt64.lt_iff_toNat_lt, UInt64.toNat_mul] at early
  rw [UInt64.le_iff_toNat_le, UInt64.toNat_div, UInt64.toNat_add]
  change us.toNat < s.deadlineMs.toNat * 1000 % 2^64 at early
  change ((us.toNat + 999) % 2^64) / 1000 ≤ s.deadlineMs.toNat
  have hu := Nat.lt_of_lt_of_le early (Nat.mod_le _ _)
  have ht := Nat.mod_le (us.toNat + 999) (2^64)
  omega

private theorem observe_bound (s : Open) (h : Valid s) (us : UInt64) (v : View)
    (early : us < s.deadlineMs * 1000) :
    ∀ t, observe s us v = some t → t ≤ s.deadlineMs := by
  cases hs : s.firstMs with
  | some t =>
    simpa [observe, hs] using h.first t hs
  | none =>
    cases hv : v.visible <;> simp [observe, hs, hv]
    exact elapsed_bound s us early


/-- All retained successors, including foreign events and late signals, remain admissible. -/
theorem valid_step (s next : Open) (e : Event) (h : Valid s)
    (retained : (step (some s) e).next = some next) : Valid next := by
  rcases e with ⟨k, us, sig⟩
  cases sig <;> simp only [step, expire, keep, close] at retained
  all_goals (repeat' split at retained) <;> cases retained
  all_goals try exact h
  case retry =>
    rename_i v _ early visible
    refine ⟨h.scope, h.navigation, h.nonzero, h.bounded,
      observe_bound s h us v (UInt64.not_le.mp early), by simp, ?_⟩
    cases hs : s.firstMs <;> simp [observe, hs, visible]
  case refused =>
    rename_i v _ early
    exact ⟨h.scope, h.navigation, h.nonzero, h.bounded,
      observe_bound s h us v (UInt64.not_le.mp early), by simp, by simp⟩

/-- A retry one microsecond before the deadline rounds up to the last legal slot. -/
theorem reachable_retry :
    (step (begin 1 2 10) ⟨⟨1, 2⟩, 9999, .retry ⟨true, true⟩⟩).next =
      some ⟨⟨1, 2⟩, 10, some 10, .retry⟩ := by decide

private theorem slot_absent (s : Open) (h : Valid s) : slot s.firstMs = 0 ↔ s.firstMs = none := by
  cases ht : s.firstMs with
  | none => simp [slot]
  | some t =>
    have ht₁ := h.first _ ht
    have ht₂ := h.bounded
    simp [slot]
    simp only [UInt64.le_iff_toNat_le, UInt64.toNat_add, UInt64.toNat_ofNat, ← UInt64.toNat_inj] at ht₁ ht₂ ⊢
    omega

private theorem slot_bound (s : Open) (h : Valid s) : slot s.firstMs ≤ s.deadlineMs + 1 := by
  cases ht : s.firstMs with
  | none => simp [slot]
  | some t =>
    have ht₁ := h.first _ ht
    have ht₂ := h.bounded
    simp [slot]
    simp only [UInt64.le_iff_toNat_le, UInt64.toNat_add, UInt64.toNat_ofNat] at ht₁ ht₂ ⊢
    omega

private theorem observed (s : Open) (t : UInt64) (v : View) (h : Valid s) :
    slot (observe s t v) =
      if v.visible && slot s.firstMs == 0 then (t + 999) / 1000 + 1 else slot s.firstMs := by
  simp [slot_absent s h]
  cases hs : s.firstMs <;> cases hv : v.visible <;> simp [observe, hs, hv, slot, elapsedMs]

private theorem view_bits (v : View) : ((view v).toUInt32 &&& 3 == 3) = v.visible ∧ view v ≤ 3 := by
  rcases v with ⟨a,b⟩
  cases a <;> cases b <;> decide

private theorem body_bits (v : View) (a b : Bool) :
    let f := view v + (if a then 4 else 0) + (if b then 8 else 0)
    ((f.toUInt32 &&& 3) == 3) = v.visible ∧ (f == 15) = (v.visible && a && b) ∧ f ≤ 15 := by
  rcases v with ⟨x,y⟩
  cases x <;> cases y
  all_goals cases a <;> cases b <;> decide

private theorem timer_bits (v : View) (c : Bool) :
    let f := view v + (if c then 16 else 0)
    (f.toUInt32 &&& 236) = 0 ∧ (f != 19) = (!c || !v.visible) := by
  rcases v with ⟨x,y⟩
  cases x <;> cases y
  all_goals cases c <;> decide

private theorem key_diff (a b : Key) :
    (a.scope != b.scope || a.navigation != b.navigation) = decide (a ≠ b) := by
  rcases a with ⟨x,y⟩; rcases b with ⟨u,v⟩
  by_cases a : x = u <;> by_cases b : y = v <;> simp [a,b]

/-- A frame token above the exact integer range of a JavaScript Number must
    never match the adjacent token. The result retains the waiting state. -/
theorem adjacent_token :
    Orb.Kernel.measureAnswerStep 1 0 0 15 100 0 1 1 1 1 0 9007199254740992 9007199254740993 = 1 := by decide

theorem malformed :
    Orb.Kernel.measureAnswerStep 0 0 0 15 100 0 1 1 1 1 0 1 1 = 255 ∧
    Orb.Kernel.measureAnswerStep 1 0 0 15 100 0 0 1 1 1 0 1 1 = 255 ∧
    Orb.Kernel.measureAnswerStep 1 0 0 15 100 0 1 1 1 0 0 1 1 = 255 ∧
    Orb.Kernel.measureAnswerStep 1 0 1 3 100 0 1 1 1 1 0 1 0 = 255 ∧
    Orb.Kernel.measureAnswerStep 1 0 8 19 100 0 1 1 1 1 0 0 1 = 255 := by decide

set_option maxHeartbeats 1500000 in
/-- For every admissible state and typed event, the exported word is precisely
    the encoded observer decision, including both optional sample times. -/
theorem wire_refines (s : Open) (e : Event) (h : Valid s)
    (es : e.key.scope ≠ 0) (en : e.key.navigation ≠ 0) :
    Orb.Kernel.measureAnswerStep 1 (phase s.pending) (input e.signal).kind (input e.signal).flags
      s.deadlineMs (slot s.firstMs) s.key.scope s.key.navigation e.key.scope e.key.navigation
      e.elapsedUs (input e.signal).checked (input e.signal).rendered = result (step (some s) e) := by
  have hp : phase s.pending ≤ 2 := by cases s.pending <;> decide
  have hw : (phase s.pending == 0 && slot s.firstMs != 0) = false := by
    cases hx : s.pending <;> simp [phase]
    exact (slot_absent s h).mpr (h.waiting hx)
  have hr : (phase s.pending == 1 && slot s.firstMs == 0) = false := by
    cases hx : s.pending <;> simp [phase]
    exact mt (slot_absent s h).mp (h.retry hx)
  unfold Orb.Kernel.measureAnswerStep
  simp only [hw, hr, key_diff, show (phase s.pending > 2) = False from eq_false (UInt8.not_lt.mpr hp),
    show (s.deadlineMs > 60000) = False from eq_false (UInt64.not_lt.mpr h.bounded),
    show (slot s.firstMs > s.deadlineMs + 1) = False from eq_false (UInt64.not_lt.mpr (slot_bound s h))]
  rcases e with ⟨k,t,sig⟩
  change k.scope ≠ 0 at es
  change k.navigation ≠ 0 at en
  cases sig <;> simp only [input, step, (view_bits _).1, UInt8.not_lt.mpr (view_bits _).2,
    (body_bits _ _ _).2.1, (body_bits _ _ _).1, UInt8.not_lt.mpr (body_bits _ _ _).2.2,
    (timer_bits _ _).1, (timer_bits _ _).2] <;>
    simp [es, en, h.scope, h.navigation, h.nonzero, apply_ite result, Frame.exact] <;>
    simp [keep, close, result.eq_1, result.eq_2, observed s t _ h, tag, elapsedMs, slot.eq_1, slot.eq_2]
  all_goals try rfl
  case deadline v c =>
    cases hx : s.pending <;> simp [hx, expire, apply_ite result, close, result.eq_2, tag, slot.eq_1, phase] <;> rfl

private theorem times_fit (s : Open) (e : Event) (h : Valid s) (r : Sample)
    (done : (step (some s) e).finish = some r) :
    slot r.resultMs ≤ 60001 ∧ slot r.bodyMs ≤ 60001 := by
  have fit (o : Option UInt64) (bound : ∀ t, o = some t → t ≤ s.deadlineMs) :
      slot o ≤ 60001 := by
    cases o with
    | none => decide
    | some t =>
      have ht := bound t rfl
      have limit := h.bounded
      simp only [slot, UInt64.le_iff_toNat_le, UInt64.toNat_add, UInt64.toNat_ofNat] at ht limit ⊢
      omega
  rcases e with ⟨k, t, sig⟩
  by_cases same : s.key = k
  · subst k
    cases sig <;> simp only [step, ne_eq, not_true_eq_false, ite_false, close, keep, expire] at done
    all_goals (repeat' split at done) <;> simp_all only [Option.some.injEq, reduceCtorEq]
    all_goals subst r
    all_goals simp only [slot.eq_1, UInt64.zero_le, and_true]
    all_goals try exact fit _ h.first
    all_goals
      have early : t < s.deadlineMs * 1000 := UInt64.not_le.mp (by assumption)
      try exact fit _ (observe_bound s h t _ early)
    all_goals
      refine ⟨fit _ (observe_bound s h t _ early), fit (some (elapsedMs t)) ?_⟩
      simp only [Option.some.injEq, forall_eq']
      exact elapsed_bound s t early
  · simp [step, same, keep] at done

/-- The host can read all three fields independently. A valid sample cannot
    alias a retained state (1–3) or the malformed-input sentinel (255). -/
theorem finish_fields (o : Open) (e : Event) (h : Valid o) (s : Sample)
    (done : (step (some o) e).finish = some s) :
    let w := (result ⟨none, some s⟩).toNat
    w % 256 = (tag s.outcome).toNat ∧
    w / 256 % 65536 = (slot s.resultMs).toNat ∧
    w / 16777216 = (slot s.bodyMs).toNat ∧ 4 ≤ w % 256 ∧ w % 256 ≤ 12 := by
  obtain ⟨hr, hb⟩ := times_fit o e h s done
  have ht : 4 ≤ (tag s.outcome).toNat ∧ (tag s.outcome).toNat ≤ 12 := by
    cases s.outcome <;> decide
  change (slot s.resultMs).toNat ≤ 60001 at hr
  change (slot s.bodyMs).toNat ≤ 60001 at hb
  simp only [result, UInt64.toNat_add, UInt64.toNat_mul]
  rw [show (256 : UInt64).toNat = 256 from rfl, show (16777216 : UInt64).toNat = 16777216 from rfl]
  omega
end Orb.AnswerMeasurement.Wire
