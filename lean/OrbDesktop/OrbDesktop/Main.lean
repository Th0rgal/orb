import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Style
import LeanUI.Layout
import LeanUI.Scene
import LeanUI.Widgets.VirtualList
import LeanUI.Widgets.RichText
import LeanUI.Widgets.DiffViewer
import LeanUI.Widgets.MermaidSvg
import LeanUI.Widgets.Overlays
import LeanUI.Widgets.Composer
import LeanUI.FFI
import LeanUI.WebView
import LeanUI.Wayland
import LeanUI.Text
import LeanUI.Vulkan
import LeanUI.Runtime
import OrbDesktop.RepaintCheck
import OrbDesktop.State
import OrbDesktop.Voice
import OrbDesktop.Core
import OrbDesktop.EmbeddedSidebar
import OrbDesktop.Chrome
import OrbDesktop.Screens
import OrbDesktop.TranscriptReuse
import OrbDesktop.WpeShell
import OrbDesktop.BenchWebView
/-!
# OrbDesktop.Main — Wave 3 Native Orb Desktop Shell Entry Point, 36-Golden Runner & Benchmark Harness

Integrates `OrbDesktop.State`, `OrbDesktop.Chrome`, and `OrbDesktop.Screens` with the native
Wayland + Vulkan 1.3 + HarfBuzz/FreeType runtime (`LeanUI.Runtime`) to support:
- `--headless-golden-all <out_dir>`: renders all 36 golden PNGs (`9 screens × 2 themes × 2 scales`)
  while verifying `0` redraws when quiescent (`framesRendered == 1`, `quiescentSkips >= 1`)
  for every single screen variant.
- `--headless-golden <out_path_or_dir>` with optional `--screen <id>`, `--dark`/`--light`, `--scale120 <120|240>`:
  renders a single screen PNG (or all 36 if `<out_path_or_dir>` has no `.png` suffix and `--screen` is omitted).
- `--bench <iterations>`: renders full frames at `--width`/`--height` through `Runtime.stepFrame`
  and prints JSON metrics (`cold_ms`, `frame_p50_ms`, `frame_p99_ms`, `frames_rendered`,
  `quiescent_skips`, `work_units`, `error_count`, `width`, `height`, `first_frame_crc32`).
-/
namespace OrbDesktop

open LeanUI
open LeanUI.Widgets

/-- Extended CLI configuration for `OrbDesktop.Main`. -/
structure DesktopCliConfig where
  runtimeCfg : Runtime.RuntimeConfig := {}
  headlessGoldenAllDir : Option System.FilePath := none
  headlessGoldenAllPrims : Option System.FilePath := none
  gpuReadbackAllPrims : Option System.FilePath := none
  screenOpt : Option ScreenId := none
  benchIterations : Option Nat := none
  benchTypingIterations : Option Nat := none
  benchLongIterations : Option Nat := none
  benchWsiIterations : Option Nat := none
  verifyRepaint : Bool := false
  selfTest : Bool := false
  deriving Repr, Inhabited

/-- Parse `OrbDesktop` CLI arguments, delegating shared runtime flags to `Runtime.parseRuntimeArgs`. -/
def parseDesktopArgs (args : List String) : DesktopCliConfig :=
  let cleanArgs := WpeShell.stripDemoArgs args
  let baseRuntime := Runtime.parseRuntimeArgs cleanArgs
  let rec loop (rem : List String) (cfg : DesktopCliConfig) : DesktopCliConfig :=
    match rem with
    | [] => cfg
    | "--self-test" :: rest =>
      loop rest { cfg with selfTest := true }
    | "--leanui" :: rest =>
      loop rest cfg
    | "--headless-golden-all" :: dir :: rest =>
      loop rest { cfg with headlessGoldenAllDir := some dir }
    | "--headless-golden-all-prims" :: path :: rest =>
      loop rest { cfg with headlessGoldenAllPrims := some path }
    | "--gpu-readback-all-prims" :: path :: rest =>
      loop rest { cfg with gpuReadbackAllPrims := some path }
    | "--screen" :: scrStr :: rest =>
      loop rest { cfg with screenOpt := ScreenId.parse? scrStr }
    | "--bench" :: nStr :: rest =>
      loop rest { cfg with benchIterations := some (max 1 (nStr.toNat?.getD 20)) }
    | "--bench-typing" :: nStr :: rest =>
      loop rest { cfg with benchTypingIterations := some (max 1 (nStr.toNat?.getD 20)) }
    | "--bench-long" :: nStr :: rest =>
      loop rest { cfg with benchLongIterations := some (max 1 (nStr.toNat?.getD 60)) }
    | "--bench-wsi" :: nStr :: rest =>
      loop rest { cfg with benchWsiIterations := some (max 1 (nStr.toNat?.getD 20)) }
    | "--verify-repaint" :: rest => loop rest { cfg with verifyRepaint := true }
    | _ :: rest =>
      loop rest cfg
  loop cleanArgs { runtimeCfg := baseRuntime }

/-- Shape a single-line or word-wrapped UTF-8 string into `List InlineRun` via `LeanUI.Text`
(updating `GlyphAtlasCache`), or synthesize deterministic fallback `InlineRun` advances when
running without a font face. -/
def shapeDesktopRuns (ac : Text.GlyphAtlasCache) (font : Text.FontHandle)
    (scale120 : Nat) (style : TextStyle) (text : String) (hardEnd : Bool := false) :
    IO (Text.GlyphAtlasCache × List InlineRun) := do
  if text.isEmpty then
    return (ac, [])
  let devSize64 : UInt32 := ((style.sizeSub * scale120 + scaleDen / 2) / scaleDen).toUInt32
  if font.facePtr != 0 then
    -- Cache short labels, not the growing stream. UVs remain valid through
    -- append-only shelf allocation; resetAll discards all resolved runs.
    -- A completed editor line can survive edits on later lines. Keep the
    -- growing tail on the normal short-run policy and bound retained text.
    let cacheable := text.utf8ByteSize ≤ Text.maxShapeCacheBytes ||
      (hardEnd && text.utf8ByteSize ≤ 512)
    let cacheKey : Text.ResolvedRunKey := { fontId := font.fontId, face := font.facePtr, scale := scale120, sizeSub := style.sizeSub, text := text, producer := 1 }
    if cacheable then
      if let some hit := ac.lookupResolvedRun cacheKey style then
        -- Promotion normally leaves a second reference in the previous generation.
        -- Move long runs instead, so even counting both maps we retain at most 32.
        if text.utf8ByteSize > Text.maxShapeCacheBytes && hit.1.resolvedPrevMap.contains cacheKey then
          return ({ hit.1 with resolvedPrevMap := hit.1.resolvedPrevMap.erase cacheKey }, [hit.2])
        return (hit.1, [hit.2])
    let (ac', shaped) ← Text.shapeWithFallback ac font devSize64 text
    let mut curAc := ac'
    let mut glyphs : Array ShapedGlyph := #[]
    let scDen : Int := scaleDen
    let scNum : Int := if scale120 == 0 then 120 else scale120
    let mut penDev64 : Int := 0
    for (face, sg) in shaped do
      let glyphDev64 := penDev64 + sg.xOffset64
      let fraction := glyphDev64 % 64
      let subpx := (fraction.toNat / 16).toUInt32
      let (ac', entry) ← Text.getOrRasterizeGlyph curAc face sg.glyphId devSize64 subpx
      curAc := ac'
      let advSubNat : SubPx := ((max 0 sg.xAdvance64 * scDen) / scNum).toNat
      -- The glyph bitmap already contains its fractional horizontal phase.
      -- Position its origin on the corresponding whole device pixel.
      let xOffSub : Int := ((sg.xOffset64 - fraction) * scDen) / scNum
      let yOffSub : Int := (sg.yOffset64 * scDen) / scNum
      let g : ShapedGlyph := {
        glyphId := sg.glyphId.toNat
        cluster := sg.cluster.toNat
        xAdvance := advSubNat
        yAdvance := 0
        xOffset := xOffSub
        yOffset := yOffSub
        atlasSrc := entry.uv
        atlasPage := entry.page
        sizePx := (entry.uv.w.toNat, entry.uv.h.toNat)
        bearingPx := (entry.bearingX, entry.bearingY)
        isColor := entry.isColor
      }
      glyphs := glyphs.push g
      penDev64 := penDev64 + sg.xAdvance64
    let run : InlineRun := {
      glyphs := glyphs.toList
      style := style
      allowBreakAfter := true
      hardBreakAfter := false
    }
    if cacheable then
      -- Only a long editor miss pays for the scan. Short labels keep their normal policy.
      if text.utf8ByteSize > Text.maxShapeCacheBytes then
        let count := fun (n : Nat) (k : Text.ResolvedRunKey) (_ : InlineRun) =>
          if k.producer == 1 && k.text.utf8ByteSize > Text.maxShapeCacheBytes then n + 1 else n
        if curAc.resolvedPrevMap.fold count (curAc.resolvedMap.fold count 0) ≥ 32 then
          return (curAc, [run])
      curAc := curAc.insertResolvedRun cacheKey run
    return (curAc, [run])
  else
    return (ac, [{ overlaySynthRun style text with isSynthetic := false }])

/-- Shape words independently so the layout engine can break between them. Keep
spaces and explicit empty lines; split oversized tokens only between clusters. -/
def shapeStreamRuns (atlas : Text.GlyphAtlasCache) (font : Text.FontHandle) (scale : Nat)
    (style : TextStyle) (text : String) (width : Nat) : IO (Text.GlyphAtlasCache × List InlineRun) := do
  let mut ac := atlas
  let mut runs : Array InlineRun := #[]
  let lines := (text.splitOn "\n").toArray
  for i in [:lines.size] do
    let start := runs.size
    let words := (lines[i]!.splitOn " ").toArray
    for j in [:words.size] do
      let token := words[j]! ++ (if j+1 < words.size then " " else "")
      let (next, shaped) ← shapeDesktopRuns ac font scale style token
      ac := next
      for run in shaped do
        if width == 0 || run.advance ≤ width then runs := runs.push run
        else
          let mut part := #[]
          let mut advance := 0
          let mut cluster := none
          for g in run.glyphs do
            if !part.isEmpty && cluster != some g.cluster && advance + g.xAdvance > width then
              runs := runs.push { run with glyphs := part.toList }
              part := #[]
              advance := 0
            part := part.push g
            advance := advance + g.xAdvance
            cluster := some g.cluster
          if !part.isEmpty then runs := runs.push { run with glyphs := part.toList }
    if i+1 < lines.size then
      if runs.size == start then runs := runs.push { style, glyphs := [], hardBreakAfter := true }
      else runs := runs.modify (runs.size-1) fun r => { r with hardBreakAfter := true }
  return (ac, runs.toList)

/-- Recursively shape any synthetic `.text` runs in `WidgetNode` into real HarfBuzz/FreeType
glyph runs so every label, badge, table cell, composer text, modal, and toast renders with `Inter`.
When `skipWidgetId` matches a node's `wid` (e.g. an already-shaped `CachedLiveTranscript` subtree),
that subtree is returned unchanged in O(1) so zero-bitmap glyphs like spaces are never re-shaped. -/
private partial def shapeWidgetTreeWithSkip (ac : Text.GlyphAtlasCache) (font mono bold medium semibold : Text.FontHandle)
    (scale120 : Nat) (skipWidgetId : Option WidgetId) (node : WidgetNode) (hideCaret : Bool := false) : IO (Text.GlyphAtlasCache × WidgetNode) := do
  match node with
  | .mk wid focusable hitTestable style payload children =>
    if skipWidgetId.isSome && wid == skipWidgetId then
      return (ac, node)
    let mut curAc := ac
    let newPayload ←
      match payload with
      | .vectorIcon paths color badgeBg strokeTenths =>
        let w0 := scaleSubPx scale120 (if badgeBg.isSome then pxToSub 10 else style.minWidth)
        let h0 :=
          if badgeBg.isSome then w0
          else if style.minHeight > 0 then scaleSubPx scale120 style.minHeight
          else w0
        let (ac', entry) := curAc.getOrRasterizeIcon paths w0 h0 strokeTenths
        curAc := ac'
        pure (WidgetPayload.iconMask entry.page entry.uv color badgeBg)
      | .text lineHeightSub runs caret =>
        let mut shapedRuns : Array InlineRun := #[]
        for r in runs do
          if r.isSynthetic && !r.glyphs.isEmpty then
            let txt := r.glyphs.foldl (fun s g => s.push (Char.ofNat g.glyphId)) ""
            let face := if r.style.monospace then mono else if r.style.weight >= 700 then bold else if r.style.weight >= 600 then semibold else if r.style.weight >= 500 then medium else font
            let (ac', rs) ← shapeDesktopRuns curAc face scale120 r.style txt (r.editorStart.isSome && r.hardBreakAfter)
            curAc := ac'
            -- HarfBuzz clusters are UTF-8 byte offsets within this shaped run.
            -- Editor navigation and IME both address the draft in Unicode scalars.
            -- ASCII byte offsets are already scalar offsets. Non-ASCII lookups must
            -- also work for repeated clusters and descending RTL glyph order.
            let mut scalarAtByte : Array Nat := #[]
            if r.editorStart.isSome && face.facePtr != 0 && txt.utf8ByteSize != txt.length then
              scalarAtByte := Array.emptyWithCapacity txt.utf8ByteSize
              let mut i := 0
              for c in txt do
                for _ in [:c.utf8Size] do
                  scalarAtByte := scalarAtByte.push i
                i := i + 1
            for sr in rs do
              let glyphs := match r.editorStart with
                | none => sr.glyphs
                | some start => sr.glyphs.map fun g =>
                  { g with cluster := start + scalarAtByte[g.cluster]?.getD g.cluster }
              shapedRuns := shapedRuns.push { sr with
                glyphs, editorStart := r.editorStart
                allowBreakAfter := r.allowBreakAfter, hardBreakAfter := r.hardBreakAfter }
          else
            shapedRuns := shapedRuns.push r
        -- A fixed-width clipped label is a CSS single-line ellipsis label.
        if style.clip && style.maxWidth > 0 then
          let total := shapedRuns.foldl (fun n r => n + r.glyphs.foldl (fun n g => n + g.xAdvance) 0) 0
          if total > style.maxWidth && !shapedRuns.isEmpty then
            let r := shapedRuns[0]!
            let (ac', dots) ← shapeDesktopRuns curAc font scale120 r.style "…"
            curAc := ac'
            let dotW := dots.foldl (fun n r => n + r.glyphs.foldl (fun n g => n + g.xAdvance) 0) 0
            let mut used := 0
            let mut glyphs : Array ShapedGlyph := #[]
            for g in r.glyphs do
              if used + g.xAdvance + dotW > style.maxWidth then break
              used := used + g.xAdvance
              glyphs := glyphs.push g
            shapedRuns := #[( { r with glyphs := glyphs.toList, allowBreakAfter := false } )]
            for dot in dots do
              shapedRuns := shapedRuns.push dot
        pure (WidgetPayload.text lineHeightSub shapedRuns.toList (if hideCaret then none else caret))
      | other => pure other
    let mut shapedChildren : Array WidgetNode := #[]
    for c in children do
      let (ac', c') ← shapeWidgetTreeWithSkip curAc font mono bold medium semibold scale120 skipWidgetId c hideCaret
      curAc := ac'
      shapedChildren := shapedChildren.push c'
    return (curAc, .mk wid focusable hitTestable style newPayload shapedChildren.toList)

/-- Recursively shape any synthetic `.text` runs in `WidgetNode` into real HarfBuzz/FreeType
glyph runs so every label, badge, table cell, composer text, modal, and toast renders with `Inter`. -/
def shapeWidgetTree (ac : Text.GlyphAtlasCache) (font mono bold medium semibold : Text.FontHandle) (scale120 : Nat)
    (node : WidgetNode) : IO (Text.GlyphAtlasCache × WidgetNode) :=
  shapeWidgetTreeWithSkip ac font mono bold medium semibold scale120 none node

private partial def scrollRegionsOf : WidgetNode → ComputedBox → List Runtime.ScrollRegion
  | .mk _ _ _ _ payload wChildren, b =>
    match payload, b.id, b.scrollLimitXY with
    | .scrollClip sc, some id, some (_, limitY) =>
      let lines := (b.children.head?.map (·.lines)).getD []
      let hasScrollbar := sc.showScrollbar && sc.scrollbarOpacity > 0
      [{ id, bounds := b.contentRectSub, limitY, offsetY := (b.scrollOffset.getD (0, 0)).2, textLines := lines, hasScrollbar }]
    | _, _, _ =>
      (wChildren.zip b.children).flatMap fun (wc, bc) => scrollRegionsOf wc bc

/-- Regions of the visible running (`loader`) mission rows. An overlay that takes over input keeps
    them beneath its full-window backdrop region: `hitTest` never returns them, and the spinner tick
    still finds the rows it has to repaint. -/
private def runningRowRegions (st : DesktopState) (regions : List (EntityId × Rect)) : List (EntityId × Rect) :=
  regions.filter fun (id, _) => st.sidebarRows.any fun row =>
    row.widgetId == id && row.kind == "mission" && liveBadgeKind row.status == "loader"

/-- Collect every focusable `WidgetId` inside `node` in document order so virtualized
offscreen spacers preserve exact `focusableOrder` parity with `Scene.subtreeFocusOrder`. -/
private partial def collectWidgetFocusIds (node : WidgetNode) : List WidgetId :=
  match node with
  | .mk wid focusable _ _ _ children =>
    let self := match wid with
      | some id => if focusable then [id] else []
      | none => []
    self ++ children.flatMap collectWidgetFocusIds

/-- Mask backticks and tildes on interior lines of `` ```mermaid ... ``` `` blocks (1:1 ASCII byte
replacement, preserving exact UTF-8 byte offsets) so `Orb.Stream.committedLen` stays strictly in
phase with `OrbDesktop.splitMermaidFences` even when a Mermaid diagram contains `>= 4` backticks. -/
def maskMermaidInteriorForCommit (s : String) : String := Id.run do
  let mut out : Array String := #[]
  let mut inMermaid := false
  for line in s.splitOn "\n" do
    let t := mermaidTrim line
    if !inMermaid && t.startsWith "```mermaid" then
      inMermaid := true
      out := out.push line
    else if inMermaid && t == "```" then
      inMermaid := false
      out := out.push line
    else if inMermaid then
      out := out.push ((line.replace "`" "_").replace "~" "_")
    else
      out := out.push line
  return String.intercalate "\n" out.toList

/-- True when `s` ends with BOTH `splitMermaidFences` and `liveProseLines` fences closed, so
committing `s` can never split a Mermaid diagram or a fenced code block. -/
def transcriptCommitSafe (s : String) : Bool := Id.run do
  let mut inMermaid := false
  let mut inCodeFence := false
  for line in s.splitOn "\n" do
    let t := mermaidTrim line
    if !inMermaid && t.startsWith "```mermaid" then
      inMermaid := true
      inCodeFence := false
    else if inMermaid && t == "```" then
      inMermaid := false
      inCodeFence := false
    else if !inMermaid && t.startsWith "```" then
      inCodeFence := !inCodeFence
  return !inMermaid && !inCodeFence

private structure CachedRowEntry where
  node : WidgetNode
  height : SubPx
  focusIds : List WidgetId := []
  deriving Inhabited

private structure CachedTurnEntry where
  nextBand : Nat
  rows : Array CachedRowEntry
  deriving Inhabited

private structure CachedStreamPrefix where
  baseBand : Nat := liveDiagramBandBase
  committedText : String := ""
  committedBytes : Nat := 0
  midBand : Nat := liveDiagramBandBase
  rows : Array CachedRowEntry := #[]
  deriving Inhabited

private structure CachedPlainStream where
  width : SubPx := 0
  fontId : Nat := 0
  face : USize := 0
  style : TextStyle := {}
  stableText : String := ""
  stableRuns : List InlineRun := []
  fullText : String := ""
  fullRuns : List InlineRun := []
  deriving Inhabited

private structure TranscriptRenderCache where
  sessionId : UInt64 := 0
  atlasGen : UInt64 := 0
  isDark : Bool := true
  scale120 : Nat := 120
  colW : SubPx := 0
  width : SubPx := 0
  turns : Std.HashMap (String × Nat) CachedTurnEntry := {}
  lineCache : Std.HashMap (Bool × String) (Option CachedRowEntry) := {}
  lineKeys : Array (Bool × String) := #[]
  streamPrefix : CachedStreamPrefix := {}
  plainStream : CachedPlainStream := {}
  context : Option TranscriptRenderContext := none
  assembled : Option (TranscriptReuseKey × CachedLiveTranscript) := none
  deriving Inhabited

private def canRetainPlainStream (st : DesktopState) : Bool :=
  (st.screen == .missionTranscript || st.screen == .missionSplitDiff) &&
    st.stream.renders > 1 && !st.stream.shown.isEmpty

private def finalizedPlainStream (cache : TranscriptRenderCache) (ps : CachedPlainStream)
    (finalGeneration : UInt64) : TranscriptRenderCache :=
  if finalGeneration == cache.atlasGen then { cache with plainStream := ps } else {}

private structure TranscriptCacheStats where
  reuseHits : Nat := 0
  assemblies : Nat := 0
  turnHits : Nat := 0
  turnMisses : Nat := 0
  deriving Repr, Inhabited

private initialize transcriptCacheStatsRef : IO.Ref TranscriptCacheStats ← IO.mkRef {}

initialize transcriptRenderCacheRef : IO.Ref TranscriptRenderCache ← IO.mkRef {}

/-- Do not retain rows across navigation/close, or evict another runtime's transcript
merely because this runtime renders a non-transcript screen. -/
private def releaseInactiveTranscriptCache (rt : Runtime.RuntimeState DesktopState) : IO Unit := do
  if !rt.app.retainsLiveTranscript then
    transcriptRenderCacheRef.modify fun cache =>
      if cache.sessionId == rt.sessionId &&
          (cache.context.isSome || !canRetainPlainStream rt.app) then {} else cache

/-- A generation change invalidates every row accumulated before it. Never relabel
old UVs with the final generation, nor publish a partially old working set. -/
private def finalizedTranscriptCache (cache : TranscriptRenderCache) (key : TranscriptReuseKey)
    (assembled : CachedLiveTranscript) (finalGeneration : UInt64) : TranscriptRenderCache :=
  if finalGeneration == key.context.atlasGen then
    { cache with assembled := some (key, assembled) }
  else {}

private def utf8Slice (bytes : ByteArray) (lo hi : Nat) : String :=
  if hi ≤ lo || lo ≥ bytes.size then ""
  else (String.fromUTF8? (bytes.extract lo (min hi bytes.size))).getD ""

/-- Split a single-line string into `(stablePrefixEndingWithSpace, trailingWord)` so that
`shapeStreamRuns (stable ++ tail) == shapeStreamRuns stable ++ shapeStreamRuns tail`. -/
private def splitLastSpace (s : String) : String × String :=
  let bytes := s.toUTF8
  let rec findSpace : Nat → Option Nat
    | 0 => none
    | n + 1 => if bytes.get! n == ' '.toNat.toUInt8 then some (n + 1) else findSpace n
  match findSpace bytes.size with
  | some cut => (utf8Slice bytes 0 cut, utf8Slice bytes cut bytes.size)
  | none => ("", s)

/-- Shape and measure a list of raw transcript rows once so cached rows need neither
`shapeWidgetTree` nor `measureNode` on subsequent frames. -/
private def shapeAndMeasureRows (ac : Text.GlyphAtlasCache)
    (font mono bold medium semibold : Text.FontHandle) (sc : Nat) (colW : SubPx)
    (rawRows : List WidgetNode) : IO (Text.GlyphAtlasCache × Array CachedRowEntry) := do
  let mut curAc := ac
  let mut out : Array CachedRowEntry := #[]
  for row in rawRows do
    let (ac', shaped) ← shapeWidgetTree curAc font mono bold medium semibold sc row
    curAc := ac'
    let (_, h) := measureNode colW shaped.toLayoutNode
    out := out.push { node := shaped, height := h, focusIds := collectWidgetFocusIds shaped }
  return (curAc, out)

/-- Shape a multi-line non-Mermaid open stream tail using a bounded per-line cache so even
long unclosed code fences shape only changed lines in O(1) per frame. -/
private def shapeOpenTailLinesCached (cache : TranscriptRenderCache) (ac : Text.GlyphAtlasCache)
    (font mono bold medium semibold : Text.FontHandle) (sc : Nat) (theme : Theme)
    (colW width : SubPx) (tailStr : String) :
    IO (TranscriptRenderCache × Text.GlyphAtlasCache × Array CachedRowEntry) := do
  let mut curCache := cache
  let mut curAc := ac
  let mut out : Array CachedRowEntry := #[]
  let mut inFence := false
  for line in tailStr.splitOn "\n" do
    let t := mermaidTrim line
    if t.startsWith "```" then
      inFence := !inFence
    else
      let lKey := (inFence, line)
      match curCache.lineCache.get? lKey with
      | some (some cachedRow) =>
        out := out.push cachedRow
      | some none =>
        pure ()
      | none =>
        let rawOpt : Option WidgetNode :=
          if inFence then some (liveCodeRow theme colW width line)
          else liveProseLine theme colW width line
        let entryOpt ← match rawOpt with
          | none => pure none
          | some raw =>
            let (ac', shaped) ← shapeWidgetTree curAc font mono bold medium semibold sc raw
            curAc := ac'
            let (_, h) := measureNode colW shaped.toLayoutNode
            pure (some { node := shaped, height := h, focusIds := collectWidgetFocusIds shaped })
        let mut lc' := curCache.lineCache.insert lKey entryOpt
        let mut lk' := curCache.lineKeys.push lKey
        if lk'.size > 512 then
          if let some oldKey := lk'[0]? then
            if oldKey != lKey then lc' := lc'.erase oldKey
          lk' := lk'.extract 1 lk'.size
        curCache := { curCache with lineCache := lc', lineKeys := lk' }
        if let some entry := entryOpt then
          out := out.push entry
  return (curCache, curAc, out)

/-- Compute the transcript pane logical width in `SubPx`, matching `Screens.buildDesktopScreen`. -/
@[inline] private def transcriptPaneWidth (st : DesktopState) (availW : SubPx) : SubPx :=
  st.transcriptPaneWidth availW

/-- Build a virtualized offscreen spacer that preserves exact vertical height AND attaches
zero-size non-hit-testable focusable placeholders so `rt.focusableOrder` stays scroll-invariant. -/
private def buildVirtualizedSpacer (colW spH : SubPx) (focusIds : Array WidgetId) : WidgetNode :=
  let placeholders : List WidgetNode := focusIds.toList.map fun id =>
    WidgetNode.mk (some id) true false (BoxStyle.row 0 |>.withFixedSize 0 0) .container []
  WidgetNode.box (BoxStyle.col 0 |>.withFixedSize colW spH) placeholders

/-- Build and cache a live transcript's shaped rows using `Orb.Stream.committedLen` for
the growing streaming reply and exact-height spacer virtualization for offscreen rows. -/
private def buildCachedLiveTranscript (rt : Runtime.RuntimeState DesktopState)
    (ac : Text.GlyphAtlasCache) (theme : Theme) (st : DesktopState)
    (availW availH : SubPx) (hoverRow : Option WidgetId) :
    IO (Text.GlyphAtlasCache × CachedLiveTranscript) := do
  let sc := rt.wayland.scale120
  let transcriptW : SubPx := transcriptPaneWidth st availW
  let colW : SubPx := min (pxToSub 748) (transcriptW - pxToSub 48)
  let width : SubPx := transcriptTextWidth transcriptW
  let bodyH : SubPx := availH - chromeHeaderHeightSub - chromeComposerHeightSub
  let ctx : TranscriptRenderContext := {
    sessionId := rt.sessionId, atlasGen := ac.generation, theme, scale120 := sc, availW, availH
    fonts := [rt.primaryFont, rt.monoFont, rt.boldFont, rt.mediumFont, rt.semiboldFont].map
      fun font => (font.fontId, font.facePtr)
    images := rt.vulkan.images.toList.map fun img => (img.width, img.height, img.generation) }
  let key := transcriptReuseKey ctx st hoverRow
  let mut cache ← transcriptRenderCacheRef.get
  if let some (prevKey, assembled) := cache.assembled then
    if prevKey == key then
      transcriptCacheStatsRef.modify fun s => { s with reuseHits := s.reuseHits + 1 }
      return (ac, assembled)
  transcriptCacheStatsRef.modify fun s => { s with assemblies := s.assemblies + 1 }
  -- The lower caches also contain shaped glyph UVs. Clear them on any resource change,
  -- including same-darkness theme edits and replaced font faces.
  if cache.context != some ctx || cache.colW != colW || cache.width != width then
    cache := { sessionId := rt.sessionId, atlasGen := ac.generation,
               isDark := theme.isDark, scale120 := sc, colW, width, context := some ctx }
  let mut curAc := ac
  let mut allRows : Array CachedRowEntry := #[]
  -- 1. Optional history banner (depends on hover / loading state)
  if st.showsHistoryBanner then
    let pal := theme.palette
    let label :=
      if st.historyLoading then "Loading older turns…"
      else if st.historyLoadError then "Could not load older turns · Retry"
      else "Load older turns"
    let hovered := !st.historyLoading && hoverRow == some loadOlderTurnsId
    let bg := if hovered then pal.plusBg else pal.elevatedSurface
    let txtColor := if st.historyLoading then pal.textMuted else pal.textSecondary
    let pillW : SubPx := min colW (pxToSub (if st.historyLoadError then 250 else 170))
    let pill := WidgetNode.rrect
      (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center
        |>.withPadding (Edges.xy (pxToSub 12) 0) |>.withFixedSize pillW transcriptHistoryBannerHeightSub)
      bg (CornerRadii.uniform (pxToSub 8)) (BorderStyle.uniform theme.borderWidth pal.border)
      [screenTextLine theme (pillW - pxToSub 24) (pxToSub 18) (pxToSub 12) (pxToSub 18) txtColor label 500]
      (if st.historyLoading then none else some loadOlderTurnsId)
    let item := if st.historyLoading then pill else WidgetNode.focusable loadOlderTurnsId pill
    let bannerRaw := WidgetNode.box
      (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize colW transcriptHistoryBannerHeightSub)
      [item]
    let (ac', bannerShaped) ← shapeWidgetTree curAc rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc bannerRaw
    curAc := ac'
    allRows := allRows.push {
      node := bannerShaped, height := transcriptHistoryBannerHeightSub,
      focusIds := collectWidgetFocusIds bannerShaped }
  -- 2. Retain the current working set: a bounded FIFO thrashes on sequential histories
  -- longer than its capacity. Drop rows from previous missions/pages after this scan.
  let mut turnHits := 0
  let mut turnMisses := 0
  let mut currentTurns : Std.HashMap (String × Nat) CachedTurnEntry := {}
  let mut band := liveDiagramBandBase
  for turn in st.liveTurns do
    let tKey := (turn, band)
    match cache.turns.get? tKey with
    | some entry =>
      turnHits := turnHits + 1
      currentTurns := currentTurns.insert tKey entry
      for r in entry.rows do allRows := allRows.push r
      band := entry.nextBand
    | none =>
      turnMisses := turnMisses + 1
      let (rawRows, nextBand) := buildOneLiveTurn theme colW width band turn
      let (ac', shapedRows) ← shapeAndMeasureRows curAc rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc colW rawRows
      curAc := ac'
      let entry : CachedTurnEntry := { nextBand, rows := shapedRows }
      currentTurns := currentTurns.insert tKey entry
      for r in shapedRows do allRows := allRows.push r
      band := nextBand
  cache := { cache with turns := currentTurns }
  transcriptCacheStatsRef.modify fun s =>
    { s with turnHits := s.turnHits + turnHits, turnMisses := s.turnMisses + turnMisses }
  -- 3. Growing streaming reply using `Orb.Stream.committedLen` + bounded line cache
  let currentText := streamedText st
  let streamActive := st.stream.renders > 1 && !currentText.isEmpty
  let hasMermaid := hasMermaidFence currentText
  if hasMermaid || streamActive then
    if hasMermaid || currentText.contains "\n" then
      let bytes := currentText.toUTF8
      let prev := cache.streamPrefix
      let canResume := prev.baseBand == band && prev.committedBytes > 0 &&
        prev.committedBytes ≤ bytes.size && currentText.startsWith prev.committedText
      let mut sp : CachedStreamPrefix :=
        if canResume then prev
        else { baseBand := band, committedText := "", committedBytes := 0, midBand := band, rows := #[] }
      let suffix := utf8Slice bytes sp.committedBytes bytes.size
      let deltaCommit := Orb.Stream.committedLen (maskMermaidInteriorForCommit suffix)
      let newCommit := sp.committedBytes + deltaCommit
      if deltaCommit > 0 then
        let newlyCommitted := utf8Slice bytes sp.committedBytes newCommit
        -- Verify both `splitMermaidFences` and post-Mermaid `liveProseLines` fences are closed.
        if transcriptCommitSafe newlyCommitted then
          let (deltaRaw, nextMid) := buildOneLiveTurn theme colW width sp.midBand newlyCommitted
          let (ac', deltaShaped) ← shapeAndMeasureRows curAc rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc colW deltaRaw
          curAc := ac'
          sp := { sp with
            committedText := utf8Slice bytes 0 newCommit
            committedBytes := newCommit
            midBand := nextMid
            rows := sp.rows ++ deltaShaped }
      cache := { cache with streamPrefix := sp }
      for r in sp.rows do allRows := allRows.push r
      let tailStr := utf8Slice bytes sp.committedBytes bytes.size
      if !tailStr.isEmpty then
        if hasMermaid then
          -- Mirror `buildOneLiveTurn` segmentation on `tailStr` so unclosed `` ```mermaid ``
          -- snippets inside an outer code fence split identically to uncached full repaints,
          -- while still caching unchanged prose/code lines via `lineCache`.
          let mut tailBand := sp.midBand
          for (isFence, seg) in splitMermaidFences tailStr do
            if isFence then
              match parseMermaidFlowchart seg with
              | some spec0 =>
                let spec := { spec0 with nodes := spec0.nodes.mapIdx fun i n =>
                  { n with widgetId := some (tailBand + i) } }
                let (ac', diagShaped) ← shapeAndMeasureRows curAc rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc colW
                  [buildMermaidDiagramWidget theme colW spec]
                curAc := ac'
                for r in diagShaped do allRows := allRows.push r
                tailBand := tailBand + liveDiagramStride
              | none =>
                let (cache', ac', segShaped) ← shapeOpenTailLinesCached cache curAc
                  rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc theme colW width seg
                cache := cache'
                curAc := ac'
                for r in segShaped do allRows := allRows.push r
            else
              let (cache', ac', segShaped) ← shapeOpenTailLinesCached cache curAc
                rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc theme colW width seg
              cache := cache'
              curAc := ac'
              for r in segShaped do allRows := allRows.push r
        else
          let (cache', ac', tailShaped) ← shapeOpenTailLinesCached cache curAc
            rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc theme colW width tailStr
          cache := cache'
          curAc := ac'
          for r in tailShaped do allRows := allRows.push r
    else if needsMarkdownLite currentText then
      -- Match `Screens.lean` single-line markdown-lite path (`liveProseLine`, not `liveProseLines`).
      if cache.streamPrefix.committedBytes > 0 || !cache.streamPrefix.rows.isEmpty then
        cache := { cache with streamPrefix := {} }
      if let some raw := liveProseLine theme colW width currentText then
        let (ac', shapedRows) ← shapeAndMeasureRows curAc rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc colW [raw]
        curAc := ac'
        for r in shapedRows do allRows := allRows.push r
    else
      -- Plain single-line stream text fast path
      if cache.streamPrefix.committedBytes > 0 || !cache.streamPrefix.rows.isEmpty then
        cache := { cache with streamPrefix := {} }
      let (ac', sRuns) ← shapeStreamRuns curAc rt.primaryFont sc
        { (Theme.bodyText theme) with color := theme.palette.textPrimary } currentText width
      curAc := ac'
      let (_, _, height) := wrapInlineRuns width theme.typo.lineBase sRuns
      let rowH := height + pxToSub 12
      let rowNode := WidgetNode.box
        (BoxStyle.row 0 |>.withPadding (Edges.xy (pxToSub 20) (pxToSub 6)) |>.withFixedSize colW rowH)
        [WidgetNode.text (BoxStyle.row 0 |>.withFixedSize width height) theme.typo.lineBase sRuns (some 900)]
      allRows := allRows.push { node := rowNode, height := rowH, focusIds := [] }
  else
    if cache.streamPrefix.committedBytes > 0 || !cache.streamPrefix.rows.isEmpty then
      cache := { cache with streamPrefix := {} }
  -- 4. Optional status row
  if let some c := st.selectedCard then
    let statusRaw := screenTextLine theme colW (pxToSub 21) (pxToSub 12) (pxToSub 21)
      theme.palette.textMuted (conversationStatusLabel c.status)
    let (ac', statusShaped) ← shapeWidgetTree curAc rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc statusRaw
    curAc := ac'
    allRows := allRows.push { node := statusShaped, height := pxToSub 21, focusIds := [] }
  -- 5. Exact total height + viewport spacer virtualization (bit-exact visible coordinates & focus order)
  let gap := transcriptColumnGapSub
  let mut rowsH : SubPx := 0
  for r in allRows do rowsH := rowsH + r.height
  let gapsH : SubPx := if allRows.size > 1 then (allRows.size - 1) * gap else 0
  let contentH : SubPx := pxToSub 3 + rowsH + gapsH
  let offset := (st.scroll.onLayout contentH bodyH).topSub
  let overscan := pxToSub 200
  let visTop := if offset > overscan then offset - overscan else 0
  let visBot := offset + bodyH + overscan
  let mut y : SubPx := pxToSub 3
  let mut prefixCount : Nat := 0
  let mut prefixRowsH : SubPx := 0
  let mut prefixFocusIds : Array WidgetId := #[]
  let mut visibleNodes : Array WidgetNode := #[]
  let mut suffixCount : Nat := 0
  let mut suffixRowsH : SubPx := 0
  let mut suffixFocusIds : Array WidgetId := #[]
  let mut inVisible := false
  for r in allRows do
    let yEnd := y + r.height
    if !inVisible && yEnd < visTop then
      prefixCount := prefixCount + 1
      prefixRowsH := prefixRowsH + r.height
      for fid in r.focusIds do prefixFocusIds := prefixFocusIds.push fid
    else if y > visBot then
      suffixCount := suffixCount + 1
      suffixRowsH := suffixRowsH + r.height
      for fid in r.focusIds do suffixFocusIds := suffixFocusIds.push fid
    else
      inVisible := true
      visibleNodes := visibleNodes.push r.node
    y := yEnd + gap
  let mut outRows : Array WidgetNode := #[]
  if prefixCount > 0 then
    let spH := prefixRowsH + (prefixCount - 1) * gap
    outRows := outRows.push (buildVirtualizedSpacer colW spH prefixFocusIds)
  for n in visibleNodes do outRows := outRows.push n
  if suffixCount > 0 then
    let spH := suffixRowsH + (suffixCount - 1) * gap
    outRows := outRows.push (buildVirtualizedSpacer colW spH suffixFocusIds)
  let assembled : CachedLiveTranscript := { rows := outRows.toList, contentH }
  transcriptRenderCacheRef.set (finalizedTranscriptCache cache key assembled curAc.generation)
  return (curAc, assembled)

/-- Render one frame of `DesktopState` via `OrbDesktop.buildDesktopScreen`, `Layout.layoutNode`,
`Scene.buildSceneFromLayout`, and HarfBuzz/FreeType glyph shaping (`shapeDesktopRuns` + `Text.layoutTextRun`). -/
def renderDesktopView (rt : Runtime.RuntimeState DesktopState) :
    IO (Runtime.FrameView × List Runtime.ScrollRegion) := do
  let st := rt.app
  releaseInactiveTranscriptCache rt
  let liveWindow := !rt.wayland.headless
  let theme := if liveWindow then Theme.withWindowEffects st.theme else st.theme
  let pal := theme.palette
  let sc := rt.wayland.scale120
  let (availW, availH) := rt.wayland.logicalSubSize
  let profile := (← IO.getEnv "ORB_U7_PROFILE") == some "1"
  let t0 ← IO.monoNanosNow
  let hoverRow := st.hoverTarget rt.hoveredEntity

  let (ac1, hdrRuns) ←
    shapeDesktopRuns rt.atlas.beginUploads rt.primaryFont sc (chromeTitleStyle theme)
      st.headerTitle
  let needDiffRuns := st.screen == .missionSplitDiff || (st.screen == .missionTranscript && st.sidePanelOpen)
  let (ac2, delRuns) ←
    if needDiffRuns then
      shapeDesktopRuns ac1 rt.monoFont sc
        { (Theme.codeText theme) with sizeSub := pxToSub 12, lineHeightSub := pxToSub 17, color := pal.textPrimary }
        "- webkit_web_view_load_uri(wv, orb_dev_url);"
    else pure (ac1, [])
  let (ac3, addRuns) ←
    if needDiffRuns then
      shapeDesktopRuns ac2 rt.monoFont sc
        { (Theme.codeText theme) with sizeSub := pxToSub 12, lineHeightSub := pxToSub 17, color := pal.textPrimary }
        "+ buildDesktopScreen st availW availH shapedRuns"
    else pure (ac2, [])
  let useLiveCache := st.retainsLiveTranscript && !rt.forceFullRepaint
  let (ac5, streamRuns, cachedLive?) ←
    if useLiveCache then
      let (ac', cached) ← buildCachedLiveTranscript rt ac3 theme st availW availH hoverRow
      pure (ac', [], some cached)
    else
      let streamText := if st.stream.renders > 1 then streamedText st else ""
      let streamW := transcriptTextWidth (transcriptPaneWidth st availW)
      let plainStyle := { (Theme.bodyText theme) with color := pal.textPrimary }
      if streamText.isEmpty then
        pure (ac3, [], none)
      else if streamText.contains '\n' || needsMarkdownLite streamText then
        -- Non-plain stream text takes the markdown/mermaid path in `Screens.lean`, which only
        -- checks `!_runs.streamRuns.isEmpty`. Pass a lightweight non-empty marker instead of
        -- shaping the entire string and discarding the result.
        pure (ac3, [{ style := plainStyle, glyphs := [] }], none)
      else if !rt.forceFullRepaint && canRetainPlainStream st &&
          !((← transcriptRenderCacheRef.get).context.any fun ctx => ctx.sessionId != rt.sessionId) then
        let cache ← transcriptRenderCacheRef.get
        let ps := cache.plainStream
        let sameCtx := cache.sessionId == rt.sessionId && cache.atlasGen == ac3.generation &&
          cache.isDark == theme.isDark && cache.scale120 == sc &&
          ps.width == streamW && ps.style == plainStyle &&
          ps.fontId == rt.primaryFont.fontId && ps.face == rt.primaryFont.facePtr
        if sameCtx && !ps.fullText.isEmpty && streamText == ps.fullText then
          pure (ac3, ps.fullRuns, none)
        else if sameCtx && !ps.stableText.isEmpty && streamText.startsWith ps.stableText then
          let bytes := streamText.toUTF8
          let suffix := utf8Slice bytes ps.stableText.utf8ByteSize bytes.size
          let (deltaStable, tailWord) := splitLastSpace suffix
          let (acA, deltaRuns) ←
            if deltaStable.isEmpty then pure (ac3, [])
            else shapeStreamRuns ac3 rt.primaryFont sc plainStyle deltaStable streamW
          let (acB, tailRuns) ←
            if tailWord.isEmpty then pure (acA, [])
            else shapeStreamRuns acA rt.primaryFont sc plainStyle tailWord streamW
          let nextStableRuns := ps.stableRuns ++ deltaRuns
          let nextStableText := ps.stableText ++ deltaStable
          let combined := nextStableRuns ++ tailRuns
          let nextPs := { ps with
            stableText := nextStableText, stableRuns := nextStableRuns
            fullText := streamText, fullRuns := combined }
          transcriptRenderCacheRef.set (finalizedPlainStream cache nextPs acB.generation)
          pure (acB, combined, none)
        else
          let (stable, tailWord) := splitLastSpace streamText
          let (acA, stableRuns) ←
            if stable.isEmpty then pure (ac3, [])
            else shapeStreamRuns ac3 rt.primaryFont sc plainStyle stable streamW
          let (acB, tailRuns) ←
            if tailWord.isEmpty then pure (acA, [])
            else shapeStreamRuns acA rt.primaryFont sc plainStyle tailWord streamW
          let runs := stableRuns ++ tailRuns
          let nextPs : CachedPlainStream :=
            { width := streamW, style := plainStyle, fontId := rt.primaryFont.fontId
              face := rt.primaryFont.facePtr, stableText := stable, stableRuns
              fullText := streamText, fullRuns := runs }
          let base : TranscriptRenderCache := {
            sessionId := rt.sessionId, atlasGen := ac3.generation, isDark := theme.isDark, scale120 := sc }
          transcriptRenderCacheRef.set (finalizedPlainStream base nextPs acB.generation)
          pure (acB, runs, none)
      else
        let (ac', runs) ← shapeStreamRuns ac3 rt.primaryFont sc plainStyle streamText streamW
        pure (ac', runs, none)

  let shapedRuns : ShapedScreenRuns := {
    headerTitleRuns := hdrRuns
    streamRuns := streamRuns
    diffDelRuns := delRuns
    diffAddRuns := addRuns
    cachedLiveTranscript := cachedLive?
  }

  let widgetRootRaw := buildDesktopScreen st availW availH shapedRuns liveWindow hoverRow
  let skipId : Option WidgetId := if cachedLive?.isSome then some transcriptViewportId else none
  let (ac6, widgetRoot) ← shapeWidgetTreeWithSkip ac5 rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc skipId widgetRootRaw st.imeCursorHidden
  let layoutRoot := widgetRoot.toLayoutNode
  let t1 ← IO.monoNanosNow
  let rootBox := layoutNode sc rt.focus.owner pal.focusRing 0 0 availW availH layoutRoot
  let t2 ← IO.monoNanosNow
  -- This backend diffs paint commands; it does not consume per-node fingerprints.
  let sceneOut := buildSceneFromLayout sc rt.focus theme widgetRoot rootBox (recordNodes := false) (focusVisible := rt.focusVisible)
  if profile then IO.eprintln s!"u7-view-ns {t1-t0} {t2-t1} {(← IO.monoNanosNow)-t2}"
  let winClipRect := rt.viewportDeviceRect
  let winRad := scaleSubPx sc (pxToSub 12)
  let winRadii : Nat × Nat × Nat × Nat := (winRad, winRad, winRad, winRad)
  let clipOverlay (prims : Scene) : Scene :=
    if liveWindow then #[.clipPushRounded winClipRect winRadii] ++ prims ++ #[.clipPop] else prims
  let scenePrims : Scene :=
    if st.screen == .missionTranscript || st.screen == .missionSplitDiff then
      let paneW := transcriptPaneWidth st availW
      let fadeRect : Rect := {
        x := Int.ofNat (scaleSubPx sc st.sidebarWidth),
        y := Int.ofNat (scaleSubPx sc chromeHeaderHeightSub),
        w := Int.ofNat (scaleSubPx sc paneW),
        h := Int.ofNat (scaleSubPx sc (pxToSub 14))
      }
      sceneOut.prims ++ #[Prim.linear fadeRect pal.canvas (withAlpha pal.canvas 0) 180 0]
    else sceneOut.prims
  if let some menu := st.missionMenu then
    let w := min availW (pxToSub (if menu.page == .picker .model then 440 else 228))
    let count := min (max 1 ((availH - pxToSub 10) / pxToSub 26)) (missionMenuRows st menu).length
    let h := min availH (pxToSub (10 + 26 * count))
    let left := max 0 (min menu.x (availW - w : Nat))
    let top := max 0 (min menu.y (availH - h : Nat))
    let raw := buildMissionMenu st menu w count
    let (ac7, widget) ← shapeWidgetTreeWithSkip ac6 rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc none raw st.imeCursorHidden
    let box := layoutNode sc rt.focus.owner pal.focusRing left top w h widget.toLayoutNode
    let overlay := buildSceneFromLayout sc rt.focus theme widget box (recordNodes := false) (focusVisible := rt.focusVisible)
    let outside : Rect := { x := 0, y := 0, w := availW, h := availH }
    return ((ac7.finishUploads, if liveWindow then 0 else pal.canvas, scenePrims ++ clipOverlay overlay.prims,
      runningRowRegions st sceneOut.hitRegionsSub ++ (719, outside) :: overlay.hitRegionsSub, overlay.focusableOrder), [])
  if let .searchPalette spec := st.modal then
    let overRaw := buildSearchModalOverlay theme availW availH spec st.searchFilterTab
      st.searchProjectFilter st.searchTimeFilter st.searchSortOrder (!st.liveData) st.searchBuffer
    let (ac7, overWidget) ← shapeWidgetTreeWithSkip ac6 rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc none overRaw st.imeCursorHidden
    let overBox := layoutNode sc none pal.focusRing 0 0 availW availH overWidget.toLayoutNode
    let overScene := buildSceneFromLayout sc rt.focus theme overWidget overBox (recordNodes := false) (focusVisible := rt.focusVisible)
    let clearColor := if liveWindow then 0x00000000 else pal.canvas
    let outside : Rect := { x := 0, y := 0, w := availW, h := availH }
    let modalPrims :=
      let inner := scenePrims ++ #[.backdropBlur (scaleSubPx sc (pxToSub 6))] ++ overScene.prims
      if liveWindow then
        #[.clipPushRounded winClipRect winRadii, .layerPush 255] ++ inner ++ #[.layerPop, .clipPop]
      else inner
    return ((ac7.finishUploads, clearColor, modalPrims,
      runningRowRegions st sceneOut.hitRegionsSub ++ (searchBackdropId, outside) :: overScene.hitRegionsSub,
      overScene.focusableOrder), [])
  if !st.writeError.isEmpty then
    let w := min availW (pxToSub 440)
    let h := pxToSub 40
    let notice := buildToastWidget theme w { id := 904, kind := .warning, title := st.writeError, dismissButtonId := some 914 }
    let (ac7, widget) ← shapeWidgetTree ac6 rt.primaryFont rt.monoFont rt.boldFont rt.mediumFont rt.semiboldFont sc notice
    let box := layoutNode sc rt.focus.owner pal.focusRing (availW - w - pxToSub 8 : Nat)
      (availH - chromeComposerHeightSub - h - pxToSub 8 : Nat) w h widget.toLayoutNode
    let overlay := buildSceneFromLayout sc rt.focus theme widget box (recordNodes := false) (focusVisible := rt.focusVisible)
    return ((ac7.finishUploads, if liveWindow then 0 else pal.canvas, scenePrims ++ clipOverlay overlay.prims,
      sceneOut.hitRegionsSub ++ overlay.hitRegionsSub, sceneOut.focusableOrder ++ overlay.focusableOrder), scrollRegionsOf widgetRoot rootBox)
  else
    let clearColor := if liveWindow then 0x00000000 else pal.canvas
    return ((ac6.finishUploads, clearColor, scenePrims, sceneOut.hitRegionsSub, sceneOut.focusableOrder),
      scrollRegionsOf widgetRoot rootBox)

def renderDesktopFrame (rt : Runtime.RuntimeState DesktopState) : IO Runtime.FrameView :=
  Prod.fst <$> renderDesktopView rt

/-- `stepDesktopEvent` for the window `rt` currently has. -/
def desktopReducer (rt : Runtime.RuntimeState DesktopState) :
    DesktopState → Event → DesktopState × Damage :=
  let regions := rt.scrollRegions
  let scale := rt.wayland.scale120
  let viewport := rt.viewportDeviceRect
  fun st ev => Id.run do
    let st := match ev with
      | .pointerButton x y 0x110 true =>
        if st.modal == .none && st.missionMenu.isNone && st.writeRequest.isNone && st.screen == .machinesFleet then
          match hitTest rt.hitRegions x y with
          | some hid =>
            if hid >= liveMachineWidgetId 0 && hid < 600000 then
              let idx := hid - liveMachineWidgetId 0
              let paintedId? :=
                if !st.paintedFleetMachineIds.isEmpty then st.paintedFleetMachineIds[idx]?
                else (st.fleetMachines[idx]?).map (·.machineId)
              { st with pressedFleetMachine := paintedId?.map (idx, ·) }
            else { st with pressedFleetMachine := none }
          | none => { st with pressedFleetMachine := none }
        else st
      | .pointerButton x y 0x110 false =>
        match st.pressedFleetMachine with
        | some (pIdx, _) =>
          if hitTest rt.hitRegions x y != some (liveMachineWidgetId pIdx) then
            { st with pressedFleetMachine := none }
          else st
        | none => st
      | .pointerLeave | .windowFocus false => { st with pressedFleetMachine := none }
      | _ => st
    let cloud := st.screen == .cloud
    let canEdit := st.modal == .none && st.missionMenu.isNone && st.writeRequest.isNone &&
      (!st.liveData || st.hasLiveConnection) && (!cloud || st.cloudCanCreate || st.cloudAllows "send")
    let owner := (st.screen, st.openMission, st.cloudMission)
    -- Only motion and its passive metadata keep the grab. In particular a
    -- synthesized activation, Enter, Escape, secondary press or focus loss ends it.
    let keep := match ev with
      | .pointerMove .. | .time .. | .modifiers .. | .scroll .. | .scrollStop .. => true
      | _ => false
    let st := if st.composerDragOwner.isSome &&
        (!keep || !canEdit || st.composerDragOwner != some owner) then
        { st with composerDragOwner := none } else st
    let point := match ev with
      | .pointerButton x y 0x110 true => some (x, y, true)
      | .pointerMove x y => if st.composerDragOwner.isSome then some (x, y, false) else none
      | _ => none
    if let some (x, y, press) := point then
      if canEdit then
        if let some region := regions.find? (·.id == Widgets.composerViewportId) then
          let composer := if cloud then st.cloudDraft else st.composer
          if !press || (hitTest rt.hitRegions x y == some composer.composerWidgetId && region.bounds.contains x y) then
            -- Runtime handles keyboard focus. Preserve the app's normal press
            -- handling too, and repaint a newly focused but unchanged caret.
            let (base, damage) := if press then stepDesktopEvent scale viewport st ev else (st, none)
            if base.modal != .none || base.missionMenu.isSome || base.writeRequest.isSome ||
                (base.screen, base.openMission, base.cloudMission) != owner then return (base, damage)
            let rx := x - region.bounds.x - pxToSub 2
            let ry := y - region.bounds.y + region.offsetY
            let rows := editorRows region.textLines (composer.text.length + composer.imePreeditText.length)
            let next := if press then composer.clickAt rows rx ry else composer.dragTo rows rx ry
            let updated := if cloud then { base with cloudDraft := next } else { base with composer := next }
            return ({ updated with composerDragOwner := some owner },
              if press || next != composer then some viewport else damage)
        else if !press then return ({ st with composerDragOwner := none }, none)
    if let .key key mods state := ev then
      if state != .released then
        if let .searchPalette spec := st.modal then
          if rt.focus.owner == some spec.inputWidgetId then
            if let some res := stepSearchEditKey viewport st spec key mods then
              return res
        else if !st.liveData && st.screen == .settingsGeneral && rt.focus.owner == some settingsApiUrlId then
          if let some buf := st.settingsApiUrl.editKey? key mods then
            return ({ st with settingsApiUrl := buf }, if buf == st.settingsApiUrl then none else some viewport)
        else if rt.focus.owner == some 1 && (!st.liveData || (st.hasLiveConnection && st.writeRequest.isNone)) then
          if let some menu := st.missionMenu then
            if menu.page == .rename || menu.page == .draftDirectory then
              if let some draft := menu.draft.editKey? key mods then
                return ({ st with missionMenu := some { menu with draft } }, if draft == menu.draft then none else some viewport)
          else if canEdit && (cloud || !st.liveData || st.openMission.isSome ||
              st.screen == .controlEmpty || st.screen == .controlPopulated) then
            let draft := if cloud then st.cloudDraft else st.composer
            let rows := if key == 0xff52 || key == 0xff54 then
                match regions.find? (·.id == Widgets.composerViewportId) with
                | some r => editorRows r.textLines draft.text.length
                | none => []
              else []
            if let some composer := draft.editKey? key mods rows then
              if cloud then
                let attempt := if composer.text == draft.text then st.cloudAttempt else ""
                return ({ st with cloudDraft := composer, cloudAttempt := attempt }, some viewport)
              let dmg : Damage :=
                if composer == st.composer then none
                else if st.screen == .missionTranscript || st.screen == .missionSplitDiff then
                  some (composerDamageRect scale viewport st.sidebarWidth)
                else some viewport
              return ({ st with composer }, dmg)
    if !st.liveData && st.screen == .settingsGeneral && rt.focus.owner == some settingsApiUrlId then
      match ev with
      | .text .. | .imeBatch .. | .preedit .. =>
        let buf := editComposition st.settingsApiUrl ev
        return ({ st.withImeVisibility ev with settingsApiUrl := buf }, if buf == st.settingsApiUrl then none else some viewport)
      | .composerReturn _ =>
        return (st, none)
      | _ => pure ()
    if let .pointerMove x y := ev then
      return (st, st.sidebarHoverDamage rt.hitRegions scale rt.hoveredEntity (hitTest rt.hitRegions x y))
    if let .pointerLeave := ev then
      return (st, st.sidebarHoverDamage rt.hitRegions scale rt.hoveredEntity none)
    if let .activate id := ev then
      if st.hasLiveConnection && st.missionMenu.isNone && st.writeRequest.isNone then
        if id == draftDirectoryPickerId && st.openMission.isNone then
          let some (_, r) := rt.hitRegions.find? (fun (entry : EntityId × Rect) => entry.1 == id) | return (st, none)
          let draft : Widgets.ComposerBuffer := { text := st.draftDirectory, cursorOffset := st.draftDirectory.length }
          let menu : MissionMenu := { mission := "", x := r.x, y := r.bottom, trigger := id, page := .draftDirectory, draft, browsePath := st.draftDirectory }
          return ({ st.clearAllPreedit with missionMenu := some menu }, some viewport)
        if id == 714 || (id == draftProjectPickerId && st.openMission.isNone) then
          let some (_, r) := rt.hitRegions.find? (fun (entry : EntityId × Rect) => entry.1 == id) | return (st, none)
          return ({ st.clearAllPreedit with missionMenu := some { mission := st.openMission.getD "", x := r.x, y := r.bottom, trigger := id, page := if id == draftProjectPickerId then .draftProject else .settings } }, some viewport)
        if let some field := settingTrigger id then
          let some (_, r) := rt.hitRegions.find? (fun (entry : EntityId × Rect) => entry.1 == id) | return (st, none)
          let st := if field == .machine then { st with launchMachines := none, launchMachinesFailed := false } else st
          return ({ st.clearAllPreedit with missionMenu := some {
            mission := st.openMission.getD "", x := r.x, y := r.bottom, trigger := id,
            page := .picker field } }, some viewport)
    let menuTarget : Option (EntityId × Int × Int) := match ev with
      | .pointerButton x y 0x111 true => (hitTest rt.hitRegions x y).map fun id => (id, x, y)
      | .key key mods .pressed =>
        if key == 0xff67 || (key == 0xffc7 && mods == 1) then do
          let id ← rt.focus.owner
          let (_, bounds) ← rt.hitRegions.find? (fun (entry : EntityId × Rect) => entry.1 == id)
          pure (id, bounds.x, bounds.bottom)
        else none
      | _ => none
    if let some (id, x, y) := menuTarget then
      if st.hasLiveConnection && st.missionMenu.isNone && st.writeRequest.isNone then
        let some row := st.sidebarRows.find? (·.widgetId == id) | return (st, none)
        let previous := st
        let st := contextSelection st row.rowId
        let group := st.multiRows.length > 1 && st.multiRows.contains row.rowId
        let mixed := group && st.multiRows.any fun r => !r.startsWith "mission:"
        if row.kind != "mission" && !mixed then return (st, if previous.multiRows == st.multiRows then none else some viewport)
        let mid := (row.rowId.drop 8).toString
        let targets := if group then
            st.multiRows.filterMap fun r => if r.startsWith "mission:" then some (r.drop 8).toString else none
          else [mid]
        return ({ st.clearAllPreedit with missionMenu := some { mission := mid, x, y, trigger := id, targets, mixed } }, some viewport)
    if let .key key mods state := ev then
      if state != .released && mods == 0 && (key == 0xff55 || key == 0xff56) &&
          st.missionMenu.isNone && st.modal == .none &&
          st.composer.imePreeditText.isEmpty &&
          (st.screen == .missionTranscript || st.screen == .missionSplitDiff) then
        if let some r := regions.find? (·.id == transcriptViewportId) then
          let h := r.bounds.h.toNat
          let content := r.limitY + h
          let stepSub : Int := Int.ofNat (max (pxToSub 120) (h * 4 / 5))
          let dy : Int := if key == 0xff55 then -stepSub else stepSub
          let damage := some (roundRectOut scale r.bounds)
          if st.liveData then
            let some st' := stepTranscriptScroll st content h dy | return (st, none)
            return (st', damage)
          else
            let current := if !st.scrolledManually then { pinned := false, topSub := 0 } else st.scroll.onLayout content h
            let next := current.onUserScroll content h dy
            if next == current && st.scrolledManually then return (st, none)
            return ({ st with scroll := next, scrolledManually := true }, damage)
    if let .scrollTo regionId targetY := ev then
      if st.missionMenu.isNone && st.modal == .none then
        let some r := regions.find? (·.id == regionId) | return (st, none)
        return applyScrollRegionTo scale r.id r.bounds r.limitY r.offsetY targetY st
    if let .scroll x y _ dy := ev then
      if st.missionMenu.isNone && st.modal == .none then
        let some r := regions.find? (fun r => r.bounds.contains x y) | return (st, none)
        let h := r.bounds.h.toNat
        let content := r.limitY + h
        let damage := some (roundRectOut scale r.bounds)
        if r.id == Widgets.composerViewportId then
          let draft := if st.screen == .cloud then st.cloudDraft else st.composer
          let top := scrollStep content h (draft.wheelTop.getD r.offsetY) dy
          return applyScrollRegionTo scale r.id r.bounds r.limitY r.offsetY top st
        if r.id == rosterViewportId then
          let top := scrollStep content h (min r.limitY st.rosterTopSub) dy
          if top == st.rosterTopSub then return (st, none)
          return ({ st with rosterTopSub := top }, damage)
        if r.id == fleetViewportId && (st.screen == .machinesFleet || st.screen == .inference) then
          let top := scrollStep content h (min r.limitY st.fleetTopSub) dy
          if top == st.fleetTopSub then return (st, none)
          return ({ st with fleetTopSub := top }, damage)
        if r.id == transcriptViewportId && (st.screen == .missionTranscript || st.screen == .missionSplitDiff) then
          if st.liveData then
            let some st' := stepTranscriptScroll st content h dy | return (st, none)
            return (st', damage)
          else
            let current := if !st.scrolledManually then { pinned := false, topSub := 0 } else st.scroll.onLayout content h
            let next := current.onUserScroll content h dy
            if next == current && st.scrolledManually then return (st, none)
            return ({ st with scroll := next, scrolledManually := true }, damage)
    return stepDesktopEvent scale viewport st ev

/-- Render one `(ScreenId, isDark, scale120)` configuration to `outFile`, verifying that
Frame 1 renders (`framesRendered == 1`) and Frame 2 skips redraw when quiescent (`quiescentSkips >= 1`). -/
def renderSingleGoldenToFile (width height : Nat) (scr : ScreenId) (isDark : Bool) (scale120 : Nat)
    (outFile : System.FilePath) : IO Bool := do
  let cfg : Runtime.RuntimeConfig := {
    headlessGolden := some outFile
    width := width
    height := height
    scale120 := scale120
    darkTheme := isDark
    maxFrames := 2
  }
  let initSt := DesktopState.forScreen scr isDark scale120
  let rt0Raw ← Runtime.initRuntime cfg initSt
  let rt0 := { rt0Raw with focus := initSt.initialFocusState }
  let mut rt ← Runtime.stepFrame rt0 (desktopReducer rt0) renderDesktopFrame
  rt ← Runtime.stepFrame rt (desktopReducer rt) renderDesktopFrame
  if rt.framesRendered != 1 || rt.quiescentSkips < 1 then
    IO.eprintln s!"Quiescence check failed for {scr.goldenFileName isDark scale120}: frames={rt.framesRendered}, skips={rt.quiescentSkips}"
    Runtime.shutdownRuntime rt
    return false
  if let some parent := outFile.parent then
    IO.FS.createDirAll parent
  Vulkan.writeFramebufferPNG rt.vulkan outFile
  Runtime.shutdownRuntime rt
  return true

/-- Render all 36 canonical golden PNGs (`9 screens × 2 themes × 2 scales`) into `outDir`. -/
def renderAll36Goldens (width height : Nat) (outDir : System.FilePath) : IO UInt32 := do
  IO.FS.createDirAll outDir
  let themes : List Bool := [true, false]
  let scales : List Nat := [120, 240]
  let mut count : Nat := 0
  for scr in ScreenId.all do
    for isDark in themes do
      for sc in scales do
        let fname := scr.goldenFileName isDark sc
        let fpath := outDir / fname
        let ok ← renderSingleGoldenToFile width height scr isDark sc fpath
        if !ok then
          return 1
        count := count + 1
  IO.println s!"Rendered {count}/36 golden PNGs to {outDir}"
  return 0

/-- Synthetic translucent all-primitives parity fixture (rendered on `clearColor = 0x00000000`)
exercising every GPU/CPU primitive kind `0..7`: solid & translucent `.quad`/`.rrect` with
asymmetric borders, compute `.shadow`, monochrome & premultiplied color `.glyph` across
`pageIdx = 0` and `pageIdx = 1`, `.mask` on `pageIdx = 1`, `.image`, angled `.linear` gradients
(`0°`, `45°`, `90°`, `180°`), nested `clipPushRounded`, nested `layerPush`/`layerPop`, and
`.backdropBlur`. -/
def buildAllPrimitivesFixture : Nat × Nat × Color × Text.GlyphAtlasCache × Scene := Id.run do
  let w := 512
  let h := 384
  -- Build a 2-page atlas: page 0 holds an R8 monochrome glyph (16×16); page 1 holds a
  -- premultiplied color glyph (16×16) and a coverage mask (16×16).
  let mut monoPix := ByteArray.emptyWithCapacity (16 * 16)
  for y in [:16] do
    for x in [:16] do
      let cov : UInt8 := if x >= 2 && x < 14 && y >= 2 && y < 14 && (x == 3 || y == 3 || x == 12 || y == 8) then 255 else if x >= 1 && x < 15 && y >= 1 && y < 15 then 96 else 0
      monoPix := monoPix.push cov
  let rgMono : Text.RasterizedGlyph := {
    width := 16, height := 16, bearingX := 0, bearingY := 14, format := 1, isColor := false, pixels := monoPix
  }
  -- Premultiplied BGRA color glyph (FreeType FT_PIXEL_MODE_BGRA format)
  let mut colorPix := ByteArray.emptyWithCapacity (16 * 16 * 4)
  for y in [:16] do
    for x in [:16] do
      let dx := (x : Int) - 8
      let dy := (y : Int) - 8
      let d2 := dx * dx + dy * dy
      let (b, g, r, a) : UInt8 × UInt8 × UInt8 × UInt8 :=
        if d2 <= 25 then (40, 180, 230, 255)
        else if d2 <= 49 then (20, 90, 115, 128)
        else (0, 0, 0, 0)
      colorPix := colorPix.push b |>.push g |>.push r |>.push a
  let rgColor : Text.RasterizedGlyph := {
    width := 16, height := 16, bearingX := 0, bearingY := 14, format := 4, isColor := true, pixels := colorPix
  }
  let p0 := (Text.AtlasPageBuffer.create 1024 1024).blitGlyph ⟨4, 4, 16, 16⟩ rgMono
  let p1 := ((Text.AtlasPageBuffer.create 1024 1024).blitGlyph ⟨8, 8, 16, 16⟩ rgColor).blitGlyph ⟨32, 8, 16, 16⟩ rgMono
  let atlas : Text.GlyphAtlasCache := {
    pageWidth := 1024, pageHeight := 1024, pad := 1
    pages := #[p0, p1]
    gpuDirtyRects := #[(0, ⟨4, 4, 16, 16⟩), (1, ⟨8, 8, 16, 16⟩), (1, ⟨32, 8, 16, 16⟩)]
  }
  let scene : Scene := #[
    -- Translucent base panel with rounded corners
    .quad ⟨16, 16, 480, 352⟩ 0x161B22E0 14 1 0x30363DFF,
    -- Asymmetric rrect with per-corner radii and per-side borders
    .rrect ⟨32, 32, 180, 90⟩ 0x1F2937CC (16, 4, 20, 8) (2, 4, 1, 3) 0x58A6FFFF,
    -- Angled CSS linear gradients (0°, 45°, 90°, 180°)
    .linear ⟨228, 32, 60, 40⟩ 0xE05252FF 0x3B82F6FF 0 6,
    .linear ⟨296, 32, 60, 40⟩ 0x22C55EFF 0xA855F7FF 45 8,
    .linear ⟨364, 32, 60, 40⟩ 0xF59E0BFF 0x06B6D4FF 90 10,
    .linear ⟨432, 32, 52, 40⟩ 0xEC4899CC 0x14B8A6CC 180 4,
    -- Compute-blurred drop shadow + card
    .shadow ⟨48, 148, 160, 96⟩ 0x00000099 12 10,
    .quad ⟨48, 148, 160, 96⟩ 0x252D38FF 12 1 0x4B5563FF,
    -- Monochrome glyph (page 0), color glyph (page 1), mask (page 1), and rounded image placeholder
    .glyph ⟨4, 4, 16, 16⟩ ⟨64, 168, 16, 16⟩ 0xF3F4F6FF false 0,
    .glyph ⟨8, 8, 16, 16⟩ ⟨92, 168, 16, 16⟩ 0xFFFFFFCC true 1,
    .mask 1 ⟨32, 8, 16, 16⟩ ⟨120, 168, 16, 16⟩ 0x58A6FFEE,
    .image 0 ⟨0, 0, 0, 0⟩ ⟨148, 168, 44, 32⟩ 8,
    -- Backdrop blur region followed by nested rounded clip + nested opacity layer
    .backdropBlur 3,
    .clipPushRounded ⟨232, 136, 240, 210⟩ (18, 18, 18, 18),
    .quad ⟨220, 124, 264, 234⟩ 0x1E293BD8 0 0 0,
    .layerPush 176,
    .quad ⟨252, 156, 120, 72⟩ 0x38BDF8FF 10 2 0xFFFFFFFF,
    .layerPush 160,
    .quad ⟨296, 196, 140, 96⟩ 0xF472B6FF 12 0 0,
    .glyph ⟨8, 8, 16, 16⟩ ⟨312, 212, 16, 16⟩ 0xFFFFFFFF true 1,
    .layerPop,
    .layerPop,
    .clipPop
  ]
  return (w, h, 0x00000000, atlas, scene)

/-- Render all 36 canonical screens via headless offscreen Vulkan readback (`--gpu-readback`). -/
def renderAll36GpuReadback (width height : Nat) (gpuMode : Vulkan.GpuModeRequest)
    (outDir : System.FilePath) (screenOpt : Option ScreenId) : IO UInt32 := do
  IO.FS.createDirAll outDir
  let enableVal := (← IO.getEnv "ORB_LEANUI_VK_VALIDATION") == some "1"
  let effMode ← Vulkan.resolveGpuMode gpuMode
  let rbInit ← match ← Vk.createOffscreenReadback enableVal with
    | .error e =>
      IO.eprintln s!"gpu-readback: failed to create Vulkan offscreen context: {e}"
      return 1
    | .ok ctx => pure ctx
  let rbRef ← IO.mkRef rbInit
  try
    let screens := match screenOpt with | some s => [s] | none => ScreenId.all
    let themes : List Bool := [true, false]
    let scales : List Nat := [120, 240]
    let mut count : Nat := 0
    for scr in screens do
      for isDark in themes do
        for sc in scales do
          let cfg : Runtime.RuntimeConfig := {
            headless := true, width, height, scale120 := sc, darkTheme := isDark, maxFrames := 1
          }
          let initSt := DesktopState.forScreen scr isDark sc
          let rt0Raw ← Runtime.initRuntime cfg initSt
          let rt0 := { rt0Raw with focus := initSt.initialFocusState }
          let (atlas, clearColor, scene, _, _) ← renderDesktopFrame rt0
          let (bw, bh) := rt0.wayland.deviceBufferSize
          let curRb ← rbRef.get
          let pixels ←
            if effMode == .present then
              let (cpuFb, _) := Vulkan.rasterizeScene bw bh clearColor atlas scene
              match ← Vk.renderOffscreenPresent curRb bw bh cpuFb with
              | .error e =>
                Runtime.shutdownRuntime rt0
                IO.eprintln s!"gpu-readback(present) failed: {e}"
                return 1
              | .ok (rb', px) => rbRef.set rb'; pure px
            else
              match ← Vk.renderOffscreenInstanced curRb bw bh clearColor atlas scene true with
              | (rb', .error e) =>
                rbRef.set rb'
                Runtime.shutdownRuntime rt0
                IO.eprintln s!"gpu-readback(instanced) failed: {e}"
                return 1
              | (rb', .ok px) => rbRef.set rb'; pure px
          Runtime.shutdownRuntime rt0
          let fpath := outDir / scr.goldenFileName isDark sc
          IO.FS.writeBinFile fpath (Vulkan.encodeRGBA8ToPNG bw bh pixels)
          count := count + 1
    let finalRb ← rbRef.get
    IO.println s!"Rendered {count} GPU readback PNGs ({finalRb.dev.deviceName}) to {outDir}"
    return 0
  finally
    Vk.destroyOffscreenReadback (← rbRef.get)

/-- Render the synthetic translucent all-primitives fixture on CPU or GPU readback. -/
def renderAllPrimsFixture (useGpu : Bool) (gpuMode : Vulkan.GpuModeRequest)
    (outPath : System.FilePath) : IO UInt32 := do
  let (w, h, clearColor, atlas, scene) := buildAllPrimitivesFixture
  if let some parent := outPath.parent then IO.FS.createDirAll parent
  if !useGpu then
    let (fb, _) := Vulkan.rasterizeScene w h clearColor atlas scene
    IO.FS.writeBinFile outPath (Vulkan.encodeRGBA8ToPNG w h fb)
    IO.println s!"Rendered CPU all-primitives fixture to {outPath}"
    return 0
  let effMode ← Vulkan.resolveGpuMode gpuMode
  let enableVal := (← IO.getEnv "ORB_LEANUI_VK_VALIDATION") == some "1"
  let rbInit ← match ← Vk.createOffscreenReadback enableVal with
    | .error e => IO.eprintln s!"gpu-readback-all-prims failed: {e}"; return 1
    | .ok ctx => pure ctx
  let rbRef ← IO.mkRef rbInit
  try
    let curRb ← rbRef.get
    let res ←
      if effMode == .present then
        let (cpuFb, _) := Vulkan.rasterizeScene w h clearColor atlas scene
        Vk.renderOffscreenPresent curRb w h cpuFb
      else
        let (rb', r) ← Vk.renderOffscreenInstanced curRb w h clearColor atlas scene true
        rbRef.set rb'
        pure (r.map (rb', ·))
    match res with
    | .error e => IO.eprintln s!"gpu-readback-all-prims render failed: {e}"; return 1
    | .ok (rb', px) =>
      rbRef.set rb'
      IO.FS.writeBinFile outPath (Vulkan.encodeRGBA8ToPNG w h px)
      IO.println s!"Rendered GPU ({rb'.dev.deviceName}) all-primitives fixture to {outPath}"
      return 0
  finally
    Vk.destroyOffscreenReadback (← rbRef.get)

/-- Read private anonymous heap (`RssAnon` in KiB) from `/proc/self/status` on Linux. -/
private def readRssAnonKiB : IO Nat := do
  try
    let content ← IO.FS.readFile "/proc/self/status"
    for line in content.splitOn "\n" do
      if line.startsWith "RssAnon:" then
        let parts := (line.drop 8).toString.splitOn " " |>.filter (· != "")
        if let some numStr := parts.head? then
          return numStr.toNat?.getD 0
    return 0
  catch _ => return 0

/-- Format microseconds as milliseconds with two zero-padded decimals (`10050` -> `10.05`). -/
def fmtMs (us : Nat) : String :=
  let frac := (us % 1000) / 10
  s!"{us / 1000}.{if frac < 10 then "0" else ""}{frac}"

/-- Live-compositor WSI benchmark (`--bench-wsi <iterations>`): opens a real Wayland window on
`$WAYLAND_DISPLAY`, waits for initial `xdg_surface.configure`, drives `iterations` streamed frames
through the active backend (`vkInstanced`, `vkPresent`, or `cpuShm` fallback), checks quiescence,
and prints structured JSON metrics. -/
def runWsiBench (cfg : Runtime.RuntimeConfig) (iterations : Nat) : IO UInt32 := do
  let iters := max 1 iterations
  let initSt := DesktopState.forScreen .missionTranscript cfg.darkTheme cfg.scale120
  let t0 ← IO.monoNanosNow
  let rt0 ← Runtime.openWindowRuntime cfg "orb-desktop-bench-wsi" initSt
  let rtRef ← IO.mkRef { rt0 with focus := initSt.initialFocusState }
  try
    let mut rt ← rtRef.get
    -- Wait for initial xdg_surface.configure (up to ~5s)
    let mut waitSteps := 0
    while !rt.wayland.configured && waitSteps < 500 do
      Wayland.waitEvents rt.wayland
      let (wl, evs) ← Wayland.pumpEvents rt.wayland
      rt := { rt with wayland := wl }
      for ev in evs do rt := rt.stepEvent (desktopReducer rt) ev
      rtRef.set rt
      waitSteps := waitSteps + 1
    if !rt.wayland.configured then
      IO.eprintln "bench-wsi: compositor never sent xdg_surface.configure"
      return 1
    -- Initial frame
    let rendered0 := rt.framesRendered
    rt ← Runtime.stepFrameWithRegions rt desktopReducer renderDesktopView
    if rt.framesRendered != rendered0 && rt.vulkan.backend == .cpuShm then
      let wl ← Wayland.present rt.wayland rt.vulkan.framebuffer rt.vulkan.lastUploadedDirtyRect
      rt := { rt with wayland := wl, presentCount := rt.presentCount + 1 }
    rtRef.set rt
    let coldUs := ((← IO.monoNanosNow) - t0) / 1000

    let mut frameTimesUs : Array Nat := #[]
    for idx in [:iters] do
      let (nextSt, streamDmg) :=
        applyStreamFrame rt.wayland.scale120 rt.viewportDeviceRect rt.app
          [s!" wsi frame {idx}", " gpu swapchain benchmark"]
      let dmg := match streamDmg with
        | none => rt.damage
        | some d => Damage.add rt.damage d
      rt := { rt with app := nextSt, damage := dmg, wayland := { rt.wayland with configurePendingCommit := true } }
      let f0 ← IO.monoNanosNow
      let prevR := rt.framesRendered
      rt ← Runtime.stepFrameWithRegions rt desktopReducer renderDesktopView
      if rt.framesRendered != prevR && rt.vulkan.backend == .cpuShm then
        let presentDirty : Option Rect :=
          if rt.vulkan.lastDamagePixels == 0 then some ⟨0, 0, 0, 0⟩
          else rt.vulkan.lastUploadedDirtyRect
        let wl ← Wayland.present rt.wayland rt.vulkan.framebuffer presentDirty
        rt := { rt with wayland := wl, presentCount := rt.presentCount + 1 }
      rtRef.set rt
      let f1 ← IO.monoNanosNow
      frameTimesUs := frameTimesUs.push ((f1 - f0) / 1000)

    -- Quiescence check: no damage -> 0 extra redraws
    let beforeQuiescent := rt.framesRendered
    rt ← Runtime.stepFrameWithRegions rt desktopReducer renderDesktopView
    rtRef.set rt
    let quiescentRedraws := rt.framesRendered - beforeQuiescent
    let rssAnonKiB ← readRssAnonKiB
    let sorted := frameTimesUs.qsort (· < ·)
    let p50Us := sorted[sorted.size / 2]?.getD 0
    let p99Us := sorted[min ((sorted.size * 99) / 100) (sorted.size - 1)]?.getD 0
    let backendStr := match rt.vulkan.backend with
      | .cpuShm => "cpuShm"
      | .vkPresent => "vkPresent"
      | .vkInstanced => "vkInstanced"
    let escJson (s : String) : String :=
      s.replace "\\" "\\\\" |>.replace "\"" "\\\"" |>.replace "\n" "\\n" |>.replace "\r" "\\r"
    let fallbackStr := escJson (rt.vulkan.fallbackReason.getD "")
    let icdStr := escJson rt.vulkan.icdName
    let errors : Nat := if quiescentRedraws == 0 && rt.presentCount >= iters then 0 else 1
    IO.println s!"\{\"backend\": \"{backendStr}\", \"icd_name\": \"{icdStr}\", \"present_mode\": {rt.vulkan.presentMode}, \"fallback_reason\": \"{fallbackStr}\", \"cold_ms\": {fmtMs coldUs}, \"frame_p50_ms\": {fmtMs p50Us}, \"frame_p99_ms\": {fmtMs p99Us}, \"frames_rendered\": {rt.framesRendered}, \"present_count\": {rt.presentCount}, \"quiescent_redraws\": {quiescentRedraws}, \"recreates\": {rt.vulkan.swapchainRecreates}, \"gpu_allocated_bytes\": {rt.vulkan.gpuAllocatedBytes}, \"rss_anon_kib\": {rssAnonKiB}, \"width\": {rt.vulkan.width}, \"height\": {rt.vulkan.height}, \"error_count\": {errors}}"
    return (if errors == 0 then 0 else 1)
  finally
    Runtime.shutdownRuntime (← rtRef.get)

/-- Execute `--bench <iterations>`. The cold pass records startup, then a transcript is opened from
an already-running control screen. Each measured update queues several stream deltas and flushes
once into the transcript damage band, exercising changed-node rasterisation and the
`Orb.Stream.Coalescer` frame boundary. `first_frame_crc32` ties the run to the transcript golden. -/
def runDesktopBench (cfg : Runtime.RuntimeConfig) (iterations : Nat) (verifyRepaint := false) : IO UInt32 := do
  if verifyRepaint then
    verifyRepaintEdges
    verifyDesktopEdges renderDesktopFrame shapeDesktopRuns
  let iters := max 1 iterations
  let tStartNs ← IO.monoNanosNow
  let firstSt := DesktopState.forScreen .missionTranscript cfg.darkTheme cfg.scale120
  let rt0Raw ← Runtime.initRuntime { cfg with headless := true } firstSt
  let tInit ← IO.monoNanosNow
  let rt0 := { rt0Raw with focus := firstSt.initialFocusState }
  let mut rt ← Runtime.stepFrame rt0 (desktopReducer rt0) renderDesktopFrame
  let coldUs : Nat := ((← IO.monoNanosNow) - tStartNs) / 1000
  let profile := (← IO.getEnv "ORB_U7_PROFILE") == some "1"
  if profile then IO.eprintln s!"u7-startup-ns init={tInit-tStartNs} firstFrame={(← IO.monoNanosNow)-tInit}"
  let firstCrc := Vulkan.crc32 rt.vulkan.framebuffer
  let fullScenePrims := rt.vulkan.lastDrawnPrims

  let mut frameTimesUs : Array Nat := #[]
  let mut partialDrawnPrims : Nat := 0
  let mut allUpdatesCulled : Bool := true
  for idx in [0:iters] do
    let (nextSt, streamDamage) :=
      applyStreamFrame cfg.scale120 rt.viewportDeviceRect rt.app
        [s!" streamed fragment {idx}", " with stable transcript identity"]
    let nextDamage := match streamDamage with
      | none => rt.damage
      | some d => Damage.add rt.damage d
    rt := { rt with app := nextSt, damage := nextDamage }
    let f0 ← IO.monoNanosNow
    let reference ← if verifyRepaint then do
      let ref ← Runtime.stepFrame rt.markFullDamage (desktopReducer rt) renderDesktopFrame
      pure (some (ref.vulkan.framebuffer, ref.vulkan.lastDrawnPrims))
      else pure none
    rt ← Runtime.stepFrame rt (desktopReducer rt) renderDesktopFrame
    if let some (fb, fullPrims) := reference then
      if fb != rt.vulkan.framebuffer then throw <| IO.userError s!"stream frame {idx} differs from full repaint"
      if rt.vulkan.lastDrawnPrims >= fullPrims then throw <| IO.userError s!"stream frame {idx} did not cull unchanged primitives"
    let f1 ← IO.monoNanosNow
    if profile then IO.eprintln s!"u7-update {idx} ns={f1-f0} pixels={rt.vulkan.lastDamagePixels} primitives={rt.vulkan.lastDrawnPrims}"
    frameTimesUs := frameTimesUs.push ((f1 - f0) / 1000)
    partialDrawnPrims := rt.vulkan.lastDrawnPrims
    allUpdatesCulled := allUpdatesCulled && rt.vulkan.lastDrawnPrims < fullScenePrims && rt.vulkan.lastDamagePixels < rt.vulkan.width * rt.vulkan.height
    rt ← Runtime.stepFrame rt (desktopReducer rt) renderDesktopFrame
  let (bw, bh) := (rt.vulkan.width, rt.vulkan.height)
  let fbBytes := rt.vulkan.framebuffer.size
  let partialFrames := rt.vulkan.partialFrames
  let framesRendered := rt.framesRendered
  let quiescentSkips := rt.quiescentSkips
  let iconHits := rt.atlas.iconRasterHits
  let iconMisses := rt.atlas.iconRasterMisses
  let maxIconPx := rt.atlas.maxIconRasterPixels
  Runtime.shutdownRuntime rt

  -- Measure transcript open sequentially after releasing `rt` so peak RSS reflects a single runtime.
  let openSt := DesktopState.forScreen .controlEmpty cfg.darkTheme cfg.scale120
  let openRt0Raw ← Runtime.initRuntime { cfg with headless := true } openSt
  let openRt0 := { openRt0Raw with focus := openSt.initialFocusState }
  let mut openRt ← Runtime.stepFrame openRt0 (desktopReducer openRt0) renderDesktopFrame
  let openStartNs ← IO.monoNanosNow
  openRt := { openRt.markFullDamage with app := firstSt, focus := firstSt.initialFocusState }
  openRt ← Runtime.stepFrame openRt (desktopReducer openRt) renderDesktopFrame
  let transcriptOpenUs : Nat := ((← IO.monoNanosNow) - openStartNs) / 1000
  Runtime.shutdownRuntime openRt

  let sorted := frameTimesUs.qsort (· < ·)
  let p50Us := sorted[sorted.size / 2]?.getD 0
  let p95Us := sorted[min ((sorted.size * 95) / 100) (sorted.size - 1)]?.getD 0
  let p99Us := sorted[min ((sorted.size * 99) / 100) (sorted.size - 1)]?.getD 0
  let errors : Nat :=
    if framesRendered == iters + 1 && quiescentSkips == iters && partialFrames == iters &&
        fbBytes == bw * bh * 4 && allUpdatesCulled then 0 else 1
  IO.println s!"\{\"cold_ms\": {fmtMs coldUs}, \"startup_ms\": {fmtMs coldUs}, \"transcript_open_ms\": {fmtMs transcriptOpenUs}, \"frame_p50_ms\": {fmtMs p50Us}, \"frame_p95_ms\": {fmtMs p95Us}, \"frame_p99_ms\": {fmtMs p99Us}, \"frames_rendered\": {framesRendered}, \"quiescent_skips\": {quiescentSkips}, \"partial_frames\": {partialFrames}, \"full_scene_prims\": {fullScenePrims}, \"partial_drawn_prims\": {partialDrawnPrims}, \"icon_raster_hits\": {iconHits}, \"icon_raster_misses\": {iconMisses}, \"max_icon_raster_pixels\": {maxIconPx}, \"work_units\": {iters}, \"error_count\": {errors}, \"width\": {bw}, \"height\": {bh}, \"scale120\": {cfg.scale120}, \"first_frame_crc32\": {firstCrc.toNat}}"
  return (if errors == 0 then 0 else 1)

/-- Build a realistic 120-turn live transcript containing Markdown prose, bullet lists,
fenced code blocks, and Mermaid flowcharts with decision diamonds and non-adjacent routing lanes. -/
private def buildLongTranscriptTurns (count : Nat := 120) : List String :=
  (List.range count).map fun i =>
    if i % 10 == 9 then
      s!"## Turn {i + 1}: Architecture & Routing Check\n\n" ++
      s!"Verified **damage-only** redraws and `Orb.Stream` prefix commit for batch {i + 1}.\n" ++
      "```mermaid\n" ++
      "flowchart LR\n" ++
      "  A[Ingest Delta] --> B{Coalesce?}\n" ++
      "  B -->|yes| C[Commit Prefix]\n" ++
      "  C --> D[Partial Paint]\n" ++
      "  D -->|retry| A\n" ++
      "```\n" ++
      "- Non-adjacent return lane (`D -> A`) stays cached in the icon atlas.\n"
    else if i % 4 == 0 then
      s!"### Step {i + 1}: Module Audit\n" ++
      s!"Inspected `module_{i + 1}.lean` and verified **O(1)** lookup on atlas hits.\n" ++
      "```lean\n" ++
      s!"def check_{i + 1} (n : Nat) : Nat := n + {i + 1}\n" ++
      "```\n"
    else
      s!"Turn {i + 1}: Verified incremental layout, *bounded* vector-icon lane rasterisation, and [spec](https://orb.dev/u7/{i + 1}).\n" ++
      s!"- Damage rect stays confined to changed nodes for turn {i + 1}."

/-- Execute `--bench-long <iterations>`: measures startup, transcript-open, and 60 fps streaming
frame budget while a long 120-turn transcript (with Markdown, code blocks, and Mermaid routing
lanes) receives coalesced multi-delta bursts into a growing Markdown + Mermaid reply. -/
def runLongTranscriptBench (cfg : Runtime.RuntimeConfig) (iterations : Nat) (verifyRepaint := false) : IO UInt32 := do
  let iters := max 1 iterations
  let turns := buildLongTranscriptTurns 120
  let mkLongState : DesktopState :=
    { DesktopState.liveUnavailable cfg.darkTheme cfg.scale120 with
      screen := .missionTranscript
      connectionBinding := "u7-bench"
      openMission := some "m-u7-long"
      missionCards := [{ (default : MissionSummaryCard) with
        widgetId := 211, missionId := "m-u7-long", title := "U7 Long Transcript (120 turns)", status := "running" }]
      liveTurns := turns
      scroll := { pinned := true, topSub := 0 }
      stream := { shown := ["Initial long-transcript baseline."], pending := [], renders := 1 }
      sidebarRows := defaultSidebarRows .missionTranscript }
  let tStartNs ← IO.monoNanosNow
  let firstSt := mkLongState
  let rt0Raw ← Runtime.initRuntime { cfg with headless := true } firstSt
  let rt0 := { rt0Raw with focus := firstSt.initialFocusState }
  let mut rt ← Runtime.stepFrame rt0 (desktopReducer rt0) renderDesktopFrame
  let coldUs : Nat := ((← IO.monoNanosNow) - tStartNs) / 1000
  let fullScenePrims := rt.vulkan.lastDrawnPrims

  let mut frameTimesUs : Array Nat := #[]
  let mut partialDrawnPrims : Nat := 0
  let mut allUpdatesCulled : Bool := true
  let mut totalDeltas : Nat := 0
  let rendersBefore := rt.app.stream.renders
  for idx in [0:iters] do
    let deltas : List String :=
      if idx % 15 == 14 then
        [ s!"\n\n### Stream Section {idx + 1}\n"
        , "```mermaid\nflowchart LR\n  S[Stream] --> Q{Valid?}\n"
        , "  Q --> R[Render]\n  R -->|loop| S\n```\n\n"
        , s!"Paragraph after diagram {idx + 1} with **bold** and `code`." ]
      else if idx % 5 == 4 then
        [ s!"\n\nParagraph {idx + 1}: "
        , "coalesced burst token A, "
        , "token B with `Orb.Stream.committedLen`, "
        , "and trailing punctuation.\n" ]
      else
        [ s!" delta_{idx}_a"
        , s!" delta_{idx}_b"
        , s!" delta_{idx}_c"
        , " with stable prefix." ]
    totalDeltas := totalDeltas + deltas.length
    let (nextSt, streamDamage) :=
      applyStreamFrame cfg.scale120 rt.viewportDeviceRect rt.app deltas
    let nextDamage := match streamDamage with
      | none => rt.damage
      | some d => Damage.add rt.damage d
    rt := { rt with app := nextSt, damage := nextDamage }
    let f0 ← IO.monoNanosNow
    -- Spot-check bit-exact pixel & focus-order parity against uncached full repaint on key frames
    let checkFull := verifyRepaint && (idx < 3 || idx % 15 == 14 || idx + 1 == iters)
    let reference ← if checkFull then do
      let ref ← Runtime.stepFrame rt.markFullDamage (desktopReducer rt) renderDesktopFrame
      pure (some (ref.vulkan.framebuffer, ref.vulkan.lastDrawnPrims, ref.focusableOrder))
      else pure none
    rt ← Runtime.stepFrame rt (desktopReducer rt) renderDesktopFrame
    if let some (fb, fullPrims, fullFocusOrder) := reference then
      if fb != rt.vulkan.framebuffer then
        throw <| IO.userError s!"long stream frame {idx} differs from uncached full repaint"
      if rt.focusableOrder != fullFocusOrder then
        throw <| IO.userError s!"long stream frame {idx} focusableOrder diverged from uncached full repaint"
      if rt.vulkan.lastDrawnPrims >= fullPrims then
        throw <| IO.userError s!"long stream frame {idx} did not cull unchanged primitives ({rt.vulkan.lastDrawnPrims} >= {fullPrims})"
    let f1 ← IO.monoNanosNow
    frameTimesUs := frameTimesUs.push ((f1 - f0) / 1000)
    partialDrawnPrims := rt.vulkan.lastDrawnPrims
    allUpdatesCulled := allUpdatesCulled && rt.vulkan.lastDamagePixels < rt.vulkan.width * rt.vulkan.height
    -- Quiescent frame must skip rendering completely (0 redraws)
    rt ← Runtime.stepFrame rt (desktopReducer rt) renderDesktopFrame
  let (bw, bh) := (rt.vulkan.width, rt.vulkan.height)
  let fbBytes := rt.vulkan.framebuffer.size
  let partialFrames := rt.vulkan.partialFrames
  let framesRendered := rt.framesRendered
  let quiescentSkips := rt.quiescentSkips
  let streamRenders := rt.app.stream.renders - rendersBefore
  let iconHits := rt.atlas.iconRasterHits
  let iconMisses := rt.atlas.iconRasterMisses
  let maxIconPx := rt.atlas.maxIconRasterPixels
  Runtime.shutdownRuntime rt

  -- Measure opening the 120-turn transcript sequentially after releasing `rt` to keep peak RSS bounded
  let openSt := DesktopState.forScreen .controlEmpty cfg.darkTheme cfg.scale120
  let openRt0Raw ← Runtime.initRuntime { cfg with headless := true } openSt
  let openRt0 := { openRt0Raw with focus := openSt.initialFocusState }
  let mut openRt ← Runtime.stepFrame openRt0 (desktopReducer openRt0) renderDesktopFrame
  let openStartNs ← IO.monoNanosNow
  openRt := { openRt.markFullDamage with app := firstSt, focus := firstSt.initialFocusState }
  openRt ← Runtime.stepFrame openRt (desktopReducer openRt) renderDesktopFrame
  let transcriptOpenUs : Nat := ((← IO.monoNanosNow) - openStartNs) / 1000
  Runtime.shutdownRuntime openRt

  let sorted := frameTimesUs.qsort (· < ·)
  let p50Us := sorted[sorted.size / 2]?.getD 0
  let p95Us := sorted[min ((sorted.size * 95) / 100) (sorted.size - 1)]?.getD 0
  let p99Us := sorted[min ((sorted.size * 99) / 100) (sorted.size - 1)]?.getD 0
  let maxAllowedIconPx := Text.maxIconRasterDim * Text.maxIconRasterDim
  let errors : Nat :=
    if framesRendered == iters + 1 && quiescentSkips == iters && partialFrames == iters &&
        streamRenders == iters && totalDeltas > iters &&
        maxIconPx ≤ maxAllowedIconPx &&
        fbBytes == bw * bh * 4 && allUpdatesCulled then 0 else 1
  IO.println s!"\{\"mode\": \"long_transcript\", \"turns\": {turns.length}, \"cold_ms\": {fmtMs coldUs}, \"startup_ms\": {fmtMs coldUs}, \"transcript_open_ms\": {fmtMs transcriptOpenUs}, \"frame_p50_ms\": {fmtMs p50Us}, \"frame_p95_ms\": {fmtMs p95Us}, \"frame_p99_ms\": {fmtMs p99Us}, \"frames_rendered\": {framesRendered}, \"quiescent_skips\": {quiescentSkips}, \"partial_frames\": {partialFrames}, \"stream_coalesced_deltas\": {totalDeltas}, \"stream_renders\": {streamRenders}, \"icon_raster_hits\": {iconHits}, \"icon_raster_misses\": {iconMisses}, \"max_icon_raster_pixels\": {maxIconPx}, \"full_scene_prims\": {fullScenePrims}, \"partial_drawn_prims\": {partialDrawnPrims}, \"work_units\": {iters}, \"error_count\": {errors}, \"width\": {bw}, \"height\": {bh}, \"scale120\": {cfg.scale120}}"
  return (if errors == 0 then 0 else 1)

/-- Exercise wheel routing and click selection against the hit map of the painted layout. -/
def liveViewportRegression : Bool := Id.run do
  let cards := (List.range 32).map fun i => { (default : MissionSummaryCard) with
    widgetId := 1001 + i, missionId := s!"m{i}", title := s!"Mission {i}" }
  let rows := cards.map fun c => { (default : ChromeSidebarRow) with
    widgetId := c.widgetId, rowId := "mission:" ++ c.missionId, kind := "mission", title := c.title }
  let initial := { DesktopState.liveUnavailable with sidebarRows := rows, missionCards := cards, connectionBinding := "test" }
  let w := pxToSub 800
  let h := pxToSub 320
  -- Give the last line a distinct atlas rectangle so we check its paint position.
  let marker : Rect := ⟨777, 1, 1, 1⟩
  let lines : List InlineRun := (List.range 48).map fun i =>
    { style := Theme.bodyText initial.theme, hardBreakAfter := i != 47,
      glyphs := [{ glyphId := 1, xAdvance := pxToSub 8, sizePx := (1, 1), atlasSrc := if i == 47 then marker else ⟨0, 0, 1, 1⟩ }] }
  let frame (st : DesktopState) := Id.run do
    let widget := buildDesktopScreen st w h { streamRuns := lines }
    let box := layoutNode 120 none 0 0 0 w h widget.toLayoutNode
    let scene := buildSceneFromLayout 120 {} st.theme widget box (recordNodes := false)
    let rt : Runtime.RuntimeState DesktopState :=
      { app := st, scrollRegions := scrollRegionsOf widget box, hitRegions := scene.hitRegionsSub
        focusableOrder := scene.focusableOrder }
    return (rt, scene.prims)
  let wheel (rt : Runtime.RuntimeState DesktopState) (id : Nat) (dy : Int) : Option DesktopState := do
    let r ← rt.scrollRegions.find? (fun (r : Runtime.ScrollRegion) => r.id == id)
    return (rt.stepEvent (desktopReducer rt) (.scroll (r.bounds.x+1) (r.bounds.y+1) 0 dy)).app
  let last := cards.getLast!
  let (start, _) := frame initial
  if start.hitRegions.any (·.1 == last.widgetId) then return false
  let some down := wheel start rosterViewportId 999999 | return false
  let (scrolled, _) := frame down
  let some (_, row) := scrolled.hitRegions.find? (fun (p : EntityId × Rect) => p.1 == last.widgetId) | return false
  let click := fun pressed => Event.pointerButton (row.x + row.w/2) (row.y + row.h/2) 0x110 pressed
  let press := scrolled.stepEvent (desktopReducer scrolled) (click true)
  let released := press.stepEvent (desktopReducer press) (click false)
  let selected := released.app
  let menu := (released.stepEvent (desktopReducer released) (.key 0xffc7 1 .pressed)).app.missionMenu
  if menu.map (·.mission) != some last.missionId then return false
  let forward := released.stepEvent (desktopReducer released) (.key 0xff09 0 .pressed)
  let backward := forward.stepEvent (desktopReducer forward) (.key 0xfe20 1 .pressed)
  if backward.focus.owner != released.focus.owner then return false
  if selected.openMission != some last.missionId then return false
  let some top := wheel (frame selected).1 transcriptViewportId (-999999) | return false
  let (atTop, before) := frame top
  let some bottom := wheel atTop transcriptViewportId 999999 | return false
  let (atBottom, after) := frame bottom
  let some pane := atBottom.scrollRegions.find? (fun (r : Runtime.ScrollRegion) => r.id == transcriptViewportId) | return false
  let visible (p : Prim) := match p with
    | .glyph src dst .. => src == marker && (roundRectOut 120 pane.bounds).contains dst.x dst.y
    | _ => false
  let mOld : FleetMachineCard := { (default : FleetMachineCard) with widgetId := liveMachineWidgetId 0, machineId := "m-old", name := "Old" }
  let mRep : FleetMachineCard := { (default : FleetMachineCard) with widgetId := liveMachineWidgetId 0, machineId := "replacement", name := "Replacement" }
  let fleetSt0 := { initial with screen := .machinesFleet, fleetMachines := [mOld], paintedFleetMachineIds := #["m-old"] }
  let rtFleet0 : Runtime.RuntimeState DesktopState :=
    { app := fleetSt0, hitRegions := [(liveMachineWidgetId 0, ⟨0, 0, 6400, 3200⟩)], focusableOrder := [liveMachineWidgetId 0] }
  let rtFleetDown := rtFleet0.stepEvent (desktopReducer rtFleet0) (.pointerButton 640 640 0x110 true)
  let rtFleetSwapped := { rtFleetDown with app := { rtFleetDown.app with fleetMachines := [mRep] } }
  let rtFleetUp := rtFleetSwapped.stepEvent (desktopReducer rtFleetSwapped) (.pointerButton 640 640 0x110 false)
  let rtFleetClean0 := { rtFleet0 with app := { fleetSt0 with fleetMachines := [mRep], paintedFleetMachineIds := #["replacement"] } }
  let rtFleetCleanDown := rtFleetClean0.stepEvent (desktopReducer rtFleetClean0) (.pointerButton 640 640 0x110 true)
  let rtFleetCleanUp := rtFleetCleanDown.stepEvent (desktopReducer rtFleetCleanDown) (.pointerButton 640 640 0x110 false)
  if rtFleetUp.app.selectedMachineId != "" || rtFleetCleanUp.app.selectedMachineId != "replacement" then return false
  return !before.any visible && after.any visible && bottom.rosterTopSub == down.rosterTopSub &&
    atBottom.hitRegions.any (·.1 == 2)

/-- `Prim.image` (web view frames, P2 of docs/ui/leanui-wpe.md): CPU texels land exactly at 1:1,
    rounded corners and clips cut them, slot 0 only, a missing image keeps the placeholder, and the
    Vulkan readback matches the CPU frame within 2 levels, including a 1200×1000 image larger than
    the 4 MiB staging buffer and a re-upload after a generation change. -/
def imageTextureSelfTest : IO Unit := do
  -- Plane fds of one DMA-BUF are the same file; another buffer is not.
  let fa ← FFI.memfdFromBytes (ByteArray.mk #[1, 2, 3, 4])
  let fb ← FFI.memfdFromBytes (ByteArray.mk #[1, 2, 3, 4])
  let fa2 ← FFI.fdDup fa
  let same ← FFI.fdSameFile fa fa2
  let other ← FFI.fdSameFile fa fb
  for fd in [fa, fb, fa2] do FFI.fdClose fd
  unless same && !other do throw (IO.userError s!"fdSameFile: dup {same}, other buffer {other}")
  let check (cond : Bool) (msg : String) : IO Unit := do
    unless cond do throw (IO.userError s!"image texture: {msg}")
  let mkImage (w h gen : Nat) (tint : Nat) : RasterImage := Id.run do
    let mut px := ByteArray.emptyWithCapacity (w * h * 4)
    for y in [:h] do
      for x in [:w] do
        -- Premultiplied: the lower-right quarter is half transparent.
        let a := if x ≥ w / 2 && y ≥ h / 2 then 128 else 255
        let c (v : Nat) : UInt8 := ((v % 256) * a / 255).toUInt8
        px := px.push (c (x * 4 + tint)) |>.push (c (y * 5)) |>.push (c (128 + tint)) |>.push a.toUInt8
    return { width := w, height := h, rgba := px, generation := gen }
  let pxAt (fb : ByteArray) (w x y : Nat) : UInt8 × UInt8 × UInt8 × UInt8 :=
    let i := (y * w + x) * 4
    (fb.get! i, fb.get! (i + 1), fb.get! (i + 2), fb.get! (i + 3))
  let texel (img : RasterImage) (x y : Nat) := pxAt img.rgba img.width x y
  let (vw, vh) := (200, 140)
  let atlas : Text.GlyphAtlasCache := { pageWidth := 1024, pageHeight := 1024, pad := 1 }
  let scene (gen : Nat) : Scene := #[
    .quad ⟨0, 0, 200, 140⟩ 0x203040FF 0 0 0,
    .image 0 ⟨0, 0, 0, 0⟩ ⟨10, 10, 64, 48⟩ 8 gen,
    .image 0 ⟨16, 8, 32, 24⟩ ⟨90, 10, 64, 48⟩ 6 gen,
    .clipPush ⟨20, 80, 30, 30⟩,
    .image 0 ⟨0, 0, 0, 0⟩ ⟨10, 70, 64, 48⟩ 0 gen,
    .clipPop,
    .image 1 ⟨0, 0, 0, 0⟩ ⟨120, 80, 40, 40⟩ 0 gen]
  let img1 := mkImage 64 48 1 0
  let (fb, _) := Vulkan.rasterizeScene vw vh 0 atlas (scene 1) #[img1]
  check (pxAt fb vw (10 + 20) (10 + 20) == texel img1 20 20) "1:1 texel"
  check (pxAt fb vw 10 10 == (0x20, 0x30, 0x40, 0xFF)) "rounded corner keeps the background"
  check (pxAt fb vw 15 90 == (0x20, 0x30, 0x40, 0xFF)) "clip cuts the image"
  check (pxAt fb vw 25 85 == texel img1 15 15) "inside the clip"
  check (pxAt fb vw 130 90 == (0xC8, 0xD2, 0xE6, 0xFF)) "slot 1 keeps the placeholder"
  let (fbNone, _) := Vulkan.rasterizeScene vw vh 0 atlas (scene 1)
  check (pxAt fbNone vw 40 30 == (0xC8, 0xD2, 0xE6, 0xFF)) "no image keeps the placeholder"
  -- Large image: only its top-left corner is shown, 1:1.
  let big := mkImage 1200 1000 3 40
  let bigScene : Scene := #[.image 0 ⟨1100, 900, 100, 100⟩ ⟨50, 20, 100, 100⟩ 0 3]
  let (fbBig, _) := Vulkan.rasterizeScene vw vh 0 atlas bigScene #[big]
  check (pxAt fbBig vw 60 30 == texel big 1110 910) "large image texel"
  check (pxAt (Vulkan.rasterizeScene vw vh 0 atlas #[.image 0 ⟨500, 500, 10, 10⟩ ⟨10, 10, 20, 20⟩ 0 1] #[img1]).1 vw 15 15
    == (0xC8, 0xD2, 0xE6, 0xFF)) "a source outside the image draws the placeholder"
  -- Glyph-atlas copies and the image upload share the staging buffer in one command buffer.
  let maskPage (salt : Nat) : Text.AtlasPageBuffer := Id.run do
    let mut px := ByteArray.emptyWithCapacity (64 * 64 * 4)
    for i in [:64 * 64] do px := px.push 255 |>.push 255 |>.push 255 |>.push ((i * 7 + salt) % 256).toUInt8
    return { atlas := { width := 64, height := 64 }, rgba := px }
  let maskAtlas (gen : UInt64) : Text.GlyphAtlasCache :=
    { atlas with pages := #[maskPage gen.toNat], generation := gen }
  let withMask (sc : Scene) : Scene := sc.push (.mask 0 ⟨0, 0, 64, 64⟩ ⟨130, 70, 64, 64⟩ 0xFFFFFFFF)
  -- Nearest sampling at non-integer scales (3:2 up, 2:3 down) on a high-contrast gradient, a
  -- source with a negative origin (clipped to the image), and one outside it (placeholder).
  let scaled : Scene := #[.image 0 ⟨0, 0, 64, 48⟩ ⟨5, 5, 96, 72⟩ 0 1, .image 0 ⟨0, 0, 64, 48⟩ ⟨110, 5, 43, 32⟩ 4 1,
    .image 0 ⟨-10, -6, 40, 30⟩ ⟨5, 90, 45, 33⟩ 3 1, .image 0 ⟨500, 500, 10, 10⟩ ⟨160, 90, 20, 20⟩ 0 1]
  -- A scale beyond the shader's 32-bit sampling arithmetic draws the placeholder on both paths
  -- (16384 texels enlarged 8× and clipped, `RasterImage.scaleFits`).
  let wide : RasterImage := { width := 16384, height := 1, rgba := ByteArray.mk (Array.replicate (16384 * 4) 200), generation := 9 }
  let tooWide : Scene := #[.image 0 ⟨0, 0, 0, 0⟩ ⟨-65536, 10, 131072, 20⟩ 0 9]
  -- Destinations the GPU cannot compute exactly in float32 (`RasterImage.dstFits`, 2^22) are drawn
  -- by neither renderer: edges past the bound (float rounding growing or shrinking the quad, on
  -- both axes) and dimensions past it straddling zero.
  let farLeft : Scene := #[.image 0 ⟨2, 0, 2, 1⟩ ⟨-536870890, 30, 536870911, 20⟩ 0 1,
    .image 0 ⟨2, 0, 2, 1⟩ ⟨-536870910, 60, 536870911, 20⟩ 0 1,
    .image 0 ⟨0, 2, 1, 2⟩ ⟨100, -536870910, 20, 536870911⟩ 0 1,
    .image 0 ⟨0, 2, 1, 2⟩ ⟨130, -536870890, 20, 536870911⟩ 0 1,
    .image 0 ⟨0, 0, 1, 1⟩ ⟨-16777216, 90, 16777217, 20⟩ 0 1,
    .image 0 ⟨0, 0, 1, 1⟩ ⟨160, -16777216, 20, 16777217⟩ 0 1]
  let (farFb, _) := Vulkan.rasterizeScene vw vh 0 atlas farLeft #[mkImage 4 4 1 0]
  check ([(0, 40), (0, 70), (105, 0), (135, 0), (0, 100), (165, 0)].all fun (x, y) => pxAt farFb vw x y == (0, 0, 0, 0))
    "a destination beyond float32's exact range is not drawn"
  -- Huge destinations inside the float32 bound are drawn by both renderers. Sampling is
  -- clamped-to-source bilinear, the same fixed-point rule as `Vulkan.drawImage`:
  -- `u256 = min((n-1)*256, ((2*d+1)*n*128)/dstSize - 128)`, `i = u256/256`, `f = u256%256`.
  -- Pixel (20, 70) is destination offset `(4000020, 10)` over the `4000040×30` quad, which clamps
  -- x to edge texel 63 and blends y texels 16 and 17 at `76/256`. Pixel (160, 20) is offset
  -- `(10, 4000020)` over the `30×4000040` quad, blending x texels 21 and 22 at `230/256` and
  -- clamping y to edge texel 47. The exact edge texel checks the index; the fractional axis checks
  -- that the blend is those neighbours, not a mis-index or an overflow.
  let bigDst : Scene := #[.image 0 ⟨0, 0, 64, 48⟩ ⟨-4000000, 60, 4000040, 30⟩ 0 1,
    .image 0 ⟨0, 0, 64, 48⟩ ⟨150, -4000000, 30, 4000040⟩ 0 1]
  let mix8 (a b : UInt8) (f : Nat) : UInt8 :=
    ((a.toNat * (256 - f) + b.toNat * f) / 256).toUInt8
  let mixPx (p q : UInt8 × UInt8 × UInt8 × UInt8) (f : Nat) : UInt8 × UInt8 × UInt8 × UInt8 :=
    let (r0, g0, b0, a0) := p
    let (r1, g1, b1, a1) := q
    (mix8 r0 r1 f, mix8 g0 g1 f, mix8 b0 b1 f, mix8 a0 a1 f)
  let (bigFb, _) := Vulkan.rasterizeScene vw vh 0 atlas bigDst #[img1]
  check (pxAt bigFb vw 20 70 == mixPx (texel img1 63 16) (texel img1 63 17) 76
      && pxAt bigFb vw 160 20 == mixPx (texel img1 21 47) (texel img1 22 47) 230)
    "huge destinations inside the bound are drawn with the right texels"
  -- Odd sizes with radii (both SDF branches), and a radius past the SDF's integer range, clamped to
  -- `RasterImage.maxRadius` by both renderers: the corner stays transparent.
  let rounded : Scene := #[.image 0 ⟨0, 0, 0, 0⟩ ⟨3, 4, 63, 47⟩ 9 1, .image 0 ⟨5, 3, 31, 17⟩ ⟨70, 2, 101, 33⟩ 40 1,
    .image 0 ⟨0, 0, 64, 48⟩ ⟨20, 60, 45, 45⟩ 22 1]
  let hugeRadius : Scene := #[.image 0 ⟨0, 0, 1, 1⟩ ⟨0, 0, 10002, 10002⟩ 5000 1]
  -- A partially covered corner pixel at the largest radius: the fourth-power SDF branch needs an
  -- exact integer square root of a ~2^60 sum.
  let maxRadiusEdge : Scene := #[.image 0 ⟨0, 0, 1, 1⟩ ⟨-1617, 0, 10002, 10002⟩ 2048 1]
  -- A circle cap whose exact root (4160) float32 squares confuse with 4161: pixel (211, 4) of a
  -- 520×520 destination with radius 260, shifted 100 px left, half covered by both renderers.
  let circleCap : Scene := #[.image 0 ⟨0, 0, 1, 1⟩ ⟨-100, 0, 520, 520⟩ 260 1]
  check (pxAt (Vulkan.rasterizeScene vw vh 0 atlas hugeRadius #[img1]).1 vw 0 0 == (0, 0, 0, 0))
    "a huge radius leaves the corner transparent"
  -- An image inside nested opacity layers under a clip with a non-zero origin.
  let layered : Scene := #[.quad ⟨0, 0, 200, 140⟩ 0x203040FF 0 0 0, .clipPush ⟨30, 20, 100, 80⟩,
    .layerPush 200, .layerPush 180, .image 0 ⟨0, 0, 0, 0⟩ ⟨40, 30, 64, 48⟩ 6 1, .layerPop, .layerPop, .clipPop]
  check (pxAt (Vulkan.rasterizeScene vw vh 0 atlas tooWide #[wide]).1 vw 0 15 == (0xC8, 0xD2, 0xE6, 0xFF))
    "an enlargement beyond 32-bit sampling draws the placeholder"
  -- Incremental atlas upload (dirty rects, same generation) together with a new image.
  let editedPage : Text.AtlasPageBuffer := Id.run do
    let base := maskPage 2
    let mut px := base.rgba
    for y in [8 : 24] do
      for x in [8 : 32] do px := px.set! ((y * 64 + x) * 4 + 3) ((x * 11 + y * 3) % 256).toUInt8
    return { base with rgba := px }
  let maskAtlasDirty : Text.GlyphAtlasCache :=
    { maskAtlas 2 with pages := #[editedPage], gpuDirtyRects := #[(0, ⟨8, 8, 24, 16⟩)] }
  if let .ok rb0 ← Vk.createOffscreenReadback false true then
    let rbRef ← IO.mkRef rb0
    try
      for (label, ac, sc, imgs) in [("frame", atlas, scene 1, #[img1]), ("new generation", atlas, scene 2, #[mkImage 64 48 2 60]),
          ("large", atlas, bigScene, #[big]), ("none", atlas, scene 1, #[]),
          ("atlas + image", maskAtlas 1, withMask (scene 3), #[mkImage 64 48 3 20]),
          ("dirty atlas + new image", maskAtlas 2, withMask (scene 4), #[mkImage 64 48 4 90]),
          ("incremental atlas + new image", maskAtlasDirty, withMask (scene 5), #[mkImage 64 48 5 110]),
          ("non-integer scales and clipped sources", atlas, scaled, #[img1]),
          ("scale beyond 32-bit sampling", atlas, tooWide, #[wide]),
          ("destinations beyond float32's exact range", atlas, farLeft, #[mkImage 4 4 1 0]),
          ("huge destinations inside it", atlas, bigDst, #[img1]),
          ("nested opacity layers under a clip", atlas, layered, #[img1]),
          ("odd sizes with radii", atlas, rounded, #[img1]),
          ("radius past the SDF's integer range", atlas, hugeRadius, #[img1]),
          ("partial coverage at the largest radius", atlas, maxRadiusEdge, #[mkImage 1 1 1 0]),
          ("circle cap at an inexact float32 square", atlas, circleCap, #[mkImage 1 1 1 0])] do
        let (cpuFb, _) := Vulkan.rasterizeScene vw vh 0 ac sc imgs
        let (rb', res) ← Vk.renderOffscreenInstanced (← rbRef.get) vw vh 0 ac sc (images := imgs)
        rbRef.set rb'
        match res with
        | .error e => throw (IO.userError s!"image texture: GPU readback failed ({label}): {e}")
        | .ok gpuFb =>
          let mut maxD := 0
          for i in [:min cpuFb.size gpuFb.size] do
            let x := (cpuFb.get! i).toNat
            let y := (gpuFb.get! i).toNat
            maxD := max maxD (if x ≥ y then x - y else y - x)
          check (cpuFb.size == gpuFb.size && maxD ≤ 2) s!"CPU vs GPU delta {maxD} ({label})"
      -- Zero copy: the GPU imports a DMA-BUF (a LINEAR memfd here, which lavapipe accepts) with no
      -- CPU pixels at all, and must draw what the CPU draws from the same bytes. XB24's padding
      -- byte must read as opaque.
      if (← rbRef.get).dev.hasDmabufImport then
        -- The modifier query behind every explicit-modifier import (reported: the spec does not
        -- promise a sampleable LINEAR, and an import without it degrades on its own).
        let mods ← Vk.drmFormatModifiers (← rbRef.get).dev Vk.VK_FORMAT_B8G8R8A8_UNORM
        if (← rbRef.get).dev.hasDrmModifiers then
          IO.println s!"orb-desktop self-test: image texture: {mods.size} DRM modifiers for B8G8R8A8, sampleable LINEAR: {mods.any fun (m, planes, feats) => m == 0 && planes == 1 && feats &&& 1 != 0}"
        let solid := mkImage 64 48 7 30
        let mut padded := ByteArray.emptyWithCapacity solid.rgba.size
        for i in [:solid.rgba.size] do
          padded := padded.push (if i % 4 == 3 then 17 else solid.rgba.get! i)
        let half := mkImage 64 48 8 70
        let mut solidPx := solid.rgba
        for i in [:64 * 48] do solidPx := solidPx.set! (i * 4 + 3) 255
        let solidRef : RasterImage := { solid with rgba := solidPx }
        -- AR24 (B,G,R,A bytes) with rows 268 bytes apart: no driver pitch, so the import fails and
        -- the buffer is read and uploaded instead of showing the placeholder.
        let mut oddPitch := ByteArray.emptyWithCapacity (268 * 48)
        for y in [:48] do
          for x in [:64] do
            let i := (y * 64 + x) * 4
            for c in [2, 1, 0, 3] do oddPitch := oddPitch.push (half.rgba.get! (i + c))
          for _ in [:12] do oddPitch := oddPitch.push 0xEE
        -- A tiled buffer lavapipe cannot import, right after an imported one: the placeholder on both
        -- renderers, and the imported texture goes back to FOREIGN.
        let tiledRef : RasterImage := { half with generation := 71 }
        for (label, fourcc, bytes, ref, pitch, modifier) in [("AB24", (0x34324241 : UInt32), half.rgba, half, 64 * 4, (0 : UInt64)),
            ("XB24", (0x34324258 : UInt32), padded, solidRef, 64 * 4, 0),
            -- A modifier of an unassigned vendor (0xf0, bits 56-63): no device lists it, with or
            -- without the modifier extension, so the import is refused before vkCreateImage.
            ("tiled, not importable, after an import", (0x34324241 : UInt32), half.rgba, tiledRef, 64 * 4, 0xf000000000000001),
            ("AB24 again", (0x34324241 : UInt32), half.rgba, half, 64 * 4, 0),
            -- No image at all after an import (`modifier` 1 marks it): the placeholder again.
            ("no image after an import", (0x34324241 : UInt32), half.rgba, tiledRef, 64 * 4, 1),
            ("AR24 at a pitch the driver rejects", (0x34325241 : UInt32), oddPitch, half, 268, 0)] do
          let fd ← FFI.memfdFromBytes bytes
          try
            let dmabuf : DmabufImage := { fourcc := fourcc, modifier := modifier, planes := #[(fd, 0, pitch.toUInt32)] }
            let dm : RasterImage :=
              { width := 64, height := 48, rgba := ByteArray.empty, generation := ref.generation, dmabuf := some dmabuf }
            let sc := scene ref.generation
            let (cpuFb, _) := Vulkan.rasterizeScene vw vh 0 atlas sc (if modifier != 0 then #[] else #[ref])
            let (rb', res) ← Vk.renderOffscreenInstanced (← rbRef.get) vw vh 0 atlas sc
              (images := if modifier == 1 then #[] else #[dm])
            rbRef.set rb'
            -- Zero-copy, not the CPU read of a LINEAR buffer: only lavapipe imports a memfd as a
            -- DMA-BUF; hardware GPUs reject memfd and fall back to the LINEAR CPU read, so assert
            -- positive zero-copy import on CPU devices or when `LEANUI_REQUIRE_DMABUF=1`.
            let assertImport := rb0.dev.deviceType == Vk.VK_PHYSICAL_DEVICE_TYPE_CPU ||
              (← IO.getEnv "LEANUI_REQUIRE_DMABUF") == some "1"
            let wantImported := label == "AB24" || label == "XB24" || label == "AB24 again"
            let mustReject := modifier != 0
            -- Mesa 26.3+ lavapipe accepts 4-byte-aligned linear pitches (268) via zero-copy
            -- DMA-BUF import, whereas older Mesa rejects them and falls back to CPU upload.
            -- Only assert negative import for invalid/absent modifiers (`modifier != 0`);
            -- the pixel-parity check below still enforces exact output for odd-pitch AR24.
            if (assertImport && wantImported) || mustReject then
              check (rb'.pipe.imageImported == wantImported)
                s!"DMA-BUF {label}: imported {rb'.pipe.imageImported}, expected {wantImported}"
            match res with
            | .error e => throw (IO.userError s!"image texture: DMA-BUF render failed ({label}): {e}")
            | .ok gpuFb =>
              -- Imported texels match exactly on lavapipe (≤ 1 LSB on hardware GPUs); the
              -- placeholder's SDF edges within the usual 2.
              let mut maxD := 0
              for i in [:min cpuFb.size gpuFb.size] do
                let x := (cpuFb.get! i).toNat
                let y := (gpuFb.get! i).toNat
                maxD := max maxD (if x ≥ y then x - y else y - x)
              let tol := if modifier != 0 then 2 else if rb0.dev.deviceType == Vk.VK_PHYSICAL_DEVICE_TYPE_CPU then 0 else 1
              check (cpuFb.size == gpuFb.size && maxD ≤ tol)
                s!"DMA-BUF {label} differs from the CPU frame (delta {maxD})"
          finally
            FFI.fdClose fd
      else
        IO.println "orb-desktop self-test: image texture: DMA-BUF import unavailable on this Vulkan device, skipped"
    finally
      Vk.destroyOffscreenReadback (← rbRef.get)
  else if (← IO.getEnv "ORB_REQUIRE_WINDOW_EFFECTS_GPU") == some "1" then
    throw (IO.userError "image texture: no Vulkan device for the GPU readback")

/-- Native U8 window-effects & badge parity self-test: checks live surface alphas (frosted sidebar
    78% dark / 86% light, 100% solid main pane), 12px rounded window corners (including the
    backdrop-blur search modal, clipped once where its layer is composited), 60-step 4-quadrant active spinner + paused/Bot
    badges, 0-pixel-diff pure `--leanui` vs hybrid `EmbeddedSidebar` parity, and Vulkan 1.3 GPU
    readback parity when an ICD is available (`ORB_REQUIRE_WINDOW_EFFECTS_GPU=1` makes a missing
    device a failure, so CI cannot skip it). -/
def windowEffectsSelfTest : IO Unit := do
  let check (cond : Bool) (msg : String) : IO Unit := do
    unless cond do throw (IO.userError msg)
  let pxAt (fb : ByteArray) (w x y : Nat) : UInt8 × UInt8 × UInt8 × UInt8 :=
    let i := (y * w + x) * 4
    (fb.get! i, fb.get! (i + 1), fb.get! (i + 2), fb.get! (i + 3))
  let shapeStub (ac : Text.GlyphAtlasCache) (sc : Nat) (n : WidgetNode) : IO (Text.GlyphAtlasCache × WidgetNode) :=
    let f : Text.FontHandle := { fontId := 1, facePtr := 0, pattern := "stub" }
    shapeWidgetTree ac f f f f f sc n
  let rows : List ChromeSidebarRow :=
    [ { widgetId := 101, rowId := "nav:new", kind := "nav", title := "New Agent", shortcut := "⌘N" }
    , { widgetId := 102, rowId := "nav:inbox", kind := "nav", title := "Inbox", shortcut := "⌘I", badge := 3 }
    , { widgetId := 108, rowId := "section:projects", kind := "section", title := "Projects" }
    , { widgetId := 130, rowId := "project:orb", kind := "project", depth := 0, title := "Orb" }
    , { widgetId := 1001, rowId := "mission:m-active", kind := "mission", depth := 1, title := "Active", status := "active" }
    , { widgetId := 1002, rowId := "mission:m-paused", kind := "mission", depth := 1, title := "Paused", status := "paused" }
    , { widgetId := 1003, rowId := "mission:m-done", kind := "mission", depth := 1, title := "Done", status := "completed" }
    , { widgetId := 1004, rowId := "mission:m-fail", kind := "mission", depth := 1, title := "Failed", status := "failed" }
    , { widgetId := 1005, rowId := "mission:m-wait", kind := "mission", depth := 1, title := "Waiting", status := "awaiting_user" }
    , { widgetId := 103, rowId := "nav:settings", kind := "footer", title := "Settings" }
    ]
  let mkState (isDark : Bool) (sc phase : Nat) : DesktopState :=
    { DesktopState.liveUnavailable isDark sc with
      sidebarRows := rows, expandedProjects := ["orb"]
      badgePhase := phase, screen := .controlEmpty }
  let buildScene (st : DesktopState) (logW logH : Nat) (withModal : Bool) : IO (Nat × Nat × Text.GlyphAtlasCache × Scene) := do
    let sc := st.scale120
    let bw := bufferSize sc logW
    let bh := bufferSize sc logH
    let availW := pxToSub logW
    let availH := pxToSub logH
    let theme := Theme.withWindowEffects st.theme
    let spec : SearchDialogSpec := { inputWidgetId := 700, query := "u8", items := [] }
    let st := if withModal then { st with modal := .searchPalette spec } else st
    let (ac1, tree) ← shapeStub ({ pageWidth := 1024, pageHeight := 1024, pad := 1 }) sc (buildDesktopScreen st availW availH {} true)
    let box := layoutNode sc none theme.palette.focusRing 0 0 availW availH tree.toLayoutNode
    let out := buildSceneFromLayout sc {} theme tree box (recordNodes := false)
    if !withModal then return (bw, bh, ac1.finishUploads, out.prims)
    let overRaw := buildSearchModalOverlay theme availW availH spec "All" "All projects" "Any time" "relevance" false {}
    let (ac2, overTree) ← shapeStub ac1 sc overRaw
    let overBox := layoutNode sc none theme.palette.focusRing 0 0 availW availH overTree.toLayoutNode
    let overOut := buildSceneFromLayout sc {} theme overTree overBox (recordNodes := false)
    let winRect : Rect := ⟨0, 0, Int.ofNat bw, Int.ofNat bh⟩
    let winRad := scaleSubPx sc (pxToSub 12)
    let inner := out.prims ++ #[.backdropBlur (scaleSubPx sc (pxToSub 6))] ++ overOut.prims
    return (bw, bh, ac2.finishUploads, #[.clipPushRounded winRect (winRad, winRad, winRad, winRad), .layerPush 255] ++ inner ++ #[.layerPop, .clipPop])
  -- 1. Surface alphas, premultiplication, 12px corners (normal & backdrop-blur modal), dark/light × 1x/2x
  for isDark in [true, false] do
    let expSb : UInt8 := if isDark then 199 else 219
    for sc in [120, 240] do
      let f := sc / 120
      let (bw, bh, ac, prims) ← buildScene (mkState isDark sc 0) 640 420 false
      let (fb, _) := Vulkan.rasterizeScene bw bh 0 ac prims
      for (cx, cy) in [(0, 0), (bw - 1, 0), (0, bh - 1), (bw - 1, bh - 1)] do
        check (pxAt fb bw cx cy == (0, 0, 0, 0)) s!"corner ({cx},{cy}) not transparent (dark={isDark} sc={sc})"
      let mut hasAA := false
      for k in [1 : 12 * f] do
        let (_, _, _, a) := pxAt fb bw k k
        if a > 0 && a < expSb then hasAA := true
      check hasAA s!"missing AA corner transition (dark={isDark} sc={sc})"
      let (sr, sg, sb, sa) := pxAt fb bw (10 * f) (350 * f)
      check (sa == expSb && sr <= sa && sg <= sa && sb <= sa) s!"sidebar alpha/premul mismatch (dark={isDark} sc={sc}): ({sr},{sg},{sb},{sa})"
      let (_, _, _, hdrA) := pxAt fb bw (420 * f) (10 * f)
      let (_, _, _, mainA) := pxAt fb bw (420 * f) (220 * f)
      check (hdrA == 255 && mainA == 255) s!"main pane must be 100% solid (dark={isDark} sc={sc}): hdr={hdrA} main={mainA}"
    let (bw, bh, acM, primsM) ← buildScene (mkState isDark 120 0) 640 420 true
    let (fbM, _) := Vulkan.rasterizeScene bw bh 0 acM primsM
    for (cx, cy) in [(0, 0), (bw - 1, 0), (0, bh - 1), (bw - 1, bh - 1)] do
      check (pxAt fbM bw cx cy == (0, 0, 0, 0)) s!"modal blur corner ({cx},{cy}) leaked (dark={isDark})"
    -- The blur must not drag the transparent window corners into the solid main pane.
    for (cx, cy) in [(bw - 14, 14), (bw - 20, 6), (bw - 6, 20), (bw - 14, bh - 15), (bw - 6, bh - 21)] do
      let (_, _, _, a) := pxAt fbM bw cx cy
      check (a == 255) s!"modal blur thinned the main pane at ({cx},{cy}): alpha={a} (dark={isDark})"
  -- A rounded clip around an opacity layer attenuates its edge once, not once per nesting level.
  let raster (scene : Scene) : Array UInt8 :=
    (Vulkan.rasterizeScene 64 64 0 { pageWidth := 1024, pageHeight := 1024, pad := 1 } scene).1.data
  let clip : Prim := .clipPushRounded ⟨8, 8, 48, 48⟩ (12, 12, 12, 12)
  let fill : Prim := .rrect ⟨0, 0, 64, 64⟩ 0xFFFFFFFF (0, 0, 0, 0) (0, 0, 0, 0) 0
  let flat := raster #[clip, fill, .clipPop]
  check (flat.any fun a => a > 0 && a < 255) "rounded clip fixture has no anti-aliased edge"
  check (raster #[clip, .layerPush 255, fill, .layerPop, .clipPop] == flat)
    "a rounded clip around a layer must clip it once, exactly like the same fill without the layer"
  -- Clip commands inside a layer neither outlive it nor widen its render area, on both renderers.
  let area : Rect := ⟨8, 8, 48, 48⟩
  let leaked : Scene := #[clip, .layerPush 255, .clipPush ⟨8, 8, 4, 4⟩, .layerPop, fill, .clipPop]
  let escaped : Scene := #[.clipPush area, .layerPush 255, .clipPop, fill, .layerPop, .clipPop]
  let scissors (scene : Scene) : List Rect :=
    (Vk.lowerScene 64 64 scene).ops.toList.filterMap fun op =>
      match op with
      | .drawBatch _ _ scissor => some scissor
      | _ => none
  check (raster leaked == flat) "a clip left open inside a layer outlived its layerPop on CPU"
  check (scissors leaked == [area]) s!"a clip left open inside a layer outlived its layerPop on GPU: {repr (scissors leaked)}"
  check (scissors escaped == [area]) s!"an unmatched clipPop widened the layer scissor on GPU: {repr (scissors escaped)}"
  -- 2. Active 4-quadrant rotation, stationary paused bars, and awaiting_user Bot fallback
  let rasterLead (status : String) (phase : Nat) : IO ByteArray := do
    let (ac, n) ← shapeStub ({ pageWidth := 1024, pageHeight := 1024, pad := 1 }) 120 (liveMissionLead orbDarkTheme status phase)
    let box := layoutNode 120 none orbDarkTheme.palette.focusRing 0 0 (pxToSub 16) (pxToSub 16) n.toLayoutNode
    let out := buildSceneFromLayout 120 {} orbDarkTheme n box (recordNodes := false)
    return (Vulkan.rasterizeScene 16 16 0 ac.finishUploads out.prims).1
  let q0 ← rasterLead "active" 0
  let q15 ← rasterLead "active" 15
  let q30 ← rasterLead "active" 30
  let q45 ← rasterLead "active" 45
  check (q0 != q15 && q15 != q30 && q30 != q45 && q45 != q0 && q0 != q30) "active spinner must rotate through all 4 quadrants"
  let pb0 ← rasterLead "paused" 0
  let pb30 ← rasterLead "paused" 30
  check (pb0 == pb30) "paused badge must be stationary"
  let (_, _, _, lbA) := pxAt pb0 16 5 8
  let (_, _, _, midA) := pxAt pb0 16 8 8
  let (_, _, _, rbA) := pxAt pb0 16 10 8
  check (lbA > 128 && midA == 0 && rbA > 128) s!"paused badge bars mismatch: l={lbA} m={midA} r={rbA}"
  let waitFb ← rasterLead "awaiting_user" 0
  let (acBot, nBot) ← shapeStub ({ pageWidth := 1024, pageHeight := 1024, pad := 1 }) 120 (chromeIcon "mission" orbDarkTheme.palette.textMuted)
  let bBot := layoutNode 120 none orbDarkTheme.palette.focusRing 0 0 (pxToSub 16) (pxToSub 16) nBot.toLayoutNode
  let (botFb, _) := Vulkan.rasterizeScene 16 16 0 acBot.finishUploads (buildSceneFromLayout 120 {} orbDarkTheme nBot bBot (recordNodes := false)).prims
  check (waitFb == botFb) "awaiting_user badge must render Bot icon"
  -- 3. Pure --leanui vs hybrid EmbeddedSidebar pixel-exact parity (0 diff pixels across sidebar & badges)
  for isDark in [true, false] do
    let (bw, bh, acP, primsP) ← buildScene (mkState isDark 120 18) 640 420 false
    let (fbP, _) := Vulkan.rasterizeScene bw bh 0 acP primsP
    let lStr := if isDark then "0" else "1"
    let req := String.intercalate "\n"
      [ s!"219\t420\t1\t{lStr}\t0\t18"
      , "101\tnav:new-agent\tnav\tNew Agent\t0\t\t⌘N\t0\t0\t0\t"
      , "102\tnav:inbox\tnav\tInbox\t0\t\t⌘I\t3\t0\t0\t"
      , "108\tsection:projects\tsection\tProjects\t0\t\t\t0\t0\t0\t"
      , "130\tproject:orb\tproject\tOrb\t0\t\t\t0\t0\t1\t"
      , "1001\tmission:m-active\tmission\tActive\t1\tactive\t\t0\t0\t0\t"
      , "1002\tmission:m-paused\tmission\tPaused\t1\tpaused\t\t0\t0\t0\t"
      , "1003\tmission:m-done\tmission\tDone\t1\tcompleted\t\t0\t0\t0\t"
      , "1004\tmission:m-fail\tmission\tFailed\t1\tfailed\t\t0\t0\t0\t"
      , "1005\tmission:m-wait\tmission\tWaiting\t1\tawaiting_user\t\t0\t0\t0\t"
      , "103\tnav:settings\tfooter\tSettings\t0\t\t\t0\t0\t0\t"
      ]
    let aRef ← IO.mkRef ({ pageWidth := 1024, pageHeight := 1024, pad := 1 } : Text.GlyphAtlasCache)
    let cRef ← IO.mkRef ({ enabled := false } : EmbeddedSidebarCache)
    let fr ← prepareSidebarFrame req aRef cRef shapeStub 0
    let (fbH, _) := Vulkan.rasterizeScene 219 420 0 (← aRef.get) fr.scene.prims
    let mut diffs := 0
    for y in [120 : 360] do
      for x in [14 : 210] do
        if pxAt fbP bw x y != pxAt fbH 219 x y then diffs := diffs + 1
    check (diffs == 0) s!"pure vs hybrid sidebar mismatch (dark={isDark}): {diffs} pixels"
  -- 4. Vulkan 1.3 GPU readback parity on base shell & backdrop-blur modal (when ICD available)
  if let .ok rb0 ← Vk.createOffscreenReadback false true then
    let rbRef ← IO.mkRef rb0
    try
      for withModal in [false, true] do
        let (bw, bh, ac, prims) ← buildScene (mkState true 120 24) 640 420 withModal
        let (cpuFb, _) := Vulkan.rasterizeScene bw bh 0 ac prims
        let (rb', res) ← Vk.renderOffscreenInstanced (← rbRef.get) bw bh 0 ac prims true
        rbRef.set rb'
        match res with
        | .error e => throw (IO.userError s!"GPU readback failed (modal={withModal}): {e}")
        | .ok gpuFb =>
          let mut maxD := 0
          for i in [:min cpuFb.size gpuFb.size] do
            let x := (cpuFb.get! i).toNat
            let y := (gpuFb.get! i).toNat
            let d := if x >= y then x - y else y - x
            if d > maxD then maxD := d
          check (maxD <= 2) s!"CPU vs GPU window-effects delta={maxD} > 2 (modal={withModal})"
          for (cx, cy) in [(0, 0), (bw - 1, 0), (0, bh - 1), (bw - 1, bh - 1)] do
            check (pxAt gpuFb bw cx cy == (0, 0, 0, 0)) s!"GPU corner ({cx},{cy}) not transparent (modal={withModal})"
    finally
      Vk.destroyOffscreenReadback (← rbRef.get)
  else if (← IO.getEnv "ORB_REQUIRE_WINDOW_EFFECTS_GPU") == some "1" then
    throw (IO.userError "no Vulkan device for the GPU window-effects readback")

/-- U7 cache-vs-uncached regression checks covering Finding 2 (offscreen `focusableOrder`),
Finding 3 (single-line opening fence + 4-backtick Mermaid guard), and Finding 4
(`.missionSplitDiff` / `sidePanelOpen` hover & stream width parity). -/
private def u7CacheParitySelfTest (cfg : Runtime.RuntimeConfig) : IO Unit := do
  let checkParity (label : String) (st : DesktopState) (hover? : Option EntityId := none) : IO Unit := do
    let rt0 ← Runtime.initRuntime { cfg with headless := true, width := 1280, height := 800 } st
    try
      let rtBase := { rt0 with focus := st.initialFocusState, hoveredEntity := hover? }
      let rtCached ← Runtime.stepFrame rtBase (desktopReducer rtBase) renderDesktopFrame
      let rtUncached ← Runtime.stepFrame rtBase.markFullDamage (desktopReducer rtBase) renderDesktopFrame
      unless rtCached.vulkan.framebuffer == rtUncached.vulkan.framebuffer do
        throw <| IO.userError s!"u7 cache parity ({label}): framebuffer differs from uncached full repaint"
      unless rtCached.focusableOrder == rtUncached.focusableOrder do
        throw <| IO.userError s!"u7 cache parity ({label}): focusableOrder differs ({repr rtCached.focusableOrder} vs {repr rtUncached.focusableOrder})"
    finally
      Runtime.shutdownRuntime rt0
  let baseLive : DesktopState :=
    { DesktopState.liveUnavailable cfg.darkTheme cfg.scale120 with
      screen := .missionTranscript
      connectionBinding := "u7-parity"
      openMission := some "m-u7-p"
      sidebarRows := defaultSidebarRows .missionTranscript }
  -- 1. Single-line opening fence `"```lean"` (no newline yet)
  checkParity "single-line-fence"
    { baseLive with stream := { shown := ["```lean"], pending := [], renders := 2 } }
  -- 2. Four-backtick line inside a Mermaid fence followed by a blank line and a subsequent code fence
  let trickyMermaid := "```mermaid\nflowchart LR\n  A --> B\n````\n\n  B --> C\n```"
  if transcriptCommitSafe "```mermaid\nflowchart LR\n  A --> B\n````\n\n" then
    throw <| IO.userError "u7 cache parity: transcriptCommitSafe accepted 4-backtick closer"
  checkParity "mermaid-4tick-fence"
    { baseLive with stream := { shown := [trickyMermaid], pending := [], renders := 2 } }
  -- Incremental multi-block stream: 4-backtick Mermaid block followed by a fenced code block with blank line
  let rtInc0 ← Runtime.initRuntime { cfg with headless := true, width := 1280, height := 800 } baseLive
  try
    let mut rtInc := { rtInc0 with focus := baseLive.initialFocusState }
    for chunk in [ "```mermaid\nflowchart LR\n  A --> B\n````\n\n"
                 , "  B --> C\n```\n\n```lean\ndef foo := 1\n\n"
                 , "def bar := 2\n```\n\nDone" ] do
      let (nextSt, dmg) := applyStreamFrame cfg.scale120 rtInc.viewportDeviceRect rtInc.app [chunk]
      let rtNext := { rtInc with app := nextSt, damage := dmg.elim rtInc.damage (Damage.add rtInc.damage) }
      let rtFull ← Runtime.stepFrame rtNext.markFullDamage (desktopReducer rtNext) renderDesktopFrame
      rtInc ← Runtime.stepFrame rtNext (desktopReducer rtNext) renderDesktopFrame
      unless rtInc.vulkan.framebuffer == rtFull.vulkan.framebuffer do
        throw <| IO.userError s!"u7 cache parity (incremental 4-tick mermaid + lean fence): framebuffer mismatch"
      unless rtInc.focusableOrder == rtFull.focusableOrder do
        throw <| IO.userError s!"u7 cache parity (incremental 4-tick mermaid + lean fence): focusableOrder mismatch"
  finally
    Runtime.shutdownRuntime rtInc0
  -- 3. Long transcript with history banner + offscreen Mermaid nodes scrolled to bottom
  checkParity "virtualized-focus-order"
    { baseLive with
      historyHasMore := true
      liveTurns := buildLongTranscriptTurns 40
      scroll := { pinned := true, topSub := 0 } }
  -- 4. Split-diff hover on history banner & sidePanelOpen plain stream width
  checkParity "split-diff-hover-banner"
    { baseLive with
      screen := .missionSplitDiff
      historyHasMore := true
      liveTurns := ["Turn one"]
      stream := { shown := ["plain split stream text"], pending := [], renders := 2 } }
    (some loadOlderTurnsId)
  checkParity "side-panel-plain-stream"
    { baseLive with
      sidePanelOpen := true
      liveData := false
      stream := { shown := ["word1 word2 word3 word4 word5 word6 word7 word8 word9 word10"], pending := [], renders := 2 } }

  -- 5. Space-only runs in cached live turns and pre-shaped plain streams (must never be double-shaped)
  checkParity "cached-space-only-runs"
    { baseLive with
      liveTurns :=
        [ "**bold** `code` and **a** *b*"
        , "```lean\ndef f :=\n  \n  1\n```" ] }
  checkParity "plain-stream-leading-double-spaces"
    { baseLive with
      stream := { shown := ["  Hello  world"], pending := [], renders := 2 } }
  checkParity "plain-stream-nonlive-spaces"
    { baseLive with
      liveData := false
      stream := { shown := ["  Hello  world   "], pending := [], renders := 2 } }
  -- 6. Open outer code fence containing an unclosed ```mermaid snippet after an earlier committed Mermaid diagram
  let rtSeg0 ← Runtime.initRuntime { cfg with headless := true, width := 1280, height := 800 } baseLive
  try
    let mut rtSeg := { rtSeg0 with focus := baseLive.initialFocusState }
    for chunk in [ "```mermaid\nflowchart LR\n  A --> B\n```\n\n"
                 , "```markdown\n```mermaid\nflowchart LR\n  C --> D" ] do
      let (nextSt, dmg) := applyStreamFrame cfg.scale120 rtSeg.viewportDeviceRect rtSeg.app [chunk]
      let rtNext := { rtSeg with app := nextSt, damage := dmg.elim rtSeg.damage (Damage.add rtSeg.damage) }
      let rtFull ← Runtime.stepFrame rtNext.markFullDamage (desktopReducer rtNext) renderDesktopFrame
      rtSeg ← Runtime.stepFrame rtNext (desktopReducer rtNext) renderDesktopFrame
      unless rtSeg.vulkan.framebuffer == rtFull.vulkan.framebuffer do
        throw <| IO.userError "u7 cache parity (committed mermaid + unclosed nested mermaid): framebuffer mismatch"
      unless rtSeg.focusableOrder == rtFull.focusableOrder do
        throw <| IO.userError "u7 cache parity (committed mermaid + unclosed nested mermaid): focusableOrder mismatch"
  finally
    Runtime.shutdownRuntime rtSeg0

/-- Check resolved editor admission, promotion and byte-to-scalar rebasing outside timed frames. -/
private def checkEditorRuns (face : Text.FontHandle) (style : TextStyle) : IO Unit := do
  let editor := fun (ac : Text.GlyphAtlasCache) (txt : String) (hard : Bool) (start : Nat) => do
    let r := { composerSynthRun style txt with editorStart := some start, hardBreakAfter := hard }
    let raw := WidgetNode.text (BoxStyle.row 0) 1280 [r]
    let (next, .mk _ _ _ _ (.text _ [run] _) _) ←
      shapeWidgetTreeWithSkip ac face face face face face 120 none raw
      | throw (IO.userError "editor: missing shaped run")
    unless run.editorStart == some start && run.hardBreakAfter == hard && !run.glyphs.isEmpty do
      throw (IO.userError "editor: lost run metadata")
    return (next, run.glyphs.map (·.cluster))
  for bytes in [128, 129, 512, 513] do
    let txt := String.ofList (List.replicate (bytes / 2) 'é' ++ List.replicate (bytes % 2) 'x')
    for hard in [false, true] do
      let (ac, _) ← editor {} txt hard 0
      let expected := bytes == 128 || (hard && bytes ≤ 512)
      unless ac.resolvedMap.size == (if expected then 1 else 0) do
        throw (IO.userError s!"editor admission: {bytes} bytes, hard={hard}")
  let rtl := String.ofList (List.replicate 65 'א')
  let (cold, miss) ← editor {} rtl true 3
  let mut full := cold
  let line := fun i => rtl ++ toString (i : Nat)
  for i in [:31] do full := (← editor full (line i) true 0).1
  -- Start a new generation with all 32 long entries still in the old one.
  let old := { full with resolvedPrevMap := full.resolvedMap, resolvedMap := {} }
  let (warm, hit) ← editor old rtl true 17
  let indices := (List.range 65).reverse
  unless warm.shapeHits == old.shapeHits + 1 && miss == indices.map (· + 3) &&
      hit == indices.map (· + 17) && warm.resolvedMap.size == 1 && warm.resolvedPrevMap.size == 31 do
    throw (IO.userError "editor: RTL promotion or scalar rebasing failed")
  let (blocked, _) ← editor warm (line 31) true 0
  let (short, _) ← editor blocked "ok" false 0
  unless blocked.resolvedMap.size == 1 && blocked.resolvedPrevMap.size == 31 &&
      short.resolvedMap.size == 2 && short.resolvedPrevMap.size == 31 do
    throw (IO.userError "editor: long-run cap or short-label admission failed")

/-- Exercise the production cache and full renderer, with assembly reuse ablated in place.
Counters assert work rather than treating a timing improvement as evidence of correctness. -/
private def typingTranscriptSelfTest (cfg : Runtime.RuntimeConfig) (iters : Nat := 12) : IO Unit := do
  let st : DesktopState := {
    DesktopState.liveUnavailable cfg.darkTheme cfg.scale120 with
    screen := .missionTranscript, openMission := some "typing-test", connectionBinding := "typing-test"
    liveTurns := (List.range 1000).map fun i =>
      if i % 100 == 0 then s!"Turn {i}\n```mermaid\nflowchart LR\n A --> B\n```"
      else s!"Turn {i}: **completed** text with `code` and a distinct result."
    historyHasMore := true, historyNextCursor := some 10
    missionCards := [{ (default : MissionSummaryCard) with missionId := "typing-test", title := "Typing test", status := "active" }] }
  let rt0 ← Runtime.initRuntime { cfg with headless := true, width := 1280, height := 800 } st
  try
    transcriptRenderCacheRef.set {}
    transcriptCacheStatsRef.set {}
    let mut rt := { rt0 with focus := st.initialFocusState, forceFullRepaint := false }
    rt ← Runtime.stepFrameWithRegions rt desktopReducer renderDesktopView
    let cold ← transcriptCacheStatsRef.get
    unless cold.turnMisses == 1000 && (← transcriptRenderCacheRef.get).turns.size == 1000 do
      throw (IO.userError s!"typing cache: cold working set incomplete: {repr cold}")
    checkEditorRuns rt0.primaryFont (Theme.bodyText st.theme)
    -- Atlas resets may repack UVs differently in the full renderer. Compare editor
    -- geometry/clusters, not resource addresses; pixels above use each frame's atlas.
    let observeRegions (rs : List Runtime.ScrollRegion) :=
      rs.map fun (r : Runtime.ScrollRegion) =>
        let lines := r.textLines.map fun (l : WrappedLine) => { l with glyphs := l.glyphs.map fun (g : PositionedGlyph) =>
          { g with glyph := { g.glyph with atlasSrc := ⟨0, 0, 0, 0⟩, atlasPage := 0 } } }
        (r.id, r.bounds, r.limitY, r.offsetY, r.hasScrollbar, lines)
    let parity (label : String) (next : Runtime.RuntimeState DesktopState) : IO Unit := do
      let ((acA, clearA, sceneA, hitsA, focusA), regionsA) ← renderDesktopView next
      let ((acB, clearB, sceneB, hitsB, focusB), regionsB) ← renderDesktopView next.markFullDamage
      let (w, h) := next.wayland.deviceBufferSize
      let (fbA, _) := Vulkan.rasterizeScene w h clearA acA sceneA next.vulkan.images
      let (fbB, _) := Vulkan.rasterizeScene w h clearB acB sceneB next.vulkan.images
      unless fbA == fbB && hitsA == hitsB && focusA == focusB &&
          observeRegions regionsA == observeRegions regionsB do
        throw (IO.userError s!"typing cache parity: {label}; pixels={fbA == fbB}, hits={hitsA == hitsB}, focus={focusA == focusB}, scroll={observeRegions regionsA == observeRegions regionsB}")
    -- Warm-hit parity must actually take the hit, including an IME update and focus paint.
    let draft := { st.composer with text := "draft", cursorOffset := 2, imePreeditText := "候補" }
    let edited := { rt with
      app := { st with composer := draft, imeCursorHidden := true }
      focus := { owner := some loadOlderTurnsId }, focusVisible := true }
    parity "warm IME/focus" edited
    unless (← transcriptCacheStatsRef.get).reuseHits == 1 do
      throw (IO.userError "typing cache: warm IME/focus did not reuse rows")
    -- Restore a warm cache after the independent full-render oracle.
    let ((acWarm, _, _, _, _), _) ← renderDesktopView rt
    rt := { rt with atlas := acWarm }
    -- Warm the identical edit trace for both arms (including glyph subpixel phases).
    for _ in List.range iters do
      let (app, damage) := stepDesktopEvent cfg.scale120 rt.viewportDeviceRect rt.app (.text "x")
      rt ← Runtime.stepFrameWithRegions { rt with app, damage } desktopReducer renderDesktopView
    let viewTimeRef ← IO.mkRef (0 : Nat)
    let timedView (next : Runtime.RuntimeState DesktopState) := do
      let start ← IO.monoNanosNow
      let result ← renderDesktopView next
      viewTimeRef.set (((← IO.monoNanosNow) - start) / 1000)
      return result
    for ablate in [false, true] do
      rt := { rt with app := st }
      transcriptCacheStatsRef.set {}
      let mut times : Array Nat := #[]
      let mut frameTimes : Array Nat := #[]
      let framesBefore := rt.framesRendered
      for _ in List.range iters do
        if ablate then transcriptRenderCacheRef.modify fun c => { c with assembled := none }
        let start ← IO.monoNanosNow
        let (app, damage) := stepDesktopEvent cfg.scale120 rt.viewportDeviceRect rt.app (.text "x")
        let next := { rt with app, damage, forceFullRepaint := false }
        rt ← Runtime.stepFrameWithRegions next desktopReducer timedView
        frameTimes := frameTimes.push (((← IO.monoNanosNow) - start) / 1000)
        times := times.push (← viewTimeRef.get)
      unless rt.framesRendered - framesBefore == iters && rt.app.composer.text == String.ofList (List.replicate iters 'x') do
        throw (IO.userError "typing cache: skipped frame or lost text edit")
      let stats ← transcriptCacheStatsRef.get
      unless stats.turnMisses == 0 &&
          (if ablate then stats.assemblies == iters && stats.turnHits == 1000 * iters
           else stats.reuseHits == iters && stats.assemblies == 0) do
        throw (IO.userError s!"typing cache: unexpected work: {repr stats}")
      let sorted := times.qsort (· < ·)
      let frames := frameTimes.qsort (· < ·)
      let retainedTurns := (← transcriptRenderCacheRef.get).turns.size
      let rawFrames := String.intercalate "," (frameTimes.toList.map toString)
      let rawViews := String.intercalate "," (times.toList.map toString)
      IO.println s!"\{\"timing_scope\": \"text_event_to_cpu_frame\", \"event_cpu_us\": [{rawFrames}], \"view_us\": [{rawViews}], \"cold_turn_misses\": {cold.turnMisses}, \"retained_turns\": {retainedTurns}, \"measured_frames\": {rt.framesRendered - framesBefore}, \"typing_transcript\": true, \"ablate_assembly_reuse\": {ablate}, \"turns\": 1000, \"frame_p50_ms\": {fmtMs (frames[frames.size / 2]?.getD 0)}, \"frame_p95_ms\": {fmtMs (frames[min (frames.size - 1) (frames.size * 95 / 100)]?.getD 0)}, \"work_units\": {iters}, \"error_count\": 0, \"view_p50_ms\": {fmtMs (sorted[sorted.size / 2]?.getD 0)}, \"view_p95_ms\": {fmtMs (sorted[min (sorted.size - 1) (sorted.size * 95 / 100)]?.getD 0)}, \"reuse_hits\": {stats.reuseHits}, \"assemblies\": {stats.assemblies}, \"turn_hits\": {stats.turnHits}, \"turn_misses\": {stats.turnMisses}}"
    -- Each state change must miss before independently matching full paint. The retained
    -- turn working set is exercised by streaming/scroll changes above 512 turns.
    let changes : List (String × DesktopState) := [
      ("history loading", { st with historyLoading := true }),
      ("history retry", { st with historyLoadError := true }),
      ("history exhausted", { st with historyHasMore := false }),
      ("older prepend", { st with liveTurns := "older turn" :: st.liveTurns, scroll := { pinned := false, topSub := pxToSub 100 } }),
      ("stream delta", { st with stream := { shown := ["streaming **text**"], pending := [], renders := 2 } }),
      ("turn boundary", { st with liveTurns := st.liveTurns ++ ["finished stream"] }),
      ("scroll", { st with scroll := { pinned := false, topSub := pxToSub 200 } }),
      ("side panel", { st with sidePanelOpen := true }),
      ("split", { st with screen := .missionSplitDiff }),
      ("mission", { st with openMission := some "other", liveTurns := ["other mission"] }),
      ("status", { st with missionCards := [{ (default : MissionSummaryCard) with missionId := "typing-test", status := "completed" }] }) ]
    let checkMiss (label : String) (next : Runtime.RuntimeState DesktopState) : IO Unit := do
      let ((warmAc, _, _, _, _), _) ← renderDesktopView rt
      let next := { next with atlas := if next.atlas.generation == rt.atlas.generation then warmAc else next.atlas }
      transcriptCacheStatsRef.set {}
      parity label next
      unless (← transcriptCacheStatsRef.get).assemblies == 1 do
        throw (IO.userError s!"typing cache: failed to invalidate {label}")
    for (label, app) in changes do checkMiss label { rt with app }
    checkMiss "hover" { rt with hoveredEntity := some loadOlderTurnsId }
    checkMiss "session" { rt with sessionId := rt.sessionId + 1 }
    checkMiss "atlas" { rt with atlas := rt.atlas.resetAll }
    checkMiss "theme" { rt with app := { st with theme := { st.theme with palette := { st.theme.palette with textPrimary := 0xE0A080FF } } } }
    checkMiss "font" { rt with boldFont := rt.monoFont }
    checkMiss "image" { rt with vulkan := { rt.vulkan with images := #[{ width := 1, height := 1, rgba := ByteArray.empty, generation := 1 }] } }
    -- Runtime geometry/scale invalidation is also covered by the context guards; use
    -- native runtime dimensions here so fractional-scale layout reaches the real renderer.
    checkMiss "height" { rt with wayland := { rt.wayland with pendingH := 720 } }
    checkMiss "width" { rt with wayland := { rt.wayland with pendingW := 1100 } }
    checkMiss "scale" { rt with wayland := { rt.wayland with scale120 := 150 } }
    -- Font close/reopen may reuse a FreeType address. Both cache tiers must observe
    -- the stable fontId even when every face pointer stays unchanged.
    let fontChanges := [
      ("primary fontId", { rt with primaryFont := { rt.primaryFont with fontId := rt.primaryFont.fontId + 10000 } }),
      ("mono fontId", { rt with monoFont := { rt.monoFont with fontId := rt.monoFont.fontId + 10000 } }),
      ("bold fontId", { rt with boldFont := { rt.boldFont with fontId := rt.boldFont.fontId + 10000 } }),
      ("medium fontId", { rt with mediumFont := { rt.mediumFont with fontId := rt.mediumFont.fontId + 10000 } }),
      ("semibold fontId", { rt with semiboldFont := { rt.semiboldFont with fontId := rt.semiboldFont.fontId + 10000 } }) ]
    for (label, next) in fontChanges do
      checkMiss label next
      unless (← transcriptCacheStatsRef.get).turnMisses == 1000 do
        throw (IO.userError s!"typing cache: retained rows survived {label}")
    let style := Theme.bodyText st.theme
    let (fontAc, _) ← shapeDesktopRuns rt.atlas rt.primaryFont cfg.scale120 style "font identity"
    let alias := { rt.primaryFont with fontId := rt.primaryFont.fontId + 50000 }
    let (aliasAc, _) ← shapeDesktopRuns fontAc alias cfg.scale120 style "font identity"
    unless aliasAc.misses > fontAc.misses do
      throw (IO.userError "typing cache: short-label cache ignored fontId")
    let warmTranscript : IO (Runtime.RuntimeState DesktopState × TranscriptRenderCache) := do
      let app := { st with stream := {
        shown := ["committed **prefix**\n\nopen **tail**\nstill open"], pending := [], renders := 2 } }
      let ((ac, _, _, _, _), _) ← renderDesktopView { rt with app }
      let cache ← transcriptRenderCacheRef.get
      unless cache.turns.size == 1000 && !cache.streamPrefix.rows.isEmpty && !cache.lineCache.isEmpty do
        throw (IO.userError "typing cache: lifecycle fixture did not retain all cache tiers")
      return ({ rt with app, atlas := ac }, cache)
    let sameRetained (a b : TranscriptRenderCache) :=
      a.context == b.context && a.assembled.map Prod.fst == b.assembled.map Prod.fst &&
        a.turns.size == b.turns.size && a.plainStream.fullText == b.plainStream.fullText
    for full in [false, true] do
      for (label, app) in [
          ("leave", { st with screen := .controlPopulated }),
          ("close", { st with openMission := none }),
          ("disconnect", { st with liveData := false }) ] do
        let (warmRt, _) ← warmTranscript
        parity s!"{label}, full={full}" { warmRt with app, forceFullRepaint := full }
        let released ← transcriptRenderCacheRef.get
        unless released.turns.isEmpty && released.assembled.isNone &&
            released.streamPrefix.rows.isEmpty && released.lineCache.isEmpty do
          throw (IO.userError s!"typing cache: retained rows after {label}, full={full}")
      let (warmRt, saved) ← warmTranscript
      -- A foreign runtime rendering plain streaming text must not overwrite this
      -- runtime's retained transcript through the legacy plainStream path either.
      let foreign := { warmRt with
        sessionId := warmRt.sessionId + 1, forceFullRepaint := full
        app := { st with
          screen := .controlPopulated
          stream := { shown := ["foreign plain stream"], pending := [], renders := 2 } } }
      parity s!"foreign leave, full={full}" foreign
      unless sameRetained saved (← transcriptRenderCacheRef.get) do
        throw (IO.userError "typing cache: foreign navigation evicted retained rows")
    let (warmRt, saved) ← warmTranscript
    parity "active full repaint retains cache" warmRt.markFullDamage
    unless sameRetained saved (← transcriptRenderCacheRef.get) do
      throw (IO.userError "typing cache: full repaint evicted an active transcript")
    parity "split retains cache" { warmRt with app := { st with screen := .missionSplitDiff } }
    unless (← transcriptRenderCacheRef.get).turns.size == 1000 do
      throw (IO.userError "typing cache: split transcript lost its working set")
    -- Exercise the actual plainStream cache, then change context or pass through
    -- the non-live path. The live full-context gate must discard stale runs.
    let plain := { st with stream := { shown := ["plain stream tail"], pending := [], renders := 2 } }
    checkMiss "plain stream context" { rt with app := plain }
    checkMiss "plain stream fontId" { rt with app := plain, primaryFont := alias }
    let ((nonLiveAc, _, _, _, _), _) ← renderDesktopView
      { rt with app := { plain with liveData := false }, primaryFont := alias }
    let localPlain := { rt with app := { plain with liveData := false }, atlas := nonLiveAc }
    let initial ← transcriptRenderCacheRef.get
    unless initial.plainStream.fontId == alias.fontId && !initial.plainStream.stableText.isEmpty do
      throw (IO.userError "typing cache: plain stream fixture did not warm")
    parity "plain stream changed font ID" localPlain
    let refreshed ← transcriptRenderCacheRef.get
    unless refreshed.plainStream.fontId == rt.primaryFont.fontId do
      throw (IO.userError "typing cache: exact plain stream ignored font ID")
    let extended := { localPlain.app with
      stream := { shown := ["plain stream tail extended"], pending := [], renders := 3 } }
    let otherFace := { rt.monoFont with fontId := rt.primaryFont.fontId }
    parity "plain stream changed face" { localPlain with app := extended, primaryFont := otherFace }
    let changed ← transcriptRenderCacheRef.get
    unless changed.plainStream.face == otherFace.facePtr &&
        changed.plainStream.fullText == streamedText extended do
      throw (IO.userError "typing cache: plain stream prefix ignored font face")
    let stale := finalizedPlainStream changed changed.plainStream (changed.atlasGen + 1)
    unless stale.plainStream.fullText.isEmpty do
      throw (IO.userError "typing cache: published mixed-generation plain stream")
    -- Change only the body size. The palette, dark mode and font stay fixed.
    let larger := { extended.theme with
      typo := { extended.theme.typo with base := extended.theme.typo.base + pxToSub 2 } }
    let resized := { localPlain with app := { extended with theme := larger }, primaryFont := otherFace }
    parity "plain stream changed font size" resized
    let restyled ← transcriptRenderCacheRef.get
    unless restyled.plainStream.style.sizeSub == larger.typo.base &&
        restyled.plainStream.fullText == streamedText extended do
      throw (IO.userError "typing cache: exact plain stream ignored the body size")
    let _ ← renderDesktopView { resized with app := { resized.app with screen := .controlPopulated } }
    unless (← transcriptRenderCacheRef.get).plainStream.fullText.isEmpty do
      throw (IO.userError "typing cache: plain stream survived navigation")
    let ((reentryAc, _, _, _, _), _) ← renderDesktopView localPlain
    transcriptCacheStatsRef.set {}
    parity "plain stream reenter" { rt with app := plain, atlas := reentryAc }
    unless (← transcriptCacheStatsRef.get).turnMisses == 1000 do
      throw (IO.userError "typing cache: live context accepted non-live plainStream rows")
    -- The pinned shaper allocates new pages without resetting the atlas. Validate
    -- this on real glyphs, and inject a generation change at the production commit
    -- boundary to ensure neither old rows nor a mixed assembly can be retained.
    let tiny : Text.GlyphAtlasCache := { pageWidth := 16, pageHeight := 16 }
    let raw := screenTextLine st.theme (pxToSub 700) (pxToSub 24) (pxToSub 16) (pxToSub 24)
      st.theme.palette.textPrimary "Atlas page growth preserves the generation: ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    let (grown, _) ← shapeAndMeasureRows tiny rt.primaryFont rt.monoFont rt.boldFont
      rt.mediumFont rt.semiboldFont cfg.scale120 (pxToSub 700) [raw]
    unless grown.generation == tiny.generation && grown.pages.size > 1 do
      throw (IO.userError "typing cache: atlas growth changed generation or did not grow")
    let (_, saved) ← warmTranscript
    if let some (key, assembled) := saved.assembled then
      let unchanged := finalizedTranscriptCache saved key assembled key.context.atlasGen
      let changed := finalizedTranscriptCache saved key assembled (key.context.atlasGen + 1)
      unless sameRetained unchanged saved && changed.turns.isEmpty &&
          changed.lineCache.isEmpty && changed.streamPrefix.rows.isEmpty && changed.assembled.isNone do
        throw (IO.userError "typing cache: mixed-generation rows were published")
    else throw (IO.userError "typing cache: no real assembly for generation regression")
  finally
    transcriptRenderCacheRef.set {}
    Runtime.shutdownRuntime rt0

/-- `--self-test`: check live viewports, sidebar cache, window effects, WPE chrome, U7 cache parity, and quiescent rendering. -/
def runSelfTest (cfg : Runtime.RuntimeConfig) (initSt : DesktopState) : IO UInt32 := do
  unless liveViewportRegression do
    IO.eprintln "orb-desktop self-test: live viewport regression"
    return 1
  try
    embeddedSidebarCacheSelfTest
  catch e =>
    IO.eprintln s!"orb-desktop self-test: embedded sidebar cache regression: {e}"
    return 1
  try
    windowEffectsSelfTest
  catch e =>
    IO.eprintln s!"orb-desktop self-test: window effects regression: {e}"
    return 1
  try
    LeanUI.jsonSelfTest
    WpeSidebar.selfTest
    WpeShell.selfTest
    WpePalette.selfTest
    PageWatchdog.selfTest
  catch e =>
    IO.eprintln s!"orb-desktop self-test: WPE sidebar regression: {e}"
    return 1
  try
    imageTextureSelfTest
  catch e =>
    IO.eprintln s!"orb-desktop self-test: image texture regression: {e}"
    return 1
  try
    u7CacheParitySelfTest cfg
    typingTranscriptSelfTest cfg
  catch e =>
    IO.eprintln s!"orb-desktop self-test: U7 cache parity regression: {e}"
    return 1
  try
    LeanUI.WebView.selfTest
  catch e =>
    IO.eprintln s!"orb-desktop self-test: webview regression: {e}"
    return 1
  let rt0Raw ← Runtime.initRuntime { cfg with headless := true } initSt
  let rt0 := { rt0Raw with focus := initSt.initialFocusState }
  let mut rt ← Runtime.stepFrame rt0 (desktopReducer rt0) renderDesktopFrame
  rt ← Runtime.stepFrame rt (desktopReducer rt) renderDesktopFrame
  let transcript := DesktopState.forScreen .missionTranscript cfg.darkTheme cfg.scale120
  let editing := { transcript with composer := transcript.composer.insertText "alpha beta gamma" }
  let caretReappears := fun (hidden visible : DesktopState) => do
    let focused := { rt with focus := { rt.focus with owner := some 1 } }
    let ((_, _, withoutCaret, _, _), _) ← renderDesktopView { focused with app := hidden }
    let ((_, _, withCaret, _, _), _) ← renderDesktopView { focused with app := visible }
    pure (hidden.imeCursorHidden && !visible.imeCursorHidden && withCaret.size == withoutCaret.size + 1)
  let ((_, _, _, hits, focusOrder), scrollRegions) ← renderDesktopView { rt with app := editing }
  let editorOk ← show IO Bool from do
    let some r := scrollRegions.find? (·.id == Widgets.composerViewportId) | return false
    let rows := editorRows r.textLines editing.composer.text.length
    let some first := rows[0]?.bind (fun row => row.stops.find? (·.1 == 6)) | return false
    let some last := rows[0]?.bind (fun row => row.stops.find? (·.1 == 10)) | return false
    let reduce := desktopReducer { rt with app := editing, hitRegions := hits, focusableOrder := focusOrder, scrollRegions }
    let left := r.bounds.x + pxToSub 2 + first.2
    let right := r.bounds.x + pxToSub 2 + last.2
    let rowY := r.bounds.y + pxToSub 8
    -- A two-scalar ligature at a soft wrap has an interior stop and a
    -- painted trailing edge, even though its end caret belongs to row two.
    let glyph := fun (cluster width : Nat) (innerStops : List Nat) =>
      ({ glyph := { glyphId := 1, cluster, xAdvance := width, innerStops }, relX := 0, relY := 0, color := 0 } : PositionedGlyph)
    let wrapped := editorRows [
      { glyphs := [glyph 0 (pxToSub 12) [1]], widthSub := pxToSub 12, heightSub := pxToSub 18 },
      { glyphs := [glyph 2 (pxToSub 8) []], widthSub := pxToSub 8, heightSub := pxToSub 18, ySub := pxToSub 18 }] 3
    let ligature : ComposerBuffer := { text := "fiX" }
    let drag := (ligature.clickAt wrapped (pxToSub 6) 0).dragTo wrapped (pxToSub 8) (pxToSub 20)
    let [tailRect, nextRect] := selectionRectsForRows wrapped 1 3 | return false
    unless drag.selectedText == "iX" && tailRect.x == pxToSub 6 && tailRect.w == pxToSub 6 &&
        nextRect.w == pxToSub 8 do return false
    let ready := { editing with
      cloudLines := some [], cloudAccounts := [("codex", "account", "Ready")]
      sidebarRows := [{ widgetId := 130, rowId := "project:orb", kind := "project", title := "Orb" }]
      cloudDraft := editing.cloudDraft.insertText "untouched" }
    let onCloud := { ready with screen := .cloud }
    unless onCloud.cloudCanCreate && !ready.cloudCanCreate do return false
    let (clicked, _) := reduce ready (.pointerButton left rowY 0x110 true)
    let (hidden, _) := reduce clicked (.imeBatch 0 0 "" "ni" (-1) (-1))
    let (active, redraw) := reduce hidden (.preedit "ni" 1 1)
    unless redraw.isSome && hidden.composer.cursorOffset == 6 && (← caretReappears hidden active) do return false
    let (combined, _) := reduce hidden (.imeBatch 0 0 "你" "😀i" 4 4)
    let (partialByte, _) := reduce combined (.preedit "😀i" 3 3)
    unless !combined.imeCursorHidden && combined.composer.text == "alpha 你beta gamma" &&
        combined.composer.cursorOffset == 7 && editorCaretPos combined.composer == 8 &&
        partialByte.composer.imeCursorScalar == some 0 && !hidden.clearAllPreedit.imeCursorHidden do return false
    unless active.composer.imeCursorScalar == some 1 && editorCaretPos active.composer == 7 do return false
    let ((_, _, _, activeHits, _), activeRegions) ← renderDesktopView { rt with app := active }
    let some region := activeRegions.find? (·.id == Widgets.composerViewportId) | return false
    let activeRows := editorRows region.textLines active.composer.displayText.length
    let some stop := activeRows[0]?.bind (fun row => row.stops.find? (·.1 == 7)) | return false
    let composing := desktopReducer { rt with app := active, hitRegions := activeHits, scrollRegions := activeRegions }
    let inside := region.bounds.x + pxToSub 2 + stop.2
    let (placed, _) := composing active (.pointerButton inside rowY 0x110 true)
    let (committed, _) := composing placed (.imeBatch 0 0 "你" "" 0 0)
    unless placed.composer.cursorOffset == 6 && placed.composer.imeCursorScalar == some 1 &&
        committed.composer.text == "alpha 你beta gamma" && committed.composer.imeCursorScalar.isNone do return false
    let (same, focused) := reduce { clicked with composerDragOwner := none } (.pointerButton left rowY 0x110 true)
    unless focused.isSome && same.composer == clicked.composer && clicked.cloudDraft == ready.cloudDraft do return false
    for ev in [Event.composerReturn false, .key 0xff1b 0 .pressed, .pointerButton left rowY 0x111 true,
        .windowFocus false, .pointerLeave, .activate 1] do
      if (reduce clicked ev).1.composerDragOwner.isSome then return false
    let (different, _) := reduce { clicked with openMission := some "different" } (.pointerMove right rowY)
    unless different.composerDragOwner.isNone && different.composer == clicked.composer do return false
    let menu : MissionMenu := { mission := "", x := 0, y := 0 }
    let (covered, _) := reduce { clicked with missionMenu := some menu } (.pointerMove right rowY)
    unless covered.composerDragOwner.isNone && covered.composer == clicked.composer do return false
    let (selected, _) := reduce clicked (.pointerMove right rowY)
    let (released, _) := reduce selected (.pointerButton right rowY 0x110 false)
    let (pasted, _) := reduce released (.text "two\nlines")
    unless pasted.composer.text == "alpha two\nlines gamma" && pasted.composer.selectionAnchor.isNone do return false
    let (pre, _) := reduce released (.preedit "ni" 2 2)
    let (ime, _) := reduce pre (.imeBatch 0 0 "你" "" 0 0)
    unless ime.composer.text == "alpha 你 gamma" && ime.composer.selectionAnchor.isNone do return false
    let (typed, _) := reduce released (.text "B")
    return clicked.composer.cursorOffset == 6 && selected.composer.selectedText == "beta" &&
      released.composerDragOwner.isNone && typed.composer.text == "alpha B gamma"
  let cloudEditorOk ← show IO Bool from do
    let longDraft := editing.cloudDraft.insertText (String.intercalate "\n" (List.replicate 20 "alpha beta gamma"))
    let cloud := { editing with
      screen := .cloud, liveData := true, connectionBinding := "test"
      cloudMission := "test", cloudLines := some [], cloudActions := ["send"], cloudDraft := longDraft }
    let ((_, _, _, hits, _), regions) ← renderDesktopView { rt with app := cloud }
    let some r := regions.find? (·.id == Widgets.composerViewportId) | return false
    unless longDraft.wheelTop.isNone && r.offsetY == r.limitY && r.offsetY > pxToSub 20 do return false
    let reduce := desktopReducer { rt with app := cloud, hitRegions := hits, scrollRegions := regions }
    let dy := (pxToSub 20 : Int) - r.offsetY
    let (moved, _) := reduce cloud (.scroll (r.bounds.x + pxToSub 8) (r.bounds.y + pxToSub 8) 0 dy)
    let ((_, _, _, hits, _), regions) ← renderDesktopView { rt with app := moved }
    let some r := regions.find? (·.id == Widgets.composerViewportId) | return false
    unless moved.cloudDraft.wheelTop == some (pxToSub 20) && r.offsetY == pxToSub 20 do return false
    let rows := editorRows r.textLines longDraft.text.length
    let some row := rows[1]? | return false
    let some first := row.stops.find? (·.1 == 23) | return false
    let some last := row.stops.find? (·.1 == 27) | return false
    let reduce := desktopReducer { rt with app := moved, hitRegions := hits, scrollRegions := regions }
    let left := r.bounds.x + pxToSub 2 + first.2
    let right := r.bounds.x + pxToSub 2 + last.2
    let y := r.bounds.y + row.top + pxToSub 8 - r.offsetY
    let (clicked, _) := reduce moved (.pointerButton left y 0x110 true)
    let (selected, _) := reduce clicked (.pointerMove right y)
    let (released, _) := reduce selected (.pointerButton right y 0x110 false)
    let (hidden, _) := reduce released (.preedit "你i" (-1) (-1))
    let (pre, redraw) := reduce hidden (.imeBatch 0 0 "" "你i" 3 3)
    unless redraw.isSome && hidden.cloudDraft.cursorOffset == 27 && (← caretReappears hidden pre) do return false
    let (movedCaret, damage) := reduce pre (.preedit "你i" 99 99)
    unless pre.cloudDraft.imeCursorScalar == some 1 && editorCaretPos pre.cloudDraft == 28 &&
        movedCaret.cloudDraft.imeCursorScalar == some 2 && damage.isSome &&
        (pre.clearAllPreedit).cloudDraft.imeCursorScalar.isNone do return false
    let (ime, _) := reduce movedCaret (.imeBatch 0 0 "你" "" 0 0)
    unless ime.cloudDraft.text.startsWith "alpha beta gamma\nalpha 你 gamma\n" &&
        ime.cloudDraft.selectionAnchor.isNone && ime.cloudDraft.imeCursorScalar.isNone do return false
    let (typed, _) := reduce released (.text "B")
    let (bottom, _) := reduce moved (.scrollTo r.id (r.limitY + 1))
    return clicked.cloudDraft.cursorOffset == 23 && selected.cloudDraft.selectedText == "beta" &&
      released.composerDragOwner.isNone && typed.cloudDraft.text.startsWith "alpha beta gamma\nalpha B gamma\n" &&
      typed.cloudDraft.wheelTop.isNone && bottom.cloudDraft.wheelTop == some r.limitY &&
      bottom.composer == editing.composer && bottom.scroll == editing.scroll
  -- An overlay owns the pointer, yet a running row beneath it keeps its spinner region.
  let running : DesktopState := { DesktopState.liveUnavailable cfg.darkTheme cfg.scale120 with
    expandedProjects := ["orb"], screen := .controlEmpty
    sidebarRows :=
      [ { widgetId := 130, rowId := "project:orb", kind := "project", depth := 0, title := "Orb" }
      , { widgetId := 1001, rowId := "mission:m-active", kind := "mission", depth := 1, title := "Active", status := "active" } ] }
  let mut overlayFault : Option String := none
  for (name, over, backdrop) in
      [ ("mission menu", { running with missionMenu := some { mission := "", x := 0, y := 0 } }, 719)
      , ("search modal", { running with modal := .searchPalette defaultSearchDialogSpec }, searchBackdropId) ] do
    let ((_, _, _, regions, _), _) ← renderDesktopView { rt with app := over }
    match (runningRowRegions over regions).head? with
    | none => overlayFault := some s!"{name} hides the running row from the spinner tick"
    | some (_, row) =>
      if hitTest regions row.x row.y != some backdrop then
        overlayFault := some s!"{name} lets the pointer reach the row beneath it"
  Runtime.shutdownRuntime rt
  unless cloudEditorOk do
    IO.eprintln "orb-desktop self-test: cloud composer pointer or scroll isolation"
    return 1
  unless editorOk do
    IO.eprintln "orb-desktop self-test: shaped composer click, drag, or replacement"
    return 1
  if let some fault := overlayFault then
    IO.eprintln s!"orb-desktop self-test: {fault}"
    return 1
  if rt.framesRendered != 1 || rt.quiescentSkips < 1 then
    IO.eprintln s!"orb-desktop self-test: frames={rt.framesRendered}, skips={rt.quiescentSkips}"
    return 1
  IO.println "orb-desktop self-test: ok"
  return 0

/-- Device-pixel damage covering every visible running (`loader`) mission row, or `none` when no
    spinner is on screen, so a spinner tick repaints only those rows. -/
private def runningBadgeDamage (rt : Runtime.RuntimeState DesktopState) : Damage :=
  (runningRowRegions rt.app rt.hitRegions).foldl
    (fun damage (_, rect) => Damage.add damage (roundRect rt.wayland.scale120 rect)) none

/-- Main entry point for `OrbDesktop`. -/
def main (args : List String) : IO UInt32 := do
  if args.contains "--leanui-wpe" then
    let wpeArgs := args.filter (· != "--leanui-wpe")
    let envDemo? ← IO.getEnv "ORB_DEMO"
    let demoPreset? := WpeShell.parseDemoPreset wpeArgs envDemo?
    let runtimeArgs := WpeShell.stripDemoArgs wpeArgs
    return ← WpeShell.run (Runtime.parseRuntimeArgs runtimeArgs) shapeWidgetTree demoPreset?
  if let ["--bench-webview", n] := args then
    return ← BenchWebView.run (n.toNat?.getD 240)
  let dcfg := parseDesktopArgs args
  let rcfg := dcfg.runtimeCfg
  if let some iters := dcfg.benchIterations then
    return (← runDesktopBench rcfg iters dcfg.verifyRepaint)
  if let some typingIters := dcfg.benchTypingIterations then
    typingTranscriptSelfTest rcfg typingIters
    return 0
  if let some longIters := dcfg.benchLongIterations then
    return (← runLongTranscriptBench rcfg longIters dcfg.verifyRepaint)
  if let some wsiIters := dcfg.benchWsiIterations then
    return (← runWsiBench rcfg wsiIters)
  if let some path := dcfg.headlessGoldenAllPrims then
    return (← renderAllPrimsFixture false .disabled path)
  if let some path := dcfg.gpuReadbackAllPrims then
    return (← renderAllPrimsFixture true rcfg.gpuMode path)
  if let some rbDir := rcfg.gpuReadbackDir then
    return (← renderAll36GpuReadback rcfg.width rcfg.height rcfg.gpuMode rbDir dcfg.screenOpt)
  if let some allDir := dcfg.headlessGoldenAllDir then
    return (← renderAll36Goldens rcfg.width rcfg.height allDir)
  if let some outPath := rcfg.headlessGolden then
    let pathStr := outPath.toString
    if dcfg.screenOpt.isNone && !pathStr.endsWith ".png" then
      return (← renderAll36Goldens rcfg.width rcfg.height outPath)
    let scr := dcfg.screenOpt.getD .missionTranscript
    let ok ← renderSingleGoldenToFile rcfg.width rcfg.height scr rcfg.darkTheme rcfg.scale120 outPath
    return (if ok then 0 else 1)
  let scr := dcfg.screenOpt.getD .missionTranscript
  let initSt := if dcfg.screenOpt.isNone && !dcfg.selfTest then
    { DesktopState.liveUnavailable rcfg.darkTheme rcfg.scale120 with initialRosterPending := true }
  else DesktopState.forScreen scr rcfg.darkTheme rcfg.scale120
  if dcfg.selfTest then
    return (← runSelfTest rcfg initSt)
  try
    let animations ← try
      let pref ← IO.Process.output { cmd := "gsettings", args := #["get", "org.gnome.desktop.interface", "enable-animations"] }
      pure (pref.stdout.trimAscii != "false")
    catch _ => pure true
    let rt0 ← Runtime.openWindowRuntime rcfg "orb-desktop" initSt
    let capability ← IO.mkRef ({} : VoiceCapability)
    let voiceSlot ← IO.mkRef (none : Option VoiceSession)
    let slot ← IO.mkRef (none : Option LiveSubscription)
    let paintedFleetRef ← IO.mkRef ((initSt.fleetMachines.map (·.machineId)).toArray)
    let traceInbox := (← IO.getEnv "ORB_TRACE_INBOX_IDS") == some "1"
    let rt ← Runtime.withProducerWake fun wakeFd notify => do
      withLiveSources rcfg.darkTheme notify fun readSources => do
        let probe ← IO.asTask (prio := .dedicated) do
          capability.set (← probeVoice)
          notify
        try
          Runtime.runWindow { rt0 with focus := initSt.initialFocusState } desktopReducer
            (fun rt => do
              paintedFleetRef.set ((rt.app.fleetMachines.map (·.machineId)).toArray)
              renderDesktopView rt)
            (fun rt => do
              let vp := rt.viewportDeviceRect
              let appWithPainted := { rt.app with paintedFleetMachineIds := (← paintedFleetRef.get) }
              let (st, damage) ← readLiveFrame slot rt.wayland.scale120 vp appWithPainted notify
                (logicalSubSize? := some rt.wayland.logicalSubSize)
              if traceInbox && st.inboxAvailable &&
                  (!rt.app.inboxAvailable || st.inboxItems != rt.app.inboxItems || st.inboxEnabled != rt.app.inboxEnabled) then
                let ids := if st.inboxEnabled then st.inboxItems.map (·.mission) else []
                IO.eprintln ("Inbox badge IDs: " ++ String.intercalate "," ids)
              let phase := liveSpinnerPhase (← IO.monoMsNow)
              let spin := animations && phase != st.badgePhase
              let damage := if spin then (runningBadgeDamage rt).elim damage (Damage.add damage) else damage
              let st := if spin then { st with badgePhase := phase } else st
              let updated ← readSources st
              let next := updated.getD st
              let voiced ← pollVoice voiceSlot capability next notify
              return (voiced, if updated.isSome || voiced.voiceAvailable != next.voiceAvailable ||
                voiced.voicePhase != next.voicePhase then some vp else damage))
            (·.liveData) desktopFocusChange (some wakeFd) (·.writeRequest.isSome)
            (fun rt => animations && (runningBadgeDamage rt).isSome) desktopFocusTraps desktopImeSessionKey
            DesktopState.clearAllPreeditChecked
        finally
          discard (IO.wait probe)
          closeVoice voiceSlot
          closeLiveSubscription slot
    Runtime.shutdownRuntime rt
    return 0
  catch e =>
    IO.eprintln s!"orb-desktop-native: cannot run the window: {e}"
    return 1

end OrbDesktop

/-- Top-level C `main` entry point when linking `OrbDesktop/Main.lean` as the executable root. -/
def main (args : List String) : IO UInt32 :=
  OrbDesktop.main args
