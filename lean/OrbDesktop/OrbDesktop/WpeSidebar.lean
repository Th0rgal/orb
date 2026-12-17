import LeanUI.Json
import LeanUI.Defs

/-!
# Native sidebar model for `--leanui-wpe` (P3c of docs/ui/leanui-wpe.md)

The GTK shell's sidebar bridge (`linux_shell/gtk_leanui_model.c`, `gtk_chrome.c`) ported to Lean:
orb-locald's `native_chrome_get_rows` result becomes the `EmbeddedSidebar` request (one tab-separated
line per row, as `add_row` writes it), the renderer's hit regions become actions (as `hit_button`
and `activate` read them), and the actions become the same page calls (`__ORB_SELECT_MISSION__`,
`__ORB_NATIVE_NAV__`, `__ORB_NATIVE_EXPAND__`).

LeanUI has no HTTP client: orb-locald is reached through the page, which already holds the Tauri
bridge to it (`window.__TAURI__.core.invoke`), and the answers come back as `orbNative` messages.
-/
namespace OrbDesktop.WpeSidebar

open LeanUI

/-- What a row's clicks, inline rename, and context menu need besides its display line. -/
structure RowMeta where
  rid : String
  kind : String
  target : String
  title : String := ""
  project : String := ""
  folder : String := ""
  folders : Array String := #[]
  status : String := ""
  depth : Nat := 0
  expandable : Bool
  deriving Inhabited, Repr

structure Model where
  /-- `EmbeddedSidebar` request body: one line per row (rows, then the footer). -/
  lines : String := ""
  rowMeta : Array RowMeta := #[]
  scope : String := ""
  /-- Roster scroll offset and its limit, in logical px (the renderer reports the limit). -/
  scroll : Nat := 0
  limit : Nat := 0
  /-- Hit regions from the last frame, in logical px relative to the sidebar. -/
  hits : Array (Nat × Rect) := #[]
  /-- True after `applyRows` or a scroll/viewport change until `applyHits` refreshes `hits`. -/
  hitsStale : Bool := false
  /-- The renderer asks for one more frame after this many ms (scrollbar fade). -/
  fadeMs : Nat := 0
  light : Bool := false
  visible : Bool := true
  /-- Multi-selected mission targets (`m:<uuid>`) from Shift-click / Cmd+click / Ctrl+click. -/
  multiSelected : Array String := #[]
  /-- Anchor mission target for Shift-click range selection. -/
  anchorTarget : Option String := none
  /-- Primary selected mission target from the last `applyRows`. -/
  primaryTarget : Option String := none
  /-- Active cut/copy targets (`rid`s for Cut dimming, `"copy:_"` sentinel for Copy) enabling `Paste`. -/
  cutTargets : Array String := #[]
  deriving Inhabited

private def fieldStr (j : Json) (k : String) : String :=
  match j.getObjVal? k with
  | .ok (.str s) => s
  | .ok (.num n) => toString n
  | .ok (.bool b) => if b then "true" else "false"
  | _ => ""

/-- Like `jsc_value_to_int32` in the C bridge: numbers truncate, booleans are 0/1, else 0. -/
private def fieldInt (j : Json) (k : String) : Int :=
  match j.getObjVal? k with
  | .ok (.num n) => n.mantissa / (10 ^ n.exponent : Int)
  | .ok (.bool b) => if b then 1 else 0
  | _ => 0

/-- Tabs and newlines would break the line format (`g_strdelimit` in the C bridge). -/
private def clean (s : String) : String :=
  s.map fun c => if c == '\t' || c == '\n' || c == '\r' then ' ' else c

/-- Appends one row, as `add_row` does: widget id `1000 + index`, badge = child count for missions,
    with `live_child_count` (`live/total`) and `attention` (`•`) encoded for `Chrome.lean`. -/
def addRow (m : Model) (row : Json) : Model :=
  let rid := fieldStr row "row_id"
  if rid.isEmpty then m else
  let kind := fieldStr row "kind"
  let id := 1000 + m.rowMeta.size
  let badge := if kind == "mission" then fieldInt row "child_count" else fieldInt row "badge"
  let liveChildren := fieldInt row "live_child_count"
  let expandable := fieldInt row "expandable" != 0
  let attn := fieldInt row "attention" != 0
  let title := fieldStr row "title"
  let status := fieldStr row "status"
  let target := fieldStr row "target"
  let sel := fieldInt row "selected"
  let rawProj := fieldStr row "project"
  let rawFolder := fieldStr row "folder"
  let project :=
    if !rawProj.isEmpty then rawProj
    else if kind == "project" then
      if target.startsWith "project:" then (target.drop 8).toString
      else if rid.startsWith "proj:" then (rid.drop 5).toString
      else ""
    else if (kind == "folder" && rid.startsWith "folder:") || (kind == "file" && rid.startsWith "pf:") then
      let rest := (if kind == "folder" then rid.drop 7 else rid.drop 3).toString
      match rest.splitOn ":" with | p :: _ => p | [] => ""
    else ""
  let folder :=
    if !rawFolder.isEmpty then rawFolder
    else if kind == "folder" && rid.startsWith "folder:" then
      let rest := (rid.drop 7).toString
      match rest.splitOn ":" with | _ :: fs => String.intercalate ":" fs | _ => ""
    else ""
  let folders : Array String := match row.getObjVal? "folders" with
    | .ok (.arr xs) => xs.filterMap fun x => match x with | .str s => if s.isEmpty then none else some s | _ => none
    | _ => #[]
  let rawSc := clean (fieldStr row "shortcut")
  let scCol :=
    if kind == "mission" then
      if badge > 0 && liveChildren > 0 then s!"{liveChildren}/{badge}"
      else if badge == 0 && expandable then ">"
      else if badge == 0 && attn then "•"
      else ""
    else if !rawSc.isEmpty then rawSc
    else if badge == 0 && attn then "•"
    else ""
  let rawDepth := fieldInt row "depth"
  let depth : Nat := if rawDepth > 0 then rawDepth.toNat else 0
  let line := s!"{id}\t{clean rid}\t{clean kind}\t{clean title}\t{rawDepth}\t" ++
    s!"{clean status}\t{scCol}\t{badge}\t{sel}\t" ++
    s!"{fieldInt row "expanded"}\t{clean (fieldStr row "color")}\n"
  let prim := if kind == "mission" && sel != 0 && !target.isEmpty then some target else m.primaryTarget
  { m with lines := m.lines ++ line, primaryTarget := prim,
           rowMeta := m.rowMeta.push { rid, kind, target, title, project, folder, folders, status, depth, expandable } }

/-- Applies a `native_chrome_get_rows` result (`{rows, footer, scope, revision}`). A new scope
    resets the scroll, as `orb_leanui_rows` does. -/
def applyRows (m : Model) (res : Json) : Model := Id.run do
  let scope := fieldStr res "scope"
  let mut out := { m with lines := "", rowMeta := #[], primaryTarget := none, hitsStale := true }
  if scope != m.scope then
    out := { out with scope, scroll := 0, multiSelected := #[], anchorTarget := none, cutTargets := #[] }
  if let .ok (.arr rows) := res.getObjVal? "rows" then
    for r in rows do out := addRow out r
  if let .ok footer@(.obj _) := res.getObjVal? "footer" then out := addRow out footer
  if !out.multiSelected.isEmpty then
    let valid := out.rowMeta.filter (fun r => r.kind == "mission" && !r.target.isEmpty) |>.map (·.target)
    out := { out with multiSelected := out.multiSelected.filter (valid.contains ·) }
  return out

/-- Whether row `rm` should render dimmed as part of an active Cut operation. -/
def isRowCut (m : Model) (rm : RowMeta) : Bool :=
  !m.cutTargets.isEmpty && (
    m.cutTargets.contains rm.rid ||
    (!rm.target.isEmpty && m.cutTargets.contains rm.target) ||
    (!rm.project.isEmpty && !rm.folder.isEmpty && m.cutTargets.any fun ct =>
      let pfx := s!"folder:{rm.project}:"
      ct.startsWith pfx &&
        let cf := (ct.drop pfx.length).toString
        !cf.isEmpty && (rm.folder == cf || rm.folder.startsWith (cf ++ "/"))))

/-- Optimistically update a row's title in `m.rowMeta` and `m.lines` on inline rename commit. -/
def applyOptimisticRename (m : Model) (rowIdx : Nat) (newTitle : String) : Model := Id.run do
  let some rm := m.rowMeta[rowIdx]? | return m
  let cleaned := clean newTitle
  let nextMeta := m.rowMeta.set! rowIdx { rm with title := newTitle }
  let rawLines := m.lines.splitOn "\n"
  let mut out := ""
  for i in [:nextMeta.size] do
    if let some ln := rawLines[i]? then
      if i == rowIdx then
        let cols := ln.splitOn "\t"
        if cols.length >= 11 then
          out := out ++ String.intercalate "\t" (cols.set 3 cleaned) ++ "\n"
        else
          out := out ++ ln ++ "\n"
      else
        out := out ++ ln ++ "\n"
  return { m with lines := out, rowMeta := nextMeta }

/-- Optimistically move single-row selection to `target` immediately on native click so the
    sidebar highlight updates on frame 0 without waiting on a WebView + `orb-locald` round-trip. -/
def applyOptimisticSelect (m : Model) (target : String) : Model := Id.run do
  if target.isEmpty then return m
  let rawLines := m.lines.splitOn "\n"
  let mut out := ""
  for i in [:m.rowMeta.size] do
    if let some ln := rawLines[i]? then
      if let some rm := m.rowMeta[i]? then
        let cols := ln.splitOn "\t"
        if cols.length >= 11 then
          let wantSel := if rm.kind == "mission" && rm.target == target then "1" else "0"
          out := out ++ String.intercalate "\t" (cols.set 8 wantSel) ++ "\n"
        else
          out := out ++ ln ++ "\n"
  return { m with lines := out, primaryTarget := some target, multiSelected := #[], anchorTarget := some target }

/-- Overlay `multiSelected` and `cutTargets` onto `m.lines` so `EmbeddedSidebar` highlights
    multi-selected missions and dims cut rows without mutating canonical `m.lines`. -/
private def linesWithState (m : Model) : String := Id.run do
  if m.multiSelected.isEmpty && m.cutTargets.isEmpty then return m.lines
  let rawLines := m.lines.splitOn "\n"
  let mut out := ""
  for i in [:m.rowMeta.size] do
    if let some ln := rawLines[i]? then
      if let some rm := m.rowMeta[i]? then
        let sel := rm.kind == "mission" && m.multiSelected.contains rm.target
        let cut := isRowCut m rm
        if sel || cut then
          let cols := ln.splitOn "\t"
          if cols.length >= 11 then
            let cols := if sel then cols.set 8 "1" else cols
            let st0 := cols[5]?.getD ""
            let cols := if cut then cols.set 5 (if st0.isEmpty then "cut" else st0 ++ ":cut") else cols
            out := out ++ String.intercalate "\t" cols ++ "\n"
          else
            out := out ++ ln ++ "\n"
        else
          out := out ++ ln ++ "\n"
  return out

/-- Handle Shift-click (range) and Cmd/Ctrl-click (toggle) multi-select on mission rows.
    Returns `(updatedModel, handled)` where `handled = true` suppresses normal single-row navigation. -/
def handleModifiedClick (m : Model) (hitId : Nat) (mods : UInt32) : Model × Bool := Id.run do
  let isShift := (mods &&& 1) != 0
  let isToggle := (mods &&& 2) != 0 || (mods &&& 8) != 0
  if hitId < 1000 || hitId >= 4000000 then
    if !isShift && !isToggle && !m.multiSelected.isEmpty then
      return ({ m with multiSelected := #[] }, false)
    return (m, false)
  let rowIdx := hitId - 1000
  let some row := m.rowMeta[rowIdx]? | return (m, false)
  if row.kind != "mission" || row.target.isEmpty then
    if !isShift && !isToggle && !m.multiSelected.isEmpty then
      return ({ m with multiSelected := #[] }, false)
    return (m, false)
  if isShift then
    let anchor? := m.anchorTarget.orElse (fun _ => m.primaryTarget)
    let anchorIdx :=
      match anchor? with
      | some atgt => (m.rowMeta.findIdx? (fun r => r.kind == "mission" && r.target == atgt)).getD rowIdx
      | none => rowIdx
    let lo := min anchorIdx rowIdx
    let hi := max anchorIdx rowIdx
    let mut range : Array String := if isToggle then m.multiSelected else #[]
    for i in [lo : hi + 1] do
      if let some r := m.rowMeta[i]? then
        if r.kind == "mission" && !r.target.isEmpty && !range.contains r.target then
          range := range.push r.target
    return ({ m with multiSelected := range, anchorTarget := anchor?.orElse (fun _ => some row.target) }, true)
  if isToggle then
    let base :=
      if m.multiSelected.isEmpty then
        match m.primaryTarget with
        | some pt => if pt.isEmpty then #[] else #[pt]
        | none => #[]
      else m.multiSelected
    let next :=
      if base.contains row.target then base.filter (· != row.target)
      else base.push row.target
    return ({ m with multiSelected := next, anchorTarget := some row.target }, true)
  return ({ m with multiSelected := #[], anchorTarget := some row.target }, false)

/-- The renderer request: `width height scale120 light scroll phase`, then the rows. The spinner
    phase advances every 83 ms, as in `gtk_leanui.c`. -/
def request (m : Model) (logicalW logicalH scale120 nowMs : Nat) : String :=
  let phase := (nowMs / 83 % 12) * 5
  s!"{logicalW}\t{logicalH}\t{scale120}\t{if m.light then 1 else 0}\t{m.scroll}\t{phase}\n{linesWithState m}"

/-- Reads the renderer's hit payload: `"<limit> <fadeMs>"`, then `"id x y w h"` per region. -/
def applyHits (m : Model) (payload : String) : Model := Id.run do
  let lines := payload.splitOn "\n"
  let head := (lines.head?.getD "").splitOn " "
  let limit := (head.head?.getD "").toNat?.getD m.limit
  let fade := (head[1]?.getD "").toNat?.getD 0
  let mut hits : Array (Nat × Rect) := #[]
  for ln in lines.drop 1 do
    match (ln.splitOn " ").filterMap String.toInt? with
    | [id, x, y, w, h] => hits := hits.push (id.toNat, ⟨x, y, w, h⟩)
    | _ => pure ()
  return { m with limit, fadeMs := fade, hits, hitsStale := false, scroll := min m.scroll limit }

/-- Whether a mission status string renders a live animated spinner (`liveBadgeKind == "loader"`). -/
def isLoaderStatus (status : String) : Bool :=
  match status with
  | "active" | "running" | "starting" | "resuming" | "working"
  | "in_progress" | "processing" | "streaming" => true
  | "" | "pending" | "queued" | "awaiting_wakeup" | "waiting_background"
  | "paused" | "interrupted" | "cancelled" | "canceled"
  | "completed" | "succeeded" | "blocked" | "failed" | "error" | "errored"
  | "not_feasible" | "timed_out" | "waiting_for_approval" | "archived" | "acknowledged" | "cut" => false
  | _ =>
    let cleanStatus :=
      if status.endsWith ":cut" then String.ofList (status.toList.take (status.length - 4))
      else status
    match cleanStatus.toLower with
    | "active" | "running" | "starting" | "resuming" | "working"
    | "in_progress" | "processing" | "streaming" => true
    | _ => false

/-- Whether `row` is a mission row that displays a live animated spinner. -/
def isRunningRow (row : RowMeta) : Bool :=
  row.kind == "mission" && isLoaderStatus row.status

/-- Whether a viewport-relative logical hit rect `r` intersects `[0, viewportH)`.
    In content coordinates this is equivalent to intersecting `[scrollY, scrollY + viewportH)`. -/
def rectIntersectsViewport (r : Rect) (viewportH : Int) : Bool :=
  viewportH > 0 && r.w > 0 && r.h > 0 && r.y < viewportH && r.y + r.h > 0

/-- True iff the sidebar is visible, `viewportH > 0`, and at least one live/running mission row in
    `m` intersects the visible sidebar scroll band `[0, viewportH)` (`[scrollY, scrollY + viewportH)`
    in content coordinates). While `m.hitsStale` is true (between `applyRows` / scroll and the next
    frame's `applyHits`), falls back to checking `m.rowMeta.any isRunningRow` so newly revealed rows
    start animating immediately; the very next rendered frame clears `hitsStale` and gates strictly
    on viewport intersection. -/
def hasVisibleRunningRow (m : Model) (viewportH : Int) : Bool :=
  if !m.visible || viewportH ≤ 0 then false
  else if m.hitsStale then
    m.rowMeta.any isRunningRow
  else
    m.hits.any fun (id, r) =>
      if id ≥ 1000 && id < 4000000 then
        match m.rowMeta[id - 1000]? with
        | some row => isRunningRow row && rectIntersectsViewport r viewportH
        | none => false
      else false

/-- Pure 3-flag spinner timer gate shared by `spinnerTimerActive` and `WpeShell`'s pure
    `runWindow` callbacks (which cache `runningVisible := hasVisibleRunningRow sbNow logicalH`
    each `pollFrame` because `App.sidebar` lives in an `IO.Ref`). -/
def spinnerAnimationActive (windowFocused runningVisible sidebarVisible : Bool) : Bool :=
  windowFocused && sidebarVisible && runningVisible

/-- Production spinner timer gate: arms the 12 Hz sidebar spinner animation only when the window
    is focused, the sidebar is visible, and a running mission row intersects `[0, viewportH)`.
    Independent timer owners (`sbCoasting`, `pendingSelect`, `PageWatchdog`) are managed separately
    by `WpeShell`. -/
def spinnerTimerActive (windowFocused sidebarVisible : Bool) (m : Model) (viewportH : Int) : Bool :=
  spinnerAnimationActive windowFocused (hasVisibleRunningRow m viewportH) sidebarVisible

/-- Clipped device-pixel bounding box `(lx0, ly0, lx1, ly1)` of a mission row's `18×18`
    live loader icon (`leadX = r.x + 10 + depth * 16` in `Chrome.lean`, clipped only by the
    sidebar roster width `sbDevW` and viewport height `devH`). -/
def clippedLoaderBox (r : Rect) (depth : Nat) (viewportH : Int) (scale120 : Nat)
    (sbDevW devH : Int) : Int × Int × Int × Int :=
  let sc : Int := max 1 scale120
  let leadX := r.x + 10 + (depth : Int) * 16
  let y0 := max 0 r.y
  let y1 := min viewportH (r.y + r.h)
  ( max 0 (leadX * sc / 120)
  , max 0 (y0 * sc / 120)
  , min sbDevW (((leadX + 18) * sc + 119) / 120)
  , min devH ((y1 * sc + 119) / 120) )

/-- Accumulate one hit entry `(id, r)` into the logical spinner-column bounding box.
    `Chrome.lean` mission rows do not clip their `18×18` lead container to `r.x + r.w`;
    only the sidebar roster clips to `sbDevW`, so `x1 := leadX + 22` relies on device-space
    clipping to `sbDevW` and skips a row only when its scaled `rowDx0 ≥ sbDevW`. -/
def visibleSpinnerBoundsStep (m : Model) (viewportH sc sbDevW : Int)
    (acc : Option (Int × Int × Int × Int)) (entry : Nat × Rect) : Option (Int × Int × Int × Int) :=
  let (id, r) := entry
  if id ≥ 1000 && id < 4000000 then
    match m.rowMeta[id - 1000]? with
    | some row =>
      if isRunningRow row && rectIntersectsViewport r viewportH then
        let leadX := r.x + 10 + (row.depth : Int) * 16
        let x0 := max 0 (leadX - 4)
        let x1 := leadX + 22
        let rowDx0 := max 0 (x0 * sc / 120 - 1)
        if rowDx0 < sbDevW then
          let y0 := max 0 r.y
          let y1 := min viewportH (r.y + r.h)
          match acc with
          | none => some (x0, y0, x1, y1)
          | some (ax0, ay0, ax1, ay1) => some (min ax0 x0, min ay0 y0, max ax1 x1, max ay1 y1)
        else acc
      else acc
    | none => acc
  else acc

/-- Tight device-pixel `Damage` rect covering only the visible spinner icon column(s) of running
    mission rows intersecting `[0, viewportH)`. Returns `none` when no running row is visible. -/
def visibleSpinnerDamage (m : Model) (viewportH : Int) (scale120 : Nat) (sbDevW devH : Int) : Option Rect :=
  if !hasVisibleRunningRow m viewportH || sbDevW ≤ 0 || devH ≤ 0 then none
  else if m.hitsStale then
    some ⟨0, 0, sbDevW, devH⟩
  else
    let sc : Int := max 1 scale120
    let bounds := m.hits.foldl (visibleSpinnerBoundsStep m viewportH sc sbDevW) none
    match bounds with
    | none => none
    | some (minX, minY, maxX, maxY) =>
      let dx0 := max 0 (minX * sc / 120 - 1)
      let dy0 := max 0 (minY * sc / 120 - 1)
      let dx1 := min sbDevW ((maxX * sc + 119) / 120 + 1)
      let dy1 := min devH ((maxY * sc + 119) / 120 + 1)
      if dx1 > dx0 && dy1 > dy0 then some ⟨dx0, dy0, dx1 - dx0, dy1 - dy0⟩ else none

def hitAt (m : Model) (x y : Int) : Option Nat :=
  (m.hits.findRev? fun (_, r) => r.contains x y).map Prod.fst

inductive Action where
  | nav (target : String)
  | select (kind target : String)
  | expand (rid : String)
  | hideSidebar
  deriving Repr, BEq

/-- `hit_button` + `activate` of the C bridge: tools 117-120, rows `1000 + i`, and a row's
    expander and "+" button `4000000` and `5000000` plus that row's id. -/
def actionFor (m : Model) (id : Nat) (canBack canForward : Bool := true) : Option Action :=
  if id ≥ 117 && id ≤ 120 then
    match id with
    | 117 => some .hideSidebar
    | 118 => some (.nav "search")
    | 119 => if canBack then some (.nav "history-back") else none
    | _ => if canForward then some (.nav "history-forward") else none
  else
    let (kind, idx) :=
      if id ≥ 5000000 then ("add", id - 5000000) else if id ≥ 4000000 then ("expand", id - 4000000) else ("row", id)
    if idx < 1000 then none else
    match m.rowMeta[idx - 1000]? with
    | none => none
    | some row =>
      if kind == "add" then
        let slug := if row.rid.startsWith "proj:" then row.rid.drop 5 else row.rid.drop 7
        some (.nav s!"new-agent:{slug}")
      else if kind == "expand" then some (.expand row.rid)
      else if row.rid == "section:projects" then some (.nav "new-project")
      else if row.kind == "project" || row.kind == "folder" || (row.target.isEmpty && row.expandable) then
        some (.expand row.rid)
      else if row.target.isEmpty then none
      else some (.select row.kind row.target)

/-- A JS string literal. -/
def lit (s : String) : String := (Json.str s).compress

/-- Page expression answering with the rows as an `orbNative` message `{command: "__leanui_rows"}`. -/
def fetchRowsExpr : String :=
  "window.__TAURI__.core.invoke('native_chrome_get_rows',{})" ++
  ".then(r=>window.webkit.messageHandlers.orbNative.postMessage({command:'__leanui_rows',result:r}))" ++
  ".catch(()=>{})"

def jsFetchRows : String := "window.__TAURI__&&" ++ fetchRowsExpr ++ ";'ok'"

/-- Forwards the page's `native_chrome_sync_state` body (`{command, args}` as JSON text) to
    orb-locald, then refreshes the rows, as `rpc_call_async(..., kind 1)` does. -/
def jsSync (body : String) : String :=
  s!"(()=>\{const b=JSON.parse({lit body});return window.__TAURI__.core.invoke(b.command,b.args)})()" ++
  s!".then(()=>{fetchRowsExpr}).catch(()=>\{});'ok'"

/-- Re-fetches the rows whenever orb-locald announces `native_chrome_rows_changed`. -/
def jsListen : String :=
  "window.__TAURI__&&window.__TAURI__.event.listen('native_chrome_rows_changed'," ++
  "()=>window.webkit.messageHandlers.orbNative.postMessage({command:'__leanui_rows_changed'}));'ok'"

/-- Tells the shell, at most once per frame, that the page scrolled (any scroller: wheel, momentum,
    keys, script), resized, or changed layout (elements added or removed, a click), so it replays
    the pointer and `:hover` follows the content. -/
def jsHoverReplay : String :=
  "(()=>{if(window.__orbHoverReplay)return;window.__orbHoverReplay=1;" ++
  "const sb=Element.prototype.scrollBy;if(sb&&!sb.__orbZoomSafe){" ++
  "const p=function(a,b){if(typeof a==='number'){if(a)this.scrollLeft+=a;if(b)this.scrollTop+=b;return}" ++
  "if(a&&typeof a==='object'&&a.behavior!=='smooth'){if(a.left)this.scrollLeft+=a.left;if(a.top)this.scrollTop+=a.top;return}" ++
  "if(a!==undefined)sb.call(this,a)};p.__orbZoomSafe=true;Element.prototype.scrollBy=p}" ++
  "let q=0;const f=()=>{if(q)return;q=1;requestAnimationFrame(()=>{q=0;" ++
  "window.webkit.messageHandlers.orbNative.postMessage({command:'__leanui_scrolled'})})};" ++
  "addEventListener('scroll',f,{capture:true,passive:true});addEventListener('resize',f,{passive:true});" ++
  -- Content that moves without a scroll: rows expanding, diagram images finishing decode, or a click.
  "let t=0;const g=()=>{if(t)return;t=setTimeout(()=>{t=0;f()},100)};" ++
  "addEventListener('load',g,true);" ++
  "new MutationObserver(g).observe(document.documentElement,{childList:true,subtree:true});" ++
  "addEventListener('pointerup',()=>{g();setTimeout(f,350)},{capture:true,passive:true})})();'ok'"

/-- The page call for an action (`eval_wv_target` / `toggle_row_expand` of `gtk_chrome.c`). -/
def jsAction : Action → String
  | .select kind target =>
    let fn := if kind == "mission" then "__ORB_SELECT_MISSION__" else "__ORB_NATIVE_NAV__"
    s!"window.{fn}&&window.{fn}({lit target});'ok'"
  | .nav target => s!"window.__ORB_NATIVE_NAV__&&window.__ORB_NATIVE_NAV__({lit target});'ok'"
  | .expand rid =>
    let page := if rid.startsWith "proj:" || rid.startsWith "folder:" then
        s!"window.__ORB_NATIVE_EXPAND__&&window.__ORB_NATIVE_EXPAND__({lit rid});" else ""
    page ++ s!"window.__TAURI__.core.invoke('native_chrome_toggle_expand',\{row_id:{lit rid}})" ++
      s!".then(()=>{fetchRowsExpr}).catch(()=>\{});'ok'"
  -- As the GTK shell's button: the page's own sidebar state follows (its toolbar's toggle returns).
  | .hideSidebar => "window.__ORB_TOGGLE_NATIVE_SIDEBAR__&&window.__ORB_TOGGLE_NATIVE_SIDEBAR__(false);'ok'"

/-- Inline rename target descriptor for a sidebar row (`Rename` menu item or `F2`). -/
structure InlineRenameTarget where
  rowIdx : Nat
  mode : String    -- "mission" | "rename" | "rename-file"
  id : String      -- mission target ("m:...") or project slug / "slug:folder" / "slug:file"
  title : String
  deriving Repr, BEq, Inhabited

/-- Side-effect on `Model.cutTargets` when a context-menu item is activated. -/
inductive CutEffect where
  | none
  | set (targets : Array String)
  | clear
  deriving Repr, BEq, Inhabited

/-- One right-click context menu entry for a sidebar row or web pane. -/
structure ContextMenuItem where
  label : String
  js : String := ""
  danger : Bool := false
  isSeparator : Bool := false
  webKey : Option UInt32 := none
  inlineRename : Option InlineRenameTarget := none
  cutEffect : CutEffect := .none
  clearMultiSelect : Bool := false
  submenu : Array ContextMenuItem := #[]
  deriving Inhabited

/-- Resolve a sidebar hit `id` to its `rowMeta` index (`0`-based), if any. -/
def rowIndexOfHit? (m : Model) (id : Nat) : Option Nat :=
  let idx := if id ≥ 5000000 then id - 5000000 else if id ≥ 4000000 then id - 4000000 else id
  if idx < 1000 then none else
  let ri := idx - 1000
  if ri < m.rowMeta.size then some ri else none

/-- Inline rename descriptor for a sidebar hit `id` (used by `Rename` and `F2`). -/
def inlineRenameFor (m : Model) (id : Nat) : Option InlineRenameTarget := do
  let rowIdx ← rowIndexOfHit? m id
  let row ← m.rowMeta[rowIdx]?
  if row.kind == "mission" && !row.target.isEmpty then
    some { rowIdx, mode := "mission", id := row.target, title := row.title }
  else if row.kind == "project" then
    let slug :=
      if row.target.startsWith "project:" then (row.target.drop 8).toString
      else if row.rid.startsWith "proj:" then (row.rid.drop 5).toString
      else row.rid
    if slug.isEmpty then none else some { rowIdx, mode := "rename", id := slug, title := row.title }
  else if row.kind == "folder" && row.rid.startsWith "folder:" then
    let rest := (row.rid.drop 7).toString
    if rest.isEmpty then none else some { rowIdx, mode := "rename", id := rest, title := row.title }
  else if row.kind == "file" && row.rid.startsWith "pf:" then
    let rest := (row.rid.drop 3).toString
    if rest.isEmpty then none else some { rowIdx, mode := "rename-file", id := rest, title := row.title }
  else none

/-- Whether row index `ri` in `m.rowMeta` is an archived mission. -/
def isMissionRowArchived (m : Model) (ri : Nat) : Bool :=
  match m.rowMeta[ri]? with
  | none => false
  | some row =>
    let inArchive := (m.rowMeta.extract 0 ri).any (·.kind == "archive")
    let stLower := row.status.toLower
    inArchive || stLower == "archived" || stLower == "acknowledged"

/-- Build the cascading `Move to ▸` submenu for a single mission or multi-selected missions:
    projects with folders cascade into a per-project submenu (`<Project> (root)` + folders),
    while folderless projects move directly to the project root. -/
def buildMoveSubmenu (m : Model) (targetOrJoined : String) (curLoc : Option (String × String) := none) :
    Array ContextMenuItem := Id.run do
  let moveJs (dst : String) : String :=
    s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"move\",{lit targetOrJoined},{lit dst});'ok'"
  let pickerJs : String :=
    s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"move-picker\",{lit targetOrJoined},\"\");'ok'"
  let (curProj, curFolder) := curLoc.getD ("", "")
  let mut sub : Array ContextMenuItem := #[]
  let mut count : Nat := 0
  if !curProj.isEmpty && !curFolder.isEmpty then
    sub := sub.push { label := "Move to project root", js := moveJs curProj }
    sub := sub.push { label := "", isSeparator := true }
    count := count + 1
  for r in m.rowMeta do
    if r.kind == "project" then
      let slug :=
        if r.target.startsWith "project:" then (r.target.drop 8).toString
        else if r.rid.startsWith "proj:" then (r.rid.drop 5).toString
        else r.rid
      if !slug.isEmpty then
        let label := if r.title.isEmpty then slug else r.title
        let mut folders := r.folders
        let pfx := s!"folder:{slug}:"
        for fr in m.rowMeta do
          if fr.kind == "folder" && fr.rid.startsWith pfx then
            let fp := (fr.rid.drop pfx.length).toString
            if !fp.isEmpty && !folders.contains fp then folders := folders.push fp
        if !folders.isEmpty then
          let mut psub : Array ContextMenuItem := #[]
          let canMoveRoot := slug != curProj || !curFolder.isEmpty
          if canMoveRoot then
            psub := psub.push { label := s!"{label} (root)", js := moveJs slug }
          let movableFolders := folders.filter (fun fp => !fp.isEmpty && !(slug == curProj && fp == curFolder))
          if canMoveRoot && !movableFolders.isEmpty then
            psub := psub.push { label := "", isSeparator := true }
          for fp in movableFolders do
            psub := psub.push { label := fp, js := moveJs s!"{slug}:{fp}" }
          if !psub.isEmpty then
            sub := sub.push { label := label, submenu := psub }
            count := count + 1
        else if slug != curProj || !curFolder.isEmpty then
          sub := sub.push { label := label, js := moveJs slug }
          count := count + 1
  if count > 0 then
    sub := sub.push { label := "", isSeparator := true }
  sub := sub.push { label := "Move to folder…", js := pickerJs }
  return sub

/-- Context menu items for a sidebar hit id (right-click on mission, project, folder, or file rows). -/
def contextMenuFor (m : Model) (id : Nat) : List ContextMenuItem :=
  match rowIndexOfHit? m id with
  | none => []
  | some rowIdx =>
  match m.rowMeta[rowIdx]? with
  | none => []
  | some row =>
    let hasPaste := !m.cutTargets.isEmpty
    let missionJs (act arg : String) : String :=
      s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__({lit act},{lit row.target},{lit arg});'ok'"
    let projectJs (act slug : String) : String :=
      s!"window.__ORB_NATIVE_PROJECT_ACTION__&&window.__ORB_NATIVE_PROJECT_ACTION__({lit act},{lit slug});'ok'"
    let navJs (target : String) : String :=
      s!"window.__ORB_NATIVE_NAV__&&window.__ORB_NATIVE_NAV__({lit target});'ok'"
    if row.kind == "mission" && !row.target.isEmpty then
      let isArch := isMissionRowArchived m rowIdx
      if m.multiSelected.size > 1 && m.multiSelected.contains row.target then
        let n := m.multiSelected.size
        let joined := String.intercalate " " m.multiSelected.toList
        let firstId := m.multiSelected[0]?.getD row.target
        let bulkActOn (ids : Array String) (act : String) : String :=
          let calls := ids.toList.map fun tid =>
            s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__({lit act},{lit tid},\"\");"
          String.intercalate "" calls ++ "'ok'"
        let (archIds, activeIds) := m.multiSelected.partition fun tid =>
          match m.rowMeta.findIdx? (fun r => r.kind == "mission" && r.target == tid) with
          | some ri => isMissionRowArchived m ri
          | none => false
        let archItems : List ContextMenuItem :=
          (if activeIds.isEmpty then [] else [{ label := s!"Archive {activeIds.size}", js := bulkActOn activeIds "archive" }]) ++
          (if archIds.isEmpty then [] else [{ label := s!"Restore {archIds.size}", js := bulkActOn archIds "restore" }])
        [ { label := "Move to", submenu := buildMoveSubmenu m joined none }
        , { label := s!"Cut {n}", js := s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"cut\",{lit joined},\"\");'ok'",
            cutEffect := .set m.multiSelected } ]
        ++ archItems ++
        [ { label := "Clear selection", clearMultiSelect := true }
        , { label := "", isSeparator := true }
        , { label := s!"Delete {n}", js := s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"delete\",{lit firstId},{lit joined});'ok'", danger := true } ]
      else
      let pasteHead : List ContextMenuItem :=
        if hasPaste && !row.project.isEmpty && !isArch then
          let ptgt := if row.folder.isEmpty then row.project else s!"{row.project}:{row.folder}"
          [{ label := "Paste", js := projectJs "paste" ptgt, cutEffect := .clear }, { label := "", isSeparator := true }]
        else []
      let archItem : ContextMenuItem :=
        if isArch then { label := "Restore", js := missionJs "restore" "" }
        else { label := "Archive", js := missionJs "archive" "" }
      let curLoc := if row.project.isEmpty then none else some (row.project, row.folder)
      pasteHead ++
      [ { label := "Rename", inlineRename := inlineRenameFor m id, js := missionJs "rename" "" }
      , { label := "Move to", submenu := buildMoveSubmenu m row.target curLoc }
      , { label := "Cut", js := missionJs "cut" "", cutEffect := .set #[row.rid] }
      , { label := "Copy ID", js := missionJs "copy-id" "" }
      , { label := "Settings", js := missionJs "settings" "" }
      , { label := "", isSeparator := true }
      , archItem
      , { label := "Delete", js := missionJs "delete" row.target, danger := true } ]
    else if row.kind == "project" then
      let slug :=
        if row.target.startsWith "project:" then (row.target.drop 8).toString
        else if row.rid.startsWith "proj:" then (row.rid.drop 5).toString
        else row.rid
      if slug.isEmpty then [] else
      [ { label := "New agent", js := navJs s!"new-agent:{slug}" }
      , { label := "New cloud agent", js := projectJs "new-cloud-agent" slug }
      , { label := "New folder", js := projectJs "new-folder" slug } ] ++
      (if hasPaste then [{ label := "Paste", js := projectJs "paste" slug, cutEffect := .clear }] else []) ++
      [ { label := "", isSeparator := true }
      , { label := "Rename", inlineRename := inlineRenameFor m id, js := projectJs "rename" slug }
      , { label := "Settings", js := projectJs "settings" slug }
      , { label := "Archive", js := projectJs "archive" slug }
      , { label := "Delete", js := projectJs "delete" slug, danger := true } ]
    else if row.kind == "folder" && row.rid.startsWith "folder:" then
      let rest := (row.rid.drop 7).toString
      if rest.isEmpty then [] else
      [ { label := "New agent", js := navJs s!"new-agent:{rest}" }
      , { label := "New cloud agent", js := projectJs "new-cloud-agent" rest }
      , { label := "New folder", js := projectJs "new-folder" rest }
      , { label := "New file", js := projectJs "new-file" rest } ] ++
      (if hasPaste then [{ label := "Paste", js := projectJs "paste" rest, cutEffect := .clear }] else []) ++
      [ { label := "", isSeparator := true }
      , { label := "Rename", inlineRename := inlineRenameFor m id, js := projectJs "rename" rest }
      , { label := "Move to folder…", js := projectJs "move-picker" rest }
      , { label := "Cut", js := projectJs "cut" rest, cutEffect := .set #[row.rid] }
      , { label := "Copy", js := projectJs "copy" rest, cutEffect := .set #["copy:_"] }
      , { label := "", isSeparator := true }
      , { label := "Delete", js := projectJs "delete" rest, danger := true } ]
    else if row.kind == "file" && row.rid.startsWith "pf:" then
      let rest := (row.rid.drop 3).toString
      if rest.isEmpty then [] else
      let pasteHead : List ContextMenuItem :=
        if hasPaste && !row.project.isEmpty then
          let ptgt := if row.folder.isEmpty then row.project else s!"{row.project}:{row.folder}"
          [{ label := "Paste", js := projectJs "paste" ptgt, cutEffect := .clear }, { label := "", isSeparator := true }]
        else []
      pasteHead ++
      [ { label := "Rename", inlineRename := inlineRenameFor m id, js := projectJs "rename-file" rest }
      , { label := "Move to folder…", js := projectJs "move-file" rest }
      , { label := "Cut", js := projectJs "cut-file" rest, cutEffect := .set #[row.rid] }
      , { label := "Copy", js := projectJs "copy-file" rest, cutEffect := .set #["copy:_"] }
      , { label := "", isSeparator := true }
      , { label := "Delete", js := projectJs "delete-file" rest, danger := true } ]
    else []

/-- Parses an `orbNative` message (JSON object text); `none` for anything else. -/
def parseMessage (msg : String) : Option (String × Json) := do
  let j ← (Json.parse msg).toOption
  let cmd ← (j.getObjValAs? String "command").toOption
  return (cmd, (j.getObjVal? "args").toOption.getD ((j.getObjVal? "result").toOption.getD .null))

/-- Row lines, hit regions, actions and page scripts match the GTK bridge's behaviour. -/
def selfTest : IO Unit := do
  let check (c : Bool) (msg : String) : IO Unit := unless c do throw (IO.userError s!"wpe sidebar: {msg}")
  let json := "{\"rows\":[" ++
    "{\"row_id\":\"nav:inbox\",\"kind\":\"nav\",\"title\":\"In\\tbox\",\"badge\":3,\"target\":\"inbox\"}," ++
    "{\"row_id\":\"section:projects\",\"kind\":\"section\",\"title\":\"Projects\"}," ++
    "{\"row_id\":\"proj:orb\",\"kind\":\"project\",\"title\":\"Orb\",\"expanded\":true,\"expandable\":1,\"color\":\"blue\"}," ++
    "{\"row_id\":\"m:1\",\"kind\":\"mission\",\"title\":\"Fix\",\"depth\":1,\"status\":\"running\",\"child_count\":2,\"selected\":true,\"target\":\"m:1\"}," ++
    "{\"kind\":\"nav\",\"title\":\"no id\"}]," ++
    "\"footer\":{\"row_id\":\"nav:settings\",\"kind\":\"footer\",\"title\":\"Settings\",\"target\":\"settings\"},\"scope\":\"all\"}"
  let .ok res := Json.parse json | throw (IO.userError "wpe sidebar: fixture JSON")
  let m := applyRows { scroll := 40, scope := "old" } res
  let lines := m.lines.splitOn "\n"
  check (lines[0]? == some "1000\tnav:inbox\tnav\tIn box\t0\t\t\t3\t0\t0\t") "nav row line (tab in title cleaned)"
  check (lines[3]? == some "1003\tm:1\tmission\tFix\t1\trunning\t\t2\t1\t0\t") "mission line: child count badge, selected"
  check (lines[4]? == some "1004\tnav:settings\tfooter\tSettings\t0\t\t\t0\t0\t0\t") "footer last; rows without id skipped"
  check (m.scroll == 0 && m.scope == "all") "a new scope resets the scroll"
  let m := applyHits { m with scroll := 900 } "120 600\n1002 10 60 200 30\n1003 10 100 200 30\n4001002 180 60 20 20\n5001002 195 60 15 20\n117 0 0 30 30"
  check (m.limit == 120 && m.fadeMs == 600 && m.scroll == 120) "hit header, scroll clamped to the limit"
  check (hitAt m 50 110 == some 1003 && hitAt m 50 200 == none) "hit test"
  check (hitAt m 200 70 == some 5001002 && hitAt m 185 70 == some 4001002) "child + and expander win over parent row"
  check (actionFor m 1003 == some (.select "mission" "m:1")) "mission row selects"
  check (actionFor m 1002 == some (.expand "proj:orb")) "project row expands"
  check (actionFor m 1001 == some (.nav "new-project")) "Projects section opens New project"
  check (actionFor m 4001002 == some (.expand "proj:orb")) "expander (4000000 + row widget id)"
  check (actionFor m 5001002 == some (.nav "new-agent:orb")) "row + opens New agent in the project"
  check (actionFor m 117 == some .hideSidebar && actionFor m 119 false == none) "tools; back disabled"
  check (((jsAction .hideSidebar).splitOn "__ORB_TOGGLE_NATIVE_SIDEBAR__(false)").length == 2) "hiding tells the page"
  check (jsAction (.select "mission" "m:\"1") == "window.__ORB_SELECT_MISSION__&&window.__ORB_SELECT_MISSION__(\"m:\\\"1\");'ok'")
    "select script with an escaped id"
  check ((jsAction (.expand "proj:orb")).startsWith "window.__ORB_NATIVE_EXPAND__&&") "project expand calls the page"
  check (((parseMessage "{\"command\":\"set_native_sidebar\",\"args\":{\"open\":false}}").map (·.1)) == some "set_native_sidebar")
    "orbNative message"
  let mMenu := contextMenuFor m 1003
  check (mMenu.any (fun it => it.label == "Rename" && it.inlineRename.isSome) &&
         mMenu.any (fun it => it.label == "Move to" && !it.submenu.isEmpty &&
           it.submenu.any (·.label == "Orb") && it.submenu.any (·.label == "Move to folder…")) &&
         mMenu.any (·.label == "Delete") && mMenu.any (·.label == "Archive") && !mMenu.any (·.label == "Paste"))
    "mission right-click context menu with inline Rename and Move to submenu"
  let cascadeJson := "{\"rows\":[" ++
    "{\"row_id\":\"proj:refinery\",\"kind\":\"project\",\"title\":\"Refinery\",\"target\":\"project:refinery\",\"folders\":[\"lean-stack\",\"orb\"]}," ++
    "{\"row_id\":\"proj:tests\",\"kind\":\"project\",\"title\":\"Tests\",\"target\":\"project:tests\"}]," ++
    "\"scope\":\"s-cascade\"}"
  let .ok cascadeRes := Json.parse cascadeJson | throw (IO.userError "wpe sidebar: cascade JSON")
  let mc := applyRows {} cascadeRes
  let subAtRoot := buildMoveSubmenu mc "m:1" (some ("refinery", ""))
  check (subAtRoot.any (fun it => it.label == "Refinery" &&
           it.submenu.map (·.label) == #["lean-stack", "orb"]) &&
         subAtRoot.any (fun it => it.label == "Tests" && it.submenu.isEmpty))
    "cascading Move to menu keeps Refinery submenu even when mission is at Refinery root"
  let subInFolder := buildMoveSubmenu mc "m:1" (some ("refinery", "orb"))
  check (subInFolder[0]?.map (·.label) == some "Move to project root" &&
         subInFolder.any (fun it => it.label == "Refinery" &&
           it.submenu.any (·.label == "Refinery (root)") &&
           it.submenu.any (·.label == "lean-stack") &&
           !it.submenu.any (·.label == "orb")))
    "cascading Move to menu offers project root and omits current folder"
  let pMenu := contextMenuFor m 1002
  check (pMenu.any (·.label == "New agent") && pMenu.any (·.label == "New folder") &&
         pMenu.any (fun it => it.label == "Rename" && it.inlineRename.isSome) &&
         pMenu.any (·.label == "Settings") && !pMenu.any (·.label == "Paste"))
    "project right-click context menu omits Paste when cutTargets is empty"
  let pMenuWithCut := contextMenuFor { m with cutTargets := #["m:1"] } 1002
  check (pMenuWithCut.any (·.label == "Paste")) "project menu shows Paste when cutTargets is non-empty"
  let renamed := applyOptimisticRename m 3 "Renamed Fix"
  check (renamed.rowMeta[3]?.map (·.title) == some "Renamed Fix" &&
         (((renamed.lines.splitOn "\n")[3]?.getD "").splitOn "\tRenamed Fix\t").length == 2)
    "optimistic inline rename updates rowMeta and lines immediately"
  check (actionFor m 118 == some (.nav "search")) "top-bar search button 118 opens search"
  let statusJson := "{\"rows\":[" ++
    "{\"row_id\":\"m:live\",\"kind\":\"mission\",\"title\":\"Parent\",\"depth\":1,\"status\":\"running\",\"child_count\":3,\"live_child_count\":2,\"target\":\"m:live\"}," ++
    "{\"row_id\":\"m:arch\",\"kind\":\"mission\",\"title\":\"Old\",\"depth\":1,\"status\":\"archived\",\"target\":\"m:arch\"}]," ++
    "\"footer\":{\"row_id\":\"nav:settings\",\"kind\":\"footer\",\"title\":\"Settings\",\"target\":\"settings\",\"attention\":true},\"scope\":\"s2\"}"
  let .ok statusRes := Json.parse statusJson | throw (IO.userError "wpe sidebar: status JSON")
  let ms := applyRows {} statusRes
  let sLines := ms.lines.splitOn "\n"
  check (sLines[0]? == some "1000\tm:live\tmission\tParent\t1\trunning\t2/3\t3\t0\t0\t") "live_child_count encoded as 2/3"
  check (sLines[2]? == some "1002\tnav:settings\tfooter\tSettings\t0\t\t•\t0\t0\t0\t") "attention dot encoded as •"
  let mixedMenu := contextMenuFor { ms with multiSelected := #["m:live", "m:arch"] } 1000
  check (mixedMenu.any (·.label == "Archive 1") && mixedMenu.any (·.label == "Restore 1") &&
         mixedMenu.any (·.label == "Clear selection") && mixedMenu.any (fun it => it.label == "Move to" && !it.submenu.isEmpty))
    "mixed active/archived multi-select shows Archive K, Restore M, Clear selection, and Move to submenu"
  let optSel := applyOptimisticSelect { ms with multiSelected := #["m:live", "m:arch"] } "m:arch"
  let optLines := optSel.lines.splitOn "\n"
  check (optSel.primaryTarget == some "m:arch" && optSel.multiSelected.isEmpty &&
         ((optLines[0]?.getD "").splitOn "\t")[8]? == some "0" &&
         ((optLines[1]?.getD "").splitOn "\t")[8]? == some "1")
    "applyOptimisticSelect moves single-row selection immediately on frame 0 and clears multiSelected"
  -- Viewport-gated spinner predicate & tight spinner-column damage.
  let mVis := applyHits ms "200 0\n1000 10 80 200 28\n1001 10 112 200 28"
  check (hasVisibleRunningRow mVis 600) "running row inside viewport activates spinner"
  let dmgVis := visibleSpinnerDamage mVis 600 120 220 600
  check (match dmgVis with | some r => r.w > 0 && r.w < 60 && r.h > 0 && r.h ≤ 34 && r.y ≥ 78 && r.y ≤ 80 | none => false)
    "visibleSpinnerDamage bounds only the spinner column of the visible running row"
  let mAbove := applyHits ms "200 0\n1000 10 -40 200 28\n1001 10 20 200 28"
  check (!hasVisibleRunningRow mAbove 600 && (visibleSpinnerDamage mAbove 600 120 220 600).isNone)
    "running row scrolled above viewport disables spinner and emits no damage"
  let mBelow := applyHits ms "200 0\n1000 10 620 200 28\n1001 10 20 200 28"
  check (!hasVisibleRunningRow mBelow 600 && (visibleSpinnerDamage mBelow 600 120 220 600).isNone)
    "running row scrolled below viewport disables spinner and emits no damage"
  let mCulled := applyHits ms "200 0\n1001 10 20 200 28"
  check (!hasVisibleRunningRow mCulled 600)
    "culled/offscreen running row absent from hits disables spinner"
  check (!hasVisibleRunningRow { mVis with visible := false } 600)
    "hidden sidebar disables spinner"
  check (spinnerTimerActive true true mVis 600 &&
         !spinnerTimerActive false true mVis 600 &&
         !spinnerTimerActive true false mVis 600 &&
         !spinnerTimerActive true true mBelow 600)
    "spinnerTimerActive gates on focus, sidebar visibility, and onscreen running rows"
  -- Deep nesting (`depth = 8`, `r = ⟨6, 80, 148, 30⟩`): lead container is NOT clipped to `r.x + r.w`.
  let deepJson := "{\"rows\":[" ++
    "{\"row_id\":\"m:deep\",\"kind\":\"mission\",\"title\":\"Deep\",\"depth\":8,\"status\":\"running\",\"target\":\"m:deep\"}]," ++
    "\"scope\":\"s-deep\"}"
  let .ok deepRes := Json.parse deepJson | throw (IO.userError "wpe sidebar: deep JSON")
  let mDeep := applyHits (applyRows {} deepRes) "0 0\n1000 6 80 148 30"
  for (sc, sbDevW, devH) in ([(120, (160 : Int), (600 : Int)), (192, 256, 960), (240, 320, 1200)] : List (Nat × Int × Int)) do
    let (lx0, ly0, lx1, ly1) := clippedLoaderBox ⟨6, 80, 148, 30⟩ 8 600 sc sbDevW devH
    let ok := match visibleSpinnerDamage mDeep 600 sc sbDevW devH with
      | some dmg =>
        0 ≤ dmg.x && 0 ≤ dmg.y &&
        dmg.x + dmg.w ≤ sbDevW && dmg.y + dmg.h ≤ devH &&
        dmg.x ≤ lx0 && lx1 ≤ dmg.x + dmg.w &&
        dmg.y ≤ ly0 && ly1 ≤ dmg.y + dmg.h
      | none => false
    check ok s!"depth=8 visibleSpinnerDamage contains clipped loader box at scale120={sc}"

end OrbDesktop.WpeSidebar
