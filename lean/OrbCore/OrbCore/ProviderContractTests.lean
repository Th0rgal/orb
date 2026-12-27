/-
  Provider wire regressions PROV01/PROV05. Expectations are frozen from the
  Rust DTO and existing client readers, not generated from the implementation.
  All credentials are inert fixtures. These tests do not probe any vendor.
  Run orb-core-test from the repository root, as required by the Core CI suite.
-/
import OrbCore.Control

namespace OrbCore.ProviderContractTests

open LeanSys.Http LeanSys.Posix
open OrbBin.Json OrbBin.PosixExt
open OrbCore.Store OrbCore.Control OrbCore.R7Core OrbCore.Proxy OrbCore.Managed
open OrbCore.ProviderUsageAndLogin

def checkDiscovery (root url : String) (port : UInt16) : IO Unit := do
  let st ← IO.ofExcept (← openCoreStore root)
  try
    let hp : AIProviderRecord := { id := "fixture", providerType := "custom", name := "Fixture", baseUrl := url, apiKey := "fixture-only" }
    IO.ofExcept (← upsertAIProvider st hp)
    let hub ← newProviderRuntimeHub
    let verify := fun (hub : ProviderRuntimeHub) (expected : String) => do
      refreshCustomModelDiscovery st root hub
      let metadata ← readDataJsonFile root root "model-discovery.json"
      let row := ((metadata.fieldArr? "connections").getD #[])[0]!
      unless row.fieldStr? "status" == some expected && (row.field? "last_success").isSome do
        throw (IO.userError "unexpected discovery status")
    verify hub "discovered"
    IO.ofExcept (← AccountVpnRoutes.set st.missionsDb hp.id (some "NL"))
    let routed := fun (provider account : String) => pure <|
      if provider == "custom" && account == hp.id then .ok (some port) else .error "wrong_account"
    verify { hub with resolveTransport? := some routed } "discovered"
    verify hub "failed"
    let seen ← IO.mkRef false
    let resolver := fun (provider account : String) => do
      seen.set (provider == "custom" && account == hp.id)
      pure (.error "fixture_unavailable" : Except String (Option UInt16))
    verify { hub with resolveTransport? := some resolver } "failed"
    unless ← seen.get do throw (IO.userError "wrong account passed to discovery resolver")
  finally closeCoreStore st

private def getJson (app : CoreAppState) (jwt target : String) (now : UInt64) : IO JVal := do
  let raw := s!"GET {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let .ok req := parseRequest raw.toUTF8 none
    | throw (IO.userError "provider contract request parse failed")
  let .ok resp ← dispatchCoreRequest app req now
    | throw (IO.userError "provider contract dispatch failed")
  if resp.status != 200 then
    throw (IO.userError s!"provider contract GET {target}: expected 200, got {resp.status}")
  let .ok value := parseBytes resp.body
    | throw (IO.userError "provider contract response is not JSON")
  return value

private def postJson (app : CoreAppState) (jwt target body : String) (now : UInt64) : IO (Nat × JVal) := do
  let raw := s!"POST {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
  let .ok req := parseRequest raw.toUTF8 none
    | throw (IO.userError "provider contract request parse failed")
  let .ok resp ← dispatchCoreRequest app req now
    | throw (IO.userError "provider contract dispatch failed")
  return (resp.status, (parseBytes resp.body).toOption.getD .null)

private def putJson (app : CoreAppState) (jwt target body : String) (now : UInt64) : IO (Nat × JVal) := do
  let raw := s!"PUT {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
  let .ok req := parseRequest raw.toUTF8 none
    | throw (IO.userError "provider contract request parse failed")
  let .ok resp ← dispatchCoreRequest app req now
    | throw (IO.userError "provider contract dispatch failed")
  return (resp.status, (parseBytes resp.body).toOption.getD .null)

/-- Loopback stand-in for the CLIProxyAPI management API. Each connection is answered 200
    with the JSON body the `answer` ref currently holds (default `{"status":"ok"}`), so a
    test can re-script it between requests. `stop` ends the loop. -/
private def mockSidecar (fd : LeanSys.Posix.Fd) (answer : IO.Ref String)
    (stop : IO.Ref Bool) : IO (Task (Except IO.Error (Array String))) :=
  IO.asTask (prio := .dedicated) do
    let mut seen : Array String := #[]
    while !(← stop.get) do
      match ← LeanSys.Posix.tcpAcceptPoll fd 100 with
      | .ok client =>
        let req := String.fromUTF8! (← LeanSys.Posix.readStreamChunk client 8192)
        seen := seen.push ((req.splitOn "\r\n").headD "")
        let body ← answer.get
        discard <| LeanSys.Posix.writeAll client
          s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
        discard <| LeanSys.Posix.closeFd client
      | .error _ => pure ()
    return seen

/-- While a session is completing, the sidecar's own `error` is authoritative and must fail
    the session at once with its message, not after the 60 s visibility timeout. `ok` alone
    must still never complete. -/
private def lateSidecarError (app : CoreAppState) (hub : ProviderRuntimeHub) (answer : IO.Ref String)
    (jwt : String) (now : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let wallNow ← nowEpoch
  let baseline := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
  hub.mu.atomically do
    modify fun st => { st with loginSessions := st.loginSessions.push ({
        sessionId := "late-error-fixture", providerSlug := "anthropic", authFileType := "claude",
        targetProvId? := some "10000000-0000-4000-8000-000000000001", stateToken := "late-state",
        authUrl := "https://fixture.invalid/auth", flow := "redirect", createdSec := wallNow, beforeFiles := baseline
      }) }
  let staleAccount := "vpn-callback-fixture"
  hub.mu.atomically do
    modify fun st => { st with loginSessions := st.loginSessions.push ({
      sessionId := "stale-vpn-callback", providerSlug := "codex", authFileType := "codex",
      targetProvId? := some staleAccount, stateToken := "fixture-state", authUrl := "https://fixture.invalid/",
      flow := "redirect", createdSec := wallNow, beforeFiles := baseline
    }) }
  IO.ofExcept (← OrbCore.AccountVpnRoutes.set app.store.missionsDb staleAccount (some "NL"))
  let (staleCode, _) ← postJson app jwt "/api/ai/providers/cli-proxy-login/stale-vpn-callback/callback"
    "{\"url\":\"http://localhost/callback?code=fixture&state=fixture-state\"}" now
  if staleCode != 409 then failures := failures.push "A Direct login callback must be refused after selecting VPN"
  let session := "/api/ai/providers/cli-proxy-login/late-error-fixture"
  -- The sidecar accepts the callback before it exchanges the code, then reports an error.
  answer.set "{\"status\":\"ok\"}"
  let (_, cb) ← postJson app jwt s!"{session}/callback"
    "{\"url\":\"http://localhost:54545/callback?code=late-code&state=late-state\"}" now
  if cb.fieldStr? "status" != some "completing" then
    failures := failures.push s!"callback must leave the session completing before any file is visible, got {cb.fieldStr? "status"}"
  answer.set "{\"status\":\"error\",\"error\":\"code expired\"}"
  let poll ← getJson app jwt session now
  answer.set "{\"status\":\"ok\"}"
  let gotStatus := poll.fieldStr? "status"
  let gotMsg := poll.fieldStr? "message"
  if gotStatus != some "failed" || gotMsg != some "code expired" then
    failures := failures.push
      s!"late sidecar error must fail the session at once with its message: got {gotStatus} {gotMsg}"
  return failures

/-- Replay of 13 Nov 2026: an Anthropic login held by CLIProxyAPI is refused (usage cached at
    `needs_reauth` 98%, request evidence, a cooldown in both owners), the user reconnects, the
    sidecar acknowledges the callback and reports `ok` before the new auth file is on disk,
    then the file appears. Only HTTP routes are used, and no request is proxied. -/
private def replayReconnect (app : CoreAppState) (store : CoreStore) (root jwt : String) (now : UInt64)
    (hub : ProviderRuntimeHub) : IO (Array String) := do
  let mut failures : Array String := #[]
  let pid := "10000000-0000-4000-8000-000000000001"
  let other := "10000000-0000-4000-8000-000000000002"
  let key := "cliproxyapi:anthropic"
  let tracker ← newProviderHealthTracker
  let app := { app with healthTracker? := some tracker }
  let wallNow ← nowEpoch
  app.proxyCooldownsRef.set #[{ accountId := key, untilEpoch := wallNow + 2400, reason := .serverError }]
  tracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := key, slotId := accountSlotId key, parkedQuota := true,
      cooldown? := some { accountId := key, untilEpoch := wallNow + 2400, reason := .serverError }
    }] }
  discard <| execParamQuery store.missionsDb
    "INSERT INTO provider_auth_health(account_key,code,observed_at) VALUES(?1,'auth_unavailable','t0'),('cliproxyapi:codex','auth_unavailable','t0');" #[key]
  hub.mu.atomically do
    modify fun s => { s with
      usageEntries := #[pid, other].map fun id => {
        providerId := id, fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z",
        payload := .obj #[("status", .str "needs_reauth"), ("usage_percent", JVal.nat 98)]
      }
      loginSessions := #[{
        sessionId := "reconnect-fixture", providerSlug := "anthropic", authFileType := "claude",
        targetProvId? := some pid, stateToken := "fixture-state", authUrl := "https://fixture.invalid/auth",
        flow := "redirect", createdSec := wallNow, beforeFiles := #[]
      }]
    }
  let statusOf := fun (v : JVal) => (v.fieldOrNull "status").fieldStr? "type"
  let (fd, port) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 8)
  let priorBase ← IO.getEnv "CLAUDE_CODE_PROXY_BASE_URL"
  let priorKey ← IO.getEnv "CLI_PROXY_MANAGEMENT_KEY"
  setenvVar "CLAUDE_CODE_PROXY_BASE_URL" s!"http://127.0.0.1:{port}"
  setenvVar "CLI_PROXY_MANAGEMENT_KEY" "fixture-only"
  let answer ← IO.mkRef "{\"status\":\"ok\"}"
  let stop ← IO.mkRef false
  let server ← mockSidecar fd answer stop
  let origAiProvsRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  try
    let before := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
    if statusOf ((before.find? (fun v => v.fieldStr? "id" == some pid)).getD .null) != some "needs_reauth" ||
       statusOf (← getJson app jwt s!"/api/ai/providers/{pid}" now) != some "needs_reauth" then
      failures := failures.push "reconnect: the refused login must show needs_reauth before reconnecting"
    let session := "/api/ai/providers/cli-proxy-login/reconnect-fixture"
    let (cbCode, cb) ← postJson app jwt s!"{session}/callback"
      "{\"url\":\"http://localhost:54545/callback?code=fixture-code&state=fixture-state\"}" now
    if cbCode != 200 || cb.fieldStr? "status" != some "completing" then
      failures := failures.push s!"reconnect: callback acknowledged before the auth file exists must answer completing, got {cbCode} {cb.fieldStr? "status"}"
    let early ← getJson app jwt session now
    if early.fieldStr? "status" != some "completing" then
      failures := failures.push s!"reconnect: sidecar ok without a visible auth file must stay completing, got {early.fieldStr? "status"}"
    IO.FS.writeFile s!"{root}/auth-empty/claude-reconnected.json"
      "{\"type\":\"claude\",\"email\":\"reconnected@fixture.invalid\",\"access_token\":\"fixture-only-no-live-access\"}"
    let done ← getJson app jwt session now
    if done.fieldStr? "status" != some "completed" then
      failures := failures.push s!"reconnect: session must complete once the auth file is visible, got {done.fieldStr? "status"}"
    let list := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
    let detail ← getJson app jwt s!"/api/ai/providers/{pid}" now
    let usagePath := s!"/api/ai/providers/{pid}/usage?cached_only=true"
    let mut usage ← getJson app jwt usagePath now
    for _ in [0:40] do
      if usage.fieldInt? "usage_percent" == some 3 then break
      IO.sleep 50
      usage ← getJson app jwt usagePath now
    failures := failures ++ (← lateSidecarError app hub answer jwt now)
    if statusOf ((list.find? (fun v => v.fieldStr? "id" == some pid)).getD .null) != some "connected" then
      failures := failures.push "reconnect: list must show connected without a proxied request"
    if statusOf detail != some "connected" then
      failures := failures.push "reconnect: detail must show connected without a proxied request"
    if usage.fieldStr? "status" != some "connected" || usage.fieldInt? "usage_percent" != some 3 then
      failures := failures.push s!"reconnect: usage must be re-probed after the login, got {usage.fieldStr? "status"} {usage.fieldInt? "usage_percent"}"
    let otherUsage ← getJson app jwt s!"/api/ai/providers/{other}/usage?cached_only=true" now
    if otherUsage.fieldStr? "status" != some "needs_reauth" then
      failures := failures.push "reconnect: another provider's cached rejection must be kept"
    if (← app.proxyCooldownsRef.get).any (fun c => c.accountId == key) then
      failures := failures.push "reconnect: legacy cooldown on the sidecar login remains"
    if (← lookupAccountHealthRecord tracker key).cooldown?.isSome then
      failures := failures.push "reconnect: health tracker cooldown on the sidecar login remains"
    match ← execParamQuery store.missionsDb "SELECT account_key FROM provider_auth_health ORDER BY account_key;" #[] with
    | .ok rows =>
      let keys := rows.filterMap (·[0]?)
      if keys.contains key || !keys.contains "cliproxyapi:codex" then
        failures := failures.push s!"reconnect: only the reconnected login's evidence may be cleared: {keys}"
    | .error e => failures := failures.push s!"reconnect: evidence query failed: {e}"
  finally
    stop.set true
    discard <| IO.wait server
    discard <| LeanSys.Posix.closeFd fd
    match priorBase with
    | some value => setenvVar "CLAUDE_CODE_PROXY_BASE_URL" value
    | none => unsetenvVar "CLAUDE_CODE_PROXY_BASE_URL"
    match priorKey with
    | some value => setenvVar "CLI_PROXY_MANAGEMENT_KEY" value
    | none => unsetenvVar "CLI_PROXY_MANAGEMENT_KEY"
    discard <| execParamQuery store.missionsDb "DELETE FROM provider_auth_health;" #[]
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origAiProvsRaw
    IO.FS.removeFile s!"{root}/auth-empty/claude-reconnected.json"
  return failures

/-- A sidecar `ok` alone never completes a login: only a new, enabled auth file of the session's
    type with a token does, and none within 60 s fails the session. -/
private def reconcileNegatives (hub : ProviderRuntimeHub) (store : CoreStore) (root : String)
    (cooldowns : IO.Ref (Array AccountCooldown)) : IO (Array String) := do
  let mut failures : Array String := #[]
  let created ← nowEpoch
  IO.FS.writeFile s!"{root}/auth-empty/claude-existing.json"
    "{\"type\":\"claude\",\"access_token\":\"fixture-only-no-live-access\"}"
  let sess : CliLoginSession := {
    sessionId := "negative", providerSlug := "anthropic", authFileType := "claude",
    targetProvId? := none, stateToken := "negative-state", authUrl := "fixture", flow := "redirect",
    createdSec := created, beforeFiles := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
  }
  try
    let waiting ← reconcileCliLoginCompletion hub store root cooldowns none sess created
    if waiting.status != "completing" then failures := failures.push "unchanged auth file must not complete login"
    IO.FS.writeFile s!"{root}/auth-empty/wrong-type.json" "{\"type\":\"codex\",\"access_token\":\"fixture-only-no-live-access\"}"
    IO.FS.writeFile s!"{root}/auth-empty/disabled.json" "{\"type\":\"claude\",\"disabled\":true,\"access_token\":\"fixture-only-no-live-access\"}"
    IO.FS.writeFile s!"{root}/auth-empty/no-token.json" "{\"type\":\"claude\"}"
    let stillWaiting ← reconcileCliLoginCompletion hub store root cooldowns none waiting (created + 59)
    if stillWaiting.status != "completing" then
      failures := failures.push "wrong-type, disabled and token-less files cannot complete login"
    let timedOut ← reconcileCliLoginCompletion hub store root cooldowns none stillWaiting (created + 60)
    if timedOut.status != "failed" || timedOut.message?.isNone then
      failures := failures.push "missing new auth file must fail with a message after 60 seconds"
  finally
    for f in #["claude-existing.json", "wrong-type.json", "disabled.json", "no-token.json"] do
      try IO.FS.removeFile s!"{root}/auth-empty/{f}" catch _ => pure ()
  return failures

/-- Antigravity pools models under `cliproxyapi:antigravity:<model>`. A reconnect of Antigravity
    must clear its per-model cooldowns (legacy and tracker) and `provider_auth_health` rows while
    leaving `cliproxyapi:anthropic` untouched. -/
private def antigravityReconnectClearsPerModelKeys
    (hub : ProviderRuntimeHub) (store : CoreStore) (root : String)
    (cooldowns : IO.Ref (Array AccountCooldown)) : IO (Array String) := do
  let mut failures : Array String := #[]
  let wallNow ← nowEpoch
  let agModelKey := "cliproxyapi:antigravity:claude-opus-5-5-high"
  let anthKey := "cliproxyapi:anthropic"
  let tracker ← newProviderHealthTracker
  cooldowns.set #[
    { accountId := agModelKey, untilEpoch := wallNow + 2400, reason := .serverError },
    { accountId := anthKey, untilEpoch := wallNow + 2400, reason := .serverError }
  ]
  tracker.health.atomically do
    modify fun s => { s with accounts := #[
      { accountId := agModelKey, slotId := accountSlotId agModelKey, parkedQuota := true,
        cooldown? := some { accountId := agModelKey, untilEpoch := wallNow + 2400, reason := .serverError } },
      { accountId := anthKey, slotId := accountSlotId anthKey, parkedQuota := true,
        cooldown? := some { accountId := anthKey, untilEpoch := wallNow + 2400, reason := .serverError } }
    ] }
  discard <| execParamQuery store.missionsDb
    "INSERT INTO provider_auth_health(account_key,code,observed_at) VALUES(?1,'auth_unavailable','t0'),(?2,'auth_unavailable','t0');"
    #[agModelKey, anthKey]
  let baseline := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
  let sess : CliLoginSession := {
    sessionId := "ag-reconnect", providerSlug := "antigravity", authFileType := "antigravity",
    targetProvId? := some "10000000-0000-4000-8000-000000000003", stateToken := "ag-state",
    authUrl := "fixture", flow := "redirect", createdSec := wallNow, beforeFiles := baseline
  }
  let origAiProvsRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  IO.FS.writeFile s!"{root}/auth-empty/antigravity-reconnected.json"
    "{\"type\":\"antigravity\",\"email\":\"ag@fixture.invalid\",\"access_token\":\"fixture-only-no-live-access\"}"
  try
    let done ← reconcileCliLoginCompletion hub store root cooldowns (some tracker) sess wallNow
    if done.status != "completed" then
      failures := failures.push s!"antigravity reconnect must complete, got {done.status}"
    let remCooldowns ← cooldowns.get
    if remCooldowns.any (fun c => c.accountId == agModelKey) || !(remCooldowns.any (fun c => c.accountId == anthKey)) then
      failures := failures.push s!"antigravity reconnect must clear {agModelKey} legacy cooldown and keep {anthKey}: {remCooldowns.map (·.accountId)}"
    if (← lookupAccountHealthRecord tracker agModelKey).cooldown?.isSome ||
       (← lookupAccountHealthRecord tracker anthKey).cooldown?.isNone then
      failures := failures.push s!"antigravity reconnect must clear {agModelKey} tracker cooldown and keep {anthKey}"
    match ← execParamQuery store.missionsDb "SELECT account_key FROM provider_auth_health ORDER BY account_key;" #[] with
    | .ok rows =>
      let keys := (rows.drop 1).filterMap (·[0]?)
      if keys != #[anthKey] then
        failures := failures.push s!"antigravity reconnect must remove {agModelKey} auth-health row and keep {anthKey}, got {keys}"
    | .error e => failures := failures.push s!"antigravity auth-health query failed: {e}"
    -- Member new subscription login (`targetProvId? = none`) registers a durable `ai_providers` row owned by that member
    discard <| execParamQuery store.missionsDb
      "INSERT OR IGNORE INTO users(id,username,password_hash,role,unix_username,disabled) VALUES('u-ben','Ben','x','member','orb-ben',0);" #[]
    let memBase := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    let memSess : CliLoginSession := {
      sessionId := "ag-member-new", providerSlug := "antigravity", authFileType := "antigravity",
      targetProvId? := none, stateToken := "ag-mem-state", authUrl := "fixture", flow := "redirect",
      createdSec := wallNow, beforeFiles := memBase, userId := "u-ben"
    }
    IO.FS.writeFile s!"{root}/auth-empty/antigravity-ben-shared.json"
      "{\"type\":\"antigravity\",\"email\":\"ben@fixture.invalid\",\"access_token\":\"fixture-only-no-live-access\"}"
    let memDone ← reconcileCliLoginCompletion hub store root cooldowns none memSess wallNow
    let expectedMemId := fileAccountId "antigravity" "antigravity-ben-shared.json"
    let memRow? ← getAIProvider? store expectedMemId
    let memHps ← loadHydratedProviders store root
    let memHp? := memHps.find? (·.id == expectedMemId)
    if memDone.status != "completed" || memRow?.map (·.createdByUserId) != some "u-ben" ||
       memHp?.map (·.hasOAuth) != some true || memHp?.map (·.boundOauthFile) != some "antigravity-ben-shared.json" then
      failures := failures.push s!"member subscription login must create bound owned provider row {expectedMemId}"
    discard <| deleteAIProvider store expectedMemId
  finally
    cooldowns.set #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM provider_auth_health;" #[]
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origAiProvsRaw
    try IO.FS.removeFile s!"{root}/auth-empty/antigravity-reconnected.json" catch _ => pure ()
    try IO.FS.removeFile s!"{root}/auth-empty/antigravity-ben-shared.json" catch _ => pure ()
  return failures

/-- The routing health view merges the two cooldown owners, and clearing a login resets
    both: seed one cooldown under the legacy ref and one under the health tracker for a
    CLIProxyAPI-held login, plus one legacy cooldown for an unrelated account, and check
    `GET /api/model-routing/health` and `POST /api/model-routing/health/:id/clear`. -/
private def healthCooldownOwners (app : CoreAppState) (jwt : String)
    (cooldownsRef : IO.Ref (Array AccountCooldown)) : IO (Array String) := do
  let oauthOnly := "10000000-0000-4000-8000-000000000001"
  let keyOwned := "10000000-0000-4000-8000-000000000002"
  let sidecarKey := "cliproxyapi:anthropic"
  let tracker ← newProviderHealthTracker
  let app := { app with healthTracker? := some tracker }
  let wallNow ← nowEpoch
  let legacyWindow : UInt64 := 2400
  let trackerWindow : UInt64 := 1500
  let otherWindow : UInt64 := 1200
  cooldownsRef.set #[
    { accountId := sidecarKey, untilEpoch := wallNow + legacyWindow, reason := .serverError },
    { accountId := keyOwned, untilEpoch := wallNow + otherWindow, reason := .serverError }
  ]
  tracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := sidecarKey, slotId := accountSlotId sidecarKey, parkedQuota := true,
      cooldown? := some { accountId := sidecarKey, untilEpoch := wallNow + trackerWindow, reason := .serverError }
    }] }
  let now : UInt64 := 0
  let remainingOf (id : String) : IO UInt64 := do
    let rows := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
    let row := (rows.find? (fun v => v.fieldStr? "account_id" == some id)).getD .null
    return (row.fieldUInt64? "cooldown_secs_remaining").getD 0
  let sidecarBefore ← remainingOf oauthOnly
  let otherBefore ← remainingOf keyOwned
  -- The endpoint measures against the wall clock, so assert the windows with slack:
  -- the sidecar login's row must carry the legacy owner's longer window.
  if sidecarBefore < legacyWindow - 2 || sidecarBefore > legacyWindow ||
     otherBefore < otherWindow - 2 || otherBefore > otherWindow then
    return #[s!"health GET windows are off: sidecar {sidecarBefore}, unrelated {otherBefore}"]
  let (clearCode, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
  if clearCode != 204 then
    return #[s!"health clear must answer 204, got {clearCode}"]
  let sidecarAfter ← remainingOf oauthOnly
  let otherAfter ← remainingOf keyOwned
  if sidecarAfter != 0 then
    return #[s!"clearing the sidecar login's health must reset both owners, got {sidecarAfter}"]
  let tracked ← lookupAccountHealthRecord tracker sidecarKey
  if tracked.cooldown?.isSome || tracked.parkedQuota then
    return #["clearing the sidecar login's health must clear its tracker record"]
  if otherAfter < otherWindow - 2 || otherAfter > otherWindow then
    return #[s!"clearing one login's health must keep an unrelated account's cooldown, got {otherAfter}"]
  cooldownsRef.set #[]
  return #[]

/-- Scriptable sidecar for `/v0/management/auth-files` and `PATCH /v0/management/auth-files/status`.
    `delayMs` holds the response open so the 2-second timeout can be checked; `handler` returns
    `(httpStatus, jsonBody)` given `(reqLine, reqBody)`. -/
private def mockSidecarAuthFiles
    (fd : LeanSys.Posix.Fd)
    (delayMs : IO.Ref UInt32)
    (handler : IO.Ref (String → String → IO (Nat × String)))
    (stop : IO.Ref Bool) : IO (Task (Except IO.Error (Array (String × String)))) :=
  IO.asTask (prio := .dedicated) do
    let mut seen : Array (String × String) := #[]
    while !(← stop.get) do
      match ← LeanSys.Posix.tcpAcceptPoll fd 50 with
      | .ok client =>
        let raw := String.fromUTF8! (← LeanSys.Posix.readStreamChunk client 16384)
        let reqLine := (raw.splitOn "\r\n").headD ""
        let reqBody := match raw.splitOn "\r\n\r\n" with
          | _ :: rest => String.intercalate "\r\n\r\n" rest
          | [] => ""
        seen := seen.push (reqLine, reqBody)
        let d ← delayMs.get
        if d > 0 then IO.sleep d
        let fn ← handler.get
        let (st, body) ← fn reqLine reqBody
        let stText := if st == 200 then "200 OK" else s!"{st} Error"
        discard <| LeanSys.Posix.writeAll client
          s!"HTTP/1.1 {stText}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
        discard <| LeanSys.Posix.closeFd client
      | .error _ => pure ()
    return seen

/-- Sidecar parked credentials on `GET /api/model-routing/health` and `POST /api/model-routing/health/:id/clear`:
    1) Matching cases (a), (b), (c), (d):
       (a) row email set and 1 row + 1 enabled file of that type carry it -> match without leaking file name/email;
       (b) otherwise, 1 OAuth-only row + 1 enabled file of that type and file email empty (or equal to row's) -> match;
       (c) 1 row + 1 file, both emails set and different -> no match and no PATCH on clear;
       (d) anything else (e.g. multiple OAuth rows without decisive email) -> no match and no PATCH on clear;
    2) Clear on a row whose matched file has `remainingSecs == 0` makes zero PATCH calls and answers 204;
    3) Clear when `disabled: true` fails returns 502 naming the provider row id and stating the sidecar cooldown
       was not cleared and the login was not disabled (after clearing Core's own cooldowns);
    4) Clear when `disabled: false` fails once retries and answers 204; when both enable calls fail it returns 502
       naming the provider row id, stating the login was left disabled, and telling the operator to re-enable it
       in CLIProxyAPI (never leaking file name or email);
    5) A slow or unreachable sidecar times out within 2 seconds and leaves Core's own cooldowns untouched. -/
private def sidecarParkedHealthContract
    (app : CoreAppState) (root jwt : String)
    (cooldownsRef : IO.Ref (Array AccountCooldown)) : IO (Array String) := do
  let mut failures : Array String := #[]
  let oauthOnly := "10000000-0000-4000-8000-000000000001"
  let keyOwned := "10000000-0000-4000-8000-000000000002"
  let agOauth := "10000000-0000-4000-8000-000000000003"
  let now : UInt64 := 0
  let (fd, port) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 16)
  let priorBase ← IO.getEnv "CLAUDE_CODE_PROXY_BASE_URL"
  let priorKey ← IO.getEnv "CLI_PROXY_MANAGEMENT_KEY"
  setenvVar "CLAUDE_CODE_PROXY_BASE_URL" s!"http://127.0.0.1:{port}"
  setenvVar "CLI_PROXY_MANAGEMENT_KEY" "fixture-only"
  let delayMs ← IO.mkRef (0 : UInt32)
  let patchCalls ← IO.mkRef (#[] : Array String)
  let disableFailRemaining ← IO.mkRef (0 : Nat)
  let enableFailRemaining ← IO.mkRef (0 : Nat)
  let sidecarFilesJsonRef ← IO.mkRef
    ("{\"files\":[" ++
      "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"credential_quota\",\"retry_at\":\"2026-11-18T12:00:00Z\",\"remaining_seconds\":471600,\"http_status\":429}]}," ++
      "{\"name\":\"claude-second-file.json\",\"provider\":\"claude\",\"email\":\"other-claude@fixture.invalid\",\"disabled\":false,\"status\":\"ok\",\"cooldowns\":[]}," ++
      "{\"name\":\"antigravity-ambig.json\",\"provider\":\"antigravity\",\"email\":\"ag-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"quota\",\"retry_at\":\"2026-11-13T20:00:00Z\",\"remaining_seconds\":3600}]}" ++
    "]}")
  let defaultHandler : String → String → IO (Nat × String) := fun reqLine reqBody => do
    if reqLine.startsWith "GET /v0/management/auth-files" then
      return (200, ← sidecarFilesJsonRef.get)
    if reqLine.startsWith "PATCH /v0/management/auth-files/status" then
      patchCalls.modify (·.push reqBody)
      if ((reqBody.splitOn "\"disabled\":true").length > 1) then
        let dRem ← disableFailRemaining.get
        if dRem > 0 then
          disableFailRemaining.set (dRem - 1)
          return (500, "{\"error\":\"sidecar disable failed for claude-secret-file.json owner-secret@fixture.invalid\"}")
      if ((reqBody.splitOn "\"disabled\":false").length > 1) then
        let rem ← enableFailRemaining.get
        if rem > 0 then
          enableFailRemaining.set (rem - 1)
          return (500, "{\"error\":\"sidecar enable failed for claude-secret-file.json owner-secret@fixture.invalid\"}")
      return (200, "{\"status\":\"ok\"}")
    return (404, "{\"error\":\"not_found\"}")
  let handlerRef ← IO.mkRef defaultHandler
  let stop ← IO.mkRef false
  let server ← mockSidecarAuthFiles fd delayMs handlerRef stop
  let origProvidersRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  let .ok origArr := (OrbBin.Json.parse origProvidersRaw).map (fun j => j.asArr?.getD #[])
    | throw (IO.userError "orig providers parse")
  let setOauthEmail (email? : Option String) (extraRows : Array JVal := #[]) : IO Unit := do
    let updated := origArr.map fun row =>
      if row.fieldStr? "id" == some oauthOnly then
        match row, email? with
        | .obj kvs, some em =>
          .obj ((kvs.filter (fun (k, _) => k != "account_email")).push ("account_email", .str em))
        | .obj kvs, none =>
          .obj (kvs.filter (fun (k, _) => k != "account_email"))
        | other, _ => other
      else row
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" (renderCompact (.arr (updated ++ extraRows)))
  try
    -- Case 1(a): row email set and 1 row + 1 enabled file of that type carry it (even with a 2nd OAuth row & file).
    -- r32_login_reporting_fixture_and_fresh_login: actual list/detail/health endpoints.
    let statusOf (v : JVal) := (v.fieldOrNull "status").fieldStr? "type"
    let initialFiles ← sidecarFilesJsonRef.get
    let fixtureRaw ← IO.FS.readFile "shared/orb-spec/fixtures/provider-login-health.json"
    let .ok fixture := OrbBin.Json.parse fixtureRaw
      | throw (IO.userError "r32 fixture parse failed")
    sidecarFilesJsonRef.set (renderCompact fixture)
    for file in (fixture.fieldArr? "files").getD #[] do
      setOauthEmail (file.fieldStr? "email")
      let detail ← getJson app jwt s!"/api/ai/providers/{oauthOnly}" now
      let listed := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
      let listedRow := (listed.find? (fun v => v.fieldStr? "id" == some oauthOnly)).getD .null
      let disabled := (file.fieldBool? "disabled").getD false
      let quota := file.fieldStr? "name" == some "quota.json"
      let expectedStatus := if disabled then "connected" else if quota then "quota_exhausted" else "needs_reauth"
      if statusOf detail != some expectedStatus || statusOf listedRow != some expectedStatus then
        failures := failures.push s!"provider list/detail must report credential status {expectedStatus}"
      let health := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
      let row := (health.find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
      if row.fieldStr? "login_message" != (if disabled || quota then none else some "Sign in again") ||
          (disabled && row.fieldStr? "account_state" != some "disabled") then
        failures := failures.push "disabled health must be distinguished from a login that requires sign-in"
      if quota then
        let (code, probe) ← postJson app jwt s!"/api/ai/providers/{oauthOnly}/health" "{}" now
        if row.fieldStr? "account_state" != some "quota_exhausted" ||
            row.fieldStr? "parked_until" != some "2026-11-18T12:00:00Z" ||
            code != 200 || probe.fieldStr? "status" != some "quota_exhausted" ||
            (← sidecarLoginFailureMessage app.store root #[oauthOnly]).isSome then
          failures := failures.push "quota after sign-in must preserve its reset and never ask for another login"
      if (file.fieldBool? "disabled").getD false then
        patchCalls.set #[]
        let (code, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "{}" now
        if code != 409 || !(← patchCalls.get).isEmpty then
          failures := failures.push "r32_disabled_clear_never_reenables: disabled login was modified"
    sidecarFilesJsonRef.set "{\"files\":[{\"name\":\"fresh.json\",\"provider\":\"claude\",\"status\":\"ok\"}]}"
    let fresh ← getJson app jwt s!"/api/ai/providers/{oauthOnly}" now
    if statusOf fresh == some "needs_reauth" then
      failures := failures.push "r32_login_reporting_fixture_and_fresh_login: fresh login did not clear status"
    -- An old disabled duplicate must not prevent recovery of the enabled login.
    setOauthEmail (some "owner-secret@fixture.invalid")
    let .ok initialDoc := OrbBin.Json.parse initialFiles
      | throw (IO.userError "initial sidecar fixture parse")
    let duplicate := JVal.obj #[("name", .str "old-disabled.json"), ("provider", .str "claude"),
      ("email", .str "owner-secret@fixture.invalid"), ("disabled", .bool true)]
    sidecarFilesJsonRef.set (renderCompact (.obj #[("files", .arr
      (((initialDoc.fieldArr? "files").getD #[]).push duplicate))]))
    patchCalls.set #[]
    let (duplicateCode, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "{}" now
    let duplicateCalls ← patchCalls.get
    if duplicateCode != 204 || duplicateCalls.size != 2 ||
        duplicateCalls.any (fun s => (s.splitOn "old-disabled.json").length > 1) then
      failures := failures.push "r32_enabled_recovery_with_disabled_duplicate: must only toggle enabled file"
    sidecarFilesJsonRef.set initialFiles
    -- A skipped OAuth login must not replace the eligible account's context error.
    let chains ← IO.mkRef #[{ id := "r32-reporting", name := "R32", targets := #[
      { accountId := oauthOnly, provider := "openai", modelId := "fixture", baseUrl := "https://fixture.invalid", apiKey := "fixture" },
      { accountId := keyOwned, provider := "openai", modelId := "fixture", baseUrl := "https://fixture.invalid", apiKey := "fixture" }
    ] : RoutingChain }]
    cooldownsRef.set #[{ accountId := oauthOnly, untilEpoch := 2400, reason := .usageLimit, label := "fixture" }]
    let seen ← IO.mkRef (0 : Nat)
    let proxyApp := { app with
      cfg := { app.cfg with proxySecret := "r32-proxy-secret" }
      chainsRef := chains
      healthTracker? := none
      proxyMockTransport? := some (fun _ => do
        seen.modify (· + 1)
        return .ok { status := 400, headers := #[], body :=
          "{\"error\":{\"code\":\"context_length_exceeded\"},\"message\":\"Reduce context\"}".toUTF8 }) }
    let body := "{\"model\":\"r32-reporting\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}"
    let wire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {proxyApp.cfg.proxySecret}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok request := parseRequest wire.toUTF8 none | throw (IO.userError "r32 request parse")
    let .ok response ← dispatchCoreRequest proxyApp request now | throw (IO.userError "r32 dispatch")
    let .ok errorDoc := OrbBin.Json.parseBytes response.body | throw (IO.userError "r32 response parse")
    if response.status != 400 || (← seen.get) != 1 || errorDoc.field? "login_status" != none ||
        errorDoc.fieldStr? "message" != some "Reduce context" then
      failures := failures.push s!"r32_skipped_login_preserves_request_error: {renderCompact errorDoc}"
    cooldownsRef.set #[]
    let extraClaudeNoEmail : JVal := .obj #[
      ("id", .str "10000000-0000-4000-8000-000000000009"),
      ("name", .str "Claude second"),
      ("provider_type", .str "anthropic"),
      ("enabled", .bool true),
      ("oauth", .obj #[("access_token", .str "fixture-only-no-live-access")])
    ]
    setOauthEmail (some "owner-secret@fixture.invalid") #[extraClaudeNoEmail]
    let health1a ← getJson app jwt "/api/model-routing/health" now
    let raw1a := renderCompact health1a
    let rows1a := health1a.asArr?.getD #[]
    let row1a := (rows1a.find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
    if (row1a.fieldUInt64? "cooldown_secs_remaining").getD 0 != 471600 then
      failures := failures.push s!"sidecar parked (a): expected cooldown_secs_remaining=471600, got {row1a.fieldUInt64? "cooldown_secs_remaining"}"
    if row1a.fieldStr? "parked_until" != some "2026-11-18T12:00:00Z" ||
       row1a.fieldStr? "parked_reason" != some "credential_quota" ||
       row1a.fieldStr? "parked_source" != some "sidecar" then
      failures := failures.push s!"sidecar parked (a): expected parked_until/parked_reason/parked_source on {oauthOnly}, got {renderCompact row1a}"
    if row1a.fieldUInt64? "cooldown_remaining_secs" != some 471600 ||
       row1a.fieldUInt64? "cooldown_remaining_secs" != row1a.fieldUInt64? "cooldown_secs_remaining" then
      failures := failures.push s!"sidecar parked (a): expected cooldown_remaining_secs equal to cooldown_secs_remaining=471600, got {renderCompact row1a}"
    if row1a.fieldStr? "provider_id" != some "anthropic" ||
       row1a.fieldBool? "is_healthy" != some false ||
       row1a.fieldBool? "is_degraded" != some true then
      failures := failures.push s!"sidecar parked (a): expected provider_id=anthropic, is_healthy=false, is_degraded=true on parked row, got {renderCompact row1a}"
    if (raw1a.splitOn "claude-secret-file.json").length > 1 ||
       (raw1a.splitOn "owner-secret@fixture.invalid").length > 1 ||
       (raw1a.splitOn "ag-secret@fixture.invalid").length > 1 then
      failures := failures.push s!"sidecar parked (a): health response leaked auth file name or email: {raw1a}"

    -- Case 1(b): 1 OAuth-only row (even with row email set) and 1 enabled file of that type whose email is empty -> match.
    setOauthEmail (some "lone-row@fixture.invalid")
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"credential_quota\",\"retry_at\":\"2026-11-18T12:00:00Z\",\"remaining_seconds\":471600}]}" ++
      "]}")
    let rows1b := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
    let row1b := (rows1b.find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
    if (row1b.fieldUInt64? "cooldown_secs_remaining").getD 0 != 471600 ||
       row1b.fieldStr? "parked_source" != some "sidecar" then
      failures := failures.push s!"sidecar parked (b): lone row with empty-email file must match, got {renderCompact row1b}"

    -- Case 1(c): 1 row, 1 file, both emails set and different -> no match and no PATCH on clear.
    setOauthEmail (some "row-a@fixture.invalid")
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"file-b@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"credential_quota\",\"retry_at\":\"2026-11-18T12:00:00Z\",\"remaining_seconds\":471600}]}" ++
      "]}")
    let rows1c := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
    let row1c := (rows1c.find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
    if (row1c.fieldUInt64? "cooldown_secs_remaining").getD 0 != 0 ||
       row1c.fieldUInt64? "cooldown_remaining_secs" != some 0 ||
       row1c.fieldStr? "provider_id" != some "anthropic" ||
       row1c.fieldBool? "is_healthy" != some true ||
       row1c.fieldBool? "is_degraded" != some false ||
       (row1c.field? "parked_until") != some .null ||
       (row1c.field? "parked_reason") != some .null ||
       (row1c.field? "parked_source") != some .null then
      failures := failures.push s!"sidecar parked (c): mismatched emails must not match, got {renderCompact row1c}"
    patchCalls.set #[]
    let (clear1cCode, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
    if clear1cCode != 204 || !(← patchCalls.get).isEmpty then
      failures := failures.push s!"sidecar parked (c): clear on mismatched emails must not PATCH, got code={clear1cCode} calls={← patchCalls.get}"

    -- Case 1(d): multiple OAuth rows of same type without matching email -> no match and no PATCH on clear.
    let extraAg : JVal := .obj #[
      ("id", .str "10000000-0000-4000-8000-000000000008"),
      ("name", .str "Antigravity second"),
      ("provider_type", .str "antigravity"),
      ("enabled", .bool true),
      ("oauth", .obj #[("access_token", .str "fixture-only-no-live-access")])
    ]
    setOauthEmail (some "owner-secret@fixture.invalid") #[extraAg]
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"credential_quota\",\"retry_at\":\"2026-11-18T12:00:00Z\",\"remaining_seconds\":471600}]}," ++
        "{\"name\":\"antigravity-ambig.json\",\"provider\":\"antigravity\",\"email\":\"ag-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"quota\",\"retry_at\":\"2026-11-13T20:00:00Z\",\"remaining_seconds\":3600}]}" ++
      "]}")
    let rowsAmbig := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
    for aid in #[agOauth, "10000000-0000-4000-8000-000000000008"] do
      let r := (rowsAmbig.find? (fun v => v.fieldStr? "account_id" == some aid)).getD .null
      if (r.fieldUInt64? "cooldown_secs_remaining").getD 0 != 0 ||
         (r.field? "parked_until") != some .null ||
         (r.field? "parked_reason") != some .null ||
         (r.field? "parked_source") != some .null then
        failures := failures.push s!"sidecar parked (d): ambiguous OAuth row {aid} must show no parked state, got {renderCompact r}"
    patchCalls.set #[]
    let (ambigClearCode, _) ← postJson app jwt s!"/api/model-routing/health/{agOauth}/clear" "" now
    if ambigClearCode != 204 || !(← patchCalls.get).isEmpty then
      failures := failures.push s!"sidecar parked (d): ambiguous OAuth clear must not toggle any sidecar file, got code={ambigClearCode} calls={← patchCalls.get}"

    -- Case 2: Clear on a row whose matched file is healthy (`remainingSecs == 0`) makes zero PATCH calls and answers 204.
    setOauthEmail (some "owner-secret@fixture.invalid")
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"ok\",\"cooldowns\":[]}" ++
      "]}")
    patchCalls.set #[]
    let (healthyClearCode, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
    if healthyClearCode != 204 || !(← patchCalls.get).isEmpty then
      failures := failures.push s!"sidecar parked: clear on healthy matched file must make 0 PATCH calls and answer 204, got code={healthyClearCode} calls={← patchCalls.get}"

    -- Restore parked sidecar file for clear error/retry tests.
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"credential_quota\",\"retry_at\":\"2026-11-18T12:00:00Z\",\"remaining_seconds\":471600}]}" ++
      "]}")

    -- Case 3: Clear when first PATCH (`disabled: true`) fails -> 502 naming provider row id, stating cooldown was not cleared
    -- and login was not disabled, while Core's own cooldown was already cleared.
    let wallNow0 ← nowEpoch
    cooldownsRef.set #[{ accountId := "cliproxyapi:anthropic", untilEpoch := wallNow0 + 600, reason := .rateLimit }]
    patchCalls.set #[]
    disableFailRemaining.set 1
    let (disableFailCode, disableFailBody) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
    let disableFailRaw := renderCompact disableFailBody
    let callsAfterDisableFail ← patchCalls.get
    if disableFailCode != 502 || callsAfterDisableFail.size != 1 then
      failures := failures.push s!"sidecar parked: failed disable PATCH must return 502 after 1 call, got code={disableFailCode} calls={callsAfterDisableFail}"
    if (disableFailRaw.splitOn oauthOnly).length == 1 ||
       (disableFailRaw.splitOn "not cleared").length == 1 ||
       (disableFailRaw.splitOn "not disabled").length == 1 then
      failures := failures.push s!"sidecar parked: failed disable 502 must name {oauthOnly} and say cooldown was not cleared and login was not disabled, got {disableFailRaw}"
    if (disableFailRaw.splitOn "claude-secret-file.json").length > 1 ||
       (disableFailRaw.splitOn "owner-secret@fixture.invalid").length > 1 then
      failures := failures.push s!"sidecar parked: failed disable 502 leaked file name or email: {disableFailRaw}"
    if !(← cooldownsRef.get).isEmpty then
      failures := failures.push "sidecar parked: clear must remove Core's cooldowns before calling sidecar"
    disableFailRemaining.set 0

    -- Case 4a: Clear when first enable (`disabled: false`) fails, retry succeeds -> 204 (3 PATCH calls: true, false, false).
    patchCalls.set #[]
    enableFailRemaining.set 1
    let (retryClearCode, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
    let callsAfterRetry ← patchCalls.get
    if retryClearCode != 204 || callsAfterRetry.size != 3 then
      failures := failures.push s!"sidecar parked: clear with one transient enable failure must retry and succeed (204, 3 calls), got code={retryClearCode} calls={callsAfterRetry}"

    -- Case 4b: Clear when enable fails on both attempts -> 502 naming provider row id, stating login was left disabled
    -- and how to recover ("re-enable it in CLIProxyAPI"), never leaking file name or email.
    patchCalls.set #[]
    enableFailRemaining.set 2
    let (failClearCode, failClearBody) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
    let failClearRaw := renderCompact failClearBody
    let callsAfterFail ← patchCalls.get
    if failClearCode != 502 || callsAfterFail.size != 3 then
      failures := failures.push s!"sidecar parked: clear with persistent enable failure must return 502 after retry, got code={failClearCode} calls={callsAfterFail}"
    if (failClearRaw.splitOn oauthOnly).length == 1 ||
       (failClearRaw.splitOn "left disabled").length == 1 ||
       (failClearRaw.splitOn "re-enable it in CLIProxyAPI").length == 1 then
      failures := failures.push s!"sidecar parked: failed enable error must state login was left disabled, name {oauthOnly}, and advise re-enable it in CLIProxyAPI, got {failClearRaw}"
    if (failClearRaw.splitOn "claude-secret-file.json").length > 1 ||
       (failClearRaw.splitOn "owner-secret@fixture.invalid").length > 1 then
      failures := failures.push s!"sidecar parked: failed enable error leaked file name or email: {failClearRaw}"
    enableFailRemaining.set 0

    -- Case 4c: Closed shape on sidecar `reason` and `retry_at`:
    -- (a) free-string `reason` with marker -> defaults to `"credential_quota"` and marker never appears in reply;
    -- (b) free-string `retry_at` with marker -> falls back to computed UTC timestamp and marker never appears in reply;
    -- (c) valid slugs (`credential_quota`, `model_quota`) and valid `retry_at` (`2026-11-14T00:00:00Z`) pass through;
    -- (d) `reason` longer than 40 characters -> defaults to `"credential_quota"`.
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"owner-secret@fixture.invalid quota exceeded\",\"retry_at\":\"2026-11-14T00:00:00Z\",\"remaining_seconds\":471600}]}" ++
      "]}")
    let healthShapeA ← getJson app jwt "/api/model-routing/health" now
    let rawShapeA := renderCompact healthShapeA
    let rowShapeA := ((healthShapeA.asArr?.getD #[]).find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
    if rowShapeA.fieldStr? "parked_reason" != some "credential_quota" ||
       (rawShapeA.splitOn "owner-secret@fixture.invalid").length > 1 then
      failures := failures.push s!"sidecar shape (a): free-string reason must fall back to credential_quota and omit marker, got {rawShapeA}"

    let wallBeforeB ← nowEpoch
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[{\"scope\":\"credential\",\"reason\":\"credential_quota\",\"retry_at\":\"ask owner-secret@fixture.invalid\",\"remaining_seconds\":3600}]}" ++
      "]}")
    let healthShapeB ← getJson app jwt "/api/model-routing/health" now
    let wallAfterB ← nowEpoch
    let rawShapeB := renderCompact healthShapeB
    let rowShapeB := ((healthShapeB.asArr?.getD #[]).find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
    let expectedB1 := formatEpochIso8601Utc (wallBeforeB + 3600)
    let expectedB2 := formatEpochIso8601Utc (wallAfterB + 3600)
    let actualUntilB := (rowShapeB.fieldStr? "parked_until").getD ""
    if (actualUntilB != expectedB1 && actualUntilB != expectedB2) ||
       (rawShapeB.splitOn "owner-secret@fixture.invalid").length > 1 then
      failures := failures.push s!"sidecar shape (b): invalid retry_at must use computed UTC timestamp ({expectedB1}..{expectedB2}) and omit marker, got {rawShapeB}"

    for validReason in #["credential_quota", "model_quota"] do
      sidecarFilesJsonRef.set
        ("{\"files\":[" ++
          s!"\{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[\{\"scope\":\"credential\",\"reason\":\"{validReason}\",\"retry_at\":\"2026-11-14T00:00:00Z\",\"remaining_seconds\":471600}]}" ++
        "]}")
      let healthShapeC ← getJson app jwt "/api/model-routing/health" now
      let rowShapeC := ((healthShapeC.asArr?.getD #[]).find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
      if rowShapeC.fieldStr? "parked_reason" != some validReason ||
         rowShapeC.fieldStr? "parked_until" != some "2026-11-14T00:00:00Z" then
        failures := failures.push s!"sidecar shape (c): valid slug {validReason} and retry_at 2026-11-14T00:00:00Z must pass through unchanged, got {renderCompact rowShapeC}"

    let longReason := String.ofList (List.replicate 41 'a')
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        s!"\{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"error\",\"cooldowns\":[\{\"scope\":\"credential\",\"reason\":\"{longReason}\",\"retry_at\":\"2026-11-14T00:00:00Z\",\"remaining_seconds\":471600}]}" ++
      "]}")
    let healthShapeD ← getJson app jwt "/api/model-routing/health" now
    let rowShapeD := ((healthShapeD.asArr?.getD #[]).find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
    if rowShapeD.fieldStr? "parked_reason" != some "credential_quota" then
      failures := failures.push s!"sidecar shape (d): reason > 40 chars must fall back to credential_quota, got {renderCompact rowShapeD}"

    -- Case 5: Slow sidecar (> 2s) times out within 2s and leaves Core's own cooldowns intact.
    let wallNow ← nowEpoch
    cooldownsRef.set #[{ accountId := keyOwned, untilEpoch := wallNow + 900, reason := .serverError }]
    delayMs.set 3500
    let t0 ← IO.monoMsNow
    let slowHealth ← getJson app jwt "/api/model-routing/health" now
    let elapsed := (← IO.monoMsNow) - t0
    if elapsed > 2500 then
      failures := failures.push s!"sidecar parked: GET /api/model-routing/health waited {elapsed}ms (> 2s cap)"
    let slowRows := slowHealth.asArr?.getD #[]
    let keyRow := (slowRows.find? (fun v => v.fieldStr? "account_id" == some keyOwned)).getD .null
    let keyRem := (keyRow.fieldUInt64? "cooldown_secs_remaining").getD 0
    if keyRem < 890 || keyRem > 900 then
      failures := failures.push s!"sidecar parked: slow/unreachable sidecar must preserve Core cooldowns, got {keyRem}"
  finally
    cooldownsRef.set #[]
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origProvidersRaw
    stop.set true
    discard <| IO.wait server
    discard <| LeanSys.Posix.closeFd fd
    match priorBase with
    | some v => setenvVar "CLAUDE_CODE_PROXY_BASE_URL" v
    | none => unsetenvVar "CLAUDE_CODE_PROXY_BASE_URL"
    match priorKey with
    | some v => setenvVar "CLI_PROXY_MANAGEMENT_KEY" v
    | none => unsetenvVar "CLI_PROXY_MANAGEMENT_KEY"
  return failures

/-- R26: a provider-disabled login is terminal on `GET /api/model-routing/health`: no countdown,
    explicit `account_state`, and the provider's own message. Operator clear removes the terminal
    state. -/
private def r26DisabledProviderHealthContract
    (app : CoreAppState) (jwt : String) (tracker : ProviderHealthTracker) : IO (Array String) := do
  let mut failures : Array String := #[]
  let oauthOnly := "10000000-0000-4000-8000-000000000001"
  let providerMessage := "This account violated the Terms of Service"
  tracker.health.atomically do
    modify fun s => { s with accounts := s.accounts.filter (fun r => r.accountId != oauthOnly) }
  tracker.health.atomically do
    modify fun s => { s with accounts := s.accounts.push {
      accountId := oauthOnly, slotId := accountSlotId oauthOnly,
      disabledByProvider := true, disabledMessage := providerMessage, lastVerdictCode := 5
    } }
  let now : UInt64 := 0
  let before := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
  let row := (before.find? (fun v => v.fieldStr? "account_id" == some oauthOnly)).getD .null
  if row.fieldStr? "account_state" != some "disabled_by_provider" ||
     row.fieldBool? "disabled_by_provider" != some true ||
     row.fieldBool? "disabled" != some true ||
     row.fieldStr? "disabled_by_provider_message" != some providerMessage then
    failures := failures.push s!"R26 health: disabled account state/message missing, got {renderCompact row}"
  if (row.fieldUInt64? "cooldown_secs_remaining").getD 0 != 0 ||
     (row.fieldUInt64? "cooldown_remaining_secs").getD 0 != 0 ||
     (row.field? "parked_until") != some .null then
    failures := failures.push s!"R26 health: provider disable must have no cooldown countdown, got {renderCompact row}"
  let (clearCode, _) ← postJson app jwt s!"/api/model-routing/health/{oauthOnly}/clear" "" now
  let cleared ← lookupAccountHealthRecord tracker oauthOnly
  if clearCode != 204 || cleared.disabledByProvider then
    failures := failures.push
      s!"R26 health: operator clear must remove terminal disable, got code={clearCode} disabled={cleared.disabledByProvider}"
  return failures

/-- R26: toggling an OAuth-only Core row changes its matched sidecar login's `disabled` flag, and
    a disabled sidecar login with no Core row still appears in the provider list. -/
private def r26SidecarToggleAndOrphanContract
    (app : CoreAppState) (root jwt : String) : IO (Array String) := do
  let mut failures : Array String := #[]
  let oauthOnly := "10000000-0000-4000-8000-000000000001"
  let now : UInt64 := 0
  let (fd, port) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 16)
  let priorBase ← IO.getEnv "CLAUDE_CODE_PROXY_BASE_URL"
  let priorKey ← IO.getEnv "CLI_PROXY_MANAGEMENT_KEY"
  setenvVar "CLAUDE_CODE_PROXY_BASE_URL" s!"http://127.0.0.1:{port}"
  setenvVar "CLI_PROXY_MANAGEMENT_KEY" "fixture-only"
  let delayMs ← IO.mkRef (0 : UInt32)
  let patchBodies ← IO.mkRef (#[] : Array String)
  let sidecarFilesJsonRef ← IO.mkRef
    ("{\"files\":[" ++
      "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":false,\"status\":\"ok\",\"cooldowns\":[]}," ++
      "{\"name\":\"xai-orphan.json\",\"provider\":\"xai\",\"email\":\"orphan@fixture.invalid\",\"disabled\":true,\"status\":\"disabled\",\"cooldowns\":[]}" ++
    "]}")
  let failOrphanDelete ← IO.mkRef true
  let handler : String → String → IO (Nat × String) := fun reqLine reqBody => do
    if reqLine.startsWith "DELETE /v0/management/auth-files?name=xai-orphan.json " then
      if ← failOrphanDelete.get then return (503, "{}")
      IO.FS.removeFile s!"{root}/auth-empty/xai-orphan.json"
      return (200, "{}")
    if reqLine.startsWith "DELETE /v0/management/auth-files?name=antigravity-disabled-row.json " then
      IO.FS.removeFile s!"{root}/auth-empty/antigravity-disabled-row.json"
      return (200, "{}")
    if reqLine.startsWith "GET /v0/management/auth-files" then
      return (200, ← sidecarFilesJsonRef.get)
    if reqLine.startsWith "PATCH /v0/management/auth-files/status" then
      patchBodies.modify (·.push reqBody)
      return (200, "{\"status\":\"ok\"}")
    return (404, "{\"error\":\"not_found\"}")
  let handlerRef ← IO.mkRef handler
  let stop ← IO.mkRef false
  let server ← mockSidecarAuthFiles fd delayMs handlerRef stop
  let origProvidersRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  let .ok origArr := (OrbBin.Json.parse origProvidersRaw).map (fun j => j.asArr?.getD #[])
    | throw (IO.userError "R26 orig providers parse")
  let updated := origArr.map fun row =>
    if row.fieldStr? "id" == some oauthOnly then
      match row with
      | .obj kvs => .obj ((kvs.filter (fun (k, _) => k != "account_email")).push ("account_email", .str "owner-secret@fixture.invalid"))
      | other => other
    else row
  let orphanPath := s!"{root}/auth-empty/xai-orphan.json"
  let agRowId := "10000000-0000-4000-8000-000000000099"
  let agAuthPath := s!"{root}/auth-empty/antigravity-disabled-row.json"
  let agSiblingPath := s!"{root}/auth-empty/antigravity-active-sibling.json"
  let supersededPath := s!"{root}/auth-empty/claude-superseded.json"
  let agLegacy := JVal.obj #[
    ("id", .str agRowId), ("provider_type", .str "antigravity"), ("name", .str "Antigravity disabled fixture"),
    ("enabled", .bool false), ("account_email", .str "ag-disabled@fixture.invalid"),
    ("cli_proxy_auth_file", .str "antigravity-disabled-row.json")
  ]
  try
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" (renderCompact (.arr (updated.push agLegacy)))
    match ← upsertAIProvider app.store {
        id := oauthOnly, providerType := "anthropic", name := "Anthropic fixture",
        apiKey := "cli-proxy-managed", updatedAt := "1700001000" } with
    | .error e => throw (IO.userError s!"R26 seed provider failed: {e}")
    | .ok () => pure ()
    match ← upsertAIProvider app.store {
        id := agRowId, providerType := "antigravity", name := "Antigravity disabled fixture",
        enabled := false, apiKey := "", updatedAt := "1700001000" } with
    | .error e => throw (IO.userError s!"R26 seed antigravity provider failed: {e}")
    | .ok () => pure ()
    IO.FS.writeFile orphanPath
      "{\"type\":\"xai\",\"email\":\"orphan@fixture.invalid\",\"disabled\":true}"
    IO.FS.writeFile agAuthPath
      "{\"type\":\"antigravity\",\"email\":\"ag-disabled@fixture.invalid\",\"prefix\":\"antigravity\",\"access_token\":\"fixture-only\",\"disabled\":true}"
    IO.FS.writeFile supersededPath
      "{\"type\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":true}"
    let listed := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
    let orphanId := "cliproxyapi:xai:fb5d024d63da95145145c8093f7628bf4ebfe247900470810378269f4cd6da00"
    let orphan := (listed.find? (fun v => v.fieldStr? "id" == some orphanId)).getD .null
    if orphan.isNull then
      failures := failures.push "R26 sidecar: a disabled sidecar login with no Core row must be listed"
    let agMatches := listed.filter (fun v => v.fieldStr? "account_email" == some "ag-disabled@fixture.invalid")
    if agMatches.size != 1 || agMatches[0]!.fieldStr? "id" != some agRowId ||
       agMatches[0]!.fieldBool? "has_oauth" != some true then
      failures := failures.push s!"R26 sidecar: disabled Core row with disabled on-disk auth file must appear once with has_oauth=true, got {renderCompact (.arr agMatches)}"
    let ownerMatches := listed.filter (fun v => v.fieldStr? "account_email" == some "owner-secret@fixture.invalid")
    if ownerMatches.size != 1 || ownerMatches[0]!.fieldStr? "id" != some oauthOnly then
      failures := failures.push s!"R26 sidecar: superseded disabled sidecar file must not duplicate an already-hydrated account, got {renderCompact (.arr ownerMatches)}"
    let healthRows := (← getJson app jwt "/api/model-routing/health" now).asArr?.getD #[]
    let orphanHealth := (healthRows.find? (fun v => v.fieldStr? "account_id" == some orphanId)).getD .null
    if orphanHealth.fieldStr? "account_state" != some "disabled" ||
       orphanHealth.fieldBool? "disabled" != some true ||
       (orphanHealth.fieldUInt64? "cooldown_secs_remaining").getD 0 != 0 then
      failures := failures.push s!"R26 sidecar: orphan disabled login health must be disabled without countdown, got {renderCompact orphanHealth}"

    patchBodies.set #[]
    let (disableCode, _) ← putJson app jwt s!"/api/ai/providers/{oauthOnly}" "{\"enabled\":false}" now
    let disableBodies ← patchBodies.get
    if disableCode != 200 || disableBodies.size != 1 ||
       (disableBodies[0]!.splitOn "\"name\":\"claude-secret-file.json\"").length != 2 ||
       (disableBodies[0]!.splitOn "\"disabled\":true").length != 2 then
      failures := failures.push s!"R26 sidecar: disabling the Core row must disable its login once, got code={disableCode} bodies={disableBodies}"
    sidecarFilesJsonRef.set
      ("{\"files\":[" ++
        "{\"name\":\"claude-secret-file.json\",\"provider\":\"claude\",\"email\":\"owner-secret@fixture.invalid\",\"disabled\":true,\"status\":\"disabled\",\"cooldowns\":[]}," ++
        "{\"name\":\"antigravity-disabled-row.json\",\"provider\":\"antigravity\",\"email\":\"ag-disabled@fixture.invalid\",\"disabled\":true,\"status\":\"disabled\",\"cooldowns\":[]}," ++
        "{\"name\":\"xai-orphan.json\",\"provider\":\"xai\",\"email\":\"orphan@fixture.invalid\",\"disabled\":true,\"status\":\"disabled\",\"cooldowns\":[]}" ++
      "]}")

    patchBodies.set #[]
    let (enableCode, _) ← putJson app jwt s!"/api/ai/providers/{oauthOnly}" "{\"enabled\":true}" now
    let enableBodies ← patchBodies.get
    if enableCode != 200 || enableBodies.size != 1 ||
       (enableBodies[0]!.splitOn "\"name\":\"claude-secret-file.json\"").length != 2 ||
       (enableBodies[0]!.splitOn "\"disabled\":false").length != 2 then
      failures := failures.push s!"R26 sidecar: re-enabling the Core row must re-enable its login once, got code={enableCode} bodies={enableBodies}"

    patchBodies.set #[]
    let (enableAgCode, _) ← putJson app jwt s!"/api/ai/providers/{agRowId}" "{\"enabled\":true}" now
    let enableAgBodies ← patchBodies.get
    if enableAgCode != 200 || enableAgBodies.size != 1 ||
       (enableAgBodies[0]!.splitOn "\"name\":\"antigravity-disabled-row.json\"").length != 2 ||
       (enableAgBodies[0]!.splitOn "\"disabled\":false").length != 2 then
      failures := failures.push s!"R26 sidecar: re-enabling a disabled Antigravity row (apiKey=\"\") must re-enable its sidecar login once, got code={enableAgCode} bodies={enableAgBodies}"

    let deleteStatus (id : String) : IO Nat := do
      let raw := s!"DELETE /api/ai/providers/{id} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
      let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError "delete request parse failed")
      let .ok resp ← dispatchCoreRequest app req now | throw (IO.userError "delete dispatch failed")
      return resp.status
    if (← deleteStatus orphanId) != 502 then
      failures := failures.push "A failed sidecar deletion must be reported"
    -- A same-email active file is eligible for display fallback. The explicit disabled
    -- filename still identifies the only credential this row can delete.
    IO.FS.writeFile agSiblingPath
      "{\"type\":\"antigravity\",\"email\":\"ag-disabled@fixture.invalid\",\"disabled\":false}"
    if (← deleteStatus agRowId) != 200 then
      failures := failures.push "Deleting a disabled credential must delete its sidecar file"
    let after := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
    if (← (System.FilePath.mk agAuthPath).pathExists) || !(← (System.FilePath.mk agSiblingPath).pathExists) ||
       after.any (fun row => row.fieldStr? "id" == some agRowId) ||
       !after.any (fun row => row.fieldStr? "id" == some orphanId) then
      failures := failures.push "Refresh after delete must preserve siblings and never resurrect the deleted login"
    failOrphanDelete.set false
    let retryCode ← deleteStatus orphanId
    let refreshed := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
    if retryCode != 200 || refreshed.any (fun row => row.fieldStr? "id" == some orphanId) then
      failures := failures.push "Retrying deletion of a disabled orphan must remove it from the next list"
  finally
    discard <| deleteAIProvider app.store oauthOnly
    discard <| deleteAIProvider app.store agRowId
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origProvidersRaw
    for p in #[orphanPath, agAuthPath, agSiblingPath, supersededPath] do
      discard <| (IO.FS.removeFile p).toBaseIO
    stop.set true
    discard <| IO.wait server
    discard <| LeanSys.Posix.closeFd fd
    match priorBase with
    | some v => setenvVar "CLAUDE_CODE_PROXY_BASE_URL" v
    | none => unsetenvVar "CLAUDE_CODE_PROXY_BASE_URL"
    match priorKey with
    | some v => setenvVar "CLI_PROXY_MANAGEMENT_KEY" v
    | none => unsetenvVar "CLI_PROXY_MANAGEMENT_KEY"
  return failures

/-- Contract test for `GET /api/ai/proxy/health`: verifies the additive client-read
    fields (`since`, `groups`, `chains`, and `totals.{ok,retried,errors,ttft_p50_ms,ttft_p95_ms,latency_p50_ms,latency_p95_ms}`,
    with `fell_back` omitted because Core never writes `fallback_depth`) alongside existing keys. -/
private def proxyHealthClientShapeContract (app : CoreAppState) (store : CoreStore) (jwt : String)
    (now : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let wallNow ← nowEpoch
  let tsRecent := formatEpochIso8601Utc (wallNow - 60)
  noteInference store "fixture" 2 "req:1" true false false
  noteInference store "fixture" 2 "req:2" true false false
  noteInference store "fixture" 2 "req:1" false false true 500
  unless (← readInferenceLabel store "fixture" 2).startsWith "Provider returned HTTP 500" do
    failures := failures.push "delayed 500 missing from concurrent inference"
  noteInference store "fixture" 2 "req:2" false true false
  unless (← readInferenceLabel store "fixture" 2) == "Streaming" do
    failures := failures.push "provider recovery did not supersede failure"
  noteInference store "fixture" 2 "req:2" false true true 200
  unless (← readInferenceLabel store "fixture" 2).isEmpty do
    failures := failures.push "finished response still shown as streaming"
  discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
  discard <| execParamQuery store.missionsDb
    ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,account_id,model,status,http_status,retries,ttft_ms,total_ms,fallback_depth,stream,superseded) VALUES" ++
     "(?1,'builtin/smart','anthropic','10000000-0000-4000-8000-000000000001','claude-sonnet-4-5','ok',200,0,110,450,0,1,0)," ++
     "(?1,'builtin/smart','anthropic','10000000-0000-4000-8000-000000000001','claude-sonnet-4-5','error',502,2,0,900,1,1,0);")
    #[tsRecent]
  try
    let h24 ← getJson app jwt "/api/ai/proxy/health?window=24h" now
    if h24.field? "since" != h24.field? "window_start" || (h24.fieldStr? "since").isNone then
      failures := failures.push s!"proxy/health: expected since == window_start (non-null for 24h), got {renderCompact h24}"
    let hAll ← getJson app jwt "/api/ai/proxy/health?window=all" now
    if hAll.field? "since" != some .null || hAll.field? "window_start" != some .null then
      failures := failures.push s!"proxy/health: expected since == null for window=all, got {renderCompact hAll}"
    let tot := h24.fieldOrNull "totals"
    let byStatusOk := (tot.fieldOrNull "by_status").fieldNat? "ok"
    if tot.fieldNat? "requests" != some 2 ||
       tot.fieldNat? "succeeded" != some 1 ||
       tot.fieldNat? "failed" != some 1 ||
       tot.fieldNat? "ok" != byStatusOk ||
       tot.fieldNat? "ok" != some 1 then
      failures := failures.push s!"proxy/health: totals.ok must equal by_status.ok (1) and requests=2, got {renderCompact tot}"
    if tot.fieldNat? "retried" != some 1 ||
       tot.fieldNat? "retried_requests" != some 1 ||
       tot.fieldNat? "total_retries" != some 2 ||
       (tot.field? "fell_back").isSome then
      failures := failures.push s!"proxy/health: totals.retried must be 1 (retried_requests=1, total_retries=2) and fell_back omitted, got {renderCompact tot}"
    if tot.field? "success_rate" != some (.num "0.500000") && tot.field? "success_rate" != some (.num "0.5") then
      failures := failures.push s!"proxy/health: totals.success_rate must be 0.5 for 1 ok of 2 requests, got {renderCompact tot}"
    let ttftP50 := (tot.fieldOrNull "ttft_ms").field? "p50"
    let ttftP95 := (tot.fieldOrNull "ttft_ms").field? "p95"
    let totalP50 := (tot.fieldOrNull "total_ms").field? "p50"
    let totalP95 := (tot.fieldOrNull "total_ms").field? "p95"
    if tot.field? "ttft_p50_ms" != ttftP50 ||
       tot.field? "ttft_p95_ms" != ttftP95 ||
       tot.field? "latency_p50_ms" != totalP50 ||
       tot.field? "latency_p95_ms" != totalP95 then
      failures := failures.push s!"proxy/health: totals ttft/latency p50/p95 must match ttft_ms/total_ms p50/p95, got {renderCompact tot}"
    if (tot.fieldOrNull "errors").asObj?.isNone ||
       (tot.fieldOrNull "errors").fieldNat? "server_error:502" != some 1 then
      failures := failures.push s!"proxy/health: totals.errors must map server_error:502 -> 1, got {renderCompact tot}"
    let some groups := h24.fieldArr? "groups"
      | failures := failures.push s!"proxy/health: expected groups array, got {renderCompact h24}"; return failures
    let some chains := h24.fieldArr? "chains"
      | failures := failures.push s!"proxy/health: expected chains array, got {renderCompact h24}"; return failures
    if groups.size != 1 then
      failures := failures.push s!"proxy/health: expected 1 group row from proxy_outcomes, got {groups.size}: {renderCompact (.arr groups)}"
    else
      let g := groups[0]!
      if g.fieldStr? "provider" != some "anthropic" ||
         g.fieldStr? "model" != some "claude-sonnet-4-5" ||
         g.fieldStr? "account_id" != some "10000000-0000-4000-8000-000000000001" ||
         g.fieldNat? "requests" != some 2 ||
         g.fieldNat? "ok" != some 1 ||
         g.fieldNat? "retried" != some 1 ||
         (g.field? "fell_back").isSome ||
         (g.fieldArr? "flags").isNone ||
         (g.fieldOrNull "errors").fieldNat? "server_error:502" != some 1 then
        failures := failures.push s!"proxy/health: group row missing client ReliabilityGroup fields or wrong retried/errors, got {renderCompact g}"
    if chains.size != 1 then
      failures := failures.push s!"proxy/health: expected 1 chain row from proxy_outcomes, got {chains.size}: {renderCompact (.arr chains)}"
    else
      let c := chains[0]!
      if c.fieldStr? "chain_id" != some "builtin/smart" ||
         c.fieldNat? "requests" != some 2 ||
         c.fieldNat? "ok" != some 1 ||
         c.fieldNat? "retried" != some 1 ||
         (c.field? "fell_back").isSome ||
         (c.fieldOrNull "errors").fieldNat? "server_error:502" != some 1 then
        failures := failures.push s!"proxy/health: chain row missing client ChainReliability fields or wrong retried/errors, got {renderCompact c}"
    let stalled := fun (body : JVal) =>
      ((body.fieldArr? "groups").getD #[]).any fun g =>
        ((g.fieldArr? "flags").getD #[]).contains (.str "stalls")
    if stalled h24 then failures := failures.push "quick 502 was marked as a stall"
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,model,status,http_status,total_ms) VALUES" ++
       "(?1,'fixture','fixture','slow','error',500,408000),(?1,'fixture','fixture','slow','error',500,407000);")
      #[tsRecent]
    let slow ← getJson app jwt "/api/ai/proxy/health?window=24h" now
    if !stalled slow then failures := failures.push "missing slow provider failure flag"
    discard <| execParamQuery store.missionsDb
      "UPDATE proxy_outcomes SET timestamp=?1 WHERE model='slow';" #[formatEpochIso8601Utc (wallNow - 1200)]
    let aged ← getJson app jwt "/api/ai/proxy/health?window=24h" now
    if stalled aged then failures := failures.push "expired provider failure flag"
  finally
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
  return failures

private def usageSummaryAccountingContract (app : CoreAppState) (store : CoreStore) (jwt : String)
    (now wallNow : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  -- A cached prompt counts once and reasoning is already part of output.
  let usage := extractProxyUsage
    "{\"usage\":{\"input_tokens\":13,\"input_tokens_details\":{\"cached_tokens\":3},\"output_tokens\":6,\"output_tokens_details\":{\"reasoning_tokens\":2}}}".toUTF8
  let path := "/api/ai/usage/summary?window=24h&model=gpt-6-astra"
  for provider in #["openai", "openrouter"] do
    recordProxyUsage store wallNow "gpt-6-astra" provider "acct" "" "" "api" usage
  let summary ← getJson app jwt path now
  let models := (summary.fieldArr? "by_model").getD #[]
  let recent := (summary.fieldArr? "recent").getD #[]
  if models.size != 1 || models[0]!.field? "provider" != some .null ||
      models[0]!.fieldNat? "requests" != some 2 || models[0]!.fieldNat? "total_tokens" != some 38 ||
      models[0]!.fieldNat? "billable_tokens" != some 32 || models[0]!.fieldNat? "reasoning_tokens" != some 4 ||
      recent.size != 2 || !recent.all (fun r => r.fieldNat? "total_tokens" == some 19) then
    failures := failures.push s!"usage/summary: mixed providers or repeated reasoning in {renderCompact summary}"
  let filtered ← getJson app jwt (path ++ "&provider=openai") now
  let single := (filtered.fieldArr? "by_model").getD #[]
  if single.size != 1 || single[0]!.fieldStr? "provider" != some "openai" ||
      single[0]!.fieldNat? "total_tokens" != some 19 then
    failures := failures.push s!"usage/summary: filtered model attribution in {renderCompact filtered}"
  -- Put one event in each intersected hour with a spare hour of window
  -- slack so this assertion does not depend on the current minute.
  let .ok _ ← execParamQuery store.missionsDb
    ("WITH RECURSIVE hours(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM hours WHERE i<168) " ++
     "INSERT INTO proxy_usage(timestamp,model,input_tokens,provider,account_id) " ++
     "SELECT strftime('%Y-%m-%dT%H:%M:%SZ',CAST(?1 AS INTEGER)-3600*i,'unixepoch')," ++
     "'gemini-hourly',1,'antigravity','native:antigravity' FROM hours;") #[toString wallNow]
    | throw (IO.userError "hourly usage fixture failed")
  let hourly ← getJson app jwt "/api/ai/usage/summary?window=169h&model=gemini-hourly" now
  if ((hourly.fieldArr? "by_hour").getD #[]).size != 169 ||
      (hourly.fieldOrNull "totals").fieldNat? "requests" != some 169 then
    failures := failures.push "usage/summary: missing the first partial hour of a rolling week"
  return failures

/-- Contract test for `GET /api/ai/usage/summary`: verifies additive client-read fields
    (`since`, `by_route`, `by_root_mission`, `by_hour`, `by_mission`, flattened `UsageTotals`
    field `requests` on `totals`/`today`/`this_week` and every group/day/hour row,
    `model`/`provider`/`source` on `by_model`, and `by_day` populated even when `compact=true`,
    while unsettled pricing fields `cost_cents`, `unknown_cost_requests`, and `cost_status`
    remain absent). -/
private def usageSummaryClientShapeContract (app : CoreAppState) (store : CoreStore) (jwt : String)
    (now : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let wallNow ← nowEpoch
  let tsRecentSec := if wallNow % 86400 == 0 then wallNow else wallNow - 1
  let tsRecent := formatEpochIso8601Utc tsRecentSec
  let ts20d := formatEpochIso8601Utc (wallNow - 20 * 86400)
  let dayPrefix := (tsRecent.take 10).toString
  let day20dPrefix := (ts20d.take 10).toString
  let hourPrefix := (tsRecent.take 13).toString
  discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
  discard <| execParamQuery store.missionsDb
    "DELETE FROM missions WHERE id IN ('m-usage-1','m-usage-sub-1','m-usage-sub-2','m-usage-2','m-usage-2-sub','m-usage-3');" #[]
  discard <| execParamQuery store.missionsDb
    ("INSERT INTO missions(id,parent_mission_id) VALUES" ++
     "('m-usage-1',NULL),('m-usage-sub-1','m-usage-1'),('m-usage-sub-2','m-usage-sub-1')," ++
     "('m-usage-2',NULL),('m-usage-2-sub','m-usage-2')," ++
     "('m-usage-3',NULL);") #[]
  discard <| execParamQuery store.missionsDb
    ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cache_creation_tokens,cache_read_tokens,cost_cents,provider,account_id,api_key_id,api_key_name,mission_id,caller_kind,purpose,reasoning_tokens,account_bound) VALUES" ++
     "(?1,'claude-sonnet-4-5',25,15,10,20,15,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'remote-launch:m-usage-1','m-usage-1','mission','turn',5,1)," ++
     "(?1,'claude-sonnet-4-5',95,65,0,10,8,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'remote-launch:m-usage-sub-1','m-usage-sub-1','subagent','turn',0,1)," ++
     "(?1,'claude-sonnet-4-5',85,55,0,5,3,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'remote-launch:m-usage-sub-2','m-usage-sub-2','subagent','turn',0,1)," ++
     "(?1,'claude-sonnet-4-5',100,65,0,0,10,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'remote-launch:m-usage-2','m-usage-2','mission','turn',0,1)," ++
     "(?1,'claude-sonnet-4-5',100,75,0,0,6,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'remote-launch:m-usage-2-sub','m-usage-2-sub','subagent','turn',0,1)," ++
     "(?1,'claude-sonnet-4-5',130,50,0,0,9,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'remote-launch:m-usage-3','m-usage-3','mission','turn',0,1)," ++
     "(?1,'claude-sonnet-4-5',100,80,0,0,4,'anthropic','10000000-0000-4000-8000-000000000001',NULL,'',NULL,'api','turn',0,1);")
    #[tsRecent]
  try
    let s24 ← getJson app jwt "/api/ai/usage/summary?window=24h" now
    let rendered24 := renderCompact s24
    if (rendered24.splitOn "remote-launch:").length > 1 then
      failures := failures.push s!"usage/summary: reply leaked execution key remote-launch:, got {rendered24}"
    if s24.field? "since" != s24.field? "window_start" || (s24.fieldStr? "since").isNone then
      failures := failures.push s!"usage/summary: expected since == window_start (non-null for 24h), got {rendered24}"
    if (s24.field? "cost_status").isSome then
      failures := failures.push s!"usage/summary: cost_status must remain absent, got {rendered24}"
    if s24.fieldArr? "by_api_key" != some #[] ||
       (s24.fieldOrNull "filters_available").fieldArr? "api_keys" != some #[] then
      failures := failures.push s!"usage/summary: by_api_key and filters_available.api_keys must be empty, got {rendered24}"
    let sAll ← getJson app jwt "/api/ai/usage/summary?window=all" now
    if sAll.field? "since" != some .null || sAll.field? "window_start" != some .null then
      failures := failures.push s!"usage/summary: expected since == null for window=all, got {renderCompact sAll}"
    for tKey in #["totals", "today", "this_week"] do
      let t := s24.fieldOrNull tKey
      if t.fieldNat? "requests" != t.fieldNat? "events" ||
         t.fieldNat? "requests" != some 7 ||
         t.fieldNat? "recorded_cost_cents" != some 55 ||
         (t.field? "cost_cents").isSome ||
         (t.field? "unknown_cost_requests").isSome then
        failures := failures.push s!"usage/summary: {tKey} expected requests==events==7 and absent cost_cents/unknown_cost_requests, got {renderCompact t}"
    let some bySource := s24.fieldArr? "by_source"
      | failures := failures.push s!"usage/summary: expected by_source array, got {rendered24}"; return failures
    if bySource.size != 1 ||
       bySource[0]!.fieldStr? "key" != some "router" ||
       bySource[0]!.fieldStr? "label" != some "Router" ||
       bySource[0]!.fieldNat? "requests" != some 7 then
      failures := failures.push s!"usage/summary: expected single by_source row (router, requests=7), got {renderCompact (.arr bySource)}"
    let some byModel := s24.fieldArr? "by_model"
      | failures := failures.push s!"usage/summary: expected by_model array, got {rendered24}"; return failures
    if byModel.size != 1 then
      failures := failures.push s!"usage/summary: expected 1 by_model row, got {renderCompact (.arr byModel)}"
    else
      let m := byModel[0]!
      if m.fieldStr? "model" != some "claude-sonnet-4-5" ||
         m.fieldStr? "provider" != some "anthropic" ||
         m.fieldStr? "source" != some "router" ||
         m.fieldNat? "requests" != some 7 ||
         (m.field? "cost_cents").isSome ||
         (m.field? "unknown_cost_requests").isSome ||
         (m.field? "cost_status").isSome then
        failures := failures.push s!"usage/summary: by_model[0] unexpected ModelUsage fields, got {renderCompact m}"
    for gKey in #["by_provider", "by_source", "by_route", "by_caller_kind", "by_purpose", "by_mission", "by_root_mission", "by_account"] do
      let some arr := s24.fieldArr? gKey
        | failures := failures.push s!"usage/summary: expected {gKey} array, got {rendered24}"
      if arr.isEmpty then
        failures := failures.push s!"usage/summary: expected non-empty {gKey} for seeded proxy_usage row"
      else
        for g in arr do
          if g.fieldNat? "requests" != g.fieldNat? "events" ||
             (g.field? "cost_cents").isSome ||
             (g.field? "unknown_cost_requests").isSome ||
             (g.field? "cost_status").isSome then
            failures := failures.push s!"usage/summary: {gKey} row unexpected UsageTotals fields, got {renderCompact g}"
    let some byMission := s24.fieldArr? "by_mission"
      | failures := failures.push s!"usage/summary: expected by_mission array, got {rendered24}"; return failures
    if byMission.size != 7 ||
       !(byMission.any (fun g => g.field? "key" == some .null && g.field? "label" == some .null && g.fieldNat? "requests" == some 1)) ||
       !(byMission.any (fun g => g.fieldStr? "key" == some "m-usage-1" && g.fieldNat? "requests" == some 1)) ||
       !(byMission.any (fun g => g.fieldStr? "key" == some "m-usage-sub-1" && g.fieldNat? "requests" == some 1)) ||
       !(byMission.any (fun g => g.fieldStr? "key" == some "m-usage-sub-2" && g.fieldNat? "requests" == some 1)) then
      failures := failures.push s!"usage/summary: by_mission expected 7 buckets including m-usage-1, m-usage-sub-1, m-usage-sub-2, and null, got {renderCompact (.arr byMission)}"
    let some byRootMission := s24.fieldArr? "by_root_mission"
      | failures := failures.push s!"usage/summary: expected by_root_mission array, got {rendered24}"; return failures
    let rootM1 := (byRootMission.find? (fun g => g.fieldStr? "key" == some "m-usage-1")).getD .null
    if rootM1.fieldStr? "key" != some "m-usage-1" ||
       rootM1.fieldStr? "label" != some "m-usage-1" ||
       rootM1.fieldNat? "requests" != some 3 ||
       rootM1.fieldNat? "input_tokens" != some 205 then
      failures := failures.push s!"usage/summary (a): root row m-usage-1 must have key == label == m-usage-1 (requests=3, input=205) even when child bucket is larger than parent, got {renderCompact rootM1}"
    let rootTotals : Array Nat := byRootMission.map (fun g => (g.fieldNat? "input_tokens").getD 0 + (g.fieldNat? "output_tokens").getD 0)
    let mut nonIncreasing := true
    for idx in [1:rootTotals.size] do
      if rootTotals[idx]! > rootTotals[idx - 1]! then
        nonIncreasing := false
    let sTop2 ← getJson app jwt "/api/ai/usage/summary?window=24h&top_limit=2" now
    let rootTop2 := (sTop2.fieldArr? "by_root_mission").getD #[]
    let top2Totals : Array Nat := rootTop2.map (fun g => (g.fieldNat? "input_tokens").getD 0 + (g.fieldNat? "output_tokens").getD 0)
    if byRootMission.size != 4 || !nonIncreasing || top2Totals != #[340, 340] ||
       !(byRootMission.any (fun g => g.field? "key" == some .null && g.fieldNat? "requests" == some 1)) then
      failures := failures.push s!"usage/summary (b): by_root_mission must be in non-increasing input+output order (got totals={rootTotals}) and top_limit=2 must return the two largest [340, 340] (got {top2Totals}): {renderCompact (.arr byRootMission)}"
    let some byDay := s24.fieldArr? "by_day"
      | failures := failures.push s!"usage/summary: expected by_day array, got {rendered24}"; return failures
    if byDay.size != 1 then
      failures := failures.push s!"usage/summary: expected 1 by_day row, got {renderCompact (.arr byDay)}"
    else
      let d := byDay[0]!
      if d.fieldStr? "day" != some dayPrefix ||
         d.fieldNat? "requests" != some 7 ||
         d.fieldNat? "router_requests" != some 7 ||
         (d.field? "cost_cents").isSome ||
         (d.field? "unknown_cost_requests").isSome ||
         (d.fieldOrNull "by_caller_kind").fieldNat? "mission" != some 3 ||
         (d.fieldOrNull "by_caller_kind").fieldNat? "subagent" != some 3 ||
         (d.fieldOrNull "by_caller_kind").fieldNat? "api" != some 1 ||
         (d.fieldOrNull "totals").fieldNat? "requests" != some 7 then
        failures := failures.push s!"usage/summary: by_day[0] unexpected DayUsage fields, got {renderCompact d}"
    let some byHour := s24.fieldArr? "by_hour"
      | failures := failures.push s!"usage/summary: expected by_hour array, got {rendered24}"; return failures
    if byHour.size != 1 then
      failures := failures.push s!"usage/summary: expected 1 by_hour row, got {renderCompact (.arr byHour)}"
    else
      let h := byHour[0]!
      if h.fieldStr? "hour" != some hourPrefix ||
         h.fieldNat? "requests" != some 7 ||
         h.fieldNat? "router_requests" != some 7 ||
         (h.field? "cost_cents").isSome ||
         (h.field? "unknown_cost_requests").isSome ||
         (h.fieldOrNull "by_caller_kind").fieldNat? "mission" != some 3 then
        failures := failures.push s!"usage/summary: by_hour[0] unexpected HourUsage fields, got {renderCompact h}"
    -- Mobile compact query (`compact=true&top_limit=5`) reads `by_day` and `by_mission[].requests`
    let sCompact ← getJson app jwt "/api/ai/usage/summary?window=7d&compact=true&top_limit=5" now
    let some cDays := sCompact.fieldArr? "by_day"
      | failures := failures.push s!"usage/summary compact: expected by_day array, got {renderCompact sCompact}"; return failures
    let some cMissions := sCompact.fieldArr? "by_mission"
      | failures := failures.push s!"usage/summary compact: expected by_mission array, got {renderCompact sCompact}"; return failures
    if cDays.size != 1 || cDays[0]!.fieldNat? "requests" != some 7 ||
       cMissions.size != 5 then
      failures := failures.push s!"usage/summary compact: expected populated by_day and by_mission with requests, got {renderCompact sCompact}"
    -- Window > 14 days (`window=30d`) must include days older than 14 days even when 15 newer days exist
    for dIdx in [1:16] do
      let tsMid := formatEpochIso8601Utc (wallNow - dIdx.toUInt64 * 86400)
      discard <| execParamQuery store.missionsDb
        ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cost_cents,provider,account_id,mission_id,caller_kind,purpose) " ++
         "VALUES(?1,'claude-sonnet-4-5',10,10,1,'anthropic','10000000-0000-4000-8000-000000000001','m-usage-1','mission','turn');")
        #[tsMid]
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cost_cents,provider,account_id,mission_id,caller_kind,purpose) " ++
       "VALUES(?1,'claude-sonnet-4-5',10,10,1,'anthropic','10000000-0000-4000-8000-000000000001','m-usage-1','mission','turn');")
      #[ts20d]
    let s30d ← getJson app jwt "/api/ai/usage/summary?window=30d" now
    let days30 := (s30d.fieldArr? "by_day").getD #[]
    if !(days30.any (fun d => d.fieldStr? "day" == some day20dPrefix)) then
      failures := failures.push s!"usage/summary: window=30d by_day missing 20-day-old row ({day20dPrefix}), got {days30.size} days: {renderCompact (.arr days30)}"
    failures := failures ++ (← usageSummaryAccountingContract app store jwt now wallNow)
  finally
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
    discard <| execParamQuery store.missionsDb
      "DELETE FROM missions WHERE id IN ('m-usage-1','m-usage-sub-1','m-usage-sub-2','m-usage-2','m-usage-2-sub','m-usage-3','m-usage-4');" #[]
  return failures

/-- PROV06/PROV07/PROV08/PROV09/PROV10/PROV11: pure provider usage projections and live
    usage fetcher contracts against a local loopback server (zero external vendor probes). -/
private def providerUsageFetchersContract : IO (Array String) := do
  let failuresRef ← IO.mkRef (#[] : Array String)
  let must (cond : Bool) (msg : String) : IO Unit := do
    if !cond then failuresRef.modify (·.push s!"usage-fetchers: {msg}")

  -- 1. Muse Code projection (`projectMuseCodeUsage`):
  --    - `subs_tier_name` -> `muse_plan`
  --    - `is_subs_active` -> `muse_subscription_active` (never default true when absent!)
  --    - `subs_usage.window` -> `muse_5h_used_percent`, `muse_5h_reset`
  --    - `subs_usage.weekly` -> `muse_weekly_used_percent`, `muse_weekly_reset`
  --    - Idle response (no windows) -> `usage_note`, no fake `muse_subscription_active`
  let .ok museActiveRaw := OrbBin.Json.parse
      "{\"subs_tier_name\":\"Muse Pro\",\"is_subs_active\":true,\"subs_usage\":{\"window\":{\"used_percent\":42.5,\"resets_at\":1780003600},\"weekly\":{\"used_percent\":85,\"resets_at\":1780500000}}}"
    | throw (IO.userError "museActiveRaw parse failed")
  let (museFields, museWins, musePrimary) := projectMuseCodeUsage museActiveRaw
  let museObj := JVal.obj museFields
  must (museObj.fieldStr? "muse_plan" == some "Muse Pro")
    s!"muse_plan expected 'Muse Pro', got {museObj.fieldStr? "muse_plan"}"
  must (museObj.fieldBool? "muse_subscription_active" == some true)
    s!"muse_subscription_active expected true, got {museObj.fieldBool? "muse_subscription_active"}"
  must (museObj.field? "muse_5h_used_percent" == some (.num "42.5"))
    s!"muse_5h_used_percent expected 42.5, got {renderCompact (museObj.fieldOrNull "muse_5h_used_percent")}"
  must (museObj.fieldInt? "muse_5h_reset" == some 1780003600)
    s!"muse_5h_reset expected 1780003600, got {museObj.fieldInt? "muse_5h_reset"}"
  must (museObj.field? "muse_weekly_used_percent" == some (.num "85"))
    s!"muse_weekly_used_percent expected 85, got {renderCompact (museObj.fieldOrNull "muse_weekly_used_percent")}"
  must (museObj.fieldInt? "muse_weekly_reset" == some 1780500000)
    s!"muse_weekly_reset expected 1780500000, got {museObj.fieldInt? "muse_weekly_reset"}"
  must ((museObj.field? "usage_note").isNone)
    "muse active windows must not emit idle usage_note"
  must (museWins.size == 2 && musePrimary == .str "muse_weekly")
    s!"muse optimize windows expected 2 with primary muse_weekly (tighter 15% rem vs 58% rem), got size={museWins.size} primary={renderCompact musePrimary}"

  let (museIdleFields, museIdleWins, _) := projectMuseCodeUsage (.obj #[("subs_tier_name", .str "Muse Team")])
  let museIdleObj := JVal.obj museIdleFields
  must (museIdleObj.fieldStr? "muse_plan" == some "Muse Team")
    "muse idle must preserve muse_plan"
  must ((museIdleObj.field? "muse_subscription_active").isNone)
    "muse idle without is_subs_active must NOT fabricate muse_subscription_active=true"
  must (museIdleObj.fieldStr? "usage_note" == some "No Muse Code usage in the current window.")
    s!"muse idle expected usage_note, got {museIdleObj.fieldStr? "usage_note"}"
  must (museIdleWins.isEmpty)
    "muse idle must not emit fake 0% optimize windows"

  -- 2. Kimi Coding usage projection (`projectKimiUsage`):
  --    - `usage` + `limits` shape with `detail` (`limit`/`remaining`/`resetTime`) and `window` (`duration`/`timeUnit`)
  --    - `user.membership.level` (`LEVEL_INTERMEDIATE` -> `Intermediate`)
  --    - `kimi_5h_used_percent`, `kimi_5h_reset`, `kimi_weekly_used_percent`, `kimi_weekly_reset`, `kimi_windows`
  let .ok kimiLimitsRaw := OrbBin.Json.parse
      ("{\"user\":{\"membership\":{\"level\":\"LEVEL_INTERMEDIATE\"}}," ++
       "\"usage\":{\"limit\":\"2000\",\"used\":\"500\",\"remaining\":\"1500\",\"resetTime\":\"2026-06-05T10:00:00Z\"}," ++
       "\"limits\":[{\"window\":{\"duration\":300,\"timeUnit\":\"TIME_UNIT_MINUTE\"}," ++
       "\"detail\":{\"limit\":\"200\",\"remaining\":\"50\",\"resetTime\":\"1780003600000\"}}]}")
    | throw (IO.userError "kimiLimitsRaw parse failed")
  let (kimiFields, kimiWins, kimiPrimary) := projectKimiUsage kimiLimitsRaw 1780000000
  let kimiObj := JVal.obj kimiFields
  must (kimiObj.fieldStr? "kimi_plan" == some "Intermediate")
    s!"kimi_plan expected 'Intermediate', got {kimiObj.fieldStr? "kimi_plan"}"
  must (kimiObj.field? "kimi_5h_used_percent" == some (.num "75") || kimiObj.field? "kimi_5h_used_percent" == some (.num "75.0"))
    s!"kimi_5h_used_percent expected 75, got {renderCompact (kimiObj.fieldOrNull "kimi_5h_used_percent")}"
  must (kimiObj.fieldInt? "kimi_5h_reset" == some 1780003600)
    s!"kimi_5h_reset expected 1780003600 (ms converted to s), got {kimiObj.fieldInt? "kimi_5h_reset"}"
  must (kimiObj.field? "kimi_weekly_used_percent" == some (.num "25") || kimiObj.field? "kimi_weekly_used_percent" == some (.num "25.0"))
    s!"kimi_weekly_used_percent expected 25, got {renderCompact (kimiObj.fieldOrNull "kimi_weekly_used_percent")}"
  must (kimiObj.fieldInt? "kimi_weekly_reset" == some 1780653600)
    s!"kimi_weekly_reset expected 1780653600, got {kimiObj.fieldInt? "kimi_weekly_reset"}"
  let kwArr := (kimiObj.fieldArr? "kimi_windows").getD #[]
  must (kwArr.size == 2 && kwArr[0]!.fieldStr? "label" == some "5h" && kwArr[1]!.fieldStr? "label" == some "Weekly")
    s!"kimi_windows expected [5h, Weekly], got {renderCompact (.arr kwArr)}"
  must (kimiWins.size == 2 && kimiPrimary == .str "kimi_5h")
    s!"kimi optimize expected primary kimi_5h, got {renderCompact kimiPrimary}"
  must (kimiUsageStatus kimiFields == "connected")
    "a Kimi payload with a plan and windows must stay connected"
  -- `{}` (no plan, no window): a login without an active Kimi Code subscription is never healthy.
  let (kimiEmptyFields, kimiEmptyWins, _) := projectKimiUsage (.obj #[]) 1780000000
  let kimiEmptyObj := JVal.obj kimiEmptyFields
  must (kimiUsageStatus kimiEmptyFields == "no_plan")
    s!"empty kimi usage must read as no_plan, got {kimiUsageStatus kimiEmptyFields}"
  must (kimiEmptyObj.fieldStr? "error" == some kimiNoPlanMessage && kimiEmptyWins.isEmpty)
    s!"empty kimi usage must explain the inactive subscription, got {renderCompact kimiEmptyObj}"

  -- 3. xAI / Grok billing + settings projection (`projectXaiBillingUsage`):
  --    - `config.creditUsagePercent`, `config.currentPeriod.{start, end}` -> Weekly/Monthly label, reset epoch, window seconds
  --    - `config.onDemandUsed`, `config.onDemandCap`
  --    - `settings.subscription_tier_display` -> `xai_plan`
  let .ok xaiBillingRaw := OrbBin.Json.parse
      ("{\"config\":{\"creditUsagePercent\":37.5,\"onDemandUsed\":12.5,\"onDemandCap\":50," ++
       "\"currentPeriod\":{\"start\":\"2026-08-10T00:00:00Z\",\"end\":\"2026-08-17T00:00:00Z\"}}}")
    | throw (IO.userError "xaiBillingRaw parse failed")
  let .ok xaiSettingsRaw := OrbBin.Json.parse "{\"subscription_tier_display\":\"SuperGrok Heavy\"}"
    | throw (IO.userError "xaiSettingsRaw parse failed")
  let (xaiFields, xaiWins, xaiPrimary) := projectXaiBillingUsage xaiBillingRaw (some xaiSettingsRaw)
  let xaiObj := JVal.obj xaiFields
  must (xaiObj.fieldStr? "xai_plan" == some "SuperGrok Heavy")
    s!"xai_plan expected 'SuperGrok Heavy', got {xaiObj.fieldStr? "xai_plan"}"
  must (xaiObj.fieldStr? "xai_credit_label" == some "Weekly")
    s!"xai_credit_label expected 'Weekly', got {xaiObj.fieldStr? "xai_credit_label"}"
  must (xaiObj.field? "xai_credit_used_percent" == some (.num "37.5"))
    s!"xai_credit_used_percent expected 37.5, got {renderCompact (xaiObj.fieldOrNull "xai_credit_used_percent")}"
  must (xaiObj.fieldInt? "xai_credit_reset" == some 1786924800)
    s!"xai_credit_reset expected 1786924800, got {xaiObj.fieldInt? "xai_credit_reset"}"
  must (xaiObj.fieldNat? "xai_credit_window_seconds" == some 604800)
    s!"xai_credit_window_seconds expected 604800, got {xaiObj.fieldNat? "xai_credit_window_seconds"}"
  must (xaiObj.field? "xai_on_demand_used" == some (.num "12.5") && (xaiObj.field? "xai_on_demand_cap" == some (.num "50") || xaiObj.field? "xai_on_demand_cap" == some (.num "50.0")))
    s!"xai on_demand expected 12.5/50, got {renderCompact (xaiObj.fieldOrNull "xai_on_demand_used")} / {renderCompact (xaiObj.fieldOrNull "xai_on_demand_cap")}"
  must (xaiWins.size == 1 && xaiPrimary == .str "xai_credits")
    s!"xai optimize expected xai_credits, got {renderCompact xaiPrimary}"

  -- 4. MiniMax Coding Plan projection (`projectMinimaxUsage`):
  --    - `base_resp.status_code == 0` with `model_remains` (`current_interval_total_count`, `current_interval_usage_count`, `end_time`, `current_weekly_total_count`, `current_weekly_usage_count`, `weekly_end_time`, `model_name`)
  --    - Note: MiniMax API's `current_interval_usage_count` is REMAINING count (per minimax_usage.rs)! Also support direct `current_interval_remaining_percent` if present.
  --    - `base_resp.status_code == 2062` -> `usage_note` ("No active Coding Plan..." / "No active Token Plan...")
  let .ok mmActiveRaw := OrbBin.Json.parse
      ("{\"base_resp\":{\"status_code\":0,\"status_msg\":\"success\"}," ++
       "\"model_remains\":[{\"model_name\":\"MiniMax-M2.7\",\"start_time\":1776186000000,\"end_time\":1776204000000," ++
       "\"remains_time\":205320,\"current_interval_total_count\":1500,\"current_interval_usage_count\":1200," ++
       "\"current_weekly_total_count\":15000,\"current_weekly_usage_count\":9000," ++
       "\"weekly_start_time\":1775952000000,\"weekly_end_time\":1776556800000,\"weekly_remains_time\":353005320}]}")
    | throw (IO.userError "mmActiveRaw parse failed")
  let (mmFields, mmWins, mmPrimary) := projectMinimaxUsage mmActiveRaw
  let mmObj := JVal.obj mmFields
  must (mmObj.fieldNat? "minimax_interval_remaining_percent" == some 80)
    s!"minimax_interval_remaining_percent expected 80, got {renderCompact (mmObj.fieldOrNull "minimax_interval_remaining_percent")}"
  must (mmObj.fieldInt? "minimax_interval_reset" == some 1776204000)
    s!"minimax_interval_reset expected 1776204000, got {mmObj.fieldInt? "minimax_interval_reset"}"
  must (mmObj.fieldNat? "minimax_weekly_remaining_percent" == some 60)
    s!"minimax_weekly_remaining_percent expected 60, got {renderCompact (mmObj.fieldOrNull "minimax_weekly_remaining_percent")}"
  must (mmObj.fieldInt? "minimax_weekly_reset" == some 1776556800)
    s!"minimax_weekly_reset expected 1776556800, got {mmObj.fieldInt? "minimax_weekly_reset"}"
  must (((mmObj.fieldArr? "model_usage").getD #[]).size == 1)
    s!"minimax model_usage expected 1 entry, got {renderCompact (mmObj.fieldOrNull "model_usage")}"
  must (mmWins.size == 2 && mmPrimary == .str "minimax_weekly")
    s!"minimax optimize expected 2 windows with primary minimax_weekly (60% rem < 80% rem), got {renderCompact mmPrimary}"

  let .ok mmNoSubRaw := OrbBin.Json.parse "{\"base_resp\":{\"status_code\":2062,\"status_msg\":\"no plan\"},\"model_remains\":[]}"
    | throw (IO.userError "mmNoSubRaw parse failed")
  let (mmNoSubFields, mmNoSubWins, _) := projectMinimaxUsage mmNoSubRaw
  let mmNoSubObj := JVal.obj mmNoSubFields
  must ((mmNoSubObj.fieldStr? "usage_note").isSome && mmNoSubWins.isEmpty)
    s!"minimax status_code 2062 expected usage_note and empty windows, got {renderCompact mmNoSubObj}"

  -- 5. Z.ai quota monitor projection (`projectZaiUsage`):
  --    - `data.level` -> `zai_plan`
  --    - `TOKENS_LIMIT` `(unit=3, number=5)` -> `zai_5h_used_percent`, `zai_5h_reset` (`nextResetTime / 1000`)
  --    - `TOKENS_LIMIT` `(unit=6, number=1)` -> `zai_weekly_used_percent`, `zai_weekly_reset` (`nextResetTime / 1000`)
  --    - `TIME_LIMIT` -> `zai_mcp_percentage`, `zai_mcp_reset`
  let .ok zaiRaw := OrbBin.Json.parse
      ("{\"data\":{\"level\":\"Pro\",\"limits\":[" ++
       "{\"type\":\"TOKENS_LIMIT\",\"unit\":3,\"number\":5,\"percentage\":30,\"nextResetTime\":1780003600000}," ++
       "{\"type\":\"TOKENS_LIMIT\",\"unit\":6,\"number\":1,\"percentage\":70,\"nextResetTime\":1780608400000}," ++
       "{\"type\":\"TIME_LIMIT\",\"percentage\":15,\"nextResetTime\":1780900000000}]}}")
    | throw (IO.userError "zaiRaw parse failed")
  let (zaiFields, zaiWins, zaiPrimary) := projectZaiUsage zaiRaw
  let zaiObj := JVal.obj zaiFields
  must (zaiObj.fieldStr? "zai_plan" == some "Pro")
    s!"zai_plan expected 'Pro', got {zaiObj.fieldStr? "zai_plan"}"
  must (zaiObj.field? "zai_5h_used_percent" == some (.num "30"))
    s!"zai_5h_used_percent expected 30, got {renderCompact (zaiObj.fieldOrNull "zai_5h_used_percent")}"
  must (zaiObj.fieldInt? "zai_5h_reset" == some 1780003600)
    s!"zai_5h_reset expected 1780003600, got {zaiObj.fieldInt? "zai_5h_reset"}"
  must (zaiObj.field? "zai_weekly_used_percent" == some (.num "70"))
    s!"zai_weekly_used_percent expected 70, got {renderCompact (zaiObj.fieldOrNull "zai_weekly_used_percent")}"
  must (zaiObj.fieldInt? "zai_weekly_reset" == some 1780608400)
    s!"zai_weekly_reset expected 1780608400, got {zaiObj.fieldInt? "zai_weekly_reset"}"
  must (zaiObj.field? "zai_mcp_percentage" == some (.num "15") && zaiObj.fieldInt? "zai_mcp_reset" == some 1780900000)
    s!"zai_mcp expected 15 @ 1780900000, got {renderCompact (zaiObj.fieldOrNull "zai_mcp_percentage")} @ {zaiObj.fieldInt? "zai_mcp_reset"}"
  must (zaiWins.size == 2 && zaiPrimary == .str "zai_weekly")
    s!"zai optimize expected 2 windows with primary zai_weekly (30% rem < 70% rem), got {renderCompact zaiPrimary}"

  -- 6. Antigravity `loadCodeAssist` projection (`projectAntigravityAssist`):
  --    - Plan omitted when `paidTier.name` and `currentTier.name` are absent (never fabricate "Pro")
  --    - `antigravityNeedsVerification` true when no project, `ineligibleTiers` non-empty, and no `currentTier`/`paidTier`
  let .ok agyUnverifiedRaw := OrbBin.Json.parse
      "{\"ineligibleTiers\":[{\"reasonCode\":\"VALIDATION_REQUIRED\",\"validationUrl\":\"https://accounts.google.com/verify-me\"}]}"
    | throw (IO.userError "agyUnverifiedRaw parse failed")
  let (agyPlan1, agyNeedsVer1) := projectAntigravityAssist agyUnverifiedRaw
  must (agyPlan1 == none && agyNeedsVer1 == true)
    s!"antigravity unverified assist expected (none, true), got ({agyPlan1}, {agyNeedsVer1})"

  let .ok agyTierlessRaw := OrbBin.Json.parse "{\"cloudaicompanionProject\":\"proj-123\"}"
    | throw (IO.userError "agyTierlessRaw parse failed")
  let (agyPlan2, agyNeedsVer2) := projectAntigravityAssist agyTierlessRaw
  must (agyPlan2 == none && agyNeedsVer2 == false)
    s!"antigravity tierless assist with project expected (none, false), got ({agyPlan2}, {agyNeedsVer2})"

  -- 7. Codex `wham/usage` two-weekly-windows ("promax") projection (`projectCodexUsage`):
  --    - When both `primary_window` and `secondary_window` report `limit_window_seconds = 604800` (10080 minutes),
  --      the optimize windows must NOT assume `primary = 5h`: they must derive keys/labels from actual window length
  --      and disambiguate identical durations (`7d` / `7-day` and `7d_secondary` / `7-day (secondary)`).
  let .ok codexPromaxRaw := OrbBin.Json.parse
      ("{\"plan_type\":\"promax\",\"rate_limit\":{" ++
       "\"primary_window\":{\"used_percent\":12,\"reset_at\":1740604800,\"limit_window_seconds\":604800}," ++
       "\"secondary_window\":{\"used_percent\":68,\"reset_at\":1740604800,\"limit_window_seconds\":604800}}}")
    | throw (IO.userError "codexPromaxRaw parse failed")
  let (promaxFields, promaxWins, promaxPrimary) := projectCodexUsage codexPromaxRaw
  let promaxObj := JVal.obj promaxFields
  must (promaxObj.fieldStr? "codex_plan_type" == some "promax")
    s!"codex_plan_type expected 'promax', got {promaxObj.fieldStr? "codex_plan_type"}"
  must (promaxObj.fieldNat? "codex_primary_window_minutes" == some 10080 &&
        promaxObj.fieldNat? "codex_secondary_window_minutes" == some 10080)
    s!"codex promax window minutes expected (10080, 10080), got ({promaxObj.fieldNat? "codex_primary_window_minutes"}, {promaxObj.fieldNat? "codex_secondary_window_minutes"})"
  must (promaxWins.size == 2 &&
        promaxWins[0]!.fieldStr? "key" == some "7d" &&
        promaxWins[0]!.fieldStr? "label" == some "7-day" &&
        promaxWins[1]!.fieldStr? "key" == some "7d_secondary" &&
        promaxWins[1]!.fieldStr? "label" == some "7-day (secondary)" &&
        promaxPrimary == .str "7d_secondary")
    s!"codex promax optimize windows expected [7d/7-day, 7d_secondary/7-day (secondary)] with primary 7d_secondary, got {renderCompact (.arr promaxWins)} primary={renderCompact promaxPrimary}"

  let .ok codexNamedRaw := OrbBin.Json.parse
      ("{\"plan_type\":\"promax\",\"rate_limit\":{" ++
       "\"primary_window\":{\"used_percent\":12,\"reset_at\":1740604800,\"limit_window_seconds\":604800,\"limit_name\":\"General\"}," ++
       "\"secondary_window\":{\"used_percent\":68,\"reset_at\":1740604800,\"limit_window_seconds\":604800,\"limit_name\":\"Codex\"}}}")
    | throw (IO.userError "codexNamedRaw parse failed")
  let (namedFields, _, _) := projectCodexUsage codexNamedRaw
  let namedObj := JVal.obj namedFields
  must (namedObj.fieldStr? "codex_primary_window_label" == some "General" &&
        namedObj.fieldStr? "codex_secondary_window_label" == some "Codex")
    s!"codex named window labels expected ('General', 'Codex'), got ({namedObj.fieldStr? "codex_primary_window_label"}, {namedObj.fieldStr? "codex_secondary_window_label"})"

  -- 7b. Codex `wham/usage` with `"secondary_window": null` (live Pro Max shape) must NOT fabricate a fake 0% secondary window:
  let .ok codexNullSecondaryRaw := OrbBin.Json.parse
      ("{\"plan_type\":\"promax\",\"rate_limit\":{" ++
       "\"primary_window\":{\"used_percent\":100,\"reset_at\":1795932433,\"limit_window_seconds\":604800}," ++
       "\"secondary_window\":null}}")
    | throw (IO.userError "codexNullSecondaryRaw parse failed")
  let (nullSecFields, nullSecWins, nullSecPrimary) := projectCodexUsage codexNullSecondaryRaw
  let nullSecObj := JVal.obj nullSecFields
  must (nullSecObj.fieldNat? "codex_primary_used_percent" == some 100 &&
        (nullSecObj.field? "codex_secondary_used_percent").isNone &&
        (nullSecObj.field? "codex_secondary_window_minutes").isNone &&
        nullSecWins.size == 1 &&
        nullSecPrimary == .str "7d" &&
        nullSecWins[0]!.fieldNat? "pct_remaining" == some 0)
    s!"codex secondary_window:null must omit secondary fields and optimize window, got fields={renderCompact nullSecObj} wins={renderCompact (.arr nullSecWins)}"

  -- 8. Antigravity AICode `v1alpha:fetchQuotaStatus` (`quotaSummary` + `refreshWindowLabel`) & optimize windows:
  let .ok aicodeQuotaRaw := OrbBin.Json.parse
      ("{\"quotaSummary\":{\"groups\":[" ++
       "{\"displayName\":\"Gemini Models\",\"buckets\":[" ++
       "{\"bucketId\":\"gemini-weekly\",\"refreshWindowLabel\":\"weekly\",\"remainingFraction\":0.079904824,\"resetTime\":\"2026-11-30T20:03:07Z\"}," ++
       "{\"bucketId\":\"gemini-5h\",\"refreshWindowLabel\":\"5h\",\"remainingFraction\":0.646839,\"resetTime\":\"2026-11-25T22:03:07Z\"}]}," ++
       "{\"displayName\":\"Claude and GPT models\",\"buckets\":[" ++
       "{\"bucketId\":\"3p-weekly\",\"refreshWindowLabel\":\"weekly\",\"remainingFraction\":1,\"resetTime\":\"2026-12-02T21:42:22Z\"}," ++
       "{\"bucketId\":\"3p-5h\",\"refreshWindowLabel\":\"5h\",\"remainingFraction\":1,\"resetTime\":\"2026-11-26T02:42:22Z\"}]}]}}")
    | throw (IO.userError "aicodeQuotaRaw parse failed")
  let agSummaryWins := parseAntigravitySummary aicodeQuotaRaw
  must (agSummaryWins.size == 4 &&
        agSummaryWins[0]!.fieldStr? "label" == some "Gemini · 5h" &&
        agSummaryWins[0]!.field? "used_percent" == some (.num "35.3") &&
        agSummaryWins[1]!.fieldStr? "label" == some "Gemini · Weekly" &&
        agSummaryWins[1]!.field? "used_percent" == some (.num "92.0") &&
        agSummaryWins[2]!.fieldStr? "label" == some "Claude & GPT · 5h" &&
        agSummaryWins[2]!.field? "used_percent" == some (.num "0.0") &&
        agSummaryWins[3]!.fieldStr? "label" == some "Claude & GPT · Weekly" &&
        agSummaryWins[3]!.field? "used_percent" == some (.num "0.0"))
    s!"antigravity aicode summary expected [Gemini 5h 35.3, Gemini Weekly 92.0, Claude & GPT 5h 0.0, Weekly 0.0], got {renderCompact (.arr agSummaryWins)}"
  let (agOptWins, agOptPrimary) := antigravityOptimizeWindows agSummaryWins
  let agOptWeekly := (agOptWins.find? (·.fieldStr? "key" == some "gemini_weekly")).getD .null
  must (agOptWins.size == 4 && agOptPrimary == .str "gemini_weekly" && agOptWeekly.fieldNat? "pct_remaining" == some 8)
    s!"antigravity optimize expected primary gemini_weekly with pct_remaining=8, got primary={renderCompact agOptPrimary} wins={renderCompact (.arr agOptWins)}"

  -- 9. Anthropic unified fraction scaling (`0.12` -> `12%` used, `88%` remaining) + xAI decimal tenths (`12.5 / 50` -> `25%`):
  must (utilizationFractionToPercent "0.12" == "12" &&
        utilizationFractionToPercent "0.125" == "12.5" &&
        utilizationFractionToPercent "1.0" == "100" &&
        utilizationFractionToPercent "0" == "0")
    s!"utilizationFractionToPercent scaling mismatch: {utilizationFractionToPercent "0.12"}"
  let .ok xaiDecimalOnlyRaw := OrbBin.Json.parse "{\"config\":{\"onDemandUsed\":12.5,\"onDemandCap\":50}}"
    | throw (IO.userError "xaiDecimalOnlyRaw parse failed")
  let (xaiDecFields, xaiDecWins, _) := projectXaiBillingUsage xaiDecimalOnlyRaw none
  let xaiDecObj := JVal.obj xaiDecFields
  must (xaiDecObj.field? "xai_credit_used_percent" == some (.num "25") &&
        xaiDecWins.size == 1 && xaiDecWins[0]!.fieldNat? "pct_remaining" == some 75)
    s!"xai decimal onDemandUsed 12.5/50 expected 25% used (75% rem), got {renderCompact xaiDecObj}"

  return (← failuresRef.get)
private def customDiscoveryContract (app : CoreAppState) (jwt : String) (now : UInt64) : IO (Array String) := do
  let mut failures := #[]
  if customModelsUrl "https://custom.invalid/" != "https://custom.invalid/models" ||
      customModelsUrl "https://custom.invalid/api/v1/" != "https://custom.invalid/api/v1/models" ||
      customModelsUrl "https://custom.invalid/models/" != "https://custom.invalid/models" then
    failures := failures.push "custom discovery must append models to the configured API base without inserting a version prefix"
  if builtinModelsUrl? "minimax" != some "https://api.minimax.io/v1/models" ||
      builtinModelsUrl? "infistar" != some "https://infistar.ai/v1/models" ||
      builtinModelsUrl? "kimi" != some "https://api.kimi.com/coding/v1/models" ||
      builtinModelsUrl? "unknown-provider" != none then
    failures := failures.push "builtinModelsUrl? must resolve minimax, infistar, and kimi discovery URLs and reject unknown providers"
  let (fd, port) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 8)
  let stop ← IO.mkRef false
  let authorized ← IO.mkRef false
  let requests ← IO.mkRef (0 : Nat)
  let server ← IO.asTask (prio := .dedicated) do
    while !(← stop.get) do
      match ← LeanSys.Posix.tcpAcceptPoll fd 100 with
      | .error _ => pure ()
      | .ok client =>
        requests.modify (· + 1)
        let raw := String.fromUTF8! (← LeanSys.Posix.readStreamChunk client 8192)
        authorized.set (raw.startsWith "GET /v1/models " && (raw.splitOn "Bearer discovery-fixture-key").length == 2)
        let body := "{\"data\":[{\"id\":\"gpt-6-astra\"},{\"id\":\"gemini-4-argon\"},{\"id\":\"gpt-6-astra\"}]}"
        discard <| LeanSys.Posix.writeAll client s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
        discard <| LeanSys.Posix.closeFd client
  try
    let (_, created) ← postJson app jwt "/api/ai/providers"
      (renderCompact (.obj #[("id", .str "prov-discovery"), ("name", .str "Surplus Intelligence"),
        ("provider_type", .str "custom"), ("base_url", .str s!"http://127.0.0.1:{port}/v1/"),
        ("api_key", .str "discovery-fixture-key"), ("enabled", .bool true),
        ("custom_models", .arr #[.obj #[("id", .str "gemini-4-argon")], .obj #[("id", .str "manual-only")]])])) now
    let _ := created
    discard <| postJson app jwt "/api/providers/catalog/refresh" "{}" now
    let disc ← getJson app jwt "/api/providers/discovery" now
    let cat ← getJson app jwt "/api/providers?include_all=true&include_unverified=true" now
    let p := (((cat.fieldArr? "providers").getD #[]).find? (fun p => p.fieldStr? "name" == some "Surplus Intelligence")).getD .null
    let ids := ((p.fieldArr? "models").getD #[]).filterMap (·.fieldStr? "id")
    if !(← authorized.get) || !(ids.contains "gpt-6-astra") || !(ids.contains "manual-only") || (ids.filter (· == "gemini-4-argon")).size != 1 then
      failures := failures.push "custom discovery must authenticate GET /v1/models and merge/deduplicate manual and discovered models"
    if ((renderCompact disc).splitOn "gpt-6-astra").length < 2 then
      failures := failures.push "custom discovery must be present on discovery endpoint"
    if ((renderCompact cat ++ renderCompact disc).splitOn "discovery-fixture-key").length != 1 then
      failures := failures.push "custom discovery must never return API key"
    let some hp := (← loadHydratedProviders app.store app.cfg.workingDir).find? (fun row => row.name == "Surplus Intelligence")
      | throw (IO.userError "custom discovery account missing")
    IO.ofExcept (← AccountVpnRoutes.set app.store.missionsDb hp.id (some "NL"))
    try
      let before ← requests.get
      discard <| postJson app jwt "/api/providers/catalog/refresh" "{}" now
      let metadata ← readDataJsonFile app.cfg.workingDir app.store.rootDir "model-discovery.json"
      let refreshed := (metadata.fieldArr? "connections").getD #[]
      let observation := refreshed.find? (fun c => c.fieldStr? "provider_id" == some s!"custom:{hp.id}")
      if (← requests.get) != before || !(observation.any (fun c => c.fieldStr? "status" == some "failed" &&
          c.field? "last_success" != none)) then
        failures := failures.push "A blocked discovery must preserve the previous model list and withhold the provider credential"
    finally
      IO.ofExcept (← AccountVpnRoutes.set app.store.missionsDb hp.id none)
    -- Node X4: plain `ethereumfoundation/glm-5.3` is rejected upstream while flash variants work;
    -- discovery, catalog, direct routing, and chain entries must drop plain `glm-5.3` and keep flash variants.
    if OrbCore.ProxyModelRouting.customProviderModelAllowed "Ethereum Foundation" "https://inference.ethereum.foundation/v1" "glm-5.3" ||
       OrbCore.ProxyModelRouting.customProviderModelAllowed "ethereumfoundation" "" "glm-5.3" ||
       !OrbCore.ProxyModelRouting.customProviderModelAllowed "Ethereum Foundation" "https://inference.ethereum.foundation/v1" "glm-5.3-flash" ||
       !OrbCore.ProxyModelRouting.customProviderModelAllowed "zai" "" "glm-5.3" then
      failures := failures.push "X4: customProviderModelAllowed must reject plain ethereumfoundation/glm-5.3 while keeping flash variants and zai/glm-5.3"
    if (OrbCore.ProxyModelRouting.directEntry? "ethereumfoundation/glm-5.3" "/v1/chat/completions"
        #[("ethereumfoundation", "glm-5.3"), ("ethereumfoundation", "glm-5.3-flash")]).isSome ||
       (OrbCore.ProxyModelRouting.directEntry? "ethereumfoundation/glm-5.3-flash" "/v1/chat/completions"
        #[("ethereumfoundation", "glm-5.3"), ("ethereumfoundation", "glm-5.3-flash")]) != some ("ethereumfoundation", "glm-5.3-flash") then
      failures := failures.push "X4: directEntry? must reject plain ethereumfoundation/glm-5.3 and allow ethereumfoundation/glm-5.3-flash"
    let x4Chain := OrbCore.ProxyModelRouting.chainResponse "reviewer" "Reviewer"
      "[{\"provider_id\":\"ethereumfoundation\",\"model_id\":\"glm-5.3\"},{\"provider_id\":\"ethereumfoundation\",\"model_id\":\"glm-5.3-flash\"},{\"provider_id\":\"zai\",\"model_id\":\"glm-5.3\"}]"
      false false "t0" "t0"
    let x4Entries := ((x4Chain.fieldArr? "entries").getD #[]).map (fun e =>
      ((e.fieldStr? "provider_id").getD "", (e.fieldStr? "model_id").getD ""))
    if x4Entries != #[("ethereumfoundation", "glm-5.3-flash"), ("zai", "glm-5.3")] then
      failures := failures.push s!"X4: chainResponse must strip plain ethereumfoundation/glm-5.3 and preserve flash + zai/glm-5.3, got {x4Entries}"
    let (_, _) ← postJson app jwt "/api/ai/providers"
      (renderCompact (.obj #[("id", .str "prov-eth-x4"), ("name", .str "Ethereum Foundation"),
        ("provider_type", .str "custom"), ("base_url", .str s!"http://127.0.0.1:{port}/v1/"),
        ("api_key", .str "discovery-fixture-key"), ("enabled", .bool true),
        ("custom_models", .arr #[.obj #[("id", .str "glm-5.3")], .obj #[("id", .str "glm-5.3-flash")]])])) now
    let backendCatalog ← getJson app jwt "/api/providers/backend-models" now
    let options := ((backendCatalog.fieldOrNull "backends").fieldArr? "opencode").getD #[]
    let overrides := options.filterMap (·.fieldStr? "value")
    if !overrides.contains "ethereumfoundation/glm-5.3-flash" || overrides.contains "ethereumfoundation/glm-5.3" ||
        overrides.contains "prov-eth-x4/glm-5.3-flash" then
      failures := failures.push "OpenCode must advertise routable allowed custom provider IDs"
    let ethCat ← getJson app jwt "/api/providers/catalog" now
    let ethProv := (((ethCat.fieldArr? "providers").getD #[]).find? (fun p => p.fieldStr? "id" == some "prov-eth-x4")).getD .null
    let ethIds := ((ethProv.fieldArr? "models").getD #[]).filterMap (·.fieldStr? "id")
    if ethIds != #["glm-5.3-flash"] then
      failures := failures.push s!"X4: /api/providers/catalog must omit plain ethereumfoundation/glm-5.3 and keep glm-5.3-flash, got {ethIds}"
  finally
    stop.set true
    discard <| IO.wait server
    discard <| LeanSys.Posix.closeFd fd
  return failures

private def routingCatalogContract (app : CoreAppState) (root jwt : String) (now : UInt64) : IO (Array String) := do
  let mut failures := #[]
  let previousCatalog ← IO.getEnv "SANDBOXED_CATALOG_DIR"
  let cwd ← IO.currentDir
  let catalog := s!"{root}/installed/share/orb/catalog"
  IO.FS.createDirAll s!"{catalog}/snapshots"
  IO.FS.writeFile s!"{catalog}/providers.json"
    "{\"providers\":[{\"id\":\"google\",\"name\":\"Installed Google\"}]}"
  IO.FS.writeFile s!"{catalog}/snapshots/google-api.json"
    "{\"models\":[{\"id\":\"installed-google-model\"}]}"
  let discoveryPath := s!"{app.store.rootDir}/model-discovery.json"
  IO.FS.writeFile discoveryPath
    "{\"schema_version\":1,\"connections\":[{\"provider_id\":\"antigravity\",\"last_success\":{\"completeness\":\"complete\",\"models\":[{\"id\":\"gemini-4-carbon-low\"},{\"id\":\"gemini-4-carbon-medium\"},{\"id\":\"gemini-4-carbon-high\"},{\"id\":\"gemini-4-carbon-high\"}]}}]}"
  -- Sidecar-only OAuth connection: deliberately absent from SQLite and static catalog.
  IO.FS.writeFile s!"{root}/auth-empty/antigravity-catalog.json"
    "{\"type\":\"antigravity\",\"access_token\":\"fixture-only-no-live-access\",\"email\":\"catalog@example.invalid\"}"
  try
    setenvVar "SANDBOXED_CATALOG_DIR" catalog
    IO.Process.setCurrentDir root
    let doc ← getJson app jwt "/api/providers?include_all=true&include_unverified=true" now
    let providers := (doc.fieldArr? "providers").getD #[]
    let google := (providers.find? (fun p => p.fieldStr? "id" == some "google")).getD .null
    if google.fieldStr? "name" != some "Installed Google" ||
        ((google.fieldArr? "models").getD #[]).filterMap (·.fieldStr? "id") != #["installed-google-model"] then
      failures := failures.push "catalog must load env-selected providers AND snapshots outside repository cwd, not emergency fallback"
    let ag := providers.filter (fun p => p.fieldStr? "id" == some "antigravity")
    let models := (((ag[0]?).getD JVal.null).fieldArr? "models").getD #[]
    if ag.size != 1 || models.filterMap (·.fieldStr? "id") !=
        #["gemini-4-carbon-low", "gemini-4-carbon-medium", "gemini-4-carbon-high"] then
      failures := failures.push "OAuth-only Antigravity must appear once with deduplicated discovered Carbon ids"
    if !((doc.fieldArr? "configured_ids").getD #[]).contains (.str "antigravity") then
      failures := failures.push "OAuth-only Antigravity must be marked connected"
    if ((renderCompact doc).splitOn "fixture-only-no-live-access").length != 1 then
      failures := failures.push "catalog leaked credentials"
  finally
    IO.Process.setCurrentDir cwd
    match previousCatalog with
    | some v => setenvVar "SANDBOXED_CATALOG_DIR" v
    | none => unsetenvVar "SANDBOXED_CATALOG_DIR"
    IO.FS.removeFile discoveryPath
    IO.FS.removeFile s!"{root}/auth-empty/antigravity-catalog.json"
  return failures

/-- Real loopback HTTP and real proxy auth; only the vendor transport is replaced. -/
private def routingChainProbeContract (app : CoreAppState) (jwt : String) (now : UInt64) : IO (Array String) := do
  let mut failures := #[]
  let (fd, port) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 8)
  let stop ← IO.mkRef false
  let reached ← IO.mkRef false
  let chains ← IO.mkRef #[{ id := "smart", name := "Smart", targets := #[{
    accountId := "probe-fixture", provider := "openai", modelId := "fixture-model",
    baseUrl := "https://fixture.invalid", apiKey := "fixture-key"
  }] : RoutingChain }]
  let app := { app with
    cfg := { app.cfg with port := port, proxySecret := "configured-secret-not-in-env" }
    chainsRef := chains
    proxyMockTransport? := some (fun _ => do
      reached.set true
      return .ok { status := 200, headers := #[], body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"pong\"}}]}".toUTF8 }) }
  let server ← IO.asTask (prio := .dedicated) do
    while !(← stop.get) do
      match ← LeanSys.Posix.tcpAcceptPoll fd 100 with
      | .error _ => pure ()
      | .ok client =>
        let bytes ← LeanSys.Posix.readStreamChunk client 65536
        let response ← match parseRequest bytes none with
          | .error _ => pure (401, "{}")
          | .ok req => do
            match ← dispatchCoreRequest app req now with
            | .error _ => pure (500, "{}")
            | .ok resp => pure (resp.status, String.fromUTF8! resp.body)
        let (code, body) := response
        discard <| LeanSys.Posix.writeAll client
          s!"HTTP/1.1 {code} Result\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
        discard <| LeanSys.Posix.closeFd client
  try
    for pathId in ["builtin/smart", "builtin%2Fsmart", "smart"] do
      reached.set false
      let (_, doc) ← postJson app jwt s!"/api/model-routing/chains/{pathId}/test" "{}" now
      if doc.fieldBool? "ok" != some true || !(← reached.get) then
        failures := failures.push s!"authenticated {pathId} test must reach upstream: {renderCompact doc}"
    if ← authenticateProxyRequest app #[] now then
      failures := failures.push "proxy must still reject missing credentials"
  finally
    stop.set true
    discard <| IO.wait server
    discard <| LeanSys.Posix.closeFd fd
  return failures

/-- A persisted chain retains its account selection through a delete and reload. -/
private def savedChainAccountDeletion (store : CoreStore) (root : String) : IO Unit := do
  let sibling : AIProviderRecord := {
    id := "saved-sibling", name := "Sibling", providerType := "openai",
    apiKey := "synthetic-sibling", rpmLimit? := some 17 }
  let selected := { sibling with id := "saved-selected", name := "Selected", apiKey := "synthetic-selected" }
  for account in #[sibling, selected] do IO.ofExcept (← upsertAIProvider store account)
  let generic := JVal.obj #[("provider_id", .str "openai"), ("model_id", .str "fixture")]
  let entries := renderCompact (.arr #[generic.setField "account_id" (.str selected.id),
    generic, generic.setField "account_id" (.str "default"),
    ((generic.setField "accountId" (.str "legacy-inline")).setField "apiKey" (.str "inline-fixture")).setField
      "baseUrl" (.str "https://fixture.invalid/v1")])
  discard <| IO.ofExcept (← execParamQuery store.missionsDb
    "INSERT INTO model_routing_chains(id,name,models_json) VALUES('saved-delete','Saved delete',?1)" #[entries])
  let reload := do
    let some chain := (← loadRoutingChainsFromStore store root).find? (·.id == "saved-delete")
      | throw (IO.userError "Missing saved chain fixture")
    pure chain.targets
  let before ← reload
  unless before[0]?.any (fun t => t.accountId == selected.id && t.apiKey == selected.apiKey) do
    throw (IO.userError "Saved chain must select the pinned configured account")
  IO.ofExcept (← deleteAIProvider store selected.id)
  let #[implicitDefault, explicitDefault, inlineOnly] ← reload
    | throw (IO.userError "A deleted pin must drop out of the saved chain")
  unless #[implicitDefault, explicitDefault].all (fun t => t.accountId == sibling.id && t.apiKey == sibling.apiKey) &&
      inlineOnly.accountId == "legacy-inline" && inlineOnly.apiKey == "inline-fixture" &&
      inlineOnly.baseUrl == "https://fixture.invalid/v1" && inlineOnly.accountRpmLimit?.isNone do
    throw (IO.userError "Saved default and standalone inline routes must retain their own resolution")
  IO.ofExcept (← deleteAIProvider store sibling.id)
  discard <| IO.ofExcept (← execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id='saved-delete'" #[])

/-- Replay the production renderers and HTTP dispatch, never a live usage fetch. -/
private def r21aGoogleAcquisition : IO Unit := do
  let targets := parseChainTargetsJson
    "[{\"provider_id\":\"google\",\"account_id\":\"one\",\"model_id\":\"a\"},{\"provider_id\":\"google\",\"account_id\":\"one\",\"model_id\":\"b\"},{\"provider_id\":\"google\",\"account_id\":\"two\",\"model_id\":\"a\"}]"
    #[{ id := "one", name := "One", providerType := "google", apiKey := "synthetic-one" },
      { id := "two", name := "Two", providerType := "google", apiKey := "synthetic-two" }]
    #[] "" "" (some (effectiveGoogleMaxConcurrency (some 1) (some "9")))
  let #[a,b,c] := targets | throw (IO.userError "r21aGoogleAcquisition: missing targets")
  let tracker ← newProxyPacingTracker
  unless ← tryAcquireTargetSlot tracker a 1 do throw (IO.userError "r21aGoogleAcquisition: first slot")
  if ← tryAcquireTargetSlot tracker b 2 then throw (IO.userError "r21aGoogleAcquisition: second model exceeded account cap")
  unless ← tryAcquireTargetSlot tracker c 2 do throw (IO.userError "r21aGoogleAcquisition: unrelated account blocked")
  releaseTargetSlot tracker a
  unless ← tryAcquireTargetSlot tracker b 3 do throw (IO.userError "r21aGoogleAcquisition: release did not restore slot")

private def r21aAdapterReplays (store : CoreStore) (root : String) : IO Unit := do
  let reply (raw : String) := Except.ok (200, "", (OrbBin.Json.parse raw).toOption)
  let hp := { (default : HydratedProvider) with providerType := "antigravity", hasOAuth := true, oauthToken := "fixture-google" }
  let google : UsageHttp := fun method url bearer body _ _ _ => do
    unless method == "POST" && bearer == some "fixture-google" do throw (IO.userError "r21aGoogleQuota: wrong credential")
    if url.endsWith ":loadCodeAssist" then return reply "{\"cloudaicompanionProject\":\"fixture-project\"}"
    if url.endsWith ":retrieveUserQuotaSummary" && (body.bind (·.fieldStr? "project")) == some "fixture-project" then
      return reply "{\"groups\":[{\"displayName\":\"Gemini models\",\"buckets\":[{\"window\":\"weekly\",\"remainingFraction\":0.25}]}]}"
    throw (IO.userError "r21aGoogleQuota: unexpected request")
  let quota ← fetchLiveProviderUsage hp google
  let windows := (quota.fieldArr? "antigravity_windows").getD #[]
  unless windows.size == 1 && windows[0]!.fieldStr? "label" == some "Gemini · Weekly" &&
      windows[0]!.field? "used_percent" == some (.num "75.0") do
    throw (IO.userError "r21aGoogleQuota: missing weekly quota")
  -- Antigravity 2.0 (`aicode-consumers`): when `retrieveUserQuotaSummary` omits Gemini, Core reads `aicode.googleapis.com/v1alpha:fetchQuotaStatus`.
  let googleAicode : UsageHttp := fun method url bearer _ _ _ _ => do
    unless bearer == some "fixture-google" do throw (IO.userError "r21aGoogleAicode: wrong credential")
    if method == "POST" && url.endsWith ":loadCodeAssist" then
      return reply "{\"cloudaicompanionProject\":\"aicode-consumers\",\"paidTier\":{\"name\":\"Google AI Ultra\"}}"
    if method == "POST" && url.endsWith ":retrieveUserQuotaSummary" then
      return reply "{\"groups\":[{\"displayName\":\"Claude and GPT models\",\"buckets\":[{\"bucketId\":\"3p-5h\",\"window\":\"5h\",\"remainingFraction\":1,\"resetTime\":\"2026-11-26T02:42:22Z\"}]}]}"
    if method == "GET" && url == "https://aicode.googleapis.com/v1alpha:fetchQuotaStatus" then
      return reply "{\"quotaSummary\":{\"groups\":[{\"displayName\":\"Gemini Models\",\"buckets\":[{\"bucketId\":\"gemini-5h\",\"refreshWindowLabel\":\"5h\",\"remainingFraction\":0.843351,\"resetTime\":\"2026-11-26T00:32:13Z\"},{\"bucketId\":\"gemini-weekly\",\"refreshWindowLabel\":\"weekly\",\"remainingFraction\":0.8537747,\"resetTime\":\"2026-12-01T16:44:31Z\"}]},{\"displayName\":\"Claude and GPT models\",\"buckets\":[{\"bucketId\":\"3p-5h\",\"refreshWindowLabel\":\"5h\",\"remainingFraction\":1,\"resetTime\":\"2026-11-26T02:42:22Z\"},{\"bucketId\":\"3p-weekly\",\"refreshWindowLabel\":\"weekly\",\"remainingFraction\":1,\"resetTime\":\"2026-12-02T21:42:22Z\"}]}]}}"
    throw (IO.userError s!"r21aGoogleAicode: unexpected request {method} {url}")
  let quotaAi ← fetchLiveProviderUsage hp googleAicode
  let winsAi := (quotaAi.fieldArr? "antigravity_windows").getD #[]
  unless winsAi.size == 4 &&
      winsAi[0]!.fieldStr? "label" == some "Gemini · 5h" &&
      winsAi[0]!.field? "used_percent" == some (.num "15.7") &&
      winsAi[1]!.fieldStr? "label" == some "Gemini · Weekly" &&
      winsAi[1]!.field? "used_percent" == some (.num "14.6") &&
      (quotaAi.fieldOrNull "optimize").fieldStr? "primary_window" == some "gemini_5h" do
    throw (IO.userError s!"r21aGoogleAicode: expected real AICode Gemini 5h/Weekly quotas, got {renderCompact quotaAi}")
  -- Incident 2026-11-29: AICode and the production host reported Gemini at 100% remaining while every
  -- request got `429 Individual quota reached`. The daily host's `retrieveUserQuota` had the metered
  -- figure (1.8% remaining). It must override the untouched weekly window and leave the others alone.
  let googleDaily : UsageHttp := fun method url bearer body hdrs t m => do
    if method == "POST" && url == "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota" then
      return reply "{\"buckets\":[{\"modelId\":\"claude-sonnet-4-6\",\"remainingFraction\":1,\"resetTime\":\"2099-01-01T00:00:00Z\"},{\"modelId\":\"gemini-3.8-flash\",\"remainingFraction\":0.018453317,\"resetTime\":\"2099-01-01T00:00:00Z\"},{\"modelId\":\"gemini-2.5-flash\",\"remainingFraction\":0.018453317,\"resetTime\":\"2099-01-01T00:00:00Z\"}]}"
    googleAicode method url bearer body hdrs t m
  let winsDaily := ((← fetchLiveProviderUsage hp googleDaily).fieldArr? "antigravity_windows").getD #[]
  unless winsDaily.size == 4 &&
      winsDaily[0]!.fieldStr? "label" == some "Gemini · 5h" && winsDaily[0]!.field? "used_percent" == some (.num "15.7") &&
      winsDaily[1]!.fieldStr? "label" == some "Gemini · Weekly" && winsDaily[1]!.field? "used_percent" == some (.num "98.2") &&
      (winsDaily[1]!.field? "reset_at").isSome do
    throw (IO.userError s!"r21aGoogleDaily: daily-host Gemini usage must replace the untouched weekly window, got {renderCompact (.arr winsDaily)}")
  let w (label used : String) : JVal := .obj #[("label", .str label), ("used_percent", .num used)]
  unless tightenAntigravityWindow #[w "Gemini · Weekly" "40.0"] (w "Gemini · Weekly" "0.0") == #[w "Gemini · Weekly" "40.0"] &&
      tightenAntigravityWindow #[w "Gemini · Weekly" "40.0"] (w "Gemini · Weekly" "12.5") == #[w "Gemini · Weekly" "40.0"] &&
      tightenAntigravityWindow #[w "Claude & GPT · 5h" "3.0"] (w "Gemini · 5h" "0.0") == #[w "Claude & GPT · 5h" "3.0"] &&
      tightenAntigravityWindow #[w "Claude & GPT · 5h" "3.0"] (w "Gemini · 5h" "60.0") == #[w "Gemini · 5h" "60.0", w "Claude & GPT · 5h" "3.0"] do
    throw (IO.userError "r21aGoogleDaily: a second quota source may only raise or add used quota, never lower it or add 0%")
  -- When AICode returns 403 (`ACCESS_TOKEN_SCOPE_INSUFFICIENT`), unused legacy `gemini-2.5` buckets must NOT fabricate `Gemini · 5h: 0.0%`.
  let googleScopeMissing : UsageHttp := fun method url _ _ _ _ _ => do
    if method == "POST" && url.endsWith ":loadCodeAssist" then
      return reply "{\"cloudaicompanionProject\":\"aicode-consumers\"}"
    if method == "POST" && url.endsWith ":retrieveUserQuotaSummary" then
      return reply "{\"groups\":[{\"displayName\":\"Claude and GPT models\",\"buckets\":[{\"bucketId\":\"3p-5h\",\"window\":\"5h\",\"remainingFraction\":1,\"resetTime\":\"2026-11-26T02:42:22Z\"}]}]}"
    if method == "GET" && url == "https://aicode.googleapis.com/v1alpha:fetchQuotaStatus" then
      return .ok (403, "", none)
    if method == "POST" && url.endsWith ":retrieveUserQuota" then
      return reply "{\"buckets\":[{\"modelId\":\"gemini-2.5-pro\",\"remainingFraction\":1,\"resetTime\":\"2026-11-26T02:42:22Z\"}]}"
    throw (IO.userError s!"r21aGoogleScopeMissing: unexpected request {method} {url}")
  let quotaScopeMissing ← fetchLiveProviderUsage hp googleScopeMissing
  let winsScopeMissing := (quotaScopeMissing.fieldArr? "antigravity_windows").getD #[]
  unless winsScopeMissing.size == 1 && winsScopeMissing[0]!.fieldStr? "label" == some "Claude & GPT · 5h" do
    throw (IO.userError s!"r21aGoogleScopeMissing: must omit fake 0% Gemini window when AICode returned 403, got {renderCompact (.arr winsScopeMissing)}")
  let denied ← fetchLiveProviderUsage hp fun _ url _ _ _ _ _ => do
    unless url.endsWith ":loadCodeAssist" do throw (IO.userError "r21aGoogleEligibility: quota read after refusal")
    return reply "{\"ineligibleTiers\":[{\"reasonCode\":\"VALIDATION_REQUIRED\",\"validationUrl\":\"https://fixture.invalid/verify\"}]}"
  unless denied.fieldStr? "status" == some "needs_verification" && denied.fieldStr? "verification_url" == some "https://fixture.invalid/verify" &&
      (projectMemberProviderUsageJv denied "Google").field? "verification_url" == none do
    throw (IO.userError "r21aGoogleEligibility: verification link or member redaction")
  let kimiFile := s!"{root}/auth-empty/kimi-fixture.json"
  let museFile := s!"{root}/auth-empty/meta-fixture.json"
  IO.FS.writeFile museFile "{\"type\":\"meta\",\"access_token\":\"fixture-minted\",\"dca_token\":\"fixture-device\"}"
  IO.FS.writeFile kimiFile "{\"type\":\"kimi\",\"access_token\":\"fixture-expired\"}"
  IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
    "[{\"id\":\"fixture-muse\",\"name\":\"Muse\",\"provider_type\":\"muse-code\",\"api_key\":\"fixture-api\",\"oauth\":{\"refresh_token\":\"meta-fixture.json\"}}]"
  let some muse := (← loadHydratedProviders store root).find? (·.id == "fixture-muse")
    | throw (IO.userError "r21aMuseCredential: hydration")
  let fetchMuse : UsageHttp := fun method url bearer _ _ _ _ => do
    unless method == "POST" && url == "https://api.meta.ai/muse-code/key" && bearer == some "fixture-device" do
      throw (IO.userError "r21aMuseCredential: wrong credential role")
    return reply "{\"subs_tier_name\":\"Fixture Team\",\"key\":\"fixture-secret-mint\"}"
  let m ← fetchLiveProviderUsage muse fetchMuse
  unless m.fieldStr? "muse_plan" == some "Fixture Team" && !(renderCompact m).contains "fixture-secret-mint" do
    throw (IO.userError "r21aMuseCredential: plan or minted-key disclosure")
  discard <| fetchLiveProviderUsage { muse with deviceToken := "" } fun _ _ _ _ _ _ _ =>
    throw (IO.userError "r21aMuseCredential: fell back to minted/API key")
  let calls ← IO.mkRef (#[] : Array String)
  let base ← newProviderRuntimeHub
  let hub := { base with usageHttp := fun method url bearer _ _ _ _ => do
    calls.modify (·.push (bearer.getD ""))
    unless method == "GET" && url == "https://api.kimi.com/coding/v1/usages" do throw (IO.userError "r21aUpkeep: unexpected vendor")
    if bearer == some "fixture-expired" then return .ok (401, "", none)
    return reply "{\"data\":[{\"name\":\"5h\",\"limit\":20,\"used\":5},{\"model_name\":\"all\",\"limit\":100,\"remaining\":40},{\"name\":\"bonus\",\"remaining\":2}]}" }
  let first ← runProviderUsageUpkeepPass hub store root 0
  let account := fileAccountId "kimi" "kimi-fixture.json"
  let cached := fun () => hub.mu.atomically do
    let entry := (← get).usageEntries.find? (fun e => e.providerId == account)
    return (entry.map (·.payload)).getD .null
  unless first == #[account] && (← cached ()).fieldStr? "status" == some "needs_reauth" do
    throw (IO.userError "r21aUpkeep: rejected login not observed")
  unless (← runProviderUsageUpkeepPass hub store root 0).isEmpty do throw (IO.userError "r21aUpkeep: fresh entry re-polled")
  -- The external owner has already rotated the file. This tests consumption, not renewal.
  IO.FS.writeFile kimiFile "{\"type\":\"kimi\",\"access_token\":\"fixture-rotated\"}"
  unless (← runProviderUsageUpkeepPass hub store root 0 0) == #[account] do
    throw (IO.userError "r21aUpkeep: token rotation changed the account identity")
  let k ← cached ()
  unless (← calls.get) == #["fixture-expired", "fixture-rotated"] && k.fieldStr? "status" == some "connected" &&
      k.fieldOrNull "kimi_5h_used_percent" == .num "25" && k.fieldOrNull "kimi_weekly_used_percent" == .num "60" &&
      ((k.fieldArr? "kimi_windows").getD #[]).size == 3 do throw (IO.userError "r21aKimiRotatedTokenAndDataWindows")
  IO.FS.removeFile kimiFile
  IO.FS.removeFile museFile

private def startNativeFixtureJob (store : CoreStore) (mid : String) : IO String := do
  OrbCore.RemoteFleetAndRelay.ensureDurableJobsTable store
  let job ← newUuidV4
  discard <| IO.ofExcept (← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
     "VALUES(?1,?2,'fixture','running','{}','fixture','fixture');") #[job, mid])
  return job

private def nativeGrantContract (store : CoreStore) : IO Unit := do
  let job ← startNativeFixtureJob store "mission"
  let grant ← IO.ofExcept (← mintNativeAntigravityToken store "mission" "member" job "a/b" "carbon" 100)
  let expected : NativeAntigravityGrant := ⟨"mission", "member", "a/b", "carbon"⟩
  unless (← resolveNativeAntigravityToken? store grant 99) == some expected do
    throw (IO.userError "Native grant lost its bound account or model")
  let generic ← IO.ofExcept (← mintMissionProxyToken store "mission" "member" 100)
  if (← resolveNativeAntigravityToken? store generic 99).isSome ||
      (← resolveMissionProxyToken? store grant 99).isSome ||
      (← resolveNativeAntigravityToken? store (grant ++ "30") 99).isSome ||
      (← resolveNativeAntigravityToken? store grant 100).isSome then
    throw (IO.userError "Native grant scope, integrity, or expiry failed")
  revokeSingleMissionProxyToken store grant
  if (← resolveNativeAntigravityToken? store grant 99).isSome ||
      (← resolveMissionProxyToken? store generic 99).isNone then
    throw (IO.userError "Native grant revocation affected the wrong bearer")
  let moved ← mintNativeAntigravityToken store "mission" "member" job "other" "carbon" 200
  unless (moved matches .error "antigravity_continuity_required") do
    throw (IO.userError "Resuming a native conversation switched its account")
  let missingRoute ← mintNativeAntigravityToken store "mission" "member" job "a/b" "carbon" 100 (some "node")
  unless (missingRoute matches .error "native_workspace_route_required") do
    throw (IO.userError "Holder grant must require a saved route")
  IO.ofExcept (← AccountVpnRoutes.set store.missionsDb "a/b" none)
  let held ← IO.ofExcept (← mintNativeAntigravityToken store "mission" "member" job "a/b" "carbon" 100 (some "node"))
  if (← resolveNativeAntigravityToken? store held 99).isSome || (← resolveMissionProxyToken? store held 99).isSome then
    throw (IO.userError "Workspace grant must not authorize raw inference")
  revokeMissionProxyTokensForMission store "mission"

private def nativeGatewayContract (app : CoreAppState) (owner root : String) (now : UInt64) : IO Unit := do
  let file := s!"{root}/auth-empty/antigravity-gateway.json"
  IO.FS.writeFile file (renderCompact (.obj #[("type", .str "antigravity"), ("access_token", .str "fixture-vendor")]))
  try
    let some account := (← loadHydratedProviders app.store root).find? (·.boundOauthFile == "antigravity-gateway.json")
      | throw (IO.userError "Gateway fixture account missing")
    let mission : MissionRecord := {
      id := ← newUuidV4, title := "Gateway fixture", backend := "antigravity", status := "active"
      ownerUserId := owner, modelOverride := "gemini-4-carbon", workingDirectory := root
      createdAt := "2026-01-01T00:00:00Z", updatedAt := "2026-01-01T00:00:00Z" }
    IO.ofExcept (← insertNewMission app.store mission)
    let job ← startNativeFixtureJob app.store mission.id
    let native ← IO.ofExcept (← mintNativeAntigravityToken app.store mission.id owner job account.id "gemini-4-carbon" (now + 60))
    let generic ← IO.ofExcept (← mintMissionProxyToken app.store mission.id owner (now + 60))
    let attempts ← IO.mkRef 0
    let hub ← newProviderRuntimeHub
    let closed := { hub with
      resolveTransport? := some fun _ _ => do
        attempts.modify (· + 1)
        return .error "fixture_offline" }
    let app := { app with providerHub? := some closed, cfg := { app.cfg with nativeSubscriptionEnabled := true, devMode := false } }
    let call := fun token rpc body => postJson app token ("/api/native/antigravity/v1internal:" ++ rpc) body now
    let body := renderCompact (.obj #[("model", .str "gemini-4-carbon")])
    unless (← call generic "streamGenerateContent" body).1 == 401 &&
        (← call native "streamGenerateContent" "{}").1 == 400 &&
        (← call native "streamGenerateContent" "{\"model\":\"other\"}").1 == 403 &&
        (← call native "writeTrajectoryAcls" "{}").1 == 403 && (← attempts.get) == 0 do
      throw (IO.userError "Gateway accepted the wrong credential, model, or account operation")
    unless (← call native "streamGenerateContent" body).1 == 503 && (← attempts.get) == 1 do
      throw (IO.userError "Gateway did not surface an unavailable account route")
    unless (← call native "fetchUserInfo" "{}").1 == 503 && (← attempts.get) == 2 do
      throw (IO.userError "Shared account eligibility bypassed the account route")
    IO.ofExcept (← setUserProviderPref app.store owner account.id false "fixture")
    unless (← call native "streamGenerateContent" body).1 == 403 && (← attempts.get) == 2 do
      throw (IO.userError "An opted-out account still attempted an upstream call")
    -- Re-enable the account and replay `handleNativeAntigravity` 429 vs 403 pool scoping end-to-end.
    IO.ofExcept (← setUserProviderPref app.store owner account.id true "fixture")
    let neonToken ← IO.ofExcept (← mintNativeAntigravityToken app.store mission.id owner job account.id "gemini-4-neon" (now + 60))
    let quota429 := "{\"error\":{\"code\":429,\"message\":\"Individual quota reached. Your quota resets in 1h.\",\"status\":\"RESOURCE_EXHAUSTED\"}}"
    let ban403 := "{\"error\":{\"code\":403,\"message\":\"This service has been disabled in this account for violation of Terms of Service.\",\"status\":\"PERMISSION_DENIED\"}}"
    let upstreamStatus ← IO.mkRef (429 : Nat)
    let upstreamBody ← IO.mkRef quota429
    let liveHub ← newProviderRuntimeHub
    let mockedHub : ProviderRuntimeHub := { liveHub with
      resolveTransport? := some fun _ _ => pure (.ok (some 41099))
      nativeAntigravityHttp? := some fun _ _ _ port? => do
        unless port? == some 41099 do return .error "missing_socks_port"
        let stCode ← upstreamStatus.get
        let bStr ← upstreamBody.get
        return .ok { status := stCode, headers := #[("content-type", "application/json")], body := bStr.toUTF8 } }
    let relayApp := { app with providerHub? := some mockedHub }
    let callRelay := fun token rpc reqBody => postJson relayApp token ("/api/native/antigravity/v1internal:" ++ rpc) reqBody now
    let (sCarbon429, bCarbon429) ← callRelay native "streamGenerateContent"
      (renderCompact (.obj #[("model", .str "gemini-4-carbon-high")]))
    unless sCarbon429 == 429 && ((bCarbon429.fieldOrNull "error").fieldStr? "status") == some "RESOURCE_EXHAUSTED" do
      throw (IO.userError s!"handleNativeAntigravity did not forward upstream 429 untouched ({sCarbon429})")
    -- Relayed 429 on `gemini-4-carbon` parks only `cli_quota_429:gemini-pro`, leaving `gemini-4-neon` & `claude` usable.
    let proUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "gemini-4-carbon"
    let argonUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "gemini-4-argon"
    let flashUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "gemini-4-neon"
    let claudeUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "claude-sonnet-4-6"
    unless !proUsable && !argonUsable && flashUsable && claudeUsable do
      throw (IO.userError s!"handleNativeAntigravity Carbon 429 did not scope to gemini-pro: pro={proUsable} argon={argonUsable} flash={flashUsable} claude={claudeUsable}")
    let hubWinsAfterCarbon ← mockedHub.mu.atomically do
      return ((← get).usageEntries.find? (·.providerId == account.id)).bind (·.payload.fieldArr? "antigravity_windows") |>.getD #[]
    unless hubWinsAfterCarbon.any (fun w => w.fieldStr? "label" == some "cli_quota_429:gemini-pro") &&
        !hubWinsAfterCarbon.any (fun w => w.fieldStr? "label" == some "cli_quota_429:gemini-flash") &&
        !hubWinsAfterCarbon.any (fun w => w.fieldStr? "label" == some "cli_quota_429") do
      throw (IO.userError s!"Expected cli_quota_429:gemini-pro window after Carbon 429, got {renderCompact (.arr hubWinsAfterCarbon)}")
    -- Relayed 429 on `gemini-4-neon` adds `cli_quota_429:gemini-flash` without parking Claude.
    let (sNeon429, _) ← callRelay neonToken "streamGenerateContent"
      (renderCompact (.obj #[("model", .str "gemini-4-neon-medium")]))
    let flashAfterNeon429 ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "gemini-4-neon"
    let claudeAfterNeon429 ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "claude-sonnet-4-6"
    unless sNeon429 == 429 && !flashAfterNeon429 && claudeAfterNeon429 do
      throw (IO.userError s!"handleNativeAntigravity Neon 429 did not scope to gemini-flash: flash={flashAfterNeon429} claude={claudeAfterNeon429}")
    -- Relayed 403 ToS ban parks account-wide (`cli_quota_429`), blocking Claude as well.
    upstreamStatus.set 403
    upstreamBody.set ban403
    let (sBan403, _) ← callRelay neonToken "streamGenerateContent"
      (renderCompact (.obj #[("model", .str "gemini-4-neon-medium")]))
    let claudeAfterBan ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some mockedHub) account now "claude-sonnet-4-6"
    unless sBan403 == 403 && !claudeAfterBan do
      throw (IO.userError s!"handleNativeAntigravity 403 ToS ban did not park account-wide: status={sBan403} claude={claudeAfterBan}")
    discard <| IO.ofExcept (← execParamQuery app.store.missionsDb
      "UPDATE remote_node_jobs SET state='succeeded' WHERE job_id=?1;" #[job])
    unless (← call native "fetchAdminControls" "{}").1 == 401 do
      throw (IO.userError "A finished job retained access after a poller restart")
    revokeMissionProxyTokensForMission app.store mission.id
    unless (← call native "fetchAdminControls" "{}").1 == 401 do
      throw (IO.userError "Gateway retained a revoked mission")
  finally IO.FS.removeFile file

/-- Antigravity on Core accounts for a mission on the user's computer
    (`POST /api/control/missions/:id/antigravity-grant`, docs/ANTIGRAVITY.md), as a fleet node
    gets it: the chosen account's own login and the relay URL of its own VPN exit. Replays: each
    account gets its own exit and never a Direct one; the account a turn used runs out of quota
    (reported by the computer), so the next turn gets the other; a route that cannot be had and
    every account parked are plain refusals; only the owner's client mission, only a current
    desktop. -/
private def localAntigravityGrantContract (app : CoreAppState) (admin member : UserRecord)
    (root : String) (now : UInt64) : IO Unit := do
  let files := #["antigravity-local-a.json", "antigravity-local-b.json", "antigravity-local-direct.json"]
  for (f, tok) in files.zip #["fixture-local-a", "fixture-local-b", "fixture-local-direct"] do
    IO.FS.writeFile s!"{root}/auth-empty/{f}" (renderCompact (.obj #[("type", .str "antigravity"),
      ("access_token", .str s!"{tok}-access"), ("refresh_token", .str s!"{tok}-refresh"),
      ("timestamp", .nat 1700000000), ("expires_in", .nat 3600)]))
  let accounts ← loadHydratedProviders app.store root
  let find := fun (file : String) => do
    let some hp := accounts.find? (·.boundOauthFile == file) | throw (IO.userError s!"missing fixture {file}")
    return hp
  let a ← find "antigravity-local-a.json"
  let b ← find "antigravity-local-b.json"
  let direct ← find "antigravity-local-direct.json"
  IO.ofExcept (← AccountVpnRoutes.set app.store.missionsDb a.id (some "NL"))
  IO.ofExcept (← AccountVpnRoutes.set app.store.missionsDb b.id (some "DE"))
  IO.ofExcept (← AccountVpnRoutes.set app.store.missionsDb direct.id none)
  -- Each VPN-routed account's exit can be allocated unless `down`; a Direct one has none.
  let down ← IO.mkRef (#[] : Array String)
  let hub ← newProviderRuntimeHub
  let hub := { hub with resolveTransport? := some fun _ account => do
    if (← down.get).contains account then return .error "vpn_exit_in_use"
    if account == a.id then return .ok (some 41001)
    if account == b.id then return .ok (some 41002)
    return .ok none }
  -- Core's account relay over the mesh, as nodes reach it (`vpnMeshRelayUrl?`).
  let sup ← OrbCore.RemoteDispatch.newRemoteJobSupervisor
  let relayUrl : String → String → Option String := fun provider account =>
    some s!"socks5h://{provider}%2F{account}:mac@10.88.0.1:8318"
  let sup := { sup with vpnMeshRelayUrl? := some relayUrl }
  let on := { app with providerHub? := some hub, remoteSup? := some sup,
                       cfg := { app.cfg with localAntigravityEnabled := true, devMode := false } }
  let jwt := mintSessionTokenV2 app.cfg.jwtSecret admin.id admin.role admin.sessionEpoch (now + 3600)
  let memberJwt := mintSessionTokenV2 app.cfg.jwtSecret member.id member.role member.sessionEpoch (now + 3600)
  let newMission := fun (placement : String) => do
    let m : MissionRecord := {
      id := ← newUuidV4, title := "Local Antigravity fixture", backend := "antigravity", status := "active"
      ownerUserId := admin.id, modelOverride := "gemini-4-carbon", workingDirectory := root
      placementKind := placement
      createdAt := "2026-12-02T00:00:00Z", updatedAt := "2026-12-02T00:00:00Z" }
    IO.ofExcept (← insertNewMission app.store m)
    return m.id
  let grantFor := fun (a : CoreAppState) (token mid : String) =>
    postJson a token s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-carbon\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now
  let grantOk := fun (label : String) (r : Nat × JVal) => do
    let (status, g) := r
    unless status == 201 do throw (IO.userError s!"{label}: refused ({status}) {renderCompact g}")
    return g
  -- The login and the exit belong to the account Core chose.
  let lentTo := fun (g : JVal) (hp : HydratedProvider) (tok : String) =>
    g.fieldStr? "account_id" == some hp.id &&
    (g.fieldOrNull "login").fieldStr? "access_token" == some s!"{tok}-access" &&
    -- No refresh token leaves Core.
    (g.fieldOrNull "login").fieldStr? "refresh_token" == none &&
    (g.fieldOrNull "proxy_env").fieldStr? "HTTPS_PROXY" == some s!"socks5h://antigravity%2F{hp.id}:mac@10.88.0.1:8318" &&
    (g.fieldOrNull "proxy_env").fieldStr? "ALL_PROXY" == some s!"socks5h://antigravity%2F{hp.id}:mac@10.88.0.1:8318" &&
    -- GitHub stays off the account relay: `gh` cannot use a `socks5h` proxy.
    ((((g.fieldOrNull "proxy_env").fieldStr? "NO_PROXY").getD "").splitOn ",").contains "github.com"
  -- Any other Antigravity account an earlier fixture left is parked in this hub only.
  for hp in accounts do
    if hp.providerType == "antigravity" && ![a.id, b.id, direct.id].contains hp.id then
      OrbCore.RemoteDispatch.recordAntigravityQuotaExhaustion (some hub) (some hp.id) none now (now + 7200)
  try
    let mid ← newMission "client"
    let cloud ← newMission "managed"
    let (offStatus, offBody) ← grantFor app jwt mid
    unless offStatus == 403 && offBody.fieldStr? "error" == some "local_antigravity_disabled" do
      throw (IO.userError s!"A local Antigravity account was lent with the setting off ({offStatus})")
    -- A desktop that still runs the relay launcher (revision 2) is refused plainly, by build.
    let (oldStatus, oldBody) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-carbon\",\"relay_protocol\":2,\"client_build\":\"684693f57\"}" now
    unless oldStatus == 409 && oldBody.fieldStr? "error" == some "local_client_outdated" &&
        oldBody.fieldStr? "message" == some "Your Orb desktop is out of date (build 684693f57). Run `rebuild`, then reopen Orb." &&
        oldBody.field? "login" == none do
      throw (IO.userError s!"An outdated desktop was not refused plainly ({oldStatus}): {renderCompact oldBody}")
    let (memberStatus, memberBody) ← grantFor on memberJwt mid
    let (cloudStatus, cloudBody) ← grantFor on jwt cloud
    unless (memberStatus == 403 || memberStatus == 404) && memberBody.field? "login" == none &&
        cloudStatus == 409 && cloudBody.fieldStr? "error" == some "not_local_antigravity_mission" do
      throw (IO.userError "A login was lent for another user's mission or a mission not on the user's computer")
    -- Turn 1: a VPN-routed account (never the Direct one), its own login and its own exit.
    let g1 ← grantOk "turn 1" (← grantFor on jwt mid)
    let (first, firstTok, second, secondTok) :=
      if g1.fieldStr? "account_id" == some a.id then (a, "fixture-local-a", b, "fixture-local-b")
      else (b, "fixture-local-b", a, "fixture-local-a")
    unless lentTo g1 first firstTok do
      throw (IO.userError s!"Turn 1 did not get one VPN-routed account's own login and exit: {(g1.fieldStr? "account_id")}")
    -- The computer reports Google's quota answer; Core parks the account; turn 2 gets the other.
    let (outStatus, outBody) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-outcome"
      (renderCompact (.obj #[("account_id", .str first.id),
        ("error", .str "Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 2h).")])) now
    unless outStatus == 200 && outBody.fieldBool? "parked" == some true do
      throw (IO.userError s!"A reported quota failure did not park the account ({outStatus})")
    let (memberOut, _) ← postJson on memberJwt s!"/api/control/missions/{mid}/antigravity-outcome"
      (renderCompact (.obj #[("account_id", .str second.id), ("error", .str "quota reached (429 RESOURCE_EXHAUSTED)")])) now
    unless memberOut == 403 || memberOut == 404 do
      throw (IO.userError "Another user could park an account through someone else's mission")
    let g2 ← grantOk "turn 2" (← grantFor on jwt mid)
    unless lentTo g2 second secondTok do
      throw (IO.userError "The next turn did not move to the other account, with its own login and exit")
    -- Its exit cannot be had and the other account is parked: refused, never the Direct one.
    down.set #[second.id]
    let (sWait, gWait) ← grantFor on jwt mid
    unless sWait == 409 && gWait.fieldStr? "error" == some "antigravity_vpn_route_waiting" && gWait.field? "login" == none do
      throw (IO.userError s!"A turn without a usable VPN exit was not refused ({sWait}): {renderCompact gWait}")
    down.set #[]
    -- Without Core's mesh relay there is no way to the exit: refused, no login lent.
    let (sNoRelay, gNoRelay) ← grantFor { on with remoteSup? := none } jwt mid
    unless sNoRelay == 503 && gNoRelay.fieldStr? "error" == some "antigravity_vpn_relay_unconfigured" &&
        gNoRelay.field? "login" == none do
      throw (IO.userError s!"A login was lent without a VPN relay ({sNoRelay})")
    -- Every VPN-routed account parked: a plain refusal, no login.
    OrbCore.RemoteDispatch.recordAntigravityQuotaExhaustion (some hub) (some second.id) none now (now + 7200)
    let (s3, g3) ← grantFor on jwt mid
    let g3Msg := (g3.fieldStr? "message").getD ""
    unless s3 == 409 && g3.fieldStr? "error" == some "antigravity_accounts_unavailable" &&
        g3.field? "login" == none && g3Msg.contains "Direct mode" do
      throw (IO.userError s!"All parked accounts did not refuse with Direct-mode hint ({s3}): {renderCompact g3}")
    -- Per-pool quota independence: an exhausted `Claude & GPT · Weekly` pool on `a` must not block
    -- `Gemini 4 Neon`, and an exhausted `Gemini · Weekly` pool on `b` must not block `Claude`.
    hub.mu.atomically do
      let st ← get
      let others := st.usageEntries.filter (fun e => e.providerId != a.id && e.providerId != b.id)
      let entryA : CachedUsageEntry := {
        providerId := a.id, fetchedSec := now, fetchedIso := "2026-12-07T15:29:14Z", refreshing := false
        payload := .obj #[
          ("provider_id", .str a.id), ("status", .str "connected"),
          ("antigravity_windows", .arr #[
            .obj #[("label", .str "Gemini · 5h"), ("used_percent", .num "49.7"), ("reset_at", .num s!"{now + 3600}")],
            .obj #[("label", .str "Gemini · Weekly"), ("used_percent", .num "0.0"), ("reset_at", .num s!"{now + 86400}")],
            .obj #[("label", .str "Claude & GPT · Weekly"), ("used_percent", .num "100.0"), ("reset_at", .num s!"{now + 86400}")]
          ])] }
      let entryB : CachedUsageEntry := {
        providerId := b.id, fetchedSec := now, fetchedIso := "2026-12-07T15:29:23Z", refreshing := false
        payload := .obj #[
          ("provider_id", .str b.id), ("status", .str "connected"),
          ("antigravity_windows", .arr #[
            .obj #[("label", .str "Gemini · 5h"), ("used_percent", .num "0.0"), ("reset_at", .num s!"{now + 3600}")],
            .obj #[("label", .str "Gemini · Weekly"), ("used_percent", .num "100.0"), ("reset_at", .num s!"{now + 86400}")],
            .obj #[("label", .str "Claude & GPT · Weekly"), ("used_percent", .num "41.7"), ("reset_at", .num s!"{now + 86400}")]
          ])] }
      set { st with usageEntries := others ++ #[entryA, entryB] }
    let gNeon ← grantOk "gemini-4-neon with 3p weekly exhausted" (← postJson on jwt
      s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-neon\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now)
    unless lentTo gNeon a "fixture-local-a" do
      throw (IO.userError s!"Exhausted Claude & GPT · Weekly blocked Gemini 4 Neon on account A: {renderCompact gNeon}")
    let gClaude ← grantOk "claude-sonnet-4-6 with gemini weekly exhausted" (← postJson on jwt
      s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"claude-sonnet-4-6\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now)
    unless lentTo gClaude b "fixture-local-b" do
      throw (IO.userError s!"Exhausted Gemini · Weekly blocked Claude on account B: {renderCompact gClaude}")
    let (claudeOutSt, _) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-outcome"
      (renderCompact (.obj #[("account_id", .str b.id), ("model", .str "claude-sonnet-4-6"),
        ("error", .str "Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 2h).")])) now
    unless claudeOutSt == 200 do
      throw (IO.userError s!"Claude outcome failed ({claudeOutSt})")
    let (sClaudeAllOut, _) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"claude-sonnet-4-6\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now
    unless sClaudeAllOut == 409 do
      throw (IO.userError s!"Claude should be out of quota across both VPN accounts ({sClaudeAllOut})")
    let gNeonStillOk ← grantOk "gemini-4-neon unaffected by Claude 429" (← postJson on jwt
      s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-neon\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now)
    unless lentTo gNeonStillOk a "fixture-local-a" do
      throw (IO.userError "Claude 429 outcome wrongly blocked Gemini 4 Neon")
    -- Split Gemini Pro (`carbon`/`argon`) vs Gemini Flash (`neon`): a Carbon 429 on `a` records
    -- `cli_quota_429:gemini-pro`, blocking Carbon on `a` while leaving Neon eligible on `a`.
    let (carbonOutSt, _) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-outcome"
      (renderCompact (.obj #[("account_id", .str a.id), ("model", .str "gemini-4-carbon"),
        ("error", .str "Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 2h).")])) now
    unless carbonOutSt == 200 do
      throw (IO.userError s!"Carbon 429 outcome failed ({carbonOutSt})")
    let (sCarbonAllOut, _) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-carbon\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now
    unless sCarbonAllOut == 409 do
      throw (IO.userError s!"Carbon should be exhausted on A (cli_quota_429:gemini-pro) and B (Gemini · Weekly 100%), got {sCarbonAllOut}")
    let gNeonAfterCarbon429 ← grantOk "gemini-4-neon unaffected by Carbon 429" (← postJson on jwt
      s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-neon\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now)
    unless lentTo gNeonAfterCarbon429 a "fixture-local-a" do
      throw (IO.userError "Carbon 429 (cli_quota_429:gemini-pro) wrongly blocked Gemini 4 Neon on account A")
    -- Exhausting Neon (`cli_quota_429:gemini-flash`) on `a` then blocks Neon on `a` as well.
    let (neonOutSt, _) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-outcome"
      (renderCompact (.obj #[("account_id", .str a.id), ("model", .str "gemini-4-neon"),
        ("error", .str "Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 2h).")])) now
    let (sNeonAllOut, _) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-grant"
      "{\"model\":\"gemini-4-neon\",\"relay_protocol\":3,\"client_build\":\"198d0a08b\"}" now
    unless neonOutSt == 200 && sNeonAllOut == 409 do
      throw (IO.userError s!"Neon 429 (cli_quota_429:gemini-flash) did not exhaust Gemini 4 Neon ({neonOutSt}, {sNeonAllOut})")
    let poolOf := OrbCore.RemoteDispatch.antigravityModelQuotaPool
    let applies := fun (lbl mdl : String) =>
      OrbCore.RemoteDispatch.antigravityWindowAppliesToModel (.obj #[("label", .str lbl)]) mdl
    unless poolOf "gemini-4-carbon" == "gemini-pro" &&
        poolOf "gemini-4-argon-high" == "gemini-pro" &&
        poolOf "agy-model-medium" == "gemini-pro" &&
        poolOf "gemini-2.5-pro" == "gemini-pro" &&
        poolOf "gemini-4-neon" == "gemini-flash" &&
        poolOf "antigravity/gemini-4-neon-low" == "gemini-flash" &&
        poolOf "gemini-2.5-flash" == "gemini-flash" &&
        poolOf "gemini-3-pro-image" == "image" &&
        poolOf "claude-sonnet-4-6" == "claude" &&
        poolOf "" == "gemini" &&
        applies "cli_quota_429:gemini-pro" "gemini-4-carbon" &&
        !applies "cli_quota_429:gemini-pro" "gemini-4-neon" &&
        applies "cli_quota_429:gemini-flash" "gemini-4-neon" &&
        !applies "cli_quota_429:gemini-flash" "gemini-4-carbon" &&
        applies "Gemini · Weekly" "gemini-4-carbon" &&
        applies "Gemini · Weekly" "gemini-4-neon" &&
        !applies "Gemini · Weekly" "claude-sonnet-4-6" do
      throw (IO.userError "antigravityModelQuotaPool / antigravityWindowAppliesToModel Pro vs Flash split mismatch")
    -- A reported verification failure also records an `error` event with `account_action` so
    -- Desktop and Android can show the account name and "Verify with Google" on local missions.
    let verifyMsg := "Google asks the owner to verify this Antigravity account before it can be used. Sign in to the account in a browser, complete Google's verification, then retry."
    let (verOutSt, verOutBody) ← postJson on jwt s!"/api/control/missions/{mid}/antigravity-outcome"
      (renderCompact (.obj #[("account_id", .str b.id), ("model", .str "gemini-4-neon"),
        ("error", .str verifyMsg)])) now
    unless verOutSt == 200 && verOutBody.fieldBool? "parked" == some true do
      throw (IO.userError s!"Verification outcome did not park the account ({verOutSt})")
    let evRows ← match ← execParamQuery app.store.missionsDb
        "SELECT payload FROM mission_events WHERE mission_id=?1 AND event_type='error' ORDER BY sequence DESC LIMIT 1;"
        #[mid] with
      | .ok r => pure r
      | .error e => throw (IO.userError s!"Failed to query mission_events: {e}")
    let lastErrJson := if evRows.size > 1 then (evRows[1]![0]?.getD "") else ""
    let lastErrJv := (OrbBin.Json.parse lastErrJson).toOption.getD .null
    let act := lastErrJv.field? "account_action"
    unless lastErrJv.fieldStr? "code" == some "antigravity_verification_required" &&
        act.bind (·.fieldStr? "kind") == some "verify_account" &&
        act.bind (·.fieldStr? "provider_id") == some b.id &&
        !lastErrJson.contains '@' do
      throw (IO.userError s!"Verification outcome did not record account_action error event: {lastErrJson}")
    -- Core restart persistence: when a usage read sees `Gemini · Weekly` exhausted (`100.0%`), it
    -- persists into `sandboxed_gemini_windows` on disk so a freshly restarted Core (empty `coldHub`)
    -- skips the exhausted account on the very first turn instead of choosing blindly.
    clearAntigravityQuotaParks hub a.id a.boundOauthFile
    clearAntigravityQuotaParks hub b.id b.boundOauthFile
    discard <| execParamQuery app.store.missionsDb "DELETE FROM provider_auth_health;" #[]
    persistAntigravityUsageWindows a.boundOauthFile (.obj #[
      ("antigravity_windows", .arr #[
        .obj #[("label", .str "Gemini · 5h"), ("used_percent", .num "18.0"), ("reset_at", .num s!"{now + 3600}")],
        .obj #[("label", .str "Gemini · Weekly"), ("used_percent", .num "100.0"), ("reset_at", .num s!"{now + 86400}")],
        .obj #[("label", .str "Claude & GPT · Weekly"), ("used_percent", .num "20.0"), ("reset_at", .num s!"{now + 86400}")]
      ])
    ]) now
    persistAntigravityUsageWindows b.boundOauthFile (.obj #[
      ("antigravity_windows", .arr #[
        .obj #[("label", .str "Gemini · Weekly"), ("used_percent", .num "15.0"), ("reset_at", .num s!"{now + 86400}")]
      ])
    ]) now
    let coldHub ← newProviderRuntimeHub
    let coldHub := { coldHub with resolveTransport? := hub.resolveTransport? }
    let coldApp := { on with providerHub? := some coldHub }
    let aGeminiColdUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some coldHub) a now (model := "gemini-4-carbon")
    let aClaudeColdUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some coldHub) a now (model := "claude-sonnet-4-6")
    let bGeminiColdUsable ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some coldHub) b now (model := "gemini-4-carbon")
    unless !aGeminiColdUsable && aClaudeColdUsable && bGeminiColdUsable do
      throw (IO.userError s!"Persisted Gemini · Weekly window must block Gemini (not Claude) on cold restart: aGem={aGeminiColdUsable} aClaude={aClaudeColdUsable} bGem={bGeminiColdUsable}")
    let gCold ← grantOk "cold restart chooses non-exhausted account B immediately" (← grantFor coldApp jwt mid)
    unless lentTo gCold b "fixture-local-b" do
      throw (IO.userError s!"Cold restart picked exhausted account A instead of B: {renderCompact gCold}")
    -- When a subsequent usage read reports quota available again (`< 100%`), the persisted exhausted window clears.
    persistAntigravityUsageWindows a.boundOauthFile (.obj #[
      ("antigravity_windows", .arr #[
        .obj #[("label", .str "Gemini · Weekly"), ("used_percent", .num "12.5"), ("reset_at", .num s!"{now + 86400}")]
      ])
    ]) now
    let aRecoveredCold ← OrbCore.RemoteDispatch.antigravityAccountUsable app.store (some coldHub) a now (model := "gemini-4-carbon")
    unless aRecoveredCold do
      throw (IO.userError "Persisted Gemini · Weekly window did not clear once usage reported < 100%")
  finally
    for f in files do discard <| (IO.FS.removeFile s!"{root}/auth-empty/{f}").toBaseIO
    for hp in [a, b, direct] do discard <| AccountVpnRoutes.set app.store.missionsDb hp.id none

/-- `/api/health?client_build=<sha>`: how far behind Core's first-parent history a build is. -/
private def buildHistoryContract : IO Unit := do
  let history := "3bd0d67a5aa0e3d1\nf6a461a02bb\nb1ab99613cc\n684693f57dd\n\n"
  unless commitsBehindInHistory history "3bd0d67" == some 0 && commitsBehindInHistory history "684693f57" == some 3 &&
      commitsBehindInHistory history "deadbeef" == none do
    throw (IO.userError "commitsBehindInHistory miscounts a client build")

/-- Which relayed Google answers park an Antigravity account (`antigravityRelayParkSecs?`). -/
private def relayParkContract : IO Unit := do
  let park := OrbCore.RemoteDispatch.antigravityRelayParkSecs?
  let quota := "{\"error\":{\"code\":429,\"message\":\"Individual quota reached. Your quota resets in 1h.\",\"status\":\"RESOURCE_EXHAUSTED\"}}"
  let cases : Array (String × Bool) := #[
    ("quota with reset", (park 429 "streamGenerateContent" quota).any (· ≥ 60)),
    ("quota without reset", park 429 "streamGenerateContent" "{\"error\":{\"status\":\"QUOTA_EXHAUSTED\"}}" == some 3600),
    ("short rate limit", park 429 "streamGenerateContent" "Resource has been exhausted (e.g. check quota)." == none),
    ("terms-of-service ban", park 403 "streamGenerateContent" "{\"error\":{\"code\":403,\"message\":\"This service has been disabled in this account for violation of Terms of Service.\",\"status\":\"PERMISSION_DENIED\"}}" == some 86400),
    ("verification refusal", park 403 "fetchUserInfo" "Eligibility check failed: Your current account is not eligible for Antigravity." == some 21600),
    ("verification in loadCodeAssist", park 200 "loadCodeAssist" "{\"ineligibleTiers\":[{\"reasonCode\":\"VERIFY\"}]}" == some 21600),
    ("eligible account", park 200 "loadCodeAssist" "{\"currentTier\":{\"id\":\"standard\"},\"cloudaicompanionProject\":\"p\"}" == none),
    ("ordinary answer", park 200 "streamGenerateContent" "{}" == none)]
  for (name, ok) in cases do
    unless ok do throw (IO.userError s!"relay park rule: {name}")

/-- A member catalog is discovered by the native CLI using a private account profile.
    Use a fake executable to check the effective HOME and egress without a vendor call. -/
private def memberNativeCatalog (store : CoreStore) (root : String) : IO Unit := do
  let authDir := s!"{root}/auth-empty"
  let bin := s!"{root}/probe-bin"
  let first := s!"{authDir}/antigravity-first.json"
  let second := s!"{authDir}/antigravity-second.json"
  let previousPath ← IO.getEnv "PATH"
  IO.FS.createDirAll bin
  let writeAccount := fun (path token : String) =>
    IO.FS.writeFile path (renderCompact (.obj #[("type", .str "antigravity"), ("access_token", .str token)]))
  try
    writeAccount first "fixture-one"
    writeAccount second "fixture-two"
    IO.FS.writeFile s!"{bin}/agy" ("#!/bin/sh\nset -eu\ntest \"$1\" = models\n" ++
      "case $(cat \"$HOME/.gemini/antigravity-cli/antigravity-oauth-token\") in\n" ++
      "*fixture-one*) test \"$HTTPS_PROXY\" = socks5://127.0.0.1:41001; printf 'first-model\\tFirst model\\n';;\n" ++
      "*fixture-two*) test -z \"${HTTPS_PROXY:-}\"; printf 'second-model\\tSecond model\\n';;\n*) exit 1;;\nesac\n")
    IO.ofExcept <| if (← chmod s!"{bin}/agy" 0o755) == 0 then .ok () else .error "catalog fixture permissions"
    setenvVar "PATH" (bin ++ ":" ++ previousPath.getD "/usr/bin:/bin")
    let accounts ← loadHydratedProviders store root
    let some a := accounts.find? (·.boundOauthFile == "antigravity-first.json")
      | throw (IO.userError "missing first catalog fixture")
    let some b := accounts.find? (·.boundOauthFile == "antigravity-second.json")
      | throw (IO.userError "missing second catalog fixture")
    let hub ← newProviderRuntimeHub
    let routed := { hub with
      resolveTransport? := some fun _ account => pure (.ok (if account == a.id then some 41001 else none)) }
    let list := fun (hub : ProviderRuntimeHub) user => memberAntigravityModels hub store root user true
    let seen ← IO.mkRef (#[] : Array String)
    let scopedHub ← newProviderRuntimeHub
    let scopedHub := { scopedHub with resolveTransport? := some fun _ account => do
      seen.modify (·.push account)
      return .ok none }
    let restricted := nativeCatalogForRequest (.selected "worker" "other" b.id) scopedHub store root
    unless (← restricted "member" "/?node_id=worker" true true true).isEmpty &&
        (← restricted "other" "/?node_id=elsewhere" false true false).isEmpty && (← seen.get).isEmpty do
      throw (IO.userError "a catalog request probed outside the native canary")
    let expected := #[("second-model", "Second model")]
    unless (← restricted "other" "/?node_id=worker" false true false) == expected &&
        (← restricted "other" "/" true false false) == expected && (← seen.get) == #[b.id] do
      throw (IO.userError "native catalog failed to isolate the selected account before lookup")
    IO.ofExcept (← setUserProviderPref store "member" a.id false "fixture")
    unless (← list routed "member") == #[("second-model", "Second model")] do
      throw (IO.userError "member saw a disabled account or failed to discover the Direct account")
    let both ← list routed "other"
    unless both.contains ("first-model", "First model") && both.contains ("second-model", "Second model") do
      throw (IO.userError "native discovery missed an eligible account or its VPN")
    IO.ofExcept (← setUserProviderPref store "member" b.id false "fixture")
    unless (← list routed "member").isEmpty do
      throw (IO.userError "a cached catalog survived a personal opt-out")
    let denied ← newProviderRuntimeHub
    let unavailable ← (list { denied with resolveTransport? := some fun _ _ => pure (.error "offline") } "other").toBaseIO
    if unavailable.isOk then
      throw (IO.userError "native catalog continued after route refusal")
    unless (← list { routed with mu := denied.mu } "other").contains ("first-model", "First model") do
      throw (IO.userError "native catalog failed to recover after route restoration")
    -- Admin catalog discovery under `.unrestricted` must NEVER bypass a configured VPN
    -- route via host-level direct `getCachedAntigravityModels`: route through per-account
    -- `resolveTransport?` and fail closed when transport or user scope is unavailable.
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb a.id (some "NL"))
    try
      let adminRoutedHub ← newProviderRuntimeHub
      let adminSeen ← IO.mkRef (#[] : Array String)
      let adminRouted := { adminRoutedHub with
        resolveTransport? := some fun _ account => do
          adminSeen.modify (·.push account)
          return .ok (if account == a.id then some 41001 else none) }
      let adminModels ← nativeCatalogForRequest .unrestricted adminRouted store root "admin-user" "/" true true false
      unless adminModels.contains ("first-model", "First model") && (← adminSeen.get).contains a.id do
        throw (IO.userError "admin unrestricted catalog bypassed per-account VPN transport")
      -- `force := true` must bypass the 300s `memberAgyCatalogs` cache on the same hub and fail closed immediately.
      let adminForcedUnavail ← (nativeCatalogForRequest .unrestricted
        { adminRouted with resolveTransport? := some fun _ _ => pure (.error "offline") }
        store root "admin-user" "/" true true true).toBaseIO
      if adminForcedUnavail.isOk then
        throw (IO.userError "admin unrestricted catalog with force=true returned stale cached models instead of failing closed")
      let adminDeniedHub ← newProviderRuntimeHub
      let adminDenied := { adminDeniedHub with resolveTransport? := some fun _ _ => pure (.error "offline") }
      let adminUnavail ← (nativeCatalogForRequest .unrestricted adminDenied store root "admin-user" "/" true true false).toBaseIO
      if adminUnavail.isOk then
        throw (IO.userError "admin unrestricted catalog fell back to Direct after VPN transport refusal")
      let unscoped ← (nativeCatalogForRequest .unrestricted adminRouted store root "" "/" true true false).toBaseIO
      if unscoped.isOk then
        throw (IO.userError "unscoped admin catalog bypassed per-account VPN requirement")
    finally
      discard <| AccountVpnRoutes.set store.missionsDb a.id none
  finally
    match previousPath with
    | some value => setenvVar "PATH" value
    | none => unsetenvVar "PATH"
    for file in #[first, second] do
      try IO.FS.removeFile file catch _ => pure ()

def checkNativeCanary : IO Unit := do
  let permits := fun (scope : NativeCanary.Scope) node owner account => match scope.accountFor node owner with
    | .ok only => only.all (· == account)
    | .error _ => false
  let specific := NativeCanary.parse (some "member/account") "worker"
  unless permits specific "worker" "member" "account" &&
      !permits specific "worker" "other" "account" && !permits specific "other" "member" "account" &&
      !permits specific "worker" "member" "other" && specific.permitsNode "ordinary" "other" &&
      !specific.permitsNode "worker" "other" && permits (NativeCanary.parse none "worker") "any" "any" "any" do
    throw (IO.userError "native canary crossed its node, member or account fence")
  for raw in #["", "member", "/account", "member/", "member/account/extra"] do
    let incomplete := NativeCanary.parse (some raw) "worker"
    unless !permits incomplete "worker" "member" "account" && !incomplete.permitsNode "worker" "member" do
      throw (IO.userError "incomplete native canary setting admitted a member")
  unless !permits (NativeCanary.parse (some "member/account") "") "worker" "member" "account" do
    throw (IO.userError "native canary accepted a missing worker")

/-- V2 end-to-end routing contract:
    1) Multi-account priority reorder (`POST /api/ai/providers/reorder`) persists across
       `GET /api/ai/providers`, refreshes `chainsRef`, updates `GET /api/model-routing/chains/:id/resolve`,
       and governs live `/v1/chat/completions` attempt order & failover.
    2) Per-user `user_provider_prefs` skips a disabled primary account and falls through to
       the remaining enabled secondary account instead of falsely returning `403`.
    3) `GET /api/model-routing/health` and `POST /api/model-routing/health/:id/clear` match
       Antigravity per-model pool keys (`cliproxyapi:antigravity:<model>`), decode percent-encoded
       account IDs (`cliproxyapi%3A...`), and clear BOTH `proxyCooldownsRef` and `healthTracker?`.
    4) `POST /api/model-routing/chains/:id/test` probes custom (non-`builtin/`) chains by exact ID.
    5) Disabled-account deduplication prevents a duplicate synthetic row when an enabled DB row
       points at a disabled on-disk sidecar auth file via `cli_proxy_auth_file`. -/
private def v2RoutingEndToEndContract
    (app : CoreAppState) (store : CoreStore) (root jwt memberJwt : String)
    (cooldownsRef : IO.Ref (Array AccountCooldown)) (now : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let acctA := "v2-xai-a"
  let acctB := "v2-xai-b"
  let customChainId := "v2-custom-chain"
  let agId := "v2-ag-oauth"
  let agEnabledDisabledFile := "antigravity-v2-disabled.json"
  let agEnabledDisabledPath := s!"{root}/auth-empty/{agEnabledDisabledFile}"
  let origProvidersRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  let tracker ← newProviderHealthTracker 1 2
  let tried ← IO.mkRef (#[] : Array String)
  let failPrimary ← IO.mkRef true
  let failAll ← IO.mkRef false
  let v2App : CoreAppState := {
    app with
    healthTracker? := some tracker
    proxyMockTransport? := some (fun target => do
      tried.modify (·.push target.accountId)
      if (← failAll.get) || ((← failPrimary.get) && target.accountId == acctB) then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json"), ("Retry-After", "30")]
          body := "{\"error\":{\"type\":\"rate_limit_exceeded\",\"message\":\"try next account\"}}".toUTF8
        }
      return .ok {
        status := 200
        headers := #[("Content-Type", "application/json")]
        body := s!"\{\"model\":{jsonEscape target.modelId},\"choices\":[\{\"message\":\{\"role\":\"assistant\",\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
      })
  }
  try
    -- Seed two enabled xAI API-key accounts (`v2-xai-a`, `v2-xai-b`) + custom chain.
    for (pid, nm, key) in #[(acctA, "xAI Primary", "sk-v2-a"), (acctB, "xAI Backup", "sk-v2-b")] do
      match ← upsertAIProvider store {
        id := pid, providerType := "xai", name := nm, enabled := true,
        apiKey := key, updatedAt := "1700001000"
      } with
      | .error e => throw (IO.userError s!"v2 seed provider {pid} failed: {e}")
      | .ok () => pure ()
    let (createSt, _) ← postJson v2App jwt "/api/model-routing/chains"
      (renderCompact (.obj #[
        ("id", .str customChainId),
        ("name", .str "V2 Custom Chain"),
        ("entries", .arr #[.obj #[("provider_id", .str "xai"), ("model_id", .str "grok-4")]])
      ])) now
    if createSt != 201 then
      failures := failures.push s!"v2: create custom chain expected 201, got {createSt}"

    -- Initial resolve must include both accounts with `v2-openai-a` before `v2-openai-b`.
    let resBefore := (← getJson v2App jwt s!"/api/model-routing/chains/{customChainId}/resolve" now).asArr?.getD #[]
    let idsBefore := resBefore.filterMap (·.fieldStr? "account_id")
    if idsBefore != #[acctA, acctB] then
      failures := failures.push s!"v2: initial resolve expected [{acctA}, {acctB}], got {idsBefore}"
    if resBefore[0]?.bind (·.fieldStr? "auth_kind") != some "api_key" then
      failures := failures.push s!"v2: API-key resolve auth_kind expected api_key, got {resBefore[0]?.map renderCompact}"

    -- Reorder `v2-openai-b` ahead of `v2-openai-a`: must persist on GET and refresh routing chains.
    let (reordSt, reordBody) ← postJson v2App jwt "/api/ai/providers/reorder"
      (renderCompact (.obj #[("ids", .arr #[.str acctB, .str acctA])])) now
    if reordSt != 200 then
      failures := failures.push s!"v2: reorder expected 200, got {reordSt}"
    let prioOf (rows : Array JVal) (id : String) : Option Nat :=
      (rows.find? (·.fieldStr? "id" == some id)).bind (·.fieldNat? "priority")
    let listedAfter := (← getJson v2App jwt "/api/ai/providers" now).asArr?.getD #[]
    if prioOf (reordBody.asArr?.getD #[]) acctB != some 0 ||
       prioOf (reordBody.asArr?.getD #[]) acctA != some 1 ||
       prioOf listedAfter acctB != some 0 ||
       prioOf listedAfter acctA != some 1 then
      failures := failures.push s!"v2: reorder priority did not persist across reload: b={prioOf listedAfter acctB} a={prioOf listedAfter acctA}"
    let resAfter := (← getJson v2App jwt s!"/api/model-routing/chains/{customChainId}/resolve" now).asArr?.getD #[]
    let idsAfter := resAfter.filterMap (·.fieldStr? "account_id")
    if idsAfter != #[acctB, acctA] then
      failures := failures.push s!"v2: resolve after reorder expected [{acctB}, {acctA}], got {idsAfter}"

    -- Live proxy request on `v2-custom-chain`: tries rank-1 (`acctB`) first, fails over to rank-2 (`acctA`).
    let postProxy := fun (bearer model : String) => do
      let body := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
      let raw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bearer}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError "v2 proxy request parse failed")
      let .ok resp ← dispatchCoreRequest v2App req now | throw (IO.userError "v2 proxy unexpected upgrade")
      return resp
    tried.set #[]
    let foResp ← postProxy jwt customChainId
    let selHdr := ((foResp.extraHdrs.find? (fun h => h.1.toLower == "x-orb-selected-account")).map (·.2)).getD ""
    if foResp.status != 200 || selHdr != acctA || (← tried.get) != #[acctB, acctA] then
      failures := failures.push s!"v2: multi-account failover expected [b,a]->200(a), got status={foResp.status} sel={selHdr} tried={← tried.get}"

    -- While `acctB` is parked, the next request skips `acctB` and tries `acctA`; if `acctA` also
    -- rate-limits, the third request short-circuits with all-cooled 429 without hitting upstream.
    failAll.set true
    tried.set #[]
    let parkAResp ← postProxy jwt customChainId
    if parkAResp.status != 429 || (← tried.get) != #[acctA] then
      failures := failures.push s!"v2: second request must skip cooled {acctB} and try only {acctA}, got status={parkAResp.status} tried={← tried.get}"
    tried.set #[]
    let cdResp ← postProxy jwt customChainId
    let cdBody := String.fromUTF8! cdResp.body
    if cdResp.status != 429 || !(← tried.get).isEmpty || !((cdBody.splitOn "currently in cooldown").length > 1) then
      failures := failures.push s!"v2: all-cooled chain must short-circuit with 429 cooldown without upstream call, got status={cdResp.status} tried={← tried.get} body={cdBody}"
    failAll.set false

    -- Clear cooldowns on both accounts, then verify per-user preference skips `acctB` and routes to `acctA`.
    let (clrB, _) ← postJson v2App jwt s!"/api/model-routing/health/{acctB}/clear" "" now
    let (clrA, _) ← postJson v2App jwt s!"/api/model-routing/health/{acctA}/clear" "" now
    if clrB != 204 || clrA != 204 then
      failures := failures.push s!"v2: clear {acctB}/{acctA} expected 204/204, got {clrB}/{clrA}"
    failPrimary.set false
    let (prefSt1, _) ← putJson v2App memberJwt s!"/api/ai/providers/{acctB}/preference" "{\"enabled\":false}" now
    if prefSt1 != 200 then
      failures := failures.push s!"v2: member preference disable {acctB} expected 200, got {prefSt1}"
    tried.set #[]
    let prefResp ← postProxy memberJwt customChainId
    if prefResp.status != 200 || (← tried.get) != #[acctA] then
      failures := failures.push s!"v2: member skipping primary must route to secondary {acctA}, got status={prefResp.status} tried={← tried.get}"
    -- Skipping BOTH accounts must return 403 `no_user_enabled_providers`.
    let (prefSt2, _) ← putJson v2App memberJwt s!"/api/ai/providers/{acctA}/preference" "{\"enabled\":false}" now
    if prefSt2 != 200 then
      failures := failures.push s!"v2: member preference disable {acctA} expected 200, got {prefSt2}"
    let allSkippedResp ← postProxy memberJwt customChainId
    if allSkippedResp.status != 403 then
      failures := failures.push s!"v2: member skipping all accounts expected 403, got {allSkippedResp.status}"
    discard <| putJson v2App memberJwt s!"/api/ai/providers/{acctB}/preference" "{\"enabled\":true}" now
    discard <| putJson v2App memberJwt s!"/api/ai/providers/{acctA}/preference" "{\"enabled\":true}" now

    -- Custom chain probe (`POST /api/model-routing/chains/v2-custom-chain/test`) must probe exact ID.
    let (probeFd, probePort) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 4)
    let probeStop ← IO.mkRef false
    let probedModel ← IO.mkRef ""
    let probeSrv ← IO.asTask (prio := .dedicated) do
      while !(← probeStop.get) do
        match ← LeanSys.Posix.tcpAcceptPoll probeFd 50 with
        | .error _ => pure ()
        | .ok client =>
          let raw ← LeanSys.Posix.readStreamChunk client 16384
          let response ← match parseRequest raw none with
            | .error _ => pure (400, "{}")
            | .ok req => do
              let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD .null
              probedModel.set ((jv.fieldStr? "model").getD "")
              match ← dispatchCoreRequest v2App req now with
              | .error _ => pure (500, "{}")
              | .ok resp => pure (resp.status, String.fromUTF8! resp.body)
          let (code, body) := response
          discard <| LeanSys.Posix.writeAll client
            s!"HTTP/1.1 {code} OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
          discard <| LeanSys.Posix.closeFd client
    try
      let probeApp := { v2App with cfg := { v2App.cfg with port := probePort } }
      let (testCode, testDoc) ← postJson probeApp jwt s!"/api/model-routing/chains/{customChainId}/test" "{}" now
      if testCode != 200 || testDoc.fieldBool? "ok" != some true || (← probedModel.get) != customChainId then
        failures := failures.push s!"v2: custom chain /test expected exact model={customChainId} ok=true, got code={testCode} model={← probedModel.get} doc={renderCompact testDoc}"
    finally
      probeStop.set true
      discard <| IO.wait probeSrv
      discard <| LeanSys.Posix.closeFd probeFd

    -- Antigravity per-model pool cooldowns + URL-encoded `cliproxyapi%3A...` clear across BOTH cooldown stores.
    let .ok origArr := (OrbBin.Json.parse origProvidersRaw).map (fun j => j.asArr?.getD #[])
      | throw (IO.userError "v2 orig providers parse failed")
    let agLegacy := JVal.obj #[
      ("id", .str agId), ("provider_type", .str "antigravity"), ("name", .str "V2 Antigravity"),
      ("enabled", .bool true), ("cli_proxy_auth_file", .str agEnabledDisabledFile)
    ]
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" (renderCompact (.arr (origArr.push agLegacy)))
    match ← upsertAIProvider store {
      id := agId, providerType := "antigravity", name := "V2 Antigravity", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := "1700001000"
    } with
    | .error e => throw (IO.userError s!"v2 seed ag provider failed: {e}")
    | .ok () => pure ()
    IO.FS.writeFile agEnabledDisabledPath
      "{\"type\":\"antigravity\",\"email\":\"v2-ag-disabled@fixture.invalid\",\"disabled\":true}"
    -- Deduplication: enabled DB row referencing disabled on-disk sidecar file via `cli_proxy_auth_file` must not duplicate.
    let listedDedup := (← getJson v2App jwt "/api/ai/providers" now).asArr?.getD #[]
    let agDupMatches := listedDedup.filter (fun v =>
      v.fieldStr? "id" == some agId ||
      v.fieldStr? "account_email" == some "v2-ag-disabled@fixture.invalid")
    if agDupMatches.size != 1 || agDupMatches[0]!.fieldStr? "id" != some agId then
      failures := failures.push s!"v2: enabled DB row referencing disabled sidecar file must not duplicate, got {renderCompact (.arr agDupMatches)}"

    let wallNow ← nowEpoch
    let agPoolKey := OrbCore.ProxyModelRouting.antigravityPoolAccount "gemini-4-neon"
    let encodedKey := "cliproxyapi:openai:abcd1234"
    let keepKey := "v2-unrelated-keep"
    cooldownsRef.set #[
      { accountId := agPoolKey, untilEpoch := wallNow + 1800, reason := .usageLimit },
      { accountId := encodedKey, untilEpoch := wallNow + 1200, reason := .rateLimit },
      { accountId := keepKey, untilEpoch := wallNow + 900, reason := .serverError }
    ]
    tracker.health.atomically do
      modify fun s => { s with accounts := #[
        { accountId := agPoolKey, slotId := accountSlotId agPoolKey, parkedQuota := true,
          cooldown? := some { accountId := agPoolKey, untilEpoch := wallNow + 1500, reason := .usageLimit } },
        { accountId := encodedKey, slotId := accountSlotId encodedKey, parkedQuota := true,
          cooldown? := some { accountId := encodedKey, untilEpoch := wallNow + 1000, reason := .rateLimit } },
        { accountId := keepKey, slotId := accountSlotId keepKey,
          cooldown? := some { accountId := keepKey, untilEpoch := wallNow + 900, reason := .serverError } }
      ] }
    let healthRows := (← getJson v2App jwt "/api/model-routing/health" now).asArr?.getD #[]
    let agHealth := (healthRows.find? (·.fieldStr? "account_id" == some agId)).getD .null
    if (agHealth.fieldUInt64? "cooldown_secs_remaining").getD 0 < 1700 ||
       agHealth.fieldStr? "parked_reason" != some "usage_limit" ||
       agHealth.fieldStr? "last_failure_reason" != some "usage_limit" then
      failures := failures.push s!"v2: antigravity health must surface per-model pool cooldown and last_failure_reason, got {renderCompact agHealth}"
    let (clrAg, _) ← postJson v2App jwt s!"/api/model-routing/health/{agId}/clear" "" now
    if clrAg != 204 then
      failures := failures.push s!"v2: antigravity clear expected 204, got {clrAg}"
    if (← cooldownsRef.get).any (·.accountId == agPoolKey) ||
       (← lookupAccountHealthRecord tracker agPoolKey).cooldown?.isSome then
      failures := failures.push "v2: antigravity clear must remove per-model pool cooldown from both stores"
    let (clrEnc, _) ← postJson v2App jwt "/api/model-routing/health/cliproxyapi%3Aopenai%3Aabcd1234/clear" "" now
    if clrEnc != 204 then
      failures := failures.push s!"v2: percent-encoded clear expected 204, got {clrEnc}"
    if (← cooldownsRef.get).any (·.accountId == encodedKey) ||
       (← lookupAccountHealthRecord tracker encodedKey).cooldown?.isSome then
      failures := failures.push "v2: percent-encoded clear must remove cooldown from both stores"
    if !(← cooldownsRef.get).any (·.accountId == keepKey) ||
       (← lookupAccountHealthRecord tracker keepKey).cooldown?.isNone then
      failures := failures.push "v2: clearing targeted accounts must preserve unrelated cooldowns in both stores"

    -- 6) Default chain selection (`is_default`) governs requests omitting `model`,
    --    `POST`/`PUT` reject new reserved `builtin/` IDs, and custom `is_default` chains
    --    still qualify for `isMissionOwnedChain` `remote_quota` turn-stop on model-less missions.
    let (builtinPostSt, _) ← postJson v2App jwt "/api/model-routing/chains"
      "{\"id\":\"builtin/spoof\",\"name\":\"Spoof\",\"entries\":[{\"provider_id\":\"xai\",\"model_id\":\"grok-4\"}]}" now
    if builtinPostSt != 400 then
      failures := failures.push s!"v2: POST builtin/ chain expected 400, got {builtinPostSt}"
    let (builtinPutSt, _) ← putJson v2App jwt "/api/model-routing/chains/builtin%2Fspoof"
      "{\"name\":\"Spoof\",\"entries\":[{\"provider_id\":\"xai\",\"model_id\":\"grok-4\"}]}" now
    if builtinPutSt != 400 then
      failures := failures.push s!"v2: PUT new builtin/ chain expected 400, got {builtinPutSt}"
    let (setDefSt, setDefDoc) ← putJson v2App jwt s!"/api/model-routing/chains/{customChainId}" "{\"is_default\":true}" now
    if setDefSt != 200 || setDefDoc.fieldBool? "is_default" != some true then
      failures := failures.push s!"v2: set custom chain default expected 200 is_default=true, got {setDefSt} {renderCompact setDefDoc}"
    tried.set #[]
    let noModelBody := "{\"messages\":[]}"
    let noModelRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {noModelBody.utf8ByteSize}\r\n\r\n{noModelBody}"
    let .ok noModelReq := parseRequest noModelRaw.toUTF8 none | throw (IO.userError "v2 no-model request parse failed")
    let .ok noModelResp ← dispatchCoreRequest v2App noModelReq now | throw (IO.userError "v2 no-model unexpected upgrade")
    if noModelResp.status != 200 || (← tried.get) != #[acctB] then
      failures := failures.push s!"v2: request omitting model must route to custom default chain ({acctB}), got status={noModelResp.status} tried={← tried.get}"
    -- Verify `rewriteTargetModelBody` injects `"model"` when caller omits `"model"` (both direct and narrowed OAuth prefix).
    let rewrittenDirect := String.fromUTF8! (rewriteTargetModelBody
      { accountId := acctB, provider := "xai", baseUrl := "https://api.x.ai/v1", apiKey := "k", modelId := "grok-4" }
      "/v1/chat/completions" noModelBody.toUTF8)
    let rewrittenOAuth := String.fromUTF8! (rewriteTargetModelBody
      { accountId := "oa-2", provider := "openai", baseUrl := "http://127.0.0.1:8317/v1", apiKey := "k", modelId := "orb-oa-2/gpt-6.1-sol" }
      "/v1/chat/completions" noModelBody.toUTF8)
    if (rewrittenDirect.splitOn "\"model\":\"grok-4\"").length <= 1 ||
       (rewrittenOAuth.splitOn "\"model\":\"orb-oa-2/gpt-6.1-sol\"").length <= 1 then
      failures := failures.push s!"v2: rewriteTargetModelBody must inject model on model-less body: direct={rewrittenDirect} oauth={rewrittenOAuth}"
    -- Verify `isMissionOwnedChain` stops BOTH a model-less `claudecode` mission on custom `is_default`
    -- AND a model-less `opencode` mission hitting `"builtin/smart"` while custom chain is `is_default`.
    let defMid := "m-v2-custom-default-stop"
    let defOwnerUid := match ← execParamQuery store.missionsDb "SELECT id FROM users WHERE role='admin' LIMIT 1;" #[] with
      | .ok rs => (rs[1]?.bind (·[0]?)).getD app.bootstrapAdminId
      | .error _ => app.bootstrapAdminId
    let nowIsoDef := formatEpochIso8601Utc now
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO missions(id,title,status,backend,model_override,workspace_id,owner_user_id,created_at,updated_at) " ++
       "VALUES(?1,'V2 Default Stop','active','claudecode','','ws-v2',?2,?3,?3);")
      #[defMid, defOwnerUid, nowIsoDef]
    discard <| execParamQuery store.missionsDb
      "INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id,terminal_reason,updated_at) VALUES(?1,?2,1,'running','v2-test','',?3);"
      #[s!"run-{defMid}", defMid, nowIsoDef]
    let .ok defTok ← mintMissionProxyToken store defMid defOwnerUid (now + 3600)
      | throw (IO.userError "v2 custom-default mintMissionProxyToken failed")
    cooldownsRef.set #[
      { accountId := acctB, untilEpoch := now + 600, reason := .usageLimit },
      { accountId := acctA, untilEpoch := now + 600, reason := .usageLimit }
    ]
    let defProxyRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {defTok}\r\nContent-Length: {noModelBody.utf8ByteSize}\r\n\r\n{noModelBody}"
    let .ok defProxyReq := parseRequest defProxyRaw.toUTF8 none | throw (IO.userError "v2 custom-default stop parse failed")
    let .ok defProxyResp ← dispatchCoreRequest v2App defProxyReq now | throw (IO.userError "v2 custom-default stop unexpected upgrade")
    let defMissionStatus := match ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[defMid] with
      | .ok rs => (rs[1]?.bind (·[0]?)).getD ""
      | .error _ => ""
    let defTermReason := match ← execParamQuery store.missionsDb "SELECT terminal_reason FROM mission_runs WHERE mission_id=?1;" #[defMid] with
      | .ok rs => (rs[1]?.bind (·[0]?)).getD ""
      | .error _ => ""
    -- Model-less `opencode` mission hitting `builtin/smart` while `customChainId` is `is_default`:
    let ocMid := "m-v2-opencode-smart-stop"
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO missions(id,title,status,backend,model_override,workspace_id,owner_user_id,created_at,updated_at) " ++
       "VALUES(?1,'V2 OpenCode Stop','active','opencode','','ws-v2',?2,?3,?3);")
      #[ocMid, defOwnerUid, nowIsoDef]
    discard <| execParamQuery store.missionsDb
      "INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id,terminal_reason,updated_at) VALUES(?1,?2,1,'running','v2-test','',?3);"
      #[s!"run-{ocMid}", ocMid, nowIsoDef]
    let .ok ocTok ← mintMissionProxyToken store ocMid defOwnerUid (now + 3600)
      | throw (IO.userError "v2 opencode mintMissionProxyToken failed")
    let ocSmartChain : RoutingChain := {
      id := "builtin/smart", name := "Smart", isDefault := false,
      targets := #[
        { accountId := acctB, provider := "xai", baseUrl := "https://api.x.ai/v1", apiKey := "k", modelId := "grok-4" }
      ]
    }
    let savedChainsOc ← v2App.chainsRef.get
    v2App.chainsRef.set (savedChainsOc.filter (·.id != "builtin/smart") |>.push ocSmartChain)
    let ocBody := "{\"model\":\"builtin/smart\",\"messages\":[]}"
    let ocRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {ocTok}\r\nContent-Length: {ocBody.utf8ByteSize}\r\n\r\n{ocBody}"
    let .ok ocReq := parseRequest ocRaw.toUTF8 none | throw (IO.userError "v2 opencode stop parse failed")
    let .ok ocResp ← dispatchCoreRequest v2App ocReq now | throw (IO.userError "v2 opencode stop unexpected upgrade")
    v2App.chainsRef.set savedChainsOc
    let ocMissionStatus := match ← execParamQuery store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[ocMid] with
      | .ok rs => (rs[1]?.bind (·[0]?)).getD ""
      | .error _ => ""
    let ocTermReason := match ← execParamQuery store.missionsDb "SELECT terminal_reason FROM mission_runs WHERE mission_id=?1;" #[ocMid] with
      | .ok rs => (rs[1]?.bind (·[0]?)).getD ""
      | .error _ => ""
    cooldownsRef.set #[]
    if defProxyResp.status != 429 || defMissionStatus != "interrupted" || defTermReason != "remote_quota" then
      failures := failures.push s!"v2: custom is_default chain must stop model-less mission with remote_quota, got http={defProxyResp.status} status={defMissionStatus} reason={defTermReason}"
    if ocResp.status != 429 || ocMissionStatus != "interrupted" || ocTermReason != "remote_quota" then
      failures := failures.push s!"v2: model-less opencode mission hitting builtin/smart while custom chain is default must stop with remote_quota, got http={ocResp.status} status={ocMissionStatus} reason={ocTermReason}"

    -- 7) Multiple accounts added AFTER reorder must preserve insertion `sort_order` after reordered
    --    peers even when their IDs sort in reverse ASCII order, and unranked sidecar files must not
    --    jump ahead of ranked DB rows.
    let acctLateZ := "v2-xai-late-z"
    let acctLateA := "v2-xai-late-a"
    for (aid, aname) in #[(acctLateZ, "xAI Late Z"), (acctLateA, "xAI Late A")] do
      match ← upsertAIProvider store {
        id := aid, providerType := "xai", name := aname, enabled := true,
        apiKey := "sk-v2-late", updatedAt := "1700001001"
      } with
      | .error e => throw (IO.userError s!"v2 seed latecomer {aid} failed: {e}")
      | .ok () => pure ()
    let resLate := (← getJson v2App jwt s!"/api/model-routing/chains/{customChainId}/resolve" now).asArr?.getD #[]
    let idsLate := resLate.filterMap (·.fieldStr? "account_id")
    if idsLate != #[acctB, acctA, acctLateZ, acctLateA] then
      failures := failures.push s!"v2: latecomers after reorder must preserve chronological sort_order [{acctB}, {acctA}, {acctLateZ}, {acctLateA}], got {idsLate}"
    discard <| deleteAIProvider store acctLateZ
    discard <| deleteAIProvider store acctLateA

    -- 8) Per-user `user_provider_prefs` must narrow pooled `cliproxyapi:*` OAuth targets strictly
    --    to enabled accounts via `modelPrefix` (never leaking a disabled OAuth account), drop
    --    partially-disabled unprefixed pools, and never conflate a legacy `id == "xai"` account
    --    with a sibling `"prov-xai-2"` account sharing `provider == "xai"`.
    let oaCred1 : SidecarCredential := ⟨"openai", "oa1.json", "orb-oa-1"⟩
    let oaCred2 : SidecarCredential := ⟨"openai", "oa2.json", "orb-oa-2"⟩
    let oaTarget1 : ProviderTarget := {
      accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:8317/v1",
      apiKey := "cli-key", modelId := "gpt-6.1-sol", sourceAccountIds := #["oa-1"],
      sourceCredentials := #[("oa-1", oaCred1)]
    }
    let oaTarget2 : ProviderTarget := {
      accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:8317/v1",
      apiKey := "cli-key", modelId := "gpt-6.1-sol", sourceAccountIds := #["oa-1", "oa-2"],
      sourceCredentials := #[("oa-1", oaCred1), ("oa-2", oaCred2)]
    }
    let oaTargetUnprefixed : ProviderTarget := {
      accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:8317/v1",
      apiKey := "cli-key", modelId := "gpt-6.1-sol", sourceAccountIds := #["oa-1", "oa-2"],
      sourceCredentials := #[("oa-1", ⟨"openai", "oa1.json", ""⟩), ("oa-2", ⟨"openai", "oa2.json", ""⟩)]
    }
    let filteredSingle := filterChainTargetsForUserPrefs
      { id := "oa-single", name := "OA Single", targets := #[oaTarget1] } #[("oa-1", false)]
    let filteredOneOfTwo := filterChainTargetsForUserPrefs
      { id := "oa-pair", name := "OA Pair", targets := #[oaTarget2] } #[("oa-1", false)]
    let filteredBothOfTwo := filterChainTargetsForUserPrefs
      { id := "oa-pair", name := "OA Pair", targets := #[oaTarget2] } #[("oa-1", false), ("oa-2", false)]
    let filteredUnprefixed := filterChainTargetsForUserPrefs
      { id := "oa-unpref", name := "OA Unpref", targets := #[oaTargetUnprefixed] } #[("oa-1", false)]
    let narrowedOk := match filteredOneOfTwo.targets[0]? with
      | some t => t.accountId == "oa-2" && t.modelId == "orb-oa-2/gpt-6.1-sol" &&
          t.sidecarCredential? == some oaCred2 && t.sourceAccountIds == #["oa-2"]
      | none => false
    if !filteredSingle.targets.isEmpty || filteredOneOfTwo.targets.size != 1 || !narrowedOk ||
       !filteredBothOfTwo.targets.isEmpty || !filteredUnprefixed.targets.isEmpty then
      failures := failures.push s!"v2: pooled OAuth user_provider_prefs narrowing failed: single={filteredSingle.targets.size} oneOfTwo={filteredOneOfTwo.targets.size} narrowedOk={narrowedOk} both={filteredBothOfTwo.targets.size} unpref={filteredUnprefixed.targets.size}"
    let directSlugChain : RoutingChain := {
      id := "xai-direct-pair", name := "xAI Direct Pair",
      targets := #[
        { accountId := "xai", provider := "xai", baseUrl := "https://api.x.ai/v1", apiKey := "k1", modelId := "grok-4", sourceAccountIds := #["xai"] },
        { accountId := "prov-xai-2", provider := "xai", baseUrl := "https://api.x.ai/v1", apiKey := "k2", modelId := "grok-4", sourceAccountIds := #["prov-xai-2"] }
      ]
    }
    let filteredDirectSlug := filterChainTargetsForUserPrefs directSlugChain #[("xai", false)]
    if filteredDirectSlug.targets.map (·.accountId) != #["prov-xai-2"] then
      failures := failures.push s!"v2: skipping legacy account id 'xai' must not disable sibling 'prov-xai-2', got {filteredDirectSlug.targets.map (·.accountId)}"

    -- 8b) Subscription cyber access (`docs/specs/subscription-cyber-access.md`): an ordinary
    --     request tries accounts without Daybreak/CVP first and keeps the special one as the last
    --     resort of the same model; a request that needs the access gets only a recorded account;
    --     with nothing recorded the chain is untouched.
    let oaCred3 : SidecarCredential := ⟨"openai", "oa3.json", "orb-oa-3"⟩
    let oaTarget3 : ProviderTarget := {
      accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:8317/v1",
      apiKey := "cli-key", modelId := "gpt-6.1-sol", sourceAccountIds := #["oa-1", "oa-2", "oa-3"],
      sourceCredentials := #[("oa-1", oaCred1), ("oa-2", oaCred2), ("oa-3", oaCred3)]
    }
    let otherModelTarget : ProviderTarget := {
      accountId := "or-1", provider := "openrouter", baseUrl := "https://openrouter.ai/api/v1",
      apiKey := "or-key", modelId := "openai/gpt-6.1-sol", sourceAccountIds := #["or-1"]
    }
    let apiKeyTarget : ProviderTarget := {
      accountId := "oa-key", provider := "openai", baseUrl := "https://api.openai.com/v1",
      apiKey := "sk-fixture", modelId := "gpt-6.1-sol", sourceAccountIds := #["oa-key"]
    }
    let oaTrio : RoutingChain := { id := "oa-trio", name := "OA Trio", targets := #[oaTarget3, otherModelTarget] }
    let oaUnprefixedChain : RoutingChain := { id := "oa-unpref", name := "OA Unpref", targets := #[oaTargetUnprefixed] }
    let oaWithKey : RoutingChain := { id := "oa-key", name := "OA Key", targets := #[apiKeyTarget, oaTarget2] }
    let daybreakOnFirst : Array (String × String) := #[("oa-1", "daybreak")]
    let ids (c : RoutingChain) : Array String := c.targets.map (·.accountId)
    let ordinaryTrio := applyCyberAccountPolicy oaTrio daybreakOnFirst none
    let cyberTrio := applyCyberAccountPolicy oaTrio daybreakOnFirst (some "daybreak")
    let cyberOk :=
      -- Ordinary request: ordinary accounts in order, the Daybreak account last for this model,
      -- and the other-model fallback still after it. Quota failover walks this same order.
      ids ordinaryTrio == #["oa-2", "oa-3", "oa-1", "or-1"] &&
      (ordinaryTrio.targets.map (·.modelId)) ==
        #["orb-oa-2/gpt-6.1-sol", "orb-oa-3/gpt-6.1-sol", "orb-oa-1/gpt-6.1-sol", "openai/gpt-6.1-sol"] &&
      -- Request that needs Daybreak: only the recorded account, pinned; the API-key fallback stays.
      ids cyberTrio == #["oa-1", "or-1"] &&
      (cyberTrio.targets[0]?.bind (·.sidecarCredential?)) == some oaCred1 &&
      -- Nothing recorded: an ordinary request is unchanged.
      applyCyberAccountPolicy oaTrio #[] none == oaTrio &&
      applyCyberAccountPolicy oaTrio #[("claude-1", "cvp")] none == oaTrio &&
      -- Nothing recorded with the needed access: no subscription account is guessed (the caller
      -- answers `403 no_cyber_access_account`); the API-key target of another provider stays.
      ids (applyCyberAccountPolicy oaTrio #[] (some "daybreak")) == #["or-1"] &&
      ids (applyCyberAccountPolicy oaTrio #[("claude-1", "cvp")] (some "daybreak")) == #["or-1"] &&
      (applyCyberAccountPolicy { oaTrio with targets := #[oaTarget3] } #[] (some "daybreak")).targets.isEmpty &&
      -- Reserved for marked requests: an ordinary request never reaches the reserved account,
      -- even as the last resort; a request that needs the access still gets it.
      ids (applyCyberAccountPolicy oaTrio daybreakOnFirst none #["oa-1"]) == #["oa-2", "oa-3", "or-1"] &&
      ids (applyCyberAccountPolicy oaTrio daybreakOnFirst (some "daybreak") #["oa-1"]) == #["oa-1", "or-1"] &&
      -- A reserve on an unmarked account means nothing.
      applyCyberAccountPolicy oaTrio #[] none #["oa-1"] == oaTrio &&
      -- Every account reserved: nothing is left for an ordinary request (the caller answers 403).
      (applyCyberAccountPolicy { oaTrio with targets := #[oaTarget3] }
        #[("oa-1", "daybreak"), ("oa-2", "daybreak"), ("oa-3", "daybreak")] none #["oa-1", "oa-2", "oa-3"]).targets.isEmpty &&
      -- A pool that cannot be split while one login is reserved is dropped, never sent whole.
      (applyCyberAccountPolicy oaUnprefixedChain daybreakOnFirst none #["oa-1"]).targets.isEmpty &&
      -- Every account is special: an ordinary request falls back to them rather than failing.
      ids (applyCyberAccountPolicy oaTrio #[("oa-1", "daybreak"), ("oa-2", "daybreak"), ("oa-3", "daybreak")] none)
        == #["cliproxyapi:openai", "or-1"] &&
      -- The recorded account is not in this chain: the request gets no subscription account.
      (applyCyberAccountPolicy { oaTrio with targets := #[oaTarget3] } #[("oa-9", "daybreak")] (some "daybreak")).targets.isEmpty &&
      -- A pool whose accounts cannot be addressed alone: ordinary stays pooled, a need is refused.
      applyCyberAccountPolicy oaUnprefixedChain daybreakOnFirst none == oaUnprefixedChain &&
      (applyCyberAccountPolicy oaUnprefixedChain daybreakOnFirst (some "daybreak")).targets.isEmpty &&
      -- API-key targets are outside the rule in both directions.
      ids (applyCyberAccountPolicy oaWithKey daybreakOnFirst (some "daybreak")) == #["oa-key", "oa-1"] &&
      ids (applyCyberAccountPolicy oaWithKey daybreakOnFirst none) == #["oa-key", "oa-2", "oa-1"] &&
      -- What counts as asking for the access.
      OrbCore.Cyber.requiredAccountAccess? "gpt-6.1-sol" none == none &&
      OrbCore.Cyber.requiredAccountAccess? "gpt-6.1-sol" (some "standard") == none &&
      OrbCore.Cyber.requiredAccountAccess? "gpt-6.1-sol" (some "daybreak_blue") == some "daybreak" &&
      OrbCore.Cyber.requiredAccountAccess? "openai/gpt-5.6-cyber" none == some "daybreak" &&
      OrbCore.Cyber.requiredAccountAccess? "claude-mythos-5-2" none == some "cvp" &&
      OrbCore.Cyber.requiredAccountAccess? "claude-opus-5-5" none == none &&
      OrbCore.Cyber.providerAccountAccess? "openai" == some "daybreak" &&
      OrbCore.Cyber.providerAccountAccess? "anthropic" == some "cvp" &&
      OrbCore.Cyber.providerAccountAccess? "antigravity" == none
    if !cyberOk then
      failures := failures.push s!"v2: subscription cyber access policy failed: ordinary={ids ordinaryTrio} cyber={ids cyberTrio}"

    -- 9) `planChainState` must never resurrect a `disabledByProvider` account when `proxyCooldownsRef`
    --    has another active cooldown, and stale `.rateLimit` in `proxyCooldownsRef` must not shadow
    --    an authoritative `.usageLimit` in `healthTracker?`.
    let bannedId := "v2-banned-acct"
    let usageId := "v2-usage-acct"
    let guardTracker ← newProviderHealthTracker 1 2
    guardTracker.health.atomically do
      modify fun s => { s with accounts := #[
        { accountId := bannedId, slotId := accountSlotId bannedId, disabledByProvider := true, disabledMessage := "TOS_VIOLATION" },
        { accountId := usageId, slotId := accountSlotId usageId, parkedQuota := true,
          cooldown? := some { accountId := usageId, untilEpoch := now + 1800, reason := .usageLimit } }
      ] }
    cooldownsRef.set #[
      { accountId := usageId, untilEpoch := now + 30, reason := .rateLimit },
      { accountId := bannedId, untilEpoch := now + 30, reason := .rateLimit }
    ]
    let guardChain : RoutingChain := {
      id := "v2-guard-chain", name := "Guard",
      targets := #[
        { accountId := bannedId, provider := "antigravity", baseUrl := "http://127.0.0.1:1", apiKey := "k", modelId := "m" },
        { accountId := usageId, provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k", modelId := "m" }
      ]
    }
    let guardApp := { v2App with healthTracker? := some guardTracker }
    let savedChains ← guardApp.chainsRef.get
    guardApp.chainsRef.set #[guardChain]
    tried.set #[]
    let gBody := renderCompact (.obj #[("model", .str "v2-guard-chain"), ("messages", .arr #[])])
    let gRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {gBody.utf8ByteSize}\r\n\r\n{gBody}"
    let .ok gReq := parseRequest gRaw.toUTF8 none | throw (IO.userError "v2 guard request parse failed")
    let .ok gResp ← dispatchCoreRequest guardApp gReq now | throw (IO.userError "v2 guard unexpected upgrade")
    guardApp.chainsRef.set savedChains
    if gResp.status != 429 || !(← tried.get).isEmpty || ((String.fromUTF8! gResp.body).splitOn "usage limit").length <= 1 then
      failures := failures.push s!"v2: disabledByProvider + shadowed usageLimit must short-circuit with usage-limit 429 without resurrecting banned account, got status={gResp.status} tried={← tried.get} body={String.fromUTF8! gResp.body}"
    -- Pre-dispatch cooldown outcome for `v2-guard-chain` must attribute `provider="openai"` (matching `usageId`), NOT `targets[0]` (`antigravity`).
    let guardOutProv := match ← execParamQuery store.missionsDb
        "SELECT provider, account_id, status FROM proxy_outcomes WHERE chain_id='v2-guard-chain' ORDER BY id DESC LIMIT 1;" #[] with
      | .ok rs => ((rs[1]?.bind (·[0]?)).getD "", (rs[1]?.bind (·[1]?)).getD "", (rs[1]?.bind (·[2]?)).getD "")
      | .error _ => ("", "", "")
    if guardOutProv != ("openai", usageId, "rate_limited_or_quota") then
      failures := failures.push s!"v2: pre-dispatch cooldown outcome must attribute cooling target (openai/{usageId}/rate_limited_or_quota), got {repr guardOutProv}"

    -- 10) `GET /api/resources/overview` must reflect real Core `proxy_outcomes` 503 `model_cooldown`
    --     and pre-dispatch cooldown `429` counts recorded via real `dispatchCoreRequest` calls,
    --     ignore disabled (`enabled=false`) accounts so they never poison active pools, isolate
    --     distinct `custom:*` pools, and redact instance-wide inference telemetry for member callers.
    let resNow ← nowEpoch
    let resNowIso := formatEpochIso8601Utc resNow
    let (liveAdminId, liveAdminEpoch) := match ← execParamQuery store.missionsDb "SELECT id, session_epoch FROM users WHERE role='admin' LIMIT 1;" #[] with
      | .ok rs => ((rs[1]?.bind (·[0]?)).getD defOwnerUid, ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 1)
      | .error _ => (defOwnerUid, 1)
    let (liveMemberId, liveMemberEpoch) := match ← execParamQuery store.missionsDb "SELECT id, session_epoch FROM users WHERE role='member' LIMIT 1;" #[] with
      | .ok rs => ((rs[1]?.bind (·[0]?)).getD "member", ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 1)
      | .error _ => ("member", 1)
    let liveJwt := mintSessionTokenV2 v2App.cfg.jwtSecret liveAdminId "admin" liveAdminEpoch.toUInt64 (resNow + 3600)
    let liveMemberJwt := mintSessionTokenV2 v2App.cfg.jwtSecret liveMemberId "member" liveMemberEpoch.toUInt64 (resNow + 3600)
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cost_cents,provider,account_id,mission_id) " ++
       "VALUES(?1,'grok-4',5000,1000,12,'xai',?2,?3);")
      #[resNowIso, acctB, defMid]
    let mc503Tracker ← newProviderHealthTracker 1 2
    let mc503App : CoreAppState := {
      v2App with
      healthTracker? := some mc503Tracker
      proxyMockTransport? := some fun _ => pure (.ok {
        status := 503
        headers := #[("Content-Type", "application/json")]
        body := "{\"error\":{\"type\":\"model_cooldown\",\"message\":\"model cooling down\",\"resets_in_seconds\":300}}".toUTF8
      })
    }
    -- Real 1st request: hits upstream 503 model_cooldown on both accounts -> records `model_cooldown` + parks both.
    let ovReqBody := renderCompact (.obj #[("model", .str customChainId), ("messages", .arr #[])])
    let ovReqRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {liveJwt}\r\nContent-Length: {ovReqBody.utf8ByteSize}\r\n\r\n{ovReqBody}"
    let .ok ovReq1 := parseRequest ovReqRaw.toUTF8 none | throw (IO.userError "v2 overview req1 parse failed")
    let .ok ovResp1 ← dispatchCoreRequest mc503App ovReq1 resNow | throw (IO.userError "v2 overview req1 upgrade")
    -- Real 2nd request: hits pre-dispatch cooldown short-circuit (429 usageLimit) -> also recorded in `proxy_outcomes`.
    let .ok ovResp2 ← dispatchCoreRequest mc503App ovReq1 resNow | throw (IO.userError "v2 overview req2 upgrade")
    let ovAdmin ← getJson mc503App liveJwt "/api/resources/overview?range=6h" resNow
    let ovInf := ovAdmin.fieldOrNull "inference"
    let ov429 := (ovInf.fieldNat? "throttled_429_count").getD 0
    let xaiPool? := ((ovInf.fieldArr? "pools").getD #[]).find? (·.fieldStr? "id" == some "xai")
    let xaiPoolHealth := (xaiPool?.bind (·.fieldStr? "health")).getD ""
    let xaiPoolReset := (xaiPool?.bind (·.fieldStr? "reset_at")).getD ""
    let xaiLink? := ((ovAdmin.fieldArr? "links").getD #[]).find? (fun l =>
      l.fieldStr? "kind" == some "inference" && l.fieldStr? "source_id" == some "xai")
    let xaiLinkDeg := (xaiLink?.bind (·.fieldBool? "degraded")).getD false
    if ovResp1.status != 503 || ovResp2.status != 429 || ov429 < 2 ||
       xaiPoolHealth != "cooldown" || xaiPoolReset.isEmpty || !xaiLinkDeg then
      failures := failures.push s!"v2: /api/resources/overview must reflect real 503/429 dispatch outcomes, cooldown pool health, and degraded link: r1={ovResp1.status} r2={ovResp2.status} 429={ov429} health={xaiPoolHealth} reset={xaiPoolReset} deg={xaiLinkDeg}"
    -- Disabled DB account (`enabled=false`), disabled 3-segment OAuth sidecar hash account, and
    -- custom providers routed through real saved chains (`canonicalChainProviderId` slugs `customa`/`customb`)
    -- must stay isolated and accurately reflect live health in `GET /api/resources/overview`.
    let disAcctId := "v2-xai-disabled-banned"
    let disOAuthHash := "cliproxyapi:openai:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    let custAId := "v2-cust-a"
    let custBId := "v2-cust-b"
    let custAChain := "v2-cust-a-chain"
    let custBChain := "v2-cust-b-chain"
    discard <| upsertAIProvider store { id := disAcctId, providerType := "xai", name := "Disabled Banned", enabled := false, apiKey := "k", updatedAt := resNowIso }
    discard <| upsertAIProvider store { id := custAId, providerType := "custom", name := "Custom A", enabled := true, apiKey := "k-ca", updatedAt := resNowIso }
    discard <| upsertAIProvider store { id := custBId, providerType := "custom", name := "Custom B", enabled := true, apiKey := "k-cb", updatedAt := resNowIso }
    discard <| postJson v2App liveJwt "/api/model-routing/chains"
      s!"\{\"id\":{jsonEscape custAChain},\"name\":\"Cust A\",\"entries\":[\{\"provider_id\":{jsonEscape s!"custom:{custAId}"},\"model_id\":\"m-a\"}]}" resNow
    discard <| postJson v2App liveJwt "/api/model-routing/chains"
      s!"\{\"id\":{jsonEscape custBChain},\"name\":\"Cust B\",\"entries\":[\{\"provider_id\":{jsonEscape s!"custom:{custBId}"},\"model_id\":\"m-b\"}]}" resNow
    let okUsageApp : CoreAppState := {
      v2App with
      proxyMockTransport? := some fun tgt => pure (.ok {
        status := 200
        headers := #[("Content-Type", "application/json")]
        body := s!"\{\"model\":{jsonEscape tgt.modelId},\"usage\":\{\"prompt_tokens\":4000,\"completion_tokens\":500},\"choices\":[\{\"message\":\{\"role\":\"assistant\",\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
      })
    }
    for cid in #[custAChain, custBChain] do
      let cBody := renderCompact (.obj #[("model", .str cid), ("messages", .arr #[])])
      let cRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {liveJwt}\r\nContent-Length: {cBody.utf8ByteSize}\r\n\r\n{cBody}"
      let .ok cReq := parseRequest cRaw.toUTF8 none | throw (IO.userError "v2 cust req parse failed")
      discard <| dispatchCoreRequest okUsageApp cReq resNow
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cost_cents,provider,account_id,mission_id) " ++
       "VALUES(?1,'gpt-6.1-sol',4000,500,5,'openai','10000000-0000-4000-8000-000000000002',?2);")
      #[resNowIso, defMid]
    let isoTracker ← newProviderHealthTracker 1 2
    isoTracker.health.atomically do
      modify fun s => { s with accounts := #[
        { accountId := disAcctId, slotId := accountSlotId disAcctId, disabledByProvider := true, disabledMessage := "BANNED" },
        { accountId := disOAuthHash, slotId := accountSlotId disOAuthHash, disabledByProvider := true, disabledMessage := "BANNED_SIDECAR" },
        { accountId := custAId, slotId := accountSlotId custAId,
          cooldown? := some { accountId := custAId, untilEpoch := resNow + 600, reason := .usageLimit } }
      ] }
    cooldownsRef.set #[]
    let isoApp := { v2App with healthTracker? := some isoTracker }
    let ovIso ← getJson isoApp liveJwt "/api/resources/overview?range=6h" resNow
    let isoPools := (ovIso.fieldOrNull "inference").fieldArr? "pools" |>.getD #[]
    let xaiIsoHealth := (isoPools.find? (·.fieldStr? "id" == some "xai") |>.bind (·.fieldStr? "health")).getD ""
    let oaIsoHealth := (isoPools.find? (·.fieldStr? "id" == some "openai") |>.bind (·.fieldStr? "health")).getD ""
    let custAHealth := (isoPools.find? (·.fieldStr? "id" == some "customa") |>.bind (·.fieldStr? "health")).getD ""
    let custBHealth := (isoPools.find? (·.fieldStr? "id" == some "customb") |>.bind (·.fieldStr? "health")).getD ""
    if xaiIsoHealth != "ok" || oaIsoHealth != "ok" || custAHealth != "cooldown" || custBHealth != "ok" then
      failures := failures.push s!"v2: disabled accounts/sidecar hashes must not poison active pools and saved-chain custom pools must reflect live health cleanly: xai={xaiIsoHealth} openai={oaIsoHealth} customa={custAHealth} customb={custBHealth}"
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id IN (?1,?2);" #[custAChain, custBChain]
    discard <| deleteAIProvider store disAcctId
    discard <| deleteAIProvider store custAId
    discard <| deleteAIProvider store custBId
    let ovMember ← getJson mc503App liveMemberJwt "/api/resources/overview?range=6h" resNow
    let ovMemInf := ovMember.fieldOrNull "inference"
    if (ovMemInf.fieldNat? "throttled_429_count").getD 99 != 0 ||
       !((ovMemInf.fieldArr? "pools").getD #[]).isEmpty ||
       !((ovMember.fieldArr? "links").getD #[]).isEmpty then
      failures := failures.push s!"v2: member /api/resources/overview must stay redacted: {renderCompact ovMember}"
  finally
    cooldownsRef.set #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[customChainId]
    discard <| deleteAIProvider store acctA
    discard <| deleteAIProvider store acctB
    discard <| deleteAIProvider store agId
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origProvidersRaw
    discard <| (IO.FS.removeFile agEnabledDisabledPath).toBaseIO
    discard <| (IO.FS.removeFile s!"{root}/.sandboxed-sh/provider_order.json").toBaseIO
    discard <| (IO.FS.removeFile s!"{root}/provider_order.json").toBaseIO
  return failures

/-- V1 contract:
    1) Local Core harness turns (`resolveLocalCoreHarnessSetup`) route `grok` (and mixed-case
       harnesses) through Core's local router when bound, fail closed when `boundPort == 0`
       with any configured VPN route, and fail closed for VPN-routed `antigravity` when the
       coordinator or account binding is unavailable.
    2) HTTP `PUT /api/ai/providers/:id/alternative-routers` and `PUT /api/ai/providers/:id/vpn`
       immediately refresh `st.chainsRef` so subsequent `/v1/*` requests observe exclusions and
       route changes without restarting Core. -/
private def v1LocalHarnessAndChainRefreshContract
    (app : CoreAppState) (store : CoreStore) (root jwt : String) (now : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  -- A rejected spawn must not park a plan login or strand its lease.
  let releases ← IO.mkRef 0
  let abandon := releases.modify (· + 1)
  let refused ← startWithPlanLease (α := Unit) abandon (fun _ => pure (.error "launch_fenced"))
  unless (refused matches .error "launch_fenced") && (← releases.get) == 1 do
    failures := failures.push "refused plan launch did not abandon exactly once"
  let before ← startWithPlanLease (α := Unit) abandon (fun _ => throw (IO.userError "handoff"))
  unless (before matches .error "local_plan_launch_failed") && (← releases.get) == 2 do
    failures := failures.push "pre-spawn exception did not abandon exactly once"
  let launched ← startWithPlanLease abandon fun flag => do
    flag.set true
    return .ok ()
  let after ← (startWithPlanLease (α := Unit) abandon fun flag => do
    flag.set true
    throw (IO.userError "post-spawn")).toBaseIO
  unless launched.isOk && !after.isOk && (← releases.get) == 2 do
    failures := failures.push "started plan lost ownership"
  let cleanup ← startWithPlanLease (α := Unit) (throw (IO.userError "storage"))
    (fun _ => pure (.error "launch_failed"))
  unless (cleanup matches .error "local_plan_cleanup_failed") do
    failures := failures.push "cleanup exception escaped launch settlement"
  -- Exercise the real registration fence without starting a harness.
  let fenceMgr ← OrbBin.ClaudeControl.newWarmHarnessManager
  let fenced ← startWithPlanLease abandon fun flag =>
    OrbBin.ClaudeControl.startHarnessTurn fenceMgr "plan-fenced" "pi" "/bin/sh" root "fixture"
      (generation := 3) (worktreeMode := "local") (callbacks := { oneShotSpawned? := some flag })
      (launchAllowed := pure false)
  unless (fenced matches .error "launch_fenced") && (← releases.get) == 3 do
    failures := failures.push "registration fence failed to release unstarted plan"
  let agId := "v1-refresh-ag"
  let agFile := "antigravity-v1-refresh.json"
  let agPath := s!"{root}/auth-empty/{agFile}"
  let agId2 := "v1-second-ag"
  let agFile2 := "antigravity-v1-second.json"
  let staleLegId := "v1-stale-legacy-openai"
  let liveCodexFile := "codex-live-v1.json"
  let liveCodexPath := s!"{root}/auth-empty/{liveCodexFile}"
  let liveCodexId := fileAccountId "openai" liveCodexFile
  let xaiId := "v1-local-xai"
  let chainId := "v1-refresh-chain"
  let boundMid := "v1-bound-ag-mission"
  let origProvidersRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  try
    let .ok origArr := (OrbBin.Json.parse origProvidersRaw).map (fun j => j.asArr?.getD #[])
      | throw (IO.userError "v1 orig providers parse failed")
    IO.FS.writeFile agPath "{\"type\":\"antigravity\",\"email\":\"v1-refresh@fixture.invalid\",\"access_token\":\"fixture-tok\"}"
    IO.FS.writeFile liveCodexPath "{\"type\":\"codex\",\"email\":\"shared-v1@fixture.invalid\",\"access_token\":\"fixture-codex\"}"
    let agLegacy := JVal.obj #[
      ("id", .str agId), ("provider_type", .str "antigravity"), ("name", .str "V1 Refresh AG"),
      ("enabled", .bool true), ("cli_proxy_auth_file", .str agFile)
    ]
    let staleLegacy := JVal.obj #[
      ("id", .str staleLegId), ("provider_type", .str "openai"), ("name", .str "V1 Stale Legacy"),
      ("enabled", .bool true), ("cli_proxy_auth_file", .str "missing-old-v1.json"),
      ("account_email", .str "shared-v1@fixture.invalid")
    ]
    -- Disable any pre-existing fixture antigravity row so `agId` is the sole enabled Antigravity login
    -- alongside a disabled Antigravity row (verifying unbound local turns resolve enabled logins).
    let updatedOrig := origArr.map fun row =>
      if row.fieldStr? "provider_type" == some "antigravity" then row.setField "enabled" (.bool false) else row
    -- A second Antigravity login, disabled until the account-choice replay below enables it.
    IO.FS.writeFile s!"{root}/auth-empty/{agFile2}"
      "{\"type\":\"antigravity\",\"email\":\"v1-second@fixture.invalid\",\"access_token\":\"fixture-tok-2\",\"refresh_token\":\"fixture-refresh-2\",\"timestamp\":1700000000000,\"expires_in\":3600}"
    let agLegacy2 := fun (enabled : Bool) => JVal.obj #[
      ("id", .str agId2), ("provider_type", .str "antigravity"), ("name", .str "V1 Second AG"),
      ("enabled", .bool enabled), ("cli_proxy_auth_file", .str agFile2)
    ]
    let writeProviders := fun (secondEnabled : Bool) =>
      IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
        (renderCompact (.arr (((updatedOrig.push agLegacy).push staleLegacy).push (agLegacy2 secondEnabled))))
    writeProviders false
    IO.ofExcept (← upsertAIProvider store {
      id := agId, providerType := "antigravity", name := "V1 Refresh AG", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := "1700001000"
    })
    IO.ofExcept (← upsertAIProvider store {
      id := liveCodexId, providerType := "openai", name := "V1 Bound Codex", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := "1700001000"
    })
    IO.ofExcept (← upsertAIProvider store {
      id := xaiId, providerType := "xai", name := "V1 Local xAI", enabled := true,
      apiKey := "sk-v1-xai", updatedAt := "1700001000"
    })

    -- 0. Regression: a stale-filename legacy row sharing an email with a strictly bound row
    --    must NOT steal the live file or break `accountRoutingFile` on the bound row.
    let hydratedV1 ← loadHydratedProviders store root
    let some boundCodex := hydratedV1.find? (·.id == liveCodexId)
      | throw (IO.userError "v1: bound codex row missing")
    let some staleRow := hydratedV1.find? (·.id == staleLegId)
      | throw (IO.userError "v1: stale legacy row missing")
    if boundCodex.boundOauthFile != liveCodexFile ||
       accountRoutingFile hydratedV1 boundCodex != liveCodexFile ||
       !staleRow.boundOauthFile.isEmpty ||
       staleRow.oauthFile == liveCodexFile ||
       !(accountRoutingFile hydratedV1 staleRow).isEmpty then
      failures := failures.push s!"v1: stale legacy row collided with bound row: bound={boundCodex.boundOauthFile}/{accountRoutingFile hydratedV1 boundCodex} stale={staleRow.boundOauthFile}/{staleRow.oauthFile}"

    -- 1. `resolveLocalCoreHarnessSetup`: mixed-case `Grok` with boundPort routes through Core router.
    let tokRef ← IO.mkRef (none : Option String)
    match ← resolveLocalCoreHarnessSetup app "v1-mid" "" "Grok" "xai/grok-4" 3123 now tokRef 1 with
    | .error e => failures := failures.push s!"v1 local grok boundPort setup failed: {e}"
    | .ok setup =>
      let hasBase := setup.env.any (fun kv => kv.1 == "GROK_XAI_API_BASE_URL" && kv.2 == "http://127.0.0.1:3123")
      let tok? ← tokRef.get
      let hasKey := tok?.any (fun t => setup.env.any (fun kv => kv.1 == "XAI_API_KEY" && kv.2 == t))
      if !hasBase || !hasKey || setup.model != some "grok-4" then
        failures := failures.push s!"v1 local grok setup mismatch: env={setup.env} model={setup.model}"
      if let some t := tok? then revokeSingleMissionProxyToken store t
    -- `boundPort == 0` goes through the launch admission decision with the stored routes. The
    -- whole harness x VPN state table is the matrix (`LaunchAdmissionTests`); here, one replay of
    -- 30 Nov 2026 end to end: an xAI route stops Grok but no longer every Claude Code mission.
    let localNoRouter := fun (h : String) => do
      tokRef.set none
      resolveLocalCoreHarnessSetup app "v1-mid" "" h "" 0 now tokRef 1
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb xaiId (some "NL"))
    match ← localNoRouter "Grok" with
    | .error "local_harness_vpn_requires_router" => pure ()
    | other => failures := failures.push s!"v1 local Grok boundPort=0 with an xAI VPN must fail closed, got {other.isOk}"
    unless (← localNoRouter "claudecode").isOk do
      failures := failures.push "v1 local claudecode boundPort=0 must not be refused for an xAI account's VPN"
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb xaiId none)
    -- Bound local `antigravity` mission + unbound with 1 enabled VPN login alongside a disabled login.
    let boundJob ← startNativeFixtureJob store boundMid
    let boundTok ← IO.ofExcept (← mintNativeAntigravityToken store boundMid "admin" boundJob agId "gemini-4-carbon" (now + 300))
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb agId (some "CH"))
    -- (a) Bound mission with no pool -> exact `antigravity_vpn_coordinator_unavailable`.
    match ← resolveLocalCoreHarnessSetup { app with vpnPool? := none } boundMid "" "Antigravity" "gemini-4-carbon" 3123 now tokRef 1 with
    | .error "antigravity_vpn_coordinator_unavailable" => pure ()
    | other => failures := failures.push s!"v1 bound local antigravity with no pool must fail with coordinator_unavailable, got {other.isOk}"
    -- (b) Unbound mission with 1 enabled VPN Antigravity login + 1 disabled login -> reaches coordinator (not `requires_account_binding`).
    match ← resolveLocalCoreHarnessSetup { app with vpnPool? := none } "v1-unbound-mid" "" "antigravity" "gemini-4-carbon" 3123 now tokRef 1 with
    | .error "antigravity_vpn_coordinator_unavailable" => pure ()
    | other => failures := failures.push s!"v1 unbound local antigravity with 1 enabled + 1 disabled login must resolve enabled login, got {other.isOk}"
    -- (c) Bound mission with verified allocation but no relay port -> fails closed with `antigravity_vpn_relay_unconfigured`.
    let mockAlloc : String → AccountVpnRoutes.Preference → IO (Except String UInt16) := fun _ _ => pure (.ok 39999)
    match ← resolveLocalCoreHarnessSetup { app with vpnRelayPort? := none } boundMid "" "antigravity" "gemini-4-carbon" 3123 now tokRef 1 (some mockAlloc) with
    | .error "antigravity_vpn_relay_unconfigured" => pure ()
    | other => failures := failures.push s!"v1 bound local antigravity without relay must fail closed, got {other.isOk}"
    -- (d) Bound mission with verified allocation and relay port -> routes via authenticated `AccountVpnRelay` `socks5h://` URL (never raw wireproxy port).
    let expectedRelay? := AccountVpnRelay.proxyUrl app.cfg.jwtSecret 43210 "antigravity" agId "127.0.0.1" "socks5h"
    match ← resolveLocalCoreHarnessSetup { app with vpnRelayPort? := some 43210 } boundMid "" "antigravity" "gemini-4-carbon" 3123 now tokRef 1 (some mockAlloc) with
    | .error e => failures := failures.push s!"v1 bound local antigravity with relay failed: {e}"
    | .ok setup =>
      let okRelay := expectedRelay?.any fun expectedUrl =>
        #["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"].all fun k =>
          setup.env.any (fun kv => kv.1 == k && kv.2 == expectedUrl)
      if !okRelay || setup.env.any (fun kv => (kv.2.splitOn ":39999").length > 1) then
        failures := failures.push s!"v1 bound local antigravity must use authenticated socks5h AccountVpnRelay URL, got {setup.env}"
      -- `gh` cannot use a `socks5h` proxy (10 Dec 2026): GitHub stays off the account relay.
      let noProxyHosts := ((setup.env.find? (·.1 == "NO_PROXY")).map (·.2)).getD ""
      unless setup.env.contains ("no_proxy", noProxyHosts) &&
          ["127.0.0.1", "localhost", "::1", "github.com", "githubusercontent.com"].all
            (fun h => (noProxyHosts.splitOn ",").contains h) do
        failures := failures.push s!"v1 bound local antigravity must reach loopback and GitHub directly, got NO_PROXY={noProxyHosts}"
    -- (d2) `GET /api/control/account-vpn-relay` WebSocket route: 401 before 101 when unauthenticated,
    --      503 when `vpnRelayPort? := none`, 429 when per-user cap (24) is reached, and 101 when ready.
    let mkWsReq (authHdr : String) := do
      let raw :=
        "GET /api/control/account-vpn-relay HTTP/1.1\r\n" ++
        "Host: 127.0.0.1\r\n" ++
        "Upgrade: websocket\r\n" ++
        "Connection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" ++
        "Sec-WebSocket-Version: 13\r\n" ++
        authHdr ++ "\r\n"
      let .ok r := parseRequest raw.toUTF8 none
        | throw (IO.userError "ws request parse failed")
      return r
    let unauthWsReq ← mkWsReq ""
    match ← dispatchCoreRequest { app with vpnRelayPort? := some 43210 } unauthWsReq now with
    | .ok resp =>
      if resp.status != 401 then
        failures := failures.push s!"v1 /api/control/account-vpn-relay unauthenticated must return 401, got {resp.status}"
    | .error _ =>
      failures := failures.push "v1 /api/control/account-vpn-relay unauthenticated must not upgrade to 101"
    let authWsReq ← mkWsReq s!"Authorization: Bearer {jwt}\r\n"
    match ← dispatchCoreRequest { app with vpnRelayPort? := none } authWsReq now with
    | .ok resp =>
      if resp.status != 503 then
        failures := failures.push s!"v1 /api/control/account-vpn-relay without relay port must return 503, got {resp.status}"
    | .error _ =>
      failures := failures.push "v1 /api/control/account-vpn-relay without relay port must not upgrade to 101"
    let jwtUid := match verifySessionTokenV2 app.cfg.jwtSecret jwt now with
      | some (uid, _, _, _) => uid
      | none => "__legacy__"
    let cappedRef ← IO.mkRef #[(jwtUid, 24)]
    match ← dispatchCoreRequest { app with vpnRelayPort? := some 43210, vpnRelayWsCountsRef? := some cappedRef } authWsReq now with
    | .ok resp =>
      if resp.status != 429 then
        failures := failures.push s!"v1 /api/control/account-vpn-relay at per-user cap must return 429, got {resp.status}"
    | .error _ =>
      failures := failures.push "v1 /api/control/account-vpn-relay at per-user cap must not upgrade to 101"
    let freshCapRef ← IO.mkRef (#[] : Array (String × Nat))
    match ← dispatchCoreRequest { app with vpnRelayPort? := some 43210, vpnRelayWsCountsRef? := some freshCapRef } authWsReq now with
    | .error raw101 =>
      let head101 := (String.fromUTF8? raw101).getD ""
      if !head101.startsWith "HTTP/1.1 101 Switching Protocols\r\n" then
        failures := failures.push s!"v1 /api/control/account-vpn-relay expected 101 upgrade, got {head101.take 80}"
    | .ok resp =>
      failures := failures.push s!"v1 /api/control/account-vpn-relay authenticated expected 101 upgrade, got HTTP {resp.status}"
    revokeSingleMissionProxyToken store boundTok
    -- (e) Refusal order of 30 Nov 2026, unbound Core-host turn with two enabled Antigravity accounts:
    --     the first is VPN-routed and its exit is in use. It used to fail with
    --     `antigravity_vpn_requires_account_binding`; the next account takes the turn, with its own
    --     login in the mission's private home and no proxy (it is Direct).
    writeProviders true
    let busyFirst : String → AccountVpnRoutes.Preference → IO (Except String UInt16) := fun acct _ =>
      pure (if acct == agId then .error "vpn_exit_in_use" else .ok 39999)
    let agyHome := s!"{store.rootDir}/core-turns/agy-home/v1-unbound-mid"
    match ← resolveLocalCoreHarnessSetup { app with vpnRelayPort? := some 43210 } "v1-unbound-mid" "" "antigravity"
        "gemini-4-carbon" 3123 now tokRef 1 (some busyFirst) with
    | .error e => failures := failures.push s!"v1 local antigravity must pass over a busy VPN account, got {e}"
    | .ok setup =>
      let token ← IO.FS.readFile s!"{agyHome}/.gemini/antigravity-cli/antigravity-oauth-token"
      unless setup.env.contains ("HOME", agyHome) && !setup.env.any (·.1 == "HTTPS_PROXY") &&
          (token.splitOn "fixture-refresh-2").length == 2 && (token.splitOn "fixture-tok\"").length == 1 do
        failures := failures.push s!"v1 local antigravity must run as the next account with its own login: {setup.env}"
    -- (f) Both VPN-routed and both exits in use: refused, naming the first account's route.
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb agId2 (some "CH"))
    let allBusy : String → AccountVpnRoutes.Preference → IO (Except String UInt16) := fun _ _ =>
      pure (.error "vpn_exit_in_use")
    match ← resolveLocalCoreHarnessSetup { app with vpnRelayPort? := some 43210 } "v1-unbound-mid" "" "antigravity"
        "gemini-4-carbon" 3123 now tokRef 1 (some allBusy) with
    | .error "antigravity_vpn_unavailable:vpn_exit_in_use" => pure ()
    | other => failures := failures.push s!"v1 local antigravity with every exit in use must be refused with the route, got {other.isOk}"
    -- (g) The second account's exit is free: it runs through its own relay URL, as itself.
    let busyFirstOnly : String → AccountVpnRoutes.Preference → IO (Except String UInt16) := fun acct _ =>
      pure (if acct == agId then .error "airvpn_device_in_use" else .ok 39999)
    let expectedRelay2? := AccountVpnRelay.proxyUrl app.cfg.jwtSecret 43210 "antigravity" agId2 "127.0.0.1" "socks5h"
    match ← resolveLocalCoreHarnessSetup { app with vpnRelayPort? := some 43210 } "v1-unbound-mid" "" "antigravity"
        "gemini-4-carbon" 3123 now tokRef 1 (some busyFirstOnly) with
    | .error e => failures := failures.push s!"v1 local antigravity must use the next VPN account, got {e}"
    | .ok setup =>
      unless expectedRelay2?.any (fun u => setup.env.contains ("HTTPS_PROXY", u)) && setup.env.contains ("HOME", agyHome) do
        failures := failures.push s!"v1 local antigravity next VPN account must use its own relay and login: {setup.env}"
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb agId2 none)
    writeProviders false
    IO.ofExcept (← AccountVpnRoutes.set store.missionsDb agId none)
    -- When all routes are Direct, local `grok` (boundPort=0) and `antigravity` succeed.
    discard <| execParamQuery store.missionsDb "DELETE FROM account_vpn_routes;" #[]
    if !(← resolveLocalCoreHarnessSetup app "v1-mid" "" "grok" "grok-4" 0 now tokRef 1).isOk then
      failures := failures.push "v1 local direct grok (boundPort=0) should succeed"
    if !(← resolveLocalCoreHarnessSetup { app with vpnPool? := none } "v1-mid" "" "antigravity" "gemini-4-carbon" 0 now tokRef 1).isOk then
      failures := failures.push "v1 local direct antigravity should succeed"

    -- 2. Live `chainsRef` refresh on `PUT /alternative-routers` and `PUT /vpn` (including sidecar `orb-vpn-*` prefix)
    --    via real sidecar management endpoints.
    let (createSt, _) ← postJson app jwt "/api/model-routing/chains"
      (renderCompact (.obj #[
        ("id", .str chainId),
        ("name", .str "V1 Refresh Chain"),
        ("entries", .arr #[.obj #[("provider_id", .str "antigravity"), ("account_id", .str agId), ("model_id", .str "gemini-4-neon")]])
      ])) now
    if createSt != 201 then
      failures := failures.push s!"v1: create chain expected 201, got {createSt}"
    let chainTarget? := fun () => do
      let chs ← app.chainsRef.get
      return (chs.find? (·.id == chainId)).bind (fun c => c.targets.find? (·.accountId == agId))
    let hasTarget := fun () => do return (← chainTarget? ()).isSome
    let (scFd, scPort) ← IO.ofExcept (← LeanSys.Posix.tcpListen "127.0.0.1" 0 8)
    let scStop ← IO.mkRef false
    let exclRef ← IO.mkRef (#[] : Array String)
    let proxyUrlRef ← IO.mkRef ""
    let prefixRef ← IO.mkRef ""
    let writeAgFile := fun (excl : Array String) (proxyUrl pfx : String) => do
      let mut fields : Array (String × JVal) := #[
        ("type", .str "antigravity"), ("email", .str "v1-refresh@fixture.invalid"),
        ("access_token", .str "fixture-tok"), ("excluded_models", .arr (excl.map JVal.str))
      ]
      if !proxyUrl.isEmpty then fields := fields.push ("proxy_url", .str proxyUrl)
      if !pfx.isEmpty then fields := fields.push ("prefix", .str pfx)
      IO.FS.writeFile agPath (renderCompact (.obj fields))
    writeAgFile #[] "" ""
    let scSrv ← IO.asTask (prio := .dedicated) do
      while !(← scStop.get) do
        match ← LeanSys.Posix.tcpAcceptPoll scFd 50 with
        | .error _ => pure ()
        | .ok client =>
          let raw ← LeanSys.Posix.readStreamChunk client 16384
          let (code, body) ← match parseRequest raw none with
            | .error _ => pure (400, "{}")
            | .ok req =>
              if req.method == "GET" && req.path.startsWith "/v8/management/credentials/download" then
                let content ← IO.FS.readFile agPath
                pure (200, content)
              else if req.method == "PATCH" && req.path == "/v8/management/credentials/fields" then
                let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD .null
                let nextExcl ← match jv.fieldArr? "excluded_models" with
                  | some arr => pure (arr.filterMap JVal.asStr?)
                  | none => exclRef.get
                let nextProxy ← match jv.fieldStr? "proxy_url" with
                  | some s => pure s
                  | none => proxyUrlRef.get
                let nextPfx ← match jv.fieldStr? "prefix" with
                  | some s => pure s
                  | none => prefixRef.get
                exclRef.set nextExcl
                proxyUrlRef.set nextProxy
                prefixRef.set nextPfx
                writeAgFile nextExcl nextProxy nextPfx
                pure (200, "{\"status\":\"ok\"}")
              else if req.method == "GET" && req.path.startsWith "/v8/management/credentials/models" then
                let ex ← exclRef.get
                let models := if ex.contains "*" then "[]" else "[{\"id\":\"gemini-4-neon\"}]"
                pure (200, s!"\{\"models\":{models}}")
              else
                pure (404, "{}")
          discard <| LeanSys.Posix.writeAll client
            s!"HTTP/1.1 {code} OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}".toUTF8
          discard <| LeanSys.Posix.closeFd client
    let prevCliBase ← IO.getEnv "CLI_PROXY_API_BASE_URL"
    let prevCliKey ← IO.getEnv "CLI_PROXY_MANAGEMENT_KEY"
    let prevCliApiKey ← IO.getEnv "CLI_PROXY_API_KEY"
    setenvVar "CLI_PROXY_API_BASE_URL" s!"http://127.0.0.1:{scPort}"
    setenvVar "CLI_PROXY_MANAGEMENT_KEY" "v1-fixture-mgmt-key"
    setenvVar "CLI_PROXY_API_KEY" "v1-fixture-api-key"
    try
      app.chainsRef.set (← loadRoutingChainsFromStore store root)
      unless ← hasTarget () do
        failures := failures.push "v1: initial chainsRef missing seeded antigravity target"
      let (disSt, _) ← putJson app jwt s!"/api/ai/providers/{agId}/alternative-routers" "{\"allowed\":false}" now
      if disSt != 200 || (← hasTarget ()) then
        failures := failures.push s!"v1: PUT /alternative-routers false must immediately remove target from chainsRef (status={disSt})"
      let (enSt, _) ← putJson app jwt s!"/api/ai/providers/{agId}/alternative-routers" "{\"allowed\":true}" now
      if enSt != 200 || !(← hasTarget ()) then
        failures := failures.push s!"v1: PUT /alternative-routers true must immediately restore target in chainsRef (status={enSt})"
      -- Enabling VPN on the sidecar OAuth account via `PUT /vpn` must immediately update `orb-vpn-*` prefix in `chainsRef`,
      -- and switching back to Direct must clear it immediately without restarting Core.
      let testPool ← Std.Mutex.new ({} : AccountVpnPool.PoolState)
      let vpnApp := { app with vpnPool? := some testPool, vpnRelayPort? := some 43210 }
      let expectedPrefix := vpnModelPrefix agFile
      let (vpnOnSt, _) ← putJson vpnApp jwt s!"/api/ai/providers/{agId}/vpn" "{\"mode\":\"vpn\",\"country\":\"NL\"}" now
      let afterOn? ← chainTarget? ()
      let hasVpnPrefix := afterOn?.any fun t =>
        t.modelId == s!"{expectedPrefix}/gemini-4-neon-medium" &&
        t.sidecarCredential?.any (fun c => c.modelPrefix == expectedPrefix)
      if vpnOnSt != 200 || !hasVpnPrefix then
        failures := failures.push s!"v1: PUT /vpn enable must immediately refresh sidecar orb-vpn-* prefix in chainsRef (status={vpnOnSt}, target={afterOn?.map (·.modelId)})"
      let (vpnOffSt, _) ← putJson vpnApp jwt s!"/api/ai/providers/{agId}/vpn" "{\"mode\":\"direct\"}" now
      let afterOff? ← chainTarget? ()
      let clearedPrefix := afterOff?.any fun t =>
        t.modelId == "gemini-4-neon-medium" &&
        t.sidecarCredential?.any (fun c => c.modelPrefix.isEmpty)
      if vpnOffSt != 200 || !clearedPrefix then
        failures := failures.push s!"v1: PUT /vpn direct must immediately clear sidecar orb-vpn-* prefix in chainsRef (status={vpnOffSt}, target={afterOff?.map (·.modelId)})"
    finally
      match prevCliBase with | some v => setenvVar "CLI_PROXY_API_BASE_URL" v | none => unsetenvVar "CLI_PROXY_API_BASE_URL"
      match prevCliKey with | some v => setenvVar "CLI_PROXY_MANAGEMENT_KEY" v | none => unsetenvVar "CLI_PROXY_MANAGEMENT_KEY"
      match prevCliApiKey with | some v => setenvVar "CLI_PROXY_API_KEY" v | none => unsetenvVar "CLI_PROXY_API_KEY"
      scStop.set true
      discard <| IO.wait scSrv
      discard <| LeanSys.Posix.closeFd scFd
  finally
    discard <| AccountVpnRoutes.set store.missionsDb agId none
    discard <| AccountVpnRoutes.set store.missionsDb xaiId none
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[chainId]
    discard <| deleteAIProvider store agId
    discard <| deleteAIProvider store liveCodexId
    discard <| deleteAIProvider store xaiId
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origProvidersRaw
    discard <| (IO.FS.removeFile agPath).toBaseIO
    discard <| (IO.FS.removeFile s!"{root}/auth-empty/{agFile2}").toBaseIO
    discard <| (IO.FS.removeFile liveCodexPath).toBaseIO
  return failures

set_option maxRecDepth 4096 in
set_option maxHeartbeats 2000000 in
/-- R8 end-to-end contract:
    1) `POST /api/model-routing/health/:account/clear` atomically clears BOTH cooldown stores
       (`ProviderHealthTracker` and `proxyCooldownsRef`), across row IDs, shared pool keys
       (`cliproxyapi:<type>`), `custom:<id>` keys, and Antigravity per-model pool keys (including
       `POST /api/ai/providers/:id/antigravity/recheck`), without resurrecting cooldown state on
       subsequent proxy requests or store reloads, while keeping unrelated accounts untouched.
    2) Provider status across `GET /api/model-routing/health`, `GET /api/ai/providers`,
       `GET /api/ai/providers/:id`, and `POST /api/ai/providers/:id/health` comes strictly from
       request evidence (never fabricating `healthy: true` with zero requests, surfacing active
       request-driven cooldowns / `disabled_by_provider` / persisted `provider_auth_health` even
       across tracker restarts, and clearing stale `needs_reauth` cache on real 200 success). -/
private def r8DualStoreClearAndRequestEvidenceContract
    (app : CoreAppState) (store : CoreStore) (root jwt memberJwt memberId : String)
    (hub : ProviderRuntimeHub) (cooldownsRef : IO.Ref (Array AccountCooldown)) : IO (Array String) := do
  let mut failures : Array String := #[]
  let wallNow ← nowEpoch
  let acctMain := "r8-xai-main"
  let acctUnverified := "r8-xai-unverified"
  let acctCustom := "r8-custom-1"
  let acctKeep := "r8-keep-1"
  let acctLegacyOnly := "r8-legacy-only-1"
  let acctAg2 := "r8-ag-pool-2"
  let acctMemberXai := "r8-member-xai"
  let acctMemberAg := "r8-member-ag"
  let chainMain := "r8-chain-main"
  let chainUnv := "r8-chain-unv"
  let tracker ← newProviderHealthTracker 1 2
  let upstreamMode ← IO.mkRef "quota503"
  let upstreamCalls ← IO.mkRef (0 : Nat)
  let midFlightHookRef ← IO.mkRef (pure () : IO Unit)
  let r8App : CoreAppState := {
    app with
    healthTracker? := some tracker
    proxyMockTransport? := some (fun target => do
      upstreamCalls.modify (· + 1)
      let hook ← midFlightHookRef.get
      hook
      let mode ← upstreamMode.get
      if mode == "quota503" then
        return .ok {
          status := 503
          headers := #[("Content-Type", "application/json"), ("Retry-After", "300")]
          body := "{\"error\":{\"type\":\"quota_exhausted\",\"message\":\"quota limit reached\"}}".toUTF8
        }
      else if mode == "notfound404" then
        return .ok {
          status := 404
          headers := #[("Content-Type", "application/json")]
          body := "{\"error\":{\"type\":\"not_found\",\"message\":\"model not found\"}}".toUTF8
        }
      else if mode == "auth401" then
        return .ok {
          status := 401
          headers := #[("Content-Type", "application/json")]
          body := "{\"error\":{\"code\":\"invalid_api_key\",\"message\":\"API key rejected\"}}".toUTF8
        }
      else if mode == "tos403" then
        return .ok {
          status := 403
          headers := #[("Content-Type", "application/json")]
          body := "{\"error\":{\"code\":403,\"message\":\"SECRET-ORG-EMAIL@private.invalid violated Terms of Service\",\"status\":\"PERMISSION_DENIED\",\"details\":[{\"reason\":\"TOS_VIOLATION\"}]}}".toUTF8
        }
      else
        return .ok {
          status := 200
          headers := #[("Content-Type", "application/json")]
          body := s!"\{\"model\":{jsonEscape target.modelId},\"choices\":[\{\"message\":\{\"role\":\"assistant\",\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
        })
  }
  let postProxy := fun (targetApp : CoreAppState) (model : String) (ts : UInt64) => do
    let body := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
    let raw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError "r8 proxy request parse failed")
    let .ok resp ← dispatchCoreRequest targetApp req ts | throw (IO.userError "r8 proxy unexpected upgrade")
    return resp
  let statusOf (v : JVal) : Option String := (v.fieldOrNull "status").fieldStr? "type"
  let statusMsgOf (v : JVal) : String := ((v.fieldOrNull "status").fieldStr? "message").getD ""
  try
    for (pid, pt, nm, key, bu, owner) in #[
      (acctMain, "xai", "R8 xAI Main", "sk-r8-main", "", ""),
      (acctUnverified, "xai", "R8 xAI Unverified", "sk-r8-unv", "", ""),
      (acctCustom, "custom", "R8 Custom", "sk-r8-custom", "https://r8-custom.invalid/v1", ""),
      (acctKeep, "xai", "R8 Keep", "sk-r8-keep", "", ""),
      (acctMemberXai, "xai", "R8 Member xAI", "sk-r8-mem-xai", "", memberId),
      (acctMemberAg, "antigravity", "R8 Member AG", "cli-proxy-managed", "", memberId)
    ] do
      match ← upsertAIProvider store {
        id := pid, providerType := pt, name := nm, enabled := true,
        apiKey := key, baseUrl := bu, updatedAt := toString wallNow, createdByUserId := owner
      } with
      | .error e => throw (IO.userError s!"r8 seed {pid} failed: {e}")
      | .ok () => pure ()
    for (cid, acct) in #[(chainMain, acctMain), (chainUnv, acctUnverified)] do
      let (st, _) ← postJson r8App jwt "/api/model-routing/chains"
        (renderCompact (.obj #[
          ("id", .str cid),
          ("name", .str cid),
          ("entries", .arr #[.obj #[("provider_id", .str "xai"), ("account_id", .str acct), ("model_id", .str "grok-4")]])
        ])) wallNow
      if st != 201 then
        failures := failures.push s!"r8: create chain {cid} expected 201, got {st}"

    -- (1) Zero request evidence & usage-cache semantics:
    --     - unobserved provider -> is_healthy=null, sample_count=null, POST /health -> unverified
    --     - no-op {"status":"connected"} usage cache (no windows/status_code/metrics) -> STILL unverified
    --     - {"status":"needs_reauth"} usage cache -> is_healthy=false, is_degraded=true, account_state="auth_failed"
    --     - {"status":"error"} usage cache -> is_healthy=false, is_degraded=true, account_state="degraded"
    let healthInit := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let unvHealthRow := (healthInit.find? (·.fieldStr? "account_id" == some acctUnverified)).getD .null
    if unvHealthRow.field? "is_healthy" != some .null ||
       unvHealthRow.field? "sample_count" != some .null ||
       unvHealthRow.fieldBool? "is_degraded" != some false then
      failures := failures.push s!"r8: unobserved provider must report is_healthy=null, sample_count=null, got {renderCompact unvHealthRow}"
    let (unvPostSt, unvPostDoc) ← postJson r8App jwt s!"/api/ai/providers/{acctUnverified}/health" "{}" wallNow
    if unvPostSt != 200 || unvPostDoc.field? "healthy" != some .null ||
       unvPostDoc.fieldStr? "status" != some "unverified" ||
       unvPostDoc.fieldStr? "evidence_source" != some "none" then
      failures := failures.push s!"r8: POST /api/ai/providers/:id/health without request evidence must not lie healthy=true, got {unvPostSt} {renderCompact unvPostDoc}"

    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != acctCustom)).push {
        providerId := acctCustom, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
        payload := .obj #[("status", .str "connected")]
      } }
    let healthNoopUsage := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let customNoopRow := (healthNoopUsage.find? (·.fieldStr? "account_id" == some acctCustom)).getD .null
    let (_, customNoopPost) ← postJson r8App jwt s!"/api/ai/providers/{acctCustom}/health" "{}" wallNow
    if customNoopRow.field? "is_healthy" != some .null || customNoopRow.field? "sample_count" != some .null ||
       customNoopPost.field? "healthy" != some .null || customNoopPost.fieldStr? "status" != some "unverified" then
      failures := failures.push s!"r8: no-op usage stub must not fabricate is_healthy=true: health={renderCompact customNoopRow} post={renderCompact customNoopPost}"

    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != acctCustom)).push {
        providerId := acctCustom, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
        payload := .obj #[("status", .str "needs_reauth"), ("error", .str "401 unauthorized")]
      } }
    let healthReauthUsage := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let customReauthRow := (healthReauthUsage.find? (·.fieldStr? "account_id" == some acctCustom)).getD .null
    if customReauthRow.fieldBool? "is_healthy" != some false ||
       customReauthRow.fieldBool? "is_degraded" != some true ||
       customReauthRow.fieldStr? "account_state" != some "auth_failed" ||
       customReauthRow.fieldStr? "login_status" != some "needs_reauth" then
      failures := failures.push s!"r8: needs_reauth usage entry must surface auth_failed + is_healthy=false, got {renderCompact customReauthRow}"

    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != acctCustom)).push {
        providerId := acctCustom, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
        payload := .obj #[("status", .str "error"), ("error", .str "usage probe timeout")]
      } }
    let healthErrUsage := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let customErrRow := (healthErrUsage.find? (·.fieldStr? "account_id" == some acctCustom)).getD .null
    let (_, customErrPost) ← postJson r8App jwt s!"/api/ai/providers/{acctCustom}/health" "{}" wallNow
    if customErrRow.fieldBool? "is_healthy" != some false ||
       customErrRow.fieldBool? "is_degraded" != some true ||
       customErrPost.fieldBool? "healthy" != some false ||
       customErrPost.fieldStr? "status" != some "degraded" then
      failures := failures.push s!"r8: error usage entry must surface degraded + healthy=false: health={renderCompact customErrRow} post={renderCompact customErrPost}"

    -- HTTP 429/503 usage probe with `status: "connected"` (even with Anthropic-style headers/windows) MUST be degraded, NOT healthy=true.
    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != acctCustom)).push {
        providerId := acctCustom, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
        payload := .obj #[
          ("status", .str "connected"),
          ("status_code", JVal.nat 429),
          ("unified_5h_utilization", .num "1.0"),
          ("optimize", .obj #[("windows", .arr #[.obj #[("key", .str "5h"), ("pct_remaining", JVal.nat 0)]])])
        ]
      } }
    let health429Usage := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let custom429Row := (health429Usage.find? (·.fieldStr? "account_id" == some acctCustom)).getD .null
    let (_, custom429Post) ← postJson r8App jwt s!"/api/ai/providers/{acctCustom}/health" "{}" wallNow
    if custom429Row.fieldBool? "is_healthy" != some false ||
       custom429Row.fieldBool? "is_degraded" != some true ||
       custom429Post.fieldBool? "healthy" != some false ||
       custom429Post.fieldStr? "status" != some "degraded" then
      failures := failures.push s!"r8: 429 usage probe must never be classified as verified healthy: health={renderCompact custom429Row} post={renderCompact custom429Post}"

    -- Positive verified usage probe (200 status_code) MUST report is_healthy=true and POST /health healthy=true (usage_probe).
    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != acctCustom)).push {
        providerId := acctCustom, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
        payload := .obj #[("status", .str "connected"), ("status_code", JVal.nat 200)]
      } }
    let health200Usage := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let custom200Row := (health200Usage.find? (·.fieldStr? "account_id" == some acctCustom)).getD .null
    let (_, custom200Post) ← postJson r8App jwt s!"/api/ai/providers/{acctCustom}/health" "{}" wallNow
    if custom200Row.fieldBool? "is_healthy" != some true ||
       custom200Row.fieldBool? "is_degraded" != some false ||
       custom200Row.fieldNat? "sample_count" != some 1 ||
       custom200Post.fieldBool? "healthy" != some true ||
       custom200Post.fieldStr? "status" != some "connected" ||
       custom200Post.fieldStr? "evidence_source" != some "usage_probe" then
      failures := failures.push s!"r8: verified 200 usage probe must report healthy=true: health={renderCompact custom200Row} post={renderCompact custom200Post}"

    hub.mu.atomically do
      modify fun s => { s with usageEntries := s.usageEntries.filter (·.providerId != acctCustom) }

    -- (2) Real proxy 503 quota failure populates BOTH stores, preserves legacy-only cooldowns in `cooldownsRef`,
    --     and drives provider status from request evidence.
    cooldownsRef.set #[
      { accountId := acctKeep, untilEpoch := wallNow + 1800, reason := .serverError },
      { accountId := acctLegacyOnly, untilEpoch := wallNow + 1800, reason := .rateLimit }
    ]
    tracker.health.atomically do
      modify fun s => { s with accounts := s.accounts.push {
        accountId := acctKeep, slotId := accountSlotId acctKeep,
        cooldown? := some { accountId := acctKeep, untilEpoch := wallNow + 1800, reason := .serverError }
      } }
    upstreamMode.set "quota503"
    upstreamCalls.set 0
    let failResp ← postProxy r8App chainMain wallNow
    if failResp.status != 503 || (← upstreamCalls.get) != 1 then
      failures := failures.push s!"r8: expected initial 503 failure, got status={failResp.status} calls={← upstreamCalls.get}"
    let inLegacyAfterFail := (← cooldownsRef.get).any (·.accountId == acctMain)
    let inTrackerAfterFail := (← lookupAccountHealthRecord tracker acctMain).cooldown?.isSome
    let legacyOnlySurvived := (← cooldownsRef.get).any (·.accountId == acctLegacyOnly)
    if !inLegacyAfterFail || !inTrackerAfterFail then
      failures := failures.push s!"r8: real 503 quota failure must populate BOTH cooldown stores: legacy={inLegacyAfterFail} tracker={inTrackerAfterFail}"
    if !legacyOnlySurvived then
      failures := failures.push "r8: syncCooldownsFromHealthTracker during proxy request must preserve active legacy-only cooldowns"
    let healthAfterFail := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let mainHealthFail := (healthAfterFail.find? (·.fieldStr? "account_id" == some acctMain)).getD .null
    if (mainHealthFail.fieldUInt64? "cooldown_secs_remaining").getD 0 == 0 ||
       mainHealthFail.fieldBool? "is_healthy" != some false ||
       mainHealthFail.fieldBool? "is_degraded" != some true ||
       mainHealthFail.fieldStr? "account_state" != some "quota_exhausted" ||
       (mainHealthFail.fieldNat? "sample_count").getD 0 < 1 then
      failures := failures.push s!"r8: health GET after real 503 quota must report cooldown + quota_exhausted + is_healthy=false, got {renderCompact mainHealthFail}"
    let listAfterFail := (← getJson r8App jwt "/api/ai/providers" wallNow).asArr?.getD #[]
    let listMainFail := (listAfterFail.find? (·.fieldStr? "id" == some acctMain)).getD .null
    let detailMainFail ← getJson r8App jwt s!"/api/ai/providers/{acctMain}" wallNow
    if statusOf listMainFail != some "quota_exhausted" || statusOf detailMainFail != some "quota_exhausted" then
      failures := failures.push s!"r8: provider list/detail must reflect request-driven quota cooldown instead of connected: list={statusOf listMainFail} detail={statusOf detailMainFail}"
    let (_, postHealthFail) ← postJson r8App jwt s!"/api/ai/providers/{acctMain}/health" "{}" wallNow
    if postHealthFail.fieldBool? "healthy" != some false || postHealthFail.fieldStr? "status" != some "quota_exhausted" then
      failures := failures.push s!"r8: POST provider health during cooldown must report healthy=false quota_exhausted, got {renderCompact postHealthFail}"

    -- Next request while cooled MUST short-circuit without calling upstream.
    upstreamCalls.set 0
    let shortResp ← postProxy r8App chainMain wallNow
    if shortResp.status != 429 || (← upstreamCalls.get) != 0 then
      failures := failures.push s!"r8: cooled target must short-circuit with 429 and 0 upstream calls, got {shortResp.status} calls={← upstreamCalls.get}"

    -- (3) `POST /api/model-routing/health/:account/clear` clears BOTH stores; before a real 200 arrives
    --     the cleared account is unverified (not falsely healthy=true and not stuck degraded);
    --     subsequent 200 succeeds and transitions to verified healthy=true.
    let (clrSt, _) ← postJson r8App jwt s!"/api/model-routing/health/{acctMain}/clear" "{}" wallNow
    if clrSt != 204 then
      failures := failures.push s!"r8: health clear expected 204, got {clrSt}"
    if (← cooldownsRef.get).any (·.accountId == acctMain) ||
       (← lookupAccountHealthRecord tracker acctMain).cooldown?.isSome then
      failures := failures.push "r8: health clear must remove cooldown from BOTH proxyCooldownsRef and ProviderHealthTracker"
    if !(← cooldownsRef.get).any (·.accountId == acctKeep) ||
       (← lookupAccountHealthRecord tracker acctKeep).cooldown?.isNone ||
       !(← cooldownsRef.get).any (·.accountId == acctLegacyOnly) then
      failures := failures.push "r8: health clear must preserve unrelated cooldowns (both tracked and legacy-only)"
    let healthPostClear := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let mainHealthPostClear := (healthPostClear.find? (·.fieldStr? "account_id" == some acctMain)).getD .null
    let (_, postHealthPostClear) ← postJson r8App jwt s!"/api/ai/providers/{acctMain}/health" "{}" wallNow
    if mainHealthPostClear.fieldBool? "is_degraded" != some false ||
       mainHealthPostClear.field? "is_healthy" != some .null ||
       mainHealthPostClear.field? "sample_count" != some .null ||
       postHealthPostClear.field? "healthy" != some .null ||
       postHealthPostClear.fieldStr? "status" != some "unverified" then
      failures := failures.push s!"r8: cleared account with zero OK requests must be unverified with sample_count=null: health={renderCompact mainHealthPostClear} post={renderCompact postHealthPostClear}"
    upstreamMode.set "ok"
    upstreamCalls.set 0
    let okResp ← postProxy r8App chainMain wallNow
    if okResp.status != 200 || (← upstreamCalls.get) != 1 then
      failures := failures.push s!"r8: request after clear must hit upstream and succeed 200, got {okResp.status} calls={← upstreamCalls.get}"
    let healthAfterOk := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let mainHealthOk := (healthAfterOk.find? (·.fieldStr? "account_id" == some acctMain)).getD .null
    if mainHealthOk.fieldBool? "is_healthy" != some true ||
       mainHealthOk.fieldBool? "is_degraded" != some false ||
       (mainHealthOk.fieldUInt64? "cooldown_secs_remaining").getD 1 != 0 ||
       (mainHealthOk.fieldNat? "sample_count").getD 0 < 2 then
      failures := failures.push s!"r8: health GET after recovery 200 must show is_healthy=true and observed sample_count, got {renderCompact mainHealthOk}"
    let (_, postHealthOk) ← postJson r8App jwt s!"/api/ai/providers/{acctMain}/health" "{}" wallNow
    if postHealthOk.fieldBool? "healthy" != some true ||
       postHealthOk.fieldStr? "status" != some "connected" ||
       postHealthOk.fieldStr? "evidence_source" != some "request_evidence" then
      failures := failures.push s!"r8: POST provider health after 200 must report healthy=true from request_evidence, got {renderCompact postHealthOk}"

    -- (4) 100%-failed non-auth 404 proxy outcome (no tracker cooldown/streak) MUST report is_healthy=false, is_degraded=true.
    upstreamMode.set "notfound404"
    let nfResp ← postProxy r8App chainUnv wallNow
    if nfResp.status != 404 then
      failures := failures.push s!"r8: expected 404 response, got {nfResp.status}"
    let healthAfter404 := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let unv404Row := (healthAfter404.find? (·.fieldStr? "account_id" == some acctUnverified)).getD .null
    let (_, unv404Post) ← postJson r8App jwt s!"/api/ai/providers/{acctUnverified}/health" "{}" wallNow
    if unv404Row.fieldBool? "is_healthy" != some false ||
       unv404Row.fieldBool? "is_degraded" != some true ||
       unv404Row.fieldStr? "account_state" != some "degraded" ||
       unv404Post.fieldBool? "healthy" != some false ||
       unv404Post.fieldStr? "status" != some "degraded" ||
       unv404Post.fieldNat? "status_code" != some 404 then
      failures := failures.push s!"r8: 100%-failed non-auth 404 outcome must report degraded + healthy=false: health={renderCompact unv404Row} post={renderCompact unv404Post}"
    discard <| postJson r8App jwt s!"/api/model-routing/health/{acctUnverified}/clear" "{}" wallNow

    -- (5) Uncooled Antigravity per-model 1-strike failure + per-model auth-evidence clear + multi-account pool clear.
    let anthUuid := "10000000-0000-4000-8000-000000000001"
    let agUuid := "10000000-0000-4000-8000-000000000003"
    let agModelKey := OrbCore.ProxyModelRouting.antigravityPoolAccount "gemini-4-neon"
    let agOtherModelKey := OrbCore.ProxyModelRouting.antigravityPoolAccount "claude-opus-5-5"
    let customKey := s!"custom:{acctCustom}"
    let upsertTrackerRecs (recs : Array AccountHealthRecord) : IO Unit :=
      tracker.health.atomically do
        modify fun s => {
          s with
          accounts := s.accounts.filter (fun r => !recs.any (·.accountId == r.accountId)) ++ recs
        }
    upsertTrackerRecs #[{
      accountId := agModelKey, slotId := accountSlotId agModelKey, transientStreak := 1
    }]
    let healthAgStreak := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let agStreakRow := (healthAgStreak.find? (·.fieldStr? "account_id" == some agUuid)).getD .null
    let agStreakDetail ← getJson r8App jwt s!"/api/ai/providers/{agUuid}" wallNow
    if agStreakRow.fieldBool? "is_degraded" != some true ||
       agStreakRow.fieldBool? "is_healthy" != some false ||
       (agStreakRow.fieldNat? "consecutive_failures").getD 0 < 1 ||
       statusOf agStreakDetail != some "error" then
      failures := failures.push s!"r8: uncooled Antigravity per-model 1-strike streak must surface degraded/error: health={renderCompact agStreakRow} detail={statusOf agStreakDetail}"

    cooldownsRef.modify fun cs => cs ++ #[
      { accountId := "cliproxyapi:anthropic", untilEpoch := wallNow + 1200, reason := .overloaded },
      { accountId := anthUuid, untilEpoch := wallNow + 1200, reason := .overloaded },
      { accountId := customKey, untilEpoch := wallNow + 1200, reason := .rateLimit },
      { accountId := agModelKey, untilEpoch := wallNow + 1200, reason := .usageLimit }
    ]
    upsertTrackerRecs #[
      { accountId := "cliproxyapi:anthropic", slotId := accountSlotId "cliproxyapi:anthropic",
        cooldown? := some { accountId := "cliproxyapi:anthropic", untilEpoch := wallNow + 1200, reason := .overloaded } },
      { accountId := anthUuid, slotId := accountSlotId anthUuid,
        cooldown? := some { accountId := anthUuid, untilEpoch := wallNow + 1200, reason := .overloaded } },
      { accountId := customKey, slotId := accountSlotId customKey,
        cooldown? := some { accountId := customKey, untilEpoch := wallNow + 1200, reason := .rateLimit } },
      { accountId := agModelKey, slotId := accountSlotId agModelKey, parkedQuota := true,
        cooldown? := some { accountId := agModelKey, untilEpoch := wallNow + 1200, reason := .usageLimit } }
    ]
    let (clrPoolSt, _) ← postJson r8App jwt "/api/model-routing/health/cliproxyapi%3Aanthropic/clear" "{}" wallNow
    if clrPoolSt != 204 ||
       (← cooldownsRef.get).any (fun c => c.accountId == "cliproxyapi:anthropic" || c.accountId == anthUuid) ||
       (← lookupAccountHealthRecord tracker "cliproxyapi:anthropic").cooldown?.isSome ||
       (← lookupAccountHealthRecord tracker anthUuid).cooldown?.isSome then
      failures := failures.push "r8: clearing cliproxyapi%3Aanthropic must clear both shared pool and unique OAuth row from BOTH stores"
    let (clrCustomSt, _) ← postJson r8App jwt s!"/api/model-routing/health/{acctCustom}/clear" "{}" wallNow
    if clrCustomSt != 204 ||
       (← cooldownsRef.get).any (·.accountId == customKey) ||
       (← lookupAccountHealthRecord tracker customKey).cooldown?.isSome then
      failures := failures.push "r8: clearing custom provider row must clear custom:<id> from BOTH stores"
    let (recheckSt, _) ← postJson r8App jwt s!"/api/ai/providers/{agUuid}/antigravity/recheck" "{}" wallNow
    if recheckSt != 200 ||
       (← cooldownsRef.get).any (·.accountId == agModelKey) ||
       (← lookupAccountHealthRecord tracker agModelKey).cooldown?.isSome then
      failures := failures.push s!"r8: admin antigravity/recheck must clear per-model pool cooldown from BOTH stores, got status={recheckSt}"

    -- Cross-model Antigravity `provider_auth_health` clearing (even with 2+ Antigravity accounts in pool).
    discard <| upsertAIProvider store {
      id := acctAg2, providerType := "antigravity", name := "R8 AG Pool 2", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := toString wallNow
    }
    discard <| execParamQuery store.missionsDb
      "INSERT OR REPLACE INTO provider_auth_health(account_key,code,observed_at) VALUES(?1,'http_401',?2);"
      #[agOtherModelKey, formatEpochIso8601Utc wallNow]
    hub.mu.atomically do
      modify fun s =>
        let kept := s.usageEntries.filter (fun e => e.providerId != agUuid && e.providerId != acctAg2 && e.providerId != acctMemberAg)
        { s with usageEntries := kept ++ #[
          { providerId := agUuid, fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z", payload := .obj #[("status", .str "needs_reauth")] },
          { providerId := acctAg2, fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z", payload := .obj #[("status", .str "needs_reauth")] },
          { providerId := acctMemberAg, fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z", payload := .obj #[("status", .str "needs_reauth")] }
        ] }
    let agDetailBeforeClear ← getJson r8App jwt s!"/api/ai/providers/{agUuid}" wallNow
    if statusOf agDetailBeforeClear != some "needs_reauth" then
      failures := failures.push s!"r8: Antigravity per-model 401 must surface needs_reauth, got {statusOf agDetailBeforeClear}"
    clearRequestAuthEvidenceForAccount (some hub) store root agModelKey
    let agDetailAfterClear ← getJson r8App jwt s!"/api/ai/providers/{agUuid}" wallNow
    if statusOf agDetailAfterClear != some "connected" then
      failures := failures.push s!"r8: 200 on sibling Antigravity model must clear per-model provider_auth_health and 100%-reauth pool cache, got {statusOf agDetailAfterClear}"
    -- Disabled OAuth sibling must not block clearing sole active OAuth account in `clearRequestAuthEvidenceForAccount`.
    discard <| upsertAIProvider store {
      id := acctAg2, providerType := "antigravity", name := "R8 AG Disabled Sibling", enabled := false,
      apiKey := "cli-proxy-managed", updatedAt := toString wallNow
    }
    discard <| upsertAIProvider store {
      id := acctMemberAg, providerType := "antigravity", name := "R8 Member AG", enabled := false,
      apiKey := "cli-proxy-managed", updatedAt := toString wallNow, createdByUserId := memberId
    }
    discard <| execParamQuery store.missionsDb
      "INSERT OR REPLACE INTO provider_auth_health(account_key,code,observed_at) VALUES(?1,'http_401',?2);"
      #[agUuid, formatEpochIso8601Utc wallNow]
    hub.mu.atomically do
      modify fun s =>
        let kept := s.usageEntries.filter (·.providerId != agUuid)
        { s with usageEntries := kept.push {
          providerId := agUuid, fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z",
          payload := .obj #[("status", .str "needs_reauth")]
        } }
    clearRequestAuthEvidenceForAccount (some hub) store root agModelKey
    let agDetailAfterDisabledSib ← getJson r8App jwt s!"/api/ai/providers/{agUuid}" wallNow
    if statusOf agDetailAfterDisabledSib != some "connected" then
      failures := failures.push s!"r8: disabled Antigravity siblings must not block clearing sole active OAuth account, got {statusOf agDetailAfterDisabledSib}"
    discard <| deleteAIProvider store acctAg2

    -- (6) RBAC on `antigravity/recheck` & member tenant-isolation redaction.
    -- 6a. Disabled member-owned Antigravity provider MUST be rejected with 403 for non-admin owner.
    let (memDisRecheckSt, _) ← postJson r8App memberJwt s!"/api/ai/providers/{acctMemberAg}/antigravity/recheck" "{}" wallNow
    if memDisRecheckSt != 403 then
      failures := failures.push s!"r8: member antigravity/recheck on disabled provider must return 403, got {memDisRecheckSt}"
    discard <| upsertAIProvider store {
      id := acctMemberAg, providerType := "antigravity", name := "R8 Member AG", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := toString wallNow, createdByUserId := memberId
    }
    let (memWrongTypeSt, _) ← postJson r8App memberJwt s!"/api/ai/providers/{acctMemberXai}/antigravity/recheck" "{}" wallNow
    if memWrongTypeSt != 409 then
      failures := failures.push s!"r8: antigravity/recheck on non-Antigravity provider must return 409, got {memWrongTypeSt}"
    cooldownsRef.modify fun cs => cs ++ #[
      { accountId := agModelKey, untilEpoch := wallNow + 1200, reason := .usageLimit },
      { accountId := acctMemberAg, untilEpoch := wallNow + 1200, reason := .rateLimit }
    ]
    upsertTrackerRecs #[
      { accountId := agModelKey, slotId := accountSlotId agModelKey, parkedQuota := true,
        cooldown? := some { accountId := agModelKey, untilEpoch := wallNow + 1200, reason := .usageLimit } },
      { accountId := acctMemberAg, slotId := accountSlotId acctMemberAg,
        disabledByProvider := true, disabledMessage := "TOS_BANNED_MEMBER_AG",
        cooldown? := some { accountId := acctMemberAg, untilEpoch := wallNow + 1200, reason := .rateLimit } }
    ]
    let (memRecheckSt, _) ← postJson r8App memberJwt s!"/api/ai/providers/{acctMemberAg}/antigravity/recheck" "{}" wallNow
    if memRecheckSt != 200 then
      failures := failures.push s!"r8: member owner antigravity/recheck expected 200, got {memRecheckSt}"
    if !(← cooldownsRef.get).any (·.accountId == agModelKey) ||
       (← lookupAccountHealthRecord tracker agModelKey).cooldown?.isNone then
      failures := failures.push "r8: member antigravity/recheck must NOT clear instance-wide shared pool cooldowns"
    if !(← lookupAccountHealthRecord tracker acctMemberAg).disabledByProvider then
      failures := failures.push "r8: member antigravity/recheck must NOT clear terminal disabledByProvider ban"
    if (← cooldownsRef.get).any (·.accountId == acctMemberAg) ||
       (← lookupAccountHealthRecord tracker acctMemberAg).cooldown?.isSome then
      failures := failures.push "r8: member antigravity/recheck should still clear its own row cooldown"
    -- 6b. Member `antigravity/recheck` must NOT fence off concurrent in-flight 403 TOS_VIOLATION bans or 401 auth rejections.
    discard <| postJson r8App jwt s!"/api/model-routing/health/{acctMemberAg}/clear" "{}" wallNow
    let seqBeforeMemRecheck ← currentClearSeq tracker
    discard <| postJson r8App memberJwt s!"/api/ai/providers/{acctMemberAg}/antigravity/recheck" "{}" wallNow
    let curGen ← currentRouteGeneration tracker
    let initSlice : Orb.HarnessCloud.ProviderAttemptSliceState := {
      firstByteCommitted := 0, pinnedAccountId := 0, attemptsUsed := 0,
      transientStreak := 0, routeGeneration := curGen, cooldownUntilEpoch := 0
    }
    let _ ← recordHealthAttempt tracker initSlice acctMemberAg 403 #[]
      "{\"error\":{\"code\":403,\"message\":\"TOS\",\"details\":[{\"reason\":\"TOS_VIOLATION\"}]}}"
      false 0 curGen wallNow (some seqBeforeMemRecheck)
    if !(← lookupAccountHealthRecord tracker acctMemberAg).disabledByProvider then
      failures := failures.push "r8: member antigravity/recheck must NOT suppress concurrent in-flight 403 TOS_VIOLATION ban"
    if ← accountClearedSince tracker acctMemberAg seqBeforeMemRecheck .auth then
      failures := failures.push "r8: member antigravity/recheck must NOT set auth clear fence"
    if ← accountClearedSince tracker acctMemberAg seqBeforeMemRecheck .ban then
      failures := failures.push "r8: member antigravity/recheck must NOT set ban clear fence"
    -- Cleanup shared pool cooldown seeded for member test
    discard <| postJson r8App jwt "/api/model-routing/health/cliproxyapi%3Aantigravity/clear" "{}" wallNow
    discard <| postJson r8App jwt s!"/api/model-routing/health/{acctMemberAg}/clear" "{}" wallNow

    -- (7) Concurrent/interleaved in-flight proxy failure vs `/clear` MUST NOT resurrect cooldown,
    --     `disabled_by_provider`, `provider_auth_health`, `proxy_outcomes` degradation, or stream-cut streak!
    let triggerClearInFlight : IO Unit := do
      discard <| postJson r8App jwt s!"/api/model-routing/health/{acctMain}/clear" "{}" wallNow
    let assertMainUnverifiedAfterRace (label : String) : IO (Option String) := do
      let hRows := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
      let hRow := (hRows.find? (·.fieldStr? "account_id" == some acctMain)).getD .null
      let (_, pDoc) ← postJson r8App jwt s!"/api/ai/providers/{acctMain}/health" "{}" wallNow
      if hRow.fieldBool? "is_degraded" != some false ||
         hRow.field? "is_healthy" != some .null ||
         pDoc.field? "healthy" != some .null ||
         pDoc.fieldStr? "status" != some "unverified" then
        return some s!"r8: {label} resurrected degraded health via HTTP endpoints: health={renderCompact hRow} post={renderCompact pDoc}"
      return none
    -- 7a. In-flight 503 quota vs mid-flight `/clear`
    upstreamMode.set "quota503"
    midFlightHookRef.set triggerClearInFlight
    let race503Resp ← postProxy r8App chainMain wallNow
    midFlightHookRef.set (pure ())
    if race503Resp.status != 503 then
      failures := failures.push s!"r8: race 503 expected 503, got {race503Resp.status}"
    if (← cooldownsRef.get).any (·.accountId == acctMain) ||
       (← lookupAccountHealthRecord tracker acctMain).cooldown?.isSome ||
       (← lookupAccountHealthRecord tracker acctMain).parkedQuota then
      failures := failures.push "r8: pre-clear in-flight 503 must NOT resurrect cooldown or parkedQuota after concurrent /clear"
    if let some err ← assertMainUnverifiedAfterRace "race503" then failures := failures.push err
    -- 7b. In-flight 401 auth rejection vs mid-flight `/clear`
    upstreamMode.set "auth401"
    midFlightHookRef.set triggerClearInFlight
    let race401Resp ← postProxy r8App chainMain wallNow
    midFlightHookRef.set (pure ())
    if race401Resp.status != 401 then
      failures := failures.push s!"r8: race 401 expected 401, got {race401Resp.status}"
    let authRowsAfterRace ← loadProviderAuthHealthRows store
    if authRowsAfterRace.any (fun (k, _) => k == acctMain) then
      failures := failures.push "r8: pre-clear in-flight 401 must NOT resurrect provider_auth_health after concurrent /clear"
    if let some err ← assertMainUnverifiedAfterRace "race401" then failures := failures.push err
    -- 7c. In-flight 403 TOS_VIOLATION vs mid-flight `/clear`
    upstreamMode.set "tos403"
    midFlightHookRef.set triggerClearInFlight
    let race403Resp ← postProxy r8App chainMain wallNow
    midFlightHookRef.set (pure ())
    if race403Resp.status != 403 then
      failures := failures.push s!"r8: race 403 expected 403, got {race403Resp.status}"
    if (← lookupAccountHealthRecord tracker acctMain).disabledByProvider then
      failures := failures.push "r8: pre-clear in-flight 403 TOS_VIOLATION must NOT resurrect disabledByProvider after concurrent /clear"
    if let some err ← assertMainUnverifiedAfterRace "race403" then failures := failures.push err
    -- 7d. End-to-end streaming HTTP proxy cut across concurrent `/clear` (real TCP loopback SSE cut)
    let .ok (sLfd, sPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "r8 stream cut: tcpListen failed")
    let prevPlaintext ← IO.getEnv "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM"
    setenvVar "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM" "1"
    let acctStream := "r8-stream-cut"
    let chainStream := "r8-chain-stream"
    let streamSrv ← IO.asTask (prio := .dedicated) do
      if let .ok cfd ← tcpAcceptPoll sLfd 5000 then
        discard <| pollReadable cfd 2000
        discard <| readStreamChunk cfd 65536
        discard <| writeAll cfd
          ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n" ++
           "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n").toUTF8 false
        discard <| closeFd cfd
      discard <| closeFd sLfd
    try
      discard <| upsertAIProvider store {
        id := acctStream, providerType := "custom", name := "R8 Stream Cut", enabled := true,
        apiKey := "sk-r8-stream", baseUrl := s!"http://127.0.0.1:{sPort}/v1", updatedAt := toString wallNow
      }
      discard <| postJson r8App jwt "/api/model-routing/chains"
        (renderCompact (.obj #[
          ("id", .str chainStream), ("name", .str chainStream),
          ("entries", .arr #[.obj #[("provider_id", .str s!"custom:{acctStream}"), ("account_id", .str acctStream), ("model_id", .str "m-stream")]])
        ])) wallNow
      upsertTrackerRecs #[{ accountId := acctStream, slotId := accountSlotId acctStream, transientStreak := 1 }]
      let liveStreamApp : CoreAppState := { r8App with proxyMockTransport? := none }
      let sBody := renderCompact (.obj #[("model", .str chainStream), ("stream", .bool true), ("messages", .arr #[])])
      let sRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {sBody.utf8ByteSize}\r\n\r\n{sBody}"
      let .ok sReq := parseRequest sRaw.toUTF8 none | throw (IO.userError "r8 stream req parse failed")
      let .ok sResp ← dispatchCoreRequest liveStreamApp sReq wallNow | throw (IO.userError "r8 stream unexpected upgrade")
      match sResp.bodyStream? with
      | none =>
        failures := failures.push s!"r8: streaming proxy request expected bodyStream?, got status={sResp.status}"
      | some bodyPump =>
        -- Concurrent `/clear` runs while the SSE stream is open (after startClearSeq? & prevStreaks were snapshotted).
        discard <| postJson liveStreamApp jwt s!"/api/model-routing/health/{acctStream}/clear" "{}" wallNow
        discard <| bodyPump (fun _ => pure true)
        let streamRec ← lookupAccountHealthRecord tracker acctStream
        let streamHealthRows := (← getJson liveStreamApp jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
        let streamHealthRow := (streamHealthRows.find? (·.fieldStr? "account_id" == some acctStream)).getD .null
        let (_, streamPostDoc) ← postJson liveStreamApp jwt s!"/api/ai/providers/{acctStream}/health" "{}" wallNow
        if streamRec.transientStreak > 0 || streamRec.cooldown?.isSome ||
           (← cooldownsRef.get).any (·.accountId == acctStream) ||
           streamHealthRow.fieldBool? "is_degraded" != some false ||
           streamHealthRow.field? "is_healthy" != some .null ||
           streamPostDoc.field? "healthy" != some .null ||
           streamPostDoc.fieldStr? "status" != some "unverified" then
          failures := failures.push s!"r8: pre-clear streaming cut must NOT resurrect streak/cooldown/degraded health: rec={repr streamRec} health={renderCompact streamHealthRow} post={renderCompact streamPostDoc}"
    finally
      discard <| IO.wait streamSrv
      match prevPlaintext with
      | some v => setenvVar "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM" v
      | none => unsetenvVar "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM"
      discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes WHERE account_id=?1;" #[acctStream]
      discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[chainStream]
      discard <| deleteAIProvider store acctStream

    -- (8) Auth rejection persists across tracker restart, and a real 200 request clears BOTH `provider_auth_health`
    --     AND stale cached `usageEntries` `needs_reauth`.
    upstreamMode.set "auth401"
    let authFailResp ← postProxy r8App chainUnv wallNow
    if authFailResp.status != 401 then
      failures := failures.push s!"r8: expected 401 auth rejection, got {authFailResp.status}"
    let restartedTracker ← newProviderHealthTracker 1 2
    let restartedCooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let restartedApp : CoreAppState := { r8App with healthTracker? := some restartedTracker, proxyCooldownsRef := restartedCooldowns }
    let healthAfterRestart := (← getJson restartedApp jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let unvRestartRow := (healthAfterRestart.find? (·.fieldStr? "account_id" == some acctUnverified)).getD .null
    if unvRestartRow.fieldStr? "account_state" != some "auth_failed" ||
       unvRestartRow.fieldBool? "is_healthy" != some false ||
       unvRestartRow.fieldStr? "login_status" != some "needs_reauth" then
      failures := failures.push s!"r8: persisted request auth rejection must survive restart on /api/model-routing/health, got {renderCompact unvRestartRow}"
    let detailRestart ← getJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}" wallNow
    if statusOf detailRestart != some "needs_reauth" then
      failures := failures.push s!"r8: persisted request auth rejection must show needs_reauth after restart, got {statusOf detailRestart}"
    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != acctUnverified)).push {
        providerId := acctUnverified, fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z",
        payload := .obj #[("status", .str "connected"), ("status_code", JVal.nat 401)]
      } }
    let detail401Usage ← getJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}" wallNow
    if statusOf detail401Usage != some "needs_reauth" then
      failures := failures.push s!"r8: usage status_code=401 must surface needs_reauth on provider detail, got {statusOf detail401Usage}"
    upstreamMode.set "ok"
    let recovResp ← postProxy restartedApp chainUnv wallNow
    if recovResp.status != 200 then
      failures := failures.push s!"r8: recovery 200 on restartedApp failed: {recovResp.status}"
    let detailRecov ← getJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}" wallNow
    let healthRecov := (← getJson restartedApp jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let unvRecovRow := (healthRecov.find? (·.fieldStr? "account_id" == some acctUnverified)).getD .null
    if statusOf detailRecov != some "connected" || unvRecovRow.fieldBool? "is_healthy" != some true then
      failures := failures.push s!"r8: real 200 request must clear provider_auth_health AND stale status_code=401 usage cache, got detail={statusOf detailRecov} health={renderCompact unvRecovRow}"

    -- (9) `403 TOS_VIOLATION` (`disabled_by_provider`) surfaces with full diagnostics for admin,
    --     redacts `disabledMessage` and global `proxy_outcomes` for non-owning members,
    --     takes precedence over disabled config on `POST /health`, and clears via `/health/:id/clear`.
    upstreamMode.set "tos403"
    let tosResp ← postProxy restartedApp chainUnv wallNow
    if tosResp.status != 403 then
      failures := failures.push s!"r8: expected 403 TOS_VIOLATION, got {tosResp.status}"
    let detailTos ← getJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}" wallNow
    let (_, postTos) ← postJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}/health" "{}" wallNow
    if statusOf detailTos != some "disabled_by_provider" ||
       postTos.fieldStr? "status" != some "disabled_by_provider" ||
       postTos.fieldBool? "healthy" != some false then
      failures := failures.push s!"r8: TOS_VIOLATION must surface disabled_by_provider on detail + POST health, got detail={statusOf detailTos} post={renderCompact postTos}"
    -- Non-owning member MUST NOT see raw `SECRET-ORG-EMAIL@private.invalid` or global `proxy_outcomes` sample counts!
    let memListTos := (← getJson restartedApp memberJwt "/api/ai/providers" wallNow).asArr?.getD #[]
    let memListUnv := (memListTos.find? (·.fieldStr? "id" == some acctUnverified)).getD .null
    let memDetailTos ← getJson restartedApp memberJwt s!"/api/ai/providers/{acctUnverified}" wallNow
    let memHealthTos := (← getJson restartedApp memberJwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let memHealthUnv := (memHealthTos.find? (·.fieldStr? "account_id" == some acctUnverified)).getD .null
    let memHealthMain := (memHealthTos.find? (·.fieldStr? "account_id" == some acctMain)).getD .null
    let (_, memPostTos) ← postJson restartedApp memberJwt s!"/api/ai/providers/{acctUnverified}/health" "{}" wallNow
    let (_, memPostMain) ← postJson restartedApp memberJwt s!"/api/ai/providers/{acctMain}/health" "{}" wallNow
    let memLeakRaw := renderCompact (.arr #[memListUnv, memDetailTos, memHealthUnv, memPostTos])
    if (memLeakRaw.splitOn "SECRET-ORG-EMAIL").length > 1 ||
       statusMsgOf memListUnv != "Provider disabled this account" ||
       statusMsgOf memDetailTos != "Provider disabled this account" ||
       memHealthUnv.fieldStr? "disabled_by_provider_message" != some "Provider disabled this account" ||
       memPostTos.fieldStr? "message" != some "Provider disabled this account" then
      failures := failures.push s!"r8: non-owning member must receive redacted disabled_by_provider message, got {memLeakRaw}"
    if memHealthMain.field? "sample_count" != some .null ||
       memPostMain.fieldNat? "sample_count" != some 0 then
      failures := failures.push s!"r8: non-admin member must not see unscoped global proxy_outcomes counts: health={renderCompact memHealthMain} post={renderCompact memPostMain}"
    -- Precedence: `disabled_by_provider` wins over `enabled=false` on `POST /api/ai/providers/:id/health`.
    discard <| upsertAIProvider store {
      id := acctUnverified, providerType := "xai", name := "R8 xAI Unverified", enabled := false,
      apiKey := "sk-r8-unv", baseUrl := "", updatedAt := toString wallNow
    }
    let (_, postTosWhileDisabled) ← postJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}/health" "{}" wallNow
    if postTosWhileDisabled.fieldStr? "status" != some "disabled_by_provider" then
      failures := failures.push s!"r8: disabled_by_provider must take precedence over disabled config on POST /health, got {renderCompact postTosWhileDisabled}"
    let (clrTosSt, _) ← postJson restartedApp jwt s!"/api/model-routing/health/{acctUnverified}/clear" "{}" wallNow
    let detailTosCleared ← getJson restartedApp jwt s!"/api/ai/providers/{acctUnverified}" wallNow
    if clrTosSt != 204 || statusOf detailTosCleared != some "connected" then
      failures := failures.push s!"r8: clear must remove disabled_by_provider, got code={clrTosSt} status={statusOf detailTosCleared}"

    -- (10) `healthTracker? = none` legacy fallback clears `proxy_outcomes` degradation,
    --      `antigravity/recheck` refreshes stale `needs_verification` in `hub.usageEntries`,
    --      and untargeted member login preserves unrelated `TOS_VIOLATION` bans while clearing
    --      shared-pool `provider_auth_health`.
    let legacyApp : CoreAppState := { r8App with healthTracker? := none }
    upstreamMode.set "notfound404"
    discard <| postProxy legacyApp chainMain wallNow
    let (legacyClrSt, _) ← postJson legacyApp jwt s!"/api/model-routing/health/{acctMain}/clear" "{}" wallNow
    let legacyHealthRows := (← getJson legacyApp jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let legacyMainRow := (legacyHealthRows.find? (·.fieldStr? "account_id" == some acctMain)).getD .null
    let (_, legacyMainPost) ← postJson legacyApp jwt s!"/api/ai/providers/{acctMain}/health" "{}" wallNow
    if legacyClrSt != 204 ||
       legacyMainRow.fieldBool? "is_degraded" != some false ||
       legacyMainRow.field? "is_healthy" != some .null ||
       legacyMainRow.field? "sample_count" != some .null ||
       legacyMainPost.field? "healthy" != some .null ||
       legacyMainPost.fieldStr? "status" != some "unverified" then
      failures := failures.push s!"r8: healthTracker?=none clear must clear proxy_outcomes degradation: health={renderCompact legacyMainRow} post={renderCompact legacyMainPost}"

    hub.mu.atomically do
      modify fun s => { s with usageEntries := (s.usageEntries.filter (·.providerId != agUuid)).push {
        providerId := agUuid, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
        payload := .obj #[("status", .str "needs_verification")]
      } }
    let (agRechSt, _) ← postJson r8App jwt s!"/api/ai/providers/{agUuid}/antigravity/recheck" "{}" wallNow
    let agRechHealth := (← getJson r8App jwt "/api/model-routing/health" wallNow).asArr?.getD #[]
    let agRechRow := (agRechHealth.find? (·.fieldStr? "account_id" == some agUuid)).getD .null
    if agRechSt != 200 || agRechRow.fieldBool? "is_degraded" != some false || agRechRow.fieldBool? "is_healthy" != some true then
      failures := failures.push s!"r8: antigravity/recheck must update hub.usageEntries from live probe, got status={agRechSt} row={renderCompact agRechRow}"
    hub.mu.atomically do
      modify fun s => { s with usageEntries := s.usageEntries.filter (·.providerId != agUuid) }

    -- Untargeted member login must preserve an existing TOS-banned Antigravity row while clearing shared-pool auth health.
    upsertTrackerRecs #[{
      accountId := acctMemberAg, slotId := accountSlotId acctMemberAg,
      disabledByProvider := true, disabledMessage := "EXISTING_TOS_BAN"
    }]
    discard <| execParamQuery store.missionsDb
      "INSERT OR REPLACE INTO provider_auth_health(account_key,code,observed_at) VALUES(?1,'auth_unavailable',?2);"
      #[agModelKey, formatEpochIso8601Utc wallNow]
    let agLoginBase := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    let agNewFile := s!"{root}/auth-empty/antigravity-r8-member-new.json"
    let agNewProvId := fileAccountId "antigravity" "antigravity-r8-member-new.json"
    IO.FS.writeFile agNewFile "{\"type\":\"antigravity\",\"email\":\"r8-mem-new@fixture.invalid\",\"access_token\":\"fixture-tok\"}"
    try
      let memLoginSess : CliLoginSession := {
        sessionId := "r8-mem-add", providerSlug := "antigravity", authFileType := "antigravity",
        targetProvId? := none, stateToken := "r8-mem-add-state", authUrl := "fixture", flow := "redirect",
        createdSec := wallNow, beforeFiles := agLoginBase, userId := memberId
      }
      let memLoginSeqBefore ← currentClearSeq tracker
      let memLoginDone ← reconcileCliLoginCompletion hub store root cooldownsRef (some tracker) memLoginSess wallNow
      let authAfterMemLogin ← loadProviderAuthHealthRows store
      let poolAuthFenced ← accountClearedSince tracker agModelKey memLoginSeqBefore .auth
      let poolBanFenced ← accountClearedSince tracker agModelKey memLoginSeqBefore .ban
      if memLoginDone.status != "completed" ||
         !(← lookupAccountHealthRecord tracker acctMemberAg).disabledByProvider ||
         authAfterMemLogin.any (fun (k, _) => k == agModelKey) ||
         !poolAuthFenced || poolBanFenced then
        failures := failures.push s!"r8: untargeted member login must keep existing TOS ban, clear/fence shared-pool auth health, and NOT fence shared-pool bans: status={memLoginDone.status} banned={(← lookupAccountHealthRecord tracker acctMemberAg).disabledByProvider} auth={authAfterMemLogin.map Prod.fst} authFenced={poolAuthFenced} banFenced={poolBanFenced}"
      -- Multi-account routable OAuth pool: if sibling `agUuid` is unprobed while `agNewProvId` is cached `needs_reauth`,
      -- a shared-pool 200 OK must NOT erase `agNewProvId`'s genuine `needs_reauth` cache entry.
      -- The login above started background usage probes (`refreshProviderUsageAsync`); one landing
      -- after the seed below overwrote it about one run in six. Let them finish first.
      let probes ← hub.mu.atomically do return (← get).inFlightUsageTasks
      for (_, _, task) in probes do
        discard <| IO.wait task
      hub.mu.atomically do
        modify fun s => { s with usageEntries := (s.usageEntries.filter (fun e => e.providerId != agUuid && e.providerId != agNewProvId)).push {
          providerId := agNewProvId, fetchedSec := wallNow, fetchedIso := formatEpochIso8601Utc wallNow,
          payload := .obj #[("status", .str "needs_reauth")]
        } }
      clearRequestAuthEvidenceForAccount (some hub) store root agModelKey
      let stillReauth ← loginRejected hub agNewProvId
      if !stillReauth then
        failures := failures.push "r8: shared-pool 200 OK with unprobed healthy sibling must NOT wipe broken sibling's needs_reauth cache"
      hub.mu.atomically do
        modify fun s => { s with usageEntries := s.usageEntries.filter (·.providerId != agNewProvId) }
    finally
      discard <| (IO.FS.removeFile agNewFile).toBaseIO
      discard <| deleteAIProvider store agNewProvId
      discard <| postJson r8App jwt s!"/api/model-routing/health/{acctMemberAg}/clear" "{}" wallNow
  finally
    midFlightHookRef.set (pure ())
    cooldownsRef.set #[]
    hub.mu.atomically do
      modify fun s => { s with usageEntries := s.usageEntries.filter (fun e =>
        e.providerId != acctCustom && e.providerId != acctUnverified && e.providerId != acctAg2 && e.providerId != acctMemberAg) }
    discard <| execParamQuery store.missionsDb "DELETE FROM provider_auth_health;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes WHERE account_id IN (?1,?2,?3,?4,?5,?6);"
      #[acctMain, acctUnverified, acctCustom, acctKeep, acctMemberXai, acctMemberAg]
    for cid in #[chainMain, chainUnv] do
      discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[cid]
    for pid in #[acctMain, acctUnverified, acctCustom, acctKeep, acctAg2, acctMemberXai, acctMemberAg] do
      discard <| deleteAIProvider store pid
    let refreshed ← loadRoutingChainsFromStore store root
    discard <| publishRoutingChainsUpdate app refreshed
  return failures

/-- Row R21 comprehensive contract suite covering ALL 9 requirement IDs:
    - HTTP-08: `/api/model-routing/health` unobserved `unknown`/`null` (never invented healthy/100%),
      caller-scoped observed counters (`total_requests`, `total_successes`, `total_rate_limits`, `total_errors`),
      and Anthropic fractional scaling.
    - HTTP-09: `/api/ai/proxy/health` caller-scoped two-user isolation, all-failure `0.0` rate,
      empty-window `null` rate (never invented `1.0` or `0.99`), windowed `recent_failures`,
      observed latency percentiles + `series`, and 400 invalid-window rejection.
    - HTTP-10: `/api/ai/proxy/timing` 403 multi-user denial (admin & member), 1..1440 minute clamp,
      explicit `unavailable` + `null` quantiles on empty window (never synthetic zeros),
      and observed timing metrics in single-tenant mode.
    - PROV06: usage cache stale-demand (`>= 600s`) synchronous live fetch, `cached_only=true` (detail & bulk),
      explicit error status (never silent `"connected"`), last-good retention across transient errors,
      and `needs_reauth` superseding last-good.
    - PROV07: `/api/ai/usage/summary` two-user isolation, fail-closed empty-subject member scope,
      all 7 query filters (`provider`, `model`, `mission`, `source`, `backend`, `caller_kind`, `api_key`),
      400 invalid-window rejection, and compact mode retention.
    - PROV09: exact `sandboxed_provider_id` + `cli_proxy_auth_file` binding across SQLite & legacy hydration
      with zero cross-account fallback when a sibling file disappears.
    - PROV10: owner-scoped legacy Anthropic OAuth renewal handoff in ordinary usage (`AuthSidecar` fenced
      rotation, double-checked disk reuse, `invalid_grant` dead-letter circuit-breaker, transient 503
      non-revocation, and zero refresh when CLIProxyAPI owns Anthropic).
    - PROV11: CLIProxy login target type validation (400 mismatch), ambiguity rejection (2 new files -> failed),
      email-conflict refusal, durable SQLite binding on targeted reconnect and admin untargeted add.
    - SEC-12: `google_max_concurrency` > `PROXY_GOOGLE_MAX_CONCURRENCY` > default 10 (clamped `1..128`,
      never unbounded 0), coverage of `google`/`gemini`/`antigravity`, live `PUT /api/settings` hot update,
      and per-account slot acquisition isolation. -/
private def r21GetStatusJson (wallNow : UInt64) (a : CoreAppState) (jwt target : String) : IO (Nat × JVal) := do
  let raw := s!"GET {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\n\r\n"
  let .ok req := parseRequest raw.toUTF8 none
    | throw (IO.userError s!"r21 GET {target}: request parse failed")
  let .ok resp ← dispatchCoreRequest a req wallNow
    | throw (IO.userError s!"r21 GET {target}: dispatch failed")
  return (resp.status, (OrbBin.Json.parseBytes resp.body).toOption.getD .null)

private def r21HttpAndUsageTruthContract
    (r21App : CoreAppState) (r21Hub : ProviderRuntimeHub) (r21Tracker : ProviderHealthTracker)
    (r21Cds : IO.Ref (Array AccountCooldown)) (store : CoreStore)
    (root adminJwt memberAJwt memberBJwt memberAId memberBId acctH8 tsRecent tsOld : String)
    (wallNow : UInt64) : IO (Array String) := do
    let mut failures : Array String := #[]
    let getStatusJson := r21GetStatusJson wallNow
    let memberB : UserRecord := { (default : UserRecord) with id := memberBId }
    -- ===== HTTP-08 + HTTP-09 + HTTP-10 =====
    discard <| upsertAIProvider store {
      id := acctH8, providerType := "anthropic", name := "R21 HTTP08 Account",
      enabled := true, apiKey := "sk-r21-fixture", updatedAt := tsRecent
    }
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| execParamQuery store.missionsDb
      "INSERT OR REPLACE INTO missions(id,title,backend,owner_user_id) VALUES('r21-m-a','R21 A','codex',?1),('r21-m-b','R21 B','claudecode',?2);"
      #[memberAId, memberB.id]

    -- HTTP-08 cold/unobserved state: must report account_state="unknown", is_healthy=null, sample_count=null,
    -- remaining_quota_pct=null, total_requests=null (never invented "healthy", 100%, or 0!).
    let (h8ColdSt, h8ColdDoc) ← getStatusJson r21App adminJwt "/api/model-routing/health"
    let h8ColdRow := ((h8ColdDoc.asArr?.getD #[]).find? (·.fieldStr? "account_id" == some acctH8)).getD .null
    if h8ColdSt != 200 ||
       h8ColdRow.fieldStr? "account_state" != some "unknown" ||
       h8ColdRow.field? "is_healthy" != some .null ||
       h8ColdRow.field? "sample_count" != some .null ||
       h8ColdRow.field? "remaining_quota_pct" != some .null ||
       h8ColdRow.field? "total_requests" != some .null ||
       h8ColdRow.field? "total_successes" != some .null ||
       h8ColdRow.field? "total_rate_limits" != some .null ||
       h8ColdRow.field? "total_errors" != some .null then
      failures := failures.push s!"R21 HTTP-08 cold unobserved row must not invent healthy/100%/0: {renderCompact h8ColdRow}"

    -- HTTP-09 cold/empty window: success_rate MUST be null (never 1.0 or 0.99!).
    let (h9EmptySt, h9EmptyDoc) ← getStatusJson r21App memberAJwt "/api/ai/proxy/health?window=1h"
    let h9EmptyTot := h9EmptyDoc.fieldOrNull "totals"
    if h9EmptySt != 200 ||
       h9EmptyTot.fieldNat? "requests" != some 0 ||
       h9EmptyTot.field? "success_rate" != some .null then
      failures := failures.push s!"R21 HTTP-09 empty window must return success_rate=null (not 1.0/0.99), got {renderCompact h9EmptyTot}"

    -- HTTP-09 invalid window rejection (400).
    for badWin in #["bogus", "0h", "-5d"] do
      let (badSt, _) ← getStatusJson r21App adminJwt s!"/api/ai/proxy/health?window={badWin}"
      if badSt != 400 then
        failures := failures.push s!"R21 HTTP-09 invalid window `{badWin}` expected 400, got {badSt}"

    -- HTTP-10: multi-user denial (403 for BOTH admin and member over HTTP when >1 active user exists;
    -- explicit single-tenant legacy-unscoped callers receive 200).
    let (t10AdmSt, _) ← getStatusJson r21App adminJwt "/api/ai/proxy/timing"
    let (t10MemSt, _) ← getStatusJson r21App memberAJwt "/api/ai/proxy/timing"
    let some (t10LegSt, _, _) ← dispatchProviderAndAiRoute r21Hub store root 3000 none r21Cds
        "GET" "/api/ai/proxy/timing" "/api/ai/proxy/timing?minutes=60" ByteArray.empty "" false true (some r21Tracker)
      | throw (IO.userError "r21: multi-user timing dispatch missing")
    if t10AdmSt != 403 || t10MemSt != 403 || t10LegSt != 200 then
      failures := failures.push s!"R21 HTTP-10 multi-user timing must return 403 for admin ({t10AdmSt}) and member ({t10MemSt}), 200 for legacy ({t10LegSt})"

    -- Seed two-user `proxy_outcomes` dataset:
    --   memberA: 3 recent failures (incl. one 429 on acctH8) + 1 old failure (48h ago, outside 1h window!)
    --   memberB: 2 recent successes (`ok` 200, ttft=120/240, total=400/800)
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,account_id,model,status,http_status,retries,ttft_ms,total_ms,fallback_depth,stream,superseded,mission_id,owner_user_id) VALUES" ++
       "(?1,'chain-a','anthropic',?3,'claude-sonnet-4-5','rate_limited_or_quota',429,1,0,350,0,0,0,'r21-m-a',?4)," ++
       "(?1,'chain-a','anthropic',?3,'claude-sonnet-4-5','error',502,0,0,500,0,0,0,'r21-m-a',?4)," ++
       "(?1,'chain-a','anthropic',?3,'claude-sonnet-4-5','error',500,0,0,600,0,0,0,'r21-m-a',?4)," ++
       "(?2,'chain-a','anthropic',?3,'claude-sonnet-4-5','error',503,0,0,700,0,0,0,'r21-m-a',?4)," ++
       "(?1,'chain-b','openai','r21-openai-b','gpt-5','ok',200,0,120,400,0,1,0,'r21-m-b',?5)," ++
       "(?1,'chain-b','openai','r21-openai-b','gpt-5','ok',200,0,240,800,0,1,0,'r21-m-b',?5);")
      #[tsRecent, tsOld, acctH8, memberAId, memberB.id]

    -- HTTP-08 caller-scoped counters: memberA sees own 4 outcomes on acctH8 (1 rate limit, 4 errors, degraded);
    -- memberB sees null counters / unknown state on acctH8 (zero cross-user leakage!).
    let (_, h8MemADoc) ← getStatusJson r21App memberAJwt "/api/model-routing/health"
    let (_, h8MemBDoc) ← getStatusJson r21App memberBJwt "/api/model-routing/health"
    let h8RowA := ((h8MemADoc.asArr?.getD #[]).find? (·.fieldStr? "account_id" == some acctH8)).getD .null
    let h8RowB := ((h8MemBDoc.asArr?.getD #[]).find? (·.fieldStr? "account_id" == some acctH8)).getD .null
    if h8RowA.fieldNat? "total_requests" != some 4 ||
       h8RowA.fieldNat? "total_successes" != some 0 ||
       h8RowA.fieldNat? "total_rate_limits" != some 1 ||
       h8RowA.fieldNat? "total_errors" != some 4 ||
       h8RowA.fieldBool? "is_healthy" != some false ||
       h8RowA.fieldStr? "account_state" != some "degraded" then
      failures := failures.push s!"R21 HTTP-08 memberA caller-scoped health counters wrong: {renderCompact h8RowA}"
    if h8RowB.field? "total_requests" != some .null ||
       h8RowB.field? "sample_count" != some .null ||
       h8RowB.field? "is_healthy" != some .null ||
       h8RowB.fieldStr? "account_state" != some "unknown" then
      failures := failures.push s!"R21 HTTP-08 memberB leaked memberA outcomes: {renderCompact h8RowB}"

    -- Also insert a superseded=1 row (must be excluded from active counts/rates/timing, reported in totals.superseded)
    -- and a 0ms ok row for memberB (must NOT be dropped as unobserved!).
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,account_id,model,status,http_status,retries,ttft_ms,total_ms,fallback_depth,stream,superseded,mission_id,owner_user_id) VALUES" ++
       "(?1,'chain-b','openai','r21-openai-b','gpt-5','ok',200,0,0,0,0,0,0,'r21-m-b',?2)," ++
       "(?1,'chain-b','openai','r21-openai-b','gpt-5','error',502,0,NULL,9999,0,0,1,'r21-m-b',?2);")
      #[tsRecent, memberB.id]
    -- HTTP-09 two-user reliability isolation, all-failure 0.0 rate, windowed recent_failures,
    -- ok-only latency quantiles, 0ms preservation, superseded exclusion, & series!
    let (_, h9A) ← getStatusJson r21App memberAJwt "/api/ai/proxy/health?window=1h"
    let (_, h9B) ← getStatusJson r21App memberBJwt "/api/ai/proxy/health?window=1h"
    let h9ATot := h9A.fieldOrNull "totals"
    let h9BTot := h9B.fieldOrNull "totals"
    let h9AFails := (h9A.fieldArr? "recent_failures").getD #[]
    let h9BFails := (h9B.fieldArr? "recent_failures").getD #[]
    if h9ATot.fieldNat? "requests" != some 3 ||
       h9ATot.fieldNat? "ok" != some 0 ||
       h9ATot.fieldNat? "failed" != some 3 ||
       h9ATot.field? "success_rate" != some (.num "0.0") ||
       (h9ATot.fieldOrNull "total_ms").fieldNat? "samples" != some 0 ||
       h9AFails.size != 3 ||
       ((renderCompact h9A).splitOn "chain-b").length > 1 then
      failures := failures.push s!"R21 HTTP-09 memberA all-failure/ok-only-latency/windowed/scoped check failed: {renderCompact h9A}"
    if h9BTot.fieldNat? "requests" != some 3 ||
       h9BTot.fieldNat? "ok" != some 3 ||
       h9BTot.fieldNat? "superseded" != some 1 ||
       h9BTot.field? "success_rate" != some (.num "1.0") ||
       (h9BTot.fieldOrNull "ttft_ms").fieldNat? "samples" != some 3 ||
       (h9BTot.fieldOrNull "total_ms").fieldNat? "samples" != some 3 ||
       h9BTot.fieldNat? "ttft_p50_ms" != some 120 ||
       h9BTot.fieldNat? "latency_p95_ms" != some 800 ||
       !h9BFails.isEmpty ||
       ((h9B.fieldArr? "series").getD #[]).size != 12 ||
       ((renderCompact h9B).splitOn "chain-a").length > 1 then
      failures := failures.push s!"R21 HTTP-09 memberB 0ms/superseded/scoped check failed: {renderCompact h9B}"

    -- End-to-end `/v1/chat/completions` through `dispatchCoreRequest` verifies live `ttft_ms` & `total_ms`
    -- recording in `proxy_outcomes` AND direct member `owner_user_id` attribution in `proxy_usage`!
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
    let e2eChain : RoutingChain := {
      id := "r21-e2e-chain"
      name := "R21 E2E"
      targets := #[{
        provider := "openai", modelId := "gpt-5-e2e", accountId := "r21-e2e-acct",
        baseUrl := "https://api.openai.com/v1", apiKey := "sk-e2e"
      }]
    }
    let e2eChainsRef ← IO.mkRef #[e2eChain]
    let e2eApp : CoreAppState := {
      r21App with
      chainsRef := e2eChainsRef
      proxyMockTransport? := some fun _ =>
        pure (.ok {
          status := 200,
          headers := #[("content-type", "application/json")],
          body := "{\"id\":\"chatcmpl-r21\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}],\"usage\":{\"prompt_tokens\":17,\"completion_tokens\":9}}".toUTF8
        })
    }
    let e2eReqBody := "{\"model\":\"r21-e2e-chain\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}"
    let (e2eSt, _) ← postJson e2eApp memberAJwt "/v1/chat/completions" e2eReqBody wallNow
    let (_, e2eH9A) ← getStatusJson e2eApp memberAJwt "/api/ai/proxy/health?window=1h"
    let (_, e2eH9B) ← getStatusJson e2eApp memberBJwt "/api/ai/proxy/health?window=1h"
    let (_, e2eUsageA) ← getStatusJson e2eApp memberAJwt "/api/ai/usage/summary?window=1h"
    let (_, e2eUsageB) ← getStatusJson e2eApp memberBJwt "/api/ai/usage/summary?window=1h"
    if e2eSt != 200 ||
       ((e2eH9A.fieldOrNull "totals").fieldOrNull "ttft_ms").fieldNat? "samples" != some 1 ||
       ((e2eH9A.fieldOrNull "totals").fieldOrNull "total_ms").fieldNat? "samples" != some 1 ||
       (e2eH9B.fieldOrNull "totals").fieldNat? "requests" != some 0 ||
       (e2eUsageA.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (e2eUsageB.fieldOrNull "totals").fieldNat? "requests" != some 0 then
      failures := failures.push s!"R21 E2E /v1/chat/completions ttft_ms/total_ms/owner_user_id check failed: st={e2eSt} h9A={renderCompact e2eH9A} uA={renderCompact e2eUsageA}"
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]

    -- ===== PROV06: Stale-demand >=600s, bulk cached_only, explicit error, last-good retention =====
    let p6Calls ← IO.mkRef (0 : Nat)
    let p6Mode ← IO.mkRef "ok"
    let p6BaseHub ← newProviderRuntimeHub
    let p6Hub : ProviderRuntimeHub := {
      p6BaseHub with
      usageProbe? := some fun _ => do
        p6Calls.modify (· + 1)
        match ← p6Mode.get with
        | "ok" => pure (.obj #[("status", .str "connected"), ("usage_percent", JVal.nat 42), ("status_code", JVal.nat 200)])
        | "ok2" => pure (.obj #[("status", .str "connected"), ("usage_percent", JVal.nat 55), ("status_code", JVal.nat 200)])
        | "err" => pure (.obj #[("status", .str "error"), ("error", .str "upstream 503")])
        | _ => pure (.obj #[("status", .str "needs_reauth"), ("error", .str "401 revoked")])
    }
    let p6App : CoreAppState := { r21App with providerHub? := some p6Hub }
    -- Seed a 700s-old stale entry for acctH8.
    let staleSec := wallNow - 700
    let staleIso := formatEpochIso8601Utc staleSec
    p6Hub.mu.atomically do
      modify fun s => { s with usageEntries := #[{
        providerId := acctH8, fetchedSec := staleSec, fetchedIso := staleIso,
        lastAttemptSec := staleSec, lastSuccessSec? := some staleSec, lastSuccessIso? := some staleIso,
        payload := .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 42), ("status_code", JVal.nat 200)]
      }] }
    -- cached_only=true (detail AND bulk) MUST NOT invoke live probe!
    let (_, p6CachedOnly) ← getStatusJson p6App adminJwt s!"/api/ai/providers/{acctH8}/usage?cached_only=true"
    let (_, p6BulkCached) ← getStatusJson p6App adminJwt "/api/ai/providers/usage?cached_only=true"
    if (← p6Calls.get) != 0 ||
       p6CachedOnly.fieldBool? "stale" != some true ||
       p6CachedOnly.fieldNat? "usage_percent" != some 42 ||
       ((p6BulkCached.fieldOrNull "entries").fieldOrNull acctH8).fieldNat? "usage_percent" != some 42 then
      failures := failures.push s!"R21 PROV06 cached_only triggered probe or lost stale data: calls={← p6Calls.get} detail={renderCompact p6CachedOnly}"
    -- Ordinary demand on >=600s stale entry MUST wait for synchronous live fetch!
    p6Mode.set "ok2"
    let (_, p6Refreshed) ← getStatusJson p6App adminJwt s!"/api/ai/providers/{acctH8}/usage"
    if (← p6Calls.get) != 1 || p6Refreshed.fieldNat? "usage_percent" != some 55 then
      failures := failures.push s!"R21 PROV06 >=600s ordinary demand must wait for live fetch: calls={← p6Calls.get} resp={renderCompact p6Refreshed}"
    -- Transient failure on forced refresh MUST retain last-good (55%) + expose last_success_at & last_error!
    p6Mode.set "err"
    let (_, p6Retained) ← getStatusJson p6App adminJwt s!"/api/ai/providers/{acctH8}/usage?force=true"
    if p6Retained.fieldStr? "status" != some "connected" ||
       p6Retained.fieldNat? "usage_percent" != some 55 ||
       (p6Retained.fieldStr? "last_success_at").isNone ||
       p6Retained.fieldStr? "last_error" != some "upstream 503" then
      failures := failures.push s!"R21 PROV06 transient error must retain last-good + last_error/last_success_at: {renderCompact p6Retained}"
    -- Permanent needs_reauth MUST supersede last-good!
    p6Mode.set "reauth"
    let (_, p6Reauth) ← getStatusJson p6App adminJwt s!"/api/ai/providers/{acctH8}/usage?force=true"
    if p6Reauth.fieldStr? "status" != some "needs_reauth" then
      failures := failures.push s!"R21 PROV06 needs_reauth must supersede last-good: {renderCompact p6Reauth}"
    -- Stale >=600s transient failure must NOT stampede on immediate subsequent ordinary GETs!
    p6Hub.mu.atomically do
      modify fun s => { s with usageEntries := #[{
        providerId := acctH8, fetchedSec := staleSec, fetchedIso := staleIso,
        lastAttemptSec := staleSec, lastSuccessSec? := some staleSec, lastSuccessIso? := some staleIso,
        payload := .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 42), ("status_code", JVal.nat 200)]
      }] }
    p6Calls.set 0
    p6Mode.set "err"
    let (_, p6StaleErr1) ← getStatusJson p6App adminJwt s!"/api/ai/providers/{acctH8}/usage"
    let (_, p6StaleErr2) ← getStatusJson p6App adminJwt s!"/api/ai/providers/{acctH8}/usage"
    if (← p6Calls.get) != 1 ||
       p6StaleErr1.fieldStr? "status" != some "connected" ||
       p6StaleErr2.fieldStr? "status" != some "connected" ||
       p6StaleErr2.fieldBool? "stale" != some true ||
       p6StaleErr2.fieldStr? "last_error" != some "upstream 503" then
      failures := failures.push s!"R21 PROV06 stale >=600s transient failure stampede guard failed: calls={← p6Calls.get} r2={renderCompact p6StaleErr2}"
    -- POST /api/ai/providers/:id/antigravity/recheck must return retained last-good + last_error on transient error!
    let p6AgId := "r21-p6-ag-recheck"
    discard <| upsertAIProvider store {
      id := p6AgId, providerType := "antigravity", name := "R21 AG Recheck", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := tsRecent
    }
    p6Hub.mu.atomically do
      modify fun s => { s with usageEntries := s.usageEntries.push {
        providerId := p6AgId, fetchedSec := wallNow - 30, fetchedIso := tsRecent,
        lastAttemptSec := wallNow - 30, lastSuccessSec? := some (wallNow - 30), lastSuccessIso? := some tsRecent,
        payload := .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 33), ("status_code", JVal.nat 200)]
      } }
    p6Mode.set "err"
    let (agRecSt, agRecDoc) ← postJson p6App adminJwt s!"/api/ai/providers/{p6AgId}/antigravity/recheck" "{}" wallNow
    if agRecSt != 200 ||
       agRecDoc.fieldStr? "status" != some "connected" ||
       agRecDoc.fieldNat? "usage_percent" != some 33 ||
       agRecDoc.fieldStr? "last_error" != some "upstream 503" then
      failures := failures.push s!"R21 PROV06 antigravity/recheck must return retained last-good + last_error on transient error: st={agRecSt} doc={renderCompact agRecDoc}"
    discard <| deleteAIProvider store p6AgId
    -- Explicit errors across adapters must NEVER silently fall through to "connected"!
    let errKimi ← fetchLiveProviderUsage
      { (default : HydratedProvider) with providerType := "kimi", hasOAuth := true, oauthToken := "tok" }
      (fun _ _ _ _ _ _ _ => pure (.ok (500, "boom", none)))
    let errMoonshot ← fetchLiveProviderUsage
      { (default : HydratedProvider) with providerType := "kimi", hasApiKey := true, apiKey := "sk-moon" }
      (fun _ _ _ _ _ _ _ => pure (.ok (502, "bad gw", none)))
    let errZaiBadJson ← fetchLiveProviderUsage
      { (default : HydratedProvider) with providerType := "zai", hasApiKey := true, apiKey := "sk-zai" }
      (fun _ _ _ _ _ _ _ => pure (.ok (200, "not-json", none)))
    let errOpenai302 ← fetchLiveProviderUsage
      { (default : HydratedProvider) with providerType := "openai", hasApiKey := true, apiKey := "sk-oa" }
      (fun _ _ _ _ _ _ _ => pure (.ok (200, "", none)))
      none
      (some fun _ _ _ _ _ _ => pure (.ok { status := 302, headers := #[], body := ByteArray.empty }))
    let errAnthropicNoWin ← fetchLiveProviderUsage
      { (default : HydratedProvider) with providerType := "anthropic", hasOAuth := true, oauthToken := "oa-tok" }
      (fun _ _ _ _ _ _ _ => pure (.ok (503, "down", none)))
      none
      (some fun _ _ _ _ _ _ => pure (.ok { status := 200, headers := #[], body := "{}".toUTF8 }))
    if errKimi.fieldStr? "status" != some "error" ||
       errMoonshot.fieldStr? "status" != some "error" ||
       errZaiBadJson.fieldStr? "status" != some "error" ||
       errOpenai302.fieldStr? "status" != some "error" ||
       errAnthropicNoWin.fieldStr? "status" != some "error" then
      failures := failures.push s!"R21 PROV06 adapter failure fell through to connected: kimi={renderCompact errKimi} moon={renderCompact errMoonshot} zai={renderCompact errZaiBadJson} oa302={renderCompact errOpenai302} anth={renderCompact errAnthropicNoWin}"

    -- ===== PROV07: Two-user usage summary isolation, fail-closed empty caller, native harness source, by_backend, all 7 filters, %00 safety, 400 window =====
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
    discard <| execParamQuery store.missionsDb
      ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cache_creation_tokens,cache_read_tokens,cost_cents,provider,account_id,api_key_id,api_key_name,mission_id,caller_kind,purpose,reasoning_tokens,account_bound,owner_user_id) VALUES" ++
       "(?1,'gpt-5',100,50,0,0,10,'openai','acct-oa','key-1','k1','r21-m-a','mission','turn',0,1,?2)," ++
       "(?1,'claude-sonnet-4-5',200,80,0,0,20,'anthropic','acct-an','key-2','k2','r21-m-a','subagent','turn',0,1,?2)," ++
       "(?1,'gemini-4-neon',300,90,0,0,30,'antigravity','native:antigravity','key-3','k3','r21-m-b','mission','turn',0,1,?3);")
      #[tsRecent, memberAId, memberB.id]
    let (uBadSt, _) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=not-a-window"
    let (uZeroSt, _) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=0d"
    if uBadSt != 400 || uZeroSt != 400 then
      failures := failures.push s!"R21 PROV07 invalid windows expected 400, got {uBadSt}/{uZeroSt}"
    let (_, uA) ← getStatusJson r21App memberAJwt "/api/ai/usage/summary?window=24h"
    let (_, uB) ← getStatusJson r21App memberBJwt "/api/ai/usage/summary?window=24h"
    if (uA.fieldOrNull "totals").fieldNat? "requests" != some 2 ||
       ((renderCompact uA).splitOn "r21-m-b").length > 1 ||
       (uB.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       ((renderCompact uB).splitOn "r21-m-a").length > 1 then
      failures := failures.push s!"R21 PROV07 two-user summary isolation failed: A={renderCompact uA} B={renderCompact uB}"
    -- Fail-closed non-admin with empty callerUserId must return 0 rows!
    match ← buildAiUsageSummaryJson store #[("window", "24h")] "" false with
    | .ok emptyCallerSum =>
      if (emptyCallerSum.fieldOrNull "totals").fieldNat? "requests" != some 0 then
        failures := failures.push s!"R21 PROV07 empty-userId non-admin must fail closed with 0 requests: {renderCompact emptyCallerSum}"
    | .error (_, e) => failures := failures.push s!"R21 PROV07 empty-userId summary errored: {e}"
    -- Query filters: provider, model, caller_kind, mission, source=harness & router, backend, api_key, by_backend, and %00/quote safety!
    let (_, uAllAdmin) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h"
    let (_, uProvOa) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&provider=OPENAI"
    let (_, uMdl) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&model=claude-sonnet-4-5"
    let (_, uCaller) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&caller_kind=subagent"
    let (_, uSrcHarness) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&source=harness"
    let (_, uSrcRouter) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&source=router"
    let (_, uBackend) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&backend=claudecode"
    let (_, uApiKey) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&api_key=key-1,key-3"
    let (uNulSt, uNulDoc) ← getStatusJson r21App adminJwt "/api/ai/usage/summary?window=24h&provider=foo'bar%00baz"
    let allBySource := (uAllAdmin.fieldArr? "by_source").getD #[]
    let allByBackend := (uAllAdmin.fieldArr? "by_backend").getD #[]
    if (uProvOa.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (uMdl.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (uCaller.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (uSrcHarness.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (uSrcRouter.fieldOrNull "totals").fieldNat? "requests" != some 2 ||
       (uBackend.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (uApiKey.fieldOrNull "totals").fieldNat? "requests" != some 2 ||
       !(allBySource.any (fun s => s.fieldStr? "key" == some "harness" && s.fieldNat? "requests" == some 1)) ||
       !(allByBackend.any (fun b => b.fieldStr? "key" == some "claudecode" && b.fieldNat? "requests" == some 1)) ||
       uNulSt != 200 || (uNulDoc.fieldOrNull "totals").fieldNat? "requests" != some 0 then
      failures := failures.push s!"R21 PROV07 query filters/harness/by_backend/nul failed: srcH={renderCompact (uSrcHarness.fieldOrNull "totals")} srcR={renderCompact (uSrcRouter.fieldOrNull "totals")} bySrc={renderCompact (.arr allBySource)} byBk={renderCompact (.arr allByBackend)} nulSt={uNulSt}"
    return failures

private def r21CredentialAndConcurrencyContract
    (r21App : CoreAppState) (r21Hub : ProviderRuntimeHub) (r21Tracker : ProviderHealthTracker)
    (r21Cds : IO.Ref (Array AccountCooldown)) (store : CoreStore)
    (root adminJwt memberAId acctH8 tsRecent : String) (wallNow : UInt64) : IO (Array String) := do
    let mut failures : Array String := #[]
    let getStatusJson := r21GetStatusJson wallNow
    -- ===== PROV09: Exact sandboxed_provider_id + cli_proxy_auth_file binding (SQLite & legacy) =====
    let p9UuidA := "21000000-0000-4000-8000-000000000001"
    let p9UuidB := "21000000-0000-4000-8000-000000000002"
    let p9LegUuid := "21000000-0000-4000-8000-000000000003"
    let p9FileA := s!"{root}/auth-empty/claude-p9-a.json"
    let p9FileB := s!"{root}/auth-empty/claude-p9-b.json"
    let p9FileLeg := s!"{root}/auth-empty/kimi-p9-leg.json"
    IO.FS.writeFile p9FileA s!"\{\"type\":\"claude\",\"email\":\"p9-a@fixture.invalid\",\"access_token\":\"tok-p9-a\",\"sandboxed_provider_id\":\"{p9UuidA}\"}"
    IO.FS.writeFile p9FileB "{\"type\":\"claude\",\"email\":\"p9-b@fixture.invalid\",\"access_token\":\"tok-p9-b\"}"
    IO.FS.writeFile p9FileLeg s!"\{\"type\":\"kimi\",\"email\":\"p9-leg@fixture.invalid\",\"access_token\":\"tok-p9-leg\",\"sandboxed_provider_id\":\"{p9LegUuid}\"}"
    discard <| upsertAIProvider store {
      id := p9UuidA, providerType := "anthropic", name := "P9 A", enabled := true,
      apiKey := "cli-proxy-managed", updatedAt := tsRecent
    }
    discard <| upsertAIProvider store {
      id := p9UuidB, providerType := "anthropic", name := "P9 B", enabled := true,
      apiKey := "cli-proxy-managed", cliProxyAuthFile := "claude-p9-b.json", accountEmail := "p9-b@fixture.invalid",
      updatedAt := tsRecent
    }
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
      s!"[\{\"id\":\"{p9LegUuid}\",\"name\":\"P9 Legacy Kimi\",\"provider_type\":\"kimi\",\"enabled\":true}]"
    let p9Hps1 ← loadHydratedProviders store root
    let p9A1 := p9Hps1.find? (·.id == p9UuidA)
    let p9B1 := p9Hps1.find? (·.id == p9UuidB)
    let p9L1 := p9Hps1.find? (·.id == p9LegUuid)
    if p9A1.map (·.oauthToken) != some "tok-p9-a" ||
       p9B1.map (·.oauthToken) != some "tok-p9-b" ||
       p9L1.map (·.oauthToken) != some "tok-p9-leg" then
      failures := failures.push s!"R21 PROV09 exact sandboxed_provider_id/file binding failed: A={p9A1.map (·.oauthToken)} B={p9B1.map (·.oauthToken)} L={p9L1.map (·.oauthToken)}"
    -- Remove B's auth file: B MUST NOT fall back to A's token!
    IO.FS.removeFile p9FileB
    let p9Hps2 ← loadHydratedProviders store root
    let p9B2 := p9Hps2.find? (·.id == p9UuidB)
    if p9B2.map (·.oauthToken) != some "" then
      failures := failures.push s!"R21 PROV09 missing explicit binding must never borrow sibling token, got {p9B2.map (·.oauthToken)}"
    -- Reconnected untargeted admin row (id = fileAccountId firstFile) with explicit cli_proxy_auth_file=secondFile
    -- MUST still resolve secondFile even when firstFile remains on disk (includeDisabledForAll := true) AND
    -- email-less sidecar files must match when bound explicitly!
    let p9FirstFile := s!"{root}/auth-empty/claude-p9-first.json"
    let p9SecondFile := s!"{root}/auth-empty/claude-p9-second.json"
    IO.FS.writeFile p9FirstFile "{\"type\":\"claude\",\"email\":\"reconn@fixture.invalid\",\"access_token\":\"tok-old-1\",\"disabled\":true}"
    IO.FS.writeFile p9SecondFile "{\"type\":\"claude\",\"access_token\":\"tok-new-2\"}"
    let p9ReconnId := fileAccountId "anthropic" "claude-p9-first.json"
    discard <| upsertAIProvider store {
      id := p9ReconnId, providerType := "anthropic", name := "P9 Reconnected", enabled := true,
      apiKey := "cli-proxy-managed", cliProxyAuthFile := "claude-p9-second.json",
      accountEmail := "reconn@fixture.invalid", updatedAt := tsRecent
    }
    let p9MemId := fileAccountId "anthropic" "claude-p9-first.json" ++ "-mem"
    let p9MemFile := s!"{root}/auth-empty/claude-p9-mem2.json"
    IO.FS.writeFile p9MemFile "{\"type\":\"claude\",\"email\":\"mem@fixture.invalid\",\"access_token\":\"tok-mem-2\"}"
    discard <| upsertAIProvider store {
      id := p9MemId, providerType := "anthropic", name := "P9 Member Reconn", enabled := true,
      apiKey := "cli-proxy-managed", createdByUserId := memberAId,
      cliProxyAuthFile := "claude-p9-mem2.json", accountEmail := "mem@fixture.invalid", updatedAt := tsRecent
    }
    let p9Hps3 ← loadHydratedProviders store root (includeDisabledForAll := true)
    let p9ReconnHit := p9Hps3.find? (·.id == p9ReconnId)
    let p9MemHit := p9Hps3.find? (·.id == p9MemId)
    if p9ReconnHit.map (·.oauthToken) != some "tok-new-2" ||
       p9ReconnHit.map (·.boundOauthFile) != some "claude-p9-second.json" ||
       p9MemHit.map (·.oauthToken) != some "tok-mem-2" ||
       p9MemHit.map (·.boundOauthFile) != some "claude-p9-mem2.json" then
      failures := failures.push s!"R21 PROV09 reconnect precedence/email-less/member hydration failed: reconn={p9ReconnHit.map (·.oauthToken)}/{p9ReconnHit.map (·.boundOauthFile)} mem={p9MemHit.map (·.oauthToken)}/{p9MemHit.map (·.boundOauthFile)}"
    IO.FS.removeFile p9FirstFile
    IO.FS.removeFile p9SecondFile
    IO.FS.removeFile p9MemFile
    IO.FS.removeFile p9FileA
    IO.FS.removeFile p9FileLeg
    discard <| deleteAIProvider store p9UuidA
    discard <| deleteAIProvider store p9UuidB
    discard <| deleteAIProvider store p9ReconnId
    discard <| deleteAIProvider store p9MemId

    -- ===== PROV10: Owner-scoped legacy Anthropic OAuth renewal handoff in ordinary usage =====
    let p10Id := "21000000-0000-4000-8000-000000000010"
    let expiredMs : UInt64 := (wallNow - 60) * 1000
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
      s!"[\{\"id\":\"{p10Id}\",\"name\":\"Legacy Anthropic\",\"provider_type\":\"anthropic\",\"enabled\":true,\"account_email\":\"legacy@fixture.invalid\",\"oauth\":\{\"access_token\":\"old-expired-access\",\"refresh_token\":\"old-refresh-tok\",\"expires_at\":{expiredMs}}}]"
    -- (a) CLIProxy ownership active (`CLI_PROXY_MANAGEMENT_KEY` set, default mode): Core MUST NOT refresh!
    unsetenvVar "SANDBOXED_OAUTH_OWNER"
    unsetenvVar "CLAUDE_CODE_DISABLE_CLI_PROXY"
    setenvVar "CLI_PROXY_MANAGEMENT_KEY" "fixture-mgmt-owner"
    let p10Calls ← IO.mkRef (#[] : Array String)
    let p10RawMode ← IO.mkRef "rotate"
    let p10BaseHub ← newProviderRuntimeHub
    let p10Hub : ProviderRuntimeHub := {
      p10BaseHub with
      usageHttp := fun _ _ _ _ _ _ _ => pure (.ok (404, "", none))
      rawUsageHttp? := some fun method url hdrs _ _ _ => do
        p10Calls.modify (·.push s!"{method} {url}")
        if url == "https://console.anthropic.com/v1/oauth/token" then
          match ← p10RawMode.get with
          | "rotate" =>
            return .ok { status := 200, headers := #[], body := "{\"access_token\":\"rotated-access-2\",\"refresh_token\":\"rotated-refresh-2\",\"expires_in\":3600}".toUTF8 }
          | "transient503" =>
            return .ok { status := 503, headers := #[], body := "{\"error\":\"temporarily_unavailable\"}".toUTF8 }
          | _ =>
            return .ok { status := 400, headers := #[], body := "{\"error\":\"invalid_grant\",\"error_description\":\"Refresh token revoked\"}".toUTF8 }
        else if url == "https://api.anthropic.com/v1/messages" then
          let authHdr := (hdrs.find? (fun (k, _) => k.toLower == "authorization")).map Prod.snd |>.getD ""
          if authHdr == "Bearer rotated-access-2" then
            return .ok { status := 200, headers := #[("anthropic-ratelimit-unified-5h-utilization", "0.4")], body := "{}".toUTF8 }
          else
            return .ok { status := 401, headers := #[], body := "{\"error\":\"unauthorized\"}".toUTF8 }
        else
          return .error "unexpected_url"
    }
    let p10App : CoreAppState := { r21App with providerHub? := some p10Hub }
    let (_, p10ProxyOwned) ← getStatusJson p10App adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    if (← p10Calls.get).any (fun c => (c.splitOn "/v1/oauth/token").length > 1) ||
       p10ProxyOwned.fieldStr? "status" != some "needs_reauth" then
      failures := failures.push s!"R21 PROV10 CLIProxy-owned login must NEVER trigger Core OAuth refresh: calls={← p10Calls.get} resp={renderCompact p10ProxyOwned}"
    -- (b) Legacy Core-owned (`SANDBOXED_OAUTH_OWNER=legacy`): ordinary usage MUST renew BEFORE reading usage,
    --     persist rotated tokens to ai_providers.json, and succeed with 40% used / 60% remaining!
    setenvVar "SANDBOXED_OAUTH_OWNER" "legacy"
    p10Calls.set #[]
    p10RawMode.set "rotate"
    let (_, p10Renewed) ← getStatusJson p10App adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    let callsAfterRenew ← p10Calls.get
    let persistedRaw ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
    let optWins := ((p10Renewed.fieldOrNull "optimize").fieldArr? "windows").getD #[]
    if callsAfterRenew != #["POST https://console.anthropic.com/v1/oauth/token", "POST https://api.anthropic.com/v1/messages"] ||
       p10Renewed.fieldStr? "status" != some "connected" ||
       (optWins[0]?.bind (·.fieldNat? "pct_remaining")) != some 60 ||
       (persistedRaw.splitOn "rotated-refresh-2").length ≤ 1 then
      failures := failures.push s!"R21 PROV10 legacy Core-owned Anthropic renewal failed: calls={callsAfterRenew} resp={renderCompact p10Renewed}"
    -- (c) Double-checked disk reuse: passing a stale HydratedProvider when ai_providers.json already holds
    --     the fresh rotated token MUST reuse it with ZERO OAuth endpoint calls!
    p10Calls.set #[]
    let staleHp : HydratedProvider := {
      (default : HydratedProvider) with
      id := p10Id, providerType := "anthropic", name := "Legacy Anthropic",
      hasOAuth := true, oauthToken := "old-expired-access", oauthRefreshToken := "old-refresh-tok",
      oauthExpiresAtMs? := some expiredMs, oauthFromSidecar := false
    }
    match ← refreshLegacyAnthropicOAuthIfNeeded p10Hub store root staleHp wallNow with
    | .ok reused =>
      if reused.oauthToken != "rotated-access-2" || !(← p10Calls.get).isEmpty then
        failures := failures.push s!"R21 PROV10 double-check reuse failed: tok={reused.oauthToken} calls={← p10Calls.get}"
    | .error e => failures := failures.push s!"R21 PROV10 double-check reuse errored: {e}"
    -- (d) Transient 503 on refresh must NOT downgrade to needs_reauth or revoke the refresh token:
    --     (i) when a prior good usage snapshot exists, PROV06 retains last-good + records last_error;
    --     (ii) when no prior good usage snapshot exists, status is "error" (never "needs_reauth").
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
      s!"[\{\"id\":\"{p10Id}\",\"name\":\"Legacy Anthropic\",\"provider_type\":\"anthropic\",\"enabled\":true,\"oauth\":\{\"access_token\":\"old-2\",\"refresh_token\":\"rt-transient\",\"expires_at\":{expiredMs}}}]"
    p10Calls.set #[]
    p10RawMode.set "transient503"
    let (_, p10TransCached) ← getStatusJson p10App adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    let transErr := (p10TransCached.fieldStr? "last_error").getD ""
    if p10TransCached.fieldStr? "status" != some "connected" ||
       (transErr.splitOn "503").length ≤ 1 then
      failures := failures.push s!"R21 PROV10 transient 503 refresh with prior cache must retain last-good + last_error (not needs_reauth): {renderCompact p10TransCached}"
    let p10ColdBaseHub ← newProviderRuntimeHub
    let p10ColdHub : ProviderRuntimeHub := { p10ColdBaseHub with usageHttp := p10Hub.usageHttp, rawUsageHttp? := p10Hub.rawUsageHttp? }
    let p10ColdApp : CoreAppState := { r21App with providerHub? := some p10ColdHub }
    let (_, p10TransCold) ← getStatusJson p10ColdApp adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    if p10TransCold.fieldStr? "status" != some "error" then
      failures := failures.push s!"R21 PROV10 transient 503 refresh without prior cache must report error (not needs_reauth): {renderCompact p10TransCold}"
    -- (e) Permanent invalid_grant revokes, persists rejected_oauth_refresh_fingerprint, returns needs_reauth,
    --     and short-circuits subsequent calls with ZERO OAuth requests!
    p10Calls.set #[]
    p10RawMode.set "invalid_grant"
    let (_, p10Rej1) ← getStatusJson p10App adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    p10Calls.set #[]
    let (_, p10Rej2) ← getStatusJson p10App adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    if p10Rej1.fieldStr? "status" != some "needs_reauth" ||
       p10Rej2.fieldStr? "status" != some "needs_reauth" ||
       !(← p10Calls.get).isEmpty then
      failures := failures.push s!"R21 PROV10 invalid_grant circuit-breaker failed: rej1={renderCompact p10Rej1} rej2={renderCompact p10Rej2} calls2={← p10Calls.get}"
    -- (f) Post-revocation recovery: writing a brand-new expired refresh token to ai_providers.json MUST lift
    --     the sticky revocation circuit-breaker and succeed with HTTP 200 renewal!
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
      s!"[\{\"id\":\"{p10Id}\",\"name\":\"Legacy Anthropic\",\"provider_type\":\"anthropic\",\"enabled\":true,\"account_email\":\"legacy@fixture.invalid\",\"oauth\":\{\"access_token\":\"old-3\",\"refresh_token\":\"rt-recovered-fresh\",\"expires_at\":{expiredMs}}}]"
    p10Calls.set #[]
    p10RawMode.set "rotate"
    let (_, p10Recov) ← getStatusJson p10App adminJwt s!"/api/ai/providers/{p10Id}/usage?force=true"
    if p10Recov.fieldStr? "status" != some "connected" ||
       !(← p10Calls.get).any (fun c => (c.splitOn "/v1/oauth/token").length > 1) then
      failures := failures.push s!"R21 PROV10 post-revocation fresh token recovery failed: calls={← p10Calls.get} resp={renderCompact p10Recov}"

    -- ===== PROV11: Target type mismatch 400, ambiguity refusal, email conflict refusal, durable binding =====
    let p11TargetId := "21000000-0000-4000-8000-000000000011"
    discard <| upsertAIProvider store {
      id := p11TargetId, providerType := "anthropic", name := "P11 Alice", enabled := true,
      apiKey := "cli-proxy-managed", accountEmail := "alice@fixture.invalid", updatedAt := tsRecent
    }
    setenvVar "CLI_PROXY_MANAGEMENT_KEY" "fixture-p11-mgmt"
    let (p11MisSt, p11MisDoc) ← postJson r21App adminJwt "/api/ai/providers/cli-proxy-login"
      (renderCompact (.obj #[("provider", .str "openai"), ("provider_id", .str p11TargetId)])) wallNow
    if p11MisSt != 400 || p11MisDoc.fieldStr? "error" != some "provider_type_mismatch" then
      failures := failures.push s!"R21 PROV11 mismatched provider_id type must return 400: {p11MisSt} {renderCompact p11MisDoc}"
    let baseFiles11 := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    -- Email mismatch on targeted Direct reconnect MUST fail IMMEDIATELY (not hang 60s in "completing")!
    let bobFile := s!"{root}/auth-empty/claude-p11-bob.json"
    IO.FS.writeFile bobFile "{\"type\":\"claude\",\"email\":\"bob@fixture.invalid\",\"access_token\":\"tok-bob\"}"
    let p11EmailSess : CliLoginSession := {
      sessionId := "p11-email-mismatch", providerSlug := "anthropic", authFileType := "claude",
      targetProvId? := some p11TargetId, stateToken := "st-1", authUrl := "u", flow := "redirect",
      createdSec := wallNow, beforeFiles := baseFiles11
    }
    let p11EmailRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) p11EmailSess wallNow
    let p11AfterEmailErr? ← getAIProvider? store p11TargetId
    if p11EmailRes.status != "failed" ||
       p11AfterEmailErr?.map (·.accountEmail) != some "alice@fixture.invalid" then
      failures := failures.push s!"R21 PROV11 direct email mismatch must fail immediately & preserve email: status={p11EmailRes.status} email={p11AfterEmailErr?.map (·.accountEmail)}"
    -- Email mismatch on targeted routedFile? reconnect (Antigravity/Codex/VPN) MUST ALSO fail immediately & preserve email!
    let p11RoutedId := "21000000-0000-4000-8000-000000000012"
    let p11RoutedFile := s!"{root}/auth-empty/antigravity-p11-routed.json"
    IO.FS.writeFile p11RoutedFile s!"\{\"type\":\"antigravity\",\"email\":\"alice@fixture.invalid\",\"access_token\":\"tok-ag-old\",\"sandboxed_provider_id\":\"{p11RoutedId}\"}"
    discard <| upsertAIProvider store {
      id := p11RoutedId, providerType := "antigravity", name := "P11 AG Alice", enabled := true,
      apiKey := "cli-proxy-managed", cliProxyAuthFile := "antigravity-p11-routed.json",
      accountEmail := "alice@fixture.invalid", updatedAt := tsRecent
    }
    let baseFilesRouted := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    IO.FS.writeFile p11RoutedFile s!"\{\"type\":\"antigravity\",\"email\":\"bob@fixture.invalid\",\"access_token\":\"tok-ag-bob\",\"sandboxed_provider_id\":\"{p11RoutedId}\"}"
    let p11RoutedSess : CliLoginSession := {
      sessionId := "p11-routed-email-mismatch", providerSlug := "antigravity", authFileType := "antigravity",
      targetProvId? := some p11RoutedId, routedFile? := some "antigravity-p11-routed.json",
      stateToken := "st-r1", authUrl := "u", flow := "redirect",
      createdSec := wallNow, beforeFiles := baseFilesRouted
    }
    let p11RoutedRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) p11RoutedSess wallNow
    let p11RoutedAfter? ← getAIProvider? store p11RoutedId
    if p11RoutedRes.status != "failed" ||
       p11RoutedAfter?.map (·.accountEmail) != some "alice@fixture.invalid" then
      failures := failures.push s!"R21 PROV11 routedFile email mismatch must fail immediately & preserve email: status={p11RoutedRes.status} email={p11RoutedAfter?.map (·.accountEmail)}"
    IO.FS.removeFile p11RoutedFile
    discard <| deleteAIProvider store p11RoutedId
    -- Ambiguity: TWO new untargeted files of same type -> MUST fail closed (never guess first)!
    let ambigFile2 := s!"{root}/auth-empty/claude-p11-carol.json"
    IO.FS.writeFile ambigFile2 "{\"type\":\"claude\",\"email\":\"carol@fixture.invalid\",\"access_token\":\"tok-carol\"}"
    let p11AmbigSess : CliLoginSession := {
      sessionId := "p11-ambig", providerSlug := "anthropic", authFileType := "claude",
      targetProvId? := none, stateToken := "st-2", authUrl := "u", flow := "redirect",
      createdSec := wallNow, beforeFiles := baseFiles11
    }
    let p11AmbigRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) p11AmbigSess wallNow
    if p11AmbigRes.status != "failed" then
      failures := failures.push s!"R21 PROV11 ambiguous dual files must fail closed, got {p11AmbigRes.status}"
    IO.FS.removeFile bobFile
    IO.FS.removeFile ambigFile2
    -- Valid targeted reconnect durably binds `cli_proxy_auth_file` in SQLite BEFORE completed!
    let aliceFile := s!"{root}/auth-empty/claude-p11-alice.json"
    IO.FS.writeFile aliceFile "{\"type\":\"claude\",\"email\":\"alice@fixture.invalid\",\"access_token\":\"tok-alice-new\"}"
    let p11OkSess : CliLoginSession := {
      sessionId := "p11-ok", providerSlug := "anthropic", authFileType := "claude",
      targetProvId? := some p11TargetId, stateToken := "st-3", authUrl := "u", flow := "redirect",
      createdSec := wallNow, beforeFiles := baseFiles11
    }
    let p11OkRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) p11OkSess wallNow
    let p11BoundRow? ← getAIProvider? store p11TargetId
    if p11OkRes.status != "completed" ||
       p11BoundRow?.map (·.cliProxyAuthFile) != some "claude-p11-alice.json" then
      failures := failures.push s!"R21 PROV11 targeted reconnect must durably bind SQLite row: status={p11OkRes.status} bound={p11BoundRow?.map (·.cliProxyAuthFile)}"
    -- Untargeted admin add (`userId = ""`) durably creates SQLite row BEFORE completed!
    let baseFiles11b := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    let adminNewFile := s!"{root}/auth-empty/kimi-p11-admin.json"
    IO.FS.writeFile adminNewFile "{\"type\":\"kimi\",\"email\":\"admin-kimi@fixture.invalid\",\"access_token\":\"tok-admin-kimi\"}"
    let p11AdminAddSess : CliLoginSession := {
      sessionId := "p11-admin-add", providerSlug := "kimi", authFileType := "kimi",
      targetProvId? := none, stateToken := "st-4", authUrl := "u", flow := "device",
      createdSec := wallNow, beforeFiles := baseFiles11b, userId := ""
    }
    let p11AdminAddRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) p11AdminAddSess wallNow
    let expectedAdminAddId := fileAccountId "kimi" "kimi-p11-admin.json"
    let adminAddRow? ← getAIProvider? store expectedAdminAddId
    if p11AdminAddRes.status != "completed" ||
       adminAddRow?.map (·.cliProxyAuthFile) != some "kimi-p11-admin.json" ||
       adminAddRow?.map (·.accountEmail) != some "admin-kimi@fixture.invalid" then
      failures := failures.push s!"R21 PROV11 untargeted admin add must durably create SQLite row: status={p11AdminAddRes.status} row={repr adminAddRow?}"
    IO.FS.removeFile aliceFile
    IO.FS.removeFile adminNewFile
    discard <| deleteAIProvider store p11TargetId
    discard <| deleteAIProvider store expectedAdminAddId

    -- ===== SEC-12: Google/Gemini/Antigravity concurrency cap precedence, bounds, hot update & slot gate =====
    if effectiveGoogleMaxConcurrency none none != 10 ||
       effectiveGoogleMaxConcurrency (some 0) (some "0") != 10 ||
       effectiveGoogleMaxConcurrency none (some "4") != 4 ||
       effectiveGoogleMaxConcurrency (some 2) (some "4") != 2 ||
       effectiveGoogleMaxConcurrency (some 999) none != 128 then
      failures := failures.push "R21 SEC-12 effectiveGoogleMaxConcurrency precedence/clamping mismatch"
    let gemTargets := parseChainTargetsJson
      "[{\"provider_id\":\"gemini\",\"account_id\":\"gem-1\",\"model_id\":\"gemini-2.5-pro\"}]"
      #[{ id := "gem-1", name := "Gem 1", providerType := "gemini", apiKey := "sk-gem" }]
      #[] "" "" (some 3)
    if (gemTargets[0]?.bind (·.accountMaxConcurrency?)) != some 3 then
      failures := failures.push s!"R21 SEC-12 gemini alias target must inherit google_max_concurrency, got {repr (gemTargets[0]?.bind (·.accountMaxConcurrency?))}"
    -- Live `PUT /api/settings` hot update propagates immediately to published chains & `/resolve`!
    let s12Acct := "r21-sec12-google"
    discard <| upsertAIProvider store {
      id := s12Acct, providerType := "google", name := "R21 Google", enabled := true,
      apiKey := "sk-s12-google", updatedAt := tsRecent
    }
    let s12ChainId := "r21-sec12-chain"
    discard <| postJson r21App adminJwt "/api/model-routing/chains"
      (renderCompact (.obj #[
        ("id", .str s12ChainId), ("name", .str "R21 SEC12"),
        ("entries", .arr #[.obj #[("provider_id", .str "google"), ("account_id", .str s12Acct), ("model_id", .str "gemini-2.5-pro")]])
      ])) wallNow
    let (putSt, _) ← putJson r21App adminJwt "/api/settings" "{\"google_max_concurrency\":2}" wallNow
    let (_, resDoc) ← getStatusJson r21App adminJwt s!"/api/model-routing/chains/{s12ChainId}/resolve"
    let resCap := ((resDoc.asArr?.getD #[])[0]?.bind (·.fieldNat? "max_concurrency"))
    if putSt != 200 || resCap != some 2 then
      failures := failures.push s!"R21 SEC-12 PUT /api/settings hot update did not propagate to resolved chain: putSt={putSt} resolved={renderCompact resDoc}"
    discard <| deleteAIProvider store s12Acct
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[s12ChainId]
    discard <| deleteAIProvider store acctH8
    return failures

/-- Round 2 adversarial regression coverage for R21:
    1) PROV11 multi-account Direct reconnect email conflict refusal even with sibling files on disk.
    2) PROV07/HTTP-08/HTTP-09 HS256 JWT proxy owner attribution + native harness owner_user_id persistence.
    3) PROV07 proxy_api_keys.json attribution (by_api_key, filters_available.api_keys, recent[].api_key_id, ?api_key=).
    4) PROV07 router_requests, by_route (harness_direct vs proxy), and recent[].source ("router" vs "harness").
    5) PROV06 singleflight + >=600s stale-demand join (bulk async refresh joined by per-provider GET).
    6) PROV06/HTTP-08 HTTP 429 with valid Anthropic rate-limit headers updates cache with status="connected" & pct_remaining=0.
    7) PROV09 admin UUID cross-account isolation + hydrateLegacyDataDir preserving cli_proxy_auth_file/account_email.
    8) HTTP-09/HTTP-10 streaming 0-chunk ttft_ms=NULL (no premature 'ok' row) + cooldown short-circuit non-null total_ms. -/
private def r21Round2Contract
    (r21App : CoreAppState) (r21Hub : ProviderRuntimeHub) (r21Tracker : ProviderHealthTracker)
    (r21Cds : IO.Ref (Array AccountCooldown)) (store : CoreStore) (root adminJwt memberAJwt memberBJwt : String)
    (memberAId : String) (tsRecent : String) (wallNow : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let getStatusJson := fun (a : CoreAppState) (tok path : String) => do
    let raw := s!"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {tok}\r\n\r\n"
    let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError s!"r21r2 parse failed: {path}")
    let .ok resp ← dispatchCoreRequest a req wallNow | throw (IO.userError s!"r21r2 upgrade: {path}")
    return (resp.status, (OrbBin.Json.parse (String.fromUTF8! resp.body)).toOption.getD .null)
  let postProxyRaw (a : CoreAppState) (bearer model : String) (stream : Bool := false) := do
    let body := renderCompact (.obj #[("model", .str model), ("stream", .bool stream), ("messages", .arr #[])])
    let raw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bearer}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError "r21r2 proxy parse failed")
    let .ok resp ← dispatchCoreRequest a req wallNow | throw (IO.userError "r21r2 proxy upgrade")
    return resp

  -- 1. PROV11: Multi-account Direct reconnect email conflict must fail immediately even when sibling accounts exist.
  let sibFile := s!"{root}/auth-empty/claude-r2-carol.json"
  let aliceFile := s!"{root}/auth-empty/claude-r2-alice.json"
  let bobFile := s!"{root}/auth-empty/claude-r2-bob.json"
  let p11MultiId := "r21-r2-p11-multi"
  IO.FS.writeFile sibFile "{\"type\":\"claude\",\"email\":\"carol@fixture.invalid\",\"access_token\":\"tok-r2-carol\"}"
  IO.FS.writeFile aliceFile "{\"type\":\"claude\",\"email\":\"alice@fixture.invalid\",\"access_token\":\"tok-r2-alice\"}"
  try
    discard <| upsertAIProvider store {
      id := p11MultiId, providerType := "anthropic", name := "R2 Alice", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := "claude-r2-alice.json", accountEmail := "alice@fixture.invalid"
    }
    let beforeMulti := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    IO.FS.writeFile bobFile "{\"type\":\"claude\",\"email\":\"bob@fixture.invalid\",\"access_token\":\"tok-r2-bob\"}"
    let multiSess : CliLoginSession := {
      sessionId := "r2-p11-multi-conflict", providerSlug := "anthropic", authFileType := "claude",
      targetProvId? := some p11MultiId, stateToken := "st-r2-m", authUrl := "u", flow := "oauth",
      createdSec := wallNow, beforeFiles := beforeMulti, userId := ""
    }
    let multiRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) multiSess wallNow
    let multiRow? ← getAIProvider? store p11MultiId
    let conflictMsgOk := multiRes.message?.any (fun m => (m.splitOn "does not match target account").length > 1)
    if multiRes.status != "failed" || !conflictMsgOk ||
       multiRow?.map (·.accountEmail) != some "alice@fixture.invalid" ||
       multiRow?.map (·.cliProxyAuthFile) != some "claude-r2-alice.json" then
      failures := failures.push s!"R21 R2 PROV11 multi-account Direct conflict must fail & preserve target: status={multiRes.status} msg={repr multiRes.message?} row={repr multiRow?}"
  finally
    for fp in #[sibFile, aliceFile, bobFile, bobFile ++ ".disabled"] do
      try IO.FS.removeFile fp catch _ => pure ()
    discard <| deleteAIProvider store p11MultiId

  -- 2, 3, 4: HS256 JWT proxy owner, native harness owner_user_id, proxy_api_keys.json attribution,
  --          by_route ("harness_direct" vs "proxy"), router_requests, and recent[].source ("router" vs "harness").
  let r2Acct := "r21-r2-proxy-acct"
  let r2Chain := "r21-r2-proxy-chain"
  let r2MockApp : CoreAppState := {
    r21App with
    proxyMockTransport? := some fun target =>
      pure (.ok {
        status := 200
        headers := #[("Content-Type", "application/json")]
        body := s!"\{\"model\":{jsonEscape target.modelId},\"choices\":[\{\"message\":\{\"role\":\"assistant\",\"content\":\"ok\"},\"finish_reason\":\"stop\"}],\"usage\":\{\"prompt_tokens\":70,\"completion_tokens\":30,\"total_tokens\":100}}".toUTF8
      })
  }
  try
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| upsertAIProvider store {
      id := r2Acct, providerType := "xai", name := "R2 Proxy Acct", enabled := true,
      apiKey := "sk-r2-proxy", updatedAt := tsRecent
    }
    discard <| postJson r2MockApp adminJwt "/api/model-routing/chains"
      (renderCompact (.obj #[
        ("id", .str r2Chain), ("name", .str "R2 Proxy Chain"),
        ("entries", .arr #[.obj #[("provider_id", .str "xai"), ("account_id", .str r2Acct), ("model_id", .str "grok-r2")]])
      ])) wallNow
    -- 2a. Member HS256 JWT (`eyJ...`) proxy request -> attributes owner_user_id on proxy_usage & proxy_outcomes.
    let hs256MemberA := OrbCore.LegacyHydrate.issueHs256Jwt r2MockApp.cfg.jwtSecret memberAId "r2-member-a" wallNow (wallNow + 3600) "member"
    let hsResp ← postProxyRaw r2MockApp hs256MemberA r2Chain
    if hsResp.status != 200 then
      failures := failures.push s!"R21 R2 HS256 proxy call failed: status={hsResp.status}"
    -- 2b. Native harness usage with explicit ownerUserId survives even without a missions row!
    recordNativeHarnessUsage store wallNow "antigravity" "gemini-4-r2-native" "r21-r2-deleted-mid" "" "gemini-4-r2-native" 111 222 0 (ownerUserId := memberAId)
    let (_, sumA) ← getStatusJson r2MockApp memberAJwt "/api/ai/usage/summary?window=24h"
    let (_, sumB) ← getStatusJson r2MockApp memberBJwt "/api/ai/usage/summary?window=24h"
    let (_, relA) ← getStatusJson r2MockApp memberAJwt "/api/ai/proxy/health?window=24h"
    let (_, relB) ← getStatusJson r2MockApp memberBJwt "/api/ai/proxy/health?window=24h"
    if (sumA.fieldOrNull "totals").fieldNat? "total_tokens" != some 433 ||
       (sumB.fieldOrNull "totals").fieldNat? "total_tokens" != some 0 ||
       (relA.fieldOrNull "totals").fieldNat? "requests" != some 1 ||
       (relB.fieldOrNull "totals").fieldNat? "requests" != some 0 then
      failures := failures.push s!"R21 R2 HS256/native owner scoping mismatch: sumA={renderCompact sumA} sumB={renderCompact sumB} relA={renderCompact relA} relB={renderCompact relB}"
    -- 3. Proxy API key (`proxy_api_keys.json`) attribution and filtering.
    let .ok keyJsonStr ← OrbCore.LegacyHydrate.createProxyApiKeyJson store.rootDir "R2 Key" tsRecent
      | throw (IO.userError "r21r2: createProxyApiKeyJson failed")
    let keyJv := (OrbBin.Json.parse keyJsonStr).toOption.getD .null
    let keyId := (keyJv.fieldStr? "id").getD ""
    let rawKey := (keyJv.fieldStr? "key").getD ""
    let keyResp ← postProxyRaw r2MockApp rawKey r2Chain
    if keyResp.status != 200 then
      failures := failures.push s!"R21 R2 proxy_api_key call failed: status={keyResp.status}"
    let (_, sumAll) ← getStatusJson r2MockApp adminJwt "/api/ai/usage/summary?window=24h"
    let (_, sumByKey) ← getStatusJson r2MockApp adminJwt s!"/api/ai/usage/summary?window=24h&api_key={keyId}"
    let (_, sumNative) ← getStatusJson r2MockApp adminJwt "/api/ai/usage/summary?window=24h&model=gemini-4-r2-native"
    let byApiKeys := (sumAll.fieldArr? "by_api_key").getD #[]
    let filtKeys := ((sumAll.fieldOrNull "filters_available").fieldArr? "api_keys").getD #[]
    let byRoute := (sumAll.fieldArr? "by_route").getD #[]
    let hasKeyBucket := byApiKeys.any (fun r => r.fieldStr? "key" == some keyId && r.fieldStr? "label" == some "R2 Key" && r.fieldNat? "total_tokens" == some 100)
    let hasFiltKey := filtKeys.contains (.str keyId)
    let hasHarnessRoute := byRoute.any (fun r => r.fieldStr? "key" == some "harness_direct")
    let hasProxyRoute := byRoute.any (fun r => r.fieldStr? "key" == some "proxy")
    let nativeDayRouter := ((sumNative.fieldArr? "by_day").getD #[])[0]?.bind (·.fieldNat? "router_requests")
    let nativeHourRouter := ((sumNative.fieldArr? "by_hour").getD #[])[0]?.bind (·.fieldNat? "router_requests")
    let nativeSrc := ((sumNative.fieldArr? "recent").getD #[])[0]?.bind (·.fieldStr? "source")
    let keyDayRouter := ((sumByKey.fieldArr? "by_day").getD #[])[0]?.bind (·.fieldNat? "router_requests")
    let keyRecent := ((sumByKey.fieldArr? "recent").getD #[])[0]?.getD .null
    if !hasKeyBucket || !hasFiltKey || !hasHarnessRoute || !hasProxyRoute ||
       (sumByKey.fieldOrNull "totals").fieldNat? "total_tokens" != some 100 ||
       nativeDayRouter != some 0 || nativeHourRouter != some 0 || nativeSrc != some "harness" ||
       keyDayRouter != some 1 || keyRecent.fieldStr? "source" != some "router" ||
       keyRecent.fieldStr? "api_key_id" != some keyId then
      failures := failures.push s!"R21 R2 PROV07 api_key/route/router_requests/source mismatch: sumAll={renderCompact sumAll} sumByKey={renderCompact sumByKey} sumNative={renderCompact sumNative}"

    -- 8b. Cooldown short-circuit records non-null elapsed `total_ms`.
    r21Cds.set #[{ accountId := r2Acct, untilEpoch := wallNow + 300, reason := .rateLimit, label := "r2-cd" }]
    let cdResp ← postProxyRaw r2MockApp adminJwt r2Chain
    let cdMsRows := match ← execParamQuery store.missionsDb
        "SELECT total_ms FROM proxy_outcomes WHERE account_id=?1 AND http_status=429 ORDER BY id DESC LIMIT 1;" #[r2Acct] with
      | .ok r => r
      | .error _ => #[]
    let cdTotalMsStr := (cdMsRows[1]?.bind (·[0]?)).getD ""
    if cdResp.status != 429 || cdTotalMsStr.isEmpty then
      failures := failures.push s!"R21 R2 cooldown short-circuit must persist non-null total_ms: status={cdResp.status} total_ms={cdTotalMsStr}"
    r21Cds.set #[]
  finally
    try IO.FS.removeFile s!"{store.rootDir}/proxy_api_keys.json" catch _ => pure ()
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[r2Chain]
    discard <| deleteAIProvider store r2Acct

  -- 5. PROV06: Bulk async refresh + immediate per-provider GET join single in-flight probe (probeCount == 1, fresh result).
  let sfId := "r21-r2-singleflight"
  let sfProbes ← IO.mkRef (0 : Nat)
  let sfBase ← newProviderRuntimeHub
  let sfHub : ProviderRuntimeHub := {
    sfBase with
    usageProbe? := some fun pid => do
      if pid == sfId then
        sfProbes.modify (· + 1)
        IO.sleep 150
        return .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 42)]
      return .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 1)]
  }
  let sfApp : CoreAppState := { r21App with providerHub? := some sfHub }
  try
    discard <| upsertAIProvider store {
      id := sfId, providerType := "openai", name := "R2 Singleflight", enabled := true,
      apiKey := "sk-r2-sf", updatedAt := tsRecent
    }
    -- Seed a >=600s stale cache entry (fetched 700s before real wall clock).
    let realNow ← nowEpoch
    sfHub.mu.atomically do
      modify fun s => { s with usageEntries := #[{
        providerId := sfId, fetchedSec := realNow - 700,
        fetchedIso := formatEpochIso8601Utc (realNow - 700),
        payload := .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 10)],
        lastAttemptSec := realNow - 700, lastSuccessSec? := some (realNow - 700),
        lastSuccessIso? := some (formatEpochIso8601Utc (realNow - 700))
      }] }
    discard <| getStatusJson sfApp adminJwt "/api/ai/providers/usage"
    let (_, sfDoc) ← getStatusJson sfApp adminJwt s!"/api/ai/providers/{sfId}/usage"
    if (← sfProbes.get) != 1 || sfDoc.fieldNat? "usage_percent" != some 42 then
      failures := failures.push s!"R21 R2 PROV06 singleflight join expected 1 probe & fresh 42%, got probes={← sfProbes.get} doc={renderCompact sfDoc}"
  finally
    discard <| deleteAIProvider store sfId

  -- 6. PROV06/HTTP-08: HTTP 429 with valid Anthropic rate-limit headers yields status="connected" and updates cache (pct_remaining=0).
  let anth429Hp : HydratedProvider := {
    (default : HydratedProvider) with
    id := "r21-r2-anth-429", providerType := "anthropic", name := "R2 Anth 429",
    hasApiKey := true, apiKey := "sk-ant-r2-429"
  }
  let anth429Raw : RawUsageHttp := fun _ _ _ _ _ _ =>
    pure (.ok {
      status := 429
      headers := #[
        ("anthropic-ratelimit-unified-5h-utilization", "1.0"),
        ("anthropic-ratelimit-unified-5h-reset", "1760000000")
      ]
      body := "{\"error\":{\"type\":\"rate_limit_error\",\"message\":\"exhausted\"}}".toUTF8
    })
  let fresh429 ← fetchLiveProviderUsage anth429Hp (rawHttp? := some anth429Raw)
  let prevGood : CachedUsageEntry := {
    providerId := anth429Hp.id, fetchedSec := wallNow - 120, fetchedIso := tsRecent,
    payload := .obj #[("status", .str "connected"), ("optimize", .obj #[("windows", .arr #[.obj #[("pct_remaining", JVal.nat 60)]])])],
    lastAttemptSec := wallNow - 120, lastSuccessSec? := some (wallNow - 120), lastSuccessIso? := some tsRecent
  }
  let merged429 := mergeUsageRefreshResult (some prevGood) anth429Hp.id fresh429 wallNow tsRecent
  let opt429Wins := ((merged429.payload.fieldOrNull "optimize").fieldArr? "windows").getD #[]
  if fresh429.fieldStr? "status" != some "connected" || (fresh429.field? "error").isSome ||
     merged429.lastError?.isSome || (opt429Wins[0]?.bind (·.fieldNat? "pct_remaining")) != some 0 then
    failures := failures.push s!"R21 R2 PROV06 HTTP 429 with rate-limit headers must update cache with pct_remaining=0: fresh={renderCompact fresh429} merged={renderCompact merged429.payload}"

  -- 7. PROV09: Admin UUID row B must NOT steal UUID row A's sidecar file; hydrateLegacyDataDir preserves cli_proxy_auth_file & account_email.
  let uuidA := "11111111-1111-4111-8111-111111111111"
  let uuidB := "22222222-2222-4222-8222-222222222222"
  let uuidAFile := s!"{root}/auth-empty/claude-r2-uuid-a.json"
  IO.FS.writeFile uuidAFile
    s!"\{\"type\":\"claude\",\"sandboxed_provider_id\":{jsonEscape uuidA},\"email\":\"ua@fixture.invalid\",\"access_token\":\"tok-r2-uuid-a\"}"
  let hydDir := s!"{root}/r2-legacy-hyd"
  try
    discard <| upsertAIProvider store {
      id := uuidB, providerType := "anthropic", name := "Admin UUID B", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := "claude-r2-uuid-a.json", accountEmail := ""
    }
    let hydB? := (← loadHydratedProviders store root).find? (·.id == uuidB)
    if hydB?.any (fun h => h.hasOAuth || !h.oauthToken.isEmpty) then
      failures := failures.push s!"R21 R2 PROV09 admin UUID row B must not steal UUID A's credential: {repr hydB?}"
    IO.FS.createDirAll hydDir
    IO.FS.writeFile s!"{hydDir}/ai_providers.json"
      "[{\"id\":\"hyd-p09\",\"provider_type\":\"anthropic\",\"name\":\"Hyd P09\",\"enabled\":true,\"cli_proxy_auth_file\":\"claude-hyd.json\",\"account_email\":\"hyd@fixture.invalid\"}]"
    let .ok hStore ← openCoreStore hydDir | throw (IO.userError "r21r2: hStore open failed")
    let .ok hMc ← openManagedComputeStore s!"{hydDir}/managed_compute.db" | throw (IO.userError "r21r2: hMc open failed")
    try
      OrbCore.LegacyHydrate.hydrateLegacyDataDir hydDir hydDir hStore hMc "" false
      let hRow? ← getAIProvider? hStore "hyd-p09"
      if hRow?.map (·.cliProxyAuthFile) != some "claude-hyd.json" ||
         hRow?.map (·.accountEmail) != some "hyd@fixture.invalid" then
        failures := failures.push s!"R21 R2 PROV09 hydrateLegacyDataDir dropped cli_proxy_auth_file/account_email: {repr hRow?}"
    finally
      closeCoreStore hStore
      closeManagedComputeStore hMc
  finally
    try IO.FS.removeFile uuidAFile catch _ => pure ()
    try IO.FS.removeDirAll hydDir catch _ => pure ()
    discard <| deleteAIProvider store uuidB

  -- 8a. HTTP-09/HTTP-10: Streaming 0-chunk failure must NOT pre-write 'ok' and must persist ttft_ms IS NULL.
  let .ok (zLfd, zPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "r21r2 zero-chunk tcpListen failed")
  let prevPlain ← IO.getEnv "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM"
  setenvVar "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM" "1"
  let zAcct := "r21-r2-zero-stream"
  let zChain := "r21-r2-zero-chain"
  let zSrv ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll zLfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n".toUTF8 false
      discard <| closeFd cfd
    discard <| closeFd zLfd
  try
    discard <| upsertAIProvider store {
      id := zAcct, providerType := "custom", name := "R2 Zero Stream", enabled := true,
      apiKey := "sk-r2-zero", baseUrl := s!"http://127.0.0.1:{zPort}/v1", updatedAt := tsRecent
    }
    discard <| postJson r21App adminJwt "/api/model-routing/chains"
      (renderCompact (.obj #[
        ("id", .str zChain), ("name", .str zChain),
        ("entries", .arr #[.obj #[("provider_id", .str s!"custom:{zAcct}"), ("account_id", .str zAcct), ("model_id", .str "m-zero")]])
      ])) wallNow
    let liveZApp : CoreAppState := { r21App with proxyMockTransport? := none }
    let zResp ← postProxyRaw liveZApp adminJwt zChain (stream := true)
    let preRows := match ← execParamQuery store.missionsDb
        "SELECT COUNT(*) FROM proxy_outcomes WHERE account_id=?1;" #[zAcct] with
      | .ok r => (r[1]?.bind (·[0]?)).getD "0"
      | .error _ => "err"
    match zResp.bodyStream? with
    | none =>
      failures := failures.push s!"R21 R2 zero-chunk stream expected bodyStream?, got status={zResp.status}"
    | some zPump =>
      discard <| zPump (fun _ => pure true)
      let postRows := match ← execParamQuery store.missionsDb
          "SELECT status, COALESCE(CAST(ttft_ms AS TEXT),'NULL'), COALESCE(CAST(total_ms AS TEXT),'NULL') FROM proxy_outcomes WHERE account_id=?1;" #[zAcct] with
        | .ok r => r
        | .error _ => #[]
      let stVal := (postRows[1]?.bind (·[0]?)).getD ""
      let ttftVal := (postRows[1]?.bind (·[1]?)).getD ""
      let totVal := (postRows[1]?.bind (·[2]?)).getD ""
      if preRows != "0" || postRows.size != 2 || stVal == "ok" || ttftVal != "NULL" || totVal == "NULL" then
        failures := failures.push s!"R21 R2 HTTP-09/HTTP-10 0-chunk stream outcome mismatch: pre={preRows} rows={postRows.size} status={stVal} ttft={ttftVal} total={totVal}"
  finally
    discard <| IO.wait zSrv
    match prevPlain with
    | some v => setenvVar "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM" v
    | none => unsetenvVar "SANDBOXED_SH_ALLOW_PLAINTEXT_UPSTREAM"
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes WHERE account_id=?1;" #[zAcct]
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[zChain]
    discard <| deleteAIProvider store zAcct

  return failures

/-- Round 3 adversarial regression coverage for R21:
    1) HTTP-10: real HTTP `dispatchCoreRequest` single-user admin timing (200, clamp 1..1440,
       empty unavailable, live observed quantiles) + immediate 403 once a second active user exists.
    2) HTTP-08/PROV06: cached HTTP 429 rate-limit probes (OpenAI, Cerebras) emit exhausted 0% quota
       windows and are NOT misclassified as `usage_probe_error`/`degraded`; Anthropic OAuth 200 fallback
       clears failed `/v1/messages` status_code.
    3) PROV11: Direct multi-account reconnect ignores sibling background token rotation (never fails or
       disables sibling) and immediately fails on concurrent newly created conflicting file.
    4) PROV09: Admin UUID row with stale `cli_proxy_auth_file` cannot steal another UUID row's
       email-verified sidecar file even without embedded `sandboxed_provider_id`/`prefix`.
    5) PROV06: `runProviderUsageUpkeepPass` joins shared singleflight table (no duplicate probes), and
       `usageGeneration` bump on reconnect drops stale in-flight tasks so post-reconnect refresh runs fresh.
    6) SEC-12: Unpinned Antigravity targets key `tryAcquireTargetSlot` per account across models
       (no K*cap bypass) and sum per-account caps across N pooled accounts (restoring per-account cap on opt-out). -/
private def r21Round3Contract
    (r21App : CoreAppState) (r21Hub : ProviderRuntimeHub) (r21Tracker : ProviderHealthTracker)
    (r21Cds : IO.Ref (Array AccountCooldown)) (store : CoreStore) (root adminJwt : String)
    (tsRecent : String) (wallNow : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let getStatusJson := fun (a : CoreAppState) (tok path : String) => do
    let raw := s!"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {tok}\r\n\r\n"
    let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError s!"r21r3 parse failed: {path}")
    let .ok resp ← dispatchCoreRequest a req wallNow | throw (IO.userError s!"r21r3 upgrade: {path}")
    return (resp.status, (OrbBin.Json.parse (String.fromUTF8! resp.body)).toOption.getD .null)

  -- 1. HTTP-10: Real HTTP single-tenant timing (200) + immediate multi-user denial (403).
  let s10Dir := s!"{root}/r21-r3-single-timing"
  IO.FS.createDirAll s10Dir
  let .ok s10Store ← openCoreStore s10Dir | throw (IO.userError "r21r3: s10Store open failed")
  try
    let .ok s10Admin ← createUserRecord s10Store "r3-single-admin" "r3-single-pw" "admin"
        none none "2026-11-28T00:00:00Z"
      | throw (IO.userError "r21r3: s10Admin create failed")
    let s10Jwt := mintSessionTokenV2 r21App.cfg.jwtSecret s10Admin.id s10Admin.role s10Admin.sessionEpoch (wallNow + 3600)
    let s10Chains ← IO.mkRef #[{
      id := "r3-s10-chain", name := "R3 S10",
      targets := #[{ provider := "openai", modelId := "gpt-5-s10", accountId := "r3-s10-acct", baseUrl := "https://api.openai.com/v1", apiKey := "sk-s10" }]
    }]
    let s10App : CoreAppState := {
      r21App with
      store := s10Store
      chainsRef := s10Chains
      proxyMockTransport? := some fun _ =>
        pure (.ok { status := 200, headers := #[("content-type", "application/json")], body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}".toUTF8 })
    }
    let (zSt, zDoc) ← getStatusJson s10App s10Jwt "/api/ai/proxy/timing?minutes=0"
    let (bSt, bDoc) ← getStatusJson s10App s10Jwt "/api/ai/proxy/timing?minutes=99999"
    if zSt != 200 || bSt != 200 ||
       zDoc.fieldNat? "window_seconds" != some 60 || bDoc.fieldNat? "window_seconds" != some 86400 ||
       zDoc.fieldBool? "available" != some false || zDoc.fieldStr? "status" != some "unavailable" ||
       zDoc.field? "samples" != some .null then
      failures := failures.push s!"R21 R3 HTTP-10 single-tenant empty HTTP timing failed: z={zSt}/{renderCompact zDoc} b={bSt}/{renderCompact bDoc}"
    let (pSt, _) ← postJson s10App s10Jwt "/v1/chat/completions" "{\"model\":\"r3-s10-chain\",\"messages\":[]}" wallNow
    let (oSt, oDoc) ← getStatusJson s10App s10Jwt "/api/ai/proxy/timing?minutes=60"
    let oOv := oDoc.fieldOrNull "overall"
    if pSt != 200 || oSt != 200 || oDoc.fieldBool? "available" != some true ||
       oDoc.fieldNat? "samples" != some 1 || oOv.fieldNat? "count" != some 1 ||
       (oOv.fieldOrNull "auth_us").field? "p50" != some .null ||
       (oOv.fieldOrNull "ttfb_ms").field? "p50" == some .null ||
       (oOv.fieldOrNull "total_ms").field? "p50" == some .null then
      failures := failures.push s!"R21 R3 HTTP-10 single-tenant live HTTP timing failed: pSt={pSt} oSt={oSt} doc={renderCompact oDoc}"
    -- Adding a second active user immediately flips HTTP timing to 403!
    let .ok _ ← createUserRecord s10Store "r3-second-member" "r3-second-pw" "member"
        none none "2026-11-28T00:00:00Z"
      | throw (IO.userError "r21r3: s10Member create failed")
    let (mSt, _) ← getStatusJson s10App s10Jwt "/api/ai/proxy/timing?minutes=60"
    if mSt != 403 then
      failures := failures.push s!"R21 R3 HTTP-10 multi-user flip must return 403 over HTTP, got {mSt}"
  finally
    closeCoreStore s10Store
    try IO.FS.removeDirAll s10Dir catch _ => pure ()

  -- 2. HTTP-08/PROV06: OpenAI/Cerebras 429 rate-limit probes + Anthropic OAuth 200 fallback health classification.
  let oa429Id := "r21-r3-oa-429"
  let cb429Id := "r21-r3-cb-429"
  let anFbId := "r21-r3-an-fb"
  let h429Base ← newProviderRuntimeHub
  let h429App : CoreAppState := { r21App with providerHub? := some h429Base }
  try
    discard <| upsertAIProvider store {
      id := oa429Id, providerType := "openai", name := "R3 OA 429", enabled := true,
      apiKey := "sk-r3-oa", updatedAt := tsRecent
    }
    discard <| upsertAIProvider store {
      id := cb429Id, providerType := "cerebras", name := "R3 CB 429", enabled := true,
      apiKey := "sk-r3-cb", updatedAt := tsRecent
    }
    let oaHp : HydratedProvider := { (default : HydratedProvider) with id := oa429Id, providerType := "openai", name := "R3 OA 429", hasApiKey := true, apiKey := "sk-r3-oa" }
    let oaRes ← fetchLiveProviderUsage oaHp (rawHttp? := some fun _ _ _ _ _ _ =>
      pure (.ok { status := 429, headers := #[("x-ratelimit-limit-requests", "100"), ("x-ratelimit-remaining-requests", "0")], body := "{}".toUTF8 }))
    let cbHp : HydratedProvider := { (default : HydratedProvider) with id := cb429Id, providerType := "cerebras", name := "R3 CB 429", hasApiKey := true, apiKey := "sk-r3-cb" }
    let cbRes ← fetchLiveProviderUsage cbHp (rawHttp? := some fun _ _ _ _ _ _ =>
      pure (.ok { status := 429, headers := #[("x-ratelimit-limit-requests-day", "1000"), ("x-ratelimit-remaining-requests-day", "0")], body := "{}".toUTF8 }))
    let anFbHp : HydratedProvider := { (default : HydratedProvider) with id := anFbId, providerType := "anthropic", name := "R3 AN FB", hasOAuth := true, oauthToken := "oa-r3-fb" }
    let anFbRes ← fetchLiveProviderUsage anFbHp
      (managementHttp := fun _ url _ _ _ _ _ =>
        if url == "https://api.anthropic.com/api/oauth/usage" then
          pure (.ok (200, "", (OrbBin.Json.parse "{\"five_hour\":{\"utilization\":25,\"resets_at\":\"2026-11-29T00:00:00Z\"}}").toOption))
        else pure (.ok (404, "", none)))
      (rawHttp? := some fun _ _ _ _ _ _ =>
        pure (.ok { status := 503, headers := #[], body := "{\"error\":\"overloaded\"}".toUTF8 }))
    discard <| upsertAIProvider store {
      id := anFbId, providerType := "anthropic", name := "R3 AN FB", enabled := true,
      apiKey := "sk-r3-an-fb", updatedAt := tsRecent
    }
    let realNow ← nowEpoch
    h429Base.mu.atomically do
      modify fun s => { s with usageEntries := #[
        mergeUsageRefreshResult none oa429Id oaRes realNow tsRecent,
        mergeUsageRefreshResult none cb429Id cbRes realNow tsRecent,
        mergeUsageRefreshResult none anFbId anFbRes realNow tsRecent
      ] }
    let (_, mrHealth) ← getStatusJson h429App adminJwt "/api/model-routing/health"
    let healthRows := mrHealth.asArr?.getD #[]
    let oaHealth := (healthRows.find? (·.fieldStr? "account_id" == some oa429Id)).getD .null
    let cbHealth := (healthRows.find? (·.fieldStr? "account_id" == some cb429Id)).getD .null
    let anFbHealth := (healthRows.find? (·.fieldStr? "account_id" == some anFbId)).getD .null
    let (_, oaPostH) ← postJson h429App adminJwt s!"/api/ai/providers/{oa429Id}/health" "{}" wallNow
    let (_, anFbPostH) ← postJson h429App adminJwt s!"/api/ai/providers/{anFbId}/health" "{}" wallNow
    if oaHealth.fieldNat? "remaining_quota_pct" != some 0 || oaHealth.fieldBool? "is_degraded" != some true ||
       oaHealth.fieldBool? "is_healthy" != some false || oaHealth.fieldStr? "last_failure_reason" != some "rate_limited_or_quota" ||
       oaPostH.fieldStr? "status" != some "degraded" || oaPostH.fieldStr? "last_failure_reason" != some "rate_limited_or_quota" ||
       cbHealth.fieldNat? "remaining_quota_pct" != some 0 || cbHealth.fieldStr? "last_failure_reason" != some "rate_limited_or_quota" ||
       anFbRes.fieldNat? "status_code" != some 200 || anFbRes.fieldStr? "status" != some "connected" ||
       anFbHealth.fieldBool? "is_healthy" != some true || anFbHealth.fieldBool? "is_degraded" != some false ||
       anFbPostH.fieldBool? "healthy" != some true then
      failures := failures.push s!"R21 R3 HTTP-08/PROV06 429/fallback health mismatch: oaH={renderCompact oaHealth} oaPost={renderCompact oaPostH} cbH={renderCompact cbHealth} anFb={renderCompact anFbRes} anFbH={renderCompact anFbHealth}"
  finally
    discard <| deleteAIProvider store oa429Id
    discard <| deleteAIProvider store cb429Id
    discard <| deleteAIProvider store anFbId

  -- 3. PROV11: Sibling background token rotation must NOT fail Alice's Direct reconnect, while concurrent new conflict fails immediately.
  let s3Carol := s!"{root}/auth-empty/claude-r3-carol.json"
  let s3Alice := s!"{root}/auth-empty/claude-r3-alice.json"
  let s3Bob := s!"{root}/auth-empty/claude-r3-bob.json"
  let s3CarolId := "r21-r3-p11-carol"
  let s3AliceId := "r21-r3-p11-alice"
  IO.FS.writeFile s3Carol "{\"type\":\"claude\",\"email\":\"carol-r3@fixture.invalid\",\"access_token\":\"tok-carol-v1\"}"
  IO.FS.writeFile s3Alice "{\"type\":\"claude\",\"email\":\"alice-r3@fixture.invalid\",\"access_token\":\"tok-alice-v1\"}"
  try
    discard <| upsertAIProvider store {
      id := s3CarolId, providerType := "anthropic", name := "R3 Carol", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := "claude-r3-carol.json", accountEmail := "carol-r3@fixture.invalid"
    }
    discard <| upsertAIProvider store {
      id := s3AliceId, providerType := "anthropic", name := "R3 Alice", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := "claude-r3-alice.json", accountEmail := "alice-r3@fixture.invalid"
    }
    let beforeR3 := (← scanCliProxyAuthFiles).map (fun f => (f.fileName, f.fingerprint))
    -- Routine sibling token rotation on Carol's file while Alice is reconnecting:
    IO.FS.writeFile s3Carol "{\"type\":\"claude\",\"email\":\"carol-r3@fixture.invalid\",\"access_token\":\"tok-carol-v2-rotated\"}"
    let r3Sess : CliLoginSession := {
      sessionId := "r3-p11-sib-rot", providerSlug := "anthropic", authFileType := "claude",
      targetProvId? := some s3AliceId, stateToken := "st-r3", authUrl := "u", flow := "oauth",
      createdSec := wallNow, beforeFiles := beforeR3, userId := ""
    }
    let afterRot ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) r3Sess wallNow
    -- Now a brand-new wrong-email file appears alongside Carol's rotated file (2 changed files):
    IO.FS.writeFile s3Bob "{\"type\":\"claude\",\"email\":\"bob-r3@fixture.invalid\",\"access_token\":\"tok-bob-r3\"}"
    let afterConflict ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) afterRot wallNow
    if afterRot.status != "completing" || afterConflict.status != "failed" then
      failures := failures.push s!"R21 R3 PROV11 sibling rotation vs concurrent new conflict mismatch: afterRot={afterRot.status} afterConflict={afterConflict.status}"
  finally
    for fp in #[s3Carol, s3Alice, s3Bob] do
      try IO.FS.removeFile fp catch _ => pure ()
    discard <| deleteAIProvider store s3CarolId
    discard <| deleteAIProvider store s3AliceId

  -- 4. PROV09: Admin UUID row B cannot steal UUID row A's email-verified sidecar file (even without embedded IDs).
  let p9A := "33333333-3333-4333-8333-333333333333"
  let p9B := "44444444-4444-4444-8444-444444444444"
  let p9File := s!"{root}/auth-empty/claude-r3-p09-plain.json"
  IO.FS.writeFile p9File "{\"type\":\"claude\",\"email\":\"alice-p09@fixture.invalid\",\"access_token\":\"tok-r3-p09-plain\"}"
  try
    discard <| upsertAIProvider store {
      id := p9A, providerType := "anthropic", name := "R3 P09 A", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := "claude-r3-p09-plain.json", accountEmail := "alice-p09@fixture.invalid"
    }
    discard <| upsertAIProvider store {
      id := p9B, providerType := "anthropic", name := "R3 P09 B", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := "claude-r3-p09-plain.json", accountEmail := ""
    }
    let hydAll ← loadHydratedProviders store root
    let hpA? := hydAll.find? (·.id == p9A)
    let hpB? := hydAll.find? (·.id == p9B)
    let routeA := hpA?.map (accountRoutingFile hydAll) |>.getD ""
    if hpA?.map (·.oauthToken) != some "tok-r3-p09-plain" || routeA != "claude-r3-p09-plain.json" ||
       hpB?.any (fun h => !h.oauthToken.isEmpty || !h.boundOauthFile.isEmpty) then
      failures := failures.push s!"R21 R3 PROV09 plain-file admin UUID isolation failed: A={repr hpA?} routeA={routeA} B={repr hpB?}"
  finally
    try IO.FS.removeFile p9File catch _ => pure ()
    discard <| deleteAIProvider store p9A
    discard <| deleteAIProvider store p9B

  -- 5. PROV06: Upkeep joins singleflight table (1 probe) + usageGeneration reconnect race drops stale task.
  let upId := "r21-r3-upkeep-sf"
  let upProbes ← IO.mkRef (0 : Nat)
  let upPhase ← IO.mkRef "upkeep"
  let upBase ← newProviderRuntimeHub
  let upHub : ProviderRuntimeHub := {
    upBase with
    usageProbe? := some fun pid => do
      if pid == upId then
        upProbes.modify (· + 1)
        let ph ← upPhase.get
        IO.sleep 150
        if ph == "stale_pre_reconnect" then
          return .obj #[("status", .str "needs_reauth"), ("error", .str "old token")]
        else
          return .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 17)]
      return .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 1)]
  }
  let upApp : CoreAppState := { r21App with providerHub? := some upHub }
  try
    discard <| upsertAIProvider store {
      id := upId, providerType := "kimi", name := "R3 Upkeep Kimi", enabled := true,
      apiKey := "sk-r3-kimi", updatedAt := tsRecent
    }
    let upTask ← IO.asTask (prio := .dedicated) (runProviderUsageUpkeepPass upHub store root 0 0)
    IO.sleep 30
    let (_, fgDoc) ← getStatusJson upApp adminJwt s!"/api/ai/providers/{upId}/usage"
    discard <| IO.wait upTask
    if (← upProbes.get) != 1 || fgDoc.fieldNat? "usage_percent" != some 17 then
      failures := failures.push s!"R21 R3 PROV06 upkeep+GET singleflight expected 1 probe & 17%, got probes={← upProbes.get} doc={renderCompact fgDoc}"
    -- Now simulate pre-reconnect slow task interrupted by usageGeneration bump + task eviction:
    upProbes.set 0
    upPhase.set "stale_pre_reconnect"
    let staleTask ← IO.asTask (prio := .dedicated) (getStatusJson upApp adminJwt s!"/api/ai/providers/{upId}/usage?force=true")
    IO.sleep 30
    upHub.mu.atomically do
      modify fun s => { s with
        usageGenerations := (s.usageGenerations.filter (·.1 != upId)).push (upId, 1)
        usageEntries := s.usageEntries.filter (·.providerId != upId)
        refreshingProviderIds := s.refreshingProviderIds.filter (· != upId)
        inFlightUsageTasks := s.inFlightUsageTasks.filter (fun (pid, _, _) => pid != upId)
      }
    upPhase.set "post_reconnect"
    let (_, freshDoc) ← getStatusJson upApp adminJwt s!"/api/ai/providers/{upId}/usage?force=true"
    discard <| IO.wait staleTask
    if freshDoc.fieldStr? "status" != some "connected" || freshDoc.fieldNat? "usage_percent" != some 17 || (← upProbes.get) != 2 then
      failures := failures.push s!"R21 R3 PROV06 usageGeneration reconnect race returned stale payload: probes={← upProbes.get} doc={renderCompact freshDoc}"
  finally
    discard <| deleteAIProvider store upId

  -- 6. SEC-12: Unpinned Antigravity per-account pacing key across models + N-account pooled cap sum + opt-out narrowing.
  let ag1 : HydratedProvider := {
    (default : HydratedProvider) with
    id := "r3-ag-1", providerType := "antigravity", name := "AG 1", enabled := true,
    hasOAuth := true, oauthFile := "ag1.json", boundOauthFile := "ag1.json", modelPrefix := "ag1",
    maxConcurrency? := some 2
  }
  let ag2 : HydratedProvider := {
    (default : HydratedProvider) with
    id := "r3-ag-2", providerType := "antigravity", name := "AG 2", enabled := true,
    hasOAuth := true, oauthFile := "ag2.json", boundOauthFile := "ag2.json", modelPrefix := "ag2",
    maxConcurrency? := some 3
  }
  let singleAgTargets := parseChainTargetsJson
    "[{\"provider_id\":\"antigravity\",\"model_id\":\"gemini-4-neon\"},{\"provider_id\":\"antigravity\",\"model_id\":\"claude-opus-5-5\"}]"
    #[] #[ag1] "http://127.0.0.1:8317" "cli-key" (some 10)
  let #[agM1, agM2] := singleAgTargets
    | failures := failures.push s!"R21 R3 SEC-12 expected 2 single-account Antigravity targets, got {singleAgTargets.size}"; return failures
  let pacingR3 ← newProxyPacingTracker
  let ok1 ← tryAcquireTargetSlot pacingR3 agM1 1
  let ok2 ← tryAcquireTargetSlot pacingR3 agM2 2
  let ok3 ← tryAcquireTargetSlot pacingR3 agM1 3
  releaseTargetSlot pacingR3 agM2
  let ok4 ← tryAcquireTargetSlot pacingR3 agM1 4
  if !ok1 || !ok2 || ok3 || !ok4 then
    failures := failures.push s!"R21 R3 SEC-12 single unpinned Antigravity account must share cap=2 across models: {ok1}/{ok2}/{ok3}/{ok4}"
  let pooledTargets := parseChainTargetsJson
    "[{\"provider_id\":\"antigravity\",\"model_id\":\"gemini-4-neon\"}]"
    #[] #[ag1, ag2] "http://127.0.0.1:8317" "cli-key" (some 10)
  let narrowedChain := filterChainTargetsForUserPrefs { id := "p", name := "p", targets := pooledTargets } #[("r3-ag-1", false)]
  if pooledTargets[0]?.bind (·.accountMaxConcurrency?) != some 5 ||
     narrowedChain.targets[0]?.bind (·.accountMaxConcurrency?) != some 3 then
    failures := failures.push s!"R21 R3 SEC-12 pooled Antigravity cap sum/opt-out mismatch: pooled={repr (pooledTargets[0]?.bind (·.accountMaxConcurrency?))} narrowed={repr (narrowedChain.targets[0]?.bind (·.accountMaxConcurrency?))}"

  return failures

/-- Round 4 adversarial regression coverage for R21:
    1) PROV11: Re-enrolling a previously deleted/disabled sidecar file completes immediately.
    2) PROV06: Per-provider usageGenerations: login completion for A does NOT drop or duplicate
       in-flight singleflight refresh for unrelated provider B.
    3) HTTP-08/HTTP-09/PROV07: Cross-mission X-Sandboxed-Execution-Key spoofing by memberA targeting
       memberB's mission neither exposes memberB's mission metadata nor pollutes memberB's views.
    4) HTTP-08/PROV06: Headerless HTTP 429 supersedes stale 200 healthy cache with pct_remaining=0,
       last_failure_reason=rate_limited_or_quota, and sample_count=1 on /api/model-routing/health.
    5) PROV10/PROV09: Persisted rejected_oauth_refresh_fingerprint surfaces needs_reauth/auth_failed
       on fresh hub (post-restart); `{authType}-sandboxed-{uuidA}.json` is protected from UUID row B.
    6) SEC-12/Pacing: recordObservedHeaders + tryAcquireTargetSlot + renderResolvedChainJson align on
       pacingAccountKey tgt when pacingAccountKey != tgt.accountId. -/
private def r21Round4Contract
    (r21App : CoreAppState) (r21Hub : ProviderRuntimeHub) (r21Tracker : ProviderHealthTracker)
    (r21Cds : IO.Ref (Array AccountCooldown)) (store : CoreStore) (root adminJwt memberAJwt memberBJwt : String)
    (memberBId : String) (tsRecent : String) (wallNow : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  let getStatusJson := fun (a : CoreAppState) (tok path : String) => do
    let raw := s!"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {tok}\r\n\r\n"
    let .ok req := parseRequest raw.toUTF8 none | throw (IO.userError s!"r21r4 parse failed: {path}")
    let .ok resp ← dispatchCoreRequest a req wallNow | throw (IO.userError s!"r21r4 upgrade: {path}")
    return (resp.status, (OrbBin.Json.parse (String.fromUTF8! resp.body)).toOption.getD .null)

  -- 1. PROV11: Re-enrolling a previously disabled orphan file (not in enabled-only beforeFiles) completes!
  let reEnrollFile := s!"{root}/auth-empty/kimi-r4-reenroll.json"
  IO.FS.writeFile reEnrollFile "{\"type\":\"kimi\",\"email\":\"reenroll@fixture.invalid\",\"access_token\":\"tok-old\",\"disabled\":true}"
  let expectedReId := fileAccountId "kimi" "kimi-r4-reenroll.json"
  try
    let beforeEn := ((← scanCliProxyAuthFiles).filter (fun af => !af.disabled)).map (fun af => (af.fileName, af.fingerprint))
    IO.FS.writeFile reEnrollFile "{\"type\":\"kimi\",\"email\":\"reenroll@fixture.invalid\",\"access_token\":\"tok-new\",\"disabled\":false}"
    let reSess : CliLoginSession := {
      sessionId := "r4-reenroll", providerSlug := "kimi", authFileType := "kimi",
      targetProvId? := none, stateToken := "st-re", authUrl := "u", flow := "device",
      createdSec := wallNow, beforeFiles := beforeEn, userId := ""
    }
    let reRes ← reconcileCliLoginCompletion r21Hub store root r21Cds (some r21Tracker) reSess wallNow
    if reRes.status != "completed" || (← getAIProvider? store expectedReId).isNone then
      failures := failures.push s!"R21 R4 PROV11 re-enrollment of disabled file failed: status={reRes.status}"
  finally
    try IO.FS.removeFile reEnrollFile catch _ => pure ()
    discard <| deleteAIProvider store expectedReId

  -- 2. PROV06: Per-provider usageGenerations: provider A login completion does NOT break provider B's in-flight refresh.
  let provBId := "r21-r4-prov-b"
  let provAFile := s!"{root}/auth-empty/kimi-r4-prova.json"
  let provAId := fileAccountId "kimi" "kimi-r4-prova.json"
  let provBProbes ← IO.mkRef (0 : Nat)
  let r4HubBase ← newProviderRuntimeHub
  let r4Hub : ProviderRuntimeHub := {
    r4HubBase with
    usageProbe? := some fun pid => do
      if pid == provBId then
        provBProbes.modify (· + 1)
        IO.sleep 150
        return .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 29)]
      return .obj #[("status", .str "connected"), ("usage_percent", JVal.nat 5)]
  }
  let r4HubApp : CoreAppState := { r21App with providerHub? := some r4Hub }
  try
    discard <| upsertAIProvider store {
      id := provBId, providerType := "openai", name := "R4 Prov B", enabled := true,
      apiKey := "sk-r4-b", updatedAt := tsRecent
    }
    let beforeA := ((← scanCliProxyAuthFiles).filter (fun af => !af.disabled)).map (fun af => (af.fileName, af.fingerprint))
    let bTask1 ← IO.asTask (prio := .dedicated) (getStatusJson r4HubApp adminJwt s!"/api/ai/providers/{provBId}/usage?force=true")
    IO.sleep 30
    -- Unrelated provider A completes login while B's probe is in flight:
    IO.FS.writeFile provAFile "{\"type\":\"kimi\",\"email\":\"prova@fixture.invalid\",\"access_token\":\"tok-prova\"}"
    let aSess : CliLoginSession := {
      sessionId := "r4-prova", providerSlug := "kimi", authFileType := "kimi",
      targetProvId? := none, stateToken := "st-a", authUrl := "u", flow := "device",
      createdSec := wallNow, beforeFiles := beforeA, userId := ""
    }
    discard <| reconcileCliLoginCompletion r4Hub store root r21Cds (some r21Tracker) aSess wallNow
    -- Second concurrent caller for B joins B's STILL-VALID singleflight task (probeCount stays 1) and cache is populated!
    let (_, bDoc2) ← getStatusJson r4HubApp adminJwt s!"/api/ai/providers/{provBId}/usage?force=true"
    discard <| IO.wait bTask1
    let (_, bCached) ← getStatusJson r4HubApp adminJwt s!"/api/ai/providers/{provBId}/usage?cached_only=true"
    if (← provBProbes.get) != 1 || bDoc2.fieldNat? "usage_percent" != some 29 || bCached.fieldNat? "usage_percent" != some 29 then
      failures := failures.push s!"R21 R4 PROV06 unrelated login broke provider B singleflight/cache: probes={← provBProbes.get} doc2={renderCompact bDoc2} cached={renderCompact bCached}"
  finally
    try IO.FS.removeFile provAFile catch _ => pure ()
    discard <| deleteAIProvider store provBId
    discard <| deleteAIProvider store provAId

  -- 3. HTTP-08/HTTP-09/PROV07: Spoofed X-Sandboxed-Execution-Key for memberB's mission neither leaks B metadata to A nor pollutes B.
  let vicMid := "r21-r4-vic-b"
  let spoofAcct := "r21-r4-spoof-acct"
  let spoofChain := "r21-r4-spoof-chain"
  let spoofApp : CoreAppState := {
    r21App with
    proxyMockTransport? := some fun _ =>
      pure (.ok {
        status := 200, headers := #[("Content-Type", "application/json")],
        body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}],\"usage\":{\"prompt_tokens\":40,\"completion_tokens\":10}}".toUTF8
      })
  }
  try
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| insertNewMission store {
      id := vicMid, title := "Victim B Secret", backend := "claudecode", status := "active",
      ownerUserId := memberBId, parentMissionId := "r21-r4-secret-parent", modelOverride := "",
      workingDirectory := root, createdAt := tsRecent, updatedAt := tsRecent
    }
    discard <| upsertAIProvider store {
      id := spoofAcct, providerType := "xai", name := "R4 Spoof", enabled := true,
      apiKey := "sk-r4-spoof", updatedAt := tsRecent
    }
    discard <| postJson spoofApp adminJwt "/api/model-routing/chains"
      (renderCompact (.obj #[
        ("id", .str spoofChain), ("name", .str "R4 Spoof Chain"),
        ("entries", .arr #[.obj #[("provider_id", .str "xai"), ("account_id", .str spoofAcct), ("model_id", .str "grok-r4")]])
      ])) wallNow
    let sBody := renderCompact (.obj #[("model", .str spoofChain), ("messages", .arr #[])])
    let sRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {memberAJwt}\r\nX-Sandboxed-Execution-Key: remote-launch:{vicMid}\r\nContent-Length: {sBody.utf8ByteSize}\r\n\r\n{sBody}"
    let .ok sReq := parseRequest sRaw.toUTF8 none | throw (IO.userError "r21r4 spoof req parse failed")
    let .ok sResp ← dispatchCoreRequest spoofApp sReq wallNow | throw (IO.userError "r21r4 spoof req upgrade")
    let (_, sumA) ← getStatusJson spoofApp memberAJwt "/api/ai/usage/summary?window=24h"
    let (_, sumB) ← getStatusJson spoofApp memberBJwt "/api/ai/usage/summary?window=24h"
    let (_, hlthB) ← getStatusJson spoofApp memberBJwt "/api/ai/proxy/health?window=24h"
    let rawA := renderCompact sumA
    if sResp.status != 200 || (rawA.splitOn vicMid).length > 1 || (rawA.splitOn "r21-r4-secret-parent").length > 1 ||
       (sumB.fieldOrNull "totals").fieldNat? "requests" != some 0 ||
       (hlthB.fieldOrNull "totals").fieldNat? "requests" != some 0 then
      failures := failures.push s!"R21 R4 spoofed execution key leaked or polluted victim B: st={sResp.status} sumA={rawA} sumB={renderCompact sumB} hlthB={renderCompact hlthB}"
  finally
    discard <| execParamQuery store.missionsDb "DELETE FROM missions WHERE id=?1;" #[vicMid]
    discard <| execParamQuery store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[spoofChain]
    discard <| deleteAIProvider store spoofAcct

  -- 4. HTTP-08/PROV06: Headerless HTTP 429 supersedes stale 200 healthy cache with sample_count=1 & remaining_quota_pct=0.
  let hlessId := "r21-r4-hless-429"
  let hlessBase ← newProviderRuntimeHub
  let hlessApp : CoreAppState := { r21App with providerHub? := some hlessBase }
  try
    discard <| upsertAIProvider store {
      id := hlessId, providerType := "openai", name := "R4 Headerless 429", enabled := true,
      apiKey := "sk-r4-hl", updatedAt := tsRecent
    }
    let hlHp : HydratedProvider := { (default : HydratedProvider) with id := hlessId, providerType := "openai", name := "R4 Headerless 429", hasApiKey := true, apiKey := "sk-r4-hl" }
    let hl429 ← fetchLiveProviderUsage hlHp (rawHttp? := some fun _ _ _ _ _ _ =>
      pure (.ok { status := 429, headers := #[], body := "{\"error\":{\"type\":\"insufficient_quota\"}}".toUTF8 }))
    let realNow ← nowEpoch
    let prev200 : CachedUsageEntry := {
      providerId := hlessId, fetchedSec := realNow - 60, fetchedIso := tsRecent,
      payload := .obj #[("status", .str "connected"), ("status_code", JVal.nat 200)],
      lastAttemptSec := realNow - 60, lastSuccessSec? := some (realNow - 60), lastSuccessIso? := some tsRecent
    }
    let mergedHl := mergeUsageRefreshResult (some prev200) hlessId hl429 realNow tsRecent
    hlessBase.mu.atomically do
      modify fun s => { s with usageEntries := #[mergedHl] }
    let (_, hlMr) ← getStatusJson hlessApp adminJwt "/api/model-routing/health"
    let hlRow := ((hlMr.asArr?.getD #[]).find? (·.fieldStr? "account_id" == some hlessId)).getD .null
    if hlRow.fieldNat? "sample_count" != some 1 || hlRow.fieldNat? "remaining_quota_pct" != some 0 ||
       hlRow.fieldBool? "is_degraded" != some true || hlRow.fieldBool? "is_healthy" != some false ||
       hlRow.fieldStr? "last_failure_reason" != some "rate_limited_or_quota" then
      failures := failures.push s!"R21 R4 HTTP-08 headerless 429 cache/sample_count mismatch: row={renderCompact hlRow}"
  finally
    discard <| deleteAIProvider store hlessId

  -- 5. PROV10/PROV09: Persisted rejected_oauth_refresh_fingerprint post-restart + `{type}-sandboxed-{uuid}.json` protection.
  let p10RstId := "r21-r4-p10-rst"
  let sbUuidA := "55555555-5555-4555-8555-555555555555"
  let sbUuidB := "66666666-6666-4666-8666-666666666666"
  let sbFile := s!"{root}/auth-empty/claude-sandboxed-{sbUuidA}.json"
  let origAi ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  IO.FS.writeFile sbFile "{\"type\":\"claude\",\"access_token\":\"tok-r4-sandboxed\"}"
  try
    let rejFp := anthropicRefreshTokenFingerprint "revoked-refresh-r4"
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
      (renderCompact (.arr #[.obj #[
        ("id", .str p10RstId), ("provider_type", .str "anthropic"), ("name", .str "R4 Revoked"),
        ("enabled", .bool true), ("rejected_oauth_refresh_fingerprint", .str rejFp),
        ("oauth", .obj #[("access_token", .str "tok-old"), ("refresh_token", .str "revoked-refresh-r4")])
      ]]))
    let freshHubBase ← newProviderRuntimeHub
    let rstCalls ← IO.mkRef (0 : Nat)
    let freshHub : ProviderRuntimeHub := {
      freshHubBase with
      usageHttp := fun _ _ _ _ _ _ _ => do rstCalls.modify (· + 1); return .ok (200, "", some (.obj #[]))
      rawUsageHttp? := some fun _ _ _ _ _ _ => do rstCalls.modify (· + 1); return .ok { status := 200, headers := #[], body := "{}".toUTF8 }
    }
    let freshApp : CoreAppState := { r21App with providerHub? := some freshHub }
    let (_, rstList) ← getStatusJson freshApp adminJwt s!"/api/ai/providers/{p10RstId}"
    let (_, rstMr) ← getStatusJson freshApp adminJwt "/api/model-routing/health"
    let rstMrRow := ((rstMr.asArr?.getD #[]).find? (·.fieldStr? "account_id" == some p10RstId)).getD .null
    let (_, rstPost) ← postJson freshApp adminJwt s!"/api/ai/providers/{p10RstId}/health" "{}" wallNow
    -- Round 5 PROV10: GET /usage on a persisted rejected refresh (even with omitted expires_at) MUST short-circuit to needs_reauth with 0 upstream calls!
    let (_, rstUsage) ← getStatusJson freshApp adminJwt s!"/api/ai/providers/{p10RstId}/usage"
    if (rstList.fieldOrNull "status").fieldStr? "type" != some "needs_reauth" ||
       rstMrRow.fieldStr? "account_state" != some "auth_failed" || rstMrRow.fieldStr? "login_status" != some "needs_reauth" ||
       rstPost.fieldStr? "status" != some "needs_reauth" || rstPost.fieldBool? "healthy" != some false ||
       rstUsage.fieldStr? "status" != some "needs_reauth" || (← rstCalls.get) != 0 then
      failures := failures.push s!"R21 R4/R5 PROV10 persisted rejected_oauth_refresh_fingerprint ignored post-restart: calls={← rstCalls.get} usage={renderCompact rstUsage} detail={renderCompact rstList} mr={renderCompact rstMrRow} post={renderCompact rstPost}"
    discard <| upsertAIProvider store {
      id := sbUuidB, providerType := "anthropic", name := "R4 SB B", enabled := true,
      updatedAt := tsRecent, cliProxyAuthFile := s!"claude-sandboxed-{sbUuidA}.json"
    }
    let hydSbB? := (← loadHydratedProviders store root).find? (·.id == sbUuidB)
    -- Round 5 PROV09: member=true branch of matchCredential? must ALSO refuse `{authType}-sandboxed-{uuidA}.json`!
    let sbFileInfo : CliAuthFileInfo := {
      (default : CliAuthFileInfo) with
      fileName := s!"claude-sandboxed-{sbUuidA}.json", authType := "claude", accessToken := "tok-r4-sandboxed"
    }
    let memberStolen? := matchCredential? #[sbFileInfo] sbUuidB true sbFileInfo.fileName "" "" "" false
    if hydSbB?.any (fun h => !h.oauthToken.isEmpty || !h.boundOauthFile.isEmpty) || memberStolen?.isSome then
      failures := failures.push s!"R21 R4/R5 PROV09 sandboxed-uuid file stolen by admin or member UUID B: hyd={repr hydSbB?} member={repr memberStolen?}"
    -- Round 5 HTTP-08: Anthropic OAuth 429 on /v1/messages + 200 on /api/oauth/usage must retain status_code=429 & degraded rate_limited_or_quota!
    let anthOa429Hp : HydratedProvider := {
      (default : HydratedProvider) with
      id := "r21-r5-anth-oa-429", providerType := "anthropic", name := "R5 Anth OA 429",
      hasOAuth := true, oauthToken := "oa-r5-429"
    }
    let anthOa429Res ← fetchLiveProviderUsage anthOa429Hp
      (managementHttp := fun _ url _ _ _ _ _ =>
        if url == "https://api.anthropic.com/api/oauth/usage" then
          pure (.ok (200, "", (OrbBin.Json.parse "{\"five_hour\":{\"utilization\":100,\"resets_at\":\"2026-11-29T00:00:00Z\"}}").toOption))
        else pure (.ok (404, "", none)))
      (rawHttp? := some fun _ _ _ _ _ _ =>
        pure (.ok { status := 429, headers := #[("anthropic-ratelimit-unified-5h-utilization", "1.0")], body := "{\"error\":{\"type\":\"rate_limit_error\"}}".toUTF8 }))
    -- Round 5 HTTP-08: Dual-credential xAI OAuth billing 500 + API-key 429 must agree on status_code=429 / connected / no error!
    let xaiDualHp : HydratedProvider := {
      (default : HydratedProvider) with
      id := "r21-r5-xai-dual", providerType := "xai", name := "R5 xAI Dual",
      hasOAuth := true, oauthToken := "xai-oa", hasApiKey := true, apiKey := "xai-key"
    }
    let xaiDualRes ← fetchLiveProviderUsage xaiDualHp
      (managementHttp := fun _ url _ _ _ _ _ =>
        if url == "https://api.x.ai/v1/api-key" then pure (.ok (429, "", none))
        else pure (.ok (500, "billing down", none)))
    if anthOa429Res.fieldNat? "status_code" != some 429 ||
       xaiDualRes.fieldNat? "status_code" != some 429 ||
       xaiDualRes.fieldStr? "status" != some "connected" ||
       (xaiDualRes.field? "error").isSome then
      failures := failures.push s!"R21 R5 HTTP-08 Anthropic OAuth 429 / dual xAI 429 mismatch: anth={renderCompact anthOa429Res} xai={renderCompact xaiDualRes}"
  finally
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origAi
    try IO.FS.removeFile sbFile catch _ => pure ()
    discard <| deleteAIProvider store sbUuidB

  -- 6. SEC-12/Pacing: recordObservedHeaders + tryAcquireTargetSlot + renderResolvedChainJson align on pacingAccountKey.
  let rpmTracker ← newProxyPacingTracker
  let unpinnedAg : ProviderTarget := {
    accountId := "cliproxyapi:antigravity:gemini-4-neon", provider := "antigravity",
    baseUrl := "http://127.0.0.1:8317", apiKey := "cli-key", modelId := "gemini-4-neon",
    sourceAccountIds := #["r4-ag-rpm"]
  }
  recordObservedHeaders rpmTracker (pacingAccountKey unpinnedAg) #[("x-ratelimit-limit-requests", "1")]
  let r1 ← tryAcquireTargetSlot rpmTracker unpinnedAg 1000
  let r2 ← tryAcquireTargetSlot rpmTracker unpinnedAg 1001
  releaseTargetSlot rpmTracker unpinnedAg
  let resJsonStr ← renderResolvedChainJson { id := "c", name := "c", targets := #[unpinnedAg] } (some rpmTracker)
  let resArr := ((OrbBin.Json.parse resJsonStr).toOption.getD .null).asArr?.getD #[]
  if !r1 || r2 || resArr[0]?.bind (·.fieldNat? "rpm_limit") != some 1 then
    failures := failures.push s!"R21 R4 SEC-12 observedKeyRpm pacing key mismatch: r1={r1} r2={r2} resolved={resJsonStr}"

  return failures

private def r21ProviderUsageTruthContract
    (app : CoreAppState) (store : CoreStore) (root adminJwt memberAJwt : String)
    (memberAId : String) (now : UInt64) : IO (Array String) := do
  let wallNow := now
  let tsRecent := formatEpochIso8601Utc (wallNow - 60)
  let tsOld := formatEpochIso8601Utc (wallNow - 48 * 3600)
  let .ok memberB ← createUserRecord store "r21-member-b" "r21-member-b-pw" "member"
      none none "2026-11-28T00:00:00Z"
    | throw (IO.userError "r21: memberB creation failed")
  let memberBJwt := mintSessionTokenV2 app.cfg.jwtSecret memberB.id memberB.role memberB.sessionEpoch (wallNow + 3600)
  let origAiProvs ← IO.FS.readFile s!"{root}/.sandboxed-sh/ai_providers.json"
  let prevOwner ← IO.getEnv "SANDBOXED_OAUTH_OWNER"
  let prevDisable ← IO.getEnv "CLAUDE_CODE_DISABLE_CLI_PROXY"
  let prevMgmtKey ← IO.getEnv "CLI_PROXY_MANAGEMENT_KEY"
  let prevGoogleEnv ← IO.getEnv "PROXY_GOOGLE_MAX_CONCURRENCY"
  let r21Hub ← newProviderRuntimeHub
  let r21Tracker ← newProviderHealthTracker
  let r21Cds ← IO.mkRef (#[] : Array AccountCooldown)
  let r21App : CoreAppState := {
    app with
    providerHub? := some r21Hub
    healthTracker? := some r21Tracker
    proxyCooldownsRef := r21Cds
  }
  let acctH8 := "r21-http08-acct"
  let mut failures : Array String := #[]
  try
    failures := failures ++ (← r21HttpAndUsageTruthContract r21App r21Hub r21Tracker r21Cds store root adminJwt memberAJwt memberBJwt memberAId memberB.id acctH8 tsRecent tsOld wallNow)
    failures := failures ++ (← r21CredentialAndConcurrencyContract r21App r21Hub r21Tracker r21Cds store root adminJwt memberAId acctH8 tsRecent wallNow)
    failures := failures ++ (← r21Round2Contract r21App r21Hub r21Tracker r21Cds store root adminJwt memberAJwt memberBJwt memberAId tsRecent wallNow)
    failures := failures ++ (← r21Round3Contract r21App r21Hub r21Tracker r21Cds store root adminJwt tsRecent wallNow)
    failures := failures ++ (← r21Round4Contract r21App r21Hub r21Tracker r21Cds store root adminJwt memberAJwt memberBJwt memberB.id tsRecent wallNow)
  finally
    IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json" origAiProvs
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_outcomes;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM proxy_usage;" #[]
    discard <| execParamQuery store.missionsDb "DELETE FROM missions WHERE id IN ('r21-m-a','r21-m-b');" #[]
    match prevOwner with
    | some v => setenvVar "SANDBOXED_OAUTH_OWNER" v
    | none => unsetenvVar "SANDBOXED_OAUTH_OWNER"
    match prevDisable with
    | some v => setenvVar "CLAUDE_CODE_DISABLE_CLI_PROXY" v
    | none => unsetenvVar "CLAUDE_CODE_DISABLE_CLI_PROXY"
    match prevMgmtKey with
    | some v => setenvVar "CLI_PROXY_MANAGEMENT_KEY" v
    | none => unsetenvVar "CLI_PROXY_MANAGEMENT_KEY"
    match prevGoogleEnv with
    | some v => setenvVar "PROXY_GOOGLE_MAX_CONCURRENCY" v
    | none => unsetenvVar "PROXY_GOOGLE_MAX_CONCURRENCY"
  return failures

/-- Category C4 proved-helper contract tests covering all 5 invariants wired directly into
    `ProviderUsageAndLogin` and `Proxy`:
    1. ms-vs-sec OAuth epoch normalization & idempotence (`#2148`)
    2. Deleted/disabled explicit account pin never resolving a sibling (`52e16ef9a`)
    3. Member account edit strictly preserving `globalEnabled` and `ownerRole` (`85ba29c22`)
    4. Single-cooling-target 429 immediate fail-fast (`#2260`)
    5. Atomic dual-store cooldown clear leaving zero cooling views (`#2282` / `#2159`). -/
private def c4ProviderCooldownAndEpochContract : IO (Array String) := do
  let mut failures : Array String := #[]
  -- 1. OAuth ms-vs-sec timestamp normalization (`#2148`)
  if jvalEpochSec? (.num "1795450000000") != some 1795450000 ||
     jvalEpochSec? (.str "1795450000000") != some 1795450000 ||
     jvalEpochSec? (.num "1795450000") != some 1795450000 then
    failures := failures.push "C4-1: jvalEpochSec? must normalize ms and preserve sec timestamps"
  if jvalEpochSec? (.num "10000000000") != some 10000000 ||
     jvalEpochSec? (.num "9999999999") != some 9999999999 then
    failures := failures.push "C4-1: jvalEpochSec? must enforce exact 10_000_000_000 threshold"
  if jvalEpochSec? (.num "18446744073709551616") != none ||
     jvalEpochSec? (.str "99999999999999999999999") != none then
    failures := failures.push "C4-1: jvalEpochSec? must return none on UInt64 overflow (n >= 2^64)"
  if jvalEpochSec? (.num "1795450000.5") != some 1795450000 ||
     jvalEpochSec? (.str "1795450000.5") != some 1795450000 ||
     jvalEpochSec? (.str "1795450000000.25") != some 1795450000 ||
     jvalEpochSec? (.str "1795450000.abc") != none then
    failures := failures.push "C4-1: jvalEpochSec? must handle fractional .num and .str consistently"
  let normOnce := Orb.HarnessCloudSpec.normalizeEpochSec 1795450000000
  let normTwice := Orb.HarnessCloudSpec.normalizeEpochSec normOnce.val
  if normOnce != normTwice || normOnce.val != 1795450000 then
    failures := failures.push s!"C4-1: normalizeEpochSec must be idempotent, got {normOnce.val} vs {normTwice.val}"
  let coolNow : UInt64 := 1795450000
  let msCooldown : AccountCooldown := {
    accountId := "acct-ms", untilEpoch := 1795453600000, reason := .rateLimit
  }
  if msCooldown.remainingSecs coolNow != 3600 then
    failures := failures.push s!"C4-1: AccountCooldown.remainingSecs must normalize ms epoch, got {msCooldown.remainingSecs coolNow}"
  -- Regression: soonestCooldown? must order mixed sec/ms cooldowns properly
  let secLater : AccountCooldown := { accountId := "acct-sec-later", untilEpoch := coolNow + 300, reason := .rateLimit }
  let msSooner : AccountCooldown := { accountId := "acct-ms-sooner", untilEpoch := (coolNow + 60) * 1000, reason := .rateLimit }
  if (soonestCooldown? #[secLater, msSooner]).map (·.accountId) != some "acct-ms-sooner" then
    failures := failures.push "C4-1: soonestCooldown? must order mixed sec/ms cooldowns by normalized epoch seconds"
  -- Regression: expired ms cooldown must NOT wedge snapshotActiveHealthCooldowns, syncCooldownsFromHealthTracker, or forwardProxyChain into 429
  let expiredMsTracker ← newProviderHealthTracker
  let expiredMsLegacyRef ← IO.mkRef #[
    { accountId := "c4-expired-ms-legacy", untilEpoch := (coolNow - 15) * 1000, reason := .rateLimit }
  ]
  expiredMsTracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := "c4-expired-ms", slotId := accountSlotId "c4-expired-ms",
      cooldown? := some { accountId := "c4-expired-ms", untilEpoch := (coolNow - 10) * 1000, reason := .rateLimit }
    }] }
  syncCooldownsFromHealthTracker expiredMsTracker expiredMsLegacyRef coolNow
  if !(← expiredMsLegacyRef.get).isEmpty || !(← snapshotActiveHealthCooldowns expiredMsTracker coolNow).isEmpty then
    failures := failures.push "C4-1: expired ms cooldown must expire in both tracker and legacy mirror"
  expiredMsTracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := "c4-expired-ms", slotId := accountSlotId "c4-expired-ms",
      cooldown? := some { accountId := "c4-expired-ms", untilEpoch := (coolNow - 10) * 1000, reason := .rateLimit }
    }] }
  let expiredMsHits ← IO.mkRef (0 : Nat)
  let expiredMsOut ← forwardProxyChain
    { id := "c4-expired-ms-chain", name := "c4-expired-ms",
      targets := #[{ accountId := "c4-expired-ms", provider := "openai",
                     baseUrl := "http://127.0.0.1:1", apiKey := "k-exp", modelId := "gpt-5" }] }
    "POST" "/v1/chat/completions" #[] "{}".toUTF8
    (mockTransport? := some fun _ => do
      expiredMsHits.modify (· + 1)
      return .ok { status := 200, headers := #[], body := "{}".toUTF8 })
    (healthTracker? := some expiredMsTracker)
    (nowEpoch? := some coolNow)
  if expiredMsOut.status != 200 || (← expiredMsHits.get) != 1 then
    failures := failures.push s!"C4-1: expired ms cooldown wedged forwardProxyChain into status={expiredMsOut.status} hits={← expiredMsHits.get}"
  -- Regression: stepHealthAttemptPure with ms nowEpoch & ms rec0.cooldown?.untilEpoch must preserve active cooldown normalized to seconds
  let stepMsNow : UInt64 := coolNow * 1000
  let stepMsUntil : UInt64 := (coolNow + 180) * 1000
  let stepMsAcct := "c4-step-ms"
  let stepMsHst : ProviderHealthState := {
    transientThreshold := 2
    routeGeneration := 1
    accounts := #[{
      accountId := stepMsAcct
      slotId := accountSlotId stepMsAcct
      cooldown? := some { accountId := stepMsAcct, untilEpoch := stepMsUntil, reason := .rateLimit }
    }]
  }
  let stepMsSlice : Orb.HarnessCloud.ProviderAttemptSliceState := {
    firstByteCommitted := 0
    pinnedAccountId := 0
    attemptsUsed := 0
    transientStreak := 0
    routeGeneration := 1
    cooldownUntilEpoch := 0
  }
  let (stepMsHst1, _, stepMsVerdict1, _) :=
    stepHealthAttemptPure stepMsHst stepMsSlice stepMsAcct 500 #[] "" false 2 1 stepMsNow
  let preservedCool? := (stepMsHst1.accounts.find? (·.accountId == stepMsAcct)).bind (·.cooldown?)
  if stepMsVerdict1 != 2 || preservedCool?.map (·.untilEpoch) != some (coolNow + 180) then
    failures := failures.push s!"C4-1: stepHealthAttemptPure dropped or failed to normalize active ms cooldown: verdict={stepMsVerdict1} until={preservedCool?.map (·.untilEpoch)}"
  let (stepMsHst2, _, _, _) :=
    stepHealthAttemptPure { stepMsHst with accounts := #[] } stepMsSlice stepMsAcct 429 #[("Retry-After", "60")] "" false 2 1 stepMsNow
  let trippedCool? := (stepMsHst2.accounts.find? (·.accountId == stepMsAcct)).bind (·.cooldown?)
  if trippedCool?.map (·.untilEpoch) != some (coolNow + 60) then
    failures := failures.push s!"C4-1: stepHealthAttemptPure mixed ms nowEpoch with sec cooldown: got {trippedCool?.map (·.untilEpoch)}"
  let (_, _, expiredSliceVerdict, _) :=
    stepHealthAttemptPure { stepMsHst with accounts := #[] } { stepMsSlice with cooldownUntilEpoch := (coolNow - 10) * 1000 } stepMsAcct 200 #[] "" false 2 1 coolNow
  if expiredSliceVerdict != 1 then
    failures := failures.push s!"C4-1: stepHealthAttemptPure failed to normalize slice.cooldownUntilEpoch: verdict={expiredSliceVerdict}"
  let (_, _, streamCutCool?) :=
    stepStreamCutHealthPure { transientThreshold := 1, routeGeneration := 1, accounts := #[] } stepMsAcct 0 stepMsNow
  match streamCutCool? with
  | some c =>
    if c.untilEpoch ≤ coolNow || c.untilEpoch ≥ Orb.HarnessCloudSpec.epochMsThreshold then
      failures := failures.push s!"C4-1: stepStreamCutHealthPure mixed ms nowEpoch with sec cooldown: until={c.untilEpoch}"
  | none =>
    failures := failures.push "C4-1: stepStreamCutHealthPure failed to emit cooldown on threshold trip"
  let msNowCoolTracker ← newProviderHealthTracker
  msNowCoolTracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := stepMsAcct, slotId := accountSlotId stepMsAcct,
      cooldown? := some { accountId := stepMsAcct, untilEpoch := coolNow + 90, reason := .rateLimit }
    }] }
  let msNowOut ← forwardProxyChain
    { id := "c4-ms-now-chain", name := "c4-ms-now",
      targets := #[{ accountId := stepMsAcct, provider := "openai",
                     baseUrl := "http://127.0.0.1:1", apiKey := "k-ms", modelId := "gpt-5" }] }
    "POST" "/v1/chat/completions" #[] "{}".toUTF8
    (mockTransport? := some fun _ => pure (.ok { status := 200, headers := #[], body := "{}".toUTF8 }))
    (healthTracker? := some msNowCoolTracker)
    (nowEpoch? := some stepMsNow)
  if msNowOut.status != 429 || lookupHeader? msNowOut.headers "retry-after" != some "90" then
    failures := failures.push s!"C4-1: forwardProxyChain failed to normalize ms nowEpoch?: status={msNowOut.status} ra={lookupHeader? msNowOut.headers "retry-after"}"

  -- 2. Deleted/disabled explicit account pin never resolves sibling (`52e16ef9a`)
  let siblingHp : HydratedProvider := { (default : HydratedProvider) with
    id := "c4-sibling", providerType := "openai", enabled := true, hasApiKey := true, apiKey := "k-sib" }
  let disabledPinHp : HydratedProvider := { siblingHp with id := "c4-disabled-pin", enabled := false }
  let activePinHp : HydratedProvider := { siblingHp with id := "c4-active-pin", enabled := true }
  let deletedPinChainJson := renderCompact (.arr #[.obj #[
    ("provider_id", .str "openai"), ("account_id", .str "c4-deleted-pin"), ("model_id", .str "gpt-5")]])
  let disabledPinChainJson := renderCompact (.arr #[.obj #[
    ("provider_id", .str "openai"), ("account_id", .str "c4-disabled-pin"), ("model_id", .str "gpt-5")]])
  let activePinChainJson := renderCompact (.arr #[.obj #[
    ("provider_id", .str "openai"), ("account_id", .str " c4-active-pin "), ("model_id", .str "gpt-5")]])
  let defaultPinChainJson := renderCompact (.arr #[.obj #[
    ("provider_id", .str "openai"), ("account_id", .str "  DEFAULT  "), ("model_id", .str "gpt-5")]])
  if !(parseChainTargetsJson deletedPinChainJson #[] #[siblingHp]).isEmpty then
    failures := failures.push "C4-2: deleted explicit pin in saved chain must never fall back to provider sibling"
  if !(parseChainTargetsJson disabledPinChainJson #[] #[disabledPinHp, siblingHp]).isEmpty then
    failures := failures.push "C4-2: disabled explicit pin in saved chain must never fall back to provider sibling"
  if (parseChainTargetsJson activePinChainJson #[] #[activePinHp, siblingHp]).map (·.accountId) != #["c4-active-pin"] then
    failures := failures.push "C4-2: trimmed enabled explicit pin in saved chain must resolve its own account"
  if (parseChainTargetsJson defaultPinChainJson #[] #[siblingHp]).isEmpty then
    failures := failures.push "C4-2: case-insensitive default selector in saved chain must resolve enabled provider sibling"
  let pinTargets : Array ProviderTarget := #[
    { accountId := "c4-disabled-pin", provider := "OpenAI", baseUrl := "http://127.0.0.1:1", apiKey := "k-dis", modelId := "gpt-5" },
    { accountId := "c4-sibling", provider := "OpenAI", baseUrl := "http://127.0.0.1:1", apiKey := "k-sib", modelId := "gpt-5" }
  ]
  if (resolvePinnedTarget "c4-deleted-pin" "openai" pinTargets).isSome then
    failures := failures.push "C4-2: Proxy.resolvePinnedTarget must return none for deleted pin"
  if (resolvePinnedTarget "c4-disabled-pin" "openai" pinTargets #["c4-disabled-pin"]).isSome then
    failures := failures.push "C4-2: Proxy.resolvePinnedTarget must return none for disabled pin without sibling fallback"
  if (resolvePinnedTarget "  DEFAULT " "openai" pinTargets #["c4-disabled-pin"]).map (·.accountId) != some "c4-sibling" then
    failures := failures.push "C4-2: Proxy.resolvePinnedTarget must match providerType case-insensitively for default selector"
  if (resolvePinnedTarget "c4-active-pin" "openai" #[]).isSome ||
     (resolvePinnedTarget "default" "openai" #[]).isSome then
    failures := failures.push "C4-2: Proxy.resolvePinnedTarget must return none on empty candidate array"
  let pinHits ← IO.mkRef (0 : Nat)
  let pinOut ← forwardProxyChain { id := "c4-pin-chain", name := "c4-pin", targets := pinTargets }
    "POST" "/v1/chat/completions" #[] "{}".toUTF8
    (mockTransport? := some fun _ => do
      pinHits.modify (· + 1)
      return .ok { status := 200, headers := #[], body := "{}".toUTF8 })
    (pinnedAccount? := some "c4-deleted-pin")
  if pinOut.status != 503 || (← pinHits.get) != 0 then
    failures := failures.push s!"C4-2: forwardProxyChain with deleted explicit pin must fail closed with 0 hits, got status={pinOut.status} hits={← pinHits.get}"
  -- Regression: explicit pin at index >= 16 must NOT be dropped by capProxyTargets
  let mut deepTargets : Array ProviderTarget := #[]
  for i in [0:20] do
    deepTargets := deepTargets.push {
      accountId := s!"c4-deep-{i}", provider := "openai",
      baseUrl := "http://127.0.0.1:1", apiKey := "k-deep", modelId := "gpt-5"
    }
  let deepHitAcct ← IO.mkRef ""
  let deepOut ← forwardProxyChain { id := "c4-deep-chain", name := "c4-deep", targets := deepTargets }
    "POST" "/v1/chat/completions" #[] "{}".toUTF8
    (mockTransport? := some fun tgt => do
      deepHitAcct.set tgt.accountId
      return .ok { status := 200, headers := #[], body := "{}".toUTF8 })
    (pinnedAccount? := some "c4-deep-18")
  if deepOut.status != 200 || (← deepHitAcct.get) != "c4-deep-18" then
    failures := failures.push s!"C4-2: explicit pin at index 18 must resolve before capProxyTargets, got status={deepOut.status} acct={← deepHitAcct.get}"
  -- Regression: explicit pin disabled in healthTracker must fail closed (503), never sibling fallback
  let disabledPinTracker ← newProviderHealthTracker
  disabledPinTracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := "c4-disabled-pin", slotId := accountSlotId "c4-disabled-pin", disabledByProvider := true
    }] }
  let disPinHits ← IO.mkRef (0 : Nat)
  let disPinOut ← forwardProxyChain { id := "c4-dis-pin-chain", name := "c4-dis-pin", targets := pinTargets }
    "POST" "/v1/chat/completions" #[] "{}".toUTF8
    (mockTransport? := some fun _ => do
      disPinHits.modify (· + 1)
      return .ok { status := 200, headers := #[], body := "{}".toUTF8 })
    (healthTracker? := some disabledPinTracker)
    (pinnedAccount? := some "c4-disabled-pin")
  if disPinOut.status != 503 || (← disPinHits.get) != 0 then
    failures := failures.push s!"C4-2: disabled explicit pin must fail closed 503 with 0 hits, got status={disPinOut.status} hits={← disPinHits.get}"

  -- 3. Member account edit strictly preserves `globalEnabled` and `ownerRole` (`85ba29c22`)
  let govDisabled := projectMemberGovernanceState disabledPinHp (some true)
    (requestedGlobalEnabled? := some true) (requestedOwnerRole? := some "member") (displayName? := some " Member Alias ")
  if govDisabled.globalEnabled != false || govDisabled.ownerRole != "admin" ||
     govDisabled.userEnabled != true || govDisabled.displayName != "Member Alias" then
    failures := failures.push s!"C4-3: member edit overwrote globalEnabled/ownerRole on disabled account: {repr govDisabled}"
  let govEnabled := projectMemberGovernanceState siblingHp (some false)
    (requestedGlobalEnabled? := some false) (requestedOwnerRole? := some "member")
  if govEnabled.globalEnabled != true || govEnabled.ownerRole != "admin" || govEnabled.userEnabled != false then
    failures := failures.push s!"C4-3: member opt-out overwrote globalEnabled/ownerRole: {repr govEnabled}"
  let memberRendered := renderMemberHydratedProviderJv disabledPinHp "OpenAI 1" (some true)
  if memberRendered.fieldBool? "globally_enabled" != some false ||
     memberRendered.fieldBool? "user_enabled" != some true ||
     memberRendered.fieldBool? "effective_enabled" != some false ||
     memberRendered.fieldStr? "name" != some "OpenAI 1" then
    failures := failures.push "C4-3: renderMemberHydratedProviderJv must derive governance fields via projectMemberGovernanceState"

  -- 4. Single-cooling-target 429 immediate fail-fast (`#2260`)
  let singleTarget : ProviderTarget := {
    accountId := "c4-single-cool", provider := "anthropic",
    baseUrl := "http://127.0.0.1:1", apiKey := "k-cool", modelId := "claude-opus-5-5"
  }
  let singleChain : RoutingChain := { id := "c4-single", name := "c4-single", targets := #[singleTarget] }
  let coolPlan := planChain singleChain #[{ accountId := "c4-single-cool", untilEpoch := coolNow + 120, reason := .rateLimit }] coolNow
  if coolPlan.retryDecision coolNow != .failFast429 120 then
    failures := failures.push s!"C4-4: single cooling target must classify as failFast429 120, got {repr (coolPlan.retryDecision coolNow)}"
  let coolTracker ← newProviderHealthTracker
  coolTracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := "c4-single-cool", slotId := accountSlotId "c4-single-cool",
      cooldown? := some { accountId := "c4-single-cool", untilEpoch := coolNow + 90, reason := .rateLimit }
    }] }
  let singleHits ← IO.mkRef (0 : Nat)
  let coolOut ← forwardProxyChain singleChain "POST" "/v1/messages" #[] "{}".toUTF8
    (mockTransport? := some fun _ => do
      singleHits.modify (· + 1)
      return .ok { status := 200, headers := #[], body := "{}".toUTF8 })
    (healthTracker? := some coolTracker)
    (nowEpoch? := some coolNow)
  if coolOut.status != 429 || (← singleHits.get) != 0 ||
     lookupHeader? coolOut.headers "retry-after" != some "90" then
    failures := failures.push s!"C4-4: single cooling target forwardProxyChain must fail fast 429 with Retry-After=90 and 0 hits, got status={coolOut.status} hits={← singleHits.get} ra={lookupHeader? coolOut.headers "retry-after"}"
  -- Regression: when all cooling targets have .usageLimit, forwardProxyChain preserves usageLimitReply
  let usageLimitTracker ← newProviderHealthTracker
  usageLimitTracker.health.atomically do
    modify fun s => { s with accounts := #[{
      accountId := "c4-single-cool", slotId := accountSlotId "c4-single-cool",
      cooldown? := some { accountId := "c4-single-cool", untilEpoch := coolNow + 600, reason := .usageLimit, label := "5-hour window" }
    }] }
  let ulOut ← forwardProxyChain singleChain "POST" "/v1/messages" #[] "{}".toUTF8
    (mockTransport? := some fun _ => pure (.ok { status := 200, headers := #[], body := "{}".toUTF8 }))
    (healthTracker? := some usageLimitTracker)
    (nowEpoch? := some coolNow)
  let ulBodyStr := String.fromUTF8? ulOut.body |>.getD ""
  if ulOut.status != 429 || lookupHeader? ulOut.headers "retry-after" != some "600" ||
     !containsSubstring ulBodyStr "usage_limit_reached" then
    failures := failures.push s!"C4-4: forwardProxyChain must preserve usageLimitReply when all cooling targets are usageLimit, got status={ulOut.status} body={ulBodyStr}"

  -- 5. Dual-store atomic cooldown clear (`#2282` / `#2159`)
  let dualTracker ← newProviderHealthTracker
  let dualLegacyRef ← IO.mkRef #[
    { accountId := "c4-dual-target", untilEpoch := coolNow + 600, reason := .rateLimit },
    { accountId := "c4-dual-other", untilEpoch := coolNow + 600, reason := .rateLimit }
  ]
  dualTracker.health.atomically do
    modify fun s => { s with accounts := #[
      { accountId := "c4-dual-target", slotId := accountSlotId "c4-dual-target", parkedQuota := true,
        cooldown? := some { accountId := "c4-dual-target", untilEpoch := coolNow + 600, reason := .rateLimit } },
      { accountId := "c4-dual-other", slotId := accountSlotId "c4-dual-other",
        cooldown? := some { accountId := "c4-dual-other", untilEpoch := coolNow + 600, reason := .rateLimit } }
    ] }
  clearAccountCooldowns (some dualTracker) dualLegacyRef (· == "c4-dual-target")
  let postPrimary ← snapshotActiveHealthCooldowns dualTracker coolNow
  let postSecondary ← dualLegacyRef.get
  let postDual : Orb.HarnessCloudSpec.DualCooldownStore := {
    primary := postPrimary.toList.map fun c => { accountId := c.accountId, untilEpoch := Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch }
    secondary := postSecondary.toList.map fun c => { accountId := c.accountId, untilEpoch := Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch }
  }
  if Orb.HarnessCloudSpec.hasCoolingEntry postDual (· == "c4-dual-target") then
    failures := failures.push "C4-5: clearAccountCooldowns left a stale cooling entry in primary or secondary store"
  if !postPrimary.any (·.accountId == "c4-dual-other") || !postSecondary.any (·.accountId == "c4-dual-other") then
    failures := failures.push "C4-5: clearAccountCooldowns must preserve unrelated account cooldowns in both stores"
  return failures

/-- `orb-deploy` runs this suite on the production host. A test that sets a fixture management key
    without its own sidecar URL must not reach the real CLIProxyAPI on 8317 (five wrong keys ban
    127.0.0.1 and lock production Core out of the sidecar). -/
def checkHermeticSidecarDefault : IO Unit := do
  let prior ← IO.getEnv "CLI_PROXY_API_BASE_URL"
  unsetenvVar "CLI_PROXY_API_BASE_URL"
  try
    let base ← resolveCliProxyBaseUrl
    if base != hermeticCliProxyBaseUrl then
      throw (IO.userError s!"hermetic tests must not default to a live CLIProxyAPI sidecar, got {base}")
  finally
    match prior with
    | some v => setenvVar "CLI_PROXY_API_BASE_URL" v
    | none => unsetenvVar "CLI_PROXY_API_BASE_URL"

/-- Exercise the public route with the normal SQLite store and an inert vendor adapter.
    The fake exchange cancels a poll in flight to exercise the persistence fence. -/
private def vibeContract (store : CoreStore) (root : String) : IO Unit := do
  let baseHub ← newProviderRuntimeHub
  let cooldowns ← IO.mkRef (#[] : Array AccountCooldown)
  let cancel ← IO.mkRef (pure () : IO Unit)
  let starts ← IO.mkRef (0 : Nat)
  let exchanges ← IO.mkRef (0 : Nat)
  let http : UsageHttp := fun method url bearer body _ _ _ => do
    if method == "POST" && url.endsWith "/sign-in" then
      unless (body.bind (·.fieldStr? "code_challenge_method")) == some "S256" &&
          (body.bind (·.fieldStr? "code_challenge")).any (·.length == 43) do
        return .error "missing challenge"
      starts.modify (· + 1)
      return .ok (200, "", some (.obj #[("process_id", .str "abc"),
        ("sign_in_url", .str "https://console.mistral.ai/approve"),
        ("poll_url", .str "https://console.mistral.ai/api/vibe/sign-in/abc"),
        ("expires_at", .str "2099-01-01T00:00:00Z")]))
    if method == "GET" && url.endsWith "/abc" then
      return .ok (200, "", some (.obj #[("status", .str "completed"), ("exchange_token", .str "fixture-ticket")]))
    if method == "POST" && url.endsWith "/abc/exchange" then
      exchanges.modify (· + 1)
      let during ← cancel.get
      during
      return .ok (200, "", some (.obj #[("api_key", .str "fixture-vibe-key")]))
    if url.endsWith "/whoami" && bearer == some "fixture-vibe-key" then
      return .ok (200, "", some (.obj #[("plan_name", .str "INDIVIDUAL")]))
    if url.contains "billing.vibeUsage" then
      let .ok j := OrbBin.Json.parse "[{\"result\":{\"data\":{\"json\":{\"usage_percentage\":37.2}}}}]"
        | return .error "fixture"
      return .ok (200, "", some j)
    return .error "unexpected URL"
  let hub := { baseHub with usageHttp := http }
  let call (method path : String) (payload : JVal) (admin : Bool) : IO (Nat × JVal) := do
    let route := "/api/ai/providers/" ++ path
    let some (status, _, bytes) ← dispatchProviderAndAiRoute hub store root 3000 none cooldowns
        method route route (renderCompact payload).toUTF8 "fixture-admin" admin false
      | throw (IO.userError "missing Vibe route")
    let .ok j := parseBytes bytes | throw (IO.userError "invalid Vibe response")
    if (renderCompact j).contains "fixture-" then throw (IO.userError "Vibe response leaked credential")
    return (status, j)
  let legacyDir := s!"{root}/vibe-legacy"
  IO.FS.createDirAll legacyDir
  let .ok legacy ← openCoreStore legacyDir | throw (IO.userError "legacy Vibe store")
  let .ok managed ← openManagedComputeStore s!"{legacyDir}/managed_compute.db"
    | throw (IO.userError "legacy Vibe managed store")
  try
    let record : AIProviderRecord := {
      id := "legacy-vibe", providerType := "mistral", name := "Vibe", enabled := true,
      apiKey := "fixture-legacy-key", updatedAt := "" }
    IO.ofExcept (← upsertAIProvider legacy record)
    IO.FS.writeFile s!"{legacyDir}/ai_providers.json" (renderCompact (.arr #[.obj #[
      ("id", .str record.id), ("provider_type", .str "mistral"),
      ("api_key", .str record.apiKey), ("mistral_subscription", .bool true)]]))
    let hydrate := OrbCore.LegacyHydrate.hydrateLegacyDataDir legacyDir legacyDir legacy managed "" false
    hydrate
    let got := (← loadHydratedProviders legacy legacyDir).find? (·.id == record.id)
    unless got.any (fun h => h.mistralSubscription && h.apiKey == record.apiKey) do
      throw (IO.userError "legacy Vibe subscription was lost")
    IO.ofExcept (← upsertAIProvider legacy { record with apiKey := "fixture-replacement" })
    IO.ofExcept (← upsertAIProvider legacy record)
    hydrate
    if (← getAIProvider? legacy record.id).any (·.mistralSubscription) then
      throw (IO.userError "legacy Vibe marker resurrected after manual edit")
  finally
    closeCoreStore legacy
    closeManagedComputeStore managed
  let req := JVal.obj #[("provider", .str "mistral")]
  let (denied, _) ← call "POST" "mistral-login" req false
  unless denied == 403 && (← starts.get) == 0 do throw (IO.userError "Vibe member access")
  let start (payload : JVal) : IO String := do
    let (200, reply) ← call "POST" "mistral-login" payload true | throw (IO.userError "Vibe start")
    let some id := reply.fieldStr? "session_id" | throw (IO.userError "Vibe session missing")
    return "mistral-login/" ++ id
  let first ← start req
  cancel.set (do discard <| call "DELETE" first .null true)
  let (_, failed) ← call "GET" first .null true
  unless failed.fieldStr? "status" == some "failed" && !(← listAIProviders store).any (·.mistralSubscription) do
    throw (IO.userError "cancelled Vibe login committed")
  cancel.set (pure ())
  let second ← start req
  for _ in [:2] do
    let (_, reply) ← call "GET" second .null true
    unless reply.fieldStr? "status" == some "completed" do throw (IO.userError "Vibe login failed")
  unless (← exchanges.get) == 2 do throw (IO.userError "Vibe exchange replayed")
  let some saved := (← listAIProviders store).find? (·.mistralSubscription)
    | throw (IO.userError "missing saved subscription")
  let some hp := (← loadHydratedProviders store root).find? (·.id == saved.id)
    | throw (IO.userError "missing hydrated subscription")
  unless saved.apiKey != "fixture-vibe-key" && hp.apiKey == "fixture-vibe-key" do
    throw (IO.userError "Vibe key must round-trip through encrypted storage")
  let row := renderHydratedProviderJv hp
  unless row.fieldBool? "uses_oauth" == some true && !(renderCompact row).contains "fixture-vibe-key" do
    throw (IO.userError "Vibe credential projection")
  let some (cookie, _) := vibeCookie? "other=ignore; ory_session_s=a; csrftoken=b"
    | throw (IO.userError "valid console session rejected")
  let usage ← fetchLiveProviderUsage { hp with mistralCookie := cookie } http
  unless cookie == "ory_session_s=a; csrftoken=b" && usage.fieldBool? "mistral_verified" == some true &&
      usage.field? "mistral_monthly_used_percent" == some (.num "37.2") do
    throw (IO.userError "Vibe plan and usage")
  let reconnect ← start (req.setField "provider_id" (.str saved.id))
  IO.ofExcept (← upsertAIProvider store { saved with apiKey := "fixture-manual-key" })
  let (_, changed) ← call "GET" reconnect .null true
  unless changed.fieldStr? "status" == some "failed" &&
      (← getAIProvider? store saved.id).any (fun p => !p.mistralSubscription && p.apiKey == "fixture-manual-key") do
    throw (IO.userError "Vibe reconnect replaced a manual key")
  IO.ofExcept (← deleteAIProvider store saved.id)

private def daybreakHardwareKeyContract (app : CoreAppState) (store : CoreStore)
    (jwt providerId cyberRoute : String) (now : UInt64) : IO (Array String) := do
  let mut failures : Array String := #[]
  -- Hardware-key (YubiKey) Daybreak sign-in records timestamp, preserves it across reserve toggles, and clears on non-HW reconnect.
  IO.ofExcept (← OrbCore.Cyber.recordHardwareKeySignIn store providerId "2026-12-19T10:00:00Z" false)
  let hwView ← getJson app jwt cyberRoute now
  let (_, hwReserved) ← putJson app jwt cyberRoute "{\"access\":\"daybreak\",\"reserved\":true}" now
  IO.ofExcept (← OrbCore.Cyber.clearHardwareKeySignIn store providerId)
  let hwCleared ← getJson app jwt cyberRoute now
  unless hwView.fieldStr? "hardware_key_authenticated_at" == some "2026-12-19T10:00:00Z" &&
      hwReserved.fieldStr? "hardware_key_authenticated_at" == some "2026-12-19T10:00:00Z" &&
      hwCleared.fieldStr? "hardware_key_authenticated_at" == none &&
      OrbCore.ProviderUsageAndLogin.ensureOAuthPromptLogin "https://auth.openai.com/oauth/authorize?client_id=abc&state=s1" ==
        "https://auth.openai.com/oauth/authorize?client_id=abc&state=s1&prompt=login" &&
      OrbCore.ProviderUsageAndLogin.ensureOAuthPromptLogin "https://auth.openai.com/oauth/authorize?prompt=consent&state=s1" ==
        "https://auth.openai.com/oauth/authorize?prompt=login&state=s1" do
    failures := failures.push s!"daybreak hardware key sign-in metadata/url: hw={renderCompact hwView} res={renderCompact hwReserved} clr={renderCompact hwCleared}"
  return failures

private def staleQuotaCooldownReconcileContract : IO (Array String) := do
  let mut failures : Array String := #[]
  -- 1. Human-readable cooldown formatting (never raw 156417s).
  if formatCooldownDuration 45 != "45s" then
    failures := failures.push s!"formatCooldownDuration 45 expected 45s, got {formatCooldownDuration 45}"
  if formatCooldownDuration 312 != "5m 12s" then
    failures := failures.push s!"formatCooldownDuration 312 expected 5m 12s, got {formatCooldownDuration 312}"
  if formatCooldownDuration 900 != "15m" then
    failures := failures.push s!"formatCooldownDuration 900 expected 15m, got {formatCooldownDuration 900}"
  if formatCooldownDuration 8100 != "2h 15m" then
    failures := failures.push s!"formatCooldownDuration 8100 expected 2h 15m, got {formatCooldownDuration 8100}"
  if formatCooldownDuration 156417 != "1d 19h" then
    failures := failures.push s!"formatCooldownDuration 156417 expected 1d 19h, got {formatCooldownDuration 156417}"
  -- 2. Stale Dec 14 weekly cooldown (retry_at Dec 19 = 1797672097) vs live Codex wham/usage
  --    showing new window (reset_at Dec 22 = 1797925587, 2% used, allowed=true, limit_reached=false).
  let liveCodex2Pct : JVal := .obj #[
    ("status", .str "connected"),
    ("status_code", JVal.nat 200),
    ("codex_source", .str "usage"),
    ("codex_allowed", .bool true),
    ("codex_limit_reached", .bool false),
    ("optimize_windows", .arr #[.obj #[
      ("key", .str "weekly"),
      ("pct_used", .num "2"),
      ("pct_remaining", JVal.nat 98),
      ("reset_at", .str "2026-12-22T07:46:27Z")
    ]])
  ]
  if !shouldAutoClearStaleQuotaCooldown liveCodex2Pct (some "credential_quota") 156417 (some 1797672097) then
    failures := failures.push "stale weekly quota cooldown must auto-clear when live usage moved to a new 2%-used window"
  if !shouldAutoClearStaleQuotaCooldown liveCodex2Pct (some "quota") 7200 none then
    failures := failures.push "long quota cooldown (>=30m) must auto-clear when live usage has >=10% remaining"
  -- 3. Guardrails: must NOT clear real exhausted/near-exhausted quota, short rate limits, or auth errors.
  let liveCodex100Pct : JVal := .obj #[
    ("status", .str "connected"),
    ("status_code", JVal.nat 200),
    ("codex_allowed", .bool false),
    ("codex_limit_reached", .bool true),
    ("optimize_windows", .arr #[.obj #[
      ("key", .str "weekly"),
      ("pct_used", .num "100"),
      ("pct_remaining", JVal.nat 0),
      ("reset_at", .str "2026-12-19T09:21:37Z")
    ]])
  ]
  if shouldAutoClearStaleQuotaCooldown liveCodex100Pct (some "credential_quota") 156417 (some 1797672097) then
    failures := failures.push "genuinely exhausted quota (100% used) must NOT auto-clear"
  let liveCodex95PctSameWin : JVal := .obj #[
    ("status", .str "connected"),
    ("status_code", JVal.nat 200),
    ("codex_allowed", .bool true),
    ("codex_limit_reached", .bool false),
    ("optimize_windows", .arr #[.obj #[
      ("key", .str "weekly"),
      ("pct_used", .num "95"),
      ("pct_remaining", JVal.nat 5),
      ("reset_at", .str "2026-12-19T09:21:37Z")
    ]])
  ]
  if shouldAutoClearStaleQuotaCooldown liveCodex95PctSameWin (some "credential_quota") 7200 (some 1797672097) then
    failures := failures.push "near-exhausted quota (95% used, same window) must NOT auto-clear"
  if shouldAutoClearStaleQuotaCooldown liveCodex2Pct (some "rate_limit") 156417 (some 1797672097) then
    failures := failures.push "non-quota rate_limit cooldown must NOT auto-clear via quota reconciliation"
  if shouldAutoClearStaleQuotaCooldown liveCodex2Pct (some "auth_failure") 156417 (some 1797672097) then
    failures := failures.push "auth_failure cooldown must NOT auto-clear via quota reconciliation"
  if shouldAutoClearStaleQuotaCooldown liveCodex2Pct (some "quota") 300 (some 1797925587) then
    failures := failures.push "short (<30m) cooldown in same window must NOT auto-clear"
  return failures

def run : IO Unit := do
  checkHermeticSidecarDefault
  checkNativeCanary
  let fixtureRaw ← IO.FS.readFile "shared/orb-spec/fixtures/provider-response-contract.json"
  let .ok fixture := OrbBin.Json.parse fixtureRaw
    | throw (IO.userError "provider-response-contract fixture parse failed")
  let cases := (fixture.fieldArr? "providers").getD #[]
  if cases.isEmpty then throw (IO.userError "provider contract fixture is empty")
  let root := s!"/tmp/orb-provider-contract-{← newUuidV4}"
  IO.FS.createDirAll s!"{root}/.sandboxed-sh"
  IO.FS.createDirAll s!"{root}/auth-empty"
  let previousAuthDir ← IO.getEnv "CLI_PROXY_AUTH_DIR"
  setenvVar "CLI_PROXY_AUTH_DIR" s!"{root}/auth-empty"
  try
    -- Vibe creates a private encryption key. Keep it out of the legacy
    -- provider fixtures, which deliberately exercise a store without one.
    let vibeRoot := s!"{root}/vibe"
    IO.FS.createDirAll s!"{vibeRoot}/.sandboxed-sh"
    let .ok vibeStore ← openCoreStore s!"{vibeRoot}/.sandboxed-sh"
      | throw (IO.userError "Vibe contract store open failed")
    try
      vibeContract vibeStore vibeRoot
    finally
      closeCoreStore vibeStore
    let .ok store ← openCoreStore s!"{root}/.sandboxed-sh"
      | throw (IO.userError "provider contract store open failed")
    try
      savedChainAccountDeletion store root
      nativeGrantContract store
      memberNativeCatalog store root
      r21aGoogleAcquisition
      r21aAdapterReplays store root
      IO.FS.writeFile s!"{root}/.sandboxed-sh/ai_providers.json"
        (renderCompact (.arr (cases.map (·.fieldOrNull "provider"))))
      let baseHub ← newProviderRuntimeHub
      let hub := { baseHub with usageProbe? := some (fun _ => pure (.obj #[("status", .str "connected"), ("usage_percent", JVal.nat 3)])) }
      let managedRef ← IO.mkRef ({} : ManagedFleetState)
      let chainsRef ← IO.mkRef (#[] : Array RoutingChain)
      let cooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
      let seqRef ← IO.mkRef (1 : UInt64)
      let cfg : CoreConfig := {
        workingDir := root
        dashboardPassword := "provider-contract-fixture-password"
        jwtSecret := "provider-contract-fixture-jwt-secret-0123456789"
      }
      let app : CoreAppState := {
        cfg := cfg, store := store, searchIdx? := none,
        managedRef := managedRef, chainsRef := chainsRef,
        proxyCooldownsRef := cooldownsRef, seqRef := seqRef, providerHub? := some hub
      }
      let now : UInt64 := 1700001000
      -- Protected provider routes require a live named user, not a subjectless
      -- legacy token whose authority was supplied by the bootstrap fallback.
      let .ok admin ← createUserRecord store "provider-admin" cfg.dashboardPassword "admin"
          none none "2026-11-16T00:00:00Z"
        | throw (IO.userError "provider contract admin creation failed")
      let jwt := mintSessionTokenV2 cfg.jwtSecret admin.id admin.role admin.sessionEpoch (now + 3600)
      let mut failures : Array String := #[]
      let .ok member ← createUserRecord store "vpn-settings-member" "vpn-member-fixture-password" "member"
          none none "2026-11-16T00:00:00Z"
        | throw (IO.userError "VPN settings member creation failed")
      nativeGatewayContract app member.id root now
      relayParkContract
      buildHistoryContract
      localAntigravityGrantContract app admin member root now
      let memberJwt := mintSessionTokenV2 cfg.jwtSecret member.id member.role member.sessionEpoch (now + 3600)
      let a : HydratedProvider := { (default : HydratedProvider) with
        id := "fixture-a"
        providerType := "openai"
        enabled := true
        hasApiKey := true
        apiKey := "synthetic-a" }
      let b := { a with id := "fixture-b", apiKey := "synthetic-b" }
      let entry := "[{\"provider_id\":\"openai\",\"account_id\":\"fixture-b\",\"model_id\":\"gpt-5\"}]"
      let target := (parseChainTargetsJson entry #[] #[a, b])[0]?
      unless target.any (fun t => t.accountId == b.id && t.apiKey == b.apiKey) do
        failures := failures.push "An explicitly selected account must supply its own credential"
      unless (parseChainTargetsJson entry #[] #[a, { b with enabled := false }]).isEmpty do
        failures := failures.push "A disabled selected account must not resolve another login"
      let inlineEntry := renderCompact (.arr #[.obj #[("provider_id", .str "openai"),
        ("account_id", .str b.id), ("model_id", .str "fixture-model"), ("api_key", .str "synthetic-inline")]])
      unless (parseChainTargetsJson inlineEntry #[] #[a, { b with enabled := false }]).isEmpty do
        failures := failures.push "Inline chain settings cannot override a disabled account pin"
      let sidecarAccount := { b with
        hasApiKey := false
        apiKey := ""
        hasOAuth := true
        oauthFile := "selected.json"
        boundOauthFile := "selected.json"
        modelPrefix := "selected" }
      let viaOwner := (parseChainTargetsJson entry #[] #[a, sidecarAccount] "http://127.0.0.1:8317" "fixture-sidecar")[0]?
      unless viaOwner.any (fun t => t.modelId == "selected/gpt-5" &&
          t.sidecarCredential?.any (fun c => c.file == "selected.json" && c.modelPrefix == "selected")) do
        failures := failures.push "A pinned sidecar account must use the selected credential’s model namespace"
      let nativeOnly := { sidecarAccount with providerType := "antigravity", nativeOnly := true }
      let routedGoogle := { nativeOnly with id := "other-google", nativeOnly := false }
      let emptyGoogle := { routedGoogle with hasOAuth := false, oauthFile := "", boundOauthFile := "" }
      let googleEntry := "[{\"provider_id\":\"antigravity\",\"model_id\":\"agy-model-high\"}]"
      let selectedGoogle := "[{\"provider_id\":\"antigravity\",\"account_id\":\"fixture-b\",\"model_id\":\"agy-model-high\"}]"
      let targetsFor := fun entry accounts => parseChainTargetsJson entry #[] accounts "http://127.0.0.1:8317" "fixture-sidecar"
      unless (targetsFor selectedGoogle #[nativeOnly, routedGoogle]).isEmpty &&
          (targetsFor googleEntry #[nativeOnly]).isEmpty &&
          (targetsFor googleEntry #[nativeOnly, emptyGoogle]).isEmpty &&
          (targetsFor googleEntry #[{ nativeOnly with enabled := false }, emptyGoogle]).isEmpty &&
          !(targetsFor googleEntry #[]).isEmpty &&
          !(targetsFor googleEntry #[nativeOnly, routedGoogle]).isEmpty do
        failures := failures.push "A restricted Antigravity account must stay out of explicit and fallback proxy chains"
      let duplicate := { sidecarAccount with id := "fixture-c" }
      unless (accountRoutingFile #[sidecarAccount, duplicate] sidecarAccount).isEmpty do
        failures := failures.push "Two accounts claiming one file must lose routing authority"
      let legacy := { sidecarAccount with boundOauthFile := "" }
      let viaDisplay := (parseChainTargetsJson entry #[] #[a, legacy] "http://127.0.0.1:8317" "fixture-sidecar")[0]?
      unless viaDisplay.any (fun t => t.sidecarCredential?.any (fun c => c.file.isEmpty)) do
        failures := failures.push "A display-only OAuth file must never authorize account VPN routing"
      let vpnSettings := "/api/settings/airvpn"
      let accountRoute := "/api/ai/providers/missing-account/vpn"
      for path in [vpnSettings, accountRoute, "/api/ai/providers/missing-account/alternative-routers"] do
        let (anonymous, _) ← putJson app "" path "{}" now
        let (memberCode, _) ← putJson app memberJwt path "{}" now
        if anonymous != 401 || memberCode != 403 then
          failures := failures.push s!"VPN settings authority {path}: anonymous={anonymous}, member={memberCode}"
      let ownerRow : AIProviderRecord := {
        id := "vpn-owner-fixture"
        name := "Owner fixture"
        providerType := "openai"
        apiKey := "fixture-only"
      }
      IO.ofExcept (← upsertAIProvider store ownerRow)
      let routerRoute := s!"/api/ai/providers/{ownerRow.id}/alternative-routers"
      let (notOwner, _) ← putJson app memberJwt routerRoute "{\"allowed\":false}" now
      if notOwner != 403 then failures := failures.push s!"A shared VPN does not confer router ownership: {notOwner}"
      let (wrongType, _) ← putJson app jwt routerRoute "{\"allowed\":false}" now
      if wrongType != 409 then failures := failures.push s!"Router access rejects an authorized write for an unrelated provider type: {wrongType}"
      let ownerRoute := s!"/api/ai/providers/{ownerRow.id}/vpn"
      let ownRoute ← getJson app memberJwt ownerRoute now
      unless ownRoute.fieldBool? "can_configure" == some true do
        failures := failures.push "A member can configure a shared provider"
      let testPool ← Std.Mutex.new ({} : AccountVpnPool.PoolState)
      let (memberCode, saved) ← putJson { app with vpnPool? := some testPool } memberJwt ownerRoute
        "{\"mode\":\"vpn\",\"country\":\"NL\"}" now
      let adminView ← getJson app jwt ownerRoute now
      unless memberCode == 200 && saved.fieldStr? "country" == some "NL" &&
          adminView.fieldStr? "country" == some "NL" do
        failures := failures.push "An administrator must see the shared country saved by a member"
      -- `/api/ai/providers/:id/cyber-access` (`docs/specs/subscription-cyber-access.md`): anyone
      -- who sees the account reads the mark; only an admin sets it or reserves the account.
      let subRow : AIProviderRecord := {
        id := "cyber-sub-fixture", name := "Codex subscription fixture", providerType := "openai",
        enabled := true, apiKey := "cli-proxy-managed" }
      IO.ofExcept (← upsertAIProvider store subRow)
      let cyberRoute := s!"/api/ai/providers/{subRow.id}/cyber-access"
      let unmarked ← getJson app memberJwt cyberRoute now
      unless unmarked.fieldStr? "access" == some "none" && unmarked.fieldStr? "available" == some "daybreak" &&
          unmarked.fieldBool? "reserved" == some false && (unmarked.field? "source") == some .null do
        failures := failures.push s!"cyber-access GET of an unmarked account: {renderCompact unmarked}"
      let (memberPut, _) ← putJson app memberJwt cyberRoute "{\"access\":\"daybreak\"}" now
      let (wrongFamily, wrongBody) ← putJson app jwt cyberRoute "{\"access\":\"cvp\"}" now
      let (badBody, _) ← putJson app jwt cyberRoute "{\"access\":\"maybe\"}" now
      let (reserveUnmarked, _) ← putJson app jwt cyberRoute "{\"access\":\"none\",\"reserved\":true}" now
      let (apiKeyPut, _) ← putJson app jwt s!"/api/ai/providers/{ownerRow.id}/cyber-access" "{\"access\":\"daybreak\"}" now
      let (missingPut, _) ← putJson app jwt "/api/ai/providers/missing-account/cyber-access" "{\"access\":\"daybreak\"}" now
      let (anonPut, _) ← putJson app "" cyberRoute "{\"access\":\"daybreak\"}" now
      unless memberPut == 403 && wrongFamily == 400 && wrongBody.fieldStr? "error" == some "cyber_access_not_applicable" &&
          badBody == 400 && reserveUnmarked == 400 && apiKeyPut == 409 && missingPut == 404 && anonPut == 401 do
        failures := failures.push s!"cyber-access PUT refusals: member={memberPut} family={wrongFamily} bad={badBody} reserveUnmarked={reserveUnmarked} apiKey={apiKeyPut} missing={missingPut} anon={anonPut}"
      let (markCode, marked) ← putJson app jwt cyberRoute "{\"access\":\"daybreak\",\"reserved\":true}" now
      let (remarkCode, remarked) ← putJson app jwt cyberRoute "{\"access\":\"daybreak\"}" now
      let memberView ← getJson app memberJwt cyberRoute now
      let listed := (((← getJson app memberJwt "/api/ai/providers" now).asArr?.getD #[]).find?
        (·.fieldStr? "id" == some subRow.id)).bind (·.field? "cyber_access")
      unless markCode == 200 && marked.fieldStr? "access" == some "daybreak" && marked.fieldStr? "source" == some "operator" &&
          marked.fieldBool? "reserved" == some true &&
          -- A PUT without `reserved` keeps the saved choice.
          remarkCode == 200 && remarked.fieldBool? "reserved" == some true &&
          memberView == remarked && listed == some remarked do
        failures := failures.push s!"cyber-access mark/reserve round trip: {markCode} {renderCompact marked} {remarkCode} {renderCompact remarked} list={listed.map renderCompact}"
      let (clearCode, cleared) ← putJson app jwt cyberRoute "{\"access\":\"none\"}" now
      let (remark2, again) ← putJson app jwt cyberRoute "{\"access\":\"daybreak\"}" now
      unless clearCode == 200 && cleared.fieldStr? "access" == some "none" && cleared.fieldBool? "reserved" == some false &&
          -- Clearing the mark also clears the reserve: marking again starts unreserved.
          remark2 == 200 && again.fieldBool? "reserved" == some false do
        failures := failures.push s!"cyber-access clear: {clearCode} {renderCompact cleared} {remark2} {renderCompact again}"
      failures := failures ++ (← daybreakHardwareKeyContract app store jwt subRow.id cyberRoute now)
      discard <| putJson app jwt cyberRoute "{\"access\":\"none\"}" now
      IO.ofExcept (← deleteAIProvider store subRow.id)
      let configuredIdentities := fun (session : String) => do
        let rows := (← getJson app session "/api/ai/providers" now).asArr?.getD #[]
        return (rows.filter (·.fieldBool? "has_credentials" == some true)).map fun row =>
          (row.fieldStr? "id", row.fieldStr? "provider_type", row.fieldBool? "enabled",
           (row.fieldOrNull "status").fieldStr? "type")
      unless (← configuredIdentities memberJwt) == (← configuredIdentities jwt) do
        failures := failures.push "Both sessions list the same configured IDs, types, global state and credential status"
      let listRow : String → IO JVal := fun session => do
        let rows := (← getJson app session "/api/ai/providers" now).asArr?.getD #[]
        pure ((rows.find? (·.fieldStr? "id" == some ownerRow.id)).getD .null)
      let inChooser : String → IO Bool := fun session => do
        let catalog ← getJson app session "/api/providers" now
        pure (((catalog.fieldArr? "configured_ids").getD #[]).contains (.str ownerRow.id))
      let (prefCode, _) ← putJson app memberJwt (s!"/api/ai/providers/{ownerRow.id}/preference")
        "{\"enabled\":false}" now
      unless prefCode == 200 && (← listRow memberJwt).fieldBool? "user_enabled" == some false &&
          (← listRow jwt).fieldBool? "user_enabled" == some true &&
          !(← inChooser memberJwt) && (← inChooser jwt) do
        failures := failures.push "Personal preference persists on list reload and filters only the member's chooser"
      IO.ofExcept (← upsertAIProvider store { ownerRow with apiKey := "synthetic-rotated" })
      if (← upsertAIProvider store ownerRow (memberEdit := true)).isOk then
        failures := failures.push "A concurrent shared settings edit cannot restore an owner credential"
      IO.ofExcept (← upsertAIProvider store { ownerRow with enabled := false })
      if (← upsertAIProvider store ownerRow (memberEdit := true)).isOk then
        failures := failures.push "A stale member edit cannot restore the previous global state"
      let disabledMember ← listRow memberJwt
      let disabledAdmin ← listRow jwt
      let (reorderCode, reordered) ← postJson app memberJwt "/api/ai/providers/reorder"
        (renderCompact (.obj #[("ids", .arr #[.str ownerRow.id])])) now
      let reorderedAccount := (reordered.asArr?.getD #[]).find? (·.fieldStr? "id" == some ownerRow.id)
      unless reorderCode == 200 && reorderedAccount == some (← listRow memberJwt) &&
          reorderedAccount.any (fun row => row.fieldBool? "user_enabled" == some false) do
        failures := failures.push "Reordering preserves the member's disabled account, preference and redaction"
      let detail ← getJson app memberJwt s!"/api/ai/providers/{ownerRow.id}" now
      unless detail.fieldStr? "id" == some ownerRow.id && detail.fieldBool? "user_enabled" == some false &&
          (detail.field? "base_url").isNone do
        failures := failures.push "A member can reopen the redacted details of a disabled shared account"
      unless disabledMember.fieldStr? "id" == some ownerRow.id &&
          disabledAdmin.fieldStr? "id" == some ownerRow.id &&
          disabledMember.fieldBool? "enabled" == some false &&
          disabledAdmin.fieldBool? "effective_enabled" == some false &&
          (disabledMember.fieldOrNull "status").fieldStr? "type" == some "connected" &&
          (disabledMember.field? "base_url").isNone &&
          (← getJson app memberJwt ownerRoute now).fieldStr? "country" == some "NL" do
        failures := failures.push "Both sessions retain the disabled configured account and its shared VPN country"
      let legacyFile := s!"{root}/.sandboxed-sh/ai_providers.json"
      IO.FS.rename legacyFile (legacyFile ++ ".saved")
      try
        let dbMember ← listRow memberJwt
        let dbAdmin ← listRow jwt
        unless dbMember.fieldStr? "id" == some ownerRow.id &&
            dbMember.fieldBool? "user_enabled" == some false && dbAdmin.fieldBool? "user_enabled" == some true &&
            dbMember.fieldBool? "globally_enabled" == some false && (dbMember.field? "base_url").isNone do
          failures := failures.push "Database-only list retains disabled accounts with the same redaction and preferences"
      finally
        IO.FS.rename (legacyFile ++ ".saved") legacyFile
      let (enableCode, _) ← putJson app memberJwt s!"/api/ai/providers/{ownerRow.id}" "{\"enabled\":true}" now
      let pinned := renderCompact (.arr #[.obj #[("provider_id", .str "openai"),
        ("account_id", .str ownerRow.id), ("model_id", .str "fixture-model")]])
      unless enableCode == 403 && !(← inChooser jwt) &&
          (parseChainTargetsJson pinned (← listAIProviders store) (← loadHydratedProviders store root)).isEmpty do
        failures := failures.push "Global disable excludes pinned inference targets and chooser options"
      IO.ofExcept (← upsertAIProvider store { ownerRow with enabled := false, apiKey := "", providerType := "custom" })
      let (hiddenCode, _) ← putJson app memberJwt ownerRoute "{\"mode\":\"direct\"}" now
      unless hiddenCode == 403 && (← listRow memberJwt) == .null &&
          (← listRow jwt).fieldBool? "has_credentials" == some false do
        failures := failures.push "Only the operator sees this unconfigured placeholder"
      IO.ofExcept (← deleteAIProvider store ownerRow.id)
      let (missing, _) ← putJson app jwt accountRoute "{}" now
      if missing != 404 then failures := failures.push "VPN admin route must resolve the selected account"
      let settings ← getJson app jwt vpnSettings now
      if settings.fieldBool? "api_key_configured" != some false then
        failures := failures.push "VPN admin settings must expose the initial configuration status"
      let listed ← getJson app jwt "/api/ai/providers" now
      let items := listed.asArr?.getD #[]
      if items.size != cases.size then failures := failures.push "provider list row count"
      for c in cases do
        let input := c.fieldOrNull "provider"
        let id := (input.fieldStr? "id").getD ""
        let expected := (c.fieldStr? "expected_status").getD ""
        let detail ← getJson app jwt s!"/api/ai/providers/{id}" now
        let listItem := (items.find? (fun v => v.fieldStr? "id" == some id)).getD .null
        for (surface, actual) in #[("list", listItem), ("detail", detail)] do
          if (actual.fieldOrNull "status").fieldStr? "type" != some expected then
            failures := failures.push s!"{surface} status for {id}: expected {expected}"
          if actual.fieldBool? "enabled" != input.fieldBool? "enabled" then
            failures := failures.push s!"{surface} disabled/enabled state for {id}"
          if (actual.field? "api_key").isSome then
            failures := failures.push s!"{surface} exposes api_key"
          if ((renderCompact actual).splitOn "fixture-only-no-live-access").length != 1 then
            failures := failures.push s!"{surface} exposes fixture credential"
      -- The same pure projector is used after the real wham transport completes.
      -- Assert field values AND JSON types, including absent versus explicit zero.
      for c in (fixture.fieldArr? "codex").getD #[] do
        let name := (c.fieldStr? "name").getD "unnamed"
        let (fields, windows, _) := projectCodexUsage (c.fieldOrNull "upstream")
        let projected := JVal.obj fields
        for (key, expected) in (c.fieldOrNull "expected").asObj?.getD #[] do
          if projected.field? key != some expected then
            failures := failures.push s!"Codex {name}: {key} value/type"
        for key in ((c.fieldArr? "absent_fields").getD #[]).filterMap JVal.asStr? do
          if (projected.field? key).isSome then
            failures := failures.push s!"Codex {name}: {key} must remain absent"
        -- Optimize has an intentionally separate ISO string reset contract.
        if name == "both windows retain numeric epoch seconds" then
          let expectedResets := ((c.fieldArr? "expected_optimize_resets").getD #[]).filterMap JVal.asStr?
          if expectedResets.size != 2 ||
             windows.map (fun w => (w.fieldStr? "reset_at").getD "") != expectedResets then
            failures := failures.push "Codex optimize reset_at must retain exact ISO values"
          -- Exercise cached-only HTTP serialization using the production projection.
          -- This fixture account has an API key, NOT OAuth: even an accidental
          -- fetch cannot enter the hardcoded OAuth wham HTTP request branch.
          let payload := JVal.obj (fields ++ #[("status", .str "needs_reauth")])
          hub.mu.atomically do
            modify fun state => { state with usageEntries := #[{
              providerId := "10000000-0000-4000-8000-000000000002",
              fetchedSec := 1, fetchedIso := "1970-01-01T00:00:01Z", payload := payload
            }] }
          -- Metadata replay after the rejection is present must not erase it.
          -- Dead login: the list and detail rows report the reconnect state for
          -- that account only; the other accounts stay connected.
          let relisted := (← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]
          let redetail ← getJson app jwt "/api/ai/providers/10000000-0000-4000-8000-000000000002" now
          let statusOf := fun (v : JVal) => (v.fieldOrNull "status").fieldStr? "type"
          let dead := relisted.filter (fun v => statusOf v == some "needs_reauth")
          if dead.map (·.fieldStr? "id") != #[some "10000000-0000-4000-8000-000000000002"] ||
             statusOf redetail != some "needs_reauth" then
            failures := failures.push "a rejected login must show needs_reauth on its own row only"
          if (relisted.filter (fun v => statusOf v == some "connected")).size != 5 then
            failures := failures.push "other credentialed accounts must stay connected"
          -- Evidence from real proxied requests: a login CLIProxyAPI could not use marks the
          -- OAuth-only accounts of that type; a refused key marks that account. Clearing
          -- the evidence (a request served, a completed login) restores `connected`.
          let needsReauth := fun (rows : Array JVal) =>
            (rows.filter (fun v => statusOf v == some "needs_reauth")).filterMap (·.fieldStr? "id")
          let setEvidence := fun (sql : String) => discard <| execParamQuery store.missionsDb sql #[]
          setEvidence "INSERT INTO provider_auth_health(account_key,code,observed_at) VALUES('cliproxyapi:anthropic','auth_unavailable','t0'),('10000000-0000-4000-8000-000000000005','invalid_api_key','t0');"
          let observed := needsReauth ((← getJson app jwt "/api/ai/providers" now).asArr?.getD #[])
          if observed.qsort (· < ·) != #["10000000-0000-4000-8000-000000000001", "10000000-0000-4000-8000-000000000002",
              "10000000-0000-4000-8000-000000000005"] then
            failures := failures.push s!"a login refused on a real request must show needs_reauth: {observed}"
          if statusOf (← getJson app jwt "/api/ai/providers/10000000-0000-4000-8000-000000000001" now) != some "needs_reauth" then
            failures := failures.push "provider detail must use the same request evidence"
          setEvidence "DELETE FROM provider_auth_health;"
          if needsReauth ((← getJson app jwt "/api/ai/providers" now).asArr?.getD #[]) != #["10000000-0000-4000-8000-000000000002"] then
            failures := failures.push "cleared request evidence must restore connected"
          let cached ← getJson app jwt
            "/api/ai/providers/10000000-0000-4000-8000-000000000002/usage?cached_only=true" now
          if cached.fieldInt? "codex_primary_reset_at" != some 1740001800 ||
             cached.fieldInt? "codex_secondary_reset_at" != some 1740604800 then
            failures := failures.push "cached Codex HTTP reset fields must be numeric epochs"
          if cached.fieldStr? "status" != some "needs_reauth" then
            failures := failures.push "provider metadata must not clear a cached authentication rejection"
      failures := failures ++ (← replayReconnect app store root jwt now hub)
      failures := failures ++ (← reconcileNegatives hub store root cooldownsRef)
      failures := failures ++ (← antigravityReconnectClearsPerModelKeys hub store root cooldownsRef)
      failures := failures ++ (← healthCooldownOwners app jwt cooldownsRef)
      failures := failures ++ (← sidecarParkedHealthContract app root jwt cooldownsRef)
      let r26Tracker ← newProviderHealthTracker
      let r26App := { app with healthTracker? := some r26Tracker }
      failures := failures ++ (← r26DisabledProviderHealthContract r26App jwt r26Tracker)
      failures := failures ++ (← r26SidecarToggleAndOrphanContract app root jwt)
      failures := failures ++ (← proxyHealthClientShapeContract app store jwt now)
      failures := failures ++ (← usageSummaryClientShapeContract app store jwt now)
      failures := failures ++ (← providerUsageFetchersContract)
      failures := failures ++ (← routingCatalogContract app root jwt now)
      failures := failures ++ (← routingChainProbeContract app jwt now)
      failures := failures ++ (← customDiscoveryContract app jwt now)
      failures := failures ++ (← c4ProviderCooldownAndEpochContract)
      let r8Now ← nowEpoch
      let r8Jwt := mintSessionTokenV2 cfg.jwtSecret admin.id admin.role admin.sessionEpoch (r8Now + 3600)
      let r8MemberJwt := mintSessionTokenV2 cfg.jwtSecret member.id member.role member.sessionEpoch (r8Now + 3600)
      failures := failures ++ (← v2RoutingEndToEndContract app store root jwt memberJwt cooldownsRef now)
      failures := failures ++ (← r8DualStoreClearAndRequestEvidenceContract app store root r8Jwt r8MemberJwt member.id hub cooldownsRef)
      failures := failures ++ (← r21ProviderUsageTruthContract app store root r8Jwt r8MemberJwt member.id r8Now)
      failures := failures ++ (← v1LocalHarnessAndChainRefreshContract app store root jwt now)
      failures := failures ++ (← staleQuotaCooldownReconcileContract)
      if !failures.isEmpty then
        throw (IO.userError ("provider response contract failures:\n" ++ String.intercalate "\n" failures.toList))
    finally
      closeCoreStore store
  finally
    match previousAuthDir with
    | some value => setenvVar "CLI_PROXY_AUTH_DIR" value
    | none => unsetenvVar "CLI_PROXY_AUTH_DIR"
    IO.FS.removeDirAll root

end OrbCore.ProviderContractTests
