/-
  OrbNode.Runner: Worker Configuration, Live Capacity Resize (`Orb.Kernel.nodeResizeStep`),
  Bounded Log Byte-Range Slicing (`<= 256 KiB` newline-cut), and Process-Group (`-pgid`)
  Zero-Orphan Execution for `/execute`, `raw_command`, and `lean_build`.
-/
import Orb.ErrorCode
import OrbNode.DevelopmentIdentity
import OrbNode.ProcessState
import Std.Sync.Mutex
import LeanSys.Posix
import LeanSys.Auth
import Orb.Kernel
import Orb.ManagedNode
import OrbBin.PosixExt
import OrbBin.Json
import OrbNode.Spec
import OrbNode.Posix
import OrbNode.AutoUpdate
import OrbNode.Lease
import OrbNode.Store
import OrbNode.LeanBuild
import OrbNode.FileBrowser
import OrbNode.PrivdClient
import OrbNode.Preview

namespace OrbNode.Runner

open LeanSys.Auth
open OrbBin.PosixExt
open OrbBin.Json
open OrbNode.Spec
open OrbNode.Lease
open OrbNode.Store
open OrbNode.LeanBuild
open OrbNode.FileBrowser
open OrbNode.PrivdClient

structure NodeConfig where
  bindHost            : String := "127.0.0.1"
  bindPort            : UInt16 := 3088
  nodeId              : String := "local-node"
  token               : String := ""
  tokenPrevious?      : Option String := none
  workDir             : String := "/var/lib/sandboxed-node/work"
  envFile             : String := "/etc/sandboxed-node.env"
  labels              : Array String := #[]
  allowRoot           : Bool := false
  dedicatedOwner?     : Option String := none
  adminOnly           : Bool := false
  managedSandbox      : Bool := false
  /-- `SANDBOXED_NODE_JOB_MEMORY_POOL=shared` (Core writes it for managed VMs):
      job scopes share one memory budget instead of a per-slot split. -/
  sharedJobMemory     : Bool := false
  privdSocket         : String := "/run/orb-privd.sock"
  capacityTotal       : UInt32 := 1
  sideCapacity        : UInt32 := 2
  coordinatorCapacity : UInt32 := 2
  maxQueued           : Nat := 4
  maxJobSecs          : UInt64 := 14400
  capacityPollMs      : Nat := 30000
  minFreeDiskBytes    : UInt64 := 10 * 1024 * 1024 * 1024
  envAllowlist        : Array String := #[
    "LEAN_NUM_THREADS", "LAKE_JOBS", "TURBO_LEAN_MAX_MEMORY_MB", "TURBO_LEAN_NO_AUDIT_CACHE"
  ]
  managedAuth         : ManagedAuthConfig := {}
  autoUpdateEnabled   : Bool := true
  autoUpdateStateDir  : String := ""
  autoUpdatePollSecs  : Nat := 60
  coreUrl?            : Option String := none
  deriving Repr, Inhabited

def parseBindAddr (raw : String) : String × UInt16 :=
  let s := raw.trimAscii.toString
  let parts := s.splitOn ":"
  if parts.length < 2 then
    ("127.0.0.1", 3088)
  else
    let portStr := parts.getLast!
    let host := String.intercalate ":" (parts.dropLast)
    let port := (portStr.toNat?.map (fun n => if 1 ≤ n && n ≤ 65535 then n.toUInt16 else 3088)).getD 3088
    (if host.isEmpty then "127.0.0.1" else host, port)

private def isTruthyEnv (s? : Option String) : Bool :=
  match s? with
  | some v =>
    let lv := v.trimAscii.toString.toLower
    lv == "1" || lv == "true" || lv == "yes"
  | none => false

/-- Typed capacity snapshot shared by startup, `SIGHUP`, the mtime poll and live resize. -/
structure CapacitySettings where
  capacityTotal       : UInt32 := 1
  sideCapacity        : UInt32 := 2
  coordinatorCapacity : UInt32 := 2
  minFreeDiskBytes    : UInt64 := 10 * 1024 * 1024 * 1024
  deriving Repr, BEq, Inhabited

def capacitySettingsOfConfig (cfg : NodeConfig) : CapacitySettings := {
  capacityTotal := cfg.capacityTotal
  sideCapacity := cfg.sideCapacity
  coordinatorCapacity := cfg.coordinatorCapacity
  minFreeDiskBytes := cfg.minFreeDiskBytes
}

private def parseBoundedNat? (raw : String) (lo hi : Nat) : Option Nat :=
  match raw.trimAscii.toString.toNat? with
  | some n => if lo ≤ n && n ≤ hi then some n else none
  | none => none

private def parseRequiredCapacity (label raw : String) (hi : Nat) : Except String UInt32 :=
  match parseBoundedNat? raw 1 hi with
  | some n => .ok n.toUInt32
  | none => .error s!"invalid {label} '{raw}' (expected 1..={hi})"

private def parseRequiredMinFreeGb (raw : String) : Except String UInt64 :=
  match raw.trimAscii.toString.toNat? with
  | some n =>
    let gib : Nat := 1024 * 1024 * 1024
    let maxGib : Nat := (0xFFFFFFFFFFFFFFFF : UInt64).toNat / gib
    .ok (if n > maxGib then 0xFFFFFFFFFFFFFFFF else n.toUInt64 * 1024 * 1024 * 1024)
  | none => .error s!"invalid SANDBOXED_NODE_MIN_FREE_GB '{raw}' (expected a non-negative integer)"

private def unquoteEnvValue (raw : String) : String :=
  if raw.length ≥ 2 &&
      ((raw.startsWith "\"" && raw.endsWith "\"") ||
       (raw.startsWith "'" && raw.endsWith "'")) then
    (raw.drop 1 |>.dropEnd 1).toString
  else raw

/-- Minimal systemd `EnvironmentFile=` parser: last assignment wins, optional
    `export ` prefix, `#`/`;` comments, single or double quotes. -/
private def envAssignments (content : String) : Array (String × String) := Id.run do
  let mut out : Array (String × String) := #[]
  for rawLine in content.splitOn "\n" do
    let line := rawLine.trimAscii.toString
    if line.isEmpty || line.startsWith "#" || line.startsWith ";" then
      continue
    let line := if line.startsWith "export " then (line.drop 7).toString else line
    match line.splitOn "=" with
    | keyRaw :: valueParts =>
      let key := keyRaw.trimAscii.toString
      if !key.isEmpty then
        let value := unquoteEnvValue (String.intercalate "=" valueParts |>.trimAscii.toString)
        out := out.push (key, value)
    | [] => pure ()
  return out

/-- Parse all four resource settings from env-file content over `fallback`.
    A missing key keeps the fallback; a present malformed value is an error so
    reload keeps the live settings instead of silently shrinking the node. -/
def capacitySettingsFromEnvContent (content : String) (fallback : CapacitySettings) :
    Except String CapacitySettings := do
  let vars := envAssignments content
  let get (key : String) : Option String :=
    vars.foldl (fun acc (k, v) => if k == key then some v else acc) none
  let capacity ← match get "SANDBOXED_NODE_CAPACITY" with
    | some raw => parseRequiredCapacity "SANDBOXED_NODE_CAPACITY" raw 256
    | none => pure fallback.capacityTotal
  let side ← match get "SANDBOXED_NODE_SIDE_CAPACITY" with
    | some raw => parseRequiredCapacity "SANDBOXED_NODE_SIDE_CAPACITY" raw 16
    | none => pure fallback.sideCapacity
  let coordinator ← match get "SANDBOXED_NODE_COORDINATOR_CAPACITY" with
    | some raw => parseRequiredCapacity "SANDBOXED_NODE_COORDINATOR_CAPACITY" raw 16
    | none => pure fallback.coordinatorCapacity
  let minFree ← match get "SANDBOXED_NODE_MIN_FREE_GB" with
    | some raw => parseRequiredMinFreeGb raw
    | none => pure fallback.minFreeDiskBytes
  return {
    capacityTotal := capacity
    sideCapacity := side
    coordinatorCapacity := coordinator
    minFreeDiskBytes := minFree
  }

/-- Parse a legacy/operator `capacity_override.json` over `fallback`. Optional
    fields keep the fallback (usually the env-file value); malformed JSON or an
    out-of-range required `capacity` is an error and never replaces live state. -/
def capacitySettingsFromOverrideContent (content : String) (fallback : CapacitySettings) :
    Except String CapacitySettings := do
  let .ok jv := OrbBin.Json.parse content
    | throw "malformed capacity_override.json"
  let some capacityRaw := jv.fieldNat? "capacity"
    | throw "capacity_override.json is missing capacity"
  if capacityRaw < 1 || capacityRaw > 256 then
    throw "capacity_override.json capacity is outside 1..=256"
  let side := match jv.fieldNat? "side_capacity" with
    | some n => (max 1 (min 16 n)).toUInt32
    | none => fallback.sideCapacity
  let coordinator := match jv.fieldNat? "coordinator_capacity" with
    | some n => (max 1 (min 16 n)).toUInt32
    | none => fallback.coordinatorCapacity
  let minFree := match jv.fieldNat? "min_free_gb" with
    | some n =>
      let gib : Nat := 1024 * 1024 * 1024
      let maxGib : Nat := (0xFFFFFFFFFFFFFFFF : UInt64).toNat / gib
      if n > maxGib then 0xFFFFFFFFFFFFFFFF else n.toUInt64 * 1024 * 1024 * 1024
    | none => fallback.minFreeDiskBytes
  return {
    capacityTotal := capacityRaw.toUInt32
    sideCapacity := side
    coordinatorCapacity := coordinator
    minFreeDiskBytes := minFree
  }

/-- The override wins only when it is strictly newer than the env file; equal
    mtimes (and a missing override) favour the env file, as the Rust node did. -/
def capacityOverrideTakesPrecedence
    (overrideMtime? envMtime? : Option IO.FS.SystemTime) : Bool :=
  match overrideMtime? with
  | none => false
  | some overrideMtime =>
    match envMtime? with
    | none => true
    | some envMtime => overrideMtime > envMtime

private def applyFreshCapacityOverride (current : CapacitySettings)
    (overrideContent? : Option String) (envMtime? overrideMtime? : Option IO.FS.SystemTime) :
    Except String CapacitySettings := do
  if capacityOverrideTakesPrecedence overrideMtime? envMtime? then
    match overrideContent? with
    | some raw => capacitySettingsFromOverrideContent raw current
    | none => pure current
  else
    pure current

/-- Startup resolver: env content over `base`, then a strictly newer override.
    A missing env file leaves `base` in place and still allows a fresh override. -/
def resolveStartupCapacity (base : CapacitySettings)
    (envContent? overrideContent? : Option String)
    (envMtime? overrideMtime? : Option IO.FS.SystemTime) : Except String CapacitySettings := do
  let envSettings ← match envContent? with
    | some raw => capacitySettingsFromEnvContent raw base
    | none => pure base
  applyFreshCapacityOverride envSettings overrideContent? envMtime? overrideMtime?

/-- Live reload resolver: an absent/unreadable env file keeps the running
    settings; otherwise env content applies and a strictly newer override wins. -/
def resolveReloadCapacity (live : CapacitySettings)
    (envContent? overrideContent? : Option String)
    (envMtime? overrideMtime? : Option IO.FS.SystemTime) : Except String CapacitySettings := do
  match envContent? with
  | none => pure live
  | some raw =>
    let envSettings ← capacitySettingsFromEnvContent raw live
    applyFreshCapacityOverride envSettings overrideContent? envMtime? overrideMtime?

private def readTextFile? (path : System.FilePath) : IO (Option String) := do
  try
    if ← path.pathExists then
      match ← IO.FS.readFile path |>.toBaseIO with
      | .ok raw => pure (some raw)
      | .error _ => pure none
    else pure none
  catch _ => pure none

private def fileMtime? (path : System.FilePath) : IO (Option IO.FS.SystemTime) := do
  try
    if ← path.pathExists then
      pure (some (← path.metadata).modified)
    else pure none
  catch _ => pure none

def capacityEnvMtime? (envFile : String) : IO (Option IO.FS.SystemTime) :=
  fileMtime? (System.FilePath.mk envFile)

private def overridePath (workDir : String) : System.FilePath :=
  System.FilePath.mk workDir / "capacity_override.json"

/-- Read the env file and override once and resolve the effective startup snapshot. -/
def loadCapacitySettingsFromFiles (base : CapacitySettings) (envFile workDir : String) :
    IO (Except String CapacitySettings) := do
  let envPath := System.FilePath.mk envFile
  let ovPath := overridePath workDir
  let envContent? ← readTextFile? envPath
  let envMtime? ← fileMtime? envPath
  let ovContent? ← readTextFile? ovPath
  let ovMtime? ← fileMtime? ovPath
  return resolveStartupCapacity base envContent? ovContent? envMtime? ovMtime?

def loadConfigFromEnv : IO NodeConfig := do
  let bindRaw := (← IO.getEnv "SANDBOXED_NODE_BIND").getD "127.0.0.1:3088"
  let (host, port) := parseBindAddr bindRaw
  let nodeId := ((← IO.getEnv "SANDBOXED_NODE_ID").getD "local-node").trimAscii.toString
  let token := ((← IO.getEnv "SANDBOXED_NODE_TOKEN").getD "").trimAscii.toString
  let prev? := (← IO.getEnv "SANDBOXED_NODE_TOKEN_PREVIOUS").map (·.trimAscii.toString)
    |>.filter (fun s => !s.isEmpty)
  let workDir := ((← IO.getEnv "SANDBOXED_NODE_WORK_DIR").getD "/var/lib/sandboxed-node/work").trimAscii.toString
  let envFile := ((← IO.getEnv "SANDBOXED_NODE_ENV_FILE").getD "/etc/sandboxed-node.env").trimAscii.toString
  let labelsRaw := (← IO.getEnv "SANDBOXED_NODE_LABELS").getD ""
  let labels := (labelsRaw.splitOn ",").toArray.map (·.trimAscii.toString) |>.filter (fun s => !s.isEmpty)
  let allowRoot := isTruthyEnv (← IO.getEnv "SANDBOXED_NODE_ALLOW_ROOT")
  let adminOnly :=
    isTruthyEnv (← IO.getEnv "ORB_NODE_ADMIN_ONLY") ||
    isTruthyEnv (← IO.getEnv "SANDBOXED_NODE_ADMIN_ONLY")
  let managedSandbox :=
    isTruthyEnv (← IO.getEnv "SANDBOXED_NODE_MANAGED_SANDBOX")
  let sharedJobMemory :=
    ((← IO.getEnv "SANDBOXED_NODE_JOB_MEMORY_POOL").map (·.trimAscii.toString.toLower)) == some "shared"
  let privdSocket :=
    ((← IO.getEnv "ORB_PRIVD_SOCKET").map (·.trimAscii.toString)
      |>.filter (!·.isEmpty)).getD "/run/orb-privd.sock"
  let cap := ((← IO.getEnv "SANDBOXED_NODE_CAPACITY") >>= String.toNat?).getD OrbNode.Spec.defaultNodeCapacity
  let capClamped : UInt32 := (max 1 (min 256 cap)).toUInt32
  let sideCap := ((← IO.getEnv "SANDBOXED_NODE_SIDE_CAPACITY") >>= String.toNat?).getD OrbNode.Spec.defaultSideCapacity
  let coordCap := ((← IO.getEnv "SANDBOXED_NODE_COORDINATOR_CAPACITY") >>= String.toNat?).getD 2
  let maxQueued := ((← IO.getEnv "SANDBOXED_NODE_MAX_QUEUED") >>= String.toNat?).getD (capClamped.toNat * 4)
  let maxJobSecs := ((← IO.getEnv "SANDBOXED_NODE_MAX_JOB_SECS") >>= String.toNat?).getD 14400
  let minFreeGb := ((← IO.getEnv "SANDBOXED_NODE_MIN_FREE_GB") >>= String.toNat?).getD 10
  let capacityPollMs := ((← IO.getEnv "SANDBOXED_NODE_CAPACITY_POLL_MS") >>= String.toNat?).getD 30000
  let allowRaw := (← IO.getEnv "SANDBOXED_NODE_ENV_ALLOWLIST").getD
    "LEAN_NUM_THREADS,LAKE_JOBS,TURBO_LEAN_MAX_MEMORY_MB,TURBO_LEAN_NO_AUDIT_CACHE"
  let allowKeys := (allowRaw.splitOn ",").toArray.map (·.trimAscii.toString) |>.filter (fun s => !s.isEmpty)
  let managedAuth ← loadManagedAuthFromEnv workDir
  let baseSettings : CapacitySettings := {
    capacityTotal := capClamped
    sideCapacity := (max 1 (min 16 sideCap)).toUInt32
    coordinatorCapacity := (max 1 (min 16 coordCap)).toUInt32
    minFreeDiskBytes := minFreeGb.toUInt64 * 1024 * 1024 * 1024
  }
  let resolvedSettings ← loadCapacitySettingsFromFiles baseSettings envFile workDir
  let capacitySettings := match resolvedSettings with
    | .ok settings => settings
    | .error _ => baseSettings
  let autoUpdateDisabled :=
    match (← IO.getEnv "SANDBOXED_NODE_AUTO_UPDATE") with
    | some v =>
      let lv := v.trimAscii.toString.toLower
      lv == "0" || lv == "false" || lv == "no"
    | none => false
  let autoUpdateStateDir ← OrbNode.AutoUpdate.defaultStateDir workDir
  let autoUpdatePollSecs := max 5 (((← IO.getEnv "SANDBOXED_NODE_UPDATE_POLL_SECS") >>= String.toNat?).getD 60)
  let coreUrl? :=
    ((← IO.getEnv "SANDBOXED_NODE_CORE_URL").orElse (fun _ => none)).map (·.trimAscii.toString)
      |>.filter (!·.isEmpty)
  let cfg : NodeConfig := {
    bindHost := host
    bindPort := port
    nodeId := if nodeId.isEmpty then "local-node" else nodeId
    token := token
    tokenPrevious? := prev?
    workDir := workDir
    envFile := envFile
    labels := labels
    allowRoot := allowRoot
    dedicatedOwner? := ← IO.getEnv "ORB_NODE_DEDICATED_OWNER_ID"
    adminOnly := adminOnly
    managedSandbox := managedSandbox
    sharedJobMemory := sharedJobMemory
    privdSocket := privdSocket
    capacityTotal := capacitySettings.capacityTotal
    sideCapacity := capacitySettings.sideCapacity
    coordinatorCapacity := capacitySettings.coordinatorCapacity
    maxQueued := max 1 maxQueued
    maxJobSecs := maxJobSecs.toUInt64
    capacityPollMs := max 100 capacityPollMs
    minFreeDiskBytes := capacitySettings.minFreeDiskBytes
    envAllowlist := allowKeys
    managedAuth := managedAuth
    autoUpdateEnabled := !autoUpdateDisabled
    autoUpdateStateDir := autoUpdateStateDir
    autoUpdatePollSecs := autoUpdatePollSecs
    coreUrl? := coreUrl?
  }
  return cfg

/-! ### Bounded Log Byte-Range Slicing (`GET /jobs/:id/log?offset=N&max_bytes=M`) -/

structure LogSliceResult where
  offset     : UInt64
  nextOffset : UInt64
  logLen     : UInt64
  data       : String
  deriving Repr, BEq

/-- Trim any trailing incomplete multi-byte UTF-8 sequence from `sub` (up to 3 bytes) when `sub`
    ends before `total` or mid-write, returning `(validSlice, trimmedLen)`. If an earlier byte in
    `sub` is genuinely invalid UTF-8, replaces only malformed byte runs with `?` while still keeping
    a trailing incomplete starter sequence unread for the next poll! -/
private def trimIncompleteUtf8Suffix (sub : ByteArray) : ByteArray := Id.run do
  if sub.isEmpty then return sub
  if (String.fromUTF8? sub).isSome then return sub
  -- Check if the last 1..3 bytes form an incomplete leading/continuation UTF-8 suffix
  let sz := sub.size
  for trimN in [1, 2, 3] do
    if trimN <= sz then
      let leadIdx := sz - trimN
      let lead := sub.get! leadIdx
      let expectedLen : Nat :=
        if (lead &&& 0xE0) == 0xC0 then 2
        else if (lead &&& 0xF0) == 0xE0 then 3
        else if (lead &&& 0xF8) == 0xF0 then 4
        else 0
      if expectedLen > trimN then
        let mut allCont := true
        for k in [leadIdx + 1 : sz] do
          if (sub.get! k &&& 0xC0) != 0x80 then
            allCont := false
        if allCont then
          return sub.extract 0 leadIdx
  return sub

private def decodeUtf8LossyPreservingValid (sub : ByteArray) : String := Id.run do
  if let some s := String.fromUTF8? sub then
    return s
  let mut out := ""
  let mut i : Nat := 0
  while i < sub.size do
    let b0 := sub.get! i
    if b0 < 0x80 then
      out := out.push (Char.ofNat b0.toNat)
      i := i + 1
    else
      let seqLen : Nat :=
        if (b0 &&& 0xE0) == 0xC0 then 2
        else if (b0 &&& 0xF0) == 0xE0 then 3
        else if (b0 &&& 0xF8) == 0xF0 then 4
        else 1
      if seqLen > 1 && i + seqLen <= sub.size then
        match String.fromUTF8? (sub.extract i (i + seqLen)) with
        | some ch =>
          out := out ++ ch
          i := i + seqLen
        | none =>
          out := out.push '?'
          i := i + 1
      else
        out := out.push '?'
        i := i + 1
  return out

/-- Core pure log-window slicer given `window` (`rawLog[offset .. offset + window.size]`), `offset`,
    and total `fileLen` (`fstatSize`), cutting at the last `\n` when not at EOF and leaving any
    trailing incomplete UTF-8 multi-byte sequence unread while the job is active (`!isTerminal`),
    while consuming trailing malformed bytes lossily (`\uFFFD`) once the job is terminal (`isTerminal`)
    so Core's `next_offset >= log_len` drain loop always terminates! -/
def sliceJobLogWindow
    (window : ByteArray) (offset : UInt64) (fileLen : UInt64)
    (maxBytes : Nat := 262144) (isTerminal : Bool := false) : LogSliceResult := Id.run do
  if offset >= fileLen || window.isEmpty then
    let clamped := min offset fileLen
    return {
      offset := clamped
      nextOffset := clamped
      logLen := fileLen
      data := ""
    }
  let cap := max 4 (min 262144 maxBytes)
  let rawLen := min window.size cap
  -- `preadByteArray` can observe bytes appended after `fstatSize` on a live log.
  -- Advance `effFileLen` to at least `offset + rawLen` so `nextOffset ≤ logLen` always holds.
  let effFileLen := max fileLen (offset + rawLen.toUInt64)
  let atEof := offset + rawLen.toUInt64 >= effFileLen
  let mut cutLen := rawLen
  if !atEof then
    let mut k := rawLen
    while k > 0 do
      k := k - 1
      if window.get! k == 10 then
        cutLen := k + 1
        break
  let rawSub := window.extract 0 cutLen
  let trimmed := if isTerminal && atEof then rawSub else trimIncompleteUtf8Suffix rawSub
  let text := decodeUtf8LossyPreservingValid trimmed
  return {
    offset := offset
    nextOffset := offset + trimmed.size.toUInt64
    logLen := effFileLen
    data := text
  }

/-- Slice in-memory `rawLog` from `offset` up to `clampedMax` (`4..=262144` bytes). -/
def sliceJobLogBytes (rawLog : ByteArray) (offset : Nat) (maxBytes : Nat := 262144) (isTerminal : Bool := false) : LogSliceResult :=
  let total := rawLog.size
  if offset >= total then
    { offset := total.toUInt64, nextOffset := total.toUInt64, logLen := total.toUInt64, data := "" }
  else
    let cap := max 4 (min 262144 maxBytes)
    let window := rawLog.extract offset (min total (offset + cap))
    sliceJobLogWindow window offset.toUInt64 total.toUInt64 maxBytes isTerminal

/-- Seek-based bounded log file reader (`fstatSize` + `preadByteArray` of at most `262144` bytes)
    so `/jobs/:id/log` polls never load multi-gigabyte logs into memory! -/
def readJobLogSliceBounded
    (logPath? : Option String) (offset : UInt64)
    (maxBytes : Nat := 262144) (isTerminal : Bool := false) : IO LogSliceResult := do
  let empty : LogSliceResult := { offset := 0, nextOffset := 0, logLen := 0, data := "" }
  let some lp := logPath? | return empty
  let cap := max 4 (min 262144 maxBytes)
  match ← LeanSys.Posix.withFd lp 0 (fun fd => do
    let fileLen ← match ← LeanSys.Posix.fstatSize fd with
      | .ok sz => pure sz
      | .error e => return .error e
    if offset >= fileLen then
      return .ok { offset := fileLen, nextOffset := fileLen, logLen := fileLen, data := "" }
    let window ← LeanSys.Posix.preadByteArray fd offset cap
    return .ok (sliceJobLogWindow window offset fileLen cap isTerminal)
  ) with
  | .ok res => return res
  | .error _ => return empty

/-- Seek-based bounded 64 KiB log tail reader (`fstatSize` + `preadByteArray` from `max 0 (size - 65536)`). -/
def readJobLogTailBounded (logPath? : Option String) (tailMax : Nat := 65536) : IO (Option String) := do
  let some lp := logPath? | return none
  match ← LeanSys.Posix.withFd lp 0 (fun fd => do
    let fileLen ← match ← LeanSys.Posix.fstatSize fd with
      | .ok sz => pure sz
      | .error e => return .error e
    if fileLen == 0 then
      return .ok ""
    let startOff : UInt64 := if fileLen > tailMax.toUInt64 then fileLen - tailMax.toUInt64 else 0
    let sub ← LeanSys.Posix.preadByteArray fd startOff tailMax
    -- Skip any leading UTF-8 continuation bytes if `startOff > 0` landed mid-character
    let mut skip : Nat := 0
    if startOff > 0 then
      while skip < min 3 sub.size && (sub.get! skip &&& 0xC0) == 0x80 do
        skip := skip + 1
    let clean := trimIncompleteUtf8Suffix (sub.extract skip sub.size)
    return .ok (decodeUtf8LossyPreservingValid clean)
  ) with
  | .ok s => return some s
  | .error _ => return none

/-! ### Live Process-Group Job State, Linux `/proc` Child-Tool Inspection, & Reconciler -/

/-- Format a non-zero job exit error, surfacing any `execvp`/`chdir` diagnostic (`E2BIG`, `ENOENT`,
    `EACCES`, `ENOEXEC`) from `logPath?` (or synthesizing an `E2BIG` reason if `pipe_stdin`
    `/bin/sh` exited before opening `logPath?` due to `MAX_ARG_STRLEN`) when exit code is `126`/`127`. -/
def formatJobExitError (codeInt : Int) (logPath? : Option String) (oomKilled : Bool := false) : IO (Option String) := do
  if codeInt == 0 then
    return none
  let base := s!"command exited with code {codeInt}"
  if oomKilled then
    return some s!"{base}: {Orb.ErrorCode.cgroupOomDetail}"
  if codeInt == 126 || codeInt == 127 then
    if let some raw ← readJobLogTailBounded logPath? 4096 then
      let lines := (raw.splitOn "\n").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      if let some lastLine := lines.getLast? then
        return some s!"{base}: {lastLine}"
    let reason :=
      if codeInt == 127 then "failed to exec command: No such file or directory (os error 2)"
      else "failed to exec command: Permission denied or Argument list too long (os error 7)"
    return some s!"{base}: {reason}"
  return some base

/-- Compute deadline (`Option UInt64` seconds) for a job payload (`src/node/runner.rs:1312-1316`):
    non-side `raw_command` jobs with `long_running == true` have NO deadline when `timeout_secs` is
    absent, and honor an explicit `timeout_secs` without clamping to `maxJobSecs`. -/
def computeJobTimeoutSecs (kind : String) (payload : JVal) (maxJobSecs : UInt64) : Option UInt64 :=
  let side := (payload.fieldBool? "side_question").getD false
  let longRunning := (payload.fieldBool? "long_running").getD false
  if kind == "raw_command" && longRunning && !side then
    (payload.fieldUInt64? "timeout_secs").map (fun s => max 1 s)
  else
    let raw := (payload.fieldUInt64? "timeout_secs").getD maxJobSecs
    some (max 1 (min maxJobSecs raw))

structure ProcLivenessSample where
  procMissing : UInt8
  isZombie    : UInt8
  actualPid   : UInt32
  actualTicks : UInt64
  bootId      : String := ""
  deriving Repr, BEq, Inhabited

/-- Read the Linux kernel boot UUID (`/proc/sys/kernel/random/boot_id`) so liveness samples and
    signals fail closed if `/proc` is unmounted or `boot_id` rotated across a host reboot. -/
def readKernelBootId : IO String := do
  match ← (IO.FS.readFile (System.FilePath.mk "/proc/sys/kernel/random/boot_id")).toBaseIO with
  | .ok raw => return raw.trimAscii.toString
  | .error _ => return ""

/-- Parse Linux `/proc/<pid>/stat` after the last `)` of `(comm)`:
    - field 3 (`fields[0]` after `") "`) is process state (`Z` / `X` = zombie/dead)
    - field 22 (`fields[19]` after `") "`, 1-based field 22 in `proc(5)`) is `starttime` in clock ticks.
    Handles arbitrary spaces and nested parentheses inside `comm`. -/
def parseProcStatLiveness (statRaw : String) (fallbackPid : UInt32 := 0) (bootId : String := "") : ProcLivenessSample := Id.run do
  let partsOpen := statRaw.splitOn "("
  if partsOpen.length < 2 then
    return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let pidParsed : UInt32 :=
    (partsOpen.head!.trimAscii.toString.toNat?.map (·.toUInt32)).getD fallbackPid
  let afterOpen := String.intercalate "(" partsOpen.tail!
  let partsClose := afterOpen.splitOn ") "
  if partsClose.length < 2 then
    return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let rest := partsClose.getLast!
  let fields := (rest.splitOn " ").filter (fun s => !s.isEmpty) |>.toArray
  if fields.size < 20 then
    return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let st := fields[0]!
  let ticksRaw := fields[19]!.trimAscii.toString
  let some ticksNat := ticksRaw.toNat?
    | return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let ticks := ticksNat.toUInt64
  if ticks == 0 || pidParsed == 0 then
    return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let zombie : UInt8 := if st == "Z" || st == "X" || st == "x" then 1 else 0
  return {
    procMissing := 0
    isZombie := zombie
    actualPid := pidParsed
    actualTicks := ticks
    bootId := bootId
  }

def sampleProcLiveness (pid : UInt64) : IO ProcLivenessSample := do
  if pid == 0 || pid > 0xFFFFFFFF then
    return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let bootId ← readKernelBootId
  if bootId.isEmpty then
    return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
  let statPath := System.FilePath.mk s!"/proc/{pid}/stat"
  match ← (IO.FS.readFile statPath).toBaseIO with
  | .ok raw => return parseProcStatLiveness raw pid.toUInt32 bootId
  | .error _ => return { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }

private structure ProcStatEntry where
  ppid       : UInt32
  comm       : String
  cmdline    : String
  startTicks : UInt64 := 0

private def isHarnessProc (e : ProcStatEntry) : Bool :=
  let c := e.comm
  let cmd := e.cmdline
  if c == "opencode" || c == "claude" || c == "codex" || c == "grok" ||
     c == "agy" || c == "antigravity" || c == "vibe-acp" || c == "pi" then true
  else if c == "node" || c == "bun" then
    (cmd.splitOn "opencode").length > 1 || (cmd.splitOn "claude").length > 1 ||
    (cmd.splitOn "codex").length > 1 || (cmd.splitOn "grok").length > 1 ||
    (cmd.splitOn "antigravity").length > 1 || (cmd.splitOn "agy").length > 1 ||
    (cmd.splitOn "pi-coding-agent").length > 1 || (cmd.splitOn "--mode rpc").length > 1
  else false

private def isAuxHarnessHelper (e : ProcStatEntry) : Bool :=
  let c := e.comm
  let cmd := e.cmdline
  (c.splitOn "mcp").length > 1 ||
  (cmd.splitOn "sandboxed-mcp").length > 1 ||
  (cmd.splitOn "turbo-lean mcp").length > 1 ||
  (cmd.splitOn "control_mcp").length > 1 ||
  (cmd.splitOn "mcp-stdio").length > 1 ||
  (cmd.splitOn "--mcp").length > 1 ||
  (c == "cat" && (cmd == "cat" || cmd.startsWith "cat ")) ||
  c == "systemd-run" || c == "nsenter" || c == "script" || c == "sandboxed-launch" ||
  (cmd.splitOn "--sandboxed-scope-exec-cleared-env").length > 1 ||
  (c == "env" && cmd.startsWith "env -i ") ||
  (cmd.splitOn ".sandboxed-sh-opencode-cmd.sh").length > 1 ||
  (cmd.splitOn "orb-native-plan").length > 1

/-- Anchored child-tool identity taken from one `/proc/<pid>/stat` read (`SM-20`).
    `startTicks == 0` or an empty `bootId` is never a signal target. -/
structure ChildToolAnchor where
  pid        : UInt32
  startTicks : UInt64
  bootId     : String
  deriving Repr, BEq, Inhabited

/-- Inspect `/proc` process subtree below `rootPid` (plus any PIDs in `scopeUnit?`, matching
    `src/node/tool_interrupt.rs`) and return active descendant child-tool identities
    `(pid, start_ticks, boot_id)` from the same `/proc/<pid>/stat` read used to classify them
    (never including `rootPid`, harness PIDs, MCP stdio sidecars, missing `/proc`, zombies,
    `start_ticks == 0`, an empty `boot_id`, or a boot id that disagrees with the scan's kernel boot id). -/
def collectInflightChildToolPids (rootPid : UInt64) (scopeUnit? : Option String := none) : IO (Array ChildToolAnchor) := do
  let procRoot := System.FilePath.mk "/proc"
  if !(← procRoot.isDir) || rootPid == 0 then return #[]
  let bootId ← readKernelBootId
  if bootId.isEmpty then return #[]
  let .ok entries ← procRoot.readDir |>.toBaseIO | return #[]
  let mut table : Std.HashMap UInt32 ProcStatEntry := {}
  let mut children : Std.HashMap UInt32 (Array UInt32) := {}
  let mut unitSeeds : Array UInt32 := #[]
  let unitNeedle? := scopeUnit?.map (fun u => s!"/{u}")
  for item in entries do
    if let some pidNat := item.fileName.toNat? then
      let pid := pidNat.toUInt32
      if let .ok statRaw ← IO.FS.readFile (item.path / "stat") |>.toBaseIO then
        let sample := parseProcStatLiveness statRaw pid bootId
        let partsOpen := statRaw.splitOn "("
        if partsOpen.length ≥ 2 then
          let afterOpen := String.intercalate "(" partsOpen.tail!
          let partsClose := afterOpen.splitOn ") "
          if partsClose.length ≥ 2 then
            let rest := partsClose.getLast!
            let comm := String.intercalate ") " partsClose.dropLast
            let fields := (rest.splitOn " ").filter (fun s => !s.isEmpty)
            if let st :: ppidStr :: _ := fields then
              if st != "Z" && st != "X" && st != "x" &&
                  sample.procMissing == 0 && sample.isZombie == 0 &&
                  sample.actualPid == pid && sample.actualTicks != 0 &&
                  sample.bootId == bootId then
                if let some ppidNat := ppidStr.toNat? then
                  let ppid := ppidNat.toUInt32
                  let cmdline ← match ← IO.FS.readBinFile (item.path / "cmdline") |>.toBaseIO with
                    | .ok b =>
                      let s := String.fromUTF8? (b.foldl (fun acc x => if x == 0 then acc.push 32 else acc.push x) ByteArray.empty) |>.getD ""
                      pure s.trimAscii.toString
                    | .error _ => pure ""
                  table := table.insert pid { ppid, comm, cmdline, startTicks := sample.actualTicks }
                  let curKids := (children.get? ppid).getD #[]
                  children := children.insert ppid (curKids.push pid)
                  if let some needle := unitNeedle? then
                    if let .ok cg ← IO.FS.readFile (item.path / "cgroup") |>.toBaseIO then
                      if (cg.splitOn "\n").any (fun line => line.trimAscii.toString.endsWith needle) then
                        unitSeeds := unitSeeds.push pid
  let rootU32 := rootPid.toUInt32
  let mut subtree : Std.HashMap UInt32 Unit := {}
  let mut stack : Array UInt32 := #[rootU32] ++ unitSeeds
  while !stack.isEmpty do
    let p := stack.back!
    stack := stack.pop
    if !subtree.contains p then
      subtree := subtree.insert p ()
      if let some kids := children.get? p then
        stack := stack ++ kids
  if subtree.isEmpty then return #[]
  let mut harnessPids : Std.HashMap UInt32 Unit := {}
  for (p, _) in subtree.toList do
    if let some info := table.get? p then
      if isHarnessProc info then
        harnessPids := harnessPids.insert p ()
  let mut candidateRoots : Array UInt32 := #[]
  if !harnessPids.isEmpty then
    for (hp, _) in harnessPids.toList do
      if let some kids := children.get? hp then
        for k in kids do
          if !harnessPids.contains k then
            candidateRoots := candidateRoots.push k
  else
    -- Descend through `systemd-run`, `--sandboxed-scope-exec-cleared-env`, and `env -i` wrappers
    -- (and find any scope root PID whose parent lies outside `subtree`) so the top-level payload shell
    -- (`bash -lc ...` or `lean`) acts as the effective job root rather than being misclassified as a child tool!
    let mut scopeRoots : Array UInt32 := #[rootU32]
    for (p, _) in subtree.toList do
      if let some info := table.get? p then
        if !subtree.contains info.ppid && !scopeRoots.contains p then
          scopeRoots := scopeRoots.push p
    let mut effRoots : Std.HashMap UInt32 Unit := {}
    for sr in scopeRoots do
      let mut cur := sr
      for _ in [0:6] do
        let shouldStep := match table.get? cur with
          | some info =>
            info.comm == "systemd-run" ||
            (info.cmdline.splitOn "--sandboxed-scope-exec-cleared-env").length > 1 ||
            (info.comm == "env" && info.cmdline.startsWith "env -i ")
          | none => false
        if shouldStep then
          if let some kids := children.get? cur then
            if let some firstKid := kids[0]? then
              cur := firstKid
      effRoots := effRoots.insert cur ()
    for (p, _) in subtree.toList do
      if p != rootU32 && !effRoots.contains p then
        let defEntry : ProcStatEntry := { ppid := 0, comm := "", cmdline := "" }
        let info := (table.get? p).getD defEntry
        if !isAuxHarnessHelper info then
          candidateRoots := candidateRoots.push p
  let mut toolPids : Array ChildToolAnchor := #[]
  let mut seenTools : Std.HashMap UInt32 Unit := {}
  let mut toolStack := candidateRoots
  while !toolStack.isEmpty do
    let p := toolStack.back!
    toolStack := toolStack.pop
    if !seenTools.contains p && p != rootU32 && !harnessPids.contains p then
      seenTools := seenTools.insert p ()
      if let some info := table.get? p then
        if isAuxHarnessHelper info then
          if harnessPids.isEmpty then
            if let some kids := children.get? p then
              toolStack := toolStack ++ kids
        else if info.startTicks != 0 && p > 1 then
          toolPids := toolPids.push { pid := p, startTicks := info.startTicks, bootId := bootId }
          if let some kids := children.get? p then
            toolStack := toolStack ++ kids
  return toolPids.qsort (fun a b => a.pid < b.pid)

/-- Execute one `Orb.ManagedNode.ProcOp` (`0=observeAlive`, `1=observeDead`, `2=sigterm`, `3=sigkill`)
    against `(expectedPid, expectedTicks, expectedBootId)` by re-reading `/proc/<pid>/stat` +
    `/proc/sys/kernel/random/boot_id` and gating via `Orb.ManagedNode.stepProcSlice` and
    `Orb.ManagedNode.verifyProcLivenessAdmit`. Returns `(nextPhase, admitted)`. Never signals a reused
    or unsampled PID! -/
def stepVerifiedPgrpOp
    (curPhase opCode : UInt8) (expectedPid : UInt64) (expectedTicks : UInt64)
    (sampleOverride? : Option ProcLivenessSample := none)
    (expectedBootId : String := "") : IO (UInt8 × Bool) := do
  if expectedPid == 0 || expectedPid > 0xFFFFFFFF || expectedTicks == 0 then
    return (2, false)
  let rawSample ← match sampleOverride? with
    | some s => pure s
    | none => sampleProcLiveness expectedPid
  let bootMismatch :=
    !expectedBootId.isEmpty && (rawSample.bootId.isEmpty || rawSample.bootId != expectedBootId)
  let sample : ProcLivenessSample :=
    if bootMismatch then
      { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := "" }
    else
      rawSample
  let admit := Orb.ManagedNode.verifyProcLivenessAdmit curPhase opCode sample.procMissing sample.isZombie
    expectedPid.toUInt32 sample.actualPid expectedTicks sample.actualTicks
  if admit != 1 then
    return (curPhase, false)
  let stIn : Orb.ManagedNode.ProcSliceState := {
    phaseCode := curPhase
    leaderPid := expectedPid.toUInt32
    leaderTicks := expectedTicks
  }
  let ev : Orb.ManagedNode.ProcSliceEvent := {
    opCode := opCode
    procMissing := sample.procMissing
    isZombie := sample.isZombie
    actualPid := sample.actualPid
    actualTicks := sample.actualTicks
  }
  let (stOut, effs) := Orb.ManagedNode.stepProcSlice stIn ev
  if effs.isEmpty then
    return (curPhase, false)
  for eff in effs do
    match eff with
    | .persistLeader _ _ _ => pure ()
    | .sendSignal sig p ticks =>
      if p > 1 && ticks != 0 && sample.procMissing == 0 && sample.isZombie == 0 && !bootMismatch then
        if Orb.ManagedNode.verifyProcLivenessAdmit curPhase opCode sample.procMissing sample.isZombie
            expectedPid.toUInt32 sample.actualPid expectedTicks sample.actualTicks == 1 then
          OrbNode.Posix.killPgrp p.toUInt64 sig.toUInt32
  return (stOut.phaseCode, true)

/-- Escalate termination (`alive -> termSent (SIGTERM) -> killSent (SIGKILL) -> dead`) for a tracked
    process group `(pid, startTicks, expectedBootId)` with mandatory `/proc/<pid>/stat` + `boot_id`
    re-verification via `Orb.ManagedNode.verifyProcLivenessAdmit` before EVERY signal (`SM-20`).
    If the process already exited, `/proc` is missing (`procMissing == 1`), became a zombie, or its
    PID was reused with different `startTicks`, transitions cleanly via `observeDead` without signalling. -/
def terminateVerifiedPgrp
    (curPhase : UInt8) (pid : UInt64) (startTicks : UInt64)
    (sampleOverride? : Option ProcLivenessSample := none)
    (expectedBootId : String := "") : IO UInt8 := do
  if pid ≤ 1 || pid > 0xFFFFFFFF then
    return 2
  if startTicks == 0 then
    return 2
  let mut ph := if curPhase == 0 then 1 else curPhase
  if ph == 2 then
    return 2
  if ph == 1 then
    let (phTerm, sentTerm) ← stepVerifiedPgrpOp ph 2 pid startTicks sampleOverride? expectedBootId
    ph := phTerm
    if !sentTerm then
      let (phDead, _) ← stepVerifiedPgrpOp ph 1 pid startTicks sampleOverride? expectedBootId
      return phDead
  if ph == 3 then
    let (phKill, sentKill) ← stepVerifiedPgrpOp ph 3 pid startTicks sampleOverride? expectedBootId
    ph := phKill
    if !sentKill then
      let (phDead, _) ← stepVerifiedPgrpOp ph 1 pid startTicks sampleOverride? expectedBootId
      return phDead
  let (phFinal, obsDead) ← stepVerifiedPgrpOp ph 1 pid startTicks sampleOverride? expectedBootId
  return if obsDead then phFinal else ph

/-- Discover active container leaders for `workspaceId` strictly from the durable `container_leaders`
    SQLite runtime table verified via `/proc/<leader_pid>/stat` + `Orb.ManagedNode.stepProcSlice`
    (never by scanning `/proc/*/environ`, `SM-20`). Marks stale/dead/reused-PID leaders `dead (2)`. -/
def resolveLiveContainerLeaders
    (l : Ledger) (workspaceId : String) : IO (Array ContainerLeaderRecord) := do
  let .ok allRows ← l.listContainerLeaders | return #[]
  let nowTs ← nowRfc3339
  let mut live : Array ContainerLeaderRecord := #[]
  for rec in allRows do
    if rec.workspaceId == workspaceId then
      if rec.nodeBootEpoch != l.nodeBootEpoch || rec.procPhase == 2 || rec.leaderPid == 0 || rec.startTicks == 0 then
        if rec.procPhase != 2 then
          discard <| l.upsertContainerLeader { rec with procPhase := 2, updatedAt := nowTs }
      else
        let sample ← sampleProcLiveness rec.leaderPid.toUInt64
        let probePh : UInt8 := if rec.procPhase == 0 || rec.procPhase == 1 then rec.procPhase else 1
        let aliveAdmit := Orb.ManagedNode.verifyProcLivenessAdmit probePh 0 sample.procMissing sample.isZombie
          rec.leaderPid sample.actualPid rec.startTicks sample.actualTicks
        let stIn : Orb.ManagedNode.ProcSliceState := {
          phaseCode := probePh
          leaderPid := rec.leaderPid
          leaderTicks := rec.startTicks
        }
        let evAlive : Orb.ManagedNode.ProcSliceEvent := {
          opCode := 0
          procMissing := sample.procMissing
          isZombie := sample.isZombie
          actualPid := sample.actualPid
          actualTicks := sample.actualTicks
        }
        let (stAlive, effAlive) := Orb.ManagedNode.stepProcSlice stIn evAlive
        if aliveAdmit == 1 && !effAlive.isEmpty then
          let nextRec := { rec with procPhase := stAlive.phaseCode, updatedAt := nowTs }
          if rec.procPhase != stAlive.phaseCode then
            discard <| l.upsertContainerLeader nextRec
          live := live.push nextRec
        else
          let (phDead, _) ← stepVerifiedPgrpOp rec.procPhase 1 rec.leaderPid.toUInt64 rec.startTicks (some sample)
          let deadCode : UInt8 := if phDead == 2 then 2 else 2
          discard <| l.upsertContainerLeader { rec with procPhase := deadCode, updatedAt := nowTs }
  return live

/-- Pure admission gate for signalling an enumerated child-tool snapshot `anchor` against a fresh
    `/proc/<pid>/stat` + `boot_id` re-sample (`SM-20`): passes `anchor.startTicks` as `leaderTicks`
    and `resample.actualTicks` as `actualTicks` to `Orb.ManagedNode.verifyProcLivenessAdmit`, and
    requires non-empty matching `bootId`, `procMissing == 0`, `isZombie == 0`, and `pid > 1`. -/
def verifyChildToolSignalAdmit
    (anchor : ChildToolAnchor) (resample : ProcLivenessSample)
    (expectedBootId : String := "") : Bool :=
  anchor.pid > 1 &&
  anchor.startTicks != 0 &&
  !anchor.bootId.isEmpty &&
  (expectedBootId.isEmpty || anchor.bootId == expectedBootId) &&
  resample.procMissing == 0 &&
  resample.isZombie == 0 &&
  resample.actualTicks != 0 &&
  !resample.bootId.isEmpty &&
  resample.bootId == anchor.bootId &&
  Orb.ManagedNode.verifyProcLivenessAdmit 1 2 resample.procMissing resample.isZombie
    anchor.pid resample.actualPid anchor.startTicks resample.actualTicks == 1

/-- Re-sample `anchor.pid` (or apply `sampleOverride?`) and send `SIGINT` only when
    `verifyChildToolSignalAdmit` admits `(anchor.pid, anchor.startTicks, anchor.bootId)` (`SM-20`). -/
def sigintAnchoredChildTool
    (anchor : ChildToolAnchor)
    (expectedBootId : String := "")
    (sampleOverride? : Option ProcLivenessSample := none) : IO Bool := do
  if anchor.pid ≤ 1 || anchor.startTicks == 0 || anchor.bootId.isEmpty then
    return false
  if !expectedBootId.isEmpty && anchor.bootId != expectedBootId then
    return false
  let resample ← match sampleOverride? with
    | some s => pure s
    | none => sampleProcLiveness anchor.pid.toUInt64
  if !verifyChildToolSignalAdmit anchor resample expectedBootId then
    return false
  let rc ← killSig (Int64.ofNat anchor.pid.toNat) 2
  return rc == 0

/-- Return anchored live child-tool identities below `(rootPid, expectedRootTicks, expectedBootId)`
    only after verifying the job leader itself is still alive with matching `(pid, start_ticks, boot_id)`. -/
def collectVerifiedInflightChildTools
    (rootPid : UInt64) (scopeUnit? : Option String := none)
    (expectedRootTicks : UInt64 := 0) (expectedBootId : String := "") : IO (Array ChildToolAnchor) := do
  if expectedRootTicks == 0 || expectedBootId.isEmpty then
    return #[]
  let (_, rootAlive) ← stepVerifiedPgrpOp 1 0 rootPid expectedRootTicks none expectedBootId
  if !rootAlive then
    return #[]
  let anchors ← collectInflightChildToolPids rootPid scopeUnit?
  return anchors.filter (fun a => a.pid > 1 && a.startTicks != 0 && a.bootId == expectedBootId)

def sigintInflightChildTools (rootPid : UInt64) (scopeUnit? : Option String := none)
    (expectedRootTicks : UInt64 := 0) (expectedBootId : String := "")
    (sampleOverride? : Option (UInt32 → IO ProcLivenessSample) := none) : IO Nat := do
  let anchors ← collectVerifiedInflightChildTools rootPid scopeUnit? expectedRootTicks expectedBootId
  let mut count : Nat := 0
  for anchor in anchors.reverse do
    let ov? ← match sampleOverride? with
      | some f => some <$> f anchor.pid
      | none => pure none
    if ← sigintAnchoredChildTool anchor expectedBootId ov? then
      count := count + 1
  return count

/-! ### Transient Systemd Scope Containment (`systemd-run --scope`) -/

inductive SystemdScopeMode where
  | system
  | user
  deriving Repr, BEq, Inhabited

structure SystemdScope where
  unit           : String
  mode           : SystemdScopeMode
  userRuntimeDir : Option String := none
  deriving Repr, BEq, Inhabited

private def nodeScopePrefix (nodeId workDir : String) : String :=
  let raw := (nodeId ++ String.singleton (Char.ofNat 0) ++ workDir).toUTF8
  let hex16 := (bytesToHexLower (sha256Bytes raw)).take 32 |>.toString
  s!"sandboxed-node-{hex16}"

/-- The slice that holds every job scope of this node when job memory is shared.
    No `-` in the name: systemd reads dashes in a slice name as nesting. -/
def nodeJobSlice (nodeId workDir : String) : String :=
  let raw := (nodeId ++ String.singleton (Char.ofNat 0) ++ workDir).toUTF8
  let hex := ((bytesToHexLower (sha256Bytes raw)).take 32).toString
  s!"orbjobs_{hex}.slice"

private def detectSystemdScopeMode : IO (Option (SystemdScopeMode × Option String)) := do
  if !(← (System.FilePath.mk "/run/systemd/system").isDir) then
    return none
  let hasSystemdRun ← do
    match ← (IO.Process.output { cmd := "systemd-run", args := #["--version"] }).toBaseIO with
    | .ok out => pure (out.exitCode == 0)
    | .error _ => pure false
  if !hasSystemdRun then
    return none
  let uid ← OrbNode.Posix.geteuid
  if uid == 0 then
    match ← (IO.Process.output { cmd := "systemctl", args := #["show", "--property=Version", "--value"] }).toBaseIO with
    | .ok out => if out.exitCode == 0 then return some (.system, none) else return none
    | .error _ => return none
  let mut candidates : Array String := #[]
  if let some xdg ← IO.getEnv "XDG_RUNTIME_DIR" then
    let clean := xdg.trimAscii.toString
    if !clean.isEmpty then candidates := candidates.push clean
  let derived := s!"/run/user/{uid}"
  if !candidates.contains derived then
    candidates := candidates.push derived
  for rtDir in candidates do
    let busPath := s!"{rtDir}/bus"
    match ← LeanSys.Posix.unixConnect busPath with
    | .ok fd =>
      discard <| LeanSys.Posix.closeFd fd
      return some (.user, some rtDir)
    | .error _ => pure ()
  return none

private def parseJobCpuWeight (raw? : Option String) : Option String := do
  let t := (← raw?).trimAscii.toString
  if t.isEmpty then none
  else if t == "idle" then some "idle"
  else
    let w ← t.toNat?
    if 1 ≤ w && w ≤ 10000 then some (toString w) else none

private def parseJobCpuQuota (raw? : Option String) : Option String := do
  let t := (← raw?).trimAscii.toString
  if t.isEmpty then none
  else if t == "infinity" then some "infinity"
  else if t.endsWith "%" then
    let numPart := (t.dropEnd 1).toString
    let parts := numPart.splitOn "."
    match parts with
    | [whole] =>
      let n ← whole.toNat?
      if n > 0 then some t else none
    | [whole, frac] =>
      let nw ← whole.toNat?
      let nf ← frac.toNat?
      if nw > 0 || nf > 0 then some t else none
    | _ => none
  else none

/-- A job's memory ceiling (`OrbNode.Spec.jobMemoryCeilingBytes`) with the
    `SANDBOXED_NODE_JOB_MEMORY_BYTES` override; an unknown RAM total counts as 8 GiB. -/
def nodeJobMemoryCeilingBytes (total : UInt64) (capacity side : UInt32) (shared : Bool)
    (override? : Option UInt64 := none) : UInt64 :=
  match override?.filter (· > 0) with
  | some n => n
  | none =>
    OrbNode.Spec.jobMemoryCeilingBytes (if total > 0 then total else 8 * 1024 * 1024 * 1024)
      capacity.toUInt64 side.toUInt64 shared

private def computeJobMemoryLimitBytes (cfg : NodeConfig) (shared : Bool := false) : IO UInt64 := do
  let override? := (← IO.getEnv "SANDBOXED_NODE_JOB_MEMORY_BYTES").bind
    (fun raw => raw.trimAscii.toString.toNat?.map (·.toUInt64))
  let st ← OrbNode.Posix.hostStats cfg.workDir
  return nodeJobMemoryCeilingBytes st.memTotalBytes cfg.capacityTotal cfg.sideCapacity shared override?

private def resolveTrampolineExe : IO (Option String) := do
  match ← (IO.appPath).toBaseIO with
  | .ok p =>
    let raw := p.toString
    let cand := if raw.endsWith " (deleted)" then (raw.dropEnd 10).toString else raw
    let st ← statPath cand
    if st.exists_ && st.isReg then
      return some cand
    return none
  | .error _ => return none

def systemdHelpSupportsExpandEnvironment (helpText : String) : Bool :=
  (helpText.splitOn "--expand-environment").length > 1

/-- Probe once whether the host's `systemd-run` supports `--expand-environment` (`systemd >= 254`).
    On older hosts such as Debian 12 (`systemd 252`), `--expand-environment` does not exist and
    `systemd-run --scope` already leaves `argv` unexpanded by default. -/
def detectSystemdExpandEnvironmentFlag : IO Bool := do
  if let some cached ← systemdExpandEnvCache.get then
    return cached
  let res ← (IO.Process.output { cmd := "systemd-run", args := #["--help"] }).toBaseIO
  let supported := match res with
    | .ok out => systemdHelpSupportsExpandEnvironment (out.stdout ++ out.stderr)
    | .error _ => false
  systemdExpandEnvCache.set (some supported)
  return supported

/-- Build the `systemd-run` argument vector for a transient scope unit.
    When `supportsExpandEnvNo` is `true` (`systemd >= 254`), passes `--expand-environment=no`
    so `systemd >= 256` (`replace_env_argv`) never expands `${...}`, `$VAR`, or `$$` in `argv`
    (preventing corruption of shell parameter expansions such as `fork_root=${fork_root%/*}`
    on Ubuntu 26.04+). When `false` (`systemd <= 253`, e.g. Debian 12 `systemd 252`), omits
    the unrecognized flag since `--scope` expansion is already disabled by default there. -/
def buildSystemdScopeArgs
    (mode : SystemdScopeMode) (unit : String)
    (memMax memHigh : UInt64)
    (cpuWeight? cpuQuota? : Option String)
    (timeoutSecs? : Option UInt64)
    (trampExe : String)
    (envKeys : Array String)
    (prog : String) (args : Array String)
    (supportsExpandEnvNo : Bool := true) (slice? : Option String := none) : Array String := Id.run do
  let mut sArgs : Array String := #[]
  if mode == .user then
    sArgs := sArgs.push "--user"
  sArgs := sArgs.push "--scope"
  if let some slice := slice? then
    sArgs := sArgs.push s!"--slice={slice}"
  if supportsExpandEnvNo then
    sArgs := sArgs.push "--expand-environment=no"
  sArgs := sArgs ++ #[
    "--quiet",
    s!"--unit={unit}",
    "--property=KillMode=control-group",
    -- Keep the scope alive when a child process (e.g. a build tool) hits MemoryMax so the
    -- harness receives exit 137 and can recover instead of DefaultOOMPolicy=stop killing the
    -- entire scope and failing the mission.
    "--property=OOMPolicy=continue",
    s!"--property=MemoryMax={memMax}",
    s!"--property=MemoryHigh={memHigh}",
    "--property=MemorySwapMax=0"
  ]
  if let some w := cpuWeight? then
    sArgs := sArgs.push s!"--property=CPUWeight={w}"
  if let some q := cpuQuota? then
    sArgs := sArgs.push s!"--property=CPUQuota={q}"
  if let some secs := timeoutSecs? then
    sArgs := sArgs.push s!"--property=RuntimeMaxSec={max 1 secs}"
  sArgs := sArgs.push "--"
  sArgs := sArgs.push trampExe
  sArgs := sArgs.push "--sandboxed-scope-exec-cleared-env"
  for k in envKeys do
    sArgs := sArgs.push k
  sArgs := sArgs.push "--"
  sArgs := sArgs.push prog
  sArgs := sArgs ++ args
  return sArgs

/-- Cap the job slice at `bytes` (swap off) before a scope joins it. `systemctl
    set-property --runtime` also loads a slice that does not exist yet. `false`
    when the manager refused, so the caller falls back to per-slot ceilings. -/
private def ensureJobSlice (mode : SystemdScopeMode) (userRt? : Option String) (slice : String)
    (bytes : UInt64) : IO Bool := do
  let base : Array String := if mode == .user then #["--user"] else #[]
  let env : Array (String × Option String) := match mode, userRt? with
    | .user, some rtDir => #[("XDG_RUNTIME_DIR", some rtDir), ("DBUS_SESSION_BUS_ADDRESS", some s!"unix:path={rtDir}/bus")]
    | _, _ => #[]
  match ← (IO.Process.output {
      cmd := "systemctl"
      args := base ++ #["set-property", "--runtime", slice, s!"MemoryMax={bytes}",
        s!"MemoryHigh={(bytes / 10) * 9}", "MemorySwapMax=0"]
      env := env }).toBaseIO with
  | .ok out => return out.exitCode == 0
  | .error _ => return false

/-- Wrap `(prog, args, envPairs)` in a transient `systemd-run --scope` unit when a usable systemd
    manager is available on Linux; degrades cleanly to direct `-pgid` spawn in container/test hosts. -/
private def wrapWithSystemdScope
    (cfg : NodeConfig) (isSync : Bool) (scopeUuid : String) (timeoutSecs? : Option UInt64)
    (prog : String) (args : Array String) (envPairs : Array (String × String)) :
    IO (String × Array String × Array (String × String) × Option SystemdScope) := do
  let some (mode, userRt?) ← detectSystemdScopeMode
    | return (prog, args, envPairs, none)
  let some trampExe ← resolveTrampolineExe
    | return (prog, args, envPairs, none)
  let cleanHex := (scopeUuid.splitOn "-").foldl (· ++ ·) ""
  let kindTag := if isSync then "sync" else "job"
  let unit := s!"{nodeScopePrefix cfg.nodeId cfg.workDir}-{kindTag}-{cleanHex}.scope"
  let scope : SystemdScope := { unit := unit, mode := mode, userRuntimeDir := userRt? }
  -- Shared job memory: each scope may use the whole budget, the slice caps them together.
  let slice := nodeJobSlice cfg.nodeId cfg.workDir
  let sharedBudget ← if cfg.sharedJobMemory then computeJobMemoryLimitBytes cfg true else pure 0
  let shared ← if cfg.sharedJobMemory then ensureJobSlice mode userRt? slice sharedBudget else pure false
  let memMax ← if shared then pure sharedBudget else computeJobMemoryLimitBytes cfg
  let memHigh := (memMax / 10) * 9
  let cpuWeight? := parseJobCpuWeight (← IO.getEnv "SANDBOXED_NODE_JOB_CPU_WEIGHT")
  let cpuQuota? := parseJobCpuQuota (← IO.getEnv "SANDBOXED_NODE_JOB_CPU_QUOTA")
  let mut sEnv := envPairs
  if mode == .user then
    if let some rtDir := userRt? then
      sEnv := (sEnv.filter (fun (k, _) => k != "XDG_RUNTIME_DIR" && k != "DBUS_SESSION_BUS_ADDRESS"))
        |>.push ("XDG_RUNTIME_DIR", rtDir)
        |>.push ("DBUS_SESSION_BUS_ADDRESS", s!"unix:path={rtDir}/bus")
  if let some pathVal ← IO.getEnv "PATH" then
    if !(sEnv.any (fun (k, _) => k == "PATH")) then
      sEnv := sEnv.push ("PATH", pathVal)
  -- Connecting to the user bus can succeed while the manager cannot start a scope.
  -- Probe with the node's environment only, before handing any mission data to the wrapper.
  if let some rtDir := userRt? then
    let probe ← (IO.Process.output {
      cmd := "timeout"
      args := #["-k", "1", "5", "systemd-run", "--user", "--scope", "--quiet", "--", "/usr/bin/true"]
      env := #[("XDG_RUNTIME_DIR", some rtDir), ("DBUS_SESSION_BUS_ADDRESS", some s!"unix:path={rtDir}/bus")]
    }).toBaseIO
    unless (probe.toOption.map (·.exitCode)) == some 0 do
      throw (IO.userError "[orb:harness_exited] Node user manager could not start a transient scope.")
  let supportsExpandEnv ← detectSystemdExpandEnvironmentFlag
  let sArgs := buildSystemdScopeArgs mode unit memMax memHigh cpuWeight? cpuQuota?
    timeoutSecs? trampExe (envPairs.map Prod.fst) prog args supportsExpandEnv
    (if shared then some slice else none)
  return ("systemd-run", sArgs, sEnv, some scope)

/-- Processes the kernel OOM killer has killed in a cgroup (`memory.events`). -/
def cgroupOomKills? (raw : String) : Option Nat := do
  let row ← (raw.splitOn "\n").find? (·.startsWith "oom_kill ")
  (row.drop 9).trimAscii.toString.toNat?

/-- The cgroup v2 directory of `unit`, only while `pid` really is in that scope. -/
def scopeCgroupDir? (pid : UInt64) (unit : String) : IO (Option String) := do
  let .ok group ← (IO.FS.readFile s!"/proc/{pid}/cgroup").toBaseIO | return none
  for row in group.splitOn "\n" do
    if row.startsWith "0::/" && row.endsWith ("/" ++ unit) && !row.contains "/../" then
      return some ("/sys/fs/cgroup" ++ (row.drop 3).toString)
  return none

private def readProcEntry? (pid : UInt32) : IO (Option ProcStatEntry) := do
  let .ok raw ← (IO.FS.readFile s!"/proc/{pid}/stat").toBaseIO | return none
  let parts := ("(".intercalate ((raw.splitOn "(").drop 1)).splitOn ") "
  let fields := ((parts.getLast?.getD "").splitOn " ").filter (!·.isEmpty)
  let some ppid := fields[1]?.bind String.toNat? | return none
  let cmdline ← match ← (IO.FS.readBinFile s!"/proc/{pid}/cmdline").toBaseIO with
    | .ok b =>
      let spaced := b.foldl (fun acc x => acc.push (if x == 0 then 32 else x)) ByteArray.empty
      pure ((String.fromUTF8? spaced).getD "").trimAscii.toString
    | .error _ => pure ""
  return some { ppid := ppid.toUInt32, comm := ") ".intercalate parts.dropLast, cmdline }

/-- `oom_score_adj` of a harness's tools: the job's whole memory limit on top of what they use, so
    any tool outranks the harness. Less is not enough: in mission `0709299d` the harness held
    6.8 of 8 GiB of buffered tool output and the build that printed it 0.9 GiB. -/
def toolOomScoreAdj : Int := 1000

/-- Make the kernel prefer a harness's tools (builds, tests) over the harness when their shared
    cgroup hits `MemoryMax`. `OOMPolicy=continue` keeps the scope alive after a kill, but the turn
    only survives if the victim is a tool. Raising the value needs no privilege and children
    inherit it. The harness, its MCP helpers and the wrappers above it are left alone; a job
    without a recognized harness is not touched. -/
def preferToolsForOom (cgroupDir : String) : IO Unit := do
  let .ok raw ← (IO.FS.readFile s!"{cgroupDir}/cgroup.procs").toBaseIO | return
  let mut table : Std.HashMap UInt32 ProcStatEntry := {}
  for pid in ((raw.splitOn "\n").filterMap String.toNat?).take 512 do
    if let some entry ← readProcEntry? pid.toUInt32 then
      table := table.insert pid.toUInt32 entry
  let mut spared : Std.HashMap UInt32 Unit := {}
  for (pid, info) in table.toList do
    if isHarnessProc info then
      let mut cur := pid
      for _ in [0:64] do
        let some entry := table.get? cur | break
        spared := spared.insert cur ()
        cur := entry.ppid
  if spared.isEmpty then return
  for (pid, info) in table.toList do
    if spared.contains pid || isAuxHarnessHelper info then continue
    let path := s!"/proc/{pid}/oom_score_adj"
    if let .ok cur ← (IO.FS.readFile path).toBaseIO then
      if (cur.trimAscii.toString.toInt?.getD toolOomScoreAdj) < toolOomScoreAdj then
        discard <| (IO.FS.writeFile path s!"{toolOomScoreAdj}").toBaseIO

/-- Immediately send `SIGKILL` to every process in `SystemdScope` (`systemctl kill --kill-who=all --signal=SIGKILL`),
    then `systemctl stop` and `systemctl reset-failed` so even `SIGTERM`-ignoring or `setsid()`-detached
    descendants inside the job's cgroup are reaped instantaneously without waiting for `TimeoutStopSec`! -/
def stopSystemdScope (scope? : Option SystemdScope) : IO Unit := do
  let some sc := scope? | return
  let mut baseArgs : Array String := #[]
  let mut envMods : Array (String × Option String) := #[]
  if sc.mode == .user then
    baseArgs := baseArgs.push "--user"
    if let some rtDir := sc.userRuntimeDir then
      envMods := #[
        ("XDG_RUNTIME_DIR", some rtDir),
        ("DBUS_SESSION_BUS_ADDRESS", some s!"unix:path={rtDir}/bus")
      ]
  discard <| (IO.Process.output {
    cmd := "systemctl", args := baseArgs ++ #["kill", "--kill-who=all", "--signal=SIGKILL", sc.unit], env := envMods
  }).toBaseIO
  discard <| (IO.Process.output {
    cmd := "systemctl", args := baseArgs ++ #["stop", sc.unit], env := envMods
  }).toBaseIO
  discard <| (IO.Process.output {
    cmd := "systemctl", args := baseArgs ++ #["reset-failed", sc.unit], env := envMods
  }).toBaseIO

/-- Stop and verify retirement of a post-restart `.lost` job's systemd scope (`src/node/runner.rs:2245-2290`).
    Returns `true` ONLY when `systemctl stop` + `reset-failed` succeeded OR `systemctl show --property=LoadState`
    confirmed `"not-found"`, so Core never retires a workspace ownership fence while D-Bus/systemctl failed! -/
def stopSystemdScopeVerified (sc : SystemdScope) : IO Bool := do
  let mut baseArgs : Array String := #[]
  let mut envMods : Array (String × Option String) := #[]
  if sc.mode == .user then
    baseArgs := baseArgs.push "--user"
    if let some rtDir := sc.userRuntimeDir then
      envMods := #[
        ("XDG_RUNTIME_DIR", some rtDir),
        ("DBUS_SESSION_BUS_ADDRESS", some s!"unix:path={rtDir}/bus")
      ]
  discard <| (IO.Process.output {
    cmd := "timeout"
    args := #["-k", "2", "10s", "systemctl"] ++ baseArgs ++ #["kill", "--kill-who=all", "--signal=SIGKILL", sc.unit]
    env := envMods
  }).toBaseIO
  let stopRes ← (IO.Process.output {
    cmd := "timeout"
    args := #["-k", "2", "10s", "systemctl"] ++ baseArgs ++ #["stop", sc.unit]
    env := envMods
  }).toBaseIO
  if let .ok so := stopRes then
    if so.exitCode == 0 then
      let resetRes ← (IO.Process.output {
        cmd := "timeout"
        args := #["-k", "2", "10s", "systemctl"] ++ baseArgs ++ #["reset-failed", sc.unit]
        env := envMods
      }).toBaseIO
      if let .ok ro := resetRes then
        if ro.exitCode == 0 then
          return true
  let showRes ← (IO.Process.output {
    cmd := "timeout"
    args := #["-k", "2", "10s", "systemctl"] ++ baseArgs ++ #["show", "--property=LoadState", "--value", sc.unit]
    env := envMods
  }).toBaseIO
  if let .ok sho := showRes then
    if sho.exitCode == 0 && sho.stdout.trimAscii.toString == "not-found" then
      return true
  return false

private def scopeKey (sc : SystemdScope) : String :=
  (if sc.mode == .system then "system" else "user:" ++ sc.userRuntimeDir.getD "") ++ ":" ++ sc.unit

/-- Stop a post-restart `.lost` job's transient systemd scope outside `Std.Mutex NodeRuntime`.
    The non-systemd fallback allows cancellation but cannot attest scratch retirement. -/
def stopLostJobScopeOutsideLock (nodeId workDir jid : String) : IO (Bool × Option String) := do
  let some (mode, userRt?) ← detectSystemdScopeMode
    | return (true, none)
  let cleanHex := (jid.splitOn "-").foldl (· ++ ·) ""
  let unit := s!"{nodeScopePrefix nodeId workDir}-job-{cleanHex}.scope"
  let sc : SystemdScope := { unit := unit, mode := mode, userRuntimeDir := userRt? }
  let stopped ← stopSystemdScopeVerified sc
  return (stopped, if stopped then some (scopeKey sc) else none)

/-- Detach `stopSystemdScope` and `cleanupIsolatedCheckout` onto a background worker so callers holding
    `Std.Mutex NodeRuntime` never block on `systemctl` D-Bus / `rm -rf` subprocess I/O! -/
def teardownJobResourcesAsync
    (scope? : Option SystemdScope) (iso? : Option String)
    (scratchFinalize? : Option (String × SqliteBackend × String × String × UInt64 × UInt64) := none)
    (unused : Bool := false) (verifiedLostKey? : Option String := none) : IO Unit := do
  if scope?.isNone && iso?.isNone && scratchFinalize?.isNone then return
  discard <| IO.asTask (prio := Task.Priority.dedicated) do
    let verified ← match scope? with
      | some sc => stopSystemdScopeVerified sc
      | none => pure false
    if let some dir := iso? then
      if !dir.isEmpty then
        discard <| (IO.Process.output { cmd := "rm", args := #["-rf", dir] }).toBaseIO
    if let some (workDir, backend, scratchId, scratchDir, bootEp, claimSeq) := scratchFinalize? then
      let recovered ← match verifiedLostKey? with
        | some key => scratchScopeMatches workDir backend scratchId key bootEp claimSeq
        | none => pure false
      if verified || unused || recovered then
        discard <| retireScratchOutsideLedger workDir backend scratchId scratchDir bootEp claimSeq

/-- Reap any leftover `sandboxed-node-<prefix>-{sync,job}-*.scope` units from a previous daemon start. -/
def reapPreviousScopesOnStart (cfg : NodeConfig) : IO Unit := do
  let some (mode, userRt?) ← detectSystemdScopeMode
    | return
  let pfx := nodeScopePrefix cfg.nodeId cfg.workDir
  let syncPfx := s!"{pfx}-sync-"
  let jobPfx := s!"{pfx}-job-"
  let mut baseArgs : Array String := #[]
  let mut envMods : Array (String × Option String) := #[]
  if mode == .user then
    baseArgs := baseArgs.push "--user"
    if let some rtDir := userRt? then
      envMods := #[
        ("XDG_RUNTIME_DIR", some rtDir),
        ("DBUS_SESSION_BUS_ADDRESS", some s!"unix:path={rtDir}/bus")
      ]
  let listArgs := baseArgs ++ #[
    "list-units", "--all", "--full", "--type=scope", "--plain", "--no-legend",
    s!"{syncPfx}*.scope", s!"{jobPfx}*.scope"
  ]
  if let .ok out ← (IO.Process.output { cmd := "systemctl", args := listArgs, env := envMods }).toBaseIO then
    if out.exitCode == 0 then
      for line in out.stdout.splitOn "\n" do
        let unit := ((line.trimAscii.toString.splitOn " ").headD "").trimAscii.toString
        if (unit.startsWith syncPfx || unit.startsWith jobPfx) && unit.endsWith ".scope" then
          stopSystemdScope (some { unit := unit, mode := mode, userRuntimeDir := userRt? })

structure LaunchingSlot where
  forced    : Bool
  sideLane  : Bool
  coordLane : Bool
  missionId : String
  trackBg   : Bool
  deriving Repr, Inhabited

structure LiveProc where
  pid              : UInt64
  startTicks       : UInt64 := 0
  bootId           : String := ""
  procPhase        : UInt8 := 1
  startedEp        : UInt64
  timeoutSecs?     : Option UInt64
  forced           : Bool
  sideLane         : Bool
  coordLane        : Bool
  artifacts        : Array String
  cwd              : String
  isolatedCheckout : Option String := none
  systemdScope?    : Option SystemdScope := none
  scratchDir?      : Option String := none
  machineName?     : Option String := none
  workspaceId      : String := ""
  steerAfterTool   : Bool := false
  execUnixUser     : String := ""
  execUid          : UInt32 := 0
  stdinFd          : Int32 := -1
  cgroupDir?       : Option String := none
  oomKills         : Nat := 0
  parentOomKills?  : Option Nat := none
  oomScoredEp      : UInt64 := 0
  deriving Repr, Inhabited

private def readOomKills? (dir : String) : IO (Option Nat) := do
  match ← (IO.FS.readFile s!"{dir}/memory.events").toBaseIO with
  | .ok raw => return cgroupOomKills? raw
  | .error _ => return none

private def parentCgroup (dir : String) : String :=
  "/".intercalate (dir.splitOn "/").dropLast

/-- Whether an OOM kill explains this job's SIGKILL: its scope counted one, or the scope is gone
    and its parent's hierarchical counter rose since the last tick, which outlives the scope. -/
def jobOomKilled (lp : LiveProc) : IO Bool := do
  let some dir := lp.cgroupDir? | return false
  if let some kills ← readOomKills? dir then return max kills lp.oomKills > 0
  if lp.oomKills > 0 then return true
  let some before := lp.parentOomKills? | return false
  return (← readOomKills? (parentCgroup dir)).any (· > before)

/-- Record a running job's OOM kills and keep its harness out of the OOM killer's way. Sampled
    on every tick because systemd removes a transient scope, with its counters, as soon as its
    last process exits; `systemctl show` then answers `Result=success` for the missing unit. -/
def observeJobMemory (lp : LiveProc) (nowEp : UInt64) : IO LiveProc := do
  let some scope := lp.systemdScope? | return lp
  let dir? ← match lp.cgroupDir? with
    | some dir => pure (some dir)
    | none => scopeCgroupDir? lp.pid scope.unit
  let some dir := dir? | return lp
  -- A scope that vanished keeps its last sample: `jobOomKilled` compares against it.
  let some kills ← readOomKills? dir | return { lp with cgroupDir? := some dir }
  let parentKills? ← readOomKills? (parentCgroup dir)
  let due := nowEp > lp.oomScoredEp
  if due then preferToolsForOom dir
  return { lp with
    cgroupDir? := some dir
    oomKills := max lp.oomKills kills
    parentOomKills? := parentKills?
    oomScoredEp := if due then nowEp else lp.oomScoredEp }

structure PreparedJobSpec where
  jid              : String
  forced           : Bool
  sideLane         : Bool
  coordLane        : Bool
  timeoutSecs?     : Option UInt64
  logPath          : String
  cwd              : String
  isolatedCheckout : Option String
  systemdScope?    : Option SystemdScope := none
  scratchDir?      : Option String := none
  machineName?     : Option String := none
  workspaceId      : String := ""
  prog             : String
  args             : Array String
  envKv            : Array String
  envPairs         : Array (String × String) := #[]
  artifacts        : Array String
  execUnixUser     : String := ""
  execUid          : UInt32 := 0
  callerRole       : String := "admin"
  memMax?          : Option UInt64 := none
  memHigh?         : Option UInt64 := none
  cpuWeight?       : Option Nat := none
  cpuQuota?        : Option String := none
  pipeStdin        : Bool := false
  deriving Repr, Inhabited

structure ScratchTelemetry where
  reclaimable : UInt64 := 0
  reclaimed : UInt64 := 0
  lastEpoch : UInt64 := 0
  cursor : UInt64 := 0
  refused : UInt64 := 0
  deriving Inhabited

/-- Keep the existing verified kernel's age tiers. Start treating free space
    below 25% as pressure even when the hard admission floor is much lower. -/
def scratchGraceHours (available total admissionFloor aged fresh : UInt64) (pendingAged : Bool := false) : UInt64 :=
  let floorBytes := max admissionFloor (total / 4)
  let emergency := min (admissionFloor / 2) (10 * 1024 * 1024 * 1024)
  let grace := (Orb.Kernel.nodeGcStep available floorBytes emergency aged fresh 0 0) >>> 32
  -- Partial inventory cannot prove aged scratch has been exhausted on other pages.
  if pendingAged && available >= emergency then max grace 6 else grace

def scratchPass (workDir : String) (now cursor : UInt64) (grace : Int) : IO JVal := do
  let out ← IO.Process.output {
    cmd := "timeout"
    args := #["-k", "2", "30", "python3", "-I", "-c", include_str "scratch_gc.py",
              workDir, toString now, toString grace, toString cursor] }
  let .ok result := OrbBin.Json.parse out.stdout | throw (IO.userError "scratch adapter unavailable")
  if out.exitCode != 0 then throw (IO.userError "scratch sweep interrupted")
  return result

def sweepNodeScratch (cfg : NodeConfig) (cursor : UInt64) : IO ScratchTelemetry := do
  let now ← OrbNode.Posix.nowEpoch
  let st ← OrbNode.Posix.hostStats cfg.workDir
  if st.diskTotalBytes == 0 then throw (IO.userError "storage metrics unavailable")
  let inventory ← scratchPass cfg.workDir now cursor (-1)
  let aged := (inventory.fieldUInt64? "aged").getD 0
  let fresh := (inventory.fieldUInt64? "fresh").getD 0
  let grace := scratchGraceHours st.diskAvailBytes st.diskTotalBytes cfg.minFreeDiskBytes aged fresh
    ((inventory.fieldBool? "pending_aged").getD true)
  let receipt ← scratchPass cfg.workDir now cursor (Int.ofNat grace.toNat)
  return {
    reclaimable := (receipt.fieldUInt64? "remaining").getD 0
    reclaimed := (receipt.fieldUInt64? "reclaimed").getD 0
    refused := (receipt.fieldUInt64? "refused").getD 0
    lastEpoch := now
    cursor := (receipt.fieldUInt64? "cursor").getD 0
  }

structure NodeRuntime where
  scratchTelemetry : ScratchTelemetry := {}
  cfg            : NodeConfig
  shrinkDebt     : UInt32 := 0
  activeExecMain : UInt32 := 0
  activeExecSide : UInt32 := 0
  ledger            : Ledger
  queuedPayloads    : Std.HashMap String JVal := {}
  queuedCallerRoles : Std.HashMap String String := {}
  launching         : Std.HashMap String LaunchingSlot := {}
  liveProcs      : Std.HashMap String LiveProc := {}
  previews       : Std.HashMap String OrbNode.Preview.PreviewSlot := {}
  queueOrder     : Array String := #[]

def activeRegularCount (rt : NodeRuntime) : UInt32 :=
  rt.activeExecMain +
  rt.launching.fold (fun acc _ sl =>
    if !sl.forced && !sl.sideLane && !sl.coordLane then acc + 1 else acc) 0 +
  rt.liveProcs.fold (fun acc _ lp =>
    if !lp.forced && !lp.sideLane && !lp.coordLane then acc + 1 else acc) 0

def activeSideCount (rt : NodeRuntime) : UInt32 :=
  rt.activeExecSide +
  rt.launching.fold (fun acc _ sl => if sl.sideLane then acc + 1 else acc) 0 +
  rt.liveProcs.fold (fun acc _ lp => if lp.sideLane then acc + 1 else acc) 0

def activeForcedCount (rt : NodeRuntime) : UInt32 :=
  rt.launching.fold (fun acc _ sl => if sl.forced then acc + 1 else acc) 0 +
  rt.liveProcs.fold (fun acc _ lp => if lp.forced then acc + 1 else acc) 0

def activeCoordCount (rt : NodeRuntime) : UInt32 :=
  rt.launching.fold (fun acc _ sl => if sl.coordLane then acc + 1 else acc) 0 +
  rt.liveProcs.fold (fun acc _ lp => if lp.coordLane then acc + 1 else acc) 0

/-- Check whether workspace `wsMissionId` currently has any queued, launching, or running
    ordinary background job (`!side_question && companion_of.isNone`) on this node. -/
def hasWorkspaceBackgroundWork (rt : NodeRuntime) (wsMissionId : String) : Bool := Id.run do
  for (_, sl) in rt.launching.toList do
    if sl.missionId == wsMissionId && sl.trackBg then
      return true
  for (jid, _) in rt.liveProcs.toList do
    if let some rec := rt.ledger.jobs.get? jid then
      if rec.missionId == wsMissionId then
        if let .ok payload := OrbBin.Json.parse rec.payloadJson then
          let kind := (payload.fieldStr? "kind").getD "raw_command"
          if kind == "lean_build" then
            return true
          let side := (payload.fieldBool? "side_question").getD false
          let comp? := (payload.fieldStr? "companion_of").filter (fun s => !s.isEmpty)
          if !side && comp?.isNone then
            return true
  for qid in rt.queueOrder do
    if let some rec := rt.ledger.jobs.get? qid then
      if rec.state == .queued && rec.missionId == wsMissionId then
        if let .ok payload := OrbBin.Json.parse rec.payloadJson then
          let kind := (payload.fieldStr? "kind").getD "raw_command"
          if kind == "lean_build" then
            return true
          let side := (payload.fieldBool? "side_question").getD false
          let comp? := (payload.fieldStr? "companion_of").filter (fun s => !s.isEmpty)
          if !side && comp?.isNone then
            return true
  return false

/-- Decide whether a queued job can be admitted right now and on which lane (`sideLane`, `coordLane`)
    by delegating directly to `Orb.Kernel.nodeLaneStep` (`orb_node_lane_step`). -/
def decideQueuedAdmission (rt : NodeRuntime) (payload : JVal) : Option (Bool × Bool × Bool) :=
  let kind := (payload.fieldStr? "kind").getD "raw_command"
  let (isSide, isCoordPrio, hasWsBg, isChild, isNativeGoal, trackBg) :=
    if kind == "lean_build" then
      (false, false, false, false, false, true)
    else
      let side := (payload.fieldBool? "side_question").getD false
      let coord := (payload.fieldBool? "coordinator_priority").getD false
      let child := (payload.fieldBool? "is_child_worker").getD false
      let goal := (payload.fieldBool? "native_goal").getD false
      let comp? := ((payload.fieldStr? "companion_of") >>= parseUuidCanonical?).orElse
        (fun _ => (payload.fieldStr? "companion_of").filter (fun s => !s.isEmpty))
      let wsBg := match comp? with
        | some wsId => hasWorkspaceBackgroundWork rt wsId
        | none => false
      (side, coord, wsBg, child, goal, !side && comp?.isNone)
  let mainMax := rt.cfg.capacityTotal
  let effMainRun := min mainMax (activeRegularCount rt + rt.shrinkDebt)
  let sideMax := rt.cfg.sideCapacity
  let sideRun := min sideMax (activeSideCount rt)
  let coordMax := rt.cfg.coordinatorCapacity
  let coordRun := min coordMax (activeCoordCount rt)
  let code := Orb.Kernel.nodeLaneStep
    (if isSide then 1 else 0)
    (if isCoordPrio then 1 else 0)
    (if hasWsBg then 1 else 0)
    (if isChild then 1 else 0)
    (if isNativeGoal then 1 else 0)
    effMainRun mainMax sideRun sideMax coordRun coordMax
  match code with
  | 258 => some (true, false, trackBg)   -- AdmitSide
  | 260 => some (false, true, trackBg)   -- AdmitCompanion (uses coordinator/companion pool)
  | 259 => some (false, true, trackBg)   -- AdmitCoordinator
  | 257 => some (false, false, trackBg)  -- AdmitMain
  | _   => none

/-- Apply one complete capacity snapshot, preserving live jobs and shrink debt
    (`Orb.Kernel.nodeResizeStep`), including side capacity and the disk floor. -/
def applyCapacitySettings
    (rt : NodeRuntime) (next : CapacitySettings)
    (persistOverride : Bool := false) :
    IO (Except String NodeRuntime) := do
  let targetCap := next.capacityTotal
  let nextCoord := next.coordinatorCapacity
  if verifyNodeCapacityDisk targetCap nextCoord 0 0 1 0 != 1 then
    return .error "capacity bounds rejected (capacity in 1..=256, coordinator_capacity in 1..=16)"
  let running := activeRegularCount rt
  let idle : UInt32 :=
    if rt.cfg.capacityTotal > running then rt.cfg.capacityTotal - running else 0
  let word := Orb.Kernel.nodeResizeStep 1 0 1 rt.cfg.capacityTotal rt.shrinkDebt idle targetCap 256
  let lo32 := (word &&& 0xFFFFFFFF).toUInt32
  let nextDebt := (word >>> 32).toUInt32
  if (lo32 &&& 256) == 0 then
    return .error s!"orb_node_resize_step rejected with code {lo32}"
  let nextCfg := { rt.cfg with
    capacityTotal := targetCap
    sideCapacity := max 1 (min 16 next.sideCapacity)
    coordinatorCapacity := nextCoord
    minFreeDiskBytes := next.minFreeDiskBytes
  }
  if persistOverride then
    let nowTs ← nowRfc3339
    let ovJson := renderCompact (.obj #[
      ("capacity", JVal.nat targetCap.toNat),
      ("coordinator_capacity", JVal.nat nextCoord.toNat),
      ("updated_at", .str nowTs)
    ])
    let ovPath := overridePath rt.cfg.workDir
    IO.FS.writeFile ovPath (ovJson ++ "\n")
  return .ok { rt with cfg := nextCfg, shrinkDebt := nextDebt }

/-- Apply operator-authorized live capacity resize via `Orb.Kernel.nodeResizeStep` + `OrbNode.Spec`. -/
def resizeCapacity
    (rt : NodeRuntime) (targetCap : UInt32) (targetCoord? : Option UInt32)
    (persistOverride : Bool := true) :
    IO (Except String NodeRuntime) :=
  applyCapacitySettings rt {
    capacitySettingsOfConfig rt.cfg with
    capacityTotal := targetCap
    coordinatorCapacity := targetCoord?.getD rt.cfg.coordinatorCapacity
  } persistOverride

/-- Reload capacity from `envFile` and `capacity_override.json` (`SIGHUP` handler).
    Used unchanged by the bounded mtime poll. Invalid files keep live state. -/
def reloadCapacityFromFiles (rt : NodeRuntime) : IO NodeRuntime := do
  let envPath := System.FilePath.mk rt.cfg.envFile
  let ovPath := overridePath rt.cfg.workDir
  let envContent? ← readTextFile? envPath
  let envMtime? ← fileMtime? envPath
  let ovContent? ← readTextFile? ovPath
  let ovMtime? ← fileMtime? ovPath
  match resolveReloadCapacity (capacitySettingsOfConfig rt.cfg)
      envContent? ovContent? envMtime? ovMtime? with
  | .error _ => return rt
  | .ok next =>
    match ← applyCapacitySettings rt next false with
    | .ok rt' => return rt'
    | .error _ => return rt

private def detectLeanRuntimeReady (workDir : String) : IO Bool := do
  let cachedLake := System.FilePath.mk workDir / "caches" / "elan" / "bin" / "lake"
  if (← cachedLake.pathExists) && !(← cachedLake.isDir) then return true
  let optLake := System.FilePath.mk "/opt/orb/elan/bin/lake"
  if (← optLake.pathExists) && !(← optLake.isDir) then return true
  let leanciLake := System.FilePath.mk "/opt/elan/bin/lake"
  if (← leanciLake.pathExists) && !(← leanciLake.isDir) then return true
  let pathStr := (← IO.getEnv "PATH").getD "/usr/local/bin:/usr/bin:/bin"
  for d in (pathStr.splitOn ":").filter (·.startsWith "/") do
    let cand := System.FilePath.mk d / "lake"
    if (← cand.pathExists) && !(← cand.isDir) then return true
  return false

private def computeBinarySha256? (fp : System.FilePath) : IO (Option String) := do
  if !(← fp.pathExists) || (← fp.isDir) then return none
  let key := fp.toString
  let md? ← match ← fp.metadata |>.toBaseIO with
    | .ok md => pure (some md)
    | .error _ => pure none
  if let some md := md? then
    let cached? ← binaryShaCache.atomically do
      let tbl ← get
      match tbl.get? key with
      | some (sz, mt, hex) =>
        if sz == md.byteSize && mt == md.modified then return some hex
        else return none
      | none => return none
    if let some hex := cached? then
      return some hex
  let computed? ← do
    if let .ok out ← (IO.Process.output { cmd := "sha256sum", args := #[key] }).toBaseIO then
      if out.exitCode == 0 then
        let hex := ((out.stdout.splitOn " ").headD "").trimAscii.toString.toLower
        if hex.length == 64 then pure (some hex) else pure none
      else pure none
    else pure none
  let finalHex? ← match computed? with
    | some hex => pure (some hex)
    | none => do
      if let some md := md? then
        if md.byteSize ≤ 32 * 1024 * 1024 then
          if let .ok bytes ← IO.FS.readBinFile fp |>.toBaseIO then
            pure (some (bytesToHexLower (sha256Bytes bytes)))
          else pure none
        else pure none
      else pure none
  if let (some md, some hex) := (md?, finalHex?) then
    binaryShaCache.atomically do
      modify (·.insert key (md.byteSize, md.modified, hex))
  return finalHex?

private def firstExistingBinarySha256? (paths : Array String) : IO (Option String) := do
  for p in paths do
    if !p.isEmpty then
      if let some hex ← computeBinarySha256? (System.FilePath.mk p) then
        return some hex
  return none

def resolveNodeBuildSha : IO String := do
  let envSha := ((← IO.getEnv "ORB_BUILD_SHA").getD "").trimAscii.toString
  if !envSha.isEmpty then return envSha
  for conf in #["/etc/systemd/system/sandboxed-node.service.d/30-build.conf",
                "/etc/systemd/system/orb-node.service.d/30-build.conf",
                "/var/lib/sandboxed-node/build_sha"] do
    let fp := System.FilePath.mk conf
    if ← fp.pathExists then
      if let .ok raw ← (IO.FS.readFile fp).toBaseIO then
        for line in raw.splitOn "\n" do
          let t := line.trimAscii.toString
          if t.startsWith "Environment=ORB_BUILD_SHA=" then
            let v := (t.drop 26).trimAscii.toString
            if !v.isEmpty then return v
          else if !t.startsWith "[" && !t.startsWith "#" && !t.contains '=' && !t.isEmpty then
            return t
  return ""

def collectNodeBinaryShas : IO JVal := do
  let selfPath? ← match ← (IO.appPath).toBaseIO with
    | .ok p => pure (some p.toString)
    | .error _ => pure none
  let mut nodeCands : Array String := #[]
  if let some envP ← IO.getEnv "ORB_NODE_BINARY_PATH" then
    nodeCands := nodeCands.push envP.trimAscii.toString
  if let some sp := selfPath? then
    nodeCands := nodeCands.push sp
  nodeCands := nodeCands ++ #["/usr/local/bin/sandboxed-node", "/opt/orb/bin/sandboxed-node"]
  let mut mcpCands : Array String := #[]
  if let some envP ← IO.getEnv "ORB_MCP_BINARY_PATH" then
    mcpCands := mcpCands.push envP.trimAscii.toString
  mcpCands := mcpCands ++ #["/usr/local/bin/sandboxed-mcp", "/opt/orb/bin/sandboxed-mcp"]
  let mut privdCands : Array String := #[]
  if let some envP ← IO.getEnv "ORB_PRIVD_BINARY_PATH" then
    privdCands := privdCands.push envP.trimAscii.toString
  privdCands := privdCands ++ #["/usr/local/sbin/orb-privd", "/opt/orb/bin/orb-privd"]
  let nodeSha? ← firstExistingBinarySha256? nodeCands
  let mcpSha? ← firstExistingBinarySha256? mcpCands
  let privdSha? ← firstExistingBinarySha256? privdCands
  return .obj #[
    ("sandboxed-node", match nodeSha? with | some s => .str s | none => .null),
    ("sandboxed-mcp", match mcpSha? with | some s => .str s | none => .null),
    ("orb-privd", match privdSha? with | some s => .str s | none => .null)
  ]

def buildHeartbeatJson (rt : NodeRuntime) : IO JVal := do
  let st ← OrbNode.Posix.hostStats rt.cfg.workDir
  let leanReady ← detectLeanRuntimeReady rt.cfg.workDir
  let labels := if leanReady then rt.cfg.labels else rt.cfg.labels.filter (· != "lean")
  let activeReg := activeRegularCount rt
  let activeAsync := (rt.launching.size + rt.liveProcs.size).toUInt32
  let capAvail : UInt32 :=
    if rt.cfg.capacityTotal > activeReg + rt.shrinkDebt then
      rt.cfg.capacityTotal - (activeReg + rt.shrinkDebt)
    else 0
  let reserved := rt.ledger.reservedBytes 0
  let diskWord := Orb.Kernel.nodeDiskAdmissionStep
    st.diskAvailBytes reserved rt.cfg.minFreeDiskBytes rt.cfg.minFreeDiskBytes (20 * 1024 * 1024 * 1024) 0
  let diskPinned := ((diskWord &&& 0xFFFFFFFF).toUInt32 &&& 256) == 0
  let toolchains ← listCachedToolchains rt.cfg.workDir
  let advAuth ← advertisedManagedAuth rt.cfg.managedAuth
  let buildSha ← resolveNodeBuildSha
  let binShas ← collectNodeBinaryShas
  let cliVers ← if rt.cfg.autoUpdateStateDir.isEmpty then pure #[] else OrbNode.AutoUpdate.collectLocalCliVersions rt.cfg.autoUpdateStateDir
  let autoUpdateSt ← if rt.cfg.autoUpdateStateDir.isEmpty then pure ({} : OrbNode.AutoUpdate.AutoUpdateState)
    else OrbNode.AutoUpdate.loadAutoUpdateState rt.cfg.autoUpdateStateDir
  let buildVal : JVal := if buildSha.isEmpty then .null else .str buildSha
  return .obj #[
    ("resource_history", .arr #[]),
    ("node_id", .str rt.cfg.nodeId),
    ("online", .bool true),
    ("capacity_total", JVal.nat rt.cfg.capacityTotal.toNat),
    ("capacity_available", JVal.nat capAvail.toNat),
    ("active_leases", JVal.nat rt.activeExecMain.toNat),
    ("version", .str "1.3.0-lean4"),
    ("build", buildVal),
    ("build_sha", buildVal),
    ("binary_sha256", binShas),
    ("cli_versions", OrbNode.AutoUpdate.cliVersionsToJson cliVers),
    ("auto_update", autoUpdateSt.toJson),
    ("protocol_version", JVal.nat 5),
    ("feature_level", JVal.nat OrbNode.Spec.nodeFeatureLevel),
    ("labels", .arr (labels.map .str)),
    ("cpu_total", JVal.nat st.cpuTotal.toNat),
    ("mem_total_bytes", JVal.uint64 st.memTotalBytes),
    ("mem_available_bytes", JVal.uint64 st.memAvailBytes),
    ("disk_total_bytes", JVal.uint64 st.diskTotalBytes),
    ("disk_reserved_bytes", JVal.uint64 reserved),
    ("disk_available_bytes", JVal.uint64 st.diskAvailBytes),
    ("active_jobs", JVal.nat activeAsync.toNat),
    ("queued_jobs", JVal.nat rt.queueOrder.size),
    ("side_jobs", JVal.nat (activeSideCount rt).toNat),
    ("forced_jobs", JVal.nat (activeForcedCount rt).toNat),
    ("priority_jobs", JVal.nat (activeCoordCount rt).toNat),
    ("coordinator_capacity", JVal.nat rt.cfg.coordinatorCapacity.toNat),
    ("cached_toolchains", .arr (toolchains.map .str)),
    ("lean_runtime_ready", .bool leanReady),
    ("coding_identity", ← OrbNode.DevelopmentIdentity.health (← OrbNode.Posix.nowEpoch)),
    ("source_bundle_capacity", .obj #[
      ("overlay_bytes", JVal.uint64 defaultMaxSourceBundleBytes),
      ("complete_bytes", JVal.uint64 defaultMaxCompleteBundleBytes)
    ]),
    ("min_free_disk_bytes", JVal.uint64 rt.cfg.minFreeDiskBytes),
    ("disk_pressure_pinned", .bool diskPinned),
    ("disk_reclaimable_bytes", JVal.uint64 rt.scratchTelemetry.reclaimable),
    ("disk_reclaimed_bytes", JVal.uint64 rt.scratchTelemetry.reclaimed),
    ("last_cleanup_epoch", JVal.uint64 rt.scratchTelemetry.lastEpoch),
    ("scratch_refused_count", JVal.uint64 rt.scratchTelemetry.refused),
    ("admin_only", .bool rt.cfg.adminOnly),
    ("managed_auth", .arr (advAuth.map .str))
  ]

private def flattenEnvKv (pairs : Array (String × String)) : Array String := Id.run do
  let mut out : Array String := Array.mkEmpty (pairs.size * 2)
  for (k, v) in pairs do
    out := out.push k |>.push v
  return out

private def mergeEnvPair (pairs : Array (String × String)) (k v : String) : Array (String × String) :=
  (pairs.filter (fun (ek, _) => ek != k)).push (k, v)

/-- Install these last, including after payload overrides. Never share a writable
    service-user directory with the privileged per-user executor. -/
def bindExecutionScratch (pairs : Array (String × String)) (dir : String)
    (hasArtifacts : Bool := false) : IO (Array (String × String)) := do
  let root := System.FilePath.mk dir
  let some _ ← readPathIdentity? dir | throw (IO.userError "unsafe execution scratch")
  let tmp := (root / "tmp").toString
  let opencode := (root / "opencode").toString
  IO.FS.createDirAll tmp
  IO.FS.createDirAll opencode
  let mut result := pairs
  for key in #["TMPDIR", "TMP", "TEMP"] do
    result := mergeEnvPair result key tmp
  result := mergeEnvPair result "OPENCODE_TMPDIR" opencode
  -- Explicit build locations and relative output manifests are persistent contracts.
  if !hasArtifacts && !(result.any (fun kv => kv.1 == "CARGO_TARGET_DIR")) then
    result := result.push ("CARGO_TARGET_DIR", (root / "cargo-target").toString)
  for kv in #[("PIP_CACHE_DIR", "pip"), ("npm_config_cache", "npm")] do
    if !(result.any (fun p => p.1 == kv.1)) then
      result := result.push (kv.1, (root / kv.2).toString)
  return result

private def cleanupIsolatedCheckout (iso? : Option String) : IO Unit := do
  if let some dir := iso? then
    if !dir.isEmpty then
      let _ ← IO.Process.output { cmd := "rm", args := #["-rf", dir] }

/-- The payload identifies a Core harness, never the account or its authority.
    Members on managed VMs can have an empty Unix user too. -/
def allowCodingActivation (cfg : NodeConfig) (callerRole execUnixUser : String)
    (writer : Bool) (missionId : String) (payload : JVal) : Bool :=
  writer && callerRole == "admin" && execUnixUser.isEmpty && !cfg.managedSandbox &&
    cfg.dedicatedOwner?.isNone && !missionId.isEmpty &&
    payload.fieldStr? "kind" == some "raw_command" &&
    payload.fieldBool? "long_running" == some true &&
    ((payload.field? "env").bind (·.fieldStr? "SANDBOXED_SH_MISSION_ID")) == some missionId

/-- Run inside the final cleared shell, after login startup and before the harness.
    Avoid duplicate Git include entries when the host login hook already ran.
    The profile path comes solely from the worker account, never HOME or job env. -/
def bindCodingActivation (root : System.FilePath) (command : String) : String :=
  let managed := shellSingleQuote root.toString
  let hook := shellSingleQuote (root / "activate.sh").toString
  "if [ \"${SANDBOXED_DEVELOPMENT_IDENTITY-}\" != " ++ managed ++
    " ] || [ -z \"${GH_TOKEN:+set}\" ] || [ -z \"${GNUPGHOME:+set}\" ]; then\n" ++
    "  set +x\n" ++
    "  PATH=/usr/bin:/bin:/run/current-system/sw/bin . " ++ hook ++ " || exit 78\n" ++
    "  [ -n \"${GH_TOKEN:+set}\" ] && [ -n \"${GNUPGHOME:+set}\" ] || " ++
    "{ echo 'Orb development identity unavailable' >&2; exit 78; }\n" ++
    "fi\n" ++ command

private def prepareJobOutsideLockInner
    (cfg : NodeConfig) (jid missionId : String) (payload : JVal) (logPath : String)
    (forced sideLane coordLane : Bool)
    (execUnixUser : String := "") (callerRole : String := "admin")
    (codexOpt : System.FilePath := "/opt") (writer : Bool := false) : IO (Except String PreparedJobSpec) := do
  if cfg.dedicatedOwner?.isSome then return .error "native_owner_executor_unavailable"
  let kind := (payload.fieldStr? "kind").getD "raw_command"
  let isUserConfined := !execUnixUser.isEmpty
  if isUserConfined && kind == "lean_build" then
    return .error "lean_build jobs are not supported on confined per-user slots; use raw_command"
  let timeoutSecs? := computeJobTimeoutSecs kind payload cfg.maxJobSecs
  let mut cwd := (System.FilePath.mk cfg.workDir / missionId).toString
  let mut provisionedUid : UInt32 := 0
  if isUserConfined then
    let mut wsFiles : Array (String × String) := #[]
    if let some fArr := payload.fieldArr? "workspace_files" then
      for item in fArr do
        if let (some p, some c) := (item.fieldStr? "path", item.fieldStr? "content") then
          wsFiles := wsFiles.push (p, c)
    match ← ensureMissionUser cfg.privdSocket execUnixUser missionId callerRole cfg.adminOnly wsFiles with
    | .error err => return .error s!"ensure_mission_user failed: {err}"
    | .ok prov =>
      cwd := prov.missionCwd
      provisionedUid := prov.uid
  else
    IO.FS.createDirAll cwd
  let missionDir := cwd
  let mut isolatedCheckout : Option String := none
  let mut prog := "bash"
  let mut args : Array String := #[]
  let mut envPairs : Array (String × String) := #[]
  let mut artifacts : Array String := #[]
  if kind == "lean_build" then
    let some srcObj := payload.field? "source"
      | return .error "missing source"
    let checkoutDir ← match ← materializeLeanCheckout cfg.workDir srcObj logPath (some jid) with
      | .ok d => pure d
      | .error err => return .error err
    isolatedCheckout := some checkoutDir
    cwd := checkoutDir
    if let some cwdRelRaw := payload.fieldStr? "cwd_rel" then
      let cwdRel := (cwdRelRaw.dropWhile (· == '/') |>.dropEndWhile (· == '/')).toString
      if !cwdRel.isEmpty && relPathIsSafe cwdRel then
        let segs := (cwdRel.splitOn "/").filter (fun s => !s.isEmpty)
        match ← isSymlinkFreePath (System.FilePath.mk checkoutDir) segs with
        | some st =>
          if !st.isDir then
            cleanupIsolatedCheckout isolatedCheckout
            return .error s!"cwd_rel '{cwdRel}' does not exist in checkout"
          cwd := (System.FilePath.mk checkoutDir / cwdRel).toString
        | none =>
          cleanupIsolatedCheckout isolatedCheckout
          return .error s!"cwd_rel '{cwdRel}' does not exist or traverses a symlink in checkout"
    let cmdParts := ((payload.fieldArr? "command").getD #[]).filterMap JVal.asStr?
    if h : 0 < cmdParts.size then
      prog := cmdParts[0]
      args := cmdParts.extract 1 cmdParts.size
    else
      prog := "true"
    let usesFanout := prog != "turbo-lean" || args.contains "build"
    let st ← OrbNode.Posix.hostStats cfg.workDir
    let repo := ((srcObj.fieldStr? "repo").getD "").trimAscii.toString
    let payloadEnv := ((payload.field? "env") >>= JVal.asObj?).getD #[]
    envPairs ← buildLeanJobEnv cfg.workDir repo st.cpuTotal cfg.capacityTotal
      cfg.envAllowlist usesFanout payloadEnv
    if prog == "turbo-lean" then
      let searchPath := (envPairs.find? (fun (k, _) => k == "PATH")).map Prod.snd
      let helpOut ← (IO.Process.output {
        cmd := "turbo-lean"
        args := #["--help"]
        env := match searchPath with | some p => #[("PATH", some p)] | none => #[]
      }).toBaseIO
      if let .ok ho := helpOut then
        let txt := ho.stdout ++ ho.stderr
        let mut prefixFlags : Array String := #[]
        if (txt.splitOn "--no-daemon").length > 1 && !args.contains "--no-daemon" then
          prefixFlags := prefixFlags.push "--no-daemon"
        if (txt.splitOn "--no-telemetry").length > 1 && !args.contains "--no-telemetry" then
          prefixFlags := prefixFlags.push "--no-telemetry"
        if (txt.splitOn "--no-auto-worktree-link").length > 1 && !args.contains "--no-auto-worktree-link" then
          prefixFlags := prefixFlags.push "--no-auto-worktree-link"
        args := prefixFlags ++ args
    envPairs := mergeEnvPair envPairs "SANDBOXED_MISSION_ID" missionId
    envPairs := mergeEnvPair envPairs "SANDBOXED_JOB_ID" jid
    envPairs := mergeEnvPair envPairs "SANDBOXED_REMOTE_EXECUTION" "1"
    if let some arts := payload.fieldArr? "artifacts" then
      artifacts := arts.filterMap JVal.asStr?
  else
    let cmdStr := (payload.fieldStr? "command").getD "true"
    match ← OrbNode.AutoUpdate.bindCodexLauncher cfg.autoUpdateStateDir cmdStr
        ((payload.fieldBool? "managed_codex").getD false) isUserConfined codexOpt with
    | .error e => return .error e
    | .ok bound =>
      args := #["-lc", bound]
      if allowCodingActivation cfg callerRole execUnixUser writer missionId payload then
        if let some root ← OrbNode.DevelopmentIdentity.codingRoot? then
          args := #["-lc", bindCodingActivation root bound]
    if isUserConfined then
      envPairs := mergeEnvPair envPairs "SANDBOXED_MISSION_ID" missionId
      envPairs := mergeEnvPair envPairs "SANDBOXED_JOB_ID" jid
      envPairs := mergeEnvPair envPairs "SANDBOXED_REMOTE_EXECUTION" "1"
      if let some envObj := (payload.field? "env") >>= JVal.asObj? then
        for (ek, ev) in envObj do
          if let some sv := ev.asStr? then
            envPairs := mergeEnvPair envPairs ek sv
      -- Mandatory Multi-User Gate: NEVER copy host/admin managed_auth OAuth credential files
      -- into confined per-user `/home/<unix_username>` or for `member` leases!
      if let some arts := payload.fieldArr? "artifacts" then
        artifacts := arts.filterMap JVal.asStr?
    else
      envPairs ← prepareSharedMissionEnv cfg.workDir missionDir
      if !cfg.autoUpdateStateDir.isEmpty then
        let toolsBin := OrbNode.AutoUpdate.managedToolsBinDir cfg.autoUpdateStateDir
        if ← (System.FilePath.mk toolsBin).pathExists then
          discard <| OrbNode.AutoUpdate.pruneBrokenManagedWrapper (System.FilePath.mk toolsBin / "codex") "codex"
          let curPath := (envPairs.find? (fun (k, _) => k == "PATH")).map Prod.snd |>.getD "/usr/local/bin:/usr/bin:/bin"
          if !(curPath.startsWith (toolsBin ++ ":")) then
            envPairs := mergeEnvPair envPairs "PATH" s!"{toolsBin}:{curPath}"
      envPairs := mergeEnvPair envPairs "SANDBOXED_MISSION_ID" missionId
      envPairs := mergeEnvPair envPairs "SANDBOXED_JOB_ID" jid
      if let some envObj := (payload.field? "env") >>= JVal.asObj? then
        for (ek, ev) in envObj do
          if let some sv := ev.asStr? then
            envPairs := mergeEnvPair envPairs ek sv
      if callerRole != "member" then
        let reqProfiles := ((payload.fieldArr? "managed_auth").getD #[]).filterMap JVal.asStr?
        if !reqProfiles.isEmpty then
          match ← prepareManagedAuthWorkspace cfg.managedAuth reqProfiles missionDir with
          | .error err => return .error err
          | .ok authEnv =>
            for (ak, av) in authEnv do
              envPairs := mergeEnvPair envPairs ak av
      if let some arts := payload.fieldArr? "artifacts" then
        artifacts := arts.filterMap JVal.asStr?
  let scratchCand := (System.FilePath.mk cfg.workDir / ".scratch" / s!"job-{jid}").toString
  IO.FS.createDirAll scratchCand
  let wsId := ((payload.fieldStr? "workspace_id").orElse (fun _ => payload.fieldStr? "companion_of")).getD missionId
  let machName? := ((payload.fieldStr? "machine_name").orElse (fun _ => payload.fieldStr? "container_machine")).map
    (·.trimAscii.toString) |>.filter (fun s => !s.isEmpty)
  let pipeStdin := (payload.fieldBool? "pipe_stdin").getD false
  if isUserConfined then
    let memMax ← computeJobMemoryLimitBytes cfg
    let memHigh := (memMax / 10) * 9
    let cpuW? := (parseJobCpuWeight (← IO.getEnv "SANDBOXED_NODE_JOB_CPU_WEIGHT")) >>= String.toNat?
    let cpuQ? := parseJobCpuQuota (← IO.getEnv "SANDBOXED_NODE_JOB_CPU_QUOTA")
    return .ok {
      jid := jid
      forced := forced
      sideLane := sideLane
      coordLane := coordLane
      timeoutSecs? := timeoutSecs?
      logPath := logPath
      cwd := cwd
      isolatedCheckout := none
      systemdScope? := none
      scratchDir? := some scratchCand
      machineName? := none
      workspaceId := wsId
      prog := prog
      args := args
      envKv := flattenEnvKv envPairs
      envPairs := envPairs
      artifacts := artifacts
      execUnixUser := execUnixUser
      execUid := provisionedUid
      callerRole := callerRole
      memMax? := some memMax
      memHigh? := some memHigh
      cpuWeight? := cpuW?
      cpuQuota? := cpuQ?
      pipeStdin := pipeStdin
    }
  envPairs ← bindExecutionScratch envPairs scratchCand (!artifacts.isEmpty)
  let (wrappedProg, wrappedArgs, wrappedEnvPairs, scope?) ←
    wrapWithSystemdScope cfg false jid timeoutSecs? prog args envPairs
  return .ok {
    jid := jid
    forced := forced
    sideLane := sideLane
    coordLane := coordLane
    timeoutSecs? := timeoutSecs?
    logPath := logPath
    cwd := cwd
    isolatedCheckout := isolatedCheckout
    systemdScope? := scope?
    scratchDir? := some scratchCand
    machineName? := machName?
    workspaceId := wsId
    prog := wrappedProg
    args := wrappedArgs
    envKv := flattenEnvKv wrappedEnvPairs
    envPairs := wrappedEnvPairs
    artifacts := artifacts
    execUnixUser := ""
    execUid := 0
    callerRole := callerRole
    pipeStdin := pipeStdin
  }

/-- Clean up any partial per-job isolated checkout directory `<workDir>/checkouts/<repoHash16>/jobs/<jid>`. -/
private def cleanupPartialJobCheckout (workDir : String) (jid : String) (payload : JVal) : IO Unit := do
  if let some rawRepo := (payload.field? "source").bind (·.fieldStr? "repo") then
    let repo := rawRepo.trimAscii.toString
    let rh16 := (bytesToHexLower (sha256Bytes repo.toUTF8)).take 16 |>.toString
    let cand := (System.FilePath.mk workDir / "checkouts" / rh16 / "jobs" / jid).toString
    discard <| (IO.Process.output { cmd := "rm", args := #["-rf", cand] }).toBaseIO

/-- Materialize checkout & environment outside `Std.Mutex NodeRuntime`, catching any `IO.Error`
    and cleaning up any partial per-job isolated checkout on BOTH `.ok (.error _)` and `.error _`
    so `launching` slots and disk checkouts can never strand! -/
def prepareJobOutsideLock
    (cfg : NodeConfig) (jid missionId : String) (payload : JVal) (logPath : String)
    (forced sideLane coordLane : Bool)
    (execUnixUser : String := "") (callerRole : String := "admin")
    (codexOpt : System.FilePath := "/opt") (writer : Bool := false) : IO (Except String PreparedJobSpec) := do
  match ← (prepareJobOutsideLockInner cfg jid missionId payload logPath forced sideLane coordLane
      execUnixUser callerRole codexOpt writer).toBaseIO with
  | .ok (.ok spec) => return .ok spec
  | .ok (.error msg) =>
    cleanupPartialJobCheckout cfg.workDir jid payload
    return .error msg
  | .error ioErr =>
    cleanupPartialJobCheckout cfg.workDir jid payload
    return .error s!"job preparation I/O error: {ioErr}"

private def maxArgStrlenBytes : Nat := 131072

/-- Spawn a `-pgid` job with an open writable `stdin` pipe (`OrbBin.PosixExt.spawnPgrp`), redirecting
    `stdout` and `stderr` to `logPath` without touching `orb_node_posix.c`. -/
private def spawnJobPgrpPipedStdin
    (prog : String) (args : Array String) (envKv : Array String) (cwd logPath : String) : IO (UInt64 × Int32) := do
  if let some parent := (System.FilePath.mk logPath).parent then
    IO.FS.createDirAll parent
  if prog.utf8ByteSize >= maxArgStrlenBytes || args.any (fun a => a.utf8ByteSize >= maxArgStrlenBytes) then
    let diag := s!"failed to exec {prog}: Argument list too long (os error 7)\n"
    IO.FS.writeFile logPath diag
  let mut envStrs : Array String := Array.mkEmpty (envKv.size / 2)
  let mut idx := 0
  while idx + 1 < envKv.size do
    envStrs := envStrs.push s!"{envKv[idx]!}={envKv[idx + 1]!}"
    idx := idx + 2
  let shArgs := #["-c", "cd \"$1\" && exec >>\"$2\" 2>&1 && shift 2 && exec \"$@\"", "sh", cwd, logPath, prog] ++ args
  let sp ← spawnPgrp "/bin/sh" shArgs envStrs (pipeStdin := true) (nullStdio := true) (pipeStdout := false)
  if sp.pid <= 0 then
    throw (IO.userError s!"spawnJobPgrpPipedStdin failed for {prog}")
  return (sp.pid.toUInt64, sp.stdinFd)

/-- Close a job's piped `stdinFd` if open (`>= 0`). -/
def closeLiveStdinIfOpen (lp : LiveProc) : IO Unit := do
  if lp.stdinFd >= 0 then
    closeFdRaw lp.stdinFd

/-- Write a single NDJSON / text line (`line ++ "\n"`) to a live `pipe_stdin` job's stdin pipe. -/
def writeJobStdinLine (rt : NodeRuntime) (jid line : String) : IO (Except String Unit) := do
  let some cur := rt.ledger.jobs.get? jid
    | return .error "not_found"
  if cur.state != .running then
    return .error "job_not_running"
  let some lp := rt.liveProcs.get? jid
    | return .error "job_not_running"
  if lp.stdinFd < 0 then
    return .error "stdin_not_piped"
  let payload := if line.endsWith "\n" then line.toUTF8 else (line ++ "\n").toUTF8
  let rc ← writeFdAll lp.stdinFd payload
  if rc != 0 then
    return .error "stdin_pipe_closed"
  return .ok ()

/-- Commit a `PreparedJobSpec` into `NodeRuntime` (clearing its `launching` reservation and `queuedPayloads`,
    and spawning `-pgid` / transient `systemd-run --scope` unless cancelled while preparing). -/
def commitPreparedJob
    (rt0 : NodeRuntime) (jid : String) (prepRes : Except String PreparedJobSpec)
    (postSpawnSampleOverride? : Option ProcLivenessSample := none)
    (injectPostSpawnUpdateErr? : Option String := none) : IO NodeRuntime := do
  let wasLaunching := rt0.launching.get? jid
  let mut rt := {
    rt0 with
    launching := rt0.launching.erase jid
    queuedPayloads := rt0.queuedPayloads.erase jid
    queuedCallerRoles := rt0.queuedCallerRoles.erase jid
  }
  let releaseDebt (r : NodeRuntime) : NodeRuntime :=
    match wasLaunching with
    | some sl =>
      if !sl.forced && !sl.sideLane && !sl.coordLane && r.shrinkDebt > 0 then
        { r with shrinkDebt := r.shrinkDebt - 1 }
      else r
    | none => r
  let scratchFinOf (bootEp claimSeq : UInt64) (s? : Option String) :
      Option (String × SqliteBackend × String × String × UInt64 × UInt64) :=
    s?.map (fun sd => (rt0.cfg.workDir, rt0.ledger.sqliteBackend, jid, sd, bootEp, claimSeq))
  let some cur := rt.ledger.jobs.get? jid
    | if let .ok spec := prepRes then
        teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout (scratchFinOf 0 0 spec.scratchDir?)
      return releaseDebt rt
  let curOpStr := if cur.operationId.isEmpty then jid else cur.operationId
  let curClaimSeq := operationIdToken curOpStr
  if cur.nodeBootEpoch != rt.ledger.nodeBootEpoch then
    if let .ok spec := prepRes then
      teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout
        (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?)
    let nowStale ← nowRfc3339
    if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
      r with
      state := .lost
      phaseCode := 2
      finishedAt? := some (r.finishedAt?.getD nowStale)
      error? := some (r.error?.getD "refused adopting job from prior node_boot_epoch")
    }) then
      rt := { rt with ledger := l' }
    return releaseDebt rt
  if cur.state != .queued then
    if let .ok spec := prepRes then
      teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout
        (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?) (cur.state == .cancelled)
    return releaseDebt rt
  let nowTs ← nowRfc3339
  match prepRes with
  | .error errMsg =>
    let defScratch := (System.FilePath.mk rt.cfg.workDir / ".scratch" / s!"job-{jid}").toString
    discard <| retireScratchOutsideLedger rt.cfg.workDir rt.ledger.sqliteBackend jid defScratch
      cur.nodeBootEpoch curClaimSeq
    if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
      r with state := .failed, finishedAt? := some nowTs, error? := some errMsg
    }) then
      rt := { rt with ledger := l' }
    return releaseDebt rt
  | .ok spec =>
    let mut preExtraSql := ""
    if let some sd := spec.scratchDir? then
      let parentPath := (System.FilePath.mk sd).parent.map (·.toString) |>.getD ""
      if let (some pId, some dId) ← pure (← readPathIdentity? parentPath, ← readPathIdentity? sd) then
        preExtraSql := preExtraSql ++ scratchReceiptUpsertSql {
          id := jid
          missionId := cur.missionId
          jobId? := some jid
          nodeBootEpoch := cur.nodeBootEpoch
          claimSeq := curClaimSeq
          parentIdentity := pId
          directoryIdentity := dId
          retiredAt? := none
        } (spec.systemdScope?.map scopeKey) ++ " "
    let nowEp ← OrbNode.Posix.nowEpoch
    if !spec.execUnixUser.isEmpty then
      let argv := #[spec.prog] ++ spec.args
      match ← spawnUserJob rt.cfg.privdSocket spec.execUnixUser spec.callerRole rt.cfg.adminOnly
          jid cur.missionId argv spec.envPairs spec.logPath spec.timeoutSecs?
          spec.memMax? spec.memHigh? spec.cpuWeight? spec.cpuQuota? with
      | .error spawnErr =>
        teardownJobResourcesAsync none spec.isolatedCheckout
          (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?) true
        if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
          r with
          state := .failed
          finishedAt? := some nowTs
          error? := some spawnErr
          forced := spec.forced
          execUnixUser := spec.execUnixUser
          execUid := spec.execUid
        }) preExtraSql then
          rt := { rt with ledger := l' }
        return releaseDebt rt
      | .ok spawned =>
        let postSpawnUpdateRes ← match injectPostSpawnUpdateErr? with
          | some simErr => pure (.error simErr)
          | none =>
            rt.ledger.updateJob jid (fun r => .ok {
              r with
              state := .running
              startedAt? := some nowTs
              logPath? := some spec.logPath
              forced := spec.forced
              pid := spawned.pid
              startTicks := 0
              procPhase := 1
              execUnixUser := spec.execUnixUser
              execUid := spec.execUid
            }) preExtraSql
        match postSpawnUpdateRes with
        | .ok (l', _) =>
          let lp : LiveProc := {
            pid := spawned.pid
            startTicks := 0
            bootId := ""
            procPhase := 1
            startedEp := nowEp
            timeoutSecs? := spec.timeoutSecs?
            forced := spec.forced
            sideLane := spec.sideLane
            coordLane := spec.coordLane
            artifacts := spec.artifacts
            cwd := spec.cwd
            isolatedCheckout := none
            systemdScope? := none
            scratchDir? := spec.scratchDir?
            machineName? := none
            workspaceId := if spec.workspaceId.isEmpty then cur.missionId else spec.workspaceId
            execUnixUser := spec.execUnixUser
            execUid := spec.execUid
          }
          return { rt with ledger := l', liveProcs := rt.liveProcs.insert jid lp }
        | .error updErr =>
          discard <| controlUserJob rt.cfg.privdSocket "kill" jid spec.execUnixUser
          teardownJobResourcesAsync none spec.isolatedCheckout
            (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?) true
          let recErr := s!"post_spawn_ledger_update_failed: {updErr}"
          if let .ok (lErr, _) ← rt.ledger.updateJob jid (fun r => .ok {
            r with
            state := .failed
            startedAt? := some nowTs
            finishedAt? := some nowTs
            logPath? := some spec.logPath
            forced := spec.forced
            pid := spawned.pid
            startTicks := 0
            procPhase := 2
            execUnixUser := spec.execUnixUser
            execUid := spec.execUid
            error? := some recErr
          }) then
            rt := { rt with ledger := lErr }
          return releaseDebt rt
    let spawnOutcome ←
      if spec.pipeStdin then
        (spawnJobPgrpPipedStdin spec.prog spec.args spec.envKv spec.cwd spec.logPath).toBaseIO
      else
        (do let p ← OrbNode.Posix.spawnJobPgrp spec.prog spec.args spec.envKv spec.cwd spec.logPath; pure (p, (-1 : Int32))).toBaseIO
    match spawnOutcome with
    | .error e =>
      teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout
        (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?)
      if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
        r with state := .failed, finishedAt? := some nowTs, error? := some (toString e), forced := spec.forced
      }) then
        rt := { rt with ledger := l' }
      return releaseDebt rt
    | .ok (pid, spawnedStdinFd) =>
      let sample ← match postSpawnSampleOverride? with
        | some s => pure s
        | none => sampleProcLiveness pid
      let initTicks := sample.actualTicks
      let initBootId := sample.bootId
      if sample.procMissing == 1 || initTicks == 0 || initBootId.isEmpty then
        if spawnedStdinFd >= 0 then closeFdRaw spawnedStdinFd
        let wFast ← OrbNode.Posix.pollPid pid
        let doneFast := (wFast &&& 1) == 1
        if doneFast && postSpawnSampleOverride?.isNone then
          let codeU32 := (wFast >>> 32).toUInt32
          let codeInt : Int := if codeU32 == 0xFFFFFFFF then -1 else Int.ofNat codeU32.toNat
          let arts ← collectArtifactsConfined spec.cwd spec.artifacts
          teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout
            (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?)
          let nextState : JobState := if codeInt == 0 then .succeeded else .failed
          let failErr? ← formatJobExitError codeInt (some spec.logPath)
          if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
            r with
            state := if r.state == .cancelled then .cancelled else nextState
            exitCode? := some codeInt
            startedAt? := some nowTs
            finishedAt? := some nowTs
            logPath? := some spec.logPath
            forced := spec.forced
            pid := pid
            startTicks := 0
            procPhase := 2
            artifacts := arts
            error? := if r.state == .cancelled then r.error? else r.error?.orElse (fun _ => failErr?)
          }) preExtraSql then
            rt := { rt with ledger := l' }
          return releaseDebt rt
        else
          -- Fail closed without signalling by bare PID when `(starttime_ticks, boot_id)` could not be sampled!
          teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout
            (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?)
          let unsampledErr :=
            s!"proc_liveness_unsampled: refused bare-PID signal when /proc/{pid}/stat starttime_ticks or boot_id could not be sampled"
          if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
            r with
            state := .failed
            startedAt? := some nowTs
            finishedAt? := some nowTs
            logPath? := some spec.logPath
            forced := spec.forced
            pid := pid
            startTicks := 0
            procPhase := 0
            error? := some unsampledErr
          }) preExtraSql then
            rt := { rt with ledger := l' }
          return releaseDebt rt
      let (initProcPh, _) ← stepVerifiedPgrpOp 0 0 pid initTicks (some sample) initBootId
      let mut extraSql := preExtraSql
      if let some mName := spec.machineName? then
        if initTicks != 0 && pid ≤ 0xFFFFFFFF then
          extraSql := extraSql ++ containerLeaderUpsertSql {
            workspaceId := if spec.workspaceId.isEmpty then cur.missionId else spec.workspaceId
            machineName := mName
            leaderPid := pid.toUInt32
            startTicks := initTicks
            nodeBootEpoch := rt.ledger.nodeBootEpoch
            procPhase := initProcPh
            jobId := jid
            updatedAt := nowTs
          } ++ " "
      let postSpawnUpdateRes ← match injectPostSpawnUpdateErr? with
        | some simErr => pure (.error simErr)
        | none =>
          rt.ledger.updateJob jid (fun r => .ok {
            r with
            state := .running
            startedAt? := some nowTs
            logPath? := some spec.logPath
            forced := spec.forced
            pid := pid
            startTicks := initTicks
            procPhase := initProcPh
          }) extraSql
      match postSpawnUpdateRes with
      | .ok (l', _) =>
        let lp : LiveProc := {
          pid := pid
          startTicks := initTicks
          bootId := initBootId
          procPhase := initProcPh
          startedEp := nowEp
          timeoutSecs? := spec.timeoutSecs?
          forced := spec.forced
          sideLane := spec.sideLane
          coordLane := spec.coordLane
          artifacts := spec.artifacts
          cwd := spec.cwd
          isolatedCheckout := spec.isolatedCheckout
          systemdScope? := spec.systemdScope?
          scratchDir? := spec.scratchDir?
          machineName? := spec.machineName?
          workspaceId := if spec.workspaceId.isEmpty then cur.missionId else spec.workspaceId
          stdinFd := spawnedStdinFd
        }
        return { rt with ledger := l', liveProcs := rt.liveProcs.insert jid lp }
      | .error updErr =>
        if spawnedStdinFd >= 0 then closeFdRaw spawnedStdinFd
        let mut postPh ← terminateVerifiedPgrp initProcPh pid initTicks none initBootId
        if postPh == 3 then
          postPh ← terminateVerifiedPgrp 3 pid initTicks none initBootId
        discard <| OrbNode.Posix.pollPid pid
        teardownJobResourcesAsync spec.systemdScope? spec.isolatedCheckout
          (scratchFinOf cur.nodeBootEpoch curClaimSeq spec.scratchDir?)
        let recErr := s!"post_spawn_ledger_update_failed: {updErr}"
        if let .ok (lErr, _) ← rt.ledger.updateJob jid (fun r => .ok {
          r with
          state := .failed
          startedAt? := some nowTs
          finishedAt? := some nowTs
          logPath? := some spec.logPath
          forced := spec.forced
          pid := pid
          startTicks := initTicks
          procPhase := postPh
          error? := some recErr
        }) then
          rt := { rt with ledger := lErr }
        return releaseDebt rt

structure PendingAsyncLaunch where
  cfg          : NodeConfig
  jid          : String
  missionId    : String
  payload      : JVal
  logPath      : String
  forced       : Bool
  sideLane     : Bool
  coordLane    : Bool
  execUnixUser : String := ""
  callerRole   : String := "admin"
  writer       : Bool := false

def PendingAsyncLaunch.prepare (item : PendingAsyncLaunch) : IO (Except String PreparedJobSpec) :=
  prepareJobOutsideLock item.cfg item.jid item.missionId item.payload item.logPath
    item.forced item.sideLane item.coordLane item.execUnixUser item.callerRole (writer := item.writer)

/-- Reap exited/timed-out/steered process groups (`-pgid` + detached `SIGKILL` systemd scope teardown)
    and reserve lane slots for eligible queued jobs, returning `(updatedRuntime, jobsToLaunchOutsideLock)`. -/
def tickRuntimeReserve
    (rt0 : NodeRuntime) (payloadHints : Std.HashMap String JVal := {}) :
    IO (NodeRuntime × Array PendingAsyncLaunch) := do
  let mut rt := rt0
  if !rt.ledger.pendingSqliteSync.isEmpty then
    let lFlushed ← rt.ledger.flushPendingSqlite
    rt := { rt with ledger := lFlushed }
  let nowEp ← OrbNode.Posix.nowEpoch
  if !rt.previews.isEmpty then
    let reaped ← OrbNode.Preview.reapDeadOrExpiredPreviews rt.previews nowEp
    rt := { rt with previews := reaped }
  for (jid, seen) in rt.liveProcs.toList do
    -- Before `pollPid`: reaping the leader can take the scope and its counters away.
    let lp ← observeJobMemory seen nowEp
    if lp.cgroupDir? != seen.cgroupDir? || lp.oomKills != seen.oomKills ||
        lp.parentOomKills? != seen.parentOomKills? || lp.oomScoredEp != seen.oomScoredEp then
      rt := { rt with liveProcs := rt.liveProcs.insert jid lp }
    let recJob? := rt.ledger.jobs.get? jid
    let recBootEp := (recJob?.map (·.nodeBootEpoch)).getD rt.ledger.nodeBootEpoch
    let recClaimSeq := operationIdToken ((recJob?.map (fun r => if r.operationId.isEmpty then jid else r.operationId)).getD jid)
    let scratchFin : Option (String × SqliteBackend × String × String × UInt64 × UInt64) :=
      lp.scratchDir?.map (fun sd => (rt.cfg.workDir, rt.ledger.sqliteBackend, jid, sd, recBootEp, recClaimSeq))
    let mkLeaderDeadSql (nowTs : String) : String :=
      match lp.machineName? with
      | some mName =>
        if lp.startTicks != 0 && lp.pid ≤ 0xFFFFFFFF then
          containerLeaderUpsertSql {
            workspaceId := lp.workspaceId
            machineName := mName
            leaderPid := lp.pid.toUInt32
            startTicks := lp.startTicks
            nodeBootEpoch := rt.ledger.nodeBootEpoch
            procPhase := 2
            jobId := jid
            updatedAt := nowTs
          }
        else ""
      | none => ""
    let (done, codeInt) ←
      if !lp.execUnixUser.isEmpty then
        match ← controlUserJob rt.cfg.privdSocket "status" jid lp.execUnixUser with
        | .ok st => pure (st.done, st.exitCode)
        | .error _ => pure (false, (0 : Int))
      else do
        let w ← OrbNode.Posix.pollPid lp.pid
        let d := (w &&& 1) == 1
        let codeU32 := (w >>> 32).toUInt32
        let ci : Int := if codeU32 == 0xFFFFFFFF then -1 else Int.ofNat codeU32.toNat
        pure (d, ci)
    if done then
      closeLiveStdinIfOpen lp
      let missionIdStr := (recJob?.map (·.missionId)).getD lp.workspaceId
      let arts ←
        if !lp.execUnixUser.isEmpty then
          collectUserArtifacts rt.cfg.privdSocket lp.execUnixUser missionIdStr lp.artifacts
        else do
          if lp.startTicks != 0 then
            discard <| terminateVerifiedPgrp lp.procPhase lp.pid lp.startTicks none lp.bootId
          collectArtifactsConfined lp.cwd lp.artifacts
      -- An earlier OOM kill the harness survived does not explain a later ordinary failure.
      let oomKilled ← if codeInt == 137 then jobOomKilled lp else pure false
      teardownJobResourcesAsync lp.systemdScope? lp.isolatedCheckout scratchFin (!lp.execUnixUser.isEmpty)
      let nowTs ← nowRfc3339
      let nextState : JobState := if codeInt == 0 then .succeeded else .failed
      let failErr? ← formatJobExitError codeInt (recJob?.bind (·.logPath?)) oomKilled
      if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
        r with
        state := if r.state == .cancelled then .cancelled else nextState
        exitCode? := some codeInt
        finishedAt? := some nowTs
        artifacts := arts
        procPhase := 2
        error? := if r.state == .cancelled then r.error? else r.error?.orElse (fun _ => failErr?)
      }) (mkLeaderDeadSql nowTs) then
        rt := { rt with ledger := l' }
      rt := { rt with liveProcs := rt.liveProcs.erase jid }
      if !lp.forced && !lp.sideLane && !lp.coordLane && rt.shrinkDebt > 0 then
        rt := { rt with shrinkDebt := rt.shrinkDebt - 1 }
    else if let some limitSecs := lp.timeoutSecs? then
      if nowEp > lp.startedEp + limitSecs then
        closeLiveStdinIfOpen lp
        if !lp.execUnixUser.isEmpty then
          discard <| controlUserJob rt.cfg.privdSocket "kill" jid lp.execUnixUser
        else do
          if lp.startTicks != 0 then
            discard <| terminateVerifiedPgrp lp.procPhase lp.pid lp.startTicks none lp.bootId
          discard <| OrbNode.Posix.pollPid lp.pid
        teardownJobResourcesAsync lp.systemdScope? lp.isolatedCheckout scratchFin (!lp.execUnixUser.isEmpty)
        let nowTs ← nowRfc3339
        if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
          r with
          state := .failed
          exitCode? := some 124
          finishedAt? := some nowTs
          error? := some s!"timed out after {limitSecs}s"
          procPhase := 2
        }) (mkLeaderDeadSql nowTs) then
          rt := { rt with ledger := l' }
        rt := { rt with liveProcs := rt.liveProcs.erase jid }
        if !lp.forced && !lp.sideLane && !lp.coordLane && rt.shrinkDebt > 0 then
          rt := { rt with shrinkDebt := rt.shrinkDebt - 1 }
      else if lp.steerAfterTool then
        let inflight ←
          if !lp.execUnixUser.isEmpty then pure #[]
          else collectVerifiedInflightChildTools lp.pid (lp.systemdScope?.map (·.unit)) lp.startTicks lp.bootId
        if inflight.isEmpty then
          closeLiveStdinIfOpen lp
          if !lp.execUnixUser.isEmpty then
            discard <| controlUserJob rt.cfg.privdSocket "kill" jid lp.execUnixUser
          else do
            if lp.startTicks != 0 then
              discard <| terminateVerifiedPgrp lp.procPhase lp.pid lp.startTicks none lp.bootId
            discard <| OrbNode.Posix.pollPid lp.pid
          teardownJobResourcesAsync lp.systemdScope? lp.isolatedCheckout scratchFin (!lp.execUnixUser.isEmpty)
          let nowTs ← nowRfc3339
          let cInfo : JobCancellation := {
            actor := "core", reason := "Steered immediately after tool call completed", requestedAt := nowTs
          }
          if let .ok (l', _) ← rt.ledger.updateJob jid (fun r =>
            if r.state.isTerminal then .ok r
            else .ok { r with state := .cancelled, finishedAt? := some nowTs, cancellation? := some cInfo, procPhase := 2 })
            (mkLeaderDeadSql nowTs) then
            rt := { rt with ledger := l' }
          rt := { rt with liveProcs := rt.liveProcs.erase jid }
          if !lp.forced && !lp.sideLane && !lp.coordLane && rt.shrinkDebt > 0 then
            rt := { rt with shrinkDebt := rt.shrinkDebt - 1 }
    else if lp.steerAfterTool then
      let inflight ←
        if !lp.execUnixUser.isEmpty then pure #[]
        else collectVerifiedInflightChildTools lp.pid (lp.systemdScope?.map (·.unit)) lp.startTicks lp.bootId
      if inflight.isEmpty then
        closeLiveStdinIfOpen lp
        if !lp.execUnixUser.isEmpty then
          discard <| controlUserJob rt.cfg.privdSocket "kill" jid lp.execUnixUser
        else do
          if lp.startTicks != 0 then
            discard <| terminateVerifiedPgrp lp.procPhase lp.pid lp.startTicks none lp.bootId
          discard <| OrbNode.Posix.pollPid lp.pid
        teardownJobResourcesAsync lp.systemdScope? lp.isolatedCheckout scratchFin (!lp.execUnixUser.isEmpty)
        let nowTs ← nowRfc3339
        let cInfo : JobCancellation := {
          actor := "core", reason := "Steered immediately after tool call completed", requestedAt := nowTs
        }
        if let .ok (l', _) ← rt.ledger.updateJob jid (fun r =>
          if r.state.isTerminal then .ok r
          else .ok { r with state := .cancelled, finishedAt? := some nowTs, cancellation? := some cInfo, procPhase := 2 })
          (mkLeaderDeadSql nowTs) then
          rt := { rt with ledger := l' }
        rt := { rt with liveProcs := rt.liveProcs.erase jid }
        if !lp.forced && !lp.sideLane && !lp.coordLane && rt.shrinkDebt > 0 then
          rt := { rt with shrinkDebt := rt.shrinkDebt - 1 }
  let mut remQueue : Array String := #[]
  let mut toLaunch : Array PendingAsyncLaunch := #[]
  for jid in rt.queueOrder do
    if let some rec := rt.ledger.jobs.get? jid then
      if rec.state == .queued && rec.nodeBootEpoch != rt.ledger.nodeBootEpoch then
        let nowStale ← nowRfc3339
        if let .ok (l', _) ← rt.ledger.updateJob jid (fun r => .ok {
          r with
          state := .lost
          phaseCode := 2
          finishedAt? := some (r.finishedAt?.getD nowStale)
          error? := some (r.error?.getD "refused adopting job from prior node_boot_epoch")
        }) then
          rt := { rt with ledger := l', queuedPayloads := rt.queuedPayloads.erase jid, queuedCallerRoles := rt.queuedCallerRoles.erase jid }
      else if rec.state == .queued && !rt.launching.contains jid then
        let payload? := (rt.queuedPayloads.get? jid).orElse (fun _ =>
          (payloadHints.get? jid).orElse (fun _ =>
            match OrbBin.Json.parse rec.payloadJson with
            | .ok pv => some pv
            | .error _ => none))
        if let some payload := payload? then
          match decideQueuedAdmission rt payload with
          | some (sideLane, coordLane, trackBg) =>
            let logPath := rec.logPath?.getD ((System.FilePath.mk rt.cfg.workDir / "logs" / s!"{jid}.log").toString)
            let sl : LaunchingSlot := {
              forced := false, sideLane, coordLane, missionId := rec.missionId, trackBg
            }
            let effectiveRole := resolveQueuedCallerRole (rt.queuedCallerRoles.get? jid) rec.execUnixUser rec.ownerUserId
            rt := {
              rt with
              launching := rt.launching.insert jid sl
              queuedPayloads := rt.queuedPayloads.erase jid
              queuedCallerRoles := rt.queuedCallerRoles.erase jid
            }
            toLaunch := toLaunch.push {
              cfg := rt.cfg
              jid := jid
              missionId := rec.missionId
              payload := payload
              logPath := logPath
              forced := false
              sideLane := sideLane
              coordLane := coordLane
              execUnixUser := rec.execUnixUser
              writer := rec.authorityMode == "writer"
              callerRole := effectiveRole
            }
          | none =>
            remQueue := remQueue.push jid
  return ({ rt with queueOrder := remQueue }, toLaunch)

/-- Synchronous `tickRuntime` wrapper (used by single-threaded `SelfTest` / `handleRequest`). -/
def tickRuntime
    (rt0 : NodeRuntime) (payloadHints : Std.HashMap String JVal := {}) : IO NodeRuntime := do
  let (rtReserved, launches) ← tickRuntimeReserve rt0 payloadHints
  let mut rt := rtReserved
  for item in launches do
    let prepRes ← item.prepare
    rt ← commitPreparedJob rt item.jid prepRes
  return rt

def cancelJob
    (rt : NodeRuntime) (jid actor reason : String)
    (lostScopeVerified? : Option Bool := none) (verifiedKey? : Option String := none) : IO (Except String (NodeRuntime × JobRecord × Bool)) := do
  let some cur := rt.ledger.jobs.get? jid
    | return .error "not_found"
  if cur.state.isTerminal then
    return .ok (rt, cur, false)
  let nowTs ← nowRfc3339
  let cleanReason := (reason.take 256).toString
  let cleanActor :=
    if actor == "core" || actor == "operator" || actor == "startup_watchdog" || actor == "provider_error" then actor
    else "unknown"
  let cInfo : JobCancellation := { actor := cleanActor, reason := cleanReason, requestedAt := nowTs }
  if cur.state == .lost then
    let (scopeStopped, lostKey?) ← match lostScopeVerified? with
      | some ok => pure (ok, verifiedKey?)
      | none =>
        if !cur.execUnixUser.isEmpty then
          match ← controlUserJob rt.cfg.privdSocket "kill" jid cur.execUnixUser with
          | .ok _ => pure (true, none)
          | .error _ => pure (false, none)
        else
          stopLostJobScopeOutsideLock rt.cfg.nodeId rt.cfg.workDir jid
    if !scopeStopped then
      match ← rt.ledger.updateJob jid (fun r =>
        if r.state != .lost then .ok r
        else .ok { r with cancellation? := some cInfo }) with
      | .error e => return .error e
      | .ok (l', updated) => return .ok ({ rt with ledger := l' }, updated, false)
    if cur.execUnixUser.isEmpty && cur.nodeBootEpoch == rt.ledger.nodeBootEpoch && cur.pid > 1 && cur.startTicks != 0 then
      let lostBoot ← readKernelBootId
      discard <| terminateVerifiedPgrp cur.procPhase cur.pid cur.startTicks none lostBoot
    let lostOpStr := if cur.operationId.isEmpty then jid else cur.operationId
    let lostScratch := (System.FilePath.mk rt.cfg.workDir / ".scratch" / s!"job-{jid}").toString
    teardownJobResourcesAsync none none
      (some (rt.cfg.workDir, rt.ledger.sqliteBackend, jid, lostScratch, cur.nodeBootEpoch, operationIdToken lostOpStr))
      (!cur.execUnixUser.isEmpty) lostKey?
  let curCancelOp := if cur.operationId.isEmpty then jid else cur.operationId
  let curCancelSeq := operationIdToken curCancelOp
  let mut releasedRegular := false
  let mut cancelLeaderSql := ""
  if let some lp := rt.liveProcs.get? jid then
    closeLiveStdinIfOpen lp
    if !lp.execUnixUser.isEmpty then
      discard <| controlUserJob rt.cfg.privdSocket "kill" jid lp.execUnixUser
    else do
      if lp.startTicks != 0 then
        discard <| terminateVerifiedPgrp lp.procPhase lp.pid lp.startTicks none lp.bootId
      discard <| OrbNode.Posix.pollPid lp.pid
    let scratchFin : Option (String × SqliteBackend × String × String × UInt64 × UInt64) :=
      lp.scratchDir?.map (fun sd => (rt.cfg.workDir, rt.ledger.sqliteBackend, jid, sd, cur.nodeBootEpoch, curCancelSeq))
    teardownJobResourcesAsync lp.systemdScope? lp.isolatedCheckout scratchFin (!lp.execUnixUser.isEmpty)
    if let some mName := lp.machineName? then
      if lp.startTicks != 0 && lp.pid ≤ 0xFFFFFFFF then
        cancelLeaderSql := containerLeaderUpsertSql {
          workspaceId := lp.workspaceId
          machineName := mName
          leaderPid := lp.pid.toUInt32
          startTicks := lp.startTicks
          nodeBootEpoch := rt.ledger.nodeBootEpoch
          procPhase := 2
          jobId := jid
          updatedAt := nowTs
        }
    if !lp.forced && !lp.sideLane && !lp.coordLane then
      releasedRegular := true
  else if cur.state == .queued then
    let qScratch := (System.FilePath.mk rt.cfg.workDir / ".scratch" / s!"job-{jid}").toString
    teardownJobResourcesAsync none none
      (some (rt.cfg.workDir, rt.ledger.sqliteBackend, jid, qScratch, cur.nodeBootEpoch, curCancelSeq)) (!rt.launching.contains jid)
  if let some sl := rt.launching.get? jid then
    if !sl.forced && !sl.sideLane && !sl.coordLane then
      releasedRegular := true
  let nextProcs := rt.liveProcs.erase jid
  let nextLaunching := rt.launching.erase jid
  let nextPayloads := rt.queuedPayloads.erase jid
  let nextCallerRoles := rt.queuedCallerRoles.erase jid
  let nextQueue := rt.queueOrder.filter (· != jid)
  let nextDebt := if releasedRegular && rt.shrinkDebt > 0 then rt.shrinkDebt - 1 else rt.shrinkDebt
  match ← rt.ledger.updateJob jid (fun r =>
    if r.state.isTerminal then .ok r
    else .ok {
      r with
      state := .cancelled
      finishedAt? := some nowTs
      cancellation? := some cInfo
      procPhase := if r.pid != 0 then 2 else r.procPhase
    }) cancelLeaderSql with
  | .error e => return .error e
  | .ok (l', updated) =>
    return .ok ({
      rt with
      ledger := l'
      queuedPayloads := nextPayloads
      queuedCallerRoles := nextCallerRoles
      launching := nextLaunching
      liveProcs := nextProcs
      queueOrder := nextQueue
      shrinkDebt := nextDebt
    }, updated, true)

/-- Reserve the force slot for a queued job (`POST /jobs/:id/force`), returning a `PendingAsyncLaunch`
    with the retained full in-memory payload so concurrent callers materialize checkouts outside `Std.Mutex NodeRuntime`. -/
def reserveForceJob (rt : NodeRuntime) (jid : String) :
    Except String (NodeRuntime × PendingAsyncLaunch × JobRecord) := do
  let some cur := rt.ledger.jobs.get? jid
    | throw "not_found"
  if cur.state != .queued || cur.nodeBootEpoch != rt.ledger.nodeBootEpoch || rt.launching.contains jid then
    throw "not_queued"
  if activeForcedCount rt >= 1 then
    throw "force_slot_busy"
  let payload ← match rt.queuedPayloads.get? jid with
    | some pv => pure pv
    | none =>
      match OrbBin.Json.parse cur.payloadJson with
      | .ok pv => pure pv
      | .error _ => throw "corrupt_payload"
  let side := (payload.fieldBool? "side_question").getD false
  let comp? := (payload.fieldStr? "companion_of").filter (fun s => !s.isEmpty)
  let kind := (payload.fieldStr? "kind").getD "raw_command"
  let trackBg := kind == "lean_build" || (!side && comp?.isNone)
  let logPath := cur.logPath?.getD ((System.FilePath.mk rt.cfg.workDir / "logs" / s!"{jid}.log").toString)
  let sl : LaunchingSlot := {
    forced := true, sideLane := false, coordLane := false, missionId := cur.missionId, trackBg
  }
  let effectiveRole := resolveQueuedCallerRole (rt.queuedCallerRoles.get? jid) cur.execUnixUser cur.ownerUserId
  let rt' := {
    rt with
    queueOrder := rt.queueOrder.filter (· != jid)
    queuedPayloads := rt.queuedPayloads.erase jid
    queuedCallerRoles := rt.queuedCallerRoles.erase jid
    launching := rt.launching.insert jid sl
  }
  let launch : PendingAsyncLaunch := {
    cfg := rt.cfg
    jid := jid
    missionId := cur.missionId
    payload := payload
    logPath := logPath
    forced := true
    sideLane := false
    coordLane := false
    execUnixUser := cur.execUnixUser
    writer := cur.authorityMode == "writer"
    callerRole := effectiveRole
  }
  return (rt', launch, cur)

def forceJob (rt : NodeRuntime) (jid : String) : IO (Except String (NodeRuntime × JobRecord)) := do
  match reserveForceJob rt jid with
  | .error e => return .error e
  | .ok (rtReserved, launch, cur) =>
    let prepRes ← launch.prepare
    let rt' ← commitPreparedJob rtReserved jid prepRes
    let updated := (rt'.ledger.jobs.get? jid).getD cur
    return .ok (rt', updated)

/-- Interrupt or steer a running/queued job (`src/node/runner.rs::interrupt_job`):
    - `interrupt_now`: sends `SIGINT` to in-flight child tools, waits briefly, and cancels the turn.
    - `steer_between_tools`: cancels immediately when no child tool is active (`deferred_until_tool_finishes: false`);
      when a child tool IS active under `lp.pid`, sets `lp.steerAfterTool := true` (`deferred_until_tool_finishes: true`)
      so the reconciler/watcher cancels the turn right as the child tool finishes! -/
def interruptJob (rt : NodeRuntime) (jid mode : String) : IO (Except String (NodeRuntime × JVal × Option UInt64)) := do
  let some cur := rt.ledger.jobs.get? jid
    | return .error "not_found"
  if cur.state == .queued then
    match ← cancelJob rt jid "core" "Cancelled queued job for controller steering" with
    | .error e => return .error e
    | .ok (rt', updated, _) =>
      return .ok (rt', .obj #[
        ("job_id", .str jid),
        ("state", .str updated.state.asString),
        ("accepted", .bool true),
        ("signalled_pids", JVal.nat 0),
        ("deferred_until_tool_finishes", .bool false)
      ], none)
  if cur.state != .running then
    return .ok (rt, .obj #[
      ("job_id", .str jid),
      ("state", .str cur.state.asString),
      ("accepted", .bool false),
      ("signalled_pids", JVal.nat 0),
      ("deferred_until_tool_finishes", .bool false)
    ], none)
  let some lp := rt.liveProcs.get? jid
    | return .ok (rt, .obj #[
        ("job_id", .str jid),
        ("state", .str cur.state.asString),
        ("accepted", .bool false),
        ("signalled_pids", JVal.nat 0),
        ("deferred_until_tool_finishes", .bool false)
      ], none)
  let scopeUnit? := lp.systemdScope?.map (·.unit)
  if mode == "steer_between_tools" then
    let inflight ←
      if !lp.execUnixUser.isEmpty then pure #[]
      else collectVerifiedInflightChildTools lp.pid scopeUnit? lp.startTicks lp.bootId
    if inflight.isEmpty then
      match ← cancelJob rt jid "core" "Steered between tool calls" with
      | .error e => return .error e
      | .ok (rt', updated, _) =>
        return .ok (rt', .obj #[
          ("job_id", .str jid),
          ("state", .str updated.state.asString),
          ("accepted", .bool true),
          ("signalled_pids", JVal.nat 0),
          ("deferred_until_tool_finishes", .bool false)
        ], none)
    else
      let lpSteered := { lp with steerAfterTool := true }
      let rt' := { rt with liveProcs := rt.liveProcs.insert jid lpSteered }
      return .ok (rt', .obj #[
        ("job_id", .str jid),
        ("state", .str "running"),
        ("accepted", .bool true),
        ("signalled_pids", JVal.nat 0),
        ("deferred_until_tool_finishes", .bool true)
      ], some lp.pid)
  else
    let sigCount ←
      if !lp.execUnixUser.isEmpty then pure 0
      else sigintInflightChildTools lp.pid scopeUnit? lp.startTicks lp.bootId
    if sigCount > 0 then
      IO.sleep 60
    match ← cancelJob rt jid "core" "Interrupted in-flight tool via SIGINT for immediate controller steering" with
    | .error e => return .error e
    | .ok (rt', updated, _) =>
      return .ok (rt', .obj #[
        ("job_id", .str jid),
        ("state", .str updated.state.asString),
        ("accepted", .bool true),
        ("signalled_pids", JVal.nat sigCount),
        ("deferred_until_tool_finishes", .bool false)
      ], none)

/-- Maximum retained bytes per stream (`stdout`, `stderr`) for synchronous `POST /execute`
    (`(16 * 1024 * 1024 - 1024) / 6 = 2796032`, matching `src/node/runner.rs::read_capped`). -/
def syncExecOutputCapBytes : Nat := 2796032

private def drainHandleCapped (h : IO.FS.Handle) (capBytes : Nat) : IO String := do
  let mut kept := ByteArray.emptyWithCapacity (min capBytes 65536)
  let mut truncated := false
  while true do
    let chunk ← match ← (h.read 8192).toBaseIO with
      | .ok b => pure b
      | .error _ => pure ByteArray.empty
    if chunk.isEmpty then break
    let rem := capBytes - kept.size
    if rem > 0 then
      let takeLen := min chunk.size rem
      kept := kept ++ chunk.extract 0 takeLen
      if takeLen < chunk.size then
        truncated := true
    else
      truncated := true
  let clean := trimIncompleteUtf8Suffix kept
  let mut text := decodeUtf8LossyPreservingValid clean
  if truncated then
    text := text ++ "\n[node output truncated to fit 16 MiB JSON limit]\n"
  return text

/-- Spawn a child process in its own session (`setsid` when non-scoped) and drain `stdout`/`stderr`
    concurrently with bounded retention (`capBytes = 2796032`), tearing down `activeScope?` and
    escalating verified termination of the child process group (`-pid`) IMMEDIATELY after `child.wait`
    returns ONLY when `/proc/<pid>/stat` + `boot_id` matches `(childPid, childTicks)` and
    `Orb.ManagedNode.verifyProcLivenessAdmit == 1` (never signalling when `/proc` is missing or `procMissing == 1`). -/
def runBoundedOutput
    (sa : IO.Process.SpawnArgs)
    (activeScope? : Option SystemdScope := none)
    (killChildPgrp : Bool := false)
    (capBytes : Nat := syncExecOutputCapBytes)
    (postWaitSampleOverride? : Option ProcLivenessSample := none) : IO IO.Process.Output := do
  let child ← match ← (IO.Process.spawn {
    sa with
    stdin := .null
    stdout := .piped
    stderr := .piped
  }).toBaseIO with
  | .ok c => pure c
  | .error e =>
    stopSystemdScope activeScope?
    return { exitCode := 127, stdout := "", stderr := s!"failed to exec {sa.cmd}: {e}\n" }
  let childPid := child.pid.toUInt64
  let initSample ← sampleProcLiveness childPid
  let childTicks := initSample.actualTicks
  let childBootId := initSample.bootId
  let outTask ← IO.asTask (drainHandleCapped child.stdout capBytes) Task.Priority.dedicated
  let errTask ← IO.asTask (drainHandleCapped child.stderr capBytes) Task.Priority.dedicated
  let exitCode ← child.wait
  stopSystemdScope activeScope?
  if killChildPgrp && childPid > 1 && childTicks != 0 && !childBootId.isEmpty then
    let afterSample ← match postWaitSampleOverride? with
      | some s => pure s
      | none => sampleProcLiveness childPid
    if afterSample.procMissing == 0 && afterSample.isZombie == 0 && afterSample.bootId == childBootId &&
       Orb.ManagedNode.verifyProcLivenessAdmit 1 2 afterSample.procMissing afterSample.isZombie
         childPid.toUInt32 afterSample.actualPid childTicks afterSample.actualTicks == 1 then
      discard <| terminateVerifiedPgrp 1 childPid childTicks none childBootId
  let stdout := (← IO.wait outTask).toOption.getD ""
  let stderr := (← IO.wait errTask).toOption.getD ""
  return { exitCode, stdout, stderr }

/-- Run cleared-env synchronous `POST /execute` command under `<cfg.workDir>/<missionId>` (or confined
    per-user `/home/<unixUsername>/.orb-missions/<missionId>` via `orb-privd` when `execUnixUser != ""`),
    fenced via `jobs.db` and contained in a transient `systemd-run --scope` unit (or `setsid` process group
    fallback) so all spawned descendants are terminated as soon as the top-level command exits. -/
def execClearedLeaseCommand
    (cfg : NodeConfig) (sqliteBackend : SqliteBackend) (missionId command : String)
    (nodeBootEpoch : UInt64 := 1)
    (postWaitSampleOverride? : Option ProcLivenessSample := none)
    (execUnixUser : String := "")
    (callerRole : String := "admin") :
    IO (Except String JVal) := do
  let execId ← newUuidV4
  let scratchDir ← match ← acquireExecFenceReceipt cfg.workDir sqliteBackend execId missionId nodeBootEpoch with
    | .ok sd => pure sd
    | .error fenceErr => return .error fenceErr
  if !execUnixUser.isEmpty then
    let logPath := (System.FilePath.mk cfg.workDir / "logs" / s!"sync-{execId}.log").toString
    try
      match ← ensureMissionUser cfg.privdSocket execUnixUser missionId callerRole cfg.adminOnly with
      | .error err => return .error s!"ensure_mission_user failed: {err}"
      | .ok _ =>
        let envPairs := #[
          ("SANDBOXED_MISSION_ID", missionId),
          ("SANDBOXED_REMOTE_EXECUTION", "1")
        ]
        match ← spawnUserJob cfg.privdSocket execUnixUser callerRole cfg.adminOnly
            execId missionId #["bash", "-lc", command] envPairs logPath (some cfg.maxJobSecs) with
        | .error err => return .error s!"spawn_user_job failed: {err}"
        | .ok _ =>
          let startEp ← OrbNode.Posix.nowEpoch
          let mut exitInt : Int := -1
          while true do
            match ← controlUserJob cfg.privdSocket "status" execId execUnixUser with
            | .ok st =>
              if st.done then
                exitInt := st.exitCode
                break
            | .error err =>
              discard <| controlUserJob cfg.privdSocket "kill" execId execUnixUser
              return .error err
            let nowEp ← OrbNode.Posix.nowEpoch
            if nowEp > startEp + max 1 cfg.maxJobSecs then
              discard <| controlUserJob cfg.privdSocket "kill" execId execUnixUser
              exitInt := 124
              break
            IO.sleep 50
          let outText ← match ← (IO.FS.readBinFile logPath).toBaseIO with
            | .ok raw =>
              let capped := if raw.size > syncExecOutputCapBytes then raw.extract 0 syncExecOutputCapBytes else raw
              let clean := trimIncompleteUtf8Suffix capped
              let mut t := decodeUtf8LossyPreservingValid clean
              if raw.size > syncExecOutputCapBytes then
                t := t ++ "\n[node output truncated to fit 16 MiB JSON limit]\n"
              pure t
            | .error _ => pure ""
          return .ok (.obj #[
            ("accepted", .bool true),
            ("exit_code", JVal.int exitInt),
            ("stdout", .str outText),
            ("stderr", .str "")
          ])
    finally
      try IO.FS.removeFile logPath catch _ => pure ()
      releaseExecFenceReceipt cfg.workDir sqliteBackend execId missionId scratchDir nodeBootEpoch
  let activeScopeRef ← IO.mkRef (none : Option SystemdScope)
  try
    let missionDir := (System.FilePath.mk cfg.workDir / missionId).toString
    IO.FS.createDirAll missionDir
    let mut envPairs ← prepareSharedMissionEnv cfg.workDir missionDir
    envPairs ← bindExecutionScratch envPairs scratchDir
    envPairs := mergeEnvPair envPairs "SANDBOXED_MISSION_ID" missionId
    let hasTimeout ← do
      let r ← (IO.Process.output { cmd := "timeout", args := #["--version"] }).toBaseIO
      pure (match r with | .ok o => o.exitCode == 0 | .error _ => false)
    let hasSetsid ← do
      let r ← (IO.Process.output { cmd := "setsid", args := #["--version"] }).toBaseIO
      pure (match r with | .ok o => o.exitCode == 0 | .error _ => false)
    let baseProg := if hasTimeout then "timeout" else "bash"
    let baseArgs :=
      if hasTimeout then #["-k", "5", s!"{max 1 cfg.maxJobSecs}s", "bash", "-lc", command]
      else #["-lc", command]
    let (wrappedProg, wrappedArgs, wrappedEnv, scope?) ←
      wrapWithSystemdScope cfg true execId (some cfg.maxJobSecs) baseProg baseArgs envPairs
    activeScopeRef.set scope?
    let out ←
      if scope?.isSome then
        let r ← runBoundedOutput {
          cmd := wrappedProg
          args := wrappedArgs
          cwd := some missionDir
          env := wrappedEnv.map (fun (k, v) => (k, some v))
        } scope? false
        pure r
      else
        let mut envArgs : Array String := #["-i"]
        for (k, v) in envPairs do
          envArgs := envArgs.push s!"{k}={v}"
        envArgs := envArgs ++ #[baseProg] ++ baseArgs
        let (spawnCmd, spawnArgs) :=
          if hasSetsid then ("setsid", #["env"] ++ envArgs)
          else ("env", envArgs)
        runBoundedOutput {
          cmd := spawnCmd
          args := spawnArgs
          cwd := some missionDir
        } none hasSetsid syncExecOutputCapBytes postWaitSampleOverride?
    return .ok (.obj #[
      ("accepted", .bool true),
      ("exit_code", JVal.int (Int.ofNat out.exitCode.toNat)),
      ("stdout", .str out.stdout),
      ("stderr", .str out.stderr)
    ])
  finally
    let verified ← match ← activeScopeRef.get with
      | some sc => stopSystemdScopeVerified sc
      | none => pure false
    releaseExecFenceReceipt cfg.workDir sqliteBackend execId missionId scratchDir nodeBootEpoch verified

/-- Single-threaded synchronous `POST /execute` helper (used by direct `handleRequest` tests). -/
def runSyncExecute
    (rt : NodeRuntime) (missionId command : String) (sideLane : Bool := false)
    (postWaitSampleOverride? : Option ProcLivenessSample := none)
    (execUnixUser : String := "")
    (callerRole : String := "admin") : IO (Nat × JVal) := do
  if sideLane then
    if activeSideCount rt >= rt.cfg.sideCapacity then
      return (429, .str "node side-lane capacity exhausted")
  else if activeRegularCount rt + rt.shrinkDebt >= rt.cfg.capacityTotal then
    return (429, .str "node capacity exhausted")
  match ← execClearedLeaseCommand rt.cfg rt.ledger.sqliteBackend missionId command rt.ledger.nodeBootEpoch
      postWaitSampleOverride? execUnixUser callerRole with
  | .ok resp => return (200, resp)
  | .error fenceErr => return (503, .str fenceErr)

end OrbNode.Runner
