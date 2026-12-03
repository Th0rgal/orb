import LeanUI.Defs
import LeanUI.WebView
import LeanUI.Runtime

/-!
# `orb-desktop-native --leanui-wpe` (P3 of docs/ui/leanui-wpe.md)

A LeanUI window whose content is Orb's web UI, rendered by WPE WebKit in `orb-webview-host` (shell
mode: `ORB_UI_ROOT` served on `tauri://localhost`, the Tauri bridge injected, orb-locald started
by the host from `ORB_LOCALD_BIN`). No GTK.

- Every new web frame becomes slot 0 of the window's `ImageStore` and one full-window
  `Prim.image`; with a Vulkan device that imports DMA-BUFs the frames are WebKit's own buffers.
- Pointer, scroll, keys and focus go to the web view in device pixels (the host divides by the
  scale); a resize or scale change resizes the web view.
- The window sleeps on the compositor and on the host's socket, so an idle page costs nothing.

The native sidebar, palette and window commands (`orbNative`) come next (P3c); IME and cursors
after (P3d).
-/
namespace OrbDesktop.WpeShell

open LeanUI
open LeanUI.Runtime

structure App where
  wv : WebView.Handle
  image : Option RasterImage := none
  gen : Nat := 0
  pending : Array WebView.InputEvent := #[]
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
  /-- Page messages (`orbNative`), handled from P3c on. -/
  messages : Array String := #[]
  /-- Modifiers held now (LeanUI bits), so pointer events carry Shift/Ctrl/Alt/Super too. -/
  mods : UInt32 := 0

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
@[inline] def subToDevice (scale120 : Nat) (v : Int) : Int32 :=
  Int32.ofInt (v * scale120 / (64 * 120))

def onEvent (rt : RuntimeState App) (app : App) (ev : Event) : App × Damage :=
  let sc := rt.wayland.scale120
  let dev := subToDevice sc
  let push (e : WebView.InputEvent) := ({ app with pending := app.pending.push e }, none)
  let m := wpeMods app.mods
  match ev with
  | .pointerMove x y => push (.pointerMove (dev x) (dev y) m)
  | .pointerButton x y btn down => push (.pointerButton (dev x) (dev y) btn.toUInt32 down m)
  | .scroll _ _ dx dy => push (.scroll (dev dx) (dev dy) m)
  | .key sym mods st =>
    let app := { app with mods := nextMods app.mods sym mods st }
    ({ app with pending := app.pending.push (.keysym sym (st != .released) (wpeMods mods)) }, none)
  | .windowFocus f =>
    let app := if f then app else { app with mods := 0 }  -- releases are lost while unfocused
    ({ app with pending := app.pending.push (.focus f) }, none)
  | _ => (app, none)

/-- Sends queued input, follows the window size, and takes the newest web frame. -/
def pollFrame (rt : RuntimeState App) : IO (App × Damage) := do
  let mut app := rt.app
  let size := (rt.vulkan.width, rt.vulkan.height, rt.wayland.scale120)
  if size != app.sentSize && size.1 > 0 && size.2.1 > 0 then
    WebView.resize app.wv size.1.toUInt32 size.2.1.toUInt32 size.2.2.toUInt32
    app := { app with sentSize := size }
  for e in app.pending do WebView.sendInput app.wv e
  app := { app with pending := #[] }
  let msgs ← WebView.pollMessages app.wv
  if !msgs.isEmpty then app := { app with messages := (app.messages ++ msgs.toArray).extract 0 64 }
  -- A dead host closes its socket: end the window rather than poll a closed descriptor.
  if (← WebView.fd app.wv).isNone then throw (IO.userError "orb-webview-host exited")
  -- The frame that stopped sampling a replaced DMA-BUF (and released it to FOREIGN) is the one
  -- rendered at `stamp`; its fence is waited when its slot is reused, two frames later, so the
  -- buffer goes back to WebKit once that third frame was rendered.
  let (done, keep) := app.retiring.partition fun (_, stamp) => rt.framesRendered ≥ stamp + 3
  for (id, _) in done do WebView.releaseFrame app.wv id
  app := { app with retiring := keep }
  if app.image.isSome && rt.framesRendered == app.takenAt then return (app, none)
  match ← WebView.acquireFrame app.wv with
  | .none => return (app, none)
  | f =>
    let gen := app.gen + 1
    match f.toRasterImage gen with
    | none => return (app, none)
    | some img =>
      let retiring := match app.imageId with
        | some id => app.retiring.push (id, rt.framesRendered)
        | none => app.retiring
      let imageId := match f with
        | .dmabuf id .. => some id
        | _ => none
      return ({ app with image := some img, gen, takenAt := rt.framesRendered, imageId, retiring },
        some ⟨0, 0, (rt.vulkan.width : Int), (rt.vulkan.height : Int)⟩)

def view (rt : RuntimeState App) : IO (FrameView × List ScrollRegion) := do
  let (w, h) := (rt.vulkan.width, rt.vulkan.height)
  let scene : Scene := match rt.app.image with
    | some img => #[.image 0 ⟨0, 0, 0, 0⟩ ⟨0, 0, (w : Int), (h : Int)⟩ 0 img.generation]
    | none => #[.quad ⟨0, 0, (w : Int), (h : Int)⟩ 0x141414FF 0 0 0]
  return ((rt.atlas, 0x141414FF, scene, [], []), [])

/-- Opens the window and runs it until it is closed. -/
def run (cfg : RuntimeConfig) : IO UInt32 := do
  if (← IO.getEnv "ORB_UI_ROOT").getD "" == "" && (← IO.getEnv "ORB_DIST_DIR").getD "" == "" then
    IO.eprintln "orb-desktop --leanui-wpe: set ORB_UI_ROOT to the built web UI"
    return 2
  let placeholder : App := { wv := ⟨0⟩ }
  let rt0 ← Runtime.openWindowRuntime { cfg with title := "Orb" } "orb-desktop" placeholder
  let zeroCopy := match rt0.vulkan.gpuSession with
    | some s => rt0.vulkan.backend == .vkInstanced && s.wsi.dev.hasDmabufImport
    | none => false
  let wv ← WebView.create (max 1 rt0.vulkan.width).toUInt32 (max 1 rt0.vulkan.height).toUInt32
    rt0.wayland.scale120.toUInt32 zeroCopy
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
        runWindow { rt0 with app := { wv } } onEvent view pollFrame
          (hasProducer := fun _ => true) (images := fun app => app.image.toArray) (extraFd := fd)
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

end OrbDesktop.WpeShell
