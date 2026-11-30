/-
  OrbCore.SelfTest.Proxy: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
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

def runR4dUnitTests (r4dRoot : String) (r4dChain : RoutingChain) : IO UInt32 := do
  -- (A) `OrbCore.Proxy`: sticky `firstByteCommitted` lock (`abortCommittedLock = 4` on mid-stream failure,
  -- `passCommittedStream = 8` on committed 2xx), pre-commit failover, stale `attemptGeneration` fencing (`0`),
  -- and unified `ProviderHealthTracker` exponential cooldowns + circuit breaker (`Orb.Kernel.accountCooldownSecs` / `breakerStep`).
  let hTracker ← newProviderHealthTracker 1 2
  -- 1. Pre-commit 503 fails over cleanly to `acct-backup` (`firstByteCommitted = false` -> `true` on 200 commit),
  -- recording `transientStreak = 1` (< `transientThreshold = 2`, so not yet cooled down).
  let preCommitOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-primary" then
        return .ok { status := 503, headers := #[], body := "{\"error\":\"overloaded\"}".toUTF8 }
      else
        return .ok { status := 200, headers := #[("Content-Type", "text/event-stream")], body := "data: ok\n\n".toUTF8 })
    false none #[] (some hTracker) (some 1) (some 1000)
  let primRec1 ← lookupAccountHealthRecord hTracker "acct-primary"
  if preCommitOut.status != 200 || preCommitOut.selectedAccount != "acct-backup" ||
     preCommitOut.attemptsUsed != 2 || !preCommitOut.firstByteCommitted ||
     preCommitOut.pinnedAccountId != accountSlotId "acct-backup" ||
     preCommitOut.verdictCode != 1 || primRec1.transientStreak != 1 || primRec1.cooldown?.isSome then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D pre-commit failover/health mismatch: acct={preCommitOut.selectedAccount} streak={primRec1.transientStreak}"
    return 1

  -- 2. Second transient 503 on `acct-primary` reaches `transientThreshold == 2` and trips the account breaker,
  -- installing an exponential cooldown via `Orb.Kernel.accountCooldownSecs` so `planChainFromHealth` skips `acct-primary`!
  let tripOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-primary" then
        return .ok { status := 503, headers := #[], body := "{\"error\":\"overloaded_again\"}".toUTF8 }
      else
        return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"ok\":true}".toUTF8 })
    false none #[] (some hTracker) (some 1) (some 1005)
  let primRec2 ← lookupAccountHealthRecord hTracker "acct-primary"
  let planDuringCool ← planChainFromHealth hTracker r4dChain 1010
  let planAfterExpiry ← planChainFromHealth hTracker r4dChain 2000
  if tripOut.status != 200 || tripOut.selectedAccount != "acct-backup" ||
     primRec2.consecutiveTrips != 1 || primRec2.cooldown?.isNone ||
     planDuringCool.eligible.size != 1 || planDuringCool.eligible[0]!.accountId != "acct-backup" ||
     planAfterExpiry.eligible.size != 2 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D breaker cooldown/expiry mismatch: trips={primRec2.consecutiveTrips} elig={planDuringCool.eligible.size}"
    return 1

  -- 3. Exponential cooldown progression (`15s -> 30s -> 60s` for rate-limit, capped at `maxCooldownRetryAfterSecs`).
  let e1 := exponentialCooldownSecs .rateLimit 1
  let e2 := exponentialCooldownSecs .rateLimit 2
  let e3 := exponentialCooldownSecs .rateLimit 3
  let u1 := exponentialCooldownSecs .usageLimit 1
  let u2 := exponentialCooldownSecs .usageLimit 2
  let uCap := exponentialCooldownSecs .usageLimit 20
  if e1 != 15 || e2 != 30 || e3 != 60 || u1 != 300 || u2 != 600 || uCap != maxCooldownRetryAfterSecs then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D exponentialCooldownSecs mismatch ({e1}, {e2}, {e3}, {u1}, {u2}, {uCap})"
    return 1

  -- 4. Sticky `firstByteCommitted = true` (`headersAlreadyCommitted := true`):
  --    - 200 response yields `verdictCode == 8` (`passCommittedStream`) on the pinned primary without touching backup.
  --    - 503 mid-stream failure yields `verdictCode == 4` (`abortCommittedLock`), `attemptsUsed == 1`, and NEVER reroutes to `acct-backup`!
  let backupTouchedRef ← IO.mkRef false
  let committedPassOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-backup" then backupTouchedRef.set true
      return .ok { status := 200, headers := #[("Content-Type", "text/event-stream")], body := "data: chunk2\n\n".toUTF8 })
    true none #[] (some hTracker) (some 1) (some 2005)
  let committedAbortOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-backup" then backupTouchedRef.set true
      return .ok { status := 503, headers := #[], body := "{\"error\":\"mid_stream_reset\"}".toUTF8 })
    true none #[] (some hTracker) (some 1) (some 2006)
  let committedNetAbortOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-backup" then backupTouchedRef.set true
      return .error "mid_stream_eof")
    true none #[] (some hTracker) (some 1) (some 2007)
  let committedRemovedPinOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun _ => do
      backupTouchedRef.set true
      return .ok { status := 200, headers := #[], body := "{\"hijack\":true}".toUTF8 })
    true none #[] (some hTracker) (some 1) (some 2008) (some "acct-removed")
  let committedMissingPinOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun _ => do
      backupTouchedRef.set true
      return .ok { status := 200, headers := #[], body := "{\"hijack\":true}".toUTF8 })
    true none #[] (some hTracker) (some 1) (some 2009) (some "")
  let backupTouched ← backupTouchedRef.get
  if backupTouched ||
     committedPassOut.status != 200 || committedPassOut.verdictCode != 8 || !committedPassOut.firstByteCommitted ||
     committedAbortOut.verdictCode != 4 || committedAbortOut.attemptsUsed != 1 ||
     committedAbortOut.exhaustionClass != "committed_stream_aborted" ||
     committedNetAbortOut.verdictCode != 4 || committedNetAbortOut.attemptsUsed != 1 ||
     committedNetAbortOut.exhaustionClass != "committed_stream_aborted" ||
     committedRemovedPinOut.status != 502 || committedRemovedPinOut.verdictCode != 0 ||
     committedRemovedPinOut.attemptsUsed != 0 ||
     committedRemovedPinOut.exhaustionClass != "committed_stream_aborted" ||
     ((String.fromUTF8! committedRemovedPinOut.body).splitOn "committed_stream_pin_mismatch").length < 2 ||
     committedMissingPinOut.status != 502 || committedMissingPinOut.verdictCode != 0 ||
     committedMissingPinOut.attemptsUsed != 0 || committedMissingPinOut.pinnedAccountId != 0 ||
     committedMissingPinOut.exhaustionClass != "committed_stream_aborted" then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D sticky firstByteCommitted violated: backupTouched={backupTouched} passV={committedPassOut.verdictCode} abortV={committedAbortOut.verdictCode} remSt={committedRemovedPinOut.status} missSt={committedMissingPinOut.status}"
    return 1

  -- 5. Route-generation fencing: bumping `routeGeneration` (`1 -> 2`) causes stale `attemptGeneration = 1`
  -- to fail closed (`verdictCode == 0`, `attemptsUsed == 0`, HTTP 409) with zero upstream calls!
  let nextGen ← bumpRouteGeneration hTracker
  let staleCalledRef ← IO.mkRef false
  let staleGenOut ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun _ => do
      staleCalledRef.set true
      return .ok { status := 200, headers := #[], body := "{}".toUTF8 })
    false none #[] (some hTracker) (some 1) (some 2010)
  let staleCalled ← staleCalledRef.get
  if nextGen != 2 || staleCalled || staleGenOut.status != 409 ||
     staleGenOut.verdictCode != 0 || staleGenOut.attemptsUsed != 0 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D stale routeGeneration was not fenced: status={staleGenOut.status} v={staleGenOut.verdictCode}"
    return 1

  -- (B) `OrbCore.AuthSidecar.CliProxyLoginSession`: concurrent CLIProxy OAuth logins (`attemptA` vs `attemptB`)
  -- bound to `<authRoot>/attempts/<attemptNonce>/` with zero cross-attribution, plus negative tests on
  -- zero/mismatched/expired nonces and path traversal.
  let cliRoot := s!"{r4dRoot}/cliproxy"
  if (← OrbCore.AuthSidecar.beginCliProxyLogin cliRoot "openai" 0 100 200).isOk ||
     (← OrbCore.AuthSidecar.beginCliProxyLogin cliRoot "../escape" 11 100 200).isOk ||
     (← OrbCore.AuthSidecar.beginCliProxyLogin cliRoot "openai" 11 200 200).isOk then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln "[orb-core-test] FAIL: R4-D beginCliProxyLogin accepted invalid nonce/provider/expiry"
    return 1
  let .ok sessA ← OrbCore.AuthSidecar.beginCliProxyLogin cliRoot "openai" 1001 100 500
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: beginCliProxyLogin sessA failed"; return 1
  let .ok sessB ← OrbCore.AuthSidecar.beginCliProxyLogin cliRoot "openai" 2002 105 500
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: beginCliProxyLogin sessB failed"; return 1
  -- Stage distinct credentials concurrently into `sessA` and `sessB`
  let .ok stagedPathA ← OrbCore.AuthSidecar.stageCliProxyCredential sessA 1001 "openai" "{\"account\":\"alice-oauth\"}" 120
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: stageCliProxyCredential sessA failed"; return 1
  let .ok stagedPathB ← OrbCore.AuthSidecar.stageCliProxyCredential sessB 2002 "openai" "{\"account\":\"bob-oauth\"}" 121
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: stageCliProxyCredential sessB failed"; return 1
  let cliRootStat ← OrbBin.PosixExt.statPath cliRoot
  let attemptsDirStat ← OrbBin.PosixExt.statPath s!"{cliRoot}/attempts"
  let attemptADirStat ← OrbBin.PosixExt.statPath sessA.attemptDir
  let credsADirStat ← OrbBin.PosixExt.statPath s!"{sessA.attemptDir}/credentials"
  let stagedAStat ← OrbBin.PosixExt.statPath stagedPathA
  let stagedBStat ← OrbBin.PosixExt.statPath stagedPathB
  if (cliRootStat.mode &&& 0o777) != 0o700 || (attemptsDirStat.mode &&& 0o777) != 0o700 ||
     (attemptADirStat.mode &&& 0o777) != 0o700 || (credsADirStat.mode &&& 0o777) != 0o700 ||
     (stagedAStat.mode &&& 0o777) != 0o600 || (stagedBStat.mode &&& 0o777) != 0o600 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D CLIProxy staged 0700/0600 permissions violated: root={cliRootStat.mode} credA={stagedAStat.mode}"
    return 1
  -- Cross-nonce stage, read, and promote (`attemptA` presenting `2002`, `attemptB` presenting `1001`, or expired `nowEpoch = 500`) MUST fail closed!
  let crossStage ← OrbCore.AuthSidecar.stageCliProxyCredential sessA 2002 "openai" "{\"account\":\"hijack\"}" 122
  let crossRead ← OrbCore.AuthSidecar.readStagedCliProxyCredential sessA 2002 "openai"
  let crossPromote ← OrbCore.AuthSidecar.promoteCliProxyCredential sessA 2002 "openai" 130
  let expiredPromote ← OrbCore.AuthSidecar.promoteCliProxyCredential sessA 1001 "openai" 500
  let .ok readA ← OrbCore.AuthSidecar.readStagedCliProxyCredential sessA 1001 "openai"
    | do IO.FS.removeDirAll r4dRoot; return 1
  let .ok readB ← OrbCore.AuthSidecar.readStagedCliProxyCredential sessB 2002 "openai"
    | do IO.FS.removeDirAll r4dRoot; return 1
  let .ok promotedPathA ← OrbCore.AuthSidecar.promoteCliProxyCredential sessA 1001 "openai" 140
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: promoteCliProxyCredential sessA failed"; return 1
  let promotedRawA ← IO.FS.readFile promotedPathA
  let promotedDirStat ← OrbBin.PosixExt.statPath s!"{cliRoot}/promoted"
  let promotedFileStat ← OrbBin.PosixExt.statPath promotedPathA
  if (promotedDirStat.mode &&& 0o777) != 0o700 || (promotedFileStat.mode &&& 0o777) != 0o600 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D CLIProxy promoted 0700/0600 permissions violated: dir={promotedDirStat.mode} file={promotedFileStat.mode}"
    return 1
  -- After promoting `sessA`, `sessB`'s staged credential remains intact and isolated, and `sessA` cannot be replayed!
  let replayPromoteA ← OrbCore.AuthSidecar.promoteCliProxyCredential sessA 1001 "openai" 141
  let .ok readBAfter ← OrbCore.AuthSidecar.readStagedCliProxyCredential sessB 2002 "openai"
    | do IO.FS.removeDirAll r4dRoot; return 1
  if stagedPathA == stagedPathB ||
     crossStage.isOk || crossRead.isOk || crossPromote.isOk || expiredPromote.isOk || replayPromoteA.isOk ||
     readA != "{\"account\":\"alice-oauth\"}" || readB != "{\"account\":\"bob-oauth\"}" ||
     promotedRawA != "{\"account\":\"alice-oauth\"}" || readBAfter != "{\"account\":\"bob-oauth\"}" then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln "[orb-core-test] FAIL: R4-D CLIProxy concurrent nonce isolation or replay fence violated"
    return 1

  -- (C) `OrbCore.AuthSidecar`: generation-fenced OAuth rotation (`stepAuthRefreshSlice`), `R1-02`
  -- `drainPendingRotations` preserving concurrent `gen = 3` while draining `gen = 2`, `R1-03`
  -- `CoalescedAtomicWriter` keeping `dirty = true` & `dirtySeq` on `fsync`/`rename` failure, and sticky `Revoked (3)`.
  let rotDir := s!"{r4dRoot}/rotations"
  IO.FS.createDirAll rotDir
  let rot2File := s!"{rotDir}/pending-gen-2.json"
  let rot3File := s!"{rotDir}/pending-gen-3.json"
  IO.FS.writeFile rot2File "{\"gen\":2}"
  IO.FS.writeFile rot3File "{\"gen\":3}"
  let targetCredFile := s!"{rotDir}/oauth_creds.json"

  let rot0 : OrbCore.AuthSidecar.AuthRotationState := { durableAuthGeneration := 1 }
  -- Stale/non-consecutive claim or zero nonce must fail closed
  let badZeroNonceClaim := OrbCore.AuthSidecar.claimAuthRefresh rot0 0 100 300
  let .ok (rotClaimed, _) := OrbCore.AuthSidecar.claimAuthRefresh rot0 7777 100 300
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: claimAuthRefresh failed"; return 1
  -- Mismatched nonce or wrong candidate generation on stage must fail closed
  let badNonceStage := OrbCore.AuthSidecar.stageAuthRotation rotClaimed 2 9999 110 rot2File
  let badGenStage := OrbCore.AuthSidecar.stageAuthRotation rotClaimed 1 7777 110 rot2File
  let .ok (rotStaged, _) := OrbCore.AuthSidecar.stageAuthRotation rotClaimed 2 7777 110 rot2File
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: stageAuthRotation failed"; return 1
  -- Simulate concurrent next-generation rotation (`gen = 3`) staged into `pendingRotations` BEFORE `gen = 2` drains (`R1-02`)!
  let .ok rotWithConcurrentGen3 := OrbCore.AuthSidecar.recordPendingRotation rotStaged 3 rot3File
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: recordPendingRotation(gen=3) failed"; return 1
  let stalePendingReject := OrbCore.AuthSidecar.recordPendingRotation rotStaged 1 rot2File

  -- Stage coalesced payloads (`seq = 1`, coalesced to `seq = 2`) on `CoalescedAtomicWriter`
  let w0 := (OrbCore.AuthSidecar.CoalescedAtomicWriter.new targetCredFile).stage 1 "{\"tok\":\"v1\"}".toUTF8
  let wDirty := w0.stage 2 "{\"tok\":\"v2-gen2\"}".toUTF8
  -- `R1-03` negative tests:
  --   1. `fsyncConfirmed = false` or `simulateFsyncFail = true` MUST fail and keep `dirty = true`, `dirtySeq = 2`, `flushedSeq = 0`!
  --   2. `simulateRenameFail = true` MUST fail and keep `dirty = true`, `dirtySeq = 2`, `flushedSeq = 0`!
  --   3. Expired refresh lease (`nowEpoch >= leaseDeadlineEpoch`) MUST reject `commitAndDrainRotation`!
  let unconfirmedFlush ← wDirty.commit false
  let fsyncFailCommit ← OrbCore.AuthSidecar.commitAndDrainRotation rotWithConcurrentGen3 wDirty 2 120 900 (simulateFsyncFail := true)
  let renameFailCommit ← OrbCore.AuthSidecar.commitAndDrainRotation rotWithConcurrentGen3 wDirty 2 120 900 (simulateRenameFail := true)
  let expiredLeaseCommit ← OrbCore.AuthSidecar.commitAndDrainRotation rotWithConcurrentGen3 wDirty 2 300 900
  if badZeroNonceClaim.isOk || badNonceStage.isOk || badGenStage.isOk || stalePendingReject.isOk ||
     unconfirmedFlush.isOk || fsyncFailCommit.isOk || renameFailCommit.isOk || expiredLeaseCommit.isOk ||
     !wDirty.dirty || wDirty.dirtySeq != 2 || wDirty.flushedSeq != 0 ||
     (← (System.FilePath.mk targetCredFile).pathExists) then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln "[orb-core-test] FAIL: R4-D R1-03 negative commit/fsync/rename/lease fence violated"
    return 1

  -- Happy-path `commitAndDrainRotation` for `committedGen = 2`:
  --   - `wCommitted.dirty == false` and `wCommitted.flushedSeq == 2`
  --   - `rot2File` (`appliedGen = 2 <= 2`) is unlinked and drained
  --   - `rot3File` (`appliedGen = 3 > 2`) SURVIVES on disk and in `rotCommitted.pendingRotations` (`R1-02`)!
  let .ok (rotCommitted, wCommitted, drainedPaths, _) ←
      OrbCore.AuthSidecar.commitAndDrainRotation rotWithConcurrentGen3 wDirty 2 150 900
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: commitAndDrainRotation happy path failed"; return 1
  let diskCreds ← IO.FS.readFile targetCredFile
  let targetCredStat ← OrbBin.PosixExt.statPath targetCredFile
  let rotDirStat ← OrbBin.PosixExt.statPath rotDir
  let rot2Exists ← (System.FilePath.mk rot2File).pathExists
  let rot3Exists ← (System.FilePath.mk rot3File).pathExists
  if rotCommitted.phaseCode != 0 || rotCommitted.durableAuthGeneration != 2 || rotCommitted.dirtyPending != 0 ||
     wCommitted.dirty || wCommitted.flushedSeq != 2 || diskCreds != "{\"tok\":\"v2-gen2\"}" ||
     (targetCredStat.mode &&& 0o777) != 0o600 || (rotDirStat.mode &&& 0o777) != 0o700 ||
     drainedPaths != #[rot2File] || rot2Exists || !rot3Exists ||
     rotCommitted.pendingRotations.size != 1 || rotCommitted.pendingRotations[0]!.appliedGen != 3 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: R4-D R1-02/R1-03 commitAndDrainRotation invariant violated: pending={rotCommitted.pendingRotations.size} rot2={rot2Exists} rot3={rot3Exists}"
    return 1

  -- Transient abort (`RefreshClaimed -> Valid`) retains `dirtyPending` without rewinding generation,
  -- and `revokeAuthCredential` transitions to sticky `Revoked (3)` where subsequent `claimAuthRefresh` fails closed!
  let .ok (rotGen3Claim, _) := OrbCore.AuthSidecar.claimAuthRefresh rotCommitted 8888 200 500
    | do IO.FS.removeDirAll r4dRoot; return 1
  let .ok (rotAborted, _) := OrbCore.AuthSidecar.abortAuthRefreshTransient rotGen3Claim 3 210
    | do IO.FS.removeDirAll r4dRoot; return 1
  let .ok (rotRevoked, _) := OrbCore.AuthSidecar.revokeAuthCredential rotAborted 3 220
    | do IO.FS.removeDirAll r4dRoot; return 1
  let claimAfterRevoke := OrbCore.AuthSidecar.claimAuthRefresh rotRevoked 9999 230 600
  let revokeAgain := OrbCore.AuthSidecar.revokeAuthCredential rotRevoked 3 231
  if rotAborted.phaseCode != 0 || rotAborted.durableAuthGeneration != 3 ||
     rotRevoked.phaseCode != 3 || claimAfterRevoke.isOk || revokeAgain.isOk then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln "[orb-core-test] FAIL: R4-D transient abort or sticky Revoked (3) invariant violated"
    return 1
  return 0

set_option maxRecDepth 4000 in
def runR4dProxyAuthTests (prodValid : CoreConfig) : IO UInt32 := do
  let r4dPid ← IO.monoNanosNow
  let r4dRoot := s!"/tmp/orb-core-r4d-{r4dPid}"
  IO.FS.createDirAll r4dRoot
  let r4dChain : RoutingChain := {
    id := "r4d-chain", name := "r4d-chain",
    targets := #[
      { accountId := "acct-primary", provider := "openai", baseUrl := "https://api.openai.com/v1", apiKey := "k-prim", modelId := "gpt-6" },
      { accountId := "acct-backup", provider := "openai", baseUrl := "https://api.openai.com/v1", apiKey := "k-bak", modelId := "gpt-6" }
    ]
  }
  if (← runR4dUnitTests r4dRoot r4dChain) != 0 then
    return 1
  let .ok store ← openCoreStore s!"{r4dRoot}/store"
    | do IO.FS.removeDirAll r4dRoot; IO.eprintln "[orb-core-test] FAIL: openCoreStore for R4-D failed"; return 1
  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true } : ManagedFleetState)
  let nowSec : UInt64 := 1700001000

  -- (D) End-to-end `dispatchCoreRequest` (`SM-21`):
  --   1. first-target `503` pre-commit failover
  --   2. post-first-byte sticky pin (no silent account switch)
  --   3. breaker threshold 2 holds across one transient failure
  --   4. authenticated CLIProxy login nonce isolation via `/api/control/auth/cliproxy/*`
  --   5. lost/older generation drain does not unlink a newer staged file
  let chainsRef2 ← IO.mkRef #[r4dChain]
  let coolRef2 ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef2 ← IO.mkRef (1 : UInt64)
  let hLive ← newProviderHealthTracker 1 2
  let mockTransport : ProviderTarget → IO (Except String HttpsResponse) := fun tgt => do
    if tgt.accountId == "acct-primary" then
      return .ok { status := 503, headers := #[], body := "{\"error\":\"overloaded\"}".toUTF8 }
    else
      return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"ok\":true}".toUTF8 }
  let authRoot2 := s!"{r4dRoot}/live-auth"
  IO.FS.createDirAll authRoot2
  let rotH ← OrbCore.AuthSidecar.newAuthRotationHandle s!"{authRoot2}/oauth_credentials.json"
  let sessRef ← IO.mkRef (#[] : Array OrbCore.AuthSidecar.CliProxyLoginSession)
  let appLive : CoreAppState := {
    cfg := { prodValid with workingDir := r4dRoot }
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef2
    proxyCooldownsRef := coolRef2
    seqRef := seqRef2
    pacingTracker? := some hLive.pacing
    healthTracker? := some hLive
    proxyMockTransport? := some mockTransport
    authRoot := authRoot2
    authRotation? := some rotH
    cliProxySessionsRef? := some sessRef
  }
  let bearer := s!"Authorization: Bearer {prodValid.proxySecret}"
  let .ok authAdmin ← createUserRecord store "proxy-admin" "fixture-password" "admin" none none "2026-11-16T00:00:00Z"
    | return 1
  let jwt := mintSessionTokenV2 prodValid.jwtSecret authAdmin.id authAdmin.role authAdmin.sessionEpoch (nowSec + 3600)
  let jwtH := s!"Authorization: Bearer {jwt}"
  let postV1 (extraHdrs body : String) (atEp : UInt64) : IO (Except String (Nat × String × Array (String × String))) := do
    let raw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{bearer}\r\nContent-Type: application/json\r\n{extraHdrs}Content-Length: {body.utf8ByteSize}\r\n\r\n{body}".toUTF8
    let .ok req := parseRequest raw none | return .error "parse_v1"
    let .ok resp ← dispatchCoreRequest appLive req atEp | return .error "dispatch_v1"
    return .ok (resp.status, String.fromUTF8! resp.body, resp.extraHdrs)
  let hdr (hs : Array (String × String)) (k : String) : String :=
    (hs.find? (fun p => p.1.toLower == k.toLower)).map Prod.snd |>.getD ""
  let .ok (s1, b1, h1) ← postV1 "" "{}" 1000 | return 1
  let primAfterOne ← lookupAccountHealthRecord hLive "acct-primary"
  let hPin ← newProviderHealthTracker 1 2
  let pinMock : ProviderTarget → IO (Except String HttpsResponse) := fun tgt => do
    if tgt.accountId == "acct-primary" then
      return .ok { status := 503, headers := #[], body := "{\"error\":\"mid_stream\"}".toUTF8 }
    else
      return .ok { status := 200, headers := #[], body := "{\"hijack\":true}".toUTF8 }
  let appPin : CoreAppState := { appLive with healthTracker? := some hPin, proxyMockTransport? := some pinMock }
  let pinRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{bearer}\r\nContent-Type: application/json\r\nX-Orb-First-Byte-Committed: 1\r\nX-Orb-Pinned-Account: acct-primary\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok pinReq := parseRequest pinRaw none | return 1
  let .ok pinResp ← dispatchCoreRequest appPin pinReq 1005 | return 1
  let h2 := pinResp.extraHdrs
  let s2 := pinResp.status
  let primPin ← lookupAccountHealthRecord hPin "acct-primary"
  let .ok (s3, _, h3) ← postV1 "" "{}" 1010 | return 1
  let primTripped ← lookupAccountHealthRecord hLive "acct-primary"
  let planHeld ← planChainFromHealth hLive r4dChain 1010
  if s1 != 200 || hdr h1 "X-Orb-Selected-Account" != "acct-backup" ||
     hdr h1 "X-Orb-Attempts-Used" != "2" ||
     !b1.contains 'o' ||
     s2 != 503 || hdr h2 "X-Orb-Selected-Account" != "acct-primary" ||
     hdr h2 "X-Orb-Attempts-Used" != "1" ||
     hdr h2 "X-Orb-Verdict-Code" != "4" ||
     primPin.cooldown?.isSome ||
     primAfterOne.transientStreak != 1 || primAfterOne.cooldown?.isSome ||
     s3 != 200 || hdr h3 "X-Orb-Selected-Account" != "acct-backup" ||
     hdr h3 "X-Orb-Attempts-Used" != "2" ||
     primTripped.cooldown?.isNone || planHeld.eligible.size != 1 ||
     planHeld.eligible[0]!.accountId != "acct-backup" then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: dispatchCoreRequest proxy failover/pin/threshold: {s1}/{s2}/{s3} streak1={primAfterOne.transientStreak}"
    return 1
  let missPinRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{bearer}\r\nContent-Type: application/json\r\nX-Orb-First-Byte-Committed: 1\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok missPinReq := parseRequest missPinRaw none | return 1
  let .ok missPinResp ← dispatchCoreRequest appPin missPinReq 1006 | return 1
  let gonePinRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{bearer}\r\nContent-Type: application/json\r\nX-Orb-First-Byte-Committed: 1\r\nX-Orb-Pinned-Account: acct-removed\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok gonePinReq := parseRequest gonePinRaw none | return 1
  let .ok gonePinResp ← dispatchCoreRequest appPin gonePinReq 1007 | return 1
  if missPinResp.status != 502 || hdr missPinResp.extraHdrs "X-Orb-Verdict-Code" != "0" ||
     hdr missPinResp.extraHdrs "X-Orb-Attempts-Used" != "0" ||
     hdr missPinResp.extraHdrs "X-Orb-Selected-Account" != "" ||
     !(String.fromUTF8! missPinResp.body).contains 'm' ||
     gonePinResp.status != 502 || hdr gonePinResp.extraHdrs "X-Orb-Verdict-Code" != "0" ||
     hdr gonePinResp.extraHdrs "X-Orb-Attempts-Used" != "0" ||
     hdr gonePinResp.extraHdrs "X-Orb-Selected-Account" != "" ||
     !((String.fromUTF8! gonePinResp.body).splitOn "committed_stream_pin_mismatch").length > 1 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: HTTP committed pin fail-closed: miss={missPinResp.status} gone={gonePinResp.status}"
    return 1
  -- An upstream that answers with Core's attribution header names must not be believed.
  let servedRef ← IO.mkRef ""
  let spoofMock : ProviderTarget → IO (Except String HttpsResponse) := fun tgt => do
    servedRef.set tgt.accountId
    return .ok { status := 200, body := "{\"ok\":true}".toUTF8, headers := #[
      ("x-orb-selected-account", "spoofed"), ("X-Orb-Attempts-Used", "9"), ("X-Orb-Route", "spoofed"),
      ("X-Orb-Verdict-Code", "9"), ("X-Upstream-Request-Id", "fixture") ] }
  let appSpoof : CoreAppState := { appLive with
    healthTracker? := some (← newProviderHealthTracker 1 2), proxyMockTransport? := some spoofMock }
  let .ok spoofReq := parseRequest
      s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{bearer}\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n\{}".toUTF8 none
    | return 1
  let .ok spoofResp ← dispatchCoreRequest appSpoof spoofReq 1020 | return 1
  let allOf (k : String) : Array String :=
    (spoofResp.extraHdrs.filter (fun p => p.1.toLower == k.toLower)).map Prod.snd
  let served ← servedRef.get
  if spoofResp.status != 200 || served.isEmpty || allOf "X-Orb-Selected-Account" != #[served] ||
     allOf "X-Orb-Attempts-Used" != #["1"] || allOf "X-Orb-Verdict-Code" == #["9"] ||
     (allOf "X-Orb-Verdict-Code").size != 1 || (allOf "X-Orb-Route").size != 1 ||
     allOf "X-Orb-Route" == #["spoofed"] || allOf "X-Upstream-Request-Id" != #["fixture"] then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: upstream headers must not shadow Core attribution: served={served} selected={allOf "X-Orb-Selected-Account"} attempts={allOf "X-Orb-Attempts-Used"} route={allOf "X-Orb-Route"}"
    return 1
  let postCtl (path body : String) (atEp : UInt64) : IO (Nat × String) := do
    let raw := s!"POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{jwtH}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}".toUTF8
    let .ok req := parseRequest raw none | return (0, "parse")
    match ← dispatchCoreRequest appLive req atEp with
    | .error _ => return (0, "ws")
    | .ok resp => return (resp.status, String.fromUTF8! resp.body)
  let unauthSt ← do
    let raw := "POST /api/control/auth/cliproxy/login HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\n\r\n{}".toUTF8
    match parseRequest raw none with
    | .error _ => pure 0
    | .ok req =>
      match ← dispatchCoreRequest appLive req 120 with
      | .ok resp => pure resp.status
      | .error _ => pure 0
  let (la, ba) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"openai\",\"attempt_nonce\":1001,\"expires_at\":500}" 120
  let (lb, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"openai\",\"attempt_nonce\":2002,\"expires_at\":500}" 121
  let (lCross, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"anthropic\",\"attempt_nonce\":1001,\"expires_at\":500}" 122
  let heldAfterCross ← sessRef.get
  let (sa, _) ← postCtl "/api/control/auth/cliproxy/stage" "{\"session_nonce\":1001,\"presented_nonce\":1001,\"provider\":\"openai\",\"credential_json\":\"{\\\"account\\\":\\\"alice-oauth\\\"}\"}" 130
  let (sb, _) ← postCtl "/api/control/auth/cliproxy/stage" "{\"session_nonce\":2002,\"presented_nonce\":2002,\"provider\":\"openai\",\"credential_json\":\"{\\\"account\\\":\\\"bob-oauth\\\"}\"}" 131
  let (sx, bx) ← postCtl "/api/control/auth/cliproxy/stage" "{\"session_nonce\":1001,\"presented_nonce\":2002,\"provider\":\"openai\",\"credential_json\":\"{\\\"account\\\":\\\"hijack\\\"}\"}" 132
  let readRaw := s!"GET /api/control/auth/cliproxy/staged?session_nonce=1001&presented_nonce=1001&provider=openai HTTP/1.1\r\nHost: 127.0.0.1\r\n{jwtH}\r\n\r\n".toUTF8
  let .ok readReq := parseRequest readRaw none | return 1
  let .ok readResp ← dispatchCoreRequest appLive readReq 130 | return 1
  let readBody := String.fromUTF8! readResp.body
  if unauthSt != 401 || la != 201 || lb != 201 || lCross != 409 ||
     heldAfterCross.any (fun s => s.attemptNonce == 1001 && s.provider == "anthropic") ||
     sa != 200 || sb != 200 || sx == 200 ||
     !(ba.splitOn "attempts/1001").length > 1 ||
     readResp.status != 200 || (readBody.splitOn "alice-oauth").length < 2 ||
     (readBody.splitOn "bob-oauth").length > 1 then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: control CLIProxy nonce isolation: unauth={unauthSt} cross={lCross} stageX={sx} bodyX={bx}"
    return 1
  let (gPreClaim, _) ← postCtl "/api/control/auth/rotation/stage" "{\"candidate_gen\":2,\"presented_nonce\":7777,\"record_name\":\"preclaim-stage.json\",\"payload_json\":\"{\\\"tok\\\":\\\"preclaim\\\"}\",\"seq\":7}" 139
  let rotDirPre ← (System.FilePath.mk s!"{authRoot2}/rotations").pathExists
  let (gTrav, _) ← postCtl "/api/control/auth/rotation/stage" "{\"candidate_gen\":2,\"presented_nonce\":7777,\"record_name\":\"../escape.json\",\"payload_json\":\"{\\\"tok\\\":\\\"x\\\"}\"}" 161
  let (gSlash, _) ← postCtl "/api/control/auth/rotation/stage" "{\"candidate_gen\":2,\"presented_nonce\":7777,\"record_name\":\"a/b.json\",\"payload_json\":\"{\\\"tok\\\":\\\"x\\\"}\"}" 162
  let travExists ← (System.FilePath.mk s!"{authRoot2}/escape.json").pathExists
  let ledAfterTrav ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  if gPreClaim != 409 || rotDirPre || gTrav != 400 || gSlash != 400 || travExists || ledAfterTrav.writer.dirty then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: rotation preclaim/traversal wrote disk or dirtied writer: pre={gPreClaim} rotDir={rotDirPre} trav={gTrav} slash={gSlash} exists={travExists} dirty={ledAfterTrav.writer.dirty}"
    return 1
  let (pStale, _) ← postCtl "/api/control/auth/rotation/record-pending" "{\"applied_gen\":0,\"record_name\":\"stale.json\",\"payload_json\":\"{\\\"tok\\\":\\\"stale\\\"}\",\"coalesce_writer\":true,\"seq\":9}" 163
  let staleFile ← (System.FilePath.mk s!"{authRoot2}/rotations/stale.json").pathExists
  let ledAfterStale ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  if pStale != 409 || staleFile || ledAfterStale.writer.dirty || ledAfterStale.writer.dirtySeq != 0 then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: rejected record-pending mutated disk or writer: status={pStale} file={staleFile} dirtySeq={ledAfterStale.writer.dirtySeq}"
    return 1
  let (cSt, _) ← postCtl "/api/control/auth/rotation/claim" "{\"attempt_nonce\":7777,\"lease_deadline\":900}" 150
  let (gSt, _) ← postCtl "/api/control/auth/rotation/stage" "{\"candidate_gen\":2,\"presented_nonce\":7777,\"record_name\":\"pending-gen-2.json\",\"payload_json\":\"{\\\"tok\\\":\\\"v2\\\"}\",\"seq\":2}" 160
  let (gBadNonce, _) ← postCtl "/api/control/auth/rotation/stage" "{\"candidate_gen\":2,\"presented_nonce\":9999,\"record_name\":\"bad-nonce-stage.json\",\"payload_json\":\"{\\\"tok\\\":\\\"bad\\\"}\",\"seq\":99}" 164
  let badNonceFile ← (System.FilePath.mk s!"{authRoot2}/rotations/bad-nonce-stage.json").pathExists
  let ledAfterBadStage ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  if gBadNonce != 409 || badNonceFile || ledAfterBadStage.writer.dirtySeq != 2 then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: rejected stage mutated disk or writer: status={gBadNonce} file={badNonceFile} dirtySeq={ledAfterBadStage.writer.dirtySeq}"
    return 1
  let (pSt, _) ← postCtl "/api/control/auth/rotation/record-pending" "{\"applied_gen\":3,\"record_name\":\"pending-gen-3.json\",\"payload_json\":\"{\\\"tok\\\":\\\"v3\\\"}\",\"coalesce_writer\":true,\"seq\":3}" 170
  let snapBeforeRace ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  let _ ← OrbCore.AuthSidecar.stageRotationNext rotH "{\"tok\":\"v3-next\"}".toUTF8
  let postSnapMismatch ← OrbCore.AuthSidecar.commitAndDrainRotation
    snapBeforeRace.rotation snapBeforeRace.writer 2 174 900 false false (some rotH)
  let ledAfterPostSnap ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  let postSnapErr := match postSnapMismatch with | .error e => e | .ok _ => "ok"
  if postSnapErr != "concurrent_stage_generation_mismatch" ||
     ledAfterPostSnap.rotation.phaseCode != 2 || !ledAfterPostSnap.writer.dirty ||
     ledAfterPostSnap.writer.dirtySeq != 4 then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: commitAndDrainRotation post-snapshot stageNext mismatch: err={postSnapErr} phase={ledAfterPostSnap.rotation.phaseCode} seq={ledAfterPostSnap.writer.dirtySeq}"
    return 1
  let (staleCommitSt, _) ← postCtl "/api/control/auth/rotation/commit" "{\"candidate_gen\":2,\"new_expiry\":900,\"expected_seq\":2}" 175
  let gen2BeforeDrain ← (System.FilePath.mk s!"{authRoot2}/rotations/pending-gen-2.json").pathExists
  let ledStale ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  -- BLOCK-3a: HTTP `/api/control/auth/rotation/commit` must ignore caller-supplied `simulate_fsync_fail` /
  -- `simulate_rename_fail` fault-injection fields and commit normally (`200`), never leaving `PendingFsync` wedged.
  let (kSt, kb) ← postCtl "/api/control/auth/rotation/commit" "{\"candidate_gen\":2,\"new_expiry\":900,\"simulate_fsync_fail\":true,\"simulate_rename_fail\":true}" 180
  let liveOauthStat ← OrbBin.PosixExt.statPath s!"{authRoot2}/oauth_credentials.json"
  let liveRotDirStat ← OrbBin.PosixExt.statPath s!"{authRoot2}/rotations"
  let liveGen3Stat ← OrbBin.PosixExt.statPath s!"{authRoot2}/rotations/pending-gen-3.json"
  if (liveOauthStat.mode &&& 0o777) != 0o600 || (liveRotDirStat.mode &&& 0o777) != 0o700 ||
     (liveGen3Stat.mode &&& 0o777) != 0o600 then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: live rotation 0700/0600 permissions violated: oauth={liveOauthStat.mode} rotDir={liveRotDirStat.mode} gen3={liveGen3Stat.mode}"
    return 1
  let (pStaleAfterGen2, _) ← postCtl "/api/control/auth/rotation/record-pending" "{\"applied_gen\":1,\"record_name\":\"stale-gen1.json\",\"payload_json\":\"{\\\"tok\\\":\\\"stale1\\\"}\",\"coalesce_writer\":true,\"seq\":99}" 181
  let staleGen1File ← (System.FilePath.mk s!"{authRoot2}/rotations/stale-gen1.json").pathExists
  let gen2AfterDrain ← (System.FilePath.mk s!"{authRoot2}/rotations/pending-gen-2.json").pathExists
  let gen3Exists ← (System.FilePath.mk s!"{authRoot2}/rotations/pending-gen-3.json").pathExists
  let ledAfter ← OrbCore.AuthSidecar.snapshotRotationLedger rotH
  let .ok kbVal := OrbBin.Json.parse kb | do IO.FS.removeDirAll r4dRoot; return 1
  let drainedArr := (kbVal.fieldArr? "drained_paths").getD #[]
  if cSt != 200 || gSt != 200 || pSt != 200 || staleCommitSt != 409 || !gen2BeforeDrain ||
     !ledStale.writer.dirty || ledStale.writer.dirtySeq != 4 ||
     kSt != 200 || pStaleAfterGen2 != 409 || staleGen1File || gen2AfterDrain || !gen3Exists ||
     ledAfter.writer.dirty || ledAfter.writer.flushedSeq != 4 ||
     ledAfter.rotation.pendingRotations.size != 1 ||
     ledAfter.rotation.pendingRotations[0]!.appliedGen != 3 ||
     drainedArr.size != 1 ||
     drainedArr.any (fun v => ((v.asStr?).getD "").endsWith "pending-gen-3.json") then
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: control rotation generation fence: claim={cSt} stage={gSt} pend={pSt} stale={staleCommitSt} commit={kSt} gen2={gen2AfterDrain} gen3={gen3Exists}"
    return 1
  let wideTargets := (List.range 20).toArray.map fun i =>
    ({ accountId := s!"acct-{i}", provider := "openai", baseUrl := "https://api.openai.com/v1",
       apiKey := "k", modelId := "gpt-6" } : ProviderTarget)
  let wideChain : RoutingChain := { id := "wide", name := "wide", targets := wideTargets }
  let widePlan := planChain wideChain #[] 1000
  let zeroFailover := canFailoverUpstream 0 20 503 false
  let lastLegal := canFailoverUpstream 14 16 503 false
  let pastCap := canFailoverUpstream 15 16 503 false
  let callsRef ← IO.mkRef (0 : Nat)
  let wideOut ← forwardProxyChain wideChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun _ => do
      callsRef.modify (· + 1)
      return .ok { status := 503, headers := #[], body := "{\"error\":\"down\"}".toUTF8 })
    false none #[] none none (some 1000)
  let calls ← callsRef.get
  if widePlan.eligible.size != 16 || !zeroFailover || !lastLegal || pastCap || calls != 16 || wideOut.attemptsUsed != 16 then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: proxy chain cap: eligible={widePlan.eligible.size} calls={calls} z={zeroFailover} last={lastLegal} past={pastCap}"
    return 1
  let genBeforeWrite ← currentRouteGeneration hLive
  let provBody := "{\"id\":\"prov-r4d\",\"provider_type\":\"custom\",\"name\":\"r4d\",\"base_url\":\"https://example.invalid/v1\",\"api_key\":\"sk-r4d-secret-value\",\"rpm_limit\":10}"
  let (provSt, _) ← postCtl "/api/ai/providers" provBody 190
  let genAfterWrite ← currentRouteGeneration hLive
  chainsRef2.set #[r4dChain]
  let snapGen ← currentRouteGeneration hLive
  let bumpTask ← IO.asTask (prio := .dedicated) do
    IO.sleep 30
    discard <| bumpRouteGeneration hLive
  let racedMock : ProviderTarget → IO (Except String HttpsResponse) := fun _ => do
    let _ ← IO.wait bumpTask
    return .ok { status := 200, headers := #[], body := "{\"ok\":true}".toUTF8 }
  let appRace : CoreAppState := { appLive with proxyMockTransport? := some racedMock }
  let raceRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{bearer}\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok raceReq := parseRequest raceRaw none | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let .ok raceResp ← dispatchCoreRequest appRace raceReq 191 | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let genAfterRace ← currentRouteGeneration hLive
  if provSt != 201 || genAfterWrite <= genBeforeWrite || raceResp.status != 409 ||
     genAfterRace <= snapGen ||
     ((String.fromUTF8! raceResp.body).splitOn "stale_route_generation").length < 2 then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: route generation fence: prov={provSt} before={genBeforeWrite} after={genAfterWrite} race={raceResp.status} snap={snapGen} now={genAfterRace}"
    return 1
  sessRef.set #[]
  let mut loginN : Nat := 0
  let mut lastLogin := 0
  while loginN < maxCliProxyLoginSessions do
    let nonce := 3000 + loginN
    let (stL, _) ← postCtl "/api/control/auth/cliproxy/login" s!"\{\"provider\":\"openai\",\"attempt_nonce\":{nonce},\"expires_at\":900}" 200
    lastLogin := stL
    if stL != 201 then break
    loginN := loginN + 1
  let (overSt, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"openai\",\"attempt_nonce\":9999,\"expires_at\":900}" 210
  let held ← sessRef.get
  let (preStageSt, _) ← postCtl "/api/control/auth/cliproxy/stage" "{\"session_nonce\":3000,\"presented_nonce\":3000,\"provider\":\"openai\",\"credential_json\":\"{\\\"account\\\":\\\"cap-user\\\"}\"}" 215
  let (reuseCrossAtCap, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"anthropic\",\"attempt_nonce\":3000,\"expires_at\":950}" 218
  let (reuseSt, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"openai\",\"attempt_nonce\":3000,\"expires_at\":950}" 220
  let readAfterRefreshRaw := s!"GET /api/control/auth/cliproxy/staged?session_nonce=3000&presented_nonce=3000&provider=openai HTTP/1.1\r\nHost: 127.0.0.1\r\n{jwtH}\r\n\r\n".toUTF8
  let .ok readAfterRefreshReq := parseRequest readAfterRefreshRaw none | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let .ok readAfterRefreshResp ← dispatchCoreRequest appLive readAfterRefreshReq 221 | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let (promotedOkSt, _) ← postCtl "/api/control/auth/cliproxy/promote" "{\"session_nonce\":3000,\"presented_nonce\":3000,\"provider\":\"openai\"}" 222
  let (freedSlotSt, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"openai\",\"attempt_nonce\":8888,\"expires_at\":950}" 225
  let (afterExpirySt, _) ← postCtl "/api/control/auth/cliproxy/login" "{\"provider\":\"openai\",\"attempt_nonce\":7770,\"expires_at\":1200}" 920
  let heldAfterExpiry ← sessRef.get
  if loginN != maxCliProxyLoginSessions || lastLogin != 201 || overSt != 429 ||
     held.size != maxCliProxyLoginSessions || preStageSt != 200 ||
     reuseCrossAtCap != 409 || reuseSt != 201 ||
     readAfterRefreshResp.status != 200 ||
     ((String.fromUTF8! readAfterRefreshResp.body).splitOn "cap-user").length < 2 ||
     promotedOkSt != 200 || freedSlotSt != 201 ||
     afterExpirySt != 201 || heldAfterExpiry.size != 2 ||
     held.any (fun s => s.attemptNonce == 9999) ||
     !heldAfterExpiry.any (fun s => s.attemptNonce == 8888) ||
     !heldAfterExpiry.any (fun s => s.attemptNonce == 7770) then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: CLIProxy session cap/prune: n={loginN} over={overSt} held={held.size} cross={reuseCrossAtCap} reuse={reuseSt} read={readAfterRefreshResp.status} prom={promotedOkSt} freed={freedSlotSt} exp={afterExpirySt} after={heldAfterExpiry.size}"
    return 1
  -- BLOCK-1: Concurrent sibling cooldown race on `[acct-primary, acct-backup]`:
  -- R1 and R2 are both admitted before `acct-primary` cools down. R1 gets `429` and installs a live
  -- cooldown on `acct-primary` while R2 is already in flight on `acct-primary`:
  --   (a) R2 receiving `200` on `acct-primary` MUST return `200` (never `409 stale_route_generation`).
  --   (b) R2 receiving pre-commit `503` on `acct-primary` MUST fail over cleanly to `acct-backup` (`200`, never `409`).
  let hSibA ← newProviderHealthTracker 1 2
  let r1TaskA ← IO.asTask (prio := .dedicated) do
    IO.sleep 25
    forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
      (some fun tgt => do
        if tgt.accountId == "acct-primary" then
          return .ok { status := 429, headers := #[("Retry-After", "60")], body := "{\"error\":\"rate_limit\"}".toUTF8 }
        else
          return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"r1\":true}".toUTF8 })
      false none #[] (some hSibA) (some 1) (some 3000)
  let r2Out200 ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-primary" then
        let _ ← IO.wait r1TaskA
        return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"r2\":200}".toUTF8 }
      else
        return .ok { status := 200, headers := #[], body := "{\"unexpected\":true}".toUTF8 })
    false none #[] (some hSibA) (some 1) (some 3000)
  let r1OutA ← IO.ofExcept r1TaskA.get
  let hSibB ← newProviderHealthTracker 1 2
  let r1TaskB ← IO.asTask (prio := .dedicated) do
    IO.sleep 25
    forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
      (some fun tgt => do
        if tgt.accountId == "acct-primary" then
          return .ok { status := 429, headers := #[("Retry-After", "60")], body := "{\"error\":\"rate_limit\"}".toUTF8 }
        else
          return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"r1\":true}".toUTF8 })
      false none #[] (some hSibB) (some 1) (some 3010)
  let r2Out503 ← forwardProxyChain r4dChain "POST" "/v1/responses" #[] "{}".toUTF8
    (some fun tgt => do
      if tgt.accountId == "acct-primary" then
        let _ ← IO.wait r1TaskB
        return .ok { status := 503, headers := #[], body := "{\"error\":\"overloaded\"}".toUTF8 }
      else
        return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"r2\":\"failover\"}".toUTF8 })
    false none #[] (some hSibB) (some 1) (some 3010)
  let r1OutB ← IO.ofExcept r1TaskB.get
  let primSibB ← lookupAccountHealthRecord hSibB "acct-primary"
  if r1OutA.status != 200 || r1OutA.selectedAccount != "acct-backup" ||
     r2Out200.status != 200 || r2Out200.selectedAccount != "acct-primary" || r2Out200.verdictCode != 1 ||
     r1OutB.status != 200 || r1OutB.selectedAccount != "acct-backup" ||
     r2Out503.status != 200 || r2Out503.selectedAccount != "acct-backup" || r2Out503.attemptsUsed != 2 ||
     primSibB.cooldown?.isNone then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: BLOCK-1 sibling cooldown race: r2_200={r2Out200.status}/{r2Out200.selectedAccount} r2_503={r2Out503.status}/{r2Out503.selectedAccount}/{r2Out503.attemptsUsed}"
    return 1

  -- BLOCK-3b: Dashboard-JWT caller (when `proxySecret` is unset) sending `X-Orb-First-Byte-Committed: 1`
  -- and `X-Orb-Pinned-Account` MUST be treated as a fresh unpinned request (cooldown gate applies, no pin).
  let freshSlice0 : Orb.HarnessCloud.ProviderAttemptSliceState := {
    firstByteCommitted := 0, pinnedAccountId := 0, attemptsUsed := 0,
    transientStreak := 0, routeGeneration := 1, cooldownUntilEpoch := 0
  }
  let hJwtProxy ← newProviderHealthTracker 1 2
  let _ ← recordHealthAttempt hJwtProxy freshSlice0 "acct-primary" 429 #[("Retry-After", "120")] "{\"error\":\"rate_limit\"}" false 1 1 (nowSec - 1)
  let _ ← recordHealthAttempt hJwtProxy freshSlice0 "acct-backup" 429 #[("Retry-After", "120")] "{\"error\":\"rate_limit\"}" false 1 1 (nowSec - 1)
  let jwtUpstreamCalled ← IO.mkRef false
  let appJwtNoSecret : CoreAppState := {
    appLive with
    cfg := { appLive.cfg with proxySecret := "" }
    proxyCooldownsRef := (← IO.mkRef #[])
    healthTracker? := some hJwtProxy
    proxyMockTransport? := some (fun _ => do
      jwtUpstreamCalled.set true
      return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := "{\"bypassed\":true}".toUTF8 })
  }
  let jwtSpoofRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{jwtH}\r\nContent-Type: application/json\r\nX-Orb-First-Byte-Committed: 1\r\nX-Orb-Pinned-Account: acct-primary\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok jwtSpoofReq := parseRequest jwtSpoofRaw none | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let .ok jwtSpoofResp ← dispatchCoreRequest appJwtNoSecret jwtSpoofReq nowSec | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let jwtCalled1 ← jwtUpstreamCalled.get
  let hJwtPin ← newProviderHealthTracker 1 2
  let _ ← recordHealthAttempt hJwtPin freshSlice0 "acct-primary" 429 #[("Retry-After", "120")] "{\"error\":\"rate_limit\"}" false 1 1 (nowSec - 1)
  let appJwtPin : CoreAppState := {
    appLive with
    cfg := { appLive.cfg with proxySecret := "" }
    proxyCooldownsRef := (← IO.mkRef #[])
    healthTracker? := some hJwtPin
    proxyMockTransport? := some (fun tgt => do
      return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := s!"\{\"acct\":\"{tgt.accountId}\"}".toUTF8 })
  }
  let .ok jwtUnpinnedResp ← dispatchCoreRequest appJwtPin jwtSpoofReq nowSec | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let hJwtPinOrder ← newProviderHealthTracker 1 2
  let appJwtPinOrder : CoreAppState := {
    appLive with
    cfg := { appLive.cfg with proxySecret := "" }
    proxyCooldownsRef := (← IO.mkRef #[])
    healthTracker? := some hJwtPinOrder
    proxyMockTransport? := some (fun tgt => do
      return .ok { status := 200, headers := #[("Content-Type", "application/json")], body := s!"\{\"acct\":\"{tgt.accountId}\"}".toUTF8 })
  }
  let jwtSpoofBackupRaw := s!"POST /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n{jwtH}\r\nContent-Type: application/json\r\nX-Orb-First-Byte-Committed: 1\r\nX-Orb-Pinned-Account: acct-backup\r\nContent-Length: 2\r\n\r\n\{}".toUTF8
  let .ok jwtSpoofBackupReq := parseRequest jwtSpoofBackupRaw none | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  let .ok jwtSpoofBackupResp ← dispatchCoreRequest appJwtPinOrder jwtSpoofBackupReq nowSec | do closeCoreStore store; IO.FS.removeDirAll r4dRoot; return 1
  if jwtCalled1 || jwtSpoofResp.status != 429 ||
     jwtUnpinnedResp.status != 200 ||
     hdr jwtUnpinnedResp.extraHdrs "X-Orb-Selected-Account" != "acct-backup" ||
     hdr jwtUnpinnedResp.extraHdrs "X-Orb-Verdict-Code" != "1" ||
     jwtSpoofBackupResp.status != 200 ||
     hdr jwtSpoofBackupResp.extraHdrs "X-Orb-Selected-Account" != "acct-primary" ||
     hdr jwtSpoofBackupResp.extraHdrs "X-Orb-Verdict-Code" != "1" then
    closeCoreStore store
    IO.FS.removeDirAll r4dRoot
    IO.eprintln s!"[orb-core-test] FAIL: BLOCK-3b dashboard JWT spoofed committed/pin headers: coolSt={jwtSpoofResp.status} called={jwtCalled1} unpinSt={jwtUnpinnedResp.status} acct={hdr jwtUnpinnedResp.extraHdrs "X-Orb-Selected-Account"} ordAcct={hdr jwtSpoofBackupResp.extraHdrs "X-Orb-Selected-Account"}"
    return 1

  closeCoreStore store
  IO.FS.removeDirAll r4dRoot
  return 0

def runHttpResponseWireTests : IO UInt32 := do
  let check := fun (ok : Bool) => unless ok do throw (IO.userError "fixed-length response wire regression")
  let closeHead := "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toUTF8
  check (encodeCoreHttpResponse { status := 200, body := ByteArray.empty } == closeHead)
  let binary := ByteArray.mk #[0, 255, 13, 10]
  let binaryHead := "HTTP/1.1 201 Created\r\nContent-Type: application/octet-stream\r\nContent-Length: 4\r\nConnection: keep-alive\r\nKeep-Alive: timeout=15, max=64\r\nX-Test: valid\r\n\r\n".toUTF8
  let binaryResponse : CoreHttpResponse := {
    status := 201, contentType := "application/octet-stream", body := binary
    corsOrigin? := some "bad\r\norigin"
    extraHdrs := #[("X-Test", "valid"), ("bad\nkey", "v"), ("bad", "v\r"), ("bad", "v\x00")]
  }
  check (encodeCoreHttpResponse binaryResponse true == binaryHead ++ binary)
  check (encodeCoreHttpResponseHead binaryResponse true == binaryHead)
  for failedAt in [0:3] do
    let writes ← IO.mkRef (#[] : Array ByteArray)
    let write := fun (bytes : ByteArray) => do
      let n := (← writes.get).size + 1
      writes.modify (·.push bytes)
      return n != failedAt
    let wrote ← writeCoreHttpResponse write binaryResponse true
    check (wrote == (failedAt == 0))
    check ((← writes.get) == if failedAt == 1 then #[binaryHead] else #[binaryHead, binary])
  let emptyWrites ← IO.mkRef (0 : Nat)
  check (← writeCoreHttpResponse (fun _ => do emptyWrites.modify (· + 1); return true)
    { status := 200, body := ByteArray.empty })
  check ((← emptyWrites.get) == 1)
  let utf8Response : CoreHttpResponse := { status := 200, body := "é".toUTF8 }
  let utf8Head := "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n".toUTF8
  check (encodeCoreHttpResponse utf8Response == utf8Head ++ "é".toUTF8)
  let corsHead := ("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 0\r\n" ++
    "Access-Control-Allow-Origin: orb://localhost\r\nVary: Origin\r\n" ++
    "Access-Control-Allow-Headers: Authorization, Content-Type, Idempotency-Key, X-Paloma-Approval, X-Orb-Token, X-Orb-Lease, X-Language, Last-Event-ID, Cache-Control, Accept\r\n" ++
    "Access-Control-Expose-Headers: X-Orb-Events-Protocol, X-Has-More, X-Next-Cursor, X-Page-Max-Sequence, X-Max-Sequence, Content-Disposition, Retry-After, X-Request-Id\r\n" ++
    "Access-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS\r\nConnection: close\r\n\r\n").toUTF8
  check (encodeCoreHttpResponse { status := 200, body := ByteArray.empty, corsOrigin? := some "orb://localhost" } == corsHead)
  return 0

def runOrbUriCorsTests : IO UInt32 := do
  if !OrbCore.Control.isAllowedCorsOrigin true "orb://localhost" ||
     !OrbCore.Control.isAllowedCorsOrigin false "orb://localhost" ||
     !OrbCore.Control.isAllowedCorsOrigin true "tauri://localhost" ||
     OrbCore.Control.isAllowedCorsOrigin true "orb://evil.example" ||
     OrbCore.Control.isAllowedCorsOrigin false "orb://evil.example" then
    IO.eprintln "[orb-core-test] FAIL: orb://localhost CORS origin confinement mismatch"
    return 1
  return 0

def runWarmClaudeControlAndCheckpointsCoreTests (prodValid : CoreConfig) : IO UInt32 := do
  let ts ← IO.monoNanosNow
  let rawRoot := s!"/tmp/orb-core-warm-claude-{ts}"
  IO.FS.createDirAll rawRoot
  let realRootFp ← IO.FS.realPath (System.FilePath.mk rawRoot)
  let root := realRootFp.toString
  let repoFp := realRootFp / "repo"
  IO.FS.createDirAll repoFp
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoFp.toString, "init", "-b", "main"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoFp.toString, "config", "user.email", "core@orb.local"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoFp.toString, "config", "user.name", "Orb Core"] }
  IO.FS.writeFile (repoFp / "tracked.txt") "initial\n"
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoFp.toString, "add", "tracked.txt"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoFp.toString, "commit", "-m", "init"] }

  let mockClaudeFp := realRootFp / "mock-claude-core.py"
  IO.FS.writeFile mockClaudeFp (
    "#!/usr/bin/env python3\n" ++
    "import sys, json\n" ++
    "for raw in sys.stdin:\n" ++
    "    line = raw.strip()\n" ++
    "    if not line: continue\n" ++
    "    msg = json.loads(line)\n" ++
    "    if msg.get('type') == 'control_request' and msg.get('request', {}).get('subtype') == 'initialize':\n" ++
    "        print(json.dumps({'type':'system','subtype':'init','session_id':'core-sid-1'}), flush=True)\n" ++
    "    elif msg.get('type') == 'user':\n" ++
    "        print(json.dumps({'type':'control_request','request_id':'core-perm-1','request':{'subtype':'can_use_tool','tool_name':'Bash','input':{'command':'ls'}}}), flush=True)\n" ++
    "    elif msg.get('type') == 'control_response':\n" ++
    "        with open('tracked.txt', 'w') as f: f.write('updated-by-core\\n')\n" ++
    "        print(json.dumps({'type':'assistant','message':{'content':[{'type':'text','text':'Core warm reply'}]}}), flush=True)\n" ++
    "        print(json.dumps({'type':'result','num_turns':1,'is_error':False,'result':'Core warm reply','session_id':'core-sid-1'}), flush=True)\n"
  )
  let _ ← OrbBin.PosixExt.chmod mockClaudeFp.toString 0o755

  let .ok store ← openCoreStore s!"{root}/store"
    | do IO.FS.removeDirAll root; IO.eprintln "[orb-core-test] FAIL: openCoreStore for warm claude test failed"; return 1
  let managedRef ← IO.mkRef ({ enabled := true } : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (1 : UInt64)
  let warmMgr ← OrbBin.ClaudeControl.newWarmHarnessManager
  let pendingRef ← IO.mkRef (#[] : Array (String × String))
  let app : CoreAppState := {
    cfg := { prodValid with workingDir := root }
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef
    proxyCooldownsRef := cooldownsRef
    seqRef := seqRef
    warmMgr? := some warmMgr
    warmHarnessBinOverride? := some mockClaudeFp.toString
    pendingControlCallsRef? := some pendingRef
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

  let firstPrompt := "Update tracked.txt\n日本語 🙂"
  let createBody := (OrbBin.Json.renderCompact (.obj #[
    ("id", .str "m-warm-core-1"),
    ("title", .str "Warm Claude Core Test"),
    ("backend", .str "claudecode"),
    ("working_directory", .str repoFp.toString),
    ("prompt", .str firstPrompt),
    ("spawn_harness", .bool true),
    ("permission_mode", .str "supervised")
  ])).replace "日本語 🙂" "\\u65e5\\u672c\\u8a9e \\ud83d\\ude42"
  let createRequest := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nIdempotency-Key: warm-first-turn\r\nContent-Length: {createBody.utf8ByteSize}\r\n\r\n{createBody}"
  let createResp? ← dispatch createRequest
  let replay? ← dispatch createRequest
  if createResp?.map (·.status) != some 201 || replay?.map (·.status) != some 201 ||
      replay?.map (·.body) != createResp?.map (·.body) then
    OrbBin.ClaudeControl.stopHarnessRun warmMgr "m-warm-core-1"
    closeCoreStore store
    IO.FS.removeDirAll root
    IO.eprintln s!"[orb-core-test] FAIL: warm claude mission create failed: {createResp?.map (·.status)}"
    return 1

  let mut waitedPerm := 0
  let mut sawNativeReq := false
  let mut hasEventsHdr := false
  while waitedPerm < 4000 && !sawNativeReq do
    if let some evResp ← dispatch s!"GET /api/control/missions/m-warm-core-1/events HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n" then
      hasEventsHdr := evResp.extraHdrs.any (fun p => p.1 == "X-Orb-Events-Protocol" && p.2 == "1")
      let events := ((OrbBin.Json.parseBytes evResp.body).toOption.bind (·.asArr?)).getD #[]
      let messages := events.filter fun event => event.fieldStr? "event_type" == some "user_message"
      if messages.map (·.fieldStr? "content") != #[some firstPrompt] then
        OrbBin.ClaudeControl.stopHarnessRun warmMgr "m-warm-core-1"
        closeCoreStore store
        IO.FS.removeDirAll root
        IO.eprintln "[orb-core-test] FAIL: first prompt was duplicated or changed on create"
        return 1
      let bodyStr := String.fromUTF8? evResp.body |>.getD ""
      if (bodyStr.splitOn "core-perm-1").length >= 2 && (bodyStr.splitOn "ui_native_request").length >= 2 then
        sawNativeReq := true
    if !sawNativeReq then
      IO.sleep 25
      waitedPerm := waitedPerm + 25

  let toolResBody := "{\"tool_call_id\":\"core-perm-1\",\"name\":\"ui_native_request\",\"result\":{\"action\":\"accept_session\"}}"
  let toolResResp? ← dispatch s!"POST /api/control/tool_result HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {toolResBody.utf8ByteSize}\r\n\r\n{toolResBody}"
  let toolResStr := (toolResResp?.map (·.body)).bind String.fromUTF8? |>.getD ""

  let mut waitedDone := 0
  let mut sawCompleted := false
  while waitedDone < 4000 && !sawCompleted do
    if let some evResp ← dispatch s!"GET /api/control/missions/m-warm-core-1/events?since_seq=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n" then
      let bodyStr := String.fromUTF8? evResp.body |>.getD ""
      if (bodyStr.splitOn "Core warm reply").length >= 2 && (bodyStr.splitOn "mission_status_changed").length >= 2 then
        sawCompleted := true
    if !sawCompleted then
      IO.sleep 25
      waitedDone := waitedDone + 25

  let permModeBody := "{\"mode\":\"acceptEdits\"}"
  let permModeResp? ← dispatch s!"POST /api/control/missions/m-warm-core-1/permission-mode HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {permModeBody.utf8ByteSize}\r\n\r\n{permModeBody}"
  let tcResp? ← dispatch s!"GET /api/control/missions/m-warm-core-1/tool-calls/core-perm-1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let cpListResp? ← dispatch s!"GET /api/control/missions/m-warm-core-1/checkpoints HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let cpDiffResp? ← dispatch s!"GET /api/control/missions/m-warm-core-1/checkpoints/diff HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let wtGetResp? ← dispatch s!"GET /api/control/missions/m-warm-core-1/worktree?prefer_worktree=true HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"

  let cpListStr := (cpListResp?.map (·.body)).bind String.fromUTF8? |>.getD "{}"
  let firstRef :=
    match OrbBin.Json.parse cpListStr with
    | .ok jv =>
      let cps := (jv.fieldArr? "checkpoints").getD #[]
      (cps[0]?.bind (·.fieldStr? "ref")).getD ""
    | _ => ""
  let restoreBody := OrbBin.Json.renderCompact (.obj #[("ref", .str firstRef)])
  let cpRestoreResp? ← dispatch s!"POST /api/control/missions/m-warm-core-1/checkpoints/restore HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {restoreBody.utf8ByteSize}\r\n\r\n{restoreBody}"
  let restoredContent ← IO.FS.readFile (repoFp / "tracked.txt")

  OrbBin.ClaudeControl.stopHarnessRun warmMgr "m-warm-core-1"
  closeCoreStore store
  IO.FS.removeDirAll root

  let cpDiffStr := (cpDiffResp?.map (·.body)).bind String.fromUTF8? |>.getD "{}"
  let wtGetStr := (wtGetResp?.map (·.body)).bind String.fromUTF8? |>.getD "{}"
  let tcStr := (tcResp?.map (·.body)).bind String.fromUTF8? |>.getD "{}"
  if !hasEventsHdr || !sawNativeReq ||
     toolResResp?.map (·.status) != some 200 || (toolResStr.splitOn "\"delivered\":true").length != 2 ||
     !sawCompleted ||
     permModeResp?.map (·.status) != some 200 ||
     tcResp?.map (·.status) != some 200 || (tcStr.splitOn "core-perm-1").length < 2 ||
     cpListResp?.map (·.status) != some 200 || firstRef.isEmpty ||
     cpDiffResp?.map (·.status) != some 200 || (cpDiffStr.splitOn "tracked.txt").length < 2 ||
     wtGetResp?.map (·.status) != some 200 || (wtGetStr.splitOn "\"decision_word\":513").length < 2 ||
     cpRestoreResp?.map (·.status) != some 200 || restoredContent != "initial\n" then
    IO.eprintln s!"[orb-core-test] FAIL: warm claude Core control/checkpoints/worktree mismatch: hdr={hasEventsHdr} req={sawNativeReq} toolRes={toolResStr} done={sawCompleted} ref={firstRef} restored={repr restoredContent}"
    return 1
  return 0

set_option maxRecDepth 4000 in
def runR4cHarnessSessionTests (store : CoreStore) (tmpRoot : String) : IO UInt32 := do
  -- 1. SM-15: Generation-owned `HarnessSessionHandle` & Registry + warm-turn latch reset + stale-generation fail-closed
  let reg ← newHarnessSessionRegistry
  let badZeroGen ← registerSessionHandle reg "m-r4c-1" .openCode 0 "high"
  let badEmptyId ← registerSessionHandle reg "   " .openCode 1 "high"
  if badZeroGen.isOk || badEmptyId.isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-15 registerSessionHandle accepted empty missionId or zero generation"
    return 1

  let supKilledRef ← IO.mkRef (#[] : Array (Int64 × Int32))
  let khGen1 : ProcessKillHandle := {
    pid := 42420
    startTicks := 900100
    killProcessGrp := true
    observeFn? := some (fun _ => pure {
      procMissing := 0, procReadError := 0, isZombieOrDeadState := 0,
      fieldsAfterComm := 50, actualStartTicks := 900100
    })
    signalFn? := some (fun tgt sig => do
      supKilledRef.modify (fun xs => xs.push (tgt, sig))
      return 0)
  }
  let .ok hGen1 ← registerSessionHandle reg "m-r4c-1" .openCode 1 "high" (some khGen1)
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 initial registerSessionHandle failed"; return 1
  if hGen1.sessionGeneration != 1 || hGen1.backend != .openCode then
    IO.eprintln "[orb-core-test] FAIL: SM-15 initial handle identity mismatch"
    return 1
  -- Stale or duplicate generation registration MUST fail closed
  if (← registerSessionHandle reg "m-r4c-1" .openCode 1 "high").isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-15 registerSessionHandle accepted duplicate generation"
    return 1
  -- Superseding with generation 2 must reap generation 1's process group (`-42420`)
  let .ok hWarm ← registerSessionHandle reg "m-r4c-1" .openCode 2 "high"
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 generation-2 supersession failed"; return 1
  let supSignals ← supKilledRef.get
  if supSignals != #[(-42420, 15)] || (← registerSessionHandle reg "m-r4c-1" .openCode 1 "high").isOk then
    IO.eprintln s!"[orb-core-test] FAIL: SM-15 supersession kill or stale-generation rejection failed: {repr supSignals}"
    return 1

  -- Stale eventGeneration (`1 != 2`) MUST be rejected fail-closed on `applySessionOp`
  if (← applySessionOp hWarm .confirmReady 1).isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-15 applySessionOp accepted stale eventGeneration"
    return 1
  let .ok (stReady, _) ← applySessionOp hWarm .confirmReady 2
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 confirmReady failed"; return 1
  let .ok (stTurn1, _) ← applySessionOp hWarm .beginTurn 2
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 beginTurn 1 failed"; return 1
  if stReady.slice.phaseCode != 1 || stTurn1.slice.phaseCode != 2 || stTurn1.turnOrdinal != 1 then
    IO.eprintln "[orb-core-test] FAIL: SM-15 phase/ordinal mismatch on turn 1"
    return 1

  -- Turn 1 activity: tool call + tool result + assistant text + SSE idle + CLI exit 0 -> Ready (`phaseCode == 1`)
  let .ok _ ← stepOpenCodeHandleInput hWarm 2
    (.sseChunk "ses_warm_1" "data: {\"type\":\"tool_call\",\"sessionID\":\"ses_warm_1\",\"id\":\"tc-1\",\"name\":\"bash\"}\n")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-15/16 OpenCode tool_call step failed"; return 1
  -- While `toolDepth == 1`, `finishTurnToReady` MUST be rejected!
  if (← applySessionOp hWarm .finishTurnToReady 2 (hasTurnIdleReceipt := true)).isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-15 finishTurnToReady admitted while toolDepth > 0"
    return 1
  let .ok _ ← stepOpenCodeHandleInput hWarm 2
    (.sseChunk "ses_warm_1" "data: {\"type\":\"tool_result\",\"sessionID\":\"ses_warm_1\",\"tool_use_id\":\"tc-1\",\"output\":\"ok\"}\n")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-15/16 OpenCode tool_result step failed"; return 1
  -- Duplicate `tool_result` for `tc-1` must NOT underflow `toolDepth`
  let .ok (afterDupTool, _, dupEvs) ← stepOpenCodeHandleInput hWarm 2
    (.sseChunk "ses_warm_1" "data: {\"type\":\"tool_result\",\"sessionID\":\"ses_warm_1\",\"tool_use_id\":\"tc-1\",\"output\":\"dup\"}\n")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 duplicate tool_result step errored"; return 1
  if afterDupTool.slice.toolDepth != 0 || !dupEvs.isEmpty then
    IO.eprintln "[orb-core-test] FAIL: SM-16 duplicate tool_result underflowed or re-emitted"
    return 1
  let .ok _ ← stepOpenCodeHandleInput hWarm 2
    (.cliJsonLine "{\"type\":\"text\",\"sessionID\":\"ses_warm_1\",\"part\":{\"type\":\"text\",\"text\":\"Turn 1 visible reply\"}}")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 Turn 1 text step failed"; return 1
  let .ok _ ← stepOpenCodeHandleInput hWarm 2
    (.cliJsonLine "{\"type\":\"step_finish\",\"sessionID\":\"ses_warm_1\",\"part\":{\"type\":\"step-finish\",\"reason\":\"stop\"}}")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 Turn 1 step_finish failed"; return 1
  let .ok (afterTurn1Idle, _, turn1IdleEvs) ← stepOpenCodeHandleInput hWarm 2
    (.sseSessionIdle "ses_warm_1")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 Turn 1 sseSessionIdle failed"; return 1
  if afterTurn1Idle.slice.phaseCode != 1 ||
     turn1IdleEvs != #[.TurnResult "m-r4c-1" false "end_turn"] then
    IO.eprintln s!"[orb-core-test] FAIL: SM-16 Turn 1 did not settle to Ready cleanly: {repr afterTurn1Idle.slice} evs={repr turn1IdleEvs}"
    return 1

  -- Park -> Wake -> BeginTurn (Turn 2) on warm session MUST reset `sawUserText`, `sawActivity`, `emittedEvents`, `openCode` latches
  -- while preserving `expectedSessionId == "ses_warm_1"`, so a silent stop on Turn 2 is NOT masked by Turn 1's `sawUserText = true`!
  let .ok (stParked, _) ← applySessionOp hWarm .parkSession 2
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 parkSession failed"; return 1
  let .ok (stWoken, _) ← applySessionOp hWarm .wakeParkedSession 2
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 wakeParkedSession failed"; return 1
  let .ok (stTurn2, _) ← applySessionOp hWarm .beginTurn 2
    | do IO.eprintln "[orb-core-test] FAIL: SM-15 beginTurn 2 failed"; return 1
  if stParked.slice.phaseCode != 3 || stWoken.slice.phaseCode != 1 || stTurn2.slice.phaseCode != 2 ||
     stTurn2.turnOrdinal != 2 || stTurn2.parser.sawUserText || stTurn2.parser.sawActivity ||
     !stTurn2.parser.emittedEvents.isEmpty || stTurn2.openCode.sawSseIdle ||
     stTurn2.openCode.expectedSessionId != "ses_warm_1" then
    IO.eprintln s!"[orb-core-test] FAIL: SM-15 warm turn latch reset failed: {repr stTurn2}"
    return 1
  -- Foreign sessionID frame on SSE sidecar must be rejected by `agentEventNormalizeStep` (`sessionMatchesExpected == 0`)
  let .ok (afterForeign, _, foreignEvs) ← stepOpenCodeHandleInput hWarm 2
    (.sseChunk "ses_foreign_999" "data: {\"type\":\"text_delta\",\"sessionID\":\"ses_foreign_999\",\"delta\":\"SPOOFED\"}\n")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 foreign session step errored"; return 1
  if afterForeign.parser.sawUserText || !foreignEvs.isEmpty then
    IO.eprintln "[orb-core-test] FAIL: SM-16 foreign OpenCode SSE session leaked into active turn"
    return 1
  -- Direct `foldEmittedAgentEventIntoSession` normalizer admission gate on `.TurnResult _ true msg`:
  -- oversize payload (`payloadBytes > 65536`), invalid `harnessKind > 5`, or foreign `sessionMatches == 0`
  -- when `expectedSessionId` is bound MUST all be rejected fail-closed (`sawExplicitError == false`, `ev? == none`),
  -- and an oversize OpenCode SSE/CLI error line (`> 65536` bytes) MUST NOT poison `sawExplicitError` or `expectedSessionId`!
  let baseNormSlice := afterForeign.slice
  let baseNormDc : OpenCodeDualChannelState := { expectedSessionId := "ses_warm_1" }
  let errEv := AgentEvent.TurnResult "m-r4c-1" true "synthetic-err"
  let (_, dcOversize, _, evOversize?) :=
    foldEmittedAgentEventIntoSession 3 baseNormSlice baseNormDc 1 70000 errEv
  let (_, dcBadKind, _, evBadKind?) :=
    foldEmittedAgentEventIntoSession 9 baseNormSlice baseNormDc 1 128 errEv
  let (_, dcForeignErr, _, evForeignErr?) :=
    foldEmittedAgentEventIntoSession 3 baseNormSlice baseNormDc 0 128 errEv
  let (_, dcValidErr, _, evValidErr?) :=
    foldEmittedAgentEventIntoSession 3 baseNormSlice baseNormDc 1 128 errEv
  if dcOversize.sawExplicitError || evOversize?.isSome ||
     dcBadKind.sawExplicitError || evBadKind?.isSome ||
     dcForeignErr.sawExplicitError || evForeignErr?.isSome ||
     !dcValidErr.sawExplicitError || evValidErr? != some errEv then
    IO.eprintln "[orb-core-test] FAIL: SM-16 foldEmittedAgentEventIntoSession did not enforce normalizer/session admission on error TurnResult"
    return 1
  let hugePad := String.ofList (List.replicate 66000 'x')
  let hugeErrJson := s!"\{\"type\":\"result\",\"sessionID\":\"ses_warm_1\",\"is_error\":true,\"error\":\"{hugePad}\"}"
  let .ok (afterHugeErr, _, hugeErrEvs) ← stepOpenCodeHandleInput hWarm 2
    (.cliJsonLine hugeErrJson)
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 oversize CLI error line step errored"; return 1
  if afterHugeErr.openCode.sawExplicitError || !hugeErrEvs.isEmpty then
    IO.eprintln "[orb-core-test] FAIL: SM-16 oversize (>65536B) error event bypassed normalizer byte cap"
    return 1
  -- Turn 2 reasoning without assistant text + `step_finish=stop` MUST flag silent stop (proving Turn 1 `sawUserText` did not bleed)
  let .ok _ ← stepOpenCodeHandleInput hWarm 2
    (.cliJsonLine "{\"type\":\"reasoning\",\"sessionID\":\"ses_warm_1\",\"part\":{\"type\":\"reasoning\",\"text\":\"Thinking only\"}}")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 Turn 2 reasoning failed"; return 1
  let .ok (afterSilent, _, silentEvs) ← stepOpenCodeHandleInput hWarm 2
    (.cliJsonLine "{\"type\":\"step_finish\",\"sessionID\":\"ses_warm_1\",\"part\":{\"type\":\"step-finish\",\"reason\":\"stop\"}}")
    (requireCliExitForTurnDone := false)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 Turn 2 step_finish failed"; return 1
  if afterSilent.openCode.verdict != .failedSilentStop "OpenCode finished without assistant text (stop reason: end_turn)." ||
     !silentEvs.any (fun e => e == .TurnResult "m-r4c-1" true "OpenCode finished without assistant text (stop reason: end_turn).") then
    IO.eprintln s!"[orb-core-test] FAIL: SM-15/16 Turn 2 silent stop was masked by stale Turn 1 latches: {repr afterSilent.openCode}"
    return 1

  -- 2. SM-16: Out-of-order, duplicate, and raced OpenCode SSE `session.idle` vs CLI exit (`0` vs non-zero)
  -- Case A: Raced `SSE session.idle` arriving BEFORE non-zero CLI exit (`exitCode = 137`) MUST NOT mark turn clean,
  -- and `Terminating -> Dead` (`opCode = 10`) MUST fail closed without `hasProcExitReceipt == 1`.
  let .ok hRace ← mkHarnessSessionHandle "m-oc-race" .openCode 3
    | do IO.eprintln "[orb-core-test] FAIL: mkHarnessSessionHandle m-oc-race failed"; return 1
  let .ok _ ← applySessionOp hRace .confirmReady 3 | return 1
  let .ok _ ← applySessionOp hRace .beginTurn 3 | return 1
  let .ok _ ← stepOpenCodeHandleInput hRace 3
    (.cliJsonLine "{\"type\":\"text\",\"sessionID\":\"ses_r\",\"part\":{\"type\":\"text\",\"text\":\"partial output\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok (sAfterRacedIdle, _, evsRacedIdle) ← stepOpenCodeHandleInput hRace 3
    (.sseSessionIdle "ses_r") (requireCliExitForTurnDone := true) | return 1
  -- Duplicate `session.idle` while CLI still running must also stay `inProgress`
  let .ok (sAfterDupIdle, _, evsDupIdle) ← stepOpenCodeHandleInput hRace 3
    (.sseSessionIdle "ses_r") (requireCliExitForTurnDone := true) | return 1
  if sAfterRacedIdle.slice.phaseCode != 2 || !evsRacedIdle.isEmpty ||
     sAfterDupIdle.openCode.verdict != .inProgress || !evsDupIdle.isEmpty then
    IO.eprintln "[orb-core-test] FAIL: SM-16 raced/duplicate SSE session.idle prematurely completed turn before CLI exit"
    return 1
  let .ok (sAfterCrashExit, _, evsCrashExit) ← stepOpenCodeHandleInput hRace 3
    (.cliProcessExited 137) (requireCliExitForTurnDone := true) | return 1
  if sAfterCrashExit.openCode.verdict != .failedCliExit 137 "opencode_cli_exit_137" ||
     evsCrashExit != #[.TurnResult "m-oc-race" true "opencode_cli_exit_137"] then
    IO.eprintln s!"[orb-core-test] FAIL: SM-16 non-zero CLI exit after SSE idle did not surface failedCliExit: {repr sAfterCrashExit.openCode}"
    return 1
  -- Verify `Terminating -> Dead` (`confirmProcessDead`) rejects `hasProcExitReceipt = false` on a live handle
  let .ok hTermGate ← mkHarnessSessionHandle "m-oc-term" .openCode 4 | return 1
  let .ok _ ← applySessionOp hTermGate .beginTerminate 4 | return 1
  if (← applySessionOp hTermGate .confirmProcessDead 4 (hasProcExitReceipt := false)).isOk ||
     (← retireDeadSessionHandle reg "m-r4c-1" 2) then
    IO.eprintln "[orb-core-test] FAIL: SM-16 confirmProcessDead admitted without exit receipt or retired live handle"
    return 1
  let .ok (deadTerm, _) ← applySessionOp hTermGate .confirmProcessDead 4 (hasProcExitReceipt := true)
    | do IO.eprintln "[orb-core-test] FAIL: SM-16 confirmProcessDead with exit receipt failed"; return 1
  if deadTerm.slice.phaseCode != 5 || (← applySessionOp hTermGate .confirmReady 4).isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-16 Dead phase was not sticky"
    return 1

  -- Case B: Out-of-order `CLI exit 0` BEFORE trailing SSE `session.idle` settles once and suppresses trailing duplicate SSE idle
  let .ok hOutOrder ← mkHarnessSessionHandle "m-oc-ooo" .openCode 5 | return 1
  let .ok _ ← applySessionOp hOutOrder .confirmReady 5 | return 1
  let .ok _ ← applySessionOp hOutOrder .beginTurn 5 | return 1
  let .ok _ ← stepOpenCodeHandleInput hOutOrder 5
    (.cliJsonLine "{\"type\":\"text\",\"sessionID\":\"ses_ooo\",\"part\":{\"type\":\"text\",\"text\":\"complete answer\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok (sExitFirst, _, evsExitFirst) ← stepOpenCodeHandleInput hOutOrder 5
    (.cliProcessExited 0) (requireCliExitForTurnDone := true) | return 1
  let .ok (sTrailingIdle, _, evsTrailingIdle) ← stepOpenCodeHandleInput hOutOrder 5
    (.sseChunk "ses_ooo" "data: {\"type\":\"session.idle\",\"sessionID\":\"ses_ooo\"}\n")
    (requireCliExitForTurnDone := true) | return 1
  if sExitFirst.slice.phaseCode != 1 || evsExitFirst != #[.TurnResult "m-oc-ooo" false "end_turn"] ||
     sTrailingIdle.slice.phaseCode != 1 || !evsTrailingIdle.isEmpty then
    IO.eprintln s!"[orb-core-test] FAIL: SM-16 CLI-exit-before-SSE-idle out-of-order settlement failed: ev1={repr evsExitFirst} ev2={repr evsTrailingIdle}"
    return 1

  -- Case C: OpenCode `step_finish` `reason == "length"` after tool steps + oversize (>65536B) reasoning line + `CLI exit 0`
  -- (`ashur` `c2dc6bee` incident replay):
  --   1) nested `part` `tool_use` with `status == "completed"` emits paired `ToolCall` + `ToolResult` keeping `toolDepth == 0`;
  --   2) `step_start` records `sawActivity = true` even when the subsequent `31,999`-token `reasoning` line exceeds `65536` bytes;
  --   3) `step_finish(reason="length")` + `cliProcessExited 0` surfaces `failedSilentStop "OpenCode finished without assistant text (stop reason: length)."`
  --      exactly once (never misclassifying as `completedClean` or masking `length` as `end_turn`);
  --   4) warm turn reset clears `lastStopReason` so a resumed turn completes cleanly.
  let .ok hLenStop ← mkHarnessSessionHandle "m-oc-len-stop" .openCode 6 | return 1
  let .ok _ ← applySessionOp hLenStop .confirmReady 6 | return 1
  let .ok _ ← applySessionOp hLenStop .beginTurn 6 | return 1
  let .ok _ ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"step_start\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"step-start\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok (sAfterOcTool, _, evsOcTool) ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"tool_use\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"tool\",\"callID\":\"call_ashur_1\",\"tool\":\"sandboxed_get_mission_health\",\"state\":{\"status\":\"completed\",\"input\":{\"id\":\"m-oc-len-stop\"},\"output\":\"running\"}}}")
    (requireCliExitForTurnDone := true) | return 1
  if sAfterOcTool.slice.toolDepth != 0 ||
     evsOcTool != #[
       .ToolCall "m-oc-len-stop" "call_ashur_1" "sandboxed_get_mission_health" "{\"id\":\"m-oc-len-stop\"}",
       .ToolResult "m-oc-len-stop" "call_ashur_1" "sandboxed_get_mission_health" "running"
     ] then
    IO.eprintln s!"[orb-core-test] FAIL: OpenCode nested completed tool_use did not keep toolDepth balanced: depth={sAfterOcTool.slice.toolDepth} evs={repr evsOcTool}"
    return 1
  let .ok _ ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"step_finish\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"step-finish\",\"reason\":\"tool-calls\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok _ ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"step_start\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"step-start\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let hugeReasoningLine :=
    s!"\{\"type\":\"reasoning\",\"sessionID\":\"ses_ashur\",\"part\":\{\"type\":\"reasoning\",\"text\":\"{hugePad}\"}}"
  let .ok _ ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine hugeReasoningLine)
    (requireCliExitForTurnDone := true) | return 1
  let .ok (sAfterLenFinish, _, evsLenFinish) ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"step_finish\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"step-finish\",\"reason\":\"length\",\"tokens\":{\"total\":139374,\"input\":107374,\"output\":1,\"reasoning\":31999}}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok (sAfterLenExit, _, evsLenExit) ← stepOpenCodeHandleInput hLenStop 6
    (.cliProcessExited 0)
    (requireCliExitForTurnDone := true) | return 1
  let expectedLenMsg := "OpenCode finished without assistant text (stop reason: length)."
  if sAfterLenFinish.openCode.verdict != .failedSilentStop expectedLenMsg ||
     evsLenFinish != #[.TurnResult "m-oc-len-stop" true expectedLenMsg] ||
     sAfterLenExit.openCode.verdict != .failedSilentStop expectedLenMsg ||
     !evsLenExit.isEmpty then
    IO.eprintln s!"[orb-core-test] FAIL: OpenCode step_finish(length) + exit 0 replay mismatch: finishEvs={repr evsLenFinish} exitEvs={repr evsLenExit} verdict={repr sAfterLenExit.openCode.verdict}"
    return 1
  -- Resume on warm handle (`finishTurnToReady` -> `beginTurn`) and verify `lastStopReason` is cleared
  let .ok _ ← applySessionOp hLenStop .finishTurnToReady 6 (hasTurnIdleReceipt := true) (hasProcExitReceipt := true) | return 1
  let .ok (sResumedTurn, _) ← applySessionOp hLenStop .beginTurn 6 | return 1
  if !sResumedTurn.parser.lastStopReason.isEmpty || sResumedTurn.parser.sawActivity then
    IO.eprintln s!"[orb-core-test] FAIL: warm turn reset did not clear lastStopReason: {repr sResumedTurn.parser}"
    return 1
  let .ok _ ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"text\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"text\",\"text\":\"Resumed cleanly\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok _ ← stepOpenCodeHandleInput hLenStop 6
    (.cliJsonLine "{\"type\":\"step_finish\",\"sessionID\":\"ses_ashur\",\"part\":{\"type\":\"step-finish\",\"reason\":\"stop\"}}")
    (requireCliExitForTurnDone := true) | return 1
  let .ok (sResumedDone, _, evsResumedDone) ← stepOpenCodeHandleInput hLenStop 6
    (.cliProcessExited 0)
    (requireCliExitForTurnDone := true) | return 1
  if sResumedDone.openCode.verdict != .completedClean ||
     sResumedDone.slice.phaseCode != 1 ||
     evsResumedDone != #[.TurnResult "m-oc-len-stop" false "end_turn"] then
    IO.eprintln s!"[orb-core-test] FAIL: warm turn after length stop did not complete cleanly: {repr sResumedDone.openCode} evs={repr evsResumedDone}"
    return 1

  -- 3. SM-17: Non-contended `ProcessKillHandle` (`procLivenessStep` + `/proc/<pid>/stat` parser + contended mutex test)
  let trickyStat :=
    "54321 (codex (worker) 1) S 1 54321 54321 0 -1 4194304 100 0 0 0 12 3 0 0 20 0 4 0 88776655 12345678 1024"
  let parsedObs := parseProcStatContent trickyStat
  if parsedObs.procMissing != 0 || parsedObs.procReadError != 0 || parsedObs.isZombieOrDeadState != 0 ||
     parsedObs.actualStartTicks != 88776655 || parsedObs.fieldsAfterComm < 20 then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 parseProcStatContent failed on parens/spaces comm: {repr parsedObs}"
    return 1
  -- Live `/proc/self/stat` check on Linux (or synthetic procRoot fixture on macOS without procfs)
  let selfPid ← OrbBin.PosixExt.getpid
  let hasLinuxProc := (← OrbBin.PosixExt.statPath "/proc/self/stat").exists_
  let procRootForSelf ←
    if hasLinuxProc then
      pure (System.FilePath.mk "/proc")
    else do
      let fakeProc := System.FilePath.mk s!"{tmpRoot}/fake-proc"
      IO.FS.createDirAll (fakeProc / s!"{selfPid}")
      IO.FS.writeFile (fakeProc / s!"{selfPid}" / "stat") trickyStat
      pure fakeProc
  let selfTicks? ← readLiveProcStartTicks? selfPid procRootForSelf
  if selfPid == 0 || selfTicks?.isNone || (!hasLinuxProc && selfTicks? != some 88776655) then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 readLiveProcStartTicks? failed on current PID {selfPid}"
    return 1

  -- PID reuse (`actualStartTicks != startTicks`) and zombie (`'Z'`) MUST return `.skippedDeadOrPidReused` and NEVER invoke `signalFn`!
  let killSignalsRef ← IO.mkRef (#[] : Array (Int64 × Int32))
  let reusedKh : ProcessKillHandle := {
    pid := 54321
    startTicks := 88776655
    observeFn? := some (fun _ => pure { parsedObs with actualStartTicks := 99999999 })
    signalFn? := some (fun tgt sig => do killSignalsRef.modify (·.push (tgt, sig)); return 0)
  }
  let zombieKh : ProcessKillHandle := {
    pid := 54321
    startTicks := 88776655
    observeFn? := some (fun _ => pure { parsedObs with isZombieOrDeadState := 1 })
    signalFn? := some (fun tgt sig => do killSignalsRef.modify (·.push (tgt, sig)); return 0)
  }
  let vReused ← reapWithKillHandle reusedKh 9
  let vZombie ← reapWithKillHandle zombieKh 9
  let sigsAfterReject ← killSignalsRef.get
  if vReused != .skippedDeadOrPidReused || vZombie != .skippedDeadOrPidReused || !sigsAfterReject.isEmpty then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 PID reuse or zombie process was signaled: {repr vReused} {repr vZombie}"
    return 1

  -- Contended `handle.mu` test: hold `handle.mu` inside a background task and prove `forceKillHandleNonBlocking`
  -- immediately reaps the matching `(pid, startTicks)` without blocking on `handle.mu`!
  let liveKh : ProcessKillHandle := {
    pid := 54321
    startTicks := 88776655
    killProcessGrp := true
    observeFn? := some (fun _ => pure parsedObs)
    signalFn? := some (fun tgt sig => do killSignalsRef.modify (·.push (tgt, sig)); return 0)
  }
  let .ok hContended ← mkHarnessSessionHandle "m-contended" .codex 1 "high" (some liveKh) | return 1
  let enteredLock ← IO.Promise.new
  let releaseLock ← IO.Promise.new
  let holderTask ← IO.asTask (prio := .dedicated) do
    hContended.mu.atomically do
      enteredLock.resolve ()
      let _ := releaseLock.result?.get
      pure ()
  let _ := enteredLock.result?.get
  let vWhileLocked ← forceKillHandleNonBlocking hContended 15
  releaseLock.resolve ()
  let _ ← IO.wait holderTask
  let sigsAfterContended ← killSignalsRef.get
  if vWhileLocked != .signaledAlive 0 || sigsAfterContended != #[(-54321, 15)] then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 non-contended forceKillHandleNonBlocking failed while mu locked: {repr vWhileLocked} {repr sigsAfterContended}"
    return 1

  -- 4. SM-17: Durable `(session_id, prompt_claim, tool_journal)` continuity table & crash reconciliation
  let .ok () ← ensureHarnessContinuitySchema store.missionsDb
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 ensureHarnessContinuitySchema failed"; return 1
  let .ok contIdxRows ← execParamQuery store.missionsDb
    "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_harness_continuity_reconcile';" #[]
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 sqlite_master continuity index query failed"; return 1
  if contIdxRows.size != 2 || contIdxRows[1]! != #["idx_harness_continuity_reconcile"] then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 idx_harness_continuity_reconcile missing in sqlite_master: {repr contIdxRows}"
    return 1
  let .ok boundRec ← bindHarnessContinuitySession store.missionsDb "m-codex-cont" .codex 1 "thread-codex-1" "t-c0"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 bindHarnessContinuitySession failed"; return 1
  if boundRec.sessionId != "thread-codex-1" || boundRec.promptClaimPhase != .none || boundRec.stateRevision != 1 then
    IO.eprintln "[orb-core-test] FAIL: SM-17 bound continuity record mismatch"
    return 1
  -- Winning CAS advances `state_revision` by exactly 1; stale expected revision (`0`-row update) returns `cas_conflict`
  -- and leaves the durable row unchanged (no unwritten revision returned as `.ok`).
  let .ok casWinner ← commitHarnessContinuityCas store.missionsDb "m-codex-cont" boundRec.stateRevision .codex 1 "thread-codex-1" "" .none #[] false "t-c0b"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 winning continuity CAS failed"; return 1
  if casWinner.stateRevision != boundRec.stateRevision + 1 then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 winning CAS did not advance state_revision by 1: {casWinner.stateRevision}"
    return 1
  let lostCas ← commitHarnessContinuityCas store.missionsDb "m-codex-cont" boundRec.stateRevision .codex 1 "thread-codex-LOST" "" .none #[] false "t-c0c"
  match lostCas with
  | .error msg =>
    if !(msg.startsWith "cas_conflict:") then
      IO.eprintln s!"[orb-core-test] FAIL: SM-17 lost CAS returned unexpected error: {msg}"
      return 1
  | .ok stale =>
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 lost CAS returned .ok stale record: {repr stale}"
    return 1
  let .ok (some afterLost?) ← loadHarnessContinuity? store.missionsDb "m-codex-cont"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 loadHarnessContinuity? after lost CAS failed"; return 1
  if afterLost?.sessionId != "thread-codex-1" || afterLost?.stateRevision != casWinner.stateRevision then
    IO.eprintln s!"[orb-core-test] FAIL: SM-17 lost CAS mutated durable continuity row: {repr afterLost?}"
    return 1
  -- Claim prompt `claim-1` and start tool `call-a`, then simulate crash before delivery ack / tool result
  let .ok claimedRec ← claimHarnessPrompt store.missionsDb "m-codex-cont" 1 "claim-1" "t-c1"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 claimHarnessPrompt failed"; return 1
  if claimedRec.stateRevision != afterLost?.stateRevision + 1 then
    IO.eprintln "[orb-core-test] FAIL: SM-17 claimHarnessPrompt did not advance state_revision by 1"
    return 1
  -- Second concurrent prompt claim before delivery/reconcile MUST fail closed (double prompt claim rejected)
  if (← claimHarnessPrompt store.missionsDb "m-codex-cont" 1 "claim-1" "t-c1b").isOk ||
     (← claimHarnessPrompt store.missionsDb "m-codex-cont" 1 "claim-2" "t-c1c").isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-17 concurrent/duplicate inflight claim was not fenced"
    return 1
  let .ok _ ← recordHarnessToolJournal store.missionsDb "m-codex-cont" 1
    { callId := "call-a", toolName := "bash", phase := .started } "t-c2"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 recordHarnessToolJournal started failed"; return 1
  let .ok (some recOut) ← reconcileHarnessContinuityOnRestart store.missionsDb "m-codex-cont" "t-c3"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 reconcileHarnessContinuityOnRestart failed"; return 1
  let reconciledRec ← match recOut with
    | .requiresReconciliation r reason =>
      if reason != "prompt_claim_uncertain" || r.promptClaimPhase != .uncertain || !r.reconcileRequired ||
         r.sessionId != "thread-codex-1" ||
         r.toolJournal != #[{ callId := "call-a", toolName := "bash", phase := .crashTombstone, outputHash := "" }] then
        IO.eprintln s!"[orb-core-test] FAIL: SM-17 crash reconciliation state mismatch: reason={reason} rec={repr r}"
        return 1
      pure r
    | .cleanReady r =>
      IO.eprintln s!"[orb-core-test] FAIL: SM-17 expected requiresReconciliation across crash, got cleanReady: {repr r}"
      return 1
  let _ := reconciledRec
  -- While `reconcile_required == true`, fresh prompt claim or session rebind MUST fail closed with `native_continuity_required`
  if (← claimHarnessPrompt store.missionsDb "m-codex-cont" 1 "claim-after-crash" "t-c4").isOk ||
     (← bindHarnessContinuitySession store.missionsDb "m-codex-cont" .codex 2 "thread-different" "t-c4").isOk ||
     (← resolveContinuityReconciliation store.missionsDb "m-codex-cont" 1 true "thread-DRIFTED" "t-c4").isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-17 unreconciled continuity allowed fresh claim, rebind, or sessionId drift"
    return 1
  let .ok resolvedRec ← resolveContinuityReconciliation store.missionsDb "m-codex-cont" 1 true "thread-codex-1" "t-c5"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 resolveContinuityReconciliation failed"; return 1
  -- Duplicate replay of already-delivered `claim-1` is rejected, while new `claim-2` now succeeds
  if resolvedRec.reconcileRequired || resolvedRec.promptClaimPhase != .delivered ||
     (← claimHarnessPrompt store.missionsDb "m-codex-cont" 1 "claim-1" "t-c6").isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-17 delivered prompt claim was not idempotent after reconciliation"
    return 1
  let .ok _ ← claimHarnessPrompt store.missionsDb "m-codex-cont" 1 "claim-2" "t-c7"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 next prompt claim after reconciliation failed"; return 1
  let .ok _ ← confirmHarnessPromptDelivered store.missionsDb "m-codex-cont" 1 "claim-2" "" "t-c8"
    | do IO.eprintln "[orb-core-test] FAIL: SM-17 confirmHarnessPromptDelivered failed"; return 1

  -- 5. SM-18: Ask sidecar post-ack `operator_notes` midturn flush + startup `ask-sandbox-*` GC
  let sbxRoot : System.FilePath := System.FilePath.mk s!"{tmpRoot}/ask-tmp-root"
  IO.FS.createDirAll sbxRoot
  let orphanDir1 := sbxRoot / "ask-sandbox-orphan-01"
  let orphanDir2 := sbxRoot / "ask-sandbox-orphan-02"
  let activeDir := sbxRoot / "ask-sandbox-active-99"
  let unrelatedDir := sbxRoot / "keep-other-scratch"
  let protectedOutside := System.FilePath.mk s!"{tmpRoot}/protected-outside-dir"
  IO.FS.createDirAll (orphanDir1 / "nested")
  IO.FS.writeFile (orphanDir1 / "nested" / "scratch.txt") "orphan1"
  IO.FS.createDirAll orphanDir2
  IO.FS.createDirAll activeDir
  IO.FS.writeFile (activeDir / "live.txt") "keep-active"
  IO.FS.createDirAll unrelatedDir
  IO.FS.createDirAll protectedOutside
  IO.FS.writeFile (protectedOutside / "must-survive.txt") "precious"
  -- Create a symlink `ask-sandbox-symlink-03 -> protectedOutside` to prove GC uses `lstat` and unlinks only the symlink
  let symPath := sbxRoot / "ask-sandbox-symlink-03"
  let symOut ← IO.Process.output { cmd := "ln", args := #["-s", protectedOutside.toString, symPath.toString] }
  if symOut.exitCode != 0 then
    IO.eprintln "[orb-core-test] FAIL: SM-18 ln -s setup failed"
    return 1

  let .ok () ← ensureAskMidturnSchema store.askDb
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 ensureAskMidturnSchema failed"; return 1
  let .ok askIdxRows ← execParamQuery store.askDb
    "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_operator_notes_pending';" #[]
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 sqlite_master idx_operator_notes_pending query failed"; return 1
  if askIdxRows.size != 2 || askIdxRows[1]! != #["idx_operator_notes_pending"] then
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 idx_operator_notes_pending missing in sqlite_master: {repr askIdxRows}"
    return 1
  let .ok n1 ← enqueueOperatorNote store.askDb "uuid-note-001" "m-midturn" "First operator steer" 10 "2026-11-07T01:00:00Z"
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 enqueueOperatorNote 1 failed"; return 1
  let .ok n2 ← enqueueOperatorNote store.askDb "uuid-note-002" "m-midturn" "Second operator steer" 20 "2026-11-07T01:00:01Z"
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 enqueueOperatorNote 2 failed"; return 1
  -- Duplicate enqueue of `uuid-note-001` preserves original UUID & seq without duplicating
  let .ok n1Dup ← enqueueOperatorNote store.askDb "uuid-note-001" "m-midturn" "Mutated text" 999 "2026-11-07T01:05:00Z"
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 duplicate enqueueOperatorNote failed"; return 1
  if n1Dup != n1 || n2.createdAtSeq != 20 then
    IO.eprintln "[orb-core-test] FAIL: SM-18 idempotent enqueueOperatorNote mutated original note"
    return 1

  let .ok (bootPendingCount, reapedNames) ← bootstrapAskSidecarOnStartup store.askDb sbxRoot #["active-99"]
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 bootstrapAskSidecarOnStartup failed"; return 1
  let orphan1St ← OrbBin.PosixExt.statPath orphanDir1.toString
  let orphan2St ← OrbBin.PosixExt.statPath orphanDir2.toString
  let symSt ← OrbBin.PosixExt.statPath symPath.toString
  let activeSt ← OrbBin.PosixExt.statPath (activeDir / "live.txt").toString
  let unrelatedSt ← OrbBin.PosixExt.statPath unrelatedDir.toString
  let preciousSt ← OrbBin.PosixExt.statPath (protectedOutside / "must-survive.txt").toString
  if bootPendingCount != 2 ||
     reapedNames != #["ask-sandbox-orphan-01", "ask-sandbox-orphan-02", "ask-sandbox-symlink-03"] ||
     orphan1St.exists_ || orphan2St.exists_ || symSt.exists_ ||
     !activeSt.exists_ || !unrelatedSt.exists_ || !preciousSt.exists_ then
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 startup bootstrap / sandbox GC invariant violated: pending={bootPendingCount} reaped={repr reapedNames}"
    return 1

  -- Midturn flush fencing: MUST reject while `toolDepth > 0`, and on transient RPC injection failure on note 2:
  -- note 1 commits `flushed_at`, while note 2 keeps `flushed_at == none`, original `noteId == "uuid-note-002"`,
  -- original `createdAtSeq == 20`, `deliveryTries == 1`, and `steerPending == 1` on `hMid`!
  let .ok hMid ← mkHarnessSessionHandle "m-midturn" .claudeCode 1 | return 1
  let .ok _ ← applySessionOp hMid .confirmReady 1 | return 1
  let .ok _ ← applySessionOp hMid .beginTurn 1 | return 1
  let .ok _ ← stepStandardHarnessLine hMid 1 "{\"type\":\"tool_call\",\"id\":\"c-mid-1\",\"name\":\"bash\"}" | return 1
  -- Flush while `toolDepth == 1` MUST fail closed before calling `injectFn`
  let calledWhileToolBusy ← IO.mkRef false
  let busyFlush ← flushPendingOperatorNotesBetweenTools store.askDb hMid 1 "2026-11-07T01:01:00Z" (fun _ => do
    calledWhileToolBusy.set true
    return .ok { receiptId := "should-not-run" })
  if busyFlush.isOk || (← calledWhileToolBusy.get) then
    IO.eprintln "[orb-core-test] FAIL: SM-18 midturn flush admitted while toolDepth > 0"
    return 1
  -- Complete tool call (`toolDepth -> 0`), then inject note 1 ok and fail note 2 transiently
  let .ok _ ← stepStandardHarnessLine hMid 1 "{\"type\":\"tool_result\",\"tool_use_id\":\"c-mid-1\",\"output\":\"done\"}" | return 1
  let injectedLogRef ← IO.mkRef (#[] : Array String)
  let failFlush ← flushPendingOperatorNotesBetweenTools store.askDb hMid 1 "2026-11-07T01:02:00Z" (fun note => do
    injectedLogRef.modify (·.push note.noteId)
    if note.noteId == "uuid-note-002" then
      return .error "rpc_stdin_would_block"
    return .ok { receiptId := s!"ack-{note.noteId}" })
  match failFlush with
  | .ok partialSum =>
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 failed inject returned .ok success: {repr partialSum}"
    return 1
  | .error errMsg =>
    if errMsg != "rpc_stdin_would_block" then
      IO.eprintln s!"[orb-core-test] FAIL: SM-18 failed inject surfaced unexpected error: {errMsg}"
      return 1
  let midInnerAfterFail ← inspectSessionInner hMid
  let .ok remAfterFail ← listPendingOperatorNotes store.askDb "m-midturn" | return 1
  let .ok allAfterFail ← listAllOperatorNotes store.askDb "m-midturn" | return 1
  let note1AfterFail := allAfterFail.find? (fun n => n.noteId == "uuid-note-001")
  if note1AfterFail != some { n1 with deliveryTries := 1, flushedAt? := some "2026-11-07T01:02:00Z" } ||
     midInnerAfterFail.slice.steerPending != 1 ||
     remAfterFail.size != 1 ||
     remAfterFail[0]!.noteId != "uuid-note-002" ||
     remAfterFail[0]!.createdAtSeq != 20 ||
     remAfterFail[0]!.createdAtIso != n2.createdAtIso ||
     remAfterFail[0]!.deliveryTries != 1 ||
     remAfterFail[0]!.flushedAt?.isSome then
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 transient midturn failure dropped or mutated note identity/order: rem={repr remAfterFail}"
    return 1

  -- Empty delivery receipt MUST NOT mark `flushed_at` before a real receipt exists
  let emptyReceiptFlush ← flushPendingOperatorNotesBetweenTools store.askDb hMid 1 "2026-11-07T01:02:15Z" (fun note => do
    if note.noteId == "uuid-note-002" then
      return .ok { receiptId := "   " }
    return .ok { receiptId := s!"ack-{note.noteId}" })
  match emptyReceiptFlush with
  | .ok bogus =>
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 empty delivery receipt was treated as success: {repr bogus}"
    return 1
  | .error errMsg =>
    if errMsg != "missing_delivery_receipt:uuid-note-002" then
      IO.eprintln s!"[orb-core-test] FAIL: SM-18 empty receipt error mismatch: {errMsg}"
      return 1
  let .ok remAfterEmpty ← listPendingOperatorNotes store.askDb "m-midturn" | return 1
  if remAfterEmpty.size != 1 || remAfterEmpty[0]!.noteId != "uuid-note-002" ||
     remAfterEmpty[0]!.createdAtSeq != 20 || remAfterEmpty[0]!.flushedAt?.isSome then
    IO.eprintln "[orb-core-test] FAIL: SM-18 empty delivery receipt marked flushed_at before receipt"
    return 1

  -- Enqueue a third note (`seq = 30`) and retry flush when RPC succeeds: `uuid-note-002` MUST flush BEFORE `uuid-note-003`,
  -- and `steerPending` MUST clear (`0`) via `flushSteerBetweenTools` (`opCode = 5`)!
  let .ok _ ← enqueueOperatorNote store.askDb "uuid-note-003" "m-midturn" "Third operator steer" 30 "2026-11-07T01:02:30Z"
    | return 1
  let retryOrderRef ← IO.mkRef (#[] : Array String)
  let .ok fullFlush ← flushPendingOperatorNotesBetweenTools store.askDb hMid 1 "2026-11-07T01:03:00Z" (fun note => do
    retryOrderRef.modify (·.push note.noteId)
    return .ok { receiptId := s!"ack-{note.noteId}" })
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 retry midturn flush failed"; return 1
  let retryOrder ← retryOrderRef.get
  let midInnerAfterOk ← inspectSessionInner hMid
  let .ok remAfterOk ← listPendingOperatorNotes store.askDb "m-midturn" | return 1
  let .ok allNotes ← listAllOperatorNotes store.askDb "m-midturn" | return 1
  if retryOrder != #["uuid-note-002", "uuid-note-003"] ||
     fullFlush.flushedNoteIds != #["uuid-note-002", "uuid-note-003"] ||
     fullFlush.remainingCount != 0 ||
     fullFlush.failedReason?.isSome ||
     midInnerAfterOk.slice.steerPending != 0 ||
     !remAfterOk.isEmpty ||
     allNotes.map (·.noteId) != #["uuid-note-001", "uuid-note-002", "uuid-note-003"] ||
     allNotes.any (fun n => n.flushedAt?.isNone) then
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 retry FIFO order or post-ack flush settlement failed: order={repr retryOrder} all={repr allNotes}"
    return 1

  -- Lost CAS after a successful inject (`flushed_at` committed concurrently inside `injectFn` before post-inject CAS)
  -- MUST NOT report the note as flushed by this caller, and MUST leave the winner's `flushed_at` timestamp untouched.
  let .ok lostNote ← enqueueOperatorNote store.askDb "uuid-note-lost-cas" "m-midturn-lost" "Lost CAS steer" 40 "2026-11-07T01:04:00Z"
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 lost-CAS note enqueue failed"; return 1
  let .ok hLost ← mkHarnessSessionHandle "m-midturn-lost" .claudeCode 1 | return 1
  let .ok _ ← applySessionOp hLost .confirmReady 1 | return 1
  let .ok _ ← applySessionOp hLost .beginTurn 1 | return 1
  let .ok _ ← stepStandardHarnessLine hLost 1 "{\"type\":\"tool_call\",\"id\":\"c-lost-1\",\"name\":\"bash\"}" | return 1
  let .ok _ ← stepStandardHarnessLine hLost 1 "{\"type\":\"tool_result\",\"tool_use_id\":\"c-lost-1\",\"output\":\"done\"}" | return 1
  let preInjectPendingRef ← IO.mkRef false
  let lostFlush ← flushPendingOperatorNotesBetweenTools store.askDb hLost 1 "2026-11-07T01:05:00Z" (fun note => do
    -- Also verify `flushed_at` is STILL NULL inside `injectFn` BEFORE receipt is returned!
    let .ok duringInject ← listPendingOperatorNotes store.askDb "m-midturn-lost"
      | return .error "pending_query_during_inject_failed"
    if duringInject.any (fun n => n.noteId == note.noteId && n.flushedAt?.isNone) then
      preInjectPendingRef.set true
    -- Simulate concurrent caller winning the CAS right before our `injectFn` returns its receipt
    let raceWin ← withImmediateTx store.askDb do
      execParamQueryUnlocked store.askDb
        "UPDATE operator_notes SET flushed_at=?2, delivery_tries=delivery_tries+1 WHERE note_id=?1 AND (flushed_at IS NULL OR flushed_at = '');"
        #[note.noteId, "2026-11-07T01:04:30Z"]
    if let .error e := raceWin then
      return .error s!"race_winner_failed:{e}"
    return .ok { receiptId := s!"ack-{note.noteId}" })
  let wasPendingBeforeReceipt ← preInjectPendingRef.get
  if !wasPendingBeforeReceipt then
    IO.eprintln "[orb-core-test] FAIL: SM-18 flushed_at was set before injectFn returned receipt"
    return 1
  match lostFlush with
  | .error e =>
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 lost note CAS returned error: {e}"
    return 1
  | .ok summary =>
    if summary.flushedNoteIds.contains "uuid-note-lost-cas" || summary.remainingCount != 0 then
      IO.eprintln s!"[orb-core-test] FAIL: SM-18 lost note CAS reported note flushed by this caller: {repr summary}"
      return 1
  let .ok allLost ← listAllOperatorNotes store.askDb "m-midturn-lost" | return 1
  if allLost.size != 1 || allLost[0]!.noteId != lostNote.noteId ||
     allLost[0]!.createdAtSeq != 40 || allLost[0]!.deliveryTries != 1 ||
     allLost[0]!.flushedAt? != some "2026-11-07T01:04:30Z" then
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 lost note CAS rewrote flushed_at or tries: {repr allLost}"
    return 1

  -- Fail-closed error propagation in `bootstrapAskSidecarOnStartup`:
  -- Case 1: unopen/null SQLite handle (`handle = 0`) MUST propagate `.error` rather than masking as `.ok (0, _)`.
  let bogusMu ← Std.Mutex.new ()
  let bogusClosed ← IO.mkRef false
  let bogusDb : SqliteDb := { handle := 0, path := s!"{tmpRoot}/null-ask.db", mu := bogusMu, closedRef := bogusClosed }
  if (← bootstrapAskSidecarOnStartup bogusDb sbxRoot).isOk then
    IO.eprintln "[orb-core-test] FAIL: SM-18 bootstrapAskSidecarOnStartup masked null-handle SQLite error"
    return 1
  -- Case 2: `ensureAskMidturnSchema` succeeds (`CREATE TABLE IF NOT EXISTS` + `CREATE INDEX IF NOT EXISTS` on `main`),
  -- while a `TEMP VIEW operator_notes` without `flushed_at` causes `SELECT COUNT(*) FROM operator_notes WHERE flushed_at IS NULL ...`
  -- inside `bootstrapAskSidecarOnStartup` to fail in SQLite, proving the query error propagates fail-closed.
  let badAskPath := s!"{tmpRoot}/bad-query-ask.db"
  let .ok badAskDb ← openSqliteDb badAskPath
    "CREATE TABLE operator_notes (note_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, flushed_at TEXT, created_at_seq INTEGER); CREATE TEMP VIEW operator_notes AS SELECT 1 AS broken_col;"
    | do IO.eprintln "[orb-core-test] FAIL: SM-18 openSqliteDb bad-query-ask.db failed"; return 1
  let badBootRes ← bootstrapAskSidecarOnStartup badAskDb sbxRoot
  sqliteCloseRaw badAskDb.handle
  if badBootRes.isOk then
    IO.eprintln s!"[orb-core-test] FAIL: SM-18 bootstrapAskSidecarOnStartup masked COUNT(*) SQLite query error: {repr badBootRes}"
    return 1

  -- 6. Round-4 regressions (`SM-15`..`SM-18`):
  -- 6a. Eager `openCoreStore` DDL initialization (`operator_notes`, `idx_operator_notes_pending`, `harness_continuity`,
  --     `idx_harness_continuity_reconcile`) WITHOUT calling `ensureAskMidturnSchema` or `ensureHarnessContinuitySchema`
  --     first, plus live `runCoreServer` startup wiring (`bootstrapAskSidecarOnStartup` + `ask-sandbox-*` GC).
  let eagerRoot := s!"{tmpRoot}/eager-r4c-store"
  let .ok eagerStore ← openCoreStore eagerRoot
    | do IO.eprintln "[orb-core-test] FAIL: R4-C openCoreStore eager-r4c-store failed"; return 1
  let .ok eagerContTables ← execParamQuery eagerStore.missionsDb
    "SELECT name FROM sqlite_master WHERE type IN ('table','index') AND name IN ('harness_continuity','idx_harness_continuity_reconcile') ORDER BY name ASC;" #[]
    | do closeCoreStore eagerStore; IO.eprintln "[orb-core-test] FAIL: R4-C sqlite_master eager missions.db query failed"; return 1
  let .ok eagerAskTables ← execParamQuery eagerStore.askDb
    "SELECT name FROM sqlite_master WHERE type IN ('table','index') AND name IN ('operator_notes','idx_operator_notes_pending') ORDER BY name ASC;" #[]
    | do closeCoreStore eagerStore; IO.eprintln "[orb-core-test] FAIL: R4-C sqlite_master eager ask.db query failed"; return 1
  closeCoreStore eagerStore
  if eagerContTables.size != 3 ||
     eagerContTables[1]! != #["harness_continuity"] ||
     eagerContTables[2]! != #["idx_harness_continuity_reconcile"] ||
     eagerAskTables.size != 3 ||
     eagerAskTables[1]! != #["idx_operator_notes_pending"] ||
     eagerAskTables[2]! != #["operator_notes"] then
    IO.eprintln s!"[orb-core-test] FAIL: R4-C openCoreStore did not eagerly materialize R4-C DDL: cont={repr eagerContTables} ask={repr eagerAskTables}"
    return 1

  let srvWorkDir := s!"{tmpRoot}/live-srv-work"
  let srvAskTmp := System.FilePath.mk s!"{tmpRoot}/live-srv-ask-tmp"
  let srvOrphan := srvAskTmp / "ask-sandbox-srv-orphan-77"
  let srvKeep := srvAskTmp / "unrelated-srv-scratch"
  IO.FS.createDirAll (srvOrphan / "sub")
  IO.FS.writeFile (srvOrphan / "sub" / "leak.txt") "orphan-bytes"
  IO.FS.createDirAll srvKeep
  let srvExitCode ← runCoreServer {
    host := "127.0.0.1"
    port := 0
    workingDir := srvWorkDir
    devMode := true
    askSandboxTmpRoot := srvAskTmp.toString
  } (some 0)
  let srvOrphanAfter ← OrbBin.PosixExt.statPath srvOrphan.toString
  let srvKeepAfter ← OrbBin.PosixExt.statPath srvKeep.toString
  if srvExitCode != 0 || srvOrphanAfter.exists_ || !srvKeepAfter.exists_ then
    IO.eprintln s!"[orb-core-test] FAIL: R4-C runCoreServer did not run bootstrapAskSidecarOnStartup / ask-sandbox-* GC: code={srvExitCode} orphan={srvOrphanAfter.exists_}"
    return 1

  -- 6b. Standalone raw `SqliteDb` idempotent schema guards on continuity & operator-note entry points
  --     (`openSqliteDb path ""` with zero pre-existing tables -> no `no such table` error).
  let .ok rawContDb1 ← openSqliteDb s!"{tmpRoot}/standalone-cont-1.db" ""
    | do IO.eprintln "[orb-core-test] FAIL: openSqliteDb standalone-cont-1.db failed"; return 1
  let rawLoadRes ← loadHarnessContinuity? rawContDb1 "m-raw-1"
  let rawRecRes ← reconcileHarnessContinuityOnRestart rawContDb1 "m-raw-1" "t-raw-0"
  sqliteCloseRaw rawContDb1.handle
  let rawContOk :=
    match rawLoadRes, rawRecRes with
    | .ok none, .ok none => true
    | _, _ => false
  if !rawContOk then
    IO.eprintln s!"[orb-core-test] FAIL: standalone load/reconcile failed on bare SqliteDb: load={repr rawLoadRes} rec={repr rawRecRes}"
    return 1

  let .ok rawContDb2 ← openSqliteDb s!"{tmpRoot}/standalone-cont-2.db" ""
    | do IO.eprintln "[orb-core-test] FAIL: openSqliteDb standalone-cont-2.db failed"; return 1
  let rawBindRes ← bindHarnessContinuitySession rawContDb2 "m-raw-2" .grok 1 "grok-sess-1" "t-raw-1"
  sqliteCloseRaw rawContDb2.handle
  if !rawBindRes.isOk then
    IO.eprintln s!"[orb-core-test] FAIL: standalone bindHarnessContinuitySession failed on bare SqliteDb: {repr rawBindRes}"
    return 1

  let .ok rawAskDb1 ← openSqliteDb s!"{tmpRoot}/standalone-ask-1.db" ""
    | do IO.eprintln "[orb-core-test] FAIL: openSqliteDb standalone-ask-1.db failed"; return 1
  let rawPendEmpty ← listPendingOperatorNotes rawAskDb1 "m-raw-ask"
  let rawAllEmpty ← listAllOperatorNotes rawAskDb1 "m-raw-ask"
  let .ok hRawAsk ← mkHarnessSessionHandle "m-raw-ask" .claudeCode 1 | do sqliteCloseRaw rawAskDb1.handle; return 1
  let .ok _ ← applySessionOp hRawAsk .confirmReady 1 | do sqliteCloseRaw rawAskDb1.handle; return 1
  let .ok _ ← applySessionOp hRawAsk .beginTurn 1 | do sqliteCloseRaw rawAskDb1.handle; return 1
  let rawFlushEmpty ← flushPendingOperatorNotesBetweenTools rawAskDb1 hRawAsk 1 "2026-11-07T02:00:00Z"
    (fun _ => pure (.ok { receiptId := "unused" }))
  sqliteCloseRaw rawAskDb1.handle
  let rawAskOk :=
    match rawPendEmpty, rawAllEmpty, rawFlushEmpty with
    | .ok ps, .ok as, .ok fs => ps.isEmpty && as.isEmpty && fs.flushedNoteIds.isEmpty && fs.remainingCount == 0
    | _, _, _ => false
  if !rawAskOk then
    IO.eprintln s!"[orb-core-test] FAIL: standalone list/flush failed on bare SqliteDb: pend={repr rawPendEmpty} flush={repr rawFlushEmpty}"
    return 1

  let .ok rawAskDb2 ← openSqliteDb s!"{tmpRoot}/standalone-ask-2.db" ""
    | do IO.eprintln "[orb-core-test] FAIL: openSqliteDb standalone-ask-2.db failed"; return 1
  let rawEnqRes ← enqueueOperatorNote rawAskDb2 "raw-note-1" "m-raw-ask-2" "Standalone note" 1 "2026-11-07T02:01:00Z"
  sqliteCloseRaw rawAskDb2.handle
  if !rawEnqRes.isOk then
    IO.eprintln s!"[orb-core-test] FAIL: standalone enqueueOperatorNote failed on bare SqliteDb: {repr rawEnqRes}"
    return 1

  -- 6c. `stepStandardHarnessLine`: session-ID extraction, binding, foreign-session fencing (`sessionMatches == 0`),
  --     and Vibe ACP JSON-RPC (`session/new` + `session/update`) dispatch.
  let .ok hCodexFence ← mkHarnessSessionHandle "m-codex-fence" .codex 1
    | do IO.eprintln "[orb-core-test] FAIL: mkHarnessSessionHandle m-codex-fence failed"; return 1
  let .ok _ ← applySessionOp hCodexFence .confirmReady 1 | return 1
  let .ok _ ← applySessionOp hCodexFence .beginTurn 1 | return 1
  -- First line with `thread_id` binds `sessionId` / `expectedSessionId` and enters tool call (`toolDepth == 1`)
  let .ok (stCodexBound, _, codexEvs1) ← stepStandardHarnessLine hCodexFence 1
    "{\"type\":\"tool_call\",\"thread_id\":\"thr-bound-1\",\"id\":\"tc-cx-1\",\"name\":\"bash\"}"
    | do IO.eprintln "[orb-core-test] FAIL: stepStandardHarnessLine codex bind failed"; return 1
  if stCodexBound.sessionId != "thr-bound-1" || stCodexBound.openCode.expectedSessionId != "thr-bound-1" ||
     stCodexBound.slice.toolDepth != 1 || codexEvs1 != #[.ToolCall "m-codex-fence" "tc-cx-1" "bash"] then
    IO.eprintln s!"[orb-core-test] FAIL: stepStandardHarnessLine did not bind thread_id or increment toolDepth: {repr stCodexBound}"
    return 1
  -- Foreign `thread_id` (`thr-foreign-999`) MUST be fenced out (`sessionMatches == 0`):
  -- MUST NOT mutate `toolDepth`, `sawExplicitError`, `sessionId`, or emit events!
  let .ok (stCodexForeignTool, _, foreignToolEvs) ← stepStandardHarnessLine hCodexFence 1
    "{\"type\":\"tool_call\",\"thread_id\":\"thr-foreign-999\",\"id\":\"tc-spoof\",\"name\":\"rm\"}"
    | return 1
  let .ok (stCodexForeignErr, _, foreignErrEvs) ← stepStandardHarnessLine hCodexFence 1
    "{\"type\":\"result\",\"session_id\":\"thr-foreign-999\",\"is_error\":true,\"error\":\"spoofed-err\"}"
    | return 1
  if stCodexForeignTool.slice.toolDepth != 1 || !foreignToolEvs.isEmpty ||
     stCodexForeignErr.openCode.sawExplicitError || !foreignErrEvs.isEmpty ||
     stCodexForeignErr.sessionId != "thr-bound-1" then
    IO.eprintln s!"[orb-core-test] FAIL: stepStandardHarnessLine allowed foreign session line to mutate session state: {repr stCodexForeignErr}"
    return 1
  -- Matching `thread_id` completes `tc-cx-1` (`toolDepth -> 0`)
  let .ok (stCodexDoneTool, _, doneToolEvs) ← stepStandardHarnessLine hCodexFence 1
    "{\"type\":\"tool_result\",\"thread_id\":\"thr-bound-1\",\"tool_use_id\":\"tc-cx-1\",\"output\":\"clean\"}"
    | return 1
  if stCodexDoneTool.slice.toolDepth != 0 || doneToolEvs != #[.ToolResult "m-codex-fence" "tc-cx-1" "bash" "clean"] then
    IO.eprintln s!"[orb-core-test] FAIL: stepStandardHarnessLine rejected matching thread_id tool_result: {repr stCodexDoneTool}"
    return 1

  -- Vibe ACP JSON-RPC notifications (`method = "session/update"`, both flat and nested `params.update.content`)
  let .ok hVibe ← mkHarnessSessionHandle "m-vibe-acp" .vibe 1 | return 1
  let .ok _ ← applySessionOp hVibe .confirmReady 1 | return 1
  let .ok _ ← applySessionOp hVibe .beginTurn 1 | return 1
  let .ok (stVibe1, _, vibeEvs1) ← stepStandardHarnessLine hVibe 1
    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"vibe-native-1\",\"update\":{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"vibe-plan\"}}}}"
    | do IO.eprintln "[orb-core-test] FAIL: stepStandardHarnessLine Vibe thought failed"; return 1
  let .ok (stVibe2, _, vibeEvs2) ← stepStandardHarnessLine hVibe 1
    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"sessionId\":\"vibe-native-1\",\"sessionUpdate\":\"agent_message_chunk\",\"text\":\"vibe-answer\"}"
    | do IO.eprintln "[orb-core-test] FAIL: stepStandardHarnessLine Vibe message failed"; return 1
  let .ok (stVibeForeign, _, vibeForeignEvs) ← stepStandardHarnessLine hVibe 1
    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"sessionId\":\"vibe-foreign-2\",\"sessionUpdate\":\"agent_message_chunk\",\"text\":\"SPOOF\"}"
    | do IO.eprintln "[orb-core-test] FAIL: stepStandardHarnessLine Vibe foreign failed"; return 1
  if stVibe1.sessionId != "vibe-native-1" ||
     vibeEvs1 != #[.Thinking "m-vibe-acp" "vibe-plan" false] ||
     !stVibe2.parser.sawUserText ||
     vibeEvs2 != #[.TextDelta "m-vibe-acp" "vibe-answer"] ||
     !vibeForeignEvs.isEmpty ||
     stVibeForeign.sessionId != "vibe-native-1" then
    IO.eprintln s!"[orb-core-test] FAIL: Vibe ACP dispatch or session fencing failed in stepStandardHarnessLine: ev1={repr vibeEvs1} ev2={repr vibeEvs2} foreign={repr vibeForeignEvs}"
    return 1

  -- 6d. `stepOpenCodeDualChannel` `.sseSessionIdle`: `expectedSessionId` binding MUST be gated on
  --     `checkNormalizerAdmitted` so a duplicate `.sseSessionIdle "foreign_sid"` (`isDup == 1`) after an
  --     unattributed `.sseSessionIdle ""` NEVER poisons `expectedSessionId` or blocks legitimate CLI lines!
  let .ok hDupIdle ← mkHarnessSessionHandle "m-oc-dupidle-bind" .openCode 1 | return 1
  let .ok _ ← applySessionOp hDupIdle .confirmReady 1 | return 1
  let .ok _ ← applySessionOp hDupIdle .beginTurn 1 | return 1
  -- First, unattributed `.sseSessionIdle ""` sets `sawSseIdle := true` while `expectedSessionId` stays `""`.
  let .ok (afterUnattrIdle, _, _) ← stepOpenCodeHandleInput hDupIdle 1
    (.sseSessionIdle "") (requireCliExitForTurnDone := true) | return 1
  -- Next, duplicate `.sseSessionIdle "ses_poison_foreign"` AND duplicate raw SSE `session.idle` chunk arrive
  -- (`isDup == 1` -> rejected by normalizer!). Neither may poison `expectedSessionId`!
  let .ok (afterDupForeignIdle, _, _) ← stepOpenCodeHandleInput hDupIdle 1
    (.sseSessionIdle "ses_poison_foreign") (requireCliExitForTurnDone := true) | return 1
  let .ok (afterDupForeignSseChunk, _, _) ← stepOpenCodeHandleInput hDupIdle 1
    (.sseChunk "" "data: {\"type\":\"session.idle\",\"properties\":{\"sessionID\":\"ses_poison_chunk\"}}\n")
    (requireCliExitForTurnDone := true) | return 1
  if !afterUnattrIdle.openCode.sawSseIdle || !afterUnattrIdle.openCode.expectedSessionId.isEmpty ||
     !afterDupForeignIdle.openCode.expectedSessionId.isEmpty || !afterDupForeignIdle.sessionId.isEmpty ||
     !afterDupForeignSseChunk.openCode.expectedSessionId.isEmpty || !afterDupForeignSseChunk.sessionId.isEmpty then
    IO.eprintln s!"[orb-core-test] FAIL: rejected duplicate .sseSessionIdle / SSE idle chunk poisoned expectedSessionId: {repr afterDupForeignSseChunk.openCode}"
    return 1
  -- Now legitimate CLI output with `"sessionID":"ses_legit_1"` arrives and MUST bind `"ses_legit_1"` and emit its event!
  let .ok (afterLegitCli, _, legitCliEvs) ← stepOpenCodeHandleInput hDupIdle 1
    (.cliJsonLine "{\"type\":\"text\",\"sessionID\":\"ses_legit_1\",\"part\":{\"type\":\"text\",\"text\":\"Legit CLI output\"}}")
    (requireCliExitForTurnDone := true) | return 1
  if afterLegitCli.openCode.expectedSessionId != "ses_legit_1" ||
     afterLegitCli.sessionId != "ses_legit_1" ||
     legitCliEvs != #[.TextDelta "m-oc-dupidle-bind" "Legit CLI output"] then
    IO.eprintln s!"[orb-core-test] FAIL: legitimate CLI line was blocked after duplicate sseSessionIdle: {repr afterLegitCli.openCode} evs={repr legitCliEvs}"
    return 1
  return 0

end OrbCore.SelfTest
