/-
  OrbNode.AutoUpdate: Core-Driven Idle Auto-Updater, Automatic Rollback, & Declarative Harness CLI Bundle Sync.
  - Pure eligibility gates (`shouldApplyBinaryUpdate`, `shouldRollbackStartup`, `findDriftedCliHarnesses`).
  - Atomic binary swap keeping `.prev` backup (direct swap when writable, or `<stateDir>/bin/sandboxed-node`
    trampoline under `ProtectSystem=strict`).
  - Automatic rollback on startup crash or first-heartbeat timeout, quarantining the failed `sha256`
    and reporting the rollback reason to Core.
  - Declarative harness CLI bundle resync (`agy`, `claude`, `codex`, `opencode`) when idle and drifted.
  (`0 import Lean`, `0 sorryAx`).
-/
import OrbNode.ProcessState
import Std.Sync.Mutex
import LeanSys.Auth
import LeanSys.Posix
import OrbNetLeaf.TlsHttp
import OrbBin.PosixExt
import OrbBin.Json
import OrbBin.HttpClient
import OrbNode.Posix
import OrbNode.ReleaseArtifact

namespace OrbNode.AutoUpdate

open LeanSys.Auth
open OrbBin.PosixExt
open OrbBin.Json
open OrbBin.HttpClient

/-- Detect current host architecture via `uname -m`. -/
def detectHostArch : IO String := do
  if let some override ← getEnvNonEmpty "SANDBOXED_NODE_ARCH_OVERRIDE" then
    return normalizeArch override
  match ← (IO.Process.output { cmd := "uname", args := #["-m"] }).toBaseIO with
  | .ok out =>
    if out.exitCode == 0 then return normalizeArch out.stdout
    else return "x86_64"
  | .error _ => return "x86_64"

structure BinaryReleaseSpec where
  name      : String
  sha256    : String
  url       : String
  sizeBytes : UInt64 := 0
  arch      : String := "x86_64"
  deriving Repr, BEq, Inhabited

structure CliHarnessSpec where
  name    : String
  bin     : String
  version : String
  url     : String := ""
  sha256  : String := ""
  format  : String := "raw"
  entry   : String := ""
  deriving Repr, BEq, Inhabited

structure CliBundleManifest where
  profile      : String := "default"
  version      : String := ""
  bundleUrl    : String := ""
  bundleSha256 : String := ""
  harnesses    : Array CliHarnessSpec := #[]
  deriving Repr, BEq, Inhabited

structure ReleaseManifest where
  version           : Nat := 1
  buildSha          : String := ""
  nodeBinary?       : Option BinaryReleaseSpec := none
  privdBinary?      : Option BinaryReleaseSpec := none
  cliBundle?        : Option CliBundleManifest := none
  cordoned          : Bool := false
  forceCliSync      : Bool := false
  startupWindowSecs : UInt64 := 90
  deriving Repr, BEq, Inhabited

private def parseBinarySpec? (name : String) (v : JVal) : Option BinaryReleaseSpec := do
  let sha ← v.fieldStr? "sha256"
  let url ← v.fieldStr? "url"
  let shaClean := sha.trimAscii.toString.toLower
  guard (isValidSha256Hex shaClean && !url.trimAscii.toString.isEmpty)
  return {
    name := name
    sha256 := shaClean
    url := url.trimAscii.toString
    sizeBytes := (v.fieldUInt64? "size_bytes").getD 0
    arch := normalizeArch ((v.fieldStr? "arch").getD "x86_64")
  }

def ReleaseManifest.fromJson? (root : JVal) : Option ReleaseManifest := do
  let m := (root.field? "release_manifest").getD root
  let ver := (m.fieldNat? "version").getD 1
  let buildSha := (m.fieldStr? "build_sha").getD ""
  let bins? := m.field? "binaries"
  let nodeBin? := bins?.bind (·.field? "sandboxed-node") >>= parseBinarySpec? "sandboxed-node"
  let privdBin? := bins?.bind (·.field? "orb-privd") >>= parseBinarySpec? "orb-privd"
  let cliBundle? : Option CliBundleManifest :=
    match m.field? "cli_bundle" with
    | some cb =>
      let prof := (cb.fieldStr? "profile").getD "default"
      let cbVer := (cb.fieldStr? "version").getD ""
      let bUrl := (cb.fieldStr? "bundle_url").getD ""
      let bSha := ((cb.fieldStr? "bundle_sha256").getD "").trimAscii.toString.toLower
      let harnesses : Array CliHarnessSpec :=
        match cb.field? "harnesses" >>= JVal.asObj? with
        | some pairs =>
          pairs.filterMap fun (hName, hv) =>
            match hv.fieldStr? "version" with
            | some hVer =>
              let vClean := hVer.trimAscii.toString
              if vClean.isEmpty then none
              else some {
                name := hName
                bin := ((hv.fieldStr? "bin").filter (!·.isEmpty)).getD hName
                version := vClean
                url := ((hv.fieldStr? "url").getD "").trimAscii.toString
                sha256 := ((hv.fieldStr? "sha256").getD "").trimAscii.toString.toLower
                format := ((hv.fieldStr? "format").filter (!·.isEmpty)).getD "raw"
                entry := ((hv.fieldStr? "entry").getD "").trimAscii.toString
              }
            | none => none
        | none => #[]
      if harnesses.isEmpty && bUrl.isEmpty then none
      else some { profile := prof, version := cbVer, bundleUrl := bUrl, bundleSha256 := bSha, harnesses }
    | none => none
  let cordoned := (root.fieldBool? "cordoned").orElse (fun _ => m.fieldBool? "cordoned") |>.getD false
  let forceCliSync := (root.fieldBool? "force_cli_sync").orElse (fun _ => m.fieldBool? "force_cli_sync") |>.getD false
  let winSecs := max 10 ((m.fieldUInt64? "startup_window_secs").getD 90)
  return {
    version := ver
    buildSha := buildSha
    nodeBinary? := nodeBin?
    privdBinary? := privdBin?
    cliBundle? := cliBundle?
    cordoned := cordoned
    forceCliSync := forceCliSync
    startupWindowSecs := winSecs
  }

structure PendingUpdate where
  targetSha256      : String
  prevSha256        : String
  binaryPath        : String
  prevBinaryPath    : String
  stagedMode        : Bool := false
  startedAt         : UInt64 := 0
  startupWindowSecs : UInt64 := 90
  bootAttempts      : Nat := 0
  deriving Repr, BEq, Inhabited

structure AutoUpdateState where
  pending?           : Option PendingUpdate := none
  quarantinedSha256? : Option String := none
  lastRollbackReason? : Option String := none
  lastRollbackAt?    : Option UInt64 := none
  lastUpdateAt?      : Option UInt64 := none
  lastSyncedCliVer?  : Option String := none
  lastError?         : Option String := none
  deriving Repr, BEq, Inhabited

private def optStrJson (v? : Option String) : JVal :=
  match v? with | some s => .str s | none => .null

private def optU64Json (v? : Option UInt64) : JVal :=
  match v? with | some n => .uint64 n | none => .null

def PendingUpdate.toJson (p : PendingUpdate) : JVal :=
  .obj #[
    ("target_sha256", .str p.targetSha256),
    ("prev_sha256", .str p.prevSha256),
    ("binary_path", .str p.binaryPath),
    ("prev_binary_path", .str p.prevBinaryPath),
    ("staged_mode", .bool p.stagedMode),
    ("started_at", .uint64 p.startedAt),
    ("startup_window_secs", .uint64 p.startupWindowSecs),
    ("boot_attempts", .nat p.bootAttempts)
  ]

def PendingUpdate.fromJson? (v : JVal) : Option PendingUpdate := do
  let targetSha ← v.fieldStr? "target_sha256"
  let binPath ← v.fieldStr? "binary_path"
  guard (isValidSha256Hex targetSha && !binPath.isEmpty)
  return {
    targetSha256 := targetSha
    prevSha256 := (v.fieldStr? "prev_sha256").getD ""
    binaryPath := binPath
    prevBinaryPath := (v.fieldStr? "prev_binary_path").getD (binPath ++ ".prev")
    stagedMode := (v.fieldBool? "staged_mode").getD false
    startedAt := (v.fieldUInt64? "started_at").getD 0
    startupWindowSecs := max 10 ((v.fieldUInt64? "startup_window_secs").getD 90)
    bootAttempts := (v.fieldNat? "boot_attempts").getD 0
  }

def AutoUpdateState.toJson (st : AutoUpdateState) : JVal :=
  let statusStr :=
    if st.pending?.isSome then "pending_confirm"
    else if st.lastError?.isSome then "error"
    else if st.lastRollbackReason?.isSome &&
            st.lastRollbackAt?.getD 0 >= st.lastUpdateAt?.getD 0 then "rolled_back"
    else "idle"
  .obj #[
    ("status", .str statusStr),
    ("pending", match st.pending? with | some p => p.toJson | none => .null),
    ("quarantined_sha256", optStrJson st.quarantinedSha256?),
    ("rollback_reason", optStrJson st.lastRollbackReason?),
    ("last_rollback_at", optU64Json st.lastRollbackAt?),
    ("last_update_at", optU64Json st.lastUpdateAt?),
    ("cli_bundle_version", optStrJson st.lastSyncedCliVer?),
    ("last_error", optStrJson st.lastError?)
  ]

def AutoUpdateState.fromJson (v : JVal) : AutoUpdateState :=
  {
    pending? := v.field? "pending" >>= PendingUpdate.fromJson?
    quarantinedSha256? := (v.fieldStr? "quarantined_sha256").filter (!·.isEmpty)
    lastRollbackReason? := (v.fieldStr? "rollback_reason").filter (!·.isEmpty)
    lastRollbackAt? := v.fieldUInt64? "last_rollback_at"
    lastUpdateAt? := v.fieldUInt64? "last_update_at"
    lastSyncedCliVer? := (v.fieldStr? "cli_bundle_version").filter (!·.isEmpty)
    lastError? := (v.fieldStr? "last_error").filter (!·.isEmpty)
  }

def defaultStateDir (workDir : String) : IO String := do
  if let some override ← getEnvNonEmpty "SANDBOXED_NODE_UPDATE_STATE_DIR" then
    return override
  return (System.FilePath.mk workDir / ".auto-update").toString

def stateFilePath (stateDir : String) : System.FilePath :=
  System.FilePath.mk stateDir / "auto_update_state.json"

def stagedBinaryPath (stateDir : String) : System.FilePath :=
  System.FilePath.mk stateDir / "bin" / "sandboxed-node"

def managedToolsBinDir (stateDir : String) : String :=
  (System.FilePath.mk stateDir / "tools" / "bin").toString

def loadAutoUpdateState (stateDir : String) : IO AutoUpdateState := do
  let fp := stateFilePath stateDir
  if !(← fp.pathExists) then return {}
  match ← (IO.FS.readFile fp).toBaseIO with
  | .error _ => return {}
  | .ok raw =>
    match OrbBin.Json.parse raw with
    | .ok jv => return AutoUpdateState.fromJson jv
    | .error _ => return {}

def saveAutoUpdateState (stateDir : String) (st : AutoUpdateState) : IO Unit := do
  let dir := System.FilePath.mk stateDir
  discard <| (IO.FS.createDirAll dir).toBaseIO
  let fp := stateFilePath stateDir
  let nonce ← newUuidV4
  let tmp := System.FilePath.mk s!"{fp.toString}.{nonce}.tmp"
  let payload := (renderCompact st.toJson) ++ "\n"
  match ← (IO.FS.writeFile tmp payload).toBaseIO with
  | .error _ => pure ()
  | .ok () =>
    if let .error _ ← (IO.FS.rename tmp fp).toBaseIO then
      discard <| (IO.FS.removeFile tmp).toBaseIO

/-! ### Pure Update & Rollback Decision Gates -/

/-- True iff the node is idle, uncordoned, not quarantined for `targetSha`, has no pending
    unconfirmed update, and `currentSha != targetSha`. -/
def shouldApplyBinaryUpdate
    (enabled : Bool)
    (runningJobs queuedJobs : Nat)
    (cordoned : Bool)
    (currentSha targetSha : String)
    (state : AutoUpdateState) : Bool :=
  enabled &&
  runningJobs == 0 &&
  queuedJobs == 0 &&
  !cordoned &&
  state.pending?.isNone &&
  isValidSha256Hex targetSha &&
  currentSha.toLower != targetSha.toLower &&
  state.quarantinedSha256?.map String.toLower != some targetSha.toLower

/-- True when drifted harness CLIs should sync on this heartbeat.
    Unlike a `sandboxed-node` daemon binary swap (which restarts the process and waits for idle),
    harness CLIs extract into versioned directories and atomically swap symlinks, so active or
    queued jobs never block CLI bundle updates. `forceCliSync` overrides cordon and `enabled=false`. -/
def shouldSyncCliBundle (enabled effCordoned forceCliSync : Bool) : Bool :=
  (enabled && !effCordoned) || forceCliSync

/-- Determine whether a pending update must roll back immediately.
    - If `bootAttempts >= 1` during startup trampoline, the new binary crashed before its first heartbeat.
    - If `nowSec >= startedAt + startupWindowSecs` and `!firstHbConfirmed`, the startup window timed out. -/
def shouldRollbackStartup
    (pending : PendingUpdate)
    (nowSec : UInt64)
    (firstHbConfirmed : Bool)
    (isStartupPhase : Bool := false) : Option String :=
  if firstHbConfirmed then none
  else if isStartupPhase && pending.bootAttempts >= 1 then
    some "startup_crash_before_heartbeat"
  else if pending.startedAt > 0 && nowSec ≥ pending.startedAt + pending.startupWindowSecs then
    some "startup_heartbeat_timeout"
  else none

/-- Return all CLI harnesses whose reported version is missing or drifts from `manifest`. -/
def findDriftedCliHarnesses
    (manifest : CliBundleManifest)
    (reportedVersions : Array (String × String)) : Array CliHarnessSpec :=
  manifest.harnesses.filter fun spec =>
    match reportedVersions.find? (fun (k, _) => k == spec.name || k == spec.bin) with
    | none => true
    | some (_, repVer) => !cliVersionMatches repVer spec.version

/-! ### Local CLI Version Probe (TTL-Cached) -/

def invalidateCliVersionCache : IO Unit := do
  cliVersionEpoch.modify (· + 1)
  cliVersionCache.atomically (set ((0 : UInt64), (#[] : Array (String × String))))

/-- Prune only legacy shell wrappers with missing targets. A tested
    generation must keep its explicit launcher for admission and repair. -/
def pruneBrokenManagedWrapper (cand : System.FilePath) (bin : String) : IO Bool := do
  let .ok md ← cand.metadata.toBaseIO | return false
  if md.type == .dir || md.byteSize == 0 || md.byteSize > 1024 then return false
  let .ok txt ← (IO.FS.readFile cand).toBaseIO | return false
  if !txt.startsWith "#!/bin/sh\nV=" then return false
  let lines := txt.splitOn "\n"
  let vLine := (lines[1]?).getD ""
  if !vLine.startsWith "V=" then return false
  let vDir := (vLine.drop 2).trimAscii.toString
  if vDir.isEmpty then return false
  let targetBin := System.FilePath.mk vDir / "bin" / bin
  if ← targetBin.pathExists then return false
  -- Promotion can replace the wrapper after the initial read. Recheck
  -- under its lock before unlinking, including when a job triggers pruning.
  let .ok lock ← (IO.FS.Handle.mk (cand.toString ++ ".install.lock") .append).toBaseIO | return false
  let .ok true ← lock.tryLock.toBaseIO | return false
  try
    let .ok current ← (IO.FS.readFile cand).toBaseIO | return false
    if current != txt || (← targetBin.pathExists) then return false
    let .ok () ← (IO.FS.removeFile cand).toBaseIO | return false
    IO.eprintln s!"[sandboxed-node] auto-update: pruned stale wrapper {cand} (missing {targetBin})"
    return true
  finally
    discard <| lock.unlock.toBaseIO

private def resolveCliBinPath? (stateDir bin : String) : IO (Option String) := do
  let managedBin := managedToolsBinDir stateDir
  let mut dirs : Array String := #[managedBin]
  if let some envPath ← IO.getEnv "PATH" then
    for d in envPath.splitOn ":" do
      let clean := d.trimAscii.toString
      if !clean.isEmpty && !dirs.contains clean then
        dirs := dirs.push clean
  for d in #["/opt/orb/bin", "/opt/sandboxed-tools/bin", "/opt/orb-tools/bin", "/usr/local/bin", "/usr/bin", "/bin"] do
    if !dirs.contains d then dirs := dirs.push d
  for d in dirs do
    let cand := System.FilePath.mk d / bin
    if d == managedBin then
      if ← pruneBrokenManagedWrapper cand bin then continue
    if (← cand.pathExists) && !(← cand.isDir) then
      return some cand.toString
  return none

def cliVersionsToJson (vers : Array (String × String)) : JVal :=
  .obj (vers.map fun (k, v) => (k, if v.isEmpty then .null else .str v))

/-! ### Atomic Binary Swap & Rollback -/

private def canWriteDir (dir : System.FilePath) : IO Bool := do
  let nonce ← newUuidV4
  let probe := dir / s!".orb-write-probe-{nonce}"
  match ← (IO.FS.writeFile probe "ok").toBaseIO with
  | .ok () =>
    discard <| (IO.FS.removeFile probe).toBaseIO
    return true
  | .error _ => return false

/-- Choose the binary installation path: explicit override if set, else current executable if its
    parent directory is writable, else `<stateDir>/bin/sandboxed-node` (staged trampoline mode). -/
def resolveInstallTarget (stateDir : String) : IO (String × Bool) := do
  if let some override ← getEnvNonEmpty "SANDBOXED_NODE_UPDATE_BIN_PATH" then
    return (override, false)
  if let .ok appP ← (IO.appPath).toBaseIO then
    if let some par := appP.parent then
      if ← canWriteDir par then
        return (appP.toString, false)
  let staged := stagedBinaryPath stateDir
  if let some par := staged.parent then
    discard <| (IO.FS.createDirAll par).toBaseIO
  return (staged.toString, true)

private def streamCopyFile (src dst : System.FilePath) : IO (Except String Unit) := do
  let .ok hIn ← (IO.FS.Handle.mk src .read).toBaseIO
    | return .error s!"open source file {src} failed"
  let .ok hOut ← (IO.FS.Handle.mk dst .write).toBaseIO
    | return .error s!"open destination file {dst} failed"
  while true do
    let .ok chunk ← (hIn.read 65536).toBaseIO
      | return .error s!"read source file {src} failed"
    if chunk.isEmpty then break
    let .ok () ← (hOut.write chunk).toBaseIO
      | return .error s!"write destination file {dst} failed"
  let .ok () ← (hOut.flush).toBaseIO
    | return .error s!"flush destination file {dst} failed"
  return .ok ()

/-- Atomically write `bytes` with mode `0755` to `dstPath`, backing up any existing `dstPath` to `prevPath`. -/
def atomicSwapExecutable (dstPath prevPath : String) (bytes : ByteArray)
    (backupCurrent : Bool := true) : IO (Except String Unit) := do
  let dst := System.FilePath.mk dstPath
  let prev := System.FilePath.mk prevPath
  if let some par := dst.parent then
    if let .error e ← (IO.FS.createDirAll par).toBaseIO then
      return .error s!"createDirAll failed: {e}"
  let nonce ← newUuidV4
  let tmpNew := System.FilePath.mk s!"{dstPath}.new.{nonce}"
  if let .error e ← (IO.FS.writeBinFile tmpNew bytes).toBaseIO then
    return .error s!"write staged binary failed: {e}"
  let tmpPrev := System.FilePath.mk s!"{prevPath}.tmp.{nonce}"
  try
    if (← chmod tmpNew.toString 0o755) != 0 then
      throw (IO.userError "staged launcher chmod failed")
    if backupCurrent && (← dst.pathExists) then
      IO.FS.writeBinFile tmpPrev (← IO.FS.readBinFile dst)
      if (← chmod tmpPrev.toString 0o755) != 0 then
        throw (IO.userError "backup launcher chmod failed")
      IO.FS.rename tmpPrev prev
  catch e =>
    discard <| (IO.FS.removeFile tmpPrev).toBaseIO
    discard <| (IO.FS.removeFile tmpNew).toBaseIO
    return .error s!"launcher staging failed: {e}"
  match ← (IO.FS.rename tmpNew dst).toBaseIO with
  | .ok () => return .ok ()
  | .error e =>
    discard <| (IO.FS.removeFile tmpNew).toBaseIO
    return .error s!"atomic binary swap failed: {e}"

private def probeNodeStartup (path : String) : IO (Except String Unit) := do
  -- Some older nodes treat unknown options as daemon startup. Keep those
  -- processes away from the boot journal, enrollment and the live ledger.
  let runProbe := fun (flag : String) => IO.Process.output {
    cmd := "timeout", args := #["-k", "2s", "10s", path, flag]
    env := #[("SANDBOXED_NODE_AUTO_UPDATE", some "0"),
             ("SANDBOXED_NODE_DIAL_CORE_URL", none), ("SANDBOXED_NODE_TOKEN", none)]
  }
  try
    let mut out ← runProbe "--preflight-startup"
    let unsupported := (out.stderr.splitOn "\n").any fun line =>
      let msg := ((line.toLower.replace "'" "").replace "\"" "").trimAscii.toString
      #["unrecognized option", "unknown option", "unrecognized arguments:"].any fun phrase =>
        let diagnostic := phrase ++ " --preflight-startup"
        msg == diagnostic || msg.endsWith (": " ++ diagnostic)
    if (out.exitCode == 1 || out.exitCode == 2) && unsupported then
      out ← runProbe "--version"
    if out.exitCode != 0 then
      return .error s!"node startup probe failed with exit {out.exitCode}"
    return .ok ()
  catch e =>
    return .error s!"node startup probe failed: {e}"

/-- Atomically install executable file `srcPath` with mode `0755` to `dstPath` in constant memory,
    backing up any existing `dstPath` to `prevPath`. -/
def atomicSwapExecutableFromFile (dstPath prevPath srcPath : String)
    (probeNode : Bool := false) (expectedCliVersion : Option String := none) : IO (Except String Unit) := do
  let dst := System.FilePath.mk dstPath
  let prev := System.FilePath.mk prevPath
  if let some par := dst.parent then
    if let .error e ← (IO.FS.createDirAll par).toBaseIO then
      return .error s!"createDirAll failed: {e}"
  let nonce ← newUuidV4
  let tmpNew := System.FilePath.mk s!"{dstPath}.new.{nonce}"
  if let .error e ← streamCopyFile (System.FilePath.mk srcPath) tmpNew then
    discard <| (IO.FS.removeFile tmpNew).toBaseIO
    return .error s!"write staged binary failed: {e}"
  if (← chmod tmpNew.toString 0o755) != 0 then
    discard <| (IO.FS.removeFile tmpNew).toBaseIO
    return .error "staged binary chmod failed"
  -- A loader failure or SIGILL in initialization can precede the first
  -- bootAttempts write. Probe the actual executable on its destination
  -- filesystem before touching either the live node or its rollback copy.
  if probeNode then
    if let .error e ← probeNodeStartup tmpNew.toString then
      discard <| (IO.FS.removeFile tmpNew).toBaseIO
      return .error e
  if let some expected := expectedCliVersion then
    let actual ← probeCliVersion tmpNew.toString
    unless cliVersionMatches actual expected do
      discard <| (IO.FS.removeFile tmpNew).toBaseIO
      return .error s!"staged CLI failed --version or did not match {expected}"
  -- A partial backup must never replace .prev or permit promotion.
  if ← dst.pathExists then
    let tmpPrev := System.FilePath.mk s!"{prevPath}.tmp.{nonce}"
    try
      if let .error e ← streamCopyFile dst tmpPrev then
        throw (IO.userError s!"copy failed: {e}")
      if (← chmod tmpPrev.toString 0o755) != 0 then
        throw (IO.userError "chmod failed")
      IO.FS.rename tmpPrev prev
    catch e =>
      discard <| (IO.FS.removeFile tmpPrev).toBaseIO
      discard <| (IO.FS.removeFile tmpNew).toBaseIO
      return .error s!"backup .prev failed: {e}"
  match ← (IO.FS.rename tmpNew dst).toBaseIO with
  | .ok () => return .ok ()
  | .error e =>
    discard <| (IO.FS.removeFile tmpNew).toBaseIO
    return .error s!"atomic binary swap failed: {e}"

/-- Restore `.prev` over `pending.binaryPath` (or remove staged binary if no `.prev`),
    quarantine `pending.targetSha256`, and persist the rollback reason in `auto_update_state.json`. -/
def rollbackPendingUpdate (stateDir : String) (state : AutoUpdateState) (pending : PendingUpdate) (reason : String) : IO AutoUpdateState := do
  let nowSec ← OrbNode.Posix.nowEpoch
  let dst := System.FilePath.mk pending.binaryPath
  let prev := System.FilePath.mk pending.prevBinaryPath
  if ← prev.pathExists then
    if let .ok prevBytes ← (IO.FS.readBinFile prev).toBaseIO then
      let nonce ← newUuidV4
      let tmp := System.FilePath.mk s!"{pending.binaryPath}.rollback.{nonce}"
      if let .ok () ← (IO.FS.writeBinFile tmp prevBytes).toBaseIO then
        let _ ← chmod tmp.toString 0o755
        if let .error _ ← (IO.FS.rename tmp dst).toBaseIO then
          discard <| (IO.FS.removeFile tmp).toBaseIO
  else if pending.stagedMode then
    discard <| (IO.FS.removeFile dst).toBaseIO
  let next : AutoUpdateState := {
    state with
    pending? := none
    quarantinedSha256? := some pending.targetSha256
    lastRollbackReason? := some reason
    lastRollbackAt? := some nowSec
    lastError? := some s!"rollback:{reason}"
  }
  saveAutoUpdateState stateDir next
  IO.eprintln s!"[sandboxed-node] auto-update rolled back target={pending.targetSha256} reason={reason}"
  return next

/-- Mark the first heartbeat confirmed, committing any pending binary update. -/
def confirmFirstHeartbeat (stateDir : String) : IO Unit := do
  let st ← loadAutoUpdateState stateDir
  if let some _ := st.pending? then
    let nowSec ← OrbNode.Posix.nowEpoch
    let next : AutoUpdateState := {
      st with
      pending? := none
      lastUpdateAt? := some nowSec
      lastError? := none
    }
    saveAutoUpdateState stateDir next
    IO.eprintln "[sandboxed-node] auto-update confirmed after first heartbeat"

inductive StartupAction where
  | normal
  | rolledBack (reason : String)
  | trampoline (binaryPath : String)
  deriving Repr, BEq

/-- Startup hook invoked in `Main.lean` before binding `:3088`:
    1. Detects crash-before-heartbeat (`bootAttempts >= 1`) and immediately rolls back to `.prev`.
    2. Trampolines into `<stateDir>/bin/sandboxed-node` when staged binary exists and differs from self.
    3. Records `bootAttempts := 1` when launching a pending update binary so a subsequent crash triggers rollback. -/
def handleStartupUpdateCheck (stateDir : String) : IO StartupAction := do
  let st ← loadAutoUpdateState stateDir
  let nowSec ← OrbNode.Posix.nowEpoch
  if let some p := st.pending? then
    if let some reason := shouldRollbackStartup p nowSec false true then
      let _ ← rollbackPendingUpdate stateDir st p reason
      return .rolledBack reason
  let staged := stagedBinaryPath stateDir
  if ← staged.pathExists then
    let selfStr := match ← (IO.appPath).toBaseIO with
      | .ok p => p.toString
      | .error _ => ""
    let stagedStr := staged.toString
    if !selfStr.isEmpty && selfStr != stagedStr then
      let sf ← statPath stagedStr
      if sf.exists_ && sf.isReg && (sf.mode &&& 0o111) != 0 then
        -- Do not trampoline into a quarantined binary
        let stagedSha := match ← (IO.FS.readBinFile staged).toBaseIO with
          | .ok b => bytesToHexLower (sha256Bytes b)
          | .error _ => ""
        if !stagedSha.isEmpty && st.quarantinedSha256? != some stagedSha then
          return .trampoline stagedStr
  if let some p := st.pending? then
    let bumped : AutoUpdateState := { st with pending? := some { p with bootAttempts := p.bootAttempts + 1 } }
    saveAutoUpdateState stateDir bumped
  return .normal

private def resolveUrlAgainstCore (coreUrl url : String) : String :=
  if url.startsWith "http://" || url.startsWith "https://" then url
  else
    let base := stripTrailingSlash coreUrl
    let path := if url.startsWith "/" then url else "/" ++ url
    base ++ path

/-- Maximum streamed download budget for `sandboxed-node` binary updates (`256 MiB`). -/
def binaryDownloadMaxBytes : Nat := 256 * 1024 * 1024

/-- Maximum streamed download budget for harness CLI bundles such as `claude` (`512 MiB`). -/
def cliDownloadMaxBytes : Nat := 512 * 1024 * 1024

private inductive StreamReadChunk where
  | data (bytes : ByteArray)
  | cleanEof
  | unauthEof
  | timeout
  | err (msg : String)

private def isRedirectStatus (status : Nat) : Bool :=
  status == 301 || status == 302 || status == 303 || status == 307 || status == 308

private def streamHttpResponseToFile
    (readNext : UInt32 → IO StreamReadChunk)
    (destPath : String)
    (timeoutMs : UInt32)
    (maxBodyBytes : Nat) : IO (Except String (Nat × Array (String × String) × Nat)) := do
  let totalMs := if timeoutMs == 0 then 30000 else timeoutMs.toNat
  let deadlineMs := (← IO.monoMsNow) + totalMs
  let nextStepTimeout : IO (Option UInt32) := do
    let now ← IO.monoMsNow
    if now ≥ deadlineMs then return none
    let rem := deadlineMs - now
    let clamped := Nat.min rem 60000
    return some (Nat.max 1 clamped).toUInt32
  let mut hdrAcc := ByteArray.empty
  let mut parsedHead? : Option (Nat × Array (String × String) × Bool × Option Nat × ByteArray) := none
  while parsedHead?.isNone do
    let some stepTmo ← nextStepTimeout
      | return .error s!"download timed out after {totalMs}ms waiting for response headers"
    match ← readNext stepTmo with
    | .data chunk =>
      if !chunk.isEmpty then
        hdrAcc := hdrAcc ++ chunk
        match OrbNetLeaf.TlsHttp.extractStreamingResponseHeadEx? hdrAcc with
        | .error e => return .error e
        | .ok none => pure ()
        | .ok (some head) => parsedHead? := some head
    | .cleanEof | .unauthEof =>
      return .error "truncated HTTP download response headers"
    | .timeout =>
      return .error "download timed out waiting for response headers"
    | .err msg =>
      return .error msg
  let some (statusNat, parsedHdrs, isChunked, contentLen?, bodyTail) := parsedHead?
    | return .error "missing parsed HTTP download response headers"
  if isRedirectStatus statusNat &&
      parsedHdrs.any (fun (k, _) => k.toLower == "location") then
    return .ok (statusNat, parsedHdrs, 0)
  if statusNat < 200 || statusNat ≥ 300 then
    return .ok (statusNat, parsedHdrs, 0)
  if statusNat == 204 || statusNat == 304 then
    return .ok (statusNat, parsedHdrs, 0)
  if !isChunked then
    if let some cl := contentLen? then
      if cl > maxBodyBytes then
        return .error s!"download response exceeded maxRespBytes budget ({maxBodyBytes})"
  let .ok hOut ← (IO.FS.Handle.mk destPath .write).toBaseIO
    | return .error s!"failed to open download destination `{destPath}`"
  let mut written : Nat := 0
  if isChunked then
    let mut chunkSt : OrbNetLeaf.TlsHttp.ChunkedStreamState := .readSizeLine ByteArray.empty
    let mut done := false
    if !bodyTail.isEmpty then
      match OrbNetLeaf.TlsHttp.stepChunkedStream chunkSt bodyTail with
      | .error e => return .error e
      | .ok (dec, st', fin) =>
        chunkSt := st'
        done := fin
        if written + dec.size > maxBodyBytes then
          return .error s!"download response exceeded maxRespBytes budget ({maxBodyBytes})"
        if !dec.isEmpty then
          if let .error e ← (hOut.write dec).toBaseIO then
            return .error s!"write download file failed: {e}"
          written := written + dec.size
    while !done do
      let some stepTmo ← nextStepTimeout
        | return .error s!"download timed out after {totalMs}ms"
      match ← readNext stepTmo with
      | .data chunk =>
        if !chunk.isEmpty then
          match OrbNetLeaf.TlsHttp.stepChunkedStream chunkSt chunk with
          | .error e => return .error e
          | .ok (dec, st', fin) =>
            chunkSt := st'
            done := fin
            if written + dec.size > maxBodyBytes then
              return .error s!"download response exceeded maxRespBytes budget ({maxBodyBytes})"
            if !dec.isEmpty then
              if let .error e ← (hOut.write dec).toBaseIO then
                return .error s!"write download file failed: {e}"
              written := written + dec.size
      | .cleanEof | .unauthEof =>
        return .error "truncated chunked download response"
      | .timeout =>
        return .error "download read timed out"
      | .err msg =>
        return .error msg
  else
    match contentLen? with
    | some cl =>
      if !bodyTail.isEmpty && written < cl then
        let take := Nat.min (cl - written) bodyTail.size
        let slice := bodyTail.extract 0 take
        if let .error e ← (hOut.write slice).toBaseIO then
          return .error s!"write download file failed: {e}"
        written := written + slice.size
      while written < cl do
        let some stepTmo ← nextStepTimeout
          | return .error s!"download timed out after {totalMs}ms"
        match ← readNext stepTmo with
        | .data chunk =>
          if !chunk.isEmpty then
            let take := Nat.min (cl - written) chunk.size
            let slice := chunk.extract 0 take
            if let .error e ← (hOut.write slice).toBaseIO then
              return .error s!"write download file failed: {e}"
            written := written + slice.size
        | .cleanEof | .unauthEof =>
          return .error s!"truncated download response ({written}/{cl} bytes)"
        | .timeout =>
          return .error "download read timed out"
        | .err msg =>
          return .error msg
    | none =>
      if !bodyTail.isEmpty then
        if written + bodyTail.size > maxBodyBytes then
          return .error s!"download response exceeded maxRespBytes budget ({maxBodyBytes})"
        if let .error e ← (hOut.write bodyTail).toBaseIO then
          return .error s!"write download file failed: {e}"
        written := written + bodyTail.size
      let mut done := false
      while !done do
        let some stepTmo ← nextStepTimeout
          | return .error s!"download timed out after {totalMs}ms"
        match ← readNext stepTmo with
        | .data chunk =>
          if !chunk.isEmpty then
            if written + chunk.size > maxBodyBytes then
              return .error s!"download response exceeded maxRespBytes budget ({maxBodyBytes})"
            if let .error e ← (hOut.write chunk).toBaseIO then
              return .error s!"write download file failed: {e}"
            written := written + chunk.size
        | .cleanEof =>
          done := true
        | .unauthEof =>
          return .error "unauthenticated TLS EOF on close-delimited download response"
        | .timeout =>
          return .error "download read timed out"
        | .err msg =>
          return .error msg
  if let .error e ← (hOut.flush).toBaseIO then
    return .error s!"flush download file failed: {e}"
  return .ok (statusNat, parsedHdrs, written)

private def downloadToFileOnce
    (rawUrl : String)
    (headers : Array (String × String))
    (destPath : String)
    (timeoutMs : UInt32)
    (maxBodyBytes : Nat) : IO (Except String (Nat × Array (String × String) × Nat)) := do
  let parsed ← match parseUrl rawUrl with
    | .ok p => pure p
    | .error e => return .error e
  if parsed.isHttps then
    let connectTimeoutMs : UInt32 := if timeoutMs == 0 || timeoutMs > 15000 then 15000 else timeoutMs
    let sess ← match ← OrbNetLeaf.TlsHttp.openHttps11Stream "GET" parsed.host parsed.port parsed.pathQuery headers ByteArray.empty true connectTimeoutMs with
      | .ok s => pure s
      | .error e => return .error e
    let lastTmoRef ← IO.mkRef (0 : UInt32)
    let readNext : UInt32 → IO StreamReadChunk := fun stepTmo => do
      let prevTmo ← lastTmoRef.get
      let argTmo : UInt32 :=
        if prevTmo == 0 || stepTmo + 1000 < prevTmo || stepTmo > prevTmo then stepTmo else 0
      if argTmo != 0 then lastTmoRef.set stepTmo
      match ← OrbNetLeaf.TlsHttp.readTlsSessionChunk sess 65536 argTmo with
      | .chunk c => return .data c
      | .closeNotify => return .cleanEof
      | .tcpEof => return .unauthEof
      | .timeout => return .timeout
      | .transportError => return .err s!"TLS read failed from {parsed.host}:{parsed.port}"
    try
      let res ← streamHttpResponseToFile readNext destPath timeoutMs maxBodyBytes
      if res.isOk then return res
      discard <| (IO.FS.removeFile destPath).toBaseIO
      return res
    finally
      OrbNetLeaf.TlsHttp.closeTlsSession sess
  else
    let reqWire ← match OrbNetLeaf.TlsHttp.buildOutboundHttp11Request "GET" parsed.hostHeader parsed.pathQuery headers ByteArray.empty with
      | .ok w => pure w
      | .error e => return .error e
    let connectTimeoutMs : UInt32 := if timeoutMs > 0 && timeoutMs < 10000 then timeoutMs else 10000
    let fd ← match ← OrbNetLeaf.TlsHttp.tcpConnectTimed parsed.connectHost parsed.port connectTimeoutMs with
      | .ok f => pure f
      | .error .eagain =>
        return .error s!"HTTP connect timed out after {connectTimeoutMs}ms to {parsed.connectHost}:{parsed.port}"
      | .error e =>
        return .error s!"HTTP connect failed to {parsed.connectHost}:{parsed.port}: {e}"
    try
      match ← LeanSys.Posix.writeAll fd reqWire with
      | .error e =>
        return .error s!"HTTP write failed to {parsed.connectHost}:{parsed.port}: {e}"
      | .ok _ => pure ()
      let readNext : UInt32 → IO StreamReadChunk := fun stepTmo => do
        match ← OrbBin.PosixExt.readSocketTimed fd 65536 stepTmo with
        | .bytes c => return .data c
        | .eof => return .cleanEof
        | .timeout => return .timeout
        | .fatal code => return .err s!"HTTP read error ({code}) from {parsed.connectHost}:{parsed.port}"
      let res ← streamHttpResponseToFile readNext destPath timeoutMs maxBodyBytes
      if res.isOk then return res
      discard <| (IO.FS.removeFile destPath).toBaseIO
      return res
    finally
      discard <| LeanSys.Posix.closeFd fd

/-- Stream an HTTP/1.1 or HTTPS `GET` response directly to `destPath` while enforcing `maxBodyBytes`
    and following up to `maxRedirects` (`301/302/303/307/308`) hops. Cross-origin hops strip
    `Authorization` and `Cookie`. Unlike buffered `httpsRequest` (capped at 64 MiB by
    `verifyOutboundRequest`), this streams chunks over `openHttps11Stream` in constant memory so
    large harness CLI archives (e.g. `claude` > 64 MiB) succeed over HTTPS while keeping small
    buffered API JSON caps tight. -/
def downloadToFileFollowingRedirects
    (rawUrl : String)
    (headers : Array (String × String) := #[])
    (destPath : String)
    (timeoutMs : UInt32 := 180000)
    (maxBodyBytes : Nat := cliDownloadMaxBytes)
    (maxRedirects : Nat := 5) : IO (Except String (Nat × Array (String × String) × Nat)) := do
  let mut curUrl := rawUrl
  let mut curHeaders := headers
  for _ in [0 : maxRedirects + 1] do
    let prevParsed ← match parseUrl curUrl with
      | .ok p => pure p
      | .error e => return .error e
    match ← downloadToFileOnce curUrl curHeaders destPath timeoutMs maxBodyBytes with
    | .error e => return .error e
    | .ok (status, respHdrs, written) =>
      if !isRedirectStatus status then
        return .ok (status, respHdrs, written)
      let some (_, locVal) := respHdrs.find? (fun (k, _) => k.toLower == "location")
        | return .ok (status, respHdrs, written)
      let nextUrl ← match resolveRedirectUrl curUrl locVal with
        | .ok u => pure u
        | .error e => return .error e
      let nextParsed ← match parseUrl nextUrl with
        | .ok p => pure p
        | .error e => return .error e
      let sameOrigin :=
        prevParsed.isHttps == nextParsed.isHttps &&
        prevParsed.host.toLower == nextParsed.host.toLower &&
        prevParsed.port == nextParsed.port
      if !sameOrigin then
        curHeaders := curHeaders.filter fun (k, _) =>
          let kl := k.toLower
          kl != "authorization" && kl != "cookie"
      curUrl := nextUrl
  return .error s!"Too many HTTP redirects (> {maxRedirects}) fetching `{rawUrl}`"

/-- Download `spec` from Core, verify `sha256` and ELF arch, atomically swap keeping `.prev`,
    and persist `PendingUpdate`. Returns `.ok true` when swap succeeded and restart is needed. -/
def downloadAndStageBinaryUpdate
    (stateDir coreUrl nodeToken : String)
    (machineId? : Option String)
    (currentSha : String)
    (spec : BinaryReleaseSpec)
    (startupWindowSecs : UInt64 := 90) : IO (Except String Bool) := do
  let arch ← detectHostArch
  let baseDownloadUrl := resolveUrlAgainstCore coreUrl spec.url
  let dlUrl :=
    if (baseDownloadUrl.splitOn "?").length > 1 then s!"{baseDownloadUrl}&arch={arch}"
    else s!"{baseDownloadUrl}?arch={arch}"
  let mut hdrs : Array (String × String) := #[("Authorization", s!"Bearer {nodeToken}")]
  if let some mid := machineId? then
    if !mid.isEmpty then hdrs := hdrs.push ("x-orb-machine-id", mid)
  discard <| (IO.FS.createDirAll (System.FilePath.mk stateDir)).toBaseIO
  let tmpDownload := (System.FilePath.mk stateDir / s!".bin-dl-{← newUuidV4}.tmp").toString
  try
    match ← downloadToFileFollowingRedirects dlUrl hdrs tmpDownload 120000 binaryDownloadMaxBytes 5 with
    | .error e => return .error s!"binary download failed: {e}"
    | .ok (status, _, written) =>
      if status < 200 || status ≥ 300 then
        return .error s!"binary download HTTP {status}"
      if written == 0 then
        return .error "downloaded binary is empty"
      let actualSha := (← sha256FileFast tmpDownload).getD ""
      if actualSha != spec.sha256.toLower then
        return .error s!"sha256 mismatch: expected {spec.sha256}, got {actualSha}"
      let skipElf := ((← IO.getEnv "SANDBOXED_NODE_UPDATE_SKIP_ELF_CHECK").getD "") == "1"
      if !skipElf && !System.Platform.isOSX then
        if !(← verifyLinuxElfArchFile tmpDownload arch) then
          return .error s!"downloaded binary is not a valid Linux {arch} ELF"
      let (targetBin, stagedMode) ← resolveInstallTarget stateDir
      let prevBin := targetBin ++ ".prev"
      let probeNode := arch == "x86_64" && !System.Platform.isOSX
      match ← atomicSwapExecutableFromFile targetBin prevBin tmpDownload probeNode with
      | .error e => return .error e
      | .ok () =>
        let nowSec ← OrbNode.Posix.nowEpoch
        let curSt ← loadAutoUpdateState stateDir
        let pending : PendingUpdate := {
          targetSha256 := actualSha
          prevSha256 := currentSha
          binaryPath := targetBin
          prevBinaryPath := prevBin
          stagedMode := stagedMode
          startedAt := nowSec
          startupWindowSecs := max 10 startupWindowSecs
          bootAttempts := 0
        }
        let nextSt : AutoUpdateState := {
          curSt with
          pending? := some pending
          lastError? := none
        }
        saveAutoUpdateState stateDir nextSt
        IO.eprintln s!"[sandboxed-node] auto-update staged target={actualSha} path={targetBin} staged_mode={stagedMode}"
        return .ok true
  finally
    discard <| (IO.FS.removeFile tmpDownload).toBaseIO

/-! ### Declarative Harness CLI Bundle Resync -/

/-- Exercise the runtime on this CPU before promotion. --version succeeds even
    when the first Responses request traps with SIGILL. No credentials or live API. -/
private def codexRunProbe : String := r#"
import http.server, json, os, resource, secrets, subprocess, sys, tempfile, threading
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
nonce = secrets.token_hex(16)
model = 'gpt-6.3-astra'
requests = []
class Probe(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        requests.append(False)
        size = int(self.headers.get("Content-Length", "0"))
        if self.path != '/v1/responses' or not 0 < size <= 4 * 1024 * 1024:
            self.send_error(400)
            return
        body = json.loads(self.rfile.read(size))
        if body.get('model') != model:
            self.send_error(400)
            return
        item = dict(type='message', id='msg_probe', role='assistant', status='completed',
                    content=[dict(type='output_text', text=nonce, annotations=[])])
        response = dict(id='resp_probe', object='response', model=model)
        events = [
            dict(type='response.created', response=dict(response, status='in_progress', output=[])),
            dict(type='response.output_item.done', output_index=0, item=item),
            dict(type='response.completed', response=dict(response, status='completed', output=[item]))
        ]
        self.send_response(200)
        self.send_header('Content-Type','text/event-stream')
        self.end_headers()
        requests[-1] = True
        for event in events:
            self.wfile.write(('event: ' + event['type'] + '\ndata: ' + json.dumps(event) + '\n\n').encode())
with tempfile.TemporaryDirectory() as home, http.server.HTTPServer(('127.0.0.1', 0), Probe) as srv:
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        run = subprocess.run([sys.argv[1], 'exec', '--skip-git-repo-check', '--ephemeral', '--json',
            '-m', model, '-c', 'model_provider="orb_probe"',
            '-c', 'model_providers.orb_probe.name="Probe"',
            '-c', f'model_providers.orb_probe.base_url="http://127.0.0.1:{srv.server_port}/v1"',
            '-c', 'model_providers.orb_probe.wire_api="responses"', 'startup check'],
            cwd=home, env={'HOME':home, 'CODEX_HOME':home, 'PATH':os.defpath},
            stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
    except subprocess.TimeoutExpired:
        sys.exit('Codex isolated turn timed out after 15s')
    if run.returncode != 0 or requests != [True]:
        sys.exit(f'Codex isolated turn failed (exit {run.returncode}, requests {len(requests)})')
    trace = []
    for line in run.stdout.splitlines():
        event = json.loads(line)
        kind = event.get('type')
        item = event.get('item', {})
        if kind in ('turn.failed', 'error') or item.get('type') == 'error':
            sys.exit('Codex isolated turn reported an error')
        if kind in ('turn.started', 'turn.completed'):
            trace.append(kind)
        elif kind == 'item.completed' and item.get('type') == 'agent_message':
            trace.append(item.get('text'))
    if trace != ['turn.started', nonce, 'turn.completed']:
        sys.exit('Codex did not complete exactly one matching isolated turn')
"#

/-- The wrapper must use the tested root, and the executable digest must
    still match when the probe returns. Version is deliberately not evidence. -/
def testedCodexCandidate (tested observed : String × String) (passed : Bool) :
    Option (String × String) :=
  if passed ∧ tested = observed then some tested else none

theorem testedCodexCandidate_iff (tested observed chosen : String × String) (passed : Bool) :
    testedCodexCandidate tested observed passed = some chosen ↔
      passed = true ∧ tested = observed ∧ chosen = tested := by
  unfold testedCodexCandidate
  split <;> simp_all [eq_comm]

theorem failedCodexProbe_noSwap (tested observed : String × String) :
    testedCodexCandidate tested observed false = none := by
  simp [testedCodexCandidate]

/-- The nonce turn alone accepts some broken code-mode hosts. Bind the
    ordered executable pair from the pinned archive, including on recheck. -/
def codexPairDigest? (vendor : System.FilePath) : IO (Option String) := do
  let mut hashes := #[]
  for name in #["codex", "codex-code-mode-host"] do
    let path := vendor / "bin" / name
    let .ok info ← path.symlinkMetadata.toBaseIO | return none
    unless info.type == .file && info.byteSize > 0 do return none
    let .ok result ← (IO.Process.output {cmd := "test", args := #["-x", path.toString]}).toBaseIO | return none
    unless result.exitCode == 0 do return none
    let some hash ← sha256FileFast path.toString | return none
    hashes := hashes.push hash
  return some (String.intercalate "-" hashes.toList)

private def validCodexPairDigest (digest : String) : Bool :=
  match digest.splitOn "-" with
  | [main, host] => isValidSha256Hex main && isValidSha256Hex host
  | _ => false

/-- The system provisioner and private installer require identical evidence. -/
def probeCodexVendor (root : String) : IO (Except String (String × String)) := do
  let exe := root ++ "/bin/codex"
  let some before ← codexPairDigest? root | return .error "cannot verify Codex executable and code-mode host"
  let probe ← IO.Process.output { cmd := "python3", args := #["-I", "-c", codexRunProbe, exe] }
  let some after ← codexPairDigest? root | return .error "could not recheck Codex pair"
  let some chosen := testedCodexCandidate (root, before) (root, after) (probe.exitCode == 0)
    | return .error s!"Codex startup probe failed or executable changed: {(probe.stderr.take 220).toString}"
  return .ok chosen

private def codexRootAssignment (root : String) : String :=
  "V='" ++ String.intercalate "'\\''" (root.splitOn "'") ++ "'"

private def codexRunLine : String :=
  "PATH=\"$V/codex-path:$PATH\" CODEX_MANAGED_BY_NPM=1 exec \"$V/bin/codex\" \"$@\""

private def legacyCodexWrapper (text : String) : Bool :=
  match text.splitOn "\n" with
  | ["#!/bin/sh", assignment, run, ""] =>
    assignment.startsWith "V=/" && !assignment.contains ".candidate-" &&
      (assignment.drop 2).toString.all (fun c => c.isAlphanum || "/._-".toList.contains c) && run == codexRunLine
  | _ => false

private def canBackUpLegacyCodex (target : String) : IO Bool := do
  match ← (System.FilePath.mk target).symlinkMetadata.toBaseIO with
  | .error (.noFileOrDirectory ..) => return false
  | .error e => throw e
  | .ok info =>
    if info.type != .file || info.byteSize > 8192 then return false
    return legacyCodexWrapper (← IO.FS.readFile target)

private def parseCodexTarget? (parent : System.FilePath) (text : String) :
    Option (String × System.FilePath × String) := Id.run do
  if text.utf8ByteSize > 8192 then return none
  let ["#!/bin/sh", hash, line, assignment, run, ""] := text.splitOn "\n" | return none
  unless run == codexRunLine do return none
  let ["#", "tested-sha256", digest] := hash.splitOn " " | return none
  unless validCodexPairDigest digest || isValidSha256Hex digest do return none
  let ["# generation ", id] := line.splitOn ".candidate-" | return none
  let some uuid := parseUuidCanonical? id | return none
  let generation := ".candidate-" ++ uuid
  let base := parent / generation
  for root in #[base, base / "vendor" / "aarch64-unknown-linux-musl",
      base / "vendor" / "x86_64-unknown-linux-musl"] do
    if assignment == codexRootAssignment root.toString then
      return some (generation, root / "bin" / "codex", digest)
  return none

/-- Only consider a managed wrapper's single UUID generation. Never infer
    a deletion path from an arbitrary shell assignment or follow a symlink. -/
private def managedCodexTarget? (parent : System.FilePath) (launcher : String) :
    IO (Option (String × System.FilePath × String)) := do
  let .ok info ← (System.FilePath.mk launcher).symlinkMetadata.toBaseIO | return none
  if info.type != .file || info.byteSize > 8192 then return none
  let .ok text ← (IO.FS.readFile launcher).toBaseIO | return none
  return parseCodexTarget? parent text

private def matchesCodexDigest (vendor : System.FilePath) (digest : String) : IO Bool := do
  return validCodexPairDigest digest && (← codexPairDigest? vendor) == some digest

/-- Only use a published, successfully probed generation. A directory can
    already exist while a probe is running or after a failed attempt. -/
private def approvedCodexVendor? (opt : System.FilePath) (digest : String) : IO (Option System.FilePath) := do
  unless validCodexPairDigest digest do return none
  let vendor := opt / "orb" / "codex" / digest
  let .ok receipt ← (IO.FS.readFile (vendor / ".orb-probe")).toBaseIO | return none
  unless receipt == s!"orb-codex-probe-v2 {digest}\n" && (← matchesCodexDigest vendor digest) do return none
  return some vendor

/-- Support the old image while it is being migrated. A digest-bound job
    may use the previous public version, but only when its bytes match. -/
private def provisionedCodexVendor? (opt : System.FilePath) (expected : Option String := none) :
    IO (Option System.FilePath) := do
  if let some digest := expected then
    if let some path ← approvedCodexVendor? opt digest then return some path
  for name in (if expected.isSome then #["codex", "codex.prev"] else #["codex"]) do
    let launcher := opt / "orb" / "bin" / name
    let .ok info ← launcher.symlinkMetadata.toBaseIO | continue
    if info.type != .file || info.byteSize > 8192 then continue
    let .ok text ← (IO.FS.readFile launcher).toBaseIO | continue
    let some assignment := (text.splitOn "\n").find? (·.startsWith "V=") | continue
    let value := (assignment.drop 2).toString
    let current := (opt / "orb" / "codex").toString ++ "/"
    if expected.isNone && value.startsWith current then
      return ← approvedCodexVendor? opt (value.drop current.length).toString
    let base := (opt / "sandboxed-tools" / "codex").toString ++ "/"
    unless value.startsWith base do continue
    let [version, "vendor", triple] := ((value.drop base.length).toString.splitOn "/") | continue
    unless version.toList.any Char.isDigit && version.all (fun c => c.isDigit || c == '.') &&
        (triple == "x86_64-unknown-linux-musl" || triple == "aarch64-unknown-linux-musl") do continue
    let vendor := System.FilePath.mk value
    if let some digest := expected then
      unless ← matchesCodexDigest vendor digest do continue
    return some vendor
  return none

/-- Resolve once for both Runner lanes. Never search or rewrite arbitrary
    shell text. Binding in the command survives login and payload PATH changes. -/
def bindCodexLauncher (stateDir command : String) (requested : Bool)
    (confined : Bool := false) (opt : System.FilePath := "/opt") : IO (Except String String) := do
  unless requested && !stateDir.isEmpty do return .ok command
  unless command.startsWith codexLauncherPrelude do return .error "missing Codex launch prelude"
  let launcher := System.FilePath.mk (managedToolsBinDir stateDir) / "codex"
  let rest := (command.drop codexLauncherPrelude.length).toString
  let bind (path : String) := "readonly orb_codex_launcher=" ++ shellSingleQuote path ++ " || exit 127; "
  let bindVendor (vendor : System.FilePath) :=
    let helpers := shellSingleQuote (vendor / "codex-path").toString
    bind (vendor / "bin" / "codex").toString ++ "export CODEX_MANAGED_BY_NPM=1 PATH=" ++ helpers ++ ":\"$PATH\"; " ++ rest
  let root := System.FilePath.mk stateDir / "tools" / "codex"
  let publicRoot := opt / "orb" / "codex"
  match ← launcher.symlinkMetadata.toBaseIO with
  | .error (.noFileOrDirectory ..) =>
    if (← (System.FilePath.mk (launcher.toString ++ ".prev")).pathExists) then
      return .error "managed Codex launcher missing"
    -- A first promotion has no .prev. A surviving private generation
    -- means we cannot establish which digest to bind. Do not select an
    -- unrelated public default or PATH command while awaiting repair.
    match ← root.readDir.toBaseIO with
    | .error (.noFileOrDirectory ..) => pure ()
    | .error e => return .error s!"cannot inspect managed Codex generations: {e}"
    | .ok entries =>
      if entries.any (fun entry => entry.fileName.startsWith ".candidate-") then
        return .error "managed Codex launcher missing"
    if let some vendor ← provisionedCodexVendor? opt then return .ok (bindVendor vendor)
    for path in #[publicRoot, opt / "orb" / "bin" / "codex"] do
      match ← path.symlinkMetadata.toBaseIO with
      | .error (.noFileOrDirectory ..) => pure ()
      | _ => return .error "approved public Codex unavailable"
    return .ok command
  | .error e => return .error s!"cannot inspect managed Codex launcher: {e}"
  | .ok info =>
    if info.type != .file || info.byteSize > 8192 then return .error "invalid managed Codex launcher"
  let .ok text ← (IO.FS.readFile launcher).toBaseIO | return .error "cannot read managed Codex launcher"
  if text.utf8ByteSize > 8192 then return .error "invalid managed Codex launcher"
  if text.startsWith "#!/bin/sh\n# tested-sha256 " then
    let .ok parent ← (IO.FS.realPath root).toBaseIO | return .error "managed Codex directory unavailable"
    if let some (_, exe, digest) := parseCodexTarget? parent text then
      -- Confined users cannot traverse /var/lib/orb-node (0750). Only use
      -- their public installation when it has exactly the probed bytes.
      if confined then
        let some vendor ← provisionedCodexVendor? opt (some digest)
          | return .error "managed Codex needs a matching public installation"
        return .ok (bindVendor vendor)
      let some vendor := exe.parent.bind (·.parent) | return .error "invalid Codex target"
      unless ← matchesCodexDigest vendor digest do return .error "managed Codex target missing or changed"
      return .ok (bindVendor vendor)
    return .error "invalid managed Codex metadata"
  -- Recognize only the previous three-line wrapper. A damaged metadata
  -- prefix or a generation path with its receipt removed must fail closed.
  unless legacyCodexWrapper text do return .error "invalid managed Codex metadata"
  if confined then
    if let some vendor ← provisionedCodexVendor? opt then return .ok (bindVendor vendor)
    return .error "managed Codex needs a public installation"
  return .ok (bind launcher.toString ++ rest)

/-- Use the same identity check for admission and drift reporting. -/
def codexInstallationIntact (stateDir : String) : IO Bool := do
  return (← bindCodexLauncher stateDir codexLauncherPrelude true).isOk

/-- Ask every installed harness CLI for its version. Takes seconds. -/
private def probeLocalCliVersions (stateDir : String) : IO (Array (String × String)) := do
  let tools := #[("agy", "agy"), ("claude", "claude"), ("codex", "codex"), ("opencode", "opencode"),
    ("opencode-v2", "opencode-v2"), ("pi", "pi")]
  let mut out : Array (String × String) := #[]
  for (name, bin) in tools do
    let mut ver := ""
    -- A valid --version does not establish that the approved helper still
    -- exists. Report drift on fresh polls, even when the version is unchanged.
    if bin == "codex" && !(← codexInstallationIntact stateDir) then
      out := out.push (name, "")
      continue
    if let some binPath ← resolveCliBinPath? stateDir bin then
      ver ← probeCliVersion binPath
    out := out.push (name, ver)
  return out

/-- The one way probed versions reach the cache. Nothing read before an update is published after it. -/
private def publishCliVersions (epoch : Nat) (versions : Array (String × String)) : IO Unit := do
  let nowSec ← OrbNode.Posix.nowEpoch
  cliVersionCache.atomically do
    if (← cliVersionEpoch.get) == epoch then set (nowSec, versions)

/-- Installed harness CLI versions (`agy`, `claude`, `codex`, `opencode`, `pi`), cached for 60s. -/
def collectLocalCliVersions (stateDir : String) (force : Bool := false) : IO (Array (String × String)) := do
  let nowSec ← OrbNode.Posix.nowEpoch
  if !force then
    let (cachedAt, cached) ← cliVersionCache.atomically get
    if cachedAt > 0 && nowSec < cachedAt + 60 && !cached.isEmpty then
      return cached
  let epoch ← cliVersionEpoch.get
  let out ← probeLocalCliVersions stateDir
  publishCliVersions epoch out
  return out

/-- The versions a heartbeat reports. It never waits for them: starting six CLIs takes seconds,
    and Core takes a late heartbeat for a dead machine (`docs/specs/machine-liveness.md`).
    Old values are returned at once and refreshed in the background, one refresh at a time. -/
def heartbeatCliVersions (stateDir : String) : IO (Array (String × String)) := do
  let nowSec ← OrbNode.Posix.nowEpoch
  let (cachedAt, cached) ← cliVersionCache.atomically get
  if cachedAt > 0 && nowSec < cachedAt + 60 && !cached.isEmpty then return cached
  let start ← cliVersionRefreshing.atomically do
    if ← get then return false
    set true
    return true
  if start then
    let epoch ← cliVersionEpoch.get
    discard <| IO.asTask (prio := .dedicated) do
      try publishCliVersions epoch (← probeLocalCliVersions stateDir)
      finally cliVersionRefreshing.atomically (set false)
  return cached

/-- The state directory belongs to a single Linux host. A job may still
    need the helper files of its launch generation after multiple upgrades.
    Only reclaim explicitly retired generations from a previous boot. An
    unmarked directory may belong to another installer still probing it. -/
private def retireCodex (parent : System.FilePath) (wrapper prev : String)
    (displaced : Option String) (backupCurrent : Bool) : IO Unit := do
  let some boot := parseUuidCanonical? (← IO.FS.readFile "/proc/sys/kernel/random/boot_id")
    | return ()
  let backup ← match ← (System.FilePath.mk prev).symlinkMetadata.toBaseIO with
    | .error (.noFileOrDirectory ..) => if backupCurrent then return () else pure ""
    | .ok info => do
      unless info.type == .file && info.byteSize ≤ 8192 do return ()
      IO.FS.readFile prev
    | .error _ => return ()
  let protectedGen := fun (g : String) => wrapper.contains g || backup.contains g
  for entry in ← parent.readDir do
    let ["", "retired", id, retiredBoot] := entry.fileName.splitOn "." | continue
    unless parseUuidCanonical? id == some id && parseUuidCanonical? retiredBoot == some retiredBoot do
      continue
    let .ok marker ← entry.path.symlinkMetadata.toBaseIO | continue
    unless marker.type == .dir do continue
    let generation := ".candidate-" ++ id
    if protectedGen generation || displaced == some generation then
      -- A restored rollback or newly displaced target may be in use again.
      discard <| (IO.FS.removeDir entry.path).toBaseIO
    else if retiredBoot != boot then
      let old := parent / generation
      if let .ok info ← old.symlinkMetadata.toBaseIO then
        if info.type == .dir then
          if let .ok () ← (IO.FS.removeDirAll old).toBaseIO then
            discard <| (IO.FS.removeDir entry.path).toBaseIO
  if let some generation := displaced then
    unless protectedGen generation do
      let ["", id] := generation.splitOn ".candidate-" | return ()
      IO.FS.createDir (parent / s!".retired.{id}.{boot}")

private def promoteCodex (candidate : System.FilePath) (target wrapper : String) :
    IO (Except String Unit) := do
  let some parent := candidate.parent | return .error "missing candidate parent"
  let prev := target ++ ".prev"
  -- Serialize the backup, switch and retirement across updater processes.
  let lock ← IO.FS.Handle.mk (target ++ ".install.lock") .append
  unless ← lock.tryLock do return .error "Codex promotion already in progress"
  try
    -- Repair a missing or changed executable without overwriting the last
    -- known rollback with a broken launcher.
    let parent ← IO.FS.realPath parent
    let current ← managedCodexTarget? parent target
    let backupCurrent ← match current with
      | none => canBackUpLegacyCodex target
      | some (_, path, digest) => do
        let some vendor := path.parent.bind (·.parent) | return .error "invalid Codex target"
        matchesCodexDigest vendor digest
    let displaced ← if backupCurrent then managedCodexTarget? parent prev else pure current
    if let .error e ← atomicSwapExecutable target prev wrapper.toUTF8 backupCurrent then return .error e
    -- Cleanup is best effort. Never signal failure after committing the swap.
    discard <| (retireCodex parent wrapper prev (displaced.map Prod.fst) backupCurrent).toBaseIO
    return .ok ()
  finally
    discard <| lock.unlock.toBaseIO

private def codexStageRequired := "stage the matching public Codex generation before private promotion"

/-- Check for a usable stage before attempting a download. Once a pair
    is known, check its exact digest. The final gate always uses fresh
    evidence from the private probe, never the download hint alone. -/
private def codexStageProblem? (opt : System.FilePath) (sharedOnly : Bool)
    (expected : Option String) : IO (Option String) := do
  let root := opt / "orb" / "codex"
  let damaged := some "cannot inspect public Codex installation"
  match ← root.symlinkMetadata.toBaseIO with
  | .ok info =>
    if info.type != .dir then return damaged
    if let some digest := expected then
      if (← approvedCodexVendor? opt digest).isSome then return none
    else
      let .ok entries ← root.readDir.toBaseIO | return damaged
      for entry in entries do
        if validCodexPairDigest entry.fileName then
          let .ok receipt ← (IO.FS.readFile (entry.path / ".orb-probe")).toBaseIO | continue
          if receipt == s!"orb-codex-probe-v2 {entry.fileName}\n" then return none
    return some codexStageRequired
  | .error (.noFileOrDirectory ..) => pure ()
  | .error _ => return damaged
  match ← (opt / "orb" / "bin" / "codex").symlinkMetadata.toBaseIO with
  | .error (.noFileOrDirectory ..) => return if sharedOnly then none else some codexStageRequired
  | .error _ => return damaged
  | .ok info =>
    if info.type != .file then return damaged
    -- Only a known digest can select a previous legacy launcher.
    if let some digest := expected then
      if (← provisionedCodexVendor? opt (some digest)).isNone then return some codexStageRequired
    return none

private def codexPreflight? (opt : System.FilePath) (sharedOnly : Bool) (sha : String) :
    IO (Option String) := do
  let expected := (← pendingCodexStage.get).bind fun (key, digest) =>
    if key == sha.toLower then some digest else none
  codexStageProblem? opt sharedOnly expected

private def installHarnessAt
    (destDir : System.FilePath) (toolsBin : String) (spec : CliHarnessSpec)
    (archivePath : String) (opt : System.FilePath) (sharedOnly : Bool) : IO (Except String Unit) := do
  let binDir := System.FilePath.mk toolsBin
  if let .error e ← (IO.FS.createDirAll destDir).toBaseIO then
    return .error s!"mkdir {destDir} failed: {e}"
  if let .error e ← (IO.FS.createDirAll binDir).toBaseIO then
    return .error s!"mkdir {binDir} failed: {e}"
  let targetLink := (binDir / spec.bin).toString
  if spec.format == "raw" then
    let binDest := (destDir / spec.bin).toString
    let expected := if spec.bin == "agy" then some spec.version else none
    match ← atomicSwapExecutableFromFile binDest (binDest ++ ".prev") archivePath
        (expectedCliVersion := expected) with
    | .error e => return .error e
    | .ok () =>
      let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", binDest, targetLink] }
      return .ok ()
  else
    let mut tarArgs : Array String := #["-xzf", archivePath, "-C", destDir.toString, "--no-same-owner"]
    if spec.format == "npm-tgz" || spec.format == "codex-npm-tgz" || spec.format == "pi-tar.gz" then
      tarArgs := tarArgs.push "--strip-components=1"
    if !spec.entry.isEmpty then
      tarArgs := tarArgs.push spec.entry
    let res ← (IO.Process.output { cmd := "tar", args := tarArgs }).toBaseIO
    match res with
    | .error e => return .error s!"tar extract failed: {e}"
    | .ok out =>
      if out.exitCode != 0 then
        return .error s!"tar extract exit {out.exitCode}: {(out.stderr.take 160).toString}"
    if spec.format == "codex-npm-tgz" then
      let arch ← detectHostArch
      let triple := if arch == "aarch64" then "aarch64-unknown-linux-musl" else "x86_64-unknown-linux-musl"
      let vendorDir := destDir / "vendor" / triple
      let vendorBin := vendorDir / "bin" / "codex"
      let flatBin := destDir / "bin" / "codex"
      let vRoot ←
        if ← vendorBin.pathExists then pure vendorDir.toString
        else if ← flatBin.pathExists then pure destDir.toString
        else return .error s!"codex binary not found after extract under {destDir}"
      let vRoot := (← IO.FS.realPath vRoot).toString
      let (root, digest) ← match ← probeCodexVendor vRoot with
        | .ok chosen => pure chosen
        | .error e => return .error s!"Codex {spec.version} on {arch}: {e}; retaining previous launcher"
      if let some problem ← codexStageProblem? opt sharedOnly (some digest) then
        pendingCodexStage.set (some (spec.sha256.toLower, digest))
        return .error problem
      let some generation := destDir.fileName | return .error "missing generation name"
      let wrapper :=
        s!"#!/bin/sh\n# tested-sha256 {digest}\n# generation {generation}\n{codexRootAssignment root}\n" ++
        codexRunLine ++ "\n"
      promoteCodex destDir targetLink wrapper
    else
      -- The archive's own file name (`entry`), which may differ from the command (`opencode-v2`).
      let binFile :=
        let fileName := if spec.entry.isEmpty then spec.bin else ((spec.entry.splitOn "/").getLast?.getD spec.bin)
        (destDir / fileName).toString
      let _ ← chmod binFile 0o755
      let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", binFile, targetLink] }
      return .ok ()

/-- Install only verified bytes. A same-version retry must never extract over
    the current or previous launcher's binary, even with an identical pin. -/
def installDownloadedHarnessFromFile
    (toolsRoot toolsBin : String) (spec : CliHarnessSpec) (archivePath : String)
    (opt : System.FilePath := "/opt") (sharedOnly : Bool := false) : IO (Except String Unit) := do
  let some gotSha ← sha256FileFast archivePath
    | return .error "could not hash downloaded harness"
  if gotSha != spec.sha256.toLower then
    return .error s!"sha256 mismatch: expected {spec.sha256}, got {gotSha}"
  let parent := System.FilePath.mk toolsRoot / spec.name
  if spec.format != "codex-npm-tgz" then
    return ← installHarnessAt (parent / spec.version) toolsBin spec archivePath opt sharedOnly
  if let some problem ← codexPreflight? opt sharedOnly spec.sha256 then return .error problem
  let candidate := parent / s!".candidate-{← newUuidV4}"
  try
    IO.FS.createDirAll parent
    IO.FS.createDir candidate
  catch e => return .error s!"could not reserve Codex candidate: {e}"
  let result ← try installHarnessAt candidate toolsBin spec archivePath opt sharedOnly
               catch e => pure (.error s!"Codex candidate failed: {e}")
  if let .error _ := result then
    discard <| (IO.FS.removeDirAll candidate).toBaseIO
  return result

private def syncOneCliHarness
    (stateDir coreUrl nodeToken : String)
    (machineId? : Option String)
    (toolsRoot toolsBin : String)
    (spec : CliHarnessSpec) (sharedOnly : Bool) : IO (Except String Unit) := do
  let dlUrl := resolveUrlAgainstCore coreUrl spec.url
  let mut hdrs : Array (String × String) := #[]
  if dlUrl.startsWith (stripTrailingSlash coreUrl) then
    hdrs := hdrs.push ("Authorization", s!"Bearer {nodeToken}")
    if let some mid := machineId? then
      if !mid.isEmpty then hdrs := hdrs.push ("x-orb-machine-id", mid)
  discard <| (IO.FS.createDirAll (System.FilePath.mk stateDir)).toBaseIO
  let tmpDownload := (System.FilePath.mk stateDir / s!".cli-dl-{← newUuidV4}.tmp").toString
  try
    match ← downloadToFileFollowingRedirects dlUrl hdrs tmpDownload 180000 cliDownloadMaxBytes 5 with
    | .error e => return .error s!"cli {spec.name} download failed: {e}"
    | .ok (status, _, _) =>
      if status < 200 || status ≥ 300 then
        return .error s!"cli {spec.name} download HTTP {status}"
      match ← installDownloadedHarnessFromFile toolsRoot toolsBin spec tmpDownload (sharedOnly := sharedOnly) with
      | .error e => return .error s!"cli {spec.name} install failed: {e}"
      | .ok () => return .ok ()
  finally
    discard <| (IO.FS.removeFile tmpDownload).toBaseIO

/-- Resync drifted harness CLIs from Core's declarative `CliBundleManifest` when idle. -/
def syncCliBundleIfDrifted
    (stateDir coreUrl nodeToken : String)
    (machineId? : Option String)
    (manifest : CliBundleManifest)
    (reportedVersions : Array (String × String)) (sharedOnly : Bool := false) : IO (Except String Nat) := do
  let drifted := findDriftedCliHarnesses manifest reportedVersions
  if drifted.isEmpty then return .ok 0
  let optRoot := System.FilePath.mk "/opt/sandboxed-tools"
  let optWritable ← if ← optRoot.pathExists then canWriteDir optRoot else pure false
  let fallbackToolsRoot := (System.FilePath.mk stateDir / "tools").toString
  let toolsBin := managedToolsBinDir stateDir
  let mut updated : Nat := 0
  let mut failure : Option String := none
  for spec in drifted do
    if !spec.url.isEmpty && isValidSha256Hex spec.sha256 then
      if spec.format == "codex-npm-tgz" then
        if let some problem ← codexPreflight? "/opt" sharedOnly spec.sha256 then
          if failure.isNone then failure := some problem
          continue
      let specOptDir := optRoot / spec.name
      let specOptWritable ←
        if !optWritable then pure false
        else if ← specOptDir.pathExists then canWriteDir specOptDir
        else pure true
      -- Keep managed Codex separate from the independent system updater and its pruning.
      let toolsRoot := if specOptWritable && spec.format != "codex-npm-tgz" then optRoot.toString else fallbackToolsRoot
      match ← syncOneCliHarness stateDir coreUrl nodeToken machineId? toolsRoot toolsBin spec sharedOnly with
      | .error e => if failure.isNone then failure := some e
      | .ok () => updated := updated + 1
  if updated > 0 then invalidateCliVersionCache
  if let some problem := failure then return .error problem
  if updated > 0 then
    let st ← loadAutoUpdateState stateDir
    let nextVer := if manifest.version.isEmpty then manifest.profile else manifest.version
    saveAutoUpdateState stateDir { st with lastSyncedCliVer? := some nextVer, lastError? := none }
  return .ok updated

/-- Validate that a Core URL learned from an authenticated `GET /heartbeat` header is safe
    (`https://` or mesh/loopback `http://10.88.0.1:` / `http://127.0.0.1:`). -/
def isAllowedCoreUrl (rawUrl : String) : Bool :=
  let u := stripTrailingSlash rawUrl.trimAscii.toString
  u.startsWith "https://" ||
  u.startsWith "http://10.88.0.1:" || u == "http://10.88.0.1" ||
  u.startsWith "http://127.0.0.1:" || u == "http://127.0.0.1"

/-- Log a heartbeat problem when it differs from the last one logged; `""` means it worked.
    Until 1 Dec 2026 a failed heartbeat was silent: uruk and dgx-spark never reached Core for
    days (wrong or unreachable `SANDBOXED_NODE_CORE_URL`, root-owned tools dir) with an empty
    journal. Never logs the token. -/
def noteHeartbeat (url problem : String) : IO Unit := do
  let prev ← lastHeartbeatProblem.get
  if problem == prev then return
  lastHeartbeatProblem.set problem
  if problem.isEmpty then
    IO.eprintln s!"[sandboxed-node] auto-update: heartbeat to {url} works again"
  else
    IO.eprintln s!"[sandboxed-node] auto-update: heartbeat to {url} failed: {problem}"

/-- Perform one outbound heartbeat + auto-update check against Core.
    Returns `true` if a new binary was staged and the daemon must restart cleanly. -/
def runAutoUpdateTick
    (stateDir coreUrl nodeId nodeToken currentSha : String)
    (machineId? : Option String)
    (enabled : Bool)
    (runningJobs queuedJobs : Nat)
    (localCordoned : Bool) (sharedOnly : Bool := false) : IO Bool := do
  let arch ← detectHostArch
  let st ← loadAutoUpdateState stateDir
  let cliVers ← collectLocalCliVersions stateDir
  let hbPayload := JVal.obj #[
    ("node_id", .str nodeId),
    ("arch", .str arch),
    ("running_jobs", .nat runningJobs),
    ("queued_jobs", .nat queuedJobs),
    ("current_sha256", if currentSha.isEmpty then .null else .str currentSha),
    ("cli_versions", cliVersionsToJson cliVers),
    ("auto_update", st.toJson)
  ]
  let url := s!"{stripTrailingSlash coreUrl}/api/node-releases/heartbeat"
  let mut extraHdrs : Array (String × String) := #[]
  if let some mid := machineId? then
    if !mid.isEmpty then extraHdrs := extraHdrs.push ("x-orb-machine-id", mid)
  match ← sendJsonRequest "POST" url (some nodeToken) (some hbPayload) extraHdrs 15000 with
  | .error e =>
    noteHeartbeat url s!"{e}"
    return false
  | .ok (stCode, _, some respJv) =>
    if stCode < 200 || stCode ≥ 300 then
      noteHeartbeat url s!"HTTP {stCode}"
      return false
    noteHeartbeat url ""
    confirmFirstHeartbeat stateDir
    let freshSt ← loadAutoUpdateState stateDir
    let some manifest := ReleaseManifest.fromJson? respJv | return false
    let effCordoned := localCordoned || manifest.cordoned
    if let some binSpec := manifest.nodeBinary? then
      if binSpec.arch == arch &&
          shouldApplyBinaryUpdate enabled runningJobs queuedJobs effCordoned currentSha binSpec.sha256 freshSt then
        match ← downloadAndStageBinaryUpdate stateDir coreUrl nodeToken machineId? currentSha binSpec manifest.startupWindowSecs with
        | .ok true => return true
        | .ok false => pure ()
        | .error err =>
          saveAutoUpdateState stateDir { freshSt with lastError? := some err }
          IO.eprintln s!"[sandboxed-node] auto-update error: {err}"
          return false
    if shouldSyncCliBundle enabled effCordoned manifest.forceCliSync then
      if let some cliBundle := manifest.cliBundle? then
        match ← syncCliBundleIfDrifted stateDir coreUrl nodeToken machineId? cliBundle cliVers sharedOnly with
        | .ok _ => pure ()
        | .error err =>
          let cur ← loadAutoUpdateState stateDir
          saveAutoUpdateState stateDir { cur with lastError? := some err }
          IO.eprintln s!"[sandboxed-node] cli bundle sync error: {err}"
    return false
  | .ok (stCode, _, none) =>
    noteHeartbeat url s!"HTTP {stCode} without a JSON body"
    return false

end OrbNode.AutoUpdate
