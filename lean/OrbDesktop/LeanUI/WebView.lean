import LeanUI.FFI
import LeanUI.Defs

/-!
# LeanUI.WebView — Portable WebView widget (WPE WebKit DMA-BUF/Vulkan on Linux, WKWebView/WebView2 ready)

Zero-GTK WebView abstraction owned by LeanUI. On Linux, `lean_ui_webview.c` dynamically probes
`libWPEWebKit-2.0` + `libWPEBackend-fdo-1.0` for zero-copy DMA-BUF → Vulkan composition, with a
deterministic RGBA8 software fallback for headless CI and unit tests.
-/
namespace LeanUI.WebView

inductive BackendKind where
  | wpeDmabuf
  | wpeShm
  | software
  deriving Repr, BEq

inductive InputEvent where
  | pointerMove (x y : Int32) (mods : UInt32 := 0)
  | pointerButton (x y : Int32) (button : UInt32) (pressed : Bool) (mods : UInt32 := 0)
  | scroll (dx dy : Int32) (mods : UInt32 := 0) (flags : UInt32 := 0)
  | key (evdevCode : UInt32) (pressed : Bool) (mods : UInt32 := 0)
  /-- An XKB keysym, as LeanUI's Wayland seat reports keys; the host finds its physical key. -/
  | keysym (sym : UInt32) (pressed : Bool) (mods : UInt32 := 0)
  | focus (focused : Bool)
  /-- One text-input-v3 commit: delete `before`/`after` bytes around the caret, then insert `text`. -/
  | imeCommit (before after : Nat) (text : String)
  /-- The IME's composition text with its cursor byte range; empty ends the composition. -/
  | imePreedit (text : String) (cursorBegin cursorEnd : Int)
  deriving Repr, BEq

inductive Frame where
  | none
  /-- Premultiplied RGBA pixels (the host copied WebKit's buffer into shared memory). -/
  | rgba8 (width height stride : UInt32) (pixels : ByteArray)
  /-- WebKit's own premultiplied DMA-BUF (`create (zeroCopy := true)`): `planes` are
      `(fd, offset, stride)`, valid until `releaseFrame id`. Release it once the GPU no longer
      samples it (its import holds its own fd, but WebKit may draw into the buffer again). The
      host renders the next frame as soon as this one is acquired, so release can lag a few frames. -/
  | dmabuf (id width height fourcc : UInt32) (modifier : UInt64) (planes : Array (UInt32 × UInt32 × UInt32))

structure Handle where
  raw : USize

private def readU32LE (b : ByteArray) (off : Nat) : UInt32 :=
  let b0 := (b.get! off).toUInt32
  let b1 := (b.get! (off + 1)).toUInt32
  let b2 := (b.get! (off + 2)).toUInt32
  let b3 := (b.get! (off + 3)).toUInt32
  b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24)

private def readU64LE (b : ByteArray) (off : Nat) : UInt64 :=
  (readU32LE b off).toUInt64 ||| ((readU32LE b (off + 4)).toUInt64 <<< 32)

def backendInfo : IO BackendKind := do
  match (← LeanUI.FFI.wvBackendInfo) with
  | "wpe-dmabuf" => pure .wpeDmabuf
  | "wpe-shm"    => pure .wpeShm
  | _            => pure .software

/-- Start a web view. With `zeroCopy` the host sends WebKit's DMA-BUFs (`Frame.dmabuf`) instead
    of copying them; ask for it only when the renderer can import them (`VkDeviceCtx.hasDmabufImport`). -/
def create (width height : UInt32) (scale120 : UInt32 := 120) (zeroCopy : Bool := false) : IO Handle := do
  let raw ← LeanUI.FFI.wvCreate width height scale120 (if zeroCopy then 1 else 0)
  pure ⟨raw⟩

/-- The host connection's socket: readable when the host sent a frame or a message, so a window
    loop can sleep on it. `none` for the software stand-in. -/
def fd (h : Handle) : IO (Option UInt32) := do
  let f ← LeanUI.FFI.wvFd h.raw
  return if f == 0xffffffff then none else some f

def destroy (h : Handle) : IO Unit :=
  LeanUI.FFI.wvDestroy h.raw

def resize (h : Handle) (width height : UInt32) (scale120 : UInt32 := 120) : IO Unit :=
  LeanUI.FFI.wvResize h.raw width height scale120

def loadURL (h : Handle) (url : String) : IO Unit :=
  LeanUI.FFI.wvLoad h.raw 0 url

def loadHTML (h : Handle) (html : String) : IO Unit :=
  LeanUI.FFI.wvLoad h.raw 1 html

def evalJS (h : Handle) (script : String) : IO String :=
  LeanUI.FFI.wvEvalJs h.raw 1 script

/-- Fire-and-forget asynchronous JavaScript dispatch over `SOCK_SEQPACKET` (never blocks on WebKit). -/
def execJS (h : Handle) (script : String) : IO Unit :=
  discard <| (LeanUI.FFI.wvEvalJs h.raw 0 script).toBaseIO

def postMessage (h : Handle) (msg : String) : IO Unit :=
  LeanUI.FFI.wvPostMessage h.raw msg

def pollMessages (h : Handle) : IO (List String) := do
  let s ← LeanUI.FFI.wvPollMessages h.raw
  if s.isEmpty then pure [] else pure (s.splitOn "\n")

def sendInput (h : Handle) (ev : InputEvent) : IO Unit :=
  match ev with
  | .pointerMove x y mods => LeanUI.FFI.wvSendInput h.raw 0 x y 0 mods ""
  | .pointerButton x y btn pressed mods =>
      LeanUI.FFI.wvSendInput h.raw 1 x y (btn ||| (if pressed then 0x10000 else 0)) mods ""
  | .scroll dx dy mods flags => LeanUI.FFI.wvSendInput h.raw 2 dx dy flags mods ""
  | .key code pressed mods =>
      LeanUI.FFI.wvSendInput h.raw 3 (Int32.ofNat code.toNat) (if pressed then 1 else 0) 0 mods ""
  | .keysym sym pressed mods =>
      LeanUI.FFI.wvSendInput h.raw 3 (Int32.ofNat sym.toNat) (if pressed then 1 else 0) 1 mods ""
  | .focus f => LeanUI.FFI.wvSendInput h.raw 4 (if f then 1 else 0) 0 0 0 ""
  | .imeCommit before after text =>
      LeanUI.FFI.wvSendInput h.raw 5 (Int32.ofNat before) (Int32.ofNat after) 0 0 text
  | .imePreedit text cb ce => LeanUI.FFI.wvSendInput h.raw 6 (Int32.ofInt cb) (Int32.ofInt ce) 0 0 text

def acquireFrame (h : Handle) : IO Frame := do
  let b ← LeanUI.FFI.wvAcquireFrame h.raw
  if b.size == 0 then return .none
  let kind := b.get! 0
  if kind == 1 && b.size >= 17 then
    let w := readU32LE b 1
    let ht := readU32LE b 5
    let stride := readU32LE b 9
    let pxLen := (readU32LE b 13).toNat
    let pixels := b.extract 17 (17 + pxLen)
    return .rgba8 w ht stride pixels
  else if kind == 2 && b.size >= 29 then
    let n := (readU32LE b 25).toNat
    if b.size < 29 + 12 * n then return .none
    let planes := (List.range n).toArray.map fun i =>
      (readU32LE b (29 + 12 * i), readU32LE b (33 + 12 * i), readU32LE b (37 + 12 * i))
    return .dmabuf (readU32LE b 1) (readU32LE b 5) (readU32LE b 9) (readU32LE b 13) (readU64LE b 17) planes
  else
    return .none

/-- Gives a `.dmabuf` frame back to the host (no-op for an unknown id or another backend). -/
def releaseFrame (h : Handle) (id : UInt32) : IO Unit := LeanUI.FFI.wvReleaseFrame h.raw id

/-- The frame as a `Prim.image` texture at generation `gen` (`none` for `.none`). -/
def Frame.toRasterImage (gen : Nat) : Frame → Option RasterImage
  | .none => Option.none
  | .rgba8 w h _ px => some { width := w.toNat, height := h.toNat, rgba := px, generation := gen }
  | .dmabuf _ w h fourcc modifier planes =>
    some { width := w.toNat, height := h.toNat, rgba := ByteArray.empty, generation := gen,
           dmabuf := some { fourcc, modifier, planes } }

def selfTest : IO Unit := do
  let h ← create 64 32 240
  try
    loadURL h "https://orb.local/mission"
    match (← acquireFrame h) with
    | .rgba8 w ht stride px =>
      if w != 64 || ht != 32 || stride != 256 || px.size != 64 * 32 * 4 then
        throw <| IO.userError s!"webview frame geometry mismatch: {w}x{ht} stride={stride} bytes={px.size}"
    | .dmabuf id w ht _ _ _ =>
      releaseFrame h id
      if w != 64 || ht != 32 then
        throw <| IO.userError s!"webview dmabuf geometry mismatch: {w}x{ht}"
    | .none =>
      throw <| IO.userError "webview expected initial frame after loadURL"
    postMessage h "echo:ping"
    let msgs ← pollMessages h
    if msgs != ["ping"] then
      throw <| IO.userError s!"webview message bridge mismatch: {repr msgs}"
    resize h 128 64 240
    sendInput h (.pointerMove 10 20)
    match (← acquireFrame h) with
    | .rgba8 w ht _ _ => if w != 128 || ht != 64 then throw <| IO.userError "webview resize failed"
    | .dmabuf id w ht _ _ _ =>
      releaseFrame h id
      if w != 128 || ht != 64 then throw <| IO.userError "webview dmabuf resize failed"
    | .none => throw <| IO.userError "webview expected frame after resize/input"
  finally
    destroy h

end LeanUI.WebView
