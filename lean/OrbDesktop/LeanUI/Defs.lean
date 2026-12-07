/-!
# LeanUI.Defs — frozen core types (0 `import Lean`)

Units. Logical coordinates are integers in 1/64 logical pixel (`Sub`).
Output scale is an integer in 1/120 (`wp-fractional-scale-v1` wire unit), so
one device pixel = `subPerPx * scaleDen = 7680` scaled sub-units.
-/
namespace LeanUI

/-- Sub-units per logical pixel. -/
def subPerPx : Nat := 64
/-- Denominator of the Wayland fractional scale (`scale120 = 120` is 1x). -/
def scaleDen : Nat := 120

/-- Axis-aligned rectangle; `w`/`h` are extents, a rect with `w ≤ 0 ∨ h ≤ 0` is empty. -/
structure Rect where
  x : Int
  y : Int
  w : Int
  h : Int
  deriving DecidableEq, Repr, Inhabited

namespace Rect
@[inline] def right (r : Rect) : Int := r.x + r.w
@[inline] def bottom (r : Rect) : Int := r.y + r.h
@[inline] def isEmpty (r : Rect) : Bool := r.w ≤ 0 || r.h ≤ 0
/-- Half-open point membership. -/
@[inline] def contains (r : Rect) (px py : Int) : Bool :=
  r.x ≤ px && px < r.right && r.y ≤ py && py < r.bottom
end Rect

/-- Straight-alpha RGBA8, packed `0xRRGGBBAA`. -/
abbrev Color := UInt32

inductive Axis where
  | row | column
  deriving DecidableEq, Repr, Inhabited

inductive Align where
  | start | center | «end» | stretch
  deriving DecidableEq, Repr, Inhabited

/-- One flex child along the main axis (all sizes in `Sub`). -/
structure FlexItem where
  basis : Nat
  grow : Nat := 0
  minMain : Nat := 0
  maxMain : Nat
  deriving DecidableEq, Repr

/-- Stable identity of a UI entity (focus target, hit region, cache owner). -/
abbrev EntityId := Nat

/-- Widget IDs that host editable text and Wayland `zwp-text-input-v3` IME sessions:
    composer / inline rename / directory editor (`1`), search palette input (`701`),
    and settings URL input (`604`). -/
@[inline] def isTextInputEntity (id : EntityId) : Bool :=
  id == 1 || id == 701 || id == 604

/-- Backend-agnostic scene primitive, already in device pixels. Paint order is array order. -/
inductive Prim where
  /-- SDF rounded rect with optional inner border. -/
  | quad (rect : Rect) (fill : Color) (radius : Nat) (borderWidth : Nat) (border : Color)
  /-- SDF drop shadow under `rect`. -/
  | shadow (rect : Rect) (color : Color) (radius : Nat) (blur : Nat)
  /-- Atlas-textured glyph: `src` in atlas texels, `dst` in device pixels, on `page`. -/
  | glyph (src : Rect) (dst : Rect) (color : Color) (isColor : Bool) (page : Nat := 0)
  /-- Push a scissor rect (intersected with the current one). -/
  | clipPush (rect : Rect)
  | clipPop
  /-- Rounded rect with per-corner radii (tl tr br bl) and per-side border widths (t r b l). -/
  | rrect (rect : Rect) (fill : Color) (radii : Nat × Nat × Nat × Nat)
      (borders : Nat × Nat × Nat × Nat) (border : Color)
  /-- Rect filled with a two-stop linear gradient from `c0` to `c1` at `angleDeg`. -/
  | linear (rect : Rect) (c0 c1 : Color) (angleDeg : Nat) (radius : Nat)
  /-- Coverage mask from atlas page `page` (CPU-rasterised vector paths, math, icons). -/
  | mask (page : Nat) (src : Rect) (dst : Rect) (color : Color)
  /-- Premultiplied RGBA image `tex` of the frame's `ImageStore`: `src` in texels (empty for the
      whole image), `dst` in device pixels, rounded by `radius`. `gen` is the image's generation:
      a new frame of the same texture changes the prim, so damage tracking repaints it. Without an
      image in the store the prim draws a neutral placeholder. -/
  | image (tex : Nat) (src : Rect) (dst : Rect) (radius : Nat) (gen : Nat := 0)
  /-- Scissor with rounded corners (radii tl tr br bl). -/
  | clipPushRounded (rect : Rect) (radii : Nat × Nat × Nat × Nat)
  /-- Group opacity (0..255) for everything until the matching `layerPop`. -/
  | layerPush (opacity : Nat)
  | layerPop
  /-- Blur the accumulated backdrop, sigma in device pixels (three separable box passes). -/
  | backdropBlur (sigma : Nat)
  deriving DecidableEq, Repr

namespace Prim

/-- Conservative device-pixel bounds for damage culling. Structural commands return `none` because
    they must remain in the scene to preserve clip/layer nesting. -/
def bounds : Prim → Option Rect
  | .quad r _ _ _ _ => some r
  | .shadow r _ _ blur =>
    let pad : Int := (blur * 2 : Int)
    some { x := r.x - pad, y := r.y - pad, w := r.w + 2 * pad, h := r.h + 2 * pad }
  | .glyph _ dst _ _ _ => some dst
  | .clipPush _ => none
  | .clipPop => none
  | .rrect r _ _ _ _ => some r
  | .linear r _ _ _ _ => some r
  | .mask _ _ dst _ => some dst
  | .image _ _ dst _ _ => some dst
  | .clipPushRounded _ _ => none
  | .layerPush _ => none
  | .layerPop => none
  | .backdropBlur _ => none

def intersects (p : Prim) (dirty : Rect) : Bool :=
  match p.bounds with
  | none => true
  | some r =>
    !(r.right ≤ dirty.x || dirty.right ≤ r.x || r.bottom ≤ dirty.y || dirty.bottom ≤ r.y)

end Prim

abbrev Scene := Array Prim

/-- A Linux DMA-BUF shared by another process (the web view host): DRM `fourcc` and `modifier`,
    and per plane `(fd, offset, stride)`. The fds belong to whoever built the value. -/
structure DmabufImage where
  fourcc : UInt32
  modifier : UInt64
  planes : Array (UInt32 × UInt32 × UInt32)
  deriving Inhabited, BEq

/-- An image drawn by `Prim.image`: premultiplied RGBA8 `rgba` (rows of `width * 4` bytes), and/or
    a premultiplied `dmabuf` the GPU path imports without a copy (the CPU path needs `rgba`).
    `generation` changes whenever the content does, so renderers upload or import only new frames. -/
structure RasterImage where
  width : Nat
  height : Nat
  rgba : ByteArray
  generation : Nat := 0
  dmabuf : Option DmabufImage := none
  deriving Inhabited

namespace RasterImage

/-- `true` when `rgba` holds every row the size promises. -/
def hasPixels (img : RasterImage) : Bool :=
  img.width > 0 && img.height > 0 && img.rgba.size ≥ img.width * img.height * 4

/-- Drawable by some path: pixels, or a DMA-BUF for the GPU. -/
def isValid (img : RasterImage) : Bool :=
  img.hasPixels || (img.width > 0 && img.height > 0 && img.dmabuf.isSome)

/-- The texel rectangle `Prim.image` samples: the whole image when `src` is empty, else `src`
    clipped to the image; `none` when that clip is empty (the prim then draws the placeholder). -/
def sourceRect (img : RasterImage) (src : Rect) : Option Rect :=
  let full : Rect := ⟨0, 0, (img.width : Int), (img.height : Int)⟩
  if src.w ≤ 0 || src.h ≤ 0 then some full
  else
    let x0 := max 0 src.x
    let y0 := max 0 src.y
    let x1 := min full.w (src.x + src.w)
    let y1 := min full.h (src.y + src.h)
    if x1 ≤ x0 || y1 ≤ y0 then none else some ⟨x0, y0, x1 - x0, y1 - y0⟩

/-- `true` when nearest sampling from `src` into `dst` stays within the shader's 32-bit integer
    arithmetic: `(2 d + 1) n` with `d < dst size` must be below `2^31` on both axes. Beyond it (for
    example a 16384-texel image enlarged 8× and clipped) both renderers draw the placeholder. -/
def scaleFits (src dst : Rect) : Bool :=
  2 * dst.w.toNat * src.w.toNat < 2 ^ 31 && 2 * dst.h.toNat * src.h.toNat < 2 ^ 31

/-- `true` when the GPU computes `dst` exactly in float32: every edge and both dimensions within
    `2^22`, so edges, sums and the half-integer centres of the rounded-corner coverage are all
    exact (float32 holds every integer up to `2^24` and every half-integer up to `2^23`). A
    `Prim.image` whose `dst` does not fit is drawn by neither renderer (4.2 million device pixels
    is far beyond any window). -/
def dstFits (dst : Rect) : Bool :=
  let ok (v : Int) : Bool := v.natAbs ≤ 2 ^ 22
  ok dst.x && ok dst.y && ok dst.right && ok dst.bottom && ok dst.w && ok dst.h

/-- Largest corner radius `Prim.image` honours (device px; larger radii are clamped by both
    renderers). The GPU's rounded-rect SDF keeps 1/16-px corner offsets (≤ 32783 at this radius) in
    32-bit integers: their squares fit `uint`, and the fourth-power branch sums those squared with
    `umulExtended`/`uaddCarry` into 64 bits. -/
def maxRadius : Nat := 2048

end RasterImage

/-- Images available to one frame, indexed by `Prim.image`'s `tex`. -/
abbrev ImageStore := Array RasterImage

/-- Accumulated damage: `none` means nothing to redraw. -/
abbrev Damage := Option Rect

inductive KeyState where
  | pressed | released | repeated
  deriving DecidableEq, Repr

/-- Input events delivered by the platform shim, in logical `Sub` coordinates. -/
inductive Event where
  | pointerMove (x y : Int)
  | pointerButton (x y : Int) (button : Nat) (down : Bool)
  | scroll (x y : Int) (dx dy : Int)
  /-- Wayland `wl_pointer.axis_stop` (fingers lifted off touchpad); `isFinger` distinguishes touchpad from wheel. -/
  | scrollStop (isFinger : Bool)
  /-- Absolute vertical scroll offset (in logical `SubPx`) emitted during scrollbar thumb drag / track jump. -/
  | scrollTo (regionId : EntityId) (offsetY : Nat)
  | key (keysym : UInt32) (mods : UInt32) (state : KeyState)
  /-- Authoritative active modifier mask (`Shift=1 | Ctrl=2 | Alt=4 | Super=8`) from `wl_keyboard.modifiers`. -/
  | modifiers (mods : UInt32)
  /-- Committed text (plain key text or IME commit). -/
  | text (utf8 : String)
  /-- IME preedit string with cursor byte range; empty string clears it. -/
  | preedit (utf8 : String) (cursorBegin cursorEnd : Int)
  | resize (w h : Nat)
  | scale (scale120 : Nat)
  | windowFocus (focused : Bool)
  | closeRequested
  /-- Pointer left the surface (clears hover). -/
  | pointerLeave
  /-- Activation emitted by the runtime after a pointer release or keyboard accept. -/
  | activate (entityId : EntityId)
  /-- Enter in the focused editor. Shift requests a line break. -/
  | composerReturn (shift : Bool)
  /-- One atomic text-input-v3 `done` batch, applied in protocol order: delete
  `delBefore`/`delAfter` bytes around the cursor, insert `commit`, then show `preedit`. -/
  | imeBatch (delBefore delAfter : Nat) (commit : String) (preedit : String)
      (cursorBegin cursorEnd : Int)
  /-- Clipboard paste or drag-and-drop payload offered as `mime`; Lean reads and closes `fd`. -/
  | drop (x y : Int) (mime : String) (fd : Nat)
  /-- Compositor timestamp (ms) of the input events that follow, for double-click and repeat. -/
  | time (ms : UInt32)
  deriving Repr

/-- Keyboard focus: at most one owner (by type), confined to the top modal trap if any. -/
structure FocusState where
  owner : Option EntityId := none
  /-- Stack of modal traps, innermost first; each lists the focusable ids of that modal. -/
  traps : List (List EntityId) := []
  deriving DecidableEq, Repr

/-- One open shelf of the glyph atlas: a horizontal strip filled left to right. -/
structure Shelf where
  y : Nat
  h : Nat
  used : Nat
  deriving DecidableEq, Repr

/-- Shelf-packed atlas occupancy. `nextY` is the first row not owned by any shelf. -/
structure Atlas where
  width : Nat
  height : Nat
  shelves : List Shelf := []
  nextY : Nat := 0
  deriving DecidableEq, Repr

/-- Identity of a rasterised glyph. `subpx` is the horizontal subpixel bin. -/
structure GlyphKey where
  font : Nat
  glyph : Nat
  sizeSub : Nat
  subpx : Nat
  deriving DecidableEq, Repr

/-- A hash is collision-free on the finite set of keys a trace actually uses.
Global injectivity is false by pigeonhole whenever the key space exceeds the hash space. -/
def CollisionFreeOn {α β : Type} (hash : α → β) (keys : List α) : Prop :=
  ∀ a, a ∈ keys → ∀ b, b ∈ keys → hash a = hash b → a = b

end LeanUI
