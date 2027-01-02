/-
  OrbCore.RemoteFleetAndRelay:
  1. Reverse Long-Poll HTTP Tunnel Hub (`RelayHub`) wire-compatible with `OrbNode.Dial` (`sandboxed-node` on Boat VMs)
     and `ManagedComputeStore` (`managed_node_tokens`).
  2. Static Remote Nodes (`SANDBOXED_REMOTE_NODES` / `SANDBOXED_REMOTE_NODES_ENABLED`) + HMAC-SHA256 `LeaseClaims`
     minting (`mission:execute`, `job:submit`, `job:force`, `node:capacity`) compatible with `OrbNode.Lease`.
  3. Unified Remote Node HTTP Client (direct HTTP/HTTPS for static nodes, `RelayHub` HTTP tunnel for `managed-*` VMs).
  4. `GET /api/compute/fleet`, enriched `GET /api/remote-nodes`, Boat API (`https://boat.dev/api/v1`) lifecycle,
     `/api/managed-machines/{settings,providers*,snapshots*,:id*,bootstrap-binary/:id,relay/tunnel/:id/*}`,
     `/api/nodes/:name/{cordon,uncordon,capacity}`, and `/api/durable-jobs*`.
  (`0 import Lean`, `0 sorryAx`).
-/
import OrbCore.FleetState
import Std.Sync.Mutex
import Orb.LaunchAdmission
import LeanSys.Auth
import LeanSys.Http
import OrbNetLeaf.Crypto
import OrbNetLeaf.TlsHttp
import OrbBin.Json
import OrbNode.Spec
import OrbBin.CodingHealth
import OrbBin.PosixExt
import OrbBin.HttpClient
import OrbCore.Store
import OrbCore.RemoteGoal
import OrbCore.NativeCanary
import OrbCore.Managed
import OrbCore.NodeLiveness
import OrbCore.ManagedProvisioning
import OrbCore.ManagedTtl
import OrbCore.ManagedSnapshotCatalog
import OrbCore.ManagedColabAccounts
import OrbCore.R7Core
import OrbCore.LegacyHydrate
import OrbCore.NodeRelease

namespace OrbCore.RemoteFleetAndRelay

open LeanSys.Auth
open LeanSys.Http
open OrbNetLeaf.Crypto
open OrbNetLeaf.TlsHttp
open OrbBin.Json
open OrbBin.PosixExt
open OrbBin.HttpClient
open OrbCore.Store
open OrbCore.Managed
open OrbCore.R7Core
open OrbCore.LegacyHydrate

def bootstrapBinaryCandidates : Array String :=
  #["/usr/local/lib/orb/guest/sandboxed-node", "/usr/local/bin/sandboxed-node", "/usr/bin/sandboxed-node"]

def firstExistingReadableNonEmptyBootstrapBinary?
    (candidates : Array String) : IO (Option (String × ByteArray)) := do
  for path in candidates do
    if ← (System.FilePath.mk path).pathExists then
      if let .ok bytes ← (IO.FS.readBinFile path).toBaseIO then
        if !bytes.isEmpty then return some (path, bytes)
  return none

/-! ## Reverse Long-Poll HTTP Tunnel Hub (`RelayHub`) -/

structure RelayHttpReq where
  id          : String
  machineId   : String
  method      : String
  path        : String
  headers     : Array (String × String)
  bodyB64     : String
  timeoutSecs : Nat := 30
  createdSec  : UInt64 := 0
  deriving Repr, Inhabited

structure RelayHttpResp where
  id        : String
  machineId : String := ""
  status    : Nat
  headers   : Array (String × String)
  bodyB64   : String
  deriving Repr, Inhabited

structure RelayHubState where
  pendingByMachine : Array (String × Array RelayHttpReq) := #[]
  -- Machine/request membership is registered before enqueue and only the
  -- authenticated machine may complete it once (`FLT-16`).
  outstandingById  : Array (String × String) := #[]
  completedById    : Array (String × RelayHttpResp) := #[]
  lastSeenSec      : Array (String × UInt64) := #[]

structure RelayHub where
  mu         : Std.Mutex RelayHubState
  longPollMs : Nat := 0

def newRelayHub (longPollMs : Nat := 0) : IO RelayHub := do
  let mu ← Std.Mutex.new ({} : RelayHubState)
  return { mu, longPollMs }

def recordMachinePollSeen (hub : RelayHub) (machineId : String) (nowSec : UInt64) : IO Unit :=
  hub.mu.atomically do
    let st ← get
    let filtered := st.lastSeenSec.filter (fun (m, _) => m != machineId)
    set { st with lastSeenSec := filtered.push (machineId, nowSec) }

def getMachineLastSeen? (hub : RelayHub) (machineId : String) : IO (Option UInt64) :=
  hub.mu.atomically do
    let st ← get
    return (st.lastSeenSec.find? (fun (m, _) => m == machineId)).map Prod.snd

-- Reserve space before dispatch. Eviction after dispatch loses live results
-- and can induce retries of effects already executed by the node.
-- The previous eviction threshold permitted 513 unconsumed results.
def relayWaiterLimit : Nat := 513

def enqueueRelayHttpReq (hub : RelayHub) (req : RelayHttpReq) : IO Bool :=
  hub.mu.atomically do
    let st ← get
    if st.outstandingById.size + st.completedById.size >= relayWaiterLimit ||
        st.outstandingById.any (·.1 == req.id) || st.completedById.any (·.1 == req.id) then
      return false
    let cur := ((st.pendingByMachine.find? (fun (m, _) => m == req.machineId)).map Prod.snd).getD #[]
    let others := st.pendingByMachine.filter (fun (m, _) => m != req.machineId)
    set { st with
      pendingByMachine := others.push (req.machineId, cur.push req)
      outstandingById := st.outstandingById.push (req.id, req.machineId) }
    return true

def drainRelayHttpReqs (hub : RelayHub) (machineId : String) : IO (Array RelayHttpReq) :=
  hub.mu.atomically do
    let st ← get
    let cur := ((st.pendingByMachine.find? (fun (m, _) => m == machineId)).map Prod.snd).getD #[]
    if cur.isEmpty then
      return #[]
    else
      let others := st.pendingByMachine.filter (fun (m, _) => m != machineId)
      set { st with pendingByMachine := others }
      return cur

def deliverRelayHttpResp (hub : RelayHub) (machineId : String) (resp : RelayHttpResp) : IO Unit :=
  hub.mu.atomically do
    let st ← get
    let ownsWaiter := st.outstandingById.any (fun (p : String × String) => p.1 == resp.id && p.2 == machineId)
    unless ownsWaiter do
      return
    let pending := st.pendingByMachine.map fun (m, arr) =>
      if m == machineId then (m, arr.filter (fun q => q.id != resp.id)) else (m, arr)
    set { st with
      pendingByMachine := pending
      outstandingById := st.outstandingById.filter (fun (p : String × String) => p.1 != resp.id)
      completedById := st.completedById.push (resp.id, { resp with machineId := machineId }) }

def takeRelayHttpResp? (hub : RelayHub) (machineId reqId : String)
    (finalCheck : Bool := false) : IO (Option RelayHttpResp) :=
  hub.mu.atomically do
    let st ← get
    match st.completedById.find? (fun (id, _) => id == reqId) with
    | none =>
      -- A timeout and a delivery race for the same lock. Only the owner can
      -- retire a waiter, and only if delivery has not already won.
      if finalCheck && st.outstandingById.contains (reqId, machineId) then
        let pending := st.pendingByMachine.map fun (m, arr) =>
          if m == machineId then (m, arr.filter (fun q => q.id != reqId)) else (m, arr)
        set { st with
          pendingByMachine := pending
          outstandingById := st.outstandingById.filter (·.1 != reqId) }
      return none
    | some (_, resp) =>
      unless resp.machineId == machineId do return none
      set { st with completedById := st.completedById.filter (fun (id, _) => id != reqId) }
      return some resp

def awaitRelayHttpResp? (hub : RelayHub) (machineId reqId : String) (timeoutMs : Nat)
    (sleep : UInt32 → IO Unit := fun ms => do IO.sleep ms) : IO (Option RelayHttpResp) := do
  let stepMs : Nat := 25
  let maxIters := Nat.max 1 (timeoutMs / stepMs)
  try
    for _ in [0:maxIters] do
      if let some r ← takeRelayHttpResp? hub machineId reqId then return some r
      sleep stepMs.toUInt32
    takeRelayHttpResp? hub machineId reqId true
  finally
    -- A failed wait may leave a queued request or an unconsumed response.
    discard <| takeRelayHttpResp? hub machineId reqId true

def renderRelayHttpReqsJson (reqs : Array RelayHttpReq) : String :=
  let items := reqs.map fun r =>
    JVal.obj #[
      ("id", .str r.id),
      ("method", .str r.method),
      ("path", .str r.path),
      ("timeout_secs", JVal.nat r.timeoutSecs),
      ("headers", .arr (r.headers.map (fun (k, v) => .arr #[.str k, .str v]))),
      ("body_b64", .str r.bodyB64)
    ]
  renderCompact (.arr items)

def parseRelayHttpRespJson? (jv : JVal) : Option RelayHttpResp := do
  let id ← jv.fieldStr? "id"
  if id.isEmpty then none
  let status := (jv.fieldNat? "status").getD 200
  let bodyB64 := (jv.fieldStr? "body_b64").getD ""
  let hdrs : Array (String × String) :=
    match jv.fieldArr? "headers" with
    | some arr =>
      arr.filterMap fun pair =>
        match pair with
        | .arr kv =>
          if kv.size ≥ 2 then
            match kv[0]!.asStr?, kv[1]!.asStr? with
            | some k, some v => some (k, v)
            | _, _ => none
          else none
        | _ => none
    | none => #[]
  return { id, status, headers := hdrs, bodyB64 }

def getManagedNodeAuth? (mc : ManagedComputeStore) (machineId : String) : IO (Option (String × String)) := do
  match ← execParamQuery mc.db
      "SELECT node_id,node_token FROM managed_node_tokens WHERE machine_id=?1;"
      #[machineId] with
  | .ok rows =>
    if rows.size > 1 then
      let nid := cell rows[1]! 0
      let tok := cell rows[1]! 1
      if tok.isEmpty then return none
      else return some (if nid.isEmpty then s!"managed-{machineId}" else nid, tok)
    else
      return none
  | .error _ => return none

/-- Tunnel an HTTP request over `RelayHub` to a dial-out `sandboxed-node` (`OrbNode.Dial`),
    injecting `Authorization: Bearer <nodeToken>` when not already present. -/
def tunnelHttpToManagedMachine
    (hub : RelayHub)
    (mc : ManagedComputeStore)
    (machineId method pathQuery : String)
    (headers : Array (String × String) := #[])
    (body : ByteArray := ByteArray.empty)
    (timeoutMs : Nat := 25000) : IO (Except String HttpsResponse) := do
  let some (_, nodeTok) ← getManagedNodeAuth? mc machineId
    | return .error s!"managed machine `{machineId}` has no enrolled node token"
  let reqId ← newUuidV4
  let nowSec ← nowEpoch
  let hasAuth := headers.any (fun (k, _) => k.toLower == "authorization")
  let effHdrs :=
    if hasAuth then headers
    else headers.push ("Authorization", s!"Bearer {nodeTok}")
  let cleanPath := if pathQuery.startsWith "/" then pathQuery else "/" ++ pathQuery
  let timeoutSecs := Nat.max 5 ((timeoutMs + 999) / 1000)
  let admitted ← enqueueRelayHttpReq hub {
    id := reqId
    machineId := machineId
    method := method
    path := cleanPath
    headers := effHdrs
    bodyB64 := OrbBin.PosixExt.base64Encode body false true
    timeoutSecs := timeoutSecs
    createdSec := nowSec
  }
  unless admitted do return .error "relay tunnel busy, request not dispatched"
  if let some r ← awaitRelayHttpResp? hub machineId reqId timeoutMs then
    let decodedBody := (OrbBin.PosixExt.base64Decode? r.bodyB64).getD ByteArray.empty
    return .ok {
      status := r.status
      headers := r.headers
      body := decodedBody
    }
  return .error s!"relay tunnel timeout waiting for managed machine `{machineId}`"

/-! ## `OrbNode.Lease` Scoped HMAC-SHA256 Token Minting -/

def signRemoteNodeLeaseToken
    (nodeSecret missionId nodeId scope : String)
    (expiresAt : UInt64)
    (jobId? : Option String := none)
    (ownerUserId : String := "")
    (callerRole : String := "admin")
    (unixUsername? : Option String := none) : String :=
  let cleanUnix? := unixUsername?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let fields : Array (String × JVal) :=
    #[ ("mission_id", .str missionId)
     , ("node_id", .str nodeId)
     , ("scope", .str scope)
     , ("expires_at", JVal.uint64 expiresAt) ] ++
    (match jobId? with | some j => #[("job_id", .str j)] | none => #[]) ++
    (if ownerUserId.isEmpty then #[] else #[("owner_user_id", .str ownerUserId)]) ++
    (if callerRole == "admin" && ownerUserId.isEmpty && cleanUnix?.isNone then #[] else #[("caller_role", .str callerRole)]) ++
    (match cleanUnix? with | some u => #[("unix_username", .str u)] | none => #[])
  let b64 := OrbBin.PosixExt.base64Encode (renderCompact (.obj fields)).toUTF8 true false
  let sigHex := hmacSha256Hex nodeSecret b64
  s!"{b64}.{sigHex}"

/-! ## Static Remote Nodes (`SANDBOXED_REMOTE_NODES`) & Unified Remote Node Client -/

structure StaticRemoteNode where
  id       : String
  baseUrl  : String
  tokenEnv : String
  dedicatedOwner? : Option String := none
  labels   : Array String := #[]
  deriving Repr, Inhabited

private def parseBoolEnvFlag (key : String) (defaultVal : Bool := false) : IO Bool := do
  match ← IO.getEnv key with
  | none => return defaultVal
  | some raw =>
    let s := raw.trimAscii.toString.toLower
    if s == "1" || s == "true" || s == "yes" || s == "on" then return true
    else if s == "0" || s == "false" || s == "no" || s == "off" then return false
    else return defaultVal

def defaultRemoteNodeTokenEnv (nodeId : String) : String :=
  let mapped := nodeId.toList.map fun ch =>
    if ch.isAlphanum then ch.toUpper else '_'
  s!"SANDBOXED_REMOTE_NODE_{String.ofList mapped}_TOKEN"

private def trimTrailingSlashes (s : String) : String :=
  let rev := s.trimAscii.toString.toList.reverse.dropWhile (· == '/')
  String.ofList rev.reverse

def parseStaticRemoteNodesRaw (raw : String) : Array StaticRemoteNode := Id.run do
  let trimmed := raw.trimAscii.toString
  if trimmed.isEmpty then return #[]
  if trimmed.startsWith "[" then
    match OrbBin.Json.parse trimmed with
    | .ok (.arr items) =>
      return items.filterMap fun it => do
        let id ← it.fieldStr? "id"
        let url ← (it.fieldStr? "base_url").orElse (fun _ => it.fieldStr? "url")
        let tokEnv := ((it.fieldStr? "token_env").filter (!·.isEmpty)).getD (defaultRemoteNodeTokenEnv id)
        let lbls := ((it.fieldArr? "labels").getD #[]).filterMap JVal.asStr?
        if id.isEmpty || url.isEmpty then none
        else some { id, baseUrl := trimTrailingSlashes url, tokenEnv := tokEnv, dedicatedOwner? := (it.field? "dedicated_owner_id").map (fun v => v.asStr?.getD ""), labels := lbls }
    | _ => return #[]
  else
    let entries := (trimmed.splitOn ",").map (fun e => e.trimAscii.toString) |>.filter (!·.isEmpty)
    let mut out : Array StaticRemoteNode := #[]
    for entry in entries do
      let eqParts := entry.splitOn "="
      if eqParts.length ≥ 2 then
        let id := eqParts[0]!.trimAscii.toString
        let rest := String.intercalate "=" (eqParts.drop 1)
        let pipeParts := (rest.splitOn "|").map (fun p => p.trimAscii.toString)
        let url := (pipeParts[0]?.getD "")
        let tokEnv :=
          match pipeParts[1]? with
          | some te => if te.isEmpty then defaultRemoteNodeTokenEnv id else te
          | none => defaultRemoteNodeTokenEnv id
        if !id.isEmpty && !url.isEmpty then
          out := out.push { id, baseUrl := trimTrailingSlashes url, tokenEnv := tokEnv }
    return out

def loadStaticRemoteNodes : IO (Bool × Array StaticRemoteNode) := do
  let enabled ← parseBoolEnvFlag "SANDBOXED_REMOTE_NODES_ENABLED" false
  let raw := ((← IO.getEnv "SANDBOXED_REMOTE_NODES").getD "").trimAscii.toString
  let parsed := parseStaticRemoteNodesRaw raw
  return (enabled || !parsed.isEmpty, parsed)

/-- A previously enrolled node cannot fall back to generic dispatch when its
    roster owner is removed. An empty owner reserves it against every caller. -/
def nativeNodeOwner? (store : CoreStore) (nodes : Array StaticRemoteNode) (node : String) : IO (Option String) := do
  if let some owner := (nodes.find? (fun n => n.id == node)).bind (·.dedicatedOwner?) then return some owner
  let .ok rows ← execParamQuery store.missionsDb
      "SELECT 1 FROM native_owner_enrollments WHERE node_id=?1;" #[node] | return some ""
  return if rows.size > 1 then some "" else none

/-- Return only a current owner/account binding. Provider metadata and preferences
    are checked without reading the provider credential. -/
def hasCurrentNativeEnrollment (st : CoreStore) (node owner : String) : IO Bool := do
  let .ok rows ← execParamQuery st.missionsDb
      ("SELECT 1 FROM native_owner_enrollments e JOIN ai_providers p ON p.id=e.account_id " ++
       "LEFT JOIN user_provider_prefs pref ON pref.user_id=e.owner_id AND pref.provider_id=p.id " ++
       "WHERE e.node_id=?1 AND e.owner_id=?2 AND p.created_by_user_id=e.owner_id " ++
       "AND p.provider_type='antigravity' AND p.enabled=1 AND COALESCE(pref.enabled,1)=1;") #[node,owner]
    | return false
  return rows.size > 1

def nativeOwnerLaunchBlock (store : CoreStore) (node owner : String) : IO String := do
  if ← hasCurrentNativeEnrollment store node owner then return "native_owner_executor_unavailable"
  return "native_owner_enrollment_required"

def resolveStaticNodeToken? (node : StaticRemoteNode) : IO (Option String) := do
  if let some v ← IO.getEnv node.tokenEnv then
    let t := v.trimAscii.toString
    if !t.isEmpty then return some t
  return none

/-- Identify the static fleet node (`SANDBOXED_REMOTE_NODES`) whose shared node token is `presented`.
    This is the token Core already holds to call that node (`resolveStaticNodeToken?`), compared in
    constant time against every configured node. A token shared by two node ids names nobody.
    Managed machines are deliberately not consulted: their tokens never authenticate here. -/
def authenticateStaticNodeToken? (presented : String) : IO (Option String) := do
  let cand := presented.trimAscii.toString
  if cand.isEmpty then return none
  let (_, nodes) ← loadStaticRemoteNodes
  let mut matched : Array String := #[]
  for sn in nodes do
    if let some tok ← resolveStaticNodeToken? sn then
      if ctEqString cand tok && !matched.contains sn.id then
        matched := matched.push sn.id
  if matched.size == 1 then return matched[0]? else return none

/-- Extract `machineId` if `nodeOrMachineId` refers to a managed machine (`"managed-<id>"` or `<id>`). -/
def resolveManagedMachineId? (mc : ManagedComputeStore) (nodeOrMachineId : String) : IO (Option String) := do
  let clean := nodeOrMachineId.trimAscii.toString
  if clean.isEmpty then return none
  let cand := if clean.startsWith "managed-" then (clean.drop 8).toString else clean
  if let some _ ← getManagedMachine? mc cand then
    return some cand
  return none

/-- Unified HTTP call to either a static remote node or a dial-out managed VM (`OrbNode`). -/
def callRemoteNodeHttp
    (hub? : Option RelayHub)
    (mc : ManagedComputeStore)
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
    let some mid ← resolveManagedMachineId? mc targetNodeId
      | return .error s!"unknown remote node `{targetNodeId}`"
    let some (effNodeId, nodeTok) ← getManagedNodeAuth? mc mid
      | return .error s!"managed node `{mid}` has no enrolled token"
    let some hub := hub?
      | return .error "relay_hub_unavailable"
    let mut hdrs := extraHeaders.push ("Authorization", s!"Bearer {nodeTok}")
    let bodyBytes ← match jsonBody? with
      | some j =>
        hdrs := hdrs.push ("Content-Type", "application/json")
        pure (renderCompact j).toUTF8
      | none => pure ByteArray.empty
    match ← tunnelHttpToManagedMachine hub mc mid method cleanPath hdrs bodyBytes timeoutMs with
    | .error e => return .error e
    | .ok resp =>
      let txt := (String.fromUTF8? resp.body).getD ""
      let jv? := (OrbBin.Json.parseBytes resp.body).toOption
      return .ok (resp.status, txt, jv?, effNodeId, nodeTok)

/-! ## `GET /api/compute/fleet`, Enriched `GET /api/remote-nodes`, & Persisted Static Node Cordons -/

/-- Read persisted static-node cordons from `<dataRoot>/node_state.json` (matching Rust `node_state.json`). -/
def loadPersistedNodeCordons (dataRoot : String) : IO (Array String) := do
  let trimmed := dataRoot.trimAscii.toString
  if trimmed.isEmpty then return #[]
  let path := System.FilePath.mk s!"{trimmed}/node_state.json"
  if !(← path.pathExists) then return #[]
  match ← (IO.FS.readFile path).toBaseIO with
  | .error _ => return #[]
  | .ok raw =>
    match OrbBin.Json.parse raw with
    | .ok jv =>
      return ((jv.fieldArr? "cordoned").getD #[]).filterMap JVal.asStr? |>.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    | .error _ => return #[]

/-- Update persisted static-node cordons in `<dataRoot>/node_state.json`, returning `changed`. -/
def setPersistedNodeCordoned (dataRoot nodeName : String) (cordoned : Bool) : IO Bool := do
  let trimmed := dataRoot.trimAscii.toString
  let cleanNode := nodeName.trimAscii.toString
  let cleanLow := cleanNode.toLower
  if trimmed.isEmpty || cleanNode.isEmpty then return false
  let path := System.FilePath.mk s!"{trimmed}/node_state.json"
  let mut existingObj : Array (String × JVal) := #[]
  if ← path.pathExists then
    if let .ok raw ← (IO.FS.readFile path).toBaseIO then
      if let .ok (.obj fields) := OrbBin.Json.parse raw then
        existingObj := fields.filter (fun (k, _) => k != "cordoned")
  let prev := ← loadPersistedNodeCordons trimmed
  let wasCordoned := prev.any (fun c => c.trimAscii.toString.toLower == cleanLow)
  if wasCordoned == cordoned then
    return false
  let filtered := prev.filter (fun c => c.trimAscii.toString.toLower != cleanLow)
  let next := if cordoned then filtered.push cleanNode else filtered
  let sortedNext := next.qsort (· < ·)
  let outObj := JVal.obj (existingObj.push ("cordoned", .arr (sortedNext.map .str)))
  discard <| (IO.FS.createDirAll (System.FilePath.mk trimmed)).toBaseIO
  let tmpPath := System.FilePath.mk s!"{trimmed}/node_state.json.{← newUuidV4}.tmp"
  match ← (IO.FS.writeFile tmpPath ((renderCompact outObj) ++ "\n")).toBaseIO with
  | .error _ => return false
  | .ok () =>
    if let .error _ ← (IO.FS.rename tmpPath path).toBaseIO then
      discard <| (IO.FS.removeFile tmpPath).toBaseIO
      return false
  return true

/-- Authoritative remote harness & typed-launch capability contract (`FLT-14`),
    shared between `GET /api/remote-nodes` capability discovery and `RemoteDispatch` preflight. -/
def remoteSupportedHarnesses : Array String :=
  #["claudecode", "opencode", "pi", "grok", "codex", "antigravity"]

/-- Harnesses a node turn runs only through Core's router (`Orb.LaunchAdmission`). -/
def remoteRequiresProxyHarnesses : Array String :=
  Orb.LaunchAdmission.remoteRouterOnlyHarnesses

def remoteLaunchErrorPrefixes : Array String := #[
  "REMOTE_HARNESS_UNSUPPORTED",
  "REMOTE_PROMPT_REQUIRED",
  "remote_goal_unsupported",
  "REMOTE_AUTH_REQUIRED"
]

def normalizeRemoteHarness (backend : String) : String :=
  let bLow := backend.trimAscii.toString.toLower
  if bLow == "claude" then "claudecode" else bLow

/-- Match `OrbNode` `POST /jobs/:id/cancel` 404 responses (`"job <id> not found"` or legacy `"job not found"`). -/
def isOrbNodeJobNotFound (status : Nat) (body jobId : String) : Bool :=
  let t := body.trimAscii.toString
  status == 404 && (t == "job not found" || t == s!"job {jobId} not found")

/-- Canonical interpretation of `OrbNode` `POST /jobs/:id/cancel` HTTP replies (`FLT-04`). -/
inductive OrbNodeCancelOutcome where
  | confirmedCancelled
  | alreadyTerminal (state : String)
  | notConfirmed
  deriving BEq, Repr

def classifyOrbNodeCancelReply (status : Nat) (body jobId : String) (jv? : Option JVal) : OrbNodeCancelOutcome :=
  if isOrbNodeJobNotFound status body jobId then
    .confirmedCancelled
  else if !(200 ≤ status && status < 300) then
    .notConfirmed
  else
    let nodeState := (jv?.bind (·.fieldStr? "state")).getD ""
    let nodeCancelReq := (jv?.bind (·.fieldBool? "cancel_requested")).getD false
    if nodeCancelReq || nodeState == "cancelled" then
      .confirmedCancelled
    else if #["succeeded", "failed", "completed", "aborted", "terminal"].contains nodeState then
      .alreadyTerminal nodeState
    else
      -- Includes `{"state":"lost","cancel_requested":false}` (unstopped scope) and unknown 2xx payloads.
      .notConfirmed

/-- Pure harness preflight validator that runs even when `prompt` is empty (`FLT-14`). -/
def validateRemoteHarness (backend : String) : Except String String := do
  let harness := normalizeRemoteHarness backend
  if !remoteSupportedHarnesses.contains harness then
    throw s!"REMOTE_HARNESS_UNSUPPORTED: unsupported remote harness `{backend}`"
  return harness

/-- Validate remote harness AND proxy URL preconditions unconditionally (even when `prompt` is empty) (`FLT-14`). -/
def validateRemoteBackendAndProxy (backend proxyBase : String) : Except String String := do
  let harness ← validateRemoteHarness backend
  if remoteRequiresProxyHarnesses.contains harness && proxyBase.trimAscii.toString.isEmpty then
    throw s!"REMOTE_AUTH_REQUIRED: SANDBOXED_PUBLIC_URL (or SANDBOXED_PROXY_PUBLIC_URL) must be configured for remote {harness} turns"
  return harness

/-- Pure typed preflight validator matching `buildRemoteLaunchCapabilitiesJVal` (`FLT-14`). -/
def validateRemoteLaunchPlan (backend prompt proxyBase : String) : Except String String := do
  let harness ← validateRemoteHarness backend
  if prompt.trimAscii.toString.isEmpty then
    throw "REMOTE_PROMPT_REQUIRED: remote mission turn requires a non-empty prompt"
  if remoteRequiresProxyHarnesses.contains harness && proxyBase.trimAscii.toString.isEmpty then
    throw s!"REMOTE_AUTH_REQUIRED: SANDBOXED_PUBLIC_URL (or SANDBOXED_PROXY_PUBLIC_URL) must be configured for remote {harness} turns"
  return harness

/-- Build server-advertised typed remote launch capabilities (`RemoteLaunchCapabilities`). -/
def buildRemoteLaunchCapabilitiesJVal : IO JVal := do
  let p1 := ((← IO.getEnv "SANDBOXED_PROXY_PUBLIC_URL").getD "").trimAscii.toString
  let p2 := ((← IO.getEnv "SANDBOXED_PUBLIC_URL").getD "").trimAscii.toString
  let proxyConfigured := !p1.isEmpty || !p2.isEmpty
  return .obj #[
    ("typed", .bool true),
    ("harnesses", .arr (remoteSupportedHarnesses.map JVal.str)),
    ("goal_harnesses", .arr (RemoteGoal.harnesses.map JVal.str)),
    ("requires_proxy_harnesses", .arr (remoteRequiresProxyHarnesses.map JVal.str)),
    ("raw_command", .bool true),
    ("proxy_url_configured", .bool proxyConfigured),
    ("error_prefixes", .arr (remoteLaunchErrorPrefixes.map JVal.str))
  ]

private def optNatJVal (v? : Option Nat) : JVal :=
  match v? with
  | some n => JVal.nat n
  | none => .null

private def optUInt64JVal (v? : Option UInt64) : JVal :=
  match v? with
  | some n => JVal.uint64 n
  | none => .null

private def optStrJVal (v? : Option String) : JVal :=
  match v? with
  | some s => .str s
  | none => .null

private def optBoolJVal (v? : Option Bool) : JVal :=
  match v? with
  | some b => .bool b
  | none => .null

private def cordonedContains (cordons : Array String) (nodeId : String) : Bool :=
  let needle := nodeId.trimAscii.toString.toLower
  !needle.isEmpty && cordons.any (fun c => c.trimAscii.toString.toLower == needle)

private def mkStaticNodeOfflineOrDegraded
    (sn : StaticRemoteNode)
    (persistedCordons : Array String)
    (statusStr errMsg : String) : JVal :=
  let persistedCordoned := cordonedContains persistedCordons sn.id
  let baseColocated :=
    sn.id == "sepolia" || sn.id == "agent-core" || sn.id == "orb-core" ||
    sn.baseUrl.contains "10.88.0.1:" || sn.baseUrl.endsWith "10.88.0.1" ||
    sn.baseUrl.contains "127.0.0.1" || sn.labels.contains "control-plane"
  let baseAdminOnly :=
    baseColocated || sn.id == "dgx-spark-admin" ||
    sn.labels.contains "administration" || sn.labels.contains "admin-only"
  .obj #[
    ("resource_history", .arr #[]),
    ("id", .str sn.id),
    ("name", .str sn.id),
    ("kind", .str "static"),
    ("base_url", .str sn.baseUrl),
    ("token_env", .str sn.tokenEnv),
    ("status", .str statusStr),
    ("labels", .arr (sn.labels.map .str)),
    ("version", .null),
    ("protocol_version", .null),
    ("capacity_total", .null),
    ("capacity_available", .null),
    ("active_leases", .null),
    ("active_jobs", .null),
    ("queued_jobs", .null),
    ("available_slots", JVal.nat 0),
    ("cpu_total", .null),
    ("mem_total_bytes", .null),
    ("mem_available_bytes", .null),
    ("disk_total_bytes", .null),
    ("disk_available_bytes", .null),
    ("disk_pressure_pinned", .bool false),
    ("cached_toolchains", .arr #[]),
    ("lean_runtime_ready", .null),
    ("source_bundle_capacity", .null),
    ("last_seen", .null),
    ("error", .str errMsg),
    ("cordoned", .bool persistedCordoned),
    ("quarantined_harnesses", .arr #[]),
    ("admin_only", .bool baseAdminOnly),
    ("core_colocated", .bool baseColocated)
  ]

def probeStaticNodeHeartbeat
    (sn : StaticRemoteNode)
    (persistedCordons : Array String := #[])
    (nowIso : String := "")
    (isAdmin : Bool := false)
    (timeoutMs : UInt32 := 2500) : IO JVal := do
  let persistedCordoned := cordonedContains persistedCordons sn.id
  let baseColocated :=
    sn.id == "sepolia" || sn.id == "agent-core" || sn.id == "orb-core" ||
    sn.baseUrl.contains "10.88.0.1:" || sn.baseUrl.endsWith "10.88.0.1" ||
    sn.baseUrl.contains "127.0.0.1" || sn.labels.contains "control-plane"
  let baseAdminOnly :=
    baseColocated || sn.id == "dgx-spark-admin" ||
    sn.labels.contains "administration" || sn.labels.contains "admin-only"
  let mkOfflineOrDegraded := mkStaticNodeOfflineOrDegraded sn persistedCordons
  match ← resolveStaticNodeToken? sn with
  | none =>
    return mkOfflineOrDegraded "degraded" s!"missing token env {sn.tokenEnv}"
  | some tok =>
    let mut hbHdrs : Array (String × String) := #[
      ("x-orb-node-cordoned", if persistedCordoned then "true" else "false")
    ]
    let corePubUrl :=
      ((← IO.getEnv "SANDBOXED_PUBLIC_URL").getD ((← IO.getEnv "SANDBOXED_MANAGED_CORE_URL").getD "")).trimAscii.toString
    if !corePubUrl.isEmpty then
      hbHdrs := hbHdrs.push ("x-orb-core-url", corePubUrl)
    if let some (targetSha, _) ← OrbCore.NodeRelease.resolveReleaseBinaryMeta? "sandboxed-node" "x86_64" then
      hbHdrs := hbHdrs.push ("x-orb-target-node-sha256", targetSha)
    match ← sendJsonRequest "GET" (sn.baseUrl ++ "/heartbeat") (some tok) none hbHdrs timeoutMs with
    | .ok (200, _, some hb) =>
      let cap := (hb.fieldNat? "capacity_total").orElse (fun _ => hb.fieldNat? "capacity") |>.getD 4
      let act := (hb.fieldNat? "active_jobs").orElse (fun _ => hb.fieldNat? "running_jobs") |>.getD 0
      let qd := (hb.fieldNat? "queued_jobs").getD 0
      let availSlots :=
        match hb.fieldNat? "capacity_available" with
        | some av => av
        | none => if cap > act then cap - act else 0
      let actLeases := (hb.fieldNat? "active_leases").getD act
      let hbLabels := ((hb.fieldArr? "labels").getD #[]).filterMap JVal.asStr?
      let rawLabels := if hbLabels.isEmpty then sn.labels else hbLabels
      let leanReady? := hb.fieldBool? "lean_runtime_ready"
      let effLabels :=
        if leanReady? == some false then rawLabels.filter (· != "lean") else rawLabels
      let effColocated := baseColocated || effLabels.contains "control-plane"
      let effAdminOnly :=
        (hb.fieldBool? "admin_only").getD
          (baseAdminOnly || effColocated || effLabels.contains "administration" || effLabels.contains "admin-only")
      let effCordoned := persistedCordoned || ((hb.fieldBool? "cordoned").getD false)
      let toolchains := ((hb.fieldArr? "cached_toolchains").getD #[]).filterMap JVal.asStr?
      let resHist := (hb.fieldArr? "resource_history").getD #[]
      let lastSeenVal :=
        if !nowIso.isEmpty then JVal.str nowIso
        else optStrJVal (hb.fieldStr? "timestamp")
      let coding := OrbBin.CodingHealth.project (hb.fieldOrNull "coding_identity") (← nowEpoch)
      let hb := hb.removeField "coding_identity"
      let sanitizedHb : JVal :=
        if isAdmin then hb
        else
          match hb with
          | .obj hfs =>
            .obj (hfs.filter fun (k, _) => k != "build" && k != "build_sha" && k != "binary_sha256")
          | _ => hb
      let mut fields : Array (String × JVal) := #[
        ("resource_history", .arr resHist),
        ("id", .str sn.id),
        ("name", .str sn.id),
        ("kind", .str "static"),
        ("base_url", .str sn.baseUrl),
        ("token_env", .str sn.tokenEnv),
        ("status", .str "online"),
        ("labels", .arr (effLabels.map .str)),
        ("version", optStrJVal (hb.fieldStr? "version"))
      ]
      if isAdmin then
        fields := fields ++ #[
          ("build", optStrJVal ((hb.fieldStr? "build").orElse (fun _ => hb.fieldStr? "build_sha"))),
          ("build_sha", optStrJVal ((hb.fieldStr? "build_sha").orElse (fun _ => hb.fieldStr? "build"))),
          ("binary_sha256", (hb.field? "binary_sha256").getD .null)
        ]
      fields := fields ++ #[
        ("protocol_version", optNatJVal (hb.fieldNat? "protocol_version")),
        ("feature_level", optNatJVal (hb.fieldNat? "feature_level")),
        ("outdated", .bool (OrbNode.Spec.nodeOutdated (hb.fieldNat? "feature_level"))),
        ("capacity_total", JVal.nat cap),
        ("capacity_available", JVal.nat availSlots),
        ("available_slots", JVal.nat availSlots),
        ("active_leases", JVal.nat actLeases),
        ("active_jobs", JVal.nat act),
        ("queued_jobs", JVal.nat qd),
        ("coordinator_capacity", optNatJVal (hb.fieldNat? "coordinator_capacity")),
        ("cpu_total", optNatJVal (hb.fieldNat? "cpu_total")),
        ("mem_total_bytes", optUInt64JVal (hb.fieldUInt64? "mem_total_bytes")),
        ("mem_available_bytes", optUInt64JVal (hb.fieldUInt64? "mem_available_bytes")),
        ("disk_total_bytes", optUInt64JVal (hb.fieldUInt64? "disk_total_bytes")),
        ("disk_available_bytes", optUInt64JVal (hb.fieldUInt64? "disk_available_bytes")),
        ("disk_reserved_bytes", optUInt64JVal (hb.fieldUInt64? "disk_reserved_bytes")),
        ("disk_reclaimable_bytes", optUInt64JVal (hb.fieldUInt64? "disk_reclaimable_bytes")),
        ("disk_reclaimed_bytes", optUInt64JVal (hb.fieldUInt64? "disk_reclaimed_bytes")),
        ("last_cleanup_epoch", optUInt64JVal (hb.fieldUInt64? "last_cleanup_epoch")),
        ("disk_auto_admissible", optBoolJVal ((NodeLiveness.diskAdmission? hb 0).map fun w => (w &&& 256) != 0)),
        ("disk_pressure_pinned", .bool ((hb.fieldBool? "disk_pressure_pinned").getD false)),
        ("cached_toolchains", .arr (toolchains.map .str)),
        ("lean_runtime_ready", optBoolJVal leanReady?),
        ("coding_identity", coding),
        ("source_bundle_capacity", (hb.field? "source_bundle_capacity").getD .null),
        ("last_seen", lastSeenVal),
        ("error", .null),
        ("answered", JVal.uint64 (← nowEpoch)),
        ("cordoned", .bool effCordoned),
        ("quarantined_harnesses", .arr #[]),
        ("admin_only", .bool effAdminOnly),
        ("core_colocated", .bool effColocated),
        ("cli_versions", (hb.field? "cli_versions").getD (.obj #[])),
        ("auto_update", (hb.field? "auto_update").getD .null),
        ("heartbeat", sanitizedHb)
      ]
      if let some fj := hb.fieldNat? "forced_jobs" then
        if fj > 0 then fields := fields.push ("forced_jobs", JVal.nat fj)
      if let some pj := hb.fieldNat? "priority_jobs" then
        if pj > 0 then fields := fields.push ("priority_jobs", JVal.nat pj)
      if let some mf := hb.fieldUInt64? "min_free_disk_bytes" then
        fields := fields.push ("min_free_disk_bytes", JVal.uint64 mf)
      return .obj fields
    | .ok (code, txt, _) =>
      return mkOfflineOrDegraded "degraded" s!"HTTP {code}: {(txt.take 120).toString}"
    | .error err =>
      return mkOfflineOrDegraded "offline" err

def nodeApiHangCause? (store : CoreStore) (node : String) : IO (Option String) := do
  let .ok rows ← execParamQuery store.missionsDb "SELECT node_id FROM node_api_hangs WHERE node_id=?1 AND strikes>=2" #[node]
    | throw (IO.userError "node health read failed")
  return rows[1]?.map fun r => s!"Node `{cell r 0}` answers ping but its API is unresponsive."

def ensureDurableJobsTable (store : CoreStore) : IO Unit := do
  discard <| execParamQuery store.missionsDb remoteNodeJobsSchemaSql #[]
  discard <| execParamQuery store.missionsDb
    "CREATE INDEX IF NOT EXISTS idx_remote_node_jobs_mission ON remote_node_jobs(mission_id);" #[]

/-- True when an active job observer on `node` recorded a successful HTTP status poll
    within the last 20 seconds, proving the node API is serving requests right now. -/
private def nodeHasFreshApiActivity (store : CoreStore) (node now : String) : IO Bool := do
  let some nowSec := parseIso8601EpochU64? now | return false
  let .ok rows ← execParamQuery store.missionsDb
    ("SELECT updated_at FROM remote_node_jobs WHERE node_id=?1 COLLATE NOCASE " ++
     "AND state IN " ++ Orb.States.JobState.executingOrLaunchingSql ++ " AND updated_at<>'' ORDER BY updated_at DESC LIMIT 1;") #[node]
    | return false
  let some r := rows[1]? | return false
  let some jobSec := parseIso8601EpochU64? (cell r 0) | return false
  return jobSec + 20 ≥ nowSec && jobSec ≤ nowSec + 5

/-- The monitor owns its cordon independently of operator cordons. A successful
    heartbeat ends the incident; an unreachable host alone or a single transient
    timeout never starts one. Two consecutive pingable API misses without fresh
    job-poll activity confirm the hang. -/
def observeNodeApi (store : CoreStore) (node status now : String) (ping : IO Bool) : IO Unit := do
  ensureDurableJobsTable store
  let query := fun q args => do
    match ← execParamQuery store.missionsDb q args with
    | .ok rows => pure rows
    | .error e => throw (IO.userError e)
  if status == "online" then
    discard <| query "DELETE FROM node_api_hangs WHERE node_id=?1" #[node]
  else if status == "offline" then
    if ← nodeHasFreshApiActivity store node now then
      discard <| query "DELETE FROM node_api_hangs WHERE node_id=?1" #[node]
      return
    unless ← ping do
      -- An unreachable host clears any unconfirmed single-strike blip so a later
      -- transient timeout cannot falsely accumulate to 2 strikes, while preserving
      -- already-confirmed hangs (`strikes>=2`) until a healthy heartbeat arrives.
      discard <| query "DELETE FROM node_api_hangs WHERE node_id=?1 AND strikes<2" #[node]
      return
    discard <| query
      ("INSERT INTO node_api_hangs(node_id,incident_id,strikes) VALUES(?1,?2,1) " ++
       "ON CONFLICT(node_id) DO UPDATE SET strikes=node_api_hangs.strikes+1")
      #[node, ← OrbBin.PosixExt.newUuidV4]
    -- The single monitor processes observations sequentially. The committed
    -- event is also its restart receipt; never flag twice for two live jobs.
    let pending ← query ("SELECT m.id,h.incident_id " ++
      "FROM missions m JOIN node_api_hangs h ON h.node_id=?1 AND h.strikes>=2 WHERE m.id IN (SELECT j.mission_id FROM remote_node_jobs j WHERE j.node_id=?1 COLLATE NOCASE " ++
      "AND j.state NOT IN " ++ Orb.States.JobState.finishedSql ++ ") AND NOT EXISTS " ++
      "(SELECT 1 FROM mission_events e WHERE e.mission_id=m.id AND e.event_type='error' AND CASE WHEN json_valid(e.payload) THEN json_extract(e.payload,'$.incident_id') END=h.incident_id) " ++
      "AND COALESCE((SELECT CASE WHEN le.event_type='error' AND json_valid(le.payload) AND json_extract(le.payload,'$.reason')='hung_node' AND json_extract(le.payload,'$.node_id')=?1 COLLATE NOCASE THEN 1 ELSE 0 END FROM mission_events le WHERE le.mission_id=m.id ORDER BY le.id DESC LIMIT 1),0)=0") #[node]
    for r in pending.extract 1 pending.size do
      let payload := renderCompact (.obj #[("reason", .str "hung_node"), ("node_id", .str node),
        ("incident_id", .str (cell r 1)), ("message", .str s!"Node `{node}` answers ping but its API is unresponsive.")])
      if let .error e ← appendMissionEvent store (cell r 0) "error" payload now then throw (IO.userError e)

/-- Probe all configured static nodes concurrently so 9 nodes complete in a single ~15ms RTT. -/
def probeAllStaticNodesParallel
    (staticNodes : Array StaticRemoteNode)
    (persistedCordons : Array String)
    (nowIso : String)
    (deadlineMs : Nat := 2500)
    (isAdmin : Bool := false) : IO (Array JVal) := do
  if staticNodes.isEmpty then return #[]
  let mut tasks : Array (Task (Except IO.Error JVal)) := Array.mkEmpty staticNodes.size
  for sn in staticNodes do
    let t ← IO.asTask (prio := .dedicated) (probeStaticNodeHeartbeat sn persistedCordons nowIso isAdmin)
    tasks := tasks.push t
  let mut waitedMs : Nat := 0
  let stepMs : Nat := 25
  while waitedMs < deadlineMs do
    let mut allDone := true
    for t in tasks do
      if !(← IO.hasFinished t) then
        allDone := false
        break
    if allDone then break
    let sleepMs := Nat.min stepMs (deadlineMs - waitedMs)
    IO.sleep sleepMs.toUInt32
    waitedMs := waitedMs + sleepMs
  let mut out : Array JVal := Array.mkEmpty tasks.size
  for i in [0:tasks.size] do
    let sn := staticNodes[i]!
    if ← IO.hasFinished tasks[i]! then
      match tasks[i]!.get with
      | .ok jv => out := out.push jv
      | .error e =>
        out := out.push (mkStaticNodeOfflineOrDegraded sn persistedCordons "offline" (toString e))
    else
      out := out.push (mkStaticNodeOfflineOrDegraded sn persistedCordons "offline"
        s!"heartbeat probe timed out after {deadlineMs}ms")
  return out

/-- Last successful heartbeat per static node (`<dataRoot>/node_heartbeats.json`). -/
def loadNodeHeartbeatCache (dataRoot : String) : IO JVal := do
  let trimmed := dataRoot.trimAscii.toString
  if trimmed.isEmpty then return .obj #[]
  match ← (IO.FS.readFile s!"{trimmed}/node_heartbeats.json").toBaseIO with
  | .error _ => return .obj #[]
  | .ok raw =>
    match OrbBin.Json.parse raw with
    | .ok (.obj fields) => return .obj fields
    | _ => return .obj #[]

/-- Written through a temporary file and a rename, so a concurrent reader never
    sees a partial cache. Skipped when nothing changed. -/
def saveNodeHeartbeatCache (dataRoot : String) (previous next : JVal) : IO Unit := do
  let trimmed := dataRoot.trimAscii.toString
  if trimmed.isEmpty || previous == next then return
  let path := s!"{trimmed}/node_heartbeats.json"
  let tmp := s!"{path}.{← newUuidV4}.tmp"
  match ← (IO.FS.writeFile tmp (renderCompact next ++ "\n")).toBaseIO with
  | .error _ => pure ()
  | .ok () =>
    if let .error _ ← (IO.FS.rename tmp path).toBaseIO then
      discard <| (IO.FS.removeFile tmp).toBaseIO

/-- The one way a probe's result reaches the cache. -/
def recordNodeHeartbeats (dataRoot : String) (samples : Array JVal) (observed : UInt64) : IO Unit :=
  nodeHeartbeatCacheLock.atomically do
    let previous ← loadNodeHeartbeatCache dataRoot
    saveNodeHeartbeatCache dataRoot previous (NodeLiveness.updateCache previous samples observed)

def monitorStaticNodeApis (store : CoreStore) : IO Unit := do
  let (enabled, nodes) ← loadStaticRemoteNodes
  if !enabled then return
  let observed ← nowEpoch
  let mut samples := #[]
  for sn in nodes do
    let firstHb ← probeStaticNodeHeartbeat sn
    let hb ←
      if (firstHb.fieldStr? "status").getD "" == "offline" then do
        IO.sleep 300
        probeStaticNodeHeartbeat sn #[] "" false 5000
      else
        pure firstHb
    -- The sweep is sequential and can take long: each node is dated by its own answer.
    samples := samples.push (hb.setField "last_seen" (.str (formatEpochIso8601Utc ((hb.fieldUInt64? "answered").getD observed))))
    observeNodeApi store sn.id ((hb.fieldStr? "status").getD "") (formatEpochIso8601Utc (← nowEpoch)) do
      let .ok url := OrbBin.HttpClient.parseUrl sn.baseUrl | return false
      try return (← IO.Process.output {cmd := "ping", args := #["-n", "-c", "1", "-W", "1", "--", url.connectHost]}).exitCode == 0
      catch _ => return false
  -- Placement must stay fresh without a client polling the fleet view.
  recordNodeHeartbeats store.rootDir samples observed

/-- Non-terminal jobs per node in Core's ledger. -/
def activeJobsByNode (store : CoreStore) : IO (Array (String × Nat)) := do
  match ← execParamQuery store.missionsDb
      ("SELECT node_id, COUNT(*) FROM remote_node_jobs WHERE state NOT IN " ++
       Orb.States.JobState.finishedSql ++ " GROUP BY node_id;") #[] with
  | .ok rows => return (rows.extract 1 rows.size).map fun row => (cell row 0, ((cell row 1).toNat?).getD 0)
  | .error _ => return #[]

def buildComputeFleetJVal
    (hub? : Option RelayHub)
    (_mc? : Option ManagedComputeStore)
    (fleet : ManagedFleetState)
    (callerUserId? : Option String := none)
    (userSpentTodayCents : UInt64 := 0)
    (userDailyCapCents? : Option UInt64 := none)
    (dataRoot : String := "")
    (nowIso : String := "")
    (store? : Option CoreStore := none)
    (probeDeadlineMs : Nat := 2500)
    (isAdmin : Bool := false)
    (nowSec? : Option UInt64 := none) : IO JVal := do
  let (rnEnabled, staticNodes) ← loadStaticRemoteNodes
  let nowSec ← match nowSec? with
    | some s => pure s
    | none => nowEpoch
  let effIso := if nowIso.isEmpty then formatEpochIso8601Utc nowSec else nowIso
  let mut persistedCordons ← loadPersistedNodeCordons dataRoot
  if let some st := store? then
    if let .ok rows ← execParamQuery st.missionsDb "SELECT node_id FROM node_api_hangs WHERE strikes>=2" #[] then
      persistedCordons := persistedCordons ++ (rows.extract 1 rows.size).map (fun r => cell r 0)
  let probed ← probeAllStaticNodesParallel staticNodes persistedCordons effIso probeDeadlineMs isAdmin
  -- A node that did not answer keeps what its last heartbeat reported.
  let heartbeatCache ← loadNodeHeartbeatCache dataRoot
  let canary ← NativeCanary.load
  let visible := probed.filter fun sample => canary.permitsNode ((sample.fieldStr? "id").getD "") (callerUserId?.getD "")
  let staticItems ← visible.mapM fun sample => do
    let item := NodeLiveness.applyCache heartbeatCache sample nowSec
    let id := (item.fieldStr? "id").getD ""
    if let some owner := (staticNodes.find? (fun n => n.id == id)).bind (·.dedicatedOwner?) then
      if callerUserId? == some owner then
        if let some store := store? then
          return item.setField "launch_block" (.str (← nativeOwnerLaunchBlock store id owner))
    return item
  recordNodeHeartbeats dataRoot probed nowSec
  let jobLoad ← match store? with
    | some store => activeJobsByNode store
    | none => pure #[]
  let visibleMachines :=
    match callerUserId? with
    | none => fleet.machines
    | some uid => fleet.machines.filter (fun m => m.ownerUserId == uid)
  let mut managedItems : Array JVal := #[]
  for m in visibleMachines do
    let isActiveVm :=
      (m.status == "ready" || m.status == "provisioning") &&
      (m.expiresAtSec == (0 : UInt64) || m.expiresAtSec > nowSec)
    if isActiveVm then
      let hubSeen? ← match hub? with
        | some h => getMachineLastSeen? h m.id
        | none => pure none
      -- The persisted poll counts too, so a Core restart does not erase liveness.
      let seenSec? := NodeLiveness.lastSeen hubSeen? m.lastPollSec
      let relayConnected := NodeLiveness.relayConnected seenSec? nowSec
      let nodeStatus := NodeLiveness.managedStatus m.status seenSec? nowSec
      let sizeSpec? := managedSizeSpec? m.provider m.size
      let activeJobs := ((jobLoad.find? (·.1 == s!"managed-{m.id}")).map (·.2)).getD 0
      let ownerKind :=
        if !m.ownerMission.isEmpty then "mission"
        else if m.ownerKind.isEmpty then "user"
        else m.ownerKind
      let lastSeenVal :=
        match seenSec? with
        | some s => JVal.str (formatEpochIso8601Utc s)
        | none => .null
      managedItems := managedItems.push (.obj #[
        ("resource_history", .arr #[]),
        ("id", .str s!"managed-{m.id}"),
        ("display_name", .str m.sandboxName),
        ("machine_id", .str m.id),
        ("name", .str m.sandboxName),
        ("sandbox_name", .str m.sandboxName),
        ("kind", .str "managed"),
        ("provider", .str m.provider),
        ("size", .str m.size),
        ("owner_kind", .str ownerKind),
        ("base_url", .str ""),
        ("token_env", .str ""),
        ("status", .str nodeStatus),
        ("state", .str m.status),
        ("relay_connected", .bool relayConnected),
        ("cordoned", .bool m.cordoned),
        ("owner_mission", .str m.ownerMission),
        ("node_boot_epoch", JVal.uint64 m.nodeBootEpoch),
        ("deletable_at", JVal.uint64 m.deletableAtSec),
        ("spent_cents", JVal.uint64 m.spentCents),
        ("version", .null),
        ("capacity_total", JVal.nat 2),
        ("capacity_available", JVal.nat (if nodeStatus == "online" then 2 else 0)),
        ("active_jobs", JVal.nat activeJobs),
        ("queued_jobs", JVal.nat 0),
        ("cpu_total", match sizeSpec? with | some spec => JVal.nat spec.cpu | none => .null),
        ("mem_total_bytes", match sizeSpec? with
          | some spec => JVal.uint64 (spec.ramGb.toUInt64 * 1024 * 1024 * 1024)
          | none => .null),
        ("mem_available_bytes", .null),
        ("disk_total_bytes", match sizeSpec? with
          | some spec => JVal.uint64 (spec.diskGb.toUInt64 * 1024 * 1024 * 1024)
          | none => .null),
        ("disk_available_bytes", .null),
        ("last_seen", lastSeenVal),
        ("error", .null),
        ("labels", .arr #[.str "managed", .str s!"provider={m.provider}", .str s!"owner={ownerKind}", .str s!"instance={managedMachineInstance m.sandboxName}"])
      ])
  let rawBudget :=
    (OrbBin.Json.parse (renderManagedBudgetJson fleet callerUserId? userSpentTodayCents userDailyCapCents?)).toOption.getD (.obj #[])
  let activeManagedCount := (visibleMachines.filter (fun m => m.status == "ready" || m.status == "provisioning")).size
  -- Unnamed on purpose: Core applies the instance default provider and its fallback
  -- (`chooseManagedProvider`) to `auto-managed`, so this never pins a provider.
  let defaultProvider ← defaultManagedProvider
  let defaultConfigured ← if defaultProvider == managedFallbackProvider then pure false else do
    match ← openProviderSecret dataRoot defaultProvider false true with
    | .ok _ => pure true
    | .error _ => pure false
  let defaultSubTarget := if fleet.boatEnabled || defaultConfigured then "auto-managed" else "auto"
  let budgetFields :=
    match rawBudget with
    | .obj fs =>
      let filtered := fs.filter (fun (k, _) => k != "default_subagent_target" && k != "active_machines")
      filtered ++ #[("default_subagent_target", .str defaultSubTarget), ("default_provider", .str defaultProvider),
        ("active_machines", JVal.nat activeManagedCount)]
    | _ => #[
        ("enabled", .bool fleet.enabled),
        ("boat_enabled", .bool fleet.boatEnabled),
        ("default_subagent_target", .str defaultSubTarget),
        ("default_provider", .str defaultProvider),
        ("active_machines", JVal.nat activeManagedCount),
        ("max_concurrent", JVal.uint64 fleet.maxConcurrent)
      ]
  let remoteLaunch ← buildRemoteLaunchCapabilitiesJVal
  let allNodes := staticItems ++ managedItems
  let sparkConfigured := staticNodes.any (fun n => n.id == "dgx-spark")
  return .obj #[
    ("enabled", .bool (rnEnabled || fleet.enabled)),
    ("remote_nodes_enabled", .bool rnEnabled),
    ("nodes", .arr allNodes),
    ("static_nodes", .arr staticItems),
    ("managed_nodes", .arr managedItems),
    ("recent_jobs", .arr #[]),
    ("spark_offload", .obj #[("configured", .bool sparkConfigured), ("enabled_workspaces", .arr #[])]),
    ("remote_launch", remoteLaunch),
    ("managed_compute", .obj budgetFields)
  ]

/-! ## Boat (`boat.dev`) Provider API Helper & Managed Snapshots Store -/

private def ensureManagedSnapshotsTable (mc : ManagedComputeStore) : IO Unit := do
  discard <| execParamQuery mc.db
    "CREATE TABLE IF NOT EXISTS managed_snapshots (id TEXT PRIMARY KEY, name TEXT NOT NULL, provider TEXT NOT NULL DEFAULT 'boat', source_machine_id TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'ready', size_gb INTEGER NOT NULL DEFAULT 20, created_at TEXT NOT NULL DEFAULT '');" #[]

def getBoatApiKey? (workingDir dataRoot : String) : IO (Option String) := do
  match ← openProviderSecret dataRoot "boat" false true with
  | .ok k =>
    let clean := k.trimAscii.toString
    if !clean.isEmpty then return some clean
  | .error _ => pure ()
  if let some envK ← IO.getEnv "BOAT_API_KEY" then
    let clean := envK.trimAscii.toString
    if !clean.isEmpty then return some clean
  let settingsObj ← readSettingsJson dataRoot
  if let some sk := settingsObj.fieldStr? "boat_api_key" then
    let key32? ← loadPrivateKeyBytes? workingDir dataRoot
    if let .ok dec ← decryptEnvValue key32? sk then
      let clean := dec.trimAscii.toString
      if !clean.isEmpty then return some clean
  return none

def boatApiBaseUrl : IO String := do
  let raw := ((← IO.getEnv "BOAT_API_URL").getD "https://boat.dev/api/v1").trimAscii.toString
  return trimTrailingSlashes raw

/-- Resolve credentials and raw HTTP transport only inside Core; unsupported providers never create fake rows. -/
def resolveManagedProviderTransport (dataRoot provider : String) :
    IO (Except String (ManagedProvider.Declaration × ManagedProvider.Transport)) := do
  let prov := canonicalizeProvider provider
  let some entry := ManagedProvider.declaration? prov (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)
    | return .error "managed_provider_not_implemented"
  let key? ← if prov == "boat" then getBoatApiKey? dataRoot dataRoot
    else do
      match ← openProviderSecret dataRoot prov false true with
      | .ok key => pure (some key)
      | .error _ => pure none
  let some key := key? | return .error (prov ++ "_api_key_not_configured")
  let base := trimTrailingSlashes (((← IO.getEnv entry.apiBaseEnv).getD entry.defaultApiBase).trimAscii.toString)
  return .ok (entry, ManagedProvider.httpTransport base key)

/-- Resolve credentials only inside Core; unsupported providers never create fake rows. -/
def resolveManagedProvider (dataRoot provider : String) : IO (Except String ManagedProvider.Provider) := do
  return (← resolveManagedProviderTransport dataRoot provider).map fun (entry, transport) => entry.create transport

private def managedCatalogProbeKey (dataRoot provider : String) (stamp : UInt64 × UInt64) : String :=
  s!"{dataRoot}\x00{provider}\x00{stamp.1}:{stamp.2}"

private def managedSecretStamp (dataRoot provider : String) : IO (UInt64 × UInt64) := do
  let p := managedSecretPath dataRoot provider
  if !(← p.pathExists) then return (0, 0)
  let iden ← OrbBin.PosixExt.statIdentity p.toString false
  return (iden.mtime, iden.size)

private def ensureManagedProviderProbeTask (cache : ManagedProviderCatalogCache)
    (dataRoot name : String) (secretStamp : UInt64 × UInt64) :
    IO (Task (Except IO.Error CachedManagedProviderObservation)) :=
  cache.mu.atomically do
    let st ← get
    let key := managedCatalogProbeKey dataRoot name secretStamp
    let gen := ((st.generations.find? (·.1 == key)).map Prod.snd).getD 0
    if let some (_, _, existing) := st.inFlight.find? (fun (k, g, _) => k == key && g == gen) then
      return existing
    let prev? := st.entries.find? fun e =>
      e.dataRoot == dataRoot && e.provider == name && e.secretStamp == secretStamp
    let task ← IO.asTask (prio := .dedicated) do
      let resolved : Except String (ManagedProvider.Declaration × ManagedProvider.Transport) ←
        match cache.transportOv?.bind (· name), ManagedProvider.declaration? name (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour) with
        | some tr, some decl => pure (.ok (decl, tr))
        | _, _ => resolveManagedProviderTransport dataRoot name
      let (availJson, obsFields) ← match resolved with
        | .error _ =>
          let fallbackAvail := prev?.map (·.availability) |>.getD
            (ManagedProvider.availabilityJson { status := .unknown, reason := "provider_unconfigured_or_unimplemented" })
          pure (fallbackAvail, prev?.map (·.observedFields) |>.getD #[])
        | .ok (decl, transport) => do
          let size := (decl.sizes[0]?.map (·.name)).getD "small"
          let spec : ManagedProvider.SpawnSpec := { name := "", size, ttlSeconds := 300, idempotencyKey := "" }
          if name == "colab" then
            let nowBefore ← cache.nowMs
            let snapRes ← match ← cache.colabCache.get with
              | some (cStamp, a, n, x) =>
                if cStamp > 0 && nowBefore < cStamp + cache.freshTtlMs && a != .null then
                  pure (.ok (a, n, x))
                else
                  let t ← ManagedProvider.ensureColabRefreshTask cache.colabHub cache.colabCache transport cache.nowMs
                  match ← IO.wait t with
                  | .ok r => pure r
                  | .error _ => pure (.error { status := 503, code := "colab_api_unavailable" })
              | none =>
                let t ← ManagedProvider.ensureColabRefreshTask cache.colabHub cache.colabCache transport cache.nowMs
                match ← IO.wait t with
                | .ok r => pure r
                | .error _ => pure (.error { status := 503, code := "colab_api_unavailable" })
            match snapRes with
            | .ok (accounts, notebooks, accelerators) =>
              pure (ManagedProvider.availabilityJson (ManagedProvider.colabAvailabilityOf spec accounts notebooks accelerators), #[])
            | .error _ =>
              let fallbackAvail := prev?.map (·.availability) |>.getD
                (ManagedProvider.availabilityJson { status := .unknown, reason := "provider_availability_unavailable" })
              pure (fallbackAvail, #[])
          else
            let provider := decl.create transport
            match ← provider.availability spec with
            | .ok value =>
              let fields ← if name == "leanci" then
                  ManagedProvider.catalogFieldsObserved "leanci" transport
                else pure #[]
              pure (ManagedProvider.availabilityJson value, fields)
            | .error _ =>
              let fallbackAvail := prev?.map (·.availability) |>.getD
                (ManagedProvider.availabilityJson { status := .unknown, reason := "provider_availability_unavailable" })
              pure (fallbackAvail, prev?.map (·.observedFields) |>.getD #[])
      let doneMs := max 1 (← cache.nowMs)
      let obs : CachedManagedProviderObservation := {
        dataRoot, provider := name, secretStamp, fetchedMs := doneMs
        availability := availJson, observedFields := obsFields
      }
      cache.mu.atomically do
        let cur ← get
        let cleared := cur.inFlight.filter fun (k, g, _) => !(k == key && g == gen)
        let curGen := ((cur.generations.find? (·.1 == key)).map Prod.snd).getD 0
        if curGen == gen then
          let others := cur.entries.filter fun e => !(e.dataRoot == dataRoot && e.provider == name)
          set { cur with entries := others.push obs, inFlight := cleared }
        else
          set { cur with inFlight := cleared }
      return obs
    set { st with inFlight := st.inFlight.push (key, gen, task) }
    return task

/-- One live catalog projection for REST and MCP. Availability never writes a toggle.
    Uses `ManagedProviderCatalogCache` (`60s` SWR + singleflight `IO.asTask`) unless an explicit
    test `override?` provider is supplied. -/
def loadManagedProviderCatalog (mc : ManagedComputeStore) (dataRoot : String)
    (fleet : ManagedFleetState) (isAdmin : Bool) (prefs : Array (String × Bool))
    (override? : Option ManagedProvider.Provider := none)
    (cache : ManagedProviderCatalogCache := globalManagedProviderCatalogCache) :
    IO (Except String JVal) := do
  let .ok disabled ← ManagedProviderSettings.disabled mc
    | return .error "managed_provider_settings_unavailable"
  let mut configured : Array String := #[]
  for name in knownProviders do
    if (cache.transportOv?.bind (· name)).isSome then
      configured := configured.push name
    else if let .ok _ ← openProviderSecret dataRoot name false true then
      configured := configured.push name
  if let some overrideProv := override? then
    let probeTasks ← knownProviders.mapM fun name => IO.asTask do
      let resolved : Except String ManagedProvider.Provider :=
        if overrideProv.name == name then .ok overrideProv else .error "mock_provider_unconfigured"
      let observed : ManagedProvider.Availability ← match resolved with
        | .error _ => pure { status := .unknown, reason := "provider_unconfigured_or_unimplemented" }
        | .ok provider => do
          let size := ((ManagedProvider.declaration? name).bind (·.sizes[0]?)).map (·.name) |>.getD "small"
          match ← provider.availability { name := "", size, ttlSeconds := 300, idempotencyKey := "" } with
          | .ok value => pure value
          | .error _ => pure { status := .unknown, reason := "provider_availability_unavailable" }
      return (name, ManagedProvider.availabilityJson observed)
    let observations := probeTasks.map fun t => match t.get with
      | .ok pair => pair
      | .error _ => ("", ManagedProvider.availabilityJson { status := .unknown, reason := "provider_availability_unavailable" })
    match OrbBin.Json.parse (renderManagedProvidersJson fleet isAdmin prefs configured disabled observations (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)) with
    | .ok value =>
      let instanceDefault ← defaultManagedProvider
      let value : JVal := match value with
        | .arr items => JVal.arr (items.map fun (item : JVal) =>
            item.setField "is_default" (.bool (item.fieldStr? "provider" == some instanceDefault)))
        | other => other
      let supports ← overrideProv.supportsExtend
      return .ok <| match value with
        | .arr items => JVal.arr (items.map fun (item : JVal) =>
            if item.fieldStr? "provider" == some overrideProv.name then
              item.setField "supports_extend" (.bool supports)
            else item)
        | other => other
    | .error _ => return .error "managed_provider_catalog_invalid"
  let now ← cache.nowMs
  let unconfiguredJson :=
    ManagedProvider.availabilityJson { status := .unknown, reason := "provider_unconfigured_or_unimplemented" }
  let unavailableJson :=
    ManagedProvider.availabilityJson { status := .unknown, reason := "provider_availability_unavailable" }
  let mut readyObs : Array (String × JVal × Array (String × JVal)) := #[]
  let mut coldTasks : Array (String × Task (Except IO.Error CachedManagedProviderObservation)) := #[]
  for name in knownProviders do
    let resolvable ←
      if configured.contains name then pure true
      else if name == "boat" then (·.isSome) <$> getBoatApiKey? dataRoot dataRoot
      else pure false
    if !resolvable then
      readyObs := readyObs.push (name, unconfiguredJson, #[])
    else
      let stamp ← managedSecretStamp dataRoot name
      let cached? ← cache.mu.atomically do
        return (← get).entries.find? fun e =>
          e.dataRoot == dataRoot && e.provider == name && e.secretStamp == stamp
      match cached? with
      | some hit =>
        if hit.fetchedMs == 0 || now ≥ hit.fetchedMs + cache.freshTtlMs then
          discard <| ensureManagedProviderProbeTask cache dataRoot name stamp
        readyObs := readyObs.push (name, hit.availability, hit.observedFields)
      | none =>
        let t ← ensureManagedProviderProbeTask cache dataRoot name stamp
        coldTasks := coldTasks.push (name, t)
  for (name, t) in coldTasks do
    match ← IO.wait t with
    | .ok obs => readyObs := readyObs.push (name, obs.availability, obs.observedFields)
    | .error _ => readyObs := readyObs.push (name, unavailableJson, #[])
  let observations := knownProviders.map fun name =>
    match readyObs.find? (fun (n, _, _) => n == name) with
    | some (_, avail, _) => (name, avail)
    | none => (name, unavailableJson)
  match OrbBin.Json.parse (renderManagedProvidersJson fleet isAdmin prefs configured disabled observations (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)) with
  | .ok value =>
    let instanceDefault ← defaultManagedProvider
    let value : JVal := match value with
      | .arr items => JVal.arr (items.map fun (item : JVal) =>
          let name := (item.fieldStr? "provider").getD ""
          let withDefault : JVal := item.setField "is_default" (.bool (name == instanceDefault))
          let extra := ((readyObs.find? (fun (n, _, _) => n == name)).map (·.2.2)).getD #[]
          extra.foldl (fun (acc : JVal) (k, v) => acc.setField k v) withDefault)
      | other => other
    return .ok value
  | .error _ => return .error "managed_provider_catalog_invalid"

def resolveManagedSpawnSize (provider : String) (args : JVal)
    (catalog : JVal := .null) : Except String String := do
  let prov := canonicalizeProvider provider
  if (ManagedProvider.declaration? prov).isNone then throw "managed_provider_not_implemented"
  let item := ((catalog.asArr?).getD #[]).find? (·.fieldStr? "provider" == some prov)
  let sizes := ((item.getD (.obj (ManagedProvider.catalogFields prov))).fieldArr? "sizes").getD #[]
  let mut cpu := 0
  let mut ram := 0
  for field in #["cpu", "ram_gb"] do
    if (args.field? field).isSome then
      let some value := args.fieldNat? field | throw ("invalid_" ++ field)
      if value == 0 then throw ("invalid_" ++ field)
      if field == "cpu" then cpu := value else ram := value
  let fits : JVal → Bool := fun size =>
    (size.fieldNat? "cpu").getD 0 ≥ cpu && (size.fieldNat? "ram_gb").getD 0 ≥ ram
  let requestedArch ← match (args.fieldStr? "arch").map (·.trimAscii.toString.toLower) with
    | none | some "" | some "x86_64" | some "amd64" => pure "x86_64"
    | some "aarch64" | some "arm64" => pure "aarch64"
    | some _ => throw "invalid_arch"
  if let some requested := args.fieldStr? "size" then
    let size := requested.trimAscii.toString.toLower
    let some shape := sizes.find? (·.fieldStr? "size" == some size)
      | throw "provider_invalid_size"
    if (args.fieldStr? "arch").isSome && (shape.fieldStr? "arch").getD "x86_64" != requestedArch then
      throw "managed_size_arch_mismatch"
    if !fits shape then throw "managed_size_below_requirements"
    return size
  if (args.field? "size").isSome then throw "provider_invalid_size"
  let archSizes := sizes.filter fun shape => (shape.fieldStr? "arch").getD "x86_64" == requestedArch
  if cpu == 0 && ram == 0 then
    let some size := (archSizes[0]?).bind (·.fieldStr? "size") | throw "provider_invalid_size"
    return size
  let candidates := archSizes.filter fits
  let selected := candidates.foldl (fun best shape => match best with
    | none => some shape
    | some current =>
      let cpu := (shape.fieldNat? "cpu").getD 0
      let currentCpu := (current.fieldNat? "cpu").getD 0
      if cpu < currentCpu || (cpu == currentCpu &&
          (shape.fieldNat? "ram_gb").getD 0 < (current.fieldNat? "ram_gb").getD 0) then some shape
      else best) (none : Option JVal)
  let some size := selected.bind (·.fieldStr? "size") | throw "managed_size_unavailable"
  return size

/-- `auto-managed[:provider][:size]` as written: the provider and the size the caller
    named, if any. An unnamed provider is decided by `chooseManagedProvider`, an unnamed
    size by the chosen provider's catalog. -/
def parseAutoManagedTarget (target : String) : Except String (Option String × Option String) := do
  match target.trimAscii.toString.toLower.splitOn ":" with
  | ["auto-managed"] => pure (none, none)
  | ["auto-managed", value] =>
    if value.isEmpty then throw "invalid_managed_target"
    if isKnownProvider value then pure (some (canonicalizeProvider value), none)
    else pure (none, some value)
  | ["auto-managed", provider, size] =>
    if !isKnownProvider provider || size.isEmpty then throw "invalid_managed_target"
    pure (some (canonicalizeProvider provider), some size)
  | _ => throw "invalid_managed_target"

def loadManagedBootstrapConfig : IO (Except String ManagedProvisioning.BootstrapConfig) := do
  let coreUrl := (← IO.getEnv "SANDBOXED_MANAGED_CORE_URL").getD
    ((← IO.getEnv "SANDBOXED_PUBLIC_URL").getD "")
  let configuredPath := (← IO.getEnv "ORB_NODE_PROVISION_SCRIPT").getD "/usr/local/lib/orb/orb-node-provision.sh"
  for path in #[configuredPath, "scripts/orb-node-provision.sh"] do
    if let .ok script ← (IO.FS.readFile path).toBaseIO then
      if !script.trimAscii.toString.isEmpty then
        return .ok { coreUrl := coreUrl.trimAscii.toString, script }
  return .error "managed_bootstrap_script_missing"

def quoteManagedSpawnCents (provider size : String) (ttlMinutes : UInt64)
    (override? : Option ManagedProvider.Provider := none)
    (rate : UInt64 := OrbCore.ManagedProvider.leanciDefaultMilliCentsPerVcpuHour) : Except String UInt64 := do
  let quote := match ManagedProvider.declaration? provider rate with
    | some entry => entry.quoteCents size ttlMinutes
    | none => match override? with
      | some p => if p.name == provider then p.quoteCents size ttlMinutes
        else .error { code := "managed_provider_unavailable" }
      | none => .error { code := "managed_provider_not_implemented" }
  match quote with
  | .ok cents => return cents
  | .error e => throw e.code

/-- Saved snapshots of one project, from the provider's own list. -/
def projectSnapshotEntries (store : CoreStore) (provider : ManagedProvider.Provider) (project : String) :
    IO (Except String (Array ManagedSnapshotCatalog.Entry)) := do
  let inventory ← match ← provider.listSnapshots with
    | .ok items => pure items
    | .error e => return .error s!"managed_snapshot_list_failed:{e.code}:{e.status}"
  let registry ← match ← (IO.FS.readFile s!"{store.rootDir}/managed_snapshots.json").toBaseIO with
    | .ok raw => pure (ManagedSnapshotCatalog.parseLegacyRegistry raw)
    | .error _ => pure #[]
  let known ← match ← execParamQuery store.missionsDb
      "SELECT DISTINCT project FROM missions WHERE COALESCE(project,'')<>'';" #[] with
    | .ok rows => pure ((rows.extract 1 rows.size).map (cell · 0))
    | .error _ => pure #[]
  return .ok (ManagedSnapshotCatalog.visible inventory registry (known ++ registry.map (·.project)) project)

def resolveProjectSnapshot (store : CoreStore) (provider : ManagedProvider.Provider)
    (project requested : String) : IO (Except String String) := do
  if project.trimAscii.toString.isEmpty then return .error "managed_snapshot_requires_project"
  match ← projectSnapshotEntries store provider project with
  | .error e => return .error e
  | .ok entries => return ManagedSnapshotCatalog.resolve entries requested

/-- Save a running machine as a snapshot of `project`. The provider name carries
    the project, so the snapshot is listed, restored and deleted only inside it. -/
def saveProjectSnapshot (store : CoreStore) (provider : ManagedProvider.Provider)
    (project : String) (machine : ManagedMachine) (label : String) :
    IO (Except String ManagedSnapshotCatalog.Entry) := do
  let suffix := ((← newUuidV4).take 4).toString
  let name ← match ManagedSnapshotCatalog.newName project label suffix with
    | .ok n => pure n
    | .error e => return .error e
  let existing ← match ← projectSnapshotEntries store provider project with
    | .ok entries => pure entries
    | .error e => return .error e
  if ManagedSnapshotCatalog.labelTaken existing label then return .error "managed_snapshot_label_exists"
  -- Remove this VM's own credential files and flush. A snapshot that might
  -- still carry them is not taken.
  match ← provider.exec machine.effectiveProviderId ManagedSnapshotCatalog.preSaveCommand 30 with
  | .error _ => return .error "managed_snapshot_scrub_failed"
  | .ok reply =>
    let code := (reply.fieldInt? "exitCode").orElse (fun _ => reply.fieldInt? "exit_code")
      |>.orElse (fun _ => reply.fieldInt? "code")
    if code.any (· != 0) then return .error "managed_snapshot_scrub_failed"
  if let .error e ← provider.saveSnapshot machine.effectiveProviderId name then
    return .error s!"managed_snapshot_save_failed:{e.code}:{e.status}"
  let (status, sizeBytes) ← match ← provider.getSnapshot name with
    | .ok snap => pure (snap.status, snap.sizeBytes)
    | .error _ => pure ("saving", none)
  return .ok {
    name
    label := ManagedSnapshotCatalog.slug label 32
    project := ManagedSnapshotCatalog.slug project
    status
    sizeBytes
  }

/-- Delete one snapshot of `project`, named by provider name or label. A name
    outside the project is not found, whatever the provider holds. -/
def deleteProjectSnapshot (store : CoreStore) (provider : ManagedProvider.Provider)
    (project requested : String) : IO (Except String String) := do
  if project.trimAscii.toString.isEmpty then return .error "managed_snapshot_requires_project"
  let entries ← match ← projectSnapshotEntries store provider project with
    | .ok entries => pure entries
    | .error e => return .error e
  let name ← match ManagedSnapshotCatalog.resolveForDelete entries requested with
    | .ok n => pure n
    | .error e => return .error e
  match ← provider.deleteSnapshot name with
  | .ok () => return .ok name
  | .error e => return .error s!"managed_snapshot_delete_failed:{e.code}:{e.status}"

/-- The provider idempotency key of a spawn: the caller's key scoped to its owner. -/
def scopedManagedRequestKey (ownerUserId ownerMission key : String) : String :=
  bytesToHexLower (sha256Bytes (renderCompact (.arr #[.str ownerUserId, .str ownerMission, .str key])).toUTF8)

/-- Everything a configured spawn decides before it reserves or rents: the
    provider and bootstrap configuration, the image or resolved snapshot, and the
    provider request. Shared by the spawn itself and its synchronous preflight. -/
def prepareConfiguredManagedSpawn (dataRoot : String) (machine : ManagedMachine) (args : JVal)
    (idempotencyKey : String := "")
    (override? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none)
    (resolvedSnapshot : String := "") :
    IO (Except String (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig × ManagedProvider.SpawnSpec)) := do
  let (provider, bootstrap) ← match override? with
    | some pair => pure pair
    | none => do
      let .ok provider ← resolveManagedProvider dataRoot machine.provider
        | return .error "managed_provider_unavailable"
      let .ok bootstrap ← loadManagedBootstrapConfig
        | return .error "managed_bootstrap_configuration_unavailable"
      pure (provider, bootstrap)
  let requestedSnapshot := (args.fieldStr? "from_snapshot").orElse (fun _ => args.fieldStr? "managed_from_snapshot")
    |>.getD ""
  -- A caller-supplied label never reaches the provider. Only a name the entry point
  -- resolved inside the caller's own project (`resolveProjectSnapshot`) is restored.
  if !requestedSnapshot.trimAscii.toString.isEmpty && resolvedSnapshot.isEmpty then
    return .error "managed_snapshot_scope_unresolved"
  let baseImage := (args.fieldStr? "image").getD "orb-node-base"
  if resolvedSnapshot.isEmpty && baseImage != "orb-node-base" && baseImage != "provider-default" then
    return .error "managed_image_not_allowlisted"
  let fromImage := if resolvedSnapshot.isEmpty then baseImage else resolvedSnapshot
  let key := if idempotencyKey.isEmpty then
    ((args.fieldStr? "idempotency_key").filter (!·.isEmpty)).getD machine.id
    else idempotencyKey
  let scopedKey := scopedManagedRequestKey machine.ownerUserId machine.ownerMission key
  let spec : ManagedProvider.SpawnSpec := {
    name := machine.sandboxName
    size := machine.size
    ttlSeconds := machine.ttlMinutes * 60
    idempotencyKey := scopedKey
    fromSnapshot := fromImage
    repo := (args.fieldStr? "repo").getD ""
    memoryMiB := args.fieldUInt64? "memory_mib"
  }
  return .ok (provider, bootstrap, spec)

/-- Refuse, before a receipt is accepted, what the spawn would refuse without
    renting: bad configuration, an unlisted image, a disabled provider, no capacity. -/
def preflightConfiguredManagedSpawn (mc : ManagedComputeStore) (dataRoot : String)
    (fleet : ManagedFleetState) (machine : ManagedMachine) (args : JVal)
    (override? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none)
    (resolvedSnapshot : String := "") : IO (Except String Unit) := do
  match ← prepareConfiguredManagedSpawn dataRoot machine args "" override? resolvedSnapshot with
  | .error e => return .error e
  | .ok (provider, _, spec) => ManagedProvisioning.preflightAvailability mc fleet provider spec

/-- A spawn request's size against the provider's live catalog (the declared one
    when `observe` is off, as under a test provider). -/
def resolveObservedSpawnSize (dataRoot provider : String) (args : JVal) (observe : Bool := true) :
    IO (Except String String) := do
  let prov := canonicalizeProvider provider
  let declared := JVal.arr #[.obj (#[("provider", .str prov)] ++ ManagedProvider.catalogFields prov (rate := (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)))]
  let catalog ← if observe then observeManagedProviderCatalog dataRoot declared else pure declared
  return resolveManagedSpawnSize prov args catalog

/-- Why `provider` cannot take this spawn now, or `none` when it can: the refusal
    `chooseManagedProvider` asks for. Read-only: nothing is reserved or rented. Covers
    the user's opt-in, the size and quote, spend and concurrency admission, the
    provider's configuration and operator toggle, and its live capacity. -/
def managedSpawnRefusal (mc : ManagedComputeStore) (dataRoot : String) (fleet : ManagedFleetState)
    (prefs : Array (String × Bool)) (ownerUserId provider : String) (args : JVal)
    (userSpentTodayCents : UInt64 := 0) (userDailyCapCents? : Option UInt64 := none)
    (override? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none) :
    IO (Option String) := do
  if !isUserManagedProviderEnabled prefs provider then return some "provider_disabled_for_user"
  -- lean.ci holds at most `leanciMaxConcurrent` machines of this instance.
  if provider == "leanci" && (fleet.machines.filter (fun m => m.provider == "leanci" &&
      (m.status == "ready" || m.status == "provisioning"))).size.toUInt64 ≥ (← leanciMaxConcurrent) then
    return some "default_provider_at_capacity"
  -- A test provider stands for exactly one provider; any other is not configured.
  if let some pair := override? then
    if pair.1.name != provider then return some "managed_provider_unavailable"
  let size ← match ← resolveObservedSpawnSize dataRoot provider args override?.isNone with
    | .ok size => pure size
    | .error e => return some e
  let ttl := (args.fieldUInt64? "ttl_minutes").getD 60
  let quote ← match quoteManagedSpawnCents provider size ttl (override?.map Prod.fst) (rate := (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)) with
    | .ok cents => pure cents
    | .error e => return some e
  let denied := admitManagedSpawnMultiUser fleet quote userSpentTodayCents userDailyCapCents? ttl.toUInt32
  if denied == 2 then return some "managed_user_spend_cap_exceeded"
  if denied != 0 then return some "managed_spawn_rejected"
  let probe : ManagedMachine := {
    id := "provider-probe", sandboxName := "provider-probe", provider, size, ttlMinutes := ttl, ownerUserId
  }
  match ← preflightConfiguredManagedSpawn mc dataRoot fleet probe args override? with
  | .ok () => return none
  | .error e => return some e

/-- REST, MCP and automatic placement share admission, provider create, guest
    installation, enrollment, relay readiness, and failure cleanup. -/
def spawnConfiguredManagedWorker (mc : ManagedComputeStore) (dataRoot : String)
    (fleet : ManagedFleetState) (machine : ManagedMachine) (args : JVal)
    (idempotencyKey : String := "")
    (override? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none)
    (userAdmission? : Option ManagedUserAdmission := none)
    (resolvedSnapshot : String := "")
    (forkOfProviderId : String := "")
    (mayFallBack : Bool := false) :
    IO (Except String ManagedProvisioning.SpawnResult) := do
  match ← prepareConfiguredManagedSpawn dataRoot machine args idempotencyKey override? resolvedSnapshot with
  | .error e => return .error e
  | .ok (provider, bootstrap, spec) =>
    -- A size lean.ci cannot boot now waits in its queue (`max_wait_minutes`); one
    -- Boat can match waits only briefly when the request may move to Boat.
    let wait ← ManagedProvisioning.capacityWaitOf args spec mayFallBack
    -- A fork is a spawn whose disk comes from a running machine: the same
    -- reservation, admission, bootstrap and readiness rules apply to it.
    let provider := if forkOfProviderId.isEmpty then provider else
      { provider with spawn := fun forkSpec => provider.fork forkOfProviderId forkSpec }
    ManagedProvisioning.spawnManagedWorker mc fleet machine provider spec bootstrap {} userAdmission? wait

/-- Reconcile only Core-owned records against a complete provider list. Exact
    names repair pre-cutover bindings; known IDs and boot epochs fence stale lists.
    Provider readiness never substitutes for an authenticated relay poll. -/
def reconcileManagedProviderInventory (mc : ManagedComputeStore) (providerName servicePrefix : String)
    (inventory : Array ManagedProvider.Machine) (nowEpoch : UInt64) : IO (Except String JVal) := do
  let .ok fleet ← loadManagedFleet mc false false 0 0 100 | return .error "managed_inventory_read_failed"
  let completeNames := inventory.all (fun remote => !remote.name.trimAscii.toString.isEmpty)
  let mut backfilled : Array JVal := #[]
  let mut stopped : Array JVal := #[]
  let mut closed : Array JVal := #[]
  let mut ambiguous : Array JVal := #[]
  let mut missing : Array JVal := #[]
  for m in fleet.machines do
    if canonicalizeProvider m.provider != providerName then continue
    let canonicalName := servicePrefix ++ m.id
    let ownRecordedName := !m.sandboxName.isEmpty && m.sandboxName.startsWith servicePrefix
    let candidates := inventory.filter fun remote =>
      if !m.providerId.isEmpty then remote.providerId == m.providerId
      else remote.name == canonicalName || (ownRecordedName && remote.name == m.sandboxName)
    let candidates := candidates.foldl (fun acc remote =>
      if acc.any (fun other => other.providerId == remote.providerId) then acc else acc.push remote)
      (#[] : Array ManagedProvider.Machine)
    if candidates.size > 1 then
      ambiguous := ambiguous.push (.str m.id)
      continue
    if let some remote := candidates[0]? then
      if m.providerId.isEmpty then
        if let .error _ ← backfillManagedProviderIdentity mc m.id providerName remote.providerId then
          ambiguous := ambiguous.push (.str m.id)
          continue
        backfilled := backfilled.push (.str m.id)
      let .ok observed := observeProviderPayload providerName m.id 200 (.obj #[("state", .str remote.state)])
        | continue
      let observed := { observed with expectedProviderId? := some remote.providerId, expectedBootEpoch? := some m.nodeBootEpoch }
      if observed.observedStatus == "stopped" && (m.status == "ready" ||
          (observed.retainedArchived && (m.status == "destroyed" || m.status == "provisioning"))) then
        if (← applyProviderObservation mc observed nowEpoch 0 1).isOk then stopped := stopped.push (.str m.id)
      else if observed.orphaned then
        if (← applyProviderObservation mc observed nowEpoch 0 1).isOk then closed := closed.push (.str m.id)
    else
      missing := missing.push (.str m.id)
      -- A timed-out, unbound reservation with no matching sandbox can close
      -- locally. Unknown legacy names remain visible for operator investigation.
      if completeNames && m.providerId.isEmpty && m.status == "provisioning" && m.createdAtSec > 0 &&
          !inventory.any (fun remote => remote.name == m.sandboxName) &&
          nowEpoch ≥ m.createdAtSec + 360 then
        let observed : ProviderObservation := {
          provider := providerName, machineId := m.id, observedStatus := "destroyed", orphaned := true,
          expectedProviderId? := some "", expectedBootEpoch? := some m.nodeBootEpoch
        }
        if (← applyProviderObservation mc observed nowEpoch 0 1).isOk then closed := closed.push (.str m.id)
  return .ok (.obj #[("backfilled", .arr backfilled), ("stopped", .arr stopped),
    ("closed", .arr closed), ("ambiguous", .arr ambiguous), ("missing", .arr missing)])

def boatInventoryNeeded (fleet : ManagedFleetState) (checkedDestroyed : Array String) : Bool :=
  fleet.boatEnabled || fleet.machines.any (fun m => canonicalizeProvider m.provider == "boat" &&
    (m.status != "destroyed" || !checkedDestroyed.contains m.id))

def reconcileConfiguredBoatInventory (mc : ManagedComputeStore) (dataRoot : String)
    (nowEpoch : UInt64) (override? : Option ManagedProvider.Provider := none) : IO (Except String JVal) := do
  let provider ← match override? with
    | some p => pure p
    | none => do
      let .ok p ← resolveManagedProvider dataRoot "boat" | return .error "boat_provider_unavailable"
      pure p
  if provider.name != "boat" then return .error "managed_provider_mismatch"
  let .ok inventory ← provider.list | return .error "boat_inventory_unavailable"
  reconcileManagedProviderInventory mc "boat" (← managedSandboxNamePrefix) inventory nowEpoch

structure ManagedLifecycleContext where
  store : CoreStore
  fleet : ManagedFleetState := {}
  override? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none

def loadManagedUserAdmission (store : CoreStore) (userId : String) (nowEpoch : UInt64) :
    IO (Except String (Option ManagedUserAdmission)) := do
  if userId.isEmpty then return .ok none
  -- User ids are not secrets; naming the missing one makes a stale owner diagnosable.
  let some user ← getUserById? store userId | return .error s!"managed_user_missing:{userId}"
  if user.disabled then return .error s!"managed_user_disabled:{userId}"
  let (inf, cmp) ← getUserSpentTodayCents store userId (formatEpochIso8601Utc nowEpoch |>.take 10 |>.toString)
  return .ok (managedUserAdmissionOf user.role user.dailySpendCapCents? inf cmp (← memberMaxMachines))

/-- Pre-cutover rows carry a tenant label (for example `prod`) instead of a user id.
    Where the owning mission names a real user, adopt it. Rows whose mission has no
    such owner are left as they are; nothing is guessed. Idempotent. -/
def repairManagedMachineOwners (store : CoreStore) (mc : ManagedComputeStore) : IO Nat := do
  let .ok owners ← execParamQuery mc.db
      "SELECT DISTINCT owner_user_id FROM managed_machines WHERE owner_user_id<>'';" #[] | return 0
  let mut repaired := 0
  for i in [1:owners.size] do
    let stale := cell owners[i]! 0
    if (← getUserById? store stale).isSome then continue
    let .ok machines ← execParamQuery mc.db
        "SELECT id,owner_mission FROM managed_machines WHERE owner_user_id=?1 AND owner_mission<>'';" #[stale] | continue
    for j in [1:machines.size] do
      let machineId := cell machines[j]! 0
      let .ok missionRows ← execParamQuery store.missionsDb
          "SELECT COALESCE(owner_user_id,'') FROM missions WHERE id=?1;" #[cell machines[j]! 1] | continue
      if missionRows.size < 2 then continue
      let owner := cell missionRows[1]! 0
      if owner.isEmpty || owner == stale || (← getUserById? store owner).isNone then continue
      if let .ok _ ← execParamQuery mc.db
          "UPDATE managed_machines SET owner_user_id=?2 WHERE id=?1 AND owner_user_id=?3;" #[machineId, owner, stale] then
        discard <| execParamQuery mc.db
          "UPDATE managed_cost_reservations SET owner_user_id=?2 WHERE machine_id=?1 AND owner_user_id=?3;" #[machineId, owner, stale]
        repaired := repaired + 1
  return repaired

private def managedLifecycleResult (m : ManagedMachine) (leanciRate : UInt64 := OrbCore.ManagedProvider.leanciDefaultMilliCentsPerVcpuHour) : JVal :=
  .obj #[("ok", .bool true), ("id", .str m.id), ("state", .str m.status),
    ("machine", (OrbBin.Json.parse (renderManagedMachineItemJson m leanciRate)).toOption.getD .null)]

/-- One lifecycle implementation for REST and MCP. A resume is not committed
    until the successor's authenticated first poll; provider failures propagate. -/
def runConfiguredManagedLifecycle (mc : ManagedComputeStore) (ctx : ManagedLifecycleContext)
    (machineId action : String) (nowEpoch : UInt64) (args : JVal := .obj #[])
    (retryKey : String := "") : IO (Except String JVal) := do
  let some (m, slice) ← getManagedMachine? mc machineId | return .error "managed_machine_missing"
  let ttl := (args.fieldUInt64? "ttl_minutes").getD 60
  let resumeKey ← if action == "resume" then do
      let rawKey ← if !retryKey.isEmpty then pure retryKey else
        match (args.fieldStr? "idempotency_key").filter (!·.isEmpty) with
        | some key => pure key
        | none => newUuidV4
      pure (bytesToHexLower (sha256Bytes (renderCompact (.arr #[.str "managed-resume", .str m.id, .str m.ownerUserId, .str rawKey])).toUTF8))
    else pure ""
  if action == "resume" then
    match ← ManagedProvisioning.replayManagedResume mc machineId resumeKey ttl with
    | .error e => return .error e
    | .ok (some current) => return .ok (managedLifecycleResult current (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))
    | .ok none => pure ()
  -- Per-profile lifecycle capabilities fence ARM64 profiles before provider-wide capabilities.
  if m.provider == "leanci" then
    if action == "extend" && !ManagedProvider.leanciProfileSupportsExtend m.size then
      return .error "managed_provider_extend_unsupported"
    if (action == "stop" || action == "resume") && !ManagedProvider.leanciProfileSupportsStopResume m.size then
      return .error "managed_provider_stop_resume_unsupported"
  -- An injected provider (tests) declares its own abilities; the registry gates real ones
  -- that cannot discover stop/resume dynamically.
  if ctx.override?.isNone then
    if let some entry := ManagedProvider.declaration? m.provider then
      if (action == "stop" || action == "resume") && !entry.supportsStopResume && m.provider != "leanci" then
        return .error "managed_provider_stop_resume_unsupported"
  let provider ← match ctx.override? with
    | some pair => pure pair.1
    | none => do
      -- An unconfigured provider that declares no extension or stop/resume cannot discover one either.
      let .ok p ← resolveManagedProvider ctx.store.rootDir m.provider
        | return .error (if action == "extend" && (ManagedProvider.declaration? m.provider).any (!·.supportsExtend)
            then "managed_provider_extend_unsupported"
          else if (action == "stop" || action == "resume") && (ManagedProvider.declaration? m.provider).any (!·.supportsStopResume)
            then "managed_provider_stop_resume_unsupported"
          else "managed_provider_unavailable")
      pure p
  if provider.name != m.provider then return .error "managed_provider_mismatch"
  -- The provider itself says whether it extends or stops/resumes now: declared for most, discovered for lean.ci.
  if action == "extend" && !(← provider.supportsExtend) then return .error "managed_provider_extend_unsupported"
  if (action == "stop" || action == "resume") && ctx.override?.isNone && !(← provider.supportsStopResume) then
    return .error "managed_provider_stop_resume_unsupported"
  if action == "extend" then
    let budget ← match ← loadManagedUserAdmission ctx.store m.ownerUserId nowEpoch with
      | .ok value => pure value
      | .error e => return .error e
    let .ok fleet ← loadManagedFleet mc ctx.fleet.enabled ctx.fleet.boatEnabled ctx.fleet.dailyCapCents
        ctx.fleet.spentTodayCents ctx.fleet.maxConcurrent | return .error "managed_fleet_read_failed"
    let rawKey ← if !retryKey.isEmpty then pure retryKey else
      match (args.fieldStr? "idempotency_key").filter (!·.isEmpty) with
      | some key => pure key
      | none => newUuidV4
    let key := bytesToHexLower (sha256Bytes (renderCompact (.arr #[.str "managed-extend",.str m.id,.str m.ownerUserId,.str rawKey])).toUTF8)
    let .ok minutes := ManagedTtl.extensionMinutes args | return .error "managed_extension_invalid"
    match ← ManagedTtl.extendWorker mc fleet provider m.id key minutes nowEpoch budget with
    | .ok updated => return .ok (managedLifecycleResult updated (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))
    | .error e => return .error e
  if action == "resume" then
    if provider.name == "boat" then
      if m.providerId.isEmpty then
        let .ok _ ← reconcileConfiguredBoatInventory mc ctx.store.rootDir nowEpoch (some provider)
          | return .error "boat_inventory_reconciliation_failed"
      let some (observedMachine, _) ← getManagedMachine? mc machineId | return .error "managed_machine_missing"
      if observedMachine.providerId.isEmpty then return .error "managed_provider_identity_pending"
      if !observedMachine.providerId.isEmpty then
        let observation ← match ← provider.get observedMachine.providerId with
          | .ok remote =>
            if remote.providerId != observedMachine.providerId then return .error "stale_provider_identity"
            pure (observeProviderPayload "boat" machineId 200 (.obj #[("state", .str remote.state)]))
          | .error e =>
            if e.status != 404 then return .error e.code
            pure (observeProviderPayload "boat" machineId 404 .null)
        let .ok observation := observation | return .error "boat_observation_invalid"
        let .ok _ ← applyProviderObservation mc { observation with
            expectedProviderId? := some observedMachine.providerId,
            expectedBootEpoch? := some observedMachine.nodeBootEpoch } nowEpoch 0 1
          | return .error "boat_observation_commit_failed"
    let some (m, _) ← getManagedMachine? mc machineId | return .error "managed_machine_missing"
    let bootstrap ← match ctx.override? with
      | some pair => pure pair.2
      | none => do
        let .ok cfg ← loadManagedBootstrapConfig | return .error "managed_bootstrap_configuration_unavailable"
        pure cfg
    let budget ← match ← loadManagedUserAdmission ctx.store m.ownerUserId nowEpoch with
      | .ok value => pure value
      | .error e => return .error e
    let fleet ← match ← loadManagedFleet mc ctx.fleet.enabled ctx.fleet.boatEnabled
        ctx.fleet.dailyCapCents ctx.fleet.spentTodayCents ctx.fleet.maxConcurrent with
      | .ok f => pure f
      | .error e => return .error e
    match ← ManagedProvisioning.resumeManagedWorker mc fleet m.id resumeKey ttl provider bootstrap {} budget with
    | .error e => return .error e
    | .ok ready => return .ok (managedLifecycleResult ready (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))
  let op ← if action == "stop" then pure (Orb.ManagedNode.VmOp.encode .stop)
    else if action == "destroy" then pure (Orb.ManagedNode.VmOp.encode .destroy)
    else return .error "managed_lifecycle_bootstrap_not_implemented"
  if slice.phaseCode == 2 && m.status == "provisioning" then return .error "managed_resume_pending"
  if Orb.ManagedNode.verifyVmLifecycleAdmit slice.phaseCode op 0 1
      slice.nodeBootEpoch slice.nodeBootEpoch nowEpoch slice.deletableAt != 1 then
    return .error "vm_lifecycle_rejected"
  if slice.phaseCode == 0 && m.providerId.isEmpty then
    if action != "destroy" || nowEpoch < m.createdAtSec + 120 then
      return .error "managed_provider_identity_pending"
    let inventory ← match ← provider.list with
      | .ok items => pure items
      | .error e => return .error e.code
    let hits := inventory.filter (fun r => r.name == m.sandboxName)
    if hits.size > 1 then return .error "ambiguous_provider_name"
    if let some remote := hits[0]? then
      discard <| backfillManagedProviderIdentity mc m.id m.provider remote.providerId
      if let .error e ← provider.destroy remote.providerId then return .error e.code
    let .ok _ ← applyVmLifecycle mc m.id {
        opCode := op, ownerLive := 0, idleElapsed := 1,
        presentedBootEpoch := m.nodeBootEpoch, nowEpoch
      } (some (hits[0]?.map (·.providerId) |>.getD ""))
      | return .error "managed_lifecycle_commit_failed"
    let some (saved, _) ← getManagedMachine? mc m.id
      | return .error "managed_machine_missing"
    return .ok (managedLifecycleResult saved (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))
  let outcome ← if action == "stop" then provider.stop m.effectiveProviderId else provider.destroy m.effectiveProviderId
  if let .error e := outcome then return .error e.code
  let .ok _ ← applyVmLifecycle mc m.id {
      opCode := op, ownerLive := 0, idleElapsed := 1,
      presentedBootEpoch := m.nodeBootEpoch, nowEpoch
    }
    | return .error "managed_lifecycle_commit_failed"
  let some (saved, _) ← getManagedMachine? mc m.id
    | return .error "managed_machine_missing"
  return .ok (managedLifecycleResult saved (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))

def callBoatApi
    (dataRoot method relPath : String)
    (jsonBody? : Option JVal := none)
    (timeoutMs : UInt32 := 25000) : IO (Except String (Nat × JVal)) := do
  let some apiKey ← getBoatApiKey? dataRoot dataRoot
    | return .error "boat_api_key_not_configured"
  let base ← boatApiBaseUrl
  let url := base ++ (if relPath.startsWith "/" then relPath else "/" ++ relPath)
  match ← sendJsonRequest method url (some apiKey) jsonBody? #[] timeoutMs with
  | .error e => return .error e
  | .ok (st, txt, jv?) =>
    return .ok (st, jv?.getD (.obj #[("raw", .str txt)]))

def listManagedSnapshotsJson (mc : ManagedComputeStore) (dataRoot : String)
    (callerUserId? : Option String := none) : IO JVal := do
  ensureManagedSnapshotsTable mc
  let mut localSnaps : Array JVal := #[]
  if let .ok rows ← execParamQuery mc.db
      ("SELECT s.id,s.name,s.provider,s.source_machine_id,s.status,s.size_gb,s.created_at " ++
       "FROM managed_snapshots s LEFT JOIN managed_machines m ON m.id=s.source_machine_id " ++
       "WHERE (?1='0' OR m.owner_user_id=?2) ORDER BY s.created_at DESC;")
      #[if callerUserId?.isSome then "1" else "0", callerUserId?.getD ""] then
    for i in [1:rows.size] do
      let r := rows[i]!
      localSnaps := localSnaps.push (.obj #[
        ("id", .str (cell r 0)),
        ("name", .str (cell r 1)),
        ("provider", .str (cell r 2)),
        ("source_machine_id", .str (cell r 3)),
        ("status", .str (cell r 4)),
        ("size_gb", JVal.uint64 (cellU64 r 5)),
        ("created_at", .str (cell r 6))
      ])
  -- Provider inventory has no verified tenant owner. Only the operator may see it.
  if callerUserId?.isNone then
    if let .ok (200, bJv) ← callBoatApi dataRoot "GET" "/snapshots" none 4000 then
      let remoteArr := (bJv.fieldArr? "snapshots").orElse (fun _ => bJv.asArr?) |>.getD #[]
      for rs in remoteArr do
        let rid := (rs.fieldStr? "id").getD ""
        if !rid.isEmpty && !localSnaps.any (fun ls => (ls.fieldStr? "id") == some rid) then
          localSnaps := localSnaps.push rs
  return .obj #[("snapshots", .arr localSnaps)]

def createManagedSnapshot
    (mc : ManagedComputeStore)
    (dataRoot machineId snapName nowIso : String) : IO (Except String JVal) := do
  ensureManagedSnapshotsTable mc
  let some (m, _) ← getManagedMachine? mc machineId
    | return .error "managed_machine_missing"
  if m.provider == "leanci" && !ManagedProvider.leanciProfileSupportsSnapshots m.size then
    return .error "managed_provider_snapshots_unsupported"
  let effName :=
    let t := snapName.trimAscii.toString
    if t.isEmpty then s!"snap-{m.sandboxName}" else t
  let mut snapId ← newUuidV4
  if m.provider == "boat" then
    if let .ok (st, bJv) ← callBoatApi dataRoot "POST" s!"/sandboxes/{m.id}/snapshots"
        (some (.obj #[("name", .str effName)])) 15000 then
      if 200 ≤ st && st < 300 then
        if let some bid := bJv.fieldStr? "id" then
          if !bid.isEmpty then snapId := bid
  discard <| execParamQuery mc.db
    "INSERT INTO managed_snapshots(id,name,provider,source_machine_id,status,size_gb,created_at) VALUES(?1,?2,?3,?4,'ready',20,?5) ON CONFLICT(id) DO UPDATE SET name=excluded.name,status='ready';"
    #[snapId, effName, m.provider, m.id, nowIso]
  return .ok (.obj #[
    ("id", .str snapId),
    ("name", .str effName),
    ("provider", .str m.provider),
    ("source_machine_id", .str m.id),
    ("status", .str "ready"),
    ("created_at", .str nowIso)
  ])

def deleteManagedSnapshot (mc : ManagedComputeStore) (dataRoot snapId : String) : IO Bool := do
  ensureManagedSnapshotsTable mc
  discard <| callBoatApi dataRoot "DELETE" s!"/snapshots/{snapId}" none 8000
  match ← execParamQuery mc.db "DELETE FROM managed_snapshots WHERE id=?1;" #[snapId] with
  | .ok _ => return true
  | .error _ => return false

/-! ## Durable Node Job Ledger Queries (`/api/durable-jobs*`) -/

private def durableJobVisibleSql : String :=
  "(m.owner_user_id = ?1 OR EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id = m.id AND s.user_id = ?1))"

def listDurableJobsJson (store : CoreStore) (missionId? : Option String := none) (limit : Nat := 100)
    (callerUserId? : Option String := none) (isAdmin : Bool := false) : IO JVal := do
  ensureDurableJobsTable store
  let lim := Nat.min (Nat.max limit 1) 500
  let scope := if isAdmin then none else callerUserId?
  let qRes ← match scope, missionId? with
    | some uid, some mid =>
      execParamQuery store.missionsDb
        ("SELECT j.job_id,j.mission_id,j.node_id,j.state,j.payload_json,j.created_at,j.updated_at FROM remote_node_jobs j " ++
         "JOIN missions m ON m.id=j.mission_id WHERE j.mission_id=?2 AND " ++ durableJobVisibleSql ++
         " ORDER BY j.updated_at DESC LIMIT ?3;")
        #[uid, mid, s!"{lim}"]
    | some uid, none =>
      execParamQuery store.missionsDb
        ("SELECT j.job_id,j.mission_id,j.node_id,j.state,j.payload_json,j.created_at,j.updated_at FROM remote_node_jobs j " ++
         "JOIN missions m ON m.id=j.mission_id WHERE " ++ durableJobVisibleSql ++
         " ORDER BY j.updated_at DESC LIMIT ?2;")
        #[uid, s!"{lim}"]
    | none, some mid =>
      execParamQuery store.missionsDb
        "SELECT job_id,mission_id,node_id,state,payload_json,created_at,updated_at FROM remote_node_jobs WHERE mission_id=?1 ORDER BY updated_at DESC LIMIT ?2;"
        #[mid, s!"{lim}"]
    | none, none =>
      execParamQuery store.missionsDb
        "SELECT job_id,mission_id,node_id,state,payload_json,created_at,updated_at FROM remote_node_jobs ORDER BY updated_at DESC LIMIT ?1;"
        #[s!"{lim}"]
  let mut jobs : Array JVal := #[]
  if let .ok rows := qRes then
    for i in [1:rows.size] do
      let r := rows[i]!
      jobs := jobs.push (.obj #[
        ("job_id", .str (cell r 0)),
        ("mission_id", .str (cell r 1)),
        ("node_id", .str (cell r 2)),
        ("state", .str (cell r 3)),
        ("created_at", .str (cell r 5)),
        ("updated_at", .str (cell r 6))
      ])
  return .obj #[("jobs", .arr jobs)]

/-! ## HTTP Route Dispatcher for Fleet, Managed Extensions, Nodes & Durable Jobs -/

private def parseRawQueryMap (rawTarget : String) : Array (String × String) := Id.run do
  let qStr :=
    match rawTarget.splitOn "?" with
    | _ :: qs => String.intercalate "?" qs
    | [] => ""
  if qStr.isEmpty then return #[]
  let mut out : Array (String × String) := #[]
  for pair in qStr.splitOn "&" do
    if !pair.isEmpty then
      match pair.splitOn "=" with
      | [] => pure ()
      | [k] => out := out.push ((percentDecodeStrict k).getD k, "")
      | k :: vs =>
        let rawV := String.intercalate "=" vs
        out := out.push ((percentDecodeStrict k).getD k, (percentDecodeStrict rawV).getD rawV)
  return out

private def lookupQueryParam? (qMap : Array (String × String)) (key : String) : Option String :=
  (qMap.find? (fun (k, _) => k == key)).map Prod.snd

private def jsonResp (status : Nat) (jv : JVal) : Nat × String × ByteArray :=
  (status, "application/json", (renderCompact jv).toUTF8)

private def jsonRawResp (status : Nat) (rawJson : String) : Nat × String × ByteArray :=
  (status, "application/json", rawJson.toUTF8)

private def jsonErr (status : Nat) (code : String) : Nat × String × ByteArray :=
  (status, "application/json", s!"\{\"error\":{jsonEscape code}}".toUTF8)

set_option maxHeartbeats 800000 in
/-- Dispatch fleet, relay HTTP tunnel, bootstrap binary, managed-machine extensions,
    node cordon/capacity, and durable-job endpoints. Returns `none` when path does not match. -/
def dispatchRemoteFleetAndRelayRoutes?
    (store : CoreStore)
    (mc : ManagedComputeStore)
    (hub? : Option RelayHub)
    (defaultFleet : ManagedFleetState)
    (method cleanPath rawTarget : String)
    (headers : Array (String × String))
    (bodyBytes : ByteArray)
    (callerUserId : String)
    (isAdmin : Bool)
    (isLegacyUnscoped : Bool)
    (nowEpochSec : UInt64)
    (nowIso : String) (providerOverride? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none) :
    IO (Option (Nat × String × ByteArray)) := do
  let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
  let scopedUid? : Option String := if isLegacyUnscoped then none else some callerUserId
  let canManageMachine := fun (m : ManagedMachine) =>
    isAdmin || isLegacyUnscoped || (!callerUserId.isEmpty && m.ownerUserId == callerUserId)

  -- 1. Public node bootstrap binary download (`GET /api/managed-machines/bootstrap-binary/:id`)
  if method == "GET" && segs.length == 4 &&
      segs[0]? == some "api" && segs[1]? == some "managed-machines" && segs[2]? == some "bootstrap-binary" then
    let mid := segs[3]!
    let some (m, _) ← getManagedMachine? mc mid
      | return some (jsonErr 404 "managed_machine_not_found")
    let targetArch := ManagedProvider.managedMachineArch m.provider m.size
    match ← OrbCore.NodeRelease.resolveReleaseBinaryBytes? "sandboxed-node" targetArch with
    | some (path, bytes, sha) =>
      IO.eprintln s!"[orb-core] managed bootstrap binary machine={mid} arch={targetArch} path={path} bytes={bytes.size} sha256={sha}"
      return some (200, "application/octet-stream", bytes)
    | none =>
      if targetArch == "x86_64" then
        match ← firstExistingReadableNonEmptyBootstrapBinary? bootstrapBinaryCandidates with
        | some (path, bytes) =>
          let sha := bytesToHexLower (sha256Bytes bytes)
          IO.eprintln s!"[orb-core] managed bootstrap binary machine={mid} arch={targetArch} path={path} bytes={bytes.size} sha256={sha}"
          return some (200, "application/octet-stream", bytes)
        | none => return some (jsonErr 404 "bootstrap_binary_unavailable")
      else
        return some (jsonErr 404 "bootstrap_binary_unavailable")

  -- 2. Authenticated relay HTTP tunnel (`* /api/managed-machines/relay/tunnel/:id/*`)
  if segs.length ≥ 5 &&
      segs[0]? == some "api" && segs[1]? == some "managed-machines" &&
      segs[2]? == some "relay" && segs[3]? == some "tunnel" then
    if !isAdmin then
      return some (jsonErr 403 "admin_required")
    let mid := segs[4]!
    let some hub := hub?
      | return some (jsonErr 503 "relay_hub_unavailable")
    let subSegs := segs.drop 5
    let rawSubPath := "/" ++ String.intercalate "/" subSegs
    let queryTail :=
      match rawTarget.splitOn "?" with
      | _ :: qs => if qs.isEmpty then "" else "?" ++ String.intercalate "?" qs
      | [] => ""
    let forwardHdrs := headers.filter fun (k, _) =>
      let kl := k.toLower
      kl != "host" && kl != "connection" && kl != "content-length" && kl != "authorization"
    match ← tunnelHttpToManagedMachine hub mc mid method (rawSubPath ++ queryTail) forwardHdrs bodyBytes 25000 with
    | .error e => return some (jsonErr 502 e)
    | .ok r =>
      let ct := ((r.headers.find? (fun (k, _) => k.toLower == "content-type")).map Prod.snd).getD "application/json"
      return some (r.status, ct, r.body)

  -- 3. `GET /api/compute/fleet`
  if method == "GET" && segs == ["api", "compute", "fleet"] then
    let fleet ← match ← loadManagedFleet mc defaultFleet.enabled defaultFleet.boatEnabled
        defaultFleet.dailyCapCents defaultFleet.spentTodayCents defaultFleet.maxConcurrent with
      | .ok f => pure f
      | .error _ => pure defaultFleet
    let uSpent ←
      if scopedUid?.isSome then
        let (_, cmp) ← getUserSpentTodayCents store callerUserId (nowIso.take 10).toString
        pure cmp
      else pure 0
    let fv ← buildComputeFleetJVal hub? (some mc) fleet scopedUid? uSpent none store.rootDir nowIso (some store) 2500 isAdmin
    return some (jsonResp 200 fv)

  -- 4. `/api/managed-machines/{settings,providers*,snapshots*,:id*}`
  if segs.length ≥ 3 && segs[0]? == some "api" && segs[1]? == some "managed-machines" then
    let fleet ← match ← loadManagedFleet mc defaultFleet.enabled defaultFleet.boatEnabled
        defaultFleet.dailyCapCents defaultFleet.spentTodayCents defaultFleet.maxConcurrent with
      | .ok f => pure f
      | .error _ => pure defaultFleet

    if segs == ["api", "managed-machines", "settings"] then
      if method == "GET" then
        let (_, userComputeSpent) ← getUserSpentTodayCents store callerUserId (nowIso.take 10).toString
        return some (jsonResp 200 (.obj #[
          ("enabled", .bool fleet.enabled),
          ("boat_enabled", .bool fleet.boatEnabled),
          ("daily_cap_cents", JVal.uint64 fleet.dailyCapCents),
          ("spent_today_cents", JVal.uint64 (if isAdmin || isLegacyUnscoped then fleet.spentTodayCents else userComputeSpent)),
          ("max_concurrent", JVal.uint64 fleet.maxConcurrent)
        ]))
      else if method == "PUT" || method == "POST" || method == "PATCH" then
        if !isAdmin then return some (jsonErr 403 "admin_required")
        let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
        let nextEn := (jv.fieldBool? "enabled").getD fleet.enabled
        let nextBoat := (jv.fieldBool? "boat_enabled").getD fleet.boatEnabled
        let nextCap := (jv.fieldUInt64? "daily_cap_cents").getD fleet.dailyCapCents
        let nextMax := (jv.fieldUInt64? "max_concurrent").getD fleet.maxConcurrent
        if let some bKey := (jv.fieldStr? "boat_api_key").filter (!·.trimAscii.toString.isEmpty) then
          if let .error error ← sealProviderSecret store.rootDir "boat" bKey.trimAscii.toString then
            return some (jsonErr (if error == "managed_secret_seal_busy" then 409 else 500)
              "managed_provider_secret_seal_failed")
        discard <| saveManagedFleetConfig mc nextEn nextBoat nextCap fleet.spentTodayCents nextMax
        return some (jsonResp 200 (.obj #[
          ("ok", .bool true),
          ("enabled", .bool nextEn),
          ("boat_enabled", .bool nextBoat),
          ("daily_cap_cents", JVal.uint64 nextCap),
          ("max_concurrent", JVal.uint64 nextMax)
        ]))

    if method == "GET" && segs == ["api", "managed-machines", "providers"] then
      let prefs ← getUserManagedPrefs mc callerUserId
      match ← loadManagedProviderCatalog mc store.rootDir fleet isAdmin prefs (providerOverride?.map Prod.fst) with
      | .error error => return some (jsonErr 503 error)
      | .ok catalog => return some (jsonResp 200 catalog)

    -- The Google accounts behind Colab (`ManagedColabAccounts`): the operator's pool.
    if segs.take 5 == ["api", "managed-machines", "providers", "colab", "accounts"] then
      if !isAdmin then return some (jsonErr 403 "admin_required")
      let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
      match ← ManagedColabAccounts.handle? mc store.rootDir method (segs.drop 5) jv nowEpochSec with
      | some (status, body) => return some (jsonResp status body)
      | none => return some (jsonErr 404 "not_found")

    if method == "PUT" && segs.length == 4 && segs[2]? == some "providers" then
      if !isAdmin then return some (jsonErr 403 "admin_required")
      let prov := canonicalizeProvider segs[3]!
      let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
      if let some apiKey := (jv.fieldStr? "api_key").filter (!·.trimAscii.toString.isEmpty) then
        if let .error e ← sealProviderSecret store.rootDir prov apiKey.trimAscii.toString then
          return some (jsonErr 400 e)
      if let some enabled := (jv.fieldBool? "enabled").filter (fun _ => prov != "boat") then
        if let .error error ← ManagedProviderSettings.setEnabled mc prov enabled nowIso then
          return some (jsonErr 400 error)
      if prov == "boat" then
        let nextBoat := (jv.fieldBool? "enabled").getD fleet.boatEnabled
        discard <| saveManagedFleetConfig mc
          (Orb.ManagedProviderAvailability.fleetAfterProviderUpdate fleet.enabled (jv.fieldBool? "enabled"))
          nextBoat fleet.dailyCapCents fleet.spentTodayCents fleet.maxConcurrent
      return some (jsonResp 200 (.obj #[("ok", .bool true), ("provider", .str prov)]))

    if method == "PUT" && segs.length == 4 && segs[2]? == some "user-providers" then
      let prov := canonicalizeProvider segs[3]!
      let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
      let en := (jv.fieldBool? "enabled").getD true
      match ← setUserManagedPref mc callerUserId prov en nowIso with
      | .ok () => return some (jsonResp 200 (.obj #[("ok", .bool true), ("provider", .str prov), ("enabled", .bool en)]))
      | .error e => return some (jsonErr 400 e)

    if segs == ["api", "managed-machines", "snapshots"] then
      if method == "GET" then
        return some (jsonResp 200 (← listManagedSnapshotsJson mc store.rootDir
          (if isAdmin || isLegacyUnscoped then none else some callerUserId)))
      else if method == "POST" then
        let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
        let mid := (jv.fieldStr? "machine_id").getD ""
        let sName := (jv.fieldStr? "name").getD ""
        let some (m, _) ← getManagedMachine? mc mid
          | return some (jsonErr 404 "managed_machine_not_found")
        unless canManageMachine m do return some (jsonErr 404 "managed_machine_not_found")
        match ← createManagedSnapshot mc store.rootDir mid sName nowIso with
        | .ok sv => return some (jsonResp 201 sv)
        | .error e => return some (jsonErr 400 e)

    if method == "DELETE" && segs.length == 4 && segs[2]? == some "snapshots" then
      if !isAdmin && !isLegacyUnscoped then
        ensureManagedSnapshotsTable mc
        let .ok rows ← execParamQuery mc.db
            ("SELECT m.owner_user_id FROM managed_snapshots s JOIN managed_machines m ON m.id=s.source_machine_id " ++
             "WHERE s.id=?1;") #[segs[3]!]
          | return some (jsonErr 404 "managed_snapshot_not_found")
        unless rows.size > 1 && !callerUserId.isEmpty && cell rows[1]! 0 == callerUserId do
          return some (jsonErr 404 "managed_snapshot_not_found")
      let ok ← deleteManagedSnapshot mc store.rootDir segs[3]!
      return some (jsonResp 200 (.obj #[("ok", .bool ok)]))

    -- Reserved single-segment routes in Control.lean: `spend`, `enroll`, `relay`
    let sub2 := segs[2]!
    if sub2 != "spend" && sub2 != "enroll" && sub2 != "relay" then
      if method == "GET" && segs.length == 3 then
        match ← getManagedMachine? mc sub2 with
        | none => return some (jsonErr 404 "managed_machine_not_found")
        | some (m, _) =>
          if !canManageMachine m then
            return some (jsonErr 404 "managed_machine_not_found")
          return some (jsonRawResp 200 (renderManagedMachineItemJson m (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)))
      else if method == "GET" && segs.length == 4 && segs[3]? == some "operations" then
        let some (m, _) ← getManagedMachine? mc sub2
          | return some (jsonErr 404 "managed_machine_not_found")
        unless canManageMachine m do return some (jsonErr 404 "managed_machine_not_found")
        return some (jsonResp 200 (.obj #[("operations", .arr #[])]))
      else if method == "POST" && segs.length == 4 then
        let action := segs[3]!
        let some (m, _) ← getManagedMachine? mc sub2
          | return some (jsonErr 404 "managed_machine_not_found")
        if !canManageMachine m then
          return some (jsonErr 404 "managed_machine_not_found")
        let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
        if action == "extend" then
          match ← runConfiguredManagedLifecycle mc { store, fleet := defaultFleet, override? := providerOverride? } m.id action nowEpochSec jv
              (((headers.find? (fun h => h.1.toLower == "idempotency-key")).map Prod.snd).getD "") with
          | .ok updated => return some (jsonResp 200 updated)
          | .error e => return some (jsonErr 409 e)
        else if action == "snapshot" then
          let sName := (jv.fieldStr? "name").getD ""
          match ← createManagedSnapshot mc store.rootDir m.id sName nowIso with
          | .ok sv => return some (jsonResp 201 sv)
          | .error e => return some (jsonErr 400 e)
        else if action == "owner" then
          let nextMission := (jv.fieldStr? "owner_mission").orElse (fun _ => jv.fieldStr? "mission_id") |>.getD ""
          let nextKind := (jv.fieldStr? "owner_kind").getD (if nextMission.isEmpty then "user" else "mission")
          discard <| execParamQuery mc.db
            "UPDATE managed_machines SET owner_mission=?2,owner_kind=?3 WHERE id=?1;"
            #[m.id, nextMission, nextKind]
          return some (jsonResp 200 (.obj #[("ok", .bool true), ("id", .str m.id), ("owner_mission", .str nextMission)]))
        else if action == "fork" then
          let forkId ← newUuidV4
          let forkName := ((jv.fieldStr? "name").filter (!·.isEmpty)).getD s!"{m.sandboxName}-fork"
          let forked : ManagedMachine := {
            m with
            id := forkId
            sandboxName := forkName
            status := "provisioning"
            nodeBootEpoch := 1
            deletableAtSec := nowEpochSec + m.ttlMinutes * 60
            -- A new rental: its own creation time, readiness and provider decision.
            createdAtSec := 0
            readyAtSec := 0
            fallbackFrom := ""
            fallbackReason := ""
          }
          match ← provisionManagedMachine mc fleet forked nowEpochSec with
          | .error e => return some (jsonErr 409 e)
          | .ok saved =>
            let enrollTok ← newUuidV4
            discard <| putEnrollmentToken mc saved.id enrollTok
            return some (jsonRawResp 201 (renderManagedMachineItemJson saved (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)))
        else if action == "stop" || action == "resume" || action == "destroy" then
          match ← runConfiguredManagedLifecycle mc { store, fleet := defaultFleet, override? := providerOverride? } m.id action nowEpochSec jv with
          | .error e => return some (jsonErr 409 e)
          | .ok result => return some (jsonResp 200 result)
      else if method == "DELETE" && segs.length == 3 then
        let some (m, _) ← getManagedMachine? mc sub2
          | return some (jsonErr 404 "managed_machine_not_found")
        if !canManageMachine m then
          return some (jsonErr 404 "managed_machine_not_found")
        match ← runConfiguredManagedLifecycle mc { store, fleet := defaultFleet, override? := providerOverride? } m.id "destroy" nowEpochSec with
        | .error e => return some (jsonErr 409 e)
        | .ok result => return some (jsonResp 200 result)

  -- 5. `/api/nodes/:name/{cordon,uncordon,capacity}`
  if method == "POST" && segs.length == 4 && segs[0]? == some "api" && segs[1]? == some "nodes" then
    if !isAdmin then return some (jsonErr 403 "admin_required")
    let nodeName := segs[2]!
    let action := segs[3]!
    if action == "cordon" || action == "uncordon" then
      let wantCordoned := action == "cordon"
      let cordVal := if wantCordoned then "1" else "0"
      let mut changed := false
      let mut effNodeName := nodeName
      if let some mid ← resolveManagedMachineId? mc nodeName then
        if let some (mPrev, _) ← getManagedMachine? mc mid then
          changed := mPrev.cordoned != wantCordoned
        discard <| execParamQuery mc.db "UPDATE managed_machines SET cordoned=?2 WHERE id=?1;" #[mid, cordVal]
      else
        let (_, staticNodes) ← loadStaticRemoteNodes
        let some sn := staticNodes.find? (fun n => n.id.trimAscii.toString.toLower == nodeName.trimAscii.toString.toLower)
          | return some (jsonErr 404 "unknown_node")
        effNodeName := sn.id
        changed ← setPersistedNodeCordoned store.rootDir sn.id wantCordoned
      return some (jsonResp 200 (.obj #[
        ("ok", .bool true),
        ("node", .str effNodeName),
        ("cordoned", .bool wantCordoned),
        ("changed", .bool changed)
      ]))
    else if action == "capacity" then
      let jv := (OrbBin.Json.parse ((String.fromUTF8? bodyBytes).getD "{}")).toOption.getD (.obj #[])
      let some cap := jv.fieldNat? "capacity"
        | return some (jsonErr 400 "missing_capacity")
      if cap < 1 || cap > 256 then
        return some (jsonErr 400 "invalid_capacity")
      let (_, staticNodes) ← loadStaticRemoteNodes
      let staticMatch? := staticNodes.find? (fun n => n.id.trimAscii.toString.toLower == nodeName.trimAscii.toString.toLower)
      let (effNodeId, secret) ← do
        if let some sn := staticMatch? then
          match ← resolveStaticNodeToken? sn with
          | some tok => pure (sn.id, tok)
          | none => return some (jsonErr 400 "node_token_missing")
        else
          match ← resolveManagedMachineId? mc nodeName with
          | none => return some (jsonErr 404 "unknown_node")
          | some mid =>
            match ← getManagedNodeAuth? mc mid with
            | some pair => pure pair
            | none => return some (jsonErr 400 "node_token_missing")
      let leaseTok := signRemoteNodeLeaseToken secret "00000000-0000-0000-0000-000000000000" effNodeId "node:capacity" (nowEpochSec + 300)
      let mut bodyFields := #[("lease_token", JVal.str leaseTok), ("capacity", JVal.nat cap)]
      if let some cc := jv.fieldNat? "coordinator_capacity" then
        bodyFields := bodyFields.push ("coordinator_capacity", JVal.nat cc)
      match ← callRemoteNodeHttp hub? mc effNodeId "POST" "/capacity" (some (.obj bodyFields)) #[] 10000 with
      | .error e => return some (jsonErr 502 e)
      | .ok (st, txt, jv?, _, _) =>
        if 200 ≤ st && st < 300 then
          if let some sn := staticMatch? then
            let mut persistedCordons ← loadPersistedNodeCordons store.rootDir
            if let .ok rows ← execParamQuery store.missionsDb "SELECT node_id FROM node_api_hangs WHERE strikes>=2" #[] then
              persistedCordons := persistedCordons ++ (rows.extract 1 rows.size).map (fun r => cell r 0)
            let refreshed ← probeStaticNodeHeartbeat sn persistedCordons nowIso isAdmin
            return some (jsonResp 200 refreshed)
        return some (jsonResp st (jv?.getD (.obj #[("raw", .str txt)])))

  -- 6. `/api/durable-jobs*`
  if segs.length ≥ 2 && segs[0]? == some "api" && segs[1]? == some "durable-jobs" then
    let qMap := parseRawQueryMap rawTarget
    let durableJobVisible (jid : String) : IO Bool := do
      if isAdmin then return true
      match scopedUid? with
      | none => return true
      | some uid =>
        match ← execParamQuery store.missionsDb
            ("SELECT 1 FROM remote_node_jobs j JOIN missions m ON m.id=j.mission_id WHERE j.job_id=?2 AND " ++
             durableJobVisibleSql ++ " LIMIT 1;") #[uid, jid] with
        | .ok rows => return rows.size > 1
        | .error _ => return false
    if method == "GET" && segs.length == 2 then
      let mid? := lookupQueryParam? qMap "mission_id"
      let lim := (lookupQueryParam? qMap "limit" >>= String.toNat?).getD 100
      return some (jsonResp 200 (← listDurableJobsJson store mid? lim scopedUid? isAdmin))
    else if method == "GET" && segs.length == 3 then
      ensureDurableJobsTable store
      let jid := segs[2]!
      unless ← durableJobVisible jid do return some (jsonErr 404 "durable_job_not_found")
      match ← execParamQuery store.missionsDb
          "SELECT job_id,mission_id,node_id,state,payload_json,created_at,updated_at FROM remote_node_jobs WHERE job_id=?1;" #[jid] with
      | .ok rows =>
        if rows.size > 1 then
          let r := rows[1]!
          return some (jsonResp 200 (.obj #[
            ("job_id", .str (cell r 0)),
            ("mission_id", .str (cell r 1)),
            ("node_id", .str (cell r 2)),
            ("state", .str (cell r 3)),
            ("created_at", .str (cell r 5)),
            ("updated_at", .str (cell r 6))
          ]))
        else return some (jsonErr 404 "durable_job_not_found")
      | .error e => return some (jsonErr 500 e)
    else if method == "POST" && segs.length == 4 && segs[3]? == some "force" then
      return some (jsonResp 501 (.obj #[
        ("ok", .bool false),
        ("error", .str "unsupported"),
        ("message", .str "Forced durable job termination is not implemented; no job state was changed.")
      ]))
    else if method == "POST" && segs.length == 4 && segs[3]? == some "cancel" then
      ensureDurableJobsTable store
      let jid := segs[2]!
      unless ← durableJobVisible jid do return some (jsonErr 404 "durable_job_not_found")
      let mut targetNode := ""
      let mut curState := ""
      let mut found := false
      if let .ok rows ← execParamQuery store.missionsDb
          "SELECT COALESCE(node_id,''), COALESCE(state,'') FROM remote_node_jobs WHERE job_id=?1 LIMIT 1;" #[jid] then
        if rows.size > 1 then
          found := true
          targetNode := (cell rows[1]! 0).trimAscii.toString
          curState := (cell rows[1]! 1).trimAscii.toString
      if !found then
        if let .ok pRows ← execParamQuery store.projectsDb
            "SELECT COALESCE(node_id,''), COALESCE(state,'') FROM remote_jobs WHERE job_id=?1 LIMIT 1;" #[jid] then
          if pRows.size > 1 then
            found := true
            targetNode := (cell pRows[1]! 0).trimAscii.toString
            curState := (cell pRows[1]! 1).trimAscii.toString
      if !found then
        return some (jsonErr 404 "durable_job_not_found")
      let isTerminalJobState (st : String) : Bool :=
        #["terminal", "completed", "succeeded", "failed", "aborted", "cancelled", "lost"].contains st
      let settledResp (st : String) : Nat × String × ByteArray :=
        if st == "cancelled" then
          jsonResp 200 (.obj #[
            ("ok", .bool true), ("job_id", .str jid), ("state", .str "cancelled"),
            ("cancel_requested", .bool true), ("confirmed", .bool true)
          ])
        else
          jsonResp 409 (.obj #[
            ("ok", .bool false), ("error", .str "job_already_settled"),
            ("job_id", .str jid), ("state", .str st),
            ("cancel_requested", .bool false), ("confirmed", .bool false)
          ])
      -- Never rewrite an already-settled receipt (`FLT-04` / R17 Done-When).
      if isTerminalJobState curState then
        return some (settledResp curState)
      let readCurrentJobState : IO String := do
        if let .ok rows ← execParamQuery store.missionsDb
            "SELECT COALESCE(state,'') FROM remote_node_jobs WHERE job_id=?1 LIMIT 1;" #[jid] then
          if rows.size > 1 then return (cell rows[1]! 0).trimAscii.toString
        if let .ok pRows ← execParamQuery store.projectsDb
            "SELECT COALESCE(state,'') FROM remote_jobs WHERE job_id=?1 LIMIT 1;" #[jid] then
          if pRows.size > 1 then return (cell pRows[1]! 0).trimAscii.toString
        return curState
      let markCancelledIfUnsettled : IO (Nat × String × ByteArray) := do
        discard <| execParamQuery store.missionsDb
          ("UPDATE remote_node_jobs SET state='cancelled',updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedExceptCancelledSql ++ ";") #[jid, nowIso]
        discard <| execParamQuery store.projectsDb
          ("UPDATE remote_jobs SET state='cancelled', heartbeat_at=?2, finished_at=COALESCE(finished_at,?2), updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedExceptCancelledSql ++ ";")
          #[jid, nowIso]
        let finalSt ← readCurrentJobState
        if finalSt != "cancelled" && isTerminalJobState finalSt then
          return settledResp finalSt
        discard <| execParamQuery store.missionsDb
          ("UPDATE mission_runs SET execution_state='terminal',terminal_reason='cancelled',updated_at=?2 WHERE remote_job_id=?1 AND execution_state NOT IN " ++ Orb.States.RunState.finishedSql ++ ";")
          #[jid, nowIso]
        discard <| execParamQuery store.missionsDb
          "UPDATE missions SET status='cancelled',terminal_reason='cancelled',state_revision=state_revision+1,updated_at=?2 WHERE placement_job_id=?1 AND status IN ('active','pending');"
          #[jid, nowIso]
        return jsonResp 200 (.obj #[
          ("ok", .bool true), ("job_id", .str jid), ("state", .str "cancelled"),
          ("cancel_requested", .bool true), ("confirmed", .bool true)
        ])
      if targetNode.isEmpty || targetNode == "local" || targetNode == "client" then
        return some (← markCancelledIfUnsettled)
      -- Record durable cancellation intent BEFORE calling the node (`FLT-04`): if the
      -- node is partitioned or returns a failure status, pollers/reattach keep retrying
      -- `/cancel` instead of dropping intent or falsely claiming confirmation.
      discard <| execParamQuery store.missionsDb
        ("UPDATE remote_node_jobs SET state='cancel_requested', updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
        #[jid, nowIso]
      discard <| execParamQuery store.projectsDb
        ("UPDATE remote_jobs SET state='cancel_requested', heartbeat_at=?2, updated_at=?2 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
        #[jid, nowIso]
      let hdrs := #[
        ("x-sandboxed-cancel-actor", "core"),
        ("x-sandboxed-cancel-reason", "Durable job cancelled via API")
      ]
      match ← callRemoteNodeHttp hub? mc targetNode "POST" s!"/jobs/{jid}/cancel" (some (.obj #[])) hdrs 10000 with
      | .error e =>
        return some (jsonResp 502 (.obj #[
          ("ok", .bool false), ("error", .str "cancel_not_confirmed"),
          ("cancel_requested", .bool true), ("confirmed", .bool false),
          ("message", .str e), ("job_id", .str jid)
        ]))
      | .ok (st, txt, jv?, _, _) =>
        let missingOnNode := isOrbNodeJobNotFound st txt jid
        if !(200 ≤ st && st < 300) && !missingOnNode then
          return some (jsonResp 502 (.obj #[
            ("ok", .bool false), ("error", .str "cancel_not_confirmed"),
            ("cancel_requested", .bool true), ("confirmed", .bool false),
            ("message", .str s!"node HTTP {st}: {txt}"), ("job_id", .str jid)
          ]))
        match classifyOrbNodeCancelReply st txt jid jv? with
        | .confirmedCancelled =>
          return some (← markCancelledIfUnsettled)
        | .alreadyTerminal nodeState =>
          -- Job finished on the node before cancellation took effect: reconcile Core's row
          -- to that terminal state and refuse to claim cancellation.
          discard <| execParamQuery store.missionsDb
            ("UPDATE remote_node_jobs SET state=?2, updated_at=?3 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
            #[jid, nodeState, nowIso]
          discard <| execParamQuery store.projectsDb
            ("UPDATE remote_jobs SET state=?2, heartbeat_at=?3, finished_at=COALESCE(finished_at,?3), updated_at=?3 WHERE job_id=?1 AND state NOT IN " ++ Orb.States.JobState.finishedSql ++ ";")
            #[jid, nodeState, nowIso]
          let finalSt ← readCurrentJobState
          return some (settledResp (if isTerminalJobState finalSt then finalSt else nodeState))
        | .notConfirmed =>
          return some (jsonResp 202 (.obj #[
            ("ok", .bool false), ("error", .str "cancel_not_confirmed"),
            ("cancel_requested", .bool true), ("confirmed", .bool false), ("job_id", .str jid)
          ]))

  return none

end OrbCore.RemoteFleetAndRelay
