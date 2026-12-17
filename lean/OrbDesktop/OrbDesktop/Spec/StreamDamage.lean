import OrbDesktop.State
import OrbDesktop.WpeSidebar
import LeanUI.Kernel
import LeanUI.Text
import LeanUI.Wayland
/-!
# OrbDesktop.Spec.StreamDamage — U7 stream/frame damage, icon bounds & dirty-present contract

A burst of streamed deltas is queued without repainting. The display boundary flushes the
`Orb.Stream.Coalescer` once and damages only the transcript band; an idle boundary is a no-op.
Also pins U7 bounded vector-icon lane dimensions, `Orb.Stream.committedLen` fence-safe prefix
advancement, and `Wayland.computeShmDamageStep` double-buffer dirty-rect tracking.
-/
namespace OrbDesktop.Spec

open LeanUI
open OrbDesktop

private def viewport : Rect := { x := 0, y := 0, w := 1470, h := 923 }
private def initial : DesktopState := DesktopState.forScreen .missionTranscript true 120

/-- U7: several deltas before one display tick are conserved and render once. -/
example :
    let (st, d) := applyStreamFrame 120 viewport initial ["a", "b", "c"]
    st.stream.shown = ["Wave 3 OrbDesktop native Wayland + Vulkan 1.3 shell ready.", "a", "b", "c"] ∧
      st.stream.pending = [] ∧ st.stream.renders = 2 ∧ d.isSome := by
  decide

/-- U7: an empty delta and a second idle tick do not request a frame. -/
example :
    let queued := [""].foldl pushStreamDelta initial
    let (st, d) := flushStreamFrame 120 viewport queued
    st.stream = initial.stream ∧ d = none := by
  decide

/-- U7: stream damage stays in the transcript and cannot touch the sidebar or composer. -/
example :
    let (_, d) := applyStreamFrame 120 viewport initial ["fragment"]
    d.covers 900 400 = true ∧ d.covers 100 400 = false ∧ d.covers 900 900 = false := by
  decide

/-- U7: joining committed chunks preserves their exact display order. -/
example :
    streamedText { initial with stream := { initial.stream with shown := ["left", "-", "right"] } } = "left-right" := by
  decide

/-- U7: universally quantified bounds theorem for `Text.boundIconRasterSize`:
every icon or routing lane raster fits strictly within one `1024×1024` padded atlas page
with `1 ≤ bh ≤ bw ≤ maxIconRasterDim`. -/
theorem boundIconRasterSize_bounds (w h : Nat) :
    let (bw, bh) := Text.boundIconRasterSize w h
    1 ≤ bw ∧ bw ≤ Text.maxIconRasterDim ∧ 1 ≤ bh ∧ bh ≤ bw := by
  simp only [Text.boundIconRasterSize, Text.maxIconRasterDim]
  split <;> omega

/-- U7: concrete vector-icon lane rasterisation examples (`542×8`, clamped `1400×16`, `136×40`). -/
example :
    Text.boundIconRasterSize 542 8 = (542, 8) ∧
    Text.boundIconRasterSize 1400 16 = (Text.maxIconRasterDim, 16) ∧
    Text.boundIconRasterSize 136 40 = (136, 40) := by
  decide

/-- U7: `Orb.Stream.commitOf` never commits inside an open Mermaid fence and commits once
closed and followed by a blank line. -/
example :
    Orb.Stream.commitOf
      [Orb.Stream.ln false true (some (true, 3)), Orb.Stream.ln false false,
       Orb.Stream.ln true false, Orb.Stream.ln false false] = 0 ∧
    Orb.Stream.commitOf
      [Orb.Stream.ln false true (some (true, 3)), Orb.Stream.ln false false,
       Orb.Stream.ln false true (some (true, 3)), Orb.Stream.ln true false,
       Orb.Stream.ln false false] = 4 := by
  decide

-- U7: `Orb.Stream.committedLen` on concrete Mermaid fence strings matches the scanner contract.
#guard
  let openFence := "```mermaid\nflowchart LR\n\nA --> B"
  let closedFence := "```mermaid\nflowchart LR\nA --> B\n```\n\nnext"
  Orb.Stream.committedLen openFence == 0 &&
  Orb.Stream.committedLen closedFence > 0 &&
  Orb.Stream.committedLen closedFence < closedFence.utf8ByteSize

/-- U7: universally quantified double-buffer soundness theorem for `Wayland.computeShmDamageStep`:
presenting to the target buffer always clears the target buffer's pending dirty rect to `none`. -/
theorem computeShmDamageStep_clears_target (vp : Rect) (toB : Bool) (a b d : Option Rect) :
    let res := Wayland.computeShmDamageStep vp toB a b d
    (if toB then res.2.2.2 else res.2.2.1) = none := by
  unfold Wayland.computeShmDamageStep
  cases toB <;> simp

/-- U7: universally quantified clip soundness theorem: `Wayland.computeShmDamageStep` never
emits negative or out-of-viewport surface damage dimensions when `vp` is non-negative. -/
theorem computeShmDamageStep_surface_bounded (vp : Rect) (hw : 0 ≤ vp.w) (hh : 0 ≤ vp.h)
    (toB : Bool) (a b d : Option Rect) :
    let s := (Wayland.computeShmDamageStep vp toB a b d).2.1
    0 ≤ s.w ∧ 0 ≤ s.h ∧ s.w ≤ vp.w ∧ s.h ≤ vp.h := by
  have hSurface : (Wayland.computeShmDamageStep vp toB a b d).2.1 =
      match d with | some r => Wayland.clipRect vp r | none => vp := by
    unfold Wayland.computeShmDamageStep
    cases toB <;> rfl
  rw [hSurface]
  cases d with
  | none => dsimp; omega
  | some r =>
    simp only [Wayland.clipRect, Rect.right, Rect.bottom]
    grind

/-- U7: Wayland `wl_shm` double-buffer dirty-rect tracking copies only the union of the last two
frames' dirty rects on steady-state frames and reports only the current frame's dirty rect. -/
example :
    let vp : Rect := ⟨0, 0, 1470, 923⟩
    let r1 : Rect := ⟨220, 400, 748, 40⟩
    let r2 : Rect := ⟨220, 440, 748, 40⟩
    let (c1, d1, a1, b1) := Wayland.computeShmDamageStep vp false (some vp) (some vp) (some r1)
    let (c2, d2, a2, b2) := Wayland.computeShmDamageStep vp true a1 b1 (some r2)
    let (c3, d3, _, _) := Wayland.computeShmDamageStep vp false a2 b2 (some r1)
    c1 = vp ∧ d1 = r1 ∧ c2 = vp ∧ d2 = r2 ∧
      c3 = ⟨220, 400, 748, 80⟩ ∧ d3 = r1 := by
  decide

/-!
## Human Spec Card: `OrbDesktop.Spec.StreamDamage` (Spinner Viewport Gate & 2-Stage Transcript Assembly)

- **Pinned target:** `Th0rgal/orb@a23f49c5c`, covered files:
  - `lean/OrbDesktop/OrbDesktop/WpeSidebar.lean` (`hasVisibleRunningRow`, `rectIntersectsViewport`, `visibleSpinnerDamage`)
  - `lean/OrbDesktop/OrbDesktop/WpeShell.lean` (`spinnerAnimationActive`, `pollFrame` spinner tick & `animationVisible`)
  - `lean/OrbDesktop/OrbDesktop/Spec/StreamDamage.lean`
    (`spinner_idle_zero_frames`, `spinner_idle_no_damage`, `viewport_tail_prefix_consistent`)
- **Intent & violation harm:** Keep `orb-desktop-native --leanui-wpe` at `0 wakeups/sec` whenever no
  live/running mission row intersects the visible sidebar scroll band (preventing idle 12 Hz CPU
  drain of ~83-93% of a core on offscreen/collapsed running rows), and guarantee that 2-stage
  viewport-tail-first transcript loading prepends older turns in exact order without duplicating
  turns or jumping the user's bottom scroll anchor.
- **Requirement mapping:**
  - `R1 (Zero idle wakeups/frames when no running row is onscreen or chrome is hidden/unfocused)` ->
    `spinnerAnimationPredicate`, `rectIntersectsViewport_iff_contentRowIntersectsBand`,
    `spinner_idle_zero_frames`, `spinner_idle_no_damage`
  - `R2 (Tight spinner damage only when visible)` ->
    `WpeSidebar.visibleSpinnerDamage`, `spinner_idle_no_damage`
  - `R3 (2-stage viewport-tail-first turn-order equivalence, monotone seq, idempotent prefix merge,
    and bottom-scroll-anchor invariance)` ->
    `StrictMonoSeq`, `mergeSpinePrefix`, `viewport_tail_prefix_consistent`
- **Reachable positive trace:**
  - Focused window, `visible = true`, `viewportH = 600`, running mission row `m:1` at
    `⟨10, 80, 200, 28⟩` -> `spinnerAnimationPredicate = true` and `visibleSpinnerDamage.isSome`
    (`spinner_visible_positive_witness`).
  - 4-turn transcript split at `k = 2` (`spine = [1, 2]`, `tail = [3, 4]`, `prependedHeight = 320`,
    `tailHeight = 500`, `viewportH = 400`, `scrollTop = 60`, `distanceFromBottom = 40`) ->
    `mergeSpinePrefix spine tail = fullTurns`, re-applying `mergeSpinePrefix` is idempotent, and
    `(60 + 320) + 400 = (500 + 320) - 40` (`viewport_tail_positive_witness`).
- **Epistemic boundary:**
  - **Proved (`kernel-checked`):** `rectIntersectsViewport_iff_contentRowIntersectsBand`,
    `spinner_idle_zero_frames`, `spinner_idle_no_damage`, `mergeSpinePrefix_eq_append`,
    `mergeSpinePrefix_idempotent`, `viewport_tail_prefix_consistent`.
  - **Counterexample / mutant-refuted:** `mutant_unconditional_spinner_drains_when_offscreen`
    (pre-fix `WpeShell` gate checking `rowMeta.any isRunningRow` unconditionally fires at 12 Hz on
    an offscreen running row), `mutant_uncompensated_prepend_jumps_scroll` (omitting
    `prependedHeight` scroll compensation shifts the viewport away from `distanceFromBottom`).
  - **Unchecked (caller obligations & TCB):** Wayland/Vulkan presentation loop (`LeanUI.Runtime.runWindow`),
    `EmbeddedSidebar.prepareSidebarFrame` hit-rect generation, `orb-locald` collapsed-folder row
    omission in `native_chrome_get_rows`, and browser/SolidJS DOM height measurement of `prependedHeight`.
  - **Outside scope:** GPU/Vulkan shader execution time, compositor frame pacing, network/RPC
    latency between `orb-locald` and WPE WebKit, and arbitrary DOM reflow after images/Mermaid decode.
-/

section SpinnerViewportGate

/-- Pure spinner animation predicate mirroring `WpeShell.spinnerAnimationActive` wired to
    `WpeSidebar.hasVisibleRunningRow`. -/
def spinnerAnimationPredicate (windowFocused : Bool) (m : WpeSidebar.Model) (viewportH : Int) : Bool :=
  windowFocused && m.visible && WpeSidebar.hasVisibleRunningRow m viewportH

/-- Content-space interval `[rowTop, rowTop + rowH)` intersects scroll band `[scrollY, scrollY + viewportH)`. -/
def contentRowIntersectsBand (scrollY viewportH rowTop rowH : Int) : Bool :=
  viewportH > 0 && rowH > 0 && rowTop < scrollY + viewportH && rowTop + rowH > scrollY

/-- Viewport-relative `WpeSidebar.rectIntersectsViewport` on a scroll-shifted row rect
    `y = rowTop - scrollY` is exact with content-space `[scrollY, scrollY + viewportH)` intersection. -/
theorem rectIntersectsViewport_iff_contentRowIntersectsBand
    (scrollY viewportH x rowTop w rowH : Int) (hw : 0 < w) :
    WpeSidebar.rectIntersectsViewport ⟨x, rowTop - scrollY, w, rowH⟩ viewportH =
      contentRowIntersectsBand scrollY viewportH rowTop rowH := by
  unfold WpeSidebar.rectIntersectsViewport contentRowIntersectsBand
  have hw' : decide (w > 0) = true := by simp; omega
  simp [hw']
  by_cases h1 : viewportH > 0 <;> by_cases h2 : rowH > 0 <;>
    by_cases h3 : rowTop - scrollY < viewportH <;> by_cases h4 : rowTop - scrollY + rowH > 0 <;>
    simp [h1, h2, h3, h4] <;> omega

/-- When no running mission row intersects `[0, viewportH)` (equivalently `[scrollY, scrollY + viewportH)`
    in content coordinates, with fresh hits), or the sidebar is hidden, or the window is unfocused,
    the spinner animation predicate is `false` (0 wakeups/sec, 0 animation frames scheduled). -/
theorem spinner_idle_zero_frames
    (windowFocused : Bool) (m : WpeSidebar.Model) (viewportH : Int)
    (hIdle :
      windowFocused = false ∨
      m.visible = false ∨
      viewportH ≤ 0 ∨
      (m.hitsStale = false ∧
        ∀ id r, (id, r) ∈ m.hits.toList →
          1000 ≤ id → id < 4000000 →
          ∀ row, m.rowMeta[id - 1000]? = some row →
            WpeSidebar.isRunningRow row = true →
            WpeSidebar.rectIntersectsViewport r viewportH = false)) :
    spinnerAnimationPredicate windowFocused m viewportH = false := by
  unfold spinnerAnimationPredicate
  rcases hIdle with hUnfocused | hHidden | hVp | ⟨hFresh, hNoVis⟩
  · simp [hUnfocused]
  · simp [hHidden]
  · unfold WpeSidebar.hasVisibleRunningRow
    have hle : (viewportH ≤ 0) = true := by simp [hVp]
    simp [hle]
  · unfold WpeSidebar.hasVisibleRunningRow
    cases hVis : m.visible with
    | false => simp
    | true =>
      by_cases hVp : viewportH ≤ 0
      · simp [hVp]
      · simp only [hVp, hFresh, Bool.not_true, Bool.false_or, decide_false, Bool.false_eq_true, ite_false, Bool.and_true]
        rw [Bool.and_eq_false_iff]
        right
        rw [Array.any_eq_false]
        intro i hi
        have hMem : m.hits[i] ∈ m.hits.toList := Array.getElem_mem_toList hi
        rcases hPair : m.hits[i] with ⟨id, r⟩
        rw [hPair] at hMem
        by_cases hRange : (id ≥ 1000 && id < 4000000) = true
        · simp only [hRange, ite_true]
          cases hRow : m.rowMeta[id - 1000]? with
          | none => simp
          | some row =>
            cases hRun : WpeSidebar.isRunningRow row with
            | false => simp [hRun]
            | true =>
              simp only [Bool.and_eq_true, decide_eq_true_eq] at hRange
              have hOff := hNoVis id r hMem hRange.1 hRange.2 row hRow hRun
              simp [hOff]
        · simp [hRange]

/-- Whenever `hasVisibleRunningRow` is `false`, `visibleSpinnerDamage` emits `none`. -/
theorem spinner_idle_no_damage
    (m : WpeSidebar.Model) (viewportH : Int) (scale120 : Nat) (sbDevW devH : Int)
    (hNoVis : WpeSidebar.hasVisibleRunningRow m viewportH = false) :
    WpeSidebar.visibleSpinnerDamage m viewportH scale120 sbDevW devH = none := by
  unfold WpeSidebar.visibleSpinnerDamage
  simp [hNoVis]

private def sampleRunningRow : WpeSidebar.RowMeta :=
  { rid := "m:1", kind := "mission", target := "m:1", title := "Build", status := "running", depth := 1, expandable := false }

private def sampleIdleRow : WpeSidebar.RowMeta :=
  { rid := "m:2", kind := "mission", target := "m:2", title := "Done", status := "completed", depth := 1, expandable := false }

private def modelWithVisibleRunning : WpeSidebar.Model :=
  { rowMeta := #[sampleRunningRow, sampleIdleRow]
    hits := #[(1000, ⟨10, 80, 200, 28⟩), (1001, ⟨10, 112, 200, 28⟩)]
    hitsStale := false
    visible := true }

private def modelWithOffscreenRunning : WpeSidebar.Model :=
  { rowMeta := #[sampleRunningRow, sampleIdleRow]
    hits := #[(1000, ⟨10, 680, 200, 28⟩), (1001, ⟨10, 112, 200, 28⟩)]
    hitsStale := false
    visible := true }

private def modelWithCollapsedRunning : WpeSidebar.Model :=
  { rowMeta := #[sampleIdleRow]
    hits := #[(1000, ⟨10, 112, 200, 28⟩)]
    hitsStale := false
    visible := true }

private theorem isRunning_sampleRunning : WpeSidebar.isRunningRow sampleRunningRow = true := by
  decide

private theorem isRunning_sampleIdle : WpeSidebar.isRunningRow sampleIdleRow = false := by
  decide

/-- Positive witness: focused window + visible sidebar + onscreen running row activates spinner
    and emits a tight non-empty spinner-column damage rect. -/
theorem spinner_visible_positive_witness :
    spinnerAnimationPredicate true modelWithVisibleRunning 600 = true ∧
    (WpeSidebar.visibleSpinnerDamage modelWithVisibleRunning 600 120 220 600).isSome = true := by
  have hVis : WpeSidebar.hasVisibleRunningRow modelWithVisibleRunning 600 = true := by
    unfold WpeSidebar.hasVisibleRunningRow
    simp only [modelWithVisibleRunning, Bool.not_true, Bool.false_or, Bool.false_eq_true, ite_false]
    have hGt : ¬(600 : Int) ≤ 0 := by omega
    simp only [hGt, decide_false, Bool.false_eq_true, ite_false]
    rw [Array.any_eq_true]
    refine ⟨0, by decide, ?_⟩
    simp [isRunning_sampleRunning, WpeSidebar.rectIntersectsViewport]
  constructor
  · unfold spinnerAnimationPredicate
    rw [hVis]
    rfl
  · unfold WpeSidebar.visibleSpinnerDamage
    rw [hVis]
    simp only [Bool.not_true, Bool.false_or]
    have hW : ¬(220 : Int) ≤ 0 := by omega
    have hH : ¬(600 : Int) ≤ 0 := by omega
    simp only [hW, hH, decide_false, Bool.false_or, Bool.false_eq_true, ite_false]
    have hStale : modelWithVisibleRunning.hitsStale = false := rfl
    simp only [hStale, Bool.false_eq_true, ite_false]
    rw [← Array.foldl_toList]
    simp [modelWithVisibleRunning, isRunning_sampleRunning, isRunning_sampleIdle,
      WpeSidebar.rectIntersectsViewport]
    decide

-- Non-vacuous positive & negative `#guard` witnesses.
#guard spinnerAnimationPredicate true modelWithVisibleRunning 600 == true
#guard spinnerAnimationPredicate true modelWithOffscreenRunning 600 == false
#guard (WpeSidebar.visibleSpinnerDamage modelWithOffscreenRunning 600 120 220 600).isNone
#guard spinnerAnimationPredicate true modelWithCollapsedRunning 600 == false
#guard spinnerAnimationPredicate false modelWithVisibleRunning 600 == false
#guard spinnerAnimationPredicate true { modelWithVisibleRunning with visible := false } 600 == false

/-- Pre-fix mutant mirroring the old `WpeShell.lean` check (`windowFocused && visible && rowMeta.any isRunningRow`):
    ignores viewport visibility and burns 12 Hz CPU even when all running rows are scrolled offscreen. -/
def unconditionalSpinnerMutant (windowFocused : Bool) (m : WpeSidebar.Model) : Bool :=
  windowFocused && m.visible && m.rowMeta.any WpeSidebar.isRunningRow

/-- Mutant refutation: on `modelWithOffscreenRunning` (`viewportH = 600`, running row at `y = 680`),
    the pre-fix unconditional predicate fires (`true`) while `spinnerAnimationPredicate` stays idle (`false`). -/
theorem mutant_unconditional_spinner_drains_when_offscreen :
    unconditionalSpinnerMutant true modelWithOffscreenRunning = true ∧
    spinnerAnimationPredicate true modelWithOffscreenRunning 600 = false := by
  constructor
  · unfold unconditionalSpinnerMutant
    simp only [modelWithOffscreenRunning, Bool.true_and]
    rw [Array.any_eq_true]
    exact ⟨0, by decide, isRunning_sampleRunning⟩
  · apply spinner_idle_zero_frames
    refine Or.inr (Or.inr (Or.inr ⟨rfl, ?_⟩))
    intro id r hMem _ _ row hRow hRun
    change (id, r) ∈ [(1000, ⟨10, 680, 200, 28⟩), (1001, ⟨10, 112, 200, 28⟩)] at hMem
    simp only [List.mem_cons, List.not_mem_nil, or_false] at hMem
    rcases hMem with h0 | h1
    · rcases Prod.mk.inj h0 with ⟨rfl, rfl⟩
      simp [WpeSidebar.rectIntersectsViewport]
    · rcases Prod.mk.inj h1 with ⟨rfl, rfl⟩
      have hIdleRow : row = sampleIdleRow := by
        simpa [modelWithOffscreenRunning] using hRow.symm
      rw [hIdleRow, isRunning_sampleIdle] at hRun
      exact nomatch hRun

end SpinnerViewportGate

section ViewportTailPrefixAssembly

/-- Abstract transcript turn with a monotonic sequence number and rendered pixel height. -/
structure TranscriptTurn where
  seq : Nat
  height : Int
  deriving Repr, BEq, DecidableEq

/-- Strictly increasing turn sequence numbers (`a.seq < b.seq` for every adjacent pair). -/
def StrictMonoSeq : List TranscriptTurn → Prop
  | [] => True
  | [_] => True
  | a :: b :: rest => a.seq < b.seq ∧ StrictMonoSeq (b :: rest)

/-- Total vertical height of a list of transcript turns. -/
def turnsHeight (xs : List TranscriptTurn) : Int :=
  xs.foldl (fun acc t => acc + t.height) 0

/-- Idempotent Stage-B prefix merge: prepends only turns from `spine` whose `seq` strictly precedes
    the earliest turn already mounted in `current`. -/
def mergeSpinePrefix (spine current : List TranscriptTurn) : List TranscriptTurn :=
  match current with
  | [] => spine
  | hd :: _ => spine.filter (fun t => decide (t.seq < hd.seq)) ++ current

private theorem strictMonoSeq_head_lt_mem :
    ∀ {a : TranscriptTurn} {xs : List TranscriptTurn},
      StrictMonoSeq (a :: xs) → ∀ b ∈ xs, a.seq < b.seq
  | _, [], _, _, h => nomatch h
  | a, b :: rest, ⟨hab, hrest⟩, x, hx => by
    simp only [List.mem_cons] at hx
    rcases hx with rfl | hx'
    · exact hab
    · exact Nat.lt_trans hab (strictMonoSeq_head_lt_mem hrest x hx')

private theorem strictMonoSeq_append_lt :
    ∀ {xs ys : List TranscriptTurn},
      StrictMonoSeq (xs ++ ys) → ∀ a ∈ xs, ∀ b ∈ ys, a.seq < b.seq
  | [], _, _, _, h, _, _ => nomatch h
  | x :: xs, ys, hMono, a, ha, b, hb => by
    simp only [List.mem_cons] at ha
    rcases ha with rfl | ha'
    · exact strictMonoSeq_head_lt_mem hMono b (List.mem_append_right xs hb)
    · have hTail : StrictMonoSeq (xs ++ ys) := by
        cases hEq : xs ++ ys with
        | nil => trivial
        | cons y ys' =>
          rw [List.cons_append, hEq] at hMono
          exact hMono.2
      exact strictMonoSeq_append_lt hTail a ha' b hb

private theorem strictMonoSeq_take :
    ∀ (k : Nat) (xs : List TranscriptTurn), StrictMonoSeq xs → StrictMonoSeq (xs.take k)
  | 0, _, _ => trivial
  | _ + 1, [], _ => trivial
  | _ + 1, [_], _ => by simp [StrictMonoSeq]
  | k + 1, a :: b :: rest, ⟨hab, hrest⟩ => by
    cases k with
    | zero => simp [StrictMonoSeq]
    | succ k' =>
      exact ⟨hab, strictMonoSeq_take (k' + 1) (b :: rest) hrest⟩

private theorem strictMonoSeq_drop :
    ∀ (k : Nat) (xs : List TranscriptTurn), StrictMonoSeq xs → StrictMonoSeq (xs.drop k)
  | 0, _, h => h
  | _ + 1, [], _ => trivial
  | _ + 1, [_], _ => by simp [StrictMonoSeq]
  | k + 1, _ :: b :: rest, ⟨_, hrest⟩ => strictMonoSeq_drop k (b :: rest) hrest

/-- When every turn in `spine` has strictly smaller `seq` than the head of `tail`,
    `mergeSpinePrefix spine tail = spine ++ tail`. -/
theorem mergeSpinePrefix_eq_append (spine tail : List TranscriptTurn)
    (hLt : ∀ a ∈ spine, ∀ b ∈ tail, a.seq < b.seq) :
    mergeSpinePrefix spine tail = spine ++ tail := by
  cases tail with
  | nil => simp [mergeSpinePrefix]
  | cons hd tl =>
    simp only [mergeSpinePrefix]
    congr 1
    rw [List.filter_eq_self]
    intro a ha
    simp [hLt a ha hd (List.mem_cons_self ..)]

/-- Re-applying `mergeSpinePrefix` with the same strictly-ordered `spine` is idempotent:
    duplicate Stage-B hydration never duplicates turns. -/
theorem mergeSpinePrefix_idempotent (spine current : List TranscriptTurn)
    (hSpineMono : StrictMonoSeq spine)
    (hLt : ∀ a ∈ spine, ∀ b ∈ current, a.seq < b.seq) :
    mergeSpinePrefix spine (mergeSpinePrefix spine current) = mergeSpinePrefix spine current := by
  rw [mergeSpinePrefix_eq_append spine current hLt]
  cases spine with
  | nil => cases current <;> simp [mergeSpinePrefix]
  | cons s0 srest =>
    simp only [List.cons_append, mergeSpinePrefix]
    have hFilterNil : (s0 :: srest).filter (fun t => decide (t.seq < s0.seq)) = [] := by
      rw [List.filter_eq_nil_iff]
      intro a ha
      simp only [List.mem_cons] at ha
      rcases ha with rfl | ha'
      · simp
      · have hgt := strictMonoSeq_head_lt_mem hSpineMono a ha'
        simp; omega
    simp [hFilterNil]

/-- Two-stage viewport-tail-first transcript assembly consistency theorem:
    given a strictly sequence-monotone transcript `fullTurns` split at `splitIdx` into
    Stage-A `tail = fullTurns.drop splitIdx` and Stage-B `spine = fullTurns.take splitIdx`,
    and a viewport scrolled to `scrollTop` at `distanceFromBottom = tailHeight - (scrollTop + viewportH)`:
    1. Turn-order equivalence: `spine ++ tail = fullTurns` and `mergeSpinePrefix spine tail = fullTurns`.
    2. Sequence monotonicity: `spine`, `tail`, and `mergeSpinePrefix spine tail` are strictly monotone.
    3. Idempotence: re-applying `mergeSpinePrefix spine` after Stage-B hydration is a no-op.
    4. Bottom-scroll-anchor invariance: compensating `scrollTop` by `prependedHeight` preserves
       `(scrollTop + prependedHeight) + viewportH = newTotalHeight - distanceFromBottom`. -/
theorem viewport_tail_prefix_consistent
    (fullTurns : List TranscriptTurn) (splitIdx : Nat)
    (hMono : StrictMonoSeq fullTurns)
    (scrollTop prependedHeight viewportH tailHeight distanceFromBottom : Int)
    (hAnchor : distanceFromBottom = tailHeight - (scrollTop + viewportH)) :
    let spine := fullTurns.take splitIdx
    let tail := fullTurns.drop splitIdx
    let newTotalHeight := tailHeight + prependedHeight
    spine ++ tail = fullTurns ∧
    mergeSpinePrefix spine tail = fullTurns ∧
    StrictMonoSeq spine ∧
    StrictMonoSeq tail ∧
    StrictMonoSeq (mergeSpinePrefix spine tail) ∧
    mergeSpinePrefix spine (mergeSpinePrefix spine tail) = mergeSpinePrefix spine tail ∧
    (scrollTop + prependedHeight) + viewportH = newTotalHeight - distanceFromBottom := by
  dsimp only
  have hSplit : fullTurns.take splitIdx ++ fullTurns.drop splitIdx = fullTurns :=
    List.take_append_drop splitIdx fullTurns
  have hSpineMono : StrictMonoSeq (fullTurns.take splitIdx) :=
    strictMonoSeq_take splitIdx fullTurns hMono
  have hTailMono : StrictMonoSeq (fullTurns.drop splitIdx) :=
    strictMonoSeq_drop splitIdx fullTurns hMono
  have hLt : ∀ a ∈ fullTurns.take splitIdx, ∀ b ∈ fullTurns.drop splitIdx, a.seq < b.seq := by
    have hMonoSplit : StrictMonoSeq (fullTurns.take splitIdx ++ fullTurns.drop splitIdx) := by
      rw [hSplit]; exact hMono
    exact strictMonoSeq_append_lt hMonoSplit
  have hMerge : mergeSpinePrefix (fullTurns.take splitIdx) (fullTurns.drop splitIdx) = fullTurns := by
    rw [mergeSpinePrefix_eq_append _ _ hLt, hSplit]
  have hIdem :
      mergeSpinePrefix (fullTurns.take splitIdx)
        (mergeSpinePrefix (fullTurns.take splitIdx) (fullTurns.drop splitIdx)) =
      mergeSpinePrefix (fullTurns.take splitIdx) (fullTurns.drop splitIdx) :=
    mergeSpinePrefix_idempotent _ _ hSpineMono hLt
  refine ⟨hSplit, hMerge, hSpineMono, hTailMono, ?_, hIdem, ?_⟩
  · rw [hMerge]; exact hMono
  · omega

/-- Positive witness for 2-stage viewport-tail-first assembly + bottom-scroll-anchor invariance. -/
theorem viewport_tail_positive_witness :
    let fullTurns : List TranscriptTurn :=
      [⟨1, 140⟩, ⟨2, 180⟩, ⟨3, 240⟩, ⟨4, 260⟩]
    let spine := fullTurns.take 2
    let tail := fullTurns.drop 2
    let prependedHeight := turnsHeight spine
    let tailHeight := turnsHeight tail
    let viewportH : Int := 400
    let scrollTop : Int := 60
    let distanceFromBottom := tailHeight - (scrollTop + viewportH)
    let newTotalHeight := tailHeight + prependedHeight
    mergeSpinePrefix spine tail = fullTurns ∧
    mergeSpinePrefix spine (mergeSpinePrefix spine tail) = fullTurns ∧
    (scrollTop + prependedHeight) + viewportH = newTotalHeight - distanceFromBottom := by
  decide

/-- Mutant refutation: omitting `prependedHeight` scroll compensation when prepending Stage-B
    older turns shifts the user's viewport away from `distanceFromBottom` by `prependedHeight > 0`. -/
theorem mutant_uncompensated_prepend_jumps_scroll
    (scrollTop prependedHeight viewportH tailHeight distanceFromBottom : Int)
    (hPos : 0 < prependedHeight)
    (hAnchor : distanceFromBottom = tailHeight - (scrollTop + viewportH)) :
    scrollTop + viewportH ≠ (tailHeight + prependedHeight) - distanceFromBottom := by
  omega

end ViewportTailPrefixAssembly

end OrbDesktop.Spec
