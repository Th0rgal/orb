import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.FFI
/-!
# LeanUI.Wayland — Wayland wire-protocol marshaling, extension descriptors, and event decoding

Wraps `LeanUI.FFI` (`c/lean_ui_wayland.c`) with binary `wl_interface` descriptor builders
for `xdg-shell`, `wp-fractional-scale-v1`, `wp-viewporter`, and `zwp-text-input-v3`,
request marshaling helpers, `wlPump` binary event record decoding, XKB key translation,
IME preedit/commit/surrounding-text batching, and the `xdg_toplevel` window: `openWindow` binds
the globals and creates the surface, `present` copies a rendered frame into a `wl_shm` buffer,
and `waitEvents` blocks until the compositor sends something.
-/
namespace LeanUI.Wayland

/-- Little-endian binary encoding helpers for Wayland descriptors and request blobs. -/
@[inline] def pushU32LE (b : ByteArray) (v : UInt32) : ByteArray :=
  b.push v.toUInt8
   |>.push (v >>> 8).toUInt8
   |>.push (v >>> 16).toUInt8
   |>.push (v >>> 24).toUInt8

@[inline] def pushU64LE (b : ByteArray) (v : UInt64) : ByteArray :=
  pushU32LE (pushU32LE b v.toUInt32) (v >>> 32).toUInt32

@[inline] def pushCString (b : ByteArray) (s : String) : ByteArray :=
  (b ++ s.toUTF8).push 0

@[inline] def readU32LE (b : ByteArray) (off : Nat) : UInt32 :=
  if off + 4 ≤ b.size then
    let b0 := b.get! off |>.toUInt32
    let b1 := b.get! (off + 1) |>.toUInt32
    let b2 := b.get! (off + 2) |>.toUInt32
    let b3 := b.get! (off + 3) |>.toUInt32
    b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24)
  else 0

@[inline] def readU64LE (b : ByteArray) (off : Nat) : UInt64 :=
  if off + 8 ≤ b.size then
    let lo := (readU32LE b off).toUInt64
    let hi := (readU32LE b (off + 4)).toUInt64
    lo ||| (hi <<< 32)
  else 0

@[inline] def readI32LE (b : ByteArray) (off : Nat) : Int :=
  let u := readU32LE b off
  if u ≥ 0x80000000 then (u.toNat : Int) - 0x100000000 else (u.toNat : Int)

@[inline] def readI64LE (b : ByteArray) (off : Nat) : Int :=
  let u := readU64LE b off
  if u ≥ 0x8000000000000000 then (u.toNat : Int) - 0x10000000000000000 else (u.toNat : Int)

/-- Convert a Wayland `wl_fixed_t` (`24.8` signed fixed-point) into `LeanUI` `Sub` (`1/64` px). -/
@[inline] def wlFixedToSub (fixed256 : Int) : Int :=
  fixed256 / 4

/-- One Wayland message signature specification (`name`, `signature`, and per-arg `wl_interface*`). -/
structure WlMsgSpec where
  name : String
  signature : String
  types : Array USize := #[]
  deriving Repr

/-- Full binary `wl_interface` specification consumed by `LeanUI.FFI.wlMakeInterface`. -/
structure WlInterfaceSpec where
  name : String
  version : UInt32
  methods : Array WlMsgSpec := #[]
  events : Array WlMsgSpec := #[]
  deriving Repr

private def countSigArgs (sig : String) : Nat :=
  sig.foldl (fun acc c => if c != '?' && (c < '0' || c > '9') then acc + 1 else acc) 0

private def encodeMsgSpec (b : ByteArray) (m : WlMsgSpec) : ByteArray :=
  let b := pushCString (pushCString b m.name) m.signature
  let n := countSigArgs m.signature
  Id.run do
    let mut out := b
    for i in [0:n] do
      let ptr := if h : i < m.types.size then m.types[i] else 0
      out := pushU64LE out ptr.toUInt64
    return out

/-- Encode a `WlInterfaceSpec` into the exact binary format expected by `lean_ui_wl_make_interface`. -/
def encodeInterfaceDesc (spec : WlInterfaceSpec) : ByteArray :=
  let b := pushCString ByteArray.empty spec.name
  let b := pushU32LE (pushU32LE (pushU32LE b spec.version) spec.methods.size.toUInt32) spec.events.size.toUInt32
  let b := spec.methods.foldl encodeMsgSpec b
  spec.events.foldl encodeMsgSpec b

/-- Build a heap-resident `wl_interface*` via `LeanUI.FFI.wlMakeInterface`. -/
def makeInterface (spec : WlInterfaceSpec) : IO USize :=
  FFI.wlMakeInterface (encodeInterfaceDesc spec)

/-- Marshaled request argument value before packing into `(sig, args, blob)`. -/
inductive WlReqArg where
  | int (v : Int)
  | uint (v : UInt32)
  | fixed (v : Int)
  | fd (fd : UInt32)
  | obj (proxy : USize)
  | newId
  | str (s : Option String)
  | bytes (b : Option ByteArray)
  deriving Inhabited

/-- Pack a list of `WlReqArg` into `(sig, args, blob)` and invoke `FFI.wlMarshal`. -/
def marshalRequest (proxy : USize) (opcode : UInt32) (iface : USize) (version : UInt32)
    (flags : UInt32) (tag : UInt64) (reqArgs : Array WlReqArg) : IO USize := do
  let mut sig := ""
  let mut args := ByteArray.empty
  let mut blob := ByteArray.empty
  for a in reqArgs do
    match a with
    | .int v =>
      sig := sig.push 'i'
      let u : UInt64 := if v < 0 then (0x10000000000000000 - ((-v).toNat)).toUInt64 else v.toNat.toUInt64
      args := pushU64LE args u
    | .uint v =>
      sig := sig.push 'u'
      args := pushU64LE args v.toUInt64
    | .fixed v =>
      sig := sig.push 'f'
      let u : UInt64 := if v < 0 then (0x10000000000000000 - ((-v).toNat)).toUInt64 else v.toNat.toUInt64
      args := pushU64LE args u
    | .fd h =>
      sig := sig.push 'h'
      args := pushU64LE args h.toUInt64
    | .obj p =>
      sig := sig.push 'o'
      args := pushU64LE args p.toUInt64
    | .newId =>
      sig := sig.push 'n'
      args := pushU64LE args 0
    | .str none =>
      sig := sig.push 's'
      args := pushU64LE args 0xffffffff
    | .str (some s) =>
      sig := sig.push 's'
      let off := blob.size.toUInt64
      blob := pushCString blob s
      args := pushU64LE args off
    | .bytes none =>
      sig := sig.push 'a'
      args := pushU64LE args 0xffffffff
    | .bytes (some bs) =>
      sig := sig.push 'a'
      let off := blob.size.toUInt64
      blob := pushU32LE blob bs.size.toUInt32 ++ bs
      args := pushU64LE args off
  FFI.wlMarshal proxy opcode iface version flags tag sig args blob

/-- Decoded argument from a `wlPump` event record. -/
inductive WlWireArg where
  | int (v : Int)
  | uint (v : UInt32)
  | fixed (v : Int)
  | fd (fd : UInt32)
  | obj (proxy : USize)
  | newId (proxy : USize)
  | str (s : Option String)
  | array (bytes : ByteArray)
  deriving Inhabited

/-- One raw Wayland event record decoded from `wlPump`. -/
structure WlWireEvent where
  tag : UInt64
  proxy : USize
  opcode : UInt32
  args : Array WlWireArg
  deriving Inhabited

/-- Decode all `WlWireEvent` records from a `ByteArray` returned by `FFI.wlPump`. -/
def decodeWireEvents (buf : ByteArray) : Array WlWireEvent := Id.run do
  let mut out : Array WlWireEvent := #[]
  let mut pos : Nat := 0
  while pos + 24 ≤ buf.size do
    let tag := readU64LE buf pos
    let proxy := (readU64LE buf (pos + 8)).toUSize
    let opcode := readU32LE buf (pos + 16)
    let nArgs := (readU32LE buf (pos + 20)).toNat
    pos := pos + 24
    let mut args : Array WlWireArg := #[]
    for _ in [0:nArgs] do
      if pos < buf.size then
        let kind := Char.ofNat (buf.get! pos).toNat
        pos := pos + 1
        if kind == 'i' || kind == 'f' then
          if pos + 8 ≤ buf.size then
            let v := readI64LE buf pos
            pos := pos + 8
            args := args.push (if kind == 'f' then .fixed v else .int v)
          else pos := buf.size
        else if kind == 'u' then
          if pos + 8 ≤ buf.size then
            let v := (readU64LE buf pos).toUInt32
            pos := pos + 8
            args := args.push (.uint v)
          else pos := buf.size
        else if kind == 'h' then
          if pos + 8 ≤ buf.size then
            let v := (readU64LE buf pos).toUInt32
            pos := pos + 8
            args := args.push (.fd v)
          else pos := buf.size
        else if kind == 'o' || kind == 'n' then
          if pos + 8 ≤ buf.size then
            let p := (readU64LE buf pos).toUSize
            pos := pos + 8
            args := args.push (if kind == 'n' then .newId p else .obj p)
          else pos := buf.size
        else if kind == 's' then
          if pos + 4 ≤ buf.size then
            let len := readU32LE buf pos
            pos := pos + 4
            if len == 0xffffffff then
              args := args.push (.str none)
            else
              let n := len.toNat
              if pos + n ≤ buf.size then
                let slice := buf.extract pos (pos + n)
                pos := pos + n
                args := args.push (.str (some (String.fromUTF8! slice)))
              else pos := buf.size
          else pos := buf.size
        else if kind == 'a' then
          if pos + 4 ≤ buf.size then
            let n := (readU32LE buf pos).toNat
            pos := pos + 4
            if pos + n ≤ buf.size then
              let slice := buf.extract pos (pos + n)
              pos := pos + n
              args := args.push (.array slice)
            else pos := buf.size
          else pos := buf.size
        else
          pos := buf.size
    out := out.push { tag, proxy, opcode, args }
  return out

/-- Proxy tags used to demultiplex `WlWireEvent` records. -/
def tagRegistry : UInt64 := 1
def tagSurface : UInt64 := 2
def tagXdgWmBase : UInt64 := 3
def tagXdgSurface : UInt64 := 4
def tagXdgToplevel : UInt64 := 5
def tagSeat : UInt64 := 6
def tagPointer : UInt64 := 7
def tagKeyboard : UInt64 := 8
def tagFractionalScale : UInt64 := 9
def tagTextInput : UInt64 := 10
def tagDataDevice : UInt64 := 11
def tagDataOffer : UInt64 := 12
def tagFrameCallback : UInt64 := 13
def tagShmBufferA : UInt64 := 14
def tagShmBufferB : UInt64 := 15
def tagPointerHold : UInt64 := 16

/-- Registered core + extension `wl_interface*` pointers for a Wayland session. -/
structure ProtocolInterfaces where
  wlRegistry : USize := 0
  wlCompositor : USize := 0
  wlSurface : USize := 0
  wlShm : USize := 0
  wlSeat : USize := 0
  wlPointer : USize := 0
  wlKeyboard : USize := 0
  wlCallback : USize := 0
  wlShmPool : USize := 0
  wlBuffer : USize := 0
  xdgWmBase : USize := 0
  xdgSurface : USize := 0
  xdgToplevel : USize := 0
  wpFractionalScaleManager : USize := 0
  wpFractionalScale : USize := 0
  wpViewporter : USize := 0
  wpCursorShapeManager : USize := 0
  wpCursorShapeDevice : USize := 0
  wpViewport : USize := 0
  zwpTextInputManager : USize := 0
  zwpTextInput : USize := 0
  zwpPointerGestures : USize := 0
  zwpPointerGestureHold : USize := 0
  deriving Repr, Inhabited

/-- Build extension `wl_interface*` descriptors (`xdg-shell`, `wp-fractional-scale-v1`,
`wp-viewporter`, `zwp-text-input-v3`) and resolve core `libwayland-client` interfaces. -/
def initProtocolInterfaces (loadCore : Bool := true) : IO ProtocolInterfaces := do
  let core (sym : String) : IO USize :=
    if loadCore then
      try FFI.wlCoreInterface sym catch _ => pure 0
    else pure 0
  let wlRegistry ← core "wl_registry_interface"
  let wlCompositor ← core "wl_compositor_interface"
  let wlSurface ← core "wl_surface_interface"
  let wlShm ← core "wl_shm_interface"
  let wlSeat ← core "wl_seat_interface"
  let wlPointer ← core "wl_pointer_interface"
  let wlKeyboard ← core "wl_keyboard_interface"
  let wlCallback ← core "wl_callback_interface"
  let wlShmPool ← core "wl_shm_pool_interface"
  let wlBuffer ← core "wl_buffer_interface"
  let wpCursorShapeDevice ← makeInterface {
    name := "wp_cursor_shape_device_v1"
    version := 1
    methods := #[{ name := "destroy", signature := "" }, { name := "set_shape", signature := "uu" }]
    events := #[]
  }
  let wpCursorShapeManager ← makeInterface {
    name := "wp_cursor_shape_manager_v1"
    version := 1
    methods := #[
      { name := "destroy", signature := "" },
      { name := "get_pointer", signature := "no", types := #[wpCursorShapeDevice, wlPointer] },
      { name := "get_tablet_tool_v2", signature := "no", types := #[wpCursorShapeDevice, 0] }
    ]
    events := #[]
  }
  let xdgToplevel ← makeInterface {
    name := "xdg_toplevel"
    version := 4
    methods := #[
      { name := "destroy", signature := "" },
      { name := "set_parent", signature := "?o", types := #[0] },
      { name := "set_title", signature := "s" },
      { name := "set_app_id", signature := "s" },
      { name := "show_window_menu", signature := "ouii", types := #[0, 0, 0, 0] },
      { name := "move", signature := "ou", types := #[0, 0] },
      { name := "resize", signature := "ouu", types := #[0, 0, 0] },
      { name := "set_max_size", signature := "ii" },
      { name := "set_min_size", signature := "ii" }
    ]
    events := #[
      { name := "configure", signature := "iia" },
      { name := "close", signature := "" },
      { name := "configure_bounds", signature := "ii" },
      { name := "wm_capabilities", signature := "a" }
    ]
  }
  let xdgSurface ← makeInterface {
    name := "xdg_surface"
    version := 4
    methods := #[
      { name := "destroy", signature := "" },
      { name := "get_toplevel", signature := "n", types := #[xdgToplevel] },
      { name := "get_popup", signature := "n?oo", types := #[0, 0, 0] },
      { name := "set_window_geometry", signature := "iiii" },
      { name := "ack_configure", signature := "u" }
    ]
    events := #[
      { name := "configure", signature := "u" }
    ]
  }
  let xdgWmBase ← makeInterface {
    name := "xdg_wm_base"
    version := 4
    methods := #[
      { name := "destroy", signature := "" },
      { name := "create_positioner", signature := "n", types := #[0] },
      { name := "get_xdg_surface", signature := "no", types := #[xdgSurface, wlSurface] },
      { name := "pong", signature := "u" }
    ]
    events := #[
      { name := "ping", signature := "u" }
    ]
  }
  let wpFractionalScale ← makeInterface {
    name := "wp_fractional_scale_v1"
    version := 1
    methods := #[
      { name := "destroy", signature := "" }
    ]
    events := #[
      { name := "preferred_scale", signature := "u" }
    ]
  }
  let wpFractionalScaleManager ← makeInterface {
    name := "wp_fractional_scale_manager_v1"
    version := 1
    methods := #[
      { name := "destroy", signature := "" },
      { name := "get_fractional_scale", signature := "no", types := #[wpFractionalScale, wlSurface] }
    ]
    events := #[]
  }
  let wpViewport ← makeInterface {
    name := "wp_viewport"
    version := 1
    methods := #[
      { name := "destroy", signature := "" },
      { name := "set_source", signature := "ffff" },
      { name := "set_destination", signature := "ii" }
    ]
    events := #[]
  }
  let wpViewporter ← makeInterface {
    name := "wp_viewporter"
    version := 1
    methods := #[
      { name := "destroy", signature := "" },
      { name := "get_viewport", signature := "no", types := #[wpViewport, wlSurface] }
    ]
    events := #[]
  }
  let zwpTextInput ← makeInterface {
    name := "zwp_text_input_v3"
    version := 1
    methods := #[
      { name := "destroy", signature := "" },
      { name := "enable", signature := "" },
      { name := "disable", signature := "" },
      { name := "set_surrounding_text", signature := "sii" },
      { name := "set_text_change_cause", signature := "u" },
      { name := "set_content_type", signature := "uu" },
      { name := "set_cursor_rectangle", signature := "iiii" },
      { name := "commit", signature := "" }
    ]
    events := #[
      { name := "enter", signature := "o", types := #[wlSurface] },
      { name := "leave", signature := "o", types := #[wlSurface] },
      { name := "preedit_string", signature := "?sii" },
      { name := "commit_string", signature := "?s" },
      { name := "delete_surrounding_text", signature := "uu" },
      { name := "done", signature := "u" }
    ]
  }
  let zwpTextInputManager ← makeInterface {
    name := "zwp_text_input_manager_v3"
    version := 1
    methods := #[
      { name := "destroy", signature := "" },
      { name := "get_text_input", signature := "no", types := #[zwpTextInput, wlSeat] }
    ]
    events := #[]
  }
  let zwpPointerGestureHold ← makeInterface {
    name := "zwp_pointer_gesture_hold_v1"
    version := 3
    methods := #[{ name := "destroy", signature := "3" }]
    events := #[
      { name := "begin", signature := "3uuou", types := #[0, 0, wlSurface, 0] },
      { name := "end", signature := "3uui" }
    ]
  }
  let zwpPointerGestures ← makeInterface {
    name := "zwp_pointer_gestures_v1"
    version := 3
    methods := #[
      { name := "get_swipe_gesture", signature := "no", types := #[0, wlPointer] },
      { name := "get_pinch_gesture", signature := "no", types := #[0, wlPointer] },
      { name := "release", signature := "2" },
      { name := "get_hold_gesture", signature := "3no", types := #[zwpPointerGestureHold, wlPointer] }
    ]
    events := #[]
  }
  return {
    wlRegistry, wlCompositor, wlSurface, wlShm, wlSeat, wlPointer, wlKeyboard, wlCallback,
    wlShmPool, wlBuffer, wpCursorShapeManager, wpCursorShapeDevice,
    xdgWmBase, xdgSurface, xdgToplevel, wpFractionalScaleManager, wpFractionalScale,
    wpViewporter, wpViewport, zwpTextInputManager, zwpTextInput,
    zwpPointerGestures, zwpPointerGestureHold
  }

/-- Decoded XKB key translation packet from `FFI.xkbKey` (`13 + utf8_len` bytes). -/
structure XkbKeyPacket where
  keysym : UInt32
  mods : UInt32
  consumed : UInt32
  composeStatus : UInt8
  utf8 : String
  deriving Repr, Inhabited

/-- Underlined preedit preview string displayed while an XKB dead-key / Compose sequence is active. -/
def deadKeyPreview (sym : UInt32) : String :=
  match sym with
  | 0xfe50 => "`"
  | 0xfe51 => "'"
  | 0xfe52 => "^"
  | 0xfe53 => "~"
  | 0xfe54 => "¯"
  | 0xfe55 => "˘"
  | 0xfe56 => "˙"
  | 0xfe57 => "\""
  | 0xfe58 => "˚"
  | 0xfe59 => "˝"
  | 0xfe5a => "ˇ"
  | 0xfe5b => "¸"
  | 0xfe5c => "˛"
  | 0xfe63 => "/"
  | 0xfe6f => "¤"
  | 0xff20 => "·"
  | _ => "'"

/-- Compose a dead-key keysym (`0xfe50..0xfe8f`) with the following printable text when the host
environment lacks a system XKB `Compose` table (`composeStatus == 0`), matching standard `us(intl)`
and macOS `U.S. International - PC` unambiguous fallback pairs. -/
def composeDeadKeyFallback (deadSym : UInt32) (nextSym : UInt32) (nextUtf8 : String) : Option String :=
  if nextSym == 0xff08 || nextSym == 0xff1b then none
  else
    let base := deadKeyPreview deadSym
    if nextSym == 0x20 || nextUtf8 == " " then some base
    else if (0xfe50 ≤ nextSym && nextSym ≤ 0xfe8f) || nextSym == 0xff20 then
      some (base ++ deadKeyPreview nextSym)
    else if nextUtf8.isEmpty then none
    else
      let accented? : Option String := match deadSym, nextUtf8 with
        | 0xfe51, "a" => some "á" | 0xfe51, "e" => some "é" | 0xfe51, "i" => some "í"
        | 0xfe51, "o" => some "ó" | 0xfe51, "u" => some "ú" | 0xfe51, "y" => some "ý"
        | 0xfe51, "c" => some "ç"
        | 0xfe51, "A" => some "Á" | 0xfe51, "E" => some "É" | 0xfe51, "I" => some "Í"
        | 0xfe51, "O" => some "Ó" | 0xfe51, "U" => some "Ú" | 0xfe51, "Y" => some "Ý"
        | 0xfe51, "C" => some "Ç"
        | 0xfe50, "a" => some "à" | 0xfe50, "e" => some "è" | 0xfe50, "i" => some "ì"
        | 0xfe50, "o" => some "ò" | 0xfe50, "u" => some "ù"
        | 0xfe50, "A" => some "À" | 0xfe50, "E" => some "È" | 0xfe50, "I" => some "Ì"
        | 0xfe50, "O" => some "Ò" | 0xfe50, "U" => some "Ù"
        | 0xfe52, "a" => some "â" | 0xfe52, "e" => some "ê" | 0xfe52, "i" => some "î"
        | 0xfe52, "o" => some "ô" | 0xfe52, "u" => some "û"
        | 0xfe52, "A" => some "Â" | 0xfe52, "E" => some "Ê" | 0xfe52, "I" => some "Î"
        | 0xfe52, "O" => some "Ô" | 0xfe52, "U" => some "Û"
        | 0xfe57, "a" => some "ä" | 0xfe57, "e" => some "ë" | 0xfe57, "i" => some "ï"
        | 0xfe57, "o" => some "ö" | 0xfe57, "u" => some "ü" | 0xfe57, "y" => some "ÿ"
        | 0xfe57, "A" => some "Ä" | 0xfe57, "E" => some "Ë" | 0xfe57, "I" => some "Ï"
        | 0xfe57, "O" => some "Ö" | 0xfe57, "U" => some "Ü" | 0xfe57, "Y" => some "Ÿ"
        | 0xfe53, "a" => some "ã" | 0xfe53, "n" => some "ñ" | 0xfe53, "o" => some "õ"
        | 0xfe53, "A" => some "Ã" | 0xfe53, "N" => some "Ñ" | 0xfe53, "O" => some "Õ"
        | _, _ => none
      some (accented?.getD (base ++ nextUtf8))

/-- Decode the byte array returned by `FFI.xkbKey`. -/
def decodeXkbKeyPacket (b : ByteArray) : XkbKeyPacket :=
  if b.size < 13 then
    { keysym := 0, mods := 0, consumed := 0, composeStatus := 0, utf8 := "" }
  else
    let keysym := readU32LE b 0
    let mods := readU32LE b 4
    let consumed := readU32LE b 8
    let composeStatus := b.get! 12
    let utf8Bytes := b.extract 13 b.size
    let trimmed :=
      if utf8Bytes.size > 0 && utf8Bytes.get! (utf8Bytes.size - 1) == 0 then
        utf8Bytes.extract 0 (utf8Bytes.size - 1)
      else utf8Bytes
    { keysym, mods, consumed, composeStatus, utf8 := String.fromUTF8! trimmed }

/-- Pending `zwp_text_input_v3` state accumulated until `done` arrives. -/
structure ImePending where
  delBefore : Nat := 0
  delAfter : Nat := 0
  commit : String := ""
  preedit : String := ""
  cursorBegin : Int := 0
  cursorEnd : Int := 0
  deriving Repr, Inhabited

/-- The two `wl_shm` buffers a window presents from, in one pool mapped at `ptr`. -/
structure ShmBuffers where
  fd : UInt32 := 0
  ptr : USize := 0
  bytes : Nat := 0
  pool : USize := 0
  bufA : USize := 0
  bufB : USize := 0
  w : Nat := 0
  h : Nat := 0
  /-- `true` when `bufB` is the buffer the compositor currently shows. -/
  frontIsB : Bool := true
  bufABusy : Bool := false
  bufBBusy : Bool := false
  /-- Unsynced damage accumulated against `bufA` / `bufB` while it was the off-screen buffer. -/
  bufADirty : Option Rect := none
  bufBDirty : Option Rect := none
  deriving Repr, Inhabited

/-- Proxies and native entry points of an open window. All zero when headless. -/
structure WindowHandles where
  surface : USize := 0
  viewport : USize := 0
  shmGlobal : USize := 0
  cursorManager : USize := 0
  cursorDevice : USize := 0
  pointerGestures : USize := 0
  pointerGesturesVersion : UInt32 := 0
  pointerHold : USize := 0
  seatVersion : UInt32 := 1
  pointer : USize := 0
  keyboard : USize := 0
  textInput : USize := 0
  seat : USize := 0
  toplevel : USize := 0
  fnFlush : USize := 0
  fnDispatch : USize := 0
  fnMmap : USize := 0
  fnMunmap : USize := 0
  fnClose : USize := 0
  fnDisconnect : USize := 0
  fnProxyDestroy : USize := 0
  deriving Repr, Inhabited

/-- Active client-side Wayland key-repeat timer state (`wl_keyboard.repeat_info`). -/
structure RepeatKeyState where
  key    : UInt32
  keysym : UInt32
  mods   : UInt32
  utf8   : String
  nextMs : Nat
  deriving Repr, BEq, Inhabited

/-- Mutable state of a Wayland client session (or headless fallback). -/
structure WaylandClient where
  headless : Bool := true
  display : USize := 0
  ifaces : ProtocolInterfaces := {}
  window : WindowHandles := {}
  shm : ShmBuffers := {}
  /-- Set by the first `xdg_surface.configure`; no buffer may be attached before it. -/
  configured : Bool := false
  /-- True when the Wayland compositor advertises `zwp_linux_dmabuf_v1` or `wl_drm`. -/
  hasLinuxDmabuf : Bool := false
  /-- Active `wl_surface.frame` callback proxy (`0` = none). Always destroyed with `wl_proxy_destroy`. -/
  frameCallbackProxy : USize := 0
  /-- Invariant: `frameCallbackPending == (frameCallbackProxy != 0)`. -/
  frameCallbackPending : Bool := false
  /-- Set on `xdg_surface.configure` so an acked configure bypasses frame-callback deferral once. -/
  configurePendingCommit : Bool := false
  lastViewportW : Nat := 0
  lastViewportH : Nat := 0
  xkbState : USize := 0
  pressedKeysyms : List (UInt32 × UInt32) := []
  /-- Physical keycodes whose press was consumed by XKB dead-key / Compose handling, so release is suppressed too. -/
  suppressedKeys : List UInt32 := []
  /-- True while `xkb_compose_state` has an active dead-key preedit on screen (`composeStatus == 1`). -/
  xkbComposing : Bool := false
  /-- Fallback dead-key keysym when `xkb_compose_table` is unavailable in the host locale (`composeStatus == 0`). -/
  fallbackDeadSym : Option UInt32 := none
  /-- Compositor `wl_keyboard.repeat_info` rate (Hz; `0` disables repeat) and initial delay (ms). -/
  repeatRate : Nat := 25
  repeatDelay : Nat := 600
  /-- Held repeatable key scheduled for client-side Wayland key-repeat delivery. -/
  repeatKey : Option RepeatKeyState := none
  enterSerial : Option UInt32 := none
  /-- Serial of the last pointer button press: an interactive move must quote it. -/
  pressSerial : Option UInt32 := none
  appliedCursor : Option UInt32 := none
  pointerXSub : Int := 0
  pointerYSub : Int := 0
  /-- Last `wl_pointer.axis_source` (`0` wheel, `1` finger, `2` continuous, `3` wheel_tilt); defaults to finger. -/
  axisSource : UInt32 := 1
  pendingW : Nat := 1470
  pendingH : Nat := 923
  scale120 : Nat := 120
  ime : ImePending := {}
  imeEntered : Bool := false
  imeEnabled : Bool := false
  imeCommitSerial : UInt32 := 0
  imeEnableSerial : UInt32 := 0
  deriving Repr, Inhabited

/-- Compute the device buffer dimensions `(bufW, bufH)` using `Kernel.bufferSize`. -/
@[inline] def WaylandClient.deviceBufferSize (c : WaylandClient) : Nat × Nat :=
  (bufferSize c.scale120 c.pendingW, bufferSize c.scale120 c.pendingH)

/-- Compute the logical window size in `Sub` (`1/64` px) using `Kernel.resizeSub`. -/
@[inline] def WaylandClient.logicalSubSize (c : WaylandClient) : Nat × Nat :=
  (resizeSub c.pendingW, resizeSub c.pendingH)

/-- Connect to `$WAYLAND_DISPLAY` if available; otherwise fall back cleanly to headless mode. -/
def connectOrHeadless (forceHeadless : Bool := false) (initW : Nat := 1470) (initH : Nat := 923)
    (initScale120 : Nat := 120) : IO WaylandClient := do
  let ifaces ← initProtocolInterfaces (!forceHeadless)
  if forceHeadless then
    return { headless := true, display := 0, ifaces, pendingW := initW, pendingH := initH, scale120 := initScale120 }
  try
    let disp ← FFI.wlConnect
    if disp == 0 then
      return { headless := true, display := 0, ifaces, pendingW := initW, pendingH := initH, scale120 := initScale120 }
    return { headless := false, display := disp, ifaces, pendingW := initW, pendingH := initH, scale120 := initScale120 }
  catch _ =>
    return { headless := true, display := 0, ifaces, pendingW := initW, pendingH := initH, scale120 := initScale120 }

@[inline] private def WlWireEvent.arg? (ev : WlWireEvent) (i : Nat) : Option WlWireArg :=
  ev.args[i]?

/-- Whether the text XKB produced for a key press is typed text: no Ctrl, Alt or Logo
(bits 1-3 of `mods`) held and no control character (Return, BackSpace, Escape, Tab, Delete). -/
def isPrintableKeyText (mods : UInt32) (utf8 : String) : Bool :=
  mods &&& 0xE == 0 && utf8.all (fun ch => ch.toNat ≥ 0x20 && ch.toNat != 0x7f)

/-- Call a native function of up to six integer or pointer arguments. -/
private def nativeCall (fn : USize) (a0 a1 a2 a3 a4 a5 : UInt64 := 0) : IO UInt64 :=
  FFI.call fn (pushU64LE (pushU64LE (pushU64LE (pushU64LE (pushU64LE (pushU64LE ByteArray.empty a0) a1) a2) a3) a4) a5)

private def requireSym (lib sym : String) : IO USize := do
  let fn ← FFI.dlSym lib sym
  if fn == 0 then throw (IO.userError s!"symbol {sym} not found")
  return fn

/-- Open an `xdg_toplevel` window on `$WAYLAND_DISPLAY`. Fails when there is no compositor or
it lacks `wl_compositor` v4, `wl_shm`, `xdg_wm_base` or `wp_viewporter`. The surface is committed
without a buffer; the caller waits for `configured` before the first `present`. -/
def openWindow (title appId : String) (initW initH initScale120 : Nat) : IO WaylandClient := do
  let ifaces ← initProtocolInterfaces true
  let disp ← FFI.wlConnect
  let wl := "libwayland-client.so.0"
  let fnRoundtrip ← requireSym wl "wl_display_roundtrip"
  let fnFlush ← requireSym wl "wl_display_flush"
  let fnDispatch ← requireSym wl "wl_display_dispatch"
  let fnDisconnect ← requireSym wl "wl_display_disconnect"
  let fnProxyDestroy ← requireSym wl "wl_proxy_destroy"
  let fnMmap ← requireSym "" "mmap"
  let fnMunmap ← requireSym "" "munmap"
  let fnClose ← requireSym "" "close"
  let registry ← marshalRequest disp 1 ifaces.wlRegistry 1 0 tagRegistry #[.newId]
  let _ ← nativeCall fnRoundtrip disp.toUInt64
  let mut globals : Array (String × UInt32 × UInt32) := #[]
  for ev in decodeWireEvents (← FFI.wlPump disp) do
    if ev.tag == tagRegistry && ev.opcode == (0 : UInt32) then
      if let (some (WlWireArg.uint name), some (WlWireArg.str (some iface)), some (WlWireArg.uint ver)) :=
          (ev.arg? 0, ev.arg? 1, ev.arg? 2) then
        globals := globals.push (iface, name, ver)
  let bind (name : String) (iface : USize) (maxVer minVer : UInt32) (tag : UInt64) (required : Bool) :
      IO (USize × UInt32) := do
    match globals.find? (·.1 == name) with
    | some (_, id, ver) =>
      if ver < minVer then throw (IO.userError s!"compositor offers {name} v{ver}, v{minVer} is required")
      let v := min ver maxVer
      return (← marshalRequest registry 0 iface v 0 tag #[.uint id, .str (some name), .uint v, .newId], v)
    | none =>
      if required then throw (IO.userError s!"compositor does not offer {name}")
      return (0, 0)
  let hasLinuxDmabuf : Bool :=
    globals.any fun g => g.1 == "zwp_linux_dmabuf_v1" || g.1 == "wl_drm"
  let (compositor, _) ← bind "wl_compositor" ifaces.wlCompositor 4 4 0 true
  let (shmGlobal, _) ← bind "wl_shm" ifaces.wlShm 1 1 0 true
  let (wmBase, xdgVersion) ← bind "xdg_wm_base" ifaces.xdgWmBase 4 1 tagXdgWmBase true
  let (viewporter, _) ← bind "wp_viewporter" ifaces.wpViewporter 1 1 0 true
  let (scaleMgr, _) ← bind "wp_fractional_scale_manager_v1" ifaces.wpFractionalScaleManager 1 1 0 false
  let (cursorManager, _) ← bind "wp_cursor_shape_manager_v1" ifaces.wpCursorShapeManager 1 1 0 false
  let (pointerGestures, pointerGesturesVersion) ← bind "zwp_pointer_gestures_v1" ifaces.zwpPointerGestures 3 1 0 false
  let (seat, seatVersion) ← bind "wl_seat" ifaces.wlSeat 5 1 tagSeat false
  let (manager, _) ← bind "zwp_text_input_manager_v3" ifaces.zwpTextInputManager 1 1 0 false
  let textInput ← if seat != 0 && manager != 0 then
    marshalRequest manager 1 ifaces.zwpTextInput 1 0 tagTextInput #[.newId, .obj seat]
    else pure 0
  let surface ← marshalRequest compositor 0 ifaces.wlSurface 4 0 tagSurface #[.newId]
  let viewport ← marshalRequest viewporter 1 ifaces.wpViewport 1 0 0 #[.newId, .obj surface]
  if scaleMgr != 0 then
    let _ ← marshalRequest scaleMgr 1 ifaces.wpFractionalScale 1 0 tagFractionalScale #[.newId, .obj surface]
  let xdgSurface ← marshalRequest wmBase 2 ifaces.xdgSurface xdgVersion 0 tagXdgSurface #[.newId, .obj surface]
  let toplevel ← marshalRequest xdgSurface 1 ifaces.xdgToplevel xdgVersion 0 tagXdgToplevel #[.newId]
  let _ ← marshalRequest toplevel 2 0 xdgVersion 0 0 #[.str (some title)]
  let _ ← marshalRequest toplevel 3 0 xdgVersion 0 0 #[.str (some appId)]
  let _ ← marshalRequest toplevel 8 0 xdgVersion 0 0 #[.int 720, .int 480]
  let _ ← marshalRequest surface 6 0 4 0 0 #[]
  return {
    headless := false, display := disp, ifaces, hasLinuxDmabuf
    window := { surface, viewport, shmGlobal, cursorManager, pointerGestures, pointerGesturesVersion, seatVersion, textInput, seat, toplevel, fnFlush, fnDispatch, fnMmap, fnMunmap, fnClose, fnDisconnect, fnProxyDestroy }
    pendingW := initW, pendingH := initH, scale120 := initScale120 }

/-- Destroy any live `wl_callback` proxy via `wl_proxy_destroy` (NEVER `WL_MARSHAL_FLAG_DESTROY`,
since `wl_callback` has 0 client requests) and clear `frameCallbackPending`. -/
def cancelFrameCallback (c : WaylandClient) : IO WaylandClient := do
  if c.frameCallbackProxy != 0 && c.window.fnProxyDestroy != 0 then
    let _ ← nativeCall c.window.fnProxyDestroy c.frameCallbackProxy.toUInt64
  return { c with frameCallbackProxy := 0, frameCallbackPending := false }

/-- Request a `wl_surface.frame` pacing callback (opcode 3) if none is currently pending.
Intended to be called right before `vkQueuePresentKHR` or `wl_surface.commit`. -/
def requestFrameCallback (c : WaylandClient) : IO WaylandClient := do
  if c.headless || c.window.surface == 0 || c.ifaces.wlCallback == 0 || c.frameCallbackPending then
    return c
  let cb ← marshalRequest c.window.surface 3 c.ifaces.wlCallback 1 0 tagFrameCallback #[.newId]
  if cb == 0 then return c
  return { c with frameCallbackProxy := cb, frameCallbackPending := true, configurePendingCommit := false }

/-- Synchronize `wp_viewport.set_destination(pendingW, pendingH)` (opcode 2) whenever the logical
viewport changed; Mesa WSI's `wl_surface.commit()` inside `vkQueuePresentKHR` applies it atomically. -/
def syncViewportDestination (c : WaylandClient) : IO WaylandClient := do
  if c.headless || c.window.viewport == 0 then return c
  if c.lastViewportW == c.pendingW && c.lastViewportH == c.pendingH then return c
  let _ ← marshalRequest c.window.viewport 2 0 1 0 0 #[.int c.pendingW, .int c.pendingH]
  return { c with lastViewportW := c.pendingW, lastViewportH := c.pendingH }

/-- Cursor shape requests are valid only for the most recent enter on this surface. -/
def syncCursor (c : WaylandClient) (shape : UInt32) : IO WaylandClient := do
  let some serial := c.enterSerial | return c
  if c.window.cursorDevice == 0 || c.appliedCursor == some shape then return c
  discard <| marshalRequest c.window.cursorDevice 1 0 1 0 0 #[.uint serial, .uint shape]
  let _ ← nativeCall c.window.fnFlush c.display.toUInt64
  return { c with appliedCursor := some shape }

def syncTextFocus (c : WaylandClient) (focused : Bool) : IO WaylandClient := do
  if c.window.textInput == 0 then return c
  let enabled := c.imeEntered && focused
  if enabled == c.imeEnabled then return c
  discard <| marshalRequest c.window.textInput (if enabled then 1 else 2) 0 1 0 0 #[]
  discard <| marshalRequest c.window.textInput 7 0 1 0 0 #[]
  if c.window.fnFlush != 0 && c.display != 0 then
    let _ ← nativeCall c.window.fnFlush c.display.toUInt64
  let nextSerial := c.imeCommitSerial + 1
  let enableSerial := if enabled then nextSerial else c.imeEnableSerial
  return { c with imeEnabled := enabled, imeCommitSerial := nextSerial, imeEnableSerial := enableSerial, ime := {} }

/-- Where the caret is (surface-local logical pixels), so the compositor places the IME's candidate
    window next to it (`zwp_text_input_v3.set_cursor_rectangle` + `commit`). No-op while text input
    is disabled. -/
def setTextCursorRect (c : WaylandClient) (r : Rect) : IO WaylandClient := do
  if c.window.textInput == 0 || !c.imeEnabled then return c
  discard <| marshalRequest c.window.textInput 6 0 1 0 0 #[.int r.x, .int r.y, .int r.w, .int r.h]
  discard <| marshalRequest c.window.textInput 7 0 1 0 0 #[]
  if c.window.fnFlush != 0 && c.display != 0 then
    let _ ← nativeCall c.window.fnFlush c.display.toUInt64
  -- The compositor counts every commit; `done` serials are checked against that count.
  return { c with imeCommitSerial := c.imeCommitSerial + 1 }

/-- Starts an interactive window move (`xdg_toplevel.move`) for the button press in progress, as a
    title bar does; the compositor ignores it once the button is up. -/
def beginMove (c : WaylandClient) : IO Unit := do
  let some serial := c.pressSerial | return
  if c.window.toplevel == 0 || c.window.seat == 0 then return
  discard <| marshalRequest c.window.toplevel 5 0 1 0 0 #[.obj c.window.seat, .uint serial]
  if c.window.fnFlush != 0 && c.display != 0 then
    let _ ← nativeCall c.window.fnFlush c.display.toUInt64

/-- Flush requests and block until the compositor sends events; `pumpEvents` then returns them. -/
def waitEvents (c : WaylandClient) : IO Unit := do
  let r ← nativeCall c.window.fnDispatch c.display.toUInt64
  if r.toUInt32 ≥ 0x80000000 then throw (IO.userError "connection to the Wayland compositor was lost")

/-- `wl_shm` format code for premultiplied ARGB8888 (little-endian bytes B, G, R, A). -/
def wlShmFormatArgb8888 : UInt32 := 0

private def releaseShm (c : WaylandClient) : IO Unit := do
  let s := c.shm
  if s.pool == 0 then return
  let _ ← marshalRequest s.bufA 0 0 1 1 0 #[]
  let _ ← marshalRequest s.bufB 0 0 1 1 0 #[]
  let _ ← marshalRequest s.pool 1 0 1 1 0 #[]
  let _ ← nativeCall c.window.fnMunmap s.ptr.toUInt64 s.bytes.toUInt64
  let _ ← nativeCall c.window.fnClose s.fd.toUInt64

/-- Allocate the pool and both buffers for a `w` x `h` device-pixel window. -/
private def allocShm (c : WaylandClient) (w h : Nat) : IO ShmBuffers := do
  let frame := w * h * 4
  let bytes := frame * 2
  let fd ← FFI.memfd bytes.toUInt32
  let ptr ← nativeCall c.window.fnMmap 0 bytes.toUInt64 3 1 fd.toUInt64 0
  if ptr == 0xFFFFFFFFFFFFFFFF then throw (IO.userError "mmap of the window buffer failed")
  let shmProxy := c.window.shmGlobal
  let pool ← marshalRequest shmProxy 0 c.ifaces.wlShmPool 1 0 0 #[.newId, .fd fd, .int bytes]
  let mk (offset : Nat) (tag : UInt64) : IO USize :=
    marshalRequest pool 0 c.ifaces.wlBuffer 1 0 tag
      #[.newId, .int offset, .int w, .int h, .int (w * 4), .uint wlShmFormatArgb8888]
  let full : Rect := { x := 0, y := 0, w := (w : Int), h := (h : Int) }
  return { fd, ptr := ptr.toUSize, bytes, pool, bufA := ← mk 0 tagShmBufferA, bufB := ← mk frame tagShmBufferB, w, h,
           bufADirty := some full, bufBDirty := some full }

@[inline] def clipRect (a b : Rect) : Rect :=
  let x0 := max a.x b.x
  let y0 := max a.y b.y
  let x1 := min a.right b.right
  let y1 := min a.bottom b.bottom
  if x1 ≤ x0 || y1 ≤ y0 then { x := 0, y := 0, w := 0, h := 0 }
  else { x := x0, y := y0, w := x1 - x0, h := y1 - y0 }

@[inline] def joinRect (a b : Rect) : Rect :=
  let x0 := min a.x b.x
  let y0 := min a.y b.y
  let x1 := max a.right b.right
  let y1 := max a.bottom b.bottom
  { x := x0, y := y0, w := x1 - x0, h := y1 - y0 }

/-- Compute the back-buffer copy rectangle, compositor surface damage rectangle, and next
double-buffer dirty state `(copyRect, surfaceDamage, nextBufADirty, nextBufBDirty)`. -/
def computeShmDamageStep (vp : Rect) (toB : Bool) (bufADirty bufBDirty dirty? : Option Rect) :
    Rect × Rect × Option Rect × Option Rect :=
  let curDirty : Rect := match dirty? with
    | some r => clipRect vp r
    | none => vp
  let targetDirty := if toB then bufBDirty else bufADirty
  let otherDirty := if toB then bufADirty else bufBDirty
  let copyRect : Rect := match targetDirty with
    | none => curDirty
    | some prev =>
      let prevClamped := clipRect vp prev
      if curDirty.isEmpty then prevClamped
      else if prevClamped.isEmpty then curDirty
      else clipRect vp (joinRect prevClamped curDirty)
  let nextOther : Option Rect :=
    if curDirty.isEmpty then otherDirty
    else match otherDirty with
      | none => some curDirty
      | some prev =>
        let prevClamped := clipRect vp prev
        if prevClamped.isEmpty then some curDirty
        else some (clipRect vp (joinRect prevClamped curDirty))
  if toB then (copyRect, curDirty, nextOther, none)
  else (copyRect, curDirty, none, nextOther)

/-- Show the RGBA8 framebuffer `fb` (device size) in the window: copy only the dirty back-buffer
rectangle into the `wl_shm` back buffer, attach it, scale it through the viewport, report only
the frame's dirty rectangle via `wl_surface.damage_buffer`, and commit. -/
def present (c : WaylandClient) (fb : ByteArray) (dirty? : Option Rect := none) : IO WaylandClient := do
  let (bw, bh) := c.deviceBufferSize
  let frameBytes := bw * bh * 4
  if fb.size != frameBytes then
    throw (IO.userError s!"present: framebuffer has {fb.size} bytes, the window needs {bw}x{bh}")
  let shm ← if c.shm.w == bw && c.shm.h == bh then pure c.shm else do
    releaseShm c
    allocShm c bw bh
  let toB :=
    if !shm.frontIsB && !shm.bufBBusy then true
    else if shm.frontIsB && !shm.bufABusy then false
    else !shm.frontIsB
  let (buf, offset) := if toB then (shm.bufB, frameBytes) else (shm.bufA, 0)
  let vp : Rect := { x := 0, y := 0, w := (bw : Int), h := (bh : Int) }
  let (copyRect, surfaceDmg, nextADirty, nextBDirty) :=
    computeShmDamageStep vp toB shm.bufADirty shm.bufBDirty dirty?
  if !copyRect.isEmpty then
    if copyRect == vp then
      FFI.presentArgb (shm.ptr + offset.toUSize) fb
    else
      FFI.presentArgbRect (shm.ptr + offset.toUSize) frameBytes.toUSize fb
        copyRect.x.toNat.toUSize copyRect.y.toNat.toUSize
        copyRect.w.toNat.toUSize copyRect.h.toNat.toUSize bw.toUSize
  let surface := c.window.surface
  let _ ← marshalRequest surface 1 0 4 0 0 #[.obj buf, .int 0, .int 0]
  let _ ← marshalRequest c.window.viewport 2 0 1 0 0 #[.int c.pendingW, .int c.pendingH]
  if !surfaceDmg.isEmpty then
    let _ ← marshalRequest surface 9 0 4 0 0
      #[.int surfaceDmg.x.toNat, .int surfaceDmg.y.toNat, .int surfaceDmg.w.toNat, .int surfaceDmg.h.toNat]
  let c1 ← requestFrameCallback { c with lastViewportW := c.pendingW, lastViewportH := c.pendingH }
  let _ ← marshalRequest surface 6 0 4 0 0 #[]
  if c1.window.fnFlush != 0 && c1.display != 0 then
    let _ ← nativeCall c1.window.fnFlush c1.display.toUInt64
  let shm' := { shm with
    frontIsB := toB
    bufABusy := if !toB then true else shm.bufABusy
    bufBBusy := if toB then true else shm.bufBBusy
    bufADirty := nextADirty
    bufBDirty := nextBDirty }
  return { c1 with shm := shm', configurePendingCommit := false }

/-- Release the window buffers, pending frame callback, and disconnect from the compositor. -/
def closeWindow (c : WaylandClient) : IO Unit := do
  if c.headless || c.display == 0 || c.window.fnDisconnect == 0 then return
  let _ ← cancelFrameCallback c
  releaseShm c
  let _ ← nativeCall c.window.fnDisconnect c.display.toUInt64

/-- Whether a keysym is eligible for client-side Wayland key repeat (excludes modifiers, locks, and dead keys). -/
@[inline] def isRepeatableKeysym (sym : UInt32) : Bool :=
  let isDead := (0xfe50 ≤ sym && sym ≤ 0xfe8f) || sym == 0xff20
  let isMod  := (0xffe1 ≤ sym && sym ≤ 0xffee) || (0xfe01 ≤ sym && sym ≤ 0xfe1f)
  let isLock := sym == 0xffe5 || sym == 0xff7f || sym == 0xff14
  !isDead && !isMod && !isLock

/-- Emit due client-side `KeyState.repeated` events according to `wl_keyboard.repeat_info`. -/
def stepKeyRepeat (c : WaylandClient) (nowMs : Nat) : WaylandClient × Array Event :=
  match c.repeatKey with
  | none => (c, #[])
  | some rk =>
    if c.repeatRate == 0 then
      ({ c with repeatKey := none }, #[])
    else if nowMs < rk.nextMs then
      (c, #[])
    else
      let stepMs := max 1 (1000 / c.repeatRate)
      let nextMs := if nowMs - rk.nextMs > stepMs * 2 then nowMs + stepMs else rk.nextMs + stepMs
      let evs :=
        if !rk.utf8.isEmpty && isPrintableKeyText rk.mods rk.utf8 then
          #[Event.key rk.keysym rk.mods .repeated, Event.text rk.utf8]
        else
          #[Event.key rk.keysym rk.mods .repeated]
      ({ c with repeatKey := some { rk with nextMs } }, evs)

/-- Translate a single `WlWireEvent` into `LeanUI.Event` values and update `WaylandClient`. -/
def stepWireEvent (c : WaylandClient) (ev : WlWireEvent) (nowMs : Nat := 0) : IO (WaylandClient × Array Event) := do
  let mut st := c
  let mut out : Array Event := #[]
  if ev.tag == tagFrameCallback && ev.opcode == 0 then
    if ev.proxy == st.frameCallbackProxy then
      st ← cancelFrameCallback st
  else if ev.tag == tagShmBufferA && ev.opcode == 0 then
    st := { st with shm := { st.shm with bufABusy := false } }
  else if ev.tag == tagShmBufferB && ev.opcode == 0 then
    st := { st with shm := { st.shm with bufBBusy := false } }
  else if ev.tag == tagXdgSurface && ev.opcode == 0 then
    if let some (WlWireArg.uint serial) := ev.arg? 0 then
      if !st.headless && ev.proxy != 0 then
        let _ ← marshalRequest ev.proxy 4 0 4 0 0 #[.uint serial]
      -- Destroy any pending frame callback and bypass deferral for configure commits.
      st ← cancelFrameCallback st
      st := { st with configured := true, configurePendingCommit := true }
      out := out.push (.resize st.pendingW st.pendingH)
  else if ev.tag == tagXdgWmBase && ev.opcode == 0 then
    if let some (WlWireArg.uint serial) := ev.arg? 0 then
      let _ ← marshalRequest ev.proxy 3 0 4 0 0 #[.uint serial]
  else if ev.tag == tagSeat && ev.opcode == 0 then
    if let some (WlWireArg.uint caps) := ev.arg? 0 then
      if caps &&& 1 != 0 && st.window.pointer == 0 then
        let p ← marshalRequest ev.proxy 0 st.ifaces.wlPointer st.window.seatVersion 0 tagPointer #[.newId]
        let cursorDevice ← if st.window.cursorManager != 0 then
          marshalRequest st.window.cursorManager 1 st.ifaces.wpCursorShapeDevice 1 0 0 #[.newId, .obj p]
        else pure 0
        let pointerHold ← if st.window.pointerGestures != 0 && st.window.pointerGesturesVersion ≥ 3 then
          marshalRequest st.window.pointerGestures 3 st.ifaces.zwpPointerGestureHold st.window.pointerGesturesVersion 0 tagPointerHold #[.newId, .obj p]
        else pure 0
        st := { st with window := { st.window with pointer := p, cursorDevice, pointerHold } }
      if caps &&& 2 != 0 && st.window.keyboard == 0 then
        let k ← marshalRequest ev.proxy 1 st.ifaces.wlKeyboard st.window.seatVersion 0 tagKeyboard #[.newId]
        st := { st with window := { st.window with keyboard := k } }
  else if ev.tag == tagXdgToplevel then
    if ev.opcode == 0 then
      if let (some (WlWireArg.int w), some (WlWireArg.int h)) := (ev.arg? 0, ev.arg? 1) then
        let nw := if w > 0 then w.toNat else st.pendingW
        let nh := if h > 0 then h.toNat else st.pendingH
        st := { st with pendingW := nw, pendingH := nh }
    else if ev.opcode == 1 then
      out := out.push .closeRequested
  else if ev.tag == tagFractionalScale && ev.opcode == 0 then
    if let some (WlWireArg.uint s120) := ev.arg? 0 then
      let sc := if s120 > 0 then s120.toNat else 120
      st := { st with scale120 := sc }
      out := out.push (.scale sc)
  else if ev.tag == tagPointer then
    if ev.opcode == 0 then
      if let some (WlWireArg.uint serial) := ev.arg? 0 then
        st := { st with enterSerial := some serial, appliedCursor := none }
      if let (some (WlWireArg.fixed sx), some (WlWireArg.fixed sy)) := (ev.arg? 2, ev.arg? 3) then
        let px := wlFixedToSub sx
        let py := wlFixedToSub sy
        st := { st with pointerXSub := px, pointerYSub := py }
        out := out.push (.pointerMove px py)
    else if ev.opcode == 1 then
      st := { st with enterSerial := none, appliedCursor := none }
      out := out.push .pointerLeave
    else if ev.opcode == 2 then
      if let (some (WlWireArg.uint ms), some (WlWireArg.fixed sx), some (WlWireArg.fixed sy)) := (ev.arg? 0, ev.arg? 1, ev.arg? 2) then
        let px := wlFixedToSub sx
        let py := wlFixedToSub sy
        st := { st with pointerXSub := px, pointerYSub := py }
        out := out.push (.time ms)
        out := out.push (.pointerMove px py)
    else if ev.opcode == 3 then
      if let (some (WlWireArg.uint ms), some (WlWireArg.uint btn), some (WlWireArg.uint bst)) := (ev.arg? 1, ev.arg? 2, ev.arg? 3) then
        if let (some (WlWireArg.uint serial), true) := (ev.arg? 0, bst != 0) then
          st := { st with pressSerial := some serial }
        out := out.push (.time ms)
        out := out.push (.pointerButton st.pointerXSub st.pointerYSub btn.toNat (bst != 0))
    else if ev.opcode == 4 then
      if let (some (WlWireArg.uint ms), some (WlWireArg.uint axis), some (WlWireArg.fixed v)) := (ev.arg? 0, ev.arg? 1, ev.arg? 2) then
        let q := wlFixedToSub v
        let d := if q != 0 then q else if v > 0 then 1 else if v < 0 then -1 else 0
        out := out.push (.time ms)
        if d == 0 then
          out := out.push (.scrollStop false)
        else
          let (dx, dy) := if axis == 0 then (0, d) else (d, 0)
          out := out.push (.scroll st.pointerXSub st.pointerYSub dx dy)
    else if ev.opcode == 6 then
      if let some (WlWireArg.uint src) := ev.arg? 0 then
        st := { st with axisSource := src }
    else if ev.opcode == 7 then
      out := out.push (.scrollStop (st.axisSource == 1 || st.axisSource == 2))
    else if ev.opcode == 8 then
      st := { st with axisSource := 0 }
  else if ev.tag == tagPointerHold then
    if ev.opcode == 0 then
      -- Multi-finger touchpad hold (`zwp_pointer_gesture_hold_v1.begin`): brake kinetic scroll immediately.
      out := out.push (.scrollStop false)
  else if ev.tag == tagKeyboard then
    if ev.opcode == 0 then
      if let (some (WlWireArg.fd fd), some (WlWireArg.uint sz)) := (ev.arg? 1, ev.arg? 2) then
        if st.xkbState != 0 then
          FFI.xkbFree st.xkbState
        let xkb ← try FFI.xkbKeymap fd sz catch _ => pure 0
        st := { st with xkbState := xkb }
    else if ev.opcode == 1 then
      st := { st with repeatKey := none }
      out := out.push (.modifiers 0)
      out := out.push (.windowFocus true)
    else if ev.opcode == 2 then
      let wasComposing := st.xkbComposing || st.fallbackDeadSym.isSome
      st := { st with pressedKeysyms := [], suppressedKeys := [], xkbComposing := false, fallbackDeadSym := none, repeatKey := none }
      if wasComposing then out := out.push (.preedit "" 0 0)
      out := out.push (.modifiers 0)
      out := out.push (.windowFocus false)
    else if ev.opcode == 3 then
      if let (some (WlWireArg.uint ms), some (WlWireArg.uint key), some (WlWireArg.uint kst)) := (ev.arg? 1, ev.arg? 2, ev.arg? 3) then
        out := out.push (.time ms)
        let keyState : KeyState :=
          if kst == 0 then .released else if kst == 2 then .repeated else .pressed
        if st.xkbState != 0 && (keyState == .pressed || keyState == .repeated) then
          let raw ← try FFI.xkbKey st.xkbState key catch _ => pure ByteArray.empty
          let pkt := decodeXkbKeyPacket raw
          -- Strip Ctrl/Alt bits consumed by XKB (`XKB_CONSUMED_MODE_GTK`, e.g. `Ctrl+Alt` level-5
          -- or `Option`/`AltGr` mapped to `Mod1`) so layout-produced characters are never treated as shortcuts.
          let effMods := pkt.mods &&& (0xffffffff ^^^ (pkt.consumed &&& 0x6))
          let isDeadSym := (0xfe50 ≤ pkt.keysym && pkt.keysym ≤ 0xfe8f) || pkt.keysym == 0xff20
          let isModifierSym := (0xffe1 ≤ pkt.keysym && pkt.keysym ≤ 0xffee) || (0xfe01 ≤ pkt.keysym && pkt.keysym ≤ 0xfe1f)
          let armRepeat (s : WaylandClient) : WaylandClient :=
            if keyState == .pressed && s.repeatRate > 0 && isRepeatableKeysym pkt.keysym then
              { s with repeatKey := some { key, keysym := pkt.keysym, mods := effMods, utf8 := pkt.utf8, nextMs := nowMs + s.repeatDelay } }
            else s
          if pkt.composeStatus == 1 then
            -- XKB_COMPOSE_COMPOSING: show the dead key as an underlined preedit and consume the key.
            let pre := deadKeyPreview pkt.keysym
            let n := Int.ofNat pre.utf8ByteSize
            st := { st with suppressedKeys := key :: st.suppressedKeys.filter (· != key), xkbComposing := true, fallbackDeadSym := none, repeatKey := none }
            out := out.push (.preedit pre n n)
          else if pkt.composeStatus == 2 then
            -- XKB_COMPOSE_COMPOSED: atomically commit the composed UTF-8 (including 1-byte ASCII like "'"
            -- from `dead_acute + Space` or "'s" from `.XCompose`) and clear the dead-key preedit.
            st := { st with suppressedKeys := key :: st.suppressedKeys.filter (· != key), xkbComposing := false, fallbackDeadSym := none, repeatKey := none }
            out := out.push (.imeBatch 0 0 pkt.utf8 "" 0 0)
          else if pkt.composeStatus == 3 then
            -- XKB_COMPOSE_CANCELLED: clear the dead-key preedit; BackSpace/Escape cancel only the pending dead key.
            st := { st with xkbComposing := false, fallbackDeadSym := none, repeatKey := none }
            out := out.push (.preedit "" 0 0)
            if pkt.keysym == 0xff08 || pkt.keysym == 0xff1b || isDeadSym then
              st := { st with suppressedKeys := key :: st.suppressedKeys.filter (· != key) }
            else
              if keyState == .pressed then
                st := armRepeat { st with pressedKeysyms := (key, pkt.keysym) :: st.pressedKeysyms.filter (·.1 != key) }
              out := out.push (.key pkt.keysym effMods keyState)
              if !pkt.utf8.isEmpty && isPrintableKeyText effMods pkt.utf8 then
                out := out.push (.text pkt.utf8)
          else if let some pendingDead := st.fallbackDeadSym then
            if isModifierSym then
              if keyState == .pressed then
                st := { st with pressedKeysyms := (key, pkt.keysym) :: st.pressedKeysyms.filter (·.1 != key) }
              out := out.push (.key pkt.keysym effMods keyState)
            else
              let printable := if isPrintableKeyText effMods pkt.utf8 then pkt.utf8 else ""
              match composeDeadKeyFallback pendingDead pkt.keysym printable with
              | some composed =>
                st := { st with suppressedKeys := key :: st.suppressedKeys.filter (· != key), fallbackDeadSym := none, repeatKey := none }
                out := out.push (.imeBatch 0 0 composed "" 0 0)
              | none =>
                st := { st with fallbackDeadSym := none, repeatKey := none }
                out := out.push (.preedit "" 0 0)
                if pkt.keysym == 0xff08 || pkt.keysym == 0xff1b then
                  st := { st with suppressedKeys := key :: st.suppressedKeys.filter (· != key) }
                else
                  if keyState == .pressed then
                    st := armRepeat { st with pressedKeysyms := (key, pkt.keysym) :: st.pressedKeysyms.filter (·.1 != key) }
                  out := out.push (.key pkt.keysym effMods keyState)
          else if isDeadSym then
            let pre := deadKeyPreview pkt.keysym
            let n := Int.ofNat pre.utf8ByteSize
            st := { st with suppressedKeys := key :: st.suppressedKeys.filter (· != key), fallbackDeadSym := some pkt.keysym, repeatKey := none }
            out := out.push (.preedit pre n n)
          else
            if keyState == .pressed then
              st := armRepeat { st with pressedKeysyms := (key, pkt.keysym) :: st.pressedKeysyms.filter (·.1 != key) }
            out := out.push (.key pkt.keysym effMods keyState)
            if !pkt.utf8.isEmpty && isPrintableKeyText effMods pkt.utf8 then
              out := out.push (.text pkt.utf8)
        else
          let nextRep := match st.repeatKey with
            | some rk => if rk.key == key then none else some rk
            | none => none
          if st.suppressedKeys.contains key then
            st := { st with suppressedKeys := st.suppressedKeys.filter (· != key),
                            pressedKeysyms := st.pressedKeysyms.filter (·.1 != key),
                            repeatKey := nextRep }
          else
            let fallbackSym : UInt32 :=
              if key == 42 then 0xffe1 else if key == 54 then 0xffe2
              else if key == 29 then 0xffe3 else if key == 97 then 0xffe4
              else if key == 56 then 0xffe9 else if key == 100 then 0xffea
              else if key == 125 then 0xffeb else if key == 126 then 0xffec
              else key
            let sym := ((st.pressedKeysyms.find? (·.1 == key)).map (·.2)).getD fallbackSym
            st := { st with pressedKeysyms := st.pressedKeysyms.filter (·.1 != key), repeatKey := nextRep }
            out := out.push (.key sym 0 keyState)
    else if ev.opcode == 4 then
      if let (some (WlWireArg.uint dep), some (WlWireArg.uint lat), some (WlWireArg.uint lck), some (WlWireArg.uint grp)) :=
          (ev.arg? 1, ev.arg? 2, ev.arg? 3, ev.arg? 4) then
        if st.xkbState != 0 then
          let eff ← FFI.xkbModifiers st.xkbState dep lat lck grp
          let effClean := eff &&& 0xf
          if let some rk := st.repeatKey then
            if !rk.utf8.isEmpty && isPrintableKeyText rk.mods rk.utf8 && rk.mods != effClean then
              st := { st with repeatKey := none }
            else
              st := { st with repeatKey := some { rk with mods := effClean } }
          out := out.push (.modifiers effClean)
    else if ev.opcode == 5 then
      if let (some (WlWireArg.int rate), some (WlWireArg.int delay)) := (ev.arg? 0, ev.arg? 1) then
        let r := if rate ≤ 0 then 0 else rate.toNat
        let d := if delay ≤ 0 then 0 else delay.toNat
        st := { st with repeatRate := r, repeatDelay := d,
                        repeatKey := if r == 0 then none else st.repeatKey }
  else if ev.tag == tagTextInput then
    if ev.opcode == 0 then return ({ st with imeEntered := true }, out)
    if ev.opcode == 1 then return ({ st with imeEntered := false, imeEnabled := false, ime := {} }, out.push (.preedit "" 0 0))
    if !st.imeEnabled then return (st, out)
    if ev.opcode == 2 then
      let txt := match ev.arg? 0 with | some (WlWireArg.str (some s)) => s | _ => ""
      let cb := match ev.arg? 1 with | some (WlWireArg.int v) => v | _ => 0
      let ce := match ev.arg? 2 with | some (WlWireArg.int v) => v | _ => 0
      st := { st with ime := { st.ime with preedit := txt, cursorBegin := cb, cursorEnd := ce } }
    else if ev.opcode == 3 then
      let txt := match ev.arg? 0 with | some (WlWireArg.str (some s)) => s | _ => ""
      st := { st with ime := { st.ime with commit := txt } }
    else if ev.opcode == 4 then
      let db := match ev.arg? 0 with | some (WlWireArg.uint v) => v.toNat | _ => 0
      let da := match ev.arg? 1 with | some (WlWireArg.uint v) => v.toNat | _ => 0
      st := { st with ime := { st.ime with delBefore := db, delAfter := da } }
    else if ev.opcode == 5 then
      let serialOk : Bool := match ev.arg? 0 with
        | some (WlWireArg.uint serial) => decide ((serial - st.imeEnableSerial) < 0x80000000)
        | _ => true
      let b := st.ime
      if serialOk then
        out := out.push (.imeBatch b.delBefore b.delAfter b.commit b.preedit b.cursorBegin b.cursorEnd)
      st := { st with ime := {} }
  return (st, out)

/-- Pump pending Wayland events (non-blocking) and translate them into `Array Event`. -/
def pumpEvents (c : WaylandClient) : IO (WaylandClient × Array Event) := do
  if c.headless || c.display == 0 then
    return (c, #[])
  let nowMs ← IO.monoMsNow
  let raw ← FFI.wlPump c.display
  let wireEvs := decodeWireEvents raw
  let mut st := c
  let mut events : Array Event := #[]
  for wev in wireEvs do
    let (st', evs) ← stepWireEvent st wev nowMs
    st := st'
    events := events ++ evs
  let (stRep, repEvs) := stepKeyRepeat st nowMs
  return (stRep, events ++ repEvs)

end LeanUI.Wayland
