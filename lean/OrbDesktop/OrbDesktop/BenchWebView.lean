import LeanUI.Defs
import LeanUI.WebView
import LeanUI.Text
import LeanUI.VulkanPipeline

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
  "<p style='margin:40px;font:24px sans-serif;color:#222'>Static page for the pixel delta</p></body></html>"

private def percentile (xs : Array Nat) (p : Nat) : Nat :=
  if xs.isEmpty then 0 else
    let s := xs.qsort (· < ·)
    s[min (s.size - 1) (p * s.size / 100)]!

private def msStr (ns : Nat) : String :=
  let us := ns / 1000
  s!"{us / 1000}.{toString (1000 + us % 1000) |>.drop 1}"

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
  frames : Nat := 0
  fps : Nat := 0
  acquire : Array Nat := #[]
  present : Array Nat := #[]
  staticFb : ByteArray := ByteArray.empty
  error : Option String := none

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
    let render (f : WebView.Frame) (g : Nat) : IO (Except String ByteArray) := do
      let some img := f.toRasterImage g | return .error "empty frame"
      let scene : Scene := #[.image 0 ⟨0, 0, 0, 0⟩ ⟨0, 0, w, h⟩ 0 g]
      let (rb', out) ← Vk.renderOffscreenInstanced (← rbRef.get) w h 0 atlas scene (images := #[img])
      rbRef.set rb'
      -- The offscreen render waited for the GPU, so nothing samples the DMA-BUF any more.
      if let .dmabuf id .. := f then WebView.releaseFrame wv id
      return out
    WebView.loadHTML wv animatedPage
    let mut firstAt := 0
    while r.frames < frames do
      let some (f, acqNs) ← nextFrame wv ((← IO.monoNanosNow) + 5000000000)
        | return { r with error := some s!"no frame after {r.frames} frames" }
      if (match f with | .dmabuf .. => !zeroCopy | .rgba8 .. => zeroCopy | .none => false) then
        r := { r with mode := mode ++ " (host sent the other kind)" }
      gen := gen + 1
      let t0 ← IO.monoNanosNow
      match ← render f gen with
      | .error e => return { r with error := some e }
      | .ok _ => pure ()
      let t1 ← IO.monoNanosNow
      if firstAt == 0 then firstAt := t1
      -- The first frames include page load and pipeline warm-up.
      if gen > 10 then r := { r with acquire := r.acquire.push acqNs, present := r.present.push (t1 - t0) }
      r := { r with frames := r.frames + 1 }
    let elapsed := (← IO.monoNanosNow) - firstAt
    r := { r with fps := if elapsed == 0 then 0 else (r.frames - 1) * 1000000000 / elapsed }
    -- One static page, rendered after it settles, for the pixel delta between modes.
    WebView.loadHTML wv staticPage
    let mut lastFb := ByteArray.empty
    let settle ← IO.monoNanosNow
    while (← IO.monoNanosNow) - settle < 1500000000 do
      if let some (f, _) ← nextFrame wv ((← IO.monoNanosNow) + 300000000) then
        gen := gen + 1
        if let .ok fb ← render f gen then lastFb := fb
    return { r with staticFb := lastFb }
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

/-- Runs the benchmark and prints one JSON object; exit code 1 when no mode could run. -/
def run (frames : Nat) : IO UInt32 := do
  let (w, h) := (1280, 800)
  match ← Vk.createOffscreenReadback false true with
  | .error e => IO.println s!"\{\"error\":\"no Vulkan device: {e}\"}"; return 1
  | .ok rb0 =>
    let rbRef ← IO.mkRef rb0
    try
      let dev := rb0.dev
      let modes := [false] ++ (if dev.hasDmabufImport then [true] else [])
      let mut results : Array ModeResult := #[]
      for zc in modes do results := results.push (← runMode rbRef zc frames w h)
      let fmt (r : ModeResult) : String :=
        let err := match r.error with | some e => s!",\"error\":\"{e}\"" | none => ""
        s!"\{\"mode\":\"{r.mode}\",\"frames\":{r.frames},\"fps\":{r.fps}," ++
        s!"\"acquire_ms\":\{\"p50\":{msStr (percentile r.acquire 50)},\"p95\":{msStr (percentile r.acquire 95)}}," ++
        s!"\"present_ms\":\{\"p50\":{msStr (percentile r.present 50)},\"p95\":{msStr (percentile r.present 95)}}{err}}"
      let delta := match results[0]?, results[1]? with
        | some a, some b => s!",\"static_max_channel_delta\":{maxDelta a.staticFb b.staticFb}"
        | _, _ => ""
      IO.println (s!"\{\"device\":\"{dev.deviceName}\",\"dmabuf_import\":{dev.hasDmabufImport}," ++
        s!"\"drm_modifiers\":{dev.hasDrmModifiers},\"size\":\"{w}x{h}\",\"modes\":[" ++
        ",".intercalate (results.map fmt).toList ++ "]" ++ delta ++ "}")
      return if results.all (·.error.isSome) then 1 else 0
    finally
      Vk.destroyOffscreenReadback (← rbRef.get)

end OrbDesktop.BenchWebView
