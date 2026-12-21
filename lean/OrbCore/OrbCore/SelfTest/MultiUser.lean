/-
  OrbCore.SelfTest.MultiUser: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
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

-- Keep the long scenario in order and bound elaboration memory per phase.
set_option maxHeartbeats 1400000 in
set_option maxRecDepth 8000 in
mutual
def runMultiUserCoreTests (prodValid : CoreConfig) : IO UInt32 := do
  let muTs ← IO.monoNanosNow
  let muRoot := s!"/tmp/orb-core-multiuser-{muTs}"
  let .ok store ← openCoreStore muRoot
    | do IO.eprintln "[orb-core-test] FAIL: multiuser openCoreStore failed"; return 1
  let .ok mStore ← openManagedComputeStore s!"{muRoot}/managed_compute.db"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: multiuser openManagedComputeStore failed"; return 1
  let fail (msg : String) : IO UInt32 := do
    closeManagedComputeStore mStore
    closeCoreStore store
    discard <| (IO.FS.removeDirAll muRoot).toBaseIO
    IO.eprintln s!"[orb-core-test] FAIL (multiuser): {msg}"
    return 1

  -- 1. PBKDF2-HMAC-SHA256 hash/verify & legacy row seeding BEFORE bootstrap
  let hSample ← hashPasswordPbkdf2 "correct-horse-battery-staple"
  let vOk ← verifyPasswordPbkdf2 "correct-horse-battery-staple" hSample
  let vBad ← verifyPasswordPbkdf2 "wrong-horse-battery-staple" hSample
  if !vOk || vBad then
    return (← fail "PBKDF2 password verification mismatch")

  let nowSec ← coreEpochSec
  let .ok () ← upsertMission store {
    id := "m-legacy-boot", title := "Legacy Pre-Bootstrap Mission", status := "completed",
    backend := "opencode", modelOverride := "", workingDirectory := muRoot,
    project := "legacy-proj", updatedAt := "2026-11-08T00:00:00Z", ownerUserId := ""
  } | return (← fail "seed legacy mission failed")
  if let .ok putLeg := parseInboxPut "preferences"
      (.obj #[("clientId", .str "c-leg"), ("mutationSeq", .num "1"), ("expectedVersion", .num "0"),
              ("aiSummary", .bool true), ("includeAutonomous", .bool false), ("model", .str "gpt-5")]) then
    discard <| putInboxState store putLeg none

  discard <| saveManagedFleetConfig mStore true true 50000 0 10
  let initFleet : ManagedFleetState := { enabled := true, boatEnabled := true, dailyCapCents := 50000, spentTodayCents := 0, maxConcurrent := 10 }
  let .ok _ ← provisionReadyFixture mStore initFleet {
    id := "vm-legacy-1", sandboxName := "orb-managed-leg", provider := "boat", size := "small",
    status := "ready", nodeBootEpoch := store.bootEpoch, deletableAtSec := nowSec, ownerUserId := ""
  } nowSec | return (← fail "seed legacy managed VM failed")

  let seedAdmins := #[("admin", prodValid.dashboardPassword), ("opsadmin", "opsadmin-strong-pass-123")]
  let .ok bootAdminId ← bootstrapUsersAndBackfill store seedAdmins s!"{nowSec}"
    | return (← fail "bootstrapUsersAndBackfill failed")
  let .ok () ← backfillManagedMachineOwner mStore bootAdminId
    | return (← fail "backfillManagedMachineOwner failed")
  -- Idempotence check: second bootstrap returns exact same admin id and does not duplicate users
  let .ok bootAdminId2 ← bootstrapUsersAndBackfill store seedAdmins s!"{nowSec}"
    | return (← fail "idempotent bootstrapUsersAndBackfill failed")
  if bootAdminId.isEmpty || bootAdminId != bootAdminId2 then
    return (← fail s!"bootstrap admin id mismatch: {bootAdminId} vs {bootAdminId2}")
  let some legAfter ← getMission? store "m-legacy-boot"
    | return (← fail "legacy mission disappeared after bootstrap")
  let .ok mfBoot ← loadManagedFleet mStore true true 50000 0 10
    | return (← fail "loadManagedFleet after backfill failed")
  if legAfter.ownerUserId != bootAdminId ||
     (mfBoot.machines[0]?).map (·.ownerUserId) != some bootAdminId then
    return (← fail "bootstrap backfill did not assign legacy mission/VM to bootstrapAdminId")
  let managedRef ← IO.mkRef mfBoot

  let chainsRef ← IO.mkRef (#[
    {
      id := "default"
      name := "Default Chain"
      targets := #[
        { accountId := "prov-a", provider := "openai", baseUrl := "http://127.0.0.1:9999", apiKey := "sk-a", modelId := "gpt-5" },
        { accountId := "prov-b", provider := "anthropic", baseUrl := "http://127.0.0.1:9998", apiKey := "sk-b", modelId := "claude-4" }
      ]
    }
  ] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (1 : UInt64)
  let bunkerRef ← IO.mkRef (0 : UInt8)
  let telSink ← newTelemetrySink
  let voiceSlots ← newVoiceRelaySlots
  let app : CoreAppState := {
    cfg := { prodValid with workingDir := muRoot, usersJson := "" }
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef
    proxyCooldownsRef := cooldownsRef
    seqRef := seqRef
    bunkerStateRef? := some bunkerRef
    managedStore? := some mStore
    managedProvisioningOverride? := some (ManagedProvisioningTests.mockPolicyProvider mStore "leanci",
      { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
    bootstrapAdminId := bootAdminId
    telemetrySink? := some telSink
    voiceSlots? := some voiceSlots
    proxyMockTransport? := some (fun tgt => do
      let body := s!"\{\"id\":\"resp-1\",\"acct\":{jsonEscape tgt.accountId},\"usage\":\{\"input_tokens\":10000,\"output_tokens\":10000}}"
      return .ok {
        status := 200
        headers := #[("Content-Type", "application/json"), ("X-Orb-Cost-Cents", "30")]
        body := body.toUTF8
      })
  }

  let sendReq (method target tok body : String) (retryKey : String := "")
      (contentType : String := "application/json") : IO (Nat × String × Array (String × String)) := do
    let authHdr := (if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n") ++
      (if retryKey.isEmpty then "" else s!"Idempotency-Key: {retryKey}\r\n")
    let raw :=
      if body.isEmpty then
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}\r\n"
      else
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}Content-Type: {contentType}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    match parseRequest raw.toUTF8 none with
    | .error e => return (0, s!"parse_err:{e}", #[])
    | .ok req =>
      match ← dispatchCoreRequest app req nowSec with
      | .error _ => return (0, "dispatch_err", #[])
      | .ok resp => return (resp.status, (String.fromUTF8? resp.body).getD "", resp.extraHdrs)

  -- 2. Admin login (`orb-jwt-v2`), `/api/auth/me`, and `/api/admin/users` CRUD
  let (admLoginSt, admLoginBody, _) ← sendReq "POST" "/api/auth/login" "" s!"\{\"username\":\"admin\",\"password\":{jsonEscape prodValid.dashboardPassword}}"
  let admLoginJv := (OrbBin.Json.parse admLoginBody).toOption.getD (.obj #[])
  let adminTok := (admLoginJv.fieldStr? "token").getD ""
  if admLoginSt != 200 || !adminTok.startsWith "orb-jwt-v2:" then
    return (← fail s!"admin login failed: st={admLoginSt} body={admLoginBody}")

  let (meAdmSt, meAdmBody, _) ← sendReq "GET" "/api/auth/me" adminTok ""
  if meAdmSt != 200 || (meAdmBody.splitOn "\"role\":\"admin\"").length != 2 ||
     (meAdmBody.splitOn "\"can_manage_users\":true").length != 2 then
    return (← fail s!"admin /api/auth/me mismatch: {meAdmBody}")

  -- Create `alice` (member, cap = 50 cents) and `bob` (member)
  let (cAliceSt, cAliceBody, _) ← sendReq "POST" "/api/admin/users" adminTok
    "{\"username\":\"alice\",\"password\":\"alice-passphrase-1234\",\"role\":\"member\",\"daily_spend_cap_cents\":50}"
  let aliceJv := (OrbBin.Json.parse cAliceBody).toOption.getD (.obj #[])
  let aliceId := (aliceJv.fieldStr? "id").getD ""
  let aliceUnix := (aliceJv.fieldStr? "unix_username").getD ""
  let (cBobSt, cBobBody, _) ← sendReq "POST" "/api/admin/users" adminTok
    "{\"username\":\"bob\",\"password\":\"bob-passphrase-123456\",\"role\":\"member\"}"
  let bobJv := (OrbBin.Json.parse cBobBody).toOption.getD (.obj #[])
  let bobId := (bobJv.fieldStr? "id").getD ""
  if cAliceSt != 201 || aliceId.isEmpty || aliceUnix != "orb-alice" || cBobSt != 201 || bobId.isEmpty then
    return (← fail s!"create alice/bob failed: alice={cAliceSt}:{cAliceBody} bob={cBobSt}:{cBobBody}")

  -- Reserved unix_username (`root`) rejected with 400
  let (badRootSt, _, _) ← sendReq "POST" "/api/admin/users" adminTok
    "{\"username\":\"mallory\",\"password\":\"mallory-passphrase-1234\",\"role\":\"member\",\"unix_username\":\"root\"}"
  if badRootSt != 400 then
    return (← fail s!"reserved unix_username root was not rejected: {badRootSt}")

  -- Login as `alice` & `bob`
  let (alLogSt, alLogBody, _) ← sendReq "POST" "/api/auth/login" "" "{\"username\":\"alice\",\"password\":\"alice-passphrase-1234\"}"
  let aliceTok0 := ((OrbBin.Json.parse alLogBody).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  let (boLogSt, boLogBody, _) ← sendReq "POST" "/api/auth/login" "" "{\"username\":\"bob\",\"password\":\"bob-passphrase-123456\"}"
  let bobTok := ((OrbBin.Json.parse boLogBody).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  if alLogSt != 200 || boLogSt != 200 || !aliceTok0.startsWith "orb-jwt-v2:" || !bobTok.startsWith "orb-jwt-v2:" then
    return (← fail "alice/bob login failed")

  -- Reserved sealing authenticates an operator before any vault call. Unknown
  -- provider + real admin tests dispatch without ever resolving a real key.
  let (sealUnknown, _, _) ← sendReq "POST" "/api/managed-machines/providers/unknown/seal" adminTok ""
  let (sealMember, _, _) ← sendReq "POST" "/api/managed-machines/providers/leanci/seal" aliceTok0 ""
  let (sealAnon, _, _) ← sendReq "POST" "/api/managed-machines/providers/leanci/seal" "" ""
  let (sealMission, _, _) ← sendReq "POST" "/api/managed-machines/providers/leanci/seal" "mcp1.invalid" ""
  if sealUnknown != 400 || sealMember != 403 || sealAnon != 401 || sealMission != 401 then
    return (← fail s!"reserved sealing route authority failed: {sealUnknown}/{sealMember}/{sealAnon}/{sealMission}")
  let .ok openDevReq := parseRequest
      "POST /api/managed-machines/providers/leanci/seal HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".toUTF8 none
    | return (← fail "open dev seal request parse failed")
  let .ok openDevSeal ← dispatchCoreRequest { app with cfg := { app.cfg with devMode := true } } openDevReq nowSec
    | return (← fail "open dev seal dispatch failed")
  if openDevSeal.status != 401 then return (← fail "dev-mode bypass granted vault sealing authority")
  let sealWith (state : CoreAppState) (token : String) : IO Nat := do
    let raw := s!"POST /api/managed-machines/providers/leanci/seal HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\n\r\n"
    let .ok request := parseRequest raw.toUTF8 none | return 0
    let .ok response ← dispatchCoreRequest state request nowSec | return 0
    return response.status
  let configuredMember := { app with cfg := { app.cfg with
    usersJson := "[{\"username\":\"alice\",\"password\":\"alice-passphrase-1234\"}]" } }
  if (← sealWith configuredMember "alice-passphrase-1234") != 401 then
    return (← fail "configured member raw password granted sealing authority")
  let openDev := { app with cfg := { app.cfg with devMode := true } }
  let devLoginBody := "{\"username\":\"admin\",\"password\":\"wrong-password\"}"
  let devLoginRaw := s!"POST /api/auth/login HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {devLoginBody.utf8ByteSize}\r\n\r\n{devLoginBody}"
  let .ok devLoginReq := parseRequest devLoginRaw.toUTF8 none | return (← fail "dev login parse failed")
  let .ok devLoginResp ← dispatchCoreRequest openDev devLoginReq nowSec | return (← fail "dev login dispatch failed")
  let devToken := ((OrbBin.Json.parse ((String.fromUTF8? devLoginResp.body).getD "")).toOption.getD .null).fieldStr? "token" |>.getD ""
  if devToken.isEmpty || (← sealWith openDev devToken) != 403 then
    return (← fail "open dev login token granted sealing authority")
  let fallbackState := { app with cfg := { app.cfg with jwtSecret := "" } }
  let fallbackToken := mintSessionTokenV2 "dev-mode-ephemeral-jwt-secret-012345"
    app.bootstrapAdminId "admin" 1 (nowSec + 3600)
  if (← sealWith fallbackState fallbackToken) != 403 then
    return (← fail "fallback signing key granted sealing authority")
  let .ok () ← OrbBin.PosixExt.ensurePrivateDir0700 (managedSecretDir store.rootDir)
    | return (← fail "seal contention directory fixture failed")
  let sealLock ← OrbBin.PosixExt.flockExclusiveNb (managedSecretDir store.rootDir / "seal.lock").toString
  if sealLock == 0xFFFFFFFF || sealLock == 0xFFFFFFFE then return (← fail "seal contention lock fixture failed")
  let sealConflict ← try
      let (status, _, _) ← sendReq "PUT" "/api/managed-machines/providers/leanci" adminTok
        "{\"api_key\":\"synthetic-contention-key\"}"
      pure status
    finally OrbBin.PosixExt.closeFdRaw sealLock.toInt32
  if sealConflict != 409 then return (← fail "provider update silently ignored seal lock contention")
  -- A credential edit must not turn the global fleet back on merely because
  -- Boat's independent switch was left on when the global switch was disabled.
  let priorFleet ← app.managedRef.get
  let (disableFleetStatus, _, _) ← sendReq "PUT" "/api/managed-machines/settings" adminTok
    "{\"enabled\":false,\"boat_enabled\":true}"
  let (credentialStatus, _, _) ← sendReq "PATCH" "/api/managed-machines/providers/leanci" adminTok
    "{\"api_key\":\"synthetic-credential-only-fixture\"}"
  let (readFleetStatus, readFleetBody, _) ← sendReq "GET" "/api/managed-machines/settings" adminTok ""
  let observedFleet := (OrbBin.Json.parse readFleetBody).toOption.getD .null
  let restoreBody := OrbBin.Json.renderCompact (.obj #[("enabled", .bool priorFleet.enabled), ("boat_enabled", .bool priorFleet.boatEnabled)])
  let (restoreStatus, _, _) ← sendReq "PUT" "/api/managed-machines/budget" adminTok restoreBody
  if disableFleetStatus != 200 || credentialStatus != 200 || readFleetStatus != 200 || restoreStatus != 200 ||
      observedFleet.fieldBool? "enabled" != some false || observedFleet.fieldBool? "boat_enabled" != some true then
    return (← fail s!"credential-only edit changed independent fleet enablement: {disableFleetStatus}/{credentialStatus}/{readFleetStatus}/{restoreStatus}: {readFleetBody}")
  let (providersStatus, providersBody, _) ← sendReq "GET" "/api/managed-machines/providers" adminTok ""
  let (machinesStatus, machinesBody, _) ← sendReq "GET" "/api/managed-machines" adminTok ""
  let dedicatedProviders := (OrbBin.Json.parse providersBody).toOption.bind (·.asArr?) |>.getD #[]
  let embeddedProviders := ((OrbBin.Json.parse machinesBody).toOption.getD .null).fieldArr? "providers" |>.getD #[]
  let dedicatedLean := dedicatedProviders.find? (fun p => p.fieldStr? "provider" == some "leanci")
  let embeddedLean := embeddedProviders.find? (fun p => p.fieldStr? "provider" == some "leanci")
  if providersStatus != 200 || machinesStatus != 200 || dedicatedProviders.size != knownProviders.size ||
      (dedicatedLean.bind (·.fieldBool? "configured")) != some true || dedicatedLean != embeddedLean then
    return (← fail "reserved provider route or embedded catalog projection diverged")

  -- Session epoch revocation: password reset bumps `session_epoch`, immediately invalidating `aliceTok0`!
  let (rstSt, _, _) ← sendReq "POST" s!"/api/admin/users/{aliceId}/reset-password" adminTok "{\"password\":\"alice-newpass-123456\"}"
  let (staleMeSt, _, _) ← sendReq "GET" "/api/auth/me" aliceTok0 ""
  let (alLog2St, alLog2Body, _) ← sendReq "POST" "/api/auth/login" "" "{\"username\":\"alice\",\"password\":\"alice-newpass-123456\"}"
  let aliceTok := ((OrbBin.Json.parse alLog2Body).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  if rstSt != 200 || staleMeSt != 401 || alLog2St != 200 || aliceTok.isEmpty then
    return (← fail s!"session_epoch revocation failed: rst={rstSt} staleMe={staleMeSt} reLogin={alLog2St}")

  -- Legacy mobile route alias `/api/admin/users/:id/password` with `new_password` also rotates epoch
  let (bobPwdAliasSt, _, _) ← sendReq "POST" s!"/api/admin/users/{bobId}/password" adminTok "{\"new_password\":\"bob-passphrase-654321\"}"
  let (bobStaleMeSt, _, _) ← sendReq "GET" "/api/auth/me" bobTok ""
  let (boLog2St, boLog2Body, _) ← sendReq "POST" "/api/auth/login" "" "{\"username\":\"bob\",\"password\":\"bob-passphrase-654321\"}"
  let bobTok := ((OrbBin.Json.parse boLog2Body).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  if bobPwdAliasSt != 200 || bobStaleMeSt != 401 || boLog2St != 200 || bobTok.isEmpty then
    return (← fail s!"/password alias revocation failed: st={bobPwdAliasSt} stale={bobStaleMeSt} reLogin={boLog2St}")

  -- Self password change (`/api/auth/change-password`) works and bumps epoch; re-login `alice`
  let (chgSt, _, _) ← sendReq "POST" "/api/auth/change-password" aliceTok
    "{\"current_password\":\"alice-newpass-123456\",\"new_password\":\"alice-finalpass-1234\"}"
  let (staleAfterChgSt, _, _) ← sendReq "GET" "/api/auth/me" aliceTok ""
  let (_, alLog3Body, _) ← sendReq "POST" "/api/auth/login" "" "{\"username\":\"alice\",\"password\":\"alice-finalpass-1234\"}"
  let aliceTok := ((OrbBin.Json.parse alLog3Body).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  if chgSt != 200 || staleAfterChgSt != 401 || aliceTok.isEmpty then
    return (← fail s!"change-password failed: chg={chgSt} stale={staleAfterChgSt}")

  -- Member gets `403` on `/api/admin/users`, `/api/system/deploy` and instance-level provider
  -- settings; adding a shared account is allowed (docs/MULTI_USER.md §5) and they delete their own.
  let (memUsersSt, _, _) ← sendReq "GET" "/api/admin/users" aliceTok ""
  let (memDeploySt, _, _) ← sendReq "POST" "/api/system/deploy" aliceTok "{\"unit\":\"sandboxed-sh\"}"
  let (memAddProvSt, memAddProvBody, _) ← sendReq "POST" "/api/ai/providers" aliceTok "{\"name\":\"Shared\",\"provider_type\":\"openai\",\"api_key\":\"sk-1\"}"
  let memProvId := ((OrbBin.Json.parse memAddProvBody).toOption.getD (.obj #[]) |>.fieldStr? "id").getD ""
  let (memDefaultSt, _, _) ← sendReq "POST" s!"/api/ai/providers/{memProvId}/default" aliceTok ""
  let (memDelProvSt, _, _) ← sendReq "DELETE" s!"/api/ai/providers/{memProvId}" aliceTok ""
  if memUsersSt != 403 || memDeploySt != 403 || memAddProvSt != 201 || memProvId.isEmpty ||
      memDefaultSt != 403 || memDelProvSt != 200 then
    return (← fail s!"member admin-route confinement failed: users={memUsersSt} deploy={memDeploySt} prov={memAddProvSt} default={memDefaultSt} delete={memDelProvSt}")

  -- Backend model catalog & routing catalog: Opus 5.5 is default (index 0), Fable 5.2 + Mythos 5.2 + Meta Muse Wonder/Ember present, Fable 5.1 absent from picker,
  -- and non-admin `member` callers never receive internal custom-provider `base_url` hostnames or inline chain secrets on `/api/providers*` or `/api/model-routing/chains`.
  let savedChainsBeforeCatalogCheck ← chainsRef.get
  let (custAddSt, _, _) ← sendReq "POST" "/api/ai/providers" adminTok
    "{\"id\":\"cust-vllm\",\"name\":\"Internal VLLM\",\"provider_type\":\"custom\",\"base_url\":\"http://vllm-internal.corp.local:8000\",\"api_key\":\"sk-vllm-1\",\"enabled\":true,\"custom_models\":[{\"id\":\"qwen3-coder\",\"name\":\"Qwen 3 Coder\"}]}"
  let (chainAddSt, _, _) ← sendReq "POST" "/api/model-routing/chains" adminTok
    "{\"id\":\"cust-chain\",\"name\":\"Custom Chain\",\"models\":[{\"provider_id\":\"custom:cust-vllm\",\"model_id\":\"qwen3-coder\",\"base_url\":\"http://vllm-internal.corp.local:8000\",\"api_key\":\"sk-inline-chain-secret\",\"rpm_limit\":120}]}"
  let (bmSt, bmBody, _) ← sendReq "GET" "/api/providers/backend-models" adminTok ""
  let (alBmSt, alBmBody, _) ← sendReq "GET" "/api/providers/backend-models" aliceTok ""
  let bmJv := (OrbBin.Json.parse bmBody).toOption.getD (.obj #[])
  let ccModels := ((bmJv.fieldOrNull "backends").fieldArr? "claudecode").getD #[]
  let firstCcVal := (ccModels[0]?.bind (·.fieldStr? "value")).getD ""
  let (catSt, catBody, _) ← sendReq "GET" "/api/providers" adminTok ""
  let (alCatSt, alCatBody, _) ← sendReq "GET" "/api/providers" aliceTok ""
  let (admChainsSt, admChainsBody, _) ← sendReq "GET" "/api/model-routing/chains" adminTok ""
  let (alChainsSt, alChainsBody, _) ← sendReq "GET" "/api/model-routing/chains" aliceTok ""
  let (alResolveSt, _, _) ← sendReq "GET" "/api/model-routing/chains/cust-chain/resolve" aliceTok ""
  -- When `alice` disables `cust-vllm` in her preferences, both `/api/providers` and `/api/providers/backend-models` omit `qwen3-coder` for `alice`
  let (alDisableCustSt, _, _) ← sendReq "PUT" "/api/ai/providers/cust-vllm/preference" aliceTok "{\"enabled\":false}"
  let (_, alCatDisabledBody, _) ← sendReq "GET" "/api/providers" aliceTok ""
  let (_, alBmDisabledBody, _) ← sendReq "GET" "/api/providers/backend-models" aliceTok ""
  -- Clean up temporary custom provider & chain and restore `chainsRef` before section 6's proxy routing test
  let (custDelSt, _, _) ← sendReq "DELETE" "/api/ai/providers/cust-vllm" adminTok ""
  discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #["cust-chain"]
  discard <| publishRoutingChainsUpdate app savedChainsBeforeCatalogCheck
  let museTargets := parseChainTargetsJson "[{\"provider_id\":\"muse\",\"model_id\":\"muse-wonder-1.0\"}]" #[]
  let agyTargets := parseChainTargetsJson "[{\"provider_id\":\"antigravity\",\"model_id\":\"agy-model-high\"},{\"provider_id\":\"antigravity\",\"model_id\":\"agy-demo-low\"}]" #[]
  let agyGrouped := OrbBin.ClaudeControl.groupAntigravityModels #[
    ("gemini-4-carbon-high", "Carbon (High)"),
    ("agy-model-low", "Carbon (Low)"),
    ("gemini-4-argon-medium", "Argon (Medium)"),
    ("gemini-4-neon-low", "Neon (Low)"),
    ("gemini-4-neon-high", "Neon (High)")
  ]
  let (agyCliMdl, agyCliEff) := OrbBin.ClaudeControl.normalizeAntigravityCliModel "agy-model" (some "medium")
  let (neonCliMdl, neonCliEff) := OrbBin.ClaudeControl.normalizeAntigravityCliModel "gemini-4-neon" (some "low")
  let (neonEapMdl, neonEapEff) := OrbBin.ClaudeControl.normalizeAntigravityCliModel "gemini-4-neon-eap" none
  let agyDefaultOpts := OrbBin.ClaudeControl.antigravityCliOptions "gemini-4-neon" none none
  let agyPlanOpts := OrbBin.ClaudeControl.antigravityCliOptions "gemini-4-neon" none none (skipPermissions := false)
  if custAddSt != 201 || chainAddSt != 201 || custDelSt != 200 || alDisableCustSt != 200 ||
     bmSt != 200 || alBmSt != 200 || firstCcVal != "claude-opus-5-6" ||
     !ccModels.any (fun m => m.fieldStr? "value" == some "claude-sonnet-5-6") ||
     (bmBody.splitOn "claude-fable-5-2").length < 2 ||
     (bmBody.splitOn "claude-mythos-5-2").length < 2 ||
     (bmBody.splitOn "claude-fable-5-1").length != 1 ||
     (bmBody.splitOn "muse/muse-wonder-1.0").length < 2 ||
     (bmBody.splitOn "muse/muse-ember-1.0").length < 2 ||
     (alBmBody.splitOn "internalvllm/qwen3-coder").length < 2 ||
     (alBmBody.splitOn "vllm-internal.corp.local").length != 1 ||
     (alBmDisabledBody.splitOn "qwen3-coder").length != 1 ||
     catSt != 200 || (catBody.splitOn "muse-wonder-1.0").length < 2 ||
     (catBody.splitOn "muse-ember-1.0").length < 2 ||
     (catBody.splitOn "vllm-internal.corp.local").length < 2 ||
     alCatSt != 200 || (alCatBody.splitOn "qwen3-coder").length < 2 ||
     (alCatBody.splitOn "vllm-internal.corp.local").length != 1 ||
     (alCatDisabledBody.splitOn "qwen3-coder").length != 1 ||
     admChainsSt != 200 || (admChainsBody.splitOn "sk-inline-chain-secret").length != 1 ||
     (admChainsBody.splitOn "vllm-internal.corp.local").length != 1 ||
     (admChainsBody.splitOn "\"entries\":[{\"provider_id\":\"internalvllm\",\"model_id\":\"qwen3-coder\"}]").length < 2 ||
     alChainsSt != 200 || (alChainsBody.splitOn "cust-chain").length < 2 ||
     (alChainsBody.splitOn "sk-inline-chain-secret").length != 1 ||
     (alChainsBody.splitOn "vllm-internal.corp.local").length != 1 ||
     (alChainsBody.splitOn "rpm_limit").length != 1 ||
     alResolveSt != 403 ||
     (museTargets[0]?).map (·.baseUrl) != some "https://api.meta.ai" ||
     (agyTargets[0]?).map (·.modelId) != some "gemini-4-carbon-high" ||
     (agyTargets[1]?).map (·.modelId) != some "gemini-4-argon-low" ||
     agyGrouped != #[("gemini-4-carbon", "Carbon"), ("gemini-4-argon", "Argon"), ("gemini-4-neon", "Neon")] ||
     agyCliMdl != "gemini-4-carbon-medium" || agyCliEff != none ||
     neonCliMdl != "gemini-4-neon-low" || neonCliEff != none ||
     neonEapMdl != "gemini-4-neon-medium" || neonEapEff != none ||
     canonicalAntigravityProxyModelId "gemini-4-neon" != "gemini-4-neon-medium" ||
     canonicalAntigravityProxyModelId "gemini-4-neon-eap" != "gemini-4-neon-medium" ||
     canonicalAntigravityProxyModelId "gemini-4-carbon" != "gemini-4-carbon-medium" ||
     canonicalAntigravityProxyModelId "agy-demo" != "gemini-4-argon-medium" ||
     canonicalAntigravityProxyModelId "gemini-4-neon-high" != "gemini-4-neon-high" ||
     canonicalAntigravityProxyModelId "agy-model-high" != "gemini-4-carbon-high" ||
     canonicalAntigravityProxyModelId "gemini-4-neon-medium" != "gemini-4-neon-medium" ||
     canonicalAntigravityProxyModelId "gemini-4-neon-low" != "gemini-4-neon-low" ||
     !agyDefaultOpts.contains "--dangerously-skip-permissions" ||
     !agyDefaultOpts.contains "--disable-slash-commands" ||
     agyPlanOpts.contains "--dangerously-skip-permissions" ||
     !agyPlanOpts.contains "--disable-slash-commands" then
    return (← fail s!"backend-models / catalog / chain redaction check failed: firstCc={firstCcVal} bmSt={bmSt} catSt={catSt} alCat={alCatBody} alChains={alChainsBody} alRes={alResolveSt}")

  -- Last-active-admin protection: disable/demote `opsadmin` first (so `admin` is sole active admin), then verify `admin` cannot be disabled/demoted/deleted!
  let opsOpt ← getUserByUsername? store "opsadmin"
  if let some opsU := opsOpt then
    let (disOpsSt, _, _) ← sendReq "PATCH" s!"/api/admin/users/{opsU.id}" adminTok "{\"disabled\":true}"
    if disOpsSt != 200 then return (← fail "disable opsadmin failed")
  let (selfDemoteSt, _, _) ← sendReq "PATCH" s!"/api/admin/users/{bootAdminId}" adminTok "{\"role\":\"member\"}"
  let (selfDisableSt, _, _) ← sendReq "PATCH" s!"/api/admin/users/{bootAdminId}" adminTok "{\"disabled\":true}"
  let (selfDelSt, _, _) ← sendReq "DELETE" s!"/api/admin/users/{bootAdminId}" adminTok ""
  if selfDemoteSt != 400 || selfDisableSt != 400 || selfDelSt != 400 then
    return (← fail s!"last-active-admin invariant violated: demote={selfDemoteSt} disable={selfDisableSt} del={selfDelSt}")

  checkPlacementAndSharing muTs muRoot store mStore fail nowSec bootAdminId mfBoot telSink app (@sendReq) adminTok aliceId bobId bobTok aliceTok

private def checkPlacementAndSharing
    (muTs : Nat)
    (muRoot : String)
    (store : CoreStore)
    (mStore : ManagedComputeStore)
    (fail : String → IO UInt32)
    (nowSec : UInt64)
    (bootAdminId : String)
    (mfBoot : ManagedFleetState)
    (telSink : TelemetrySink)
    (app : CoreAppState)
    (sendReq : String → String → String → String → optParam String "" → optParam String "application/json" → IO (Nat × String × Array (String × String)))
    (adminTok : String)
    (aliceId : String)
    (bobId : String)
    (bobTok : String)
    (aliceTok : String) : IO UInt32 := do
  -- 3. Placement confinement (`member` blocked from Core & colocated/admin-only nodes; allowed on `ashur`, `auto-managed`, and staged `/api/uploads`)
  let aliceTildeTok := String.intercalate "~" (aliceTok.splitOn ":")
  let wsTildeHdrs := #[("Sec-WebSocket-Protocol", s!"orb-sync.v1, jwt.{aliceTildeTok}")]
  let wsExtractedTok := extractWsJwtSubproto? wsTildeHdrs
  let wsEchoProto := negotiateWsSubprotocol? wsTildeHdrs
  let v2TildeClaims := verifySessionTokenV2 app.cfg.jwtSecret aliceTildeTok nowSec
  let v2TamperedClaims := verifySessionTokenV2 app.cfg.jwtSecret (aliceTildeTok ++ "x") nowSec
  let (meTildeSt, meTildeBody, _) ← sendReq "GET" "/api/auth/me" aliceTildeTok ""
  if wsExtractedTok != some aliceTok || wsEchoProto != some "orb-sync.v1" ||
     v2TildeClaims.map (·.1) != some aliceId || v2TamperedClaims.isSome ||
     meTildeSt != 200 || (meTildeBody.splitOn "\"username\":\"alice\"").length < 2 then
    return (← fail s!"tilde-delimited orb-jwt-v2 normalization failed: ws={reprStr wsExtractedTok} echo={reprStr wsEchoProto} claims={reprStr v2TildeClaims} tampered={reprStr v2TamperedClaims} me={meTildeSt}:{meTildeBody}")

  let (alCoreMisSt, _, _) ← sendReq "POST" "/api/control/missions" aliceTok
    s!"\{\"title\":\"Escape to Core\",\"backend\":\"opencode\",\"working_directory\":{jsonEscape muRoot}}"
  let (alColocMisSt, _, _) ← sendReq "POST" "/api/control/missions" aliceTok
    "{\"title\":\"Escape to Colocated\",\"backend\":\"opencode\",\"remote_node_id\":\"agent-core\",\"working_directory\":\"/tmp\"}"
  let (alDgxMisSt, alDgxMisBody, _) ← sendReq "POST" "/api/control/missions" aliceTok
    "{\"title\":\"Escape to Reserved DGX\",\"backend\":\"opencode\",\"remote_node_id\":\"dgx-spark-admin\",\"working_directory\":\"/tmp\"}"
  let (alSepMisSt, alSepMisBody, _) ← sendReq "POST" "/api/control/missions" aliceTok
    "{\"title\":\"Escape to Reserved Sepolia\",\"backend\":\"opencode\",\"remote_node_id\":\"sepolia\",\"working_directory\":\"/tmp\"}"
  let (alWsSt, _, _) ← sendReq "POST" "/api/workspaces" aliceTok "{\"name\":\"core-ws\"}"
  let (alNodesSt, alNodesBody, _) ← sendReq "GET" "/api/nodes" aliceTok ""
  let (admNodesSt, admNodesBody, _) ← sendReq "GET" "/api/nodes" adminTok ""
  if alCoreMisSt != 403 || alColocMisSt != 403 || alDgxMisSt != 403 || alSepMisSt != 403 ||
     (alDgxMisBody.splitOn "core_target_forbidden_for_member").length < 2 ||
     (alSepMisBody.splitOn "core_target_forbidden_for_member").length < 2 ||
     alWsSt != 403 || alNodesSt != 200 || admNodesSt != 200 ||
     (alNodesBody.splitOn "\"id\":\"core\"").length != 1 ||
     (admNodesBody.splitOn "\"id\":\"core\"").length < 2 then
    return (← fail s!"member placement confinement failed: core={alCoreMisSt} coloc={alColocMisSt} dgx={alDgxMisSt}:{alDgxMisBody} sep={alSepMisSt}:{alSepMisBody} ws={alWsSt} alNodes={alNodesBody} admNodes={admNodesBody}")

  let alUploadBytes := "hello-staged-attachment".toUTF8
  let alUploadJson := OrbBin.Json.renderCompact (.obj #[
    ("name", .str "spec.md"),
    ("data_base64", .str (OrbBin.PosixExt.base64Encode alUploadBytes false true))])
  let (alUploadSt, alUploadBody, _) ← sendReq "POST" "/api/uploads" aliceTok alUploadJson
  let alUploadJv := (OrbBin.Json.parse alUploadBody).toOption.getD (.obj #[])
  let alUploadPath := (alUploadJv.fieldStr? "path").getD ""
  let alUploadSha := (alUploadJv.fieldStr? "sha256").getD ""
  let alUploadBack ←
    if alUploadPath.isEmpty then pure ""
    else try IO.FS.readFile (System.FilePath.mk alUploadPath) catch _ => pure ""
  if alUploadSt != 200 || (alUploadBody.splitOn s!"\"owner_user_id\":{jsonEscape aliceId}").length < 2 ||
      alUploadPath.isEmpty || alUploadSha.isEmpty || alUploadBack != "hello-staged-attachment" then
    return (← fail s!"member staged upload failed, unconfined or not byte-exact: st={alUploadSt} body={alUploadBody}")
  let legacyUpId := s!"r20-http12-{nowSec}"
  let legacyBoundary := "----r20-http12-boundary"
  let legacyChunk0 := "chunk-zero-"
  let legacyChunk1 := "chunk-one"
  let multipartChunk (payload : String) : String :=
    s!"--{legacyBoundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chunk.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n{payload}\r\n--{legacyBoundary}--\r\n"
  let chunkUrl (idx total : Nat) : String :=
    s!"/api/fs/upload-chunk?upload_id={legacyUpId}&chunk_index={idx}&total_chunks={total}&path=/tmp"
  let ctHeader := s!"multipart/form-data; boundary={legacyBoundary}"
  let (lc0St, _, _) ← sendReq "POST" (chunkUrl 0 2) adminTok (multipartChunk legacyChunk0) "" ctHeader
  let (lf0St, lf0Body, _) ← sendReq "POST" "/api/fs/upload-finalize" adminTok
    (OrbBin.Json.renderCompact (.obj #[("path", .str "/tmp"), ("upload_id", .str legacyUpId),
      ("file_name", .str s!"{legacyUpId}.bin"), ("total_chunks", OrbBin.Json.JVal.nat 2)]))
  if lc0St != 200 || lf0St != 400 || !(lf0Body.contains "missing_chunk_1") then
    return (← fail s!"legacy chunk missing-detection failed: c0={lc0St} f0={lf0St}:{lf0Body}")
  let (lc1St, lc1Body, _) ← sendReq "POST" (chunkUrl 1 2) adminTok (multipartChunk legacyChunk1) "" ctHeader
  let (lf1St, lf1Body, _) ← sendReq "POST" "/api/fs/upload-finalize" adminTok
    (OrbBin.Json.renderCompact (.obj #[("path", .str "/tmp"), ("upload_id", .str legacyUpId),
      ("file_name", .str s!"{legacyUpId}.bin"), ("total_chunks", OrbBin.Json.JVal.nat 2)]))
  let legacyDest := s!"/tmp/{legacyUpId}.bin"
  let legacyRead ← try IO.FS.readFile (System.FilePath.mk legacyDest) catch _ => pure ""
  try IO.FS.removeFile legacyDest catch _ => pure ()
  if lc1St != 200 || lf1St != 200 || !(lf1Body.contains s!"\"size\":{legacyChunk0.length + legacyChunk1.length}") ||
      legacyRead != legacyChunk0 ++ legacyChunk1 then
    return (← fail s!"legacy chunk exact assembly failed: c1={lc1St}:{lc1Body} f1={lf1St}:{lf1Body} got={legacyRead}")
  let (lmissSt, _, _) ← sendReq "POST" s!"/api/fs/upload-chunk?upload_id={legacyUpId}&total_chunks=2" adminTok (multipartChunk "x") "" ctHeader
  if lmissSt != 400 then
    return (← fail s!"legacy chunk accepted a missing chunk_index: {lmissSt}")
  let (alDlSt, alDlBody, alDlHdrs) ← sendReq "GET" s!"/api/fs/download?path={alUploadPath}" adminTok ""
  let alDlHdr (name : String) : String :=
    ((alDlHdrs.find? (fun p => p.1.toLower == name)).map (·.2)).getD ""
  if alDlSt != 200 || alDlBody != "hello-staged-attachment" ||
      !(alDlHdr "content-disposition").startsWith "attachment" ||
      alDlHdr "x-content-type-options" != "nosniff" ||
      !(alDlHdr "content-security-policy").contains "default-src 'none'" then
    return (← fail s!"download hardening failed: st={alDlSt} headers={reprStr alDlHdrs} body={alDlBody}")

  -- `alice` creates mission on dedicated fleet node `ashur` with project `lean-campaign`
  let (alMisSt, alMisBody, _) ← sendReq "POST" "/api/control/missions" aliceTok
    "{\"title\":\"Alice Private Theorem\",\"backend\":\"opencode\",\"remote_node_id\":\"ashur\",\"working_directory\":\"/home/orb-alice/work\",\"project\":\"lean-campaign\"}"
  let alMisId := ((OrbBin.Json.parse alMisBody).toOption.getD (.obj #[]) |>.fieldStr? "id").getD ""
  if alMisSt != 201 || alMisId.isEmpty || (alMisBody.splitOn "\"project\":\"lean-campaign\"").length < 2 then
    return (← fail s!"alice remote mission create failed: st={alMisSt} body={alMisBody}")

  -- Active mission_runs lock prevents changing `alice`'s `unix_username` (`409`)
  let insRun ← execParamQuery store.missionsDb
    "INSERT INTO mission_runs(id,mission_id,generation,execution_state,updated_at) VALUES('run-al-1',?1,1,'running','t1');" #[alMisId]
  if !insRun.isOk then
    return (← fail s!"insert active mission_run failed: {reprStr insRun}")
  let (renBusySt, _, _) ← sendReq "PATCH" s!"/api/admin/users/{aliceId}" adminTok "{\"unix_username\":\"orb-alice2\"}"
  let _ ← execParamQuery store.missionsDb "UPDATE mission_runs SET execution_state='terminal' WHERE id='run-al-1';" #[]
  if renBusySt != 409 then
    return (← fail s!"expected 409 when mutating unix_username with active mission_run, got {renBusySt}")

  -- 4. Strict owner privacy EVEN FROM `admin` (`404` non-disclosure, isolated projects, isolated inbox, isolated VMs, zero counts in `/api/admin/users`)
  let (admGetAlSt, _, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}" adminTok ""
  let (admDelAlSt, _, _) ← sendReq "DELETE" s!"/api/control/missions/{alMisId}" adminTok ""
  let (admEvAlSt, _, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}/events" adminTok ""
  let (admShAlSt, _, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}/shares" adminTok ""
  let (_, admListBody, _) ← sendReq "GET" "/api/control/missions" adminTok ""
  let (_, admUsersBody, _) ← sendReq "GET" "/api/admin/users" adminTok ""
  if admGetAlSt != 404 || admDelAlSt != 404 || admEvAlSt != 404 || admShAlSt != 404 ||
     (admListBody.splitOn "Alice Private Theorem").length != 1 ||
     (admListBody.splitOn "Legacy Pre-Bootstrap Mission").length < 2 ||
     (admUsersBody.splitOn "Alice Private Theorem").length != 1 ||
     (admUsersBody.splitOn "mission_count").length != 1 then
    return (← fail s!"strict owner privacy from admin violated: get={admGetAlSt} del={admDelAlSt} ev={admEvAlSt} sh={admShAlSt} list={admListBody}")

  -- Isolated per-user project namespace (`lean-campaign` for `alice` vs `admin`) & isolated inbox state
  let (alBoardPutSt, _, _) ← sendReq "POST" "/api/projects/lean-campaign/tracks" aliceTok
    "{\"track\":\"proof-track\",\"desired_condition\":\"Alice Secret Track\"}"
  let (alProjectSt, _, _) ← sendReq "POST" "/api/projects" aliceTok "{\"slug\":\"lean-campaign\"}"
  -- Populate the board as its mission; user REST credentials cannot write it.
  if let .error e ← OrbCore.ProjectFilesAndController.nominateCreatedProjectController store
      (aliceId ++ ":lean-campaign") "lean-campaign" alMisId "t-board" aliceId then
    return (← fail s!"board fixture nomination failed: {e}")
  if let .error e ← OrbCore.MissionBoard.write store.missionsDb
      { userId := aliceId, missionId := alMisId } alMisId "proof-track private board" "t-board"
      none "multiuser-board-action" alMisId "multiuser-board-key" "write_mission_board" then
    return (← fail s!"board fixture write failed: {e}")
  let (alTextSt, alTextBody, _) ← sendReq "PUT" "/api/projects/lean-campaign/board" aliceTok
    "{\"text\":\"unauthorized replacement\"}"
  let (admBoardSt, admBoardBody, _) ← sendReq "GET" "/api/projects/lean-campaign/board" adminTok ""
  let (alBoardSt, alBoardBody, _) ← sendReq "GET" "/api/projects/lean-campaign/board" aliceTok ""
  let alBoard := (OrbBin.Json.parse alBoardBody).toOption.getD (.obj #[])
  let (alInbPutSt, _, _) ← sendReq "PUT" "/api/control/inbox-state/seen/m-secret" aliceTok
    "{\"clientId\":\"c-al\",\"mutationSeq\":1,\"expectedVersion\":0,\"stamp\":42}"
  let (_, admInbBody, _) ← sendReq "GET" "/api/control/inbox-state" adminTok ""
  if alBoardPutSt != 410 || alProjectSt != 200 || alTextSt != 403 ||
     ((OrbBin.Json.parse alTextBody).toOption.getD (.obj #[]) |>.fieldStr? "error") != some "not_project_controller" ||
     alBoardSt != 200 || alBoard.fieldStr? "text" != some "proof-track private board" ||
     alBoard.fieldStr? "updated_at" != some "t-board" || admBoardSt != 404 ||
     (admBoardBody.splitOn "proof-track").length != 1 ||
     alInbPutSt != 200 || (admInbBody.splitOn "m-secret").length != 1 then
    return (← fail s!"project/inbox namespace isolation failed: alBoard={alBoardBody} admBoard={admBoardBody} admInb={admInbBody}")

  -- 5. Mission sharing (`owner` -> `bob` `participant`: read/message/queue/cancel allowed, destructive ops `403`, self-leave `200` -> `404`)
  let (bobPreSt, _, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}" bobTok ""
  let (shCreateSt, shCreateBody, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/shares" aliceTok "{\"username\":\"bob\"}"
  let (bobGetSt, bobGetBody, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}" bobTok ""
  let (bobMsgSt, _, _) ← sendReq "POST" "/api/control/message" bobTok
    s!"\{\"mission_id\":{jsonEscape alMisId},\"spawn_harness\":false,\"content\":\"Hi Alice from Bob\"}"
  let (_, alEvsBody, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}/events" aliceTok ""
  let (bobCancelSt, _, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/cancel" bobTok "{}"
  -- Mission budget & reset cadence (`#1565`): owner `PUT` sets daily budget + `inference_usd_per_hour`, shared `participant` can `GET` (`200`) and is denied `PUT` (`403`)
  let (alBudInitSt, alBudInitBody, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}/budget" aliceTok ""
  let (alBudBadPeriodSt, _, _) ← sendReq "PUT" s!"/api/control/missions/{alMisId}/budget" aliceTok "{\"budget_reset_period\":\"daily\"}"
  let (alBudPutSt, alBudPutBody, _) ← sendReq "PUT" s!"/api/control/missions/{alMisId}/budget" aliceTok
    "{\"budget_usd\":300,\"budget_reset_period\":\"daily\",\"vm_limits\":{\"max_concurrent\":4,\"provider_max_concurrent\":{\"boat\":2}},\"bandwidth_limits\":{\"tokens_per_min\":50000,\"inference_usd_per_hour\":18.5,\"compute_usd_per_hour\":6.0,\"protect_root\":true}}"
  let (bobBudGetSt, bobBudGetBody, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}/budget" bobTok ""
  let (bobBudPutSt, _, _) ← sendReq "PUT" s!"/api/control/missions/{alMisId}/budget" bobTok "{\"budget_usd\":500}"
  let (admBudGetSt, _, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}/budget" adminTok ""
  let (alBudClrSt, alBudClrBody, _) ← sendReq "PUT" s!"/api/control/missions/{alMisId}/budget" aliceTok "{\"budget_usd\":null,\"vm_limits\":null,\"bandwidth_limits\":null}"
  if alBudInitSt != 200 || (alBudInitBody.splitOn "\"mode\":\"none\"").length < 2 ||
     alBudBadPeriodSt != 400 || alBudPutSt != 200 ||
     (alBudPutBody.splitOn "\"own_budget_reset_period\":\"daily\"").length < 2 ||
     (alBudPutBody.splitOn "\"reset_period\":\"daily\"").length < 2 ||
     (alBudPutBody.splitOn "\"period_resets_at\":\"20").length < 2 ||
     (alBudPutBody.splitOn "\"persistent_carved_usd\":0.0").length < 2 ||
     (alBudPutBody.splitOn "\"inference_usd_per_hour\":18.5").length < 2 ||
     (alBudPutBody.splitOn "\"max_concurrent\":4").length < 2 ||
     bobBudGetSt != 200 || (bobBudGetBody.splitOn "\"own_budget_usd\":300.0").length < 2 ||
     bobBudPutSt != 403 || admBudGetSt != 404 ||
     alBudClrSt != 200 || (alBudClrBody.splitOn "\"mode\":\"none\"").length < 2 then
    return (← fail s!"mission budget (#1565) mismatch: init={alBudInitSt}:{alBudInitBody} badPeriod={alBudBadPeriodSt} put={alBudPutSt}:{alBudPutBody} bobGet={bobBudGetSt} bobPut={bobBudPutSt} admGet={admBudGetSt} clr={alBudClrSt}:{alBudClrBody}")
  let (bobDelSt, _, _) ← sendReq "DELETE" s!"/api/control/missions/{alMisId}" bobTok ""
  let (bobArcSt, _, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/archive" bobTok "{}"
  let (bobForkSt, _, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/fork" bobTok "{}"
  let (bobTxSt, _, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/machine-transfer" bobTok "{\"destination\":\"ashur\"}"
  let (bobReShareSt, _, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/shares" bobTok "{\"username\":\"admin\"}"
  let (bobLeaveSt, _, _) ← sendReq "DELETE" s!"/api/control/missions/{alMisId}/shares/{bobId}" bobTok ""
  let (bobAfterLeaveSt, _, _) ← sendReq "GET" s!"/api/control/missions/{alMisId}" bobTok ""
  if bobPreSt != 404 || (shCreateSt != 200 && shCreateSt != 201) || bobGetSt != 200 ||
     (bobGetBody.splitOn "\"viewer_role\":\"participant\"").length < 2 ||
     (bobGetBody.splitOn "\"owner_username\":\"alice\"").length < 2 ||
     bobMsgSt != 200 || (alEvsBody.splitOn "\"sender_username\":\"bob\"").length < 2 ||
     bobCancelSt != 200 ||
     bobDelSt != 403 || bobArcSt != 403 || bobForkSt != 403 || bobTxSt != 403 || bobReShareSt != 403 ||
     bobLeaveSt != 200 || bobAfterLeaveSt != 404 then
    return (← fail s!"mission sharing RBAC mismatch: pre={bobPreSt} sh={shCreateSt}:{shCreateBody} get={bobGetSt}:{bobGetBody} msg={bobMsgSt} evs={alEvsBody} del={bobDelSt} arc={bobArcSt} fork={bobForkSt} tx={bobTxSt} reshare={bobReShareSt} leave={bobLeaveSt} after={bobAfterLeaveSt}")

  checkInferenceAndManagedRest muTs muRoot store mStore fail nowSec bootAdminId mfBoot telSink app (@sendReq) adminTok aliceId bobId bobTok aliceTok alMisId

private def checkInferenceAndManagedRest
    (muTs : Nat)
    (muRoot : String)
    (store : CoreStore)
    (mStore : ManagedComputeStore)
    (fail : String → IO UInt32)
    (nowSec : UInt64)
    (bootAdminId : String)
    (mfBoot : ManagedFleetState)
    (telSink : TelemetrySink)
    (app : CoreAppState)
    (sendReq : String → String → String → String → optParam String "" → optParam String "application/json" → IO (Nat × String × Array (String × String)))
    (adminTok : String)
    (aliceId : String)
    (bobId : String)
    (bobTok : String)
    (aliceTok : String)
    (alMisId : String) : IO UInt32 := do
  -- 6. Inference provider redaction, per-user provider preferences, `mission_proxy_token`, and per-user daily spend cap (`50` cents)
  let _ ← upsertAIProvider store { id := "prov-a", name := "OpenAI Primary", providerType := "openai", baseUrl := "https://internal-a.example/v1", apiKey := "sk-secret-openai-9999", enabled := true, updatedAt := "t1" }
  let _ ← upsertAIProvider store { id := "prov-b", name := "Anthropic Backup", providerType := "anthropic", baseUrl := "https://internal-b.example/v1", apiKey := "sk-secret-anth-8888", enabled := true, updatedAt := "t1" }
  let (alProvsSt, alProvsBody, _) ← sendReq "GET" "/api/ai/providers" aliceTok ""
  let (admProvsSt, admProvsBody, _) ← sendReq "GET" "/api/ai/providers" adminTok ""
  if alProvsSt != 200 || admProvsSt != 200 ||
     (alProvsBody.splitOn "sk-secret").length != 1 ||
     (alProvsBody.splitOn "internal-a.example").length != 1 ||
     (admProvsBody.splitOn "internal-a.example").length < 2 then
    return (← fail s!"provider secret/baseUrl redaction mismatch: al={alProvsBody} adm={admProvsBody}")

  -- `alice` disables `prov-a` (OpenAI). A model is never served by another model family: her `gpt-5`
  -- request is refused (403), it is NOT rerouted to the Anthropic account as the old expectation
  -- encoded. Her Claude requests use `prov-b`; `admin` still reaches `prov-a` for `gpt-5`.
  let (alPrefSt, _, _) ← sendReq "PUT" "/api/ai/providers/prov-a/preference" aliceTok "{\"enabled\":false}"
  let (mptSt, mptBody, _) ← sendReq "POST" s!"/api/control/missions/{alMisId}/proxy-token" aliceTok "{}"
  let mptTok := ((OrbBin.Json.parse mptBody).toOption.getD (.obj #[]) |>.fieldStr? "token").getD ""
  let (alGptSt, alGptBody, _) ← sendReq "POST" "/v1/responses" mptTok "{\"model\":\"gpt-5\",\"input\":\"hi\"}"
  let (alProxy1St, alProxy1Body, _) ← sendReq "POST" "/v1/responses" mptTok "{\"model\":\"claude-fable-5-2\",\"input\":\"hi\"}"
  let (admProxy1St, admProxy1Body, _) ← sendReq "POST" "/v1/responses" adminTok "{\"model\":\"gpt-5\",\"input\":\"hi\"}"
  -- Second call (`30` cents each -> `30 < 50` admitted, becomes `60 >= 50`), third call hits `alice`'s 50-cent daily cap -> `429`!
  let (alProxy2St, _, _) ← sendReq "POST" "/v1/responses" mptTok "{\"model\":\"claude-fable-5-2\",\"input\":\"hi2\"}"
  let (alProxy3St, alProxy3Body, _) ← sendReq "POST" "/v1/responses" mptTok "{\"model\":\"claude-fable-5-2\",\"input\":\"hi3\"}"
  if alPrefSt != 200 || (mptSt != 200 && mptSt != 201) || !mptTok.startsWith "orb-mpt-v1_" ||
     alGptSt != 403 || (alGptBody.splitOn "no_user_enabled_providers").length < 2 ||
     alProxy1St != 200 || (alProxy1Body.splitOn "\"acct\":\"prov-b\"").length < 2 ||
     admProxy1St != 200 || (admProxy1Body.splitOn "\"acct\":\"prov-a\"").length < 2 ||
     alProxy2St != 200 || alProxy3St != 429 ||
     (alProxy3Body.splitOn "daily_spend_cap_exceeded").length < 2 then
    return (← fail s!"per-user proxy routing or spend cap failed: pref={alPrefSt} mpt={mptSt} p1={alProxy1St}:{alProxy1Body} adm={admProxy1St}:{admProxy1Body} p2={alProxy2St} p3={alProxy3St}:{alProxy3Body}")

  -- Managed VMs: `alice` hitting daily spend cap gets `429` on `POST /api/managed-machines`, while `bob` (`no cap`, disables `boat`) spawns an auto VM (`leanci`) owned by `bob`, invisible to `admin` (`404` on `DELETE`)!
  let (alVmCapSt, _, _) ← sendReq "POST" "/api/managed-machines" aliceTok "{\"provider\":\"boat\",\"name\":\"alice-vm\"}"
  let (bobPrefBoatSt, _, _) ← sendReq "PUT" "/api/managed-machines/providers/boat/preference" bobTok "{\"enabled\":false}"
  let .ok beforeOptIn ← execParamQuery mStore.db "SELECT COUNT(*) FROM managed_machines;" #[]
    | return (← fail "managed opt-in count failed")
  let (bobNoOptInSt, bobNoOptInBody, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"leanci\",\"name\":\"bob-no-opt-in\"}"
  let (bobAutoNoOptInSt, _, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"auto\",\"name\":\"bob-no-opt-in\"}"
  let (bobColabNoOptInSt, _, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"colab\",\"name\":\"bob-no-opt-in\"}"
  let (_, bobCatalogBody, _) ← sendReq "GET" "/api/managed-machines" bobTok ""
  let bobCatalog := ((OrbBin.Json.parse bobCatalogBody).toOption.getD .null).fieldArr? "providers" |>.getD #[]
  let userEnabledFor (p : String) := (bobCatalog.find? (·.fieldStr? "provider" == some p)).bind (·.fieldBool? "user_enabled")
  let .ok afterOptIn ← execParamQuery mStore.db "SELECT COUNT(*) FROM managed_machines;" #[]
    | return (← fail "managed opt-in count failed")
  if bobNoOptInSt != 403 || (bobNoOptInBody.splitOn "provider_disabled_for_user").length != 2 ||
      bobAutoNoOptInSt != 403 || bobColabNoOptInSt != 403 || beforeOptIn != afterOptIn ||
      userEnabledFor "leanci" != some false || userEnabledFor "colab" != some false then
    return (← fail s!"non-boat managed providers must require an explicit user opt-in: {bobNoOptInSt}/{bobAutoNoOptInSt}/{bobColabNoOptInSt}")
  let (bobOptInSt, _, _) ← sendReq "PUT" "/api/managed-machines/providers/leanci/preference" bobTok "{\"enabled\":true}"
  if bobOptInSt != 200 then
    return (← fail s!"bob leanci opt-in failed: {bobOptInSt}")
  let operatorObservations ← IO.mkRef (0 : Nat)
  let operatorProvider := { ManagedProvisioningTests.mockPolicyProvider mStore "leanci" with
    availability := fun _ => do
      operatorObservations.modify (· + 1)
      return .ok { status := .saturated }
  }
  let operatorOverride : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) :=
    some (operatorProvider, { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
  let storedOperator : McpSessionClaims := {
    sessionId := "managed-pref-stored-operator", missionId := "", role := "operator", expiresAt := nowSec + 600
  }
  let singleOperator := { storedOperator with sessionId := "managed-pref-single-operator" }
  let freshOperator := { storedOperator with sessionId := "managed-pref-fresh-operator" }
  let directOperator := { storedOperator with sessionId := "00000000-0000-4000-8000-000000000000" }
  for (sid, owner) in #[(storedOperator.sessionId, bobId), (singleOperator.sessionId, ""),
      (freshOperator.sessionId, bootAdminId)] do
    let .ok _ ← execParamQuery store.projectsDb
        "INSERT INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind) VALUES(?1,?2,'',?3,0,'mission');"
        #[sid, owner, toString (nowSec + 600)]
      | return (← fail "managed preference operator session fixture failed")
  let operatorCall (claims : McpSessionClaims) (tool : String) (uid : String := "") (admin : Bool := false) := do
    let raw ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot claims tool
      (.obj #[("provider", .str "leanci"), ("size", .str "small"), ("ttl_minutes", .nat 5),
        ("owner_user_id", .str bobId)]) nowSec none operatorOverride uid admin
    return (OrbBin.Json.parse raw).toOption.getD .null
  let catalogOptIn (response : OrbBin.Json.JVal) :=
    ((((response.field? "result").getD .null).fieldArr? "providers").getD #[]).find?
      (·.fieldStr? "provider" == some "leanci") |>.bind (·.fieldBool? "user_enabled")
  let operatorErrorCode (response : OrbBin.Json.JVal) :=
    ((response.field? "error").getD .null).fieldStr? "code"
  let freshStored ← operatorCall freshOperator "spawn_managed_machine"
  let freshDirect ← operatorCall directOperator "spawn_managed_machine" bootAdminId true
  let forgedOperator ← operatorCall { storedOperator with sessionId := "managed-pref-unrecorded" } "spawn_managed_machine" bobId true
  if operatorErrorCode freshStored != some "provider_disabled_for_user" then
    return (← fail "fresh stored operator bypassed non-boat opt-in")
  if operatorErrorCode freshDirect != some "provider_disabled_for_user" ||
      operatorErrorCode forgedOperator != some "provider_disabled_for_user" ||
      (← operatorObservations.get) != 0 then
    return (← fail "fresh or unrecorded operator borrowed another user's managed preferences")
  let .ok () ← setUserManagedPref mStore "managed-pref-missing-user" "leanci" true "operator-pref-test"
    | return (← fail "missing-user preference fixture failed")
  let missingUser ← operatorCall directOperator "spawn_managed_machine" "managed-pref-missing-user" true
  if operatorErrorCode missingUser != some "forbidden" ||
      (← operatorObservations.get) != 0 then
    return (← fail "managed preference principal must not bypass the owning-user guard")
  let storedCatalog ← operatorCall storedOperator "list_managed_machines"
  let directCatalog ← operatorCall directOperator "list_managed_machines" bobId
  operatorObservations.set 0
  let storedSpawn ← operatorCall storedOperator "spawn_managed_machine"
  let directSpawn ← operatorCall directOperator "spawn_managed_machine" bobId
  if catalogOptIn storedCatalog != some true || catalogOptIn directCatalog != some true ||
      operatorErrorCode storedSpawn != some "provider_at_capacity" ||
      operatorErrorCode directSpawn != some "provider_at_capacity" ||
      (← operatorObservations.get) != 2 then
    return (← fail s!"stored/direct operator did not honor its authenticated owner's managed opt-in: stored_catalog={reprStr (catalogOptIn storedCatalog)} direct_catalog={reprStr (catalogOptIn directCatalog)} stored_spawn={OrbBin.Json.renderCompact storedSpawn} direct_spawn={OrbBin.Json.renderCompact directSpawn} observations={← operatorObservations.get}")
  let priorSinglePrefs ← getUserManagedPrefs mStore "admin"
  let .ok () ← setUserManagedPref mStore "admin" "leanci" false "operator-pref-test"
    | return (← fail "single-tenant managed preference fixture failed")
  operatorObservations.set 0
  let singleStoredOff ← operatorCall singleOperator "spawn_managed_machine"
  let singleDirectOff ← operatorCall directOperator "spawn_managed_machine" "" true
  if operatorErrorCode singleStoredOff != some "provider_disabled_for_user" ||
      operatorErrorCode singleDirectOff != some "provider_disabled_for_user" ||
      (← operatorObservations.get) != 0 then
    return (← fail "single-tenant operator bypassed admin's non-boat opt-out")
  let .ok () ← setUserManagedPref mStore "admin" "leanci" true "operator-pref-test"
    | return (← fail "single-tenant managed preference fixture failed")
  let singleStoredCatalog ← operatorCall singleOperator "list_managed_machines"
  let singleDirectCatalog ← operatorCall directOperator "list_managed_machines" "" true
  operatorObservations.set 0
  let singleStoredSpawn ← operatorCall singleOperator "spawn_managed_machine"
  let singleDirectSpawn ← operatorCall directOperator "spawn_managed_machine" "" true
  discard <| execParamQuery mStore.db
    "DELETE FROM user_managed_provider_prefs WHERE user_id='admin' AND provider='leanci';" #[]
  if let some (_, enabled) := priorSinglePrefs.find? (·.1 == "leanci") then
    discard <| setUserManagedPref mStore "admin" "leanci" enabled "operator-pref-restored"
  if catalogOptIn singleStoredCatalog != some true || catalogOptIn singleDirectCatalog != some true ||
      operatorErrorCode singleStoredSpawn != some "provider_at_capacity" ||
      operatorErrorCode singleDirectSpawn != some "provider_at_capacity" ||
      (← operatorObservations.get) != 2 then
    return (← fail s!"single-tenant operator must read admin preferences without changing ownership or user guards: stored_catalog={reprStr (catalogOptIn singleStoredCatalog)} direct_catalog={reprStr (catalogOptIn singleDirectCatalog)} stored_spawn={OrbBin.Json.renderCompact singleStoredSpawn} direct_spawn={OrbBin.Json.renderCompact singleDirectSpawn} observations={← operatorObservations.get}")
  let .ok afterOperatorPrefs ← execParamQuery mStore.db "SELECT COUNT(*) FROM managed_machines;" #[]
    | return (← fail "operator preference machine count failed")
  if afterOperatorPrefs != afterOptIn then
    return (← fail "operator preference rejection must rent nothing")
  let (bobVmAutoSt, bobVmAutoBody, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"auto\",\"name\":\"bob-vm\",\"wait\":true}" "bob-managed-create"
  let beforeRetrySpend ← getUserSpentTodayCents store bobId (formatEpochIso8601Utc nowSec |>.take 10 |>.toString)
  let (bobRetrySt, bobRetryBody, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"auto\",\"name\":\"bob-vm\",\"wait\":true}" "bob-managed-create"
  let afterRetrySpend ← getUserSpentTodayCents store bobId (formatEpochIso8601Utc nowSec |>.take 10 |>.toString)
  if bobRetrySt != 201 || bobRetryBody != bobVmAutoBody || beforeRetrySpend != afterRetrySpend then
    return (← fail "managed REST retry must not create another VM or charge spend twice")
  let .ok beforeImageGuard ← execParamQuery mStore.db "SELECT COUNT(*) FROM managed_machines;" #[]
    | return (← fail "managed image guard count failed")
  let (privateImageSt, _, _) ← sendReq "POST" "/api/managed-machines" bobTok
    "{\"provider\":\"leanci\",\"image\":\"unrelated-private-disk\"}"
  let (privateSnapshotSt, _, _) ← sendReq "POST" "/api/managed-machines" bobTok
    "{\"provider\":\"leanci\",\"from_snapshot\":\"unrelated-private-snapshot\"}"
  let .ok afterImageGuard ← execParamQuery mStore.db "SELECT COUNT(*) FROM managed_machines;" #[]
    | return (← fail "managed image guard count failed")
  if privateImageSt != 409 || privateSnapshotSt != 409 || beforeImageGuard != afterImageGuard then
    return (← fail "unscoped image/snapshot labels must rent nothing")
  let bobVmId := ((OrbBin.Json.parse bobVmAutoBody).toOption.getD (.obj #[]) |>.fieldStr? "id").getD ""
  let (bobStopVmSt, _, _) ← sendReq "POST" s!"/api/managed-machines/{bobVmId}/stop" bobTok "{}"
  let (bobResumeVmSt, bobResumeBody, _) ← sendReq "POST" s!"/api/managed-machines/{bobVmId}/resume" bobTok
    "{\"ttl_minutes\":5}" "bob-rest-resume"
  let (bobResumeRetrySt, bobResumeRetryBody, _) ← sendReq "POST" s!"/api/managed-machines/{bobVmId}/resume" bobTok
    "{\"ttl_minutes\":5}" "bob-rest-resume"
  let resumedRest := (OrbBin.Json.parse bobResumeBody).toOption.getD .null
  if bobStopVmSt != 200 || bobResumeVmSt != 200 || bobResumeRetrySt != 200 || bobResumeRetryBody != bobResumeBody ||
      ((resumedRest.field? "machine").getD .null).fieldUInt64? "node_boot_epoch" != some 2 then
    return (← fail s!"REST resume must preserve identity and advance only on poll: {bobResumeVmSt}:{bobResumeBody}")
  let (aliceExtBobVmSt, _, _) ← sendReq "POST" s!"/api/managed-machines/{bobVmId}/extend" aliceTok
    "{\"ttl_minutes\":5}" "alice-rest-extend-bob"
  let (admExtBobVmSt, _, _) ← sendReq "POST" s!"/api/managed-machines/{bobVmId}/extend" adminTok
    "{\"ttl_minutes\":5}" "adm-rest-extend-bob"
  let noOverrideApp := { app with managedProvisioningOverride? := none }
  let sendNoOverrideReq (method target tok body : String) (retryKey : String := "") : IO (Nat × String) := do
    let authHdr := (if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n") ++
      (if retryKey.isEmpty then "" else s!"Idempotency-Key: {retryKey}\r\n")
    let raw := if body.isEmpty then
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}\r\n"
      else
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}Content-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    match parseRequest raw.toUTF8 none with
    | .error e => return (0, s!"parse_err:{e}")
    | .ok req =>
      match ← dispatchCoreRequest noOverrideApp req nowSec with
      | .error _ => return (0, "dispatch_err")
      | .ok resp => return (resp.status, (String.fromUTF8? resp.body).getD "")
  let (bobExtendLeanciSt, bobExtendLeanciBody) ← sendNoOverrideReq "POST"
    s!"/api/managed-machines/{bobVmId}/extend" bobTok "{\"ttl_minutes\":5}" "bob-rest-extend-leanci"
  if aliceExtBobVmSt != 404 || admExtBobVmSt != 404 || bobExtendLeanciSt != 409 ||
      (bobExtendLeanciBody.splitOn "managed_provider_extend_unsupported").length != 2 then
    return (← fail s!"REST extend must stay owner-scoped and reject unsupported providers: alice={aliceExtBobVmSt} adm={admExtBobVmSt} leanci={bobExtendLeanciSt}:{bobExtendLeanciBody}")
  -- Mock-transport test for lean.ci `GET /v1/vms/capabilities` (`lifecycle.extend`),
  -- `POST /v1/vms/:id/extend`, and REST `POST /api/managed-machines/:id/extend`:
  let leanciCapExtend ← IO.mkRef false
  let leanciExtendStatus ← IO.mkRef (200 : Nat)
  let leanciHttpRequests ← IO.mkRef (#[] : Array ManagedProvider.Request)
  let leanciCapCache ← IO.mkRef #[]
  let leanciMockTransport : ManagedProvider.Transport := fun req => do
    leanciHttpRequests.modify (·.push req)
    if req.method == "GET" && req.path.startsWith "/vms/capabilities" then
      let ext ← leanciCapExtend.get
      return .ok (200, .obj #[
        ("largest_bootable_memory_mib", .nat 107520),
        ("pool", .obj #[("online_engines", .nat 3)]),
        ("effective", .obj #[("schedulable_vcpus", .nat 96), ("schedulable_memory_mib", .nat 323796),
          ("largest_bootable_vm", .obj #[("vcpus", .nat 32), ("memory_mib", .nat 107520)])]),
        ("profiles", .arr (ManagedProvider.leanciProfiles.map fun p => .obj #[
          ("runner_label", .str p.runnerLabel), ("default_memory_mib", .nat (p.size.ramGb * 1024)),
          ("max_launchable_now", .nat 4), ("blocking_reason", .null)])),
        ("lifecycle", .obj #[("extend", .bool ext), ("snapshots", .bool true),
          ("restore_from_snapshot", .bool true), ("stop_keeps_disk", .bool false),
          ("resume", .bool false), ("fork", .bool false), ("usage", .bool false)])])
    if req.method == "POST" && req.path.endsWith "/extend" then
      let st ← leanciExtendStatus.get
      if st != 200 then return .ok (st, .obj #[("error", .str "unavailable")])
      return .ok (200, .obj #[("extended", .bool true), ("expires_at", .str "2026-11-15T12:00:00Z"),
        ("max_expires_at", .str "2026-11-22T11:00:00Z")])
    return .ok (404, .null)
  let leanciTransportProvider := ManagedProvider.leanci leanciMockTransport leanciCapCache (pure 0)
  let leanciExtApp := { app with
    managedProvisioningOverride? := some (
      leanciTransportProvider,
      { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
  }
  let sendLeanciExtReq (method target tok body : String) (retryKey : String := "") : IO (Nat × String) := do
    let authHdr := (if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n") ++
      (if retryKey.isEmpty then "" else s!"Idempotency-Key: {retryKey}\r\n")
    let raw := if body.isEmpty then
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}\r\n"
      else
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}Content-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    match parseRequest raw.toUTF8 none with
    | .error e => return (0, s!"parse_err:{e}")
    | .ok req =>
      match ← dispatchCoreRequest leanciExtApp req nowSec with
      | .error _ => return (0, "dispatch_err")
      | .ok resp => return (resp.status, (String.fromUTF8? resp.body).getD "")
  let (leanciRestOffSt, leanciRestOffBody) ← sendLeanciExtReq "POST"
    s!"/api/managed-machines/{bobVmId}/extend" bobTok "{\"ttl_minutes\":5}" "bob-leanci-rest-ext-off"
  leanciCapExtend.set true
  leanciCapCache.set #[]
  leanciExtendStatus.set 503
  let (leanciRest503St, leanciRest503Body) ← sendLeanciExtReq "POST"
    s!"/api/managed-machines/{bobVmId}/extend" bobTok "{\"ttl_minutes\":5}" "bob-leanci-rest-ext-503"
  leanciExtendStatus.set 200
  let (leanciRestOkSt, leanciRestOkBody) ← sendLeanciExtReq "POST"
    s!"/api/managed-machines/{bobVmId}/extend" bobTok "{\"ttl_minutes\":5}" "bob-leanci-rest-ext-503"
  let (leanciRestRetrySt, leanciRestRetryBody) ← sendLeanciExtReq "POST"
    s!"/api/managed-machines/{bobVmId}/extend" bobTok "{\"ttl_minutes\":5}" "bob-leanci-rest-ext-503"
  let postExtendReqs := (← leanciHttpRequests.get).filter (fun r => r.method == "POST" && r.path.endsWith "/extend")
  if leanciRestOffSt != 409 || (leanciRestOffBody.splitOn "managed_provider_extend_unsupported").length != 2 ||
      leanciRest503St != 409 || (leanciRest503Body.splitOn "managed_extension_outcome_uncertain").length != 2 ||
      leanciRestOkSt != 200 || leanciRestRetrySt != 200 || leanciRestOkBody != leanciRestRetryBody ||
      postExtendReqs.size != 2 || postExtendReqs.back!.idempotencyKey != "" ||
      ((postExtendReqs.back!.body.getD .null).fieldUInt64? "ttl_secs").isNone then
    return (← fail s!"lean.ci REST extend transport contract failed: off={leanciRestOffSt}:{leanciRestOffBody} 503={leanciRest503St}:{leanciRest503Body} ok={leanciRestOkSt}:{leanciRestOkBody} reqs={postExtendReqs.size}")
  let boatExtCalls ← IO.mkRef (0 : Nat)
  let boatExtApp := { app with
    managedProvisioningOverride? := some (
      { ManagedProvisioningTests.mockPolicyProvider mStore "boat" with
        quoteCents := fun _ ttl => .ok ttl
        extend := fun _ _ => do boatExtCalls.modify (· + 1); return .ok ()
      },
      { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
  }
  let sendBoatReq (method target tok body : String) (retryKey : String := "") : IO (Nat × String) := do
    let authHdr := (if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n") ++
      (if retryKey.isEmpty then "" else s!"Idempotency-Key: {retryKey}\r\n")
    let raw := if body.isEmpty then
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}\r\n"
      else
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}Content-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    match parseRequest raw.toUTF8 none with
    | .error e => return (0, s!"parse_err:{e}")
    | .ok req =>
      match ← dispatchCoreRequest boatExtApp req nowSec with
      | .error _ => return (0, "dispatch_err")
      | .ok resp => return (resp.status, (String.fromUTF8? resp.body).getD "")
  let .ok _ ← provisionManagedMachine mStore mfBoot {
    id := "bob-boat-ext", sandboxName := "orb-managed-bob-boat-ext", provider := "boat",
    size := "small", ownerUserId := bobId, ownerKind := "user", ttlMinutes := 5, spentCents := 5
  } nowSec | return (← fail "bob boat extend fixture failed")
  let .ok _ ← bindManagedProviderId mStore "bob-boat-ext" "remote-bob-boat-ext" 1
    | return (← fail "bob boat bind fixture failed")
  let .ok _ ← recordAuthenticatedManagedPoll mStore "bob-boat-ext" 1 nowSec
    | return (← fail "bob boat poll fixture failed")
  let (boatExtSt, boatExtBody) ← sendBoatReq "POST" "/api/managed-machines/bob-boat-ext/extend" bobTok
    "{\"ttl_minutes\":5}" "bob-boat-rest-extend"
  let (boatExtRetrySt, boatExtRetryBody) ← sendBoatReq "POST" "/api/managed-machines/bob-boat-ext/extend" bobTok
    "{\"ttl_minutes\":5}" "bob-boat-rest-extend"
  let (boatListSt, boatListBody) ← sendBoatReq "GET" "/api/managed-machines" bobTok ""
  let _ ← sendBoatReq "DELETE" "/api/managed-machines/bob-boat-ext" bobTok ""
  let boatExtMachine := ((OrbBin.Json.parse boatExtBody).toOption.getD .null).field? "machine" |>.getD .null
  let boatListMachine := (((OrbBin.Json.parse boatListBody).toOption.getD .null).fieldArr? "machines" |>.getD #[]).find?
    (·.fieldStr? "id" == some "bob-boat-ext") |>.getD .null
  if boatExtSt != 200 || boatExtRetrySt != 200 || boatExtBody != boatExtRetryBody || (← boatExtCalls.get) != 1 ||
      boatListSt != 200 || boatExtMachine.fieldStr? "state" != some "ready" ||
      boatExtMachine.fieldUInt64? "expires_at_sec" != some (nowSec + 600) ||
      boatExtMachine.fieldStr? "expires_at" != some (formatEpochIso8601Utc (nowSec + 600)) ||
      boatExtMachine.field? "deletable_at" != some .null ||
      boatExtMachine.fieldNat? "deletable_at_sec" != some 0 ||
      boatListMachine.fieldStr? "expires_at" != some (formatEpochIso8601Utc (nowSec + 600)) ||
      boatListMachine.field? "deletable_at" != some .null then
    return (← fail s!"REST extend must update and replay the ready machine lease: st={boatExtSt}/{boatExtRetrySt} calls={← boatExtCalls.get} ext={boatExtBody} list={boatListBody}")
  let (_, admVmsBody, _) ← sendReq "GET" "/api/managed-machines" adminTok ""
  let (admDelBobVmSt, _, _) ← sendReq "DELETE" s!"/api/managed-machines/{bobVmId}" adminTok ""
  let (bobDelBobVmSt, _, _) ← sendReq "DELETE" s!"/api/managed-machines/{bobVmId}" bobTok ""
  if alVmCapSt != 429 || bobPrefBoatSt != 200 || bobVmAutoSt != 201 || bobVmId.isEmpty ||
     (bobVmAutoBody.splitOn "\"provider\":\"leanci\"").length < 2 ||
     (admVmsBody.splitOn bobVmId).length != 1 ||
     admDelBobVmSt != 404 || bobDelBobVmSt != 200 then
    return (← fail s!"managed VM multi-user isolation/prefs/cap failed: alCap={alVmCapSt} bobVm={bobVmAutoSt}:{bobVmAutoBody} admVms={admVmsBody} admDel={admDelBobVmSt} bobDel={bobDelBobVmSt}")

  -- A disabled fleet is reported as such, not as a spend cap.
  let (fleetOffSt, _, _) ← sendReq "PUT" "/api/managed-machines/settings" adminTok "{\"enabled\":false}"
  let (offCreateSt, offCreateBody, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"leanci\",\"name\":\"bob-off\"}"
  let (fleetOnSt, _, _) ← sendReq "PUT" "/api/managed-machines/settings" adminTok "{\"enabled\":true}"
  let (provOffSt, _, _) ← sendReq "PATCH" "/api/managed-machines/providers/leanci" adminTok "{\"enabled\":false}"
  let (provOffCreateSt, provOffCreateBody, _) ← sendReq "POST" "/api/managed-machines" bobTok "{\"provider\":\"leanci\",\"name\":\"bob-off\"}"
  let (provOnSt, _, _) ← sendReq "PATCH" "/api/managed-machines/providers/leanci" adminTok "{\"enabled\":true}"
  if fleetOffSt != 200 || fleetOnSt != 200 || provOffSt != 200 || provOnSt != 200 || offCreateSt != 409 ||
      (offCreateBody.splitOn "managed_fleet_disabled").length != 2 || provOffCreateSt != 409 ||
      (provOffCreateBody.splitOn "provider_disabled").length != 2 then
    return (← fail s!"disabled fleet or provider must be named: {offCreateSt}:{offCreateBody} / {provOffCreateSt}:{provOffCreateBody}")

  -- REST create without `wait` answers 202 at once with the provisioning machine
  -- and an action to poll; a retry with the same key returns the same machine.
  let (asyncSt, asyncBody, _) ← sendReq "POST" "/api/managed-machines" bobTok
    "{\"provider\":\"leanci\",\"name\":\"bob-async\",\"ttl_minutes\":5}" "bob-async-create"
  let (asyncRetrySt, asyncRetryBody, _) ← sendReq "POST" "/api/managed-machines" bobTok
    "{\"provider\":\"leanci\",\"name\":\"bob-async\",\"ttl_minutes\":5}" "bob-async-create"
  let asyncJson := (OrbBin.Json.parse asyncBody).toOption.getD .null
  let asyncRetry := (OrbBin.Json.parse asyncRetryBody).toOption.getD .null
  let asyncAction := (asyncJson.fieldStr? "action_id").getD ""
  let asyncId := (asyncJson.fieldStr? "id").getD ""
  if asyncSt != 202 || asyncRetrySt != 202 || asyncAction.isEmpty || asyncId.isEmpty ||
      asyncRetry.fieldStr? "action_id" != some asyncAction || asyncRetry.fieldStr? "id" != some asyncId then
    return (← fail s!"managed REST create must return one prompt receipt: {asyncSt}:{asyncBody} / {asyncRetrySt}:{asyncRetryBody}")
  let mut asyncState := ""
  let mut asyncFinal := OrbBin.Json.JVal.null
  for _ in [0:2000] do
    let (_, pollBody, _) ← sendReq "GET" s!"/api/managed-machines/actions/{asyncAction}" bobTok ""
    asyncFinal := (OrbBin.Json.parse pollBody).toOption.getD .null
    asyncState := (asyncFinal.fieldStr? "state").getD ""
    if asyncState != "accepted" && asyncState != "running" then break
    IO.sleep 5
  let (alicePollSt, _, _) ← sendReq "GET" s!"/api/managed-machines/actions/{asyncAction}" aliceTok ""
  let (asyncDelSt, _, _) ← sendReq "DELETE" s!"/api/managed-machines/{asyncId}" bobTok ""
  if asyncState != "succeeded" || ((asyncFinal.field? "result").getD .null).fieldStr? "state" != some "ready" ||
      ((asyncFinal.field? "result").getD .null).fieldStr? "id" != some asyncId || alicePollSt != 404 || asyncDelSt != 200 then
    return (← fail s!"managed REST action must settle on the real machine and stay owner-scoped: {OrbBin.Json.renderCompact asyncFinal} alice={alicePollSt} del={asyncDelSt}")

  checkManagedMcp muTs muRoot store mStore fail nowSec mfBoot telSink app (@sendReq) adminTok aliceId bobId bobTok aliceTok alMisId

private def checkManagedMcp
    (muTs : Nat)
    (muRoot : String)
    (store : CoreStore)
    (mStore : ManagedComputeStore)
    (fail : String → IO UInt32)
    (nowSec : UInt64)
    (mfBoot : ManagedFleetState)
    (telSink : TelemetrySink)
    (app : CoreAppState)
    (sendReq : String → String → String → String → optParam String "" → optParam String "application/json" → IO (Nat × String × Array (String × String)))
    (adminTok : String)
    (aliceId : String)
    (bobId : String)
    (bobTok : String)
    (aliceTok : String)
    (alMisId : String) : IO UInt32 := do
  -- MCP uses exactly the same mock provider/bootstrap pipeline as REST, with
  -- ownership derived from its authenticated mission rather than tool arguments.
  let .ok () ← upsertMission store {
    id := "m-managed-parity", title := "Managed entry-point parity", status := "awaiting_user",
    backend := "opencode", modelOverride := "", updatedAt := formatEpochIso8601Utc nowSec,
    workingDirectory := muRoot, ownerUserId := bobId
  } | return (← fail "managed parity mission fixture failed")
  let parityClaims : McpSessionClaims := {
    sessionId := "managed-parity-session", missionId := "m-managed-parity",
    role := "executor", expiresAt := nowSec + 600
  }
  let parityArgs := OrbBin.Json.JVal.obj #[("provider", .str "leanci"), ("size", .str "small"),
    ("ttl_minutes", .nat 5), ("idempotency_key", .str "mcp-managed-parity")]
  let mcpCreated ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "spawn_managed_machine" parityArgs nowSec none app.managedProvisioningOverride?
  let mcpReplay ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "spawn_managed_machine" parityArgs nowSec none app.managedProvisioningOverride?
  -- The spawn tool answers at once with an action; the machine arrives through get_action.
  let acceptedJson := (OrbBin.Json.parse mcpCreated).toOption.getD .null
  let acceptedAction := ((acceptedJson.field? "result").getD .null).fieldStr? "action_id" |>.getD ""
  let replayAction := (((OrbBin.Json.parse mcpReplay).toOption.getD .null).field? "result").getD .null
  if acceptedAction.isEmpty || replayAction.fieldStr? "action_id" != some acceptedAction then
    return (← fail s!"managed MCP spawn must return one action receipt for a retried key: {mcpCreated} / {mcpReplay}")
  let mut createdJson := OrbBin.Json.JVal.null
  let mut actionState := ""
  for _ in [0:2000] do
    let polled ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
      "get_action" (.obj #[("action_id", .str acceptedAction)]) nowSec none app.managedProvisioningOverride?
    createdJson := (OrbBin.Json.parse polled).toOption.getD .null
    actionState := (((createdJson.field? "result").getD .null).fieldStr? "state").getD ""
    if actionState != "accepted" && actionState != "running" then break
    IO.sleep 5
  if actionState != "succeeded" then
    return (← fail s!"managed MCP spawn action did not succeed: {OrbBin.Json.renderCompact createdJson}")
  let foreignPoll ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot
    { parityClaims with sessionId := "foreign-action-session", missionId := "m-not-the-owner" }
    "get_action" (.obj #[("action_id", .str acceptedAction)]) nowSec none app.managedProvisioningOverride?
  if (((OrbBin.Json.parse foreignPoll).toOption.getD .null).fieldBool? "ok") == some true then
    return (← fail "another mission read a managed spawn receipt")
  let createdItem := (((createdJson.field? "result").getD .null).field? "result").getD .null
  let parityId := (createdItem.fieldStr? "id").getD ""
  let some (parityVm, _) ← getManagedMachine? mStore parityId
    | return (← fail "managed MCP parity VM missing")
  if createdJson.fieldBool? "ok" != some true ||
      parityVm.ownerUserId != bobId || parityVm.ownerMission != "m-managed-parity" ||
      parityVm.status != "ready" || parityVm.lastPollSec == 0 || parityVm.providerId == parityVm.id then
    return (← fail "REST/MCP provisioning parity or retry identity failed")
  let .ok () ← upsertMission store {
    id := "m-managed-foreign", title := "Foreign managed caller", status := "awaiting_user",
    backend := "opencode", modelOverride := "", updatedAt := formatEpochIso8601Utc nowSec,
    workingDirectory := muRoot, ownerUserId := aliceId
  } | return (← fail "foreign managed caller fixture failed")
  let foreignClaims := { parityClaims with sessionId := "foreign-managed-session", missionId := "m-managed-foreign" }
  let foreignDestroy ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot foreignClaims
    "destroy_managed_machine" (.obj #[("machine_id", .str parityId)]) nowSec none app.managedProvisioningOverride?
  let foreignExec ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot foreignClaims
    "exec_raw_managed_machine" (.obj #[("machine_id", .str parityId), ("command", .str "true")]) nowSec none app.managedProvisioningOverride?
  let wrongProject ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot
    { parityClaims with project := "another-project" }
    "destroy_managed_machine" (.obj #[("machine_id", .str parityId)]) nowSec none app.managedProvisioningOverride?
  for response in #[foreignDestroy, foreignExec, wrongProject] do
    let parsed := (OrbBin.Json.parse response).toOption.getD .null
    if ((parsed.field? "error").getD .null).fieldStr? "code" != some "not_found" then
      return (← fail "managed mutations must not cross tenant/project boundaries")
  let some (stillReady, _) ← getManagedMachine? mStore parityId
    | return (← fail "foreign caller erased managed machine")
  if stillReady.status != "ready" then return (← fail "foreign caller changed managed machine")
  let ownerExec ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "exec_raw_managed_machine" (.obj #[("machine_id", .str parityId), ("command", .str "true")]) nowSec none app.managedProvisioningOverride?
  let ownerExecJson := (OrbBin.Json.parse ownerExec).toOption.getD .null
  let ownerExecError := (ownerExecJson.field? "error").getD .null
  if ownerExecJson.fieldBool? "ok" != some false ||
      ownerExecError.fieldStr? "code" != some "unsupported" ||
      ownerExecError.fieldStr? "message" != some "raw execution is unavailable on managed machines" then
    return (← fail s!"owned managed raw execution must be refused explicitly: {ownerExec}")
  let some (stillReadyAfterOwnerExec, _) ← getManagedMachine? mStore parityId
    | return (← fail "owned raw execution erased managed machine")
  if stillReadyAfterOwnerExec.status != "ready" then
    return (← fail "owned raw execution changed managed machine state")
  let mcpStopped ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "stop_managed_machine" (.obj #[("machine_id", .str parityId)]) nowSec none app.managedProvisioningOverride?
  let resumeArgs := OrbBin.Json.JVal.obj #[("machine_id", .str parityId), ("ttl_minutes", .nat 5),
    ("idempotency_key", .str "mcp-managed-resume")]
  let mcpResumed ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "resume_managed_machine" resumeArgs nowSec none app.managedProvisioningOverride?
  let mcpResumeReplay ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "resume_managed_machine" resumeArgs nowSec none app.managedProvisioningOverride?
  let resumedMcp := ((OrbBin.Json.parse mcpResumed).toOption.getD .null |>.field? "result").getD .null
  if ((OrbBin.Json.parse mcpStopped).toOption.getD .null).fieldBool? "ok" != some true ||
      mcpResumed != mcpResumeReplay || ((resumedMcp.field? "machine").getD .null).fieldUInt64? "node_boot_epoch" != some 2 then
    return (← fail s!"MCP resume/poll/retry parity failed: {mcpResumed}")
  let mcpDestroyed ← dispatchMcpToolCall store (some mStore) none none mfBoot muRoot parityClaims
    "destroy_managed_machine" (.obj #[("machine_id", .str parityId)]) nowSec none app.managedProvisioningOverride?
  if ((OrbBin.Json.parse mcpDestroyed).toOption.getD .null).fieldBool? "ok" != some true then
    return (← fail "MCP provider-backed destroy failed")

  -- Auto-managed mission launch (`remote_node_id: "auto-managed:leanci:small"`):
  -- provisions a VM via `resolveOrProvisionAutoManagedTarget`, binds `managed-<id>` into `missions.tags`
  -- (`placement_kind = 'managed_vm'`), and reuses that bound ready VM on subsequent turns.
  let (_, _) ← sendReq "DELETE" "/api/managed-machines/bob-boat-ext" bobTok ""
  let .ok () ← upsertMission store {
    id := "m-bob-automanaged-1", title := "Bob Auto-Managed Turn", status := "awaiting_user",
    backend := "opencode", modelOverride := "", updatedAt := formatEpochIso8601Utc nowSec,
    workingDirectory := "", ownerUserId := bobId, placementKind := "managed_vm",
    tagsJson := "[\"remote-node:auto-managed:leanci:small\"]"
  } | return (← fail "seed m-bob-automanaged-1 failed")
  let autoRes ← resolveOrProvisionAutoManagedTarget app
    { userId := bobId, username := "bob", role := "member" }
    "m-bob-automanaged-1" bobId "" "auto-managed:leanci:small"
    (.obj #[("managed_ttl_minutes", .nat 10)]) nowSec
  let (resolvedTarget1, rentedVmId1) ← match autoRes with
    | .ok pair => pure pair
    | .error (stCode, errBody) => return (← fail s!"resolveOrProvisionAutoManagedTarget failed: {stCode}:{errBody}")
  if rentedVmId1.isEmpty || !resolvedTarget1.startsWith "managed-" then
    return (← fail s!"expected freshly rented managed-<id>, got target={resolvedTarget1} vm={rentedVmId1}")
  let provisionedVmId := rentedVmId1
  discard <| updateMissionBoundManagedNode store "m-bob-automanaged-1" resolvedTarget1 (formatEpochIso8601Utc nowSec)
  let resolvedAfterBind ← resolveMissionRemoteNode? store (some mStore) "m-bob-automanaged-1"
  let some (provVmRow, _) ← getManagedMachine? mStore provisionedVmId
    | return (← fail s!"provisioned VM {provisionedVmId} missing from managed_machines")
  -- Second call on the same mission with `"auto-managed:leanci:small"` reuses the ready VM (`rentedVmId2 = ""`)!
  let autoResReuse ← resolveOrProvisionAutoManagedTarget app
    { userId := bobId, username := "bob", role := "member" }
    "m-bob-automanaged-1" bobId "" "auto-managed:leanci:small"
    (.obj #[("managed_ttl_minutes", .nat 10)]) nowSec
  let (reusedTarget, rentedVmId2) ← match autoResReuse with
    | .ok pair => pure pair
    | .error (stCode, errBody) => return (← fail s!"resolveOrProvisionAutoManagedTarget reuse failed: {stCode}:{errBody}")
  if resolvedAfterBind != some resolvedTarget1 ||
     provVmRow.ownerUserId != bobId || provVmRow.ownerMission != "m-bob-automanaged-1" ||
     provVmRow.provider != "leanci" || provVmRow.size != "small" || provVmRow.status != "ready" ||
     reusedTarget != resolvedTarget1 || !rentedVmId2.isEmpty then
    return (← fail s!"auto-managed provision/bind/reuse mismatch: bound={reprStr resolvedAfterBind} target={resolvedTarget1} reused={reusedTarget}:{rentedVmId2}")
  let (delAutoVmSt, _, _) ← sendReq "DELETE" s!"/api/managed-machines/{provisionedVmId}" bobTok ""
  if delAutoVmSt != 200 then
    return (← fail s!"cleanup provisioned auto-managed VM failed: {delAutoVmSt}")
  -- HTTP `POST /api/control/missions` with `remoteSup?` set, `remote_node_id: "auto-managed:leanci:small"` and a prompt:
  -- when launch preflight fails (`REMOTE_AUTH_REQUIRED`, `400`), Core rejects BEFORE inserting a mission or renting any VM (`FLT-14`)!
  let .ok beforeAutoRollbackRows ← execParamQuery mStore.db
      "SELECT COUNT(*) FROM managed_machines WHERE owner_user_id=?1 AND phase_code<>3;" #[bobId]
    | return (← fail "query beforeAutoRollbackRows failed")
  let beforeAutoRollbackCnt := ((beforeAutoRollbackRows[1]?.bind (·[0]?)).bind String.toNat?).getD 99
  let remSupMu ← newRemoteJobSupervisor app.cfg.jwtSecret false
  let appWithSup : CoreAppState := { app with remoteSup? := some remSupMu }
  let rawAutoCreate :=
    (s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bobTok}\r\n" ++
     "Content-Type: application/json\r\nContent-Length: 109\r\n\r\n" ++
     "{\"title\":\"Bob Auto Rollback\",\"backend\":\"opencode\",\"remote_node_id\":\"auto-managed:leanci:small\",\"prompt\":\"hi\"}").toUTF8
  let .ok autoCreateReq := parseRequest rawAutoCreate none
    | return (← fail "parse autoCreateReq failed")
  let prevMuPubUrl ← IO.getEnv "SANDBOXED_PUBLIC_URL"
  let prevMuProxyUrl ← IO.getEnv "SANDBOXED_PROXY_PUBLIC_URL"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_PUBLIC_URL"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_PROXY_PUBLIC_URL"
  let autoCreateResp ← try
    let .ok resp ← dispatchCoreRequest appWithSup autoCreateReq nowSec
      | return (← fail "dispatch autoCreateReq failed")
    pure resp
  finally
    match prevMuPubUrl with
    | some v => OrbBin.PosixExt.setenvVar "SANDBOXED_PUBLIC_URL" v
    | none => pure ()
    match prevMuProxyUrl with
    | some v => OrbBin.PosixExt.setenvVar "SANDBOXED_PROXY_PUBLIC_URL" v
    | none => pure ()
  let .ok leakedAutoRows ← execParamQuery mStore.db
      "SELECT COUNT(*) FROM managed_machines WHERE owner_user_id=?1 AND phase_code<>3;" #[bobId]
    | return (← fail "query leakedAutoRows failed")
  let leakedAutoCnt := ((leakedAutoRows[1]?.bind (·[0]?)).bind String.toNat?).getD 99
  let autoCreateBody := (String.fromUTF8? autoCreateResp.body).getD ""
  if autoCreateResp.status != 400 || !autoCreateBody.contains "REMOTE_AUTH_REQUIRED" || leakedAutoCnt != beforeAutoRollbackCnt then
    return (← fail s!"auto-managed HTTP create preflight leaked VM or wrong status: st={autoCreateResp.status} body={autoCreateBody} before={beforeAutoRollbackCnt} after={leakedAutoCnt}")

  checkTelemetryAndLegacy muTs muRoot store mStore fail nowSec telSink app (@sendReq) adminTok aliceId bobId bobTok aliceTok alMisId

private def checkTelemetryAndLegacy
    (muTs : Nat)
    (muRoot : String)
    (store : CoreStore)
    (mStore : ManagedComputeStore)
    (fail : String → IO UInt32)
    (nowSec : UInt64)
    (telSink : TelemetrySink)
    (app : CoreAppState)
    (sendReq : String → String → String → String → optParam String "" → optParam String "application/json" → IO (Nat × String × Array (String × String)))
    (adminTok : String)
    (aliceId : String)
    (bobId : String)
    (bobTok : String)
    (aliceTok : String)
    (alMisId : String) : IO UInt32 := do
  -- 7. Multi-user Opt-In Usage Telemetry & Speaker-Attributed Voice Relay (`/api/usage-telemetry/*`, `/api/voice/transcribe`)
  -- 7a. `scrubSecrets` covers API keys, hub tokens, GitHub tokens, Bearer headers, and password pairs without mangling prose
  if scrubSecrets "use sk-ant-api03-AbCdEfGhIjKlMnOpQrStUv to call" != "use [REDACTED] to call" ||
     scrubSecrets "token tl_live_0123456789abcdef please" != "token [REDACTED] please" ||
     scrubSecrets "curl -H 'Authorization: Bearer abc.def-ghi_jklmnopqrstu'" != "curl -H 'Authorization: Bearer [REDACTED]'" ||
     scrubSecrets "password: hunter2hunter2" != "password: [REDACTED]" ||
     scrubSecrets "fix the token refresh bug in auth.rs" != "fix the token refresh bug in auth.rs" then
    return (← fail "scrubSecrets fixture regression")

  -- 7b. Non-admin `member` (`alice`) cannot mutate `PUT /api/usage-telemetry/config` (`403`), and `community` namespace is rejected (`400`)
  let (alTelCfgSt, _, _) ← sendReq "PUT" "/api/usage-telemetry/config" aliceTok
    "{\"enabled\":true,\"namespace\":\"th0rgal\",\"token\":\"tl_live_evil\"}"
  let (badNsSt, _, _) ← sendReq "PUT" "/api/usage-telemetry/config" adminTok
    "{\"enabled\":true,\"namespace\":\"community\",\"token\":\"tl_live_0123456789abcdef\"}"
  if alTelCfgSt != 403 || badNsSt != 400 then
    return (← fail s!"telemetry config RBAC/namespace guard failed: alCfg={alTelCfgSt} badNs={badNsSt}")

  -- 7c. Admin configures loopback hub (`prompts_enabled=true`), token is encrypted at rest and never returned in `GET /api/usage-telemetry`
  let .ok (mockHubFd, mockHubPort) ← tcpListen "127.0.0.1" 0 8
    | return (← fail "tcpListen mock telemetry hub failed")
  let hubCfgBody :=
    s!"\{\"enabled\":true,\"prompts_enabled\":true,\"hub_url\":\"http://127.0.0.1:{mockHubPort}\",\"namespace\":\"th0rgal\",\"token\":\"tl_live_secret_hub_token_1234\"}"
  let (admTelCfgSt, admTelCfgBody, _) ← sendReq "PUT" "/api/usage-telemetry/config" adminTok hubCfgBody
  let (getTelSt, getTelBody, _) ← sendReq "GET" "/api/usage-telemetry" aliceTok ""
  let rawSavedTelCfg ← try IO.FS.readFile (System.FilePath.mk store.rootDir / "telemetry_config.json") catch _ => pure ""
  if admTelCfgSt != 200 || getTelSt != 200 ||
     (admTelCfgBody.splitOn "\"active\":true").length < 2 ||
     (getTelBody.splitOn "tl_live_secret_hub_token_1234").length != 1 ||
     (rawSavedTelCfg.splitOn "tl_live_secret_hub_token_1234").length != 1 ||
     (rawSavedTelCfg.splitOn "\"v1:").length < 2 then
    discard <| closeFd mockHubFd
    return (← fail s!"telemetry config encryption/redaction failed: put={admTelCfgSt}:{admTelCfgBody} saved={rawSavedTelCfg}")

  -- 7d. `alice` sends a client event attempting to spoof `"username":"admin"` and `"user_id":"spoof"`:
  --     Core strips the spoofed fields and stamps authoritative `"username":"alice"` + `"user_id":aliceId`!
  --     Also `alice` (`member`) sending `POST /api/control/message` MUST NOT emit `orb.prompt.v1`, whereas `admin` DOES!
  let (alEvPostSt, alEvPostBody, _) ← sendReq "POST" "/api/usage-telemetry/events" aliceTok
    "{\"events\":[{\"schema\":\"orb.page.v1\",\"event_id\":\"evt-al-1\",\"client\":\"desktop\",\"screen\":\"mission\",\"surface\":\"screen\",\"dwell_ms\":1200,\"username\":\"admin\",\"user_id\":\"spoof-admin\",\"secret\":\"drop-me\"}]}"
  let (admEvPostSt, _, _) ← sendReq "POST" "/api/usage-telemetry/events" adminTok
    "{\"events\":[{\"schema\":\"orb.action.v1\",\"event_id\":\"evt-adm-1\",\"client\":\"ios\",\"action\":\"fork\",\"count\":1}]}"
  let (alicePromptSt, _, _) ← sendReq "POST" "/api/control/message" aliceTok
    s!"\{\"mission_id\":{jsonEscape alMisId},\"spawn_harness\":false,\"content\":\"Alice private prompt sk-ant-api03-AbCdEfGhIjKlMnOpQrStUv\"}"
  let (adminPromptSt, _, _) ← sendReq "POST" "/api/control/message" adminTok
    "{\"mission_id\":\"m-legacy-boot\",\"spawn_harness\":false,\"content\":\"Admin prompt with token tl_live_9999888877776666\"}"
  if alicePromptSt != 200 || adminPromptSt != 200 || alEvPostSt != 202 || admEvPostSt != 202 || (alEvPostBody.splitOn "\"accepted\":1").length < 2 then
    discard <| closeFd mockHubFd
    return (← fail s!"POST /api/usage-telemetry/events failed: al={alEvPostSt}:{alEvPostBody} adm={admEvPostSt}")

  let findHdr (hdrs : Array (String × String)) (name : String) : String :=
    ((hdrs.find? fun (k, _) => k.toLower == name.toLower).map (·.2)).getD ""
  let hubServerTask ← IO.asTask (prio := .dedicated) do
    match ← tcpAcceptPoll mockHubFd 5000 with
    | .error _ => return ""
    | .ok cfd =>
      let reqRes ← readCoreHttpRequestFromFd cfd 5000
      let respBytes := encodeCoreHttpResponse (jsonResponse 200 "{\"accepted\":3}")
      discard <| writeAll cfd respBytes false
      discard <| closeFd cfd
      match reqRes with
      | .error _ => return ""
      | .ok r =>
        let authH := findHdr r.headers "authorization"
        let bStr := (String.fromUTF8? r.bodySlice.toByteArray).getD ""
        return s!"{r.path}\n{authH}\n{bStr}"
  let flushRes ← flushTelemetryOnce telSink nowSec
  let hubWire := match hubServerTask.get with
    | .ok s => s
    | .error _ => ""
  discard <| closeFd mockHubFd
  let flushedCount := match flushRes with
    | .ok n => n
    | .error _ => 0
  if flushedCount != 3 ||
     (hubWire.splitOn "/v2/ns/th0rgal/ingest").length < 2 ||
     (hubWire.splitOn "Bearer tl_live_secret_hub_token_1234").length < 2 ||
     (hubWire.splitOn "\"username\":\"alice\"").length < 2 ||
     (hubWire.splitOn s!"\"user_id\":{jsonEscape aliceId}").length < 2 ||
     (hubWire.splitOn "spoof-admin").length != 1 ||
     (hubWire.splitOn "drop-me").length != 1 ||
     (hubWire.splitOn "\"quick_close\":true").length < 2 ||
     (hubWire.splitOn "Alice private prompt").length != 1 ||
     (hubWire.splitOn "Admin prompt with token [REDACTED]").length < 2 then
    return (← fail s!"telemetry hub flush attribution/privacy mismatch: res={reprStr flushRes} wire={hubWire}")

  -- 7d.2. `observeControlTurnFinished` emits `orb.turn.v1` with `resent=false` on the first turn,
  --       and `resent=true` when the identical prompt is sent again on the same mission!
  observeControlTurnFinished telSink "m-legacy-boot" {
    harness := "claudecode"
    model? := some "claude-opus-5-5"
    inputTokens? := some 1200
    outputTokens? := some 300
    cacheReadTokens? := some 800
    costCents := 7
    interrupted := false
  } none none nowSec
  -- Resend the exact same prompt on `m-legacy-boot` and finish with `interrupted=true`
  let _ ← sendReq "POST" "/api/control/message" adminTok
    "{\"mission_id\":\"m-legacy-boot\",\"spawn_harness\":false,\"content\":\"Admin prompt with token tl_live_9999888877776666\"}"
  observeControlTurnFinished telSink "m-legacy-boot" {
    harness := "claudecode"
    model? := some "claude-opus-5-5"
    costCents := 3
    interrupted := true
  } none none nowSec
  let turnEvents ← telSink.mu.atomically do
    let q ← get
    set { q with events := #[], blobs := #[] }
    return q.events
  if turnEvents.size != 3 then
    return (← fail s!"expected 3 telemetry events (turn1, prompt2, turn2), got {turnEvents.size}: {reprStr turnEvents}")
  let turn1 := turnEvents[0]!
  let turn2 := turnEvents[2]!
  if turn1.fieldStr? "schema" != some "orb.turn.v1" ||
     turn1.fieldStr? "client" != some "core" ||
     turn1.fieldStr? "harness" != some "claudecode" ||
     turn1.fieldStr? "model" != some "claude-opus-5-5" ||
     turn1.fieldStr? "session_id" != some "m-legacy-boot" ||
     turn1.fieldUInt64? "input_tokens" != some 1200 ||
     turn1.fieldUInt64? "output_tokens" != some 300 ||
     turn1.fieldUInt64? "cache_read_tokens" != some 800 ||
     turn1.fieldUInt64? "cost_cents" != some 7 ||
     turn1.fieldBool? "interrupted" != some false ||
     turn1.fieldBool? "resent" != some false ||
     (turn1.fieldUInt64? "latency_ms").isNone ||
     turn2.fieldStr? "schema" != some "orb.turn.v1" ||
     turn2.fieldBool? "interrupted" != some true ||
     turn2.fieldBool? "resent" != some true ||
     (turn2.fieldUInt64? "latency_ms").isNone then
    return (← fail s!"orb.turn.v1 emission/resent mismatch: turn1={OrbBin.Json.renderCompact turn1} turn2={OrbBin.Json.renderCompact turn2}")

  -- 7e. `POST /api/voice/transcribe?language=fr` validates WAV and stamps `X-Spark-Speaker-Id: bob` + `X-Orb-Username: bob` + `X-Orb-User-Id`
  let .ok (mockAsrFd, mockAsrPort) ← tcpListen "127.0.0.1" 0 8
    | return (← fail "tcpListen mock ASR failed")
  let appVoice : CoreAppState := { app with voiceEndpointOverride? := some s!"http://127.0.0.1:{mockAsrPort}/v1/audio/transcriptions" }
  let mkValidWav (pcmLen : Nat) : ByteArray := Id.run do
    let total := 44 + pcmLen
    let pushU16 (acc : ByteArray) (v : Nat) : ByteArray :=
      acc.push (v &&& 0xFF).toUInt8 |>.push ((v >>> 8) &&& 0xFF).toUInt8
    let pushU32 (acc : ByteArray) (v : Nat) : ByteArray :=
      acc.push (v &&& 0xFF).toUInt8 |>.push ((v >>> 8) &&& 0xFF).toUInt8
         |>.push ((v >>> 16) &&& 0xFF).toUInt8 |>.push ((v >>> 24) &&& 0xFF).toUInt8
    let mut b := "RIFF".toUTF8
    b := pushU32 b (total - 8)
    b := b ++ "WAVEfmt ".toUTF8
    b := pushU32 b 16
    b := pushU16 b 1
    b := pushU16 b 1
    b := pushU32 b 16000
    b := pushU32 b 32000
    b := pushU16 b 2
    b := pushU16 b 16
    b := b ++ "data".toUTF8
    b := pushU32 b pcmLen
    for _ in [0:pcmLen] do
      b := b.push 0
    return b
  let validWav := mkValidWav 3200
  -- Reject bad WAV (`400`) and unsupported language (`400`) before hitting upstream
  let (badLangSt, _, _) ← sendReq "POST" "/api/voice/transcribe?language=zz" bobTok "RIFF"
  let (badWavSt, _, _) ← sendReq "POST" "/api/voice/transcribe?language=fr" bobTok "not-a-wav"
  if badLangSt != 400 || badWavSt != 400 then
    discard <| closeFd mockAsrFd
    return (← fail s!"voice validation failed: lang={badLangSt} wav={badWavSt}")

  let asrServerTask ← IO.asTask (prio := .dedicated) do
    match ← tcpAcceptPoll mockAsrFd 5000 with
    | .error _ => return ""
    | .ok cfd =>
      let reqRes ← readCoreHttpRequestFromFd cfd 5000
      let respBytes := encodeCoreHttpResponse (jsonResponse 200 "{\"text\":\"  bonjour de bob  \"}")
      discard <| writeAll cfd respBytes false
      discard <| closeFd cfd
      match reqRes with
      | .error _ => return ""
      | .ok r =>
        let spk := findHdr r.headers "x-spark-speaker-id"
        let src := findHdr r.headers "x-spark-audio-source"
        let uHdr := findHdr r.headers "x-orb-username"
        let uidHdr := findHdr r.headers "x-orb-user-id"
        let prefixStr := (String.fromUTF8? (r.bodySlice.toByteArray.extract 0 (Nat.min 512 r.bodySlice.len))).getD ""
        return s!"spk={spk}|src={src}|u={uHdr}|uid={uidHdr}|body={prefixStr}"
  let voiceHead :=
    s!"POST /api/voice/transcribe?language=fr HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bobTok}\r\nContent-Type: audio/wav\r\nContent-Length: {validWav.size}\r\n\r\n".toUTF8
  let .ok voiceReq := parseRequest (voiceHead ++ validWav) none
    | do discard <| closeFd mockAsrFd; return (← fail "parse voice request failed")
  let .ok voiceResp ← dispatchCoreRequest appVoice voiceReq nowSec
    | do discard <| closeFd mockAsrFd; return (← fail "dispatch voice request failed")
  let voiceRespBody := (String.fromUTF8? voiceResp.body).getD ""
  let asrWire := match asrServerTask.get with
    | .ok s => s
    | .error _ => ""
  discard <| closeFd mockAsrFd
  if voiceResp.status != 200 ||
     (voiceRespBody.splitOn "\"text\":\"bonjour de bob\"").length < 2 ||
     (voiceRespBody.splitOn "\"provider\":\"spark\"").length < 2 ||
     (asrWire.splitOn "spk=bob|src=orb-voice|u=bob|").length < 2 ||
     (asrWire.splitOn s!"uid={bobId}|").length < 2 ||
     (asrWire.splitOn "name=\"speaker_id\"\r\n\r\nbob").length < 2 then
    return (← fail s!"voice speaker attribution relay mismatch: st={voiceResp.status} resp={voiceRespBody} wire={asrWire}")

  closeManagedComputeStore mStore
  closeCoreStore store
  discard <| (IO.FS.removeDirAll muRoot).toBaseIO

  -- 8. Legacy single-tenant DB layout (`missions/missions-prod.db`, `mission_runs.run_id` PK, `not_before` TEXT) + `sdNotifyRaw` safety
  let legRoot := s!"/tmp/orb_legacy_compat_{muTs}"
  discard <| (IO.FS.removeDirAll legRoot).toBaseIO
  IO.FS.createDirAll (System.FilePath.mk s!"{legRoot}/missions")
  IO.FS.writeFile (System.FilePath.mk s!"{legRoot}/missions.db") ""
  let legMissionsPath := s!"{legRoot}/missions/missions-prod.db"
  let legAskPath := s!"{legRoot}/missions/ask.db"
  let legacySeedSchema :=
    "CREATE TABLE IF NOT EXISTS missions (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'awaiting_user', backend TEXT NOT NULL DEFAULT 'codex', working_directory TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', not_before TEXT);" ++
    "CREATE TABLE IF NOT EXISTS mission_runs (run_id TEXT PRIMARY KEY NOT NULL, mission_id TEXT NOT NULL, generation INTEGER NOT NULL, execution_state TEXT NOT NULL, started_at TEXT NOT NULL);" ++
    "INSERT INTO missions(id,title,status,backend,working_directory,updated_at,not_before) VALUES('m-leg-prod','Legacy Prod Mission','awaiting_user','opencode','/tmp','2026-11-06T00:00:00Z','2026-11-06T01:00:00Z');" ++
    "INSERT INTO mission_runs(run_id,mission_id,generation,execution_state,started_at) VALUES('run-leg-0','m-leg-prod',1,'terminal','2026-11-06T00:05:00Z');"
  let .ok preM ← openSqliteDb legMissionsPath legacySeedSchema #[]
    | do discard <| (IO.FS.removeDirAll legRoot).toBaseIO; IO.eprintln "[orb-core-test] FAIL: open legacy missions-prod.db failed"; return 1
  sqliteCloseRaw preM.handle
  let .ok preA ← openSqliteDb legAskPath askSchemaSql #[]
    | do discard <| (IO.FS.removeDirAll legRoot).toBaseIO; IO.eprintln "[orb-core-test] FAIL: open legacy missions/ask.db failed"; return 1
  sqliteCloseRaw preA.handle
  let legOpenRes ← openCoreStore legRoot 0 "prod"
  let .ok legStore := legOpenRes
    | do
      let errStr := match legOpenRes with | .error e => e | .ok _ => ""
      discard <| (IO.FS.removeDirAll legRoot).toBaseIO
      IO.eprintln s!"[orb-core-test] FAIL: openCoreStore on legacy layout failed: {errStr}"
      return 1
  let .ok () ← ensureQueueContSchema legStore
    | do closeCoreStore legStore; discard <| (IO.FS.removeDirAll legRoot).toBaseIO; IO.eprintln "[orb-core-test] FAIL: ensureQueueContSchema on legacy layout failed"; return 1
  let backfilledRows ← execParamQuery legStore.missionsDb
    "SELECT id, updated_at FROM mission_runs WHERE run_id='run-leg-0';" #[]
  let bfId := match backfilledRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let bfUpd := match backfilledRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let beginLeg ← beginMissionRun legStore "m-leg-prod" "run-leg-2" "2026-11-09T19:00:00Z" 1
  let detLeg ← missionDetailJson legStore "m-leg-prod" none ""
  let sdEmpty ← sdNotifyRaw "" "READY=1\n"
  let sdMissing ← sdNotifyRaw s!"{legRoot}/nonexistent_notify.sock" "WATCHDOG=1\n"
  closeCoreStore legStore
  discard <| (IO.FS.removeDirAll legRoot).toBaseIO
  let detStr := match detLeg with | .ok (some s) => s | _ => ""
  if legStore.missionsDb.path != legMissionsPath ||
     legStore.askDb.path != legAskPath ||
     bfId != "run-leg-0" || bfUpd != "2026-11-06T00:05:00Z" ||
     !beginLeg.isOk ||
     (detStr.splitOn "\"id\":\"m-leg-prod\"").length < 2 ||
     sdEmpty != 0 || sdMissing != 0 then
    IO.eprintln s!"[orb-core-test] FAIL: legacy layout/sd_notify regression: mPath={legStore.missionsDb.path} aPath={legStore.askDb.path} bf={bfId}/{bfUpd} begin={reprStr beginLeg} sd={sdEmpty}/{sdMissing}"
    return 1

  return 0

end

def runZeroWaitPerfAndSyncTests (prodValid : CoreConfig) : IO UInt32 := do
  let ts ← IO.monoNanosNow
  let zwRoot := s!"/tmp/orb-core-zerowait-{ts}"
  let cleanup : IO Unit := do discard <| (IO.FS.removeDirAll zwRoot).toBaseIO
  let .ok store ← openCoreStore zwRoot
    | do cleanup; IO.eprintln "[orb-core-test] FAIL: openCoreStore in runZeroWaitPerfAndSyncTests"; return 1
  let .ok () ← ensureQueueContSchema store
    | do closeCoreStore store; cleanup; IO.eprintln "[orb-core-test] FAIL: ensureQueueContSchema in runZeroWaitPerfAndSyncTests"; return 1
  let nowSec ← coreEpochSec
  let seedAdmins := #[("admin", prodValid.dashboardPassword), ("alice", "alice-zw-pass-1234")]
  let bootAdminId ← match ← bootstrapUsersAndBackfill store seedAdmins s!"{nowSec}" with
    | .ok aid => pure aid
    | .error _ => pure ""
  let managedRef ← IO.mkRef ({} : ManagedFleetState)
  let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
  let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
  let seqRef ← IO.mkRef (1 : UInt64)
  let app : CoreAppState := {
    cfg := { prodValid with workingDir := zwRoot, usersJson := "" }
    store := store
    searchIdx? := none
    managedRef := managedRef
    chainsRef := chainsRef
    proxyCooldownsRef := cooldownsRef
    seqRef := seqRef
    bootstrapAdminId := bootAdminId
  }
  let fail (msg : String) : IO UInt32 := do
    closeCoreStore store
    cleanup
    IO.eprintln s!"[orb-core-test] FAIL (zero-wait): {msg}"
    return 1

  let sendReqHdr (method target tok body : String) (extraHdrLines : String := "") : IO (Nat × ByteArray × Array (String × String)) := do
    let authHdr := if tok.isEmpty then "" else s!"Authorization: Bearer {tok}\r\n"
    let raw :=
      if body.isEmpty then
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}{extraHdrLines}\r\n"
      else
        s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n{authHdr}{extraHdrLines}Content-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    match parseRequest raw.toUTF8 none with
    | .error e => return (0, s!"parse_err:{e}".toUTF8, #[])
    | .ok req =>
      match ← dispatchCoreRequest app req nowSec with
      | .error _ => return (0, "dispatch_err".toUTF8, #[])
      | .ok resp => return (resp.status, resp.body, resp.extraHdrs)

  let (_, admBody, _) ← sendReqHdr "POST" "/api/auth/login" "" s!"\{\"username\":\"admin\",\"password\":{jsonEscape prodValid.dashboardPassword}}"
  let adminTok := (((OrbBin.Json.parse (String.fromUTF8? admBody |>.getD "")).toOption.getD (.obj #[])) |>.fieldStr? "token").getD ""
  let (_, cBobBody, _) ← sendReqHdr "POST" "/api/admin/users" adminTok "{\"username\":\"bob\",\"password\":\"bob-zw-pass-987654\",\"role\":\"member\"}"
  let bobId := (((OrbBin.Json.parse (String.fromUTF8? cBobBody |>.getD "")).toOption.getD (.obj #[])) |>.fieldStr? "id").getD ""
  let (_, bobLogBody, _) ← sendReqHdr "POST" "/api/auth/login" "" "{\"username\":\"bob\",\"password\":\"bob-zw-pass-987654\"}"
  let bobTok := (((OrbBin.Json.parse (String.fromUTF8? bobLogBody |>.getD "")).toOption.getD (.obj #[])) |>.fieldStr? "token").getD ""
  if adminTok.isEmpty || bobId.isEmpty || bobTok.isEmpty then
    return (← fail "login setup failed")

  -- 1. Seed missions across projects & timestamps + archived mission, and verify SQL filtering on `/api/control/missions`
  let .ok () ← upsertMission store {
    id := "m-zw-fast-old", title := "Fast Old", status := "completed", backend := "codex",
    modelOverride := "", modelEffort := "", workingDirectory := zwRoot, project := "proj-fast",
    updatedAt := "1700000100", totalCostCents := 5, ownerUserId := bootAdminId
  } | return (← fail "upsert m-zw-fast-old")
  let .ok () ← upsertMission store {
    id := "m-zw-fast-new", title := "Fast New", status := "active", backend := "codex",
    modelOverride := "", modelEffort := "", workingDirectory := zwRoot, project := "proj-fast",
    updatedAt := "1700000500", totalCostCents := 10, ownerUserId := bootAdminId
  } | return (← fail "upsert m-zw-fast-new")
  let .ok () ← upsertMission store {
    id := "m-zw-fast-ack", title := "Fast Archived", status := "acknowledged", backend := "codex",
    modelOverride := "", modelEffort := "", workingDirectory := zwRoot, project := "proj-fast",
    updatedAt := "1700000600", totalCostCents := 1, ownerUserId := bootAdminId
  } | return (← fail "upsert m-zw-fast-ack")
  let .ok () ← upsertMission store {
    id := "m-zw-other", title := "Other Project", status := "awaiting_user", backend := "codex",
    modelOverride := "", modelEffort := "", workingDirectory := zwRoot, project := "proj-other",
    updatedAt := "2026-11-11T08:00:00Z", totalCostCents := 2, ownerUserId := bootAdminId
  } | return (← fail "upsert m-zw-other")
  let .ok () ← upsertMission store {
    id := "m-zw-bob", title := "Bob Private", status := "awaiting_user", backend := "opencode",
    modelOverride := "", modelEffort := "", workingDirectory := zwRoot, project := s!"{bobId}:proj-fast",
    updatedAt := "1700000700", totalCostCents := 0, ownerUserId := bobId
  } | return (← fail "upsert m-zw-bob")

  let (pSt, pBytes, _) ← sendReqHdr "GET" "/api/control/missions?project=proj-fast" adminTok ""
  let pStr := String.fromUTF8? pBytes |>.getD ""
  let (paSt, paBytes, _) ← sendReqHdr "GET" "/api/control/missions?project=proj-fast&all=true" adminTok ""
  let paStr := String.fromUTF8? paBytes |>.getD ""
  let (akSt, akBytes, _) ← sendReqHdr "GET" "/api/control/missions?status=acknowledged" adminTok ""
  let akStr := String.fromUTF8? akBytes |>.getD ""
  let (dSt, dBytes, _) ← sendReqHdr "GET" "/api/control/missions?updated_since=1700000400" adminTok ""
  let dStr := String.fromUTF8? dBytes |>.getD ""
  let (limSt, limBytes, _) ← sendReqHdr "GET" "/api/control/missions?limit=1&all=true" adminTok ""
  let limStr := String.fromUTF8? limBytes |>.getD ""
  let (dLimSt, dLimBytes, _) ← sendReqHdr "GET" "/api/control/missions?limit=1&all=true&updated_since=1700000400" adminTok ""
  let dLimStr := String.fromUTF8? dLimBytes |>.getD ""
  let (badSinceSt, badSinceBytes, _) ← sendReqHdr "GET" "/api/control/missions?all=true&updated_since=not-a-timestamp" adminTok ""
  let badSinceStr := String.fromUTF8? badSinceBytes |>.getD ""
  let (bSt, bBytes, _) ← sendReqHdr "GET" "/api/control/missions?project=proj-fast" bobTok ""
  let bStr := String.fromUTF8? bBytes |>.getD ""
  if pSt != 200 || (pStr.splitOn "\"m-zw-fast-new\"").length != 2 || (pStr.splitOn "\"m-zw-fast-old\"").length != 2 ||
     (pStr.splitOn "\"m-zw-fast-ack\"").length != 1 || (pStr.splitOn "\"m-zw-other\"").length != 1 ||
     (pStr.splitOn "\"project\":\"proj-fast\"").length < 3 ||
     paSt != 200 || (paStr.splitOn "\"m-zw-fast-ack\"").length != 2 || (paStr.splitOn "\"m-zw-fast-new\"").length != 2 ||
     akSt != 200 || (akStr.splitOn "\"m-zw-fast-ack\"").length != 2 || (akStr.splitOn "\"m-zw-fast-new\"").length != 1 ||
     dSt != 200 || (dStr.splitOn "\"m-zw-fast-old\"").length != 1 || (dStr.splitOn "\"m-zw-fast-new\"").length != 2 ||
     (dStr.splitOn "\"m-zw-fast-ack\"").length != 1 || (dStr.splitOn "\"m-zw-other\"").length != 2 ||
     limSt != 200 || (limStr.splitOn "\"m-zw-other\"").length != 2 || (limStr.splitOn "\"m-zw-fast-new\"").length != 1 ||
     dLimSt != 200 || (dLimStr.splitOn "\"m-zw-other\"").length != 2 || (dLimStr.splitOn "\"m-zw-fast-ack\"").length != 2 ||
     (dLimStr.splitOn "\"m-zw-fast-new\"").length != 2 || (dLimStr.splitOn "\"m-zw-fast-old\"").length != 1 ||
     (dLimStr.splitOn "\"m-zw-bob\"").length != 1 ||
     badSinceSt != 200 || badSinceStr.trimAscii.toString != "[]" ||
     bSt != 200 || (bStr.splitOn "\"m-zw-bob\"").length != 2 || (bStr.splitOn "\"m-zw-fast-new\"").length != 1 ||
     (bStr.splitOn "\"project\":\"proj-fast\"").length != 2 then
    return (← fail s!"missions SQL filter regression: p={pStr} pa={paStr} ak={akStr} d={dStr} lim={limStr} dLim={dLimStr} bad={badSinceStr} b={bStr}")

  -- 2. Seed spine messages + 25 tool events (with 10 KB tool_result) & verify SQL pre-LIMIT `types`, `view=transcript`, `max_payload`, `/snapshot`, `/open`, and `gzip`!
  let _ ← appendMissionEvent store "m-zw-fast-new" "user_message" "{\"id\":\"u-1\",\"content\":\"Explain zero-wait caching\"}" "2026-11-11T07:00:01Z"
  let _ ← appendMissionEvent store "m-zw-fast-new" "assistant_message" "{\"id\":\"a-1\",\"content\":\"Settled answer from spine\",\"success\":true}" "2026-11-11T07:00:02Z"
  let bigOut := String.ofList (List.replicate 10000 'Z')
  for k in [0:25] do
    let _ ← appendMissionEvent store "m-zw-fast-new" "tool_result"
      s!"\{\"id\":\"tr-{k}\",\"tool_call_id\":\"call-{k}\",\"tool_name\":\"bash\",\"result\":{jsonEscape (if k == 24 then bigOut else s!"out-{k}")},\"success\":true}"
      "2026-11-11T07:00:03Z"
  let _ ← enqueueStructuredFollowup store "core" "q-zw-1" "m-zw-fast-new" "next follow-up" "desktop" s!"{nowSec}"

  let (tySt, tyBytes, _) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/events?types=user_message&limit=5" adminTok ""
  let tyStr := String.fromUTF8? tyBytes |>.getD ""
  let (vwSt, vwBytes, _) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/events?view=transcript&limit=5" adminTok ""
  let vwStr := String.fromUTF8? vwBytes |>.getD ""
  let (trSt, trBytes, _) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/events?limit=2&max_payload=256" adminTok ""
  let trStr := String.fromUTF8? trBytes |>.getD ""
  let (snSt, snBytes, _) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/snapshot?profile=presentation" adminTok ""
  let snStr := String.fromUTF8? snBytes |>.getD ""
  let (opSt, opGzBytes, opHdrs) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/open?limit=5&max_payload=512&spine_limit=10" adminTok "" "Accept-Encoding: gzip\r\n"
  let hasGzHdr := opHdrs.any (fun (k, v) => k.toLower == "content-encoding" && v == "gzip")
  let opPlainBytes := match gunzipBounded opGzBytes 1048576 with | .ok b => b | .error _ => ByteArray.empty
  let opStr := String.fromUTF8? opPlainBytes |>.getD ""
  let (opTruncSt, opTruncBytes, _) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/open?limit=5&max_payload=512&spine_limit=1" adminTok ""
  let opTruncStr := String.fromUTF8? opTruncBytes |>.getD ""
  discard <| execParamQuery store.missionsDb
    "UPDATE missions SET history_json='[{\"content\":\"history-sentinel\"}]' WHERE id='m-zw-fast-new';" #[]
  for suffix in #["", "/open?since_seq=2"] do
    let path := "/api/control/missions/m-zw-fast-new" ++ suffix
    let fullPath := if suffix.isEmpty then path else path ++ "&include_history=true"
    let (fullStatus, fullBytes, _) ← sendReqHdr "GET" fullPath adminTok ""
    let lightPath := if suffix.isEmpty then path ++ "?include_history=false" else path
    let (lightStatus, lightBytes, _) ← sendReqHdr "GET" lightPath adminTok ""
    let full := (String.fromUTF8? fullBytes).getD ""
    let light := (String.fromUTF8? lightBytes).getD ""
    if fullStatus != 200 || lightStatus != 200 || (full.splitOn "history-sentinel").length != 2 ||
        (light.splitOn "\"history\":").length != 1 || lightBytes.size >= fullBytes.size then
      return (← fail "mission metadata read must omit history without changing the full response")
  let (bobOpSt, _, _) ← sendReqHdr "GET" "/api/control/missions/m-zw-fast-new/open" bobTok ""
  if tySt != 200 || (tyStr.splitOn "Explain zero-wait caching").length != 2 ||
     vwSt != 200 || (vwStr.splitOn "Explain zero-wait caching").length != 2 || (vwStr.splitOn "Settled answer from spine").length != 2 ||
     trSt != 200 || trBytes.size > 2500 || (trStr.splitOn "\"truncated\":true").length != 2 || (trStr.splitOn "\"tool_call_id\":\"call-24\"").length != 2 ||
     snSt != 200 || (snStr.splitOn "\"profile\":\"presentation\"").length != 2 || (snStr.splitOn "Settled answer from spine").length != 2 ||
     opSt != 200 || !hasGzHdr || opGzBytes.size >= opPlainBytes.size ||
     (opStr.splitOn "\"protocol\":1").length != 2 || (opStr.splitOn "Settled answer from spine").length < 2 ||
     (opStr.splitOn "next follow-up").length != 2 || (opStr.splitOn "\"has_more\":true").length != 2 ||
     (opStr.splitOn "\"spine_has_more\":false").length != 2 ||
     opTruncSt != 200 || (opTruncStr.splitOn "\"spine_has_more\":true").length != 2 ||
     (opTruncStr.splitOn "\"spine_next_cursor\":2").length != 2 ||
     bobOpSt != 404 then
    return (← fail s!"events/snapshot/open/gzip check failed: ty={tyStr} vw={vwStr} trSize={trBytes.size} sn={snStr} hasGz={hasGzHdr} gz={opGzBytes.size}/{opPlainBytes.size} opTrunc={opTruncStr} bobOp={bobOpSt}")

  -- 3. Live loopback TCP test: HTTP/1.1 keep-alive (2 requests on 1 socket) + `/api/control/sync` WebSocket (`orb-sync.v1`, `since_seq` replay, live push, cross-user confinement, and `inbox_answer_push`)
  for failedAt in [1:3] do
    let .ok (failureFd, failurePort) ← tcpListen "127.0.0.1" 0 8
      | return (← fail "response failure listener failed")
    let writes ← IO.mkRef (0 : Nat)
    let failureTask ← IO.asTask (prio := .dedicated) do
      if let .ok sfd ← tcpAcceptPoll failureFd 5000 then
        handleClientConn app sfd true (some fun _ => do
          writes.modify (· + 1)
          return (← writes.get) != failedAt)
      discard <| closeFd failureFd
    let .ok clientFd ← tcpConnect "127.0.0.1" failurePort
      | return (← fail "response failure client failed")
    let request := "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    let nextRequest := "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
    discard <| writeAll clientFd (request ++ nextRequest).toUTF8 false
    let closed ← match ← pollReadable clientFd 5000 with
      | .ok () => do pure (← readStreamChunk clientFd 4096).isEmpty
      | .error _ => pure false
    discard <| closeFd clientFd
    let _ := failureTask.get
    if !closed || (← writes.get) != failedAt then
      return (← fail s!"response write failure reused connection: stage={failedAt} writes={← writes.get}")
  let .ok (lfd, lport) ← tcpListen "127.0.0.1" 0 8
    | return (← fail "tcpListen for keep-alive & sync WS failed")
  let srvTask ← IO.asTask (prio := .dedicated) do
    for _ in [0:2] do
      if let .ok sfd ← tcpAcceptPoll lfd 5000 then
        handleClientConn app sfd true
    discard <| closeFd lfd

  -- (a) HTTP/1.1 Keep-Alive: 2 requests over 1 connected socket!
  let mut keepAliveOk := false
  if let .ok kfd ← tcpConnect "127.0.0.1" lport then
    let req1 := "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".toUTF8
    let req2 := s!"GET /api/control/missions/m-zw-fast-new/snapshot?profile=presentation HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {adminTok}\r\nConnection: close\r\n\r\n".toUTF8
    discard <| writeAll kfd (req1 ++ req2) false
    let mut rxAll := ByteArray.empty
    for _ in [0:8] do
      if let .ok () ← pollReadable kfd 1000 then
        let ch ← readStreamChunk kfd 16384
        if ch.isEmpty then break else rxAll := rxAll ++ ch
      else break
    discard <| closeFd kfd
    let rxStr := String.fromUTF8? rxAll |>.getD ""
    let frameEnd? := fun (wire : ByteArray) => do
      let headEnd ← LeanSys.Http.findHeaderEnd? wire
      let head ← String.fromUTF8? (wire.extract 0 (headEnd - 4))
      let (_, _, _, _, length?) ← (OrbNetLeaf.TlsHttp.parseHttpHeaderBlock head).toOption
      let length ← length?
      if headEnd + length > wire.size then none else some (headEnd, headEnd + length)
    let exactFrames := Id.run do
      let some (_, firstEnd) := frameEnd? rxAll | return false
      let second := rxAll.extract firstEnd rxAll.size
      let some (secondHeadEnd, secondEnd) := frameEnd? second | return false
      return secondEnd == second.size && second.extract secondHeadEnd secondEnd == snBytes
    keepAliveOk :=
      exactFrames &&
      (rxStr.splitOn "Connection: keep-alive").length == 2 &&
      (rxStr.splitOn "HTTP/1.1 200 OK").length == 3 &&
      (rxStr.splitOn "\"profile\":\"presentation\"").length == 2

  -- (b) `/api/control/sync` WebSocket: `Sec-WebSocket-Protocol: orb-sync.v1, jwt.<adminTok>`
  let mut wsSyncOk := false
  let mut allWs := ""
  if let .ok wfd ← tcpConnect "127.0.0.1" lport then
    let upgReq :=
      s!"GET /api/control/sync HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: orb-sync.v1, jwt.{adminTok}\r\n\r\n".toUTF8
    discard <| writeAll wfd upgReq false
    let mut hsBuf := ByteArray.empty
    while (LeanSys.Http.findHeaderEnd? hsBuf).isNone do
      if let .ok () ← pollReadable wfd 2000 then
        let ch ← readStreamChunk wfd 4096
        if ch.isEmpty then break
        hsBuf := hsBuf ++ ch
      else break
    let some hsEnd := LeanSys.Http.findHeaderEnd? hsBuf | do discard <| closeFd wfd; let _ := srvTask.get; return (← fail "WS handshake missing header end")
    let hsHead := String.fromUTF8? (hsBuf.extract 0 hsEnd) |>.getD ""
    let mut wsRx := hsBuf.extract hsEnd hsBuf.size
    let mask4 := ByteArray.mk #[0x37, 0xFA, 0x21, 0x3D]
    -- Subscribe to `m-zw-fast-new` with `since_seq: 26` (replaying seq 27 + `sync_caught_up`), enable `set_presentation`, AND attempt cross-user subscribe to `m-zw-bob` (must be `forbidden`)!
    let presMsg := "{\"op\":\"set_presentation\",\"enabled\":true}"
    let subMsg1 := "{\"op\":\"subscribe\",\"mission_id\":\"m-zw-fast-new\",\"since_seq\":26,\"max_payload\":512}"
    let subMsgBob := "{\"op\":\"subscribe\",\"mission_id\":\"m-zw-bob\"}"
    let pingMsg := "{\"op\":\"ping\",\"ts\":1234567}"
    for m in [presMsg, subMsg1, subMsgBob, pingMsg] do
      if let some frm := encodeFrame? { fin := true, opcode := .text, payload := m.toUTF8 } (some mask4) then
        discard <| writeAll wfd frm false
    -- Read initial `sync_ready`, `subscribed` (`presentation:true`), replay, `sync_caught_up`, `forbidden`, and `pong` before triggering live events!
    for _ in [0:5] do
      if let .ok () ← pollReadable wfd 300 then
        let ch ← readStreamChunk wfd 32768
        if !ch.isEmpty then wsRx := wsRx ++ ch
    -- Append live events on subscribed `m-zw-fast-new`, unsubscribed `m-zw-other` (`tool_call` -> `mission_activity` + `assistant_message` -> `inbox_answer_push` + `mission_presentation`), HTTP mutations (`archive` + `DELETE`), and Bob's mission (`tool_call`, `assistant_message`, `DELETE`), then revoke access on `m-zw-fast-new` and verify immediate `forbidden` unsubscribe with zero cross-user leak!
    let _ ← appendMissionEvent store "m-zw-fast-new" "text_delta" "{\"delta\":\"chunk-1\"}" "2026-11-11T07:00:59Z"
    let _ ← appendMissionEvent store "m-zw-fast-new" "assistant_message" "{\"id\":\"a-live\",\"content\":\"Live WS delta\"}" "2026-11-11T07:01:00Z"
    let _ ← appendMissionEvent store "m-zw-other" "tool_call" "{\"tool_call_id\":\"tc-pres-1\",\"tool_name\":\"bash\",\"args\":{\"cmd\":\"ls\"}}" "2026-11-11T07:01:00Z"
    let _ ← appendMissionEvent store "m-zw-other" "assistant_message" "{\"id\":\"a-inbox\",\"content\":\"Background inbox answer\"}" "2026-11-11T07:01:01Z"
    let (archCode, _, _) ← sendReqHdr "POST" "/api/control/missions/m-zw-other/archive" adminTok "{\"archived\":true}"
    let (delOwnCode, _, _) ← sendReqHdr "DELETE" "/api/control/missions/m-zw-fast-ack" adminTok ""
    let _ ← appendMissionEvent store "m-zw-bob" "tool_call" "{\"tool_call_id\":\"tc-bob\",\"tool_name\":\"secret_tool\",\"args\":{}}" "2026-11-11T07:01:02Z"
    let _ ← appendMissionEvent store "m-zw-bob" "assistant_message" "{\"id\":\"a-bob-secret\",\"content\":\"Bob secret answer\"}" "2026-11-11T07:01:02Z"
    let (delBobCode, _, _) ← sendReqHdr "DELETE" "/api/control/missions/m-zw-bob" bobTok ""
    if archCode != 200 || delOwnCode != 200 || delBobCode != 200 then
      discard <| closeFd wfd
      let _ := srvTask.get
      return (← fail s!"HTTP mutation codes failed: arch={archCode} delOwn={delOwnCode} delBob={delBobCode}")
    IO.sleep 35
    for _ in [0:6] do
      if let .ok () ← pollReadable wfd 250 then
        let ch ← readStreamChunk wfd 32768
        if !ch.isEmpty then wsRx := wsRx ++ ch
    -- Revoke `bootAdminId`'s access to `m-zw-fast-new` while the WebSocket subscription is still open!
    discard <| execParamQuery store.missionsDb
      "UPDATE missions SET owner_user_id=?2 WHERE id=?1;" #["m-zw-fast-new", bobId]
    let _ ← appendMissionEvent store "m-zw-fast-new" "assistant_message" "{\"id\":\"a-revoked\",\"content\":\"Revoked post-share secret\"}" "2026-11-11T07:01:03Z"
    IO.sleep 25
    for _ in [0:3] do
      if let .ok () ← pollReadable wfd 250 then
        let ch ← readStreamChunk wfd 32768
        if !ch.isEmpty then wsRx := wsRx ++ ch
    -- Bump `bootAdminId`'s `session_epoch` while the socket is open -> must drop live delivery and close with 1008!
    discard <| execParamQuery store.missionsDb
      "UPDATE users SET session_epoch = session_epoch + 1 WHERE id=?1;" #[bootAdminId]
    let _ ← appendMissionEvent store "m-zw-other" "assistant_message" "{\"id\":\"a-post-epoch\",\"content\":\"Post-epoch-bump secret\"}" "2026-11-11T07:01:04Z"
    IO.sleep 35
    for _ in [0:3] do
      if let .ok () ← pollReadable wfd 250 then
        let ch ← readStreamChunk wfd 32768
        if !ch.isEmpty then wsRx := wsRx ++ ch
    discard <| closeFd wfd
    let mut decodedTexts : Array String := #[]
    let mut sawAuthClose := false
    let mut parseMore := true
    while parseMore do
      match decodeFramePrefix wsRx false with
      | .ok (some (frm, cons)) =>
        wsRx := wsRx.extract cons wsRx.size
        if frm.opcode == .text then
          decodedTexts := decodedTexts.push (String.fromUTF8? frm.payload |>.getD "")
        else if frm.opcode == .close then
          sawAuthClose := true
      | _ => parseMore := false
    allWs := String.intercalate "\n" decodedTexts.toList
    wsSyncOk :=
      sawAuthClose &&
      (hsHead.splitOn "101 Switching Protocols").length == 2 &&
      (hsHead.splitOn "Sec-WebSocket-Protocol: orb-sync.v1").length == 2 &&
      (allWs.splitOn "\"type\":\"sync_ready\"").length == 2 &&
      (allWs.splitOn "\"type\":\"subscribed\",\"presentation\":true").length == 2 &&
      (allWs.splitOn "\"type\":\"sync_caught_up\"").length == 2 &&
      (allWs.splitOn "\"replayed\":1").length == 2 &&
      (allWs.splitOn "\"error\":\"forbidden\"").length == 3 &&
      (allWs.splitOn "\"type\":\"pong\",\"ts\":1234567").length == 2 &&
      (allWs.splitOn "\"mode\":\"delta\"").length == 2 &&
      (allWs.splitOn "\"content\":\"Live WS delta\"").length == 2 &&
      (allWs.splitOn "\"preview\":\"Live WS delta\"").length == 2 &&
      (allWs.splitOn "\"type\":\"inbox_answer_push\"").length == 2 &&
      (allWs.splitOn "\"content\":\"Background inbox answer\"").length == 2 &&
      (allWs.splitOn "\"preview\":\"Background inbox answer\"").length == 2 &&
      (allWs.splitOn "\"type\":\"mission_presentation\",\"mission_id\":\"m-zw-other\",\"kind\":\"mission_activity\",\"label\":\"Running bash\"").length == 2 &&
      (allWs.splitOn "\"type\":\"mission_presentation\",\"mission_id\":\"m-zw-other\",\"kind\":\"mission_updated\"").length == 2 &&
      (allWs.splitOn "\"type\":\"mission_presentation\",\"mission_id\":\"m-zw-fast-ack\",\"kind\":\"mission_deleted\"").length == 2 &&
      (allWs.splitOn "\"m-zw-bob\"").length == 2 &&
      (allWs.splitOn "secret_tool").length == 1 &&
      (allWs.splitOn "Bob secret answer").length == 1 &&
      (allWs.splitOn "Revoked post-share secret").length == 1 &&
      (allWs.splitOn "Post-epoch-bump secret").length == 1

  let _ := srvTask.get
  if !keepAliveOk || !wsSyncOk then
    return (← fail s!"keepAliveOk={keepAliveOk} wsSyncOk={wsSyncOk} allWs={allWs}")

  -- 5. Concurrent `appendMissionEvent` writers deliver notifications in strictly monotonic committed `seq` order,
  --    AND a slow/blocked listener never blocks `appendMissionEvent` callers or healthy listeners.
  let seenSeqsMu ← Std.Mutex.new (#[] : Array UInt64)
  let slowBlockedProm ← IO.Promise.new (α := Unit)
  let unregSlow ← registerMissionEventListener store fun mid _ _ _ _ => do
    if mid == "m-zw-slow" then
      let _ := slowBlockedProm.result?.get
  let unregOrder ← registerMissionEventListener store fun mid seq _ _ _ => do
    if mid == "m-zw-order" then
      -- Introduce jitter for odd sequences so an unordered post-commit broadcast would invert N+1 ahead of N
      if seq % 2 == 1 then IO.sleep 5
      seenSeqsMu.atomically do modify (·.push seq)
  let mut writerTasks : Array (Task (Except IO.Error (Except String UInt64))) := #[]
  for idx in [0:16] do
    let t ← IO.asTask <|
      appendMissionEvent store "m-zw-order" "tool_result"
        s!"\{\"id\":\"ord-{idx}\",\"tool_call_id\":\"c-{idx}\",\"tool_name\":\"bash\",\"result\":\"ok\",\"success\":true}"
        "2026-11-11T07:05:00Z"
    writerTasks := writerTasks.push t
  for t in writerTasks do
    let _ ← IO.ofExcept t.get
  for _ in [0:100] do
    if (← seenSeqsMu.atomically get).size < 16 then
      IO.sleep 5
  -- Now trigger `m-zw-slow` (whose listener blocks on `slowBlockedProm`), and verify a subsequent `appendMissionEvent`
  -- on another mission returns immediately without blocking on the stalled listener!
  let _ ← appendMissionEvent store "m-zw-slow" "tool_result" "{\"id\":\"s-1\"}" "2026-11-11T07:05:01Z"
  IO.sleep 10
  let t0Ms ← IO.monoMsNow
  let nonBlockingRes ← appendMissionEvent store "m-zw-other" "tool_result" "{\"id\":\"fast-after-slow\"}" "2026-11-11T07:05:02Z"
  let elapsedMs := (← IO.monoMsNow) - t0Ms
  slowBlockedProm.resolve ()
  for _ in [0:50] do
    if let some dMu := store.eventDispatchState? then
      if ← dMu.atomically (do return (← get).draining) then IO.sleep 2
  unregSlow
  unregOrder
  let seenSeqs ← seenSeqsMu.atomically get
  let expectedSeqs : Array UInt64 := (List.range 16).toArray.map (fun k => (k + 1).toUInt64)
  if seenSeqs != expectedSeqs || !nonBlockingRes.isOk || elapsedMs > 500 then
    return (← fail s!"concurrent/nonblocking appendMissionEvent failed: seqs={repr seenSeqs} elapsedMs={elapsedMs}")

  closeCoreStore store
  cleanup
  return 0

end OrbCore.SelfTest
