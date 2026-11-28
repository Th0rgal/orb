import LeanUI.FFI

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
  | scroll (dx dy : Int32) (mods : UInt32 := 0)
  | key (evdevCode : UInt32) (pressed : Bool) (mods : UInt32 := 0)
  | focus (focused : Bool)
  deriving Repr, BEq

inductive Frame where
  | none
  | rgba8 (width height stride : UInt32) (pixels : ByteArray)
  | dmabuf (width height stride : UInt32) (fd : UInt32) (fourcc offset : UInt32) (modifier : UInt64)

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

def create (width height : UInt32) (scale120 : UInt32 := 120) : IO Handle := do
  let raw ← LeanUI.FFI.wvCreate width height scale120
  pure ⟨raw⟩

def destroy (h : Handle) : IO Unit :=
  LeanUI.FFI.wvDestroy h.raw

def resize (h : Handle) (width height : UInt32) (scale120 : UInt32 := 120) : IO Unit :=
  LeanUI.FFI.wvResize h.raw width height scale120

def loadURL (h : Handle) (url : String) : IO Unit :=
  LeanUI.FFI.wvLoad h.raw 0 url

def loadHTML (h : Handle) (html : String) : IO Unit :=
  LeanUI.FFI.wvLoad h.raw 1 html

def evalJS (h : Handle) (script : String) : IO String :=
  LeanUI.FFI.wvEvalJs h.raw script

def postMessage (h : Handle) (msg : String) : IO Unit :=
  LeanUI.FFI.wvPostMessage h.raw msg

def pollMessages (h : Handle) : IO (List String) := do
  let s ← LeanUI.FFI.wvPollMessages h.raw
  if s.isEmpty then pure [] else pure (s.splitOn "\n")

def sendInput (h : Handle) (ev : InputEvent) : IO Unit :=
  match ev with
  | .pointerMove x y mods => LeanUI.FFI.wvSendInput h.raw 0 x y 0 mods
  | .pointerButton x y btn pressed mods =>
      LeanUI.FFI.wvSendInput h.raw 1 x y (btn ||| (if pressed then 0x10000 else 0)) mods
  | .scroll dx dy mods => LeanUI.FFI.wvSendInput h.raw 2 dx dy 0 mods
  | .key code pressed mods =>
      LeanUI.FFI.wvSendInput h.raw 3 (Int32.ofNat code.toNat) (if pressed then 1 else 0) 0 mods
  | .focus f => LeanUI.FFI.wvSendInput h.raw 4 (if f then 1 else 0) 0 0 0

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
  else if kind == 2 && b.size >= 33 then
    return .dmabuf (readU32LE b 1) (readU32LE b 5) (readU32LE b 9)
      (readU32LE b 13) (readU32LE b 17) (readU32LE b 21) (readU64LE b 25)
  else
    return .none

def selfTest : IO Unit := do
  let h ← create 64 32 240
  try
    loadURL h "https://orb.local/mission"
    match (← acquireFrame h) with
    | .rgba8 w ht stride px =>
      if w != 64 || ht != 32 || stride != 256 || px.size != 64 * 32 * 4 then
        throw <| IO.userError s!"webview frame geometry mismatch: {w}x{ht} stride={stride} bytes={px.size}"
    | .dmabuf w ht _ _ _ _ _ =>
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
    | .dmabuf w ht _ _ _ _ _ => if w != 128 || ht != 64 then throw <| IO.userError "webview dmabuf resize failed"
    | .none => throw <| IO.userError "webview expected frame after resize/input"
  finally
    destroy h

end LeanUI.WebView
