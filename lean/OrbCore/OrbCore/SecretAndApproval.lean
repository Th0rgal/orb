/-
  OrbCore.SecretAndApproval: Bitwarden (`bws`) Secret Broker, Hardware Approval Devices & Queue,
  Cross-Mission Read Access Grants, Privilege Broker Routes, and Cross-Project Move Secret Preflight
  (`0 import Lean`, `0 sorryAx`). Never logs or echoes plaintext secret values.
-/
import LeanSys
import Orb.Spec
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.PrivdShared
import OrbCore.Store
import OrbCore.R7Core
import OrbCore.LegacyHydrate
import OrbCore.ApprovalSignature
import OrbCore.ManagedAttackPreflight

namespace OrbCore.SecretAndApproval

open LeanSys.Auth
open OrbBin.Json
open OrbBin.PosixExt
open OrbCore.Store
open OrbCore.R7Core
open OrbCore.LegacyHydrate

private def secretApprovalTtlSec : UInt64 := 300

private def secretRequestMatches (r : JVal) (missionId projectSlug secretName callerSubject : String) : Bool :=
  (r.fieldStr? "kind").getD "" == "secret_get" &&
  (r.fieldStr? "mission_id").getD "" == missionId &&
  (r.fieldStr? "secret_name").getD "" == secretName &&
  (r.fieldStr? "project").getD "" == projectSlug &&
  (callerSubject.isEmpty || (r.fieldStr? "requester_subject").getD "" == callerSubject)

private def secretRequestStatusAt (r : JVal) (nowEpochSec : UInt64)
    (fallback : Option String := none) : Option String := do
  let status ← ((r.fieldStr? "status").orElse (fun _ => r.fieldStr? "state")).orElse (fun _ => fallback)
  if status == "pending" && (r.fieldUInt64? "expires_at_epoch").any (· ≤ nowEpochSec) then
    return "expired"
  return status

private def secretRequestIsLive (r : JVal) (nowEpochSec : UInt64) : Bool :=
  secretRequestStatusAt r nowEpochSec == some "pending"

private def secretApprovalIsLive (r : JVal) (nowEpochSec : UInt64) : Bool :=
  (r.fieldStr? "status").getD "" == "approved" &&
    match r.fieldUInt64? "expires_at_epoch" with
    | some exp => nowEpochSec < exp
    | none => true

/-! ## Private JSON File Helpers under `.sandboxed-sh/` -/

private def readDataJsonObj (dataRoot fileName : String) : IO JVal := do
  let p := System.FilePath.mk s!"{dataRoot}/{fileName}"
  if !(← p.pathExists) then return .obj #[]
  match ← (try some <$> IO.FS.readFile p catch _ => pure none) with
  | none => return .obj #[]
  | some raw =>
    match OrbBin.Json.parse raw with
    | .ok v@(.obj _) => return v
    | .ok (.arr xs) => return .obj #[("items", .arr xs)]
    | _ => return .obj #[]

private def writeDataJsonObj (dataRoot fileName : String) (v : JVal) : IO (Except String Unit) :=
  writeAtomicPrivate0600 (System.FilePath.mk s!"{dataRoot}/{fileName}") ((renderPretty v) ++ "\n").toUTF8

private def grantIsActive (g : JVal) (nowEpochSec : UInt64) (nowIso : String) : Bool :=
  let rev := (g.fieldStr? "revoked_at").getD ""
  if !rev.isEmpty then false
  else
    match g.fieldUInt64? "expires_at_epoch" with
    | some exp => nowEpochSec < exp
    | none =>
      let expIso := (g.fieldStr? "expires_at").getD ""
      expIso.isEmpty || decide (nowIso < expIso)

private def grantMatchesMissions (v : JVal) (missionIds : Array String) : Bool :=
  let mid := (v.fieldStr? "mission_id").getD ""
  let rmid := (v.fieldStr? "root_mission_id").getD ""
  (!mid.isEmpty && missionIds.contains mid) || (!rmid.isEmpty && missionIds.contains rmid)

/-! ## `#1545` Cross-Project Mission Move Secret-Approval Preflight & Transfer -/

/-- Inspect `.sandboxed-sh/secret_broker.json` before moving `movingMissionIds` across projects.
    Returns `some bodyJson` (`HTTP 409`, `code = "approval_transfer_confirmation_required"`) when
    active grants or pending secret requests would cross project boundaries under `policy == "check"`. -/
def inspectCrossProjectSecretTransfer
    (dataRoot : String)
    (movingMissionIds : Array String)
    (targetProject : String)
    (nowEpochSec : UInt64) : IO (Option String) := do
  if movingMissionIds.isEmpty then return none
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let broker ← readDataJsonObj dataRoot "secret_broker.json"
  let grants := (broker.fieldArr? "grants").getD #[]
  let requests := (broker.fieldArr? "requests").getD #[]
  let activeGrants := grants.filter (fun g => grantMatchesMissions g movingMissionIds && grantIsActive g nowEpochSec nowIso)
  let pendingReqs := requests.filter (fun r =>
    grantMatchesMissions r movingMissionIds && ((r.fieldStr? "status").getD "") == "pending")
  if activeGrants.isEmpty && pendingReqs.isEmpty then
    return none
  let targetLabel := let t := targetProject.trimAscii.toString; if t.isEmpty then "default" else t
  let redactReq (r : JVal) : JVal :=
    (r.removeField "encrypted_value").removeField "value"
  let safePending := pendingReqs.map redactReq
  return some (renderCompact (.obj #[
    ("code", .str "approval_transfer_confirmation_required"),
    ("error", .str "Moving across projects affects active secret approvals."),
    ("target_project", .str targetLabel),
    ("grants", .arr activeGrants),
    ("active_grants", .arr activeGrants),
    ("pending_requests", .arr safePending)
  ]))

private def readMoveBroker (dataRoot : String) : IO (Except String JVal) := do
  let raw ← try IO.FS.readFile s!"{dataRoot}/secret_broker.json" catch e =>
    match e with
    | .noFileOrDirectory .. => return .ok (.obj #[])
    | _ => return .error "secret_policy_read_failed"
  let .ok broker@(.obj _) := OrbBin.Json.parse raw | return .error "secret_policy_invalid_broker"
  for field in #["grants", "requests"] do
    if (broker.field? field).isSome && (broker.fieldArr? field).isNone then
      return .error "secret_policy_invalid_broker"
  return .ok broker

def moveApprovalIds (root mission nowIso : String) (epoch : UInt64) : IO (Except String (Array (String × String))) := do
  let .ok broker ← readMoveBroker root | return .error "secret_policy_read_failed"
  let mut targets := #[]
  for kind in #["grants", "requests"] do
    for item in (broker.fieldArr? kind).getD #[] do
      if grantMatchesMissions item #[mission] && (if kind == "grants" then grantIsActive item epoch nowIso else item.fieldStr? "status" == some "pending") then
        let id := (item.fieldStr? "id").getD ""
        if id.isEmpty then return .error "secret_policy_missing_approval_id"
        targets := targets.push (kind, id)
  return .ok targets

def applyCrossProjectSecretPolicy (dataRoot kind id targetProject policy nowIso : String)
    (nowEpochSec : UInt64) : IO (Except String Unit) := do
  let .ok broker ← readMoveBroker dataRoot | return .error "secret_policy_read_failed"
  let grants := (broker.fieldArr? "grants").getD #[]
  let requests := (broker.fieldArr? "requests").getD #[]
  if grants.isEmpty && requests.isEmpty then return .ok ()
  let nextProjVal : JVal := if targetProject.trimAscii.isEmpty then .null else .str targetProject.trimAscii.toString
  let (nextGrants, nextReqs) :=
    if policy == "revoke" then
      let gs := grants.map fun g =>
        if kind == "grants" && g.fieldStr? "id" == some id && grantIsActive g nowEpochSec nowIso then
          g.setField "revoked_at" (.str nowIso)
        else g
      let rs := requests.map fun r =>
        if kind == "requests" && r.fieldStr? "id" == some id && ((r.fieldStr? "status").getD "") == "pending" then
          (r.setField "status" (.str "cancelled")).setField "decided_at" (.str nowIso)
        else r
      (gs, rs)
    else if policy == "keep" then
      let gs := grants.map fun g =>
        if kind == "grants" && g.fieldStr? "id" == some id && grantIsActive g nowEpochSec nowIso then
          g.setField "project" nextProjVal
        else g
      let rs := requests.map fun r =>
        if kind == "requests" && r.fieldStr? "id" == some id && ((r.fieldStr? "status").getD "") == "pending" then
          r.setField "project" nextProjVal
        else r
      (gs, rs)
    else
      (grants, requests)
  let updated := (broker.setField "grants" (.arr nextGrants)).setField "requests" (.arr nextReqs)
  writeDataJsonObj dataRoot "secret_broker.json" updated

/-! ## Bitwarden Secrets Manager (`bws`) Wrapper -/

private def resolveBwsToken? (workingDir dataRoot : String) : IO (Option String) := do
  if let some envTok ← firstEnvNonEmpty ["BWS_ACCESS_TOKEN", "BITWARDEN_ACCESS_TOKEN"] then
    return some envTok.trimAscii.toString
  let key32? ← loadPrivateKeyBytes? workingDir dataRoot
  let settings ← readSettingsJson dataRoot
  let bwObj := (settings.field? "bitwarden").getD (.obj #[])
  -- `encrypted_access_token` is the stored field; the other two names are read for older settings files.
  if let some rawTok := ((bwObj.fieldStr? "encrypted_access_token").orElse (fun _ => bwObj.fieldStr? "access_token")).orElse
      (fun _ => settings.fieldStr? "bws_access_token") then
    if let .ok dec ← decryptEnvValue key32? rawTok then
      let clean := dec.trimAscii.toString
      if !clean.isEmpty then return some clean
  let bwFile ← readDataJsonObj dataRoot "bitwarden.json"
  if let some rawTok := bwFile.fieldStr? "access_token" then
    if let .ok dec ← decryptEnvValue key32? rawTok then
      let clean := dec.trimAscii.toString
      if !clean.isEmpty then return some clean
  return none

private def runBwsJson (bwsToken : String) (args : Array String) : IO (Except String JVal) := do
  let envVars : Array (String × Option String) := #[("BWS_ACCESS_TOKEN", some bwsToken)]
  let out ← (try
    some <$> IO.Process.output { cmd := "bws", args := args ++ #["--output", "json"], env := envVars }
  catch _ => pure none)
  let some procOut := out
    | return .error "bws CLI is not installed or unavailable"
  if procOut.exitCode != 0 then
    return .error "bws command failed"
  match OrbBin.Json.parse procOut.stdout with
  | .ok jv => return .ok jv
  | .error _ => return .error "bws returned invalid JSON"

/-- Use a pipe for update fields and the token. Neither argv nor stderr carries secret data. -/
private def editBitwardenSecret (token id dataRoot : String) (fields : JVal) : IO (Except String JVal) := do
  try
    let request := JVal.obj #[("token", .str token), ("id", .str id),
      ("lock_dir", .str dataRoot), ("fields", fields)]
    let out ← IO.Process.output {
      cmd := "/usr/bin/timeout"
      args := #["--kill-after=5", "60", "/usr/bin/python3", "-I", "-X", "utf8", "-c", include_str "bitwarden_edit.py"] }
      (some (renderCompact request))
    if out.exitCode == 0 then
      if let .ok detail := OrbBin.Json.parse out.stdout then return .ok detail
    return .error "bitwarden_edit_failed"
  catch _ => return .error "bitwarden_edit_failed"

/-- `bws --version`, or none when the CLI is missing. -/
private def bwsVersion? : IO (Option String) := do
  let out ← (try some <$> IO.Process.output { cmd := "bws", args := #["--version"] } catch _ => pure none)
  match out with
  | some o => if o.exitCode == 0 then pure (some o.stdout.trimAscii.toString) else pure none
  | none => pure none

def listBitwardenProjectsAndSecrets (workingDir dataRoot : String) : IO (Except String (Array JVal × Array JVal)) := do
  let some tok ← resolveBwsToken? workingDir dataRoot
    | return .error "Bitwarden Secrets Manager is not configured"
  let projsJv ← match ← runBwsJson tok #["project", "list"] with
    | .ok (.arr ps) => pure ps
    | .ok _ => return .error "invalid_bws_projects_response"
    | .error e => return .error e
  let secsJv ← match ← runBwsJson tok #["secret", "list"] with
    | .ok (.arr ss) => pure ss
    | .ok _ => return .error "invalid_bws_secrets_response"
    | .error e => return .error e
  -- Redact `value` from metadata listing!
  let redactedSecs := secsJv.map (fun s => s.removeField "value")
  return .ok (projsJv, redactedSecs)

/-- The broker document with `default_access` taken from `settings.bitwarden.default_access`, where the
    Bitwarden settings page stores it. Entries only present in `secret_broker.json` are kept. -/
def readSecretBrokerWithDefaults (dataRoot : String) : IO JVal := do
  let broker ← readDataJsonObj dataRoot "secret_broker.json"
  let settings ← readSettingsJson dataRoot
  match (settings.field? "bitwarden").bind (·.field? "default_access") with
  | some (.obj pairs) =>
    let merged := pairs.foldl (fun acc (slug, projs) => acc.setField slug projs)
      ((broker.field? "default_access").getD (.obj #[]))
    return broker.setField "default_access" merged
  | _ => return broker

/-! ## Cross-Mission Read Access Grants (`.sandboxed-sh/mission_access.json`) -/

/-- Typed requester identity for access/secret grants. Missions and external
    sessions never compare equal; an empty subject is anonymous. -/
def requesterSubject (callerMissionId callerSubject : String) : String :=
  let subj := callerSubject.trimAscii.toString
  if !subj.isEmpty then subj
  else if !callerMissionId.isEmpty then "mission:" ++ callerMissionId
  else ""

private def grantMatchesRequester
    (g : JVal) (callerMissionId callerSubject : String) : Bool :=
  let subject := requesterSubject callerMissionId callerSubject
  if subject.isEmpty then false
  else
    let stored := (g.fieldStr? "requester_subject").getD "" |>.trimAscii.toString
    if !stored.isEmpty then stored == subject
    else
      -- Legacy grants had no subject. They remain readable only by the same
      -- nonempty mission, never by an external session.
      !callerMissionId.isEmpty &&
        ((g.fieldStr? "requester_mission_id").getD "" == callerMissionId ||
         (g.fieldStr? "mission_id").getD "" == callerMissionId)

def hasApprovedMissionReadAccess (dataRoot callerMissionId targetMissionId : String)
    (nowEpochSec : UInt64) (callerSubject : String := "") : IO Bool := do
  if (requesterSubject callerMissionId callerSubject).isEmpty || targetMissionId.isEmpty then return false
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let doc ← readDataJsonObj dataRoot "mission_access.json"
  let grants := (doc.fieldArr? "grants").getD #[]
  return grants.any fun g =>
    grantMatchesRequester g callerMissionId callerSubject &&
    (g.fieldStr? "target_mission_id").getD "" == targetMissionId &&
    grantIsActive g nowEpochSec nowIso

def mcpRequestMissionAccess
    (dataRoot callerMissionId targetMissionId reason : String)
    (ttlHours : Nat) (nowEpochSec : UInt64) (callerSubject : String := "") : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let subject := requesterSubject callerMissionId callerSubject
  if subject.isEmpty then
    return .obj #[("status", .str "denied"), ("error", .str "requester_subject_required")]
  let doc ← readDataJsonObj dataRoot "mission_access.json"
  let grants := (doc.fieldArr? "grants").getD #[]
  if grants.any (fun g =>
      grantMatchesRequester g callerMissionId callerSubject &&
      (g.fieldStr? "target_mission_id").getD "" == targetMissionId &&
      grantIsActive g nowEpochSec nowIso) then
    return .obj #[
      ("status", .str "approved"),
      ("target_mission_id", .str targetMissionId)
    ]
  let reqs := (doc.fieldArr? "requests").getD #[]
  if let some existing := reqs.find? (fun r =>
      grantMatchesRequester r callerMissionId callerSubject &&
      (r.fieldStr? "target_mission_id").getD "" == targetMissionId &&
      (r.fieldStr? "status").getD "" == "pending") then
    return .obj #[
      ("status", .str "pending"),
      ("request_id", .str ((existing.fieldStr? "id").getD "")),
      ("target_mission_id", .str targetMissionId)
    ]
  let reqId ← newUuidV4
  let clampedHours := Nat.min 168 (Nat.max 1 ttlHours)
  let newReq := JVal.obj #[
    ("id", .str reqId),
    ("requester_mission_id", .str callerMissionId),
    ("requester_subject", .str subject),
    ("target_mission_id", .str targetMissionId),
    ("scope", .str "read"),
    ("reason", .str reason),
    ("ttl_hours", JVal.nat clampedHours),
    ("status", .str "pending"),
    ("created_at", .str nowIso)
  ]
  discard <| writeDataJsonObj dataRoot "mission_access.json" (doc.setField "requests" (.arr (reqs.push newReq)))
  return .obj #[
    ("status", .str "pending"),
    ("request_id", .str reqId),
    ("target_mission_id", .str targetMissionId)
  ]

def mcpListMissionAccess (dataRoot callerMissionId : String) (nowEpochSec : UInt64)
    (callerSubject : String := "") : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  if requesterSubject callerMissionId callerSubject |>.isEmpty then
    return .obj #[("requests", .arr #[]), ("grants", .arr #[])]
  let doc ← readDataJsonObj dataRoot "mission_access.json"
  let reqs := ((doc.fieldArr? "requests").getD #[]).filter (fun r =>
    grantMatchesRequester r callerMissionId callerSubject)
  let grants := ((doc.fieldArr? "grants").getD #[]).filter (fun g =>
    grantMatchesRequester g callerMissionId callerSubject &&
    grantIsActive g nowEpochSec nowIso)
  return .obj #[("requests", .arr reqs), ("grants", .arr grants)]

/-! ## MCP Secret Broker Tools (`secret_list`, `secret_get`, `secret_request`, `secret_put`, `secret_delete`, `secret_move`) -/

/-- Cloud-compute provider credentials reserved for Core's managed-machine control plane. A mission
    holding one could rent machines outside Core's ownership tracking, spend caps and reaper. -/
def isCoreReservedComputeSecret (key : String) : Bool :=
  OrbCore.ManagedAttackPreflight.reserved key ||
  #["BOAT_API_KEY", "LEANCI_API_KEY", "LEANCI_TOKEN", "BOOST_API_KEY", "BOOST_TOKEN",
    "HETZNER_CLOUD_APIKEY", "HCLOUD_TOKEN", "SCALEWAY_SECRET_KEY", "SCALEWAY_KEY_ID",
    "SCW_SECRET_KEY", "SCW_ACCESS_KEY", "VASTAI_API_KEY", "VAST_API_KEY", "RUNPOD_API_KEY",
    "COLAB_API_TOKEN", "COLAB_API_DOTENV_PRIVATE_KEY"].contains key.trimAscii.toString.toUpper

/-- The only secrets an untrusted managed machine may receive. -/
def isAllowlistedManagedSecret (key : String) : Bool :=
  #["GITHUB_TOKEN", "GH_TOKEN"].contains key.trimAscii.toString.toUpper

/-- `Orb.Kernel.computeSecretGate` applied to `secret_get`: reserved compute keys are never delivered,
    and a caller on a managed machine receives allowlisted secrets only. -/
def admitsSecretDelivery (key : String) (callerOnManagedNode : Bool) : Bool :=
  Orb.Kernel.computeSecretGate
    (if isCoreReservedComputeSecret key then 1 else 0)
    (if callerOnManagedNode then 1 else 0)
    (if isAllowlistedManagedSecret key then 1 else 0)
    0 == 257

/-- Core-only resolution for the operator's reserved sealing path. This value
    must never be placed in an MCP response, file delivery, action receipt or log. -/
def resolveReservedComputeVaultSecret (workingDir dataRoot key : String) : IO (Except String String) := do
  if !isCoreReservedComputeSecret key then return .error "not_core_reserved"
  let some token ← resolveBwsToken? workingDir dataRoot
    | return .error "reserved_secret_vault_unconfigured"
  let .ok (_, secrets) ← listBitwardenProjectsAndSecrets workingDir dataRoot
    | return .error "reserved_secret_vault_unavailable"
  let matchingSecrets := secrets.filter (fun secret => secret.fieldStr? "key" == some key)
  if matchingSecrets.size != 1 then return .error "reserved_secret_missing_or_ambiguous"
  let some id := matchingSecrets[0]!.fieldStr? "id"
    | return .error "reserved_secret_missing_id"
  let .ok secret ← runBwsJson token #["secret", "get", id]
    | return .error "reserved_secret_vault_unavailable"
  let value := (secret.fieldStr? "value").getD "" |>.trimAscii.toString
  if value.isEmpty then return .error "reserved_secret_empty"
  return .ok value

/-- Compatibility for single-provider sealing; batch sealing deliberately uses
    the vault-only resolver so both instances use the same Bitwarden entries. -/
def resolveReservedComputeSecret (workingDir dataRoot key : String) : IO (Except String String) := do
  if !isCoreReservedComputeSecret key then return .error "not_core_reserved"
  if let some value ← IO.getEnv key then
    let clean := value.trimAscii.toString
    if !clean.isEmpty then return .ok clean
  resolveReservedComputeVaultSecret workingDir dataRoot key

/-- Names only. Disabled providers are included when their vault key exists;
    duplicates are refused before any provider is resealed. -/
def configuredReservedComputeProviders (workingDir dataRoot : String) : IO (Except String (Array String)) := do
  let .ok (_, secrets) ← listBitwardenProjectsAndSecrets workingDir dataRoot
    | return .error "reserved_secret_vault_unavailable"
  let mut providers : Array String := #[]
  for provider in OrbCore.ManagedProvider.registry do
    let matching := secrets.filter (fun secret => secret.fieldStr? "key" == some provider.secretName)
    if matching.size > 1 then return .error "reserved_secret_ambiguous"
    if matching.size == 1 then providers := providers.push provider.name
  return .ok providers

private def defaultBwProjectsForSlug (broker : JVal) (projectSlug : String) : Array String :=
  if projectSlug.isEmpty then #[]
  else
    match (broker.field? "default_access").bind (·.field? projectSlug) with
    | some (.arr xs) => xs.filterMap JVal.asStr?
    | some (.obj kvs) =>
      match (JVal.obj kvs).fieldArr? "bitwarden_projects" with
      | some xs => xs.filterMap JVal.asStr?
      | none => #[]
    | _ => #[]

private def missionHasBwProjectAccess
    (broker : JVal) (missionId projectSlug bwProjName bwProjId : String)
    (nowEpochSec : UInt64) (nowIso : String) (callerSubject : String := "") : Bool :=
  let defaults := defaultBwProjectsForSlug broker projectSlug
  if defaults.any (fun d => d == "all" || d == bwProjName || (!bwProjId.isEmpty && d == bwProjId)) then
    true
  else
    let grants := (broker.fieldArr? "grants").getD #[]
    grants.any fun g =>
      grantMatchesRequester g missionId callerSubject &&
      grantIsActive g nowEpochSec nowIso &&
      let gp := (g.fieldStr? "bitwarden_project").getD ""
      (gp == "all" || gp == bwProjName || (!bwProjId.isEmpty && gp == bwProjId))

/-- True when the local secret broker holds an active grant or live approved request
    for `HINDSIGHT_API_KEY` or `SPARK_MEMORY_API_TOKEN` for this mission/subject.
    Uses local broker state only (no network I/O) and defaults to `false` on errors. -/
def missionHasApprovedMemorySecretAccess
    (dataRoot missionId projectSlug : String) (nowEpochSec : UInt64)
    (callerSubject : String := "") : IO Bool := do
  let broker ← readSecretBrokerWithDefaults dataRoot
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let memKeys : Array String := #["HINDSIGHT_API_KEY", "SPARK_MEMORY_API_TOKEN"]
  let hasGrant := ((broker.fieldArr? "grants").getD #[]).any fun g =>
    grantMatchesRequester g missionId callerSubject &&
    grantIsActive g nowEpochSec nowIso &&
    memKeys.contains ((g.fieldStr? "secret_name").getD "")
  if hasGrant then return true
  let hasApprovedReq := ((broker.fieldArr? "requests").getD #[]).any fun r =>
    memKeys.any (fun k => secretRequestMatches r missionId projectSlug k callerSubject) &&
    secretApprovalIsLive r nowEpochSec
  return hasApprovedReq

def mcpSecretList
    (workingDir dataRoot missionId projectSlug : String) (nowEpochSec : UInt64)
    (callerSubject : String := "") : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let broker ← readSecretBrokerWithDefaults dataRoot
  match ← listBitwardenProjectsAndSecrets workingDir dataRoot with
  | .error e =>
    return .obj #[("configured", .bool false), ("error", .str e), ("projects", .arr #[]), ("secrets", .arr #[])]
  | .ok (projs, secs) =>
    let projMap : Array (String × String) := projs.map fun p =>
      ((p.fieldStr? "id").getD "", (p.fieldStr? "name").getD "")
    let items := secs.map fun s =>
      let key := (s.fieldStr? "key").getD ""
      let pid := (s.fieldStr? "projectId").getD ""
      let pname := ((projMap.find? (fun (k, _) => k == pid)).map Prod.snd).getD "unassigned"
      let readable := key != "UMBREL_ROOT_PASSWORD" && !isCoreReservedComputeSecret key &&
        missionHasBwProjectAccess broker missionId projectSlug pname pid nowEpochSec nowIso callerSubject
      JVal.obj #[
        ("name", .str key),
        ("bitwarden_project", .str pname),
        ("accessible_now", .bool readable)
      ]
    return .obj #[("configured", .bool true), ("secrets", .arr items)]

private def brokerLookup
    (workingDir dataRoot missionId projectSlug secretName reason : String)
    (callerOnManagedNode : Bool)
    (nowEpochSec : UInt64) (callerSubject : String := "") : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  if !admitsSecretDelivery secretName callerOnManagedNode then
    return .obj #[("status", .str "refused"), ("name", .str secretName),
      ("error", .str (if isCoreReservedComputeSecret secretName
        then "This credential is reserved to Core's managed-machine control plane; rent machines through spawn_managed_machine or start_mission instead."
        else "This secret is not delivered to managed machines."))]
  let broker ← readSecretBrokerWithDefaults dataRoot
  let some bwsTok ← resolveBwsToken? workingDir dataRoot
    | return .obj #[("status", .str "error"), ("error", .str "Bitwarden Secrets Manager is not configured")]
  let (projs, secs) ← match ← listBitwardenProjectsAndSecrets workingDir dataRoot with
    | .ok pair => pure pair
    | .error e => return .obj #[("status", .str "error"), ("error", .str e)]
  let some matchedSec := secs.find? (fun s => (s.fieldStr? "key").getD "" == secretName)
    | return .obj #[("status", .str "not_found"), ("name", .str secretName)]
  let secId := (matchedSec.fieldStr? "id").getD ""
  let pid := (matchedSec.fieldStr? "projectId").getD ""
  let pname := ((projs.find? (fun p => (p.fieldStr? "id").getD "" == pid)).bind (·.fieldStr? "name")).getD "unassigned"
  let allowed := missionHasBwProjectAccess broker missionId projectSlug pname pid nowEpochSec nowIso callerSubject ||
    ((broker.fieldArr? "grants").getD #[]).any (fun g =>
      grantMatchesRequester g missionId callerSubject &&
      grantIsActive g nowEpochSec nowIso &&
      (g.fieldStr? "secret_name").getD "" == secretName)
  let approvedRequest := ((broker.fieldArr? "requests").getD #[]).any (fun r =>
    secretRequestMatches r missionId projectSlug secretName callerSubject &&
    secretApprovalIsLive r nowEpochSec)
  if !allowed && !approvedRequest then
    let reqs := (broker.fieldArr? "requests").getD #[]
    if let some existing := reqs.find? (fun r =>
        secretRequestMatches r missionId projectSlug secretName callerSubject &&
        secretRequestStatusAt r nowEpochSec (some "pending") == some "pending") then
      return .obj #[
        ("status", .str "pending"),
        ("request_id", .str ((existing.fieldStr? "id").getD "")),
        ("name", .str secretName),
        ("bitwarden_project", .str pname)
      ]
    let reqId ← newUuidV4
    let newReq := JVal.obj #[
      ("id", .str reqId),
      ("kind", .str "secret_get"),
      ("mission_id", .str missionId),
      ("requester_subject", .str (requesterSubject missionId callerSubject)),
      ("project", if projectSlug.isEmpty then .null else .str projectSlug),
      ("secret_name", .str secretName),
      ("bitwarden_project", .str pname),
      ("reason", .str reason),
      ("status", .str "pending"),
      ("created_at", .str nowIso),
      ("expires_at_epoch", JVal.uint64 (nowEpochSec + secretApprovalTtlSec))
    ]
    discard <| writeDataJsonObj dataRoot "secret_broker.json" (broker.setField "requests" (.arr (reqs.push newReq)))
    return .obj #[("status", .str "pending"), ("request_id", .str reqId), ("name", .str secretName), ("bitwarden_project", .str pname)]
  match ← runBwsJson bwsTok #["secret", "get", secId] with
  | .error e => return .obj #[("status", .str "error"), ("error", .str e)]
  | .ok fullJv =>
    let val := (fullJv.fieldStr? "value").getD ""
    let safeName := String.ofList (secretName.toList.filter (fun c => c.isAlphanum || c == '_' || c == '-'))
    -- The value travels to the caller's MCP companion, which writes it to a private `0600` file beside
    -- the harness and replaces `secret_delivery` with `path` / `export` before the model sees the
    -- result. Core must not write the file itself: a remote mission cannot read Core's disk.
    return .obj #[
      ("status", .str "granted"),
      ("name", .str secretName),
      ("project", if projectSlug.isEmpty then .null else .str projectSlug),
     ("secret_delivery", .obj #[("name", .str (if safeName.isEmpty then "secret" else safeName)), ("value", .str val)])
     ]

def mcpSecretGet
    (workingDir dataRoot missionId projectSlug secretName reason : String)
    (callerOnManagedNode : Bool)
    (nowEpochSec : UInt64) (callerSubject : String := "") : IO JVal := do
  if secretName == "UMBREL_ROOT_PASSWORD" then
    return .obj #[("status", .str "refused"), ("error", .str "Use execute_privileged_command with umbrel_sudo")]
  brokerLookup workingDir dataRoot missionId projectSlug secretName reason callerOnManagedNode nowEpochSec callerSubject

def mcpSecretWait
    (workingDir dataRoot missionId projectSlug requestId callerSubject : String)
    (callerOnManagedNode : Bool) (timeoutSecs : Nat) (nowEpochSec : UInt64) : IO JVal := do
  let maxWait := Nat.min 25 timeoutSecs
  let deadline := nowEpochSec + maxWait.toUInt64
  let rec poll (remaining : Nat) : IO JVal := do
    let broker ← readSecretBrokerWithDefaults dataRoot
    let reqs := (broker.fieldArr? "requests").getD #[]
    let some req := reqs.find? (fun r => (r.fieldStr? "id").getD "" == requestId)
      | return .obj #[("status", .str "not_found")]
    if (req.fieldStr? "mission_id").getD "" != missionId ||
        (callerSubject.isEmpty == false && (req.fieldStr? "requester_subject").getD "" != callerSubject) then
      return .obj #[("status", .str "not_found")]
    let kind := (req.fieldStr? "kind").getD "secret_get"
    let secName := (req.fieldStr? "secret_name").getD ""
    let bwProj := (req.fieldStr? "bitwarden_project").getD ""
    let status := (req.fieldStr? "status").getD "pending"
    if status == "approved" then
      if kind == "secret_get" then
        let reason := (req.fieldStr? "reason").getD ""
        let granted ← mcpSecretGet workingDir dataRoot missionId projectSlug secName reason callerOnManagedNode (← coreEpochSec) callerSubject
        return granted
      else
        let gid := (req.fieldStr? "grant_id").getD ""
        return .obj #[
          ("status", .str "approved"),
          ("request_id", .str requestId),
          ("kind", .str kind),
          ("bitwarden_project", .str bwProj),
          ("grant_id", .str gid)
        ]
    if status == "rejected" || status == "denied" then
      return .obj #[("status", .str "denied"), ("request_id", .str requestId), ("kind", .str kind), ("error", .str "Operator denied access")]
    let now ← coreEpochSec
    match remaining with
    | 0 =>
      return .obj #[
        ("status", .str "pending"),
        ("request_id", .str requestId),
        ("kind", .str kind),
        ("name", if secName.isEmpty then .null else .str secName),
        ("bitwarden_project", .str bwProj)
      ]
    | n + 1 =>
      if now >= deadline then
        return .obj #[
          ("status", .str "pending"),
          ("request_id", .str requestId),
          ("kind", .str kind),
          ("name", if secName.isEmpty then .null else .str secName),
          ("bitwarden_project", .str bwProj)
        ]
      IO.sleep 1000
      poll n
  poll maxWait

/-- Arm a durable `secret_approval` continuation for a mission whose synchronous
    secret wait timed out. When the operator later approves or denies the request,
    `notifySecretApprovalDecision` fires this continuation immediately. -/
def armSecretApprovalWakeup
    (st : CoreStore)
    (missionId requestId kind secretName bwProject : String)
    (nowEpochSec : UInt64) : IO Bool := do
  let mid := missionId.trimAscii.toString
  let rid := requestId.trimAscii.toString
  if mid.isEmpty || rid.isEmpty then return false
  let .ok mRows ← execParamQuery st.missionsDb
      "SELECT COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;" #[mid]
    | return false
  let some mRow := mRows[1]? | return false
  let gen := ((mRow[0]?).bind String.toNat?).getD 1
  let reqKey := s!"secret-approval:{rid}"
  let .ok existing ← execParamQuery st.missionsDb
      "SELECT id FROM mission_continuations WHERE mission_id=?1 AND request_id=?2 AND phase IN (1,2) LIMIT 1;"
      #[mid, reqKey]
    | return false
  if existing.size > 1 then return true
  let cid ← newUuidV4
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let target := if !secretName.trimAscii.toString.isEmpty then secretName.trimAscii.toString else bwProject.trimAscii.toString
  let prompt := if secretName == "UMBREL_ROOT_PASSWORD" then
      "Check approval before retrying execute_privileged_command with umbrel_sudo. Never fetch the secret."
    else s!"Secret approval update for `{target}` ({kind}, request `{rid}`). Call `secret_get` / `secret_list` and continue."
  let ins ← execParamQuery st.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "VALUES(?1,?2,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),'secret_approval','secret_approval',?5,?6,?7,'secret-approval','','',1,?8,?8);")
    #[cid, mid, s!"{gen}", s!"{nowEpochSec + 86400}", prompt, reqKey, rid, nowIso]
  return ins.isOk

/-- Wake a mission that was waiting on a secret approval once the operator approves or denies it.
    Remote/Core missions have their armed continuation promoted to due-now (`trigger_kind='time'`);
    local (`placement_kind='client'`) missions receive a `secret_approval_decided` SSE event so
    Orb desktop automatically enqueues the follow-up on the local runner. -/
def notifySecretApprovalDecision
    (st : CoreStore)
    (targetReq : JVal)
    (decision : String)
    (nowEpochSec : UInt64)
    (nowIso : String)
    (onMissionEvent? : Option (String → String → String → IO Unit) := none) : IO Unit := do
  let reqId := (targetReq.fieldStr? "id").getD "" |>.trimAscii.toString
  let mid := (targetReq.fieldStr? "mission_id").getD "" |>.trimAscii.toString
  if mid.isEmpty || reqId.isEmpty then return ()
  let secName := (targetReq.fieldStr? "secret_name").getD "" |>.trimAscii.toString
  let bwProj := (targetReq.fieldStr? "bitwarden_project").getD "" |>.trimAscii.toString
  let target := if !secName.isEmpty then secName else if !bwProj.isEmpty then bwProj else reqId
  let prompt :=
    if decision == "approved" && secName == "UMBREL_ROOT_PASSWORD" then
      "Umbrel sudo approved. Recheck deployment state and retry execute_privileged_command with umbrel_sudo if needed. Never fetch the secret."
    else if decision == "approved" then
      s!"Secret approval granted for `{target}` (request `{reqId}`). Call `secret_get` / `secret_list` now and continue."
    else
      s!"Secret approval was denied for `{target}` (request `{reqId}`). Adjust your plan or ask the user how to proceed."
  let .ok mRows ← execParamQuery st.missionsDb
      "SELECT COALESCE(placement_kind,''), COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;" #[mid]
    | return ()
  let some mRow := mRows[1]? | return ()
  let placement := (mRow[0]?).getD "" |>.trimAscii.toString
  let curGen := ((mRow[1]?).bind String.toNat?).getD 1
  let armed : Bool ← match ← execParamQuery st.missionsDb
      "SELECT id FROM mission_continuations WHERE mission_id=?1 AND job_id=?2 AND trigger_kind='secret_approval' AND phase=1 LIMIT 1;"
      #[mid, reqId] with
    | .ok rs => pure (decide (rs.size > 1))
    | .error _ => pure false
  let host := if placement == "client" then "client" else "core"
  if placement == "client" then
    if armed then
      discard <| execParamQuery st.missionsDb
        "UPDATE mission_continuations SET phase=4, updated_at=?3 WHERE mission_id=?1 AND job_id=?2 AND trigger_kind='secret_approval' AND phase=1;"
        #[mid, reqId, nowIso]
  else if armed then
    discard <| execParamQuery st.missionsDb
      ("UPDATE mission_continuations SET trigger_kind='time', due_epoch=CAST(?3 AS INTEGER), prompt=?4, " ++
       "run_generation=CAST(?5 AS INTEGER), updated_at=?6 " ++
       "WHERE mission_id=?1 AND job_id=?2 AND trigger_kind='secret_approval' AND phase=1;")
      #[mid, reqId, s!"{nowEpochSec}", prompt, s!"{curGen}", nowIso]
  let evPayload := renderCompact (.obj #[
    ("type", .str "secret_approval_decided"),
    ("mission_id", .str mid),
    ("request_id", .str reqId),
    ("decision", .str decision),
    ("target", .str target),
    ("prompt", .str prompt),
    ("auto_resume", .bool armed),
    ("auto_resume_host", .str host)
  ])
  if armed then
    discard <| appendMissionEvent st mid "secret_approval_decided" evPayload nowIso
  if let some cb := onMissionEvent? then
    cb mid "secret_approval_decided" evPayload

def mcpSecretQueueAction
    (workingDir dataRoot kind missionId projectSlug bwProject secretName? plainValue? note? reason : String)
    (nowEpochSec : UInt64) (callerSubject : String := "") : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let broker ← readDataJsonObj dataRoot "secret_broker.json"
  let reqs := (broker.fieldArr? "requests").getD #[]
  let reqId ← newUuidV4
  let encValField ←
    if plainValue?.isEmpty then pure JVal.null
    else
      match ← loadOrCreatePrivateKeyBytes workingDir dataRoot with
      | .error _ => pure JVal.null
      | .ok k32 =>
        match ← encryptEnvValue k32 plainValue? with
        | .ok enc => pure (.str enc)
        | .error _ => pure JVal.null
  let newReq := JVal.obj #[
    ("id", .str reqId),
    ("kind", .str kind),
    ("mission_id", .str missionId),
    ("requester_subject", .str (requesterSubject missionId callerSubject)),
    ("project", if projectSlug.isEmpty then .null else .str projectSlug),
    ("bitwarden_project", .str bwProject),
    ("secret_name", if secretName?.isEmpty then .null else .str secretName?),
    ("encrypted_value", encValField),
    ("note", if note?.isEmpty then .null else .str note?),
    ("reason", .str reason),
    ("status", .str "pending"),
    ("created_at", .str nowIso)
  ]
  discard <| writeDataJsonObj dataRoot "secret_broker.json" (broker.setField "requests" (.arr (reqs.push newReq)))
  return .obj #[("status", .str "pending"), ("request_id", .str reqId), ("kind", .str kind)]

/-! ## MCP Privilege Broker Helpers (`request_privileged_access`, `list_privileged_access`, `revoke_privileged_access`) -/

private def lookupMissionTitleOpt (st : CoreStore) (missionId : String) : IO (Option String) := do
  let mid := missionId.trimAscii.toString
  if mid.isEmpty then return none
  if let .ok rs ← execParamQuery st.missionsDb "SELECT COALESCE(title,'') FROM missions WHERE id=?1 LIMIT 1;" #[mid] then
    if rs.size > 1 then
      let t := ((rs[1]?).bind (·[0]?)).getD "" |>.trimAscii.toString
      if !t.isEmpty then return some t
  return none

private def buildExternalRequesterJVal (sessionId : String) (clientKind : String := "cli")
    (clientLabel : String := "sandboxed-mcp") (hostHint : String := "") : JVal :=
  let sid := if sessionId.trimAscii.toString.isEmpty then "external" else sessionId.trimAscii.toString
  let base : Array (String × JVal) := #[
    ("kind", .str "external_session"),
    ("session_id", .str sid),
    ("client_kind", .str (if clientKind.isEmpty then "cli" else clientKind)),
    ("client_label", .str (if clientLabel.isEmpty then "sandboxed-mcp" else clientLabel))
  ]
  if hostHint.trimAscii.toString.isEmpty then .obj base
  else .obj (base.push ("host_hint", .str hostHint.trimAscii.toString))

private def canonicalSubjectIdForApproval (subject : JVal) : String :=
  let kind := (subject.fieldStr? "kind").getD "mission"
  if kind == "external_session" then
    let sid := (subject.fieldStr? "session_id").getD "external"
    let ckind := (subject.fieldStr? "client_kind").getD "local_mcp"
    let clabel := ((subject.fieldStr? "client_label").getD "").trimAscii.toString
    let hhint := ((subject.fieldStr? "host_hint").getD "").trimAscii.toString
    let fullHex := bytesToHexLower (sha256Bytes s!"{clabel}\n{hhint}".toUTF8)
    let shortHex := (fullHex.take 16).toString
    s!"session:{sid}:{ckind}:{shortHex}"
  else
    let mid := (subject.fieldStr? "mission_id").getD ""
    s!"mission:{mid}"

def computeApprovalDigest (kind id : String) (subject : JVal) (fields : Array String) : String :=
  let subjKind := (subject.fieldStr? "kind").getD "mission"
  let head :=
    if subjKind == "external_session" then
      s!"orb-approval-v2\n{kind}\n{id}\n{canonicalSubjectIdForApproval subject}"
    else
      let mid := (subject.fieldStr? "mission_id").getD ""
      s!"orb-approval-v1\n{kind}\n{id}\n{mid}"
  let payload := String.intercalate "\n" (head :: fields.toList)
  bytesToHexLower (sha256Bytes payload.toUTF8)

private def extractAllowedUnitsFromRequest (r : JVal) : Array String := Id.run do
  let mut out : Array String := #[]
  if let some u := (r.fieldStr? "allowed_unit").map (·.trimAscii.toString) then
    if !u.isEmpty then out := out.push u
  if let some xs := r.fieldArr? "allowed_units" then
    for x in xs do
      if let some s := x.asStr? then
        let ts := s.trimAscii.toString
        if !ts.isEmpty && !out.contains ts then out := out.push ts
  return out

private def normalizePrivilegeRequestJVal
    (r : JVal)
    (leaseLookup : Array (String × Bool × UInt64))
    (nowEpochSec : UInt64)
    (nowIso : String) : JVal := Id.run do
  let rawState := ((r.fieldStr? "state").orElse (fun _ => r.fieldStr? "status") |>.getD "pending").trimAscii.toString
  let mappedState :=
    if rawState == "rejected" then "denied"
    else if rawState.isEmpty then "pending"
    else rawState
  let gid := (r.fieldStr? "grant_id").getD ""
  let revAt0 := (r.fieldStr? "revoked_at").getD ""
  let expAt0 := (r.fieldStr? "expires_at").getD ""
  let mut effState := mappedState
  let mut effRevAt := revAt0
  let mut effExpAt := expAt0
  if let some (_, dbRev, dbExp) :=
      if gid.isEmpty then none else leaseLookup.find? (fun (lgid, _, _) => lgid == gid) then
    if effExpAt.isEmpty && dbExp > 0 then
      effExpAt := formatEpochIso8601Utc dbExp
    if dbRev && effRevAt.isEmpty then
      effRevAt := nowIso
    if dbRev then
      effState := "revoked"
    else if effState == "approved" && dbExp > 0 && nowEpochSec ≥ dbExp then
      effState := "expired"
  if !effRevAt.isEmpty then
    effState := "revoked"
  else if effState == "approved" && !effExpAt.isEmpty && decide (effExpAt ≤ nowIso) then
    effState := "expired"
  let mid := ((r.fieldStr? "requester_mission_id").orElse (fun _ => r.fieldStr? "mission_id") |>.getD "").trimAscii.toString
  let units := extractAllowedUnitsFromRequest r
  let allowedUnitField : JVal :=
    match units[0]? with
    | some u => .str u
    | none => .null
  let sessScoped := (r.fieldBool? "session_scoped").getD true
  let ttlMins := (r.fieldNat? "ttl_minutes").getD 30
  let targetHost :=
    let th := ((r.fieldStr? "target_host").getD "self").trimAscii.toString
    if th.isEmpty then "self" else th
  let scope :=
    let sc := ((r.fieldStr? "scope").getD "ops_read").trimAscii.toString
    if sc == "systemctl" || sc.isEmpty then "service_deploy" else sc
  let reqSubj : JVal :=
    match r.field? "requester" with
    | some v@(.obj _) => v
    | _ =>
      if mid.isEmpty then buildExternalRequesterJVal ((r.fieldStr? "session_id").getD "external")
      else .obj #[("kind", .str "mission"), ("mission_id", .str mid)]
  let base := r
    |>.removeField "lease_token"
    |>.setField "state" (.str effState)
    |>.setField "status" (.str effState)
    |>.setField "scope" (.str scope)
    |>.setField "target_host" (.str targetHost)
    |>.setField "allowed_unit" allowedUnitField
    |>.setField "allowed_units" (.arr (units.map JVal.str))
    |>.setField "session_scoped" (.bool sessScoped)
    |>.setField "ttl_minutes" (JVal.nat ttlMins)
    |>.setField "requester_mission_id" (if mid.isEmpty then .null else .str mid)
    |>.setField "mission_id" (if mid.isEmpty then .null else .str mid)
    |>.setField "requester" reqSubj
    |>.setField "expires_at" (if effExpAt.isEmpty then .null else .str effExpAt)
    |>.setField "revoked_at" (if effRevAt.isEmpty then .null else .str effRevAt)
  return base

private def normalizeMissionAccessRequestJVal (r : JVal) (nowIso : String) : JVal :=
  let rawState := ((r.fieldStr? "state").orElse (fun _ => r.fieldStr? "status") |>.getD "pending").trimAscii.toString
  let mapped := if rawState == "rejected" then "denied" else if rawState.isEmpty then "pending" else rawState
  let revAt := (r.fieldStr? "revoked_at").getD ""
  let expAt := (r.fieldStr? "expires_at").getD ""
  let effState :=
    if !revAt.isEmpty then "revoked"
    else if mapped == "approved" && !expAt.isEmpty && decide (expAt ≤ nowIso) then "expired"
    else mapped
  r.setField "state" (.str effState) |>.setField "status" (.str effState)

private def riskOfApprovalKindTier (kind tier : String) (allProjects : Bool := false) : String :=
  if kind == "privilege" then
    if tier == "root_exec" || tier == "host_admin" then "critical"
    else if tier == "service_deploy" || tier == "dev_operator" then "elevated"
    else "routine"
  else if kind == "mission_access" then
    "elevated"
  else if tier == "delete" || tier == "move" then
    "critical"
  else if tier == "write" || allProjects then
    "elevated"
  else
    "routine"

private def normalizeSecretTier (rawKind : String) : String :=
  if rawKind == "secret_put" || rawKind == "write" then "write"
  else if rawKind == "secret_delete" || rawKind == "delete" then "delete"
  else if rawKind == "secret_move" || rawKind == "move" then "move"
  else "read"

private def buildPrivilegeApprovalItem (rNorm : JVal) : JVal :=
  let rid := (rNorm.fieldStr? "id").getD ""
  let scope := (rNorm.fieldStr? "scope").getD "ops_read"
  let targetHost := (rNorm.fieldStr? "target_host").getD "self"
  let allowedUnit := (rNorm.fieldStr? "allowed_unit").getD ""
  let ttlMins := (rNorm.fieldNat? "ttl_minutes").getD 30
  let sessScoped := (rNorm.fieldBool? "session_scoped").getD true
  let mid := (rNorm.fieldStr? "requester_mission_id").getD ""
  let subj : JVal :=
    match rNorm.field? "requester" with
    | some v@(.obj _) => v
    | _ =>
      if mid.isEmpty then buildExternalRequesterJVal "external"
      else .obj #[("kind", .str "mission"), ("mission_id", .str mid)]
  let digest := computeApprovalDigest "privilege" rid subj
    #[scope, targetHost, allowedUnit, s!"{ttlMins}", if sessScoped then "session" else "ttl"]
  let risk := riskOfApprovalKindTier "privilege" scope false
  JVal.obj #[
    ("kind", .str "privilege"),
    ("id", .str rid),
    ("requester_mission_id", if mid.isEmpty then .null else .str mid),
    ("requester_title", rNorm.fieldOrNull "requester_title"),
    ("requester_subject", subj),
    ("requester_label", rNorm.fieldOrNull "requester_label"),
    ("tier", .str scope),
    ("target", .str targetHost),
    ("risk", .str risk),
    ("reason", .str ((rNorm.fieldStr? "reason").getD "")),
    ("created_at", .str ((rNorm.fieldStr? "created_at").getD "")),
    ("digest", .str digest),
    ("request", rNorm)
  ]

private def buildSecretApprovalItem (rRaw : JVal) : JVal :=
  let rSafe := (rRaw.removeField "encrypted_value").removeField "value"
  let rid := (rSafe.fieldStr? "id").getD ""
  let tier := normalizeSecretTier ((rSafe.fieldStr? "kind").getD "read")
  let secKey := ((rSafe.fieldStr? "key").orElse (fun _ => rSafe.fieldStr? "secret_name") |>.getD "")
  let projId := ((rSafe.fieldStr? "project_id").orElse (fun _ => rSafe.fieldStr? "bitwarden_project") |>.getD "")
  let targetProjId := (rSafe.fieldStr? "target_project_id").getD ""
  let allProjs := (rSafe.fieldBool? "all_projects").getD (projId == "all")
  let reqEnriched := rSafe
    |>.setField "kind" (.str tier)
    |>.setField "key" (if secKey.isEmpty then .null else .str secKey)
    |>.setField "project_id" (if projId.isEmpty || projId == "all" then .null else .str projId)
    |>.setField "all_projects" (.bool allProjs)
  let target :=
    if !secKey.isEmpty then secKey
    else if allProjs || projId.isEmpty then "*"
    else projId
  let mid := ((rSafe.fieldStr? "requester_mission_id").orElse (fun _ => rSafe.fieldStr? "mission_id") |>.getD "")
  let subj : JVal :=
    match rSafe.field? "requester" with
    | some v@(.obj _) => v
    | _ =>
      if mid.isEmpty then buildExternalRequesterJVal "external"
      else .obj #[("kind", .str "mission"), ("mission_id", .str mid)]
  let digest := computeApprovalDigest "secret" rid subj
    #[tier, secKey, if allProjs then "" else projId, targetProjId, if allProjs then "all" else "", ""]
  let risk := riskOfApprovalKindTier "secret" tier allProjs
  JVal.obj #[
    ("kind", .str "secret"),
    ("id", .str rid),
    ("requester_mission_id", if mid.isEmpty then .null else .str mid),
    ("requester_title", rSafe.fieldOrNull "requester_title"),
    ("requester_subject", subj),
    ("requester_label", rSafe.fieldOrNull "requester_label"),
    ("tier", .str tier),
    ("target", .str target),
    ("risk", .str risk),
    ("reason", .str ((rSafe.fieldStr? "reason").getD "")),
    ("created_at", .str ((rSafe.fieldStr? "created_at").getD "")),
    ("digest", .str digest),
    ("request", reqEnriched)
  ]

private def buildMissionAccessApprovalItem (rRaw : JVal) (nowIso : String) : JVal :=
  let rNorm := normalizeMissionAccessRequestJVal rRaw nowIso
  let rid := (rNorm.fieldStr? "id").getD ""
  let scope := (rNorm.fieldStr? "scope").getD "read"
  let tier := if scope == "control" then "control_mission" else if scope == "full" then "full_access" else "read_mission"
  let targetMid := (rNorm.fieldStr? "target_mission_id").getD ""
  let ttlH := (rNorm.fieldNat? "ttl_hours").getD 24
  let mid := ((rNorm.fieldStr? "requester_mission_id").orElse (fun _ => rNorm.fieldStr? "mission_id") |>.getD "")
  let subj : JVal :=
    match rNorm.field? "requester" with
    | some v@(.obj _) => v
    | _ =>
      if mid.isEmpty then buildExternalRequesterJVal "external"
      else .obj #[("kind", .str "mission"), ("mission_id", .str mid)]
  let digest := computeApprovalDigest "mission_access" rid subj #[scope, targetMid, s!"{ttlH}"]
  let risk := riskOfApprovalKindTier "mission_access" tier false
  JVal.obj #[
    ("kind", .str "mission_access"),
    ("id", .str rid),
    ("requester_mission_id", if mid.isEmpty then .null else .str mid),
    ("requester_title", rNorm.fieldOrNull "requester_title"),
    ("requester_subject", subj),
    ("requester_label", rNorm.fieldOrNull "requester_label"),
    ("tier", .str tier),
    ("target", .str targetMid),
    ("risk", .str risk),
    ("reason", .str ((rNorm.fieldStr? "reason").getD "")),
    ("created_at", .str ((rNorm.fieldStr? "created_at").getD "")),
    ("digest", .str digest),
    ("request", rNorm)
  ]

/-- Liveness inputs for a privilege lease: `missionActive` for `orb_privilege_step` and the
    session clock that bounds the grant. A non-session-scoped lease is an explicit TTL grant. -/
def privilegeLeaseLiveness (st : CoreStore) (lease : PrivilegeLeaseRecord)
    (nowEpochSec : UInt64) : IO (UInt8 × UInt64) := do
  if !lease.sessionScoped then
    return (1, lease.expiresAtEpoch)
  let grantExp := lease.expiresAtEpoch
  let storedSessExp := if lease.sessionExpiresAtEpoch == 0 then grantExp else lease.sessionExpiresAtEpoch
  let bound := min storedSessExp grantExp
  if !lease.missionId.isEmpty then
    match ← getMission? st lease.missionId with
    | some m =>
      if isLiveMissionStatus m.status then return (1, bound)
      -- Keep session-scoped grants alive across the handoff between Touch ID approval and
      -- durable continuation wakeup (`phase IN (1, 2)`), while still reaping finished missions.
      let hasPendingWakeup : Bool ← match ← execParamQuery st.missionsDb
          "SELECT 1 FROM mission_continuations WHERE mission_id=?1 AND phase IN (1,2) LIMIT 1;" #[lease.missionId] with
        | .ok rs => pure (decide (rs.size > 1))
        | .error _ => pure false
      return (if hasPendingWakeup then 1 else 0, bound)
    | none => return (0, bound)
  if lease.sessionId.isEmpty then
    return (0, bound)
  if lease.sessionId == "00000000-0000-4000-8000-000000000000" then
    return (if nowEpochSec < bound then 1 else 0, bound)
  match ← execParamQuery st.projectsDb
      "SELECT COALESCE(revoked,0), COALESCE(hard_expires_at,0), COALESCE(expires_at,0) FROM mcp_sessions_v1 WHERE id=?1;"
      #[lease.sessionId] with
  | .error _ => return (0, bound)
  | .ok rows =>
    if rows.size ≤ 1 then return (0, bound)
    let revoked := ((rows[1]?.bind (·[0]?)).getD "0") != "0"
    let hardExp := (((rows[1]?.bind (·[1]?)).bind String.toNat?).getD 0).toUInt64
    let rollingExp := (((rows[1]?.bind (·[2]?)).bind String.toNat?).getD 0).toUInt64
    let sessionExp := if hardExp > 0 then hardExp else rollingExp
    let sessExp := if sessionExp > 0 then min bound sessionExp else bound
    let live := !revoked && (sessExp == 0 || nowEpochSec < sessExp)
    return (if live then 1 else 0, sessExp)

/-- True when a lease must no longer authorize anything: its TTL elapsed, its mission or
    external MCP session ended, or a session-scoped lease carries no live session identity. -/
def privilegeLeaseDead (st : CoreStore) (lease : PrivilegeLeaseRecord)
    (nowEpochSec : UInt64) : IO Bool := do
  if lease.expiresAtEpoch ≤ nowEpochSec then return true
  if !lease.sessionScoped then return false
  if lease.sessionExpiresAtEpoch != 0 && nowEpochSec ≥ lease.sessionExpiresAtEpoch then return true
  let (missionActive, sessionExp) ← privilegeLeaseLiveness st lease nowEpochSec
  return missionActive == 0 || nowEpochSec ≥ sessionExp

/-- Revoke every lease that outlived its mission or session. Returns the number revoked. -/
def reapPrivilegeLeases (st : CoreStore) (nowEpochSec : UInt64) : IO Nat := do
  let .ok rows ← execParamQuery st.missionsDb
      "SELECT lease_token FROM privilege_leases WHERE revoked=0;" #[]
    | return 0
  let mut reaped := 0
  for i in [1:rows.size] do
    let some tok := rows[i]?.bind (·[0]?) | continue
    let some lease ← lookupPrivilegeLease? st tok | continue
    if ← privilegeLeaseDead st lease nowEpochSec then
      match ← execParamQuery st.missionsDb
          "UPDATE privilege_leases SET revoked=1 WHERE grant_id=?1 AND revoked=0;" #[lease.grantId] with
      | .ok _ => reaped := reaped + 1
      | .error _ => pure ()
  return reaped

/-- Arm a durable `privilege_approval` continuation for a mission awaiting Touch ID / Face ID
    host privilege approval. When the operator approves or denies, `notifyPrivilegeApprovalDecision`
    promotes this continuation to due-now (`trigger_kind='time'`) or emits `privilege_approval_decided`
    for local (`placement_kind='client'`) missions. -/
def armPrivilegeApprovalWakeup
    (st : CoreStore)
    (missionId requestId scope targetHost : String)
    (nowEpochSec : UInt64) : IO Bool := do
  let mid := missionId.trimAscii.toString
  let rid := requestId.trimAscii.toString
  if mid.isEmpty || rid.isEmpty then return false
  let .ok mRows ← execParamQuery st.missionsDb
      "SELECT COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;" #[mid]
    | return false
  let some mRow := mRows[1]? | return false
  let gen := ((mRow[0]?).bind String.toNat?).getD 1
  let reqKey := s!"privilege-approval:{rid}"
  let .ok existing ← execParamQuery st.missionsDb
      "SELECT id FROM mission_continuations WHERE mission_id=?1 AND request_id=?2 AND phase IN (1,2) LIMIT 1;"
      #[mid, reqKey]
    | return false
  if existing.size > 1 then return true
  let cid ← newUuidV4
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let effHost := if targetHost.trimAscii.toString.isEmpty then "self" else targetHost.trimAscii.toString
  let effScope := if scope.trimAscii.toString.isEmpty then "root_exec" else scope.trimAscii.toString
  let prompt :=
    s!"Privilege approval update for `{effScope}` on `{effHost}` (request `{rid}`). Call `list_privileged_access` or `execute_privileged_command` and continue."
  let ins ← execParamQuery st.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "VALUES(?1,?2,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),'privilege_approval','privilege_approval',?5,?6,?7,'privilege-approval','','',1,?8,?8);")
    #[cid, mid, s!"{gen}", s!"{nowEpochSec + 86400}", prompt, reqKey, rid, nowIso]
  return ins.isOk

/-- Wake a mission waiting on a privilege request once the operator approves or denies it. -/
def notifyPrivilegeApprovalDecision
    (st : CoreStore)
    (targetReq : JVal)
    (decision : String)
    (nowEpochSec : UInt64)
    (nowIso : String)
    (onMissionEvent? : Option (String → String → String → IO Unit) := none) : IO Unit := do
  let reqId := ((targetReq.fieldStr? "id").orElse (fun _ => targetReq.fieldStr? "request_id") |>.getD "").trimAscii.toString
  let mid := ((targetReq.fieldStr? "requester_mission_id").orElse (fun _ => targetReq.fieldStr? "mission_id") |>.getD "").trimAscii.toString
  if mid.isEmpty || reqId.isEmpty then return ()
  let effHost := ((targetReq.fieldStr? "target_host").getD "self").trimAscii.toString
  let effScope := ((targetReq.fieldStr? "scope").getD "root_exec").trimAscii.toString
  let prompt :=
    if decision == "approved" then
      if effHost == "self" then
        s!"Privileged access request `{reqId}` (`{effScope}` on `self`) was approved. Call `list_privileged_access` to read `lease_token` for `orb-sudo` or call `execute_privileged_command(target_host=\"self\", argv=[...])` and continue."
      else
        s!"Privileged access request `{reqId}` (`{effScope}` on `{effHost}`) was approved. Call `execute_privileged_command(target_host=\"{effHost}\", argv=[...])` to run your audited commands and continue."
    else
      s!"Privileged access request `{reqId}` (`{effScope}` on `{effHost}`) was denied. Adjust your plan or ask the user how to proceed."
  let .ok mRows ← execParamQuery st.missionsDb
      "SELECT COALESCE(placement_kind,''), COALESCE(run_generation,1) FROM missions WHERE id=?1 LIMIT 1;" #[mid]
    | return ()
  let some mRow := mRows[1]? | return ()
  let placement := (mRow[0]?).getD "" |>.trimAscii.toString
  let curGen := ((mRow[1]?).bind String.toNat?).getD 1
  let armed : Bool ← match ← execParamQuery st.missionsDb
      "SELECT id FROM mission_continuations WHERE mission_id=?1 AND job_id=?2 AND trigger_kind='privilege_approval' AND phase=1 LIMIT 1;"
      #[mid, reqId] with
    | .ok rs => pure (decide (rs.size > 1))
    | .error _ => pure false
  let host := if placement == "client" then "client" else "core"
  if placement == "client" then
    if armed then
      discard <| execParamQuery st.missionsDb
        "UPDATE mission_continuations SET phase=4, updated_at=?3 WHERE mission_id=?1 AND job_id=?2 AND trigger_kind='privilege_approval' AND phase=1;"
        #[mid, reqId, nowIso]
  else if armed then
    discard <| execParamQuery st.missionsDb
      ("UPDATE mission_continuations SET trigger_kind='time', due_epoch=CAST(?3 AS INTEGER), prompt=?4, " ++
       "run_generation=CAST(?5 AS INTEGER), updated_at=?6 " ++
       "WHERE mission_id=?1 AND job_id=?2 AND trigger_kind='privilege_approval' AND phase=1;")
      #[mid, reqId, s!"{nowEpochSec}", prompt, s!"{curGen}", nowIso]
  let evPayload := renderCompact (.obj #[
    ("type", .str "privilege_approval_decided"),
    ("mission_id", .str mid),
    ("request_id", .str reqId),
    ("decision", .str decision),
    ("target_host", .str effHost),
    ("scope", .str effScope),
    ("prompt", .str prompt),
    ("auto_resume", .bool armed),
    ("auto_resume_host", .str host)
  ])
  if armed then
    discard <| appendMissionEvent st mid "privilege_approval_decided" evPayload nowIso
  if let some cb := onMissionEvent? then
    cb mid "privilege_approval_decided" evPayload

/-! ## Full access for a `/btw` side agent (`request_full_access`, docs/specs/btw-full-access.md)

Requests are rows beside `missions`. Every change runs in one write transaction, so the user's answer,
the agent's authority and its next turn commit together or not at all. -/

private structure SideMission where
  tags : Array String
  placement : String
  supersededBy : String
  orphanedAt : String
  diskGib : UInt64
  mode : String
  status : String
  title : String
  generation : Nat
  reason : String

/-- The caller holds the missions DB transaction. Only a real `/btw` child qualifies. -/
private def sideMissionUnlocked (st : CoreStore) (mid : String) : IO (Except String SideMission) := do
  let .ok rows ← execParamQueryUnlocked st.missionsDb
      ("SELECT COALESCE(tags,'[]'),COALESCE(placement_kind,''),COALESCE(superseded_by_mission_id,'')," ++
       "COALESCE(orphaned_at,''),COALESCE(reserved_disk_gib,0),COALESCE(authority_mode,''),COALESCE(status,'')," ++
       "COALESCE(title,''),COALESCE(run_generation,1),COALESCE(terminal_reason,'') FROM missions WHERE id=?1;") #[mid]
    | return .error "mission_read_failed"
  let some row := rows[1]? | return .error "mission_not_found"
  let col (i : Nat) := (row[i]?).getD ""
  let tags := parseStringJsonArray (col 0)
  if !tags.contains "side-question" || (extractBtwParentIdFromTagsJson? (col 0)).isNone then
    return .error "not_a_side_agent"
  return .ok { tags, placement := col 1, supersededBy := col 2, orphanedAt := col 3,
               diskGib := (((col 4).toNat?).getD 0).toUInt64, mode := col 5, status := col 6, title := col 7,
               generation := ((col 8).toNat?).getD 1, reason := col 9 }

/-- Ended, or stopped by the user. An interruption the user did not ask for keeps its request. -/
private def sideMissionEnded (m : SideMission) : Bool :=
  isDeadContinuationOwnerStatus m.status || !m.supersededBy.isEmpty ||
    (m.status == "interrupted" && ["hosted_stop", "remote_goal_stopped"].contains m.reason)

/-- The mission row is the only authority: the tool gate reads it on every call and each new turn
    launches with it. The caller holds the missions DB transaction. -/
private def setSideAuthorityUnlocked (st : CoreStore) (mid : String) (m : SideMission) (mode nowIso : String) :
    IO (Except String Unit) := do
  let tags := projectCompatibilityTagsJson mode m.placement m.supersededBy m.orphanedAt m.diskGib m.tags
  match ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET authority_mode=?2,tags=?3,state_revision=state_revision+1,updated_at=?4 WHERE id=?1;"
      #[mid, mode, tags, nowIso] with
  | .ok _ => return .ok ()
  | .error e => return .error e

/-- Clients released before full access label every such request "Read only". Show it only to a client
    that asks for it, so nobody signs an upgrade that reads like something smaller. -/
private def hidesFullAccess (rawTarget : String) : Bool :=
  !(((rawTarget.splitOn "?").getD 1 "").splitOn "&").contains "full_access=1"

/-- Everything still in force plus the last 200, oldest first, in the shape of a mission-access request.
    A request nobody can answer any more reads "expired": its mission ended, moved on or was deleted. -/
private def fullAccessRequests (st : CoreStore) (id : String := "") : IO (Array JVal) := do
  let .ok rows ← execParamQuery st.missionsDb
      ("SELECT f.id,f.mission_id,f.title,f.reason,CASE " ++
       "WHEN f.status='pending' AND (m.id IS NULL OR COALESCE(m.authority_mode,'')<>'readonly' " ++
       "OR COALESCE(m.superseded_by_mission_id,'')<>'' OR COALESCE(m.status,'') IN (" ++ deadContinuationOwnerStatusesSql ++ ")) THEN 'expired' " ++
       "WHEN f.status='approved' AND m.id IS NULL THEN 'expired' ELSE f.status END,f.created_at,f.decided_at,f.revoked_at " ++
       "FROM full_access_requests f LEFT JOIN missions m ON m.id=f.mission_id " ++
       "WHERE (?1='' AND (f.status IN ('pending','approved') OR f.id IN (SELECT id FROM full_access_requests ORDER BY created_at DESC LIMIT 200))) " ++
       "OR f.id=?1 ORDER BY f.created_at ASC, f.id ASC;") #[id]
    | return #[]
  return (rows.extract 1 rows.size).map fun row =>
    let col (i : Nat) := (row[i]?).getD ""
    JVal.obj #[
      ("id", .str (col 0)),
      ("requester_mission_id", .str (col 1)),
      ("requester_subject", .str s!"mission:{col 1}"),
      ("requester_title", .str (col 2)),
      ("target_mission_id", .str (col 1)),
      ("target_title", .str (col 2)),
      ("scope", .str "full"),
      ("ttl_hours", JVal.nat 0),
      ("reason", .str (col 3)),
      ("state", .str (col 4)),
      ("status", .str (col 4)),
      ("created_at", .str (col 5)),
      ("decided_at", if (col 6).isEmpty then .null else .str (col 6)),
      ("revoked_at", if (col 7).isEmpty then .null else .str (col 7))]

private def pendingFullAccess (st : CoreStore) : IO (Array JVal) := do
  return (← fullAccessRequests st).filter (·.fieldStr? "status" == some "pending")

/-- What the user reads must be one plain line: no line breaks, control or text-direction characters. -/
private def plainLine (s : String) : String :=
  let odd (c : Char) := c.val < 32 || (127 ≤ c.val && c.val < 160) || (0x200B ≤ c.val && c.val ≤ 0x200F) ||
    (0x2028 ≤ c.val && c.val ≤ 0x202E) || (0x2060 ≤ c.val && c.val ≤ 0x2069) || c.val == 0xFEFF
  ((s.map fun c => if odd c then ' ' else c).trimAscii.toString.take 500).toString

/-- A read-only `/btw` agent asks to become a full mission. It can only ask for itself. -/
def mcpRequestFullAccess (st : CoreStore) (callerMid reason : String) (nowEpochSec : UInt64) : IO JVal := do
  let refuse (code message : String) : JVal :=
    .obj #[("status", .str "denied"), ("error", .str code), ("message", .str message)]
  let pending (id : String) : JVal := .obj #[
    ("status", .str "pending"), ("request_id", .str id), ("auto_resume", .bool true),
    ("message", .str "Waiting for the user's fingerprint. Tell them in one sentence, then end your turn: Orb resumes you once they decide.")]
  let reqId ← newUuidV4
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let answer ← withImmediateTx st.missionsDb do
    let m ← match ← sideMissionUnlocked st callerMid with
      | .ok m => pure m
      | .error e => return .error e
    if sideMissionEnded m then
      return .ok (refuse "mission_ended" "This side agent was stopped, so it cannot ask for anything.")
    if m.placement == "client" then
      return .ok (refuse "local_side_agent" "This side agent runs on the user's own computer with its normal tools, so there is nothing to request.")
    if m.mode != "readonly" then
      return .ok (.obj #[("status", .str "approved"),
        ("message", .str "This side agent has full access. If bash, edit or write are missing from your tools, this turn started before the approval: end it now and Orb starts the next one with them.")])
    let why := plainLine reason
    if why.isEmpty then return .ok (refuse "reason_required" "Say what you need full access for; the user sees it on the approval.")
    -- One refusal is an answer: a retry loop must not ask for a fingerprint again and again.
    let recent := formatEpochIso8601Utc (nowEpochSec - min nowEpochSec 600)
    let .ok mine ← execParamQueryUnlocked st.missionsDb
        ("SELECT id,status FROM full_access_requests WHERE mission_id=?1 AND (status='pending' OR (status='denied' AND decided_at>?2)) " ++
         "ORDER BY status='pending' DESC LIMIT 1;") #[callerMid, recent]
      | return .error "request_read_failed"
    if let some row := mine[1]? then
      if (row[1]?).getD "" == "pending" then return .ok (pending ((row[0]?).getD ""))
      return .ok (refuse "declined" "The user declined full access. Continue read-only and ask again only if they tell you to.")
    match ← execParamQueryUnlocked st.missionsDb
        "INSERT INTO full_access_requests(id,mission_id,title,reason,status,created_at) VALUES(?1,?2,?3,?4,'pending',?5);"
        #[reqId, callerMid, plainLine m.title, why, nowIso] with
    | .ok _ => return .ok (pending reqId)
    | .error e => return .error e
  match answer with
  | .ok v => return v
  | .error "not_a_side_agent" | .error "mission_not_found" =>
    return refuse "not_a_side_agent" "Only a /btw side agent can ask for full access."
  | .error _ => return refuse "request_not_saved" "The request could not be saved. Try again."

private def fullAccessError (e : String) : Nat × String :=
  let code := if e == "request_not_found" then 404
    else if #["approval_not_pending", "mission_ended", "not_a_side_agent", "mission_not_found", "not_granted"].contains e then 409
    else 500
  (code, renderCompact (.obj #[("error", .str (if code == 500 then "full_access_write_failed" else e))]))

/-- Status and mission of one request. The caller holds the missions DB transaction. -/
private def fullAccessRowUnlocked (st : CoreStore) (reqId : String) : IO (Except String (String × String)) := do
  let .ok rows ← execParamQueryUnlocked st.missionsDb
      "SELECT status,mission_id FROM full_access_requests WHERE id=?1;" #[reqId] | return .error "request_read_failed"
  let some row := rows[1]? | return .error "request_not_found"
  return .ok ((row[0]?).getD "", (row[1]?).getD "")

/-- Apply the user's answer: the agent's authority, its next turn and the record change in one transaction. -/
def decideFullAccess (st : CoreStore) (reqId : String) (approve : Bool)
    (nowEpochSec : UInt64) : IO (Except (Nat × String) JVal) := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let cid ← newUuidV4
  let done ← withImmediateTx st.missionsDb do
    let (status, mid) ← match ← fullAccessRowUnlocked st reqId with
      | .ok r => pure r
      | .error e => return .error e
    if status != "pending" then return .error "approval_not_pending"
    match ← sideMissionUnlocked st mid with
    -- A refusal always settles the request, even when its mission is gone.
    | .error e => if approve then return .error e
    | .ok m =>
      if approve && sideMissionEnded m then return .error "mission_ended"
      if let .error e ← setSideAuthorityUnlocked st mid m (if approve then "writer" else "readonly") nowIso then
        return .error e
      if !sideMissionEnded m then
        -- An idle agent now waits for a wake-up, as after `schedule_wakeup`. A finished Goal stays finished.
        if let .error e ← execParamQueryUnlocked st.missionsDb
            ("UPDATE missions SET goal_mode=CASE WHEN terminal_reason='remote_goal_complete' THEN 0 ELSE goal_mode END," ++
             "status='awaiting_user',terminal_reason='awaiting_wakeup' WHERE id=?1 AND status='completed';") #[mid] then
          return .error e
        -- The newest answer is the one the agent hears.
        if let .error e ← execParamQueryUnlocked st.missionsDb
            "UPDATE mission_continuations SET phase=4,error='superseded',updated_at=?2 WHERE mission_id=?1 AND source='full-access' AND phase IN (1,2);"
            #[mid, nowIso] then
          return .error e
        let prompt := if approve then
            "The user approved full access. You can now run commands, edit files and use the network and GitHub like a normal mission. Continue the request you were working on."
          else "The user declined full access. Finish the request as well as you can read-only, and say what you could not do."
        if let .error e ← execParamQueryUnlocked st.missionsDb
            ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
             "SELECT ?1,id,COALESCE(run_generation,1),1,CAST(?3 AS INTEGER),'time','full_access',?4,?5,?6,'full-access','','',1,?7,?7 FROM missions WHERE id=?2;")
            #[cid, mid, s!"{nowEpochSec}", prompt, s!"full-access:{reqId}", reqId, nowIso] then
          return .error e
    match ← execParamQueryUnlocked st.missionsDb
        "UPDATE full_access_requests SET status=?2,decided_at=?3 WHERE id=?1;"
        #[reqId, if approve then "approved" else "denied", nowIso] with
    | .ok _ => return .ok ()
    | .error e => return .error e
  match done with
  | .error e => return .error (fullAccessError e)
  | .ok () => return .ok (((← fullAccessRequests st reqId)[0]?).getD (.obj #[("id", .str reqId)]))

/-- Make an upgraded agent read-only again. In the same transaction its wake-up is dropped, its running
    job is told to stop, and a launch still on its way is marked so that it cannot start. `stop` names the
    turn that was running, for the caller to end. `none` when the id is not a full-access request. -/
def revokeFullAccess? (st : CoreStore) (reqId : String) (nowEpochSec : UInt64) :
    IO (Option (Except (Nat × String) JVal)) := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let done ← withImmediateTx st.missionsDb do
    let (status, mid) ← match ← fullAccessRowUnlocked st reqId with
      | .ok r => pure r
      | .error e => return .error e
    if status == "revoked" then return .ok .null
    if status != "approved" then return .error "not_granted"
    let write (query : String) (params : Array String) : IO (Except String Unit) := do
      return (← execParamQueryUnlocked st.missionsDb query params).map fun _ => ()
    let mut stop : JVal := .null
    match ← sideMissionUnlocked st mid with
    | .error "mission_not_found" => pure ()
    | .error e => return .error e
    | .ok m =>
      if let .error e ← setSideAuthorityUnlocked st mid m "readonly" nowIso then return .error e
      if let .error e ← write
          "UPDATE mission_continuations SET phase=4,error='revoked',updated_at=?2 WHERE mission_id=?1 AND source='full-access' AND phase IN (1,2);"
          #[mid, nowIso] then return .error e
      if let .error e ← write
          ("UPDATE remote_node_jobs SET payload_json=json_set(CASE WHEN json_valid(payload_json) THEN payload_json ELSE '{}' END,'$.authority_revoked',1)," ++
           "updated_at=?2 WHERE mission_id=?1 AND state IN " ++ Orb.States.JobState.unconfirmedSql ++ " " ++
           "AND COALESCE(CASE WHEN json_valid(payload_json) THEN json_extract(payload_json,'$.authority_mode') END,'')<>'readonly';") #[mid, nowIso] then return .error e
      if let .error e ← write
          ("UPDATE remote_node_jobs SET state='cancel_requested',updated_at=?2 WHERE mission_id=?1 AND state NOT IN " ++
           "('terminal','completed','succeeded','failed','aborted','cancelled','lost','submitting','uncertain','cancel_requested');")
          #[mid, nowIso] then return .error e
      if #["active", "pending", "waiting_background"].contains m.status then
        stop := .obj #[("mission_id", .str mid), ("run_generation", JVal.nat m.generation)]
    match ← write "UPDATE full_access_requests SET status='revoked',revoked_at=?2 WHERE id=?1;" #[reqId, nowIso] with
    | .ok () => return .ok stop
    | .error e => return .error e
  match done with
  | .error "request_not_found" => return none
  | .error e => return some (.error (fullAccessError e))
  | .ok stop => return some (.ok (.obj #[("ok", .bool true), ("stop", stop)]))

/-- The activity log, derived from the requests so it cannot disagree with them. -/
private def fullAccessAudit (reqs : Array JVal) : Array JVal := Id.run do
  let mut out : Array JVal := #[]
  for r in reqs do
    let entry (time action : String) := JVal.obj #[
      ("at", .str time), ("request_id", r.fieldOrNull "id"), ("requester_mission_id", r.fieldOrNull "requester_mission_id"),
      ("requester_label", r.fieldOrNull "requester_title"), ("target_mission_id", r.fieldOrNull "target_mission_id"),
      ("action", .str action), ("detail", .str "full access")]
    let field (k : String) := (r.fieldStr? k).getD ""
    out := out.push (entry (field "created_at") "requested")
    if !(field "decided_at").isEmpty then
      out := out.push (entry (field "decided_at") (if field "status" == "denied" then "denied" else "approved"))
    if !(field "revoked_at").isEmpty then out := out.push (entry (field "revoked_at") "revoked")
  return out

/-- Single-host grants can last a day. Approval can shorten a request,
    never extend its signed duration. Keep the separate dev and fleet limits. -/
def privilegeTtlMinutes (scope host : String) (requested : Nat)
    (approved? : Option Nat) : Nat :=
  let single := host.trimAscii.toString.toLower
  let limit := if single.isEmpty || single == "all" || single == "*" ||
      !["root_exec", "host_admin", "ops_read", "service_deploy"].contains scope then 240 else 1440
  Nat.max 1 (Nat.min limit (Nat.min requested (approved?.getD requested)))

private def approveSinglePrivilegeRequest
    (st : CoreStore)
    (dataRoot reqId : String)
    (ttlOverride? : Option Nat)
    (sessScopedOverride? : Option Bool)
    (nowEpochSec : UInt64)
    (nowIso : String)
    (onMissionEvent? : Option (String → String → String → IO Unit) := none) : IO (Except (Nat × String) (JVal × String × String × UInt64)) := do
  let doc ← readDataJsonObj dataRoot "privilege_access.json"
  let reqs := (doc.fieldArr? "requests").getD #[]
  let some r := reqs.find? (fun x => (x.fieldStr? "id").getD "" == reqId)
    | return .error (404, "{\"error\":\"request_not_found\"}")
  let normalized := normalizePrivilegeRequestJVal r #[] nowEpochSec nowIso
  if normalized.fieldStr? "state" != some "pending" then
    return .error (409, "{\"error\":\"approval_not_pending\"}")
  -- A second, separately signed challenge must not mint another lease either.
  let .ok _ ← execParamQuery st.missionsDb
    "CREATE TABLE IF NOT EXISTS approved_privilege_requests (id TEXT PRIMARY KEY);" #[]
    | return .error (500, "{\"error\":\"approval_store_failed\"}")
  let .ok claimed ← execParamQuery st.missionsDb
    "INSERT INTO approved_privilege_requests(id) VALUES(?1) ON CONFLICT DO NOTHING RETURNING id;" #[reqId]
    | return .error (500, "{\"error\":\"approval_store_failed\"}")
  if claimed.size != 2 then return .error (409, "{\"error\":\"approval_not_pending\"}")
  let gid ← newUuidV4
  let .ok rnd ← OrbNetLeaf.Crypto.randBytes 24
    | return .error (500, "{\"error\":\"csprng_failed\"}")
  let leaseTok := "orb-pl-" ++ bytesToHexLower rnd
  let baseTtl := (r.fieldNat? "ttl_minutes").getD 30
  let units := extractAllowedUnitsFromRequest r
  let unitsJson := renderCompact (.arr (units.map JVal.str))
  let mid := ((r.fieldStr? "requester_mission_id").orElse (fun _ => r.fieldStr? "mission_id") |>.getD "").trimAscii.toString
  let targetHost :=
    let th := ((r.fieldStr? "target_host").getD "self").trimAscii.toString
    if th.isEmpty then "self" else th
  let scope :=
    let sc := ((r.fieldStr? "scope").getD "ops_read").trimAscii.toString
    if sc == "systemctl" || sc.isEmpty then "service_deploy" else sc
  let ttlMins := privilegeTtlMinutes scope targetHost baseTtl ttlOverride?
  let sessScoped := ((r.fieldBool? "session_scoped").getD true) || sessScopedOverride?.getD false
  let expEpoch := nowEpochSec + (ttlMins * 60).toUInt64
  let expIso := formatEpochIso8601Utc expEpoch
  let lease : PrivilegeLeaseRecord := {
    grantId := gid
    leaseToken := leaseTok
    missionId := mid
    targetHost := targetHost
    scope := scope
    allowedUnitsJson := unitsJson
    requireForceCmd := false
    biometricSigned := true
    revoked := false
    expiresAtEpoch := expEpoch
    leaseEpoch := expEpoch
    sessionScoped := sessScoped
    sessionId := if mid.isEmpty then ((r.fieldStr? "session_id").getD "").trimAscii.toString else ""
    sessionExpiresAtEpoch := expEpoch
  }
  if let .error e ← upsertPrivilegeLease st lease then
    return .error (500, s!"\{\"error\":{jsonEscape e}}")
  let mut approvedNorm : JVal := .obj #[]
  let mut nextReqs : Array JVal := #[]
  for x in reqs do
    if (x.fieldStr? "id").getD "" == reqId then
      let upd := x
        |>.setField "state" (.str "approved")
        |>.setField "status" (.str "approved")
        |>.setField "grant_id" (.str gid)
        |>.setField "ttl_minutes" (JVal.nat ttlMins)
        |>.setField "session_scoped" (.bool sessScoped)
        |>.setField "decided_at" (.str nowIso)
        |>.setField "expires_at" (.str expIso)
        |>.removeField "revoked_at"
      let norm := normalizePrivilegeRequestJVal upd #[(gid, false, expEpoch)] nowEpochSec nowIso
      approvedNorm := norm
      nextReqs := nextReqs.push norm
    else nextReqs := nextReqs.push x
  let audits := (doc.fieldArr? "audit").getD #[]
  let auditEntry := JVal.obj #[
    ("at", .str nowIso),
    ("request_id", .str reqId),
    ("requester_mission_id", if mid.isEmpty then .null else .str mid),
    ("requester", approvedNorm.fieldOrNull "requester"),
    ("target_host", .str targetHost),
    ("scope", .str scope),
    ("action", .str "approved"),
    ("detail", match units[0]? with | some u => .str u | none => .null)
  ]
  let nextDoc := (doc.setField "requests" (.arr nextReqs)).setField "audit" (.arr (#[auditEntry] ++ audits))
  discard <| writeDataJsonObj dataRoot "privilege_access.json" nextDoc
  notifyPrivilegeApprovalDecision st approvedNorm "approved" nowEpochSec nowIso onMissionEvent?
  return .ok (approvedNorm, gid, leaseTok, expEpoch)

def mcpRequestPrivilegedAccess
    (st? : Option CoreStore)
    (dataRoot missionId sessionId scope targetHost reason : String)
    (allowedUnits : Array String) (ttlMinutes : Nat) (nowEpochSec : UInt64)
    (sessionScoped : Bool := true)
    (waitSecs : Nat := 0) : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let doc ← readDataJsonObj dataRoot "privilege_access.json"
  let reqs := (doc.fieldArr? "requests").getD #[]
  let reqId ← newUuidV4
  let cleanMid := missionId.trimAscii.toString
  let cleanHost := if targetHost.trimAscii.toString.isEmpty then "self" else targetHost.trimAscii.toString
  let cleanScope :=
    let sc := scope.trimAscii.toString
    if sc == "systemctl" then "service_deploy"
    else if sc.isEmpty then "root_exec"
    else sc
  let cleanHost := if cleanScope == "dev_operator" then "dev" else cleanHost
  let clampedTtl := privilegeTtlMinutes cleanScope cleanHost ttlMinutes none
  let allowedUnits := if cleanScope == "dev_operator" then #[] else allowedUnits
  let cleanUnits := allowedUnits.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let allowedUnitField : JVal := match cleanUnits[0]? with | some u => .str u | none => .null
  let titleOpt ← match st? with
    | some st => lookupMissionTitleOpt st cleanMid
    | none => pure none
  let reqSubj : JVal :=
    if cleanMid.isEmpty then
      buildExternalRequesterJVal sessionId "cli" "sandboxed-mcp"
    else
      .obj #[("kind", .str "mission"), ("mission_id", .str cleanMid)]
  let newReq := JVal.obj #[
    ("id", .str reqId),
    ("requester_mission_id", if cleanMid.isEmpty then .null else .str cleanMid),
    ("mission_id", if cleanMid.isEmpty then .null else .str cleanMid),
    ("requester_title", match titleOpt with | some t => .str t | none => .null),
    ("requester", reqSubj),
    ("session_id", if sessionId.trimAscii.toString.isEmpty then .null else .str sessionId.trimAscii.toString),
    ("scope", .str cleanScope),
    ("target_host", .str cleanHost),
    ("allowed_unit", allowedUnitField),
    ("allowed_units", .arr (cleanUnits.map JVal.str)),
    ("session_scoped", .bool sessionScoped),
    ("ttl_minutes", JVal.nat clampedTtl),
    ("reason", .str reason),
    ("state", .str "pending"),
    ("status", .str "pending"),
    ("created_at", .str nowIso),
    ("decided_at", .null),
    ("expires_at", .null),
    ("revoked_at", .null)
  ]
  let audits := (doc.fieldArr? "audit").getD #[]
  let auditEntry := JVal.obj #[
    ("at", .str nowIso),
    ("request_id", .str reqId),
    ("requester_mission_id", if cleanMid.isEmpty then .null else .str cleanMid),
    ("requester", reqSubj),
    ("target_host", .str cleanHost),
    ("scope", .str cleanScope),
    ("action", .str "requested"),
    ("detail", if reason.isEmpty then .null else .str reason)
  ]
  let nextDoc := (doc.setField "requests" (.arr (reqs.push newReq))).setField "audit" (.arr (#[auditEntry] ++ audits))
  discard <| writeDataJsonObj dataRoot "privilege_access.json" nextDoc
  let armed ← match st? with
    | some st =>
      if !cleanMid.isEmpty && cleanScope != "dev_operator" then
        armPrivilegeApprovalWakeup st cleanMid reqId cleanScope cleanHost nowEpochSec
      else pure false
    | none => pure false
  let boundedWait := Nat.min 25 waitSecs
  let rec pollDecision : Nat → IO (Option JVal)
    | 0 => pure none
    | n + 1 => do
      let curDoc ← readDataJsonObj dataRoot "privilege_access.json"
      let curReq? := ((curDoc.fieldArr? "requests").getD #[]).find? (fun r => (r.fieldStr? "id").getD "" == reqId)
      let stStr := (curReq?.bind fun r => (r.fieldStr? "state").orElse (fun _ => r.fieldStr? "status")).getD "pending"
      if stStr != "pending" then return curReq?
      IO.sleep 1000
      pollDecision n
  if let some decided ← (if boundedWait > 0 then pollDecision boundedWait else pure none) then
    let stStr := ((decided.fieldStr? "state").orElse (fun _ => decided.fieldStr? "status")).getD "pending"
    let gid := (decided.fieldStr? "grant_id").getD ""
    let mut leaseTok : String := ""
    if stStr == "approved" && !gid.isEmpty then
      if let some st := st? then
        if let .ok rs ← execParamQuery st.missionsDb
            "SELECT lease_token FROM privilege_leases WHERE grant_id=?1 AND revoked=0 LIMIT 1;" #[gid] then
          if rs.size > 1 then leaseTok := (rs[1]?.bind (·[0]?)).getD ""
    let hint : JVal :=
      if stStr == "approved" then
        if cleanHost == "self" then
          .str "Use `ORB_JIT_LEASE=<lease_token> orb-sudo <command>` on this node, or call `execute_privileged_command` with `target_host: \"self\"`."
        else
          .str s!"Approved for {cleanScope} on {cleanHost}. Call `execute_privileged_command` with `target_host: \"{cleanHost}\"` and `argv: [\"...\"]`."
      else .null
    let mut fields : Array (String × JVal) := #[
      ("status", .str stStr),
      ("state", .str stStr),
      ("request_id", .str reqId),
      ("id", .str reqId),
      ("scope", .str cleanScope),
      ("target_host", .str cleanHost),
      ("allowed_unit", allowedUnitField),
      ("session_scoped", .bool sessionScoped),
      ("ttl_minutes", JVal.nat clampedTtl),
      ("allow_exec", .bool (stStr == "approved")),
      ("usage_hint", hint)
    ]
    if !gid.isEmpty then fields := fields.push ("grant_id", .str gid)
    if !leaseTok.isEmpty then fields := fields.push ("lease_token", .str leaseTok)
    return .obj fields
  return .obj #[
    ("status", .str "pending"),
    ("state", .str "pending"),
    ("request_id", .str reqId),
    ("id", .str reqId),
    ("scope", .str cleanScope),
    ("target_host", .str cleanHost),
    ("allowed_unit", allowedUnitField),
    ("session_scoped", .bool sessionScoped),
    ("ttl_minutes", JVal.nat clampedTtl),
    ("auto_resume", .bool armed),
    ("message", .str (if armed then
      s!"Waiting for Thomas to approve with Touch ID / Face ID (request {reqId}). End your turn once ready; Orb will automatically resume this mission when approved or denied."
    else
      s!"Waiting for Thomas to approve with Touch ID / Face ID (request {reqId})."))
  ]

def mcpListPrivilegedAccess (st : CoreStore) (dataRoot missionId : String) (nowEpochSec : UInt64)
    (sessionId : String := "") (includeLeaseTokensForOwner : Bool := false) : IO JVal := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let doc ← readDataJsonObj dataRoot "privilege_access.json"
  let sql :=
    if missionId.isEmpty && !includeLeaseTokensForOwner then
      "SELECT grant_id, mission_id, target_host, scope, allowed_units_json, revoked, expires_at_epoch, lease_token FROM privilege_leases ORDER BY expires_at_epoch DESC LIMIT 100;"
    else
      "SELECT grant_id, mission_id, target_host, scope, allowed_units_json, revoked, expires_at_epoch, lease_token FROM privilege_leases WHERE mission_id=?1 ORDER BY expires_at_epoch DESC LIMIT 100;"
  let args := if missionId.isEmpty && !includeLeaseTokensForOwner then #[] else #[missionId]
  let mut grants : Array JVal := #[]
  let mut leaseLookup : Array (String × Bool × UInt64) := #[]
  if let .ok rs ← execParamQuery st.missionsDb sql args then
    for i in [1:rs.size] do
      let r := rs[i]!
      let gid := (r[0]?).getD ""
      let mid := (r[1]?).getD ""
      -- Empty-mission sessions are distinct external/operator identities, not
      -- an invitation to enumerate or redeem every other mission's host lease.
      if includeLeaseTokensForOwner && missionId.isEmpty then
        let owned := !sessionId.isEmpty && ((doc.fieldArr? "requests").getD #[]).any (fun req =>
          req.fieldStr? "grant_id" == some gid && req.fieldStr? "session_id" == some sessionId &&
          ((req.fieldStr? "requester_mission_id").getD "").isEmpty)
        unless owned do continue
      let th := (r[2]?).getD "self"
      let sc := (r[3]?).getD ""
      let units := (OrbBin.Json.parse ((r[4]?).getD "[]")).toOption.getD (.arr #[])
      let rev := ((r[5]?).getD "0") != "0"
      let exp := (((r[6]?).bind String.toNat?).getD 0).toUInt64
      let ltok := (r[7]?).getD ""
      leaseLookup := leaseLookup.push (gid, rev, exp)
      let baseFields : Array (String × JVal) := #[
        ("id", .str gid),
        ("grant_id", .str gid),
        ("mission_id", .str mid),
        ("target_host", .str th),
        ("scope", .str sc),
        ("allowed_units", units),
        ("revoked", .bool rev),
        ("active", .bool (!rev && nowEpochSec < exp)),
        ("expires_at", .str (formatEpochIso8601Utc exp)),
        ("expires_at_epoch", JVal.uint64 exp)
      ]
      let grantFields :=
        if includeLeaseTokensForOwner && !rev && nowEpochSec < exp && !ltok.isEmpty then
          baseFields.push ("lease_token", .str ltok)
        else
          baseFields
      grants := grants.push (.obj grantFields)
  let rawReqs := ((doc.fieldArr? "requests").getD #[]).filter (fun r =>
    if !missionId.isEmpty then
      ((r.fieldStr? "requester_mission_id").orElse (fun _ => r.fieldStr? "mission_id") |>.getD "") == missionId
    else if includeLeaseTokensForOwner && !sessionId.isEmpty then
      let rMid := (r.fieldStr? "requester_mission_id").orElse (fun _ => r.fieldStr? "mission_id") |>.getD ""
      let rSid := (r.fieldStr? "session_id").getD ""
      rMid.isEmpty && rSid == sessionId
    else
      true)
  let normReqs := (rawReqs.map (fun r => normalizePrivilegeRequestJVal r leaseLookup nowEpochSec nowIso)).reverse
  let auditArr := (doc.fieldArr? "audit").getD #[]
  let cmdAuditArr := (doc.fieldArr? "command_audit").getD #[]
  let incidentsArr := (doc.fieldArr? "bunker_incidents").getD #[]
  return .obj #[
    ("requests", .arr normReqs),
    ("grants", .arr grants),
    ("audit", .arr auditArr),
    ("command_audit", .arr cmdAuditArr),
    ("bunker_incidents", .arr incidentsArr)
  ]

def mcpRevokePrivilegedAccess (st : CoreStore) (dataRoot : String) (idOrGrantId missionId : String)
    (nowEpochSec : UInt64 := 0) (sessionId : String := "") (enforceCallerOwnership : Bool := false) : IO (Option JVal) := do
  let cleanTarget := idOrGrantId.trimAscii.toString
  if cleanTarget.isEmpty then return none
  let nowIso := if nowEpochSec == 0 then "revoked" else formatEpochIso8601Utc nowEpochSec
  let doc ← readDataJsonObj dataRoot "privilege_access.json"
  let reqs := (doc.fieldArr? "requests").getD #[]
  let matchedReq? := reqs.find? (fun r =>
    (r.fieldStr? "id").getD "" == cleanTarget || (r.fieldStr? "grant_id").getD "" == cleanTarget)
  if enforceCallerOwnership then
    match matchedReq? with
    | some req =>
      let rMid := ((req.fieldStr? "requester_mission_id").orElse (fun _ => req.fieldStr? "mission_id") |>.getD "").trimAscii.toString
      let rSid := ((req.fieldStr? "session_id").getD "").trimAscii.toString
      if !missionId.isEmpty then
        if rMid != missionId then return none
      else if !sessionId.isEmpty then
        if !rMid.isEmpty || rSid != sessionId then return none
      else return none
    | none =>
      if !missionId.isEmpty then
        match ← execParamQuery st.missionsDb
            "SELECT 1 FROM privilege_leases WHERE (grant_id=?1 OR lease_token=?1) AND mission_id=?2 LIMIT 1;"
            #[cleanTarget, missionId] with
        | .ok rs => if rs.size ≤ 1 then return none
        | .error _ => return none
      else if !sessionId.isEmpty then
        match ← execParamQuery st.missionsDb
            "SELECT 1 FROM privilege_leases WHERE (grant_id=?1 OR lease_token=?1) AND mission_id='' AND session_id=?2 LIMIT 1;"
            #[cleanTarget, sessionId] with
        | .ok rs => if rs.size ≤ 1 then return none
        | .error _ => return none
      else return none
  let gid :=
    match matchedReq?.bind (·.fieldStr? "grant_id") with
    | some g => if g.isEmpty then cleanTarget else g
    | none => cleanTarget
  let _ ←
    if !enforceCallerOwnership && missionId.isEmpty then
      execParamQuery st.missionsDb "UPDATE privilege_leases SET revoked=1 WHERE grant_id=?1;" #[gid]
    else if !missionId.isEmpty then
      execParamQuery st.missionsDb "UPDATE privilege_leases SET revoked=1 WHERE grant_id=?1 AND mission_id=?2;" #[gid, missionId]
    else
      execParamQuery st.missionsDb "UPDATE privilege_leases SET revoked=1 WHERE grant_id=?1 AND mission_id='' AND session_id=?2;" #[gid, sessionId]
  let mut revokedOut? : Option JVal := none
  let mut nextReqs : Array JVal := #[]
  for r in reqs do
    if (r.fieldStr? "id").getD "" == cleanTarget || (!gid.isEmpty && (r.fieldStr? "grant_id").getD "" == gid) then
      let upd := r
        |>.setField "state" (.str "revoked")
        |>.setField "status" (.str "revoked")
        |>.setField "revoked_at" (.str nowIso)
      let norm := normalizePrivilegeRequestJVal upd #[(gid, true, 0)] nowEpochSec nowIso
      revokedOut? := some norm
      nextReqs := nextReqs.push norm
    else nextReqs := nextReqs.push r
  if revokedOut?.isSome then
    discard <| writeDataJsonObj dataRoot "privilege_access.json" (doc.setField "requests" (.arr nextReqs))
  return revokedOut?

/-- The approved target must match even when a client omits the
execution host. "self" never implies another machine. The node identity
and mission ownership checks are additional, independent fences. -/
def grantTargetMatches (lease requested executing : String) : Bool :=
  lease == "all" || lease == requested ||
    (requested == "self" && !executing.isEmpty && lease == executing)

private def privHash64Fnv1a (s : String) : UInt64 := Id.run do
  let mut h : UInt64 := 14695981039346656037
  for b in s.toUTF8.toList do
    h := (h ^^^ b.toUInt64) * 1099511628211
  return if h == 0 then 1 else h

/-- Canonicalize fleet target host aliases for privilege lease matching and SSH dispatch. -/
def canonicalPrivilegeTargetHost (raw : String) : String :=
  let low := raw.trimAscii.toString.toLower
  match low with
  | "local" | "localhost" | "local-node" | "self" => "self"
  | "orb-core" | "agent-core" => "agent-core"
  | "dgx-spark" | "spark" | "spark-de79" => "dgx-spark"
  | "thomas-md" | "thomas.md" => "thomas-md"
  | "uruk" | "old-agent" => "uruk"
  | "lagash" | "watchtower" | "media-exit" => "lagash"
  | "macbook-air" | "mac" | "thomas-air" | "m2air" => "macbook-air"
  | "umbrel" | "umbrel.home" | "umbrel.local" | "umbrel.mesh" | "home-assistant" => "umbrel"
  | "nimrud" | "agent-starknet-id" | "agent.starknet.id" => "nimrud"
  | "rpc-starknet-id" | "rpc.starknet.id" => "rpc.starknet.id"
  | "utu-lfglabs" | "utu.lfglabs.dev" => "utu.lfglabs.dev"
  | "signer-starknet-id" | "signer.starknet.id" => "signer.starknet.id"
  | "api-starknet-id" | "api.starknet.id" => "api.starknet.id"
  | "sepolia-starknet-id" | "sepolia.api.starknet.id" => "sepolia.api.starknet.id"
  | "api-federation" | "api.federation.lfg.rs" | "utu_backend" => "api.federation.lfg.rs"
  | other => other

/-- Resolve a concrete fleet host to `(sshDestination?, needsSudoForRoot)` (`none` = local `agent-core`). -/
private def resolveFleetSshDestination (execHost : String) : Except String (Option String × Bool) :=
  match canonicalPrivilegeTargetHost execHost with
  | "agent-core" => .ok (none, false)
  | "thomas-md" => .ok (some "thomas-md", false)
  | "ashur" => .ok (some "ashur", false)
  | "uruk" => .ok (some "uruk", false)
  | "dgx-spark" => .ok (some "dgx-spark", true)
  | "babylon" => .ok (some "babylon", true)
  | "nippur" => .ok (some "nippur", true)
  | "lagash" => .ok (some "lagash", true)
  | "nimrud" => .ok (some "nimrud", true)
  | "polymath" => .ok (some "polymath", true)
  | "maven-repo" => .ok (some "maven-repo", true)
  | "macbook-air" => .ok (some "macbook-air", false)
  | "umbrel" => .ok (some "umbrel", true)
  | "rpc.starknet.id" => .ok (some "root@135.181.75.104", false)
  | "utu.lfglabs.dev" => .ok (some "root@88.99.67.234", false)
  | "signer.starknet.id" => .ok (some "ubuntu@141.94.26.62", true)
  | "api.starknet.id" => .ok (some "ubuntu@5.39.72.91", true)
  | "sepolia.api.starknet.id" => .ok (some "ubuntu@5.39.73.3", true)
  | "api.federation.lfg.rs" => .ok (some "root@141.94.207.48", false)
  | other => .error s!"Unsupported or unknown fleet target_host `{other}`"

private def privShellSingleQuote (s : String) : String :=
  "'" ++ String.intercalate "'\"'\"'" (s.splitOn "'") ++ "'"

/-- Execute an audited privileged command over Core's SSH broker (or locally for an explicit `agent-core`
    grant) after verifying the active biometric lease through `OrbBin.PrivdShared.checkScopeRestrictions`,
    `Orb.Kernel.bunkerStep`, `Orb.Kernel.privilegeStep`, and `Orb.Kernel.authToctouExecuteStep`. -/
def permitsUmbrelSudo (external : Bool) (mission target granted : String)
    (dest : Option String) (needsSudo : Bool) (scope : String) (argv : Array String) : Bool :=
  !external && !mission.isEmpty && target == "umbrel" && granted == "umbrel" &&
    dest == some "umbrel" && needsSudo && scope == "root_exec" &&
    (argv[0]?.any fun cmd => !cmd.isEmpty && !cmd.startsWith "-" && (cmd.splitOn "/").getLast? != some "sudo")

def umbrelExecScript : String := "exec \"$@\" </dev/null"

def mcpExecutePrivilegedCommand
    (st : CoreStore)
    (dataRoot missionId sessionId : String)
    (isExternal : Bool)
    (placementNode? : Option String)
    (bunkerStateLive : UInt8)
    (args : JVal)
    (nowEpochSec : UInt64) (workingDir project : String)
    (isManaged : IO Bool) (armPending : JVal → IO Unit) : IO (Except (String × String) JVal) := do
  let useSecret := args.fieldBool? "umbrel_sudo" == some true
  let rawTarget := ((args.fieldStr? "target_host").getD "").trimAscii.toString
  if rawTarget.isEmpty then
    return .error ("invalid_arguments", "target_host is required")
  let normTarget := canonicalPrivilegeTargetHost rawTarget
  if isExternal && normTarget == "self" then
    return .error ("invalid_arguments", "External MCP sessions have no placement node; specify an explicit fleet target_host instead of \"self\"")
  let execHost ←
    if normTarget != "self" then
      pure normTarget
    else
      if missionId.trimAscii.toString.isEmpty then
        return .error ("invalid_arguments", "target_host=\"self\" requires a mission-scoped session")
      else
        match placementNode?.map canonicalPrivilegeTargetHost with
        | some n =>
          if n.isEmpty || n == "unknown" || n == "agent-core" || n == "self" || n == "client" || n.startsWith "managed-" then
            return .error ("invalid_target_host", "target_host \"self\" is not a static fleet node for this mission; specify the target fleet host explicitly")
          else pure n
        | none =>
          return .error ("invalid_target_host", "target_host \"self\" requires a remote fleet placement node; specify the target fleet host explicitly")
  let (sshDest?, needsSudo) ← match resolveFleetSshDestination execHost with
    | .ok pair => pure pair
    | .error e => return .error ("invalid_target_host", e)
  let cwd? := (args.fieldStr? "cwd").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let argv : Array String :=
    match args.fieldArr? "argv" with
    | some xs => xs.filterMap JVal.asStr?
    | none =>
      match args.fieldStr? "command" with
      | some c => ((c.splitOn " ").map (·.trimAscii.toString) |>.filter (!·.isEmpty)).toArray
      | none => #[]
  if argv.isEmpty then
    return .error ("invalid_arguments", "argv (non-empty array of command tokens) is required")
  let cmdText := String.intercalate " " argv.toList
  let explicitTok := ((args.fieldStr? "lease_token").getD "").trimAscii.toString
  let explicitReq := ((args.fieldStr? "request_id").orElse (fun _ => args.fieldStr? "grant_id") |>.getD "").trimAscii.toString
  let leaseTok? : Option String ← do
    if !explicitTok.isEmpty then
      pure (some explicitTok)
    else if !explicitReq.isEmpty then
      let doc ← readDataJsonObj dataRoot "privilege_access.json"
      let gid := (((doc.fieldArr? "requests").getD #[]).find? (fun r =>
        (r.fieldStr? "id").getD "" == explicitReq || (r.fieldStr? "grant_id").getD "" == explicitReq)).bind (·.fieldStr? "grant_id") |>.getD explicitReq
      let sql :=
        if !missionId.isEmpty then
          "SELECT lease_token FROM privilege_leases WHERE grant_id=?1 AND mission_id=?2 AND revoked=0 LIMIT 1;"
        else
          "SELECT lease_token FROM privilege_leases WHERE grant_id=?1 AND mission_id='' AND session_id=?2 AND revoked=0 LIMIT 1;"
      let qArgs := #[gid, if !missionId.isEmpty then missionId else sessionId]
      match ← execParamQuery st.missionsDb sql qArgs with
      | .ok rs => pure (if rs.size > 1 then (rs[1]?.bind (·[0]?)).filter (!·.isEmpty) else none)
      | .error _ => pure none
    else
      let sql :=
        if !missionId.isEmpty then
          "SELECT lease_token, target_host, expires_at_epoch, scope FROM privilege_leases WHERE mission_id=?1 AND revoked=0 ORDER BY expires_at_epoch DESC LIMIT 50;"
        else
          "SELECT lease_token, target_host, expires_at_epoch, scope FROM privilege_leases WHERE mission_id='' AND session_id=?1 AND revoked=0 ORDER BY expires_at_epoch DESC LIMIT 50;"
      let qArgs := #[if !missionId.isEmpty then missionId else sessionId]
      match ← execParamQuery st.missionsDb sql qArgs with
      | .error _ => pure none
      | .ok rs =>
        let mut found : Option String := none
        for i in [1:rs.size] do
          if found.isNone then
            let r := rs[i]!
            let tok := (r[0]?).getD ""
            let lHost := canonicalPrivilegeTargetHost ((r[1]?).getD "")
            let exp := (((r[2]?).bind String.toNat?).getD 0).toUInt64
            let hostOk := if useSecret then lHost == "umbrel" && r[3]? == some "root_exec"
              else lHost == "all" || lHost == normTarget || lHost == execHost
            if !tok.isEmpty && nowEpochSec < exp && hostOk then
              found := some tok
        pure found
  let some leaseTok := leaseTok?
    | return .error ("privilege_requires_lease",
        s!"No active approved privilege grant found for target_host `{normTarget}`. Call `request_privileged_access` with `target_host: \"{normTarget}\"` first.")
  let some lease ← lookupPrivilegeLease? st leaseTok
    | do
      discard <| appendPrivilegeAuditLog st "" missionId normTarget execHost s!"[pre-exec] {cmdText}" false s!"{nowEpochSec}"
      return .error ("unknown_lease", "Privilege lease token was not found")
  let some sRank := OrbBin.PrivdShared.parseGrantScope? lease.scope
    | do
      discard <| appendPrivilegeAuditLog st lease.grantId missionId normTarget execHost s!"[pre-exec] {cmdText}" false s!"{nowEpochSec}"
      return .error ("unknown_privilege_scope", s!"Lease scope `{lease.scope}` does not permit host command execution")
  let allowedUnits : Array String :=
    match OrbBin.Json.parse lease.allowedUnitsJson with
    | .ok (.arr us) => us.filterMap JVal.asStr?
    | _ => #[]
  let normLeaseHost := canonicalPrivilegeTargetHost lease.targetHost
  let targetMatches := grantTargetMatches normLeaseHost normTarget execHost
  let execMatches : Bool :=
    normTarget == "self" || normLeaseHost == "all" || execHost == normTarget || execHost == normLeaseHost
  let ownerMatches : Bool :=
    if !missionId.isEmpty then lease.missionId == missionId
    else !sessionId.isEmpty && lease.missionId.isEmpty && lease.sessionId == sessionId
  match ← OrbBin.PrivdShared.checkScopeRestrictions lease.scope allowedUnits argv cwd? #[] lease.requireForceCmd with
  | .error scopeErr =>
    discard <| appendPrivilegeAuditLog st lease.grantId missionId normTarget execHost s!"[pre-exec] {cmdText}" false s!"{nowEpochSec}"
    return .error ("scope_violation", scopeErr)
  | .ok _ => pure ()
  if lease.scope == "ops_read" then
    let sensitiveSubstrs := #["/etc/shadow", "/etc/gshadow", "/etc/paloma", ".sandboxed-sh", ".ssh",
      ".gemini", "cli-proxy-api", "private_key", ".env", "antigravity-oauth-token"]
    let touchesSensitive := argv.any (fun tok =>
      let low := tok.toLower
      sensitiveSubstrs.any (fun bad => (low.splitOn bad).length > 1)) ||
      (cwd?.any fun dir =>
        let low := dir.toLower
        sensitiveSubstrs.any (fun bad => (low.splitOn bad).length > 1))
    if touchesSensitive then
      discard <| appendPrivilegeAuditLog st lease.grantId missionId normTarget execHost s!"[pre-exec] {cmdText}" false s!"{nowEpochSec}"
      return .error ("scope_violation", "ops_read grant denies access to credential, key, or control-plane state paths")
  let persistedBunker ← readPersistedBunkerState st
  let effBunkerIn := if bunkerStateLive > persistedBunker then bunkerStateLive else persistedBunker
  let bunkerWord := Orb.Kernel.bunkerStep effBunkerIn 0 0 0 0
  let bunkerState : UInt8 := (bunkerWord &&& 0xFF).toUInt8
  let sameOwner : UInt8 := if ownerMatches && targetMatches && execMatches then 1 else 0
  let (missionActive, sessionExpiresAt) ← privilegeLeaseLiveness st lease nowEpochSec
  let leaseLapsed := lease.expiresAtEpoch ≤ nowEpochSec || missionActive == 0 || nowEpochSec ≥ sessionExpiresAt
  if leaseLapsed && !lease.revoked then
    discard <| execParamQuery st.missionsDb
      "UPDATE privilege_leases SET revoked=1 WHERE grant_id=?1 AND revoked=0;" #[lease.grantId]
  let privWord := Orb.Kernel.privilegeStep
    sameOwner missionActive
    (if lease.biometricSigned then 1 else 0)
    sRank sRank bunkerState
    (if lease.revoked || leaseLapsed then 1 else 0)
    nowEpochSec lease.expiresAtEpoch sessionExpiresAt
  let rawTgtHash : UInt32 := (privHash64Fnv1a normLeaseHost &&& 0xFFFFFFFF).toUInt32
  let tgtHash : UInt32 := if rawTgtHash == 0 then 1 else rawTgtHash
  let execHash : UInt32 := if execMatches then tgtHash else (tgtHash ^^^ 1)
  let cmdDigest := privHash64Fnv1a (cmdText ++ "\x00" ++ String.intercalate "\x00" argv.toList)
  let liveLeaseEp : UInt64 := if lease.leaseEpoch != 0 then lease.leaseEpoch else lease.expiresAtEpoch
  let toctouWord := Orb.Kernel.authToctouExecuteStep (sRank + 1) bunkerState
    tgtHash execHash
    liveLeaseEp (if lease.revoked then 0 else liveLeaseEp) nowEpochSec lease.expiresAtEpoch
    cmdDigest cmdDigest
  let allowExec := (privWord &&& 1) == 1 && toctouWord == 257
  let auditPre := fun (allowed : Bool) =>
    appendPrivilegeAuditLog st lease.grantId missionId normTarget execHost s!"[pre-exec] {cmdText}" allowed s!"{nowEpochSec}"
  if !allowExec then
    discard <| auditPre false
    let code := if bunkerState != 0 then "bunker_active" else "lease_denied"
    let msg := if bunkerState != 0 then "Bunker Mode is active; privileged host execution is locked"
      else "Privilege lease verification denied execution (expired, revoked, or host mismatch)"
    return .error (code, msg)
  if (args.field? "umbrel_sudo").isSome && (args.fieldBool? "umbrel_sudo").isNone then
    discard <| auditPre false
    return .error ("invalid_arguments", "umbrel_sudo must be boolean")
  let mut input? : Option String := none
  if useSecret then
    if !permitsUmbrelSudo isExternal missionId normTarget normLeaseHost sshDest? needsSudo lease.scope argv then
      discard <| auditPre false
      return .error ("scope_violation", "Umbrel sudo requires a mission's explicit Umbrel root_exec grant and unwrapped argv")
    let managed ← isManaged
    let .ok reply ← (brokerLookup workingDir dataRoot missionId project "UMBREL_ROOT_PASSWORD"
      "Authenticate approved Umbrel sudo command" managed (← coreEpochSec) ("mission:" ++ missionId)).toBaseIO
      | do
        discard <| auditPre false
        return .error ("secret_unavailable", "Umbrel sudo authorization unavailable")
    if reply.fieldStr? "status" == some "pending" then
      armPending reply
      discard <| auditPre false
      return .error ("secret_pending", "Approve Umbrel secret use in Inbox, then retry")
    let password := ((reply.field? "secret_delivery").bind (·.fieldStr? "value")).getD ""
    if reply.fieldStr? "status" != some "granted" || password.trimAscii.isEmpty ||
        password.toList.any (fun c => c == '\n' || c == '\r' || c.toNat == 0) then
      discard <| auditPre false
      return .error ("secret_unavailable", "Umbrel sudo requires an authorized single-line secret")
    let some fresh ← lookupPrivilegeLease? st leaseTok
      | do
        discard <| auditPre false
        return .error ("lease_denied", "Umbrel grant unavailable")
    let now ← coreEpochSec
    let (active, expires) ← privilegeLeaseLiveness st fresh now
    if fresh.revoked || fresh.grantId != lease.grantId || fresh.leaseEpoch != lease.leaseEpoch ||
        fresh.scope != lease.scope || fresh.targetHost != lease.targetHost || fresh.missionId != missionId ||
        !fresh.biometricSigned || active == 0 || now ≥ expires || now ≥ fresh.expiresAtEpoch ||
        (← readPersistedBunkerState st) != 0 then
      discard <| auditPre false
      return .error ("lease_denied", "Umbrel authorization changed during secret lookup")
    input? := some (password ++ "\n")
  discard <| auditPre true
  let stdin? := input?
  let t0Ms ← IO.monoMsNow
  let runExec : IO IO.Process.Output := do
    match sshDest? with
    | some dest =>
      let mut remoteCmd := "PATH=" ++ privShellSingleQuote OrbBin.PrivdShared.trustedExecPath ++ " SYSTEMD_PAGER=cat "
      if let some dir := cwd? then
        remoteCmd := remoteCmd ++ "&& cd -P -- " ++ privShellSingleQuote dir ++ " "
      else
        remoteCmd := remoteCmd ++ "&& true "
      let execPrefix :=
        if useSecret then
          "&& exec /usr/bin/sudo -k -S -p '' -- /bin/sh -c " ++
            privShellSingleQuote umbrelExecScript ++ " orb-sudo"
        else if needsSudo && (lease.scope == "root_exec" || lease.scope == "host_admin" || lease.scope == "service_deploy") &&
           argv[0]? != some "sudo" then
          "&& exec sudo -n --"
        else
          "&& exec"
      remoteCmd := "export " ++ remoteCmd ++ execPrefix
      for tok in argv do
        remoteCmd := remoteCmd ++ " " ++ privShellSingleQuote tok
      let rootSshCfg := "/root/.ssh/config"
      let hasRootSshCfg ← System.FilePath.pathExists rootSshCfg
      let sshArgs : Array String := #["120", "ssh"] ++
        (if hasRootSshCfg then #["-F", rootSshCfg] else #[]) ++
        (if useSecret then #["-T", "-a", "-S", "none", "-o", "StrictHostKeyChecking=yes"] else
          #["-o", "StrictHostKeyChecking=accept-new"]) ++
        #["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", dest, remoteCmd]
      IO.Process.output { cmd := "timeout", args := sshArgs } stdin?
    | none =>
      let envClean : Array (String × Option String) :=
        if lease.scope == "ops_read" then
          #[("PATH", some OrbBin.PrivdShared.trustedExecPath), ("HOME", some "/"), ("LANG", some "C.UTF-8"),
            ("SYSTEMD_PAGER", some "cat"), ("SYSTEMD_PAGERSECURE", some "1")]
        else
          #[("SYSTEMD_PAGER", some "cat")]
      IO.Process.output {
        cmd := "timeout"
        args := #["--", "120"] ++ argv
        cwd := cwd?.map System.FilePath.mk
        env := envClean
      }
  let procRes ← runExec.toBaseIO
  let durMs := (← IO.monoMsNow) - t0Ms
  match procRes with
  | .error e =>
    if useSecret then return .error ("exec_failed", "Umbrel secure transport failed")
    return .error ("exec_failed", s!"Failed to spawn privileged command on `{execHost}`: {e}")
  | .ok out =>
    if out.exitCode == 124 then
      discard <| appendPrivilegeAuditLog st lease.grantId missionId normTarget execHost s!"[timeout] {cmdText}" true s!"{nowEpochSec}"
      return .error ("exec_timeout", s!"Privileged command on `{execHost}` timed out after 120s")
    let unsafeOutput := stdin?.any fun line =>
      let secret := (line.dropEnd 1).toString
      out.stdout.contains secret || out.stderr.contains secret
    let stdoutSha := if unsafeOutput then "withheld" else bytesToHexLower (sha256Bytes out.stdout.toUTF8)
    discard <| appendPrivilegeAuditLog st lease.grantId missionId normTarget execHost cmdText true s!"{nowEpochSec}"
    let nowIso := formatEpochIso8601Utc nowEpochSec
    let doc ← readDataJsonObj dataRoot "privilege_access.json"
    let cmdAudits := (doc.fieldArr? "command_audit").getD #[]
    let auditId ← newUuidV4
    let cmdAuditEntry := JVal.obj #[
      ("id", .str auditId),
      ("at", .str nowIso),
      ("grant_id", .str lease.grantId),
      ("mission_id", if missionId.isEmpty then .null else .str missionId),
      ("target_host", .str normTarget),
      ("executing_host", .str execHost),
      ("scope", .str lease.scope),
      ("command", .str cmdText),
      ("exit_code", .int (Int.ofNat out.exitCode.toNat)),
      ("duration_ms", JVal.nat durMs),
      ("stdout_sha256", .str stdoutSha)
    ]
    let cappedCmdAudits := (#[cmdAuditEntry] ++ cmdAudits).extract 0 500
    discard <| writeDataJsonObj dataRoot "privilege_access.json" (doc.setField "command_audit" (.arr cappedCmdAudits))
    if unsafeOutput then
      return .error ("unsafe_output", "Umbrel command output withheld")
    return .ok (.obj #[
      ("allow_exec", .bool true),
      ("grant_id", .str lease.grantId),
      ("target_host", .str normTarget),
      ("executing_host", .str execHost),
      ("scope", .str lease.scope),
      ("command", .str cmdText),
      ("exit_code", .int (Int.ofNat out.exitCode.toNat)),
      ("duration_ms", JVal.nat durMs),
      ("stdout_sha256", .str stdoutSha),
      ("stdout", .str out.stdout),
      ("stderr", .str out.stderr),
      ("audit_entry_id", .str auditId)
    ])

/-! ## Asynchronous mission decisions -/

private def decisionPreferences (st : CoreStore) (owner : String) : IO JVal := do
  let rows ← execParamQuery st.askDb
    ("SELECT value_json FROM inbox_state WHERE user_id='default' AND entry_key='preferences' " ++
     "UNION ALL SELECT payload_json FROM user_inbox_state WHERE user_id=?1 AND entry_key='preferences';")
    #[owner]
  let mut prefs := JVal.obj #[]
  if let .ok rs := rows then
    for row in rs.toList.drop 1 do
      if let .ok j := parse ((row[0]?.getD "")) then
        for key in ["decisionAutoMode", "decisionTimeoutSeconds"] do
          if let some value := j.field? key then
            prefs := prefs.setField key value
  return prefs

private def decisionMode (prefs : JVal) : String :=
  if prefs.fieldStr? "decisionAutoMode" == some "afk" then "afk" else "focus"

private def decisionModeView (prefs : JVal) : JVal :=
  let mode := decisionMode prefs
  .obj #[("decisionAutoMode", .str mode), ("decisionTimeoutSeconds",
    if mode == "afk" then JVal.nat 0 else (prefs.field? "decisionTimeoutSeconds").getD (JVal.nat 300))]

private def maxDecisionEpoch : Nat := 9223372036854775807

private def setDecisionMode (st : CoreStore) (owner : String) (args : JVal) : IO (Except String JVal) := do
  let some mode := args.fieldStr? "decisionAutoMode" | return .error "invalid_decision_mode"
  if mode != "focus" && mode != "afk" then return .error "invalid_decision_mode"
  let timeout := if mode == "afk" then 0 else (args.fieldNat? "decisionTimeoutSeconds").getD 300
  if timeout > maxDecisionEpoch || (mode == "focus" &&
      (args.field? "decisionTimeoutSeconds").isSome && (args.fieldNat? "decisionTimeoutSeconds").isNone) then
    return .error "invalid_decision_timeout"
  let uid? := if owner.isEmpty then none else some owner
  let .ok body ← readInboxStateJson st uid? | return .error "decision_preferences_read_failed"
  let .ok state := parse body | return .error "decision_preferences_read_failed"
  let prefs := (state.field? "preferences").getD (.obj #[])
  let updated := (prefs.setField "decisionAutoMode" (.str mode)).setField "decisionTimeoutSeconds" (JVal.nat timeout)
  let client ← newUuidV4
  let (code, _) ← putInboxState st {
    key := "preferences", kind := "preferences", payload := renderCompact updated, stamp := 0,
    clientId := client, mutationSeq := 1,
    expected := ((state.fieldOrNull "_versions").fieldNat? "preferences").getD 0
  } uid?
  if code != 200 then return .error "decision_preferences_write_failed"
  return .ok (decisionModeView updated)

def requestUserDecision (st : CoreStore) (missionId owner : String) (generation : UInt64)
    (args : JVal) (now : UInt64) : IO (Except String JVal) := do
  let some question := args.fieldStr? "question" | return .error "invalid_decision_question"
  if question.trimAscii.isEmpty then return .error "invalid_decision_question"
  let some rawOptions := args.fieldArr? "options" | return .error "invalid_decision_options"
  let mut options : Array String := #[]
  for value in rawOptions do
    let some option := value.asStr? | return .error "invalid_decision_options"
    if option.trimAscii.isEmpty || options.contains option then
      return .error "invalid_decision_options"
    options := options.push option
  let some defaultChoice := args.fieldStr? "default_choice" | return .error "invalid_decision_default"
  if !options.contains defaultChoice then return .error "invalid_decision_default"
  let timeout := (args.fieldNat? "timeout_seconds").getD 300
  if timeout > maxDecisionEpoch || ((args.field? "timeout_seconds").isSome && (args.fieldNat? "timeout_seconds").isNone) then
    return .error "invalid_decision_timeout"
  if (args.field? "reversible").isSome && (args.fieldBool? "reversible").isNone then
    return .error "invalid_decision_reversible"
  let reversible := (args.fieldBool? "reversible").getD true
  let prefs ← decisionPreferences st owner
  let mode := decisionMode prefs
  let seconds := if mode == "afk" && reversible then 0 else (prefs.fieldNat? "decisionTimeoutSeconds").getD timeout
  let due := now.toNat + seconds
  if due > maxDecisionEpoch then return .error "invalid_decision_timeout"
  let id ← newUuidV4
  let nowIso := formatEpochIso8601Utc now
  let payload := JVal.obj #[
    ("id", .str id), ("kind", .str "decision"), ("mission_id", .str missionId),
    ("question", .str question), ("options", .arr rawOptions), ("default_choice", .str defaultChoice),
    ("reversible", .bool reversible), ("due_epoch", JVal.nat due), ("created_at", .str nowIso),
    ("auto_mode", .str mode), ("status", .str "pending")
  ]
  let .ok rows ← execParamQuery st.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,request_id,source,created_at,updated_at,decision_payload) " ++
     "SELECT ?1,id,run_generation,1,CAST(?2 AS INTEGER),'decision_pending','user_decision',?1,'user-decision',?3,?3,?4 FROM missions " ++
     "WHERE id=?5 AND owner_user_id=?6 AND run_generation=CAST(?7 AS INTEGER) " ++
     "AND placement_kind<>'client' AND authority_mode='writer' AND status IN ('active','pending','waiting_background','awaiting_user') " ++
     "AND NOT EXISTS (SELECT 1 FROM mission_continuations c WHERE c.mission_id=missions.id AND c.run_generation=missions.run_generation " ++
     "AND c.source='user-decision' AND c.phase IN (1,2)) RETURNING id;")
    #[id, toString due, nowIso, renderCompact payload, missionId, owner, toString generation]
    | return .error "decision_store_failed"
  if rows.size ≤ 1 then return .error "decision_mission_not_eligible"
  return .ok (.obj #[("id", .str id), ("status", .str "pending"),
    ("due_epoch", JVal.nat due), ("instruction", .str "Yield this turn. The mission will resume with the selected option.")])

private def pendingDecisionFence : String :=
  "c.phase=1 AND c.trigger_kind='decision_pending' AND c.run_generation=m.run_generation " ++
  "AND m.placement_kind<>'client' AND m.status NOT IN ('cancelled','failed','not_feasible','acknowledged','interrupted')"

private def decisionDigest (payload : String) (generation : String) : String :=
  bytesToHexLower (sha256Bytes (generation ++ ":" ++ payload).toUTF8)

private def listPendingDecisions (st : CoreStore) (owner : String) (operator : Bool) :
    IO (Except String (Array JVal)) := do
  let .ok rows ← execParamQuery st.missionsDb
    ("SELECT c.decision_payload,c.run_generation FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE " ++
     pendingDecisionFence ++ " AND (?2='1' OR (m.owner_user_id=?1 AND ?1<>'') OR " ++
     "EXISTS(SELECT 1 FROM mission_shares s WHERE s.mission_id=m.id AND s.user_id=?1 AND ?1<>'')) " ++
     "ORDER BY c.due_epoch,c.id;") #[owner, if operator then "1" else "0"]
    | return .error "decision_store_failed"
  return .ok <| (rows.extract 1 rows.size).filterMap fun row =>
    let payload := row[0]?.getD ""
    (parse payload).toOption.map fun j => j.setField "digest" (.str (decisionDigest payload (row[1]?.getD "")))

private def resolveDecisionSql : String :=
  "UPDATE mission_continuations SET trigger_kind=?2,due_epoch=CAST(?3 AS INTEGER),updated_at=?4," ++
  "decision_resolution=?5,prompt=?6 WHERE id=?1 AND phase=1 AND trigger_kind='decision_pending' RETURNING id;"

private def resolveDecisionUnlocked (st : CoreStore) (id trigger : String) (now : UInt64)
    (payload : JVal) (chosen reason : String) : IO (Except String Unit) := do
  let question := (payload.fieldStr? "question").getD ""
  let nowIso := formatEpochIso8601Utc now
  let result := JVal.obj #[("question", .str question), ("chosen", .str chosen),
    ("reason", .str reason), ("timestamp", .str nowIso)]
  let prompt := "The pending mission decision was resolved. Continue with this choice:\n" ++ renderCompact result
  let .ok rows ← execParamQueryUnlocked st.missionsDb resolveDecisionSql
    #[id, trigger, toString now, nowIso, renderCompact result, prompt] | return .error "decision_store_failed"
  if rows.size ≤ 1 then return .error "decision_not_pending"
  return .ok ()

private def answerDecision (st : CoreStore) (owner : String) (operator : Bool)
    (id : String) (args : JVal) (now : UInt64) : IO (Except String JVal) :=
  withImmediateTx st.missionsDb do
    let .ok rows ← execParamQueryUnlocked st.missionsDb
      ("SELECT c.decision_payload,c.run_generation,c.due_epoch FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE " ++
       pendingDecisionFence ++ " AND c.id=?1 AND (?3='1' OR (m.owner_user_id=?2 AND ?2<>''));")
      #[id, owner, if operator then "1" else "0"] | return .error "decision_store_failed"
    let some row := rows[1]? | return .error "decision_not_pending"
    let raw := row[0]?.getD ""
    let .ok payload := parse raw | return .error "decision_store_failed"
    if (args.field? "expected_digest").isSome &&
        args.fieldStr? "expected_digest" != some (decisionDigest raw (row[1]?.getD "")) then
      return .error "decision_digest_mismatch"
    let reversible := payload.fieldBool? "reversible" == some true
    if (args.field? "proceed_now").isSome && (args.fieldBool? "proceed_now").isNone then
      return .error "decision_choice_rejected"
    let proceed := args.fieldBool? "proceed_now" == some true
    if proceed && !reversible then return .error "decision_irreversible"
    let defaultChoice := (payload.fieldStr? "default_choice").getD ""
    let chosen := if proceed then defaultChoice else (args.fieldStr? "choice").getD ""
    let options := ((payload.fieldArr? "options").getD #[]).toList.filterMap JVal.asStr?
    match Orb.Spec.userDecisionOutcome reversible now.toNat ((row[2]?.bind String.toNat?).getD 0) options defaultChoice (.answer chosen) with
    | .answered choice =>
      if let .error err ← resolveDecisionUnlocked st id "decision_answer" now payload choice "human" then
        return .error err
      return .ok (.obj #[("ok", .bool true), ("id", .str id), ("chosen", .str choice)])
    | _ => return .error "decision_choice_rejected"

/-- Commit the default before attempting to claim a launch, including while the
    originating turn is still running. An explicit answer competes for the same row. -/
def resolveDueUserDecisions (st : CoreStore) (now : UInt64) : IO (Except String Unit) :=
  withImmediateTx st.missionsDb do
    let .ok rows ← execParamQueryUnlocked st.missionsDb
      ("SELECT c.id,c.decision_payload,c.due_epoch FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE " ++
       pendingDecisionFence ++ " AND json_extract(c.decision_payload,'$.reversible')=1 AND c.due_epoch<=CAST(?1 AS INTEGER) " ++
       "ORDER BY c.due_epoch,c.id LIMIT 256;") #[toString now] | return .error "decision_store_failed"
    for row in rows.toList.drop 1 do
      if let .ok payload := parse (row[1]?.getD "") then
        let defaultChoice := (payload.fieldStr? "default_choice").getD ""
        let reversible := payload.fieldBool? "reversible" == some true
        let due := (row[2]?.bind String.toNat?).getD 0
        if let .autonomous chosen := Orb.Spec.userDecisionOutcome reversible now.toNat due [] defaultChoice .tick then
          let reason := if payload.fieldStr? "auto_mode" == some "afk" then "afk" else "timeout"
          if let .error err ← resolveDecisionUnlocked st (row[0]?.getD "") "decision_timeout" now payload chosen reason then
            return .error err
    return .ok ()

/-! ## HTTP Route Dispatcher (`/api/approvals*`, `/api/secrets*`, `/api/bitwarden*`, `/api/mission-access*`, `/api/privilege-access*`) -/

set_option maxHeartbeats 800000 in
def dispatchSecretAndApprovalRoutes?
    (st : CoreStore)
    (workingDir dataRoot : String)
    (bunkerRef? : Option (IO.Ref UInt8))
    (isAdmin : Bool)
    (method _rawTarget cleanPath : String)
    (bodyBytes : ByteArray)
    (nowEpochSec : UInt64)
    (approvalHeader : String := "")
    (onMissionEvent? : Option (String → String → String → IO Unit) := none)
    (decisionOwner : String := "") (decisionOperator : Bool := false) : IO (Option (Nat × String × String)) := do
  -- Returns `Option (statusCode × contentType × bodyString)`
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let okJson (code : Nat) (s : String) : Option (Nat × String × String) :=
    some (code, "application/json", s)

  let secretDetailId := match cleanPath.splitOn "/" with
    | ["", "api", "bitwarden", "secrets", id, "reveal"] => if method == "GET" then some id else none
    | ["", "api", "bitwarden", "secrets", id] => if method == "PUT" then some id else none
    | _ => none
  let needsSignature := secretDetailId.isSome || method == "POST" &&
    (cleanPath == "/api/approvals/approve-all" ||
      (cleanPath.startsWith "/api/privilege-access/" &&
        (cleanPath.endsWith "/approve" || cleanPath.endsWith "/bunker" ||
          cleanPath.endsWith "/unbunker")) ||
      (cleanPath.startsWith "/api/mission-access/" && cleanPath.endsWith "/approve") ||
      (cleanPath.startsWith "/api/bitwarden/requests/" && cleanPath.endsWith "/approve")) ||
    (method == "DELETE" && cleanPath.startsWith "/api/approvals/devices/") ||
    (method == "PUT" && (cleanPath == "/api/approvals/mode" || cleanPath == "/api/approvals/decision-mode"))
  if needsSignature then
    if !isAdmin then return okJson 403 "{\"error\":\"admin_required\"}"
    let [nonce, deviceId, signature] := approvalHeader.splitOn "."
      | return okJson 403 "{\"error\":\"device_approval_required\"}"
    let devDoc ← readDataJsonObj dataRoot "approval_devices.json"
    let some device := ((devDoc.fieldArr? "devices").getD #[]).find?
        (fun d => d.fieldStr? "id" == some deviceId)
      | return okJson 403 "{\"error\":\"approval_device_unknown\"}"
    match ← OrbCore.ApprovalSignature.consume st nonce
        ((device.fieldStr? "public_key").getD "") signature method _rawTarget bodyBytes nowEpochSec with
    | .error err => return okJson 403 (renderCompact (.obj #[("error", .str err)]))
    | .ok () => pure ()

  if cleanPath == "/api/approvals/decision-mode" then
    if decisionOwner.isEmpty && !decisionOperator then
      return okJson 403 "{\"error\":\"decision_access_required\"}"
    if method == "GET" then
      return okJson 200 (renderCompact (decisionModeView (← decisionPreferences st decisionOwner)))
    if method == "PUT" then
      let .ok args := parseBytes bodyBytes | return okJson 400 "{\"error\":\"invalid_json\"}"
      match ← setDecisionMode st decisionOwner args with
      | .ok result => return okJson 200 (renderCompact result)
      | .error err =>
        let code := if err == "decision_preferences_write_failed" then 409 else 400
        return okJson code (renderCompact (.obj #[("error", .str err)]))

  if method == "POST" then
    if let ["", "api", "approvals", "decisions", id, "answer"] := cleanPath.splitOn "/" then
      let .ok args := parseBytes bodyBytes | return okJson 400 "{\"error\":\"invalid_json\"}"
      match ← answerDecision st decisionOwner decisionOperator id args nowEpochSec with
      | .ok result => return okJson 200 (renderCompact result)
      | .error err =>
        let code := if err == "decision_store_failed" then 500 else 409
        return okJson code (renderCompact (.obj #[("error", .str err)]))

  if method == "GET" && cleanPath == "/api/approvals/queue" && !isAdmin then
    if decisionOwner.isEmpty then return okJson 403 "{\"error\":\"decision_access_required\"}"
    let .ok decisions ← listPendingDecisions st decisionOwner false
      | return okJson 500 "{\"error\":\"decision_store_failed\"}"
    return okJson 200 (renderCompact (.obj #[("items", .arr decisions),
      ("preferences", decisionModeView (← decisionPreferences st decisionOwner))]))

  -- 1. `/api/approvals/*`
  if cleanPath == "/api/approvals" || cleanPath.startsWith "/api/approvals/" then
    if !isAdmin then
      return okJson 403 "{\"error\":\"admin_required\"}"
    let devDoc ← readDataJsonObj dataRoot "approval_devices.json"
    let devices := (devDoc.fieldArr? "devices").getD #[]
    let mode := (devDoc.fieldStr? "mode").getD "biometric"
    if method == "GET" && cleanPath == "/api/approvals/devices" then
      return okJson 200 (renderCompact (.obj #[("devices", .arr devices), ("mode", .str mode)]))
    if method == "POST" && cleanPath == "/api/approvals/devices" then
      let .ok jv := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_json\"}"
      let did ← match jv.fieldStr? "id" with | some s => pure s | none => newUuidV4
      let name := (jv.fieldStr? "name").getD "Approval Device"
      let pubKey := (jv.fieldStr? "public_key").getD ""
      let enrollmentCode := (jv.fieldStr? "enrollment_code").getD "" |>.trimAscii.toString
      let enrollmentPath := System.FilePath.mk s!"{dataRoot}/approval_enrollment_code"
      let storedCode := match ← try some <$> IO.FS.readFile enrollmentPath catch _ => pure none with
        | some code => code.trimAscii.toString
        | none => ""
      if storedCode.isEmpty || enrollmentCode.isEmpty || storedCode != enrollmentCode then
        return okJson 403 "{\"error\":\"approval_enrollment_required\"}"
      discard <| IO.FS.removeFile enrollmentPath
      if pubKey.isEmpty then return okJson 400 "{\"error\":\"public_key_required\"}"
      let entry := JVal.obj #[
        ("id", .str did), ("name", .str name), ("public_key", .str pubKey), ("created_at", .str nowIso)
      ]
      let nextDevs := (devices.filter (fun d => (d.fieldStr? "id").getD "" != did)).push entry
      discard <| writeDataJsonObj dataRoot "approval_devices.json" (devDoc.setField "devices" (.arr nextDevs))
      return okJson 201 (renderCompact entry)
    if method == "DELETE" && cleanPath.startsWith "/api/approvals/devices/" then
      let did := (cleanPath.drop 23).toString
      let nextDevs := devices.filter (fun d => (d.fieldStr? "id").getD "" != did)
      discard <| writeDataJsonObj dataRoot "approval_devices.json" (devDoc.setField "devices" (.arr nextDevs))
      return okJson 200 "{\"ok\":true}"
    if method == "POST" && cleanPath == "/api/approvals/challenge" then
      let nonce ← newUuidV4
      let jv := (OrbBin.Json.parseBytes bodyBytes).toOption.getD (.obj #[])
      let cMethod := (jv.fieldStr? "method").getD "POST"
      let cPath := (jv.fieldStr? "path").getD ""
      let rawSummary := ((jv.fieldStr? "summary").getD "Approve").replace "\n" " " |>.trimAscii.toString
      let cSummary := if rawSummary.isEmpty then "Approve" else rawSummary
      let cBodyHash :=
        match jv.fieldStr? "body_sha256" with
        | some h => h
        | none => bytesToHexLower (sha256Bytes ((jv.fieldStr? "body").getD "").toUTF8)
      let expAt := nowEpochSec + 120
      let payloadStr := s!"paloma-approval-v1\n{nonce}\n{cMethod} {cPath}\n{cBodyHash}\n{expAt}\n{cSummary}"
      let .ok () ← OrbCore.ApprovalSignature.issue st nonce cMethod cPath cBodyHash payloadStr expAt
        | return okJson 500 "{\"error\":\"approval_store_failed\"}"
      return okJson 200 (renderCompact (.obj #[
        ("challenge", .str nonce),
        ("challenge_id", .str nonce),
        ("payload", .str payloadStr),
        ("expires_at", JVal.uint64 expAt)
      ]))
    if method == "GET" && cleanPath == "/api/approvals/mode" then
      return okJson 200 (renderCompact (.obj #[("mode", .str mode)]))
    if method == "PUT" && cleanPath == "/api/approvals/mode" then
      let jv := (OrbBin.Json.parseBytes bodyBytes).toOption.getD (.obj #[])
      let nextMode := (jv.fieldStr? "mode").getD mode
      discard <| writeDataJsonObj dataRoot "approval_devices.json" (devDoc.setField "mode" (.str nextMode))
      return okJson 200 (renderCompact (.obj #[("mode", .str nextMode)]))
    if method == "GET" && cleanPath == "/api/approvals/queue" then
      let broker ← readDataJsonObj dataRoot "secret_broker.json"
      let mAcc ← readDataJsonObj dataRoot "mission_access.json"
      let pSummary ← mcpListPrivilegedAccess st dataRoot "" nowEpochSec
      let secPendingRaw := ((broker.fieldArr? "requests").getD #[]).filter (fun r =>
        secretRequestIsLive r nowEpochSec)
      let maPendingRaw := ((mAcc.fieldArr? "requests").getD #[]).filter (fun r =>
        ((r.fieldStr? "state").orElse (fun _ => r.fieldStr? "status") |>.getD "") == "pending")
      let fullPending ← if hidesFullAccess _rawTarget then pure #[] else pendingFullAccess st
      let paPendingNorm := ((pSummary.fieldArr? "requests").getD #[]).filter (fun r =>
        (r.fieldStr? "state").getD "" == "pending")
      let secItems := secPendingRaw.map buildSecretApprovalItem
      let maItems := (maPendingRaw ++ fullPending).map (fun r => buildMissionAccessApprovalItem r nowIso)
      let paItems := paPendingNorm.map buildPrivilegeApprovalItem
      let .ok decisionItems ← listPendingDecisions st decisionOwner decisionOperator
        | return okJson 500 "{\"error\":\"decision_store_failed\"}"
      let items := paItems ++ secItems ++ maItems ++ decisionItems
      return okJson 200 (renderCompact (.obj #[
        ("items", .arr items),
        ("preferences", decisionModeView (← decisionPreferences st decisionOwner)),
        ("mode", .str mode)
      ]))
    if method == "POST" && cleanPath == "/api/approvals/approve-all" then
      let .ok jv := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_json\"}"
      let batchItems := (jv.fieldArr? "items").getD #[]
      let confirmCrit := (jv.fieldBool? "confirm_critical").getD false
      if batchItems.size > 20 then
        return okJson 400 "{\"error\":\"batch_too_large\"}"
      -- Validate every item in the batch before mutating (`orb_verify_approval` atomic batch rule)
      let broker ← readDataJsonObj dataRoot "secret_broker.json"
      let mAcc ← readDataJsonObj dataRoot "mission_access.json"
      let pSummary ← mcpListPrivilegedAccess st dataRoot "" nowEpochSec
      let secPending := ((broker.fieldArr? "requests").getD #[]).filter (fun r =>
        secretRequestIsLive r nowEpochSec) |>.map buildSecretApprovalItem
      let maPending := ((mAcc.fieldArr? "requests").getD #[]).filter (fun r =>
        ((r.fieldStr? "state").orElse (fun _ => r.fieldStr? "status") |>.getD "") == "pending") |>.map (fun r => buildMissionAccessApprovalItem r nowIso)
      let paPending := ((pSummary.fieldArr? "requests").getD #[]).filter (fun r =>
        (r.fieldStr? "state").getD "" == "pending") |>.map buildPrivilegeApprovalItem
      let fullPending := (← pendingFullAccess st).map (buildMissionAccessApprovalItem · nowIso)
      let allLive := paPending ++ secPending ++ maPending ++ fullPending
      for bi in batchItems do
        let bKind := (bi.fieldStr? "kind").getD ""
        let bId := (bi.fieldStr? "id").getD ""
        let bDigest := (bi.fieldStr? "digest").getD ""
        let some liveItem := allLive.find? (fun x => (x.fieldStr? "kind").getD "" == bKind && (x.fieldStr? "id").getD "" == bId)
          | return okJson 409 s!"\{\"error\":\"approval_not_pending\",\"id\":{jsonEscape bId}}"
        let liveDigest := (liveItem.fieldStr? "digest").getD ""
        if bDigest != liveDigest && (!bDigest.isEmpty || liveItem.fieldStr? "tier" == some "full_access") then
          return okJson 409 s!"\{\"error\":\"approval_digest_mismatch\",\"id\":{jsonEscape bId}}"
        let liveRisk := (liveItem.fieldStr? "risk").getD "routine"
        if liveRisk == "critical" && !confirmCrit then
          return okJson 400 s!"\{\"error\":\"critical_confirmation_required\",\"id\":{jsonEscape bId}}"
        if bKind == "secret" && (liveItem.fieldStr? "tier").getD "read" != "read" then
          return okJson 409 s!"\{\"error\":\"unsupported_secret_tier\",\"id\":{jsonEscape bId},\"message\":\"Only read secret requests can be approved; write/delete/move mutations remain unsupported.\"}"
      let liveItemTier (id : String) := ((allLive.find? (·.fieldStr? "id" == some id)).bind (·.fieldStr? "tier")).getD ""
      let mut approvedCnt : Nat := 0
      for bi in batchItems do
        let bKind := (bi.fieldStr? "kind").getD ""
        let bId := (bi.fieldStr? "id").getD ""
        if bKind == "privilege" then
          if let .ok _ ← approveSinglePrivilegeRequest st dataRoot bId none none nowEpochSec nowIso onMissionEvent? then
            approvedCnt := approvedCnt + 1
        else if bKind == "secret" then
          let curBroker ← readDataJsonObj dataRoot "secret_broker.json"
          let curReqs := (curBroker.fieldArr? "requests").getD #[]
          if let some targetReq := curReqs.find? (fun r => (r.fieldStr? "id").getD "" == bId) then
            let curGrants := (curBroker.fieldArr? "grants").getD #[]
            let gid ← newUuidV4
            let newGrant := JVal.obj #[
              ("id", .str gid),
              ("request_id", .str bId),
              ("requester_subject", targetReq.fieldOrNull "requester_subject"),
              ("mission_id", targetReq.fieldOrNull "mission_id"),
              ("project", targetReq.fieldOrNull "project"),
              ("bitwarden_project", targetReq.fieldOrNull "bitwarden_project"),
              ("secret_name", targetReq.fieldOrNull "secret_name"),
              ("created_at", .str nowIso),
              ("expires_at_epoch", JVal.uint64 (nowEpochSec + 86400))
            ]
            let nextReqs := curReqs.map fun r =>
              if (r.fieldStr? "id").getD "" == bId then
                r.removeField "encrypted_value"
                  |>.setField "status" (.str "approved")
                  |>.setField "decided_at" (.str nowIso)
                  |>.setField "grant_id" (.str gid)
              else r
            discard <| writeDataJsonObj dataRoot "secret_broker.json"
              ((curBroker.setField "requests" (.arr nextReqs)).setField "grants" (.arr (curGrants.push newGrant)))
            notifySecretApprovalDecision st targetReq "approved" nowEpochSec nowIso onMissionEvent?
            approvedCnt := approvedCnt + 1
        else if bKind == "mission_access" then
          let curDoc ← readDataJsonObj dataRoot "mission_access.json"
          let curReqs := (curDoc.fieldArr? "requests").getD #[]
          let curGrants := (curDoc.fieldArr? "grants").getD #[]
          if (liveItemTier bId) == "full_access" then
            if let .ok _ ← decideFullAccess st bId true nowEpochSec then approvedCnt := approvedCnt + 1
          else if let some r := curReqs.find? (fun x => (x.fieldStr? "id").getD "" == bId) then
            let ttlH := (r.fieldNat? "ttl_hours").getD 24
            let expEp := nowEpochSec + (ttlH * 3600).toUInt64
            let expIso := formatEpochIso8601Utc expEp
            let gid ← newUuidV4
            let grant := JVal.obj #[
              ("id", .str gid),
              ("request_id", .str bId),
              ("requester_subject", r.fieldOrNull "requester_subject"),
              ("requester_mission_id", r.fieldOrNull "requester_mission_id"),
              ("target_mission_id", r.fieldOrNull "target_mission_id"),
              ("scope", .str ((r.fieldStr? "scope").getD "read")),
              ("created_at", .str nowIso),
              ("expires_at", .str expIso),
              ("expires_at_epoch", JVal.uint64 expEp)
            ]
            let nextReqs := curReqs.map fun x =>
              if (x.fieldStr? "id").getD "" == bId then
                x
                  |>.setField "state" (.str "approved")
                  |>.setField "status" (.str "approved")
                  |>.setField "decided_at" (.str nowIso)
                  |>.setField "expires_at" (.str expIso)
                  |>.setField "grant_id" (.str gid)
              else x
            discard <| writeDataJsonObj dataRoot "mission_access.json"
              ((curDoc.setField "requests" (.arr nextReqs)).setField "grants" (.arr (curGrants.push grant)))
            approvedCnt := approvedCnt + 1
      return okJson 200 (renderCompact (.obj #[("ok", .bool true), ("approved", JVal.nat approvedCnt)]))
    if method == "GET" && cleanPath == "/api/approvals/stream" then
      return some (200, "text/event-stream", formatSseFrame "snapshot" "{\"items\":[]}" (some 1))

  -- 2. `/api/bitwarden/*`
  if cleanPath == "/api/bitwarden" || cleanPath.startsWith "/api/bitwarden/" then
    if !isAdmin then
      return okJson 403 "{\"error\":\"admin_required\"}"
    if let some rawId := secretDetailId then
      let some id := parseUuidCanonical? rawId
        | return okJson 400 "{\"error\":\"invalid_secret_id\"}"
      let some token ← resolveBwsToken? workingDir dataRoot
        | return okJson 409 "{\"error\":\"bitwarden_not_configured\"}"
      if method == "GET" then
        match ← runBwsJson token #["secret", "get", id] with
        | .ok detail => return okJson 200 (renderCompact detail)
        | .error _ => return okJson 502 "{\"error\":\"bitwarden_reveal_failed\"}"
      let .ok (.obj fields) := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_secret_update\"}"
      if fields.isEmpty then return okJson 400 "{\"error\":\"empty_secret_update\"}"
      for (name, value) in fields do
        if name == "project_id" && value == .null then continue
        let some v := value.asStr? | return okJson 400 "{\"error\":\"invalid_secret_update\"}"
        unless ["key", "value", "note", "project_id"].contains name do
          return okJson 400 "{\"error\":\"invalid_secret_update\"}"
        if (name == "key" && v.trimAscii.isEmpty) ||
            (name == "project_id" && (parseUuidCanonical? v).isNone) then
          return okJson 400 "{\"error\":\"invalid_secret_update\"}"
      match ← editBitwardenSecret token id dataRoot (.obj fields) with
      | .ok detail => return okJson 200 (renderCompact detail)
      | .error _ => return okJson 502 "{\"error\":\"bitwarden_edit_failed\"}"
    if method == "GET" && cleanPath == "/api/bitwarden/status" then
      let tok? ← resolveBwsToken? workingDir dataRoot
      let ver? ← bwsVersion?
      let bwObj := ((← readSettingsJson dataRoot).field? "bitwarden").getD (.obj #[])
      return okJson 200 (renderCompact (.obj #[
        ("configured", .bool tok?.isSome),
        ("connected", .bool tok?.isSome),
        ("bws_installed", .bool ver?.isSome),
        ("bws_version", match ver? with | some v => .str v | none => .null),
        ("token_source", if tok?.isSome then .str "settings" else .null),
        ("token_hint", .null),
        ("server_url", (bwObj.field? "server_url").getD .null),
        ("default_project_id", .str ((bwObj.fieldStr? "default_project_id").getD "")),
        ("project_bindings", (bwObj.field? "project_bindings").getD (.obj #[]))
      ]))
    if method == "POST" && cleanPath.startsWith "/api/bitwarden/projects/" && cleanPath.endsWith "/secrets" then
      let rawId := ((cleanPath.drop 24).dropEnd 8).toString
      let some projectId := percentDecodeStrict rawId
        | return okJson 400 "{\"error\":\"invalid_project\"}"
      if projectId.trimAscii.isEmpty then
        return okJson 400 "{\"error\":\"project_required\",\"message\":\"Choose a Bitwarden project for the new secret.\"}"
      let .ok jv := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_json\"}"
      let key := ((jv.fieldStr? "key").getD "").trimAscii.toString
      let value := (jv.fieldStr? "value").getD ""
      if key.isEmpty then
        return okJson 400 "{\"error\":\"missing_key\"}"
      let some tok ← resolveBwsToken? workingDir dataRoot
        | return okJson 409 "{\"error\":\"bitwarden_not_configured\"}"
      let note := ((jv.fieldStr? "note").getD "").trimAscii.toString
      let args := #["secret", "create", key, value, projectId] ++ (if note.isEmpty then #[] else #["--note", note])
      match ← runBwsJson tok args with
      | .ok created => return okJson 201 (renderCompact (created.removeField "value"))
      | .error e => return okJson 502 (renderCompact (.obj #[("error", .str "bws_create_failed"), ("message", .str e)]))
    if method == "PUT" && cleanPath == "/api/bitwarden/config" then
      let .ok jv := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_json\"}"
      let rawTok := ((jv.fieldStr? "access_token").getD "").trimAscii.toString
      if rawTok.isEmpty then
        return okJson 400 "{\"error\":\"missing_access_token\"}"
      let .ok k32 ← loadOrCreatePrivateKeyBytes workingDir dataRoot
        | return okJson 500 "{\"error\":\"private_key_unavailable\"}"
      let .ok enc ← encryptEnvValue k32 rawTok
        | return okJson 500 "{\"error\":\"encrypt_failed\"}"
      let settings ← readSettingsJson dataRoot
      let bwObj := (((settings.field? "bitwarden").getD (.obj #[])).removeField "access_token").setField
        "encrypted_access_token" (.str enc)
      if let .error e ← writeSettingsJson dataRoot (settings.setField "bitwarden" bwObj) (some settings) then
        return okJson (OrbCore.SettingsFile.errorStatus e) s!"\{\"error\":{jsonEscape e}}"
      return okJson 200 "{\"ok\":true,\"configured\":true}"
    if method == "DELETE" && cleanPath == "/api/bitwarden/config" then
      -- Disconnecting removes the token only; default project access stays for the next token.
      let settings ← readSettingsJson dataRoot
      let bwObj := (((settings.field? "bitwarden").getD (.obj #[])).removeField "access_token").removeField
        "encrypted_access_token"
      if let .error e ← writeSettingsJson dataRoot ((settings.setField "bitwarden" bwObj).removeField "bws_access_token") (some settings) then
        return okJson (OrbCore.SettingsFile.errorStatus e) s!"\{\"error\":{jsonEscape e}}"
      return okJson 200 "{\"ok\":true,\"configured\":false}"
    if method == "GET" && cleanPath == "/api/bitwarden/projects" then
      match ← listBitwardenProjectsAndSecrets workingDir dataRoot with
      | .ok (projs, _) => return okJson 200 (renderCompact (.obj #[("projects", .arr projs)]))
      | .error e => return okJson 200 (renderCompact (.obj #[("projects", .arr #[]), ("error", .str e)]))
    if method == "GET" && cleanPath == "/api/bitwarden/secrets" then
      match ← listBitwardenProjectsAndSecrets workingDir dataRoot with
      | .ok (_, secs) => return okJson 200 (renderCompact (.obj #[("secrets", .arr secs)]))
      | .error e => return okJson 200 (renderCompact (.obj #[("secrets", .arr #[]), ("error", .str e)]))
    if method == "GET" && cleanPath == "/api/bitwarden/broker" then
      let broker ← readDataJsonObj dataRoot "secret_broker.json"
      let safeReqs := ((broker.fieldArr? "requests").getD #[]).map fun r =>
        let safe := (r.removeField "encrypted_value").removeField "value"
        match secretRequestStatusAt r nowEpochSec with
        | some status => safe.setField "status" (.str status)
        | none => safe
      let safeBroker := broker.setField "requests" (.arr safeReqs)
      return okJson 200 (renderCompact safeBroker)
    if method == "POST" && cleanPath.startsWith "/api/bitwarden/requests/" && cleanPath.endsWith "/approve" then
      let reqId := ((cleanPath.drop 24).dropEnd 8).toString
      let broker ← readDataJsonObj dataRoot "secret_broker.json"
      let reqs := (broker.fieldArr? "requests").getD #[]
      let some targetReq := reqs.find? (fun r => (r.fieldStr? "id").getD "" == reqId)
        | return okJson 404 "{\"error\":\"request_not_found\"}"
      if secretRequestStatusAt targetReq nowEpochSec == some "expired" then
        return okJson 409 "{\"error\":\"approval_not_pending\"}"
      if normalizeSecretTier ((targetReq.fieldStr? "kind").getD "read") != "read" then
        return okJson 409 "{\"error\":\"unsupported\",\"message\":\"Only read secret requests can be approved; the intended write/delete/move effect is not supported.\"}"
      let grants := (broker.fieldArr? "grants").getD #[]
      let gid ← newUuidV4
      let newGrant := JVal.obj #[
        ("id", .str gid),
        ("request_id", .str reqId),
        ("requester_subject", targetReq.fieldOrNull "requester_subject"),
        ("mission_id", targetReq.fieldOrNull "mission_id"),
        ("project", targetReq.fieldOrNull "project"),
        ("bitwarden_project", targetReq.fieldOrNull "bitwarden_project"),
        ("secret_name", targetReq.fieldOrNull "secret_name"),
        ("created_at", .str nowIso),
        ("expires_at_epoch", JVal.uint64 (nowEpochSec + 86400))
      ]
      let nextReqs := reqs.map fun r =>
        if (r.fieldStr? "id").getD "" == reqId then
          r.removeField "encrypted_value"
            |>.setField "status" (.str "approved")
            |>.setField "decided_at" (.str nowIso)
            |>.setField "grant_id" (.str gid)
        else r
      let nextBroker := (broker.setField "requests" (.arr nextReqs)).setField "grants" (.arr (grants.push newGrant))
      discard <| writeDataJsonObj dataRoot "secret_broker.json" nextBroker
      notifySecretApprovalDecision st targetReq "approved" nowEpochSec nowIso onMissionEvent?
      return okJson 200 (renderCompact (.obj #[("ok", .bool true), ("grant", newGrant)]))
    if method == "POST" && cleanPath.startsWith "/api/bitwarden/requests/" && cleanPath.endsWith "/reject" then
      let reqId := ((cleanPath.drop 24).dropEnd 7).toString
      let broker ← readDataJsonObj dataRoot "secret_broker.json"
      let reqs := (broker.fieldArr? "requests").getD #[]
      let targetReq? := reqs.find? (fun r => (r.fieldStr? "id").getD "" == reqId)
      let nextReqs := reqs.map fun r =>
        if (r.fieldStr? "id").getD "" == reqId then
          ((r.removeField "encrypted_value").setField "status" (.str "rejected")).setField "decided_at" (.str nowIso)
        else r
      discard <| writeDataJsonObj dataRoot "secret_broker.json" (broker.setField "requests" (.arr nextReqs))
      if let some targetReq := targetReq? then
        notifySecretApprovalDecision st targetReq "rejected" nowEpochSec nowIso onMissionEvent?
      return okJson 200 "{\"ok\":true}"
    if method == "DELETE" && (cleanPath.startsWith "/api/bitwarden/grants/" ||
        cleanPath.startsWith "/api/bitwarden/requests/") then
      let isRequest := cleanPath.startsWith "/api/bitwarden/requests/"
      let rawId := if isRequest then (cleanPath.drop 24).toString else (cleanPath.drop 22).toString
      let id := if rawId.startsWith "grants/" then (rawId.drop 7).toString else rawId
      let broker ← readDataJsonObj dataRoot "secret_broker.json"
      let reqs := (broker.fieldArr? "requests").getD #[]
      let grants := (broker.fieldArr? "grants").getD #[]
      let linkedGid :=
        match reqs.find? (fun r => (r.fieldStr? "id").getD "" == id) with
        | some r => (r.fieldStr? "grant_id").getD ""
        | none => ""
      let nextGrants := grants.map fun g =>
        let gid := (g.fieldStr? "id").getD ""
        let greq := (g.fieldStr? "request_id").getD ""
        if gid == id || (!linkedGid.isEmpty && gid == linkedGid) || (isRequest && greq == id) then
          g.setField "revoked_at" (.str nowIso)
        else g
      let nextReqs := reqs.map fun r =>
        let rid := (r.fieldStr? "id").getD ""
        let rgid := (r.fieldStr? "grant_id").getD ""
        if rid == id || (!isRequest && (rgid == id || (!linkedGid.isEmpty && rgid == linkedGid))) then
          r.setField "status" (.str "revoked") |>.setField "revoked_at" (.str nowIso)
        else r
      discard <| writeDataJsonObj dataRoot "secret_broker.json"
        ((broker.setField "grants" (.arr nextGrants)).setField "requests" (.arr nextReqs))
      return okJson 200 "{\"ok\":true}"
    if method == "PUT" && cleanPath.startsWith "/api/bitwarden/default-access/" then
      let rawSlug := (cleanPath.drop 30).toString
      let some slug := percentDecodeStrict rawSlug
        | return okJson 400 "{\"error\":\"invalid_project\"}"
      let .ok jv := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_json\"}"
      let bwProjs := ((jv.fieldArr? "bitwarden_projects").orElse (fun _ => jv.fieldArr? "projects")).getD #[]
      let settings ← readSettingsJson dataRoot
      let bwObj := (settings.field? "bitwarden").getD (.obj #[])
      let da := ((bwObj.field? "default_access").getD (.obj #[])).setField slug (.arr bwProjs)
      if let .error e ← writeSettingsJson dataRoot (settings.setField "bitwarden" (bwObj.setField "default_access" da)) (some settings) then
        return okJson (OrbCore.SettingsFile.errorStatus e) s!"\{\"error\":{jsonEscape e}}"
      return okJson 200 (renderCompact (.obj #[("ok", .bool true), ("project", .str slug), ("bitwarden_projects", .arr bwProjs)]))

  -- 3. Legacy `/api/secrets*`
  if cleanPath == "/api/secrets" || cleanPath.startsWith "/api/secrets/" then
    if !isAdmin then
      return okJson 403 "{\"error\":\"admin_required\"}"
    let secDoc ← readDataJsonObj dataRoot "secrets.json"
    let items := (secDoc.fieldArr? "secrets").getD ((secDoc.fieldArr? "items").getD #[])
    let redact (s : JVal) : JVal := ((s.removeField "value").removeField "encrypted_value").setField "has_value" (.bool true)
    if method == "GET" && cleanPath == "/api/secrets/status" then
      let hasKey := (← loadPrivateKeyBytes? workingDir dataRoot).isSome
      return okJson 200 (renderCompact (.obj #[
        ("initialized", .bool hasKey),
        ("supported", .bool false),
        ("unlocked", .bool false),
        ("message", .str "Legacy passphrase lock/unlock is retired; use Bitwarden secrets.")
      ]))
    if method == "GET" && cleanPath == "/api/secrets/categories" then
      return okJson 200 "{\"categories\":[\"api_key\",\"oauth\",\"ssh\",\"other\"]}"
    if method == "GET" && cleanPath == "/api/secrets/registry" then
      return okJson 200 (renderCompact (.obj #[("secrets", .arr (items.map redact))]))
    if method == "GET" && cleanPath == "/api/secrets" then
      return okJson 200 (renderCompact (.arr (items.map redact)))
    if method == "POST" && (cleanPath == "/api/secrets/initialize" || cleanPath == "/api/secrets/unlock" || cleanPath == "/api/secrets/lock") then
      let action := cleanPath.drop 13 |>.toString
      return okJson 501 (renderCompact (.obj #[
        ("ok", .bool false),
        ("error", .str "unsupported"),
        ("action", .str action),
        ("message", .str "Legacy passphrase lock/unlock is retired; use Bitwarden secrets.")
      ]))

  -- 4. `/api/mission-access*`
  if cleanPath == "/api/mission-access" || cleanPath.startsWith "/api/mission-access/" then
    if !isAdmin then
      return okJson 403 "{\"error\":\"admin_required\"}"
    let doc ← readDataJsonObj dataRoot "mission_access.json"
    let reqs := (doc.fieldArr? "requests").getD #[]
    let grants := (doc.fieldArr? "grants").getD #[]
    let audit := (doc.fieldArr? "audit").getD #[]
    if method == "GET" && cleanPath == "/api/mission-access" then
      let full ← if hidesFullAccess _rawTarget then pure #[] else fullAccessRequests st
      let audit := if full.isEmpty then audit else
        (audit ++ fullAccessAudit full).qsort (fun x y => decide ((y.fieldStr? "at").getD "" < (x.fieldStr? "at").getD ""))
      let normReqs := ((reqs ++ full).map (fun r => normalizeMissionAccessRequestJVal r nowIso)).reverse
      return okJson 200 (renderCompact (.obj #[
        ("requests", .arr normReqs),
        ("grants", .arr grants),
        ("audit", .arr audit)
      ]))
    if method == "POST" && cleanPath.startsWith "/api/mission-access/" && cleanPath.endsWith "/approve" then
      let rawMid := ((cleanPath.drop 20).dropEnd 8).toString
      let reqId := if rawMid.startsWith "requests/" then (rawMid.drop 9).toString else rawMid
      let bodyJv := (OrbBin.Json.parseBytes bodyBytes).toOption.getD (.obj #[])
      if let some shown := (← fullAccessRequests st reqId)[0]? then
        -- The signed body must carry the digest of what was shown, as on the batch route.
        if bodyJv.fieldStr? "digest" != (buildMissionAccessApprovalItem shown nowIso).fieldStr? "digest" then
          return okJson 409 "{\"error\":\"approval_digest_mismatch\"}"
        match ← decideFullAccess st reqId true nowEpochSec with
        | .ok v => return okJson 200 (renderCompact (v.setField "ok" (.bool true)))
        | .error (code, body) => return okJson code body
      let some r := reqs.find? (fun x => (x.fieldStr? "id").getD "" == reqId)
        | return okJson 404 "{\"error\":\"request_not_found\"}"
      let ttlH := (bodyJv.fieldNat? "ttl_hours").getD ((r.fieldNat? "ttl_hours").getD 24)
      let expEp := nowEpochSec + (ttlH * 3600).toUInt64
      let expIso := formatEpochIso8601Utc expEp
      let gid ← newUuidV4
      let grant := JVal.obj #[
        ("id", .str gid),
        ("request_id", .str reqId),
        ("requester_subject", r.fieldOrNull "requester_subject"),
        ("requester_mission_id", r.fieldOrNull "requester_mission_id"),
        ("target_mission_id", r.fieldOrNull "target_mission_id"),
        ("scope", .str ((r.fieldStr? "scope").getD "read")),
        ("created_at", .str nowIso),
        ("expires_at", .str expIso),
        ("expires_at_epoch", JVal.uint64 expEp)
      ]
      let mut approvedReq : JVal := .obj #[]
      let mut nextReqs : Array JVal := #[]
      for x in reqs do
        if (x.fieldStr? "id").getD "" == reqId then
          let upd := x
            |>.setField "state" (.str "approved")
            |>.setField "status" (.str "approved")
            |>.setField "ttl_hours" (JVal.nat ttlH)
            |>.setField "decided_at" (.str nowIso)
            |>.setField "expires_at" (.str expIso)
            |>.setField "grant_id" (.str gid)
          approvedReq := upd
          nextReqs := nextReqs.push upd
        else nextReqs := nextReqs.push x
      discard <| writeDataJsonObj dataRoot "mission_access.json"
        ((doc.setField "requests" (.arr nextReqs)).setField "grants" (.arr (grants.push grant)))
      return okJson 200 (renderCompact ((approvedReq.setField "ok" (.bool true)).setField "grant" grant))
    if method == "POST" && cleanPath.startsWith "/api/mission-access/" &&
       (cleanPath.endsWith "/deny" || cleanPath.endsWith "/reject") then
      let stripped :=
        if cleanPath.endsWith "/deny" then ((cleanPath.drop 20).dropEnd 5).toString
        else ((cleanPath.drop 20).dropEnd 7).toString
      let reqId := if stripped.startsWith "requests/" then (stripped.drop 9).toString else stripped
      if !(← fullAccessRequests st reqId).isEmpty then
        match ← decideFullAccess st reqId false nowEpochSec with
        | .ok v => return okJson 200 (renderCompact (v.setField "ok" (.bool true)))
        | .error (code, body) => return okJson code body
      let mut deniedReq? : Option JVal := none
      let mut nextReqs : Array JVal := #[]
      for x in reqs do
        if (x.fieldStr? "id").getD "" == reqId then
          let upd := x
            |>.setField "state" (.str "denied")
            |>.setField "status" (.str "denied")
            |>.setField "decided_at" (.str nowIso)
          deniedReq? := some upd
          nextReqs := nextReqs.push upd
        else nextReqs := nextReqs.push x
      discard <| writeDataJsonObj dataRoot "mission_access.json" (doc.setField "requests" (.arr nextReqs))
      return okJson 200 (renderCompact ((deniedReq?.getD (.obj #[])).setField "ok" (.bool true)))
    if method == "DELETE" && cleanPath.startsWith "/api/mission-access/" then
      let rawId := (cleanPath.drop 20).toString
      let id := if rawId.startsWith "grants/" then (rawId.drop 7).toString else rawId
      match ← revokeFullAccess? st id nowEpochSec with
      | some (.ok v) => return okJson 200 (renderCompact v)
      | some (.error (code, body)) => return okJson code body
      | none => pure ()
      -- A request and its grant are one authority record: revoking either id
      -- revokes both, including the historical request-id DELETE (`SEC-07`).
      let matchedReq? := reqs.find? (fun x => (x.fieldStr? "id").getD "" == id)
      let linkedGid :=
        match matchedReq?.bind (·.fieldStr? "grant_id") with
        | some g => g.trimAscii.toString
        | none => ""
      let nextGrants := grants.map fun g =>
        let gid := (g.fieldStr? "id").getD ""
        let reqId := (g.fieldStr? "request_id").getD ""
        if gid == id || (!linkedGid.isEmpty && gid == linkedGid) || (!reqId.isEmpty && reqId == id) then
          g.setField "revoked_at" (.str nowIso)
        else g
      let revokeReq (x : JVal) : JVal :=
        let xid := (x.fieldStr? "id").getD ""
        let xgid := (x.fieldStr? "grant_id").getD ""
        if xid == id || (!linkedGid.isEmpty && xid == linkedGid) || (!xgid.isEmpty && xgid == id) then
          x
            |>.setField "state" (.str "revoked")
            |>.setField "status" (.str "revoked")
            |>.setField "revoked_at" (.str nowIso)
        else x
      let nextReqs := reqs.map revokeReq
      discard <| writeDataJsonObj dataRoot "mission_access.json"
        ((doc.setField "grants" (.arr nextGrants)).setField "requests" (.arr nextReqs))
      return okJson 200 "{\"ok\":true}"

  -- 5. `/api/privilege-access*` (excluding `/api/privilege-access/verify-and-log` which is handled earlier in `Control.lean`)
  if cleanPath == "/api/privilege-access" || cleanPath.startsWith "/api/privilege-access/" then
    if !isAdmin then
      return okJson 403 "{\"error\":\"admin_required\"}"
    if method == "GET" && cleanPath == "/api/privilege-access" then
      let summary ← mcpListPrivilegedAccess st dataRoot "" nowEpochSec
      let memBunker ← match bunkerRef? with | some r => r.get | none => pure (0 : UInt8)
      let diskBunker ← readPersistedBunkerState st
      let bState := if memBunker > diskBunker then memBunker else diskBunker
      return okJson 200 (renderCompact (summary.setField "bunker_state" (JVal.nat bState.toNat)))
    if method == "POST" && cleanPath == "/api/privilege-access/request" then
      let .ok jv := OrbBin.Json.parseBytes bodyBytes
        | return okJson 400 "{\"error\":\"invalid_json\"}"
      let mid := ((jv.fieldStr? "requester_mission_id").orElse (fun _ => jv.fieldStr? "mission_id") |>.getD "")
      let sc := (jv.fieldStr? "scope").getD "ops_read"
      let th := (jv.fieldStr? "target_host").getD "self"
      let rsn := (jv.fieldStr? "reason").getD ""
      let units := extractAllowedUnitsFromRequest jv
      let ttl := (jv.fieldNat? "ttl_minutes").getD 30
      let sessScoped := (jv.fieldBool? "session_scoped").getD true
      let res ← mcpRequestPrivilegedAccess (some st) dataRoot mid "" sc th rsn units ttl nowEpochSec sessScoped
      return okJson 200 (renderCompact res)
    if method == "POST" && cleanPath == "/api/privilege-access/revoke-all" then
      discard <| execParamQuery st.missionsDb "UPDATE privilege_leases SET revoked=1;" #[]
      let doc ← readDataJsonObj dataRoot "privilege_access.json"
      let reqs := ((doc.fieldArr? "requests").getD #[]).map fun x =>
        let curSt := ((x.fieldStr? "state").orElse (fun _ => x.fieldStr? "status") |>.getD "")
        if curSt == "approved" then
          x.setField "state" (.str "revoked") |>.setField "status" (.str "revoked") |>.setField "revoked_at" (.str nowIso)
        else x
      discard <| writeDataJsonObj dataRoot "privilege_access.json" (doc.setField "requests" (.arr reqs))
      return okJson 200 "{\"ok\":true}"
    if method == "POST" && cleanPath == "/api/privilege-access/bunker" then
      let jv := (OrbBin.Json.parseBytes bodyBytes).toOption.getD (.obj #[])
      let nextSt : UInt8 := ((jv.fieldNat? "level").orElse (fun _ => jv.fieldNat? "state") |>.getD 2).toUInt8
      if nextSt > 0 then
        discard <| execParamQuery st.missionsDb "UPDATE privilege_leases SET revoked=1;" #[]
      if let some r := bunkerRef? then
        r.set nextSt
      discard <| writePersistedBunkerState st nextSt
      return okJson 200 (renderCompact (.obj #[
        ("ok", .bool true),
        ("status", .str (if nextSt > 0 then "bunkered" else "ok")),
        ("bunker_state", JVal.nat nextSt.toNat)
      ]))
    if method == "POST" && cleanPath == "/api/privilege-access/unbunker" then
      if let some r := bunkerRef? then
        r.set 0
      discard <| writePersistedBunkerState st 0
      return okJson 200 (renderCompact (.obj #[
        ("ok", .bool true),
        ("status", .str "ok"),
        ("bunker_state", JVal.nat 0)
      ]))
    if method == "POST" && cleanPath.startsWith "/api/privilege-access/" && cleanPath.endsWith "/approve" then
      let rawMid := ((cleanPath.drop 22).dropEnd 8).toString
      let reqId := if rawMid.startsWith "requests/" then (rawMid.drop 9).toString else rawMid
      let isLegacyRoute := rawMid.startsWith "requests/"
      let bodyJv := (OrbBin.Json.parseBytes bodyBytes).toOption.getD (.obj #[])
      let ttlOver := bodyJv.fieldNat? "ttl_minutes"
      let sessOver := bodyJv.fieldBool? "session_scoped"
      match ← approveSinglePrivilegeRequest st dataRoot reqId ttlOver sessOver nowEpochSec nowIso onMissionEvent? with
      | .error (errCode, errJson) => return okJson errCode errJson
      | .ok (approvedNorm, gid, leaseTok, expEpoch) =>
        let respObj := approvedNorm
          |>.setField "ok" (.bool true)
          |>.setField "grant_id" (.str gid)
          |>.setField "expires_at_epoch" (JVal.uint64 expEpoch)
        let finalObj :=
          if isLegacyRoute then respObj.setField "lease_token" (.str leaseTok) else respObj
        return okJson 200 (renderCompact finalObj)
    if method == "POST" && cleanPath.startsWith "/api/privilege-access/" &&
       (cleanPath.endsWith "/deny" || cleanPath.endsWith "/reject") then
      let stripped :=
        if cleanPath.endsWith "/deny" then ((cleanPath.drop 22).dropEnd 5).toString
        else ((cleanPath.drop 22).dropEnd 7).toString
      let reqId := if stripped.startsWith "requests/" then (stripped.drop 9).toString else stripped
      let doc ← readDataJsonObj dataRoot "privilege_access.json"
      let reqs := (doc.fieldArr? "requests").getD #[]
      if !(reqs.any (fun x => (x.fieldStr? "id").getD "" == reqId)) then
        return okJson 404 "{\"error\":\"request_not_found\"}"
      let mut deniedOut : JVal := .obj #[]
      let mut nextReqs : Array JVal := #[]
      for x in reqs do
        if (x.fieldStr? "id").getD "" == reqId then
          let upd := x
            |>.setField "state" (.str "denied")
            |>.setField "status" (.str "denied")
            |>.setField "decided_at" (.str nowIso)
          let norm := normalizePrivilegeRequestJVal upd #[] nowEpochSec nowIso
          deniedOut := norm
          nextReqs := nextReqs.push norm
        else nextReqs := nextReqs.push x
      let audits := (doc.fieldArr? "audit").getD #[]
      let mid := (deniedOut.fieldStr? "requester_mission_id").getD ""
      let auditEntry := JVal.obj #[
        ("at", .str nowIso),
        ("request_id", .str reqId),
        ("requester_mission_id", if mid.isEmpty then .null else .str mid),
        ("requester", deniedOut.fieldOrNull "requester"),
        ("target_host", .str ((deniedOut.fieldStr? "target_host").getD "self")),
        ("scope", .str ((deniedOut.fieldStr? "scope").getD "ops_read")),
        ("action", .str "denied"),
        ("detail", .null)
      ]
      discard <| writeDataJsonObj dataRoot "privilege_access.json"
        ((doc.setField "requests" (.arr nextReqs)).setField "audit" (.arr (#[auditEntry] ++ audits)))
      notifyPrivilegeApprovalDecision st deniedOut "denied" nowEpochSec nowIso onMissionEvent?
      return okJson 200 (renderCompact (deniedOut.setField "ok" (.bool true)))
    if method == "DELETE" && cleanPath.startsWith "/api/privilege-access/" then
      let rawId := (cleanPath.drop 22).toString
      let targetId := if rawId.startsWith "grants/" then (rawId.drop 7).toString else rawId
      match ← mcpRevokePrivilegedAccess st dataRoot targetId "" nowEpochSec with
      | some revObj => return okJson 200 (renderCompact (revObj.setField "ok" (.bool true)))
      | none => return okJson 200 "{\"ok\":true}"

  return none

end OrbCore.SecretAndApproval
