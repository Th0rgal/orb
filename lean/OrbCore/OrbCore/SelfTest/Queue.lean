/-
  OrbCore.SelfTest.Queue: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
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

def runR3cdQueueAndContinuationTests
    (store : CoreStore) (appSt : CoreAppState) (validJwt fixtureAdminId : String) (nowSec : UInt64) : IO UInt32 := do
  let failWith (msg : String) : IO UInt32 := do
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: {msg}"
    return 1

  -- Seed dedicated R3-C / R3-D test missions across local (`managed`), `client`, and `remote` placements
  for (mid, place, stStr) in #[("m-r3c-local", "managed", "active"), ("m-r3c-remote", "remote", "active"), ("m-r3d-cont", "managed", "awaiting_user"), ("m-r3d-place", "client", "awaiting_user")] do
    let .ok () ← upsertMission store {
      id := mid, title := s!"R3 {mid}", status := stStr,
      ownerUserId := fixtureAdminId,
      backend := "codex", modelOverride := "", modelEffort := "medium", workingDirectory := store.rootDir,
      placementKind := place, nodeBootEpoch := store.bootEpoch, updatedAt := s!"{nowSec}", totalCostCents := 0
    } | return (← failWith s!"upsertMission {mid} failed")

  -- 1. SM-04: Row-level queue CAS (`queued -> claimed -> delivered`), edit fence, crash tombstone & operator requeue
  let .ok (sEnq1, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue"
    "{\"id\":\"q-r3c-1\",\"mission_id\":\"m-r3c-local\",\"content\":\"first step\",\"source\":\"desktop\"}" nowSec
    | return (← failWith "POST /api/control/queue q-r3c-1 transport")
  if sEnq1 != 201 then return (← failWith s!"enqueue q-r3c-1 expected 201, got {sEnq1}")

  let .ok (sClaim1, bClaim1) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-1/step"
    s!"\{\"op\":0,\"run_generation\":1,\"node_boot_epoch\":{store.bootEpoch}}" nowSec
    | return (← failWith "claim q-r3c-1 transport")
  if sClaim1 != 200 || (bClaim1.splitOn "\"phase_name\":\"claimed\"").length != 2 then
    return (← failWith s!"claim q-r3c-1 mismatch: {sClaim1} {bClaim1}")

  -- Editing or deleting a claimed item MUST return 409 and change nothing
  let .ok (sEditClaimed, _) ← sendTestHttp appSt validJwt "PATCH" "/api/control/queue/q-r3c-1" "{\"content\":\"late edit\"}" nowSec
    | return (← failWith "PATCH claimed transport")
  if sEditClaimed != 409 then return (← failWith s!"PATCH claimed expected 409, got {sEditClaimed}")
  let .ok (sDelClaimed, bDelClaimed) ← sendTestHttp appSt validJwt "DELETE" "/api/control/queue/q-r3c-1" "" nowSec
    | return (← failWith "DELETE claimed transport")
  let claimedAfterDelRows ← execParamQuery store.missionsDb
    "SELECT state,phase,json_extract(payload,'$.message.content') FROM remote_message_queue WHERE user_id='core' AND message_id='q-r3c-1';" #[]
  let claimedAfterDel := match claimedAfterDelRows with | .ok rs => rs[1]?.getD #[] | .error _ => #[]
  if sDelClaimed != 409 || (bDelClaimed.splitOn "already_claimed").length != 2 || claimedAfterDel != #["claimed", "1", "first step"] then
    return (← failWith s!"DELETE claimed expected 409 with row unchanged, got {sDelClaimed} {bDelClaimed} {repr claimedAfterDel}")

  -- Confirm delivered (`op=1`, `delivery_seq=77`)
  let .ok (sDeliv1, bDeliv1) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-1/step"
    s!"\{\"op\":1,\"run_generation\":1,\"node_boot_epoch\":{store.bootEpoch},\"delivery_seq\":77}" nowSec
    | return (← failWith "deliver q-r3c-1 transport")
  if sDeliv1 != 200 || (bDeliv1.splitOn "\"delivered_seq\":77").length != 2 then
    return (← failWith s!"deliver q-r3c-1 mismatch: {sDeliv1} {bDeliv1}")

  -- Delivered item NEVER replays (`op=0`), edits (`PATCH`), or cancels (`op=5` / `DELETE`)
  let .ok (sReplayDeliv, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-1/step"
    s!"\{\"op\":0,\"run_generation\":2,\"node_boot_epoch\":{store.bootEpoch}}" nowSec
    | return (← failWith "replay delivered transport")
  let .ok (sEditDeliv, _) ← sendTestHttp appSt validJwt "PATCH" "/api/control/queue/q-r3c-1" "{\"content\":\"after deliv\"}" nowSec
    | return (← failWith "edit delivered transport")
  let .ok (sCancelDeliv, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-1/step"
    s!"\{\"op\":5,\"run_generation\":2,\"node_boot_epoch\":{store.bootEpoch}}" nowSec
    | return (← failWith "cancel delivered transport")
  let .ok (sDelDeliv, bDelDeliv) ← sendTestHttp appSt validJwt "DELETE" "/api/control/queue/q-r3c-1" "" nowSec
    | return (← failWith "DELETE delivered transport")
  let delivAfterDelRows ← execParamQuery store.missionsDb
    "SELECT state,phase,delivered_seq,json_extract(payload,'$.message.content') FROM remote_message_queue WHERE user_id='core' AND message_id='q-r3c-1';" #[]
  let delivAfterDel := match delivAfterDelRows with | .ok rs => rs[1]?.getD #[] | .error _ => #[]
  if sReplayDeliv != 409 || sEditDeliv != 409 || sCancelDeliv != 409 || sDelDeliv != 409 ||
     (bDelDeliv.splitOn "already_delivered").length != 2 ||
     delivAfterDel != #["delivered", "2", "77", "first step"] then
    return (← failWith s!"delivered queue fence violated: replay={sReplayDeliv} edit={sEditDeliv} cancel={sCancelDeliv} delete={sDelDeliv} {bDelDeliv} row={repr delivAfterDel}")

  -- `DELETE /api/control/queue/:id` on a waiting, unclaimed row cancels it cleanly (`200`),
  -- removes it from `GET /api/control/queue?mission_id=...` and the `popNextQueuedFollowup?` query filter,
  -- prevents claiming (`POST .../step`), and answers `404 {"error":"message not in queue"}` on unknown or repeat delete.
  let .ok (sDelUnknown, bDelUnknown) ← sendTestHttp appSt validJwt "DELETE" "/api/control/queue/q-r3c-nonexistent" "" nowSec
    | return (← failWith "DELETE unknown transport")
  if sDelUnknown != 404 || bDelUnknown != "{\"error\":\"message not in queue\"}" then
    return (← failWith s!"DELETE unknown expected 404 message not in queue, got {sDelUnknown} {bDelUnknown}")
  let .ok (sEnqDel, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue"
    "{\"id\":\"q-r3c-del\",\"mission_id\":\"m-r3c-local\",\"content\":\"remove me\",\"source\":\"desktop\"}" nowSec
    | return (← failWith "enqueue q-r3c-del")
  if sEnqDel != 201 then return (← failWith s!"enqueue q-r3c-del expected 201, got {sEnqDel}")
  let .ok (sListBeforeDel, bListBeforeDel) ← sendTestHttp appSt validJwt "GET" "/api/control/queue?mission_id=m-r3c-local" "" nowSec
    | return (← failWith "list queue before delete")
  if sListBeforeDel != 200 || (bListBeforeDel.splitOn "\"id\":\"q-r3c-del\"").length != 2 then
    return (← failWith s!"q-r3c-del missing before DELETE: {sListBeforeDel} {bListBeforeDel}")
  let .ok (sDelWait, bDelWait) ← sendTestHttp appSt validJwt "DELETE" "/api/control/queue/q-r3c-del" "" nowSec
    | return (← failWith "DELETE waiting transport")
  let delWaitJv := (OrbBin.Json.parse bDelWait).toOption.getD .null
  if sDelWait != 200 || delWaitJv.fieldBool? "ok" != some true ||
     delWaitJv.fieldStr? "id" != some "q-r3c-del" || delWaitJv.fieldStr? "mission_id" != some "m-r3c-local" then
    return (← failWith s!"DELETE waiting q-r3c-del mismatch: {sDelWait} {bDelWait}")
  let .ok (sListAfterDel, bListAfterDel) ← sendTestHttp appSt validJwt "GET" "/api/control/queue?mission_id=m-r3c-local" "" nowSec
    | return (← failWith "list queue after delete")
  if sListAfterDel != 200 || (bListAfterDel.splitOn "q-r3c-del").length != 1 then
    return (← failWith s!"q-r3c-del still listed after DELETE: {sListAfterDel} {bListAfterDel}")
  let .ok (sClaimDeleted, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-del/step"
    s!"\{\"op\":0,\"run_generation\":3,\"node_boot_epoch\":{store.bootEpoch}}" nowSec
    | return (← failWith "claim deleted transport")
  if sClaimDeleted != 409 then
    return (← failWith s!"claim after DELETE expected 409, got {sClaimDeleted}")
  let popFilterRows ← execParamQuery store.missionsDb
    ("SELECT COUNT(*) FROM remote_message_queue " ++
     "WHERE mission_id='m-r3c-local' AND state='waiting' AND COALESCE(phase,0)=0 AND message_id='q-r3c-del';") #[]
  let popFilterCnt := match popFilterRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 1 | .error _ => 1
  if popFilterCnt != 0 then
    return (← failWith s!"deleted row still matches popNextQueuedFollowup? filter: {repr popFilterRows}")
  let .ok (sDelRepeat, bDelRepeat) ← sendTestHttp appSt validJwt "DELETE" "/api/control/queue/q-r3c-del" "" nowSec
    | return (← failWith "DELETE repeat transport")
  if sDelRepeat != 404 || bDelRepeat != "{\"error\":\"message not in queue\"}" then
    return (← failWith s!"second DELETE expected 404 message not in queue, got {sDelRepeat} {bDelRepeat}")

  -- Crash-tombstone flow (`q-r3c-tomb`): claim -> uncertain timeout (`op=3`) -> silent claim/requeue without operator confirmation rejected -> operator requeue (`operator_confirmed=true`) succeeds!
  let .ok (sEnq2, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue"
    "{\"id\":\"q-r3c-tomb\",\"mission_id\":\"m-r3c-local\",\"content\":\"uncertain msg\",\"source\":\"telegram\"}" nowSec
    | return (← failWith "enqueue q-r3c-tomb")
  let .ok (sClaim2, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-tomb/step"
    s!"\{\"op\":0,\"run_generation\":1,\"node_boot_epoch\":{store.bootEpoch}}" nowSec
    | return (← failWith "claim q-r3c-tomb")
  let .ok (sTomb, bTomb) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-tomb/step"
    s!"\{\"op\":3,\"run_generation\":1,\"node_boot_epoch\":{store.bootEpoch},\"uncertain_timeout\":true}" nowSec
    | return (← failWith "tombstone q-r3c-tomb")
  if sEnq2 != 201 || sClaim2 != 200 || sTomb != 200 || (bTomb.splitOn "\"phase_name\":\"crash_tombstone\"").length != 2 then
    return (← failWith s!"tombstone transition failed: {sTomb} {bTomb}")
  let .ok (sSilentClaim, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-tomb/step"
    s!"\{\"op\":0,\"run_generation\":2,\"node_boot_epoch\":{store.bootEpoch}}" nowSec
    | return (← failWith "silent claim tombstone")
  let .ok (sUnconfReq, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-tomb/requeue" "{\"operator_confirmed\":false}" nowSec
    | return (← failWith "unconfirmed requeue")
  let .ok (sEditTomb, _) ← sendTestHttp appSt validJwt "PATCH" "/api/control/queue/q-r3c-tomb" "{\"content\":\"edit tomb\"}" nowSec
    | return (← failWith "edit tombstone")
  if sSilentClaim != 409 || sUnconfReq != 409 || sEditTomb != 409 then
    return (← failWith s!"crash_tombstone block violated: claim={sSilentClaim} unconf={sUnconfReq} edit={sEditTomb}")
  let .ok (sConfReq, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r3c-tomb/requeue" "{\"operator_confirmed\":true}" nowSec
    | return (← failWith "confirmed requeue")
  if sConfReq != 200 then return (← failWith s!"confirmed requeue expected 200, got {sConfReq}")

  -- 2. SM-05: Structured deferred batches unpacked uniformly across sources & HTML trailer stripped; malformed rejected
  let validBatchJson := "{\"messages\":[[\"550e8400-e29b-41d4-a716-446655440000\",\"msg one\"],[\"550e8400-e29b-41d4-a716-446655440001\",\"msg two\"]]}"
  let validB64 := OrbBin.PosixExt.base64Encode validBatchJson.toUTF8
  let trailerContent := s!"Primary goal\n<!-- sandboxed:messages:v1:{validB64} -->"
  let enqTrailerBody := s!"\{\"id\":\"q-r3c-batch\",\"mission_id\":\"m-r3c-local\",\"content\":{jsonEscape trailerContent},\"source\":\"hermes\"}"
  let .ok (sBatchOk, bBatchOk) ← sendTestHttp appSt validJwt "POST" "/api/control/queue" enqTrailerBody nowSec
    | return (← failWith "enqueue trailer batch")
  if sBatchOk != 201 || (bBatchOk.splitOn "sandboxed:messages:v1:").length != 1 || (bBatchOk.splitOn "\"content\":\"Primary goal\"").length != 2 then
    return (← failWith s!"SM-05 trailer not stripped on write: {sBatchOk} {bBatchOk}")
  let bCntRows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id='m-r3c-local' AND source='hermes';" #[]
  let bCnt := match bCntRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  if bCnt != 2 then return (← failWith s!"expected 2 unpacked rows in deferred_message_batches, got {bCnt}")

  -- Also test `deferred-unpack` on `missions.deferred_goal` with non-control source (`webhook`)
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET deferred_goal=?1 WHERE id='m-r3c-remote';" #[trailerContent]
  let .ok (sUnpack, bUnpack) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3c-remote/deferred-unpack" "{\"source\":\"webhook\"}" nowSec
    | return (← failWith "deferred-unpack")
  let remGoalRows ← execParamQuery store.missionsDb "SELECT deferred_goal FROM missions WHERE id='m-r3c-remote';" #[]
  let remGoal := match remGoalRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if sUnpack != 200 || (bUnpack.splitOn "\"unpacked\":2").length != 2 || remGoal != "Primary goal" then
    return (← failWith s!"deferred-unpack mismatch: {sUnpack} {bUnpack} goal={remGoal}")

  -- Malformed UUID / duplicate IDs / empty content MUST return 400
  let badUuidB64 := OrbBin.PosixExt.base64Encode "{\"messages\":[[\"not-a-uuid\",\"hi\"]]}".toUTF8
  let dupUuidB64 := OrbBin.PosixExt.base64Encode "{\"messages\":[[\"550e8400-e29b-41d4-a716-446655440000\",\"a\"],[\"550e8400-e29b-41d4-a716-446655440000\",\"b\"]]}".toUTF8
  for badB64 in #[badUuidB64, dupUuidB64, "%%%not_base64%%%"] do
    let badMsg := s!"Goal\n<!-- sandboxed:messages:v1:{badB64} -->"
    let .ok (sBad, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue"
      s!"\{\"id\":\"q-bad\",\"mission_id\":\"m-r3c-local\",\"content\":{jsonEscape badMsg}}" nowSec
      | return (← failWith "bad batch transport")
    if sBad != 400 then return (← failWith s!"expected 400 on malformed deferred trailer, got {sBad}")

  -- 3. SM-06: Unified local (`m-r3c-local`) + remote (`m-r3c-remote`) `waiting_rate_limit` park & resume
  let dueRl := nowSec + 120
  for mid in #["m-r3c-local", "m-r3c-remote"] do
    -- Past `not_before` rejected (409)
    let .ok (sPast, _) ← sendTestHttp appSt validJwt "POST" s!"/api/control/missions/{mid}/rate-limit/park"
      s!"\{\"not_before\":{nowSec - 5},\"resume_intent\":true}" nowSec | return (← failWith "past park")
    if sPast != 409 then return (← failWith s!"{mid} past not_before should 409, got {sPast}")
    -- Valid park -> `waiting_rate_limit`
    let .ok (sPark, bPark) ← sendTestHttp appSt validJwt "POST" s!"/api/control/missions/{mid}/rate-limit/park"
      s!"\{\"not_before\":{dueRl},\"resume_intent\":true}" nowSec | return (← failWith "valid park")
    if sPark != 200 || (bPark.splitOn "\"status\":\"waiting_rate_limit\"").length != 2 then
      return (← failWith s!"{mid} park failed: {sPark} {bPark}")
    -- Early resume before `dueRl` rejected (409)
    let .ok (sEarly, _) ← sendTestHttp appSt validJwt "POST" s!"/api/control/missions/{mid}/rate-limit/resume" "{}" (nowSec + 30)
      | return (← failWith "early resume")
    if sEarly != 409 then return (← failWith s!"{mid} early resume should 409, got {sEarly}")
    -- Resume at `dueRl` -> `active`
    let .ok (sRes, bRes) ← sendTestHttp appSt validJwt "POST" s!"/api/control/missions/{mid}/rate-limit/resume" "{}" dueRl
      | return (← failWith "due resume")
    if sRes != 200 || (bRes.splitOn "\"status\":\"active\"").length != 2 then
      return (← failWith s!"{mid} resume failed: {sRes} {bRes}")

  -- 4. SM-07: Dedicated `mission_continuations` via MCP `/automations` payload, cron separation, replace, race, Hosted Stop vs local interrupt
  let mcpWakeBody1 :=
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"check child status\"}," ++
    "\"trigger\":{\"type\":\"interval\",\"seconds\":180},\"stop_policy\":{\"type\":\"after_first_fire\"}," ++
    "\"variables\":{\"__wakeup_request_id\":\"req-w-1\",\"__wakeup_reason\":\"poll child\",\"__wakeup_source\":\"automation-manager\"}}"
  let .ok (sW1, bW1) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/automations" mcpWakeBody1 nowSec
    | return (← failWith "arm wakeup 1")
  let .ok (sW1Dup, bW1Dup) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/automations" mcpWakeBody1 nowSec
    | return (← failWith "idempotent wakeup 1")
  if sW1 != 201 || sW1Dup != 201 || bW1 != bW1Dup then
    return (← failWith s!"idempotent wakeup mismatch: {sW1}/{sW1Dup} {bW1} vs {bW1Dup}")

  -- User cron table `mission_automations` MUST remain empty for one-shot wakeups; posting a real cron strips `__wakeup_*`
  let .ok (sCronList0, bCronList0) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont/automations" "" nowSec
    | return (← failWith "list cron 0")
  if sCronList0 != 200 || bCronList0 != "[]" then
    return (← failWith s!"one-shot wakeup leaked into mission_automations: {bCronList0}")
  let cronWithLeak := "{\"id\":\"cron-clean-1\",\"cron_expr\":\"*/15 * * * *\",\"prompt\":\"periodic\",\"variables\":{\"env\":\"prod\",\"__wakeup_reason\":\"strip_me\"}}"
  let .ok (sCronAdd, bCronAdd) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/automations" cronWithLeak nowSec
    | return (← failWith "add cron")
  if sCronAdd != 201 || (bCronAdd.splitOn "__wakeup_").length != 1 || (bCronAdd.splitOn "\"env\":\"prod\"").length != 2 then
    return (← failWith s!"cron __wakeup_* variable sanitization failed: {sCronAdd} {bCronAdd}")

  -- Second time wakeup with new `request_id` replaces the existing armed time wakeup in place (`count` stays 1)
  let mcpWakeBody2 :=
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"updated prompt\"}," ++
    "\"trigger\":{\"type\":\"interval\",\"seconds\":300},\"stop_policy\":{\"type\":\"after_first_fire\"}," ++
    "\"variables\":{\"__wakeup_request_id\":\"req-w-2\",\"__wakeup_reason\":\"updated reason\",\"__wakeup_source\":\"automation-manager\"}}"
  let .ok (sW2, bW2) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/automations" mcpWakeBody2 nowSec
    | return (← failWith "replace wakeup 2")
  if sW2 != 201 then return (← failWith s!"replace wakeup expected 201, got {sW2}")
  let contId := match (OrbBin.Json.parse bW2).toOption.bind (·.fieldStr? "id") with | some cid => cid | none => ""
  if contId.isEmpty then return (← failWith s!"missing continuation id in {bW2}")

  -- Check `orb/src/continuations.ts` contract + SM-01 parity across `GET /missions`, `GET /missions/:id`, and `GET /missions/:id/health`
  let expectedIso300 := formatEpochIso8601Utc (nowSec + 300)
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET status='paused' WHERE id='m-r3d-cont';" #[]
  let .ok (sDet, bDet) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont" "" nowSec | return (← failWith "detail")
  let .ok (sHlth, bHlth) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont/health" "" nowSec | return (← failWith "health")
  let .ok (sList, bList) ← sendTestHttp appSt validJwt "GET" "/api/control/missions" "" nowSec | return (← failWith "list")
  if sDet != 200 || sHlth != 200 || sList != 200 ||
     (bDet.splitOn "\"health_verdict\":\"paused_wakeup\"").length != 2 ||
     (bHlth.splitOn "\"health_verdict\":\"paused_wakeup\"").length != 2 ||
     (bList.splitOn "\"health_verdict\":\"paused_wakeup\"").length != 2 ||
     (bDet.splitOn "\"state\":\"scheduled\"").length != 2 ||
     (bDet.splitOn s!"\"next_at\":\"{expectedIso300}\"").length != 2 ||
     (bList.splitOn s!"\"next_at\":\"{expectedIso300}\"").length != 2 ||
     (bDet.splitOn s!"\"next_at\":\"{nowSec + 300}\"").length != 1 ||
     (bDet.splitOn "\"reason\":\"updated reason\"").length != 2 then
    return (← failWith s!"SM-01/SM-07 projection mismatch:\ndetail={bDet}\nhealth={bHlth}")

  -- Between-wave coordinator parked in `awaiting_user` with `terminal_reason='awaiting_wakeup'` + armed continuation
  -- projects `health_verdict='paused_wakeup'` and preserves `terminal_reason` in BOTH detail and list;
  -- conversely, an `active` turn with a live `mission_runs` row projects `healthy` even while a wakeup is armed.
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET status='awaiting_user', terminal_reason='awaiting_wakeup', goal_mode=1 WHERE id='m-r3d-cont';" #[]
  let .ok (_, bWaitDet) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont" "" nowSec | return (← failWith "awaiting_wakeup detail")
  let .ok (_, bWaitHlth) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont/health" "" nowSec | return (← failWith "awaiting_wakeup health")
  let .ok (_, bWaitList) ← sendTestHttp appSt validJwt "GET" "/api/control/missions" "" nowSec | return (← failWith "awaiting_wakeup list")
  if (bWaitDet.splitOn "\"health_verdict\":\"paused_wakeup\"").length != 2 ||
     (bWaitHlth.splitOn "\"health_verdict\":\"paused_wakeup\"").length != 2 ||
     (bWaitList.splitOn "\"health_verdict\":\"paused_wakeup\"").length != 2 ||
     (bWaitDet.splitOn "\"terminal_reason\":\"awaiting_wakeup\"").length != 2 ||
     (bWaitList.splitOn "\"terminal_reason\":\"awaiting_wakeup\"").length != 2 ||
     (bWaitList.splitOn "\"goal_mode\":true").length != 2 then
    return (← failWith s!"awaiting_wakeup between-wave projection mismatch:\ndetail={bWaitDet}\nlist={bWaitList}")
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET status='active', terminal_reason='' WHERE id='m-r3d-cont';" #[]
  let _ ← execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO mission_runs(run_id,id,mission_id,generation,execution_state,updated_at) VALUES('run-live-w1','run-live-w1','m-r3d-cont',1,'running','2026-12-15T00:00:00Z');" #[]
  let .ok (_, bLiveHlth) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont/health" "" nowSec | return (← failWith "active+live+wakeup health")
  let _ ← execParamQuery store.missionsDb "DELETE FROM mission_runs WHERE mission_id='m-r3d-cont';" #[]
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET status='paused', goal_mode=0 WHERE id='m-r3d-cont';" #[]
  if (bLiveHlth.splitOn "\"health_verdict\":\"healthy\"").length != 2 then
    return (← failWith s!"active mission with live run + armed wakeup must be healthy, got: {bLiveHlth}")

  -- Local runner interrupt (`POST /interrupt`) MUST preserve armed continuation (`phase=1`)
  let .ok (sInt, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/interrupt" "{}" nowSec
    | return (← failWith "local interrupt")
  let .ok (_, bAfterInt) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont" "" nowSec
    | return (← failWith "detail after interrupt")
  if sInt != 200 || (bAfterInt.splitOn "\"state\":\"scheduled\"").length != 2 then
    return (← failWith s!"local interrupt wrongly revoked armed continuation: {bAfterInt}")

  -- Fire continuation (`action=resume` at due time) -> `queued`; then late `cancel` loses race -> 409!
  let .ok (sFire, _) ← sendTestHttp appSt validJwt "POST" s!"/api/control/automations/{contId}/action" "{\"action\":\"resume\"}" (nowSec + 301)
    | return (← failWith "fire continuation")
  let .ok (sCancelRace, _) ← sendTestHttp appSt validJwt "POST" s!"/api/control/automations/{contId}/action" "{\"action\":\"cancel\"}" (nowSec + 302)
    | return (← failWith "cancel race continuation")
  if sFire != 200 || sCancelRace != 409 then
    return (← failWith s!"continuation resume/cancel-race mismatch: fire={sFire} cancel={sCancelRace}")

  -- Arm a durable-job wakeup (`schedule_job_wakeup` shape), then Hosted Stop (`POST /stop`) bumps `run_generation` and revokes continuations + waiting queue!
  let jobWakeBody :=
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"on job done\"}," ++
    "\"trigger\":{\"type\":\"durable_job_terminal\",\"job_id\":\"550e8400-e29b-41d4-a716-446655440099\"}," ++
    "\"stop_policy\":{\"type\":\"after_first_fire\"}," ++
    "\"variables\":{\"__wakeup_request_id\":\"req-job-1\",\"__wakeup_reason\":\"await build\",\"__wakeup_source\":\"durable-job-terminal\"}}"
  let .ok (sJW, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/automations" jobWakeBody nowSec
    | return (← failWith "arm job wakeup")
  let .ok (sStop, bStop) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/stop" "{}" nowSec
    | return (← failWith "hosted stop")
  let .ok (sStaleArm, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-cont/automations"
    "{\"run_generation\":1,\"command_source\":{\"type\":\"inline\",\"content\":\"stale\"},\"trigger\":{\"type\":\"interval\",\"seconds\":60},\"stop_policy\":{\"type\":\"after_first_fire\"},\"variables\":{\"__wakeup_request_id\":\"req-stale-1\"}}" nowSec
    | return (← failWith "stale arm")
  if sJW != 201 || sStop != 200 || (bStop.splitOn "\"run_generation\":2").length != 2 || sStaleArm != 409 then
    return (← failWith s!"Hosted Stop / stale generation fence failed: jw={sJW} stop={sStop} ({bStop}) staleArm={sStaleArm}")

  -- 5. SM-10: `beginMissionRun` reads typed `missions.placement_kind` (ignoring adversarial `tags`) and retires stale armed continuations on generation advance
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET run_generation=0,tags='[\"remote\",\"invalid-tag\"]' WHERE id='m-r3d-place';" #[]
  let .ok (sRun1, bRun1) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-place/runs/begin" "{\"run_id\":\"run-p-1\",\"owner_epoch\":1}" nowSec
    | return (← failWith "begin run 1")
  if sRun1 != 201 || (bRun1.splitOn "\"placement_kind\":\"client\"").length != 2 || (bRun1.splitOn "\"generation\":1").length != 2 then
    return (← failWith s!"SM-10 typed placement_kind mismatch: {sRun1} {bRun1}")
  -- Second `begin` while `run-p-1` is non-terminal MUST reject with 409
  let .ok (sRunDup, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3d-place/runs/begin" "{\"run_id\":\"run-p-2\",\"owner_epoch\":1}" nowSec
    | return (← failWith "begin dup run")
  if sRunDup != 409 then return (← failWith s!"concurrent non-terminal beginMissionRun expected 409, got {sRunDup}")

  -- 6. SM-09: Durable supervision counters + shared reconcile (`POST /api/control/missions/reconcile`)
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET status='waiting_background',node_boot_epoch=0 WHERE id='m-r3d-place';" #[]
  let _ ← execParamQuery store.missionsDb
    "UPDATE mission_runs SET execution_state='terminal' WHERE mission_id='m-r3d-place';" #[]
  let .ok (sRec, bRec) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/reconcile" "{}" nowSec
    | return (← failWith "shared reconcile")
  let .ok (sSup, bSup) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-place/supervision" "" nowSec
    | return (← failWith "get supervision")
  if sRec != 200 || sSup != 200 || (bSup.splitOn "\"bg_wait_arms\":1").length != 2 then
    return (← failWith s!"SM-09 shared reconcile / bg_wait_arms mismatch: rec={bRec} sup={bSup}")

  -- Round-2 BLOCK regressions (lifecycle CAS, trailer strip, durable background wait, rate-limit status).
  let .ok () ← upsertMission store {
    id := "m-r2-term", title := "Terminal Stop Fence", status := "completed",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    updatedAt := "t-r2", totalCostCents := 0
  } | return (← failWith "seed m-r2-term")
  let .ok (sStopTerm, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r2-term/stop" "{}" nowSec
    | return (← failWith "stop terminal")
  let .ok (sIntTerm, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r2-term/interrupt" "{}" nowSec
    | return (← failWith "interrupt terminal")
  let .ok (sStopMiss, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r2-missing/stop" "{}" nowSec
    | return (← failWith "stop missing")
  let .ok (sIntMiss, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r2-missing/interrupt" "{}" nowSec
    | return (← failWith "interrupt missing")
  if sStopTerm != 409 || sIntTerm != 409 || sStopMiss != 404 || sIntMiss != 404 then
    return (← failWith s!"BLOCK1 stop/interrupt codes: stopT={sStopTerm} intT={sIntTerm} stopM={sStopMiss} intM={sIntMiss}")
  let .ok () ← upsertMission store {
    id := "m-r2-run", title := "Terminal Begin Fence", status := "failed",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    updatedAt := "t-r2b", totalCostCents := 0, placementKind := "managed"
  } | return (← failWith "seed m-r2-run")
  let .ok (sBeginTerm, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r2-run/runs/begin" "{\"run_id\":\"run-term\",\"owner_epoch\":1}" nowSec
    | return (← failWith "begin terminal")
  if sBeginTerm != 409 then
    return (← failWith s!"BLOCK1 beginMissionRun on failed expected 409, got {sBeginTerm}")

  let trailB64 := OrbBin.PosixExt.base64Encode "{\"messages\":[[\"550e8400-e29b-41d4-a716-4466554400aa\",\"follow one\"]]}".toUTF8
  let trailBody := s!"Visible goal\n<!-- sandboxed:messages:v1:{trailB64} -->"
  let .ok (sTrail, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue"
    s!"\{\"id\":\"q-r2-trail\",\"mission_id\":\"m-r2-run\",\"content\":{jsonEscape trailBody}}" nowSec
    | return (← failWith "enqueue trailer")
  let trailRows ← execParamQuery store.missionsDb
    "SELECT payload FROM remote_message_queue WHERE message_id='q-r2-trail';" #[]
  let trailPayload := match trailRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let batchRows ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id='m-r2-run' AND message_id='550e8400-e29b-41d4-a716-4466554400aa';" #[]
  let batchN := match batchRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  if sTrail != 201 || (trailPayload.splitOn "sandboxed:messages").length != 1 || batchN != 1 then
    return (← failWith s!"BLOCK3 trailer persisted: status={sTrail} payload={trailPayload} batchN={batchN}")
  let .ok (sEditTrail, _) ← sendTestHttp appSt validJwt "PATCH" "/api/control/queue/q-r2-trail"
    s!"\{\"content\":{jsonEscape trailBody}}" nowSec | return (← failWith "edit trailer")
  if sEditTrail != 400 then
    return (← failWith s!"BLOCK2 edit trailer expected 400, got {sEditTrail}")
  let .ok (sEditClaim, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue/q-r2-trail/step"
    "{\"op\":0,\"run_generation\":1}" nowSec | return (← failWith "claim trail row")
  let .ok (sEditAfterClaim, _) ← sendTestHttp appSt validJwt "PATCH" "/api/control/queue/q-r2-trail"
    "{\"content\":\"too late\"}" nowSec | return (← failWith "edit claimed")
  if sEditClaim != 200 || sEditAfterClaim != 409 then
    return (← failWith s!"BLOCK2 claimed edit codes: claim={sEditClaim} edit={sEditAfterClaim}")

  let .ok () ← upsertMission store {
    id := "m-r2-bg", title := "Durable Background", status := "waiting_background",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    updatedAt := "t-r2c", totalCostCents := 0
  } | return (← failWith "seed m-r2-bg")
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET node_boot_epoch=0 WHERE id='m-r2-bg';" #[]
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,created_at,updated_at) " ++
     "VALUES('cont-r2-bg','m-r2-bg',1,1,1,'time','durable','stay','req-r2-bg','t','t');") #[]
  let .ok (sKeepBg, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/reconcile" "{}" nowSec
    | return (← failWith "reconcile durable bg")
  let bgKeepRows ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id='m-r2-bg';" #[]
  let bgKept := match bgKeepRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if sKeepBg != 200 || bgKept != "waiting_background" then
    return (← failWith s!"BLOCK4 durable waiting_background flipped to {bgKept}")

  let .ok (sRlArm, bRlArm) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r2-bg/remote-wait"
    "{\"node_id\":\"ashur\",\"failed_job_id\":\"job-rl-1\",\"scheduled_origin_job_id\":\"job-rl-1\",\"terminal_reason\":\"usage_limit_wait\",\"deadline_epoch\":1}" nowSec
    | return (← failWith "remote wait rate limit")
  let rlRows ← execParamQuery store.missionsDb "SELECT status,COALESCE(resume_intent,0) FROM missions WHERE id='m-r2-bg';" #[]
  let rlStatus := match rlRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let rlIntent := match rlRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if sRlArm != 200 || (bRlArm.splitOn "\"ok\":true").length != 2 || rlStatus != "waiting_rate_limit" || rlIntent != "1" then
    return (← failWith s!"BLOCK5 remote wait parked {rlStatus}/{rlIntent}: {sRlArm} {bRlArm}")
  let .ok rbReject ← restoreMissionStatus store "m-r2-bg" "interrupted" "usage_limit_wait" "t-rb3"
    | return (← failWith "rollback collision")
  if rbReject then
    return (← failWith "BLOCK5 waiting_rate_limit collided with interrupted rollback")

  -- SM-01: `GET /api/control/missions`, `GET /api/control/missions/:id`, and `GET /api/control/missions/:id/health`
  -- all include `mission_terminal_evidence` / `terminal_evidence` when present
  let .ok () ← upsertTerminalEvidence store {
    missionId := "m-r3d-cont"
    terminalReason := "completed_verified"
    summary := "r3d verified"
    artifactRef := "sha256:r3de0001"
    verified := true
    recordedAt := "2026-11-07T00:10:00Z"
  } | return (← failWith "upsertTerminalEvidence m-r3d-cont")
  let .ok (sEvList, bEvList) ← sendTestHttp appSt validJwt "GET" "/api/control/missions" "" nowSec
    | return (← failWith "list terminal evidence")
  let .ok (sEvGet, bEvGet) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont" "" nowSec
    | return (← failWith "get terminal evidence")
  let .ok (sEvHealth, bEvHealth) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3d-cont/health" "" nowSec
    | return (← failWith "health terminal evidence")
  if sEvList != 200 || sEvGet != 200 || sEvHealth != 200 ||
     (bEvList.splitOn "\"artifact_ref\":\"sha256:r3de0001\"").length != 2 ||
     (bEvGet.splitOn "\"artifact_ref\":\"sha256:r3de0001\"").length != 2 ||
     (bEvHealth.splitOn "\"artifact_ref\":\"sha256:r3de0001\"").length != 2 ||
     (bEvGet.splitOn "\"verified\":true").length != 2 then
    return (← failWith s!"SM-01 list/get/health terminal_evidence mismatch: get={bEvGet} health={bEvHealth}")

  return 0

def runR3cdRound3BlockerTests
    (store : CoreStore) (appSt : CoreAppState) (validJwt fixtureAdminId : String) (nowSec : UInt64) : IO UInt32 := do
  let failWith (msg : String) : IO UInt32 := do
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: {msg}"
    return 1

  -- Round-3 Blocker Regressions (`d0af28d5`, `SM-04..SM-11`):
  -- R3-BLOCK-1 (`SM-07` ISO-8601 `next_at` + `__wakeup_due_at` + job `next_at: null`):
  let iso2030 := "2030-10-30T13:30:00Z"
  let ep2030 := parseIso8601EpochU64? iso2030
  let ep2030Offset := parseIso8601EpochU64? "2030-10-30T15:30:00.250+02:00"
  if ep2030 != some 1919597400 || ep2030Offset != some 1919597400 || formatEpochIso8601Utc 1919597400 != iso2030 ||
     formatEpochIso8601Utc 0 != "1970-01-01T00:00:00Z" || (parseIso8601EpochU64? "1919597400").isSome then
    return (← failWith s!"R3-BLOCK-1 ISO-8601 codec roundtrip failed: ep={repr ep2030} off={repr ep2030Offset}")
  let .ok () ← upsertMission store {
    id := "m-r3b-iso", title := "ISO Wakeup Contract", status := "awaiting_user",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "managed", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r3b-iso")
  let wakeIsoBody :=
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"check build\"}," ++
    "\"trigger\":{\"type\":\"interval\",\"seconds\":60},\"stop_policy\":{\"type\":\"after_first_fire\"}," ++
    "\"variables\":{\"__wakeup_request_id\":\"req-iso-2030\",\"__wakeup_reason\":\"Check the build\"," ++
    "\"__wakeup_source\":\"orb-local\",\"__wakeup_due_at\":\"2030-10-30T13:30:00+00:00\",\"__wakeup_run_generation\":\"1\"}}"
  let .ok (sWiso, bWiso) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-iso/automations" wakeIsoBody nowSec
    | return (← failWith "arm iso wakeup")
  let wakeJobNullBody :=
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"after job\"}," ++
    "\"trigger\":{\"type\":\"durable_job_terminal\",\"job_id\":\"550e8400-e29b-41d4-a716-446655440077\"}," ++
    "\"stop_policy\":{\"type\":\"after_first_fire\"}," ++
    "\"variables\":{\"__wakeup_request_id\":\"req-job-null\",\"__wakeup_reason\":\"Wait job\",\"__wakeup_source\":\"durable-job-terminal\"}}"
  let .ok (sWjobN, bWjobN) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-iso/automations" wakeJobNullBody nowSec
    | return (← failWith "arm job null wakeup")
  let .ok (sDetIso, bDetIso) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r3b-iso" "" nowSec
    | return (← failWith "detail m-r3b-iso")
  let .ok (sListIso, bListIso) ← sendTestHttp appSt validJwt "GET" "/api/control/missions" "" nowSec
    | return (← failWith "list m-r3b-iso")
  let isoTsRows ← execParamQuery store.missionsDb
    "SELECT created_at,updated_at FROM mission_continuations WHERE mission_id='m-r3b-iso' AND request_id='req-iso-2030';" #[]
  let cAtIso := match isoTsRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let uAtIso := match isoTsRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if sWiso != 201 || sWjobN != 201 || sDetIso != 200 || sListIso != 200 ||
     (bWiso.splitOn "\"next_at\":\"2030-10-30T13:30:00Z\"").length != 2 ||
     (bWjobN.splitOn "\"next_at\":null").length != 2 ||
     (bDetIso.splitOn "\"next_at\":\"2030-10-30T13:30:00Z\"").length != 2 ||
     (bListIso.splitOn "\"next_at\":\"2030-10-30T13:30:00Z\"").length != 2 ||
     (bDetIso.splitOn "\"next_at\":null").length != 2 ||
     (bDetIso.splitOn "\"next_at\":\"1919597400\"").length != 1 ||
     (parseIso8601EpochU64? cAtIso).isNone || (parseIso8601EpochU64? uAtIso).isNone then
    return (← failWith s!"R3-BLOCK-1 ISO next_at / job null / wakeup_due_at failed:\nwiso={bWiso}\nwjob={bWjobN}\ndet={bDetIso}\ncAt={cAtIso}")

  -- Verify `__wakeup_run_generation` variable fence rejects stale generation (`99 != 1`) with 409
  let wakeStaleVarBody :=
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"stale var gen\"}," ++
    "\"trigger\":{\"type\":\"interval\",\"seconds\":60},\"stop_policy\":{\"type\":\"after_first_fire\"}," ++
    "\"variables\":{\"__wakeup_request_id\":\"req-stale-var\",\"__wakeup_run_generation\":\"99\"}}"
  let .ok (sWstaleVar, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-iso/automations" wakeStaleVarBody nowSec
    | return (← failWith "stale __wakeup_run_generation")
  if sWstaleVar != 409 then
    return (← failWith s!"R3-BLOCK-1 stale __wakeup_run_generation expected 409, got {sWstaleVar}")

  -- R3-BLOCK-2 (`POST /api/control/missions/:id/continuations/cancel` MUST revoke undelivered `effect_outbox`, `remote_message_queue`, and `queue_item_receipts`):
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO effect_outbox(effect_id,mission_id,state_revision,intent_kind,payload_json,phase,delivered,attempt_epoch,created_at,updated_at) " ++
     "VALUES('eff-cancel-plan','m-r3b-iso',1,'wakeup_dispatch','{}',0,0,1,'t0','t0')," ++
     "('eff-cancel-claim','m-r3b-iso',1,'wakeup_dispatch','{}',1,0,1,'t0','t0')," ++
     "('eff-cancel-deliv','m-r3b-iso',1,'wakeup_dispatch','{}',2,1,1,'t0','t0');") #[]
  let .ok (sEnqCancel, _) ← sendTestHttp appSt validJwt "POST" "/api/control/queue"
    "{\"id\":\"q-cancel-outbox\",\"mission_id\":\"m-r3b-iso\",\"content\":\"scheduled follow-up\",\"source\":\"durable_schedule\"}" nowSec
    | return (← failWith "enqueue q-cancel-outbox")
  let .ok (sCancelCont, bCancelCont) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-iso/continuations/cancel" "{}" nowSec
    | return (← failWith "POST continuations/cancel")
  let outboxCancelRows ← execParamQuery store.missionsDb
    "SELECT effect_id,phase,delivered FROM effect_outbox WHERE mission_id='m-r3b-iso' ORDER BY effect_id ASC;" #[]
  let qCancelRows ← execParamQuery store.missionsDb
    "SELECT state,phase FROM remote_message_queue WHERE message_id='q-cancel-outbox';" #[]
  let qrCancelRows ← execParamQuery store.missionsDb
    "SELECT phase FROM queue_item_receipts WHERE message_id='q-cancel-outbox';" #[]
  let effClaimPh := match outboxCancelRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let effDelivPh := match outboxCancelRows with | .ok rs => (rs[2]?.bind (·[1]?)).getD "" | .error _ => ""
  let effDelivFl := match outboxCancelRows with | .ok rs => (rs[2]?.bind (·[2]?)).getD "" | .error _ => ""
  let effPlanPh  := match outboxCancelRows with | .ok rs => (rs[3]?.bind (·[1]?)).getD "" | .error _ => ""
  let qCancState := match qCancelRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let qCancPhase := match qCancelRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let qrCancPhase := match qrCancelRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if sEnqCancel != 201 || sCancelCont != 200 || (bCancelCont.splitOn "\"cancelled\":2").length != 2 ||
     effClaimPh != "5" || effPlanPh != "5" || effDelivPh != "2" || effDelivFl != "1" ||
     qCancState != "cancelled" || qCancPhase != "4" || qrCancPhase != "4" then
    return (← failWith s!"R3-BLOCK-2 continuations/cancel outbox revocation failed: body={bCancelCont} claimPh={effClaimPh} planPh={effPlanPh} deliv={effDelivPh}/{effDelivFl} q={qCancState}/{qCancPhase} qr={qrCancPhase}")

  -- R3-BLOCK-3 (`hostedStop` single atomic `BEGIN IMMEDIATE` transaction):
  -- Install a test SQLite `BEFORE UPDATE ON mission_continuations` trigger for `m-r3b-stop-tx` that raises `ABORT` on revocation;
  -- if `hostedStop` ran across multiple transactions, `missions.status='interrupted'` or `run_generation+1` would commit before revocation failed!
  let .ok () ← upsertMission store {
    id := "m-r3b-stop-tx", title := "Atomic Hosted Stop", status := "active",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "gpt-6.1-sol", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "managed", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r3b-stop-tx")
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,created_at,updated_at) " ++
     "VALUES('cont-stop-tx','m-r3b-stop-tx',1,1,?1,'time','atomic check','run','req-stop-tx','2026-11-07T00:00:00Z','2026-11-07T00:00:00Z');")
    #[s!"{nowSec + 600}"]
  let _ ← execParamQuery store.missionsDb
    "CREATE TEMP TRIGGER tr_abort_stop_tx BEFORE UPDATE ON mission_continuations WHEN OLD.mission_id='m-r3b-stop-tx' BEGIN SELECT RAISE(ABORT,'simulated_revoke_fault'); END;" #[]
  let stopTxAbort ← hostedStop store "m-r3b-stop-tx" (formatEpochIso8601Utc nowSec)
  let _ ← execParamQuery store.missionsDb "DROP TRIGGER IF EXISTS tr_abort_stop_tx;" #[]
  let postAbortRows ← execParamQuery store.missionsDb
    "SELECT status,COALESCE(run_generation,1),COALESCE(state_revision,1) FROM missions WHERE id='m-r3b-stop-tx';" #[]
  let postAbortContRows ← execParamQuery store.missionsDb
    "SELECT phase FROM mission_continuations WHERE id='cont-stop-tx';" #[]
  let paStatus := match postAbortRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let paGen    := match postAbortRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let paRev    := match postAbortRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let paContPh := match postAbortContRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if stopTxAbort.isOk || paStatus != "active" || paGen != "1" || paRev != "1" || paContPh != "1" then
    return (← failWith s!"R3-BLOCK-3 hostedStop was NOT atomic in a single transaction: res={repr stopTxAbort} status={paStatus} gen={paGen} rev={paRev} contPh={paContPh}")
  -- Now without the fault trigger, `hostedStop` commits interrupt + fence + continuation/outbox/run revocation atomically:
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO effect_outbox(effect_id,mission_id,state_revision,intent_kind,payload_json,phase,delivered,attempt_epoch,created_at,updated_at) VALUES('eff-stop-tx','m-r3b-stop-tx',1,'dispatch','{}',0,0,1,'t0','t0');" #[]
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at) VALUES('run-stop-live','m-r3b-stop-tx',1,'running','','','t0');" #[]
  let .ok stopNextGen ← hostedStop store "m-r3b-stop-tx" (formatEpochIso8601Utc nowSec)
    | return (← failWith "hostedStop clean after trigger drop")
  let cleanStopRows ← execParamQuery store.missionsDb
    "SELECT status,run_generation,(SELECT phase FROM mission_continuations WHERE id='cont-stop-tx'),(SELECT phase FROM effect_outbox WHERE effect_id='eff-stop-tx'),(SELECT execution_state FROM mission_runs WHERE id='run-stop-live'),(SELECT terminal_reason FROM mission_runs WHERE id='run-stop-live'),(SELECT COUNT(*) FROM mission_runs WHERE mission_id='m-r3b-stop-tx' AND execution_state<>'terminal') FROM missions WHERE id='m-r3b-stop-tx';" #[]
  let csStatus := match cleanStopRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let csGen    := match cleanStopRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let csContPh := match cleanStopRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let csEffPh  := match cleanStopRows with | .ok rs => (rs[1]?.bind (·[3]?)).getD "" | .error _ => ""
  let csRunSt  := match cleanStopRows with | .ok rs => (rs[1]?.bind (·[4]?)).getD "" | .error _ => ""
  let csRunTr  := match cleanStopRows with | .ok rs => (rs[1]?.bind (·[5]?)).getD "" | .error _ => ""
  let csLiveCnt := match cleanStopRows with | .ok rs => ((rs[1]?.bind (·[6]?)).bind String.toNat?).getD 99 | .error _ => 99
  if stopNextGen != 2 || csStatus != "interrupted" || csGen != "2" || csContPh != "4" || csEffPh != "5" ||
     csRunSt != "terminal" || csRunTr != "hosted_stop" || csLiveCnt != 0 then
    return (← failWith s!"R3-BLOCK-3 hostedStop clean state mismatch: nextGen={stopNextGen} st={csStatus} gen={csGen} cont={csContPh} eff={csEffPh} run={csRunSt} tr={csRunTr} liveCnt={csLiveCnt}")
  -- Verify `isMissionIdleForCyberChange` (`PATCH /api/control/missions/:id/cyber`) sees zero live runs after `hostedStop`:
  let appStTmp := { appSt with cfg := { appSt.cfg with workingDir := store.rootDir } }
  let .ok (sCyberAfterStop, _) ← sendTestHttp appStTmp validJwt "PATCH" "/api/control/missions/m-r3b-stop-tx/cyber"
    "{\"mode\":\"daybreak\"}" nowSec
    | return (← failWith "PATCH cyber after hostedStop")
  if sCyberAfterStop != 200 then
    return (← failWith s!"BLOCK-1 PATCH /cyber rejected as non-idle after hostedStop: status={sCyberAfterStop}")

  -- R3-BLOCK-4 (`stepRemoteMissionReplay` fenced CAS status writes + `Orb.Lifecycle` superseded gate + no premature `run_generation` bump):
  let .ok () ← upsertMission store {
    id := "m-r3b-replay", title := "Fenced Remote Replay", status := "waiting_rate_limit",
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "remote", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r3b-replay")
  let .ok () ← armRemoteMissionWait store "m-r3b-replay" "ashur" "job-fenced-0" "job-fenced-0" 3 (nowSec + 600) "usage_limit_wait" (formatEpochIso8601Utc nowSec)
    | return (← failWith "arm m-r3b-replay")
  -- Transient dispatch failure (`dispatchOutcome = 1 -> action = 4`) MUST NOT advance `missions.run_generation` (`1 -> 1`), while bumping `state_revision`:
  let preRepRows ← execParamQuery store.missionsDb "SELECT run_generation,state_revision FROM missions WHERE id='m-r3b-replay';" #[]
  let preRepGen := match preRepRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  let preRepRev := match preRepRows with | .ok rs => ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0 | .error _ => 0
  let .ok repRetryRec ← stepRemoteMissionReplay store "m-r3b-replay" "ashur" "job-fenced-1" true 1 0 1 nowSec (formatEpochIso8601Utc nowSec)
    | return (← failWith "stepRemoteMissionReplay retry")
  let midRepRows ← execParamQuery store.missionsDb "SELECT run_generation,state_revision,status FROM missions WHERE id='m-r3b-replay';" #[]
  let midRepGen := match midRepRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  let midRepRev := match midRepRows with | .ok rs => ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0 | .error _ => 0
  let midRepSt  := match midRepRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  if repRetryRec.action != 4 || midRepGen != preRepGen || midRepRev ≤ preRepRev || midRepSt != "waiting_rate_limit" then
    return (← failWith s!"R3-BLOCK-4 retry bumped run_generation prematurely or skipped state_revision: preGen={preRepGen} midGen={midRepGen} preRev={preRepRev} midRev={midRepRev} st={midRepSt}")
  -- Successful dispatch (`dispatchOutcome = 0 -> action = 3`) before deadline (`nowSec + 120 <= nowSec + 600`) advances `run_generation` by 1 (`1 -> 2`):
  let .ok repOkRec ← stepRemoteMissionReplay store "m-r3b-replay" "ashur" "job-fenced-2" true 0 1 1 (nowSec + 120) (formatEpochIso8601Utc (nowSec + 120))
    | return (← failWith "stepRemoteMissionReplay ok")
  let okRepRows ← execParamQuery store.missionsDb "SELECT run_generation,status FROM missions WHERE id='m-r3b-replay';" #[]
  let okRepGen := match okRepRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  let okRepSt  := match okRepRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if repOkRec.action != 3 || okRepGen != preRepGen + 1 || okRepSt != "active" then
    return (← failWith s!"R3-BLOCK-4 mark_replayed generation/status mismatch: gen={okRepGen} expected={preRepGen + 1} st={okRepSt}")
  -- Past-deadline terminal failure (`nowSec + 601 > nowSec + 600 -> action = 2`, `status = 'failed'`) ALSO keeps `run_generation` unadvanced (`1 -> 1`):
  let .ok () ← upsertMission store {
    id := "m-r3b-replay-exp", title := "Deadline Expired Replay", status := "waiting_rate_limit",
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "remote", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r3b-replay-exp")
  let .ok () ← armRemoteMissionWait store "m-r3b-replay-exp" "ashur" "job-exp-0" "job-exp-0" 3 (nowSec + 600) "usage_limit_wait" (formatEpochIso8601Utc nowSec)
    | return (← failWith "arm m-r3b-replay-exp")
  let .ok repExpRec ← stepRemoteMissionReplay store "m-r3b-replay-exp" "ashur" "job-exp-1" true 0 1 1 (nowSec + 601) (formatEpochIso8601Utc (nowSec + 601))
    | return (← failWith "stepRemoteMissionReplay expired")
  let expRepRows ← execParamQuery store.missionsDb "SELECT run_generation,status FROM missions WHERE id='m-r3b-replay-exp';" #[]
  let expRepGen := match expRepRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
  let expRepSt  := match expRepRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if repExpRec.action != 2 || expRepGen != 1 || expRepSt != "failed" then
    return (← failWith s!"R3-BLOCK-4 fail_deadline bumped run_generation or wrong status: action={repExpRec.action} gen={expRepGen} st={expRepSt}")
  -- Superseded mission (`superseded_by_mission_id != ''`) MUST be rejected by `Orb.Lifecycle` (`remote_replay_lifecycle_rejected`, HTTP 409) without mutating status!
  let .ok () ← upsertMission store {
    id := "m-r3b-replay-sup", title := "Superseded Replay Fence", status := "waiting_rate_limit",
    ownerUserId := fixtureAdminId,
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "remote", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r3b-replay-sup")
  let .ok () ← armRemoteMissionWait store "m-r3b-replay-sup" "ashur" "job-sup-0" "job-sup-0" 3 0 "usage_limit_wait" (formatEpochIso8601Utc nowSec)
    | return (← failWith "arm m-r3b-replay-sup")
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET superseded_by_mission_id='m-successor-99' WHERE id='m-r3b-replay-sup';" #[]
  let .ok (sRepSup, bRepSup) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-replay-sup/remote-replay"
    "{\"node_id\":\"ashur\",\"candidate_job_id\":\"job-sup-1\",\"scheduled_origin\":true,\"dispatch_outcome\":0}" nowSec
    | return (← failWith "POST remote-replay superseded")
  let supRepStRows ← execParamQuery store.missionsDb "SELECT status,run_generation FROM missions WHERE id='m-r3b-replay-sup';" #[]
  let supRepSt := match supRepStRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let supRepGen := match supRepStRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if sRepSup != 409 || (bRepSup.splitOn "remote_replay_lifecycle_rejected").length != 2 || supRepSt != "waiting_rate_limit" || supRepGen != "1" then
    return (← failWith s!"R3-BLOCK-4 superseded remote-replay not fenced by Orb.Lifecycle: code={sRepSup} body={bRepSup} st={supRepSt} gen={supRepGen}")

  -- R3-BLOCK-5 (`beginMissionRun` passes honest lifecycle phase — rejects `active` and `pending` even with zero rows in `mission_runs`,
  -- and rejects a second live `active` run via `verifyRunLifecycleAdmit` when `mission_runs` has a live row):
  for (midAct, badStatus) in #[("m-r3b-honest-act", "active"), ("m-r3b-honest-pend", "pending")] do
    let .ok () ← upsertMission store {
      id := midAct, title := s!"Honest Phase {badStatus}", status := badStatus,
      ownerUserId := fixtureAdminId,
      backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
      placementKind := "managed", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
    } | return (← failWith s!"seed {midAct}")
    let .ok (sHonestRej, bHonestRej) ← sendTestHttp appSt validJwt "POST" s!"/api/control/missions/{midAct}/runs/begin"
      "{\"run_id\":\"run-should-reject\",\"owner_epoch\":1}" nowSec
      | return (← failWith s!"POST runs/begin {midAct}")
    let runCntRows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM mission_runs WHERE mission_id=?1;" #[midAct]
    let runCnt := match runCntRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 99 | .error _ => 99
    if sHonestRej != 409 || (bHonestRej.splitOn s!"begin_run_mission_rejected:{badStatus}").length != 2 || runCnt != 0 then
      return (← failWith s!"R3-BLOCK-5 beginMissionRun allowed second live {badStatus} run: status={sHonestRej} body={bHonestRej} runCnt={runCnt}")

  -- Also verify `verifyRunLifecycleAdmit` (`begin_run_rejected`) blocks a second live run even if `missions.status` is `awaiting_user`:
  let .ok () ← upsertMission store {
    id := "m-r3b-honest-live", title := "Honest Live Run Row", status := "awaiting_user",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "managed", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r3b-honest-live")
  let .ok (sLive1, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-honest-live/runs/begin"
    "{\"run_id\":\"run-live-1\",\"owner_epoch\":1}" nowSec
    | return (← failWith "begin run-live-1")
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET status='awaiting_user' WHERE id='m-r3b-honest-live';" #[]
  let .ok (sLive2, bLive2) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r3b-honest-live/runs/begin"
    "{\"run_id\":\"run-live-2\",\"owner_epoch\":1}" nowSec
    | return (← failWith "begin run-live-2")
  if sLive1 != 201 || sLive2 != 409 || (bLive2.splitOn "begin_run_rejected").length != 2 then
    return (← failWith s!"R3-BLOCK-5 live mission_runs row was not rejected by verifyRunLifecycleAdmit: s1={sLive1} s2={sLive2} b2={bLive2}")

  -- R4-BLOCK-2 (`GET /api/control/missions/:id` returns full `Mission` fields + compatibility tags with no shadowed duplicate route):
  let .ok () ← upsertMission store {
    id := "m-r4b-detail", title := "Detail Contract Mission", status := "awaiting_user",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "gpt-6.1-sol", modelEffort := "xhigh",
    workingDirectory := store.rootDir, project := "orb", track := "r3cd-track", repo := "Th0rgal/orb#1617",
    authorityMode := "writer", placementKind := "managed", supersededById := "m-r4b-succ",
    orphanedAt := "2026-11-07T01:02:03Z", reservedDiskGib := 24, tagsJson := "",
    nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 137
  } | return (← failWith "seed m-r4b-detail")
  let .ok (sDet4, bDet4) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r4b-detail" "" nowSec
    | return (← failWith "GET /api/control/missions/m-r4b-detail")
  let .ok detJv := OrbBin.Json.parse bDet4
    | return (← failWith s!"parse GET m-r4b-detail failed: {bDet4}")
  if sDet4 != 200 ||
     detJv.fieldStr? "model_override" != some "gpt-6.1-sol" ||
     detJv.fieldStr? "model_effort" != some "xhigh" ||
     detJv.fieldStr? "project" != some "orb" ||
     detJv.fieldStr? "track" != some "r3cd-track" ||
     detJv.fieldStr? "github_pr" != some "Th0rgal/orb#1617" ||
     detJv.fieldStr? "working_directory" != some store.rootDir ||
     detJv.fieldNat? "total_cost_cents" != some 137 ||
     detJv.fieldStr? "superseded_by_mission_id" != some "m-r4b-succ" ||
     detJv.fieldStr? "orphaned_at" != some "2026-11-07T01:02:03Z" ||
     detJv.fieldNat? "reserved_disk_gib" != some 24 ||
     (bDet4.splitOn "\"pr-writer\"").length != 2 ||
     (bDet4.splitOn "\"placement:managed\"").length != 2 ||
     (bDet4.splitOn "\"superseded_by:m-r4b-succ\"").length != 2 ||
     (bDet4.splitOn "\"orphaned\"").length != 2 ||
     (bDet4.splitOn "\"disk-gib:24\"").length != 2 then
    return (← failWith s!"R4-BLOCK-2 missionDetailJson field/tag parity failed: status={sDet4} body={bDet4}")

  -- Core can hold a running lease while the node waits for a slot. The open
  -- bundle, detail refresh and sidebar refresh must agree on this generation.
  let queuedMid := "m-node-slot"
  let .ok () ← upsertMission store {
    id := queuedMid, title := "Node slot", status := "active", ownerUserId := fixtureAdminId,
    backend := "pi", modelOverride := "", workingDirectory := store.rootDir, updatedAt := formatEpochIso8601Utc nowSec
  }
    | return (← failWith "seed queued mission")
  for stmt in #[
    "UPDATE missions SET run_generation=3,placement_job_id='slot-old' WHERE id=?1;",
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES('slot-old',?1,'ashur','succeeded'),('slot-new',?1,'uruk','queued');",
    "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('slot-r2',?1,2,'terminal','slot-old'),('slot-r3',?1,3,'running','slot-new');"
  ] do
    let .ok _ ← execParamQuery store.missionsDb stmt #[queuedMid] | return (← failWith "seed slot receipts")
  for generation in #[3,4] do
    if generation == 4 then
      let .ok _ ← execParamQuery store.missionsDb "UPDATE missions SET run_generation=4 WHERE id=?1;" #[queuedMid]
        | return (← failWith "advance slot generation")
    for path in #["/api/control/missions/m-node-slot/open", "/api/control/missions/m-node-slot?include_history=false", "/api/control/missions?limit=1000"] do
      let .ok (200, body) ← sendTestHttp appSt validJwt "GET" path "" nowSec | return (← failWith s!"GET {path}")
      let .ok j := OrbBin.Json.parse body | return (← failWith "slot projection json")
      let row := match j with
        | .arr rows => (rows.find? (fun (row : OrbBin.Json.JVal) => row.fieldStr? "id" == some queuedMid)).getD .null
        | _ => (j.field? "mission").getD j
      let job := row.fieldOrNull "remote_job"
      if row.fieldNat? "run_generation" != some generation ||
         (generation == 3 && (job.fieldStr? "node_state" != some "queued" || job.fieldStr? "job_id" != some "slot-new" ||
          job.fieldStr? "node_id" != some "uruk" || job.fieldStr? "phase" != some "observed" || job.fieldStr? "lease_state" != some "running")) ||
         (generation == 4 && !job.isNull) then
        return (← failWith s!"invalid generation {generation} slot projection from {path}")
  -- R4-BLOCK-3 (`registerContinuation` multi-row time-wakeup replacement revokes extra armed rows so at most 1 armed time row remains):
  let .ok () ← upsertMission store {
    id := "m-r4b-multi-time", title := "Multi Time Wakeup Replace", status := "awaiting_user",
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "local", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r4b-multi-time")
  let isoSeed := formatEpochIso8601Utc nowSec
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "VALUES('cont-mt-1','m-r4b-multi-time',1,1,?1,'time','legacy-1','old-1','req-mt-1','','mcp','','once',1,?2,?2)," ++
     "('cont-mt-2','m-r4b-multi-time',1,1,?3,'time','legacy-2','old-2','req-mt-2','','mcp','','once',1,?2,?2)," ++
     "('cont-mt-3','m-r4b-multi-time',1,1,?4,'time','legacy-3','old-3','req-mt-3','','mcp','','once',1,?2,?2);")
    #[s!"{nowSec + 120}", isoSeed, s!"{nowSec + 240}", s!"{nowSec + 360}"]
  let .ok repContId ← registerContinuation store {
    id := "cont-mt-new", missionId := "m-r4b-multi-time", requestId := "req-mt-replace",
    prompt := "replaced-prompt", reason := "replaced-reason", source := "mcp",
    triggerKind := "time", dueEpoch := nowSec + 500
  } nowSec isoSeed
    | return (← failWith "registerContinuation multi-row time replace")
  let mtRows ← execParamQuery store.missionsDb
    "SELECT id,phase,prompt,due_epoch FROM mission_continuations WHERE mission_id='m-r4b-multi-time' ORDER BY id ASC;" #[]
  let mtArmedRows ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-r4b-multi-time' AND trigger_kind='time' AND phase=1;" #[]
  let mtArmedCnt := match mtArmedRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 99 | .error _ => 99
  let mtPh1 := match mtRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let mtPr1 := match mtRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let mtDu1 := match mtRows with | .ok rs => (rs[1]?.bind (·[3]?)).getD "" | .error _ => ""
  let mtPh2 := match mtRows with | .ok rs => (rs[2]?.bind (·[1]?)).getD "" | .error _ => ""
  let mtPh3 := match mtRows with | .ok rs => (rs[3]?.bind (·[1]?)).getD "" | .error _ => ""
   if repContId != "cont-mt-1" || mtArmedCnt != 1 || mtPh1 != "1" || mtPr1 != "replaced-prompt" ||
      mtDu1 != s!"{nowSec + 500}" || mtPh2 != "4" || mtPh3 != "4" then
     return (← failWith s!"R4-BLOCK-3 multi-row time wakeup replacement left extra armed rows: id={repContId} cnt={mtArmedCnt} ph1={mtPh1} pr1={mtPr1} du1={mtDu1} ph2={mtPh2} ph3={mtPh3}")

   return 0

def runR3cdReviewFixTests
    (store : CoreStore) (appSt : CoreAppState) (validJwt fixtureAdminId : String) (nowSec : UInt64) : IO UInt32 := do
  let failWith (msg : String) : IO UInt32 := do
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: {msg}"
    return 1

  let .ok () ← upsertMission store {
    id := "m-r5-fix", title := "Review Fixes", status := "awaiting_user",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    placementKind := "managed", nodeBootEpoch := store.bootEpoch, updatedAt := formatEpochIso8601Utc nowSec, totalCostCents := 0
  } | return (← failWith "seed m-r5-fix")
  let .ok _ ← enqueueStructuredFollowup store "core" "q-r5-edit" "m-r5-fix" "before edit" "desktop" (formatEpochIso8601Utc nowSec)
    | return (← failWith "enqueue q-r5-edit")
  let _ ← execParamQuery store.missionsDb
    "UPDATE remote_message_queue SET claimed_generation=9,claim_boot_epoch=4,delivered_seq=3 WHERE message_id='q-r5-edit';" #[]
  let hostEdit ← stepQueueItem store "core" "q-r5-edit" 6 "1" s!"{store.bootEpoch}" "0" (formatEpochIso8601Utc nowSec) 0 0 "after edit"
  let specEdit := Orb.Lifecycle.stepQueueSlice
    { phaseCode := 0, claimedGeneration := 9, claimBootEpoch := 4, deliveredSeq := 3, editRevision := 0 }
    { opCode := 6, deferredUnpacked := 1, durablyStarted := 1, uncertainTimeout := 0,
      operatorConfirmedNotDelivered := 0, contentNonEmpty := 1, runGeneration := 1,
      nodeBootEpoch := store.bootEpoch, deliverySeq := 0 }
  let editRows ← execParamQuery store.missionsDb
    "SELECT phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision FROM remote_message_queue WHERE message_id='q-r5-edit';" #[]
  let recRows ← execParamQuery store.missionsDb
    "SELECT phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content FROM queue_item_receipts WHERE message_id='q-r5-edit';" #[]
  let ePh := match editRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let eCg := match editRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let eBt := match editRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let eDs := match editRows with | .ok rs => (rs[1]?.bind (·[3]?)).getD "" | .error _ => ""
  let eRv := match editRows with | .ok rs => (rs[1]?.bind (·[4]?)).getD "" | .error _ => ""
  let rPh := match recRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let rCg := match recRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let rBt := match recRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let rDs := match recRows with | .ok rs => (rs[1]?.bind (·[3]?)).getD "" | .error _ => ""
  let rCt := match recRows with | .ok rs => (rs[1]?.bind (·[5]?)).getD "" | .error _ => ""
  let specCleared := specEdit.1.phaseCode == 0 && specEdit.1.claimedGeneration == 0 && specEdit.1.claimBootEpoch == 0 && specEdit.1.editRevision == 1
  let hostOk := match hostEdit with | .ok (.ok rec) => rec.phase == 0 && rec.content == "after edit" | _ => false
  if !hostOk || !specCleared || ePh != "0" || eCg != "0" || eBt != "0" || eDs != "3" || eRv != "1" ||
     rPh != "0" || rCg != "0" || rBt != "0" || rDs != "3" || rCt != "after edit" then
    return (← failWith s!"review edit claim fields: host={hostOk} spec={specCleared} q={ePh}/{eCg}/{eBt}/{eDs}/{eRv} rec={rPh}/{rCg}/{rBt}/{rDs}/{rCt}")
  let _ ← execParamQuery store.missionsDb
    "UPDATE remote_message_queue SET claimed_generation=5,claim_boot_epoch=2 WHERE message_id='q-r5-edit';" #[]
  let _ ← execParamQuery store.missionsDb
    "UPDATE queue_item_receipts SET claimed_generation=5,claim_boot_epoch=2 WHERE message_id='q-r5-edit';" #[]
  let .ok (sPatchEdit, _) ← sendTestHttp appSt validJwt "PATCH" "/api/control/queue/q-r5-edit"
    "{\"content\":\"patched edit\"}" nowSec | return (← failWith "PATCH q-r5-edit")
  let patchRows ← execParamQuery store.missionsDb
    "SELECT phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,(SELECT claimed_generation FROM queue_item_receipts WHERE message_id='q-r5-edit'),(SELECT claim_boot_epoch FROM queue_item_receipts WHERE message_id='q-r5-edit'),(SELECT edit_revision FROM queue_item_receipts WHERE message_id='q-r5-edit') FROM remote_message_queue WHERE message_id='q-r5-edit';" #[]
  let pCg := match patchRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let pBt := match patchRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let pRv := match patchRows with | .ok rs => (rs[1]?.bind (·[4]?)).getD "" | .error _ => ""
  let prCg := match patchRows with | .ok rs => (rs[1]?.bind (·[5]?)).getD "" | .error _ => ""
  let prBt := match patchRows with | .ok rs => (rs[1]?.bind (·[6]?)).getD "" | .error _ => ""
  let prRv := match patchRows with | .ok rs => (rs[1]?.bind (·[7]?)).getD "" | .error _ => ""
  if sPatchEdit != 200 || pCg != "0" || pBt != "0" || pRv != "2" || prCg != "0" || prBt != "0" || prRv != "2" then
    return (← failWith s!"review editRemoteMessage claim fields: st={sPatchEdit} q={pCg}/{pBt}/{pRv} rec={prCg}/{prBt}/{prRv}")

  let .ok _ ← enqueueStructuredFollowup store "core" "q-r5-deliv" "m-r5-fix" "keep me" "desktop" (formatEpochIso8601Utc nowSec)
    | return (← failWith "enqueue q-r5-deliv")
  let _ ← stepQueueItem store "core" "q-r5-deliv" 0 "1" s!"{store.bootEpoch}" "0" (formatEpochIso8601Utc nowSec)
  let _ ← stepQueueItem store "core" "q-r5-deliv" 1 "1" s!"{store.bootEpoch}" "11" (formatEpochIso8601Utc nowSec)
  let .ok _ ← enqueueStructuredFollowup store "core" "q-r5-wait" "m-r5-fix" "drop me" "desktop" (formatEpochIso8601Utc nowSec)
    | return (← failWith "enqueue q-r5-wait")
  let .ok _ ← revokeContinuations store "m-r5-fix" (formatEpochIso8601Utc nowSec) true
    | return (← failWith "revoke m-r5-fix")
  let keptRows ← execParamQuery store.missionsDb
    "SELECT state,phase FROM remote_message_queue WHERE message_id='q-r5-deliv';" #[]
  let dropRows ← execParamQuery store.missionsDb
    "SELECT state,phase,claimed_generation,claim_boot_epoch FROM remote_message_queue WHERE message_id='q-r5-wait';" #[]
  let dropRec ← execParamQuery store.missionsDb
    "SELECT phase,claimed_generation,claim_boot_epoch FROM queue_item_receipts WHERE message_id='q-r5-wait';" #[]
  let kSt := match keptRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let kPh := match keptRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let dSt := match dropRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let dPh := match dropRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let dCg := match dropRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  let dBt := match dropRows with | .ok rs => (rs[1]?.bind (·[3]?)).getD "" | .error _ => ""
  let drPh := match dropRec with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let drCg := match dropRec with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if kSt != "delivered" || kPh != "2" || dSt != "cancelled" || dPh != "4" || dCg != "0" || dBt != "0" ||
     drPh != "4" || drCg != "0" then
    return (← failWith s!"review revoke delivered fence: kept={kSt}/{kPh} drop={dSt}/{dPh}/{dCg}/{dBt} rec={drPh}/{drCg}")

  let _ ← execParamQuery store.missionsDb "UPDATE missions SET run_generation=2,status='awaiting_user' WHERE id='m-r5-fix';" #[]
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,created_at,updated_at) " ++
     "VALUES('cont-r5-stale','m-r5-fix',1,1,1,'time','stale','stay','req-r5-stale','t','t');") #[]
  let _ ← execParamQuery store.missionsDb
    "CREATE TEMP TRIGGER tr_r5_resume BEFORE UPDATE ON mission_continuations WHEN OLD.id='cont-r5-stale' AND NEW.phase=3 BEGIN SELECT RAISE(ABORT,'resume_cas_fault'); END;" #[]
  let resumeFault ← actOnContinuation store "cont-r5-stale" "resume" (formatEpochIso8601Utc nowSec) nowSec
  let _ ← execParamQuery store.missionsDb "DROP TRIGGER IF EXISTS tr_r5_resume;" #[]
  let stalePh ← execParamQuery store.missionsDb "SELECT phase FROM mission_continuations WHERE id='cont-r5-stale';" #[]
  let staleKept := match stalePh with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if resumeFault.isOk || staleKept != "1" then
    return (← failWith s!"review resume CAS: res={repr resumeFault} phase={staleKept}")
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,created_at,updated_at) " ++
     "VALUES('cont-r5-cas0','m-r5-fix',1,1,1,'time','cas0','stay','req-r5-cas0','t','t');") #[]
  let _ ← execParamQuery store.missionsDb
    "CREATE TEMP TRIGGER tr_r5_cas0 BEFORE UPDATE ON mission_continuations WHEN OLD.id='cont-r5-cas0' AND NEW.phase=3 BEGIN SELECT RAISE(IGNORE); END;" #[]
  let cas0Res ← actOnContinuation store "cont-r5-cas0" "resume" (formatEpochIso8601Utc nowSec) nowSec
  let _ ← execParamQuery store.missionsDb "DROP TRIGGER IF EXISTS tr_r5_cas0;" #[]
  if cas0Res.toOption.isSome then
    return (← failWith s!"review resume 0-changes CAS accepted: {repr cas0Res}")
  let resumeOk ← sendTestHttp appSt validJwt "POST" "/api/control/automations/cont-r5-stale/action"
    "{\"action\":\"resume\"}" nowSec
  let sResumeStale := match resumeOk with | .ok (stCode, _) => stCode | .error _ => 0
  let staleAfter ← execParamQuery store.missionsDb "SELECT phase,error FROM mission_continuations WHERE id='cont-r5-stale';" #[]
  let saPh := match staleAfter with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let saEr := match staleAfter with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if sResumeStale != 409 || saPh != "3" || saEr != "stale_run_generation" then
    return (← failWith s!"review resume supersede: st={sResumeStale} phase={saPh} err={saEr}")

  let _ ← execParamQuery store.missionsDb "UPDATE missions SET status='awaiting_user',run_generation=1 WHERE id='m-r5-fix';" #[]
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,created_at,updated_at) " ++
     "VALUES('cont-r5-begin','m-r5-fix',1,1,1,'time','begin','stay','req-r5-begin','t','t');") #[]
  let _ ← execParamQuery store.missionsDb
    "CREATE TEMP TRIGGER tr_r5_begin0 BEFORE UPDATE ON mission_continuations WHEN OLD.id='cont-r5-begin' AND NEW.phase=3 BEGIN SELECT RAISE(IGNORE); END;" #[]
  let beginCas0 ← beginMissionRun store "m-r5-fix" "run-r5-cas0" (formatEpochIso8601Utc nowSec) 1
  let _ ← execParamQuery store.missionsDb "DROP TRIGGER IF EXISTS tr_r5_begin0;" #[]
  let beginCas0Lost := match beginCas0 with | .error "begin_run_cas_lost" => true | _ => false
  if !beginCas0Lost then
    return (← failWith s!"review beginMissionRun 0-changes CAS expected begin_run_cas_lost, got {repr beginCas0}")
  let _ ← execParamQuery store.missionsDb
    "CREATE TEMP TRIGGER tr_r5_begin BEFORE UPDATE ON mission_continuations WHEN OLD.id='cont-r5-begin' AND NEW.phase=3 BEGIN SELECT RAISE(ABORT,'begin_cas_fault'); END;" #[]
  let beginFault ← beginMissionRun store "m-r5-fix" "run-r5-fault" (formatEpochIso8601Utc nowSec) 1
  let _ ← execParamQuery store.missionsDb "DROP TRIGGER IF EXISTS tr_r5_begin;" #[]
  let beginPh ← execParamQuery store.missionsDb
    "SELECT phase,(SELECT COUNT(*) FROM mission_runs WHERE id='run-r5-fault'),(SELECT status FROM missions WHERE id='m-r5-fix') FROM mission_continuations WHERE id='cont-r5-begin';" #[]
  let bPh := match beginPh with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let bRuns := match beginPh with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let bSt := match beginPh with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
  if beginFault.isOk || bPh != "1" || bRuns != "0" || bSt != "awaiting_user" then
    return (← failWith s!"review beginMissionRun CAS: res={repr beginFault} phase={bPh} runs={bRuns} status={bSt}")
  let .ok beginOk ← beginMissionRun store "m-r5-fix" "run-r5-ok" (formatEpochIso8601Utc nowSec) 1
    | return (← failWith "beginMissionRun after trigger drop")
  let beginAfter ← execParamQuery store.missionsDb "SELECT phase FROM mission_continuations WHERE id='cont-r5-begin';" #[]
  let baPh := match beginAfter with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if beginOk.generation != 2 || baPh != "3" then
    return (← failWith s!"review beginMissionRun supersede: gen={beginOk.generation} phase={baPh}")
  -- Superseded (`phase=3`) and prior-generation fired (`phase=2, run_generation < missions.run_generation`) rows
  -- MUST NOT leak into `GET /missions/:id` or `GET /missions` `continuation.items` as `"error"` / `"queued"`!
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,created_at,updated_at) " ++
     "VALUES('cont-r5-old-fired','m-r5-fix',1,2,1,'time','old-fired','stay','req-r5-old-fired','t','t');") #[]
  let .ok (sSupDet, bSupDet) ← sendTestHttp appSt validJwt "GET" "/api/control/missions/m-r5-fix" "" nowSec
    | return (← failWith "superseded continuation detail")
  let .ok (sSupList, bSupList) ← sendTestHttp appSt validJwt "GET" "/api/control/missions?limit=50" "" nowSec
    | return (← failWith "superseded continuation list")
  if sSupDet != 200 || sSupList != 200 ||
     (bSupDet.splitOn "\"state\":\"error\"").length != 1 ||
     (bSupDet.splitOn "\"id\":\"cont-r5-old-fired\"").length != 1 ||
     (bSupList.splitOn "stale_run_generation").length != 1 ||
     (bSupList.splitOn "\"id\":\"cont-r5-old-fired\"").length != 1 then
    return (← failWith s!"superseded/stale-fired continuation leaked into mission projection:\ndet={bSupDet}\nlist={bSupList}")

  let preAuto ← execParamQuery store.missionsDb
    "SELECT (SELECT COUNT(*) FROM mission_automations),(SELECT COUNT(*) FROM mission_continuations);" #[]
  let preA := match preAuto with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let preC := match preAuto with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let .ok (sMissCron, bMissCron) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r5-missing/automations"
    "{\"cron_expr\":\"0 * * * *\",\"prompt\":\"nope\"}" nowSec | return (← failWith "missing cron")
  let .ok (sMissWake, bMissWake) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r5-missing/automations"
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"nope\"},\"trigger\":{\"type\":\"interval\",\"seconds\":60},\"stop_policy\":{\"type\":\"after_first_fire\"},\"variables\":{\"__wakeup_request_id\":\"req-missing\"}}" nowSec
    | return (← failWith "missing wakeup")
  let postAuto ← execParamQuery store.missionsDb
    "SELECT (SELECT COUNT(*) FROM mission_automations),(SELECT COUNT(*) FROM mission_continuations);" #[]
  let postA := match postAuto with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let postC := match postAuto with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if sMissCron != 404 || (bMissCron.splitOn "mission_not_found").length != 2 ||
     sMissWake != 404 || (bMissWake.splitOn "mission_not_found").length != 2 ||
     postA != preA || postC != preC then
    return (← failWith s!"review missing mission automations: cron={sMissCron} {bMissCron} wake={sMissWake} {bMissWake} counts={preA}/{preC}->{postA}/{postC}")

  let preJob ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-r5-fix';" #[]
  let preJN := match preJob with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let .ok (sEmptyJob, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r5-fix/automations"
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"bad job\"},\"trigger\":{\"type\":\"durable_job_terminal\",\"job_id\":\"\"},\"stop_policy\":{\"type\":\"after_first_fire\"}}" nowSec
    | return (← failWith "empty job_id")
  let afterEmpty ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-r5-fix';" #[]
  let afterEmptyN := match afterEmpty with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let .ok (sGoodJob, _) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r5-fix/automations"
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"good job\"},\"trigger\":{\"type\":\"durable_job_terminal\",\"job_id\":\"job-r5-1\"},\"stop_policy\":{\"type\":\"after_first_fire\"},\"variables\":{\"__wakeup_request_id\":\"req-r5-job\"}}" nowSec
    | return (← failWith "nonempty job_id")
  let .ok (sReplJob, bReplJob) ← sendTestHttp appSt validJwt "POST" "/api/control/missions/m-r5-fix/automations"
    "{\"command_source\":{\"type\":\"inline\",\"content\":\"replaced job\"},\"trigger\":{\"type\":\"durable_job_terminal\",\"job_id\":\"job-r5-1\"},\"stop_policy\":{\"type\":\"after_first_fire\"},\"variables\":{\"__wakeup_request_id\":\"req-r5-job-2\"}}" nowSec
    | return (← failWith "replace job_id")
  let jobCnt ← execParamQuery store.missionsDb
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-r5-fix' AND job_id='job-r5-1' AND phase=1;" #[]
  let jN := match jobCnt with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if sEmptyJob != 400 || afterEmptyN != preJN || sGoodJob != 201 || sReplJob != 201 || jN != "1" || preJN == "" then
    return (← failWith s!"review empty job_id: empty={sEmptyJob} pre={preJN} afterEmpty={afterEmptyN} good={sGoodJob} repl={sReplJob} {bReplJob} armed={jN}")

  return 0

end OrbCore.SelfTest
