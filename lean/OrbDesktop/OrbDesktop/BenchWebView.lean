import LeanUI.Defs
import LeanUI.WebView
import LeanUI.Text
import LeanUI.VulkanPipeline
import Lean.Data.Json

/-!
# `orb-desktop-native --bench-webview <frames>` (P2 of docs/ui/leanui-wpe.md)

Measures how a WPE web view's frames reach LeanUI's Vulkan pass, with the copy (`Frame.rgba8`:
WebKit buffer → memfd → RGBA → staging upload) and, when the device can import DMA-BUFs, without
it (`Frame.dmabuf` → `importDmabufImage`). For each mode it streams an animated page and records,
per frame:
- `acquire`: `WebView.acquireFrame` (for the copy, the mmap + swizzle into a `ByteArray`);
- `present`: `renderOffscreenInstanced` of a full-window `Prim.image` (upload or import, draw, and
  the same readback in both modes);
- the frame rate WebKit actually delivered.
Then it renders one static page in every mode and reports the largest channel difference between
the readbacks. Needs `ORB_WEBVIEW_HOST` (or `orb-webview-host` next to the binary). Prints one
JSON object.
-/
namespace OrbDesktop.BenchWebView

open LeanUI

private def animatedPage : String :=
  "<!doctype html><html><body style='margin:0;overflow:hidden;background:#101820'>" ++
  "<div id=b style='position:absolute;width:300px;height:300px;border-radius:40px;" ++
  "background:linear-gradient(45deg,#f06,#4af);will-change:transform'></div>" ++
  "<p style='position:absolute;top:400px;left:40px;color:#eee;font:28px sans-serif'>LeanUI · WPE WebKit</p>" ++
  "<script>let t=0;function f(){t+=1;b.style.transform='translate('+(400+300*Math.sin(t/30))+'px,'+" ++
  "(200+120*Math.cos(t/45))+'px) rotate('+t+'deg)';requestAnimationFrame(f)}f();</script></body></html>"

private def staticPage : String :=
  "<!doctype html><html><body style='margin:0;background:#fff'>" ++
  "<div style='margin:40px;width:600px;height:300px;border-radius:24px;background:linear-gradient(90deg,#123,#f80)'></div>" ++
  "<p style='margin:40px;font:24px sans-serif;color:#222'>Static page for the pixel delta</p>" ++
  -- Posted once two animation frames have run: frames after it show this page.
  "<script>requestAnimationFrame(()=>requestAnimationFrame(()=>" ++
  "window.webkit.messageHandlers.orbNative.postMessage('static-ready')))</script></body></html>"

/-- Nearest-rank percentile: the smallest sample with at least `p` % of the samples at or below it. -/
private def percentile (xs : Array Nat) (p : Nat) : Nat :=
  if xs.isEmpty then 0 else
    let s := xs.qsort (· < ·)
    s[min (s.size - 1) ((p * s.size + 99) / 100 - 1)]!

/-- Nanoseconds as a JSON number of milliseconds, to the microsecond. -/
private def msJson (ns : Nat) : Lean.Json := .num ⟨((ns / 1000 : Nat) : Int), 3⟩

/-- Waits (up to `timeoutMs`) for the next frame. -/
private partial def nextFrame (h : WebView.Handle) (deadline : Nat) : IO (Option (WebView.Frame × Nat)) := do
  let t0 ← IO.monoNanosNow
  match ← WebView.acquireFrame h with
  | .none =>
    if t0 > deadline then return none
    IO.sleep 1
    nextFrame h deadline
  | f => return some (f, (← IO.monoNanosNow) - t0)

structure ModeResult where
  mode : String
  /-- Measured frames (after `warmup`). -/
  frames : Nat := 0
  fps : Nat := 0
  acquire : Array Nat := #[]
  present : Array Nat := #[]
  /-- Measured DMA-BUF frames the GPU really imported; the others fell back to a copy or the
      placeholder, so `mode` says so. -/
  imported : Nat := 0
  staticFb : ByteArray := ByteArray.empty
  /-- Whether the static page's frame was a GPU import (dmabuf mode) or a copy. -/
  staticImported : Bool := false
  error : Option String := none

/-- Frames rendered before measuring: page load, pipeline creation, first imports. -/
private def warmup : Nat := 10

private def runMode (rbRef : IO.Ref Vk.VkOffscreenReadback) (zeroCopy : Bool) (frames w h : Nat) :
    IO ModeResult := do
  let mode := if zeroCopy then "dmabuf" else "copy"
  let atlas : Text.GlyphAtlasCache := { pageWidth := 1024, pageHeight := 1024, pad := 1 }
  let wv ← WebView.create w.toUInt32 h.toUInt32 120 zeroCopy
  try
    if (← WebView.backendInfo) == .software then
      return { mode, error := some "no orb-webview-host (set ORB_WEBVIEW_HOST)" }
    let mut r : ModeResult := { mode }
    let mut gen := 0
    -- Renders a frame offscreen (upload or import, draw, readback) and gives a DMA-BUF back;
    -- also returns whether the GPU sampled an import.
    let render (f : WebView.Frame) (g : Nat) : IO (Except String (ByteArray × Bool)) := do
      let some img := f.toRasterImage g | return .error "empty frame"
      let scene : Scene := #[.image 0 ⟨0, 0, 0, 0⟩ ⟨0, 0, w, h⟩ 0 g]
      let (rb', out) ← Vk.renderOffscreenInstanced (← rbRef.get) w h 0 atlas scene (images := #[img])
      rbRef.set rb'
      -- The offscreen render waited for the GPU, so nothing samples the DMA-BUF any more.
      if let .dmabuf id .. := f then WebView.releaseFrame wv id
      return out.map (·, rb'.pipe.imageImported)
    WebView.loadHTML wv animatedPage
    let mut n := 0
    let mut firstAt := 0
    let mut otherKind := false
    while n < warmup + frames do
      let some (f, acqNs) ← nextFrame wv ((← IO.monoNanosNow) + 5000000000)
        | return { r with error := some s!"no frame after {n} frames" }
      if (match f with | .dmabuf .. => !zeroCopy | .rgba8 .. => zeroCopy | .none => false) then otherKind := true
      gen := gen + 1
      let t0 ← IO.monoNanosNow
      match ← render f gen with
      | .error e => return { r with error := some e }
      | .ok (_, imported) =>
        let t1 ← IO.monoNanosNow
        -- The measured window starts when warm-up ends, before waiting for the first measured frame.
        if n + 1 == warmup then firstAt := t1
        if n ≥ warmup then
          r := { r with frames := r.frames + 1, acquire := r.acquire.push acqNs, present := r.present.push (t1 - t0),
                        imported := r.imported + (if imported then 1 else 0) }
      n := n + 1
    let elapsed := (← IO.monoNanosNow) - firstAt
    r := { r with fps := if elapsed == 0 then 0 else r.frames * 1000000000 / elapsed }
    if otherKind then r := { r with mode := mode ++ " (host sent the other kind)" }
    else if zeroCopy && r.imported < r.frames then
      r := { r with mode := mode ++ s!" (imported {r.imported} of {r.frames})" }
    -- One static page for the pixel delta. It posts `static-ready` after two animation frames,
    -- so its content was painted by then; 500 ms later the newest frame is the static page's (the
    -- animation is gone with its page, and a static page may send no frame after the message).
    WebView.loadHTML wv staticPage
    let deadline := (← IO.monoNanosNow) + 5000000000
    let mut readyAt : Option Nat := none
    let mut staticFb : Option (ByteArray × Bool) := none
    let mut settled := false
    while (← IO.monoNanosNow) < deadline do
      if readyAt.isNone && (← WebView.pollMessages wv).any (· == "static-ready") then
        readyAt := some (← IO.monoNanosNow)
      if let (some t, some _) := (readyAt, staticFb) then
        if (← IO.monoNanosNow) - t > 500000000 then settled := true; break
      if let some (f, _) ← nextFrame wv ((← IO.monoNanosNow) + 100000000) then
        gen := gen + 1
        match ← render f gen with
        | .error e => return { r with error := some s!"static page: {e}" }
        | .ok fb => staticFb := some fb
    if readyAt.isNone then return { r with error := some "the static page never reported it rendered" }
    let some (fb, imp) := staticFb | return { r with error := some "no frame after the static page loaded" }
    -- Without the full 500 ms after the message, the newest frame may still be the animation's.
    if !settled then return { r with error := some "the static page did not settle before the deadline" }
    return { r with staticFb := fb, staticImported := imp }
  finally
    WebView.destroy wv

private def maxDelta (a b : ByteArray) : Nat := Id.run do
  if a.size != b.size || a.isEmpty then return 256
  let mut m := 0
  for i in [:a.size] do
    let x := (a.get! i).toNat
    let y := (b.get! i).toNat
    m := max m (if x ≥ y then x - y else y - x)
  return m

open Lean in
private def modeJson (r : ModeResult) : Json :=
  let stats (xs : Array Nat) : Json :=
    Json.mkObj [("p50", msJson (percentile xs 50)), ("p95", msJson (percentile xs 95)), ("samples", xs.size)]
  Json.mkObj ([("mode", (r.mode : Json)), ("frames", r.frames), ("fps", r.fps), ("imported", r.imported),
    ("acquire_ms", stats r.acquire), ("present_ms", stats r.present)] ++
    (match r.error with | some e => [("error", (e : Json))] | none => []))

/-- Runs the benchmark and prints one JSON object; exit code 1 when no mode could run. -/
def run (frames : Nat) : IO UInt32 := do
  let (w, h) := (1280, 800)
  match ← Vk.createOffscreenReadback false true with
  | .error e =>
    IO.println (Lean.Json.mkObj [("error", (s!"no Vulkan device: {e}" : Lean.Json))]).compress
    return 1
  | .ok rb0 =>
    let rbRef ← IO.mkRef rb0
    try
      let dev := rb0.dev
      let modes := [false] ++ (if dev.hasDmabufImport then [true] else [])
      let mut results : Array ModeResult := #[]
      for zc in modes do results := results.push (← runMode rbRef zc frames w h)
      let delta : List (String × Lean.Json) := match results[0]?, results[1]? with
        | some a, some b =>
          -- Only when both static captures exist; dmabuf_static_imported says whether the second
          -- one really compared an import against the copy.
          if a.staticFb.isEmpty || b.staticFb.isEmpty then [] else
            [("static_max_channel_delta", maxDelta a.staticFb b.staticFb), ("dmabuf_static_imported", b.staticImported)]
        | _, _ => []
      IO.println (Lean.Json.mkObj ([("device", (dev.deviceName : Lean.Json)), ("dmabuf_import", dev.hasDmabufImport),
        ("drm_modifiers", dev.hasDrmModifiers), ("size", (s!"{w}x{h}" : Lean.Json)), ("warmup_frames", warmup),
        ("modes", Lean.Json.arr (results.map modeJson))] ++ delta)).compress
      return if results.all (·.error.isSome) then 1 else 0
    finally
      Vk.destroyOffscreenReadback (← rbRef.get)

end OrbDesktop.BenchWebView
