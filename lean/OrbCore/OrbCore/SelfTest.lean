/-
  OrbCore.SelfTest: End-to-End Verification Suite for Wave 4 `OrbCore` (`orb-core-test`):
  1. All 7 `OrbCore.Spec` `MetaGateSpec` gates (fail-closed `DEV_MODE=false` secrets, `DEV_MODE=true` non-loopback rejection, `:80/api/console/ws` JWT auth + conflicting-credential rejection, transfer fence, proxy failover, deploy unit allowlist, proactive provider pacing, remote replay supersession lineage fence).
  2. Live SQLite `CoreStore` (`missions.db`, `projects.db`, `ask.db`, `idempotency_keys.db`), parameterized queries, `BEGIN IMMEDIATE` machine-transfer fencing, remote replay rollback & stranded-`pending` reconciliation, privilege leases & audit log, automations & routing chains.
  3. `OrbCore.Search` conversation indexing & in-memory trigram SST lookup.
  4. All 9 `OrbCore.Harness` contract tests.
  5. `/v1/*` `OrbCore.Proxy` pre-first-byte `429`/`503` failover + hop-by-hop header sanitization.
  6. Live HTTP/1.1 + WebSocket dispatch (`/api/health`, `/api/auth/login` with `SANDBOXED_USERS`, `/v1/*` auth, `/api/privilege-access/verify-and-log` fail-closed vs valid lease, `/api/console/ws` `401` without JWT and `101` echoing `Sec-WebSocket-Protocol: jwt.<token>`).
  7. All `OrbCore.HostTests` & optional `--emit-evidence-log <path>` receipt generation.
-/
import OrbCore
import OrbCore.ManagedProviderTests
import OrbCore.ManagedProviderLeanciTests
import OrbCore.ManagedAttackPreflightTests
import OrbCore.ManagedAttackLeaseTests
import OrbCore.ManagedAttackBroker
import OrbCore.ManagedAttackTransportTests
import OrbCore.ManagedAttackRelayTests
import OrbCore.ManagedProviderColabTests
import OrbCore.ManagedColabAccountsTests
import OrbCore.ManagedProviderSealingTests
import OrbCore.AirVpnSettingsTests
import OrbCore.ManagedProviderAvailabilityTests
import OrbCore.ManagedSpawnActionsTests
import OrbCore.PreviewsTests
import OrbCore.ManagedProvisioningTests
import OrbCore.ManagedResumeTests
import OrbCore.WakeupRestartTests
import OrbCore.RemoteProxyLeaseTests
import OrbCore.TurnOutcomeTests
import OrbCore.RemoteGoalTests
import OrbCore.ManagedAccessTests
import OrbCore.MissionSettingsTests
import OrbCore.R17Tests
import OrbCore.R16aSecretTests
import OrbCore.LocalOriginTests
import OrbCore.FileResourcesTests
import OrbCore.ForceSlotTests
import OrbCore.ManagedTtlTests
import OrbCore.ManagedHarvestTests
import OrbCore.AutoPlacementTests
import OrbCore.HarnessProxyTests
import OrbCore.LaunchAdmissionTests
import OrbCore.AccountActionTests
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
import OrbCore.SessionRefreshTests
import OrbCore.ApprovalSignatureTests
import OrbCore.SettingsTransferTests
import OrbCore.MacTetherTests
import OrbCore.NodeLoginSyncTests
import OrbCore.GoogleAiPlanAccountsTests
import OrbCore.PrivdNodeAuthTests
import OrbCore.NodeReleaseTests
import OrbCore.StreamableMcpTests
import OrbCore.MachineTransferTests
import OrbCore.MissionAttachmentsTests
import OrbCore.SelfTest.Fixtures
import OrbCore.SelfTest.Queue
import OrbCore.SelfTest.Managed
import OrbCore.SelfTest.Proxy
import OrbCore.SelfTest.MultiUser
import OrbCore.SelfTest.Parity
import OrbCore.SelfTest.Library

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

def traceTest {α : Type} (name : String) (test : IO α) : IO α := do
  IO.eprintln s!"{← IO.monoMsNow} START {name}"
  try
    let result ← test
    IO.eprintln s!"{← IO.monoMsNow} END {name}"
    return result
  catch e =>
    IO.eprintln s!"{← IO.monoMsNow} ERROR {name}"
    throw e

set_option maxHeartbeats 800000 in
set_option maxRecDepth 4000 in
def runSuite (emitLogPath? : Option String) : IO UInt32 := do
  try
    OrbCore.RemoteProxyLeaseTests.run
    OrbCore.WakeupRestartTests.run
    OrbCore.NodeLoginSyncTests.run
    OrbCore.GoogleAiPlanAccountsTests.run
    OrbCore.TurnOutcomeTests.run
    OrbCore.RemoteGoalTests.run
  catch e =>
    IO.eprintln s!"[orb-core-test] FAIL: {e}"
    return 1
  -- Wire compatibility regressions run before the broader integration suite.
  try
    discard <| runHttpResponseWireTests
    OrbCore.ProviderContractTests.run
    OrbCore.ProxyRoutingTests.run
    OrbCore.ProxyRoutingTests.r27_stream_cut_truth_fixtures_and_breaker
    OrbCore.ProxyRoutingTests.r7_single_cooling_target_429_mission_error
  catch e =>
    IO.eprintln s!"[orb-core-test] FAIL: {e}"
    return 1
  -- 1. Startup security fail-closed gates (`validateRuntimeSecurity`) + conflicting WS credential rejection
  let prodNoSecrets : CoreConfig := { devMode := false, host := "127.0.0.1" }
  let prodPlaceholder : CoreConfig := {
    devMode := false, host := "127.0.0.1",
    dashboardPassword := "strong-pass-1234", jwtSecret := "change-me"
  }
  let prodShortJwt : CoreConfig := {
    devMode := false, host := "127.0.0.1",
    dashboardPassword := "strong-pass-1234", jwtSecret := "too-short-secret"
  }
  let prodValid : CoreConfig := {
    devMode := false, host := "127.0.0.1",
    dashboardPassword := "ci-test-strong-passphrase",
    jwtSecret := "ci-test-random-jwt-secret-0123456789abcdef",
    usersJson := "[{\"username\":\"alice\",\"password\":\"alice-strong-pass-99\"}]",
    proxySecret := "proxy-secret-0123456789abcdef0123456789"
  }
  let prodUsersOnly : CoreConfig := {
    devMode := false, host := "127.0.0.1",
    jwtSecret := "ci-test-random-jwt-secret-0123456789abcdef",
    usersJson := "[{\"username\":\"bob\",\"password\":\"bob-strong-pass-9999\"}]"
  }
  let devNonLoopback : CoreConfig := { devMode := true, host := "0.0.0.0" }
  let devLoopback : CoreConfig := { devMode := true, host := "127.0.0.1" }
  if (validateRuntimeSecurity prodNoSecrets).isOk ||
     (validateRuntimeSecurity prodPlaceholder).isOk ||
     (validateRuntimeSecurity prodShortJwt).isOk ||
     !(validateRuntimeSecurity prodValid).isOk ||
     !(validateRuntimeSecurity prodUsersOnly).isOk ||
     (validateRuntimeSecurity devNonLoopback).isOk ||
     !(validateRuntimeSecurity devLoopback).isOk ||
     verifyConsoleWsAuth 1 1 1 0 1700000000 1700003600 != 0 ||
     verifyConsoleWsAuth 1 1 0 0 1700000000 1700003600 != 1 then
    IO.eprintln "[orb-core-test] FAIL: validateRuntimeSecurity or verifyConsoleWsAuth checks failed"
    return 1

  -- Provider contracts use a mock transport: no live machines or provider credentials.
  try
    OrbCore.ManagedProviderTests.run
    OrbCore.ManagedProviderLeanciTests.run
    OrbCore.ManagedAttackPreflightTests.run
    OrbCore.ManagedAttackRelayTests.run
    for name in #["ATTACKCOMPUTER_API_KEY", "attackcompute_api_key", " ATTACK_API_TOKEN "] do
      if admitsSecretDelivery name false || admitsSecretDelivery name true then
        throw (IO.userError "Attack Compute credential passed the mission secret gate")
    OrbCore.ManagedProviderColabTests.run
    OrbCore.ManagedColabAccountsTests.run
  catch e =>
    IO.eprintln s!"[orb-core-test] FAIL: {e}"
    return 1

  -- 2. Service-scoped VM prefix & deploy unit confinement (including path traversal rejection)
  if sandboxNamePrefixFor "/usr/local/bin/orb-core" != "orb-managed-" ||
     sandboxNamePrefixFor "/usr/local/bin/orb-core-prod" != "orb-managed-" ||
     sandboxNamePrefixFor "/usr/local/bin/orb-core-dev" != "orb-managed-dev-" ||
     sandboxNamePrefixFor "/usr/local/bin/sandboxed-sh" != "orb-managed-" ||
     sandboxNamePrefixFor "/usr/local/bin/sandboxed-sh-prod" != "orb-managed-" ||
     sandboxNamePrefixFor "/usr/local/bin/sandboxed-sh-dev" != "orb-managed-dev-" ||
     !exceptStrEq (validateDeployServiceUnit "orb-core") (.ok "sandboxed-sh.service") ||
     !exceptStrEq (validateDeployServiceUnit "orb-core-prod") (.ok "sandboxed-sh-prod.service") ||
     !exceptStrEq (validateDeployServiceUnit "orb-core-dev") (.ok "sandboxed-sh-dev.service") ||
     !exceptStrEq (validateDeployServiceUnit "sandboxed-sh-prod") (.ok "sandboxed-sh-prod.service") ||
     !exceptStrEq (validateDeployServiceUnit "sandboxed-sh-dev") (.ok "sandboxed-sh-dev.service") ||
     deployUnitIsProd "sandboxed-sh-prod.service" != true ||
     deployUnitIsProd "sandboxed-sh-dev.service" != false ||
     !exceptStrEq (validateDeployServiceUnit "orb-node") (.ok "sandboxed-node.service") ||
     !exceptStrEq (validateDeployServiceUnit "orb-privd.service") (.ok "orb-privd.service") ||
     (validateDeployServiceUnit "../sandboxed-sh").isOk ||
     (validateDeployServiceUnit "../evil").isOk ||
     (validateDeployServiceUnit "sshd").isOk then
    IO.eprintln "[orb-core-test] FAIL: managed prefix or deploy unit confinement failed"
    return 1

  -- 3. Live SQLite `CoreStore` + Transfer Fence + Search Index
  let ts ← IO.monoNanosNow
  let tmpRoot := s!"/tmp/orb-core-selftest-{ts}"
  let .ok store ← openCoreStore tmpRoot
    | do IO.eprintln "[orb-core-test] FAIL: openCoreStore failed"; return 1
  try
    traceTest "TenantIsolationTests.run" (OrbCore.TenantIsolationTests.run tmpRoot)
    traceTest "R16aSecretTests.run" OrbCore.R16aSecretTests.run
    OrbCore.ManagedProvisioningTests.run tmpRoot
    OrbCore.ManagedResumeTests.run tmpRoot
    OrbCore.DevSpendingTests.run tmpRoot
    OrbCore.ManagedBudgetTests.run tmpRoot
    OrbCore.R18LivenessTests.runAll tmpRoot
    OrbCore.DevOperatorTests.run tmpRoot
    traceTest "SessionRefreshTests.run" (OrbCore.SessionRefreshTests.run tmpRoot)
    OrbCore.ApprovalSignatureTests.run tmpRoot
    OrbCore.ManagedAccessTests.run tmpRoot
    OrbCore.MissionSettingsTests.run tmpRoot
    OrbCore.R17Tests.run tmpRoot
    OrbCore.LocalOriginTests.run s!"{tmpRoot}/local-origin"
    OrbCore.FileResourcesTests.run tmpRoot
    OrbCore.ForceSlotTests.run tmpRoot
    OrbCore.ManagedTtlTests.run tmpRoot
    OrbCore.ManagedHarvestTests.run tmpRoot
    OrbCore.AutoPlacementTests.run tmpRoot
    OrbCore.MissionAttachmentsTests.run tmpRoot
    OrbCore.HarnessProxyTests.run
    OrbCore.LaunchAdmissionTests.run
    OrbCore.AccountActionTests.run
    OrbCore.ManagedReuseTests.run tmpRoot
    runManagedMcpProviderContractTests tmpRoot
    OrbCore.ManagedSnapshotLifecycleTests.run tmpRoot
    OrbCore.NodeLivenessTests.run tmpRoot
    OrbCore.ComputeRollupTests.run tmpRoot
    OrbCore.MissionEventsToolTests.run tmpRoot
    OrbCore.MacTetherTests.run tmpRoot
    OrbCore.PrivdNodeAuthTests.run tmpRoot
    OrbCore.ManagedSnapshotCatalogTests.run tmpRoot
    OrbCore.ManagedAttackLeaseTests.run tmpRoot
    OrbCore.ManagedAttackTransportTests.run tmpRoot
    OrbCore.ManagedProviderSealingTests.run tmpRoot
    OrbCore.AirVpnSettingsTests.run tmpRoot
    OrbCore.ManagedProviderAvailabilityTests.run tmpRoot
    OrbCore.ManagedSpawnActionsTests.run store
    OrbCore.PreviewsTests.run store
  catch e =>
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: {e}"
    return 1
  let m1 : MissionRecord := {
    id := "m-alpha", title := "Verify Lean 4 Core", status := "awaiting_user",
    backend := "codex", modelOverride := "", modelEffort := "high", workingDirectory := tmpRoot,
    updatedAt := "2026-11-06T00:00:00Z", totalCostCents := 42
  }
  let .ok () ← upsertMission store m1 | do closeCoreStore store; return 1
  let .ok missionsJson ← listMissionsJson store | do closeCoreStore store; return 1
  if (missionsJson.splitOn "\"total_cost_cents\":42").length != 2 ||
     (missionsJson.splitOn "\"model_effort\":\"high\"").length != 2 ||
     (missionsJson.splitOn "\"live_children_count\":0").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: listMissionsJson mismatch: {missionsJson}"
    return 1
  -- Child evidence must survive list filtering/pagination and agree with detail.
  let childStatuses := #["active", "running", "starting", "resuming", "working", "in_progress",
    "processing", "streaming", "pending", "queued", "waiting_background", "awaiting_user",
    "interrupted", "completed", "failed", "cancelled", "archived"]
  for idx in [0:childStatuses.size] do
    let .ok () ← upsertMission store { m1 with
        id := s!"count-child-{idx}", status := childStatuses[idx]!, parentMissionId := "m-alpha",
        updatedAt := "2020-01-01T00:00:00Z" }
      | do closeCoreStore store; return 1
  let .ok () ← upsertMission store { m1 with
      id := "count-grandchild", status := "active", parentMissionId := "count-child-0",
      updatedAt := "2020-01-01T00:00:00Z" }
    | do closeCoreStore store; return 1
  let .ok _ ← execParamQuery store.missionsDb
      ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,request_id) VALUES " ++
       "('count-armed','count-child-11',1,1,'first'),('count-armed-again','count-child-11',1,1,'second')," ++
       "('count-cancelled','count-child-12',1,4,'cancelled');") #[]
    | do closeCoreStore store; return 1
  let .ok childCountList ← listMissionsJson store none none { status? := some "awaiting_user", limit? := some 1 }
    | do closeCoreStore store; return 1
  let .ok (some childCountDetail) ← missionDetailJson store "m-alpha"
    | do closeCoreStore store; return 1
  let .ok childCountListJ := OrbBin.Json.parse childCountList
    | do closeCoreStore store; return 1
  let .ok childCountDetailJ := OrbBin.Json.parse childCountDetail
    | do closeCoreStore store; return 1
  let countListOk := match childCountListJ with
    | .arr rows => rows.size == 1 && rows[0]!.fieldStr? "id" == some "m-alpha" &&
        rows[0]!.fieldNat? "live_children_count" == some 12
    | _ => false
  if !countListOk || childCountDetailJ.fieldNat? "live_children_count" != some 12 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: authoritative live_children_count list/detail mismatch"
    return 1
  let .ok _ ← execParamQuery store.missionsDb
      "DELETE FROM mission_continuations WHERE id LIKE 'count-%';" #[]
    | do closeCoreStore store; return 1
  let .ok _ ← execParamQuery store.missionsDb
      "DELETE FROM missions WHERE id LIKE 'count-%';" #[]
    | do closeCoreStore store; return 1
  -- An idle child waiting on its own child keeps the parent live only while that target is unsettled.
  let liveCountOf (id : String) : IO (Option Nat) := do
    let .ok (some body) ← missionDetailJson store id | return none
    let .ok j := OrbBin.Json.parse body | return none
    return j.fieldNat? "live_children_count"
  let .ok () ← upsertMission store { m1 with id := "lcc-child", status := "awaiting_user", parentMissionId := "m-alpha" }
    | do closeCoreStore store; return 1
  let .ok () ← upsertMission store { m1 with id := "lcc-grandchild", status := "active", parentMissionId := "lcc-child" }
    | do closeCoreStore store; return 1
  let .ok _ ← execParamQuery store.missionsDb
      ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,trigger_kind,request_id,job_id) VALUES " ++
       "('lcc-wake','lcc-child',1,1,'child_mission_terminal','lcc-wake','lcc-grandchild');") #[]
    | do closeCoreStore store; return 1
  if (← liveCountOf "m-alpha") != some 1 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: child waiting on an active grandchild must count as live"
    return 1
  for target in #["completed", "acknowledged", "cancelled", "failed", "archived", "deleted"] do
    if target == "deleted" then
      let .ok _ ← execParamQuery store.missionsDb "DELETE FROM missions WHERE id='lcc-grandchild';" #[]
        | do closeCoreStore store; return 1
    else
      let .ok _ ← execParamQuery store.missionsDb "UPDATE missions SET status=?1 WHERE id='lcc-grandchild';" #[target]
        | do closeCoreStore store; return 1
    if (← liveCountOf "m-alpha") != some 0 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: child waiting on a {target} grandchild must not count as live"
      return 1
  -- A terminal or archived child holding an armed wake-up is not live.
  let .ok _ ← execParamQuery store.missionsDb
      "UPDATE mission_continuations SET trigger_kind='time',job_id='',due_epoch=9999999999 WHERE id='lcc-wake';" #[]
    | do closeCoreStore store; return 1
  if (← liveCountOf "m-alpha") != some 1 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: idle child with an armed time wake-up must count as live"
    return 1
  for dead in #["acknowledged", "archived", "cancelled", "failed"] do
    let .ok _ ← execParamQuery store.missionsDb "UPDATE missions SET status=?1 WHERE id='lcc-child';" #[dead]
      | do closeCoreStore store; return 1
    if (← liveCountOf "m-alpha") != some 0 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: {dead} child with an armed wake-up must not count as live"
      return 1
  let .ok _ ← execParamQuery store.missionsDb
      "UPDATE missions SET status='completed',terminal_reason='remote_goal_complete' WHERE id='lcc-child';" #[]
    | do closeCoreStore store; return 1
  if (← liveCountOf "m-alpha") != some 0 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: completed remote goal child must not count as live"
    return 1
  -- Archiving through the client cascade retires the archived mission's armed wake-up.
  let .ok _ ← execParamQuery store.missionsDb
      "UPDATE missions SET status='awaiting_user',terminal_reason=NULL WHERE id='lcc-child';" #[]
    | do closeCoreStore store; return 1
  let .ok _ ← setMissionStatusFromClientCascade store "lcc-child" "acknowledged" "2026-11-06T00:02:00Z"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: archive cascade rejected"; return 1
  let .ok wakeRows ← execParamQuery store.missionsDb
      "SELECT phase||':'||error FROM mission_continuations WHERE id='lcc-wake';" #[]
    | do closeCoreStore store; return 1
  if (wakeRows[1]?.bind (·[0]?)) != some "4:owner_terminal" || (← liveCountOf "m-alpha") != some 0 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: archive cascade must retire the archived mission's armed wake-up"
    return 1
  let .ok _ ← execParamQuery store.missionsDb "DELETE FROM mission_continuations WHERE id LIKE 'lcc-%';" #[]
    | do closeCoreStore store; return 1
  let .ok _ ← execParamQuery store.missionsDb "DELETE FROM missions WHERE id LIKE 'lcc-%';" #[]
    | do closeCoreStore store; return 1
  -- The page contains two siblings. Their shared ancestor is outside the page
  -- and the next private link must hide even an independently owned ancestor.
  for (id, parent, owner, updated) in #[
      ("tree-a", "tree-shared", "tree-member", "5"), ("tree-b", "tree-shared", "tree-member", "4"),
      ("tree-shared", "tree-private", "tree-owner", "3"), ("tree-private", "tree-root", "tree-owner", "2"),
      ("tree-root", "", "tree-member", "1")] do
    let .ok () ← upsertMission store { m1 with id, parentMissionId := parent, ownerUserId := owner, updatedAt := updated }
      | do closeCoreStore store; return 1
  let .ok _ ← execParamQuery store.missionsDb
      "INSERT INTO mission_shares(mission_id,user_id) VALUES ('tree-shared','tree-member');" #[]
    | do closeCoreStore store; return 1
  for (ancestors, expected) in #[(false, #["tree-a","tree-b"]), (true, #["tree-a","tree-b","tree-shared"])] do
    let .ok body ← listMissionsJson store none (some "tree-member") { limit? := some 2, includeAncestors := ancestors }
      | do closeCoreStore store; return 1
    let .ok (.arr rows) := OrbBin.Json.parse body | do closeCoreStore store; return 1
    if rows.filterMap (·.fieldStr? "id") != expected then
      closeCoreStore store
      IO.eprintln "[orb-core-test] FAIL: paged sidebar lost its shared parent or traversed a private mission"
      return 1
  let .ok _ ← execParamQuery store.missionsDb "DELETE FROM mission_shares WHERE mission_id='tree-shared';" #[]
    | do closeCoreStore store; return 1
  let .ok _ ← execParamQuery store.missionsDb "DELETE FROM missions WHERE id LIKE 'tree-%';" #[]
    | do closeCoreStore store; return 1
  let txReq : TransferRecord := {
    id := "tx-1", missionId := "m-alpha", requestKey := "rk-1", revision := 0,
    phase := "preparing", destination := "ashur",
    sourceRevision := "2026-11-06T00:00:00Z", sourceGeneration := 0,
    generation := 0, createdAt := "2026-11-06T00:01:00Z"
  }
  let .ok tx1 ← startMachineTransfer store txReq
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: first startMachineTransfer rejected"; return 1
  -- Second concurrent transfer on same mission MUST be fenced!
  let tx2Res ← startMachineTransfer store { txReq with id := "tx-2", requestKey := "rk-2" }
  if tx1.generation != 1 || tx2Res.isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: concurrent machine transfer was not fenced"
    return 1
  -- Idempotency roundtrip
  let .ok idem1 ← checkOrStoreIdempotency store "missions" "key-1" "{\"created\":1}" "t0" | do closeCoreStore store; return 1
  let .ok idem2 ← checkOrStoreIdempotency store "missions" "key-1" "{\"created\":2}" "t1" | do closeCoreStore store; return 1
  if idem1 != "{\"created\":1}" || idem2 != "{\"created\":1}" then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: idempotency_keys replay mismatch"
    return 1

  let .ok sIdx0 ← openSearchIndex s!"{tmpRoot}/search" | do closeCoreStore store; return 1
  let .ok sIdx1 ← indexConversation sIdx0 "m-alpha" "Pure Lean4 Turbo-Lean verified QUIC gateway" | do closeCoreStore store; return 1
  let sHits ← queryConversations sIdx1 "Turbo-Lean" 8
  if !sHits.contains "m-alpha" then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: OrbCore.Search trigram query missed indexed conversation"
    return 1

  -- 4. Harness contract tests (all 9 invariants)
  if !runAllHarnessContractTests then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: runAllHarnessContractTests failed"
    return 1

  -- 5. `/v1/*` Proxy pre-first-byte failover (`429` on primary -> `200` on backup) + header sanitization
  let chain : RoutingChain := {
    id := "c1", name := "primary-backup",
    targets := #[
      { accountId := "acct-1", provider := "openai", baseUrl := "https://api.openai.com", apiKey := "k1", modelId := "gpt" },
      { accountId := "acct-2", provider := "anthropic", baseUrl := "https://api.anthropic.com", apiKey := "k2", modelId := "claude" }
    ]
  }
  let proxyOut ← forwardProxyChain chain "POST" "/v1/responses" #[] "{}".toUTF8 (some fun tgt => do
    if tgt.accountId == "acct-1" then
      return .ok { status := 429, headers := #[], body := "rate_limited".toUTF8 }
    else
      return .ok {
        status := 200,
        headers := #[("Transfer-Encoding", "chunked"), ("Content-Type", "application/json"), ("X-Provider", "anthropic")],
        body := "{\"id\":\"resp_ok\"}".toUTF8
      })
  if proxyOut.status != 200 || proxyOut.selectedAccount != "acct-2" || proxyOut.attemptsUsed != 2 ||
     proxyOut.headers.any (fun (k, _) => k.toLower == "transfer-encoding") then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: forwardProxyChain failover or header sanitization mismatch"
    return 1

  -- 5b. Cooldown planning, retry-after cap, usage-limit parity
  let nowSec0 : UInt64 := 1700001000
  let cooling : Array AccountCooldown := #[
    { accountId := "acct-1", untilEpoch := nowSec0 + 7200, reason := .rateLimit, label := "" }
  ]
  let plan := planChain chain cooling nowSec0
  if plan.eligible.size != 1 || plan.eligible[0]!.accountId != "acct-2" ||
     (plan.retryAfterSecs? nowSec0).getD 0 != 3600 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: cooldown chain plan or retry-after cap mismatch"
    return 1
  let coolReply := cooldownReply "c1" 7200
  if coolReply.status != 429 ||
     !coolReply.headers.any (fun (k, v) => k.toLower == "retry-after" && v == "3600") then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: cooldown reply retry-after cap mismatch"
    return 1
  let usageLimit : AccountCooldown := {
    accountId := "acct-1", untilEpoch := nowSec0 + 2700, reason := .usageLimit, label := "GLM usage limit"
  }
  let usageReply := usageLimitReply "c1" usageLimit nowSec0
  if usageReply.status != 429 ||
     !usageReply.headers.any (fun (k, v) => k.toLower == "retry-after" && v == "2700") ||
     !containsSubstring usageReply.body "\"code\":\"usage_limit_reached\"" ||
     !containsSubstring usageReply.body "\"resets_in_seconds\":2700" then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: usage-limit reply parity mismatch"
    return 1
  let limitOut : ProxyOutcome := {
    status := 429, headers := #[("retry-after", "1800")], body := "usage limit reached".toUTF8,
    selectedAccount := "acct-1", attemptsUsed := 1
  }
  let limitOk :=
    match cooldownForOutcome limitOut nowSec0 with
    | some c => c.reason == .usageLimit && c.untilEpoch == nowSec0 + 1800
    | none => false
  if !limitOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: cooldown classification from upstream mismatch"
    return 1

  -- 6. HTTP/WS Dispatch checks (`/api/health`, `SANDBOXED_USERS` login, `/v1/*` auth, privilege lease verification, WS subprotocol echo)
  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true } : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let proxyCooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (1 : UInt64)
  let liveHealthTracker ← newProviderHealthTracker 1 2
  let authRootMain := s!"{tmpRoot}/auth"
  IO.FS.createDirAll authRootMain
  let authRotMain ← OrbCore.AuthSidecar.newAuthRotationHandle s!"{authRootMain}/oauth_credentials.json"
  let cliSessRefMain ← IO.mkRef (#[] : Array OrbCore.AuthSidecar.CliProxyLoginSession)
  let memTokenCache ← newMemoryTokenCache
  let cloudWakeup ← newCloudWorkerWakeup
  let bunkerRef ← IO.mkRef (0 : UInt8)
  let appSt : CoreAppState := {
    cfg := prodValid, store := store, searchIdx? := some sIdx1,
    managedRef := managedRef, chainsRef := chainsRef,
    proxyCooldownsRef := proxyCooldownsRef, seqRef := seqRef,
    pacingTracker? := some liveHealthTracker.pacing,
    healthTracker? := some liveHealthTracker,
    authRoot := authRootMain,
    authRotation? := some authRotMain,
    cliProxySessionsRef? := some cliSessRefMain,
    memTokenCache? := some memTokenCache,
    cloudWakeup? := some cloudWakeup,
    bunkerStateRef? := some bunkerRef
  }
  let nowSec : UInt64 := 1700001000
  let .ok healthReq := parseRequest "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".toUTF8 none | do closeCoreStore store; return 1
  let .ok healthResp ← dispatchCoreRequest appSt healthReq nowSec | do closeCoreStore store; return 1
  let healthStr := String.fromUTF8! healthResp.body
  if healthResp.status != 200 ||
     (healthStr.splitOn "\"dev_mode\":false").length != 2 ||
     (healthStr.splitOn "\"auth_required\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /api/health contract mismatch: {healthStr}"
    return 1

  let .ok fixtureAdminId ← bootstrapUsersAndBackfill store
      #[("admin", prodValid.dashboardPassword), ("alice", "alice-strong-pass-99")] s!"{nowSec}"
    | return 1
  -- Login with `SANDBOXED_USERS` account (`alice`)
  let loginBody := "{\"username\":\"alice\",\"password\":\"alice-strong-pass-99\"}"
  let loginRaw := s!"POST /api/auth/login HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {loginBody.utf8ByteSize}\r\n\r\n{loginBody}".toUTF8
  let .ok loginReq := parseRequest loginRaw none | do closeCoreStore store; return 1
  let .ok loginResp ← dispatchCoreRequest appSt loginReq nowSec | do closeCoreStore store; return 1
  if loginResp.status != 200 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: SANDBOXED_USERS login failed"
    return 1

  -- Unauthenticated `/v1/responses` MUST return 401; authenticated with `SANDBOXED_PROXY_SECRET` proceeds to chain (503 on empty chain)
  let v1UnauthRaw := "POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\n\r\n{}".toUTF8
  let .ok v1UnauthReq := parseRequest v1UnauthRaw none | do closeCoreStore store; return 1
  let .ok v1UnauthResp ← dispatchCoreRequest appSt v1UnauthReq nowSec | do closeCoreStore store; return 1
  let v1AuthRaw := (s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {prodValid.proxySecret}\r\nContent-Length: 2\r\n\r\n" ++ "{}").toUTF8
  let .ok v1AuthReq := parseRequest v1AuthRaw none | do closeCoreStore store; return 1
  let .ok v1AuthResp ← dispatchCoreRequest appSt v1AuthReq nowSec | do closeCoreStore store; return 1
  if v1UnauthResp.status != 401 || v1AuthResp.status != 503 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /v1/* auth gate mismatch ({v1UnauthResp.status}, {v1AuthResp.status})"
    return 1

  -- Privilege lease verification: unknown lease -> 403; valid stored lease -> 200
  let validJwt := mintSessionTokenV2 prodValid.jwtSecret fixtureAdminId "admin" 1 (nowSec + 3600)
  let forgedPrivBody := "{\"mission_id\":\"m-alpha\",\"lease_token\":\"forged-lease-000\",\"target_host\":\"ashur\",\"executing_host\":\"ashur\",\"command\":\"systemctl status sandboxed-sh.service\"}"
  let forgedPrivRaw := s!"POST /api/privilege-access/verify-and-log HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {forgedPrivBody.utf8ByteSize}\r\n\r\n{forgedPrivBody}".toUTF8
  let .ok forgedPrivReq := parseRequest forgedPrivRaw none | do closeCoreStore store; return 1
  let .ok forgedPrivResp ← dispatchCoreRequest appSt forgedPrivReq nowSec | do closeCoreStore store; return 1
  if forgedPrivResp.status != 403 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: forged privilege lease was not rejected (got {forgedPrivResp.status})"
    return 1

  let .ok () ← upsertPrivilegeLease store {
    grantId := "grant-1", leaseToken := "lease-live-1234567890", missionId := "m-alpha",
    targetHost := "ashur", scope := "service_deploy", allowedUnitsJson := "[\"sandboxed-sh.service\"]",
    requireForceCmd := false, biometricSigned := true, revoked := false, expiresAtEpoch := nowSec + 300,
    sessionScoped := false
  } | do closeCoreStore store; return 1
  -- Local orb-privd sends target_host="self" + executing_host="ashur" + argv
  let validPrivBody := "{\"mission_id\":\"m-alpha\",\"lease_token\":\"lease-live-1234567890\",\"target_host\":\"self\",\"executing_host\":\"ashur\",\"command\":\"systemctl restart sandboxed-sh.service\",\"argv\":[\"systemctl\",\"restart\",\"sandboxed-sh.service\"]}"
  let validPrivRaw := s!"POST /api/privilege-access/verify-and-log HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {validPrivBody.utf8ByteSize}\r\n\r\n{validPrivBody}".toUTF8
  let .ok validPrivReq := parseRequest validPrivRaw none | do closeCoreStore store; return 1
  let .ok validPrivResp ← dispatchCoreRequest appSt validPrivReq nowSec | do closeCoreStore store; return 1
  if validPrivResp.status != 200 || ((String.fromUTF8! validPrivResp.body).splitOn "\"allow_exec\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: valid privilege lease rejected: {String.fromUTF8! validPrivResp.body}"
    return 1

  -- Disallowed unit (`sshd.service`) on `service_deploy` lease MUST fail closed with 403!
  let badUnitBody := "{\"mission_id\":\"m-alpha\",\"lease_token\":\"lease-live-1234567890\",\"target_host\":\"self\",\"executing_host\":\"ashur\",\"command\":\"systemctl restart sshd.service\",\"argv\":[\"systemctl\",\"restart\",\"sshd.service\"]}"
  let badUnitRaw := s!"POST /api/privilege-access/verify-and-log HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {badUnitBody.utf8ByteSize}\r\n\r\n{badUnitBody}".toUTF8
  let .ok badUnitReq := parseRequest badUnitRaw none | do closeCoreStore store; return 1
  let .ok badUnitResp ← dispatchCoreRequest appSt badUnitReq nowSec | do closeCoreStore store; return 1
  if badUnitResp.status != 403 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: unauthorized unit was not rejected (got {badUnitResp.status})"
    return 1

  -- Unknown privilege scope (`ops_admin`) MUST fail closed with 403!
  let .ok () ← upsertPrivilegeLease store {
    grantId := "grant-bad-scope", leaseToken := "lease-bad-scope-123", missionId := "m-alpha",
    targetHost := "ashur", scope := "ops_admin", allowedUnitsJson := "[]",
    requireForceCmd := false, biometricSigned := true, revoked := false, expiresAtEpoch := nowSec + 300,
    sessionScoped := false
  } | do closeCoreStore store; return 1
  let badScopeBody := "{\"mission_id\":\"m-alpha\",\"lease_token\":\"lease-bad-scope-123\",\"target_host\":\"ashur\",\"executing_host\":\"ashur\",\"command\":\"uname -a\",\"argv\":[\"uname\",\"-a\"]}"
  let badScopeRaw := s!"POST /api/privilege-access/verify-and-log HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {badScopeBody.utf8ByteSize}\r\n\r\n{badScopeBody}".toUTF8
  let .ok badScopeReq := parseRequest badScopeRaw none | do closeCoreStore store; return 1
  let .ok badScopeResp ← dispatchCoreRequest appSt badScopeReq nowSec | do closeCoreStore store; return 1
  if badScopeResp.status != 403 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: unknown scope was not rejected (got {badScopeResp.status})"
    return 1

  -- Expired privilege lease on a fresh mission MUST NOT permanently fence `startMachineTransfer`!
  let .ok () ← upsertMission store {
    id := "m-exp-lease", title := "Expired Lease Transfer Test", status := "awaiting_user",
    ownerUserId := fixtureAdminId,
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := tmpRoot,
    project := s!"{fixtureAdminId}:proj-cap", updatedAt := "2026-11-06T00:00:00Z", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let .ok () ← upsertPrivilegeLease store {
    grantId := "grant-exp", leaseToken := "lease-expired-999", missionId := "m-exp-lease",
    targetHost := "ashur", scope := "ops_read", allowedUnitsJson := "[]",
    requireForceCmd := false, biometricSigned := true, revoked := false, expiresAtEpoch := 100
  } | do closeCoreStore store; return 1
  let expTxRes ← startMachineTransfer store {
    id := "tx-exp-1", missionId := "m-exp-lease", requestKey := "rk-exp-1", revision := 0,
    phase := "preparing", destination := "ashur", sourceRevision := "2026-11-06T00:00:00Z",
    sourceGeneration := 0, generation := 0, createdAt := "2026-11-06T00:02:00Z"
  }
  if !expTxRes.isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: expired privilege lease falsely fenced startMachineTransfer"
    return 1

  -- Per-project `parallel_missions_cap` returns HTTP 429 `{"error":"parallel_missions_cap","cap":1,"active":1}`
  -- for `"proj-cap"`, while unrelated `"other-proj"` succeeds!
  let _ ← execParamQuery store.projectsDb upsertProjectGrantSql
    #[s!"{fixtureAdminId}:proj-cap", "owner", "1h", "1", "", "", "high", "propose", "2026-11-06T00:00:00Z"]
  let capHitBody := "{\"id\":\"m-cap-2\",\"title\":\"Blocked\",\"backend\":\"codex\",\"project_slug\":\"proj-cap\"}"
  let capHitRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {capHitBody.utf8ByteSize}\r\n\r\n{capHitBody}".toUTF8
  let .ok capHitReq := parseRequest capHitRaw none | do closeCoreStore store; return 1
  let .ok capHitResp ← dispatchCoreRequest appSt { capHitReq with } nowSec | do closeCoreStore store; return 1
  let capHitStr := String.fromUTF8! capHitResp.body
  if capHitResp.status != 429 ||
     (capHitStr.splitOn "\"error\":\"parallel_missions_cap\"").length != 2 ||
     (capHitStr.splitOn "\"cap\":1").length != 2 ||
     (capHitStr.splitOn "\"active\":1").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: parallel_missions_cap contract mismatch ({capHitResp.status}): {capHitStr}"
    return 1

  -- `/btw` side questions bypass `parallel_missions_cap` (never return 429) AND fail closed
  -- with 503 (`side_agent_runner_unavailable`) when no live local/remote runner is wired (`MCP-07`).
  let btwAgentBody := "{\"id\":\"m-btw-cap-1\",\"backend\":\"opencode\",\"model_override\":\"builtin/smart\",\"idempotency_key\":\"idem-btw-cap-1\",\"side_question\":\"How far are we?\",\"side_context_mode\":\"incremental\"}"
  let btwAgentRaw := s!"POST /api/control/missions/m-exp-lease/btw/agent HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {btwAgentBody.utf8ByteSize}\r\n\r\n{btwAgentBody}".toUTF8
  let .ok btwAgentReq := parseRequest btwAgentRaw none | do closeCoreStore store; return 1
  let .ok btwAgentResp ← dispatchCoreRequest appSt btwAgentReq nowSec | do closeCoreStore store; return 1
  let btwAgentStr := String.fromUTF8! btwAgentResp.body
  if btwAgentResp.status != 503 ||
     (btwAgentStr.splitOn "\"side_agent_runner_unavailable\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /btw/agent expected 503 fail-closed (not 429 cap) ({btwAgentResp.status}): {btwAgentStr}"
    return 1

  let btwDirectBody := "{\"id\":\"m-btw-cap-2\",\"title\":\"Side 2\",\"backend\":\"opencode\",\"project_slug\":\"proj-cap\",\"tags\":[\"btw-parent:m-exp-lease\"]}"
  let btwDirectRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {btwDirectBody.utf8ByteSize}\r\n\r\n{btwDirectBody}".toUTF8
  let .ok btwDirectReq := parseRequest btwDirectRaw none | do closeCoreStore store; return 1
  let .ok btwDirectResp ← dispatchCoreRequest appSt btwDirectReq nowSec | do closeCoreStore store; return 1
  if btwDirectResp.status != 201 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: tagged /btw mission blocked by parallel_missions_cap ({btwDirectResp.status}): {String.fromUTF8! btwDirectResp.body}"
    return 1

  -- Raise `proj-cap` to 2: `m-exp-lease` holds 1 slot while `m-btw-cap-1` + `m-btw-cap-2` hold 0 slots,
  -- so a 2nd regular mission `m-cap-reg-2` succeeds (201) and a 3rd `m-cap-reg-3` hits 429 (`active:2`)!
  let _ ← execParamQuery store.projectsDb upsertProjectGrantSql
    #[s!"{fixtureAdminId}:proj-cap", "owner", "1h", "2", "", "", "high", "propose", "2026-11-06T00:01:00Z"]
  let reg2Body := "{\"id\":\"m-cap-reg-2\",\"title\":\"Second Regular\",\"backend\":\"codex\",\"project_slug\":\"proj-cap\"}"
  let reg2Raw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {reg2Body.utf8ByteSize}\r\n\r\n{reg2Body}".toUTF8
  let .ok reg2Req := parseRequest reg2Raw none | do closeCoreStore store; return 1
  let .ok reg2Resp ← dispatchCoreRequest appSt reg2Req nowSec | do closeCoreStore store; return 1
  if reg2Resp.status != 201 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: idle /btw missions consumed project cap slots ({reg2Resp.status}): {String.fromUTF8! reg2Resp.body}"
    return 1
  let reg3Body := "{\"id\":\"m-cap-reg-3\",\"title\":\"Third Regular\",\"backend\":\"codex\",\"project_slug\":\"proj-cap\"}"
  let reg3Raw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {reg3Body.utf8ByteSize}\r\n\r\n{reg3Body}".toUTF8
  let .ok reg3Req := parseRequest reg3Raw none | do closeCoreStore store; return 1
  let .ok reg3Resp ← dispatchCoreRequest appSt reg3Req nowSec | do closeCoreStore store; return 1
  let reg3Str := String.fromUTF8! reg3Resp.body
  if reg3Resp.status != 429 || (reg3Str.splitOn "\"active\":2").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: expected 429 active:2 on 3rd regular mission ({reg3Resp.status}): {reg3Str}"
    return 1
  -- Clean up `/btw` cap test rows so subsequent `listMissionsJson` fixture counts stay unchanged.
  let _ ← execParamQuery store.missionsDb "DELETE FROM missions WHERE id IN ('m-btw-cap-1','m-btw-cap-2','m-cap-reg-2');" #[]
  let _ ← execParamQuery store.projectsDb upsertProjectGrantSql
    #[s!"{fixtureAdminId}:proj-cap", "owner", "1h", "1", "", "", "high", "propose", "2026-11-06T00:01:00Z"]

  -- Symlinked-ancestor confinement: `<tmpRoot>/escape_link -> /etc` with non-existent leaf must fail closed!
  let symOut ← IO.Process.output { cmd := "/bin/ln", args := #["-s", "/etc", s!"{tmpRoot}/escape_link"] }
  if symOut.exitCode == 0 then
    match ← confineWorkingDirectory tmpRoot "escape_link/nonexistent_subdir" with
    | .ok leaked =>
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: symlinked-ancestor escape leaked `{leaked}`"
      return 1
    | .error _ => pure ()

  -- WebSocket upgrade: 401 without JWT; 101 with `Sec-WebSocket-Protocol: jwt.<tok>` echoed in response!
  let wsUnauthRaw := "GET /api/console/ws HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n".toUTF8
  let .ok wsUnauthReq := parseRequest wsUnauthRaw none | do closeCoreStore store; return 1
  let .ok wsUnauthResp ← dispatchCoreRequest appSt wsUnauthReq nowSec | do closeCoreStore store; return 1
  if wsUnauthResp.status != 401 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: unauthenticated /api/console/ws returned {wsUnauthResp.status} instead of 401"
    return 1

  let wsToken := validJwt.replace ":" "~"
  let wsAuthRaw := s!"GET /api/console/ws HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: jwt.{wsToken}\r\n\r\n".toUTF8
  let .ok wsAuthReq := parseRequest wsAuthRaw none | do closeCoreStore store; return 1
  match ← dispatchCoreRequest appSt wsAuthReq nowSec with
  | .error raw101 =>
    let resp101 := String.fromUTF8! raw101
    if (resp101.splitOn "101 Switching Protocols").length != 2 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: /api/console/ws missing 101 Switching Protocols: {resp101}"
      return 1
  | .ok r =>
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: authenticated /api/console/ws returned HTTP {r.status}, expected 101"
    return 1

  let wsDesktopRaw := s!"GET /api/desktop/stream HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: jwt.{wsToken}\r\n\r\n".toUTF8
  let .ok wsDesktopReq := parseRequest wsDesktopRaw none | do closeCoreStore store; return 1
  match ← dispatchCoreRequest appSt wsDesktopReq nowSec with
  | .ok r =>
    let headStr := String.fromUTF8! (encodeCoreHttpResponseHead r false)
    if r.status != 501 || (headStr.splitOn "501 Not Implemented").length != 2 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: /api/desktop/stream returned HTTP {r.status} ({headStr}), expected 501 Not Implemented"
      return 1
  | .error raw =>
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: unsupported /api/desktop/stream upgraded instead of 501: {String.fromUTF8! raw}"
    return 1

  let wsSyncRaw := s!"GET /api/control/sync HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: jwt.{wsToken}\r\n\r\n".toUTF8
  let .ok wsSyncReq := parseRequest wsSyncRaw none | do closeCoreStore store; return 1
  match ← dispatchCoreRequest appSt wsSyncReq nowSec with
  | .error raw101 =>
    let resp101 := String.fromUTF8! raw101
    if (resp101.splitOn "101 Switching Protocols").length != 2 ||
       (resp101.splitOn s!"Sec-WebSocket-Protocol: jwt.{wsToken}").length != 2 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: /api/control/sync missing 101 or echoed subprotocol: {resp101}"
      return 1
  | .ok r =>
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /api/control/sync returned HTTP {r.status}"
    return 1

  -- Durable queue edit (`GET /api/control/queue`, `PATCH /api/control/queue/:id`):
  -- edits in place without changing FIFO order, emits a queued `user_message` event,
  -- rejects empty edits with 400, missing rows with 404, and delivered/bound rows with 409.
  for (qid, text) in [("q-1", "first"), ("q-2", "second"), ("q-3", "third")] do
    let .ok _ ← enqueueRemoteMessage store "core" qid "m-alpha" text (some "remote-queue")
      | do closeCoreStore store; return 1
  let patchBody := "{\"content\":\"second-edited\"}"
  let patchRaw := s!"PATCH /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {patchBody.utf8ByteSize}\r\n\r\n{patchBody}".toUTF8
  let .ok patchReq := parseRequest patchRaw none | do closeCoreStore store; return 1
  let .ok patchResp ← dispatchCoreRequest appSt patchReq nowSec | do closeCoreStore store; return 1
  if patchResp.status != 200 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: PATCH /api/control/queue/q-2 returned {patchResp.status}: {String.fromUTF8! patchResp.body}"
    return 1

  let listQueueRaw := s!"GET /api/control/queue?mission_id=m-alpha HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok listQueueReq := parseRequest listQueueRaw none | do closeCoreStore store; return 1
  let .ok listQueueResp ← dispatchCoreRequest appSt listQueueReq nowSec | do closeCoreStore store; return 1
  let listQueueStr := String.fromUTF8! listQueueResp.body
  let expectedQueue := "[{\"id\":\"q-1\",\"mission_id\":\"m-alpha\",\"content\":\"first\",\"source\":\"remote-queue\",\"inflight\":false},{\"id\":\"q-2\",\"mission_id\":\"m-alpha\",\"content\":\"second-edited\",\"source\":\"remote-queue\",\"inflight\":false},{\"id\":\"q-3\",\"mission_id\":\"m-alpha\",\"content\":\"third\",\"source\":\"remote-queue\",\"inflight\":false}]"
  if listQueueResp.status != 200 || listQueueStr != expectedQueue then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: queue FIFO snapshot mismatch ({listQueueResp.status}): {listQueueStr}"
    return 1

  let .ok evRows ← execParamQuery store.missionsDb
    "SELECT payload FROM mission_events WHERE mission_id='m-alpha' AND event_type='user_message' ORDER BY seq DESC LIMIT 1;" #[]
    | do closeCoreStore store; return 1
  let evPayload := ((evRows[1]?.bind (·[0]?)).getD "")
  if (evPayload.splitOn "\"id\":\"q-2\"").length != 2 ||
     (evPayload.splitOn "\"content\":\"second-edited\"").length != 2 ||
     (evPayload.splitOn "\"queued\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: queued user_message event missing after PATCH: {evPayload}"
    return 1

  -- RFC 8259: escaped content is decoded, not stored as literal backslash sequences.
  let escBody := "{\"content\":\"line1\\nline2\\\"q\\\"\\\\end\"}"
  let escRaw := s!"PATCH /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {escBody.utf8ByteSize}\r\n\r\n{escBody}".toUTF8
  let .ok escReq := parseRequest escRaw none | do closeCoreStore store; return 1
  let .ok escResp ← dispatchCoreRequest appSt escReq nowSec | do closeCoreStore store; return 1
  if escResp.status != 200 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: escaped PATCH returned {escResp.status}: {String.fromUTF8! escResp.body}"
    return 1
  let .ok escListReq := parseRequest listQueueRaw none | do closeCoreStore store; return 1
  let .ok escListResp ← dispatchCoreRequest appSt escListReq nowSec | do closeCoreStore store; return 1
  let escListStr := String.fromUTF8! escListResp.body
  if escListResp.status != 200 ||
     (escListStr.splitOn "\"content\":\"line1\\nline2\\\"q\\\"\\\\end\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: escaped content not decoded: {escListStr}"
    return 1

  -- Whitespace-only escapes are empty after unescaping and must be rejected.
  let wsEscBody := "{\"content\":\"\\n\\t\\r\"}"
  let wsEscRaw := s!"PATCH /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {wsEscBody.utf8ByteSize}\r\n\r\n{wsEscBody}".toUTF8
  let .ok wsEscReq := parseRequest wsEscRaw none | do closeCoreStore store; return 1
  let .ok wsEscResp ← dispatchCoreRequest appSt wsEscReq nowSec | do closeCoreStore store; return 1
  if wsEscResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: whitespace-escape PATCH returned {wsEscResp.status}"
    return 1

  -- Non-string and malformed bodies are rejected before the queue is touched.
  for badBody in ["{\"content\":null}", "{\"content\":123}", "{\"content\":false}", "{not json"] do
    let badRaw := s!"PATCH /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {badBody.utf8ByteSize}\r\n\r\n{badBody}".toUTF8
    let .ok badReq := parseRequest badRaw none | do closeCoreStore store; return 1
    let .ok badResp ← dispatchCoreRequest appSt badReq nowSec | do closeCoreStore store; return 1
    if badResp.status != 400 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: bad PATCH body {badBody} returned {badResp.status}"
      return 1

  let emptyPatchBody := "{\"content\":\"   \"}"
  let emptyPatchRaw := s!"PATCH /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {emptyPatchBody.utf8ByteSize}\r\n\r\n{emptyPatchBody}".toUTF8
  let .ok emptyPatchReq := parseRequest emptyPatchRaw none | do closeCoreStore store; return 1
  let .ok emptyPatchResp ← dispatchCoreRequest appSt emptyPatchReq nowSec | do closeCoreStore store; return 1
  if emptyPatchResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: empty PATCH returned {emptyPatchResp.status}"
    return 1

  let missingPatchRaw := s!"PATCH /api/control/queue/q-missing HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {patchBody.utf8ByteSize}\r\n\r\n{patchBody}".toUTF8
  let .ok missingPatchReq := parseRequest missingPatchRaw none | do closeCoreStore store; return 1
  let .ok missingPatchResp ← dispatchCoreRequest appSt missingPatchReq nowSec | do closeCoreStore store; return 1
  if missingPatchResp.status != 404 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: missing PATCH returned {missingPatchResp.status}"
    return 1

  let _ ← execParamQuery store.missionsDb
    "UPDATE remote_message_queue SET payload=json_set(payload,'$.job_id','job-1') WHERE user_id='core' AND message_id='q-2';" #[]
  let boundPatchRaw := s!"PATCH /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {patchBody.utf8ByteSize}\r\n\r\n{patchBody}".toUTF8
  let .ok boundPatchReq := parseRequest boundPatchRaw none | do closeCoreStore store; return 1
  let .ok boundPatchResp ← dispatchCoreRequest appSt boundPatchReq nowSec | do closeCoreStore store; return 1
  if boundPatchResp.status != 409 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: job-bound PATCH returned {boundPatchResp.status}"
    return 1

  -- R18 FUP-02: `send-now` must actually move the waiting row to the head and
  -- report promotion truthfully; `interrupt` is rejected rather than claimed.
  let sendNowRaw := s!"POST /api/control/queue/q-3/send-now HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: 0\r\n\r\n".toUTF8
  let .ok sendNowReq := parseRequest sendNowRaw none | do closeCoreStore store; return 1
  let .ok sendNowResp ← dispatchCoreRequest appSt sendNowReq nowSec | do closeCoreStore store; return 1
  let sendNowText := String.fromUTF8! sendNowResp.body
  if sendNowResp.status != 200 || (sendNowText.splitOn "\"promoted\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: send-now did not report promotion: {sendNowResp.status} {sendNowText}"
    return 1
  let .ok (_, qHeadBody) ← sendTestHttp appSt validJwt "GET" "/api/control/queue?mission_id=m-alpha" "" nowSec
    | do closeCoreStore store; return 1
  if !qHeadBody.startsWith "[{\"id\":\"q-3\"" then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: send-now did not put q-3 at the waiting head: {qHeadBody}"
    return 1
  let interruptRaw := s!"POST /api/control/queue/q-3/send-now?interrupt=true HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: 0\r\n\r\n".toUTF8
  let .ok interruptReq := parseRequest interruptRaw none | do closeCoreStore store; return 1
  let .ok interruptResp ← dispatchCoreRequest appSt interruptReq nowSec | do closeCoreStore store; return 1
  let interruptText := String.fromUTF8! interruptResp.body
  if interruptResp.status != 409 || (interruptText.splitOn "interrupt_not_supported").length < 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: interrupt send-now on non-remote mission was not rejected truthfully ({interruptResp.status})"
    return 1
  -- Remote mission `send-now?interrupt=true`: promotes the waiting row to head, bumps `run_generation`,
  -- cancels the active remote job ledger, retains the queue, and returns 200 `{promoted: true}`.
  let mRemSn : MissionRecord := {
    id := "m-remote-sendnow", title := "Remote SendNow", status := "active",
    backend := "antigravity", modelOverride := "", workingDirectory := tmpRoot,
    ownerUserId := fixtureAdminId,
    tagsJson := "[\"remote-node:uruk\"]", placementKind := "remote",
    runGeneration := 1, stateRevision := 1, updatedAt := "2026-11-26T00:00:00Z"
  }
  let .ok () ← upsertMission store mRemSn | do closeCoreStore store; return 1
  let _ ← execParamQuery store.missionsDb
    ("CREATE TABLE IF NOT EXISTS remote_node_jobs (" ++
     "job_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL DEFAULT '', node_id TEXT NOT NULL DEFAULT '', " ++
     "state TEXT NOT NULL DEFAULT 'queued', payload_json TEXT NOT NULL DEFAULT '{}', " ++
     "created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');") #[]
  let _ ← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
     "VALUES('job-remote-sn','m-remote-sendnow','uruk','running','{}','2026-11-26T00:00:00Z','2026-11-26T00:00:00Z');") #[]
  discard <| enqueueStructuredFollowup store "core" "q-rem-1" "m-remote-sendnow" "first remote" "control" "2026-11-26T00:00:01Z"
  discard <| enqueueStructuredFollowup store "core" "q-rem-2" "m-remote-sendnow" "second remote" "control" "2026-11-26T00:00:02Z"
  let remSupSn ← newRemoteJobSupervisor appSt.cfg.jwtSecret
  let appStRem := { appSt with remoteSup? := some remSupSn }
  let remIntRaw := s!"POST /api/control/queue/q-rem-2/send-now?interrupt=true HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: 0\r\n\r\n".toUTF8
  let .ok remIntReq := parseRequest remIntRaw none | do closeCoreStore store; return 1
  let .ok remIntResp ← dispatchCoreRequest appStRem remIntReq nowSec | do closeCoreStore store; return 1
  let remIntText := String.fromUTF8! remIntResp.body
  if remIntResp.status != 200 || (remIntText.splitOn "\"promoted\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: remote interrupt send-now failed: {remIntResp.status} {remIntText}"
    return 1
  -- Give the async cancel task a brief window to persist durable `cancel_requested`
  IO.sleep 150
  let .ok (_, remQHead) ← sendTestHttp appStRem validJwt "GET" "/api/control/queue?mission_id=m-remote-sendnow" "" nowSec
    | do closeCoreStore store; return 1
  if !remQHead.startsWith "[{\"id\":\"q-rem-2\"" then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: remote interrupt send-now did not promote q-rem-2 to head: {remQHead}"
    return 1
  let remMetaRows ← execParamQuery store.missionsDb
    "SELECT status, COALESCE(run_generation,0), (SELECT state FROM remote_node_jobs WHERE job_id='job-remote-sn') FROM missions WHERE id='m-remote-sendnow';" #[]
  let .ok rmrs := remMetaRows | do closeCoreStore store; return 1
  if rmrs.size ≤ 1 || (rmrs[1]![0]?).getD "" != "active" || (rmrs[1]![1]?).getD "" != "2" ||
      !#["cancelled", "cancel_requested"].contains ((rmrs[1]![2]?).getD "") then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: remote interrupt send-now state mismatch: {repr rmrs}"
    return 1
  -- R18 FUP-01: collection DELETE clears the mission's whole waiting prefix while preserving job-bound rows.
  let clearQueueRaw := s!"DELETE /api/control/queue?mission_id=m-alpha HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok clearQueueReq := parseRequest clearQueueRaw none | do closeCoreStore store; return 1
  let .ok clearQueueResp ← dispatchCoreRequest appSt clearQueueReq nowSec | do closeCoreStore store; return 1
  let clearQueueText := String.fromUTF8! clearQueueResp.body
  if clearQueueResp.status != 200 || (clearQueueText.splitOn "\"cancelled\":2").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: collection queue DELETE returned {clearQueueResp.status}: {clearQueueText}"
    return 1
  -- Job-bound row q-2 must remain untouched and refuse item DELETE with 409 (`FUP-01`).
  let delBoundRaw := s!"DELETE /api/control/queue/q-2 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok delBoundReq := parseRequest delBoundRaw none | do closeCoreStore store; return 1
  let .ok delBoundResp ← dispatchCoreRequest appSt delBoundReq nowSec | do closeCoreStore store; return 1
  if delBoundResp.status != 409 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: job-bound DELETE returned {delBoundResp.status}, expected 409"
    return 1

  -- 6b. Phase R2-B & R2-C regressions (`SM-01`, `SM-02`, `SM-08`, `SM-12`)
  -- SM-01: fail-closed persistent DB open (rejects `:memory:`, `mode=memory`, and non-directory file collisions)
  if (← openSqliteDb ":memory:" missionsSchemaSql).isOk ||
     (← openSqliteDb "file:memdb1?mode=memory" missionsSchemaSql).isOk ||
     (← openCoreStore ":memory:").isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: openSqliteDb/openCoreStore permitted memory fallback"
    return 1
  let blockedRoot := s!"{tmpRoot}/not-a-directory"
  IO.FS.writeFile blockedRoot "file-blocking-dir"
  if (← openCoreStore blockedRoot).isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: openCoreStore succeeded on file-blocked root"
    return 1

  -- SM-01: `mission_terminal_evidence` join in `listMissionsJson` + unified `GET /api/control/missions/:id/health`
  let .ok () ← upsertTerminalEvidence store {
    missionId := "m-alpha"
    terminalReason := "completed_verified"
    summary := "all checks green"
    artifactRef := "sha256:deadbeef"
    verified := true
    recordedAt := "2026-11-06T00:02:00Z"
  } | do closeCoreStore store; return 1
  let .ok rev2 ← commitTransitionWithIntents store "m-alpha" 1 1 1 1 1
      "completed" "readonly" "client" "" "" 16 "2026-11-06T00:03:00Z"
      #[{ effectId := "eff-r2c-1", intentKind := "notify_completion", payloadJson := "{\"ok\":true}", attemptEpoch := 1 }]
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: commitTransitionWithIntents failed"; return 1
  if rev2 != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: expected state_revision=2, got {rev2}"
    return 1
  -- SM-02: stale `expectedRev` CAS update and contradictory authority tags MUST be rejected!
  let staleCas ← commitTransitionWithIntents store "m-alpha" 1 1 1 1 1
      "completed" "writer" "managed" "m-beta" "" 0 "2026-11-06T00:04:00Z" #[]
  if staleCas.isOk || (classifyAuthorityMode none #["pr-writer", "pr-readonly"] false).isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: stale CAS or contradictory tags were not rejected"
    return 1
  -- R2-C outbox StickyFence: Claim -> MarkUncertain blocks fresh Claim/Accept until Reconcile!
  let .ok (phClaim, _) ← transitionOutboxEffect store "eff-r2c-1" 1 1 1 "t1"
    | do closeCoreStore store; return 1
  let .ok (phUnc, _) ← transitionOutboxEffect store "eff-r2c-1" 4 1 1 "t2"
    | do closeCoreStore store; return 1
  let retryOnUncertain ← transitionOutboxEffect store "eff-r2c-1" 1 1 1 "t3"
  let acceptOnUncertain ← transitionOutboxEffect store "eff-r2c-1" 2 1 1 "t3"
  let .ok (phRec, _) ← transitionOutboxEffect store "eff-r2c-1" 5 1 1 "t4"
    | do closeCoreStore store; return 1
  if phClaim != 1 || phUnc != 4 || retryOnUncertain.isOk || acceptOnUncertain.isOk || phRec != 5 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: outbox StickyFence transition invariant violated"
    return 1

  let .ok listJoined ← listMissionsJson store | do closeCoreStore store; return 1
  if (listJoined.splitOn "\"artifact_ref\":\"sha256:deadbeef\"").length != 2 ||
     (listJoined.splitOn "\"health_verdict\":\"completed\"").length != 2 ||
     (listJoined.splitOn "\"authority_mode\":\"readonly\"").length != 2 ||
     (listJoined.splitOn "\"reserved_disk_gib\":16").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: listMissionsJson terminal_evidence/typed columns missing: {listJoined}"
    return 1
  let healthRaw := s!"GET /api/control/missions/m-alpha/health HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok healthReq := parseRequest healthRaw none | do closeCoreStore store; return 1
  let .ok healthResp ← dispatchCoreRequest appSt healthReq nowSec | do closeCoreStore store; return 1
  let healthStr := String.fromUTF8! healthResp.body
  if healthResp.status != 200 || (healthStr.splitOn "\"health_verdict\":\"completed\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: GET /api/control/missions/m-alpha/health mismatch: {healthStr}"
    return 1

  -- SM-08: two-phase cross-DB track/repo lease reservation + conflict rejection + crash recovery
  let .ok () ← upsertMission store {
    id := "m-w1", title := "Writer 1", status := "active", backend := "opencode",
    modelOverride := "", workingDirectory := tmpRoot, project := "orb", updatedAt := "t1"
  } | do closeCoreStore store; return 1
  let .ok () ← upsertMission store {
    id := "m-w2", title := "Writer 2", status := "active", backend := "opencode",
    modelOverride := "", workingDirectory := tmpRoot, project := "orb", updatedAt := "t1"
  } | do closeCoreStore store; return 1
  let .ok () ← acquireDispatchTrackLease store {
    reservationId := "rsv-w1", missionId := "m-w1", projectSlug := "orb",
    track := "r2-track", repo := "Th0rgal/orb", authorityMode := "writer",
    reservedDiskGib := 8, nowAt := "t1"
  } | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: first writer lease rejected"; return 1
  let dupWriter ← acquireDispatchTrackLease store {
    reservationId := "rsv-w2", missionId := "m-w2", projectSlug := "orb",
    track := "r2-track", repo := "Th0rgal/orb", authorityMode := "writer",
    reservedDiskGib := 4, nowAt := "t2"
  }
  if dupWriter.isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: conflicting track writer lease was not rejected"
    return 1
  -- Cross-track writer on the SAME repo MUST also be rejected (`verifyRepoDisjoint`)!
  let sameRepoOtherTrack ← acquireDispatchTrackLease store {
    reservationId := "rsv-w2-repo", missionId := "m-w2", projectSlug := "orb",
    track := "different-track", repo := "Th0rgal/orb", authorityMode := "writer",
    reservedDiskGib := 2, nowAt := "t2b"
  }
  if sameRepoOtherTrack.isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: cross-track same-repo writer lease was not rejected"
    return 1
  let .ok () ← releaseDispatchTrackLease store "rsv-w1" "t3" | do closeCoreStore store; return 1
  -- Simulate same-boot Phase-3 failure (intent `preparing`, projects row `active` at boot 1)
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO dispatch_lease_intents(reservation_id,mission_id,project_slug,track,repo,authority_mode,reserved_disk_gib,phase,boot_epoch,created_at,updated_at) VALUES('rsv-sameboot','m-w2','orb','r2-track','Th0rgal/orb','writer',6,'preparing',1,'t3b','t3b');" #[]
  let _ ← execParamQuery store.projectsDb
    "INSERT INTO project_track_leases(project_slug,track,reservation_id,mission_id,repo,authority_mode,phase,boot_epoch,updated_at) VALUES('orb','r2-track','rsv-sameboot','m-w2','Th0rgal/orb','writer','active',1,'t3b');" #[]
  let .ok () ← recoverDispatchLeases store.missionsDb store.projectsDb 1
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: same-boot recoverDispatchLeases failed"; return 1
  -- Simulate mid-flight crash leaving `preparing` rows in both `missions.db` and `projects.db`
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO dispatch_lease_intents(reservation_id,mission_id,project_slug,track,repo,authority_mode,reserved_disk_gib,phase,boot_epoch,created_at,updated_at) VALUES('rsv-crash','m-w2','orb','r2-track','Th0rgal/orb','writer',12,'preparing',1,'t4','t4');" #[]
  let _ ← execParamQuery store.projectsDb
    "INSERT INTO project_track_leases(project_slug,track,reservation_id,mission_id,repo,authority_mode,phase,boot_epoch,updated_at) VALUES('orb','r2-track','rsv-crash','m-w2','Th0rgal/orb','writer','preparing',1,'t4');" #[]
  let .ok () ← recoverDispatchLeases store.missionsDb store.projectsDb 2
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: recoverDispatchLeases failed"; return 1
  -- After startup recovery on boot 2, `m-w1` can acquire `r2-track` immediately without waiting 6h TTL!
  let .ok () ← acquireDispatchTrackLease store {
    reservationId := "rsv-post-crash", missionId := "m-w1", projectSlug := "orb",
    track := "r2-track", repo := "Th0rgal/orb", authorityMode := "writer",
    reservedDiskGib := 4, bootEpoch := 2, nowAt := "t5"
  } | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: post-crash lease acquisition blocked"; return 1
  if (← runR2bRound2Extras store appSt validJwt fixtureAdminId nowSec) != 0 then return 1

  -- SM-12: pre-effect in-flight idempotency reservation + committed `2xx` > 512 KiB `committed_oversize` sentinel
  let .ok .Claimed ← claimIdempotencySlot store "missions_create" "idem-inflight-1" "t5"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: claimIdempotencySlot initial claim failed"; return 1
  let .ok .InFlight ← claimIdempotencySlot store "missions_create" "idem-inflight-1" "t5"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: concurrent claimIdempotencySlot did not return InFlight"; return 1
  let .ok _ ← recordOrReplayIdempotency store "missions_create" "idem-inflight-1" 201 "{\"id\":\"m-idem-1\"}" "t5"
    | do closeCoreStore store; return 1
  let .ok (.Replayed repRec) ← claimIdempotencySlot store "missions_create" "idem-inflight-1" "t6"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: finalized slot did not replay"; return 1
  if repRec.statusCode != 201 || repRec.bodyJson != "{\"id\":\"m-idem-1\"}" then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: finalized slot replay mismatch"
    return 1
  -- A refusal keeps its answer for a short window (a transport retry gets it back and repeats
  -- no work); afterwards the same key starts a fresh attempt, as a person retrying a draft does.
  let refusalBody := "{\"error\":\"antigravity_vpn_unavailable:airvpn_device_in_use\"}"
  let .ok .Claimed ← claimIdempotencySlot store "missions_create" "idem-refused-1" "1000"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: refusal fixture claim failed"; return 1
  let .ok () ← refuseIdempotencySlot store "missions_create" "idem-refused-1" 409 refusalBody "1002"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: refuseIdempotencySlot failed"; return 1
  let .ok (.Replayed refusedRec) ← claimIdempotencySlot store "missions_create" "idem-refused-1" "1003"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: fresh refusal did not replay"; return 1
  let .ok .Claimed ← claimIdempotencySlot store "missions_create" "idem-refused-1" s!"{1002 + idempotencyRefusalReplaySecs}"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: expired refusal did not release its key"; return 1
  let .ok .InFlight ← claimIdempotencySlot store "missions_create" "idem-refused-1" "1013"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: re-claimed refusal key is not in flight"; return 1
  let .ok () ← abortIdempotencySlot store "missions_create" "idem-refused-1"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: abort of a re-claimed key failed"; return 1
  let .ok () ← refuseIdempotencySlot store "missions_create" "idem-refused-1" 409 refusalBody "1014"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: refusal without a reservation errored"; return 1
  let .ok .Claimed ← claimIdempotencySlot store "missions_create" "idem-refused-1" "1014"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: a refusal without a reservation must write nothing"; return 1
  if refusedRec.statusCode != 409 || refusedRec.bodyJson != refusalBody ||
     !idempotencyRefusalFresh "1002" "1002" || idempotencyRefusalFresh "1002" "1001" ||
     idempotencyRefusalFresh "t5" "1003" || idempotencyRefusalFresh "1002" "2026-11-30T11:43:34Z" then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: refusal replay window invariant violated"
    return 1
  let bigPayload := "{\"blob\":\"" ++ String.ofList (List.replicate 530000 'x') ++ "\"}"
  let .ok over1 ← recordOrReplayIdempotency store "missions_create" "idem-oversize-1" 201 bigPayload "t5"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: oversize idempotency write failed"; return 1
  let .ok over2 ← recordOrReplayIdempotency store "missions_create" "idem-oversize-1" 201 "{\"second\":\"mutation\"}" "t6"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: oversize idempotency replay failed"; return 1
  if !over1.committedOversize || over1.replayed || !over2.committedOversize || !over2.replayed ||
     over1.statusCode != 201 || over2.statusCode != 201 || over1.bodyJson != over2.bodyJson ||
     (over2.bodyJson.splitOn "\"committed_oversize\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-12 committed_oversize sentinel invariant violated: {over2.bodyJson}"
    return 1

  if (← runCustomProviderRateLimitTests store appSt validJwt nowSec) != 0 then return 1
  if (← runFastMemoryBrokerTests store appSt validJwt nowSec) != 0 then return 1
  if (← runCloudHandoffTests tmpRoot store appSt validJwt fixtureAdminId nowSec) != 0 then return 1
  if (← runCyberAndSkillDeliveryTests tmpRoot store appSt validJwt fixtureAdminId nowSec) != 0 then return 1
  if (← runR4cHarnessSessionTests store tmpRoot) != 0 then
    closeCoreStore store
    return 1
  if (← runR3cdQueueAndContinuationTests store appSt validJwt fixtureAdminId nowSec) != 0 then return 1
  if (← runR3cdRound3BlockerTests store appSt validJwt fixtureAdminId nowSec) != 0 then return 1
  if (← runR3cdReviewFixTests store appSt validJwt fixtureAdminId nowSec) != 0 then return 1
  if (← runPostCrashAndReconcileExtras store tmpRoot) != 0 then return 1
  IO.FS.removeDirAll tmpRoot

  -- 7. Host evidence suite (`85/85` host tests) + R3-A / R4-A / R5-A composition gates
  if (← runLifecycleCompositionTests) != 0 then return 1
  if (← runHarnessCloudCompositionTests) != 0 then return 1
  if (← runManagedNodeCompositionTests) != 0 then return 1
  if (← do
    let base := OrbCore.RunCoordinator.fresh "m-r3b" 7
    let .ok supMarked := OrbCore.RunCoordinator.markSuperseded base 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator markSuperseded failed"; return 1
    if (OrbCore.RunCoordinator.startRun supMarked 7 1).isOk ||
       (OrbCore.RunCoordinator.startRun base 6 1).isOk then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator admitted superseded or stale owner"
      return 1
    let .ok claimed := OrbCore.RunCoordinator.startRun base 7 1
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator failed initial claim"; return 1
    if claimed.missionPhase != 1 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator claim did not step mission to active"
      return 1
    let .ok running := OrbCore.RunCoordinator.confirmSpawned claimed 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator failed spawn confirm"; return 1
    let busy := OrbCore.RunCoordinator.pushReceipt
      (OrbCore.RunCoordinator.noteToolCall running "call-live" "bash")
      { toolName := "finish", ok := false, messageId := "msg-sup", missionId := "m-r3b" }
    let .ok supBusy := OrbCore.RunCoordinator.markSuperseded busy 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator supersede during tools failed"; return 1
    if supBusy.ownerSuperseded == 0 ||
       OrbCore.RunCoordinator.liveToolCount supBusy.activeToolCalls != 1 ||
       supBusy.pendingReceipts.size != 1 ||
       supBusy.crashTombstones != 0 || supBusy.runPhase != 2 ||
       (OrbCore.RunCoordinator.enterToolDrain supBusy 7).isOk ||
       (OrbCore.RunCoordinator.reconcileMissingToolResult supBusy 7).isOk ||
       (OrbCore.RunCoordinator.failTurn supBusy 7).isOk then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator supersede wiped or kept admitting in-flight calls"
      return 1
    if (OrbCore.RunCoordinator.completeTurn running 7).isOk then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator completed without structured receipt"
      return 1
    let badId := OrbCore.RunCoordinator.pushReceipt running
      { toolName := "finish", ok := true, messageId := "m-r3b", missionId := "m-r3b" }
    if badId.pendingReceipts.size != 0 || (OrbCore.RunCoordinator.completeTurn badId 7).isOk then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator accepted messageId == missionId"
      return 1
    let notOk := OrbCore.RunCoordinator.pushReceipt running
      { toolName := "finish", ok := false, messageId := "msg-fail", missionId := "m-r3b" }
    if (OrbCore.RunCoordinator.completeTurn notOk 7).isOk then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator completeTurn accepted ok = false"
      return 1
    let .ok (failedRec, failRecPoll) := OrbCore.RunCoordinator.failTurn notOk 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator failTurn on ok = false receipt failed"; return 1
    if failedRec.runPhase != 5 || failedRec.missionPhase != 6 ||
       failRecPoll.ok || failRecPoll.messageId != "msg-fail" || failRecPoll.messageId == failedRec.missionId then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator ok = false receipt did not surface on failTurn"
      return 1
    let busyNoRec := OrbCore.RunCoordinator.noteToolCall running "call-live-2" "bash"
    let .ok (failedSt, failPoll) := OrbCore.RunCoordinator.failTurn busyNoRec 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator failTurn with live tools failed"; return 1
    if failedSt.runPhase != 5 || failedSt.missionPhase != 6 ||
       OrbCore.RunCoordinator.liveToolCount failedSt.activeToolCalls != 0 ||
       failedSt.activeToolCalls.size != 1 || failedSt.crashTombstones != 1 ||
       failPoll.messageId != "" || failPoll.messageId == "m-r3b" then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator failTurn without receipt dropped live tools or leaked missionId"
      return 1
    let .ok (abortedSt, abortPoll) := OrbCore.RunCoordinator.abortTurn busyNoRec 7 true
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator abortTurn with live tools failed"; return 1
    if abortedSt.runPhase != 6 || abortedSt.missionPhase != 7 ||
       OrbCore.RunCoordinator.liveToolCount abortedSt.activeToolCalls != 0 ||
       abortedSt.activeToolCalls.size != 1 || abortedSt.crashTombstones != 1 ||
       abortPoll.messageId != "" || abortPoll.messageId == abortedSt.missionId then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator abortTurn dropped live tools without a tombstone"
      return 1
    let twoCalls := OrbCore.RunCoordinator.noteToolCall
      (OrbCore.RunCoordinator.noteToolCall running "call-1" "bash") "call-2" "read"
    let .ok draining := OrbCore.RunCoordinator.enterToolDrain twoCalls 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator failed enterToolDrain"; return 1
    let cleared := (OrbCore.RunCoordinator.finishToolCall draining "call-1") |>
      (OrbCore.RunCoordinator.finishToolCall · "call-2")
    let .ok drained := OrbCore.RunCoordinator.finishDrainedTools cleared 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator normal drain did not exit"; return 1
    if drained.runPhase != 2 || drained.crashTombstones != 0 ||
       OrbCore.RunCoordinator.liveToolCount drained.activeToolCalls != 0 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator normal drain recorded a crash tombstone"
      return 1
    let .ok recRun := OrbCore.RunCoordinator.reconcileMissingToolResult twoCalls 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator reconcile from running failed"; return 1
    let .ok recDrain := OrbCore.RunCoordinator.reconcileMissingToolResult draining 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator reconcile from drainingTools failed"; return 1
    let .ok recAgain := OrbCore.RunCoordinator.reconcileMissingToolResult recDrain 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator second reconcile failed"; return 1
    let proj := OrbCore.RunCoordinator.projectControl recAgain
    if recRun.runPhase != 2 || recDrain.runPhase != 2 || recRun != recDrain || recDrain != recAgain ||
       proj.activeToolCalls != 0 || proj.crashTombstones != 2 || recDrain.activeToolCalls.size != 2 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator missing ToolResult reconcile not zero/idempotent"
      return 1
    let withRec := OrbCore.RunCoordinator.pushReceipt recDrain
      { toolName := "finish", ok := true, messageId := "msg-42", missionId := "m-r3b" }
    let .ok (done, poll) := OrbCore.RunCoordinator.completeTurn withRec 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator completeTurn with receipt failed"; return 1
    if !poll.completed || !poll.ok || poll.messageId != "msg-42" || poll.messageId == done.missionId ||
       done.runPhase != 4 || done.missionPhase != 5 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator completion poll mismatch"
      return 1
    if (OrbCore.RunCoordinator.claimNextGeneration done 7 1).isOk ||
       (OrbCore.RunCoordinator.claimNextGeneration done 7 2).isOk ||
       (OrbCore.RunCoordinator.confirmSpawned done 7).isOk ||
       done.missionPhase != 5 || done.runPhase != 4 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator reopened completed terminal mission"
      return 1
    let .ok (parkedDone, parkedPoll) := OrbCore.RunCoordinator.completeTurn withRec 7 (parkMission := true)
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator completeTurn (parkMission := true) failed"; return 1
    if !parkedPoll.completed || parkedDone.runPhase != 4 || parkedDone.missionPhase != 0 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator parked turn state mismatch"
      return 1
    if (OrbCore.RunCoordinator.claimNextGeneration parkedDone 7 1).isOk ||
       (OrbCore.RunCoordinator.confirmSpawned parkedDone 7).isOk then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator re-entered running without incremented generation"
      return 1
    let .ok nextClaim := OrbCore.RunCoordinator.claimNextGeneration parkedDone 7 2
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator rejected generation + 1 on parked mission"; return 1
    let .ok nextRun := OrbCore.RunCoordinator.confirmSpawned nextClaim 7
      | do IO.eprintln "[orb-core-test] FAIL: RunCoordinator rejected confirm on generation + 1"; return 1
    if nextRun.runPhase != 2 || nextRun.runGeneration != 2 || nextRun.missionPhase != 1 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator generation + 1 state mismatch"
      return 1
    let abortClaimRes := OrbCore.RunCoordinator.claimNextGeneration abortedSt 7 2
    let failClaimRes := OrbCore.RunCoordinator.claimNextGeneration failedSt 7 2
    if abortClaimRes.isOk || failClaimRes.isOk || abortedSt.missionPhase != 7 || abortedSt.runPhase != 6 ||
       failedSt.missionPhase != 6 || failedSt.runPhase != 5 then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator reopened cancelled or failed terminal mission"
      return 1
    let isOutOfDomain {α : Type} : Except String α → Bool
      | .error "phase_out_of_domain" => true
      | _ => false
    let corruptMission := { base with missionPhase := 99 }
    let corruptRun := { running with runPhase := 99 }
    if !isOutOfDomain (OrbCore.RunCoordinator.startRun corruptMission 7 1) ||
       !isOutOfDomain (OrbCore.RunCoordinator.markSuperseded corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.confirmSpawned corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.enterToolDrain corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.finishDrainedTools corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.reconcileMissingToolResult corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.completeTurn corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.failTurn corruptMission 7) ||
       !isOutOfDomain (OrbCore.RunCoordinator.abortTurn corruptMission 7 true) ||
       !isOutOfDomain (OrbCore.RunCoordinator.claimNextGeneration corruptMission 7 1) ||
       !isOutOfDomain (OrbCore.RunCoordinator.startRun corruptRun 7 2) ||
       !isOutOfDomain (OrbCore.RunCoordinator.markSuperseded corruptRun 7) ||
       OrbCore.RunCoordinator.noteToolCall corruptMission "c-bad" "bash" != corruptMission ||
       OrbCore.RunCoordinator.finishToolCall corruptMission "c-bad" != corruptMission ||
       OrbCore.RunCoordinator.pushReceipt corruptMission
         { toolName := "finish", ok := true, messageId := "msg-bad", missionId := "m-r3b" } != corruptMission ||
       OrbCore.RunCoordinator.noteToolCall corruptRun "c-bad" "bash" != corruptRun ||
       OrbCore.RunCoordinator.finishToolCall corruptRun "c-bad" != corruptRun ||
       OrbCore.RunCoordinator.pushReceipt corruptRun
         { toolName := "finish", ok := true, messageId := "msg-bad", missionId := "m-r3b" } != corruptRun then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator accepted out-of-domain phase code"
      return 1
    let supAfterNote := OrbCore.RunCoordinator.noteToolCall supBusy "call-after-sup" "bash"
    let supAfterFinish := OrbCore.RunCoordinator.finishToolCall supBusy "call-live"
    let supAfterReceipt := OrbCore.RunCoordinator.pushReceipt supBusy
      { toolName := "finish", ok := true, messageId := "msg-after-sup", missionId := "m-r3b" }
    let termAfterNote := OrbCore.RunCoordinator.noteToolCall done "call-after-done" "bash"
    let termAfterReceipt := OrbCore.RunCoordinator.pushReceipt done
      { toolName := "finish", ok := true, messageId := "msg-after-done", missionId := "m-r3b" }
    if supAfterNote.activeToolCalls != supBusy.activeToolCalls ||
       supAfterFinish.activeToolCalls != supBusy.activeToolCalls ||
       supAfterReceipt.pendingReceipts != supBusy.pendingReceipts ||
       termAfterNote.activeToolCalls != done.activeToolCalls ||
       termAfterReceipt.pendingReceipts != done.pendingReceipts then
      IO.eprintln "[orb-core-test] FAIL: RunCoordinator mutated activeToolCalls or pendingReceipts while superseded or terminal"
      return 1
    pure (0 : UInt32)) != 0 then return 1
  if (← do
    -- R4-B (`SM-14`): Grok prose-invariance, Hermes split cursor + approval + SSE replay,
    -- Cursor Cloud follow-up `SubmissionUncertain` reconciliation, cancel-receipt fence, and SQLite CAS.
    let grok0 := freshCloudTurn "m-grok" 0 .grok
    let (grokSub, grokSubEffs) := beginSubmit grok0 1 1000 1000
    let (grokRej, _) := rejectPreCommit grokSub .reconnectRequired 1010
    let (grokSub2, _) := beginSubmit grokRej 2 1020 1020
    let (grokRun, _) := confirmAccepted grokSub2 9001 0 1030
    let (grokCancReq, _) := requestCancel grokRun 1040
    let proseSamples : Array String := #[
      "", "reconnect_required", "Cancellation sent...", " localized: connexion requise / annulation envoyée "
    ]
    let evSamples : Array Orb.HarnessCloud.CloudTurnSliceEvent := #[
      { opCode := 0, hasTerminationReceipt := 0, hasCompletionReceipt := 0, operatorConfirmedNotDelivered := 0,
        approvalResolved := 0, proposedAttemptId := 3, reqProviderTurnId := 0, reqEventCursor := 0,
        reqApprovalReqId := 0, reqSubmittedAtMs := 2000, nowMs := 2000 },
      { opCode := 1, hasTerminationReceipt := 0, hasCompletionReceipt := 0, operatorConfirmedNotDelivered := 0,
        approvalResolved := 0, proposedAttemptId := 2, reqProviderTurnId := 9002, reqEventCursor := 4,
        reqApprovalReqId := 0, reqSubmittedAtMs := 0, nowMs := 2010 },
      { opCode := 8, hasTerminationReceipt := 0, hasCompletionReceipt := 0, operatorConfirmedNotDelivered := 0,
        approvalResolved := 0, proposedAttemptId := 2, reqProviderTurnId := 0, reqEventCursor := 0,
        reqApprovalReqId := 0, reqSubmittedAtMs := 0, nowMs := 2020 },
      { opCode := 9, hasTerminationReceipt := 0, hasCompletionReceipt := 0, operatorConfirmedNotDelivered := 0,
        approvalResolved := 0, proposedAttemptId := 2, reqProviderTurnId := 0, reqEventCursor := 0,
        reqApprovalReqId := 0, reqSubmittedAtMs := 0, nowMs := 2030 },
      { opCode := 9, hasTerminationReceipt := 1, hasCompletionReceipt := 0, operatorConfirmedNotDelivered := 0,
        approvalResolved := 0, proposedAttemptId := 2, reqProviderTurnId := 0, reqEventCursor := 0,
        reqApprovalReqId := 0, reqSubmittedAtMs := 0, nowMs := 2040 }
    ]
    for stSample in #[grok0, grokSub, grokRej, grokRun, grokCancReq] do
      for evSample in evSamples do
        for prose in proseSamples do
          if !detailIsInert stSample evSample prose then
            IO.eprintln "[orb-core-test] FAIL: Grok CloudTurnState transition branched on detail prose"
            return 1
    if grokSubEffs.isEmpty || grokRej.errorKind != .reconnectRequired || grokRej.phase != .queued ||
       grokRun.errorKind != .none || grokCancReq.cancel != .requested || grokCancReq.phase != .cancelRequested then
      IO.eprintln "[orb-core-test] FAIL: Grok typed SubmissionErrorKind / CancelState transition mismatch"
      return 1
    -- CancelRequested refuses Terminal without termination receipt (`hasTerminationReceipt == 0`), admits with `1`, and Terminal is sticky
    let (noReceiptSt, noReceiptEffs) := stepCloudTurn grokCancReq {
      opCode := 9, hasTerminationReceipt := 0, hasCompletionReceipt := 0, operatorConfirmedNotDelivered := 0,
      approvalResolved := 0, proposedAttemptId := 2, reqProviderTurnId := 0, reqEventCursor := 0,
      reqApprovalReqId := 0, reqSubmittedAtMs := 0, nowMs := 1050
    }
    if noReceiptEffs != [] || noReceiptSt != grokCancReq || noReceiptSt.phase != .cancelRequested then
      IO.eprintln "[orb-core-test] FAIL: CancelRequested entered Terminal without termination receipt"
      return 1
    let (grokTerm, grokTermEffs) := finalizeCancelReceipt grokCancReq 1060
    let (afterTerm, afterTermEffs) := beginSubmit grokTerm 3 1070 1070
    if grokTerm.phase != .terminal || grokTerm.cancel != .confirmedReceipt || grokTermEffs.isEmpty ||
       afterTerm != grokTerm || !afterTermEffs.isEmpty then
      IO.eprintln "[orb-core-test] FAIL: CloudTurnState cancel receipt finalization or terminal sticky fence broken"
      return 1

    -- Hermes: split `(submittedAtMs?, eventCursor?)`, typed `WaitingApproval`, and duplicate/reordered/dropped SSE replay
    let h0 := freshCloudTurn "m-hermes" 1 .hermes
    let (hSub, _) := beginSubmit h0 1 1700000123456 1700000123456
    let (hRun, _) := confirmAccepted hSub 501 0 1700000123500
    if hRun.submittedAtMs? != some 1700000123456 || hRun.eventCursor? != none then
      IO.eprintln "[orb-core-test] FAIL: Hermes initial (submittedAtMs?, eventCursor?) split state mismatch"
      return 1
    let hermesTrace :=
      "id: 2\nevent: text_delta\ndata: {\"delta\":\"Alpha \"}\n\n" ++
      "id: 2\nevent: text_delta\ndata: {\"delta\":\"DUP\"}\n\n" ++
      "id: 1\nevent: text_delta\ndata: {\"delta\":\"REORDERED-STALE\"}\n\n" ++
      "id: 5\nevent: waiting_approval\ndata: {\"request\":{\"request_id\":77,\"command\":\"git push\",\"choices\":[\"allow\",\"deny\"]}}\n\n" ++
      "id: 4\nevent: text_delta\ndata: {\"delta\":\"LATE-4\"}\n\n" ++
      "id: 8\nevent: approval_resolved\ndata: {\"status\":\"resumed\"}\n\n" ++
      "id: 11\nevent: text_delta\ndata: {\"delta\":\"Omega\"}\n\n" ++
      "id: 12\nevent: completed\ndata: {\"status\":\"completed\"}\n\n" ++
      "id: 13\nevent: text_delta\ndata: {\"delta\":\"POST-TERMINAL\"}\n\n"
    let approvalChunk :=
      "id: 2\nevent: text_delta\ndata: {\"delta\":\"Alpha \"}\n\n" ++
      "id: 5\nevent: waiting_approval\ndata: {\"request\":{\"request_id\":77,\"command\":\"git push\",\"choices\":[\"allow\",\"deny\"]}}\n\n"
    let (hSseMid, hTurnMid, _, _) := stepHermesTurnChunk {} hRun approvalChunk 1700000124000
    let expectedApproval : CloudApprovalRequest := { reqId := 77, command := "git push", choices := #["allow", "deny"] }
     if hTurnMid.phase != .waitingApproval || hTurnMid.approval? != some expectedApproval ||
       hTurnMid.approvalReqId != 77 || hTurnMid.submittedAtMs? != some 1700000123456 ||
       hTurnMid.eventCursor? != some 5 || hTurnMid.stateRevision != hRun.stateRevision + 1 ||
       hSseMid.eventCursor? != some 5 || hSseMid.submittedAtMs? != some 1700000123456 then
      IO.eprintln "[orb-core-test] FAIL: Hermes typed WaitingApproval or split cursor/timestamp corrupted"
      return 1
    let (hSseDone, hTurnDone, hEvs, _) := stepHermesTurnChunk {} hRun hermesTrace 1700000125000
     if hSseDone.accumulatedText != "Alpha Omega" || hSseDone.eventCursor? != some 12 ||
       hSseDone.submittedAtMs? != some 1700000123456 || hTurnDone.phase != .terminal ||
       hTurnDone.approval? != none || hTurnDone.approvalReqId != 0 ||
       hTurnDone.eventCursor? != some 12 || hTurnDone.submittedAtMs? != some 1700000123456 ||
       hTurnDone.stateRevision != hRun.stateRevision + 1 ||
       hEvs.size != 5 then
      IO.eprintln s!"[orb-core-test] FAIL: Hermes duplicate/reordered/dropped SSE trace mismatch: text={hSseDone.accumulatedText} evs={hEvs.size}"
      return 1

    -- Cursor Cloud follow-up timeout -> `uncertain` -> blocked fresh retry -> `inspectProviderTurns` + `bindExistingTurn`
    -- AND `confirmNotDeliveredRetry` -> fresh `attemptId + 1`
    let c0 := freshCloudTurn "m-cursor" 2 .cursorCloud
    let (cSub, _) := beginSubmit c0 10 5000 5000
    let (cUnc, cUncEffs) := markUncertain cSub 5500
    let (cBlockedSame, cBlockedSameEffs) := beginSubmit cUnc 10 5600 5600
    let (cBlockedNext, cBlockedNextEffs) := beginSubmit cUnc 11 5600 5600
    if cUnc.phase != .uncertain || cUnc.errorKind != .transportTimeout || cUncEffs.isEmpty ||
       cBlockedSame != cUnc || !cBlockedSameEffs.isEmpty ||
       cBlockedNext != cUnc || !cBlockedNextEffs.isEmpty then
      IO.eprintln "[orb-core-test] FAIL: Cursor Cloud uncertain turn failed to fence fresh submission"
      return 1
    let obsMiss := inspectProviderTurns cUnc #[{ providerTurnId := 888, attemptId := 9, submittedAtMs := 5000 }]
    let obsHit := inspectProviderTurns cUnc #[
      { providerTurnId := 888, attemptId := 9, submittedAtMs := 5000 },
      { providerTurnId := 999, attemptId := 10, submittedAtMs := 5000 }
    ]
    if obsMiss != .none || obsHit != .matched 999 || cUnc.phase != .uncertain then
      IO.eprintln "[orb-core-test] FAIL: inspectProviderTurns did not match durable attempt handle cleanly"
      return 1
    let (cBound, cBoundEffs) := bindExistingTurn cUnc 999 3 5700
    if cBound.phase != .running || cBound.providerTurnId != 999 || cBound.eventCursor? != some 3 ||
       cBound.errorKind != .none || cBound.lastAttemptId != 10 || cBoundEffs.isEmpty then
      IO.eprintln "[orb-core-test] FAIL: bindExistingTurn did not reconcile uncertain turn to running"
      return 1
    let (cRequeued, cRequeuedEffs) := confirmNotDeliveredRetry cUnc 5700
    let (cDupAttempt, cDupEffs) := beginSubmit cRequeued 10 5800 5800
    let (cRetryOk, cRetryEffs) := beginSubmit cRequeued 11 5800 5800
    if cRequeued.phase != .queued || cRequeued.errorKind != .none || cRequeuedEffs.isEmpty ||
       cDupAttempt != cRequeued || !cDupEffs.isEmpty ||
       cRetryOk.phase != .submitting || cRetryOk.lastAttemptId != 11 ||
       cRetryOk.submittedAtMs? != some 5800 || cRetryEffs.isEmpty then
      IO.eprintln "[orb-core-test] FAIL: confirmNotDeliveredRetry / attemptId+1 recovery failed"
      return 1

     -- Cancel receipt preserves the cursor and counts as one revision, including from waitingApproval.
     let (hCancReq, _) := requestCancel hTurnMid 1700000124100
     let (hCancKept, hCancKeptEffs) := applyHermesEventToTurn hCancReq (.cancelled 0) 1700000124200
     let (hCancDone, hCancEffs) := applyHermesEventToTurn hCancReq (.cancelled 9) 1700000124300
     let (hCancFromWait, hCancFromWaitEffs) := applyHermesEventToTurn hTurnMid (.cancelled 9) 1700000124400
     let (hSubCanc, hSubCancEffs) := applyHermesEventToTurn hSub (.cancelled 4) 1700000124500
     let (hUncCanc, hUncCancEffs) := applyHermesEventToTurn cUnc (.cancelled 4) 1700000124600
     if hCancKeptEffs.isEmpty || hCancKept.phase != .terminal || hCancKept.eventCursor? != some 5 ||
        hCancKept.stateRevision != hCancReq.stateRevision + 1 ||
        hCancEffs.isEmpty || hCancDone.phase != .terminal || hCancDone.cancel != .confirmedReceipt ||
        hCancDone.eventCursor? != some 9 || hCancDone.stateRevision != hCancReq.stateRevision + 1 ||
        hCancFromWaitEffs.isEmpty || hCancFromWait.phase != .terminal ||
        hCancFromWait.eventCursor? != some 9 || hCancFromWait.approval? != none ||
        hCancFromWait.stateRevision != hTurnMid.stateRevision + 1 ||
        !hSubCancEffs.isEmpty || hSubCanc != hSub ||
        !hUncCancEffs.isEmpty || hUncCanc != cUnc then
       IO.eprintln "[orb-core-test] FAIL: Hermes cancel receipt cursor or single-revision fence broken"
       return 1
     let (zeroReq, zeroReqEffs) := awaitApproval hRun { reqId := 0, command := "nope" } 1700000124700
     if !zeroReqEffs.isEmpty || zeroReq != hRun then
       IO.eprintln "[orb-core-test] FAIL: awaitApproval accepted reqId 0"
       return 1

     -- SQLite crash-durable `cloud_turn_states` persistence + CAS revision conflict check.
     -- Schema is created inside persist/load; do not call ensureCloudTurnSchema first.
     let ctTs ← IO.monoNanosNow
     let ctRoot := s!"/tmp/orb-core-r4b-{ctTs}"
     let .ok ctStore ← openCoreStore ctRoot
       | do IO.eprintln "[orb-core-test] FAIL: openCoreStore for R4-B failed"; return 1
     let .ok none ← loadCloudTurn? ctStore.missionsDb hTurnMid.missionId hTurnMid.turnIndex
       | do closeCoreStore ctStore; IO.eprintln "[orb-core-test] FAIL: fresh loadCloudTurn? should be none"; return 1
     let .ok persisted1 ← persistCloudTurn ctStore.missionsDb hTurnMid 0
       | do closeCoreStore ctStore; IO.eprintln "[orb-core-test] FAIL: initial persistCloudTurn failed"; return 1
     let .ok peerDb ← openSqliteDb s!"{ctRoot}/missions.db" ""
       | do closeCoreStore ctStore; IO.eprintln "[orb-core-test] FAIL: second cloud_turn connection failed"; return 1
     let staleRes ← persistCloudTurn ctStore.missionsDb cUnc 0
     let cUncSameKey := { cUnc with missionId := hTurnMid.missionId, turnIndex := hTurnMid.turnIndex }
     let conflictRes ← persistCloudTurn peerDb cUncSameKey 0
     let staleUpdate ← persistCloudTurn peerDb { persisted1 with detail := "lost" } 0
     let missingUpdate ← persistCloudTurn peerDb { cUnc with detail := "missing" } 7
     let .ok persisted2 ← persistCloudTurn ctStore.missionsDb hTurnDone persisted1.stateRevision
       | do discard <| sqliteCloseRaw peerDb.handle; closeCoreStore ctStore
            IO.eprintln "[orb-core-test] FAIL: CAS update persistCloudTurn failed"; return 1
     let racedUpdate ← persistCloudTurn peerDb { persisted1 with detail := "stale" } persisted1.stateRevision
     let .ok loadedDone? ← loadCloudTurn? ctStore.missionsDb hTurnDone.missionId hTurnDone.turnIndex
       | do discard <| sqliteCloseRaw peerDb.handle; closeCoreStore ctStore
            IO.eprintln "[orb-core-test] FAIL: loadCloudTurn? failed"; return 1
     let .ok loadedUnc? ← loadCloudTurn? ctStore.missionsDb cUnc.missionId cUnc.turnIndex
       | do discard <| sqliteCloseRaw peerDb.handle; closeCoreStore ctStore
            IO.eprintln "[orb-core-test] FAIL: loadCloudTurn? uncertain failed"; return 1
     let resetWaitingSql :=
       "UPDATE cloud_turn_states SET phase_code=?1,approval_req_id=?2,approval_json=?3,event_cursor=?4,state_revision=?5 WHERE mission_id=?6 AND turn_index=?7;"
     let resetWaitingArgs : Array String := #[
       s!"{phaseCodeOf hTurnMid}", "77",
       "{\"req_id\":77,\"command\":\"git push\",\"choices\":[\"allow\",\"deny\"]}",
       "5", s!"{persisted1.stateRevision}", hTurnMid.missionId, s!"{hTurnMid.turnIndex}"
     ]
     let corruptCases : Array String := #[
       "UPDATE cloud_turn_states SET approval_json='' WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET approval_json='not-json' WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET approval_req_id=0 WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET approval_json='{\"req_id\":78,\"command\":\"git push\",\"choices\":[]}' WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET phase_code=2 WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET phase_code=2,approval_req_id=0 WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET phase_code=2,approval_json='' WHERE mission_id=?1 AND turn_index=?2;",
       "UPDATE cloud_turn_states SET state_revision=0 WHERE mission_id=?1 AND turn_index=?2;"
     ]
     let badWrite ← persistCloudTurn peerDb { hTurnMid with approval? := none } 0
     let mut corruptFailed := false
     for sql in corruptCases do
       let _ ← execParamQuery peerDb resetWaitingSql resetWaitingArgs
       let upd ← execParamQuery peerDb sql #[hTurnMid.missionId, s!"{hTurnMid.turnIndex}"]
       if upd.isOk then
         match ← loadCloudTurn? peerDb hTurnMid.missionId hTurnMid.turnIndex with
         | .error "cloud_turn_row_corrupt" => pure ()
         | _ => corruptFailed := true
       else
         corruptFailed := true
     let _ ← execParamQuery peerDb resetWaitingSql resetWaitingArgs
     let .ok (some restored) ← loadCloudTurn? peerDb hTurnMid.missionId hTurnMid.turnIndex
       | do discard <| sqliteCloseRaw peerDb.handle; closeCoreStore ctStore
            IO.eprintln "[orb-core-test] FAIL: restored waitingApproval row did not load"; return 1
     discard <| sqliteCloseRaw peerDb.handle
     closeCoreStore ctStore
     IO.FS.removeDirAll ctRoot
     let isCasErr := fun (r : Except String CloudTurnState) =>
       match r with | .error "cloud_turn_cas_conflict" => true | _ => false
     let isBadApprovalErr := fun (r : Except String CloudTurnState) =>
       match r with | .error "cloud_turn_invalid_approval_state" => true | _ => false
     if !staleRes.isOk || !isCasErr conflictRes ||
        !isCasErr staleUpdate || !isCasErr missingUpdate || !isCasErr racedUpdate ||
        !isBadApprovalErr badWrite ||
        persisted1.stateRevision != 1 || persisted2.stateRevision != persisted1.stateRevision + 1 ||
        loadedDone? != some persisted2 || loadedUnc?.map (fun s => s.phase) != some .uncertain ||
        corruptFailed || restored.phase != .waitingApproval then
       IO.eprintln "[orb-core-test] FAIL: cloud_turn_states SQLite CAS or corrupt-row fence mismatch"
       return 1

     -- Hermes JSON fallback steps CloudTurnState: sticky terminal, approval resolve, cancel receipt, store round-trip.
     let termView := seedHermesView hTurnDone { accumulatedText := "Alpha Omega", terminalStatus? := some "completed" }
     let (termTurn, termView2, termEvs, termEffs) :=
       applyHermesJsonFallback hTurnDone termView (.obj #[("status", .str "running"), ("output", .str "LATE")]) 1700000126000
     if termTurn != hTurnDone || termView2.eventCursor? != termView.eventCursor? ||
        !termEvs.isEmpty || !termEffs.isEmpty then
       IO.eprintln "[orb-core-test] FAIL: Hermes JSON fallback mutated a sticky terminal turn"
       return 1
     let (resolved, resolvedView, resolvedEvs, resolvedEffs) :=
       applyHermesJsonFallback hTurnMid (seedHermesView hTurnMid {})
         (.obj #[("status", .str "running")]) 1700000126100
     if resolved.phase != .running || resolved.approval? != none || resolved.approvalReqId != 0 ||
        resolved.eventCursor? != some 6 || resolved.submittedAtMs? != hTurnMid.submittedAtMs? ||
        resolved.stateRevision != hTurnMid.stateRevision + 1 ||
        resolvedView.pendingApproval? != none || resolvedView.terminalStatus? != none ||
        resolvedEvs != #[.approvalResolved 6] || resolvedEffs.isEmpty then
       IO.eprintln "[orb-core-test] FAIL: Hermes JSON fallback did not resolve waitingApproval to running"
       return 1
     let (stillCanc, _, stillEvs, stillEffs) :=
       applyHermesJsonFallback hCancReq (seedHermesView hCancReq {})
         (.obj #[("status", .str "running"), ("output", .str "draining")]) 1700000126200
     let (failCanc, failView, failEvs, _) :=
       applyHermesJsonFallback hCancReq (seedHermesView hCancReq {})
         (.obj #[("status", .str "failed"), ("error", .str "provider cancelled")]) 1700000126300
     let (doneCanc, _, doneEvs, _) :=
       applyHermesJsonFallback hCancReq (seedHermesView hCancReq {})
         (.obj #[("status", .str "completed"), ("output", .str "finished")]) 1700000126400
     if stillCanc != hCancReq || !stillEvs.isEmpty || !stillEffs.isEmpty ||
        failCanc.phase != .terminal || failCanc.cancel != .confirmedReceipt ||
        failCanc.eventCursor? != some 6 || failCanc.errorKind != .providerRejected ||
        failCanc.stateRevision != hCancReq.stateRevision + 1 ||
        failView.terminalStatus? != some "failed" || failEvs.size != 1 ||
        doneCanc.phase != .terminal || doneCanc.eventCursor? != some 6 || doneEvs.size != 1 then
       IO.eprintln "[orb-core-test] FAIL: Hermes JSON fallback cancel receipt fence broken"
       return 1
     let fbTs ← IO.monoNanosNow
     let fbRoot := s!"/tmp/orb-core-r4b-fb-{fbTs}"
     let .ok fbStore ← openCoreStore fbRoot
       | do IO.eprintln "[orb-core-test] FAIL: openCoreStore for Hermes fallback failed"; return 1
     let .ok (fbListen, fbPort) ← tcpListen "127.0.0.1" 0 16
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: Hermes fallback listen failed"; return 1
     let _ ← IO.asTask (prio := .dedicated) do
       for idx in [0:4] do
         if let .ok cfd ← tcpAcceptPoll fbListen 5000 then
           let _ ← readHttpRequestFromFd cfd none 2000
           let (statusLine, body) :=
             if idx == 0 || idx == 2 then ("404 Not Found", "{}")
             else if idx == 1 then ("200 OK", "{\"status\":\"running\"}")
             else ("200 OK", "{\"status\":\"cancelled\"}")
           let wire := s!"HTTP/1.1 {statusLine}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
           discard <| writeAll cfd wire false
           discard <| closeFd cfd
       discard <| closeFd fbListen
     let fbBase := s!"http://127.0.0.1:{fbPort}"
     let .ok (stickyView, stickyTurn, stickyEvs) ←
       streamOrFallbackHermesRun fbBase "run-sticky" none hTurnDone
         { accumulatedText := "Alpha Omega", terminalStatus? := some "completed" } (some fbStore) 1700000127000
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: sticky streamOrFallbackHermesRun errored"; return 1
     let .ok none ← loadCloudTurn? fbStore.missionsDb hTurnDone.missionId hTurnDone.turnIndex
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: sticky poll persisted a terminal turn"; return 1
     let .ok (runView, runTurn, runEvs) ←
       syncHermesTurnWithStore fbStore fbBase "run-wait" none hTurnMid {} 1700000127100
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: syncHermesTurnWithStore resolve errored"; return 1
     let .ok (some loadedRun) ← loadCloudTurn? fbStore.missionsDb hTurnMid.missionId hTurnMid.turnIndex
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: resolved Hermes turn missing from store"; return 1
     let (fbCancReq, _) := requestCancel loadedRun 1700000127150
     let .ok persistedCancReq ← persistCloudTurn fbStore.missionsDb fbCancReq loadedRun.stateRevision
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: persistCloudTurn cancelRequested errored"; return 1
     let .ok (cancView, cancTurn, cancEvs) ←
       streamOrFallbackHermesRun fbBase "run-cancel" none persistedCancReq (seedHermesView persistedCancReq {}) (some fbStore) 1700000127200
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: cancel streamOrFallbackHermesRun errored"; return 1
     let .ok (some loadedCanc) ← loadCloudTurn? fbStore.missionsDb persistedCancReq.missionId persistedCancReq.turnIndex
       | do closeCoreStore fbStore; IO.eprintln "[orb-core-test] FAIL: finalized cancel turn missing from store"; return 1
     closeCoreStore fbStore
     IO.FS.removeDirAll fbRoot
     if stickyTurn != hTurnDone || stickyView.eventCursor? != some 12 || !stickyEvs.isEmpty ||
        runTurn.phase != .running || runTurn.approval? != none || runTurn.eventCursor? != some 6 ||
        runTurn.stateRevision != 1 || runView.pendingApproval? != none ||
        runEvs != #[.approvalResolved 6] || loadedRun != runTurn ||
        cancTurn.phase != .terminal || cancTurn.cancel != .confirmedReceipt ||
        cancTurn.eventCursor? != some 7 || cancTurn.stateRevision != 3 ||
        loadedCanc != cancTurn ||
        cancView.terminalStatus? != some "cancelled" || cancEvs != #[.cancelled 7] then
       IO.eprintln "[orb-core-test] FAIL: streamOrFallbackHermesRun JSON fallback round-trip mismatch"
       return 1
     pure (0 : UInt32)) != 0 then return 1


  -- 7b. Phase R4-D (`SM-21`): extracted so `runSuite` stays under the heartbeat elaboration bound.
  if (← runR4dProxyAuthTests prodValid) != 0 then return 1

  let hostOk ← runAllHostTests emitLogPath?
  if !hostOk then
    IO.eprintln "[orb-core-test] FAIL: OrbCore.HostTests failed"
    return 1
  if (← runR5bManagedStoreTests prodValid) != 0 then return 1
  if (← traceTest "R7Core" (runR7CoreTests prodValid)) != 0 then return 1
  if (← traceTest "MultiUserCore" (runMultiUserCoreTests prodValid)) != 0 then return 1
  if (← traceTest "WarmClaudeControlAndCheckpoints" (runWarmClaudeControlAndCheckpointsCoreTests prodValid)) != 0 then return 1
  if (← traceTest "ZeroWaitPerfAndSync" (runZeroWaitPerfAndSyncTests prodValid)) != 0 then return 1
  if (← traceTest "OrbUriCors" runOrbUriCorsTests) != 0 then return 1
  if (← traceTest "ProdParityAndMissionMove" (runProdParityAndMissionMoveTests prodValid)) != 0 then return 1
  if (← traceTest "RemoteDispatchWakeupAndBtw" (runRemoteDispatchWakeupAndBtwTests prodValid)) != 0 then return 1
  if (← traceTest "LibraryParity" runLibraryParityGroup) != 0 then return 1

  IO.println "{\"ok\":true,\"binary\":\"orb-core-test\",\"spec_gates\":11,\"harness_contracts\":10,\"host_tests\":99}"
  return 0

/-- Run the cyber/skill fixture group in isolation with the same authenticated tenant setup. -/
def runCyberSkillGroup (queueOnly : Bool := false) (managedOnly : Bool := false) (contextOnly : Bool := false) (parityOnly : Bool := false) : IO UInt32 := do
  let nonce ← IO.monoNanosNow
  let root := s!"/tmp/orb-core-cyber-skills-{nonce}"
  IO.FS.createDirAll root
  let .ok store ← openCoreStore root 0 "prod" | return 1
  let cfg : CoreConfig := {
    devMode := false, host := "127.0.0.1", workingDir := root,
    dashboardPassword := "ci-test-strong-passphrase",
    jwtSecret := "ci-test-random-jwt-secret-0123456789abcdef",
    proxySecret := "proxy-secret-0123456789abcdef0123456789"
  }
  let nowSec : UInt64 := 1700001000
  if managedOnly then
    closeCoreStore store
    return ← runR5bManagedStoreTests cfg
  if contextOnly then
    closeCoreStore store
    return ← runR7CoreTests cfg
  if parityOnly then
    closeCoreStore store
    if (← runProdParityAndMissionMoveTests cfg) != 0 then return 1
    return ← runRemoteDispatchWakeupAndBtwTests cfg
  let .ok fixtureAdminId ← bootstrapUsersAndBackfill store
      #[("admin", cfg.dashboardPassword)] s!"{nowSec}" | return 1
  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true } : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let proxyCooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (1 : UInt64)
  let appSt : CoreAppState := {
    cfg := cfg, store := store, searchIdx? := none, managedRef := managedRef, chainsRef := chainsRef,
    proxyCooldownsRef := proxyCooldownsRef, seqRef := seqRef
  }
  let validJwt := mintSessionTokenV2 cfg.jwtSecret fixtureAdminId "admin" 1 (nowSec + 3600)
  let rc ← if queueOnly then
      do
        let rc ← runR3cdQueueAndContinuationTests store appSt validJwt fixtureAdminId nowSec
        if rc != 0 then pure rc else do
          let rc ← runR3cdRound3BlockerTests store appSt validJwt fixtureAdminId nowSec
          if rc != 0 then pure rc else
            runR3cdReviewFixTests store appSt validJwt fixtureAdminId nowSec
    else runCyberAndSkillDeliveryTests root store appSt validJwt fixtureAdminId nowSec
  if rc == 0 then closeCoreStore store
  return rc

end OrbCore.SelfTest

def main (args : List String) : IO UInt32 := do
  OrbBin.PosixExt.setenvVar "ORB_HERMETIC_TEST" "1"
  if let ["--probe-model-discovery", root, url, rawPort] := args then
    let some port := rawPort.toNat? | return 2
    if port == 0 || port > 65535 then return 2
    OrbCore.ProviderContractTests.checkDiscovery root url port.toUInt16
    return 0
  if let some root := OrbCore.SelfTest.findFlag? args "--move-recovery-test-root" then
    OrbCore.MissionSettingsTests.policyReplay root
    OrbCore.MissionSettingsTests.moveRecovery root
    OrbCore.MissionSettingsTests.routeRecovery root
    OrbCore.MissionSettingsTests.missingDbRecovery root
    return 0
  if args.contains "--cyber-skills-only" then
    return ← OrbCore.SelfTest.runCyberSkillGroup
  if args.contains "--queue-continuations-only" then
    return ← OrbCore.SelfTest.runCyberSkillGroup true
  if args.contains "--managed-store-only" then
    return ← OrbCore.SelfTest.runCyberSkillGroup false true
  if args.contains "--context-only" then
    return ← OrbCore.SelfTest.runCyberSkillGroup false false true
  if args.contains "--library-parity-only" then
    return ← OrbCore.SelfTest.runLibraryParityGroup
  if args.contains "--software-version-only" then
    return ← OrbCore.SelfTest.runSoftwareVersionProbeTest
  if args.contains "--prod-parity-only" then
    return ← OrbCore.SelfTest.runCyberSkillGroup false false false true
  if args.contains "--r17-only" then
    let nonce ← IO.monoNanosNow
    let tmpRoot := s!"/tmp/orb-core-r17-only-{nonce}"
    IO.FS.createDirAll tmpRoot
    try
      OrbCore.R17Tests.run tmpRoot
    finally
      try IO.FS.removeDirAll tmpRoot catch _ => pure ()
    return 0
  if args.contains "--suite-only" then
    return ← OrbCore.SelfTest.runSuite (OrbCore.SelfTest.findFlag? args "--emit-evidence-log")
  if args.contains "--proxy-routing-only" then
    OrbCore.ProxyRoutingTests.run
    OrbCore.ProxyRoutingTests.r27_stream_cut_truth_fixtures_and_breaker
    OrbCore.ProxyRoutingTests.r7_single_cooling_target_429_mission_error
    IO.println "{\"ok\":true,\"suite\":\"proxy-routing\"}"
    return 0
  OrbCore.SettingsDocumentTests.run
  OrbCore.LegacyMigrationTests.run
  OrbCore.SettingsTransferTests.run
  OrbCore.NodeReleaseTests.run
  OrbCore.StreamableMcpTests.run
  OrbCore.MachineTransferTests.run
  if (← OrbCore.SelfTest.runSoftwareVersionProbeTest) != 0 then return 1
  OrbCore.SelfTest.runSuite (OrbCore.SelfTest.findFlag? args "--emit-evidence-log")
