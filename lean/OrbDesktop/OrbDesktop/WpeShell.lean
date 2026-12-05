import LeanUI.Defs
import LeanUI.WebView
import LeanUI.Runtime
import OrbDesktop.EmbeddedSidebar
import OrbDesktop.WpeSidebar
import OrbDesktop.WpePalette

/-!
# `orb-desktop-native --leanui-wpe` (P3 of docs/ui/leanui-wpe.md)

A LeanUI window with Orb's native sidebar on the left and the web UI on the right. The web UI is
rendered by WPE WebKit in `orb-webview-host` (shell mode: `ORB_UI_ROOT` served on
`tauri://localhost`, the Tauri bridge injected, orb-locald started from `ORB_LOCALD_BIN`). No GTK.

- **Web pane**: every new web frame becomes `Prim.image` slot 0 next to the sidebar, imported as a
  DMA-BUF when the Vulkan device can.
- **Sidebar**: the GTK shell's `EmbeddedSidebar` renderer, fed with orb-locald's rows through the
  page (`WpeSidebar`).
- **Input**: pointer, scroll, keys and focus go to the sidebar or to the web view, in device pixels.
- **Idle**: the window sleeps on the compositor and on the host's socket, so an idle page costs
  nothing; it only animates while a sidebar row shows a running spinner.

Window commands (drag, palette) come next; IME and cursors after.
-/
namespace OrbDesktop.WpeShell

open LeanUI
open LeanUI.Runtime

/-- The sidebar's width in logical pixels (the GTK shell's `gtk_widget_set_size_request(220)`). -/
def sidebarLogicalW : Nat := 220

/-- An open right-click context menu over the sidebar (logical px anchor + items). -/
structure ContextMenu where
  x : Int
  y : Int
  items : Array WpeSidebar.ContextMenuItem
  hovered : Option Nat := none
  deriving Inhabited

/-- Logical width and item height of the sidebar right-click menu. -/
private def menuLogicalW : Int := 176
private def menuPadY : Int := 4
private def menuRowH : Int := 28

/-- Clamped menu rectangle in logical pixels inside `(winW, winH)`. -/
def menuRect (m : ContextMenu) (winW winH : Int) : Rect :=
  let mh : Int := menuPadY * 2 + (m.items.size : Int) * menuRowH
  let mx := max 4 (min m.x (winW - menuLogicalW - 4))
  let my := max 4 (min m.y (winH - mh - 4))
  ⟨mx, my, menuLogicalW, mh⟩

/-- Index of the context-menu item at logical `(lx, ly)`, if any. -/
def menuHitAt (m : ContextMenu) (winW winH lx ly : Int) : Option Nat :=
  let r := menuRect m winW winH
  if !r.contains lx ly then none
  else
    let relY := ly - (r.y + menuPadY)
    if relY < 0 then none
    else
      let idx := (relY / menuRowH).toNat
      if idx < m.items.size then some idx else none

structure App where
  wv : WebView.Handle
  image : Option RasterImage := none
  gen : Nat := 0
  /-- Raw input, routed to the sidebar or the web view in `pollFrame`. -/
  pending : Array Event := #[]
  /-- Device size and scale the web view was last given. -/
  sentSize : Nat × Nat × Nat := (0, 0, 0)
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
  canBack : Bool := false
  canForward : Bool := false
  /-- The page's sidebar listener is installed. -/
  listening : Bool := false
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
  /-- Cursor shape (`wp_cursor_shape_device_v1`) over the native sidebar or palette (`none` over the web pane). -/
  chromeCursor : Option UInt32 := none
  /-- Fractional scroll remainder for the native sidebar (in `1/64` logical px) and kinetic inertia state. -/
  sbScrollRem : Int := 0
  sbVel : Float := 0.0
  sbLastMs : Nat := 0
  sbCoasting : Bool := false
  /-- Currently hovered sidebar hit id (for row/button hover highlights & hover `+` icon). -/
  sidebarHover : Option Nat := none
  /-- Last rendered spinner phase (0..55 in steps of 5, ~12 fps) so running icons animate smoothly. -/
  lastSpinnerPhase : Nat := 0
  /-- Open right-click context menu over a sidebar row. -/
  contextMenu : Option ContextMenu := none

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
@[inline] def subToDevice (scale120 : Nat) (v : Int) : Int := v * scale120 / (64 * 120)

/-- Device width of the sidebar (0 when hidden). -/
def sidebarDevW (scale120 : Nat) (visible : Bool) : Nat :=
  if visible then sidebarLogicalW * scale120 / 120 else 0

/-- Cursor shape (`wp_cursor_shape_device_v1`) over the native palette or sidebar at `(dx, dy)` in
    device pixels; `none` when the pointer is over the web pane. -/
def chromeCursorAt (pal : WpePalette.Model) (sb : WpeSidebar.Model) (sc : Nat)
    (canBack canForward : Bool) (grab : Option Bool) (dx dy : Int) : Option UInt32 :=
  if pal.isOpen then
    if pal.hits.any (fun (_, r) => r.contains dx dy) then some 4
    else match pal.card with
      | some c =>
        let inputH : Int := 44 * (sc : Int) / 120
        if dx ≥ c.x && dx < c.x + c.w && dy ≥ c.y && dy < c.y + inputH then some 9 else some 1
      | none => some 1
  else
    let sbWi : Int := sidebarDevW sc sb.visible
    if grab != some false && dx < sbWi then
      let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
      match (WpeSidebar.hitAt sb lx ly).bind (WpeSidebar.actionFor sb · canBack canForward) with
      | some _ => some 4
      | none => some 1
    else
      none

def onEvent (_rt : RuntimeState App) (app : App) (ev : Event) : App × Damage :=
  match ev with
  | .pointerMove .. | .pointerButton .. | .scroll .. | .scrollStop _ | .key .. | .windowFocus _ | .imeBatch .. | .preedit ..
  | .pointerLeave | .text _ =>
    ({ app with pending := app.pending.push ev }, none)
  | _ => (app, none)

private def full (rt : RuntimeState App) : Damage :=
  some ⟨0, 0, (rt.vulkan.width : Int), (rt.vulkan.height : Int)⟩

/-- Runs a page script, ignoring its result (the scripts answer through `orbNative`). -/
private def runJs (wv : WebView.Handle) (js : String) : IO Unit :=
  discard <| (WebView.evalJS wv js).toBaseIO

/-- Carries out what the palette asked: a query, opening an item (the sidebar's page call), or
    the page blur behind it. -/
private def paletteEffect (wv : WebView.Handle) : WpePalette.Effect → IO Unit
  | .js script => runJs wv script
  | .activate kind target => do
    runJs wv (WpePalette.jsBlur false)
    runJs wv (WpeSidebar.jsAction (.select kind target))
  | .blur on => runJs wv (WpePalette.jsBlur on)
  | .none => pure ()

/-- Handles one `orbNative` message from the page; returns whether the window must repaint. -/
private def handleMessage (app : App) (msg : String) (sc : Nat := 120) : IO (App × Bool) := do
  let some (cmd, args) := WpeSidebar.parseMessage msg | return (app, false)
  let flag (k : String) := (args.getObjValAs? Bool k).toOption.getD false
  match cmd with
  | "native_chrome_sync_state" =>
    if let .ok body := args.getStr? then runJs app.wv (WpeSidebar.jsSync body)
    return (app, false)
  | "__leanui_rows" =>
    let m := WpeSidebar.applyRows (← app.sidebar.get) args
    app.sidebar.set m
    let running := (m.lines.splitOn "\n").any fun ln =>
      let f := ln.splitOn "\t"
      liveBadgeKind (f[5]?.getD "") == "loader"
    return ({ app with running }, true)
  | "__leanui_rows_changed" => runJs app.wv WpeSidebar.jsFetchRows; return (app, false)
  | "set_native_sidebar" =>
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
    paletteEffect app.wv e
    return (app, true)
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
  | "window_drag" => return ({ app with moveWindow := true, grab := none, pressedHit := none, buttons := [] }, false)
  | "set_native_history" =>
    return ({ app with canBack := flag "can_back", canForward := flag "can_forward" }, true)
  | _ => return (app, false)

/-- A sidebar action: page calls, or hiding the sidebar itself. -/
private def doAction (app : App) (a : WpeSidebar.Action) : IO Unit :=
  match a with
  | .hideSidebar => do
    app.sidebar.modify ({ · with visible := false })
    runJs app.wv (WpeSidebar.jsAction a)
  | _ => runJs app.wv (WpeSidebar.jsAction a)

/-- Routes queued input, follows the window size, handles page messages, and takes the newest
    web frame. -/
def pollFrame (rt : RuntimeState App) : IO (App × Damage) := do
  let mut app := rt.app
  let sc := rt.wayland.scale120
  let m0 ← app.sidebar.get
  let sbW := sidebarDevW sc m0.visible
  let mut damage : Damage := none
  -- The web view takes the window minus the sidebar.
  let size := (rt.vulkan.width - min rt.vulkan.width sbW, rt.vulkan.height, sc)
  if size != app.sentSize && size.1 > 0 && size.2.1 > 0 then
    WebView.resize app.wv size.1.toUInt32 size.2.1.toUInt32 size.2.2.toUInt32
    app := { app with sentSize := size }
  let sbWi : Int := sbW
  let isFingerScroll : Bool := rt.wayland.axisSource == 1 || rt.wayland.axisSource == 2
  let scrollFlags : UInt32 := 1 ||| (if isFingerScroll then 2 else 0)
  let mut pendingWebScroll : Int × Int := (0, 0)
  let flushWebScroll := fun (app : App) (s : Int × Int) => do
    if s.1 == 0 && s.2 == 0 then return app
    -- Send exact 1/64 logical px (ORB_WV_SCROLL_SUBPX = 1) with finger/wheel source flag (2).
    WebView.sendInput app.wv (.scroll (Int32.ofInt s.1) (Int32.ofInt s.2) (wpeMods app.mods) scrollFlags)
    return app
  for ev in app.pending do
    if !match ev with | .scroll .. => true | _ => false then
      app ← flushWebScroll app pendingWebScroll
      pendingWebScroll := (0, 0)
    -- The palette, while open, takes every key, click, wheel step and hover (`on_key_press`,
    -- `on_press`, `on_scroll`, `on_motion`); Ctrl/Super+Shift+F opens it.
    let pal ← app.palette.get
    -- Held modifiers follow every key, even those the palette takes (its own shortcut's release).
    if let .key sym mods st := ev then app := { app with mods := nextMods app.mods sym mods st }
    let palKey : Option (UInt32 × UInt32 × Bool) := match ev with
      | .key sym mods .pressed => some (sym, mods, false)
      | .key sym mods .repeated => some (sym, mods, true)
      | _ => none
    if let some (sym, mods, isRepeat) := palKey then
      let (m, e, took) := WpePalette.onKey pal sym mods isRepeat
      if took then
        app.palette.set m
        if !pal.isOpen && m.isOpen then
          paletteEffect app.wv (.blur true)
          -- The palette takes the pointer: a drag in progress on the page ends there (its buttons
          -- are released), and the sidebar's press is forgotten.
          if app.grab == some false then
            for b in app.buttons do
              WebView.sendInput app.wv (.pointerButton (Int32.ofInt (app.pointer.1 - sbWi)) (Int32.ofInt app.pointer.2)
                b.toUInt32 false (wpeMods app.mods))
          app := { app with grab := none, buttons := [], pressedHit := none }
        paletteEffect app.wv e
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
        paletteEffect app.wv e
        damage := full rt
      | .imeBatch _ _ commit _ _ _ =>
        let (m, e) := WpePalette.onText pal commit
        app.palette.set m
        paletteEffect app.wv e
        damage := full rt
      | .pointerButton _ _ 0x110 true =>  -- the primary button only, as `on_press`
        let (m, e) := WpePalette.onPress pal app.pointer.1 app.pointer.2
        app.palette.set m
        paletteEffect app.wv e
        damage := full rt
      | .scroll _ _ _ dy =>
        app.palette.set (WpePalette.onScroll pal dy)
        damage := full rt
      | .windowFocus f =>  -- the page still hears about focus changes behind the palette
        if !f then app := { app with mods := 0, buttons := [], grab := none }
        WebView.sendInput app.wv (.focus f)
      | _ => pure ()
      continue
    if let some cm := app.contextMenu then
      let winW : Int := (rt.vulkan.width * 120 / max 1 sc : Nat)
      let winH : Int := (rt.vulkan.height * 120 / max 1 sc : Nat)
      match ev with
      | .pointerMove x y =>
        let (dx, dy) := (subToDevice sc x, subToDevice sc y)
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        let hov := menuHitAt cm winW winH lx ly
        app := { app with pointer := (dx, dy), contextMenu := some { cm with hovered := hov } }
        if hov != cm.hovered then damage := full rt
      | .pointerButton _ _ btn true =>
        let (dx, dy) := app.pointer
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        if btn == 0x110 then
          if let some idx := menuHitAt cm winW winH lx ly then
            if let some item := cm.items[idx]? then
              if let some sym := item.webKey then
                WebView.sendInput app.wv (.keysym sym true 1)
                WebView.sendInput app.wv (.keysym sym false 1)
              else
                runJs app.wv item.js
                app.sidebar.modify fun m => if m.multiSelected.isEmpty then m else { m with multiSelected := #[] }
        app := { app with contextMenu := none, grab := none, buttons := [], pressedHit := none }
        damage := full rt
      | .key 0xff1b _ .pressed =>
        app := { app with contextMenu := none }
        damage := full rt
      | .windowFocus false =>
        app := { app with contextMenu := none, mods := 0, buttons := [], grab := none }
        WebView.sendInput app.wv (.focus false)
        damage := full rt
      | _ => pure ()
      continue
    match ev with
    | .pointerMove x y =>
      let (dx, dy) := (subToDevice sc x, subToDevice sc y)
      app := { app with pointer := (dx, dy) }
      if !(app.grab.getD (dx < sbWi)) then
        WebView.sendInput app.wv (.pointerMove (Int32.ofInt (dx - sbWi)) (Int32.ofInt dy) (wpeMods app.mods))
    | .pointerButton _ _ btn down =>
      let (dx, dy) := app.pointer
      let toSidebar := app.grab.getD (dx < sbWi)
      let buttons := if down then btn :: app.buttons.erase btn else app.buttons.erase btn
      app := { app with buttons, grab := if buttons.isEmpty then none else some toSidebar }
      if toSidebar && down then
        app := { app with sbCoasting := false, sbVel := 0.0 }
      if toSidebar && btn == 0x111 && down then
        let m ← app.sidebar.get
        let (lx, ly) := (dx * 120 / max 1 (sc : Int), dy * 120 / max 1 (sc : Int))
        if let some id := WpeSidebar.hitAt m lx ly then
          let items := WpeSidebar.contextMenuFor m id
          if !items.isEmpty then
            app := { app with contextMenu := some { x := lx, y := ly, items := items.toArray },
                              grab := none, pressedHit := none, buttons := [] }
            damage := full rt
      else if toSidebar && btn == 0x110 then
        let m ← app.sidebar.get
        -- The sidebar's hit regions are in logical pixels.
        let (lx, ly) := (dx * 120 / (sc : Int), dy * 120 / (sc : Int))
        let hit := WpeSidebar.hitAt m lx ly
        -- Like the GTK shell's canvas: a press in the top 35 px outside any button drags the window.
        if down && hit.isNone && ly < 35 then
          -- The compositor takes the pointer (and its release) for the move: drop the local grab.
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
                doAction app a
                damage := full rt
          app := { app with pressedHit := none }
      else if !toSidebar then
        WebView.sendInput app.wv (.pointerButton (Int32.ofInt (dx - sbWi)) (Int32.ofInt dy) btn.toUInt32 down (wpeMods app.mods))
    | .scroll _ _ dx dy =>
      if app.pointer.1 < sbWi then
        -- Roster scroll in logical px with sub-pixel remainder and velocity tracking for kinetic inertia.
        let nowMs ← IO.monoMsNow
        let dtMs : Float := if app.sbLastMs > 0 && nowMs > app.sbLastMs then Float.ofNat (nowMs - app.sbLastMs) else 16.0
        let dyPx : Float := Float.ofInt dy / 64.0
        let nextVel : Float :=
          if isFingerScroll && dtMs >= 4.0 && dtMs <= 120.0 then
            let v := max (-6.0) (min 6.0 (dyPx / dtMs))
            if app.sbLastMs > 0 && nowMs - app.sbLastMs <= 120 then app.sbVel * 0.45 + v * 0.55 else v
          else if dtMs > 120.0 || !isFingerScroll then 0.0
          else app.sbVel
        let acc := app.sbScrollRem + dy
        let step := acc / 64
        app := { app with sbScrollRem := acc - step * 64, sbVel := nextVel, sbLastMs := nowMs, sbCoasting := false }
        if step != 0 then
          app.sidebar.modify fun m =>
            let next : Int := (m.scroll : Int) + step
            { m with scroll := (max 0 (min next (m.limit : Int))).toNat }
          damage := full rt
      else
        pendingWebScroll := (pendingWebScroll.1 + dx, pendingWebScroll.2 + dy)
    | .scrollStop finger =>
      if app.pointer.1 < sbWi then
        let nowMs ← IO.monoMsNow
        let fresh := app.sbLastMs > 0 && nowMs - app.sbLastMs <= 60
        if finger && fresh && Float.abs app.sbVel >= 0.06 then
          app := { app with sbCoasting := true, sbLastMs := nowMs }
        else
          app := { app with sbCoasting := false, sbVel := 0.0 }
      else
        let stopFlags : UInt32 := 1 ||| 4 ||| (if finger then 2 else 0)
        WebView.sendInput app.wv (.scroll 0 0 (wpeMods app.mods) stopFlags)
    | .key sym mods st =>
      if sym == 0xff1b && st == .pressed then
        let m ← app.sidebar.get
        if !m.multiSelected.isEmpty then
          app.sidebar.set { m with multiSelected := #[] }
          damage := full rt
          continue
      WebView.sendInput app.wv (.keysym sym (st != .released) (wpeMods mods))
    | .pointerLeave =>
      if app.sidebarHover.isSome then damage := damage.orElse fun _ => some ⟨0, 0, sbWi, (rt.vulkan.height : Int)⟩
      app := { app with grab := none, pressedHit := none, buttons := [], sbScrollRem := 0, sbVel := 0.0, sbCoasting := false, sidebarHover := none }
    | .text _ => pure ()  -- the page types from its key events
    | .windowFocus f =>
      if !f then app := { app with mods := 0, buttons := [], grab := none }  -- releases are lost unfocused
      WebView.sendInput app.wv (.focus f)
    | .imeBatch before after commit preedit cb ce =>
      if before + after > 0 || !commit.isEmpty then WebView.sendInput app.wv (.imeCommit before after commit)
      WebView.sendInput app.wv (.imePreedit preedit cb ce)
    | .preedit text cb ce => WebView.sendInput app.wv (.imePreedit text cb ce)
    | _ => pure ()
  app ← flushWebScroll app pendingWebScroll
  app := { app with pending := #[] }
  -- Advance native sidebar kinetic inertia at display refresh rate.
  if app.sbCoasting then
    let nowMs ← IO.monoMsNow
    let dtMs : Float := if app.sbLastMs > 0 && nowMs > app.sbLastMs then min 64.0 (Float.ofNat (nowMs - app.sbLastMs)) else 16.0
    if dtMs > 0.0 then
      let decay := Float.exp (-dtMs / 340.0)
      let stepSub : Int := (app.sbVel * dtMs * 64.0).toInt64.toInt
      let nextVel := app.sbVel * decay
      let acc := app.sbScrollRem + stepSub
      let step := acc / 64
      if Float.abs nextVel < 0.015 then
        app := { app with sbCoasting := false, sbVel := 0.0, sbScrollRem := 0, sbLastMs := nowMs }
      else
        app := { app with sbVel := nextVel, sbScrollRem := acc - step * 64, sbLastMs := nowMs }
      if step != 0 then
        let moved ← app.sidebar.modifyGet fun m =>
          let next : Int := (m.scroll : Int) + step
          let clamped := (max 0 (min next (m.limit : Int))).toNat
          (clamped != m.scroll, { m with scroll := clamped })
        if moved then
          damage := damage.orElse fun _ => some ⟨0, 0, sbWi, (rt.vulkan.height : Int)⟩
        else
          app := { app with sbCoasting := false, sbVel := 0.0, sbScrollRem := 0 }
  -- The palette's search field owns text input while it is open (logical pixels, from its card).
  let palNow ← app.palette.get
  let toLogical (r : Rect) : Rect := ⟨r.x * 120 / (sc : Int) + 16, r.y * 120 / (sc : Int) + 12, 1, 20⟩
  let paletteCaret : Option Rect :=
    if palNow.isOpen then some ((palNow.card.map toLogical).getD ⟨0, 0, 1, 20⟩) else none
  app := { app with paletteCaret }
  for msg in ← WebView.pollMessages app.wv do
    let (a, repaint) ← handleMessage app msg sc
    app := a
    if repaint then damage := full rt
  let sbNow ← app.sidebar.get
  let visible := sbNow.visible
  if visible != m0.visible then damage := full rt
  let sbWiNow : Int := sidebarDevW sc visible
  let nextHover : Option Nat :=
    if !palNow.isOpen && app.contextMenu.isNone && visible && app.grab != some false && app.pointer.1 < sbWiNow then
      let (lx, ly) := (app.pointer.1 * 120 / max 1 (sc : Int), app.pointer.2 * 120 / max 1 (sc : Int))
      WpeSidebar.hitAt sbNow lx ly
    else none
  if nextHover != app.sidebarHover then
    damage := damage.orElse fun _ => some ⟨0, 0, sbWiNow, (rt.vulkan.height : Int)⟩
  -- Drive sidebar spinner animation (~12 fps) even when the web pane is idle.
  let mut nextPhase := app.lastSpinnerPhase
  if app.running && visible then
    let now ← IO.monoMsNow
    let phase := (now / 83 % 12) * 5
    if phase != app.lastSpinnerPhase then
      nextPhase := phase
      damage := damage.orElse fun _ => some ⟨0, 0, sbWiNow, (rt.vulkan.height : Int)⟩
  let chromeCursor :=
    if let some cm := app.contextMenu then
      some (if cm.hovered.isSome then 4 else 1)
    else
      chromeCursorAt palNow sbNow sc app.canBack app.canForward app.grab app.pointer.1 app.pointer.2
  app := { app with sidebarVisible := visible, chromeCursor, sidebarHover := nextHover, lastSpinnerPhase := nextPhase }
  -- A dead host closes its socket: end the window rather than poll a closed descriptor.
  if (← WebView.fd app.wv).isNone then throw (IO.userError "orb-webview-host exited")
  -- The frame that stopped sampling a replaced DMA-BUF (and released it to FOREIGN) is the one
  -- rendered at `stamp`; its fence is waited when its slot is reused, two frames later, so the
  -- buffer goes back to WebKit once that third frame was rendered.
  let (done, keep) := app.retiring.partition fun (_, stamp) => rt.framesRendered ≥ stamp + 3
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
    -- The page is up: subscribe to row changes and fetch the rows once.
    if !app.listening then
      runJs app.wv WpeSidebar.jsListen
      runJs app.wv WpeSidebar.jsFetchRows
    return ({ app with image := some img, gen, takenAt := rt.framesRendered, listening := true, imageId, retiring }, full rt)

def view (shape : ShapeFn) (rt : RuntimeState App) : IO (FrameView × List ScrollRegion) := do
  let (w, h) := (rt.vulkan.width, rt.vulkan.height)
  let sc := rt.wayland.scale120
  let m ← rt.app.sidebar.get
  let sbW := sidebarDevW sc m.visible
  -- Clear transparent so the frosted sidebar preserves its compositor blur alpha; only fill the web pane.
  let webBg : Color := if m.light then 0xFAF8F5FF else 0x141414FF
  let mut scene : Scene := #[.quad ⟨(sbW : Int), 0, ((w - min w sbW : Nat) : Int), (h : Int)⟩ webBg 0 0 0]
  let mut atlas := rt.atlas
  if m.visible then
    let aRef ← IO.mkRef atlas
    let now ← IO.monoMsNow
    let req := WpeSidebar.request m sidebarLogicalW (h * 120 / max 1 sc) sc now
    let fr ← prepareSidebarFrame req aRef rt.app.sidebarCache shape now
      (gtkParity := true) (canBack := rt.app.canBack) (canForward := rt.app.canForward)
      (hoverRow := rt.app.sidebarHover)
    atlas ← aRef.get
    rt.app.sidebar.modify (WpeSidebar.applyHits · fr.hitPayload)
    scene := scene ++ #[.clipPush ⟨0, 0, (sbW : Int), (h : Int)⟩] ++ fr.scene.prims ++ #[.clipPop]
  if let some img := rt.app.image then
    scene := scene.push (.image 0 ⟨0, 0, 0, 0⟩ ⟨(sbW : Int), 0, ((w - min w sbW : Nat) : Int), (h : Int)⟩ 0 img.generation)
  -- Native floating context menu for sidebar right-click.
  if let some cm := rt.app.contextMenu then
    let theme := Theme.withWindowEffects (if m.light then orbLightTheme else orbDarkTheme)
    let palC := theme.palette
    let winW : Int := (w * 120 / max 1 sc : Nat)
    let winH : Int := (h * 120 / max 1 sc : Nat)
    let r := menuRect cm winW winH
    let baseStyle := { (Theme.bodyText theme) with sizeSub := pxToSub 12, lineHeightSub := pxToSub 18 }
    let rows : List WidgetNode := cm.items.toList.mapIdx fun i item =>
      let bg := if cm.hovered == some i then withAlpha palC.textPrimary 0x18 else 0x00000000
      let fg := if item.danger then (if theme.isDark then 0xF87171FF else 0xDC2626FF) else palC.textPrimary
      WidgetNode.rrect
        (BoxStyle.row 0 |>.withAlign .center |>.withPadding (Edges.xy (pxToSub 10) 0)
          |>.withFixedSize (pxToSub (menuLogicalW - 8).toNat) (pxToSub menuRowH.toNat))
        bg (CornerRadii.uniform (pxToSub 5)) BorderStyle.none
        [chromeLabel (pxToSub 18) [LeanUI.Widgets.overlaySynthRun { baseStyle with color := fg } item.label]]
    let menuNode := WidgetNode.rrect
      (BoxStyle.col 0 |>.withPadding (Edges.xy (pxToSub 4) (pxToSub menuPadY.toNat))
        |>.withFixedSize (pxToSub r.w.toNat) (pxToSub r.h.toNat))
      palC.elevatedSurface (CornerRadii.uniform (pxToSub 8))
      (BorderStyle.uniform theme.borderWidth palC.border) rows
    let (ac, shaped) ← shape atlas.beginUploads sc menuNode
    let box := layoutNode sc none palC.focusRing (pxToSub r.x.toNat) (pxToSub r.y.toNat) (pxToSub r.w.toNat) (pxToSub r.h.toNat) shaped.toLayoutNode
    let out := buildSceneFromLayout sc {} theme shaped box (recordNodes := false)
    atlas := ac.finishUploads
    scene := scene ++ out.prims
  -- The palette over the whole window, as the GTK shell's overlay.
  let pal ← rt.app.palette.get
  if pal.isOpen then
    let req := WpePalette.request pal (w * 120 / max 1 sc) (h * 120 / max 1 sc) m.light
    let (ac, out) ← buildPaletteScene req atlas shape (scale120 := some sc)
    atlas := ac
    rt.app.palette.set (WpePalette.applyHits pal out)
    scene := scene ++ out.prims
  return ((atlas, 0x00000000, scene, [], []), [])

/-- The cursor over the native chrome (palette / sidebar), else the page's cursor over the web pane. -/
def cursorAt (rt : RuntimeState App) : Option UInt32 :=
  rt.app.chromeCursor.orElse fun _ =>
    let sbW : Int := sidebarDevW rt.wayland.scale120 rt.app.sidebarVisible
    if rt.app.pointer.1 ≥ sbW then some (cursorShapeOf rt.app.cursor) else some 1

/-- `Main.shapeWidgetTree`'s type: shapes a widget tree with the window's five fonts. -/
abbrev ShapeWithFonts := Text.GlyphAtlasCache → Text.FontHandle → Text.FontHandle → Text.FontHandle →
  Text.FontHandle → Text.FontHandle → Nat → WidgetNode → IO (Text.GlyphAtlasCache × WidgetNode)

/-- Opens the window and runs it until it is closed. -/
def run (cfg : RuntimeConfig) (shapeWith : ShapeWithFonts) : IO UInt32 := do
  if (← IO.getEnv "ORB_UI_ROOT").getD "" == "" && (← IO.getEnv "ORB_DIST_DIR").getD "" == "" then
    IO.eprintln "orb-desktop --leanui-wpe: set ORB_UI_ROOT to the built web UI"
    return 2
  let sidebar ← IO.mkRef ({} : WpeSidebar.Model)
  let sidebarCache ← IO.mkRef ({} : EmbeddedSidebarCache)
  let palette ← IO.mkRef ({} : WpePalette.Model)
  let placeholder : App := { wv := ⟨0⟩, sidebar, sidebarCache, palette }
  let rt0 ← openWindowRuntime { cfg with title := "Orb" } "orb-desktop" placeholder
  let shape : ShapeFn := fun ac sc n =>
    shapeWith ac rt0.primaryFont rt0.monoFont rt0.boldFont rt0.mediumFont rt0.semiboldFont sc n
  let zeroCopy := match rt0.vulkan.gpuSession with
    | some s => rt0.vulkan.backend == .vkInstanced && s.wsi.dev.hasDmabufImport
    | none => false
  let sbW := sidebarDevW rt0.wayland.scale120 true
  let wv ← WebView.create (max 1 (rt0.vulkan.width - min rt0.vulkan.width sbW)).toUInt32
    (max 1 rt0.vulkan.height).toUInt32 rt0.wayland.scale120.toUInt32 zeroCopy
  -- `create` falls back to a software stand-in when the host is missing or fails to start.
  if (← WebView.backendInfo) == .software || (← WebView.fd wv).isNone then
    IO.eprintln "orb-desktop --leanui-wpe: orb-webview-host did not start (set ORB_WEBVIEW_HOST)"
    WebView.destroy wv
    shutdownRuntime rt0
    return 1
  try
    WebView.loadURL wv ((← IO.getEnv "ORB_DEV_URL").getD "tauri://localhost/")
    let fd ← WebView.fd wv
    let rt ← try
        runWindow { rt0 with app := { placeholder with wv } } onEvent (view shape) pollFrame
          (hasProducer := fun _ => true) (images := fun app => app.image.toArray) (extraFd := fd)
          (animationVisible := fun rt => rt.app.running || rt.app.sbCoasting)
          (cursorShape := cursorAt)
          (imeSessionKey := fun app => if app.paletteCaret.isSome then "palette" else toString app.imeSession)
          (externalTextFocus := fun app => app.paletteCaret.orElse fun _ =>
            app.imeCaret.map fun r => { r with x := r.x + (if app.sidebarVisible then sidebarLogicalW else 0) })
          (takeWindowMove := fun app => if app.moveWindow then some { app with moveWindow := false } else none)
          -- Input queued by `onEvent` is sent by the next `pollFrame`: do not sleep on it.
          (workPending := fun app => !app.pending.isEmpty)
      catch e =>
        IO.eprintln s!"orb-desktop --leanui-wpe: {e}"
        -- `finally` gives the held DMA-BUFs back to the host: let the GPU finish sampling them first.
        if let some s := rt0.vulkan.gpuSession then Vk.waitDeviceIdle s.wsi.dev
        return 1
    shutdownRuntime rt
    return 0
  finally
    WebView.destroy wv

/-- Text-input-v3 batches reach the page while it owns text input (`externalTextFocus`, recorded
    by the runtime as `externalTextOwner`), and only then. -/
def selfTest : IO Unit := do
  let sidebar ← IO.mkRef ({} : WpeSidebar.Model)
  let sidebarCache ← IO.mkRef ({} : EmbeddedSidebarCache)
  let palette ← IO.mkRef ({} : WpePalette.Model)
  let app0 : App := { wv := ⟨0⟩, sidebar, sidebarCache, palette }
  let evs : Array Event := #[.imeBatch 0 0 "你" "" 0 0, .preedit "ni" 2 2]
  let owned := applyEventBatch ({ app := app0, lastImeOwner := some externalTextOwner } : RuntimeState App) evs onEvent
  unless owned.app.pending.size == 2 do
    throw (IO.userError s!"WpeShell: IME events did not reach the page ({owned.app.pending.size} of 2)")
  let notOwned := applyEventBatch ({ app := app0 } : RuntimeState App) evs onEvent
  unless notOwned.app.pending.isEmpty do
    throw (IO.userError "WpeShell: IME events reached the page without a focused field")
  -- Held modifiers for pointer events: Shift down (before the compositor's update), a Ctrl-key
  -- press reporting Ctrl+Shift, Shift up.
  let m1 := nextMods 0 0xffe1 0 .pressed
  let m2 := nextMods m1 0x61 3 .pressed
  let m3 := nextMods m2 0xffe1 0 .released
  unless m1 == 1 && m2 == 3 && m3 == 2 && nextMods m3 0x61 0 .released == 2 do
    throw (IO.userError s!"WpeShell: held modifiers {m1} {m2} {m3}")
  -- Each focused field is its own IME session, so the runtime resets text input between them.
  let (a1, _) ← handleMessage app0 "{\"command\":\"__leanui_ime\",\"args\":{\"focus\":1,\"session\":7,\"x\":1,\"y\":2,\"w\":1,\"h\":20}}"
  unless a1.imeSession == 7 && a1.imeCaret == some ⟨1, 2, 1, 20⟩ do
    throw (IO.userError "WpeShell: the page's IME focus message was not applied")
  -- Sidebar cursor: clickable row/button gets pointer (4), disabled button or empty space gets default (1),
  -- web pane falls through (`none`) so the page's CSS cursor applies, and open palette never leaks the web cursor.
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
  unless chromeCursorAt palClosed sb 192 false false none 400 100 == none do
    throw (IO.userError "WpeShell: web pane did not defer cursor to the page")
  let palOpen : WpePalette.Model := { isOpen := true, card := some ⟨100, 50, 400, 300⟩, hits := #[(0, ⟨110, 120, 380, 36⟩)] }
  unless chromeCursorAt palOpen sb 120 false false none 200 70 == some 9 &&
         chromeCursorAt palOpen sb 120 false false none 200 130 == some 4 &&
         chromeCursorAt palOpen sb 120 false false none 20 20 == some 1 do
    throw (IO.userError "WpeShell: palette cursor shapes mismatch")

end OrbDesktop.WpeShell
