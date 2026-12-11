/-
  OrbCore.Previews: Hub-side managed mission preview registry, token/cookie auth,
  and `/previews/<id>/*` reverse proxy over `sandboxed-node` (`0 import Lean`, `0 sorryAx`).
-/
import LeanSys.Auth
import OrbNetLeaf.Crypto
import OrbBin.Json
import OrbBin.HttpClient
import OrbCore.Store
import OrbCore.Managed
import OrbCore.RemoteFleetAndRelay

namespace OrbCore.Previews

open LeanSys.Auth
open OrbBin.Json
open OrbCore.Store
open OrbCore.Managed
open OrbCore.RemoteFleetAndRelay

def defaultTtlMinutes : Nat := 120
def minTtlMinutes : Nat := 1
def maxTtlMinutes : Nat := 480

structure PreviewRecord where
  id        : String
  missionId : String
  nodeId    : String
  label     : String
  port      : Nat
  tokenHash : String
  cwd       : String
  command   : String
  createdAt : UInt64
  expiresAt : UInt64
  deriving Repr, Inhabited

def validPreviewId (id : String) : Bool :=
  !id.isEmpty && id.length ≤ 64 &&
  id.toList.all fun c => c.isAlphanum || c == '-' || c == '_'

def hashPreviewToken (tok : String) : String :=
  bytesToHexLower (sha256Bytes tok.toUTF8)

def verifyPreviewToken (presented expectedHash : String) : Bool :=
  let t := presented.trimAscii.toString
  if t.isEmpty || expectedHash.isEmpty then false
  else ctEqSlice (LeanSys.Posix.ByteSlice.ofString (hashPreviewToken t)) (LeanSys.Posix.ByteSlice.ofString expectedHash)

def generateHexToken (numBytes : Nat) : IO String := do
  match ← OrbNetLeaf.Crypto.randBytes numBytes with
  | .ok bs => return bytesToHexLower bs
  | .error _ =>
    let now ← coreEpochSec
    return (bytesToHexLower (sha256Bytes s!"fallback-{now}-{numBytes}".toUTF8)).take (numBytes * 2) |>.toString

/-- Parse `/previews/<id>` or `/previews/<id>/<subpath>` into `(id, subpath)`. -/
def parsePreviewPath? (cleanPath : String) : Option (String × String) :=
  if !cleanPath.startsWith "/previews/" then none
  else
    let rest := (cleanPath.drop "/previews/".length).toString
    if rest.isEmpty then none
    else
      match rest.splitOn "/" with
      | [] => none
      | id :: tail =>
        if !validPreviewId id then none
        else
          let sub :=
            if tail.isEmpty then "/"
            else "/" ++ String.intercalate "/" tail
          some (id, sub)

/-- Extract a named cookie value from a raw `Cookie` header. -/
def parseCookieValue? (cookieHeader name : String) : Option String := Id.run do
  let prefixEq := name ++ "="
  for part in cookieHeader.splitOn ";" do
    let trimmed := part.trimAscii.toString
    if trimmed.startsWith prefixEq then
      let val := (trimmed.drop prefixEq.length).trimAscii.toString
      if !val.isEmpty then
        return some val
  return none

/-- Extract raw query string after `?` from a request target. -/
def rawQueryOfTarget (rawTarget : String) : String :=
  match rawTarget.splitOn "?" with
  | _ :: q :: qs => String.intercalate "?" (q :: qs)
  | _ => ""

/-- Extract a single query parameter value from a raw query string. -/
def extractQueryParam? (rawQuery key : String) : Option String := Id.run do
  if rawQuery.isEmpty then return none
  let prefixEq := key ++ "="
  for pair in rawQuery.splitOn "&" do
    if pair.startsWith prefixEq then
      let val := (pair.drop prefixEq.length).trimAscii.toString
      if !val.isEmpty then
        return some val
  return none

/-- Remove a named query parameter from a raw query string, preserving remaining params. -/
def stripQueryParam (rawQuery key : String) : String := Id.run do
  if rawQuery.isEmpty then return ""
  let prefixEq := key ++ "="
  let mut kept : Array String := #[]
  for pair in rawQuery.splitOn "&" do
    if !pair.isEmpty && !pair.startsWith prefixEq && pair != key then
      kept := kept.push pair
  return String.intercalate "&" kept.toList

/-- Rewrite root-relative upstream redirects (`/foo`) to stay under `/previews/<id>/foo`. -/
def rewriteLocationHeader (previewId location : String) : String :=
  let loc := location.trimAscii.toString
  let pfx := s!"/previews/{previewId}"
  if loc.startsWith "/" && !loc.startsWith "//" && !loc.startsWith pfx then
    pfx ++ loc
  else
    loc

def publicPreviewUrl (publicBase previewId : String) (rawToken? : Option String := none) : String :=
  let cleanBase := (publicBase.trimAscii.dropEndWhile (· == '/')).toString
  let path := s!"/previews/{previewId}/"
  let full := if cleanBase.isEmpty then path else cleanBase ++ path
  match rawToken? with
  | some tok => s!"{full}?token={tok}"
  | none => full

def PreviewRecord.toJson (r : PreviewRecord) (publicBase : String) (rawToken? : Option String := none) : JVal :=
  .obj #[
    ("id", .str r.id),
    ("mission_id", .str r.missionId),
    ("node_id", .str r.nodeId),
    ("label", .str r.label),
    ("port", .int (Int.ofNat r.port)),
    ("cwd", .str r.cwd),
    ("command", .str r.command),
    ("base_path", .str s!"/previews/{r.id}"),
    ("url", .str (publicPreviewUrl publicBase r.id rawToken?)),
    ("created_at", .int (Int.ofNat r.createdAt.toNat)),
    ("expires_at", .int (Int.ofNat r.expiresAt.toNat))
  ]

def ensurePreviewSchema (store : CoreStore) : IO Unit := do
  let sql :=
    "CREATE TABLE IF NOT EXISTS mission_previews (" ++
    "id TEXT PRIMARY KEY, " ++
    "mission_id TEXT NOT NULL, " ++
    "node_id TEXT NOT NULL, " ++
    "label TEXT NOT NULL DEFAULT '', " ++
    "port INTEGER NOT NULL, " ++
    "token_hash TEXT NOT NULL, " ++
    "cwd TEXT NOT NULL DEFAULT '', " ++
    "command TEXT NOT NULL DEFAULT '', " ++
    "created_at INTEGER NOT NULL, " ++
    "expires_at INTEGER NOT NULL);"
  discard <| execParamQuery store.missionsDb sql #[]

private def rowToPreview? (row : Array String) : Option PreviewRecord :=
  if row.size < 10 then none
  else
    some {
      id := row[0]!
      missionId := row[1]!
      nodeId := row[2]!
      label := row[3]!
      port := (row[4]!.toNat?).getD 0
      tokenHash := row[5]!
      cwd := row[6]!
      command := row[7]!
      createdAt := ((row[8]!.toNat?).getD 0).toUInt64
      expiresAt := ((row[9]!.toNat?).getD 0).toUInt64
    }

def pruneExpiredPreviews (store : CoreStore) (nowEpochSec : UInt64) : IO Unit := do
  ensurePreviewSchema store
  discard <| execParamQuery store.missionsDb
    "DELETE FROM mission_previews WHERE expires_at <= ?1;" #[s!"{nowEpochSec}"]

def insertPreviewRecord (store : CoreStore) (r : PreviewRecord) : IO (Except String Unit) := do
  ensurePreviewSchema store
  let sql :=
    "INSERT OR REPLACE INTO mission_previews " ++
    "(id, mission_id, node_id, label, port, token_hash, cwd, command, created_at, expires_at) " ++
    "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);"
  match ← execParamQuery store.missionsDb sql #[
    r.id, r.missionId, r.nodeId, r.label, s!"{r.port}", r.tokenHash,
    r.cwd, r.command, s!"{r.createdAt}", s!"{r.expiresAt}"
  ] with
  | .ok _ => return .ok ()
  | .error e => return .error e

def lookupPreviewRecord? (store : CoreStore) (id : String) (nowEpochSec : UInt64) : IO (Option PreviewRecord) := do
  ensurePreviewSchema store
  match ← execParamQuery store.missionsDb
      ("SELECT id, mission_id, node_id, label, port, token_hash, cwd, command, created_at, expires_at " ++
       "FROM mission_previews WHERE id=?1 LIMIT 1;") #[id] with
  | .ok rows =>
    if rows.size > 1 then
      match rowToPreview? rows[1]! with
      | some r =>
        if nowEpochSec ≥ r.expiresAt then
          discard <| execParamQuery store.missionsDb "DELETE FROM mission_previews WHERE id=?1;" #[id]
          return none
        return some r
      | none => return none
    else return none
  | .error _ => return none

def listPreviewRecords (store : CoreStore) (missionId? : Option String) (nowEpochSec : UInt64) : IO (Array PreviewRecord) := do
  pruneExpiredPreviews store nowEpochSec
  let queryRes ← match missionId? with
    | some mid =>
      if mid.isEmpty then
        execParamQuery store.missionsDb
          "SELECT id, mission_id, node_id, label, port, token_hash, cwd, command, created_at, expires_at FROM mission_previews ORDER BY created_at DESC;" #[]
      else
        execParamQuery store.missionsDb
          "SELECT id, mission_id, node_id, label, port, token_hash, cwd, command, created_at, expires_at FROM mission_previews WHERE mission_id=?1 ORDER BY created_at DESC;" #[mid]
    | none =>
      execParamQuery store.missionsDb
        "SELECT id, mission_id, node_id, label, port, token_hash, cwd, command, created_at, expires_at FROM mission_previews ORDER BY created_at DESC;" #[]
  match queryRes with
  | .error _ => return #[]
  | .ok rows =>
    let mut out : Array PreviewRecord := #[]
    for i in [1:rows.size] do
      if let some r := rowToPreview? rows[i]! then
        out := out.push r
    return out

def deletePreviewRecord (store : CoreStore) (id : String) : IO Unit := do
  ensurePreviewSchema store
  discard <| execParamQuery store.missionsDb "DELETE FROM mission_previews WHERE id=?1;" #[id]

/-- Raw HTTP proxy from `orb-core` to `sandboxed-node` (works on both static `lean-mesh` workers and managed VMs). -/
def proxyToRemoteNodeRaw
    (hub? : Option RelayHub)
    (mc : ManagedComputeStore)
    (targetNodeId method pathQuery : String)
    (reqHeaders : Array (String × String))
    (body : ByteArray)
    (timeoutMs : Nat := 15000) :
    IO (Except String (Nat × String × Array (String × String) × ByteArray)) := do
  let (_, staticNodes) ← loadStaticRemoteNodes
  let cleanPath := if pathQuery.startsWith "/" then pathQuery else "/" ++ pathQuery
  if let some sn := staticNodes.find? (fun n => n.id == targetNodeId) then
    let some tok ← resolveStaticNodeToken? sn
      | return .error s!"remote node `{sn.id}` has no token in `{sn.tokenEnv}`"
    let fullUrl := sn.baseUrl ++ cleanPath
    let mut hdrs := reqHeaders.push ("Authorization", s!"Bearer {tok}")
    match ← OrbBin.HttpClient.sendRequest method fullUrl hdrs body timeoutMs.toUInt32 16777216 with
    | .error e => return .error e
    | .ok resp =>
      let mut ctype := "application/octet-stream"
      let mut outHdrs : Array (String × String) := #[]
      for (k, v) in resp.headers do
        let kl := k.toLower
        if kl == "content-type" then ctype := v
        else if kl == "location" || kl == "set-cookie" || kl == "cache-control" || kl == "etag" || kl == "vary" then
          outHdrs := outHdrs.push (k, v)
      return .ok (resp.status, ctype, outHdrs, resp.body)
  else
    let some mid ← resolveManagedMachineId? mc targetNodeId
      | return .error s!"unknown remote node `{targetNodeId}`"
    let some (_, nodeTok) ← getManagedNodeAuth? mc mid
      | return .error s!"managed node `{mid}` has no enrolled token"
    let some hub := hub?
      | return .error "relay_hub_unavailable"
    let hdrs := reqHeaders.push ("Authorization", s!"Bearer {nodeTok}")
    match ← tunnelHttpToManagedMachine hub mc mid method cleanPath hdrs body timeoutMs with
    | .error e => return .error e
    | .ok resp =>
      let mut ctype := "application/octet-stream"
      let mut outHdrs : Array (String × String) := #[]
      for (k, v) in resp.headers do
        let kl := k.toLower
        if kl == "content-type" then ctype := v
        else if kl == "location" || kl == "set-cookie" || kl == "cache-control" || kl == "etag" || kl == "vary" then
          outHdrs := outHdrs.push (k, v)
      return .ok (resp.status, ctype, outHdrs, resp.body)

def resolvePublicBaseUrl : IO String := do
  let pub := ((← IO.getEnv "SANDBOXED_PUBLIC_URL").getD "").trimAscii.toString
  return (pub.dropEndWhile (· == '/')).toString

/-- Start a supervised preview server on `targetNodeId` and persist its Core registry entry. -/
def startMissionPreview
    (store : CoreStore)
    (hub? : Option RelayHub)
    (mc : ManagedComputeStore)
    (missionId targetNodeId label cwd command : String)
    (port? : Option Nat)
    (ttlMinutes : Nat)
    (nowEpochSec : UInt64) :
    IO (Except (Nat × String) (PreviewRecord × String)) := do
  let cmd := command.trimAscii.toString
  if cmd.isEmpty then
    return .error (400, "missing command")
  if targetNodeId.isEmpty || targetNodeId == "local" then
    return .error (400, "managed previews require a remote worker or managed node")
  let effTtlMins :=
    if ttlMinutes < minTtlMinutes then minTtlMinutes
    else if ttlMinutes > maxTtlMinutes then maxTtlMinutes
    else ttlMinutes
  let ttlSecs : UInt64 := (effTtlMins * 60).toUInt64
  let id ← generateHexToken 6
  let rawToken ← generateHexToken 16
  let tokenHash := hashPreviewToken rawToken
  let mut payloadFields : Array (String × JVal) := #[
    ("id", .str id),
    ("mission_id", .str missionId),
    ("label", .str label.trimAscii.toString),
    ("cwd", .str cwd.trimAscii.toString),
    ("command", .str cmd),
    ("ttl_secs", .int (Int.ofNat ttlSecs.toNat))
  ]
  if let some p := port? then
    payloadFields := payloadFields.push ("port", .int (Int.ofNat p))
  match ← callRemoteNodeHttp hub? mc targetNodeId "POST" "/previews" (some (.obj payloadFields)) #[] 15000 with
  | .error e => return .error (502, s!"worker unreachable: {e}")
  | .ok (stCode, txt, jv?, effNodeId, _) =>
    if stCode < 200 || stCode ≥ 300 then
      let msg := (jv?.bind (·.fieldStr? "error")).getD txt
      return .error (stCode, if msg.isEmpty then s!"worker returned HTTP {stCode}" else msg)
    let assignedPort := (jv?.bind (·.fieldNat? "port")).getD (port?.getD 0)
    let effCwd := (jv?.bind (·.fieldStr? "cwd")).getD cwd
    let expAt := (jv?.bind (·.fieldNat? "expires_at")).map (·.toUInt64) |>.getD (nowEpochSec + ttlSecs)
    let pRec : PreviewRecord := {
      id := id
      missionId := missionId
      nodeId := effNodeId
      label := label.trimAscii.toString
      port := assignedPort
      tokenHash := tokenHash
      cwd := effCwd
      command := cmd
      createdAt := nowEpochSec
      expiresAt := expAt
    }
    match ← insertPreviewRecord store pRec with
    | .error e =>
      discard <| callRemoteNodeHttp hub? mc effNodeId "DELETE" s!"/previews/{id}" none #[] 5000
      return .error (500, s!"failed to persist preview: {e}")
    | .ok () =>
      return .ok (pRec, rawToken)

/-- Stop a preview server on its worker and delete its Core registry row. -/
def stopMissionPreview
    (store : CoreStore)
    (hub? : Option RelayHub)
    (mc : ManagedComputeStore)
    (id : String)
    (nowEpochSec : UInt64) :
    IO (Except (Nat × String) Bool) := do
  match ← lookupPreviewRecord? store id nowEpochSec with
  | none => return .ok false
  | some pRec =>
    discard <| callRemoteNodeHttp hub? mc pRec.nodeId "DELETE" s!"/previews/{id}" none #[] 10000
    deletePreviewRecord store id
    return .ok true

/-- Stop all active previews belonging to `missionId` (used on mission archive/delete). -/
def stopAllPreviewsForMission
    (store : CoreStore)
    (hub? : Option RelayHub)
    (mc : ManagedComputeStore)
    (missionId : String)
    (nowEpochSec : UInt64) : IO Unit := do
  if missionId.isEmpty then return
  let recs ← listPreviewRecords store (some missionId) nowEpochSec
  for r in recs do
    discard <| callRemoteNodeHttp hub? mc r.nodeId "DELETE" s!"/previews/{r.id}" none #[] 5000
    deletePreviewRecord store r.id

end OrbCore.Previews
