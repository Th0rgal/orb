/-
  OrbCore.SelfTest.Managed: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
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

def runLifecycleCompositionTests : IO UInt32 := do
  let mOk := Orb.Lifecycle.verifyMissionLifecycleAdmit 0 0 0 0 0 1 5 5 10 20 == 1
  let mSupRej := Orb.Lifecycle.verifyMissionLifecycleAdmit 0 0 1 0 0 1 5 5 10 20 == 0
  let rReenterRej := Orb.Lifecycle.verifyRunLifecycleAdmit 4 0 0 0 0 0 0 8 8 7 7 == 0
  let rNextGenOk := Orb.Lifecycle.verifyRunLifecycleAdmit 4 0 0 0 0 0 0 8 9 7 7 == 1
  let qAckRej := Orb.Lifecycle.verifyQueueItemAdmit 2 0 1 0 0 0 0 0 9 3 3 1 == 0
  let cNoRecRej := Orb.Lifecycle.verifyCancelProtocolAdmit 1 2 0 0 6 6 == 0
  let cWithRecOk := Orb.Lifecycle.verifyCancelProtocolAdmit 1 2 1 0 6 6 == 1
  let wEarlyRej := Orb.Lifecycle.verifyWakeupContinuationAdmit 1 2 0 0 4 4 20 10 == 0
  let wDueOk := Orb.Lifecycle.verifyWakeupContinuationAdmit 1 2 0 0 4 4 10 20 == 1
  let rWrapRej := Orb.Lifecycle.verifyRunLifecycleAdmit 4 0 0 0 0 0 0
    0xFFFFFFFFFFFFFFFF 0 7 7 == 0
  let rSupSticky := (Orb.Lifecycle.stepRunSlice
    { phaseCode := 2, ownerSuperseded := 1, activeToolCalls := 0, runGeneration := 4, durableOwnerEpoch := 7 }
    { opCode := 4, hasStructuredReceipt := 1, hasAbortReceipt := 0, drainTimedOut := 0,
      markOwnerSuperseded := 0, nextToolCalls := 0, proposedGeneration := 4, callerOwnerEpoch := 7 }).1.ownerSuperseded == 1
  if !(mOk && mSupRej && rReenterRej && rNextGenOk && rWrapRej && rSupSticky && qAckRej &&
       cNoRecRej && cWithRecOk && wEarlyRej && wDueOk) then
    IO.eprintln "[orb-core-test] FAIL: Orb.Lifecycle R3-A gate invariants failed"
    return 1
  return 0

def runHarnessCloudCompositionTests : IO UInt32 := do
  let ctSubmitOk := Orb.HarnessCloud.verifyCloudTurnAdmit 0 0 0 0 0 0 1 2 0 0 100 100 == 1
  let ctUncRej := Orb.HarnessCloud.verifyCloudTurnAdmit 4 0 0 0 0 0 1 2 0 0 100 100 == 0
  let ctCancelNoRecRej := Orb.HarnessCloud.verifyCloudTurnAdmit 5 9 0 0 0 0 2 2 10 0 100 200 == 0
  let hsUnderflowRej := Orb.HarnessCloud.verifyHarnessSessionAdmit 2 3 0 0 0 0 4 4 == 0
  let hsDeadNoRecRej := Orb.HarnessCloud.verifyHarnessSessionAdmit 4 10 0 0 0 0 4 4 == 0
  let paPreOk := Orb.HarnessCloud.verifyProviderAttemptAdmit 0 0 0 7 0 2 0 3 5 5 20 10 == 1
  let paCommittedPass := Orb.HarnessCloud.classifyProviderAttempt 1 0 7 7 1 2 2 3 5 5 20 10 == 8
  let paCommittedUnpinnedRej := Orb.HarnessCloud.classifyProviderAttempt 1 0 0 7 1 2 0 3 5 5 20 10 == 0
  let paCommittedFaultAbort := Orb.HarnessCloud.classifyProviderAttempt 1 4 7 7 1 2 0 3 5 5 20 10 == 4
  let paCommittedNoDispatch :=
    let s : Orb.HarnessCloud.ProviderAttemptSliceState :=
      { firstByteCommitted := 1, pinnedAccountId := 7, attemptsUsed := 1,
        transientStreak := 2, routeGeneration := 5, cooldownUntilEpoch := 10 }
    let ev : Orb.HarnessCloud.ProviderAttemptSliceEvent :=
      { chunkCommits := 0, failureReason := 0, candidateAccountId := 7, maxRetries := 2,
        transientThreshold := 3, attemptGeneration := 5, nowEpoch := 20, nextCooldownEpoch := 30 }
    Orb.HarnessCloud.stepProviderAttemptSlice s ev == (s, [])
  let arRevokedRej := Orb.HarnessCloud.verifyAuthRefreshAdmit 3 0 0 0 4 5 99 99 10 20 == 0
  let arCommitOk := Orb.HarnessCloud.verifyAuthRefreshAdmit 2 2 1 1 4 4 99 99 10 20 == 1
  if !(ctSubmitOk && ctUncRej && ctCancelNoRecRej && hsUnderflowRej && hsDeadNoRecRej &&
       paPreOk && paCommittedPass && paCommittedUnpinnedRej && paCommittedFaultAbort &&
       paCommittedNoDispatch && arRevokedRej && arCommitOk) then
    IO.eprintln "[orb-core-test] FAIL: Orb.HarnessCloud R4-A gate invariants failed"
    return 1
  return 0

def runManagedNodeCompositionTests : IO UInt32 := do
  let vmResSameBootRej := Orb.ManagedNode.verifyVmLifecycleAdmit 2 2 0 0 4 4 10 10 == 0
  let vmResNextBootOk := Orb.ManagedNode.verifyVmLifecycleAdmit 2 2 0 0 4 5 10 10 == 1
  let vmRepRunningOk := Orb.ManagedNode.verifyVmLifecycleAdmit 1 3 0 0 4 5 10 10 == 1
  let vmRepStoppedOk := Orb.ManagedNode.verifyVmLifecycleAdmit 2 3 0 0 4 5 10 10 == 1
  let vmDelMinLeaseRej := Orb.ManagedNode.verifyVmLifecycleAdmit 1 4 0 1 4 4 5 10 == 0
  let vmDelExpiredOk := Orb.ManagedNode.verifyVmLifecycleAdmit 1 4 0 1 4 4 10 10 == 1
  let vmStopIneligible := (Orb.ManagedNode.stepVmSlice
    { phaseCode := 1, activeComputeEligible := 1, nodeBootEpoch := 4, deletableAt := 10 }
    { opCode := 1, ownerLive := 0, idleElapsed := 0, presentedBootEpoch := 4, nowEpoch := 6 }).1.activeComputeEligible == 0
  let claimStoppedRej := Orb.ManagedNode.verifyVmClaimAdmit 0 0 1 0 0 0 0 7 4 4 == 0
  let claimRunningOk := Orb.ManagedNode.verifyVmClaimAdmit 0 0 1 0 1 1 0 7 4 4 == 1
  let relStoppedOk := Orb.ManagedNode.verifyVmClaimAdmit 1 1 1 0 0 0 7 7 4 4 == 1
  let jobCrossBootRej := Orb.ManagedNode.verifyRemoteJobAdmit 1 2 9 9 3 4 == 0
  let jobUncertainSticky := Orb.ManagedNode.verifyRemoteJobAdmit 2 5 9 9 4 4 == 0
  let procTicksRej := Orb.ManagedNode.verifyProcLivenessAdmit 1 2 0 0 42 42 1000 1001 == 0
  let relayLeaseNoPop := (Orb.ManagedNode.stepRelaySlice
    { phaseCode := 0, retired := 0, heldLeaseId := 0, leaseEpoch := 0, nodeBootEpoch := 4 }
    { opCode := 0, presentedLeaseId := 9, presentedBootEpoch := 4, nowEpoch := 12 }).1.retired == 0
  let relayAckRetires := (Orb.ManagedNode.stepRelaySlice
    { phaseCode := 1, retired := 0, heldLeaseId := 9, leaseEpoch := 12, nodeBootEpoch := 4 }
    { opCode := 1, presentedLeaseId := 9, presentedBootEpoch := 4, nowEpoch := 13 }).1.retired == 1
  let relayUncertainRetryRej := Orb.ManagedNode.verifyRelayCommandAdmit 3 4 9 9 4 4 == 0
  let relayUncertainReconcileOk := Orb.ManagedNode.verifyRelayCommandAdmit 3 3 9 9 4 4 == 1
  if !(vmResSameBootRej && vmResNextBootOk && vmRepRunningOk && vmRepStoppedOk &&
       vmDelMinLeaseRej && vmDelExpiredOk && vmStopIneligible &&
       claimStoppedRej && claimRunningOk && relStoppedOk &&
       jobCrossBootRej && jobUncertainSticky && procTicksRej &&
       relayLeaseNoPop && relayAckRetires && relayUncertainRetryRej && relayUncertainReconcileOk) then
    IO.eprintln "[orb-core-test] FAIL: Orb.ManagedNode R5-A gate invariants failed"
    return 1
  return 0

def runCustomProviderRateLimitTests
    (store : CoreStore) (appSt : CoreAppState) (validJwt : String) (nowSec : UInt64) : IO UInt32 := do
  -- Custom provider rate-limit CRUD, out-of-range rejection, `/resolve` projection & proactive proxy pacing spillover
  if verifyProviderPacingAdmission 300 0 60 2 42 1 10 1 != 1 ||
     verifyProviderPacingAdmission 300 0 0 2 2 2 2 2 != 0 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: verifyProviderPacingAdmission spec gate mismatch"
    return 1

  let createProvBody := "{\"id\":\"eth-1\",\"provider_type\":\"custom\",\"name\":\"Ethereum Foundation\",\"base_url\":\"https://inference.ethereum.foundation/v1\",\"api_key\":\"sk-secret-do-not-leak\",\"rpm_limit\":300,\"custom_models\":[{\"id\":\"glm-5.3\",\"max_concurrency\":2},{\"id\":\"qwen3.8-27b\",\"rpm_limit\":60,\"tpm_limit\":200000}]}"
  let createProvRaw := s!"POST /api/ai/providers HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {createProvBody.utf8ByteSize}\r\n\r\n{createProvBody}".toUTF8
  let .ok createProvReq := parseRequest createProvRaw none | do closeCoreStore store; return 1
  let .ok createProvResp ← dispatchCoreRequest appSt createProvReq nowSec | do closeCoreStore store; return 1
  let createProvStr := String.fromUTF8! createProvResp.body
  if createProvResp.status != 201 ||
     (createProvStr.splitOn "sk-secret-do-not-leak").length != 1 ||
     (createProvStr.splitOn "\"rpm_limit\":300").length != 2 ||
     (createProvStr.splitOn "\"max_concurrency\":2").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: POST /api/ai/providers mismatch ({createProvResp.status}): {createProvStr}"
    return 1

  let badProvBody := "{\"rpm_limit\":0}"
  let badProvRaw := s!"PUT /api/ai/providers/eth-1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {badProvBody.utf8ByteSize}\r\n\r\n{badProvBody}".toUTF8
  let .ok badProvReq := parseRequest badProvRaw none | do closeCoreStore store; return 1
  let .ok badProvResp ← dispatchCoreRequest appSt badProvReq nowSec | do closeCoreStore store; return 1
  if badProvResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: out-of-range PUT /api/ai/providers/eth-1 returned {badProvResp.status}"
    return 1

  let chainCreateBody := "{\"id\":\"obliterated\",\"name\":\"obliterated\",\"entries\":[{\"provider_id\":\"custom:eth-1\",\"model_id\":\"glm-5.3\"},{\"provider_id\":\"custom:eth-1\",\"model_id\":\"qwen3.8-27b\"}]}"
  let chainCreateRaw := s!"POST /api/model-routing/chains HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {chainCreateBody.utf8ByteSize}\r\n\r\n{chainCreateBody}".toUTF8
  let .ok chainCreateReq := parseRequest chainCreateRaw none | do closeCoreStore store; return 1
  let .ok chainCreateResp ← dispatchCoreRequest appSt chainCreateReq nowSec | do closeCoreStore store; return 1
  if chainCreateResp.status != 201 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: POST /api/model-routing/chains returned {chainCreateResp.status}"
    return 1

  let resolveRaw := s!"GET /api/model-routing/chains/obliterated/resolve HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok resolveReq := parseRequest resolveRaw none | do closeCoreStore store; return 1
  let .ok resolveResp ← dispatchCoreRequest appSt resolveReq nowSec | do closeCoreStore store; return 1
  let resolveStr := String.fromUTF8! resolveResp.body
  if resolveResp.status != 200 ||
     (resolveStr.splitOn "\"rpm_limit\":300").length != 3 ||
     (resolveStr.splitOn "\"model_max_concurrency\":2").length != 2 ||
     (resolveStr.splitOn "\"model_rpm_limit\":60").length != 2 ||
     (resolveStr.splitOn "\"model_tpm_limit\":200000").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: GET /api/model-routing/chains/obliterated/resolve mismatch: {resolveStr}"
    return 1

  -- Proactive proxy spillover on saturated `modelRpmLimit := some 1` + upstream `x-litellm-key-rpm-limit` header learning
  let pacedTracker ← newProxyPacingTracker
  let pacedChain : RoutingChain := {
    id := "paced", name := "paced",
    targets := #[
      {
        accountId := "eth-learn", provider := "custom:eth-learn",
        baseUrl := "https://inference.ethereum.foundation/v1", apiKey := "k1",
        modelId := "qwen3.8-27b", modelRpmLimit? := some 1
      },
      {
        accountId := "eth-backup", provider := "custom:eth-backup",
        baseUrl := "https://inference.ethereum.foundation/v1", apiKey := "k2",
        modelId := "deepseek-v4.1-flash"
      }
    ]
  }
  let pacedMock := some fun (tgt : ProviderTarget) => do
    return .ok {
      status := 200,
      headers := #[("Content-Type", "application/json"), ("x-litellm-key-rpm-limit", "300")],
      body := s!"\{\"model\":\"{tgt.modelId}\"}".toUTF8
    }
  let pOut1 ← forwardProxyChain pacedChain "POST" "/v1/chat/completions" #[] "{\"model\":\"paced\"}".toUTF8 pacedMock false (some pacedTracker)
  let pOut2 ← forwardProxyChain pacedChain "POST" "/v1/chat/completions" #[] "{\"model\":\"paced\"}".toUTF8 pacedMock false (some pacedTracker)
  let learnedRpm? ← lookupObservedKeyRpm? pacedTracker "eth-learn"
  if pOut1.selectedAccount != "eth-learn" || pOut2.selectedAccount != "eth-backup" || learnedRpm? != some 300 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: proactive pacing spillover or header learning mismatch ({pOut1.selectedAccount}, {pOut2.selectedAccount}, {repr learnedRpm?})"
    return 1
  return 0

def runFastMemoryBrokerTests
    (store : CoreStore) (appSt : CoreAppState) (validJwt : String) (nowSec : UInt64) : IO UInt32 := do
  -- (a) Proxy 402 (`particle-ai/particle-1`) pre-header failover -> 200 on fallback, and all-402 -> `out_of_credit`
  let chain402Fallback : RoutingChain := {
    id := "c-402", name := "particle-then-claude",
    targets := #[
      { accountId := "particle-1", provider := "particle", baseUrl := "https://api.particle.ai", apiKey := "pk", modelId := "particle-ai/particle-1" },
      { accountId := "claude-2", provider := "anthropic", baseUrl := "https://api.anthropic.com", apiKey := "ak", modelId := "claude" }
    ]
  }
  let out402Ok ← forwardProxyChain chain402Fallback "POST" "/v1/chat/completions" #[] "{}".toUTF8 (some fun tgt => do
    if tgt.accountId == "particle-1" then
      return .ok { status := 402, headers := #[], body := "{\"error\":\"insufficient_balance\"}".toUTF8 }
    else
      return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"id\":\"ok_after_402\"}".toUTF8 })
  if out402Ok.status != 200 || out402Ok.selectedAccount != "claude-2" || out402Ok.attemptsUsed != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: HTTP 402 pre-header failover failed: status={out402Ok.status} acct={out402Ok.selectedAccount}"
    return 1
  let chain402Only : RoutingChain := {
    id := "c-402-only", name := "particle-only",
    targets := #[
      { accountId := "particle-1", provider := "particle", baseUrl := "https://api.particle.ai", apiKey := "pk", modelId := "particle-ai/particle-1" }
    ]
  }
  let out402Exhaust ← forwardProxyChain chain402Only "POST" "/v1/chat/completions" #[] "{}".toUTF8 (some fun _ => do
    return .ok { status := 402, headers := #[], body := "{\"error\":\"out_of_credit\"}".toUTF8 })
  if out402Exhaust.status != 502 ||
     out402Exhaust.exhaustionClass != "out_of_credit" ||
     !out402Exhaust.headers.any (fun (k, v) => k == "X-Orb-Exhaustion-Class" && v == "out_of_credit") then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: all-402 exhaustion class mismatch: status={out402Exhaust.status} class={out402Exhaust.exhaustionClass}"
    return 1

  -- (b) Loopback Hindsight MCP server + `executeMemoryMcpTool` + `/api/mcp/*` routes + managed/bunker denials
  -- Hindsight can return a single result larger than lean-sys's generic stream cap.
  let padding := String.join (List.replicate 4096 (String.ofList (List.replicate 1024 'x')))
  let largeReply := "data: {\"result\":1,\"padding\":\"" ++ padding ++ "\"}\n\n"
  let .ok large := parseMcpUpstreamBody "text/event-stream" largeReply
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: large MCP SSE reply"; return 1
  unless large.fieldNat? "result" == some 1 do
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: large MCP SSE result mismatch"
    return 1
  let legacyReply := "  data: {\"result\":0}\n\tdata: {\"error\":\"latest\"}"
  let .ok parsedLegacy := parseMcpUpstreamBody "text/event-stream" legacyReply
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: legacy MCP SSE missing final delimiter"; return 1
  if parsedLegacy.fieldStr? "error" != some "latest" then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: legacy MCP SSE must return the last reply"
    return 1
  let .ok (memListenFd, memPort) ← tcpListen "127.0.0.1" 0 16
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: loopback Hindsight fixture listen failed"; return 1
  let _ ← IO.asTask (prio := .dedicated) do
    for idx in [0:4] do
      if let .ok cfd ← tcpAcceptPoll memListenFd 5000 then
        let _ ← readHttpRequestFromFd cfd none 2000
        let (ct, body) :=
          if idx == 0 then
            ("text/event-stream",
             ": heartbeat\r\n\r\nevent: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\r\n" ++
             "data: \"result\":{\"structuredContent\":{\"hits\":[{\"path\":\"projects/orb.md\",\"title\":\"Orb Architecture\"}]}}}\r\n\r\n" ++
             "data: [DONE]\r\n\r\n")
          else if idx == 1 then
            ("application/json", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"# Orb Architecture\\nPure Lean 4.\"}]}}")
          else if idx == 2 then
            ("application/json", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"structuredContent\":{\"entries\":[\"projects/orb.md\"]}}}")
          else
            ("application/json", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"structuredContent\":{\"memories\":[\"Thomas prefers Lean 4 over Rust\"]}}}")
        let wire := if idx == 0 then
          let bytes := body.toUTF8
          -- Split the first CRLF across HTTP chunks.
          let split := ": heartbeat\r".utf8ByteSize
          s!"HTTP/1.1 200 OK\r\nContent-Type: {ct}\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n".toUTF8 ++
            encodeHttpChunk (bytes.extract 0 split) ++ encodeHttpChunk (bytes.extract split bytes.size) ++
            encodeHttpChunk ByteArray.empty
        else
          s!"HTTP/1.1 200 OK\r\nContent-Type: {ct}\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
        discard <| writeAll cfd wire false
        discard <| closeFd cfd
    discard <| closeFd memListenFd

  let memBaseUrl := s!"http://127.0.0.1:{memPort}/mcp"
  let memCache ← newMemoryTokenCache
  let coordCtx : MemoryCallerContext := { callerRole := 1 }
  let .ok searchVal ← executeMemoryMcpTool memCache coordCtx "memory_search_knowledge"
      (OrbBin.Json.JVal.obj #[("query", .str "Orb"), ("bank", .str "thomas"), ("limit", .nat 5)])
      nowSec (some memBaseUrl) (some "hindsight-test-tok")
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: memory_search_knowledge SSE call failed"; return 1
  let .ok pageVal ← executeMemoryMcpTool memCache coordCtx "memory_get_knowledge_page"
      (OrbBin.Json.JVal.obj #[("path", .str "projects/orb.md"), ("bank", .str "thomas")])
      nowSec (some memBaseUrl) (some "hindsight-test-tok")
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: memory_get_knowledge_page call failed"; return 1
  let .ok treeVal ← executeMemoryMcpTool memCache coordCtx "memory_get_knowledge_tree"
      (OrbBin.Json.JVal.obj #[("bank", .str "ppl")])
      nowSec (some memBaseUrl) (some "hindsight-test-tok")
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: memory_get_knowledge_tree call failed"; return 1
  let .ok recallVal ← executeMemoryMcpTool memCache coordCtx "memory_recall"
      (OrbBin.Json.JVal.obj #[("query", .str "Lean 4"), ("max_tokens", .nat 1024)])
      nowSec (some memBaseUrl) (some "hindsight-test-tok")
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: memory_recall call failed"; return 1
  if parseRecallBudget (OrbBin.Json.JVal.obj #[]) != .ok "low" ||
     parseRecallBudget (OrbBin.Json.JVal.obj #[("budget", .str "mid")]) != .ok "mid" ||
     (parseRecallBudget (OrbBin.Json.JVal.obj #[("budget", .str "invalid")])).isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: parseRecallBudget validation mismatch"
    return 1
  match OrbNetLeaf.TlsHttp.decodeTlsRoundtripWire (ByteArray.mk #[5]) 1024 "POST" with
  | .error e =>
    if (e.splitOn "timed out").length < 2 then
      closeCoreStore store
      IO.eprintln s!"[orb-core-test] FAIL: expected TLS timeout message, got: {e}"
      return 1
  | .ok _ =>
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: decodeTlsRoundtripWire accepted timeout status 5"
    return 1
  if (OrbBin.Json.renderCompact searchVal |>.splitOn "projects/orb.md").length != 2 ||
     (OrbBin.Json.renderCompact pageVal |>.splitOn "Pure Lean 4.").length != 2 ||
     (OrbBin.Json.renderCompact treeVal |>.splitOn "\"bank\":\"ppl\"").length != 2 ||
     (OrbBin.Json.renderCompact recallVal |>.splitOn "Thomas prefers Lean 4").length != 2 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: Hindsight memory_* unwrapped payload mismatch"
    return 1

  let managedRes ← executeMemoryMcpTool memCache { callerRole := 2, onManagedNode := true } "memory_search_knowledge"
      (OrbBin.Json.JVal.obj #[("query", .str "Orb")]) nowSec (some memBaseUrl) (some "tok")
  let bunkerExtRes ← executeMemoryMcpTool memCache { callerRole := 2, isExternalSession := true, bunkerState := 1 } "memory_search_knowledge"
      (OrbBin.Json.JVal.obj #[("query", .str "Orb")]) nowSec (some memBaseUrl) (some "tok")
  if managedRes.isOk || bunkerExtRes.isOk then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: memoryToolGate failed to deny managed VM or quarantined external session"
    return 1

  let mcpSessBody := "{\"mission_id\":\"m-alpha\",\"role\":\"coordinator\",\"project\":\"orb\"}"
  let mcpSessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {mcpSessBody.utf8ByteSize}\r\n\r\n{mcpSessBody}".toUTF8
  let .ok mcpSessReq := parseRequest mcpSessRaw none | do closeCoreStore store; return 1
  let .ok mcpSessResp ← dispatchCoreRequest appSt mcpSessReq nowSec | do closeCoreStore store; return 1
  let .ok mcpSessJson := OrbBin.Json.parseBytes mcpSessResp.body | do closeCoreStore store; return 1
  let scopedMcpTok := (mcpSessJson.fieldStr? "token").getD ""
  if mcpSessResp.status != 200 || !scopedMcpTok.startsWith "mcp1." then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /api/mcp/session failed: status={mcpSessResp.status}"
    return 1
  let mcpCapsRaw := s!"GET /api/mcp/capabilities HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {scopedMcpTok}\r\n\r\n".toUTF8
  let .ok mcpCapsReq := parseRequest mcpCapsRaw none | do closeCoreStore store; return 1
  let .ok mcpCapsResp ← dispatchCoreRequest appSt mcpCapsReq nowSec | do closeCoreStore store; return 1
  let mcpCapsStr := String.fromUTF8! mcpCapsResp.body
  if mcpCapsResp.status != 200 ||
     (mcpCapsStr.splitOn "\"memory_search_knowledge\"").length != 2 ||
     (mcpCapsStr.splitOn "\"memory_recall\"").length != 2 then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: /api/mcp/capabilities missing memory_* tools"
    return 1

  -- External MCP sessions (`/api/mcp/external-sessions` mint, idle renew, list, revoke)
  let extOpBody := "{\"role\":\"operator\",\"ttl_days\":7}"
  let extOpRaw := s!"POST /api/mcp/external-sessions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {extOpBody.utf8ByteSize}\r\n\r\n{extOpBody}".toUTF8
  let .ok extOpReq := parseRequest extOpRaw none | do closeCoreStore store; return 1
  let .ok extOpResp ← dispatchCoreRequest appSt extOpReq nowSec | do closeCoreStore store; return 1
  let extCoordBody := "{\"role\":\"coordinator\",\"client_kind\":\"local_mcp\",\"client_label\":\"Local Harnesses\",\"ttl_days\":30}"
  let extCoordRaw := s!"POST /api/mcp/external-sessions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {extCoordBody.utf8ByteSize}\r\n\r\n{extCoordBody}".toUTF8
  let .ok extCoordReq := parseRequest extCoordRaw none | do closeCoreStore store; return 1
  let .ok extCoordResp ← dispatchCoreRequest appSt extCoordReq nowSec | do closeCoreStore store; return 1
  let .ok extCoordJson := OrbBin.Json.parseBytes extCoordResp.body | do closeCoreStore store; return 1
  let extTok := (extCoordJson.fieldStr? "token").getD ""
  let extSid := (extCoordJson.fieldStr? "session_id").getD ""
  let extListRaw := s!"GET /api/mcp/external-sessions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok extListReq := parseRequest extListRaw none | do closeCoreStore store; return 1
  let .ok extListResp ← dispatchCoreRequest appSt extListReq nowSec | do closeCoreStore store; return 1
  let extIdleRenewRaw := s!"POST /api/mcp/renew HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {extTok}\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok extIdleRenewReq := parseRequest extIdleRenewRaw none | do closeCoreStore store; return 1
  let .ok extIdleRenewResp ← dispatchCoreRequest appSt extIdleRenewReq (nowSec + 7200) | do closeCoreStore store; return 1
  let extDelRaw := s!"DELETE /api/mcp/external-sessions/{extSid} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok extDelReq := parseRequest extDelRaw none | do closeCoreStore store; return 1
  let .ok extDelResp ← dispatchCoreRequest appSt extDelReq (nowSec + 1800) | do closeCoreStore store; return 1
  let .ok extRevokedRenewResp ← dispatchCoreRequest appSt extIdleRenewReq (nowSec + 7201) | do closeCoreStore store; return 1
  if extOpResp.status != 403 || extCoordResp.status != 200 || !extTok.startsWith "mcp1." ||
     extListResp.status != 200 || extIdleRenewResp.status != 200 ||
     extDelResp.status != 200 || extRevokedRenewResp.status != 401 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /api/mcp/external-sessions lifecycle failed: op={extOpResp.status} coord={extCoordResp.status} renew={extIdleRenewResp.status} del={extDelResp.status} afterDel={extRevokedRenewResp.status}"
    return 1
  -- SM-02: POST /api/control/missions with client placement persists placement_kind='client',
  -- and POST /api/mcp/call classifies onManagedNode strictly from typed placement_kind (ignoring legacy tags).
  let clientCreateBody := "{\"id\":\"m-sm02-client\",\"title\":\"Client Placed\",\"placement\":\"client\",\"project\":\"orb\"}"
  let clientCreateRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {clientCreateBody.utf8ByteSize}\r\n\r\n{clientCreateBody}".toUTF8
  let .ok clientCreateReq := parseRequest clientCreateRaw none | do closeCoreStore store; return 1
  let .ok clientCreateResp ← dispatchCoreRequest appSt clientCreateReq nowSec | do closeCoreStore store; return 1
  let clientCreateStr := String.fromUTF8! clientCreateResp.body
  if clientCreateResp.status != 201 || (clientCreateStr.splitOn "\"placement_kind\":\"client\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 client mission create expected placement_kind=client: {clientCreateResp.status} {clientCreateStr}"
    return 1
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET tags='[\"managed-fake\",\"placement:managed_vm\",\"remote-node:auto-managed\"]' WHERE id='m-sm02-client';" #[]
  let clientSessBody := "{\"mission_id\":\"m-sm02-client\",\"role\":\"worker\",\"project\":\"orb\"}"
  let clientSessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {clientSessBody.utf8ByteSize}\r\n\r\n{clientSessBody}".toUTF8
  let .ok clientSessReq := parseRequest clientSessRaw none | do closeCoreStore store; return 1
  let .ok clientSessResp ← dispatchCoreRequest appSt clientSessReq nowSec | do closeCoreStore store; return 1
  let .ok clientSessJson := OrbBin.Json.parseBytes clientSessResp.body | do closeCoreStore store; return 1
  let clientMcpTok := (clientSessJson.fieldStr? "token").getD ""
  let badLimitCallBody := "{\"name\":\"memory_search_knowledge\",\"arguments\":{\"query\":\"Orb\",\"limit\":0}}"
  let clientCallRaw := s!"POST /api/mcp/call HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {clientMcpTok}\r\nContent-Length: {badLimitCallBody.utf8ByteSize}\r\n\r\n{badLimitCallBody}".toUTF8
  let .ok clientCallReq := parseRequest clientCallRaw none | do closeCoreStore store; return 1
  let .ok clientCallResp ← dispatchCoreRequest appSt clientCallReq nowSec | do closeCoreStore store; return 1
  let clientCallStr := String.fromUTF8! clientCallResp.body
  if clientCallResp.status != 200 || (clientCallStr.splitOn "untrusted managed compute nodes").length != 1 || (clientCallStr.splitOn "`limit` must be between").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 /api/mcp/call should ignore managed-* tags when placement_kind=client: {clientCallStr}"
    return 1
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET placement_kind='managed_vm', tags='[]' WHERE id='m-sm02-client';" #[]
  let .ok mgdCallReq := parseRequest clientCallRaw none | do closeCoreStore store; return 1
  let .ok mgdCallResp ← dispatchCoreRequest appSt mgdCallReq nowSec | do closeCoreStore store; return 1
  let mgdCallStr := String.fromUTF8! mgdCallResp.body
  if mgdCallResp.status != 200 || (mgdCallStr.splitOn "untrusted managed compute nodes").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 /api/mcp/call should deny typed placement_kind=managed_vm: {mgdCallStr}"
    return 1
  let vmCreateBody := "{\"id\":\"m-sm02-vm\",\"title\":\"Managed VM\",\"project\":\"orb\",\"remote_node_id\":\"auto-managed:boat:xlarge\"}"
  let vmCreateRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {vmCreateBody.utf8ByteSize}\r\n\r\n{vmCreateBody}".toUTF8
  let .ok vmCreateReq := parseRequest vmCreateRaw none | do closeCoreStore store; return 1
  let .ok vmCreateResp ← dispatchCoreRequest appSt vmCreateReq nowSec | do closeCoreStore store; return 1
  let vmCreateStr := String.fromUTF8! vmCreateResp.body
  if vmCreateResp.status != 201 || (vmCreateStr.splitOn "\"placement_kind\":\"managed_vm\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 auto-managed create expected placement_kind=managed_vm: {vmCreateResp.status} {vmCreateStr}"
    return 1
  let beginVmBody := "{\"run_id\":\"run-sm02-vm\",\"owner_epoch\":1}"
  let beginVmRaw := s!"POST /api/control/missions/m-sm02-vm/runs/begin HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {beginVmBody.utf8ByteSize}\r\n\r\n{beginVmBody}".toUTF8
  let .ok beginVmReq := parseRequest beginVmRaw none | do closeCoreStore store; return 1
  let .ok beginVmResp ← dispatchCoreRequest appSt beginVmReq nowSec | do closeCoreStore store; return 1
  let beginVmStr := String.fromUTF8! beginVmResp.body
  if beginVmResp.status != 201 || (beginVmStr.splitOn "\"placement_kind\":\"managed_vm\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-10 managed_vm beginMissionRun expected 201: {beginVmResp.status} {beginVmStr}"
    return 1
  let vmSessBody := "{\"mission_id\":\"m-sm02-vm\",\"role\":\"worker\",\"project\":\"orb\"}"
  let vmSessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {vmSessBody.utf8ByteSize}\r\n\r\n{vmSessBody}".toUTF8
  let .ok vmSessReq := parseRequest vmSessRaw none | do closeCoreStore store; return 1
  let .ok vmSessResp ← dispatchCoreRequest appSt vmSessReq nowSec | do closeCoreStore store; return 1
  let .ok vmSessJson := OrbBin.Json.parseBytes vmSessResp.body | do closeCoreStore store; return 1
  let vmMcpTok := (vmSessJson.fieldStr? "token").getD ""
  let vmCallBody := "{\"name\":\"memory_search_knowledge\",\"arguments\":{\"query\":\"Orb\"}}"
  let vmCallRaw := s!"POST /api/mcp/call HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {vmMcpTok}\r\nContent-Length: {vmCallBody.utf8ByteSize}\r\n\r\n{vmCallBody}".toUTF8
  let .ok vmCallReq := parseRequest vmCallRaw none | do closeCoreStore store; return 1
  let .ok vmCallResp ← dispatchCoreRequest appSt vmCallReq nowSec | do closeCoreStore store; return 1
  let vmCallStr := String.fromUTF8! vmCallResp.body
  if vmCallResp.status != 200 || (vmCallStr.splitOn "untrusted managed compute nodes").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 auto-managed /api/mcp/call should deny memory_search_knowledge: {vmCallStr}"
    return 1
  let bogusBeginBody := "{\"run_id\":\"run-sm02-bogus\",\"owner_epoch\":1}"
  let _ ← execParamQuery store.missionsDb "UPDATE missions SET placement_kind='' WHERE id='m-sm02-client';" #[]
  let bogusBeginRaw := s!"POST /api/control/missions/m-sm02-client/runs/begin HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {bogusBeginBody.utf8ByteSize}\r\n\r\n{bogusBeginBody}".toUTF8
  let .ok bogusBeginReq := parseRequest bogusBeginRaw none | do closeCoreStore store; return 1
  let .ok bogusBeginResp ← dispatchCoreRequest appSt bogusBeginReq nowSec | do closeCoreStore store; return 1
  let bogusBeginStr := String.fromUTF8! bogusBeginResp.body
  if bogusBeginResp.status != 400 || (bogusBeginStr.splitOn "invalid_placement_kind:").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-10 empty placement_kind expected 400: {bogusBeginResp.status} {bogusBeginStr}"
    return 1
  -- SEC-11 + delivered Library `spark-memory` parity: plain project without `spark-memory` is denied,
  -- whereas delivering `spark-memory` (audience includes `mission`) admits trusted executor `memory_*`.
  let sec11CreateBody := "{\"id\":\"m-sec11-perso\",\"title\":\"Perso Mission\",\"placement\":\"client\",\"project\":\"perso\"}"
  let sec11CreateRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {sec11CreateBody.utf8ByteSize}\r\n\r\n{sec11CreateBody}".toUTF8
  let .ok sec11CreateReq := parseRequest sec11CreateRaw none | do closeCoreStore store; return 1
  let .ok sec11CreateResp ← dispatchCoreRequest appSt sec11CreateReq nowSec | do closeCoreStore store; return 1
  if sec11CreateResp.status != 201 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SEC-11 mission create expected 201: {sec11CreateResp.status}"
    return 1
  let sec11SessBody := "{\"mission_id\":\"m-sec11-perso\",\"role\":\"worker\",\"project\":\"perso\"}"
  let sec11SessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {sec11SessBody.utf8ByteSize}\r\n\r\n{sec11SessBody}".toUTF8
  let .ok sec11SessReq := parseRequest sec11SessRaw none | do closeCoreStore store; return 1
  let .ok sec11SessResp ← dispatchCoreRequest appSt sec11SessReq nowSec | do closeCoreStore store; return 1
  let .ok sec11SessJson := OrbBin.Json.parseBytes sec11SessResp.body | do closeCoreStore store; return 1
  let sec11McpTok := (sec11SessJson.fieldStr? "token").getD ""
  let sec11TreeBody := "{\"name\":\"memory_get_knowledge_tree\",\"arguments\":{\"bank\":\"thomas\"}}"
  let sec11CallRaw := s!"POST /api/mcp/call HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {sec11McpTok}\r\nContent-Length: {sec11TreeBody.utf8ByteSize}\r\n\r\n{sec11TreeBody}".toUTF8
  let .ok sec11DenyReq := parseRequest sec11CallRaw none | do closeCoreStore store; return 1
  let .ok sec11DenyResp ← dispatchCoreRequest appSt sec11DenyReq nowSec | do closeCoreStore store; return 1
  let sec11DenyStr := String.fromUTF8! sec11DenyResp.body
  if sec11DenyResp.status != 200 || (sec11DenyStr.splitOn "Caller is not authorized to invoke `memory_*` tools").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SEC-11 plain project without spark-memory must deny executor: {sec11DenyStr}"
    return 1
  let .ok sec11OwnerRs ← execParamQuery store.missionsDb "SELECT COALESCE(owner_user_id,'') FROM missions WHERE id='m-sec11-perso';" #[]
    | do closeCoreStore store; return 1
  let sec11Owner := (sec11OwnerRs[1]?.bind (·[0]?)).getD ""
  let sparkSkillDir :=
    if OrbCore.Skills.isLibraryOwner sec11Owner appSt.bootstrapAdminId then
      System.FilePath.mk appSt.cfg.workingDir / ".sandboxed-sh" / "library" / "skills" / "spark-memory"
    else
      System.FilePath.mk store.rootDir / "library" / "users" / sec11Owner / "skills" / "spark-memory"
  IO.FS.createDirAll sparkSkillDir
  IO.FS.writeFile (sparkSkillDir / "SKILL.md")
    "---\nname: spark-memory\ndescription: Personal memory\nmetadata:\n  sandboxed:\n    audience: [mission, coordinator, local]\n---\nUse memory tools.\n"
  let .ok sec11AllowReq := parseRequest sec11CallRaw none | do closeCoreStore store; return 1
  let .ok sec11AllowResp ← dispatchCoreRequest appSt sec11AllowReq nowSec | do closeCoreStore store; return 1
  let sec11AllowStr := String.fromUTF8! sec11AllowResp.body
  try IO.FS.removeFile (sparkSkillDir / "SKILL.md") catch _ => pure ()
  try IO.FS.removeDir sparkSkillDir catch _ => pure ()
  if sec11AllowResp.status != 200 || (sec11AllowStr.splitOn "Caller is not authorized to invoke `memory_*` tools").length != 1 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: delivered spark-memory skill should pass memoryToolGate: {sec11AllowStr}"
    return 1

  -- Delivered `spark-memory` skill + approved secret grant authorization for executor missions
  -- (`SEC-11`: ordinary projects without `spark-memory` stay denied; projects receiving
  -- `spark-memory` via Library mission-audience delivery, project context, or an approved
  -- `HINDSIGHT_API_KEY` grant are admitted on trusted nodes and still denied on `managed_vm`).
  let prevLibPath ← IO.getEnv "LIBRARY_PATH"
  let prevMemUrl ← IO.getEnv "SPARK_MEMORY_MCP_BASE_URL"
  let prevMemTok ← IO.getEnv "SPARK_MEMORY_API_TOKEN"
  let testLibRoot := s!"{store.rootDir}/mem-auth-library"
  let .ok (authListenFd, authPort) ← tcpListen "127.0.0.1" 0 16
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: mem-auth loopback listen failed"; return 1
  let _ ← IO.asTask (prio := .dedicated) do
    for _ in [0:3] do
      if let .ok cfd ← tcpAcceptPoll authListenFd 5000 then
        let _ ← readHttpRequestFromFd cfd none 2000
        let body := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"structuredContent\":{\"hits\":[{\"path\":\"ethereum/glamsterdam.md\"}]}}}"
        let wire := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
        discard <| writeAll cfd wire false
        discard <| closeFd cfd
    discard <| closeFd authListenFd
  let authRc ←
    try
      OrbBin.PosixExt.setenvVar "LIBRARY_PATH" testLibRoot
      OrbBin.PosixExt.setenvVar "SPARK_MEMORY_MCP_BASE_URL" s!"http://127.0.0.1:{authPort}/mcp"
      OrbBin.PosixExt.setenvVar "SPARK_MEMORY_API_TOKEN" "hindsight-auth-test-tok"
      let appStMem : CoreAppState := { appSt with bootstrapAdminId := sec11Owner }
      let _ ← execParamQuery store.projectsDb
        "INSERT OR REPLACE INTO projects(slug,name,skills) VALUES('ethereum','Ethereum','[]');" #[]
      let ethCreateBody := "{\"id\":\"m-eth-mem\",\"title\":\"Glamsterdam\",\"placement\":\"managed\",\"project\":\"ethereum\"}"
      let ethCreateRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {ethCreateBody.utf8ByteSize}\r\n\r\n{ethCreateBody}".toUTF8
      let .ok ethCreateReq := parseRequest ethCreateRaw none | pure 1
      let .ok ethCreateResp ← dispatchCoreRequest appStMem ethCreateReq nowSec | pure 1
      if ethCreateResp.status != 201 then
        IO.eprintln s!"[orb-core-test] FAIL: mem-auth mission create failed: {ethCreateResp.status}"
        pure 1
      else
        let ethSessBody := "{\"mission_id\":\"m-eth-mem\",\"role\":\"worker\",\"project\":\"ethereum\"}"
        let ethSessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {ethSessBody.utf8ByteSize}\r\n\r\n{ethSessBody}".toUTF8
        let .ok ethSessReq := parseRequest ethSessRaw none | pure 1
        let .ok ethSessResp ← dispatchCoreRequest appStMem ethSessReq nowSec | pure 1
        let .ok ethSessJson := OrbBin.Json.parseBytes ethSessResp.body | pure 1
        let ethTok := (ethSessJson.fieldStr? "token").getD ""
        let callMem : IO String := do
          let body := "{\"name\":\"memory_search_knowledge\",\"arguments\":{\"query\":\"Glamsterdam\"}}"
          let raw := s!"POST /api/mcp/call HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {ethTok}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}".toUTF8
          let .ok req := parseRequest raw none | return ""
          let .ok resp ← dispatchCoreRequest appStMem req nowSec | return ""
          return String.fromUTF8! resp.body
        -- 1. Empty Library + empty projects.skills -> denied (`SEC-11`).
        IO.FS.createDirAll (System.FilePath.mk s!"{testLibRoot}/skills")
        let r1 ← callMem
        if (r1.splitOn "not authorized to invoke").length != 2 then
          IO.eprintln s!"[orb-core-test] FAIL: SEC-11 ordinary project without spark-memory should deny: {r1}"
          pure 1
        else
          -- 2. Library `spark-memory` with coordinator-only audience -> still denied for executor.
          let smDir := System.FilePath.mk s!"{testLibRoot}/skills/spark-memory"
          IO.FS.createDirAll smDir
          IO.FS.writeFile (smDir / "SKILL.md")
            "---\nname: spark-memory\nmetadata:\n  sandboxed:\n    audience: [coordinator, local]\n---\n"
          let r2 ← callMem
          if (r2.splitOn "not authorized to invoke").length != 2 then
            IO.eprintln s!"[orb-core-test] FAIL: coordinator-only spark-memory should deny executor: {r2}"
            pure 1
          else
            -- 3. Library `spark-memory` with `mission` audience -> admitted even with projects.skills=[].
            IO.FS.writeFile (smDir / "SKILL.md")
              "---\nname: spark-memory\nmetadata:\n  sandboxed:\n    audience: [mission, coordinator, local]\n---\n"
            let r3 ← callMem
            if (r3.splitOn "\"ok\":true").length != 2 || (r3.splitOn "ethereum/glamsterdam.md").length != 2 then
              IO.eprintln s!"[orb-core-test] FAIL: mission-audience Library spark-memory should admit executor: {r3}"
              pure 1
            else
              -- 4. Untrusted `managed_vm` placement stays denied even when Library delivers `spark-memory`.
              let _ ← execParamQuery store.missionsDb
                "UPDATE missions SET placement_kind='managed_vm' WHERE id='m-eth-mem';" #[]
              let r4 ← callMem
              let _ ← execParamQuery store.missionsDb
                "UPDATE missions SET placement_kind='managed' WHERE id='m-eth-mem';" #[]
              if (r4.splitOn "untrusted managed compute nodes").length != 2 then
                IO.eprintln s!"[orb-core-test] FAIL: managed_vm must stay denied with Library spark-memory: {r4}"
                pure 1
              else
                -- 5. Remove Library skill; project-context `project-files/ethereum/skills/spark-memory` admits.
                IO.FS.removeFile (smDir / "SKILL.md")
                let ctxSmDir := System.FilePath.mk s!"{appSt.cfg.workingDir}/project-files/ethereum/skills/spark-memory"
                IO.FS.createDirAll ctxSmDir
                IO.FS.writeFile (ctxSmDir / "SKILL.md") "---\nname: spark-memory\n---\n"
                let r5 ← callMem
                IO.FS.removeFile (ctxSmDir / "SKILL.md")
                if (r5.splitOn "\"ok\":true").length != 2 then
                  IO.eprintln s!"[orb-core-test] FAIL: project-context spark-memory should admit executor: {r5}"
                  pure 1
                else
                  -- 6. No skill anywhere, but active `HINDSIGHT_API_KEY` secret grant -> admitted.
                  let brokerPath := System.FilePath.mk s!"{store.rootDir}/secret_broker.json"
                  let brokerJson :=
                    "{\"grants\":[{\"id\":\"g-mem-1\",\"mission_id\":\"m-eth-mem\",\"requester_subject\":\"mission:m-eth-mem\",\"secret_name\":\"HINDSIGHT_API_KEY\",\"expires_at_epoch\":" ++
                    s!"{nowSec + 3600}" ++ "}]}"
                  IO.FS.writeFile brokerPath brokerJson
                  let r6 ← callMem
                  if (r6.splitOn "\"ok\":true").length != 2 then
                    IO.eprintln s!"[orb-core-test] FAIL: active HINDSIGHT_API_KEY grant should admit executor: {r6}"
                    pure 1
                  else
                    pure 0
    finally
      match prevLibPath with
      | some v => OrbBin.PosixExt.setenvVar "LIBRARY_PATH" v
      | none => OrbBin.PosixExt.unsetenvVar "LIBRARY_PATH"
      match prevMemUrl with
      | some v => OrbBin.PosixExt.setenvVar "SPARK_MEMORY_MCP_BASE_URL" v
      | none => OrbBin.PosixExt.unsetenvVar "SPARK_MEMORY_MCP_BASE_URL"
      match prevMemTok with
      | some v => OrbBin.PosixExt.setenvVar "SPARK_MEMORY_API_TOKEN" v
      | none => OrbBin.PosixExt.unsetenvVar "SPARK_MEMORY_API_TOKEN"
  if authRc != 0 then
    closeCoreStore store
    return 1
  return 0

def runCloudHandoffTests
    (tmpRoot : String) (store : CoreStore) (appSt : CoreAppState) (validJwt fixtureAdminId : String) (nowSec : UInt64) : IO UInt32 := do
  -- (c) Instant Paloma wakeup + SSE delta reducer (monotone cursor dedup across reconnects)
  let wake ← newCloudWorkerWakeup
  let g1 ← notifyCloudWorker wake
  let gObserved ← waitForCloudWake wake 0 1000
  let sseChunk :=
    "id: 1\nevent: text_delta\ndata: {\"delta\":\"Hello \"}\n\n" ++
    "id: 1\nevent: text_delta\ndata: {\"delta\":\"DUPLICATE\"}\n\n" ++
    "id: 2\nevent: text_delta\ndata: {\"delta\":\"world!\"}\n\n" ++
    "id: 3\nevent: completed\ndata: {\"status\":\"completed\"}\n\n"
  let (sseSt, sseEvs) := stepHermesSseChunk {} sseChunk
  if g1 != 1 || gObserved != 1 || sseSt.accumulatedText != "Hello world!" ||
     sseSt.lastCursor != 3 || sseSt.terminalStatus? != some "completed" || sseEvs.size != 3 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: Paloma wakeup or SSE monotone reducer mismatch: text={sseSt.accumulatedText} evs={sseEvs.size}"
    return 1

  -- (d) Cloud-to-workspace handoff & native mission fork (`POST /api/control/missions/:id/fork`)
  let cloudSrc : MissionRecord := {
    id := "m-paloma-1", title := "Quick Paloma Ask", status := "completed",
    ownerUserId := fixtureAdminId,
    backend := "cloud_hermes", modelOverride := "", workingDirectory := tmpRoot,
    updatedAt := "2026-11-07T00:00:00Z"
  }
  let .ok () ← insertNewMission store cloudSrc | do closeCoreStore store; return 1
  let emptyForkBody := "{\"id\":\"m-handoff-empty\",\"backend\":\"codex\"}"
  let emptyForkRaw := s!"POST /api/control/missions/m-paloma-1/fork HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {emptyForkBody.utf8ByteSize}\r\n\r\n{emptyForkBody}".toUTF8
  let .ok emptyForkReq := parseRequest emptyForkRaw none | do closeCoreStore store; return 1
  let .ok emptyForkResp ← dispatchCoreRequest appSt emptyForkReq nowSec | do closeCoreStore store; return 1
  if emptyForkResp.status != 422 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: empty cloud mission handoff should return 422, got {emptyForkResp.status}"
    return 1
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO cloud_executions(id,mission_id,provider,prompt,response_text,status,created_at,updated_at) VALUES('ce-1','m-paloma-1','hermes','Where is the memory spec?','In docs/specs/fast-memory-and-remote-skill-delivery.md.','completed','1','2');" #[]
  let btwCloudBody := "{\"id\":\"m-handoff-btw\",\"backend\":\"codex\",\"side_question\":true}"
  let btwCloudRaw := s!"POST /api/control/missions/m-paloma-1/fork HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {btwCloudBody.utf8ByteSize}\r\n\r\n{btwCloudBody}".toUTF8
  let .ok btwCloudReq := parseRequest btwCloudRaw none | do closeCoreStore store; return 1
  let .ok btwCloudResp ← dispatchCoreRequest appSt btwCloudReq nowSec | do closeCoreStore store; return 1
  if btwCloudResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cloud /btw side_question should return 400, got {btwCloudResp.status}"
    return 1
  let validHandoffBody := "{\"id\":\"m-handoff-ok\",\"backend\":\"codex\",\"remote_node_id\":\"babylon\",\"working_directory\":\"/var/lib/sandboxed-node/work/orb\"}"
  let validHandoffRaw := s!"POST /api/control/missions/m-paloma-1/fork HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {validHandoffBody.utf8ByteSize}\r\n\r\n{validHandoffBody}".toUTF8
  let .ok validHandoffReq := parseRequest validHandoffRaw none | do closeCoreStore store; return 1
  let .ok validHandoffResp ← dispatchCoreRequest appSt validHandoffReq nowSec | do closeCoreStore store; return 1
  let handoffStr := String.fromUTF8! validHandoffResp.body
  if validHandoffResp.status != 201 ||
     (handoffStr.splitOn "\"turns_copied\":2").length != 2 ||
     (handoffStr.splitOn "\"used_cloud_turns\":true").length != 2 ||
     (handoffStr.splitOn "\"fresh_workspace\":true").length != 2 ||
     (handoffStr.splitOn "\"placement_kind\":\"remote\"").length != 2 ||
     (handoffStr.splitOn "fork-workspace:").length != 1 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cloud-to-workspace handoff response mismatch: status={validHandoffResp.status} body={handoffStr}"
    return 1
  let beginBabBody := "{\"run_id\":\"run-handoff-babylon\",\"owner_epoch\":1}"
  let beginBabRaw := s!"POST /api/control/missions/m-handoff-ok/runs/begin HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {beginBabBody.utf8ByteSize}\r\n\r\n{beginBabBody}".toUTF8
  let .ok beginBabReq := parseRequest beginBabRaw none | do closeCoreStore store; return 1
  let .ok beginBabResp ← dispatchCoreRequest appSt beginBabReq nowSec | do closeCoreStore store; return 1
  let beginBabStr := String.fromUTF8! beginBabResp.body
  if beginBabResp.status != 201 || (beginBabStr.splitOn "\"placement_kind\":\"remote\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-10 fleet fork beginMissionRun expected 201 remote: {beginBabResp.status} {beginBabStr}"
    return 1
  let vmForkBody := "{\"id\":\"m-fork-vm\",\"backend\":\"codex\",\"remote_node_id\":\"auto-managed\",\"working_directory\":\"/var/lib/sandboxed-node/work/orb\"}"
  let vmForkRaw := s!"POST /api/control/missions/m-paloma-1/fork HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {vmForkBody.utf8ByteSize}\r\n\r\n{vmForkBody}".toUTF8
  let .ok vmForkReq := parseRequest vmForkRaw none | do closeCoreStore store; return 1
  let .ok vmForkResp ← dispatchCoreRequest appSt vmForkReq nowSec | do closeCoreStore store; return 1
  let vmForkStr := String.fromUTF8! vmForkResp.body
  if vmForkResp.status != 201 || (vmForkStr.splitOn "\"placement_kind\":\"managed_vm\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: auto-managed fork expected placement_kind=managed_vm: {vmForkResp.status} {vmForkStr}"
    return 1
  let beginForkBody := "{\"run_id\":\"run-fork-vm\",\"owner_epoch\":1}"
  let beginForkRaw := s!"POST /api/control/missions/m-fork-vm/runs/begin HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {beginForkBody.utf8ByteSize}\r\n\r\n{beginForkBody}".toUTF8
  let .ok beginForkReq := parseRequest beginForkRaw none | do closeCoreStore store; return 1
  let .ok beginForkResp ← dispatchCoreRequest appSt beginForkReq nowSec | do closeCoreStore store; return 1
  if beginForkResp.status != 201 || ((String.fromUTF8! beginForkResp.body).splitOn "\"placement_kind\":\"managed_vm\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-10 forked managed_vm beginMissionRun expected 201: {beginForkResp.status}"
    return 1
  let forkSessBody := "{\"mission_id\":\"m-fork-vm\",\"role\":\"worker\",\"project\":\"orb\"}"
  let forkSessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {forkSessBody.utf8ByteSize}\r\n\r\n{forkSessBody}".toUTF8
  let .ok forkSessReq := parseRequest forkSessRaw none | do closeCoreStore store; return 1
  let .ok forkSessResp ← dispatchCoreRequest appSt forkSessReq nowSec | do closeCoreStore store; return 1
  let .ok forkSessJson := OrbBin.Json.parseBytes forkSessResp.body | do closeCoreStore store; return 1
  let forkMcpTok := (forkSessJson.fieldStr? "token").getD ""
  let forkCallBody := "{\"name\":\"memory_search_knowledge\",\"arguments\":{\"query\":\"Orb\"}}"
  let forkCallRaw := s!"POST /api/mcp/call HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {forkMcpTok}\r\nContent-Length: {forkCallBody.utf8ByteSize}\r\n\r\n{forkCallBody}".toUTF8
  let .ok forkCallReq := parseRequest forkCallRaw none | do closeCoreStore store; return 1
  let .ok forkCallResp ← dispatchCoreRequest appSt forkCallReq nowSec | do closeCoreStore store; return 1
  if forkCallResp.status != 200 || ((String.fromUTF8! forkCallResp.body).splitOn "untrusted managed compute nodes").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 forked managed_vm /api/mcp/call should deny memory: {String.fromUTF8! forkCallResp.body}"
    return 1
  return 0

def runCyberAndSkillDeliveryTests
    (tmpRoot : String) (store : CoreStore) (appSt0 : CoreAppState) (validJwt fixtureAdminId : String) (nowSec : UInt64) : IO UInt32 := do
  let appSt := { appSt0 with cfg := { appSt0.cfg with workingDir := tmpRoot } }
  -- 1. `#1497` Codex Cyber Access + `/goal` fail-closed HTTP gates
  let capsRaw := s!"GET /api/control/cyber-capabilities?model=gpt-6.1-sol&mode=daybreak HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok capsReq := parseRequest capsRaw none | do closeCoreStore store; return 1
  let .ok capsResp ← dispatchCoreRequest appSt capsReq nowSec | do closeCoreStore store; return 1
  let capsStr := String.fromUTF8! capsResp.body
  if capsResp.status != 200 ||
     (capsStr.splitOn "\"version\":2").length != 2 ||
     (capsStr.splitOn "\"route_supported\":true").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /api/control/cyber-capabilities mismatch: {capsStr}"
    return 1

  -- `/goal` + explicit `daybreak` MUST fail closed (400) before creating a mission row
  let badGoalBody := "{\"id\":\"m-cyber-goal-bad\",\"backend\":\"codex\",\"model_override\":\"gpt-6.1-sol\",\"cyber_access\":\"daybreak\",\"prompt\":\"/goal audit kernel\"}"
  let badGoalRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {badGoalBody.utf8ByteSize}\r\n\r\n{badGoalBody}".toUTF8
  let .ok badGoalReq := parseRequest badGoalRaw none | do closeCoreStore store; return 1
  let .ok badGoalResp ← dispatchCoreRequest appSt badGoalReq nowSec | do closeCoreStore store; return 1
  if badGoalResp.status != 400 || (← getMission? store "m-cyber-goal-bad").isSome then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /goal with explicit cyber should fail closed without persisting mission, got {badGoalResp.status}"
    return 1

  -- Retired Daybreak alias MUST fail closed (400)
  let retiredBody := "{\"id\":\"m-cyber-retired\",\"backend\":\"codex\",\"model_override\":\"gpt-daybreak-blue-latest\",\"prompt\":\"hello\"}"
  let retiredRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {retiredBody.utf8ByteSize}\r\n\r\n{retiredBody}".toUTF8
  let .ok retiredReq := parseRequest retiredRaw none | do closeCoreStore store; return 1
  let .ok retiredResp ← dispatchCoreRequest appSt retiredReq nowSec | do closeCoreStore store; return 1
  if retiredResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: retired Daybreak alias should return 400, got {retiredResp.status}"
    return 1

  -- Path traversal mission id MUST fail closed (400) before creating a mission row or sidecar
  let badMidBody := "{\"id\":\"../escape\",\"backend\":\"codex\",\"model_override\":\"gpt-6.1-sol\",\"cyber_access\":\"daybreak\",\"prompt\":\"hello\"}"
  let badMidRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {badMidBody.utf8ByteSize}\r\n\r\n{badMidBody}".toUTF8
  let .ok badMidReq := parseRequest badMidRaw none | do closeCoreStore store; return 1
  let .ok badMidResp ← dispatchCoreRequest appSt badMidReq nowSec | do closeCoreStore store; return 1
  if badMidResp.status != 400 || !(isSafeMissionId "m-cyber-ok") || isSafeMissionId "../escape" ||
     (← writePending tmpRoot "../escape" { mode := .daybreak, revision := nilRevision }).isOk then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: unsafe missionId did not fail closed, got {badMidResp.status}"
    return 1

  -- Create Codex mission, PATCH cyber to `daybreak`, verify GET + conflicting `/api/control/message` (409) + `/goal` resume refusal (400)
  let okCodexBody := "{\"id\":\"m-cyber-ok\",\"backend\":\"codex\",\"model_override\":\"gpt-6.1-sol\",\"working_directory\":\"" ++ tmpRoot ++ "\"}"
  let okCodexRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {okCodexBody.utf8ByteSize}\r\n\r\n{okCodexBody}".toUTF8
  let .ok okCodexReq := parseRequest okCodexRaw none | do closeCoreStore store; return 1
  let .ok okCodexResp ← dispatchCoreRequest appSt okCodexReq nowSec | do closeCoreStore store; return 1
  if okCodexResp.status != 201 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: codex mission create failed: {okCodexResp.status}"
    return 1

  let patchCyberBody := "{\"mode\":\"daybreak\"}"
  let patchCyberRaw := s!"PATCH /api/control/missions/m-cyber-ok/cyber HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {patchCyberBody.utf8ByteSize}\r\n\r\n{patchCyberBody}".toUTF8
  let .ok patchCyberReq := parseRequest patchCyberRaw none | do closeCoreStore store; return 1
  let .ok patchCyberResp ← dispatchCoreRequest appSt patchCyberReq nowSec | do closeCoreStore store; return 1
  let getCyberRaw := s!"GET /api/control/missions/m-cyber-ok/cyber HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok getCyberReq := parseRequest getCyberRaw none | do closeCoreStore store; return 1
  let .ok getCyberResp ← dispatchCoreRequest appSt getCyberReq nowSec | do closeCoreStore store; return 1
  let getCyberStr := String.fromUTF8! getCyberResp.body
  let cyberRev := ((OrbBin.Json.parse getCyberStr).toOption.bind (·.fieldStr? "revision")).getD ""
  if patchCyberResp.status != 200 || getCyberResp.status != 200 || cyberRev.isEmpty ||
     (getCyberStr.splitOn "\"mode\":\"daybreak\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: PATCH/GET /cyber mismatch: patch={patchCyberResp.status} get={getCyberStr}"
    return 1

  -- Idle Codex follow-up omitting `cyber_access`/`cyber_revision` when explicit Daybreak is saved MUST return 409; stale `PATCH /cyber` `expected_revision` MUST return 409
  let omitCyberMsgBody := "{\"mission_id\":\"m-cyber-ok\",\"content\":\"ping\"}"
  let omitCyberMsgRaw := s!"POST /api/control/message HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {omitCyberMsgBody.utf8ByteSize}\r\n\r\n{omitCyberMsgBody}".toUTF8
  let .ok omitCyberMsgReq := parseRequest omitCyberMsgRaw none | do closeCoreStore store; return 1
  let .ok omitCyberMsgResp ← dispatchCoreRequest appSt omitCyberMsgReq nowSec | do closeCoreStore store; return 1
  let stalePatchBody := "{\"mode\":\"standard\",\"expected_revision\":\"00000000-0000-0000-0000-000000000001\"}"
  let stalePatchRaw := s!"PATCH /api/control/missions/m-cyber-ok/cyber HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {stalePatchBody.utf8ByteSize}\r\n\r\n{stalePatchBody}".toUTF8
  let .ok stalePatchReq := parseRequest stalePatchRaw none | do closeCoreStore store; return 1
  let .ok stalePatchResp ← dispatchCoreRequest appSt stalePatchReq nowSec | do closeCoreStore store; return 1
  if omitCyberMsgResp.status != 409 || stalePatchResp.status != 409 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cyber omission/stale-patch CAS mismatch: omit={omitCyberMsgResp.status} stalePatch={stalePatchResp.status}"
    return 1

  let conflictMsgBody := "{\"mission_id\":\"m-cyber-ok\",\"content\":\"ping\",\"cyber_access\":\"standard\"}"
  let conflictMsgRaw := s!"POST /api/control/message HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {conflictMsgBody.utf8ByteSize}\r\n\r\n{conflictMsgBody}".toUTF8
  let .ok conflictMsgReq := parseRequest conflictMsgRaw none | do closeCoreStore store; return 1
  let .ok conflictMsgResp ← dispatchCoreRequest appSt conflictMsgReq nowSec | do closeCoreStore store; return 1
  let resumeGoalBody := "{\"goal_mode\":true}"
  let resumeGoalRaw := s!"POST /api/control/missions/m-cyber-ok/resume HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {resumeGoalBody.utf8ByteSize}\r\n\r\n{resumeGoalBody}".toUTF8
  let .ok resumeGoalReq := parseRequest resumeGoalRaw none | do closeCoreStore store; return 1
  let .ok resumeGoalResp ← dispatchCoreRequest appSt resumeGoalReq nowSec | do closeCoreStore store; return 1
  if conflictMsgResp.status != 409 || resumeGoalResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cyber follow-up conflict/goal-resume mismatch: msg={conflictMsgResp.status} resume={resumeGoalResp.status}"
    return 1

  -- 2. `#1553` `/api/library/skill-delivery` + `/skill:<name>` validation
  let globalSkillDir := System.FilePath.mk store.rootDir / "library" / "users" / fixtureAdminId / "skills" / "lean-audit"
  let ctxSkillDir := System.FilePath.mk store.rootDir / "project-files" / s!"{fixtureAdminId}:orb" / "skills" / "orb-release"
  IO.FS.createDirAll globalSkillDir
  IO.FS.createDirAll ctxSkillDir
  IO.FS.writeFile (globalSkillDir / "SKILL.md") "---\ndescription: \"Audit formal Lean specs\"\n---\nCheck specs.\n"
  IO.FS.writeFile (ctxSkillDir / "SKILL.md") "Context-scoped release checklist.\n"

  let delivRaw := s!"GET /api/library/skill-delivery?project=orb HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok delivReq := parseRequest delivRaw none | do closeCoreStore store; return 1
  let .ok delivResp ← dispatchCoreRequest appSt delivReq nowSec | do closeCoreStore store; return 1
  let delivStr := String.fromUTF8! delivResp.body
  if delivResp.status != 200 ||
     (delivStr.splitOn "\"lean-audit\"").length != 2 ||
     (delivStr.splitOn "\"orb-release\"").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: /api/library/skill-delivery mismatch: {delivStr}"
    return 1

  -- Path traversal project slug rejected with 400
  let badProjRaw := s!"GET /api/library/skill-delivery?project=../etc HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
  let .ok badProjReq := parseRequest badProjRaw none | do closeCoreStore store; return 1
  let .ok badProjResp ← dispatchCoreRequest appSt badProjReq nowSec | do closeCoreStore store; return 1
  -- Undelivered skill rejected with 400; delivered skill accepted with 200
  let undelivMsgBody := s!"\{\"mission_id\":\"m-cyber-ok\",\"content\":\"run /skill:not-installed now\",\"cyber_access\":\"daybreak\",\"cyber_revision\":\"{cyberRev}\"}"
  let undelivMsgRaw := s!"POST /api/control/message HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {undelivMsgBody.utf8ByteSize}\r\n\r\n{undelivMsgBody}".toUTF8
  let .ok undelivMsgReq := parseRequest undelivMsgRaw none | do closeCoreStore store; return 1
  let .ok undelivMsgResp ← dispatchCoreRequest appSt undelivMsgReq nowSec | do closeCoreStore store; return 1
  -- Exercise directive construction only; TenantIsolationTests runs the actual child.
  let delivMsgBody := s!"\{\"mission_id\":\"m-cyber-ok\",\"spawn_harness\":false,\"content\":\"run /skill:lean-audit now\",\"cyber_access\":\"daybreak\",\"cyber_revision\":\"{cyberRev}\"}"
  let delivMsgRaw := s!"POST /api/control/message HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {delivMsgBody.utf8ByteSize}\r\n\r\n{delivMsgBody}".toUTF8
  let .ok delivMsgReq := parseRequest delivMsgRaw none | do closeCoreStore store; return 1
  let .ok delivMsgResp ← dispatchCoreRequest appSt delivMsgReq nowSec | do closeCoreStore store; return 1
  let delivMsgStr := String.fromUTF8! delivMsgResp.body
  if badProjResp.status != 400 || undelivMsgResp.status != 400 || delivMsgResp.status != 200 ||
     (delivMsgStr.splitOn "Selected skills (load before performing the current request):").length != 2 ||
     (delivMsgStr.splitOn ".agents/skills/lean-audit/SKILL.md").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: skill-delivery gate/directive mismatch: badProj={badProjResp.status} undeliv={undelivMsgResp.status} deliv={delivMsgResp.status} body={delivMsgStr}"
    return 1

  -- Idle follow-up MUST have promoted `.next.json` to `{mid}.json` and written execution binding (`remote-launch:m-cyber-ok`)
  let .ok committedSel ← readCommittedSelection tmpRoot "m-cyber-ok" | do closeCoreStore store; return 1
  let boundKey? ← readBinding? tmpRoot "m-cyber-ok"
  if committedSel.mode != .daybreak || boundKey?.map (·.key) != some "remote-launch:m-cyber-ok" then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cyber pending selection was not promoted/bound on idle launch"
    return 1

  -- Active mission MUST reject `PATCH /api/control/missions/:id/cyber` with 409
  discard <| execParamQuery store.missionsDb "UPDATE missions SET status='active' WHERE id='m-cyber-ok';" #[]
  let patchActiveBody := "{\"mode\":\"standard\"}"
  let patchActiveRaw := s!"PATCH /api/control/missions/m-cyber-ok/cyber HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {patchActiveBody.utf8ByteSize}\r\n\r\n{patchActiveBody}".toUTF8
  let .ok patchActiveReq := parseRequest patchActiveRaw none | do closeCoreStore store; return 1
  let .ok patchActiveResp ← dispatchCoreRequest appSt patchActiveReq nowSec | do closeCoreStore store; return 1
  if patchActiveResp.status != 409 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: active mission PATCH /cyber should return 409, got {patchActiveResp.status}"
    return 1

  -- `/v1/responses` proxy enforcement: non-existent mission key -> 403; unsupported intermediary target -> 400
  let proxyTok := if appSt.cfg.proxySecret.isEmpty then validJwt else appSt.cfg.proxySecret
  let ghostProxyBody := "{\"model\":\"gpt-6.1-sol\",\"input\":\"hi\"}"
  let ghostProxyRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {proxyTok}\r\nX-Sandboxed-Execution-Key: remote-launch:m-ghost-nonexistent\r\nContent-Length: {ghostProxyBody.utf8ByteSize}\r\n\r\n{ghostProxyBody}".toUTF8
  let .ok ghostProxyReq := parseRequest ghostProxyRaw none | do closeCoreStore store; return 1
  let .ok ghostProxyResp ← dispatchCoreRequest appSt ghostProxyReq nowSec | do closeCoreStore store; return 1
  let prevChains ← appSt.chainsRef.get
  appSt.chainsRef.set #[{
    id := "codex-bad-intermediary", name := "Bad Intermediary",
    targets := #[{
      accountId := "intermediary-1", provider := "openai",
      baseUrl := "https://proxy.example.invalid/v1", apiKey := "sk-test", modelId := "gpt-6.1-sol"
    }]
  }]
  let boundProxyRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {proxyTok}\r\nX-Sandboxed-Execution-Key: remote-launch:m-cyber-ok\r\nContent-Length: {ghostProxyBody.utf8ByteSize}\r\n\r\n{ghostProxyBody}".toUTF8
  let .ok boundProxyReq := parseRequest boundProxyRaw none | do closeCoreStore store; return 1
  let .ok boundProxyResp ← dispatchCoreRequest appSt boundProxyReq nowSec | do closeCoreStore store; return 1
  appSt.chainsRef.set prevChains
  if ghostProxyResp.status != 403 || boundProxyResp.status != 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: proxy execution-key / intermediary cyber gating mismatch: ghost={ghostProxyResp.status} intermediary={boundProxyResp.status}"
    return 1
  return 0

def runR5bManagedStoreTests (prodValid : CoreConfig) : IO UInt32 := do
  let r5Ts ← IO.monoNanosNow
  let r5Root := s!"/tmp/orb-core-r5b-{r5Ts}"
  IO.FS.createDirAll r5Root
  let memRej ← openManagedComputeStore ":memory:"
  if memRej.isOk then
    IO.eprintln "[orb-core-test] FAIL: openManagedComputeStore accepted :memory:"
    return 1
  let .ok mst ← openManagedComputeStore s!"{r5Root}/managed_compute.db"
    | do IO.eprintln "[orb-core-test] FAIL: openManagedComputeStore failed"; return 1
  let .ok () ← sealProviderSecret r5Root "boat" "boat-secret-token-r5b"
    | do closeManagedComputeStore mst; IO.eprintln "[orb-core-test] FAIL: sealProviderSecret failed"; return 1
  let secStat ← OrbBin.PosixExt.statPath (managedSecretPath r5Root "boat").toString
  let keyStat ← OrbBin.PosixExt.statPath (managedMasterKeyPath r5Root).toString
  let dirStat ← OrbBin.PosixExt.statPath (managedSecretDir r5Root).toString
  let rawCipher ← IO.FS.readBinFile (managedSecretPath r5Root "boat")
  let rawMasterKey ← IO.FS.readBinFile (managedMasterKeyPath r5Root)
  let managedSecretRej ← openProviderSecret r5Root "boat" true true
  let missionSecretRej ← openProviderSecret r5Root "boat" false false
  let .ok openedSecret ← openProviderSecret r5Root "boat" false true
    | do closeManagedComputeStore mst; IO.eprintln "[orb-core-test] FAIL: openProviderSecret failed"; return 1
  if managedSecretRej.isOk || missionSecretRej.isOk || openedSecret != "boat-secret-token-r5b" ||
     (secStat.mode &&& 0o777) != 0o600 || (keyStat.mode &&& 0o777) != 0o600 ||
     (dirStat.mode &&& 0o777) != 0o700 || rawMasterKey.size != 32 ||
     rawCipher.extract 0 32 == rawMasterKey ||
     (((String.fromUTF8? rawCipher).getD "").splitOn "boat-secret-token-r5b").length > 1 ||
     admitCoreReservedSecret true true != 512 || admitCoreReservedSecret false false != 512 ||
     admitCoreReservedSecret false true != 257 then
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: CoreReserved secret gate, 0600 mode, or AEAD round-trip failed"
    return 1
  let adapterOk :=
    match observeProviderPayload "boat" "m1" 200 (.obj #[("state", .str "running"), ("spent_cents", .nat 12)]),
          observeProviderPayload "leanci" "m2" 200 (.obj #[("status", .str "halted")]),
          observeProviderPayload "leanci" "m2b" 200 (.obj #[("status", .str "reaped")]),
          observeProviderPayload "hetzner" "m3" 200 (.obj #[("status", .str "off")]),
          observeProviderPayload "vastai" "m4" 200 (.obj #[("state", .str "exited")]),
          observeProviderPayload "scaleway" "m5" 200 (.obj #[("state", .str "stopped_in_place")]),
          observeProviderPayload "colab" "m6" 404 (.obj #[]) with
    | .ok o1, .ok o2, .ok o2b, .ok o3, .ok o4, .ok o5, .ok o6 =>
      o1.observedStatus == "ready" && !o1.orphaned && o1.spentCents == 12 &&
      o2.provider == "leanci" && o2.observedStatus == "stopped" &&
      o2b.provider == "leanci" && o2b.observedStatus == "destroyed" && o2b.orphaned &&
      o3.observedStatus == "stopped" &&
      o4.observedStatus == "stopped" && o5.observedStatus == "stopped" &&
      o6.orphaned && (observeProviderPayload "aws" "m7" 200 (.obj #[])).isOk == false &&
      canonicalizeProvider "lean.ci" == "leanci"
    | _, _, _, _, _, _, _ => false
  if !adapterOk then
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: pure ProviderObservation adapter check failed"
    return 1
  let .ok optStore ← openManagedComputeStore s!"{r5Root}/managed_opt_in.db"
    | do closeManagedComputeStore mst; IO.eprintln "[orb-core-test] FAIL: opt-in store open failed"; return 1
  let insertRow (id provider owner : String) : IO Bool := do
    return (← execParamQuery optStore.db
      ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
       "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id) " ++
       "VALUES(?1,?1,?2,'small','destroyed','',60,0,0,1,0,'user','',0,0,?3);") #[id, provider, owner]).isOk
  let seeded := (← insertRow "opt-1" "leanci" "u-used") && (← insertRow "opt-2" "colab" "") &&
    (← insertRow "opt-3" "leanci" "u-off") && (← insertRow "opt-4" "boat" "u-boat")
  let explicitOff := (← setUserManagedPref optStore "u-off" "leanci" false "t0").isOk
  let explicitOn := (← setUserManagedPref optStore "u-thomas" "colab" true "t0").isOk
  let firstRun := (← migrateManagedProviderOptIns optStore "u-admin" "t1").isOk
  let laterOn := (← setUserManagedPref optStore "u-late" "leanci" false "t2").isOk
  discard <| insertRow "opt-5" "leanci" "u-late"
  let secondRun := (← migrateManagedProviderOptIns optStore "u-admin" "t3").isOk
  let prefsOf (uid : String) := getUserManagedPrefs optStore uid
  let used ← prefsOf "u-used"
  let admin ← prefsOf "u-admin"
  let off ← prefsOf "u-off"
  let thomas ← prefsOf "u-thomas"
  let late ← prefsOf "u-late"
  let boatOnly ← prefsOf "u-boat"
  let fresh ← prefsOf "u-fresh"
  closeManagedComputeStore optStore
  if !seeded || !explicitOff || !explicitOn || !firstRun || !laterOn || !secondRun ||
      !isUserManagedProviderEnabled used "leanci" || isUserManagedProviderEnabled used "colab" ||
      !isUserManagedProviderEnabled admin "colab" || isUserManagedProviderEnabled admin "leanci" ||
      isUserManagedProviderEnabled off "leanci" || !isUserManagedProviderEnabled thomas "colab" ||
      isUserManagedProviderEnabled late "leanci" || !boatOnly.isEmpty ||
      !isUserManagedProviderEnabled boatOnly "boat" || isUserManagedProviderEnabled boatOnly "leanci" ||
      !fresh.isEmpty || !isUserManagedProviderEnabled fresh "boat" ||
      isUserManagedProviderEnabled fresh "leanci" || isUserManagedProviderEnabled fresh "colab" then
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: managed provider opt-in migration must be one-time, evidence-based and preserve explicit prefs"
    return 1
  let catalogCalls ← IO.mkRef (0 : Nat)
  let catalogTransport : ManagedProvider.Transport := fun req => do
    catalogCalls.modify (· + 1)
    if req.path.startsWith "/vms/capabilities" then
      return .ok (200, .obj #[("pool", .obj #[("online_engines", .nat 0)])])
    return .ok (404, .null)
  let baseCatalog := (OrbBin.Json.parse (renderManagedProvidersJson { enabled := true, boatEnabled := true })).toOption.getD .null
  let observedCatalog ← observeManagedProviderCatalog r5Root baseCatalog (some catalogTransport) (← IO.mkRef #[])
  let sizesOf (catalog : OrbBin.Json.JVal) (p : String) :=
    ((catalog.asArr?.getD #[]).find? (·.fieldStr? "provider" == some p)).bind (·.fieldArr? "sizes") |>.map (·.size)
  let boatOf (catalog : OrbBin.Json.JVal) := (catalog.asArr?.getD #[]).find? (·.fieldStr? "provider" == some "boat")
  let callsAfterObserve ← catalogCalls.get
  let noLeanci ← observeManagedProviderCatalog r5Root (.arr #[]) (some catalogTransport) (← IO.mkRef #[])
  if sizesOf baseCatalog "leanci" != some ManagedProvider.leanciProfiles.size || sizesOf observedCatalog "leanci" != some 0 ||
      boatOf observedCatalog != boatOf baseCatalog || callsAfterObserve != 1 ||
      noLeanci != .arr #[] || (← catalogCalls.get) != 1 then
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: managed catalog must render observed lean.ci capacity through catalogFieldsObserved"
    return 1
  let fleet0 : ManagedFleetState := { enabled := true, boatEnabled := true }
  let vm0 : ManagedMachine := {
    id := "mm-r5b-1", sandboxName := "orb-managed-mm-r5b-1", provider := "boat",
    size := "small", spentCents := 25, nodeBootEpoch := 1, deletableAtSec := 100
  }
  let .ok reservedVm ← provisionManagedMachine mst fleet0 vm0 50
    | do closeManagedComputeStore mst; IO.eprintln "[orb-core-test] FAIL: provisionManagedMachine failed"; return 1
  if reservedVm.status != "provisioning" || reservedVm.lastPollSec != 0 ||
      reservedVm.createdAtSec != 50 || reservedVm.expiresAtSec != 3650 then
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: a reservation must not manufacture readiness"
    return 1
  let .ok () ← bindManagedProviderId mst vm0.id "boat-boot-1" 1
    | do closeManagedComputeStore mst; return 1
  let some (boundVm, _) ← getManagedMachine? mst vm0.id
    | do closeManagedComputeStore mst; return 1
  if boundVm.id != vm0.id || boundVm.providerId != "boat-boot-1" || boundVm.status != "provisioning" then
    closeManagedComputeStore mst
    return 1
  let .ok () ← putEnrollmentToken mst "mm-r5b-1" "enroll-boot-1"
    | do closeManagedComputeStore mst; return 1
  let .ok r5Store ← openCoreStore s!"{r5Root}/core"
    | do closeManagedComputeStore mst; return 1
  let r5ManagedRef ← IO.mkRef fleet0
  let r5ChainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let r5CooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let r5SeqRef ← IO.mkRef (1 : UInt64)
  let r5App : CoreAppState := {
    cfg := prodValid, store := r5Store, searchIdx? := none,
    managedRef := r5ManagedRef, chainsRef := r5ChainsRef,
    proxyCooldownsRef := r5CooldownsRef, seqRef := r5SeqRef,
    managedStore? := some mst
  }
  let .ok badPollReq := parseRequest "GET /api/managed-machines/relay/poll HTTP/1.1\r\nHost: 127.0.0.1\r\nx-orb-machine-id: mm-r5b-1\r\n\r\n".toUTF8 none
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok badPollResp ← dispatchCoreRequest r5App badPollReq 64
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if badPollResp.status != 401 then
    closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let enrollBody := "{\"machine_id\":\"mm-r5b-1\",\"enroll_token\":\"enroll-boot-1\"}"
  let enrollRaw := s!"POST /api/managed-machines/enroll HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {enrollBody.utf8ByteSize}\r\n\r\n{enrollBody}".toUTF8
  let .ok enrollReq := parseRequest enrollRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok enrollResp ← dispatchCoreRequest r5App enrollReq 65 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok enrollJson := OrbBin.Json.parseBytes enrollResp.body | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let nodeTok1 := (enrollJson.fieldStr? "node_token").getD ""
  let replayEnroll ← enrollManagedNode mst "mm-r5b-1" "enroll-boot-1" (some 1)
  if enrollResp.status != 200 || nodeTok1.isEmpty || replayEnroll.isOk then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: HTTP enroll or replay rejection failed"
    return 1
  let some (enrolledVm, _) ← getManagedMachine? mst vm0.id
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if enrolledVm.status != "provisioning" || enrolledVm.lastPollSec != 0 then
    closeCoreStore r5Store; closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: enrollment alone must not mark ready"
    return 1
  let readyPollRaw := s!"GET /api/managed-machines/relay/poll HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {nodeTok1}\r\nx-orb-machine-id: mm-r5b-1\r\nx-orb-boot-epoch: 1\r\n\r\n".toUTF8
  let .ok readyPollReq := parseRequest readyPollRaw none
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok readyPollResp ← dispatchCoreRequest r5App readyPollReq 66
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let some (polledVm, polledSlice) ← getManagedMachine? mst vm0.id
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if readyPollResp.status != 200 || polledVm.status != "ready" || polledVm.lastPollSec != 66 ||
      polledSlice.activeComputeEligible != 1 || polledVm.providerId != "boat-boot-1" then
    closeCoreStore r5Store; closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: authenticated poll must commit readiness and provider identity"
    return 1
  let .ok claim1 ← applyVmClaim mst "mm-r5b-1" "m-owner-1" {
    opCode := Orb.ManagedNode.ClaimOp.encode .claim, ownerInLineage := 1, ownerSuperseded := 0,
    vmLive := 1, activeComputeEligible := 1, presentedReservation := 10, presentedBootEpoch := 1
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let dupClaim ← applyVmClaim mst "mm-r5b-1" "m-owner-1" {
    opCode := Orb.ManagedNode.ClaimOp.encode .claim, ownerInLineage := 1, ownerSuperseded := 0,
    vmLive := 1, activeComputeEligible := 1, presentedReservation := 10, presentedBootEpoch := 1
  }
  if dupClaim.isOk || claim1.reservationId != 10 then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: duplicate claim was not rejected"
    return 1
  let earlyDestroy ← applyVmLifecycle mst "mm-r5b-1" {
    opCode := Orb.ManagedNode.VmOp.encode .destroy, ownerLive := 0, idleElapsed := 1,
    presentedBootEpoch := 1, nowEpoch := 60
  }
  if earlyDestroy.isOk then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: destroy inside deletable_at lease was accepted"
    return 1
  let .ok () ← enqueueRelayCommand mst "mm-r5b-1" "cmd-http" "{\"op\":\"echo\"}"
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let pollRaw := s!"GET /api/managed-machines/relay/poll HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {nodeTok1}\r\nx-orb-machine-id: mm-r5b-1\r\n\r\n".toUTF8
  let .ok pollReq := parseRequest pollRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok pollResp ← dispatchCoreRequest r5App pollReq 68 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let staleLeaseBody := "{\"id\":\"cmd-http\",\"lease_id\":999}"
  let staleLeaseRaw := s!"POST /api/managed-machines/relay/respond HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {nodeTok1}\r\nx-orb-machine-id: mm-r5b-1\r\nContent-Length: {staleLeaseBody.utf8ByteSize}\r\n\r\n{staleLeaseBody}".toUTF8
  let .ok staleLeaseReq := parseRequest staleLeaseRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok staleLeaseResp ← dispatchCoreRequest r5App staleLeaseReq 69 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let ackBody := "{\"id\":\"cmd-http\",\"lease_id\":1}"
  let ackRaw := s!"POST /api/managed-machines/relay/respond HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {nodeTok1}\r\nx-orb-machine-id: mm-r5b-1\r\nx-orb-boot-epoch: 1\r\nContent-Length: {ackBody.utf8ByteSize}\r\n\r\n{ackBody}".toUTF8
  let .ok ackReq := parseRequest ackRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok ackResp ← dispatchCoreRequest r5App ackReq 69 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok opAdminId ← bootstrapUsersAndBackfill r5Store #[("admin", prodValid.dashboardPassword)] "60"
    | return 1
  let .ok () ← backfillManagedMachineOwner mst opAdminId
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let opJwt := mintSessionTokenV2 prodValid.jwtSecret opAdminId "admin" 1 3660
  let .ok () ← upsertMission r5Store {
    id := "m-owner-1", title := "Managed VM Owner", status := "active",
    ownerUserId := opAdminId,
    backend := "codex", modelOverride := "", workingDirectory := r5Root,
    project := "orb", placementKind := "managed", updatedAt := "70"
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let ownerSessBody := "{\"mission_id\":\"m-owner-1\",\"role\":\"worker\",\"project\":\"orb\"}"
  let ownerSessRaw := s!"POST /api/mcp/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {opJwt}\r\nContent-Length: {ownerSessBody.utf8ByteSize}\r\n\r\n{ownerSessBody}".toUTF8
  let .ok ownerSessReq := parseRequest ownerSessRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok ownerSessResp ← dispatchCoreRequest r5App ownerSessReq 70 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok ownerSessJson := OrbBin.Json.parseBytes ownerSessResp.body | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let ownerMcpTok := (ownerSessJson.fieldStr? "token").getD ""
  let ownerMemBody := "{\"name\":\"memory_search_knowledge\",\"arguments\":{\"query\":\"Orb\"}}"
  let ownerMemRaw := s!"POST /api/mcp/call HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {ownerMcpTok}\r\nContent-Length: {ownerMemBody.utf8ByteSize}\r\n\r\n{ownerMemBody}".toUTF8
  let .ok ownerMemReq := parseRequest ownerMemRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok ownerMemResp ← dispatchCoreRequest r5App ownerMemReq 70 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if ownerMemResp.status != 200 || (((String.fromUTF8? ownerMemResp.body).getD "").splitOn "untrusted managed compute nodes").length != 2 then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln s!"[orb-core-test] FAIL: SM-02 managedStore active VM claim did not deny memory_search_knowledge: {(String.fromUTF8? ownerMemResp.body).getD ""}"
    return 1
  let mmListRaw := s!"GET /api/managed-machines HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {opJwt}\r\n\r\n".toUTF8
  let .ok mmListReq := parseRequest mmListRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok mmListResp ← dispatchCoreRequest r5App mmListReq 70 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let rnListRaw := s!"GET /api/remote-nodes HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {opJwt}\r\n\r\n".toUTF8
  let .ok rnListReq := parseRequest rnListRaw none | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok rnListResp ← dispatchCoreRequest r5App rnListReq 70 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if pollResp.status != 200 || staleLeaseResp.status != 409 || ackResp.status != 200 ||
     mmListResp.status != 200 || rnListResp.status != 200 ||
     (((String.fromUTF8? mmListResp.body).getD "").splitOn "\"mm-r5b-1\"").length <= 1 ||
     (((String.fromUTF8? rnListResp.body).getD "").splitOn "\"managed-mm-r5b-1\"").length <= 1 then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln s!"[orb-core-test] FAIL: HTTP relay poll/respond or operator fleet routes failed: poll={pollResp.status} stale={staleLeaseResp.status} ack={ackResp.status} machines={mmListResp.status}:{String.fromUTF8! mmListResp.body} nodes={rnListResp.status}:{String.fromUTF8! rnListResp.body}"
    return 1
  let .ok () ← enqueueRelayCommand mst "mm-r5b-1" "cmd-1" "{\"op\":\"ping\"}"
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok (some leased1) ← pollRelayLease mst "mm-r5b-1" 1 70 80
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok none ← pollRelayLease mst "mm-r5b-1" 1 70 80
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok releasedCmd ← expireRelayLease mst "cmd-1" 85 1
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok (some leased2) ← pollRelayLease mst "mm-r5b-1" 1 85 96
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let staleLeaseAck ← stepRelayCommand mst "cmd-1" {
    opCode := Orb.ManagedNode.RelayOp.encode .ack, presentedLeaseId := leased1.heldLeaseId,
    presentedBootEpoch := 1, nowEpoch := 86
  }
  let .ok uncCmd ← stepRelayCommand mst "cmd-1" {
    opCode := Orb.ManagedNode.RelayOp.encode .markUncertain, presentedLeaseId := leased2.heldLeaseId,
    presentedBootEpoch := 1, nowEpoch := 87
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let uncRetry ← expireRelayLease mst "cmd-1" 120 1
  let .ok recCmd ← stepRelayCommand mst "cmd-1" {
    opCode := Orb.ManagedNode.RelayOp.encode .reconcile, presentedLeaseId := leased2.heldLeaseId,
    presentedBootEpoch := 1, nowEpoch := 88
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if leased1.phaseCode != 1 || leased2.heldLeaseId <= leased1.heldLeaseId || staleLeaseAck.isOk ||
     releasedCmd.phaseCode != 0 || uncCmd.phaseCode != 3 ||
     uncRetry.isOk || recCmd.phaseCode != 2 then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: leased relay transitions violated SM-19"
    return 1
  let .ok _ ← applyProviderObservation mst { provider := "boat", machineId := "mm-r5b-1", observedStatus := "stopped" } 90 0 0
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let sameBootResume ← applyVmLifecycle mst "mm-r5b-1" {
    opCode := Orb.ManagedNode.VmOp.encode .resume, ownerLive := 0, idleElapsed := 0,
    presentedBootEpoch := 1, nowEpoch := 95
  }
  let .ok (resumedSlice, _) ← applyVmLifecycle mst "mm-r5b-1" {
    opCode := Orb.ManagedNode.VmOp.encode .resume, ownerLive := 0, idleElapsed := 0,
    presentedBootEpoch := 2, nowEpoch := 95
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let staleNodeAuth ← authenticateNodeToken mst "mm-r5b-1" nodeTok1 (some 1)
  let .ok stalePollResp ← dispatchCoreRequest r5App pollReq 96 | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  if stalePollResp.status != 410 then
    closeCoreStore r5Store
    closeManagedComputeStore mst
    IO.eprintln "[orb-core-test] FAIL: superseded boot token did not return HTTP 410 on /relay/poll"
    return 1
  let staleClaim ← applyVmClaim mst "mm-r5b-1" "m-owner-2" {
    opCode := Orb.ManagedNode.ClaimOp.encode .claim, ownerInLineage := 1, ownerSuperseded := 0,
    vmLive := 1, activeComputeEligible := 1, presentedReservation := 11, presentedBootEpoch := 1
  }
  let .ok claimBoot2 ← applyVmClaim mst "mm-r5b-1" "m-owner-2" {
    opCode := Orb.ManagedNode.ClaimOp.encode .claim, ownerInLineage := 1, ownerSuperseded := 0,
    vmLive := 1, activeComputeEligible := 1, presentedReservation := 11, presentedBootEpoch := 2
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let .ok _ ← applyVmClaim mst "mm-r5b-1" "m-owner-2" {
    opCode := Orb.ManagedNode.ClaimOp.encode .release, ownerInLineage := 1, ownerSuperseded := 0,
    vmLive := 1, activeComputeEligible := 1, presentedReservation := 11, presentedBootEpoch := 2
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let sameBootReplace ← applyVmLifecycle mst "mm-r5b-1" {
    opCode := Orb.ManagedNode.VmOp.encode .replace, ownerLive := 0, idleElapsed := 0,
    presentedBootEpoch := 2, nowEpoch := 120
  }
  let .ok (replacedSlice, _) ← applyVmLifecycle mst "mm-r5b-1" {
    opCode := Orb.ManagedNode.VmOp.encode .replace, ownerLive := 0, idleElapsed := 0,
    presentedBootEpoch := 3, nowEpoch := 120
  } | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  let wrongProviderRej := (← applyProviderObservation mst
    { provider := "hetzner", machineId := "mm-r5b-1", observedStatus := "destroyed", orphaned := true } 150 0 1).isOk
  let .ok closeEffs ← applyProviderObservation mst
    { provider := "boat", machineId := "mm-r5b-1", observedStatus := "destroyed", orphaned := true } 150 0 1
    | do closeCoreStore r5Store; closeManagedComputeStore mst; return 1
  closeCoreStore r5Store
  closeManagedComputeStore mst
  IO.FS.removeDirAll r5Root
  if sameBootResume.isOk || resumedSlice.nodeBootEpoch != 2 || sameBootReplace.isOk ||
     replacedSlice.nodeBootEpoch != 3 || staleNodeAuth.isOk ||
     staleClaim.isOk || claimBoot2.claimBoot != 2 || wrongProviderRej ||
     !closeEffs.contains (.closeCostLedger 3) then
    IO.eprintln "[orb-core-test] FAIL: boot-epoch fence or closeCostLedger invariant failed"
    return 1
  return 0

def runR7CoreTests (prodValid : CoreConfig) : IO UInt32 := do
  if verifyInboxCas 1 1 1 1 1 4 4 0 != 1 ||
     verifyInboxCas 1 1 1 1 1 4 5 0 != 0 ||
     verifyContextOpCas 1 1 1 1 1 7 7 1 1 != 1 ||
     verifyContextOpCas 1 1 1 1 1 7 3 1 1 != 0 ||
     verifyContextOpCas 1 1 1 1 1 0 0 0 1 != 0 ||
     verifyContextOpCas 1 1 1 1 1 0 0 0 0 != 1 ||
     verifyDeployRecheck 1 2 0 9 9 4 4 10 20 8 8 != 257 ||
     verifyDeployRecheck 1 2 0 9 9 4 5 10 20 8 8 == 257 ||
     Orb.Kernel.deployGateStep 1 1 0 1 0 1 0 0 != 1 ||
     Orb.Kernel.authToctouExecuteStep 2 0 9 9 4 4 10 20 8 8 != 257 then
    IO.eprintln "[orb-core-test] FAIL: R7 kernel gates rejected their own witnesses"
    return 1
  let r7Ts ← IO.monoNanosNow
  let r7Root := s!"/tmp/orb-core-r7-{r7Ts}"
  let .ok store ← openCoreStore r7Root
    | do IO.eprintln "[orb-core-test] FAIL: R7 openCoreStore failed"; return 1
  let managedRef ← IO.mkRef { enabled := true }
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (1 : UInt64)
  let bunkerRef ← IO.mkRef (0 : UInt8)
  let app : CoreAppState := {
    cfg := { prodValid with workingDir := r7Root }, store := store, searchIdx? := none,
    managedRef := managedRef, chainsRef := chainsRef,
    proxyCooldownsRef := cooldownsRef, seqRef := seqRef,
    bunkerStateRef? := some bunkerRef
  }
  let nowSec ← coreEpochSec
  let .ok fixtureAdminId ← bootstrapUsersAndBackfill store #[("admin", prodValid.dashboardPassword)] s!"{nowSec}"
    | return 1
  let jwt := mintSessionTokenV2 prodValid.jwtSecret fixtureAdminId "admin" 1 (nowSec + 3600)
  let dispatch (raw : String) : IO (Option CoreHttpResponse) := do
    match parseRequest raw.toUTF8 none with
    | .ok req =>
      match ← dispatchCoreRequest app req nowSec with
      | .ok resp => return some resp
      | .error _ => return none
    | .error _ => return none
  let unauth ← dispatch "GET /api/control/inbox-state HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
  let get0 ← dispatch s!"GET /api/control/inbox-state HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let prefBody := "{\"clientId\":\"c1\",\"mutationSeq\":1,\"expectedVersion\":0,\"aiSummary\":true,\"includeAutonomous\":false,\"model\":\"m\",\"inboxEnabled\":true}"
  let prefRaw := s!"PUT /api/control/inbox-state/preferences HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {prefBody.utf8ByteSize}\r\n\r\n{prefBody}"
  let put1 ← dispatch prefRaw
  let replay ← dispatch prefRaw
  let staleBody := "{\"clientId\":\"c2\",\"mutationSeq\":2,\"expectedVersion\":0,\"aiSummary\":false,\"includeAutonomous\":true,\"model\":\"n\"}"
  let stale ← dispatch s!"PUT /api/control/inbox-state/preferences HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {staleBody.utf8ByteSize}\r\n\r\n{staleBody}"
  let seenBody := "{\"clientId\":\"c1\",\"mutationSeq\":3,\"expectedVersion\":0,\"stamp\":9}"
  let seen ← dispatch s!"PUT /api/control/inbox-state/seen/q%2F1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {seenBody.utf8ByteSize}\r\n\r\n{seenBody}"
  let negSeenBody := "{\"clientId\":\"c1\",\"mutationSeq\":4,\"expectedVersion\":1,\"stamp\":-1}"
  let negSeen ← dispatch s!"PUT /api/control/inbox-state/seen/q%2F1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {negSeenBody.utf8ByteSize}\r\n\r\n{negSeenBody}"
  let get1 ← dispatch s!"GET /api/control/inbox-state HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let zeroSeenBody := "{\"clientId\":\"c1\",\"mutationSeq\":5,\"expectedVersion\":2,\"stamp\":0}"
  let badStamp ← dispatch s!"PUT /api/control/inbox-state/seen/q%2F1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {zeroSeenBody.utf8ByteSize}\r\n\r\n{zeroSeenBody}"
  let g0 := (get0.map (·.body)).bind String.fromUTF8? |>.getD ""
  let p1 := (put1.map (·.body)).bind String.fromUTF8? |>.getD ""
  let rp := (replay.map (·.body)).bind String.fromUTF8? |>.getD ""
  let stl := (stale.map (·.body)).bind String.fromUTF8? |>.getD ""
  let g1 := (get1.map (·.body)).bind String.fromUTF8? |>.getD ""
  if unauth.map (·.status) != some 401 || get0.map (·.status) != some 200 ||
     (g0.splitOn "_versions").length < 2 || put1.map (·.status) != some 200 ||
     (p1.splitOn "\"preferences\":1").length < 2 || replay.map (·.status) != some 200 ||
     (rp.splitOn "\"replayed\":true").length < 2 || stale.map (·.status) != some 409 ||
     (stl.splitOn "_versions").length < 2 || seen.map (·.status) != some 200 ||
     negSeen.map (·.status) != some 200 ||
     (g1.splitOn "\"seen:q/1\":-1").length < 2 || badStamp.map (·.status) != some 400 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: inbox CAS wire contract mismatch: {g1}"
    return 1
  let blob := "project-context-bytes".toUTF8
  let blobRaw := s!"POST /api/projects/orb/context/blobs HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {blob.size}\r\n\r\nproject-context-bytes"
  let blobResp ← dispatch blobRaw
  let blobJson := (blobResp.map (·.body)).bind String.fromUTF8? |>.getD ""
  let hash := (OrbBin.Json.parse blobJson).toOption.bind (·.fieldStr? "hash") |>.getD ""
  let readBlob ← dispatch s!"GET /api/projects/orb/context/blobs/{hash} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let opBody := s!"\{\"id\":\"op-1\",\"path\":\"docs/a.txt\",\"base\":null,\"hash\":\"{hash}\",\"directory\":false,\"delete\":false,\"source\":\"Orb\"}"
  let opResp ← dispatch s!"POST /api/projects/orb/context/operations HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {opBody.utf8ByteSize}\r\n\r\n{opBody}"
  let staleOp := s!"\{\"id\":\"op-2\",\"path\":\"docs/a.txt\",\"base\":0,\"hash\":\"{hash}\",\"directory\":false,\"delete\":false,\"source\":\"Orb\"}"
  let staleOpResp ← dispatch s!"POST /api/projects/orb/context/operations HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {staleOp.utf8ByteSize}\r\n\r\n{staleOp}"
  let conflicts ← dispatch s!"GET /api/projects/orb/context/conflicts HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let manifest ← dispatch s!"GET /api/projects/orb/context/manifest HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let historyResp ← dispatch s!"GET /api/projects/orb/context/history HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let streamResp ← dispatch s!"GET /api/projects/orb/context/stream HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let travBody := "{\"id\":\"op-3\",\"path\":\"../x\",\"delete\":true}"
  let traversal ← dispatch s!"POST /api/projects/orb/context/operations HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {travBody.utf8ByteSize}\r\n\r\n{travBody}"
   let blobDirStat ← OrbBin.PosixExt.statPath (contextBlobDir r7Root s!"{fixtureAdminId}:orb").toString
  let fiveMib := ByteArray.mk (Array.replicate (5 * 1024 * 1024) (65 : UInt8))
  let fiveMibStatus ← do
    let hdrs := s!"POST /api/projects/orb/context/blobs HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {fiveMib.size}\r\n\r\n".toUTF8
    match parseCoreHttpRequest (hdrs ++ fiveMib) with
    | .ok req =>
      match ← dispatchCoreRequest app req nowSec with
      | .ok resp => pure (some resp.status)
      | .error _ => pure none
    | .error _ => pure none
  let big := ByteArray.mk (Array.replicate (contextFileLimit + 1) (1 : UInt8))
  let bigHttp ← do
    let hdrs := s!"POST /api/projects/orb/context/blobs HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {big.size}\r\n\r\n".toUTF8
    match parseCoreHttpRequest (hdrs ++ big) with
    | .ok req =>
      match ← dispatchCoreRequest app req nowSec with
      | .ok resp => pure (some resp.status)
      | .error _ => pure none
    | .error e => pure (some (statusForParseError e))
  let opText := (opResp.map (·.body)).bind String.fromUTF8? |>.getD ""
  let staleText := (staleOpResp.map (·.body)).bind String.fromUTF8? |>.getD ""
  let conflictText := (conflicts.map (·.body)).bind String.fromUTF8? |>.getD ""
   let manifestText := (manifest.map (·.body)).bind String.fromUTF8? |>.getD ""
   let sameOp := s!"\{\"id\":\"op-same\",\"path\":\"docs/a.txt\",\"base\":null,\"hash\":\"{hash}\",\"directory\":false,\"delete\":false}"
   let sameResp ← dispatch s!"POST /api/projects/orb/context/operations HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {sameOp.utf8ByteSize}\r\n\r\n{sameOp}"
   let blob2 := "other-context-bytes".toUTF8
   let blob2Resp ← dispatch s!"POST /api/projects/orb/context/blobs HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {blob2.size}\r\n\r\nother-context-bytes"
   let hash2 := ((blob2Resp.map (·.body)).bind String.fromUTF8?).bind (fun s => (OrbBin.Json.parse s).toOption.bind (·.fieldStr? "hash")) |>.getD ""
   let clashOp := s!"\{\"id\":\"op-clash\",\"path\":\"docs/a.txt\",\"base\":null,\"hash\":\"{hash2}\",\"directory\":false,\"delete\":false,\"source\":\"Agent\"}"
   let clashResp ← dispatch s!"POST /api/projects/orb/context/operations HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {clashOp.utf8ByteSize}\r\n\r\n{clashOp}"
   let conflicts2 ← dispatch s!"GET /api/projects/orb/context/conflicts HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
   let conflict2Text := (conflicts2.map (·.body)).bind String.fromUTF8? |>.getD ""
   let conflict2Jv := (OrbBin.Json.parse conflict2Text).toOption.getD (.obj #[])
   let op2Obj? := conflict2Jv.field? "op-2"
   let clashObj? := conflict2Jv.field? "op-clash"
   let resolveOp := s!"\{\"id\":\"op-resolve\",\"path\":\"docs/a.txt\",\"base\":1,\"hash\":\"{hash2}\",\"directory\":false,\"delete\":false,\"source\":\"Orb\"}"
   let resolveResp ← dispatch s!"POST /api/projects/orb/context/conflicts/op-clash HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {resolveOp.utf8ByteSize}\r\n\r\n{resolveOp}"
   let missingConflictOp := s!"\{\"id\":\"op-missing-conf\",\"path\":\"docs/a.txt\",\"base\":2,\"hash\":\"{hash2}\",\"directory\":false,\"delete\":false,\"source\":\"Orb\"}"
   let missingConflictResp ← dispatch s!"POST /api/projects/orb/context/conflicts/no-such-id HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {missingConflictOp.utf8ByteSize}\r\n\r\n{missingConflictOp}"
   let conflicts3 ← dispatch s!"GET /api/projects/orb/context/conflicts HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
   let conflict3Jv := ((conflicts3.map (·.body)).bind String.fromUTF8?).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD (.obj #[])
   let history2Resp ← dispatch s!"GET /api/projects/orb/context/history HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
   let historyText := (historyResp.map (·.body)).bind String.fromUTF8? |>.getD ""
   let history2Text := (history2Resp.map (·.body)).bind String.fromUTF8? |>.getD ""
   let historyArr := match OrbBin.Json.parse historyText with | .ok (.arr xs) => xs | _ => #[]
   let history2Arr := match OrbBin.Json.parse history2Text with | .ok (.arr xs) => xs | _ => #[]
   let sameText := (sameResp.map (·.body)).bind String.fromUTF8? |>.getD ""
   let clashText := (clashResp.map (·.body)).bind String.fromUTF8? |>.getD ""
   if blobResp.map (·.status) != some 200 || !isSha256Hex hash ||
      (blobDirStat.mode &&& 0o777) != 0o700 ||
      readBlob.map (·.status) != some 200 || readBlob.map (·.body) != some blob ||
      opResp.map (·.status) != some 200 || (opText.splitOn "\"conflict\":false").length < 2 ||
      staleOpResp.map (·.status) != some 200 || (staleText.splitOn "\"conflict\":true").length < 2 ||
      sameResp.map (·.status) != some 200 || (sameText.splitOn "\"conflict\":false").length < 2 ||
      clashResp.map (·.status) != some 200 || (clashText.splitOn "\"conflict\":true").length < 2 ||
      (conflictText.splitOn "\"op-2\"").length < 2 ||
      op2Obj?.bind (·.fieldStr? "path") != some "docs/a.txt" ||
      op2Obj?.bind (·.fieldNat? "base") != some 0 ||
      op2Obj?.bind (·.fieldStr? "hash") != some hash ||
      op2Obj?.bind (·.fieldBool? "directory") != some false ||
      op2Obj?.bind (·.fieldBool? "delete") != some false ||
      op2Obj?.bind (·.fieldStr? "source") != some "Orb" ||
      clashObj?.bind (·.fieldStr? "path") != some "docs/a.txt" ||
      clashObj?.bind (·.field? "base") != some .null ||
      clashObj?.bind (·.fieldStr? "source") != some "Agent" ||
      resolveResp.map (·.status) != some 200 ||
      missingConflictResp.map (·.status) != some 404 ||
      (conflict3Jv.field? "op-clash").isSome ||
      historyResp.map (·.status) != some 200 || historyArr.size != 1 ||
      (historyArr[0]?).bind (·.fieldNat? "revision") != some 1 ||
      (historyArr[0]?).bind (·.fieldStr? "path") != some "docs/a.txt" ||
      (historyArr[0]?).bind (·.fieldStr? "source") != some "Orb" ||
      history2Arr.size != 2 ||
      (history2Arr[0]?).bind (·.fieldNat? "revision") != some 1 ||
      (history2Arr[1]?).bind (·.fieldNat? "revision") != some 2 ||
      streamResp.map (·.status) != some 200 ||
      streamResp.map (·.contentType) != some "text/event-stream" ||
      streamResp.map (fun r => r.bodyStream?.isSome) != some true ||
      (manifestText.splitOn "\"docs/a.txt\"").length < 2 ||
      (stl.splitOn "\"preferences\":1").length < 2 ||
      traversal.map (·.status) != some 400 || fiveMibStatus != some 200 || bigHttp != some 413 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: project context wire contract mismatch: {manifestText}"
    return 1
   for (path, expectedStatus, expectedBody) in [
       ("controller", 200, "{\"job\":null}"),
       ("crons", 200, "{\"jobs\":[]}"),
       ("task-board", 410, "{\"error\":\"removed\"}")] do
     let response ← dispatch s!"GET /api/projects/orb/{path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
     if response.map (·.status) != some expectedStatus ||
         (response.map (·.body)).bind String.fromUTF8? != some expectedBody then
       closeCoreStore store
       IO.eprintln s!"[orb-core-test] FAIL: removed project route {path}"
       return 1
   -- Deleting the `crons` folder must not delete crons/automations and must not be resurrected by archived (or legacy tag-archived) missions.
   let mkCronsBody := "{\"path\":\"crons\"}"
   let mkCronsResp ← dispatch s!"POST /api/projects/orb/file/mkdir HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {mkCronsBody.utf8ByteSize}\r\n\r\n{mkCronsBody}"
   let r7OrbSlug := s!"{fixtureAdminId}:orb"
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO missions(id,title,status,backend,project,folder,owner_user_id) VALUES('m-arch-cron','Old cron run','acknowledged','codex',?1,'crons',?2);" #[r7OrbSlug, fixtureAdminId]
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO missions(id,title,status,backend,project,folder,tags,owner_user_id) VALUES('3e18a8a5-legacy','Legacy tag-archived in crons','awaiting_user','codex',?1,'crons','[\"archived\",\"placement:client\"]',?2);" #[r7OrbSlug, fixtureAdminId]
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO missions(id,title,status,backend,project,folder,tags,owner_user_id) VALUES('3e18a8a6-phantom','Legacy tag-archived phantom orb','awaiting_user','antigravity',?1,'phantom-orb','[\"archived\"]',?2);" #[r7OrbSlug, fixtureAdminId]
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO missions(id,title,status,backend,project,folder,tags,owner_user_id) VALUES('3e18a8a7-orbarch','Legacy orb-archived sub','completed','codex',?1,'phantom-sub/leaf','[\"orb-archived\"]',?2);" #[r7OrbSlug, fixtureAdminId]
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO missions(id,title,status,backend,project,folder,tags,owner_user_id) VALUES('3e18a8a8-live','Active unarchived folder','awaiting_user','codex',?1,'live-folder','[\"placement:client\"]',?2);" #[r7OrbSlug, fixtureAdminId]
   -- A live launched child is listed under its parent, so its own `folder` never holds a folder open.
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO missions(id,title,status,backend,project,folder,parent_mission_id,tags,owner_user_id) VALUES('3e18a8a9-child','Launched worker','awaiting_user','codex',?1,'infrastructure','3e18a8a8-live','[]',?2);" #[r7OrbSlug, fixtureAdminId]
   let _ ← execParamQuery store.missionsDb
     "INSERT INTO mission_automations(id,mission_id,cron_expr,prompt,enabled,created_at) VALUES('auto-keep','m-arch-cron','0 * * * *','keep',1,'2026-11-26T00:00:00Z');" #[]
   let _ ← execParamQuery store.projectsDb
     "INSERT INTO project_crons(slug,job_id,folder) VALUES('orb','cron-keep','crons');" #[]
   let delCronsResp ← dispatch s!"DELETE /api/projects/orb/file?path=crons HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
   let filesAfterDel ← dispatch s!"GET /api/projects/orb/files HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
   let filesAfterDelText := (filesAfterDel.map (·.body)).bind String.fromUTF8? |>.getD ""
   let phantomTransferBody := "{\"path\":\"phantom-orb\",\"destination\":\"phantom-renamed\"}"
   let phantomTransferResp ← dispatch s!"POST /api/projects/orb/file/transfer HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {phantomTransferBody.utf8ByteSize}\r\n\r\n{phantomTransferBody}"
   let .ok pcKeep ← execParamQuery store.projectsDb "SELECT COUNT(*) FROM project_crons WHERE slug='orb' AND job_id='cron-keep';" #[] | do closeCoreStore store; return 1
   let .ok maKeep ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM mission_automations WHERE id='auto-keep';" #[] | do closeCoreStore store; return 1
   if mkCronsResp.map (·.status) != some 200 ||
       delCronsResp.map (·.status) != some 200 ||
       filesAfterDel.map (·.status) != some 200 ||
       (filesAfterDelText.splitOn "\"crons\"").length >= 2 ||
       (filesAfterDelText.splitOn "\"phantom-orb\"").length >= 2 ||
       (filesAfterDelText.splitOn "\"phantom-sub\"").length >= 2 ||
       (filesAfterDelText.splitOn "\"live-folder\"").length < 2 ||
       (filesAfterDelText.splitOn "\"infrastructure\"").length >= 2 ||
       phantomTransferResp.map (·.status) != some 404 ||
       cell pcKeep[1]! 0 != "1" || cell maKeep[1]! 0 != "1" then
     closeCoreStore store
     IO.eprintln s!"[orb-core-test] FAIL: crons/tag-archived folder synthesis contract mismatch: files={filesAfterDelText} transfer={phantomTransferResp.map (·.status)}"
     return 1
   let dryBody := "{\"service\":\"sandboxed-sh-dev\",\"dry_run\":true}"
   let noLease ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nX-Paloma-Approval: approved\r\nContent-Length: {dryBody.utf8ByteSize}\r\n\r\n{dryBody}"
   let privExp := nowSec + 240
   let .ok () ← upsertPrivilegeLease store {
     grantId := "grant-r7", leaseToken := "lease-r7-live-01", missionId := "m-r7",
     targetHost := "self", scope := "service_deploy", allowedUnitsJson := "[\"sandboxed-sh-dev.service\"]",
     requireForceCmd := false, biometricSigned := true, revoked := false, expiresAtEpoch := privExp,
     sessionScoped := false
   } | do closeCoreStore store; return 1
   let dryBody2 := "{\"service\":\"sandboxed-sh-dev\",\"dry_run\":true,\"lease_token\":\"lease-r7-live-01\"}"
   let dry ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {dryBody2.utf8ByteSize}\r\n\r\n{dryBody2}"
   let dryText := (dry.map (·.body)).bind String.fromUTF8? |>.getD ""
   let prodLie := "{\"service\":\"sandboxed-sh\",\"dry_run\":true,\"is_prod\":false,\"lease_token\":\"lease-r7-unsigned\"}"
   let .ok () ← upsertPrivilegeLease store {
     grantId := "grant-unsigned", leaseToken := "lease-r7-unsigned", missionId := "m-r7",
     targetHost := "self", scope := "service_deploy", allowedUnitsJson := "[\"*\"]",
     requireForceCmd := false, biometricSigned := false, revoked := false, expiresAtEpoch := privExp,
     sessionScoped := false
   } | do closeCoreStore store; return 1
   let prodDeny ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {prodLie.utf8ByteSize}\r\n\r\n{prodLie}"
   let some liveLease ← lookupPrivilegeLease? store "lease-r7-live-01" | do closeCoreStore store; return 1
   let deb0 ← observeDeployLive store "sandboxed-sh-dev.service" false true false (some liveLease) nowSec
   let _ ← persistDeployReceipt store {
     unitName := "sandboxed-sh-dev.service", observedDigest := 1, execDigest := 1,
     verdictCode := 257, verdict := "admitted", dryRun := false, restart := false
   } s!"{nowSec - 10}"
   let deb1 ← observeDeployLive store "sandboxed-sh-dev.service" false true false (some liveLease) nowSec
   let _ ← execParamQuery store.missionsDb
     "UPDATE deploy_receipts SET created_at=?1 WHERE unit_name='sandboxed-sh-dev.service';" #[s!"{nowSec - 60}"]
   let badUnitBody := "{\"service\":\"../evil\",\"dry_run\":true}"
   let badUnit ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {badUnitBody.utf8ByteSize}\r\n\r\n{badUnitBody}"
   let defaultDryBody := "{\"service\":\"../evil\"}"
   let defaultDryUnit ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {defaultDryBody.utf8ByteSize}\r\n\r\n{defaultDryBody}"
   let noDryNoLeaseBody := "{\"expected_service\":\"sandboxed-sh-dev.service\"}"
   let noDryNoLease ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {noDryNoLeaseBody.utf8ByteSize}\r\n\r\n{noDryNoLeaseBody}"
   let privVerifyBody := "{\"mission_id\":\"m-r7\",\"lease_token\":\"lease-r7-live-01\",\"target_host\":\"self\",\"executing_host\":\"self\",\"command\":\"systemctl restart sandboxed-sh-dev.service\",\"argv\":[\"systemctl\",\"restart\",\"sandboxed-sh-dev.service\"]}"
   let privVerifyRaw := s!"POST /api/privilege-access/verify-and-log HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {privVerifyBody.utf8ByteSize}\r\n\r\n{privVerifyBody}"
   let privOk ← dispatch privVerifyRaw
   let privOkText := (privOk.map (·.body)).bind String.fromUTF8? |>.getD ""
   let .ok () ← writePersistedBunkerState store 1 | do closeCoreStore store; return 1
   bunkerRef.set 1
   let privBunker ← dispatch privVerifyRaw
   let privBunkerText := (privBunker.map (·.body)).bind String.fromUTF8? |>.getD ""
   let bunker ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {dryBody2.utf8ByteSize}\r\n\r\n{dryBody2}"
   let bunkerText := (bunker.map (·.body)).bind String.fromUTF8? |>.getD ""
   let .ok () ← writePersistedBunkerState store 0 | do closeCoreStore store; return 1
   bunkerRef.set 0
   let shPayload := "{\"expected_service\":\"sandboxed-sh-dev.service\",\"force\":false,\"skip_build\":true,\"repo_path\":\"/tmp/orb\",\"calling_mission_id\":\"m-r7\",\"git_ref\":\"HEAD\",\"dry_run\":true}"
   let hdrLeaseDeploy ← dispatch s!"POST /api/system/deploy HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nX-Orb-Lease: lease-r7-live-01\r\nContent-Length: {shPayload.utf8ByteSize}\r\n\r\n{shPayload}"
   let hdrLeaseText := (hdrLeaseDeploy.map (·.body)).bind String.fromUTF8? |>.getD ""
   let .ok () ← upsertPrivilegeLease store {
     grantId := "grant-revoke", leaseToken := "lease-r7-revoke-01", missionId := "m-r7",
     targetHost := "self", scope := "service_deploy", allowedUnitsJson := "[\"sandboxed-sh-dev.service\"]",
     requireForceCmd := false, biometricSigned := true, revoked := false,
     expiresAtEpoch := privExp, leaseEpoch := 42, sessionScoped := false
   } | do closeCoreStore store; return 1
   let some preRevokeLease ← lookupPrivilegeLease? store "lease-r7-revoke-01" | do closeCoreStore store; return 1
   let revokeObs ← observeDeployLive store "sandboxed-sh-dev.service" false false false (some preRevokeLease) nowSec
   let .ok () ← upsertPrivilegeLease store { preRevokeLease with revoked := true } | do closeCoreStore store; return 1
   let revokeRestarted ← IO.mkRef false
   let reobserveRevoked : IO DeployObservation := do
     let cur? ← lookupPrivilegeLease? store "lease-r7-revoke-01"
     observeDeployLive store "sandboxed-sh-dev.service" false false false cur? nowSec
   let .ok revokeRcpt ← runGuardedDeploy store revokeObs reobserveRevoked false s!"{nowSec}"
       (some (fun _ => do revokeRestarted.set true; return .ok ()))
     | do closeCoreStore store; return 1
   let wasRevokeRestarted ← revokeRestarted.get
   let postRevokeObs ← reobserveRevoked
   let restartCalled ← IO.mkRef false
   let driftObs : DeployObservation := {
     unitName := "sandboxed-sh.service", isProd := true, serviceMatches := true,
     callingOnSelf := false, debounceOk := true, forceFlag := false, biometric := true,
     bunkerState := 0, liveWriters := 0, principalKind := 2, targetId := 1,
     leaseEpoch := nowSec + 300, expiryTick := nowSec + 300, digest := 777, nowTick := nowSec
   }
   let driftLive := { driftObs with leaseEpoch := 0, expiryTick := 0 }
   let .ok driftRcpt ← runGuardedDeploy store driftObs (pure driftLive) false s!"{nowSec}"
       (some (fun _ => do restartCalled.set true; return .ok ()))
     | do closeCoreStore store; return 1
   let wasRestarted ← restartCalled.get
   let execFailRes ← runGuardedDeploy store driftObs (pure driftObs) false s!"{nowSec}"
       (some (fun _ => pure (.error "boom")))
   let failRows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM deploy_receipts WHERE verdict='exec_failed';" #[]
   let nExecFailed := match failRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
   let admRows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM deploy_receipts WHERE unit_name='sandboxed-sh.service' AND verdict='admitted';" #[]
   let nFalseAdmitted := match admRows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 99
   let rows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM deploy_receipts;" #[]
   let nReceipts := match rows with | .ok rs => ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 | .error _ => 0
   closeCoreStore store
   let runCli (root : String) (args : Array String) : IO (Nat × String) :=
     IO.FS.withTempFile fun output path => do
       let env ← OrbBin.PosixExt.environList
       let env := env.filter fun e => !e.startsWith "WORKING_DIR=" && !e.startsWith "DEV_MODE="
       let sp ← OrbBin.PosixExt.spawnPgrp "/bin/sh"
         (#["-c", "out=$1; shift; exec \"$@\" >\"$out\" 2>&1", "sh", path.toString,
            "./lean/OrbCore/.lake/build/bin/orb-core", "deploy", "--service", "sandboxed-sh-dev.service", "--dry-run"] ++ args)
         (env ++ #[s!"WORKING_DIR={root}", "DEV_MODE=true"]) false true false
       let status ← OrbBin.PosixExt.waitPgrpBounded sp.pid 30000
       let bytes ← output.read 8192
       return (status, (String.fromUTF8? bytes).getD "")
   let (cliNoLease, noLeaseOutput) ← runCli r7Root #[]
   if cliNoLease != 1 || (noLeaseOutput.splitOn "--lease is required").length < 2 then
     IO.FS.removeDirAll r7Root
     IO.eprintln s!"[orb-core-test] FAIL: CLI without lease: rc={cliNoLease} output={noLeaseOutput}"
     return 1
   let cliSubRoot := s!"{r7Root}-cli"
   let .ok cliStore ← openCoreStore s!"{cliSubRoot}/.sandboxed-sh" | do IO.FS.removeDirAll r7Root; return 1
   let .ok () ← upsertPrivilegeLease cliStore {
     grantId := "grant-cli", leaseToken := "lease-r7-cli-01", missionId := "m-cli",
     targetHost := "self", scope := "service_deploy", allowedUnitsJson := "[\"sandboxed-sh-dev.service\"]",
     requireForceCmd := false, biometricSigned := true, revoked := false, expiresAtEpoch := privExp,
     sessionScoped := false
   } | do closeCoreStore cliStore; IO.FS.removeDirAll r7Root; return 1
   closeCoreStore cliStore
   let (cliWithLease, leaseOutput) ← runCli cliSubRoot #["--lease", "lease-r7-cli-01", "--force"]
   IO.FS.removeDirAll cliSubRoot
   IO.FS.removeDirAll r7Root
   if       noLease.map (·.status) != some 403 ||
      noDryNoLease.map (·.status) != some 403 ||
      defaultDryUnit.map (·.status) != some 400 ||
      dry.map (·.status) != some 200 || (dryText.splitOn "dry_run_admitted").length < 2 ||
      prodDeny.map (·.status) != some 409 ||
      deb0.debounceOk != true || deb1.debounceOk != false ||
      badUnit.map (·.status) != some 400 ||
      privOk.map (·.status) != some 200 ||
      (privOkText.splitOn "\"bunker_state\":0").length < 2 ||
      (privOkText.splitOn s!"\"expires_at\":{privExp}").length < 2 ||
      (privOkText.splitOn s!"\"lease_epoch\":{privExp}").length < 2 ||
      privBunker.map (·.status) != some 403 ||
      (privBunkerText.splitOn "\"bunker_state\":1").length < 2 ||
      (privBunkerText.splitOn "\"allow_exec\":false").length < 2 ||
      bunker.map (·.status) != some 409 ||
      (bunkerText.splitOn "gate_denied").length < 2 ||
      driftRcpt.verdict != "reconciliation_required" || driftRcpt.restart || wasRestarted ||
      hdrLeaseDeploy.map (·.status) != some 200 || (hdrLeaseText.splitOn "dry_run_admitted").length < 2 ||
      revokeObs.leaseEpoch != 42 || postRevokeObs.leaseEpoch != 0 ||
      revokeRcpt.verdict != "reconciliation_required" || revokeRcpt.verdictCode != 516 ||
      revokeRcpt.restart || wasRevokeRestarted ||
      execFailRes.isOk || nExecFailed != 1 || nFalseAdmitted != 0 ||
      cliWithLease != 0 || (leaseOutput.splitOn "dry_run_admitted").length < 2 ||
      nReceipts < 2 then
    IO.eprintln s!"[orb-core-test] FAIL: guarded deploy / privilege bunker wire contract mismatch: hdr={hdrLeaseDeploy.map (·.status)}:{hdrLeaseText} revObs={revokeObs.leaseEpoch}->{postRevokeObs.leaseEpoch} revRcpt={revokeRcpt.verdict}:{revokeRcpt.verdictCode} cliWith={cliWithLease}:{leaseOutput} ok={privOkText} bunker={privBunkerText}"
    return 1
   return 0

end OrbCore.SelfTest
