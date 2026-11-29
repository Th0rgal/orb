/-
  OrbBin.DesktopMcpMain: Wayland Desktop Automation MCP Server (`desktop-mcp`).
  Replaces `src/bin/desktop_mcp.rs` in native Lean 4.
  Exposes `desktop_start_session`, `desktop_stop_session`, `desktop_screenshot`, `desktop_type`,
  `desktop_click`, `desktop_mouse_move`, `desktop_scroll`, `desktop_i3_command`, and `desktop_get_text`.
-/
import Std.Sync.Mutex
import OrbBin.PosixExt
import OrbBin.Json
import OrbBin.StdioMcpServer

namespace OrbBin.DesktopMcp

open OrbBin.PosixExt
open OrbBin.Json
open OrbBin.StdioMcpServer

def appVersion : String := "1.3.0"

private def liveDisplay : String := "desktop_control"

structure LiveDesktop where
  runtime : System.FilePath
  display : String
  signature : String
  sockets : Array (System.FilePath × StatIdentity)
  marker : String
  lockFd : Int32
  expiresAt : UInt64
  active : IO.Ref Bool
  revocationAck : IO.Ref Bool
  commands : Std.Mutex Unit
  lease : JVal

private def signalPath (runtime : System.FilePath) : System.FilePath :=
  runtime / "orb-desktop-control.json"

private def hasLiveSignal (live : LiveDesktop) : IO Bool := do
  let path := signalPath live.runtime
  if !(← statPath path.toString).isReg then return false
  try return (← IO.FS.readFile path) == live.marker catch _ => return false

private def liveIsActive (live : LiveDesktop) : IO Bool := do
  if !(← live.active.get) || (← nowEpoch) ≥ live.expiresAt || !(← hasLiveSignal live) then
    return false
  for (path, original) in live.sockets do
    let current ← statIdentity path.toString
    if !current.exists_ || current.dev != original.dev || current.ino != original.ino then
      return false
  return true

private def clearLiveSignal (live : LiveDesktop) : IO Unit := do
  live.active.set false
  if ← hasLiveSignal live then
    try IO.FS.removeFile (signalPath live.runtime) catch _ => pure ()

private def callDesktopBroker (payload : JVal) : IO (Except String JVal) := do
  let socket := "/run/orb-privd.sock"
  let st ← statPath socket
  if !st.ownedByRoot || st.isSymlink then return .error "The system orb-privd socket is unavailable"
  let .ok fd ← LeanSys.Posix.unixConnect socket | return .error "Could not connect to orb-privd"
  try
    if let .error _ ← LeanSys.Posix.writeAll fd ((renderCompact payload ++ "\n").toUTF8) then
      return .error "Could not send desktop lease to orb-privd"
    let mut response := ByteArray.empty
    let deadline := (← IO.monoMsNow) + 2500
    while response.size < 4096 do
      let remaining := deadline - (← IO.monoMsNow)
      if remaining == 0 then break
      match ← readSocketTimed fd 4096 remaining.toUInt32 with
      | .bytes chunk =>
        response := response ++ chunk
        if chunk.data.any (· == 10) then break
      | _ => break
    if let .ok body := Json.parseBytes response then
      if body.fieldBool? "ok" == some true then return .ok body
    return .error "orb-privd refused the desktop lease operation"
  catch _ =>
    return .error "Desktop lease operation failed"
  finally
    discard <| LeanSys.Posix.closeFd fd

private def checkDesktopLease (lease : JVal) (action : String) : IO (Except String UInt64) := do
  let .ok reply ← callDesktopBroker (lease.setField "action" (.str action))
    | return .error "orb-privd did not verify an active desktop_control lease"
  let some expiry := reply.fieldUInt64? "expires_at" | return .error "Invalid desktop control expiry"
  if expiry ≤ (← nowEpoch) then return .error "Desktop lease expired"
  return .ok expiry

private def stopLiveDesktop (live : LiveDesktop) : IO (Except String Unit) := do
  clearLiveSignal live
  if ← live.revocationAck.get then return .ok ()
  let stopped ← callDesktopBroker (live.lease.setField "action" (.str "desktop_control_revoke"))
  if stopped.isOk then
    live.revocationAck.set true
  return stopped.map (fun _ => ())

private def closeLiveDesktop (live : LiveDesktop) : IO Unit := do
  try discard <| stopLiveDesktop live
  finally live.commands.atomically (closeFdRaw live.lockFd)

private def watchLiveDesktop (slot : Std.Mutex (Option LiveDesktop)) (live : LiveDesktop) : IO Unit := do
  try
    let mut nextVerify := (← IO.monoMsNow) + 1000
    while ← liveIsActive live do
      if (← IO.monoMsNow) ≥ nextVerify then
        if (← checkDesktopLease live.lease "desktop_control_verify").toOption != some live.expiresAt then break
        nextVerify ← (· + 1000) <$> IO.monoMsNow
      IO.sleep 50
  finally
    slot.atomically do
      if let some current ← get then
        if current.marker == live.marker then
          closeLiveDesktop current
          set (none : Option LiveDesktop)

private def openLiveDesktop (slot : Std.Mutex (Option LiveDesktop)) (args : JVal) :
    IO (Except String String) := slot.atomically do
  if (← get).isSome then return .error "A desktop_control session is already active"
  let some reqId := (args.fieldStr? "request_id").bind parseUuidCanonical?
    | return .error "A canonical request_id is required"
  let some mission := (args.fieldStr? "mission_id").filter (fun s => !s.isEmpty && s.length ≤ 256)
    | return .error "A mission_id is required"
  let uid ← geteuid
  let some runtimeName ← getEnvNonEmpty "XDG_RUNTIME_DIR" | return .error "XDG_RUNTIME_DIR is required"
  let runtime := System.FilePath.mk runtimeName
  let st ← statPath runtimeName
  if uid == 0 || !runtime.isAbsolute || !st.isDir || !st.ownedByEuid || st.mode != 0o700 then
    return .error "desktop_control needs the login user's private Wayland runtime directory"
  let some display ← getEnvNonEmpty "WAYLAND_DISPLAY" | return .error "WAYLAND_DISPLAY is required"
  let some signature ← getEnvNonEmpty "HYPRLAND_INSTANCE_SIGNATURE"
    | return .error "HYPRLAND_INSTANCE_SIGNATURE is required"
  if !(display.startsWith "wayland-" && display.all (fun c => c.isAlphanum || c == '-')) ||
      !signature.all (fun c => c.isAlphanum || c == '_' || c == '-') then
    return .error "Invalid Wayland display or Hyprland instance"
  let mut sockets := #[]
  for path in #[runtime / display, runtime / "hypr" / signature / ".socket.sock"] do
    let identity ← statIdentity path.toString
    if identity.uid != uid || identity.mode &&& 0o170000 != 0o140000 then
      return .error "The configured Hyprland session is unavailable"
    sockets := sockets.push (path, identity)
  let credentialsDir := System.FilePath.mk "/dev/shm" / s!"orb-mac-tether-{reqId}"
  let credential := credentialsDir / "desktop.lease"
  let dirStat ← statPath credentialsDir.toString
  let credStat ← statPath credential.toString
  if !dirStat.isDir || !dirStat.ownedByEuid || dirStat.mode != 0o700 ||
      !credStat.isReg || !credStat.ownedByEuid || credStat.mode != 0o600 then
    return .error "Poll the desktop tether using the native MCP to prepare its private credential"
  let token ← try IO.FS.readFile credential catch _ => pure ""
  if !token.startsWith "tether1." || token.length != 56 then
    return .error "Invalid desktop lease credential"
  let activation ← newUuidV4
  let lease := JVal.obj #[
    ("request_id", .str reqId), ("mission_id", .str mission), ("lease_token", .str token),
    ("activation_id", .str activation)
  ]
  let lock ← flockExclusiveNb (runtime / "orb-desktop-control.lock").toString
  if lock ≥ 0xFFFFFFFE then return .error "Could not acquire the desktop_control runtime lock"
  let lockFd := Int32.ofBitVec (BitVec.ofNat 32 lock.toNat)
  let verified ← checkDesktopLease lease "desktop_control_activate"
  let .ok expiresAt := verified | do
    closeFdRaw lockFd
    return .error "The desktop_control lease could not be activated"
  let opened : Except String LiveDesktop ← try
    IO.FS.removeFile credential
    try IO.FS.removeDir credentialsDir catch _ => pure ()
    let marker := renderCompact (.obj #[
      ("scope", .str liveDisplay), ("request_id", .str reqId),
      ("pid", .nat (← getpid).toNat), ("expires_at", .nat expiresAt.toNat)
    ])
    let active ← IO.mkRef true
    let revocationAck ← IO.mkRef false
    let commands ← Std.Mutex.new ()
    let live : LiveDesktop := {
      runtime, display, signature, sockets, marker, lockFd, expiresAt, active, revocationAck, commands, lease
    }
    if let .error e ← writeAtomicPrivate0600 (signalPath runtime) marker.toUTF8 then
      throw (IO.userError e)
    pure (.ok live)
  catch e => pure (.error e.toString)
  match opened with
  | .error e =>
    discard <| callDesktopBroker (lease.setField "action" (.str "desktop_control_revoke"))
    closeFdRaw lockFd
    return .error e
  | .ok live =>
    set (some live)
    discard <| IO.asTask (prio := .dedicated) (watchLiveDesktop slot live)
    return .ok (renderCompact (.obj #[
      ("success", .bool true), ("display", .str liveDisplay), ("compositor", .str "hyprland"),
      ("expires_at", .nat live.expiresAt.toNat)
    ]))

structure WaylandEnv where
  xdgRuntimeDir  : System.FilePath
  waylandDisplay : String
  swaySocket     : System.FilePath
  live?          : Option LiveDesktop := none

private def getWorkingDir : IO System.FilePath := do
  match (← getEnvNonEmpty "WORKING_DIR") with
  | some d => return System.FilePath.mk d
  | none => IO.currentDir

private def getResolution : IO String := do
  return (← getEnvNonEmpty "DESKTOP_RESOLUTION").getD "1280x720"

private def parseDisplayNum (display : String) : Except String Nat := do
  let stripped := if display.startsWith ":" then (display.drop 1).toString else display
  match stripped.toNat? with
  | some n => return n
  | none => throw s!"Invalid display format: {display}"

private def waylandEnvForDisplay (display : String) : IO (Except String WaylandEnv) := do
  match parseDisplayNum display with
  | .error e => return .error e
  | .ok num =>
    let wd ← getWorkingDir
    let xdg := wd / ".sandboxed-sh" / "wayland" / toString num
    return .ok {
      xdgRuntimeDir := xdg
      waylandDisplay := "wayland-1"
      swaySocket := xdg / "sway-ipc.sock"
    }

private def resolveWaylandEnv (display : String) (live? : Option LiveDesktop) : IO (Except String WaylandEnv) := do
  if display != liveDisplay then return ← waylandEnvForDisplay display
  let some live := live? | return .error "No active desktop_control session"
  if !(← liveIsActive live) then return .error "The desktop_control session ended"
  return .ok {
    xdgRuntimeDir := live.runtime, waylandDisplay := live.display
    swaySocket := System.FilePath.mk "", live? := some live
  }

private def waylandEnvPairs (env : WaylandEnv) : Array (String × Option String) := #[
  ("XDG_RUNTIME_DIR", some env.xdgRuntimeDir.toString),
  ("WAYLAND_DISPLAY", some env.waylandDisplay),
  ("SWAYSOCK", some env.swaySocket.toString),
  ("GDK_BACKEND", some "wayland"),
  ("QT_QPA_PLATFORM", some "wayland"),
  ("MOZ_ENABLE_WAYLAND", some "1")
]

private def runWithWayland
    (env : WaylandEnv) (prog : String) (args : Array String) : IO (Except String (String × String × UInt32)) := do
  try
    let pairs := waylandEnvPairs env
    let some live := env.live? | do
      let out ← IO.Process.output { cmd := prog, args := args, env := pairs }
      return .ok (out.stdout, out.stderr, out.exitCode)
    if !(← liveIsActive live) then return .error "The desktop_control session ended"
    let child ← IO.Process.spawn {
      cmd := prog, args := args, setsid := true, stdin := .null, stdout := .piped, stderr := .piped
      env := pairs.push ("HYPRLAND_INSTANCE_SIGNATURE", some live.signature)
    }
    let stdout ← IO.asTask (prio := .dedicated) child.stdout.readToEnd
    let stderr ← IO.asTask (prio := .dedicated) child.stderr.readToEnd
    let deadline := (← IO.monoMsNow) + 30000
    repeat
      if let some code ← child.tryWait then
        if !(← liveIsActive live) then return .error "The desktop_control session ended"
        return .ok (← IO.ofExcept stdout.get, ← IO.ofExcept stderr.get, code)
      if !(← liveIsActive live) || (← IO.monoMsNow) ≥ deadline then
        discard <| killSig (-(Int64.ofNat child.pid.toNat)) 9
        discard <| child.wait
        return .error "The desktop_control command was stopped or timed out"
      IO.sleep 20
  catch e =>
    return .error s!"Failed to execute {prog}: {e}"

private def runHyprctl (env : WaylandEnv) (args : Array String) : IO (Except String String) := do
  match ← runWithWayland env "hyprctl" args with
  | .error e => return .error e
  | .ok (stdout, stderr, code) =>
    let out := stdout.trimAscii.toString
    if code != 0 || (args[0]? == some "dispatch" && out != "ok") then
      return .error s!"hyprctl failed: {out} {stderr}"
    return .ok out

private def moveAbsolute (env : WaylandEnv) (x y : Int) : IO (Except String Unit) := do
  if env.live?.isSome then
    return (← runHyprctl env #["dispatch", "--", "movecursor", s!"{x} {y}"]).map (fun _ => ())
  match (← runWithWayland env "wlrctl" #["pointer", "move", "-20000", "-20000"]) with
  | .error e => return .error e
  | .ok (_, stderr, code) =>
    if code != 0 then return .error s!"wlrctl pointer move failed: {stderr}"
    match (← runWithWayland env "wlrctl" #["pointer", "move", toString x, toString y]) with
    | .error e => return .error e
    | .ok (_, stderr2, code2) =>
      if code2 != 0 then return .error s!"wlrctl pointer move failed: {stderr2}"
      return .ok ()

private def keyForWtype (key : String) : String :=
  let mapped := (key.splitOn "+").map fun part =>
    match part with
    | "ctrl" => "leftctrl"
    | "alt" => "leftalt"
    | "shift" => "leftshift"
    | "super" => "leftmeta"
    | "Return" => "enter"
    | "BackSpace" => "backspace"
    | "Escape" => "esc"
    | "Page_Up" => "pageup"
    | "Page_Down" => "pagedown"
    | other => other
  String.intercalate "+" mapped

private def findBrowserCommand : IO (Option String) := do
  let mut cands : Array String := #[]
  if let some cb ← getEnvNonEmpty "CHROMIUM_BIN" then
    cands := cands.push cb
  if let some br ← getEnvNonEmpty "BROWSER" then
    for seg in br.splitOn ":" do
      let t := seg.trimAscii.toString
      if !t.isEmpty then cands := cands.push t
  for defBin in ["chromium", "chromium-browser", "google-chrome", "google-chrome-stable", "brave-browser", "microsoft-edge", "msedge"] do
    cands := cands.push defBin
  let pathDirs := ((← getEnvNonEmpty "PATH").getD "/usr/local/bin:/usr/bin:/bin").splitOn ":"
  for c in cands do
    if !c.isEmpty then
      if c.startsWith "/" || c.contains '/' then
        if (← statPath c).exists_ then return some c
      else
        for d in pathDirs do
          let full := (System.FilePath.mk d / c).toString
          if (← statPath full).exists_ then return some full
  return none

private def runtimeDisplayPath : IO System.FilePath := do
  let wd ← getWorkingDir
  return wd / ".sandboxed-sh" / "runtime" / "current_display.json"

private def writeDisplayInfo (display : String) : IO (Except String Unit) := do
  let p ← runtimeDisplayPath
  if let some par := p.parent then
    try IO.FS.createDirAll par catch e => return .error s!"Failed to create runtime dir: {e}"
  let epoch ← nowEpoch
  let payload := JVal.obj #[("display", .str display), ("updated_at", .str s!"{epoch}")]
  try
    IO.FS.writeFile p (renderPretty payload)
    return .ok ()
  catch e =>
    return .error s!"Failed to write display info: {e}"

private def clearDisplayInfoIfCurrent (display : String) : IO Unit := do
  let p ← runtimeDisplayPath
  try
    let txt ← IO.FS.readFile p
    if let .ok j := Json.parse txt then
      if j.fieldStr? "display" == some display then
        IO.FS.removeFile p
  catch _ => pure ()

private def spawnDetachedWithEnv
    (prog : String) (args : Array String) (extraEnv : Array (String × String)) : IO (Except String Int64) := do
  let baseEnv ← currentEnvPairs
  let mut merged := baseEnv
  for (k, v) in extraEnv do
    merged := (merged.filter (fun (ek, _) => ek != k)).push (k, v)
  let envStrs := merged.map (fun (k, v) => s!"{k}={v}")
  try
    let sp ← spawnPgrp prog args envStrs false true
    return .ok sp.pid
  catch e =>
    return .error s!"{e}"

/-! ### Tool Handlers -/

private def toolStartSession (counterLock : Std.Mutex Nat) (args : JVal) : IO (Except String String) := do
  let displayNum ← counterLock.atomically do
    let cur ← get
    set (cur + 1)
    return cur
  let displayId := s!":{displayNum}"
  let resolution ← getResolution
  let wenv ← match (← waylandEnvForDisplay displayId) with
    | .ok e => pure e
    | .error err => return .error err
  try IO.FS.removeDirAll wenv.xdgRuntimeDir catch _ => pure ()
  try IO.FS.createDirAll wenv.xdgRuntimeDir catch e => return .error s!"Failed to create runtime dir: {e}"
  let _ ← chmod wenv.xdgRuntimeDir.toString 0o700
  let swayCfg := wenv.xdgRuntimeDir / "sway.config"
  let cfgText :=
    s!"output * resolution {resolution}\ndefault_border none\ndefault_floating_border none\ngaps inner 0\ngaps outer 0\nfocus_follows_mouse no\nseat * hide_cursor 5000\nexec_always true\n"
  try IO.FS.writeFile swayCfg cfgText catch e => return .error s!"Failed to write sway config: {e}"
  let swayEnv := #[
    ("XDG_RUNTIME_DIR", wenv.xdgRuntimeDir.toString),
    ("WAYLAND_DISPLAY", wenv.waylandDisplay),
    ("SWAYSOCK", wenv.swaySocket.toString),
    ("GDK_BACKEND", "wayland"),
    ("QT_QPA_PLATFORM", "wayland"),
    ("MOZ_ENABLE_WAYLAND", "1"),
    ("WLR_BACKENDS", "headless"),
    ("WLR_LIBINPUT_NO_DEVICES", "1")
  ]
  let swayPid ← match (← spawnDetachedWithEnv "sway" #["--unsupported-gpu", "-c", swayCfg.toString] swayEnv) with
    | .ok p => pure p
    | .error e => return .error s!"Failed to start sway: {e}. Is sway installed?"
  IO.sleep 900
  let st0 ← waitpidWnohang swayPid
  if st0 != 0xFFFFFFFF then
    return .error s!"Sway exited immediately with status: {st0}"
  match (← runWithWayland wenv "swaymsg" #["-t", "get_outputs"]) with
  | .error e =>
    let _ ← killSig swayPid 9
    return .error e
  | .ok (_, stderr, code) =>
    if code != 0 then
      let _ ← killSig swayPid 9
      return .error s!"Sway did not become ready: {stderr}"
  let wd ← getWorkingDir
  let screenshotsDir := wd / "screenshots"
  try IO.FS.createDirAll screenshotsDir catch e =>
    let _ ← killSig swayPid 9
    return .error s!"Failed to create screenshots dir: {e}"
  let launchBrowser := (args.fieldBool? "launch_browser").getD false
  let (browserPid?, browserInfoJson) ←
    if launchBrowser then
      let url := (args.fieldStr? "url").getD "about:blank"
      let some browserCmd ← findBrowserCommand | do
        let _ ← killSig swayPid 9
        return .error "Failed to start Chromium: no browser binary found (set CHROMIUM_BIN or BROWSER)"
      let profileDir := wenv.xdgRuntimeDir / "browser-profile"
      let brArgs := #[
        "--no-sandbox", "--disable-setuid-sandbox", "--disable-dev-shm-usage",
        "--force-renderer-accessibility", "--disable-infobars",
        "--disable-session-crashed-bubble", "--disable-restore-session-state",
        "--no-first-run", "--disable-translate", "--disable-default-apps",
        "--disable-popup-blocking", "--disable-prompt-on-repost",
        "--disable-hang-monitor", "--disable-client-side-phishing-detection",
        "--disable-background-networking", "--disable-sync", "--disable-extensions",
        "--ozone-platform=wayland", "--enable-features=UseOzonePlatform",
        "--start-fullscreen", "--new-window",
        s!"--user-data-dir={profileDir}", url
      ]
      let brEnv := #[
        ("XDG_RUNTIME_DIR", wenv.xdgRuntimeDir.toString),
        ("WAYLAND_DISPLAY", wenv.waylandDisplay),
        ("SWAYSOCK", wenv.swaySocket.toString),
        ("GDK_BACKEND", "wayland"),
        ("QT_QPA_PLATFORM", "wayland"),
        ("MOZ_ENABLE_WAYLAND", "1")
      ]
      let cPid ← match (← spawnDetachedWithEnv browserCmd brArgs brEnv) with
        | .ok p => pure p
        | .error e =>
          let _ ← killSig swayPid 9
          return .error s!"Failed to start Chromium: {e}"
      IO.sleep 400
      let bst ← waitpidWnohang cPid
      if bst != 0xFFFFFFFF then
        let _ ← killSig swayPid 9
        return .error s!"Browser exited immediately with status: {bst}"
      IO.sleep 2000
      let _ ← runWithWayland wenv "swaymsg" #["fullscreen", "enable"]
      pure (some cPid, s!", \"browser\": {escapeJsonString browserCmd}, \"browser_pid\": {cPid}, \"url\": {escapeJsonString url}")
    else
      pure (none, "")
  let sessionFile := wd / s!".desktop_session_{displayNum}"
  let mut sessFields : Array (String × JVal) := #[
    ("display", .str displayId),
    ("display_num", JVal.nat displayNum),
    ("sway_pid", JVal.int (Int.ofNat swayPid.toNatClampNeg)),
    ("display_server", .str "wayland"),
    ("compositor", .str "sway-headless"),
    ("resolution", .str resolution),
    ("xdg_runtime_dir", .str wenv.xdgRuntimeDir.toString),
    ("wayland_display", .str wenv.waylandDisplay),
    ("sway_socket", .str wenv.swaySocket.toString),
    ("screenshots_dir", .str screenshotsDir.toString)
  ]
  if let some bp := browserPid? then
    sessFields := sessFields.push ("browser_pid", JVal.int (Int.ofNat bp.toNatClampNeg))
  try
    IO.FS.writeFile sessionFile (renderPretty (.obj sessFields))
  catch e =>
    if let some bp := browserPid? then let _ ← killSig bp 9
    let _ ← killSig swayPid 9
    return .error s!"Failed to write session file: {e}"
  if let .error e ← writeDisplayInfo displayId then
    return .error e
  return .ok s!"\{\"success\": true, \"display\": {escapeJsonString displayId}, \"display_server\": \"wayland\", \"compositor\": \"sway-headless\", \"resolution\": {escapeJsonString resolution}, \"sway_pid\": {swayPid}, \"wayland_display\": {escapeJsonString wenv.waylandDisplay}, \"xdg_runtime_dir\": {escapeJsonString wenv.xdgRuntimeDir.toString}, \"screenshots_dir\": {escapeJsonString screenshotsDir.toString}{browserInfoJson}}"

private def toolStopSession (args : JVal) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  let displayNum ← match parseDisplayNum displayId with
    | .ok n => pure n
    | .error e => return .error e
  let wd ← getWorkingDir
  let sessionFile := wd / s!".desktop_session_{displayNum}"
  let mut killed : Array Int := #[]
  if (← statPath sessionFile.toString).exists_ then
    try
      let txt ← IO.FS.readFile sessionFile
      if let .ok info := Json.parse txt then
        for k in ["sway_pid", "browser_pid", "xvfb_pid", "i3_pid"] do
          if let some p := info.fieldNat? k then
            if p > 0 then
              let _ ← killSig (Int64.ofNat p) 15
              killed := killed.push (Int.ofNat p)
    catch _ => pure ()
    try IO.FS.removeFile sessionFile catch _ => pure ()
  if let .ok wenv ← waylandEnvForDisplay displayId then
    try
      let _ ← IO.Process.output { cmd := "pkill", args := #["-f", s!"WAYLAND_DISPLAY={wenv.waylandDisplay}"] }
    catch _ => pure ()
    try IO.FS.removeDirAll wenv.xdgRuntimeDir catch _ => pure ()
  clearDisplayInfoIfCurrent displayId
  let killedJson := renderCompact (.arr (killed.map JVal.int))
  return .ok s!"\{\"success\": true, \"display\": {escapeJsonString displayId}, \"killed_pids\": {killedJson}}"

def maxWaitMillis : Nat := 30000

private def parsePow10 (n : Nat) : Nat :=
  Nat.pow 10 n

/-- Parse a non-negative JSON number (`0.5`, `1.25`, `1e0`, `5e-1`) into bounded milliseconds (`≤ 30_000`). -/
def parseWaitMillis (v : JVal) : Option Nat :=
  match v with
  | .num raw =>
    let s := raw.trimAscii.toString
    if s.isEmpty || s.startsWith "-" then none
    else
      let eSplit := if s.contains 'e' then s.splitOn "e" else s.splitOn "E"
      let (mantStr, expInt?) :=
        match eSplit with
        | [m] => (m, some (0 : Int))
        | [m, eStr] =>
          if eStr.isEmpty then (m, none)
          else
            let (negE, digStr) :=
              if eStr.startsWith "-" then (true, (eStr.drop 1).toString)
              else if eStr.startsWith "+" then (false, (eStr.drop 1).toString)
              else (false, eStr)
            if digStr.isEmpty || !digStr.all (fun c => c >= '0' && c <= '9') then (m, none)
            else
              match String.toNat? digStr with
              | some n =>
                if !negE && n > 100 then (m, none)
                else (m, some (if negE then -(Int.ofNat n) else Int.ofNat n))
              | none => (m, none)
        | _ => ("", none)
      match expInt? with
      | none => none
      | some expInt =>
        let parts := mantStr.splitOn "."
        let parsedDigits? : Option (String × Nat) :=
          match parts with
          | [whole] =>
            if whole.isEmpty || !whole.all (fun c => c >= '0' && c <= '9') then none
            else some (whole, 0)
          | [whole, frac] =>
            if whole.isEmpty || frac.isEmpty ||
               !whole.all (fun c => c >= '0' && c <= '9') ||
               !frac.all (fun c => c >= '0' && c <= '9') then none
            else some (whole ++ frac, frac.length)
          | _ => none
        match parsedDigits? with
        | none => none
        | some (allDigits, fracLen) =>
          let trimmedDigits := (allDigits.dropWhile (· == '0')).toString
          if trimmedDigits.isEmpty then some 0
          else
            -- value in milliseconds = trimmedDigits * 10^(expInt + 3 - fracLen)
            let shift : Int := expInt + 3 - Int.ofNat fracLen
            if shift ≥ 0 then
              let z := shift.toNat
              if trimmedDigits.length + z > 6 then none
              else
                match (String.toNat? trimmedDigits).map (fun n => n * parsePow10 z) with
                | some ms => if ms ≤ maxWaitMillis then some ms else none
                | none => none
            else
              let dropN := (-shift).toNat
              if dropN ≥ trimmedDigits.length then some 0
              else
                let keepLen := trimmedDigits.length - dropN
                let kept := (trimmedDigits.take keepLen).toString
                let dropped := (trimmedDigits.drop keepLen).toString
                let hasDroppedNonZero := dropped.any (· != '0')
                match String.toNat? kept with
                | some ms =>
                  if ms < maxWaitMillis || (ms == maxWaitMillis && !hasDroppedNonZero) then some ms else none
                | none => none
  | _ => none

def validateScreenshotArgs (args : JVal) : Except String (String × Nat × Option (Int × Int × Int × Int)) := do
  let .obj _ := args
    | throw "Arguments must be a JSON object"
  let some displayId := args.fieldStr? "display"
    | throw "Missing 'display' argument"
  let waitMs ← match args.field? "wait_seconds" with
    | none | some .null => pure 0
    | some waitVal =>
      match parseWaitMillis waitVal with
      | some ms => pure ms
      | none => throw "wait_seconds must be a non-negative number between 0 and 30 seconds"
  let region? ← match args.field? "region" with
    | none | some .null => pure none
    | some (.obj kvs) =>
      for (k, _) in kvs do
        if !#["x", "y", "width", "height"].contains k then
          throw s!"Unknown region argument: {k}"
      let some rx := (JVal.obj kvs).fieldInt? "x"
        | throw "region.x must be an integer"
      let some ry := (JVal.obj kvs).fieldInt? "y"
        | throw "region.y must be an integer"
      let some rw := (JVal.obj kvs).fieldInt? "width"
        | throw "region.width must be a positive integer"
      let some rh := (JVal.obj kvs).fieldInt? "height"
        | throw "region.height must be a positive integer"
      if rw ≤ 0 || rh ≤ 0 then
        throw "region.width and region.height must be positive integers"
      pure (some (rx, ry, rw, rh))
    | some _ =>
      throw "region must be an object with integer x, y, width, height"
  return (displayId, waitMs, region?)

private def toolScreenshotWithValidated
    (args : JVal) (live? : Option LiveDesktop) (displayId : String) (region? : Option (Int × Int × Int × Int)) :
    IO (Except String (String × Option String)) := do
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  let epoch ← nowEpoch
  let shotId ← newUuidV4
  let filename := (args.fieldStr? "filename").getD s!"screenshot_{epoch}_{shotId}.png"
  let filepath ← if let some live := wenv.live? then do
      if filename.isEmpty || filename == "." || filename == ".." || filename.contains '/' then
        return .error "Expected a screenshot filename without directory components"
      let path := live.runtime / s!"orb-{shotId}-{filename}"
      if let .error e ← OrbNetLeaf.TlsHttp.createExclFile0600 path then return .error e
      pure path
    else
      let screenshotsDir := (← getWorkingDir) / "screenshots"
      try IO.FS.createDirAll screenshotsDir catch e => return .error s!"Failed to create screenshots dir: {e}"
      pure (screenshotsDir / filename)
  let mut grimArgs := if wenv.live?.isSome then #["-s", "1"] else #[]
  if let some (rx, ry, rw, rh) := region? then
    grimArgs := grimArgs ++ #["-g", s!"{rx},{ry} {rw}x{rh}"]
  grimArgs := grimArgs.push filepath.toString
  try
    match ← runWithWayland wenv "grim" grimArgs with
    | .error e => return .error e
    | .ok (_, stderr, code) =>
      if code != 0 then return .error s!"Screenshot failed. grim error: {stderr}"
      if !(← statPath filepath.toString).exists_ then
        return .error "Screenshot file was not created"
      let rawBytes ← try IO.FS.readBinFile filepath catch e => return .error s!"Failed to read screenshot: {e}"
      let live := wenv.live?.isSome
      let retImg := (args.fieldBool? "return_image").getD live
      let imgB64? := if retImg then some (base64Encode rawBytes false true) else none
      let fields := #[("success", JVal.bool true), ("size_bytes", .nat rawBytes.size)]
      let fields := if live then fields else fields.push ("path", .str filepath.toString)
      return .ok (renderCompact (.obj fields), imgB64?)
  finally
    if wenv.live?.isSome then
      try IO.FS.removeFile filepath catch _ => pure ()

private def toolTypeText (args : JVal) (live? : Option LiveDesktop) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  let delayMs := (args.fieldNat? "delay_ms").getD 12
  let (cmdKind, inputVal) ←
    if let some txt := args.fieldStr? "text" then pure ("type", txt)
    else if let some k := args.fieldStr? "key" then pure ("key", k)
    else return .error "Either 'text' or 'key' must be provided"
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  let dStr := toString delayMs
  let wArgs ←
    if wenv.live?.isNone then
      pure (if cmdKind == "type" then #["-d", dStr, inputVal]
        else let kw := keyForWtype inputVal; #["-d", dStr, "-P", kw, "-p", kw])
    else if cmdKind == "type" then
      pure #["-d", dStr, "--", inputVal]
    else
      match (inputVal.splitOn "+").reverse with
      | key :: modifiers =>
        if key.isEmpty || !modifiers.all (fun m => ["ctrl", "alt", "shift", "logo"].contains m || m == "super") then
          return .error "Invalid key combination"
        let modifiers := modifiers.reverse.map (fun m => if m == "super" then "logo" else m)
        pure (modifiers.toArray.flatMap (fun m => #["-M", m]) ++ #["-k", key] ++
          modifiers.reverse.toArray.flatMap (fun m => #["-m", m]))
      | [] => return .error "Invalid key combination"
  match (← runWithWayland wenv "wtype" wArgs) with
  | .error e => return .error e
  | .ok (_, stderr, code) =>
    if code != 0 then return .error s!"wtype failed: {stderr}"
    return .ok s!"\{\"success\": true, \"command\": {escapeJsonString cmdKind}, \"input\": {escapeJsonString inputVal}}"

private def toolClick (args : JVal) (live? : Option LiveDesktop) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  let some x := args.fieldInt? "x" | return .error "Missing 'x' argument"
  let some y := args.fieldInt? "y" | return .error "Missing 'y' argument"
  let button := (args.fieldStr? "button").getD "left"
  if !(button == "left" || button == "middle" || button == "right") then
    return .error s!"Invalid button: {button}"
  let dbl := (args.fieldBool? "double").getD false
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  if let .error e ← moveAbsolute wenv x y then
    return .error e
  IO.sleep 50
  let clicks := if dbl then 2 else 1
  let (prog, clickArgs) := if wenv.live?.isSome then
      ("ydotool", #["click", "--next-delay=0", if button == "left" then "0xC0" else if button == "right" then "0xC1" else "0xC2"])
    else ("wlrctl", #["pointer", "click", button])
  for _ in [0:clicks] do
    match (← runWithWayland wenv prog clickArgs) with
    | .error e => return .error e
    | .ok (_, stderr, code) =>
      if code != 0 then return .error s!"{prog} pointer click failed: {stderr}"
  return .ok s!"\{\"success\": true, \"x\": {x}, \"y\": {y}, \"button\": {escapeJsonString button}, \"double\": {if dbl then "true" else "false"}}"

private def toolMouseMove (args : JVal) (live? : Option LiveDesktop) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  let some x := args.fieldInt? "x" | return .error "Missing 'x' argument"
  let some y := args.fieldInt? "y" | return .error "Missing 'y' argument"
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  if let .error e ← moveAbsolute wenv x y then
    return .error e
  return .ok s!"\{\"success\": true, \"x\": {x}, \"y\": {y}}"

private def toolScroll (args : JVal) (live? : Option LiveDesktop) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  let some amount := args.fieldInt? "amount" | return .error "Missing 'amount' argument"
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  if let (some x, some y) := (args.fieldInt? "x", args.fieldInt? "y") then
    if let .error e ← moveAbsolute wenv x y then
      return .error e
    IO.sleep 50
  let (prog, scrollArgs) := if wenv.live?.isSome then
      ("ydotool", #["mousemove", "--wheel", "--", "0", toString (-amount)])
    else ("wlrctl", #["pointer", "scroll", toString amount, "0"])
  match (← runWithWayland wenv prog scrollArgs) with
  | .error e => return .error e
  | .ok (_, stderr, code) =>
    if code != 0 then return .error s!"{prog} scroll failed: {stderr}"
    let dir := if amount ≥ 0 then "down" else "up"
    return .ok s!"\{\"success\": true, \"amount\": {amount}, \"direction\": {escapeJsonString dir}}"

private def toolI3Command (args : JVal) (live? : Option LiveDesktop) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  let some command := args.fieldStr? "command" | return .error "Missing 'command' argument"
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  if wenv.live?.isSome then
    if command.any (fun c => c == ';' || c.toNat < 32) then
      return .error "Expected a single Hyprland command"
    let words := (command.splitOn " ").filter (!·.isEmpty)
    match words with
    | [query] =>
      if ["clients", "activewindow", "workspaces", "activeworkspace", "monitors"].contains query then
        return ← runHyprctl wenv #["-j", query]
      if ["togglefloating", "fullscreen"].contains query then
        return (← runHyprctl wenv #["dispatch", "--", query]).map (fun _ => "{\"success\":true}")
      return .error "Unsupported Hyprland command"
    | dispatcher :: params =>
      if !["workspace", "movetoworkspace", "movefocus", "focuswindow", "togglefloating", "fullscreen"].contains dispatcher then
        return .error "Unsupported Hyprland dispatcher"
      return (← runHyprctl wenv #["dispatch", "--", dispatcher, String.intercalate " " params]).map (fun _ => "{\"success\":true}")
    | [] => return .error "Missing Hyprland command"
  match (← runWithWayland wenv "swaymsg" #[command]) with
  | .error e => return .error e
  | .ok (stdout, stderr, code) =>
    if code != 0 then return .error s!"swaymsg failed: {stdout} {stderr}"
    let trimmed := stdout.trimAscii.toString
    if trimmed.startsWith "[" || trimmed.startsWith "{" then
      return .ok trimmed
    return .ok s!"\{\"success\": true, \"output\": {escapeJsonString trimmed}}"

def validateGetTextArgs (args : JVal) : Except String Unit := do
  let .obj kvs := args
    | throw "Arguments must be a JSON object"
  for (k, v) in kvs do
    if k == "max_depth" then
      if v != .null then
        throw "unsupported desktop_get_text argument: max_depth requires accessibility mode, which is not implemented"
    else if k != "display" && k != "method" then
      throw s!"unsupported desktop_get_text argument: {k}"
  match args.field? "method" with
  | none | some .null => pure ()
  | some (.str raw) =>
    let method := raw.trimAscii.toString.toLower
    if method != "ocr" then
      throw s!"unsupported desktop_get_text method: {method}; only 'ocr' is implemented"
  | some _ =>
    throw "unsupported desktop_get_text method: expected 'ocr'; only 'ocr' is implemented"

private def toolGetText (args : JVal) (live? : Option LiveDesktop) : IO (Except String String) := do
  let some displayId := args.fieldStr? "display" | return .error "Missing 'display' argument"
  if let .error e := validateGetTextArgs args then
    return .error e
  let wenv ← match (← resolveWaylandEnv displayId live?) with
    | .ok e => pure e
    | .error err => return .error err
  let reqId ← newUuidV4
  let tmpPng ← if let some live := wenv.live? then do
      let path := live.runtime / s!"orb-ocr-{reqId}.png"
      if let .error e ← OrbNetLeaf.TlsHttp.createExclFile0600 path then return .error e
      pure path
    else
      let screenshotsDir := (← getWorkingDir) / "screenshots"
      try IO.FS.createDirAll screenshotsDir catch e => return .error s!"Failed to create screenshots dir: {e}"
      pure (screenshotsDir / s!"_ocr_temp_{reqId}.png")
  match (← runWithWayland wenv "grim" #[tmpPng.toString]) with
  | .error e =>
    try IO.FS.removeFile tmpPng catch _ => pure ()
    return .error e
  | .ok (_, stderr, code) =>
    if code != 0 then
      try IO.FS.removeFile tmpPng catch _ => pure ()
      return .error s!"Failed to take screenshot for OCR: {stderr}"
    let out ← runWithWayland wenv "tesseract" #[tmpPng.toString, "stdout", "-l", "eng"]
    try IO.FS.removeFile tmpPng catch _ => pure ()
    match out with
    | .error e => return .error e
    | .ok (stdout, stderr, code) =>
      if code != 0 then return .error s!"Tesseract failed: {stderr}"
      return .ok s!"--- OCR Text ---\n{stdout.trimAscii}"

/-! ### Tool Schema Definitions -/

private def mkProp (ty desc : String) : JVal :=
  .obj #[("type", .str ty), ("description", .str desc)]

def toolDefinitions : Array JVal := #[
  .obj #[
    ("name", .str "desktop_start_session"),
    ("description", .str "Start a headless Sway session or activate a biometrically approved desktop_control lease for this Hyprland session. Returns the display identifier for other desktop tools."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("mode", .obj #[("type", .str "string"), ("enum", .arr #[.str "headless", .str liveDisplay])]),
        ("request_id", mkProp "string" "Approved tether request ID for desktop_control"),
        ("mission_id", mkProp "string" "Mission ID for desktop_control"),
        ("launch_browser", mkProp "boolean" "If true, automatically launch Chromium browser after starting the session (default: false)"),
        ("url", mkProp "string" "Optional URL to open in Chromium (only used if launch_browser is true)")
      ]),
      ("required", .arr #[])
    ])
  ],
  .obj #[
    ("name", .str "desktop_stop_session"),
    ("description", .str "Stop a headless session or end the live desktop_control session."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control') returned by desktop_start_session")]),
      ("required", .arr #[.str "display"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_screenshot"),
    ("description", .str "Take a screenshot of the selected desktop. Use wait_seconds (3-5s recommended) after launching apps to let them render."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("wait_seconds", .obj #[
          ("type", .str "number"),
          ("minimum", .nat 0),
          ("maximum", .nat 30),
          ("description", .str "Seconds to wait before taking screenshot (0..30, default: 0)")
        ]),
        ("return_image", mkProp "boolean" "If true, return the image data as base64 for vision analysis (default: false)"),
        ("filename", mkProp "string" "Optional filename for the screenshot"),
        ("region", .obj #[
          ("type", .str "object"),
          ("description", .str "Optional region to capture (x, y, width, height)"),
          ("properties", .obj #[
            ("x", .obj #[("type", .str "integer")]),
            ("y", .obj #[("type", .str "integer")]),
            ("width", .obj #[("type", .str "integer")]),
            ("height", .obj #[("type", .str "integer")])
          ])
        ])
      ]),
      ("required", .arr #[.str "display"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_type"),
    ("description", .str "Send keyboard input. Provide 'text' to type characters or 'key' for special keys (Return, Tab, Escape, ctrl+a, alt+F4, etc.)."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("text", mkProp "string" "Text to type (provide either 'text' OR 'key', not both)"),
        ("key", mkProp "string" "Key combination (e.g., 'Return', 'ctrl+a', 'alt+F4')"),
        ("delay_ms", mkProp "integer" "Delay between keystrokes in milliseconds (default: 12)")
      ]),
      ("required", .arr #[.str "display"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_click"),
    ("description", .str "Click at a specific position. Coordinates are in pixels from top-left (0,0)."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("x", mkProp "integer" "X coordinate in pixels"),
        ("y", mkProp "integer" "Y coordinate in pixels"),
        ("button", .obj #[
          ("type", .str "string"),
          ("enum", .arr #[.str "left", .str "middle", .str "right"]),
          ("description", .str "Mouse button (default: 'left')")
        ]),
        ("double", mkProp "boolean" "Double-click (default: false)")
      ]),
      ("required", .arr #[.str "display", .str "x", .str "y"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_mouse_move"),
    ("description", .str "Move the mouse cursor without clicking."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("x", mkProp "integer" "X coordinate"),
        ("y", mkProp "integer" "Y coordinate")
      ]),
      ("required", .arr #[.str "display", .str "x", .str "y"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_scroll"),
    ("description", .str "Scroll the mouse wheel. Positive = down, negative = up."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("amount", mkProp "integer" "Scroll amount (positive = down, negative = up)"),
        ("x", mkProp "integer" "Optional: X coordinate to scroll at"),
        ("y", mkProp "integer" "Optional: Y coordinate to scroll at")
      ]),
      ("required", .arr #[.str "display", .str "amount"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_i3_command"),
    ("description", .str "Run a Sway command or a Hyprland window/workspace query or dispatcher on desktop_control."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("command", mkProp "string" "Sway command (e.g. 'focus right') or Hyprland command (e.g. 'clients', 'workspace 2', 'movefocus r')")
      ]),
      ("required", .arr #[.str "display", .str "command"])
    ])
  ],
  .obj #[
    ("name", .str "desktop_get_text"),
    ("description", .str "Extract visible text from the desktop using OCR (Tesseract)."),
    ("inputSchema", .obj #[
      ("type", .str "object"),
      ("properties", .obj #[
        ("display", mkProp "string" "The display identifier (e.g., ':99' or 'desktop_control')"),
        ("method", .obj #[
          ("type", .str "string"),
          ("enum", .arr #[.str "ocr"]),
          ("description", .str "Text extraction method; only OCR is implemented")
        ])
      ]),
      ("required", .arr #[.str "display"])
    ])
  ]
]

private def acquireDisplayLock
    (displayLocks : Std.Mutex (Array (Nat × Std.Mutex Unit)))
    (displayId : String) : IO (Option (Std.Mutex Unit)) := do
  match parseDisplayNum displayId with
  | .error _ => return none
  | .ok num =>
    displayLocks.atomically do
      let cur ← get
      if let some (_, m) := cur.find? (fun (k, _) => k == num) then
        return some m
      let m ← Std.Mutex.new ()
      set (cur.push (num, m))
      return some m

private def withDisplayLock {α : Type}
    (displayLocks : Std.Mutex (Array (Nat × Std.Mutex Unit)))
    (args : JVal)
    (act : IO α) : IO α := do
  match args.fieldStr? "display" with
  | none => act
  | some d =>
    match (← acquireDisplayLock displayLocks d) with
    | none => act
    | some m => m.atomically act

def dispatchTool
    (counterLock : Std.Mutex Nat)
    (displayLocks : Std.Mutex (Array (Nat × Std.Mutex Unit)))
    (name : String) (args : JVal) (live? : Option LiveDesktop := none) : IO JVal := do
  if name == "desktop_screenshot" then
    let (displayId, waitMs, region?) ← match validateScreenshotArgs args with
      | .ok v => pure v
      | .error e =>
        return .obj #[
          ("content", .arr #[.obj #[("type", .str "text"), ("text", .str e)]]),
          ("isError", .bool true)
        ]
    -- Wait outside the headless display mutex. Live waits also observe the stop signal.
    if let some live := live? then
      let deadline := (← IO.monoMsNow) + waitMs
      while (← IO.monoMsNow) < deadline && (← liveIsActive live) do
        IO.sleep 20
    else if waitMs > 0 then IO.sleep waitMs.toUInt32
    match (← withDisplayLock displayLocks args (toolScreenshotWithValidated args live? displayId region?)) with
    | .ok (txt, some b64) =>
      return .obj #[
        ("content", .arr #[
          .obj #[("type", .str "text"), ("text", .str txt)],
          .obj #[("type", .str "image"), ("data", .str b64), ("mimeType", .str "image/png")]
        ]),
        ("isError", .bool false)
      ]
    | .ok (txt, none) =>
      return .obj #[
        ("content", .arr #[.obj #[("type", .str "text"), ("text", .str txt)]]),
        ("isError", .bool false)
      ]
    | .error e =>
      return .obj #[
        ("content", .arr #[.obj #[("type", .str "text"), ("text", .str e)]]),
        ("isError", .bool true)
      ]
  let res ←
    match name with
    | "desktop_start_session" => toolStartSession counterLock args
    | "desktop_stop_session"  => withDisplayLock displayLocks args (toolStopSession args)
    | "desktop_type"          => withDisplayLock displayLocks args (toolTypeText args live?)
    | "desktop_click"         => withDisplayLock displayLocks args (toolClick args live?)
    | "desktop_mouse_move"    => withDisplayLock displayLocks args (toolMouseMove args live?)
    | "desktop_scroll"        => withDisplayLock displayLocks args (toolScroll args live?)
    | "desktop_i3_command"    => withDisplayLock displayLocks args (toolI3Command args live?)
    | "desktop_get_text"      => withDisplayLock displayLocks args (toolGetText args live?)
    | _ => pure (.error s!"Unknown tool: {name}")
  match res with
  | .ok txt =>
    return .obj #[
      ("content", .arr #[.obj #[("type", .str "text"), ("text", .str txt)]]),
      ("isError", .bool false)
    ]
  | .error err =>
    return .obj #[
      ("content", .arr #[.obj #[("type", .str "text"), ("text", .str err)]]),
      ("isError", .bool true)
    ]

def runMain (cliArgs : List String) : IO UInt32 := do
  IO.eprintln "[desktop-mcp] Starting MCP server for desktop tools..."
  let seedDisplay ← match (← getEnvNonEmpty "DISPLAY") with
    | some d =>
      match parseDisplayNum d with
      | .ok n => pure n
      | .error _ => pure 99
    | none => pure 99
  let counterLock ← Std.Mutex.new seedDisplay
  let displayLocks ← Std.Mutex.new (#[] : Array (Nat × Std.Mutex Unit))
  let liveSlot ← Std.Mutex.new (none : Option LiveDesktop)
  serveStdio fun req _cancelRef => do
    let idVal := req.fieldOrNull "id"
    let method := (req.fieldStr? "method").getD ""
    match method with
    | "initialize" =>
      return jsonRpcSuccess idVal (.obj #[
        ("protocolVersion", .str "2024-11-05"),
        ("serverInfo", .obj #[("name", .str "desktop-mcp"), ("version", .str appVersion)]),
        ("capabilities", .obj #[("tools", .obj #[("listChanged", .bool false)])])
      ])
    | "ping" =>
      return jsonRpcSuccess idVal (.obj #[])
    | "tools/list" =>
      return jsonRpcSuccess idVal (.obj #[("tools", .arr toolDefinitions)])
    | "tools/call" =>
      let params := req.fieldOrNull "params"
      let name := (params.fieldStr? "name").getD ""
      let args := (params.field? "arguments").getD (.obj #[])
      let result (res : Except String String) : JVal :=
        let (text, failed) := match res with
          | .ok text => (text, false)
          | .error text => (text, true)
        .obj #[("content", .arr #[.obj #[("type", .str "text"), ("text", .str text)]]), ("isError", .bool failed)]
      let res ← if cliArgs == ["--desktop-control"] then do
          if name == "desktop_start_session" then
            if args.fieldStr? "mode" != some liveDisplay then
              pure (result (.error "Set mode to desktop_control"))
            else
              result <$> openLiveDesktop liveSlot args
          else if args.fieldStr? "display" != some liveDisplay then
            pure (result (.error "Set display to desktop_control"))
          else if name == "desktop_stop_session" then
            liveSlot.atomically do
              if let some live ← get then
                if let .error e ← stopLiveDesktop live then
                  return result (.error e)
              return result (.ok "{\"success\":true}")
          else
            let live? ← liveSlot.atomically get
            match live? with
            | none => pure (result (.error "No active desktop_control session"))
            | some live =>
              live.commands.atomically (dispatchTool counterLock displayLocks name args (some live))
        else if (args.fieldStr? "mode" == some liveDisplay) || (args.fieldStr? "display" == some liveDisplay) then
          pure (result (.error "This desktop-mcp instance is configured for headless sessions"))
        else
          dispatchTool counterLock displayLocks name args
      return jsonRpcSuccess idVal res
    | _ =>
      return jsonRpcError idVal (-32601) s!"Method not found: {method}"
  liveSlot.atomically do
    if let some live ← get then
      closeLiveDesktop live
      set (none : Option LiveDesktop)
  IO.eprintln "[desktop-mcp] Server shutting down"
  return 0

end OrbBin.DesktopMcp
