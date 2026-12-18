import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Style
import LeanUI.Layout
import LeanUI.Scene
import LeanUI.Widgets.Overlays
import LeanUI.Widgets.Composer
import Orb.ProjectAppearance
import OrbDesktop.State
/-!
# OrbDesktop.Chrome — Pure Native Chrome (Sidebar, Header Bar, Modal Overlays & Toast Stack) (`0` FFI)

Implements the pure declarative `WidgetNode` builders for the Orb Desktop shell chrome
(zero FFI, zero IO, kernel-verified), replacing `linux_shell/gtk_chrome.c` with:
- Left navigation sidebar (`buildSidebarChrome`) with navigation rows, project tree, status dots,
  shortcut hints, count pills, and the settings footer
- Title row (`buildHeaderChrome`) with the screen title
- Modal overlay layer (`buildModalOverlayChrome`) for `SearchDialog` (`Cmd+K`) and `NewMissionDialog`
- Floating toast stack (`buildToastStackChrome`) for live notifications
-/
namespace OrbDesktop

open LeanUI
open LeanUI.Widgets

/-- Chrome SVG strokes from `orb/src/icons.tsx`, in tenths of a 16px view box. -/
def chromeIconPaths (name : String) : List (List (Int × Int)) :=
  match name with
  | "nav:new" | "nav:new-agent" => [[(80,26),(34,26),(24,36),(24,126),(34,136),(124,136),(134,126),(134,80)],[(126,24),(136,34),(76,94),(58,98),(62,80),(122,20),(126,24)]]
  | "nav:inbox" => [[(22,92),(37,35),(49,26),(111,26),(123,35),(138,92),(138,123),(126,135),(34,135),(22,123),(22,92)],[(23,93),(57,93),(66,108),(94,108),(103,93),(137,93)]]
  | "nav:machines" => [[(35,24),(125,24),(140,39),(140,91),(125,106),(35,106),(20,91),(20,39),(35,24)],[(80,106),(80,128)],[(52,136),(108,136)]]
  | "server" => [[(20,28),(140,28),(140,68),(20,68),(20,28)],[(20,92),(140,92),(140,132),(20,132),(20,92)],[(38,48),(38,48)],[(38,112),(38,112)]]
  | "nav:inference" | "nav:providers" | "s:models" | "settings:models" => [[(80,24),(134,54),(134,106),(80,136),(26,106),(26,54),(80,24)],[(26,54),(80,84),(134,54)],[(80,84),(80,136)]]
  | "nav:resources" => [[(24,42),(48,42),(62,48),(80,70),(100,80),(136,80)],[(24,118),(48,118),(62,112),(80,90),(100,80)],[(116,58),(138,80),(116,102)]]
  | "nav:cloud" | "nav:cloud-agent" => [[(42,125),(25,121),(16,108),(17,92),(26,79),(43,73),(51,53),(68,44),(87,45),(104,56),(111,73),(126,74),(140,86),(143,103),(135,119),(122,125),(42,125)]]
  | "nav:settings" | "s:account" | "settings:account" => [[(102,80),(96,96),(80,102),(64,96),(58,80),(64,64),(80,58),(96,64),(102,80)],[(122,80),(116,105),(105,116),(80,122),(55,116),(44,105),(38,80),(44,55),(55,44),(80,38),(105,44),(116,55),(122,80)],[(80,22),(80,38)],[(80,122),(80,138)],[(22,80),(38,80)],[(122,80),(138,80)],[(39,39),(50,50)],[(110,110),(121,121)],[(121,39),(110,50)],[(50,110),(39,121)]]
  | "s:back" | "nav:settings-back" | "back" => [[(130,80),(30,80)],[(70,40),(30,80),(70,120)]]
  | "forward" => [[(30,80),(130,80)],[(90,40),(130,80),(90,120)]]
  | "sidebar" => [[(40,30),(120,30),(140,40),(140,120),(120,130),(40,130),(20,120),(20,40),(40,30)],[(60,30),(60,130)]]
  | "search" => [[(114,72),(108,93),(93,108),(72,114),(51,108),(36,93),(30,72),(36,51),(51,36),(72,30),(93,36),(108,51),(114,72)],[(104,104),(135,135)]]
  | "s:security" | "settings:security" => [[(84,80),(77,97),(60,104),(43,97),(36,80),(43,63),(60,56),(77,63),(84,80)],[(82,80),(134,80),(121,94)],[(112,80),(112,96)]]
  | "s:notifs" | "settings:notifications" => [[(80,26),(60,32),(48,58),(48,79),(32,104),(128,104),(112,79),(112,58),(100,32),(80,26)],[(64,124),(70,135),(90,135),(96,124)]]
  | "s:agents" | "settings:agents" => [[(80,20),(140,50),(80,80),(20,50),(80,20)],[(20,80),(80,110),(140,80)],[(20,110),(80,140),(140,110)]]
  | "mission" => [[(40,55),(120,55),(130,65),(130,115),(30,115),(30,65),(40,55)],[(80,55),(80,30),(60,30)],[(55,75),(55,90)],[(105,75),(105,90)],[(10,75),(10,95)],[(150,75),(150,95)]]
  | "rename" => [[(28,112),(25,136),(49,130),(133,46),(114,27),(28,112)],[(101,41),(120,60)]]
  | "archive" => [[(22,32),(138,32),(138,58),(22,58),(22,32)],[(32,59),(32,132),(128,132),(128,59)],[(61,82),(99,82)]]
  | "copy" => [[(56,56),(136,56),(136,138),(56,138),(56,56)],[(40,106),(24,106),(24,22),(106,22),(106,40)]]
  | "microphone" => [[(65,42),(65,85),(73,96),(87,96),(95,85),(95,42),(87,32),(73,32),(65,42)],
      [(48,78),(51,99),(64,110),(80,114),(96,110),(109,99),(112,78)],[(80,114),(80,135)],[(64,135),(96,135)]]
  | "check" => [[(22,80),(60,118),(138,40)]]
  | "plus" => [[(40,80),(120,80)],[(80,40),(80,120)]]
  | "close" => [[(45,45),(115,115)],[(115,45),(45,115)]]
  | "chevron-down" => WidgetNode.downChevronPaths
  | "chevron-right" => [[(65,50),(95,80),(65,110)]]
  | "file" => [[(42,24),(94,24),(120,52),(120,136),(108,148),(42,148),(30,136),(30,36),(42,24)],[(92,25),(92,53),(120,53)]]
  | "folder" => [[(20,48),(20,38),(28,30),(61,30),(76,46),(122,46),(140,64),(140,114),(132,132),(38,132),(20,114),(20,48)]]
  | "chat" => [[(30,110),(20,140),(60,120),(100,120),(130,100),(140,70),(130,40),(100,20),(60,20),(30,40),(20,70),(30,110)],[(50,60),(110,60)],[(50,85),(90,85)]]
  | "list" => [[(30,40),(130,40)],[(30,80),(100,80)],[(30,120),(130,120)]]
  | "project-folder-open" => [[(40,93),(50,74),(61,67),(133,67),(146,71),(147,83),(136,123),(129,133),(26,133),(13,120),(13,33),(26,20),(53,20),(65,27),(74,40),(120,40),(133,53),(133,67)]]
  | "project-folder" => [[(133,133),(143,129),(147,120),(147,53),(143,44),(133,40),(81,40),(74,38),(69,34),(64,26),(59,22),(53,20),(27,20),(17,24),(13,33),(13,120),(17,129),(27,133),(133,133)]]
  | "laptop" => [[(28,36),(132,36),(132,108),(28,108),(28,36)],[(14,124),(146,124)]]
  | "alert-circle" => [[(80,20),(110,28),(132,50),(140,80),(132,110),(110,132),(80,140),(50,132),(28,110),(20,80),(28,50),(50,28),(80,20)],[(80,52),(80,86)],[(80,108),(80,112)]]
  | "expand" => [[(95,25),(135,25),(135,65)],[(135,25),(90,70)],[(65,135),(25,135),(25,95)],[(25,135),(70,90)]]
  | "split-pane" => [[(24,30),(136,30),(136,130),(24,130),(24,30)],[(80,30),(80,130)]]
  | "refresh" => [[(130,80),(124,106),(106,124),(80,130),(54,124),(36,106),(30,80),(36,54),(54,36),(80,30),(106,36),(122,52)],[(126,28),(126,56),(98,56)]]
  | "chevrons-up-down" => [[(54,62),(80,38),(106,62)],[(54,98),(80,122),(106,98)]]
  | _ => [[(20,48),(20,38),(28,30),(61,30),(76,46),(122,46),(140,64),(140,114),(132,132),(38,132),(20,114),(20,48)]]

def chromeIcon (name : String) (color : Color) (size : Nat := 16) : WidgetNode :=
  .mk none false false (BoxStyle.row 0 |>.withFixedSize (pxToSub size) (pxToSub size))
    (.vectorIcon (chromeIconPaths name) color) []

private def sidebarToggle (theme : Theme) : WidgetNode :=
  WidgetNode.focusable sidebarToggleId <| WidgetNode.box
    (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 26) (pxToSub 26))
    [chromeIcon "sidebar" theme.palette.textMuted 14] (some sidebarToggleId)

def liveComposerControls (st : DesktopState) (width : SubPx) (newAgent := false) : WidgetNode :=
  let mid := st.openMission.getD ""
  let v := currentSettings st mid
  let control := fun (id : Nat) (label : String) (interactive : Bool) =>
    let text := WidgetNode.text (BoxStyle.row 0) (pxToSub 18) [overlaySynthRun (Theme.mutedText st.theme) label]
    let raw := WidgetNode.box (BoxStyle.row (pxToSub 3) |>.withAlign .center)
      ([text] ++ (if interactive then [chromeIcon "chevron-down" st.theme.palette.textMuted 10] else []))
    if interactive then WidgetNode.focusable id raw else raw
  let display := fun (s fallback : String) => if s.isEmpty then fallback else s
  let machine := ((st.launchMachines.getD []).lookup v.machine).getD <| ((st.fleetMachines.find? (·.machineId == v.machine)).map (·.name)).getD v.machine
  let harness := (((destinationCatalog st mid).find? (·.backend == v.backend)).map (·.harnessName)).getD v.backend
  let model := (((destinationCatalog st mid).find? fun c => c.backend == v.backend && c.model == v.model).map (·.modelName)).getD v.model
  let machineHint := if st.fleetMachines.any (·.machineId == "core") then "Default machine" else "Choose machine"
  let children := (if newAgent then [] else [control 720 (display machine machineHint) mid.isEmpty]) ++ [control 721 (display harness "Harness") true, control 722 (display model "Model") true] ++
    (if ["codex","antigravity","claudecode"].contains v.backend then [control 723 (display v.effort "Default effort") true] else []) ++
    (if v.backend == "claudecode" then [control 724 v.permission true] else [])
  WidgetNode.box (BoxStyle.row (pxToSub 12) |>.withAlign .center |>.withPadding (Edges.xy (if newAgent then 0 else pxToSub 12) 0)
    |>.withFixedSize width (pxToSub (if newAgent then 24 else 36))) (if width < pxToSub (if newAgent then 424 else 520) then [control 714 "Mission settings" true] else children)

def buildMissionMenu (st : DesktopState) (menu : MissionMenu) (width : SubPx) (visibleCount : Nat) : WidgetNode :=
  let pal := st.theme.palette
  let rows := (((missionMenuRows st menu).drop menu.first).take visibleCount).mapIdx fun i item =>
    let hasChevron := item.id == 711 || (menu.page == .settings && (settingTrigger item.id).isSome)
    -- Keep every visible glyph inside the row that receives the click.
    let labelWidth := width - pxToSub (12 + 16 + 14 + 9 + (if hasChevron then 21 else 0))
    let baseRun := overlaySynthRun (Theme.bodyText st.theme) item.label
    let isDraftRow := item.id == 1 && (menu.page == .rename || menu.page == .draftDirectory)
    let draftLen := menu.draft.text.length + menu.draft.imePreeditText.length
    let draftPos := editorCaretPos menu.draft
    let run := if isDraftRow && draftLen > 0 then { baseRun with editorStart := some 0 } else baseRun
    let caret : Option TextCaretSpec :=
      if isDraftRow then some { owner := 1, pos := draftPos, length := draftLen, color := pal.textPrimary }
      else none
    let label := WidgetNode.text { (BoxStyle.row 0 |>.withFixedSize labelWidth (pxToSub 18)) with clip := true } (pxToSub 18)
      [run] none caret
    let row := WidgetNode.focusable item.id <| WidgetNode.box
      (BoxStyle.row (pxToSub 9) |>.withRadius (pxToSub 6)
        |>.withBg (if menu.first + i == menu.highlighted then withAlpha pal.textPrimary 0x18 else pal.elevatedSurface)
        |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 8) 0)
        |>.withFixedSize (width - pxToSub 8) (pxToSub 26))
      ([chromeIcon item.icon pal.textSecondary 14, label] ++
        (if hasChevron then [chromeIcon "chevron-right" pal.textMuted 12] else []))
    if item.separatorBefore then
      [WidgetNode.box (BoxStyle.row 0 |>.withFixedSize (width - pxToSub 8) (pxToSub 1) |>.withBg pal.border) [], row]
    else [row]
  WidgetNode.box
    (BoxStyle.col 0 |>.withPadding (Edges.all (pxToSub 4)) |>.withRadius (pxToSub 10)
      |>.withBorder st.theme.borderWidth pal.border |>.withBg pal.elevatedSurface)
    rows.flatten

/-- Semantic status indicator color for a sidebar row or mission status string. -/
@[inline] def statusBadgeColor (pal : Palette) (status : String) : Color :=
  match status with
  | "running"           => pal.accent
  | "completed"         => pal.success
  | "awaiting_approval" => pal.warning
  | "attention"         => pal.warning
  | "failed"            => pal.danger
  | _                   => pal.textMuted

/-- Live rows use the same status vocabulary and badge tones as `MissionGlyph` and `gtk_icons.c`. -/
def liveBadgeKind (status : String) : String :=
  match status.toLower with
  | "active" | "running" | "starting" | "resuming" | "working" | "in_progress" | "processing" | "streaming" => "loader"
  | "pending" | "queued" | "awaiting_wakeup" | "waiting_background" => "clock"
  | "paused" | "interrupted" | "cancelled" | "canceled" => "pause"
  | "completed" | "succeeded" => "check"
  | "blocked" | "failed" | "error" | "errored" | "not_feasible" | "timed_out" | "waiting_for_approval" => "alert"
  | _ => ""

/-- Pure 60-step spinner phase (`0..59`, 1 revolution per second) matching `gtk_leanui.c`. -/
@[inline] def liveSpinnerPhase (nowMs : Nat) : Nat :=
  (nowMs * 60 / 1000) % 60

def liveMissionLead (theme : Theme) (status : String) (phase : Nat) : WidgetNode :=
  let pal := theme.palette
  let s := status.toLower
  let kind := liveBadgeKind s
  if kind.isEmpty then
    chromeIcon "mission" pal.textMuted
  else
    let ring : List (Int × Int) := [(80,15),(112,24),(136,48),(145,80),(136,112),(112,136),
      (80,145),(48,136),(24,112),(15,80),(24,48),(48,24)]
    let circle := ring ++ ring.take 1
    let spinnerArc : List (Int × Int) :=
      let base := Float.ofNat (phase % 60) * 0.10471975511965977 - 1.5707963267948966
      let step := 4.71238898038469 / 17.0
      (List.range 18).map fun i =>
        let a := base + Float.ofNat i * step
        ((80.0 + 65.0 * Float.cos a).toInt64.toInt, (80.0 + 65.0 * Float.sin a).toInt64.toInt)
    let paths := match kind with
      | "loader" => [spinnerArc]
      | "clock" => [circle, [(80,40),(80,80),(105,93)]]
      | "pause" => [[(55,36),(55,125)],[(105,36),(105,125)]]
      | "alert" => [circle,[(80,43),(80,86)],[(80,107),(80,111)]]
      | "check" => [circle,[(43,81),(69,105),(116,56)]]
      | _ => [circle]
    let tone := if kind == "loader" || s == "waiting_background" then pal.accent
      else if kind == "alert" then pal.warning else if kind == "check" then pal.success else pal.textMuted
    .mk none false false (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 16) (pxToSub 16))
      (.vectorIcon paths tone none) []

/-- Body text of the SolidJS chrome (`13px/1.4`), laid out on an `18 px` line. -/
def chromeText (theme : Theme) (color : Color) : TextStyle :=
  { (Theme.bodyText theme) with sizeSub := pxToSub 13, lineHeightSub := pxToSub 18, color := color }

/-- Text of the title row (`.tb-title`): chrome body text in `--fg-2`, lifted 1px to match sidebar optical baseline. -/
def chromeTitleStyle (theme : Theme) : TextStyle :=
  { (chromeText theme theme.palette.textSecondary) with lineHeightSub := pxToSub 17 }

/-- One line of text: as tall as its line, as wide as its glyphs, or the free space with `grow`. -/
def chromeLabel (lineH : SubPx) (runs : List InlineRun) (grow : Nat := 0) : WidgetNode :=
  WidgetNode.text
    { BoxStyle.row 0 with grow := grow, minHeight := lineH, maxHeight := lineH }
    lineH
    runs

/-- Build one sidebar row (`.row`, `.section` or `.gear-btn` of the SolidJS desktop): `30 px`
tall with `6 px` corners, a `16 px` icon slot (`18 px` for a mission, holding its status dot),
 the label, and an optional count pill and shortcut hint. -/
def buildSidebarRowWidget (theme : Theme) (innerW : SubPx) (row : ChromeSidebarRow)
    (margin : Edges := {}) (livePhase : Option Nat := none) (expanded : Bool := false) (hovered : Bool := false) (last children : Bool := false) (rails : List Nat := []) (embedded := false) (gtkParity := false) (plusHovered : Bool := false) : WidgetNode :=
  let pal := theme.palette
  let frosted := embedded || gtkParity || (pal.sidebar &&& 0xFF) < 255
  let rowRadius : SubPx := if frosted then pxToSub 9 else pxToSub 6
  let small := Theme.mutedText theme
  if row.kind == "section" then
    let isArchives := row.rowId == "section:archives" || row.rowId == "archive"
    let icon := if isArchives then (if expanded then "chevron-down" else "chevron-right")
      else if row.rowId == "section:archived" then "chevron-right" else "plus"
    let sectionRow :=
      if isArchives && !gtkParity then
        let archStyle := { (chromeText theme pal.textSecondary) with lineHeightSub := pxToSub 17 }
        WidgetNode.rrect
          (BoxStyle.row (pxToSub 8)
            |>.withAlign .center
            |>.withPadding (Edges.trbl 0 (pxToSub 8) 0 (pxToSub 10))
            |>.withMargin margin
            |>.withFixedSize innerW (pxToSub 30))
          (if hovered then (pal.textPrimary &&& 0xFFFFFF00) ||| 0x0C else 0x00000000)
          (CornerRadii.uniform rowRadius)
          BorderStyle.none
          [chromeIcon icon pal.textMuted 14,
           chromeLabel archStyle.lineHeightSub [overlaySynthRun archStyle row.title] 1]
          (some row.widgetId)
      else
        let secPlusHovered := embedded && row.rowId == "section:projects" && hovered
        let secPlusBg : Color :=
          if theme.isDark then (pal.textPrimary &&& 0xFFFFFF00) ||| 0x22
          else (pal.textStrong &&& 0xFFFFFF00) ||| 0x1A
        let trailIcon : WidgetNode :=
          if secPlusHovered then
            WidgetNode.rrect
              (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 20) (pxToSub 18))
              secPlusBg (CornerRadii.uniform (pxToSub 5)) BorderStyle.none
              [chromeIcon icon pal.textStrong 14]
          else
            chromeIcon icon pal.textFaint 14
        WidgetNode.box
          (BoxStyle.row 0
            |>.withAlign .center
            |>.withPadding (Edges.trbl 0 (pxToSub (if secPlusHovered then 5 else 8)) 0 (pxToSub 10))
            |>.withMargin margin
            |>.withFixedSize innerW (pxToSub 18))
          [chromeLabel small.lineHeightSub [overlaySynthRun small row.title] 1,
           trailIcon]
          none
    if isArchives || (embedded && row.rowId == "section:projects") then WidgetNode.focusable row.widgetId sectionRow else sectionRow
  else
    let isFooter := row.kind == "footer"
    let isNavRow := row.kind == "nav"
    let isMission := row.kind == "mission"
    let navPad : SubPx := if frosted then pxToSub 10 else pxToSub 6
    let padLeft : SubPx :=
      if isFooter then (if frosted then pxToSub 10 else pxToSub 8)
      else if isNavRow then (if row.rowId.startsWith "s:" then pxToSub 11 else navPad)
      else pxToSub 10 + row.depth * pxToSub 16
    let padRight : SubPx := if frosted then pxToSub 10 else if isFooter then pxToSub 8 else pxToSub 6
    let leadSize : SubPx := if isMission then pxToSub 18 else pxToSub 16
    let projectRunning := row.kind == "project" && ((row.rowId.drop 5).toString.toNat?.getD 99) < 8
    let isTreeChild := (isMission || row.kind == "folder" || row.kind == "file") && row.depth > 0
    let treeLineColor : Color := if theme.isDark then pal.borderSubtle else 0xC6C5BEFF
    let isCut := row.status == "cut" || row.status.endsWith ":cut"
    let cleanStatus :=
      if row.status == "cut" then ""
      else if row.status.endsWith ":cut" then String.ofList (row.status.toList.take (row.status.length - 4))
      else row.status
    let selectedBg : Color :=
      if frosted then (pal.textPrimary &&& 0xFFFFFF00) ||| (if theme.isDark then 0x16 else 0x11)
      else if theme.isDark then pal.rowActive
      else 0xDCDCD7FF
    let selectedBorder : BorderStyle :=
      if row.selected && !isFooter && !theme.isDark && !frosted then BorderStyle.uniform theme.borderWidth 0xC8C7C0FF
      else BorderStyle.none
    let defaultIconColor : Color :=
      if frosted && (isNavRow || isFooter) then
        if row.selected && !isFooter then pal.textStrong
        else if hovered then pal.textPrimary
        else pal.textMuted
      else pal.textMuted
    let baseIconColor := (row.iconColor.map (Orb.ProjectAppearance.adaptRgba (!theme.isDark))).getD defaultIconColor
    let iconCol := if isCut then withAlpha baseIconColor 0x70 else baseIconColor
    let lead : WidgetNode :=
      .mk none false false
        (BoxStyle.row 0 |>.withAlign .center |>.withFixedSize leadSize leadSize)
        (.treeDecoration isTreeChild last children rails treeLineColor
          (if isMission && livePhase.isNone then statusBadgeColor pal cleanStatus else if projectRunning && livePhase.isNone then pal.accent else 0)
          (if row.selected then selectedBg else pal.sidebar))
        [if isMission && livePhase.isSome then liveMissionLead theme cleanStatus (livePhase.getD 0) else chromeIcon (if isMission then "mission" else if row.kind == "project" || row.kind == "folder" then (if expanded then "project-folder-open" else "project-folder") else if row.kind == "file" then "file" else row.rowId) iconCol]
    let rawLabelColor : Color :=
      if isFooter then (if row.selected || (frosted && hovered) then pal.textPrimary else pal.textSecondary)
      else if row.selected then pal.textStrong
      else if cleanStatus == "muted" then pal.textMuted
      else if row.kind == "project" then pal.textSecondary
      else if frosted && isNavRow then (if hovered then pal.textPrimary else pal.textSecondary)
      else pal.textPrimary
    let labelColor : Color := if isCut then withAlpha rawLabelColor 0x70 else rawLabelColor
    -- Keep the row pitch fixed while lifting the sidebar's optical text baseline.
    let labelStyle := {
      (chromeText theme labelColor) with
      weight := if frosted && isNavRow && row.selected then 500 else 400
      lineHeightSub := pxToSub 17
    }
    let hasExpandOnly := isMission && livePhase.isSome && row.badge == 0 && row.shortcut == ">"
    let hasLiveRatio := isMission && livePhase.isSome && !row.shortcut.isEmpty && row.shortcut != ">" && row.shortcut != "•"
    let missionCountText :=
      if hasExpandOnly then "" else if hasLiveRatio then row.shortcut else toString row.badge
    let missionPillW : SubPx :=
      if hasExpandOnly then pxToSub 22
      else
        let minW := if hasLiveRatio then 48 else 38
        -- 12px chevron + 4px gap + ~8px/char + 6px slack so ratios like "11/148" never wrap.
        pxToSub (max minW (22 + missionCountText.length * 8))
    let badge : List WidgetNode :=
      if row.badge == 0 && !hasExpandOnly then []
      else if isMission && livePhase.isSome then
        let id := missionDisclosureId row.widgetId
        let countStyle := if hasLiveRatio then { small with color := pal.textSecondary } else small
        [WidgetNode.focusable id <| WidgetNode.box
          (BoxStyle.row (pxToSub 4) |>.withAlign .center |>.withJustify .end_
            |>.withFixedSize missionPillW (pxToSub 26))
          ((if missionCountText.isEmpty then [] else [chromeLabel small.lineHeightSub [overlaySynthRun countStyle missionCountText]]) ++
           [chromeIcon (if expanded then "chevron-down" else "chevron-right") pal.textFaint 12]) (some id)]
      else
        [WidgetNode.rrect
          { BoxStyle.row 0 with
              align := .center, justify := .center, padding := Edges.xy (pxToSub 9 / 2) 0,
              minWidth := pxToSub 16, minHeight := pxToSub 16, maxHeight := pxToSub 16 }
          ((pal.textPrimary &&& 0xFFFFFF00) ||| 0x12)
          (CornerRadii.uniform (pxToSub 8))
          BorderStyle.none
          [chromeLabel small.lineHeightSub [overlaySynthRun small (toString row.badge)]]]
    let shortcut : List WidgetNode :=
      if livePhase.isSome && hovered && (row.kind == "project" || (embedded && row.kind == "folder")) then
        let id := projectNewAgentId row.widgetId
        let plusPillBg : Color :=
          if !plusHovered then 0x00000000
          else if theme.isDark then (pal.textPrimary &&& 0xFFFFFF00) ||| 0x22
          else (pal.textStrong &&& 0xFFFFFF00) ||| 0x1A
        let plusIconCol : Color := if plusHovered then pal.textStrong else pal.textMuted
        [WidgetNode.focusable id <| WidgetNode.box
          (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 26) (pxToSub 26))
          [WidgetNode.rrect
            (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 22) (pxToSub 22))
            plusPillBg (CornerRadii.uniform (pxToSub 5)) BorderStyle.none
            [chromeIcon "plus" plusIconCol 13]] (some id)]
      else if row.shortcut == "•" then
        [WidgetNode.rrect
          (BoxStyle.row 0 |>.withFixedSize (pxToSub 6) (pxToSub 6))
          pal.warning (CornerRadii.uniform (pxToSub 3)) BorderStyle.none []]
      else if row.shortcut.isEmpty || isMission || (frosted && isNavRow && !hovered) then []
      else
        [chromeLabel small.lineHeightSub
          [overlaySynthRun { small with color := pal.textFaint } row.shortcut]]
    let missionTrailReserve : SubPx :=
      if !badge.isEmpty then missionPillW + pxToSub 8
      else if row.shortcut == "•" then pxToSub 14
      else 0
    let pillH : SubPx := if isFooter then pxToSub 32 else pxToSub 30
    let pillR : SubPx := if frosted then (if isNavRow || isFooter then pxToSub 10 else pxToSub 9) else if isFooter then pxToSub 8 else pxToSub 6
    let hoverAlpha : UInt32 := if frosted then (if theme.isDark then 0x10 else 0x0C) else 0x0C
    WidgetNode.focusable row.widgetId <|
      WidgetNode.rrect
        (BoxStyle.row (pxToSub (if frosted && isNavRow then 9 else 8))
          |>.withAlign .center
          |>.withPadding (Edges.trbl 0 padRight 0 padLeft)
          |>.withMargin margin
          |>.withFixedSize innerW pillH)
        (if row.selected && !isFooter then selectedBg
         else if hovered then (pal.textPrimary &&& 0xFFFFFF00) ||| hoverAlpha else 0x00000000)
        (CornerRadii.uniform pillR)
        selectedBorder
        ([lead, if isMission then
            WidgetNode.text
              { (BoxStyle.row 0 |>.withFixedSize (innerW - padLeft - padRight - leadSize - pxToSub 8 - missionTrailReserve) labelStyle.lineHeightSub) with clip := true }
              labelStyle.lineHeightSub [overlaySynthRun labelStyle row.title]
          else chromeLabel labelStyle.lineHeightSub [overlaySynthRun labelStyle row.title] 1]
          ++ badge ++ shortcut)
        (some row.widgetId)

/-- Reference SolidJS sidebar rows for each `ScreenId` when rendering full frames. -/
def referenceSidebarRows (scr : ScreenId) (activeMission : Option String := none)
    (activeProject : String := "") (settingsSection : String := "") : List ChromeSidebarRow :=
  if scr == .settingsGeneral then
    let sec := if settingsSection.isEmpty then "Account" else settingsSection
    [ { widgetId := 101, rowId := "s:back", kind := "nav", title := "Back", status := "muted" }
    , { widgetId := 102, rowId := "s:account", kind := "nav", title := "Account", selected := sec == "Account" }
    , { widgetId := 111, rowId := "s:models", kind := "nav", title := "Models", selected := sec == "Models" }
    , { widgetId := 112, rowId := "s:agents", kind := "nav", title := "Agents", selected := sec == "Agents" }
    , { widgetId := 113, rowId := "s:security", kind := "nav", title := "Security", selected := sec == "Security" }
     , { widgetId := 114, rowId := "s:notifs", kind := "nav", title := "Notifications", selected := sec == "Notifications" }
     , { widgetId := 103, rowId := "nav:settings", kind := "footer", title := "Settings", selected := true }
    ]
  else
    let isNewAgent :=
      match scr with
      | .controlEmpty | .controlPopulated | .searchDialog | .newMissionDialog | .toastNotifications => true
      | _ => false
    let isMachines := scr == .machinesFleet
    let isEmptyProjects := scr == .controlEmpty
    let isExpanded := scr == .missionTranscript || scr == .missionSplitDiff
    let navs : List ChromeSidebarRow :=
      [ { widgetId := 101, rowId := "nav:new", kind := "nav", title := "New Agent", shortcut := "⌘N", selected := isNewAgent }
      , { widgetId := 102, rowId := "nav:inbox", kind := "nav", title := "Inbox", shortcut := "⌘I", badge := if isEmptyProjects then 0 else 92, selected := scr == .inbox }
      , { widgetId := 111, rowId := "nav:cloud", kind := "nav", title := "Cloud agent", shortcut := "⌘2", selected := scr == .cloud }
      , { widgetId := 112, rowId := "nav:machines", kind := "nav", title := "Machines", shortcut := "⌘3", selected := isMachines }
      , { widgetId := 113, rowId := "nav:inference", kind := "nav", title := "Inference", shortcut := "⌘4", selected := scr == .inference }
      , { widgetId := 114, rowId := "nav:resources", kind := "nav", title := "Resources", shortcut := "⌘6", selected := scr == .resources }
      , { widgetId := 108, rowId := "section:projects", kind := "section", title := "Projects" }
      ]
    let tree : List ChromeSidebarRow :=
      if isEmptyProjects then
        [ { widgetId := 104, rowId := "empty:projects", kind := "empty", title := "No projects on the core backend." }
        , { widgetId := 109, rowId := "section:archived", kind := "section", title := "Archived" }
        ]
      else if isExpanded then
        [ { widgetId := 104, rowId := "proj:0", kind := "project", depth := 0, title := "Project 0", selected := activeProject == "Project 0" }
        , { widgetId := 120, rowId := "m:80", kind := "mission", depth := 1, title := "Mission 80 doing some work", status := "completed", selected := activeMission == some "m:80" }
        , { widgetId := 121, rowId := "m:60", kind := "mission", depth := 1, title := "Mission 60 doing some work", status := "completed", selected := activeMission == some "m:60" }
        , { widgetId := 122, rowId := "m:40", kind := "mission", depth := 1, title := "Mission 40 doing some work", status := "completed", selected := activeMission == some "m:40" }
        , { widgetId := 123, rowId := "m:20", kind := "mission", depth := 1, title := "Mission 20 doing some work", status := "completed", selected := activeMission == some "m:20" }
        , { widgetId := 105, rowId := "m:0", kind := "mission", depth := 1, title := "Long mission", status := "running", selected := activeMission.isNone || activeMission == some "m:0" }
        ] ++ (List.range 14).map (fun k =>
          let idx := k + 1
          { widgetId := 130 + idx, rowId := s!"proj:{idx}", kind := "project", depth := 0, title := s!"Project {idx}", selected := activeProject == s!"Project {idx}" })
      else
        (List.range 20).map (fun idx =>
          { widgetId := 130 + idx, rowId := s!"proj:{idx}", kind := "project", depth := 0, title := s!"Project {idx}", selected := activeProject == s!"Project {idx}" })
    navs ++ tree ++ [{ widgetId := 103, rowId := "nav:settings", kind := "footer", title := "Settings" }]

/-- Build the left sidebar (`aside.sidebar`, `--sb-w` wide with a `1 px` right border): an empty
band as tall as the title row, the navigation rows on a `31 px` pitch, the section label and
project tree, and the settings button in a `45 px` footer. -/
def buildSidebarChrome (st : DesktopState) (availH : SubPx) (useReferenceTree : Bool := false) (hoverRow : Option WidgetId := none)
    (width : SubPx := chromeSidebarWidthSub) (embedded := false) (gtkParity := false) (canBack := true) (canForward := false) : WidgetNode :=
  let normHover : Option WidgetId := hoverRow.map fun id =>
    if id ≥ 5000000 then id - 5000000 else if id ≥ 4000000 then id - 4000000 else id
  let theme := st.theme
  let pal := theme.palette
  let frosted := embedded || gtkParity || (pal.sidebar &&& 0xFF) < 255
  let border := theme.borderWidth
  -- When embedded inside GTK's `GtkPaned`, `.orb-paned > separator` already renders the 1px divider;
  -- omit the canvas right border so hybrid mode doesn't paint a 2px double seam.
  let rightBorder := if embedded && !gtkParity then 0 else border
  let innerW := width - rightBorder
  let sidePad : SubPx := pxToSub 6
  let rowW := innerW - sidePad * 2
  let footH := pxToSub 45
  let rowsSource := if embedded then st.sidebarRows else if useReferenceTree then referenceSidebarRows st.screen st.openMission st.draftProject st.settingsSection else st.visibleProjectRows
  let isNav (r : ChromeSidebarRow) : Bool := r.kind == "nav"
  let isFoot (r : ChromeSidebarRow) : Bool := r.kind == "footer"
  let navRows : List WidgetNode :=
    (rowsSource.filter isNav).mapIdx fun i r =>
      let topM :=
        if i == 0 then (if st.screen == .settingsGeneral then pxToSub 4 else 0)
        else if st.screen == .settingsGeneral && i == 1 then pxToSub 10
        else pxToSub 1
      buildSidebarRowWidget theme rowW r (Edges.trbl topM 0 0 0) (hovered := normHover == some r.widgetId) (embedded := embedded) (gtkParity := gtkParity)
  let archived := fun (r : ChromeSidebarRow) => st.liveData && r.archiveOnly
  let archiveRows := rowsSource.filter archived
  let archiveGroup : List ChromeSidebarRow := if embedded || !st.hasLiveConnection then [] else
    [{ widgetId := 730, rowId := "section:archives", kind := "section", title := "Archived" }] ++
    (if st.archivesOpen then archiveRows else [])
  let treeRows : List WidgetNode :=
    (sidebarTreeBranches ((rowsSource.filter fun r => !isNav r && !isFoot r && !archived r) ++ archiveGroup)).map fun (r, last, children, rails) =>
      if r.kind == "empty" then
        let small := Theme.mutedText theme
        let emptyPadLeft := pxToSub 10 + r.depth * pxToSub 16
        let railAnchor : List WidgetNode :=
          if rails.isEmpty then []
          else [.mk none false false
            (BoxStyle.row 0 |>.withFixedSize 0 (pxToSub 16))
            (.treeDecoration false true false rails (if theme.isDark then pal.borderSubtle else 0xC6C5BEFF) 0 0) []]
        WidgetNode.box
          (BoxStyle.row 0
            |>.withAlign .center
            |>.withPadding (Edges.trbl 0 (pxToSub 8) 0 emptyPadLeft)
            |>.withFixedSize rowW (pxToSub 24))
          (railAnchor ++ [chromeLabel small.lineHeightSub [overlaySynthRun small r.title]])
      else
        buildSidebarRowWidget theme rowW { r with selected := r.selected || st.multiRows.contains r.rowId }
          (if r.kind == "section" then Edges.trbl (pxToSub 14) 0 (pxToSub 4) 0
           else Edges.trbl 0 0 (pxToSub 1) 0) (if st.liveData then some st.badgePhase else none) (if r.rowId == "section:archives" then st.archivesOpen
            else if r.kind == "project" then st.expandedProjects.contains (r.rowId.drop 8).toString
            else st.expandedMissions.contains r.rowId) (hovered := normHover == some r.widgetId) (last := last) (children := children) (rails := rails) (embedded := embedded) (gtkParity := gtkParity) (plusHovered := hoverRow == some (projectNewAgentId r.widgetId))
  let footRows : List WidgetNode :=
    (rowsSource.filter isFoot).map fun r => buildSidebarRowWidget theme rowW r (hovered := normHover == some r.widgetId) (embedded := embedded) (gtkParity := gtkParity)
  let rosterH := availH - chromeHeaderHeightSub - footH
  let rosterStyle := BoxStyle.col 0
    |>.withPadding (Edges.trbl 0 sidePad (pxToSub 12) sidePad)
  let roster :=
    WidgetNode.scrollClip (BoxStyle.col 0 |>.withFixedSize innerW rosterH)
      { offsetY := st.rosterTopSub, showScrollbar := st.liveData && !embedded }
      (WidgetNode.box rosterStyle (navRows ++ treeRows)) (some rosterViewportId) (hitTestable := false)
  let searchToolId := if embedded then 118 else sidebarSearchId
  let backToolId := if embedded then 119 else sidebarBackId
  let forwardToolId := if embedded then 120 else sidebarForwardId
  let tool := fun id name color enabled =>
    let isHov := enabled && hoverRow == some id
    let iconColor := if isHov then pal.textPrimary else color
    if frosted then
      let btnBg : Color := if isHov then (pal.textPrimary &&& 0xFFFFFF00) ||| (if theme.isDark then 0x12 else 0x0D) else 0x00000000
      WidgetNode.focusable id <|
        WidgetNode.rrect
          (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 26) (pxToSub 26))
          btnBg (CornerRadii.uniform (pxToSub 7)) BorderStyle.none
          [chromeIcon name iconColor 14] (some id)
    else
      WidgetNode.focusable id (chromeIcon name iconColor 14)
  let headerRow : WidgetNode :=
    if frosted then
      WidgetNode.box (BoxStyle.row (pxToSub 4) |>.withAlign .center
        |>.withPadding (Edges.xy (pxToSub 10) 0) |>.withFixedSize innerW chromeHeaderHeightSub)
        ([tool sidebarToggleId "sidebar" pal.textMuted true] ++
         (if gtkParity then [] else [tool searchToolId "search" pal.textMuted true]) ++
         [WidgetNode.box { BoxStyle.row 0 with grow := 1 } [],
          tool backToolId "back" (if canBack then pal.textMuted else pal.textFaint) canBack,
          tool forwardToolId "forward" (if canForward then pal.textMuted else pal.textFaint) canForward])
    else
      WidgetNode.box (BoxStyle.row 10 |>.withAlign .center
        |>.withPadding (Edges.xy (pxToSub 12) 0) |>.withFixedSize innerW chromeHeaderHeightSub)
        ([if st.liveData then sidebarToggle theme else WidgetNode.focusable sidebarToggleId (chromeIcon "sidebar" (if hoverRow == some sidebarToggleId then pal.textPrimary else pal.textMuted) 14)] ++
         (if gtkParity then [] else [WidgetNode.box (BoxStyle.row 0 |>.withMargin (Edges.trbl 0 0 0 (pxToSub 12))) [tool searchToolId "search" pal.textMuted true]]) ++
         [WidgetNode.box { BoxStyle.row 0 with grow := 1 } [],
          tool backToolId "back" (if canBack then pal.textMuted else pal.textFaint) canBack,
          WidgetNode.box (BoxStyle.row 0 |>.withMargin (Edges.trbl 0 0 0 (pxToSub 12))) [tool forwardToolId "forward" (if canForward then pal.textMuted else pal.textFaint) canForward]])
  WidgetNode.rrect
    (BoxStyle.col 0
      |>.withPadding (Edges.trbl 0 rightBorder 0 0)
      |>.withFixedSize width availH)
    pal.sidebar
    CornerRadii.zero
    (if rightBorder == 0 then BorderStyle.none
     else { widths := Edges.trbl 0 rightBorder 0 0, color := pal.borderSubtle })
    [ headerRow
    , roster
    , WidgetNode.rrect
        (BoxStyle.row 0
          |>.withPadding (Edges.trbl (pxToSub 6 + border) sidePad (pxToSub 6) sidePad)
          |>.withFixedSize innerW footH)
        0x00000000
        CornerRadii.zero
        (if footRows.isEmpty then BorderStyle.none
         else { widths := Edges.trbl border 0 0 0, color := pal.borderSubtle })
        footRows ]

/-- Build the title row (`header.titlebar`, `--tb-h` tall, no border): the screen title, inset by
the `7 px` padding of the `.session-title` button on a mission. -/
def buildHeaderChrome (st : DesktopState) (mainW : SubPx)
    (titleOverrideRuns : List InlineRun := []) : WidgetNode :=
  let theme := st.theme
  let pal := theme.palette
  let titleStyle := chromeTitleStyle theme
  let titleRuns :=
    if titleOverrideRuns.isEmpty then
      [overlaySynthRun titleStyle st.headerTitle]
    else titleOverrideRuns
  let inset : SubPx :=
    match st.screen with
    | .missionTranscript | .missionSplitDiff => pxToSub 7
    | _ => 0
  let rightButtons : List WidgetNode :=
    match st.screen with
    | .missionTranscript | .missionSplitDiff =>
      if st.liveData then
        let panelBtn (id : WidgetId) (icon : String) (active : Bool) : WidgetNode :=
          WidgetNode.focusable id <|
            WidgetNode.rrect
              (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 26) (pxToSub 26))
              (if active then pal.rowActive else 0)
              (CornerRadii.uniform (pxToSub 6))
              BorderStyle.none
              [chromeIcon icon (if active then pal.textPrimary else pal.textSecondary) 14]
              (some id)
        [ WidgetNode.box
            (BoxStyle.row (pxToSub 6) |>.withAlign .center |>.withFixedSize (pxToSub 90) (pxToSub 26))
            [ panelBtn sidePanelDiffId "list" (st.sidePanelOpen && st.sidePanelTab == "diff")
            , panelBtn sidePanelFilesId "file" (st.sidePanelOpen && st.sidePanelTab == "files")
            , panelBtn sidePanelChatId "chat" (st.sidePanelOpen && st.sidePanelTab == "chat")
            ]
        ]
      else
        let mutedSt : TextStyle := { (Theme.mutedText theme) with sizeSub := pxToSub 12, lineHeightSub := pxToSub 16 }
        if st.screen == .missionSplitDiff then
          let fileBtn :=
            WidgetNode.focusable sidePanelFilesId <|
              WidgetNode.rrect
                (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 26) (pxToSub 26))
                pal.rowActive (CornerRadii.uniform (pxToSub 6)) BorderStyle.none
                [chromeIcon "file" pal.textPrimary 14] (some sidePanelFilesId)
          [ WidgetNode.box
              (BoxStyle.row (pxToSub 10) |>.withAlign .center |>.withJustify .end_ |>.withFixedSize (pxToSub 122) (pxToSub 26))
              [ WidgetNode.focusable sidePanelDiffId <|
                  WidgetNode.rrect
                    (BoxStyle.row (pxToSub 5) |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 54) (pxToSub 26))
                    0 (CornerRadii.uniform (pxToSub 13)) (BorderStyle.uniform theme.borderWidth pal.borderSubtle)
                    [chromeIcon "list" pal.textMuted 12, chromeLabel (pxToSub 16) [overlaySynthRun mutedSt "20"]]
                    (some sidePanelDiffId)
              , fileBtn
              , WidgetNode.focusable sidePanelChatId (chromeIcon "chat" pal.textSecondary 14)
              ]
          ]
        else
          let filesActive := st.sidePanelOpen && st.sidePanelTab == "files"
          let chatActive := st.sidePanelOpen && st.sidePanelTab == "chat"
          [ WidgetNode.box
              (BoxStyle.row (pxToSub 14) |>.withAlign .center |>.withFixedSize (pxToSub 122) (pxToSub 26))
              [ WidgetNode.focusable sidePanelDiffId <|
                  WidgetNode.rrect
                    (BoxStyle.row (pxToSub 5) |>.withAlign .center |>.withJustify .center |>.withFixedSize (pxToSub 54) (pxToSub 26))
                    0 (CornerRadii.uniform (pxToSub 13)) (BorderStyle.uniform theme.borderWidth pal.borderSubtle)
                    [chromeIcon "list" pal.textMuted 12, chromeLabel (pxToSub 16) [overlaySynthRun mutedSt "20"]]
                    (some sidePanelDiffId)
              , WidgetNode.focusable sidePanelFilesId (chromeIcon "file" (if filesActive then pal.textPrimary else pal.textSecondary) 14)
              , WidgetNode.focusable sidePanelChatId (chromeIcon "chat" (if chatActive then pal.textPrimary else pal.textSecondary) 14)
              ]
          ]
    | _ => []
  WidgetNode.rrect
    (BoxStyle.row 0
      |>.withAlign .center
      |>.withJustify .spaceBetween
      |>.withPadding (Edges.trbl 0 (pxToSub 10) 0 (pxToSub 14 + inset))
      |>.withFixedSize mainW chromeHeaderHeightSub)
    pal.header
    CornerRadii.zero
    BorderStyle.none
    ([WidgetNode.box { BoxStyle.row (pxToSub 8) with grow := 1, align := .center }
       ((if st.sidebarHidden then [sidebarToggle theme] else []) ++ [chromeLabel titleStyle.lineHeightSub titleRuns] ++
         (if inset > 0 then [chromeIcon "nav:cloud" pal.textMuted 14] else []))] ++ rightButtons)

/-- Build the toast notification stack widget for `st.toasts`. -/
def buildToastStackChrome (theme : Theme) (availW : SubPx) (toasts : List ToastSpec) : List WidgetNode :=
  if toasts.isEmpty then []
  else
    let toastW : SubPx := min (pxToSub 520) (availW - pxToSub 40)
    let items := toasts.map (buildToastWidget theme toastW)
    let stackH : SubPx := toasts.length * pxToSub 66 + pxToSub 8
    [WidgetNode.box
      (BoxStyle.col (pxToSub 8)
        |>.withAlign .end_
        |>.withPadding (Edges.xy (pxToSub 20) (pxToSub 6))
        |>.withFixedSize availW stackH)
      items]

/-- Build the active modal overlay widget (`SearchDialog` or `NewMissionDialog`) when `st.modal != .none`. -/
def buildModalOverlayChrome (theme : Theme) (availW : SubPx) (modal : ActiveModal) : List WidgetNode :=
  match modal with
  | .none => []
  | .searchPalette spec =>
    let cardW : SubPx := min (pxToSub 620) (availW - pxToSub 48)
    let paletteCard := buildSearchDialogWidget theme cardW spec
    [WidgetNode.box
      (BoxStyle.row 0
        |>.withAlign .center
        |>.withJustify .center
        |>.withPadding (Edges.xy (pxToSub 20) (pxToSub 12))
        |>.withFixedSize availW (pxToSub 248)
        |>.withBg 0x00000066)
      [paletteCard]]
  | .newMission dlg titleF repoF modelSel =>
    let fieldW : SubPx := pxToSub 428
    let f1 := buildFieldWidget theme fieldW titleF
    let f2 := buildFieldWidget theme fieldW repoF
    let s1 := buildSelectWidget theme fieldW modelSel
    let dialogNode := buildDialogWidget theme availW (pxToSub 330) dlg [f1, f2, s1]
    [dialogNode]

end OrbDesktop
