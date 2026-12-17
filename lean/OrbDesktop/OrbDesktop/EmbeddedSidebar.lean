import OrbDesktop.Chrome
import Orb.ProjectAppearance
import LeanUI.Runtime

namespace OrbDesktop
open LeanUI
open LeanUI.Widgets

/-- Reserved hit-region ID for the embedded palette modal card bounds (used for outside-click dismissal). -/
def paletteCardHitId : Nat := 900000

/-- Display-only palette item (canonical ranking lives in `orb-locald`). -/
structure PaletteRow where
  widgetId : Nat
  itemId   : String
  kind     : String
  title    : String
  subtitle : String
  status   : String
  shortcut : String
  color    : String := ""
  deriving Repr, Inhabited, BEq

/-- Palette paint request for the native Search / Quick-Jump overlay. -/
structure PaletteRequest where
  width       : Nat
  height      : Nat
  scale       : Nat
  light       : Bool
  selectedIdx : Nat
  query       : String
  items       : List PaletteRow
  selectedAll : Bool := false
  preedit     : String := ""
  imeCaret    : ImeCaret := {}
  deriving Repr, Inhabited, BEq

private def paletteIconName (row : PaletteRow) : String :=
  match row.kind, row.itemId with
  | "mission", _ => "mission"
  | "project", _ => "project-folder"
  | "settings", "settings:notifications" => "s:notifs"
  | "settings", rid => if rid.startsWith "settings:" then "s:" ++ (rid.drop 9).toString else "nav:settings"
  | _, "nav:new-agent" => "nav:new"
  | _, "nav:providers" => "nav:inference"
  | _, "nav:cloud-agent" => "nav:cloud"
  | "nav", rid => rid
  | _, _ => "search"

/-- Resolve the icon color for a palette item, applying project appearance colors when present. -/
def paletteIconColor (pal : Palette) (row : PaletteRow) (light : Bool := false) : Color :=
  if row.kind == "mission" then
    match liveBadgeKind row.status with
    | "loader" => pal.accent
    | "alert" => pal.warning
    | "check" => pal.success
    | _ => pal.textMuted
  else if row.kind == "project" then
    match Orb.ProjectAppearance.rgbForTheme? light row.color with
    | some rgb => (rgb * 256 + 255).toUInt32
    | none => pal.textSecondary
  else pal.textMuted

def PaletteRequest.preeditParts (req : PaletteRequest) : String × String :=
  let offset := req.imeCaret.offset req.preedit
  (String.ofList (req.preedit.toList.take offset), String.ofList (req.preedit.toList.drop offset))

/-- Build the native LeanUI Search / Quick-Jump Palette overlay widget tree for `req`. -/
def buildPaletteChrome (req : PaletteRequest) : Theme × WidgetNode :=
  let theme := if req.light then orbLightTheme else orbDarkTheme
  let pal := theme.palette
  let vpW : SubPx := pxToSub (max 1 req.width)
  let vpH : SubPx := pxToSub (max 1 req.height)
  let cardW : SubPx := min (pxToSub 560) (if req.width > 48 then pxToSub (req.width - 48) else vpW)
  let innerW : SubPx := if cardW > pxToSub 16 then cardW - pxToSub 16 else cardW
  let topPad : SubPx := min (pxToSub 84) (vpH / 7)
  let availListPx : Nat := req.height - 210
  let maxVisible : Nat := max 1 (min 10 (availListPx / 44))
  let clampedSel : Nat :=
    if req.items.isEmpty then 0 else min req.selectedIdx (req.items.length - 1)
  let scrollStart : Nat :=
    if clampedSel >= maxVisible then clampedSel + 1 - maxVisible else 0
  let visibleItems := (req.items.drop scrollStart).take maxVisible

  let small := Theme.mutedText theme
  let faintSmall : TextStyle := { small with color := pal.textFaint }
  let queryW : SubPx := if innerW > pxToSub 90 then innerW - pxToSub 90 else pxToSub 40
  let queryStyle : TextStyle := {
    (chromeText theme (if req.query.isEmpty then pal.textMuted else pal.textPrimary)) with
    sizeSub := pxToSub 14, lineHeightSub := pxToSub 20
  }
  let caret : WidgetNode :=
    WidgetNode.rrect
      (BoxStyle.row 0 |>.withFixedSize (pxToSub 2) (pxToSub 16))
      pal.textPrimary (CornerRadii.uniform (pxToSub 1)) BorderStyle.none []
  let preeditStyle : TextStyle := { queryStyle with color := pal.accent, underline := true }
  let queryContent : List WidgetNode :=
    if req.query.isEmpty && req.preedit.isEmpty then
      [caret, chromeLabel (pxToSub 20) [overlaySynthRun queryStyle "Search missions, projects, or commands…"]]
    else if req.selectedAll && req.preedit.isEmpty then
      [WidgetNode.rrect
        (BoxStyle.row 0 |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 2) 0))
        pal.accentMuted (CornerRadii.uniform (pxToSub 3)) BorderStyle.none
        [chromeLabel (pxToSub 20) [overlaySynthRun queryStyle req.query]]]
    else
      let baseRuns := if req.query.isEmpty || req.selectedAll then [] else [overlaySynthRun queryStyle req.query]
      let (before, after) := req.preeditParts
      let preRuns := fun (text : String) => if text.isEmpty then [] else [overlaySynthRun preeditStyle text]
      let label := fun runs => if List.isEmpty runs then [] else [chromeLabel (pxToSub 20) runs]
      label (baseRuns ++ preRuns before) ++ (if req.imeCaret.hidden then [] else [caret]) ++ label (preRuns after)
  let queryBox : WidgetNode :=
    WidgetNode.box
      { (BoxStyle.row (pxToSub 2) |>.withAlign .center |>.withFixedSize queryW (pxToSub 24)) with clip := true }
      queryContent
  let escBadge : WidgetNode :=
    WidgetNode.rrect
      (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 34) (pxToSub 22))
      pal.surface (CornerRadii.uniform theme.radiusSm)
      (BorderStyle.uniform theme.borderWidth pal.borderSubtle)
      [chromeLabel small.lineHeightSub [overlaySynthRun faintSmall "Esc"]]
  let searchBar : WidgetNode :=
    WidgetNode.box
      (BoxStyle.row (pxToSub 10)
        |>.withAlign .center
        |>.withPadding (Edges.xy (pxToSub 14) 0)
        |>.withFixedSize cardW (pxToSub 46))
      [chromeIcon "search" pal.textMuted 15, queryBox, escBadge]

  let divider : WidgetNode :=
    WidgetNode.box (BoxStyle.row 0 |>.withFixedSize cardW (pxToSub 1) |>.withBg pal.borderSubtle) []

  let rowH : SubPx := pxToSub 42
  let listNodes : List WidgetNode :=
    if visibleItems.isEmpty then
      let emptyMsg :=
        if req.query.isEmpty then "Type to search missions, projects, or pages"
        else s!"No matches for \"{req.query}\""
      [WidgetNode.box
        (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize innerW (pxToSub 68))
        [chromeLabel (pxToSub 18) [overlaySynthRun (chromeText theme pal.textMuted) emptyMsg]]]
    else
      visibleItems.mapIdx fun i row =>
        let isSelected := scrollStart + i == clampedSel
        let rowBg := if isSelected then pal.rowActive else 0x00000000
        let hasShortcut := !row.shortcut.isEmpty
        let badgeW : SubPx := if hasShortcut then pxToSub 50 else if isSelected then pxToSub 22 else 0
        let textW : SubPx := if innerW > pxToSub 48 + badgeW then innerW - pxToSub 48 - badgeW else pxToSub 40
        let titleStyle : TextStyle := {
          (chromeText theme (if isSelected then pal.textStrong else pal.textPrimary)) with
          weight := if isSelected then 500 else 400, lineHeightSub := pxToSub 18
        }
        let titleNode : WidgetNode :=
          WidgetNode.text
            { (BoxStyle.row 0 |>.withFixedSize textW (pxToSub 18)) with clip := true }
            (pxToSub 18) [overlaySynthRun titleStyle row.title]
        let textChildren : List WidgetNode :=
          if row.subtitle.isEmpty then [titleNode]
          else
            let subNode : WidgetNode :=
              WidgetNode.text
                { (BoxStyle.row 0 |>.withFixedSize textW (pxToSub 15)) with clip := true }
                (pxToSub 15) [overlaySynthRun small row.subtitle]
            [titleNode, subNode]
        let textCol : WidgetNode :=
          WidgetNode.box
            (BoxStyle.col (pxToSub 1) |>.withJustify .center |>.withFixedSize textW (if row.subtitle.isEmpty then pxToSub 20 else pxToSub 34))
            textChildren
        let trailing : List WidgetNode :=
          if hasShortcut then
            [WidgetNode.rrect
              (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 42) (pxToSub 20))
              pal.surface (CornerRadii.uniform theme.radiusSm)
              (BorderStyle.uniform theme.borderWidth pal.borderSubtle)
              [chromeLabel small.lineHeightSub [overlaySynthRun faintSmall row.shortcut]]]
          else if isSelected then
            [chromeLabel small.lineHeightSub [overlaySynthRun faintSmall "↵"]]
          else []
        WidgetNode.focusable row.widgetId <|
          WidgetNode.rrect
            (BoxStyle.row (pxToSub 10)
              |>.withAlign .center
              |>.withPadding (Edges.xy (pxToSub 10) 0)
              |>.withFixedSize innerW rowH)
            rowBg (CornerRadii.uniform (pxToSub 6)) BorderStyle.none
            ([chromeIcon (paletteIconName row) (paletteIconColor pal row req.light) 15, textCol] ++ trailing)
            (some row.widgetId)

  let listContentH : SubPx :=
    if visibleItems.isEmpty then pxToSub 68
    else visibleItems.length * rowH + (visibleItems.length - 1) * pxToSub 2
  let listBox : WidgetNode :=
    WidgetNode.box
      (BoxStyle.col (pxToSub 2)
        |>.withPadding (Edges.xy (pxToSub 8) (pxToSub 6))
        |>.withFixedSize cardW (listContentH + pxToSub 12))
      listNodes

  let countLabel :=
    if req.items.isEmpty then ""
    else if req.items.length == 1 then "1 result"
    else s!"{req.items.length} results"
  let footer : WidgetNode :=
    WidgetNode.rrect
      (BoxStyle.row 0
        |>.withAlign .center
        |>.withJustify .spaceBetween
        |>.withPadding (Edges.xy (pxToSub 14) 0)
        |>.withFixedSize cardW (pxToSub 28))
      0x00000000 CornerRadii.zero
      { widths := Edges.trbl theme.borderWidth 0 0 0, color := pal.borderSubtle }
      [chromeLabel small.lineHeightSub [overlaySynthRun faintSmall "↑↓ Navigate   ↵ Open   Esc Close"],
       chromeLabel small.lineHeightSub [overlaySynthRun faintSmall countLabel]]

  let cardH : SubPx := pxToSub 46 + pxToSub 1 + listContentH + pxToSub 12 + pxToSub 28 + pxToSub 2
  let sh : ShadowStyle := {
    offsetX := 0, offsetY := Int.ofNat (pxToSub 10), blur := pxToSub 24, spread := 0, color := pal.shadowColor
  }
  let cardBg : Color := if req.light then 0xF6F6F4E2 else 0x1E1E1ED8
  let card : WidgetNode :=
    WidgetNode.box
      (BoxStyle.col 0
        |>.withFixedSize cardW cardH
        |>.withBg cardBg
        |>.withRadius theme.radiusLg
        |>.withBorder theme.borderWidth pal.border
        |>.withShadow sh)
      [searchBar, divider, listBox, footer]
      (some paletteCardHitId)
  let scrim : WidgetNode :=
    WidgetNode.box
      (BoxStyle.col 0
        |>.withAlign .center
        |>.withPadding (Edges.trbl topPad 0 0 0)
        |>.withFixedSize vpW vpH
        |>.withBg (if req.light then 0x00000024 else 0x00000048))
      [card]
  (theme, scrim)

/-- Display-only columns. `WpeSidebar` keeps the original row identities and RPC targets. -/
private def projectedRow (isLight : Bool) (line : String) : Option (ChromeSidebarRow × Bool) := do
  let [index, rid, kind, title, depth, status, shortcut, badge, selected, expanded, color] := line.splitOn "\t" | none
  let (key, role) := match rid, kind with
    | "nav:new-agent", _ => ("nav:new", kind)
    | "nav:providers", _ => ("nav:inference", kind)
    | "nav:cloud-agent", _ => ("nav:cloud", kind)
    | "nav:settings-back", _ => ("s:back", kind)
    | "settings:notifications", _ => ("s:notifs", "nav")
    | _, "settings-section" => ("s:" ++ (rid.drop 9).toString, "nav")
    | _, "project" => ("project:" ++ (rid.drop 5).toString, kind)
    | _, "archive" => ("section:archives", "section")
    | _, "note" => (rid, "empty")
    | _, _ => (rid, kind)
  let row : ChromeSidebarRow := {
    widgetId := ← index.toNat?, rowId := key, kind := role, title, depth := depth.toNat?.getD 0
    status, shortcut, badge := badge.toNat?.getD 0, selected := selected == "1"
    iconColor := (Orb.ProjectAppearance.rgbForTheme? isLight color).map fun rgb => (rgb * 256 + 255).toUInt32 }
  return (row, expanded == "1")

private partial def scrollLimit (box : ComputedBox) : Nat :=
  if box.id == some rosterViewportId then (box.scrollLimitXY.map Prod.snd).getD 0
  else box.children.foldl (fun n b => max n (scrollLimit b)) 0

/-- How long the auto-hide sidebar scrollbar stays fully visible after the last scroll. -/
def scrollbarHoldMs : Nat := 600
/-- Length of the fade-out that follows the hold. -/
def scrollbarFadeMs : Nat := 180
/-- Frame pitch requested from the host while the thumb is fading. -/
def scrollbarFadeFrameMs : Nat := 16

/-- Auto-hide overlay scrollbar policy (macOS/Cursor style): hidden until the roster scrolls,
    fully visible for `scrollbarHoldMs` after the last movement, then a linear fade.
    Returns `(opacity 0..255, ms until the host must paint again; 0 = idle)`. -/
def scrollbarFade (sinceScrollMs : Option Nat) : Nat × Nat :=
  match sinceScrollMs with
  | none => (0, 0)
  | some t =>
    if t < scrollbarHoldMs then (255, scrollbarHoldMs - t)
    else if t < scrollbarHoldMs + scrollbarFadeMs then
      (255 * (scrollbarHoldMs + scrollbarFadeMs - t) / scrollbarFadeMs, scrollbarFadeFrameMs)
    else (0, 0)

/-- Set the roster viewport's scroll offset and thumb opacity without rebuilding its rows.
    Rows are focusable leaves of the roster, so the walk stops at them. -/
partial def withRosterScroll (offsetY : SubPx) (opacity : Nat) : WidgetNode → WidgetNode
  | node@(.mk id focusable hit style payload children) =>
    if id == some rosterViewportId then
      match payload with
      | .scrollClip sc =>
        .mk id focusable hit style
          (.scrollClip { sc with offsetY, showScrollbar := opacity > 0, scrollbarOpacity := opacity }) children
      | _ => node
    else if focusable then node
    else .mk id focusable hit style payload (children.map (withRosterScroll offsetY opacity))

/-- Shaping function supplied by the host binary (HarfBuzz/FreeType in production). -/
abbrev ShapeFn := Text.GlyphAtlasCache → Nat → WidgetNode → IO (Text.GlyphAtlasCache × WidgetNode)

/-- Shaped rows from the previous frame keyed by widget id, with the unshaped source they came from. -/
abbrev RowShapeMemo := Std.HashMap WidgetId (WidgetNode × WidgetNode)

/-- Shape `node`, reusing a previous frame's shaped row whenever its unshaped subtree is
    structurally identical (`BEq`). Only focusable rows are memoized; container shells above
    them are shaped without children and reassembled. Every row visited is written to the new
    memo, so rows that disappear are dropped. Counts `(reused, reshaped)` rows. -/
partial def shapeWithRowMemo (shape : ShapeFn) (old : RowShapeMemo) (sc : Nat) :
    WidgetNode → StateT (Text.GlyphAtlasCache × RowShapeMemo × Nat × Nat) IO WidgetNode
  | node@(.mk id focusable hit style payload children) => do
    if focusable then
      if let some wid := id then
        if let some (src, shaped) := old.get? wid then
          if src == node then
            modify fun (ac, memo, hits, misses) => (ac, memo.insert wid (src, shaped), hits + 1, misses)
            return shaped
        let (ac, memo, hits, misses) ← get
        let (ac', shaped) ← shape ac sc node
        set (ac', memo.insert wid (node, shaped), hits, misses + 1)
        return shaped
    let (ac, memo, hits, misses) ← get
    let (ac', shell) ← shape ac sc (.mk id focusable hit style payload [])
    set (ac', memo, hits, misses)
    let kids ← children.mapM (shapeWithRowMemo shape old sc)
    match shell with
    | .mk i f h st p _ => return .mk i f h st p kids

/-- One prepared sidebar frame: scene and hit regions ready for `WpeShell` / Vulkan composition. -/
structure SidebarFrame where
  theme : Theme
  scene : SceneOutput
  hitPayload : String
  devW : Nat
  devH : Nat
  wlDisplay : USize
  wlSurface : USize
  deriving Inhabited

/-- Frame-to-frame state of the native sidebar renderer (`--leanui-wpe`). Scroll-only and
    spinner-phase frames reuse the parsed rows, the shaped tree, and every unchanged shaped row
    instead of re-parsing and re-shaping them. -/
structure EmbeddedSidebarCache where
  /-- Disable to measure or fall back to the uncached pipeline. -/
  enabled : Bool := true
  /-- Raw row lines (everything after the header) and their parse. -/
  body : List String := []
  rows : List ChromeSidebarRow := []
  expanded : List ChromeSidebarRow := []
  /-- Inputs that, with `body` and the spinner phase, determine the tree up to scroll:
      `(w, h, scale, light, flags)`. -/
  treeKey : Nat × Nat × Nat × Bool × Nat := (0, 0, 0, false, 0)
  /-- Shaped trees for `treeKey` and `body` by `(spinnerPhase, hoverRow)` (up to 64 entries),
      valid for `atlasGen` at `scale`. Scroll, hover, and spinner frames reuse cached entries
      without wiping other phases or hover states. -/
  shapedPhases : List ((Nat × Option WidgetId) × WidgetNode) := []
  /-- Last fully laid-out and lowered sidebar frame, reused in O(1) on webview-only repaints
      when `(phase, hoverRow, offsetPx, opacity)` and `treeKey` are unchanged. -/
  lastFrame? : Option ((Nat × Option WidgetId × Nat × Nat) × Nat × List String × SidebarFrame) := none
  atlasGen : UInt64 := 0
  memoScale : Nat := 0
  rowMemo : RowShapeMemo := {}
  /-- Last roster offset and the monotonic time it last changed (auto-hide scrollbar). -/
  lastOffset : Nat := 0
  lastScrollMs : Option Nat := none
  /-- Counters for cache self-tests. -/
  parses : Nat := 0
  treeReuses : Nat := 0
  frameReuses : Nat := 0
  rowReuses : Nat := 0
  rowShapes : Nat := 0
  deriving Inhabited

/-- Parse the sidebar request and build its scene, consulting and updating `cacheRef`.
    `nowMs` drives the auto-hide scrollbar; callers pass `IO.monoMsNow`. -/
def prepareSidebarFrame (request : String) (atlas : IO.Ref Text.GlyphAtlasCache)
    (cacheRef : IO.Ref EmbeddedSidebarCache) (shape : ShapeFn) (nowMs : Nat)
    (gtkParity : Bool := false) (canBack : Bool := true) (canForward : Bool := false)
    (hoverRow : Option WidgetId := none) : IO SidebarFrame := do
  let header :: body := request.splitOn "\n" | throw (IO.userError "missing sidebar allocation")
  let (w, h, scale, light, offset, phase, wlDisplay, wlSurface) ←
    match header.splitOn "\t" with
    | [w, h, scale, light, offset, phase] => pure (w, h, scale, light, offset, phase, (0 : USize), (0 : USize))
    | [w, h, scale, light, offset, phase, wd, ws] =>
      pure (w, h, scale, light, offset, phase,
        (wd.toNat?.getD 0).toUSize, (ws.toNat?.getD 0).toUSize)
    | _ => throw (IO.userError "invalid sidebar allocation")
  let width := w.toNat?.getD 0
  let height := h.toNat?.getD 0
  let factor := scale.toNat?.getD 1
  let sc := if factor ≥ 60 then factor else 120 * factor
  let offsetPx := offset.toNat?.getD 0
  let isLight := light == "1"
  let phaseN := phase.toNat?.getD 0
  let c0 ← cacheRef.get
  -- A disabled cache still tracks scroll history (the scrollbar fade) but never reuses work.
  let c0 := if c0.enabled then c0 else { c0 with parses := 0, shapedPhases := [], lastFrame? := none, rowMemo := {} }
  -- Rows are display-only and re-sent verbatim; parse them only when they or the theme polarity change.
  let bodySame := c0.enabled && c0.parses > 0 && c0.body == body && c0.treeKey.2.2.2.1 == isLight
  let (c1, rows, expanded) :=
    if bodySame then (c0, c0.rows, c0.expanded)
    else
      let projected := body.filterMap (projectedRow isLight)
      let rows := projected.map Prod.fst
      let expanded := (projected.filter Prod.snd).map Prod.fst
      ({ c0 with body, rows, expanded, lastFrame? := none, parses := c0.parses + 1 }, rows, expanded)
  -- Auto-hide scrollbar: any change of roster offset (wheel, kinetic, clamp) counts as scrolling.
  let lastScrollMs := if offsetPx != c1.lastOffset then some nowMs else c1.lastScrollMs
  let (opacity, wakeMs) := scrollbarFade (lastScrollMs.map (nowMs - ·))
  let theme := Theme.withWindowEffects (if isLight then orbLightTheme else orbDarkTheme)
  let flags : Nat := (if gtkParity then 1 else 0) + (if canBack then 2 else 0) + (if canForward then 4 else 0)
  let key := (width, height, factor, isLight, flags)
  let ac0 := (← atlas.get).beginUploads
  let sameAtlas := c1.atlasGen == ac0.generation && c1.memoScale == sc
  let treesValid := c1.enabled && sameAtlas && bodySame && c1.treeKey == key
  let phaseHoverKey : Nat × Option WidgetId := (phaseN, hoverRow)
  let frameKey : Nat × Option WidgetId × Nat × Nat := (phaseN, hoverRow, offsetPx, opacity)
  if treesValid then
    if let some (fk, limitPx, hits, fr) := c1.lastFrame? then
      if fk == frameKey && fr.wlDisplay == wlDisplay && fr.wlSurface == wlSurface then
        atlas.set ac0.finishUploads
        cacheRef.set { c1 with lastOffset := offsetPx, lastScrollMs, frameReuses := c1.frameReuses + 1 }
        if opacity == 0 && wakeMs == 0 then
          return fr
        else
          let limitLine := s!"{limitPx} {wakeMs}"
          return { fr with hitPayload := String.intercalate "\n" (limitLine :: hits) }
  let cachedTree := if treesValid then c1.shapedPhases.lookup phaseHoverKey else none
  let (ac, tree, c2) ← do
    if let some cached := cachedTree then
      -- Same rows, geometry, hover and spinner phase: identical tree up to the viewport offset.
      pure (ac0, cached, { c1 with treeReuses := c1.treeReuses + 1 })
    else
      let st := { DesktopState.liveUnavailable with
        theme, sidebarRows := rows
        screen := if rows.any (·.rowId == "s:back") then .settingsGeneral else .controlEmpty
        rosterTopSub := 0, badgePhase := phaseN
        archivesOpen := expanded.any (·.rowId == "section:archives")
        expandedProjects := expanded.filterMap (fun r => if r.kind == "project" then some (r.rowId.drop 8).toString else none)
        expandedMissions := expanded.map (·.rowId) }
      let root := buildSidebarChrome st (pxToSub height) (hoverRow := hoverRow) (width := pxToSub width) (embedded := true)
        (gtkParity := gtkParity) (canBack := canBack) (canForward := canForward)
      if !c1.enabled then
        let (ac, tree) ← shape ac0 sc root
        pure (ac, tree, c1)
      else
        -- A new row model may drop widget ids; start a fresh memo then so it never grows.
        let old := if sameAtlas then c1.rowMemo else {}
        let (tree, (ac, memo, reused, reshaped)) ← (shapeWithRowMemo shape old sc root).run (ac0, {}, 0, 0)
        -- An atlas reset mid-frame invalidates every UV reused above: reshape from scratch.
        let (ac, tree, memo, reused, reshaped) ←
          if ac.generation != ac0.generation then do
            let (t, (ac', memo', n', m')) ← (shapeWithRowMemo shape {} sc root).run (ac, {}, 0, 0)
            pure (ac', t, memo', n', m')
          else pure (ac, tree, memo, reused, reshaped)
        let phases :=
          if treesValid && ac.generation == ac0.generation then
            (c1.shapedPhases.filter (fun (k, _) => k != phaseHoverKey)).take 63
          else []
        pure (ac, tree, { c1 with
          treeKey := key, shapedPhases := (phaseHoverKey, tree) :: phases, atlasGen := ac.generation, memoScale := sc, rowMemo := memo
          rowReuses := c1.rowReuses + reused, rowShapes := c1.rowShapes + reshaped })
  let tree := withRosterScroll (pxToSub offsetPx) opacity tree
  let box := layoutNode sc none theme.palette.focusRing 0 0 (pxToSub width) (pxToSub height) tree.toLayoutNode
  let scene := buildSceneFromLayout sc {} theme tree box (recordNodes := false)
  atlas.set ac.finishUploads
  let hits := scene.hitRegionsSub.filterMap fun (id, r) =>
    if id == rosterViewportId then none else
      let p := roundRect 120 r
      some s!"{id} {p.x} {p.y} {p.w} {p.h}"
  let limitPx := scrollLimit box / subPerPx
  -- First line: `<scroll limit px> <ms until the next paint is needed>`.
  let limitLine := s!"{limitPx} {wakeMs}"
  let fr : SidebarFrame := {
    theme, scene, hitPayload := String.intercalate "\n" (limitLine :: hits)
    devW := width * sc / 120, devH := height * sc / 120, wlDisplay, wlSurface
  }
  let nextLastFrame := if c2.enabled then some (frameKey, limitPx, hits, fr) else none
  cacheRef.set { c2 with lastOffset := offsetPx, lastScrollMs, lastFrame? := nextLastFrame }
  return fr

/-- Shape, lay out and lower one palette request (no rasterization). -/
def buildPaletteScene (req : PaletteRequest) (ac0 : Text.GlyphAtlasCache) (shape : ShapeFn)
    (scale120 : Option Nat := none) : IO (Text.GlyphAtlasCache × SceneOutput) := do
  let sc := scale120.getD (120 * req.scale)
  let (theme, root) := buildPaletteChrome req
  let (ac, tree) ← shape ac0.beginUploads sc root
  let box := layoutNode sc none theme.palette.focusRing 0 0 (pxToSub req.width) (pxToSub req.height) tree.toLayoutNode
  return (ac.finishUploads, buildSceneFromLayout sc {} theme tree box (recordNodes := false))

/-- A sample sidebar row model: nav rows, `projects` projects with `missions` missions each
    (one running per project, so the spinner animates), and the Settings footer. -/
def sampleSidebarRows (projects missions : Nat) (titleSuffix : String := "") (onlyMission : Option Nat := none) : String := Id.run do
  let mut lines : Array String := #[
    "1000\tnav:new-agent\tnav\tNew Agent\t0\t\t⌘N\t0\t1\t0\t",
    "1001\tnav:inbox\tnav\tInbox\t0\t\t⌘I\t4\t0\t0\t",
    "1002\tnav:cloud-agent\tnav\tCloud agent\t0\t\t⌘2\t0\t0\t0\t",
    "1003\tnav:machines\tnav\tMachines\t0\t\t⌘3\t0\t0\t0\t",
    "1004\tnav:providers\tnav\tInference\t0\t\t⌘4\t0\t0\t0\t"]
  let mut id := 1005
  for p in [:projects] do
    lines := lines.push s!"{id}\tproj:{p}\tproject\tProject {p}\t0\t\t\t0\t0\t1\tblue"
    id := id + 1
    for m in [:missions] do
      let status := if m == 0 then "running" else if m == 1 then "awaiting_user" else "completed"
      let suffix := match onlyMission with
        | some k => if k == p * missions + m then titleSuffix else ""
        | none => titleSuffix
      lines := lines.push s!"{id}\tm:{p}-{m}\tmission\tMission {p}.{m} refactor the sidebar{suffix}\t1\t{status}\t\t0\t0\t0\t"
      id := id + 1
  lines := lines.push s!"{id}\tnav:settings\tfooter\tSettings\t0\t\t\t0\t0\t0\t"
  return String.intercalate "\n" lines.toList ++ "\n"

private def sidebarRequest (w h scale : Nat) (light : Bool) (offset phase : Nat) (rows : String) : String :=
  s!"{w}\t{h}\t{scale}\t{if light then 1 else 0}\t{offset}\t{phase}\n{rows}"

private def hasScrollThumb (scene : SceneOutput) : Bool :=
  scene.prims.any fun p => match p with
    | .quad r fill _ _ _ => r.w <= 8 && fill &&& 0xFFFFFF00 == 0xFFFFFF00 && fill &&& 0xFF != 0 && fill &&& 0xFF <= 0x38
    | _ => false

/-- Cached sidebar frames must be identical to uncached ones, reuse parsed rows and shaped rows on
    scroll/spinner frames, drop the memo on an atlas reset, and fade the scrollbar on schedule. -/
def embeddedSidebarCacheSelfTest : IO Unit := do
  -- 1. Fade policy.
  unless scrollbarFade none == (0, 0) && scrollbarFade (some 0) == (255, scrollbarHoldMs) &&
      scrollbarFade (some (scrollbarHoldMs - 1)) == (255, 1) &&
      scrollbarFade (some scrollbarHoldMs) == (255, scrollbarFadeFrameMs) &&
      (scrollbarFade (some (scrollbarHoldMs + scrollbarFadeMs / 2))).1 == 127 &&
      scrollbarFade (some (scrollbarHoldMs + scrollbarFadeMs)) == (0, 0) do
    throw (IO.userError "scrollbar fade policy mismatch")
  let rt ← Runtime.initRuntime { headless := true, width := 1, height := 1 } ()
  try
    let rows := sampleSidebarRows 6 5
    let atlasA ← IO.mkRef rt.atlas
    let atlasB ← IO.mkRef rt.atlas
    let cached ← IO.mkRef ({} : EmbeddedSidebarCache)
    let plain ← IO.mkRef ({ enabled := false } : EmbeddedSidebarCache)
    let shape : ShapeFn := fun ac _ n => pure (ac, n)
    -- (offset, phase, nowMs, rows): first paint, scroll, scroll, spinner tick, idle, faded, row edit.
    let steps : List (Nat × Nat × Nat × String) :=
      [(0, 0, 1000, rows), (24, 0, 1016, rows), (60, 0, 1032, rows), (60, 1, 1100, rows),
       (60, 1, 1640, rows), (60, 2, 1900, rows), (60, 2, 1910, sampleSidebarRows 6 5 " (renamed)")]
    let mut frames : Array (SidebarFrame × EmbeddedSidebarCache) := #[]
    for (offset, phase, now, body) in steps do
      let req := sidebarRequest 260 420 1 false offset phase body
      let fa ← prepareSidebarFrame req atlasA cached shape now
      let fb ← prepareSidebarFrame req atlasB plain shape now
      unless fa.scene.prims == fb.scene.prims && fa.hitPayload == fb.hitPayload do
        throw (IO.userError s!"cached sidebar frame diverged at offset={offset} phase={phase} now={now}")
      frames := frames.push (fa, ← cached.get)
    let c (i : Nat) : EmbeddedSidebarCache := (frames[i]!).2
    let f (i : Nat) : SidebarFrame := (frames[i]!).1
    let firstLine (i : Nat) : String := ((f i).hitPayload.splitOn "\n").head!
    -- 2. Parse once per distinct row model; scroll-only frames reuse the whole shaped tree.
    unless (c 3).parses == 1 && (c 6).parses == 2 && (c 2).treeReuses == 2 do
      throw (IO.userError s!"unexpected sidebar reuse: parses={(c 3).parses}/{(c 6).parses} tree={(c 2).treeReuses}")
    -- 2b. A new row model at the same phase and geometry must never reuse a cached tree.
    unless (c 6).treeReuses == (c 5).treeReuses do
      throw (IO.userError "sidebar reused a shaped tree after the row model changed")
    -- 3. A spinner tick reshapes only the six running rows.
    unless (c 3).rowShapes - (c 2).rowShapes == 6 && (c 3).rowReuses > (c 2).rowReuses + 30 do
      throw (IO.userError s!"spinner frame reshaped {(c 3).rowShapes - (c 2).rowShapes} rows")
    -- 4. Auto-hide scrollbar: hidden at rest, shown while scrolling, gone after the fade.
    unless !hasScrollThumb (f 0).scene && hasScrollThumb (f 1).scene && hasScrollThumb (f 4).scene &&
        !hasScrollThumb (f 5).scene do
      throw (IO.userError "auto-hide scrollbar visibility mismatch")
    unless (firstLine 0).endsWith " 0" && (firstLine 2).endsWith s!" {scrollbarHoldMs}" &&
        (firstLine 4).endsWith s!" {scrollbarFadeFrameMs}" && (firstLine 5).endsWith " 0" do
      throw (IO.userError s!"scrollbar wake schedule mismatch: {firstLine 0} | {firstLine 2} | {firstLine 4} | {firstLine 5}")
    -- 5. An atlas reset invalidates every memoized row.
    let before ← cached.get
    atlasA.modify (·.resetAll)
    discard <| prepareSidebarFrame (sidebarRequest 260 420 1 false 60 3 rows) atlasA cached shape 2000
    let after ← cached.get
    unless after.rowReuses == before.rowReuses && after.treeReuses == before.treeReuses do
      throw (IO.userError "atlas reset did not invalidate the sidebar memo")
    -- 6. Hover transitions must not wipe cached shaped trees across scroll/hover frames.
    let reqHov := sidebarRequest 260 420 1 false 60 3 rows
    let fh1 ← prepareSidebarFrame reqHov atlasA cached shape 2010 (hoverRow := some 1002)
    let fp1 ← prepareSidebarFrame reqHov atlasB plain shape 2010 (hoverRow := some 1002)
    unless fh1.scene.prims == fp1.scene.prims && fh1.hitPayload == fp1.hitPayload do
      throw (IO.userError "hovered sidebar frame diverged from uncached reference")
    let beforeBack ← cached.get
    -- Returning to unhovered at the same phase (scrolled by 12 px) must reuse the cached tree.
    let reqBack := sidebarRequest 260 420 1 false 72 3 rows
    let fh2 ← prepareSidebarFrame reqBack atlasA cached shape 2020 (hoverRow := none)
    let fp2 ← prepareSidebarFrame reqBack atlasB plain shape 2020 (hoverRow := none)
    let afterBack ← cached.get
    unless fh2.scene.prims == fp2.scene.prims && fh2.hitPayload == fp2.hitPayload do
      throw (IO.userError "post-hover scroll frame diverged from uncached reference")
    unless afterBack.treeReuses == beforeBack.treeReuses + 1 do
      throw (IO.userError s!"hover transition wiped shapedPhases: treeReuses {beforeBack.treeReuses} -> {afterBack.treeReuses}")
    -- 7. Identical sidebar frames (e.g. webview-only repaints) reuse the full laid-out frame in O(1).
    let beforeSame ← cached.get
    let fh3 ← prepareSidebarFrame reqBack atlasA cached shape 2040 (hoverRow := none)
    let fp3 ← prepareSidebarFrame reqBack atlasB plain shape 2040 (hoverRow := none)
    let afterSame ← cached.get
    unless fh3.scene.prims == fp3.scene.prims && fh3.hitPayload == fp3.hitPayload do
      throw (IO.userError "frame-reused sidebar frame diverged from uncached reference")
    unless afterSame.frameReuses == beforeSame.frameReuses + 1 do
      throw (IO.userError s!"identical sidebar frame did not reuse cached SidebarFrame: frameReuses {beforeSame.frameReuses} -> {afterSame.frameReuses}")
  finally
    Runtime.shutdownRuntime rt

end OrbDesktop
