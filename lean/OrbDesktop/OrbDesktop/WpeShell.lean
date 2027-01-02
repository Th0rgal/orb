import LeanUI.Defs
import LeanUI.WebView
import LeanUI.WebView.Session
import LeanUI.Runtime
import OrbDesktop.EmbeddedSidebar
import OrbDesktop.WpeSidebar
import OrbDesktop.WpePalette
import OrbDesktop.PageWatchdog
import LeanUI.Kit.ShellController

/-!
# `orb-desktop-native --leanui-wpe` (P3 of docs/ui/leanui-wpe.md)

A LeanUI window with Orb's native sidebar on the left and the web UI on the right. The web UI is
rendered by WPE WebKit in `orb-webview-host` (shell mode: `ORB_UI_ROOT` served on
`tauri://localhost`, the Tauri bridge injected, orb-locald started from `ORB_LOCALD_BIN`). No GTK.

- **Web pane**: every new web frame becomes `Prim.image` slot 0 next to the sidebar, imported as a
  DMA-BUF when the Vulkan device can.
- **Sidebar**: the native `EmbeddedSidebar` renderer, fed with orb-locald's rows through the
  page (`WpeSidebar`), resizable between `160..420` logical px (double-click divider resets to `220`).
- **Input**: pointer, scroll (with Chromium/GTK4 touchpad `1.65x` / wheel `3.5x` scaling and
  supra-linear flick acceleration + momentum stacking), keys, inline rename, context submenus,
  palette clipboard, and IME go to the sidebar or to the web view.
- **Idle**: the window sleeps on the compositor and on the host's socket, so an idle page costs
  nothing; it only animates while a sidebar row shows a running spinner or coasts.
-/
namespace OrbDesktop.WpeShell

open LeanUI
open LeanUI.Runtime

/-- Default, minimum, and maximum sidebar width in logical pixels, plus divider grab half-width. -/
def sidebarDefaultW : Nat := 220
abbrev sidebarLogicalW : Nat := sidebarDefaultW
def sidebarMinW : Nat := 160
def sidebarMaxW : Nat := 420
def sidebarResizeBandPx : Nat := 4

/-- An open right-click context menu (with optional secondary `Move to ▸` and tertiary project submenus) in logical pixels. -/
structure ContextMenu where
  x : Int
  y : Int
  items : Array WpeSidebar.ContextMenuItem
  hovered : Option Nat := none
  subOpen : Option Nat := none
  subHovered : Option Nat := none
  sub2Open : Option Nat := none
  sub2Hovered : Option Nat := none
  inSub : Bool := false
  inSub2 : Bool := false
  deriving Inhabited

/-- Active inline row rename editor positioned directly over a sidebar row's label. -/
structure InlineRenameState where
  rowIdx : Nat
  mode : String      -- "mission" | "rename" | "rename-file"
  id : String
  original : String
  text : String
  cursor : Nat
  selectAll : Bool := true
  preedit : String := ""
  imeCaret : ImeCaret := {}
  boxRect : Rect     -- logical px rect inside the sidebar
  deriving Repr, BEq, Inhabited

/-- Logical dimensions of the context menu and secondary submenu panels. -/
private def menuLogicalW : Int := 188
private def subMenuLogicalW : Int := 204
private def menuPadY : Int := 4
private def menuRowH : Int := 28
private def menuSepH : Int := 9

private def itemsHeight (items : Array WpeSidebar.ContextMenuItem) : Int :=
  items.foldl (fun acc it => acc + (if it.isSeparator then menuSepH else menuRowH)) (menuPadY * 2)

private def itemOffsetY (items : Array WpeSidebar.ContextMenuItem) (targetIdx : Nat) : Int := Id.run do
  let mut y : Int := menuPadY
  for i in [:min targetIdx items.size] do
    if let some it := items[i]? then
      y := y + (if it.isSeparator then menuSepH else menuRowH)
  return y

/-- Clamped primary menu rectangle in logical pixels inside `(winW, winH)`. -/
def menuRect (m : ContextMenu) (winW winH : Int) : Rect :=
  let mh := itemsHeight m.items
  let mx := max 4 (min m.x (winW - menuLogicalW - 4))
  let my := max 4 (min m.y (winH - mh - 4))
  ⟨mx, my, menuLogicalW, mh⟩

/-- Clamped secondary submenu rectangle adjacent to the primary menu when `m.subOpen` is active. -/
def subMenuRect (m : ContextMenu) (winW winH : Int) : Option Rect := do
  let pIdx ← m.subOpen
  let parent ← m.items[pIdx]?
  if parent.submenu.isEmpty then none else
  let r := menuRect m winW winH
  let sh := itemsHeight parent.submenu
  let sx := if r.right + 2 + subMenuLogicalW ≤ winW - 4 then r.right + 2 else max 4 (r.x - subMenuLogicalW - 2)
  let sy := max 4 (min (r.y + itemOffsetY m.items pIdx - menuPadY) (winH - sh - 4))
  some ⟨sx, sy, subMenuLogicalW, sh⟩

/-- Clamped tertiary submenu rectangle adjacent to the secondary submenu when `m.sub2Open` is active. -/
def sub2MenuRect (m : ContextMenu) (winW winH : Int) : Option Rect := do
  let pIdx ← m.subOpen
  let parent ← m.items[pIdx]?
  let sIdx ← m.sub2Open
  let subParent ← parent.submenu[sIdx]?
  if subParent.submenu.isEmpty then none else
  let sr ← subMenuRect m winW winH
  let mr := menuRect m winW winH
  let sh := itemsHeight subParent.submenu
  let preferRight := sr.x ≥ mr.x
  let rightX := sr.right + 2
  let leftX := sr.x - subMenuLogicalW - 2
  let sx :=
    if preferRight then
      if rightX + subMenuLogicalW ≤ winW - 4 then rightX else max 4 leftX
    else
      if leftX ≥ 4 then leftX else min (winW - subMenuLogicalW - 4) rightX
  let sy := max 4 (min (sr.y + itemOffsetY parent.submenu sIdx - menuPadY) (winH - sh - 4))
  some ⟨sx, sy, subMenuLogicalW, sh⟩

private def panelHitAt (r : Rect) (items : Array WpeSidebar.ContextMenuItem) (lx ly : Int) : Option Nat := Id.run do
  if !r.contains lx ly then return none
  let relY := ly - (r.y + menuPadY)
  if relY < 0 then return none
  let mut cur : Int := 0
  for i in [:items.size] do
    if let some it := items[i]? then
      let ih : Int := if it.isSeparator then menuSepH else menuRowH
      if relY < cur + ih then
        return if it.isSeparator then none else some i
      cur := cur + ih
  return none

/-- Index of the primary context-menu item at logical `(lx, ly)`, if any (ignoring separators). -/
def menuHitAt (m : ContextMenu) (winW winH lx ly : Int) : Option Nat :=
  panelHitAt (menuRect m winW winH) m.items lx ly

/-- Index of the secondary submenu item at logical `(lx, ly)`, if any. -/
def subMenuHitAt (m : ContextMenu) (winW winH lx ly : Int) : Option Nat := do
  let pIdx ← m.subOpen
  let parent ← m.items[pIdx]?
  let sr ← subMenuRect m winW winH
  panelHitAt sr parent.submenu lx ly

/-- Index of the tertiary submenu item at logical `(lx, ly)`, if any. -/
def sub2MenuHitAt (m : ContextMenu) (winW winH lx ly : Int) : Option Nat := do
  let pIdx ← m.subOpen
  let parent ← m.items[pIdx]?
  let sIdx ← m.sub2Open
  let subParent ← parent.submenu[sIdx]?
  let s2r ← sub2MenuRect m winW winH
  panelHitAt s2r subParent.submenu lx ly

private def firstSelectableIdx (items : Array WpeSidebar.ContextMenuItem) : Option Nat :=
  items.findIdx? (!·.isSeparator)

private def lastSelectableIdx (items : Array WpeSidebar.ContextMenuItem) : Option Nat := Id.run do
  let mut res : Option Nat := none
  for i in [:items.size] do
    if let some it := items[i]? then
      if !it.isSeparator then res := some i
  return res

private def stepSelectableIdx (items : Array WpeSidebar.ContextMenuItem) (cur : Option Nat) (up : Bool) : Option Nat := Id.run do
  let valid := (List.range items.size).filter fun i => match items[i]? with | some it => !it.isSeparator | none => false
  if valid.isEmpty then return none
  let vArr := valid.toArray
  match cur.bind (fun c => vArr.findIdx? (· == c)) with
  | none => return if up then vArr[vArr.size - 1]? else vArr[0]?
  | some pos =>
    let nextPos := (pos + (if up then vArr.size - 1 else 1)) % vArr.size
    return vArr[nextPos]?

/-- Pure keyboard navigation step on an open `ContextMenu` (up to 3 cascading levels).
    Returns `(nextMenu?, itemToActivate?)`. -/
def stepContextMenuKey (cm : ContextMenu) (sym : UInt32) : Option ContextMenu × Option WpeSidebar.ContextMenuItem :=
  if sym == 0xff1b then (none, none)  -- Escape
  else if sym == 0xff51 then  -- Left: exit deepest open submenu
    if cm.inSub2 || cm.sub2Open.isSome then
      (some { cm with subHovered := cm.subHovered.orElse (fun _ => cm.sub2Open), sub2Open := none, sub2Hovered := none, inSub := true, inSub2 := false }, none)
    else if cm.inSub || cm.subOpen.isSome then
      (some { cm with hovered := cm.hovered.orElse (fun _ => cm.subOpen), subOpen := none, subHovered := none, sub2Open := none, sub2Hovered := none, inSub := false, inSub2 := false }, none)
    else (some cm, none)
  else if sym == 0xff53 then  -- Right: enter child submenu
    if cm.inSub && !cm.inSub2 then
      match cm.subOpen.bind (cm.items[·]?) |>.bind (fun p => cm.subHovered.bind (p.submenu[·]?)) with
      | some subIt =>
        if !subIt.submenu.isEmpty then
          (some { cm with sub2Open := cm.subHovered, inSub2 := true, sub2Hovered := firstSelectableIdx subIt.submenu }, none)
        else (some cm, none)
      | none => (some cm, none)
    else if !cm.inSub then
      match cm.hovered.bind (cm.items[·]?) with
      | some it =>
        if !it.submenu.isEmpty then
          (some { cm with subOpen := cm.hovered, inSub := true, inSub2 := false, subHovered := firstSelectableIdx it.submenu, sub2Open := none, sub2Hovered := none }, none)
        else (some cm, none)
      | none => (some cm, none)
    else (some cm, none)
  else if sym == 0xff52 || sym == 0xff97 || sym == 0xff54 || sym == 0xff99 then  -- Up / Down
    let up := sym == 0xff52 || sym == 0xff97
    if cm.inSub2 then
      match cm.subOpen.bind (cm.items[·]?) |>.bind (fun p => cm.sub2Open.bind (p.submenu[·]?)) with
      | some subParent => (some { cm with sub2Hovered := stepSelectableIdx subParent.submenu cm.sub2Hovered up }, none)
      | none => (some { cm with inSub2 := false }, none)
    else if cm.inSub then
      match cm.subOpen.bind (cm.items[·]?) with
      | some parent =>
        let nextSubHov := stepSelectableIdx parent.submenu cm.subHovered up
        let nextSub2 := nextSubHov.filter fun idx => match parent.submenu[idx]? with | some it => !it.submenu.isEmpty && cm.sub2Open.isSome | none => false
        (some { cm with subHovered := nextSubHov, sub2Open := nextSub2, sub2Hovered := none }, none)
      | none => (some { cm with inSub := false }, none)
    else
      let nextHov := stepSelectableIdx cm.items cm.hovered up
      let nextSub := nextHov.filter fun idx => match cm.items[idx]? with | some it => !it.submenu.isEmpty && cm.subOpen.isSome | none => false
      (some { cm with hovered := nextHov, subOpen := nextSub, subHovered := none, sub2Open := none, sub2Hovered := none }, none)
  else if sym == 0xff50 || sym == 0xff57 then  -- Home / End
    let pick := if sym == 0xff50 then firstSelectableIdx else lastSelectableIdx
    if cm.inSub2 then
      match cm.subOpen.bind (cm.items[·]?) |>.bind (fun p => cm.sub2Open.bind (p.submenu[·]?)) with
      | some subParent => (some { cm with sub2Hovered := pick subParent.submenu }, none)
      | none => (some cm, none)
    else if cm.inSub then
      match cm.subOpen.bind (cm.items[·]?) with
      | some parent => (some { cm with subHovered := pick parent.submenu, sub2Open := none, sub2Hovered := none }, none)
      | none => (some cm, none)
    else
      let nextHov := pick cm.items
      (some { cm with hovered := nextHov, subOpen := none, subHovered := none, sub2Open := none, sub2Hovered := none }, none)
  else if sym == 0xff0d || sym == 0xff8d then  -- Return / KP_Enter
    if cm.inSub2 then
      match cm.subOpen.bind (cm.items[·]?) |>.bind (fun p => cm.sub2Open.bind (p.submenu[·]?)) |>.bind (fun sp => cm.sub2Hovered.bind (sp.submenu[·]?)) with
      | some leaf => if leaf.isSeparator then (some cm, none) else (none, some leaf)
      | none => (some cm, none)
    else if cm.inSub then
      match cm.subOpen.bind (cm.items[·]?) |>.bind (fun p => cm.subHovered.bind (p.submenu[·]?)) with
      | some subIt =>
        if subIt.isSeparator then (some cm, none)
        else if !subIt.submenu.isEmpty then
          (some { cm with sub2Open := cm.subHovered, inSub2 := true, sub2Hovered := firstSelectableIdx subIt.submenu }, none)
        else (none, some subIt)
      | none => (some cm, none)
    else
      match cm.hovered.bind (cm.items[·]?) with
      | some it =>
        if it.isSeparator then (some cm, none)
        else if !it.submenu.isEmpty then
          (some { cm with subOpen := cm.hovered, inSub := true, inSub2 := false, subHovered := firstSelectableIdx it.submenu, sub2Open := none, sub2Hovered := none }, none)
        else (none, some it)
      | none => (some cm, none)
  else (some cm, none)

structure App where
  wv : WebView.Handle
  image : Option RasterImage := none
  gen : Nat := 0
  /-- Raw input, routed to the sidebar or the web view in `pollFrame`. -/
  pending : Array Event := #[]
  /-- Device size and scale the web view was last given. -/
  sentSize : Nat × Nat × Nat := (0, 0, 0)
  sentRepaintSuspended : Bool := false
  /-- `framesRendered` when `image` was taken: the next frame is taken only once this one was
      rendered, so frames the window never shows are not imported. -/
  takenAt : Nat := 0
  /-- Host id of `image` when it is a DMA-BUF. -/
  imageId : Option UInt32 := none
  /-- Replaced DMA-BUFs and the `framesRendered` at replacement: frames in flight may still
      sample them, so they go back to the host (`WebView.releaseFrame`) two frames later. -/
  retiring : Array (UInt32 × Nat) := #[]
  sidebar : IO.Ref WpeSidebar.Model
  sidebarCache : IO.Ref EmbeddedSidebarCache
  /-- The Search / Quick-Jump palette (its hit regions come from `view`, hence a reference). -/
  palette : IO.Ref WpePalette.Model
  /-- Mirrors the palette for the pure callbacks: while open it owns text input (its search field,
      logical pixels), so typed text and IME commits reach it. -/
  paletteCaret : Option Rect := none
  /-- Hit region pressed on the sidebar, activated if released on the same region. -/
  pressedHit : Option Nat := none
  /-- The pane that got the button press (`true`: the sidebar) keeps the pointer until release,
      as a toolkit's implicit grab: a drag from the page into the sidebar still ends in the page. -/
  grab : Option Bool := none
  /-- Pointer position in device pixels. -/
  pointer : Int × Int := (0, 0)
  /-- The pointer is over the window (between a motion and `wl_pointer.leave`). -/
  pointerInside : Bool := false
  /-- The page moved under a still pointer (scroll, momentum, resize): WebKit keeps `:hover` on
      the element that was under it until the pointer moves, so the frame replays the position. -/
  hoverStale : Bool := false
  canBack : Bool := false
  canForward : Bool := false
  /-- The page's sidebar listener is installed. -/
  listening : Bool := false
  systemTheme : Option String := none
  /-- A sidebar row shows a running spinner, so the window animates. -/
  running : Bool := false
  /-- Modifiers held now (LeanUI bits), so pointer events carry Shift/Ctrl/Alt/Super too. -/
  mods : UInt32 := 0
  /-- Buttons held now: the grab lasts until the last one is released. -/
  buttons : List Nat := []
  /-- The page's cursor (a CSS keyword), shown over the web pane. -/
  cursor : String := "default"
  /-- Caret of the page's focused editable element (web-pane logical px), while it has one: the
      runtime then enables text-input-v3 and IME batches go to the page. -/
  imeCaret : Option Rect := none
  /-- The page's focus-in count: a new field is a new IME session (`imeSessionKey`), so the runtime
      cycles text-input-v3 even when two fields swap focus within one poll. -/
  imeSession : Nat := 0
  /-- A drag on the sidebar's title area or the page's (`window_drag`) moves the window. -/
  moveWindow : Bool := false
  /-- Mirrors the sidebar's visibility for the pure callbacks (the model lives in an `IO.Ref`). -/
  sidebarVisible : Bool := true
  /-- Resizable sidebar width in logical pixels (`160..420`, default `220`). -/
  sidebarWidth : Nat := sidebarDefaultW
  /-- Active pointer drag on the sidebar's right border (`±4` logical px). -/
  resizingSidebar : Bool := false
  /-- Timestamp (ms) of the last primary press on the sidebar divider (double-click resets to `220`). -/
  lastDividerClickMs : Nat := 0
  /-- Cursor shape (`wp_cursor_shape_device_v1`) over the native sidebar or palette (`none` over the web pane). -/
  chromeCursor : Option UInt32 := none
  /-- Fractional scroll remainder for the native sidebar (in `1/64` logical px) and kinetic inertia state. -/
  sbScrollRem : Int := 0
  sbVel : Float := 0.0
  sbPrevVel : Float := 0.0
  sbPrevMs : Nat := 0
  sbLastMs : Nat := 0
  sbCoasting : Bool := false
  /-- Currently hovered sidebar hit id (for row/button hover highlights & hover `+` icon). -/
  sidebarHover : Option Nat := none
  /-- Last rendered spinner phase (0..55 in steps of 5, ~12 fps) so running icons animate smoothly. -/
  lastSpinnerPhase : Nat := 0
  /-- Open right-click context menu over a sidebar row or web pane. -/
  contextMenu : Option ContextMenu := none
  /-- Active inline row rename box over a sidebar row. -/
  inlineRename : Option InlineRenameState := none
  /-- Keysyms whose press was committed as non-ASCII UTF-8 via `.imeCommit`, so release is suppressed too. -/
  textCommittedSyms : List UInt32 := []
  /-- Single-owner fallback clipboard buffer for native palette & inline rename (`wl-copy`/`wl-paste` backed). -/
  clipText : String := ""
  /-- Unconfirmed mission selection `(kind, target, lastSentMs, retries)` replayed across page load / slow hydration. -/
  pendingSelect : Option (String × String × Option String × Nat × Nat) := none
  /-- Pings the page while the window is in use; `hung` shows the Restart notice (`PageWatchdog`). -/
  watchdog : PageWatchdog.Model := {}
  /-- When `true`, `--demo` / `ORB_DEMO` is active: skip `orb-locald` / native sidebar bridge calls. -/
  demoMode : Bool := false
  /-- Wave R2 shell router: monotonic clock plus palette / context-menu / modal focus trap. -/
  shellCtrl : LeanUI.Kit.ShellController.ShellControllerState := {}

open LeanUI.Kit.ShellController

/-- Live overlay flags, keeping the monotonic clock and `swallowNextPointerUp`. -/
private def App.routableShell (app : App) (paletteOpen : Bool) : ShellControllerState :=
  { app.shellCtrl with
    modalOpen := app.inlineRename.isSome
    paletteOpen
    contextMenuOpen := app.contextMenu.isSome
    activeDividerDrag := app.resizingSidebar }

/-- A press that closes the context menu (outside click or item activation) must swallow the
matching pointer-up. Project while the menu is still open so `routePointerDown` arms the flag. -/
private def App.armMenuDismiss (app : App) : App :=
  let (s, _) := (app.routableShell false).routePointerDown false false
  { app with shellCtrl := s }

/-- Advance the shell clock. `IO.monoMsNow` may go backwards; the stored clock never does. -/
private def stepMono (app : App) : IO (App × Nat) := do
  let raw ← IO.monoMsNow
  let (s, now) := app.shellCtrl.stepClock raw
  return ({ app with shellCtrl := s }, now)

private def normalizeDemoPreset (raw : String) : Option String :=
  match raw.trimAscii.toString.toLower with
  | "1" | "true" | "showcase" => some "showcase"
  | "stress" => some "stress"
  | _ => none

private def isDemoValueToken (raw : String) : Bool :=
  match raw.trimAscii.toString.toLower with
  | "1" | "true" | "showcase" | "stress" | "0" | "false" => true
  | _ => false

/-- Parse `--demo`, `--demo=<preset>`, `--demo <preset>`, and `ORB_DEMO` into a normalized
    demo preset (`"showcase"` or `"stress"`), or `none` when demo mode is disabled. -/
def parseDemoPreset (args : List String) (envDemo? : Option String) : Option String :=
  let rec loop (rem : List String) (cli : Option (Option String)) : Option String :=
    match rem with
    | [] =>
      match cli with
      | some v => v
      | none => envDemo?.bind normalizeDemoPreset
    | ["--demo"] =>
      loop [] (some (some "showcase"))
    | "--demo" :: next :: rest' =>
      if !next.startsWith "-" && isDemoValueToken next then
        loop rest' (some (normalizeDemoPreset next))
      else
        loop (next :: rest') (some (some "showcase"))
    | arg :: rest =>
      if arg.startsWith "--demo=" then
        loop rest (some (normalizeDemoPreset (arg.drop 7).toString))
      else
        loop rest cli
  termination_by rem.length
  loop args none

/-- Remove `--demo`, `--demo=<preset>`, and `--demo <preset>` from `args` so unknown flags are
    not passed to `Runtime.parseRuntimeArgs`. -/
def stripDemoArgs (args : List String) : List String :=
  let rec loop (rem acc : List String) : List String :=
    match rem with
    | [] => acc.reverse
    | ["--demo"] => acc.reverse
    | "--demo" :: next :: rest' =>
      if !next.startsWith "-" && isDemoValueToken next then
        loop rest' acc
      else
        loop (next :: rest') acc
    | arg :: rest =>
      if arg.startsWith "--demo=" then
        loop rest acc
      else
        loop rest (arg :: acc)
  termination_by rem.length
  loop args []

/-- Append `demo=1&preset=<preset>` to `baseUrl` when `demoPreset?` is `some preset`,
    preserving existing `?` query parameters (using `&`) and any `#fragment`. -/
def appendDemoQuery (baseUrl : String) (demoPreset? : Option String) : String :=
  match demoPreset? with
  | none => baseUrl
  | some preset =>
    let (beforeHash, hashSuffix) :=
      match baseUrl.splitOn "#" with
      | [] => (baseUrl, "")
      | [head] => (head, "")
      | head :: tail => (head, "#" ++ String.intercalate "#" tail)
    let sep := if beforeHash.contains '?' then "&" else "?"
    s!"{beforeHash}{sep}demo=1&preset={preset}{hashSuffix}"

/-- A CSS cursor keyword as a Wayland `wp_cursor_shape_device_v1` shape. -/
def cursorShapeOf (css : String) : UInt32 :=
  match css with
  | "default" | "auto" => 1 | "context-menu" => 2 | "help" => 3 | "pointer" => 4 | "progress" => 5
  | "wait" => 6 | "cell" => 7 | "crosshair" => 8 | "text" => 9 | "vertical-text" => 10 | "alias" => 11
  | "copy" => 12 | "move" => 13 | "no-drop" => 14 | "not-allowed" => 15 | "grab" => 16 | "grabbing" => 17
  | "e-resize" => 18 | "n-resize" => 19 | "ne-resize" => 20 | "nw-resize" => 21 | "s-resize" => 22
  | "se-resize" => 23 | "sw-resize" => 24 | "w-resize" => 25 | "ew-resize" => 26 | "ns-resize" => 27
  | "nesw-resize" => 28 | "nwse-resize" => 29 | "col-resize" => 30 | "row-resize" => 31
  | "all-scroll" => 32 | "zoom-in" => 33 | "zoom-out" => 34
  | _ => 1

/-- LeanUI modifiers (shift 1, ctrl 2, alt 4, logo 8) as WPE's (ctrl 1, shift 2, alt 4, meta 8). -/
def wpeMods (m : UInt32) : UInt32 :=
  (if m &&& 1 != 0 then 2 else 0) ||| (if m &&& 2 != 0 then 1 else 0) ||| (m &&& 0xC)

/-- The modifier bit of a modifier keysym (Shift, Control, Alt, Super; left or right), else 0. -/
def modifierBit (sym : UInt32) : UInt32 :=
  if sym == 0xffe1 || sym == 0xffe2 then 1 else if sym == 0xffe3 || sym == 0xffe4 then 2
  else if sym == 0xffe9 || sym == 0xffea then 4 else if sym == 0xffeb || sym == 0xffec then 8 else 0

/-- Held modifiers after a key event: a modifier key sets or clears its bit (its own press arrives
    before the compositor's modifier update); any other press reports the effective modifiers. -/
def nextMods (held sym mods : UInt32) (st : KeyState) : UInt32 :=
  let bit := modifierBit sym
  if bit != 0 then (if st == .released then held &&& ~~~bit else held ||| bit)
  else if st == .released then held else mods

/-- Logical SubPx (1/64 px) to device pixels at `scale120`. -/
@[inline] def subToDevice (scale120 : Nat) (v : Int) : Int :=
  WebView.HybridInputSession.roundSubToDev scale120 v

/-- Device width of the sidebar (0 when hidden). -/
def sidebarDevW (scale120 : Nat) (visible : Bool) (logicalW : Nat := sidebarDefaultW) : Nat :=
  if visible then logicalW * scale120 / 120 else 0

/-- Whether device X coordinate `dx` is within `±4` logical px of the visible sidebar's right border. -/
def nearSidebarDivider (visible : Bool) (logicalW sc : Nat) (dx : Int) : Bool :=
  if !visible then false
  else
    let lx : Int := dx * 120 / max 1 (sc : Int)
    (lx - (logicalW : Int)).natAbs ≤ sidebarResizeBandPx

/-- Cursor shape (`wp_cursor_shape_device_v1`) over the native palette, divider, or sidebar at
    `(dx, dy)` in device pixels; `none` when the pointer is over the web pane. -/
def chromeCursorAt (pal : WpePalette.Model) (sb : WpeSidebar.Model) (sc : Nat)
    (canBack canForward : Bool) (grab : Option Bool) (dx dy : Int)
    (sidebarW : Nat := sidebarDefaultW) (resizing : Bool := false) : Option UInt32 :=
  if resizing then some 26
  else if pal.isOpen then
    if pal.hits.any (fun (_, r) => r.contains dx dy) then some 4
    else match pal.card with
      | some c =>
        let inputH : Int := 44 * (sc : Int) / 120
        if dx ≥ c.x && dx < c.x + c.w && dy ≥ c.y && dy < c.y + inputH then some 9 else some 1
      | none => some 1
  else if grab != some false && nearSidebarDivider sb.visible sidebarW sc dx then
    some 26  -- ew-resize
  else
    let sbWi : Int := sidebarDevW sc sb.visible sidebarW
    if grab != some false && dx < sbWi then
      let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
      match (WpeSidebar.hitAt sb lx ly).bind (WpeSidebar.actionFor sb · canBack canForward) with
      | some _ => some 4
      | none => some 1
    else
      none

/-- Compute the logical-pixel inline rename editor rectangle over row `rowIdx` in the sidebar. -/
def inlineRenameRect (m : WpeSidebar.Model) (sidebarW rowIdx : Nat) (mode : String) : Rect :=
  let depth : Nat :=
    match (m.lines.splitOn "\n")[rowIdx]? with
    | some ln => (ln.splitOn "\t")[4]?.bind String.toNat? |>.getD 0
    | none => 0
  let leadPad : Int := 10 + (depth : Int) * 16 + (if mode == "mission" then 18 else 16) + 2
  match m.hits.find? (·.1 == 1000 + rowIdx) with
  | some (_, rr) =>
    let x0 := rr.x + leadPad
    ⟨x0, rr.y + 3, max 64 (rr.right - x0 - 4), 24⟩
  | none =>
    ⟨6 + leadPad, 35 + (rowIdx : Int) * 31 + 3, max 64 ((sidebarW : Int) - 12 - leadPad), 24⟩

private def InlineRenameState.withPreedit (ir : InlineRenameState) (text : String) (cb ce : Int) : InlineRenameState :=
  { ir with preedit := text, imeCaret := ImeCaret.fromBytes text cb ce }

private def InlineRenameState.preeditOffset (ir : InlineRenameState) : Nat :=
  ir.imeCaret.offset ir.preedit

private def InlineRenameState.caretPos (ir : InlineRenameState) : Nat :=
  (if ir.selectAll then 0 else min ir.cursor ir.text.length) + ir.preeditOffset

/-- Use the same independently shaped prefix, composition and suffix on both
    paint and hit-test paths. Preedit replaces a selection only on commit. -/
private def InlineRenameState.editorRuns (ir : InlineRenameState) (theme : Theme) : List InlineRun :=
  let style := chromeText theme theme.palette.textPrimary
  let synth := LeanUI.Widgets.overlaySynthRun
  let cs := ir.text.toList
  let cur := min ir.cursor cs.length
  let before := if ir.selectAll then (if ir.preedit.isEmpty then ir.text else "") else String.ofList (cs.take cur)
  let after := if ir.selectAll then "" else String.ofList (cs.drop cur)
  let pre := ir.preedit.toList
  let composition := [String.ofList (pre.take ir.preeditOffset), String.ofList (pre.drop ir.preeditOffset)]
  LeanUI.Widgets.buildComposerEditorRuns (
    (if before.isEmpty then [] else [synth style before]) ++
    ((composition.filter (!·.isEmpty)).map (synth { style with color := theme.palette.accent, underline := true })) ++
    (if after.isEmpty then [] else [synth style after]))

private def InlineRenameState.clickAtPx (ir : InlineRenameState) (runs : List InlineRun)
    (relXSub : Int) : InlineRenameState := Id.run do
  if ir.selectAll && !ir.preedit.isEmpty then return ir
  let lines := (wrapInlineRuns (pxToSub 100000) (pxToSub 18) runs).1
  let rows := editorRows lines (ir.text.length + ir.preedit.length)
  let buf : LeanUI.Widgets.ComposerBuffer := { text := ir.text, cursorOffset := ir.cursor, imePreeditText := ir.preedit }
  let x := relXSub - pxToSub (if ir.selectAll then 8 else 6)
  let caret := if ir.imeCaret.hidden then none else rows.head?.bind fun row => row.stops.find? (·.1 == ir.caretPos)
  let x := match caret with
    | some (_, cx) => if !ir.selectAll && x > cx then max (Int.ofNat cx) (x - pxToSub 2) else x
    | none => x
  return { ir with selectAll := false, cursor := buf.displayToCommittedScalar (hitTestEditorRows rows x 0) }

/-- Insert printable text into an `InlineRenameState` at `ir.cursor` (or replacing all if `selectAll`). -/
def inlineInsert (ir : InlineRenameState) (raw : String) : InlineRenameState :=
  let cleanChars := raw.toList.filter fun c => c.toNat ≥ 0x20 && c.toNat != 0x7f && c != '\t' && c != '\n' && c != '\r'
  let ir := ir.withPreedit "" 0 0
  if cleanChars.isEmpty then ir
  else if ir.selectAll then
    let capped := cleanChars.take 200
    { ir with text := String.ofList capped, cursor := capped.length, selectAll := false }
  else
    let chars := ir.text.toList
    let pos := min ir.cursor chars.length
    let combined := (chars.take pos ++ cleanChars ++ chars.drop pos).take 200
    let nextCur := min combined.length (pos + cleanChars.length)
    { ir with text := String.ofList combined, cursor := nextCur, selectAll := false }

private def InlineRenameState.applyIme (ir : InlineRenameState) (before after : Nat)
    (commit pre : String) (cb ce : Int) : InlineRenameState :=
  let base := if ir.selectAll || before + after == 0 then ir else
    let edited := deleteImeSurrounding ir.text ir.cursor before after
    { ir with text := edited.text, cursor := edited.cursorOffset }
  (if commit.isEmpty then base else inlineInsert base commit).withPreedit pre cb ce

/-- Outcome of a key press inside the inline row rename editor. -/
inductive InlineKeyAction where
  | edit (next : InlineRenameState)
  | commit
  | cancel
  | copy (text : String) (next : InlineRenameState)
  | paste

/-- Pure key handler for `InlineRenameState`. -/
def inlineOnKey (ir : InlineRenameState) (sym mods : UInt32) : InlineKeyAction := Id.run do
  let shift := mods &&& 1 != 0
  let primary := (mods &&& 2 != 0 || mods &&& 8 != 0) && mods &&& 4 == 0
  let exclusivePrimary := primary && !shift
  let lower := if 0x41 ≤ sym && sym ≤ 0x5a then sym + 0x20 else sym
  let chars := ir.text.toList
  let len := chars.length
  let cur := min ir.cursor len
  if !ir.preedit.isEmpty && (sym == 0xff1b || sym == 0xff08) then
    return .edit (ir.withPreedit "" 0 0)
  if sym == 0xff1b then return .cancel
  if sym == 0xff0d || sym == 0xff8d then return .commit
  if exclusivePrimary && lower == 0x61 then
    return .edit { ir with selectAll := !ir.text.isEmpty, cursor := len }
  if exclusivePrimary && lower == 0x63 then
    return if ir.text.isEmpty then .edit ir else .copy ir.text ir
  if exclusivePrimary && lower == 0x78 then
    return if ir.text.isEmpty then .edit ir else .copy ir.text { ir with text := "", cursor := 0, selectAll := false }
  if exclusivePrimary && lower == 0x76 then
    return .paste
  if sym == 0xff08 || (exclusivePrimary && lower == 0x75) then  -- BackSpace / Ctrl+U
    if ir.selectAll || primary then return .edit { ir with text := "", cursor := 0, selectAll := false }
    if cur == 0 then return .edit { ir with selectAll := false }
    let next := chars.take (cur - 1) ++ chars.drop cur
    return .edit { ir with text := String.ofList next, cursor := cur - 1, selectAll := false }
  if sym == 0xffff then  -- Delete
    if ir.selectAll then return .edit { ir with text := "", cursor := 0, selectAll := false }
    if cur ≥ len then return .edit ir
    let next := chars.take cur ++ chars.drop (cur + 1)
    return .edit { ir with text := String.ofList next, cursor := cur, selectAll := false }
  if sym == 0xff51 then  -- Left
    return .edit (if ir.selectAll then { ir with selectAll := false, cursor := 0 }
                  else { ir with selectAll := false, cursor := cur - 1 })
  if sym == 0xff53 then  -- Right
    return .edit (if ir.selectAll then { ir with selectAll := false, cursor := len }
                  else { ir with selectAll := false, cursor := min len (cur + 1) })
  if sym == 0xff50 then return .edit { ir with selectAll := false, cursor := 0 }    -- Home
  if sym == 0xff57 then return .edit { ir with selectAll := false, cursor := len }  -- End
  return .edit ir

/-- Supra-linear flick acceleration curve matching `host_input.c` (`estimate_fling_vel`). -/
private def accelerateFlickVel (v : Float) : Float :=
  let speed := Float.abs v
  let boosted :=
    if speed > 0.55 then
      let t := (speed - 0.55) / 1.8
      let gain := 1.0 + 0.42 * (if t < 2.4 then t else 2.4)
      v * gain
    else v
  max (-24.0) (min 24.0 boosted)

def onEvent (_rt : RuntimeState App) (app : App) (ev : Event) : App × Damage :=
  match ev with
  | .pointerMove .. | .pointerButton .. | .scroll .. | .scrollStop _ | .key .. | .modifiers _
  | .windowFocus _ | .imeBatch .. | .preedit .. | .pointerLeave | .text _ =>
    ({ app with pending := app.pending.push ev }, none)
  | _ => (app, none)

private def full (rt : RuntimeState App) : Damage :=
  some ⟨0, 0, (rt.vulkan.width : Int), (rt.vulkan.height : Int)⟩

/-- Runs a page script asynchronously without blocking the native Wayland/Vulkan loop on WebKit. -/
private def runJs (wv : WebView.Handle) (js : String) : IO Unit :=
  WebView.execJS wv js

/-- The page watchdog's Restart: relaunch this binary with the same arguments once this process
    has exited (it then drops its `orb-webview-host`, whose stuck page process exits with it), and
    leave the window loop. -/
private def restartShell : IO Unit := do
  let exe ← IO.FS.realPath "/proc/self/exe"
  let args := (((← IO.FS.readFile "/proc/self/cmdline").splitOn "\x00").drop 1).filter (!·.isEmpty)
  let pid ← IO.Process.getPID
  discard <| IO.Process.spawn {
    cmd := "/bin/sh"
    args := #["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; shift; exec \"$@\"",
              "orb-restart", toString pid, exe.toString] ++ args.toArray
    stdin := .null, stdout := .null, stderr := .null }
  throw (IO.userError "restarting because the web page stopped responding")

/-- Copy text to both the Wayland clipboard (`wl-copy`) and the WebView / single-owner fallback. -/
private def copyClipText (app : App) (txt : String) : IO App := do
  if !txt.isEmpty then
    if ((← IO.getEnv "WAYLAND_DISPLAY").getD "") != "" then
      try
        let child ← IO.Process.spawn {
          cmd := "wl-copy"
          stdin := .piped
          stdout := .null
          stderr := .null
        }
        child.stdin.putStr txt
        child.stdin.flush
      catch _ => pure ()
    if app.wv.raw != 0 then
      runJs app.wv s!"navigator.clipboard&&navigator.clipboard.writeText({WpeSidebar.lit txt}).catch(()=>\{});'ok'"
  return { app with clipText := txt }

/-- Read plain text from `wl-paste --no-newline`, falling back to `app.clipText`. -/
private def pasteClipText (app : App) : IO String := do
  if ((← IO.getEnv "WAYLAND_DISPLAY").getD "") != "" then
    try
      let out ← IO.Process.output { cmd := "wl-paste", args := #["--no-newline"] }
      if out.exitCode == 0 && !out.stdout.isEmpty then return out.stdout
    catch _ => pure ()
  return app.clipText

/-- Carries out what the palette asked: a query, opening an item, blur, or clipboard copy/paste. -/
private partial def paletteEffect (app : App) : WpePalette.Effect → IO App
  | .js script => do runJs app.wv script; return app
  | .activate kind target => do
    runJs app.wv (WpePalette.jsBlur false)
    runJs app.wv (WpeSidebar.jsAction (.select kind target))
    if kind == "mission" && !target.isEmpty then
      let curPrimary := (← app.sidebar.get).primaryTarget
      let prevPrimary := match app.pendingSelect with
        | some (_, _, p, _, _) => p
        | none => curPrimary
      app.sidebar.modify (WpeSidebar.applyOptimisticSelect · target)
      let (app, nowMs) ← stepMono app
      return { app with pendingSelect := some (kind, target, prevPrimary, nowMs, 0) }
    return { app with pendingSelect := none }
  | .blur on => do runJs app.wv (WpePalette.jsBlur on); return app
  | .copy txt script => do
    let app' ← copyClipText app txt
    if !script.isEmpty then runJs app'.wv script
    return app'
  | .paste => do
    let txt ← pasteClipText app
    if txt.isEmpty then return app
    let (m', eff') := WpePalette.onText (← app.palette.get) txt
    app.palette.set m'
    paletteEffect app eff'
  | .none => return app

/-- Open the inline rename box for `tgt` over its sidebar row. -/
private def openInlineRename (app : App) (tgt : WpeSidebar.InlineRenameTarget) : IO App := do
  let m ← app.sidebar.get
  let br := inlineRenameRect m app.sidebarWidth tgt.rowIdx tgt.mode
  return { app with
    contextMenu := none
    grab := none
    buttons := []
    pressedHit := none
    inlineRename := some {
      rowIdx := tgt.rowIdx
      mode := tgt.mode
      id := tgt.id
      original := tgt.title
      text := tgt.title
      cursor := tgt.title.toList.length
      selectAll := true
      boxRect := br
    } }

/-- Commit (if non-empty and changed) and close the active `InlineRenameState`. -/
def commitInlineRename (app : App) (ir : InlineRenameState) : IO App := do
  let nextTitle := ir.text.trimAscii.toString
  let app' := { app with inlineRename := none }
  if !nextTitle.isEmpty && nextTitle != ir.original then
    app'.sidebar.modify (WpeSidebar.applyOptimisticRename · ir.rowIdx nextTitle)
    if app'.wv.raw != 0 then
      if ir.mode == "mission" then
        runJs app'.wv s!"window.__ORB_NATIVE_MISSION_ACTION__&&window.__ORB_NATIVE_MISSION_ACTION__(\"rename\",{WpeSidebar.lit ir.id},{WpeSidebar.lit nextTitle});'ok'"
      else
        runJs app'.wv s!"window.__ORB_NATIVE_PROJECT_ACTION__&&window.__ORB_NATIVE_PROJECT_ACTION__({WpeSidebar.lit ir.mode},{WpeSidebar.lit ir.id},{WpeSidebar.lit nextTitle});'ok'"
  return app'

/-- Activate a chosen `ContextMenuItem` (inline rename, cut/paste state, WebView key, or JS). -/
private def activateMenuItem (app : App) (item : WpeSidebar.ContextMenuItem) : IO App := do
  let app := { app with contextMenu := none, grab := none, buttons := [], pressedHit := none }
  match item.cutEffect with
  | .none => pure ()
  | .set targets => app.sidebar.modify ({ · with cutTargets := targets })
  | .clear => app.sidebar.modify ({ · with cutTargets := #[] })
  if item.clearMultiSelect then
    app.sidebar.modify ({ · with multiSelected := #[] })
    return app
  if let some tgt := item.inlineRename then
    return ← openInlineRename app tgt
  if let some sym := item.webKey then
    WebView.sendInput app.wv (.keysym sym true 1)
    WebView.sendInput app.wv (.keysym sym false 1)
    return app
  if !item.js.isEmpty then
    runJs app.wv item.js
    if item.cutEffect == .none then
      app.sidebar.modify fun m => if m.multiSelected.isEmpty then m else { m with multiSelected := #[] }
  return app

/-- Right-click helper on the sidebar at logical `(lx, ly)`: clears `multiSelected` first when
    right-clicking a row outside `multiSelected`, then opens that row's context menu if any. -/
private def openSidebarMenuAt (app : App) (lx ly : Int) : IO (App × Bool) := do
  let mut m ← app.sidebar.get
  let hit := WpeSidebar.hitAt m lx ly
  if !m.multiSelected.isEmpty then
    let keepMulti : Bool := match hit.bind (WpeSidebar.rowIndexOfHit? m ·) |>.bind (m.rowMeta[·]?) with
      | some r => r.kind == "mission" && m.multiSelected.contains r.target
      | none => false
    if !keepMulti then
      m := { m with multiSelected := #[] }
      app.sidebar.set m
  if let some id := hit then
    let items := (WpeSidebar.contextMenuFor m id).toArray
    if !items.isEmpty then
      return ({ app with contextMenu := some { x := lx, y := ly, items },
                         grab := none, pressedHit := none, buttons := [] }, true)
  return ({ app with contextMenu := none, grab := none, pressedHit := none, buttons := [] }, false)

/-- Project `App`'s pane grab onto `LeanUI.WebView.HybridInputSession` (`false` = web stage).
    `activeScale120 = 0` means no fractional scale has been adopted yet. -/
def hybridInputOf (app : App) (activeScale120 : Nat := 0) : WebView.HybridInputSession :=
  let sc : Int := if activeScale120 == 0 then 120 else activeScale120
  { grab := app.grab.map fun toSidebar => if toSidebar then .sidebar else .webStage
    held := app.buttons.map (·.toUInt32)
    lastSubX := app.pointer.1 * 64 * 120 / sc
    lastSubY := app.pointer.2 * 64 * 120 / sc
    activeScale120 }

/-- Whether the web pane owns an active primary-button drag (e.g. text selection), so page scroll
    notifications (`__leanui_scrolled` from edge-autoscroll or wheel) replay pointer motion to
    extend the selection under a stationary cursor. -/
def webPrimaryDragActive (app : App) : Bool :=
  (hybridInputOf app).webPrimaryDragActive

/-- Held web-pane buttons that must be released before clearing `app.buttons` on `pointerLeave`
    or `windowFocus false`, so `orb-webview-host` and WebKit never stay wedged in drag mode. -/
def webButtonsToReleaseOnLeave (app : App) : List Nat :=
  (hybridInputOf app).buttonsToReleaseOnLeave.map (·.toNat)

/-- Fractional-scale change: release an active grab exactly when `LeanUI.WebView.HybridInputSession.onScaleChange` does.
    `hadWebGrab` is true only when the web stage owned the grab. A first scale (`0 → sc`) is adopted without a drop. -/
def onScaleChange (app : App) (activeScale120 newScale120 : Nat) : App × Bool :=
  let (session, hadWeb) := (hybridInputOf app activeScale120).onScaleChange newScale120
  if session.grab.isNone && session.held.isEmpty &&
      (app.grab.isSome || !app.buttons.isEmpty || app.pressedHit.isSome || app.resizingSidebar) then
    ({ app with grab := none, pressedHit := none, buttons := [], resizingSidebar := false }, hadWeb)
  else
    (app, hadWeb)

/-- Web-pane position to replay as a pointer motion once the page moved under a still pointer, so
    hover (or an active primary selection drag) follows the content; `none` when the pointer is
    off the page or a sidebar press, the palette, a menu, an inline rename or a resize owns it. -/
def hoverReplayAt? (app : App) (sbWi : Int) (paletteOpen : Bool) : Option (Int × Int) :=
  if app.pointerInside &&
     ((app.buttons.isEmpty && app.grab.isNone) || webPrimaryDragActive app) &&
     !paletteOpen && app.contextMenu.isNone && app.inlineRename.isNone &&
     !app.resizingSidebar && app.pointer.1 ≥ sbWi then
    some (app.pointer.1 - sbWi, app.pointer.2)
  else none

/-- The host can report the portal scheme before WebKit has a document. -/
private def publishSystemTheme (app : App) : IO Unit := do
  let some scheme := app.systemTheme | return ()
  if app.wv.raw != 0 && !app.demoMode then
    runJs app.wv ("document.documentElement.dataset.systemTheme=" ++ WpeSidebar.lit scheme ++
      ";window.dispatchEvent(new Event('orb-system-theme'))")

/-- Handles one `orbNative` message from the page; returns whether the window must repaint. -/
private def handleMessage (app : App) (msg : String) (sc : Nat := 120) : IO (App × Bool) := do
  let some (cmd, args) := WpeSidebar.parseMessage msg | return (app, false)
  let flag (k : String) := (args.getObjValAs? Bool k).toOption.getD false
  match cmd with
  | "__leanui_theme" =>
    let some scheme := args.getStr?.toOption | return (app, false)
    unless scheme == "dark" || scheme == "light" do return (app, false)
    let next := { app with systemTheme := some scheme }
    if app.listening then publishSystemTheme next
    return (next, false)
  | "__leanui_loaded" =>
    publishSystemTheme app
    let mut nextPending := app.pendingSelect
    if app.wv.raw != 0 then
      runJs app.wv WpeSidebar.jsHoverReplay
      if !app.demoMode then
        runJs app.wv WpeSidebar.jsListen
        runJs app.wv WpeSidebar.jsFetchRows
        if let some (kind, target, prevPrimary, _, tries) := nextPending then do
          runJs app.wv (WpeSidebar.jsAction (.select kind target))
          let (app', nowMs) ← stepMono app
          let pending := some (kind, target, prevPrimary, nowMs, tries + 1)
          let watchdog := PageWatchdog.pageLoaded app'.watchdog nowMs
          return ({ app' with listening := true, pendingSelect := pending, watchdog }, app.watchdog.hung)
    let (app, nowMs) ← stepMono app
    let watchdog := PageWatchdog.pageLoaded app.watchdog nowMs
    return ({ app with listening := true, pendingSelect := nextPending, watchdog }, app.watchdog.hung)
  | "__leanui_pong" =>
    let (app, nowMs) ← stepMono app
    if app.watchdog.hung then
      IO.eprintln s!"orb-desktop --leanui-wpe: the web page answers again after {(nowMs - app.watchdog.hungSinceMs) / 1000} s"
    return ({ app with watchdog := PageWatchdog.answered app.watchdog nowMs }, app.watchdog.hung)
  | "native_chrome_sync_state" =>
    if !app.demoMode then
      if let .ok body := args.getStr? then runJs app.wv (WpeSidebar.jsSync body)
    return (app, false)
  | "__leanui_rows" =>
    let rawM := WpeSidebar.applyRows (← app.sidebar.get) args
    let mut m := rawM
    let mut nextPending := app.pendingSelect
    if let some ("mission", target, prevPrimary, _, _) := nextPending then
      if rawM.primaryTarget == some target then
        nextPending := none
      else if rawM.primaryTarget != prevPrimary then
        -- The webview's authoritative selection moved elsewhere (e.g. Back/Forward, Inbox,
        -- Cmd+K, or a newer navigation); accept `rawM` instead of re-imposing a stale click.
        nextPending := none
      else if rawM.rowMeta.any (fun r => r.kind == "mission" && r.target == target) then
        m := WpeSidebar.applyOptimisticSelect rawM target
      else
        nextPending := none
    app.sidebar.set m
    let running := m.rowMeta.any fun r => r.kind == "mission" && liveBadgeKind r.status == "loader"
    return ({ app with running, pendingSelect := nextPending }, true)
  | "__leanui_rows_changed" =>
    if !app.demoMode then runJs app.wv WpeSidebar.jsFetchRows
    return (app, false)
  | "__leanui_scrolled" => return ({ app with hoverStale := true }, false)
  | "set_native_sidebar" =>
    if app.demoMode then return (app, false)
    app.sidebar.modify fun m => { m with visible := if args.isNull then !m.visible else flag "open" }
    return (app, true)
  | "set_window_theme" =>
    let light := (args.getObjValAs? String "theme").toOption == some "light"
    app.sidebar.modify ({ · with light })
    return (app, true)
  | "__leanui_ime" =>
    let n (k : String) : Int := (args.getObjValAs? Int k).toOption.getD 0
    let caret : Option Rect := if n "focus" == 1 then some ⟨n "x", n "y", n "w", n "h"⟩ else none
    return ({ app with imeCaret := caret, imeSession := (n "session").toNat }, false)
  | "__leanui_palette" =>
    let (m, e) := WpePalette.applyResult (← app.palette.get) args
    app.palette.set m
    let app' ← paletteEffect app e
    return (app', true)
  | "__leanui_cursor" =>
    return ({ app with cursor := (args.getStr?.toOption.getD "default") }, false)
  | "__leanui_web_menu" =>
    let canCopy := flag "copy"
    let canCut := flag "cut"
    let canPaste := flag "paste"
    let link := (args.getObjValAs? String "link").toOption.getD ""
    let mut items : Array WpeSidebar.ContextMenuItem := #[]
    if canCopy then items := items.push { label := "Copy", webKey := some 0x63 }
    if canCut then items := items.push { label := "Cut", webKey := some 0x78 }
    if canPaste then items := items.push { label := "Paste", webKey := some 0x76 }
    if !link.isEmpty then
      let linkJson := WpeSidebar.lit link
      items := items.push { label := "Copy Link", js := s!"navigator.clipboard&&navigator.clipboard.writeText({linkJson}).catch(()=>\{});'ok'" }
    items := items.push { label := "Select All", webKey := some 0x61 }
    let (lx, ly) := (app.pointer.1 * 120 / max 1 (sc : Int), app.pointer.2 * 120 / max 1 (sc : Int))
    return ({ app with contextMenu := some { x := lx, y := ly, items } }, true)
  | "window_drag" => return ({ app with moveWindow := true, grab := none, pressedHit := none, buttons := [], resizingSidebar := false }, false)
  | "set_native_history" =>
    return ({ app with canBack := flag "can_back", canForward := flag "can_forward" }, true)
  | _ => return (app, false)

/-- A sidebar action: page calls, optimistic single-select highlight, or hiding the sidebar itself. -/
private def doAction (app : App) (a : WpeSidebar.Action) : IO App := do
  match a with
  | .hideSidebar =>
    app.sidebar.modify ({ · with visible := false })
    runJs app.wv (WpeSidebar.jsAction a)
    return app
  | .select kind target =>
    runJs app.wv (WpeSidebar.jsAction a)
    if kind == "mission" && !target.isEmpty then
      let curPrimary := (← app.sidebar.get).primaryTarget
      let prevPrimary := match app.pendingSelect with
        | some (_, _, p, _, _) => p
        | none => curPrimary
      app.sidebar.modify (WpeSidebar.applyOptimisticSelect · target)
      let (app, nowMs) ← stepMono app
      return { app with pendingSelect := some (kind, target, prevPrimary, nowMs, 0) }
    return { app with pendingSelect := none }
  | .expand _ =>
    runJs app.wv (WpeSidebar.jsAction a)
    return app
  | .nav _ =>
    runJs app.wv (WpeSidebar.jsAction a)
    return { app with pendingSelect := none }

/-- Routes queued input, follows the window size, handles page messages, and takes the newest
    web frame. -/
def pollFrame (shape : ShapeFn) (rt : RuntimeState App) : IO (App × Damage) := do
  let mut app := rt.app
  let sc := rt.wayland.scale120
  let m0 ← app.sidebar.get
  let mut sbW := sidebarDevW sc m0.visible app.sidebarWidth
  let mut damage : Damage := none
  -- A visible tile can lose keyboard focus. Only a committed compositor hint hides it.
  let suspended := rt.wayland.repaintSuspended
  if suspended != app.sentRepaintSuspended && app.wv.raw != 0 then
    WebView.sendInput app.wv (.repaintSuspended suspended)
    app := { app with sentRepaintSuspended := suspended }
    if suspended then
      app := { app with watchdog := PageWatchdog.cancelPing app.watchdog }
    else
      damage := full rt
  let syncWebSize := fun (a : App) ( curSbW : Nat ) => do
    let (bw, bh) := rt.wayland.deviceBufferSize
    let sz := (bw - min bw curSbW, bh, sc)
    if sz != a.sentSize && sz.1 > 0 && sz.2.1 > 0 then
      let mut a := a
      if a.sentSize.2.2 > 0 && sc != a.sentSize.2.2 then
        let relBtns := webButtonsToReleaseOnLeave a
        let (next, hadWeb) := onScaleChange a a.sentSize.2.2 sc
        if hadWeb then
          let sbWi : Int := curSbW
          for b in relBtns do
            WebView.sendInput a.wv (.pointerButton (Int32.ofInt (a.pointer.1 - sbWi)) (Int32.ofInt a.pointer.2)
              b.toUInt32 false (wpeMods a.mods))
        a := next
      WebView.resize a.wv sz.1.toUInt32 sz.2.1.toUInt32 sz.2.2.toUInt32
      if sz.2.1 != a.sentSize.2.1 || sz.2.2 != a.sentSize.2.2 then
        a.sidebar.modify ({ · with hitsStale := true })
      return { a with sentSize := sz, hoverStale := true }
    return a
  app ← syncWebSize app sbW
  let isFingerScroll : Bool := rt.wayland.axisSource == 1 || rt.wayland.axisSource == 2
  -- Chromium Ozone Wayland / GTK4 scroll scaling: 1.656x (`53/32`) touchpad, 3.5x (`7/2`) discrete wheel.
  let scaleScroll (v : Int) : Int := if isFingerScroll then v * 53 / 32 else v * 7 / 2
  let scrollFlags : UInt32 := 1 ||| (if isFingerScroll then 2 else 0)
  let mut pendingWebScroll : Int × Int := (0, 0)
  let flushWebScroll := fun (a : App) (s : Int × Int) => do
    if s.1 == 0 && s.2 == 0 then return a
    WebView.sendInput a.wv (.scroll (Int32.ofInt s.1) (Int32.ofInt s.2) (wpeMods a.mods) scrollFlags)
    return a
  let pendingEvs := app.pending
  for evIdx in [:pendingEvs.size] do
    let some ev := pendingEvs[evIdx]? | continue
    let sbWi : Int := sbW
    if !match ev with | .scroll .. => true | _ => false then
      app ← flushWebScroll app pendingWebScroll
      pendingWebScroll := (0, 0)
    let pal ← app.palette.get
    -- Held modifiers follow authoritative `wl_keyboard.modifiers` as well as every key event.
    if let .modifiers m := ev then
      app := { app with mods := m &&& 0xf }
      continue
    if let .key sym mods st := ev then app := { app with mods := nextMods app.mods sym mods st }
    -- Mouse side buttons (BTN_SIDE = 0x113 Back, BTN_EXTRA = 0x114 Forward).
    if let .pointerButton _ _ btn down := ev then
      if btn == 0x113 || btn == 0x114 then
        if down && !pal.isOpen && app.contextMenu.isNone && app.inlineRename.isNone then
          if btn == 0x113 && app.canBack then runJs app.wv (WpeSidebar.jsAction (.nav "history-back"))
          else if btn == 0x114 && app.canForward then runJs app.wv (WpeSidebar.jsAction (.nav "history-forward"))
        continue
    -- The page watchdog's notice sits over the page, which cannot take the click while it hangs.
    if let .pointerButton _ _ 0x110 true := ev then
      if app.watchdog.hung then
        let toLogical (v : Int) : Int := v * 120 / max 1 (sc : Int)
        let paneX := toLogical sbWi
        let paneW := toLogical ((rt.vulkan.width : Int) - sbWi)
        if PageWatchdog.inRect (PageWatchdog.buttonRect paneX paneW) (toLogical app.pointer.1) (toLogical app.pointer.2) then
          restartShell
    let palKey : Option (UInt32 × UInt32 × Bool) := match ev with
      | .key sym mods .pressed => some (sym, mods, false)
      | .key sym mods .repeated => some (sym, mods, true)
      | _ => none
    if app.inlineRename.isNone then
      if let some (sym, mods, isRepeat) := palKey then
        let (m, e, took) := WpePalette.onKey pal sym mods isRepeat
        if took then
          app.palette.set m
          if !pal.isOpen && m.isOpen then
            app ← paletteEffect app (.blur true)
            if app.grab == some false then
              for b in app.buttons do
                WebView.sendInput app.wv (.pointerButton (Int32.ofInt (app.pointer.1 - sbWi)) (Int32.ofInt app.pointer.2)
                  b.toUInt32 false (wpeMods app.mods))
            app := { app with grab := none, buttons := [], pressedHit := none, contextMenu := none, resizingSidebar := false }
          app ← paletteEffect app e
          damage := full rt
          continue
    if pal.isOpen then
      match ev with
      | .pointerMove x y =>
        let (dx, dy) := (subToDevice sc x, subToDevice sc y)
        app := { app with pointer := (dx, dy) }
        if let some (i, _) := pal.hits.find? (fun (_, r) => r.contains dx dy) then
          if i != pal.selected then
            app.palette.set { pal with selected := i, pendingEnter := false }
            damage := full rt
      | .text t =>
        let (m, e) := WpePalette.onText pal t
        app.palette.set m
        app ← paletteEffect app e
        damage := full rt
      | .imeBatch before after commit pre cb ce =>
        let (next, effect, changed) := WpePalette.onIme pal before after commit pre cb ce
        if changed then
          app.palette.set next
          app ← paletteEffect app effect
          damage := full rt
      | .preedit pre cb ce =>
        let (next, _, changed) := WpePalette.onIme pal 0 0 "" pre cb ce
        if changed then
          app.palette.set next
          damage := full rt
      | .pointerButton _ _ 0x110 true =>
        let inside := pal.hits.any (fun (_, r) => r.contains app.pointer.1 app.pointer.2) ||
          pal.card.any (·.contains app.pointer.1 app.pointer.2)
        let (s', tgt) := (app.routableShell true).routePointerDown inside false
        let (m, e) := WpePalette.onPress pal app.pointer.1 app.pointer.2
        app.palette.set m
        app := { app with shellCtrl := if tgt == .swallowed then s' else app.shellCtrl }
        app ← paletteEffect app e
        damage := full rt
      | .scroll _ _ _ dy =>
        app.palette.set (WpePalette.onScroll pal dy)
        damage := full rt
      | .windowFocus f =>
        if !f then
          app := { app with mods := 0, buttons := [], grab := none, shellCtrl := app.shellCtrl.onBlurOrLeave }
        WebView.sendInput app.wv (.focus f)
      | _ => pure ()
      continue
    -- Inline sidebar row rename owns keyboard, text/IME, and commits on outside clicks.
    if let some ir := app.inlineRename then
      let mut fallthroughRightClick := false
      match ev with
      | .pointerMove x y =>
        app := { app with pointer := (subToDevice sc x, subToDevice sc y) }
      | .pointerButton x y btn true =>
        app := { app with pointer := (subToDevice sc x, subToDevice sc y) }
        let (lx, ly) := (x / (subPerPx : Int), y / (subPerPx : Int))
        if btn == 0x110 && ir.boxRect.contains lx ly then
          let theme := if (← app.sidebar.get).light then orbLightTheme else orbDarkTheme
          let (_, field) ← shape rt.atlas sc (chromeLabel (pxToSub 18) (ir.editorRuns theme))
          let runs := match field with
            | .mk _ _ _ _ (.text _ shaped _) _ => shaped
            | _ => []
          let next := ir.clickAtPx runs (x - ir.boxRect.x * subPerPx)
          app := { app with inlineRename := some next }
          damage := full rt
        else
          app ← commitInlineRename app ir
          damage := full rt
          if btn == 0x111 then fallthroughRightClick := true
      | .key sym mods st =>
        if st == .pressed || st == .repeated then
          if !(0xfe50 ≤ sym && sym ≤ 0xfe8f) && sym != 0xff20 then
            match inlineOnKey ir sym mods with
            | .edit next =>
              -- Headless fallback when no XKB state is present to emit `.text`.
              let next :=
                if rt.wayland.xkbState == 0 && 0x20 ≤ sym && sym ≤ 0x7e && mods &&& 0xE == 0 then
                  inlineInsert next (String.singleton (Char.ofNat sym.toNat))
                else next
              app := { app with inlineRename := some next }
            | .commit => app ← commitInlineRename app ir
            | .cancel => app := { app with inlineRename := none }
            | .copy txt next =>
              app ← copyClipText { app with inlineRename := some next } txt
            | .paste =>
              let txt ← pasteClipText app
              app := { app with inlineRename := some (inlineInsert ir txt) }
            damage := full rt
      | .text t =>
        app := { app with inlineRename := some (inlineInsert ir t) }
        damage := full rt
      | .imeBatch before after commit pre cb ce =>
        let next := ir.applyIme before after commit pre cb ce
        if next != ir then
          app := { app with inlineRename := some next }
          damage := full rt
      | .preedit pre cb ce =>
        let next := ir.withPreedit pre cb ce
        if next != ir then
          app := { app with inlineRename := some next }
          damage := full rt
      | .windowFocus false =>
        app ← commitInlineRename app ir
        app := { app with mods := 0, buttons := [], grab := none, shellCtrl := app.shellCtrl.onBlurOrLeave }
        WebView.sendInput app.wv (.focus false)
        damage := full rt
      | _ => pure ()
      if !fallthroughRightClick then continue
    -- Open context menu (with cascading `Move to ▸` -> `<Project> ▸` submenus, keyboard nav, and 1-click right-click re-target).
    if let some cm := app.contextMenu then
      let winW : Int := (rt.vulkan.width * 120 / max 1 sc : Nat)
      let winH : Int := (rt.vulkan.height * 120 / max 1 sc : Nat)
      match ev with
      | .pointerMove x y =>
        let (dx, dy) := (subToDevice sc x, subToDevice sc y)
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        let nextCm :=
          if let some s2Idx := sub2MenuHitAt cm winW winH lx ly then
            { cm with hovered := cm.subOpen, subHovered := cm.sub2Open, sub2Hovered := some s2Idx, inSub := true, inSub2 := true }
          else if (sub2MenuRect cm winW winH).any (·.contains lx ly) then
            { cm with hovered := cm.subOpen, subHovered := cm.sub2Open, sub2Hovered := none, inSub := true, inSub2 := true }
          else if let some sIdx := subMenuHitAt cm winW winH lx ly then
            let hasSub2 := match cm.subOpen.bind (cm.items[·]?) |>.bind (·.submenu[sIdx]?) with
              | some it => !it.submenu.isEmpty
              | none => false
            { cm with hovered := cm.subOpen, subHovered := some sIdx,
                      sub2Open := if hasSub2 then some sIdx else none, sub2Hovered := none,
                      inSub := true, inSub2 := false }
          else if (subMenuRect cm winW winH).any (·.contains lx ly) then
            { cm with hovered := cm.subOpen, subHovered := cm.sub2Open, sub2Hovered := none, inSub := true, inSub2 := false }
          else if let some pIdx := menuHitAt cm winW winH lx ly then
            let hasSub := match cm.items[pIdx]? with | some it => !it.submenu.isEmpty | none => false
            let keepSub2 := if hasSub && cm.subOpen == some pIdx then cm.sub2Open else none
            { cm with hovered := some pIdx, subOpen := if hasSub then some pIdx else none,
                      subHovered := keepSub2, sub2Open := keepSub2, sub2Hovered := none,
                      inSub := false, inSub2 := false }
          else
            -- Keep open cascading submenus visible during diagonal mouse travel into them.
            { cm with hovered := cm.subOpen, subHovered := cm.sub2Open, sub2Hovered := none }
        app := { app with pointer := (dx, dy), contextMenu := some nextCm }
        if nextCm.hovered != cm.hovered || nextCm.subOpen != cm.subOpen || nextCm.subHovered != cm.subHovered ||
           nextCm.sub2Open != cm.sub2Open || nextCm.sub2Hovered != cm.sub2Hovered then
          damage := full rt
      | .pointerButton _ _ btn true =>
        let (dx, dy) := app.pointer
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        if btn == 0x110 then
          if let some s2Idx := sub2MenuHitAt cm winW winH lx ly then
            if let some item := cm.subOpen.bind (cm.items[·]?) |>.bind (fun p => cm.sub2Open.bind (p.submenu[·]?)) |>.bind (·.submenu[s2Idx]?) then
              app ← activateMenuItem app.armMenuDismiss item
            else
              app := { app.armMenuDismiss with contextMenu := none, grab := none, buttons := [], pressedHit := none }
          else if (sub2MenuRect cm winW winH).any (·.contains lx ly) then
            pure ()
          else if let some sIdx := subMenuHitAt cm winW winH lx ly then
            if let some item := cm.subOpen.bind (cm.items[·]?) |>.bind (·.submenu[sIdx]?) then
              if !item.submenu.isEmpty then
                app := { app with contextMenu := some { cm with hovered := cm.subOpen, subHovered := some sIdx, sub2Open := some sIdx, sub2Hovered := none, inSub := true, inSub2 := false } }
              else
                app ← activateMenuItem app.armMenuDismiss item
            else
              app := { app.armMenuDismiss with contextMenu := none, grab := none, buttons := [], pressedHit := none }
          else if (subMenuRect cm winW winH).any (·.contains lx ly) then
            pure ()
          else if let some idx := menuHitAt cm winW winH lx ly then
            if let some item := cm.items[idx]? then
              if !item.submenu.isEmpty then
                app := { app with contextMenu := some { cm with hovered := some idx, subOpen := some idx, subHovered := none, sub2Open := none, sub2Hovered := none } }
              else
                app ← activateMenuItem app.armMenuDismiss item
          else if !(menuRect cm winW winH).contains lx ly then
            app := { app.armMenuDismiss with contextMenu := none, grab := none, buttons := [], pressedHit := none }
          damage := full rt
        else if btn == 0x111 then
          -- Single-click right-click re-targeting onto another sidebar row or web pane.
          if dx < sbWi then
            let (app', _) ← openSidebarMenuAt app lx ly
            app := app'
          else
            app := { app with contextMenu := none, grab := none, buttons := [0x111], pressedHit := none }
            WebView.sendInput app.wv (.pointerButton (Int32.ofInt (dx - sbWi)) (Int32.ofInt dy) 0x111 true (wpeMods app.mods))
          damage := full rt
        else
          app := { app.armMenuDismiss with contextMenu := none, grab := none, buttons := [], pressedHit := none }
          damage := full rt
      | .key sym _ st =>
        if st == .pressed || st == .repeated then
          let (nextCm, chosen?) := stepContextMenuKey cm sym
          app := { app with contextMenu := nextCm }
          if let some item := chosen? then app ← activateMenuItem app item
          damage := full rt
      | .windowFocus false =>
        app := { app with contextMenu := none, mods := 0, buttons := [], grab := none,
                          shellCtrl := app.shellCtrl.onBlurOrLeave }
        WebView.sendInput app.wv (.focus false)
        damage := full rt
      | _ => pure ()
      continue
    match ev with
    | .pointerMove x y =>
      let (dx, dy) := (subToDevice sc x, subToDevice sc y)
      if app.sbCoasting && (dx, dy) != app.pointer then
        app := { app with pointer := (dx, dy), sbCoasting := false, sbVel := 0.0, sbPrevVel := 0.0, sbPrevMs := 0 }
      else
        app := { app with pointer := (dx, dy) }
      app := { app with pointerInside := true }
      if app.resizingSidebar then
        let lx : Int := dx * 120 / max 1 (sc : Int)
        let clamped : Nat := (max (sidebarMinW : Int) (min (sidebarMaxW : Int) lx)).toNat
        if clamped != app.sidebarWidth then
          let mCur ← app.sidebar.get
          sbW := sidebarDevW sc mCur.visible clamped
          app ← syncWebSize { app with sidebarWidth := clamped } sbW
          damage := full rt
      else if !(app.grab.getD (dx < sbWi)) then
        WebView.sendInput app.wv (.pointerMove (Int32.ofInt (dx - sbWi)) (Int32.ofInt dy) (wpeMods app.mods))
    | .pointerButton _ _ btn down =>
      let (dx, dy) := app.pointer
      if app.resizingSidebar && btn == 0x110 && !down then
        let buttons := app.buttons.erase btn
        app := { app with resizingSidebar := false, buttons, grab := if buttons.isEmpty then none else some true }
        continue
      let mCur ← app.sidebar.get
      if btn == 0x110 && down && app.grab.isNone && nearSidebarDivider mCur.visible app.sidebarWidth sc dx then
        let (app', nowMs) ← stepMono app
        app := app'
        if app.lastDividerClickMs > 0 && nowMs - app.lastDividerClickMs ≤ 400 then
          sbW := sidebarDevW sc mCur.visible sidebarDefaultW
          app ← syncWebSize { app with sidebarWidth := sidebarDefaultW, resizingSidebar := false,
                                       lastDividerClickMs := 0, grab := none, buttons := [], pressedHit := none } sbW
          damage := full rt
        else
          app := { app with resizingSidebar := true, lastDividerClickMs := nowMs,
                            grab := some true, buttons := [0x110], pressedHit := none,
                            sbCoasting := false, sbVel := 0.0 }
        continue
      let toSidebar := app.grab.getD (dx < sbWi)
      let buttons := if down then btn :: app.buttons.erase btn else app.buttons.erase btn
      app := { app with buttons, grab := if buttons.isEmpty then none else some toSidebar }
      if toSidebar && down then
        app := { app with sbCoasting := false, sbVel := 0.0, sbPrevVel := 0.0, sbPrevMs := 0 }
      if toSidebar && btn == 0x111 && down then
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        let (app', opened) ← openSidebarMenuAt app lx ly
        app := app'
        if opened then damage := full rt
      else if toSidebar && btn == 0x110 then
        let m ← app.sidebar.get
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        let hit := WpeSidebar.hitAt m lx ly
        if down && hit.isNone && ly < 35 then
          app := { app with moveWindow := true, grab := none, pressedHit := none, buttons := [] }
        if down then app := { app with pressedHit := hit }
        else
          if let some id := hit then
            if app.pressedHit == some id then
              let (m', handled) := WpeSidebar.handleModifiedClick m id app.mods
              app.sidebar.set m'
              if handled then
                damage := full rt
              else if let some a := WpeSidebar.actionFor m' id app.canBack app.canForward then
                app ← doAction app a
                damage := full rt
          app := { app with pressedHit := none }
      else if !toSidebar then
        -- A release that belongs to an outside overlay press is swallowed, never delivered as a click.
        let (sUp, tgtUp) :=
          if down then (app.shellCtrl, ShellRouteTarget.content)
          else (app.routableShell false).routePointerUp
        app := { app with shellCtrl := sUp }
        if down || tgtUp == .content then
          WebView.sendInput app.wv (.pointerButton (Int32.ofInt (dx - sbWi)) (Int32.ofInt dy) btn.toUInt32 down (wpeMods app.mods))
    | .scroll _ _ rawDx rawDy =>
      let dx := scaleScroll rawDx
      let dy := scaleScroll rawDy
      let wheelRoute := (app.routableShell pal.isOpen).routeWheel
      if wheelRoute != .content then
        pure ()
      else if app.pointer.1 < sbWi then
        let (app', nowMs) ← stepMono app
        app := app'
        let dtMs : Float := if app.sbLastMs > 0 && nowMs > app.sbLastMs then Float.ofNat (nowMs - app.sbLastMs) else 16.0
        let dyPx : Float := Float.ofInt dy / 64.0
        let mut prevVel := app.sbPrevVel
        let mut prevMs := app.sbPrevMs
        if app.sbCoasting then
          if isFingerScroll && !(app.sbVel * dyPx < 0.0) then
            prevVel := app.sbVel
            prevMs := nowMs
          else
            prevVel := 0.0
            prevMs := 0
        else if isFingerScroll && prevMs > 0 && prevVel * dyPx < 0.0 then
          prevVel := 0.0
          prevMs := 0
        let nextVel : Float :=
          if isFingerScroll && dtMs >= 2.0 && dtMs <= 120.0 then
            let v := max (-24.0) (min 24.0 (dyPx / dtMs))
            let isLiftDip : Bool :=
              !app.sbCoasting && Float.abs app.sbVel >= 0.06 &&
              Float.abs v < Float.abs app.sbVel * 0.35 &&
              app.sbVel * v >= 0.0 && dtMs <= 45.0
            if isLiftDip then app.sbVel * 0.85
            else if !app.sbCoasting && app.sbLastMs > 0 && nowMs - app.sbLastMs <= 120 then app.sbVel * 0.45 + v * 0.55
            else v
          else if dtMs > 120.0 || !isFingerScroll then 0.0
          else app.sbVel
        let acc := app.sbScrollRem + dy
        let step := acc / 64
        app := { app with sbScrollRem := acc - step * 64, sbVel := nextVel, sbPrevVel := prevVel,
                          sbPrevMs := prevMs, sbLastMs := nowMs, sbCoasting := false }
        if step != 0 then
          app.sidebar.modify fun m =>
            let next : Int := (m.scroll : Int) + step
            let clamped := (max 0 (min next (m.limit : Int))).toNat
            { m with scroll := clamped, hitsStale := m.hitsStale || clamped != m.scroll }
          damage := damage.orElse fun _ => some ⟨0, 0, sbWi, (rt.vulkan.height : Int)⟩
      else
        pendingWebScroll := (pendingWebScroll.1 + dx, pendingWebScroll.2 + dy)
    | .scrollStop finger =>
      if app.pointer.1 < sbWi then
        let (app', nowMs) ← stepMono app
        app := app'
        let gapMs : Nat := if app.sbLastMs > 0 && nowMs > app.sbLastMs then nowMs - app.sbLastMs else 0
        let rawVel :=
          if app.sbLastMs == 0 || gapMs > 115 then 0.0
          else if gapMs > 35 then app.sbVel * Float.exp (-(Float.ofNat (gapMs - 35)) / 80.0)
          else app.sbVel
        let mut vel := accelerateFlickVel rawVel
        if app.sbPrevMs > 0 && nowMs - app.sbPrevMs <= 220 && app.sbPrevVel * vel > 0.0 &&
           Float.abs app.sbPrevVel > 0.35 && Float.abs vel >= 0.55 then
          vel := max (-24.0) (min 24.0 (vel + 0.75 * app.sbPrevVel))
        if finger && Float.abs vel >= 0.025 then
          app := { app with sbCoasting := true, sbVel := vel, sbPrevVel := 0.0, sbPrevMs := 0, sbLastMs := nowMs }
        else
          app := { app with sbCoasting := false, sbVel := 0.0, sbPrevVel := 0.0, sbPrevMs := 0 }
      else
        app ← flushWebScroll app pendingWebScroll
        pendingWebScroll := (0, 0)
        let stopFlags : UInt32 := 1 ||| 4 ||| (if finger then 2 else 0)
        WebView.sendInput app.wv (.scroll 0 0 (wpeMods app.mods) stopFlags)
    | .key sym mods st =>
      -- Ignore raw dead-key / Multi_key presses; composed text arrives as `.text` below.
      if (0xfe50 ≤ sym && sym ≤ 0xfe8f) || sym == 0xff20 then continue
      if sym == 0xffbf && st == .pressed then  -- F2: inline rename hovered or primary-selected sidebar row
        let m ← app.sidebar.get
        if m.visible then
          let targetHit := app.sidebarHover.orElse fun _ =>
            m.primaryTarget.bind fun pt =>
              (m.rowMeta.findIdx? (fun r => r.kind == "mission" && r.target == pt)).map (1000 + ·)
          if let some tgt := targetHit.bind (WpeSidebar.inlineRenameFor m ·) then
            app ← openInlineRename app tgt
            damage := full rt
            continue
      if sym == 0xff1b && st == .pressed then
        let m ← app.sidebar.get
        if !m.multiSelected.isEmpty || !m.cutTargets.isEmpty then
          if !m.cutTargets.isEmpty then
            runJs app.wv "window.__ORB_NATIVE_PROJECT_ACTION__&&window.__ORB_NATIVE_PROJECT_ACTION__(\"cancel-cut\",\"_\");'ok'"
          app.sidebar.set { m with multiSelected := #[], cutTargets := #[] }
          damage := full rt
          continue
      let nextHasNonAsciiText : Bool :=
        match pendingEvs[evIdx + 1]? with
        | some (.text t) => t.utf8ByteSize > 1
        | _ => false
      if st != .released && nextHasNonAsciiText then
        app := { app with textCommittedSyms := sym :: app.textCommittedSyms.erase sym }
        continue
      if st == .released && app.textCommittedSyms.contains sym then
        app := { app with textCommittedSyms := app.textCommittedSyms.erase sym }
        continue
      let (sKey, tgtKey) := (app.routableShell false).routeKey (st != .released) (sym == 0xff1b) false
      app := { app with shellCtrl := sKey }
      if tgtKey == .content then
        WebView.sendInput app.wv (.keysym sym (st != .released) (wpeMods mods))
    | .pointerLeave =>
      for b in webButtonsToReleaseOnLeave app do
        WebView.sendInput app.wv (.pointerButton (Int32.ofInt (app.pointer.1 - sbWi)) (Int32.ofInt app.pointer.2)
          b.toUInt32 false (wpeMods app.mods))
      if app.sidebarHover.isSome then
        damage := full rt
      app := { app with grab := none, pressedHit := none, buttons := [], resizingSidebar := false,
                        sbScrollRem := 0, sbVel := 0.0, sbCoasting := false, sidebarHover := none,
                        pointerInside := false, hoverStale := false,
                        shellCtrl := app.shellCtrl.onBlurOrLeave }
    | .text t =>
      -- Non-ASCII UTF-8 from XKB dead-key / Compose / non-US layouts commits directly through OrbIme.
      if t.utf8ByteSize > 1 then WebView.sendInput app.wv (.imeCommit 0 0 t)
    | .windowFocus f =>
      if !f then
        for b in webButtonsToReleaseOnLeave app do
          WebView.sendInput app.wv (.pointerButton (Int32.ofInt (app.pointer.1 - sbWi)) (Int32.ofInt app.pointer.2)
            b.toUInt32 false (wpeMods app.mods))
        app := { app with mods := 0, buttons := [], grab := none, resizingSidebar := false, textCommittedSyms := [],
                          shellCtrl := app.shellCtrl.onBlurOrLeave }
      WebView.sendInput app.wv (.focus f)
    | .imeBatch before after commit preedit cb ce =>
      if before + after > 0 || !commit.isEmpty then WebView.sendInput app.wv (.imeCommit before after commit)
      WebView.sendInput app.wv (.imePreedit preedit cb ce)
    | .preedit text cb ce => WebView.sendInput app.wv (.imePreedit text cb ce)
    | _ => pure ()
  app ← flushWebScroll app pendingWebScroll
  app := { app with pending := #[] }
  -- Advance native sidebar kinetic inertia at display refresh rate (tau = 380 ms).
  if app.sbCoasting then
    let (app', nowMs) ← stepMono app
    app := app'
    let dtMs : Float := if app.sbLastMs > 0 && nowMs > app.sbLastMs then min 64.0 (Float.ofNat (nowMs - app.sbLastMs)) else 8.0
    if dtMs > 0.0 then
      let decay := Float.exp (-dtMs / 380.0)
      let stepSub : Int := (app.sbVel * dtMs * 64.0).toInt64.toInt
      let nextVel := app.sbVel * decay
      let acc := app.sbScrollRem + stepSub
      let step := acc / 64
      if Float.abs nextVel < 0.012 then
        app := { app with sbCoasting := false, sbVel := 0.0, sbScrollRem := 0, sbLastMs := nowMs }
      else
        app := { app with sbVel := nextVel, sbScrollRem := acc - step * 64, sbLastMs := nowMs }
      if step != 0 then
        let moved ← app.sidebar.modifyGet fun m =>
          let next : Int := (m.scroll : Int) + step
          let clamped := (max 0 (min next (m.limit : Int))).toNat
          (clamped != m.scroll, { m with scroll := clamped, hitsStale := m.hitsStale || clamped != m.scroll })
        if moved then
          damage := damage.orElse fun _ => some ⟨0, 0, (sbW : Int), (rt.vulkan.height : Int)⟩
        else
          app := { app with sbCoasting := false, sbVel := 0.0, sbScrollRem := 0 }
  for msg in ← WebView.pollMessages app.wv do
    let (a, repaint) ← handleMessage app msg sc
    app := a
    if repaint then damage := full rt
  -- A page whose script never returns cannot report itself: ping it while the window is in use.
  let (app', wdNow) ← stepMono app
  app := app'
  if PageWatchdog.shouldPing app.watchdog wdNow app.listening (rt.windowFocused && !suspended) && app.wv.raw != 0 then
    runJs app.wv PageWatchdog.pingJs
    app := { app with watchdog := PageWatchdog.sent app.watchdog wdNow }
  let wd := PageWatchdog.check app.watchdog wdNow
  if wd.hung && !app.watchdog.hung then
    IO.eprintln "orb-desktop --leanui-wpe: the web page stopped answering; showing the Restart notice"
    damage := full rt
  app := { app with watchdog := wd }
  -- Replay an unconfirmed mission selection if the page was still booting or busy on the first send.
  if let some (kind, target, prevPrimary, sentMs, tries) := app.pendingSelect then
    let (app', nowMs) ← stepMono app
    app := app'
    if tries >= 8 then
      app := { app with pendingSelect := none }
      -- Re-fetch canonical rows so any unconfirmed optimistic highlight snaps back to the
      -- webview's real active mission instead of staying stuck on a stale row.
      if !app.demoMode && app.wv.raw != 0 then
        runJs app.wv WpeSidebar.jsFetchRows
    else if nowMs >= sentMs + 250 then
      if app.wv.raw != 0 then
        runJs app.wv (WpeSidebar.jsAction (.select kind target))
      app := { app with pendingSelect := some (kind, target, prevPrimary, nowMs, tries + 1) }
  -- The palette's search field owns text input while it is open (logical pixels, from its card).
  let palNow ← app.palette.get
  let toLogical (r : Rect) : Rect := ⟨r.x * 120 / (sc : Int) + 16, r.y * 120 / (sc : Int) + 12, 1, 20⟩
  let paletteCaret : Option Rect :=
    if palNow.isOpen then some ((palNow.card.map toLogical).getD ⟨0, 0, 1, 20⟩) else none
  app := { app with paletteCaret }
  let sbNow ← app.sidebar.get
  let visible := sbNow.visible
  if visible != m0.visible then
    sbW := sidebarDevW sc visible app.sidebarWidth
    app ← syncWebSize app sbW
    damage := full rt
  let sbWiNow : Int := sidebarDevW sc visible app.sidebarWidth
  if app.hoverStale then
    if let some (x, y) := hoverReplayAt? app sbWiNow palNow.isOpen then
      WebView.sendInput app.wv (.pointerMove (Int32.ofInt x) (Int32.ofInt y) (wpeMods app.mods))
    app := { app with hoverStale := false }
  let sbScrollActive ← do
    if app.sbCoasting then pure true
    else if app.sbLastMs == 0 then pure false
    else
      let (app', now) ← stepMono app
      app := app'
      pure (now >= app.sbLastMs && now - app.sbLastMs < 120)
  let nextHover : Option Nat :=
    if !palNow.isOpen && app.contextMenu.isNone && app.inlineRename.isNone && !app.resizingSidebar &&
       !sbScrollActive && visible && app.grab != some false && app.pointer.1 < sbWiNow &&
       !nearSidebarDivider visible app.sidebarWidth sc app.pointer.1 then
      let (lx, ly) := (app.pointer.1 * 120 / max 1 (sc : Int), app.pointer.2 * 120 / max 1 (sc : Int))
      WpeSidebar.hitAt sbNow lx ly
    else none
  if nextHover != app.sidebarHover then
    let tipTransition :=
      app.sidebarHover.any (fun id => id ≥ 5000000 || (id ≥ 1000 && id < 4000000 && (sbNow.rowMeta[id - 1000]?).any (·.rid == "section:projects"))) ||
      nextHover.any (fun id => id ≥ 5000000 || (id ≥ 1000 && id < 4000000 && (sbNow.rowMeta[id - 1000]?).any (·.rid == "section:projects")))
    if tipTransition then
      damage := full rt
    else
      damage := damage.orElse fun _ => some ⟨0, 0, sbWiNow, (rt.vulkan.height : Int)⟩
  -- Drive sidebar spinner animation (~12 fps) only when focused and a running row intersects the viewport.
  let logicalH : Int := (rt.vulkan.height * 120 / max 1 sc : Nat)
  let runningVisible := WpeSidebar.hasVisibleRunningRow sbNow logicalH
  let mut nextPhase := app.lastSpinnerPhase
  if WpeSidebar.spinnerTimerActive (rt.windowFocused && !suspended) visible sbNow logicalH then
    let (app', now) ← stepMono app
    app := app'
    let phase := (now / 83 % 12) * 5
    if phase != app.lastSpinnerPhase then
      nextPhase := phase
      let spinDmg := WpeSidebar.visibleSpinnerDamage sbNow logicalH sc sbWiNow (rt.vulkan.height : Int)
      damage := damage.orElse fun _ => spinDmg
  let chromeCursor :=
    if app.inlineRename.isSome then
      let (lx, ly) := (app.pointer.1 * 120 / max 1 (sc : Int), app.pointer.2 * 120 / max 1 (sc : Int))
      some (if app.inlineRename.any (·.boxRect.contains lx ly) then 9 else 1)
    else if let some cm := app.contextMenu then
      some (if cm.hovered.isSome || cm.subHovered.isSome then 4 else 1)
    else
      chromeCursorAt palNow sbNow sc app.canBack app.canForward app.grab app.pointer.1 app.pointer.2
        app.sidebarWidth app.resizingSidebar
  app := { app with running := runningVisible, sidebarVisible := visible, chromeCursor, sidebarHover := nextHover, lastSpinnerPhase := nextPhase }
  if (← WebView.fd app.wv).isNone then throw (IO.userError "orb-webview-host exited")
  let (done, keep) := app.retiring.partition fun (_, stamp) => rt.framesRendered ≥ stamp + 2
  for (id, _) in done do WebView.releaseFrame app.wv id
  app := { app with retiring := keep }
  if app.image.isSome && rt.framesRendered == app.takenAt then return (app, damage)
  match ← WebView.acquireFrame app.wv with
  | .none => return (app, damage)
  | f =>
    let gen := app.gen + 1
    let some img := f.toRasterImage gen | return (app, damage)
    let retiring := match app.imageId with
      | some id => app.retiring.push (id, rt.framesRendered)
      | none => app.retiring
    let imageId := match f with
      | .dmabuf id .. => some id
      | _ => none
    if !app.listening then
      runJs app.wv WpeSidebar.jsHoverReplay
      if !app.demoMode then
        runJs app.wv WpeSidebar.jsListen
        runJs app.wv WpeSidebar.jsFetchRows
    return ({ app with image := some img, gen, takenAt := rt.framesRendered, listening := true, imageId, retiring }, full rt)

/-- Build and shape a single context-menu panel (`items` inside logical rect `r`). -/
private def renderMenuPanel (shape : ShapeFn) (atlas : Text.GlyphAtlasCache) (sc : Nat)
    (theme : Theme) (r : Rect) (items : Array WpeSidebar.ContextMenuItem) (hovered : Option Nat) :
    IO (Text.GlyphAtlasCache × Array Prim) := do
  let palC := theme.palette
  let baseStyle := { (Theme.bodyText theme) with sizeSub := pxToSub 12, lineHeightSub := pxToSub 18 }
  let innerW := (r.w - 8).toNat
  let rows : List WidgetNode := items.toList.mapIdx fun i item =>
    if item.isSeparator then
      WidgetNode.box
        (BoxStyle.row 0 |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 6) 0)
          |>.withFixedSize (pxToSub innerW) (pxToSub menuSepH.toNat))
        [WidgetNode.box
          (BoxStyle.row 0 |>.withFixedSize (pxToSub (innerW - 12)) (pxToSub 1) |>.withBg palC.borderSubtle) []]
    else
      let bg := if hovered == some i then withAlpha palC.textPrimary 0x18 else 0x00000000
      let fg := if item.danger then (if theme.isDark then 0xF87171FF else 0xDC2626FF) else palC.textPrimary
      let hasSub := !item.submenu.isEmpty
      let trail : List WidgetNode :=
        if hasSub then [chromeIcon "chevron-right" palC.textMuted 11] else []
      WidgetNode.rrect
        (BoxStyle.row (pxToSub 6) |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 10) 0)
          |>.withFixedSize (pxToSub innerW) (pxToSub menuRowH.toNat))
        bg (CornerRadii.uniform (pxToSub 7)) BorderStyle.none
        ([chromeLabel (pxToSub 18) [LeanUI.Widgets.overlaySynthRun { baseStyle with color := fg } item.label] 1] ++ trail)
  let sh : ShadowStyle := {
    offsetX := 0, offsetY := Int.ofNat (pxToSub 6), blur := pxToSub 16, spread := 0, color := palC.shadowColor
  }
  let menuNode := WidgetNode.box
    (BoxStyle.col 0 |>.withPadding (Edges.xy (pxToSub 4) (pxToSub menuPadY.toNat))
      |>.withFixedSize (pxToSub r.w.toNat) (pxToSub r.h.toNat)
      |>.withBg palC.elevatedSurface
      |>.withRadius (pxToSub 10)
      |>.withBorder theme.borderWidth palC.border
      |>.withShadow sh)
    rows
  let (ac, shaped) ← shape atlas.beginUploads sc menuNode
  let box := layoutNode sc none palC.focusRing (pxToSub r.x.toNat) (pxToSub r.y.toNat)
    (pxToSub r.w.toNat) (pxToSub r.h.toNat) shaped.toLayoutNode
  let out := buildSceneFromLayout sc {} theme shaped box (recordNodes := false)
  return (ac.finishUploads, out.prims)

/-- Tooltip label and logical anchor rectangle when hovering a sidebar `+` button (`"New agent"` / `"New project"`). -/
def sidebarPlusTooltipFor (m : WpeSidebar.Model) (hit : Option Nat) : Option (String × Rect) := do
  let id ← hit
  let (_, r) ← m.hits.find? (·.1 == id)
  if id ≥ 5000000 then
    return ("New agent", r)
  else if id ≥ 1000 && id < 4000000 then
    let row ← m.rowMeta[id - 1000]?
    if row.rid == "section:projects" then
      let btnW := min 22 r.w
      return ("New project", { x := max r.x (r.x + r.w - btnW - 4), y := r.y, w := btnW, h := r.h })
    else
      none
  else
    none

/-- Build and shape a compact floating tooltip pill anchored beside `anchor`. -/
private def renderSidebarTooltip (shape : ShapeFn) (atlas : Text.GlyphAtlasCache) (sc : Nat)
    (theme : Theme) (winW winH : Int) (label : String) (anchor : Rect) :
    IO (Text.GlyphAtlasCache × Array Prim) := do
  let palC := theme.palette
  let txtStyle := { (Theme.bodyText theme) with sizeSub := pxToSub 11, lineHeightSub := pxToSub 16, color := palC.textPrimary }
  let pillW : Int := max 74 ((label.length : Int) * 7 + 16)
  let pillH : Int := 24
  let rawX : Int := anchor.x + anchor.w + 6
  let tipX : Int := max 4 (min (max 4 (winW - pillW - 6)) rawX)
  let tipY : Int := max 4 (min (max 4 (winH - pillH - 4)) (anchor.y + (anchor.h - pillH) / 2))
  let sh : ShadowStyle := {
    offsetX := 0, offsetY := Int.ofNat (pxToSub 3), blur := pxToSub 10, spread := 0, color := palC.shadowColor
  }
  let tipNode := WidgetNode.box
    (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center |>.withPadding (Edges.xy (pxToSub 8) 0)
      |>.withFixedSize (pxToSub pillW.toNat) (pxToSub pillH.toNat)
      |>.withBg palC.elevatedSurface
      |>.withRadius (pxToSub 6)
      |>.withBorder theme.borderWidth palC.border
      |>.withShadow sh)
    [chromeLabel (pxToSub 16) [LeanUI.Widgets.overlaySynthRun txtStyle label]]
  let (ac, shaped) ← shape atlas.beginUploads sc tipNode
  let box := layoutNode sc none palC.focusRing (pxToSub tipX.toNat) (pxToSub tipY.toNat)
    (pxToSub pillW.toNat) (pxToSub pillH.toNat) shaped.toLayoutNode
  let out := buildSceneFromLayout sc {} theme shaped box (recordNodes := false)
  return (ac.finishUploads, out.prims)

def view (shape : ShapeFn) (rt : RuntimeState App) : IO (FrameView × List ScrollRegion) := do
  let (w, h) := (rt.vulkan.width, rt.vulkan.height)
  let sc := rt.wayland.scale120
  let m ← rt.app.sidebar.get
  let sbW := sidebarDevW sc m.visible rt.app.sidebarWidth
  let theme := Theme.withWindowEffects (if m.light then orbLightTheme else orbDarkTheme)
  let palC := theme.palette
  -- Clear transparent so the frosted sidebar preserves its compositor blur alpha; only fill the web pane.
  let webBg : Color := if m.light then 0xFAF8F5FF else 0x141414FF
  let mut scene : Scene := #[.quad ⟨(sbW : Int), 0, ((w - min w sbW : Nat) : Int), (h : Int)⟩ webBg 0 0 0]
  let mut atlas := rt.atlas
  if m.visible then
    let aRef ← IO.mkRef atlas
    let now := max rt.app.shellCtrl.lastClockMs (← IO.monoMsNow)
    let req := WpeSidebar.request m rt.app.sidebarWidth (h * 120 / max 1 sc) sc now
    let fr ← prepareSidebarFrame req aRef rt.app.sidebarCache shape now
      (gtkParity := false) (canBack := rt.app.canBack) (canForward := rt.app.canForward)
      (hoverRow := rt.app.sidebarHover)
    atlas ← aRef.get
    rt.app.sidebar.modify (WpeSidebar.applyHits · fr.hitPayload)
    let divW : Int := max 1 ((sc : Int) / 120)
    let divPrim : Prim := .quad ⟨max 0 ((sbW : Int) - divW), 0, divW, (h : Int)⟩ palC.borderSubtle 0 0 0
    scene := scene ++ #[.clipPush ⟨0, 0, (sbW : Int), (h : Int)⟩] ++ fr.scene.prims ++ #[divPrim, .clipPop]
  if let some img := rt.app.image then
    -- Blit WebView texels 1:1 (top-left anchored, clipped to the live pane) rather than stretching
    -- an in-flight frame across a resized pane via nearest-neighbor, so 1px CSS borders and text
    -- stems never drop or double scanlines.
    let paneW := w - min w sbW
    let blitW := min paneW img.width
    let blitH := min h img.height
    if blitW > 0 && blitH > 0 then
      scene := scene.push (.image 0 ⟨0, 0, (blitW : Int), (blitH : Int)⟩ ⟨(sbW : Int), 0, (blitW : Int), (blitH : Int)⟩ 0 img.generation)
  -- The page watchdog's notice: the page cannot draw while its script hangs, so the shell does.
  if rt.app.watchdog.hung then
    let paneX : Int := (sbW * 120 / max 1 sc : Nat)
    let paneW : Int := ((w - min w sbW) * 120 / max 1 sc : Nat)
    let (nx, ny, nw, nh) := PageWatchdog.noticeRect paneX paneW
    let (_, _, bw, bh) := PageWatchdog.buttonRect paneX paneW
    let txt := { (Theme.bodyText theme) with sizeSub := pxToSub 13, lineHeightSub := pxToSub 18, color := palC.textPrimary }
    let sh : ShadowStyle := {
      offsetX := 0, offsetY := Int.ofNat (pxToSub 3), blur := pxToSub 12, spread := 0, color := palC.shadowColor
    }
    let button := WidgetNode.box
      (BoxStyle.row 0 |>.withAlign .center |>.withJustify .center
        |>.withFixedSize (pxToSub bw.toNat) (pxToSub bh.toNat)
        |>.withBg palC.surface |>.withRadius (pxToSub 6) |>.withBorder theme.borderWidth palC.borderStrong)
      [chromeLabel (pxToSub 18) [LeanUI.Widgets.overlaySynthRun txt "Restart Orb"]]
    -- Padding 10 puts the button where `PageWatchdog.buttonRect` hit-tests it.
    let card := WidgetNode.box
      (BoxStyle.row 0 |>.withAlign .center |>.withJustify .spaceBetween |>.withPadding (Edges.xy (pxToSub 10) 0)
        |>.withFixedSize (pxToSub nw.toNat) (pxToSub nh.toNat)
        |>.withBg palC.elevatedSurface |>.withRadius (pxToSub 8)
        |>.withBorder theme.borderWidth palC.border |>.withShadow sh)
      [chromeLabel (pxToSub 18) [LeanUI.Widgets.overlaySynthRun txt "Orb stopped responding"], button]
    let (ac, shaped) ← shape atlas.beginUploads sc card
    let box := layoutNode sc none palC.focusRing (pxToSub nx.toNat) (pxToSub ny.toNat)
      (pxToSub nw.toNat) (pxToSub nh.toNat) shaped.toLayoutNode
    let out := buildSceneFromLayout sc {} theme shaped box (recordNodes := false)
    atlas := ac.finishUploads
    scene := scene ++ out.prims
  -- Cursor-style inline sidebar row rename editor (1px `--focus-border`, zero outer halo).
  if let some ir := rt.app.inlineRename then
    if m.visible && ir.boxRect.w > 0 && ir.boxRect.h > 0 then
      let r := ir.boxRect
      let runs := ir.editorRuns theme
      let caretNode : WidgetNode :=
        WidgetNode.rrect
          (BoxStyle.row 0 |>.withFixedSize (pxToSub 2) (pxToSub 15))
          palC.textPrimary (CornerRadii.uniform (pxToSub 1)) BorderStyle.none []
      let innerW := max 16 (r.w - 12).toNat
      let content : List WidgetNode :=
        if ir.selectAll && !ir.text.isEmpty && ir.preedit.isEmpty then
          [WidgetNode.rrect
            (BoxStyle.row 0 |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 2) 0))
            palC.accentMuted (CornerRadii.uniform (pxToSub 2)) BorderStyle.none
            [chromeLabel (pxToSub 18) runs]]
        else
          let (before, after) := runs.partition fun run => run.editorStart.getD 0 < ir.caretPos
          let label := fun rs => if List.isEmpty rs then [] else [chromeLabel (pxToSub 18) rs]
          label before ++ (if ir.imeCaret.hidden then [] else [caretNode]) ++ label after
      let inputBox := WidgetNode.rrect
        (BoxStyle.row 0 |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 6) 0)
          |>.withFixedSize (pxToSub r.w.toNat) (pxToSub r.h.toNat))
        palC.surface (CornerRadii.uniform (pxToSub 8))
        (BorderStyle.uniform theme.borderWidth palC.borderStrong)
        [WidgetNode.box
          { (BoxStyle.row 0 |>.withAlign .center |>.withFixedSize (pxToSub innerW) (pxToSub 18)) with clip := true }
          content]
      let (ac, shaped) ← shape atlas.beginUploads sc inputBox
      let box := layoutNode sc none palC.focusRing (pxToSub (max 0 r.x).toNat) (pxToSub (max 0 r.y).toNat)
        (pxToSub r.w.toNat) (pxToSub r.h.toNat) shaped.toLayoutNode
      let out := buildSceneFromLayout sc {} theme shaped box (recordNodes := false)
      atlas := ac.finishUploads
      scene := scene ++ #[.clipPush ⟨0, 0, (sbW : Int), (h : Int)⟩] ++ out.prims ++ #[.clipPop]
  -- Native floating context menu + cascading `Move to ▸` -> `<Project> ▸` submenus.
  if let some cm := rt.app.contextMenu then
    let winW : Int := (w * 120 / max 1 sc : Nat)
    let winH : Int := (h * 120 / max 1 sc : Nat)
    let r := menuRect cm winW winH
    let (ac1, prims1) ← renderMenuPanel shape atlas sc theme r cm.items (cm.hovered.orElse fun _ => cm.subOpen)
    atlas := ac1
    scene := scene ++ prims1
    if let (some sr, some parent) := (subMenuRect cm winW winH, cm.subOpen.bind (cm.items[·]?)) then
      let (ac2, prims2) ← renderMenuPanel shape atlas sc theme sr parent.submenu (cm.subHovered.orElse fun _ => cm.sub2Open)
      atlas := ac2
      scene := scene ++ prims2
      if let (some s2r, some subParent) := (sub2MenuRect cm winW winH, cm.sub2Open.bind (parent.submenu[·]?)) then
        let (ac3, prims3) ← renderMenuPanel shape atlas sc theme s2r subParent.submenu cm.sub2Hovered
        atlas := ac3
        scene := scene ++ prims3
  -- The palette over the whole window, as the GTK shell's overlay.
  let pal ← rt.app.palette.get
  if !pal.isOpen && m.visible && rt.app.contextMenu.isNone && rt.app.inlineRename.isNone then
    let mNow ← rt.app.sidebar.get
    if let some (tipLabel, tipAnchor) := sidebarPlusTooltipFor mNow rt.app.sidebarHover then
      let winW : Int := (w * 120 / max 1 sc : Nat)
      let winH : Int := (h * 120 / max 1 sc : Nat)
      let (acTip, primsTip) ← renderSidebarTooltip shape atlas sc theme winW winH tipLabel tipAnchor
      atlas := acTip
      scene := scene ++ primsTip
  if pal.isOpen then
    let req := WpePalette.request pal (w * 120 / max 1 sc) (h * 120 / max 1 sc) m.light
    let (ac, out) ← buildPaletteScene req atlas shape (scale120 := some sc)
    atlas := ac
    rt.app.palette.set (WpePalette.applyHits pal out)
    scene := scene ++ out.prims
  return ((atlas, 0x00000000, scene, [], []), [])

/-- The cursor over an open context menu, native chrome (palette / divider / sidebar), else the page's cursor over the web pane. -/
def cursorAt (rt : RuntimeState App) : Option UInt32 :=
  if let some cm := rt.app.contextMenu then
    let sc := rt.wayland.scale120
    let winW : Int := (rt.vulkan.width * 120 / max 1 sc : Nat)
    let winH : Int := (rt.vulkan.height * 120 / max 1 sc : Nat)
    let lx : Int := rt.app.pointer.1 * 120 / max 1 (sc : Int)
    let ly : Int := rt.app.pointer.2 * 120 / max 1 (sc : Int)
    if (sub2MenuHitAt cm winW winH lx ly).isSome ||
       (subMenuHitAt cm winW winH lx ly).isSome ||
       (menuHitAt cm winW winH lx ly).isSome then
      some 4
    else
      some 1
  else
    rt.app.chromeCursor.orElse fun _ =>
      let sbW : Int := sidebarDevW rt.wayland.scale120 rt.app.sidebarVisible rt.app.sidebarWidth
      if rt.app.pointer.1 ≥ sbW then some (cursorShapeOf rt.app.cursor) else some 1

/-- Whether the 12 Hz sidebar spinner timer should be armed for the current frame.
    Delegates directly to `WpeSidebar.spinnerAnimationActive` (the same gate used by
    `WpeSidebar.spinnerTimerActive` in `pollFrame`). Independent timer owners
    (`sbCoasting`, `pendingSelect`, `PageWatchdog`) are managed separately in `runWindow`. -/
def spinnerAnimationActive (windowFocused runningVisible sidebarVisible : Bool) : Bool :=
  WpeSidebar.spinnerAnimationActive windowFocused runningVisible sidebarVisible

/-- `Main.shapeWidgetTree`'s type: shapes a widget tree with the window's five fonts. -/
abbrev ShapeWithFonts := Text.GlyphAtlasCache → Text.FontHandle → Text.FontHandle → Text.FontHandle →
  Text.FontHandle → Text.FontHandle → Nat → WidgetNode → IO (Text.GlyphAtlasCache × WidgetNode)

/-- Opens the window and runs it until it is closed. -/
def run (cfg : RuntimeConfig) (shapeWith : ShapeWithFonts) (demoPreset? : Option String := none) : IO UInt32 := do
  if (← IO.getEnv "ORB_UI_ROOT").getD "" == "" && (← IO.getEnv "ORB_DIST_DIR").getD "" == "" then
    IO.eprintln "orb-desktop --leanui-wpe: set ORB_UI_ROOT to the built web UI"
    return 2
  let demoMode := demoPreset?.isSome
  let sidebar ← IO.mkRef ({ visible := !demoMode } : WpeSidebar.Model)
  let sidebarCache ← IO.mkRef ({} : EmbeddedSidebarCache)
  let palette ← IO.mkRef ({} : WpePalette.Model)
  let placeholder : App := { wv := ⟨0⟩, sidebar, sidebarCache, palette, sidebarVisible := !demoMode, demoMode }
  let wl ← Wayland.openWindow "Orb" "orb-desktop" cfg.width cfg.height cfg.scale120
  let (bw, bh) := wl.deviceBufferSize
  let sbW0 := sidebarDevW wl.scale120 (!demoMode) sidebarDefaultW
  let wantZeroCopy := wl.hasLinuxDmabuf && cfg.gpuMode != .disabled && cfg.gpuMode != .lavapipe && cfg.gpuMode != .present
  -- Spawn orb-webview-host (+ orb-locald when not in demo mode) in parallel while Vulkan and FreeType/Fontconfig initialize.
  let wvTask ← IO.asTask (prio := .dedicated) do
    WebView.create (max 1 (bw - min bw sbW0)).toUInt32 (max 1 bh).toUInt32 wl.scale120.toUInt32 wantZeroCopy
  let rt0 ← initRuntimeOn { cfg with title := "Orb" } wl placeholder
  let shape : ShapeFn := fun ac sc n =>
    shapeWith ac rt0.primaryFont rt0.monoFont rt0.boldFont rt0.mediumFont rt0.semiboldFont sc n
  let wv ← IO.ofExcept wvTask.get
  if (← WebView.backendInfo) == .software || (← WebView.fd wv).isNone then
    IO.eprintln "orb-desktop --leanui-wpe: orb-webview-host did not start (set ORB_WEBVIEW_HOST)"
    WebView.destroy wv
    shutdownRuntime rt0
    return 1
  try
    let baseUrl := (← IO.getEnv "ORB_DEV_URL").getD "tauri://localhost/"
    WebView.loadURL wv (appendDemoQuery baseUrl demoPreset?)
    let fd ← WebView.fd wv
    let rt ← try
        runWindow { rt0 with app := { placeholder with wv } } onEvent (view shape) (pollFrame shape)
          (hasProducer := fun _ => true) (images := fun app => app.image.toArray) (extraFd := fd)
          (animationVisible := fun rt =>
            let spinner := spinnerAnimationActive (rt.windowFocused && !rt.wayland.repaintSuspended) rt.app.running rt.app.sidebarVisible
            let tick := needsAnimationTick rt.app.sbCoasting false spinner false
            needsFrame tick rt.app.pendingSelect.isSome (PageWatchdog.needsTimer rt.app.watchdog))
          (animationPeriodMs := fun rt =>
            if rt.app.sbCoasting then 8
            else if rt.app.pendingSelect.isSome ||
              spinnerAnimationActive (rt.windowFocused && !rt.wayland.repaintSuspended) rt.app.running rt.app.sidebarVisible then 83
            else PageWatchdog.checkEveryMs)
          (cursorShape := cursorAt)
          (imeSessionKey := fun app =>
            if app.inlineRename.isSome then "inline-rename"
            else if app.paletteCaret.isSome then "palette"
            else toString app.imeSession)
          (externalTextFocus := fun app =>
            (app.inlineRename.map fun ir => ⟨ir.boxRect.x + 6, ir.boxRect.y, 2, ir.boxRect.h⟩).orElse fun _ =>
            app.paletteCaret.orElse fun _ =>
            app.imeCaret.map fun r => { r with x := r.x + (if app.sidebarVisible then (app.sidebarWidth : Int) else 0) })
          (takeWindowMove := fun app => if app.moveWindow then some { app with moveWindow := false } else none)
          (workPending := fun app => !app.pending.isEmpty)
      catch e =>
        IO.eprintln s!"orb-desktop --leanui-wpe: {e}"
        if let some s := rt0.vulkan.gpuSession then Vk.waitDeviceIdle s.wsi.dev
        return 1
    shutdownRuntime rt
    return 0
  finally
    WebView.destroy wv

/-- Text-input-v3 batches, sidebar cursors, divider resize cursor, `__leanui_loaded` recovery,
    submenu navigation, and inline row rename behave deterministically. -/
def selfTest : IO Unit := do
  let sidebar ← IO.mkRef ({} : WpeSidebar.Model)
  let sidebarCache ← IO.mkRef ({} : EmbeddedSidebarCache)
  let palette ← IO.mkRef ({} : WpePalette.Model)
  let app0 : App := { wv := ⟨0⟩, sidebar, sidebarCache, palette }
  -- Hover replay after the page moved under a still pointer: over the web pane during idle hover
  -- or an active web primary drag (`grab == some false`, `0x110 ∈ buttons`), never while a
  -- sidebar press (`grab == some true`), non-primary web button, the palette or leaving owns it.
  let over : App := { app0 with pointer := (900, 400), pointerInside := true }
  unless hoverReplayAt? over 264 false == some (636, 400) &&
         hoverReplayAt? over 1000 false == none &&
         hoverReplayAt? over 264 true == none &&
         hoverReplayAt? { over with buttons := [0x110], grab := some false } 264 false == some (636, 400) &&
         hoverReplayAt? { over with buttons := [0x110], grab := some true } 264 false == none &&
         hoverReplayAt? { over with buttons := [0x111], grab := some false } 264 false == none &&
         hoverReplayAt? { over with pointerInside := false } 264 false == none &&
         webButtonsToReleaseOnLeave { over with buttons := [0x110], grab := some false } == [0x110] &&
         webButtonsToReleaseOnLeave { over with buttons := [0x110], grab := some true } == [] do
    throw (IO.userError "WpeShell: hoverReplayAt? mismatch")
  let evs : Array Event := #[.imeBatch 0 0 "你" "" 0 0, .preedit "ni" 2 2]
  let owned := applyEventBatch ({ app := app0, lastImeOwner := some externalTextOwner } : RuntimeState App) evs onEvent
  unless owned.app.pending.size == 2 do
    throw (IO.userError s!"WpeShell: IME events did not reach the page ({owned.app.pending.size} of 2)")
  let notOwned := applyEventBatch ({ app := app0 } : RuntimeState App) evs onEvent
  unless notOwned.app.pending.isEmpty do
    throw (IO.userError "WpeShell: IME events reached the page without a focused field")
  let m1 := nextMods 0 0xffe1 0 .pressed
  let m2 := nextMods m1 0x61 3 .pressed
  let m3 := nextMods m2 0xffe1 0 .released
  unless m1 == 1 && m2 == 3 && m3 == 2 && nextMods m3 0x61 0 .released == 2 do
    throw (IO.userError s!"WpeShell: held modifiers {m1} {m2} {m3}")
  let (a1, _) ← handleMessage app0 "{\"command\":\"__leanui_ime\",\"args\":{\"focus\":1,\"session\":7,\"x\":1,\"y\":2,\"w\":1,\"h\":20}}"
  unless a1.imeSession == 7 && a1.imeCaret == some ⟨1, 2, 1, 20⟩ do
    throw (IO.userError "WpeShell: the page's IME focus message was not applied")
  let (aLoaded, _) ← handleMessage { app0 with listening := false } "{\"command\":\"__leanui_loaded\"}"
  unless aLoaded.listening do
    throw (IO.userError "WpeShell: __leanui_loaded did not restore listening state")
  let (dark, _) ← handleMessage app0 "{\"command\":\"__leanui_theme\",\"args\":\"dark\"}"
  let (loaded, _) ← handleMessage dark "{\"command\":\"__leanui_loaded\"}"
  let (light, _) ← handleMessage loaded "{\"command\":\"__leanui_theme\",\"args\":\"light\"}"
  unless loaded.systemTheme == some "dark" && light.systemTheme == some "light" do
    throw (IO.userError "WpeShell: lost system theme across page load or live switch")
  -- Sidebar & divider cursor shapes.
  let sb : WpeSidebar.Model :=
    { rowMeta := #[{ rid := "m:1", kind := "mission", target := "m:1", expandable := false }]
      hits := #[(1000, ⟨8, 80, 200, 30⟩), (119, ⟨160, 4, 24, 24⟩)] }
  let palClosed : WpePalette.Model := {}
  unless chromeCursorAt palClosed sb 192 false false none 48 144 == some 4 do
    throw (IO.userError "WpeShell: clickable sidebar row did not get pointer cursor")
  unless chromeCursorAt palClosed sb 192 false false none 272 16 == some 1 do
    throw (IO.userError "WpeShell: disabled sidebar back button did not get default cursor")
  unless chromeCursorAt palClosed sb 192 true false none 272 16 == some 4 do
    throw (IO.userError "WpeShell: enabled sidebar back button did not get pointer cursor")
  unless chromeCursorAt palClosed sb 192 false false none 16 16 == some 1 do
    throw (IO.userError "WpeShell: empty sidebar area did not get default cursor")
  -- At scale 192 (1.6x), sidebar 220 logical px = 352 device px; within ±4 logical px shows ew-resize (26).
  unless chromeCursorAt palClosed sb 192 false false none 352 100 == some 26 do
    throw (IO.userError "WpeShell: sidebar divider did not get ew-resize cursor")
  unless chromeCursorAt palClosed sb 192 false false none 400 100 == none do
    throw (IO.userError "WpeShell: web pane did not defer cursor to the page")
  let palOpen : WpePalette.Model := { isOpen := true, card := some ⟨100, 50, 400, 300⟩, hits := #[(0, ⟨110, 120, 380, 36⟩)] }
  let (endPal, _, _) := WpePalette.onIme palOpen 0 0 "" "你好" 6 6
  let (middle, _, moved) := WpePalette.onIme endPal 0 0 "" "你好" 3 3
  let (hiddenPal, _, hid) := WpePalette.onIme middle 0 0 "" "你好" (-1) (-1)
  let (shown, _, revealed) := WpePalette.onIme hiddenPal 0 0 "" "你好" 3 3
  let (_, _, unchanged) := WpePalette.onIme shown 0 0 "" "你好" 3 3
  let req := WpePalette.request shown 800 600 false
  unless moved && hid && revealed && !unchanged && (WpePalette.request hiddenPal 800 600 false).imeCaret.hidden &&
      !req.imeCaret.hidden && req.preeditParts == ("你", "好") && shown.gen == palOpen.gen do
    throw (IO.userError "WpeShell: palette preedit cursor or cursor-only damage")
  let (cancelled, _, _) := WpePalette.onKey hiddenPal 0xff1b 0
  let (edited, _, _) := WpePalette.onIme { shown with query := "A你" } 3 0 "😀" "你好" 3 3
  let (deleted, _, _) := WpePalette.onIme edited 4 0 "" "" 0 0
  unless cancelled.isOpen && cancelled.preedit.isEmpty && cancelled.imeCaret == {} &&
      edited.query == "A😀" && edited.imeCaret.scalar == some 1 && edited.gen == shown.gen + 1 &&
      deleted.query == "A" && deleted.gen == edited.gen + 1 && deleted.imeCaret == {} do
    throw (IO.userError "WpeShell: palette surrounding bytes, commit or cancellation")
  unless chromeCursorAt palOpen sb 120 false false none 200 70 == some 9 &&
         chromeCursorAt palOpen sb 120 false false none 200 130 == some 4 &&
         chromeCursorAt palOpen sb 120 false false none 20 20 == some 1 do
    throw (IO.userError "WpeShell: palette cursor shapes mismatch")
  -- Cascading 3-level `Move to ▸` -> `Refinery ▸` -> `lean-stack` geometry + keyboard navigation.
  let refinerySub : Array WpeSidebar.ContextMenuItem :=
    #[{ label := "Refinery (root)", js := "move:refinery" },
      { label := "", isSeparator := true },
      { label := "lean-stack", js := "move:refinery:lean-stack" }]
  let subItems : Array WpeSidebar.ContextMenuItem :=
    #[{ label := "Tests", js := "move:tests" },
      { label := "Refinery", submenu := refinerySub },
      { label := "", isSeparator := true },
      { label := "Move to folder…", js := "picker" }]
  let cm0 : ContextMenu :=
    { x := 40, y := 60, items := #[{ label := "Rename", js := "ren" }, { label := "", isSeparator := true }, { label := "Move to", submenu := subItems }] }
  let (some cm1, none) := stepContextMenuKey cm0 0xff54 | throw (IO.userError "WpeShell: menu Down 1")
  let (some cm2, none) := stepContextMenuKey cm1 0xff54 | throw (IO.userError "WpeShell: menu Down skips separator")
  unless cm1.hovered == some 0 && cm2.hovered == some 2 do
    throw (IO.userError s!"WpeShell: menu Down indices {repr cm1.hovered} {repr cm2.hovered}")
  let (some cm3, none) := stepContextMenuKey cm2 0xff53 | throw (IO.userError "WpeShell: menu Right enters submenu")
  unless cm3.inSub && cm3.subOpen == some 2 && cm3.subHovered == some 0 && (subMenuRect cm3 1200 800).isSome do
    throw (IO.userError "WpeShell: submenu did not open on Right")
  let (some cm4, none) := stepContextMenuKey cm3 0xff54 | throw (IO.userError "WpeShell: submenu Down to Refinery")
  let (some cm5, none) := stepContextMenuKey cm4 0xff53 | throw (IO.userError "WpeShell: Right enters Refinery tertiary submenu")
  unless cm5.inSub2 && cm5.sub2Open == some 1 && cm5.sub2Hovered == some 0 && (sub2MenuRect cm5 1200 800).isSome do
    throw (IO.userError "WpeShell: tertiary project submenu did not open on Right")
  let (some cm6, none) := stepContextMenuKey cm5 0xff54 | throw (IO.userError "WpeShell: tertiary Down skips separator to lean-stack")
  let (none, some chosen) := stepContextMenuKey cm6 0xff0d | throw (IO.userError "WpeShell: tertiary submenu Enter")
  unless chosen.js == "move:refinery:lean-stack" do
    throw (IO.userError s!"WpeShell: unexpected tertiary submenu item {chosen.js}")
  let (some cmBack, none) := stepContextMenuKey cm6 0xff51 | throw (IO.userError "WpeShell: Left exits tertiary submenu")
  unless !cmBack.inSub2 && cmBack.inSub && cmBack.sub2Open.isNone && cmBack.subHovered == some 1 do
    throw (IO.userError "WpeShell: Left did not return focus to Refinery in secondary submenu")
  -- Inline rename editing & optimistic commit.
  let .ok rowsJson := Json.parse "{\"rows\":[{\"row_id\":\"m:1\",\"kind\":\"mission\",\"title\":\"Old\",\"target\":\"m:1\"}],\"scope\":\"s\"}"
    | throw (IO.userError "WpeShell: inline rename fixture")
  sidebar.set (WpeSidebar.applyRows {} rowsJson)
  let ir0 : InlineRenameState :=
    { rowIdx := 0, mode := "mission", id := "m:1", original := "Old", text := "Old", cursor := 3, selectAll := true, boxRect := ⟨30, 38, 160, 24⟩ }
  let style := chromeText orbDarkTheme orbDarkTheme.palette.textPrimary
  let run := LeanUI.Widgets.overlaySynthRun style ir0.text
  let advances := [pxToSub 11, pxToSub 3, pxToSub 8]
  let measured := { run with glyphs := (run.glyphs.zip advances).map fun (g, adv) => { g with xAdvance := adv } }
  let clicked := ir0.clickAtPx [measured] (pxToSub 19)
  unless clicked.cursor == 1 && !clicked.selectAll && subToDevice 192 (221 * 64) == 354 do
    throw (IO.userError "WpeShell: inline rename measured caret or fractional rounding")
  let hidden := clicked.applyIme 0 0 "" "你好" (-1) (-1)
  let composed := hidden.withPreedit "你好" 3 3
  let cjk := { clicked with text := "A你B", cursor := 2 }
  let mixed := cjk.applyIme 3 0 "好" "😀i" 4 4
  let emoji := { clicked with text := "A😀你B", cursor := 2 }
  unless hidden.imeCaret.hidden && hidden.cursor == clicked.cursor && !composed.imeCaret.hidden &&
      mixed.text == "A好B" && mixed.cursor == 2 && mixed.caretPos == 3 &&
      (emoji.applyIme 4 3 "" "" 0 0).text == "AB" && (emoji.applyIme 3 2 "" "" 0 0).text == emoji.text &&
      ({ emoji with cursor := 1 }.applyIme 0 4 "" "" 0 0).text == "A你B" do
    throw (IO.userError "WpeShell: inline hidden caret or multibyte IME batch")
  let parts := composed.editorRuns orbDarkTheme
  let adv := max (pxToSub 6) (style.sizeSub / 2)
  let inside := composed.clickAtPx parts (pxToSub 6 + 2 * adv)
  let beyond := composed.clickAtPx parts (pxToSub 8 + 4 * adv)
  let committed := inlineInsert inside "你"
  unless composed.caretPos == 2 && parts.map (·.editorStart) == [some 0, some 1, some 2, some 3] &&
      inside.cursor == 1 && committed.text == "O你ld" && committed.imeCaret == {} &&
      beyond.cursor == 2 && (inlineInsert beyond "é").text == "Oléd" do
    throw (IO.userError "WpeShell: inline preedit hit mapping")
  let pending := ir0.withPreedit "ni" 1 1
  let .edit restored := inlineOnKey pending 0xff1b 0 | throw (IO.userError "inline preedit cancel")
  unless pending.caretPos == 1 && restored.imeCaret == {} && restored.text == "Old" &&
      restored.selectAll && (inlineInsert pending "你").text == "你" do
    throw (IO.userError "WpeShell: preedit cancellation or replacement")
  let ir1 := inlineInsert ir0 "New!"
  let .edit ir2 := inlineOnKey ir1 0xff08 0 | throw (IO.userError "WpeShell: inline BackSpace")
  unless ir2.text == "New" && !ir2.selectAll do
    throw (IO.userError s!"WpeShell: inline rename edit mismatch ({ir2.text})")
  let _ ← commitInlineRename { app0 with inlineRename := some ir2 } ir2
  unless (← sidebar.get).rowMeta[0]?.map (·.title) == some "New" do
    throw (IO.userError "WpeShell: commitInlineRename did not optimistically update sidebar model")
  -- Dead-key preedit preview & Escape/BackSpace cancellation in inline rename.
  unless Wayland.deadKeyPreview 0xfe51 == "'" && Wayland.deadKeyPreview 0xfe50 == "`" &&
         Wayland.deadKeyPreview 0xfe57 == "\"" && Wayland.deadKeyPreview 0xfe5b == "¸" do
    throw (IO.userError "WpeShell: deadKeyPreview mismatch")
  let irPre := { ir2 with preedit := "'" }
  let .edit irEsc := inlineOnKey irPre 0xff1b 0 | throw (IO.userError "WpeShell: Escape should clear preedit before cancelling rename")
  let .edit irBs  := inlineOnKey irPre 0xff08 0 | throw (IO.userError "WpeShell: BackSpace should clear preedit before deleting text")
  unless irEsc.text == "New" && irEsc.preedit.isEmpty && irBs.text == "New" && irBs.preedit.isEmpty do
    throw (IO.userError "WpeShell: inline rename preedit cancellation mismatch")
  let irAcc := inlineInsert irPre "é"
  unless irAcc.text == "Newé" && irAcc.preedit.isEmpty do
    throw (IO.userError s!"WpeShell: inline rename composed accent mismatch ({irAcc.text})")
  -- Sidebar `+` hover tooltip contract (`"New agent"` on project/folder `+`, `"New project"` on `section:projects`).
  let .ok tipRowsJson := Json.parse
    "{\"rows\":[{\"row_id\":\"section:projects\",\"kind\":\"section\",\"title\":\"Projects\"},{\"row_id\":\"proj:orb\",\"kind\":\"project\",\"title\":\"Orb\"},{\"row_id\":\"m:1\",\"kind\":\"mission\",\"title\":\"Run\",\"target\":\"m:1\"}],\"scope\":\"s\"}"
    | throw (IO.userError "WpeShell: tooltip fixture")
  let mTip := WpeSidebar.applyHits (WpeSidebar.applyRows {} tipRowsJson)
    "0 0\n1000 10 90 200 18\n1001 10 112 200 30\n5001001 182 114 26 26\n1002 10 144 200 30"
  unless (sidebarPlusTooltipFor mTip (some 5001001)).map Prod.fst == some "New agent" &&
         (sidebarPlusTooltipFor mTip (some 1000)).map Prod.fst == some "New project" &&
         (sidebarPlusTooltipFor mTip (some 1001)).isNone &&
         (sidebarPlusTooltipFor mTip (some 1002)).isNone do
    throw (IO.userError "WpeShell: sidebarPlusTooltipFor mismatch")
  -- Wayland `wl_keyboard.repeat_info` + `stepKeyRepeat` (continuous Delete/BackSpace) + touchpad hold brake.
  let (wc0, _) ← Wayland.stepWireEvent {} { proxy := 1, tag := Wayland.tagKeyboard, opcode := 5, args := #[.int 25, .int 400] }
  unless wc0.repeatRate == 25 && wc0.repeatDelay == 400 do
    throw (IO.userError "WpeShell: wl_keyboard.repeat_info parse mismatch")
  let wc1 := { wc0 with repeatKey := some { key := 111, keysym := 0xffff, mods := 0, utf8 := "", nextMs := 1400 } }
  let (_, evEarly) := Wayland.stepKeyRepeat wc1 1399
  let (wc2, evRep1) := Wayland.stepKeyRepeat wc1 1400
  let (wc3, evRep2) := Wayland.stepKeyRepeat wc2 1440
  let repOk := match evRep1.toList, evRep2.toList with
    | [.key 0xffff 0 .repeated], [.key 0xffff 0 .repeated] => true
    | _, _ => false
  unless evEarly.isEmpty && repOk && wc3.repeatKey.map (·.nextMs) == some 1480 do
    throw (IO.userError "WpeShell: stepKeyRepeat Delete repeat schedule mismatch")
  let (wcRel, _) ← Wayland.stepWireEvent wc3 { proxy := 1, tag := Wayland.tagKeyboard, opcode := 3, args := #[.uint 1, .uint 1500, .uint 111, .uint 0] }
  unless wcRel.repeatKey.isNone do
    throw (IO.userError "WpeShell: key release did not cancel repeatKey")
  let (_, evHold) := (← Wayland.stepWireEvent wc0 { proxy := 2, tag := Wayland.tagPointerHold, opcode := 0, args := #[] })
  unless (match evHold.toList with | [.scrollStop false] => true | _ => false) do
    throw (IO.userError "WpeShell: zwp_pointer_gesture_hold_v1.begin did not emit non-finger scrollStop brake")
  -- Viewport-gated spinner animation wakes only when focused, sidebar visible, and running row onscreen.
  unless spinnerAnimationActive true true true &&
         !spinnerAnimationActive false true true &&
         !spinnerAnimationActive true false true &&
         !spinnerAnimationActive true true false do
    throw (IO.userError "WpeShell: spinnerAnimationActive gate mismatch")
  -- Demo CLI/env parsing, argument stripping, and URL query annotation.
  unless parseDemoPreset [] none == none &&
         parseDemoPreset [] (some "1") == some "showcase" &&
         parseDemoPreset [] (some "true") == some "showcase" &&
         parseDemoPreset [] (some "showcase") == some "showcase" &&
         parseDemoPreset [] (some "stress") == some "stress" &&
         parseDemoPreset [] (some "STRESS") == some "stress" &&
         parseDemoPreset [] (some "0") == none &&
         parseDemoPreset [] (some "false") == none &&
         parseDemoPreset ["--demo"] none == some "showcase" &&
         parseDemoPreset ["--demo=showcase"] none == some "showcase" &&
         parseDemoPreset ["--demo=stress"] none == some "stress" &&
         parseDemoPreset ["--demo=1"] none == some "showcase" &&
         parseDemoPreset ["--demo=true"] none == some "showcase" &&
         parseDemoPreset ["--demo=0"] (some "1") == none &&
         parseDemoPreset ["--demo=false"] (some "stress") == none &&
         parseDemoPreset ["--demo", "stress"] none == some "stress" &&
         parseDemoPreset ["--demo", "showcase"] none == some "showcase" &&
         parseDemoPreset ["--demo", "--width", "1280"] none == some "showcase" &&
         parseDemoPreset ["--width", "1280", "--demo", "stress", "--dark"] (some "showcase") == some "stress" do
    throw (IO.userError "WpeShell: parseDemoPreset mismatch")
  unless stripDemoArgs ["--demo"] == [] &&
         stripDemoArgs ["--demo=stress", "--width", "1280"] == ["--width", "1280"] &&
         stripDemoArgs ["--demo", "stress", "--width", "1280"] == ["--width", "1280"] &&
         stripDemoArgs ["--demo", "--width", "1280"] == ["--width", "1280"] &&
         stripDemoArgs ["--width", "1280", "--demo=showcase", "--dark"] == ["--width", "1280", "--dark"] &&
         stripDemoArgs ["--width", "1280"] == ["--width", "1280"] do
    throw (IO.userError "WpeShell: stripDemoArgs mismatch")
  unless appendDemoQuery "tauri://localhost/" none == "tauri://localhost/" &&
         appendDemoQuery "tauri://localhost/" (some "showcase") == "tauri://localhost/?demo=1&preset=showcase" &&
         appendDemoQuery "http://127.0.0.1:1430/" (some "stress") == "http://127.0.0.1:1430/?demo=1&preset=stress" &&
         appendDemoQuery "http://127.0.0.1:1430/?foo=bar" (some "stress") == "http://127.0.0.1:1430/?foo=bar&demo=1&preset=stress" &&
         appendDemoQuery "tauri://localhost/#inbox" (some "showcase") == "tauri://localhost/?demo=1&preset=showcase#inbox" &&
         appendDemoQuery "tauri://localhost/?a=1#inbox" (some "stress") == "tauri://localhost/?a=1&demo=1&preset=stress#inbox" do
    throw (IO.userError "WpeShell: appendDemoQuery mismatch")

end OrbDesktop.WpeShell
