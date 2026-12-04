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
  "<p style='margin:40px;font:24px sans-serif;color:#222'>Static page for the pixel delta</p>" ++
  -- Posted once two animation frames have run: frames after it show this page.
  "<script>requestAnimationFrame(()=>requestAnimationFrame(()=>" ++
  "window.webkit.messageHandlers.orbNative.postMessage('static-ready')))</script></body></html>"

/-- Nearest-rank percentile: the smallest sample with at least `p` % of the samples at or below it. -/
private def percentile (xs : Array Nat) (p : Nat) : Nat :=
  if xs.isEmpty then 0 else
    let s := xs.qsort (· < ·)
    s[min (s.size - 1) ((p * s.size + 99) / 100 - 1)]!

/-- The JSON this command prints. Not `Lean.Data.Json`: importing any `Lean` module makes the
    executable initialize the whole Lean library at startup (about 45 MB more RSS for every mode
    of orb-desktop-native, over the desktop's memory budget). -/
private inductive J where
  | str (s : String)
  | nat (n : Nat)
  | bool (b : Bool)
  /-- Microseconds, printed as milliseconds with three decimals. -/
  | ms (us : Nat)
  | arr (xs : List J)
  | obj (kvs : List (String × J))

/-- A JSON string literal: quotes, backslashes and control characters escaped. -/
private def jsonString (s : String) : String :=
  let hex (n : Nat) : String := let d := Nat.toDigits 16 n; String.ofList (List.replicate (4 - d.length) '0' ++ d)
  "\"" ++ s.foldl (fun acc c =>
    if c == '"' then acc ++ "\\\""
    else if c == '\\' then acc ++ "\\\\"
    else if c.toNat < 0x20 then acc ++ "\\u" ++ hex c.toNat
    else acc.push c) "" ++ "\""

private partial def J.render : J → String
  | .str s => jsonString s
  | .nat n => toString n
  | .bool b => if b then "true" else "false"
  | .ms us => s!"{us / 1000}." ++ (toString (1000 + us % 1000)).drop 1
  | .arr xs => "[" ++ ",".intercalate (xs.map J.render) ++ "]"
  | .obj kvs => "{" ++ ",".intercalate (kvs.map fun (k, v) => jsonString k ++ ":" ++ v.render) ++ "}"

/-- Nanoseconds as a JSON number of milliseconds, to the microsecond. -/
private def msJson (ns : Nat) : J := .ms (ns / 1000)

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

private def maxDelta (a b : ByteArray) (w : Nat) : Nat × String := Id.run do
  if a.size != b.size || a.isEmpty then return (256, "size mismatch")
  let mut m := 0
  let mut pos := 0
  for i in [:a.size] do
    let x := (a.get! i).toNat
    let y := (b.get! i).toNat
    let d := if x ≥ y then x - y else y - x
    if d > m then m := d; pos := i
  let px := pos / 4
  let base := px * 4
  let info := if m == 0 then "" else
    s!"({px % w},{px / w}) copy=({a.get! base},{a.get! (base+1)},{a.get! (base+2)},{a.get! (base+3)}) dmabuf=({b.get! base},{b.get! (base+1)},{b.get! (base+2)},{b.get! (base+3)})"
  return (m, info)

private def modeJson (r : ModeResult) : J :=
  let stats (xs : Array Nat) : J :=
    .obj [("p50", msJson (percentile xs 50)), ("p95", msJson (percentile xs 95)), ("samples", .nat xs.size)]
  .obj ([("mode", .str r.mode), ("frames", .nat r.frames), ("fps", .nat r.fps), ("imported", .nat r.imported),
    ("acquire_ms", stats r.acquire), ("present_ms", stats r.present)] ++
    (match r.error with | some e => [("error", .str e)] | none => []))

/-- Runs the benchmark and prints one JSON object; exit code 1 when no mode could run. -/
def run (frames : Nat) : IO UInt32 := do
  let (w, h) := (1280, 800)
  match ← Vk.createOffscreenReadback false true with
  | .error e =>
    IO.println (J.obj [("error", .str s!"no Vulkan device: {e}")]).render
    return 1
  | .ok rb0 =>
    let rbRef ← IO.mkRef rb0
    try
      let dev := rb0.dev
      let modes := [false] ++ (if dev.hasDmabufImport then [true] else [])
      let mut results : Array ModeResult := #[]
      for zc in modes do results := results.push (← runMode rbRef zc frames w h)
      let delta : List (String × J) := match results[0]?, results[1]? with
        | some a, some b =>
          -- Only when both static captures exist; dmabuf_static_imported says whether the second
          -- one really compared an import against the copy.
          if a.staticFb.isEmpty || b.staticFb.isEmpty then [] else
            let (md, loc) := maxDelta a.staticFb b.staticFb w
            [("static_max_channel_delta", .nat md), ("dmabuf_static_imported", .bool b.staticImported)] ++
            (if loc.isEmpty then [] else [("static_max_delta_at", .str loc)])
        | _, _ => []
      IO.println (J.obj ([("device", .str dev.deviceName), ("dmabuf_import", .bool dev.hasDmabufImport),
        ("drm_modifiers", .bool dev.hasDrmModifiers), ("size", .str s!"{w}x{h}"), ("warmup_frames", .nat warmup),
        ("modes", .arr (results.map modeJson).toList)] ++ delta)).render
      return if results.all (·.error.isSome) then 1 else 0
    finally
      Vk.destroyOffscreenReadback (← rbRef.get)

end OrbDesktop.BenchWebView
