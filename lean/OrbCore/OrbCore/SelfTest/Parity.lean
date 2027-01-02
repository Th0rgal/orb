/-
  OrbCore.SelfTest.Parity: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
  Split out so its elaboration and clang compile run in parallel with the other parts.
-/
import OrbCore
import OrbCore.ManagedProviderTests
import OrbCore.ManagedProviderLeanciTests
import OrbCore.ManagedProviderColabTests
import OrbCore.ManagedProviderSealingTests
import OrbCore.AirVpnSettingsTests
import OrbCore.ManagedProviderAvailabilityTests
import OrbCore.ManagedSpawnActionsTests
import OrbCore.ManagedProvisioningTests
import OrbCore.ManagedResumeTests
import OrbCore.WakeupRestartTests
import OrbCore.TurnOutcomeTests
import OrbCore.RemoteGoalTests
import OrbCore.ManagedAccessTests
import OrbCore.MissionSettingsTests
import OrbCore.R17Tests
import OrbCore.R16aSecretTests
import OrbCore.LocalOriginTests
import OrbCore.FileResourcesTests
import OrbCore.ManagedTtlTests
import OrbCore.ManagedHarvestTests
import OrbCore.AutoPlacementTests
import OrbCore.HarnessProxyTests
import OrbCore.ManagedReuseTests
import OrbCore.ManagedSnapshotLifecycleTests
import OrbCore.NodeLivenessTests
import OrbCore.ComputeRollupTests
import OrbCore.MissionEventsToolTests
import OrbCore.ManagedSnapshotCatalogTests
import OrbCore.ProviderContractTests
import OrbCore.ProxyRoutingTests
import OrbCore.SettingsDocumentTests
import OrbCore.LegacyMigrationTests
import OrbCore.TenantIsolationTests
import OrbCore.DevSpendingTests
import OrbCore.ManagedBudgetTests
import OrbCore.R18LivenessTests
import OrbCore.DevOperatorTests
import OrbCore.ApprovalSignatureTests
import OrbCore.SettingsTransferTests
import OrbCore.MacTetherTests
import OrbCore.PrivdNodeAuthTests
import OrbCore.NodeReleaseTests
import OrbCore.StreamableMcpTests
import OrbCore.MachineTransferTests
import OrbCore.SelfTest.Fixtures

namespace OrbCore.SelfTest


open LeanSys.Posix
open LeanSys.Http
open LeanSys.Auth
open OrbCore.Spec
open OrbCore.Store
open OrbCore.Search
open OrbCore.Harness
open OrbCore.Proxy
open OrbCore.Managed
open OrbCore.CloudAgents
open OrbCore.MemoryAndCloud
open OrbCore.Cyber
open OrbCore.Skills
open OrbCore.QueueCont
open OrbCore.R7Core
open OrbCore.TelemetryAndVoice
open OrbCore.LegacyHydrate
open OrbCore.SecretAndApproval
open OrbCore.RemoteFleetAndRelay
open OrbCore.ProjectFilesAndController
open OrbCore.RemoteDispatch
open OrbCore.McpGateway
open OrbCore.CloudHttpAndWorker
open OrbCore.ProviderUsageAndLogin
open OrbCore.ResourcesAndSystem
open OrbCore.Control
open OrbCore.HostTests
open OrbCore.HarnessSessionRegistry
open OrbNetLeaf.TlsHttp
open OrbNetLeaf.Gzip
open LeanSys.WebSocket

set_option maxHeartbeats 800000 in
set_option maxRecDepth 8000 in
def runProdParityAndMissionMoveTests (_baseCfg : CoreConfig) : IO UInt32 := do
  let ts ← IO.monoNanosNow
  let workRoot := s!"/tmp/orb_prod_parity_{ts}"
  let dataRoot := s!"{workRoot}/.sandboxed-sh"
  let cleanup : IO Unit := do
    discard <| (IO.FS.removeDirAll workRoot).toBaseIO
  cleanup
  IO.FS.createDirAll (System.FilePath.mk s!"{dataRoot}/missions")
  IO.FS.createDirAll (System.FilePath.mk s!"{dataRoot}/project-files/verity-core/Audits")
  IO.FS.writeFile (System.FilePath.mk s!"{dataRoot}/project-files/verity-core/Audits/report.md") "# Audit\n"

  -- 1. Seed legacy `missions-prod.db` with `Pareto`, legacy `orb-folder:Audits` mission,
  -- AND exact legacy `mission_events` DDL (`sequence`/`timestamp` NOT NULL, NO `seq` column yet!)
  let legMissionsPath := s!"{dataRoot}/missions/missions-prod.db"
  let seedSql :=
    "CREATE TABLE IF NOT EXISTS missions (id TEXT PRIMARY KEY NOT NULL, title TEXT, status TEXT NOT NULL DEFAULT 'awaiting_user', backend TEXT NOT NULL DEFAULT 'codex', workspace_id TEXT NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000', working_directory TEXT, project TEXT, tags TEXT, created_at TEXT NOT NULL DEFAULT '2026-11-01T00:00:00Z', updated_at TEXT NOT NULL DEFAULT '', parent_mission_id TEXT);" ++
    "CREATE TABLE IF NOT EXISTS mission_events (id INTEGER PRIMARY KEY AUTOINCREMENT, mission_id TEXT NOT NULL, sequence INTEGER NOT NULL, event_type TEXT NOT NULL, timestamp TEXT NOT NULL, event_id TEXT, tool_call_id TEXT, tool_name TEXT, content TEXT, content_file TEXT, metadata TEXT, FOREIGN KEY (mission_id) REFERENCES missions(id) ON DELETE CASCADE);" ++
    "INSERT INTO missions(id,title,status,backend,workspace_id,working_directory,project,tags,created_at,updated_at) VALUES('8a349331-41cf-4223-a25f-459c00cd0d98','Pareto','awaiting_user','codex','00000000-0000-0000-0000-000000000000','/tmp','verity-core','[]','2026-11-10T09:00:00Z','2026-11-10T10:00:00Z');" ++
    "INSERT INTO missions(id,title,status,backend,workspace_id,working_directory,project,tags,created_at,updated_at) VALUES('c1665d11-0000-4000-8000-000000000001','Legacy Audit','completed','codex','00000000-0000-0000-0000-000000000000','/tmp','verity-core','[\"orb-folder:Audits\",\"audit\"]','2026-11-01T11:00:00Z','2026-11-01T12:00:00Z');" ++
    "INSERT INTO mission_events(mission_id,sequence,event_type,timestamp,content) VALUES('8a349331-41cf-4223-a25f-459c00cd0d98',1,'user_message','2026-11-10T09:00:01Z','Audit Pareto invariants');"
  let .ok preDb ← openSqliteDb legMissionsPath seedSql #[]
    | do cleanup; IO.eprintln "[orb-core-test] FAIL: seed legacy Pareto db failed"; return 1
  sqliteCloseRaw preDb.handle

  let store ← match ← openCoreStore dataRoot 0 "prod" with
    | .ok s => pure s
    | .error openErr => cleanup; IO.eprintln s!"[orb-core-test] FAIL: openCoreStore on Pareto db failed: {openErr}"; return 1
  let .ok () ← ensureQueueContSchema store
    | do closeCoreStore store; cleanup; IO.eprintln "[orb-core-test] FAIL: ensureQueueContSchema on Pareto db failed"; return 1
  let .ok mStore ← openManagedComputeStore s!"{dataRoot}/managed_compute.db"
    | do closeCoreStore store; cleanup; IO.eprintln "[orb-core-test] FAIL: openManagedComputeStore failed"; return 1

  let fail (msg : String) : IO UInt32 := do
    closeManagedComputeStore mStore
    closeCoreStore store
    cleanup
    IO.eprintln s!"[orb-core-test] FAIL (prod-parity): {msg}"
    return 1

  -- Verify online `orb-folder:Audits` migration preserved `updated_at` and stripped `orb-folder:` tag
  let migRows ← execParamQuery store.missionsDb
    "SELECT folder, tags, updated_at FROM missions WHERE id='c1665d11-0000-4000-8000-000000000001';" #[]
  let migFolder := match migRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let migTags := match migRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let migUpd := match migRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  if migFolder != "Audits" || (migTags.splitOn "orb-folder:").length > 1 || migUpd != "2026-11-01T12:00:00Z" then
    return (← fail s!"orb-folder online migration mismatch: folder={migFolder} tags={migTags} upd={migUpd}")

  -- 2. Verify `<encrypted v=\"1\">` AES-256-GCM + `eyJ...` HS256 JWT + `pbkdf2:` legacy hash
  let .ok key32 ← loadOrCreatePrivateKeyBytes workRoot dataRoot
    | return (← fail "loadOrCreatePrivateKeyBytes failed")
  let .ok encSecret ← encryptEnvValue key32 "super-secret-value-42"
    | return (← fail "encryptEnvValue failed")
  let .ok decSecret ← decryptEnvValue (some key32) encSecret
    | return (← fail "decryptEnvValue failed")
  if !isEncryptedValue encSecret || decSecret != "super-secret-value-42" then
    return (← fail s!"encrypted v=1 roundtrip mismatch: enc={encSecret} dec={decSecret}")

  let jwtSec := "prod-parity-jwt-secret-0123456789abcdef"
  let nowSec : UInt64 := 1794400000
  let .ok hsAdminId ← bootstrapUsersAndBackfill store #[("admin", "strong-prod-pass-1234")] s!"{nowSec}"
    | return (← fail "HS256 admin fixture bootstrap failed")
  let hsJwt := issueHs256Jwt jwtSec hsAdminId "admin" nowSec (nowSec + 86400) "admin"
  if !hsJwt.startsWith "eyJ" || (verifyHs256Jwt? jwtSec hsJwt nowSec).isNone then
    return (← fail "HS256 JWT roundtrip failed")

  let cfg : CoreConfig := {
    host := "127.0.0.1"
    port := 3000
    workingDir := workRoot
    devMode := false
    dashboardPassword := "strong-prod-pass-1234"
    jwtSecret := jwtSec
  }
  let _ ← bootstrapUsersAndBackfill store #[("admin", cfg.dashboardPassword)] s!"{nowSec}"
  hydrateLegacyDataDir workRoot dataRoot store mStore "" false
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET owner_user_id=?1,project=?2 WHERE id IN ('8a349331-41cf-4223-a25f-459c00cd0d98','c1665d11-0000-4000-8000-000000000001');"
    #[hsAdminId, s!"{hsAdminId}:verity-core"]
  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true, dailyCapCents := 5000, maxConcurrent := 20 } : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (0 : UInt64)
  let bHub ← newBroadcastHub
  let rHub ← newRelayHub 0
  let cHub ← newCloudRuntimeHub
  let pHub ← newProviderRuntimeHub
  let sHub ← newSystemRuntimeHub
  let appSt : CoreAppState := {
    cfg := { cfg with githubClientId := "Ov23liTestClientId" }
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef
    proxyCooldownsRef := cooldownsRef
    seqRef := seqRef
    managedStore? := some mStore
    broadcastHub? := some bHub
    relayHub? := some rHub
    cloudHub? := some cHub
    providerHub? := some pHub
    systemHub? := some sHub
  }

  let sendJson (method path tok body : String) : IO (Nat × String) := do
    let bBytes := body.toUTF8
    let authLine := if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n"
    let rawWire :=
      (s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authLine}" ++
       s!"Content-Type: application/json\r\nContent-Length: {bBytes.size}\r\n\r\n").toUTF8 ++ bBytes
    match parseRequest rawWire none with
    | .error _ => return (599, "parse_err")
    | .ok req =>
      match ← dispatchCoreRequest appSt req nowSec with
      | .error _ => return (101, "")
      | .ok r => return (r.status, (String.fromUTF8? r.body).getD "")

  -- Authenticate with `eyJ...` HS256 JWT and list `verity-core` missions
  let (listSt, listBody) ← sendJson "GET" "/api/control/missions?project=verity-core" hsJwt ""
  if listSt != 200 ||
     (listBody.splitOn "8a349331-41cf-4223-a25f-459c00cd0d98").length < 2 ||
     (listBody.splitOn "\"folder\":\"Audits\"").length < 2 then
    return (← fail s!"GET /api/control/missions with eyJ JWT failed: {listSt} {listBody}")

  -- Verify legacy `mission_events` (`sequence=1`, `seq=0`, `content`) works on `/messages` + sync replay + follow-up `/api/control/message`
  let (msgGetSt, msgGetBody) ← sendJson "GET" "/api/control/missions/8a349331-41cf-4223-a25f-459c00cd0d98/messages" hsJwt ""
  let replayRes ← queryMissionSyncReplayFrames store "8a349331-41cf-4223-a25f-459c00cd0d98" (some 0)
  let (postMsgSt, _) ← sendJson "POST" "/api/control/message" hsJwt
    "{\"mission_id\":\"8a349331-41cf-4223-a25f-459c00cd0d98\",\"spawn_harness\":false,\"content\":\"Follow-up on Pareto\"}"
  let replayOk := match replayRes with
    | .ok (frames, maxSeq, false) => frames.size == 1 && maxSeq == 1
    | _ => false
  if msgGetSt != 200 || (msgGetBody.splitOn "Audit Pareto invariants").length < 2 || !replayOk || postMsgSt != 200 then
    return (← fail s!"legacy mission_events messages/replay/post failed: get={msgGetSt}:{msgGetBody} replayOk={replayOk} post={postMsgSt}")

  -- 3. Move `Pareto` into `Audits` inside `verity-core` (`POST /api/control/missions/move`)
  let (_, subQ) ← registerSseSubscriber bHub none
  let (mvSt, mvBody) ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"8a349331-41cf-4223-a25f-459c00cd0d98\"],\"project\":\"verity-core\",\"folder\":\"Audits\",\"client_op_id\":101,\"client_id\":\"cli-1\"}"
  let sseEvs ← subQ.get
  let pRows ← execParamQuery store.missionsDb
    "SELECT folder, placement_revision, updated_at FROM missions WHERE id='8a349331-41cf-4223-a25f-459c00cd0d98';" #[]
  let pFolder := match pRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let pRev := match pRows with | .ok rs => ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0 | .error _ => 0
  let pUpd := match pRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  if mvSt != 200 || pFolder != "Audits" || pRev < 2 || pUpd != "2026-11-10T10:00:00Z" ||
     sseEvs.isEmpty || (mvBody.splitOn "\"client_op_id\":101").length < 2 then
    return (← fail s!"Pareto move failed: st={mvSt} body={mvBody} folder={pFolder} rev={pRev} upd={pUpd} sse={sseEvs.size}")

  -- Fork group leader vs non-leader + `/btw` side child (`folder = ""`)
  -- `f-lead` has the newer `updated_at` (`11:05`), so `f-lead` is the fork group leader and `f-child` (`11:01`) is a non-leader version.
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO missions(id,title,status,backend,working_directory,project,folder,tags,created_at,updated_at) VALUES" ++
     "('f-lead','Leader','awaiting_user','codex','/tmp','verity-core','Specs','[]','2026-11-10T11:00:00Z','2026-11-10T11:05:00Z')," ++
     "('f-child','Fork Child','awaiting_user','codex','/tmp','verity-core','Specs','[\"fork-of:f-lead\"]','2026-11-10T11:01:00Z','2026-11-10T11:01:00Z')," ++
     "('f-btw','Side Question','awaiting_user','codex','/tmp','verity-core','','[\"btw-parent:f-lead\"]','2026-11-10T11:02:00Z','2026-11-10T11:02:00Z');") #[]
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET parent_mission_id='f-lead' WHERE id='f-child';" #[]
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET owner_user_id=?1,project=?2 WHERE id IN ('f-lead','f-child','f-btw');"
    #[hsAdminId, s!"{hsAdminId}:verity-core"]
  let (mvChildSt, _) ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"f-child\"],\"project\":\"verity-core\",\"folder\":\"Drafts\"}"
  let leadAfterChild ← execParamQuery store.missionsDb "SELECT folder FROM missions WHERE id='f-lead';" #[]
  let leadF1 := match leadAfterChild with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let _ ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"f-child\"],\"project\":\"verity-core\",\"folder\":\"Specs\"}"
  let (mvLeadSt, _) ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"f-lead\"],\"project\":\"verity-core\",\"folder\":\"Reviews\"}"
  let famRows ← execParamQuery store.missionsDb
    "SELECT id, folder FROM missions WHERE id IN ('f-lead','f-child','f-btw') ORDER BY id ASC;" #[]
  let famStr := match famRows with | .ok rs => rowsToJsonArray rs | .error _ => ""
  if mvChildSt != 200 || leadF1 != "Specs" || mvLeadSt != 200 ||
     (famStr.splitOn "\"id\":\"f-child\",\"folder\":\"Reviews\"").length < 2 ||
     (famStr.splitOn "\"id\":\"f-btw\",\"folder\":\"\"").length < 2 then
    return (← fail s!"fork/btw move family rules failed: leadF1={leadF1} fam={famStr}")

  -- Cross-project `409 approval_transfer_confirmation_required` + `revoke` + `mcp_sessions_v1` live rebind
  IO.FS.writeFile (System.FilePath.mk s!"{dataRoot}/secret_broker.json")
    "{\"grants\":[{\"id\":\"g-1\",\"mission_id\":\"8a349331-41cf-4223-a25f-459c00cd0d98\",\"secret_name\":\"ETH_RPC\",\"project\":\"verity-core\"}],\"requests\":[]}"
  let (mcpSessSt, mcpSessBody) ← sendJson "POST" "/api/mcp/session" hsJwt
    "{\"mission_id\":\"8a349331-41cf-4223-a25f-459c00cd0d98\",\"role\":\"executor\",\"project\":\"verity-core\"}"
  let (xpCheckSt, xpCheckBody) ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"8a349331-41cf-4223-a25f-459c00cd0d98\"],\"project\":\"paloma\",\"folder\":\"\",\"approval_policy\":\"check\"}"
  let (xpRevSt, _) ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"8a349331-41cf-4223-a25f-459c00cd0d98\"],\"project\":\"paloma\",\"folder\":\"\",\"approval_policy\":\"revoke\"}"
  let rebRows ← execParamQuery store.projectsDb
    "SELECT project_scope FROM mcp_sessions_v1 WHERE mission_id='8a349331-41cf-4223-a25f-459c00cd0d98';" #[]
  let rebScope := match rebRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if mcpSessSt != 200 || xpCheckSt != 409 ||
     (xpCheckBody.splitOn "approval_transfer_confirmation_required").length < 2 ||
     xpRevSt != 200 || rebScope != s!"{hsAdminId}:paloma" then
    return (← fail s!"cross-project approval/MCP rebind failed: sess={mcpSessSt}:{mcpSessBody} chk={xpCheckSt}:{xpCheckBody} rev={xpRevSt} reb={rebScope}")

  -- Move Pareto back into `verity-core` / `Audits`, then rename folder `Audits` -> `SecurityAudits` via `/file/transfer`
  let _ ← sendJson "POST" "/api/control/missions/move" hsJwt
    "{\"mission_ids\":[\"8a349331-41cf-4223-a25f-459c00cd0d98\"],\"project\":\"verity-core\",\"folder\":\"Audits\",\"approval_policy\":\"keep\"}"
  let (tfSt, tfBody) ← sendJson "POST" "/api/projects/verity-core/file/transfer" hsJwt
    "{\"path\":\"Audits\",\"destination\":\"SecurityAudits\",\"copy\":false}"
  let cascRows ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM missions WHERE project=?1 AND folder='SecurityAudits';" #[s!"{hsAdminId}:verity-core"]
  let cascCnt := match cascRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  if tfSt != 200 || cascCnt != 2 || (tfBody.splitOn "\"folder\":\"SecurityAudits\"").length < 3 then
    return (← fail s!"project folder transfer cascade failed: st={tfSt} body={tfBody} cnt={cascCnt}")

  -- 4. MCP tool call (`list_projects`, `get_compute_fleet`) + Legacy Hermes `mcp1.*` coordinator token compatibility
  let legMcpDerivedKey := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes s!"sandboxed-mcp-v1:{jwtSec}".toUTF8)
  let legMcpHdr := OrbBin.PosixExt.base64Encode "{\"typ\":\"JWT\",\"alg\":\"HS256\"}".toUTF8 true false
  let legMcpPay := OrbBin.PosixExt.base64Encode s!"\{\"sub\":\"prod\",\"username\":\"prod\",\"role\":\"coordinator\",\"mission_id\":null,\"project\":null,\"session_id\":\"f3f30e30-a193-464c-bd71-28cda258ef64\",\"exp\":{nowSec + 3600}}".toUTF8 true false
  let legMcpSig := OrbBin.PosixExt.base64Encode (LeanSys.Auth.hmacSha256Bytes legMcpDerivedKey.toUTF8 s!"{legMcpHdr}.{legMcpPay}".toUTF8) true false
  let legHermesTok := s!"mcp1.{legMcpHdr}.{legMcpPay}.{legMcpSig}"
  let _ ← execParamQuery store.projectsDb
    "INSERT INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind) VALUES('f3f30e30-a193-464c-bd71-28cda258ef64','prod','',?1,0,'mission');"
    #[s!"{nowSec + 3600}"]
  let (legCapSt, legCapBody) ← sendJson "GET" "/api/mcp/capabilities" legHermesTok ""
  let (legRenewSt, legRenewBody) ← sendJson "POST" "/api/mcp/renew" legHermesTok "{}"
  if legCapSt != 200 || (legCapBody.splitOn "\"role\":\"coordinator\"").length < 2 || legRenewSt != 200 then
    return (← fail s!"legacy Hermes mcp1 token failed: cap={legCapSt}:{legCapBody} renew={legRenewSt}:{legRenewBody}")

  let (mcpCallSt, mcpCallBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"list_projects\",\"arguments\":{}}"
  let (mcpFleetSt, mcpFleetBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"get_compute_fleet\",\"arguments\":{}}"
  if mcpCallSt != 200 || (mcpCallBody.splitOn "\"ok\":true").length < 2 ||
     mcpFleetSt != 200 || (mcpFleetBody.splitOn "\"ok\":true").length < 2 then
    return (← fail s!"MCP gateway call failed: proj={mcpCallSt}:{mcpCallBody} fleet={mcpFleetSt}:{mcpFleetBody}")

  -- 4b. Project roster parity (`listProjectsJVal`): no phantom inferred mission-tag projects,
  --     `routes.json` alias folding (`verity` -> `verity-core`), and `board-overrides.json` archiving.
  let _ ← execParamQuery store.missionsDb
    "INSERT OR IGNORE INTO missions(id,status,title,project,folder,owner_user_id,created_at,updated_at) VALUES('m-phantom-proj','completed','Old','verity-phase1k-fix','','prod','2026-08-05T00:00:00Z','2026-08-05T00:00:00Z');" #[]
  let _ ← OrbCore.ProjectFilesAndController.upsertProjectRecord store "verity" "verity" "Legacy Verity" "" "active" "" "2026-08-16T00:00:00Z" (some "prod")
  let _ ← OrbCore.ProjectFilesAndController.upsertProjectRecord store "verity-core" "verity-core" "Ethereum" "" "active" "" "2026-11-12T00:00:00Z" (some "prod")
  let _ ← OrbCore.ProjectFilesAndController.upsertProjectRecord store "sandboxed-sh-dev" "sandboxed-sh-dev" "sandboxed-sh-dev" "" "active" "" "2026-11-12T00:00:00Z" (some "prod")
  let hermesProjDir := s!"{workRoot}/.hermes-projects-test"
  IO.FS.createDirAll (System.FilePath.mk hermesProjDir)
  IO.FS.writeFile (System.FilePath.mk s!"{hermesProjDir}/routes.json") "{\"verity\":\"verity-core\"}"
  IO.FS.writeFile (System.FilePath.mk s!"{hermesProjDir}/board-overrides.json") "{\"sandboxed-sh-dev\":\"archived\",\"verity\":\"archived\"}"
  let dedupedProjs ← OrbCore.ProjectFilesAndController.listProjectsJVal store "prod" "prod" false false (some hermesProjDir)
  let dedupedJson := OrbBin.Json.renderCompact (.arr dedupedProjs)
  if (dedupedJson.splitOn "\"slug\":\"verity-phase1k-fix\"").length > 1 ||
     (dedupedJson.splitOn "\"slug\":\"verity\"").length > 1 ||
     (dedupedJson.splitOn "\"slug\":\"sandboxed-sh-dev\"").length > 1 ||
     (dedupedJson.splitOn "\"slug\":\"verity-core\"").length != 2 ||
     (dedupedJson.splitOn "\"title\":\"Ethereum\"").length < 2 then
    return (← fail s!"listProjectsJVal alias/override/phantom parity failed: {dedupedJson}")

  let fleetBoat : ManagedFleetState := { enabled := true, boatEnabled := true, dailyCapCents := 5000, maxConcurrent := 20 }
  let .ok () ← saveManagedFleetConfig mStore true true 5000 0 20
    | return (← fail "enable managed provider fixture failed")
  let vmBoat : ManagedMachine := {
    id := "vm-boat-1", sandboxName := "orb-managed-vm-boat-1", provider := "boat",
    size := "medium", status := "ready", spentCents := 0, nodeBootEpoch := 1, deletableAtSec := nowSec + 3600
  }
  let .ok _ ← provisionReadyFixture mStore fleetBoat vmBoat nowSec
    | return (← fail "provisionManagedMachine vm-boat-1 failed")
  let .ok () ← putEnrollmentToken mStore "vm-boat-1" "enroll-secret-1"
    | return (← fail "putEnrollmentToken vm-boat-1 failed")
  let (enrSt, enrBody) ← sendJson "POST" "/api/managed-machines/enroll" ""
    "{\"machine_id\":\"vm-boat-1\",\"enroll_token\":\"enroll-secret-1\",\"node_boot_epoch\":1}"
  let nodeTok := ((OrbBin.Json.parse enrBody).toOption.getD (.obj #[]) |>.fieldStr? "node_token").getD ""
  if enrSt != 200 || nodeTok.isEmpty then
    return (← fail s!"managed node enroll failed: {enrSt} {enrBody}")

  let pollWorker ← IO.asTask (prio := .dedicated) do
    for _ in [0:40] do
      let pollWire :=
        (s!"GET /api/managed-machines/relay/poll HTTP/1.1\r\nHost: 127.0.0.1\r\n" ++
         s!"Authorization: Bearer {nodeTok}\r\nX-Orb-Machine-Id: vm-boat-1\r\nX-Orb-Boot-Epoch: 1\r\n\r\n").toUTF8
      if let .ok pReq := parseRequest pollWire none then
        if let .ok pResp ← dispatchCoreRequest appSt pReq nowSec then
          let pStr := (String.fromUTF8? pResp.body).getD "[]"
          if let .ok (.arr reqs) := OrbBin.Json.parse pStr then
            if let some r0 := reqs[0]? then
              let rid := (r0.fieldStr? "id").getD ""
              if !rid.isEmpty then
                let b64 := OrbBin.PosixExt.base64Encode "{\"healthy\":true}".toUTF8
                let respBody := s!"\{\"id\":{jsonEscape rid},\"status\":200,\"headers\":[[\"Content-Type\",\"application/json\"]],\"body_b64\":{jsonEscape b64}}"
                let rbBytes := respBody.toUTF8
                let respWire :=
                  (s!"POST /api/managed-machines/relay/respond HTTP/1.1\r\nHost: 127.0.0.1\r\n" ++
                   s!"Authorization: Bearer {nodeTok}\r\nX-Orb-Machine-Id: vm-boat-1\r\nX-Orb-Boot-Epoch: 1\r\n" ++
                   s!"Content-Type: application/json\r\nContent-Length: {rbBytes.size}\r\n\r\n").toUTF8 ++ rbBytes
                if let .ok rReq := parseRequest respWire none then
                  discard <| dispatchCoreRequest appSt rReq nowSec
                return true
      IO.sleep 20
    return false

  let tunRes ← tunnelHttpToManagedMachine rHub mStore "vm-boat-1" "GET" "/heartbeat" #[] ByteArray.empty 2000
  discard <| IO.ofExcept (← IO.wait pollWorker)
  match tunRes with
  | .error e => return (← fail s!"tunnelHttpToManagedMachine failed: {e}")
  | .ok tResp =>
    let tStr := (String.fromUTF8? tResp.body).getD ""
    if tResp.status != 200 || (tStr.splitOn "\"healthy\":true").length < 2 then
      return (← fail s!"tunnelHttpToManagedMachine response mismatch: st={tResp.status} body={tStr}")

  -- 5. Client/Cloud/Resources/System/Providers Parity Surface (`orb-core` cutover)
  let (caSt, caBody) ← sendJson "GET" "/api/cloud/accounts" hsJwt ""
  if caSt != 200 || (caBody.splitOn "\"grok-default\"").length < 2 ||
     (caBody.splitOn "\"cursor-default\"").length < 2 || (caBody.splitOn "\"paloma\"").length < 2 then
    return (← fail s!"GET /api/cloud/accounts failed: {caSt} {caBody}")

  let (cuSt, cuBody) ← sendJson "GET" "/api/cloud/usage" hsJwt ""
  if cuSt != 200 || (cuBody.splitOn "\"accounts\"").length < 2 then
    return (← fail s!"GET /api/cloud/usage failed: {cuSt} {cuBody}")

  let (roSt, roBody) ← sendJson "GET" "/api/resources/overview?range=6h&scope=all" hsJwt ""
  if roSt != 200 || (roBody.splitOn "\"core:host\"").length < 2 ||
     (roBody.splitOn "\"timestamps_ms\"").length < 2 || (roBody.splitOn "\"bucket_seconds\":300").length < 2 ||
     (roBody.splitOn "\"pools\"").length < 2 || (roBody.splitOn "\"links\"").length < 2 then
    return (← fail s!"GET /api/resources/overview failed: {roSt} {roBody}")

  -- The Bitwarden token lives in `settings.bitwarden.encrypted_access_token`, is never returned by
  -- `/api/settings`, and is not erased when a client writes its redacted settings copy back.
  let (bwPutSt, _) ← sendJson "PUT" "/api/bitwarden/config" hsJwt "{\"access_token\":\"0.test-token\"}"
  let (bwDaSt, _) ← sendJson "PUT" "/api/bitwarden/default-access/misc" hsJwt "{\"bitwarden_projects\":[\"proj-1\"]}"
  let (setSt, setBody) ← sendJson "GET" "/api/settings" hsJwt ""
  let (setPutSt, _) ← sendJson "PUT" "/api/settings" hsJwt "{\"bitwarden\":{},\"auto_cleanup_days\":7}"
  let (bwStSt, bwStBody) ← sendJson "GET" "/api/bitwarden/status" hsJwt ""
  if bwPutSt != 200 || bwDaSt != 200 || setSt != 200 || setPutSt != 200 || bwStSt != 200 ||
     (setBody.splitOn "access_token").length != 1 || (setBody.splitOn "\"default_access\"").length < 2 ||
     (bwStBody.splitOn "\"configured\":true").length < 2 then
    return (← fail s!"Bitwarden settings contract failed: put={bwPutSt} da={bwDaSt} settings={setSt}:{setBody} status={bwStSt}:{bwStBody}")
  let (bwDelSt, _) ← sendJson "DELETE" "/api/bitwarden/config" hsJwt ""
  let (bwSt2St, bwSt2Body) ← sendJson "GET" "/api/bitwarden/status" hsJwt ""
  let (_, setBody2) ← sendJson "GET" "/api/settings" hsJwt ""
  if bwDelSt != 200 || bwSt2St != 200 || (bwSt2Body.splitOn "\"configured\":false").length < 2 ||
     (setBody2.splitOn "\"proj-1\"").length < 2 then
    return (← fail s!"Bitwarden disconnect should drop only the token: status={bwSt2Body} settings={setBody2}")

  -- `POST /api/control/missions/:id/status`: archive and reopen a stopped mission; refuse unknown
  -- statuses, unknown missions and missions with a live run.
  discard <| execParamQuery store.missionsDb
    "INSERT INTO missions(id,title,status,backend,working_directory,updated_at,owner_user_id) VALUES('m-status-route','Status route','completed','opencode','/tmp','2026-11-12T00:00:00Z',?1);" #[hsAdminId]
  let (ackSt, ackBody) ← sendJson "POST" "/api/control/missions/m-status-route/status" hsJwt "{\"status\":\"acknowledged\"}"
  let ackRows ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id='m-status-route';" #[]
  let (reopenSt, _) ← sendJson "POST" "/api/control/missions/m-status-route/status" hsJwt "{\"status\":\"paused\"}"
  let (badSt, _) ← sendJson "POST" "/api/control/missions/m-status-route/status" hsJwt "{\"status\":\"banana\"}"
  let (missingSt, _) ← sendJson "POST" "/api/control/missions/m-no-such-mission/status" hsJwt "{\"status\":\"acknowledged\"}"
  let ackStored := match ackRows with
    | .ok rows => rows.size > 1 && rows[1]! == #["acknowledged"]
    | .error _ => false
  if ackSt != 200 || !ackStored || reopenSt != 200 || badSt != 400 || (missingSt != 404 && missingSt != 403) then
    return (← fail s!"mission status route failed: ack={ackSt}:{ackBody} stored={ackStored} reopen={reopenSt} bad={badSt} missing={missingSt}")
  -- This store may carry the current `mission_runs` shape or the legacy one; exactly one insert applies.
  discard <| execParamQuery store.missionsDb
    "INSERT INTO mission_runs(id,mission_id,generation,execution_state) VALUES('run-status-route','m-status-route',1,'running');" #[]
  discard <| execParamQuery store.missionsDb
    "INSERT INTO mission_runs(run_id,mission_id,generation,execution_state,started_at) VALUES('run-status-route','m-status-route',1,'running','2026-11-12T00:00:00Z');" #[]
  let (liveSt, _) ← sendJson "POST" "/api/control/missions/m-status-route/status" hsJwt "{\"status\":\"acknowledged\"}"
  if liveSt != 409 then
    return (← fail s!"status change over a live run must be refused, got {liveSt}")

  let (puSt, puBody) ← sendJson "GET" "/api/ai/providers/usage" hsJwt ""
  if puSt != 200 || (puBody.splitOn "\"entries\"").length < 2 || (puBody.splitOn "\"refresh_after_seconds\"").length < 2 then
    return (← fail s!"GET /api/ai/providers/usage failed: {puSt} {puBody}")

  let (usSt, usBody) ← sendJson "GET" "/api/ai/usage/summary?window=24h" hsJwt ""
  let (mrhSt, mrhBody) ← sendJson "GET" "/api/model-routing/health" hsJwt ""
  if usSt != 200 || (usBody.splitOn "\"totals\"").length < 2 || mrhSt != 200 then
    return (← fail s!"AI usage summary / model-routing health failed: us={usSt}:{usBody} mrh={mrhSt}:{mrhBody}")

  let (frSt, frBody) ← sendJson "POST" "/api/file-resources" hsJwt "{\"action\":\"roots\"}"
  let (fsSt, fsBody) ← sendJson "GET" "/api/fs/list" hsJwt ""
  if frSt != 200 || (frBody.splitOn "\"sources\"").length < 2 || fsSt != 200 || !fsBody.trimAscii.toString.startsWith "[" then
    return (← fail s!"file-resources / fs/list failed: fr={frSt}:{frBody} fs={fsSt}:{fsBody}")

  IO.eprintln s!"{← IO.monoMsNow} START prod parity: GET /api/software"
  let (swSt, swBody) ← sendJson "GET" "/api/software" hsJwt ""
  IO.eprintln s!"{← IO.monoMsNow} END prod parity: GET /api/software rc={swSt}"
  let (msSt, msBody) ← sendJson "GET" "/api/mesh/status" hsJwt ""
  let (ghSt, ghBody) ← sendJson "GET" "/api/integrations/github/status" hsJwt ""
  if swSt != 200 || (swBody.splitOn "\"node_name\":\"orb-core\"").length < 2 ||
     msSt != 200 || (msBody.splitOn "\"formal_verified\":true").length < 2 ||
     ghSt != 200 || (ghBody.splitOn "\"configured\":true").length < 2 then
    return (← fail s!"software/mesh/github status failed: sw={swSt}:{swBody} ms={msSt}:{msBody} gh={ghSt}:{ghBody}")

  let (idSt, idBody) ← sendJson "POST" "/api/control/missions/8a349331-41cf-4223-a25f-459c00cd0d98/inbox-digest" hsJwt "{}"
  let (ndSt, ndBody) ← sendJson "GET" "/api/nodes" hsJwt ""
  if idSt != 200 || (idBody.splitOn "\"schemaVersion\":7").length < 2 ||
     ndSt != 200 || (ndBody.splitOn "\"name\":\"orb-core\"").length < 2 then
    return (← fail s!"inbox-digest / nodes failed: id={idSt}:{idBody} nd={ndSt}:{ndBody}")

  let digestMissionId := "8a349331-41cf-4223-a25f-459c00cd0d98"
  let digestResolution (question chosen reason timestamp : String) : OrbBin.Json.JVal :=
    .obj #[("question", .str question), ("chosen", .str chosen), ("reason", .str reason), ("timestamp", .str timestamp)]
  let laterDecision := digestResolution "Keep the report?" "keep" "timeout" "2026-11-10T10:02:00Z"
  let firstDecision := digestResolution "Run the audit?" "run" "afk" "2026-11-10T10:01:00Z"
  let humanDecision := digestResolution "Review the patch?" "review" "human" "2026-11-10T10:03:00Z"
  let .ok _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,request_id,decision_resolution,error) VALUES " ++
     "('digest-later',?1,1,3,'digest-later',?2,''),('digest-first',?1,1,4,'digest-first',?3,'')," ++
     "('digest-human',?1,1,3,'digest-human',?4,''),('digest-pending',?1,1,4,'digest-pending','{}','')," ++
     "('digest-stale',?1,1,3,'digest-stale',?2,'stale_run_generation');")
    #[digestMissionId, OrbBin.Json.renderCompact laterDecision, OrbBin.Json.renderCompact firstDecision, OrbBin.Json.renderCompact humanDecision]
    | return (← fail "inbox-digest decision fixture failed")
  let (recapSt, recapBody) ← sendJson "POST" s!"/api/control/missions/{digestMissionId}/inbox-digest" hsJwt "{}"
  let (decisionDetailSt, decisionDetailBody) ← sendJson "GET" s!"/api/control/missions/{digestMissionId}" hsJwt ""
  let priorDigest := (OrbBin.Json.parse idBody).toOption.getD (.obj #[])
  let recap := (OrbBin.Json.parse recapBody).toOption.getD (.obj #[])
  let decisionDetail := (OrbBin.Json.parse decisionDetailBody).toOption.getD (.obj #[])
  let orderedDecisions := some #[firstDecision, laterDecision]
  if recapSt != 200 || decisionDetailSt != 200 || (priorDigest.fieldArr? "autonomous_decisions").map Array.size != some 0 ||
      recap.fieldStr? "sourceRevision" == priorDigest.fieldStr? "sourceRevision" ||
      (recap.fieldArr? "autonomous_decisions").map (·.map OrbBin.Json.renderCompact) != orderedDecisions.map (·.map OrbBin.Json.renderCompact) ||
      (decisionDetail.fieldArr? "autonomous_decisions").map (·.map OrbBin.Json.renderCompact) != orderedDecisions.map (·.map OrbBin.Json.renderCompact) then
    return (← fail "inbox-digest and mission metadata must retain ordered autonomous decisions and refresh the cache")

  -- Verify `GET /api/remote-nodes` includes static fleet nodes, flattened heartbeat fields,
  -- `enabled: true`, `remote_launch.typed: true`, and persisted `node_state.json` cordons.
  let .ok fleetMember ← createUserRecord store "fleet-reader" "fleet-reader-passphrase-1234" "member" none none "t"
    | return (← fail "remote-nodes member fixture failed")
  let fleetMemberToken := mintSessionTokenV2 jwtSec fleetMember.id fleetMember.role fleetMember.sessionEpoch (nowSec + 600)
  let .ok (mockHbFd, mockHbPort) ← tcpListen "127.0.0.1" 0 8
    | return (← fail "tcpListen mockHbFd failed")
  let hbTask ← IO.asTask (prio := .dedicated) do
    for _ in [0:4] do
      if let .ok cfd ← tcpAcceptPoll mockHbFd 3000 then
        discard <| readCoreHttpRequestFromFd cfd 1000
        let hbJson :=
          "{\"build\":\"fleet-build-secret\",\"build_sha\":\"fleet-sha-secret\",\"binary_sha256\":{\"sandboxed-node\":\"fleet-digest-secret\"}," ++
          "\"version\":\"1.3.0-lean4\",\"protocol_version\":2,\"capacity_total\":10,\"capacity_available\":9," ++
          "\"active_leases\":1,\"active_jobs\":1,\"queued_jobs\":0,\"cpu_total\":8," ++
          "\"mem_total_bytes\":68719476736,\"mem_available_bytes\":51539607552," ++
          "\"disk_total_bytes\":500000000000,\"disk_available_bytes\":400000000000," ++
          "\"lean_runtime_ready\":true,\"labels\":[\"lean\",\"docker\",\"high-memory\"],\"cordoned\":false}"
        let respBytes := encodeCoreHttpResponse (jsonResponse 200 hbJson)
        discard <| writeAll cfd respBytes false
        discard <| closeFd cfd
    discard <| closeFd mockHbFd
  IO.FS.writeFile (System.FilePath.mk s!"{dataRoot}/node_state.json") "{\"cordoned\":[\"sepolia\"]}\n"
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
  OrbBin.PosixExt.setenvVar "SANDBOXED_PROXY_PUBLIC_URL" "https://orbrouter.thomas.md"
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES"
    s!"ashur=http://127.0.0.1:{mockHbPort}|ORB_TEST_ASHUR_TOK,sepolia=http://127.0.0.1:{mockHbPort}|ORB_TEST_SEPOLIA_TOK"
  OrbBin.PosixExt.setenvVar "ORB_TEST_ASHUR_TOK" "tok-ashur-1"
  OrbBin.PosixExt.setenvVar "ORB_TEST_SEPOLIA_TOK" "tok-sepolia-1"
  let (rnSt, rnBody) ← sendJson "GET" "/api/remote-nodes" hsJwt ""
  let (memberFleetSt, memberFleetBody) ← sendJson "GET" "/api/remote-nodes" fleetMemberToken ""
  -- Real parsed/authenticated request through dispatchCoreRequest; both flat
  -- metadata and the nested heartbeat must be redacted, with an admin control.
  let fleetMetadata := #["build_sha", "binary_sha256", "fleet-build-secret", "fleet-sha-secret", "fleet-digest-secret"]
  if memberFleetSt != 200 || (memberFleetBody.splitOn "\"id\":\"ashur\"").length < 2 ||
      fleetMetadata.any (fun key => (memberFleetBody.splitOn key).length > 1) ||
      !fleetMetadata.all (fun key => (rnBody.splitOn key).length > 1) then
    return (← fail s!"remote_nodes_member_request_redacts_build_metadata: admin={rnSt}:{rnBody} member={memberFleetSt}:{memberFleetBody}")
  let (cordonSt, cordonBody) ← sendJson "POST" "/api/nodes/ashur/cordon" hsJwt "{}"
  let (uncordonSt, uncordonBody) ← sendJson "POST" "/api/nodes/sepolia/uncordon" hsJwt "{}"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_PROXY_PUBLIC_URL"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
  OrbBin.PosixExt.unsetenvVar "ORB_TEST_ASHUR_TOK"
  OrbBin.PosixExt.unsetenvVar "ORB_TEST_SEPOLIA_TOK"
  discard <| IO.ofExcept (← IO.wait hbTask)
  let afterCordons ← OrbCore.RemoteFleetAndRelay.loadPersistedNodeCordons dataRoot
  if rnSt != 200 ||
     (rnBody.splitOn "\"enabled\":true").length < 2 ||
     (rnBody.splitOn "\"typed\":true").length < 2 ||
     (rnBody.splitOn "\"proxy_url_configured\":true").length < 2 ||
     (rnBody.splitOn "\"id\":\"ashur\"").length < 2 ||
     (rnBody.splitOn "\"high-memory\"").length < 2 ||
     (rnBody.splitOn "\"cpu_total\":8").length < 2 ||
     (rnBody.splitOn "\"core_colocated\":true").length < 2 ||
     cordonSt != 200 || (cordonBody.splitOn "\"changed\":true").length < 2 ||
     uncordonSt != 200 || (uncordonBody.splitOn "\"changed\":true").length < 2 ||
     !afterCordons.contains "ashur" || afterCordons.contains "sepolia" then
    return (← fail s!"GET /api/remote-nodes or static cordon persistence failed: rn={rnSt}:{rnBody} cordon={cordonSt}:{cordonBody} after={afterCordons}")

  -- Static node connect-hang bounded wait & heartbeat cache preservation (`buildComputeFleetJVal` / `GET /api/remote-nodes`):
  -- (a) Two static nodes, one answering on loopback and one at a local listener whose accept queue is full
  --     (so `connect()` never completes while the listener stays open): `buildComputeFleetJVal` returns within
  --     3500 ms (2500 ms probe deadline + scheduling margin), the answering node is reported online as today,
  --     and the unfinished node is reported as an offline static row with `available_slots = 0` and non-empty `error`.
  -- (b) All static nodes answering: reply is unchanged from today (`rnBody` above + both online below).
  -- (c) When `node_heartbeats.json` holds a cached entry for the unfinished node, `NodeLiveness.applyCache`
  --     populates `last_seen`, `cpu_total`, `mem_total_bytes`, `disk_total_bytes`, `capacity_total`, and `version`
  --     from the cache, sets `capacity_cached = true`, and keeps live fields (`capacity_available`, `mem_available_bytes`,
  --     `disk_available_bytes`, `active_jobs`, `active_leases`, `queued_jobs`) `null` and `available_slots = 0`.
  let .ok (ansFd, ansPort) ← tcpListen "127.0.0.1" 0 8
    | return (← fail "tcpListen ansFd failed")
  let ansTask ← IO.asTask (prio := .dedicated) do
    for _ in [0:3] do
      if let .ok cfd ← tcpAcceptPoll ansFd 5000 then
        discard <| readCoreHttpRequestFromFd cfd 1000
        let hbJson :=
          "{\"version\":\"1.3.0-lean4\",\"protocol_version\":2,\"capacity_total\":10,\"capacity_available\":9," ++
          "\"active_leases\":1,\"active_jobs\":1,\"queued_jobs\":0,\"cpu_total\":8," ++
          "\"mem_total_bytes\":68719476736,\"mem_available_bytes\":51539607552," ++
          "\"disk_total_bytes\":500000000000,\"disk_available_bytes\":400000000000," ++
          "\"lean_runtime_ready\":true,\"labels\":[\"lean\",\"docker\",\"high-memory\"],\"cordoned\":false}"
        let respBytes := encodeCoreHttpResponse (jsonResponse 200 hbJson)
        discard <| writeAll cfd respBytes false
        discard <| closeFd cfd
    discard <| closeFd ansFd
  let .ok (stallListenFd, stallPort) ← tcpListen "127.0.0.1" 0 1
    | do discard <| closeFd ansFd; return (← fail "tcpListen stallListenFd failed")
  let .ok stallFill1 ← tcpConnect "127.0.0.1" stallPort
    | do discard <| closeFd ansFd; discard <| closeFd stallListenFd; return (← fail "tcpConnect stallFill1 failed")
  let .ok stallFill2 ← tcpConnect "127.0.0.1" stallPort
    | do discard <| closeFd ansFd; discard <| closeFd stallFill1; discard <| closeFd stallListenFd; return (← fail "tcpConnect stallFill2 failed")
  let fleetSubRoot := s!"{dataRoot}/fleet-hang-test"
  IO.FS.createDirAll (System.FilePath.mk fleetSubRoot)
  IO.FS.writeFile (System.FilePath.mk s!"{fleetSubRoot}/node_state.json") "{\"cordoned\":[\"ashur\"]}\n"
  let testFleet : ManagedFleetState := { enabled := true, boatEnabled := false, dailyCapCents := 100000, maxConcurrent := 10 }
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
  OrbBin.PosixExt.setenvVar "ORB_TEST_ASHUR_TOK" "tok-ashur-1"
  OrbBin.PosixExt.setenvVar "ORB_TEST_NIPPUR_TOK" "tok-nippur-1"
  -- Case (b): all nodes answering -> both online, reply unchanged from today.
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES"
    s!"ashur=http://127.0.0.1:{ansPort}|ORB_TEST_ASHUR_TOK,nippur=http://127.0.0.1:{ansPort}|ORB_TEST_NIPPUR_TOK"
  let allAnsFv ← OrbCore.RemoteFleetAndRelay.buildComputeFleetJVal none none testFleet none 0 none fleetSubRoot "2026-11-14T01:30:00Z" none
  let allAnsStatic := (allAnsFv.fieldArr? "static_nodes").getD #[]
  let bAllAnsOk :=
    allAnsStatic.size == 2 &&
    (allAnsStatic.find? (·.fieldStr? "id" == some "ashur")).bind (·.fieldStr? "status") == some "online" &&
    (allAnsStatic.find? (·.fieldStr? "id" == some "nippur")).bind (·.fieldStr? "status") == some "online" &&
    (allAnsStatic.find? (·.fieldStr? "id" == some "nippur")).bind (·.fieldNat? "capacity_available") == some 9 &&
    (allAnsStatic.find? (·.fieldStr? "id" == some "nippur")).bind (·.field? "capacity_cached") == none
  -- Reset cache file before (a) so `nippur` has no cached heartbeat entry in (a).
  discard <| (IO.FS.removeFile (System.FilePath.mk s!"{fleetSubRoot}/node_heartbeats.json")).toBaseIO
  -- Case (a): `ashur` answering on loopback, `nippur` at `stallPort` whose connect never completes while `stallListenFd` stays open.
  -- Close `stallListenFd` from a background timer at 4500 ms so on unmodified master the blocking connect unblocks at ~4500 ms
  -- (proving it exceeded the 3500 ms bound without hanging the test binary for 2 minutes).
  let releaseStallTask ← IO.asTask (prio := .dedicated) do
    IO.sleep 4500
    discard <| closeFd stallListenFd
    discard <| closeFd stallFill1
    discard <| closeFd stallFill2
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES"
    s!"ashur=http://127.0.0.1:{ansPort}|ORB_TEST_ASHUR_TOK,nippur=http://127.0.0.1:{stallPort}|ORB_TEST_NIPPUR_TOK"
  let t0MonoNs ← IO.monoNanosNow
  let hangFv ← OrbCore.RemoteFleetAndRelay.buildComputeFleetJVal none none testFleet none 0 none fleetSubRoot "2026-11-14T01:31:00Z" none
  let elapsedMsA := ((← IO.monoNanosNow) - t0MonoNs) / 1000000
  let hangStatic := (hangFv.fieldArr? "static_nodes").getD #[]
  let ashurA? := hangStatic.find? (·.fieldStr? "id" == some "ashur")
  let nippurA? := hangStatic.find? (·.fieldStr? "id" == some "nippur")
  let aBoundedOk :=
    elapsedMsA ≤ 3500 &&
    hangStatic.size == 2 &&
    ashurA?.bind (·.fieldStr? "status") == some "online" &&
    ashurA?.bind (·.fieldNat? "cpu_total") == some 8 &&
    ashurA?.bind (·.fieldNat? "capacity_available") == some 9 &&
    ashurA?.bind (·.fieldBool? "cordoned") == some true &&
    nippurA?.bind (·.fieldStr? "status") == some "offline" &&
    nippurA?.bind (·.fieldStr? "kind") == some "static" &&
    nippurA?.bind (·.fieldNat? "available_slots") == some 0 &&
    nippurA?.bind (·.field? "capacity_total") == some .null &&
    nippurA?.bind (·.field? "capacity_available") == some .null &&
    nippurA?.bind (·.field? "cpu_total") == some .null &&
    nippurA?.bind (·.field? "last_seen") == some .null &&
    nippurA?.bind (·.field? "capacity_cached") == none &&
    ((nippurA?.bind (·.fieldStr? "error")).getD "").length > 0
  -- Case (c): heartbeat cache holds an entry for the unfinished node `nippur`.
  let seededCache : OrbBin.Json.JVal := .obj #[
    ("nippur", .obj #[
      ("last_seen", .str "2026-11-14T01:00:00Z"),
      ("cpu_total", OrbBin.Json.JVal.nat 20),
      ("mem_total_bytes", OrbBin.Json.JVal.uint64 128849018880),
      ("disk_total_bytes", OrbBin.Json.JVal.uint64 1000000000000),
      ("capacity_total", OrbBin.Json.JVal.nat 6),
      ("version", .str "1.3.0-lean4")
    ])
  ]
  OrbCore.RemoteFleetAndRelay.saveNodeHeartbeatCache fleetSubRoot (.obj #[]) seededCache
  let .ok (stallListenFdC, stallPortC) ← tcpListen "127.0.0.1" 0 1
    | return (← fail "tcpListen stallListenFdC failed")
  let .ok stallFill1C ← tcpConnect "127.0.0.1" stallPortC
    | do discard <| closeFd stallListenFdC; return (← fail "tcpConnect stallFill1C failed")
  let .ok stallFill2C ← tcpConnect "127.0.0.1" stallPortC
    | do discard <| closeFd stallFill1C; discard <| closeFd stallListenFdC; return (← fail "tcpConnect stallFill2C failed")
  let releaseStallTaskC ← IO.asTask (prio := .dedicated) do
    IO.sleep 4500
    discard <| closeFd stallListenFdC
    discard <| closeFd stallFill1C
    discard <| closeFd stallFill2C
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES"
    s!"ashur=http://127.0.0.1:{ansPort}|ORB_TEST_ASHUR_TOK,nippur=http://127.0.0.1:{stallPortC}|ORB_TEST_NIPPUR_TOK"
  let t0MonoNsC ← IO.monoNanosNow
  let cachedFv ← OrbCore.RemoteFleetAndRelay.buildComputeFleetJVal none none testFleet none 0 none fleetSubRoot "2026-11-14T01:32:00Z" none
  let elapsedMsC := ((← IO.monoNanosNow) - t0MonoNsC) / 1000000
  -- Capture the probe result before the grace-period cases replace the cache.
  let persistedAfterC ← OrbCore.RemoteFleetAndRelay.loadNodeHeartbeatCache fleetSubRoot
  -- REG-036: the same node, now refusing connections, having answered a minute ago, then two minutes ago. Two views in a
  -- row: showing it online must not count as an answer.
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES" "nippur=http://127.0.0.1:1|ORB_TEST_NIPPUR_TOK"
  let some nowC := OrbCore.Store.parseIso8601EpochU64? "2026-11-14T01:32:00Z" | return (← fail "fleet test clock")
  let statusAfter : UInt64 → IO (Array String × Bool) := fun ago => do
    let recent := seededCache.setField "nippur"
      ((seededCache.fieldOrNull "nippur").setField "answered" (OrbBin.Json.JVal.uint64 (nowC - ago)))
    OrbCore.RemoteFleetAndRelay.saveNodeHeartbeatCache fleetSubRoot (.obj #[]) recent
    let mut seen : Array String := #[]
    for _ in [0:2] do
      let view ← OrbCore.RemoteFleetAndRelay.buildComputeFleetJVal none none testFleet none 0 none fleetSubRoot "2026-11-14T01:32:00Z" none 2500 false (some nowC)
      let node? := ((view.fieldArr? "static_nodes").getD #[]).find? (·.fieldStr? "id" == some "nippur")
      seen := seen.push ((node?.bind (·.fieldStr? "status")).getD "")
    let kept := ((← OrbCore.RemoteFleetAndRelay.loadNodeHeartbeatCache fleetSubRoot).fieldOrNull "nippur").fieldUInt64? "answered"
    return (seen, kept == some (nowC - ago))
  let recentC ← statusAfter 60
  let oldC ← statusAfter 120
  OrbCore.RemoteFleetAndRelay.saveNodeHeartbeatCache fleetSubRoot (.obj #[]) persistedAfterC
  if recentC != (#["online", "online"], true) || oldC != (#["offline", "offline"], true) then
    return (← fail s!"a silent node's status after 60 s and 120 s: {recentC} {oldC}")
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
  OrbBin.PosixExt.unsetenvVar "ORB_TEST_ASHUR_TOK"
  OrbBin.PosixExt.unsetenvVar "ORB_TEST_NIPPUR_TOK"
  -- Join both stalled peers before measuring descriptor reuse in the next test.
  -- A discarded pure Task.get can be eliminated, racing both sets of three closes.
  discard <| IO.ofExcept (← IO.wait ansTask)
  discard <| IO.ofExcept (← IO.wait releaseStallTask)
  discard <| IO.ofExcept (← IO.wait releaseStallTaskC)
  let cachedStatic := (cachedFv.fieldArr? "static_nodes").getD #[]
  let nippurC? := cachedStatic.find? (·.fieldStr? "id" == some "nippur")
  let cCachedOk :=
    elapsedMsC ≤ 3500 &&
    nippurC?.bind (·.fieldStr? "status") == some "offline" &&
    nippurC?.bind (·.fieldStr? "last_seen") == some "2026-11-14T01:00:00Z" &&
    nippurC?.bind (·.fieldNat? "cpu_total") == some 20 &&
    nippurC?.bind (·.fieldUInt64? "mem_total_bytes") == some 128849018880 &&
    nippurC?.bind (·.fieldUInt64? "disk_total_bytes") == some 1000000000000 &&
    nippurC?.bind (·.fieldNat? "capacity_total") == some 6 &&
    nippurC?.bind (·.fieldStr? "version") == some "1.3.0-lean4" &&
    nippurC?.bind (·.fieldBool? "capacity_cached") == some true &&
    nippurC?.bind (·.field? "capacity_available") == some .null &&
    nippurC?.bind (·.field? "mem_available_bytes") == some .null &&
    nippurC?.bind (·.field? "disk_available_bytes") == some .null &&
    nippurC?.bind (·.field? "active_jobs") == some .null &&
    nippurC?.bind (·.field? "active_leases") == some .null &&
    nippurC?.bind (·.field? "queued_jobs") == some .null &&
    nippurC?.bind (·.fieldNat? "available_slots") == some 0 &&
    ((nippurC?.bind (·.fieldStr? "error")).getD "").length > 0 &&
    (persistedAfterC.field? "nippur").bind (·.fieldNat? "cpu_total") == some 20
  if !aBoundedOk || !bAllAnsOk || !cCachedOk then
    return (← fail (s!"static node connect-hang fleet test failed: " ++
      s!"(a) aBoundedOk={aBoundedOk} (elapsedMsA={elapsedMsA}, nippurA={nippurA?.map OrbBin.Json.renderCompact}); " ++
      s!"(b) bAllAnsOk={bAllAnsOk}; " ++
      s!"(c) cCachedOk={cCachedOk} (elapsedMsC={elapsedMsC}, nippurC={nippurC?.map OrbBin.Json.renderCompact})"))

  -- Plain-HTTP connect timeout (`OrbBin.HttpClient.sendRequest`):
  -- (a) Listener with backlog 1 + 2 fillers so `connect()` never completes: `sendRequest` with `timeoutMs = 500`
  --     returns an error within < 3000 ms and the error names a connect timeout (`timed out`).
  -- (b) Normal loopback `http://` request succeeds with the expected status and body.
  -- (c) Connection refused (closed port) returns promptly with a connect error.
  -- (d) No socket fd is leaked on the connect-timeout path (next allocated `openFd` raw descriptor is unchanged).
  let .ok (httpOkFd, httpOkPort) ← tcpListen "127.0.0.1" 0 4
    | return (← fail "tcpListen httpOkFd failed")
  let httpOkTask ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll httpOkFd 5000 then
      discard <| readCoreHttpRequestFromFd cfd 1000
      let respBytes := encodeCoreHttpResponse (jsonResponse 200 "{\"hello\":\"world\"}")
      discard <| writeAll cfd respBytes false
      discard <| closeFd cfd
    discard <| closeFd httpOkFd
  let httpNormalRes ← OrbBin.HttpClient.sendRequest "GET" s!"http://127.0.0.1:{httpOkPort}/ok" #[] ByteArray.empty 2000
  discard <| IO.ofExcept (← IO.wait httpOkTask)
  let gNormalOk := match httpNormalRes with
    | .ok r => r.status == 200 && String.fromUTF8? r.body == some "{\"hello\":\"world\"}"
    | .error _ => false
  let .ok (closedProbeFd, closedPort) ← tcpListen "127.0.0.1" 0 1
    | return (← fail "tcpListen closedProbeFd failed")
  discard <| closeFd closedProbeFd
  let tRefused0 ← IO.monoNanosNow
  let httpRefusedRes ← OrbBin.HttpClient.sendRequest "GET" s!"http://127.0.0.1:{closedPort}/refused" #[] ByteArray.empty 2000
  let elapsedRefusedMs := ((← IO.monoNanosNow) - tRefused0) / 1000000
  let gRefusedOk := match httpRefusedRes with
    | .ok _ => false
    | .error e => elapsedRefusedMs < 1500 && (e.splitOn "HTTP connect").length ≥ 2
  let .ok (gStallListenFd, gStallPort) ← tcpListen "127.0.0.1" 0 1
    | return (← fail "tcpListen gStallListenFd failed")
  let .ok gStallFill1 ← tcpConnect "127.0.0.1" gStallPort
    | do discard <| closeFd gStallListenFd; return (← fail "tcpConnect gStallFill1 failed")
  let .ok gStallFill2 ← tcpConnect "127.0.0.1" gStallPort
    | do discard <| closeFd gStallFill1; discard <| closeFd gStallListenFd; return (← fail "tcpConnect gStallFill2 failed")
  let .ok probeFdBefore ← openFd "/dev/null" 0
    | return (← fail "openFd /dev/null before connect-timeout test failed")
  discard <| closeFd probeFdBefore
  let gReleaseTask ← IO.asTask (prio := .dedicated) do
    IO.sleep 3500
    discard <| closeFd gStallListenFd
    discard <| closeFd gStallFill1
    discard <| closeFd gStallFill2
  let tTimeout0 ← IO.monoNanosNow
  let httpTimeoutRes ← OrbBin.HttpClient.sendRequest "GET" s!"http://127.0.0.1:{gStallPort}/hang" #[] ByteArray.empty 500
  let elapsedTimeoutMs := ((← IO.monoNanosNow) - tTimeout0) / 1000000
  let .ok probeFdAfter ← openFd "/dev/null" 0
    | return (← fail "openFd /dev/null after connect-timeout test failed")
  discard <| closeFd probeFdAfter
  discard <| IO.ofExcept (← IO.wait gReleaseTask)
  let gTimeoutErr := match httpTimeoutRes with | .error e => e | .ok _ => "unexpected_ok"
  let gTimeoutOk :=
    elapsedTimeoutMs < 3000 &&
    (gTimeoutErr.splitOn "timed out").length ≥ 2 &&
    (gTimeoutErr.splitOn "HTTP connect").length ≥ 2
  let gNoFdLeakOk := probeFdAfter.raw == probeFdBefore.raw
  if !gTimeoutOk || !gNormalOk || !gRefusedOk || !gNoFdLeakOk then
    return (← fail (s!"plain-HTTP connect-timeout test failed: " ++
      s!"(a) gTimeoutOk={gTimeoutOk} (elapsedTimeoutMs={elapsedTimeoutMs}, err={gTimeoutErr}); " ++
      s!"(b) gNormalOk={gNormalOk}; " ++
      s!"(c) gRefusedOk={gRefusedOk} (elapsedRefusedMs={elapsedRefusedMs}, res={httpRefusedRes.map (·.status)}); " ++
      s!"(d) gNoFdLeakOk={gNoFdLeakOk} (fdBefore={probeFdBefore.raw}, fdAfter={probeFdAfter.raw})"))

  -- R19 HTTP end-to-end integration test:
  -- hung static node (`lagash`) is cordoned in `GET /api/remote-nodes` and skipped by `POST /api/control/missions`
  -- (`remote_node_id: "auto"`), explicit placement and `POST /api/control/missions/:id/resume` (both `active` and
  -- `interrupted`) return 503 naming `lagash` without appending phantom `user_message` events, affected missions
  -- are flagged exactly once, `remote-node:local` tag does not fail remote dispatch, and recovery (`online`)
  -- uncordons cleanly and dispatches a live `POST /jobs` resume on `lagash`.
  let .ok (r19OkFd, r19OkPort) ← tcpListen "127.0.0.1" 0 8
    | return (← fail "tcpListen r19OkFd failed")
  let .ok (r19LagashFd, r19LagashPort) ← tcpListen "127.0.0.1" 0 8
    | do discard <| closeFd r19OkFd; return (← fail "tcpListen r19LagashFd failed")
  let r19LagashOnline ← IO.mkRef false
  let r19Stop ← IO.mkRef false
  let r19SawJobSubmit ← IO.mkRef false
  let r19HbTask ← IO.asTask (prio := .dedicated) do
    while !(← r19Stop.get) do
      if let .ok cfd ← tcpAcceptPoll r19OkFd 200 then
        discard <| readCoreHttpRequestFromFd cfd 1000
        let hbJson := "{\"version\":\"1.3.0-lean4\",\"protocol_version\":2,\"capacity_total\":4,\"capacity_available\":4,\"active_jobs\":0,\"queued_jobs\":0,\"cordoned\":false}"
        discard <| writeAll cfd (encodeCoreHttpResponse (jsonResponse 200 hbJson)) false
        discard <| closeFd cfd
    discard <| closeFd r19OkFd
  let r19LagashTask ← IO.asTask (prio := .dedicated) do
    while !(← r19Stop.get) do
      if let .ok cfd ← tcpAcceptPoll r19LagashFd 200 then
        let reqOpt ← readCoreHttpRequestFromFd cfd 1000
        if ← r19LagashOnline.get then
          let path := match reqOpt with | .ok req => req.path | .error _ => ""
          let respJson ←
            if path == "/jobs" then
              r19SawJobSubmit.set true
              pure "{\"job_id\":\"j-r19-rec\",\"state\":\"running\"}"
            else if path.startsWith "/jobs/" && path.contains "/log" then
              pure "{\"offset\":0,\"next_offset\":0,\"log_len\":0,\"data\":\"\"}"
            else if path.startsWith "/jobs/" then
              pure "{\"job_id\":\"j-r19-rec\",\"state\":\"succeeded\",\"exit_code\":0}"
            else
              pure "{\"version\":\"1.3.0-lean4\",\"protocol_version\":2,\"capacity_total\":4,\"capacity_available\":4,\"active_jobs\":0,\"queued_jobs\":0,\"cordoned\":false}"
          discard <| writeAll cfd (encodeCoreHttpResponse (jsonResponse 200 respJson)) false
        discard <| closeFd cfd
    discard <| closeFd r19LagashFd
  let r19Sup ← newRemoteJobSupervisor jwtSec false
  r19Sup.boundPortRef.set 13000
  let r19AppSt : CoreAppState := { appSt with remoteSup? := some r19Sup }
  let sendR19Json (method path tok body : String) : IO (Nat × String) := do
    let bBytes := body.toUTF8
    let authLine := if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n"
    let rawWire :=
      (s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authLine}" ++
       s!"Content-Type: application/json\r\nContent-Length: {bBytes.size}\r\n\r\n").toUTF8 ++ bBytes
    match parseRequest rawWire none with
    | .error _ => return (599, "parse_err")
    | .ok req =>
      match ← dispatchCoreRequest r19AppSt req nowSec with
      | .error _ => return (101, "")
      | .ok r => return (r.status, (String.fromUTF8? r.body).getD "")
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES"
    s!"lagash=http://localhost:{r19LagashPort}|ORB_TEST_LAGASH_TOK,uruk=http://localhost:{r19OkPort}|ORB_TEST_URUK_TOK"
  OrbBin.PosixExt.setenvVar "ORB_TEST_LAGASH_TOK" "tok-lagash-r19"
  OrbBin.PosixExt.setenvVar "ORB_TEST_URUK_TOK" "tok-uruk-r19"
  discard <| execParamQuery store.missionsDb
    "INSERT INTO missions(id,title,status,backend,working_directory,tags,updated_at,owner_user_id) VALUES('m-r19-active','R19 Active','active','opencode','/tmp','[\"remote-node:lagash\"]','2026-11-28T00:00:00Z',?1);"
    #[hsAdminId]
  discard <| execParamQuery store.missionsDb
    "INSERT INTO missions(id,title,status,backend,working_directory,tags,updated_at,owner_user_id) VALUES('m-r19-int','R19 Interrupted','interrupted','opencode','/tmp','[\"remote-node:lagash\"]','2026-11-28T00:00:00Z',?1);"
    #[hsAdminId]
  OrbCore.RemoteFleetAndRelay.ensureDurableJobsTable store
  discard <| execParamQuery store.missionsDb
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,created_at,updated_at) VALUES('j-r19-act','m-r19-active','Lagash','running','2026-11-28T00:00:00Z','');" #[]
  discard <| execParamQuery store.missionsDb
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,created_at,updated_at) VALUES('j-r19-int','m-r19-int','lagash','unreachable','2026-11-28T00:00:00Z','');" #[]
  for ts in #["2026-11-28T00:01:00Z", "2026-11-28T00:01:30Z", "2026-11-28T00:02:00Z"] do
    OrbCore.RemoteFleetAndRelay.observeNodeApi store "Lagash" "offline" ts (pure true)
  let (r19FleetSt, r19FleetBody) ← sendR19Json "GET" "/api/remote-nodes" hsJwt ""
  let r19LagashCordoned :=
    match OrbBin.Json.parse r19FleetBody with
    | .ok jv =>
      let ns := (jv.fieldArr? "nodes").getD #[]
      (ns.find? (·.fieldStr? "id" == some "lagash")).bind (·.fieldBool? "cordoned") == some true &&
      (ns.find? (·.fieldStr? "id" == some "uruk")).bind (·.fieldBool? "cordoned") == some false
    | .error _ => false
  let (r19AutoSt, r19AutoBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Auto Placement\",\"backend\":\"opencode\",\"remote_node_id\":\"auto\"}"
  let (r19ExplicitSt, r19ExplicitBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Explicit Hung\",\"backend\":\"opencode\",\"remote_node_id\":\"lagash\"}"
  -- Finding 1 & R2 F5: tag-only placement, conflicting remote_node_id + tags, and non-remote `local` tag.
  let (r19TagHungSt, r19TagHungBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Tag Hung\",\"backend\":\"opencode\",\"tags\":[\"remote-node:lagash\"]}"
  let (r19TagAutoSt, r19TagAutoBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Tag Auto\",\"backend\":\"opencode\",\"tags\":[\"remote-node:auto\"]}"
  let (r19ConflictSt, r19ConflictBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Conflict\",\"backend\":\"opencode\",\"remote_node_id\":\"uruk\",\"tags\":[\"remote-node:lagash\"]}"
  let (r19LocalTagSt, r19LocalTagBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Local Tag\",\"backend\":\"opencode\",\"tags\":[\"remote-node:local\"],\"prompt\":\"hello local\",\"spawn_harness\":false}"
  let (r19LocalConflictSt, r19LocalConflictBody) ← sendR19Json "POST" "/api/control/missions" hsJwt
    "{\"title\":\"R19 Local Conflict\",\"backend\":\"opencode\",\"remote_node_id\":\"uruk\",\"tags\":[\"remote-node:local\"]}"
  let (r19ResActSt, r19ResActBody) ← sendR19Json "POST" "/api/control/missions/m-r19-active/resume" hsJwt "{}"
  let (r19ResIntSt, r19ResIntBody) ← sendR19Json "POST" "/api/control/missions/m-r19-int/resume" hsJwt "{}"
  let r19FlagRows := (← execParamQuery store.missionsDb
    "SELECT mission_id FROM mission_events WHERE mission_id IN ('m-r19-active','m-r19-int') AND event_type='error' AND json_extract(payload,'$.reason')='hung_node' ORDER BY mission_id;" #[]).toOption.getD #[]
  let r19UserMsgs := (← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_events WHERE mission_id IN ('m-r19-active','m-r19-int') AND event_type='user_message';" #[]).toOption.getD #[]
  -- Finding 6: mixed-case persisted cordon is cleanly removed by case-insensitive `/api/nodes/lagash/uncordon`.
  discard <| OrbCore.RemoteFleetAndRelay.setPersistedNodeCordoned dataRoot "Lagash" true
  let (r19UncordSt, r19UncordBody) ← sendR19Json "POST" "/api/nodes/lagash/uncordon" hsJwt "{}"
  let r19AfterMixedUncord ← OrbCore.RemoteFleetAndRelay.loadPersistedNodeCordons dataRoot
  -- Now recover `lagash` (`online`) with live responder and confirm uncordoning + live `POST /jobs` resume.
  r19LagashOnline.set true
  OrbCore.RemoteFleetAndRelay.observeNodeApi store "lagash" "online" "2026-11-28T00:03:00Z" (pure false)
  let (r19FleetRecSt, r19FleetRecBody) ← sendR19Json "GET" "/api/remote-nodes" hsJwt ""
  let r19LagashUncordoned :=
    match OrbBin.Json.parse r19FleetRecBody with
    | .ok jv =>
      let ns := (jv.fieldArr? "nodes").getD #[]
      (ns.find? (·.fieldStr? "id" == some "lagash")).bind (·.fieldBool? "cordoned") == some false
    | .error _ => false
  let (r19ResRecSt, r19ResRecBody) ← sendR19Json "POST" "/api/control/missions/m-r19-int/resume" hsJwt "{}"
  -- Wait for the spawned poller to observe `succeeded` and exit cleanly before joining mock listeners.
  for _ in [0:40] do
    let activePollers ← r19Sup.mu.atomically get
    if activePollers.isEmpty then break
    IO.sleep 100
  r19Stop.set true
  let r19JobSubmitted ← r19SawJobSubmit.get
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
  OrbBin.PosixExt.unsetenvVar "ORB_TEST_LAGASH_TOK"
  OrbBin.PosixExt.unsetenvVar "ORB_TEST_URUK_TOK"
  discard <| execParamQuery store.missionsDb "DELETE FROM remote_node_jobs WHERE mission_id IN ('m-r19-active','m-r19-int');" #[]
  discard <| IO.wait r19HbTask
  discard <| IO.wait r19LagashTask
  if r19FleetSt != 200 || !r19LagashCordoned ||
     r19AutoSt != 201 || (r19AutoBody.splitOn "\"remote_node_id\":\"uruk\"").length < 2 ||
     r19ExplicitSt != 503 || !r19ExplicitBody.contains "lagash" || !r19ExplicitBody.contains "hung_node" ||
     r19TagHungSt != 503 || !r19TagHungBody.contains "lagash" || !r19TagHungBody.contains "hung_node" ||
     r19TagAutoSt != 201 || (r19TagAutoBody.splitOn "\"remote_node_id\":\"uruk\"").length < 2 ||
     r19ConflictSt != 400 || !r19ConflictBody.contains "conflicting_remote_node_placement" ||
     r19LocalTagSt != 201 ||
     r19LocalConflictSt != 400 || !r19LocalConflictBody.contains "conflicting_remote_node_placement" ||
     r19ResActSt != 503 || !r19ResActBody.contains "lagash" || !r19ResActBody.contains "API is unresponsive" ||
     r19ResIntSt != 503 || !r19ResIntBody.contains "lagash" || !r19ResIntBody.contains "API is unresponsive" ||
     r19FlagRows.size != 3 || (r19UserMsgs[1]?.bind (·[0]?)).getD "" != "0" ||
     r19UncordSt != 200 || (r19UncordBody.splitOn "\"changed\":true").length < 2 ||
     r19AfterMixedUncord.any (fun c => c.toLower == "lagash") ||
     r19FleetRecSt != 200 || !r19LagashUncordoned ||
     r19ResRecSt != 200 || !r19JobSubmitted then
    return (← fail s!"R19 HTTP integration test failed: fleet={r19FleetSt}/{r19LagashCordoned} auto={r19AutoSt}:{r19AutoBody} explicit={r19ExplicitSt}:{r19ExplicitBody} tagHung={r19TagHungSt}:{r19TagHungBody} tagAuto={r19TagAutoSt}:{r19TagAutoBody} conflict={r19ConflictSt}:{r19ConflictBody} localTag={r19LocalTagSt}:{r19LocalTagBody} localConflict={r19LocalConflictSt}:{r19LocalConflictBody} resAct={r19ResActSt}:{r19ResActBody} resInt={r19ResIntSt}:{r19ResIntBody} flags={reprStr r19FlagRows} userMsgs={reprStr r19UserMsgs} uncord={r19UncordSt}:{r19UncordBody} afterMixed={r19AfterMixedUncord} recFleet={r19FleetRecSt}/{r19LagashUncordoned} recRes={r19ResRecSt}:{r19ResRecBody} jobSub={r19JobSubmitted}")

  -- 6. Privilege Access & Unified Approval Queue Cross-Client Parity (`shared/orb-spec/fixtures/{privilege-access,approvals}.json`)
  let d1 := computeApprovalDigest "privilege" "a1b2c3d4-0000-4000-8000-000000000010"
    (.obj #[("kind", .str "mission"), ("mission_id", .str "7c1d2e3f-0000-4000-8000-000000000001")])
    #["service_deploy", "agent-core", "", "240", "session"]
  let d2 := computeApprovalDigest "secret" "b2c3d4e5-0000-4000-8000-000000000011"
    (.obj #[
      ("kind", .str "external_session"),
      ("session_id", .str "c4d5e6f7-0000-4000-8000-000000000099"),
      ("client_kind", .str "local_mcp"),
      ("client_label", .str "claude-code"),
      ("host_hint", .str "macbook-air")
    ])
    #["read", "OPENAI_API_KEY", "", "", "", ""]
  let d3 := computeApprovalDigest "privilege" "e6f7a8b9-0000-4000-8000-000000000012"
    (.obj #[
      ("kind", .str "external_session"),
      ("session_id", .str "d5e6f7a8-0000-4000-8000-000000000088"),
      ("client_kind", .str "cli"),
      ("client_label", .str "sandboxed-mcp")
    ])
    #["ops_read", "dgx-spark", "", "60", "session"]
  if d1 != "db33f6a77e11349420b2bdea048047d3526d28a332d222062722ad1f49946db7" ||
     d2 != "2ec3bf5abecf82806835e4f60b07d65a4b1531b9e1b75ec7ce31abd4255477e6" ||
     d3 != "617ec6d41152351f09f86f601ad879216bc5b0bf94e33356e816b009e7a9579e" then
    return (← fail s!"computeApprovalDigest fixture mismatch: d1={d1} d2={d2} d3={d3}")

  let (chalSt, chalBody) ← sendJson "POST" "/api/approvals/challenge" hsJwt
    "{\"method\":\"POST\",\"path\":\"/api/privilege-access/p1/approve\",\"body\":\"{}\",\"summary\":\"grant deploy\"}"
  if chalSt != 200 || (chalBody.splitOn "\"challenge_id\":").length < 2 || (chalBody.splitOn "\"payload\":\"paloma-approval-v1\\n").length < 2 then
    return (← fail s!"POST /api/approvals/challenge failed: {chalSt} {chalBody}")

  let (paReqSt, paReqBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"request_privileged_access\",\"arguments\":{\"scope\":\"service_deploy\",\"target_host\":\"self\",\"allowed_unit\":\"sandboxed-sh-dev.service\",\"ttl_minutes\":60,\"session_scoped\":true,\"reason\":\"Deploy parity fix\"}}"
  let paReqRes := ((OrbBin.Json.parse paReqBody).toOption.getD (.obj #[])).field? "result" |>.getD (.obj #[])
  let paReqId := (paReqRes.fieldStr? "request_id").getD ""
  if paReqSt != 200 || paReqId.isEmpty || (paReqRes.fieldStr? "state") != some "pending" ||
     (paReqRes.fieldStr? "allowed_unit") != some "sandboxed-sh-dev.service" then
    return (← fail s!"MCP request_privileged_access failed: {paReqSt} {paReqBody}")

  let brokerFile := System.FilePath.mk s!"{dataRoot}/secret_broker.json"
  let previousBroker ← IO.FS.readFile brokerFile
  let secretRows := OrbBin.Json.JVal.arr #[
    .obj #[("id", .str "expired-read"), ("status", .str "pending"), ("expires_at_epoch", .uint64 nowSec)],
    .obj #[("id", .str "legacy-read"), ("state", .str "pending")]]
  IO.FS.writeFile brokerFile (OrbBin.Json.renderCompact (.obj #[("requests", secretRows)]))
  let (brokerSt, brokerBody) ← sendJson "GET" "/api/bitwarden/broker" hsJwt ""
  let rows := ((OrbBin.Json.parse brokerBody).toOption.bind (·.fieldArr? "requests")).getD #[]
  let rowStatus (id : String) := (rows.find? (fun row => row.fieldStr? "id" == some id)).bind (·.fieldStr? "status")
  if brokerSt != 200 || rowStatus "expired-read" != some "expired" || rowStatus "legacy-read" != some "pending" then
    return (← fail "secret request expiry missing from broker history")
  let (paGetSt, paGetBody) ← sendJson "GET" "/api/privilege-access" hsJwt ""
  let (aqGetSt, aqGetBody) ← sendJson "GET" "/api/approvals/queue" hsJwt ""
  if paGetSt != 200 || (paGetBody.splitOn "\"state\":\"pending\"").length < 2 ||
     (paGetBody.splitOn "\"allowed_unit\":\"sandboxed-sh-dev.service\"").length < 2 ||
     (paGetBody.splitOn "\"audit\":[").length < 2 || (paGetBody.splitOn "\"command_audit\":[").length < 2 ||
     aqGetSt != 200 || (aqGetBody.splitOn "\"kind\":\"privilege\"").length < 2 ||
     (aqGetBody.splitOn "\"risk\":\"elevated\"").length < 2 then
    return (← fail s!"GET /api/privilege-access or /api/approvals/queue mismatch: pa={paGetSt}:{paGetBody} aq={aqGetSt}:{aqGetBody}")

  if aqGetBody.contains "expired-read" || !aqGetBody.contains "legacy-read" then
    return (← fail "secret request expiry differs between queue and broker history")

  let (approvalPublicKey, approvalSign) ← OrbCore.ApprovalSignatureTests.makeSigner (store.rootDir ++ "/parity-signer")
  discard <| IO.FS.writeFile (store.rootDir ++ "/approval_enrollment_code") "parity-enrollment-code\n"
  let _ ← sendJson "POST" "/api/approvals/devices" hsJwt
    (OrbBin.Json.renderCompact (.obj #[("id", .str "test-device"), ("public_key", .str approvalPublicKey),
      ("enrollment_code", .str "parity-enrollment-code")]))
  let sendSigned := fun (path body : String) => do
    let signedHeader ← OrbCore.ApprovalSignatureTests.header store approvalSign path body nowSec
    let wire := s!"POST {path} HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {hsJwt}\r\nX-Paloma-Approval: {signedHeader}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok req := parseRequest wire.toUTF8 none | throw (IO.userError "signed parity request")
    let .ok res ← dispatchCoreRequest appSt req nowSec | throw (IO.userError "signed parity dispatch")
    return (res.status, (String.fromUTF8? res.body).getD "")
  let (expiredSt, _) ← sendSigned "/api/bitwarden/requests/expired-read/approve" "{}"
  let (expiredBatchSt, _) ← sendSigned "/api/approvals/approve-all"
    "{\"items\":[{\"kind\":\"secret\",\"id\":\"expired-read\"}]}"
  IO.FS.writeFile brokerFile previousBroker
  if expiredSt != 409 || expiredBatchSt != 409 then
    return (← fail "expired read request must be refreshed before approval")
  let (paAppSt, paAppBody) ← sendSigned s!"/api/privilege-access/{paReqId}/approve"
    "{\"ttl_minutes\":60,\"session_scoped\":true}"
  if paAppSt != 200 || (paAppBody.splitOn "\"state\":\"approved\"").length < 2 ||
     (paAppBody.splitOn "\"expires_at\":\"20").length < 2 ||
     (paAppBody.splitOn "\"lease_token\":").length > 1 then
    return (← fail s!"POST /api/privilege-access/:id/approve failed or leaked lease_token: {paAppSt} {paAppBody}")

  let (mcpListPaSt, mcpListPaBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"list_privileged_access\",\"arguments\":{}}"
  if mcpListPaSt != 200 || (mcpListPaBody.splitOn "\"lease_token\":\"orb-pl-").length < 2 then
    return (← fail s!"MCP list_privileged_access did not return owner lease_token: {mcpListPaSt} {mcpListPaBody}")

  let listing := ((OrbBin.Json.parse mcpListPaBody).toOption.getD (.obj #[])).fieldOrNull "result"
  for key in #["audit", "command_audit", "bunker_incidents"] do
    unless listing.fieldArr? key == some #[] do
      return (← fail "MCP grant lookup included unsolicited fleet audit history")
  let (_, auditBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"list_privileged_access\",\"arguments\":{\"audit_limit\":1}}"
  let withAudit := ((OrbBin.Json.parse auditBody).toOption.getD (.obj #[])).fieldOrNull "result"
  unless ((withAudit.fieldArr? "audit").getD #[]).size == 1 do
    return (← fail "explicit MCP privilege audit limit was not respected")

  let (paRevSt, paRevBody) ← sendJson "DELETE" s!"/api/privilege-access/{paReqId}" hsJwt ""
  if paRevSt != 200 || (paRevBody.splitOn "\"state\":\"revoked\"").length < 2 then
    return (← fail s!"DELETE /api/privilege-access/:id failed: {paRevSt} {paRevBody}")

  -- End-to-end `execute_privileged_command` + `revoke_privileged_access(request_id)` + `privilege_approval` auto-resume
  if canonicalPrivilegeTargetHost "umbrel.home" != "umbrel" ||
     canonicalPrivilegeTargetHost "home-assistant" != "umbrel" ||
     canonicalPrivilegeTargetHost "umbrel.mesh" != "umbrel" then
    return (← fail "canonicalPrivilegeTargetHost did not normalize umbrel aliases")
  let (paExecReqSt, paExecReqBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"request_privileged_access\",\"arguments\":{\"scope\":\"ops_read\",\"target_host\":\"agent-core\",\"ttl_minutes\":30,\"session_scoped\":true,\"reason\":\"Verify execute_privileged_command\"}}"
  let paExecReqId := (((OrbBin.Json.parse paExecReqBody).toOption.getD (.obj #[])).fieldOrNull "result").fieldStr? "request_id" |>.getD ""
  if paExecReqSt != 200 || paExecReqId.isEmpty then
    return (← fail s!"MCP ops_read request_privileged_access failed: {paExecReqSt} {paExecReqBody}")
  let (paExecAppSt, _) ← sendSigned s!"/api/privilege-access/{paExecReqId}/approve" "{\"ttl_minutes\":30,\"session_scoped\":true}"
  if paExecAppSt != 200 then
    return (← fail s!"Approve ops_read privilege request failed: {paExecAppSt}")
  let (_, paRunBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"execute_privileged_command\",\"arguments\":{\"target_host\":\"agent-core\",\"argv\":[\"uname\",\"-s\"]}}"
  let paRunJv := (OrbBin.Json.parse paRunBody).toOption.getD (.obj #[])
  let paRunRes := paRunJv.fieldOrNull "result"
  if paRunJv.fieldBool? "ok" != some true || paRunRes.fieldBool? "allow_exec" != some true ||
     paRunRes.fieldInt? "exit_code" != some 0 || !((paRunRes.fieldStr? "stdout").getD "").contains "Linux" then
    return (← fail s!"MCP execute_privileged_command uname -s failed: {paRunBody}")
  let hostnameArgs := OrbBin.Json.JVal.obj #[("target_host", .str "agent-core"), ("request_id", .str paExecReqId),
    ("argv", .arr #[.str "uname", .str "-n"])]
  let hostnameCall := OrbBin.Json.JVal.obj #[("name", .str "execute_privileged_command"), ("arguments", hostnameArgs)]
  let (hostnameStatus, hostnameBody) ← sendJson "POST" "/api/mcp/call" hsJwt (OrbBin.Json.renderCompact hostnameCall)
  let hostnameResult := ((OrbBin.Json.parse hostnameBody).toOption.getD (.obj #[])).fieldOrNull "result"
  let expectedHostname ← IO.Process.output { cmd := "uname", args := #["-n"] }
  if hostnameStatus != 200 || hostnameResult.fieldInt? "exit_code" != some 0 ||
     expectedHostname.exitCode != 0 || expectedHostname.stdout.trimAscii.isEmpty ||
     hostnameResult.fieldStr? "stdout" != some expectedHostname.stdout then
    return (← fail s!"MCP local hostname via approved request failed: {hostnameBody}")
  let (_, paMetaBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"execute_privileged_command\",\"arguments\":{\"target_host\":\"agent-core\",\"argv\":[\"uname;-s\"]}}"
  if ((OrbBin.Json.parse paMetaBody).toOption.getD (.obj #[])).fieldBool? "ok" != some false then
    return (← fail s!"MCP execute_privileged_command did not reject shell metacharacter: {paMetaBody}")
  let (_, paSensBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"execute_privileged_command\",\"arguments\":{\"target_host\":\"agent-core\",\"argv\":[\"cat\",\"/etc/shadow\"]}}"
  if ((OrbBin.Json.parse paSensBody).toOption.getD (.obj #[])).fieldBool? "ok" != some false then
    return (← fail s!"MCP execute_privileged_command ops_read did not reject /etc/shadow: {paSensBody}")
  let (_, paMcpRevBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    s!"\{\"name\":\"revoke_privileged_access\",\"arguments\":\{\"request_id\":\"{paExecReqId}\"}}"
  if ((OrbBin.Json.parse paMcpRevBody).toOption.getD (.obj #[])).fieldBool? "ok" != some true then
    return (← fail s!"MCP revoke_privileged_access(request_id) failed: {paMcpRevBody}")
  let (_, paAfterRevBody) ← sendJson "POST" "/api/mcp/call" hsJwt
    "{\"name\":\"execute_privileged_command\",\"arguments\":{\"target_host\":\"agent-core\",\"argv\":[\"uname\",\"-s\"]}}"
  if ((OrbBin.Json.parse paAfterRevBody).toOption.getD (.obj #[])).fieldBool? "ok" != some false then
    return (← fail s!"MCP execute_privileged_command succeeded after revoke: {paAfterRevBody}")

  -- Batch `/api/approvals/approve-all` with critical confirmation check
  let (_, rootReqBody) ← sendJson "POST" "/api/privilege-access/request" hsJwt
    "{\"scope\":\"root_exec\",\"target_host\":\"self\",\"ttl_minutes\":30,\"reason\":\"Root check\"}"
  let rootReqId := (((OrbBin.Json.parse rootReqBody).toOption.getD (.obj #[])).fieldStr? "request_id").getD ""
  let (critNoConfirmSt, _) ← sendSigned "/api/approvals/approve-all"
    s!"\{\"items\":[\{\"kind\":\"privilege\",\"id\":\"{rootReqId}\",\"digest\":\"\"}],\"confirm_critical\":false}"
  let (critConfirmSt, critConfirmBody) ← sendSigned "/api/approvals/approve-all"
    s!"\{\"items\":[\{\"kind\":\"privilege\",\"id\":\"{rootReqId}\",\"digest\":\"\"}],\"confirm_critical\":true}"
  let (bunkSt, _) ← sendSigned "/api/privilege-access/bunker" "{\"level\":2,\"reason\":\"test\"}"
  let (unbunkSt, unbunkBody) ← sendSigned "/api/privilege-access/unbunker" ""
  if critNoConfirmSt != 400 || critConfirmSt != 200 || (critConfirmBody.splitOn "\"approved\":1").length < 2 ||
     bunkSt != 200 || unbunkSt != 200 || (unbunkBody.splitOn "\"bunker_state\":0").length < 2 then
    return (← fail s!"approve-all / bunker / unbunker failed: noConf={critNoConfirmSt} conf={critConfirmSt}:{critConfirmBody} bunk={bunkSt} unbunk={unbunkSt}:{unbunkBody}")

  closeManagedComputeStore mStore
  closeCoreStore store
  cleanup
  return 0

def checkSurvivingRemoteTurnRedeploy
    (ts : Nat) (jwtSec dashboardPassword : String) (nowSec : UInt64) (legPastIso : String)
    (jobSeqRef : IO.Ref Nat) (rHub : RelayHub) (bHub : BroadcastHub) : IO (Option String) := do
  let redeployRoot := s!"/tmp/orb_remote_redeploy_{ts}"
  let redeployData := s!"{redeployRoot}/.sandboxed-sh"
  discard <| (IO.FS.removeDirAll redeployRoot).toBaseIO
  IO.FS.createDirAll (System.FilePath.mk s!"{redeployData}/missions")
  IO.FS.writeFile (System.FilePath.mk s!"{redeployData}/missions.db") ""
  let legRedeployMissionsPath := s!"{redeployData}/missions/missions-prod.db"
  let legRedeploySeed :=
    "CREATE TABLE IF NOT EXISTS missions (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'awaiting_user', backend TEXT NOT NULL DEFAULT 'opencode', working_directory TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
    "CREATE TABLE IF NOT EXISTS mission_runs (run_id TEXT PRIMARY KEY NOT NULL, mission_id TEXT NOT NULL, generation INTEGER NOT NULL, execution_state TEXT NOT NULL, owner_actor_id TEXT NOT NULL DEFAULT '', started_at TEXT NOT NULL, heartbeat_at TEXT NOT NULL DEFAULT '');"
  let .ok preRedM ← openSqliteDb legRedeployMissionsPath legRedeploySeed #[]
    | return some "open legacy redeploy missions-prod.db failed"
  sqliteCloseRaw preRedM.handle
  let .ok redStore1 ← openCoreStore redeployData 0 "prod"
    | return some "openCoreStore redeploy 1 failed"
  let .ok () ← ensureQueueContSchema redStore1
    | do closeCoreStore redStore1; return some "ensureQueueContSchema redeploy 1 failed"
  let .ok redMStore1 ← openManagedComputeStore s!"{redeployData}/managed_compute.db"
    | do closeCoreStore redStore1; return some "openManagedComputeStore redeploy 1 failed"
  let .ok redAdminId ← bootstrapUsersAndBackfill redStore1 #[("admin", dashboardPassword)] (formatEpochIso8601Utc nowSec)
    | do closeManagedComputeStore redMStore1; closeCoreStore redStore1; return some "redeploy bootstrap failed"
  let _ ← execParamQuery redStore1.missionsDb
    ("INSERT INTO missions(id,title,status,backend,model_override,working_directory,project,placement_kind,owner_user_id,tags,run_generation,created_at,updated_at) " ++
     "VALUES('m-survive-redeploy','survive redeploy','awaiting_user','opencode','builtin/smart','','leanvm','remote',?1,'[\"remote-node:mocknode\"]',1,?2,?2);")
    #[redAdminId, legPastIso]
  let redSup1 ← newRemoteJobSupervisor jwtSec false
  redSup1.boundPortRef.set 13000
  let nextSeq ← jobSeqRef.get
  let expectedJobId := s!"job-mock-{nextSeq + 1}"
  redSup1.mu.atomically (modify (·.push expectedJobId))
  let surviveSpec : RemoteTurnSpec := {
    missionId        := "m-survive-redeploy"
    targetNodeId     := "mocknode"
    backend          := "opencode"
    modelOverride    := "builtin/smart"
    workingDirectory := ""
    project          := "leanvm"
    ownerUserId      := redAdminId
    authorityMode    := "writer"
    placementKind    := "remote"
    tagsJson         := "[\"remote-node:mocknode\"]"
    prompt           := "Continue across Core redeploy"
  }
  let subSurviveRes ← submitRemoteMissionTurn redStore1 (some redMStore1) (some rHub) (some bHub) redSup1 redeployRoot surviveSpec nowSec
  closeManagedComputeStore redMStore1
  closeCoreStore redStore1
  let .ok submittedJobId := subSurviveRes
    | do discard <| (IO.FS.removeDirAll redeployRoot).toBaseIO; return some s!"submitRemoteMissionTurn for m-survive-redeploy failed: {subSurviveRes}"
  let .ok redStore2 ← openCoreStore redeployData 0 "prod"
    | do discard <| (IO.FS.removeDirAll redeployRoot).toBaseIO; return some "openCoreStore redeploy 2 failed"
  let .ok () ← ensureQueueContSchema redStore2
    | do closeCoreStore redStore2; discard <| (IO.FS.removeDirAll redeployRoot).toBaseIO; return some "ensureQueueContSchema redeploy 2 failed"
  let .ok redMStore2 ← openManagedComputeStore s!"{redeployData}/managed_compute.db"
    | do closeCoreStore redStore2; discard <| (IO.FS.removeDirAll redeployRoot).toBaseIO; return some "openManagedComputeStore redeploy 2 failed"
  let lostCount ← interruptTurnsLostToRestart redStore2.missionsDb
  let redSup2 ← newRemoteJobSupervisor jwtSec false
  redSup2.boundPortRef.set 13000
  let redBHub2 ← newBroadcastHub
  let reattachedCount ← reattachActiveRemoteJobsOnStartup redStore2 (some redMStore2) (some rHub) (some redBHub2) redSup2 redeployRoot
  let mut surviveDone := false
  for _ in [0:80] do
    if !surviveDone then
      if let .ok rs ← execParamQuery redStore2.missionsDb "SELECT status FROM missions WHERE id='m-survive-redeploy';" #[] then
        if ((rs[1]?.bind (·[0]?)).getD "") == "completed" then
          surviveDone := true
      if !surviveDone then
        IO.sleep 30
  let surviveEvRes ← execParamQuery redStore2.missionsDb
    "SELECT event_type, COALESCE(content, payload, '') FROM mission_events WHERE mission_id='m-survive-redeploy' ORDER BY id ASC;" #[]
  let surviveEvStr := match surviveEvRes with | .ok rs => rowsToJsonArray rs | .error _ => ""
  let surviveStRes ← execParamQuery redStore2.missionsDb
    "SELECT status, COALESCE(session_id,'') FROM missions WHERE id='m-survive-redeploy';" #[]
  let surviveSt := match surviveStRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let surviveSid := match surviveStRes with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  closeManagedComputeStore redMStore2
  closeCoreStore redStore2
  discard <| (IO.FS.removeDirAll redeployRoot).toBaseIO
  if lostCount != 0 || reattachedCount != 1 || !surviveDone || surviveSt != "completed" || surviveSid != "ses_mock1" ||
     (surviveEvStr.splitOn "tool_result").length < 2 ||
     (surviveEvStr.splitOn "Babylon progress is 94%.").length < 2 then
    return some s!"surviving remote turn lost events across Core restart: job={submittedJobId} lost={lostCount} reattached={reattachedCount} done={surviveDone} st={surviveSt} sid={surviveSid} evs={surviveEvStr}"
  return none

set_option maxHeartbeats 1200000 in
def runRemoteDispatchWakeupAndBtwTests (_baseCfg : CoreConfig) : IO UInt32 := do
  let ts ← IO.monoNanosNow
  let workRoot := s!"/tmp/orb_remote_btw_wakeup_{ts}"
  let dataRoot := s!"{workRoot}/.sandboxed-sh"
  discard <| (IO.FS.removeDirAll workRoot).toBaseIO
  IO.FS.createDirAll (System.FilePath.mk s!"{dataRoot}/missions")

  let .ok (nodeListenFd, nodePort) ← tcpListen "127.0.0.1" 0 32
    | do IO.eprintln "[orb-core-test] FAIL: mock OrbNode listen failed"; return 1

  let stopMockRef ← IO.mkRef false
  let submittedJobsRef ← IO.mkRef (#[] : Array OrbBin.Json.JVal)
  let cancelledJobsRef ← IO.mkRef (#[] : Array String)
  let jobStatesRef ← IO.mkRef (#[] : Array (String × String))
  let jobSeqRef ← IO.mkRef (0 : Nat)
  let ndjsonLines :=
    "{\"type\":\"tool_use\",\"sessionID\":\"ses_mock1\",\"part\":{\"id\":\"call_1\",\"tool\":\"bash\",\"state\":{\"status\":\"completed\",\"input\":{\"command\":\"ls\"}}}}\n" ++
    "{\"type\":\"text\",\"sessionID\":\"ses_mock1\",\"part\":{\"text\":\"Babylon progress is 94%.\"}}\n"
  let ndjsonLen := ndjsonLines.utf8ByteSize

  let mockTask ← IO.asTask (prio := .dedicated) do
    while !(← stopMockRef.get) do
      match ← tcpAcceptPoll nodeListenFd 80 with
      | .error _ => pure ()
      | .ok cfd =>
        match ← readHttpRequestFromFd cfd none 2000 with
        | .error _ => discard <| closeFd cfd
        | .ok req =>
          let authOk := req.headers.any (fun (k, v) =>
            k.toLower == "authorization" && v.trimAscii.toString == "Bearer mock-node-secret-token")
          let (statusLine, respBody) ←
            if !authOk then
              pure ("401 Unauthorized", "{\"error\":\"unauthorized\"}")
            else if req.method == "POST" && req.path == "/jobs" then do
              let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
              submittedJobsRef.modify (·.push jv)
              let ltok := (jv.fieldStr? "lease_token").getD ""
              let pl := (jv.field? "payload").getD (.obj #[])
              let mid := (jv.fieldStr? "mission_id").getD ((pl.fieldStr? "mission_id").getD "")
              if ltok.isEmpty then
                pure ("400 Bad Request", "{\"error\":\"missing_lease_token\"}")
              else if mid == "m-btw-fail" then
                pure ("422 Unprocessable Entity", "{\"error\":\"node_rejected\"}")
              else do
                let n ← jobSeqRef.modifyGet (fun c => (c + 1, c + 1))
                let reqJid := (jv.fieldStr? "job_id").getD ""
                let jid := if !reqJid.isEmpty then reqJid else s!"job-mock-{n}"
                pure ("200 OK", s!"\{\"job_id\":{jsonEscape jid},\"state\":\"running\"}")
            else if req.method == "GET" && req.path.startsWith "/jobs/" && (req.path.splitOn "/log").length > 1 then do
              let qParts := req.path.splitOn "offset="
              let off := match qParts[1]? with
                | some tail => ((tail.splitOn "&")[0]?.bind String.toNat?).getD 0
                | none => 0
              let chunk := if off ≥ ndjsonLen then "" else ndjsonLines
              let bodyJson := OrbBin.Json.renderCompact (.obj #[
                ("job_id", .str "job-mock"),
                ("offset", .nat off),
                ("next_offset", .nat ndjsonLen),
                ("log_len", .nat ndjsonLen),
                ("data", .str chunk),
                ("state", .str "succeeded")
              ])
              pure ("200 OK", bodyJson)
            else if req.method == "POST" && req.path.startsWith "/jobs/" && req.path.endsWith "/cancel" then do
              let p0 := (req.path.drop 6).toString
              let jid := (p0.splitOn "/cancel")[0]?.getD ""
              cancelledJobsRef.modify (·.push jid)
              jobStatesRef.modify (fun xs => (xs.filter (·.1 != jid)).push (jid, "cancelled"))
              pure ("200 OK", s!"\{\"job_id\":{jsonEscape jid},\"state\":\"cancelled\",\"cancel_requested\":true}")
            else if req.method == "GET" && req.path.startsWith "/jobs/" then do
              let jid := ((req.path.drop 6).toString.splitOn "?")[0]?.getD ""
              let overrides ← jobStatesRef.get
              let st := ((overrides.find? (·.1 == jid)).map (·.2)).getD "succeeded"
              if st == "cancelled" || st == "canceled" then
                pure ("200 OK", s!"\{\"job_id\":{jsonEscape jid},\"state\":{jsonEscape st},\"error\":\"Cancelled on node\"}")
              else if st == "running" then
                pure ("200 OK", s!"\{\"job_id\":{jsonEscape jid},\"state\":\"running\"}")
              else
                pure ("200 OK", s!"\{\"job_id\":{jsonEscape jid},\"state\":{jsonEscape st},\"exit_code\":0}")
            else
              pure ("404 Not Found", "{\"error\":\"not_found\"}")
          let bBytes := respBody.toUTF8
          let wire :=
            (s!"HTTP/1.1 {statusLine}\r\nContent-Type: application/json\r\n" ++
             s!"Content-Length: {bBytes.size}\r\nConnection: close\r\n\r\n").toUTF8 ++ bBytes
          discard <| writeAll cfd wire false
          discard <| closeFd cfd
    discard <| closeFd nodeListenFd

  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES" s!"mocknode=http://127.0.0.1:{nodePort}|SANDBOXED_REMOTE_NODE_MOCKNODE_TOKEN"
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODE_MOCKNODE_TOKEN" "mock-node-secret-token"
  OrbBin.PosixExt.setenvVar "SANDBOXED_PUBLIC_URL" "http://127.0.0.1:13000"

  let stopEnvAndMock : IO Unit := do
    stopMockRef.set true
    discard <| IO.ofExcept (← IO.wait mockTask)
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODE_MOCKNODE_TOKEN"
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_PUBLIC_URL"
    discard <| (IO.FS.removeDirAll workRoot).toBaseIO

  let store ← match ← openCoreStore dataRoot 0 "prod" with
    | .ok s => pure s
    | .error e => stopEnvAndMock; IO.eprintln s!"[orb-core-test] FAIL: openCoreStore remote test failed: {e}"; return 1
  let .ok () ← ensureQueueContSchema store
    | do closeCoreStore store; stopEnvAndMock; IO.eprintln "[orb-core-test] FAIL: ensureQueueContSchema remote test failed"; return 1
  let .ok mStore ← openManagedComputeStore s!"{dataRoot}/managed_compute.db"
    | do closeCoreStore store; stopEnvAndMock; IO.eprintln "[orb-core-test] FAIL: openManagedComputeStore remote test failed"; return 1

  let fail (msg : String) : IO UInt32 := do
    closeManagedComputeStore mStore
    closeCoreStore store
    stopEnvAndMock
    IO.eprintln s!"[orb-core-test] FAIL (remote-dispatch-wakeup-btw): {msg}"
    return 1

  let jwtSec := "remote-btw-wakeup-jwt-secret-0123456789abcdef"
  let nowSec : UInt64 := 1794400000
  let cfg : CoreConfig := {
    host := "127.0.0.1"
    port := 13000
    workingDir := workRoot
    devMode := false
    dashboardPassword := "strong-prod-pass-1234"
    jwtSecret := jwtSec
  }
  let .ok remoteAdminId ← bootstrapUsersAndBackfill store #[("admin", cfg.dashboardPassword)] (formatEpochIso8601Utc nowSec)
    | return (← fail "remote fixture bootstrap failed")
  let hsJwt := issueHs256Jwt jwtSec remoteAdminId "admin" nowSec (nowSec + 86400) "admin"
  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true, dailyCapCents := 5000, maxConcurrent := 20 } : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (0 : UInt64)
  let bHub ← newBroadcastHub
  let rHub ← newRelayHub 0
  let remSup ← newRemoteJobSupervisor jwtSec false
  remSup.boundPortRef.set 13000
  let appSt : CoreAppState := {
    cfg := cfg
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef
    proxyCooldownsRef := cooldownsRef
    seqRef := seqRef
    managedStore? := some mStore
    broadcastHub? := some bHub
    relayHub? := some rHub
    remoteSup? := some remSup
  }

  let sendJson (method path tok body : String) : IO (Nat × String) := do
    let bBytes := body.toUTF8
    let authLine := if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n"
    let rawWire :=
      (s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authLine}" ++
       s!"Content-Type: application/json\r\nContent-Length: {bBytes.size}\r\n\r\n").toUTF8 ++ bBytes
    match parseRequest rawWire none with
    | .error _ => return (599, "parse_err")
    | .ok req =>
      match ← dispatchCoreRequest appSt req nowSec with
      | .error _ => return (101, "")
      | .ok r => return (r.status, (String.fromUTF8? r.body).getD "")

  -- Seed remote parent mission `m-parent-rem` placed on `mocknode` via `mission_runs.scope_unit = 'remote-node:mocknode'`
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,created_at,updated_at) " ++
     "VALUES('m-parent-rem','leanvm faster','active','opencode','','leanvm','managed','[]',1,'2026-11-12T06:00:00Z','2026-11-12T06:05:00Z');") #[]
  -- This mission is inserted after bootstrap; give it the same real owner as
  -- normal REST/runner-created rows rather than relying on an unowned fixture.
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET owner_user_id=?1 WHERE id='m-parent-rem';" #[remoteAdminId]
  let _ ← store.missionsDb.mu.atomically do
    insertMissionRunUnlocked store.missionsDb
      "r-parent-1" "m-parent-rem" "1" "running" "" "" "2026-11-12T06:05:00Z" false "orb-core" "remote-node:mocknode"
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_events(mission_id,seq,sequence,event_type,timestamp,content) VALUES" ++
     "('m-parent-rem',1,1,'user_message','2026-11-12T06:00:01Z','Benchmark leanvm on babylon')," ++
     "('m-parent-rem',2,2,'assistant_message','2026-11-12T06:04:00Z','Wave 3 running on babylon.');") #[]

  -- 1. Live `/btw/agent` inherits `mocknode`, keeps `working_directory=''` + `fork-workspace:m-parent-rem`, launches turn, streams NDJSON
  let (btwSt, btwBody) ← sendJson "POST" "/api/control/missions/m-parent-rem/btw/agent" hsJwt
    "{\"id\":\"m-btw-ok\",\"idempotency_key\":\"btw-idem-ok\",\"side_question\":\"où en est le run ?\",\"side_context_mode\":\"incremental\"}"
  if btwSt != 201 ||
     (btwBody.splitOn "\"status\":\"active\"").length < 2 ||
     (btwBody.splitOn "\"remote_node_id\":\"mocknode\"").length < 2 then
    return (← fail s!"/btw/agent expected 201 active on mocknode, got {btwSt}: {btwBody}")

  let mut btwCompleted := false
  for _ in [0:80] do
    if !btwCompleted then
      if let .ok rs ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id='m-btw-ok';" #[] then
        if ((rs[1]?.bind (·[0]?)).getD "") == "completed" then
          btwCompleted := true
      if !btwCompleted then
        IO.sleep 30
  if !btwCompleted then
    return (← fail "m-btw-ok did not complete within 2.4s")

  let jobs1 ← submittedJobsRef.get
  let j0 := jobs1[0]?.getD (.obj #[])
  let j0Pl := (j0.field? "payload").getD (.obj #[])
  let j0Cmd := (j0Pl.fieldStr? "command").getD ""
  let j0Env := (j0Pl.field? "env").getD (.obj #[])
  let j0ProxyKey := (j0Env.fieldStr? "SANDBOXED_PROXY_API_KEY").getD ""
  let j0McpTok := (j0Env.fieldStr? "SANDBOXED_MCP_TOKEN").getD ""
  if (j0Pl.fieldBool? "side_question") != some true ||
     (j0Cmd.splitOn "fork_dir=\"$fork_root/m-parent-rem\"").length < 2 ||
     (j0Cmd.splitOn "opencode run --format json").length < 2 ||
     !j0ProxyKey.startsWith "orb-mpt-v1_" ||
     !j0McpTok.startsWith "mcp1." then
    return (← fail s!"m-btw-ok job payload mismatch: cmd={j0Cmd} proxyKey={j0ProxyKey.take 12} mcpTok={j0McpTok.take 8}")

  let btwRowRes ← execParamQuery store.missionsDb
    "SELECT working_directory, session_id, updated_at FROM missions WHERE id='m-btw-ok';" #[]
  let btwWd := match btwRowRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "x" | .error _ => "x"
  let btwSid := match btwRowRes with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let btwUpd := match btwRowRes with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let btwEvRes ← execParamQuery store.missionsDb
    "SELECT event_type, COALESCE(content, payload, '') FROM mission_events WHERE mission_id='m-btw-ok' ORDER BY id ASC;" #[]
  let btwEvStr := match btwEvRes with | .ok rs => rowsToJsonArray rs | .error _ => ""
  if btwWd != "" || btwSid != "ses_mock1" || !btwUpd.endsWith "Z" || (btwUpd.splitOn "T").length < 2 ||
     (btwEvStr.splitOn "tool_result").length < 2 ||
     (btwEvStr.splitOn "Babylon progress is 94%.").length < 2 then
    return (← fail s!"m-btw-ok post-run DB mismatch: wd={btwWd} sid={btwSid} upd={btwUpd} evs={btwEvStr}")

  -- 2. Fail-closed `/btw/agent`: when remote node returns 503, returns HTTP 502 and leaves zero orphan `awaiting_user` rows
  let (failBtwSt, failBtwBody) ← sendJson "POST" "/api/control/missions/m-parent-rem/btw/agent" hsJwt
    "{\"id\":\"m-btw-fail\",\"idempotency_key\":\"btw-idem-fail\",\"side_question\":\"test fail\",\"side_context_mode\":\"clean\"}"
  let orphanRes ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM missions WHERE id='m-btw-fail';" #[]
  let orphanCnt := match orphanRes with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 99 | .error _ => 99
  if failBtwSt != 502 || orphanCnt != 0 then
    return (← fail s!"fail-closed /btw/agent expected 502 and 0 orphans, got st={failBtwSt} cnt={orphanCnt} body={failBtwBody}")

  -- 3. MCP `schedule_wakeup` + `get_action` + `wait_actions` + idempotent replay + executor self-confinement + firing due wakeup
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET status='awaiting_user', session_id='ses_parent_prev', updated_at='2026-11-12T06:10:00Z' WHERE id='m-parent-rem';" #[]
  let _ ← execParamQuery store.missionsDb
    "UPDATE mission_runs SET execution_state='terminal', updated_at='2026-11-12T06:10:00Z' WHERE mission_id='m-parent-rem';" #[]
  let (wSessSt, wSessBody) ← sendJson "POST" "/api/mcp/session" hsJwt
    "{\"mission_id\":\"m-parent-rem\",\"role\":\"worker\",\"project\":\"leanvm\"}"
  let wMcpTok := ((OrbBin.Json.parse wSessBody).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  if wSessSt != 200 || !wMcpTok.startsWith "mcp1." then
    return (← fail s!"mint worker MCP session failed: {wSessSt} {wSessBody}")

  let (_, crossWakeBody) ← sendJson "POST" "/api/mcp/call" wMcpTok
    "{\"name\":\"schedule_wakeup\",\"arguments\":{\"mission_id\":\"other-mission\",\"delay_seconds\":60,\"prompt\":\"nope\",\"reason\":\"test\",\"idempotency_key\":\"wk-cross\"}}"
  if (crossWakeBody.splitOn "\"not_found\"").length < 2 then
    return (← fail s!"worker session must not disclose an absent or foreign wakeup target: {crossWakeBody}")

  let wakeCallPayload :=
    "{\"name\":\"schedule_wakeup\",\"arguments\":{\"delay_seconds\":60,\"prompt\":\"Check wave 4\",\"reason\":\"poll\",\"idempotency_key\":\"wk-idem-1\"}}"
  let (wkSt1, wkBody1) ← sendJson "POST" "/api/mcp/call" wMcpTok wakeCallPayload
  let (wkSt2, wkBody2) ← sendJson "POST" "/api/mcp/call" wMcpTok wakeCallPayload
  let wkRes1 := ((OrbBin.Json.parse wkBody1).toOption.getD (.obj #[]) |>.field? "result").getD (.obj #[])
  let wkRes2 := ((OrbBin.Json.parse wkBody2).toOption.getD (.obj #[]) |>.field? "result").getD (.obj #[])
  let wkActId1 := (wkRes1.fieldStr? "action_id").getD ""
  let wkActId2 := (wkRes2.fieldStr? "action_id").getD ""
  let wkContId1 := (wkRes1.fieldStr? "continuation_id").getD ""
  if wkSt1 != 200 || wkSt2 != 200 || wkActId1.isEmpty || wkContId1.isEmpty || wkActId1 != wkActId2 then
    return (← fail s!"schedule_wakeup / idempotent replay failed: b1={wkBody1} b2={wkBody2}")

  let (gaSt, gaBody) ← sendJson "POST" "/api/mcp/call" wMcpTok
    s!"\{\"name\":\"get_action\",\"arguments\":\{\"action_id\":{jsonEscape wkActId1}}}"
  let (waSt, waBody) ← sendJson "POST" "/api/mcp/call" wMcpTok
    s!"\{\"name\":\"wait_actions\",\"arguments\":\{\"action_ids\":[{jsonEscape wkActId1}]}}"
  if gaSt != 200 || (gaBody.splitOn "\"state\":\"succeeded\"").length < 2 ||
     waSt != 200 || (waBody.splitOn "\"all_succeeded\":true").length < 2 then
    return (← fail s!"get_action / wait_actions failed: ga={gaBody} wa={waBody}")

  let preJobsCnt := (← submittedJobsRef.get).size
  discard <| tickContinuationScheduler store (some mStore) (some rHub) (some bHub) remSup none workRoot none (some (nowSec + 61))
  let postJobs ← submittedJobsRef.get
  if postJobs.size != preJobsCnt + 1 then
    return (← fail s!"tickContinuationScheduler did not dispatch due wakeup job: pre={preJobsCnt} post={postJobs.size}")
  let wkJobCmd := (((postJobs.back?.getD (.obj #[])).field? "payload").getD (.obj #[]) |>.fieldStr? "command").getD ""
  if (wkJobCmd.splitOn "--session 'ses_parent_prev'").length < 2 then
    return (← fail s!"woken remote turn did not resume ses_parent_prev: cmd={wkJobCmd}")
  let mut parentDone := false
  for _ in [0:80] do
    if !parentDone then
      if let .ok rs ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id='m-parent-rem';" #[] then
        if ((rs[1]?.bind (·[0]?)).getD "") == "completed" then
          parentDone := true
      if !parentDone then
        IO.sleep 30
  if !parentDone then
    return (← fail "woken m-parent-rem did not reach completed")

  -- 4. Legacy `automations` migration + recurring `interval:<secs>` re-arm + parking in `awaiting_user` while armed
  let legPastIso := formatEpochIso8601Utc (nowSec - 600)
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,session_id,run_generation,created_at,updated_at) " ++
     "VALUES('m-legacy-auto','ldgr','completed','opencode','','ldgr','managed','[\"remote-node:mocknode\"]','ses_ldgr1',2,?1,?1);") #[legPastIso]
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET owner_user_id=?1 WHERE id='m-legacy-auto';" #[remoteAdminId]
  let _ ← execParamQuery store.missionsDb
    ("CREATE TABLE IF NOT EXISTS automations (" ++
     "id TEXT PRIMARY KEY NOT NULL, mission_id TEXT NOT NULL, command_source_type TEXT NOT NULL DEFAULT 'inline', " ++
     "command_source_data TEXT NOT NULL, trigger_type TEXT NOT NULL, trigger_data TEXT NOT NULL, " ++
     "active INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL, last_triggered_at TEXT, " ++
     "stop_policy TEXT NOT NULL DEFAULT 'never', fresh_session TEXT NOT NULL DEFAULT 'keep', retry_config TEXT NOT NULL DEFAULT '{}');") #[]
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO automations(id,mission_id,command_source_data,trigger_type,trigger_data,active,created_at,last_triggered_at) " ++
     "VALUES('auto-ldgr-1','m-legacy-auto','{\"content\":\"Check Ashur wave\"}','interval','{\"seconds\":120}',1,?1,?1);") #[legPastIso]

  let preLegJobs := (← submittedJobsRef.get).size
  discard <| tickContinuationScheduler store (some mStore) (some rHub) (some bHub) remSup none workRoot none (some (nowSec + 300))
  let postLegJobs := (← submittedJobsRef.get).size
  let autoActiveRes ← execParamQuery store.missionsDb "SELECT active FROM automations WHERE id='auto-ldgr-1';" #[]
  let autoActive := match autoActiveRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "1" | .error _ => "1"
  let rearmedRes ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-legacy-auto' AND phase=1 AND recurrence='interval:120';" #[]
  let rearmedCnt := match rearmedRes with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  if postLegJobs != preLegJobs + 1 || autoActive != "0" || rearmedCnt != 1 then
    return (← fail s!"legacy automations migration / interval re-arm failed: jobs={preLegJobs}->{postLegJobs} active={autoActive} rearmed={rearmedCnt}")

  let mut legParked := false
  for _ in [0:80] do
    if !legParked then
      if let .ok rs ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id='m-legacy-auto';" #[] then
        if ((rs[1]?.bind (·[0]?)).getD "") == "awaiting_user" then
          legParked := true
      if !legParked then
        IO.sleep 30
  if !legParked then
    return (← fail "m-legacy-auto with armed recurring interval did not park in awaiting_user after turn completion")
  let legFiredStuckRes ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-legacy-auto' AND phase IN (2,3);" #[]
  let legFiredStuck := match legFiredStuckRes with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 99 | .error _ => 99
  let (legDetSt, legDetBody) ← sendJson "GET" "/api/control/missions/m-legacy-auto" hsJwt ""
  if legFiredStuck != 0 || legDetSt != 200 ||
     (legDetBody.splitOn "\"state\":\"error\"").length != 1 ||
     (legDetBody.splitOn "\"state\":\"queued\"").length != 1 ||
     (legDetBody.splitOn "\"state\":\"scheduled\"").length != 2 then
    return (← fail s!"recurring wakeup left ghost queued/error continuation on m-legacy-auto: stuck={legFiredStuck} st={legDetSt} body={legDetBody}")

  -- 5. Admin-owned mission (`owner_user_id` set, `role='admin'`, empty `unix_username`) signs `job:submit` lease with `caller_role='admin'`,
  --    and `"model":"smart"` resolves chain `"builtin/smart"` instead of forwarding `"smart"` raw!
  let bootAdm? ← getUserByUsername? store "admin"
  let admUid := (bootAdm?.map (·.id)).getD ""
  if admUid.isEmpty then
    return (← fail "missing bootstrap admin user in runRemoteDispatchWakeupAndBtwTests")
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO missions(id,title,status,backend,model_override,working_directory,project,placement_kind,owner_user_id,tags,run_generation,created_at,updated_at) " ++
     "VALUES('m-admin-owned','admin remote','failed','opencode','builtin/smart','','leanvm','managed',?1,'[\"remote-node:mocknode\"]',1,?2,?2);")
    #[admUid, legPastIso]
  let (resAdmSt, resAdmBody) ← sendJson "POST" "/api/control/missions/m-admin-owned/resume" hsJwt "{}"
  if resAdmSt != 200 then
    return (← fail s!"resume m-admin-owned failed: {resAdmSt} {resAdmBody}")
  let admJob := (← submittedJobsRef.get).back?.getD (.obj #[])
  let admLeaseTok := (admJob.fieldStr? "lease_token").getD ""
  let admLeaseB64 := (admLeaseTok.splitOn ".").headD ""
  let admLeaseJson :=
    match OrbBin.PosixExt.base64Decode? admLeaseB64 with
    | some bs => (String.fromUTF8? bs).getD ""
    | none => ""
  if (admLeaseJson.splitOn "\"caller_role\":\"admin\"").length < 2 ||
     (admLeaseJson.splitOn s!"\"owner_user_id\":{jsonEscape admUid}").length < 2 then
    return (← fail s!"admin-owned remote lease did not carry caller_role=admin: {admLeaseJson}")

  let _ ← execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO model_routing_chains(id,name,models_json,updated_at) VALUES('builtin/smart','Smart (Default)','[{\"provider_id\":\"antigravity\",\"model_id\":\"gemini-4-argon-low\"}]','t1');" #[]
  OrbBin.PosixExt.setenvVar "CLI_PROXY_API_KEY" "test-cli-proxy-key"
  OrbBin.PosixExt.setenvVar "CLI_PROXY_API_BASE_URL" "http://127.0.0.1:18317"
  let loadedChains ← loadRoutingChainsFromStore store workRoot
  OrbBin.PosixExt.setenvVar "CLI_PROXY_API_KEY" ""
  OrbBin.PosixExt.setenvVar "CLI_PROXY_API_BASE_URL" ""
  appSt.chainsRef.set loadedChains
  let forwardedModelRef ← IO.mkRef ""
  let appWithMockProxy : CoreAppState := {
    appSt with
    proxyMockTransport? := some (fun tgt => do
      forwardedModelRef.set tgt.modelId
      return .ok { status := 200, headers := #[], body :=
        "{\"id\":\"chatcmpl-1\",\"choices\":[],\"usage\":{\"prompt_tokens\":1200,\"completion_tokens\":300,\"prompt_tokens_details\":{\"cached_tokens\":200}}}".toUTF8 })
  }
  let smartBody := "{\"model\":\"smart\",\"messages\":[]}".toUTF8
  let smartReqRaw :=
    (s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {hsJwt}\r\n" ++
     s!"Content-Type: application/json\r\nContent-Length: {smartBody.size}\r\n\r\n").toUTF8 ++ smartBody
  match parseRequest smartReqRaw none with
  | .error _ => return (← fail "parse smartReqRaw failed")
  | .ok sReq =>
    match ← dispatchCoreRequest appWithMockProxy sReq nowSec with
    | .error _ => return (← fail "dispatch smartReqRaw returned 101")
    | .ok sResp =>
      let fwdMdl ← forwardedModelRef.get
      if sResp.status != 200 || fwdMdl != "gemini-4-argon-low" then
        return (← fail s!"model='smart' did not resolve builtin/smart target: status={sResp.status} fwd={fwdMdl}")
      let usageRows ← execParamQuery store.missionsDb
        "SELECT input_tokens,output_tokens,cache_read_tokens,cost_cents FROM proxy_usage WHERE model='gemini-4-argon-low' ORDER BY id DESC LIMIT 1;" #[]
      match usageRows with
      | .ok rows =>
        if rows.size < 2 || rows[1]! != #["1000", "300", "200", "1"] then
          return (← fail s!"proxied call did not record its usage: {rows}")
      | .error e => return (← fail s!"proxy_usage query failed: {e}")
  let sseUsage := extractProxyUsage
    ("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":40,\"cache_read_input_tokens\":900,\"cache_creation_input_tokens\":60}}}\n\n" ++
     "data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":25}}\n\ndata: [DONE]\n").toUTF8
  if sseUsage != { input := 40, output := 25, cacheCreate := 60, cacheRead := 900 } then
    return (← fail s!"SSE usage was not merged across events: {repr sseUsage}")

  let nativeUsage := extractProxyUsage
    "data: {\"response\":{\"usageMetadata\":{\"promptTokenCount\":12,\"cachedContentTokenCount\":3,\"candidatesTokenCount\":4,\"thoughtsTokenCount\":2}}}\n\n".toUTF8
  if nativeUsage != { input := 9, cacheRead := 3, output := 6, reasoning := 2 } then
    return (← fail s!"Native Antigravity usage buckets differ: {repr nativeUsage}")

  -- 6. Remote node job cancellation reconciliation:
  --    (a) Core-initiated stop (`POST /api/control/missions/:id/stop`) cancels the node job and reconciles
  --        both `remote_node_jobs` and `projects.remote_jobs` to `'cancelled'` (so `activeJobsByNode` drops to 0).
  --    (b) `/api/durable-jobs/:id/cancel` forwards `POST /jobs/:id/cancel` to the remote node and reconciles
  --        both ledgers.
  --    (c) Node-reported `canceled` (single-l) or `cancelled` in `spawnRemoteJobPoller` normalizes to `'cancelled'`
  --        and settles the mission/run + ledgers cleanly.
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,placement_job_id,owner_user_id,tags,run_generation,created_at,updated_at) " ++
     "VALUES('m-cancel-stop','cancel stop test','active','opencode','','leanvm','managed','job-cancel-stop-1',?1,'[\"remote-node:mocknode\"]',1,?2,?2);")
    #[admUid, legPastIso]
  let _ ← store.missionsDb.mu.atomically do
    insertMissionRunUnlocked store.missionsDb
      "r-cancel-stop-1" "m-cancel-stop" "1" "running" "" "job-cancel-stop-1" legPastIso true "remote-job:job-cancel-stop-1" "remote-node:mocknode"
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
     "VALUES('job-cancel-stop-1','m-cancel-stop','mocknode','running','{}',?1,?1);") #[legPastIso]
  let _ ← execParamQuery store.projectsDb
    ("INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,accepted_at,heartbeat_at,updated_at) " ++
     "VALUES('job-cancel-stop-1','m-cancel-stop','mocknode','mission','running',?1,?1,?1,?1);") #[legPastIso]
  let (stopSt, stopBody) ← sendJson "POST" "/api/control/missions/m-cancel-stop/stop" hsJwt "{}"
  let stopRnjRes ← execParamQuery store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id='job-cancel-stop-1';" #[]
  let stopRnjSt := match stopRnjRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let stopPrjRes ← execParamQuery store.projectsDb "SELECT state, COALESCE(finished_at,'') FROM remote_jobs WHERE job_id='job-cancel-stop-1';" #[]
  let stopPrjSt := match stopPrjRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let stopPrjFin := match stopPrjRes with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let cJobsAfterStop ← cancelledJobsRef.get
  if stopSt != 200 || !cJobsAfterStop.contains "job-cancel-stop-1" ||
     stopRnjSt != "cancelled" || stopPrjSt != "cancelled" || stopPrjFin.isEmpty then
    return (← fail s!"POST /stop did not reconcile remote job cancellation: st={stopSt} body={stopBody} cancelled={cJobsAfterStop} rnj={stopRnjSt} prj=({stopPrjSt},{stopPrjFin})")

  -- (b) `/api/durable-jobs/:id/cancel` forwards `POST /jobs/:id/cancel` to `mocknode` and reconciles `remote_jobs`
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
     "VALUES('job-durable-cancel-1','m-cancel-stop','mocknode','running','{}',?1,?1);") #[legPastIso]
  let _ ← execParamQuery store.projectsDb
    ("INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,accepted_at,heartbeat_at,updated_at) " ++
     "VALUES('job-durable-cancel-1','m-cancel-stop','mocknode','mission','running',?1,?1,?1,?1);") #[legPastIso]
  let (djCancelSt, djCancelBody) ← sendJson "POST" "/api/durable-jobs/job-durable-cancel-1/cancel" hsJwt "{}"
  let cJobsAfterDj ← cancelledJobsRef.get
  let djPrjRes ← execParamQuery store.projectsDb "SELECT state, COALESCE(finished_at,'') FROM remote_jobs WHERE job_id='job-durable-cancel-1';" #[]
  let djPrjSt := match djPrjRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let djPrjFin := match djPrjRes with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if djCancelSt != 200 || !cJobsAfterDj.contains "job-durable-cancel-1" || djPrjSt != "cancelled" || djPrjFin.isEmpty then
    return (← fail s!"POST /api/durable-jobs/:id/cancel did not cancel on node or update remote_jobs: st={djCancelSt} body={djCancelBody} cancelled={cJobsAfterDj} prj=({djPrjSt},{djPrjFin})")

  -- (c) Node-side cancellation (`state: "canceled"` on node) observed by `spawnRemoteJobPoller`
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO missions(id,title,status,backend,model_override,working_directory,project,placement_kind,owner_user_id,tags,run_generation,created_at,updated_at) " ++
     "VALUES('m-node-canceled','node canceled turn','active','opencode','builtin/smart','','leanvm','managed',?1,'[\"remote-node:mocknode\"]',1,?2,?2);")
    #[admUid, legPastIso]
  let _ ← store.missionsDb.mu.atomically do
    insertMissionRunUnlocked store.missionsDb
      "r-node-canceled-1" "m-node-canceled" "1" "running" "" "job-node-canceled-1" legPastIso true "remote-job:job-node-canceled-1" "remote-node:mocknode"
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
     "VALUES('job-node-canceled-1','m-node-canceled','mocknode','running','{}',?1,?1);") #[legPastIso]
  let _ ← execParamQuery store.projectsDb
    ("INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,accepted_at,heartbeat_at,updated_at) " ++
     "VALUES('job-node-canceled-1','m-node-canceled','mocknode','mission','running',?1,?1,?1,?1);") #[legPastIso]
  jobStatesRef.modify (fun xs => xs.push ("job-node-canceled-1", "canceled"))
  spawnRemoteJobPoller store (some mStore) (some rHub) (some bHub) remSup workRoot
    "m-node-canceled" "opencode" "mocknode" "job-node-canceled-1" "" 0
  let mut nodeCanceledSettled := false
  for _ in [0:60] do
    if !nodeCanceledSettled then
      if let .ok rs ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id='m-node-canceled';" #[] then
        if ((rs[1]?.bind (·[0]?)).getD "") == "cancelled" then
          nodeCanceledSettled := true
      if !nodeCanceledSettled then
        IO.sleep 30
  let ncRnjRes ← execParamQuery store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id='job-node-canceled-1';" #[]
  let ncRnjSt := match ncRnjRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let ncPrjRes ← execParamQuery store.projectsDb "SELECT state, COALESCE(finished_at,'') FROM remote_jobs WHERE job_id='job-node-canceled-1';" #[]
  let ncPrjSt := match ncPrjRes with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let ncPrjFin := match ncPrjRes with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if !nodeCanceledSettled || ncRnjSt != "cancelled" || ncPrjSt != "cancelled" || ncPrjFin.isEmpty then
    return (← fail s!"node-side canceled job did not settle cleanly: settled={nodeCanceledSettled} rnj={ncRnjSt} prj=({ncPrjSt},{ncPrjFin})")

  -- 7. Surviving remote turn across Core restart/redeploy (including legacy `mission_runs` without `UNIQUE(mission_id, generation)`):
  if let some redeployErr ← checkSurvivingRemoteTurnRedeploy ts jwtSec cfg.dashboardPassword nowSec legPastIso jobSeqRef rHub bHub then
    return (← fail redeployErr)

  closeManagedComputeStore mStore
  closeCoreStore store
  stopEnvAndMock
  return 0

end OrbCore.SelfTest
