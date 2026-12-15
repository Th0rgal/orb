import OrbDesktop.WpeShell
/-!
# OrbDesktop.Spec.WpeSelectionScroll — Selection Autoscroll, Overlay Clipping & WPE Grab Conservation

Formal contracts and replay checks for the three invariants governing prose selection and scrolling
in `/btw` and the main transcript (`orb/src/selectionAutoscroll.ts`, `orb/src/mission/pinnedScroll.ts`,
and `OrbDesktop/WpeShell.lean`):

1. **Overlay-clipped visible bounds & monotonic edge-autoscroll**: a floating composer overlay
   (`.btw-composer-dock` / `.dock`) at `dockTop` clips the unobscured selection viewport to
   `[top, min bottom dockTop]` and yields strictly positive downward autoscroll velocity (`> 0`)
   when the drag cursor enters the dock band, rather than escaping to post-scroller sibling DOM nodes.
2. **Selection-locked scroll ownership**: while `selectingText = true`, external layout/stream
   growth leaves `scrollTop` invariant, whereas reader-driven upward autoscroll transitions
   `pinned : true → false` without snapping back to `maxTop`.
3. **WPE grab & button-release conservation**: `webButtonsToReleaseOnLeave` emits button-release
   for held web-pane grabs (`grab = some false`) and never leaks sidebar grabs (`grab = some true`),
   while `hoverReplayAt?` replays pane-local coordinates during both idle hover and active primary
   web selection drags (`0x110`).
-/
namespace OrbDesktop.Spec.WpeSelectionScroll

open LeanUI OrbDesktop.WpeShell

/-- Unobscured vertical selection bounds `(top, bottom)` matching `computeVisibleSelectionBounds`. -/
def visibleSelectionRange (scrollerTop scrollerBottom : Int) (dockTop? : Option Int) : Int × Int :=
  let bottom :=
    match dockTop? with
    | some dt => if dt > scrollerTop + 48 then min scrollerBottom dt else scrollerBottom
    | none => scrollerBottom
  (scrollerTop, bottom)

/-- Signed per-frame autoscroll delta matching `computeAutoscrollDelta`. -/
def autoscrollDelta (pointerY top bottom zone maxStep : Int) : Int :=
  if bottom ≤ top + 16 || zone ≤ 0 then 0
  else if pointerY < top + zone then
    let depth := min (zone * 3) ((top + zone) - pointerY)
    -max 2 (min maxStep ((depth * 10 + zone / 2) / zone))
  else if pointerY > bottom - zone then
    let depth := min (zone * 3) (pointerY - (bottom - zone))
    max 2 (min maxStep ((depth * 10 + zone / 2) / zone))
  else 0

/-- Clamped hit-test Y coordinate inside the unobscured prose viewport `[top + 4, bottom - 6]`. -/
def clampSelectionY (y top bottom : Int) : Int :=
  let minY := min bottom (top + 4)
  let maxY := max minY (bottom - 6)
  max minY (min maxY y)

/-- Scroll-owner transition under optional active text selection (`pinnedScroll.ts`). -/
structure SelectionScrollState where
  pinned : Bool
  top : Nat
  deriving DecidableEq, Repr

/-- Layout/stream resize (`settle` / `restore` / `scrollIfPinned`): frozen while `selectingText`. -/
def onLayoutWhileSelecting (s : SelectionScrollState) (selectingText : Bool)
    (newHeight client : Nat) : SelectionScrollState :=
  if selectingText then s
  else if s.pinned then { pinned := true, top := newHeight - client }
  else s

/-- Scroll event (`onScroll`) with `selectingText` treated as reader intent and bottom-snap suppressed. -/
def onScrollWhileSelecting (s : SelectionScrollState) (intent selectingText : Bool)
    (height client newTop nearPx : Nat) : SelectionScrollState :=
  let maxT := height - client
  let t := min newTop maxT
  let readerIntent := intent || selectingText
  let nextPinned :=
    if readerIntent then
      if t < s.top then false
      else if maxT - t < nearPx then true
      else s.pinned
    else s.pinned
  let snappedTop :=
    if nextPinned && !selectingText && maxT - t > 0 then maxT else t
  { pinned := nextPinned, top := snappedTop }

/-- Dragging into a floating composer dock (`pointerY >= dockTop`) clamps selection hit-testing
    strictly above `dockTop` (never escaping into `.btw-composer-dock`) and produces positive
    downward autoscroll (`> 0`). -/
theorem dock_overlay_clamps_selection_and_autoscrolls_down
    (scrollerTop scrollerBottom dockTop pointerY : Int)
    (hdock : scrollerTop + 120 ≤ dockTop)
    (hfit : dockTop ≤ scrollerBottom)
    (hptr : dockTop ≤ pointerY) :
    let (vTop, vBot) := visibleSelectionRange scrollerTop scrollerBottom (some dockTop)
    clampSelectionY pointerY vTop vBot < dockTop ∧
      autoscrollDelta pointerY vTop vBot 36 18 > 0 := by
  dsimp [visibleSelectionRange, clampSelectionY, autoscrollDelta]
  have hgt48 : (dockTop > scrollerTop + 48) = true := by
    simp [gt_iff_lt]
    omega
  have hmin : min scrollerBottom dockTop = dockTop := by
    omega
  rw [hgt48]
  simp [hmin]
  constructor
  · omega
  · split
    · omega
    · split
      · omega
      · have h2 : (pointerY > dockTop - 36) = true := by
          simp [gt_iff_lt]
          omega
        rw [h2]
        simp
        omega

/-- Pre-fix mutant without dock clipping (`dockTop? := none`): dragging to `y = 1510` inside a
    `[0, 1573]` scroller covered by a dock at `1463` produces `0` autoscroll when `y <= 1537` and
    allows hit-testing inside `[1463, 1573]` (the sibling `.btw-composer-dock`). -/
theorem mutant_unclipped_dock_escapes_into_composer_band :
    let (vTop, vBot) := visibleSelectionRange 0 1573 none
    clampSelectionY 1510 vTop vBot ≥ 1463 ∧
      autoscrollDelta 1510 vTop vBot 36 18 = 0 := by
  decide

/-- Live streaming growth during an active selection drag leaves `scrollTop` strictly unchanged. -/
theorem streaming_growth_preserves_scrollTop_during_selection
    (s : SelectionScrollState) (newHeight client : Nat) :
    (onLayoutWhileSelecting s true newHeight client).top = s.top := by
  rfl

/-- Upward autoscroll from a pinned bottom (`top = 600 → 590`, within `nearPx = 24`) while
    `selectingText = true` unpins immediately and never snaps `top` back to `600`. -/
theorem upward_selection_autoscroll_unpins_without_bottom_snap :
    onScrollWhileSelecting { pinned := true, top := 600 } false true 1000 400 590 24 =
      { pinned := false, top := 590 } := by
  decide

/-- Pre-fix `onScroll` mutant (`selectingText` excluded from `readerIntent` and bottom-snap guard):
    an `10 px` upward selection autoscroll from `600 → 590` (`gap = 10 < 24`) stays `pinned = true`
    and yanks `scrollTop` right back to `600`! -/
theorem mutant_unprotected_onScroll_snaps_upward_selection_back_to_bottom :
    onScrollWhileSelecting { pinned := true, top := 600 } false false 1000 400 590 24 =
      { pinned := true, top := 600 } := by
  decide

-- Executable replay guards on `OrbDesktop.WpeShell.App` (`hoverReplayAt?` & `webButtonsToReleaseOnLeave`).
private unsafe def runWpeShellGuards : IO Bool := do
  let sb ← IO.mkRef ({} : OrbDesktop.WpeSidebar.Model)
  let sc ← IO.mkRef ({} : OrbDesktop.EmbeddedSidebarCache)
  let pal ← IO.mkRef ({} : OrbDesktop.WpePalette.Model)
  let base : App := {
    wv := ⟨0⟩, sidebar := sb, sidebarCache := sc, palette := pal,
    pointer := (500, 300), pointerInside := true
  }
  -- 1. Idle hover over web pane (`x = 500 >= sbWi = 352`) replays `(148, 300)`.
  let okIdle := hoverReplayAt? base 352 false == some (148, 300)
  -- 2. Active primary selection drag on web pane (`grab = some false, buttons = [0x110]`) ALSO replays!
  let webDrag : App := { base with grab := some false, buttons := [0x110] }
  let okWebDrag := hoverReplayAt? webDrag 352 false == some (148, 300)
  -- 3. Sidebar grab (`grab = some true`) never replays to web pane and never releases to WebView.
  let sbDrag : App := { base with grab := some true, buttons := [0x110] }
  let okSbNoReplay := (hoverReplayAt? sbDrag 352 false).isNone
  let okReleaseWeb := webButtonsToReleaseOnLeave webDrag == [0x110]
  let okReleaseSb := (webButtonsToReleaseOnLeave sbDrag).isEmpty
  return okIdle && okWebDrag && okSbNoReplay && okReleaseWeb && okReleaseSb

@[implemented_by runWpeShellGuards]
private opaque checkWpeShellGuards : IO Bool

#eval do
  let ok ← checkWpeShellGuards
  if !ok then throw (IO.userError "WpeShell selection/hover/leave guards failed")

end OrbDesktop.Spec.WpeSelectionScroll
