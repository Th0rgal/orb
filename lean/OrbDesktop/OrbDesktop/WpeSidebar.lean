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

/-- What a row's clicks and context menu need besides its display line. -/
structure RowMeta where
  rid : String
  kind : String
  target : String
  status : String := ""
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
  /-- Hit regions from the last frame, in device px relative to the sidebar. -/
  hits : Array (Nat × Rect) := #[]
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

/-- Appends one row, as `add_row` does: widget id `1000 + index`, badge = child count for missions. -/
def addRow (m : Model) (row : Json) : Model :=
  let rid := fieldStr row "row_id"
  if rid.isEmpty then m else
  let kind := fieldStr row "kind"
  let id := 1000 + m.rowMeta.size
  let badge := if kind == "mission" then fieldInt row "child_count" else fieldInt row "badge"
  let status := fieldStr row "status"
  let target := fieldStr row "target"
  let sel := fieldInt row "selected"
  let line := s!"{id}\t{clean rid}\t{clean kind}\t{clean (fieldStr row "title")}\t{fieldInt row "depth"}\t" ++
    s!"{clean status}\t{clean (fieldStr row "shortcut")}\t{badge}\t{sel}\t" ++
    s!"{fieldInt row "expanded"}\t{clean (fieldStr row "color")}\n"
  let prim := if kind == "mission" && sel != 0 && !target.isEmpty then some target else m.primaryTarget
  { m with lines := m.lines ++ line, primaryTarget := prim,
           rowMeta := m.rowMeta.push { rid, kind, target, status, expandable := fieldInt row "expandable" != 0 } }

/-- Applies a `native_chrome_get_rows` result (`{rows, footer, scope, revision}`). A new scope
    resets the scroll, as `orb_leanui_rows` does. -/
def applyRows (m : Model) (res : Json) : Model := Id.run do
  let scope := fieldStr res "scope"
  let mut out := { m with lines := "", rowMeta := #[], primaryTarget := none }
  if scope != m.scope then out := { out with scope, scroll := 0, multiSelected := #[], anchorTarget := none }
  if let .ok (.arr rows) := res.getObjVal? "rows" then
    for r in rows do out := addRow out r
  if let .ok footer@(.obj _) := res.getObjVal? "footer" then out := addRow out footer
  if !out.multiSelected.isEmpty then
    let valid := out.rowMeta.filter (fun r => r.kind == "mission" && !r.target.isEmpty) |>.map (·.target)
    out := { out with multiSelected := out.multiSelected.filter (valid.contains ·) }
  return out

/-- Overlay `multiSelected` onto `m.lines` by flipping column 8 (`selected`) to `1` for every
    multi-selected mission row so `EmbeddedSidebar` highlights the whole selection. -/
private def linesWithMultiSelect (m : Model) : String := Id.run do
  if m.multiSelected.isEmpty then return m.lines
  let rawLines := m.lines.splitOn "\n"
  let mut out := ""
  for i in [:m.rowMeta.size] do
    if let some ln := rawLines[i]? then
      if let some rm := m.rowMeta[i]? then
        if rm.kind == "mission" && m.multiSelected.contains rm.target then
          let cols := ln.splitOn "\t"
          if cols.length >= 11 then
            let updated := cols.set 8 "1"
            out := out ++ String.intercalate "\t" updated ++ "\n"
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
  s!"{logicalW}\t{logicalH}\t{scale120}\t{if m.light then 1 else 0}\t{m.scroll}\t{phase}\n{linesWithMultiSelect m}"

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
  return { m with limit, fadeMs := fade, hits, scroll := min m.scroll limit }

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

/-- One right-click context menu entry for a sidebar row. -/
structure ContextMenuItem where
  label : String
  js : String
  danger : Bool := false
  deriving Repr, BEq, Inhabited

/-- Context menu items for a sidebar hit id (right-click on mission, project, or folder rows). -/
def contextMenuFor (m : Model) (id : Nat) : List ContextMenuItem :=
  let idx :=
    if id ≥ 5000000 then id - 5000000 else if id ≥ 4000000 then id - 4000000 else id
  if idx < 1000 then [] else
  match m.rowMeta[idx - 1000]? with
  | none => []
  | some row =>
    let missionJs (act arg : String) : String :=
      s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__({lit act},{lit row.target},{lit arg});'ok'"
    let projectJs (act slug : String) : String :=
      s!"window.__ORB_NATIVE_PROJECT_ACTION__&&window.__ORB_NATIVE_PROJECT_ACTION__({lit act},{lit slug});'ok'"
    let navJs (target : String) : String :=
      s!"window.__ORB_NATIVE_NAV__&&window.__ORB_NATIVE_NAV__({lit target});'ok'"
    if row.kind == "mission" && !row.target.isEmpty then
      let inArchive := (m.rowMeta.extract 0 (idx - 1000)).any (·.kind == "archive")
      let stLower := row.status.toLower
      let isArch := inArchive || stLower == "archived" || stLower == "acknowledged"
      if m.multiSelected.size > 1 && m.multiSelected.contains row.target then
        let n := m.multiSelected.size
        let joined := String.intercalate " " m.multiSelected.toList
        let firstId := m.multiSelected[0]?.getD row.target
        let bulkAct (act : String) : String :=
          let calls := m.multiSelected.toList.map fun tid =>
            s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__({lit act},{lit tid},\"\");"
          String.intercalate "" calls ++ "'ok'"
        let archItem :=
          if isArch then { label := s!"Restore {n}", js := bulkAct "restore" }
          else { label := s!"Archive {n}", js := bulkAct "archive" }
        [ { label := s!"Move {n} to folder…", js := s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"move-picker\",{lit joined},\"\");'ok'" }
        , { label := s!"Cut {n}", js := s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"cut\",{lit joined},\"\");'ok'" }
        , archItem
        , { label := s!"Delete {n}", js := s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"delete\",{lit firstId},{lit joined});'ok'", danger := true } ]
      else
      let archItem :=
        if isArch then
          { label := "Restore", js := missionJs "restore" "" }
        else
          { label := "Archive", js := missionJs "archive" "" }
      [ { label := "Rename…", js := missionJs "rename" "" }
      , { label := "Move to folder…", js := missionJs "move-picker" "" }
      , { label := "Settings", js := missionJs "settings" "" }
      , { label := "Copy ID", js := missionJs "copy-id" "" }
      , { label := "Cut", js := missionJs "cut" "" }
      , archItem
      , { label := "Delete", js := missionJs "delete" "", danger := true } ]
    else if row.kind == "project" then
      let slug :=
        if row.target.startsWith "project:" then (row.target.drop 8).toString
        else if row.rid.startsWith "proj:" then (row.rid.drop 5).toString
        else row.rid
      if slug.isEmpty then [] else
      [ { label := "New agent", js := navJs s!"new-agent:{slug}" }
      , { label := "New cloud agent", js := projectJs "new-cloud-agent" slug }
      , { label := "New folder", js := projectJs "new-folder" slug }
      , { label := "New file", js := projectJs "new-file" slug }
      , { label := "Rename…", js := projectJs "rename" slug }
      , { label := "Paste", js := projectJs "paste" slug }
      , { label := "Settings", js := projectJs "settings" slug }
      , { label := "Archive", js := projectJs "archive" slug }
      , { label := "Delete", js := projectJs "delete" slug, danger := true } ]
    else if row.kind == "folder" && row.rid.startsWith "folder:" then
      let rest := (row.rid.drop 7).toString
      if rest.isEmpty then [] else
      [ { label := "New agent", js := navJs s!"new-agent:{rest}" }
      , { label := "New cloud agent", js := projectJs "new-cloud-agent" rest }
      , { label := "New folder", js := projectJs "new-folder" rest }
      , { label := "New file", js := projectJs "new-file" rest }
      , { label := "Cut", js := projectJs "cut" rest }
      , { label := "Copy", js := projectJs "copy" rest }
      , { label := "Rename…", js := projectJs "rename" rest }
      , { label := "Move to folder…", js := projectJs "move-picker" rest }
      , { label := "Paste", js := projectJs "paste" rest }
      , { label := "Delete", js := projectJs "delete" rest, danger := true } ]
    else if row.kind == "file" && row.rid.startsWith "pf:" then
      let rest := (row.rid.drop 3).toString
      if rest.isEmpty then [] else
      [ { label := "Cut", js := projectJs "cut-file" rest }
      , { label := "Copy", js := projectJs "copy-file" rest }
      , { label := "Rename…", js := projectJs "rename-file" rest }
      , { label := "Move to folder…", js := projectJs "move-file" rest }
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
  check (mMenu.length == 7 && mMenu.any (·.label == "Rename…") && mMenu.any (·.label == "Delete") && mMenu.any (·.label == "Archive"))
    "mission right-click context menu"
  let pMenu := contextMenuFor m 1002
  check (pMenu.length == 9 && pMenu.any (·.label == "New agent") && pMenu.any (·.label == "New file") && pMenu.any (·.label == "Settings"))
    "project right-click context menu"

end OrbDesktop.WpeSidebar
