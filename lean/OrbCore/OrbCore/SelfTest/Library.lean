/-
  OrbCore.SelfTest.Library: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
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

set_option maxHeartbeats 400000 in
def runLibraryGitAndSkillParityTests (workRoot : String) : IO UInt32 := do
  let dataRoot := s!"{workRoot}/.sandboxed-sh"
  let bareRepo := s!"{workRoot}/remote-library.git"
  let seedRepo := s!"{workRoot}/seed-library"
  let peerRepo := s!"{workRoot}/peer-library"
  discard <| (IO.FS.removeDirAll workRoot).toBaseIO
  IO.FS.createDirAll (System.FilePath.mk s!"{dataRoot}/missions")
  IO.FS.createDirAll (System.FilePath.mk bareRepo)
  IO.FS.createDirAll (System.FilePath.mk s!"{seedRepo}/skill/orb-basics/references")
  IO.FS.createDirAll (System.FilePath.mk s!"{seedRepo}/skill/orb-basics/tools")
  IO.FS.createDirAll (System.FilePath.mk s!"{seedRepo}/skill/proton-mail")

  let shRun (cmd : String) (timeoutMs : Nat := 30000) : IO Nat := do
    let env ← OrbBin.PosixExt.environList
    let sp ← OrbBin.PosixExt.spawnPgrp "/bin/sh" #["-c", cmd] env false true false
    OrbBin.PosixExt.waitPgrpBounded sp.pid timeoutMs

  -- A TERM-resistant descendant keeps its output open and must die on group KILL.
  let ready := s!"{workRoot}/timeout-ready"
  let timeoutProbeStart ← IO.monoMsNow
  let probe ← OrbBin.PosixExt.spawnPgrp "/bin/sh"
    #["-c", s!"(trap '' TERM; echo ready > '{ready}'; exec sleep 60) & wait"]
    (← OrbBin.PosixExt.environList) false true true
  let timeoutProbeRc ← OrbBin.PosixExt.waitPgrpBounded probe.pid 1000
  let eof ← try
      match ← OrbBin.PosixExt.readSocketTimed { raw := probe.stdoutFd.toUInt32 } 1 500 with
      | .eof => pure true
      | _ => pure false
    finally OrbBin.PosixExt.closeFdRaw probe.stdoutFd
  let timeoutProbeElapsedMs := (← IO.monoMsNow) - timeoutProbeStart
  if timeoutProbeRc != 124 || !eof || !(← (System.FilePath.mk ready).pathExists) || timeoutProbeElapsedMs > 3000 then
    IO.eprintln s!"[orb-core-test] FAIL (library-parity): bounded git helper regression failed: rc={timeoutProbeRc} elapsed_ms={timeoutProbeElapsedMs}"
    return 1

  -- Use a Git command that would succeed if the failed cd were ignored.
  let missingCheckout := s!"{dataRoot}/library"
  let (failedCdRc, failedCdOutput) ← runGitCapture #["--version"] (some missingCheckout)
  if failedCdRc == 0 || failedCdRc == 124 ||
      (failedCdOutput.splitOn missingCheckout).length < 2 ||
      (failedCdOutput.splitOn "git version").length != 1 then
    IO.eprintln s!"[orb-core-test] FAIL (library-parity): failed cd: rc={failedCdRc} output={failedCdOutput}"
    return 1

  IO.FS.writeFile (System.FilePath.mk s!"{seedRepo}/skill/orb-basics/SKILL.md")
    "---\nname: orb-basics\ndescription: \"Orient an Orb agent to its environment.\"\nmetadata:\n  sandboxed:\n    audience: [mission, local]\n    scope: global\n---\n\n# Orb Basics\n\nFollow Core contracts.\n"
  IO.FS.writeFile (System.FilePath.mk s!"{seedRepo}/skill/orb-basics/references/guide.md") "# Guide\nRead carefully.\n"
  let hugeMd := "# Huge\n" ++ String.ofList (List.replicate 270000 'a') ++ "\n"
  IO.FS.writeFile (System.FilePath.mk s!"{seedRepo}/skill/orb-basics/references/huge.md") hugeMd
  IO.FS.writeFile (System.FilePath.mk s!"{seedRepo}/skill/orb-basics/tools/helper.py") "#!/usr/bin/env python3\nprint('ok')\n"
  IO.FS.writeFile (System.FilePath.mk s!"{seedRepo}/skill/proton-mail/SKILL.md")
    "---\nname: proton-mail\ndescription: \"Coordinator mail helper.\"\nmetadata:\n  sandboxed:\n    audience: [coordinator]\n    scope: on-demand\n---\n\n# Proton Mail\n"

  let initRc ← shRun
    (s!"git init --bare '{bareRepo}' && " ++
     s!"cd '{seedRepo}' && git init -b main && " ++
     "git config user.name 'Seed' && git config user.email 'seed@example.com' && " ++
     s!"git add -A && git commit -m 'initial library' && git remote add origin '{bareRepo}' && git push -u origin main")
  if initRc != 0 then
    discard <| (IO.FS.removeDirAll workRoot).toBaseIO
    IO.eprintln s!"[orb-core-test] FAIL (library-parity): failed to seed bare git repo (rc={initRc})"
    return 1

  let store ← match ← openCoreStore dataRoot 0 "prod" with
    | .ok s => pure s
    | .error e =>
      discard <| (IO.FS.removeDirAll workRoot).toBaseIO
      IO.eprintln s!"[orb-core-test] FAIL (library-parity): openCoreStore failed: {e}"
      return 1

  let fail (msg : String) : IO UInt32 := do
    closeCoreStore store
    discard <| (IO.FS.removeDirAll workRoot).toBaseIO
    IO.eprintln s!"[orb-core-test] FAIL (library-parity): {msg}"
    return 1

  let jwtSec := "library-parity-jwt-secret-0123456789abcdef"
  let nowSec : UInt64 := 1794500000
  let cfg : CoreConfig := {
    host := "127.0.0.1"
    port := 13001
    workingDir := workRoot
    devMode := false
    dashboardPassword := "strong-prod-pass-1234"
    jwtSecret := jwtSec
  }
  let bootAdminId ← match ← bootstrapUsersAndBackfill store #[("admin", cfg.dashboardPassword)] (formatEpochIso8601Utc nowSec) with
    | .ok aid => pure aid
    | .error _ => pure ""
  let hsJwt := issueHs256Jwt jwtSec bootAdminId "admin" nowSec (nowSec + 86400) "admin"
  let managedRef ← IO.mkRef ({} : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (0 : UInt64)
  let appSt : CoreAppState := {
    cfg := cfg
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef
    proxyCooldownsRef := cooldownsRef
    seqRef := seqRef
    bootstrapAdminId := bootAdminId
  }

  let sendReq (method path tok body : String) : IO (Nat × String × String) := do
    let bBytes := body.toUTF8
    let authLine := if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n"
    let rawWire :=
      (s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authLine}" ++
       s!"Content-Type: application/json\r\nContent-Length: {bBytes.size}\r\n\r\n").toUTF8 ++ bBytes
    match parseRequest rawWire none with
    | .error _ => return (599, "", "parse_err")
    | .ok req =>
      match ← dispatchCoreRequest appSt req nowSec with
      | .error _ => return (101, "", "")
      | .ok resp => return (resp.status, resp.contentType, (String.fromUTF8? resp.body).getD "")

  -- 1. Unreachable initial clone fails closed (`502`, never `200 []`), loopback host boundary rejects evil URLs,
  --    existing non-git `library/` directory attaches remote cleanly BEFORE first `commit`, local no-op `push`,
  --    and switching to `bareRepo` via `force_reinitialize: true`
  let missingCloneRepo := s!"{workRoot}/nonexistent-remote.git"
  let (setMissingSt, _, setMissingBody) ← sendReq "PUT" "/api/settings/library-remote" hsJwt
    s!"\{\"library_remote\":{jsonEscape missingCloneRepo}}"
  let (failListSt, _, _) ← sendReq "GET" "/api/library/skill" hsJwt ""
  let (failStatSt, _, _) ← sendReq "GET" "/api/library/status" hsJwt ""
  let (clrRemSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt "{\"library_remote\":null}"
  let (evilAtSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt "{\"library_remote\":\"http://localhost@evil.com/repo.git\"}"
  let (evilSubSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt "{\"library_remote\":\"http://localhost.evil.com/repo.git\"}"
  let (evilIpSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt "{\"library_remote\":\"http://127.0.0.1.evil.com/repo.git\"}"
  if setMissingSt != 200 || (setMissingBody.splitOn "\"library_error\"").length < 2 ||
     failListSt != 502 || failStatSt != 502 || clrRemSt != 200 ||
     evilAtSt != 400 || evilSubSt != 400 || evilIpSt != 400 then
    return (← fail s!"fail-closed clone or loopback host-boundary check failed: setMissing=({setMissingSt},{setMissingBody}) failList={failListSt} failStat={failStatSt} evil=({evilAtSt},{evilSubSt},{evilIpSt})")

  let freshBareRepo := s!"{workRoot}/fresh-bare.git"
  IO.FS.createDirAll (System.FilePath.mk freshBareRepo)
  let freshRc ← shRun s!"git init --bare '{freshBareRepo}'"
  if freshRc != 0 then
    return (← fail s!"failed to init freshBareRepo (rc={freshRc})")
  let (putLocalSt, _, _) ← sendReq "PUT" "/api/library/skill/local-first" hsJwt
    "{\"content\":\"---\\nname: local-first\\ndescription: \\\"Local first\\\"\\n---\\n# Local\\n\"}"
  -- Attach `freshBareRepo` while `library/` already exists on disk WITHOUT `.git` (before first `commit`),
  -- then disconnect via `library_remote: null` and verify `origin` is actually removed without manual `git remote remove`!
  let (attachPreGitSt, _, attachPreGitBody) ← sendReq "PUT" "/api/settings/library-remote" hsJwt
    s!"\{\"library_remote\":{jsonEscape freshBareRepo}}"
  let (clrForNoopSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt "{\"library_remote\":null}"
  let (discStatSt, _, discStatBody) ← sendReq "GET" "/api/library/status" hsJwt ""
  let (cmtLocalSt, _, _) ← sendReq "POST" "/api/library/commit" hsJwt "{\"message\":\"skill: local-first\"}"
  let (pushNoRemSt, _, pushNoRemBody) ← sendReq "POST" "/api/library/push" hsJwt ""
  let (attachRemSt, _, attachRemBody) ← sendReq "PUT" "/api/settings/library-remote" hsJwt
    s!"\{\"library_remote\":{jsonEscape freshBareRepo}}"
  let (pushFreshSt, _, pushFreshBody) ← sendReq "POST" "/api/library/push" hsJwt ""
  if putLocalSt != 200 ||
     attachPreGitSt != 200 || (attachPreGitBody.splitOn "\"library_reinitialized\":true").length != 2 ||
     (attachPreGitBody.splitOn "\"library_error\"").length != 1 || clrForNoopSt != 200 ||
     discStatSt != 200 || (discStatBody.splitOn "\"remote\":null").length != 2 ||
     cmtLocalSt != 200 ||
     pushNoRemSt != 200 || (pushNoRemBody.splitOn "No remote configured").length != 2 ||
     attachRemSt != 200 || (attachRemBody.splitOn "\"library_reinitialized\":true").length != 2 ||
     (attachRemBody.splitOn "\"library_error\"").length != 1 ||
     pushFreshSt != 200 || (pushFreshBody.splitOn "Pushed successfully").length != 2 then
    return (← fail s!"local-first library -> attach remote -> push failed: put={putLocalSt} preGit=({attachPreGitSt},{attachPreGitBody}) disc=({discStatSt},{discStatBody}) cmt={cmtLocalSt} noRem=({pushNoRemSt},{pushNoRemBody}) attach=({attachRemSt},{attachRemBody}) pushFresh=({pushFreshSt},{pushFreshBody})")

  let (badRemSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt "{\"library_remote\":\"--upload-pack=/bin/false\"}"
  let (setRemSt, _, setRemBody) ← sendReq "PUT" "/api/settings/library-remote" hsJwt
    s!"\{\"library_remote\":{jsonEscape bareRepo},\"force_reinitialize\":true}"
  let (hlthSt, _, hlthBody) ← sendReq "GET" "/api/health" "" ""
  let (stCode, _, stBody) ← sendReq "GET" "/api/library/status" hsJwt ""
  if badRemSt != 400 || setRemSt != 200 ||
     (setRemBody.splitOn "\"library_reinitialized\":true").length != 2 ||
     hlthSt != 200 || (hlthBody.splitOn "\"library_remote\":null").length != 2 ||
     stCode != 200 || (stBody.splitOn bareRepo).length < 2 ||
     (stBody.splitOn "\"clean\":true").length != 2 then
    return (← fail s!"library-remote init/health/status mismatch: bad={badRemSt} set={setRemSt}:{setRemBody} hlth={hlthBody} st={stBody}")

  -- 2. Canonical `skill/` catalog listing (`?include=bundle`), single-skill bundle, oversized `.md` in `references`, raw text reference read, and `SKILL.md` delete guard
  let (listSt, _, listBody) ← sendReq "GET" "/api/library/skill" hsJwt ""
  let (bundleSt, _, bundleBody) ← sendReq "GET" "/api/library/skill?include=bundle" hsJwt ""
  let (oneSt, _, oneBody) ← sendReq "GET" "/api/library/skill/orb-basics" hsJwt ""
  let (refSt, refCtype, refBody) ← sendReq "GET" "/api/library/skill/orb-basics/files/references/guide.md" hsJwt ""
  let (hugeRefSt, _, hugeRefBody) ← sendReq "GET" "/api/library/skill/orb-basics/files/references/huge.md" hsJwt ""
  let (delMdSt, _, _) ← sendReq "DELETE" "/api/library/skill/orb-basics/files/SKILL.md" hsJwt ""
  let (delivSt, _, delivBody) ← sendReq "GET" "/api/library/skill-delivery" hsJwt ""
  -- Unreadable companion directory (`chmod 000`) MUST fail closed (`500`) on bundle reads instead of returning a truncated bundle
  let euid ← OrbBin.PosixExt.geteuid
  if euid != 0 then
    discard <| OrbBin.PosixExt.chmod s!"{dataRoot}/library/skill/orb-basics/references" 0o000
    let (unreadBundleSt, _, _) ← sendReq "GET" "/api/library/skill?include=bundle" hsJwt ""
    let (unreadOneSt, _, _) ← sendReq "GET" "/api/library/skill/orb-basics" hsJwt ""
    discard <| OrbBin.PosixExt.chmod s!"{dataRoot}/library/skill/orb-basics/references" 0o755
    if unreadBundleSt != 500 || unreadOneSt != 500 then
      return (← fail s!"unreadable companion directory did not fail closed: bundle={unreadBundleSt} one={unreadOneSt}")
  -- Companion directory nested deeper than 16 levels MUST also fail closed (`500`) instead of omitting deep companions
  let deepRoot := s!"{dataRoot}/library/skill/orb-basics/deep_test"
  let deepLeaf := s!"{deepRoot}/d1/d2/d3/d4/d5/d6/d7/d8/d9/d10/d11/d12/d13/d14/d15/d16/d17"
  IO.FS.createDirAll deepLeaf
  IO.FS.writeFile s!"{deepLeaf}/leaf.txt" "deep"
  let (deepBundleSt, _, _) ← sendReq "GET" "/api/library/skill?include=bundle" hsJwt ""
  let (deepOneSt, _, _) ← sendReq "GET" "/api/library/skill/orb-basics" hsJwt ""
  discard <| IO.Process.output { cmd := "rm", args := #["-rf", deepRoot] }
  if deepBundleSt != 500 || deepOneSt != 500 then
    return (← fail s!"over-nested companion directory did not fail closed: bundle={deepBundleSt} one={deepOneSt}")
  if listSt != 200 ||
     (listBody.splitOn "\"path\":\"skill/orb-basics\"").length != 2 ||
     (listBody.splitOn "\"scope\":\"global\"").length != 2 ||
     bundleSt != 200 ||
     (bundleBody.splitOn "\"references/guide.md\"").length < 2 ||
     (bundleBody.splitOn "\"references/huge.md\"").length < 2 ||
     (bundleBody.splitOn "\"tools/helper.py\"").length < 2 ||
     oneSt != 200 ||
     (oneBody.splitOn "\"references\":[\"references/huge.md\",\"tools/helper.py\"]").length != 2 ||
     refSt != 200 || !(refCtype.startsWith "text/plain") || refBody != "# Guide\nRead carefully.\n" ||
     hugeRefSt != 200 || hugeRefBody.length != hugeMd.length ||
     delMdSt != 400 ||
     delivSt != 200 ||
     (delivBody.splitOn "\"orb-basics\"").length != 2 ||
     (delivBody.splitOn "\"proton-mail\"").length != 1 then
    return (← fail s!"skill catalog/files/delivery mismatch: list={listBody} one={oneBody} ref=({refSt},{refCtype},{refBody}) huge={hugeRefSt} delMd={delMdSt} deliv={delivBody}")

  -- 3. Update skill, commit, push, and inspect git history + revision content
  let updatedContent := "---\nname: orb-basics\ndescription: \"Updated description.\"\nmetadata:\n  sandboxed:\n    audience: [mission, local]\n    scope: global\n---\n\n# Orb Basics v2\n"
  let (putSkSt, _, _) ← sendReq "PUT" "/api/library/skill/orb-basics" hsJwt s!"\{\"content\":{jsonEscape updatedContent}}"
  let (cmtSt, _, cmtBody) ← sendReq "POST" "/api/library/commit" hsJwt "{\"message\":\"skill: update orb-basics\"}"
  let (pushSt, _, pushBody) ← sendReq "POST" "/api/library/push" hsJwt ""
  let (histSt, _, histBody) ← sendReq "GET" "/api/library/skill/orb-basics/history" hsJwt ""
  let histArr := ((OrbBin.Json.parse histBody).toOption >>= OrbBin.Json.JVal.asArr?).getD #[]
  let oldestRev := (histArr.back?.bind (·.fieldStr? "rev")).getD ""
  let (revSt, revCtype, revBody) ← sendReq "GET" s!"/api/library/skill/orb-basics/history/{oldestRev}" hsJwt ""
  if putSkSt != 200 || cmtSt != 200 || pushSt != 200 || histSt != 200 || histArr.size < 2 ||
      revSt != 200 || !(revCtype.startsWith "text/plain") || (revBody.splitOn "Follow Core contracts.").length != 2 then
    return (← fail s!"commit/push/history roundtrip failed: put={putSkSt} cmt={cmtSt}:{cmtBody} push={pushSt}:{pushBody} hist={histBody} rev=({revSt},{revBody})")

  -- Missing checkout regression: a failed `cd` must fail closed at the next
  -- Library route, rather than reporting an empty successful catalog or
  -- leaving the self-test blocked in a git child/pipe wait.
  let libraryDirForMissing ← resolveLibraryDir workRoot dataRoot
  discard <| (IO.FS.removeDirAll libraryDirForMissing).toBaseIO
  let missingRemote := s!"{workRoot}/missing-after-push.git"
  let (missingSetSt, _, _) ← sendReq "PUT" "/api/settings/library-remote" hsJwt
    s!"\{\"library_remote\":{jsonEscape missingRemote}}"
  let missingStarted ← IO.monoNanosNow
  let (missingListSt, _, missingListBody) ← sendReq "GET" "/api/library/skill" hsJwt ""
  let missingElapsedMs := ((← IO.monoNanosNow) - missingStarted) / 1000000
  if missingSetSt != 200 || missingListSt != 502 ||
      (missingListBody.splitOn "Failed to initialize Library repository").length < 2 ||
      missingElapsedMs > 35000 then
    return (← fail s!"missing Library checkout did not fail closed: set={missingSetSt} list={missingListSt}:{missingListBody} elapsed_ms={missingElapsedMs}")
  let (restoreSt, _, restoreBody) ← sendReq "PUT" "/api/settings/library-remote" hsJwt
    s!"\{\"library_remote\":{jsonEscape bareRepo},\"force_reinitialize\":true}"
  if restoreSt != 200 || (restoreBody.splitOn "\"library_reinitialized\":true").length != 2 then
    return (← fail s!"could not restore Library checkout after missing-directory regression: status={restoreSt} body={restoreBody}")

  -- 4. Diverged history (`409 DIVERGED_HISTORY`) on `sync`/`push` and recovery via `force-sync`
  let divergeRc ← shRun
    (s!"git clone -b main '{bareRepo}' '{peerRepo}' && cd '{peerRepo}' && " ++
     "git config user.name 'Peer' && git config user.email 'peer@example.com' && " ++
     "printf '\\nPeer remote line.\\n' >> skill/orb-basics/SKILL.md && " ++
     "git commit -am 'peer update' && git push origin main")
  if divergeRc != 0 then
    return (← fail s!"peer clone/push failed (rc={divergeRc})")
  let localDivContent := updatedContent ++ "\nLocal diverged line.\n"
  let _ ← sendReq "PUT" "/api/library/skill/orb-basics" hsJwt s!"\{\"content\":{jsonEscape localDivContent}}"
  let (divCmtSt, _, _) ← sendReq "POST" "/api/library/commit" hsJwt "{\"message\":\"local diverge\"}"
  let (divPushSt, _, divPushBody) ← sendReq "POST" "/api/library/push" hsJwt ""
  let (divSyncSt, _, divSyncBody) ← sendReq "POST" "/api/library/sync" hsJwt ""
  let (fSyncSt, _, _) ← sendReq "POST" "/api/library/force-sync" hsJwt ""
  let (afterSt, _, afterBody) ← sendReq "GET" "/api/library/skill/orb-basics" hsJwt ""
  if divCmtSt != 200 ||
     divPushSt != 409 || (divPushBody.splitOn "DIVERGED_HISTORY").length < 2 ||
     divSyncSt != 409 || (divSyncBody.splitOn "DIVERGED_HISTORY").length < 2 ||
     fSyncSt != 200 || afterSt != 200 || (afterBody.splitOn "Peer remote line.").length < 2 then
    return (← fail s!"diverged history detection/force-sync failed: push=({divPushSt},{divPushBody}) sync=({divSyncSt},{divSyncBody}) fSync={fSyncSt} after={afterBody}")

  -- A transferred Library pin selects that commit, never the moving branch.
  let pinSettings ← readSettingsJson dataRoot
  let .ok () ← writeSettingsJson dataRoot (pinSettings.setField "library_revision" (.str oldestRev))
    | return (← fail "could not set Library revision fixture")
  let (pinSyncSt, _, _) ← sendReq "POST" "/api/library/sync" hsJwt ""
  let (pinReadSt, _, pinReadBody) ← sendReq "GET" "/api/library/skill/orb-basics" hsJwt ""
  if pinSyncSt != 200 || pinReadSt != 200 || (pinReadBody.splitOn "Follow Core contracts.").length != 2 ||
      (pinReadBody.splitOn "Peer remote line.").length != 1 then
    return (← fail "Library synchronization did not honor the transferred revision")
  let libraryDir ← resolveLibraryDir workRoot dataRoot
  IO.FS.writeFile (System.FilePath.mk libraryDir / "keep-local.txt") "local draft"
  let (dirtyPinSt, _, _) ← sendReq "POST" "/api/library/force-sync" hsJwt ""
  if dirtyPinSt != 409 || (← IO.FS.readFile (System.FilePath.mk libraryDir / "keep-local.txt")) != "local draft" then
    return (← fail "Library revision sync must preserve local drafts even on force-sync")

  closeCoreStore store
  discard <| (IO.FS.removeDirAll workRoot).toBaseIO
  return 0

def runLibraryParityGroup : IO UInt32 := do
  let previous ← IO.getEnv "LIBRARY_PATH"
  let workRoot := s!"/tmp/orb_library_parity_{← IO.monoNanosNow}"
  OrbBin.PosixExt.setenvVar "LIBRARY_PATH" s!"{workRoot}/.sandboxed-sh/library"
  try runLibraryGitAndSkillParityTests workRoot
  finally
    match previous with
    | some value => OrbBin.PosixExt.setenvVar "LIBRARY_PATH" value
    | none => OrbBin.PosixExt.unsetenvVar "LIBRARY_PATH"

def runSoftwareVersionProbeTest : IO UInt32 := do
  IO.FS.withTempDir fun root => do
    let cli := root / "version fixture"
    let run (body : String) : IO (Option String) := do
      IO.FS.writeFile cli ("#!/bin/sh\n[ \"$#:$1\" = '1:--version' ] || exit 77\n" ++ body ++ "\n")
      let rc ← OrbBin.PosixExt.chmod cli.toString 0o700
      if rc != 0 then throw (IO.userError "chmod version fixture failed")
      probeSoftwareVersion cli.toString
    if (← run "printf '  Hermes Agent fixture  \\nsecond line\\n'") != some "Hermes Agent fixture" ||
       (← run "printf 'a banner is not a successful version\\n'; exit 2").isSome then
      IO.eprintln "[orb-core-test] FAIL: software version probe exit status or first line"
      return 1
    let start ← IO.monoMsNow
    -- The descendant inherits stdout. Make it resist TERM but exit on its own
    -- as a backstop so a regression fails promptly even without an outer timeout.
    let version ← run "(trap '' TERM; exec sleep 8) & wait; printf 'too late\\n'"
    let elapsed := (← IO.monoMsNow) - start
    if version.isSome || elapsed > 6000 then
      IO.eprintln s!"[orb-core-test] FAIL: stalled software version probe returned {version} in {elapsed}ms"
      return 1
    return 0

end OrbCore.SelfTest
