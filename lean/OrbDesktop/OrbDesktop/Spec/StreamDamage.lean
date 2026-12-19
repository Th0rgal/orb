import OrbDesktop.State
import OrbDesktop.TranscriptReuse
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

/-- Composer/IME state cannot change the production transcript projection.
Native full-repaint parity separately checks the IO/shaping boundary. -/
theorem transcriptKey_composer (ctx : TranscriptRenderContext) (st : DesktopState)
    (hover : Option WidgetId) (buf : Widgets.ComposerBuffer) (hidden : Bool) :
    transcriptReuseKey ctx { st with composer := buf, imeCursorHidden := hidden } hover =
      transcriptReuseKey ctx st hover := by rfl

private def reuseFixture : DesktopState :=
  { DesktopState.liveUnavailable with
    screen := .missionTranscript, openMission := some "m"
    liveTurns := ["recent turn"], historyHasMore := true }
private def reuseContext : TranscriptRenderContext := { availW := pxToSub 1280, availH := pxToSub 800 }
private def key (st : DesktopState) := transcriptReuseKey reuseContext st none

#guard key { reuseFixture with composer := { text := "typed", imePreeditText := "候補" } } == key reuseFixture
-- #2913: recent-first display followed by older history, banner and anchor updates.
#guard key { reuseFixture with liveTurns := "older turn" :: reuseFixture.liveTurns } != key reuseFixture
#guard key { reuseFixture with historyLoading := true } != key reuseFixture
#guard key { reuseFixture with historyLoadError := true } != key reuseFixture
#guard key { reuseFixture with historyHasMore := false } != key reuseFixture
#guard key { reuseFixture with scroll := { pinned := false, topSub := pxToSub 42 } } != key reuseFixture
#guard key { reuseFixture with openMission := some "other" } != key reuseFixture
#guard key { reuseFixture with sidePanelOpen := true } != key reuseFixture
#guard key { reuseFixture with screen := .missionSplitDiff } != key reuseFixture
#guard key { reuseFixture with stream := { shown := ["delta"], pending := [], renders := 2 } } != key reuseFixture
#guard transcriptReuseKey reuseContext reuseFixture (some loadOlderTurnsId) != key reuseFixture
#guard ([{ reuseContext with sessionId := 1 }, { reuseContext with atlasGen := 1 },
    { reuseContext with fonts := [(1, 0)] }, { reuseContext with theme := orbLightTheme },
    { reuseContext with scale120 := 150 }, { reuseContext with availW := pxToSub 1000 },
    { reuseContext with availH := pxToSub 600 }, { reuseContext with images := [(1, 1, 1)] }]
  : List TranscriptRenderContext).all fun ctx => transcriptReuseKey ctx reuseFixture none != key reuseFixture

-- Stable font identity changes even when FreeType reuses the face pointer.
#guard transcriptReuseKey { reuseContext with fonts := [(1, 42)] } reuseFixture none !=
  transcriptReuseKey { reuseContext with fonts := [(2, 42)] } reuseFixture none
#guard reuseFixture.retainsLiveTranscript
#guard { reuseFixture with screen := .missionSplitDiff }.retainsLiveTranscript
#guard !{ reuseFixture with screen := .controlPopulated }.retainsLiveTranscript
#guard !{ reuseFixture with openMission := none }.retainsLiveTranscript
#guard !{ reuseFixture with liveData := false }.retainsLiveTranscript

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

- **Pinned target:**
  - `repo: Th0rgal/orb`
  - `base_commit: a23f49c5c`
  - `branch: feat/leanui-spinner-viewport-gate`
  - `covered_files`:
    - `lean/OrbDesktop/OrbDesktop/WpeSidebar.lean`:
      `isLoaderStatus`, `isRunningRow`, `rectIntersectsViewport`, `hasVisibleRunningRow`,
      `spinnerAnimationActive`, `spinnerTimerActive`, `clippedLoaderBox`,
      `visibleSpinnerBoundsStep`, `visibleSpinnerDamage`, `selfTest`
    - `lean/OrbDesktop/OrbDesktop/WpeShell.lean`:
      `pollFrame` spinner tick via `WpeSidebar.spinnerTimerActive`, `spinnerAnimationActive`,
      `runWindow` `animationVisible` / `animationPeriodMs` hooks
    - `lean/OrbDesktop/OrbDesktop/Spec/StreamDamage.lean`
- **Intent & violation harm:** Keep the 12 Hz sidebar spinner timer in `orb-desktop-native --leanui-wpe`
  at `0 wakeups/sec` whenever no live/running mission row intersects the visible sidebar scroll band
  in `m.hitsStale = false` steady-state (preventing idle 12 Hz CPU drain on offscreen/collapsed running
  rows), ensure tight spinner damage never clips deeply nested (`depth = 8`) `18×18` loader icons
  inside `[0, sbDevW) × [0, devH)`, and guarantee that abstract 2-stage viewport-tail-first list
  assembly + scroll compensation prepends older turns in exact order without duplicating turns or
  shifting the user's bottom scroll anchor.
- **Requirement mapping:**
  - `R1 (Zero spinner timer frames when unfocused, sidebar hidden, or no onscreen running row in hitsStale = false steady-state)` ->
    `WpeSidebar.spinnerTimerActive`, `rectIntersectsViewport_iff_contentRowIntersectsBand`,
    `spinner_idle_zero_frames`, `spinner_idle_no_damage`
  - `R2 (Tight spinner damage stays within sidebar bounds and contains every visible running row's clipped device loader box)` ->
    `WpeSidebar.clippedLoaderBox`, `WpeSidebar.visibleSpinnerDamage`,
    `visibleSpinnerDamage_contains_loader`, `mutant_row_width_clip_drops_deep_loader`
  - `R3 (Abstract 2-stage list assembly + scroll compensation: turn-order equivalence, idempotent prefix merge,
    turnsHeight-linked bottom-scroll-anchor invariance, and derived monotonicity corollary)` ->
    `TurnBox`, `StrictMonoSeq`, `turnsHeight`, `turnsHeight_append`, `mergeSpinePrefix`,
    `compensatePrependScroll`, `viewport_tail_prefix_consistent`, `viewport_tail_split_strictMono`
- **Reachable positive traces:**
  - Focused window, `sidebarVisible = true`, `m.visible = true`, `viewportH = 600`, running mission
    row `m:1` at `⟨10, 80, 200, 28⟩` -> `WpeSidebar.spinnerTimerActive = true` and
    `WpeSidebar.visibleSpinnerDamage.isSome` (`spinner_visible_positive_witness`).
  - 4-turn abstract list `[⟨1, 140⟩, ⟨2, 180⟩, ⟨3, 240⟩, ⟨4, 260⟩]` split at `k = 2` ->
    `mergeSpinePrefix spine tail = fullTurns`, idempotent re-merge, `compensatePrependScroll 60 tail fullTurns = 380`,
    and bottom anchor preserved (`viewport_tail_positive_witness`).
- **Epistemic boundary:**
  - **Proved (`kernel-checked`):** `rectIntersectsViewport_iff_contentRowIntersectsBand`,
    `spinner_idle_zero_frames` (directly over production `WpeSidebar.spinnerTimerActive` in `m.hitsStale = false` steady-state),
    `spinner_idle_no_damage`, `visibleSpinnerDamage_contains_loader`, `spinner_visible_positive_witness`,
    `turnsHeight_append`, `mergeSpinePrefix_eq_append`, `mergeSpinePrefix_idempotent`,
    `viewport_tail_split_strictMono`, `viewport_tail_prefix_consistent`, `viewport_tail_positive_witness`,
    plus two-sided mutant refutations `mutant_unconditional_spinner_drains_when_offscreen`,
    `mutant_row_width_clip_drops_deep_loader`, and `mutant_uncompensated_prepend_jumps_scroll`.
  - **Executable-reproduced (`WpeSidebar.selfTest` & `WpeShell.selfTest`):** viewport-gated spinner
    visibility, tight damage bounds, deep-nesting `depth = 8` containment at `scale120 = 120, 192, 240`,
    offscreen/culled/hidden idle checks, and `spinnerAnimationActive` truth-table checks.
  - **Unchecked (caller obligations & TCB):** Wayland/Vulkan presentation loop (`LeanUI.Runtime.runWindow`),
    `EmbeddedSidebar.prepareSidebarFrame` hit-rect generation, `Chrome.lean` `18×18` lead container
    placement (`leadX = r.x + 10 + depth * 16`), `orb-locald` collapsed-folder row omission in
    `native_chrome_get_rows`, and browser/SolidJS DOM height measurement (note: `viewport_tail_prefix_consistent`
    models abstract 2-stage list assembly + scroll compensation over `List TurnBox`, not live DOM layout).
  - **Outside scope:** independent timer owners managed separately by `WpeShell` (`sbCoasting`,
    `pendingSelect`, `PageWatchdog`), transient `m.hitsStale = true` frames before `applyHits`,
    GPU/Vulkan shader execution time, compositor frame pacing, network/RPC latency between
    `orb-locald` and WPE WebKit, and arbitrary DOM reflow after images/Mermaid decode.
-/

section SpinnerViewportGate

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

/-- Production spinner gate idle theorem directly over `WpeSidebar.spinnerTimerActive`:
    when the window is unfocused, the sidebar is hidden (`sidebarVisible = false` or `m.visible = false`),
    `viewportH ≤ 0`, or in `m.hitsStale = false` steady-state no running mission row intersects
    `[0, viewportH)`, the 12 Hz spinner timer gate is `false` (0 spinner frames scheduled).
    Independent timer owners (`sbCoasting`, `pendingSelect`, `PageWatchdog`) are managed separately
    by `WpeShell`. -/
theorem spinner_idle_zero_frames
    (windowFocused sidebarVisible : Bool) (m : WpeSidebar.Model) (viewportH : Int)
    (hIdle :
      windowFocused = false ∨
      sidebarVisible = false ∨
      m.visible = false ∨
      viewportH ≤ 0 ∨
      (m.hitsStale = false ∧
        ∀ id r, (id, r) ∈ m.hits.toList →
          1000 ≤ id → id < 4000000 →
          ∀ row, m.rowMeta[id - 1000]? = some row →
            WpeSidebar.isRunningRow row = true →
            WpeSidebar.rectIntersectsViewport r viewportH = false)) :
    WpeSidebar.spinnerTimerActive windowFocused sidebarVisible m viewportH = false := by
  unfold WpeSidebar.spinnerTimerActive WpeSidebar.spinnerAnimationActive
  rcases hIdle with hUnfocused | hSbHidden | hModelHidden | hVp | ⟨hFresh, hNoVis⟩
  · simp [hUnfocused]
  · simp [hSbHidden]
  · unfold WpeSidebar.hasVisibleRunningRow
    simp [hModelHidden]
  · unfold WpeSidebar.hasVisibleRunningRow
    have hle : (viewportH ≤ 0) = true := by simp [hVp]
    simp [hle]
  · unfold WpeSidebar.hasVisibleRunningRow
    cases hVis : m.visible with
    | false => simp
    | true =>
      by_cases hVp : viewportH ≤ 0
      · simp [hVp]
      · simp only [hVp, hFresh, Bool.not_true, Bool.false_or, decide_false, Bool.false_eq_true, ite_false]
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

private theorem visibleSpinnerBoundsStep_mono
    (m : WpeSidebar.Model) (viewportH sc sbDevW : Int)
    (ax0 ay0 ax1 ay1 : Int) (entry : Nat × Rect) :
    ∃ bx0 by0 bx1 by1,
      WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW (some (ax0, ay0, ax1, ay1)) entry =
        some (bx0, by0, bx1, by1) ∧
      bx0 ≤ ax0 ∧ by0 ≤ ay0 ∧ ax1 ≤ bx1 ∧ ay1 ≤ by1 := by
  rcases entry with ⟨id, r⟩
  unfold WpeSidebar.visibleSpinnerBoundsStep
  dsimp only
  split
  · cases hRow : m.rowMeta[id - 1000]? with
    | none => exact ⟨ax0, ay0, ax1, ay1, rfl, by omega, by omega, by omega, by omega⟩
    | some row =>
      by_cases hRun : (WpeSidebar.isRunningRow row && WpeSidebar.rectIntersectsViewport r viewportH) = true
      · simp only [hRun, ite_true]
        by_cases hVis : max 0 (max 0 (r.x + 10 + (row.depth : Int) * 16 - 4) * sc / 120 - 1) < sbDevW
        · simp only [hVis, ite_true]
          exact ⟨_, _, _, _, rfl, Int.min_le_left _ _, Int.min_le_left _ _,
            Int.le_max_left _ _, Int.le_max_left _ _⟩
        · simp only [hVis, ite_false]
          exact ⟨ax0, ay0, ax1, ay1, rfl, by omega, by omega, by omega, by omega⟩
      · simp only [hRun]
        exact ⟨ax0, ay0, ax1, ay1, rfl, by omega, by omega, by omega, by omega⟩
  · exact ⟨ax0, ay0, ax1, ay1, rfl, by omega, by omega, by omega, by omega⟩

private theorem foldl_visibleSpinnerBoundsStep_mono
    (m : WpeSidebar.Model) (viewportH sc sbDevW : Int) :
    ∀ (xs : List (Nat × Rect)) (ax0 ay0 ax1 ay1 : Int),
      ∃ bx0 by0 bx1 by1,
        xs.foldl (WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW) (some (ax0, ay0, ax1, ay1)) =
          some (bx0, by0, bx1, by1) ∧
        bx0 ≤ ax0 ∧ by0 ≤ ay0 ∧ ax1 ≤ bx1 ∧ ay1 ≤ by1
  | [], ax0, ay0, ax1, ay1 => ⟨ax0, ay0, ax1, ay1, rfl, by omega, by omega, by omega, by omega⟩
  | e :: rest, ax0, ay0, ax1, ay1 => by
    obtain ⟨cx0, cy0, cx1, cy1, hStep, h1, h2, h3, h4⟩ :=
      visibleSpinnerBoundsStep_mono m viewportH sc sbDevW ax0 ay0 ax1 ay1 e
    obtain ⟨bx0, by0, bx1, by1, hRest, h5, h6, h7, h8⟩ :=
      foldl_visibleSpinnerBoundsStep_mono m viewportH sc sbDevW rest cx0 cy0 cx1 cy1
    refine ⟨bx0, by0, bx1, by1, ?_, by omega, by omega, by omega, by omega⟩
    simp only [List.foldl_cons, hStep, hRest]

private theorem foldl_visibleSpinnerBoundsStep_contains
    (m : WpeSidebar.Model) (viewportH sc sbDevW : Int)
    (id : Nat) (r : Rect) (row : WpeSidebar.RowMeta)
    (hIdLo : 1000 ≤ id) (hIdHi : id < 4000000)
    (hRow : m.rowMeta[id - 1000]? = some row)
    (hRun : WpeSidebar.isRunningRow row = true)
    (hInter : WpeSidebar.rectIntersectsViewport r viewportH = true)
    (hRowVis :
      let leadX := r.x + 10 + (row.depth : Int) * 16
      max 0 (max 0 (leadX - 4) * sc / 120 - 1) < sbDevW) :
    ∀ (xs : List (Nat × Rect)) (acc : Option (Int × Int × Int × Int)),
      (id, r) ∈ xs →
      let leadX := r.x + 10 + (row.depth : Int) * 16
      ∃ minX minY maxX maxY,
        xs.foldl (WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW) acc =
          some (minX, minY, maxX, maxY) ∧
        minX ≤ max 0 (leadX - 4) ∧
        minY ≤ max 0 r.y ∧
        leadX + 22 ≤ maxX ∧
        min viewportH (r.y + r.h) ≤ maxY
  | [], _, hMem => nomatch hMem
  | e :: rest, acc, hMem => by
    simp only [List.mem_cons] at hMem
    rcases hMem with rfl | hInRest
    · have hStep :
        let leadX := r.x + 10 + (row.depth : Int) * 16
        ∃ cx0 cy0 cx1 cy1,
          WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW acc (id, r) =
            some (cx0, cy0, cx1, cy1) ∧
          cx0 ≤ max 0 (leadX - 4) ∧
          cy0 ≤ max 0 r.y ∧
          leadX + 22 ≤ cx1 ∧
          min viewportH (r.y + r.h) ≤ cy1 := by
        unfold WpeSidebar.visibleSpinnerBoundsStep
        have hRange : (id ≥ 1000 && id < 4000000) = true := by
          simp; omega
        simp only [hRange, ite_true, hRow, hRun, hInter, Bool.and_self, hRowVis]
        cases acc with
        | none => exact ⟨_, _, _, _, rfl, by omega, by omega, by omega, by omega⟩
        | some b =>
          rcases b with ⟨ax0, ay0, ax1, ay1⟩
          exact ⟨_, _, _, _, rfl, by omega, by omega, by omega, by omega⟩
      obtain ⟨cx0, cy0, cx1, cy1, hEq, h1, h2, h3, h4⟩ := hStep
      obtain ⟨minX, minY, maxX, maxY, hRest, h5, h6, h7, h8⟩ :=
        foldl_visibleSpinnerBoundsStep_mono m viewportH sc sbDevW rest cx0 cy0 cx1 cy1
      refine ⟨minX, minY, maxX, maxY, ?_, by omega, by omega, by omega, by omega⟩
      simp only [List.foldl_cons, hEq, hRest]
    · exact foldl_visibleSpinnerBoundsStep_contains m viewportH sc sbDevW
        id r row hIdLo hIdHi hRow hRun hInter hRowVis rest
        (WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW acc e) hInRest

private theorem int_mul_div_mono {a b sc : Int} (hab : a ≤ b) (hsc : 0 ≤ sc) :
    a * sc / 120 ≤ b * sc / 120 := by
  have hmul : a * sc ≤ b * sc := Int.mul_le_mul_of_nonneg_right hab hsc
  omega

private theorem int_mul_ceil_mono {a b sc : Int} (hab : a ≤ b) (hsc : 0 ≤ sc) :
    (a * sc + 119) / 120 ≤ (b * sc + 119) / 120 := by
  have hmul : a * sc ≤ b * sc := Int.mul_le_mul_of_nonneg_right hab hsc
  omega

/-- Containment & sidebar-bounds theorem for `WpeSidebar.visibleSpinnerDamage`:
    in `m.hitsStale = false` steady-state, any visible running mission row `(id, r) ∈ m.hits`
    whose clipped device loader box intersects `[0, sbDevW) × [0, devH)` produces `some dmg`
    strictly inside `[0, sbDevW) × [0, devH)` and containing that row's clipped device loader box. -/
theorem visibleSpinnerDamage_contains_loader
    (m : WpeSidebar.Model) (viewportH : Int) (scale120 : Nat) (sbDevW devH : Int)
    (hVis : m.visible = true) (hFresh : m.hitsStale = false)
    (hVp : 0 < viewportH) (hW : 0 < sbDevW) (hH : 0 < devH)
    (id : Nat) (r : Rect) (row : WpeSidebar.RowMeta)
    (hMem : (id, r) ∈ m.hits.toList)
    (hIdLo : 1000 ≤ id) (hIdHi : id < 4000000)
    (hRow : m.rowMeta[id - 1000]? = some row)
    (hRun : WpeSidebar.isRunningRow row = true)
    (hInter : WpeSidebar.rectIntersectsViewport r viewportH = true)
    (hLoaderVis :
      let (lx0, ly0, lx1, ly1) := WpeSidebar.clippedLoaderBox r row.depth viewportH scale120 sbDevW devH
      lx0 < lx1 ∧ ly0 < ly1) :
    let (lx0, ly0, lx1, ly1) := WpeSidebar.clippedLoaderBox r row.depth viewportH scale120 sbDevW devH
    ∃ dmg,
      WpeSidebar.visibleSpinnerDamage m viewportH scale120 sbDevW devH = some dmg ∧
      0 ≤ dmg.x ∧ 0 ≤ dmg.y ∧
      dmg.x + dmg.w ≤ sbDevW ∧ dmg.y + dmg.h ≤ devH ∧
      dmg.x ≤ lx0 ∧ lx1 ≤ dmg.x + dmg.w ∧
      dmg.y ≤ ly0 ∧ ly1 ≤ dmg.y + dmg.h := by
  let sc : Int := max 1 (scale120 : Int)
  have hsc : 0 ≤ sc := by omega
  let leadX : Int := r.x + 10 + (row.depth : Int) * 16
  let y0 : Int := max 0 r.y
  let y1 : Int := min viewportH (r.y + r.h)
  let lx0 : Int := max 0 (leadX * sc / 120)
  let ly0 : Int := max 0 (y0 * sc / 120)
  let lx1 : Int := min sbDevW (((leadX + 18) * sc + 119) / 120)
  let ly1 : Int := min devH ((y1 * sc + 119) / 120)
  have hLBox : WpeSidebar.clippedLoaderBox r row.depth viewportH scale120 sbDevW devH = (lx0, ly0, lx1, ly1) := rfl
  rw [hLBox] at hLoaderVis ⊢
  obtain ⟨hlx, hly⟩ := hLoaderVis
  have hRowDx0LeLx0 : max 0 (max 0 (leadX - 4) * sc / 120 - 1) ≤ lx0 := by
    by_cases hLead : 0 ≤ leadX
    · have hx : max 0 (leadX - 4) ≤ leadX := by omega
      have hdiv := int_mul_div_mono hx hsc
      omega
    · have hx : max 0 (leadX - 4) = 0 := by omega
      rw [hx]
      have : (0 : Int) * sc / 120 = 0 := by simp
      omega
  have hRowVis : max 0 (max 0 (leadX - 4) * sc / 120 - 1) < sbDevW := by
    have : lx1 ≤ sbDevW := Int.min_le_left _ _
    omega
  have hHasVis : WpeSidebar.hasVisibleRunningRow m viewportH = true := by
    unfold WpeSidebar.hasVisibleRunningRow
    have hNotVp : ¬(viewportH ≤ 0) := by omega
    simp only [hVis, hFresh, hNotVp, Bool.not_true, Bool.false_or, decide_false, Bool.false_eq_true, ite_false]
    rw [Array.any_eq_true]
    obtain ⟨i, hi, hEq⟩ := List.getElem_of_mem hMem
    refine ⟨i, by simpa using hi, ?_⟩
    have hGet : m.hits[i]'(by simpa using hi) = (id, r) := hEq
    rw [hGet]
    have hRange : (id ≥ 1000 && id < 4000000) = true := by simp; omega
    simp [hRange, hRow, hRun, hInter]
  obtain ⟨minX, minY, maxX, maxY, hFold, hMinX, hMinY, hMaxX, hMaxY⟩ :=
    foldl_visibleSpinnerBoundsStep_contains m viewportH sc sbDevW
      id r row hIdLo hIdHi hRow hRun hInter hRowVis m.hits.toList none hMem
  have hFoldArr : m.hits.foldl (WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW) none =
      some (minX, minY, maxX, maxY) := by
    rw [← Array.foldl_toList]
    exact hFold
  let dx0 : Int := max 0 (minX * sc / 120 - 1)
  let dy0 : Int := max 0 (minY * sc / 120 - 1)
  let dx1 : Int := min sbDevW ((maxX * sc + 119) / 120 + 1)
  let dy1 : Int := min devH ((maxY * sc + 119) / 120 + 1)
  have hDx0Le : dx0 ≤ lx0 := by
    have hMinX' : minX ≤ max 0 (leadX - 4) := hMinX
    have hdiv : minX * sc / 120 ≤ max 0 (leadX - 4) * sc / 120 := int_mul_div_mono hMinX' hsc
    have h1 : max 0 (minX * sc / 120 - 1) ≤ max 0 (max 0 (leadX - 4) * sc / 120 - 1) := by
      exact Int.max_le.mpr ⟨Int.le_max_left _ _, Int.le_trans (Int.sub_le_sub_right hdiv 1) (Int.le_max_right _ _)⟩
    exact Int.le_trans h1 hRowDx0LeLx0
  have hDy0Le : dy0 ≤ ly0 := by
    have hMinY' : minY ≤ y0 := hMinY
    have hdiv : minY * sc / 120 ≤ y0 * sc / 120 := int_mul_div_mono hMinY' hsc
    exact Int.max_le.mpr ⟨Int.le_max_left _ _, Int.le_trans (by omega) (Int.le_max_right _ _)⟩
  have hLx1Le : lx1 ≤ dx1 := by
    have hle : leadX + 18 ≤ maxX := by
      have : leadX + 22 ≤ maxX := hMaxX
      omega
    have hdiv : ((leadX + 18) * sc + 119) / 120 ≤ (maxX * sc + 119) / 120 := int_mul_ceil_mono hle hsc
    exact Int.le_min.mpr ⟨Int.min_le_left _ _, Int.le_trans (Int.min_le_right _ _) (by omega)⟩
  have hLy1Le : ly1 ≤ dy1 := by
    have hMaxY' : y1 ≤ maxY := hMaxY
    have hdiv : (y1 * sc + 119) / 120 ≤ (maxY * sc + 119) / 120 := int_mul_ceil_mono hMaxY' hsc
    exact Int.le_min.mpr ⟨Int.min_le_left _ _, Int.le_trans (Int.min_le_right _ _) (by omega)⟩
  have hDx : dx1 > dx0 := Int.lt_of_le_of_lt hDx0Le (Int.lt_of_lt_of_le hlx hLx1Le)
  have hDy : dy1 > dy0 := Int.lt_of_le_of_lt hDy0Le (Int.lt_of_lt_of_le hly hLy1Le)
  refine ⟨⟨dx0, dy0, dx1 - dx0, dy1 - dy0⟩, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · unfold WpeSidebar.visibleSpinnerDamage
    have hNotW : ¬(sbDevW ≤ 0) := by omega
    have hNotH : ¬(devH ≤ 0) := by omega
    simp only [hHasVis, hFresh, hNotW, hNotH, Bool.not_true, Bool.false_or, decide_false,
      Bool.false_eq_true, ite_false]
    change (match m.hits.foldl (WpeSidebar.visibleSpinnerBoundsStep m viewportH sc sbDevW) none with
      | none => none
      | some (minX, minY, maxX, maxY) =>
        let dx0 := max 0 (minX * sc / 120 - 1)
        let dy0 := max 0 (minY * sc / 120 - 1)
        let dx1 := min sbDevW ((maxX * sc + 119) / 120 + 1)
        let dy1 := min devH ((maxY * sc + 119) / 120 + 1)
        if dx1 > dx0 && dy1 > dy0 then some (⟨dx0, dy0, dx1 - dx0, dy1 - dy0⟩ : Rect) else none) =
      some (⟨dx0, dy0, dx1 - dx0, dy1 - dy0⟩ : Rect)
    rw [hFoldArr]
    have hCond : (dx1 > dx0 && dy1 > dy0) = true := by
      simp [hDx, hDy]
    simp [dx0, dy0, dx1, dy1, hCond]
  · exact Int.le_max_left _ _
  · exact Int.le_max_left _ _
  · dsimp; rw [Int.add_comm, Int.sub_add_cancel]; exact Int.min_le_left _ _
  · dsimp; rw [Int.add_comm, Int.sub_add_cancel]; exact Int.min_le_left _ _
  · exact hDx0Le
  · dsimp; rw [Int.add_comm, Int.sub_add_cancel]; exact hLx1Le
  · exact hDy0Le
  · dsimp; rw [Int.add_comm, Int.sub_add_cancel]; exact hLy1Le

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

/-- Positive witness: focused window + visible sidebar + onscreen running row activates
    `WpeSidebar.spinnerTimerActive` and emits a tight non-empty spinner-column damage rect. -/
theorem spinner_visible_positive_witness :
    WpeSidebar.spinnerTimerActive true true modelWithVisibleRunning 600 = true ∧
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
  · unfold WpeSidebar.spinnerTimerActive WpeSidebar.spinnerAnimationActive
    rw [hVis]
    rfl
  · obtain ⟨dmg, hDmg, _⟩ :=
      visibleSpinnerDamage_contains_loader modelWithVisibleRunning 600 120 220 600
        rfl rfl (by omega) (by omega) (by omega)
        1000 ⟨10, 80, 200, 28⟩ sampleRunningRow
        (by decide) (by omega) (by omega) rfl isRunning_sampleRunning (by decide) (by decide)
    simp [hDmg]

-- Non-vacuous positive & negative `#guard` witnesses directly over production `WpeSidebar.spinnerTimerActive`.
#guard WpeSidebar.spinnerTimerActive true true modelWithVisibleRunning 600 == true
#guard WpeSidebar.spinnerTimerActive true true modelWithOffscreenRunning 600 == false
#guard (WpeSidebar.visibleSpinnerDamage modelWithOffscreenRunning 600 120 220 600).isNone
#guard WpeSidebar.spinnerTimerActive true true modelWithCollapsedRunning 600 == false
#guard WpeSidebar.spinnerTimerActive false true modelWithVisibleRunning 600 == false
#guard WpeSidebar.spinnerTimerActive true false modelWithVisibleRunning 600 == false
#guard WpeSidebar.spinnerTimerActive true true { modelWithVisibleRunning with visible := false } 600 == false

/-- Pre-fix mutant mirroring the old `WpeShell.lean` check (`windowFocused && visible && rowMeta.any isRunningRow`):
    ignores viewport visibility and burns 12 Hz CPU even when all running rows are scrolled offscreen. -/
def unconditionalSpinnerMutant (windowFocused : Bool) (m : WpeSidebar.Model) : Bool :=
  windowFocused && m.visible && m.rowMeta.any WpeSidebar.isRunningRow

/-- Mutant refutation: on `modelWithOffscreenRunning` (`viewportH = 600`, running row at `y = 680`),
    the pre-fix unconditional predicate fires (`true`) while production `WpeSidebar.spinnerTimerActive`
    stays idle (`false`). -/
theorem mutant_unconditional_spinner_drains_when_offscreen :
    unconditionalSpinnerMutant true modelWithOffscreenRunning = true ∧
    WpeSidebar.spinnerTimerActive true true modelWithOffscreenRunning 600 = false := by
  constructor
  · unfold unconditionalSpinnerMutant
    simp only [modelWithOffscreenRunning, Bool.true_and]
    rw [Array.any_eq_true]
    exact ⟨0, by decide, isRunning_sampleRunning⟩
  · apply spinner_idle_zero_frames
    refine Or.inr (Or.inr (Or.inr (Or.inr ⟨rfl, ?_⟩)))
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

/-- Pre-fix damage mutant mirroring the old `min (r.x + r.w) (leadX + 22)` row-right clamp
    that clipped deeply nested mission loaders whose `18×18` lead container extends past `r.x + r.w`. -/
def clippedRowRightDamageMutant (r : Rect) (depth : Nat) (viewportH : Int) (scale120 : Nat)
    (sbDevW devH : Int) : Option Rect :=
  let leadX := r.x + 10 + (depth : Int) * 16
  let rawX0 := max 0 (leadX - 4)
  let rawX1 := min (r.x + r.w) (leadX + 22)
  let x0 := if rawX1 > rawX0 then rawX0 else max 0 r.x
  let x1 := if rawX1 > rawX0 then rawX1 else r.x + r.w
  let y0 := max 0 r.y
  let y1 := min viewportH (r.y + r.h)
  let sc : Int := max 1 scale120
  let dx0 := max 0 (x0 * sc / 120 - 1)
  let dy0 := max 0 (y0 * sc / 120 - 1)
  let dx1 := min sbDevW ((x1 * sc + 119) / 120 + 1)
  let dy1 := min devH ((y1 * sc + 119) / 120 + 1)
  if dx1 > dx0 && dy1 > dy0 then some ⟨dx0, dy0, dx1 - dx0, dy1 - dy0⟩ else none

private def sampleDeepRunningRow : WpeSidebar.RowMeta :=
  { rid := "m:deep", kind := "mission", target := "m:deep", title := "Deep", status := "running", depth := 8, expandable := false }

private def modelWithDeepRunning : WpeSidebar.Model :=
  { rowMeta := #[sampleDeepRunningRow]
    hits := #[(1000, ⟨6, 80, 148, 30⟩)]
    hitsStale := false
    visible := true }

private theorem isRunning_sampleDeepRunning : WpeSidebar.isRunningRow sampleDeepRunningRow = true := by
  decide

/-- Two-sided mutant refutation on `depth = 8, r = ⟨6, 80, 148, 30⟩, scale120 = 192, sbDevW = 256`:
    the old `min (r.x + r.w) (leadX + 22)` formula clips `dx1` to `248 < 256` (dropping 8 device px
    of the `[230, 256)` loader), while production `WpeSidebar.visibleSpinnerDamage` contains the full
    clipped device loader box `(230, 128, 256, 176)`. -/
theorem mutant_row_width_clip_drops_deep_loader :
    let r : Rect := ⟨6, 80, 148, 30⟩
    let (lx0, ly0, lx1, ly1) := WpeSidebar.clippedLoaderBox r 8 600 192 256 960
    (∃ dmgMut, clippedRowRightDamageMutant r 8 600 192 256 960 = some dmgMut ∧
      dmgMut.x + dmgMut.w < lx1) ∧
    (∃ dmgFix, WpeSidebar.visibleSpinnerDamage modelWithDeepRunning 600 192 256 960 = some dmgFix ∧
      dmgFix.x ≤ lx0 ∧ lx1 ≤ dmgFix.x + dmgFix.w ∧
      dmgFix.y ≤ ly0 ∧ ly1 ≤ dmgFix.y + dmgFix.h) := by
  constructor
  · exact ⟨⟨223, 127, 25, 50⟩, by decide, by decide⟩
  · obtain ⟨dmgFix, hDmg, _, _, _, _, hx0, hx1, hy0, hy1⟩ :=
      visibleSpinnerDamage_contains_loader modelWithDeepRunning 600 192 256 960
        rfl rfl (by omega) (by omega) (by omega)
        1000 ⟨6, 80, 148, 30⟩ sampleDeepRunningRow
        (by decide) (by omega) (by omega) rfl isRunning_sampleDeepRunning (by decide) (by decide)
    exact ⟨dmgFix, hDmg, hx0, hx1, hy0, hy1⟩

end SpinnerViewportGate

section ViewportTailPrefixAssembly

/-- Abstract transcript turn box with a monotonic sequence number and rendered pixel height. -/
structure TranscriptTurn where
  seq : Nat
  height : Int
  deriving Repr, BEq, DecidableEq

/-- Alias for abstract transcript turn boxes in 2-stage list assembly + scroll compensation. -/
abbrev TurnBox := TranscriptTurn

/-- Strictly increasing turn sequence numbers (`a.seq < b.seq` for every adjacent pair). -/
def StrictMonoSeq : List TurnBox → Prop
  | [] => True
  | [_] => True
  | a :: b :: rest => a.seq < b.seq ∧ StrictMonoSeq (b :: rest)

/-- Total vertical height of a list of transcript turns. -/
def turnsHeight (xs : List TurnBox) : Int :=
  xs.foldl (fun acc t => acc + t.height) 0

/-- Scroll compensation after prepending Stage-B turns: shifts `scrollTop` by the measured
    content-height delta `turnsHeight after - turnsHeight before`. -/
def compensatePrependScroll (scrollTop : Int) (before after : List TurnBox) : Int :=
  scrollTop + (turnsHeight after - turnsHeight before)

private theorem turnsHeight_foldl_shift (xs : List TurnBox) (init : Int) :
    xs.foldl (fun acc t => acc + t.height) init = init + xs.foldl (fun acc t => acc + t.height) 0 := by
  induction xs generalizing init with
  | nil => simp
  | cons x rest ih =>
    simp only [List.foldl_cons, Int.zero_add]
    rw [ih (init + x.height), ih x.height]
    omega

/-- `turnsHeight` is additive over list concatenation (`turnsHeight (xs ++ ys) = turnsHeight xs + turnsHeight ys`). -/
theorem turnsHeight_append (xs ys : List TurnBox) :
    turnsHeight (xs ++ ys) = turnsHeight xs + turnsHeight ys := by
  unfold turnsHeight
  rw [List.foldl_append, turnsHeight_foldl_shift]

/-- Idempotent Stage-B prefix merge: prepends only turns from `spine` whose `seq` strictly precedes
    the earliest turn already mounted in `current`. -/
def mergeSpinePrefix (spine current : List TurnBox) : List TurnBox :=
  match current with
  | [] => spine
  | hd :: _ => spine.filter (fun t => decide (t.seq < hd.seq)) ++ current

private theorem strictMonoSeq_head_lt_mem :
    ∀ {a : TurnBox} {xs : List TurnBox},
      StrictMonoSeq (a :: xs) → ∀ b ∈ xs, a.seq < b.seq
  | _, [], _, _, h => nomatch h
  | a, b :: rest, ⟨hab, hrest⟩, x, hx => by
    simp only [List.mem_cons] at hx
    rcases hx with rfl | hx'
    · exact hab
    · exact Nat.lt_trans hab (strictMonoSeq_head_lt_mem hrest x hx')

private theorem strictMonoSeq_append_lt :
    ∀ {xs ys : List TurnBox},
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
    ∀ (k : Nat) (xs : List TurnBox), StrictMonoSeq xs → StrictMonoSeq (xs.take k)
  | 0, _, _ => trivial
  | _ + 1, [], _ => trivial
  | _ + 1, [_], _ => by simp [StrictMonoSeq]
  | k + 1, a :: b :: rest, ⟨hab, hrest⟩ => by
    cases k with
    | zero => simp [StrictMonoSeq]
    | succ k' =>
      exact ⟨hab, strictMonoSeq_take (k' + 1) (b :: rest) hrest⟩

private theorem strictMonoSeq_drop :
    ∀ (k : Nat) (xs : List TurnBox), StrictMonoSeq xs → StrictMonoSeq (xs.drop k)
  | 0, _, h => h
  | _ + 1, [], _ => trivial
  | _ + 1, [_], _ => by simp [StrictMonoSeq]
  | k + 1, _ :: b :: rest, ⟨_, hrest⟩ => strictMonoSeq_drop k (b :: rest) hrest

/-- When every turn in `spine` has strictly smaller `seq` than the head of `tail`,
    `mergeSpinePrefix spine tail = spine ++ tail`. -/
theorem mergeSpinePrefix_eq_append (spine tail : List TurnBox)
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
theorem mergeSpinePrefix_idempotent (spine current : List TurnBox)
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

/-- Two-stage viewport-tail-first abstract list assembly + scroll compensation theorem:
    given a strictly sequence-monotone transcript `fullTurns` split at `splitIdx` into
    Stage-A `tail = fullTurns.drop splitIdx` and Stage-B `spine = fullTurns.take splitIdx`,
    with `tailHeight := turnsHeight tail`, `merged := mergeSpinePrefix spine tail`, and
    `compensatedScroll := compensatePrependScroll scrollTop tail merged`:
    1. Turn-order equivalence: `merged = fullTurns`.
    2. Idempotence: re-applying `mergeSpinePrefix spine` after Stage-B hydration is a no-op.
    3. Exact height-linked scroll shift: `compensatedScroll = scrollTop + turnsHeight spine`.
    4. Bottom-scroll-anchor invariance:
       `turnsHeight merged - (compensatedScroll + viewportH) = tailHeight - (scrollTop + viewportH)`. -/
theorem viewport_tail_prefix_consistent
    (fullTurns : List TurnBox) (splitIdx : Nat)
    (hMono : StrictMonoSeq fullTurns)
    (scrollTop viewportH : Int) :
    let spine := fullTurns.take splitIdx
    let tail := fullTurns.drop splitIdx
    let tailHeight := turnsHeight tail
    let merged := mergeSpinePrefix spine tail
    let compensatedScroll := compensatePrependScroll scrollTop tail merged
    merged = fullTurns ∧
    mergeSpinePrefix spine merged = merged ∧
    compensatedScroll = scrollTop + turnsHeight spine ∧
    turnsHeight merged - (compensatedScroll + viewportH) = tailHeight - (scrollTop + viewportH) := by
  dsimp only
  have hSplit : fullTurns.take splitIdx ++ fullTurns.drop splitIdx = fullTurns :=
    List.take_append_drop splitIdx fullTurns
  have hSpineMono : StrictMonoSeq (fullTurns.take splitIdx) :=
    strictMonoSeq_take splitIdx fullTurns hMono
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
  have hHeights :
      turnsHeight (mergeSpinePrefix (fullTurns.take splitIdx) (fullTurns.drop splitIdx)) =
      turnsHeight (fullTurns.take splitIdx) + turnsHeight (fullTurns.drop splitIdx) := by
    rw [mergeSpinePrefix_eq_append _ _ hLt, turnsHeight_append]
  refine ⟨hMerge, hIdem, ?_, ?_⟩
  · unfold compensatePrependScroll
    rw [hHeights]
    omega
  · unfold compensatePrependScroll
    omega

/-- Derived `StrictMonoSeq` corollary: splitting a strictly sequence-monotone transcript preserves
    monotonicity on Stage-B `spine`, Stage-A `tail`, and their merged result. -/
theorem viewport_tail_split_strictMono
    (fullTurns : List TurnBox) (splitIdx : Nat)
    (hMono : StrictMonoSeq fullTurns) :
    StrictMonoSeq (fullTurns.take splitIdx) ∧
    StrictMonoSeq (fullTurns.drop splitIdx) ∧
    StrictMonoSeq (mergeSpinePrefix (fullTurns.take splitIdx) (fullTurns.drop splitIdx)) := by
  have hCore := viewport_tail_prefix_consistent fullTurns splitIdx hMono 0 0
  refine ⟨strictMonoSeq_take splitIdx fullTurns hMono,
          strictMonoSeq_drop splitIdx fullTurns hMono, ?_⟩
  rw [hCore.1]
  exact hMono

/-- Positive witness for abstract 2-stage viewport-tail-first assembly + `turnsHeight`-linked
    scroll compensation. -/
theorem viewport_tail_positive_witness :
    let fullTurns : List TurnBox :=
      [⟨1, 140⟩, ⟨2, 180⟩, ⟨3, 240⟩, ⟨4, 260⟩]
    let spine := fullTurns.take 2
    let tail := fullTurns.drop 2
    let merged := mergeSpinePrefix spine tail
    let compensatedScroll := compensatePrependScroll 60 tail merged
    merged = fullTurns ∧
    mergeSpinePrefix spine merged = fullTurns ∧
    compensatedScroll = 380 ∧
    turnsHeight merged - (compensatedScroll + 400) = turnsHeight tail - (60 + 400) := by
  decide

/-- Mutant refutation: omitting `compensatePrependScroll` when prepending Stage-B older turns
    with `turnsHeight spine > 0` shifts the viewport away from its bottom scroll anchor. -/
theorem mutant_uncompensated_prepend_jumps_scroll
    (spine tail : List TurnBox) (scrollTop viewportH : Int)
    (hPos : 0 < turnsHeight spine) :
    turnsHeight (spine ++ tail) - (scrollTop + viewportH) ≠
      turnsHeight tail - (scrollTop + viewportH) := by
  rw [turnsHeight_append]
  omega

end ViewportTailPrefixAssembly

end OrbDesktop.Spec
