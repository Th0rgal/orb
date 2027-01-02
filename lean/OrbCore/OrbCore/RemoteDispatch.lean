/-
  OrbCore.RemoteDispatch: Asynchronous Remote-Node (`OrbNode`) Harness Job Dispatch,
  Live NDJSON Event Streaming Poller, Startup Run Re-Attachment, Legacy `automations`
  Migration, and Background Wakeup Continuation Scheduler (`0 import Lean`, `0 sorryAx`).
-/
import Orb.LifecycleEffectFence
import Orb.PiHarness
import OrbNode.ReleaseArtifact
import Orb.LaunchAdmission
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.HttpClient
import OrbBin.ClaudeControl
import OrbBin.HarnessProxy
import OrbCore.Store
import OrbCore.NativeSharedWorkspace
import OrbCore.Spec
import OrbCore.Managed
import OrbCore.MemoryAndCloud
import OrbCore.QueueCont
import OrbCore.SecretAndApproval
import OrbCore.Cyber
import OrbCore.RemoteGoal
import OrbCore.R7Core
import OrbCore.LegacyHydrate
import OrbCore.ProviderUsageAndLogin
import OrbCore.RemoteFleetAndRelay
import OrbCore.Skills
import OrbCore.AutoPlacement
import OrbCore.Proxy
import OrbCore.ErrorClass
import OrbCore.TelemetryAndVoice
import OrbCore.AccountVpnPool
import OrbCore.AccountVpnRelay
import OrbCore.NodeLoginSync
import OrbCore.GoogleAiPlanAccounts

namespace OrbCore.RemoteDispatch

open OrbBin.Json
open OrbBin.PosixExt
open OrbBin.HttpClient
open OrbBin.HarnessProxy
open OrbCore.Store
open OrbCore.Spec
open OrbCore.Managed
open OrbCore.MemoryAndCloud
open OrbCore.QueueCont
open OrbCore.R7Core
open OrbCore.LegacyHydrate
open OrbCore.ProviderUsageAndLogin
open OrbCore.RemoteFleetAndRelay
open OrbCore.TelemetryAndVoice

/-! ## Remote Job Supervisor Handle -/

structure RemoteJobSupervisor where
  mu                : Std.Mutex (Array String)
  diskWaits         : Std.Mutex (Array (String × String × UInt64))
  boundPortRef      : IO.Ref UInt16
  jwtSecret         : String
  devMode           : Bool
  telemetrySink?    : Option TelemetrySink := none
  providerHub?      : Option ProviderRuntimeHub := none
  modelPolicies : String → Array String → IO ModelPolicies := fun _ _ => pure #[]
  vpnPool?          : Option AccountVpnPool.Pool := none
  vpnCoordinatorDir : String := ""
  vpnMeshRelayUrl?  : Option (String → String → Option String) := none

def newRemoteJobSupervisor (jwtSecret : String := "") (devMode : Bool := false) (telemetrySink? : Option TelemetrySink := none) : IO RemoteJobSupervisor := do
  let mu ← Std.Mutex.new (#[] : Array String)
  let portRef ← IO.mkRef (0 : UInt16)
  let diskWaits ← Std.Mutex.new (#[] : Array (String × String × UInt64))
  return { mu := mu, diskWaits := diskWaits, boundPortRef := portRef, jwtSecret := jwtSecret, devMode := devMode, telemetrySink? := telemetrySink? }

-- OrbNode rejects this reservation before inserting a job. A 5xx here would
-- make clients retry a definite refusal and report a lost connection.
def diskFloorRefusal : String :=
  "remote_node_rejected_422:insufficient free disk space below min_free_disk_bytes floor"

/-- The node refused before inserting a job. Keep the durable row waiting.
    This short-lived hint only throttles dispatch on its original destination. -/
def queueNotice? (sup : RemoteJobSupervisor) (mid node reason : String) (now : UInt64) : IO (Option String) := do
  if reason == "google_ai_plan_login_in_use" then return none
  unless reason == diskFloorRefusal do
    return some s!"Queued follow-up dispatch will be retried: {reason}"
  sup.diskWaits.atomically do
    let recent := (← get).filter fun w => w.2.2 + 120 > now
    let same := fun (w : String × String × UInt64) => w.1 == mid && w.2.1 == node
    set ((recent.filter fun w => !same w).push (mid, node, now + 60))
    if recent.any same then return none
    return some "Follow-up queued. The worker needs more free disk space. Orb will retry automatically."

def waitingForDisk (sup : RemoteJobSupervisor) (mid node : String) (now : UInt64) : IO Bool :=
  sup.diskWaits.atomically do
    return (← get).any fun w => w.1 == mid && w.2.1 == node && now < w.2.2

def clearDiskWait (sup : RemoteJobSupervisor) (mid node : String) : IO Unit :=
  sup.diskWaits.atomically do
    modify fun waits => waits.filter fun w => w.1 != mid || w.2.1 != node

private def diskClock : IO UInt64 := do
  return ((← IO.monoMsNow) / 1000).toUInt64

private def claimPolledJob (sup : RemoteJobSupervisor) (jobId : String) : IO Bool :=
  sup.mu.atomically do
    let cur ← get
    if cur.contains jobId then
      return false
    set (cur.push jobId)
    return true

private def releasePolledJob (sup : RemoteJobSupervisor) (jobId : String) : IO Unit :=
  sup.mu.atomically do
    let cur ← get
    set (cur.filter (· != jobId))

/-! ## Small String & Shell Helpers -/

private def cellNat (r : Array String) (i : Nat) : Nat :=
  ((r[i]?).bind String.toNat?).getD 0

private def trimTrailingSlashes (s : String) : String :=
  let rev := s.trimAscii.toString.toList.reverse.dropWhile (· == '/')
  String.ofList rev.reverse

private def shellSingleQuote (s : String) : String :=
  "'" ++ String.intercalate "'\"'\"'" (s.splitOn "'") ++ "'"

private def isSafeWorkspaceIdSeg (s : String) : Bool :=
  !s.isEmpty &&
  s != "." &&
  s != ".." &&
  !s.toList.any (fun c => c == '/' || c == '\\' || c.toNat == 0)

/-- Use same-directory atomic renames so a concurrent resume never reads a partially written
    plugin. Paths and file names are supplied solely by the runner. -/
private def stageRemoteCompactionPlugin (harness : String) : String × Array (String × String) := Id.run do
  let mut cmd := "(umask 077; mkdir -p \"$orb_guard_dir\" || exit 1; "
  let mut vars := #[]
  for (file, source) in compactionPluginFiles harness do
    let key := s!"ORB_GUARD_FILE_{vars.size}"
    vars := vars.push (key, base64Encode source.toUTF8)
    cmd := cmd ++ "orb_guard_tmp=$(mktemp \"$orb_guard_dir/.stage.XXXXXX\") && printf %s \"$" ++ key ++
      "\" | base64 -d > \"$orb_guard_tmp\" && mv -f \"$orb_guard_tmp\" \"$orb_guard_dir/" ++ file ++ "\" || exit 1; "
  return (cmd ++ ") || exit 1; ", vars)

private def parseTagsArray (raw : String) : Array String :=
  match OrbBin.Json.parse raw with
  | .ok (.arr xs) => xs.filterMap JVal.asStr?
  | _ => #[]

private def extractTagValue? (tags : Array String) (pref : String) : Option String :=
  tags.findSome? fun t =>
    if t.startsWith pref then
      let v := (t.drop pref.length).trimAscii.toString
      if v.isEmpty then none else some v
    else none

/-- Split UTF-8 text into chunks of at most `maxBytes` bytes without splitting multi-byte codepoints. -/
def splitUtf8Chunks (text : String) (maxBytes : Nat := 96 * 1024) : Array String := Id.run do
  let bytes := text.toUTF8
  if bytes.isEmpty then return #[""]
  let cap := Nat.max 64 maxBytes
  let mut out : Array String := #[]
  let mut pos : Nat := 0
  while pos < bytes.size do
    let rem := bytes.size - pos
    if rem ≤ cap then
      let slice := bytes.extract pos bytes.size
      out := out.push ((String.fromUTF8? slice).getD "")
      pos := bytes.size
    else
      let mut endIdx := pos + cap
      while endIdx > pos && ((bytes.get! endIdx &&& 0xC0) == 0x80) do
        endIdx := endIdx - 1
      if endIdx == pos then
        endIdx := pos + cap
      let slice := bytes.extract pos endIdx
      out := out.push ((String.fromUTF8? slice).getD "")
      pos := endIdx
  return out

/-- Stage prompt text onto file descriptor 3 via `SANDBOXED_PROMPT_PART_N` environment variables. -/
def stagePromptOnFd3 (prompt : String) : String × Array (String × String) := Id.run do
  let chunks := splitUtf8Chunks prompt (96 * 1024)
  let mut envs : Array (String × String) := Array.mkEmpty chunks.size
  let mut refs : Array String := Array.mkEmpty chunks.size
  let mut unsetVars : String := "sandboxed_prompt"
  for i in [0:chunks.size] do
    let k := s!"SANDBOXED_PROMPT_PART_{i}"
    envs := envs.push (k, chunks[i]!)
    refs := refs.push s!"\"${k}\""
    unsetVars := unsetVars ++ " " ++ k
  let printfArgs := String.intercalate " " refs.toList
  let prelude :=
    "sandboxed_prompt=\"$(mktemp)\" || exit 1; " ++
    s!"printf %s {printfArgs} > \"$sandboxed_prompt\" || exit 1; " ++
    "exec 3< \"$sandboxed_prompt\"; " ++
    "rm -f -- \"$sandboxed_prompt\"; " ++
    s!"unset {unsetVars}; "
  return (prelude, envs)

/-- Stage the install script on an unlinked temporary file, using bounded environment entries.
    Neither the script nor its base64 contents become an exec argument (including the `sh` exec).
    Close fd 4 before launching the harness; prompt staging owns fd 3 independently. -/
def stageSkillBundle (script : String) : String × Array (String × String) := Id.run do
  if script.isEmpty then return ("", #[])
  else
    let chunks := splitUtf8Chunks script (96 * 1024)
    let mut envs : Array (String × String) := Array.mkEmpty chunks.size
    let mut refs : Array String := Array.mkEmpty chunks.size
    let mut unsetVars := "sandboxed_skill_bundle"
    for i in [0:chunks.size] do
      let k := s!"SANDBOXED_SKILL_PART_{i}"
      envs := envs.push (k, chunks[i]!)
      refs := refs.push s!"\"${k}\""
      unsetVars := unsetVars ++ " " ++ k
    let printfArgs := String.intercalate " " refs.toList
    let prelude :=
      "sandboxed_skill_bundle=\"$(mktemp)\" || exit 1; " ++
      s!"printf %s {printfArgs} > \"$sandboxed_skill_bundle\" || exit 1; " ++
      "exec 4< \"$sandboxed_skill_bundle\"; " ++
      "rm -f -- \"$sandboxed_skill_bundle\"; " ++
      s!"unset {unsetVars}; sh <&4 || exit 1; exec 4<&-; "
    return (prelude, envs)

/-! ## Remote Node Placement Resolution & Unified Transport Wrapper -/

/-- Call a static remote node or dial-out managed VM (`OrbNode`), supporting `mc? = none` for static nodes. -/
def callRemoteNodeHttpOpt
    (hub? : Option RelayHub)
    (mc? : Option ManagedComputeStore)
    (targetNodeId method pathQuery : String)
    (jsonBody? : Option JVal := none)
    (extraHeaders : Array (String × String) := #[])
    (timeoutMs : Nat := 15000) : IO (Except String (Nat × String × Option JVal × String × String)) := do
  let (_, staticNodes) ← loadStaticRemoteNodes
  let cleanPath := if pathQuery.startsWith "/" then pathQuery else "/" ++ pathQuery
  if let some sn := staticNodes.find? (fun n => n.id == targetNodeId) then
    let some tok ← resolveStaticNodeToken? sn
      | return .error s!"remote node `{sn.id}` has no token in `{sn.tokenEnv}`"
    let fullUrl := sn.baseUrl ++ cleanPath
    match ← sendJsonRequest method fullUrl (some tok) jsonBody? extraHeaders timeoutMs.toUInt32 with
    | .error e => return .error e
    | .ok (st, txt, jv?) => return .ok (st, txt, jv?, sn.id, tok)
  else
    let some mc := mc?
      | return .error s!"unknown remote node `{targetNodeId}`"
    callRemoteNodeHttp hub? mc targetNodeId method pathQuery jsonBody? extraHeaders timeoutMs

/-- Call a static node or dial-out managed VM with an exact byte body (uploads, chunks, downloads). -/
def callRemoteNodeRawOpt
    (hub? : Option RelayHub)
    (mc? : Option ManagedComputeStore)
    (targetNodeId method pathQuery : String)
    (bodyBytes : ByteArray)
    (contentType : String := "application/octet-stream")
    (extraHeaders : Array (String × String) := #[])
    (timeoutMs : Nat := 30000) : IO (Except String (Nat × String × Option JVal × String × String)) := do
  let (_, staticNodes) ← loadStaticRemoteNodes
  let cleanPath := if pathQuery.startsWith "/" then pathQuery else "/" ++ pathQuery
  if let some sn := staticNodes.find? (fun n => n.id == targetNodeId) then
    let some tok ← resolveStaticNodeToken? sn
      | return .error s!"remote node `{sn.id}` has no token in `{sn.tokenEnv}`"
    let mut hdrs := extraHeaders.push ("Authorization", s!"Bearer {tok}")
    if !bodyBytes.isEmpty then hdrs := hdrs.push ("Content-Type", contentType)
    match ← sendRequest method (sn.baseUrl ++ cleanPath) hdrs bodyBytes timeoutMs.toUInt32 67108864 with
    | .error e => return .error e
    | .ok resp =>
      let text := (String.fromUTF8? resp.body).getD ""
      let parsedJson := match OrbBin.Json.parseBytes resp.body with
        | .ok j => some j
        | .error _ => none
      return .ok (resp.status, text, parsedJson, sn.id, tok)
  else
    let some mc := mc?
      | return .error s!"unknown remote node `{targetNodeId}`"
    let some mid ← resolveManagedMachineId? mc targetNodeId
      | return .error s!"unknown remote node `{targetNodeId}`"
    let some hub := hub?
      | return .error "relay_hub_unavailable"
    let some (_, nodeTok) ← getManagedNodeAuth? mc mid
      | return .error s!"managed node `{mid}` has no enrolled token"
    let mut hdrs := extraHeaders.push ("Authorization", s!"Bearer {nodeTok}")
    if !bodyBytes.isEmpty then hdrs := hdrs.push ("Content-Type", contentType)
    match ← tunnelHttpToManagedMachine hub mc mid method cleanPath hdrs bodyBytes timeoutMs with
    | .error e => return .error e
    | .ok resp =>
      let text := (String.fromUTF8? resp.body).getD ""
      let parsedJson := match OrbBin.Json.parseBytes resp.body with
        | .ok j => some j
        | .error _ => none
      return .ok (resp.status, text, parsedJson, targetNodeId, nodeTok)

/-- Check whether `targetNodeId` resolves to a loopback HTTP URL (`127.0.0.1` or `localhost`). -/
private def isLoopbackStaticNode (targetNodeId : String) : IO Bool := do
  let (_, staticNodes) ← loadStaticRemoteNodes
  match staticNodes.find? (fun n => n.id == targetNodeId) with
  | none => return false
  | some sn =>
    let u := sn.baseUrl.toLower
    return u.startsWith "http://127.0.0.1" || u.startsWith "http://localhost" || u.startsWith "http://[::1]"

/-- The ready managed machine an unnamed managed target (`auto-managed`, or `auto`
    with no static fleet), or a sandbox name, may resolve to for `missionId`: one owned by that
    mission or an ancestor, or a user-owned one of the mission's own user. Never
    another mission's or another user's machine; with no mission, none. -/
def scopedReadyManagedMachine?
    (mc : ManagedComputeStore)
    (scope? : Option (CoreStore × String))
    (sandboxName : String := "") : IO (Option String) := do
  let some (store, missionId) := scope? | return none
  let mut lineage : Array String := #[]
  let mut current := missionId.trimAscii.toString
  let mut ownerUser := ""
  for depth in [0:8] do
    if current.isEmpty || lineage.contains current then break
    let .ok rows ← execParamQuery store.missionsDb
        "SELECT COALESCE(parent_mission_id,''), COALESCE(owner_user_id,'') FROM missions WHERE id=?1;" #[current]
      | break
    if rows.size < 2 then break
    lineage := lineage.push current
    if depth == 0 then ownerUser := (cell rows[1]! 1).trimAscii.toString
    current := (cell rows[1]! 0).trimAscii.toString
  if lineage.isEmpty then return none
  let .ok rows ← execParamQuery mc.db
      ("SELECT id, owner_mission, owner_kind, owner_user_id FROM managed_machines " ++
       "WHERE phase_code=1 AND cordoned=0 AND (?1='' OR sandbox_name=?1) ORDER BY last_poll_sec DESC, id;") #[sandboxName]
    | return none
  for row in rows.extract 1 rows.size do
    let ownerMission := cell row 1
    let allowed :=
      if ownerMission.isEmpty then cell row 2 != "mission" && cell row 3 == ownerUser
      else lineage.contains ownerMission
    if allowed && !(cell row 0).isEmpty then return some s!"managed-{cell row 0}"
  return none

/-- Resolve `"auto"`, `"auto-managed"`, or sandbox names into a concrete `targetNodeId` accepted by `callRemoteNodeHttpOpt`. -/
def resolveConcreteRemoteTargetNode
    (mc? : Option ManagedComputeStore)
    (rawTarget : String)
    (scope? : Option (CoreStore × String) := none)
    (planHarness? : Option String := none) : IO (Except String String) := do
  let clean := rawTarget.trimAscii.toString
  let cleanLow := clean.toLower
  if cleanLow.isEmpty || cleanLow == "local" || cleanLow == "client" then
    return .error "not_a_remote_target"
  let (_, staticNodes) ← loadStaticRemoteNodes
  if let some sn := staticNodes.find? (fun n => n.id.trimAscii.toString.toLower == cleanLow) then
    return .ok sn.id
  if cleanLow == "auto" || cleanLow.startsWith "auto:" then
    if let some (store, missionId) := scope? then
      if !staticNodes.isEmpty then
        let owner? ← getMission? store missionId
        let effPlanHarness? := planHarness?.orElse fun _ =>
          owner?.bind fun m => OrbBin.GoogleAiPlan.planHarnessFor? m.backend m.modelOverride
        let requested := (owner?.map (·.reservedDiskGib)).getD 0
        let excluded ← OrbCore.AutoPlacement.lineageExclusions store missionId
        let cands ← OrbCore.AutoPlacement.candidates store staticNodes requested
        if let some chosen := OrbCore.AutoPlacement.choose cands excluded effPlanHarness? then
          return .ok chosen
        if cands.any (!·.reserved) then
          return .error "no_eligible_node"
    else
      let canary ← NativeCanary.load
      if let some sn := staticNodes.find? (fun n => n.dedicatedOwner?.isNone && !canary.reserves n.id && !OrbCore.AutoPlacement.reserved n) then
        return .ok sn.id
    if let some mc := mc? then
      if let some node ← scopedReadyManagedMachine? mc scope? then return .ok node
    return .error "no_remote_nodes_available"
  if cleanLow == "auto-managed" || cleanLow.startsWith "auto-managed:" then
    let some mc := mc?
      | return .error "no_managed_machines_available"
    if let some node ← scopedReadyManagedMachine? mc scope? then return .ok node
    return .error "no_managed_machines_available"
  if let some mc := mc? then
    let cand := if clean.startsWith "managed-" then (clean.drop 8).toString else clean
    if let some _ ← getManagedMachine? mc cand then
      return .ok (if clean.startsWith "managed-" then clean else s!"managed-{cand}")
    -- A sandbox name is guessable, so it only names a machine the mission may use.
    if let some node ← scopedReadyManagedMachine? mc scope? clean then return .ok node
  return .ok clean

/-- Authoritatively resolve the remote node ID for an existing mission across `machine_transfers`,
    `missions.tags`, `missions.placement_kind`, `mission_runs.scope_unit`, `remote_node_jobs`,
    `managed_machines`, and fork / `/btw` parent lineage. -/
def resolveMissionRemoteNode?
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (missionId : String)
    (depth : Nat := 4) : IO (Option String) := do
  let mid := missionId.trimAscii.toString
  if mid.isEmpty then return none
  -- 1. Committed/activated machine transfer destination (`machine_transfers.data` JSON)
  if let .ok txRows ← execParamQuery store.missionsDb
      "SELECT COALESCE(data,'') FROM machine_transfers WHERE mission_id=?1 AND phase IN ('committed','activated') ORDER BY revision DESC, created_at DESC LIMIT 1;"
      #[mid] then
    if txRows.size > 1 then
      let rawTx := (cell txRows[1]! 0).trimAscii.toString
      if let .ok txJv := OrbBin.Json.parse rawTx then
        if let some destObj := txJv.field? "destination" then
          let kind := ((destObj.fieldStr? "kind").getD "").trimAscii.toString.toLower
          let destId := ((destObj.fieldStr? "id").getD "").trimAscii.toString
          if kind == "node" && !destId.isEmpty && destId != "local" && destId != "client" then
            return some destId
          if kind == "client" || kind == "core" || kind == "local" then
            return none
  -- 2. Mission tags and placement_kind
  let mut tags : Array String := #[]
  let mut placeKind : String := ""
  let mut parentMid : String := ""
  if let .ok mRows ← execParamQuery store.missionsDb
      "SELECT COALESCE(tags,'[]'), COALESCE(placement_kind,''), COALESCE(parent_mission_id,'') FROM missions WHERE id=?1;"
      #[mid] then
    if mRows.size > 1 then
      tags := parseTagsArray (cell mRows[1]! 0)
      placeKind := (cell mRows[1]! 1).trimAscii.toString
      parentMid := (cell mRows[1]! 2).trimAscii.toString
  -- A client-placed mission lives on the user's device and must never fall back to
  -- historical remote runs/jobs recorded before a machine transfer.
  if placeKind == "client" then
    return none
  let mut autoFallback? : Option String := none
  if let some rn := (extractTagValue? tags "remote-node:").orElse (fun _ => extractTagValue? tags "remote_node:") then
    let rnLow := rn.toLower
    if rnLow != "local" && rnLow != "client" then
      if rnLow == "auto" || rnLow.startsWith "auto:" then
        -- Fall through to this mission's own concrete run/job/orchestration/VM history first so
        -- legacy `auto` missions resolve to the concrete node that actually owns them.
        autoFallback? := some rn
      else
        return some rn
  if placeKind.startsWith "managed-" && placeKind != "managed" then
    return some placeKind
  -- 3. `mission_runs.scope_unit` (`remote-node:<id>`)
  if let .ok rRows ← execParamQuery store.missionsDb
      "SELECT COALESCE(scope_unit,'') FROM mission_runs WHERE mission_id=?1 AND COALESCE(scope_unit,'') LIKE 'remote-node:%' ORDER BY generation DESC, rowid DESC LIMIT 1;"
      #[mid] then
    if rRows.size > 1 then
      let su := (cell rRows[1]! 0).trimAscii.toString
      if su.startsWith "remote-node:" then
        let rn := (su.drop 12).trimAscii.toString
        if !rn.isEmpty && rn != "local" then
          return some rn
  -- 4. `remote_node_jobs` / `projects.remote_jobs` ledger (prefer non-terminal jobs, then latest updated_at/rowid)
  if let .ok jRows ← execParamQuery store.missionsDb
      ("SELECT COALESCE(node_id,'') FROM remote_node_jobs WHERE mission_id=?1 AND COALESCE(node_id,'')<>'' " ++
       "ORDER BY CASE WHEN state NOT IN " ++ Orb.States.JobState.finishedSql ++ " THEN 0 ELSE 1 END ASC, updated_at DESC, rowid DESC LIMIT 1;")
      #[mid] then
    if jRows.size > 1 then
      let jn := (cell jRows[1]! 0).trimAscii.toString
      if !jn.isEmpty && jn != "local" then
        return some jn
  if let .ok pjRows ← execParamQuery store.projectsDb
      ("SELECT COALESCE(node_id,'') FROM remote_jobs WHERE mission_id=?1 AND COALESCE(node_id,'')<>'' " ++
       "ORDER BY CASE WHEN state NOT IN " ++ Orb.States.JobState.finishedSql ++ " THEN 0 ELSE 1 END ASC, updated_at DESC, rowid DESC LIMIT 1;")
      #[mid] then
    if pjRows.size > 1 then
      let pjn := (cell pjRows[1]! 0).trimAscii.toString
      if !pjn.isEmpty && pjn != "local" then
        return some pjn
  -- 4b. `mission_orchestration_meta.placement_node_id`
  if let .ok oRows ← execParamQuery store.missionsDb
      "SELECT COALESCE(placement_node_id,'') FROM mission_orchestration_meta WHERE mission_id=?1 LIMIT 1;"
      #[mid] then
    if oRows.size > 1 then
      let pn := (cell oRows[1]! 0).trimAscii.toString
      if !pn.isEmpty && pn != "local" && pn != "client" && pn != "core" && pn != "orb-core" && pn != "agent-core" then
        return some pn
  -- 5. Managed VM owned by mission
  if placeKind == "managed_vm" then
    if let some mc := mc? then
      if let .ok vmRows ← execParamQuery mc.db
          "SELECT id FROM managed_machines WHERE owner_mission=?1 AND phase_code<>3 ORDER BY created_at_sec DESC, id LIMIT 1;"
          #[mid] then
        if vmRows.size > 1 then
          let vmid := (cell vmRows[1]! 0).trimAscii.toString
          if !vmid.isEmpty then
            return some s!"managed-{vmid}"
  -- Respect an explicit `remote-node:auto` tag on this mission before inheriting an ancestor's node.
  if let some af := autoFallback? then
    return some af
  -- 6. Recurse into fork / `/btw` parent when workspace is inherited
  if depth > 0 then
    let anc? :=
      (extractTagValue? tags "fork-workspace:")
        |>.orElse (fun _ => extractTagValue? tags "btw-parent:")
        |>.orElse (fun _ => extractTagValue? tags "forked-from:")
        |>.orElse (fun _ => if parentMid.isEmpty then none else some parentMid)
    if let some anc := anc? then
      if anc != mid then
        if let some ancNode ← resolveMissionRemoteNode? store mc? anc (depth - 1) then
          return some ancNode
  return none

/-- Trust classification for secret delivery, shared by direct retrieval and
    approval polling. A managed binding is sufficient even before enrollment;
    unresolved automatic placement is not evidence of a trusted host. -/
def missionHasManagedPlacement (store : CoreStore) (mc? : Option ManagedComputeStore)
    (missionId : String) : IO Bool := do
  if missionId.isEmpty then return false
  match ← execParamQuery store.missionsDb
      "SELECT COALESCE(placement_kind,'') FROM missions WHERE id=?1;" #[missionId] with
  | .error _ => return true
  | .ok rows =>
    let kind := (rows[1]?.bind (·[0]?)).getD ""
    if rows.size < 2 || kind == "managed_vm" || kind.startsWith "managed-" then return true
  if let some mc := mc? then
    -- Preserve the wait path's existing restriction for an owned VM or active claim.
    match ← execParamQuery mc.db
        ("SELECT 1 FROM managed_machines WHERE owner_mission=?1 AND phase_code<>3 " ++
         "UNION ALL SELECT 1 FROM managed_vm_claims WHERE owner_mission=?1 AND phase_code=1 LIMIT 1;")
        #[missionId] with
    | .error _ => return true
    | .ok rows => if rows.size > 1 then return true
  -- A bound job is stronger evidence than a placement request such as `auto`.
  -- In particular, the static fleet may have changed since dispatch.
  if let .ok rows ← execParamQuery store.missionsDb
      ("SELECT node_id FROM remote_node_jobs WHERE mission_id=?1 AND node_id<>'' " ++
       "AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ " " ++
       "ORDER BY updated_at DESC, rowid DESC LIMIT 1;") #[missionId] then
    if ((rows[1]?.bind (·[0]?)).getD "").startsWith "managed-" then return true
  let some target ← resolveMissionRemoteNode? store mc? missionId | return false
  if target.startsWith "managed-" || target == "auto-managed" || target.startsWith "auto-managed:" then
    return true
  let concrete ← resolveConcreteRemoteTargetNode mc? target (some (store, missionId))
  return match concrete with
  | .ok node => node.startsWith "managed-"
  | .error _ => true

/-! ## Remote Harness Command & Environment Construction -/

private def ensureDurableJobsTableLocal (store : CoreStore) : IO Unit := do
  OrbCore.RemoteFleetAndRelay.ensureDurableJobsTable store
  discard <| execParamQuery store.projectsDb
    ("CREATE TABLE IF NOT EXISTS remote_jobs (" ++
     "job_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, node_id TEXT NOT NULL, kind TEXT NOT NULL, " ++
     "state TEXT NOT NULL, identity_version INTEGER NOT NULL DEFAULT 0, identity_hash TEXT, identity_json TEXT, " ++
     "submission_sequence INTEGER NOT NULL DEFAULT 0, started_at TEXT NOT NULL, accepted_at TEXT, heartbeat_at TEXT, " ++
     "finished_at TEXT, exit_status INTEGER, artifacts_json TEXT NOT NULL DEFAULT '[]', " ++
     "wake_required INTEGER NOT NULL DEFAULT 0, wake_delivered_at TEXT, wake_suppressed_by TEXT, updated_at TEXT NOT NULL);")
    #[]

/-- Extra entries for Pi's `models.json` (`OrbBin.HarnessProxy.piModelsJson`) beyond its default
    catalog: the mission's own model and every model the owner can route, so mid-session
    `set_model` can reach any of them. Shared by node turns and Core-host turns. -/
def piCatalogFor (store : CoreStore) (ownerUserId bootstrapAdminId modelKey : String) : IO (Array (String × String)) := do
  let ownerAdmin := ownerUserId.isEmpty || ownerUserId == bootstrapAdminId
  let mut extra : Array (String × String) := #[(modelKey, modelKey)]
  for opt in ← configuredOpenCodeOptions store ownerUserId ownerAdmin do
    if let some v := opt.fieldStr? "value" then
      extra := extra.push (v, (opt.fieldStr? "label").getD v)
  return extra

/-- The versioned Pi MCP bridge shipped with this Core release. -/
private def embeddedPiOrbExtensionTs : String :=
  include_str "../pi/orb-extension/index.ts"

/-- Hosts an Antigravity turn's commands reach directly instead of through the account relay:
    loopback and GitHub. Only Google must see the account's exit; GitHub's Go client (`gh`)
    cannot use a `socks5h` proxy ("error connecting to socks5h", 10 Dec 2026), and a bare
    domain here also covers its subdomains (`api.github.com`) for curl, git and Go. -/
def antigravityNoProxyHosts : String :=
  "127.0.0.1,localhost,::1,github.com,githubusercontent.com"

/-- Proxy environment that sends every request of an `agy` turn (and of the commands it runs)
    through one account's relay URL (Core's account relay over the mesh, `socks5h`), except to
    `antigravityNoProxyHosts` and Core's own API host. One rule for fleet nodes, Core-host turns
    and missions on the user's computer. -/
def antigravityVpnProxyEnvPairs (proxyUrl apiBase : String) : Array (String × String) :=
  let apiHost := match parseUrl apiBase with
    | .ok u => u.host.trimAscii.toString
    | .error _ => ""
  let noProxy := if apiHost.isEmpty then antigravityNoProxyHosts
    else s!"{antigravityNoProxyHosts},{apiHost}"
  #[
    ("HTTPS_PROXY", proxyUrl),
    ("https_proxy", proxyUrl),
    ("HTTP_PROXY", proxyUrl),
    ("http_proxy", proxyUrl),
    ("ALL_PROXY", proxyUrl),
    ("all_proxy", proxyUrl),
    ("NO_PROXY", noProxy),
    ("no_proxy", noProxy)
  ]

/-- Resolve AirVPN SOCKS5 proxy environment variables for a native Antigravity turn.
    Returns `#[]` when the account uses Direct routing, and fails closed if an AirVPN
    preference is configured but the tunnel or mesh relay is unavailable. -/
def resolveAntigravityVpnProxyEnvs
    (store : CoreStore)
    (sup : RemoteJobSupervisor)
    (accountId? : Option String)
    (apiBase : String)
    (http : Bool := false) : IO (Except String (Array (String × String))) := do
  let some acct := accountId?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) | return .ok #[]
  let .ok pref? ← OrbCore.AccountVpnRoutes.read store.missionsDb acct
    | return .error "antigravity_vpn_route_store_unavailable"
  let some pref := pref? | return .ok #[]
  let some pool := sup.vpnPool? | return .error "antigravity_vpn_coordinator_unavailable"
  if let .error e ← OrbCore.AccountVpnPool.allocate pool store.rootDir sup.vpnCoordinatorDir
      store.missionsDb acct "antigravity" pref then
    return .error s!"antigravity_vpn_unavailable:{e}"
  let some buildUrl := sup.vpnMeshRelayUrl? | return .error "antigravity_vpn_relay_unconfigured"
  let some proxyUrl := buildUrl "antigravity" acct | return .error "antigravity_vpn_relay_unconfigured"
  -- OpenCode and Pi (`fetch` in Bun and Node) speak only HTTP `CONNECT` to a proxy.
  let proxyUrl := if http then OrbCore.AccountVpnRelay.httpProxyUrl proxyUrl else proxyUrl
  return .ok (antigravityVpnProxyEnvPairs proxyUrl apiBase)

/-- Provider category whose login a harness uses without Core's router
    (`Orb.LaunchAdmission.harnessVpnCategory?`). -/
def harnessVpnCategory? (harness : String) : Option String :=
  Orb.LaunchAdmission.harnessVpnCategory? harness

/-- Core's accounts as a launch decision sees them (`Orb.LaunchAdmission.Account`): every listed
    account with whether it has a VPN route. A route left on an account Core no longer lists is
    kept as an account of no provider, so it still stops OpenCode and Pi on their own login.
    Fails closed when a route cannot be read. -/
def launchAccounts (store : CoreStore) (coreWorkDir : String) (ownerUserId : String := "") :
    IO (Except String (Array Orb.LaunchAdmission.Account)) := do
  let prefs ← if ownerUserId.isEmpty then pure #[] else getUserProviderPrefs store ownerUserId
  let mut out : Array Orb.LaunchAdmission.Account := #[]
  for hp in ← loadHydratedProviders store coreWorkDir do
    match ← OrbCore.AccountVpnRoutes.snapshot store.missionsDb hp.id with
    | .error e => return .error e
    | .ok route =>
      out := out.push {
        id := hp.id, provider := hp.providerType,
        vpn := match route with | .vpn _ => true | .direct _ => false
        enabled := hp.enabled && isUserProviderEnabled prefs hp.id
        hasLogin := !hp.boundOauthFile.isEmpty
        reserveOnly := hp.reserveOnly
        softCap := (hp.maxConcurrency?.map UInt32.toNat).getD Orb.LaunchAdmission.defaultAntigravitySoftCap }
  if !out.any (·.vpn) then
    match ← OrbCore.AccountVpnRoutes.anyVpnConfigured store.missionsDb with
    | .error e => return .error e
    | .ok true => out := out.push { id := "", provider := "", vpn := true, enabled := false, hasLogin := false }
    | .ok false => pure ()
  return .ok out

/-- Whether `harness` must not run on its own login because an account it could reach that way
    has a VPN route (`Orb.LaunchAdmission.vpnBlocksOwnLogin`). Fails closed. -/
def vpnBlocksOwnLogin? (store : CoreStore) (coreWorkDir harness : String) : IO (Except String Bool) := do
  match ← launchAccounts store coreWorkDir with
  | .error e => return .error e
  | .ok accounts => return .ok (Orb.LaunchAdmission.vpnBlocksOwnLogin harness accounts)

private def wrapWithRemoteMcp (harness innerCmd : String) : String :=
  s!"if [ -x /usr/local/bin/sandboxed-mcp ]; then /usr/local/bin/sandboxed-mcp launch --harness {harness} -- {innerCmd}; else {innerCmd}; fi"

/-- True unless operator explicitly forces legacy stdio `sandboxed-mcp launch` fallback. -/
def useDirectHttpMcp : IO Bool := do
  let legacy := ((← IO.getEnv "ORB_USE_LEGACY_STDIO_MCP").getD "").trimAscii.toString.toLower
  return !(legacy == "1" || legacy == "true" || legacy == "yes")

/-- Shell prelude that writes a private `0600` Claude Code Streamable HTTP MCP config file
    (cleaned on EXIT) without placing `SANDBOXED_MCP_TOKEN` in CLI argv or holding any lock. -/
def buildClaudeHttpMcpPrelude (rpcUrl : String) : String :=
  let urlJson := jsonEscape rpcUrl
  s!"orb_claude_mcp=\"$(umask 077 && mktemp)\" || exit 1; " ++
  "trap 'rm -f \"$orb_claude_mcp\"' EXIT; " ++
  "if [ -x /usr/local/bin/sandboxed-mcp ] && [ -n \"${SANDBOXED_MCP_API_URL:-}\" ]; then " ++
  "printf '{\"mcpServers\":{\"sandboxed\":{\"command\":\"/usr/local/bin/sandboxed-mcp\",\"args\":[],\"env\":{\"SANDBOXED_MCP_API_URL\":\"%s\",\"SANDBOXED_MCP_TOKEN\":\"%s\",\"SANDBOXED_SH_MISSION_ID\":\"%s\"}}}}\\n' \"$SANDBOXED_MCP_API_URL\" \"$SANDBOXED_MCP_TOKEN\" \"${SANDBOXED_SH_MISSION_ID:-}\" > \"$orb_claude_mcp\" || exit 1; " ++
  s!"else printf '\{\"mcpServers\":\{\"sandboxed\":\{\"type\":\"http\",\"url\":%s,\"headers\":\{\"Authorization\":\"Bearer %s\"}}}}\\n' {shellSingleQuote urlJson} \"$SANDBOXED_MCP_TOKEN\" > \"$orb_claude_mcp\" || exit 1; fi; "

/-- Codex `-c` overrides for direct Streamable HTTP MCP using `bearer_token_env_var` (no token in argv). -/
def buildCodexHttpMcpArgs (rpcUrl : String) : String :=
  " -c " ++ shellSingleQuote s!"mcp_servers.sandboxed.url={jsonEscape rpcUrl}" ++
  " -c 'mcp_servers.sandboxed.bearer_token_env_var=\"SANDBOXED_MCP_TOKEN\"'" ++
  " -c 'mcp_servers.sandboxed.startup_timeout_sec=30'" ++
  " -c 'mcp_servers.sandboxed.tool_timeout_sec=60'" ++
  " -c 'mcp_servers.sandboxed.enabled=true'" ++
  " -c 'mcp_servers.sandboxed.default_tools_approval_mode=\"approve\"'"

/-- Shell prelude that atomically writes Antigravity's `$HOME/.gemini/config/mcp_config.json` (`0600`)
    pointing `sandboxed` directly at Core's Streamable HTTP MCP endpoint (`serverUrl` + Bearer header).
    Eliminates `.agents/.sandboxed-mcp.lock` and workspace `.agents/mcp_config.json` lock contention. -/
def buildAntigravityHttpMcpPrelude (rpcUrl : String) : String :=
  let urlJson := jsonEscape rpcUrl
  s!"(umask 077; mkdir -p \"$HOME/.gemini/config\"; tmp=\"$HOME/.gemini/config/.mcp_config.json.$$\"; " ++
  "if [ -x /usr/local/bin/sandboxed-mcp ] && [ -n \"${SANDBOXED_MCP_API_URL:-}\" ]; then " ++
  "printf '{\"mcpServers\":{\"sandboxed\":{\"command\":\"/usr/local/bin/sandboxed-mcp\",\"args\":[],\"env\":{\"SANDBOXED_MCP_API_URL\":\"%s\",\"SANDBOXED_MCP_TOKEN\":\"%s\",\"SANDBOXED_SH_MISSION_ID\":\"%s\"},\"disabled\":false}}}\\n' \"$SANDBOXED_MCP_API_URL\" \"$SANDBOXED_MCP_TOKEN\" \"${SANDBOXED_SH_MISSION_ID:-}\" > \"$tmp\"; " ++
  s!"else printf '\{\"mcpServers\":\{\"sandboxed\":\{\"serverUrl\":%s,\"headers\":\{\"Authorization\":\"Bearer %s\"},\"disabled\":false}}}\\n' {shellSingleQuote urlJson} \"$SANDBOXED_MCP_TOKEN\" > \"$tmp\"; fi && " ++
  "mv -f \"$tmp\" \"$HOME/.gemini/config/mcp_config.json\") || exit 1; "

private def claudeMcpParts (mcpRpcUrl? : Option String) : String × String × Bool :=
  match mcpRpcUrl? with
  | some rpcUrl => (buildClaudeHttpMcpPrelude rpcUrl, " --mcp-config \"$orb_claude_mcp\"", false)
  | none => ("", "", true)

private def codexMcpParts (mcpRpcUrl? : Option String) : String × Bool :=
  match mcpRpcUrl? with
  | some rpcUrl => (buildCodexHttpMcpArgs rpcUrl, false)
  | none => ("", true)

private def antigravityMcpCommand (mcpRpcUrl? : Option String) (isGoal : Bool) (inner : String) : String :=
  match mcpRpcUrl? with
  | some rpcUrl => buildAntigravityHttpMcpPrelude rpcUrl ++ inner
  | none =>
    if isGoal then "/usr/local/bin/sandboxed-mcp launch --harness antigravity -- " ++ inner
    else wrapWithRemoteMcp "antigravity" inner

private def buildWorkspacePrefix (coreWorkDir workingDir : String) (tags : Array String) : String :=
  let cleanWd := workingDir.trimAscii.toString
  if cleanWd.isEmpty then
    match extractTagValue? tags "fork-workspace:" with
    | some srcId =>
      if isSafeWorkspaceIdSeg srcId then
        s!"fork_root=$(pwd -P); fork_root=$\{fork_root%/*}; fork_dir=\"$fork_root/{srcId}\"; " ++
        "[ -d \"$fork_dir\" ] && [ ! -L \"$fork_dir\" ] || { echo 'Fork workspace unavailable' >&2; exit 78; }; " ++
        "cd -- \"$fork_dir\" || exit 78; "
      else ""
    | none => ""
  else if cleanWd != coreWorkDir.trimAscii.toString then
    s!"cd -- {shellSingleQuote cleanWd} || exit 78; "
  else
    ""

structure RemoteTurnSpec where
  missionId          : String
  targetNodeId       : String
  backend            : String
  modelOverride      : String := ""
  modelEffort        : String := ""
  workingDirectory   : String := ""
  project            : String := ""
  ownerUserId        : String := ""
  authorityMode      : String := "writer"
  placementKind      : String := "managed"
  reservedDiskGib    : UInt64 := 0
  tagsJson           : String := "[]"
  prompt             : String
  resumeSessionId?   : Option String := none
  sideQuestion       : Bool := false
  companionOf?       : Option String := none
  coordinatorPrio    : Bool := false
  rawCommandOverride?: Option String := none
  -- Empty claim ID is the initial Goal launch; otherwise it is a durable continuation UUID.
  goalDispatch?        : Option (String × UInt64) := none
  wakeupClaim?         : Option WakeupClaim := none
  -- Optional generation fence for ordinary dispatches (default: current mission generation).
  expectedGeneration?  : Option Nat := none
  -- Set only by poller/pump follow-up handoff after the prior turn's job and run have terminated.
  allowFollowupHandoff : Bool := false
  -- Set only by fresh mission creation (`start_mission`/`consult_model`) when the newly inserted
  -- mission row starts with `status='active'` before its first job/run row is created.
  allowFreshInitialLaunch : Bool := false
  deriving Repr

/-- Remote execution uses the stored tenant's Linux identity and a dedicated
    node or that tenant's VM. Static metadata is Core configuration, never tool
    arguments; aliases and control-plane labels cannot bypass the placement gate. -/
def authorizeRemotePlacement (mc? : Option ManagedComputeStore) (owner : UserRecord)
    (target : String) (nodes : Array StaticRemoteNode) : IO (Except String Unit) := do
  if owner.disabled then return .error "remote_owner_unavailable"
  if owner.role == "admin" then return .ok ()
  let node? := nodes.find? (·.id == target)
  let managed := node?.isNone && target.startsWith "managed-"
  let targetKind : UInt8 := if node?.isSome then 2 else if managed then 3 else 0
  let adminOnly : UInt8 := if (node?.map OrbCore.AutoPlacement.reserved).getD (!managed) then 1 else 0
  let validUx : UInt8 := if (owner.unixUsername?.map Orb.Kernel.validUnixUsername).getD false then 1 else 0
  unless Orb.Kernel.placementRoleAdmit 0 targetKind adminOnly validUx == 1 do
    return .error "remote_placement_forbidden"
  if managed then
    let some mc := mc? | return .error "remote_placement_forbidden"
    let some (machine, _) ← getManagedMachine? mc (target.drop 8).toString
      | return .error "remote_placement_forbidden"
    unless machine.ownerUserId == owner.id do return .error "remote_placement_forbidden"
  return .ok ()

/-- A call site omitting `ownerUserId` must never mint admin MCP/proxy/node
    credentials for a member's mission. Bind it before any credential or host I/O. -/
def bindRemoteTurnOwner (store : CoreStore) (mc? : Option ManagedComputeStore)
    (spec : RemoteTurnSpec) (target : String) (nodes : Array StaticRemoteNode) : IO (Except String RemoteTurnSpec) := do
  let some mission ← getMission? store spec.missionId | return .error "remote_mission_missing"
  unless spec.ownerUserId.isEmpty || spec.ownerUserId == mission.ownerUserId do
    return .error "remote_owner_mismatch"
  let ownedSpec := { spec with ownerUserId := mission.ownerUserId }
  if mission.ownerUserId.isEmpty then return .ok ownedSpec
  let some owner ← getUserById? store mission.ownerUserId | return .error "remote_owner_unavailable"
  if let .error error ← authorizeRemotePlacement mc? owner target nodes then return .error error
  return .ok ownedSpec

structure PreparedRemoteCommand where
  managedCodex          : Bool := false
  command               : String
  envPairs              : Array (String × String)
  managedAuth           : Array String
  proxyToken            : String
  antigravityAccountId? : Option String := none
  antigravityOauthFile? : Option String := none

/-- The public API and router origins a node turn calls back: this process's environment only.
    On 30 Nov 2026 dev Core had no router URL of its own, took prod's `SANDBOXED_PROXY_PUBLIC_URL`
    from `/etc/open_agent/open_agent.env`, and sent its node turns to prod's router, which refused
    dev's mission tokens (`401 unauthorized_proxy`). An empty router origin means the API one. -/
def resolveRemoteCallbackUrls (sup : RemoteJobSupervisor) (targetNodeId : String) : IO (String × String) := do
  let origin := fun (k : String) => do
    pure (trimTrailingSlashes ((← lookupInstanceEnv? k).getD ""))
  let pubApiRaw ← origin "SANDBOXED_PUBLIC_URL"
  let pubProxyRaw ← origin "SANDBOXED_PROXY_PUBLIC_URL"
  let apiBase ←
    if !pubApiRaw.isEmpty then
      pure pubApiRaw
    else do
      let bPort ← sup.boundPortRef.get
      let isLoop ← isLoopbackStaticNode targetNodeId
      if bPort > 0 && (isLoop || sup.devMode) then
        pure s!"http://127.0.0.1:{bPort}"
      else
        pure ""
  let proxyBase := if !pubProxyRaw.isEmpty then pubProxyRaw else apiBase
  return (apiBase, proxyBase)

def mintMissionScopedMcpEnv
    (store : CoreStore)
    (sup : RemoteJobSupervisor)
    (missionId ownerUid project apiBaseUrl : String)
    (sideQuestion : Bool)
    (nowSec : UInt64) (jobId : String := "") : IO (Array (String × String)) := do
  if apiBaseUrl.isEmpty then return #[]
  let sid ← newUuidV4
  let exp := nowSec + 86400
  let hardExp := nowSec + 86400 * 7
  let role := if sideQuestion then "executor" else "executor"
  let projScoped := if project.isEmpty then "0" else "1"
  let insRes ← execParamQuery store.projectsDb
    ("INSERT INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind,client_label,host_hint,project_scope,project_scoped,hard_expires_at) " ++
     "VALUES(?1,?2,?3,CAST(?4 AS INTEGER),0,'mission','remote_harness','orb_node',?5,CAST(?6 AS INTEGER),CAST(?7 AS INTEGER));")
    #[sid, ownerUid, missionId, s!"{exp}", project, projScoped, s!"{hardExp}"]
  if let .error _ := insRes then
    discard <| execParamQuery store.projectsDb
      ("INSERT INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind,client_label,host_hint,project_scope,hard_expires_at) " ++
       "VALUES(?1,?2,?3,CAST(?4 AS INTEGER),0,'mission','remote_harness','orb_node',?5,CAST(?6 AS INTEGER));")
      #[sid, ownerUid, missionId, s!"{exp}", project, s!"{hardExp}"]
  if !sideQuestion && !jobId.isEmpty then
    discard <| execParamQuery store.projectsDb
      "UPDATE mcp_sessions_v1 SET remote_job_id=?3 WHERE id=?1 AND mission_id=?2;"
      #[sid, missionId, jobId]
  let claims : McpSessionClaims := {
    sessionId     := sid
    missionId     := missionId
    role          := role
    project       := project
    isExternal    := false
    expiresAt     := exp
    hardExpiresAt := hardExp
  }
  let mcpTok := mintScopedMcpToken sup.jwtSecret claims
  return #[
    ("SANDBOXED_MCP_API_URL", apiBaseUrl),
    ("SANDBOXED_MCP_TOKEN", mcpTok),
    ("SANDBOXED_SH_MISSION_ID", missionId),
    ("SANDBOXED_MCP_WRAPPER", "/usr/local/bin/sandboxed-mcp")
  ]

/-- Normalize an Antigravity OAuth `timestamp` (which may be in Unix seconds or
    milliseconds) plus `expires_in` seconds into Unix epoch milliseconds for
    `PUT /managed-auth/antigravity`. -/
def normalizeAntigravityExpiresAtMs (ts expIn : Nat) : Nat :=
  if ts == 0 then 1893456000000
  else
    let tsSec := if ts > 100000000000 then ts / 1000 else ts
    (tsSec + expIn) * 1000

/-- Read the active admin Antigravity OAuth payload (`access_token`, `refresh_token`, `expires_at`)
    from `CLI_PROXY_AUTH_DIR` so Core can keep static admin-owned fleet nodes synchronized
    across routine OAuth token rotations without manually copying credentials. -/
def readAdminAntigravitySyncPayload? (boundFile : String) : IO (Option JVal) := do
  if boundFile.isEmpty || !boundFile.endsWith ".json" || boundFile.contains '/' || boundFile.contains '\\' then
    return none
  let dirs ← candidateCliProxyAuthDirs
  for d in dirs do
    for cand in #[System.FilePath.mk d / boundFile, System.FilePath.mk d / "auth" / boundFile] do
      if ← cand.pathExists then
        if let some raw ← (try some <$> IO.FS.readFile cand catch _ => pure none) then
          if let .ok jv := OrbBin.Json.parse raw then
            if (jv.fieldBool? "disabled") == some true then return none
            let access := ((jv.fieldStr? "access_token").getD "").trimAscii.toString
            let refresh := ((jv.fieldStr? "refresh_token").getD "").trimAscii.toString
            if access.isEmpty || refresh.isEmpty then return none
            let ts := (jv.fieldNat? "timestamp").getD 0
            let expIn := (jv.fieldNat? "expires_in").getD 3600
            let expiresAtMs := normalizeAntigravityExpiresAtMs ts expIn
            return some (.obj #[
              ("access_token", .str access),
              ("refresh_token", .str refresh),
              ("expires_at", .nat expiresAtMs)
            ])
  return none

/-- Give a Core-host `agy` turn the login of `oauthFile` (a sidecar credential), in a private home of
    its mission (`<root>/core-turns/agy-home/<mission>`, like Codex's `CODEX_HOME`), in the shape a
    node writes for an account slot (`OrbNode.Server.installAntigravityAuth`). Returns the
    directory to use as `HOME`. A turn then runs as the account Core chose, never as whatever login
    the host has. -/
def installCoreHostAntigravityLogin (root missionId oauthFile : String) (accountId : String := "") :
    IO (Except String String) := do
  let some payload ← readAdminAntigravitySyncPayload? oauthFile
    | return .error "antigravity_login_unavailable"
  let safeMission := String.ofList (missionId.toList.filter fun c => c.isAlphanum || c == '-' || c == '_')
  if safeMission.isEmpty then return .error "antigravity_login_unavailable"
  let home := System.FilePath.mk root / "core-turns" / "agy-home" / safeMission
  let expiresSec := ((payload.fieldNat? "expires_at").getD 0) / 1000
  let doc := OrbBin.HarnessProxy.antigravityLoginDocument ((payload.fieldStr? "access_token").getD "")
    ((payload.fieldStr? "refresh_token").getD "") (formatEpochIso8601Utc expiresSec.toUInt64)
  if let .error _ ← ensurePrivateDir0700 home then return .error "antigravity_login_unavailable"
  let file := home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
  if let .error _ ← writeAtomicPrivate0600 file doc.toUTF8 then return .error "antigravity_login_unavailable"
  -- Deny `agy`'s built-in `schedule` tool, whose cron would keep the turn running for an hour
  -- (`ClaudeControl.antigravityNoScheduleHooksJson`, as node turns install it).
  if let .error _ ← writeAtomicPrivate0600 (home / ".gemini" / "config" / "hooks.json")
      (OrbBin.ClaudeControl.antigravityNoScheduleHooksJson ++ "\n").toUTF8 then
    return .error "antigravity_login_unavailable"
  -- Which account this turn runs as, so its end can park that account and fail over
  -- (`coreHostAntigravityAccount?`, `Control.onTurnFinished`).
  if !accountId.isEmpty then
    discard <| writeAtomicPrivate0600 (home / ".orb-antigravity-account") accountId.toUTF8
  return .ok home.toString

/-- The account `installCoreHostAntigravityLogin` last gave `missionId`'s Core-host turns. -/
def coreHostAntigravityAccount? (root missionId : String) : IO (Option String) := do
  let safeMission := String.ofList (missionId.toList.filter fun c => c.isAlphanum || c == '-' || c == '_')
  if safeMission.isEmpty then return none
  let file := System.FilePath.mk root / "core-turns" / "agy-home" / safeMission / ".orb-antigravity-account"
  let raw ← try IO.FS.readFile file catch _ => pure ""
  let id := raw.trimAscii.toString
  return if id.isEmpty then none else some id

open Orb.LaunchAdmission (Availability)

/-- Quota pool family of an Antigravity model ID (`"gemini-pro"`, `"gemini-flash"`, `"gemini"`,
    `"claude"`, `"gpt"`, `"image"`). Gemini Pro (`carbon`, `argon`, `agy-*`, `pro`) and Gemini
    Flash (`neon`, `flash`) have independent upstream 429 pools (`cli_quota_429:gemini-pro` vs
    `cli_quota_429:gemini-flash`), so exhausting Carbon never parks Neon (or vice versa).
    When `model` is empty (`agy` invoked without `--model`), `agy` runs its default Gemini model. -/
def antigravityModelQuotaPool (model : String) : String :=
  let raw := model.trimAscii.toString.toLower
  let m := if raw.startsWith "antigravity/" then (raw.drop 12).toString else raw
  let has (sub : String) : Bool := (m.splitOn sub).length > 1
  if m.isEmpty then "gemini"
  else if has "claude" then "claude"
  else if has "gpt" then "gpt"
  else if has "image" then "image"
  else if has "neon" || has "flash" then "gemini-flash"
  else if has "carbon" || has "argon" || has "pro" || m.startsWith "agy-" then "gemini-pro"
  else if has "gemini" then "gemini"
  else ""

/-- Whether an `antigravity_windows` / `sandboxed_gemini_windows` entry `w` meters `model`.
    Unlabeled windows and account-wide `cli_quota_429` parks apply to every model; pool-labeled
    windows (`"Gemini · 5h"`, `"Claude & GPT · Weekly"`, `"Image"`, `cli_quota_429:gemini-pro`,
    `cli_quota_429:gemini-flash`, `cli_quota_429:<pool>`) apply only to models in that pool so an
    exhausted `Claude & GPT` or `gemini-pro` pool never blocks `gemini-flash` turns (or vice versa). -/
def antigravityWindowAppliesToModel (w : JVal) (model : String) : Bool :=
  let lbl := ((w.fieldStr? "label").getD "").trimAscii.toString.toLower
  if lbl.isEmpty || lbl == "cli_quota_429" then true
  else
    let pool := antigravityModelQuotaPool model
    if pool.isEmpty then true
    else
      let has (sub : String) : Bool := (lbl.splitOn sub).length > 1
      let winHasClaude := has "claude"
      let winHasGpt := has "gpt"
      let winHasImage := has "image"
      let winHasGemini := has "gemini"
      if winHasClaude || winHasGpt then
        (winHasClaude && pool == "claude") || (winHasGpt && pool == "gpt")
      else if winHasImage then
        pool == "image"
      else if winHasGemini then
        if pool != "gemini" && pool != "gemini-pro" && pool != "gemini-flash" then false
        else if has "pro" && !has "flash" then pool != "gemini-flash"
        else if has "flash" && !has "pro" then pool != "gemini-pro"
        else true
      else true

/-- True when an Antigravity account is on the free/starter plan (`Antigravity Starter Quota`)
    which only exposes `Gemini 4 Hydrogen` and cannot serve Ultra-only models like Neon, Carbon,
    Argon, Claude, or GPT. -/
private def antigravityStarterPlanBlocksModel (payload : JVal) (model : String) : Bool :=
  let plan := ((payload.fieldStr? "antigravity_plan").getD "").toLower
  if !plan.contains "starter" then false
  else
    let m := model.trimAscii.toString.toLower
    if m.isEmpty || m.contains "hydrogen" then false
    else true

private def antigravityAvailability
    (store : CoreStore) (hub? : Option ProviderRuntimeHub)
    (hp : HydratedProvider) (nowSec : UInt64) (model : String) : IO Availability := do
  let .ok rows ← execParamQuery store.missionsDb
      "SELECT 1 FROM provider_auth_health WHERE account_key=?1 LIMIT 1;" #[hp.id]
    | return .unavailable
  if rows.size > 1 then return .unavailable
  let observe := fun (state : Availability) (w : JVal) =>
    if antigravityWindowAppliesToModel w model then state.both (usageWindowAvailability w nowSec) else state
  let mut result := Availability.ready
  if let some hub := hub? then
    let entries ← hub.mu.atomically (do return (← get).usageEntries)
    if let some entry := entries.find? (fun e => e.providerId == hp.id) then
      let st := entry.payload.fieldStr? "status"
      if st == some "needs_reauth" || st == some "needs_verification" ||
          antigravityStarterPlanBlocksModel entry.payload model then return .unavailable
      result := ((entry.payload.fieldArr? "antigravity_windows").getD #[]).foldl observe result
  if !hp.boundOauthFile.isEmpty then
    for dir in ← candidateCliProxyAuthDirs do
      let fp := System.FilePath.mk s!"{dir}/{hp.boundOauthFile}"
      if ← fp.pathExists then
        let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) | return .unavailable
        let .ok jv := OrbBin.Json.parse raw | return .unavailable
        if antigravityStarterPlanBlocksModel jv model then return .unavailable
        match jv.field? "sandboxed_gemini_windows" with
        | some (.arr ws) => result := ws.foldl observe result
        | some (.obj kvs) => result := kvs.foldl (fun acc kv => observe acc kv.2) result
        | _ => pure ()
        break
  return result

/-- Record a live Antigravity CLI `429 RESOURCE_EXHAUSTED` quota hit on the account that just ran,
    both in `ProviderRuntimeHub`'s in-memory usage cache and durably in the CLIProxyAPI auth file's
    `sandboxed_gemini_windows`, so subsequent turns immediately rotate to another healthy account.
    When `model` names a known quota pool (`gemini-pro`, `gemini-flash`, `gemini`, `claude`, `gpt`,
    `image`), only that pool is parked (`cli_quota_429:<pool>`); when `model` is empty (account-wide
    verification / ToS ban or unspecified), the whole account is parked (`cli_quota_429`). -/
def recordAntigravityQuotaExhaustion
    (hub? : Option ProviderRuntimeHub)
    (accountId? oauthFile? : Option String)
    (nowSec resetAt : UInt64)
    (model : String := "") : IO Unit := do
  let pool := if model.trimAscii.isEmpty then "" else antigravityModelQuotaPool model
  let winLabel := if pool.isEmpty then "cli_quota_429" else s!"cli_quota_429:{pool}"
  let win : JVal := .obj #[
    ("label", .str winLabel),
    ("used_percent", .num "100.0"),
    ("reset_at", .num s!"{resetAt}")
  ]
  if let (some hub, some aid) := (hub?, accountId?) then
    if !aid.isEmpty then
      let nowIso := formatEpochIso8601Utc nowSec
      hub.mu.atomically do
        let st ← get
        let existing? := st.usageEntries.find? (fun e => e.providerId == aid)
        let nextPayload := match existing? with
          | some e =>
            let prevWins := (e.payload.fieldArr? "antigravity_windows").getD #[]
            let kept := prevWins.filter (fun w => w.fieldStr? "label" != some winLabel)
            e.payload.setField "antigravity_windows" (.arr (kept.push win))
          | none =>
            .obj #[("provider_id", .str aid), ("antigravity_windows", .arr #[win])]
        let entry : CachedUsageEntry := {
          providerId := aid, fetchedSec := nowSec, fetchedIso := nowIso, payload := nextPayload, refreshing := false
        }
        let others := st.usageEntries.filter (fun e => e.providerId != aid)
        set { st with usageEntries := others.push entry }
  if let some f := oauthFile? then
    if !f.isEmpty then
      for dir in ← candidateCliProxyAuthDirs do
        let fp := System.FilePath.mk s!"{dir}/{f}"
        if ← fp.pathExists then
          if let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) then
            if let .ok jv := OrbBin.Json.parse raw then
              let nextWins : JVal := match jv.field? "sandboxed_gemini_windows" with
                | some (.arr ws) =>
                  let kept := ws.filter (fun w => w.fieldStr? "label" != some winLabel)
                  .arr (kept.push win)
                | some (.obj kvs) =>
                  let kept := kvs.filter (fun (k, _) => k != winLabel)
                  .obj (kept.push (winLabel, win))
                | _ => .arr #[win]
              let updated := jv.setField "sandboxed_gemini_windows" nextWins
              try IO.FS.writeFile fp (renderCompact updated) catch _ => pure ()
          break

/-- Node login slot of one Antigravity account (`managed-auth/antigravity/accounts/<slot>`): the last
    32 lowercase alphanumerics of its id. A VPN-routed account never shares the node's default login
    file, so a turn of another account running without the VPN proxy can never pick up its token. -/
def antigravityLoginSlot (accountId : String) : String :=
  let keep := accountId.toLower.toList.filter fun c => ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9')
  String.ofList (keep.drop (keep.length - 32))

/-- Whether `accountId` is VPN-routed and its tunnel cannot be had right now for a reason that
    clears by itself (`AccountVpnPool.transientRetrySecs?`). Account selection then tries the next
    account. Any other outcome is left to `resolveAntigravityVpnProxyEnvs`, which fails closed. -/
def antigravityVpnBlocked (store : CoreStore) (sup : RemoteJobSupervisor) (accountId : String) : IO Bool := do
  let .ok (some pref) ← OrbCore.AccountVpnRoutes.read store.missionsDb accountId | return false
  let some pool := sup.vpnPool? | return false
  match ← OrbCore.AccountVpnPool.allocate pool store.rootDir sup.vpnCoordinatorDir
      store.missionsDb accountId "antigravity" pref with
  | .error e => return (OrbCore.AccountVpnPool.transientRetrySecs? e).isSome
  | .ok _ => return false

/-- An Antigravity account is neither out of quota (for `model`) nor rejected now. -/
def antigravityAccountUsable (store : CoreStore) (hub? : Option ProviderRuntimeHub) (hp : HydratedProvider)
    (nowSec : UInt64) (model : String := "") : IO Bool := do
  return (← antigravityAvailability store hub? hp nowSec model) == .ready

/-- The Antigravity account to run a turn on, among `candidates` (enabled and allowed, in priority
    order; only accounts with a login of their own count). The first one that is neither out of
    quota nor rejected and whose VPN route is not waiting (`vpnBlocked`) wins. `vpnBlocked` is asked
    in priority order and only for usable accounts, because the check starts the tunnel. When none
    qualifies: the first usable account whose route is waiting, so the refusal names its route and
    when it clears; else refuse the launch. A waiting account never runs without its route: the
    caller still resolves the route and fails closed. The rule is `Orb.LaunchAdmission.chooseAccount`,
    which Core-host turns use too (`antigravityHostRoute`). -/
def chooseAntigravityAccount? (store : CoreStore) (hub? : Option ProviderRuntimeHub) (nowSec : UInt64)
    (candidates : Array HydratedProvider) (vpnBlocked : String → IO Bool) (model : String := "")
    (missionId : String := "") (allowWaitingRoute : Bool := true) :
    IO (Option HydratedProvider) := do
  let (activeLoad, preferred?) ← snapshotAntigravityLoad hub? nowSec missionId
  let choice ← Orb.LaunchAdmission.chooseAccountWaterfill candidates
    (fun h => !h.boundOauthFile.isEmpty)
    (fun h => h.reserveOnly)
    (fun h => (h.maxConcurrency?.map UInt32.toNat).getD Orb.LaunchAdmission.defaultAntigravitySoftCap)
    (fun h => activeLoad h.id)
    (fun h => preferred? == some h.id)
    (fun hp => antigravityAccountUsable store hub? hp nowSec model)
    (fun hp => vpnBlocked hp.id)
  match choice with
  | .ready hp => return some hp
  | .routeWaiting hp => return if allowWaitingRoute then some hp else none
  | .noneUsable _ | .noAccount => return none

private def reserveAntigravity (store : CoreStore) (hub? : Option ProviderRuntimeHub)
    (coreWorkDir missionId model attempt : String) (nowSec : UInt64)
    (candidates : Array HydratedProvider) (vpnBlocked : String → IO Bool)
    (allowWaitingRoute : Bool) : IO (Except Availability HydratedProvider) := do
  if let some hub := hub? then
    refreshStaleAntigravityUsage hub store coreWorkDir candidates nowSec
  withAntigravityAdmission hub? do
    let chosen? ← chooseAntigravityAccount? store hub? nowSec candidates vpnBlocked model missionId allowWaitingRoute
    if let some hp := chosen? then
      recordAntigravityTurnStart hub? missionId hp.id nowSec 1800 attempt
      return .ok hp
    let mut pool := Availability.unavailable
    for hp in candidates do
      if !hp.boundOauthFile.isEmpty then
        pool := pool.either (← antigravityAvailability store hub? hp nowSec model)
    return .error pool

/-- Determine whether an admin-owned Antigravity CLI turn on `effNodeId` may run through
    the node's `managed_auth` (`agy` with full workspace & MCP tools, provisioned via
    `PUT /managed-auth/antigravity`) because:
    1. the caller is the bootstrap admin and the mission has no shared-workspace grant binding;
    2. `effNodeId` is either:
       - a static, non-dedicated fleet node neither reserved by `NativeCanary` nor bound to
         `NativeSharedWorkspace.holderFor?`, OR
       - an ephemeral `managed-*` VM owned exclusively by `bootstrapAdminId` (verified against
         `ManagedComputeStore`; non-admin/member callers and member-owned VMs never qualify);
    3. at least one admin-owned Antigravity provider is enabled (including caller prefs) and routed
       `Direct` (`country == ""` in `account_vpn_routes`), or VPN-routed with `allowVpn` on a static
       node. Without `allowVpn` VPN-routed accounts are never candidates, and with it the caller must
       run them through the account relay, so this path cannot bypass a configured VPN exit.
    Selects the highest-priority enabled credential (`provider_order.json` / `sort_order`) that
    is not currently quota-exhausted or auth-rejected, falling back to the top bound credential
    if all enabled accounts are exhausted. `vpnBlocked` reports, for an account id, that its VPN
    route cannot be had right now for a reason that clears by itself; such an account is passed
    over while another one can serve the turn. -/
def adminDirectAntigravityStaticTarget?
    (store : CoreStore) (coreWorkDir effNodeId ownerUserId bootstrapAdminId : String)
    (bound? : Option String) (rollout : NativeCanary.Scope)
    (holderPresent : Bool) (staticNodes : Array StaticRemoteNode)
    (hub? : Option ProviderRuntimeHub := none) (nowSec : UInt64 := 0)
    (mc? : Option ManagedComputeStore := none) (allowVpn : Bool := false)
    (vpnBlocked : String → IO Bool := fun _ => pure false)
    (model : String := "") (missionId : String := "")
    (onQuota : UInt64 → IO Unit := fun _ => pure ()) (attempt : String := "") : IO (Option String) := do
  unless !bootstrapAdminId.isEmpty && ownerUserId == bootstrapAdminId && bound?.isNone do
    return none
  if rollout.reserves effNodeId || holderPresent then
    return none
  let isStaticEligible := staticNodes.any (fun n => n.id == effNodeId && n.dedicatedOwner?.isNone)
  let isAdminManagedEligible ←
    if isStaticEligible then pure false
    else if effNodeId.startsWith "managed-" then
      match mc? with
      | none => pure false
      | some mc =>
        let mid := (effNodeId.drop 8).toString
        match ← OrbCore.Managed.getManagedMachine? mc mid with
        | some (m, _) => pure (!m.ownerUserId.isEmpty && m.ownerUserId == bootstrapAdminId)
        | none => pure false
    else pure false
  unless isStaticEligible || isAdminManagedEligible do
    return none
  let hydrated ← loadHydratedProviders store coreWorkDir
  let prefs ← getUserProviderPrefs store ownerUserId
  let allAdminAg := hydrated.filter fun hp =>
    hp.providerType == "antigravity"
  -- `Direct` accounts are always candidates. A VPN-routed account is a candidate only when the
  -- caller can serve it through its VPN exit (`allowVpn`: a static mesh node with the account relay
  -- configured; the caller then uses a per-account login slot and proxy environment). Otherwise it
  -- is left out, rather than disabling this path for every other account (one VPN route used to
  -- fail all admin Antigravity turns with `native_subscription_disabled`). An unreadable route
  -- store still fails closed.
  let mut accounts : Array Orb.LaunchAdmission.Account := #[]
  for hp in allAdminAg do
    match ← OrbCore.AccountVpnRoutes.snapshot store.missionsDb hp.id with
    | .ok route =>
      accounts := accounts.push {
        id := hp.id, provider := "antigravity"
        vpn := match route with | .vpn _ => true | .direct _ => false
        enabled := hp.enabled && isUserProviderEnabled prefs hp.id
        hasLogin := !hp.boundOauthFile.isEmpty }
    | .error _ => return none
  let activeAdminAg := (Orb.LaunchAdmission.antigravityNodeCandidates accounts (allowVpn && isStaticEligible)).filterMap
    fun a => allAdminAg.find? (·.id == a.id)
  if activeAdminAg.isEmpty then
    return none
  match ← reserveAntigravity store hub? coreWorkDir missionId model attempt nowSec activeAdminAg vpnBlocked true with
  | .ok hp => return some hp.boundOauthFile
  | .error (.waitUntil due) =>
    onQuota due
    return some ""
  | .error _ => return some ""

/-- The Antigravity accounts whose Google AI Ultra plan sign-ins a turn of `ownerUserId` may
    borrow, in priority order: enabled (also for them), and for a member only accounts they added,
    as for Antigravity on Core accounts (`Control.issueLocalAntigravityGrant`). -/
def planCandidates (store : CoreStore) (coreWorkDir ownerUserId : String) : IO (Array String) := do
  let owner? ← if ownerUserId.isEmpty then pure none else getUserById? store ownerUserId
  let admin := ownerUserId.isEmpty || owner?.any (·.role == "admin")
  let prefs ← if ownerUserId.isEmpty then pure #[] else getUserProviderPrefs store ownerUserId
  return ((← loadHydratedProviders store coreWorkDir).filter fun hp =>
    hp.providerType == "antigravity" && hp.enabled && isUserProviderEnabled prefs hp.id &&
      (admin || providerAddedBy hp ownerUserId)).map (·.id)

/-- Shell function `orb_plan_back FILE`: send the sign-in a plan turn's harness left in `FILE` back
    to Core under the turn's lease (`GoogleAiPlanAccounts.handleTurnLogin`), straight to Core's API
    (its host is in `NO_PROXY`). The lease and the sign-in travel in the body, never in `argv`. -/
def planWriteBackShell : String :=
  "orb_plan_back() { [ -s \"$1\" ] || return 0; " ++
  "printf '{\"lease\":\"%s\",\"login_b64\":\"%s\"}' \"$orb_plan_lease\" \"$(base64 < \"$1\" | tr -d '\\n\\r')\" | " ++
  "curl -fsS -m 30 -X PUT -H 'Content-Type: application/json' --data-binary @- \"$orb_plan_url\" >/dev/null 2>&1 || " ++
  "echo 'Orb could not save the refreshed Google AI Ultra plan sign-in.' >&2; }; " ++
  "orb_plan_lease=$ORB_PLAN_LEASE; orb_plan_url=$ORB_PLAN_WRITEBACK_URL; "

/-- Remove the lent sign-in and its lease from the environment the harness (and every command it
    runs) inherits, once the turn's files are staged. -/
def planUnsetShell : String :=
  "unset ORB_PLAN_LOGIN_B64 ORB_PLAN_LEASE ORB_PLAN_WRITEBACK_URL; "

/-- Stop a Google AI Ultra plan turn before it stages the lent sign-in when the machine's `harness`
    binary (`bin`, a shell word) is older than the plan needs (`GoogleAiPlan.minVersion`): the turn
    fails at once with which machine has which version, instead of the harness's own "Unknown
    provider". `cleanup` runs first. Nodes resync their harness bundle only when idle, so a busy node
    can still hold an old release. -/
def planVersionGuardShell (harness bin nodeId : String) (cleanup : String := "") : String :=
  let want := ".".intercalate ((OrbBin.GoogleAiPlan.minVersion harness).map toString)
  let name := OrbBin.GoogleAiPlan.harnessName harness
  s!"orb_hv=$({bin} --version 2>/dev/null | grep -Eo '[0-9]+([.][0-9]+)+' | head -n 1); " ++
  "[ -n \"$orb_hv\" ] && awk -v a=\"$orb_hv\" -v b=" ++ want ++
  " 'BEGIN { n = split(b, y, \".\"); split(a, x, \".\"); for (i = 1; i <= n; i++) { " ++
  "if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }; exit 0 }' || { " ++ cleanup ++
  "echo " ++ shellSingleQuote s!"{nodeId} has {name} " ++ "\"${orb_hv:-of unknown version}\"" ++
  shellSingleQuote s!"; the Google AI Ultra plan needs {name} {want} or newer." ++ " >&2; exit 1; }; "

/-- A Google AI Ultra plan turn of `harness` on another machine: the owner's account whose sign-in
    can run now (`GoogleAiPlanAccounts.choose`, passing over accounts whose VPN route waits), lent to
    this turn, and that account's VPN exit through Core's relay. The environment carries the
    sign-in's file (`ORB_PLAN_LOGIN_B64`), the lease and where to write back; the command stages
    and removes them (`planWriteBackShell`, `planUnsetShell`). The harness talks to Google itself. -/
def preparePlanTurn (store : CoreStore) (sup : RemoteJobSupervisor) (coreWorkDir : String)
    (spec : RemoteTurnSpec) (harness apiBase jobId : String) (nowSec : UInt64) :
    IO (Except String (Array (String × String))) := do
  if apiBase.isEmpty then
    return .error "SANDBOXED_PUBLIC_URL must be configured for Google AI Ultra plan turns on other machines"
  let root := store.rootDir
  let plans ← OrbCore.GoogleAiPlanAccounts.load root
  let candidates ← planCandidates store coreWorkDir spec.ownerUserId
  let account ← match ← OrbCore.GoogleAiPlanAccounts.choose plans candidates harness nowSec.toNat
      (antigravityVpnBlocked store sup) with
    | .ok a => pure a
    | .error e => return .error e
  let vpnEnv ← match ← resolveAntigravityVpnProxyEnvs store sup (some account) apiBase (http := true) with
    | .ok e => pure e
    | .error e => return .error e
  let (login, token) ← match ← OrbCore.GoogleAiPlanAccounts.lend root spec.missionId account harness
      (OrbBin.PosixExt.nowEpoch.map UInt64.toNat) (jobId := jobId) with
    | .ok r => pure r
    | .error e => return .error e
  let some file := OrbBin.GoogleAiPlan.loginFile? harness login
    | OrbCore.GoogleAiPlanAccounts.release root spec.missionId token; return .error "google_ai_plan_login_unreadable"
  return .ok (vpnEnv ++ #[
    ("ORB_PLAN_LOGIN_B64", base64Encode file.toUTF8),
    ("ORB_PLAN_LEASE", token),
    ("ORB_PLAN_WRITEBACK_URL", s!"{apiBase}/api/google-ai-plan/turn-login")])

/-- Whether a turn produced anything since the last user message: a tool call or result, or an
    assistant message (thinking aside). -/
def turnProducedOutput (store : CoreStore) (missionId : String) : IO Bool := do
  match ← execParamQuery store.missionsDb
      ("SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type IN ('tool_call','tool_result','assistant_message') " ++
       "AND id > COALESCE((SELECT MAX(id) FROM mission_events WHERE mission_id=?1 AND event_type='user_message'),0);") #[missionId] with
  | .ok rs => return ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 1 > 0
  | .error _ => return true

/-- The OpenCode one-shot adapter reports completed built-in lookups as results.
    Never infer safety from the absence of assistant text alone. -/
def planLookup (v : JVal) : Bool :=
  v.fieldBool? "done" == some true && v.fieldBool? "failed" == some false &&
  v.fieldBool? "background" == some false && v.fieldStr? "status" == some "completed" &&
  ((v.fieldStr? "tool_name" == some "skill" && v.fieldStr? "kind" == some "tool") ||
   (v.fieldStr? "tool_name" == some "read" && v.fieldStr? "kind" == some "read"))

/-- A monthly refusal after reads can rotate only when every observed tool
    survived in the log and neither source saw a write, partial answer or call. -/
def planLookupReplayAllowed (store : CoreStore) (missionId : String) (lookups : Nat) : IO Bool := do
  if lookups == 0 then return false
  let .ok rows ← execParamQuery store.missionsDb
    ("SELECT event_type,CASE WHEN event_type='tool_result' THEN payload ELSE '' END " ++
     "FROM mission_events WHERE mission_id=?1 AND event_type IN " ++
     "('tool_call','tool_result','text_delta','assistant_message','assistant_message_canonical','text_op') " ++
     "AND id > (SELECT MAX(id) FROM mission_events WHERE mission_id=?1 AND event_type='user_message');")
    #[missionId] | return false
  if rows.size != lookups + 1 then return false
  for r in rows.extract 1 rows.size do
    if cell r 0 != "tool_result" then return false
    let .ok v := OrbBin.Json.parse (cell r 1) | return false
    unless planLookup v do return false
  return true

/-- The caller captures these at launch or poller attachment, before callbacks.
    An empty job means one specific Core run, never an arbitrary job. -/
structure RetryTurn where
  generation : UInt64
  owner : String
  job : String

/-- All retry sources share the same ownership check, including the final
    INSERT after asynchronous account discovery. Refuse ambiguous live runs. -/
def retryTurnFromSql : String :=
  " FROM missions m JOIN mission_runs r ON r.mission_id=m.id AND r.generation=m.run_generation " ++
  "WHERE m.id=?1 AND m.run_generation=CAST(?2 AS INTEGER) AND COALESCE(m.owner_user_id,'')=?3 " ++
  "AND r.execution_state='running' AND r.remote_job_id=?4 AND (" ++
  "(?4='' AND m.status='active' AND COALESCE(m.placement_job_id,'')='' AND r.owner_actor_id='local-core' " ++
  "AND r.id='local-'||m.id||'-'||m.run_generation) OR " ++
  "(?4<>'' AND m.status IN ('active','pending') AND COALESCE(m.placement_job_id,'') IN ('',?4))) " ++
  "AND NOT EXISTS (SELECT 1 FROM mission_runs other WHERE other.mission_id=m.id AND other.generation=r.generation " ++
  "AND other.id<>r.id AND other.execution_state='running')"

private structure TurnRetry where
  id : String
  source : String
  reason : String
  prompt : String
  due : UInt64

/-- The immediate transaction serializes competing observers. Read only a
    receipt belonging to this live reservation. The request id also binds the
    owner and placement, so neither can inherit the other’s retry. -/
private def readRetryUnlocked (store : CoreStore) (missionId : String) (turn : RetryTurn) :
    IO (Except String (Option (Array String))) := do
  let rows ← execParamQueryUnlocked store.missionsDb
    ("SELECT c.source,c.reason,c.prompt,c.phase FROM mission_continuations c " ++
     "WHERE c.mission_id=?1 AND c.run_generation=CAST(?2 AS INTEGER) " ++
     "AND c.request_id='orb-retry:'||json_array(?2,?3,?4) AND c.source IN (" ++ runRetrySourcesSql ++
     ") AND EXISTS (SELECT 1" ++ retryTurnFromSql ++ ");")
    #[missionId, toString turn.generation, turn.owner, turn.job]
  return rows.map fun rs => rs[1]?

/-- A callback can crash after arming a retry and before settling the turn.
    The committed retry wins even if recovery has lost the provider's error. -/
def committedRetryReasonUnlocked (store : CoreStore) (missionId : String) (turn : RetryTurn) :
    IO (Except String (Option String)) := do
  let receipt ← readRetryUnlocked store missionId turn
  return receipt.map fun row? => row?.bind fun row =>
    if cell row 3 != "1" then none else
    match cell row 0 with
    | "empty-turn-retry" => some "empty_turn_retry"
    | "transient-turn-retry" => some "transient_turn_retry"
    | "antigravity-quota-failover" => some "antigravity_quota_failover"
    | "antigravity-quota-wait" => some "antigravity_quota_wait"
    | "google-ai-plan-failover" => some "google_ai_plan_failover"
    | _ => none

/-- Some true inserts a retry. Some false reuses an existing receipt with
    no further notice. None rejects stale, conflicting or ignored writes. -/
private def insertRetryUnlocked (store : CoreStore) (missionId : String) (turn : RetryTurn)
    (nowIso : String) (retry : TurnRetry) : IO (Except String (Option Bool)) := do
  let .ok prior ← readRetryUnlocked store missionId turn | return .error "retry_read_failed"
  if let some row := prior then
    -- Treat only the same armed decision as a replay, never a conflicting
    -- prompt, another source, or a request that has already been revoked.
    return .ok (if cell row 0 == retry.source && cell row 1 == retry.reason &&
        cell row 2 == retry.prompt && cell row 3 == "1" then some false else none)
  let rows ← execParamQueryUnlocked store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "SELECT ?5,m.id,m.run_generation,1,CAST(?6 AS INTEGER),'time',?7,?8,'orb-retry:'||json_array(?2,?3,?4),'',?9,'','',1,?10,?10" ++
     retryTurnFromSql ++ " RETURNING id;")
    #[missionId, toString turn.generation, turn.owner, turn.job, retry.id, toString retry.due,
      retry.reason, retry.prompt, retry.source, nowIso]
  return rows.map fun rs => if rs.size == 2 then some true else none

def armPlanFailover (store : CoreStore) (missionId prompt nowIso : String) (nowSec : UInt64)
    (turn : RetryTurn) : IO Bool := do
  let cid ← newUuidV4
  let .ok armed ← withImmediateTx store.missionsDb (insertRetryUnlocked store missionId turn nowIso
    ⟨cid, "google-ai-plan-failover", "google_ai_plan_failover", prompt, nowSec⟩) | return false
  return armed.isSome

/-- A Google AI Ultra plan turn that Google refused on its sign-in (monthly allowance used, sign in
    again, not eligible: `GoogleAiPlan.switchesAccount`) before it produced anything runs again at
    once, with the same prompt, on the next usable account: `GoogleAiPlanAccounts.finish` already
    parked or marked the sign-in, and a one-shot continuation (`source='google-ai-plan-failover'`)
    goes through the same dispatch, which chooses again on the same machine. Each switch takes one
    sign-in out of rotation, so reruns end when the accounts do; the turn then fails with why
    (`GoogleAiPlanAccounts.unavailableReason`). The intermediate error is not shown. Call after
    `finish`. Returns the mission status to write and the error to show instead of the turn's own,
    or `none` when this is not such a turn. One rule for Core-host and node turns. -/
def settlePlanFailover (store : CoreStore) (coreWorkDir missionId nowIso : String) (nowSec : UInt64)
    (err? : Option String) (produced wasPlanTurn : Bool) (turn : RetryTurn) : IO (Option (String × Option String)) := do
  if !wasPlanTurn || produced || !OrbBin.GoogleAiPlan.switchesAccount err? then return none
  -- Read routing inputs and placement in one snapshot. MissionRecord omits
  -- placement_job_id. The insert checks this ownership again after selection.
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT COALESCE(m.model_override,''),m.backend,COALESCE(m.owner_user_id,'')" ++ retryTurnFromSql)
      #[missionId, toString turn.generation, turn.owner, turn.job]
    | return none
  if rows.size != 2 then return none
  let isExplicitPlan := OrbBin.GoogleAiPlan.isPlanModel (cell rows[1]! 0)
  let harness := (cell rows[1]! 1).trimAscii.toString.toLower
  let plans ← OrbCore.GoogleAiPlanAccounts.load store.rootDir
  let candidates ← planCandidates store coreWorkDir (cell rows[1]! 2)
  -- For explicit `google-ai-plan/*` picks, fail clearly when no usable plan account remains.
  -- For a promoted routing chain (e.g. `builtin/smart`), still arm the immediate continuation
  -- so the retry falls through to the next routed model in the chain once plan logins are parked.
  if isExplicitPlan && !candidates.any (OrbCore.GoogleAiPlanAccounts.usable plans · harness nowSec.toNat) then
    return some ("failed", some (OrbCore.GoogleAiPlanAccounts.unavailableReason plans candidates harness nowSec.toNat))
  let prompt := match ← execParamQuery store.missionsDb
      "SELECT COALESCE(payload,'') FROM mission_events WHERE mission_id=?1 AND event_type='user_message' ORDER BY id DESC LIMIT 1;"
      #[missionId] with
    | .ok rs => (((rs[1]?.bind (·[0]?)).bind fun p => (OrbBin.Json.parse p).toOption).bind (·.fieldStr? "content")).getD ""
    | .error _ => ""
  if prompt.trimAscii.isEmpty then return none
  if ← armPlanFailover store missionId prompt nowIso nowSec turn then
    return some ("awaiting_user", none)
  return none

/-- The command of an OpenCode plan turn on a node. Nodes keep OpenCode 1.x as `opencode` for
    every other turn; the plan needs OpenCode >= 2.5.1, shipped beside it as `opencode-v2`, which
    the turn puts first on `PATH` as `opencode` (so `sandboxed-node opencode-acp` runs it too). The
    turn gets private data, config and state directories with the lent sign-in imported, a fresh
    session (the conversation so far arrives in the prompt), and no Orb configuration: the model is
    OpenCode's own provider. The sign-in OpenCode refreshed goes back to Core afterwards. -/
def openCodePlanCommand (model : String) (plan : Bool) (nodeId : String) : String :=
  let m := shellSingleQuote model
  let agent := if plan then " --agent plan" else ""
  "orb_plan_oc=$(umask 077 && mktemp -d \"${TMPDIR:-/tmp}/orb-plan-oc.XXXXXX\") || exit 1; " ++
  planWriteBackShell ++
  "orb_oc2=$(command -v opencode-v2 2>/dev/null); " ++
  "if [ -z \"$orb_oc2\" ] && opencode --version 2>/dev/null | grep -Eq '(^|[ v])2[.]'; then orb_oc2=$(command -v opencode); fi; " ++
  "[ -n \"$orb_oc2\" ] || { rm -rf \"$orb_plan_oc\"; echo 'Google AI Ultra plan turns need OpenCode 2.5.1 or newer on this machine (opencode-v2).' >&2; exit 127; }; " ++
  planVersionGuardShell "opencode" "\"$orb_oc2\"" nodeId "rm -rf \"$orb_plan_oc\"; " ++
  "mkdir -p \"$orb_plan_oc/bin\" \"$orb_plan_oc/data\" \"$orb_plan_oc/config\" \"$orb_plan_oc/state\" && ln -s \"$orb_oc2\" \"$orb_plan_oc/bin/opencode\" || exit 1; " ++
  "export PATH=\"$orb_plan_oc/bin:$PATH\" XDG_DATA_HOME=\"$orb_plan_oc/data\" XDG_CONFIG_HOME=\"$orb_plan_oc/config\" " ++
  "XDG_STATE_HOME=\"$orb_plan_oc/state\" XDG_CACHE_HOME=\"${HOME:-/tmp}/.cache/orb-plan-opencode\" OPENCODE_CONFIG_CONTENT='{}'; " ++
  "(umask 077; printf %s \"$ORB_PLAN_LOGIN_B64\" | base64 -d > \"$orb_plan_oc/login.json\") && " ++
  "opencode auth import \"$orb_plan_oc/login.json\" --standalone >/dev/null 2>&1; orb_imp=$?; rm -f \"$orb_plan_oc/login.json\"; " ++
  planUnsetShell ++
  "[ \"$orb_imp\" = 0 ] || { rm -rf \"$orb_plan_oc\"; echo 'OpenCode could not import the Google AI Ultra plan sign-in.' >&2; exit 1; }; " ++
  -- OpenCode 2.5.1 `opencode acp` does not accept `--standalone` and always connects to the
  -- shared background service, which cannot see the private `$XDG_DATA_HOME` where the lent
  -- Google AI Ultra sign-in was imported. Always run `opencode run --standalone` for plan turns.
  s!"opencode run --standalone --format json --thinking --auto{agent} --model {m} <&3; orb_rc=$?; " ++
  "opencode auth export google-ai-plan --standalone > \"$orb_plan_oc/login.out\" 2>/dev/null; " ++
  "orb_plan_back \"$orb_plan_oc/login.out\"; rm -rf \"$orb_plan_oc\"; exit $orb_rc"

/-- Promote a routing chain (e.g. `builtin/smart`) to its Google AI Ultra plan model
    (`google-ai-ultra/gemini-4-neon` on `pi`, `google-ai-plan/gemini-4-neon` on `opencode`)
    when the pilot is active and the mission owner has a usable, unleased plan sign-in for that
    harness. Direct-API callers and other harnesses never call this and fall through to the next
    routed model in the chain. -/
def resolveChainPlanModel?
    (store : CoreStore) (coreWorkDir ownerUserId rawHarness rawModel : String)
    (nowSec : UInt64) : IO (Option String) := do
  let harness := rawHarness.trimAscii.toString.toLower
  if harness != "pi" && harness != "opencode" then return none
  if nowSec.toNat ≥ OrbBin.GoogleAiPlan.pilotEndEpoch then return none
  let cleanModel := rawModel.trimAscii.toString
  if OrbBin.GoogleAiPlan.isPlanModel cleanModel then return none
  let chainId :=
    let c := if cleanModel.startsWith "orb/" then (cleanModel.drop 4).toString else cleanModel
    if c.isEmpty || c == "default" then "builtin/smart" else c
  let entriesJson ← do
    match ← execParamQuery store.missionsDb
        "SELECT models_json FROM model_routing_chains WHERE id=?1 LIMIT 1;" #[chainId] with
    | .ok rows =>
      if rows.size > 1 then pure (cell rows[1]! 0)
      else
        match OrbCore.ProxyModelRouting.stockChains.find? (·.1 == chainId) with
        | some (_, _, entries) => pure (OrbCore.ProxyModelRouting.entriesJson entries)
        | none => pure "[]"
    | .error _ =>
      match OrbCore.ProxyModelRouting.stockChains.find? (·.1 == chainId) with
      | some (_, _, entries) => pure (OrbCore.ProxyModelRouting.entriesJson entries)
      | none => pure "[]"
  let some bareModel := OrbBin.GoogleAiPlan.chainPlanModelId? chainId entriesJson | return none
  let plans ← OrbCore.GoogleAiPlanAccounts.load store.rootDir
  let candidates ← planCandidates store coreWorkDir ownerUserId
  if !candidates.any (OrbCore.GoogleAiPlanAccounts.usable plans · harness nowSec.toNat) then
    return none
  return OrbBin.GoogleAiPlan.qualifiedPlanModel? harness bareModel

private def nodeCliVersionsSupportPlan (store : CoreStore) (nodeId harness : String) : IO Bool := do
  let norm := nodeId.trimAscii.toString.toLower
  let reports ← OrbCore.NodeRelease.loadNodeUpdateReports store.rootDir
  let hbCache ← loadNodeHeartbeatCache store.rootDir
  let findVers (root : JVal) : Option JVal :=
    match root with
    | .obj entries =>
      (entries.find? (fun (k, _) => k.trimAscii.toString.toLower == norm)).bind fun (_, e) => e.field? "cli_versions"
    | _ => none
  if let some v := findVers reports then
    if OrbBin.GoogleAiPlan.cliVersionsSupportPlan harness v then return true
  if let some v := findVers hbCache then
    if OrbBin.GoogleAiPlan.cliVersionsSupportPlan harness v then return true
  return false

def prepareRemoteHarnessCommand
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (sup : RemoteJobSupervisor)
    (coreWorkDir effNodeId jobId : String)
    (spec : RemoteTurnSpec)
    (nowSec : UInt64) : IO (Except String PreparedRemoteCommand) := do
  -- A Google AI Ultra plan model runs only in the harness that names it, until the pilot ends.
  if let some why := OrbBin.GoogleAiPlan.refusal? spec.backend.trimAscii.toString.toLower spec.modelOverride nowSec.toNat then
    return .error why
  let spec ← do
    if !OrbBin.GoogleAiPlan.isPlanModel spec.modelOverride && spec.rawCommandOverride?.isNone then
      match ← resolveChainPlanModel? store coreWorkDir spec.ownerUserId spec.backend spec.modelOverride nowSec with
      | some promoted =>
        let hLow := spec.backend.trimAscii.toString.toLower
        if ← nodeCliVersionsSupportPlan store effNodeId hLow then
          pure { spec with modelOverride := promoted }
        else pure spec
      | none => pure spec
    else pure spec
  let planTurn := OrbBin.GoogleAiPlan.isPlanModel spec.modelOverride
  let tags := parseTagsArray spec.tagsJson
  let wsPrefix := buildWorkspacePrefix coreWorkDir spec.workingDirectory tags
  let (apiBase, proxyBase) ← resolveRemoteCallbackUrls sup effNodeId
  if let some rawCmd := spec.rawCommandOverride?.filter (fun s => !s.trimAscii.toString.isEmpty) then
    let mcpEnvs ← mintMissionScopedMcpEnv store sup spec.missionId spec.ownerUserId spec.project apiBase spec.sideQuestion nowSec jobId
    return .ok {
      command     := wsPrefix ++ rawCmd
      envPairs    := mcpEnvs.push ("NO_COLOR", "1")
      managedAuth := #[]
      proxyToken  := ""
    }
  -- Shared typed launch-plan validation (`FLT-14`) before minting tokens or side effects.
  let harness ← match validateRemoteLaunchPlan spec.backend spec.prompt proxyBase with
    | .ok h => pure h
    | .error e => return .error e
  let mcpEnvs ← mintMissionScopedMcpEnv store sup spec.missionId spec.ownerUserId spec.project apiBase spec.sideQuestion nowSec jobId
  let trimmedPrompt := spec.prompt.trimAscii.toString
  let isPlanPrompt :=
    trimmedPrompt == "/plan" || trimmedPrompt.startsWith "/plan " || trimmedPrompt.startsWith "/plan\n"
  let deliveredPrompt :=
    if isPlanPrompt && trimmedPrompt.length > 5 then
      (trimmedPrompt.drop 5).trimAscii.toString
    else
      spec.prompt
  -- An OpenCode plan turn starts a fresh session in a private data directory (`openCodePlanCommand`).
  let resumeSid? := if planTurn && spec.backend.trimAscii.toString.toLower == "opencode" then none
    else spec.resumeSessionId?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let deliveredPrompt ←
    if resumeSid?.isNone && !spec.sideQuestion && spec.goalDispatch?.isNone then
      buildFreshSessionTranscriptHandoff store spec.missionId deliveredPrompt
    else
      pure deliveredPrompt
  -- The Library lives on Core: ship the delivered skills into the node workspace so every
  -- harness finds them where it looks (`.opencode/skills`, `.claude/skills`, `.agents/skills`).
  let bootstrapAdminId := (← getBootstrapAdmin? store).map (·.id) |>.getD ""
  let skillBundle := (← OrbCore.Skills.remoteInstallPrelude coreWorkDir
    (if spec.project.trimAscii.toString.isEmpty then none else some spec.project) spec.backend.trimAscii.toString.toLower store.rootDir spec.ownerUserId bootstrapAdminId)
  let (skillPrelude, skillEnvs) := stageSkillBundle skillBundle
  let (fd3Prelude, promptEnvs) := stagePromptOnFd3 deliveredPrompt
  let directHttpMcp ← useDirectHttpMcp
  let mcpRpcUrl? : Option String :=
    if directHttpMcp && !apiBase.isEmpty && !mcpEnvs.isEmpty then
      some s!"{apiBase}/api/mcp/rpc"
    else
      none

  -- An unset effort runs at the shared default on the harnesses that take one.
  let modelEffort := (OrbBin.ClaudeControl.resolveModelEffort harness (some spec.modelEffort)).getD ""
  if harness == "pi" then
    if proxyBase.isEmpty then
      return .error "SANDBOXED_PUBLIC_URL (or SANDBOXED_PROXY_PUBLIC_URL) must be configured for remote pi turns"
    let pTok ← match ← mintMissionProxyToken store spec.missionId spec.ownerUserId (nowSec + 86400) with
      | .ok t => pure t
      | .error e => return .error s!"failed to mint mission proxy token: {e}"
    let modelKey := if planTurn then "builtin/smart" else normalizePiModelKey spec.modelOverride
    let (piProvider, piModel) := if planTurn then ("google-ai-ultra", OrbBin.GoogleAiPlan.bareModel spec.modelOverride)
      else ("orb", modelKey)
    -- Gather the complete Orb Core routable model catalog (chains + curated + user-configured + current override)
    -- so mid-session `set_model` can switch to any model on the same persistent JSONL session.
    let extraCatalog ← piCatalogFor store spec.ownerUserId bootstrapAdminId modelKey
    let policies ← sup.modelPolicies spec.ownerUserId (policyKeys "pi" modelKey extraCatalog)
    let modelsJson := OrbBin.HarnessProxy.piModelsJson proxyBase extraCatalog policies
    let modelsB64 := base64Encode modelsJson.toUTF8
    let extB64 := base64Encode embeddedPiOrbExtensionTs.toUTF8
    let effClean := modelEffort
    let effArg := if effClean.isEmpty then "" else s!" --thinking {shellSingleQuote effClean}"
    let readOnlyFlag := isPlanPrompt || spec.authorityMode == "readonly"
    let planArg := if readOnlyFlag then " --plan" else ""
    let safeMissionSeg :=
      if isSafeWorkspaceIdSeg spec.missionId then spec.missionId else "mission"
    -- Stage per-mission `0700` PI_CODING_AGENT_DIR, `0600` models.json (no literal secrets),
    -- persistent mission session `.jsonl`, and Orb extension without placing any token in argv.
    let (guardStage, guardVars) := stageRemoteCompactionPlugin "pi"
    let piStagePrelude :=
      s!"(umask 077; orb_pi_root=\"${"{HOME:-/tmp}"}/.pi/orb-missions/{safeMissionSeg}\"; " ++
      "mkdir -p \"$orb_pi_root/sessions\" \"$orb_pi_root/extensions/orb-extension\" && chmod 700 \"$orb_pi_root\" \"$orb_pi_root/sessions\"; " ++
      "printf %s \"$ORB_PI_MODELS_JSON_B64\" | base64 -d > \"$orb_pi_root/models.json\" && chmod 600 \"$orb_pi_root/models.json\"; " ++
      "if [ -n \"${ORB_PI_EXTENSION_PATH:-}\" ] && [ -f \"$ORB_PI_EXTENSION_PATH\" ]; then " ++
      "ln -sfn \"$ORB_PI_EXTENSION_PATH\" \"$orb_pi_root/extensions/orb-extension/index.ts\"; " ++
      "else orb_ext_tmp=$(mktemp \"$orb_pi_root/extensions/orb-extension/.index.XXXXXX\") && " ++
      "printf %s \"$ORB_PI_EXT_B64\" | base64 -d > \"$orb_ext_tmp\" && " ++
      "mv -f \"$orb_ext_tmp\" \"$orb_pi_root/extensions/orb-extension/index.ts\"; fi; " ++
      -- A plan turn's lent sign-in; any other turn leaves none behind.
      "if [ -n \"${ORB_PLAN_LOGIN_B64:-}\" ]; then printf %s \"$ORB_PLAN_LOGIN_B64\" | base64 -d > \"$orb_pi_root/auth.json\" && " ++
      "chmod 600 \"$orb_pi_root/auth.json\"; else rm -f \"$orb_pi_root/auth.json\"; fi) || exit 1; " ++
      s!"export PI_CODING_AGENT_DIR=\"${"{HOME:-/tmp}"}/.pi/orb-missions/{safeMissionSeg}\"; " ++
      "orb_guard_dir=\"$PI_CODING_AGENT_DIR/extensions/orb-compaction\"; " ++ guardStage ++
      "orb_pi_session=\"$PI_CODING_AGENT_DIR/sessions/mission.jsonl\"; " ++
      "orb_pi_ext=\"$PI_CODING_AGENT_DIR/extensions/orb-extension/index.ts\"; "
    let rpcInner :=
      s!"sandboxed-node pi-rpc --provider {piProvider} --model {shellSingleQuote piModel}{effArg}{planArg} --session \"$orb_pi_session\" --extension \"$orb_pi_ext\""
    -- `pi -p` reads the piped prompt from stdin; it is never an argument (128 KiB exec limit).
    let cliFallback :=
      s!"pi --mode json -p --provider {piProvider} --model {shellSingleQuote piModel}{effArg}{planArg} --session \"$orb_pi_session\" --extension \"$orb_pi_ext\""
    let run :=
      "command -v pi >/dev/null 2>&1 || { echo 'pi is not installed on this node' >&2; exit 127; }; " ++
      "if sandboxed-node pi-rpc --probe </dev/null >/dev/null 2>&1; then " ++
      rpcInner ++ "; else " ++ cliFallback ++ "; fi <&3"
    -- A plan turn sends the sign-in Pi refreshed back to Core, then removes it from the node.
    let cmd :=
      if planTurn then
        wsPrefix ++ skillPrelude ++ fd3Prelude ++ planWriteBackShell ++ planVersionGuardShell "pi" "pi" effNodeId ++
          piStagePrelude ++ planUnsetShell ++ run ++
        "; orb_rc=$?; orb_plan_back \"$PI_CODING_AGENT_DIR/auth.json\"; rm -f \"$PI_CODING_AGENT_DIR/auth.json\"; exit $orb_rc"
      else wsPrefix ++ skillPrelude ++ fd3Prelude ++ piStagePrelude ++ run
    -- A plan model is Pi's own provider (`google-ai-ultra/…`), with the lent sign-in in `auth.json`.
    let mut planEnv : Array (String × String) := #[]
    if planTurn then
      match ← preparePlanTurn store sup coreWorkDir spec "pi" apiBase jobId nowSec with
      | .ok e => planEnv := e
      | .error e =>
        revokeSingleMissionProxyToken store pTok
        return .error e
    let mut envs : Array (String × String) :=
      skillEnvs ++ promptEnvs ++ mcpEnvs ++ guardVars ++ planEnv ++ #[
        ("SANDBOXED_PROXY_API_KEY", pTok),
        ("NO_COLOR", "1"),
        ("PI_OFFLINE", "1"),
        ("ORB_PI_MODELS_JSON_B64", modelsB64),
        ("ORB_PI_EXT_B64", extB64)
      ]
    if let some rpcUrl := mcpRpcUrl? then
      envs := envs.push ("SANDBOXED_MCP_URL", rpcUrl)
    if readOnlyFlag then
      envs := envs.push ("ORB_PI_READONLY", "1")
    return .ok { command := cmd, envPairs := envs, managedAuth := #[], proxyToken := pTok }

  else if harness == "opencode" && planTurn then
    let planEnv ← match ← preparePlanTurn store sup coreWorkDir spec "opencode" apiBase jobId nowSec with
      | .ok e => pure e
      | .error e => return .error e
    let cmd := wsPrefix ++ skillPrelude ++ fd3Prelude ++ openCodePlanCommand spec.modelOverride.trimAscii.toString isPlanPrompt effNodeId
    return .ok { command := cmd, envPairs := skillEnvs ++ promptEnvs ++ mcpEnvs ++ planEnv ++ #[("NO_COLOR", "1")],
                 managedAuth := #[], proxyToken := "" }

  else if harness == "opencode" then
    if proxyBase.isEmpty then
      return .error "REMOTE_AUTH_REQUIRED: SANDBOXED_PUBLIC_URL (or SANDBOXED_PROXY_PUBLIC_URL) must be configured for remote opencode turns"
    let pTok ← match ← mintMissionProxyToken store spec.missionId spec.ownerUserId (nowSec + 86400) with
      | .ok t => pure t
      | .error e => return .error s!"failed to mint mission proxy token: {e}"
    let modelKey := openCodeModelKey spec.modelOverride
    let policies ← sup.modelPolicies spec.ownerUserId #[modelKey]
    let ocCfg := openCodeProxyConfigJson modelKey proxyBase mcpRpcUrl? policies
    let planArg := if isPlanPrompt || spec.authorityMode == "readonly" && false then " --agent plan" else if isPlanPrompt then " --agent plan" else ""
    let sessArg :=
      match resumeSid? with
      | some sid => if sid.startsWith "ses_" then s!" --session {shellSingleQuote sid}" else ""
      | none => ""
    let inner := s!"opencode run --format json --thinking{planArg}{sessArg} --model {shellSingleQuote s!"builtin/{modelKey}"}"
    -- Streams over ACP when the node's `sandboxed-node` supports it; older nodes keep
    -- `opencode run`, which prints each text part only once it is finished.
    let acpPlan := if planArg.isEmpty then "" else " --plan"
    let acpInner := s!"sandboxed-node opencode-acp{acpPlan}{sessArg} --model {shellSingleQuote s!"builtin/{modelKey}"}"
    let runAcp := if mcpRpcUrl?.isSome then acpInner else wrapWithRemoteMcp "opencode" acpInner
    let runCli := if mcpRpcUrl?.isSome then inner else wrapWithRemoteMcp "opencode" inner
    unless isSafeWorkspaceIdSeg spec.missionId do return .error "invalid_mission_id"
    let (guardStage, guardVars) := stageRemoteCompactionPlugin "opencode"
    let cmd :=
      wsPrefix ++ skillPrelude ++ fd3Prelude ++
      "orb_guard_dir=\"$HOME/.orb/compaction/\"" ++ shellSingleQuote spec.missionId ++ "; " ++ guardStage ++
      "export ORB_COMPACTION_PLUGIN=\"$orb_guard_dir\"; " ++ OrbBin.OpenCodeCompaction.seedConfigDepsShell ++
      "command -v opencode >/dev/null 2>&1 || { echo 'opencode is not installed on this node' >&2; exit 127; }; " ++
      OrbBin.OpenCodeCompaction.withCliPauseReceipt ("if sandboxed-node opencode-acp --probe </dev/null >/dev/null 2>&1; then " ++
        runAcp ++ "; else " ++ runCli ++ "; fi <&3")
    let envs :=
      skillEnvs ++ promptEnvs ++ mcpEnvs ++ guardVars ++ #[
        ("SANDBOXED_PROXY_API_KEY", pTok),
        ("NO_COLOR", "1"),
        ("OPENCODE_EXPERIMENTAL_BASH_DEFAULT_TIMEOUT_MS", "600000"),
        ("OPENCODE_CONFIG_CONTENT", ocCfg)
      ]
    return .ok { command := cmd, envPairs := envs, managedAuth := #[], proxyToken := pTok }

  else if harness == "claudecode" then
    if proxyBase.isEmpty then
      return .error "SANDBOXED_PUBLIC_URL (or SANDBOXED_PROXY_PUBLIC_URL) must be configured for remote claudecode turns"
    let pTok ← match ← mintMissionProxyToken store spec.missionId spec.ownerUserId (nowSec + 86400) with
      | .ok t => pure t
      | .error e => return .error s!"failed to mint mission proxy token: {e}"
    let rawModel := spec.modelOverride.trimAscii.toString
    let bareModel := if rawModel.startsWith "anthropic/" then (rawModel.drop 10).toString else rawModel
    let modelArg := if bareModel.isEmpty then "" else s!" --model {shellSingleQuote bareModel}"
    let effArg :=
      if modelEffort.isEmpty then ""
      else s!" --effort {shellSingleQuote modelEffort}"
    let permArg := if isPlanPrompt then " --permission-mode plan" else ""
    let resArg := match resumeSid? with | some sid => s!" --resume {shellSingleQuote sid}" | none => ""
    let (mcpPrelude, mcpFlag, useWrapper) := claudeMcpParts mcpRpcUrl?
    let inner :=
      "claude -p --dangerously-skip-permissions --output-format stream-json --verbose --include-partial-messages" ++
      mcpFlag ++ permArg ++ modelArg ++ effArg ++ resArg
    let runCmd := if useWrapper then wrapWithRemoteMcp "claudecode" inner else inner
    let cmd :=
      wsPrefix ++ skillPrelude ++ fd3Prelude ++ mcpPrelude ++
      "command -v claude >/dev/null 2>&1 || { echo 'claude is not installed on this node' >&2; exit 127; }; " ++
      runCmd ++ " <&3"
    let envs :=
      skillEnvs ++ promptEnvs ++ mcpEnvs ++ #[
        ("ANTHROPIC_BASE_URL", proxyBase),
        ("ANTHROPIC_AUTH_TOKEN", pTok),
        ("NO_COLOR", "1"),
        ("GH_NO_PAGER", "1"),
        ("GH_PROMPT_DISABLED", "1")
      ]
    return .ok { command := cmd, envPairs := envs, managedAuth := #[], proxyToken := pTok }

  else if harness == "codex" then
    if proxyBase.isEmpty then
      return .error "SANDBOXED_PUBLIC_URL (or SANDBOXED_PROXY_PUBLIC_URL) must be configured for remote codex turns"
    let pTok ← match ← mintMissionProxyToken store spec.missionId spec.ownerUserId (nowSec + 86400) with
      | .ok t => pure t
      | .error e => return .error s!"failed to mint mission proxy token: {e}"
    let rawModel := spec.modelOverride.trimAscii.toString
    let bareModel := if rawModel.startsWith "openai/" then (rawModel.drop 7).toString else rawModel
    let modelArg := if bareModel.isEmpty then "" else s!" -m {shellSingleQuote bareModel}"
    let effClean := modelEffort
    let effArg :=
      if effClean.isEmpty then ""
      else s!" -c {shellSingleQuote s!"model_reasoning_effort=\"{effClean}\""}"
    let baseUrlCfg := shellSingleQuote s!"model_providers.sandboxed.base_url=\"{proxyBase}/v1\""
    let provArgs :=
      " -c 'model_provider=\"sandboxed\"'" ++
      " -c 'model_providers.sandboxed.name=\"Sandboxed\"'" ++
      s!" -c {baseUrlCfg}" ++
      " -c 'model_providers.sandboxed.wire_api=\"responses\"'" ++
      " -c 'model_providers.sandboxed.env_key=\"SANDBOXED_PROXY_API_KEY\"'"
    let (codexMcpArgs, useWrapper) := codexMcpParts mcpRpcUrl?
    let tailArgs :=
      match resumeSid? with
      | some sid => s!" resume {shellSingleQuote sid} -"
      | none => " -"
    let inner :=
      "\"$orb_codex_launcher\" exec --json --dangerously-bypass-approvals-and-sandbox --skip-git-repo-check" ++
      " -c " ++ OrbBin.ClaudeControl.codexOutputBudget ++ provArgs ++ codexMcpArgs ++ modelArg ++ effArg ++ tailArgs
    let runCmd := if useWrapper then wrapWithRemoteMcp "codex" inner else inner
    let cmd :=
      OrbNode.AutoUpdate.codexLauncherPrelude ++ wsPrefix ++ skillPrelude ++ fd3Prelude ++
      "command -v \"$orb_codex_launcher\" >/dev/null 2>&1 || { echo 'codex is not installed on this node' >&2; exit 127; }; " ++
      runCmd ++ " <&3"
    let envs :=
      skillEnvs ++ promptEnvs ++ mcpEnvs ++ #[
        ("SANDBOXED_PROXY_API_KEY", pTok),
        ("NO_COLOR", "1")
      ]
    return .ok { managedCodex := true, command := cmd, envPairs := envs, managedAuth := #[], proxyToken := pTok }

  else if harness == "grok" then
    let rawModel := spec.modelOverride.trimAscii.toString
    let bareModel := if rawModel.startsWith "xai/" then (rawModel.drop 4).toString else rawModel
    let modelArg := if bareModel.isEmpty then "" else s!" --model {shellSingleQuote bareModel}"
    let freshSid ← newUuidV4
    let sessArg :=
      match resumeSid? with
      | some sid => s!" --resume {shellSingleQuote sid}"
      | none => s!" --session-id {shellSingleQuote freshSid}"
    -- The prompt is read from stdin, never passed as an argument (128 KiB exec limit).
    let inner := s!"grok --output-format streaming-json --always-approve --no-plan{modelArg}{sessArg} --cwd \"$PWD\" --prompt-file /dev/stdin"
    let cmd :=
      wsPrefix ++ skillPrelude ++ fd3Prelude ++
      "command -v grok >/dev/null 2>&1 || { echo 'grok is not installed on this node' >&2; exit 127; }; " ++
      wrapWithRemoteMcp "grok" inner ++ " <&3"
    if !proxyBase.isEmpty then
      let pTok ← match ← mintMissionProxyToken store spec.missionId spec.ownerUserId (nowSec + 86400) with
        | .ok t => pure t
        | .error e => return .error s!"failed to mint mission proxy token: {e}"
      let envs := skillEnvs ++ promptEnvs ++ mcpEnvs ++ #[
        ("GROK_XAI_API_BASE_URL", proxyBase),
        ("XAI_API_KEY", pTok),
        ("NO_COLOR", "1")
      ]
      return .ok { command := cmd, envPairs := envs, managedAuth := #[], proxyToken := pTok }
    let accounts ← match ← launchAccounts store coreWorkDir with
      | .ok a => pure a
      | .error _ => return .error "grok_vpn_route_store_unavailable"
    match Orb.LaunchAdmission.harnessRoute .remote "grok" false accounts with
    | .error e => return .error e
    | .ok _ =>
      let envs := skillEnvs ++ promptEnvs ++ mcpEnvs ++ #[("NO_COLOR", "1")]
      return .ok { command := cmd, envPairs := envs, managedAuth := #["grok"], proxyToken := "" }

  else if harness == "antigravity" then
    let invocation := fun (chosenModel : String) => Id.run do
      let options := OrbBin.ClaudeControl.antigravityCliOptions chosenModel (some spec.modelEffort) resumeSid?
      let argv := String.intercalate " " (options.toList.map shellSingleQuote)
      let goalSettings := include_str "antigravity_goal_settings.json"
      let goalFlags := if spec.goalDispatch?.isSome then " --settings " ++ shellSingleQuote goalSettings else ""
      -- `agy` reads a piped prompt from stdin in print mode: the prompt never becomes an
      -- exec argument, which Linux caps at 128 KiB (docs/specs/harness-prompt-transport.md).
      let inner := "agy " ++ argv ++ goalFlags
      return OrbBin.ClaudeControl.antigravityNoScheduleHooksPrelude ++
        antigravityMcpCommand mcpRpcUrl? spec.goalDispatch?.isSome inner ++ " <&3"
    let .ok bound? ← nativeMissionAccount? store spec.missionId | return .error "antigravity_binding_unavailable"
    let rollout ← NativeCanary.load
    let holder? ← NativeSharedWorkspace.holderFor? effNodeId
    let (_, staticNodes) ← loadStaticRemoteNodes
    let legacyAdmin := rollout == .unrestricted && spec.ownerUserId == bootstrapAdminId && !bootstrapAdminId.isEmpty && bound?.isNone &&
      !(← loadHydratedProviders store coreWorkDir).any (·.providerType == "antigravity")
    let waitUntil ← IO.mkRef (none : Option UInt64)
    let adminDirectOauth? ←
      if legacyAdmin then pure none
      else
        adminDirectAntigravityStaticTarget? store coreWorkDir effNodeId spec.ownerUserId bootstrapAdminId bound? rollout holder?.isSome staticNodes sup.providerHub? nowSec mc?
          (allowVpn := sup.vpnPool?.isSome && sup.vpnMeshRelayUrl?.isSome)
          (vpnBlocked := antigravityVpnBlocked store sup)
          (model := spec.modelOverride) (missionId := spec.missionId)
          (onQuota := fun due => waitUntil.set (some due)) (attempt := jobId)
    let mut loginSlot? : Option String := none
    let mut selectedId? := bound?
    let mut needsVpn := false
    if let some oauthFile := adminDirectOauth? then
      if oauthFile.isEmpty then
        if let some due ← waitUntil.get then return .error s!"antigravity_quota_wait:{due}"
        return .error "antigravity_accounts_unavailable"
      let some account := (← loadHydratedProviders store coreWorkDir).find? (fun hp =>
          hp.providerType == "antigravity" && hp.enabled && hp.boundOauthFile == oauthFile && !oauthFile.isEmpty)
        | return .error "antigravity_login_unavailable"
      selectedId? := some account.id
      let slot := antigravityLoginSlot account.id
      if slot.isEmpty then return .error "antigravity_login_unavailable"
      match ← OrbCore.AccountVpnRoutes.snapshot store.missionsDb account.id with
      | .ok (.direct _) => pure ()
      | .ok (.vpn _) => needsVpn := true
      | .error _ => return .error "antigravity_vpn_route_store_unavailable"
      let some payload ← readAdminAntigravitySyncPayload? oauthFile
        | return .error "antigravity_login_unavailable"
      loginSlot? := some slot
      let attempt : IO OrbCore.NodeLoginSync.Attempt := do
        let r ← (callRemoteNodeHttpOpt relayHub? mc? effNodeId "PUT"
          s!"/managed-auth/antigravity?slot={slot}&default=false" (some payload) #[] 8000).toBaseIO
        return OrbCore.NodeLoginSync.classify (match r with
          | .ok (.ok (code, _, jv?, _, _)) => .ok (code, jv?)
          | .ok (.error e) => .error e
          | .error e => .error (toString e))
      let log := fun (line : String) =>
        IO.eprintln s!"[antigravity-login-sync] mission={spec.missionId} node={effNodeId} slot={slot}: {line}"
      if let .error reason ← OrbCore.NodeLoginSync.syncWithRetry OrbCore.NodeLoginSync.loginSyncLocks
          s!"{effNodeId}/{slot}" attempt (log := log) then
        return .error (OrbCore.NodeLoginSync.syncFailedPrefix ++ reason)
    if !legacyAdmin && adminDirectOauth?.isNone then
      let some hub := sup.providerHub? | return .error "native_subscription_disabled"
      unless (← NativeSharedWorkspace.executionEnabled) && !sup.devMode do return .error "native_subscription_disabled"
      let some holder := holder? | return .error "native_owner_executor_unavailable"
      let .ok accountFilter := rollout.accountFor effNodeId spec.ownerUserId
        | return .error "native_canary_unavailable"
      let catalogs ← (nativeAntigravityAccounts hub store coreWorkDir spec.ownerUserId true accountFilter).toBaseIO
      let .ok offers := catalogs | return .error "antigravity_catalog_unavailable"
      let (nativeModel, _) := OrbBin.ClaudeControl.normalizeAntigravityCliModel spec.modelOverride (some spec.modelEffort)
      let group := (OrbBin.ClaudeControl.groupAntigravityModels #[(nativeModel, nativeModel)])[0]?.map Prod.fst
      let requested := group.getD nativeModel
      let candidates := offers.filter fun (id, models) =>
        bound?.all (· == id) && models.any (fun m => requested.isEmpty || m.1 == requested)
      if candidates.isEmpty then return .error (if bound?.isSome then
        "antigravity_continuity_required" else "antigravity_account_model_unavailable")
      let hydrated ← loadHydratedProviders store coreWorkDir
      let eligible := hydrated.filter fun hp => hp.enabled && hp.providerType == "antigravity" &&
        !(accountRoutingFile hydrated hp).isEmpty && candidates.any (fun c => c.1 == hp.id)
      let chosen ← match ← reserveAntigravity store (some hub) coreWorkDir spec.missionId requested jobId
          nowSec eligible (antigravityVpnBlocked store sup) false with
        | .ok hp => pure hp
        | .error (.waitUntil due) => return .error s!"antigravity_quota_wait:{due}"
        | .error _ => return .error "antigravity_accounts_unavailable"
      let some (account, models) := candidates.find? (fun c => c.1 == chosen.id)
        | return .error "antigravity_account_model_unavailable"
      let some model := (models.find? (fun m => requested.isEmpty || m.1 == requested)).map Prod.fst
        | return .error "antigravity_account_model_unavailable"
      let .ok url := parseUrl apiBase | return .error "native_core_url_unavailable"
      unless url.isHttps do return .error "native_core_tls_required"
      if spec.goalDispatch?.isSome && !holder.remote then return .error "native_workspace_goal_unavailable"
      let .ok bearer ← mintNativeAntigravityToken store spec.missionId spec.ownerUserId jobId account model (nowSec + 86400) (some effNodeId)
        | return .error "native_grant_unavailable"
      let worker := include_str "antigravity_workspace_turn.py"
      let readTimeout := NativeSharedWorkspace.turnReadTimeoutSecs spec.goalDispatch?.isSome
      let options := #[jobId, spec.ownerUserId, effNodeId, resumeSid?.getD "", toString readTimeout]
      let args := String.intercalate " " (options.toList.map shellSingleQuote)
      let cmd := wsPrefix ++ skillPrelude ++ fd3Prelude ++ "exec python3 -I -c " ++ shellSingleQuote worker ++ " " ++ args
      return .ok { command := cmd, envPairs := skillEnvs ++ promptEnvs ++ #[
        ("ORB_NATIVE_CORE", apiBase), ("ORB_NATIVE_ANTIGRAVITY_TOKEN", bearer)], managedAuth := #[], proxyToken := bearer, antigravityAccountId? := some account, antigravityOauthFile? := some chosen.boundOauthFile }
    let vpnEnvs ← match ← resolveAntigravityVpnProxyEnvs store sup selectedId? apiBase with
      | .ok es => pure es
      | .error e => return .error e
    if needsVpn && vpnEnvs.isEmpty then return .error "antigravity_vpn_relay_unconfigured"
    let cmd := wsPrefix ++ skillPrelude ++ fd3Prelude ++
      "command -v agy >/dev/null 2>&1 || { echo 'agy is not installed on this node' >&2; exit 127; }; " ++
      invocation spec.modelOverride
    -- The node attaches the chosen login as a file; the CLI must not sign in from a desktop
    -- keyring instead, or a 429 of the machine owner's account parks the chosen one.
    let envs := skillEnvs ++ promptEnvs ++ mcpEnvs ++ vpnEnvs ++
      #[OrbBin.HarnessProxy.antigravityFileLoginEnv, ("NO_COLOR", "1")]
    return .ok {
      command := cmd, envPairs := envs, proxyToken := "",
      managedAuth := match loginSlot? with
        | some slot => #[s!"antigravity:{slot}"]
        | none => #["antigravity"],
      antigravityAccountId? := selectedId?, antigravityOauthFile? := adminDirectOauth?
    }

  else
    return .error s!"REMOTE_HARNESS_UNSUPPORTED: unsupported remote harness `{spec.backend}`"

/-! ## NDJSON Line Ingestion (`claudecode` + `opencode` + `codex` + `grok` + `antigravity`) -/

private structure RemoteStreamAcc where
  text             : String := ""
  sawPartialDeltas : Bool   := false
  sawTool          : Bool   := false
  /-- None once an unsafe or unknown tool is seen, including old checkpoints. -/
  planLookups?     : Option Nat := some 0
  sessionId?       : Option String := none
  lastError?       : Option String := none
  lastMessageId?   : Option String := none
  /-- The harness has produced thinking, a tool call or text this turn. -/
  sawActivity      : Bool := false
  model?           : Option String := none
  inputTokens?     : Option UInt64 := none
  outputTokens?    : Option UInt64 := none
  cacheReadTokens? : Option UInt64 := none
  /-- Background jobs Claude Code last reported, and whether its turn has ended since. `claude -p`
      sends `result`, stays open while they run, then starts a new turn itself. -/
  backgroundTasks  : Nat := 0
  turnEnded        : Bool := false
  /-- The thought being streamed. It is one `thinking` event, rewritten as it grows. -/
  thought          : String := ""
  thoughtId        : String := ""
  thoughtUnsaved   : Bool := false
  thoughtSavedMs   : Nat := 0

/-- The harness finished its turn and is only waiting for jobs it left running. -/
private def awaitingBackground (acc : RemoteStreamAcc) : Bool :=
  acc.turnEnded && acc.backgroundTasks > 0

/-- Retry only the idempotent database work, never the harness or a queue effect. -/
def retryAnswerWrite {α : Type} (action : IO (Except String α)) : IO (Except String α) := do
  for delay in #[(100 : UInt32), 500, 1500] do
    match ← action with
    | .error e =>
      if #["event_generation_fenced", "answer_conflict", "answer_incomplete", "answer_reference_missing"].contains e then
        return .error e
      IO.sleep delay
    | .ok value => return .ok value
  return ← action

/-- After the short write retry budget, keep only the idempotent terminal
    charge alive. Do not fetch logs or launch the harness again. Each attempt
    checks the durable owner in the transaction before writing. -/
private def awaitRemoteUsage (store : CoreStore) (charge : IO (Except String Unit)) :
    IO (Except String Unit) := do
  let mut result ← retryAnswerWrite charge
  let mut seconds := 1
  while !result.isOk do
    if let .error e := result then
      if #["event_generation_fenced", "invalid usage receipt", "invalid agy input cursor",
           "invalid agy output cursor", "invalid agy cache cursor", "sqlite_closed"].contains e then break
    if seconds == 1 then
      IO.eprintln "[orb-core] native usage unavailable, retaining terminal checkpoint and retrying"
    for _ in [:seconds] do
      if (← store.closedRef.get) || (← IO.checkCanceled) then return result
      IO.sleep 1000
    if (← store.closedRef.get) || (← IO.checkCanceled) then return result
    result ← charge
    seconds := min 30 (2 * seconds)
  return result

/-- Synchronize `claimed_generation` on an already-claimed (`phase = 1`) queue item after
    `activateRemoteGoalOnMission` or `submitRemoteMissionTurn` advances `missions.run_generation`,
    so `stepQueueItem` (`op = 1`, `confirmDelivered`) satisfies `claimedGeneration == runGeneration`
    in `Orb.Lifecycle.verifyQueueItemAdmit` (`RUN-10` / `FUP-02`). -/
def syncClaimedQueueGeneration (store : CoreStore) (userId messageId : String) (newGen : UInt64) : IO Unit := do
  discard <| withImmediateTx store.missionsDb do
    discard <| execParamQueryUnlocked store.missionsDb
      "UPDATE remote_message_queue SET claimed_generation=CAST(?3 AS INTEGER) WHERE user_id=?1 AND message_id=?2 AND phase=1;"
      #[userId, messageId, s!"{newGen}"]
    discard <| execParamQueryUnlocked store.missionsDb
      "UPDATE queue_item_receipts SET claimed_generation=CAST(?2 AS INTEGER) WHERE message_id=?1 AND phase=1;"
      #[messageId, s!"{newGen}"]
    return .ok ()

def currentMissionRunGen (store : CoreStore) (missionId : String) (fallback : UInt64) : IO UInt64 := do
  match ← execParamQuery store.missionsDb
      "SELECT COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;" #[missionId] with
  | .ok rows =>
    if rows.size > 1 then return (cellNat rows[1]! 0).toUInt64
    return fallback
  | .error _ => return fallback

/-- Resolve an owner only when exactly one live run exists for this generation.
    Legacy missions can lack placement, but a nonempty placement must agree. -/
private def liveRemoteJobSql : String :=
  "(SELECT CASE WHEN COUNT(*)=1 AND COALESCE(m.placement_job_id,'') IN ('',MAX(r.remote_job_id)) " ++
  "THEN MAX(r.remote_job_id) ELSE '' END FROM mission_runs r WHERE r.mission_id=m.id " ++
  "AND r.generation=m.run_generation AND r.execution_state='running')"

private def checkAnswerOwner (store : CoreStore) (mid job : String) (gen : UInt64) :
    IO (Except String Unit) := do
  match ← execParamQueryUnlocked store.missionsDb
      ("SELECT 1 FROM missions m WHERE id=?1 AND run_generation=CAST(?2 AS INTEGER) " ++
       "AND status IN ('active','pending') AND ?3<>'' AND " ++ liveRemoteJobSql ++ "=?3;")
      #[mid, toString gen, job] with
  | .error e => return .error e
  | .ok rows =>
    if rows.size ≤ 1 then return .error "event_generation_fenced"
    return .ok ()

private def settledCancellationSql : String :=
  ("SELECT 1 FROM missions m JOIN mission_runs r ON r.mission_id=m.id AND r.generation=m.run_generation " ++
   "WHERE m.id=?1 AND m.run_generation=CAST(?2 AS INTEGER) AND m.placement_job_id=?3 " ++
   "AND r.remote_job_id=?3 AND r.execution_state='terminal' AND " ++
   "((m.status='cancelled' AND r.terminal_reason IN ('cancelled','remote_job_cancelled')) OR " ++
   "(m.status='interrupted' AND r.terminal_reason='provider_error') OR " ++
   "(m.status='failed' AND r.terminal_reason='harness_no_output'));")

/-- The answer can already be durable while the run still needs recovery.
    Claim only positive native usage, in the same transaction as the ledger. -/
def recordRemoteNativeUsageUnlocked (store : CoreStore) (job : String) (gen : UInt64) (cancelled : Bool)
    (nowEpochSec : UInt64) (harness model missionId parentMissionId requestedModel : String)
    (inputTokens outputTokens cacheReadTokens : Nat) (ownerUserId conversationId : String) :
    IO (Except String Unit) := do
  if inputTokens + outputTokens + cacheReadTokens == 0 then return .ok ()
  let query := execParamQueryUnlocked store.missionsDb
  if cancelled then
    match ← query settledCancellationSql #[missionId, toString gen, job] with
    | .error e => return .error e
    | .ok rows => if rows.size != 2 then return .error "event_generation_fenced"
  else
    if let .error e ← checkAnswerOwner store missionId job gen then return .error e
  match ← query "SELECT 1 FROM missions WHERE id=?1 AND COALESCE(owner_user_id,'')=?2;" #[missionId, ownerUserId] with
  | .error e => return .error e
  | .ok rows => if rows.size != 2 then return .error "event_generation_fenced"
  let key := #[missionId, job, toString gen]
  let .ok prior ← query
      "SELECT inp,outp,cached,conversation FROM remote_usage_receipts WHERE mission_id=?1 AND job_id=?2 AND generation=?3;"
      key | return .error "remote_usage_read_failed"
  let mut i := 0
  let mut o := 0
  let mut c := 0
  let mut session := if ["agy","antigravity"].contains harness.trimAscii.toString.toLower then conversationId else ""
  if let some row := prior[1]? then
    let some pi := row[0]?.bind String.toNat? | return .error "invalid usage receipt"
    let some po := row[1]?.bind String.toNat? | return .error "invalid usage receipt"
    let some pc := row[2]?.bind String.toNat? | return .error "invalid usage receipt"
    i := pi
    o := po
    c := pc
    session := row[3]?.getD ""
  -- A replay may finish reading a previously partial log. Only the increase
  -- is new. Identified agy sessions already have a cross-job cursor.
  let di := OrbCore.Proxy.agyIncrement i inputTokens
  let dout := OrbCore.Proxy.agyIncrement o outputTokens
  let dc := OrbCore.Proxy.agyIncrement c cacheReadTokens
  if di + dout + dc == 0 then return .ok ()
  let .ok saved ← query
      ("INSERT INTO remote_usage_receipts(mission_id,job_id,generation,inp,outp,cached,conversation) " ++
       "VALUES(?1,?2,?3,?4,?5,?6,?7) ON CONFLICT(mission_id,job_id,generation) DO UPDATE SET " ++
       "inp=excluded.inp,outp=excluded.outp,cached=excluded.cached RETURNING generation;")
      (key ++ #[toString (i+di), toString (o+dout), toString (c+dc), session])
    | return .error "remote_usage_save_failed"
  if saved.size != 2 then return .error "remote_usage_save_missing"
  let cumulative := !session.isEmpty && ["agy","antigravity"].contains harness.trimAscii.toString.toLower
  OrbCore.Proxy.recordNativeHarnessUsageUnlocked store nowEpochSec harness model missionId parentMissionId requestedModel
    (if cumulative then i+di else di) (if cumulative then o+dout else dout) (if cumulative then c+dc else dc)
    ownerUserId session

def recordRemoteNativeUsage (store : CoreStore) (job : String) (gen : UInt64) (cancelled : Bool)
    (nowEpochSec : UInt64) (harness model missionId parentMissionId requestedModel : String)
    (inputTokens outputTokens cacheReadTokens : Nat) (ownerUserId conversationId : String) :
    IO (Except String Unit) := do
  if inputTokens + outputTokens + cacheReadTokens == 0 then return .ok ()
  withImmediateTx store.missionsDb <| recordRemoteNativeUsageUnlocked store job gen cancelled nowEpochSec
    harness model missionId parentMissionId requestedModel inputTokens outputTokens cacheReadTokens ownerUserId conversationId

/-- Decimal strings preserve 64-bit identifiers. A replay after a crash can
    reuse only the same immutable answer for this exact generation and job. -/
def saveRemoteAnswer (store : CoreStore) (hub : Option BroadcastHub)
    (mid job text ts : String) (generation : UInt64) : IO (Except String UInt64) := do
  let payload := renderCompact (.obj #[("content", .str text),
    ("metadata", .obj #[("answer_generation", .str (toString generation)), ("answer_job", .str job)])])
  let prepare : IO (Except String (Option String × UInt64)) := do
    if let .error e ← checkAnswerOwner store mid job generation then return .error e
    let .ok rows ← execParamQueryUnlocked store.missionsDb
      ("SELECT seq,payload FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message' " ++
       "AND seq>0 AND CASE WHEN json_valid(payload) THEN " ++
       "json_extract(payload,'$.metadata.answer_generation')=?2 AND json_extract(payload,'$.metadata.answer_job')=?3 END " ++
       "ORDER BY seq DESC LIMIT 1;") #[mid, toString generation, job]
      | return .error "answer_lookup_failed"
    if let some row := rows[1]? then
      if cell row 1 != payload then return .error "answer_conflict"
      return .ok (none, (cellNat row 0).toUInt64)
    return .ok (some payload, 0)
  match ← appendPreparedMissionEvent store mid "assistant_message" ts prepare with
  | .error e => return .error e
  | .ok (seq, _, prior) =>
    if seq == 0 then return .ok prior
    if !(← isBroadcastHubBridged hub) then
      publishControlEvent hub "assistant_message" payload (some mid) (some seq)
    return .ok seq

private def closeRemoteRunUnlocked (store : CoreStore) (mid job : String)
    (gen : UInt64) (reason ts : String) (requireOwner : Bool := false) : IO (Except String Unit) := do
  if let .error e ← execParamQueryUnlocked store.missionsDb
      ("UPDATE remote_log_offsets SET answer_checkpoint='' WHERE job_id=?1 AND CASE WHEN json_valid(answer_checkpoint) THEN " ++
       "json_extract(answer_checkpoint,'$.generation')=?2 AND json_extract(answer_checkpoint,'$.mission')=?3 END;")
      #[job, toString gen, mid] then return .error e
  match ← execParamQueryUnlocked store.missionsDb
    ("UPDATE mission_runs SET execution_state='terminal', terminal_reason=?2, updated_at=?3 " ++
     "WHERE mission_id=?1 AND remote_job_id=?4 AND generation=CAST(?5 AS INTEGER) " ++
     "AND execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ " RETURNING id;")
    #[mid, reason, ts, job, toString gen] with
  | .error e => return .error e
  | .ok rows =>
    if requireOwner && rows.size != 2 then return .error "remote_run_closure_failed"
    return .ok ()

/-- Close only the superseded run. A terminal receipt for this exact generation
    and job permits releasing its loan without applying a provider outcome.
    A failed write or a stale generation naming the current job cannot do so. -/
def retireSupersededRemoteTurn (store : CoreStore) (mid job : String)
    (gen : UInt64) (reason ts : String) : IO (Except String Unit) := do
  let retire : IO (Except String Bool) := do
    -- A provider-error winner commits the reason before it updates the loan.
    -- A losing cancellation must not remove that loan in the intervening gap.
    let .ok winner ← execParamQueryUnlocked store.missionsDb
        ("SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 " ++
         "AND generation=CAST(?3 AS INTEGER) AND execution_state='terminal' AND terminal_reason='provider_error' LIMIT 1;")
        #[mid, job, toString gen] | return .error "remote_receipt_read_failed"
    if winner.size > 1 then return .ok false
    if let .error e ← closeRemoteRunUnlocked store mid job gen reason ts then return .error e
    match ← execParamQueryUnlocked store.missionsDb
        ("SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 " ++
         "AND generation=CAST(?3 AS INTEGER) AND execution_state IN " ++ Orb.States.RunState.finishedSql ++ " LIMIT 1;")
        #[mid, job, toString gen] with
    | .error e => return .error e
    | .ok rows => return .ok (rows.size == 2)
  match ← withImmediateTx store.missionsDb retire with
  | .error e => return .error e
  | .ok closed =>
    if closed then OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir mid job
    return .ok ()

private def errorMessage (payload : String) (fallback : String := "") : String :=
  let parsed := (OrbBin.Json.parse payload).toOption
  let msg := (parsed.bind (·.fieldStr? "message")).orElse fun _ => parsed.bind (·.fieldStr? "content")
  (msg.getD fallback).trimAscii.toString

private def latestEventSql : String :=
  "SELECT event_type, COALESCE(payload,''), COALESCE(content,'') FROM mission_events WHERE mission_id=?1 ORDER BY id DESC LIMIT 1;"

private def repeatsError (rows : Array (Array String)) (msg : String) : Bool :=
  match rows[1]? with
  | none => false
  | some r => cell r 0 == "error" && errorMessage (cell r 1) (cell r 2) == msg

def emitMissionEventAndBroadcastSeq
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (missionId evType payloadJson nowIso : String) : IO UInt64 := do
  if evType == "error" then
    let msg := errorMessage payloadJson
    if !msg.isEmpty then
      if let .ok rows ← execParamQuery store.missionsDb latestEventSql #[missionId] then
        if repeatsError rows msg then return 0
  let payloadJson := stampPresentation evType payloadJson
  match ← appendMissionEvent store missionId evType payloadJson nowIso with
  | .ok seq =>
    if !(← isBroadcastHubBridged broadcastHub?) then
      publishControlEvent broadcastHub? evType (stampContextVersion evType payloadJson seq) (some missionId) (some seq)
    return seq
  | .error _ =>
    if evType != "context" then publishControlEvent broadcastHub? evType payloadJson (some missionId)
    return 0

def emitMissionEventAndBroadcast
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (missionId evType payloadJson nowIso : String) : IO Unit :=
  discard <| emitMissionEventAndBroadcastSeq store broadcastHub? missionId evType payloadJson nowIso

def upsertMissionTextDeltaAndBroadcast
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (missionId fullPayloadJson livePayloadJson nowIso : String)
    (codexItemId? : Option String := none) : IO Unit := do
  match ← upsertMissionTextDelta store missionId fullPayloadJson livePayloadJson nowIso codexItemId? with
  | .ok seq =>
    if !(← isBroadcastHubBridged broadcastHub?) then
      publishControlEvent broadcastHub? "text_delta" fullPayloadJson (some missionId) (some seq)
  | .error _ =>
    publishControlEvent broadcastHub? "text_delta" fullPayloadJson (some missionId)

/-- Store the thought streamed so far. `done` closes it: the next piece starts another event.
    Installed Android versions show a thought only once it is done. -/
private def saveThought (store : CoreStore) (broadcastHub? : Option BroadcastHub) (missionId : String)
    (acc : RemoteStreamAcc) (done : Bool) : IO RemoteStreamAcc := do
  if acc.thoughtId.isEmpty || (!done && !acc.thoughtUnsaved) then return acc
  let closed := { acc with thought := "", thoughtId := "", thoughtUnsaved := false }
  if acc.thought.trimAscii.isEmpty then
    return (if done then closed else acc)
  let payload := renderCompact (.obj #[("content", .str acc.thought), ("thought_id", .str acc.thoughtId),
    ("done", .bool done)])
  let nowIso := formatEpochIso8601Utc (← nowEpoch)
  match ← upsertMissionThought store missionId acc.thoughtId payload nowIso with
  | .ok seq =>
    if !(← isBroadcastHubBridged broadcastHub?) then
      publishControlEvent broadcastHub? "thinking" payload (some missionId) (some seq)
  | .error _ => publishControlEvent broadcastHub? "thinking" payload (some missionId)
  if done then return closed
  let now ← IO.monoMsNow
  return { acc with thoughtUnsaved := false, thoughtSavedMs := now }

private def growThought (acc : RemoteStreamAcc) (piece : String) (id? : Option String) : IO RemoteStreamAcc := do
  if piece.isEmpty then return acc
  let fresh := s!"{← nowEpoch}-{← IO.monoNanosNow}"
  let id := if acc.thoughtId.isEmpty then (id?.filter (!·.isEmpty)).getD fresh else acc.thoughtId
  return { acc with thought := acc.thought ++ piece, thoughtId := id, thoughtUnsaved := true }

private def resumableGoalSession (backend sid : String) : Bool :=
  match RemoteGoal.normalizeHarness backend with
  | "codex" | "antigravity" => parseUuidCanonical? sid == some sid
  | "opencode" => sid.startsWith "ses_"
  | "claudecode" | "grok" | "pi" => !sid.trimAscii.toString.isEmpty
  | _ => false

/-- Split an appended `withDirective` skill block from a parsed goal objective. -/
def splitSkillDirective (text : String) : String × String :=
  let marker := "\n\nSelected skills (load before performing the current request):\n"
  match text.splitOn marker with
  | head :: rest@(_ :: _) => (head.trimAscii.toString, marker ++ marker.intercalate rest)
  | _ => (text.trimAscii.toString, "")

/-- Atomically start or replace a remote Goal on an existing mission.
    Retires prior `remote-goal` continuations (resetting the iteration count and
    revoking any armed continuation for the replaced goal) and advances `run_generation`
    so stale observations cannot settle the new goal. Returns `none` when `allowActive`
    is false and the mission is currently active/pending so the caller can queue instead. -/
def activateRemoteGoalOnMission (store : CoreStore) (missionId objective nowIso : String)
    (allowActive : Bool := false) : IO (Except String (Option UInt64)) := do
  withImmediateTx store.missionsDb do
    let query := execParamQueryUnlocked store.missionsDb
    let statusClause := if allowActive then "" else " AND status NOT IN ('active','pending')"
    let .ok rows ← query
      ("SELECT COALESCE(run_generation,1) FROM missions WHERE id=?1" ++ statusClause ++ ";")
      #[missionId]
      | return .error "remote_goal_activate_read_failed"
    let some row := rows[1]? | return .ok none
    let nextGen : UInt64 := (cellNat row 0).toUInt64 + 1
    if let .error e ← query
      ("UPDATE mission_continuations SET source='remote-goal-replaced'," ++
       "phase=CASE WHEN phase IN (1,2) THEN 4 ELSE phase END," ++
       "error=CASE WHEN phase IN (1,2) THEN 'goal_replaced' ELSE error END," ++
       "updated_at=?2 WHERE mission_id=?1 AND source='remote-goal';")
      #[missionId, nowIso] then
      return .error e
    if let .error e ← query
      ("UPDATE missions SET goal_mode=1,goal_objective=?2,status='awaiting_user',terminal_reason=''," ++
       "run_generation=CAST(?3 AS INTEGER),state_revision=state_revision+1,updated_at=?4 WHERE id=?1;")
      #[missionId, objective, s!"{nextGen}", nowIso] then
      return .error e
    return .ok (some nextGen)

def remoteGoalPrompt (objective : String) : String :=
  s!"[Goal mode]\nObjective: {objective}\n\nTake the next concrete step. Report progress during ongoing work. If you need user input, include every question and its choices as numbered text in the same reply. When the objective is fully achieved, give the final result once and end that same message with {RemoteGoal.completionMarker} on its own final line."

def maxRemoteGoalContinuations : Nat := 20

-- Leave live fenced POSTs to their submitter and reconcile their durable job IDs.
private def fencedSubmissionSql (column : String) : String :=
  s!"((instr({column},'\"goal_generation\":null')=0 AND instr({column},'\"goal_generation\":')>0) OR " ++
  s!"(instr({column},'\"wakeup_generation\":null')=0 AND instr({column},'\"wakeup_generation\":')>0) OR " ++
  s!"instr({column},'\"completed_goal_generation\":')>0)"

/-- Launch attempts a one-shot wake-up gets before it is retired as `launch_failed`. -/
def maxWakeupLaunchTries : Nat := 10

private def withinMissionDeadline (deadline : String) (due : UInt64) : Bool :=
  deadline.isEmpty || deadline == "0" ||
    ((deadline.toNat?.map Nat.toUInt64).orElse (fun _ => parseIso8601EpochU64? deadline)).any (due < ·)

private def wakeupRetryCount (err : String) : Nat :=
  if err.startsWith "launch_retry:" then (((err.splitOn ":")[1]?).bind String.toNat?).getD 0 else 0

-- The caller owns the write transaction. For a remote attempt, settlement and
-- job acceptance/rejection must commit together. A newer schedule wins over retry.
private def settleWakeupClaimUnlocked (store : CoreStore) (claim : WakeupClaim)
    (jobId : String) (accepted : Bool) (nextGen nowSec : UInt64)
    (fenced : Bool := false) (quotaDue? : Option UInt64 := none) : IO (Except String Unit) := do
  let query := execParamQueryUnlocked store.missionsDb
  let iso := formatEpochIso8601Utc nowSec
  let fence := "id=?1 AND request_id=?2 AND phase=2 AND dispatch_job_id=?3"
  let args := #[claim.id, claim.requestId, jobId]
  let .ok rows ← query ("SELECT c.mission_id,c.run_generation,c.recurrence,c.stop_after_first,c.error, " ++
    "m.run_generation,m.status, " ++ wakeupReplacedSql ++ ", COALESCE(m.deadline,'') " ++
    "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE " ++
    "c.id=?1 AND c.request_id=?2 AND c.phase=2 AND c.dispatch_job_id=?3;") args
    | return .error "wakeup_claim_read_failed"
  let some r := rows[1]? | return .ok ()
  if fenced then
    return (← query ("UPDATE mission_continuations SET phase=4, error='wakeup_claim_fenced', updated_at=?4 WHERE " ++ fence ++ ";")
      (args ++ #[iso])).map (fun _ => ())
  let mid := cell r 0
  let recurrence := cell r 2
  let recurring := cellNat r 3 == 0 && recurrence.startsWith "interval:"
  let tries := wakeupRetryCount (cell r 4)
  let waits := if (cell r 4).startsWith "launch_retry:" then
      ((((cell r 4).splitOn ":")[2]?).bind String.toNat?).getD 0 else 0
  let generation := cellNat r 1
  let ownerGen := cellNat r 5
  let status := cell r 6
  let replaced := cellNat r 7 != 0
  let canRetry := generation == ownerGen && !replaced && status != "acknowledged" && ownerTerminalOfStatus status == 0 && ownerBusyOfStatus status == 0
  if !accepted && jobId.isEmpty && !claim.companions.isEmpty then
    match ← verifyWakeupCompanionsOwnedUnlocked store.missionsDb mid generation.toUInt64 claim.companions with
    | .error e => return .error e
    | .ok false =>
      return (← query ("UPDATE mission_continuations SET phase=3, error='wakeup_delivery_uncertain', updated_at=?4 WHERE " ++ fence ++ ";")
        (args ++ #[iso])).map (fun _ => ())
    | .ok true => pure ()
  if !accepted && canRetry && jobId.isEmpty then
    if let some due := quotaDue? then
      if waits ≥ maxWakeupLaunchTries then
        return (← query ("UPDATE mission_continuations SET phase=4,error='quota_wait_exhausted', " ++
          "updated_at=?4 WHERE " ++ fence ++ ";") (args ++ #[iso])).map (fun _ => ())
      unless withinMissionDeadline (cell r 8) due do
        return (← query ("UPDATE mission_continuations SET phase=4,error='quota_wait_past_deadline', " ++
          "updated_at=?4 WHERE " ++ fence ++ ";") (args ++ #[iso])).map (fun _ => ())
      if due > nowSec then
        -- A child/job may already be terminal. Mark this as a timed retry
        -- without charging another attempt so it cannot fire on every tick.
        return (← query ("UPDATE mission_continuations SET phase=1, due_epoch=CAST(?4 AS INTEGER), " ++
          "error=?5,updated_at=?6 WHERE " ++ fence ++ ";")
          (args ++ #[toString due, s!"launch_retry:{tries}:{waits+1}", iso])).map (fun _ => ())
  if !accepted && canRetry && (recurring || tries + 1 < maxWakeupLaunchTries) then
    let delay := if recurring then 60 else Nat.min 900 (60 * 2 ^ (Nat.min tries 4))
    return (← query ("UPDATE mission_continuations SET phase=1, dispatch_job_id='', due_epoch=CAST(?4 AS INTEGER), error=?5, updated_at=?6 WHERE " ++ fence ++ ";")
      (args ++ #[s!"{nowSec + delay.toUInt64}", (if waits == 0 then s!"launch_retry:{tries + 1}" else s!"launch_retry:{tries + 1}:{waits}"), iso])).map (fun _ => ())
  let outcome := if accepted then "" else if canRetry then "launch_failed" else "wakeup_claim_fenced"
  if let .error e ← query ("UPDATE mission_continuations SET phase=4, error=?4, updated_at=?5 WHERE " ++ fence ++ ";")
    (args ++ #[outcome, iso]) then return .error e
  -- Adoption may follow a lost ACK. Use the submitted identities even if
  -- carryArmedWakeupsForward has advanced their generation in this transaction.
  if accepted then
    for (oid, oreq) in claim.companions do
      if let .error e ← query
          ("UPDATE mission_continuations SET phase=4,error=?3,updated_at=?4 " ++
           "WHERE id=?1 AND request_id=?2 AND mission_id=?5 AND phase=1 AND dispatch_job_id='' " ++
           "AND trigger_kind IN ('child_mission_terminal','child_mission');")
          #[oid, oreq, s!"coalesced:{claim.id}", iso, mid] then return .error e
  let acceptedGen := if jobId.isEmpty then generation else nextGen.toNat
  if accepted && recurring && !replaced && status != "acknowledged" && ownerTerminalOfStatus status == 0 && ownerGen == acceptedGen then
    let nextId ← newUuidV4
    let interval := Nat.max 60 (((recurrence.drop 9).toString.toNat?).getD 300)
    return (← query
      ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,recurrence,stop_after_first,created_at,updated_at) " ++
       "SELECT ?2,mission_id,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),trigger_kind,reason,prompt,?2,job_id,'interval-rearm',recurrence,0,?5,?5 " ++
       "FROM mission_continuations WHERE id=?1 AND mission_id=?6;")
      #[claim.id, nextId, s!"{acceptedGen}", s!"{nowSec + interval.toUInt64}", iso, mid]).map (fun _ => ())
  return .ok ()

private def remoteWakeupOwned (store : CoreStore) (mid jid : String) (claim : WakeupClaim) : IO (Except String Bool) := do
  let rows ← execParamQueryUnlocked store.missionsDb
    ("SELECT 1 FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
     "WHERE m.id=?1 AND c.id=?2 AND c.request_id=?3 AND c.phase=2 AND c.dispatch_job_id=?4 " ++
     "AND c.run_generation=CAST(?5 AS INTEGER) AND m.run_generation=c.run_generation " ++
     "AND m.status NOT IN ('active','pending','waiting_background','cancelled','failed','completed','not_feasible','acknowledged');")
    #[mid, claim.id, claim.requestId, jid, s!"{claim.generation}"]
  return rows.map (·.size > 1)

-- Parameters: mission ID, generation, whether this is the initial launch ("1"/"0").
private def remoteGoalDispatchOwnerSql : String :=
  "m.id=?1 AND m.run_generation=CAST(?2 AS INTEGER) AND m.goal_mode=1 AND m.status='awaiting_user' " ++
  "AND ((?3='1' AND COALESCE(m.terminal_reason,'')='') OR " ++
  "(?3='0' AND m.terminal_reason IN ('remote_goal_continuation','remote_goal_dispatch_blocked')))"

private def remoteGoalDispatchOwned (store : CoreStore) (missionId jobId : String)
    (gen : UInt64) (initial : Bool) : IO (Except String Bool) := do
  let rows ← execParamQueryUnlocked store.missionsDb
    ("SELECT 1 FROM missions m JOIN remote_node_jobs j ON j.mission_id=m.id WHERE " ++
      remoteGoalDispatchOwnerSql ++ " AND j.job_id=?4 AND j.state IN " ++ Orb.States.JobState.unconfirmedSql ++ ";")
    #[missionId, s!"{gen}", if initial then "1" else "0", jobId]
  return rows.map (·.size > 1)

-- The caller holds the same write transaction as the mission state transition.
private def armRemoteGoalUnlocked (store : CoreStore) (cid mid : String) (generation due : UInt64)
    (objective requestId iso : String) : IO (Except String Unit) := do
  return (← execParamQueryUnlocked store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "VALUES(?1,?2,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),'time','remote_goal',?5,?6,'','remote-goal','','',1,?7,?7);")
    #[cid,mid,toString generation,toString due,remoteGoalPrompt objective,requestId,iso]).map (fun _ => ())

/-- Explicit owner action on a stopped or blocked Goal. The scheduler owns delivery and
    reuses its regular placement, session and authority checks. -/
def resumeRemoteGoal (store : CoreStore) (mid : String) (generation now : UInt64) :
    IO (Except String Bool) := do
  let cid ← newUuidV4
  let iso := formatEpochIso8601Utc now
  withImmediateTx store.missionsDb do
    let query := execParamQueryUnlocked store.missionsDb
    let .ok rows ← query
      (include_str "resume_remote_goal.sql") #[mid,toString generation,iso]
      | return .error "remote_goal_resume_failed"
    let some row := rows[1]? | return .ok false
    unless resumableGoalSession (cell row 1) (cell row 2) do return .error "remote_goal_session_missing"
    if let .error e ← armRemoteGoalUnlocked store cid mid generation now (cell row 0) cid iso then
      return .error e
    return .ok true

/-- Settle the owning job and arm at most one intent under the same write lock as Stop. -/
private def settleRemoteGoalUnlocked (store : CoreStore) (missionId jobId objective finalText : String)
    (generation nowSec : UInt64) (hasSession drained : Bool) : IO (Except String (Option (String × String × Nat))) := do
  let cid ← newUuidV4
  let iso := formatEpochIso8601Utc nowSec
  do
    let query := execParamQueryUnlocked store.missionsDb
    let .ok rows ← query
      ("SELECT (SELECT COUNT(*) FROM mission_continuations WHERE mission_id=m.id AND source='remote-goal'), " ++
       "EXISTS(SELECT 1 FROM mission_continuations WHERE mission_id=m.id AND phase=1) FROM missions m " ++
       "WHERE id=?1 AND run_generation=CAST(?2 AS INTEGER) AND placement_job_id=?3 AND goal_mode=1 " ++
       "AND status IN ('active','pending') AND terminal_reason='remote_node_job';") #[missionId, s!"{generation}", jobId]
      | return .error "remote_goal_owner_read_failed"
    let some row := rows[1]? | return .ok none
    let iteration := cellNat row 0
    let fence : RemoteGoal.TurnFence := ⟨missionId, 1, generation.toNat, jobId⟩
    let decision := RemoteGoal.decide { owner := fence, continuations := iteration }
      { owner := fence, outcome := .succeeded, drained := drained, finalText := finalText,
        kind := .finalAssistant, completionConfirmed := RemoteGoal.hasCompletionMarker finalText, madeProgress := true }
      { maxContinuations := some maxRemoteGoalContinuations, wakeupPending := cellNat row 1 != 0 }
    let (status, reason) := if !drained then ("awaiting_user", "remote_goal_evidence_incomplete") else match decision.effect with
      | .completed => ("completed", "remote_goal_complete")
      | .requestContinuation => if hasSession then ("awaiting_user", "remote_goal_continuation")
        else ("awaiting_user", "remote_goal_session_missing")
      | .park .budgetLimited => ("awaiting_user", "remote_goal_budget_limited")
      | .park .awaitingWakeup => ("awaiting_user", "awaiting_wakeup")
      | _ => ("awaiting_user", "remote_goal_blocked")
    if reason == "remote_goal_continuation" then
      if let .error e ← armRemoteGoalUnlocked store cid missionId generation (nowSec + 2) objective s!"remote-goal:{jobId}" iso then
        return .error e
    if let .error e ← query
        "UPDATE missions SET status=?2,terminal_reason=?3,state_revision=state_revision+1,updated_at=?4 WHERE id=?1;"
        #[missionId, status, reason, iso] then return .error e
    -- A completed remote goal is final: its armed callbacks can never fire again. Turn ends
    -- that park (`awaiting_user`) keep them so the mission can still be woken.
    if status == "completed" && reason == "remote_goal_complete" then
      if let .error e ← query
          ("UPDATE mission_continuations SET phase=4, error='owner_terminal', updated_at=?3 " ++
           "WHERE mission_id=?1 AND phase=1 AND trigger_kind<>'decision_pending' " ++
           "AND COALESCE(run_generation,1)<=CAST(?2 AS INTEGER);")
          #[missionId, s!"{generation}", iso] then return .error e
    return .ok (some (status, reason, decision.state.continuations))

/-- Standalone transition for callers with no transcript. Pollers use
    `settleRemoteAnswer` to commit the status, continuation and notice together. -/
def settleRemoteGoal (store : CoreStore) (missionId jobId objective finalText : String)
    (generation nowSec : UInt64) (hasSession drained : Bool) : IO (Except String (Option (String × String × Nat))) :=
  withImmediateTx store.missionsDb
    (settleRemoteGoalUnlocked store missionId jobId objective finalText generation nowSec hasSession drained)

/-- A referenced answer must already exist when its terminal becomes visible.
    Commit the owning run, mission status and event in one transaction. -/
def settleRemoteAnswer (store : CoreStore) (hub : Option BroadcastHub)
    (mid job : String) (gen nowSec : UInt64) (status reason text : String)
    (answerSeq? : Option UInt64) (drained toolOnly : Bool)
    (goal? : Option (String × Bool) := none) (retryOwner? : Option String := none) :
    IO (Except String (String × String × Nat)) := do
  let ts := formatEpochIso8601Utc nowSec
  let prepare : IO (Except String (Option String × (String × String × Nat))) := do
    if let .error e ← checkAnswerOwner store mid job gen then return .error e
    let query := execParamQueryUnlocked store.missionsDb
    if let some seq := answerSeq? then
      if !drained || text.isEmpty then return .error "answer_incomplete"
      let .ok rows ← query
        ("SELECT 1 FROM mission_events WHERE mission_id=?1 AND seq=CAST(?2 AS INTEGER) " ++
         "AND event_type='assistant_message' AND json_valid(payload) " ++
         "AND json_extract(payload,'$.metadata.answer_generation')=?3 " ++
         "AND json_extract(payload,'$.metadata.answer_job')=?4 AND json_extract(payload,'$.content')=?5;")
        #[mid,toString seq,toString gen,job,text] | return .error "answer_verify_failed"
      if rows.size ≤ 1 then return .error "answer_reference_missing"
    -- Recovery and Goal settlement read placement. Persist the verified
    -- legacy owner in this transaction, never just from an incoming job id.
    if let .error e ← query
        "UPDATE missions SET placement_job_id=?2 WHERE id=?1 AND COALESCE(placement_job_id,'')='';"
        #[mid, job] then return .error e
    let (nextStatus, nextReason, iteration) ← match goal? with
      | some (objective, hasSession) =>
        match ← settleRemoteGoalUnlocked store mid job objective text gen nowSec hasSession drained with
        | .error e => return .error e
        | .ok none => return .error "event_generation_fenced"
        | .ok (some decision) => pure decision
      | none =>
        let prior? ← match retryOwner? with
          | none => pure none
          | some owner => do
            let .ok prior ← committedRetryReasonUnlocked store mid ⟨gen, owner, job⟩
              | return .error "retry_read_failed"
            pure prior
        let (status, reason) := prior?.map (fun r => ("awaiting_user", r)) |>.getD (status, reason)
        if let .error e ← query
            ("UPDATE missions SET status=?2,terminal_reason=?3,state_revision=state_revision+1,updated_at=?4 " ++
             "WHERE id=?1;") #[mid,status,reason,ts] then return .error e
        pure (status, reason, 0)
    let outcome := if answerSeq?.isSome then "text"
      else if nextStatus == "failed" then "failed"
      else if drained && toolOnly && text.isEmpty then "no_output"
      else "incomplete"
    if nextStatus == "completed" && outcome == "incomplete" then return .error "answer_incomplete"
    if let .error e ← closeRemoteRunUnlocked store mid job gen nextReason ts true then return .error e
    let metadata : Array (String × JVal) := #[("answer_generation", .str (toString gen)),
      ("answer_job", .str job), ("answer_outcome", .str outcome)]
    let metadata := match answerSeq? with
      | some seq => metadata.push ("answer_sequence", .str (toString seq))
      | none => metadata
    let eventContent := if outcome == "failed" then "" else text
    let payload := renderCompact (.obj #[("status", .str nextStatus), ("content", .str eventContent),
      ("reason", .str nextReason), ("metadata", .obj metadata)])
    return .ok (some payload, (nextStatus, nextReason, iteration))
  match ← appendPreparedMissionStatus store mid ts prepare with
  | .error e => return .error e
  | .ok (seq, payload, decision) =>
    if !(← isBroadcastHubBridged hub) then
      publishControlEvent hub "mission_status_changed" payload (some mid) (some seq)
    return .ok decision

/-- Commit the retry and its notice together. A stale completion must not
    announce a retry or a terminal failure on the replacement turn. -/
private def recordRetryEvent (store : CoreStore) (hub : Option BroadcastHub)
    (missionId : String) (turn : RetryTurn) (retry? : Option TurnRetry)
    (kind payload nowIso : String) : IO Bool := do
  let prepare : IO (Except String (Option String × Bool)) := do
    let owned ← match retry? with
      | some retry => insertRetryUnlocked store missionId turn nowIso retry
      | none => do
        let .ok prior ← readRetryUnlocked store missionId turn | return .error "retry_read_failed"
        if prior.isSome then return .ok (none, false)
        let .ok rows ← execParamQueryUnlocked store.missionsDb ("SELECT 1" ++ retryTurnFromSql)
          #[missionId, toString turn.generation, turn.owner, turn.job]
          | return .error "diagnostic_owner_read_failed"
        if rows.size != 2 then return .ok (none, false)
        if kind == "error" then
          let msg := errorMessage payload
          if !msg.isEmpty then
            let .ok prev ← execParamQueryUnlocked store.missionsDb latestEventSql #[missionId]
              | return .error "diagnostic_read_failed"
            if repeatsError prev msg then return .ok (none, true)
        pure (.ok (some true))
    return owned.map fun result => (if result == some true then some payload else none, result.isSome)
  match ← retryAnswerWrite (appendPreparedMissionEvent store missionId kind nowIso prepare) with
  | .error _ =>
    IO.eprintln "[orb-core] retry transaction failed"
    return false
  | .ok (seq, _, applied) =>
    if applied && seq != 0 && !(← isBroadcastHubBridged hub) then
      publishControlEvent hub kind payload (some missionId) (some seq)
    return applied

/-- A poller or host may resume after an ownership change or an already
    committed retry. Check both inside the event write before publishing. -/
def recordTurnDiagnostic (store : CoreStore) (hub : Option BroadcastHub)
    (missionId : String) (turn : RetryTurn) (payload nowIso : String) : IO Unit :=
  discard <| recordRetryEvent store hub missionId turn none "error" payload nowIso

/-- Retries a turn gets after ending with no output before the mission is `failed`. -/
def maxEmptyTurnRetries : Nat := 2

/-- Call when a turn ended "successfully" with no assistant text. If it also made no
    tool call since the last user message, it did no work: that is a failure, never a
    completion. Returns `none` when the turn did produce work (tool-only turns are
    legitimate), otherwise the mission status to write: `awaiting_user` with a durable
    one-shot retry armed (at most `maxEmptyTurnRetries` per user message), else `failed`.
    The retry is a `mission_continuations` row, so it survives a Core restart. -/
def settleEmptyTurn (store : CoreStore) (broadcastHub? : Option BroadcastHub)
    (missionId nowIso : String) (nowSec : UInt64) (turn : RetryTurn) (retryable : Bool := true) : IO (Option String) := do
  let produced := match ← execParamQuery store.missionsDb
      ("SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type IN ('tool_call','tool_result','assistant_message') " ++
       "AND id > COALESCE((SELECT MAX(id) FROM mission_events WHERE mission_id=?1 AND event_type='user_message'),0);") #[missionId] with
    | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 1
    | .error _ => 1
  if produced > 0 then return none
  -- Attempts so far: set when the turn that just ended was itself launched by a retry.
  let prior := match ← execParamQuery store.missionsDb
      ("SELECT c.reason FROM mission_continuations c WHERE c.mission_id=?1 AND c.reason LIKE 'empty_turn_retry:%' AND instr(COALESCE(" ++
       "(SELECT payload FROM mission_events WHERE mission_id=?1 AND event_type='user_message' ORDER BY id DESC LIMIT 1),''), c.id) > 0 LIMIT 1;") #[missionId] with
    | .ok rs => ((rs[1]?.bind (·[0]?)).bind fun r => (r.drop 17).toString.toNat?).getD 0
    | .error _ => maxEmptyTurnRetries
  if retryable && prior < maxEmptyTurnRetries then
    let cid ← newUuidV4
    let retry : TurnRetry := ⟨cid, "empty-turn-retry",
      s!"empty_turn_retry:{prior + 1}",
      "Your previous turn ended without any output or tool call. Continue the task from where you left off.", (nowSec + 20 * (prior.toUInt64 + 1))⟩
    let armed ← recordRetryEvent store broadcastHub? missionId turn (some retry) "error"
        (renderCompact (.obj #[("message", .str s!"The model returned no output. Retrying ({prior + 1} of {maxEmptyTurnRetries})."),
          ("code", .str "empty_turn"), ("retryable", .bool true)])) nowIso
    if armed then
      return some "awaiting_user"
    return none
  let applied ← recordRetryEvent store broadcastHub? missionId turn none "error"
    (renderCompact (.obj #[("message", .str s!"The model returned no output after {prior + 1} attempt(s). The turn failed."),
      ("code", .str "empty_turn"), ("retryable", .bool false)])) nowIso
  unless applied do return none
  return some "failed"

/-- Retries a turn gets after a transient failure (stream cut, idle timeout, provider outage,
    harness exit) before the mission is `failed`. -/
def maxTransientTurnRetries : Nat := 2

/-- The one classifier of transient turn failures, shared by every harness (Core-hosted turns in
    `Control.lean` and remote node jobs). It reads typed error codes, never phrases
    (`docs/specs/typed-errors.md`, `OrbCore.ErrorClass.classifyText?`): the `[orb:<code>]` tag the
    proxy and the harness drivers put in the error text, the error JSON's code fields, or else the
    HTTP status (502/503/504/529 is `provider_unavailable`). Registered permanent codes
    (`no_provider_for_model`, `no_cyber_access_account`, …) are never retried. -/
def classifyTransientTurnFailureText? (raw : String) : Option TransientTurnFailureReason :=
  match OrbCore.ErrorClass.classifyText? raw with
  | some (.transient .streamIncomplete)    => some .streamIncomplete
  | some (.transient .idleTimeout)         => some .idleTimeout
  | some (.transient .providerUnavailable) => some .providerUnavailable
  | some (.transient .harnessExited)       => some .harnessExited
  | some .permanent | none                 => none

/-- Encode `TransientTurnFailureReason` as its kernel gate reason code (`1..4`). -/
def transientTurnFailureReasonCode : TransientTurnFailureReason → UInt8
  | .streamIncomplete    => 1
  | .idleTimeout         => 2
  | .providerUnavailable => 3
  | .harnessExited       => 4

/-- What a recovered turn is told, and how the recovery reads in the transcript. A harness that
    died mid-command may have left effects behind, and one killed for memory would be killed again
    by the same command. -/
def transientRetryText (reason : TransientTurnFailureReason) (errText : String) : String × String :=
  if (OrbCore.ErrorClass.taggedCodes errText).head? == some "harness_out_of_memory" then
    ("Your previous turn was killed because it reached this machine's memory limit for one turn. " ++
      "Do not run the last command again unchanged. First check what it completed and which processes or files it left. " ++
      "Then continue with less memory. Send large output to a file and read only parts of it, because tool output " ++
      "also counts towards the limit. Use fewer parallel jobs, smaller targets, or a remote build or CI.",
     "The turn ran out of memory")
  else if reason == .harnessExited then
    ("Your previous turn stopped because the agent process exited unexpectedly. " ++
      "Check what the last command completed before repeating it, then continue the task from where you left off.",
     "The agent process exited unexpectedly")
  else
    (s!"Your previous turn was interrupted by a transient upstream failure ({reason.reasonString}). Continue the task from where you left off.",
     s!"Transient upstream failure ({reason.reasonString})")

/-- Settle a failed turn when `classifyTransientTurnFailureText?` calls its failure transient.
    Consults `verifyTransientTurnRecovery` (`OrbCore.Spec`):
    - At most `maxTransientTurnRetries` (`2`) times per user instruction, emits a visible `recovered` event,
      arms a durable one-shot `mission_continuations` row with `20 * (prior + 1)` seconds backoff, and returns
      `some ("awaiting_user", "transient_turn_retry")`.
    - On the 3rd consecutive cut (`prior >= 2`) or when `retryable = false`, emits a terminal `error` event and
      returns `some ("failed", reasonString)`.
    - Returns `none` when the turn failure is not transient. -/
def settleTransientTurnFailure
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (missionId nowIso : String)
    (nowSec : UInt64) (turn : RetryTurn)
    (errText? : Option String := none)
    (retryable : Bool := true) : IO (Option (String × String)) := do
  let mut reason? := errText?.bind classifyTransientTurnFailureText?
  -- A current diagnostic (including auth, policy and budget refusals) supersedes stale errors.
  if reason?.isNone && (errText?.getD "").trimAscii.isEmpty then
    if let .ok eRows ← execParamQuery store.missionsDb
        ("SELECT COALESCE(payload,'') FROM mission_events WHERE mission_id=?1 AND event_type='error' " ++
         "AND id > COALESCE((SELECT MAX(id) FROM mission_events WHERE mission_id=?1 AND event_type='user_message'),0) " ++
         "ORDER BY id DESC LIMIT 1;") #[missionId] then
      if eRows.size > 1 then
        reason? := classifyTransientTurnFailureText? (cell eRows[1]! 0)
  let some reason := reason?
    | return none
  let reasonStr := reason.reasonString
  let reasonCode := transientTurnFailureReasonCode reason
  let prior := match ← execParamQuery store.missionsDb
      ("SELECT c.reason FROM mission_continuations c WHERE c.mission_id=?1 AND c.reason LIKE 'transient_turn_retry:%' AND instr(COALESCE(" ++
       "(SELECT payload FROM mission_events WHERE mission_id=?1 AND event_type='user_message' ORDER BY id DESC LIMIT 1),''), c.id) > 0 LIMIT 1;") #[missionId] with
    | .ok rs =>
      ((rs[1]?.bind (·[0]?)).bind fun r =>
        let rest := (r.drop 21).toString
        ((rest.splitOn ":").headD "").toNat?).getD 0
    | .error _ => maxTransientTurnRetries
  let priorU8 : UInt8 := (Nat.min prior 255).toUInt8
  let retryFlag : UInt8 := if retryable then 1 else 0
  if verifyTransientTurnRecovery reasonCode priorU8 retryFlag == 1 then
    let cid ← newUuidV4
    let backoffSec := 20 * (prior.toUInt64 + 1)
    let (prompt, notice) := transientRetryText reason (errText?.getD "")
    let retry : TurnRetry := ⟨cid, "transient-turn-retry",
      s!"transient_turn_retry:{prior + 1}:{reasonStr}", prompt, (nowSec + backoffSec)⟩
    let armed ← recordRetryEvent store broadcastHub? missionId turn (some retry) "recovered"
        (renderCompact (.obj #[
          ("message", .str s!"{notice}; recovering turn ({prior + 1} of {maxTransientTurnRetries})."),
          ("reason", .str reasonStr),
          ("code", .str reasonStr),
          ("attempt", .num s!"{prior + 1}"),
          ("max_retries", .num s!"{maxTransientTurnRetries}"),
          ("backoff_seconds", .num s!"{backoffSec}"),
          ("continuation_id", .str cid),
          ("retryable", .bool true)
        ])) nowIso
    if armed then
      return some ("awaiting_user", "transient_turn_retry")
    return none
  let applied ← recordRetryEvent store broadcastHub? missionId turn none "error"
    (renderCompact (.obj #[
      ("message", .str s!"Turn failed after {prior + 1} transient upstream failure(s) ({reasonStr})."),
      ("reason", .str reasonStr),
      ("code", .str reasonStr),
      ("retryable", .bool false)
    ])) nowIso
  unless applied do return none
  return some ("failed", reasonStr)

/-- How long Core parks an Antigravity account after relaying Google's answer to a Cloud Code
    call (`Control.handleNativeAntigravity`, the path of local missions on Core accounts), or
    `none` to leave it in rotation. Out of quota (`429` naming the account quota or when it
    resets): until the reset, one hour when unstated. A plain `429` is a short rate limit the
    CLI retries itself, so it parks nothing. Google disabled the account for its terms of service
    (`ClaudeControl.isAntigravityTosBan`): a day. Google wants the account verified (a `loadCodeAssist`
    answer with only ineligible tiers, or a refusal saying so): six hours, as for a failed turn
    (`settleAntigravityQuotaFailover`). The park is the same `cli_quota_429` marker, so the next
    choice (`chooseAntigravityAccount?`) passes the account over. -/
def antigravityRelayParkSecs? (status : Nat) (rpc body : String) : Option UInt64 :=
  let lower := body.toLower
  if status == 429 then
    match OrbBin.ClaudeControl.parseAntigravityQuotaResetSecs? body with
    | some secs => some (max secs 60)
    | none =>
      if lower.contains "individual quota reached" || lower.contains "quota_exhausted" then some 3600
      else none
  else if OrbBin.ClaudeControl.isAntigravityTosBan body then some 86400
  else if OrbBin.ClaudeControl.isAntigravityVerificationError body then some 21600
  else if rpc == "loadCodeAssist" && status / 100 == 2 then
    match OrbBin.Json.parse body with
    | .ok jv => if (projectAntigravityAssist jv).2 then some 21600 else none
    | .error _ => none
  else none

/-- How long a failed `agy` turn's error parks its account (`none`: not an account failure).
    Google disabled it for its terms of service: a day, it fails every turn. Google wants it
    verified (its login still looks connected): six hours. Out of quota: until the reset it
    names, else an hour. One rule for node turns (`settleAntigravityQuotaFailover`) and turns on
    the user's computer (`POST /api/control/missions/:id/antigravity-outcome`). -/
def antigravityFailureParkSecs? (errText : String) : Option UInt64 :=
  if OrbBin.ClaudeControl.isAntigravityTosBan errText then some 86400
  else if OrbBin.ClaudeControl.isAntigravityVerificationError errText then some 21600
  else if OrbBin.ClaudeControl.isAntigravityModelUnavailable errText then some 21600
  else if OrbBin.ClaudeControl.isAntigravityQuotaError errText then
    some ((OrbBin.ClaudeControl.parseAntigravityQuotaResetSecs? errText).getD 3600)
  else none

/-- Maximum automatic Antigravity account quota failovers per user turn. -/
def maxAntigravityQuotaFailovers : Nat := 8

/-- When an Antigravity CLI turn fails with `429 RESOURCE_EXHAUSTED` (`Individual quota reached`),
    record the account's quota exhaustion (with its parsed reset timestamp) so future dispatches
    skip it automatically. If another enabled Antigravity account is non-exhausted, arm a durable
    one-shot continuation (`source='antigravity-quota-failover'`) to resume seamlessly on that
    account instead of leaving the mission `failed`. -/
def settleAntigravityQuotaFailover
    (store : CoreStore)
    (hub? : Option ProviderRuntimeHub)
    (broadcastHub? : Option BroadcastHub)
    (coreWorkDir missionId nowIso : String)
    (nowSec : UInt64) (turn : RetryTurn)
    (errText? : Option String)
    (agyAcctId? agyOauthFile? : Option String)
    (allowVpn : Bool := true) : IO (Option (String × String)) := do
  let some errText := errText? | return none
  let some resetSecs := antigravityFailureParkSecs? errText | return none
  let banned := OrbBin.ClaudeControl.isAntigravityTosBan errText
  let needsVerification := !banned && OrbBin.ClaudeControl.isAntigravityVerificationError errText
  let .ok models ← execParamQuery store.missionsDb
      ("SELECT COALESCE(m.model_override,''),COALESCE(m.deadline,'')" ++ retryTurnFromSql)
      #[missionId, toString turn.generation, turn.owner, turn.job] | return none
  if models.size != 2 then return none
  let missionModel := (cell models[1]! 0).trimAscii.toString
  let resetAt := nowSec + resetSecs
  recordAntigravityQuotaExhaustion hub? agyAcctId? agyOauthFile? nowSec resetAt
    (model := if banned || needsVerification then "" else missionModel)
  -- Keep account identity, tenant preferences and route constraints on retries.
  let .ok binding ← nativeMissionAccount? store missionId | return none
  let allowed ← planCandidates store coreWorkDir turn.owner
  let hydrated ← (← loadHydratedProviders store coreWorkDir).filterM fun hp => do
    unless allowed.contains hp.id && !hp.boundOauthFile.isEmpty && binding.all (· == hp.id) do
      return false
    match ← OrbCore.AccountVpnRoutes.snapshot store.missionsDb hp.id with
    | .ok (.direct _) => return true
    | .ok (.vpn _) => return allowVpn
    | .error _ => return false
  if let some hub := hub? then
    refreshStaleAntigravityUsage hub store coreWorkDir hydrated nowSec
  let mut pool := Availability.unavailable
  let genuineQuota := !banned && !needsVerification &&
    !OrbBin.ClaudeControl.isAntigravityModelUnavailable errText &&
    OrbBin.ClaudeControl.isAntigravityQuotaError errText
  for hp in hydrated do
    let sameFile := agyOauthFile?.any (fun f => !f.isEmpty && f == hp.boundOauthFile)
    let sameId := agyAcctId?.any (fun a => !a.isEmpty && a == hp.id)
    let state ← antigravityAvailability store hub? hp nowSec missionModel
    let eligibility := if sameFile || sameId then
        if genuineQuota then state.both (.waitUntil resetAt) else Availability.unavailable
      else state
    pool := pool.either eligibility
  let prior := match ← execParamQuery store.missionsDb
      ("SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 " ++
       "AND source IN ('antigravity-quota-failover','antigravity-quota-wait') AND request_id<>('orb-retry:'||json_array(?2,?3,?4)) " ++
       "AND created_at >= COALESCE((SELECT timestamp FROM mission_events WHERE mission_id=?1 AND event_type='user_message' " ++
       "AND CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload,'$.source'),'')<>'wakeup' ELSE 1 END ORDER BY id DESC LIMIT 1),'');")
      #[missionId, toString turn.generation, turn.owner, turn.job] with
    | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD maxAntigravityQuotaFailovers
    | .error _ => maxAntigravityQuotaFailovers
  if let .waitUntil due := pool then
    unless genuineQuota && due > nowSec && prior < maxAntigravityQuotaFailovers do return none
    unless withinMissionDeadline (cell models[1]! 1) due do return none
    let cid ← newUuidV4
    let retry : TurnRetry := ⟨cid, "antigravity-quota-wait", "Waiting for Antigravity quota",
      "Quota wait ended. Reconcile existing work and tool outcomes before continuing the same task.", due⟩
    let armed ← recordRetryEvent store broadcastHub? missionId turn (some retry) "recovered"
      (renderCompact (.obj #[
        ("message", .str s!"Waiting for Antigravity quota until {formatEpochIso8601Utc due}."),
        ("reason", .str "antigravity_quota_wait"), ("code", .str "antigravity_quota_wait"),
        ("continuation_id", .str cid), ("backoff_seconds", .num s!"{due - nowSec}"),
        ("retryable", .bool true)])) nowIso
    return if armed then some ("awaiting_user", "antigravity_quota_wait") else none
  unless pool == .ready do return none
  if prior < maxAntigravityQuotaFailovers then
    let cid ← newUuidV4
    let backoffSec : UInt64 := 5
    let retry : TurnRetry := ⟨cid, "antigravity-quota-failover",
      s!"antigravity_quota_failover:{prior + 1}",
      (if banned then "Your previous Antigravity turn used an account that Google has disabled and was switched to another Antigravity account. Continue the task from where you left off."
         else if needsVerification then "Your previous Antigravity turn used an account that Google wants verified and was switched to another Antigravity account. Continue the task from where you left off."
         else "Your previous Antigravity turn hit an account quota limit and was switched to another Antigravity account. Continue the task from where you left off."), (nowSec + backoffSec)⟩
    let armed ← recordRetryEvent store broadcastHub? missionId turn (some retry) "recovered"
        (renderCompact (.obj #[
          ("message", .str (if banned
            then s!"Google has disabled this Antigravity account (terms of service); failing over to another account ({prior + 1} of {maxAntigravityQuotaFailovers})."
            else if needsVerification
            then s!"Google asks to verify this Antigravity account; failing over to another account ({prior + 1} of {maxAntigravityQuotaFailovers})."
            else s!"Antigravity account quota exhausted; failing over to another account ({prior + 1} of {maxAntigravityQuotaFailovers}).")),
          ("reason", .str "antigravity_quota_failover"),
          ("code", .str "antigravity_quota_failover"),
          ("attempt", .num s!"{prior + 1}"),
          ("max_retries", .num s!"{maxAntigravityQuotaFailovers}"),
          ("backoff_seconds", .num s!"{backoffSec}"),
          ("continuation_id", .str cid),
          ("retryable", .bool true)
        ])) nowIso
    if armed then
      return some ("awaiting_user", "antigravity_quota_failover")
  return none

private def persistDiscoveredSessionId (store : CoreStore) (missionId sid : String) : IO Unit := do
  let clean := sid.trimAscii.toString
  if !clean.isEmpty then
    discard <| execParamQuery store.missionsDb
      "UPDATE missions SET session_id=?2, resumable=1 WHERE id=?1 AND COALESCE(session_id,'')<>?2;"
      #[missionId, clean]

private def emitContextReading (store : CoreStore) (hub? : Option BroadcastHub)
    (mid nowIso model : String) (used : Nat) : IO Unit := do
  let capacity := (OrbBin.HarnessProxy.defaultModelLimits model).context
  emitMissionEventAndBroadcast store hub? mid "context"
    (renderCompact (.obj #[("used_tokens", .nat used), ("limit_tokens", .nat capacity)])) nowIso

def claudeParentContext? (frame : JVal) : Option Nat := do
  let parent := frame.fieldOrNull "parent_tool_use_id"
  guard (parent == .null || parent == .str "")
  let usage := (frame.fieldOrNull "message").fieldOrNull "usage"
  let input ← usage.fieldNat? "input_tokens"
  return input + (usage.fieldNat? "cache_creation_input_tokens").getD 0 +
    (usage.fieldNat? "cache_read_input_tokens").getD 0

def waitingForBackground : String := "Waiting for background jobs"

/-- `(background jobs, turn ended)` after one Claude Code stream record. A subagent's records do
    not reopen its parent's turn. -/
def claudeBackground (state : Nat × Bool) (record : JVal) : Nat × Bool :=
  match (record.fieldStr? "type").getD "" with
  | "system" =>
    if record.fieldStr? "subtype" == some "background_tasks_changed" then
      (((record.fieldArr? "tasks").map (·.size)).getD state.1, state.2)
    else state
  | "result" => (state.1, true)
  | "stream_event" | "assistant" =>
    if (record.fieldStr? "parent_tool_use_id").all String.isEmpty then (state.1, false) else state
  | _ => state

private def ingestClaudeStreamLine
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (missionId rawLine nowIso : String)
    (acc : RemoteStreamAcc) : IO RemoteStreamAcc := do
  let trimmed := rawLine.trimAscii.toString
  if trimmed.isEmpty then return acc
  let .ok jv := OrbBin.Json.parse trimmed
    | return acc
  let mut next := acc
  if let some sid := (jv.fieldStr? "session_id").filter (!·.isEmpty) then
    if next.sessionId? != some sid then
      next := { next with sessionId? := some sid }
      persistDiscoveredSessionId store missionId sid
  let ty := (jv.fieldStr? "type").getD ""
  let (tasks, ended) := claudeBackground (next.backgroundTasks, next.turnEnded) jv
  next := { next with backgroundTasks := tasks, turnEnded := ended }
  if ty == "result" && awaitingBackground next then
    emitMissionPresentationNotice store missionId "mission_activity" (activity? := some waitingForBackground)
  -- Close the thought before anything that follows it is stored.
  let event := jv.fieldOrNull "event"
  let thinks := (event.fieldStr? "type") == some "ping" ||
    #["thinking_delta", "signature_delta"].contains (((event.fieldOrNull "delta").fieldStr? "type").getD "")
  if #["assistant", "user", "result"].contains ty || (ty == "stream_event" && !thinks) then
    next ← saveThought store broadcastHub? missionId next true
  if ty == "stream_event" then
    let ev := jv.fieldOrNull "event"
    if (ev.fieldStr? "type") == some "content_block_delta" then
      let delta := ev.fieldOrNull "delta"
      let dty := (delta.fieldStr? "type").getD ""
      if dty == "text_delta" then
        let piece := (delta.fieldStr? "text").getD ""
        if !piece.isEmpty then
          let full := next.text ++ piece
          next := { next with text := full, sawPartialDeltas := true }
          upsertMissionTextDeltaAndBroadcast store broadcastHub? missionId
            (renderCompact (.obj #[("content", .str full)]))
            (renderCompact (.obj #[("content", .str full), ("delta", .str piece)]))
            nowIso none
      else if dty == "thinking_delta" then
        next ← growThought next ((delta.fieldStr? "thinking").getD "") (jv.fieldStr? "uuid")
  else if ty == "assistant" then
    let msg := jv.fieldOrNull "message"
    if let some used := claudeParentContext? jv then
      let model := (msg.fieldStr? "model").getD ""
      emitContextReading store broadcastHub? missionId nowIso ("anthropic/" ++ model) used
    let blocks := (msg.fieldArr? "content").getD #[]
    for blk in blocks do
      let bty := (blk.fieldStr? "type").getD ""
      if bty == "tool_use" then
        next := { next with sawTool := true }
        let cid := (blk.fieldStr? "id").getD "tool"
        let nm := (blk.fieldStr? "name").getD "tool"
        let inp := (blk.field? "input").getD (.obj #[])
        emitMissionEventAndBroadcast store broadcastHub? missionId "tool_call"
          (renderCompact (.obj #[("tool_call_id", .str cid), ("tool_name", .str nm), ("name", .str nm), ("args", inp)])) nowIso
      else if bty == "text" && !next.sawPartialDeltas then
        let piece := (blk.fieldStr? "text").getD ""
        if !piece.isEmpty then
          let deltaPiece := if next.text.isEmpty then piece else "\n\n" ++ piece
          let full := next.text ++ deltaPiece
          next := { next with text := full }
          upsertMissionTextDeltaAndBroadcast store broadcastHub? missionId
            (renderCompact (.obj #[("content", .str full)]))
            (renderCompact (.obj #[("content", .str full), ("delta", .str deltaPiece)]))
            nowIso none
  else if ty == "user" then
    let msg := jv.fieldOrNull "message"
    let blocks := (msg.fieldArr? "content").getD #[]
    for blk in blocks do
      if (blk.fieldStr? "type") == some "tool_result" then
        next := { next with sawTool := true }
        let cid := (blk.fieldStr? "tool_use_id").getD "tool"
        let isErr := (blk.fieldBool? "is_error").getD false
        let outVal := (blk.field? "content").getD (.str "")
        emitMissionEventAndBroadcast store broadcastHub? missionId "tool_result"
          (renderCompact (.obj #[
            ("tool_call_id", .str cid),
            ("is_error", .bool isErr),
            ("result", outVal)
          ])) nowIso
  else if ty == "result" then
    let isErr := (jv.fieldBool? "is_error").getD false
    let resTxt := (jv.fieldStr? "result").getD ""
    let usageObj := jv.fieldOrNull "usage"
    let inTok? := (usageObj.fieldUInt64? "input_tokens").orElse (fun _ => jv.fieldUInt64? "input_tokens")
    let outTok? := (usageObj.fieldUInt64? "output_tokens").orElse (fun _ => jv.fieldUInt64? "output_tokens")
    let crTok? := (usageObj.fieldUInt64? "cache_read_input_tokens").orElse (fun _ => usageObj.fieldUInt64? "cache_read_tokens")
    let mdl? := ((jv.fieldStr? "model").orElse (fun _ => (jv.fieldOrNull "message").fieldStr? "model")).filter (!·.trimAscii.toString.isEmpty)
    if inTok?.isSome || outTok?.isSome || crTok?.isSome || mdl?.isSome then
      next := {
        next with
        model? := mdl?.orElse (fun _ => next.model?)
        inputTokens? := inTok?.orElse (fun _ => next.inputTokens?)
        outputTokens? := outTok?.orElse (fun _ => next.outputTokens?)
        cacheReadTokens? := crTok?.orElse (fun _ => next.cacheReadTokens?)
      }
    if isErr && !resTxt.isEmpty then
      next := { next with lastError? := some resTxt }
    else if !isErr && next.text.isEmpty && !resTxt.isEmpty then
      next := { next with text := resTxt }
      upsertMissionTextDeltaAndBroadcast store broadcastHub? missionId
        (renderCompact (.obj #[("content", .str resTxt)]))
        (renderCompact (.obj #[("content", .str resTxt), ("delta", .str resTxt)]))
        nowIso none
  return next

private def ingestRemoteHarnessLine
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (backend missionId rawLine : String) (goalJobId? : Option String)
    (acc : RemoteStreamAcc) : IO RemoteStreamAcc := do
  let nowIso := formatEpochIso8601Utc (← nowEpoch)
  let bLow := backend.trimAscii.toString.toLower
  let harness := if bLow == "claude" then "claudecode" else bLow
  if harness == "claudecode" then
    let next ← ingestClaudeStreamLine store broadcastHub? missionId rawLine nowIso acc
    let active := ["\"type\":\"assistant\"", "\"type\":\"stream_event\""].any (fun k => (rawLine.splitOn k).length > 1)
    return { next with sawActivity := next.sawActivity || active }
  else
    let parsed := OrbBin.ClaudeControl.parseOneShotHarnessEvent harness rawLine
    let mut next := acc
    if let some input := parsed.inputTokens? then
      let model := (parsed.model?.orElse fun _ => acc.model?).getD (if harness == "codex" then "gpt-" else "")
      emitContextReading store broadcastHub? missionId nowIso model
        (input.toNat + (parsed.cacheReadTokens?.getD 0).toNat)
    if let some sid := parsed.sessionId?.filter (!·.isEmpty) then
      if next.sessionId? != some sid then
        next := { next with sessionId? := some sid }
        persistDiscoveredSessionId store missionId sid
    if parsed.model?.isSome || parsed.inputTokens?.isSome || parsed.outputTokens?.isSome || parsed.cacheReadTokens?.isSome then
      next := {
        next with
        model? := parsed.model?.orElse (fun _ => next.model?)
        inputTokens? := OrbBin.ClaudeControl.accumulateUsageCounter harness next.inputTokens? parsed.inputTokens?
        outputTokens? := OrbBin.ClaudeControl.accumulateUsageCounter harness next.outputTokens? parsed.outputTokens?
        cacheReadTokens? := OrbBin.ClaudeControl.accumulateUsageCounter harness next.cacheReadTokens? parsed.cacheReadTokens?
      }
    if let some em := parsed.errorMsg? then
      next := { next with lastError? := some em }
    if parsed.thinking?.isSome || parsed.activity?.isSome || !parsed.textDelta.isEmpty then
      next := { next with sawActivity := true }
    if parsed.thinkingChunk then
      next ← growThought next (parsed.thinking?.getD "") none
    else
      next ← saveThought store broadcastHub? missionId next true
    if let some th := parsed.thinking?.filter (fun _ => !parsed.thinkingChunk) then
      emitMissionEventAndBroadcast store broadcastHub? missionId "thinking"
        (renderCompact (.obj #[("content", .str th), ("done", .bool true)])) nowIso
    if let some act := parsed.activity? then
      let lookups := if harness == "opencode" && planLookup act.toJVal then
        next.planLookups?.map (· + 1) else none
      next := { next with sawTool := true, planLookups? := lookups }
      let evTy := if act.done then "tool_result" else "tool_call"
      let pl := act.toJVal
      emitMissionEventAndBroadcast store broadcastHub? missionId evTy (renderCompact pl) nowIso
    if !parsed.textDelta.isEmpty then
      let (piece, lastMsg?) := OrbBin.ClaudeControl.joinHarnessText harness next.text next.lastMessageId? parsed
      if piece.isEmpty then return next
      let full := next.text ++ piece
      next := { next with text := full, lastMessageId? := lastMsg? }
      let mut fields : Array (String × JVal) := #[("content", .str full)]
      let mut codexItemId? : Option String := none
      if let some jobId := goalJobId? then
        if harness == "codex" && parsed.wholeMessage then
          if let some itemId := parsed.messageId? then
            codexItemId? := some itemId
            fields := fields ++ #[("codex_goal_job", .str jobId), ("codex_item_id", .str itemId),
              ("codex_item_chars", JVal.nat parsed.textDelta.length)]
      let fullPayload := renderCompact (.obj fields)
      let livePayload := renderCompact (.obj (fields.push ("delta", .str piece)))
      upsertMissionTextDeltaAndBroadcast store broadcastHub? missionId
        fullPayload livePayload nowIso codexItemId?
    return next

/-- Preserve the streamed snapshots. Only the final display folds a verbatim echo from
    two distinct complete Codex items in the same Goal job. Old snapshots lack provenance. -/
def codexGoalFinalText (store : CoreStore) (missionId jobId raw : String) : IO String := do
  unless RemoteGoal.hasCompletionMarker raw do return raw
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT event_type,payload FROM mission_events WHERE mission_id=?1 AND event_type IN " ++
       "('text_delta','user_message','tool_call','tool_result','thinking','assistant_message') " ++
       "AND CASE WHEN event_type='assistant_message' AND json_valid(payload) THEN " ++
       "json_extract(payload,'$.metadata.answer_job') IS NOT ?2 ELSE 1 END " ++
       "ORDER BY (CASE WHEN seq > 0 THEN seq ELSE COALESCE(sequence, 0) END) DESC, id DESC LIMIT 2;")
      #[missionId,jobId] | return raw
  unless rows.size == 3 && cell rows[1]! 0 == "text_delta" && cell rows[2]! 0 == "text_delta" do return raw
  let .ok current := OrbBin.Json.parse (cell rows[1]! 1) | return raw
  let .ok previous := OrbBin.Json.parse (cell rows[2]! 1) | return raw
  unless [current, previous].all (fun e => e.fieldStr? "codex_goal_job" == some jobId) do return raw
  let some prevId := previous.fieldStr? "codex_item_id" | return raw
  let some currId := current.fieldStr? "codex_item_id" | return raw
  unless !prevId.isEmpty && !currId.isEmpty && prevId != currId && current.fieldStr? "content" == some raw do return raw
  let some prior := previous.fieldStr? "content" | return raw
  let some n := previous.fieldNat? "codex_item_chars" | return raw
  let some m := current.fieldNat? "codex_item_chars" | return raw
  unless 0 < n && n < m && n ≤ prior.length && m ≤ raw.length do return raw
  let item := (raw.takeEnd m).toString
  let echoed := (prior.takeEnd n).toString
  unless item.startsWith echoed do return raw
  let suffix := (item.drop n).toString
  let marker := suffix.trimAsciiEnd.toString
  unless marker == "\n" ++ RemoteGoal.completionMarker || marker == "\r\n" ++ RemoteGoal.completionMarker do return raw
  let (piece, _) := OrbBin.ClaudeControl.joinHarnessText "codex" prior none { textDelta := item, wholeMessage := true }
  let finalText := prior ++ suffix
  unless raw == prior ++ piece && RemoteGoal.hasCompletionMarker finalText do return raw
  return finalText

/-- What a failed turn's `error` event names when Google asks the owner to verify the Antigravity
    account the turn ran on: Orb's own provider row id, never Google's URL, the account's email or
    a token. Clients resolve it through `GET /api/ai/providers`, where Core shows the account in
    full (`added_by_me`, email, usage) only to the member who added it and to admins, so only they
    get a "Verify with Google" action; everyone else sees the plain message. An Orb refusal
    (`antigravityOrbRefusal?`) never matches `isAntigravityVerificationError`. -/
def antigravityVerifyAction? (backend message : String) (acct? : Option String) : Option JVal := do
  guard (backend == "antigravity" && OrbBin.ClaudeControl.isAntigravityVerificationError message)
  let id ← acct?.map (·.trimAscii.toString) |>.filter (fun s => !s.isEmpty && !s.contains '@')
  pure (.obj #[("kind", .str "verify_account"), ("provider_type", .str "antigravity"), ("provider_id", .str id)])

/-- The `error` event payload of a failed turn: its message, plus `code` and `account_action`
    when the account needs its owner's verification (`antigravityVerifyAction?`). -/
def turnErrorPayload (backend message : String) (acct? : Option String) : JVal :=
  if backend == "pi" && message == OrbBin.ClaudeControl.piOutputLimitError then
    .obj #[("message", .str message), ("code", .str "pi_output_limit")]
  else
    match antigravityVerifyAction? backend message acct? with
    | some action => .obj #[("message", .str message), ("code", .str "antigravity_verification_required"),
        ("account_action", action)]
    | none => .obj #[("message", .str message)]

/-- The exit code of a node's bare exit error (`command exited with code 1`; `Some(1)` from nodes
    before 2026-12) and the detail the node added after `: `, if any. -/
def parseNodeExitError? (err : String) : Option (Int × String) := do
  let e := err.trimAscii.toString
  let pre := "command exited with "
  guard (e.startsWith pre)
  let rest := (e.drop pre.length).toString
  let (codeTok, detail) := match rest.splitOn ": " with
    | c :: ds@(_ :: _) => (c, ": ".intercalate ds)
    | _ => (rest, "")
  let code ← (((codeTok.replace "Some(" "").replace ")" "").replace "code " "").trimAscii.toString.toInt?
  pure (code, detail.trimAscii.toString)

/-- Only the worker's terminal restart receipt qualifies. A log message or
    an unreachable worker cannot authorize another execution. -/
def workerRestartReceipt (state : String) (receipt : JVal) : Bool :=
  state == "lost" && receipt.fieldStr? "error" == some "node restarted while the job was in flight"

/-- Trust the process receipt, never a tool status inside the log. Old nodes can
    supply only the bare exit error. An explicit code wins over an older error. -/
def codexCrashReceipt (backend state : String) (receipt : JVal) : Bool :=
  state == "failed" && OrbBin.ClaudeControl.isCodexCrash backend
    ((receipt.fieldInt? "exit_code").orElse fun _ =>
      ((receipt.fieldStr? "error").bind parseNodeExitError?).map Prod.fst)

/-- The error a failed node job shows: a node's bare exit error becomes "pi exited with code 1"
    with what the harness last printed (`logErrorTail` of the job's log tail, scrubbed), or the
    node's own detail (scrubbed); any other node error is kept as it is. A harness killed by
    SIGKILL never ended its turn, so 137 carries a typed code that turn settlement can retry.
    Codex process deaths keep their own review policy. -/
def remoteExitError (backend nodeErr logTail : String) : String :=
  match parseNodeExitError? nodeErr with
  | none => nodeErr
  | some (code, detail) =>
    if OrbBin.ClaudeControl.isCodexCrash backend (some code) then OrbBin.ClaudeControl.codexCrashMessage
    else
      let tail := if detail.isEmpty then OrbBin.ClaudeControl.logErrorTail logTail
        else OrbBin.Redact.stderrTail detail 400
      let text := OrbBin.ClaudeControl.exitErrorText backend code tail
      if code != 137 || backend == "codex" then text
      else if detail == Orb.ErrorCode.cgroupOomDetail then
        s!"{Orb.ErrorCode.tag "harness_out_of_memory"} {text}"
      else s!"{Orb.ErrorCode.tag "harness_exited"} {text}"

/-- Only protocol events are assistant output for native agy. Its raw log can contain an
    interactive login URL or a partial JSON line when bounded by the node's tail limit. -/
private def missionLogTail (backend raw : String) : String :=
  if backend == "antigravity" then (OrbBin.ClaudeControl.antigravityAccountError? raw).getD ""
  else raw.trimAscii.toString

/-- Remote job log poll interval: short while the previous tick read output (a reply is
    streaming), the historical 350 ms otherwise. Each tick is two small node requests. -/
def remoteLogPollMs (streaming : Bool) : UInt32 := if streaming then 100 else 350

private def splitCompleteLines (buf : String) : Array String × String := Id.run do
  let parts := buf.splitOn "\n"
  if parts.length ≤ 1 then
    return (#[], buf)
  let complete := (parts.take (parts.length - 1)).toArray.map fun l =>
    if l.endsWith "\r" then (l.dropEnd 1).toString else l
  let rem := parts.getLast!
  return (complete, rem)

/-- The parser state and log cursor must survive together. A legacy offset
    alone cannot establish that the text belongs to this job and generation. -/
private def answerCheckpoint (mid job : String) (gen : UInt64) (offset : Nat)
    (acc : RemoteStreamAcc) : String :=
  renderCompact (.obj #[("mission", .str mid), ("job", .str job),
    ("generation", .str (toString gen)), ("offset", .str (toString offset)),
    ("text", .str acc.text), ("partial", .bool acc.sawPartialDeltas),
    ("plan_lookups", (acc.planLookups?.map JVal.nat).getD .null),
    ("tool", .bool acc.sawTool), ("last_id", .str (acc.lastMessageId?.getD "")),
    ("activity", .bool acc.sawActivity), ("session", (acc.sessionId?.map JVal.str).getD .null),
    ("error", (acc.lastError?.map JVal.str).getD .null), ("model", (acc.model?.map JVal.str).getD .null),
    ("input", (acc.inputTokens?.map fun n => JVal.nat n.toNat).getD .null),
    ("output", (acc.outputTokens?.map fun n => JVal.nat n.toNat).getD .null),
    ("cached", (acc.cacheReadTokens?.map fun n => JVal.nat n.toNat).getD .null),
    ("background", .nat acc.backgroundTasks), ("turn_ended", .bool acc.turnEnded),
    ("thought", .str acc.thought), ("thought_id", .str acc.thoughtId)])

private def restoreAnswerCheckpoint? (mid job : String) (gen : UInt64) (offset : Nat)
    (raw : String) : Option RemoteStreamAcc := do
  let receipt ← (OrbBin.Json.parse raw).toOption
  guard (receipt.fieldStr? "mission" == some mid && receipt.fieldStr? "job" == some job &&
    receipt.fieldStr? "generation" == some (toString gen) && receipt.fieldStr? "offset" == some (toString offset))
  let text ← receipt.fieldStr? "text"
  let sawPartialDeltas ← receipt.fieldBool? "partial"
  let sawTool ← receipt.fieldBool? "tool"
  let lastId ← receipt.fieldStr? "last_id"
  return { text, sawPartialDeltas, sawTool,
           planLookups? := if sawTool then receipt.fieldNat? "plan_lookups" else some 0,
           sawActivity := (receipt.fieldBool? "activity").getD (sawTool || !text.isEmpty),
           sessionId? := receipt.fieldStr? "session", lastError? := receipt.fieldStr? "error",
           model? := receipt.fieldStr? "model", inputTokens? := (receipt.fieldNat? "input").map Nat.toUInt64,
           outputTokens? := (receipt.fieldNat? "output").map Nat.toUInt64,
           cacheReadTokens? := (receipt.fieldNat? "cached").map Nat.toUInt64,
           backgroundTasks := (receipt.fieldNat? "background").getD 0,
           turnEnded := (receipt.fieldBool? "turn_ended").getD false,
           thought := (receipt.fieldStr? "thought").getD "", thoughtId := (receipt.fieldStr? "thought_id").getD "",
           thoughtUnsaved := (receipt.fieldStr? "thought").any (!·.isEmpty),
           lastMessageId? := if lastId.isEmpty then none else some lastId }

/-- Checkpoint only complete records, so recovery rereads any unfinished record.
    Only a verified terminal EOF can close a final record without a newline. -/
private def consumeRemoteLogPage (store : CoreStore) (broadcastHub? : Option BroadcastHub)
    (backend missionId jobId : String) (goalJobId? : Option String) (acc : RemoteStreamAcc)
    (remainder chunk : String) (nextOffset : Nat) (terminalEof : Bool)
    (generation : UInt64) (intact : Bool) : IO (RemoteStreamAcc × String) := do
  -- The read that confirms the end of the log is usually empty. It still closes an open thought.
  if chunk.isEmpty && (!terminalEof || (remainder.isEmpty && acc.thoughtId.isEmpty)) then return (acc, remainder)
  let (lines, tail) := splitCompleteLines (remainder ++ chunk)
  let mut next := acc
  for line in lines do
    next ← ingestRemoteHarnessLine store broadcastHub? backend missionId line goalJobId? next
  if terminalEof && !tail.trimAscii.toString.isEmpty then
    next ← ingestRemoteHarnessLine store broadcastHub? backend missionId tail goalJobId? next
  -- Streaming reads arrive ten times a second. Twice is enough for a thought that is still growing.
  if terminalEof || next.thoughtSavedMs + 500 ≤ (← IO.monoMsNow) then
    next ← saveThought store broadcastHub? missionId next terminalEof
  let tail := if terminalEof then "" else tail
  if !lines.isEmpty || terminalEof then
    let published := nextOffset - tail.utf8ByteSize
    let checkpoint := if intact then answerCheckpoint missionId jobId generation published next else ""
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO remote_log_offsets(job_id,published_offset,updated_at,terminal_code,answer_checkpoint) " ++
       "VALUES(?1,CAST(?2 AS INTEGER),?3,?4,?5) ON CONFLICT(job_id) DO UPDATE SET " ++
       "published_offset=excluded.published_offset,updated_at=excluded.updated_at," ++
       "terminal_code=excluded.terminal_code,answer_checkpoint=excluded.answer_checkpoint;")
      #[jobId, s!"{published}", formatEpochIso8601Utc (← nowEpoch),
        if backend == "pi" && next.lastError? == some OrbBin.ClaudeControl.piOutputLimitError then "pi_output_limit" else "",
        checkpoint]
  return (next, tail)

/-- Run harness output through the parser one log page at a time, as a remote turn does. `restart`
    restores the parser from its stored checkpoint before each page, as a Core restart does.
    Returns whether the turn ended with background jobs still running. -/
def replayHarnessPages (store : CoreStore) (backend missionId jobId : String) (pages : Array String)
    (restart : Bool := false) (closed : Bool := true) : IO Bool := do
  let mut acc : RemoteStreamAcc := {}
  let mut rest := ""
  let mut offset := 0
  for page in pages do
    offset := offset + page.utf8ByteSize
    let (next, tail) ← consumeRemoteLogPage store none backend missionId jobId none acc rest page offset false 1 true
    acc := next
    rest := tail
    if restart && rest.isEmpty then
      let .ok rows ← execParamQuery store.missionsDb
          "SELECT answer_checkpoint FROM remote_log_offsets WHERE job_id=?1;" #[jobId]
        | throw (IO.userError "checkpoint read failed")
      let some restored := restoreAnswerCheckpoint? missionId jobId 1 offset (cell (rows[1]?.getD #[]) 0)
        | throw (IO.userError "checkpoint did not restore")
      acc := restored
  if closed then
    acc := (← consumeRemoteLogPage store none backend missionId jobId none acc rest "" offset true 1 true).1
  return awaitingBackground acc

private def validRemoteLogWindow (offset next len : Nat) (chunk : String) : Bool :=
  offset ≤ next && next ≤ len && ((offset == next) == chunk.isEmpty)

private def canCheckpointRemotePage (offset next : Nat) (chunk : String) : Bool :=
  -- Historical nodes can decode malformed bytes lossily. The cursor is still
  -- unambiguous at the end of a record, or when no record closed on this page.
  !chunk.contains '\n' || chunk.endsWith "\n" || next == offset + chunk.utf8ByteSize

/-! ## Category C2 Proved Effect-Fencing Helpers (`Orb.LifecycleEffectFence`) -/

private def readMissionCancelFenceRowUnlocked
    (db : SqliteDb) (missionId : String) : IO (Except String (Option (String × Nat × String))) := do
  let res ← execParamQueryUnlocked db
    ("SELECT COALESCE(m.status,''), COALESCE(m.run_generation,1), " ++
     liveRemoteJobSql ++ " " ++
     "FROM missions m WHERE m.id=?1 LIMIT 1;")
    #[missionId]
  match res with
  | .error e => return .error e
  | .ok rows =>
    if rows.size ≤ 1 then return .ok none
    return .ok (some ((cell rows[1]! 0).trimAscii.toString, cellNat rows[1]! 1, (cell rows[1]! 2).trimAscii.toString))

/-- The durable submission writes null for a native job and a digest for
    a proxied one. No evidence (legacy or unreadable intent) is neither:
    continue monitoring but do not add an unauditable second usage row. -/
private def savedPollerProxyRef? (intent : JVal) : Option String :=
  match intent.field? "proxy_token_sha256" with
  | some .null => some ""
  | some (.str digest) =>
    if digest.length == 64 && digest.toList.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')) then
      some ("sha256:" ++ digest)
    else none
  | _ => none

/-- Read any checkpointed direct-billed token counters for `(missionId, cancelJobId, cancelGen)`
    before `closeRemoteRunUnlocked` clears `answer_checkpoint`, returning an unlocked charge
    action to run inside the same transaction once the run and mission transition settle. -/
private def prepareCheckpointedCancelUsageUnlocked
    (store : CoreStore) (missionId cancelJobId : String) (cancelGen usageEpoch : UInt64) :
    IO (Except String (IO (Except String Unit))) := do
  if cancelJobId.isEmpty then return .ok (pure (.ok ()))
  let .ok rows ← execParamQueryUnlocked store.missionsDb
      ("SELECT COALESCE((SELECT published_offset FROM remote_log_offsets WHERE job_id=?2),0)," ++
       "COALESCE((SELECT answer_checkpoint FROM remote_log_offsets WHERE job_id=?2),'')," ++
       "COALESCE((SELECT payload_json FROM remote_node_jobs WHERE job_id=?2 AND mission_id=?1),'')," ++
       "COALESCE(m.backend,''),COALESCE(m.model_override,''),COALESCE(m.parent_mission_id,''),COALESCE(m.owner_user_id,'') " ++
       "FROM missions m WHERE m.id=?1 LIMIT 1;")
      #[missionId, cancelJobId] | return .error "cancel_checkpoint_usage_read_failed"
  if rows.size ≤ 1 then return .ok (pure (.ok ()))
  let row := rows[1]!
  let offset := cellNat row 0
  let rawCp := cell row 1
  let rawPayload := cell row 2
  let backend := (cell row 3).trimAscii.toString
  let modelOverride := (cell row 4).trimAscii.toString
  let parentMid := (cell row 5).trimAscii.toString
  let ownerUid := (cell row 6).trimAscii.toString
  unless ((OrbBin.Json.parse rawPayload).toOption.bind savedPollerProxyRef?) == some "" do
    return .ok (pure (.ok ()))
  let some cpAcc := restoreAnswerCheckpoint? missionId cancelJobId cancelGen offset rawCp
    | return .ok (pure (.ok ()))
  let bLow := backend.toLower
  -- Match live poller rule: never commit cumulative agy counters from a partial page lacking session identity.
  if ["agy", "antigravity"].contains bLow && (cpAcc.sessionId?.getD "").isEmpty then
    return .ok (pure (.ok ()))
  let inp := (cpAcc.inputTokens?.getD 0).toNat
  let outp := (cpAcc.outputTokens?.getD 0).toNat
  let cached := (cpAcc.cacheReadTokens?.getD 0).toNat
  if inp + outp + cached == 0 then return .ok (pure (.ok ()))
  let normHarness := if bLow == "claude" then "claudecode" else bLow
  let effModel :=
    (cpAcc.model?.orElse fun _ => if modelOverride.isEmpty then none else some modelOverride).getD ""
  return .ok do
    recordRemoteNativeUsageUnlocked store cancelJobId cancelGen true usageEpoch normHarness effModel
      missionId parentMid modelOverride inp outp cached
      (ownerUserId := ownerUid) (conversationId := cpAcc.sessionId?.getD "")

private def clearCommittedRemotePlanObligation (store : CoreStore) (mid jid : String) : IO Unit := do
  if mid.isEmpty || jid.isEmpty then return
  discard <| execParamQuery store.missionsDb
    ("UPDATE remote_node_jobs SET payload_json=json_remove(payload_json," ++
     "'$.pending_plan_settlement','$.pending_plan_error','$.pending_plan_at') " ++
     "WHERE mission_id=?1 AND job_id=?2 AND json_valid(payload_json);")
    #[mid, jid]

/-- Apply a remote-cancel status transition onto `missions` only if
    `Orb.LifecycleEffectFence.admitLateRemoteCancel` admits it inside an immediate
    SQLite transaction (#2176). Prevents late remote cancels from overwriting
    settled/terminal turns, newer generations, or mismatched job IDs. -/
def applyLateRemoteCancelFence
    (store : CoreStore)
    (broadcastHub? : Option BroadcastHub)
    (missionId cancelJobId nextStatus reason finalText nowIso : String)
    (cancelGen : Nat) (recordUsage : IO (Except String Unit) := pure (.ok ()))
    (planFailure? : Option (String × Nat) := none)
    (recoverCheckpointedUsage : Bool := true) : IO (Except String Bool) := do
  let nowSec ← nowEpoch
  let usageEpoch := (parseIso8601EpochU64? nowIso).getD nowSec
  let prepare : IO (Except String (Option String × Option String)) := do
    let row? ← match ← readMissionCancelFenceRowUnlocked store.missionsDb missionId with
      | .ok r => pure r
      | .error e => return .error e
    let some (curStatus, curGen, curJobId) := row? | return .ok (none, none)
    unless Orb.LifecycleEffectFence.admitLateRemoteCancel curStatus curGen cancelGen curJobId cancelJobId do
      return .ok (none, none)
    let .ok cause ← execParamQueryUnlocked store.missionsDb
        ("SELECT CASE WHEN json_valid(payload_json) THEN json_extract(payload_json,'$.core_stop_source') END " ++
         "FROM remote_node_jobs WHERE mission_id=?1 AND job_id=?2;")
        #[missionId, cancelJobId] | return .error "remote_stop_cause_failed"
    let source := if cause.size > 1 then cell cause[1]! 0 else ""
    let nextStatus := if source == "watchdog" then "failed" else if source == "mcp" then "cancelled" else nextStatus
    let reason := if source == "watchdog" then "harness_no_output" else if source == "mcp" then "cancelled" else reason
    let recoverCpUsage ←
      if recoverCheckpointedUsage then
        match ← prepareCheckpointedCancelUsageUnlocked store missionId cancelJobId cancelGen.toUInt64 usageEpoch with
        | .ok act => pure act
        | .error e => return .error e
      else
        pure (pure (.ok ()))
    let .ok updated ← execParamQueryUnlocked store.missionsDb
      ("UPDATE missions SET status=?2, terminal_reason=?3, state_revision=state_revision+1, updated_at=?4, placement_job_id=?6 " ++
       "WHERE id=?1 AND run_generation=CAST(?5 AS INTEGER) AND status IN ('active','pending','waiting_background') RETURNING id;")
      #[missionId, nextStatus, reason, nowIso, s!"{cancelGen}", cancelJobId]
      | return .error "late_cancel_mission_write_failed"
    if updated.size ≤ 1 then return .ok (none, none)
    if source == "mcp" then
      if let .error e ← revokeContinuationsUnlocked store missionId nowIso true then return .error e
    if let .error e ← closeRemoteRunUnlocked store missionId cancelJobId cancelGen.toUInt64 reason nowIso true then
      return .error e
    if let .error e ← recoverCpUsage then return .error e
    if let .error e ← recordUsage then return .error e
    if !cancelJobId.isEmpty then
      let (planMode, planErr, planAt) :=
        match reason, planFailure? with
        | "provider_error", some (err, failNow) => ("provider_error", err, toString failNow)
        | _, _ => ("abandon", "", "0")
      if let .error _ ← execParamQueryUnlocked store.missionsDb
          ("UPDATE remote_node_jobs SET payload_json=json_set(" ++
           "CASE WHEN json_valid(payload_json) THEN payload_json ELSE '{}' END," ++
           "'$.pending_plan_settlement',?3,'$.pending_plan_error',?4,'$.pending_plan_at',CAST(?5 AS INTEGER)) " ++
           "WHERE mission_id=?1 AND job_id=?2;")
          #[missionId, cancelJobId, planMode, planErr, planAt] then
        return .error "late_cancel_plan_obligation_write_failed"
    -- Watchdog failures and provider interruptions also pass through this fence.
    -- Partial output on a cancelled turn is never an authoritative final answer.
    let outcome := if nextStatus == "cancelled" then "cancelled"
      else if nextStatus == "failed" then "failed" else "incomplete"
    let metadata := JVal.obj #[("answer_generation", .str (toString cancelGen)),
      ("answer_job", .str cancelJobId), ("answer_outcome", .str outcome)]
    let fields : Array (String × JVal) := #[("status", .str nextStatus), ("reason", .str reason), ("metadata", metadata)]
    let fields := if finalText.isEmpty then fields else fields.push ("content", .str finalText)
    return .ok (some (renderCompact (.obj fields)), some reason)
  match ← appendPreparedMissionStatus store missionId nowIso prepare with
  | .error e => return .error e
  | .ok (_, _, none) =>
    if !cancelJobId.isEmpty then
      -- A skipped notice rolls its transaction back. Close the observed
      -- cancelled run separately, without touching the current mission.
      if let .error e ← retireSupersededRemoteTurn store missionId cancelJobId cancelGen.toUInt64 reason nowIso then
        return .error e
    return .ok false
  | .ok (seq, payload, some committedReason) =>
    -- The committed cause wins over a stale error in the poller's log tail.
    -- Only a provider interruption may change a sign-in's eligibility.
    if !cancelJobId.isEmpty then
      match committedReason, planFailure? with
      | "provider_error", some (err, now) =>
        discard <| OrbCore.GoogleAiPlanAccounts.finish store.rootDir missionId (some err) now (jobId := cancelJobId)
      | _, _ => OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir missionId cancelJobId
      clearCommittedRemotePlanObligation store missionId cancelJobId
    if !(← isBroadcastHubBridged broadcastHub?) then
      publishControlEvent broadcastHub? "mission_status_changed" payload (some missionId) (some seq)
    return .ok true

/-- Proved-gate-backed archive fence for remote missions (caller already holds `store.missionsDb`
    write lock, e.g. as the `fenceArchiveFor` callback of `setMissionStatusFromClientCascade`).
    Calls `Orb.LifecycleEffectFence.admitArchiveFence` over durable mission status, live children,
    unreaped `cancel_requested` stops (837f5a988), and `submitting`/`uncertain`/claimed pending
    turns (f7bec9812). `skipForks` leaves conversation forks out of the walk, as a transfer-archive
    does (`archiveTreeForkFilterSql`).
    Returns the missions that block (empty when the gate admits): the members of the tree whose
    own status, run, job, stop or claimed turn feeds a refusing input, so a refusal names the
    descendant that actually holds a live job rather than the mission being archived
    (`docs/specs/harness-transfer-archive.md`, T5). `missionId` itself appears only when
    its status refuses or it owns one of those rows, or when a read failed and nothing else
    can be named. -/
def remoteArchiveFenceBlockersUnlocked
    (store : CoreStore) (missionId : String) (skipForks : Bool := false) : IO (Array String) := do
  let isMissingSchemaErr (e : String) : Bool :=
    let low := e.toLower
    (low.splitOn "no such table").length > 1 || (low.splitOn "no such column").length > 1
  let self := #[missionId]
  let .ok mRows ← execParamQueryUnlocked store.missionsDb
      "SELECT COALESCE(status,'') FROM missions WHERE id=?1 LIMIT 1;" #[missionId]
    | return self
  if mRows.size ≤ 1 then return self
  let curStatus := (cell mRows[1]! 0).trimAscii.toString
  let treeCte :=
    "WITH RECURSIVE tree(id,superseded_by) AS (" ++
    "SELECT id, COALESCE(superseded_by_mission_id,'') FROM missions WHERE id=?1 " ++
    "UNION ALL SELECT m.id, COALESCE(m.superseded_by_mission_id,'') FROM missions m JOIN tree t ON m.parent_mission_id=t.id" ++
    archiveTreeForkFilterSql skipForks ++ ") "
  -- Keep tree outermost. Otherwise SQLite may scan every mission/run/job/queue
  -- index in GROUP BY order under the writer lock even for a single leaf.
  -- Each query yields `(mission_id, count...)` per member; a failed read counts as blocking.
  let perMember (rows : Array (Array String)) (col : Nat) : Array (String × Nat) :=
    (rows.extract 1 rows.size).map (fun r => (cell r 0, cellNat r col))
  let .ok runRows ← execParamQueryUnlocked store.missionsDb
      (treeCte ++ "SELECT r.mission_id, COUNT(*) FROM tree t CROSS JOIN mission_runs r ON r.mission_id=t.id " ++
       "WHERE r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ " GROUP BY r.mission_id;")
      #[missionId]
    | return self
  let .ok childRows ← execParamQueryUnlocked store.missionsDb
      (treeCte ++ "SELECT m.id, COUNT(*) FROM tree t CROSS JOIN missions m ON m.id=t.id " ++
       "WHERE m.id<>?1 AND m.status IN ('active','pending','waiting_background') GROUP BY m.id;")
      #[missionId]
    | return self
  let jobRows ← match ← execParamQueryUnlocked store.missionsDb
      (treeCte ++
       "SELECT j.mission_id, " ++
       "COALESCE(SUM(CASE WHEN j.state NOT IN " ++ Orb.States.JobState.notStoppableSql ++ " THEN 1 ELSE 0 END), 0), " ++
       "COALESCE(SUM(CASE WHEN j.state='cancel_requested' THEN 1 ELSE 0 END), 0), " ++
       "COALESCE(SUM(CASE WHEN j.state IN " ++ Orb.States.JobState.unconfirmedSql ++ " THEN 1 ELSE 0 END), 0) " ++
       "FROM tree t CROSS JOIN remote_node_jobs j ON j.mission_id=t.id GROUP BY j.mission_id;")
      #[missionId] with
    | .ok rows => pure rows
    | .error e => if isMissingSchemaErr e then pure #[] else return self
  let queueRows ← match ← execParamQueryUnlocked store.missionsDb
      (treeCte ++ "SELECT q.mission_id, COUNT(*) FROM tree t CROSS JOIN remote_message_queue q ON q.mission_id=t.id " ++
       "WHERE COALESCE(q.phase,0)=1 GROUP BY q.mission_id;")
      #[missionId] with
    | .ok rows => pure rows
    | .error e => if isMissingSchemaErr e then pure #[] else return self
  let runs := perMember runRows 1
  let liveDescs := perMember childRows 1
  let liveJobs := perMember jobRows 1
  let stops := perMember jobRows 2
  let submits := perMember jobRows 3
  let claimed := perMember queueRows 1
  let total (xs : Array (String × Nat)) : Nat := xs.foldl (fun acc x => acc + x.2) 0
  let liveChildrenCount := total runs + total liveDescs + total liveJobs
  let pendingTurnAccepted := total submits > 0 || total claimed > 0
  if Orb.LifecycleEffectFence.admitArchiveFence curStatus liveChildrenCount (total stops) pendingTurnAccepted then
    return #[]
  let mut blockers : Array String :=
    if Orb.LifecycleEffectFence.admitArchiveFence curStatus 0 0 false then #[] else self
  for xs in #[runs, liveDescs, liveJobs, stops, submits, claimed] do
    for (id, n) in xs do
      if n > 0 && !id.isEmpty && !blockers.contains id then blockers := blockers.push id
  return if blockers.isEmpty then self else blockers

/-- `remoteArchiveFenceBlockersUnlocked` as a yes/no admission. -/
def checkRemoteArchiveFenceUnlocked
    (store : CoreStore) (missionId : String) (skipForks : Bool := false) : IO Bool := do
  return (← remoteArchiveFenceBlockersUnlocked store missionId skipForks).isEmpty

/-- Standalone (mutex-acquiring) wrapper around `checkRemoteArchiveFenceUnlocked`. -/
def checkRemoteArchiveFence (store : CoreStore) (missionId : String) : IO Bool := do
  match ← withImmediateTx store.missionsDb (return .ok (← checkRemoteArchiveFenceUnlocked store missionId)) with
  | .ok ok => return ok
  | .error _ => return false

/-- Archive a remote mission and its stopped descendants only when `admitArchiveFence`
    allows every mission in the cascade. -/
def archiveRemoteMissionFenced
    (store : CoreStore) (missionId updatedAt : String) : IO (Except String (Array String)) :=
  setMissionStatusFromClientCascade store missionId "acknowledged" updatedAt
    (fun id => remoteArchiveFenceBlockersUnlocked store id)

/-! ## Remote Job Cancellation, Submission, Polling & Queued Follow-Up Drain -/

/-- Use the same ownership rule as settlement, ignoring unrelated job history. -/
def observeStopTarget (store : CoreStore) (mid : String) : IO (Except String (Nat × String)) := do
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT m.run_generation," ++ liveRemoteJobSql ++ " FROM missions m WHERE m.id=?1;") #[mid]
    | return .error "remote_stop_read_failed"
  if rows.size != 2 then return .error "missing_stop_target"
  return .ok (cellNat rows[1]! 0, cell rows[1]! 1)

/-- Reserve only the observed job, never the latest job by mission. The watchdog
    records its cause with the intent so retries and restarts keep the diagnosis.
    An existing user stop takes precedence over a later timeout. -/
def claimOwnedRemoteStop (store : CoreStore) (mid job : String) (gen : Nat)
    (nowIso : String) (timeout : Bool) : IO (Except String String) :=
  withImmediateTx store.missionsDb do
    let .ok rows ← execParamQueryUnlocked store.missionsDb
        ("UPDATE remote_node_jobs SET state='cancel_requested', updated_at=?4, " ++
         "payload_json=json_set(COALESCE(NULLIF(trim(payload_json),''),'{}'),'$.core_stop_source',?5) " ++
         "WHERE mission_id=?1 AND job_id=?2 AND node_id<>'' AND job_id<>'' " ++
         "AND CASE WHEN COALESCE(trim(payload_json),'')='' THEN 1 WHEN json_valid(payload_json) THEN json_type(payload_json)='object' ELSE 0 END " ++
         "AND (state IN " ++ Orb.States.JobState.executingOrUnreachableSql ++ " OR (?5='mcp' AND state='cancel_requested')) " ++
         "AND EXISTS (SELECT 1 FROM missions m WHERE m.id=?1 AND m.run_generation=CAST(?3 AS INTEGER) " ++
         "AND (m.status IN ('active','pending','waiting_background') OR (?5='mcp' AND m.status IN ('cancelled','interrupted','awaiting_user'))) " ++
         "AND " ++ liveRemoteJobSql ++ "=?2) RETURNING node_id;")
        #[mid, job, toString gen, nowIso, if timeout then "watchdog" else "mcp"]
      | return .error "remote_stop_claim_failed"
    if rows.size != 2 then return .error "remote_stop_fenced"
    return .ok (cell rows[1]! 0)

/-- A request acknowledgement alone is not proof that the child stopped. -/
private def terminalStopReceipt? (st : Nat) (body job : String) (jv? : Option JVal) : Option String := do
  guard (st == 404 || jv?.bind (·.fieldStr? "job_id") == some job)
  match classifyOrbNodeCancelReply st body job jv? with
  | .confirmedCancelled =>
    guard (st == 404 || jv?.bind (·.fieldStr? "state") == some "cancelled")
    return "cancelled"
  | .alreadyTerminal term => return term
  | .notConfirmed => none

/-- Deliver a durable, exact stop. Only an observed receipt may retire the intent.
    A network failure leaves the row available for the next poll or restart. -/
def deliverRemoteStop (store : CoreStore) (mc? : Option ManagedComputeStore)
    (hub? : Option RelayHub) (mid job node reason ts : String) : IO (Option String) := do
  let .ok pending ← execParamQuery store.missionsDb
      "SELECT 1 FROM remote_node_jobs WHERE mission_id=?1 AND job_id=?2 AND node_id=?3 AND state='cancel_requested';"
      #[mid, job, node] | return none
  if pending.size != 2 then return none
  let hdrs := #[("x-sandboxed-cancel-actor", "core"), ("x-sandboxed-cancel-reason", reason)]
  let .ok (st, body, jv?, _, _) ← callRemoteNodeHttpOpt hub? mc? node "POST"
      s!"/jobs/{job}/cancel" (some (.obj #[])) hdrs 8000 | return none
  let some outcome := terminalStopReceipt? st body job jv? | return none
  let .ok rows ← execParamQuery store.missionsDb
      ("UPDATE remote_node_jobs SET state=?4, updated_at=?5 " ++
       "WHERE mission_id=?1 AND job_id=?2 AND node_id=?3 AND state IN ('cancel_requested',?4) RETURNING job_id;")
      #[mid, job, node, outcome, ts] | return none
  if rows.size != 2 then return none
  discard <| execParamQuery store.projectsDb
    ("UPDATE remote_jobs SET state=?3, heartbeat_at=?4, finished_at=COALESCE(finished_at,?4), updated_at=?4 " ++
     "WHERE mission_id=?1 AND job_id=?2 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
    #[mid, job, outcome, ts]
  return some outcome

/-- Send `POST /jobs/:id/cancel` to the remote `OrbNode` for any live remote job on `missionId`. -/
def cancelActiveRemoteJobForMission
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (missionId reason : String)
    (cancelActor : String := "core") : IO Bool := do
  let mut jobId := ""
  let mut nodeId := ""
  if let .ok rRows ← execParamQuery store.missionsDb
      ("SELECT COALESCE(remote_job_id,''), COALESCE(owner_actor_id,''), COALESCE(scope_unit,'') " ++
       "FROM mission_runs WHERE mission_id=?1 ORDER BY generation DESC, rowid DESC LIMIT 1;")
      #[missionId] then
    if rRows.size > 1 then
      let rjid := (cell rRows[1]! 0).trimAscii.toString
      let actor := (cell rRows[1]! 1).trimAscii.toString
      let scope := (cell rRows[1]! 2).trimAscii.toString
      jobId :=
        if !rjid.isEmpty then rjid
        else if actor.startsWith "remote-job:" then (actor.drop 11).trimAscii.toString
        else ""
      if scope.startsWith "remote-node:" then
        nodeId := (scope.drop 12).trimAscii.toString
  if jobId.isEmpty then
    if let .ok mRows ← execParamQuery store.missionsDb
        "SELECT COALESCE(placement_job_id,'') FROM missions WHERE id=?1;" #[missionId] then
      if mRows.size > 1 then
        jobId := (cell mRows[1]! 0).trimAscii.toString
  if jobId.isEmpty then
    if let .ok jRows ← execParamQuery store.missionsDb
         ("SELECT COALESCE(job_id,''), COALESCE(node_id,'') FROM remote_node_jobs WHERE mission_id=?1 " ++
         "AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ " " ++
          "AND NOT (state IN " ++ Orb.States.JobState.unconfirmedSql ++ " AND " ++ fencedSubmissionSql "payload_json" ++ ") " ++
         "ORDER BY updated_at DESC LIMIT 1;")
        #[missionId] then
      if jRows.size > 1 then
        jobId := (cell jRows[1]! 0).trimAscii.toString
        if nodeId.isEmpty then
          nodeId := (cell jRows[1]! 1).trimAscii.toString
  if nodeId.isEmpty then
    if let some rn ← resolveMissionRemoteNode? store mc? missionId then
      nodeId := rn
  let nowIso := formatEpochIso8601Utc (← nowEpoch)
  let markCancelState (jid targetState : String) : IO Unit := do
    if !jid.isEmpty then
      discard <| execParamQuery store.missionsDb
        ("UPDATE remote_node_jobs SET state=?2, updated_at=?3 WHERE job_id=?1 AND mission_id=?4 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
        #[jid, targetState, nowIso, missionId]
      discard <| execParamQuery store.projectsDb
        ("UPDATE remote_jobs SET state=?2, heartbeat_at=?3, " ++
         "finished_at=CASE WHEN ?2='cancelled' THEN COALESCE(finished_at,?3) ELSE finished_at END, updated_at=?3 " ++
         "WHERE job_id=?1 AND mission_id=?4 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
        #[jid, targetState, nowIso, missionId]
    -- Each job requires its own node receipt. Other jobs still receive the
    -- mission-wide stop intent; their pollers confirm them independently.
    if targetState == "cancel_requested" then
      discard <| execParamQuery store.missionsDb
        ("UPDATE remote_node_jobs SET state='cancel_requested', updated_at=?2 WHERE mission_id=?1 " ++
         "AND state NOT IN " ++ Orb.States.JobState.notStoppableSql ++ ";")
        #[missionId, nowIso]
      discard <| execParamQuery store.projectsDb
        ("UPDATE remote_jobs SET state='cancel_requested', updated_at=?2 WHERE mission_id=?1 AND kind='mission' " ++
         "AND state NOT IN " ++ Orb.States.JobState.notStoppableSql ++ ";")
        #[missionId, nowIso]
  if jobId.isEmpty || nodeId.isEmpty then
    markCancelState jobId "cancel_requested"
    return false
  -- Persist durable cancellation intent BEFORE calling the node (`FLT-06`): if the
  -- node is partitioned, the poller and startup reattachment keep retrying `/cancel`
  -- instead of prematurely marking the job cancelled and abandoning execution.
  markCancelState jobId "cancel_requested"
  let effNode ← match ← resolveConcreteRemoteTargetNode mc? nodeId (some (store, missionId)) with
    | .ok n => pure n
    | .error _ => pure nodeId
  let hdrs := #[
    ("x-sandboxed-cancel-actor", if cancelActor.isEmpty then "core" else cancelActor),
    ("x-sandboxed-cancel-reason", if reason.isEmpty then "Mission stopped on Core" else reason)
  ]
  match ← callRemoteNodeHttpOpt relayHub? mc? effNode "POST" s!"/jobs/{jobId}/cancel" (some (.obj #[])) hdrs 10000 with
  | .ok (st, respTxt, jv?, _, _) =>
    match classifyOrbNodeCancelReply st respTxt jobId jv? with
    | .confirmedCancelled =>
      markCancelState jobId "cancelled"
      return true
    | .alreadyTerminal termSt =>
      markCancelState jobId termSt
      return false
    | .notConfirmed =>
      return false
  | .error _ =>
    return false

/-- Operator "Run now" (`POST /api/control/missions/:id/force-slot`): start the mission's current
    remote job, queued behind a full worker pool on its node, in that node's one extra operator
    slot. `Orb.Kernel.slotBypassStep` (`orb_slot_bypass_step`) decides from Core's job ledger: the
    caller is a person (never an agent pass), the job is `queued` and not already forced, and no
    other forced job is live on the node. Core writes the reservation (`$.operator_forced` in the
    job's private payload) before asking the node and withdraws it if the node does not accept;
    the node enforces its own single forced slot as well (`reserveForceJob`).
    Returns the node id, or `(httpStatus, error, message)`. -/
def forceQueuedRemoteJobForMission
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (missionId : String)
    (isAgentCaller : Bool)
    (nowSec : UInt64) : IO (Except (Nat × String × String) String) := do
  ensureDurableJobsTableLocal store
  let nowIso := formatEpochIso8601Utc nowSec
  let reserved ← withImmediateTx (α := Except (Nat × String × String) (String × String × String)) store.missionsDb do
    let query := execParamQueryUnlocked store.missionsDb
    let .ok rows ← query
        ("SELECT COALESCE(job.job_id,''), COALESCE(job.node_id,''), COALESCE(job.state,''), " ++
         s!"CASE WHEN {operatorForcedJobSql "job.payload_json"} THEN 1 ELSE 0 END, COALESCE(m.owner_user_id,'') " ++
         "FROM missions m" ++ missionRemoteJobJoinSql ++ "WHERE m.id=?1;") #[missionId]
      | return .error "force_slot_read_failed"
    if rows.size ≤ 1 then return .ok (.error (404, "mission_not_found", "Mission not found"))
    let jobId := (cell rows[1]! 0).trimAscii.toString
    let nodeId := (cell rows[1]! 1).trimAscii.toString
    let jobState := (cell rows[1]! 2).trimAscii.toString
    let alreadyForced := cellNat rows[1]! 3 == 1
    let ownerUserId := (cell rows[1]! 4).trimAscii.toString
    let waiting := !jobId.isEmpty && !nodeId.isEmpty && jobState == "queued" && !alreadyForced
    let .ok others ← query
        ("SELECT COUNT(*) FROM remote_node_jobs WHERE node_id=?1 AND job_id<>?2 " ++
         "AND state NOT IN " ++ Orb.States.JobState.freesOperatorSlotSql ++ " " ++
         "AND " ++ operatorForcedJobSql ++ ";") #[nodeId, jobId]
      | return .error "force_slot_read_failed"
    let forcedRunning := if others.size > 1 then cellNat others[1]! 0 else 0
    let gate := Orb.Kernel.slotBypassStep 1 (if isAgentCaller then 1 else 0) (if waiting then 1 else 0)
      0 0 forcedRunning.toUInt32 1
    if gate == 513 then
      return .ok (.error (403, "operator_required", "Only a person can start a queued mission in the operator slot"))
    if gate == 514 then
      let msg :=
        if alreadyForced then "This mission was already started in the operator slot"
        else "This mission is not waiting for a worker slot"
      return .ok (.error (409, "not_waiting_for_slot", msg))
    if gate != 258 then
      return .ok (.error (409, "force_slot_busy",
        s!"The operator slot on {nodeId} is already in use; wait for the forced job to finish"))
    let .ok _ ← query
        ("UPDATE remote_node_jobs SET payload_json=json_set(CASE WHEN json_valid(payload_json) THEN payload_json ELSE '{}' END," ++
         "'$.operator_forced',1), updated_at=?2 WHERE job_id=?1;") #[jobId, nowIso]
      | return .error "force_slot_write_failed"
    return .ok (.ok (jobId, nodeId, ownerUserId))
  let (jobId, nodeId, ownerUserId) ← match reserved with
    | .error e => return .error (500, "force_slot_failed", e)
    | .ok (.error refusal) => return .error refusal
    | .ok (.ok r) => pure r
  let release (status : Nat) (code msg : String) : IO (Except (Nat × String × String) String) := do
    discard <| execParamQuery store.missionsDb
      "UPDATE remote_node_jobs SET payload_json=json_remove(payload_json,'$.operator_forced') WHERE job_id=?1 AND json_valid(payload_json);"
      #[jobId]
    return .error (status, code, msg)
  -- The node verifies a `job:force` lease bound to this mission and job, signed with its own secret.
  let (_, staticNodes) ← loadStaticRemoteNodes
  let auth? ← do
    if let some sn := staticNodes.find? (fun n => n.id == nodeId) then
      pure ((← resolveStaticNodeToken? sn).map fun tok => (sn.id, tok))
    else match mc? with
      | none => pure none
      | some mc =>
        match ← resolveManagedMachineId? mc nodeId with
        | none => pure none
        | some machineId => getManagedNodeAuth? mc machineId
  let some (leaseNodeId, nodeSecret) := auth?
    | release 409 "node_unavailable" s!"Remote node {nodeId} is no longer registered in Core"
  let owner? ← if ownerUserId.isEmpty then pure none else getUserById? store ownerUserId
  let callerRole := match owner? with
    | some u => if u.role == "member" then "member" else "admin"
    | none => "admin"
  let unixUser? := owner?.bind fun u => (u.unixUsername?.map (·.trimAscii.toString)).filter (!·.isEmpty)
  let leaseTok := signRemoteNodeLeaseToken nodeSecret missionId leaseNodeId "job:force" (nowSec + 300)
    (some jobId) ownerUserId callerRole unixUser?
  let body : JVal := .obj #[("mission_id", .str missionId), ("lease_token", .str leaseTok)]
  match ← callRemoteNodeHttpOpt relayHub? mc? nodeId "POST" s!"/jobs/{jobId}/force" (some body) #[] 10000 with
  | .error e => release 502 "node_unreachable" s!"Could not reach {nodeId}: {e}"
  | .ok (status, respTxt, _, _, _) =>
    if 200 ≤ status && status < 300 then
      return .ok nodeId
    if status == 409 && (respTxt.splitOn "slot").length > 1 then
      release 409 "force_slot_busy" s!"The operator slot on {nodeId} is already in use; wait for the forced job to finish"
    else if status == 409 || status == 404 then
      release 409 "not_waiting_for_slot" s!"The job is no longer queued on {nodeId}"
    else
      release 502 "node_rejected" s!"{nodeId} refused to start the job (HTTP {status})"

def claimNextQueuedFollowup?
    (store : CoreStore)
    (missionId : String)
    (runGen : UInt64)
    (nowIso : String) : IO (Option (String × String × String)) := do
  let qRows ← execParamQuery store.missionsDb
    ("SELECT user_id, message_id, COALESCE(payload,'') FROM remote_message_queue " ++
     "WHERE mission_id=?1 AND state='waiting' AND COALESCE(phase,0)=0 " ++
     "AND (NOT json_valid(payload) OR json_extract(payload,'$.job_id') IS NULL) " ++
     "ORDER BY sequence ASC, rowid ASC LIMIT 1;")
    #[missionId]
  let .ok rs := qRows | return none
  if rs.size ≤ 1 then return none
  let uid := cell rs[1]! 0
  let msgId := cell rs[1]! 1
  let rawPl := cell rs[1]! 2
  let claimRes ← stepQueueItem store uid msgId 0 s!"{runGen}" s!"{store.bootEpoch}" "1" nowIso
  match claimRes with
  | .ok (.ok item) =>
    if !item.content.trimAscii.toString.isEmpty then
      return some (uid, msgId, item.content)
    match OrbBin.Json.parse rawPl with
    | .ok jv =>
      let c := ((jv.field? "message").bind (·.fieldStr? "content")).orElse (fun _ => jv.fieldStr? "content") |>.getD ""
      if c.trimAscii.toString.isEmpty then
        discard <| stepQueueItem store uid msgId 1 s!"{runGen}" s!"{store.bootEpoch}" "1" nowIso
        return none
      return some (uid, msgId, c)
    | .error _ =>
      discard <| stepQueueItem store uid msgId 1 s!"{runGen}" s!"{store.bootEpoch}" "1" nowIso
      return none
  | _ => return none

/-- Settle any durable post-commit plan-account obligation left behind by a crash:
    1. A committed cancellation/interruption receipt (`pending_plan_settlement` in
       `remote_node_jobs.payload_json`) finishes or abandons the exact job's grant,
       preserving `provider_error` sign-in classification (`A-01`).
    2. A retired unattached submission (`remote_node_jobs` terminal with zero
       `mission_runs` rows) revokes any pending proxy token and abandons its grant (`A-03`).
    3. A confirmed job loss or superseded terminal run with no live writer or
       conflicting `remote_jobs` evidence abandons its grant without applying a
       provider outcome. -/
private def releaseLostPlanGrant (store : CoreStore) (mid jid : String) : IO Unit := do
  if mid.isEmpty || jid.isEmpty then return
  let .ok pendingPlan ← execParamQuery store.missionsDb
      ("SELECT json_extract(j.payload_json,'$.pending_plan_settlement'), " ++
       "COALESCE(json_extract(j.payload_json,'$.pending_plan_error'),''), " ++
       "COALESCE(json_extract(j.payload_json,'$.pending_plan_at'),0), " ++
       "COALESCE(json_extract(j.payload_json,'$.proxy_token_sha256'),'') " ++
       "FROM remote_node_jobs j WHERE j.mission_id=?1 AND j.job_id=?2 AND json_valid(j.payload_json) " ++
       "AND json_extract(j.payload_json,'$.pending_plan_settlement') IN ('provider_error','abandon') " ++
       "AND NOT EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=?1 AND r.remote_job_id=?2 " ++
       "AND r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ ");")
      #[mid, jid] | return
  if pendingPlan.size == 2 then
    let mode := (cell pendingPlan[1]! 0).trimAscii.toString
    let err := cell pendingPlan[1]! 1
    let failAt := cellNat pendingPlan[1]! 2
    let proxySha := (cell pendingPlan[1]! 3).trimAscii.toString
    if mode == "provider_error" then
      discard <| OrbCore.GoogleAiPlanAccounts.finish store.rootDir mid (some err) failAt (jobId := jid)
    else
      if !proxySha.isEmpty then
        let .ok runs ← execParamQuery store.missionsDb
            "SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 LIMIT 1;" #[mid, jid] | return
        if runs.size == 1 then revokeMissionProxyTokenSha256 store proxySha
      OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir mid jid
    clearCommittedRemotePlanObligation store mid jid
    return
  let .ok unattached ← execParamQuery store.missionsDb
      ("SELECT CASE WHEN json_valid(j.payload_json) THEN COALESCE(json_extract(j.payload_json,'$.proxy_token_sha256'),'') ELSE '' END " ++
       "FROM remote_node_jobs j WHERE j.mission_id=?1 AND j.job_id=?2 " ++
       "AND j.state IN " ++ Orb.States.JobState.endedWithoutResultSql ++ " " ++
       "AND NOT EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=?1 AND r.remote_job_id=?2);")
      #[mid, jid] | return
  if unattached.size == 2 then
    let .ok conflict ← execParamQuery store.projectsDb
        ("SELECT 1 FROM remote_jobs WHERE mission_id=?1 AND job_id=?2 " ++
         "AND state NOT IN " ++ Orb.States.JobState.maybeEndedWithoutResultSql ++ " LIMIT 1;")
        #[mid, jid] | return
    if conflict.size == 1 then
      let proxySha := (cell unattached[1]! 0).trimAscii.toString
      if !proxySha.isEmpty then revokeMissionProxyTokenSha256 store proxySha
      OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir mid jid
    return
  let .ok lost ← execParamQuery store.missionsDb
      ("SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=?1 AND j.job_id=?2 AND j.state='lost' " ++
       "AND NOT EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=?1 AND r.remote_job_id=?2 " ++
       "AND (r.execution_state<>'terminal' OR r.terminal_reason NOT IN ('managed_worker_lost','remote_job_missing_on_node')));")
      #[mid,jid] | return
  if lost.size == 2 then
    let .ok other ← execParamQuery store.projectsDb
        "SELECT 1 FROM remote_jobs WHERE mission_id=?1 AND job_id=?2 AND state<>'lost' LIMIT 1;" #[mid,jid] | return
    if other.size == 1 then OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir mid jid
    return
  let .ok retiredRun ← execParamQuery store.missionsDb
      ("SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=?1 AND j.job_id=?2 " ++
       "AND j.state IN " ++ Orb.States.JobState.endedWithoutResultSql ++ " " ++
       "AND EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=?1 AND r.remote_job_id=?2 " ++
       "AND r.execution_state IN " ++ Orb.States.RunState.finishedSql ++ ") " ++
       "AND NOT EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=?1 AND r.remote_job_id=?2 " ++
       "AND (r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ " OR r.terminal_reason='provider_error'));")
      #[mid, jid] | return
  if retiredRun.size == 2 then
    let .ok liveProj ← execParamQuery store.projectsDb
        ("SELECT 1 FROM remote_jobs WHERE mission_id=?1 AND job_id=?2 " ++
         "AND state NOT IN " ++ Orb.States.JobState.maybeEndedWithoutResultSql ++ " LIMIT 1;")
        #[mid, jid] | return
    if liveProj.size == 1 then OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir mid jid

/-- After a crash the mission may already be interrupted or have advanced.
    Scan the small set of outstanding grants, not the historical job ledger. -/
def recoverLostPlanGrants (store : CoreStore) : IO Unit := do
  ensureDurableJobsTableLocal store
  for lease in (← OrbCore.GoogleAiPlanAccounts.load store.rootDir).leases do
    if lease.dir.isEmpty && !lease.jobId.isEmpty then
      releaseLostPlanGrant store lease.mission lease.jobId

-- A durable loss may outlive its placement. Retire only the observed run,
-- never a handle now owned by a later generation or another active placement.
private def historicalLossSql : String :=
  " FROM mission_runs r JOIN remote_node_jobs j ON j.job_id=r.remote_job_id AND j.mission_id=r.mission_id " ++
  "JOIN missions m ON m.id=r.mission_id WHERE j.state='lost' AND j.job_id<>'' " ++
  "AND r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ " " ++
  "AND r.generation<=m.run_generation AND (m.status NOT IN ('active','pending') OR " ++
  "(COALESCE(m.placement_job_id,'')<>j.job_id AND (r.generation<m.run_generation OR COALESCE(m.placement_job_id,'')<>'')))"

/-- Serialize generation and terminal-evidence checks with settlement. The projects
    ledger can be updated idempotently if the owning transaction has to retry. -/
def settleLostRemoteJob (store : CoreStore) (missionId jobId reason nowIso : String)
    (generation : UInt64) (recovering : Bool := false) : IO (Except String Bool) := do
  let result ← withImmediateTx store.missionsDb do
    let args := #[missionId,jobId,s!"{generation}"]
    let mut historical := false
    if recovering then
      -- Startup's scan can race a replacement. Recheck the observed lost
      -- job and placement while holding the same transaction as settlement.
      let .ok current ← execParamQueryUnlocked store.missionsDb
          ("SELECT 1 FROM missions m JOIN remote_node_jobs j ON j.mission_id=m.id AND j.job_id=m.placement_job_id " ++
           "WHERE m.id=?1 AND j.job_id=?2 AND m.run_generation=CAST(?3 AS INTEGER) AND m.status IN ('active','pending') " ++
           "AND j.state='lost' AND (EXISTS (SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 AND generation=m.run_generation) " ++
           "OR NOT EXISTS (SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2));") args
          | return .error "remote_loss_read_failed"
      if current.size != 2 then
        let .ok old ← execParamQueryUnlocked store.missionsDb
            ("SELECT 1" ++ historicalLossSql ++
             " AND r.mission_id=?1 AND r.remote_job_id=?2 AND r.generation=CAST(?3 AS INTEGER) LIMIT 1;") args
            | return .error "historical_loss_read_failed"
        if old.size != 2 then return .ok false
        historical := true
    let .ok newerOrSettled ← execParamQueryUnlocked store.missionsDb
        ("SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 AND generation>CAST(?3 AS INTEGER) " ++
         "UNION ALL SELECT 1 FROM remote_node_jobs WHERE job_id=?2 AND mission_id=?1 " ++
         "AND state IN " ++ Orb.States.JobState.finishedExceptLostSql ++ " LIMIT 1;")
        args | return .error "remote_job_read_failed"
    if newerOrSettled.size > 1 then return .ok false
    -- The run may be over before its job: a watchdog or a newer turn ends it at once, the node
    -- confirms later or never. Such a loss closes the job only (`docs/specs/job-and-run-states.md`).
    let .ok closedRun ← execParamQueryUnlocked store.missionsDb
        ("SELECT 1 FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 AND generation=CAST(?3 AS INTEGER) " ++
         "AND execution_state IN " ++ Orb.States.RunState.finishedSql ++ " " ++
         "AND NOT (?4='1' AND execution_state='terminal' AND terminal_reason IN ('managed_worker_lost','remote_job_missing_on_node')) LIMIT 1;")
        (args.push (if recovering then "1" else "0")) | return .error "remote_run_read_failed"
    let jobOnly := closedRun.size > 1
    let .ok settled ← withImmediateTx store.projectsDb do
      let .ok terminal ← execParamQueryUnlocked store.projectsDb
          ("SELECT 1 FROM remote_jobs WHERE job_id=?1 AND mission_id=?2 AND " ++
           "state IN " ++ Orb.States.JobState.finishedExceptLostSql ++ ";")
          #[jobId,missionId] | return .error "remote_job_ledger_read_failed"
      if terminal.size > 1 then return .ok true
      let .ok _ ← execParamQueryUnlocked store.projectsDb
          ("UPDATE remote_jobs SET state='lost',heartbeat_at=?2,finished_at=COALESCE(finished_at,?2),updated_at=?2 " ++
           "WHERE job_id=?1 AND mission_id=?3;")
          #[jobId,nowIso,missionId] | return .error "remote_job_ledger_write_failed"
      return .ok false
      | return .error "remote_job_ledger_unavailable"
    if settled then return .ok false
    let .ok _ ← execParamQueryUnlocked store.missionsDb
        ("UPDATE mission_runs SET execution_state='terminal',terminal_reason=?2,updated_at=?3 " ++
         "WHERE mission_id=?1 AND remote_job_id=?4 AND generation=CAST(?5 AS INTEGER) AND ?6='0';")
        #[missionId,reason,nowIso,jobId,s!"{generation}",if jobOnly then "1" else "0"] | return .error "remote_run_write_failed"
    let .ok _ ← execParamQueryUnlocked store.missionsDb
        "UPDATE remote_node_jobs SET state='lost',updated_at=?2 WHERE job_id=?1 AND mission_id=?3;"
        #[jobId,nowIso,missionId] | return .error "remote_job_write_failed"
    -- In this transaction: no later pass looks at a closed job again.
    let .ok _ ← execParamQueryUnlocked store.missionsDb
        ("UPDATE mission_proxy_tokens SET revoked=1 WHERE token_sha256=(SELECT CASE WHEN json_valid(payload_json) " ++
         "THEN json_extract(payload_json,'$.proxy_token_sha256') END FROM remote_node_jobs WHERE job_id=?1 AND mission_id=?2);")
        #[jobId,missionId] | return .error "remote_token_revoke_failed"
    if historical || jobOnly then return .ok false
    let .ok updates ← execParamQueryUnlocked store.missionsDb
        ("UPDATE missions SET status='interrupted',terminal_reason=?2,state_revision=state_revision+1,updated_at=?3 " ++
         "WHERE id=?1 AND run_generation=CAST(?4 AS INTEGER) AND status IN ('active','pending') AND " ++
         "(placement_job_id=?5 OR (COALESCE(placement_job_id,'')='' AND EXISTS " ++
         "(SELECT 1 FROM mission_runs r WHERE r.mission_id=?1 AND r.generation=missions.run_generation AND r.remote_job_id=?5))) RETURNING id;")
        #[missionId,reason,nowIso,s!"{generation}",jobId] | return .error "remote_mission_write_failed"
    return .ok (updates.size > 1)
  -- A superseded job can commit its own loss without changing the mission.
  if result.isOk then releaseLostPlanGrant store missionId jobId
  return result

/-- Startup also scans lost runs that no longer appear as the mission's active job. -/
def startupOrphansSql : String :=
  "SELECT m.id,j.job_id,j.state,COALESCE(m.run_generation,1) FROM missions m " ++
  "JOIN remote_node_jobs j ON j.job_id=m.placement_job_id AND j.mission_id=m.id " ++
  "WHERE m.status IN ('active','pending') AND j.state IN " ++ Orb.States.JobState.cancelledOrLostSql ++ " " ++
  "UNION SELECT r.mission_id,j.job_id,j.state,r.generation" ++ historicalLossSql ++ ";"

/-- A transport error is conclusive only for a managed node whose provider
    confirmed permanent loss of the current boot and provider ID. -/
private def verifiedManagedWorkerLoss (mc? : Option ManagedComputeStore) (node : String) : IO Bool := do
  let some mc := mc? | return false
  if !node.startsWith "managed-" then return false
  let .ok rows ← execParamQuery mc.db
      ("SELECT 1 FROM managed_machines m LEFT JOIN managed_expirations e ON e.machine_id=m.id " ++
       "AND e.boot_epoch=m.node_boot_epoch AND e.provider_id=m.provider_id " ++
       "WHERE m.id=?1 AND ((m.phase_code=3 AND m.status='destroyed') OR " ++
       "(m.phase_code IN (2,3) AND e.state='completed' " ++
       "AND e.observed_state IN ('reaped','deleted','destroyed','absent'))) " ++
       "AND NOT EXISTS (SELECT 1 FROM managed_resume_intents r WHERE r.machine_id=m.id AND r.state IN ('pending','aborting'));")
      #[(node.drop 8).toString] | return false
  if rows.size < 2 then return false
  let (_, staticNodes) ← loadStaticRemoteNodes
  return !staticNodes.any (·.id == node)

private def runningProxyReceipt (mid jid : String) (view : JVal) : Bool :=
  view.fieldStr? "job_id" == some jid && view.fieldStr? "mission_id" == some mid &&
    (view.fieldStr? "state").any (fun state => state.trimAscii.toString.toLower == "running")

/-- A follow-up accepted after Goal completion must still own that terminal generation,
including when the first proof of acceptance is a recovery GET. Both callers hold the
mission transaction, so a refused transfer also rolls back its new mission_runs row. -/
private def activateRemoteRunUnlocked (store : CoreStore) (mid jid gen nowIso : String) (nowSec : UInt64)
    (recovery? : Option JVal) : IO (Except String (Array (Array String))) := do
  let .ok changed ← execParamQueryUnlocked store.missionsDb
    ("WITH origin AS (SELECT json_extract(payload_json,'$.completed_goal_generation') AS gen, " ++
     "COALESCE(json_extract(payload_json,'$.terminal_goal_reason'),'remote_goal_complete') AS reason, " ++
     "json_extract(payload_json,'$.completed_goal_job') AS job FROM remote_node_jobs WHERE job_id=?2 AND mission_id=?1 AND json_valid(payload_json)) " ++
     "UPDATE missions SET goal_mode=CASE WHEN (SELECT gen FROM origin) IS NOT NULL THEN 0 ELSE goal_mode END, " ++
     "status='active',terminal_reason='remote_node_job',placement_job_id=?2,run_generation=CAST(?3 AS INTEGER), " ++
     "state_revision=state_revision+1,updated_at=?4 WHERE id=?1 AND CASE WHEN (SELECT gen FROM origin) IS NOT NULL " ++
     "THEN terminal_reason=(SELECT reason FROM origin) AND ((status='completed' AND terminal_reason='remote_goal_complete') OR " ++
     "(status='interrupted' AND terminal_reason='remote_goal_stopped')) AND run_generation=(SELECT gen FROM origin) " ++
     "AND placement_job_id=(SELECT job FROM origin) ELSE COALESCE(terminal_reason,'') NOT IN ('remote_goal_stopped','remote_goal_complete') " ++
     "AND (?5='direct' OR status NOT IN ('cancelled','completed','failed')) END RETURNING id;")
    #[mid, jid, gen, nowIso, if recovery?.isSome then "recovery" else "direct"]
    | return .error "remote_run_activation_failed"
  if changed.size ≤ 1 then return .error "remote_goal_dispatch_fenced"
  if let .error err ← execParamQueryUnlocked store.missionsDb observeRemoteProxySql
      #[mid, jid, gen, if recovery?.all (runningProxyReceipt mid jid) then toString nowSec else "0"] then
    return .error err
  return .ok changed

/-- The first-output clock starts with the first confirmed running receipt.
    Time waiting for a node slot is outside the harness's execution budget. -/
def firstOutputDeadline (previous : Option UInt64) (running : Bool) (now budget : UInt64) : Option UInt64 :=
  if running && budget > 0 then some (previous.getD (now + budget)) else none

private def submissionLeaseSecs : UInt64 := 900

/-- Only the winner of the pending receipt CAS owns the settlement effects.
    An attached poller owns the outcome even if an old probe comes back later. -/
private def retirePendingSubmission (store : CoreStore) (mid jid ts state proxySha : String)
    (settle : IO (Except String Unit)) : IO Bool := do
  let committed ← withImmediateTx store.missionsDb do
    let .ok changed ← execParamQueryUnlocked store.missionsDb
      ("UPDATE remote_node_jobs SET state=?3,updated_at=?2," ++
       "payload_json=json_set(CASE WHEN json_valid(payload_json) THEN payload_json ELSE '{}' END," ++
       "'$.pending_plan_settlement','abandon') " ++
       "WHERE job_id=?1 AND mission_id=?4 AND state IN " ++ Orb.States.JobState.unconfirmedSql ++ " " ++
       "AND NOT EXISTS (SELECT 1 FROM mission_runs WHERE mission_id=?4 AND remote_job_id=?1) RETURNING job_id;")
      #[jid, ts, state, mid] | return .error "remote_pending_write_failed"
    if changed.size != 2 then return .ok false
    if let .error e ← settle then return .error e
    return .ok true
  let .ok true := committed | return false
  revokeMissionProxyTokenSha256 store proxySha
  OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir mid jid
  clearCommittedRemotePlanObligation store mid jid
  return true

/-- A fenced launch cannot attach. Keep ambiguous cancellation probeable until
    the exact job stops or the missing-job admission deadline passes. -/
private def cancelFencedSubmission (store : CoreStore) (mc? : Option ManagedComputeStore)
    (hub? : Option RelayHub) (mid jid node proxySha ts : String) (nowSec : UInt64)
    (wakeup? : Option WakeupClaim) (providerHub? : Option ProviderRuntimeHub := none) : IO Unit := do
  let .ok pending ← execParamQuery store.missionsDb
      ("SELECT 1 FROM remote_node_jobs WHERE mission_id=?1 AND job_id=?2 AND state IN " ++ Orb.States.JobState.unconfirmedSql ++ ";")
      #[mid, jid] | return
  if pending.size != 2 then return
  let result ← callRemoteNodeHttpOpt hub? mc? node "POST" s!"/jobs/{jid}/cancel" (some (.obj #[])) #[] 8000
  if let .ok (code, body, jv?, _, _) := result then
    -- A 404 can race the original POST. Only reconciliation owns negative evidence.
    if code != 404 then
      if let some state := terminalStopReceipt? code body jid jv? then
        let retired ← retirePendingSubmission store mid jid ts state proxySha do
          if let some claim := wakeup? then
            return ← settleWakeupClaimUnlocked store claim jid false 0 nowSec (fenced := true)
          return .ok ()
        if retired then
          clearAntigravityTurn providerHub? mid jid
          discard <| execParamQuery store.projectsDb
            "UPDATE remote_jobs SET state=?3, heartbeat_at=?2, finished_at=COALESCE(finished_at,?2), updated_at=?2 WHERE job_id=?1;"
            #[jid, ts, state]
          return
  discard <| execParamQuery store.missionsDb
    "UPDATE remote_node_jobs SET state='uncertain', updated_at=?2 WHERE job_id=?1 AND state='submitting';"
    #[jid, ts]

/-- Recover accounting provenance even if a restart preceded the first log page. -/
def remotePollResume (store : CoreStore) (missionId jobId : String) : IO (Nat × Option String) := do
  let rows ← IO.ofExcept (← execParamQuery store.missionsDb
    ("SELECT COALESCE((SELECT published_offset FROM remote_log_offsets WHERE job_id=?1),0)," ++
     "COALESCE((SELECT payload_json FROM remote_node_jobs WHERE job_id=?1 AND mission_id=?2),'');")
    #[jobId, missionId])
  let some row := rows[1]? | throw (IO.userError "remote_poll_resume_missing_row")
  return (cellNat row 0, (OrbBin.Json.parse (cell row 1)).toOption.bind savedPollerProxyRef?)

def observePolledProxy (store : CoreStore) (mid jid : String) (gen nowSec : UInt64)
    (view : JVal) (route? : Option String) (nextObservation : UInt64) : IO (Option String × UInt64) := do
  if nowSec < nextObservation || route? == some "" || !runningProxyReceipt mid jid view then
    return (route?, nextObservation)
  let resolved? ← match route? with
    | some _ => pure route?
    | none => do
      let .ok (_, loaded?) ← (remotePollResume store mid jid).toBaseIO | return (none, nextObservation)
      pure loaded?
  if resolved?.any (!·.isEmpty) then
    if let .error _ ← execParamQuery store.missionsDb observeRemoteProxySql
        #[mid, jid, toString gen, toString nowSec] then return (resolved?, nextObservation)
  return (resolved?, nowSec + 60)

structure JobActivitySample where
  observed : UInt64 := 0
  cpuUsec? : Option Nat := none
  transcript : Nat := 0
  deriving Inhabited

/-- A poll, first sample, counter reset, or idle runtime timer is not a heartbeat.
    The child file is compared on the node's clock, never used as Core time. -/
def sampledWork (before after : JobActivitySample) : Option String := Id.run do
  if before.observed == 0 || after.observed ≤ before.observed then return none
  if after.transcript > before.transcript then return some "Background agent active"
  if let (some old, some cur) := (before.cpuUsec?, after.cpuUsec?) then
    if cur ≥ old + 25000 * (after.observed - before.observed).toNat then
      return some "Background job using CPU"
  return none

/-- Seconds between activity samples. Ten is for watching CPU use while the transcript is quiet.
    Output that never reaches the transcript (progress records, stderr) must not stop sampling,
    since the hung-turn check only counts transcript events. Without a CPU counter, or while the
    turn waits for its own jobs, a minute is enough and spares the database. -/
def samplePause (recentOutput waiting : Bool) (last : JobActivitySample) : UInt64 :=
  if recentOutput || waiting || last.cpuUsec?.isNone then 60 else 10

/-- Record what one poll says about a quiet job and return the label to show, if any.
    - Queued for a slot: the harness has not started, so its silence budget has not either.
    - Measured work: CPU or subagent progress.
    - No CPU reading: an older node, or a job it cannot measure. That is unknown, not idle, so it
      buys time only up to the CPU-only cap, exactly like CPU use.
    - Waiting for its own background jobs: same bound. A job can sleep or wait on the network. -/
def noteQuietPoll (store : CoreStore) (mid jid state : String) (before after : JobActivitySample)
    (waiting : Bool := false) : IO (Option String) := do
  let now := after.observed
  if state == "queued" then
    discard <| noteRemoteJobWork store mid jid now
    return none
  if state != "running" then return none
  let work? := sampledWork before after
  let label? := if waiting then some waitingForBackground else work?
  if work?.isSome && after.transcript > before.transcript then
    return if ← noteRemoteJobWork store mid jid now then label? else none
  if work?.isSome || waiting || after.cpuUsec?.isNone then
    return if ← noteRemoteJobWork store mid jid now (cpuOnly := true) then label? else none
  return none

def hasQuotaWait (store : CoreStore) (mid : String) : IO Bool := do
  let .ok rows ← execParamQuery store.missionsDb
    ("SELECT 1 FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
     "WHERE m.id=?1 AND c.run_generation=m.run_generation AND c.phase IN (1,2) " ++
     "AND c.source='antigravity-quota-wait' LIMIT 1;") #[mid] | return true
  return rows.size > 1

private def admitOrdinaryTurnUnlocked (store : CoreStore) (spec : RemoteTurnSpec) :
    IO (Except String Nat) := do
  let query := execParamQueryUnlocked store.missionsDb
  -- Fence ordinary turns against launching a competing second job while any
  -- non-terminal job (`submitting`, `uncertain`, `queued`, `running`, `cancel_requested`,
  -- etc.) or busy/archived/missing mission is present (`FLT-05` / #2276), routing every
  -- admission decision through the single proved `Orb.LifecycleEffectFence.admitRemoteDispatch` gate.
  let .ok active ← query
    ("SELECT job_id, state FROM remote_node_jobs WHERE mission_id=?1 " ++
     "AND state NOT IN " ++ Orb.States.JobState.allowsNewJobSql ++ " " ++
     "ORDER BY CASE WHEN state IN " ++ Orb.States.JobState.unconfirmedSql ++ " THEN 0 ELSE 1 END LIMIT 1;")
    #[spec.missionId] | return .error "remote_inflight_read_failed"
  let activeJobId := if active.size > 1 then (cell active[1]! 0).trimAscii.toString else ""
  let activeJobState := if active.size > 1 then (cell active[1]! 1).trimAscii.toString else ""
  let .ok mRows ← query
    ("SELECT COALESCE(m.status,''), COALESCE(m.run_generation,1), COALESCE(m.placement_job_id,''), " ++
     "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ "), " ++
     "(SELECT COUNT(*) FROM remote_node_jobs j WHERE j.mission_id=m.id), " ++
     "EXISTS(SELECT 1 FROM mission_continuations c WHERE c.mission_id=m.id AND c.run_generation=m.run_generation " ++
     "AND c.phase IN (1,2) AND c.source='antigravity-quota-wait' AND c.request_id='quota-wait:'||c.id) " ++
     "FROM missions m WHERE m.id=?1 LIMIT 1;")
    #[spec.missionId] | return .error "remote_mission_read_failed"
  if mRows.size ≤ 1 then
    return .error "mission_not_found"
  if cellNat mRows[1]! 5 != 0 && spec.wakeupClaim?.isNone then return .error "quota_wait_pending"
  let mStatus := (cell mRows[1]! 0).trimAscii.toString
  let mGen := cellNat mRows[1]! 1
  let placementJobId := (cell mRows[1]! 2).trimAscii.toString
  let liveRuns := cellNat mRows[1]! 3
  let totalJobs := cellNat mRows[1]! 4
  -- Only explicitly authorized initial launches (`start_mission`/`consult_model`,
  -- which insert `status='active'` before their first job/run) or poller/pump
  -- follow-up handoffs may reuse an otherwise-clean `active` row with zero jobs/runs.
  let isFreshInitialLaunch :=
    spec.allowFreshInitialLaunch && mStatus == "active" && liveRuns == 0 && activeJobId.isEmpty &&
    totalJobs == 0 && placementJobId.isEmpty
  let isCleanFollowupHandoff :=
    spec.allowFollowupHandoff && mStatus == "active" && liveRuns == 0 && activeJobId.isEmpty
  let effStatus :=
    if isFreshInitialLaunch || isCleanFollowupHandoff then "awaiting_user" else mStatus
  let reqGen := spec.expectedGeneration?.getD mGen
  if !Orb.LifecycleEffectFence.admitRemoteDispatch effStatus activeJobId mGen reqGen then
    if !activeJobId.isEmpty then
      if activeJobState == "submitting" || activeJobState == "uncertain" then
        return .error s!"existing_uncertain_job:{activeJobId}"
      else
        return .error s!"existing_active_job:{activeJobId}"
    else if mGen != reqGen then
      return .error s!"dispatch_generation_mismatch:{mGen}:{reqGen}"
    else
      return .error s!"existing_active_job:mission_{mStatus}"
  return .ok mGen

private def quotaWakeEpoch? (err : String) : Option UInt64 := do
  let ["antigravity_quota_wait", raw] := err.splitOn ":" | none
  raw.toNat?.map Nat.toUInt64

/-- A preflight refusal precedes job submission, so the exact undelivered
instruction can be held. Never synthesize a replacement for a claimed wakeup,
goal, side question or handoff. They already have separate delivery owners. -/
def parkUndeliveredTurn (store : CoreStore) (spec : RemoteTurnSpec)
    (due now : UInt64) : IO (Except String String) := do
  if spec.backend != "antigravity" || spec.sideQuestion || spec.rawCommandOverride?.isSome ||
      spec.goalDispatch?.isSome || spec.wakeupClaim?.isSome || spec.allowFollowupHandoff ||
      spec.prompt.trimAscii.isEmpty || due <= now then return .error s!"antigravity_quota_wait:{due}"
  let cid ← newUuidV4
  let iso := formatEpochIso8601Utc now
  withImmediateTx store.missionsDb do
    let query := execParamQueryUnlocked store.missionsDb
    let generation ← match ← admitOrdinaryTurnUnlocked store spec with
      | .ok g => pure g
      | .error e => return .error e
    let .ok rows ← query
        ("UPDATE missions SET status='awaiting_user',terminal_reason='antigravity_quota_wait'," ++
         "state_revision=state_revision+1,updated_at=?2 WHERE id=?1 AND COALESCE(owner_user_id,'')=?3 " ++
         "AND backend='antigravity' AND COALESCE(model_override,'')=?4 " ++
         "AND NOT EXISTS (SELECT 1 FROM mission_continuations WHERE mission_id=?1 AND phase IN (1,2) " ++
         "AND source='antigravity-quota-wait' AND run_generation=CAST(?5 AS INTEGER)) RETURNING COALESCE(deadline,'');")
        #[spec.missionId, iso, spec.ownerUserId, spec.modelOverride, toString generation]
      | return .error "quota_wait_write_failed"
    if rows.size != 2 then return .error "quota_wait_fenced"
    unless withinMissionDeadline (cell rows[1]! 0) due do return .error "quota_wait_past_deadline"
    let .ok _ ← query
        ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt," ++
         "request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
         "VALUES(?1,?2,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),'time','Waiting for Antigravity quota'," ++
         "?5,'quota-wait:'||?1,'','antigravity-quota-wait','','',1,?6,?6);")
        #[cid, spec.missionId, toString generation, toString due, spec.prompt, iso]
      | return .error "quota_wait_insert_failed"
    return .ok cid


mutual

/-- Background poller streaming NDJSON logs and terminal state for an active `OrbNode` job. -/
partial def spawnRemoteJobPoller
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (sup : RemoteJobSupervisor)
    (coreWorkDir missionId backend effNodeId jobId proxyTok : String)
    (initialOffset : Nat := 0)
    (expectedGeneration : UInt64 := 0)
    (agyAcctId? : Option String := none)
    (agyOauthFile? : Option String := none)
    (usageRouteKnown : Bool := true) : IO Unit := do
  let claimed ← claimPolledJob sup jobId
  if !claimed then return ()
  -- Capture this job's own generation synchronously BEFORE spawning the async task (`FLT-07`)
  -- so a newer turn cannot advance `missions.run_generation` before the poller binds its fence.
  let mut capturedGen : UInt64 := expectedGeneration
  if capturedGen == 0 then
    if let .ok rRows ← execParamQuery store.missionsDb
        "SELECT COALESCE(generation,0) FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2 ORDER BY generation DESC LIMIT 1;"
        #[missionId, jobId] then
      if rRows.size > 1 then
        let g := cellNat rRows[1]! 0
        if g > 0 then capturedGen := g.toUInt64
  if capturedGen == 0 then
    if let .ok gRows ← execParamQuery store.missionsDb
        "SELECT COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;" #[missionId] then
      if gRows.size > 1 then capturedGen := (cellNat gRows[1]! 0).toUInt64
  if capturedGen == 0 then capturedGen := 1
  let initialMission? ← getMission? store missionId
  let retryTurn : RetryTurn := ⟨capturedGen, (initialMission?.map (·.ownerUserId)).getD "", jobId⟩
  discard <| IO.asTask (prio := .dedicated) do
    let mut proxyRoute? := if usageRouteKnown then some proxyTok else none
    let pollerOwnsGeneration : IO Bool := do
      let .ok gRows ← execParamQuery store.missionsDb
          ("SELECT COALESCE(run_generation,1) FROM missions m WHERE id=?1 " ++
           "AND ?2<>'' AND " ++ liveRemoteJobSql ++ "=?2 LIMIT 1;") #[missionId,jobId]
        | return false
      if gRows.size ≤ 1 then return false
      return (cellNat gRows[1]! 0).toUInt64 == capturedGen
    let mut offset : Nat := initialOffset
    let isGoal := initialMission?.any (·.goalMode)
    let goalJobId? := if isGoal then some jobId else none
    let mut terminalReadFailures := 0
    let mut evidenceIntact := initialOffset == 0
    let mut lineRem := ""
    let mut acc : RemoteStreamAcc := {}
    let mut unreachableNotified : Bool := false
    if initialOffset > 0 then
      if let .ok rows ← execParamQuery store.missionsDb
          "SELECT terminal_code,answer_checkpoint FROM remote_log_offsets WHERE job_id=?1;" #[jobId] then
        if let some row := rows[1]? then
          if let some saved := restoreAnswerCheckpoint? missionId jobId capturedGen initialOffset (cell row 1) then
            acc := saved
            evidenceIntact := true
          if backend == "pi" && cell row 0 == "pi_output_limit" then
            acc := { acc with lastError? := some OrbBin.ClaudeControl.piOutputLimitError }
    let mut cancelSent : Bool := false
    let mut keepRunning : Bool := true
    let mut consecNetErrors : Nat := 0
    let mut firstNetErrSec? : Option UInt64 := none
    let monitorIntervalMs := Nat.max 500 (((← IO.getEnv "SANDBOXED_NODE_API_MONITOR_INTERVAL_MS").bind String.toNat?).getD 30000)
    -- Give `monitorStaticNodeApis` time past `nodeHasFreshApiActivity` (20s) plus two full ticks
    -- and sequential probe slack to classify a pingable hung node before emitting a generic
    -- unreachable banner, preventing double-flagging on fast ECONNREFUSED.
    let hangGraceSecs : UInt64 := (20 + 2 * ((monitorIntervalMs + 999) / 1000) + 15).toUInt64
    -- A harness that never produces its first event (e.g. OpenCode after a failed model
    -- stream, which logs the error but does not exit) would otherwise hang the turn forever.
    -- Only fresh turns are watched: a poller resumed mid-turn may be inside a long tool call.
    let firstEventSecs := ((← IO.getEnv "SANDBOXED_TURN_FIRST_EVENT_SECS").bind String.toNat?).getD 900
    let mut firstOutputDeadline? : Option UInt64 := none
    let mut nextProxyObservation : UInt64 := 0
    let mut previousWork : JobActivitySample := {}
    let mut lastOutput ← nowEpoch
    let pollStart := lastOutput
    let mut lastHint : UInt64 := 0
    let mut nextInferenceHint : UInt64 := 0
    -- While the harness is producing output, poll the log at `remoteLogStreamingPollMs` so a
    -- streamed reply reaches the client in small steps instead of ~0.5 s bursts; idle turns
    -- (tool runs, thinking with no log output) keep the 350 ms cadence.
    let mut streamingTick := false
    while keepRunning do
      IO.sleep (remoteLogPollMs streamingTick)
      -- The poller must not retry an unreachable node after its store shuts down.
      if (← store.closedRef.get) then break
      -- Check if mission was cancelled/interrupted on Core or durable cancel_requested was recorded (`FLT-06`)
      if !cancelSent then
        let mut wantCancelReason? : Option String := none
        if let .ok jRows ← execParamQuery store.missionsDb
            "SELECT COALESCE(state,'') FROM remote_node_jobs WHERE job_id=?1 LIMIT 1;" #[jobId] then
          if jRows.size > 1 && cell jRows[1]! 0 == "cancelled" then cancelSent := true
          if jRows.size > 1 && cell jRows[1]! 0 == "cancel_requested" then
            wantCancelReason? := some "Cancellation requested on Core"
        if let .ok mRows ← execParamQuery store.missionsDb
            "SELECT status, COALESCE(run_generation,1) FROM missions WHERE id=?1;" #[missionId] then
          if mRows.size > 1 then
            let mst := cell mRows[1]! 0
            let mGen := (cellNat mRows[1]! 1).toUInt64
            if !cancelSent && wantCancelReason?.isNone && mGen == capturedGen && (mst == "cancelled" || mst == "interrupted") then
              wantCancelReason? := some s!"Mission {mst} on Core"
          else
            keepRunning := false
        if keepRunning then
          if let some cReason := wantCancelReason? then
            let nowIso := formatEpochIso8601Utc (← nowEpoch)
            discard <| execParamQuery store.missionsDb
              ("UPDATE remote_node_jobs SET state='cancel_requested', updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
              #[jobId, nowIso]
            discard <| execParamQuery store.projectsDb
              ("UPDATE remote_jobs SET state='cancel_requested', heartbeat_at=?2, updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
              #[jobId, nowIso]
            -- Retry only the original job, never re-resolve through current placement.
            let receipt? ← deliverRemoteStop store mc? relayHub? missionId jobId effNodeId cReason nowIso
            cancelSent := receipt? == some "cancelled"
      if keepRunning then
        let ownsGen ← pollerOwnsGeneration
        -- 1. Drain available log chunk (only ingest into mission transcript while owning current generation, `FLT-07`)
        let mut drainedMore := true
        let mut drainLoops : Nat := 0
        streamingTick := false
        if ownsGen then
          while drainedMore && drainLoops < 8 do
            drainLoops := drainLoops + 1
            match ← callRemoteNodeHttpOpt relayHub? mc? effNodeId "GET" s!"/jobs/{jobId}/log?offset={offset}&max_bytes=262144" none #[] 12000 with
            | .error _ =>
              drainedMore := false
            | .ok (lStatus, _, lJv?, _, _) =>
              if 200 ≤ lStatus && lStatus < 300 then
                if let some ljv := lJv? then
                  let chunk := (ljv.fieldStr? "data").getD ""
                  let nextOff := (ljv.fieldNat? "next_offset").getD (offset + chunk.utf8ByteSize)
                  let logLen := (ljv.fieldNat? "log_len").getD nextOff
                  let matchesOffset := (ljv.fieldNat? "offset").getD offset == offset
                  let valid := matchesOffset && validRemoteLogWindow offset nextOff logLen chunk &&
                    canCheckpointRemotePage offset nextOff chunk
                  -- Older nodes can read bytes appended between `fstatSize` and `pread`,
                  -- briefly returning `next_offset > log_len`. Because this unconsumed page
                  -- leaves `offset` untouched, retry on the next tick without poisoning `evidenceIntact`.
                  let grewPastStat := matchesOffset && nextOff > logLen && offset ≤ nextOff &&
                    ((offset == nextOff) == chunk.isEmpty) && canCheckpointRemotePage offset nextOff chunk
                  if (!valid && !grewPastStat) || (ljv.fieldNat? "offset").isNone || (ljv.fieldNat? "next_offset").isNone ||
                      (ljv.fieldNat? "log_len").isNone || (ljv.fieldStr? "data").isNone then
                    evidenceIntact := false
                  if !valid then
                    drainedMore := false
                  else
                    let (next, rem) ← consumeRemoteLogPage store broadcastHub? backend missionId jobId goalJobId? acc lineRem chunk nextOff false capturedGen evidenceIntact
                    acc := next
                    lineRem := rem
                    offset := nextOff
                    if !chunk.isEmpty then streamingTick := true
                    drainedMore := nextOff < logLen && !chunk.isEmpty
                else
                  drainedMore := false
              else
                drainedMore := false
        else
          drainedMore := false

        -- Poll even after a stop to retain provider details and trailing logs.
        let pollTime ← nowEpoch
        if streamingTick then lastOutput := pollTime
        let pause := samplePause (pollTime < lastOutput + 60) (awaitingBackground acc) previousWork
        let sampleNow := ownsGen && !cancelSent && pollTime ≥ pollStart + 60 && pollTime ≥ previousWork.observed + pause
        let suffix := if !sampleNow then "" else if backend == "antigravity" then "?activity=agy" else "?activity=cpu"
        let jobStatus ← callRemoteNodeHttpOpt relayHub? mc? effNodeId "GET" s!"/jobs/{jobId}{suffix}" none #[] 12000
        let nowSec ← nowEpoch
        let nowIso := formatEpochIso8601Utc nowSec
        let transientErr? : Option String :=
          if cancelSent then none else match jobStatus with
          | .error netErr => some netErr
          | .ok (404, bodyTxt, _, _, _) =>
            if bodyTxt.trimAscii.toString == "job not found" then none
            else some s!"unexpected_404:{(bodyTxt.trimAscii.toString.take 120).toString}"
          | .ok (jStatus, _, _, _, _) =>
            if jStatus < 200 || jStatus ≥ 300 then some s!"http_{jStatus}" else none
        let lostReason? ← if cancelSent then pure none else match jobStatus with
          | .ok (404, bodyTxt, _, _, _) =>
            if bodyTxt.trimAscii.toString == "job not found" then
              pure (some "remote_job_missing_on_node")
            else
              pure (if ← verifiedManagedWorkerLoss mc? effNodeId then some "managed_worker_lost" else none)
          | _ =>
            if transientErr?.isSome then
              pure (if ← verifiedManagedWorkerLoss mc? effNodeId then some "managed_worker_lost" else none)
            else pure none
        if let some reason := lostReason? then
          -- A replaced or stopped turn must not write into the transcript of the one after it.
          if ← pollerOwnsGeneration then acc ← saveThought store broadcastHub? missionId acc true
          let .ok changed ← settleLostRemoteJob store missionId jobId reason nowIso capturedGen | do
            IO.sleep 2000
            continue
          if changed then
            if let some ref := proxyRoute? then revokeSingleMissionProxyToken store ref
            emitMissionEventAndBroadcast store broadcastHub? missionId "mission_status_changed"
              (renderCompact (.obj #[("status", .str "interrupted"), ("reason", .str reason)])) nowIso
          break
        if let some netErr := transientErr? then
          consecNetErrors := consecNetErrors + 1
          let errStartSec := firstNetErrSec?.getD nowSec
          if firstNetErrSec?.isNone then firstNetErrSec? := some nowSec
          -- Losing observation (transport error or transient HTTP 5xx/proxy error) is not
          -- terminal evidence: the node may still be executing. Record unreachability
          -- durably, keep the turn owned and keep observing (`FLT-06`).
          if consecNetErrors ≥ 60 then
            discard <| execParamQuery store.missionsDb
              ("UPDATE remote_node_jobs SET state='unreachable', updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedOrStoppingSql ++ ";")
              #[jobId, nowIso]
            discard <| execParamQuery store.projectsDb
              ("UPDATE remote_jobs SET state='unreachable', heartbeat_at=?2, updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedOrStoppingSql ++ ";")
              #[jobId, nowIso]
            if !unreachableNotified && nowSec ≥ errStartSec + hangGraceSecs && (← pollerOwnsGeneration) then
              -- When the static-node API monitor already flagged this node as hung (`strikes >= 2`),
              -- suppress the generic unreachable error. When `strikes == 1`, defer so the next
              -- monitor tick can either confirm the hang or clear it if ping fails.
              let hangStrikes : Nat ← try
                  match ← execParamQuery store.missionsDb
                      "SELECT strikes FROM node_api_hangs WHERE node_id=?1 LIMIT 1;"
                      #[effNodeId.trimAscii.toString.toLower] with
                  | .ok rows => pure (if rows.size > 1 then cellNat rows[1]! 0 else 0)
                  | .error _ => pure 0
                catch _ => pure 0
              if hangStrikes ≥ 2 then
                unreachableNotified := true
              else if hangStrikes == 1 then
                pure ()
              else
                unreachableNotified := true
                recordTurnDiagnostic store broadcastHub? missionId retryTurn
                  (renderCompact (.obj #[("message", .str s!"Lost contact with remote node `{effNodeId}`; the turn remains owned and will reconcile when the node is reachable: {netErr}")])) nowIso
            IO.sleep 2000
        else
          -- A confirmed POST is terminal evidence even if the follow-up GET
          -- fails or the job has already been purged. Keep any available detail.
          let details? := match jobStatus with
            | .ok (st, _, data?, _, _) => if 200 ≤ st && st < 300 then some (data?.getD (.obj #[])) else none
            | .error _ => none
          if cancelSent || details?.isSome then
            consecNetErrors := 0
            firstNetErrSec? := none
            unreachableNotified := false
            let jv := details?.getD (.obj #[])
            let rawJState := ((jv.fieldStr? "state").getD "running").trimAscii.toString.toLower
            let jState :=
              if cancelSent || rawJState == "canceled" || rawJState == "aborted" then "cancelled"
              else if rawJState == "completed" || rawJState == "terminal" then "succeeded"
              else rawJState
            let terminal := ["succeeded", "failed", "cancelled", "lost"].contains jState
            if terminal then
              if let some ref := proxyRoute? then revokeSingleMissionProxyToken store ref
            let mut finalDrained := false
            let ownsNow ← pollerOwnsGeneration
            if terminal && ownsNow then
              -- Confirm EOF after the terminal status. Yield to another bounded poll
              -- if a well-formed, advancing window still has unpublished bytes.
              let mut backlog := false
              let budget := if isGoal && jState == "succeeded" then 8 else 1
              for _ in [:budget] do
                let .ok (st, _, some page, _, _) ← callRemoteNodeHttpOpt relayHub? mc? effNodeId "GET" s!"/jobs/{jobId}/log?offset={offset}&max_bytes=262144" none #[] 10000
                  | break
                if st < 200 || st ≥ 300 then break
                let some chunk := page.fieldStr? "data" | break
                let some nextOff := page.fieldNat? "next_offset" | break
                let some logLen := page.fieldNat? "log_len" | break
                if page.fieldNat? "offset" != some offset || !validRemoteLogWindow offset nextOff logLen chunk ||
                    (nextOff != logLen && !canCheckpointRemotePage offset nextOff chunk) then
                  evidenceIntact := false
                  backlog := false
                  break
                let eof := nextOff == logLen
                backlog := !eof && nextOff > offset
                let (next, rem) ← consumeRemoteLogPage store broadcastHub? backend missionId jobId goalJobId? acc lineRem chunk nextOff eof capturedGen evidenceIntact
                acc := next
                lineRem := rem
                offset := nextOff
                if eof then
                  -- Legacy nodes can report a zero-length window on an I/O error.
                  finalDrained := evidenceIntact && logLen > 0
                unless backlog do break
              if backlog && !cancelSent then
                terminalReadFailures := 0
                continue
              -- A transient read failure after a successful exit must not close
              -- a recoverable run. Retry the same offset on later poll ticks,
              -- rechecking cancellation and ownership before every attempt.
              if jState == "succeeded" && !cancelSent && evidenceIntact && !finalDrained &&
                  terminalReadFailures < 3 then
                terminalReadFailures := terminalReadFailures + 1
                continue
              -- The last read can fail, for example after a cancel. Keep what was streamed.
              acc ← saveThought store broadcastHub? missionId acc true
            discard <| execParamQuery store.missionsDb
              ("UPDATE mission_runs SET updated_at=?2 WHERE mission_id=?1 AND remote_job_id=?3 AND generation=CAST(?4 AS INTEGER) AND execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ ";")
              #[missionId, nowIso, jobId, s!"{capturedGen}"]
            -- Do not overwrite durable `cancel_requested` with `running` while a cancel retry is still pending.
            discard <| execParamQuery store.missionsDb
              ("UPDATE remote_node_jobs SET state=?2, updated_at=?3 WHERE job_id=?1 " ++
               "AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ " " ++
               "AND (state<>'cancel_requested' OR ?2 IN " ++ Orb.States.JobState.settledSql ++ ");")
              #[jobId, jState, nowIso]
            discard <| execParamQuery store.projectsDb
              ("UPDATE remote_jobs SET state=?2, heartbeat_at=?3, " ++
               "finished_at=CASE WHEN ?2 IN " ++ Orb.States.JobState.settledSql ++ " THEN ?3 ELSE finished_at END, updated_at=?3 " ++
               "WHERE job_id=?1 AND (state<>'cancel_requested' OR ?2 IN " ++ Orb.States.JobState.settledSql ++ ");")
              #[jobId, jState, nowIso]
            let confirmedRunning := jState == "running" && (jv.fieldStr? "state").isSome
            if jState == "queued" && ownsNow && nowSec ≥ previousWork.observed + 60 then
              let sample : JobActivitySample := { observed := nowSec }
              discard <| noteQuietPoll store missionId jobId jState previousWork sample
              previousWork := sample
            if confirmedRunning && ownsNow then
              let (route?, next) ← observePolledProxy store missionId jobId capturedGen nowSec jv proxyRoute? nextProxyObservation
              proxyRoute? := route?
              nextProxyObservation := next
              if sampleNow && runningProxyReceipt missionId jobId jv then
                let sample : JobActivitySample := {
                  observed := nowSec
                  cpuUsec? := jv.fieldNat? "cpu_usage_usec"
                  transcript := (jv.fieldNat? "subagent_transcript_epoch").getD 0
                }
                if let some label ← noteQuietPoll store missionId jobId jState previousWork sample (awaitingBackground acc) then
                  if nowSec ≥ lastHint + 60 then
                    emitMissionPresentationNotice store missionId "mission_activity" (activity? := some label)
                    lastHint := nowSec
                previousWork := sample
            -- Presentation only. Never count HTTP headers, retries or worker heartbeats as output.
            if confirmedRunning && ownsNow && initialOffset == 0 && !acc.sawActivity &&
                !cancelSent && nowSec ≥ nextInferenceHint then
              nextInferenceHint := nowSec + 10
              let hint ← readInferenceLabel store missionId capturedGen.toNat
              if !hint.isEmpty then
                emitMissionPresentationNotice store missionId "mission_activity" (activity? := some hint)
            firstOutputDeadline? := firstOutputDeadline firstOutputDeadline? confirmedRunning nowSec firstEventSecs.toUInt64
            if initialOffset == 0 && !acc.sawActivity && firstOutputDeadline?.any (nowSec ≥ ·) then
              -- This is intent only. The ordinary poller retries transport until
              -- the node confirms cancellation or reports its actual terminal state.
              if let .ok _ ← claimOwnedRemoteStop store missionId jobId capturedGen.toNat nowIso true then
                let hint ← readInferenceLabel store missionId capturedGen.toNat
                let cause := if hint.startsWith "Provider returned HTTP" then hint ++ ". " else ""
                recordTurnDiagnostic store broadcastHub? missionId retryTurn
                  (renderCompact (.obj #[("message", .str s!"{cause}{backend} produced no output for {firstEventSecs / 60} min. Stop requested.")])) nowIso
            else if terminal then
              let nowSec ← nowEpoch
              let nowIso := formatEpochIso8601Utc nowSec
              keepRunning := false
              -- Older Pi nodes exit zero even when agent_end reports an empty output-limit stop.
              -- The job ledger above records the process receipt; the turn follows the harness outcome.
              let piLimit := backend == "pi" && acc.lastError? == some OrbBin.ClaudeControl.piOutputLimitError
              let turnState := if jState == "succeeded" && piLimit then "failed" else jState
              let codexCrash := codexCrashReceipt backend turnState jv
              let termReason :=
                if workerRestartReceipt turnState jv then "remote_node_restarted"
                else if codexCrash then OrbBin.ClaudeControl.codexCrashVerdict.2
                else if turnState == "succeeded" then "completed"
                else if turnState == "cancelled" then "cancelled"
                else if turnState == "failed" && piLimit then "pi_output_limit"
                else "remote_job_failed"
              -- Keep a successful run reattachable until status and notice commit.
              -- A process receipt by itself says nothing about answer durability.
              let closeRun := withImmediateTx store.missionsDb
                (closeRemoteRunUnlocked store missionId jobId capturedGen termReason nowIso)

              -- Re-verify generation ownership BEFORE mutating mission transcript, retries, or queue (`FLT-07`)
              let mut curRunGen : UInt64 := 0
              let mut mRec? : Option MissionRecord := none
              let mut curSid? : Option String := acc.sessionId?
              if let some mr ← getMission? store missionId then
                mRec? := some mr
                curRunGen := mr.runGeneration
              let retire := retryAnswerWrite
                (retireSupersededRemoteTurn store missionId jobId capturedGen termReason nowIso)
              if mRec?.isNone then break
              if curRunGen != capturedGen then
                discard <| retire
                break
              let writeUsage : Bool → IO (Except String Unit) := fun cancelled => do
                unless proxyRoute? == some "" do return .ok ()
                let bLow := backend.trimAscii.toString.toLower
                -- A partial agy page may precede the conversation identifier.
                -- Do not commit its cumulative counters as an anonymous turn.
                if ["agy","antigravity"].contains bLow && !finalDrained && (acc.sessionId?.getD "").isEmpty then
                  return .ok ()
                let normHarness := if bLow == "claude" then "claudecode" else bLow
                let effModel :=
                  (acc.model?.orElse fun _ =>
                    (mRec?.map fun r => r.modelOverride.trimAscii.toString).filter (!·.isEmpty)).getD ""
                recordRemoteNativeUsageUnlocked store jobId capturedGen cancelled nowSec normHarness effModel missionId
                  ((mRec?.map MissionRecord.parentMissionId).getD "") ((mRec?.map MissionRecord.modelOverride).getD "")
                  (acc.inputTokens?.getD 0).toNat (acc.outputTokens?.getD 0).toNat (acc.cacheReadTokens?.getD 0).toNat
                  (ownerUserId := (mRec?.map MissionRecord.ownerUserId).getD "")
                  (conversationId := acc.sessionId?.getD "")
              -- Charge before any non-cancel settlement. A concurrent MCP stop
              -- may have closed this exact job while the terminal GET was in flight.
              -- Its receipt admits accounting only, never further mission effects.
              let mut usageFenced := false
              if turnState != "cancelled" && proxyRoute? == some "" then
                let charge := withImmediateTx store.missionsDb do
                  match ← writeUsage false with
                  | .error "event_generation_fenced" => writeUsage true
                  | other => pure other
                match ← awaitRemoteUsage store charge with
                | .ok _ => pure ()
                | .error "event_generation_fenced" =>
                  -- An owner change can fence billing even for a live run.
                  usageFenced := true
                | .error _ =>
                  IO.eprintln "[orb-core] native usage write failed, run retained for recovery"
                  break
              if turnState != "cancelled" then
                match ← retryAnswerWrite (withImmediateTx store.missionsDb
                    (checkAnswerOwner store missionId jobId capturedGen)) with
                | .ok _ => if usageFenced then break
                | .error "event_generation_fenced" =>
                  discard <| retire
                  break
                | .error _ =>
                  IO.eprintln "[orb-core] remote ownership check failed, run retained for recovery"
                  break
              -- The log may start mid-JSON. Never let a stale protocol error or a
              -- fragment of a tool result override the process receipt.
              if termReason == "remote_node_restarted" then acc := { acc with lastError? := jv.fieldStr? "error" }
              else if codexCrash then acc := { acc with lastError? := some OrbBin.ClaudeControl.codexCrashMessage }
              let logTail := if codexCrash then "" else missionLogTail backend ((jv.fieldStr? "log_tail").getD "")
              let nodeErr? := ((jv.fieldStr? "error").filter (!·.trimAscii.toString.isEmpty)).map fun msg =>
                let msg := remoteExitError backend msg logTail
                if backend == "antigravity" then (OrbBin.ClaudeControl.antigravityAccountError? msg).getD msg else msg
              let planErr? := if turnState == "succeeded" then none
                else some ((acc.lastError?.orElse (fun _ => nodeErr?)).getD logTail)
              -- Gate cancellation before mission-scoped lease and usage effects.
              -- A stale cancellation still retires its own row inside the fence.
              if turnState == "cancelled" then
                let .ok trRows ← execParamQuery store.missionsDb
                    "SELECT COALESCE(terminal_reason,'') FROM missions WHERE id=?1 LIMIT 1;" #[missionId]
                  | break
                let provider := (trRows.size > 1 && cell trRows[1]! 0 == "provider_error") ||
                  nodeErr? == some "provider_error"
                match ← retryAnswerWrite (applyLateRemoteCancelFence store broadcastHub? missionId jobId
                    (if provider then "interrupted" else "cancelled")
                    (if provider then "provider_error" else "cancelled") acc.text nowIso capturedGen.toNat (writeUsage true)
                    (planFailure? := planErr?.map fun err => (err, nowSec.toNat))
                    (recoverCheckpointedUsage := false)) with
                | .ok true => pure ()
                | .ok false =>
                  -- MCP or startup can have already settled this exact job.
                  -- Only that receipt permits the remaining usage effects.
                  let .ok settled ← execParamQuery store.missionsDb
                      settledCancellationSql
                      #[missionId, toString capturedGen, jobId] | break
                  if settled.size != 2 then break
                  if let .error _ ← retryAnswerWrite (withImmediateTx store.missionsDb (writeUsage true)) then
                    IO.eprintln "[orb-core] already settled usage write refused or failed"
                | .error _ =>
                  IO.eprintln "[orb-core] cancellation write failed, run retained for recovery"
                  break
              let endedPlanLease? ← if turnState == "cancelled" then pure none else
                OrbCore.GoogleAiPlanAccounts.finish store.rootDir missionId planErr? nowSec.toNat (jobId := jobId)
              -- Refused on its sign-in before any output: rerun at once on the next account (or
              -- fall through to the next routed model for a promoted chain like `builtin/smart`).
              let readOnlyRetry ←
                if endedPlanLease?.isSome && backend == "opencode" && finalDrained &&
                    acc.sawTool && acc.text.isEmpty &&
                    (OrbBin.GoogleAiPlan.classify? planErr?).any (fun outcome => outcome.1 == .monthly) then
                  planLookupReplayAllowed store missionId (acc.planLookups?.getD 0)
                else pure false
              let planProduced := !readOnlyRetry && (acc.sawTool || !acc.text.isEmpty || (← turnProducedOutput store missionId))
              let hold? := if turnState == "failed" then
                  (nodeErr?.bind OrbCore.ErrorClass.interventionReason?).orElse fun _ =>
                    acc.lastError?.bind OrbCore.ErrorClass.interventionReason?
                else none
              let planVerdict? ←
                if codexCrash || hold?.isSome || turnState == "succeeded" || turnState == "cancelled" then pure none
                else settlePlanFailover store coreWorkDir missionId nowIso nowSec planErr? planProduced endedPlanLease?.isSome retryTurn
              let exitCode := (jv.fieldInt? "exit_code").getD (if turnState == "succeeded" then 0 else 1)
              let finalText :=
                if !acc.text.trimAscii.toString.isEmpty then acc.text
                else if turnState == "succeeded" && !logTail.trimAscii.toString.isEmpty &&
                        backend != "opencode" && backend != "pi" && backend != "claudecode" && backend != "claude" && backend != "codex" && backend != "antigravity" then
                  logTail.trimAscii.toString
                else ""
              let finalText ← if isGoal && backend == "codex" && turnState == "succeeded" then
                codexGoalFinalText store missionId jobId finalText else pure finalText
              let mut answerSeq? : Option UInt64 := none
              if turnState == "succeeded" && finalDrained && !finalText.isEmpty then
                match ← retryAnswerWrite (saveRemoteAnswer store broadcastHub? missionId jobId finalText nowIso capturedGen) with
                | .ok seq => answerSeq? := some seq
                | .error "event_generation_fenced" =>
                  discard <| closeRun
                  break
                | .error _ =>
                  IO.eprintln "[orb-core] final answer write failed, run retained for recovery"
                  break
              else if turnState != "succeeded" && turnState != "cancelled" && planVerdict?.isNone then
                let errMsg :=
                  acc.lastError?
                    |>.orElse (fun _ => nodeErr?)
                    |>.getD (if !logTail.trimAscii.toString.isEmpty then (logTail.trimAscii.toString.take 600).toString
                             else s!"Remote job `{jobId}` {turnState} (exit_code={exitCode})")
                let diagnostic := if codexCrash then OrbBin.ClaudeControl.codexCrashPayload
                  else turnErrorPayload backend errMsg agyAcctId?
                recordTurnDiagnostic store broadcastHub? missionId retryTurn (renderCompact diagnostic) nowIso
              if let some why := planVerdict?.bind (·.2) then
                recordTurnDiagnostic store broadcastHub? missionId retryTurn
                  (renderCompact (.obj #[("message", .str why), ("code", .str "google_ai_plan_unavailable")])) nowIso
              if curSid?.isNone then
                if let .ok sRows ← execParamQuery store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[missionId] then
                  if sRows.size > 1 then
                    let s := (cell sRows[1]! 0).trimAscii.toString
                    if !s.isEmpty then curSid? := some s

              if let some tSink := sup.telemetrySink? then
                let bLow := backend.trimAscii.toString.toLower
                let normHarness := if bLow == "claude" then "claudecode" else bLow
                let effModel? :=
                  acc.model?.orElse fun _ =>
                    (mRec?.map (·.modelOverride.trimAscii.toString)).filter (!·.isEmpty)
                let ownerUid? := (mRec?.map (·.ownerUserId.trimAscii.toString)).filter (!·.isEmpty)
                let ownerUser? ← match ownerUid? with
                  | some uid => getUserById? store uid
                  | none => pure none
                let ownerUname? := (ownerUser?.map (·.username.trimAscii.toString)).filter (!·.isEmpty)
                let turnUsage : TurnUsageTelemetry := {
                  harness          := normHarness
                  model?           := effModel?
                  inputTokens?     := acc.inputTokens?
                  outputTokens?    := acc.outputTokens?
                  cacheReadTokens? := acc.cacheReadTokens?
                  costCents        := (mRec?.map (·.totalCostCents)).getD 0
                  interrupted      := turnState != "succeeded"
                }
                observeControlTurnFinished tSink missionId turnUsage ownerUid? ownerUname? nowSec
              if turnState == "cancelled" then break
              let nextQueued? ←
                if codexCrash || hold?.isSome || (backend == "antigravity" && (planErr?.bind antigravityFailureParkSecs?).isSome) ||
                    !(← pollerOwnsGeneration) || (turnState == "succeeded" && !finalDrained) then pure none
                else if ← waitingForDisk sup missionId effNodeId (← diskClock) then pure none
                else claimNextQueuedFollowup? store missionId curRunGen nowIso
              match nextQueued?, mRec? with
              | some (qUid, nextMsgId, nextPrompt), some mr =>
                if let .error _ ← retryAnswerWrite closeRun then
                  discard <| releaseClaimedQueueItem store qUid nextMsgId nowIso
                  break
                releasePolledJob sup jobId
                let mut effNextPrompt := nextPrompt
                let mut nextGoalDispatch? : Option (String × UInt64) := none
                let prevGoalMode := mr.goalMode
                let prevGoalObjective := mr.goalObjective
                let mut goalActivatedObj? : Option String := none
                let mut effGen := curRunGen
                if let some rawGoalObj := OrbCore.Cyber.parseGoalPrefix? nextPrompt then
                  let (cleanObj, skillSuffix) := splitSkillDirective rawGoalObj
                  if !cleanObj.isEmpty && RemoteGoal.supportsHarness mr.backend then
                    if let .ok (some nextGen) ← activateRemoteGoalOnMission store missionId cleanObj nowIso true then
                      effNextPrompt := remoteGoalPrompt cleanObj ++ skillSuffix
                      nextGoalDispatch? := some ("", nextGen)
                      goalActivatedObj? := some cleanObj
                      effGen := nextGen
                let followSpec : RemoteTurnSpec := {
                  missionId        := missionId
                  targetNodeId     := effNodeId
                  backend          := mr.backend
                  modelOverride    := mr.modelOverride
                  modelEffort      := mr.modelEffort
                  workingDirectory := mr.workingDirectory
                  project          := mr.project
                  ownerUserId      := mr.ownerUserId
                  authorityMode    := mr.authorityMode
                  placementKind    := mr.placementKind
                  reservedDiskGib  := mr.reservedDiskGib
                  tagsJson         := mr.tagsJson
                  prompt               := effNextPrompt
                  resumeSessionId?     := curSid?
                  goalDispatch?        := nextGoalDispatch?
                  expectedGeneration?  := some effGen.toNat
                  allowFollowupHandoff := true
                }
                match ← submitRemoteMissionTurn store mc? relayHub? broadcastHub? sup coreWorkDir followSpec nowSec with
                | .ok _ =>
                  clearDiskWait sup missionId effNodeId
                  if let some cleanObj := goalActivatedObj? then
                    emitMissionEventAndBroadcast store broadcastHub? missionId "goal_status"
                      (renderCompact (.obj #[("status", .str "active"), ("objective", .str cleanObj),
                        ("iteration", .num "0"), ("reason", .str "remote_goal_started")])) nowIso
                  -- Carry the queue message id: clients retire the queued card of this exact
                  -- message when its delivered `user_message` (same `id`) lands in the transcript.
                  let evSeq ← emitMissionEventAndBroadcastSeq store broadcastHub? missionId "user_message"
                    (renderCompact (.obj #[("type", .str "user_message"), ("id", .str nextMsgId), ("content", .str nextPrompt), ("source", .str "queue")])) nowIso
                  let seqStr := if evSeq > 0 then s!"{evSeq}" else "1"
                  let committedGen ← currentMissionRunGen store missionId effGen
                  if committedGen != curRunGen then
                    syncClaimedQueueGeneration store qUid nextMsgId committedGen
                  match ← stepQueueItem store qUid nextMsgId 1 s!"{committedGen}" s!"{store.bootEpoch}" seqStr nowIso with
                  | .ok (.ok _) => pure ()
                  | .ok .notFound =>
                    IO.eprintln s!"[orb-core] queue confirmDelivered missing row for {missionId}/{nextMsgId}"
                  | .ok (.rejected r) =>
                    IO.eprintln s!"[orb-core] queue confirmDelivered rejected for {missionId}/{nextMsgId}: {r}"
                  | .error e =>
                    IO.eprintln s!"[orb-core] queue confirmDelivered failed for {missionId}/{nextMsgId}: {e}"
                | .error dispErr =>
                  let notice? ← queueNotice? sup missionId effNodeId dispErr (← diskClock)
                  if dispErr.startsWith "remote_dispatch_uncertain:" || dispErr.startsWith "remote_accept_persist_failed:" then
                    if let some cleanObj := goalActivatedObj? then
                      emitMissionEventAndBroadcast store broadcastHub? missionId "goal_status"
                        (renderCompact (.obj #[("status", .str "active"), ("objective", .str cleanObj),
                          ("iteration", .num "0"), ("reason", .str "remote_goal_started")])) nowIso
                    if effGen != curRunGen then
                      syncClaimedQueueGeneration store qUid nextMsgId effGen
                    discard <| stepQueueItem store qUid nextMsgId 3 s!"{effGen}" s!"{store.bootEpoch}" "1" nowIso 1 0
                  else
                    if goalActivatedObj?.isSome then
                      discard <| execParamQuery store.missionsDb
                        ("UPDATE missions SET goal_mode=CAST(?2 AS INTEGER), goal_objective=?3, status='awaiting_user', " ++
                         "terminal_reason='queue_dispatch_retry', state_revision=state_revision+1, updated_at=?4 " ++
                         "WHERE id=?1 AND run_generation=CAST(?5 AS INTEGER);")
                        #[missionId, if prevGoalMode then "1" else "0", prevGoalObjective, nowIso, s!"{effGen}"]
                    else
                      discard <| execParamQuery store.missionsDb
                        "UPDATE missions SET status='awaiting_user', terminal_reason='queue_dispatch_retry', state_revision=state_revision+1, updated_at=?2 WHERE id=?1 AND run_generation=CAST(?3 AS INTEGER) AND status IN ('active','pending');"
                        #[missionId, nowIso, s!"{effGen}"]
                    discard <| releaseClaimedQueueItem store qUid nextMsgId nowIso
                  -- Known capacity refusals leave the message queued.
                  if let some notice := notice? then
                    emitMissionEventAndBroadcast store broadcastHub? missionId "error"
                      (renderCompact (.obj #[("message", .str notice)])) nowIso
                if backend == "antigravity" then clearAntigravityTurn sup.providerHub? missionId jobId
                return ()
              | _, _ =>
                if !(← pollerOwnsGeneration) then break
                if turnState == "succeeded" then
                  if let some goal := (mRec?.filter (·.goalMode)).map (·.goalObjective) then
                    match ← retryAnswerWrite (settleRemoteAnswer store broadcastHub? missionId jobId capturedGen nowSec
                        "" "" finalText answerSeq? finalDrained acc.sawTool
                        (some (goal, curSid?.any (resumableGoalSession backend)))) with
                    | .ok (_, reason, iteration) =>
                      let phase := if reason == "remote_goal_complete" then "complete"
                        else if reason == "remote_goal_continuation" || reason == "awaiting_wakeup" then "active"
                        else "blocked"
                      emitMissionEventAndBroadcast store broadcastHub? missionId
                        (if reason == "remote_goal_continuation" then "goal_iteration" else "goal_status")
                        (renderCompact (.obj #[("status", .str phase), ("objective", .str goal),
                          ("iteration", .num s!"{iteration}"), ("reason", .str reason)])) nowIso
                    | .error "event_generation_fenced" => discard <| closeRun
                    | .error _ =>
                      IO.eprintln "[orb-core] goal settlement write failed, run retained for recovery"
                    break
                -- Check if mission has an armed wakeup continuation (`phase = 1`):
                -- `verifyWakeupContinuationAdmit` (`op=2`) requires `ownerTerminal == 0 && ownerBusy == 0` (`awaiting_user`).
                let mut armedWakeups : Nat := 0
                let mut decisionArmed := false
                if let .ok cRows ← execParamQuery store.missionsDb
                    ("SELECT COUNT(*),COUNT(CASE WHEN source='user-decision' AND run_generation=CAST(?2 AS INTEGER) THEN 1 END) " ++
                     "FROM mission_continuations WHERE mission_id=?1 AND phase=1;") #[missionId, toString capturedGen] then
                  if cRows.size > 1 then
                    armedWakeups := cellNat cRows[1]! 0
                    -- The decision count is a subset of armedWakeups in this same
                    -- snapshot. An armed decision always leads to awaiting_user.
                    decisionArmed := armedWakeups > 0 && cellNat cRows[1]! 1 > 0
                -- A "succeeded" job with no text and no tool call did no work.
                let emptyVerdict? ←
                  if turnState == "succeeded" && finalDrained && finalText.isEmpty && !decisionArmed && (← pollerOwnsGeneration) then
                    settleEmptyTurn store broadcastHub? missionId nowIso nowSec retryTurn
                  else pure none
                let transientErrHint? :=
                  match acc.lastError? with
                  | some e => some e
                  | none =>
                    match nodeErr? with
                    | some e => some e
                    | none =>
                      if !logTail.trimAscii.toString.isEmpty then some ((logTail.trimAscii.toString.take 600).toString) else none
                if backend == "antigravity" then
                  clearAntigravityTurn sup.providerHub? missionId jobId
                let agyQuotaVerdict? ←
                  if backend == "antigravity" && hold?.isNone && turnState != "succeeded" && turnState != "cancelled" && (← pollerOwnsGeneration) then
                    settleAntigravityQuotaFailover store sup.providerHub? broadcastHub? coreWorkDir missionId nowIso nowSec retryTurn transientErrHint? agyAcctId? agyOauthFile?
                      (allowVpn := !effNodeId.startsWith "managed-" && sup.vpnPool?.isSome && sup.vpnMeshRelayUrl?.isSome)
                  else pure none
                let transientVerdict? ←
                  -- No exit receipt can prove the last command had no effects.
                  -- Do not consult a previous transient error for this crash.
                  if codexCrash then pure (some OrbBin.ClaudeControl.codexCrashVerdict)
                  else if let some reason := hold? then pure (some ("blocked", reason))
                  else if let some (planStatus, _) := planVerdict? then
                    pure (some (planStatus, if planStatus == "failed" then "google_ai_plan_unavailable" else "google_ai_plan_failover"))
                  else if let some v := agyQuotaVerdict? then pure (some v)
                  else if turnState != "succeeded" && turnState != "cancelled" && (← pollerOwnsGeneration) then
                    -- The kill receipt outranks an earlier harness error that carries no known code.
                    let killed? := nodeErr?.filter (classifyTransientTurnFailureText? · == some .harnessExited)
                    let known := (acc.lastError?.bind OrbCore.ErrorClass.classifyText?).isSome
                    settleTransientTurnFailure store broadcastHub? missionId nowIso nowSec retryTurn
                      (if known then transientErrHint? else killed?.orElse fun _ => transientErrHint?)
                  else pure none
                let incomplete := turnState == "succeeded" &&
                  (!finalDrained || (finalText.isEmpty && !acc.sawTool && emptyVerdict?.isNone && !decisionArmed))
                let nextMissionStatus :=
                  if incomplete then "interrupted"
                  else if let some verdict := emptyVerdict? then verdict
                  else if let some (tStatus, _) := transientVerdict? then tStatus
                  else if turnState == "succeeded" then
                    if armedWakeups > 0 then "awaiting_user" else "completed"
                  else "failed"
                let nextTermReason :=
                  if incomplete then "remote_answer_incomplete"
                  else if emptyVerdict?.isSome then (if nextMissionStatus == "failed" then "empty_turn" else "empty_turn_retry")
                  else if let some (_, tReason) := transientVerdict? then tReason
                  else if nextMissionStatus == "awaiting_user" then "awaiting_wakeup"
                  else termReason
                -- Only the observer that owns the current generation may settle
                -- the mission. A stale poller still closes its own job ledger,
                -- but cannot overwrite a newer turn's status or an already-settled turn.
                match ← retryAnswerWrite (settleRemoteAnswer store broadcastHub? missionId jobId capturedGen nowSec
                    nextMissionStatus nextTermReason finalText answerSeq? finalDrained
                    (turnState == "succeeded" && acc.sawTool) (retryOwner? := some retryTurn.owner)) with
                | .ok _ => pure ()
                | .error "event_generation_fenced" => discard <| closeRun
                | .error _ =>
                  IO.eprintln "[orb-core] settlement write failed, run retained for recovery"
    if backend == "antigravity" then clearAntigravityTurn sup.providerHub? missionId jobId
    releasePolledJob sup jobId

/-- Submit an asynchronous harness turn to `OrbNode` (`POST /jobs`), persist `mission_runs` + `remote_node_jobs`,
    transition `missions.status = 'active'`, and launch the live streaming poller. -/
partial def submitRemoteMissionTurn
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (sup : RemoteJobSupervisor)
    (coreWorkDir : String)
    (spec : RemoteTurnSpec)
    (nowSec : UInt64) : IO (Except String String) := do
  let effTarget ← match ← resolveConcreteRemoteTargetNode mc? spec.targetNodeId (some (store, spec.missionId)) with
    | .ok n => pure n
    | .error e => return .error e

  -- Resolve node auth `(leaseNodeId, nodeSecret)` so we can sign the HMAC `job:submit` lease token
  if let some cause ← nodeApiHangCause? store effTarget then return .error cause
  let (_, staticNodes) ← loadStaticRemoteNodes
  let spec ← match ← bindRemoteTurnOwner store mc? spec effTarget staticNodes with
    | .ok owned => pure owned
    | .error error => return .error error
  unless (← NativeCanary.load).permitsNode effTarget spec.ownerUserId do return .error "node_owner_required"
  if let some owner ← nativeNodeOwner? store staticNodes effTarget then
    if owner.isEmpty || spec.ownerUserId != owner then return .error "node_owner_required"
    return .error (← nativeOwnerLaunchBlock store effTarget owner)
  let (leaseNodeId, nodeSecret) ← do
    if let some sn := staticNodes.find? (fun n => n.id == effTarget) then
      let some tok ← resolveStaticNodeToken? sn
        | return .error s!"remote node `{sn.id}` has no token in `{sn.tokenEnv}`"
      pure (sn.id, tok)
    else
      let some mc := mc?
        | return .error s!"unknown remote node `{effTarget}`"
      let some mid ← resolveManagedMachineId? mc effTarget
        | return .error s!"unknown remote node `{effTarget}`"
      if let some (_, slice) ← getManagedMachine? mc mid then
        if let some refusal := managedDispatchRefusal? mid slice.phaseCode then return .error refusal
      let some (nid, ntok) ← getManagedNodeAuth? mc mid
        | return .error s!"managed node `{mid}` has no enrolled token"
      pure (nid, ntok)

  let jobId ← newUuidV4
  let prep ← match ← prepareRemoteHarnessCommand store mc? relayHub? sup coreWorkDir effTarget jobId spec nowSec with
    | .ok p => pure p
    | .error e =>
      if spec.backend == "antigravity" then
        if let some due := quotaWakeEpoch? e then
          return ← parkUndeliveredTurn store spec due nowSec
        clearAntigravityTurn sup.providerHub? spec.missionId jobId
      return .error e

  -- Only definite refusals release the grant. An ambiguous POST can still be running.
  let rejected : IO Unit := do
    if prep.antigravityAccountId?.isSome then clearAntigravityTurn sup.providerHub? spec.missionId jobId
    if prep.envPairs.any (·.1 == "ORB_PLAN_LEASE") then
      OrbCore.GoogleAiPlanAccounts.abandonRemoteTurn store.rootDir spec.missionId jobId
    if !prep.proxyToken.isEmpty then revokeSingleMissionProxyToken store prep.proxyToken
  -- The original job identity is minted before the node can accept work so the
  -- lease and payload refer to one id. It is persisted durably immediately
  -- before the POST, after every local validation has passed.
  let ownerUser? ← if spec.ownerUserId.isEmpty then pure none else getUserById? store spec.ownerUserId
  unless spec.ownerUserId.isEmpty || (ownerUser?.map (fun u => !u.disabled)).getD false do
    rejected
    return .error "remote_owner_unavailable"
  let callerRole :=
    match ownerUser? with
    | some u => if u.role == "member" then "member" else "admin"
    | none   => "admin"
  let unixUser? :=
    ownerUser?.bind fun u =>
      (u.unixUsername?.map (·.trimAscii.toString)).filter (!·.isEmpty)
  let leaseExpires := nowSec + submissionLeaseSecs
  let leaseTok := signRemoteNodeLeaseToken nodeSecret spec.missionId leaseNodeId "job:submit" leaseExpires (some jobId) spec.ownerUserId callerRole unixUser?
  let envObj : JVal := .obj (prep.envPairs.map fun (k, v) => (k, .str v))
  let authArr : JVal := .arr (prep.managedAuth.map JVal.str)
  let compVal : JVal := match spec.companionOf? with | some c => .str c | none => .null
  let placeWire :=
    if spec.placementKind == "managed_vm" || spec.placementKind.startsWith "managed-" then "managed_vm"
    else if spec.placementKind == "remote" || spec.placementKind == "remote_node" then "remote"
    else "managed"
  let submitBody : JVal := .obj #[
    ("job_id", .str jobId),
    ("mission_id", .str spec.missionId),
    ("authority_mode", .str (if spec.authorityMode == "readonly" then "readonly" else "writer")),
    ("placement_kind", .str placeWire),
    ("reserved_disk_gib", JVal.uint64 (OrbCore.NodeLiveness.missionDiskGiB spec.reservedDiskGib)),
    ("lease_token", .str leaseTok),
    ("payload", .obj #[
      ("kind", .str "raw_command"),
      ("command", .str prep.command),
      ("managed_codex", .bool prep.managedCodex),
      ("side_question", .bool spec.sideQuestion),
      ("companion_of", compVal),
      ("coordinator_priority", .bool spec.coordinatorPrio),
      ("is_child_worker", .bool false),
      ("native_goal", .bool false),
      ("long_running", .bool true),
      ("env", envObj),
      ("managed_auth", authArr)
    ])
  ]

  -- A lost acceptance reply or a post-accept database failure is then an
  -- uncertain identity Core can probe and replay, never orphaned remote work.
  let submitNowIso := formatEpochIso8601Utc nowSec
  ensureDurableJobsTableLocal store
  let proxyTokSha := missionProxyTokenSha256 prep.proxyToken
  let preMeta := renderCompact (.obj #[
    ("backend", .str spec.backend),
    ("authority_mode", .str spec.authorityMode),
    ("side_question", .bool spec.sideQuestion),
    ("submit_lease_expires", JVal.uint64 leaseExpires),
    ("goal_generation", spec.goalDispatch?.map (fun g => JVal.uint64 g.2) |>.getD .null),
    ("goal_claim", spec.goalDispatch?.map (fun g => JVal.str g.1) |>.getD .null),
    ("wakeup_claim", spec.wakeupClaim?.map (fun c => .str c.id) |>.getD .null),
    ("wakeup_request", spec.wakeupClaim?.map (fun c => .str c.requestId) |>.getD .null),
    ("wakeup_generation", spec.wakeupClaim?.map (fun c => JVal.uint64 c.generation) |>.getD .null),
    ("wakeup_companions", spec.wakeupClaim?.map (fun c => .arr (c.companions.map fun (id, req) =>
      .obj #[("id", .str id), ("request", .str req)])) |>.getD .null),
    ("wakeup_lease_expires", if spec.wakeupClaim?.isSome then JVal.uint64 leaseExpires else .null),
    ("proxy_token_sha256", if proxyTokSha.isEmpty then .null else .str proxyTokSha),
    ("prompt_bytes", JVal.nat spec.prompt.utf8ByteSize)
  ])
  let intentRes ← match spec.goalDispatch? with
    | some (cid, gen) => withImmediateTx store.missionsDb do
      let query := execParamQueryUnlocked store.missionsDb
      if ← launchRevokedUnlocked store spec.missionId spec.authorityMode jobId then return .error "remote_authority_revoked"
      let .ok owners ← query ("SELECT COALESCE(m.status,''), COALESCE(m.run_generation,1) FROM missions m WHERE " ++ remoteGoalDispatchOwnerSql ++ ";")
        #[spec.missionId, s!"{gen}", if cid.isEmpty then "1" else "0"]
        | return .error "remote_goal_owner_read_failed"
      if owners.size ≤ 1 then return .error "remote_goal_dispatch_fenced"
      let mStatus := (cell owners[1]! 0).trimAscii.toString
      let mGen := cellNat owners[1]! 1
      let .ok liveGoal ← query
        ("SELECT job_id FROM remote_node_jobs WHERE mission_id=?1 AND state NOT IN " ++ Orb.States.JobState.allowsNewJobSql ++ " LIMIT 1;")
        #[spec.missionId] | return .error "remote_inflight_read_failed"
      let activeJobId := if liveGoal.size > 1 then (cell liveGoal[1]! 0).trimAscii.toString else ""
      if !Orb.LifecycleEffectFence.admitRemoteDispatch mStatus activeJobId mGen gen.toNat then
        return .error "remote_goal_dispatch_fenced"
      if !cid.isEmpty then
        let .ok claimed ← query
          ("UPDATE mission_continuations SET job_id=?4 WHERE id=?1 AND mission_id=?2 AND phase=2 " ++
           "AND run_generation=CAST(?3 AS INTEGER) AND COALESCE(job_id,'')='' RETURNING id;")
          #[cid, spec.missionId, s!"{gen}", jobId] | return .error "remote_goal_claim_write_failed"
        if claimed.size ≤ 1 then return .error "remote_goal_dispatch_fenced"
      query
        ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
         "VALUES(?1,?2,?3,'submitting',?4,?5,?5);")
        #[jobId, spec.missionId, effTarget, preMeta, submitNowIso]
    | none => withImmediateTx store.missionsDb do
      let query := execParamQueryUnlocked store.missionsDb
      if ← launchRevokedUnlocked store spec.missionId spec.authorityMode jobId then return .error "remote_authority_revoked"
      if let some claim := spec.wakeupClaim? then
        let .ok mRows ← query
          "SELECT COALESCE(status,''), COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;"
          #[spec.missionId] | return .error "wakeup_mission_read_failed"
        if mRows.size ≤ 1 then return .error "wakeup_claim_fenced"
        let mStatus := (cell mRows[1]! 0).trimAscii.toString
        let mGen := cellNat mRows[1]! 1
        let .ok liveWake ← query
          ("SELECT job_id FROM remote_node_jobs WHERE mission_id=?1 AND state NOT IN " ++ Orb.States.JobState.allowsNewJobSql ++ " LIMIT 1;")
          #[spec.missionId] | return .error "remote_inflight_read_failed"
        let activeJobId := if liveWake.size > 1 then (cell liveWake[1]! 0).trimAscii.toString else ""
        if !Orb.LifecycleEffectFence.admitRemoteDispatch mStatus activeJobId mGen claim.generation.toNat then
          return .error "wakeup_claim_fenced"
        match ← verifyWakeupCompanionsOwnedUnlocked store.missionsDb spec.missionId claim.generation claim.companions with
        | .error e => return .error e
        | .ok false => return .error "wakeup_claim_fenced"
        | .ok true => pure ()
        let .ok rows ← query
          ("UPDATE mission_continuations SET dispatch_job_id=?5 WHERE id=?1 AND request_id=?2 AND mission_id=?3 " ++
           "AND phase=2 AND run_generation=CAST(?4 AS INTEGER) AND dispatch_job_id='' " ++
           "AND NOT EXISTS(SELECT 1 FROM remote_node_jobs WHERE mission_id=?3 AND state NOT IN " ++ Orb.States.JobState.allowsNewJobSql ++ ") " ++
           "RETURNING id;") #[claim.id, claim.requestId, spec.missionId, s!"{claim.generation}", jobId]
          | return .error "wakeup_claim_write_failed"
        if rows.size ≤ 1 then return .error "wakeup_claim_fenced"
        match ← remoteWakeupOwned store spec.missionId jobId claim with
        | .error e => return .error e
        | .ok false => return .error "wakeup_claim_fenced"
        | .ok true => pure ()
      else
        if let .error e ← admitOrdinaryTurnUnlocked store spec then return .error e
      query
        ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
         "VALUES(?1,?2,?3,'submitting',COALESCE((SELECT json_set(?4,'$.completed_goal_generation',run_generation, " ++
         "'$.completed_goal_job',placement_job_id,'$.terminal_goal_reason',terminal_reason,'$.completed_goal_lease_expires',CAST(?6 AS INTEGER)) FROM missions " ++
         "WHERE id=?2 AND ((status='completed' AND terminal_reason='remote_goal_complete') OR (status='interrupted' AND terminal_reason='remote_goal_stopped'))),?4),?5,?5) " ++
         "ON CONFLICT(job_id) DO UPDATE SET state='submitting', node_id=excluded.node_id, updated_at=excluded.updated_at;")
        #[jobId, spec.missionId, effTarget, preMeta, submitNowIso, s!"{leaseExpires}"]
  match intentRes with
  | .error e =>
    rejected
    if e.startsWith "existing_uncertain_job:" then
      return .error s!"remote_dispatch_uncertain:{e}"
    if e.startsWith "existing_active_job:" then
      return .error s!"remote_dispatch_busy:{e}"
    return .error (if e == "remote_goal_dispatch_fenced" then e else s!"remote_launch_intent_failed:{e}")
  | .ok _ => pure ()

  if let some (cid, _) := spec.goalDispatch? then
    if !cid.isEmpty then
      emitMissionEventAndBroadcast store broadcastHub? spec.missionId "user_message"
        (renderCompact (.obj #[("type", .str "user_message"), ("content", .str spec.prompt),
          ("source", .str "wakeup"), ("metadata", wakeupMetadata "remote_goal" none),
          ("continuation_id", .str cid)])) submitNowIso
  match ← callRemoteNodeHttpOpt relayHub? mc? effTarget "POST" "/jobs" (some submitBody) #[] 20000 with
  | .error e =>
    -- The request may have been accepted before the transport failed. Keep the
    -- durable identity in `uncertain`, not `lost`, and let startup/periodic
    -- reconciliation probe the same job id instead of submitting a duplicate.
    discard <| execParamQuery store.missionsDb
      "UPDATE remote_node_jobs SET state='uncertain', updated_at=?2 WHERE job_id=?1 AND state='submitting';"
      #[jobId, formatEpochIso8601Utc (← nowEpoch)]
    -- Keep the proxy token: the node may have accepted this exact job before the
    -- reply was lost, and a reconciled turn still needs it.
    return .error s!"remote_dispatch_uncertain:{e}"
  | .ok (status, respTxt, _, _, _) =>
    if status < 200 || status ≥ 300 then
      -- HTTP 5xx / 408 / 409 are ambiguous acceptance outcomes for ALL remote turns (`FLT-05`):
      -- the node may have accepted the job before a proxy timeout/restart.
      if status ≥ 500 || status == 408 || status == 409 then
        discard <| execParamQuery store.missionsDb
          "UPDATE remote_node_jobs SET state='uncertain', updated_at=?2 WHERE job_id=?1 AND state='submitting';"
          #[jobId, formatEpochIso8601Utc (← nowEpoch)]
        return .error s!"remote_dispatch_uncertain:http_{status}"
      let retired ← retirePendingSubmission store spec.missionId jobId submitNowIso "failed" proxyTokSha do
        if let some claim := spec.wakeupClaim? then
          return ← settleWakeupClaimUnlocked store claim jobId false 0 nowSec
        return .ok ()
      unless retired do
        discard <| execParamQuery store.missionsDb
          "UPDATE remote_node_jobs SET state='uncertain', updated_at=?2 WHERE job_id=?1 AND state='submitting';"
          #[jobId, submitNowIso]
        return .error "remote_dispatch_uncertain:rejection_not_committed"
      rejected
      return .error s!"remote_node_rejected_{status}:{respTxt}"
    let nowIso := formatEpochIso8601Utc nowSec
    let runId ← newUuidV4
    let txRes ← withImmediateTx store.missionsDb do
      if ← launchRevokedUnlocked store spec.missionId spec.authorityMode jobId then return .error "remote_authority_revoked"
      if let some (cid, expected) := spec.goalDispatch? then
        match ← remoteGoalDispatchOwned store spec.missionId jobId expected cid.isEmpty with
        | .error e => return .error e
        | .ok false => return .error "remote_goal_dispatch_fenced"
        | .ok true => pure ()
      if let some claim := spec.wakeupClaim? then
        match ← remoteWakeupOwned store spec.missionId jobId claim with
        | .error e => return .error e
        | .ok false => return .error "remote_wakeup_dispatch_fenced"
        | .ok true => pure ()
      let gRows ← execParamQueryUnlocked store.missionsDb
        "SELECT COALESCE(run_generation,1), COALESCE((SELECT MAX(generation) FROM mission_runs WHERE mission_id=?1),0),status FROM missions WHERE id=?1;"
        #[spec.missionId]
      let mut nextGen : Nat := 1
      if let .ok grs := gRows then
        if grs.size > 1 then
          let mg := cellNat grs[1]! 0
          let rg := cellNat grs[1]! 1
          nextGen := if rg == 0 then Nat.max 1 mg else Nat.max mg (rg + 1)
      if let .error e ← insertMissionRunUnlocked
        store.missionsDb runId spec.missionId s!"{nextGen}" "running" "" jobId nowIso true
        s!"remote-job:{jobId}" s!"remote-node:{effTarget}" then return .error e
      if let .error e ← execParamQueryUnlocked store.missionsDb
        "UPDATE remote_node_jobs SET state='running',updated_at=?2 WHERE job_id=?1;" #[jobId, nowIso] then return .error e
      carryArmedWakeupsForward (execParamQueryUnlocked store.missionsDb) spec.missionId nextGen nowIso spec.authorityMode
      let result ← activateRemoteRunUnlocked store spec.missionId jobId s!"{nextGen}" nowIso nowSec none
      if let .error e := result then return .error e
      if let some claim := spec.wakeupClaim? then
        if let .error e ← settleWakeupClaimUnlocked store claim jobId true nextGen.toUInt64 nowSec then return .error e
      return .ok nextGen.toUInt64
    let committedGen ← match txRes with
    | .ok g => pure g
    | .error dbErr =>
      if dbErr == "remote_goal_dispatch_fenced" || dbErr == "remote_wakeup_dispatch_fenced" || dbErr == "remote_authority_revoked" then
        cancelFencedSubmission store mc? relayHub? spec.missionId jobId effTarget proxyTokSha nowIso nowSec spec.wakeupClaim? sup.providerHub?
        return .error dbErr
      -- The node accepted the work but Core could not activate its owner row.
      -- Preserve the accepted identity as uncertain and do not start a second
      -- writer; boot/periodic reconciliation will attach the same job.
      discard <| execParamQuery store.missionsDb
        "UPDATE remote_node_jobs SET state='uncertain', updated_at=?2 WHERE job_id=?1 AND state='submitting';"
        #[jobId, nowIso]
      return .error s!"remote_accept_persist_failed:{dbErr}"
    discard <| execParamQuery store.projectsDb
      ("INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,accepted_at,heartbeat_at,updated_at) " ++
       "VALUES(?1,?2,?3,'mission','running',?4,?4,?4,?4) " ++
       "ON CONFLICT(job_id) DO UPDATE SET state='running', node_id=excluded.node_id, heartbeat_at=excluded.updated_at, updated_at=excluded.updated_at;")
      #[jobId, spec.missionId, effTarget, nowIso]
    emitMissionEventAndBroadcast store broadcastHub? spec.missionId "mission_status_changed"
      (renderCompact (.obj #[("status", .str "active"), ("job_id", .str jobId), ("remote_node_id", .str effTarget)])) nowIso
    if let some tSink := sup.telemetrySink? then
      let ownerUid? := if spec.ownerUserId.trimAscii.toString.isEmpty then none else some spec.ownerUserId.trimAscii.toString
      let ownerUname? := (ownerUser?.map (·.username.trimAscii.toString)).filter (!·.isEmpty)
      ensureTurnTelemetryStarted tSink spec.missionId spec.prompt ownerUid? ownerUname?
    spawnRemoteJobPoller store mc? relayHub? broadcastHub? sup coreWorkDir spec.missionId spec.backend effTarget jobId prep.proxyToken 0 committedGen prep.antigravityAccountId? prep.antigravityOauthFile?
    return .ok jobId

end

/-! ## Startup Re-Attachment of Live Remote Jobs -/

/-- Run after acquiring listen ownership and before admitting any new work.
    Mark ALL orphaned `submitting` rows as `uncertain`, including ordinary turns
    and rows outside the probe limit (`FLT-05`). -/
def fenceInterruptedRemoteSubmissions (store : CoreStore) : IO (Except String Unit) := do
  ensureDurableJobsTableLocal store
  let nowIso := formatEpochIso8601Utc (← nowEpoch)
  let result ← execParamQuery store.missionsDb
    "UPDATE remote_node_jobs SET state='uncertain', updated_at=?1 WHERE state='submitting';" #[nowIso]
  if let .error e := result then return .error e
  recoverSchedulerClaims store

/-- How long an `uncertain` receipt may go without its node answering a probe before it is
    settled `lost` (counted from its submission, `created_at`). Far beyond every submission
    lease, so a delayed POST can no longer be admitted by a node that kept its clock. -/
def uncertainReceiptUnreachableSecs : UInt64 := 24 * 3600

/-- Permanent-loss evidence for an `uncertain`/`submitting` receipt: the node is a managed
    machine its provider confirmed destroyed or reaped (`verifiedManagedWorkerLoss`), or it is
    known neither to the static roster nor to `managed_machines`. Without a loaded static
    roster only `managed-*` ids can be judged unknown; a failed read is never evidence. -/
def uncertainReceiptNodeGone? (mc? : Option ManagedComputeStore) (node : String) : IO (Option String) := do
  if ← verifiedManagedWorkerLoss mc? node then return some "managed_worker_lost"
  let some mc := mc? | return none
  let (_, staticNodes) ← loadStaticRemoteNodes
  let low := node.trimAscii.toString.toLower
  if low.isEmpty || staticNodes.any (·.id.trimAscii.toString.toLower == low) then return none
  let managedId := node.startsWith "managed-"
  if !managedId && staticNodes.isEmpty then return none
  let cand := if managedId then (node.drop 8).toString else node
  let .ok rows ← execParamQuery mc.db "SELECT 1 FROM managed_machines WHERE id=?1 LIMIT 1;" #[cand]
    | return none
  if rows.size > 1 then return none
  return some "remote_node_unknown"

/-- Probe remote submissions whose acceptance was never durably confirmed.
    Leave live `submitting` POSTs alone when `startup=false`; probe ALL `uncertain`
    rows (ordinary, Goal, and Wakeup) on both startup and periodic ticks (`FLT-05`). -/
def reconcileUncertainRemoteSubmissions
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (sup : RemoteJobSupervisor)
    (coreWorkDir : String) (startup : Bool := true) (nowOverride? : Option UInt64 := none) : IO Nat := do
  ensureDurableJobsTableLocal store
  let nowSec ← match nowOverride? with | some t => pure t | none => nowEpoch
  let nowIso := formatEpochIso8601Utc nowSec
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT j.job_id, COALESCE(j.node_id,''), COALESCE(j.mission_id,''), COALESCE(j.payload_json,'{}'), COALESCE(j.created_at,'') " ++
       "FROM remote_node_jobs j JOIN missions m ON m.id=j.mission_id " ++
       "WHERE j.state='uncertain' OR (j.state='submitting' AND ?1='1' AND NOT (" ++ fencedSubmissionSql "j.payload_json" ++ ")) " ++
       "ORDER BY j.updated_at ASC LIMIT 64;")
       #[if startup then "1" else "0"] | return 0
  let mut attached : Nat := 0
  for i in [1:rows.size] do
    let r := rows[i]!
    let jid := (cell r 0).trimAscii.toString
    let rawNode := (cell r 1).trimAscii.toString
    let mid := (cell r 2).trimAscii.toString
    if jid.isEmpty || mid.isEmpty then continue
    let metaJv := (OrbBin.Json.parse (cell r 3)).toOption.getD (.obj #[])
    let backend := (metaJv.fieldStr? "backend").getD "codex"
    let goalGen? := metaJv.fieldUInt64? "goal_generation"
    let completedGoal := (metaJv.fieldUInt64? "completed_goal_generation").isSome
    let companionRows := (metaJv.fieldArr? "wakeup_companions").getD #[]
    let companions : Array (String × String) := companionRows.filterMap fun row => do
      return (← row.fieldStr? "id", ← row.fieldStr? "request")
    -- A malformed child is not evidence to retire it. It must not block
    -- reconciliation of the primary or other independently identified children.
    if companions.size != companionRows.size ||
        (!(metaJv.fieldOrNull "wakeup_companions").isNull && (metaJv.fieldArr? "wakeup_companions").isNone) then
      IO.eprintln "[orb-core] ignoring malformed wake-up companion metadata"
    let wakeup? : Option WakeupClaim := do
      return ⟨← metaJv.fieldStr? "wakeup_claim", ← metaJv.fieldStr? "wakeup_request", ← metaJv.fieldUInt64? "wakeup_generation", companions⟩
    let initialGoal := metaJv.fieldStr? "goal_claim" == some ""
    let proxyTokSha := (metaJv.fieldStr? "proxy_token_sha256").getD ""
    -- A receipt settled `lost` closes its projects-ledger row too and leaves a durable receipt
    -- naming the job, node and reason on the mission that owned it.
    let recordLostReceipt : String → String → Option String → IO Unit := fun jid node reason? => do
      let some reason := reason? | pure ()
      discard <| execParamQuery store.projectsDb
        ("UPDATE remote_jobs SET state='lost', heartbeat_at=?2, finished_at=COALESCE(finished_at,?2), updated_at=?2 " ++
         "WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
        #[jid, nowIso]
      emitMissionEventAndBroadcast store broadcastHub? mid "recovery_receipt"
        (renderCompact (.obj #[("kind", .str "remote_job_lost"), ("job_id", .str jid),
          ("node_id", .str node), ("reason", .str reason)])) nowIso
    let node? ← if wakeup?.isSome || completedGoal then pure (if rawNode.isEmpty then none else some rawNode)
      else match ← resolveConcreteRemoteTargetNode mc? rawNode (some (store, mid)) with
        | .ok n => pure (some n)
        | .error _ => pure (if rawNode.isEmpty then none else some rawNode)
    let some node := node? | continue
    -- Rotate ALL uncertain receipts through the bounded probe page even if their node
    -- keeps timing out. Do not change their acceptance state on a failed probe.
    discard <| execParamQuery store.missionsDb
      "UPDATE remote_node_jobs SET updated_at=?2 WHERE job_id=?1 AND state='uncertain';" #[jid, nowIso]
    -- Permanent-loss evidence (`docs/specs/harness-transfer-archive.md`, T8): the
    -- node is a destroyed/reaped managed VM or unknown to the fleet, so no probe can ever answer
    -- and no delayed POST can still be admitted. Skip the probe and settle the receipt `lost`.
    let gone? ← uncertainReceiptNodeGone? mc? node
    let probe ← match gone? with
      | some _ => pure (.error "remote_node_gone")
      | none => callRemoteNodeHttpOpt relayHub? mc? node "GET" s!"/jobs/{jid}" none #[] 10000
    let (status, response, view?) : Nat × String × Option JVal := match probe with
      | .ok (code, body, jv?, _, _) => (code, body, jv?)
      | .error _ => (0, "", none)
    -- A receipt whose node still cannot be probed `uncertainReceiptUnreachableSecs` after its
    -- submission is settled `lost` as well. Its proxy token is revoked with it, so a late
    -- acceptance cannot spend anything.
    let lostReason? : Option String :=
      match gone? with
      | some reason => some reason
      | none =>
        if probe.toOption.isSome then none
        else match parseIso8601EpochU64? (cell r 4).trimAscii.toString with
          | some created => if nowSec ≥ created + uncertainReceiptUnreachableSecs then some "remote_node_unreachable" else none
          | none => none
    let settleState := if lostReason?.isSome then "lost" else "failed"
    let missingReason := lostReason?.getD "remote_dispatch_uncertain_missing"
    if lostReason?.isSome || status == 404 then
      if lostReason?.isNone then
        -- A GET can overtake a delayed POST. Use the same lease and grace
        -- for ordinary turns and goals. Older receipts may only have created_at.
        unless isOrbNodeJobNotFound status response jid do continue
        let key := if wakeup?.isSome then "wakeup_lease_expires" else
          if completedGoal then "completed_goal_lease_expires" else "submit_lease_expires"
        let expiry? := (metaJv.fieldUInt64? key).orElse fun _ =>
          (metaJv.fieldUInt64? "submit_lease_expires").orElse fun _ =>
            (parseIso8601EpochU64? (cell r 4).trimAscii.toString).map (· + submissionLeaseSecs)
        unless expiry?.any (fun exp => nowSec.toNat > exp.toNat + 30) do continue
      let retired ← retirePendingSubmission store mid jid nowIso settleState proxyTokSha do
        if let some claim := wakeup? then
          return ← settleWakeupClaimUnlocked store claim jid false 0 nowSec
        if completedGoal then return .ok ()
        if let some gen := goalGen? then
          return (← execParamQueryUnlocked store.missionsDb
            ("UPDATE missions AS m SET status='interrupted',terminal_reason=?4,state_revision=state_revision+1,updated_at=?5 " ++
             "WHERE " ++ remoteGoalDispatchOwnerSql ++ ";")
            #[mid, s!"{gen}", if initialGoal then "1" else "0", missingReason, nowIso]).map (fun _ => ())
        return (← execParamQueryUnlocked store.missionsDb
          ("UPDATE missions SET status='interrupted', terminal_reason=?4, " ++
           "state_revision=state_revision+1, updated_at=?2 WHERE id=?1 AND status IN ('active','pending') " ++
           "AND NOT EXISTS (SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=?1 AND j.job_id<>?3 " ++
           "AND j.state NOT IN " ++ Orb.States.JobState.finishedSql ++ ");")
          #[mid, nowIso, jid, missingReason]).map (fun _ => ())
      if retired then recordLostReceipt jid node lostReason?
    else if 200 ≤ status && status < 300 then
      -- A generic proxy 200 is not an attachment receipt.
      let some view := view? | continue
      if view.fieldStr? "job_id" != some jid then continue
      if (view.fieldStr? "mission_id").any (· != mid) then continue
      let observedAt ← match nowOverride? with | some t => pure t | none => nowEpoch
      let runId ← newUuidV4
      let txRes ← withImmediateTx store.missionsDb do
        let .ok pending ← execParamQueryUnlocked store.missionsDb
          ("SELECT 1 FROM remote_node_jobs WHERE job_id=?1 AND state IN " ++ Orb.States.JobState.unconfirmedSql ++ ";") #[jid]
          | return .error "remote_dispatch_pending_read_failed"
        if pending.size ≤ 1 then return .error "remote_dispatch_already_settled"
        let launchedAs := (metaJv.fieldStr? "authority_mode").getD ""
        if ← launchRevokedUnlocked store mid launchedAs jid then return .error "remote_authority_revoked"
        let .ok gRows ← execParamQueryUnlocked store.missionsDb
          "SELECT COALESCE(run_generation,1), COALESCE((SELECT MAX(generation) FROM mission_runs WHERE mission_id=?1),0) FROM missions WHERE id=?1;"
          #[mid] | return .error "remote_dispatch_generation_read_failed"
        let mut nextGen : Nat := 1
        if gRows.size > 1 then
          let mg := cellNat gRows[1]! 0
          let rg := cellNat gRows[1]! 1
          nextGen := if rg == 0 then Nat.max 1 mg else Nat.max mg (rg + 1)
        if let some claim := wakeup? then
          let .ok pending ← execParamQueryUnlocked store.missionsDb
            "SELECT 1 FROM remote_node_jobs WHERE job_id=?1 AND state='uncertain';" #[jid]
            | return .error "remote_wakeup_pending_read_failed"
          if pending.size ≤ 1 then return .error "remote_wakeup_already_settled"
          match ← remoteWakeupOwned store mid jid claim with
          | .error e => return .error e
          | .ok false => return .error "remote_wakeup_dispatch_fenced"
          | .ok true => pure ()
        if let some gen := goalGen? then
          match ← remoteGoalDispatchOwned store mid jid gen initialGoal with
          | .error e => return .error e
          | .ok false => return .error "remote_goal_dispatch_fenced"
          | .ok true => pure ()
        carryArmedWakeupsForward (execParamQueryUnlocked store.missionsDb) mid nextGen nowIso launchedAs
        if let .error e ← insertMissionRunUnlocked
          store.missionsDb runId mid s!"{nextGen}" "running" "" jid nowIso true
          s!"remote-job:{jid}" s!"remote-node:{node}" then return .error e
        if let .error e ← execParamQueryUnlocked store.missionsDb
          "UPDATE remote_node_jobs SET state='running',updated_at=?2 WHERE job_id=?1;" #[jid, nowIso] then return .error e
        let result ← activateRemoteRunUnlocked store mid jid s!"{nextGen}" nowIso observedAt (some view)
        if let .error e := result then return .error e
        if let some claim := wakeup? then
          if let .error e ← settleWakeupClaimUnlocked store claim jid true nextGen.toUInt64 nowSec then return .error e
        return .ok nextGen.toUInt64
      match txRes with
      | .error "remote_wakeup_already_settled" | .error "remote_dispatch_already_settled" => pure ()
      | .error "remote_wakeup_dispatch_fenced" | .error "remote_goal_dispatch_fenced" | .error "remote_authority_revoked" =>
        cancelFencedSubmission store mc? relayHub? mid jid node proxyTokSha nowIso nowSec wakeup?
      | .error _ =>
        -- The accepted job is still owned by Core; keep it probeable rather
        -- than leaving a `running` job without a local owner row.
        unless wakeup?.isSome do
          discard <| execParamQuery store.missionsDb
            "UPDATE remote_node_jobs SET state='uncertain', updated_at=?2 WHERE job_id=?1 AND state='submitting';"
            #[jid, nowIso]
      | .ok attachedGen =>
        discard <| execParamQuery store.projectsDb
          ("INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,accepted_at,heartbeat_at,updated_at) " ++
           "VALUES(?1,?2,?3,'mission','running',?4,?4,?4,?4) " ++
           "ON CONFLICT(job_id) DO UPDATE SET state='running', node_id=excluded.node_id, heartbeat_at=excluded.updated_at, updated_at=excluded.updated_at;")
          #[jid, mid, node, nowIso]
        let ref? := savedPollerProxyRef? metaJv
        spawnRemoteJobPoller store mc? relayHub? broadcastHub? sup coreWorkDir mid backend node jid
          (ref?.getD "") 0 attachedGen (usageRouteKnown := ref?.isSome)
        attached := attached + 1
  return attached

/-- Re-attach background log/state pollers for all non-terminal `remote-job:*` `mission_runs` on Core startup. -/
def reattachActiveRemoteJobsOnStartup
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (sup : RemoteJobSupervisor)
    (coreWorkDir : String) : IO Nat := do
  ensureDurableJobsTableLocal store
  let reconciled ← reconcileUncertainRemoteSubmissions store mc? relayHub? broadcastHub? sup coreWorkDir
  let nowIso := formatEpochIso8601Utc (← nowEpoch)
  -- Never cancel `submitting`, `uncertain`, or `cancel_requested` rows here (`FLT-05`, `FLT-06`):
  -- `uncertain` rows wait for node reconciliation; `cancel_requested` rows are reattached below
  -- so the poller keeps retrying `/cancel` until the node confirms termination.
  if let .ok staleRows ← execParamQuery store.missionsDb
      ("SELECT j.job_id, COALESCE(j.node_id,''), COALESCE(j.mission_id,'') " ++
       "FROM remote_node_jobs j LEFT JOIN missions m ON m.id = j.mission_id " ++
       "WHERE j.state NOT IN " ++ Orb.States.JobState.notStoppableSql ++ " " ++
       "AND (m.id IS NULL OR m.status NOT IN ('active','pending'));")
      #[] then
    for i in [1:staleRows.size] do
      let srow := staleRows[i]!
      let sjid := (cell srow 0).trimAscii.toString
      let snid := (cell srow 1).trimAscii.toString
      let smid := (cell srow 2).trimAscii.toString
      if !sjid.isEmpty then
        let mut nextSt := if snid.isEmpty then "cancelled" else "cancel_requested"
        if !snid.isEmpty then
          let effNode ← match ← resolveConcreteRemoteTargetNode mc? snid (if smid.isEmpty then none else some (store, smid)) with
            | .ok n => pure n
            | .error _ => pure snid
          let hdrs := #[("x-sandboxed-cancel-actor", "core"), ("x-sandboxed-cancel-reason", "Mission inactive on Core startup")]
          match ← callRemoteNodeHttpOpt relayHub? mc? effNode "POST" s!"/jobs/{sjid}/cancel" (some (.obj #[])) hdrs 6000 with
          | .ok (cSt, cBody, cJv?, _, _) =>
            match classifyOrbNodeCancelReply cSt cBody sjid cJv? with
            | .confirmedCancelled => nextSt := "cancelled"
            | .alreadyTerminal termSt => nextSt := termSt
            | .notConfirmed => nextSt := "cancel_requested"
          | .error _ => nextSt := "cancel_requested"
        discard <| execParamQuery store.missionsDb
          ("UPDATE remote_node_jobs SET state=?2, updated_at=?3 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
          #[sjid, nextSt, nowIso]
        discard <| execParamQuery store.projectsDb
          ("UPDATE remote_jobs SET state=?2, heartbeat_at=?3, " ++
           "finished_at=CASE WHEN ?2 IN " ++ Orb.States.JobState.finishedExceptLostSql ++ " THEN COALESCE(finished_at,?3) ELSE finished_at END, updated_at=?3 " ++
           "WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
          #[sjid, nextSt, nowIso]
  if let .ok orphanRows ← execParamQuery store.missionsDb startupOrphansSql #[] then
    for i in [1:orphanRows.size] do
      let orow := orphanRows[i]!
      let omid := (cell orow 0).trimAscii.toString
      let ojid := (cell orow 1).trimAscii.toString
      let ojstate := (cell orow 2).trimAscii.toString
      let ogen := cellNat orow 3
      if !omid.isEmpty && !ojid.isEmpty then
        let nextStatus := if ojstate == "cancelled" then "cancelled" else "interrupted"
        let reason := if ojstate == "cancelled" then "cancelled" else "managed_worker_lost"
        if ojstate == "cancelled" then
          match ← retryAnswerWrite (applyLateRemoteCancelFence store broadcastHub? omid ojid nextStatus reason "" nowIso ogen) with
          | .ok _ => pure ()
          | .error _ => IO.eprintln "[orb-core] cancellation write failed, run retained for recovery"
        else
          match ← retryAnswerWrite (settleLostRemoteJob store omid ojid reason nowIso ogen.toUInt64 true) with
          | .ok true =>
            emitMissionEventAndBroadcast store broadcastHub? omid "mission_status_changed"
              (renderCompact (.obj #[("status", .str nextStatus), ("reason", .str reason)])) nowIso
          | .ok false => pure ()
          | .error _ => IO.eprintln "[orb-core] loss write failed, run retained for recovery"
  recoverLostPlanGrants store
  let qRes ← execParamQuery store.missionsDb
    ("SELECT r.mission_id, COALESCE(NULLIF(r.remote_job_id,''), NULLIF(m.placement_job_id,''), ''), COALESCE(r.owner_actor_id,''), COALESCE(r.scope_unit,''), " ++
     "COALESCE(m.backend,'codex'), COALESCE(r.generation, COALESCE(m.run_generation,1)) " ++
     "FROM mission_runs r JOIN missions m ON m.id = r.mission_id " ++
     "WHERE r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ " " ++
     "AND r.generation = COALESCE(m.run_generation,1) " ++
     "AND m.status IN ('active','pending') " ++
     "UNION " ++
     "SELECT j.mission_id, j.job_id, 'remote-job:' || j.job_id, 'remote-node:' || j.node_id, " ++
     "COALESCE(m.backend,'codex'), COALESCE((SELECT MAX(r2.generation) FROM mission_runs r2 WHERE r2.mission_id=j.mission_id AND r2.remote_job_id=j.job_id), COALESCE(m.run_generation,1)) " ++
     "FROM remote_node_jobs j JOIN missions m ON m.id = j.mission_id " ++
     -- Every open job, whatever its mission does: only a poller can close it. The mission may
     -- have ended since the sweep above, or a newer turn may have replaced the job. Such a
     -- poller does not own the mission (`pollerOwnsGeneration`).
     "WHERE j.state NOT IN " ++ Orb.States.JobState.finishedOrUnconfirmedSql ++ ";")
    #[]
  let .ok rows := qRes | return 0
  let mut count : Nat := 0
  let mut seenJobs : Array String := #[]
  for i in [1:rows.size] do
    let row := rows[i]!
    let mid := (cell row 0).trimAscii.toString
    let rjid := (cell row 1).trimAscii.toString
    let actor := (cell row 2).trimAscii.toString
    let scope := (cell row 3).trimAscii.toString
    let backend := (cell row 4).trimAscii.toString
    let rowGen := (cellNat row 5).toUInt64
    let jobId :=
      if !rjid.isEmpty then rjid
      else if actor.startsWith "remote-job:" then (actor.drop 11).trimAscii.toString
      else ""
    if !mid.isEmpty && !jobId.isEmpty && !seenJobs.contains jobId then
      seenJobs := seenJobs.push jobId
      let nodeFromScope :=
        if scope.startsWith "remote-node:" then some ((scope.drop 12).trimAscii.toString) else none
      let resolvedNode? ← match nodeFromScope.filter (!·.isEmpty) with
        | some n => pure (some n)
        | none => resolveMissionRemoteNode? store mc? mid
      if let some rawNode := resolvedNode? then
        let effNode ← match ← resolveConcreteRemoteTargetNode mc? rawNode (some (store, mid)) with
          | .ok n => pure n
          | .error _ => pure rawNode
        let (startOff, ref?) := (← (remotePollResume store mid jobId).toBaseIO).toOption.getD (0, none)
        spawnRemoteJobPoller store mc? relayHub? broadcastHub? sup coreWorkDir mid backend effNode jobId
          (ref?.getD "") startOff rowGen (usageRouteKnown := ref?.isSome)
        count := count + 1
  return count + reconciled

/-- Sequence of the transcript's `user_message` with this id, if one was recorded. -/
def userMessageEventSeq? (store : CoreStore) (missionId messageId : String) : IO (Option UInt64) := do
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT seq FROM mission_events WHERE mission_id=?1 AND event_type='user_message' " ++
       "AND json_valid(payload) AND json_extract(payload,'$.id')=?2 ORDER BY seq DESC LIMIT 1;")
      #[missionId, messageId] | return none
  if rows.size ≤ 1 then return none
  return some (cellNat rows[1]! 0).toUInt64

/-- Idempotency scope of a keyed follow-up (`POST /api/control/message`). -/
def controlMessageReceiptScope (userId missionId : String) : String :=
  renderCompact (.arr #[.str "control_message", .str userId, .str missionId])

/-- Independent pump for remote-owned missions with a waiting follow-up and no
    live/in-flight remote job (`RUN-10`). Delivers to idle remote owners
    (`awaiting_user`, `interrupted`, `completed`) as well as `send-now` `active`
    owners after restart without an active poller, while fencing against
    `submitting`/`uncertain`/`cancel_requested` jobs and non-terminal `mission_runs`.
    Holds `phase=1` (`claimed`) across dispatch and releases on definite rejection
    so failed submits never drop queued messages. -/
def tickRemoteFollowupPump
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (sup : RemoteJobSupervisor)
    (coreWorkDir : String)
    (nowSec : UInt64) : IO Nat := do
  let nowIso := formatEpochIso8601Utc nowSec
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT m.id, COALESCE(m.run_generation,1) FROM missions m " ++
       "WHERE m.status IN ('awaiting_user','interrupted','completed','active') " ++
       "AND COALESCE(m.placement_kind,'') NOT IN ('client','local') " ++
       "AND NOT EXISTS(SELECT 1 FROM mission_continuations c WHERE c.mission_id=m.id AND c.run_generation=m.run_generation AND c.source='antigravity-quota-wait' AND c.phase IN (1,2)) " ++
       "AND EXISTS(SELECT 1 FROM remote_message_queue q WHERE q.mission_id=m.id AND q.state='waiting' AND COALESCE(q.phase,0)=0 " ++
       "  AND (NOT json_valid(q.payload) OR json_extract(q.payload,'$.job_id') IS NULL)) " ++
       "AND NOT EXISTS(SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=m.id " ++
       "  AND j.state NOT IN " ++ Orb.States.JobState.finishedSql ++ ") " ++
       "AND NOT EXISTS(SELECT 1 FROM mission_runs r WHERE r.mission_id=m.id " ++
       "  AND r.execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ ") " ++
       "ORDER BY m.updated_at ASC LIMIT 32;") #[] | return 0
  let mut pumped : Nat := 0
  for i in [1:rows.size] do
    let mid := (cell rows[i]! 0).trimAscii.toString
    let gen := (cellNat rows[i]! 1).toUInt64
    if mid.isEmpty then continue
    let some mr ← getMission? store mid | continue
    if mr.placementKind == "client" || mr.placementKind == "local" then continue
    if !(mr.status == "awaiting_user" || mr.status == "interrupted" || mr.status == "completed" || mr.status == "active") ||
        mr.runGeneration != gen then continue
    -- Resolve the destination before claiming the queue row: a local mission
    -- must keep its waiting messages for the local harness, not consume them here.
    let some rawNode ← resolveMissionRemoteNode? store mc? mid | continue
    if rawNode.trimAscii.toString.isEmpty then continue
    let effNode ← match ← resolveConcreteRemoteTargetNode mc? rawNode (some (store, mid)) with
      | .ok n => pure n
      | .error "no_eligible_node" => continue
      | .error _ => pure rawNode
    -- Do not claim or emit repeated retry errors every 2s while the destination node is confirmed hung.
    let nodeHung ← try (pure (← nodeApiHangCause? store effNode).isSome) catch _ => pure false
    if nodeHung then continue
    if ← waitingForDisk sup mid effNode (← diskClock) then continue
    let some (qUid, nextMsgId, nextPrompt) ← claimNextQueuedFollowup? store mid gen nowIso | continue
    let mut sid? : Option String := none
    if let .ok sRows ← execParamQuery store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
      if sRows.size > 1 then
        let sid := (cell sRows[1]! 0).trimAscii.toString
        if !sid.isEmpty then sid? := some sid
    let mut effNextPrompt := nextPrompt
    let mut nextGoalDispatch? : Option (String × UInt64) := none
    let prevGoalMode := mr.goalMode
    let prevGoalObjective := mr.goalObjective
    let mut goalActivatedObj? : Option String := none
    let mut effGen := gen
    if let some rawGoalObj := OrbCore.Cyber.parseGoalPrefix? nextPrompt then
      let (cleanObj, skillSuffix) := splitSkillDirective rawGoalObj
      if !cleanObj.isEmpty && RemoteGoal.supportsHarness mr.backend then
        if let .ok (some nextGen) ← activateRemoteGoalOnMission store mid cleanObj nowIso true then
          effNextPrompt := remoteGoalPrompt cleanObj ++ skillSuffix
          nextGoalDispatch? := some ("", nextGen)
          goalActivatedObj? := some cleanObj
          effGen := nextGen
    let spec : RemoteTurnSpec := {
      missionId := mid, targetNodeId := effNode, backend := mr.backend
      modelOverride := mr.modelOverride, modelEffort := mr.modelEffort
      workingDirectory := mr.workingDirectory, project := mr.project
      ownerUserId := mr.ownerUserId, authorityMode := mr.authorityMode
      placementKind := mr.placementKind, reservedDiskGib := mr.reservedDiskGib
      tagsJson := mr.tagsJson, prompt := effNextPrompt, resumeSessionId? := sid?
      goalDispatch? := nextGoalDispatch?
      expectedGeneration? := some effGen.toNat
      allowFollowupHandoff := true
    }
    match ← submitRemoteMissionTurn store mc? relayHub? broadcastHub? sup coreWorkDir spec nowSec with
    | .ok _ =>
      clearDiskWait sup mid effNode
      if let some cleanObj := goalActivatedObj? then
        emitMissionEventAndBroadcast store broadcastHub? mid "goal_status"
          (renderCompact (.obj #[("status", .str "active"), ("objective", .str cleanObj),
            ("iteration", .num "0"), ("reason", .str "remote_goal_started")])) nowIso
      -- A message recovered after a restart is already in the transcript: never show it twice.
      let evSeq ← match ← userMessageEventSeq? store mid nextMsgId with
        | some seq => pure seq
        | none =>
          emitMissionEventAndBroadcastSeq store broadcastHub? mid "user_message"
            (renderCompact (.obj #[("type", .str "user_message"), ("id", .str nextMsgId), ("content", .str nextPrompt), ("source", .str "queue")])) nowIso
      let seqStr := if evSeq > 0 then s!"{evSeq}" else "1"
      let committedGen ← currentMissionRunGen store mid effGen
      if committedGen != gen then
        syncClaimedQueueGeneration store qUid nextMsgId committedGen
      match ← stepQueueItem store qUid nextMsgId 1 s!"{committedGen}" s!"{store.bootEpoch}" seqStr nowIso with
      | .ok (.ok _) => pure ()
      | .ok .notFound =>
        IO.eprintln s!"[orb-core] pump queue confirmDelivered missing row for {mid}/{nextMsgId}"
      | .ok (.rejected r) =>
        IO.eprintln s!"[orb-core] pump queue confirmDelivered rejected for {mid}/{nextMsgId}: {r}"
      | .error e =>
        IO.eprintln s!"[orb-core] pump queue confirmDelivered failed for {mid}/{nextMsgId}: {e}"
      pumped := pumped + 1
    | .error e =>
      let notice? ← queueNotice? sup mid effNode e (← diskClock)
      if e.startsWith "remote_dispatch_uncertain:" || e.startsWith "remote_accept_persist_failed:" then
        if let some cleanObj := goalActivatedObj? then
          emitMissionEventAndBroadcast store broadcastHub? mid "goal_status"
            (renderCompact (.obj #[("status", .str "active"), ("objective", .str cleanObj),
              ("iteration", .num "0"), ("reason", .str "remote_goal_started")])) nowIso
        if effGen != gen then
          syncClaimedQueueGeneration store qUid nextMsgId effGen
        discard <| stepQueueItem store qUid nextMsgId 3 s!"{effGen}" s!"{store.bootEpoch}" "1" nowIso 1 0
      else
        if goalActivatedObj?.isSome then
          discard <| execParamQuery store.missionsDb
            ("UPDATE missions SET goal_mode=CAST(?2 AS INTEGER), goal_objective=?3, status='awaiting_user', " ++
             "terminal_reason='queue_dispatch_retry', state_revision=state_revision+1, updated_at=?4 " ++
             "WHERE id=?1 AND run_generation=CAST(?5 AS INTEGER);")
            #[mid, if prevGoalMode then "1" else "0", prevGoalObjective, nowIso, s!"{effGen}"]
        discard <| releaseClaimedQueueItem store qUid nextMsgId nowIso
      -- Known capacity refusals leave the message queued.
      if let some notice := notice? then
        emitMissionEventAndBroadcast store broadcastHub? mid "error"
          (renderCompact (.obj #[("message", .str notice)])) nowIso
  return pumped

/-- How far back a restart looks for follow-ups it left unanswered (a stop drains for at most a minute). -/
def recoverMessagesWindowSecs : UInt64 := 600

/-- Server start only, before the first request is served: settle every keyed follow-up a
    previous Core process reserved (`control_message` slot still `in_progress`) but never
    answered, typically because a deploy restarted Core between recording the message and
    dispatching its turn (2 Dec 2026).
    - Queued before the crash: the receipt is committed; the pump delivers it.
    - In the transcript, and a remote job started at or after it: the turn exists; commit.
    - In the transcript of a remote mission with no turn: queue it for the pump, which
      dispatches it exactly once without a second transcript entry, and commit `queued`.
    - Anything else: release the key, so the client's retry runs the send again.
    A retry with the same key then gets the committed receipt, never a second turn. Only keys
    reserved in the `recoverMessagesWindowSecs` before this start are considered: an older open
    key belongs to a send that already failed in front of its user. Returns the slots settled. -/
def recoverMessagesLostToRestart
    (store : CoreStore) (mc? : Option ManagedComputeStore)
    (workingDir bootstrapAdminId : String) (bootSec : UInt64) : IO Nat := do
  let bootIso := formatEpochIso8601Utc bootSec
  let sinceIso := formatEpochIso8601Utc (bootSec - min bootSec recoverMessagesWindowSecs)
  let .ok slots ← execParamQuery store.idempotencyDb
      ("SELECT scope, request_key FROM idempotency_keys WHERE phase='in_progress' " ++
       "AND scope LIKE '[\"control_message\",%' AND created_at<=?1 AND created_at>=?2;") #[bootIso, sinceIso] | return 0
  let mut settled : Nat := 0
  for i in [1:slots.size] do
    let scope := cell slots[i]! 0
    let msgId := cell slots[i]! 1
    let parts := ((OrbBin.Json.parse scope).toOption.bind JVal.asArr?).getD #[]
    let userId := ((parts[1]?).bind JVal.asStr?).getD ""
    let mid := ((parts[2]?).bind JVal.asStr?).getD ""
    if msgId.isEmpty || mid.isEmpty then
      discard <| abortIdempotencySlot store scope msgId
      settled := settled + 1
      continue
    let username := ((← getUserById? store userId).map (·.username)).getD ""
    let receipt (queued : Bool) :=
      s!"\{\"id\":{jsonEscape msgId},\"queued\":{if queued then "true" else "false"},\"message_accepted\":true," ++
      s!"\"sender_user_id\":{jsonEscape userId},\"sender_username\":{jsonEscape username}}"
    let commit (queued : Bool) : IO Unit := do
      if let .error e ← recordOrReplayIdempotency store scope msgId 200 (receipt queued) bootIso then
        IO.eprintln s!"[orb-core] restart recovery could not commit receipt for {mid}/{msgId}: {e}"
    let alreadyQueued ← match ← execParamQuery store.missionsDb
        "SELECT 1 FROM queue_item_receipts WHERE message_id=?1 AND mission_id=?2 LIMIT 1;" #[msgId, mid] with
      | .ok rows => pure (decide (rows.size > 1))
      | .error _ => pure false
    if alreadyQueued then
      commit true
      settled := settled + 1
      continue
    let .ok evRows ← execParamQuery store.missionsDb
        ("SELECT COALESCE(json_extract(payload,'$.content'),''), created_at FROM mission_events " ++
         "WHERE mission_id=?1 AND event_type='user_message' AND json_valid(payload) AND json_extract(payload,'$.id')=?2 " ++
         "ORDER BY seq DESC LIMIT 1;") #[mid, msgId] | continue
    let m? ← getMission? store mid
    let some m := m?.filter (fun _ => evRows.size > 1)
      | discard <| abortIdempotencySlot store scope msgId
        settled := settled + 1
        continue
    let content := cell evRows[1]! 0
    let recordedAt := cell evRows[1]! 1
    let turnStarted ← match ← execParamQuery store.missionsDb
        "SELECT 1 FROM remote_node_jobs WHERE mission_id=?1 AND created_at>=?2 LIMIT 1;" #[mid, recordedAt] with
      | .ok rows => pure (decide (rows.size > 1))
      | .error _ => pure true
    if turnStarted then
      commit false
      settled := settled + 1
      continue
    if m.placementKind == "client" || m.placementKind == "local" || (← resolveMissionRemoteNode? store mc? mid).isNone then
      -- Core-host and client turns are not pumped: the client's retry delivers it.
      discard <| abortIdempotencySlot store scope msgId
      settled := settled + 1
      continue
    -- Deliver exactly what the original send would have: the prompt plus its skill directive.
    let project? := if m.project.isEmpty then none
      else some ((unscopeProjectSlugForOwner m.ownerUserId bootstrapAdminId m.project).getD m.project)
    let delivered ← match ← OrbCore.Skills.selectDelivered workingDir project? m.backend content store.rootDir m.ownerUserId bootstrapAdminId with
      | .ok sel => pure (if sel.isEmpty then content else OrbCore.Skills.withDirective content sel)
      | .error _ => pure content
    match ← enqueueStructuredFollowup store "core" msgId mid delivered "restart_recovery" bootIso with
    | .ok _ =>
      commit true
      IO.eprintln s!"[orb-core] queued follow-up {mid}/{msgId} that a restart left undispatched"
    | .error e =>
      IO.eprintln s!"[orb-core] restart recovery could not queue {mid}/{msgId}: {e}"
      discard <| abortIdempotencySlot store scope msgId
    settled := settled + 1
  return settled

/-! ## Legacy `automations` Migration & Background Wakeup Continuation Scheduler -/

/-- Migrate active rows from legacy Rust `automations` table into `mission_continuations` (`phase = 1`). -/
def migrateLegacyAutomations (store : CoreStore) (nowSec : UInt64) : IO Nat := do
  let tblChk ← execParamQuery store.missionsDb
    "SELECT name FROM sqlite_master WHERE type='table' AND name='automations';" #[]
  let .ok trs := tblChk | return 0
  if trs.size ≤ 1 then return 0
  let colsRes ← execParamQuery store.missionsDb "PRAGMA table_info(automations);" #[]
  let .ok colRows := colsRes | return 0
  let mut colNames : Array String := #[]
  for i in [1:colRows.size] do
    if let some nm := colRows[i]![1]? then
      colNames := colNames.push nm
  let hasSplitCmd := colNames.contains "command_source_data"
  let hasJsonCmd := colNames.contains "command_source"
  if !hasSplitCmd && !hasJsonCmd then return 0
  let cmdExpr :=
    if hasSplitCmd then "COALESCE(command_source_data,'')"
    else "COALESCE(command_source,'')"
  let cmdTypeExpr := if colNames.contains "command_source_type" then "lower(trim(COALESCE(command_source_type,'')))" else "''"
  let driverExpr := if colNames.contains "driver" then "lower(trim(COALESCE(driver,'')))" else "''"
  let freshSessExpr := if colNames.contains "fresh_session" then "lower(trim(COALESCE(fresh_session,'')))" else "''"
  let varsExpr := if colNames.contains "variables" then "trim(COALESCE(variables,''))" else "''"
  let hasTrigType := colNames.contains "trigger_type"
  let hasTrigData := colNames.contains "trigger_data"
  let trigTypeExpr := if hasTrigType then "lower(trim(COALESCE(trigger_type,'')))" else "''"
  let trigDataExpr := if hasTrigData then "COALESCE(trigger_data,'{}')" else "'{}'"
  let lastTrigExpr := if colNames.contains "last_triggered_at" then "COALESCE(last_triggered_at,'')" else "''"
  let createdExpr := if colNames.contains "created_at" then "COALESCE(created_at,'')" else "''"
  let stopPolExpr := if colNames.contains "stop_policy" then "COALESCE(stop_policy,'')" else "''"
  let fenceTblChk ← execParamQuery store.missionsDb
    "SELECT name FROM sqlite_master WHERE type='table' AND name='mission_wakeup_fences';" #[]
  let hasFencesTable : Bool := match fenceTblChk with | .ok rows => decide (rows.size > 1) | .error _ => false

  let selSql :=
    s!"SELECT id, mission_id, {cmdExpr}, {trigTypeExpr}, {trigDataExpr}, {createdExpr}, {lastTrigExpr}, {stopPolExpr}, " ++
    s!"{cmdTypeExpr}, {driverExpr}, {freshSessExpr}, {varsExpr} " ++
    s!"FROM automations WHERE COALESCE(active,0)=1 AND {trigTypeExpr} IN ('interval','time','job','durable_job_terminal');"
  let .ok aRows ← execParamQuery store.missionsDb selSql #[]
    | return 0
  if aRows.size ≤ 1 then return 0
  let nowIso := formatEpochIso8601Utc nowSec
  let mut migrated : Nat := 0
  for i in [1:aRows.size] do
    let r := aRows[i]!
    let aid := (cell r 0).trimAscii.toString
    let mid := (cell r 1).trimAscii.toString
    let rawCmd := (cell r 2).trimAscii.toString
    let trigType := (cell r 3).trimAscii.toString.toLower
    let rawTrig := (cell r 4).trimAscii.toString
    let createdAt := (cell r 5).trimAscii.toString
    let lastTrig := (cell r 6).trimAscii.toString
    let stopPol := (cell r 7).trimAscii.toString.toLower
    let cmdType := (cell r 8).trimAscii.toString.toLower
    let driver := (cell r 9).trimAscii.toString.toLower
    let freshSess := (cell r 10).trimAscii.toString.toLower
    let rawVars := (cell r 11).trimAscii.toString
    let stopFirst := #["after_first_fire", "after_first", "\"after_first\"", "{\"type\":\"after_first\"}"].contains stopPol
    if !(stopFirst || #["", "never", "when_mission_terminal"].contains stopPol) then continue
    -- Preserve non-inline command sources, non-scheduler drivers, session-switching policies,
    -- and templated variable maps intact rather than flattening them into literal prompts.
    -- Internal `__wakeup_*` control metadata written by legacy `schedule_wakeup` /
    -- `schedule_job_wakeup` is supported and honored below.
    if !cmdType.isEmpty && cmdType != "inline" then continue
    if !driver.isEmpty && driver != "scheduler" then continue
    if !freshSess.isEmpty && freshSess != "keep" then continue
    let varsFields? : Option (Array (String × JVal)) :=
      if rawVars.isEmpty then some #[]
      else match OrbBin.Json.parse rawVars with
        | .ok (.obj fields) =>
          if fields.all (fun (k, _) => k.startsWith "__wakeup_") then some fields else none
        | _ => none
    let some varsFields := varsFields? | continue
    let varsJv : JVal := .obj varsFields
    let isLocalClientWakeup :=
      (varsJv.fieldBool? "__wakeup_local" == some true) ||
      (varsJv.fieldNat? "__wakeup_local" == some 1) ||
      ((varsJv.fieldStr? "__wakeup_local").map (fun s => let t := s.trimAscii.toString.toLower; t == "true" || t == "1")).getD false ||
      ((varsJv.fieldStr? "__wakeup_source").map (·.trimAscii.toString.toLower)).getD "" == "orb-local"
    if isLocalClientWakeup then continue
    let hasWakeupGenKey := varsFields.any (fun (k, _) => k == "__wakeup_run_generation")
    let wakeupGen? : Option Nat :=
      (varsJv.fieldNat? "__wakeup_run_generation")
        |>.orElse (fun _ => (varsJv.fieldStr? "__wakeup_run_generation").bind (·.trimAscii.toString.toNat?))
    if hasWakeupGenKey && wakeupGen?.isNone then continue
    let hasWakeupDueKey := varsFields.any (fun (k, _) => k == "__wakeup_due_at")
    let wakeupDueAt? : Option UInt64 :=
      (varsJv.fieldStr? "__wakeup_due_at").bind parseIso8601EpochU64?
    if hasWakeupDueKey && wakeupDueAt?.isNone then continue
    let wakeupReqId? :=
      (varsJv.fieldStr? "__wakeup_request_id").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    let wakeupReason? :=
      (varsJv.fieldStr? "__wakeup_reason").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    -- Require valid JSON command payloads (never accept malformed JSON, NULL/empty, or
    -- single-column `command_source` JSON with a non-inline `"type"`).
    if rawCmd.isEmpty then continue
    let prompt? : Option String :=
      match OrbBin.Json.parse rawCmd with
      | .ok (.obj fields) =>
        let obj := JVal.obj fields
        let inlineTypeOk :=
          match obj.field? "type" with
          | none => true
          | some (.str t) => t.trimAscii.toString.toLower == "inline"
          | some _ => false
        if !inlineTypeOk then none
        else
          ((obj.fieldStr? "content").orElse (fun _ => obj.fieldStr? "prompt"))
            |>.filter (!·.trimAscii.toString.isEmpty)
      | .ok (.str s) => if s.trimAscii.toString.isEmpty then none else some s
      | _ => none
    let some prompt := prompt? | continue
    let trigFields? : Option (Array (String × JVal)) :=
      match OrbBin.Json.parse rawTrig with
      | .ok (.obj fields) => some fields
      | _ => none
    let some trigFields := trigFields? | continue
    let trigJv : JVal := .obj trigFields
    if !aid.isEmpty && !mid.isEmpty then
      let result ← withImmediateTx store.missionsDb do
        let query := execParamQueryUnlocked store.missionsDb
        let mRows ← query
          ("SELECT status, COALESCE(run_generation,0), COALESCE(placement_kind,''), COALESCE(terminal_reason,''), " ++
           "COALESCE((SELECT MAX(generation) FROM mission_runs WHERE mission_id=?1),0) FROM missions WHERE id=?1;") #[mid]
        match mRows with
        | .error e => return .error e
        | .ok mrs =>
          if mrs.size ≤ 1 then return .ok false
          let mStatus := cell mrs[1]! 0
          let rawMRunGen := cellNat mrs[1]! 1
          let mRunGen := Nat.max 1 rawMRunGen
          let mPlacement := (cell mrs[1]! 2).trimAscii.toString.toLower
          let mTermReason := (cell mrs[1]! 3).trimAscii.toString.toLower
          let maxRunsGen := cellNat mrs[1]! 4
          let effRunGen := Nat.max mRunGen maxRunsGen
          if mStatus == "cancelled" || mStatus == "failed" || mStatus == "not_feasible" ||
              mStatus == "acknowledged" || mPlacement == "client" ||
              (mStatus == "completed" && stopPol == "when_mission_terminal") ||
              (mStatus == "interrupted" && (mTermReason == "hosted_stop" || mTermReason == "remote_goal_stopped")) then
            return .ok false
          else
            if let some wGen := wakeupGen? then
              let genMatches :=
                if maxRunsGen > 0 then wGen == effRunGen
                else (wGen == 0 && rawMRunGen ≤ 1) || wGen == mRunGen
              if !genMatches then return .ok false
            if hasFencesTable then
              let fenceGen := match wakeupGen? with
                | some wGen => wGen
                | none => if maxRunsGen == 0 && rawMRunGen == 0 then 0 else effRunGen
              match ← query "SELECT COALESCE(stopped_generation,0) FROM mission_wakeup_fences WHERE mission_id=?1 LIMIT 1;" #[mid] with
              | .error e => return .error e
              | .ok fRows =>
                if fRows.size > 1 && cellNat fRows[1]! 0 ≥ fenceGen then
                  return .ok false
                else pure ()
            let baseEpoch :=
              (if !lastTrig.isEmpty then parseIso8601EpochU64? lastTrig else none)
                |>.orElse (fun _ => if !createdAt.isEmpty then parseIso8601EpochU64? createdAt else none)
                |>.getD nowSec
            let secs :=
              (trigJv.fieldUInt64? "seconds")
                |>.orElse (fun _ => trigJv.fieldUInt64? "interval_seconds")
                |>.orElse (fun _ => trigJv.fieldUInt64? "delay_seconds")
                |>.getD 0
            let hasAtKey := trigFields.any (fun (k, _) => k == "at" || k == "next_at")
            let hasCronKey := trigFields.any (fun (k, _) => k == "expression" || k == "timezone")
            let explicitAt? :=
              (trigJv.fieldStr? "at")
                |>.orElse (fun _ => trigJv.fieldStr? "next_at")
                |>.bind parseIso8601EpochU64?
            let jobId := (trigJv.fieldStr? "job_id").getD ""
            let isJobTrig := trigType == "job" || trigType == "durable_job_terminal"
            if hasCronKey || (hasAtKey && explicitAt?.isNone) ||
                (isJobTrig && jobId.isEmpty) || (!isJobTrig && !jobId.isEmpty) ||
                (trigType == "interval" && (secs < 60 || hasAtKey)) ||
                (trigType == "time" && explicitAt?.isNone && wakeupDueAt?.isNone && secs == 0) then
              return .ok false
            let effTrigKind := if isJobTrig then "durable_job_terminal" else "time"
            let dueEpoch :=
              if isJobTrig then nowSec + 86400
              else match explicitAt?.orElse (fun _ => wakeupDueAt?) with
                | some ep => ep
                | none => baseEpoch + secs
            let isRecurring :=
              !isJobTrig && (trigType == "interval") &&
              !stopFirst
            let recurrenceStr := if isRecurring then s!"interval:{Nat.max 60 secs.toNat}" else ""
            let stopFirstInt := if isRecurring then "0" else "1"
            let cid := s!"leg-auto-{aid}"
            let reqId := wakeupReqId?.getD s!"legacy-automation:{aid}"
            let effReason := wakeupReason?.getD "legacy_automation"
            -- If this exact legacy request was already imported into `mission_continuations`
            -- (including already-retired/cancelled rows), retire the legacy duplicate cleanly
            -- rather than aborting every tick on `UNIQUE(mission_id, request_id)`.
            let .ok dupRows ← query
              "SELECT 1 FROM mission_continuations WHERE (mission_id=?1 AND request_id=?2) OR id=?3 LIMIT 1;"
              #[mid, reqId, cid] | return .error "legacy_automation_dup_check_failed"
            if dupRows.size > 1 then
              discard <| query "UPDATE automations SET active=0 WHERE id=?1 AND active=1;" #[aid]
              return .ok false
            -- Do not resurrect an unmigrated legacy automation after continuations for this slot
            -- were already cancelled, revoked, superseded, or completed in `mission_continuations`.
            let .ok priorSlotRows ← query
              ("SELECT 1 FROM mission_continuations WHERE mission_id=?1 AND phase IN (3,4) " ++
               "AND ((?2='time' AND " ++ missionTimerSql "" ++ ") OR (?2='durable_job_terminal' AND trigger_kind IN ('job','durable_job_terminal') AND job_id=?3)) LIMIT 1;")
              #[mid, effTrigKind, jobId] | return .error "legacy_automation_slot_check_failed"
            if priorSlotRows.size > 1 then return .ok false
            let .ok inserted ← query
               ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
                "SELECT ?1,?2,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),?5,?13,?6,?7,?8,'legacy-automations-migration','',?9,CAST(?10 AS INTEGER),?11,?11 " ++
                "WHERE EXISTS(SELECT 1 FROM automations WHERE id=?12 AND active=1) AND NOT EXISTS(" ++
                "SELECT 1 FROM mission_continuations WHERE mission_id=?2 AND phase IN (1,2) " ++
                "AND ((?5='time' AND " ++ missionTimerSql "" ++ ") OR (?5='durable_job_terminal' AND trigger_kind IN ('job','durable_job_terminal') AND job_id=?8))) RETURNING id;")
               #[cid, mid, s!"{effRunGen}", s!"{dueEpoch}", effTrigKind, prompt, reqId, jobId, recurrenceStr, stopFirstInt, nowIso, aid, effReason]
              | return .error "legacy_automation_insert_failed"
            if inserted.size ≤ 1 then return .ok false
            if effRunGen > rawMRunGen then
              if let .error e ← query
                  "UPDATE missions SET run_generation=CAST(?2 AS INTEGER), state_revision=state_revision+1, updated_at=?3 WHERE id=?1 AND COALESCE(run_generation,0)<CAST(?2 AS INTEGER);"
                  #[mid, s!"{effRunGen}", nowIso] then return .error e
            if mStatus == "completed" then
              if let .error e ← query
                  "UPDATE missions SET status='awaiting_user', terminal_reason='awaiting_wakeup', state_revision=state_revision+1, updated_at=?2 WHERE id=?1 AND status='completed';"
                  #[mid, nowIso] then return .error e
            let .ok retired ← query "UPDATE automations SET active=0 WHERE id=?1 AND active=1 RETURNING id;" #[aid]
              | return .error "legacy_automation_retire_failed"
            if retired.size ≤ 1 then return .error "legacy_automation_retire_failed"
            return .ok true
      if let .ok true := result then migrated := migrated + 1
  return migrated

/-- How long a remote turn may stay silent (no transcript event) before the scheduler
    treats it as hung (`docs/specs/continuation-drain.md`). `ORB_HUNG_RUN_SECS`, at
    least 5 min. The poller's first-event watchdog (`SANDBOXED_TURN_FIRST_EVENT_SECS`)
    only covers a turn that never wrote anything; this covers one that went silent later. -/
def hungRunSecs : IO UInt64 := do
  let v := ((← IO.getEnv "ORB_HUNG_RUN_SECS").bind String.toNat?).getD 3600
  return (Nat.max 300 v).toUInt64

/-- Why a continuation must not dispatch onto `node` now: an operator cordon or the
    node monitor's hung-API cordon. `auto` targets are placed by `AutoPlacement`,
    which already skips both. -/
def continuationNodeBlock? (store : CoreStore) (node : String) : IO (Option String) := do
  let n := node.trimAscii.toString.toLower
  if n.isEmpty || n == "auto" || n.startsWith "auto:" then return none
  if (← loadPersistedNodeCordons store.rootDir).any (·.trimAscii.toString.toLower == n) then
    return some s!"node_cordoned:{node}"
  let hung ← try (pure (← nodeApiHangCause? store node).isSome) catch _ => pure false
  if hung then return some s!"node_hung:{node}"
  return none

/-- A hot loop is not proof of progress indefinitely. The hard cap is measured
    from the last non-CPU signal, never from a previous extension. -/
def remoteTurnSilent (nowSec silence cpuCap lastWork lastCpu : UInt64) : Bool :=
  lastWork != 0 && nowSec ≥ lastWork && nowSec - lastWork ≥ silence &&
    ((nowSec ≥ lastCpu && nowSec - lastCpu ≥ silence) || nowSec - lastWork ≥ max silence cpuCap)

/-- Only a running job can be hung. One queued for a slot has not started.
    Two indexed seeks cover both current seq and the legacy sequence column.
    A coalesced delta's ID can predate the tool that just returned. -/
private def hungTurnSnapshotSql : String :=
  "SELECT m.id, COALESCE(m.run_generation,1), j.created_at, " ++
  "COALESCE(NULLIF(e.created_at,''),e.timestamp,''), COALESCE(e.event_type,''), " ++
  "j.job_id,j.node_id,j.last_progress_epoch,j.last_cpu_epoch,e.id,e.seq,e.sequence " ++
  "FROM missions m JOIN remote_node_jobs j ON j.mission_id=m.id AND j.job_id=COALESCE(" ++
    "NULLIF(m.placement_job_id,''),(SELECT r.remote_job_id FROM mission_runs r WHERE r.mission_id=m.id " ++
    "AND r.generation=m.run_generation AND r.execution_state='running' AND r.remote_job_id<>'' LIMIT 1)," ++
    "(SELECT k.job_id FROM remote_node_jobs k WHERE k.mission_id=m.id AND k.state IN " ++ Orb.States.JobState.executingSql ++ " " ++
    "ORDER BY k.created_at DESC,k.rowid DESC LIMIT 1)) " ++
  "LEFT JOIN mission_events e ON e.id=(SELECT x.id FROM mission_events x WHERE x.id IN (" ++
    "(SELECT a.id FROM mission_events a WHERE a.mission_id=m.id AND a.seq>0 ORDER BY a.seq DESC,a.id DESC LIMIT 1)," ++
    "(SELECT b.id FROM mission_events b WHERE b.mission_id=m.id ORDER BY b.sequence DESC,b.id DESC LIMIT 1)) " ++
    "ORDER BY COALESCE(NULLIF(x.created_at,''),x.timestamp) DESC,x.id DESC LIMIT 1) " ++
  "WHERE m.status='active' AND COALESCE(m.placement_kind,'')<>'client' AND j.state='running' "

/-- A turn stuck in a tool call (e.g. a shell on a broken node) keeps its mission
    `active` and reported `healthy`, and an active mission never takes a wake-up.
    When a turn's remote job has made no progress for `silence` seconds,
    the turn is hung: request cancellation of the job and mark the mission
    `interrupted` (`hung_run`) at the same generation, so its parent is notified and
    any due wake-up fires in the same scheduler tick. Returns the mission IDs it
    interrupted. -/
def interruptHungRemoteTurns
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (nowSec silence : UInt64) : IO (Array String) := do
  if nowSec ≤ silence then return #[]
  let cap := ((← IO.getEnv "ORB_MAX_CPU_ONLY_SILENCE_SECS").bind String.toNat?).getD 14400
  let .ok rows ← execParamQuery store.missionsDb (hungTurnSnapshotSql ++ "ORDER BY m.id;") #[] | return #[]
  let nowIso := formatEpochIso8601Utc nowSec
  let mut interrupted : Array String := #[]
  for i in [1:rows.size] do
    let r := rows[i]!
    let mid := (cell r 0).trimAscii.toString
    let gen := (cell r 1).trimAscii.toString
    -- Last sign of life: the newest transcript event, or the job's start if none since.
    -- A timestamp that cannot be read counts as alive: never stop a turn on a guess.
    let eventAt := (cell r 3).trimAscii.toString
    if !eventAt.isEmpty && (parseIso8601EpochU64? eventAt).isNone then continue
    let lastOutput := max ((parseIso8601EpochU64? (cell r 2)).getD 0) ((parseIso8601EpochU64? eventAt).getD 0)
    let lastWork := max lastOutput (cellNat r 7).toUInt64
    unless remoteTurnSilent nowSec silence cap.toUInt64 lastWork (cellNat r 8).toUInt64 do continue
    let silentMin := (nowSec - lastWork) / 60
    let lastKind := (cell r 4).trimAscii.toString
    let job := cell r 5
    let node := cell r 6
    let .ok settled ← withImmediateTx store.missionsDb do
        -- A fresh event or a replacement job between scan and claim invalidates
        -- the decision. No network request is made until the stop is durable.
        let .ok current ← execParamQueryUnlocked store.missionsDb
            (hungTurnSnapshotSql ++ "AND m.id=?1;") #[mid] | return .error "hung_run_snapshot_failed"
        if current[1]? != some r then return .ok false
        let .ok upd ← execParamQueryUnlocked store.missionsDb
            ("UPDATE missions SET status='interrupted', terminal_reason='hung_run', " ++
             "state_revision=state_revision+1, updated_at=?2 WHERE id=?1 AND status='active' " ++
             "AND COALESCE(run_generation,1)=CAST(?3 AS INTEGER) RETURNING id;")
            #[mid, nowIso, gen] | return .error "hung_run_mission_write_failed"
        if upd.size ≤ 1 then return .ok false
        let .ok stopped ← execParamQueryUnlocked store.missionsDb
            ("UPDATE remote_node_jobs SET state='cancel_requested',updated_at=?2 " ++
             "WHERE job_id=?1 AND mission_id=?3 AND state IN " ++ Orb.States.JobState.executingSql ++ " RETURNING job_id;")
            #[job,nowIso,mid] | return .error "hung_run_stop_failed"
        if stopped.size != 2 then return .error "hung_run_stop_lost"
        let .ok _ ← execParamQueryUnlocked store.missionsDb
            ("UPDATE mission_runs SET execution_state='terminal', terminal_reason='hung_run', updated_at=?2 " ++
             "WHERE mission_id=?1 AND generation=CAST(?3 AS INTEGER) " ++
             "AND execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ ";")
            #[mid, nowIso, gen] | return .error "hung_run_run_write_failed"
        return .ok true
      | continue
    if !settled then continue
    discard <| execParamQuery store.projectsDb
      ("UPDATE remote_jobs SET state='cancel_requested',updated_at=?2 WHERE job_id=?1 " ++
       "AND mission_id=?3 AND state IN " ++ Orb.States.JobState.executingSql ++ ";") #[job,nowIso,mid]
    if !node.isEmpty then
      discard <| deliverRemoteStop store mc? relayHub? mid job node
        s!"Turn made no progress for {silentMin} min" nowIso
    interrupted := interrupted.push mid
    IO.eprintln s!"[hung-run] mission={mid}: turn silent for {silentMin} min (last event: {lastKind}); interrupted"
    let lastNote := if lastKind == "tool_call" then " Its last event was a tool call that never returned."
      else if lastKind.isEmpty then "" else s!" Its last event was `{lastKind}`."
    emitMissionEventAndBroadcast store broadcastHub? mid "error"
      (renderCompact (.obj #[
        ("message", .str s!"The running turn produced no output for {silentMin} min and was stopped.{lastNote} Resume to continue."),
        ("reason", .str "hung_run")])) nowIso
    emitMissionEventAndBroadcast store broadcastHub? mid "mission_status_changed"
      (renderCompact (.obj #[("status", .str "interrupted"), ("reason", .str "hung_run"), ("content", .str "")])) nowIso
  return interrupted

/-- The global due page and the lookup of previously recorded children must
    use the same columns and eligibility rules. -/
private def schedulerColumnsSql : String :=
  "SELECT c.id, c.mission_id, COALESCE(c.run_generation,1), COALESCE(c.due_epoch,0), COALESCE(c.trigger_kind,'time'), " ++
  "COALESCE(c.prompt,''), COALESCE(c.reason,''), COALESCE(c.job_id,''), COALESCE(c.error,''), c.request_id,c.phase, " ++
  schedulerSavedPromptSql ++ " AS saved_prompt, CASE WHEN c.trigger_kind='time' THEN max(0,c.due_epoch-unixepoch(c.created_at)) END "

private def dueChildSql : String :=
  "  (c.trigger_kind IN ('child_mission_terminal','child_mission') AND (c.due_epoch <= CAST(? AS INTEGER) OR " ++
  "     (COALESCE(c.error,'') NOT LIKE 'launch_retry:%' AND " ++ settledChildContinuationSql "c" ++ ")))"

/-- The other armed child-completion notices of `mid` in the scheduler page `rows`
    (`tickContinuationScheduler`'s column order, header row first) that are due with the
    turn being launched for continuation `primary`: same generation, not yet folded into
    another turn, not in launch backoff. Returns `(id, request_id, prompt)`. -/
def coalescableChildNotices (rows : Array (Array String)) (primary mid : String) (gen : UInt64)
    (consumed : Array String) : Array (String × String × String) :=
  (rows.extract 1 rows.size).filterMap fun o =>
    let oid := (cell o 0).trimAscii.toString
    let kind := (cell o 4).trimAscii.toString
    let prompt := if (cell o 5).trimAscii.toString.isEmpty then
        "A child mission has settled. Inspect its result and continue."
      else cell o 5
    if oid != primary && !consumed.contains oid && (cell o 1).trimAscii.toString == mid &&
        (cellNat o 2).toUInt64 == gen && (kind == "child_mission_terminal" || kind == "child_mission") &&
        cellNat o 10 == 1 && (cell o 11).isEmpty && !(cell o 8).startsWith "launch_retry:" && cell o 6 != "remote_goal"
    then some (oid, cell o 9, prompt) else none

/-- A saved turn must reconstruct exactly. An old prompt has child IDs only,
    so require its full text too. Fresh notices need their own transcript entry. -/
private def wakeupDelivery? (basePrompt : String) (saved? : Option JVal)
    (eligible : Array (String × String × String)) :
    Option (String × Array (String × String × String)) := do
  let build := fun (xs : Array (String × String × String)) =>
    String.intercalate "\n\n" (basePrompt :: (xs.map (·.2.2)).toList)
  let some saved := saved? | return (build eligible, eligible)
  let ids := (saved.fieldArr? "coalesced_continuation_ids").getD #[]
  let requests? := saved.fieldArr? "coalesced_request_ids"
  let mut matched := #[]
  for i in [:ids.size] do
    let id ← ids[i]!.asStr?
    let child ← eligible.find? fun c => c.1 == id &&
      requests?.all (fun reqs => (reqs[i]?.bind JVal.asStr?) == some c.2.1)
    matched := matched.push child
  let content ← saved.fieldStr? "content"
  guard (content == build matched)
  return (content, matched)

/-- Evaluate due `mission_continuations` (`time` and `durable_job_terminal`) and wake idle missions. -/
def tickContinuationScheduler
    (store : CoreStore)
    (mc? : Option ManagedComputeStore)
    (relayHub? : Option RelayHub)
    (broadcastHub? : Option BroadcastHub)
    (sup : RemoteJobSupervisor)
    (warmMgr? : Option OrbBin.ClaudeControl.WarmHarnessManager)
    (coreWorkDir : String)
    (localFallbackLaunch? : Option (MissionRecord → String → Option String → WakeupClaim → IO Bool) := none)
    (nowOverride? : Option UInt64 := none) : IO Nat := do
  let nowSec ← match nowOverride? with | some t => pure t | none => nowEpoch
  let nowIso := formatEpochIso8601Utc nowSec
  discard <| migrateLegacyAutomations store nowSec
  discard <| OrbCore.SecretAndApproval.resolveDueUserDecisions store nowSec
  ensureDurableJobsTableLocal store
  -- Query ONLY job IDs actively watched by armed `durable_job_terminal` continuations
  -- against `projectsDb.remote_jobs` (chunked), so arbitrary numbers of historical terminal
  -- rows in `projectsDb.remote_jobs` can never starve `schedule_job_wakeup` (`RUN-11`).
  let mut armedJobIds : Array String := #[]
  if let .ok ajRows ← execParamQuery store.missionsDb
      "SELECT DISTINCT job_id FROM mission_continuations WHERE phase=1 AND trigger_kind IN ('durable_job_terminal','job') AND COALESCE(job_id,'')<>'';" #[] then
    for i in [1:ajRows.size] do
      let jid := (cell ajRows[i]! 0).trimAscii.toString
      if !jid.isEmpty then armedJobIds := armedJobIds.push jid
  let mut projTerminalJobIds : Array String := #[]
  let chunkSz : Nat := 200
  let mut off : Nat := 0
  while off < armedJobIds.size do
    let slice := armedJobIds.extract off (min (off + chunkSz) armedJobIds.size)
    let ph := String.intercalate "," (List.replicate slice.size "?")
    if let .ok pjRows ← execParamQuery store.projectsDb
        s!"SELECT job_id FROM remote_jobs WHERE job_id IN ({ph}) AND state IN {Orb.States.JobState.finishedSql};" slice then
      for i in [1:pjRows.size] do
        let jid := (cell pjRows[i]! 0).trimAscii.toString
        if !jid.isEmpty && !projTerminalJobIds.contains jid then
          projTerminalJobIds := projTerminalJobIds.push jid
    off := off + chunkSz
  let projTermClause :=
    if projTerminalJobIds.isEmpty then "0=1"
    else
      let ph := String.intercalate "," (List.replicate projTerminalJobIds.size "?")
      s!"c.job_id IN ({ph})"
  -- A hung turn must not stay `active` and block its wake-ups forever (`docs/specs/continuation-drain.md`).
  discard <| interruptHungRemoteTurns store mc? relayHub? broadcastHub? nowSec (← hungRunSecs)
  -- Armed wake-ups whose owner is gone or can never resume are settled set-wise before the
  -- page is read, so they neither consume `LIMIT 256` slots nor keep a parent's child live.
  -- A fenced in-flight submission keeps its rows until it resolves. Stale-generation rows are
  -- left to the loop, which retires them only once due (time wake-ups reuse their row ID).
  let notSubmittingSql :=
    "AND trigger_kind<>'decision_pending' AND NOT EXISTS(SELECT 1 FROM remote_node_jobs j " ++
    "WHERE j.mission_id=mission_continuations.mission_id AND j.state IN " ++ Orb.States.JobState.unconfirmedSql ++ " AND " ++
    fencedSubmissionSql "j.payload_json" ++ ")"
  discard <| execParamQuery store.missionsDb
    ("UPDATE mission_continuations SET phase=4, error='mission_not_found', updated_at=?1 WHERE phase=1 " ++
     "AND NOT EXISTS(SELECT 1 FROM missions m WHERE m.id=mission_continuations.mission_id) " ++
     notSubmittingSql ++ ";") #[nowIso]
  discard <| execParamQuery store.missionsDb
    ("UPDATE mission_continuations SET phase=4, error='owner_terminal', updated_at=?1 WHERE phase=1 " ++
     "AND EXISTS(SELECT 1 FROM missions m WHERE m.id=mission_continuations.mission_id AND (" ++
     "COALESCE(m.status,'') IN (" ++ deadContinuationOwnerStatusesSql ++ ") " ++
     "OR (m.status='completed' AND COALESCE(m.terminal_reason,'')='remote_goal_complete'))) " ++
     notSubmittingSql ++ ";") #[nowIso]
  -- Fairness is part of the query, not an accident of row order. Busy or paused/blocked owners
  -- whose generation still matches stay armed without consuming page slots, so even
  -- hundreds of blocked owners or non-terminal durable jobs cannot starve idle work (`RUN-11`).
  let dueRes ← execParamQuery store.missionsDb
    (schedulerHeldSql "c.phase IN (1,2)" ++ schedulerColumnsSql ++
     "FROM mission_continuations c LEFT JOIN missions m ON m.id=c.mission_id " ++
     "WHERE (c.phase = 1 AND (COALESCE(m.placement_kind,'') <> 'client' " ++
     "OR COALESCE(m.status,'') IN ('cancelled','failed','not_feasible','acknowledged') " ++
     "OR COALESCE(m.run_generation,1) <> COALESCE(c.run_generation,1)) " ++
     "AND NOT (COALESCE(m.status,'') IN ('active','pending','waiting_background','paused','blocked','waiting_rate_limit') AND COALESCE(m.run_generation,1)=COALESCE(c.run_generation,1)) " ++
     "AND NOT EXISTS(SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=c.mission_id " ++
     "AND j.state IN " ++ Orb.States.JobState.unconfirmedSql ++ " AND " ++ fencedSubmissionSql "j.payload_json" ++ ") AND (" ++
     "  (c.trigger_kind IN ('time','decision_answer','decision_timeout','dependency_ready') AND c.due_epoch <= CAST(? AS INTEGER)) OR " ++
     "  (c.trigger_kind IN ('durable_job_terminal','job') AND (c.due_epoch <= CAST(? AS INTEGER) OR " ++
     "     (COALESCE(c.error,'') NOT LIKE 'launch_retry:%' AND (" ++
     "       EXISTS(SELECT 1 FROM remote_node_jobs j WHERE j.job_id=c.job_id AND j.state IN " ++ Orb.States.JobState.finishedSql ++ ") " ++
     "       OR (" ++ projTermClause ++ "))))) OR " ++
     dueChildSql ++
     " AND NOT EXISTS(SELECT 1 FROM held h WHERE h.mission_id=c.mission_id AND h.run_generation=c.run_generation " ++
     "AND h.id=c.id AND h.request_id=c.request_id)" ++
     ")) OR (c.phase=2 AND c.reason='remote_goal' AND COALESCE(c.job_id,'')='' " ++
     "AND COALESCE(m.placement_kind,'') <> 'client' " ++
     "AND m.run_generation=c.run_generation AND m.status='awaiting_user' AND m.terminal_reason='remote_goal_continuation' " ++
     "AND NOT EXISTS (SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=c.mission_id " ++
     "AND j.state IN " ++ Orb.States.JobState.unconfirmedSql ++ " AND instr(j.payload_json,'\"goal_generation\":'||c.run_generation||',')>0)) " ++
     "ORDER BY saved_prompt IS NOT NULL DESC, c.due_epoch ASC, c.id ASC LIMIT 256;")
    (#[s!"{nowSec}", s!"{nowSec}"] ++ projTerminalJobIds ++ #[s!"{nowSec}"])
  let .ok rows := dueRes | return 0
  if rows.size ≤ 1 then return 0
  let mut fired : Nat := 0
  -- Rows folded into a turn launched earlier in this tick, and missions parked on a
  -- blocked node: neither is looked at again until the next tick.
  let mut consumed : Array String := #[]
  let mut parkedMissions : Array String := #[]
  for i in [1:rows.size] do
    let r := rows[i]!
    let cid := (cell r 0).trimAscii.toString
    let mid := (cell r 1).trimAscii.toString
    if consumed.contains cid || parkedMissions.contains mid then continue
    let cGen := (cellNat r 2).toUInt64
    let dueEp := (cellNat r 3).toUInt64
    let trigKind := (cell r 4).trimAscii.toString
    let rawPrompt := cell r 5
    let reason := cell r 6
    let jobId := (cell r 7).trimAscii.toString
    -- Launch attempts already made for this wake-up (`launch_retry:N`).
    let rowErr := (cell r 8).trimAscii.toString
    let requestId := cell r 9
    let recoverClaim := cellNat r 10 == 2
    let retrying := rowErr.startsWith "launch_retry:"
    let isChildTrigKind := trigKind == "child_mission_terminal" || trigKind == "child_mission"
    let isJobTrigKind := trigKind == "durable_job_terminal" || trigKind == "job" || isChildTrigKind
    let mut jobDue := !isJobTrigKind || dueEp ≤ nowSec
    -- A wake-up waiting out its retry backoff is not due early, even if its job/child is terminal.
    if !jobDue && !jobId.isEmpty && !retrying then
      if isChildTrigKind then
        if let .ok chRes ← execParamQuery store.missionsDb
            ("SELECT 1 FROM (SELECT ?1 AS job_id) c WHERE " ++ settledChildContinuationSql "c" ++ " LIMIT 1;") #[jobId] then
          if chRes.size > 1 then jobDue := true
      else
        if let .ok jr1 ← execParamQuery store.missionsDb
            ("SELECT 1 FROM remote_node_jobs WHERE job_id=?1 AND state IN " ++ Orb.States.JobState.finishedSql ++ " LIMIT 1;") #[jobId] then
          if jr1.size > 1 then jobDue := true
        if !jobDue then
          if let .ok jr2 ← execParamQuery store.projectsDb
              ("SELECT 1 FROM remote_jobs WHERE job_id=?1 AND state IN " ++ Orb.States.JobState.finishedSql ++ " LIMIT 1;") #[jobId] then
            if jr2.size > 1 then jobDue := true
    if jobDue then
      if let some mr ← getMission? store mid then
        -- Same owner set as the set-based retirement above; checked before the legacy
        -- `completed` normalization below so a finished remote goal is never revived.
        let goalComplete ← if mr.status != "completed" then pure false else do
          match ← execParamQuery store.missionsDb
              "SELECT 1 FROM missions WHERE id=?1 AND COALESCE(terminal_reason,'')='remote_goal_complete';" #[mid] with
          | .ok rs => pure (rs.size > 1)
          | .error _ => pure false
        if isDeadContinuationOwnerStatus mr.status || goalComplete then
          discard <| execParamQuery store.missionsDb
            "UPDATE mission_continuations SET phase=4, error='owner_terminal', updated_at=?2 WHERE id=?1 AND phase=1 AND request_id=?3 AND run_generation=CAST(?4 AS INTEGER);"
            #[cid, nowIso, requestId, s!"{cGen}"]
        else if mr.runGeneration != cGen then
          discard <| execParamQuery store.missionsDb
            "UPDATE mission_continuations SET phase=3, error='stale_run_generation', updated_at=?2 WHERE id=?1 AND phase=1 AND request_id=?3 AND run_generation=CAST(?4 AS INTEGER);"
            #[cid, nowIso, requestId, s!"{cGen}"]
        else if mr.status == "active" || mr.status == "pending" || mr.status == "waiting_background" then
          -- Mission is currently executing a turn; keep armed so it fires once idle
          pure ()
        else if mr.placementKind == "client" then
          -- Client-owned missions run on the user's machine, never on the Core API host.
          pure ()
        else
          -- Placement sticks to the recorded node, so a continuation never dispatches onto a
          -- cordoned or hung node: it stays armed, with the reason on the row and once in the
          -- transcript, until the node is uncordoned or the mission is moved.
          let target? ← resolveMissionRemoteNode? store mc? mid
          let block? ← match target? with
            | some node => continuationNodeBlock? store node
            | none => pure none
          if let some why := block? then
            parkedMissions := parkedMissions.push mid
            let parkErr := s!"parked:{why}"
            if !retrying && rowErr != parkErr then
              discard <| execParamQuery store.missionsDb
                "UPDATE mission_continuations SET error=?2, updated_at=?3 WHERE id=?1 AND phase=1 AND request_id=?4 AND run_generation=CAST(?5 AS INTEGER);"
                #[cid, parkErr, nowIso, requestId, s!"{cGen}"]
              let node := target?.getD ""
              emitMissionEventAndBroadcast store broadcastHub? mid "error"
                (renderCompact (.obj #[
                  ("message", .str s!"Wake-up parked: this mission runs on node `{node}`, which is {if why.startsWith "node_hung" then "not answering" else "cordoned"}. It will run once the node is back or the mission is moved to another node."),
                  ("reason", .str parkErr), ("continuation_id", .str cid)])) nowIso
            continue
          -- If legacy mission was parked in `completed`, normalize to `awaiting_user` so `verifyWakeupContinuationAdmit` (`op=2`) admits
          if mr.status == "completed" then
            discard <| execParamQuery store.missionsDb
              "UPDATE missions SET status='awaiting_user', terminal_reason='awaiting_wakeup', state_revision=state_revision+1, updated_at=?2 WHERE id=?1 AND status='completed';"
              #[mid, nowIso]
          -- A job wake-up is armed with a far deadline; once its job is terminal it is due now.
          if isJobTrigKind && dueEp > nowSec then
            discard <| execParamQuery store.missionsDb
              "UPDATE mission_continuations SET due_epoch=CAST(?2 AS INTEGER) WHERE id=?1 AND phase=1 AND request_id=?3 AND run_generation=CAST(?4 AS INTEGER);"
              #[cid, s!"{nowSec}", requestId, s!"{cGen}"]
          let mut resumeSid? : Option String := none
          if let .ok sRows ← execParamQuery store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
            if sRows.size > 1 then
              let s := (cell sRows[1]! 0).trimAscii.toString
              if !s.isEmpty then resumeSid? := some s

          let basePrompt :=
            if !rawPrompt.trimAscii.toString.isEmpty then rawPrompt
            else if isJobTrigKind && !jobId.isEmpty then
              s!"Durable job `{jobId}` has reached a terminal state. Inspect its result and continue."
            else "Scheduled wakeup triggered. Inspect current status and continue."

          let prepared? : Option (String × WakeupClaim) ←
            if reason == "remote_goal" then
              match ← (if recoverClaim then pure (.ok (.ok mid))
                else actOnContinuation store cid "resume" nowIso nowSec (some (requestId, cGen)) (scheduler := true)) with
              | .ok (.ok _) => pure (some (basePrompt, ⟨cid, requestId, cGen, #[]⟩))
              | _ => pure none
            -- The original launch already owns this transcript entry. Resume the
            -- exact instruction through the claim path without adding a wakeup message.
            else if !retrying && requestId != "quota-wait:" ++ cid && (cell r 11).isEmpty then
              -- B-01/B-02/B-03: Claim the primary, query live eligible phase-1 companions under
              -- the write lock, and persist the durable `user_message` receipt atomically in one
              -- SQLite transaction. If persistence fails, the entire claim rolls back cleanly.
              let prepareFirst : IO (Except String (Option String × Option (String × WakeupClaim × Array String))) := do
                let .ok pRows ← execParamQueryUnlocked store.missionsDb
                    ("SELECT c.phase, COALESCE(c.dispatch_job_id,''), COALESCE(c.error,''), COALESCE(" ++
                     schedulerSavedPromptSql ++ ",'') FROM mission_continuations c " ++
                     "WHERE c.id=?1 AND c.request_id=?2 AND c.run_generation=CAST(?3 AS INTEGER) LIMIT 1;")
                    #[cid, requestId, toString cGen]
                  | return .error "wakeup_primary_read_failed"
                if pRows.size ≤ 1 then return .ok (none, none)
                let pRow := pRows[1]!
                let curPhase := cellNat pRow 0
                let curDisp := (cell pRow 1).trimAscii.toString
                let curErr := (cell pRow 2).trimAscii.toString
                let curSavedRaw := cell pRow 3
                if !curSavedRaw.isEmpty || curErr.startsWith "launch_retry:" then
                  return .ok (none, none)
                if recoverClaim then
                  unless curPhase == 2 && curDisp.isEmpty do return .ok (none, none)
                else
                  match ← actOnContinuationUnlocked store cid "resume" nowIso nowSec (some (requestId, cGen)) (scheduler := true) with
                  | .ok (.ok _) => pure ()
                  | _ => return .ok (none, none)
                let .ok liveChildren ← execParamQueryUnlocked store.missionsDb
                    (schedulerHeldSql "c.phase IN (1,2)" ++ schedulerColumnsSql ++
                     "FROM mission_continuations c WHERE c.mission_id=? AND c.run_generation=CAST(? AS INTEGER) " ++
                     "AND c.phase=1 AND COALESCE(c.dispatch_job_id,'')='' AND c.id<>? AND " ++ dueChildSql ++
                     " AND NOT EXISTS(SELECT 1 FROM held h WHERE h.mission_id=c.mission_id AND h.run_generation=c.run_generation " ++
                     "AND h.id=c.id AND h.request_id=c.request_id) " ++
                     "ORDER BY saved_prompt IS NOT NULL DESC, c.due_epoch ASC, c.id ASC;")
                    #[mid, toString cGen, cid, toString nowSec]
                  | return .error "wakeup_live_companions_read_failed"
                let eligible := coalescableChildNotices liveChildren cid mid cGen #[]
                let some (effPrompt, companions) := wakeupDelivery? basePrompt none eligible
                  | return .ok (none, none)
                let claim : WakeupClaim := ⟨cid, requestId, cGen, companions.map fun c => (c.1, c.2.1)⟩
                let payload := renderCompact (.obj #[
                  ("type", .str "user_message"),
                  ("content", .str effPrompt),
                  ("source", .str "wakeup"),
                  ("metadata", wakeupMetadata (if reason == "remote_goal" then reason else trigKind) (cell r 12).toNat?),
                  ("continuation_id", .str cid), ("wakeup_request_id", .str requestId),
                  ("coalesced_continuation_ids", .arr (companions.map fun c => JVal.str c.1)),
                  ("coalesced_request_ids", .arr (companions.map fun c => JVal.str c.2.1))
                ])
                return .ok (some payload, some (effPrompt, claim, companions.map (·.1)))
              match ← appendPreparedMissionEvent store mid "user_message" nowIso prepareFirst with
              | .error _ =>
                parkedMissions := parkedMissions.push mid
                pure none
              | .ok (_, _, none) => pure none
              | .ok (seq, payload, some (effPrompt, claim, compIds)) =>
                if !(← isBroadcastHubBridged broadcastHub?) then
                  publishControlEvent broadcastHub? "user_message" payload (some mid) (some seq)
                consumed := consumed ++ compIds
                pure (some (effPrompt, claim))
            else do
              if !(cell r 11).isEmpty then
                parkedMissions := parkedMissions.push mid
              let txRes ← withImmediateTx store.missionsDb do
                let .ok pRows ← execParamQueryUnlocked store.missionsDb
                    ("SELECT c.phase, COALESCE(c.dispatch_job_id,''), COALESCE(" ++
                     schedulerSavedPromptSql ++ ",'') FROM mission_continuations c " ++
                     "WHERE c.id=?1 AND c.request_id=?2 AND c.run_generation=CAST(?3 AS INTEGER) LIMIT 1;")
                    #[cid, requestId, toString cGen]
                  | return .error "wakeup_saved_primary_read_failed"
                if pRows.size ≤ 1 then return .ok none
                let pRow := pRows[1]!
                let curPhase := cellNat pRow 0
                let curDisp := (cell pRow 1).trimAscii.toString
                let curSavedRaw := cell pRow 2
                let liveSaved? := if curSavedRaw.isEmpty then none else some ((OrbBin.Json.parse curSavedRaw).toOption.getD .null)
                if recoverClaim then
                  unless curPhase == 2 && curDisp.isEmpty do return .ok none
                else
                  match ← actOnContinuationUnlocked store cid "resume" nowIso nowSec (some (requestId, cGen)) (scheduler := true) with
                  | .ok (.ok _) => pure ()
                  | _ => return .ok none
                let children ←
                  match liveSaved? with
                  | some saved =>
                    let ids := (saved.fieldArr? "coalesced_continuation_ids").getD #[]
                    if ids.isEmpty then pure #[]
                    else do
                      let .ok ch ← execParamQueryUnlocked store.missionsDb
                          (schedulerColumnsSql ++ "FROM mission_continuations c WHERE c.mission_id=? " ++
                           "AND c.run_generation=CAST(? AS INTEGER) AND c.phase=1 AND COALESCE(c.dispatch_job_id,'')='' " ++
                           "AND c.id IN (SELECT value FROM json_each(?) WHERE type='text') AND " ++ dueChildSql ++
                           " ORDER BY saved_prompt IS NOT NULL DESC, c.due_epoch ASC, c.id ASC;")
                          #[mid, toString cGen, renderCompact (.arr ids), toString nowSec]
                        | return .error "wakeup_saved_companions_read_failed"
                      pure ch
                  | none =>
                    let .ok ch ← execParamQueryUnlocked store.missionsDb
                        (schedulerHeldSql "c.phase IN (1,2)" ++ schedulerColumnsSql ++
                         "FROM mission_continuations c WHERE c.mission_id=? AND c.run_generation=CAST(? AS INTEGER) " ++
                         "AND c.phase=1 AND COALESCE(c.dispatch_job_id,'')='' AND c.id<>? AND " ++ dueChildSql ++
                         " AND NOT EXISTS(SELECT 1 FROM held h WHERE h.mission_id=c.mission_id AND h.run_generation=c.run_generation " ++
                         "AND h.id=c.id AND h.request_id=c.request_id) " ++
                         "ORDER BY saved_prompt IS NOT NULL DESC, c.due_epoch ASC, c.id ASC;")
                        #[mid, toString cGen, cid, toString nowSec]
                      | return .error "wakeup_retry_companions_read_failed"
                    pure ch
                let eligible := if requestId == "quota-wait:" ++ cid then #[] else coalescableChildNotices children cid mid cGen #[]
                match wakeupDelivery? basePrompt liveSaved? eligible with
                | none =>
                  -- Never replay a cancelled notice or silently shrink a stored turn.
                  discard <| execParamQueryUnlocked store.missionsDb
                    ("UPDATE mission_continuations SET phase=3,error='wakeup_delivery_uncertain',updated_at=?4 " ++
                     "WHERE id=?1 AND request_id=?2 AND run_generation=CAST(?3 AS INTEGER) AND phase=2 AND dispatch_job_id='';")
                    #[cid, requestId, toString cGen, nowIso]
                  return .ok none
                | some (effPrompt, companions) =>
                  let claim : WakeupClaim := ⟨cid, requestId, cGen, companions.map fun c => (c.1, c.2.1)⟩
                  return .ok (some (effPrompt, claim, companions.map (·.1)))
              match txRes with
              | .ok (some (effPrompt, claim, compIds)) =>
                consumed := consumed ++ compIds
                pure (some (effPrompt, claim))
              | _ => pure none

          if let some (effPrompt, claim) := prepared? then
            let mut launchedOk := false
            let mut goalDispatchError := "remote_goal_node_missing"
            let mut transientErr? : Option String := none
            match target? with
            | some targetNode =>
              let spec : RemoteTurnSpec := {
                missionId        := mid
                targetNodeId     := targetNode
                backend          := mr.backend
                modelOverride    := mr.modelOverride
                modelEffort      := mr.modelEffort
                workingDirectory := mr.workingDirectory
                project          := mr.project
                ownerUserId      := mr.ownerUserId
                authorityMode    := mr.authorityMode
                placementKind    := mr.placementKind
                reservedDiskGib  := mr.reservedDiskGib
                tagsJson         := mr.tagsJson
                prompt           := effPrompt
                resumeSessionId? := resumeSid?
                goalDispatch?    := if reason == "remote_goal" then some (cid, cGen) else none
                wakeupClaim?     := if reason == "remote_goal" then none else some claim
              }
              let result ← if reason == "remote_goal" && !(resumeSid?.any (resumableGoalSession mr.backend)) then pure (.error "remote_goal_session_missing")
                else submitRemoteMissionTurn store mc? relayHub? broadcastHub? sup coreWorkDir spec nowSec
              match result with
              | .ok _ =>
                launchedOk := true
                fired := fired + 1
              | .error dispErr =>
                goalDispatchError := dispErr
                let fencedRemote :=
                  dispErr == "remote_wakeup_dispatch_fenced" ||
                  dispErr == "remote_launch_intent_failed:wakeup_claim_fenced" ||
                  dispErr.endsWith "remote_authority_revoked" ||
                  dispErr == "remote_goal_dispatch_fenced"
                if !fencedRemote then
                  -- A transient failure of a re-armable wake-up is retried quietly (checked after
                  -- the claim settles below); everything else is shown at once.
                  if reason != "remote_goal" && ((quotaWakeEpoch? dispErr).isSome || OrbCore.NodeLoginSync.transientDispatchError dispErr) then
                    transientErr? := some dispErr
                  else
                    emitMissionEventAndBroadcast store broadcastHub? mid "error"
                      (renderCompact (.obj #[("message", .str s!"Wakeup dispatch failed: {dispErr}")])) nowIso
            | none =>
              if let some launchLocal := (if reason == "remote_goal" then none else localFallbackLaunch?) then
                let ok ← launchLocal mr effPrompt resumeSid? claim
                if ok then
                  launchedOk := true
                  fired := fired + 1
                else
                  let mut stoppedOrArchived := false
                  if let .ok sRows ← execParamQuery store.missionsDb
                      "SELECT COALESCE(status,''), COALESCE(terminal_reason,'') FROM missions WHERE id=?1 LIMIT 1;" #[mid] then
                    if sRows.size > 1 then
                      let curSt := (cell sRows[1]! 0).trimAscii.toString
                      let curTr := (cell sRows[1]! 1).trimAscii.toString
                      stoppedOrArchived := curTr == "hosted_stop" || curTr == "remote_goal_stopped" || curTr == "full_access_revoked" || curSt == "acknowledged" || curSt == "cancelled"
                  if !stoppedOrArchived && !claim.companions.isEmpty then
                    let companionOk ← withImmediateTx store.missionsDb do
                      verifyWakeupCompanionsOwnedUnlocked store.missionsDb mid claim.generation claim.companions
                    if let .ok false := companionOk then stoppedOrArchived := true
                  if !stoppedOrArchived then
                    emitMissionEventAndBroadcast store broadcastHub? mid "error"
                      (renderCompact (.obj #[("message", .str "Wakeup launch failed")])) nowIso
              else
                let _ := warmMgr?
                pure ()

            -- Never allocate a second job after a Goal dispatch with unknown acceptance.
            if reason == "remote_goal" && !launchedOk then
              if goalDispatchError == "remote_goal_dispatch_fenced" then continue
              discard <| execParamQuery store.missionsDb
                "UPDATE mission_continuations SET phase=4,error=?2,updated_at=?3 WHERE id=?1 AND phase=2;"
                #[cid, goalDispatchError, nowIso]
              discard <| execParamQuery store.missionsDb
                "UPDATE missions SET terminal_reason='remote_goal_dispatch_blocked',state_revision=state_revision+1,updated_at=?2 WHERE id=?1 AND run_generation=CAST(?3 AS INTEGER) AND terminal_reason='remote_goal_continuation';"
                #[mid, nowIso, s!"{cGen}"]
              continue
            if reason == "remote_goal" then
              discard <| execParamQuery store.missionsDb
                "UPDATE mission_continuations SET phase=4, updated_at=?2 WHERE id=?1 AND phase=2;"
                #[cid, nowIso]

            else
              discard <| withImmediateTx store.missionsDb do
                -- A bound remote attempt is settled by the submitter or by
                -- reconciliation, never by the scheduler's transport result.
                settleWakeupClaimUnlocked store claim "" launchedOk 0 nowSec (quotaDue? := transientErr?.bind quotaWakeEpoch?)
              if let some dispErr := transientErr? then
                let rearmed : Bool ← match ← execParamQuery store.missionsDb
                    "SELECT 1 FROM mission_continuations WHERE id=?1 AND phase=1 LIMIT 1;" #[cid] with
                  | .ok rows => pure (rows.size > 1)
                  | .error _ => pure false
                if rearmed then
                  IO.eprintln s!"[wakeup] mission={mid} continuation={cid}: dispatch failed transiently ({dispErr}); re-armed"
                else
                  emitMissionEventAndBroadcast store broadcastHub? mid "error"
                    (renderCompact (.obj #[("message", .str s!"Wakeup dispatch failed: {dispErr}")])) nowIso
      else
        discard <| execParamQuery store.missionsDb
          "UPDATE mission_continuations SET phase=4, error='mission_not_found', updated_at=?2 WHERE id=?1 AND phase=1;"
          #[cid, nowIso]
  return fired

end OrbCore.RemoteDispatch
