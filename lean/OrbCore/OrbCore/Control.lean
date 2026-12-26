/-
  OrbCore.Control: Pure-Lean Core HTTP/WS Gateway (`sandboxed-sh`), Fail-Closed Startup Security,
  JWT Subprotocol Auth (`:80/api/console/ws`), Privilege Lease Verification, Mission Control,
  Automations & Model-Routing Dispatcher (`0 import Lean`, `0 sorryAx`).
-/
import OrbCore.ProcessState
import Std.Sync.Mutex
import Std.Data.HashMap
import LeanSys
import Orb.Kernel
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.PrivdShared
import OrbBin.GitWorkspace
import OrbBin.ClaudeControl
import OrbBin.HarnessProxy
import OrbNode.FileBrowser
import OrbCore.Spec
import OrbCore.Store
import OrbCore.MissionSettings
import OrbCore.Search
import OrbCore.Harness
import OrbCore.Proxy
import OrbCore.ProxyModelRouting
import OrbCore.ModelLifecycle
import OrbCore.Cyber
import OrbCore.Skills
import OrbCore.AuthSidecar
import OrbCore.Managed
import OrbCore.MemoryAndCloud
import OrbCore.HarnessSessionRegistry
import OrbCore.QueueCont
import OrbCore.R7Core
import OrbCore.TelemetryAndVoice
import OrbCore.MacTether
import OrbCore.LegacyHydrate
import OrbCore.SecretAndApproval
import OrbCore.RemoteFleetAndRelay
import OrbCore.ManagedProviderSealing
import OrbCore.AirVpnSettings
import OrbCore.AccountVpnApi
import OrbCore.AccountVpnRelay
import OrbCore.NativeGoalApproval
import OrbCore.AutoPlacement
import OrbCore.RemoteDispatch
import OrbCore.Previews
import OrbCore.ErrorClass
import OrbCore.FaultUpstream
import OrbCore.LaunchAdmission
import OrbCore.MachineTransfer
import OrbCore.ProjectFilesAndController
import OrbCore.CloudHttpAndWorker
import OrbCore.ProviderUsageAndLogin
import OrbCore.ResourcesAndSystem
import OrbCore.DevOperator
import OrbCore.McpGateway
import OrbCore.Maintenance
import OrbCore.GoogleAiPlanAccounts
import OrbNetLeaf.TlsHttp
import OrbNetLeaf.Pty
import OrbNetLeaf.Gzip

namespace OrbCore.Control

open LeanSys.Posix
open LeanSys.Http
open LeanSys.WebSocket
open LeanSys.Auth
open LeanSys.Codec
open Orb.Kernel
open OrbBin.Json
open OrbBin.PosixExt
open OrbCore.Spec
open OrbCore.Store
open OrbCore.Search
open OrbCore.Harness
open OrbCore.Proxy
open OrbCore.Cyber
open OrbCore.Skills
open OrbCore.AuthSidecar
open OrbCore.Managed
open OrbCore.MemoryAndCloud
open OrbCore.HarnessSessionRegistry
open OrbCore.QueueCont
open OrbCore.R7Core
open OrbCore.TelemetryAndVoice
open OrbCore.MacTether
open OrbCore.LegacyHydrate
open OrbCore.SecretAndApproval
open OrbCore.RemoteFleetAndRelay
open OrbCore.RemoteDispatch
open OrbCore.ProjectFilesAndController
open OrbCore.CloudHttpAndWorker
open OrbCore.ProviderUsageAndLogin
open OrbCore.ResourcesAndSystem
open OrbCore.McpGateway
open OrbNetLeaf.TlsHttp

/-- Core runtime configuration parsed from environment variables (`HOST`, `PORT`, `WORKING_DIR`,
    `DEV_MODE`, `DASHBOARD_PASSWORD`, `JWT_SECRET`, `SANDBOXED_USERS`, `ALLOW_INSECURE_REMOTE_DEV_AUTH`). -/
structure CoreConfig where
  instanceName               : String := ""
  nativeSubscriptionEnabled  : Bool := false
  /-- `ORB_LOCAL_ANTIGRAVITY_ENABLED=1`: missions placed on a user's computer may run
      Antigravity on Core's accounts (`/api/control/missions/:id/antigravity-grant`). -/
  localAntigravityEnabled    : Bool := false
  devGrantIssuerHost         : String := "orbcore.thomas.md"
  host                       : String := "127.0.0.1"
  port                       : UInt16 := 3000
  workingDir                 : String := "."
  devMode                    : Bool   := false
  allowInsecureRemoteDevAuth : Bool   := false
  dashboardPassword          : String := ""
  jwtSecret                  : String := ""
  usersJson                  : String := ""
  maxIterations              : Nat    := 50
  libraryRemote              : String := ""
  githubClientId             : String := ""
  proxySecret                : String := ""
  askSandboxTmpRoot          : String := ""
  deriving Repr, DecidableEq

/-- Live runtime state for the `sandboxed-sh` HTTP/WS server. -/
structure CoreAppState where
  cfg            : CoreConfig
  store          : CoreStore
  searchIdx?     : Option SearchIndex
  managedRef     : IO.Ref ManagedFleetState
  chainsRef      : IO.Ref (Array RoutingChain)
  proxyCooldownsRef : IO.Ref (Array AccountCooldown)
  seqRef         : IO.Ref UInt64
  pacingTracker?  : Option ProxyPacingTracker := none
  healthTracker?  : Option ProviderHealthTracker := none
  proxyMockTransport? : Option (ProviderTarget → IO (Except String HttpsResponse)) := none
  vpnPool? : Option AccountVpnPool.Pool := none
  vpnCoordinatorDir : String := ""
  vpnRelayPort? : Option UInt16 := none
  vpnRelayConnectHost : String := "127.0.0.1"
  vpnRelayWsCountsRef? : Option (IO.Ref (Array (String × Nat))) := none
  proxyStreamLimits?  : Option StreamLimits := none
  sseKeepAliveMs?     : Option Nat := none
  authRoot        : String := ""
  authRotation?   : Option AuthRotationHandle := none
  cliProxySessionsRef? : Option (IO.Ref (Array CliProxyLoginSession)) := none
  memTokenCache?  : Option MemoryTokenCache := none
  cloudWakeup?    : Option CloudWorkerWakeup := none
  bunkerStateRef? : Option (IO.Ref UInt8) := none
  managedStore?   : Option ManagedComputeStore := none
  managedProvisioningOverride? : Option (ManagedProvider.Provider × ManagedProvisioning.BootstrapConfig) := none
  bootstrapAdminId : String := ""
  telemetrySink?  : Option TelemetrySink := none
  voiceSlots?     : Option VoiceRelaySlots := none
  voiceEndpointOverride? : Option String := none
  warmMgr?        : Option OrbBin.ClaudeControl.WarmHarnessManager := none
  warmHarnessBinOverride? : Option String := none
  pendingControlCallsRef? : Option (IO.Ref (Array (String × String))) := none
  broadcastHub?   : Option BroadcastHub := none
  relayHub?       : Option RelayHub := none
  cloudHub?       : Option CloudRuntimeHub := none
  providerHub?    : Option ProviderRuntimeHub := none
  systemHub?      : Option SystemRuntimeHub := none
  remoteSup?      : Option RemoteJobSupervisor := none
  macTether?      : Option MacTetherRuntime := none

/-- Authenticated multi-user request principal resolved by `resolveCallerPrincipal?`. -/
structure CallerPrincipal where
  userId              : String
  username            : String
  role                : String := "member"
  unixUsername?       : Option String := none
  sessionEpoch        : UInt64 := 1
  disabled            : Bool := false
  dailySpendCapCents? : Option UInt64 := none
  isDevOperator       : Bool := false
  isLegacyUnscoped    : Bool := false
  deriving Repr, DecidableEq, Inhabited

def CallerPrincipal.ofUserRecord (u : UserRecord) (isLegacyUnscoped : Bool := false) : CallerPrincipal := {
  userId              := u.id
  username            := u.username
  role                := if u.role == "admin" then "admin" else "member"
  unixUsername?       := u.unixUsername?
  sessionEpoch        := u.sessionEpoch
  disabled            := u.disabled
  dailySpendCapCents? := u.dailySpendCapCents?
  isLegacyUnscoped    := isLegacyUnscoped
}

/-- Maximum concurrent unexpired CLIProxy login sessions held in `cliProxySessionsRef?`. -/
def maxCliProxyLoginSessions : Nat := 64

/-- Publish a live routing-chain update to `st.chainsRef` and advance `ProviderHealthTracker.routeGeneration`
    whenever the published chain snapshot actually changes (or `forceBump == true` on explicit write endpoints)
    so any concurrent in-flight `/v1/*` attempt planned under an older `routeGeneration` fails closed (`0`). -/
def publishRoutingChainsUpdate
    (st : CoreAppState)
    (chains : Array RoutingChain)
    (forceBump : Bool := true) : IO UInt64 := do
  let prev ← st.chainsRef.get
  st.chainsRef.set chains
  match st.healthTracker? with
  | some htr =>
    if forceBump || prev != chains then
      bumpRouteGeneration htr
    else
      currentRouteGeneration htr
  | none => pure 1

def isLoopbackHostStr (h : String) : Bool :=
  let t := h.trimAscii.toString
  t == "127.0.0.1" || t == "localhost" || t == "::1" || t == "[::1]"

def isPlaceholderSecretStr (s : String) : Bool :=
  let low := s.trimAscii.toString.toLower
  low.isEmpty || low == "change-me" || low == "changeme" || low == "secret" ||
  low == "password" || low == "default" || low == "your-jwt-secret" ||
  low == "ci-placeholder"

/-- Parse `SANDBOXED_USERS` JSON (`[{"username":"...","password":"..."}]` or `{"user":"pass"}`)
    into non-placeholder `(username, password)` pairs (`password.utf8ByteSize ≥ 12`). -/
def parseConfiguredUsers (raw : String) : Array (String × String) := Id.run do
  let trimmed := raw.trimAscii.toString
  if trimmed.isEmpty then return #[]
  match OrbBin.Json.parse trimmed with
  | .error _ => return #[]
  | .ok (.arr items) =>
    let mut out : Array (String × String) := #[]
    for item in items do
      let u := (item.fieldStr? "username").orElse (fun _ => item.fieldStr? "user") |>.getD ""
      let p := (item.fieldStr? "password").getD ""
      if !u.isEmpty && p.utf8ByteSize ≥ 12 && !isPlaceholderSecretStr p then
        out := out.push (u, p)
    return out
  | .ok (.obj pairs) =>
    let mut out : Array (String × String) := #[]
    for (u, v) in pairs do
      let p := (v.asStr?).getD ""
      if !u.isEmpty && p.utf8ByteSize ≥ 12 && !isPlaceholderSecretStr p then
        out := out.push (u, p)
    return out
  | .ok _ => return #[]

/-- Validate `CoreConfig` at startup via `verifyCoreStartupConfig` (`OrbCore.Spec`).
    Fails closed when `DEV_MODE=false` lacks strong secrets (`≥ 12`-byte password or valid `SANDBOXED_USERS`,
    and `≥ 32`-byte non-placeholder `JWT_SECRET`) or when `DEV_MODE=true` binds a non-loopback host! -/
def validateRuntimeSecurity (cfg : CoreConfig) : Except String Unit :=
  let devFlag : UInt8 := if cfg.devMode then 1 else 0
  let loopFlag : UInt8 := if isLoopbackHostStr cfg.host then 1 else 0
  let allowRemoteDev : UInt8 := if cfg.allowInsecureRemoteDevAuth then 1 else 0
  let validDashPwd : Bool :=
    cfg.dashboardPassword.utf8ByteSize ≥ 12 && !isPlaceholderSecretStr cfg.dashboardPassword
  let validMultiUsers : Bool := !(parseConfiguredUsers cfg.usersJson).isEmpty
  let pwdConfigured : UInt8 := if validDashPwd || validMultiUsers then 1 else 0
  let placeholderJwt : UInt8 := if isPlaceholderSecretStr cfg.jwtSecret then 1 else 0
  let jwtLen : UInt32 := cfg.jwtSecret.utf8ByteSize.toUInt32
  if verifyCoreStartupConfig devFlag loopFlag allowRemoteDev placeholderJwt jwtLen pwdConfigured != 1 then
    if !cfg.devMode then
      .error "Refusing to start sandboxed-sh with DEV_MODE=false: DASHBOARD_PASSWORD (>= 12 bytes) or valid SANDBOXED_USERS, plus a non-placeholder JWT_SECRET (>= 32 bytes), are required."
    else
      .error s!"Refusing to start sandboxed-sh with DEV_MODE=true on non-loopback HOST={cfg.host} without ALLOW_INSECURE_REMOTE_DEV_AUTH=true."
  else
    .ok ()

/-- Load `CoreConfig` from process environment variables. -/
def loadConfigFromEnv : IO CoreConfig := do
  let host := ((← IO.getEnv "HOST").getD "127.0.0.1").trimAscii.toString
  let portNat := (((← IO.getEnv "PORT").getD "3000").trimAscii.toString.toNat?).getD 3000
  let rawWork := ((← IO.getEnv "WORKING_DIR").getD "").trimAscii.toString
  let workingDir ←
    if rawWork.isEmpty || rawWork == "." then
      pure (← IO.currentDir).toString
    else
      pure rawWork
  let devRaw := ((← IO.getEnv "DEV_MODE").getD "false").trimAscii.toString.toLower
  let devMode := devRaw == "true" || devRaw == "1"
  let allowRaw := ((← IO.getEnv "ALLOW_INSECURE_REMOTE_DEV_AUTH").getD "false").trimAscii.toString.toLower
  let allowRemote := allowRaw == "true" || allowRaw == "1"
  let pwd := (← IO.getEnv "DASHBOARD_PASSWORD").getD ""
  let jwt := (← IO.getEnv "JWT_SECRET").getD ""
  let usersA := (← IO.getEnv "SANDBOXED_USERS").getD ""
  let usersB := (← IO.getEnv "SANDBOXED_SH_USERS").getD ""
  let users := if !usersA.isEmpty then usersA else usersB
  let maxIter := (((← IO.getEnv "MAX_ITERATIONS").getD "50").trimAscii.toString.toNat?).getD 50
  let libRem := (← IO.getEnv "LIBRARY_REMOTE").getD ""
  let ghId := (← IO.getEnv "GITHUB_CLIENT_ID").getD ""
  let proxySec := (← IO.getEnv "SANDBOXED_PROXY_SECRET").getD ""
  let askTmpA := ((← IO.getEnv "SANDBOXED_SH_ASK_TMP_ROOT").getD "").trimAscii.toString
  let askTmpB := ((← IO.getEnv "TMPDIR").getD "").trimAscii.toString
  let askTmp := if !askTmpA.isEmpty then askTmpA else if !askTmpB.isEmpty then askTmpB else "/tmp"
  return {
    host := if host.isEmpty then "127.0.0.1" else host
    port := (if portNat == 0 || portNat > 65535 then 3000 else portNat).toUInt16
    workingDir := workingDir
    devMode := devMode
    allowInsecureRemoteDevAuth := allowRemote
    instanceName := (← IO.getEnv "ORB_INSTANCE").getD ""
    nativeSubscriptionEnabled := ← NativeSharedWorkspace.executionEnabled
    localAntigravityEnabled := (← IO.getEnv "ORB_LOCAL_ANTIGRAVITY_ENABLED") == some "1"
    devGrantIssuerHost := (← IO.getEnv "ORB_DEV_GRANT_ISSUER_HOST").getD "orbcore.thomas.md"
    dashboardPassword := pwd
    jwtSecret := jwt
    usersJson := users
    maxIterations := maxIter
    libraryRemote := libRem
    githubClientId := ghId
    proxySecret := proxySec
    askSandboxTmpRoot := askTmp
  }

/-- Mint a deterministic HMAC-SHA256 bearer/WS session token (`expEpoch.hexMac`). -/
def mintSessionToken (secret : String) (expEpochSec : UInt64) : String :=
  let payload := s!"orb-jwt-v1:{expEpochSec}"
  let hex := hmacSha256Hex secret payload
  s!"{expEpochSec}.{hex}"

/-- Verify a session token (`<expEpochSec>.<hexMac>`) against `secret` and `nowEpochSec`. -/
def verifySessionToken (secret token : String) (nowEpochSec : UInt64) : Option UInt64 :=
  if secret.isEmpty then none
  else
    match token.splitOn "." with
    | [expStr, sigHex] =>
      match expStr.toNat? with
      | none => none
      | some expNat =>
        let exp := expNat.toUInt64
        let expected := mintSessionToken secret exp
        if ctEqSlice (ByteSlice.ofString s!"{expStr}.{sigHex}") (ByteSlice.ofString expected) &&
           nowEpochSec < exp then
          some exp
        else
          none
    | _ => none

/-- Mint a multi-user HMAC-SHA256 bearer/WS session token:
    `orb-jwt-v2:<userId>:<role>:<sessionEpoch>:<expEpochSec>.<hmacHex>`. -/
def mintSessionTokenV2
    (secret userId role : String)
    (sessionEpoch expEpochSec : UInt64) : String :=
  let cleanRole := if role == "admin" then "admin" else "member"
  let payload := s!"orb-jwt-v2:{userId}:{cleanRole}:{sessionEpoch}:{expEpochSec}"
  let hex := hmacSha256Hex secret payload
  s!"{payload}.{hex}"

/-- Normalise RFC 6455 `tchar`-safe `~` delimiters in `orb-jwt-v2` tokens back to `:`. -/
def normalizeSessionTokenV2 (token : String) : String :=
  if token.startsWith "orb-jwt-v2:" || token.startsWith "orb-jwt-v2~" then
    String.ofList (token.toList.map (fun c => if c == '~' then ':' else c))
  else
    token

/-- Verify an `orb-jwt-v2` session token against `secret` and `nowEpochSec`,
    returning `(userId, role, sessionEpoch, expEpochSec)`.
    Accepts `~` as an RFC 6455 `tchar`-safe delimiter in place of `:`. -/
def verifySessionTokenV2
    (secret token : String)
    (nowEpochSec : UInt64) : Option (String × String × UInt64 × UInt64) :=
  let normToken := normalizeSessionTokenV2 token
  if secret.isEmpty || !normToken.startsWith "orb-jwt-v2:" then none
  else
    match normToken.splitOn "." with
    | [payload, sigHex] =>
      match payload.splitOn ":" with
      | ["orb-jwt-v2", userId, role, epochStr, expStr] =>
        match epochStr.toNat?, expStr.toNat? with
        | some epNat, some expNat =>
          if userId.isEmpty || (role != "admin" && role != "member") then none
          else
            let sessEp := epNat.toUInt64
            let exp := expNat.toUInt64
            let expected := mintSessionTokenV2 secret userId role sessEp exp
            if ctEqSlice (ByteSlice.ofString s!"{payload}.{sigHex}") (ByteSlice.ofString expected) &&
               nowEpochSec < exp then
              some (userId, role, sessEp, exp)
            else
              none
        | _, _ => none
      | _ => none
    | _ => none

private def effectiveJwtSecret (cfg : CoreConfig) : String :=
  if cfg.jwtSecret.isEmpty then "dev-mode-ephemeral-jwt-secret-012345" else cfg.jwtSecret

private def verifyAnySessionTokenExp? (secret token : String) (nowEpochSec : UInt64) : Option UInt64 :=
  let normToken := normalizeSessionTokenV2 token
  if normToken.startsWith "orb-jwt-v2:" then
    (verifySessionTokenV2 secret normToken nowEpochSec).map (fun (_, _, _, exp) => exp)
  else if normToken.startsWith "eyJ" then
    (verifyHs256Jwt? secret normToken nowEpochSec).map (fun (_, _, exp) => exp)
  else
    verifySessionToken secret normToken nowEpochSec

private def lookupHeaderCI (hdrs : Array (String × String)) (target : String) : Option String :=
  let low := target.toLower
  (hdrs.find? (fun (k, _) => k.toLower == low)).map Prod.snd

/-- Extract `jwt.<token>` across all `Sec-WebSocket-Protocol` header lines,
    normalising RFC 6455 `tchar`-safe `~` delimiters back to `:`. -/
def extractWsJwtSubproto? (hdrs : Array (String × String)) : Option String := Id.run do
  for (hk, hv) in hdrs do
    if hk.toLower == "sec-websocket-protocol" then
      for part in hv.splitOn "," do
        let p := part.trimAscii.toString
        if p.startsWith "jwt." then
          return some (normalizeSessionTokenV2 (p.drop 4).toString)
  return none

/-- Extract `Bearer <token>` from `Authorization` header. -/
def extractBearerToken? (hdrs : Array (String × String)) (nowEpochSec : UInt64 := 0) : Option String := do
  let _ := nowEpochSec
  let raw ← lookupHeaderCI hdrs "authorization"
  let t := raw.trimAscii.toString
  if t.startsWith "Bearer " || t.startsWith "bearer " then
    some (normalizeSessionTokenV2 (t.drop 7).trimAscii.toString)
  else
    none

/-- Extract bearer or Anthropic `x-api-key` token on `/v1/*` proxy requests. -/
def extractProxyToken? (hdrs : Array (String × String)) (nowEpochSec : UInt64 := 0) : Option String :=
  match extractBearerToken? hdrs nowEpochSec with
  | some t => some t
  | none =>
    match lookupHeaderCI hdrs "x-api-key" with
    | some k =>
      let clean := k.trimAscii.toString
      if clean.isEmpty then none else some (normalizeSessionTokenV2 clean)
    | none => none

/-- Authenticate `:80/api/console/ws`, `/api/monitoring/ws`, `/api/desktop/stream`, and `/api/workspaces/:id/shell`
    strictly through `verifyConsoleWsAuth` (`OrbCore.Spec`), rejecting conflicting dual credentials. -/
def authenticateConsoleWsUpgrade (cfg : CoreConfig) (hdrs : Array (String × String)) (nowEpochSec : UInt64) : Bool :=
  if cfg.devMode then true
  else
    let subTok? := extractWsJwtSubproto? hdrs
    let bearTok? := extractBearerToken? hdrs nowEpochSec
    let sec := effectiveJwtSecret cfg
    let subExp? := subTok?.bind (verifyAnySessionTokenExp? sec · nowEpochSec)
    let bearExp? := bearTok?.bind (verifyAnySessionTokenExp? sec · nowEpochSec)
    let expSec : UInt64 :=
      match subExp?, bearExp? with
      | some e1, some e2 => if e1 ≤ e2 then e1 else e2
      | some e1, none    => e1
      | none,    some e2 => e2
      | none,    none    => 0
    verifyConsoleWsAuth
      (if subTok?.isSome then 1 else 0)
      (if subExp?.isSome then 1 else 0)
      (if bearTok?.isSome then 1 else 0)
      (if bearExp?.isSome then 1 else 0)
      nowEpochSec
      expSec == 1

/-- Check whether `(username?, suppliedPassword)` matches `DASHBOARD_PASSWORD` or any configured `SANDBOXED_USERS` entry. -/
def verifyLoginCredentials (cfg : CoreConfig) (username? : Option String) (suppliedPassword : String) : Bool :=
  if cfg.devMode then true
  else if !cfg.dashboardPassword.isEmpty &&
          (match username? with | none => true | some u => u.isEmpty || u == "admin") &&
          ctEqSlice (ByteSlice.ofString suppliedPassword) (ByteSlice.ofString cfg.dashboardPassword) then
    true
  else
    let users := parseConfiguredUsers cfg.usersJson
    users.any fun (u, p) =>
      (match username? with | none => true | some reqU => reqU.isEmpty || reqU == u) &&
      ctEqSlice (ByteSlice.ofString suppliedPassword) (ByteSlice.ofString p)

/-- Resolve `CallerPrincipal` against `users` (`orb-jwt-v2` live session epoch + `!disabled` check
    via `Orb.Kernel.multiuserRbacStep`, or verified single-tenant legacy token; never falls back
    to bootstrap admin on a failed lookup or raw password bearer). -/
def resolveCallerPrincipal?
    (st : CoreAppState)
    (hdrs : Array (String × String))
    (nowEpochSec : UInt64)
    (allowWsSubproto : Bool := false) : IO (Option CallerPrincipal) := do
  let sec := effectiveJwtSecret st.cfg
  let rawTok? :=
    match extractBearerToken? hdrs nowEpochSec with
    | some b => some b
    | none => if allowWsSubproto then extractWsJwtSubproto? hdrs else none
  if let some tok := rawTok? then
    if tok.startsWith OrbCore.DevOperator.tokenPrefix then
      let some _ ← OrbCore.DevOperator.tokenExpiry? st.store
          (st.cfg.instanceName == "dev") tok nowEpochSec
          (OrbCore.DevOperator.verifyIssuer st.cfg.devGrantIssuerHost) | return none
      let bunker ← match st.bunkerStateRef? with | some ref => ref.get | none => pure 0
      unless bunker == 0 do return none
      let some admin ← getUserById? st.store st.bootstrapAdminId | return none
      if admin.disabled || admin.role != "admin" then return none
      return some { CallerPrincipal.ofUserRecord admin false with isDevOperator := true }
    if tok.startsWith "orb-jwt-v2:" then
      let some (uid, _tokRole, tokEpoch, _exp) := verifySessionTokenV2 sec tok nowEpochSec
        | return none
      let some u ← getUserById? st.store uid
        | return none
      let epochMatch : UInt8 := if u.sessionEpoch == tokEpoch then 1 else 0
      let disFlag : UInt8 := if u.disabled then 1 else 0
      let roleCode : UInt8 := if u.role == "admin" then 1 else 0
      let rbacWord := Orb.Kernel.multiuserRbacStep 1 disFlag epochMatch roleCode 0 1 0
      if (rbacWord &&& 1) != 1 then
        return none
      return some (CallerPrincipal.ofUserRecord u false)
    if tok.startsWith "eyJ" then
      let some (jwtSub, _jwtUser, _exp) := verifyHs256Jwt? sec tok nowEpochSec
        | return none
      let some u ← getUserById? st.store jwtSub | return none
      if u.disabled then return none
      return some (CallerPrincipal.ofUserRecord u false)
    -- Subjectless v1 tokens cannot identify a stored user.
    return none
  if !st.cfg.devMode then
    return none
  if !st.bootstrapAdminId.isEmpty then
    let some adm ← getUserById? st.store st.bootstrapAdminId | return none
    if adm.disabled || adm.role != "admin" then return none
    return some (CallerPrincipal.ofUserRecord adm false)
  return none

/-- Authenticate `/v1/*` LLM proxy requests (`mission_proxy_token`, `SANDBOXED_PROXY_SECRET`, or Core bearer/`x-api-key`). -/
def authenticateProxyRequest (st : CoreAppState) (hdrs : Array (String × String)) (nowEpochSec : UInt64) : IO Bool := do
  if let some pTok := extractProxyToken? hdrs nowEpochSec then
    if pTok.startsWith "orb-mpt-v1_" then
      return (← resolveMissionProxyToken? st.store pTok nowEpochSec).isSome
    if !st.cfg.proxySecret.isEmpty &&
       ctEqSlice (ByteSlice.ofString pTok) (ByteSlice.ofString st.cfg.proxySecret) then
      return true
    if pTok.startsWith "orb-jwt-v2:" || pTok.startsWith "eyJ" || pTok.startsWith OrbCore.DevOperator.tokenPrefix then
      let synthHdrs := #[("Authorization", s!"Bearer {pTok}")]
      return (← resolveCallerPrincipal? st synthHdrs nowEpochSec).isSome
    if (← verifyProxyApiKeyFile st.store.rootDir pTok (formatEpochIso8601Utc nowEpochSec)) then
      return true
    return false
  if !st.cfg.proxySecret.isEmpty then
    return false
  return (← resolveCallerPrincipal? st hdrs nowEpochSec).isSome

abbrev normalizeModelEffortForBackend := MissionSettings.normalizeModelEffortForBackend

/-- Statuses that hold an active campaign / project `parallel_missions` cap slot. -/
def campaignSlotHeldBy (status : String) : Bool :=
  match status with
  | "active" | "awaiting_user" | "paused" | "pending" | "waiting_background" | "waiting_rate_limit" => true
  | _ => false

/-- Return `some cap` only when `parallelMissions?` is strictly positive (`> 0`). -/
def enforcedProjectParallelCap? (parallelMissions? : Option Int) : Option Nat :=
  match parallelMissions? with
  | some c => if c > 0 then some c.toNat else none
  | none => none

private partial def trimTrailingSlashes (p : String) : String :=
  if p.length > 1 && p.endsWith "/" then
    trimTrailingSlashes (p.dropEnd 1 |>.toString)
  else
    p

private def resolveConfinedTargetPath (realBase cand : String) : IO (Except String String) := do
  let segs := (cand.splitOn "/").filter (fun s => !s.isEmpty && s != ".")
  if segs.any (fun s => s == "..") then
    return .error "working_directory_parent_traversal_rejected"
  let basePrefix := if realBase == "/" then "/" else realBase ++ "/"
  let mut splitIdx := segs.length
  let mut foundExisting := false
  let mut resolvedAnc := "/"
  while splitIdx > 0 && !foundExisting do
    let ancPath := "/" ++ String.intercalate "/" (segs.take splitIdx)
    if (← System.FilePath.pathExists ancPath) then
      try
        let rp ← IO.FS.realPath (System.FilePath.mk ancPath)
        resolvedAnc := trimTrailingSlashes rp.toString
        foundExisting := true
      catch _ =>
        return .error "working_directory_realpath_failed"
    else
      splitIdx := splitIdx - 1
  if !foundExisting then
    try
      let rp ← IO.FS.realPath (System.FilePath.mk "/")
      resolvedAnc := trimTrailingSlashes rp.toString
    catch _ =>
      resolvedAnc := "/"
  let tailSegs := segs.drop splitIdx
  let finalPath :=
    if tailSegs.isEmpty then resolvedAnc
    else if resolvedAnc == "/" then "/" ++ String.intercalate "/" tailSegs
    else resolvedAnc ++ "/" ++ String.intercalate "/" tailSegs
  if finalPath == realBase || finalPath.startsWith basePrefix then
    return .ok finalPath
  else
    return .error "working_directory_symlink_escape_rejected"

/-- Confine requested mission `working_directory` under `baseDir` (rejects `..` traversal, NUL bytes,
    trailing-slash root-boundary drift, and symlink escapes including non-existent leaf paths under symlinked ancestors). -/
def confineWorkingDirectory (baseDir rawDir : String) : IO (Except String String) := do
  let rawBase := baseDir.trimAscii.toString
  let curDir ← IO.currentDir
  let cwd := trimTrailingSlashes curDir.toString
  let cleanBase :=
    if rawBase.isEmpty || rawBase == "." then
      cwd
    else if rawBase.startsWith "/" then
      trimTrailingSlashes rawBase
    else
      trimTrailingSlashes (if cwd == "/" then s!"/{rawBase}" else s!"{cwd}/{rawBase}")
  let realBase ← try
      let rp ← IO.FS.realPath (System.FilePath.mk cleanBase)
      pure (trimTrailingSlashes rp.toString)
    catch _ =>
      pure cleanBase
  let t := trimTrailingSlashes rawDir.trimAscii.toString
  if t.isEmpty || t == "." then
    return .ok realBase
  else if t.toList.any (fun c => c.toNat == 0) then
    return .error "invalid_working_directory_nul"
  else
    let segs := t.splitOn "/"
    if segs.any (fun s => s == "..") then
      return .error "working_directory_parent_traversal_rejected"
    else
      let cand :=
        if t == cleanBase || t.startsWith (if cleanBase == "/" then "/" else cleanBase ++ "/") ||
           t == realBase || t.startsWith (if realBase == "/" then "/" else realBase ++ "/") then
          t
        else if !t.startsWith "/" then
          let rel := if t.startsWith "./" then (t.drop 2).toString else t
          if rel.isEmpty then realBase else s!"{if realBase == "/" then "" else realBase}/{rel}"
        else
          ""
      if cand.isEmpty then
        return .error "working_directory_outside_workspace_root"
      resolveConfinedTargetPath realBase cand

private def providerSlugOf (s : String) : String :=
  String.ofList (s.toLower.toList.filter (·.isAlphanum))

/-- Canonical spelling of a chain entry's provider: a custom provider is named by the slug of its
    name (`surplusintelligence`), whatever the editor sent (`custom:<id>`, its id, another casing);
    a built-in provider type is lower-cased. Unknown providers are kept as written. -/
private def canonicalChainProviderId (providers : Array AIProviderRecord) (provId : String) : String :=
  let raw := provId.trimAscii.toString
  let stripped := if raw.startsWith "custom:" then (raw.drop 7).toString else raw
  let slug := providerSlugOf stripped
  match providers.find? (fun p => p.providerType == "custom" &&
      (p.id == stripped || (!slug.isEmpty && providerSlugOf p.name == slug))) with
  | some p => let s := providerSlugOf p.name; if s.isEmpty then s!"custom:{p.id}" else s
  | none =>
    if raw.startsWith "custom:" then raw
    else match providers.find? (fun p => p.providerType != "custom" && p.providerType.toLower == raw.toLower) with
      | some p => p.providerType
      | none => raw

/-- Rewrite every entry's `provider_id` to its canonical spelling before a chain is stored. -/
private def canonicalizeChainEntriesJson (providers : Array AIProviderRecord) (entriesJson : String) : String :=
  match OrbBin.Json.parse entriesJson with
  | .ok (.arr es) =>
    renderCompact (.arr (es.map fun e =>
      match e.fieldStr? "provider_id" with
      | some pid => e.setField "provider_id" (.str (canonicalChainProviderId providers pid))
      | none => e))
  | _ => entriesJson

private def matchProviderForChainTarget? (providers : Array AIProviderRecord) (acctId provId : String) : Option AIProviderRecord :=
  let stripped := if provId.startsWith "custom:" then (provId.drop 7).toString else provId
  let slug := providerSlugOf stripped
  providers.find? fun p =>
    p.enabled && (
      p.id == acctId ||
      p.id == stripped ||
      (!provId.startsWith "custom:" && p.providerType == provId) ||
      (!slug.isEmpty && providerSlugOf p.name == slug)
    )

def defaultProviderBaseUrl (provType : String) : String :=
  match provType with
  | "muse"        => "https://api.meta.ai"
  | "anthropic"   => "https://api.anthropic.com"
  | "xai"         => "https://api.x.ai"
  | "open-router" => "https://openrouter.ai/api"
  | "infistar"    => "https://infistar.ai/v1"
  | "cerebras"    => "https://api.cerebras.ai"
  | "groq"        => "https://api.groq.com/openai"
  | "mistral"     => "https://api.mistral.ai"
  | "minimax"     => "https://api.minimax.io"
  | "zai"         => "https://api.z.ai/api/coding/paas/v4"
  | "kimi"        => "https://api.kimi.com/coding"
  | "google"      => "https://generativelanguage.googleapis.com/v1beta/openai"
  | "openai"      => "https://api.openai.com"
  -- Unsupported/explicit-only providers must never leak their key to OpenAI.
  | _             => ""

/-- Resolve both providers and snapshots against one resource root, independently of service cwd. -/
def resolveCatalogDir : IO System.FilePath := do
  let mut candidates : Array System.FilePath := #[]
  if let some dir ← IO.getEnv "SANDBOXED_CATALOG_DIR" then
    if !dir.trimAscii.isEmpty then candidates := candidates.push dir
  if let some installRoot := (← IO.appPath).parent.bind (·.parent) then
    candidates := candidates ++ #[installRoot / "share/orb/catalog", installRoot / "lib/orb/catalog"]
  candidates := candidates ++ (#["/usr/local/share/orb/catalog", "/usr/local/lib/orb/catalog", "catalog"].map System.FilePath.mk)
  for dir in candidates do
    if ← (dir / "providers.json").pathExists then return dir
  return "catalog"

private def loadSnapshotModelsForProvider (catalogDir : System.FilePath) (pid : String) : IO (Array (String × String × String)) := do
  let mut out : Array (String × String × String) := #[]
  for prof in #["oauth", "api"] do
    let fp := catalogDir / "snapshots" / s!"{pid}-{prof}.json"
    if (← fp.pathExists) then
      if let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) then
        if let .ok jv := OrbBin.Json.parse raw then
          if let some arr := jv.fieldArr? "models" then
            for m in arr do
              let mid := (m.fieldStr? "id").getD ""
              if !mid.isEmpty && !out.any (fun (k, _, _) => k == mid) then
                let mname := (m.fieldStr? "name").getD mid
                let mdesc := (m.fieldStr? "description").getD ""
                out := out.push (mid, mname, mdesc)
  return out

private def fallbackCatalogProviders : Array (String × String × String × String × Array (String × String × String)) := #[
  ("anthropic", "Claude (Subscription)", "subscription", "Included in Claude Max", #[
    ("claude-opus-5-6", "Claude Opus 5.6", "Complex agentic coding, 1M context"),
    ("claude-opus-5-5", "Claude Opus 5.5", "Complex agentic coding, always-adaptive thinking, 1M context"),
    ("claude-opus-5", "Claude Opus 5", "Complex agentic coding, adaptive thinking, 1M context"),
    ("claude-fable-5-2", "Claude Fable 5.2", "Demanding reasoning and long-horizon agentic work, adaptive thinking (efforts low..max), 1M context"),
    ("claude-mythos-5-2", "Claude Mythos 5.2", "Mythos-class reasoning and cyber/life-sciences research (requires verified organization access), 1M context"),
    ("claude-sonnet-5-6", "Claude Sonnet 5.6", "Efficient coding and everyday tasks, 1M context"),
    ("claude-sonnet-5-5", "Claude Sonnet 5.5", "Sonnet, efficient for routine tasks"),
    ("claude-sonnet-4-6", "Claude Sonnet 4.6", "Balanced speed and capability"),
    ("claude-haiku-5-5", "Claude Haiku 5.5", "Latest Haiku, fastest for quick answers")
  ]),
  ("openai", "OpenAI (Subscription)", "subscription", "ChatGPT Plus/Pro via OAuth", #[
    ("gpt-6.2-sol", "GPT-6.2 Sol", "Newest Codex flagship for complex reasoning and coding. Default."),
    ("gpt-6.1-sol", "GPT-6.1 Sol", "Previous Codex flagship (efforts low..ultra)."),
    ("gpt-6.1-terra", "GPT-6.1 Terra", "GPT-6.1 model with lower cost than Sol (efforts low..ultra)."),
    ("gpt-6.3-astra", "GPT-6.3 Astra", "OpenAI's newest flagship Codex model for the hardest projects (efforts low..max), 1.05M context."),
    ("gpt-6.2-astra", "GPT-6.2 Astra", "OpenAI's previous flagship Codex model for the hardest projects (efforts low..max), 272K context."),
    ("gpt-6-astra", "GPT-6 Astra", "OpenAI's GPT-6 flagship in Codex (efforts low..ultra)."),
    ("gpt-6-sol", "GPT-6 Sol", "GPT-6 model for complex reasoning and coding (efforts low..ultra)."),
    ("gpt-6-luna", "GPT-6 Luna", "GPT-6 model optimized for speed and cost (efforts low..max)."),
    ("gpt-5.6", "GPT-5.6", "Flagship GPT-5.6 reasoning and coding model")
  ]),
  ("muse", "Meta Muse", "api_key", "Meta's Muse family via api.meta.ai (OpenCode native meta Responses provider)", #[
    ("muse-wonder-1.0", "Muse Wonder 1.0", "Flagship frontier reasoning and planning model for complex agentic coding, 1M context (standard API tier)"),
    ("muse-ember-1.0", "Muse Ember 1.0", "Fast, low-cost reasoning model for high-volume agent subtasks and tool calls, 1M context"),
    ("muse-spark-1.3-contributor", "Muse Spark 1.3 Contributor", "Spark 1.3, data-sharing tier (~12x cheaper)"),
    ("muse-spark-1.3", "Muse Spark 1.3", "Spark 1.3, no-training tier")
  ]),
  ("xai", "xAI (API Key)", "pay-per-token", "Grok models via xAI API key", #[
    ("grok-4.7", "Grok 4.7", "Latest flagship Grok model"),
    ("grok-4.7-build-fast", "Grok 4.7 Build (Fast)", "Faster Grok 4.7 variant for coding agents"),
    ("grok-4.6", "Grok 4.6", "Previous flagship Grok model")
  ]),
  ("open-router", "OpenRouter (API Key)", "pay-per-token", "Aggregator routing through OpenRouter", #[
    ("anthropic/claude-opus-5.6", "Claude Opus 5.6", "Anthropic Claude via OpenRouter"),
    ("anthropic/claude-sonnet-5.6", "Claude Sonnet 5.6", "Anthropic Claude via OpenRouter"),
    ("anthropic/claude-opus-5.5", "Claude Opus 5.5", "Anthropic Claude via OpenRouter"),
    ("anthropic/claude-opus-5", "Claude Opus 5", "Anthropic Claude via OpenRouter"),
    ("anthropic/claude-fable-5.2", "Claude Fable 5.2", "Anthropic Claude Fable 5.2 via OpenRouter"),
    ("anthropic/claude-mythos-5.2", "Claude Mythos 5.2", "Anthropic Claude Mythos 5.2 via OpenRouter"),
    ("meta/muse-wonder", "Meta Muse Wonder 1.0", "Meta Muse Wonder 1.0 via OpenRouter"),
    ("meta/muse-ember", "Meta Muse Ember 1.0", "Meta Muse Ember 1.0 via OpenRouter"),
    ("openai/gpt-6.1-sol", "GPT-6.1 Sol", "OpenAI GPT-6.1 Sol via OpenRouter"),
    ("openai/gpt-6.3-astra", "OpenAI GPT-6.3 Astra", "OpenAI GPT-6.3 Astra via OpenRouter"),
    ("openai/gpt-6-astra", "OpenAI GPT-6 Astra", "OpenAI GPT-6 Astra via OpenRouter")
  ]),
  ("infistar", "Infistar (API Key)", "pay-per-token", "Unified OpenAI, Anthropic, and Gemini gateway via infistar.ai/v1", #[])
]

private def renderProviderCatalogJson (st : CoreStore) (workingDir : String) (caller : CallerPrincipal) : IO String := do
  let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
  let uPrefs ← if caller.isLegacyUnscoped then pure #[] else getUserProviderPrefs st caller.userId
  let dbProviders ← listAIProviders st
  let mut configuredIds : Array String := #[]
  for p in dbProviders do
    let effEn := if caller.isLegacyUnscoped then p.enabled else (p.enabled && (isAdm || !p.apiKey.isEmpty) && isUserProviderEnabled uPrefs p.id)
    if effEn then
      let cid := if p.providerType == "custom" then s!"custom:{p.id}" else p.providerType
      -- Chains name a provider by type, by id, or by the slug of its name (`surplusintelligence`,
      -- `ethereumfoundation`): the proxy resolves all three, so all three count as connected.
      for key in #[cid, p.id, providerSlugOf p.name] do
        if !key.isEmpty && !configuredIds.contains key then
          configuredIds := configuredIds.push key
  let catalogDir ← resolveCatalogDir
  let providersFile := catalogDir / "providers.json"
  let mut catalogEntries : Array (String × String × String × String × Array (String × String × String)) := #[]
  if (← providersFile.pathExists) then
    if let some raw ← (try some <$> IO.FS.readFile providersFile catch _ => pure none) then
      if let .ok jv := OrbBin.Json.parse raw then
        if let some provArr := jv.fieldArr? "providers" then
          for pr in provArr do
            let pid := (pr.fieldStr? "id").getD ""
            if !pid.isEmpty then
              let pname := (pr.fieldStr? "name").getD pid
              let pbilling := (pr.fieldStr? "billing").getD ""
              let pdesc := (pr.fieldStr? "description").getD ""
              let snapModels ← loadSnapshotModelsForProvider catalogDir pid
              catalogEntries := catalogEntries.push (pid, pname, pbilling, pdesc, snapModels)
  if catalogEntries.isEmpty then
    catalogEntries := fallbackCatalogProviders
  for p in dbProviders do
    let effEn := if caller.isLegacyUnscoped then p.enabled else (p.enabled && (isAdm || !p.apiKey.isEmpty) && isUserProviderEnabled uPrefs p.id)
    if effEn && p.providerType == "custom" then
      let cModels := p.customModels.filterMap fun cm =>
        let mid := cm.id.trimAscii.toString
        if mid.isEmpty then none else some (mid, (cm.name?.getD mid).trimAscii.toString, "")
      let cDesc := if isAdm then p.baseUrl else ""
      catalogEntries := catalogEntries.push (s!"custom:{p.id}", p.name, "api_key", cDesc, cModels)
  let hydrated ← loadHydratedProviders st workingDir
  let discovery ← readDataJsonFile workingDir st.rootDir "model-discovery.json"
  for hp in hydrated do
    if hp.enabled && (hp.hasApiKey || hp.hasOAuth) &&
        (caller.isLegacyUnscoped || isUserProviderEnabled uPrefs hp.id) then
      let pid := if hp.providerType == "custom" then s!"custom:{hp.id}" else hp.providerType
      let aliases := #[pid, hp.id, s!"custom:{hp.id}", providerSlugOf hp.name]
      for key in aliases do
        if !key.isEmpty && !configuredIds.contains key then configuredIds := configuredIds.push key
      let mut models : Array (String × String × String) := #[]
      let mut discovered := hp.customModels
      for connection in (discovery.fieldArr? "connections").getD #[] do
        if aliases.contains ((connection.fieldStr? "provider_id").getD "") then
          let success := connection.fieldOrNull "last_success"
          discovered := discovered ++ (success.fieldArr? "models").getD #[]
          if success.isNull || success.fieldStr? "completeness" == some "partial" then
            discovered := discovered ++ (connection.fieldArr? "fallback_models").getD #[]
      for model in discovered do
        let mid := ((model.fieldStr? "id").getD "").trimAscii.toString
        if !mid.isEmpty && !models.any (fun (id, _, _) => id == mid) then
          models := models.push (mid, (model.fieldStr? "name").getD mid, "")
      match catalogEntries.findIdx? (fun (id, _, _, _, _) => id == pid) with
      | some idx =>
        let (id, name, billing, desc, oldModels) := catalogEntries[idx]!
        for m in oldModels do
          if !models.any (fun (mid, _, _) => mid == m.1) then models := models.push m
        catalogEntries := catalogEntries.set! idx (id, name, billing, desc, models)
      | none =>
        catalogEntries := catalogEntries.push (pid, (lookupProviderMeta hp.providerType).name,
          (if hp.hasOAuth then "subscription" else "api_key"), "", models)
  -- Expose Google AI Ultra plan in the routing catalog during the pilot so users can see,
  -- reorder (1st, 2nd, …), or remove `google-ai-plan/gemini-4-neon` in Routing Settings.
  let nowEpochPlan ← coreEpochSec
  if nowEpochPlan.toNat < OrbBin.GoogleAiPlan.pilotEndEpoch then
    let planModels : Array (String × String × String) :=
      OrbBin.GoogleAiPlan.models.map fun (mid, mname) =>
        (mid, mname, "OpenCode & Pi only — skipped on direct API calls")
    if !catalogEntries.any (fun (id, _, _, _, _) => id == "google-ai-plan") then
      catalogEntries := catalogEntries.push
        ("google-ai-plan", "Google AI Ultra plan", "subscription",
         "OpenCode & Pi only — skipped on direct API calls", planModels)
    let plans ← OrbCore.GoogleAiPlanAccounts.load st.rootDir
    if plans.logins.any (fun l => l.status == "ok") then
      if !configuredIds.contains "google-ai-plan" then
        configuredIds := configuredIds.push "google-ai-plan"
  let provJsons : Array JVal := catalogEntries.map fun (pid, pname, pbilling, pdesc, models) =>
    let mJsons : Array JVal := models.map fun (mid, mname, mdesc) =>
      if mdesc.isEmpty then
        .obj #[("id", .str mid), ("name", .str mname)]
      else
        .obj #[("id", .str mid), ("name", .str mname), ("description", .str mdesc)]
    .obj #[
      ("id", .str pid),
      ("name", .str pname),
      ("billing", .str pbilling),
      ("description", .str pdesc),
      ("models", .arr mJsons)
    ]
  return renderCompact (.obj #[
    ("providers", .arr provJsons),
    ("configured_ids", .arr (configuredIds.map JVal.str))
  ])

/-- Parse `models_json` array into `ProviderTarget` list for `RoutingChain` hydration,
    enriching targets with account & per-model pacing limits from `ai_providers` (and routing
    OAuth/CLIProxy-backed targets through `cliProxyUrl` when `cliProxyKey` is present). -/
private def isGoogleConcurrencyProvider (provType provRaw : String) : Bool :=
  let pt := provType.trimAscii.toString.toLower
  let pr := provRaw.trimAscii.toString.toLower
  pt == "google" || pt == "gemini" || pt == "antigravity" ||
  pr == "google" || pr == "gemini" || pr == "antigravity" || pr.startsWith "antigravity:"

def parseChainTargetsJson
    (rawJson : String)
    (providers : Array AIProviderRecord := #[])
    (hydratedProvs : Array HydratedProvider := #[])
    (cliProxyUrl : String := "")
    (cliProxyKey : String := "")
    (googleMaxConcurrency? : Option UInt32 := some 10) (discovery : JVal := .null) : Array ProviderTarget := Id.run do
  match OrbBin.Json.parse rawJson with
  | .ok (.arr items) =>
    let mut out : Array ProviderTarget := #[]
    for it in items do
      let provRaw := (it.fieldStr? "provider_id").orElse (fun _ => it.fieldStr? "provider") |>.getD "openai"
      -- Google AI Ultra plan entries are promoted at harness launch for Pi/OpenCode; Core's HTTP
      -- router skips them so direct-API callers fall through to the next routed model in the chain.
      if OrbBin.GoogleAiPlan.isPlanProviderId provRaw then continue
      let strippedProv := if provRaw.startsWith "custom:" then (provRaw.drop 7).toString else provRaw
      let provSlug := providerSlugOf strippedProv
      let defaultAcct :=
        if provRaw.startsWith "custom:" then strippedProv else "default"
      let acctRaw := (it.fieldStr? "account_id").orElse (fun _ => it.fieldStr? "accountId") |>.getD defaultAcct
      let hasExplicitAcct := (it.fieldStr? "account_id").isSome || (it.fieldStr? "accountId").isSome
      let mdlRaw := (it.fieldStr? "model_id").orElse (fun _ => it.fieldStr? "modelId") |>.getD ""
      let inlineUrl? := (it.fieldStr? "base_url").orElse (fun _ => it.fieldStr? "baseUrl") |>.filter (!·.isEmpty)
      let inlineKey? := (it.fieldStr? "api_key").orElse (fun _ => it.fieldStr? "apiKey") |>.filter (!·.isEmpty)
      -- A chain can name one account among several of the same provider type.
      -- A saved identity stays pinned across deletion. Only a default selector
      -- may search siblings. A standalone inline entry supplies its own route.
      let isExplicitPin := hasExplicitAcct && Orb.HarnessCloudSpec.isExplicitAccountPin acctRaw
      let acctRaw := if isExplicitPin then Orb.HarnessCloudSpec.normalizePinSelector acctRaw else acctRaw
      let pinned := isExplicitPin || (hasExplicitAcct &&
        (providers.any (fun p => p.id == acctRaw) || hydratedProvs.any (fun hp => hp.id == acctRaw)))
      if isExplicitPin then
        let pinCands : List Orb.HarnessCloudSpec.AccountCandidate :=
          (providers.toList.map fun p =>
            { accountId := p.id, providerType := p.providerType, enabled := p.enabled }) ++
          (hydratedProvs.toList.map fun hp =>
            { accountId := hp.id, providerType := hp.providerType, enabled := hp.enabled })
        if (Orb.HarnessCloudSpec.resolvePinnedAccount acctRaw "" pinCands).isNone then
          let knownPinned :=
            providers.any (fun p => p.id == acctRaw) || hydratedProvs.any (fun hp => hp.id == acctRaw)
          if knownPinned || (inlineUrl?.isNone && inlineKey?.isNone) then continue
      let eligibleRows := if pinned then providers.filter (fun p => p.id == acctRaw) else providers
      let eligibleHydrated := if pinned then hydratedProvs.filter (fun p => p.id == acctRaw) else hydratedProvs
      if pinned && eligibleRows.isEmpty && eligibleHydrated.isEmpty &&
          inlineUrl?.isNone && inlineKey?.isNone then continue
      -- Inline chain settings cannot override the global switch of a known account.
      if pinned && (eligibleRows.any (fun p => !p.enabled) ||
          eligibleHydrated.any (fun hp => !hp.enabled)) then continue
      -- A stored restriction also rules out explicit chains and generic pool
      -- fallbacks when there is no remaining alternative-router credential.
      if pinned && eligibleHydrated.any (·.nativeOnly) then continue
      if provRaw == "antigravity" || provRaw.startsWith "antigravity:" then
        let pool := eligibleHydrated.filter (fun hp => hp.providerType == "antigravity")
        if !pool.isEmpty && !pool.any (fun hp => hp.enabled && !hp.nativeOnly && (hp.hasApiKey || hp.hasOAuth)) then continue
      let isMatchedHydrated (hp : HydratedProvider) : Bool :=
        hp.enabled && !hp.nativeOnly && (hp.hasApiKey || hp.hasOAuth) && (
          hp.id == acctRaw ||
          hp.id == strippedProv ||
          (!provRaw.startsWith "custom:" && hp.providerType == provRaw) ||
          (!provSlug.isEmpty && providerSlugOf hp.name == provSlug)
        )
      let matchedHydratedList := eligibleHydrated.filter isMatchedHydrated
      let isMatchedRow (p : AIProviderRecord) : Bool :=
        p.enabled && (
          p.id == acctRaw ||
          p.id == strippedProv ||
          (!provRaw.startsWith "custom:" && p.providerType == provRaw) ||
          (!provSlug.isEmpty && providerSlugOf p.name == provSlug)
        )
      let matchedRows := eligibleRows.filter isMatchedRow
      let matchedHydrated? := matchedHydratedList[0]?
      let matchedProv? := matchProviderForChainTarget? eligibleRows acctRaw provRaw
      let anyCfgProv? := eligibleRows.find? fun p =>
        p.id == acctRaw || p.id == strippedProv ||
        (!provRaw.startsWith "custom:" && p.providerType == provRaw) ||
        (!provSlug.isEmpty && providerSlugOf p.name == provSlug)
      let inlineAcctRpm? := (parseOptionalBoundedU32 it "rpm_limit" 1 100000).toOption.join
      let inlineAcctConc? := (parseOptionalBoundedU32 it "max_concurrency" 1 1024).toOption.join
      let inlineMdlRpm? := (parseOptionalBoundedU32 it "model_rpm_limit" 1 100000).toOption.join
      let inlineMdlTpm? := (parseOptionalBoundedU64 it "model_tpm_limit" 1 1000000000).toOption.join
      let inlineMdlConc? := (parseOptionalBoundedU32 it "model_max_concurrency" 1 1024).toOption.join
      if inlineKey?.isNone && inlineUrl?.isNone && !matchedHydratedList.isEmpty then
        let mut entryTargets : Array ProviderTarget := #[]
        for hp in matchedHydratedList do
          let row? := eligibleRows.find? (fun p => p.id == hp.id)
          let effProvType := hp.providerType
          let isAg := effProvType == "antigravity" || provRaw == "antigravity" || provRaw.startsWith "antigravity:"
          let mdl := if isAg then canonicalAntigravityProxyModelId mdlRaw else mdlRaw
          let matchedModel? := row?.bind (fun p => p.customModels.find? (fun cm => cm.id == mdl || cm.id == mdlRaw))
          let legacyModel? := if row?.isSome then none else
            (hp.customModels.find? (fun cm => cm.fieldStr? "id" == some mdlRaw)).bind fun cm =>
              (parseCustomModelsStrict #[cm]).toOption.bind (·[0]?)
          let limits := accountModelLimits discovery effProvType hp.id hp.baseUrl mdlRaw (matchedModel?.orElse fun _ => legacyModel?) it
          let effAcctRpm? := inlineAcctRpm?.orElse (fun _ => hp.rpmLimit?.orElse (fun _ => row?.bind (·.rpmLimit?)))
          let effAcctConc? := (inlineAcctConc?.orElse (fun _ => hp.maxConcurrency?.orElse (fun _ => row?.bind (·.maxConcurrency?)))).orElse
            (fun _ => if isGoogleConcurrencyProvider effProvType provRaw then googleMaxConcurrency? else none)
          let useCliProxy := !cliProxyKey.isEmpty && !cliProxyUrl.isEmpty && (isAg || (!hp.hasApiKey && hp.hasOAuth))
          let target : ProviderTarget :=
            if useCliProxy then
              let cred : SidecarCredential := ⟨hp.providerType, accountRoutingFile hydratedProvs hp, hp.modelPrefix⟩
              let credential? : Option SidecarCredential := if pinned then some cred else none
              let rawModel := if isAg then mdl else OrbCore.ProxyModelRouting.cliProxyModelId effProvType mdl
              let routedModel := match credential? with
                | some c => if c.modelPrefix.isEmpty || rawModel.isEmpty || rawModel.startsWith (c.modelPrefix ++ "/")
                            then rawModel else c.modelPrefix ++ "/" ++ rawModel
                | none => rawModel
              let acct :=
                if hasExplicitAcct then acctRaw
                else if isAg then OrbCore.ProxyModelRouting.antigravityPoolAccount mdl
                else s!"cliproxyapi:{hp.providerType}"
              {
                accountId              := acct
                provider               := provRaw
                baseUrl                := cliProxyUrl
                apiKey                 := cliProxyKey
                modelId                := routedModel
                sidecarCredential?     := credential?
                accountRpmLimit?       := effAcctRpm?
                accountMaxConcurrency? := effAcctConc?
                modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
                modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
                modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
                firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
                contextLimit := limits.context.toUInt32
                outputLimit := limits.output.toUInt32
                sourceAccountIds       := #[hp.id]
                sourceCredentials      := #[(hp.id, cred)]
                sourceAccountCaps      := match effAcctConc? with | some c => #[(hp.id, c)] | none => #[]
              }
            else
              let url :=
                (if hp.baseUrl.isEmpty then none else some hp.baseUrl)
                |>.orElse (fun _ => row?.bind (fun p => if p.baseUrl.isEmpty then none else some p.baseUrl))
                |>.getD (defaultProviderBaseUrl effProvType)
              let key :=
                (if hp.apiKey.isEmpty then none else some hp.apiKey)
                |>.orElse (fun _ => row?.map (·.apiKey))
                |>.getD ""
              if key.isEmpty && !cliProxyKey.isEmpty && !cliProxyUrl.isEmpty then
                {
                  accountId              := s!"cliproxyapi:{provRaw}"
                  provider               := provRaw
                  baseUrl                := cliProxyUrl
                  apiKey                 := cliProxyKey
                  modelId                := if isAg then mdl else OrbCore.ProxyModelRouting.cliProxyModelId effProvType mdl
                  accountRpmLimit?       := effAcctRpm?
                  accountMaxConcurrency? := effAcctConc?
                  modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
                  modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
                  modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
                  firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
                  contextLimit := limits.context.toUInt32
                  outputLimit := limits.output.toUInt32
                  sourceAccountIds       := #[hp.id]
                  sourceAccountCaps      := match effAcctConc? with | some c => #[(hp.id, c)] | none => #[]
                }
              else
                {
                  accountId              := hp.id
                  provider               := provRaw
                  baseUrl                := url
                  apiKey                 := key
                  modelId                := mdl
                  accountRpmLimit?       := effAcctRpm?
                  accountMaxConcurrency? := effAcctConc?
                  modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
                  modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
                  modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
                  firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
                  contextLimit := limits.context.toUInt32
                  outputLimit := limits.output.toUInt32
                  sourceAccountIds       := #[hp.id]
                  sourceAccountCaps      := match effAcctConc? with | some c => #[(hp.id, c)] | none => #[]
                }
          match entryTargets.findIdx? (fun t => t.accountId == target.accountId && t.baseUrl == target.baseUrl && t.modelId == target.modelId) with
          | none => entryTargets := entryTargets.push target
          | some idx =>
            let prev := entryTargets[idx]!
            let mergedIds := target.sourceAccountIds.foldl (fun acc sid => if acc.contains sid then acc else acc.push sid) prev.sourceAccountIds
            let mergedCreds := target.sourceCredentials.foldl (fun acc pair => if acc.any (·.1 == pair.1) then acc else acc.push pair) prev.sourceCredentials
            let mergedCaps := target.sourceAccountCaps.foldl (fun acc pair => if acc.any (·.1 == pair.1) then acc else acc.push pair) prev.sourceAccountCaps
            let pooledCap? : Option UInt32 :=
              if !mergedIds.isEmpty && mergedCaps.size == mergedIds.size then
                some (mergedCaps.foldl (fun acc (_, c) => acc + c) 0)
              else none
            entryTargets := entryTargets.set! idx {
              prev with
              contextLimit := min prev.contextLimit target.contextLimit
              outputLimit := min prev.outputLimit target.outputLimit
              sourceAccountIds := mergedIds
              sourceCredentials := mergedCreds
              sourceAccountCaps := mergedCaps
              accountMaxConcurrency? := pooledCap?
            }
        out := out ++ entryTargets
      else if inlineKey?.isNone && inlineUrl?.isNone && matchedHydratedList.isEmpty && !matchedRows.isEmpty then
        let mut entryTargets : Array ProviderTarget := #[]
        for p in matchedRows do
          let effProvType := p.providerType
          let isAg := effProvType == "antigravity" || provRaw == "antigravity" || provRaw.startsWith "antigravity:"
          let mdl := if isAg then canonicalAntigravityProxyModelId mdlRaw else mdlRaw
          let matchedModel? := p.customModels.find? (fun cm => cm.id == mdl || cm.id == mdlRaw)
          let limits := accountModelLimits discovery effProvType p.id p.baseUrl mdlRaw matchedModel? it
          let effAcctRpm? := inlineAcctRpm?.orElse (fun _ => p.rpmLimit?)
          let effAcctConc? := (inlineAcctConc?.orElse (fun _ => p.maxConcurrency?)).orElse
            (fun _ => if isGoogleConcurrencyProvider effProvType provRaw then googleMaxConcurrency? else none)
          let url := if p.baseUrl.isEmpty then defaultProviderBaseUrl effProvType else p.baseUrl
          let key := p.apiKey
          let target : ProviderTarget :=
            if (isAg || key.isEmpty) && !cliProxyKey.isEmpty && !cliProxyUrl.isEmpty then
              {
                accountId              := if isAg then OrbCore.ProxyModelRouting.antigravityPoolAccount mdl else s!"cliproxyapi:{provRaw}"
                provider               := provRaw
                baseUrl                := cliProxyUrl
                apiKey                 := cliProxyKey
                modelId                := if isAg then mdl else OrbCore.ProxyModelRouting.cliProxyModelId effProvType mdl
                accountRpmLimit?       := effAcctRpm?
                accountMaxConcurrency? := effAcctConc?
                modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
                modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
                modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
                firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
                contextLimit := limits.context.toUInt32
                outputLimit := limits.output.toUInt32
                sourceAccountIds       := #[p.id]
                sourceAccountCaps      := match effAcctConc? with | some c => #[(p.id, c)] | none => #[]
              }
            else
              {
                accountId              := p.id
                provider               := provRaw
                baseUrl                := url
                apiKey                 := key
                modelId                := mdl
                accountRpmLimit?       := effAcctRpm?
                accountMaxConcurrency? := effAcctConc?
                modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
                modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
                modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
                firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
                contextLimit := limits.context.toUInt32
                outputLimit := limits.output.toUInt32
                sourceAccountIds       := #[p.id]
                sourceAccountCaps      := match effAcctConc? with | some c => #[(p.id, c)] | none => #[]
              }
          match entryTargets.findIdx? (fun t => t.accountId == target.accountId && t.baseUrl == target.baseUrl && t.modelId == target.modelId) with
          | none => entryTargets := entryTargets.push target
          | some idx =>
            let prev := entryTargets[idx]!
            let mergedIds := target.sourceAccountIds.foldl (fun acc sid => if acc.contains sid then acc else acc.push sid) prev.sourceAccountIds
            let mergedCreds := target.sourceCredentials.foldl (fun acc pair => if acc.any (·.1 == pair.1) then acc else acc.push pair) prev.sourceCredentials
            let mergedCaps := target.sourceAccountCaps.foldl (fun acc pair => if acc.any (·.1 == pair.1) then acc else acc.push pair) prev.sourceAccountCaps
            let pooledCap? : Option UInt32 :=
              if !mergedIds.isEmpty && mergedCaps.size == mergedIds.size then
                some (mergedCaps.foldl (fun acc (_, c) => acc + c) 0)
              else none
            entryTargets := entryTargets.set! idx {
              prev with
              contextLimit := min prev.contextLimit target.contextLimit
              outputLimit := min prev.outputLimit target.outputLimit
              sourceAccountIds := mergedIds
              sourceCredentials := mergedCreds
              sourceAccountCaps := mergedCaps
              accountMaxConcurrency? := pooledCap?
            }
        out := out ++ entryTargets
      else
      let effProvType :=
        match matchedHydrated? with
        | some hp => hp.providerType
        | none => match matchedProv? with | some p => p.providerType | none => provRaw
      let isAg := effProvType == "antigravity" || provRaw == "antigravity" || provRaw.startsWith "antigravity:"
      let mdl := if isAg then canonicalAntigravityProxyModelId mdlRaw else mdlRaw
      let matchedModel? := matchedProv?.bind (fun p => p.customModels.find? (fun cm => cm.id == mdl || cm.id == mdlRaw))
      let accountUrl := (matchedHydrated?.map (·.baseUrl)).orElse (fun _ => matchedProv?.map (·.baseUrl))
      let limits := accountModelLimits discovery effProvType ((matchedProv?.map (·.id)).getD acctRaw)
        (accountUrl.getD "") mdlRaw matchedModel? it

      -- When `providers`/`hydratedProvs` are populated (live store hydration) and every matching account is disabled
      -- with no inline credentials, skip this unconfigured/disabled entry instead of emitting an unauthenticated dead target!
      let explicitlyDisabledInStore :=
        (!providers.isEmpty || !hydratedProvs.isEmpty) &&
        inlineKey?.isNone && inlineUrl?.isNone &&
        matchedHydrated?.isNone && matchedProv?.isNone &&
        ((anyCfgProv?.map (!·.enabled) |>.getD false) ||
          (pinned && eligibleHydrated.any (fun hp => !hp.enabled))) && (!isAg || pinned)
      if !explicitlyDisabledInStore then
        let useCliProxy :=
          !cliProxyKey.isEmpty && !cliProxyUrl.isEmpty && inlineKey?.isNone && inlineUrl?.isNone && (
            isAg ||
            (match matchedHydrated? with
             | some hp => !hp.hasApiKey && hp.hasOAuth
             | none => false)
          )
        let fallbackSourceIds : Array String :=
          match matchedHydrated? with
          | some hp => #[hp.id]
          | none => match matchedProv? with | some p => #[p.id] | none => #[]
        if useCliProxy then
          let credential? : Option SidecarCredential := if pinned then matchedHydrated?.map (fun hp =>
            ⟨hp.providerType, accountRoutingFile hydratedProvs hp, hp.modelPrefix⟩) else none
          let rawModel := if isAg then mdl else OrbCore.ProxyModelRouting.cliProxyModelId effProvType mdl
          let routedModel := match credential? with
            | some c => if c.modelPrefix.isEmpty || rawModel.isEmpty || rawModel.startsWith (c.modelPrefix ++ "/")
                        then rawModel else c.modelPrefix ++ "/" ++ rawModel
            | none => rawModel
          let acct :=
            if hasExplicitAcct then acctRaw
            else match matchedHydrated? with
              | some hp => if isAg then OrbCore.ProxyModelRouting.antigravityPoolAccount mdl else s!"cliproxyapi:{hp.providerType}"
              | none => if isAg then OrbCore.ProxyModelRouting.antigravityPoolAccount mdl else "cliproxyapi"
          out := out.push {
            accountId              := acct
            provider               := provRaw
            baseUrl                := cliProxyUrl
            apiKey                 := cliProxyKey
            modelId                := routedModel
            sidecarCredential?     := credential?
            accountRpmLimit?       := inlineAcctRpm?.orElse (fun _ => matchedHydrated?.bind (·.rpmLimit?))
            accountMaxConcurrency? := (inlineAcctConc?.orElse (fun _ => matchedHydrated?.bind (·.maxConcurrency?))).orElse
               (fun _ => if isGoogleConcurrencyProvider effProvType provRaw then googleMaxConcurrency? else none)
            modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
            modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
            modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
            firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
            contextLimit := limits.context.toUInt32
            outputLimit := limits.output.toUInt32
            sourceAccountIds      := fallbackSourceIds
          }
        else
          let acct :=
            match matchedHydrated? with
            | some hp => hp.id
            | none => match matchedProv? with | some p => p.id | none => acctRaw
          let url :=
            inlineUrl?
            |>.orElse (fun _ => matchedHydrated?.bind (fun hp => if hp.baseUrl.isEmpty then none else some hp.baseUrl))
            |>.orElse (fun _ => matchedProv?.bind (fun p => if p.baseUrl.isEmpty then none else some p.baseUrl))
            |>.getD (defaultProviderBaseUrl effProvType)
          let key :=
            inlineKey?
            |>.orElse (fun _ => matchedHydrated?.bind (fun hp => if hp.apiKey.isEmpty then none else some hp.apiKey))
            |>.orElse (fun _ => matchedProv?.map (·.apiKey))
            |>.getD ""
          if (!providers.isEmpty || !hydratedProvs.isEmpty) && key.isEmpty && inlineUrl?.isNone && !cliProxyKey.isEmpty && !cliProxyUrl.isEmpty then
            -- Fallback to CLIProxyAPI if provider has no direct API key on disk
            out := out.push {
              accountId              := s!"cliproxyapi:{provRaw}"
              provider               := provRaw
              baseUrl                := cliProxyUrl
              apiKey                 := cliProxyKey
              modelId                := if isAg then mdl else OrbCore.ProxyModelRouting.cliProxyModelId effProvType mdl
              accountRpmLimit?       := inlineAcctRpm?.orElse (fun _ => matchedProv?.bind (·.rpmLimit?))
              accountMaxConcurrency? := (inlineAcctConc?.orElse (fun _ => matchedProv?.bind (·.maxConcurrency?))).orElse
                 (fun _ => if isGoogleConcurrencyProvider effProvType provRaw then googleMaxConcurrency? else none)
              modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
              modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
              modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
              firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
              contextLimit := limits.context.toUInt32
              outputLimit := limits.output.toUInt32
              sourceAccountIds      := fallbackSourceIds
            }
          else
            out := out.push {
              accountId              := acct
              provider               := provRaw
              baseUrl                := url
              apiKey                 := key
              modelId                := mdl
              accountRpmLimit?       := inlineAcctRpm?.orElse (fun _ => matchedProv?.bind (·.rpmLimit?))
              accountMaxConcurrency? := (inlineAcctConc?.orElse (fun _ => matchedProv?.bind (·.maxConcurrency?))).orElse
                (fun _ => if isGoogleConcurrencyProvider effProvType provRaw then googleMaxConcurrency? else none)
              modelRpmLimit?         := inlineMdlRpm?.orElse (fun _ => matchedModel?.bind (·.rpmLimit?))
              modelTpmLimit?         := inlineMdlTpm?.orElse (fun _ => matchedModel?.bind (·.tpmLimit?))
              modelMaxConcurrency?   := inlineMdlConc?.orElse (fun _ => matchedModel?.bind (·.maxConcurrency?))
              firstByteTimeoutMs? := matchedModel?.bind (·.firstByteTimeoutSecs?) |>.map (·.toNat * 1000)
              contextLimit := limits.context.toUInt32
              outputLimit := limits.output.toUInt32
              sourceAccountIds      := fallbackSourceIds
            }
    return out
  | _ => return #[]

/-- Per-account concurrency cap of Google and Antigravity targets: the saved
    `google_max_concurrency` setting when it is at least 1, else a positive
    `PROXY_GOOGLE_MAX_CONCURRENCY`, else 10; never above 128. -/
def effectiveGoogleMaxConcurrency (setting? : Option Nat) (env? : Option String) : UInt32 :=
  let chosen :=
    match setting?.filter (· ≥ 1) with
    | some n => n
    | none => ((env?.bind (·.trimAscii.toString.toNat?)).filter (· > 0)).getD 10
  (min 128 chosen).toUInt32

/-- The cap in force now, read from the settings file and the environment. Every routing
    target is built with this value; nothing else reads either source. -/
def resolveGoogleMaxConcurrency (dataRoot : String) : IO UInt32 := do
  let settings ← readSettingsJson dataRoot
  return effectiveGoogleMaxConcurrency (settings.fieldNat? "google_max_concurrency")
    (← IO.getEnv "PROXY_GOOGLE_MAX_CONCURRENCY")

/-- Hydrate `RoutingChain` table from `missions.db` (`model_routing_chains` + `ai_providers` + decrypted `.sandboxed-sh/ai_providers.json` + CLIProxyAPI). -/
def loadRoutingChainsFromStore (st : CoreStore) (workingDir : String := "") : IO (Array RoutingChain) := do
  let providers ← listAIProviders st
  let effWorkDir := if workingDir.isEmpty then st.rootDir else workingDir
  let hydratedProvs ← loadHydratedProviders st effWorkDir
  let discovery ← readDataJsonFile effWorkDir st.rootDir "model-discovery.json"
  let cliKey := ((← lookupInstanceEnv? "CLI_PROXY_API_KEY").getD "").trimAscii.toString
  let cliUrl ← resolveCliProxyBaseUrl
  let googleMax ← resolveGoogleMaxConcurrency st.rootDir
  let .ok rows ← execParamQuery st.missionsDb "SELECT id,name,models_json,COALESCE(strip_thinking,-1),COALESCE(is_default,-1) FROM model_routing_chains ORDER BY id ASC;" #[]
    | throw (IO.userError "routing_chain_store_unavailable")
  let dataRows := rows.extract 1 rows.size
  let explicitDefault := dataRows.any (fun r => r[4]? == some "1")
  let mut out : Array RoutingChain := #[]
  for r in dataRows do
    let cid := (r[0]?).getD ""
    let nm := (r[1]?).getD cid
    let mj := (r[2]?).getD "[]"
    let strip := if r[3]? == some "-1" then cid == "builtin/assistant" else r[3]? == some "1"
    let isDef := if explicitDefault then r[4]? == some "1" else cid == "builtin/smart"
    out := out.push { id := cid, name := nm, targets := parseChainTargetsJson mj providers hydratedProvs cliUrl cliKey (some googleMax) discovery, stripThinking := strip, isDefault := isDef }
  -- Immutable defaults are a derived view, not a second mutable config store.
  -- Persisted ids (even empty/unavailable chains) always win over stock entries.
  for (id, name, entries) in OrbCore.ProxyModelRouting.stockChains do
    if !out.any (fun c => c.id == id) then
      out := out.push { id := id, name := name, targets := parseChainTargetsJson (OrbCore.ProxyModelRouting.entriesJson entries) providers hydratedProvs cliUrl cliKey (some googleMax) discovery, stripThinking := (id == "builtin/assistant"), isDefault := (!explicitDefault && id == "builtin/smart") }
  return out

private def optU32Json (v? : Option UInt32) : String :=
  match v? with | some v => s!"{v}" | none => "null"

private def optU64Json (v? : Option UInt64) : String :=
  match v? with | some v => s!"{v}" | none => "null"

/-- Render `ResolvedEntry[]` JSON for `GET /api/model-routing/chains/:id/resolve`. -/
def renderResolvedChainJson (chain : RoutingChain) (pacingTracker? : Option ProxyPacingTracker) : IO String := do
  let mut items : Array String := Array.mkEmpty chain.targets.size
  for tgt in chain.targets do
    let obsRpm? ← match pacingTracker? with
      | some tr => lookupObservedKeyRpm? tr (pacingAccountKey tgt)
      | none => pure none
    let effAcctRpm? := tgt.accountRpmLimit?.orElse (fun _ => obsRpm?)
    let hasCreds := if tgt.apiKey.isEmpty then "false" else "true"
    let authKind :=
      if tgt.apiKey.isEmpty then "\"none\""
      else if tgt.sidecarCredential?.isSome || tgt.accountId.startsWith "cliproxyapi" then "\"oauth\""
      else "\"api_key\""
    let hasBaseUrl := if tgt.baseUrl.isEmpty then "false" else "true"
    let entryJson :=
      s!"\{\"provider_id\":{jsonEscape tgt.provider},\"model_id\":{jsonEscape tgt.modelId}," ++
      s!"\"account_id\":{jsonEscape tgt.accountId},\"has_credentials\":{hasCreds}," ++
      s!"\"auth_kind\":{authKind},\"has_base_url\":{hasBaseUrl}," ++
      s!"\"rpm_limit\":{optU32Json effAcctRpm?}," ++
      s!"\"max_concurrency\":{optU32Json tgt.accountMaxConcurrency?}," ++
      s!"\"model_rpm_limit\":{optU32Json tgt.modelRpmLimit?}," ++
      s!"\"model_tpm_limit\":{optU64Json tgt.modelTpmLimit?}," ++
      s!"\"model_max_concurrency\":{optU32Json tgt.modelMaxConcurrency?}}"
    items := items.push entryJson
  return "[" ++ String.intercalate "," items.toList ++ "]"

private def findMatchingRoutingChain? (chains : Array RoutingChain) (m : String) : Option RoutingChain :=
  OrbCore.ProxyModelRouting.storedChain? chains m

/-- Resolve direct model ids through the same account/limit hydration as saved
    chains. Unknown bare names do not become CLIProxy model ids or default routes.
    A custom-provider model that is the first target of a saved chain resolves to that
    chain (`customModelChain?`). -/
private def prepareDirectRouteResolver (store : CoreStore) (workingDir : String) (chains : Array RoutingChain)
    (requestedModels : Array String) :
    IO (String → String → Option RoutingChain) := do
  let providers ← listAIProviders store
  let mut customModels : Array (String × String) := #[]
  for p in providers do
    if p.providerType == "custom" then
      let name := OrbCore.ProxyModelRouting.customProviderName p.name
      for model in p.customModels do customModels := customModels.push (name, model.id)
  -- Preserve successful discovery membership without contacting an upstream.
  let discovery ← readDataJsonFile workingDir store.rootDir "model-discovery.json"
  if discovery.fieldNat? "schema_version" == some 1 then
    for observation in (discovery.fieldArr? "connections").getD #[] do
      let pid := (observation.fieldStr? "provider_id").getD ""
      for p in providers do
        let name := OrbCore.ProxyModelRouting.customProviderName p.name
        if p.providerType == "custom" && (pid == name || pid == p.id || pid == s!"custom:{p.id}") then
          let success := observation.fieldOrNull "last_success"
          let models := (success.fieldArr? "models").getD #[]
          let fallback := if success.isNull || success.fieldStr? "completeness" == some "partial" then
              (observation.fieldArr? "fallback_models").getD #[] else #[]
          for model in models ++ fallback do
            if let some id := model.fieldStr? "id" then customModels := customModels.push (name, id)
  -- Reject unknown IDs before probing sidecar account state, including on the proxy hot path.
  unless requestedModels.any (fun key =>
      (OrbCore.ProxyModelRouting.directEntry? key "" customModels).isSome) do
    return fun _ _ => none
  let hydrated ← loadHydratedProviders store workingDir
  let cliKey := ((← lookupInstanceEnv? "CLI_PROXY_API_KEY").getD "").trimAscii.toString
  let cliUrl ← resolveCliProxyBaseUrl
  let googleMax ← resolveGoogleMaxConcurrency store.rootDir
  return fun requested path => Id.run do
    let some (provider, model) := OrbCore.ProxyModelRouting.directEntry? requested path customModels
      | return none
    let targets := (parseChainTargetsJson (OrbCore.ProxyModelRouting.entriesJson #[(provider, model)])
      providers hydrated cliUrl cliKey (some googleMax) discovery).filter (fun t => !t.apiKey.isEmpty)
    -- Explicit in-memory chain snapshots can be the configured standard accounts
    -- (including hermetic transports). Do not resurrect them over disabled store rows.
    let hasConfiguredOwner := providers.any (fun p => p.providerType == provider || p.id == provider ||
        (p.providerType == "custom" && OrbCore.ProxyModelRouting.customProviderName p.name == provider)) ||
      hydrated.any (fun p => p.providerType == provider || p.id == provider)
    let targets := if targets.isEmpty && !hasConfiguredOwner then
        (chains.flatMap (·.targets)).filter (fun t =>
          t.provider == provider && t.modelId == model && !t.apiKey.isEmpty)
      else targets
    -- A custom model that leads a saved chain runs on that chain, so its fallback applies
    -- (`docs/INFERENCE_PROTOCOLS.md`, "Direct custom-provider models").
    if let some led := OrbCore.ProxyModelRouting.customModelChain? chains provider model
        (targets.map (·.accountId)) then
      return some led
    -- Structural guarantee: a direct route can only carry the requested model.
    let keep := fun (t : ProviderTarget) =>
      t.modelId == model || t.modelId == canonicalAntigravityProxyModelId model
    return some { id := requested, name := requested, targets := targets.filter keep }

private def directRoutingChain? (st : CoreAppState) (chains : Array RoutingChain)
    (requested path : String) : IO (Option RoutingChain) := do
  let resolve ← prepareDirectRouteResolver st.store st.cfg.workingDir chains #[requested]
  return resolve requested path

private def routeModelLimits? (chain : RoutingChain) : Option OrbBin.HarnessProxy.ModelLimits := do
  let first ← chain.targets[0]?
  let limitsOf := fun (t : ProviderTarget) =>
    (⟨t.contextLimit.toNat, min t.contextLimit.toNat t.outputLimit.toNat⟩ : OrbBin.HarnessProxy.ModelLimits)
  return chain.targets.foldl (fun budget t => budget.intersect (limitsOf t)) (limitsOf first)

/-- Launch a harness with the smallest window and completion cap across possible targets.
    Use the proxy's exact saved-chain lookup, first-target alias and per-user filtering. -/
def harnessModelPolicies (store : CoreStore) (workingDir : String) (chains : Array RoutingChain)
    (owner : String) (keys : Array String) : IO OrbBin.HarnessProxy.ModelPolicies := do
  let resolve ← if keys.any (fun key => (findMatchingRoutingChain? chains key).isNone) then
      prepareDirectRouteResolver store workingDir chains keys
    else pure (fun _ _ => none)
  let prefs ← getUserProviderPrefs store owner
  let mut policies : OrbBin.HarnessProxy.ModelPolicies := #[]
  for key in keys do
    unless policies.any (fun p => p.1 == key) do
      let chain? := (findMatchingRoutingChain? chains key).orElse fun _ => resolve key "/v1/chat/completions"
      if let some chain := chain? then
        if let some limits := routeModelLimits? (filterChainTargetsForUserPrefs chain prefs) then
          policies := policies.push (key, limits)
  return policies

private def selectRoutingChainForBody (chains : Array RoutingChain) (body : ByteArray) : RoutingChain :=
  let reqModel? :=
    (String.fromUTF8? body).bind fun raw =>
      match OrbBin.Json.parse raw with
      | .ok jv => jv.fieldStr? "model"
      | .error _ => none
  match reqModel?.bind (findMatchingRoutingChain? chains) with
  | some matched => matched
  | none =>
    (chains.find? (·.isDefault)).orElse (fun _ =>
      chains.find? (fun c => c.id == "default" || c.id == "builtin/smart")) |>.getD
      (chains[0]?.getD { id := "default", name := "default", targets := #[] })

private def normalizeTargetHost (h : String) : String :=
  let low := h.trimAscii.toString.toLower
  if low == "local" || low == "localhost" || low == "local-node" || low == "self" then "self"
  else h.trimAscii.toString

private def hash64Fnv1a (s : String) : UInt64 := Id.run do
  let mut h : UInt64 := 14695981039346656037
  for b in s.toUTF8.toList do
    h := (h ^^^ b.toUInt64) * 1099511628211
  return if h == 0 then 1 else h

/-- Render `GET /api/health` response body matching exact CI & client contract. -/
def renderHealthJson (cfg : CoreConfig) (hasDbMultiUsers : Bool := false) : String :=
  let authReq := !cfg.devMode
  let authMode :=
    if cfg.devMode then "disabled"
    else if hasDbMultiUsers || !(parseConfiguredUsers cfg.usersJson).isEmpty then "multi_user"
    else "single_tenant"
  let ghEnabled := !cfg.githubClientId.isEmpty
  let libVal := if cfg.libraryRemote.isEmpty then "null" else jsonEscape cfg.libraryRemote
  let devStr := if cfg.devMode then "true" else "false"
  let authStr := if authReq then "true" else "false"
  let ghStr := if ghEnabled then "true" else "false"
  s!"\{\"status\":\"ok\",\"version\":\"0.7.10\",\"dev_mode\":{devStr},\"auth_required\":{authStr},\"auth_mode\":{jsonEscape authMode},\"max_iterations\":{cfg.maxIterations},\"library_remote\":{libVal},\"github_enabled\":{ghStr},\"dashboard_github_login_enabled\":{ghStr},\"github_oauth_client_state\":true}"

private def hasMultipleActiveUsers (st : CoreStore) : IO Bool := do
  match ← execParamQuery st.missionsDb "SELECT COUNT(*) FROM users WHERE disabled=0;" #[] with
  | .ok rows => return (((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 1
  | .error _ => return false

private def clampControlSpendU32 (v : UInt64) : UInt32 :=
  if v > 0xFFFFFFFF then 0xFFFFFFFF else v.toUInt32

/-- A member-supplied provider `base_url` must be public `https://` (no loopback, link-local,
    private or `.internal`/`.local` hosts), so a shared account cannot point Core's proxy at
    an internal service. -/
private def memberProviderBaseUrlAllowed (url : String) : Bool :=
  let u := url.trimAscii.toString.toLower
  if !u.startsWith "https://" then false else
  let rest := ((u.splitOn "://")[1]?).getD ""
  let hostPort := ((rest.splitOn "/").headD "")
  let host := if hostPort.startsWith "[" then hostPort else ((hostPort.splitOn ":").headD "")
  !(host.isEmpty || host.startsWith "[" || host == "localhost" || host.endsWith ".localhost" ||
    host.endsWith ".internal" || host.endsWith ".local" || host.startsWith "127." ||
    host.startsWith "10." || host.startsWith "192.168." || host.startsWith "169.254." ||
    host.startsWith "0." || (host.startsWith "172." &&
      (((host.splitOn ".")[1]?).bind String.toNat? |>.map (fun n => 16 ≤ n && n ≤ 31) |>.getD false)) ||
    (host.all (fun c => c.isDigit || c == '.') && host.startsWith "100."))

/-- Authorize an `admin`-only operation (`opClass = 1`) via `Orb.Kernel.multiuserRbacStep`. -/
private def requireAdminPrincipal (caller : CallerPrincipal) : Option (Nat × String) :=
  let disFlag : UInt8 := if caller.disabled then 1 else 0
  let roleCode : UInt8 := if caller.role == "admin" then 1 else 0
  let rbacWord := Orb.Kernel.multiuserRbacStep 1 disFlag 1 roleCode 1 0 0
  if (rbacWord &&& 1) == 1 then
    none
  else
    let status := ((rbacWord >>> 1) &&& 0xFFFF).toNat
    some (if status == 0 then 403 else status, "{\"error\":\"admin_required\"}")

/-- Authorize a mission read/collaborate (`ownerMutate = false`, `opClass = 2`) or owner-only
    mutation (`ownerMutate = true`, `opClass = 3`) via `Orb.Kernel.multiuserRbacStep`.
    - Returns `404` when the mission does not exist OR when the caller is neither owner nor shared
      participant (even if `caller.role == "admin"` — strict non-disclosure!).
    - Returns `403` when a shared participant attempts an owner-only mutation (`ownerMutate == true`). -/
private def authorizeMissionOp
    (st : CoreAppState)
    (caller : CallerPrincipal)
    (missionId : String)
    (ownerMutate : Bool) : IO (Option (Nat × String)) := do
  if caller.isLegacyUnscoped then
    return none
  let (exists_, isOwner, isPart) ← getMissionRelationship st.store missionId caller.userId
  if !exists_ then
    return some (404, "{\"error\":\"mission_not_found\"}")
  let disFlag : UInt8 := if caller.disabled then 1 else 0
  let roleCode : UInt8 := if caller.role == "admin" then 1 else 0
  let opClass : UInt8 := if ownerMutate then 3 else 2
  let rbacWord := Orb.Kernel.multiuserRbacStep
    1 disFlag 1 roleCode opClass (if isOwner then 1 else 0) (if isPart then 1 else 0)
  if (rbacWord &&& 1) == 1 then
    return none
  let status := ((rbacWord >>> 1) &&& 0xFFFF).toNat
  if status == 403 then
    return some (403, "{\"error\":\"owner_required\"}")
  else
    return some (404, "{\"error\":\"mission_not_found\"}")

/-- Classify placement `(targetKind, nodeAdminOnly)` for `Orb.Kernel.placementRoleAdmit`:
    `0` = Core host/container, `1` = colocated Core node (`sepolia` / `agent-core` / `dgx-spark-admin`),
    `2` = dedicated fleet node, `3` = managed ephemeral VM (`auto-managed*` / `managed-*` / `managed_vm`),
    `4` = client-local (`orb-locald`). -/
private def classifyMissionPlacementTarget
    (clientPlaced : Bool)
    (placeKind : String)
    (remoteNodeId? : Option String)
    (tags : Array String := #[])
    (staticNodes : Array StaticRemoteNode := #[]) : UInt8 × UInt8 :=
  if clientPlaced || placeKind == "client" then
    (4, 0)
  else
    let tagNode? := (tags.find? (fun t => t.startsWith "remote-node:" || t.startsWith "remote_node:")).map (fun t => (t.drop 12).toString)
    let effNode := (remoteNodeId?.orElse (fun _ => tagNode?) |>.getD "").trimAscii.toString.toLower
    let matchedNode? := staticNodes.find? (fun n => n.id.trimAscii.toString.toLower == effNode)
    let isReservedNode :=
      match matchedNode? with
      | some n => OrbCore.AutoPlacement.reserved n
      | none => OrbCore.AutoPlacement.reserved { id := effNode, baseUrl := "", tokenEnv := "" }
    if placeKind == "managed_vm" || placeKind.startsWith "managed-" ||
       effNode == "auto-managed" || effNode.startsWith "auto-managed:" || effNode.startsWith "managed-" then
      (3, 0)
    else if effNode.isEmpty || effNode == "local" || effNode == "core" || effNode == "self" then
      (0, 1)
    else if isReservedNode || effNode.endsWith "-core" ||
            tags.any (fun t => t == "admin_only" || t == "admin-only") then
      (1, 1)
    else
      (2, 0)

/-- Enforce `Orb.Kernel.placementRoleAdmit` for `caller` launching/transferring/forking onto `(targetKind, nodeAdminOnly)`. -/
private def checkPlacementForCaller
    (caller : CallerPrincipal)
    (targetKind nodeAdminOnly : UInt8) : Option (Nat × String) :=
  if caller.isLegacyUnscoped then
    none
  else
    let roleCode : UInt8 := if caller.role == "admin" then 1 else 0
    let validUx : UInt8 :=
      match caller.unixUsername? with
      | some ux => if validUnixUsername ux then 1 else 0
      | none => 0
    if Orb.Kernel.placementRoleAdmit roleCode targetKind nodeAdminOnly validUx == 1 then
      none
    else if roleCode == 0 && (targetKind == 0 || targetKind == 1 || nodeAdminOnly != 0) then
      some (403, "{\"error\":\"core_target_forbidden_for_member\",\"message\":\"Core and colocated admin nodes are restricted to admin accounts.\"}")
    else
      some (403, "{\"error\":\"unix_username_required\",\"message\":\"A valid Linux unix_username is required to run remote missions.\"}")

private def renderUserSummaryJson (u : UserRecord) (spentTodayCents : UInt64 := 0) (includeSpent : Bool := false) : String :=
  let unixJson := match u.unixUsername? with | some ux => jsonEscape ux | none => "null"
  let capJson := match u.dailySpendCapCents? with | some c => s!"{c}" | none => "null"
  let spentField := if includeSpent then s!",\"spent_today_cents\":{spentTodayCents}" else ""
  s!"\{\"id\":{jsonEscape u.id},\"username\":{jsonEscape u.username},\"role\":{jsonEscape u.role},\"unix_username\":{unixJson},\"daily_spend_cap_cents\":{capJson}{spentField}}"

/-- A sign-in grant: a fresh 24 h access token, the refresh credential when there is one
    (`docs/specs/session-refresh.md`) and the user summary. -/
private def sessionGrantJson (secret : String) (u : UserRecord) (now : UInt64)
    (refresh? : Option (String × UInt64)) : String :=
  let exp := now + accessTokenTtlSec
  let tok := mintSessionTokenV2 secret u.id u.role u.sessionEpoch exp
  let rt := match refresh? with
    | some (r, rexp) => s!",\"refresh_token\":{jsonEscape r},\"refresh_expires_at\":{rexp}"
    | none => ""
  s!"\{\"token\":{jsonEscape tok},\"exp\":{exp},\"expires_at\":{exp}{rt},\"user\":{renderUserSummaryJson u}}"

/-- Minimal HTTP wire response builder with safe CORS & header sanitization. -/
structure CoreHttpResponse where
  status      : Nat
  contentType : String := "application/json"
  corsOrigin? : Option String := none
  extraHdrs   : Array (String × String) := #[]
  body        : ByteArray
  /-- When set, `body` is ignored and the connection writer relays the body as
      `Transfer-Encoding: chunked` pieces handed to the given emitter, returning
      whether the upstream body completed normally. -/
  bodyStream? : Option ((ByteArray → IO Bool) → IO Bool) := none
  deriving Inhabited

/-- Bridge every persisted `appendMissionEvent` onto `BroadcastHub` with its exact
    SQLite `mission_events.seq` (`RUN-05`). Internal `__presentation__` notices and persisted
    activity/turn/status events emit sanitized, per-subscriber-authorized `mission_presentation`
    hints (mirroring `/api/control/sync`, with `owner_uid`/`shared_uids` stripped and no `id: 0`
    cursor reset) for `?profile=presentation` subscribers. -/
def attachSseEventBridge (store : CoreStore) (hub : BroadcastHub) : IO (IO Unit) := do
  markBroadcastHubBridged hub
  let lookupBtwParent? (mid : String) : IO (Option String) := do
    match ← execParamQuery store.missionsDb "SELECT COALESCE(tags,'[]') FROM missions WHERE id=?1 LIMIT 1;" #[mid] with
    | .ok rows =>
      let tagsJson := if rows.size > 1 then (rows[1]![0]?).getD "[]" else "[]"
      return extractBtwParentIdFromTagsJson? tagsJson
    | .error _ => return none
  let renderSsePresentation (mid kind : String) (label? btwParent? : Option String) : String := Id.run do
    let mut fields : Array (String × JVal) := #[
      ("type", .str "mission_presentation"),
      ("mission_id", .str mid),
      ("kind", .str kind)
    ]
    if let some lbl := label? then
      fields := fields.push ("label", .str lbl)
    if let some bp := btwParent? then
      if !bp.isEmpty then
        fields := fields.push ("btw_parent_id", .str bp)
    return renderCompact (.obj fields)
  registerMissionEventListener store fun mid seq evType payloadJson _createdAt => do
    if evType == "__presentation__" then
      let jv := (OrbBin.Json.parse payloadJson).toOption.getD (.obj #[])
      let kind := (jv.fieldStr? "kind").getD "mission_updated"
      let hintBtw? := (jv.fieldStr? "btw_parent_id").filter (!·.isEmpty)
      if kind == "mission_deleted" then
        let sanitized := renderSsePresentation mid kind none hintBtw?
        let ownerUid? := (jv.fieldStr? "owner_uid").filter (!·.isEmpty)
        let sharedUids : Array String :=
          match jv.fieldArr? "shared_uids" with
          | some xs => xs.filterMap JVal.asStr?
          | none => #[]
        publishControlEvent (some hub) "mission_presentation" sanitized (some mid) none ownerUid? sharedUids true
      else
        let effBtw? ← match hintBtw? with
          | some b => pure (some b)
          | none => lookupBtwParent? mid
        let activity? := if kind == "mission_activity" then jv.fieldStr? "label" else none
        let sanitized := renderSsePresentation mid kind activity? effBtw?
        publishControlEvent (some hub) "mission_presentation" sanitized (some mid) none
    else
      let ssePayload := if evType == "text_delta" then stripInternalDeltaFromPayload payloadJson else payloadJson
      publishControlEvent (some hub) evType ssePayload (some mid) (some seq)
      if evType == "tool_call" || evType == "thinking" then
        let dbBtw? ← lookupBtwParent? mid
        let lbl := (deriveEventActivityLabel? evType payloadJson).getD (if evType == "thinking" then "Thinking…" else "Working…")
        let presPayload := renderSsePresentation mid "mission_activity" (some lbl) dbBtw?
        publishControlEvent (some hub) "mission_presentation" presPayload (some mid) none
      else if evType == "user_message" || evType == "assistant_message" ||
              evType == "assistant_message_canonical" || evType == "mission_status_changed" ||
              evType == "mission_settings_updated" || evType == "error" then
        let dbBtw? ← lookupBtwParent? mid
        let presPayload := renderSsePresentation mid evType none dbBtw?
        publishControlEvent (some hub) "mission_presentation" presPayload (some mid) none

/-- Build a held-open `text/event-stream` response for the control SSE routes.
    `initialFrame` is emitted as the first chunk, then queued `BroadcastHub` frames are relayed
    (filtered to this caller's visible missions and `kindsFilter`, deduplicating any buffered
    events whose `seq ≤ lastSnapshotSeq`), with `: keep-alive` comments between idle periods
    and a `stream_lagged` notice when the 256-frame subscriber queue overflows.
    The stream ends when the client disconnects or the caller's session is no longer valid. -/
def sseStreamResponse (st : CoreAppState) (caller : CallerPrincipal) (reqOrigin? : Option String)
    (missionFilter? : Option String) (kindsFilter : Array String) (initialFrame : String)
    (preRegisteredSub? : Option SseSubscriber := none)
    (reqHdrs : Array (String × String) := #[])
    (lastSnapshotSeq : UInt64 := 0)
    (initialLagged : Bool := false) : CoreHttpResponse :=
  let visibleMissionUncached (liveCaller : CallerPrincipal) (mid? : Option String) : IO Bool := do
    match mid? with
    | none =>
      if missionFilter?.isSome then return false
      return liveCaller.isLegacyUnscoped || liveCaller.role == "admin"
    | some mid =>
      if mid.isEmpty then
        if missionFilter?.isSome then return false
        return liveCaller.isLegacyUnscoped || liveCaller.role == "admin"
      if let some want := missionFilter? then
        if want != mid then return false
      if liveCaller.isLegacyUnscoped then
        return true
      return (← authorizeMissionOp st liveCaller mid false).isNone
  let kindsAllows (evType : String) : Bool :=
    if evType == "mission_presentation" then
      -- Emit `mission_presentation` ONLY when requested (`?profile=presentation` or
      -- `?kinds=...mission_presentation...`), keeping mission transcript streams and
      -- unrelated `?kinds=` filters completely clean (`RUN-05`).
      kindsFilter.contains "mission_presentation"
    else if kindsFilter.isEmpty then true
    else if evType == "stream_lagged" || evType == "missions_snapshot" || evType == "snapshot" then true
    else kindsFilter.contains evType
  let resolveLiveCaller? : IO (Option CallerPrincipal) := do
    if !reqHdrs.isEmpty then
      resolveCallerPrincipal? st reqHdrs (← coreEpochSec) (allowWsSubproto := true)
    else if caller.isLegacyUnscoped then
      return some caller
    else
      match ← getUserById? st.store caller.userId with
      | none => return none
      | some u =>
        if u.disabled || u.sessionEpoch != caller.sessionEpoch then return none
        return some (CallerPrincipal.ofUserRecord u false)
  {
    status := 200
    contentType := "text/event-stream"
    corsOrigin? := reqOrigin?
    extraHdrs := #[]
    body := ByteArray.empty
    bodyStream? := some fun emit => do
      let some hub := st.broadcastHub?
        | do discard <| emit initialFrame.toUTF8; return true
      let sub ← match preRegisteredSub? with
        | some s => pure s
        | none => registerSseSubscriberFull hub missionFilter?
      try
        if !(← emit initialFrame.toUTF8) then return false
        if initialLagged then
          let lagFrame := formatSseFrame "stream_lagged" "{\"reason\":\"replay_truncated\"}" (if lastSnapshotSeq > 0 then some lastSnapshotSeq else none)
          if !(← emit lagFrame.toUTF8) then return false
        let keepAliveMs : Nat := max 20 (st.sseKeepAliveMs?.getD 15000)
        let callerRevalidateMs : Nat := 1000
        let missionVisTtlMs : Nat := 1000
        let startMs ← IO.monoMsNow
        let mut lastActivityMs := startMs
        let mut lastCallerCheckMs := startMs
        let mut cachedCaller? : Option CallerPrincipal := some caller
        let mut missionVisCache : Array (String × Nat × Bool) := #[]
        let mut running := true
        let mut maxEmittedSeq : UInt64 := lastSnapshotSeq
        while running do
          let nowCheckMs ← IO.monoMsNow
          if nowCheckMs - lastCallerCheckMs ≥ callerRevalidateMs then
            cachedCaller? ← resolveLiveCaller?
            lastCallerCheckMs := nowCheckMs
          let some liveCaller := cachedCaller?
            | do running := false; break
          let dropped ← sub.droppedRef.swap 0
          if dropped > 0 then
            let lagFrame := formatSseFrame "stream_lagged" s!"\{\"dropped\":{dropped}}" none
            if !(← emit lagFrame.toUTF8) then
              running := false
              break
            lastActivityMs ← IO.monoMsNow
          let _ ← sub.queueRef.swap #[]
          let events ← sub.eventsRef.swap #[]
          if !events.isEmpty then
            for ev in events do
              if running then
                -- Deduplicate buffered events already included in the initial snapshot (`RUN-05`).
                let isDup := missionFilter?.isSome &&
                  match ev.seq? with
                  | some s => s ≤ maxEmittedSeq
                  | none => false
                if !isDup then
                  let allowed ←
                    if ev.isDeletedPresentation || ev.aclOwnerUid?.isSome then
                      if let some want := missionFilter? then
                        if ev.missionId? != some want then pure false
                        else if liveCaller.isLegacyUnscoped then pure true
                        else
                          let aclOwner := ev.aclOwnerUid?.getD ""
                          if ev.isDeletedPresentation && aclOwner.isEmpty &&
                             liveCaller.role == "admin" && !liveCaller.disabled then
                            pure true
                          else
                            let isOwner := !liveCaller.userId.isEmpty && !aclOwner.isEmpty && aclOwner == liveCaller.userId
                            let isPart := !liveCaller.userId.isEmpty && ev.aclSharedUids.contains liveCaller.userId
                            let disFlag : UInt8 := if liveCaller.disabled then 1 else 0
                            let roleCode : UInt8 := if liveCaller.role == "admin" then 1 else 0
                            let rbacWord := Orb.Kernel.multiuserRbacStep
                              1 disFlag 1 roleCode 2 (if isOwner then 1 else 0) (if isPart then 1 else 0)
                            pure ((rbacWord &&& 1) == 1)
                      else if liveCaller.isLegacyUnscoped then pure true
                      else
                        let aclOwner := ev.aclOwnerUid?.getD ""
                        if ev.isDeletedPresentation && aclOwner.isEmpty &&
                           liveCaller.role == "admin" && !liveCaller.disabled then
                          pure true
                        else
                          let isOwner := !liveCaller.userId.isEmpty && !aclOwner.isEmpty && aclOwner == liveCaller.userId
                          let isPart := !liveCaller.userId.isEmpty && ev.aclSharedUids.contains liveCaller.userId
                          let disFlag : UInt8 := if liveCaller.disabled then 1 else 0
                          let roleCode : UInt8 := if liveCaller.role == "admin" then 1 else 0
                          let rbacWord := Orb.Kernel.multiuserRbacStep
                            1 disFlag 1 roleCode 2 (if isOwner then 1 else 0) (if isPart then 1 else 0)
                          pure ((rbacWord &&& 1) == 1)
                    else match ev.missionId? with
                    | none => visibleMissionUncached liveCaller none
                    | some mid =>
                      if liveCaller.isLegacyUnscoped then
                        visibleMissionUncached liveCaller (some mid)
                      else
                        let evNowMs ← IO.monoMsNow
                        match missionVisCache.find? (fun (m, ts, _) => m == mid && evNowMs - ts < missionVisTtlMs) with
                        | some (_, _, ok) => pure ok
                        | none =>
                          let ok ← visibleMissionUncached liveCaller (some mid)
                          missionVisCache := (missionVisCache.filter (fun (m, ts, _) => m != mid && evNowMs - ts < missionVisTtlMs)).push (mid, evNowMs, ok)
                          pure ok
                  if allowed && kindsAllows ev.eventType then
                    if !(← emit ev.frame.toUTF8) then
                      running := false
                    else
                      if missionFilter?.isSome then
                        if let some s := ev.seq? then
                          if s > maxEmittedSeq then maxEmittedSeq := s
                      lastActivityMs ← IO.monoMsNow
          else
            let nowMs ← IO.monoMsNow
            if nowMs - lastActivityMs ≥ keepAliveMs then
              if !(← emit ": keep-alive\n\n".toUTF8) then
                running := false
              else
                lastActivityMs ← IO.monoMsNow
            else
              IO.sleep 20
        return false
      finally
        unregisterSseSubscriber hub sub.id
  }

private def reasonPhrase : Nat → String
  | 101 => "Switching Protocols"
  | 200 => "OK"
  | 201 => "Created"
  | 202 => "Accepted"
  | 204 => "No Content"
  | 400 => "Bad Request"
  | 401 => "Unauthorized"
  | 403 => "Forbidden"
  | 404 => "Not Found"
  | 409 => "Conflict"
  | 413 => "Payload Too Large"
  | 422 => "Unprocessable Entity"
  | 429 => "Too Many Requests"
  | 501 => "Not Implemented"
  | 502 => "Bad Gateway"
  | 503 => "Service Unavailable"
  | _   => "Internal Server Error"

def isAllowedCorsOrigin (devMode : Bool) (origin : String) : Bool :=
  let t := origin.trimAscii.toString
  if t.isEmpty then false
  else if t == "null" || t == "orb://localhost" || t == "tauri://localhost" then true
  else if t.startsWith "http://127.0.0.1:" || t.startsWith "http://localhost:" ||
          t == "http://127.0.0.1" || t == "http://localhost" then true
  else if !devMode && t.startsWith "https://" then true
  else false

private def safeHeaderLine? (k v : String) : Option String :=
  if k.toList.any (fun c => c == '\r' || c == '\n' || c.toNat == 0) ||
     v.toList.any (fun c => c == '\r' || c == '\n' || c.toNat == 0) then
    none
  else
    some s!"{k}: {v}\r\n"

/-- One `Transfer-Encoding: chunked` frame (`size-hex CRLF data CRLF`); empty input is the terminator. -/
def encodeHttpChunk (data : ByteArray) : ByteArray :=
  if data.isEmpty then "0\r\n\r\n".toUTF8
  else (String.ofList (Nat.toDigits 16 data.size) ++ "\r\n").toUTF8 ++ data ++ "\r\n".toUTF8

def encodeCoreHttpResponseHead (r : CoreHttpResponse) (keepAlive : Bool := false) : ByteArray := Id.run do
  let corsHdr :=
    match r.corsOrigin? with
    | some orig =>
      if orig.toList.any (fun c => c == '\r' || c == '\n' || c.toNat == 0) then ""
      else
        s!"Access-Control-Allow-Origin: {orig}\r\n" ++
        "Vary: Origin\r\n" ++
        "Access-Control-Allow-Headers: Authorization, Content-Type, Idempotency-Key, X-Paloma-Approval, X-Orb-Token, X-Orb-Lease, X-Language, Last-Event-ID, Cache-Control, Accept\r\n" ++
        "Access-Control-Expose-Headers: X-Orb-Events-Protocol, X-Has-More, X-Next-Cursor, X-Page-Max-Sequence, X-Max-Sequence, Content-Disposition, Retry-After, X-Request-Id\r\n" ++
        "Access-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS\r\n"
    | none => ""
  let connHdr :=
    if keepAlive then "Connection: keep-alive\r\nKeep-Alive: timeout=15, max=64\r\n"
    else "Connection: close\r\n"
  let mut head :=
    s!"HTTP/1.1 {r.status} {reasonPhrase r.status}\r\n" ++
    s!"Content-Type: {r.contentType}\r\n" ++
    (if r.bodyStream?.isSome then "Transfer-Encoding: chunked\r\nCache-Control: no-cache\r\nX-Accel-Buffering: no\r\n"
     else s!"Content-Length: {r.body.size}\r\n") ++
    corsHdr ++
    connHdr
  for (k, v) in r.extraHdrs do
    if let some ln := safeHeaderLine? k v then
      head := head ++ ln
  head := head ++ "\r\n"
  return head.toUTF8

def encodeCoreHttpResponse (r : CoreHttpResponse) (keepAlive : Bool := false) : ByteArray :=
  encodeCoreHttpResponseHead r keepAlive ++ (if r.bodyStream?.isSome then ByteArray.empty else r.body)

def writeCoreHttpResponse (write : ByteArray → IO Bool)
    (r : CoreHttpResponse) (keepAlive : Bool := false) : IO Bool := do
  if !(← write (encodeCoreHttpResponseHead r keepAlive)) then return false
  if r.bodyStream?.isSome || r.body.isEmpty then return true
  write r.body

private def acceptsGzipEncoding (hdrs : Array (String × String)) : Bool :=
  match lookupHeaderCI hdrs "accept-encoding" with
  | none => false
  | some raw =>
    (raw.splitOn ",").any fun item =>
      let tok := item.trimAscii.toString.toLower
      (tok == "gzip" || tok.startsWith "gzip;") && !(tok.splitOn "q=0").any (fun s => s == "" || s.startsWith ",")

private def headerRequestsClose (hdrs : Array (String × String)) : Bool :=
  match lookupHeaderCI hdrs "connection" with
  | none => false
  | some raw => (raw.splitOn ",").any (fun t => t.trimAscii.toString.toLower == "close")

def maybeGzipHttpResponse (req : HttpRequest) (r : CoreHttpResponse) : CoreHttpResponse :=
  if req.method == "HEAD" || r.bodyStream?.isSome || (r.status != 200 && r.status != 201) || r.body.size < 1024 then
    r
  else if !acceptsGzipEncoding req.headers then
    r
  else if r.extraHdrs.any (fun (k, _) => k.toLower == "content-encoding") then
    r
  else
    let gz := OrbNetLeaf.Gzip.gzipCompress r.body
    if gz.size < r.body.size then
      { r with
        body := gz
        extraHdrs := r.extraHdrs ++ #[("Content-Encoding", "gzip"), ("Vary", "Accept-Encoding")]
      }
    else
      r

def jsonResponse (status : Nat) (bodyStr : String) (extraHdrs : Array (String × String) := #[])
    (corsOrigin? : Option String := none) : CoreHttpResponse :=
  { status := status, contentType := "application/json", corsOrigin? := corsOrigin?, extraHdrs := extraHdrs, body := bodyStr.toUTF8 }

private def isWsUpgradePath (cleanPath rawTarget : String) : Bool :=
  cleanPath == "/api/console/ws" ||
  cleanPath == "/api/monitoring/ws" ||
  cleanPath == "/api/control/sync" ||
  cleanPath == "/api/control/account-vpn-relay" ||
  cleanPath == "/api/desktop/stream" ||
  (matchRoutePattern? "/api/workspaces/:id/shell" rawTarget).isSome

def negotiateWsSubprotocol? (hdrs : Array (String × String)) : Option String :=
  match lookupHeaderCI hdrs "sec-websocket-protocol" with
  | none => none
  | some raw =>
    let parts := (raw.splitOn ",").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    if parts.contains "orb-sync.v1" then
      some "orb-sync.v1"
    else
      match parts.find? (·.startsWith "jwt.") with
      | some p => some p
      | none => if parts.contains "sandboxed" then some "sandboxed" else none

private def nextUniqueId (st : CoreAppState) (prefixStr : String) (nowEpochSec : UInt64) : IO String := do
  let seq ← st.seqRef.modifyGet fun n => (n + 1, n + 1)
  return s!"{prefixStr}-{nowEpochSec}-{seq}"

/-- A fresh MCP session id. It must be random: an id from Core's in-memory counter restarts at 1
    with every Core restart and collides with the sessions already stored, so the insert failed
    (external sessions answered `session_store_unavailable`; mission sessions were dropped silently,
    and their tokens were then refused with 401). -/
private def nextMcpSessionUuid (_st : CoreAppState) : IO String :=
  OrbBin.PosixExt.newUuidV4

private def bodyHasImages (jv : JVal) : Bool :=
  match jv.fieldArr? "attachments" with
  | none => false
  | some xs => xs.any fun item =>
      let kind := (item.fieldStr? "kind").getD ""
      let mime := (item.fieldStr? "mime_type").getD ((item.fieldStr? "content_type").getD "")
      kind == "image" || mime.startsWith "image/"

private def isClientPlacement (placement? : Option String) (tags : Array String) : Bool :=
  (placement?.map (fun p => p == "client" || p.startsWith "client:")).getD false ||
  tags.any (fun t => t == "placement:client" || t.startsWith "placement:client:")

private def isMissionIdleForCyberChange (st : CoreAppState) (m : MissionRecord) : IO Bool := do
  if !isStatusMovable m.status then
    return false
  match ← execParamQuery st.store.missionsDb
      "SELECT COUNT(*) FROM mission_runs WHERE mission_id=?1 AND execution_state<>'terminal';" #[m.id] with
  | .error _ => return false
  | .ok rs => return (((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 1) == 0

private def targetSupportsExplicitCyber (tgt : ProviderTarget) (requestedModel cleanPath : String) : Bool :=
  let fullUrl := trimTrailingSlashes tgt.baseUrl.trimAscii.toString ++ cleanPath
  let preservesModel := tgt.modelId.isEmpty || bareModel tgt.modelId == requestedModel
  preservesModel && cyberEntrySupported tgt.provider requestedModel fullUrl tgt.apiKey false false

/-- Settings as returned to clients: no password hash (`auth`, `password_hash`, `dashboard_password_hash`)
    and no Bitwarden token in any of its spellings. -/
private def redactSettingsSecrets (settings : JVal) : JVal :=
  let base := (((settings.removeField "password_hash").removeField "dashboard_password_hash").removeField "auth").removeField "bws_access_token"
  let base := redactLegacyTelemetry base
  match base.field? "bitwarden" with
  | some bw => base.setField "bitwarden" ((bw.removeField "encrypted_access_token").removeField "access_token")
  | none => base

private def planChainState (st : CoreAppState) (chain : RoutingChain) (nowEpochSec : UInt64) : IO ChainPlan := do
  match st.healthTracker? with
  | some htr =>
    let hPlan ← planChainFromHealth htr chain nowEpochSec
    let disabledIds ← snapshotDisabledHealthAccountIds htr
    let extra := (activeCooldowns (← st.proxyCooldownsRef.get) nowEpochSec).filter fun c =>
      !disabledIds.contains c.accountId && !hPlan.cooling.any (fun h => h.accountId == c.accountId)
    if extra.isEmpty then
      return hPlan
    else
      let enabledTargets := chain.targets.filter (fun t => !disabledIds.contains t.accountId)
      let mergedCooling := coolingFor enabledTargets (hPlan.cooling ++ extra)
      return { eligible := capProxyTargets (eligibleTargets enabledTargets mergedCooling), cooling := mergedCooling }
  | none =>
    let cooldowns ← st.proxyCooldownsRef.get
    return planChain chain cooldowns nowEpochSec

private def isMissionOwnedChain
    (st : CoreAppState) (mid : String) (chains : Array RoutingChain)
    (cleanPath chainId : String) : IO Bool := do
  let some mRec ← getMission? st.store mid | return false
  let rawMissionModel := mRec.modelOverride.trimAscii.toString
  let bLow := mRec.backend.trimAscii.toString.toLower
  let defaultChainId? := (chains.find? (·.isDefault)).map (·.id)
  let normMissionModel :=
    if bLow == "opencode" && rawMissionModel.startsWith "sandboxed-sh/" then
      (rawMissionModel.drop 13).toString
    else
      rawMissionModel
  let effMissionModel :=
    if !normMissionModel.isEmpty then normMissionModel
    else if bLow == "opencode" then "builtin/smart"
    else if bLow == "codex" then defaultCodexModel
    else ""
  if effMissionModel.isEmpty then
    if chainId == "default" || chainId == "builtin/smart" || chainId == "smart" ||
        defaultChainId? == some chainId then
      return true
    if bLow == "claudecode" || bLow == "claude" then
      match OrbCore.ProxyModelRouting.directEntry? chainId cleanPath with
      | some ("anthropic", mdl) => return !containsSubstring mdl.toLower "haiku"
      | _ => return false
    return false
  match findMatchingRoutingChain? chains effMissionModel with
  | some mc => return mc.id == chainId
  | none =>
    match ← directRoutingChain? st chains effMissionModel cleanPath with
    | some dc =>
      return dc.id == chainId ||
        ((OrbCore.ProxyModelRouting.directEntry? effMissionModel cleanPath).isSome &&
         OrbCore.ProxyModelRouting.directEntry? effMissionModel cleanPath ==
           OrbCore.ProxyModelRouting.directEntry? chainId cleanPath)
    | none => return bareModel effMissionModel == bareModel chainId

private def chainCooldownStopReason?
    (chainId : String) (cooling : Array AccountCooldown)
    (nowEpochSec : UInt64) (allowUnconfigured : Bool := true) : Option (String × String) :=
  if cooling.isEmpty then
    if allowUnconfigured then
      some ("remote_configuration", s!"Routing chain '{chainId}' has no configured target. Stopping turn.")
    else
      none
  else
    let soonest := (soonestCooldown? cooling).getD
      { accountId := "", untilEpoch := nowEpochSec + 60, reason := .rateLimit, label := "" }
    let waitSecs := soonest.remainingSecs nowEpochSec
    let returnIso := formatEpochIso8601Utc soonest.untilEpoch
    -- Transient refusals (rate limit, overload, server error) cool down for at
    -- most `maxTransientCooldownSecs`: the harness retries and the turn goes on.
    -- Only quota exhaustion and authentication failures stop running turns (R33).
    match soonest.reason with
    | .usageLimit =>
      if waitSecs > 60 then
        some ("remote_quota",
          s!"No eligible provider target in chain '{chainId}'; soonest target returns at {returnIso} (in {waitSecs}s). Stopping turn.")
      else none
    | .authFailure =>
      if waitSecs > 60 then
        some ("provider_unavailable",
          s!"Provider is unavailable in chain '{chainId}'; soonest target returns at {returnIso} (in {waitSecs}s). Stopping turn.")
      else none
    | .rateLimit | .overloaded | .serverError => none

private def interruptMissionTurn
    (st : CoreAppState) (mid termReason errMsg : String) (nowEpochSec : UInt64) : IO Unit := do
  let nowIso := formatEpochIso8601Utc nowEpochSec
  match ← hostedStop st.store mid nowIso termReason (onlyWhenRunning := true) with
  | .error _ => return ()
  | .ok stopGen =>
    let errPayload := renderCompact (.obj #[("message", .str errMsg)])
    discard <| appendMissionEvent st.store mid "error" errPayload nowIso
    if !(← isBroadcastHubBridged st.broadcastHub?) then
      publishControlEvent st.broadcastHub? "error" errPayload (some mid)
    let stillAtStopGen : IO Bool := do
      match ← getMission? st.store mid with
      | some m => return m.runGeneration == stopGen && m.status == "interrupted"
      | none => return false
    if ← stillAtStopGen then
      try
        if let some mgr := st.warmMgr? then
          OrbBin.ClaudeControl.stopHarnessBefore mgr mid stopGen
      catch _ => pure ()
    if ← stillAtStopGen then
      try
        discard <| cancelActiveRemoteJobForMission st.store st.managedStore? st.relayHub? mid errMsg "provider_error"
      catch _ => pure ()
    if ← stillAtStopGen then
      let statusPayload := renderCompact (.obj #[("status", .str "interrupted"), ("reason", .str termReason), ("mission_id", .str mid)])
      publishControlEvent st.broadcastHub? "mission_status_changed" statusPayload (some mid)

/-- When a mission-bound `/v1/*` request authenticated by the mission's own `orb-mpt-v1_...`
    proxy token hits the mission's own routing chain with no eligible target and the soonest
    cooling target is > 60 seconds away (or the chain has no configured target at all),
    stop the mission's running turn once via the same entry point user Stop uses (`hostedStop` +
    `cancelActiveRemoteJobForMission` with actor `provider_error` + local warm harness stop),
    and emit one mission `error` event with zero account identifiers. -/
private def stopMissionTurnForUnavailableChain
    (st : CoreAppState) (provenMid? : Option String) (chains : Array RoutingChain)
    (cleanPath : String) (chainId : String)
    (cooling : Array AccountCooldown) (nowEpochSec : UInt64) : IO Unit := do
  let some mid := provenMid? | return ()
  unless ← isMissionOwnedChain st mid chains cleanPath chainId do return ()
  let some (termReason, rawErrMsg) := chainCooldownStopReason? chainId cooling nowEpochSec true | return ()
  let loginMessage? ← sidecarLoginFailureMessage st.store st.cfg.workingDir (cooling.map (·.accountId))
  let errMsg := loginMessage?.map (fun msg => s!"{msg} {rawErrMsg}") |>.getD rawErrMsg
  interruptMissionTurn st mid termReason errMsg nowEpochSec

private def proxySpendDenial? (st : CoreAppState) (ownerRec : UserRecord) (utcDay : String) :
    IO (Option String) := do
  let (infSpent, cmpSpent) ← getUserSpentTodayCents st.store ownerRec.id utcDay
  let userSpent := infSpent + cmpSpent
  let mf ← st.managedRef.get
  let globalActive : UInt8 := if mf.enabled then 1 else 0
  let userActive : UInt8 := if ownerRec.dailySpendCapCents?.isSome then 1 else 0
  let userCapU32 : UInt32 := clampControlSpendU32 (ownerRec.dailySpendCapCents?.getD 0)
  if globalActive == 1 || userActive == 1 then
    let capWord := Orb.Kernel.userSpendCapStep
      globalActive (clampControlSpendU32 mf.spentTodayCents) (clampControlSpendU32 mf.dailyCapCents)
      userActive (clampControlSpendU32 userSpent) userCapU32
      1
    if (capWord &&& 1) != 1 then
      let denyReason := ((capWord >>> 1) &&& 0x7).toNat
      let scopeStr := if denyReason == 2 then "user" else "global"
      return some s!"\{\"error\":\{\"type\":\"spend_cap_exceeded\",\"code\":\"daily_spend_cap_exceeded\",\"scope\":{jsonEscape scopeStr},\"message\":\"Daily spend cap reached\"}}"
  return none

/-- How many commits `clientSha` (a lowercase hex prefix of 7+ characters) is behind the head
    of `history`: Core's first-parent history, newest first, one sha per line (`orb-deploy`
    writes it as `ORB_BUILD_HISTORY`). `none` when the build is not in that history. -/
def commitsBehindInHistory (history clientSha : String) : Option Nat :=
  let shas := (history.splitOn "\n").map (·.trimAscii.toString.toLower) |>.filter (!·.isEmpty)
  shas.findIdx? (·.startsWith clientSha)

/-- Mint a mission-scoped `executor` MCP token (`mcp1.*`) recorded in `mcp_sessions_v1`,
    so Antigravity turns running in an isolated private `HOME` (on Core or via `orb-locald`
    Core accounts) call `read_mission_board` and `write_mission_board` with their own `missionId`. -/
private def mintMissionExecutorMcpToken
    (st : CoreAppState) (ownerUserId missionId project : String) (nowSec : UInt64) : IO String := do
  let sid ← nextMcpSessionUuid st
  let exp := nowSec + 86400
  let hardExp := nowSec + 86400 * 7
  let cleanProj := project.trimAscii.toString
  let projScopedFlag := if cleanProj.isEmpty then "0" else "1"
  let insRes ← execParamQuery st.store.projectsDb
    ("INSERT OR REPLACE INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind,client_label,host_hint,project_scope,project_scoped,hard_expires_at) " ++
     "VALUES(?1,?2,?3,CAST(?4 AS INTEGER),0,'mission','antigravity_turn','orb_core',?5,CAST(?6 AS INTEGER),CAST(?7 AS INTEGER));")
    #[sid, ownerUserId, missionId, toString exp, cleanProj, projScopedFlag, toString hardExp]
  if let .error _ := insRes then
    discard <| execParamQuery st.store.projectsDb
      ("INSERT OR REPLACE INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind,client_label,host_hint,project_scope,hard_expires_at) " ++
       "VALUES(?1,?2,?3,CAST(?4 AS INTEGER),0,'mission','antigravity_turn','orb_core',?5,CAST(?6 AS INTEGER));")
      #[sid, ownerUserId, missionId, toString exp, cleanProj, toString hardExp]
  let claims : McpSessionClaims := {
    sessionId     := sid
    missionId     := missionId
    role          := "executor"
    project       := cleanProj
    isExternal    := false
    expiresAt     := exp
    hardExpiresAt := hardExp
  }
  return mintScopedMcpToken st.cfg.jwtSecret claims

/-- `POST /api/control/missions/:id/antigravity-grant` (`{"model", "relay_protocol",
    "client_build"}`): the account for one Antigravity turn of the caller's own mission placed on
    their computer, as a fleet node gets it: the account's login (`login`) and the proxy
    environment that sends every request through its VPN exit (`proxy_env`). The account is the one
    `Orb.LaunchAdmission.antigravityClientRoute` picks among the VPN-routed Antigravity accounts
    the caller may use (`chooseAccountDetailed`, the rule Core's own and node turns follow). Refusals are `409`
    with an `error` code and a plain `message`: no account, every account out of quota, parked
    or signed out, or every usable account's VPN route waiting. See `docs/ANTIGRAVITY.md`. -/
private def issueLocalAntigravityGrant (st : CoreAppState) (caller : CallerPrincipal) (mid : String)
    (req : HttpRequest) (now : UInt64) : IO (Nat × String) := do
  let refuse := fun (status : Nat) (code msg : String) =>
    (status, renderCompact (.obj #[("error", .str code), ("message", .str msg)]))
  unless st.cfg.localAntigravityEnabled && !st.cfg.devMode do
    return (refuse 403 "local_antigravity_disabled"
      "This Orb Core does not lend Antigravity accounts to missions on your computer. Use Local login.")
  if let some (code, body) ← authorizeMissionOp st caller mid true then
    return (code, body)
  let some mission ← getMission? st.store mid | return refuse 404 "mission_not_found" "Mission not found."
  if caller.disabled || mission.ownerUserId != caller.userId then
    return refuse 403 "owner_required" "Only the mission's owner can run it on Core accounts."
  if mission.placementKind != "client" || mission.backend != "antigravity" then
    return refuse 409 "not_local_antigravity_mission" "This mission is not an Antigravity mission on your computer."
  let body := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
  -- An older desktop's relay fails in ways that look like Google's (30 Nov): refuse it plainly.
  if (body.fieldNat? "relay_protocol").getD 0 < OrbBin.HarnessProxy.minAntigravityRelayProtocol then
    return (refuse 409 "local_client_outdated"
      (OrbBin.HarnessProxy.localClientOutdatedMessage ((body.fieldStr? "client_build").getD "")))
  let rawModel := ((body.fieldStr? "model").map (·.trimAscii.toString)).filter (!·.isEmpty) |>.getD mission.modelOverride
  let (cliModel, _) := OrbBin.ClaudeControl.normalizeAntigravityCliModel rawModel none
  let model := ((OrbBin.ClaudeControl.groupAntigravityModels #[(cliModel, cliModel)])[0]?.map Prod.fst).getD cliModel
  if model.isEmpty then return refuse 400 "model_required" "Choose an Antigravity model."
  let isAdmin := caller.role == "admin"
  -- The caller's accounts as a launch decision sees them; a member's are only those they added.
  let .ok launch ← OrbCore.RemoteDispatch.launchAccounts st.store st.cfg.workingDir caller.userId
    | return (refuse 503 "antigravity_vpn_route_store_unavailable"
        "Orb Core could not read its account VPN routes. Try again shortly.")
  let hydrated : Array HydratedProvider :=
    (← loadHydratedProviders st.store st.cfg.workingDir).filter (·.providerType == "antigravity")
  let accounts := launch.map fun a =>
    if a.provider == "antigravity" && !isAdmin && !(hydrated.any fun hp => hp.id == a.id && providerAddedBy hp caller.userId)
    then { a with enabled := false } else a
  let usableWithMinTtl := fun (minTtlSec : Nat) (a : Orb.LaunchAdmission.Account) => do
    match hydrated.find? (·.id == a.id) with
    | some hp =>
      unless ← OrbCore.RemoteDispatch.antigravityAccountUsable st.store st.providerHub? hp now (model := model) do
        return false
      if minTtlSec == 0 then return true
      let some p ← OrbCore.RemoteDispatch.readAdminAntigravitySyncPayload? hp.boundOauthFile
        | return false
      return decide (((p.fieldNat? "expires_at").getD 0) / 1000 ≥ now.toNat + minTtlSec)
    | none => return false
  -- Its exit is allocated the way the relay will (`AccountVpnRoutes.resolve` → `AccountVpnPool`).
  let vpnBlocked := fun (a : Orb.LaunchAdmission.Account) => do
    let some hub := st.providerHub? | return true
    let some resolve := hub.resolveTransport? | return true
    match ← resolve "antigravity" a.id with
    | .ok (some port) => return port == 0
    | _ => return true
  if let some hub := st.providerHub? then
    let eligible := hydrated.filter fun hp => accounts.any fun a => a.id == hp.id && a.enabled && a.vpn
    refreshStaleAntigravityUsage hub st.store st.cfg.workingDir eligible now
  withAntigravityAdmission st.providerHub? do
    -- Prefer an account whose short-lived access token still has >= 40m left before falling back to any usable account.
    let (activeLoad, preferred?) ← snapshotAntigravityLoad st.providerHub? now mid
    let routeRes ← do
      match ← Orb.LaunchAdmission.antigravityClientRoute accounts (usableWithMinTtl 2400) vpnBlocked activeLoad preferred? with
      | .ok r => pure (.ok r)
      | .error _ => Orb.LaunchAdmission.antigravityClientRoute accounts (usableWithMinTtl 0) vpnBlocked activeLoad preferred?
    match routeRes with
    | .error "antigravity_vpn_required" =>
      return (refuse 409 "antigravity_vpn_required"
        ("None of your Antigravity accounts has a VPN route, and missions on your computer use only " ++
         "VPN-routed accounts. Attach a VPN to an account in Inference, or use Local login."))
    | .error "antigravity_accounts_unavailable" =>
      let anyExpiredOnDisk ← accounts.anyM fun a => do
        if !a.vpn then return false
        match hydrated.find? (fun (h : HydratedProvider) => h.id == a.id) with
        | some hp =>
          match ← OrbCore.RemoteDispatch.readAdminAntigravitySyncPayload? hp.boundOauthFile with
          | some p =>
            let expSec := ((p.fieldNat? "expires_at").getD 0) / 1000
            return decide (expSec > 0 && expSec < now.toNat)
          | none => return false
        | none => return false
      if anyExpiredOnDisk then
        return (refuse 503 "antigravity_login_expired"
          ("Antigravity OAuth tokens on Orb Core are expired and not refreshing. " ++
           "Check CLIProxyAPI service/file permissions on Core, or use Local login."))
      -- `accounts` holds every provider's accounts; the refusal is about Antigravity's alone.
      let agAccounts := accounts.filter (·.provider == "antigravity")
      let vpnCount := (agAccounts.filter (·.vpn)).size
      let directCount := (agAccounts.filter (!·.vpn)).size
      let msg :=
        if directCount > 0 then
          s!"All {vpnCount} VPN-routed Antigravity account(s) Orb Core can lend are out of quota, waiting for Google verification, or signed out ({directCount} other account(s) are on Direct mode without a VPN route and cannot be lent to local computers). Attach a VPN to another account in Inference, verify/wait for a quota reset, or use Local login."
        else
          "Every Antigravity account Orb Core can lend is out of quota, waiting for Google verification, or signed out. Try again after a quota resets, or use Local login."
      return (refuse 409 "antigravity_accounts_unavailable" msg)
    | .error "antigravity_vpn_route_waiting" =>
      return (refuse 409 "antigravity_vpn_route_waiting"
        "The VPN route of every usable Antigravity account is unavailable right now. Try again in a minute.")
    | .error _ =>
      return (refuse 409 "no_antigravity_account"
        "Orb Core has no signed-in Antigravity account you can use. Add one in Inference, or use Local login.")
    | .ok route =>
      let chosen := match route with
        | .account id => id
        | _ => ""
      let some hp := hydrated.find? (fun (h : HydratedProvider) => h.id == chosen)
        | return (refuse 409 "no_antigravity_account" "Orb Core has no Antigravity account you can use.")
      -- As for a fleet node: the account's own login (`readAdminAntigravitySyncPayload?`, what a
      -- node's account slot receives) and its VPN exit through Core's account relay over the mesh
      -- (`antigravityVpnProxyEnvPairs`). The exit was allocated by the choice above.
      let some payload ← OrbCore.RemoteDispatch.readAdminAntigravitySyncPayload? hp.boundOauthFile
        | return (refuse 409 "antigravity_login_unavailable"
            "Orb Core could not read this Antigravity account's login. Reconnect it in Inference, or use Local login.")
      -- Only the short-lived access token leaves Core (the CLI accepts a login without a refresh
      -- token, checked with agy 1.5.13 on 2 Dec 2026). `orb-locald` seamlessly renews expired
      -- tokens mid-turn (`[orb:token_expired]`), so only refuse tokens within 2 minutes of expiry
      -- instead of 15 minutes (which created a dead zone before CLIProxyAPI's refresh threshold).
      let expiresAtSec := ((payload.fieldNat? "expires_at").getD 0) / 1000
      if expiresAtSec < now.toNat + 120 then
        return (refuse 503 "antigravity_login_expiring"
          "This Antigravity account's access is being renewed. Try again in a few minutes.")
      let login := JVal.obj #[("access_token", .str ((payload.fieldStr? "access_token").getD "")),
        ("expires_at", .nat (expiresAtSec * 1000))]
      let some proxyUrl := (st.remoteSup?.bind (·.vpnMeshRelayUrl?)).bind (fun build => build "antigravity" hp.id)
        | return (refuse 503 "antigravity_vpn_relay_unconfigured"
            "Orb Core's account VPN relay is not configured, so it cannot lend an Antigravity account to your computer.")
      let host := ((lookupHeaderCI req.headers "host").getD "").trimAscii.toString
      let proxyEnv := OrbCore.RemoteDispatch.antigravityVpnProxyEnvPairs proxyUrl
        (if host.isEmpty then "" else s!"https://{host}")
      let label :=
        if isAdmin || providerAddedBy hp caller.userId then
          (if hp.accountEmail.isEmpty then hp.name else hp.accountEmail)
        else "Shared Antigravity account"
      let mcpTok ← mintMissionExecutorMcpToken st mission.ownerUserId mid mission.project now
      recordAntigravityTurnStart st.providerHub? mid hp.id now 1800
      return (201, renderCompact (.obj #[
        ("mission_id", .str mid), ("account_id", .str hp.id), ("account_label", .str label),
        ("model", .str model), ("login", login),
        ("proxy_env", .obj (proxyEnv.map fun (k, v) => (k, JVal.str v))),
        ("mcp_token", .str mcpTok)]))

/-- `POST /api/control/missions/:id/google-ai-plan-grant` (`{"harness", "model"}`): a Google AI
    Ultra plan sign-in for one OpenCode or Pi turn of the caller's own mission on their computer
    (`orb-locald`), as a fleet node gets it: the sign-in's file (`login_b64`), the lease token that
    writes the refreshed sign-in back and ends the turn (`PUT /api/google-ai-plan/turn-login`), and
    the account's VPN exit (`proxy_env`, Core's relay over the mesh, HTTP `CONNECT`). The account is
    the one `GoogleAiPlanAccounts.choose` picks among the caller's; refusals are `409` with a plain
    `message`. See `docs/harnesses/google-ai-plan.md`. -/
private def issueLocalPlanGrant (st : CoreAppState) (caller : CallerPrincipal) (mid : String)
    (req : HttpRequest) (now : UInt64) : IO (Nat × String) := do
  let refuse := fun (status : Nat) (code msg : String) =>
    (status, renderCompact (.obj #[("error", .str code), ("message", .str msg)]))
  if let some (code, body) ← authorizeMissionOp st caller mid true then
    return (code, body)
  let some mission ← getMission? st.store mid | return refuse 404 "mission_not_found" "Mission not found."
  if caller.disabled || mission.ownerUserId != caller.userId then
    return refuse 403 "owner_required" "Only the mission's owner can run it on Core accounts."
  if mission.placementKind != "client" then
    return refuse 409 "not_local_mission" "This mission does not run on your computer."
  let body := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
  let harness := ((body.fieldStr? "harness").getD "").trimAscii.toString.toLower
  let model := ((body.fieldStr? "model").getD "").trimAscii.toString
  unless OrbBin.GoogleAiPlan.isPlanModel model do
    return refuse 400 "not_plan_model" "Choose a Google AI Ultra plan model."
  if let some why := OrbBin.GoogleAiPlan.refusal? harness model now.toNat then
    return refuse 409 "google_ai_plan_refused" why
  let some sup := st.remoteSup?
    | return refuse 503 "google_ai_plan_unavailable" "Orb Core cannot lend plan sign-ins right now."
  let plans ← OrbCore.GoogleAiPlanAccounts.load st.store.rootDir
  let candidates ← OrbCore.RemoteDispatch.planCandidates st.store st.cfg.workingDir caller.userId
  let account ← match ← OrbCore.GoogleAiPlanAccounts.choose plans candidates harness now.toNat
      (OrbCore.RemoteDispatch.antigravityVpnBlocked st.store sup) with
    | .ok a => pure a
    | .error e => return refuse 409 "google_ai_plan_unavailable" e
  let host := ((lookupHeaderCI req.headers "host").getD "").trimAscii.toString
  let proxyEnv ← match ← OrbCore.RemoteDispatch.resolveAntigravityVpnProxyEnvs st.store sup (some account)
      (if host.isEmpty then "" else s!"https://{host}") (http := true) with
    | .ok e => pure e
    | .error e => return refuse 503 "antigravity_vpn_unavailable" s!"The account's VPN exit is unavailable ({e}). Try again in a minute."
  let (login, token) ← match ← OrbCore.GoogleAiPlanAccounts.lend st.store.rootDir mid account harness
      (OrbBin.PosixExt.nowEpoch.map UInt64.toNat) with
    | .ok r => pure r
    | .error e =>
      let current ← OrbCore.GoogleAiPlanAccounts.load st.store.rootDir
      let observed ← OrbBin.PosixExt.nowEpoch
      let why := if OrbCore.GoogleAiPlanAccounts.usable current account harness observed.toNat then
          "The Google AI Ultra plan sign-in could not be opened. Reconnect it in Inference."
        else OrbCore.GoogleAiPlanAccounts.unavailableReason current #[account] harness observed.toNat
      return refuse 409 e why
  let some file := OrbBin.GoogleAiPlan.loginFile? harness login
    | OrbCore.GoogleAiPlanAccounts.release st.store.rootDir mid token; return refuse 409 "google_ai_plan_login_unreadable" "Reconnect the AI Ultra plan on this account in Inference."
  return (201, renderCompact (.obj #[
    ("mission_id", .str mid), ("account_id", .str account), ("harness", .str harness), ("model", .str model),
    ("login_b64", .str (OrbBin.PosixExt.base64Encode file.toUTF8)), ("lease", .str token),
    ("proxy_env", .obj (proxyEnv.map fun (k, v) => (k, JVal.str v)))]))

/-- `POST /api/control/missions/:id/antigravity-outcome` (`{"account_id", "error"}`): a turn on
    the user's computer failed on its Antigravity account. The CLI talks to Google through the
    account's VPN exit, so Core does not see Google's answer; the computer reports the CLI's
    error and Core parks the account by the rule node turns follow
    (`RemoteDispatch.antigravityFailureParkSecs?`), so the next turn's choice passes it over. -/
private def recordLocalAntigravityOutcome (st : CoreAppState) (caller : CallerPrincipal) (mid : String)
    (req : HttpRequest) (now : UInt64) : IO (Nat × String) := do
  let refuse := fun (status : Nat) (code : String) => (status, renderCompact (.obj #[("error", .str code)]))
  unless st.cfg.localAntigravityEnabled && !st.cfg.devMode do return refuse 403 "local_antigravity_disabled"
  if let some (code, body) ← authorizeMissionOp st caller mid true then return (code, body)
  let some mission ← getMission? st.store mid | return refuse 404 "mission_not_found"
  if caller.disabled || mission.ownerUserId != caller.userId then return refuse 403 "owner_required"
  if mission.placementKind != "client" || mission.backend != "antigravity" then
    return refuse 409 "not_local_antigravity_mission"
  let body := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
  let account := ((body.fieldStr? "account_id").getD "").trimAscii.toString
  let errText := (((body.fieldStr? "error").getD "").take 4000).toString
  let some hp := (← loadHydratedProviders st.store st.cfg.workingDir).find? fun h =>
      h.id == account && h.providerType == "antigravity"
    | return refuse 404 "account_not_found"
  clearAntigravityTurn st.providerHub? mid
  match OrbCore.RemoteDispatch.antigravityFailureParkSecs? errText with
  | none => return (200, "{\"parked\":false}")
  | some secs =>
    let accountWide := OrbBin.ClaudeControl.isAntigravityTosBan errText ||
      OrbBin.ClaudeControl.isAntigravityVerificationError errText
    let reqModel := ((body.fieldStr? "model").map (·.trimAscii.toString)).filter (!·.isEmpty)
      |>.getD mission.modelOverride
    OrbCore.RemoteDispatch.recordAntigravityQuotaExhaustion st.providerHub? (some hp.id) (some hp.boundOauthFile)
      now (now + secs) (model := if accountWide then "" else reqModel)
    if (OrbCore.RemoteDispatch.antigravityVerifyAction? mission.backend errText (some hp.id)).isSome then
      OrbCore.RemoteDispatch.emitMissionEventAndBroadcast st.store st.broadcastHub? mid "error"
        (renderCompact (OrbCore.RemoteDispatch.turnErrorPayload mission.backend errText (some hp.id)))
        (formatEpochIso8601Utc now)
    return (200, renderCompact (.obj #[("parked", .bool true), ("until", JVal.uint64 (now + secs))]))

/-- Only native Cloud Code requests carrying this job's opaque bearer can use
    the subscription. Google owns model execution and policy responses. -/
private def handleNativeAntigravity (st : CoreAppState) (req : HttpRequest) (rawTarget : String)
    (now : UInt64) : IO CoreHttpResponse := do
  let deny := fun (status : Nat) (code : String) =>
    jsonResponse status (renderCompact (.obj #[("error", .str code)]))
  let token := (extractBearerToken? req.headers now).getD ""
  let some grant ← resolveNativeAntigravityToken? st.store token now | return deny 401 "invalid_native_grant"
  let some mission ← getMission? st.store grant.mission | return deny 403 "native_mission_unavailable"
  let some owner ← getUserById? st.store grant.owner | return deny 403 "native_owner_unavailable"
  if owner.disabled || mission.ownerUserId != grant.owner || mission.backend != "antigravity" then
    return deny 403 "native_mission_unavailable"
  let rpcTarget := (rawTarget.drop "/api/native/antigravity/v1internal:".length).toString
  let (rpc, query) := match rpcTarget.splitOn "?" with
    | [name] => (name, "")
    | [name, "alt=sse"] => (name, "?alt=sse")
    | _ => ("", "")
  let generate := rpc == "streamGenerateContent"
  let discovery := ["fetchAdminControls", "fetchAvailableModels", "listExperiments",
    "loadCodeAssist", "retrieveUserQuotaSummary", "fetchUserInfo"].contains rpc
  if req.method != "POST" || !(generate || discovery) || (!generate && !query.isEmpty) then
    return deny 403 "unsupported_native_operation"
  let some hub := st.providerHub? | return deny 503 "native_transport_unavailable"
  let rows ← loadHydratedProviders st.store st.cfg.workingDir
  let prefs ← getUserProviderPrefs st.store grant.owner
  let some hp := rows.find? (·.id == grant.account) | return deny 403 "native_account_unavailable"
  if hp.providerType != "antigravity" || !hp.enabled || hp.oauthToken.isEmpty ||
      (accountRoutingFile rows hp).isEmpty || !isUserProviderEnabled prefs hp.id then
    return deny 403 "native_account_unavailable"
  let shared := owner.role != "admin" && !providerAddedBy hp grant.owner
  let wire := req.bodySlice.toByteArray
  let encoding := ((lookupHeaderCI req.headers "content-encoding").getD "").toLower
  let decoded := if encoding == "gzip" then (OrbNetLeaf.Gzip.gunzipBounded wire 16777216).toOption
    else if encoding.isEmpty || encoding == "identity" then some wire else none
  let some body := decoded | return deny 400 "invalid_native_encoding"
  let .ok payload := OrbBin.Json.parseBytes body | return deny 400 "invalid_native_request"
  if generate then
    let some model := payload.fieldStr? "model" | return deny 400 "missing_native_model"
    let grouped := OrbBin.ClaudeControl.groupAntigravityModels #[(model, model)]
    if grouped[0]?.map Prod.fst != some grant.model then return deny 403 "native_model_mismatch"
    if let some denied ← proxySpendDenial? st owner (currentUtcDay now) then return jsonResponse 429 denied
  let some resolve := hub.resolveTransport? | return deny 503 "native_transport_unavailable"
  let .ok port? ← resolve hp.providerType hp.id | return deny 503 "native_transport_unavailable"
  let mut headers := #[("Authorization", "Bearer " ++ hp.oauthToken), ("Content-Type", "application/json")]
  for key in #["accept", "user-agent", "x-goog-api-client", "x-client-version"] do
    if let some value := lookupHeaderCI req.headers key then headers := headers.push (key, value)
  let upstream ← match hub.nativeAntigravityHttp? with
    | some transport => (·.map (fun r => (r, none))) <$> transport ("/v1internal:" ++ rpc ++ query) headers body port?
    | none =>
      streamingUpstreamRequest true "POST" "daily-cloudcode-pa.googleapis.com" 443
        ("/v1internal:" ++ rpc ++ query) headers body (socksPort? := port?)
  let .ok (response, pump?) := upstream | return deny 502 "native_upstream_unavailable"
  let (ctype, _) := sanitizeUpstreamHeaders response.headers
  -- A small answer, read whole (at most 64 KiB) instead of streamed.
  let readSmall : IO (ByteArray × Bool) := match pump? with
    | some pump => do
      let size ← IO.mkRef 0
      pump fun part => do
        size.modify (· + part.size)
        return (← size.get) ≤ 65536
    | none => pure (response.body, true)
  if shared && (rpc == "fetchUserInfo" || rpc == "fetchAdminControls") then
    -- The CLI requires its eligibility check on every start. Forward its actual
    -- result while exposing only typed eligibility/privacy settings to a member.
    if response.status / 100 != 2 then return deny response.status "native_eligibility_denied"
    let (bytes, complete) ← readSmall
    unless complete do return deny 502 "invalid_native_eligibility"
    let .ok (.obj fields) := OrbBin.Json.parseBytes bytes | return deny 502 "invalid_native_eligibility"
    let upstreamInfo := JVal.obj fields
    if rpc == "fetchAdminControls" then
      -- Policy may embed an enterprise MCP configuration, including server
      -- credentials. Do not send it into a different user's workspace.
      let mcp := upstreamInfo.fieldOrNull "mcpSetting"
      if #["overrideMcpConfigJson", "mcpConfigJson"].any (fun key => !((mcp.fieldStr? key).getD "").isEmpty) ||
          ((upstreamInfo.fieldOrNull "mcpControls").field? "mcpAllowlist").isSome then
        return deny 403 "native_shared_account_policy_private"
      return jsonResponse response.status (renderCompact upstreamInfo)
    let settings := upstreamInfo.fieldOrNull "userSettings"
    let mut allowedSettings := #[]
    for field in #["consumerTermsAccepted", "gcpTermsAccepted", "telemetryEnabled", "userDataCollectionForceDisabled"] do
      if let some flag := settings.fieldBool? field then allowedSettings := allowedSettings.push (field, .bool flag)
    let mut visible := #[("userSettings", JVal.obj allowedSettings)]
    if let some region := upstreamInfo.fieldStr? "regionCode" then
      if region.length == 2 && region.toList.all Char.isUpper then visible := visible.push ("regionCode", .str region)
    return jsonResponse response.status (renderCompact (.obj visible))
  -- Out of quota, or Google wants the account verified: park it here, where Google's answer
  -- passes, so the next turn's choice skips it (`RemoteDispatch.antigravityRelayParkSecs?`).
  -- The answer still reaches the CLI unchanged.
  if response.status == 429 || response.status == 403 || (rpc == "loadCodeAssist" && response.status / 100 == 2) then
    let (bytes, complete) ← readSmall
    if let some secs := OrbCore.RemoteDispatch.antigravityRelayParkSecs? response.status rpc
        ((String.fromUTF8? bytes).getD "") then
      OrbCore.RemoteDispatch.recordAntigravityQuotaExhaustion st.providerHub? (some hp.id)
        (some hp.boundOauthFile) now (now + secs)
        (model := if response.status == 429 then grant.model else "")
    unless complete do return deny 502 "native_upstream_unavailable"
    return { status := response.status, contentType := ctype, body := bytes }
  let record := fun (bytes : ByteArray) => do
    if generate && response.status / 100 == 2 then
      recordProxyUsage st.store now grant.model hp.providerType hp.id "" mission.id
        (if mission.parentMissionId.isEmpty then "mission" else "subagent") (extractProxyUsage bytes)
        (requestedModel := mission.modelOverride) (ownerUserId := mission.ownerUserId)
  if let some pump := pump? then
    return { status := response.status, contentType := ctype, body := ByteArray.empty
             bodyStream? := some fun emit => do
               let (copy, ok) ← pump emit
               record copy
               return ok }
  record response.body
  return { status := response.status, contentType := ctype, body := response.body }

/-- Enrich an upstream `GET /v1/models` JSON payload with configured routing chains
    (e.g. `obliterated`, `builtin/*`) and enabled provider `custom_models` along with
    their resolved `context_limit` and `output_limit` so OpenAI-compatible clients
    such as OpenCode configure real context windows instead of falling back to 200k. -/
def enrichProxyModelsResponse (chains : Array RoutingChain) (providers : Array AIProviderRecord)
    (upstreamBody : ByteArray) : ByteArray :=
  match String.fromUTF8? upstreamBody with
  | none => upstreamBody
  | some raw =>
    match OrbBin.Json.parse raw with
    | .ok obj@(.obj _) =>
      match obj.fieldArr? "data" with
      | none => upstreamBody
      | some items =>
        let enabledProvs := providers.filter (·.enabled)
        let customMeta : Array (String × CustomModelConfig × String) :=
          enabledProvs.foldl (init := #[]) fun acc p =>
            let slug := providerSlugOf p.name
            let owner := if slug.isEmpty then p.providerType else slug
            p.customModels.foldl (init := acc) fun acc2 cm =>
              acc2.push (cm.id, cm, owner)
        let lookupLimits (mid : String) : Option UInt32 × Option UInt32 :=
          match customMeta.find? (fun (id, _, _) => id == mid) with
          | some (_, cm, _) => (cm.contextLimit?, cm.outputLimit?)
          | none => (none, none)
        let attachLimits (it : JVal) (ctx? out? : Option UInt32) : JVal :=
          let it := match ctx?, it.field? "context_limit" with
            | some c, none | some c, some .null =>
              if c > 0 then it.setField "context_limit" (.nat c.toNat) else it
            | _, _ => it
          match out?, it.field? "output_limit" with
          | some o, none | some o, some .null =>
            if o > 0 then it.setField "output_limit" (.nat o.toNat) else it
          | _, _ => it
        let withRouteLimits (item : JVal) (chain : RoutingChain) : JVal :=
          match routeModelLimits? chain with
          | none => item
          | some budget => (item.setField "context_limit" (.nat budget.context)).setField "output_limit" (.nat budget.output)
        Id.run do
          let mut outItems : Array JVal := #[]
          let mut seenIds : Array String := #[]
          for it in items do
            match it.fieldStr? "id" with
            | some mid =>
              seenIds := seenIds.push mid
              if let some chain := chains.find? (·.id == mid) then
                outItems := outItems.push (withRouteLimits it chain)
              else
                let (ctx?, out?) := lookupLimits mid
                outItems := outItems.push (attachLimits it ctx? out?)
            | none =>
              outItems := outItems.push it
          for c in chains do
            if !c.id.isEmpty && !seenIds.contains c.id then
              seenIds := seenIds.push c.id
              let base : JVal := .obj #[
                ("id", .str c.id),
                ("object", .str "model"),
                ("owned_by", .str "orbrouter"),
                ("name", .str (if c.name.isEmpty then c.id else c.name))
              ]
              outItems := outItems.push (withRouteLimits base c)
          for (mid, cm, owner) in customMeta do
            if !mid.isEmpty && !seenIds.contains mid then
              seenIds := seenIds.push mid
              let base : JVal := .obj #[
                ("id", .str mid),
                ("object", .str "model"),
                ("owned_by", .str owner),
                ("name", .str (cm.name?.getD mid))
              ]
              outItems := outItems.push (attachLimits base cm.contextLimit? cm.outputLimit?)
          return (renderCompact (obj.setField "data" (.arr outItems))).toUTF8
    | _ => upstreamBody

/-- Gate `/v1/*` proxy requests against execution-bound mission Cyber selections (`#1497`)
    and per-account cooldowns (`#1612`). -/
private def handleProxyRequest (st : CoreAppState) (req : HttpRequest) (cleanPath : String)
    (reqOrigin? : Option String) (nowEpochSec : UInt64) : IO CoreHttpResponse := do
  let reqStartMs ← IO.monoMsNow
  let currentProxyEpoch : IO UInt64 := do
    pure (nowEpochSec + (((← IO.monoMsNow) - reqStartMs) / 1000).toUInt64)
  let mkJson (code : Nat) (b : String) : CoreHttpResponse := jsonResponse code b #[] reqOrigin?
  let mkJsonHdr (code : Nat) (b : String) (hdrs : Array (String × String)) : CoreHttpResponse :=
    jsonResponse code b hdrs reqOrigin?
  let bodyStr := String.fromUTF8? req.bodySlice.toByteArray |>.getD ""
  let bodyJv := (OrbBin.Json.parse bodyStr).toOption.getD (.obj #[])
  let requestedModel := bareModel ((bodyJv.fieldStr? "model").getD defaultCodexModel)
  let execKey? := lookupHeaderCI req.headers "x-sandboxed-execution-key"
  let mut selection? : Option Selection := none
  let mut boundMid? : Option String := none
  if let some key := execKey? then
    if !key.startsWith "remote-launch:" then
      return mkJson 403 "{\"error\":\"invalid_access_program\",\"detail\":\"This mission execution key is stale\"}"
    let mid := (key.drop 14).toString
    if !isSafeMissionId mid then
      return mkJson 403 "{\"error\":\"invalid_access_program\",\"detail\":\"invalid_mission_id\"}"
    let some _ ← getMission? st.store mid
      | return mkJson 403 "{\"error\":\"invalid_access_program\",\"detail\":\"This mission execution key is stale\"}"
    boundMid? := some mid
    match ← readCommittedSelection st.cfg.workingDir mid with
    | .error e => return mkJson 403 s!"\{\"error\":\"invalid_access_program\",\"detail\":{jsonEscape e}}"
    | .ok sel =>
      if sel.revision != nilRevision then
        match ← readBinding? st.cfg.workingDir mid with
        | none => return mkJson 403 "{\"error\":\"invalid_access_program\",\"detail\":\"This mission execution key is stale\"}"
        | some b =>
          if b.key != key || b.revision != sel.revision then
            return mkJson 403 "{\"error\":\"invalid_access_program\",\"detail\":\"This mission execution key is stale\"}"
          if bareModel b.model != requestedModel then
            return mkJson 400 "{\"error\":\"invalid_access_program\",\"detail\":\"The execution key is bound to another model\"}"
      selection? := some sel
  let headerProgram? := lookupHeaderCI req.headers "x-sandboxed-cyber-program"
  let bodyProgram? := bodyCyberProgram? bodyStr
  let expected? ← match enforceProxySelection selection? requestedModel headerProgram? bodyProgram? with
    | .ok p => pure p
    | .error e => return mkJson 400 s!"\{\"error\":\"unsupported_access_program\",\"detail\":{jsonEscape e}}"
  let mut snapRouteGen? ← match st.healthTracker? with
    | some htr => some <$> currentRouteGeneration htr
    | none => pure none
  let mut proxyOwnerUserId? : Option String := none
  let mut provenMptMid? : Option String := none
  let mut proxyApiKeyInfo? : Option (String × String) := none
  if let some pTok := extractProxyToken? req.headers nowEpochSec then
    if pTok.startsWith "orb-mpt-v1_" then
      if let some (mptMid, mptOwnerUid) ← resolveMissionProxyToken? st.store pTok nowEpochSec then
        if !mptOwnerUid.isEmpty then proxyOwnerUserId? := some mptOwnerUid
        provenMptMid? := some mptMid
        if boundMid?.isNone then boundMid? := some mptMid
      else
        return mkJson 401 "{\"error\":\"unauthorized_proxy\"}"
    else if !st.cfg.proxySecret.isEmpty &&
            ctEqSlice (ByteSlice.ofString pTok) (ByteSlice.ofString st.cfg.proxySecret) then
      pure ()
    else if pTok.startsWith "orb-jwt-v2:" || pTok.startsWith "eyJ" || pTok.startsWith OrbCore.DevOperator.tokenPrefix then
      let synthHdrs := #[("Authorization", s!"Bearer {pTok}")]
      if let some p ← resolveCallerPrincipal? st synthHdrs nowEpochSec then
        if !p.userId.isEmpty then proxyOwnerUserId? := some p.userId
    else
      proxyApiKeyInfo? ← resolveProxyApiKey? st.store.rootDir pTok ""
  else if st.cfg.proxySecret.isEmpty then
    if let some p ← resolveCallerPrincipal? st req.headers nowEpochSec then
      if !p.userId.isEmpty then proxyOwnerUserId? := some p.userId
  let stopMid? : Option String :=
    match provenMptMid?, boundMid? with
    | some mptMid, some bMid => if mptMid == bMid then some mptMid else none
    | some mptMid, none => some mptMid
    | none, _ => none
  -- Verify `boundMid?` for usage/outcome attribution so an authenticated caller cannot spoof
  -- another user's `X-Sandboxed-Execution-Key: remote-launch:<victimMid>` to read victim mission
  -- metadata or pollute victim caller-scoped health/usage views (`HTTP-08`/`HTTP-09`/`PROV07`).
  let attrMid? : Option String ←
    match provenMptMid?, boundMid? with
    | some mptMid, _ => pure (some mptMid)
    | none, none => pure none
    | none, some bMid =>
      match proxyOwnerUserId? with
      | some callerUid =>
        let callerRec? ← getUserById? st.store callerUid
        if callerRec?.any (·.role == "admin") then
          pure (some bMid)
        else
          let mRec? ← getMission? st.store bMid
          if mRec?.any (·.ownerUserId == callerUid) then pure (some bMid) else pure none
      | none =>
        if proxyApiKeyInfo?.isSome then pure none else pure (some bMid)
  let utcDay := currentUtcDay nowEpochSec
  let mut userPrefs : Array (String × Bool) := #[]
  if let some ownerUid := proxyOwnerUserId? then
    let some ownerRec ← getUserById? st.store ownerUid
      | return mkJson 401 "{\"error\":\"unauthorized_proxy_owner\"}"
    if ownerRec.disabled then
      return mkJson 401 "{\"error\":\"account_disabled\"}"
    userPrefs ← getUserProviderPrefs st.store ownerUid
    if let some denied ← proxySpendDenial? st ownerRec utcDay then return mkJson 429 denied
  let rawRequestedModel := (bodyJv.fieldStr? "model").getD defaultCodexModel
  let mut chains ← st.chainsRef.get
  -- A named model is served by its saved chain or by the provider owning that
  -- exact model. It is NEVER rewritten to another model: only a chain the caller
  -- named may fall back across models. The one exception is a custom-provider model
  -- that is the first target of a saved chain: it runs on that chain, the fallback its
  -- operator declared for it (`customModelChain?`). Only a request with no `model`
  -- field keeps the default chain.
  let mut routed? : Option RoutingChain := none
  let mut routeKind := "chain"
  if (bodyJv.fieldStr? "model").isNone then
    routed? := some (selectRoutingChainForBody chains req.bodySlice.toByteArray)
    routeKind := "default"
  else
    match findMatchingRoutingChain? chains rawRequestedModel with
    | some matched => routed? := some matched
    | none =>
      routed? ← directRoutingChain? st chains rawRequestedModel cleanPath
      routeKind := "direct"
      if routed?.isNone then
        -- The in-memory snapshot can predate a chain saved by another path (import,
        -- another process). Look at the store once before refusing a name.
        let fresh ← loadRoutingChainsFromStore st.store st.cfg.workingDir
        if let some matched := findMatchingRoutingChain? fresh rawRequestedModel then
          let nextGen ← publishRoutingChainsUpdate st fresh (forceBump := false)
          if st.healthTracker?.isSome then snapRouteGen? := some nextGen
          chains := fresh
          routed? := some matched
          routeKind := "chain"
  let some rawActiveChain := routed?
    | return mkJson 400 (OrbCore.ProxyModelRouting.unknownModelBody rawRequestedModel)
  if routeKind == "direct" && rawActiveChain.targets.isEmpty then
    return mkJson 503 (OrbCore.ProxyModelRouting.noProviderBody rawRequestedModel)
  let prefsChain := filterChainTargetsForUserPrefs rawActiveChain userPrefs
  if proxyOwnerUserId?.isSome && !rawActiveChain.targets.isEmpty && prefsChain.targets.isEmpty then
    return mkJson 403 "{\"error\":\"no_user_enabled_providers\",\"message\":\"All configured inference providers for this model are disabled in your preferences.\"}"
  -- Subscription cyber access (`docs/specs/subscription-cyber-access.md`): an ordinary request
  -- tries accounts without Daybreak/CVP first; a request that needs it gets only a recorded account.
  let cyberNeed? := requiredAccountAccess? rawRequestedModel expected?
  let cyberRows ← match ← listAccountAccess st.store with
    | .ok rows => pure rows
    | .error _ => return mkJson 503 "{\"error\":\"cyber_access_store_unavailable\"}"
  let activeChain ← match OrbCore.LaunchAdmission.admitRequest prefsChain (accountAccessPairs cyberRows)
      (reservedAccountIds cyberRows) cyberNeed? with
    | .ok chain => pure chain
    | .error code =>
      let message := match cyberNeed? with
        | some need => noCompatibleAccountMessage need (cyberRows.any (·.access == need))
        | none => onlyReservedAccountsMessage
      return mkJson 403 (renderCompact (.obj #[("error", .str code), ("message", .str message)]))
  let proxySecretBearer :=
    !st.cfg.proxySecret.isEmpty &&
    match extractBearerToken? req.headers nowEpochSec with
    | some tok => ctEqSlice (ByteSlice.ofString tok) (ByteSlice.ofString st.cfg.proxySecret)
    | none => false
  let headersAlreadyCommitted :=
    proxySecretBearer &&
    ((lookupHeaderCI req.headers "x-orb-first-byte-committed").map (fun v =>
      let low := v.trimAscii.toString.toLower
      low == "1" || low == "true") |>.getD false)
  let explicitAttemptGen? : Option UInt64 :=
    if proxySecretBearer then
      (lookupHeaderCI req.headers "x-orb-attempt-generation").bind (fun v =>
        (v.trimAscii.toString.toNat?).map Nat.toUInt64)
    else
      none
  let attemptGen? : Option UInt64 := explicitAttemptGen?.orElse (fun _ => snapRouteGen?)
  let pinnedAcctHdr :=
    if proxySecretBearer then
      (lookupHeaderCI req.headers "x-orb-pinned-account").map (·.trimAscii.toString) |>.getD ""
    else
      ""
  let startClearSeq? ← match st.healthTracker?, st.providerHub? with
    | some htr, _ => some <$> currentClearSeq htr
    | none, some hub => some <$> currentLegacyClearSeq hub.legacyClearFence
    | none, none => pure none
  let plan ← planChainState st activeChain nowEpochSec
  if !headersAlreadyCommitted then
    match plan.retryDecision nowEpochSec with
    | .dispatchEligible => pure ()
    | .failFastUnconfigured =>
      stopMissionTurnForUnavailableChain st stopMid? chains cleanPath activeChain.id plan.cooling nowEpochSec
    | .failFast429 retryAfter =>
      stopMissionTurnForUnavailableChain st stopMid? chains cleanPath activeChain.id plan.cooling nowEpochSec
      let chosenCd? := (soonestCooldown? plan.cooling).orElse (fun _ => plan.cooling[0]?)
      let coolTarget? := (chosenCd?.bind fun c => activeChain.targets.find? (fun t => t.accountId == c.accountId)).orElse
        (fun _ => activeChain.targets[0]?)
      let coolProv := (coolTarget?.map (·.provider)).getD ""
      let coolAcct := (chosenCd?.map (·.accountId)).orElse (fun _ => coolTarget?.map (·.accountId)) |>.getD ""
      let coolModel := (coolTarget?.map (·.modelId)).filter (!·.isEmpty) |>.getD rawRequestedModel
      let reply :=
        if plan.allUsageLimited then
          let limit := chosenCd?.getD
            { accountId := "", untilEpoch := nowEpochSec + 60, reason := .usageLimit, label := "" }
          usageLimitReply activeChain.id limit nowEpochSec
        else
          cooldownReply activeChain.id retryAfter
      let coolStatus := match chosenCd?.map (·.reason) with
        | some .usageLimit | some .rateLimit => "rate_limited_or_quota"
        | some .overloaded => "overloaded"
        | _ => "error"
      let scEpoch ← currentProxyEpoch
      let scTotalMs := (← IO.monoMsNow) - reqStartMs
      let scOid? ← match ← execParamQuery st.store.missionsDb
          ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,account_id,model,requested_model,status,http_status,retries,total_ms,mission_id,owner_user_id) " ++
           "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,0,CAST(?9 AS INTEGER),?10,?11) RETURNING id;")
          #[formatEpochIso8601Utc scEpoch, (if routeKind == "chain" then activeChain.id else routeKind),
            coolProv, coolAcct, coolModel, rawRequestedModel, coolStatus, toString reply.status,
            toString scTotalMs, attrMid?.getD "", proxyOwnerUserId?.getD ""] with
        | .ok rows => pure ((rows[1]?.bind (·[0]?)).filter (!·.isEmpty))
        | .error _ => pure none
      if !coolAcct.isEmpty then
        if let (some s, some scOid) := (startClearSeq?, scOid?) then
          let scOidNat := scOid.toNat?.getD 0
          match st.healthTracker?, st.providerHub? with
          | some htr, _ => advanceClearedOutcomeIfFenced htr coolAcct s scOidNat
          | none, some hub => advanceLegacyClearedOutcomeIfFenced hub.legacyClearFence coolAcct s scOidNat
          | none, none => pure ()
      return mkJsonHdr reply.status reply.body reply.headers
  let effectiveChain ←
    if expected?.isSome then
      match plan.eligible[0]?.orElse (fun _ => activeChain.targets[0]?) with
      | none => return mkJson 400 "{\"error\":\"unsupported_access_program\",\"detail\":\"no upstream route\"}"
      | some tgt =>
        if !targetSupportsExplicitCyber tgt requestedModel cleanPath then
          return mkJson 400 "{\"error\":\"unsupported_access_program\"}"
        pure { activeChain with targets := activeChain.targets.filter (fun t => targetSupportsExplicitCyber t requestedModel cleanPath) }
    else
      pure activeChain
  let dispatchChain : RoutingChain :=
    if headersAlreadyCommitted && !pinnedAcctHdr.isEmpty then
      let pinnedFirst := effectiveChain.targets.filter (fun t => t.accountId == pinnedAcctHdr)
      let others := effectiveChain.targets.filter (fun t => t.accountId != pinnedAcctHdr)
      { effectiveChain with targets := pinnedFirst ++ others }
    else
      effectiveChain
  let forwardBody ← match expected? with
    | none => pure req.bodySlice.toByteArray
    | some program =>
      match injectAccessProgram req.bodySlice.toByteArray program with
      | .ok b => pure b
      | .error e => return mkJson 400 s!"\{\"error\":\"unsupported_access_program\",\"detail\":{jsonEscape e}}"
  let skipAccountIds := if headersAlreadyCommitted then #[] else plan.cooling.map (fun c => c.accountId)
  let explicitPinned? : Option String :=
    if headersAlreadyCommitted then some pinnedAcctHdr else none
  let authEvidence ← IO.mkRef (#[] : Array (String × String))
  let bodyTimedOutRef ← IO.mkRef false
  let prevStreaks ← match st.healthTracker? with
    | some htr =>
      dispatchChain.targets.mapM (fun t => do
        let r ← lookupAccountHealthRecord htr t.accountId
        pure (t.accountId, r.transientStreak))
    | none => pure #[]
  let proxyReqStartMs ← IO.monoMsNow
  let attemptRequestId ← newUuidV4
  let attemptChainId := if routeKind == "chain" then dispatchChain.id else routeKind
  let diagMid := attrMid?.getD ""
  let diagGen ← if diagMid.isEmpty then pure 0 else do
    match ← execParamQuery st.store.missionsDb
        "SELECT run_generation FROM missions WHERE id=?1 AND status='active';" #[diagMid] with
    | .ok rows => pure (((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0)
    | .error _ => pure 0
  let note := fun (idx : Nat) (beginning output finished : Bool) (http : Nat) =>
    noteInference st.store diagMid diagGen s!"{attemptRequestId}:{idx}" beginning output finished http
  let attemptRecorder : AttemptRecorder := {
    requestId := attemptRequestId
    beginAttempt := fun idx => note idx true false false 0
    firstOutput := fun idx => note idx false true false 0
    write := fun attempt => do
      note attempt.attemptIndex false attempt.firstOutputMs?.isSome true (attempt.httpStatus?.getD 0)
      recordProxyAttempt st.store attemptChainId diagMid (proxyOwnerUserId?.getD "") attempt
  }
  let out ← forwardProxyChain dispatchChain req.method cleanPath #[] forwardBody
    st.proxyMockTransport? headersAlreadyCommitted st.pacingTracker?
    (skipAccountIds := skipAccountIds)
    (healthTracker? := st.healthTracker?)
    (attemptGeneration? := attemptGen?)
    (nowEpoch? := some nowEpochSec)
    (pinnedAccount? := explicitPinned?)
    (authEvidence? := some authEvidence)
    (streamLimits? := st.proxyStreamLimits?)
    (bodyTimedOutRef? := some bodyTimedOutRef)
    (attemptRecorder? := some attemptRecorder)
    (attemptClearSeq? := startClearSeq?)
    (resolveTransport := fun target => do
      let some owner := target.sidecarCredential? |
        return ← AccountVpnPool.resolve st.vpnPool? st.store st.vpnCoordinatorDir target.accountId
      let .ok pref ← AccountVpnRoutes.read st.store.missionsDb target.accountId | return .error "vpn_route_store_unavailable"
      let some selected := pref | return .ok none
      unless !owner.modelPrefix.isEmpty && target.modelId.startsWith (owner.modelPrefix ++ "/") do
        return .error "vpn_sidecar_binding_unavailable"
      let base ← resolveCliProxyBaseUrl
      unless base == target.baseUrl do return .error "vpn_sidecar_binding_changed"
      let some key ← resolveCliProxyMgmtKey? | return .error "vpn_sidecar_unavailable"
      let some url := st.vpnRelayPort?.bind (fun port =>
        AccountVpnRelay.proxyUrl (effectiveJwtSecret st.cfg) port owner.provider target.accountId)
        | return .error "vpn_sidecar_unavailable"
      if let .error e ← AccountVpnSidecar.confirm base key owner.file url owner.modelPrefix then return .error e
      -- A sidecar can reuse an upstream connection without opening another SOCKS session.
      let some pool := st.vpnPool? | return .error "vpn_coordinator_unavailable"
      if let .error e ← AccountVpnPool.allocate pool st.store.rootDir st.vpnCoordinatorDir st.store.missionsDb
          target.accountId owner.provider selected then return .error e
      return .ok none)
  let sourceAfterStream : IO (Option StreamSource) := do
    match out.streamSourceRef? with
    | some ref => return some (← ref.get)
    | none => return none
  let attemptsAfterStream : IO Nat := do
    match out.streamAttemptsRef? with
    | some ref => ref.get
    | none => pure out.attemptsUsed
  let prevSelectedStreak : UInt32 :=
    (prevStreaks.find? (fun (aid, _) => aid == out.selectedAccount)).map Prod.snd |>.getD 0
  let rawOutBodyStr := (String.fromUTF8? out.body).getD ""
  let loginMessage? ← if out.status ≥ 400 then
      sidecarLoginFailureMessage st.store st.cfg.workingDir #[out.selectedAccount]
    else pure none
  let loginFields := match OrbBin.Json.parseBytes out.body with
    | .ok (.obj fields) => fields.filter (fun (k, _) => k != "message" && k != "login_status")
    | _ => #[("error", .str "provider_login_unavailable")]
  let loginErrorBody := (renderCompact (.obj (loginFields ++ #[
    ("login_status", .str "needs_reauth"),
    ("message", .str (loginMessage?.getD "Sign in again: the provider rejected this login. Open Providers to reconnect."))]))).toUTF8
  let out := if out.status ≥ 400 && !out.firstByteCommitted &&
      (loginMessage?.isSome || !(← authEvidence.get).isEmpty) then
    { out with body := loginErrorBody, contentType := "application/json" }
    else out
  -- Provider status follows what real requests saw: a refused login is recorded per
  -- upstream account (unless fenced by a concurrent clear/reconnect), and an account that
  -- actually completed a 2xx request is cleared.
  let postAttemptEpoch ← currentProxyEpoch
  for (accountKey, code) in (← authEvidence.get) do
    let fenced ← match st.healthTracker?, st.providerHub?, startClearSeq? with
      | some htr, _, some s => accountClearedSince htr accountKey s .auth
      | none, some hub, some s => legacyAccountClearedSince hub.legacyClearFence accountKey s .auth
      | _, _, _ => pure false
    if !fenced then
      discard <| execParamQuery st.store.missionsDb
        ("INSERT INTO provider_auth_health(account_key,code,observed_at) VALUES(?1,?2,?3) " ++
         "ON CONFLICT(account_key) DO UPDATE SET code=excluded.code,observed_at=excluded.observed_at;")
        #[accountKey, code, formatEpochIso8601Utc postAttemptEpoch]
  if out.stream?.isNone && out.status ≥ 200 && out.status < 300 && !out.selectedAccount.isEmpty then
    clearRequestAuthEvidenceForAccount st.providerHub? st.store st.cfg.workingDir out.selectedAccount
  match st.healthTracker? with
  | some htr =>
    syncCooldownsFromHealthTracker htr st.proxyCooldownsRef postAttemptEpoch
  | none =>
    let legacyCd? := cooldownForOutcome out postAttemptEpoch
    let legacyFailCode := providerFailureReasonCode out.status rawOutBodyStr
    let legacyFenceScope : ClearFenceScope :=
      if legacyFailCode == 6 then .ban
      else if legacyFailCode == 5 || (legacyCd?.map (·.reason) == some .authFailure) then .auth
      else .cooldown
    applyLegacyCooldownIfNotFenced
      (st.providerHub?.map (·.legacyClearFence))
      st.proxyCooldownsRef out.selectedAccount startClearSeq? legacyFenceScope
      postAttemptEpoch legacyCd?
  if let some mid := stopMid? then
    if out.status ≥ 400 && !out.firstByteCommitted && out.stream?.isNone then
      if ← isMissionOwnedChain st mid chains cleanPath activeChain.id then
        let postPlan ← planChainState st activeChain postAttemptEpoch
        let stopReason? :=
          (if postPlan.eligible.isEmpty then
            chainCooldownStopReason? activeChain.id postPlan.cooling postAttemptEpoch (allowUnconfigured := false)
          else none).orElse fun _ =>
            let rawWait := (announcedRetryAfterSecs? out.headers rawOutBodyStr).getD 0
            let waitSecs := if rawWait == 0 then 0 else Orb.HarnessCloudSpec.clampRetryAfterSecs rawWait
            if waitSecs > 60 then
              let returnIso := formatEpochIso8601Utc (postAttemptEpoch + waitSecs)
              let exhaustedModelCooldown := lookupHeader? out.headers "x-orb-retry-reason" == some "model_cooldown"
              if (out.status == 503 || out.status == 429) &&
                  (exhaustedModelCooldown || modelCooldownHint rawOutBodyStr || quotaHint rawOutBodyStr) then
                some ("remote_quota",
                  s!"Model '{activeChain.id}' is cooling down; soonest retry at {returnIso} (in {waitSecs}s). Stopping turn.")
              else if isAuthRejection out.status (upstreamErrorCode rawOutBodyStr) rawOutBodyStr then
                some ("provider_unavailable",
                  s!"Provider is unavailable in chain '{activeChain.id}'; soonest retry at {returnIso} (in {waitSecs}s). Stopping turn.")
              else none
            else none
        if let some (termReason, rawErrMsg) := stopReason? then
          interruptMissionTurn st mid termReason rawErrMsg postAttemptEpoch
  -- Usage, spend and access-program receipts read the reply body, so for a relayed
  -- stream they run once the stream has ended.
  let accountBody : ByteArray → IO Unit := fun body => do
    if out.status ≥ 200 && out.status < 300 then
      let source? ← sourceAfterStream
      let selectedAccount := (source?.map (·.target.accountId)).getD out.selectedAccount
      if let some ownerUid := proxyOwnerUserId? then
        let estCents := estimateProxyUsageCostCents ((source?.map (·.headers)).getD out.headers) body
        if estCents > 0 then
          discard <| addUserSpendCents st.store ownerUid utcDay estCents 0 s!"{nowEpochSec}"
      let usedTarget? := (source?.map (·.target)).orElse fun _ =>
        dispatchChain.targets.find? (fun t => t.accountId == selectedAccount)
      let usedMissionId := attrMid?.getD ""
      let callerKind ←
        if usedMissionId.isEmpty then pure "api"
        else do
          let parent := ((← getMission? st.store usedMissionId).map (·.parentMissionId)).getD ""
          pure (if parent.isEmpty then "mission" else "subagent")
      let recordedApiKeyId := (proxyApiKeyInfo?.map Prod.fst).getD ""
      let recordedApiKeyName :=
        (proxyApiKeyInfo?.map Prod.snd).orElse (fun _ => if attrMid?.isSome then execKey? else none) |>.getD ""
      recordProxyUsage st.store nowEpochSec
        ((usedTarget?.map (·.modelId)).getD requestedModel) ((usedTarget?.map (·.provider)).getD "")
        selectedAccount recordedApiKeyName usedMissionId callerKind (extractProxyUsage body)
        (requestedModel := rawRequestedModel) (ownerUserId := proxyOwnerUserId?.getD "")
        (apiKeyId := recordedApiKeyId)
    if let (some program, some mid, some sel) := (expected?, boundMid?, selection?) then
      let text := String.fromUTF8? body |>.getD ""
      for line in text.splitOn "\n" do
        let t := line.trimAscii.toString
        if t.startsWith "data:" then
          let data := (t.drop 5).toString.trimAscii.toString
          if let some (confirmed, model) := observeSseData? data program then
            discard <| writeReceipt st.cfg.workingDir mid {
              revision := sel.revision, requestedModel := requestedModel, program := confirmed, model := model
            }
  let servedTarget? := (dispatchChain.targets.find? (fun t => t.accountId == out.selectedAccount)).orElse
    (fun _ => dispatchChain.targets[0]?)
  let effectiveModel := (servedTarget?.map (·.modelId)).filter (!·.isEmpty) |>.getD rawRequestedModel
  let rawOutBodyForStatus := String.fromUTF8? out.body |>.getD ""
  let initOutcomeStatus :=
    if out.status ≥ 200 && out.status < 300 then "ok"
    else if out.exhaustionClass == "upstream_idle_timeout" then "upstream_idle_timeout"
    else if out.exhaustionClass == "model_cooldown" ||
            (out.status == 503 && (modelCooldownHint rawOutBodyForStatus || lookupHeader? out.headers "x-orb-retry-reason" == some "model_cooldown")) then
      "model_cooldown"
    else if out.exhaustionClass == "rate_limited_or_quota" || out.status == 429 ||
            (out.status == 503 && quotaHint rawOutBodyForStatus) then
      "rate_limited_or_quota"
    else if out.status == 503 && cooldownReasonFor out.status rawOutBodyForStatus == some .overloaded then
      "overloaded"
    else "error"
  let observedHeadMs := (← IO.monoMsNow) - proxyReqStartMs
  let attribution := #[
    ("X-Orb-Requested-Model", rawRequestedModel),
    ("X-Orb-Effective-Model", effectiveModel),
    ("X-Orb-Route", if routeKind == "chain" then s!"chain:{dispatchChain.id}" else routeKind),
    ("X-Orb-Selected-Account", out.selectedAccount),
    ("X-Orb-Attempts-Used", s!"{out.attemptsUsed}"),
    ("X-Orb-Verdict-Code", s!"{out.verdictCode}"),
    ("X-Orb-First-Byte-Committed", if out.firstByteCommitted then "true" else "false")
  ]
  -- Only Core states which account served the request: an upstream copy of these names is dropped.
  let diagHdrs := out.headers.filter (fun h =>
    !attribution.any (·.1.toLower == h.1.trimAscii.toString.toLower)) ++ attribution
  -- Snapshot immutable route/caller fields before entering streaming `try ... finally` (`[lean-finally-let-mut]`).
  let finalRouteChainId := if routeKind == "chain" then dispatchChain.id else routeKind
  let finalAttrMid := attrMid?.getD ""
  let finalProxyOwnerUid := proxyOwnerUserId?.getD ""
  match out.stream? with
  | some pump =>
    let wantsStreamReq := requestWantsStream cleanPath forwardBody
    return { status := out.status, contentType := out.contentType, corsOrigin? := reqOrigin?, extraHdrs := diagHdrs,
             body := ByteArray.empty, bodyStream? := some fun emit => do
               let streamCopyRef ← IO.mkRef ByteArray.empty
               let streamOkRef ← IO.mkRef false
               let firstChunkMsRef ← IO.mkRef (none : Option Nat)
               let timedEmit : ByteArray → IO Bool := fun chunk => do
                 if !chunk.isEmpty && (← firstChunkMsRef.get).isNone then
                   firstChunkMsRef.set (some ((← IO.monoMsNow) - proxyReqStartMs))
                 emit chunk
               try
                 let (copy, ok) ← pump timedEmit
                 streamCopyRef.set copy
                 streamOkRef.set ok
                 accountBody copy
                 return ok
               finally
                 let copy ← streamCopyRef.get
                 let ok ← streamOkRef.get
                 let timedOut ← bodyTimedOutRef.get
                 let source? ← sourceAfterStream
                 let finalAccount := (source?.map (·.target.accountId)).getD out.selectedAccount
                 let finalRequestId := (source?.map (fun src => upstreamRequestId src.headers)).getD out.upstreamRequestId
                 let finalAttempts ← attemptsAfterStream
                 let finalTarget? := (source?.map (·.target)).orElse fun _ =>
                   dispatchChain.targets.find? (fun t => t.accountId == finalAccount)
                 let finalProvider := (finalTarget?.map (·.provider)).getD ((servedTarget?.map (·.provider)).getD "")
                 let finalModel := (finalTarget?.map (·.modelId)).filter (!·.isEmpty) |>.getD effectiveModel
                 let finalStreamMs := (← IO.monoMsNow) - proxyReqStartMs
                 let streamStatus :=
                   if !(out.status ≥ 200 && out.status < 300) then initOutcomeStatus
                   else classifyProxyStreamOutcome out.contentType wantsStreamReq copy ok timedOut
                 -- Only record `ttft_ms` when a real chunk arrived (`firstChunkMsRef`); 0-chunk failed
                 -- streams record `NULL` instead of pre-stream header latency (`HTTP-09`/`HTTP-10`).
                 let firstChunkParam := match (← firstChunkMsRef.get) with
                   | some ms => toString ms
                   | none => ""
                 let streamEndEpoch ← currentProxyEpoch
                 let streamOid? ← match ← execParamQuery st.store.missionsDb
                     ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,account_id,model,requested_model,status,http_status,retries,ttft_ms,total_ms,stream,mission_id,owner_user_id,upstream_request_id) " ++
                      "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,CAST(NULLIF(?10,'') AS INTEGER),CAST(?11 AS INTEGER),1,?12,?13,?14) RETURNING id;")
                     #[formatEpochIso8601Utc streamEndEpoch, finalRouteChainId,
                       finalProvider, finalAccount, finalModel, rawRequestedModel,
                       streamStatus, toString out.status,
                       toString (finalAttempts - 1), firstChunkParam, toString finalStreamMs,
                       finalAttrMid, finalProxyOwnerUid, finalRequestId] with
                   | .ok rows => pure ((rows[1]?.bind (·[0]?)).filter (!·.isEmpty))
                   | .error _ => pure none
                 if streamStatus == "ok" then
                   if out.status ≥ 200 && out.status < 300 && !finalAccount.isEmpty then
                     clearRequestAuthEvidenceForAccount st.providerHub? st.store st.cfg.workingDir finalAccount
                 else
                   if !finalAccount.isEmpty then
                     if let (some s, some oid) := (startClearSeq?, streamOid?) then
                       let oidNat := oid.toNat?.getD 0
                       match st.healthTracker?, st.providerHub? with
                       | some htr, _ => advanceClearedOutcomeIfFenced htr finalAccount s oidNat
                       | none, some hub => advanceLegacyClearedOutcomeIfFenced hub.legacyClearFence finalAccount s oidNat
                       | none, none => pure ()
                     if let some htr := st.healthTracker? then
                       let finalPrevStreak :=
                         (prevStreaks.find? (fun (aid, _) => aid == finalAccount)).map Prod.snd |>.getD prevSelectedStreak
                       discard <| recordStreamCutHealth htr finalAccount finalPrevStreak streamEndEpoch startClearSeq?
                       syncCooldownsFromHealthTracker htr st.proxyCooldownsRef streamEndEpoch }
  | none =>
    let initTtftParam := if out.status ≥ 200 && out.status < 300 then toString observedHeadMs else ""
    let outcomeId? ← match ← execParamQuery st.store.missionsDb
        ("INSERT INTO proxy_outcomes(timestamp,chain_id,provider,account_id,model,requested_model,status,http_status,retries,ttft_ms,total_ms,stream,mission_id,owner_user_id,upstream_request_id) " ++
         "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,CAST(NULLIF(?10,'') AS INTEGER),CAST(?11 AS INTEGER),0,?12,?13,?14) RETURNING id;")
        #[formatEpochIso8601Utc postAttemptEpoch, finalRouteChainId,
          (servedTarget?.map (·.provider)).getD "", out.selectedAccount, effectiveModel, rawRequestedModel,
          initOutcomeStatus, toString out.status,
          toString (out.attemptsUsed - 1), initTtftParam, toString observedHeadMs,
          finalAttrMid, finalProxyOwnerUid, out.upstreamRequestId] with
      | .ok rows => pure ((rows[1]?.bind (·[0]?)).filter (!·.isEmpty))
      | .error _ => pure none
    if initOutcomeStatus != "ok" && !out.selectedAccount.isEmpty then
      if let (some s, some oid) := (startClearSeq?, outcomeId?) then
        let oidNat := oid.toNat?.getD 0
        match st.healthTracker?, st.providerHub? with
        | some htr, _ => advanceClearedOutcomeIfFenced htr out.selectedAccount s oidNat
        | none, some hub => advanceLegacyClearedOutcomeIfFenced hub.legacyClearFence out.selectedAccount s oidNat
        | none, none => pure ()
    accountBody out.body
    let (finalBody, finalHdrs) ←
      if req.method == "GET" && cleanPath == "/v1/models" && out.status ≥ 200 && out.status < 300 then do
        let providers ← listAIProviders st.store
        let enriched := enrichProxyModelsResponse chains providers out.body
        let hdrs := diagHdrs.filter (fun h => h.1.trimAscii.toString.toLower != "content-length")
        pure (enriched, hdrs)
      else
        pure (out.body, diagHdrs)
    return { status := out.status, contentType := out.contentType, corsOrigin? := reqOrigin?, extraHdrs := finalHdrs, body := finalBody }

/-- Seconds the local supervisor leaves a run whose process has exited to its own reader. A
    one-shot harness that answers and exits normally is gone before its reader has read the
    spool or reaped it and finished the turn; claiming the run in that gap turned a healthy turn
    into `local_harness_exited` (2 Dec 2026, Pi canary on dev: reply at 07:03:24, claimed at
    07:03:25). A reader that is truly gone (a Core restart) leaves the run unfinished past this. -/
def localHarnessExitGraceSecs : UInt64 := 15

/-- The supervisor's verdict on one unfinished local run: `local_harness_exited` for a process
    that is gone and has made no progress for `exitGraceSecs`, `local_harness_stuck` for a live
    process silent for `stuckSecs`, else `none` (leave it alone). -/
def localHarnessVerdict? (procDead : Bool) (nowSec lastProg stuckSecs : UInt64)
    (exitGraceSecs : UInt64 := localHarnessExitGraceSecs) : Option String :=
  if procDead then
    if nowSec ≥ lastProg + exitGraceSecs then some "local_harness_exited" else none
  else if lastProg > 0 && nowSec ≥ lastProg + stuckSecs then some "local_harness_stuck"
  else none

/-- Shutdown owns the interrupted generation regardless of status. The
    scope reaper also checks its observed status, or continued absence.
    Revoke before waiting for a child or systemd. A later launch can then
    mint tokens without a delayed callback revoking them. -/
private def retireRunTokens (store : CoreStore) (mid : String)
    (gen? : Option UInt64) (status : String := "") : IO Bool := do
  let result ← OrbCore.RemoteDispatch.retryAnswerWrite <| withImmediateTx store.missionsDb do
    let query := execParamQueryUnlocked store.missionsDb
    let .ok rows ← query
        ("SELECT 1 WHERE (?2='' AND NOT EXISTS (SELECT 1 FROM missions WHERE id=?1)) " ++
         "OR (?2<>'' AND EXISTS (SELECT 1 FROM missions WHERE id=?1 AND run_generation=CAST(?2 AS INTEGER) " ++
         "AND (?3='' OR status=?3)));")
        #[mid, (gen?.map toString).getD "", status] | return .error "cleanup_owner_read_failed"
    if rows.size != 2 then return .ok false
    let .ok _ ← query
        "UPDATE mission_proxy_tokens SET revoked=1 WHERE mission_id=?1 AND revoked=0;" #[mid]
      | return .error "cleanup_revocation_failed"
    return .ok true
  match result with
  | .ok current => return current
  | .error e =>
    IO.eprintln s!"[orb-core] run cleanup failed after retries: {e}"
    return false

private def stopObservedRun (store : CoreStore) (mgr : OrbBin.ClaudeControl.WarmHarnessManager)
    (mid : String) (gen : UInt64) (status : String) : IO Unit := do
  -- Always reap the exact child, even if the DB is unavailable.
  discard <| retireRunTokens store mid (some gen) status
  OrbBin.ClaudeControl.stopHarnessRunThrough mgr mid (some gen.toNat)

/-- Observe local harness processes (both one-shot `activeGroupsRef` and warm Claude
    `warmProcsRef`) independently of the HTTP accept loop (`RUN-02`).
    Detects vanished PIDs, unreaped zombies (`observeProcStat`), and live-but-silent
    processes exceeding `MISSION_STUCK_SECONDS` (default 900s, min 30s), while leaving
    explicitly paused/awaiting/terminal missions untouched. Live foreground tools get
    the remote hung-run budget when longer. Interactive questions wait for an answer. -/
def tickLocalHarnessSupervisor (st : CoreAppState) (nowIso : String)
    (nowEpochOverride? : Option UInt64 := none)
    (stuckSecondsOverride? : Option UInt64 := none) : IO Nat := do
  let some mgr := st.warmMgr?
    | return 0
  let nowSec ← match nowEpochOverride? with | some t => pure t | none => coreEpochSec
  let stuckSecs : UInt64 ← match stuckSecondsOverride? with
    | some s => pure (max 30 s)
    | none =>
      let envVal := ((← IO.getEnv "MISSION_STUCK_SECONDS").bind String.toNat?).getD 900
      pure (max 30 envVal).toUInt64
  let toolSecs := max stuckSecs (← OrbCore.RemoteDispatch.hungRunSecs)
  let runs ← mgr.runsRef.get
  let activeGroups ← mgr.activeGroupsRef.get
  let warmProcs ← mgr.warmProcsRef.get
  let mut observed : Nat := 0
  for (mid, runRef) in runs do
    let run ← runRef.get
    if run.done || run.stopping then continue
    let pid? : Option Int64 :=
      ((activeGroups.find? (fun p => p.1 == mid)).map fun p => p.2.pid)
        |>.orElse (fun _ => (warmProcs.find? (fun p => p.1 == mid)).map fun p => p.2.pid)
    let some pid := pid?
      | continue
    let procObs ← OrbCore.HarnessSessionRegistry.observeProcStat (if pid < 0 then 0 else pid.toInt.toNat.toUInt32)
    let procDead := procObs.procMissing != 0 || procObs.isZombieOrDeadState != 0
    if !procDead && !(← OrbBin.ClaudeControl.pendingControlRequestsFor mgr mid).isEmpty then continue
    -- An answer can arrive during the process probe. Re-read its progress stamp.
    let current ← runRef.get
    if current.done || current.stopping || current.generation != run.generation then continue
    let limit := if current.toolInFlight then toolSecs else stuckSecs
    let some reason := localHarnessVerdict? procDead nowSec current.lastProgressEpoch limit
      | continue
    let claim ← execParamQuery st.store.missionsDb
        ("UPDATE missions SET status='interrupted', terminal_reason=?4, " ++
         "state_revision=state_revision+1, updated_at=?2 " ++
         "WHERE id=?1 AND status='active' AND run_generation=CAST(?3 AS INTEGER) RETURNING id;")
        #[mid, nowIso, s!"{run.generation}", reason]
    let .ok claimRows := claim | continue
    if claimRows.size <= 1 then continue
    runRef.modify fun r => { r with done := true, error? := some reason }
    -- Stop/reap the stuck or zombie process group, revoke its proxy token, and clear its manager entry.
    stopObservedRun st.store mgr mid run.generation "interrupted"
    discard <| execParamQuery st.store.missionsDb
      ("UPDATE mission_runs SET execution_state='terminal', terminal_reason=?4, updated_at=?2 " ++
       "WHERE mission_id=?1 AND generation=CAST(?3 AS INTEGER) AND execution_state NOT IN ('terminal','completed','failed','aborted');")
      #[mid, nowIso, s!"{run.generation}", reason]
    let payload := renderCompact (.obj #[
      ("status", .str "interrupted"),
      ("reason", .str reason),
      ("reattached", .bool false)
    ])
    discard <| appendMissionEvent st.store mid "recovery_receipt" payload nowIso
    let stPl := renderCompact (.obj #[("status", .str "interrupted"), ("reason", .str reason)])
    discard <| appendMissionEvent st.store mid "mission_status_changed" stPl nowIso
    if !(← isBroadcastHubBridged st.broadcastHub?) then
      publishControlEvent st.broadcastHub? "mission_status_changed" stPl (some mid)
    observed := observed + 1
  return observed

/-- Same-boot watcher for missions parked in `status='waiting_background'` (`RUN-02`).
    When a same-boot mission's background durable job reaches a terminal state (or exceeds
    `SANDBOXED_BG_AUTORESUME_TIMEOUT_SECS`, default 1800s), settles it back to `awaiting_user`
    and emits a visible `background_task_completed` event so armed continuations or follow-ups
    resume promptly without touching paused/terminal missions. -/
def tickBackgroundShellWatcher (st : CoreAppState) (nowSec : UInt64)
    (timeoutOverride? : Option UInt64 := none) : IO Nat := do
  let nowIso := formatEpochIso8601Utc nowSec
  let maxWaitSecs : UInt64 ← match timeoutOverride? with
    | some t => pure (max 10 t)
    | none =>
      let v := ((← IO.getEnv "SANDBOXED_BG_AUTORESUME_TIMEOUT_SECS").bind String.toNat?).getD 1800
      pure (max 10 v).toUInt64
  let .ok rows ← execParamQuery st.store.missionsDb
      ("SELECT id, COALESCE(updated_at,''), COALESCE(placement_job_id,'') FROM missions " ++
       "WHERE status='waiting_background' AND COALESCE(node_boot_epoch,0)=CAST(?1 AS INTEGER) " ++
       "ORDER BY updated_at ASC LIMIT 64;")
      #[s!"{st.store.bootEpoch}"] | return 0
  let mut woken : Nat := 0
  for i in [1:rows.size] do
    let mid := (cell rows[i]! 0).trimAscii.toString
    let updatedAt := (cell rows[i]! 1).trimAscii.toString
    let jobId := (cell rows[i]! 2).trimAscii.toString
    if mid.isEmpty then continue
    let mut reason? : Option String := none
    if !jobId.isEmpty then
      if let .ok jRows ← execParamQuery st.store.missionsDb
          "SELECT state FROM remote_node_jobs WHERE job_id=?1 AND state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') LIMIT 1;"
          #[jobId] then
        if jRows.size > 1 then reason? := some s!"background_job_{cell jRows[1]! 0}"
      if reason?.isNone then
        if let .ok pRows ← execParamQuery st.store.projectsDb
            "SELECT state FROM remote_jobs WHERE job_id=?1 AND state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') LIMIT 1;"
            #[jobId] then
          if pRows.size > 1 then reason? := some s!"background_job_{cell pRows[1]! 0}"
    if reason?.isNone then
      if let some updEp := parseIso8601EpochU64? updatedAt then
        if nowSec ≥ updEp + maxWaitSecs then
          reason? := some "background_wait_timeout"
    if let some reason := reason? then
      let .ok changed ← execParamQuery st.store.missionsDb
          ("UPDATE missions SET status='awaiting_user', terminal_reason=?2, state_revision=state_revision+1, updated_at=?3 " ++
           "WHERE id=?1 AND status='waiting_background' RETURNING id, COALESCE(run_generation,1), COALESCE(placement_kind,'');")
          #[mid, reason, nowIso] | continue
      if changed.size > 1 then
        let mGen := ((cell changed[1]! 1).toNat?.getD 1).toUInt64
        let mPlacement := (cell changed[1]! 2).trimAscii.toString.toLower
        let pl := renderCompact (.obj #[("status", .str "awaiting_user"), ("reason", .str reason), ("job_id", .str jobId)])
        discard <| appendMissionEvent st.store mid "background_task_completed" pl nowIso
        discard <| appendMissionEvent st.store mid "mission_status_changed" pl nowIso
        if !(← isBroadcastHubBridged st.broadcastHub?) then
          publishControlEvent st.broadcastHub? "mission_status_changed" pl (some mid)
        -- If no separate armed continuation already covers this mission and it is server-hosted,
        -- arm an immediate due continuation so `tickContinuationScheduler` auto-resumes the turn (`RUN-02`).
        if mPlacement != "client" then
          let hasArmed : Bool ← match ← execParamQuery st.store.missionsDb
              "SELECT 1 FROM mission_continuations WHERE mission_id=?1 AND phase IN (1,2) LIMIT 1;" #[mid] with
            | .ok cr => pure (decide (cr.size > 1))
            | .error _ => pure true
          if !hasArmed then
            let cid ← newUuidV4
            let reqId := s!"bg-resume:{if jobId.isEmpty then nowIso else jobId}"
            let prompt := s!"Background task ({reason}) completed. Inspect the result and continue."
            discard <| execParamQuery st.store.missionsDb
              ("INSERT OR IGNORE INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
               "VALUES(?1,?2,CAST(?3 AS INTEGER),1,CAST(?4 AS INTEGER),'time','background_task_completed',?5,?6,?7,'bg-watcher','','',1,?8,?8);")
              #[cid, mid, s!"{mGen}", s!"{nowSec}", prompt, reqId, jobId, nowIso]
        woken := woken + 1
  return woken

/-- Convert systemd `ActiveEnterTimestampMonotonic` (microseconds) + `/proc/uptime` seconds
    into a UTC epoch start timestamp (`RUN-03`). Returns `0` when unavailable. -/
def parseActiveEnterMonoToEpoch (monoUsecStr : String) (uptimeSecs : UInt64) (nowSec : UInt64) : UInt64 :=
  match monoUsecStr.trimAscii.toString.toNat? with
  | none => 0
  | some usec =>
    let enterMonoSec := (usec / 1000000).toUInt64
    if enterMonoSec == 0 then 0
    else if uptimeSecs ≥ enterMonoSec then
      let age := uptimeSecs - enterMonoSec
      if nowSec ≥ age then nowSec - age else 1
    else nowSec

/-- Best-effort stop of Core-owned `orb-mission-<mid>.scope` / `sandboxed-mission-<mid>.scope` units. -/
private def stopCoreMissionScopes (store : CoreStore) (mid : String) (gen : UInt64) (status : String) : IO Unit := do
  let clean := mid.trimAscii.toString
  if clean.isEmpty then return ()
  if !(← (System.FilePath.mk "/usr/bin/systemctl").pathExists) then return ()
  for unit in #[s!"orb-mission-{clean}.scope", s!"sandboxed-mission-{clean}.scope"] do
    let some mr ← getMission? store mid | return
    unless mr.runGeneration == gen && mr.status == status do return
    discard <| (try IO.Process.output { cmd := "/usr/bin/systemctl", args := #["stop", "--no-block", unit] }
      catch _ => pure { exitCode := 1, stdout := "", stderr := "" })

/-- Metadata for one observed Core systemd `.scope` unit (`RUN-03`). -/
structure CoreScopeEntry where
  unitName    : String
  missionId   : String
  startedSec  : UInt64 := 0
  isNodeScope : Bool := false
  deriving Repr, BEq

/-- Parse `orb-mission-<mid>.scope` / `sandboxed-mission-<mid>.scope` unit names while
    explicitly excluding `orb-node-*` scopes owned by `OrbNode`. -/
def parseCoreScopeUnit? (unitName : String) : Option (String × Bool) :=
  let u := unitName.trimAscii.toString
  if !u.endsWith ".scope" then none
  else if u.startsWith "orb-node-" || u.startsWith "sandboxed-node-" then
    some ("", true)
  else if u.startsWith "orb-mission-" then
    let inner := ((u.drop 12).dropEnd 6).toString
    if inner.isEmpty then none else some (inner, false)
  else if u.startsWith "sandboxed-mission-" then
    let inner := ((u.drop 18).dropEnd 6).toString
    if inner.isEmpty then none else some (inner, false)
  else none

/-- Periodic Core scope and local-process teardown backstop (`RUN-03`):
    1. Reaps orphaned SQLite `mission_runs` for terminal/archived missions.
    2. Stops any lingering `warmMgr` local process group whose mission reached a terminal/archived state.
    3. Enumerates Core-owned systemd `.scope` units (never touching `orb-node-*` scopes or
       scopes belonging to active/running/waiting_background missions) and tears down verified
       orphaned or zombie-aged (`SCOPE_ZOMBIE_MAX_AGE_HOURS`, default 12h) scopes. -/
def reapOrphanedCoreScopes
    (st : CoreAppState)
    (nowSec : UInt64)
    (listScopes? : Option (IO (Array CoreScopeEntry)) := none)
    (stopScope? : Option (String → IO Bool) := none) : IO Nat := do
  let nowIso := formatEpochIso8601Utc nowSec
  let mut reaped ← reapOrphanedMissionRuns st.store.missionsDb nowIso
  -- 1. Stop any lingering local `warmMgr` process group whose mission is terminal/archived.
  if let some mgr := st.warmMgr? then
    let ag ← mgr.activeGroupsRef.get
    let wp ← mgr.warmProcsRef.get
    let mut mids : Array String := #[]
    for (m, _) in ag do if !mids.contains m then mids := mids.push m
    for (m, _) in wp do if !mids.contains m then mids := mids.push m
    for mid in mids do
      if let some mr ← getMission? st.store mid then
        if #["completed", "cancelled", "failed", "not_feasible", "acknowledged"].contains mr.status then
          stopObservedRun st.store mgr mid mr.runGeneration mr.status
          reaped := reaped + 1
  -- 2. Verified systemd `.scope` backstop (honors `SCOPE_REAPER_ENABLED`, default true).
  let enabledStr := ((← IO.getEnv "SCOPE_REAPER_ENABLED").getD "1").trimAscii.toString.toLower
  if enabledStr == "0" || enabledStr == "false" || enabledStr == "no" then
    return reaped
  let zombieMaxHours := ((← IO.getEnv "SCOPE_ZOMBIE_MAX_AGE_HOURS").bind String.toNat?).getD 12
  let zombieMaxSecs : UInt64 := (max 1 zombieMaxHours).toUInt64 * 3600
  let defaultListScopes : IO (Array CoreScopeEntry) := do
    if !(← (System.FilePath.mk "/usr/bin/systemctl").pathExists) then return #[]
    let out ← try IO.Process.output {
        cmd := "/usr/bin/systemctl"
        args := #["list-units", "--type=scope", "--state=running,active,failed", "--no-legend", "--plain", "orb-mission-*.scope", "sandboxed-mission-*.scope"]
      } catch _ => return #[]
    if out.exitCode != 0 then return #[]
    let uptimeSecs : UInt64 ← try
        let raw ← IO.FS.readFile "/proc/uptime"
        let first := (raw.trimAscii.toString.splitOn " ").headD "0"
        let whole := (first.splitOn ".").headD "0"
        pure (whole.toNat?.getD 0).toUInt64
      catch _ => pure 0
    let mut entries : Array CoreScopeEntry := #[]
    for ln in out.stdout.splitOn "\n" do
      let u := ((ln.trimAscii.toString.splitOn " ").headD "").trimAscii.toString
      if let some (mid, isNode) := parseCoreScopeUnit? u then
        let startedSec : UInt64 ←
          if isNode then pure 0
          else do
            let tsOut ← try IO.Process.output {
                cmd := "/usr/bin/systemctl"
                args := #["show", "-P", "ActiveEnterTimestampMonotonic", u]
              } catch _ => pure { exitCode := 1, stdout := "", stderr := "" }
            pure (if tsOut.exitCode == 0 then parseActiveEnterMonoToEpoch tsOut.stdout uptimeSecs nowSec else 0)
        entries := entries.push { unitName := u, missionId := mid, startedSec := startedSec, isNodeScope := isNode }
    return entries
  let defaultStopScope (unitName : String) : IO Bool := do
    if !(← (System.FilePath.mk "/usr/bin/systemctl").pathExists) then return false
    let r ← try IO.Process.output {
        cmd := "/usr/bin/systemctl"
        args := #["stop", "--no-block", unitName]
      } catch _ => return false
    return r.exitCode == 0
  let scopes ← listScopes?.getD defaultListScopes
  let doStop := stopScope?.getD defaultStopScope
  for sc in scopes do
    if sc.isNodeScope || sc.unitName.isEmpty || sc.missionId.isEmpty then continue
    let current ← getMission? st.store sc.missionId
    let shouldReap ←
      match current with
        | none => pure true -- Old-boot / deleted mission scope
        | some mr =>
          if #["active", "running", "pending", "waiting_background"].contains mr.status then
            pure (sc.startedSec > 0 && nowSec ≥ sc.startedSec + zombieMaxSecs)
          else
            pure true
    if shouldReap then
      unless ← retireRunTokens st.store sc.missionId (current.map (·.runGeneration))
          ((current.map (·.status)).getD "") do continue
      if ← doStop sc.unitName then
        reaped := reaped + 1
  return reaped

/-- Bounded graceful drain of all local/warm harness runs on `SIGTERM`/`SIGINT` (`RUN-01`).
    Stops every local process group cleanly, revokes minted mission proxy tokens, and atomically
    records `interrupted` + `terminal_reason='core_shutdown'` + durable `recovery_receipt` for active turns. -/
def drainLocalHarnessRunsOnShutdown (st : CoreAppState) : IO Nat := do
  let some mgr := st.warmMgr? | return 0
  let nowIso := formatEpochIso8601Utc (← coreEpochSec)
  let interrupted ← OrbBin.ClaudeControl.drainAllHarnessRuns mgr fun mid gen => do
    discard <| retireRunTokens st.store mid (some gen)
  let mut recorded : Nat := 0
  for (mid, gen) in interrupted do
    let .ok changed ← execParamQuery st.store.missionsDb
        ("UPDATE missions SET status='interrupted', terminal_reason='core_shutdown', " ++
         "state_revision=state_revision+1, updated_at=?2 " ++
         "WHERE id=?1 AND status='active' AND run_generation=CAST(?3 AS INTEGER) RETURNING id;")
        #[mid, nowIso, s!"{gen}"] | continue
    if changed.size > 1 then
      discard <| execParamQuery st.store.missionsDb
        ("UPDATE mission_runs SET execution_state='terminal', terminal_reason='core_shutdown', updated_at=?2 " ++
         "WHERE mission_id=?1 AND generation=CAST(?3 AS INTEGER) AND execution_state NOT IN ('terminal','completed','failed','aborted');")
        #[mid, nowIso, s!"{gen}"]
      let payload := renderCompact (.obj #[
        ("status", .str "interrupted"),
        ("reason", .str "core_shutdown"),
        ("reattached", .bool false)
      ])
      discard <| appendMissionEvent st.store mid "recovery_receipt" payload nowIso
      recorded := recorded + 1
  return recorded

/-- Clear a historical placement only when its job is known to have ended.
    The surrounding transaction also rejects live runs in reserveLocalRunUnlocked. -/
def hostActivationSql : String :=
  "UPDATE missions SET status='active', terminal_reason='', placement_job_id='', run_generation=CAST(?2 AS INTEGER), " ++
  "state_revision=state_revision+1, updated_at=?3 WHERE id=?1 AND status!='acknowledged' " ++
  "AND run_generation=CAST(?4 AS INTEGER) AND COALESCE(owner_user_id,'')=?5 AND (" ++
  "COALESCE(placement_job_id,'')='' OR EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=missions.id " ++
  "AND r.remote_job_id=missions.placement_job_id AND r.generation<=missions.run_generation " ++
  "AND r.execution_state IN ('terminal','completed','failed','aborted','cancelled','stopped','interrupted')) " ++
  "OR EXISTS (SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=missions.id AND j.job_id=missions.placement_job_id " ++
  "AND j.state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted'))) " ++
  "AND NOT EXISTS (SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=missions.id AND j.job_id=missions.placement_job_id " ++
  "AND j.state NOT IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted')) RETURNING id;"

/-- The host reserves a single local-core row before launching a harness.
    Recheck it under the event transaction even after a successful preflight. -/
private def hostTurnOwnerSql : String :=
  "SELECT 1" ++ OrbCore.RemoteDispatch.retryTurnFromSql

private def settleHostTurn (st : CoreAppState) (missionId : String) (owner : MissionRecord)
    (snap : OrbBin.ClaudeControl.LocalRunState) (nextStatus reason ts : String) (nowSec : UInt64)
    (directCodex : Bool) : IO Bool := do
  let gen := toString snap.generation
  let rid := s!"local-{missionId}-{gen}"
  let sid := (snap.sessionId?.getD "").trimAscii.toString
  let prepare : IO (Except String (Option String × Bool)) := do
    let query := execParamQueryUnlocked st.store.missionsDb
    let .ok rows ← query hostTurnOwnerSql #[missionId, gen, owner.ownerUserId, ""]
      | return .error "host_owner_read_failed"
    if rows.size != 2 then return .ok (none, false)
    let .ok retry? ← OrbCore.RemoteDispatch.committedRetryReasonUnlocked st.store missionId
        ⟨snap.generation, owner.ownerUserId, ""⟩ | return .error "host_retry_read_failed"
    let nextStatus := if retry?.isSome then "awaiting_user" else nextStatus
    let reason := retry?.getD reason
    let payload := renderCompact (.obj #[("status", .str nextStatus), ("content", .str snap.text)])
    let .ok changed ← query
        ("UPDATE missions SET status=?3,terminal_reason=?4,state_revision=state_revision+1,updated_at=?5," ++
         "session_id=CASE WHEN ?6='' THEN session_id ELSE ?6 END,resumable=CASE WHEN ?6='' THEN resumable ELSE 1 END " ++
         "WHERE id=?1 AND run_generation=CAST(?2 AS INTEGER) AND status='active' RETURNING id;")
        #[missionId,gen,nextStatus,reason,ts,sid] | return .error "host_status_write_failed"
    if changed.size != 2 then return .error "host_status_missing"
    let .ok closed ← query
        ("UPDATE mission_runs SET execution_state='terminal',terminal_reason=?3,updated_at=?4 " ++
         "WHERE mission_id=?1 AND generation=CAST(?2 AS INTEGER) AND id=?5 AND execution_state='running' " ++
         "AND owner_actor_id='local-core' AND remote_job_id='' RETURNING id;")
        #[missionId,gen,nextStatus,ts,rid] | return .error "host_closure_failed"
    if closed.size != 2 then return .error "host_run_missing"
    let h := snap.harness.trimAscii.toString.toLower
    if h == "antigravity" || h == "grok" || (h == "codex" && directCodex) then
      if let .error e ← recordNativeHarnessUsageUnlocked st.store nowSec h
          (snap.model?.getD owner.modelOverride) missionId owner.parentMissionId owner.modelOverride
          (snap.inputTokens?.getD 0).toNat (snap.outputTokens?.getD 0).toNat (snap.cacheReadTokens?.getD 0).toNat
          owner.ownerUserId sid then return .error e
    if let .error e ← query "UPDATE mission_proxy_tokens SET revoked=1 WHERE mission_id=?1;" #[missionId] then
      return .error e
    return .ok (some payload, true)
  match ← OrbCore.RemoteDispatch.retryAnswerWrite
      (appendPreparedMissionStatus st.store missionId ts prepare) with
  | .error _ =>
    IO.eprintln "[orb-core] host completion transaction failed"
    return false
  | .ok (seq, payload, applied) =>
    if applied && !(← isBroadcastHubBridged st.broadcastHub?) then
      publishControlEvent st.broadcastHub? "mission_status_changed" payload (some missionId) (some seq)
    return applied

/-- Map structured `HarnessCallbacks` from `OrbBin.ClaudeControl` onto persisted `mission_events` rows
    and record pending `control_request` call IDs so `POST /api/control/tool_result` can route answers cleanly. -/
def buildCoreHarnessCallbacks (st : CoreAppState) (missionId : String) (generation? : Option UInt64 := none)
    (directCodex : Bool := false) (launchOwner? : Option String := none) : OrbBin.ClaudeControl.HarnessCallbacks := {
  onStructuredEvent := fun evType payload => do
    let nowSec ← coreEpochSec
    if let some mgr := st.warmMgr? then
      OrbBin.ClaudeControl.touchRunProgress mgr missionId nowSec
    let ts := formatEpochIso8601Utc nowSec
    if evType == "tool_call" then
      let cid := (payload.fieldStr? "tool_call_id").getD ""
      let nm := (payload.fieldStr? "name").getD "tool"
      let args := (payload.field? "args").getD (.obj #[])
      if nm == "ui_native_request" && !cid.isEmpty then
        if let some ref := st.pendingControlCallsRef? then
          ref.modify fun xs =>
            let trimmed := if xs.size ≥ 512 then xs.extract 1 xs.size else xs
            (trimmed.filter (fun p => p.1 != cid)).push (cid, missionId)
      let pl := renderCompact (.obj #[("tool_call_id", .str cid), ("tool_name", .str nm), ("args", args)])
      discard <| appendMissionEvent st.store missionId "tool_call" pl ts generation?
    else if let some thoughtId := (if evType == "thinking" then payload.fieldStr? "thought_id" else none) then
      discard <| upsertMissionThought st.store missionId thoughtId (renderCompact payload) ts generation?
    else
      discard <| appendMissionEvent st.store missionId evType (renderCompact payload) ts generation?
  onTurnFinished := fun finalSnap => do
    let some owner ← getMission? st.store missionId | return
    if owner.runGeneration != finalSnap.generation || owner.status != "active" then return
    if generation?.any (· != finalSnap.generation) || launchOwner?.any (· != owner.ownerUserId) then return
    let retryTurn : OrbCore.RemoteDispatch.RetryTurn := ⟨finalSnap.generation, owner.ownerUserId, ""⟩
    let .ok rows ← execParamQuery st.store.missionsDb hostTurnOwnerSql
        #[missionId,toString finalSnap.generation,owner.ownerUserId,""] | return
    if rows.size != 2 then return
    -- A Google AI Ultra plan turn: keep the sign-in its harness refreshed, record its outcome.
    let wasPlanHostTurn ← OrbCore.GoogleAiPlanAccounts.finishHostTurn st.store.rootDir missionId
      (if finalSnap.error?.isSome || (finalSnap.exitCode?.getD 0) != 0 then some (finalSnap.error?.getD "") else none)
      (← coreEpochSec).toNat finalSnap.generation
    let nowSec ← coreEpochSec
    let ts := formatEpochIso8601Utc nowSec
    let isErr := finalSnap.error?.isSome || (finalSnap.exitCode?.getD 0) != 0
    let mut armedWakeups : Nat := 0
    let mut decisionArmed := false
    let mut isSideQ := false
    if let .ok tRows ← execParamQuery st.store.missionsDb
        "SELECT COALESCE(tags,'[]') FROM missions WHERE id=?1;" #[missionId] then
      let tRaw := (tRows[1]?.bind (·[0]?)).getD "[]"
      isSideQ := (tRaw.splitOn "\"side-question\"").length > 1
    if !isErr then
      if let .ok cRows ← execParamQuery st.store.missionsDb
          ("SELECT COUNT(*),COUNT(CASE WHEN source='user-decision' AND run_generation=CAST(?2 AS INTEGER) THEN 1 END) " ++
           "FROM mission_continuations WHERE mission_id=?1 AND phase=1;") #[missionId, toString finalSnap.generation] then
        if cRows.size > 1 then
          armedWakeups := ((cRows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
          decisionArmed := ((cRows[1]?.bind (·[1]?)).bind String.toNat?).getD 0 > 0
    -- Exit 0 with no text and no tool call is not a finished turn: retry, then fail.
    let emptyVerdict? ←
      if !isErr && finalSnap.text.trimAscii.toString.isEmpty && !decisionArmed then
        OrbCore.RemoteDispatch.settleEmptyTurn st.store st.broadcastHub? missionId ts nowSec retryTurn (retryable := !isSideQ)
      else pure none
    -- A Google AI Ultra plan turn refused on its sign-in before any output reruns on the next account.
    let planProduced := finalSnap.blocksPlanReplay || (← OrbCore.RemoteDispatch.turnProducedOutput st.store missionId)
    let codexCrash := OrbBin.ClaudeControl.isCodexCrash finalSnap.harness finalSnap.exitCode?
    let hold? := if isErr then finalSnap.error?.bind OrbCore.ErrorClass.interventionReason? else none
    let planVerdict? ←
      if isErr && !codexCrash && hold?.isNone then OrbCore.RemoteDispatch.settlePlanFailover st.store st.cfg.workingDir missionId ts nowSec finalSnap.error? planProduced wasPlanHostTurn retryTurn
      else pure none
    if let some (_, some why) := planVerdict? then
      OrbCore.RemoteDispatch.recordTurnDiagnostic st.store st.broadcastHub? missionId retryTurn (renderCompact (.obj #[("content", .str why)])) ts
    -- An Antigravity turn out of quota (or refused on its account) parks that account and
    -- reruns on the next one, as a node turn does (`RemoteDispatch.settleAntigravityQuotaFailover`).
    let agyQuotaVerdict? ←
      if isErr && hold?.isNone && owner.backend == "antigravity" then do
        let bound? := match ← nativeMissionAccount? st.store missionId with
          | .ok b => b
          | .error _ => none
        let acct? ← match bound? with
          | some a => pure (some a)
          | none => OrbCore.RemoteDispatch.coreHostAntigravityAccount? st.store.rootDir missionId
        let hydrated ← loadHydratedProviders st.store st.cfg.workingDir
        let oauth? := acct?.bind fun a => (hydrated.find? (·.id == a)).map (·.boundOauthFile)
        if acct?.isNone then pure none
        else
          OrbCore.RemoteDispatch.settleAntigravityQuotaFailover st.store st.providerHub? st.broadcastHub?
            st.cfg.workingDir missionId ts nowSec retryTurn finalSnap.error? acct? oauth?
      else pure none
    let transientVerdict? ←
      if codexCrash then pure (some OrbBin.ClaudeControl.codexCrashVerdict)
      else if let some reason := hold? then pure (some ("blocked", reason))
      else if let some (planStatus, _) := planVerdict? then
        pure (some (planStatus, if planStatus == "failed" then "google_ai_plan_unavailable" else "google_ai_plan_failover"))
      else if let some v := agyQuotaVerdict? then pure (some v)
      else if isErr then
        OrbCore.RemoteDispatch.settleTransientTurnFailure st.store st.broadcastHub? missionId ts nowSec retryTurn finalSnap.error? (retryable := !isSideQ)
      else pure none
    let nextStatus :=
      if let some verdict := emptyVerdict? then verdict
      else if let some (tStatus, _) := transientVerdict? then tStatus
      else if isErr then "failed"
      else if armedWakeups > 0 then "awaiting_user"
      else if isSideQ then "completed"
      else "awaiting_user"
    -- A failed turn must say why: record the harness's own error text.
    if isErr && (transientVerdict?.isNone || hold?.isSome) then
      if let some errText := finalSnap.error?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) then
        OrbCore.RemoteDispatch.recordTurnDiagnostic st.store st.broadcastHub? missionId retryTurn (renderCompact (.obj #[("content", .str errText)])) ts
    let reason := (transientVerdict?.map (·.2)).getD ""
    clearAntigravityTurn st.providerHub? missionId s!"host:{finalSnap.generation}"
    unless ← settleHostTurn st missionId owner finalSnap nextStatus reason ts nowSec directCodex do return
    if let some tSink := st.telemetrySink? then
      let mRec? := some owner
      let bLow := finalSnap.harness.trimAscii.toString.toLower
      let normHarness := if bLow == "claude" then "claudecode" else bLow
      let effModel? :=
        finalSnap.model?.orElse fun _ =>
          (mRec?.map (·.modelOverride.trimAscii.toString)).filter (!·.isEmpty)
      let ownerUid? := (mRec?.map (·.ownerUserId.trimAscii.toString)).filter (!·.isEmpty)
      let ownerUser? ← match ownerUid? with
        | some uid => getUserById? st.store uid
        | none => pure none
      let ownerUname? := (ownerUser?.map (·.username.trimAscii.toString)).filter (!·.isEmpty)
      let turnUsage : TurnUsageTelemetry := {
        harness          := normHarness
        model?           := effModel?
        inputTokens?     := finalSnap.inputTokens?
        outputTokens?    := finalSnap.outputTokens?
        cacheReadTokens? := finalSnap.cacheReadTokens?
        costCents        := (mRec?.map (·.totalCostCents)).getD finalSnap.costCents
        interrupted      := isErr || emptyVerdict?.isSome
      }
      observeControlTurnFinished tSink missionId turnUsage ownerUid? ownerUname? nowSec

}

/-- Resolve a confined git workspace directory for a non-client mission under `st.cfg.workingDir`. -/
private def resolveConfinedCoreMissionGitDir (st : CoreAppState) (m : MissionRecord) : IO (Except (Nat × String) String) := do
  if m.placementKind == "client" then
    return .error (400, "{\"error\":\"client_mission_uses_local_git\"}")
  match ← confineWorkingDirectory st.cfg.workingDir m.workingDirectory with
  | .ok safeDir => return .ok safeDir
  | .error err => return .error (400, s!"\{\"error\":{jsonEscape err}}")

/-- Open (or reuse) the VPN exit of Antigravity account `acctId` on Core (`AccountVpnPool`). -/
private def defaultVpnAllocate (st : CoreAppState) : String → AccountVpnRoutes.Preference → IO (Except String UInt16) :=
  fun acctId pref => do
    let some pool := st.vpnPool? | return .error "antigravity_vpn_coordinator_unavailable"
    AccountVpnPool.allocate pool st.store.rootDir st.vpnCoordinatorDir st.store.missionsDb acctId "antigravity" pref

/-- Proxy environment that sends a Google AI Ultra plan sign-in or turn on Core's host through
    `account`'s VPN exit (Core's relay, over HTTP `CONNECT` as OpenCode and Pi speak it); empty for
    a Direct account. Fails closed when the route is set but its exit cannot be had. -/
private def planVpnEnv (st : CoreAppState) (account : String)
    (allocate : String → AccountVpnRoutes.Preference → IO (Except String UInt16)) :
    IO (Except String (Array (String × String))) := do
  match ← AccountVpnRoutes.read st.store.missionsDb account with
  | .error _ => return .error "antigravity_vpn_route_store_unavailable"
  | .ok none => return .ok #[]
  | .ok (some pref) =>
    if let .error e ← allocate account pref then return .error (Orb.LaunchAdmission.vpnExitRefusal e)
    let some url := st.vpnRelayPort?.bind (fun port =>
        AccountVpnRelay.proxyUrl (effectiveJwtSecret st.cfg) port "antigravity" account "127.0.0.1" "http")
      | return .error "antigravity_vpn_relay_unconfigured"
    return .ok (OrbCore.RemoteDispatch.antigravityVpnProxyEnvPairs url "")

/-- A Google AI Ultra plan turn on Core's host: the owner's account whose sign-in for the harness
    can run now (`GoogleAiPlanAccounts.choose`), lent to the turn in a private directory
    (`GoogleAiPlanAccounts.prepareHostTurn`), with that account's VPN exit. The model is the
    harness's own provider: Core's router is never involved. -/
private def planHostSetup (st : CoreAppState) (missionId ownerUserId harness model : String) (nowSec generation : UInt64)
    (allocate : String → AccountVpnRoutes.Preference → IO (Except String UInt16)) :
    IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := do
  let bin ← match ← OrbCore.GoogleAiPlanAccounts.harnessBinary? harness with
    | .ok b => pure b
    | .error e => return .error e
  let plans ← OrbCore.GoogleAiPlanAccounts.load st.store.rootDir
  let candidates ← OrbCore.RemoteDispatch.planCandidates st.store st.cfg.workingDir ownerUserId
  let vpnBlocked := fun (acct : String) => do
    match ← AccountVpnRoutes.read st.store.missionsDb acct with
    | .ok (some pref) => return (← allocate acct pref).toOption.isNone
    | _ => return false
  let account ← match ← OrbCore.GoogleAiPlanAccounts.choose plans candidates harness nowSec.toNat vpnBlocked with
    | .ok a => pure a
    | .error e => return .error e
  let proxyEnv ← match ← planVpnEnv st account allocate with
    | .ok e => pure e
    | .error e => return .error e
  match ← OrbCore.GoogleAiPlanAccounts.prepareHostTurn st.store.rootDir missionId account harness bin
      (OrbBin.PosixExt.nowEpoch.map UInt64.toNat) generation with
  | .error e => return .error e
  | .ok env => return .ok { env := env ++ proxyEnv, model := some model, bin? := some bin, accountId? := some account }

/-- Google's notice for every plan sign-in (its Unpaid Services terms). -/
def googlePlanNotice : String :=
  "Google's Unpaid Services terms apply: Google may log, review and use these prompts and code to improve its products."

/-- `/api/google-ai-plan…`: the Google AI Ultra plan sign-ins of Antigravity accounts
    (`GoogleAiPlanAccounts`). `GET` lists them for the accounts the caller sees; `POST sign-in` (`provider_id`, `harness`) starts the harness's own sign-in on
    Core through the account's VPN exit and answers Google's link; `POST sign-in/:id` (`url`) finishes
    it with the address the browser ended on; `DELETE sign-in/:id` cancels it; `POST logins/disconnect`
    and `POST logins/clear` (`provider_id`, `harness`) forget a sign-in or its status. Only an admin
    or the member who added the account or a delegated plan manager manages its sign-ins. No answer holds a credential. -/
private def handleGoogleAiPlan (st : CoreAppState) (caller : CallerPrincipal) (req : HttpRequest)
    (cleanPath : String) (now : UInt64) : IO (Option (Nat × String)) := do
  let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
  unless segs.take 2 == ["api", "google-ai-plan"] do return none
  let fail := fun (status : Nat) (msg : String) =>
    some (status, renderCompact (.obj #[("error", .str msg), ("message", .str msg)]))
  if caller.disabled then return fail 403 "user_disabled"
  let admin := caller.role == "admin" || caller.isLegacyUnscoped
  let root := st.store.rootDir
  let manageAll := admin || (← isGooglePlanManager caller.userId)
  let manages := fun (hp : HydratedProvider) => manageAll || providerAddedBy hp caller.userId
  let body := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
  let pid := (body.fieldStr? "provider_id").getD ""
  let harness := (body.fieldStr? "harness").getD ""
  -- The one account a change names: its row when it has one (cheap), else the hydrated list
  -- (an account known only from its sign-in file). Hydrating every account took up to 3 s.
  let target? : Option String ← if pid.isEmpty then pure none else do
    match ← getAIProvider? st.store pid with
    | some row =>
      pure (if row.providerType == "antigravity" && (manageAll || (!row.createdByUserId.isEmpty && row.createdByUserId == caller.userId))
        then some pid else none)
    | none =>
      let accounts ← loadHydratedProviders st.store st.cfg.workingDir
      pure ((accounts.find? fun hp => hp.id == pid && hp.providerType == "antigravity" && manages hp).map (·.id))
  match req.method, segs.drop 2 with
  | "GET", [] =>
    let plans ← OrbCore.GoogleAiPlanAccounts.load root
    let accounts := (← loadHydratedProviders st.store st.cfg.workingDir).filter (·.providerType == "antigravity")
    let listed := accounts.filter fun hp => providerListedFor hp admin caller.userId manageAll
    return some (200, renderCompact (OrbCore.GoogleAiPlanAccounts.overview plans
      (listed.map fun hp => (hp.id, manages hp)) now.toNat))
  | "POST", ["prepare"] =>
    -- The account's row is open: bring its VPN exit up and find the harnesses now, so a Connect
    -- finds them warm (a cold VPN route took most of a 17 s sign-in start). Idempotent.
    let some account := target? | return fail 404 "Account not found."
    discard <| IO.asTask (prio := .dedicated) do
      discard <| planVpnEnv st account (defaultVpnAllocate st)
      for h in OrbBin.GoogleAiPlan.harnesses do discard <| OrbCore.GoogleAiPlanAccounts.harnessBinary? h
    return some (202, "{\"status\":\"preparing\"}")
  | "POST", ["sign-in"] =>
    unless OrbBin.GoogleAiPlan.harnesses.contains harness do return fail 400 "Choose OpenCode or Pi."
    if now.toNat ≥ OrbBin.GoogleAiPlan.pilotEndEpoch then
      return fail 409 "Google's AI Ultra plan pilot for third-party apps ended on 9 January 2027."
    let some account := target? | return fail 404 "Account not found."
    let bin ← match ← OrbCore.GoogleAiPlanAccounts.harnessBinary? harness with
      | .ok b => pure b
      | .error e => return fail 503 e
    let proxyEnv ← match ← planVpnEnv st account (defaultVpnAllocate st) with
      | .ok e => pure e
      | .error e => return fail 503 e
    match ← OrbCore.GoogleAiPlanAccounts.startSignIn root account harness caller.userId bin proxyEnv now.toNat with
    | .error e => return fail 502 e
    | .ok (id, url) =>
      appendProviderAuditLog st.store caller.userId (if admin then "admin" else "member") "google_ai_plan_sign_in_start"
        account #[s!"harness:{harness}"] (formatEpochIso8601Utc now)
      return some (200, renderCompact (.obj #[("session_id", .str id), ("auth_url", .str url), ("flow", .str "code"),
        ("instructions", .str s!"Sign in with this account's Google account in your browser, then paste the address it ends on. {googlePlanNotice}")]))
  | "POST", ["sign-in", id] =>
    -- Answers at once (`completing`); `GET sign-in/:id` says how it ends.
    let url := (body.fieldStr? "url").getD ""
    let audit := appendProviderAuditLog st.store caller.userId (if admin then "admin" else "member")
      "google_ai_plan_connected" "" #[] (formatEpochIso8601Utc now)
    match ← OrbCore.GoogleAiPlanAccounts.submitSignIn root id caller.userId url admin now.toNat (onConnected := audit) with
    | .ok phase =>
      let msg := ((← OrbCore.GoogleAiPlanAccounts.signInStatus id caller.userId admin).map (·.2)).getD ""
      return some (200, renderCompact (.obj #[("status", .str phase), ("message", .str msg)]))
    | .error e => return some (200, renderCompact (.obj #[("status", .str "failed"), ("message", .str e)]))
  | "GET", ["sign-in", id] =>
    match ← OrbCore.GoogleAiPlanAccounts.signInStatus id caller.userId admin with
    | none => return fail 404 "This sign-in expired. Start again."
    | some (phase, msg) =>
      -- `waiting` reads as `pending` to the clients' sign-in dialog.
      return some (200, renderCompact (.obj #[("status", .str (if phase == "waiting" then "pending" else phase)),
        ("message", .str msg)]))
  | "DELETE", ["sign-in", id] =>
    OrbCore.GoogleAiPlanAccounts.cancelSignIn id caller.userId admin
    return some (200, "{\"status\":\"ok\"}")
  | "POST", ["logins", action] =>
    let some account := target? | return fail 404 "Account not found."
    unless OrbBin.GoogleAiPlan.harnesses.contains harness do return fail 400 "Choose OpenCode or Pi."
    if action == "disconnect" then
      OrbCore.GoogleAiPlanAccounts.disconnect root account harness
    else if action == "clear" then
      OrbCore.GoogleAiPlanAccounts.clearStatus root account harness now.toNat
    else return fail 404 "not_found"
    let plans ← OrbCore.GoogleAiPlanAccounts.load root
    return some (200, renderCompact (.obj #[("logins", .arr (OrbCore.GoogleAiPlanAccounts.rows plans account now.toNat))]))
  | _, _ => return fail 404 "not_found"

/-- Resolve proxy environment variables, CLI args, and model name for a local Core
    harness turn (`launchLocalCoreMissionTurn`). Routes router-backed harnesses
    (`opencode`, `claudecode`, `codex`, `grok`) through Core's local router when bound
    and fails closed if `boundPort == 0` while an account the harness could reach without the router
    (`RemoteDispatch.harnessVpnCategory?`) has a VPN route.
    For native `antigravity`, binds the account's verified AirVPN SOCKS5 tunnel when
    VPN-routed and fails closed whenever the coordinator, tunnel, or binding is unavailable. -/
def resolveLocalCoreHarnessSetup
    (st : CoreAppState) (missionId ownerUserId rawHarness rawModel : String)
    (boundPort : UInt16) (nowSec : UInt64)
    (mintedProxyTokRef : IO.Ref (Option String))
    (generation : UInt64)
    (allocateVpn? : Option (String → AccountVpnRoutes.Preference → IO (Except String UInt16)) := none) :
    IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := do
  let hLow := rawHarness.trimAscii.toString.toLower
  let normHarness := if hLow == "claude" then "claudecode" else hLow
  let cleanModel := rawModel.trimAscii.toString
  let model? := if cleanModel.isEmpty then none else some cleanModel
  -- A Google AI Ultra plan model runs only in the harness that names it, until the pilot ends,
  -- on a sign-in Core lends the turn: never through Core's router.
  if let some why := OrbBin.GoogleAiPlan.refusal? normHarness cleanModel nowSec.toNat then
    return .error why
  let allocate := allocateVpn?.getD (defaultVpnAllocate st)
  if OrbBin.GoogleAiPlan.isPlanModel cleanModel then
    return ← planHostSetup st missionId ownerUserId normHarness cleanModel nowSec generation allocate
  if normHarness == "pi" || normHarness == "opencode" then
    if let some promoted ← OrbCore.RemoteDispatch.resolveChainPlanModel? st.store st.cfg.workingDir ownerUserId normHarness cleanModel nowSec then
      match ← planHostSetup st missionId ownerUserId normHarness promoted nowSec generation allocate with
      | .ok setup => return .ok setup
      | .error _ => pure () -- Plan lease/VPN unavailable: fall through cleanly to Core's router (`builtin/smart`).
  if Orb.LaunchAdmission.coreRouterHarnesses.contains normHarness then
    if boundPort > 0 then
      match ← mintMissionProxyToken st.store missionId ownerUserId (nowSec + 86400) with
      | .error e => return .error s!"failed to mint mission proxy token: {e}"
      | .ok tok =>
        mintedProxyTokRef.set (some tok)
        -- Reach Core where it listens: loopback for wildcard binds, else the bound address.
        let h := st.cfg.host.trimAscii.toString
        let host :=
          if h.isEmpty || h == "0.0.0.0" || h == "::" || h == "[::]" || h == "localhost" then "127.0.0.1"
          else if h.contains ':' && !h.startsWith "[" then s!"[{h}]"
          else h
        -- Codex gets its own home per mission (sessions for `resume` stay there)
        -- instead of root's config, whose MCP servers it hangs starting.
        -- Pi gets the same `models.json` catalog as a node turn (`RemoteDispatch.piCatalogFor`).
        let piCatalog ← if normHarness == "pi" then
            OrbCore.RemoteDispatch.piCatalogFor st.store ownerUserId st.bootstrapAdminId
              (OrbBin.HarnessProxy.normalizePiModelKey rawModel)
          else pure #[]
        let keys := OrbBin.HarnessProxy.policyKeys normHarness rawModel piCatalog
        let policies ← if keys.isEmpty then pure #[] else
          harnessModelPolicies st.store st.cfg.workingDir (← st.chainsRef.get) ownerUserId keys
        match ← OrbBin.HarnessProxy.harnessProxySetupWithHome normHarness rawModel
            s!"http://{host}:{boundPort}" tok s!"{st.store.rootDir}/core-turns" missionId piCatalog policies with
        | .error e => return .error s!"local harness setup failed: {e}"
        | .ok s =>
          -- Core runs as root: Claude refuses to skip permissions as root unless told it is sandboxed.
          let hostEnv := if normHarness == "claudecode" then #[("IS_SANDBOX", "1")] else #[]
          return .ok { s with env := s.env ++ hostEnv }
    else
      -- Without the router the harness uses Core's own login of its provider: only a VPN route
      -- on an account of that provider stops it (any account for OpenCode and Pi).
      let .ok accounts ← OrbCore.RemoteDispatch.launchAccounts st.store st.cfg.workingDir
        | return .error "local_harness_vpn_route_store_unavailable"
      match Orb.LaunchAdmission.harnessRoute .core normHarness false accounts with
      | .error e => return .error e
      | .ok route => return .ok { model := model?, directCodex := normHarness == "codex" && route == .ownLogin }
  else if normHarness == "antigravity" then
    let .ok bound? ← nativeMissionAccount? st.store missionId
      | return .error "antigravity_binding_unavailable"
    let allocateSocks := fun (acctId : String) (pref : AccountVpnRoutes.Preference) => do
      match ← allocate acctId pref with
      | .error e => return .error (Orb.LaunchAdmission.vpnExitRefusal e)
      | .ok _ =>
        let some proxyUrl := st.vpnRelayPort?.bind (fun port =>
          AccountVpnRelay.proxyUrl (effectiveJwtSecret st.cfg) port "antigravity" acctId "127.0.0.1" "socks5h")
          | return .error "antigravity_vpn_relay_unconfigured"
        return .ok { env := OrbCore.RemoteDispatch.antigravityVpnProxyEnvPairs proxyUrl "", model := model? }
    match bound? with
    | some acctId =>
      match ← AccountVpnRoutes.read st.store.missionsDb acctId with
      | .error _ => return .error "antigravity_vpn_route_store_unavailable"
      | .ok none => return .ok { model := model? }
      | .ok (some pref) => allocateSocks acctId pref
    | none =>
      -- With a VPN route on any account, the host's own login could be that account (or another
      -- one) reaching Google from Core's address. Choose the account as node dispatch does, in
      -- priority order, passing over one whose route cannot be had now, and run as that account
      -- with its own login and, when VPN-routed, only through its exit.
      let .ok accounts ← OrbCore.RemoteDispatch.launchAccounts st.store st.cfg.workingDir ownerUserId
        | return .error "antigravity_vpn_route_store_unavailable"
      let hydrated ← loadHydratedProviders st.store st.cfg.workingDir
      let agAccounts := hydrated.filter (·.providerType == "antigravity")
      let usable := fun (a : Orb.LaunchAdmission.Account) => do
        match agAccounts.find? (·.id == a.id) with
        | some hp => OrbCore.RemoteDispatch.antigravityAccountUsable st.store st.providerHub? hp nowSec (model := model?.getD "")
        | none => return false
      let vpnBlocked := fun (a : Orb.LaunchAdmission.Account) => do
        match ← AccountVpnRoutes.read st.store.missionsDb a.id with
        | .ok (some pref) => return (← allocate a.id pref).toOption.isNone
        | _ => return false
      if let some hub := st.providerHub? then
        let eligible := agAccounts.filter fun hp => accounts.any fun a => a.id == hp.id && a.enabled
        if accounts.any (fun a => a.provider == "antigravity" && a.vpn) then
          refreshStaleAntigravityUsage hub st.store st.cfg.workingDir eligible nowSec
      return ← withAntigravityAdmission st.providerHub? do
        let (activeLoad, preferred?) ← snapshotAntigravityLoad st.providerHub? nowSec missionId
        let chosenId ← match ← Orb.LaunchAdmission.antigravityHostRoute accounts usable vpnBlocked activeLoad preferred? with
          | .error e => return .error e
          | .ok (.account id) => pure id
          | .ok _ => return .ok { model := model? }
        let some hp := agAccounts.find? (·.id == chosenId)
          | return .error "antigravity_vpn_requires_account_binding"
        let route ← match ← AccountVpnRoutes.read st.store.missionsDb hp.id with
          | .ok r => pure r
          | .error _ => return .error "antigravity_vpn_route_store_unavailable"
        let routed ← match route with
          | some pref => allocateSocks hp.id pref
          | none => pure (.ok { model := model? })
        let .ok setup := routed | return routed
        match ← OrbCore.RemoteDispatch.installCoreHostAntigravityLogin st.store.rootDir missionId hp.boundOauthFile hp.id with
        | .error e => return .error e
        | .ok home =>
          if boundPort > 0 then
            let proj := ((← getMission? st.store missionId).map (·.project)).getD ""
            let host := if st.cfg.host == "0.0.0.0" || st.cfg.host.isEmpty then "127.0.0.1" else st.cfg.host
            let apiBase := s!"http://{host}:{boundPort}"
            let mcpTok ← mintMissionExecutorMcpToken st ownerUserId missionId proj nowSec
            let mcpDoc := renderCompact (.obj #[
              ("mcpServers", .obj #[
                ("sandboxed", .obj #[
                  ("serverUrl", .str s!"{apiBase}/api/mcp/rpc"),
                  ("headers", .obj #[("Authorization", .str s!"Bearer {mcpTok}")]),
                  ("disabled", .bool false)
                ])
              ])
            ]) ++ "\n"
            let cfgDir := System.FilePath.mk home / ".gemini" / "config"
            discard <| OrbBin.PosixExt.ensurePrivateDir0700 cfgDir
            discard <| OrbBin.PosixExt.writeAtomicPrivate0600 (cfgDir / "mcp_config.json") mcpDoc.toUTF8
          recordAntigravityTurnStart st.providerHub? missionId hp.id nowSec 1800 s!"host:{generation}"
          return .ok { setup with env := setup.env.push ("HOME", home) }
  else
    return .ok { model := model? }

/-- A setup or spawn error is not a provider outcome. After process creation
    only the completion callback owns the plan lease, even on a later exception. -/
def startWithPlanLease {α : Type} (abandon : IO Unit)
    (start : IO.Ref Bool → IO (Except String α)) : IO (Except String α) := do
  let spawned ← IO.mkRef false
  let result ← try start spawned catch e =>
    if ← spawned.get then throw e
    pure (.error "local_plan_launch_failed")
  if !result.isOk && !(← spawned.get) then
    -- Still settle the reserved run if storage cleanup itself fails.
    if let .error _ ← abandon.toBaseIO then return .error "local_plan_cleanup_failed"
  return result

/-- A failed launch has already left active status. Check its interrupted
    receipt at append time so a replacement cannot inherit the diagnostic. -/
def recordLaunchFailure (store : CoreStore) (mid owner : String) (generation : UInt64)
    (err ts : String) : IO Unit := do
  let prepare : IO (Except String (Option String × Unit)) := do
    let .ok rows ← execParamQueryUnlocked store.missionsDb
        ("SELECT 1 FROM missions WHERE id=?1 AND COALESCE(owner_user_id,'')=?2 AND run_generation=CAST(?3 AS INTEGER) " ++
         "AND status='interrupted' AND terminal_reason='launch_failed';")
        #[mid,owner,toString generation] | return .error "launch_receipt_read_failed"
    let payload := renderCompact (.obj #[("content", .str err)])
    return .ok (if rows.size == 2 then some payload else none, ())
  discard <| appendPreparedMissionEvent store mid "error" ts prepare

/-- Launch a local harness turn under `st.warmMgr?` (for `/btw/agent`, wakeup continuations, and `spawn_harness` turns). -/
private def launchLocalCoreMissionTurn
    (st : CoreAppState)
    (missionId harness cwd prompt model effort permMode : String)
    (sessionId? : Option String := none)
    (worktreeMode : String := "")
    (appendUserEvent : Bool := false)
    (wakeup? : Option WakeupClaim := none) (admittedGeneration? : Option UInt64 := none) : IO (Except String String) := do
  let some mgr := st.warmMgr? | return .error "warm_harness_manager_unavailable"
  let effRawCwd := if cwd.trimAscii.toString.isEmpty then st.cfg.workingDir else cwd
  let safeCwd ← match ← confineWorkingDirectory st.cfg.workingDir effRawCwd with
    | .ok d => pure d
    | .error e => return .error s!"invalid_working_directory:{e}"
  let safeRoot ← match ← confineWorkingDirectory st.cfg.workingDir st.cfg.workingDir with
    | .ok d => pure d
    | .error e => return .error s!"invalid_working_directory:{e}"
  let some mission ← getMission? st.store missionId | return .error "mission_not_found"
  if mission.placementKind == "client" then return .error "client_mission_uses_local_runner"
  let prelude ← remoteInstallPrelude st.cfg.workingDir
    (if mission.project.isEmpty then none else some mission.project) harness st.store.rootDir
    mission.ownerUserId st.bootstrapAdminId
  if !prelude.isEmpty then
    let (staged, envs) := stageSkillBundle prelude
    let installed ← IO.Process.output {
      cmd := "/bin/sh", args := #["-c", staged], cwd := some (System.FilePath.mk safeCwd)
      env := envs.map fun (k, v) => (k, some v)
    }
    if installed.exitCode != 0 then return .error "library_install_failed"
  let binOverride := st.warmHarnessBinOverride?.getD ""
  let nowSec ← coreEpochSec
  let ts := formatEpochIso8601Utc nowSec
  if appendUserEvent then
    let userPl := renderCompact (.obj #[("content", .str prompt)])
    discard <| appendMissionEvent st.store missionId "user_message" userPl ts
  -- Capture before activation CAS. A Stop after CAS invalidates this cheap
  -- in-memory check under the registration lock, with no SQLite I/O there.
  let launchEpoch := (← mgr.stopEpochs.get).getD missionId 0
  let dbGen := admittedGeneration?.getD mission.runGeneration
  if dbGen == 0xffffffffffffffff then return .error "run_generation_overflow"
  let nextGen := dbGen + 1
  -- Keep the lock order DB → registration, but never expose an uncommitted
  -- generation. Stop also checks launchEpoch when registering the process.
  let publish : IO Unit := mgr.registration.atomically do
    mgr.launchGenerations.modify fun gs => gs.insert missionId nextGen
  let started ← withImmediateTxAndPublish st.store.missionsDb publish do
    let query := execParamQueryUnlocked st.store.missionsDb
    if let some claim := wakeup? then
      match ← verifyWakeupCompanionsOwnedUnlocked st.store.missionsDb missionId claim.generation claim.companions with
      | .error e => return .error e
      | .ok false => return .error "wakeup_claim_fenced"
      | .ok true => pure ()
      let .ok rows ← query
        ("UPDATE mission_continuations SET run_generation=CAST(?5 AS INTEGER) " ++
         "WHERE id=?1 AND request_id=?2 AND phase=2 AND mission_id=?3 AND run_generation=CAST(?4 AS INTEGER) " ++
         "AND EXISTS(SELECT 1 FROM missions WHERE id=?3 AND run_generation=CAST(?4 AS INTEGER) " ++
         "AND status NOT IN ('active','pending','waiting_background','completed','failed','cancelled','not_feasible','acknowledged')) RETURNING id;")
        #[claim.id, claim.requestId, missionId, s!"{claim.generation}", s!"{nextGen}"]
        | return .error "wakeup_claim_write_failed"
      if rows.size ≤ 1 then return .error "wakeup_claim_fenced"
    if ← launchRevokedUnlocked st.store missionId mission.authorityMode "" then return .error "launch_generation_fenced"
    carryArmedWakeupsForward query missionId nextGen.toNat ts mission.authorityMode
    let changed ← query hostActivationSql
      #[missionId, s!"{nextGen}", ts, s!"{dbGen}", mission.ownerUserId]
    if let .ok rows := changed then
      if rows.size ≤ 1 then return .error "launch_generation_fenced"
    -- A registered one-shot must finish or be stopped, never be displaced.
    if let .ok _ := changed then
      if let .error e ← reserveLocalRunUnlocked st.store.missionsDb missionId nextGen ts then
        return .error e
      let claimed ← mgr.registration.atomically do
        if (← mgr.stopEpochs.get).getD missionId 0 != launchEpoch then return false
        if (← mgr.activeGroupsRef.get).any (·.1 == missionId) then return false
        return true
      if !claimed then return .error "local_run_busy_or_fenced"
    return changed
  if let .error e := started then return .error e
  let effort? := if effort.trimAscii.toString.isEmpty then none else some effort.trimAscii.toString
  let parsedPerm := OrbBin.ClaudeControl.parsePermissionMode permMode
  let wtArg := if worktreeMode.trimAscii.toString.isEmpty then "local" else worktreeMode.trimAscii.toString
  let hLow := harness.trimAscii.toString.toLower
  let normHarness := if hLow == "claude" then "claudecode" else hLow
  if let some tSink := st.telemetrySink? then
    let ownerUid? := if mission.ownerUserId.trimAscii.toString.isEmpty then none else some mission.ownerUserId.trimAscii.toString
    let ownerUser? ← match ownerUid? with
      | some uid => getUserById? st.store uid
      | none => pure none
    let ownerUname? := (ownerUser?.map (·.username.trimAscii.toString)).filter (!·.isEmpty)
    ensureTurnTelemetryStarted tSink missionId prompt ownerUid? ownerUname?
  -- Route the harness through Core's own model router, like a node turn: same model
  -- aliases and provider accounts, no reliance on logins stored on the Core host.
  let boundPort ← match st.remoteSup? with
    | some sup => sup.boundPortRef.get
    | none => pure (0 : UInt16)
  let mintedProxyTokRef ← IO.mkRef (none : Option String)
  let failLaunch : String → IO (Except String String) := fun err => do
    clearAntigravityTurn st.providerHub? missionId s!"host:{nextGen}"
    -- Nothing was started: release the launch-generation slot, revoke any minted
    -- proxy token, mark the local `mission_runs` row terminal, and settle the mission out of `active`.
    if let some tok ← mintedProxyTokRef.get then
      revokeSingleMissionProxyToken st.store tok
      mintedProxyTokRef.set none
    let stopFenced ← mgr.registration.atomically do
      let gs ← mgr.launchGenerations.get
      if gs.get? missionId == some nextGen then
        mgr.launchGenerations.set (gs.erase missionId)
      return (← mgr.stopEpochs.get).getD missionId 0 != launchEpoch
    let updated ← withImmediateTx st.store.missionsDb do
      discard <| execParamQueryUnlocked st.store.missionsDb
        ("UPDATE mission_runs SET execution_state='terminal', terminal_reason='launch_failed', updated_at=?3 " ++
         "WHERE mission_id=?1 AND generation=CAST(?2 AS INTEGER) AND execution_state NOT IN ('terminal','completed','failed','aborted');")
        #[missionId, s!"{nextGen}", ts]
      execParamQueryUnlocked st.store.missionsDb
        ("UPDATE missions SET status='interrupted', terminal_reason='launch_failed', state_revision=state_revision+1, updated_at=?3 " ++
         "WHERE id=?1 AND status='active' AND run_generation=CAST(?2 AS INTEGER) RETURNING id;")
        #[missionId, s!"{nextGen}", ts]
    let transitioned := match updated with | .ok rs => rs.size > 1 | .error _ => false
    let isFencedErr := stopFenced || err == "launch_fenced" || err.endsWith ": launch_fenced"
    if !isFencedErr && transitioned then
      recordLaunchFailure st.store missionId mission.ownerUserId nextGen err ts
    return .error err
  let setupRes : Except String OrbBin.HarnessProxy.HarnessProxySetup ← try
    resolveLocalCoreHarnessSetup st missionId mission.ownerUserId normHarness model boundPort nowSec mintedProxyTokRef
      (generation := nextGen)
  catch e =>
    pure (.error s!"local harness setup failed: {e}")
  let setup ← match setupRes with
    | .ok s => pure s
    | .error err => return ← failLaunch err
  let cbs := buildCoreHarnessCallbacks st missionId (some nextGen) (directCodex := setup.directCodex)
    (launchOwner? := some mission.ownerUserId)
  -- A Google AI Ultra plan turn runs the harness binary that has the plan (`opencode-v2`), and an
  -- OpenCode one starts a fresh session in its private data directory.
  let binOverride := setup.bin?.getD binOverride
  let plan := OrbBin.GoogleAiPlan.isPlanModel (setup.model.getD model)
  let sessionId? := if normHarness == "opencode" && plan then none else sessionId?
  -- Never drop a lease while setup or its child can still write. A completed
  -- plan already settled its grant, so this exact-generation cleanup is inert.
  let abandon := OrbCore.GoogleAiPlanAccounts.abandonHostTurn st.store.rootDir missionId nextGen
  let afterReap : IO Unit := do
    if plan then
      -- A filesystem error leaves the lease for the expiry sweep, but must
      -- not prevent teardown of this group or the next one.
      if let .error _ ← abandon.toBaseIO then
        IO.eprintln "[orb-core] plan grant cleanup failed after process exit"
  -- A fresh harness session (a transfer fork, a backend change) gets the conversation so far,
  -- as node turns do; a side question starts from its own prompt only.
  let start := fun (spawned? : Option (IO.Ref Bool)) => do
    let deliveredPrompt ←
      if sessionId?.all (·.trimAscii.toString.isEmpty) && (mission.tagsJson.splitOn "\"side-question\"").length < 2 then
        buildFreshSessionTranscriptHandoff st.store missionId prompt
      else pure prompt
    OrbBin.ClaudeControl.startHarnessTurn
        mgr missionId normHarness binOverride safeCwd deliveredPrompt nextGen setup.model effort? sessionId? parsedPerm wtArg #[] { cbs with oneShotSpawned? := spawned? } (some safeRoot)
        setup.env setup.args (do return (← mgr.stopEpochs.get).getD missionId 0 == launchEpoch &&
          (← mgr.launchGenerations.get).get? missionId == some nextGen)
        (afterOneShotReap := afterReap)
  let result ← if plan then
      startWithPlanLease abandon
        (fun spawned => start (some spawned))
    else start none
  match result with
  | .ok runSt =>
    if runSt.cwd != safeCwd && !runSt.cwd.isEmpty then
      if let .ok safeWt ← confineWorkingDirectory st.cfg.workingDir runSt.cwd then
        discard <| execParamQuery st.store.missionsDb
          "UPDATE missions SET working_directory=?2 WHERE id=?1;" #[missionId, safeWt]
        return .ok safeWt
    return .ok safeCwd
  | .error err => failLaunch err

def launchLocalWakeup (st : CoreAppState) (mr : MissionRecord) (prompt : String)
    (sid? : Option String) (claim : WakeupClaim) : IO Bool := do
  return (← launchLocalCoreMissionTurn st mr.id mr.backend mr.workingDirectory prompt mr.modelOverride
    mr.modelEffort "bypassPermissions" sid? "local" false (some claim) (some claim.generation)).isOk

/-- Deliver the next queued follow-up of each idle managed mission whose turns Core runs itself
    (one sent while its turn ran, queued instead of refused with `local_run_busy`). The
    counterpart of `RemoteDispatch.tickRemoteFollowupPump`, which leaves missions without a
    remote node alone. Holds the row `claimed` across the launch and releases it when the
    launch fails, so a queued message is never dropped. -/
def tickLocalFollowupPump (st : CoreAppState) (nowSec : UInt64) : IO Nat := do
  let some mgr := st.warmMgr? | return 0
  let nowIso := formatEpochIso8601Utc nowSec
  let .ok rows ← execParamQuery st.store.missionsDb
      ("SELECT m.id, COALESCE(m.run_generation,1) FROM missions m " ++
       "WHERE m.status IN ('awaiting_user','interrupted','completed','failed') " ++
       "AND COALESCE(m.placement_kind,'')='managed' " ++
       "AND NOT EXISTS(SELECT 1 FROM mission_continuations c WHERE c.mission_id=m.id AND c.run_generation=m.run_generation AND c.source='antigravity-quota-wait' AND c.phase IN (1,2)) " ++
       "AND EXISTS(SELECT 1 FROM remote_message_queue q WHERE q.mission_id=m.id AND q.state='waiting' AND COALESCE(q.phase,0)=0 " ++
       "  AND (NOT json_valid(q.payload) OR json_extract(q.payload,'$.job_id') IS NULL)) " ++
       "ORDER BY m.updated_at ASC LIMIT 16;") #[] | return 0
  let mut pumped : Nat := 0
  for i in [1:rows.size] do
    let mid := (cell rows[i]! 0).trimAscii.toString
    let gen := (((cell rows[i]! 1).trimAscii.toString.toNat?).getD 1).toUInt64
    if mid.isEmpty then continue
    if (← mgr.activeGroupsRef.get).any (·.1 == mid) then continue
    let some mr ← getMission? st.store mid | continue
    if mr.placementKind != "managed" || isCloudBackendName mr.backend || mr.runGeneration != gen then continue
    if (← OrbCore.RemoteDispatch.resolveMissionRemoteNode? st.store st.managedStore? mid).isSome then continue
    let some (qUid, msgId, prompt) ← OrbCore.RemoteDispatch.claimNextQueuedFollowup? st.store mid gen nowIso | continue
    let mut sid? : Option String := none
    if let .ok sRows ← execParamQuery st.store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
      if sRows.size > 1 then
        let s := (cell sRows[1]! 0).trimAscii.toString
        if !s.isEmpty then sid? := some s
    -- In the transcript before the turn starts streaming; a retried message already there
    -- (after a failed launch or a restart) is never shown twice.
    let evSeq ← match ← OrbCore.RemoteDispatch.userMessageEventSeq? st.store mid msgId with
      | some seq => pure seq
      | none =>
        OrbCore.RemoteDispatch.emitMissionEventAndBroadcastSeq st.store st.broadcastHub? mid "user_message"
          (renderCompact (.obj #[("type", .str "user_message"), ("id", .str msgId), ("content", .str prompt), ("source", .str "queue")])) nowIso
    match ← launchLocalCoreMissionTurn st mid mr.backend mr.workingDirectory prompt mr.modelOverride mr.modelEffort
        "supervised" sid? "local" false (admittedGeneration? := some gen) with
    | .ok _ =>
      let seqStr := if evSeq > 0 then s!"{evSeq}" else "1"
      let committedGen ← OrbCore.RemoteDispatch.currentMissionRunGen st.store mid gen
      if committedGen != gen then
        OrbCore.RemoteDispatch.syncClaimedQueueGeneration st.store qUid msgId committedGen
      discard <| stepQueueItem st.store qUid msgId 1 s!"{committedGen}" s!"{st.store.bootEpoch}" seqStr nowIso
      pumped := pumped + 1
    | .error e =>
      discard <| releaseClaimedQueueItem st.store qUid msgId nowIso
      OrbCore.RemoteDispatch.emitMissionEventAndBroadcast st.store st.broadcastHub? mid "error"
        (renderCompact (.obj #[("message", .str s!"Queued follow-up will be retried: {e}")])) nowIso
  return pumped

private inductive ManagedTargetFailure where
  | preflight (response : Nat × String)
  | provisioning (response : Nat × String)

/-- Resolve or provision a concrete remote node when a control-plane mission turn targets
    `auto-managed[:provider][:size]`. Reuses any existing scoped ready machine for the mission/user;
    otherwise provisions a managed VM for the mission owner through the shared admission, provider
    choice, pricing, and project-scoped snapshot path, and binds `owner_mission := missionId`. -/
private def resolveManagedTarget
    (st : CoreAppState)
    (caller : CallerPrincipal)
    (missionId : String)
    (missionOwnerUserId : String)
    (missionProject : String)
    (rawTarget : String)
    (reqBodyJv : JVal)
    (nowEpochSec : UInt64) : IO (Except ManagedTargetFailure (String × String)) := do
  let clean := rawTarget.trimAscii.toString
  let lower := clean.toLower
  if lower != "auto-managed" && !lower.startsWith "auto-managed:" then
    return .ok (clean, "")
  let some mst := st.managedStore?
    | return .error <| .preflight (409, "{\"error\":\"managed_compute_unavailable\"}")
  if let some existingNode ← scopedReadyManagedMachine? mst (some (st.store, missionId)) then
    return .ok (existingNode, "")
  let (namedProvider?, namedSize?) ← match parseAutoManagedTarget clean with
    | .ok target => pure target
    | .error e => return .error <| .preflight (400, renderCompact (.obj #[("error", .str e)]))
  let ownerUid := if !missionOwnerUserId.isEmpty then missionOwnerUserId else caller.userId
  let prefUid := if ownerUid.isEmpty then "admin" else ownerUid
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let utcDay := (nowIso.take 10).toString
  let mf0 ← st.managedRef.get
  let live ← match ← loadManagedFleet mst mf0.enabled mf0.boatEnabled mf0.dailyCapCents mf0.spentTodayCents mf0.maxConcurrent with
    | .ok l => pure l
    | .error _ => pure mf0
  if !live.enabled then
    return .error <| .preflight (409, "{\"error\":\"managed_fleet_disabled\",\"message\":\"Managed machines are turned off for this Core.\"}")
  let uPrefs ← getUserManagedPrefs mst prefUid
  let ownerUser? ← if ownerUid.isEmpty then pure none else getUserById? st.store ownerUid
  if !ownerUid.isEmpty && !caller.isLegacyUnscoped && (ownerUser?.isNone || (ownerUser?.map (·.disabled)).getD true) then
    return .error <| .preflight (403, "{\"error\":\"user_unavailable\"}")
  let effRole := (ownerUser?.map (·.role)).getD caller.role
  let effCap? := if ownerUser?.isSome then ownerUser?.bind (·.dailySpendCapCents?) else caller.dailySpendCapCents?
  let (infS, cmpS) ← if ownerUid.isEmpty then pure (0, 0) else getUserSpentTodayCents st.store ownerUid utcDay
  let ttlMins := ((reqBodyJv.fieldUInt64? "managed_ttl_minutes").orElse (fun _ => reqBodyJv.fieldUInt64? "ttl_minutes")).getD 60
  let requestedSnapshot := ((reqBodyJv.fieldStr? "from_snapshot").orElse
    (fun _ => reqBodyJv.fieldStr? "managed_from_snapshot") |>.getD "").trimAscii.toString
  let sizeFields : Array (String × JVal) := match namedSize? with
    | some sz => #[("size", .str sz)]
    | none => #[]
  let rentFields : Array (String × JVal) := #[
    ("ttl_minutes", JVal.uint64 ttlMins),
    ("from_snapshot", .str requestedSnapshot)]
  let namedFields : Array (String × JVal) := match namedProvider? with
    | some prov => #[("provider", .str prov)]
    | none => #[]
  let choiceArgs := JVal.obj (namedFields ++ sizeFields ++ rentFields)
  let instanceDefault ← defaultManagedProvider
  let refusal (candidate : String) : IO (Option String) :=
    managedSpawnRefusal mst st.store.rootDir live uPrefs ownerUid candidate choiceArgs
      (infS + cmpS) effCap? st.managedProvisioningOverride?
  -- A lean.ci size Boat cannot match waits in lean.ci's queue; it never moves to Boat.
  let choice ← chooseManagedProvider namedProvider? instanceDefault (!requestedSnapshot.isEmpty) refusal
    (!(instanceDefault == "leanci" && leanciQueuesOnly namedSize?))
  -- One rental at `choice`: preflight refusals are final, the create's outcome is returned.
  let attempt (choice : ManagedProviderChoice) :
      IO (Except ManagedTargetFailure (Except String ManagedProvisioning.SpawnResult × UInt64)) := do
    let prov := choice.provider
    if !isKnownProvider prov then
      return .error <| .preflight (400, "{\"error\":\"unknown_provider\"}")
    if !isUserManagedProviderEnabled uPrefs prov then
      return .error <| .preflight (403, "{\"error\":\"provider_disabled_for_user\",\"message\":\"This cloud provider is disabled in your preferences.\"}")
    let providerEnabled ← match ← ManagedProviderSettings.isEnabled mst prov with
      | .ok value => pure value
      | .error e => return .error <| .preflight (503, renderCompact (.obj #[("error", .str e)]))
    if !providerEnabled then
      return .error <| .preflight (409, renderCompact (.obj #[("error", .str "provider_disabled"), ("provider", .str prov)]))
    let sz ← match choice.size? with
      | some s => pure s
      | none => match ← resolveObservedSpawnSize st.store.rootDir prov (.obj sizeFields) st.managedProvisioningOverride?.isNone with
        | .ok s => pure s
        | .error e => return .error <| .preflight (400, renderCompact (.obj #[("error", .str e)]))
    let estCents ← match quoteManagedSpawnCents prov sz ttlMins (st.managedProvisioningOverride?.map Prod.fst) (rate := (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)) with
      | .ok cents => pure cents
      | .error e => return .error <| .preflight (400, renderCompact (.obj #[("error", .str e)]))
    let denyCode := admitManagedSpawnMultiUser live estCents (infS + cmpS) effCap? ttlMins.toUInt32
    if denyCode == 2 then
      return .error <| .preflight (429, "{\"error\":\"daily_spend_cap_exceeded\",\"scope\":\"user\"}")
    if denyCode != 0 then
      if estCents > live.dailyCapCents || live.spentTodayCents > live.dailyCapCents - estCents then
        return .error <| .preflight (429, "{\"error\":\"daily_spend_cap_exceeded\",\"scope\":\"global\"}")
      return .error <| .preflight (429, renderCompact (.obj #[("error", .str "managed_concurrency_limit_reached"),
        ("max_concurrent", JVal.uint64 live.maxConcurrent)]))
    let userAdmission? := managedUserAdmissionOf effRole effCap? infS cmpS (← memberMaxMachines)
    let vmId ← nextUniqueId st "vm" nowEpochSec
    let sbName ← newManagedSandboxName ""
    let vmRec : ManagedMachine := choice.stamp {
      id := vmId
      sandboxName := sbName
      provider := prov
      size := sz
      status := "provisioning"
      ownerMission := missionId
      ttlMinutes := ttlMins
      spentCents := estCents
      cordoned := false
      nodeBootEpoch := 1
      deletableAtSec := nowEpochSec
      expiresAtSec := nowEpochSec + ttlMins * 60
      ownerKind := if missionId.isEmpty then "user" else "mission"
      requestedByMissionId := missionId
      ownerUserId := ownerUid
    }
    let resolvedSnapshot ← if requestedSnapshot.isEmpty then pure "" else do
      let snapshotProvider ← match st.managedProvisioningOverride? with
        | some pair => pure pair.1
        | none => match ← resolveManagedProvider st.store.rootDir prov with
          | .ok p => pure p
          | .error e => return .error <| .preflight (409, renderCompact (.obj #[("error", .str e)]))
      let unscopeProj := (unscopeProjectSlugForOwner ownerUid st.bootstrapAdminId missionProject).getD missionProject
      match ← resolveProjectSnapshot st.store snapshotProvider unscopeProj requestedSnapshot with
      | .ok name => pure name
      | .error e => return .error <| .preflight (409, renderCompact (.obj #[("error", .str e)]))
    let spawnArgs := JVal.obj (#[("provider", .str prov), ("size", .str sz)] ++ rentFields)
    -- lean.ci may cancel a queued spawn Boat can match after a short wait, but only
    -- when this request could then really move to Boat.
    let mayFallBack ← if prov == "leanci" && choice.mayFallBack namedProvider? (!requestedSnapshot.isEmpty) namedSize? then do
        let boatRefusal ← refusal managedFallbackProvider
        pure boatRefusal.isNone
      else pure false
    return .ok (← spawnConfiguredManagedWorker mst st.store.rootDir live vmRec spawnArgs "" st.managedProvisioningOverride? userAdmission? resolvedSnapshot "" mayFallBack, estCents)
  let result : Except String ManagedProvisioning.SpawnResult × UInt64 ← match ← attempt choice with
    | .error failure => return .error failure
    | .ok (.error e, cents) =>
      -- The default refused the create itself for capacity: rent from the fallback instead.
      match ← chooseManagedProviderAfterRefusal namedProvider? (!requestedSnapshot.isEmpty) choice e refusal namedSize? with
      | none => pure (.error e, cents)
      | some next => match ← attempt next with
        | .error failure => return .error failure
        | .ok value => pure value
    | .ok value => pure value
  let (outcome, estCents) := result
  match outcome with
  | .error e =>
    let status :=
      if e == "provider_at_capacity" || e == "managed_provider_availability_unavailable" ||
          e == "provider_capacity_timeout" || e == "provider_wait_exceeded" then 503
      else if e == "managed_user_spend_cap_exceeded" || e == "managed_user_machine_limit_reached" then 429
      else 409
    return .error <| .provisioning (status, renderCompact (.obj #[("error", .str e)]))
  | .ok spawned =>
    if spawned.created && !ownerUid.isEmpty && estCents > 0 then
      discard <| addUserSpendCents st.store ownerUid utcDay 0 estCents s!"{nowEpochSec}"
    if let .ok refreshed ← loadManagedFleet mst live.enabled live.boatEnabled live.dailyCapCents (live.spentTodayCents + estCents) live.maxConcurrent then
      st.managedRef.set refreshed
    let concreteNode := s!"managed-{spawned.machine.id}"
    return .ok (concreteNode, spawned.machine.id)

def resolveOrProvisionAutoManagedTarget
    (st : CoreAppState)
    (caller : CallerPrincipal)
    (missionId : String)
    (missionOwnerUserId : String)
    (missionProject : String)
    (rawTarget : String)
    (reqBodyJv : JVal)
    (nowEpochSec : UInt64) : IO (Except (Nat × String) (String × String)) := do
  match ← resolveManagedTarget st caller missionId missionOwnerUserId missionProject rawTarget reqBodyJv nowEpochSec with
  | .ok target => return .ok target
  | .error (.preflight response) | .error (.provisioning response) => return .error response

def updateMissionBoundManagedNode (store : CoreStore) (missionId concreteNode nowIso : String) : IO String := do
  let mut tags : Array String := #[]
  if let .ok rows ← execParamQuery store.missionsDb "SELECT COALESCE(tags,'[]') FROM missions WHERE id=?1;" #[missionId] then
    if rows.size > 1 then
      tags := parseStringJsonArray (cell rows[1]! 0)
  let filtered := tags.filter (fun t => !(t.startsWith "remote-node:") && !(t.startsWith "remote_node:"))
  let updated := filtered.push s!"remote-node:{concreteNode}"
  let newTagsJson := renderCompact (.arr (updated.map JVal.str))
  discard <| execParamQuery store.missionsDb
    "UPDATE missions SET tags=?2, placement_kind='managed_vm', updated_at=?3, metadata_updated_at=?3 WHERE id=?1;"
    #[missionId, newTagsJson, nowIso]
  return newTagsJson

private def remoteDispatchHttpStatus (error : String) : Nat :=
  if error == diskFloorRefusal then 422
  else if error == "node_owner_required" then 403
  else if error == "quota_wait_pending" || error.startsWith "remote_dispatch_busy:" then 409
  else if error.startsWith "REMOTE_HARNESS_UNSUPPORTED:" ||
          error.startsWith "REMOTE_PROMPT_REQUIRED:" ||
          error.startsWith "REMOTE_GOAL_UNSUPPORTED:" ||
          error.startsWith "remote_goal_unsupported" ||
          error.startsWith "REMOTE_AUTH_REQUIRED:" then 400
  else if error == "no_eligible_node" || error.contains "answers ping but its API is unresponsive" then 503
  else 502

/-- Status of a refused launch of a mission that does not exist yet. Account and VPN-route
    refusals are decided by Core itself, before any node is asked: a gateway status would make a
    transport that fails over on `5xx` (the desktop daemon does) send the same launch again. -/
private def launchRefusalHttpStatus (error : String) : Nat :=
  if error.startsWith "antigravity_" || error.startsWith "native_" then 409
  else remoteDispatchHttpStatus error

/-- When a refusal is an Antigravity VPN exit in use, the sentence saying how many exits the
    accounts need against the servers configured, for the first country that has too few. -/
private def vpnExitShortageNote (st : CoreAppState) (error : String) : IO String := do
  unless error == "antigravity_vpn_unavailable:vpn_exit_in_use" do return ""
  let accounts := ((← loadHydratedProviders st.store st.cfg.workingDir).filter
    (fun p => p.enabled && Orb.AccountVpn.canonicalCategory p.providerType == "google")).map
    (fun p => (p.id, p.providerType))
  let mut seen : Array String := #[]
  for (id, _) in accounts do
    if let .ok (some pref) ← AccountVpnRoutes.read st.store.missionsDb id then
      unless seen.contains pref.country do
        seen := seen.push pref.country
        let (needed, configured) ← AccountVpnPool.exitDemand st.store.rootDir st.store.missionsDb
          accounts "google" pref.country
        let note := AccountVpnPool.exitShortageNote needed configured pref.country
        if !note.isEmpty then return note
  return ""

/-- Body of a refused remote dispatch. A VPN route that is only temporarily unavailable is
    explained in plain words and carries `retry_after_secs`; `error` keeps the code. `exitNote`
    (`vpnExitShortageNote`) says when the accounts need more exits than are configured. -/
private def remoteDispatchErrorBody (error : String) (exitNote : String := "") : String :=
  if error == diskFloorRefusal then
    renderCompact (.obj #[
      ("code", .str "remote_disk_floor"),
      ("error", .str "The machine needs more free disk space to start this job. Free up space and retry.")])
  else
    let vpnPrefix := "antigravity_vpn_unavailable:"
    let reason := if error.startsWith vpnPrefix then (error.drop vpnPrefix.length).toString else ""
    match OrbCore.AccountVpnPool.transientRetrySecs? reason with
    | none => s!"\{\"error\":{jsonEscape error}}"
    | some secs =>
      let cause :=
        if reason == "airvpn_device_in_use" then
          "AirVPN still lists an earlier connection of this account's VPN device"
        else if reason == "vpn_coordinator_busy" then "Another VPN connection is being set up"
        else "This account's VPN exit is in use by another account"
      let wait := if secs < 90 then s!"{secs} seconds" else s!"{(secs + 59) / 60} minutes"
      renderCompact (.obj #[
        ("error", .str error),
        ("message", .str (s!"{cause}, and no other Antigravity account can take this request. Nothing was started. Try again in about {wait}." ++
          (if exitNote.isEmpty then "" else " " ++ exitNote))),
        ("retry_after_secs", .num (toString secs))])

private def hungNodeJsonBody (nodeId cause : String) : String :=
  renderCompact (.obj #[("error", .str cause), ("reason", .str "hung_node"), ("node_id", .str nodeId)])

/-- Resolve `"auto"` targets and reject hung nodes before writing transcript events or committing idempotency. -/
private def resolveDirectTargetOrHungError (st : CoreAppState) (mid targetNode : String) : IO (Except (Nat × String) String) := do
  let tLow := targetNode.trimAscii.toString.toLower
  let effNode ←
    if tLow == "auto" || tLow.startsWith "auto:" then
      match ← resolveConcreteRemoteTargetNode st.managedStore? targetNode (some (st.store, mid)) with
      | .ok concrete => pure concrete
      | .error e => return .error (503, renderCompact (.obj #[("error", .str e)]))
    else
      pure targetNode
  if let some cause ← nodeApiHangCause? st.store effNode then
    return .error (503, hungNodeJsonBody effNode cause)
  return .ok effNode

/-- Launch a read-only side mission for an authorized REST or ask_mission caller. -/
private def launchBtwSideAgent (st : CoreAppState) (caller : CallerPrincipal) (srcMid : String)
    (jv : JVal) (hdrIdemKey : String) (nowEpochSec : UInt64) : IO (Nat × String) := do
  let bodyIdemKey := ((jv.fieldStr? "idempotency_key").getD "").trimAscii.toString
  let idemKey := if !hdrIdemKey.isEmpty then hdrIdemKey else bodyIdemKey
  if idemKey.isEmpty then
    return (400, "{\"error\":\"missing_idempotency_key\"}")
  let idemScope := s!"btw_agent:{srcMid}"
  match ← claimIdempotencySlot st.store idemScope idemKey s!"{nowEpochSec}" with
  | .error e => return (500, s!"\{\"error\":{jsonEscape e}}")
  | .ok (.Replayed rec) => return (rec.statusCode, rec.bodyJson)
  | .ok .InFlight => return (409, "{\"error\":\"idempotency_key_in_flight\"}")
  | .ok .Claimed => pure ()
  let abortBtwIdem : IO Unit :=
    discard <| abortIdempotencySlot st.store idemScope idemKey
  let reqBackend? := jv.fieldStr? "backend"
  let reqModelOv? := jv.fieldStr? "model_override"
  let rawEffort? := jv.fieldStr? "model_effort"
  if let some re := rawEffort? then
    let trimmedRe := re.trimAscii.toString
    if !trimmedRe.isEmpty then
      let checkBack := reqBackend?.orElse (fun _ => some "codex")
      if (normalizeModelEffortForBackend checkBack trimmedRe).isNone then
        abortBtwIdem
        return (400, s!"\{\"error\":\"unsupported_model_effort\",\"effort\":{jsonEscape trimmedRe}}")
  let sidePrompt? := (jv.fieldStr? "side_question").orElse (fun _ => jv.fieldStr? "prompt")
  let ctxMode := ((jv.fieldStr? "side_context_mode").getD "").trimAscii.toString.toLower
  let defaultSafeBase ← do
    match ← confineWorkingDirectory st.cfg.workingDir st.cfg.workingDir with
    | .ok b => pure b
    | .error _ => pure st.cfg.workingDir
  let defNewId ← newUuidV4
  let newMid := (jv.fieldStr? "id").getD defNewId
  if !isSafeMissionId newMid then
    abortBtwIdem
    return (400, "{\"error\":\"invalid_mission_id\"}")
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let explicitBtwRn? := (jv.fieldStr? "remote_node_id").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let inheritedBtwRn? ←
    if explicitBtwRn?.isSome then pure explicitBtwRn?
    else resolveMissionRemoteNode? st.store st.managedStore? srcMid
  let forkReq : ForkMissionRequest := {
    sourceMissionId := srcMid
    newMissionId := newMid
    targetBackend? := reqBackend?
    modelOverride? := reqModelOv?
    modelEffort? := rawEffort?.map (fun s => s.trimAscii.toString.toLower) |>.filter (!·.isEmpty)
    remoteNodeId? := inheritedBtwRn?
    sideQuestion := true
    sidePrompt? := sidePrompt?
    incrementalSide := ctxMode == "incremental"
    ownerUserId := caller.userId
    nowAt := nowIso
  }
  match ← forkOrHandoffMission st.store defaultSafeBase forkReq with
  | .error (code, msg) =>
    abortBtwIdem
    return (code, s!"\{\"error\":{jsonEscape msg}}")
  | .ok out =>
    let cleanupUnbornBtw : IO Unit := do
      discardUnbornMission st.store out.missionId
      abortBtwIdem
    let sideQuestionText := (sidePrompt?.getD "").trimAscii.toString
    let mut effStatus := "awaiting_user"
    let mut effRemoteNodeId? := out.remoteNodeId?
    let mut effTagsJson := out.tagsJson
    if !sideQuestionText.isEmpty && out.placementKind != "client" then
      -- When full transcript turns were copied (`turnsCopied > 1`), include parent history in initial turn prompt
      let mut turnPrompt := sideQuestionText
      if out.turnsCopied > 1 then
        let pTurns ← loadCanonicalMissionTurns st.store srcMid false
        if !pTurns.isEmpty then
          let lines := pTurns.map fun (r, c) =>
            s!"[{(if r == "user" then "User" else "Assistant")}]\n{c}"
          turnPrompt :=
            "Parent mission conversation context:\n\n" ++
            String.intercalate "\n\n---\n\n" lines.toList ++
            "\n\n---\n\nSide question (read-only `/btw`):\n" ++ sideQuestionText
      match out.remoteNodeId? with
      | some targetNode =>
        if let some sup := st.remoteSup? then
          let targetLower := targetNode.trimAscii.toString.toLower
          let targetForUrl ←
            if targetLower != "auto-managed" && !targetLower.startsWith "auto-managed:" then
              pure ((← resolveConcreteRemoteTargetNode st.managedStore? targetNode none).toOption.getD targetNode)
            else pure targetNode
          let (_, proxyBase) ← resolveRemoteCallbackUrls sup targetForUrl
          if let .error pErr := validateRemoteLaunchPlan out.backend turnPrompt proxyBase then
            cleanupUnbornBtw
            return (remoteDispatchHttpStatus pErr, s!"\{\"error\":{jsonEscape pErr}}")
          let (resolvedNode, rentedVmId) ← match ← resolveOrProvisionAutoManagedTarget st caller out.missionId caller.userId out.project targetNode jv nowEpochSec with
            | .ok pair => pure pair
            | .error (errCode, errBody) =>
              cleanupUnbornBtw
              return (errCode, errBody)
          if !rentedVmId.isEmpty then
            effRemoteNodeId? := some resolvedNode
            effTagsJson ← updateMissionBoundManagedNode st.store out.missionId resolvedNode nowIso
          let effModel :=
            if (out.backend == "opencode" || out.backend == "pi") && out.modelOverride.trimAscii.toString.isEmpty then "builtin/smart"
            else out.modelOverride
          let spec : RemoteTurnSpec := {
            missionId        := out.missionId
            targetNodeId     := resolvedNode
            backend          := out.backend
            modelOverride    := effModel
            modelEffort      := out.modelEffort
            workingDirectory := out.workingDirectory
            project          := out.project
            ownerUserId      := caller.userId
            authorityMode    := "readonly"
            placementKind    := out.placementKind
            tagsJson         := effTagsJson
            prompt           := turnPrompt
            sideQuestion     := true
            companionOf?     := some srcMid
          }
          match ← submitRemoteMissionTurn st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir spec nowEpochSec with
          | .ok _ => effStatus := "active"
          | .error dispErr =>
            if dispErr.startsWith "remote_dispatch_uncertain:" || dispErr.startsWith "remote_accept_persist_failed:" then
              -- Preserve the side mission and rented VM when acceptance is uncertain (`FLT-05`)
              -- so startup/periodic reconciliation can probe and attach the original job ID.
              discard <| execParamQuery st.store.missionsDb
                "UPDATE missions SET status='pending',updated_at=?2 WHERE id=?1 AND status='awaiting_user';"
                #[out.missionId, nowIso]
              effStatus := "pending"
            else
              if !rentedVmId.isEmpty then
                if let some mst := st.managedStore? then
                  let mf0 ← st.managedRef.get
                  discard <| runConfiguredManagedLifecycle mst
                    { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
              cleanupUnbornBtw
              return (launchRefusalHttpStatus dispErr, remoteDispatchErrorBody dispErr (← vpnExitShortageNote st dispErr))
      | none =>
        if st.warmMgr?.isSome then
          let effModel :=
            if (out.backend == "opencode" || out.backend == "pi") && out.modelOverride.trimAscii.toString.isEmpty then "builtin/smart"
            else out.modelOverride
          match ← launchLocalCoreMissionTurn st out.missionId out.backend out.workingDirectory turnPrompt effModel out.modelEffort "bypassPermissions" none "local" false with
          | .ok _ => effStatus := "active"
          | .error launchErr =>
            cleanupUnbornBtw
            return (502, s!"\{\"error\":{jsonEscape launchErr}}")
        else
          cleanupUnbornBtw
          return (503, "{\"error\":\"side_agent_runner_unavailable\"}")
    let rnJson := match effRemoteNodeId? with | some rn => jsonEscape rn | none => "null"
    let modOvJson := if out.modelOverride.isEmpty then "null" else jsonEscape out.modelOverride
    let effJson := if out.modelEffort.isEmpty then "null" else jsonEscape out.modelEffort
    let projField := if out.project.isEmpty then "" else s!",\"project\":{jsonEscape out.project}"
    let body :=
      s!"\{\"id\":{jsonEscape out.missionId},\"title\":{jsonEscape out.title},\"status\":{jsonEscape effStatus}," ++
      s!"\"backend\":{jsonEscape out.backend},\"model_override\":{modOvJson},\"model_effort\":{effJson}," ++
      s!"\"authority_mode\":\"readonly\",\"working_directory\":{jsonEscape out.workingDirectory},\"remote_node_id\":{rnJson}," ++
      s!"\"placement_kind\":{jsonEscape out.placementKind}{projField},\"created_at\":{jsonEscape nowIso},\"updated_at\":{jsonEscape nowIso},\"state_revision\":1,\"tags\":{effTagsJson}}"
    match ← recordOrReplayIdempotency st.store idemScope idemKey 201 body nowIso with
    | .ok rec => return (rec.statusCode, rec.bodyJson)
    | .error e =>
      cleanupUnbornBtw
      return (500, s!"\{\"error\":{jsonEscape e}}")

/-- Launch a live warm harness turn when `spawn_harness: true` is supplied by an authorized admin/legacy caller on a managed mission. -/
private def maybeSpawnWarmHarnessTurn
    (st : CoreAppState)
    (caller : CallerPrincipal)
    (placementKind : String)
    (missionId harness cwd prompt model effort permMode : String)
    (worktreeMode : String := "")
    (appendUserEvent : Bool := true) (admittedGeneration? : Option UInt64 := none) : IO (Option String) := do
  if !(caller.isLegacyUnscoped || caller.role == "admin") then return none
  if placementKind != "managed" && placementKind != "local" then return none
  let mut sid? : Option String := none
  if let .ok sRows ← execParamQuery st.store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[missionId] then
    if sRows.size > 1 then
      let s := (cell sRows[1]! 0).trimAscii.toString
      if !s.isEmpty then sid? := some s
  match ← launchLocalCoreMissionTurn st missionId harness cwd prompt model effort permMode sid? worktreeMode appendUserEvent (admittedGeneration? := admittedGeneration?) with
  | .ok dir => return some dir
  | .error err =>
    if st.warmMgr?.isSome then
      let ts := formatEpochIso8601Utc (← coreEpochSec)
      let errPl := renderCompact (.obj #[("message", .str err)])
      discard <| appendMissionEvent st.store missionId "error" errPl ts
    return none

private def missionHistoryRequested (rawTarget : String) : Bool :=
  !(parseQueryParams rawTarget).any (fun p => p.1 == "include_history" && p.2 == "false")

/-- The caller has authorized the mission. Read only the terminal reference
    for this exact revision. An empty page cannot advance prior coverage.
    On a first tail query, start at the actual tail boundary, never at zero
    when older pages were omitted. The spine is a different projection. -/
def answerRecoveryJson (store : CoreStore) (mid detail : String)
    (since? : Option UInt64) (pg : MissionEventsPage) : IO String := do
  let .ok doc := OrbBin.Json.parse detail | return "null"
  let some generation := doc.fieldNat? "run_generation" | return "null"
  let some revision := doc.fieldNat? "state_revision" | return "null"
  if since?.isNone && pg.hasMore && pg.nextCursor.getD 0 == 0 then return "null"
  let after := since?.getD (if pg.hasMore then (pg.nextCursor.getD 1) - 1 else 0)
  let through := pg.pageMaxSeq.getD after
  if through < after || after > pg.maxSeq then return "null"
  let .ok rows ← execParamQuery store.missionsDb (include_str "answer_recovery.sql")
      #[mid, toString generation, toString revision, toString through, toString after]
    | return "null"
  return ((rows[1]?).bind (·[0]?)).getD "null"

/-- Handle warm harness control, events, checkpoints, worktree, and permission routes. -/
private def dispatchMissionControlAndGitRoutes?
    (st : CoreAppState)
    (req : HttpRequest)
    (rawTarget cleanPath : String)
    (caller : CallerPrincipal)
    (reqOrigin? : Option String)
    (nowEpochSec : UInt64) : IO (Option (Except ByteArray CoreHttpResponse)) := do
  let mkJson (code : Nat) (bodyStr : String) : CoreHttpResponse :=
    jsonResponse code bodyStr #[] reqOrigin?
  let mkJsonHdr (code : Nat) (bodyStr : String) (hdrs : Array (String × String)) : CoreHttpResponse :=
    jsonResponse code bodyStr hdrs reqOrigin?

  if req.method == "GET" then
    if let some params := matchRoutePattern? "/api/control/missions/:id/current-bubble" rawTarget then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (code, body) ← authorizeMissionOp st caller mid false then
        return some (.ok (mkJson code body))
      let presence := ((parseQueryParams rawTarget).find? (fun p => p.1 == "presence")).map Prod.snd == some "1"
      let .ok rows ← execParamQuery st.store.missionsDb (include_str "current_bubble.sql")
          #[mid, if caller.isLegacyUnscoped then "1" else "0", caller.userId, if presence then "1" else "0"]
        | return some (.ok (mkJson 500 "{\"error\":\"projection_failed\"}"))
      let some r := rows[1]? | return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
      let content := r[2]?.getD ""
      let text := if content.length > 65536 then (content.take 65536).toString ++ "…" else content
      let body := renderCompact (.obj #[("id", .str mid), ("title", .str (r[0]?.getD "")),
        ("status", .str (r[1]?.getD "")), ("text", .str text)])
      return some (.ok (mkJsonHdr 200 body #[("Cache-Control", "no-store")]))

  if let some params := matchRoutePattern? "/api/control/missions/:id/events" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
      let qParams := parseQueryParams rawTarget
      let limNat := ((qParams.find? (fun p => p.1 == "limit")).bind (fun p => p.2.toNat?)).getD 200
      let sinceSeq? := ((qParams.find? (fun p => p.1 == "since_seq")).bind (fun p => p.2.toNat?)).map Nat.toUInt64
      let beforeSeq? := ((qParams.find? (fun p => p.1 == "before_seq")).bind (fun p => p.2.toNat?)).map Nat.toUInt64
      let maxPayload? := ((qParams.find? (fun p => p.1 == "max_payload")).bind (fun p => p.2.toNat?))
      let view? := ((qParams.find? (fun p => p.1 == "view")).map Prod.snd) |>.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      let typesRaw := ((qParams.find? (fun p => p.1 == "types")).map Prod.snd).getD ""
      let typesArr :=
        if typesRaw.trimAscii.toString.isEmpty then #[]
        else (typesRaw.splitOn ",").toArray.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      match ← queryMissionEventsPage st.store mid sinceSeq? beforeSeq? limNat typesArr maxPayload? view? with
      | .error e => return some (.ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}"))
      | .ok pg =>
        let mut hdrs : Array (String × String) := #[
          ("X-Orb-Events-Protocol", "1"),
          ("X-Has-More", if pg.hasMore then "true" else "false"),
          ("X-Max-Sequence", s!"{pg.maxSeq}")
        ]
        if let some nc := pg.nextCursor then
          hdrs := hdrs.push ("X-Next-Cursor", s!"{nc}")
        if let some pm := pg.pageMaxSeq then
          hdrs := hdrs.push ("X-Page-Max-Sequence", s!"{pm}")
        return some (.ok (mkJsonHdr 200 pg.eventsJson hdrs))

  if let some params := matchRoutePattern? "/api/control/missions/:id/snapshot" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
      let qParams := parseQueryParams rawTarget
      let prof := ((qParams.find? (fun p => p.1 == "profile")).map Prod.snd |>.getD "presentation").trimAscii.toString
      match ← queryMissionEventsPage st.store mid none none 2 #[] (some 4096) (some "transcript") with
      | .error e => return some (.ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}"))
      | .ok pg =>
        let body := s!"\{\"profile\":{jsonEscape prof},\"revision\":{pg.maxSeq},\"activity\":\"\",\"events\":{pg.eventsJson}}"
        return some (.ok (mkJson 200 body))

  if let some params := matchRoutePattern? "/api/control/missions/:id/open" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
      let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
      let qParams := parseQueryParams rawTarget
      let number := fun (name : String) => (qParams.find? (·.1 == name)).bind (·.2.toNat?)
      let includeHistory := qParams.any (fun pair => pair.1 == "include_history" && #["true","1"].contains pair.2)
      let (stateRevision, head) ← match ← openHead st.store mid with
        | .error err => return some (.ok (mkJson 500 s!"\{\"error\":{jsonEscape err}}"))
        | .ok none => return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
        | .ok (some pair) => pure pair
      if number "since_seq" == some head && number "known_revision" == some stateRevision then
        return some (.ok (mkJson 200 s!"\{\"protocol\":1,\"unchanged\":true,\"max_seq\":{head},\"state_revision\":{stateRevision}}"))
      match ← missionDetailJson st.store mid callerOpt st.bootstrapAdminId includeHistory with
      | .error e => return some (.ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}"))
      | .ok none => return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
      | .ok (some mJson) =>
        let limNat := max 1 (min 500 ((number "limit").getD 200))
        let sinceSeq? := (number "since_seq").map Nat.toUInt64
        let maxPayload := (number "max_payload").getD 256
        let spineLim := (number "spine_limit").getD 80
        let tailTurns? := number "tail_turns"
        let lag := number "tail_on_lag" == some 1 && sinceSeq?.any (fun cursor => head - cursor.toNat > limNat)
        let budget := max 2 (min 131072 ((number "max_tail_bytes").getD 131072))
        let coldBudget := if sinceSeq?.isNone && tailTurns?.isSome then some budget else none
        let minSeq? ←
          match sinceSeq?, tailTurns? with
          | none, some nTurns => queryTailTurnsMinSeq? st.store mid nTurns budget
          | _, _ => pure none
        match ← queryMissionEventsPage st.store mid sinceSeq? none limNat #[] (some maxPayload) none minSeq? coldBudget lag true with
        | .error e => return some (.ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}"))
        | .ok pg =>
          let .ok context ← openContext st.store mid pg.maxSeq
            | return some (.ok (mkJson 500 "{\"error\":\"context_failed\"}"))
          let .ok btw ← activeBtw st.store mid callerOpt
            | return some (.ok (mkJson 500 "{\"error\":\"btw_failed\"}"))
          let gap ← if lag && pg.hasMore then do
              let cursor := sinceSeq?.getD 0
              let boundary := pg.nextCursor.getD 0
              if boundary > cursor + 1 then
                let .ok (bridge, continuation) ← gapSpine st.store mid cursor boundary
                  | return some (.ok (mkJson 500 "{\"error\":\"gap_spine_failed\"}"))
                let extra := (continuation.map fun next => s!"\"gap_spine_has_more\":true,\"gap_spine_next_cursor\":{next},").getD ""
                pure s!"{extra}\"gap_spine\":{bridge},\"gap\":\{\"from_seq\":{cursor + 1},\"to_seq\":{boundary - 1}},"
              else pure ""
            else pure ""
          let queueJson ← match ← listRemoteQueueJson st.store "core" mid with
            | .ok qj => pure qj
            | .error _ => pure "[]"
          let (spineJson, spineHasMore, spineNextCursor?) ←
            if sinceSeq?.isNone && pg.hasMore && spineLim > 0 then
              let remaining := coldBudget.map (fun cap => cap - pg.eventsJson.utf8ByteSize)
              match ← queryMissionEventsPage st.store mid none pg.nextCursor spineLim #[] (some maxPayload) (some "transcript") none remaining with
              | .ok spg => pure (spg.eventsJson, spg.hasMore, spg.nextCursor)
              | .error _ => pure ("[]", false, none)
            else
              pure ("[]", false, none)
          let pmJson := match pg.pageMaxSeq with | some v => s!"{v}" | none => "null"
          -- A lagging client that got every row since its cursor has nothing left to page.
          let ncJson := if lag && gap.isEmpty then pmJson else
            match pg.nextCursor with | some v => s!"{v}" | none => "null"
          let hmJson := if pg.hasMore then "true" else "false"
          let shmJson := if spineHasMore then "true" else "false"
          let sncJson := match spineNextCursor? with | some v => s!"{v}" | none => "null"
          let resetJson :=
            match sinceSeq? with
            | some s => if s > pg.maxSeq then "true" else "false"
            | none => "false"
          let recovery ←
            if qParams.any (fun p => p.1 == "recovery" && p.2 == "1") then do
              let evidence ← answerRecoveryJson st.store mid mJson sinceSeq? pg
              pure (",\"recovery\":" ++ evidence)
            else pure ""
          let bundle :=
            s!"\{\"protocol\":1,\"mission\":{mJson},\"events\":{pg.eventsJson},\"spine\":{spineJson}," ++
            s!"{gap}\"state_revision\":{stateRevision},\"context\":{renderCompact context},\"active_btw\":{renderCompact btw}," ++
            s!"\"queue\":{queueJson},\"max_seq\":{pg.maxSeq},\"has_more\":{hmJson}," ++
            s!"\"spine_has_more\":{shmJson},\"spine_next_cursor\":{sncJson}," ++
            s!"\"next_cursor\":{ncJson},\"page_max_seq\":{pmJson},\"reset\":{resetJson}{recovery}}"
          return some (.ok (mkJson 200 bundle))

  if let some params := matchRoutePattern? "/api/control/missions/:id/tool-calls/:callId" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
      let callId := (params.find? (fun p => p.1 == "callId")).map Prod.snd |>.getD ""
      match ← queryMissionToolCallEventsJson st.store mid callId with
      | .error e => return some (.ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}"))
      | .ok body => return some (.ok (mkJson 200 body))

  if let some params := matchRoutePattern? "/api/control/missions/:id/checkpoints" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
      let some m ← getMission? st.store mid
        | return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
      let safeDir ← match ← resolveConfinedCoreMissionGitDir st m with
        | .ok d => pure d
        | .error (cCode, cBody) => return some (.ok (mkJson cCode cBody))
      match ← OrbBin.GitWorkspace.listCheckpoints safeDir mid with
      | Except.ok cps =>
        let items := cps.map OrbBin.GitWorkspace.CheckpointMeta.toJVal
        return some (.ok (mkJson 200 (renderCompact (.obj #[("checkpoints", .arr items)]))))
      | Except.error err =>
        return some (.ok (mkJson 400 s!"\{\"error\":{jsonEscape err}}"))

  if let some params := matchRoutePattern? "/api/control/missions/:id/checkpoints/diff" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
      let some m ← getMission? st.store mid
        | return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
      let safeDir ← match ← resolveConfinedCoreMissionGitDir st m with
        | .ok d => pure d
        | .error (cCode, cBody) => return some (.ok (mkJson cCode cBody))
      let q := parseQueryParams rawTarget
      let fromRef := (((q.find? (fun p => p.1 == "from_ref")).map Prod.snd).filter (!·.isEmpty)).getD "HEAD"
      let toRef := (((q.find? (fun p => p.1 == "to_ref")).map Prod.snd).filter (!·.isEmpty)).getD "WORKTREE"
      let sinceEpoch? := ((q.find? (fun p => p.1 == "since_epoch")).bind (fun p => p.2.toNat?)).map Nat.toUInt64
      match ← OrbBin.GitWorkspace.diffCheckpoints safeDir fromRef toRef sinceEpoch? with
      | Except.ok rep =>
        return some (.ok (mkJson 200 (renderCompact rep.toJVal)))
      | Except.error err =>
        return some (.ok (mkJson 400 s!"\{\"error\":{jsonEscape err}}"))

  if let some params := matchRoutePattern? "/api/control/missions/:id/checkpoints/restore" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return some (.ok (mkJson cCode cBody))
      let some m ← getMission? st.store mid
        | return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
      let safeDir ← match ← resolveConfinedCoreMissionGitDir st m with
        | .ok d => pure d
        | .error (cCode, cBody) => return some (.ok (mkJson cCode cBody))
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return some (.ok (mkJson 400 "{\"error\":\"invalid_json\"}"))
      let ref := (jv.fieldStr? "ref").getD ""
      let turn? := jv.fieldNat? "turn"
      match ← OrbBin.GitWorkspace.restoreCheckpoint safeDir mid ref turn? with
      | Except.ok outJv =>
        return some (.ok (mkJson 200 (renderCompact outJv)))
      | Except.error err =>
        return some (.ok (mkJson 400 s!"\{\"error\":{jsonEscape err}}"))

  if let some params := matchRoutePattern? "/api/control/missions/:id/worktree" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if !isSafeMissionId mid then
      return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
    if let some (cCode, cBody) := (← authorizeMissionOp st caller mid (req.method != "GET")) then
      return some (.ok (mkJson cCode cBody))
    let some m ← getMission? st.store mid
      | return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
    let safeDir ← match ← resolveConfinedCoreMissionGitDir st m with
      | .ok d => pure d
      | .error (cCode, cBody) => return some (.ok (mkJson cCode cBody))
    let safeRoot ← match ← confineWorkingDirectory st.cfg.workingDir st.cfg.workingDir with
      | .ok r => pure r
      | .error err => return some (.ok (mkJson 400 s!"\{\"error\":{jsonEscape err}}"))
    let otherCwds ← match st.warmMgr? with
      | some mgr => OrbBin.ClaudeControl.activeRunCwdsExcept mgr mid
      | none => pure #[]
    if req.method == "GET" then
      let q := parseQueryParams rawTarget
      let preferWt := ((q.find? (fun p => p.1 == "prefer_worktree")).map Prod.snd) == some "true"
      let wtSt ← OrbBin.GitWorkspace.inspectWorktreeStatus safeDir mid otherCwds preferWt (some safeRoot)
      return some (.ok (mkJson 200 (renderCompact wtSt.toJVal)))
    else if req.method == "POST" then
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let baseBranch? := (jv.fieldStr? "base_branch").filter (!·.isEmpty)
      match ← OrbBin.GitWorkspace.createMissionWorktree safeDir mid baseBranch? (some safeRoot) with
      | Except.ok created =>
        let .ok safeWt ← confineWorkingDirectory st.cfg.workingDir created.worktreePath
          | return some (.ok (mkJson 400 "{\"error\":\"worktree_outside_workspace_root\"}"))
        discard <| execParamQuery st.store.missionsDb
          "UPDATE missions SET working_directory=?2,state_revision=state_revision+1,updated_at=?3 WHERE id=?1;"
          #[mid, safeWt, formatEpochIso8601Utc nowEpochSec]
        return some (.ok (mkJson 201 (renderCompact created.toJVal)))
      | Except.error err =>
        return some (.ok (mkJson 409 s!"\{\"error\":{jsonEscape err}}"))
    else if req.method == "DELETE" then
      let q := parseQueryParams rawTarget
      let force := ((q.find? (fun p => p.1 == "force")).map Prod.snd) == some "true"
      match ← OrbBin.GitWorkspace.removeMissionWorktree safeDir force with
      | Except.ok outJv => return some (.ok (mkJson 200 (renderCompact outJv)))
      | Except.error err => return some (.ok (mkJson 409 s!"\{\"error\":{jsonEscape err}}"))

  if let some params := matchRoutePattern? "/api/control/missions/:id/permission-mode" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return some (.ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}"))
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return some (.ok (mkJson cCode cBody))
      let some _ ← getMission? st.store mid
        | return some (.ok (mkJson 404 "{\"error\":\"mission_not_found\"}"))
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return some (.ok (mkJson 400 "{\"error\":\"invalid_json\"}"))
      let rawMode := (jv.fieldStr? "mode").getD "supervised"
      let parsedMode := OrbBin.ClaudeControl.parsePermissionMode rawMode
      let applied ← match st.warmMgr? with
        | some mgr => OrbBin.ClaudeControl.setSessionPermissionMode mgr mid parsedMode
        | none => pure false
      return some (.ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"mode\":{jsonEscape parsedMode.toUiWire},\"cli_mode\":{jsonEscape parsedMode.toCliWire},\"applied_live\":{if applied then "true" else "false"}}"))

  if req.method == "POST" && cleanPath == "/api/control/tool_result" then
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return some (.ok (mkJson 400 "{\"error\":\"invalid_json\"}"))
    let callId := (jv.fieldStr? "tool_call_id").getD ""
    let toolName := (jv.fieldStr? "name").getD "ui_native_request"
    if callId.startsWith NativeGoalApproval.ticketPrefix then
      let action := (jv.fieldOrNull "result").fieldStr? "action"
      let mid? ← NativeGoalApproval.answer st.store callId caller.userId ((jv.fieldStr? "mission_id").getD "")
        (action.getD "") nowEpochSec
      if let some mid := mid? then
        let pl := renderCompact (.obj #[("tool_call_id",.str callId),("tool_name",.str "ui_native_request"),
          ("result",.obj #[("action",.str (action.getD ""))])])
        discard <| appendMissionEvent st.store mid "tool_result" pl (formatEpochIso8601Utc nowEpochSec)
        if !(← isBroadcastHubBridged st.broadcastHub?) then
          publishControlEvent st.broadcastHub? "tool_result" pl (some mid)
      return some (.ok (mkJson 200 (renderCompact (.obj #[("delivered",.bool mid?.isSome)]))))
    let resultVal := (jv.field? "result").getD (.obj #[("action", .str "accept")])
    if callId.trimAscii.toString.isEmpty then
      return some (.ok (mkJson 400 "{\"error\":\"missing_tool_call_id\"}"))
    let explicitMid? := (jv.fieldStr? "mission_id").filter (!·.isEmpty)
    let mappedMid? ← match explicitMid? with
      | some m => pure (some m)
      | none =>
        match st.pendingControlCallsRef? with
        | some ref =>
          let xs ← ref.get
          pure ((xs.find? (fun p => p.1 == callId)).map Prod.snd)
        | none => pure none
    if let some mid := mappedMid? then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return some (.ok (mkJson cCode cBody))
    let mut delivered := false
    if let (some mgr, some mid) := (st.warmMgr?, mappedMid?) then
      delivered ← OrbBin.ClaudeControl.respondToControlRequest mgr mid callId resultVal
      if delivered then
        if let some ref := st.pendingControlCallsRef? then
          ref.modify fun xs => xs.filter (fun p => p.1 != callId)
        let ts := formatEpochIso8601Utc nowEpochSec
        let pl := renderCompact (.obj #[("tool_call_id", .str callId), ("tool_name", .str toolName), ("result", resultVal)])
        discard <| appendMissionEvent st.store mid "tool_result" pl ts
    return some (.ok (mkJson 200 s!"\{\"delivered\":{if delivered then "true" else "false"}}"))

  return none

/-- Workspace files are agent-written and untrusted: never sniff them into another
    type, and if opened directly an HTML/SVG file loads nothing and runs no script. -/
private def downloadHardeningHeaders (filename : String) : Array (String × String) :=
  let safeName := String.ofList (filename.toList.map fun c =>
    if c == '"' || c == '\\' || c.toNat < 32 || c.toNat == 127 then '_' else c)
  let name := if safeName.trimAscii.toString.isEmpty then "download" else safeName
  #[("Content-Disposition", s!"attachment; filename=\"{name}\""),
    ("X-Content-Type-Options", "nosniff"),
    ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; sandbox")]

private def basenameOfPath (raw : String) : String :=
  let decoded := (percentDecodeStrict raw).getD raw
  (decoded.splitOn "/").filter (!·.isEmpty) |>.getLast?.getD "download"

private def downloadFilename? (method cleanPath rawTarget : String) (body : ByteArray) : Option String :=
  if cleanPath == "/api/fs/download" || cleanPath == "/api/fs/file" then
    let qMap := parseQueryParams rawTarget
    ((qMap.find? (fun p => p.1 == "path")).bind (fun p => percentDecodeStrict p.2)).map basenameOfPath
  else if cleanPath == "/api/file-resources" && (method == "GET" || method == "POST") then
    match OrbBin.Json.parseBytes body with
    | .ok jv =>
      if jv.fieldStr? "action" == some "download" then
        (jv.fieldStr? "path").map basenameOfPath
      else none
    | .error _ => none
  else if method == "GET" && cleanPath.startsWith "/api/projects/" && cleanPath.endsWith "/files" then
    some (basenameOfPath cleanPath)
  else
    none

private def hardenedDownloadResponse (method cleanPath rawTarget : String) (body : ByteArray)
    (status : Nat) (contentType : String) (bytes : ByteArray) (corsOrigin? : Option String) : CoreHttpResponse :=
  let hdrs :=
    if status == 200 || status == 206 then
      match downloadFilename? method cleanPath rawTarget body with
      | some name => downloadHardeningHeaders name
      | none => #[]
    else #[]
  { status := status, contentType := contentType, corsOrigin? := corsOrigin?, extraHdrs := hdrs, body := bytes }

/-- Validate and resolve the host working directory for `/api/workspaces/:id/shell` before
    upgrading the WebSocket (`RUN-06`). Rejects missing workspaces (`404`), container workspaces
    (`501`), and empty/unconfined paths (`400`) instead of silently falling back to `workingDir`. -/
private def resolveWorkspaceShellCwd (st : CoreAppState) (rawWid : String) : IO (Except (Nat × String) String) := do
  let wid := ((percentDecodeStrict rawWid).getD rawWid).trimAscii.toString
  if wid.isEmpty then
    return .error (400, "{\"error\":\"missing_workspace_id\"}")
  let .ok wRows ← execParamQuery st.store.missionsDb
      "SELECT COALESCE(path,''), COALESCE(kind,'host') FROM workspaces WHERE id=?1 LIMIT 1;" #[wid]
    | return .error (500, "{\"error\":\"workspace_lookup_failed\"}")
  if wRows.size ≤ 1 then
    return .error (404, "{\"error\":\"workspace_not_found\"}")
  let wPath := (cell wRows[1]! 0).trimAscii.toString
  let wType := (cell wRows[1]! 1).trimAscii.toString.toLower
  if wType == "container" || (!wType.isEmpty && wType != "host") then
    return .error (501, "{\"error\":\"container_workspace_shell_unsupported\"}")
  if wPath.isEmpty then
    return .error (400, "{\"error\":\"workspace_path_empty\"}")
  match ← confineWorkingDirectory st.cfg.workingDir wPath with
  | .ok safeDir => return .ok safeDir
  | .error err => return .error (400, s!"\{\"error\":{jsonEscape err}}")

/-- Parse a `NativeGoalApproval` decision from either `{"action":"..."}` or MCP `string[][]`
    (`[["accept"]]` / `[["reject"]]`), rejecting unrecognized values instead of defaulting to accept (`MCP-07`). -/
private def parseGoalApprovalAction? (answers : JVal) : Option String :=
  let raw? : Option String :=
    (answers.fieldStr? "action").orElse fun _ =>
      match answers with
      | .arr rows =>
        match rows[0]? with
        | some (JVal.arr opts) => opts[0]?.bind JVal.asStr?
        | some (JVal.str s) => some s
        | _ => none
      | _ => none
  match raw?.map (fun s => s.trimAscii.toString.toLower) with
  | some "accept" | some "approve" | some "allow" | some "yes" => some "accept"
  | some "reject" | some "deny" | some "decline" | some "cancel" | some "no" | some "revise" => some "revise"
  | _ => none

/-- Collect live per-provider health/cooldown/quota hints from Core's routing state for
    `GET /api/resources/overview` so inference pools and Sankey links reflect live Core truth. -/
private def collectResourcesPoolHealthHints
    (st : CoreAppState) (nowEpochSec : UInt64) : IO (Array InferencePoolHealthHint) := do
  let mut hints : Array InferencePoolHealthHint := #[]
  let hps ← loadHydratedProviders st.store st.cfg.workingDir
  let enabledHps := hps.filter (·.enabled)
  let poolSlugsForHp (hp : HydratedProvider) : Array String :=
    if hp.providerType == "custom" then
      let addSafe (acc : Array String) (cand : String) : Array String :=
        if cand.isEmpty || cand == "custom" || (OrbCore.ProxyModelRouting.providerId? cand).isSome || acc.contains cand then
          acc
        else acc.push cand
      let base := #[s!"custom:{hp.id}"]
      let withSlug := addSafe base (providerSlugOf hp.name)
      addSafe withSlug (OrbCore.ProxyModelRouting.customProviderName hp.name)
    else #[hp.providerType]
  let trackedCooldowns ← match st.healthTracker? with
    | some ht => snapshotActiveHealthCooldowns ht nowEpochSec
    | none => pure #[]
  let disabledIds ← match st.healthTracker? with
    | some ht => snapshotDisabledHealthAccountIds ht
    | none => pure #[]
  let rawCooldowns := (← st.proxyCooldownsRef.get) ++ trackedCooldowns
  let usageCached ← match st.providerHub? with
    | some hub => hub.mu.atomically (do return (← get).usageEntries)
    | none => pure #[]
  let isFileAccountHash (s : String) : Bool :=
    s.length == 64 && s.toList.all (fun c => ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f'))
  let hpOwnsExact (hp : HydratedProvider) (acctId : String) : Bool :=
    acctId == hp.id ||
    (!hp.modelPrefix.isEmpty && acctId == hp.modelPrefix) ||
    (hp.providerType == "custom" && acctId == s!"custom:{hp.id}")
  let hpMatchesSharedPool (hp : HydratedProvider) (acctId : String) : Bool :=
    hp.hasOAuth && !hp.hasApiKey &&
    (acctId == s!"cliproxyapi:{hp.providerType}" ||
     (hp.providerType == "antigravity" && acctId.startsWith "cliproxyapi:antigravity:" &&
      !isFileAccountHash (acctId.drop "cliproxyapi:antigravity:".length).toString))
  let enabledSlugsForAccount (acctId : String) : Array String :=
    let exactAll := hps.filter (fun hp => hpOwnsExact hp acctId)
    if !exactAll.isEmpty then
      (exactAll.filter (·.enabled)).foldl (fun acc hp => acc ++ poolSlugsForHp hp) #[]
    else if acctId.startsWith "cliproxyapi:" then
      let sharedAll := hps.filter (fun hp => hpMatchesSharedPool hp acctId)
      if !sharedAll.isEmpty then
        (sharedAll.filter (·.enabled)).foldl (fun acc hp => acc ++ poolSlugsForHp hp) #[]
      else
        let rest := (acctId.drop 12).toString
        let seg := (rest.splitOn ":").headD rest
        let tail := if rest.length > seg.length + 1 then (rest.drop (seg.length + 1)).toString else ""
        if isFileAccountHash tail then #[]
        else
          let typed := hps.filter (fun hp => hp.providerType == seg)
          if typed.isEmpty || typed.any (·.enabled) then #[seg] else #[]
    else
      let seg := (acctId.splitOn ":").headD acctId
      if acctId.startsWith "custom:" then #[acctId] else #[seg]
  for did in disabledIds do
    for slug in enabledSlugsForAccount did do
      hints := hints.push { provider := slug, health := "disabled_by_provider" }
  for cd in rawCooldowns do
    if cd.remainingSecs nowEpochSec > 0 then
      for slug in enabledSlugsForAccount cd.accountId do
        hints := hints.push {
          provider := slug
          health := "cooldown"
          resetAt? := some (formatEpochIso8601Utc cd.untilEpoch)
        }
  if let some ht := st.healthTracker? then
    for hp in enabledHps do
      let slugs := poolSlugsForHp hp
      let recs ← snapshotMatchingHealthRecords ht (matchesProviderHealthKey hps hp)
      for rec in recs do
        if rec.disabledByProvider then
          for slug in slugs do
            hints := hints.push { provider := slug, health := "disabled_by_provider" }
        else if rec.parkedQuota || rec.poisonedSub || rec.transientStreak > 0 || rec.consecutiveTrips > 0 then
          for slug in slugs do
            hints := hints.push { provider := slug, health := "degraded" }
  for u in usageCached do
    if let some hp := enabledHps.find? (fun p => p.id == u.providerId) then
      let opt := u.payload.fieldOrNull "optimize"
      let wins := (opt.fieldArr? "windows").getD #[]
      let pKey? := opt.fieldStr? "primary_window"
      let chosen? := (pKey?.bind fun pk => wins.find? (fun w => w.fieldStr? "key" == some pk)).orElse (fun _ => wins[0]?)
      if let some pct := chosen?.bind (fun w => w.field? "pct_remaining") then
        let reset? := chosen?.bind (fun w => w.fieldStr? "reset_at")
        for slug in poolSlugsForHp hp do
          hints := hints.push {
            provider := slug
            health := "ok"
            quotaPctRemaining? := some pct
            resetAt? := reset?
          }
  return hints

private def handleLocalWakeupsList (st : CoreAppState) (caller : CallerPrincipal) (nowEpochSec : UInt64) (reqOrigin? : Option String := none) : IO CoreHttpResponse := do
  let mkJson (code : Nat) (b : String) : CoreHttpResponse := jsonResponse code b #[] reqOrigin?
  let cellNat (r : Array String) (idx : Nat) : Nat := (cell r idx).trimAscii.toString.toNat?.getD 0
  let scopeAll := caller.role == "admin" || caller.isLegacyUnscoped
  let sql :=
    "SELECT c.id, c.mission_id, COALESCE(c.request_id,''), COALESCE(c.run_generation,1), COALESCE(c.due_epoch,0), " ++
    "COALESCE(c.trigger_kind,'time'), COALESCE(c.reason,''), COALESCE(c.prompt,''), COALESCE(c.job_id,''), " ++
    "COALESCE(m.status,'awaiting_user'), COALESCE(m.run_generation,1), COALESCE(m.backend,''), " ++
    "COALESCE(m.working_directory,''), COALESCE(m.model_override,''), COALESCE(m.model_effort,''), COALESCE(m.session_id,''),COALESCE(c.error,'') " ++
    "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
    "WHERE c.phase=1 AND COALESCE(m.placement_kind,'')='client' " ++
    "AND " ++ OrbCore.Store.githubWatchAllowedSql ++ " " ++
    (if scopeAll then "" else "AND m.owner_user_id=?1 ") ++
    "ORDER BY CASE WHEN c.trigger_kind IN ('child_mission_terminal','durable_job_terminal','job') THEN 0 ELSE 1 END ASC, c.due_epoch ASC, c.id ASC LIMIT 256;"
  let qRes ← execParamQuery st.store.missionsDb sql (if scopeAll then #[] else #[caller.userId])
  match qRes with
  | .error e => return mkJson 500 s!"\{\"error\":{jsonEscape e}}"
  | .ok rows =>
    let mut items : Array JVal := #[]
    for i in [1:rows.size] do
      let r := rows[i]!
      let cid := (cell r 0).trimAscii.toString
      let mid := (cell r 1).trimAscii.toString
      let reqId := (cell r 2).trimAscii.toString
      let cGen := (cellNat r 3).toUInt64
      let dueEp := (cellNat r 4).toUInt64
      let trigKind := (cell r 5).trimAscii.toString
      let reason := cell r 6
      let prompt := cell r 7
      let jobId := (cell r 8).trimAscii.toString
      let mStatus := (cell r 9).trimAscii.toString
      let mGen := (cellNat r 10).toUInt64
      let backend := (cell r 11).trimAscii.toString
      let workDir := (cell r 12).trimAscii.toString
      let modelOv := (cell r 13).trimAscii.toString
      let modelEff := (cell r 14).trimAscii.toString
      let sessionId := (cell r 15).trimAscii.toString
      let isIdle := mStatus == "awaiting_user" || mStatus == "completed" || mStatus == "interrupted"
      let mut triggerDue : Bool := decide (dueEp ≤ nowEpochSec)
      if !triggerDue && !jobId.isEmpty && !(cell r 16).startsWith "launch_retry:" then
        if trigKind == "child_mission_terminal" || trigKind == "child_mission" then
          if let .ok chRes ← execParamQuery st.store.missionsDb
              ("SELECT 1 FROM (SELECT ?1 AS job_id) c WHERE " ++ settledChildContinuationSql "c" ++ " LIMIT 1;") #[jobId] then
            if chRes.size > 1 then triggerDue := true
        else if trigKind == "durable_job_terminal" || trigKind == "job" then
          if let .ok jr1 ← execParamQuery st.store.missionsDb
              "SELECT 1 FROM remote_node_jobs WHERE job_id=?1 AND state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') LIMIT 1;" #[jobId] then
            if jr1.size > 1 then triggerDue := true
          if !triggerDue then
            if let .ok jr2 ← execParamQuery st.store.projectsDb
                "SELECT 1 FROM remote_jobs WHERE job_id=?1 AND state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') LIMIT 1;" #[jobId] then
              if jr2.size > 1 then triggerDue := true
      let isDue := trigKind != "github_pending" && triggerDue && isIdle && cGen == mGen
      let dueAtJv : JVal :=
        if trigKind == "job" || trigKind == "durable_job_terminal" || trigKind == "child_mission_terminal" || trigKind == "github_pending" || dueEp == 0 then .null
        else .str (formatEpochIso8601Utc dueEp)
      let trigUi :=
        if trigKind == "durable_job_terminal" then "job"
        else if trigKind == "child_mission_terminal" then "child_mission"
        else trigKind
      items := items.push (.obj #[
        ("id", .str cid),
        ("mission_id", .str mid),
        ("mission", .str mid),
        ("request_id", .str reqId),
        ("run_generation", JVal.uint64 cGen),
        ("due_epoch", JVal.uint64 dueEp),
        ("due_at", dueAtJv),
        ("trigger", .str trigUi),
        ("trigger_kind", .str trigKind),
        ("reason", .str reason),
        ("prompt", .str prompt),
        ("job_id", .str jobId),
        ("due", .bool isDue),
        ("mission_status", .str mStatus),
        ("backend", .str backend),
        ("working_directory", .str workDir),
        ("model_override", .str modelOv),
        ("model_effort", .str modelEff),
        ("session_id", .str sessionId)
      ])
    return mkJson 200 (renderCompact (.obj #[("items", .arr items)]))

private def handleLocalWakeupClaim (st : CoreAppState) (caller : CallerPrincipal) (cid : String) (nowEpochSec : UInt64) (reqOrigin? : Option String := none) : IO CoreHttpResponse := do
  let mkJson (code : Nat) (b : String) : CoreHttpResponse := jsonResponse code b #[] reqOrigin?
  let cellNat (r : Array String) (idx : Nat) : Nat := (cell r idx).trimAscii.toString.toNat?.getD 0
  let cRows ← execParamQuery st.store.missionsDb
    ("SELECT c.mission_id, COALESCE(c.request_id,''), COALESCE(c.run_generation,1), COALESCE(c.due_epoch,0), " ++
     "COALESCE(c.trigger_kind,'time'), COALESCE(c.prompt,''), COALESCE(c.job_id,''), " ++
     "COALESCE(m.placement_kind,''), COALESCE(m.status,'awaiting_user'), CASE WHEN c.trigger_kind='time' THEN max(0,c.due_epoch-unixepoch(c.created_at)) END " ++
     "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE c.id=?1 LIMIT 1;") #[cid]
  match cRows with
  | .error e => return mkJson 500 s!"\{\"error\":{jsonEscape e}}"
  | .ok rs =>
    if rs.size ≤ 1 then return mkJson 404 "{\"error\":\"continuation_not_found\"}"
    let r := rs[1]!
    let cMid := (cell r 0).trimAscii.toString
    let reqId := (cell r 1).trimAscii.toString
    let cGen := (cellNat r 2).toUInt64
    let dueEp := (cellNat r 3).toUInt64
    let trigKind := (cell r 4).trimAscii.toString
    let rawPrompt := cell r 5
    let jobId := (cell r 6).trimAscii.toString
    let placement := (cell r 7).trimAscii.toString
    let mStatus := (cell r 8).trimAscii.toString
    if let some (cCode, cBody) := (← authorizeMissionOp st caller cMid true) then
      return mkJson cCode cBody
    if placement != "client" then
      return mkJson 409 "{\"error\":\"not_client_mission\"}"
    let nowIso := formatEpochIso8601Utc nowEpochSec
    let isEventTrig := trigKind == "child_mission_terminal" || trigKind == "child_mission" || trigKind == "durable_job_terminal" || trigKind == "job"
    let mut isDue : Bool := decide (dueEp ≤ nowEpochSec)
    if !isDue && isEventTrig && !jobId.isEmpty then
      if trigKind == "child_mission_terminal" || trigKind == "child_mission" then
        if let .ok chRes ← execParamQuery st.store.missionsDb
            ("SELECT 1 FROM (SELECT ?1 AS job_id) c WHERE " ++ settledChildContinuationSql "c" ++ " LIMIT 1;") #[jobId] then
          if chRes.size > 1 then isDue := true
      else
        if let .ok jr1 ← execParamQuery st.store.missionsDb
            "SELECT 1 FROM remote_node_jobs WHERE job_id=?1 AND state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') LIMIT 1;" #[jobId] then
          if jr1.size > 1 then isDue := true
        if !isDue then
          if let .ok jr2 ← execParamQuery st.store.projectsDb
              "SELECT 1 FROM remote_jobs WHERE job_id=?1 AND state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') LIMIT 1;" #[jobId] then
            if jr2.size > 1 then isDue := true
    if !isDue then
      return mkJson 409 "{\"error\":\"continuation_not_due\"}"
    if mStatus == "completed" then
      discard <| execParamQuery st.store.missionsDb
        "UPDATE missions SET status='awaiting_user', terminal_reason='awaiting_wakeup', state_revision=state_revision+1, updated_at=?2 WHERE id=?1 AND status='completed';"
        #[cMid, nowIso]
    if isEventTrig && dueEp > nowEpochSec then
      discard <| execParamQuery st.store.missionsDb
        "UPDATE mission_continuations SET due_epoch=CAST(?2 AS INTEGER) WHERE id=?1 AND phase=1 AND request_id=?3 AND run_generation=CAST(?4 AS INTEGER);"
        #[cid, s!"{nowEpochSec}", reqId, s!"{cGen}"]
    match ← actOnContinuation st.store cid "resume" nowIso nowEpochSec (some (reqId, cGen)) with
    | .ok (.ok _) =>
      let effPrompt :=
        if !rawPrompt.trimAscii.toString.isEmpty then rawPrompt
        else if trigKind == "child_mission_terminal" && !jobId.isEmpty then
          s!"Child mission `{jobId}` has settled. Inspect its result and continue."
        else "Scheduled wakeup triggered. Inspect current status and continue."
      let payload := renderCompact (.obj #[
        ("type", .str "user_message"),
        ("content", .str effPrompt),
        ("source", .str "wakeup"),
        ("metadata", wakeupMetadata trigKind (cell r 9).toNat?),
        ("continuation_id", .str cid)
      ])
      discard <| appendMissionEvent st.store cMid "user_message" payload nowIso
      if !(← isBroadcastHubBridged st.broadcastHub?) then
        publishControlEvent st.broadcastHub? "user_message" payload (some cMid)
      return mkJson 200 (renderCompact (.obj #[
        ("ok", .bool true),
        ("id", .str cid),
        ("mission_id", .str cMid),
        ("prompt", .str effPrompt)
      ]))
    | .ok .superseded => return mkJson 409 "{\"error\":\"continuation_conflict\"}"
    | .error "continuation_not_found" => return mkJson 404 "{\"error\":\"continuation_not_found\"}"
    | .error e => return mkJson 409 s!"\{\"error\":{jsonEscape e}}"

private def handleLocalWakeupDiscard (st : CoreAppState) (caller : CallerPrincipal) (cid : String) (nowEpochSec : UInt64) (reqOrigin? : Option String := none) : IO CoreHttpResponse := do
  let mkJson (code : Nat) (b : String) : CoreHttpResponse := jsonResponse code b #[] reqOrigin?
  let cRows ← execParamQuery st.store.missionsDb
    "SELECT mission_id FROM mission_continuations WHERE id=?1 OR request_id=?1 LIMIT 1;" #[cid]
  let cMid? := match cRows with | .ok rs => (rs[1]?.bind (·[0]?)).filter (fun s : String => !s.isEmpty) | .error _ => none
  match cMid? with
  | none => return mkJson 404 "{\"error\":\"continuation_not_found\"}"
  | some cMid =>
    if let some (cCode, cBody) := (← authorizeMissionOp st caller cMid true) then
      return mkJson cCode cBody
    let actualId ← do
      match ← execParamQuery st.store.missionsDb
          "SELECT id FROM mission_continuations WHERE (id=?1 OR request_id=?1) AND mission_id=?2 LIMIT 1;" #[cid, cMid] with
      | .ok rs => pure ((rs[1]?.bind (·[0]?)).getD cid)
      | .error _ => pure cid
    match ← actOnContinuation st.store actualId "cancel" (formatEpochIso8601Utc nowEpochSec) nowEpochSec with
    | .ok (.ok mid) => return mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape actualId},\"mission_id\":{jsonEscape mid}}"
    | .ok .superseded => return mkJson 409 "{\"error\":\"continuation_conflict\"}"
    | .error "continuation_not_found" => return mkJson 404 "{\"error\":\"continuation_not_found\"}"
    | .error e => return mkJson 409 s!"\{\"error\":{jsonEscape e}}"


/-- `/__fault/v1/*` (`OrbCore.FaultUpstream`, `docs/specs/fault-upstream.md`): served only when
    `ORB_FAULT_UPSTREAM_KEY` is set (dev and tests, never prod) and the caller presents that key.
    `none` when the fault upstream is off, so the path is an ordinary unknown route. -/
def handleFaultUpstream? (key : String) (req : HttpRequest) (cleanPath : String) : IO (Option CoreHttpResponse) := do
  if key.isEmpty || !cleanPath.startsWith "/__fault/v1/" then return none
  let bearer := ((lookupHeaderCI req.headers "authorization").getD "").trimAscii.toString
  let presented :=
    if bearer.startsWith "Bearer " then (bearer.drop 7).toString.trimAscii.toString
    else ((lookupHeaderCI req.headers "x-api-key").getD "").trimAscii.toString
  if !ctEqSlice (ByteSlice.ofString presented) (ByteSlice.ofString key) then
    return some (jsonResponse 401 "{\"error\":{\"message\":\"fault upstream: wrong key\",\"type\":\"authentication_error\"}}")
  if req.method == "GET" && cleanPath.endsWith "/models" then
    return some (jsonResponse 200 OrbCore.FaultUpstream.modelsBody)
  let body := (String.fromUTF8? req.bodySlice.toByteArray).getD ""
  let model := OrbCore.FaultUpstream.bareModel ((((OrbBin.Json.parse body).toOption.getD .null).fieldStr? "model").getD "")
  let callIndex ← faultUpstreamCalls.modifyGet fun calls =>
    let n := ((calls.find? (·.1 == model)).map (·.2)).getD 0
    (n, (calls.filter (·.1 != model)).push (model, n + 1))
  let r := OrbCore.FaultUpstream.reply cleanPath body callIndex
  if r.delayMs > 0 then IO.sleep r.delayMs.toUInt32
  if !r.streamed then
    return some { status := r.status, contentType := r.contentType, extraHdrs := r.headers,
                  body := (String.join r.pieces.toList).toUTF8 }
  return some { status := r.status, contentType := r.contentType, extraHdrs := r.headers, body := ByteArray.empty,
                bodyStream? := some fun emit => do
                  for piece in r.pieces do
                    if !(← emit piece.toUTF8) then return false
                    IO.sleep 50
                  return r.complete }

/-- `handleFaultUpstream?` with the key from `ORB_FAULT_UPSTREAM_KEY`. -/
def faultUpstreamRoute? (req : HttpRequest) (cleanPath : String) : IO (Option CoreHttpResponse) := do
  if !cleanPath.startsWith "/__fault/" then return none
  handleFaultUpstream? ((← IO.getEnv "ORB_FAULT_UPSTREAM_KEY").getD "").trimAscii.toString req cleanPath

/-- Typed errors (`docs/specs/typed-errors.md`): a proxy error body's registered code also rides in
    `error.message` as `[orb:<code>]`, since harnesses report a provider error by its message. -/
def tagProxyErrorResponse (resp : CoreHttpResponse) : CoreHttpResponse :=
  if resp.status < 400 || resp.bodyStream?.isSome then resp
  else match (String.fromUTF8? resp.body).bind OrbCore.ErrorClass.tagErrorBody? with
    | some tagged => { resp with body := tagged.toUTF8 }
    | none => resp

/-- Login grant with a refresh session; one that cannot be stored degrades to a plain 24 h
    sign-in. Kept out of `dispatchCoreRequestRaw`, which is at the compiler's budget. -/
private def loginGrantJson (st : CoreAppState) (u : UserRecord) (client : String) (now : UInt64) : IO String := do
  let refresh? := (← createRefreshSession st.store u client now).toOption
  return sessionGrantJson (effectiveJwtSecret st.cfg) u now refresh?

/-- `change-password` reply: the epoch bump revoked every session of the user; this client
    gets a new access token and refresh credential. -/
private def passwordChangeJson (st : CoreAppState) (u : UserRecord) (client : String) (now : UInt64) : IO String := do
  let refresh? := (← createRefreshSession st.store u client now).toOption
  let exp := now + accessTokenTtlSec
  let tok := mintSessionTokenV2 (effectiveJwtSecret st.cfg) u.id u.role u.sessionEpoch exp
  let rt := match refresh? with
    | some (r, rexp) => s!",\"refresh_token\":{jsonEscape r},\"refresh_expires_at\":{rexp}"
    | none => ""
  return s!"\{\"ok\":true,\"token\":{jsonEscape tok},\"exp\":{exp},\"expires_at\":{exp}{rt}}"

/-- `POST /api/auth/refresh` and `POST /api/auth/logout` (`docs/specs/session-refresh.md`).
    Neither needs a bearer: refresh renews a session whose access token expired (any 401 is
    final), and logout always answers 200 so it reveals nothing. -/
private def sessionAuthRoute? (st : CoreAppState) (req : HttpRequest) (path : String) (now : UInt64) :
    IO (Option (Nat × String)) := do
  unless req.method == "POST" && (path == "/api/auth/refresh" || path == "/api/auth/logout") do return none
  let tape := JsonTape.indexJsonObject req.bodySlice
  let supplied := ((JsonTape.lookupString? tape "refresh_token").getD "").trimAscii.toString
  if path == "/api/auth/logout" then
    revokeRefreshSession st.store supplied now
    return some (200, "{\"ok\":true}")
  match ← rotateRefreshSession st.store supplied now with
  | .error _ => return some (503, "{\"error\":\"refresh_unavailable\"}")
  | .ok (.inr code) => return some (401, s!"\{\"error\":{jsonEscape code}}")
  | .ok (.inl (u, next, nextExp)) =>
    return some (200, sessionGrantJson (effectiveJwtSecret st.cfg) u now (some (next, nextExp)))

private def renderBackendModelsJsonFor (st : CoreAppState) (caller : CallerPrincipal) (rawTarget : String)
    (nowEpochSec : UInt64) (includeAntigravity : Bool) : IO String := do
  let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
  let mkOpt (val lbl desc : String) : String :=
    if desc.isEmpty then
      s!"\{\"value\":{jsonEscape val},\"label\":{jsonEscape lbl}}"
    else
      s!"\{\"value\":{jsonEscape val},\"label\":{jsonEscape lbl},\"description\":{jsonEscape desc}}"
  let claudeModels : Array String := #[
    mkOpt "claude-opus-5-6" "Claude (Subscription) — Claude Opus 5.6" "Complex agentic coding, 1M context",
    mkOpt "claude-opus-5-5" "Claude (Subscription) — Claude Opus 5.5" "Complex agentic coding, always-adaptive thinking, 1M context",
    mkOpt "claude-opus-5" "Claude (Subscription) — Claude Opus 5" "Complex agentic coding, adaptive thinking, 1M context",
    mkOpt "claude-fable-5-2" "Claude (Subscription) — Claude Fable 5.2" "Demanding reasoning and long-horizon agentic work, adaptive thinking (efforts low..max), 1M context",
    mkOpt "claude-mythos-5-2" "Claude (Subscription) — Claude Mythos 5.2" "Mythos-class reasoning and cyber/life-sciences research (requires verified organization access), 1M context",
    mkOpt "claude-sonnet-5-6" "Claude (Subscription) — Claude Sonnet 5.6" "Efficient coding and everyday tasks, 1M context",
    mkOpt "claude-sonnet-5-5" "Claude (Subscription) — Claude Sonnet 5.5" "Sonnet, efficient for routine tasks",
    mkOpt "claude-sonnet-4-6" "Claude (Subscription) — Claude Sonnet 4.6" "Balanced speed and capability",
    mkOpt "claude-haiku-5-5" "Claude (Subscription) — Claude Haiku 5.5" "Latest Haiku, fastest for quick answers"
  ]
  let codexModels : Array String := #[
    mkOpt "gpt-6.2-sol" "OpenAI (Subscription) — GPT-6.2 Sol" "Newest Codex flagship for complex reasoning and coding. Default.",
    mkOpt "gpt-6.1-sol" "OpenAI (Subscription) — GPT-6.1 Sol" "Previous Codex flagship (efforts low..ultra).",
    mkOpt "gpt-6.1-terra" "OpenAI (Subscription) — GPT-6.1 Terra" "GPT-6.1 model with lower cost than Sol (efforts low..ultra).",
    mkOpt "gpt-6.3-astra" "OpenAI (Subscription) — GPT-6.3 Astra" "OpenAI's newest flagship Codex model for the hardest projects (efforts low..max), 1.05M context.",
    mkOpt "gpt-6.2-astra" "OpenAI (Subscription) — GPT-6.2 Astra" "OpenAI's previous flagship Codex model for the hardest projects (efforts low..max), 272K context.",
    mkOpt "gpt-6-astra" "OpenAI (Subscription) — GPT-6 Astra" "OpenAI's GPT-6 flagship in Codex (efforts low..ultra).",
    mkOpt "gpt-6-sol" "OpenAI (Subscription) — GPT-6 Sol" "GPT-6 model for complex reasoning and coding (efforts low..ultra).",
    mkOpt "gpt-6-luna" "OpenAI (Subscription) — GPT-6 Luna" "GPT-6 model optimized for speed and cost (efforts low..max).",
    mkOpt "gpt-5.6" "OpenAI (Subscription) — GPT-5.6" "Flagship GPT-5.6 reasoning and coding model",
    mkOpt "gpt-5.5-codex" "OpenAI (Subscription) — GPT-5.5 Codex" "Codex-optimized coding model"
  ]
  let grokModels : Array String := #[
    mkOpt "grok-4.7" "xAI — Grok 4.7" "Latest flagship Grok model",
    mkOpt "grok-4.7-build-fast" "xAI — Grok 4.7 Build (Fast)" "Faster Grok 4.7 variant for coding agents",
    mkOpt "grok-4.6" "xAI — Grok 4.6" "Previous flagship Grok model",
    mkOpt "grok-build-latest" "xAI — Grok Build (Latest)" "Rolling Grok Build alias"
  ]
  let mut opencodeModels : Array String := #[
    mkOpt "anthropic/claude-opus-5-6" "Anthropic — Claude Opus 5.6" "",
    mkOpt "anthropic/claude-opus-5-5" "Anthropic — Claude Opus 5.5" "",
    mkOpt "anthropic/claude-opus-5" "Anthropic — Claude Opus 5" "",
    mkOpt "anthropic/claude-fable-5-2" "Anthropic — Claude Fable 5.2" "",
    mkOpt "anthropic/claude-mythos-5-2" "Anthropic — Claude Mythos 5.2" "",
    mkOpt "anthropic/claude-sonnet-5-6" "Anthropic — Claude Sonnet 5.6" "",
    mkOpt "anthropic/claude-sonnet-5-5" "Anthropic — Claude Sonnet 5.5" "",
    mkOpt "anthropic/claude-sonnet-4-6" "Anthropic — Claude Sonnet 4.6" "",
    mkOpt "openai/gpt-6.1-sol" "OpenAI — GPT-6.1 Sol" "",
    mkOpt "openai/gpt-6.3-astra" "OpenAI — GPT-6.3 Astra" "",
    mkOpt "openai/gpt-6-astra" "OpenAI — GPT-6 Astra" "",
    mkOpt "xai/grok-4.7" "xAI — Grok 4.7" "",
    mkOpt "muse/muse-wonder-1.0" "Meta Muse — Muse Wonder 1.0" "",
    mkOpt "muse/muse-ember-1.0" "Meta Muse — Muse Ember 1.0" "",
    mkOpt "muse/muse-spark-1.3-contributor" "Meta Muse — Muse Spark 1.3 Contributor" "",
    mkOpt "muse/muse-spark-1.3" "Meta Muse — Muse Spark 1.3" ""
  ]
  let mut seenOpenCode : Array String := #[
    "anthropic/claude-opus-5-6", "anthropic/claude-opus-5-5", "anthropic/claude-opus-5", "anthropic/claude-fable-5-2",
    "anthropic/claude-mythos-5-2", "anthropic/claude-sonnet-5-6", "anthropic/claude-sonnet-5-5", "anthropic/claude-sonnet-4-6",
    "openai/gpt-6.3-astra", "openai/gpt-6.1-sol", "openai/gpt-6-astra", "xai/grok-4.7",
    "muse/muse-wonder-1.0", "muse/muse-ember-1.0", "muse/muse-spark-1.3-contributor", "muse/muse-spark-1.3"
  ]
  let configured ← configuredOpenCodeOptions st.store caller.userId isAdm
  let discovered ← discoveredOpenCodeOptions st.store st.cfg.workingDir caller.userId isAdm
  for opt in configured ++ discovered do
    let val := (opt.fieldStr? "value").getD ""
    if !val.isEmpty && !seenOpenCode.contains val then
      seenOpenCode := seenOpenCode.push val
      opencodeModels := opencodeModels.push (renderCompact opt)
  let pHub ← match st.providerHub? with | some h => pure h | none => newProviderRuntimeHub
  maybeRefreshDiscoveryAsync st.store st.cfg.workingDir pHub
  -- A cold native CLI probe can outlast the 150 ms advisory deadline.
  -- No other harness consults the Antigravity catalog for successor warnings.
  let pairs ← if includeAntigravity then
      nativeCatalogForRequest (← NativeCanary.load) pHub st.store st.cfg.workingDir caller.userId rawTarget isAdm false false
    else pure #[]
  let agyModels := pairs.map fun (mId, mLbl) => mkOpt mId mLbl ""
  let vibeModels : Array String := #[
    mkOpt "mistral/mistral-vibe-cli-latest" "Mistral Vibe" "Native Mistral Vibe CLI"
  ]
  let renderArr (xs : Array String) : String := "[" ++ String.intercalate "," xs.toList ++ "]"
  -- Google AI Ultra plan models, once an account the caller's turns may borrow has a sign-in
  -- for the harness (`GoogleAiPlanAccounts.offers`).
  let plans ← OrbCore.GoogleAiPlanAccounts.load st.store.rootDir
  let planAccounts ← OrbCore.RemoteDispatch.planCandidates st.store st.cfg.workingDir caller.userId
  let planModels := fun (h : String) =>
    if OrbCore.GoogleAiPlanAccounts.offers plans planAccounts h nowEpochSec.toNat then
      (OrbBin.GoogleAiPlan.modelIds h).map fun (id, label) => mkOpt id label googlePlanNotice
    else #[]
  let payload :=
    "{\"backends\":{" ++
    s!"\"claudecode\":{renderArr claudeModels}," ++
    s!"\"codex\":{renderArr codexModels}," ++
    s!"\"grok\":{renderArr grokModels}," ++
    s!"\"pi\":{renderArr (opencodeModels ++ planModels "pi")}," ++
    s!"\"opencode\":{renderArr (opencodeModels ++ planModels "opencode")}," ++
    s!"\"antigravity\":{renderArr agyModels}," ++
    s!"\"vibe\":{renderArr vibeModels}" ++
    "}}"
  return payload

/-- The harness model pickers' catalog for `caller` (`GET /api/providers/backend-models`): per
    harness, the model ids the desktop and Android pickers offer, with the Google AI Ultra plan
    models once an account the caller's turns may borrow has a sign-in for the harness. MCP
    `get_capabilities` returns the same catalog (`mcpModelsCatalog`). -/
def renderBackendModelsJson (st : CoreAppState) (caller : CallerPrincipal) (rawTarget : String)
    (nowEpochSec : UInt64) : IO String :=
  renderBackendModelsJsonFor st caller rawTarget nowEpochSec true

private def projectMcpAccountRow (r : JVal) : JVal :=
  let disabled := (r.fieldBool? "disabled").getD false
  let degraded := (r.fieldBool? "is_degraded").getD false
  let needsSignIn := r.fieldStr? "login_status" == some "needs_reauth"
  JVal.obj #[
    ("account_id", r.fieldOrNull "account_id"), ("provider", r.fieldOrNull "provider_id"),
    ("state", r.fieldOrNull "account_state"),
    ("usable_now", .bool (!disabled && !degraded && !needsSignIn)),
    ("needs_sign_in", .bool needsSignIn),
    ("cooldown_secs_remaining", r.fieldOrNull "cooldown_secs_remaining"),
    ("remaining_quota_pct", r.fieldOrNull "remaining_quota_pct")]

private def loadMcpProjectedAccounts (st : CoreAppState) (userId : String) (isAdmin : Bool) : IO (Array JVal) := do
  let pHub ← match st.providerHub? with | some h => pure h | none => newProviderRuntimeHub
  let health ← dispatchProviderAndAiRoute pHub st.store st.cfg.workingDir st.cfg.port st.pacingTracker?
    st.proxyCooldownsRef "GET" "/api/model-routing/health" "/api/model-routing/health" ByteArray.empty
    userId isAdmin false (healthTracker? := st.healthTracker?)
  let rows : Array JVal := match health with
    | some (200, _, body) =>
      ((String.fromUTF8? body).bind fun t => (OrbBin.Json.parse t).toOption).bind JVal.asArr? |>.getD #[]
    | _ => #[]
  return rows.map projectMcpAccountRow

/-- Authoritative pre-truncation `SUPERSEDED_MODEL` warning resolver for `start_mission` and
    `consult_model`, preserving exact `provider_id` and per-harness catalog scoping across all
    caller-visible provider accounts. -/
def mcpResolveModelWarning
    (st : CoreAppState) (nowEpochSec : UInt64)
    (isConsult : Bool) (backend rawSelected routedModel userId : String) (isAdmin : Bool) :
    IO (Option JVal) := do
  let caller : CallerPrincipal := { userId := userId, username := "", role := if isAdmin then "admin" else "member" }
  let raw ← renderBackendModelsJsonFor st caller "" nowEpochSec (backend == "antigravity")
  let backends := ((OrbBin.Json.parse raw).toOption.getD (.obj #[])).fieldOrNull "backends"
  let some backendOpts := backends.fieldArr? backend
    | return none
  let allAccounts ← loadMcpProjectedAccounts st userId isAdmin
  return OrbCore.ModelLifecycle.supersededWarningForOptions? isConsult backend rawSelected routedModel backendOpts allAccounts

/-- The `models` section of MCP `get_capabilities`: the pickers' catalog for the caller
    (`renderBackendModelsJson`, the same ids the desktop and Android pickers offer) compacted to
    ids per harness (at most `perHarness` each) with each label once, lifecycle annotations
    (`recommended`, `superseded_by`, `generation_status`), plus every provider account
    the caller sees with its live status from the routing health snapshot
    (`GET /api/model-routing/health`). It carries no credential, token or account secret. -/
def mcpModelsCatalog (st : CoreAppState) (userId : String) (isAdmin : Bool) (nowEpochSec : UInt64)
    (perHarness : Nat := 40) (maxAccounts : Nat := 60) : IO JVal := do
  let caller : CallerPrincipal := { userId := userId, username := "", role := if isAdmin then "admin" else "member" }
  let raw ← renderBackendModelsJson st caller "" nowEpochSec
  let backends := ((OrbBin.Json.parse raw).toOption.getD (.obj #[])).fieldOrNull "backends"
  let allAccounts ← loadMcpProjectedAccounts st userId isAdmin
  let accounts := allAccounts.extract 0 maxAccounts
  let mut harnesses : Array (String × JVal) := #[]
  let mut labels : Array (String × JVal) := #[]
  let mut lifecycle : Array (String × JVal) := #[]
  let mut truncated : Array (String × JVal) := #[]
  if let .obj entries := backends then
    for (harness, opts) in entries do
      let all := opts.asArr?.getD #[]
      let recordLifecycle (o : JVal) (id : String) (cur : Array (String × JVal)) : Array (String × JVal) :=
        if cur.any (·.1 == id) then cur
        else
          let sup? := OrbCore.ModelLifecycle.resolveOptionSuccessor? harness o all allAccounts
          let recommended := OrbCore.ModelLifecycle.isRecommended harness id sup? allAccounts
          cur.push (id, OrbCore.ModelLifecycle.lifecycleEntryJson recommended sup?)
      let mut ids : Array JVal := #[]
      for o in all.extract 0 perHarness do
        let id := (o.fieldStr? "value").getD ""
        if id.isEmpty then continue
        ids := ids.push (.str id)
        if !labels.any (·.1 == id) then
          labels := labels.push (id, .str ((o.fieldStr? "label").getD id))
        lifecycle := recordLifecycle o id lifecycle
      if all.size > perHarness then
        truncated := truncated.push (harness, JVal.nat (all.size - perHarness))
      harnesses := harnesses.push (harness, .arr ids)
  return .obj #[
    ("harnesses", .obj harnesses), ("labels", .obj labels), ("lifecycle", .obj lifecycle),
    ("truncated", .obj truncated),
    ("accounts", .arr accounts),
    ("accounts_truncated", JVal.nat (allAccounts.size - min allAccounts.size maxAccounts)),
    ("note", .str "Model ids are exactly what the pickers offer for each harness. Inspect models.lifecycle for recommended, superseded_by and generation_status. An account that is not usable_now is cooling down, out of quota, disabled or needs a new sign-in; turns move to another usable account.")]

private def handleForcedCliSyncRequest (dataRoot : String) (rawBody : ByteArray) : IO String := do
  let bodyJv := (OrbBin.Json.parseBytes rawBody).toOption.getD (.obj #[])
  let clearReq := (bodyJv.fieldBool? "clear").getD false
  let targetNode? := (bodyJv.fieldStr? "node_id").map (·.trimAscii.toString.toLower) |>.filter (!·.isEmpty)
  let reqNodes := ((bodyJv.fieldArr? "nodes").getD #[]).filterMap JVal.asStr?
    |>.map (·.trimAscii.toString.toLower) |>.filter (!·.isEmpty)
  let explicitTargets := match targetNode? with | some n => #[n] ++ reqNodes | none => reqNodes
  let (curAll, curNodes) ← OrbCore.NodeRelease.loadForcedCliSyncNodes dataRoot
  let (nextAll, nextNodes) :=
    if clearReq then
      if explicitTargets.isEmpty then (false, #[])
      else (curAll, curNodes.filter (!explicitTargets.contains ·))
    else if explicitTargets.isEmpty || ((bodyJv.fieldBool? "all").getD false) then
      (true, curNodes)
    else
      (curAll, curNodes ++ explicitTargets)
  OrbCore.NodeRelease.saveForcedCliSyncNodes dataRoot nextAll nextNodes
  let mut triggered : Array String := #[]
  if !clearReq then
    let (rnEnabled, staticNodes) ← loadStaticRemoteNodes
    if rnEnabled then
      let pubUrl := ((← IO.getEnv "SANDBOXED_PUBLIC_URL").getD "").trimAscii.toString
      for sn in staticNodes do
        let snLow := sn.id.trimAscii.toString.toLower
        if nextAll || nextNodes.contains snLow then
          let tok := ((← IO.getEnv sn.tokenEnv).getD "").trimAscii.toString
          if !tok.isEmpty && !sn.baseUrl.isEmpty then
            let pushBody := if pubUrl.isEmpty then JVal.obj #[] else JVal.obj #[("core_url", .str pubUrl)]
            let snBase := (sn.baseUrl.trimAscii.dropEndWhile (· == '/')).toString
            if let .ok (code, _, _) ← OrbBin.HttpClient.sendJsonRequest "POST"
                s!"{snBase}/admin/sync-cli-bundle"
                (some tok) (some pushBody) #[] 5000 then
              if 200 ≤ code && code < 300 then
                triggered := triggered.push sn.id
  return renderCompact (.obj #[
    ("ok", .bool true),
    ("all", .bool nextAll),
    ("nodes", .arr (nextNodes.map .str)),
    ("triggered", .arr (triggered.map .str))
  ])

private def enqueueClientMissionResume
    (st : CoreAppState) (caller : CallerPrincipal) (m : MissionRecord)
    (bodyJv : JVal) (content? : Option String) (selectedSkills : Array SelectedSkill)
    (nowIso : String) (nowEpochSec : UInt64) : IO (Option (String × String)) := do
  if m.status == "active" || m.status == "pending" then return none
  let clientRawPrompt :=
    match content? with
    | some c => c
    | none =>
      if m.status == "interrupted" then
        "Your previous turn was interrupted before it finished. Check what is already done, then continue from there. Do not redo finished work."
      else "Continue."
  let clientDeliv := if selectedSkills.isEmpty then clientRawPrompt else withDirective clientRawPrompt selectedSkills
  if m.status == "paused" then
    discard <| execParamQuery st.store.missionsDb
      "UPDATE missions SET status='awaiting_user', updated_at=?2, state_revision=state_revision+1 WHERE id=?1 AND status='paused';"
      #[m.id, nowIso]
  let defResId ← nextUniqueId st "resume" nowEpochSec
  let resMsgId := ((bodyJv.fieldStr? "client_message_id").filter (!·.trimAscii.toString.isEmpty)).getD defResId
  let resEvPayload :=
    renderCompact (.obj #[("type", .str "user_message"), ("id", .str resMsgId), ("content", .str clientRawPrompt), ("mission_id", .str m.id)])
  if let .ok evSeq ← appendMissionEvent st.store m.id "user_message" resEvPayload nowIso then
    discard <| execParamQuery st.store.missionsDb
      "UPDATE mission_events SET event_id=?3, content=?4 WHERE mission_id=?1 AND seq=?2;"
      #[m.id, toString evSeq, resMsgId, clientRawPrompt]
  if let some tSink := st.telemetrySink? then
    let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
    let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
    observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? m.id clientRawPrompt nowEpochSec
  match ← enqueueStructuredFollowup st.store "core" resMsgId m.id clientDeliv "control_resume" nowIso with
  | .error qErr => return some (resMsgId, qErr)
  | .ok _ => return none

private def handlePreviewProxyRoute?
    (st : CoreAppState)
    (req : HttpRequest)
    (cleanPath rawTarget : String)
    (nowEpochSec : UInt64) : IO (Option CoreHttpResponse) := do
  let some (pid, subpath) := OrbCore.Previews.parsePreviewPath? cleanPath
    | return none
  let some pRec ← OrbCore.Previews.lookupPreviewRecord? st.store pid nowEpochSec
    | return some { status := 404, contentType := "text/plain; charset=utf-8", body := "Preview not found or expired.\n".toUTF8 }
  let rawQ := OrbCore.Previews.rawQueryOfTarget rawTarget
  let qTok? := (OrbCore.Previews.extractQueryParam? rawQ "token").orElse (fun _ => OrbCore.Previews.extractQueryParam? rawQ "p")
  let cookieName := s!"orb_preview_{pid}"
  let cookieTok? := (lookupHeaderCI req.headers "cookie").bind (OrbCore.Previews.parseCookieValue? · cookieName)
  let bearerTok? := extractBearerToken? req.headers nowEpochSec
  if let some qt := qTok? then
    if OrbCore.Previews.verifyPreviewToken qt pRec.tokenHash then
      let remaining : Nat := if pRec.expiresAt > nowEpochSec then (pRec.expiresAt - nowEpochSec).toNat else 60
      let isHttps := ((lookupHeaderCI req.headers "x-forwarded-proto").getD "").toLower == "https"
      let secFlag := if isHttps then "; Secure" else ""
      let setCookie := s!"{cookieName}={qt}; HttpOnly; SameSite=Lax; Path=/previews/{pid}; Max-Age={remaining}{secFlag}"
      let cleanQ := OrbCore.Previews.stripQueryParam (OrbCore.Previews.stripQueryParam rawQ "token") "p"
      let destPath := s!"/previews/{pid}{subpath}" ++ (if cleanQ.isEmpty then "" else "?" ++ cleanQ)
      if req.method == "GET" || req.method == "HEAD" then
        return some {
          status := 302
          contentType := "text/plain; charset=utf-8"
          extraHdrs := #[("Set-Cookie", setCookie), ("Location", destPath), ("Cache-Control", "no-store")]
          body := ByteArray.empty
        }
  let tokenAuthed : Bool :=
    (qTok?.map (OrbCore.Previews.verifyPreviewToken · pRec.tokenHash) |>.getD false) ||
    (cookieTok?.map (OrbCore.Previews.verifyPreviewToken · pRec.tokenHash) |>.getD false) ||
    (bearerTok?.map (OrbCore.Previews.verifyPreviewToken · pRec.tokenHash) |>.getD false)
  let authed ← if tokenAuthed then pure true else do
    match ← resolveCallerPrincipal? st req.headers nowEpochSec with
    | some p => pure (p.role == "admin" || p.isLegacyUnscoped)
    | none => pure false
  if !authed then
    return some {
      status := 401
      contentType := "text/plain; charset=utf-8"
      extraHdrs := #[("X-Robots-Tag", "noindex, nofollow")]
      body := "Unauthorized preview access.\n".toUTF8
    }
  let some mc := st.managedStore?
    | return some { status := 503, contentType := "text/plain; charset=utf-8", body := "Preview backend unavailable.\n".toUTF8 }
  let cleanQ := OrbCore.Previews.stripQueryParam (OrbCore.Previews.stripQueryParam rawQ "token") "p"
  let workerPath := s!"/previews/{pid}/proxy{subpath}" ++ (if cleanQ.isEmpty then "" else "?" ++ cleanQ)
  let mut fwdHdrs : Array (String × String) := #[("X-Forwarded-Prefix", s!"/previews/{pid}")]
  for k in #["content-type", "accept", "accept-language", "x-forwarded-proto", "x-forwarded-host"] do
    if let some v := lookupHeaderCI req.headers k then
      fwdHdrs := fwdHdrs.push (k, v)
  match ← OrbCore.Previews.proxyToRemoteNodeRaw st.relayHub? mc pRec.nodeId req.method workerPath fwdHdrs req.bodySlice.toByteArray 15000 with
  | .error e =>
    return some { status := 502, contentType := "text/plain; charset=utf-8", body := s!"Preview upstream error: {e}\n".toUTF8 }
  | .ok (stCode, ctype, respHdrs, bodyBytes) =>
    let mut outHdrs : Array (String × String) := #[("X-Robots-Tag", "noindex, nofollow")]
    for (k, v) in respHdrs do
      if k.toLower == "location" then
        outHdrs := outHdrs.push (k, OrbCore.Previews.rewriteLocationHeader pid v)
      else
        outHdrs := outHdrs.push (k, v)
    return some { status := stCode, contentType := ctype, extraHdrs := outHdrs, body := bodyBytes }

private def applyMissionStatus
    (st : CoreAppState) (mid nextStatus successorId : String) (nowEpochSec : UInt64)
    (revision? generation? : Option Nat) (target? : Option TransferTarget)
    (job? : Option String := none) : IO (Nat × String) := do
  let transfer := !successorId.isEmpty
  let nowIso := formatEpochIso8601Utc nowEpochSec
  let started ← IO.monoMsNow
  let remoteChecked ← IO.mkRef (none : Option Nat)
  let blockedRef ← IO.mkRef (#[] : Array String)
  -- The missions that block archiving `targetId`: the remote fence names the descendants
  -- that hold live work; a local harness still running names `targetId` itself.
  let fenceArchiveFor (targetId : String) : IO (Array String) := do
    -- Each retained descendant still needs its own native process fence. The
    -- remote query covers the whole retained tree inside this same transaction.
    if !transfer || (← remoteChecked.get).isNone then
      let before ← IO.monoMsNow
      let blockers ← remoteArchiveFenceBlockersUnlocked st.store (if transfer then mid else targetId) transfer
      if transfer then
        remoteChecked.set (some ((← IO.monoMsNow) - before))
      if !blockers.isEmpty then return blockers
    let some mgr := st.warmMgr? | return #[]
    let admitted ← mgr.registration.atomically do
      if (← mgr.stoppingGroupsRef.get).any (·.1 == targetId) then return false
      if (← mgr.activeGroupsRef.get).any (·.1 == targetId) then return false
      if let some (_, entry) := (← mgr.warmProcsRef.get).find? (·.1 == targetId) then
        if !(← entry.aliveRef.get) then return false
        if (← OrbBin.ClaudeControl.getRunState? mgr targetId).any (!·.done) then return false
      mgr.launchGenerations.modify (·.erase targetId)
      return true
    return if admitted then #[] else #[targetId]
  let revoke := fun id => revokeContinuationsUnlocked st.store id nowIso true
  match ← setMissionStatusFromClientCascade st.store mid nextStatus nowIso fenceArchiveFor successorId
      (some blockedRef) revision? generation? target? job? (some revoke) with
  | .ok changedIds =>
    let committed ← IO.monoMsNow
    if !changedIds.isEmpty then
      for changedId in changedIds do
        -- An archived mission must not be woken again by its own reminders.
        if !transfer && nextStatus == "acknowledged" then
          discard <| revokeContinuations st.store changedId nowIso true
        let payload := renderCompact (.obj #[("status", .str nextStatus), ("mission_id", .str changedId)])
        discard <| appendMissionEvent st.store changedId "mission_status_changed" payload nowIso
        if !(← isBroadcastHubBridged st.broadcastHub?) then
          publishControlEvent st.broadcastHub? "mission_status_changed" payload (some changedId)
      discard <| OrbCore.SecretAndApproval.reapPrivilegeLeases st.store nowEpochSec
      -- Transfer commits already invalidate both endpoints in the store.
      -- A plain status change still invalidates the requested view once.
      if !transfer then emitMissionPresentationNotice st.store mid "mission_updated"
    if transfer then
      let remoteMs := (← remoteChecked.get).getD 0
      let doneAt ← IO.monoMsNow
      IO.eprintln s!"[handoff] commit_ms={committed - started} remote_fence_ms={remoteMs} postcommit_ms={doneAt - committed} changed={changedIds.size}"
    return (200, s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"status\":{jsonEscape nextStatus}}")
  | .error "mission_not_found" => return (404, "{\"error\":\"mission_not_found\"}")
  | .error "mission_running" =>
    -- Which missions refused (the mission itself or descendants), so a client can say what to stop.
    let blocked ← blockedRef.get
    let idsJson := "[" ++ String.intercalate "," ((blocked.extract 0 20).toList.map jsonEscape) ++ "]"
    let sourceBlocking := if blocked.contains mid then "true" else "false"
    return (409, (
      "{\"error\":\"mission_running\",\"message\":\"Stop the mission before changing its status.\"," ++
      s!"\"blocking_mission_ids\":{idsJson},\"blocking_count\":{blocked.size},\"source_blocking\":{sourceBlocking}}"))
  | .error "transfer_source_changed" => return (409, "{\"error\":\"transfer_source_changed\"}")
  | .error "transfer_lineage_conflict" => return (409, "{\"error\":\"transfer_lineage_conflict\"}")
  | .error "successor_not_found" => return (404, "{\"error\":\"successor_not_found\"}")
  | .error "successor_owner_mismatch" => return (403, "{\"error\":\"successor_owner_mismatch\"}")
  | .error "successor_not_fork" => return (400, "{\"error\":\"successor_not_fork\"}")
  | .error "successor_changed" => return (409, "{\"error\":\"successor_changed\"}")
  | .error "successor_archived" => return (409, "{\"error\":\"successor_archived\"}")
  | .error e => return (500, s!"\{\"error\":{jsonEscape e}}")

/-- Archiving is a continuation of an already started fork. The only persisted
    inputs are its identity, optimistic fences, selected settings and caller epoch.
    Neither polling nor restart can create a second fork or issue another stop. -/
private def submitHandoff (store : CoreStore) (caller : CallerPrincipal)
    (mid successorId : String) (revision generation : Nat)
    (target? : Option TransferTarget) (now : UInt64) (pollOnly : Bool) : IO (Nat × String) := do
  let db := store.missionsDb
  let unavailable := (503, "{\"error\":\"transfer_store_unavailable\"}")
  let changed := (409, "{\"error\":\"transfer_source_changed\"}")
  let conflict := (409, "{\"error\":\"transfer_lineage_conflict\"}")
  let args := handoffArgs mid successorId caller.userId caller.sessionEpoch revision generation target?
  -- A response lost after COMMIT needs only this exact, current receipt. No new
  -- archive, no transcript or descendant scan, and no stale historical receipt.
  let readReceipt : IO (Option (Nat × String)) := do
    let .ok rows ← execParamQuery db
        ("SELECT m.state_revision,m.run_generation,EXISTS(" ++
         "SELECT 1 FROM mission_handoff_receipts r WHERE r.source_id=m.id AND r.successor_id=d.id " ++
         "AND r.request_revision=?4 AND r.request_generation=?5 AND r.committed_revision=m.state_revision " ++
         "AND r.committed_generation=m.run_generation AND m.status='acknowledged' " ++
         "AND m.superseded_by_mission_id=d.id AND d.parent_mission_id=m.id " ++
         "AND d.status NOT IN ('acknowledged','archived') AND d.superseded_by_mission_id='' " ++
         "AND instr(COALESCE(d.tags,''),'\"fork-of:'||m.id||'\"')>0), " ++
         "d.id<>m.id AND d.parent_mission_id=m.id AND instr(COALESCE(d.tags,''),'\"fork-of:'||m.id||'\"')>0 " ++
         "FROM missions m JOIN missions d ON d.id=?2 AND d.owner_user_id=m.owner_user_id " ++
         "WHERE m.id=?1 AND m.owner_user_id=?3;")
        #[mid, successorId, caller.userId, toString revision, toString generation]
      | return some unavailable
    let some row := rows[1]? | return some changed
    let rev := (cell row 0).toNat?
    let gen := (cell row 1).toNat?
    if cell row 2 == "1" then
      return some (200, renderCompact (.obj #[("ok", .bool true), ("status", .str "acknowledged"),
        ("mission_id", .str mid), ("successor_mission_id", .str successorId),
        ("state_revision", JVal.nat (rev.getD 0)), ("run_generation", JVal.nat (gen.getD 0))]))
    if cell row 3 != "1" then return some (400, "{\"error\":\"successor_not_fork\"}")
    if rev != some revision || gen != some generation then return some changed
    return none
  if let some reply ← readReceipt then return reply
  let pending := (202, renderCompact (.obj #[("ok", .bool true), ("status", .str "pending"),
    ("mission_id", .str mid), ("successor_mission_id", .str successorId), ("retry_after_ms", JVal.nat 750)]))
  let .ok jobs ← execParamQuery db
      ("SELECT id,failure_code,failure_body,successor_id=?2 AND owner_id=?3 AND session_epoch=?4 " ++
       "AND revision=?5 AND generation=?6 AND backend=?7 AND model=?8 AND effort=?9 AS matches_selection,owner_id=?3 AND session_epoch<>?4 " ++
       "FROM mission_handoff_jobs WHERE source_id=?1 AND (failure_code=0 OR matches_selection) " ++
       "ORDER BY matches_selection DESC LIMIT 1;") args
    | return unavailable
  if let some job := jobs[1]? then
    let same := cell job 3 == "1"
    let failure := (cell job 1).toNat?.getD 500
    if same && failure == 0 then return pending
    if pollOnly then return if same then (failure, cell job 2) else conflict
    -- A new selection cannot consume a different selection’s refusal.
    if !same && cell job 4 != "1" then return conflict
    let .ok _ ← execParamQuery db
        ("DELETE FROM mission_handoff_jobs WHERE id=?1 AND owner_id=?2 AND " ++
         "EXISTS(SELECT 1 FROM users WHERE id=?2 AND session_epoch=?3 AND disabled=0) AND " ++
         "(session_epoch<>?3 OR failure_code<>0);")
        #[cell job 0, caller.userId, toString caller.sessionEpoch]
      | return unavailable
    let retryable := failure == 503 || (failure == 409 && (cell job 2).contains "\"mission_running\"")
    if same && !retryable then return (failure, cell job 2)
  if pollOnly then return (← readReceipt).getD (409, "{\"error\":\"transfer_not_submitted\"}")
  let id ← newUuidV4
  let .ok inserted ← execParamQuery db handoffInsertSql
      (args ++ #[id, toString now, toString (now + 300), "0"])
    | return unavailable
  if inserted.size > 1 then return pending
  -- A simultaneous identical request may have won the insert.
  let .ok won ← execParamQuery db
      ("SELECT id FROM mission_handoff_jobs WHERE source_id=?1 AND successor_id=?2 AND owner_id=?3 " ++
       "AND session_epoch=?4 AND revision=?5 AND generation=?6 AND backend=?7 AND model=?8 AND effort=?9;") args
    | return unavailable
  if won.size > 1 then return pending
  -- A worker may have committed and retired the job between the first
  -- receipt read and INSERT. Recheck before reporting a conflict.
  return (← readReceipt).getD conflict

/-- One background owner serializes bounded batches. Restart after the archive
    but before job retirement replays the store's existing handoff receipt. -/
def tickHandoffs (st : CoreAppState) (now : UInt64) : IO Unit := do
  let db := st.store.missionsDb
  let .ok jobs ← execParamQuery db
      ("SELECT id,source_id,successor_id,revision,generation,backend,model,effort,attempts,deadline " ++
       "FROM mission_handoff_jobs WHERE failure_code=0 AND due<=CAST(?1 AS INTEGER) ORDER BY due LIMIT 8;")
      #[toString now]
    | return
  for job in jobs.extract 1 jobs.size do
    let id := cell job 0
    let attempts := (cell job 8).toNat?.getD 5
    let deadline := (cell job 9).toNat?.getD 0
    let optional := fun (i : Nat) => (job[i]?).filter (!·.isEmpty)
    let target? := (optional 5).map fun backend => TransferTarget.mk backend (optional 6) (optional 7)
    let (code, body) ← do
      if now.toNat > deadline || (cell job 3).toNat?.isNone || (cell job 4).toNat?.isNone then
        pure (409, "{\"error\":\"transfer_source_changed\"}")
      else
        try
          applyMissionStatus st (cell job 1) "acknowledged" (cell job 2) now
            (cell job 3).toNat? (cell job 4).toNat? target? (some id)
        catch _ => pure (503, "{\"error\":\"transfer_store_unavailable\"}")
    if code == 200 then
      discard <| execParamQuery db "DELETE FROM mission_handoff_jobs WHERE id=?1;" #[id]
    else if code ≥ 500 && attempts < 5 then
      let delay := 2 ^ attempts + (← IO.monoMsNow) % 3
      discard <| execParamQuery db
        "UPDATE mission_handoff_jobs SET attempts=attempts+1,due=?2 WHERE id=?1;"
        #[id, toString (now.toNat + delay)]
    else
      let msg := if code ≥ 500 then "{\"error\":\"transfer_store_unavailable\"}" else body
      discard <| execParamQuery db
        "UPDATE mission_handoff_jobs SET failure_code=?2,failure_body=?3 WHERE id=?1;"
        #[id, toString code, msg]

-- Keep dispatch in tail-called sections to bound elaboration memory. Only the
-- entry point resolves the caller. Each protected section receives that same caller.
set_option maxHeartbeats 2400000 in
mutual
private def dispatchCoreRequestRaw (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64) : IO (Except ByteArray CoreHttpResponse) := do
  let legacyManagedPrefix := "/api/managed/machines"
  let rawTarget := if req.path == legacyManagedPrefix || req.path.startsWith (legacyManagedPrefix ++ "/") || req.path.startsWith (legacyManagedPrefix ++ "?") then
      "/api/managed-machines" ++ (req.path.drop legacyManagedPrefix.length).toString
    else req.path
  let cleanPath :=
    match rawTarget.splitOn "?" with
    | p :: _ => p
    | [] => "/"
  let reqOrigin? := (lookupHeaderCI req.headers "origin").filter (isAllowedCorsOrigin st.cfg.devMode)
  let mkJson (code : Nat) (bodyStr : String) : CoreHttpResponse :=
    jsonResponse code bodyStr #[] reqOrigin?
  let mkJsonHdr (code : Nat) (bodyStr : String) (hdrs : Array (String × String)) : CoreHttpResponse :=
    jsonResponse code bodyStr hdrs reqOrigin?

  if req.method == "OPTIONS" then
    return .ok { status := 204, corsOrigin? := reqOrigin?, body := ByteArray.empty }

  let queueRefusal (msgId error : String) : CoreHttpResponse :=
    let invalid := error.startsWith "deferred_batch_"
    let reason := if invalid then error else "message_enqueue_failed"
    mkJson (if invalid then 400 else 500) (renderCompact (.obj #[
      ("id", .str msgId), ("error", .str reason), ("message_accepted", .bool false), ("queued", .bool false)]))
  -- A scoped workspace canary must not also enable the separate dedicated-owner APIs.
  if (cleanPath == "/api/native/antigravity/relay-admission" ||
      cleanPath.startsWith "/api/native/antigravity/v1internal:" ||
      cleanPath == "/api/native-owner-enrollments" || cleanPath.startsWith "/api/native-owner-enrollments/") then
    unless (← NativeCanary.load) == .unrestricted do return .ok (mkJson 404 "{}")

  if cleanPath == "/api/native/antigravity/workspace-turn" then
    let denied := mkJson 403 "{\"error\":\"native_shared_workspace_denied\"}"
    unless st.cfg.nativeSubscriptionEnabled && !st.cfg.devMode && req.method == "POST" do return .ok denied
    let some hub := st.providerHub? | return .ok denied
    let some grant := lookupHeaderCI req.headers "x-orb-job-grant" | return .ok denied
    unless grant.startsWith "orb-agy-v1_" do return .ok denied
    let body := req.bodySlice.toByteArray
    if body.size > 4 * 1024 * 1024 then return .ok denied
    let some j := (OrbBin.Json.parseBytes body).toOption | return .ok denied
    let some job := j.fieldStr? "job" | return .ok denied
    let some node := j.fieldStr? "node" | return .ok denied
    let some owner := j.fieldStr? "owner" | return .ok denied
    let some prompt := j.fieldStr? "prompt" | return .ok denied
    let some config ← OrbCore.NativeSharedWorkspace.holderFor? node | return .ok denied
    let (_, fleet) ← loadStaticRemoteNodes
    let some sn := fleet.find? (·.id == node) | return .ok denied
    let .ok url := OrbBin.HttpClient.parseUrl sn.baseUrl | return .ok denied
    if config.remote then
      unless url.isHttps && !AutoPlacement.reserved sn && sn.dedicatedOwner?.isNone do return .ok denied
    else
      unless url.host == "127.0.0.1" do return .ok denied
    let some p ← OrbCore.NativeSharedWorkspace.placement? st.store grant job node owner nowEpochSec
      | return .ok (mkJson 409 "{\"error\":\"native_workspace_not_running\"}")
    let some member ← getUserById? st.store p.owner | return .ok denied
    if let some refusal ← proxySpendDenial? st member (currentUtcDay nowEpochSec) then return .ok (mkJson 429 refusal)
    let some auth ← resolveStaticNodeToken? sn | return .ok denied
    let .ok (200, _, some status) ← OrbBin.HttpClient.sendJsonRequest "GET" (sn.baseUrl ++ "/jobs/" ++ job)
        (some auth) none #[] 3000 131072 | return .ok denied
    unless status.fieldStr? "state" == some "running" && status.fieldStr? "mission_id" == some p.mission &&
        status.fieldStr? "owner_user_id" == some p.owner && status.fieldStr? "exec_unix_user" == some p.unixUser &&
        (status.fieldNat? "exec_uid").getD 0 > 0 do return .ok denied
    let uid := (status.fieldNat? "exec_uid").getD 0
    let fileCall := fun (placed : OrbCore.NativeSharedWorkspace.Placement) (file : JVal) => do
      let request := JVal.obj #[("mission", .str placed.mission), ("owner", .str placed.owner),
        ("unix_user", .str placed.unixUser), ("uid", .nat uid), ("file", file),
        ("grant_sha256", .str (LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes grant.toUTF8)))]
      let .ok (200, _, some reply) ← OrbBin.HttpClient.sendJsonRequest "POST"
          (sn.baseUrl ++ "/jobs/" ++ job ++ "/native-file") (some auth) (some request) #[] 5000 (2*1024*1024)
        | return JVal.null
      return reply
    let goal := config.remote && (← NativeGoalApproval.currentGoal st.store p)
    let delegateCall := fun (placed : OrbCore.NativeSharedWorkspace.Placement) (op : JVal) (holderLive : IO Bool) => do
      let live := do
        unless ← holderLive do return false
        let now ← coreEpochSec
        return (← OrbCore.NativeSharedWorkspace.placement? st.store grant job node owner now) == some p &&
          (← NativeGoalApproval.currentGoal st.store p)
      unless goal && placed == p && (← live) do return JVal.null
      let args := op.fieldOrNull "arguments"
      let now ← coreEpochSec
      match op.fieldStr? "action" with
      | some "catalog" => return NativeGoalApproval.catalogue
      | some "get_mission" => return ← NativeGoalApproval.readChild st.store p args
      | some "ask" =>
        let tool := (op.fieldStr? "tool").getD "start_mission"
        return ← NativeGoalApproval.ask st.store p args now (fun id notice => do
          let payload := renderCompact (.obj #[("tool_call_id",.str id),("tool_name",.str "ui_native_request"),("args",notice)])
          discard <| appendMissionEvent st.store p.mission "tool_call" payload (formatEpochIso8601Utc now)
          if !(← isBroadcastHubBridged st.broadcastHub?) then
            publishControlEvent st.broadcastHub? "tool_call" payload (some p.mission)) live tool
      | some "write_file" =>
        let ticket := (op.fieldStr? "ticket").getD ""
        unless ← NativeGoalApproval.consume st.store p args ticket now "write_file" do return JVal.null
        unless ← live do return JVal.null
        return ← fileCall p (args.setField "action" (.str "write_file"))
      | some "dispatch" =>
        let ticket := (op.fieldStr? "ticket").getD ""
        unless ← NativeGoalApproval.consume st.store p args ticket now do return JVal.null
        let some sup := st.remoteSup? | return JVal.null
        let some mission ← getMission? st.store p.mission | return JVal.null
        let localUrl := s!"http://127.0.0.1:{st.cfg.port}"
        let env ← mintMissionScopedMcpEnv st.store sup p.mission p.owner mission.project localUrl false now
        let some (_,token) := env.find? (fun (k,_) => k == "SANDBOXED_MCP_TOKEN") | return JVal.null
        let key := ((args.fieldStr? "idempotency_key").filter (!·.isEmpty)).getD ticket
        let bound := (args.setField "parent_mission_id" (.str p.mission)).setField "idempotency_key" (.str key)
        unless ← live do return JVal.null
        let .ok (200,_,some reply) ← OrbBin.HttpClient.sendJsonRequest "POST" (localUrl ++ "/api/mcp/call")
          (some token) (some (.obj #[("name",.str "start_mission"),("arguments",bound)])) #[] 20000 262144 | return JVal.null
        return reply
      | _ => return JVal.null
    let stream := OrbCore.NativeSharedWorkspace.pumpTurn st.store hub st.cfg.workingDir grant job node
      owner prompt (j.fieldStr? "conversation") uid config goal fileCall delegateCall
    return .ok {
      status := 200
      contentType := "application/x-ndjson"
      body := ByteArray.empty
      bodyStream? := some stream }

  -- A node may verify a shared account placement without acquiring any
  -- authority to run a profile or extracting the Google login from Core.
  if cleanPath == "/api/native/antigravity/workspace-admission" then
    let denied := mkJson 403 "{\"error\":\"native_shared_workspace_denied\"}"
    unless st.cfg.nativeSubscriptionEnabled && !st.cfg.devMode && req.method == "POST" do return .ok denied
    let some hub := st.providerHub? | return .ok denied
    let some bearer := extractBearerToken? req.headers nowEpochSec | return .ok denied
    let some node ← authenticateStaticNodeToken? bearer | return .ok denied
    let body := req.bodySlice.toByteArray
    if body.size > 4096 then return .ok denied
    let some j := (OrbBin.Json.parseBytes body).toOption | return .ok denied
    let some job := j.fieldStr? "job" | return .ok denied
    let some owner := j.fieldStr? "owner" | return .ok denied
    let some grant := lookupHeaderCI req.headers "x-orb-job-grant" | return .ok denied
    let .ok placement ← OrbCore.NativeSharedWorkspace.authorize st.store hub st.cfg.workingDir grant job node owner
      | return .ok denied
    return .ok (mkJson 200 (renderCompact (.obj #[("mission", .str placement.mission),
      ("job", .str placement.job), ("readonly", .bool placement.readonly),
      ("route_generation", .nat placement.routeGeneration), ("expires", .nat placement.expires)])))

  -- The trusted account relay asks Core on admission and during each stream.
  -- No gateway address, provider credential or reusable relay secret leaves Core here.
  if cleanPath == "/api/native/antigravity/relay-admission" then
    let denied := mkJson 403 "{\"error\":\"relay_denied\"}"
    unless st.cfg.nativeSubscriptionEnabled && !st.cfg.devMode && req.method == "POST" do
      return .ok denied
    let nodeToken := (extractBearerToken? req.headers nowEpochSec).getD ""
    let some node ← authenticateStaticNodeToken? nodeToken | return .ok denied
    let body := req.bodySlice.toByteArray
    if body.size > 4096 then return .ok denied
    let some j := (OrbBin.Json.parseBytes body).toOption | return .ok denied
    let some job := j.fieldStr? "job" | return .ok denied
    let some owner := j.fieldStr? "owner" | return .ok denied
    let some account := j.fieldStr? "account" | return .ok denied
    let some revision := j.fieldUInt64? "revision" | return .ok denied
    let some grant := lookupHeaderCI req.headers "x-orb-job-grant" | return .ok denied
    unless !owner.isEmpty && grant.startsWith "orb-agy-v1_" && j.fieldStr? "node" == some node do return .ok denied
    let (_, nodes) ← loadStaticRemoteNodes
    unless (nodes.find? (fun n => n.id == node)).bind (·.dedicatedOwner?) == some owner do return .ok denied
    let digest := bytesToHexLower (sha256Bytes grant.toUTF8)
    let .ok rows ← execParamQuery st.store.missionsDb
        ("SELECT t.expires_at_epoch,v.generation FROM native_antigravity_grants g " ++
         "JOIN native_job_relay_bindings b USING(token_sha256) JOIN mission_proxy_tokens t USING(token_sha256) " ++
         "JOIN remote_node_jobs j ON g.job_id=j.job_id AND j.node_id=b.node_id " ++
         "JOIN missions m ON m.id=t.mission_id AND m.id=j.mission_id AND m.owner_user_id=t.owner_user_id " ++
         "JOIN users u ON u.id=m.owner_user_id AND u.disabled=0 " ++
         "JOIN native_owner_enrollments e ON e.node_id=j.node_id AND e.owner_id=u.id AND e.account_id=g.account_id " ++
         "JOIN ai_providers p ON p.id=e.account_id AND p.enabled=1 AND p.provider_type='antigravity' AND p.created_by_user_id=u.id " ++
         "JOIN account_vpn_routes v ON v.account_id=e.account_id AND length(v.country)=2 AND v.generation>0 " ++
         "LEFT JOIN user_provider_prefs f ON f.user_id=u.id AND f.provider_id=p.id " ++
         "WHERE t.token_sha256=?1 AND j.job_id=?2 AND j.node_id=?3 AND u.id=?4 AND e.account_id=?5 " ++
         "AND e.revision=b.enrollment_revision AND v.generation=b.route_generation AND e.revision=CAST(?6 AS INTEGER) AND t.revoked=0 AND t.expires_at_epoch>CAST(?7 AS INTEGER) " ++
         "AND j.state='running' AND m.placement_job_id=j.job_id AND m.backend='antigravity' AND m.status='active' AND COALESCE(f.enabled,1)=1;")
        #[digest,job,node,owner,account,toString revision,toString nowEpochSec] | return .ok denied
    let some row := rows[1]? | return .ok denied
    return .ok (mkJson 200 (renderCompact (.obj #[("expires", .str (cell row 0)), ("route_generation", .str (cell row 1))])))

  if cleanPath.startsWith "/api/native/antigravity/v1internal:" then
    unless st.cfg.nativeSubscriptionEnabled && !st.cfg.devMode do return .ok (mkJson 404 "{}")
    return .ok (← handleNativeAntigravity st req rawTarget nowEpochSec)

  -- The machine that ran a Google AI Ultra plan turn saves the sign-in its harness refreshed,
  -- authorised by the turn's lease token alone (`GoogleAiPlanAccounts.handleTurnLogin`).
  if cleanPath == "/api/google-ai-plan/turn-login" && (req.method == "PUT" || req.method == "POST") then
    let body := req.bodySlice.toByteArray
    if body.size > 262144 then return .ok (mkJson 413 "{\"error\":\"too_large\"}")
    let jv := (OrbBin.Json.parseBytes body).toOption.getD (.obj #[])
    let token := ((lookupHeaderCI req.headers "x-orb-plan-lease").orElse (fun _ => jv.fieldStr? "lease")).getD ""
    let (code, out) ← OrbCore.GoogleAiPlanAccounts.handleTurnLogin st.store.rootDir token.trimAscii.toString jv nowEpochSec.toNat
    return .ok (mkJson code (renderCompact out))

  -- 1. Public Health Endpoint (`GET /api/health`)
  if req.method == "GET" && cleanPath == "/api/health" then
    let multiDb ← hasMultipleActiveUsers st.store
    -- `ORB_BUILD_SHA` is set by the deploy step, so a caller can tell which commit a service runs.
    -- `ORB_BUILD_TIME` (commit epoch seconds) and `ORB_BUILD_COMMITS` let clients tell how far
    -- behind their own build is (docs/specs/version-skew.md); emitted only when numeric.
    let buildSha := ((← IO.getEnv "ORB_BUILD_SHA").getD "").trimAscii.toString
    let rawBuildTime := ((← IO.getEnv "ORB_BUILD_TIME").getD "").trimAscii.toString
    let rawBuildCommits := ((← IO.getEnv "ORB_BUILD_COMMITS").getD "").trimAscii.toString
    let buildTime := if rawBuildTime.toNat?.isSome then rawBuildTime else ""
    let buildCommits := if rawBuildCommits.toNat?.isSome then rawBuildCommits else ""
    -- `?client_build=<sha>`: how many commits that build is behind this one, from the
    -- first-parent history `orb-deploy` writes (`ORB_BUILD_HISTORY`), for clients that do not
    -- know their own commit count (a `github:` flake input has none).
    let clientBuild := ((((rawTarget.splitOn "?")[1]?.getD "").splitOn "&").findSome? fun kv =>
      match kv.splitOn "=" with
      | ["client_build", v] => some v.toLower
      | _ => none).getD ""
    let behind? ← if clientBuild.length < 7 || clientBuild.length > 40 ||
        !clientBuild.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')) then pure none
      else do
        let path := ((← IO.getEnv "ORB_BUILD_HISTORY").getD "").trimAscii.toString
        if path.isEmpty then pure none
        else match ← (IO.FS.readFile path).toBaseIO with
          | .error _ => pure none
          | .ok raw => pure (commitsBehindInHistory raw clientBuild)
    -- Public health has no principal: never disclose the owner-only Library remote.
    let health := renderHealthJson { st.cfg with libraryRemote := "" } multiDb
    let body :=
      if buildSha.isEmpty || !health.endsWith "}" then health
      else
        (health.dropEnd 1).toString ++ s!",\"build\":{jsonEscape buildSha}"
          ++ (if buildTime.isEmpty then "" else s!",\"build_time\":{buildTime}")
          ++ (if buildCommits.isEmpty then "" else s!",\"build_commits\":{buildCommits}")
          ++ (match behind? with | some n => s!",\"client_commits_behind\":{n}" | none => "") ++ "}"
    return .ok (mkJsonHdr 200 body #[("Cache-Control", "private, max-age=5")])

  -- This capability authenticates only a dev grant, never a production API
  -- session. The response contains no JWT secret, user, mission, or lease token.
  if req.method == "POST" && cleanPath == "/api/dev-operator/verify" then
    let token := (extractBearerToken? req.headers nowEpochSec).getD ""
    unless token.startsWith OrbCore.DevOperator.tokenPrefix do
      return .ok (mkJson 401 "{\"error\":\"dev_grant_required\"}")
    let raw := (token.drop OrbCore.DevOperator.tokenPrefix.length).toString
    let some lease ← OrbCore.DevOperator.activeLease? st.store raw nowEpochSec
      | return .ok (mkJson 401 "{\"error\":\"dev_grant_invalid\"}")
    let bunker ← match st.bunkerStateRef? with | some ref => ref.get | none => pure 0
    unless bunker == 0 do return .ok (mkJson 403 "{\"error\":\"bunker_active\"}")
    return .ok (mkJson 200 (renderCompact (.obj #[("active", .bool true),
      ("expires_at", JVal.uint64 lease.expiresAtEpoch)])))

  -- Refuse host operations and independent credential minting before any early
  -- dispatcher (including WebSocket upgrades and MCP session creation).
  if (extractBearerToken? req.headers nowEpochSec).any (·.startsWith OrbCore.DevOperator.tokenPrefix) &&
      OrbCore.DevOperator.restrictedPath cleanPath then
    return .ok (mkJson 403 "{\"error\":\"dev_operator_scope_required\"}")

  -- `orb-privd` on a node checks a MacBook tether lease. It has no admin bearer: the lease token
  -- and its mission id are the proof (see `OrbCore.MacTether.verifyLeaseHttp`).
  if req.method == "POST" && cleanPath == "/api/mac-tether/verify-lease" then
    let leaseBunker ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
    let (vCode, vBody) ← verifyLeaseHttp st.store leaseBunker req.bodySlice.toByteArray nowEpochSec
    return .ok (mkJson vCode vBody)

  if req.method == "POST" && cleanPath == "/api/mac-tether/revoke-desktop-lease" then
    let (code, body) ← revokeDesktopLeaseHttp st.store st.macTether? req.bodySlice.toByteArray nowEpochSec
    return .ok (mkJson code body)

  if req.method == "POST" && cleanPath == "/api/auth/login" then
    let tape := JsonTape.indexJsonObject req.bodySlice
    let user? := JsonTape.lookupString? tape "username"
    let supplied := (JsonTape.lookupString? tape "password").getD ""
    let client := (JsonTape.lookupString? tape "client").getD ""
    let dbUser? ←
      match user?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
      | some uname => getUserByUsername? st.store uname
      -- Password-only login selects an account before password verification;
      -- an unknown explicit username never falls back to this account.
      | none => getBootstrapAdmin? st.store
    let settingsPwdOk ← do
      let isAdmName := match user? with | none => true | some s => s.trimAscii.isEmpty || s.trimAscii.toString == "admin"
      if isAdmName then verifySettingsPasswordHash st.store.rootDir supplied else pure false
    if let some u := dbUser? then
      if u.disabled then
        return .ok (mkJson 401 "{\"error\":\"account_disabled\"}")
      let hasAuthoritativeHash :=
        !u.passwordHash.trimAscii.isEmpty && u.passwordHash.trimAscii.toString != "dev-mode-placeholder"
      if hasAuthoritativeHash then
        if (← verifyPasswordPbkdf2 supplied u.passwordHash) || st.cfg.devMode then
          return .ok (mkJson 200 (← loginGrantJson st u client nowEpochSec))
        return .ok (mkJson 401 "{\"error\":\"invalid_credentials\"}")
      if !verifyLoginCredentials st.cfg (some u.username) supplied && !settingsPwdOk then
        return .ok (mkJson 401 "{\"error\":\"invalid_credentials\"}")
      if !st.cfg.devMode && !supplied.isEmpty then
        if let .ok migratedHash ← (hashPasswordPbkdf2 supplied).toBaseIO then
          discard <| execParamQuery st.store.missionsDb
            "UPDATE users SET password_hash=?2 WHERE id=?1 AND (password_hash='' OR password_hash='dev-mode-placeholder');"
            #[u.id, migratedHash]
      return .ok (mkJson 200 (← loginGrantJson st u client nowEpochSec))
    else
      return .ok (mkJson 401 "{\"error\":\"invalid_credentials\"}")

  if let some (code, body) ← sessionAuthRoute? st req cleanPath nowEpochSec then
    return .ok (mkJson code body)

  -- 3. WebSocket Upgrade Endpoints (`/api/console/ws`, `/api/monitoring/ws`, `/api/desktop/stream`, `/api/workspaces/:id/shell`)
  if req.method == "GET" && isWsUpgradePath cleanPath rawTarget then
    if !authenticateConsoleWsUpgrade st.cfg req.headers nowEpochSec then
      return .ok (mkJson 401 "{\"error\":\"unauthorized_websocket\"}")
    let some wsCaller ← resolveCallerPrincipal? st req.headers nowEpochSec (allowWsSubproto := true)
      | return .ok (mkJson 401 "{\"error\":\"unauthorized_websocket\"}")
    if (cleanPath == "/api/console/ws" || cleanPath == "/api/monitoring/ws" || cleanPath == "/api/desktop/stream" ||
        (matchRoutePattern? "/api/workspaces/:id/shell" rawTarget).isSome) &&
       !wsCaller.isLegacyUnscoped && wsCaller.role != "admin" then
      return .ok (mkJson 403 "{\"error\":\"admin_required\"}")
    -- `/api/control/sync`, `/api/console/ws`, `/api/workspaces/:id/shell`, and `/api/monitoring/ws`
    -- are live endpoint-specific WebSocket transports (`RUN-06`). `/api/desktop/stream` has no
    -- Core compositor frame producer yet and fails closed with `501 Not Implemented`.
    if cleanPath == "/api/desktop/stream" then
      return .ok (mkJson 501 "{\"error\":\"desktop_stream_not_implemented\",\"supported\":[\"/api/control/sync\",\"/api/console/ws\",\"/api/workspaces/:id/shell\",\"/api/monitoring/ws\"]}")
    if cleanPath == "/api/control/account-vpn-relay" then
      if st.vpnRelayPort?.isNone then
        return .ok (mkJson 503 "{\"error\":\"antigravity_vpn_relay_unconfigured\"}")
      if let some cntRef := st.vpnRelayWsCountsRef? then
        let uid := if wsCaller.userId.isEmpty then "__legacy__" else wsCaller.userId
        let cur := ((← cntRef.get).find? (fun (k, _) => k == uid) |>.map Prod.snd).getD 0
        if cur ≥ 24 then
          return .ok (mkJson 429 "{\"error\":\"too_many_vpn_relay_connections\"}")
    if let some wsParams := matchRoutePattern? "/api/workspaces/:id/shell" rawTarget then
      let rawWid := (wsParams.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      match ← resolveWorkspaceShellCwd st rawWid with
      | .ok _ => pure ()
      | .error (errCode, errBody) => return .ok (mkJson errCode errBody)
    let negProto? := negotiateWsSubprotocol? req.headers
    match buildWebSocketUpgradeResponse? req negProto? with
    | some raw101 => return .error raw101
    | none => return .ok (mkJson 400 "{\"error\":\"invalid_websocket_upgrade\"}")

  -- Fault-injection upstream for dev canaries and tests (off unless `ORB_FAULT_UPSTREAM_KEY` is set).
  if let some faultResp ← faultUpstreamRoute? req cleanPath then
    return .ok faultResp

  -- 3b. Managed Mission Preview Reverse Proxy (`/previews/<id>` and `/previews/<id>/*`)
  if cleanPath.startsWith "/previews/" then
    if let some previewResp ← handlePreviewProxyRoute? st req cleanPath rawTarget nowEpochSec then
      return .ok previewResp

  -- 4. Authenticated `/v1/*` LLM Proxy (`mission_proxy_token`, `SANDBOXED_PROXY_SECRET`, or Core Bearer Auth, `SM-21`)
  if cleanPath.startsWith "/v1/" then
    if !(← authenticateProxyRequest st req.headers nowEpochSec) then
      return .ok (mkJson 401 "{\"error\":\"unauthorized_proxy\"}")
    return .ok (tagProxyErrorResponse (← handleProxyRequest st req cleanPath reqOrigin? nowEpochSec))

  -- 5. Privilege Broker Verification & Audit Log (`POST /api/privilege-access/verify-and-log`)
  if req.method == "POST" && cleanPath == "/api/privilege-access/verify-and-log" then
    -- Two callers: an admin (or legacy unscoped) principal, or `orb-privd` on a static fleet node
    -- presenting that node's own token. A node holds no admin bearer; its token proves which node
    -- asks, the lease proves what was approved. Managed machines never authenticate here.
    let privCaller? ← resolveCallerPrincipal? st req.headers nowEpochSec
    let privNode? : Option String ← match privCaller? with
      | some _ => pure none
      | none =>
        match extractBearerToken? req.headers nowEpochSec with
        | none => pure none
        | some tok =>
          -- An id that reads as a wildcard or as "self" could match leases it does not own.
          let node? ← authenticateStaticNodeToken? tok
          pure (node?.filter fun n => n == normalizeTargetHost n && n != "self" && n != "all")
    match privCaller?, privNode? with
    | none, none =>
      return .ok (mkJson 401 "{\"allow_exec\":false,\"allowed\":false,\"error\":\"unauthorized\"}")
    | some privCaller, _ =>
      if !privCaller.isLegacyUnscoped && privCaller.role != "admin" then
        return .ok (mkJson 403 "{\"allow_exec\":false,\"allowed\":false,\"error\":\"admin_required\"}")
    | none, some _ => pure ()
    let bodyStr := String.fromUTF8? req.bodySlice.toByteArray |>.getD ""
    let .ok jv := OrbBin.Json.parse bodyStr
      | return .ok (mkJson 400 "{\"allow_exec\":false,\"allowed\":false,\"error\":\"invalid_json\"}")
    let missionId := (jv.fieldStr? "mission_id").getD ""
    let leaseTok := (jv.fieldStr? "lease_token").getD ""
    let targetHost := (jv.fieldStr? "target_host").getD ""
    -- For a node caller the authenticated node id is the executing host; the body's claim is ignored.
    let execHost := privNode?.getD ((jv.fieldStr? "executing_host").getD "")
    let auditExecHost := match privNode? with | some n => "node:" ++ n | none => execHost
    let cmdText := (jv.fieldStr? "command").getD ""
    let argv : Array String :=
      match jv.fieldArr? "argv" with
      | some xs => xs.filterMap JVal.asStr?
      | none =>
        let toks := (cmdText.splitOn " ").filter (fun s => !s.isEmpty)
        toks.toArray
    let isPostExecLog := (jv.field? "exit_code").isSome
    if missionId.isEmpty || leaseTok.isEmpty || targetHost.isEmpty then
      return .ok (mkJson 403 "{\"allow_exec\":false,\"allowed\":false,\"error\":\"missing_lease_fields\"}")
    let some lease ← lookupPrivilegeLease? st.store leaseTok
      | do
        discard <| appendPrivilegeAuditLog st.store "" missionId targetHost auditExecHost cmdText false s!"{nowEpochSec}"
        return .ok (mkJson 403 "{\"allow_exec\":false,\"allowed\":false,\"error\":\"unknown_lease\"}")
    let some sRank := OrbBin.PrivdShared.parseGrantScope? lease.scope
      | do
        discard <| appendPrivilegeAuditLog st.store lease.grantId missionId targetHost auditExecHost cmdText false s!"{nowEpochSec}"
        return .ok (mkJson 403 "{\"allow_exec\":false,\"allowed\":false,\"error\":\"unknown_privilege_scope\"}")
    let allowedUnits : Array String :=
      match OrbBin.Json.parse lease.allowedUnitsJson with
      | .ok (.arr us) => us.filterMap JVal.asStr?
      | _ => #[]
    let normLeaseHost := OrbCore.SecretAndApproval.canonicalPrivilegeTargetHost lease.targetHost
    let normReqTarget := OrbCore.SecretAndApproval.canonicalPrivilegeTargetHost targetHost
    let normExecHost  := OrbCore.SecretAndApproval.canonicalPrivilegeTargetHost execHost
    let targetMatches := OrbCore.SecretAndApproval.grantTargetMatches normLeaseHost normReqTarget normExecHost
    let execMatches : Bool :=
      normReqTarget == "self" ||
      normLeaseHost == "all" ||
      normExecHost.isEmpty ||
      normExecHost == normReqTarget ||
      normExecHost == normLeaseHost
    let cmdScopeOk ←
      if isPostExecLog then
        pure true
      else if cmdText == "[update_harness]" then
        pure (sRank ≥ 1)
      else if argv.isEmpty then
        pure false
      else do
        match ← OrbBin.PrivdShared.checkScopeRestrictions lease.scope allowedUnits argv (jv.fieldStr? "cwd") #[] lease.requireForceCmd with
        | .ok _ => pure true
        | .error _ => pure false
    -- A node verifies leases for itself only: the request names it (or "self"), and the lease names
    -- it, is an all-hosts lease, or is a "self" lease whose mission Core places on this node.
    let nodeBound : Bool ← match privNode? with
      | none => pure true
      | some n =>
        let host := OrbCore.SecretAndApproval.canonicalPrivilegeTargetHost n
        if normReqTarget != "self" && normReqTarget != host then pure false
        else if normLeaseHost == "all" || normLeaseHost == host then pure true
        else if normLeaseHost == "self" then
          let placedOn? ← resolveMissionRemoteNode? st.store st.managedStore? lease.missionId
          pure (placedOn? == some n)
        else pure false
    let liveBunker ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
    let bunkerWord := bunkerStep liveBunker 0 0 0 0
    let bunkerState : UInt8 := (bunkerWord &&& 0xFF).toUInt8
    let sameOwner : UInt8 := if lease.missionId == missionId && targetMatches && execMatches && nodeBound then 1 else 0
    let (missionActive, sessionExpiresAt) ←
      OrbCore.SecretAndApproval.privilegeLeaseLiveness st.store lease nowEpochSec
    let leaseLapsed := lease.expiresAtEpoch ≤ nowEpochSec || missionActive == 0 ||
      nowEpochSec ≥ sessionExpiresAt
    if leaseLapsed && !lease.revoked then
      discard <| execParamQuery st.store.missionsDb
        "UPDATE privilege_leases SET revoked=1 WHERE grant_id=?1 AND revoked=0;" #[lease.grantId]
    let privWord := privilegeStep
      sameOwner missionActive
      (if lease.biometricSigned then 1 else 0)
      sRank sRank bunkerState
      (if lease.revoked || leaseLapsed then 1 else 0)
      nowEpochSec lease.expiresAtEpoch sessionExpiresAt
    let rawTgtHash : UInt32 := (hash64Fnv1a normLeaseHost &&& 0xFFFFFFFF).toUInt32
    let tgtHash : UInt32 := if rawTgtHash == 0 then 1 else rawTgtHash
    let execHash : UInt32 :=
      if execMatches then tgtHash
      else
        let h := (hash64Fnv1a (normExecHost ++ ":mismatch") &&& 0xFFFFFFFF).toUInt32
        if h == 0 || h == tgtHash then tgtHash ^^^ 1 else h
    let cmdDigest := hash64Fnv1a (cmdText ++ "\x00" ++ String.intercalate "\x00" argv.toList)
    let principalKind : UInt8 := sRank + 1
    let liveLeaseEp : UInt64 := if lease.leaseEpoch != 0 then lease.leaseEpoch else lease.expiresAtEpoch
    let toctouWord := authToctouExecuteStep principalKind bunkerState
      tgtHash execHash
      liveLeaseEp (if lease.revoked then 0 else liveLeaseEp) nowEpochSec lease.expiresAtEpoch
      cmdDigest cmdDigest
    let allowExec := cmdScopeOk && (privWord &&& 1) == 1 && toctouWord == 257
    if let .error e ← appendPrivilegeAuditLog st.store lease.grantId missionId targetHost auditExecHost cmdText allowExec s!"{nowEpochSec}" then
      return .ok (mkJson 500 s!"\{\"allow_exec\":false,\"allowed\":false,\"bunker_state\":{bunkerState.toNat},\"expires_at\":{lease.expiresAtEpoch},\"lease_epoch\":{if lease.revoked then 0 else liveLeaseEp},\"error\":{jsonEscape e}}")
    if !allowExec then
      let denyReason := if bunkerState != 0 then "bunker_active" else "lease_denied"
      return .ok (mkJson 403 s!"\{\"allow_exec\":false,\"allowed\":false,\"bunker_state\":{bunkerState.toNat},\"expires_at\":{lease.expiresAtEpoch},\"lease_epoch\":{if lease.revoked then 0 else liveLeaseEp},\"error\":{jsonEscape denyReason}}")
    let rfStr := if lease.requireForceCmd then "true" else "false"
    let unitsRaw := if lease.allowedUnitsJson.startsWith "[" then lease.allowedUnitsJson else "[]"
    return .ok (mkJson 200 s!"\{\"allow_exec\":true,\"allowed\":true,\"grant_id\":{jsonEscape lease.grantId},\"scope\":{jsonEscape lease.scope},\"allowed_units\":{unitsRaw},\"require_force_cmd\":{rfStr},\"bunker_state\":{bunkerState.toNat},\"expires_at\":{lease.expiresAtEpoch},\"lease_epoch\":{liveLeaseEp}}")

  -- 5b. Unified Control-Plane MCP Gateway (`/api/mcp/session`, `/api/mcp/external-sessions`, `/api/mcp/renew`, `/api/mcp/capabilities`, `/api/mcp/call`)
  if cleanPath.startsWith "/api/mcp/" then
    let bearerTok? := extractBearerToken? req.headers nowEpochSec
    let rawScopedClaims? := bearerTok?.bind (verifyScopedMcpToken? st.cfg.jwtSecret · nowEpochSec)
    let scopedClaims? ← match rawScopedClaims? with
      | none => pure none
      | some c =>
        match ← execParamQuery st.store.projectsDb
            "SELECT revoked, hard_expires_at, COALESCE(project_scope,''), COALESCE(project_scoped,0) FROM mcp_sessions_v1 WHERE id=?1;" #[c.sessionId] with
        | .ok rs =>
          if rs.size ≤ 1 then
            pure (if c.isExternal then none else some c)
          else
            let rev := ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0
            let hExp := (((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0).toUInt64
            let dbProj := (rs[1]?.bind (·[2]?)).getD ""
            let dbProjScoped := (((rs[1]?.bind (·[3]?)).bind String.toNat?).getD 0) != 0
            if rev != 0 || (hExp > 0 && nowEpochSec ≥ hExp) then pure none
            else
              let liveProj := if dbProjScoped then dbProj else c.project
              pure (some { c with project := liveProj, hardExpiresAt := if hExp > 0 then hExp else c.hardExpiresAt })
        | .error _ => pure none
    let mcpCaller? ← resolveCallerPrincipal? st req.headers nowEpochSec
    let coreAuthed := mcpCaller?.isSome

    if req.method == "POST" && cleanPath == "/api/mcp/external-sessions" then
      let some mcpCaller := mcpCaller?
        | return .ok (mkJson 401 "{\"error\":\"unauthorized_mcp_session\"}")
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let rawRole := (jv.fieldStr? "role").getD "executor"
      let role := normalizeMcpRole rawRole
      if role == "operator" then
        return .ok (mkJson 403 "{\"error\":\"External MCP sessions cannot hold the operator role\"}")
      let bunkerSt ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
      if bunkerSt ≥ 2 then
        return .ok (mkJson 403 "{\"error\":\"Bunker HardLockdown is active; external MCP sessions cannot be minted\"}")
      let ttlDays? := jv.fieldNat? "ttl_days"
      let hardHours? := jv.fieldNat? "hard_ttl_hours"
      if ttlDays?.isSome && hardHours?.isSome then
        return .ok (mkJson 400 "{\"error\":\"Specify either ttl_days or hard_ttl_hours, not both\"}")
      let hours := match hardHours?, ttlDays? with
        | some h, none => h
        | none, some d => d * 24
        | _, _         => 7 * 24
      if hours == 0 || hours > 30 * 24 then
        return .ok (mkJson 400 "{\"error\":\"External session TTL must be between 1 hour and 30 days\"}")
      let proj := ((jv.fieldStr? "project").getD "").trimAscii.toString
      let clientLabel := ((jv.fieldStr? "client_label").getD "local_mcp").trimAscii.toString
      let hostHint := ((jv.fieldStr? "host_hint").getD "").trimAscii.toString
      let sid ← nextMcpSessionUuid st
      let hardExp := nowEpochSec + (hours * 3600).toUInt64
      let rollingExp := min (nowEpochSec + 3600) hardExp
      let claims : McpSessionClaims := {
        sessionId := sid, missionId := "", role := role,
        project := proj, isExternal := true, expiresAt := rollingExp, hardExpiresAt := hardExp
      }
      let scopedTok := mintScopedMcpToken st.cfg.jwtSecret claims
      let insRes ← execParamQuery st.store.projectsDb
        ("INSERT INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind,client_label,host_hint,project_scope,hard_expires_at) " ++
         "VALUES(?1,?2,'',?3,0,'external_session',?4,?5,?6,?7);")
        #[sid, mcpCaller.userId, toString rollingExp, clientLabel, hostHint, proj, toString hardExp]
      if let .error _ := insRes then
        return .ok (mkJson 503 "{\"error\":\"session_store_unavailable\"}")
      let projJson : JVal := if proj.isEmpty then .null else .str proj
      let outJv := JVal.obj #[
        ("token", .str scopedTok),
        ("expires_at", JVal.uint64 rollingExp),
        ("hard_expires_at", JVal.uint64 hardExp),
        ("session_id", .str sid),
        ("role", .str role),
        ("project", projJson),
        ("contract_version", .str OrbBin.McpCatalog.contractVersion)
      ]
      return .ok (mkJson 200 (renderCompact outJv))

    if req.method == "GET" && cleanPath == "/api/mcp/external-sessions" then
      let some mcpCaller := mcpCaller?
        | return .ok (mkJson 401 "{\"error\":\"unauthorized\"}")
      match ← execParamQuery st.store.projectsDb
          ("SELECT id, expires_at, revoked, client_label, host_hint, project_scope, hard_expires_at " ++
           "FROM mcp_sessions_v1 WHERE owner=?1 AND subject_kind='external_session' " ++
           "ORDER BY hard_expires_at DESC LIMIT 200;")
          #[mcpCaller.userId] with
      | .error _ => return .ok (mkJson 503 "{\"error\":\"session_store_unavailable\"}")
      | .ok rs =>
        let mut items : Array JVal := #[]
        for i in [1:rs.size] do
          let r := rs[i]!
          let sid := (r[0]?).getD ""
          let exp := (((r[1]?).bind String.toNat?).getD 0).toUInt64
          let rev := (((r[2]?).bind String.toNat?).getD 0) != 0
          let lbl := (r[3]?).getD ""
          let hh := (r[4]?).getD ""
          let pj := (r[5]?).getD ""
          let hExp := (((r[6]?).bind String.toNat?).getD 0).toUInt64
          let active := !rev && (hExp == 0 || nowEpochSec < hExp)
          items := items.push (.obj #[
            ("session_id", .str sid),
            ("expires_at", JVal.uint64 exp),
            ("hard_expires_at", if hExp > 0 then JVal.uint64 hExp else .null),
            ("revoked", .bool rev),
            ("active", .bool active),
            ("client_label", if lbl.isEmpty then .null else .str lbl),
            ("host_hint", if hh.isEmpty then .null else .str hh),
            ("project", if pj.isEmpty then .null else .str pj)
          ])
        return .ok (mkJson 200 (renderCompact (.obj #[("sessions", .arr items)])))

    if req.method == "DELETE" then
      if let some params := matchRoutePattern? "/api/mcp/external-sessions/:id" cleanPath then
        let some mcpCaller := mcpCaller?
          | return .ok (mkJson 401 "{\"error\":\"unauthorized\"}")
        let sid := ((params.find? (fun (k, _) => k == "id")).map Prod.snd).getD ""
        match ← execParamQuery st.store.projectsDb
            "SELECT 1 FROM mcp_sessions_v1 WHERE id=?1 AND owner=?2 AND subject_kind='external_session';"
            #[sid, mcpCaller.userId] with
        | .error _ => return .ok (mkJson 503 "{\"error\":\"session_store_unavailable\"}")
        | .ok rs =>
          if rs.size ≤ 1 then
            return .ok (mkJson 404 "{\"error\":\"not_found\"}")
          let _ ← execParamQuery st.store.projectsDb
            "UPDATE mcp_sessions_v1 SET revoked=1 WHERE id=?1 AND owner=?2 AND subject_kind='external_session';"
            #[sid, mcpCaller.userId]
          return .ok (mkJson 200 (renderCompact (.obj #[("revoked", .bool true), ("session_id", .str sid)])))

    if req.method == "POST" && cleanPath == "/api/mcp/session" then
      let some mcpCaller := mcpCaller?
        | return .ok (mkJson 401 "{\"error\":\"unauthorized_mcp_session\"}")
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let mid := (jv.fieldStr? "mission_id").getD ""
      if mid.trimAscii.toString.isEmpty then
        return .ok (mkJson 400 "{\"error\":\"missing_mission_id\"}")
      if let some (cCode, cBody) ← authorizeMissionOp st mcpCaller mid false then
        return .ok (mkJson cCode cBody)
      let role := normalizeMcpRole ((jv.fieldStr? "role").getD "executor")
      let proj := (jv.fieldStr? "project").getD ""
      let sid ← nextMcpSessionUuid st
      let exp := nowEpochSec + 3600
      let projScopedFlag := if proj.trimAscii.toString.isEmpty then "0" else "1"
      discard <| execParamQuery st.store.projectsDb
        ("INSERT OR REPLACE INTO mcp_sessions_v1(id,owner,mission_id,expires_at,revoked,subject_kind,client_label,host_hint,project_scope,project_scoped,hard_expires_at) " ++
         "VALUES(?1,?2,?3,?4,0,'mission','', '',?5,?6,?4);")
        #[sid, mcpCaller.userId, mid, toString exp, proj.trimAscii.toString, projScopedFlag]
      let claims : McpSessionClaims := {
        sessionId := sid, missionId := mid, role := role,
        project := proj, isExternal := false, expiresAt := exp
      }
      let scopedTok := mintScopedMcpToken st.cfg.jwtSecret claims
      return .ok (mkJson 200 s!"\{\"token\":{jsonEscape scopedTok},\"session_id\":{jsonEscape sid},\"expires_at\":{exp}}")

    if req.method == "POST" && cleanPath == "/api/mcp/renew" then
      let renewClaims? := bearerTok?.bind (verifyScopedMcpTokenForRenew? st.cfg.jwtSecret · nowEpochSec)
      let some prev := renewClaims?
        | return .ok (mkJson 401 "{\"error\":\"invalid_or_expired_scoped_token\"}")
      if prev.isExternal then
        let bunkerSt ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
        if bunkerSt ≥ 2 then
          return .ok (mkJson 403 "{\"error\":\"Bunker HardLockdown is active; external MCP sessions cannot renew\"}")
      let mut effHardExp := prev.hardExpiresAt
      match ← execParamQuery st.store.projectsDb
          "SELECT revoked, hard_expires_at FROM mcp_sessions_v1 WHERE id=?1;" #[prev.sessionId] with
      | .error _ => return .ok (mkJson 503 "{\"error\":\"session_store_unavailable\"}")
      | .ok rs =>
        if rs.size ≤ 1 then
          if prev.isExternal then
            return .ok (mkJson 401 "{\"error\":\"mcp_session_revoked\"}")
        else
          let rev := ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0
          let dbHard := (((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0).toUInt64
          if dbHard > 0 then effHardExp := dbHard
          if rev != 0 || (effHardExp > 0 && nowEpochSec ≥ effHardExp) then
            return .ok (mkJson 401 "{\"error\":\"mcp_session_revoked_or_expired\"}")
      let rawNextExp := nowEpochSec + 3600
      let nextExp := if effHardExp > 0 then min rawNextExp effHardExp else rawNextExp
      let _ ← execParamQuery st.store.projectsDb
        "UPDATE mcp_sessions_v1 SET expires_at=?2 WHERE id=?1 AND revoked=0;"
        #[prev.sessionId, toString nextExp]
      let renewed : McpSessionClaims := { prev with expiresAt := nextExp, hardExpiresAt := effHardExp }
      let nextTok := mintScopedMcpToken st.cfg.jwtSecret renewed
      return .ok (mkJson 200 s!"\{\"token\":{jsonEscape nextTok},\"session_id\":{jsonEscape renewed.sessionId},\"expires_at\":{nextExp}}")

    let effClaims? : Option McpSessionClaims :=
      match scopedClaims? with
      | some c => some c
      | none =>
        if coreAuthed then
          some {
            sessionId := "00000000-0000-4000-8000-000000000000"
            missionId := ""
            role := "operator"
            project := ""
            isExternal := false
            expiresAt := nowEpochSec + 3600
          }
        else none

    let some activeClaims := effClaims?
      | return .ok (mkJson 401 "{\"error\":\"unauthorized_mcp\"}")

    if req.method == "GET" && cleanPath.startsWith "/api/mcp/requests/secret/" && cleanPath.endsWith "/wait" then
      let routePrefix := "/api/mcp/requests/secret/"
      let rawId := (cleanPath.drop routePrefix.length).dropEnd "/wait".length |>.toString
      let some reqId := parseUuidCanonical? rawId
        | return .ok (mkJson 400 "{\"error\":\"invalid_secret_request_id\"}")
      let timeoutRaw := (parseQueryParams req.path).find? (fun (k, _) => k == "timeout_secs") |>.map Prod.snd
      let timeoutSecs := (timeoutRaw.bind String.toNat?).getD 20 |>.min 25
      let projectSlug := activeClaims.project
      let callerSubject := if activeClaims.isExternal then
        requesterSubject "" ("session:" ++ activeClaims.sessionId)
      else ""
      let onManagedNode ← missionHasManagedPlacement st.store st.managedStore? activeClaims.missionId
      let waited ← mcpSecretWait st.cfg.workingDir st.store.rootDir activeClaims.missionId
        projectSlug reqId callerSubject onManagedNode timeoutSecs nowEpochSec
      return .ok (mkJson 200 (renderCompact waited))

    if req.method == "GET" && cleanPath == "/api/mcp/capabilities" then
      return .ok (mkJson 200 (buildMcpCapabilitiesJson activeClaims))

    if req.method == "POST" && cleanPath == "/api/mcp/desktop-control-credential" then
      let some claims := scopedClaims? | return .ok (mkJson 403 "{\"error\":\"mission_required\"}")
      let some uid ← OrbCore.McpGateway.scopedCallerUserId? st.store claims nowEpochSec
        | return .ok (mkJson 403 "{\"error\":\"owner_required\"}")
      if !(← userIsServerOwner st.store uid) ||
          !OrbBin.McpCatalog.rolePermitsCatalogTool (normalizeMcpRole claims.role) "request_macbook_tether" then
        return .ok (mkJson 403 "{\"error\":\"owner_required\"}")
      let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let bunker ← match st.bunkerStateRef? with | some r => r.get | none => pure 0
      let some token ← desktopControlCredential st.store bunker ((body.fieldStr? "request_id").getD "")
          claims.missionId nowEpochSec
        | return .ok (mkJson 403 "{\"error\":\"desktop_lease_unavailable\"}")
      return .ok { (mkJson 200 (renderCompact (.obj #[("lease_token", .str token)]))) with
        extraHdrs := #[("Cache-Control", "no-store")] }

    if cleanPath == "/api/mcp/call" || cleanPath == "/api/mcp/rpc" then
      let runAuthorizedMcpTool : String → JVal → IO (Nat × String) := fun toolName args => do
        let roleNorm := normalizeMcpRole activeClaims.role
        -- Dashboard bearers are tenant-scoped by mission ownership; the role
        -- catalogue gate targets harness/external sessions that carry a role.
        if (!activeClaims.missionId.isEmpty || activeClaims.isExternal) &&
            !OrbBin.McpCatalog.rolePermitsCatalogTool roleNorm toolName then
          return (200, renderCompact (.obj #[("ok", .bool false), ("error", .obj #[
            ("code", .str "forbidden_tool_role"),
            ("message", .str s!"Tool `{toolName}` is not available to role `{roleNorm}`"),
            ("accepted", .str "no"), ("retryable", .bool false)])]))
        if (mcpCaller?.map (·.isDevOperator)).getD false &&
            (isMemoryToolName toolName || isMacTetherToolName toolName || toolName.startsWith "secret_" || #["request_privileged_access", "list_privileged_access",
              "revoke_privileged_access", "execute_privileged_command", "deploy_sandboxed_sh"].contains toolName) then
          return (403, "{\"error\":\"dev_operator_scope_required\"}")
        -- Personal memory and the owner's laptop belong to the server owner, not to shared tenant state.
        -- Reuse the persisted MCP issuer identity, including shared missions.
        let ownerAllowed : IO Bool := match scopedClaims? with
          | none => pure ((mcpCaller?.map (fun c => !c.disabled && (c.role == "admin" || c.isLegacyUnscoped))).getD false)
          | some claims => do
            let some uid ← OrbCore.McpGateway.scopedCallerUserId? st.store claims nowEpochSec | pure false
            userIsServerOwner st.store uid
        if isMacTetherToolName toolName then
          let denied (code message : String) : Nat × String :=
            (200, renderCompact (.obj #[("ok", .bool false), ("error", .obj #[
              ("code", .str code), ("message", .str message), ("accepted", .str "no"), ("retryable", .bool false)])]))
          unless (← ownerAllowed) do
            return denied "mac_tether_denied" "Administrator required"
          let bunkerSt ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
          match ← executeMacTetherMcpTool st.store st.macTether? (st.managedStore?.map (·.db)) bunkerSt
              (normalizeMcpRole activeClaims.role == "operator") activeClaims.missionId toolName args nowEpochSec with
          | .ok resVal => return (200, renderCompact (.obj #[("ok", .bool true), ("result", resVal)]))
          | .error errMsg => return denied "mac_tether_rejected" errMsg
        if isMemoryToolName toolName then
          unless (← ownerAllowed) do
            return (200, "{\"ok\":false,\"error\":{\"code\":\"memory_tool_denied\",\"message\":\"Administrator required\"}}")
          let mut onManagedNode := false
          -- Memory authority comes from an attached/delivered `spark-memory` skill or an
          -- explicit secret grant, never from the mere existence of a project (`SEC-11`).
          let mut hasProjSkill := false
          let mut missionProj := activeClaims.project
          if !activeClaims.isExternal && !activeClaims.missionId.isEmpty then
            if let .ok mRs ← execParamQuery st.store.missionsDb
                "SELECT placement_kind, project, tags, COALESCE(owner_user_id,'') FROM missions WHERE id=?1;" #[activeClaims.missionId] then
              if mRs.size > 1 then
                let pk := (mRs[1]?.bind (·[0]?)).getD ""
                let mProj := (mRs[1]?.bind (·[1]?)).getD ""
                let mTags := parseStringJsonArray ((mRs[1]?.bind (·[2]?)).getD "[]")
                let mOwner := (mRs[1]?.bind (·[3]?)).getD ""
                if missionProj.isEmpty then
                  missionProj := mProj
                if pk == "managed_vm" || pk.startsWith "managed-" then
                  onManagedNode := true
                if mTags.contains "skill:spark-memory" then
                  hasProjSkill := true
                else if !mProj.isEmpty then
                  let scopedProj := if !activeClaims.project.isEmpty then activeClaims.project else mProj
                  if let .ok pRs ← execParamQuery st.store.projectsDb
                      "SELECT COALESCE(skills,'[]') FROM projects WHERE slug=?1 OR slug=?2 LIMIT 1;"
                      #[mProj, scopedProj] then
                    if pRs.size > 1 then
                      let skills := parseStringJsonArray ((pRs[1]?.bind (·[0]?)).getD "[]")
                      hasProjSkill := skills.contains "spark-memory" || skills.contains "skill:spark-memory"
                if !hasProjSkill && !onManagedNode then
                  let effOwner ←
                    if !mOwner.isEmpty then pure mOwner
                    else match scopedClaims? with
                      | some claims => pure ((← OrbCore.McpGateway.scopedCallerUserId? st.store claims nowEpochSec).getD "")
                      | none => pure ((mcpCaller?.map (·.userId)).getD "")
                  let effProj := missionProj.trimAscii.toString
                  if let .ok plan ← buildDeliveryPlan st.cfg.workingDir
                      (if effProj.isEmpty then none else some effProj)
                      st.store.rootDir effOwner st.bootstrapAdminId then
                    hasProjSkill := plan.skills.any (fun s => s.name == "spark-memory")
            if !onManagedNode then
              if let some mst := st.managedStore? then
                if let .ok vmRs ← execParamQuery mst.db
                    ("SELECT 1 FROM managed_machines WHERE owner_mission=?1 AND status<>'destroyed' " ++
                     "UNION ALL SELECT 1 FROM managed_vm_claims WHERE owner_mission=?1 AND phase_code=1 LIMIT 1;")
                    #[activeClaims.missionId] then
                  if vmRs.size > 1 then
                    onManagedNode := true
          let callerSubject := if activeClaims.isExternal then "session:" ++ activeClaims.sessionId
            else if !activeClaims.missionId.isEmpty then "mission:" ++ activeClaims.missionId else ""
          let hasSecAccess ←
            if callerSubject.isEmpty then pure false
            else missionHasApprovedMemorySecretAccess st.store.rootDir activeClaims.missionId missionProj nowEpochSec callerSubject
          let bunkerSt ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
          let memCache ← match st.memTokenCache? with | some c => pure c | none => newMemoryTokenCache
          let ctx : MemoryCallerContext := {
            callerRole := roleCodeFor activeClaims.role
            isExternalSession := activeClaims.isExternal
            onManagedNode := onManagedNode
            bunkerState := bunkerSt
            hasProjectMemorySkill := hasProjSkill
            hasSecretAccess := hasSecAccess
          }
          match ← executeMemoryMcpTool memCache ctx toolName args nowEpochSec with
          | .ok resVal =>
            return (200, renderCompact (.obj #[("ok", .bool true), ("result", resVal)]))
          | .error errMsg =>
            let errJson := renderCompact (.obj #[
              ("ok", .bool false),
              ("error", .obj #[
                ("code", .str "memory_tool_denied"),
                ("message", .str errMsg),
                ("accepted", .str "no"),
                ("retryable", .bool false)
              ])
            ])
            return (200, errJson)
        else
          let outJson ← dispatchMcpToolCall
            st.store st.managedStore? st.relayHub? st.broadcastHub? (← st.managedRef.get)
            st.cfg.workingDir activeClaims toolName args nowEpochSec st.remoteSup? st.managedProvisioningOverride?
            (if scopedClaims?.isNone then (mcpCaller?.map (·.userId)).getD "" else "")
            (scopedClaims?.isNone && (mcpCaller?.map (fun c => !c.disabled && (c.isLegacyUnscoped || c.role == "admin"))).getD false)
            (some fun srcMid question idem => do
              -- The gateway has checked read access; the side mission belongs to the mission's owner.
              let owner ← match ← execParamQuery st.store.missionsDb
                  "SELECT COALESCE(owner_user_id,'') FROM missions WHERE id=?1;" #[srcMid] with
                | .ok rs => pure ((rs[1]?.bind (·[0]?)).getD "")
                | .error _ => pure ""
              let asker : CallerPrincipal := (mcpCaller?.getD { userId := owner, username := "", isLegacyUnscoped := true })
              let (code, body) ← launchBtwSideAgent st { asker with userId := if asker.userId.isEmpty then owner else asker.userId }
                srcMid (.obj #[("side_question", .str question)]) idem nowEpochSec
              pure (if code < 300 then .ok body else .error body))
            (some fun cbCallerUid mid rawCallId answers => do
              let mut callId := rawCallId.trimAscii.toString
              let ownerUid := if !cbCallerUid.trimAscii.toString.isEmpty then cbCallerUid.trimAscii.toString
                else (mcpCaller?.map (·.userId)).getD ""
              let isRemoteMission : IO Bool := do
                if (← resolveMissionRemoteNode? st.store st.managedStore? mid).isSome then return true
                return ((← getMission? st.store mid).map (fun m => m.placementKind == "remote")).getD false
              if callId.isEmpty then
                let goalTickets ← NativeGoalApproval.pendingForMission st.store ownerUid mid nowEpochSec
                let warmPending ← match st.warmMgr? with
                  | some mgr => OrbBin.ClaudeControl.pendingControlRequestsFor mgr mid
                  | none => pure #[]
                let allIds := goalTickets ++ warmPending.map (·.requestId)
                if allIds.isEmpty then
                  if ← isRemoteMission then
                    return .error "unsupported:remote mission has no interactive local question channel"
                  return .ok none
                else if allIds.size > 1 then
                  let ids := String.intercalate ", " allIds.toList
                  return .error s!"multiple_pending_questions:{ids}"
                else
                  callId := allIds[0]!
              if callId.startsWith NativeGoalApproval.ticketPrefix then
                let some action := parseGoalApprovalAction? answers
                  | return .error "invalid_arguments:expected accept or reject action for approval ticket"
                let answered? ← NativeGoalApproval.answer st.store callId ownerUid mid action nowEpochSec
                if let some am := answered? then
                  let pl := renderCompact (.obj #[("tool_call_id", .str callId), ("tool_name", .str "ui_native_request"),
                    ("result", .obj #[("action", .str action)])])
                  discard <| appendMissionEvent st.store am "tool_result" pl (formatEpochIso8601Utc nowEpochSec)
                  if !(← isBroadcastHubBridged st.broadcastHub?) then
                    publishControlEvent st.broadcastHub? "tool_result" pl (some am)
                  return .ok (some callId)
                return .ok none
              match st.warmMgr? with
              | none =>
                if ← isRemoteMission then
                  return .error "unsupported:remote mission has no interactive local question channel"
                return .error "warm harness manager unavailable"
              | some mgr =>
                let resultVal := .obj #[("action", .str "accept"), ("answers", answers)]
                let ok ← OrbBin.ClaudeControl.respondToControlRequest mgr mid callId resultVal
                if ok then
                  if let some ref := st.pendingControlCallsRef? then
                    ref.modify fun xs => xs.filter (fun p => p.1 != callId)
                  let pl := renderCompact (.obj #[("tool_call_id", .str callId), ("tool_name", .str "AskUserQuestion"), ("result", resultVal)])
                  discard <| appendMissionEvent st.store mid "tool_result" pl (formatEpochIso8601Utc nowEpochSec)
                  return .ok (some callId)
                else if ← isRemoteMission then
                  return .error "unsupported:remote mission has no interactive local question channel"
                else
                  return .ok none)
            st.cloudHub?
            (capabilityModels? := some fun uid isAdm => mcpModelsCatalog st uid isAdm nowEpochSec)
            (resolveModelWarning? := some fun isConsult backend rawSel routed uid isAdm =>
              mcpResolveModelWarning st nowEpochSec isConsult backend rawSel routed uid isAdm)
          return (200, outJson)

      if req.method == "POST" && cleanPath == "/api/mcp/call" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"ok\":false,\"error\":{\"code\":\"invalid_json\",\"message\":\"Malformed JSON body\",\"accepted\":\"no\",\"retryable\":false}}")
        let toolName := (jv.fieldStr? "name").getD ""
        let args := (jv.field? "arguments").getD (.obj #[])
        let (code, body) ← runAuthorizedMcpTool toolName args
        return .ok (mkJson code body)

      if cleanPath == "/api/mcp/rpc" then
        if req.method == "DELETE" then
          return .ok { status := 204, contentType := "text/plain; charset=utf-8", corsOrigin? := reqOrigin?,
                       extraHdrs := #[("Mcp-Session-Id", activeClaims.sessionId)], body := ByteArray.empty }
        if req.method == "GET" then
          return .ok { status := 405, contentType := "application/json", corsOrigin? := reqOrigin?,
                       extraHdrs := #[("Allow", "POST, DELETE"), ("Mcp-Session-Id", activeClaims.sessionId)],
                       body := "{\"error\":\"method_not_allowed\"}".toUTF8 }
        if req.method == "POST" then
          let (code, body?) ← handleStreamableMcpRpc activeClaims req.bodySlice.toByteArray runAuthorizedMcpTool
          let hdrs := #[("Mcp-Session-Id", activeClaims.sessionId)]
          match body? with
          | none =>
            return .ok { status := code, contentType := "application/json", corsOrigin? := reqOrigin?,
                         extraHdrs := hdrs, body := ByteArray.empty }
          | some payload =>
            return .ok { status := code, contentType := "application/json", corsOrigin? := reqOrigin?,
                         extraHdrs := hdrs, body := payload.toUTF8 }
        return .ok (mkJson 405 "{\"error\":\"method_not_allowed\"}")

    return .ok (mkJson 501 "{\"ok\":false,\"error\":\"unsupported\",\"message\":\"Dynamic MCP server management is not implemented; no server was added, updated, enabled, disabled, refreshed or removed.\"}")

  -- 5c. Managed Node Dial-Out Enrollment & Leased Relay
  if req.method == "POST" && cleanPath == "/api/managed-machines/enroll" then
    let some mst := st.managedStore?
      | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    let mid := (jv.fieldStr? "machine_id").getD ""
    let tok := (jv.fieldStr? "enroll_token").getD ""
    let boot? := jv.fieldUInt64? "node_boot_epoch"
    match ← enrollManagedNode mst mid tok boot? with
    | .error "stale_boot_epoch" => return .ok (mkJson 410 "{\"error\":\"stale_boot_epoch\"}")
    | .error _ => return .ok (mkJson 401 "{\"error\":\"enrollment_rejected\"}")
    | .ok (nodeId, nodeToken) =>
      return .ok (mkJson 200 s!"\{\"node_id\":{jsonEscape nodeId},\"node_token\":{jsonEscape nodeToken}}")

  if req.method == "GET" && cleanPath == "/api/managed-machines/relay/poll" then
    let some mst := st.managedStore?
      | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
    let mid := (lookupHeaderCI req.headers "x-orb-machine-id").getD ""
    let boot? := ((lookupHeaderCI req.headers "x-orb-boot-epoch").bind String.toNat?).map Nat.toUInt64
    let nodeTok := (extractBearerToken? req.headers nowEpochSec).getD ""
    match ← authenticateAndRecordManagedPoll mst mid nodeTok boot? nowEpochSec with
    | .error "stale_boot_epoch" => return .ok (mkJson 410 "{\"error\":\"stale_boot_epoch\"}")
    | .error _ => return .ok (mkJson 401 "{\"error\":\"node_unauthorized\"}")
    | .ok vmBoot =>
      if let some rHub := st.relayHub? then
        recordMachinePollSeen rHub mid nowEpochSec
        let httpReqs ← drainRelayHttpReqs rHub mid
        if !httpReqs.isEmpty then
          return .ok (mkJson 200 (renderRelayHttpReqsJson httpReqs))
      match ← pollRelayLease mst mid vmBoot nowEpochSec (nowEpochSec + 60) with
      | .error _ => return .ok (mkJson 410 "{\"error\":\"stale_boot_epoch\"}")
      | .ok (some cmd) => return .ok (mkJson 200 (renderRelayPollJson cmd))
      | .ok none =>
        if let some rHub := st.relayHub? then
          if rHub.longPollMs > 0 then
            let mut waitedMs : Nat := 0
            while waitedMs < rHub.longPollMs do
              IO.sleep 100
              waitedMs := waitedMs + 100
              let liveSec ← coreEpochSec
              recordMachinePollSeen rHub mid liveSec
              let httpReqs ← drainRelayHttpReqs rHub mid
              if !httpReqs.isEmpty then
                return .ok (mkJson 200 (renderRelayHttpReqsJson httpReqs))
        return .ok (mkJson 200 "[]")

  if req.method == "POST" && cleanPath == "/api/managed-machines/relay/respond" then
    let some mst := st.managedStore?
      | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
    let mid := (lookupHeaderCI req.headers "x-orb-machine-id").getD ""
    let boot? := ((lookupHeaderCI req.headers "x-orb-boot-epoch").bind String.toNat?).map Nat.toUInt64
    let nodeTok := (extractBearerToken? req.headers nowEpochSec).getD ""
    match ← authenticateNodeToken mst mid nodeTok boot? with
    | .error "stale_boot_epoch" => return .ok (mkJson 410 "{\"error\":\"stale_boot_epoch\"}")
    | .error _ => return .ok (mkJson 401 "{\"error\":\"node_unauthorized\"}")
    | .ok vmBoot =>
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      if let some rHub := st.relayHub? then
        recordMachinePollSeen rHub mid nowEpochSec
      if (jv.fieldUInt64? "lease_id").isNone then
        if let some rHub := st.relayHub? then
          if let some httpResp := parseRelayHttpRespJson? jv then
            deliverRelayHttpResp rHub mid httpResp
            return .ok (mkJson 200 "{\"ok\":true}")
      let cmdId := (jv.fieldStr? "id").getD ""
      let leaseId := (jv.fieldUInt64? "lease_id").getD 0
      match ← stepRelayCommand mst cmdId {
        opCode := Orb.ManagedNode.RelayOp.encode .ack
        presentedLeaseId := leaseId
        presentedBootEpoch := vmBoot
        nowEpoch := nowEpochSec
      } with
      | .error "stale_boot_epoch" => return .ok (mkJson 410 "{\"error\":\"stale_boot_epoch\"}")
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ => return .ok (mkJson 200 "{\"ok\":true}")

  if req.method == "GET" && cleanPath.startsWith "/api/managed-machines/bootstrap-binary/" then
    if let some mst := st.managedStore? then
      if let some (bStatus, bCtype, bBody) ← dispatchRemoteFleetAndRelayRoutes?
          st.store mst st.relayHub? (← st.managedRef.get) req.method cleanPath rawTarget
          req.headers req.bodySlice.toByteArray "" true true nowEpochSec (formatEpochIso8601Utc nowEpochSec) st.managedProvisioningOverride? then
        return .ok { status := bStatus, contentType := bCtype, corsOrigin? := reqOrigin?, body := bBody }

  -- 5b. Core-Driven Node Auto-Update Release Manifest, Heartbeat & Binary Distribution
  --     Authenticated by static node Bearer token, managed machine node token (+ x-orb-machine-id),
  --     or an admin user session (for manifest/binary inspection).
  if cleanPath == "/api/node-releases/heartbeat" ||
      cleanPath == "/api/node-releases/manifest" ||
      cleanPath == "/api/node-releases/force-cli-sync" ||
      cleanPath.startsWith "/api/node-releases/binaries/" then
    let bearerTok := (extractBearerToken? req.headers nowEpochSec).getD ""
    let mut authedNode? : Option (String × Bool) := none -- (nodeId, isAdminCaller)
    if let some staticNodeId ← authenticateStaticNodeToken? bearerTok then
      authedNode? := some (staticNodeId, false)
    if authedNode?.isNone then
      if let some mst := st.managedStore? then
        let mid := (lookupHeaderCI req.headers "x-orb-machine-id").getD ""
        if !mid.isEmpty && !bearerTok.isEmpty then
          let boot? := ((lookupHeaderCI req.headers "x-orb-boot-epoch").bind String.toNat?).map Nat.toUInt64
          if let .ok _ ← authenticateNodeToken mst mid bearerTok boot? then
            authedNode? := some (s!"managed-{mid}", false)
    if authedNode?.isNone then
      if let some caller ← resolveCallerPrincipal? st req.headers nowEpochSec then
        if !caller.disabled && (caller.role == "admin" || caller.isLegacyUnscoped) then
          authedNode? := some ("admin", true)
    let some (authedNodeId, isAdminCaller) := authedNode?
      | return .ok (mkJson 401 "{\"error\":\"node_unauthorized\"}")
    let qArch :=
      match rawTarget.splitOn "?" with
      | _ :: qs =>
        let qStr := String.intercalate "?" qs
        let found := (qStr.splitOn "&").findSome? fun pair =>
          match pair.splitOn "=" with
          | ["arch", v] => some ((percentDecodeStrict v).getD v)
          | _ => none
        found.getD "x86_64"
      | [] => "x86_64"
    let cordons ← loadPersistedNodeCordons st.store.rootDir
    let nodeCordoned := !isAdminCaller && cordons.contains authedNodeId
    if req.method == "POST" && cleanPath == "/api/node-releases/force-cli-sync" then
      if !isAdminCaller then
        return .ok (mkJson 403 "{\"error\":\"admin_required\"}")
      return .ok (mkJson 200 (← handleForcedCliSyncRequest st.store.rootDir req.bodySlice.toByteArray))
    if req.method == "GET" && cleanPath == "/api/node-releases/manifest" then
      let forceCli ← OrbCore.NodeRelease.isNodeCliSyncForced st.store.rootDir authedNodeId
      let manifest ← OrbCore.NodeRelease.buildNodeReleaseManifestJVal st.store.rootDir qArch nodeCordoned forceCli
      return .ok (mkJson 200 (renderCompact manifest))
    if req.method == "POST" && cleanPath == "/api/node-releases/heartbeat" then
      let bodyJv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let reqArch := (bodyJv.fieldStr? "arch").getD qArch
      let effNodeId :=
        if isAdminCaller then ((bodyJv.fieldStr? "node_id").filter (!·.isEmpty)).getD authedNodeId
        else authedNodeId
      let effCordoned := cordons.contains effNodeId
      OrbCore.NodeRelease.recordNodeUpdateReport st.store.rootDir effNodeId bodyJv (formatEpochIso8601Utc nowEpochSec)
      if let some repCliVers := bodyJv.field? "cli_versions" then
        OrbCore.NodeRelease.clearForcedCliSyncIfConverged st.store.rootDir effNodeId reqArch repCliVers
      let forceCli ← OrbCore.NodeRelease.isNodeCliSyncForced st.store.rootDir effNodeId
      let manifest ← OrbCore.NodeRelease.buildNodeReleaseManifestJVal st.store.rootDir reqArch effCordoned forceCli
      let resp := JVal.obj #[
        ("ok", .bool true),
        ("node_id", .str effNodeId),
        ("cordoned", .bool effCordoned),
        ("force_cli_sync", .bool forceCli),
        ("release_manifest", manifest)
      ]
      return .ok (mkJson 200 (renderCompact resp))
    if req.method == "GET" && cleanPath.startsWith "/api/node-releases/binaries/" then
      let binName := (cleanPath.drop "/api/node-releases/binaries/".length).toString
      match ← OrbCore.NodeRelease.resolveReleaseBinaryBytes? binName qArch with
      | none => return .ok (mkJson 404 "{\"error\":\"release_binary_unavailable\"}")
      | some (_, bytes, sha) =>
        return .ok {
          status := 200
          contentType := "application/octet-stream"
          corsOrigin? := reqOrigin?
          extraHdrs := #[("X-Orb-Sha256", sha)]
          body := bytes
        }
    return .ok (mkJson 405 "{\"error\":\"method_not_allowed\"}")

  -- 6. Protected Routes (`require_auth` + `resolveCallerPrincipal?`)
  let some caller ← resolveCallerPrincipal? st req.headers nowEpochSec
    | return .ok (mkJson 401 "{\"error\":\"unauthorized\"}")
  let utcDay := currentUtcDay nowEpochSec
  dispatchProtectedRoutes st req nowEpochSec rawTarget cleanPath reqOrigin? caller mkJson queueRefusal utcDay

private def dispatchProtectedRoutes
    (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64)
    (rawTarget cleanPath : String) (reqOrigin? : Option String) (caller : CallerPrincipal)
    (mkJson : Nat → String → CoreHttpResponse) (queueRefusal : String → String → CoreHttpResponse) (utcDay : String) :
    IO (Except ByteArray CoreHttpResponse) := do

  -- Retired dynamic MCP server management & `/api/tools` surface: explicit 501 after auth (`MCP-18`).
  if cleanPath == "/api/mcp" || cleanPath == "/api/tools" || cleanPath.startsWith "/api/tools/" then
    return .ok (mkJson 501 "{\"ok\":false,\"error\":\"unsupported\",\"message\":\"Dynamic MCP server management and configured HTTP transport are not implemented; stdio servers from SANDBOXED_MCP_STDIO_SERVERS remain available.\"}")

  if cleanPath == "/api/native-owner-enrollments" || cleanPath.startsWith "/api/native-owner-enrollments/" then
    unless st.cfg.nativeSubscriptionEnabled do return .ok (mkJson 404 "{}")
    let token := (extractBearerToken? req.headers nowEpochSec).getD ""
    unless !st.cfg.devMode && token.startsWith "orb-jwt-v2:" && !caller.disabled && !caller.userId.isEmpty do
      return .ok (mkJson 403 "{\"error\":\"owner_session_required\"}")
    let (_, nodes) ← loadStaticRemoteNodes
    if cleanPath == "/api/native-owner-enrollments" && req.method == "GET" then
      let owned := nodes.filter (fun n => n.dedicatedOwner? == some caller.userId)
      return .ok (mkJson 200 (renderCompact (.arr (owned.map fun n => .str n.id))))
    let ["", "api", "native-owner-enrollments", encodedNode] := cleanPath.splitOn "/"
      | return .ok (mkJson 404 "{}")
    let some node := percentDecodeStrict encodedNode | return .ok (mkJson 400 "{}")
    unless (nodes.find? (fun n => n.id == node)).bind (·.dedicatedOwner?) == some caller.userId do
      return .ok (mkJson 403 "{\"error\":\"node_owner_required\"}")
    if req.method == "GET" then
      let .ok rows ← execParamQuery st.store.missionsDb
          "SELECT CASE WHEN owner_id=?2 THEN account_id ELSE '' END,revision FROM native_owner_enrollments WHERE node_id=?1;"
          #[node,caller.userId] | return .ok (mkJson 503 "{}")
      let row := rows[1]?.getD #[]
      let revision := ((row[1]?.getD "0").toNat?).getD 0
      return .ok (mkJson 200 (renderCompact (.obj #[
        ("account_id", .str (row[0]?.getD "")), ("revision", JVal.uint64 revision.toUInt64),
        ("launch_block", .str (← nativeOwnerLaunchBlock st.store node caller.userId))])))
    unless req.method == "PUT" do return .ok (mkJson 405 "{}")
    let body := req.bodySlice.toByteArray
    if body.size > 2048 then return .ok (mkJson 413 "{}")
    let some j := (OrbBin.Json.parseBytes body).toOption | return .ok (mkJson 400 "{}")
    let some account := j.fieldStr? "account_id" | return .ok (mkJson 400 "{}")
    let some rev := j.fieldUInt64? "expected_revision" | return .ok (mkJson 400 "{}")
    match ← changeNativeOwnerEnrollment st.store node caller.userId account rev with
    | .ok next => return .ok (mkJson 200 ("{\"revision\":" ++ next ++ "}"))
    | .error reason =>
      let status := if reason == "enrollment_changed" then 409 else if reason == "provider_access_denied" then 403 else 503
      return .ok (mkJson status (renderCompact (.obj #[("error", .str reason)])))

  if let ["", "api", "ai", "providers", encodedAccount, setting] := cleanPath.splitOn "/" then
    -- Per-account Daybreak/CVP mark (`docs/specs/subscription-cyber-access.md`). Anyone who can
    -- see the account reads it; only an admin sets it.
    if setting == "cyber-access" then
      let some account := percentDecodeStrict encodedAccount
        | return .ok (mkJson 400 "{\"error\":\"invalid_provider_id\"}")
      if caller.disabled then return .ok (mkJson 403 "{\"error\":\"account_disabled\"}")
      let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
      let providers ← loadHydratedProviders st.store st.cfg.workingDir
      let some hp := providers.find? (fun p => p.id == account && providerListedFor p isAdm caller.userId)
        | return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
      let some available := (if hp.hasOAuth then providerAccountAccess? hp.providerType else none)
        | return .ok (mkJson 409 "{\"error\":\"cyber_access_not_applicable\"}")
      if req.method == "PUT" then
        unless isAdm do return .ok (mkJson 403 "{\"error\":\"admin_required\"}")
        let body := req.bodySlice.toByteArray
        if body.size > 1024 then return .ok (mkJson 413 "{\"error\":\"request_too_large\"}")
        let parsed? := (OrbBin.Json.parseBytes body).toOption
        let some access := (parsed?.bind (fun j => j.fieldStr? "access")).bind parseAccountAccess?
          | return .ok (mkJson 400 "{\"error\":\"invalid_cyber_access\"}")
        unless access == "none" || access == available do
          return .ok (mkJson 400 "{\"error\":\"cyber_access_not_applicable\"}")
        -- `reserved` is optional: absent keeps the saved choice, and only a marked account holds one.
        let reserved? ← match parsed?.bind (·.field? "reserved") with
          | none | some .null => pure none
          | some (.bool b) => pure (some b)
          | some _ => return .ok (mkJson 400 "{\"error\":\"invalid_cyber_access\"}")
        if access == "none" && reserved? == some true then
          return .ok (mkJson 400 "{\"error\":\"cyber_access_reserve_needs_mark\"}")
        if let .error _ ← setAccountAccess st.store account access "operator" (formatEpochIso8601Utc nowEpochSec) reserved? then
          return .ok (mkJson 503 "{\"error\":\"cyber_access_store_unavailable\"}")
        let fields := if reserved?.isSome then #["cyber_access", "cyber_access_reserved"] else #["cyber_access"]
        appendProviderAuditLog st.store caller.userId "admin" "edit" account fields s!"{nowEpochSec}"
      else if req.method != "GET" then
        return .ok (mkJson 405 "{\"error\":\"method_not_allowed\"}")
      let cyberRows ← match ← listAccountAccess st.store with
        | .ok rows => pure rows
        | .error _ => return .ok (mkJson 503 "{\"error\":\"cyber_access_store_unavailable\"}")
      return .ok (mkJson 200 (renderCompact (accountAccessJv available (cyberRows.find? (fun r => r.accountId == account)))))
    if setting == "vpn" || setting == "alternative-routers" then
      let some account := percentDecodeStrict encodedAccount
        | return .ok (mkJson 400 "{\"error\":\"invalid_provider_id\"}")
      if caller.disabled then return .ok (mkJson 403 "{\"error\":\"account_disabled\"}")
      let token := (extractBearerToken? req.headers nowEpochSec).getD ""
      unless token.startsWith "orb-jwt-v2:" && !st.cfg.devMode do
        return .ok (mkJson 403 "{\"error\":\"operator_session_required\"}")
      let providers ← loadHydratedProviders st.store st.cfg.workingDir
      let selected := providers.find? (fun p => p.id == account)
      if caller.role != "admin" && !selected.any (fun p =>
          if setting == "vpn" then providerListedFor p false caller.userId else providerAddedBy p caller.userId) then
        return .ok (mkJson 403 "{\"error\":\"provider_access_denied\"}")
      let some hp := selected
        | return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
      let file := accountRoutingFile providers hp
      if setting == "alternative-routers" then
        unless hp.providerType == "antigravity" && !file.isEmpty do
          return .ok (mkJson 409 "{\"error\":\"antigravity_credential_unavailable\"}")
        let mut allowed? := none
        if req.method == "PUT" then
          let body := req.bodySlice.toByteArray
          if body.size > 1024 then return .ok (mkJson 413 "{\"error\":\"request_too_large\"}")
          let some allowed := (OrbBin.Json.parseBytes body).toOption.bind (fun j => j.fieldBool? "allowed")
            | return .ok (mkJson 400 "{\"error\":\"invalid_router_access\"}")
          allowed? := some allowed
        else if req.method != "GET" then return .ok (mkJson 405 "{\"error\":\"method_not_allowed\"}")
        let some key ← resolveCliProxyMgmtKey? | return .ok (mkJson 503 "{\"error\":\"router_access_unavailable\"}")
        match ← AccountVpnSidecar.alternativeRouterAccess (← resolveCliProxyBaseUrl) key file allowed? with
        | .ok allowed =>
          if req.method == "PUT" then
            let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
            discard <| publishRoutingChainsUpdate st refreshed
          return .ok (mkJson 200 (renderCompact (.obj #[("allowed", .bool allowed)])))
        | .error reason => return .ok (mkJson 503 (renderCompact (.obj #[("error", .str reason)])))
      let stored ← getAIProvider? st.store account
      let coreOwned := !hp.hasOAuth && stored.any (fun p => !p.apiKey.isEmpty && p.apiKey != "cli-proxy-managed")
      let mut configure? : Option (Bool → IO (Except String Unit)) := none
      if hp.hasOAuth && !hp.hasApiKey && ["codex", "claude", "antigravity", "kimi"].any (providerTypeMatchesAuthType hp.providerType) &&
          !file.isEmpty then
        if let some url := st.vpnRelayPort?.bind (fun port =>
            AccountVpnRelay.proxyUrl (effectiveJwtSecret st.cfg) port hp.providerType hp.id) then
          if let some key ← resolveCliProxyMgmtKey? then
            let base ← resolveCliProxyBaseUrl
            if AccountVpnSidecar.validManagement base then
              configure? := some (AccountVpnSidecar.configure base key file url)
      let (status, result) ← AccountVpnApi.route st.store st.vpnPool? st.vpnCoordinatorDir account hp.providerType
        (coreOwned || configure?.isSome) req.method req.bodySlice.toByteArray configure?
        ((providers.filter (·.enabled)).map (fun p => (p.id, p.providerType)))
      if req.method == "PUT" && status == 200 then
        let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
        discard <| publishRoutingChainsUpdate st refreshed
      return .ok (mkJson status (renderCompact result))

  if cleanPath == "/api/settings/airvpn" then
    if let some (status, body) := requireAdminPrincipal caller then
      return .ok (mkJson status body)
    let token := (extractBearerToken? req.headers nowEpochSec).getD ""
    unless token.startsWith "orb-jwt-v2:" && !st.cfg.devMode do
      return .ok (mkJson 403 "{\"error\":\"operator_session_required\"}")
    let save := st.vpnPool?.map AccountVpnPool.saveSecret
    let delete := st.vpnPool?.map AccountVpnPool.deleteSecret
    let tunnels ← match req.method, st.vpnPool? with
      | "GET", some pool => AccountVpnPool.activeTunnels pool
      | _, _ => pure #[]
    let (status, body) ← OrbCore.AirVpnSettings.settings st.store.rootDir req.method req.bodySlice.toByteArray
      (save.getD OrbCore.Managed.sealAirVpnSecret)
      (delete.getD OrbCore.Managed.deleteAirVpnSecret)
      tunnels
    return .ok (mkJson status (renderCompact body))

  -- Explicit operator-triggered vault-to-Core sealing. Reauthenticate with dev
  -- bypass disabled: an open dev-mode API must not grant vault authority.
  let sealSegments := cleanPath.splitOn "/" |>.filter (!·.isEmpty)
  if req.method == "POST" && sealSegments.length == 5 &&
      sealSegments.take 3 == ["api", "managed-machines", "providers"] &&
      sealSegments[4]? == some "seal" then
    let some rawToken := extractBearerToken? req.headers nowEpochSec
      | return .ok (mkJson 401 "{\"error\":\"operator_authentication_required\"}")
    -- Dev login can mint an admin token without checking a password, and the
    -- legacy raw-password fallback maps any configured password to bootstrap
    -- admin. Neither is authority to access the provider vault.
    if st.cfg.devMode || !(validateRuntimeSecurity st.cfg).isOk then
      return .ok (mkJson 403 "{\"error\":\"managed_sealing_requires_secure_auth\"}")
    if !rawToken.startsWith "orb-jwt-v2:" then
      return .ok (mkJson 401 "{\"error\":\"operator_session_required\"}")
    let some operator ← resolveCallerPrincipal? st req.headers nowEpochSec
      | return .ok (mkJson 401 "{\"error\":\"operator_authentication_required\"}")
    let missionCredential := rawToken.startsWith "mcp1." || rawToken.startsWith "orb-mpt-v1_"
    let provider := sealSegments[3]!
    -- V2 sessions resolve a live user's stored role and epoch, never a generic
    -- password, legacy JWT, guest node token or caller-supplied authority flag.
    let result ← ManagedProviderSealing.sealReserved st.store.rootDir provider
      (operator.role == "admin") missionCredential false
      (resolveReservedComputeSecret st.cfg.workingDir st.store.rootDir)
    match result with
    | .ok () =>
      return .ok (mkJson 200 (renderCompact (.obj #[("provider", .str provider), ("sealed", .bool true)])))
    | .error error =>
      let (status, code) := if error == "operator_required" then (403, error)
        else if error == "managed_provider_secret_unsupported" then (400, error)
        else if error == "managed_provider_secret_lookup_failed" then (503, error)
        else if error == "managed_secret_seal_busy" then (409, error)
        else (500, "managed_provider_secret_seal_failed")
      return .ok (mkJson status (renderCompact (.obj #[("error", .str code)])))

  -- 6a. Self-Account, Auth Status & User Directory (`opClass = 0`)
  if req.method == "GET" && (cleanPath == "/api/auth/me" || cleanPath == "/api/auth/status") then
    let multiDb ← hasMultipleActiveUsers st.store
    let authMode :=
      if st.cfg.devMode then "disabled"
      else if multiDb || !(parseConfiguredUsers st.cfg.usersJson).isEmpty then "multi_user"
      else "single_tenant"
    let pwdSrc := if st.cfg.devMode then "none" else if !st.cfg.usersJson.isEmpty || multiDb then "users" else "env"
    let isAdmin := caller.role == "admin"
    let (infSpent, cmpSpent) ←
      if caller.userId.isEmpty then pure (0, 0)
      else getUserSpentTodayCents st.store caller.userId utcDay
    let totalSpent := infSpent + cmpSpent
    let unixJson := match caller.unixUsername? with | some ux => jsonEscape ux | none => "null"
    let capJson := match caller.dailySpendCapCents? with | some c => s!"{c}" | none => "null"
    let admStr := if isAdmin then "true" else "false"
    let devStr := if st.cfg.devMode then "true" else "false"
    let authReqStr := if !st.cfg.devMode then "true" else "false"
    let userObj :=
      s!"\{\"id\":{jsonEscape (if caller.userId.isEmpty then "admin" else caller.userId)}," ++
      s!"\"username\":{jsonEscape caller.username},\"role\":{jsonEscape caller.role}," ++
      s!"\"unix_username\":{unixJson},\"daily_spend_cap_cents\":{capJson},\"spent_today_cents\":{totalSpent}}"
    let capsObj :=
      s!"\{\"can_manage_users\":{admStr},\"can_use_core_target\":{admStr},\"can_manage_global_providers\":{admStr}}"
    return .ok (mkJson 200 (
      s!"\{\"auth_mode\":{jsonEscape authMode},\"password_source\":{jsonEscape pwdSrc}," ++
      s!"\"dev_mode\":{devStr},\"auth_required\":{authReqStr},\"authenticated\":true," ++
      s!"\"user\":{userObj},\"capabilities\":{capsObj}}"))

  if req.method == "POST" && cleanPath == "/api/auth/change-password" then
    if caller.userId.isEmpty then
      return .ok (mkJson 400 "{\"error\":\"account_not_persisted\"}")
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    let curPwd := (jv.fieldStr? "current_password").getD ""
    let nextPwd := (jv.fieldStr? "new_password").orElse (fun _ => jv.fieldStr? "password") |>.getD ""
    let some uRec ← getUserById? st.store caller.userId
      | return .ok (mkJson 404 "{\"error\":\"user_not_found\"}")
    if !(← verifyPasswordPbkdf2 curPwd uRec.passwordHash) then
      return .ok (mkJson 401 "{\"error\":\"invalid_current_password\"}")
    match ← resetUserPasswordRecord st.store caller.userId nextPwd s!"{nowEpochSec}" with
    | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
    | .ok updated =>
      return .ok (mkJson 200 (← passwordChangeJson st updated ((jv.fieldStr? "client").getD "") nowEpochSec))

  if req.method == "GET" && cleanPath == "/api/users/directory" then
    match ← listUserDirectoryJson st.store caller.userId with
    | .ok body => return .ok (mkJson 200 body)
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- 6b. Admin User Management (`/api/admin/users`, `/api/admin/users/:id`, `/api/admin/users/:id/reset-password`, `opClass = 1`)
  if cleanPath == "/api/admin/users" || cleanPath.startsWith "/api/admin/users/" then
    if let some (cCode, cBody) := requireAdminPrincipal caller then
      return .ok (mkJson cCode cBody)
    -- A short-lived dev pass may prepare capped member fixtures, but cannot
    -- turn them (or an existing administrator's password) into a lasting admin
    -- credential. Linux identity assignment remains with the real operator.
    if caller.isDevOperator && req.method != "GET" then
      let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
      if let some targetUid := segs[3]? then
        if ((← getUserById? st.store targetUid).map (·.role)) == some "admin" then
          return .ok (mkJson 403 "{\"error\":\"dev_operator_scope_required\"}")
      let body := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD .null
      if (body.fieldStr? "role").any (fun role => role.trimAscii.toString.toLower != "member") ||
          (body.field? "unix_username").isSome then
        return .ok (mkJson 403 "{\"error\":\"dev_operator_scope_required\"}")
      if req.method == "POST" && cleanPath == "/api/admin/users" &&
          body.fieldUInt64? "daily_spend_cap_cents" != some 0 then
        return .ok (mkJson 403 "{\"error\":\"dev_operator_requires_zero_budget_member\"}")
    if req.method == "GET" && cleanPath == "/api/admin/users" then
      match ← listUsersAdminJson st.store utcDay with
      | .ok body => return .ok (mkJson 200 body)
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    else if req.method == "POST" && cleanPath == "/api/admin/users" then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let uname := (jv.fieldStr? "username").getD ""
      let pwd := (jv.fieldStr? "password").getD ""
      let role := ((jv.fieldStr? "role").getD "member").trimAscii.toString.toLower
      let unixOpt := jv.fieldStr? "unix_username"
      let capRes : Except String (Option UInt64) :=
        parseOptionalBoundedU64 jv "daily_spend_cap_cents" 0 1000000000
      let .ok capOpt := capRes
        | return .ok (mkJson 400 "{\"error\":\"invalid_daily_spend_cap_cents\"}")
      match ← createUserRecord st.store uname pwd role unixOpt capOpt s!"{nowEpochSec}" with
      | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
      | .ok created =>
        let unixJson := match created.unixUsername? with | some ux => jsonEscape ux | none => "null"
        let capJson := match created.dailySpendCapCents? with | some c => s!"{c}" | none => "null"
        return .ok (mkJson 201 (
          s!"\{\"id\":{jsonEscape created.id},\"username\":{jsonEscape created.username},\"role\":{jsonEscape created.role}," ++
          s!"\"unix_username\":{unixJson},\"disabled\":false,\"daily_spend_cap_cents\":{capJson}," ++
          s!"\"spent_today_cents\":0,\"created_at\":{jsonEscape created.createdAt}}"))
    else if let some params :=
        (matchRoutePattern? "/api/admin/users/:id/reset-password" rawTarget).orElse
          (fun _ => matchRoutePattern? "/api/admin/users/:id/password" rawTarget) then
      if req.method == "POST" then
        let targetUid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let newPwd := (jv.fieldStr? "password").orElse (fun _ => jv.fieldStr? "new_password") |>.getD ""
        match ← resetUserPasswordRecord st.store targetUid newPwd s!"{nowEpochSec}" with
        | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
        | .ok _ => return .ok (mkJson 200 "{\"ok\":true}")
    else if let some params := matchRoutePattern? "/api/admin/users/:id" rawTarget then
      let targetUid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if req.method == "PATCH" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let newRole? := (jv.fieldStr? "role").map (·.trimAscii.toString.toLower)
        let newUnix? : Option (Option String) :=
          match jv.field? "unix_username" with
          | none => none
          | some .null => some none
          | some (.str s) => some (if s.trimAscii.isEmpty then none else some s.trimAscii.toString)
          | some _ => none
        let newDisabled? := jv.fieldBool? "disabled"
        let newCapRes : Except String (Option (Option UInt64)) :=
          match jv.field? "daily_spend_cap_cents" with
          | none => .ok none
          | some .null => .ok (some none)
          | some _ => (parseOptionalBoundedU64 jv "daily_spend_cap_cents" 0 1000000000).map some
        let .ok newCap? := newCapRes
          | return .ok (mkJson 400 "{\"error\":\"invalid_daily_spend_cap_cents\"}")
        match ← updateUserRecord st.store targetUid newRole? newUnix? newDisabled? newCap? s!"{nowEpochSec}" with
        | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
        | .ok updated =>
          let (infS, cmpS) ← getUserSpentTodayCents st.store updated.id utcDay
          let unixJson := match updated.unixUsername? with | some ux => jsonEscape ux | none => "null"
          let capJson := match updated.dailySpendCapCents? with | some c => s!"{c}" | none => "null"
          let disStr := if updated.disabled then "true" else "false"
          return .ok (mkJson 200 (
            s!"\{\"id\":{jsonEscape updated.id},\"username\":{jsonEscape updated.username},\"role\":{jsonEscape updated.role}," ++
            s!"\"unix_username\":{unixJson},\"disabled\":{disStr},\"daily_spend_cap_cents\":{capJson}," ++
            s!"\"spent_today_cents\":{infS + cmpS},\"created_at\":{jsonEscape updated.createdAt}}"))
      else if req.method == "DELETE" then
        match ← deleteUserRecord st.store caller.userId targetUid with
        | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
        | .ok () =>
          if let some mst := st.managedStore? then
            discard <| execParamQuery mst.db "DELETE FROM user_managed_provider_prefs WHERE user_id=?1;" #[targetUid]
          return .ok (mkJson 200 "{\"ok\":true}")

  -- 6c. Core Workspaces, Nodes & Confined Per-User Uploads (`/api/workspaces`, `/api/nodes`, `/api/machines`, `/api/uploads`)
  if cleanPath == "/api/workspaces" then
    if req.method == "GET" then
      let rows ←
        if caller.isLegacyUnscoped then
          execParamQuery st.store.missionsDb
            "SELECT id,name,path,workspace_type,owner_user_id,created_at FROM workspaces ORDER BY created_at ASC;" #[]
        else
          execParamQuery st.store.missionsDb
            "SELECT id,name,path,workspace_type,owner_user_id,created_at FROM workspaces WHERE owner_user_id=?1 ORDER BY created_at ASC;" #[caller.userId]
      return .ok (mkJson 200 (match rows with | .ok rs => rowsToJsonArray rs | .error _ => "[]"))
    else if req.method == "POST" then
      if let some (cCode, cBody) := checkPlacementForCaller caller 0 1 then
        return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let defWid ← nextUniqueId st "ws" nowEpochSec
      let wid := (jv.fieldStr? "id").getD defWid
      let wname := (jv.fieldStr? "name").getD wid
      let wtype := (jv.fieldStr? "workspace_type").getD "host"
      let rawPath := (jv.fieldStr? "path").getD s!"{st.cfg.workingDir}/{wid}"
      let .ok safePath ← confineWorkingDirectory st.cfg.workingDir rawPath
        | return .ok (mkJson 400 "{\"error\":\"invalid_workspace_path\"}")
      match ← execParamQuery st.store.missionsDb
        "INSERT INTO workspaces(id,name,path,workspace_type,owner_user_id,created_at) VALUES(?1,?2,?3,?4,?5,?6);"
        #[wid, wname, safePath, wtype, caller.userId, s!"{nowEpochSec}"] with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ =>
        return .ok (mkJson 201 s!"\{\"id\":{jsonEscape wid},\"name\":{jsonEscape wname},\"path\":{jsonEscape safePath},\"workspace_type\":{jsonEscape wtype}}")

  if req.method == "GET" || req.method == "POST" then
    if let some params := matchRoutePattern? "/api/workspaces/:id/resources" rawTarget then
      let wid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      match ← execParamQuery st.store.missionsDb
          "SELECT 1 FROM workspaces WHERE id=?1 AND (?2='1' OR owner_user_id=?3);"
          #[wid, if caller.isLegacyUnscoped then "1" else "0", caller.userId] with
      | .error _ => return .ok (mkJson 503 "{\"error\":\"workspace_store_unavailable\"}")
      | .ok rows =>
        if rows.size < 2 then return .ok (mkJson 404 "{\"error\":\"workspace_not_found\"}")
        return .ok (mkJson 501 "{\"error\":\"workspace_resources_unsupported\",\"message\":\"This Core runtime cannot read, persist or apply per-workspace resource limits.\"}")

  if req.method == "GET" && (cleanPath == "/api/nodes" || cleanPath == "/api/machines") then
    let mf ← st.managedRef.get
    let visibleVms :=
      if caller.isLegacyUnscoped then mf.machines
      else mf.machines.filter (fun m => m.ownerUserId == caller.userId)
    let mut items : Array String := #[]
    if caller.role == "admin" then
      items := items.push "{\"id\":\"core\",\"name\":\"orb-core\",\"status\":\"online\",\"admin_only\":true,\"core_colocated\":true}"
    for vm in visibleVms do
      if (vm.status == "ready" || vm.status == "provisioning") &&
         (vm.expiresAtSec == (0 : UInt64) || vm.expiresAtSec > nowEpochSec) then
        items := items.push s!"\{\"id\":{jsonEscape s!"managed-{vm.id}"},\"name\":{jsonEscape vm.sandboxName},\"provider\":{jsonEscape vm.provider},\"status\":{jsonEscape vm.status},\"admin_only\":false}"
    return .ok (mkJson 200 ("[" ++ String.intercalate "," items.toList ++ "]"))

  let uploadOwnerSeg := if caller.userId.isEmpty then "legacy" else caller.userId
  let uploadRoot : System.FilePath := System.FilePath.mk st.store.rootDir / "uploads" / uploadOwnerSeg
  let uploadErrStatus (msg : String) : Nat :=
    if msg.toLower.contains "too large" || msg.toLower.contains "2 gib" || msg.toLower.contains "20 mib" then 413
    else if msg.toLower.contains "not found" || msg.toLower.contains "unavailable" then 404
    else if msg.toLower.contains "already" || msg.toLower.contains "finalized" || msg.toLower.contains "conflict" then 409
    else 400
  let uploadQuery := parseQueryParams rawTarget
  let remoteNode? : String :=
    let fromQuery := (((uploadQuery.find? (fun p => p.1 == "node_id")).bind (fun p => percentDecodeStrict p.2)).getD "").trimAscii.toString
    if !fromQuery.isEmpty then fromQuery
    else if req.method == "POST" && (cleanPath == "/api/uploads" || cleanPath == "/api/uploads/sessions") then
      ((OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.bind (·.fieldStr? "node_id") |>.getD "").trimAscii.toString
    else ""
  let isLocalUpload := remoteNode?.isEmpty || remoteNode? == "local" || remoteNode? == "core" || remoteNode? == "client"
  let remoteUpload (method path : String) (body : ByteArray) (contentType : String := "application/octet-stream") :
      IO (Except ByteArray CoreHttpResponse) := do
    match ← OrbCore.RemoteDispatch.callRemoteNodeRawOpt st.relayHub? st.managedStore? remoteNode? method path body contentType #[] 60000 with
    | .error e => return .ok (mkJson 502 s!"\{\"error\":\"upload_relay_failed\",\"message\":{jsonEscape e}}")
    | .ok (status, txt, _, _, _) =>
      return .ok { status := status, contentType := "application/json", corsOrigin? := reqOrigin?, body := txt.toUTF8 }
  let localUploads (action : System.FilePath → IO (Except String JVal)) :
      IO (Except ByteArray CoreHttpResponse) := do
    if hasSegmentTraversal uploadOwnerSeg then
      return .ok (mkJson 400 "{\"error\":\"invalid_upload_owner\"}")
    if let .error e ← ensurePrivateDir0700 uploadRoot then
      return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    match ← action uploadRoot with
    | .ok receipt =>
      let receipt := receipt.setField "owner_user_id" (.str uploadOwnerSeg)
      return .ok (mkJson 200 (renderCompact receipt))
    | .error e => return .ok (mkJson (uploadErrStatus e) s!"\{\"error\":{jsonEscape e}}")
  if req.method == "POST" && cleanPath == "/api/uploads" then
    if req.bodySlice.len > 30 * 1024 * 1024 then
      return .ok (mkJson 413 "{\"error\":\"upload_too_large\"}")
    if !isLocalUpload then
      return ← remoteUpload "POST" "/uploads" req.bodySlice.toByteArray "application/json"
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    return ← localUploads (fun root => OrbNode.FileBrowser.storeSingleUploadAt root jv)
  if req.method == "POST" && cleanPath == "/api/uploads/sessions" then
    if !isLocalUpload then
      return ← remoteUpload "POST" "/uploads/sessions" req.bodySlice.toByteArray "application/json"
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    return ← localUploads (fun root => OrbNode.FileBrowser.initOrStatusUploadSessionAt root jv)
  if req.method == "PUT" && cleanPath.startsWith "/api/uploads/sessions/" then
    let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
    if segs.length == 6 && segs[0]? == some "api" && segs[1]? == some "uploads" &&
        segs[2]? == some "sessions" && segs[4]? == some "chunks" then
      let uid := segs[3]!
      let some idx := segs[5]!.toNat?
        | return .ok (mkJson 400 "{\"error\":\"invalid_chunk_index\"}")
      if req.bodySlice.len > OrbNode.FileBrowser.maxChunkBytes then
        return .ok (mkJson 413 "{\"error\":\"chunk_too_large\"}")
      if !isLocalUpload then
        return ← remoteUpload "PUT" s!"/uploads/sessions/{uid}/chunks/{idx}" req.bodySlice.toByteArray
      return ← localUploads (fun root => OrbNode.FileBrowser.writeUploadSessionChunkAt root uid idx req.bodySlice.toByteArray)
  if req.method == "POST" && cleanPath.startsWith "/api/uploads/sessions/" && cleanPath.endsWith "/complete" then
    let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
    if segs.length == 5 && segs[0]? == some "api" && segs[1]? == some "uploads" &&
        segs[2]? == some "sessions" && segs[4]? == some "complete" then
      let uid := segs[3]!
      if !isLocalUpload then
        return ← remoteUpload "POST" s!"/uploads/sessions/{uid}/complete" ByteArray.empty
      return ← localUploads (fun root => OrbNode.FileBrowser.completeUploadSessionAt root uid)
  if req.method == "DELETE" && cleanPath.startsWith "/api/uploads/sessions/" then
    let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
    if segs.length == 4 && segs[0]? == some "api" && segs[1]? == some "uploads" &&
        segs[2]? == some "sessions" then
      let uid := segs[3]!
      if !isLocalUpload then
        return ← remoteUpload "DELETE" s!"/uploads/sessions/{uid}" ByteArray.empty
      if hasSegmentTraversal uploadOwnerSeg then
        return .ok (mkJson 400 "{\"error\":\"invalid_upload_owner\"}")
      match ← OrbNode.FileBrowser.cancelUploadSessionAt uploadRoot uid with
      | .ok () => return .ok { status := 204, corsOrigin? := reqOrigin?, body := ByteArray.empty }
      | .error e => return .ok (mkJson (uploadErrStatus e) s!"\{\"error\":{jsonEscape e}}")

  -- 6d. Admin-only Backup / Restore / Settings Guards
  if cleanPath == "/api/settings/backup" || cleanPath == "/api/settings/restore" then
    if let some (cCode, cBody) := requireAdminPrincipal caller then
      return .ok (mkJson cCode cBody)
    let action := if cleanPath.endsWith "/restore" then "restore" else "backup"
    return .ok (mkJson 501 (renderCompact (.obj #[
      ("error", .str "unsupported"),
      ("message", .str s!"Settings {action} archives are not implemented; no files were changed.")
    ])))

  -- Mission Automations (`"/api/control/missions/:id/automations"`) + SM-07 wakeup interception
  if let some params := matchRoutePattern? "/api/control/missions/:id/automations" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if let some (cCode, cBody) := (← authorizeMissionOp st caller mid (req.method != "GET")) then
      return .ok (mkJson cCode cBody)
    if req.method == "GET" then
      let rows ← execParamQuery st.store.missionsDb
        "SELECT id,mission_id,cron_expr,prompt,enabled,variables_used,created_at FROM mission_automations WHERE mission_id=?1 ORDER BY created_at ASC;" #[mid]
      return .ok (mkJson 200 (match rows with | .ok rs => rowsToJsonArray rs | .error _ => "[]"))
    else if req.method == "POST" then
      let some _ ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let bodyVal? := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption
      let tape := JsonTape.indexJsonObject req.bodySlice
      let defAid ← nextUniqueId st "auto" nowEpochSec
      let aid := (JsonTape.lookupString? tape "id").getD defAid
      if let some jv := bodyVal? then
        if isMcpWakeupPayload jv then
          let some draft := parseMcpWakeupPayload? jv mid aid nowEpochSec
            | return .ok (mkJson 400 "{\"error\":\"invalid_wakeup_payload\"}")
          let varGen? := (jv.field? "variables").bind (·.fieldStr? "__wakeup_run_generation") |>.bind String.toNat?
          let callerGen? := ((jv.fieldNat? "run_generation").orElse (fun _ => varGen?)).map Nat.toUInt64
          let isoNow := formatEpochIso8601Utc nowEpochSec
          match ← registerContinuation st.store draft nowEpochSec isoNow callerGen? with
          | .ok cid =>
            let nextAtJson := renderContinuationNextAtJson draft.triggerKind draft.dueEpoch
            return .ok (mkJson 201 s!"\{\"id\":{jsonEscape cid},\"mission_id\":{jsonEscape mid},\"continuation\":true,\"next_at\":{nextAtJson}}")
          | .error "mission_not_found" =>
            return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
          | .error "stale_run_generation" =>
            return .ok (mkJson 409 "{\"error\":\"stale_run_generation\"}")
          | .error "continuation_arm_rejected" | .error "continuation_replace_rejected" =>
            return .ok (mkJson 409 "{\"error\":\"continuation_rejected\"}")
          | .error e =>
            return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      let cron := (JsonTape.lookupString? tape "cron_expr").getD "0 * * * *"
      let prompt :=
        match bodyVal?.bind (·.field? "command_source") |>.bind (·.fieldStr? "content") with
        | some p => p
        | none => (JsonTape.lookupString? tape "prompt").getD ""
      let varsJson := match bodyVal? with | some jv => sanitizeAutomationVariablesJson jv | none => "{}"
      let insRes ← withImmediateTx st.store.missionsDb do
        let mChk ← execParamQueryUnlocked st.store.missionsDb
          "SELECT 1 FROM missions WHERE id=?1 LIMIT 1;" #[mid]
        let .ok mrs := mChk | return .error "mission_select_failed"
        if mrs.size ≤ 1 then return .error "mission_not_found"
        execParamQueryUnlocked st.store.missionsDb
          "INSERT INTO mission_automations(id,mission_id,cron_expr,prompt,enabled,variables_used,created_at) VALUES(?1,?2,?3,?4,1,?5,?6) ON CONFLICT(id) DO UPDATE SET cron_expr=excluded.cron_expr,prompt=excluded.prompt,variables_used=excluded.variables_used WHERE mission_automations.mission_id=excluded.mission_id;"
          #[aid, mid, cron, prompt, varsJson, s!"{nowEpochSec}"]
      match insRes with
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ => return .ok (mkJson 201 s!"\{\"id\":{jsonEscape aid},\"mission_id\":{jsonEscape mid},\"variables_used\":{varsJson}}")

  -- Continuation Action (`POST /api/control/automations/:id/action`, `SM-07`)
  if let some params := matchRoutePattern? "/api/control/automations/:id/action" rawTarget then
    if req.method == "POST" then
      let cid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !caller.isLegacyUnscoped then
        let cRows ← execParamQuery st.store.missionsDb
          "SELECT mission_id FROM mission_continuations WHERE id=?1 LIMIT 1;" #[cid]
        let cMid? := match cRows with | .ok rs => (rs[1]?.bind (·[0]?)).filter (!·.isEmpty) | .error _ => none
        match cMid? with
        | none => return .ok (mkJson 404 "{\"error\":\"continuation_not_found\"}")
        | some cMid =>
          if let some (cCode, cBody) := (← authorizeMissionOp st caller cMid true) then
            return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let action := (jv.fieldStr? "action").getD ""
      if action != "resume" && action != "cancel" then
        return .ok (mkJson 400 "{\"error\":\"invalid_continuation_action\"}")
      match ← actOnContinuation st.store cid action s!"{nowEpochSec}" nowEpochSec with
      | .ok (.ok mid) =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape cid},\"mission_id\":{jsonEscape mid},\"action\":{jsonEscape action}}")
      | .ok .superseded =>
        return .ok (mkJson 409 "{\"error\":\"continuation_conflict\"}")
      | .error "continuation_not_found" =>
        return .ok (mkJson 404 "{\"error\":\"continuation_not_found\"}")
      | .error "continuation_cancel_race" | .error "stale_run_generation" | .error "continuation_resume_rejected"
      | .error "decision_choice_required" =>
        return .ok (mkJson 409 "{\"error\":\"continuation_conflict\"}")
      | .error e =>
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Cancel Armed Continuations (`POST /api/control/missions/:id/continuations/cancel`, `SM-07`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/continuations/cancel" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      match ← revokeContinuations st.store mid (formatEpochIso8601Utc nowEpochSec) true with
      | .ok n => return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"cancelled\":{n}}")
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Client-Owned Local Wakeups (`GET /api/control/local-wakeups`, `POST /api/control/local-wakeups/:id/{claim,discard}`)
  if rawTarget == "/api/control/local-wakeups" && req.method == "GET" then
    return .ok (← handleLocalWakeupsList st caller nowEpochSec reqOrigin?)
  if let some params := matchRoutePattern? "/api/control/local-wakeups/:id/claim" rawTarget then
    if req.method == "POST" then
      let cid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      return .ok (← handleLocalWakeupClaim st caller cid nowEpochSec reqOrigin?)
  if let some params := matchRoutePattern? "/api/control/local-wakeups/:id/discard" rawTarget then
    if req.method == "POST" then
      let cid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      return .ok (← handleLocalWakeupDiscard st caller cid nowEpochSec reqOrigin?)

  -- Hosted Stop / Cancel vs Local Interrupt (`POST /api/control/missions/:id/stop`, `/cancel`, `/interrupt`, `SM-07`)
  let transferStop? := matchRoutePattern? "/api/control/missions/:id/transfer-stop" rawTarget
  if let some params := (transferStop?.orElse (fun _ => matchRoutePattern? "/api/control/missions/:id/stop" rawTarget)).orElse
       (fun _ => matchRoutePattern? "/api/control/missions/:id/cancel" rawTarget) then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let .ok expected? := parseStopFence req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
      if transferStop?.isSome && expected?.isNone then
        return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
      let nowIso := formatEpochIso8601Utc nowEpochSec
      let stopStart ← IO.monoMsNow
      let remoteGoal := ((← getMission? st.store mid).map (·.goalMode)).getD false
      if !remoteGoal && expected?.isNone then
        discard <| cancelActiveRemoteJobForMission st.store st.managedStore? st.relayHub? mid "Mission stopped on Core"
      -- A stop request ends the session for its tethers and session-scoped grants even when no run is active.
      if expected?.isNone then revokeSessionScopedMacTethersForMission st.store st.macTether? mid nowEpochSec
      let reason := if remoteGoal then "remote_goal_stopped" else "hosted_stop"
      match ← hostedStopWithReceipt st.store mid nowIso reason false expected? nowEpochSec with
      | .ok (gen, revision) =>
        let stopCommitted ← IO.monoMsNow
        if expected?.isSome then
          syncMacTetherRelaySlots st.store st.macTether? nowEpochSec
          discard <| bumpTetherGen st.macTether?
        if let some mgr := st.warmMgr? then
          OrbBin.ClaudeControl.stopHarnessBefore mgr mid gen
        if remoteGoal then
          if expected?.isNone then discard <| cancelActiveRemoteJobForMission st.store st.managedStore? st.relayHub? mid "Goal stopped on Core"
          let payload := renderCompact (.obj #[("status", .str "stopped"), ("run_generation", JVal.uint64 gen)])
          discard <| appendMissionEvent st.store mid "goal_status" payload nowIso
          if !(← isBroadcastHubBridged st.broadcastHub?) then
            publishControlEvent st.broadcastHub? "goal_status" payload (some mid)
        discard <| OrbCore.SecretAndApproval.reapPrivilegeLeases st.store nowEpochSec
        if expected?.isSome then
          let stopDone ← IO.monoMsNow
          IO.eprintln s!"[handoff] stop_ms={stopCommitted - stopStart} stop_postcommit_ms={stopDone - stopCommitted}"
        return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"run_generation\":{gen},\"state_revision\":{revision}}")
      | .error "transfer_source_changed" => return .ok (mkJson 409 "{\"error\":\"transfer_source_changed\"}")
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error "mission_terminal" =>
        -- The node observer may settle cancellation while the client is stopping
        -- the source. A repeated cancel is acknowledged for that stopped mission.
        if expected?.isNone && cleanPath.endsWith "/cancel" then
          if let some m ← getMission? st.store mid then
            if m.status == "cancelled" then
              return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"run_generation\":{m.runGeneration}}")
        return .ok (mkJson 409 "{\"error\":\"mission_terminal\"}")
      | .error e =>
        if e.startsWith "interrupt_rejected:" || e == "interrupt_cas_lost" || e == "fence_cas_lost" then
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Operator "Run now" (`POST /api/control/missions/:id/force-slot`): start a mission whose job is
  -- queued behind a full node in the node's one extra operator slot (`forceQueuedRemoteJobForMission`),
  -- answering the updated mission like `GET /api/control/missions/:id`.
  if let some params := matchRoutePattern? "/api/control/missions/:id/force-slot" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let idemKey := ((lookupHeaderCI req.headers "idempotency-key").map (·.trimAscii.toString)).getD ""
      let idemScope := s!"force_slot:{mid}:{caller.userId}"
      if !idemKey.isEmpty then
        match ← claimIdempotencySlot st.store idemScope idemKey s!"{nowEpochSec}" with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok (.Replayed rec) => return .ok (mkJson rec.statusCode rec.bodyJson)
        | .ok .InFlight => return .ok (mkJson 409 "{\"error\":\"idempotency_key_in_flight\"}")
        | .ok .Claimed => pure ()
      let finish (code : Nat) (body : String) : IO (Except ByteArray CoreHttpResponse) := do
        if !idemKey.isEmpty then
          if 200 ≤ code && code < 300 then
            discard <| recordOrReplayIdempotency st.store idemScope idemKey code body s!"{nowEpochSec}"
          else
            discard <| refuseIdempotencySlot st.store idemScope idemKey code body s!"{nowEpochSec}"
        return .ok (mkJson code body)
      match ← forceQueuedRemoteJobForMission st.store st.managedStore? st.relayHub? mid caller.isDevOperator nowEpochSec with
      | .error (code, err, msg) =>
        return (← finish code (renderCompact (.obj #[("error", .str err), ("message", .str msg)])))
      | .ok _ =>
        let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
        match ← missionDetailJson st.store mid callerOpt st.bootstrapAdminId with
        | .ok (some body) => return (← finish 200 body)
        | .ok none => return (← finish 404 "{\"error\":\"mission_not_found\"}")
        | .error e => return (← finish 500 s!"\{\"error\":{jsonEscape e}}")

  -- Client status change (`POST /api/control/missions/:id/status`): archive (`acknowledged`),
  -- reopen (`paused`, `awaiting_user`) or mark a stopped mission. Never applied over a live run.
  let transferArchive? := matchRoutePattern? "/api/control/missions/:id/transfer-archive" rawTarget
  if let some params := transferArchive?.orElse (fun _ => matchRoutePattern? "/api/control/missions/:id/status" rawTarget) then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let nextStatus := ((jv.fieldStr? "status").getD "").trimAscii.toString
      if encodeRollbackStatus nextStatus == 255 then
        return .ok (mkJson 400 "{\"error\":\"unsupported_status\"}")
      -- Transfer-archive (`docs/specs/harness-transfer-archive.md`): the caller names the fork that replaces `mid`.
      let successorId := ((jv.fieldStr? "successor_mission_id").getD "").trimAscii.toString
      let transfer := !successorId.isEmpty
      let revision? := jv.fieldNat? "expected_state_revision"
      let generation? := jv.fieldNat? "expected_run_generation"
      if transferArchive?.isSome || (jv.field? "expected_state_revision").isSome || (jv.field? "expected_run_generation").isSome then
        if !transfer || revision?.isNone || generation?.isNone then
          return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
      let targetBackend? := (jv.fieldStr? "expected_successor_backend").map (fun b => b.trimAscii.toString.toLower)
      let targetModel? := (jv.fieldStr? "expected_successor_model").map (fun m => m.trimAscii.toString)
      let targetEffort? := (jv.fieldStr? "expected_successor_effort").map (fun e => e.trimAscii.toString.toLower)
      let hasEffort := (jv.field? "expected_successor_effort").isSome
      let hasModel := (jv.field? "expected_successor_model").isSome
      if hasModel || hasEffort || (jv.field? "expected_successor_backend").isSome then
        if transferArchive?.isNone || (targetBackend?.getD "").isEmpty ||
            (hasModel && (targetModel?.getD "").isEmpty) ||
            (hasEffort && (targetEffort?.getD "").isEmpty) then
          return .ok (mkJson 400 "{\"error\":\"invalid_transfer_target\"}")
      let target? := targetBackend?.map (fun b => OrbCore.Store.TransferTarget.mk b targetModel? targetEffort?)
      if transfer then
        if nextStatus != "acknowledged" then
          return .ok (mkJson 400 "{\"error\":\"successor_requires_archive\"}")
        if (← authorizeMissionOp st caller successorId true).isSome then
          return .ok (mkJson 404 "{\"error\":\"successor_not_found\"}")
      if (jv.field? "durable").isSome && (transferArchive?.isNone || (jv.fieldBool? "durable").isNone) then
        return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
      if (jv.field? "poll_only").isSome && (jv.fieldBool? "durable" != some true || (jv.fieldBool? "poll_only").isNone) then
        return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
      if jv.fieldBool? "durable" == some true then
        if caller.isLegacyUnscoped || caller.isDevOperator then
          return .ok (mkJson 400 "{\"error\":\"durable_owner_required\"}")
        let some rev := revision? | return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
        let some gen := generation? | return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
        let (code, body) ← submitHandoff st.store caller mid successorId rev gen target? nowEpochSec ((jv.fieldBool? "poll_only").getD false)
        return .ok (mkJson code body)
      let (code, body) ← applyMissionStatus st mid nextStatus successorId nowEpochSec revision? generation? target?
      return .ok (mkJson code body)
  dispatchMissionActions st req nowEpochSec rawTarget cleanPath reqOrigin? caller mkJson queueRefusal utcDay

private def dispatchMissionActions
    (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64)
    (rawTarget cleanPath : String) (reqOrigin? : Option String) (caller : CallerPrincipal)
    (mkJson : Nat → String → CoreHttpResponse) (queueRefusal : String → String → CoreHttpResponse) (utcDay : String) :
    IO (Except ByteArray CoreHttpResponse) := do
  if let some params := matchRoutePattern? "/api/control/missions/:id/interrupt" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      match ← reportLocalInterrupt st.store mid s!"{nowEpochSec}" with
      | .ok () => return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid}}")
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error e =>
        if e.startsWith "interrupt_rejected:" || e == "interrupt_cas_lost" then
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Unified Local + Remote Rate-Limit Park & Resume (`SM-06`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/rate-limit/park" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let notBefore := (jv.fieldNat? "not_before").map Nat.toUInt64 |>.getD 0
      let intent : UInt8 :=
        match jv.fieldBool? "resume_intent" with
        | some b => if b then 1 else 0
        | none => ((jv.fieldNat? "resume_intent").getD 1).toUInt8
      match ← parkRateLimit st.store mid notBefore nowEpochSec intent s!"{nowEpochSec}" with
      | .ok () => return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"status\":\"waiting_rate_limit\",\"not_before\":{notBefore},\"resume_intent\":{intent.toNat}}")
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")

  if let some params := matchRoutePattern? "/api/control/missions/:id/rate-limit/resume" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      match ← resumeRateLimit st.store mid nowEpochSec s!"{nowEpochSec}" with
      | .ok () => return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"status\":\"active\"}")
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")

  -- Typed Placement Run Begin (`POST /api/control/missions/:id/runs/begin`, `SM-10`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/runs/begin" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let defRid ← nextUniqueId st "run" nowEpochSec
      let runId := (jv.fieldStr? "run_id").getD defRid
      let callerEp := (jv.fieldNat? "owner_epoch").map Nat.toUInt64 |>.getD 1
      match ← beginMissionRun st.store mid runId s!"{nowEpochSec}" callerEp with
      | .ok res =>
        return .ok (mkJson 201 s!"\{\"run_id\":{jsonEscape res.runId},\"mission_id\":{jsonEscape mid},\"generation\":{res.generation},\"placement_kind\":{jsonEscape res.placementKind}}")
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error e =>
        if e.startsWith "invalid_placement_kind:" then
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")

  -- Deferred Goal Structured Trailer Unpack (`POST /api/control/missions/:id/deferred-unpack`, `SM-05`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/deferred-unpack" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let source := (jv.fieldStr? "source").getD "control"
      match ← unpackDeferredGoal st.store mid source s!"{nowEpochSec}" with
      | .ok n => return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"unpacked\":{n}}")
      | .error "mission_not_found" => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")

  -- Durable Supervision Counters (`GET|POST /api/control/missions/:id/supervision`, `SM-09`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/supervision" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if let some (cCode, cBody) := (← authorizeMissionOp st caller mid (req.method != "GET")) then
      return .ok (mkJson cCode cBody)
    if req.method == "GET" then
      match ← readSupervision st.store mid with
      | .ok (bg, stArms) =>
        return .ok (mkJson 200 s!"\{\"mission_id\":{jsonEscape mid},\"bg_wait_arms\":{bg},\"stall_consecutive_arms\":{stArms}}")
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    else if req.method == "POST" then
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let field := (jv.fieldStr? "counter").getD "bg_wait_arms"
      match ← bumpSupervision st.store mid field s!"{nowEpochSec}" with
      | .ok v => return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"counter\":{jsonEscape field},\"value\":{v}}")
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Mission Opened (`POST /api/control/missions/:id/opened`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/opened" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      match ← mark_mission_opened st.store mid (formatEpochIso8601Utc nowEpochSec) with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok () => return .ok (mkJson 200 "{\"ok\":true}")

  -- Mission Ack-Read (`POST /api/control/missions/:id/ack-read`):
  -- authorized atomic combination of `opened` + `inbox-state/seen/:id` + optional `inbox-digest`.
  if let some params := matchRoutePattern? "/api/control/missions/:id/ack-read" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return .ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}")
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let reqJv ←
        if req.bodySlice.toByteArray.isEmpty then
          pure (JVal.obj #[])
        else
          match OrbBin.Json.parseBytes req.bodySlice.toByteArray with
          | .ok jv => pure jv
          | .error _ => return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      match ← mark_mission_opened st.store mid (formatEpochIso8601Utc nowEpochSec) with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok () => pure ()
      let inboxUidOpt := if caller.isLegacyUnscoped then none else some caller.userId
      let seenJv := (reqJv.field? "seen").getD reqJv
      let explicitCas := (seenJv.field? "expectedVersion").isSome
      let (seenCode, seenBody) ←
        if explicitCas then
          match parseInboxPut s!"seen/{mid}" seenJv with
          | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
          | .ok putReq => putInboxState st.store putReq inboxUidOpt
        else
          let seenKey := s!"seen:{mid}"
          let curVer ← do
            let q ← match inboxUidOpt with
              | none => execParamQuery st.store.askDb "SELECT version FROM inbox_state WHERE entry_key=?1;" #[seenKey]
              | some uid => execParamQuery st.store.askDb "SELECT version FROM user_inbox_state WHERE user_id=?1 AND entry_key=?2;" #[uid, seenKey]
            match q with
            | .ok rs => pure (if rs.size > 1 then ((rs[1]![0]?).bind String.toNat?).getD 0 else 0)
            | .error _ => pure 0
          let stampVal : Int :=
            match seenJv.fieldInt? "stamp" with
            | some s => if s != 0 then s else Int.ofNat (nowEpochSec.toNat * 1000)
            | none => Int.ofNat (nowEpochSec.toNat * 1000)
          let cidVal := ((seenJv.fieldStr? "clientId").filter (!·.isEmpty)).getD "ack-read"
          let seqVal := max 1 ((seenJv.fieldNat? "mutationSeq").getD (nowEpochSec.toNat + 1))
          let putReq : InboxPut := {
            key := seenKey, kind := "seen", payload := "", stamp := stampVal,
            clientId := cidVal, mutationSeq := seqVal, expected := curVer
          }
          let (c1, b1) ← putInboxState st.store putReq inboxUidOpt
          if c1 == 409 then
            let retryVer :=
              match OrbBin.Json.parse b1 with
              | .ok bJv => ((bJv.field? "_versions").bind (·.fieldNat? seenKey)).getD (curVer + 1)
              | .error _ => curVer + 1
            putInboxState st.store { putReq with expected := retryVer } inboxUidOpt
          else
            pure (c1, b1)
      if seenCode != 200 then
        return .ok (mkJson seenCode s!"\{\"ok\":false,\"mission_id\":{jsonEscape mid},\"opened\":true,\"seen\":{seenBody}}")
      let wantDigest : Bool :=
        reqJv.fieldBool? "include_digest" == some true ||
        reqJv.fieldBool? "digest" == some true ||
        (match reqJv.field? "digest" with | some (.obj _) => true | _ => false)
      let digestField ←
        if wantDigest then
          let digestReqJv := match reqJv.field? "digest" with | some (.obj ps) => .obj ps | _ => reqJv
          let (_, _, dBytes) ← handleMissionInboxDigest st.store mid caller.userId digestReqJv
          let dStr := (String.fromUTF8? dBytes).getD "{}"
          pure s!",\"digest\":{dStr}"
        else
          pure ""
      return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"opened\":true,\"seen\":{seenBody}{digestField}}")

  -- Mission Budget, Reset Cadence, VM Concurrency & Bandwidth Pacing (`GET|PUT /api/control/missions/:id/budget`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/budget" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if req.method == "GET" then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let some mRec ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let mf0 ← st.managedRef.get
      let live ← match st.managedStore? with
        | some mst =>
          match ← loadManagedFleet mst mf0.enabled mf0.boatEnabled mf0.dailyCapCents mf0.spentTodayCents mf0.maxConcurrent with
          | .ok l => st.managedRef.set l; pure l
          | .error _ => pure mf0
        | none => pure mf0
      let cfg ← match st.managedStore? with
        | some mst => getMissionBudgetConfig mst mid
        | none => pure { missionId := mid }
      let rendered ← match st.managedStore? with
        | some mst => renderMissionBudgetJsonWithStore mst live cfg mRec.ownerUserId nowEpochSec
        | none => pure (renderMissionBudgetJson live cfg nowEpochSec)
      return .ok (mkJson 200 rendered)
    else if req.method == "PUT" || req.method == "PATCH" then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let some mRec ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let some mst := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let cur ← getMissionBudgetConfig mst mid
      let mut nextCfg := cur
      let mut budgetFieldUpdated := false
      let targetOwnerUid := mRec.ownerUserId
      if let some bv := jv.field? "budget_usd" then
        budgetFieldUpdated := true
        if bv.isNull then
          nextCfg := { nextCfg with budgetDeciMilliUsd? := none, resetPeriod := "total" }
        else
          match parseDeciMilliUsd? bv 0 1000000000 with
          | some dm =>
            nextCfg := { nextCfg with budgetDeciMilliUsd? := some dm }
          | none =>
            return .ok (mkJson 400 "{\"error\":\"invalid_budget\",\"message\":\"budget_usd must be null or between 0 and 100000\"}")
      if let some rpv := jv.field? "budget_reset_period" then
        if !rpv.isNull then
          match rpv.asStr? with
          | some rpRaw =>
            let rp := rpRaw.trimAscii.toString.toLower
            if !isValidBudgetResetPeriod rp then
              return .ok (mkJson 400 "{\"error\":\"invalid_budget_period\",\"message\":\"budget_reset_period must be total, daily, or weekly\"}")
            if nextCfg.budgetDeciMilliUsd?.isNone then
              return .ok (mkJson 400 "{\"error\":\"invalid_budget_period\",\"message\":\"Enable a mission budget (budget_usd) before setting budget_reset_period\"}")
            nextCfg := { nextCfg with resetPeriod := rp }
            budgetFieldUpdated := true
          | none =>
            return .ok (mkJson 400 "{\"error\":\"invalid_budget_period\",\"message\":\"budget_reset_period must be total, daily, or weekly\"}")
      if let some vmv := jv.field? "vm_limits" then
        match validateVmLimitsPatch vmv with
        | .ok vmJson => nextCfg := { nextCfg with vmLimitsJson := vmJson }
        | .error (errCode, errMsg) =>
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape errCode},\"message\":{jsonEscape errMsg}}")
      if let some bwv := jv.field? "bandwidth_limits" then
        match validateBandwidthLimitsPatch bwv with
        | .ok bwJson => nextCfg := { nextCfg with bandwidthLimitsJson := bwJson }
        | .error (errCode, errMsg) =>
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape errCode},\"message\":{jsonEscape errMsg}}")
      nextCfg := { nextCfg with updatedAt := nowEpochSec }
      -- Atomically validate budget carve/floor/un-carve rules and persist inside ONE immediate tx (`FLT-08`).
      if let .error e ← saveMissionBudgetConfigWithCarveCheck mst nextCfg targetOwnerUid nowEpochSec budgetFieldUpdated then
        if e.startsWith "mission_budget_carve_exceeds_parent:" ||
           e.startsWith "mission_budget_below_committed:" ||
           e.startsWith "mission_budget_uncarve_exceeds_parent:" then
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e},\"message\":\"Requested budget violates parent pool headroom or committed spend\"}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      let mf0 ← st.managedRef.get
      let live ← match ← loadManagedFleet mst mf0.enabled mf0.boatEnabled mf0.dailyCapCents mf0.spentTodayCents mf0.maxConcurrent with
        | .ok l => st.managedRef.set l; pure l
        | .error _ => pure mf0
      let savedCfg ← getMissionBudgetConfig mst mid
      let rendered ← renderMissionBudgetJsonWithStore mst live savedCfg targetOwnerUid nowEpochSec
      return .ok (mkJson 200 rendered)

  -- Mission Remote Wait Arm (`POST /api/control/missions/:id/remote-wait`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/remote-wait" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let tape := JsonTape.indexJsonObject req.bodySlice
      let nodeId := (JsonTape.lookupString? tape "node_id").getD ""
      let failedJobId := (JsonTape.lookupString? tape "failed_job_id").getD ""
      let schedOriginJobId := (JsonTape.lookupString? tape "scheduled_origin_job_id").getD ""
      let maxRetries := ((JsonTape.lookupNat? tape "max_retries").getD 10).toUInt32
      let deadlineEpoch := ((JsonTape.lookupNat? tape "deadline_epoch").getD 0).toUInt64
      let termReason := (JsonTape.lookupString? tape "terminal_reason").getD "usage_limit_wait"
      match ← armRemoteMissionWait st.store mid nodeId failedJobId schedOriginJobId maxRetries deadlineEpoch termReason s!"{nowEpochSec}" with
      | .ok () =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape mid},\"node_id\":{jsonEscape nodeId},\"failed_job_id\":{jsonEscape failedJobId}}")
      | .error "remote_wait_invalid_ids" =>
        return .ok (mkJson 400 "{\"error\":\"remote_wait_invalid_ids\"}")
      | .error e =>
        if e.startsWith "mission_not_found:" then
          return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
        if e.startsWith "remote_wait_rejected:" || e == "remote_wait_cas_lost" then
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Mission Remote Replay Step (`POST /api/control/missions/:id/remote-replay`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/remote-replay" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let bodyVal? := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption
      let tape := JsonTape.indexJsonObject req.bodySlice
      let nodeId := (JsonTape.lookupString? tape "node_id").getD ""
      let defCand ← nextUniqueId st "rjob" nowEpochSec
      let candidateJobId := (JsonTape.lookupString? tape "candidate_job_id").getD defCand
      let isSched := (bodyVal?.bind (·.fieldBool? "scheduled_origin")).getD false
      let dispatchOutcome := ((JsonTape.lookupNat? tape "dispatch_outcome").getD 0).toUInt8
      let hasRecHandle := ((JsonTape.lookupNat? tape "has_recovery_handle").getD 0).toUInt8
      let retryFits := ((JsonTape.lookupNat? tape "retry_fits_deadline").getD 1).toUInt8
      match ← stepRemoteMissionReplay st.store mid nodeId candidateJobId isSched dispatchOutcome hasRecHandle retryFits nowEpochSec s!"{nowEpochSec}" with
      | .ok rec =>
        let waitStr := if rec.waitActive then "true" else "false"
        return .ok (mkJson 200 (
          s!"\{\"action\":{rec.action},\"verdict\":{rec.verdict},\"status\":{jsonEscape rec.missionStatus}," ++
          s!"\"terminal_reason\":{jsonEscape rec.terminalReason},\"placement_job_id\":{jsonEscape rec.placementJobId}," ++
          s!"\"scheduled_remote_job_id\":{jsonEscape rec.scheduledRemoteJobId},\"failed_job_id\":{jsonEscape rec.failedJobId}," ++
          s!"\"retries\":{rec.retries},\"replays\":{rec.replays},\"wait_active\":{waitStr}}"
        ))
      | .error "scheduled_recovery_superseded" =>
        return .ok (mkJson 409 "{\"error\":\"scheduled_recovery_superseded\"}")
      | .error "scheduled_recovery_missing_remote_job" =>
        return .ok (mkJson 400 "{\"error\":\"scheduled_recovery_missing_remote_job\"}")
      | .error "remote_wait_not_armed" =>
        return .ok (mkJson 404 "{\"error\":\"remote_wait_not_armed\"}")
      | .error "remote_replay_missing_candidate_job" =>
        return .ok (mkJson 400 "{\"error\":\"remote_replay_missing_candidate_job\"}")
      | .error "remote_replay_invalid_flags" =>
        return .ok (mkJson 400 "{\"error\":\"remote_replay_invalid_flags\"}")
      | .error e =>
        if e.startsWith "mission_not_found:" then
          return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
        if e.startsWith "remote_replay_lifecycle_rejected:" || e == "remote_replay_cas_lost" ||
           e == "remote_replay_run_lifecycle_rejected" || e == "remote_replay_rollback_lifecycle_rejected" ||
           e == "remote_replay_fail_lifecycle_rejected" || e == "remote_replay_rollback_invariant_failed" then
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Stranded Pending & Shared Startup/Runtime Reconciliation (`POST /api/control/missions/reconcile-pending`, `POST /api/control/missions/reconcile`)
  if req.method == "POST" && cleanPath == "/api/control/missions/reconcile-pending" then
    if !caller.isLegacyUnscoped then
      if let some (cCode, cBody) := requireAdminPrincipal caller then
        return .ok (mkJson cCode cBody)
    match ← reconcileStrandedPendingMissions st.store.missionsDb s!"{nowEpochSec}" with
    | .ok n => return .ok (mkJson 200 s!"\{\"ok\":true,\"healed\":{n}}")
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  if req.method == "POST" && cleanPath == "/api/control/missions/reconcile" then
    if !caller.isLegacyUnscoped then
      if let some (cCode, cBody) := requireAdminPrincipal caller then
        return .ok (mkJson cCode cBody)
    match ← runSharedReconcile st.store s!"{nowEpochSec}" with
    | .ok n => return .ok (mkJson 200 s!"\{\"ok\":true,\"reconciled\":{n}}")
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Side-Question Context Staging (`POST /api/control/missions/:id/btw/context`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/btw/context" rawTarget then
    if req.method == "POST" then
      let srcMid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller srcMid true) then
        return .ok (mkJson cCode cBody)
      let some _ ← getMission? st.store srcMid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let manifestId := ((jv.fieldStr? "manifest_id").getD "").trimAscii.toString
      if manifestId.isEmpty then
        return .ok (mkJson 400 "{\"error\":\"missing_manifest_id\"}")
      return .ok (mkJson 200 "{\"ok\":true}")

  -- Side-Question Child Agent (`POST /api/control/missions/:id/btw/agent`)
  -- Read-only `/btw` side sessions bypass project `parallel_missions_cap` and track leases.
  if let some params := matchRoutePattern? "/api/control/missions/:id/btw/agent" rawTarget then
    if req.method == "POST" then
      let srcMid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller srcMid true) then
        return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let hdrIdemKey := (lookupHeaderCI req.headers "idempotency-key").map (·.trimAscii.toString) |>.getD ""
      let (code, body) ← launchBtwSideAgent st caller srcMid jv hdrIdemKey nowEpochSec
      return .ok (mkJson code body)


  -- Mission Fork & Cloud-to-Workspace Handoff (`POST /api/control/missions/:id/fork`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/fork" rawTarget then
    if req.method == "POST" then
      let srcMid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller srcMid true) then
        return .ok (mkJson cCode cBody)
      let jv :=
        if req.bodySlice.len == 0 then JVal.obj #[]
        else match OrbBin.Json.parseBytes req.bodySlice.toByteArray with
          | .ok v => v
          | .error _ => .null
      if jv == .null then
        return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let defNewId ← newUuidV4
      let newMid := (jv.fieldStr? "id").getD defNewId
      let reqBackend? := jv.fieldStr? "backend"
      let reqModelOv? := jv.fieldStr? "model_override"
      let rawEffort? := jv.fieldStr? "model_effort"
      if let some re := rawEffort? then
        let trimmedRe := re.trimAscii.toString
        if !trimmedRe.isEmpty then
          let checkBack := reqBackend?.orElse (fun _ => some "codex")
          if (normalizeModelEffortForBackend checkBack trimmedRe).isNone then
            return .ok (mkJson 400 s!"\{\"error\":\"unsupported_model_effort\",\"effort\":{jsonEscape trimmedRe}}")
      let explicitForkRn? := (jv.fieldStr? "remote_node_id").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      let rawWd? := jv.fieldStr? "working_directory"
      let remoteNodeId? ←
        if explicitForkRn?.isSome then pure explicitForkRn?
        else if rawWd?.isNone then resolveMissionRemoteNode? st.store st.managedStore? srcMid
        else pure none
      let isRemoteTarget :=
        match remoteNodeId? with
        | some rn =>
          let t := rn.trimAscii.toString
          !t.isEmpty && t != "local"
        | none => false
      let (_, staticNodes) ← loadStaticRemoteNodes
      let (forkTKind, forkNAdmin) :=
        classifyMissionPlacementTarget false (if isRemoteTarget then "remote" else "local") remoteNodeId? #[] staticNodes
      if let some (cCode, cBody) := checkPlacementForCaller caller forkTKind forkNAdmin then
        return .ok (mkJson cCode cBody)
      let confinedWdRes : Except String (Option String) ← do
        match rawWd? with
        | none => pure (.ok none)
        | some wd =>
          let t := wd.trimAscii.toString
          if t.isEmpty then pure (.ok none)
          else if isRemoteTarget then
            if t.toList.any (fun c => c.toNat == 0) || (t.splitOn "/").any (· == "..") then
              pure (.error "invalid_working_directory")
            else
              pure (.ok (some t))
          else
            match ← confineWorkingDirectory st.cfg.workingDir t with
            | .ok safe => pure (.ok (some safe))
            | .error e => pure (.error e)
      let .ok safeWd? := confinedWdRes
        | return .ok (mkJson 400 "{\"error\":\"invalid_working_directory\"}")
      let defaultSafeBase ← do
        match ← confineWorkingDirectory st.cfg.workingDir st.cfg.workingDir with
        | .ok b => pure b
        | .error _ => pure st.cfg.workingDir
      let sideQ := (jv.fieldBool? "side_question").getD false
      let sidePrompt? := jv.fieldStr? "prompt"
      let nowIso := formatEpochIso8601Utc nowEpochSec
      let mut archive? : Option ForkArchiveIntent := none
      if let some archive := jv.field? "archive_after_fork" then
        let some rev := archive.fieldNat? "expected_state_revision"
          | return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
        let some gen := archive.fieldNat? "expected_run_generation"
          | return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
        let backend := (reqBackend?.getD "").trimAscii.toString.toLower
        if newMid.trimAscii.isEmpty || newMid == srcMid || jv.fieldStr? "id" != some newMid ||
            jv.fieldStr? "idempotency_key" != some newMid || backend.isEmpty ||
            sideQ || sidePrompt?.isSome || (jv.field? "replacement").isSome ||
            (jv.field? "replace_message_id").isSome then
          return .ok (mkJson 400 "{\"error\":\"invalid_transfer_fence\"}")
        if caller.isLegacyUnscoped || caller.isDevOperator then
          return .ok (mkJson 400 "{\"error\":\"durable_owner_required\"}")
        else
          let model? := (reqModelOv?.map (·.trimAscii.toString)).filter (!·.isEmpty)
          let effort? := (rawEffort?.map (·.trimAscii.toString.toLower)).filter (!·.isEmpty)
          archive? := some {
            id := (← newUuidV4)
            sessionEpoch := caller.sessionEpoch
            revision := rev
            generation := gen
            target := TransferTarget.mk backend model? effort?
            now := nowEpochSec
          }
      let forkReq : ForkMissionRequest := {
        archive? := archive?
        sourceMissionId := srcMid
        newMissionId := newMid
        targetBackend? := reqBackend?
        modelOverride? := reqModelOv?
        modelEffort? := rawEffort?.map (fun s => s.trimAscii.toString.toLower)
        workingDir? := safeWd?
        remoteNodeId? := remoteNodeId?
        title? := jv.fieldStr? "title"
        sideQuestion := sideQ
        sidePrompt? := sidePrompt?
        replaceMessageId? := jv.fieldStr? "replace_message_id"
        replacement? := jv.fieldStr? "replacement"
        ownerUserId := caller.userId
        nowAt := nowIso
      }
      match ← forkOrHandoffMission st.store defaultSafeBase forkReq with
      | .error (code, msg) =>
        return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
      | .ok out =>
        let cleanupUnbornFork : IO Unit := discardUnbornMission st.store out.missionId
        let dispatchPrompt? : Option String :=
          match forkReq.replacement?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
          | some r => some r
          | none => forkReq.sidePrompt?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
        let mut effStatus := "awaiting_user"
        let mut effStateRev : Nat := 1
        let mut effRemoteNodeId? := out.remoteNodeId?
        let mut effTagsJson := out.tagsJson
        if let some promptText := dispatchPrompt? then
          if out.placementKind != "client" then
            if let some tSink := st.telemetrySink? then
              let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
              let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
              observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? out.missionId promptText nowEpochSec
            match st.remoteSup?, out.remoteNodeId? with
            | some sup, some targetNode =>
              let targetLower := targetNode.trimAscii.toString.toLower
              let isAutoManagedTarget := targetLower == "auto-managed" || targetLower.startsWith "auto-managed:"
              if isAutoManagedTarget && st.managedStore?.isSome then
                let (_, proxyBase) ← resolveRemoteCallbackUrls sup targetNode
                if let .error pErr := validateRemoteLaunchPlan out.backend promptText proxyBase then
                  cleanupUnbornFork
                  return .ok (mkJson (remoteDispatchHttpStatus pErr) s!"\{\"error\":{jsonEscape pErr}}")
              let (resolvedNode, rentedVmId) ← match ← resolveOrProvisionAutoManagedTarget st caller out.missionId out.ownerUserId out.project targetNode jv nowEpochSec with
                | .ok pair => pure pair
                | .error (errCode, errBody) =>
                  cleanupUnbornFork
                  return .ok (mkJson errCode errBody)
              let resolvedNode ← match ← resolveDirectTargetOrHungError st out.missionId resolvedNode with
                | .ok n => pure n
                | .error (errCode, errBody) =>
                  if !rentedVmId.isEmpty then
                    if let some mst := st.managedStore? then
                      let mf0 ← st.managedRef.get
                      discard <| runConfiguredManagedLifecycle mst
                        { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
                  cleanupUnbornFork
                  return .ok (mkJson errCode errBody)
              if !rentedVmId.isEmpty then
                effRemoteNodeId? := some resolvedNode
                effTagsJson ← updateMissionBoundManagedNode st.store out.missionId resolvedNode nowIso
              let effModel :=
                if (out.backend == "opencode" || out.backend == "pi") && out.modelOverride.trimAscii.toString.isEmpty then "builtin/smart"
                else out.modelOverride
              let spec : RemoteTurnSpec := {
                missionId        := out.missionId
                targetNodeId     := resolvedNode
                backend          := out.backend
                modelOverride    := effModel
                modelEffort      := out.modelEffort
                workingDirectory := out.workingDirectory
                project          := out.project
                ownerUserId      := out.ownerUserId
                authorityMode    := out.authorityMode
                placementKind    := out.placementKind
                tagsJson         := effTagsJson
                prompt           := promptText
                resumeSessionId? := none
                sideQuestion     := sideQ
              }
              match ← submitRemoteMissionTurn st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir spec nowEpochSec with
              | .ok _ =>
                effStatus := ((← getMission? st.store out.missionId).map (·.status)).getD "active"
                effStateRev := 2
              | .error dispErr =>
                if dispErr.startsWith "remote_dispatch_uncertain:" || dispErr.startsWith "remote_accept_persist_failed:" then
                  discard <| execParamQuery st.store.missionsDb
                    "UPDATE missions SET status='pending',updated_at=?2 WHERE id=?1 AND status='awaiting_user';"
                    #[out.missionId, nowIso]
                  effStatus := "pending"
                else
                  if !rentedVmId.isEmpty then
                    if let some mst := st.managedStore? then
                      let mf0 ← st.managedRef.get
                      discard <| runConfiguredManagedLifecycle mst
                        { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
                  cleanupUnbornFork
                  return .ok (mkJson (launchRefusalHttpStatus dispErr) (remoteDispatchErrorBody dispErr (← vpnExitShortageNote st dispErr)))
            | _, none =>
              let effModel :=
                if (out.backend == "opencode" || out.backend == "pi") && out.modelOverride.trimAscii.toString.isEmpty then "builtin/smart"
                else out.modelOverride
              let spawned? ← maybeSpawnWarmHarnessTurn
                st caller out.placementKind out.missionId out.backend out.workingDirectory
                promptText effModel out.modelEffort "supervised" "" false
              if spawned?.isSome then
                effStatus := "active"
            | none, some _ => pure ()
        if let some sIdx := st.searchIdx? then
          discard <| indexConversation sIdx out.missionId out.title
        let rnJson := match effRemoteNodeId? with | some rn => jsonEscape rn | none => "null"
        let modOvJson := if out.modelOverride.isEmpty then "null" else jsonEscape out.modelOverride
        let effJson := if out.modelEffort.isEmpty then "null" else jsonEscape out.modelEffort
        let cloudTurnsStr := if out.usedCloudTurns then "true" else "false"
        let freshWsStr := if out.freshWorkspace then "true" else "false"
        let dispForkProj :=
          if out.project.isEmpty then "null"
          else if caller.isLegacyUnscoped then jsonEscape out.project
          else if out.project.startsWith (caller.userId ++ ":") then jsonEscape (out.project.drop (caller.userId.length + 1)).toString
          else jsonEscape out.project
        let body :=
          s!"\{\"id\":{jsonEscape out.missionId},\"title\":{jsonEscape out.title},\"status\":{jsonEscape effStatus}," ++
          s!"\"backend\":{jsonEscape out.backend},\"model_override\":{modOvJson},\"model_effort\":{effJson}," ++
          s!"\"project\":{dispForkProj},\"folder\":{jsonEscape out.folder},\"placement_revision\":1," ++
          s!"\"working_directory\":{jsonEscape out.workingDirectory},\"remote_node_id\":{rnJson}," ++
          s!"\"placement_kind\":{jsonEscape out.placementKind}," ++
          s!"\"forked_from\":{jsonEscape out.forkedFrom},\"turns_copied\":{out.turnsCopied}," ++
          s!"\"used_cloud_turns\":{cloudTurnsStr},\"fresh_workspace\":{freshWsStr}," ++
          s!"\"state_revision\":{effStateRev},\"tags\":{effTagsJson}}"
        return .ok (mkJson 201 body)

  -- Mission Machine Transfer (`GET|POST /api/control/missions/:id/machine-transfer`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/machine-transfer" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if let some (cCode, cBody) := (← authorizeMissionOp st caller mid (req.method != "GET")) then
      return .ok (mkJson cCode cBody)
    let isAdminCaller := !caller.disabled && (caller.role == "admin" || caller.isLegacyUnscoped)
    let callerUid? := if caller.isLegacyUnscoped then none else some caller.userId
    if req.method == "GET" then
      let (code, body) ← OrbCore.MachineTransfer.handleMachineTransferGet
        st.store st.managedStore? st.relayHub? mid callerUid? isAdminCaller nowEpochSec
      return .ok (mkJson code body)
    else if req.method == "POST" then
      let bodyBytes := req.bodySlice.toByteArray
      let hasOp := match OrbBin.Json.parseBytes bodyBytes with
        | .ok jv => ((jv.fieldStr? "op").getD "").trimAscii.toString != ""
        | .error _ => false
      if hasOp then
        let (code, body) ← OrbCore.MachineTransfer.handleMachineTransferPost
          st.store st.managedStore? st.relayHub? st.cfg.workingDir mid caller.userId isAdminCaller bodyBytes (formatEpochIso8601Utc nowEpochSec)
        return .ok (mkJson code body)
      -- Legacy compatibility path when `op` is omitted
      let tape := JsonTape.indexJsonObject req.bodySlice
      let dest := (JsonTape.lookupString? tape "destination").getD "local"
      let (_, staticNodes) ← loadStaticRemoteNodes
      let (txTKind, txNAdmin) := classifyMissionPlacementTarget (dest == "client") "remote" (some dest) #[] staticNodes
      if let some (cCode, cBody) := checkPlacementForCaller caller txTKind txNAdmin then
        return .ok (mkJson cCode cBody)
      let defRk ← nextUniqueId st "rk" nowEpochSec
      let reqKey := (JsonTape.lookupString? tape "request_key").getD defRk
      let srcRev := (JsonTape.lookupString? tape "source_revision").getD ""
      let srcGen := ((JsonTape.lookupNat? tape "source_generation").getD 0).toUInt64
      let txId ← nextUniqueId st "tx" nowEpochSec
      let txRec : TransferRecord := {
        id := txId, missionId := mid, requestKey := reqKey, revision := 0,
        phase := "preparing", destination := dest, sourceRevision := srcRev,
        sourceGeneration := srcGen, generation := 0, createdAt := s!"{nowEpochSec}"
      }
      match ← startMachineTransfer st.store txRec with
      | .ok out => return .ok (mkJson 201 s!"\{\"id\":{jsonEscape out.id},\"generation\":{out.generation},\"phase\":\"preparing\"}")
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")

  -- Mission Shares (`GET|POST /api/control/missions/:id/shares`, `DELETE /api/control/missions/:id/shares/:user_id`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/shares/:user_id" rawTarget then
    if req.method == "DELETE" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let targetUid := (params.find? (fun p => p.1 == "user_id")).map Prod.snd |>.getD ""
      if !caller.isLegacyUnscoped then
        let (exists_, isOwner, isPart) ← getMissionRelationship st.store mid caller.userId
        if !exists_ || (!isOwner && !isPart) then
          return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
        if !isOwner && targetUid != caller.userId then
          return .ok (mkJson 403 "{\"error\":\"owner_required\"}")
      match ← removeMissionShareRecord st.store mid targetUid with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ => return .ok (mkJson 200 "{\"ok\":true}")

  if let some params := matchRoutePattern? "/api/control/missions/:id/shares" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if req.method == "GET" then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      match ← listMissionSharesJson st.store mid with
      | .ok body => return .ok (mkJson 200 body)
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    else if req.method == "POST" then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let uname := ((jv.fieldStr? "username").getD "").trimAscii.toString
      if uname.isEmpty then
        return .ok (mkJson 400 "{\"error\":\"missing_username\"}")
      let some mRec ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let effOwnerId := if !mRec.ownerUserId.isEmpty then mRec.ownerUserId else caller.userId
      match ← addMissionShareByUsername st.store mid effOwnerId uname s!"{nowEpochSec}" with
      | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
      | .ok sh =>
        return .ok (mkJson 201 s!"\{\"mission_id\":{jsonEscape sh.missionId},\"user_id\":{jsonEscape sh.userId},\"username\":{jsonEscape sh.username},\"created_at\":{jsonEscape sh.createdAt}}")

  -- Mission Archive (`POST /api/control/missions/:id/archive`) & Mission Proxy Token (`POST /api/control/missions/:id/proxy-token`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/archive" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let arch := (jv.fieldBool? "archived").getD true
      let some mRec ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let curTags : Array String :=
        match OrbBin.Json.parse mRec.tagsJson with
        | .ok (.arr xs) => xs.filterMap JVal.asStr?
        | _ => #[]
      let nextTags :=
        let base := curTags.filter (· != "archived")
        if arch then base.push "archived" else base
      let nextTagsJson := "[" ++ String.intercalate "," (nextTags.toList.map jsonEscape) ++ "]"
      match ← execParamQuery st.store.missionsDb
        "UPDATE missions SET tags=?2, state_revision=state_revision+1, updated_at=?3 WHERE id=?1;"
        #[mid, nextTagsJson, formatEpochIso8601Utc nowEpochSec] with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ =>
        if arch then
          if let some mc := st.managedStore? then
            OrbCore.Previews.stopAllPreviewsForMission st.store st.relayHub? mc mid nowEpochSec
        return .ok (mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape mid},\"archived\":{if arch then "true" else "false"}}")

  -- Managed Mission Previews (`GET /api/previews`, `DELETE /api/previews/:id`)
  if req.method == "GET" && cleanPath == "/api/previews" then
    let rawQ := OrbCore.Previews.rawQueryOfTarget rawTarget
    let mid? := OrbCore.Previews.extractQueryParam? rawQ "mission_id"
    if let some mid := mid? then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
    else if !caller.isLegacyUnscoped && caller.role != "admin" then
      return .ok (mkJson 403 "{\"error\":\"admin_required\"}")
    let recs ← OrbCore.Previews.listPreviewRecords st.store mid? nowEpochSec
    let pubBase ← OrbCore.Previews.resolvePublicBaseUrl
    return .ok (mkJson 200 (renderCompact (.obj #[("previews", .arr (recs.map (·.toJson pubBase none)))])))

  if let some params := matchRoutePattern? "/api/previews/:id" rawTarget then
    if req.method == "DELETE" then
      let pid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let some mc := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"preview_backend_unavailable\"}")
      match ← OrbCore.Previews.lookupPreviewRecord? st.store pid nowEpochSec with
      | none => return .ok (mkJson 200 (renderCompact (.obj #[("ok", .bool true), ("id", .str pid), ("stopped", .bool false)])))
      | some pRec =>
        if let some (cCode, cBody) := (← authorizeMissionOp st caller pRec.missionId true) then
          return .ok (mkJson cCode cBody)
        match ← OrbCore.Previews.stopMissionPreview st.store st.relayHub? mc pid nowEpochSec with
        | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
        | .ok stopped => return .ok (mkJson 200 (renderCompact (.obj #[("ok", .bool true), ("id", .str pid), ("stopped", .bool stopped)])))

  if let some params := matchRoutePattern? "/api/control/missions/:id/proxy-token" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let some mRec ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let ownerUid := if !mRec.ownerUserId.isEmpty then mRec.ownerUserId else caller.userId
      let exp := nowEpochSec + 86400
      match ← mintMissionProxyToken st.store mid ownerUid exp with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok pTok =>
        let request := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD .null
        let harness := (request.fieldStr? "harness").getD ""
        let model := (request.fieldStr? "model").getD mRec.modelOverride
        let catalog ← if harness == "pi" then
            OrbCore.RemoteDispatch.piCatalogFor st.store ownerUid st.bootstrapAdminId
              (OrbBin.HarnessProxy.normalizePiModelKey model)
          else pure #[]
        let keys := OrbBin.HarnessProxy.policyKeys harness model catalog
        let policies ← if keys.isEmpty then pure #[] else
          harnessModelPolicies st.store st.cfg.workingDir (← st.chainsRef.get) ownerUid keys
        return .ok (mkJson 201 (renderCompact (.obj #[("mission_id", .str mid), ("token", .str pTok),
          ("expires_at", .uint64 exp), ("model_policies", OrbBin.HarnessProxy.modelPoliciesJson policies)])))

  -- Google AI Ultra plan sign-ins on Antigravity accounts (`/api/google-ai-plan…`).
  if let some (code, body) ← handleGoogleAiPlan st caller req cleanPath nowEpochSec then
    return .ok (mkJson code body)

  -- Antigravity on Core accounts for a mission on the user's computer (`orb-locald`). Each turn
  -- asks for a grant; Core chooses the account then, so an exhausted or parked one is replaced.
  if let some params := matchRoutePattern? "/api/control/missions/:id/antigravity-grant" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let (code, body) ← issueLocalAntigravityGrant st caller mid req nowEpochSec
      return .ok (mkJson code body)
  if let some params := matchRoutePattern? "/api/control/missions/:id/google-ai-plan-grant" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let (code, body) ← issueLocalPlanGrant st caller mid req nowEpochSec
      return .ok (mkJson code body)
  if let some params := matchRoutePattern? "/api/control/missions/:id/antigravity-outcome" rawTarget then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let (code, body) ← recordLocalAntigravityOutcome st caller mid req nowEpochSec
      return .ok (mkJson code body)

  -- Mission Messages & Files (`GET /api/control/missions/:id/messages`, `/files`; `/events` handled by cursor-paginated `X-Orb-Events-Protocol: 1` below)
  if let some params := matchRoutePattern? "/api/control/missions/:id/messages" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if mid != "search" && req.method == "GET" then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let effSeqExpr := "(CASE WHEN COALESCE(seq,0)>0 THEN seq ELSE COALESCE(sequence,0) END)"
      let rows ← execParamQuery st.store.missionsDb
        (s!"SELECT {effSeqExpr} AS seq, event_type, " ++
         "CASE WHEN COALESCE(payload,'')<>'' AND COALESCE(payload,'')<>'{}' THEN payload ELSE json_object('content',COALESCE(content,'')) END AS payload, " ++
         s!"COALESCE(NULLIF(created_at,''),timestamp,'') AS created_at FROM mission_events WHERE mission_id=?1 AND event_type='user_message' ORDER BY {effSeqExpr} ASC, id ASC;") #[mid]
      return .ok (mkJson 200 (match rows with | .ok rs => rowsToJsonArray rs | .error _ => "[]"))

  if let some params := matchRoutePattern? "/api/control/missions/:id/files" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      return .ok (mkJson 200 "{\"entries\":[]}")

  -- Mission Health Verdict (`GET /api/control/missions/:id/health`, `SM-01`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/health" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let sql :=
        "SELECT m.status,COALESCE(m.terminal_reason,''),m.orphaned_at,m.superseded_by_mission_id," ++
        "m.placement_kind,m.node_boot_epoch,m.state_revision," ++
        "COALESCE(e.terminal_reason,''),COALESCE(e.summary,''),COALESCE(e.artifact_ref,''),COALESCE(e.recorded_at,'')," ++
        "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal')," ++
        "(SELECT COUNT(*) FROM mission_events ev WHERE ev.mission_id=m.id)," ++
        "(SELECT COUNT(*) FROM mission_continuations c WHERE c.mission_id=m.id AND c.phase=1)," ++
        "COALESCE(e.verified,1),m.run_generation " ++
        "FROM missions m LEFT JOIN mission_terminal_evidence e ON e.mission_id = m.id WHERE m.id=?1;"
      match ← execParamQuery st.store.missionsDb sql #[mid] with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok rs =>
        if rs.size ≤ 1 then
          return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
        let r := rs[1]!
        let status := r[0]?.getD ""
        let mReason := r[1]?.getD ""
        let orphAt := r[2]?.getD ""
        let superBy := r[3]?.getD ""
        let placeKind := r[4]?.getD "managed"
        let rowBoot := ((r[5]?.bind String.toNat?).getD 1).toUInt64
        let stateRev := (r[6]?.bind String.toNat?).getD 1
        let evReason := r[7]?.getD ""
        let evSummary := r[8]?.getD ""
        let evArtifact := r[9]?.getD ""
        let evRecorded := r[10]?.getD ""
        let liveRuns := (r[11]?.bind String.toNat?).getD 0
        let evCnt := (r[12]?.bind String.toNat?).getD 0
        let armedWakeups := (r[13]?.bind String.toNat?).getD 0
        let evVerified := ((r[14]?.bind String.toNat?).getD 1) != 0
        let inference ← if status == "active" then
          readInferenceLabel st.store mid ((r[15]?.bind String.toNat?).getD 0)
        else pure ""
        let effReason := if !evReason.isEmpty then evReason else mReason
        let hasEv := !evRecorded.isEmpty || !evReason.isEmpty
        let verdict := deriveMissionHealthVerdict
          status effReason orphAt superBy placeKind
          (rowBoot == st.store.bootEpoch) false (liveRuns > 0) (evCnt > 0) (armedWakeups > 0) hasEv
        let evJson :=
          if hasEv then
            s!"\{\"terminal_reason\":{jsonEscape evReason},\"summary\":{jsonEscape evSummary},\"artifact_ref\":{jsonEscape evArtifact},\"verified\":{if evVerified then "true" else "false"},\"recorded_at\":{jsonEscape evRecorded}}"
          else "null"
        let (bgArms, stallArms) ← match ← readSupervision st.store mid with | .ok p => pure p | .error _ => pure (0, 0)
        return .ok (mkJson 200 (
          s!"\{\"mission_id\":{jsonEscape mid},\"status\":{jsonEscape status},\"health_verdict\":{jsonEscape verdict}," ++
          s!"\"inference_activity\":{jsonEscape inference},\"state_revision\":{stateRev},\"bg_wait_arms\":{bgArms},\"stall_consecutive_arms\":{stallArms},\"terminal_evidence\":{evJson}}"
        ))

  -- Bootstrap Bundle (`GET /api/control/bootstrap`): `{missions, projects, inbox_state}` in 1 authorized response.
  if cleanPath == "/api/control/bootstrap" && req.method == "GET" then
    let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
    let qParams := parseQueryParams rawTarget
    let qLookup (k : String) : Option String :=
      (qParams.find? (fun p => p.1 == k)).bind (fun p => percentDecodeStrict p.2)
    let allParam? := (qLookup "all").map (·.trimAscii.toString.toLower)
    let includeArchived := allParam? == some "true" || allParam? == some "1"
    let filter : MissionListFilter := {
      limit?           := (qLookup "limit").bind String.toNat? |>.orElse (fun _ => some 500)
      updatedSince?    := (qLookup "updated_since").orElse (fun _ => qLookup "since_updated_at")
      includeArchived  := includeArchived
      bootstrapAdminId := st.bootstrapAdminId
    }
    let missionsJson ← match ← listMissionsJson st.store none callerOpt filter with
      | .ok j => pure j
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    let projectsArr ← listProjectsJVal st.store caller.userId st.bootstrapAdminId caller.isLegacyUnscoped includeArchived
    let projectsJson := renderCompact (.arr projectsArr)
    let inboxStateJson ← match ← readInboxStateJson st.store callerOpt with
      | .ok j => pure j
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    return .ok (mkJson 200 s!"\{\"missions\":{missionsJson},\"projects\":{projectsJson},\"inbox_state\":{inboxStateJson}}")

  -- Missions Collection (`GET|POST /api/control/missions`)
  if cleanPath == "/api/control/missions" then
    if req.method == "GET" then
      let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
      let qParams := parseQueryParams rawTarget
      let qLookup (k : String) : Option String :=
        (qParams.find? (fun p => p.1 == k)).bind (fun p => percentDecodeStrict p.2)
      let rawProjF? := (qLookup "project").orElse (fun _ => qLookup "project_slug")
      let unassignedOnly := (qLookup "unassigned") == some "true" || rawProjF? == some "__unassigned__"
      let statusRaw := (qLookup "status").getD ""
      let statusesArr :=
        if statusRaw.trimAscii.toString.isEmpty then #[]
        else (statusRaw.splitOn ",").toArray.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      let allParam? := (qLookup "all").map (·.trimAscii.toString.toLower)
      let includeArchived := allParam? == some "true" || allParam? == some "1"
      let filter : MissionListFilter := {
        limit?           := (qLookup "limit").bind String.toNat?
        offset?          := (qLookup "offset").bind String.toNat?
        updatedSince?    := (qLookup "updated_since").orElse (fun _ => qLookup "since_updated_at")
        statusesFilter   := statusesArr
        sidebar := qLookup "sidebar" == some "true"
        includeAncestors := qLookup "include_ancestors" == some "true"
        includeArchived  := includeArchived
        bootstrapAdminId := st.bootstrapAdminId
        project?         := if unassignedOnly then none else rawProjF?.filter (!·.isEmpty)
        unassignedOnly   := unassignedOnly
        folder?          := (qLookup "folder").map normalizeMissionFolder
        folderPrefix?    := (qLookup "folder_prefix").map normalizeMissionFolder
        track?           := (qLookup "track").filter (!·.isEmpty)
        tag?             := (qLookup "tag").filter (!·.isEmpty)
        originSessionId? := (qLookup "origin_session_id").filter (!·.isEmpty)
        workspaceId?     := (qLookup "workspace_id").filter (!·.isEmpty)
      }
      match ← listMissionsJson st.store none callerOpt filter with
      | .ok j => return .ok (mkJson 200 j)
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    else if req.method == "POST" then
      let bodyVal? := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption
      if let some bJv := bodyVal? then
        if let some cloudSel := bJv.field? "cloud" then
          if !cloudSel.isNull then
            let cHub ← match st.cloudHub? with | some h => pure h | none => newCloudRuntimeHub
            let (cCode, cCtype, cBody) ← handleCloudMissionCreate
              cHub st.store st.broadcastHub? st.cfg.port
              caller.userId caller.username st.bootstrapAdminId
              (caller.isLegacyUnscoped || caller.role == "admin") caller.isLegacyUnscoped
              bJv cloudSel
            return .ok { status := cCode, contentType := cCtype, corsOrigin? := reqOrigin?, body := cBody }
      let hdrIdemKey := (lookupHeaderCI req.headers "idempotency-key").map (·.trimAscii.toString) |>.getD ""
      let bodyIdemKey := (bodyVal?.bind (·.fieldStr? "idempotency_key")).map (·.trimAscii.toString) |>.getD ""
      let idemKey := if !hdrIdemKey.isEmpty then hdrIdemKey else bodyIdemKey
      let createScope := if caller.isLegacyUnscoped then "missions_create" else "missions_create:" ++ caller.userId
      if !idemKey.isEmpty then
        match ← claimIdempotencySlot st.store createScope idemKey s!"{nowEpochSec}" with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok (.Replayed rec) => return .ok (mkJson rec.statusCode rec.bodyJson)
        | .ok .InFlight => return .ok (mkJson 409 "{\"error\":\"idempotency_key_in_flight\"}")
        | .ok .Claimed => pure ()
      let abortIdem : IO Unit :=
        if !idemKey.isEmpty then discard <| abortIdempotencySlot st.store createScope idemKey else pure ()
      -- A refusal reached after real work (placement, lease, dispatch) keeps its answer for a
      -- short window instead of releasing the key: a transport retry of this request then gets
      -- the same refusal back and creates nothing. Stamped at the time of the refusal.
      let claimedMs ← IO.monoMsNow
      let refuseIdem (status : Nat) (body : String) : IO Unit := do
        if !idemKey.isEmpty then
          let elapsedSecs := ((← IO.monoMsNow) - claimedMs) / 1000
          discard <| refuseIdempotencySlot st.store createScope idemKey status body
            s!"{nowEpochSec.toNat + elapsedSecs}"
      let tape := JsonTape.indexJsonObject req.bodySlice
      let defMid ← newUuidV4
      let mid := (JsonTape.lookupString? tape "id").getD defMid
      if !isSafeMissionId mid then
        abortIdem
        return .ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}")
      let title := (bodyVal?.bind (·.fieldStr? "title")).getD "New Mission"
      let backend := (JsonTape.lookupString? tape "backend").getD "codex"
      let rawEffort := (JsonTape.lookupString? tape "model_effort").getD ""
      let normEffort ←
        if rawEffort.trimAscii.toString.isEmpty then pure ""
        else match normalizeModelEffortForBackend (some backend) rawEffort with
          | some eff => pure eff
          | none => pure "__REJECT_EFFORT__"
      if normEffort == "__REJECT_EFFORT__" then
        abortIdem
        return .ok (mkJson 400 s!"\{\"error\":\"unsupported_model_effort\",\"backend\":{jsonEscape backend},\"effort\":{jsonEscape rawEffort}}")
      let controller := (bodyVal?.bind (·.fieldBool? "controller")).getD false
      let rawProjSlug := ((JsonTape.lookupString? tape "project_slug").orElse (fun _ => JsonTape.lookupString? tape "project")).getD ""
      let projSlugRes : Except String String :=
        if rawProjSlug.isEmpty || caller.isLegacyUnscoped then .ok rawProjSlug
        else match scopeProjectSlug caller.userId st.bootstrapAdminId rawProjSlug with
          | some sp => .ok sp
          | none => .error "invalid_project"
      let .ok projSlug := projSlugRes
        | do
          abortIdem
          if controller && validProjectSlug rawProjSlug && rawProjSlug.contains ':' then
            return .ok (mkJson 404 "{\"error\":\"not_found\"}")
          return .ok (mkJson 400 "{\"error\":\"invalid_project\"}")
      if controller && projSlug.isEmpty then
        abortIdem
        return .ok (mkJson 400 "{\"error\":\"no_project\"}")
      -- Nomination must not adopt a project whose ownership predates this request.
      if controller && !caller.isLegacyUnscoped && caller.role != "admin" then
        let .ok rows ← execParamQuery st.store.projectsDb
            "SELECT COALESCE(o.owner_user_id,'') FROM projects p LEFT JOIN project_owners o ON o.slug=p.slug WHERE p.slug=?1;" #[projSlug]
          | do abortIdem; return .ok (mkJson 500 "{\"error\":\"db_error\"}")
        if rows.size > 1 && cell rows[1]! 0 != caller.userId then
          abortIdem
          return .ok (mkJson 404 "{\"error\":\"not_found\"}")
      let track := (JsonTape.lookupString? tape "track").getD ""
      let repo := ((JsonTape.lookupString? tape "github_pr").orElse (fun _ => JsonTape.lookupString? tape "repo")).getD ""
      let some diskGib := OrbCore.NodeLiveness.estimateGiB? (bodyVal?.getD .null) maxReservedDiskGib
        | do
          abortIdem
          return .ok (mkJson 400 "{\"error\":\"invalid_estimated_disk_gib\"}")
      let writerFlag? := bodyVal?.bind (·.fieldBool? "writer")
      let baseReqTags : Array String :=
        match bodyVal?.bind (·.fieldArr? "tags") with
        | some xs => xs.filterMap (fun v => match v with | .str s => some s | _ => none)
        | none => #[]
      let bodyRemoteNodeId? := (JsonTape.lookupString? tape "remote_node_id").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      let tagRemoteNodes : Array String := baseReqTags.filterMap fun t =>
        if t.startsWith "remote-node:" || t.startsWith "remote_node:" then
          let v := (t.drop 12).trimAscii.toString
          if v.isEmpty then none else some v
        else none
      let distinctTagNodes := tagRemoteNodes.foldl (init := (#[] : Array String)) fun acc n =>
        if acc.any (fun x => x.toLower == n.toLower) then acc else acc.push n
      if distinctTagNodes.size > 1 then
        abortIdem
        return .ok (mkJson 400 "{\"error\":\"conflicting_remote_node_placement\"}")
      if let (some bn, some tn) := (bodyRemoteNodeId?, distinctTagNodes[0]?) then
        if bn.toLower != tn.toLower then
          abortIdem
          return .ok (mkJson 400 "{\"error\":\"conflicting_remote_node_placement\"}")
      let rawCanonicalNode? := bodyRemoteNodeId?.orElse (fun _ => distinctTagNodes[0]?)
      let isNonRemoteSentinel (s : String) : Bool :=
        let l := s.trimAscii.toString.toLower
        l == "local" || l == "client"
      let remoteNodeId? := rawCanonicalNode?.filter (!isNonRemoteSentinel ·)
      let cleanBaseTags := baseReqTags.filter (fun t => !(t.startsWith "remote-node:") && !(t.startsWith "remote_node:"))
      let reqTags : Array String :=
        match rawCanonicalNode? with
        | some rn => cleanBaseTags.push s!"remote-node:{rn}"
        | none => cleanBaseTags
      let placement? := JsonTape.lookupString? tape "placement"
      let clientPlaced := isClientPlacement placement? reqTags
      let rawPlaceKind? := JsonTape.lookupString? tape "placement_kind"
      let prelimPlaceKind :=
        match rawPlaceKind? with
        | some pk => pk.trimAscii.toString.toLower
        | none => if clientPlaced then "client" else "managed"
      if let some _ := rawPlaceKind? then
        if prelimPlaceKind != "managed" && prelimPlaceKind != "managed_vm" && !(prelimPlaceKind.startsWith "managed-") &&
           prelimPlaceKind != "client" && prelimPlaceKind != "local" && prelimPlaceKind != "remote" && prelimPlaceKind != "remote_node" then
          abortIdem
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape s!"invalid_placement_kind:{prelimPlaceKind}"}}")
      let (_, staticNodes) ← loadStaticRemoteNodes
      let (tKind, nAdmin) := classifyMissionPlacementTarget clientPlaced prelimPlaceKind remoteNodeId? reqTags staticNodes
      if let some (cCode, cBody) := checkPlacementForCaller caller tKind nAdmin then
        abortIdem
        return .ok (mkJson cCode cBody)
      let modelOverride := (JsonTape.lookupString? tape "model_override").getD ""
      let autoResolveRes : Except CoreHttpResponse (Option String × Array String) ← do
        if !clientPlaced && !isCloudBackendName backend then
          match remoteNodeId? with
          | some rn =>
            let rnLow := rn.toLower
            if rnLow == "auto" || rnLow.startsWith "auto:" then
              let planHarness? := OrbBin.GoogleAiPlan.planHarnessFor? backend modelOverride
              match ← AutoPlacement.decide st.store (AutoPlacement.exclusionsOfTags baseReqTags) planHarness? diskGib baseReqTags with
              | .node chosen =>
                let stripped := baseReqTags.filter (fun t => !(t.startsWith "remote-node:") && !(t.startsWith "remote_node:"))
                pure (.ok (some chosen, stripped.push s!"remote-node:{chosen}"))
              | .noneEligible =>
                refuseIdem 503 "{\"error\":\"no_eligible_node\"}"
                pure (.error (mkJson 503 "{\"error\":\"no_eligible_node\"}"))
              | .noFleet => pure (.ok (remoteNodeId?, reqTags))
            else
              if let some cause ← nodeApiHangCause? st.store rn then
                refuseIdem 503 (hungNodeJsonBody rn cause)
                pure (.error (mkJson 503 (hungNodeJsonBody rn cause)))
              else pure (.ok (remoteNodeId?, reqTags))
          | none => pure (.ok (remoteNodeId?, reqTags))
        else pure (.ok (remoteNodeId?, reqTags))
      let (remoteNodeId?, reqTags) ← match autoResolveRes with
        | .error resp => return .ok resp
        | .ok pair => pure pair
      let placeKind :=
        match rawPlaceKind? with
        | some _ => if tKind == 3 then "managed_vm" else prelimPlaceKind
        | none => if clientPlaced then "client" else if tKind == 3 then "managed_vm" else "managed"
      let explicitWorkDir? := JsonTape.lookupString? tape "working_directory"
      let rawWorkDir := explicitWorkDir?.getD st.cfg.workingDir
      let safeWorkDirRes : Except String String ← do
        if tKind != 0 && explicitWorkDir?.isNone && !clientPlaced then
          pure (.ok "")
        else if tKind != 0 && explicitWorkDir?.isSome then
          let t := rawWorkDir.trimAscii.toString
          if t.isEmpty || t.toList.any (fun c => c.toNat == 0) || (t.splitOn "/").any (· == "..") then
            pure (.error "invalid_working_directory")
          else
            pure (.ok t)
        else
          confineWorkingDirectory st.cfg.workingDir rawWorkDir
      let .ok safeWorkDir := safeWorkDirRes
        | do abortIdem; return .ok (mkJson 400 "{\"error\":\"invalid_working_directory\"}")
      let intentStr := (JsonTape.lookupString? tape "intent").getD ""
      let .ok authMode := classifyAuthorityMode writerFlag? reqTags (intentStr == "review_only" || intentStr == "readonly")
        | do abortIdem; return .ok (mkJson 400 "{\"error\":\"contradictory_authority_tags\"}")
      let bodyJv := bodyVal?.getD (.obj #[])
      let prompt? := bodyJv.fieldStr? "prompt"
      let goalObjective? := prompt?.bind Cyber.parseGoalPrefix?
      let remoteGoal := !clientPlaced && remoteNodeId?.isSome && goalObjective?.isSome
      if remoteGoal then
        let capability := if RemoteGoal.supportsHarness backend && st.remoteSup?.isSome
          then RemoteGoal.Capability.coreEmulated else .unavailable
        match RemoteGoal.admit capability false (goalObjective?.getD "") with
        | .error .emptyObjective =>
          abortIdem
          return .ok (mkJson 400 "{\"error\":\"Goal mode requires a non-empty objective.\"}")
        | .error _ =>
          abortIdem
          return .ok (mkJson 400 "{\"error\":\"remote_goal_unsupported: This remote harness cannot continue a Goal. Choose a Goal-capable harness or send a standard turn.\"}")
        | .ok _ => pure ()
      -- `FLT-14`: validate remote harness & proxy preconditions BEFORE inserting a mission
      -- or provisioning any paid `auto-managed` VM (including empty-prompt creates).
      if !clientPlaced && !isCloudBackendName backend && remoteNodeId?.isSome then
        if let .error hErr := validateRemoteHarness backend then
          abortIdem
          return .ok (mkJson (remoteDispatchHttpStatus hErr) s!"\{\"error\":{jsonEscape hErr}}")
        if let (some sup, some targetNode) := (st.remoteSup?, remoteNodeId?) then
          let targetLower := targetNode.trimAscii.toString.toLower
          let targetForUrl ←
            if targetLower != "auto-managed" && !targetLower.startsWith "auto-managed:" then
              pure ((← resolveConcreteRemoteTargetNode st.managedStore? targetNode none).toOption.getD targetNode)
            else pure targetNode
          let (_, proxyBase) ← resolveRemoteCallbackUrls sup targetForUrl
          if let .error pErr := validateRemoteBackendAndProxy backend proxyBase then
            abortIdem
            return .ok (mkJson (remoteDispatchHttpStatus pErr) s!"\{\"error\":{jsonEscape pErr}}")
          if let some rawPrompt := prompt? then
            if !rawPrompt.trimAscii.toString.isEmpty then
              if let .error pErr := validateRemoteLaunchPlan backend rawPrompt proxyBase then
                abortIdem
                return .ok (mkJson (remoteDispatchHttpStatus pErr) s!"\{\"error\":{jsonEscape pErr}}")
      let mut selectedSkills : Array SelectedSkill := #[]
      if !clientPlaced then
        if let some prompt := prompt? then
          match ← selectDelivered st.cfg.workingDir (if rawProjSlug.isEmpty then none else some rawProjSlug) backend prompt st.store.rootDir caller.userId st.bootstrapAdminId with
          | .error e =>
            abortIdem
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
          | .ok selected =>
            selectedSkills := selected
            if remoteNodeId?.isSome then
              for sk in selected do
                if !remoteInstallable sk.name then
                  let errMsg := s!"Skill cannot be installed by the remote skill installer: {sk.name}"
                  abortIdem
                  return .ok (mkJson 400 s!"\{\"error\":{jsonEscape errMsg}}")
      let cyberMode ← match JsonTape.lookupString? tape "cyber_access" with
        | none => pure Mode.automatic
        | some rawMode =>
          match parseMode? rawMode with
          | some m => pure m
          | none =>
            abortIdem
            return .ok (mkJson 400 "{\"error\":\"invalid_cyber_mode\"}")
      if backend != "codex" && cyberMode != .automatic then
        abortIdem
        return .ok (mkJson 400 "{\"error\":\"Cyber selection is available for Codex only.\"}")
      if backend == "codex" then
        if let some prompt := prompt? then
          if let .error e := validateGoalMessage prompt (bodyHasImages bodyJv) then
            abortIdem
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        let effectiveModel := if modelOverride.isEmpty then defaultCodexModel else modelOverride
        if let .error e := cyberMode.program effectiveModel then
          abortIdem
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        if let .error e := validateGoalSelection cyberMode (prompt?.bind parseGoalPrefix?).isSome then
          abortIdem
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
      let isBtwReq :=
        reqTags.any isBtwMissionTag ||
        ((bodyVal?.bind (·.fieldBool? "side_question")).getD false)
      if !projSlug.isEmpty then
        if !caller.isLegacyUnscoped && !caller.userId.isEmpty then
          discard <| execParamQuery st.store.projectsDb
            "INSERT OR IGNORE INTO project_owners(slug,owner_user_id,created_at) VALUES(?1,?2,?3);"
            #[projSlug, caller.userId, s!"{nowEpochSec}"]
        if !isBtwReq then
          let rawCap? ← queryProjectParallelMissions? st.store projSlug
          if let some cap := enforcedProjectParallelCap? rawCap? then
            if let .ok statuses ← listProjectMissionStatuses st.store projSlug then
              let held := (statuses.filter campaignSlotHeldBy).size
              if held ≥ cap then
                abortIdem
                return .ok (mkJson 429 s!"\{\"error\":\"parallel_missions_cap\",\"cap\":{cap},\"active\":{held}}")
      let rawCreateFolder := (bodyVal?.bind (·.fieldStr? "folder")).getD ""
      let .ok validCreateFolder := normalizeMissionFolderStrict rawCreateFolder
        | do abortIdem; return .ok (mkJson 400 "{\"error\":\"invalid_folder\"}")
      let normCreateFolder := if projSlug.isEmpty || isBtwReq then "" else validCreateFolder
      let (strippedReqTags, _) := stripLegacyOrbFolderTags reqTags
      let initTagsJson := projectCompatibilityTagsJson authMode placeKind "" "" diskGib strippedReqTags
      let effTrack := if isBtwReq then "" else track
      let nowIso := formatEpochIso8601Utc nowEpochSec
      let mRec : MissionRecord := {
        id := mid, title := title, status := "awaiting_user", backend := backend,
        modelOverride := modelOverride, modelEffort := normEffort, workingDirectory := safeWorkDir,
        project := projSlug, folder := normCreateFolder, createdAt := nowIso, updatedAt := nowIso, totalCostCents := 0,
        authorityMode := authMode, placementKind := placeKind, reservedDiskGib := diskGib,
        nodeBootEpoch := st.store.bootEpoch, tagsJson := initTagsJson, track := effTrack, repo := repo,
        ownerUserId := caller.userId,
        goalMode := remoteGoal,
        goalObjective := if remoteGoal then goalObjective?.getD "" else ""
      }
      match ← insertNewMission st.store mRec with
      | .error "mission_already_exists" =>
        abortIdem
        return .ok (mkJson 409 "{\"error\":\"mission_already_exists\"}")
      | .error e =>
        abortIdem
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok () =>
        let mut leaseReservationId := ""
        if !isBtwReq && !projSlug.isEmpty && !effTrack.isEmpty then
          let resId ← nextUniqueId st "rsv" nowEpochSec
          leaseReservationId := resId
          let leaseReq : DispatchLeaseRequest := {
            reservationId := resId, missionId := mid, projectSlug := projSlug,
            track := effTrack, repo := repo, authorityMode := authMode,
            reservedDiskGib := diskGib, bootEpoch := st.store.bootEpoch, nowAt := nowIso
          }
          if let .error leaseErr ← acquireDispatchTrackLease st.store leaseReq then
            discardUnbornMission st.store mid
            discard <| recoverDispatchLeases st.store.missionsDb st.store.projectsDb st.store.bootEpoch
            refuseIdem 409 s!"\{\"error\":{jsonEscape leaseErr}}"
            return .ok (mkJson 409 s!"\{\"error\":{jsonEscape leaseErr}}")
        let mut initStatus := "awaiting_user"
        let mut effRemoteNodeId? := remoteNodeId?
        let mut effTagsJson := initTagsJson
        if !clientPlaced && !isCloudBackendName backend then
          if let (some sup, some targetNode, some rawPrompt) := (st.remoteSup?, remoteNodeId?, prompt?) then
            if !rawPrompt.trimAscii.toString.isEmpty then
              let rollbackUnbornCreate (status : Nat) (body : String) : IO Unit := do
                if !leaseReservationId.isEmpty then
                  discard <| releaseDispatchTrackLease st.store leaseReservationId nowIso
                discardUnbornMission st.store mid
                discard <| recoverDispatchLeases st.store.missionsDb st.store.projectsDb st.store.bootEpoch
                refuseIdem status body
              let (resolvedNode, rentedVmId) ← match ← resolveOrProvisionAutoManagedTarget st caller mid caller.userId projSlug targetNode bodyJv nowEpochSec with
                | .ok pair => pure pair
                | .error (errCode, errBody) =>
                  rollbackUnbornCreate errCode errBody
                  return .ok (mkJson errCode errBody)
              if !rentedVmId.isEmpty then
                effRemoteNodeId? := some resolvedNode
                effTagsJson ← updateMissionBoundManagedNode st.store mid resolvedNode nowIso
              let deliv := if selectedSkills.isEmpty then rawPrompt else withDirective rawPrompt selectedSkills
              let launchPrompt := if remoteGoal then
                let goalPrompt := remoteGoalPrompt (goalObjective?.getD "")
                if selectedSkills.isEmpty then goalPrompt else withDirective goalPrompt selectedSkills
              else deliv
              discard <| appendMissionEvent st.store mid "user_message"
                (renderCompact (.obj #[("type", .str "user_message"), ("content", .str deliv), ("mission_id", .str mid)])) nowIso
              if let some tSink := st.telemetrySink? then
                let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
                let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
                observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid rawPrompt nowEpochSec
              let spec : RemoteTurnSpec := {
                missionId        := mid
                targetNodeId     := resolvedNode
                backend          := backend
                modelOverride    := if (backend == "opencode" || backend == "pi") && modelOverride.isEmpty then "builtin/smart" else modelOverride
                modelEffort      := normEffort
                workingDirectory := safeWorkDir
                project          := projSlug
                ownerUserId      := caller.userId
                authorityMode    := authMode
                placementKind    := placeKind
                reservedDiskGib  := diskGib
                tagsJson         := effTagsJson
                prompt           := launchPrompt
                sideQuestion     := isBtwReq
                goalDispatch?    := if remoteGoal then some ("", 1) else none
              }
              match ← submitRemoteMissionTurn st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir spec nowEpochSec with
              | .ok _ =>
                initStatus := ((← getMission? st.store mid).map (·.status)).getD "active"
              | .error dispErr =>
                if dispErr.startsWith "remote_dispatch_uncertain:" || dispErr.startsWith "remote_accept_persist_failed:" ||
                    (remoteGoal && dispErr == "remote_goal_dispatch_fenced") then
                  -- Preserve the mission and any rented VM on uncertain remote acceptance (`FLT-05`)
                  -- so startup/periodic reconciliation can probe and attach the original job ID.
                  if !remoteGoal then
                    discard <| execParamQuery st.store.missionsDb
                      "UPDATE missions SET status='pending',updated_at=?2 WHERE id=?1 AND status='awaiting_user';"
                      #[mid, nowIso]
                  initStatus := ((← getMission? st.store mid).map (·.status)).getD "pending"
                else
                  if !rentedVmId.isEmpty then
                    if let some mst := st.managedStore? then
                      let mf0 ← st.managedRef.get
                      discard <| runConfiguredManagedLifecycle mst
                        { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
                  let refusalStatus := launchRefusalHttpStatus dispErr
                  let refusalBody := remoteDispatchErrorBody dispErr (← vpnExitShortageNote st dispErr)
                  rollbackUnbornCreate refusalStatus refusalBody
                  return .ok (mkJson refusalStatus refusalBody)
        if controller then
          let ownerId := if caller.isLegacyUnscoped then st.bootstrapAdminId else caller.userId
          if let .error e ← nominateCreatedProjectController st.store projSlug rawProjSlug mid nowIso ownerId then
            abortIdem
            return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        let deliveredPromptField :=
          match prompt? with
          | some p =>
            if selectedSkills.isEmpty then ""
            else s!",\"delivered_prompt\":{jsonEscape (withDirective p selectedSkills)}"
          | none => ""
        let projField := if rawProjSlug.isEmpty then "" else s!",\"project\":{jsonEscape rawProjSlug}"
        let rnField := match effRemoteNodeId? with | some rn => s!",\"remote_node_id\":{jsonEscape rn}" | none => ""
        let respBody :=
          s!"\{\"id\":{jsonEscape mid},\"status\":{jsonEscape initStatus},\"backend\":{jsonEscape backend}," ++
          s!"\"model_override\":{jsonEscape modelOverride},\"model_effort\":{jsonEscape normEffort}," ++
          s!"\"authority_mode\":{jsonEscape authMode},\"placement_kind\":{jsonEscape placeKind}{rnField}," ++
          s!"\"viewer_role\":\"owner\",\"owner_username\":{jsonEscape caller.username}{projField}," ++
          s!"\"folder\":{jsonEscape normCreateFolder},\"placement_revision\":1," ++
          s!"\"created_at\":{jsonEscape nowIso},\"updated_at\":{jsonEscape nowIso}," ++
          s!"\"state_revision\":1,\"total_cost_cents\":0{deliveredPromptField}}"
        let persistInitialCyber : IO Unit := do
          if backend == "codex" && cyberMode != .automatic then
            let rawRev ← newUuidV4
            let rev := (parseUuidCanonical? rawRev).getD rawRev
            let effModel := if modelOverride.isEmpty then defaultCodexModel else modelOverride
            discard <| writeCommitted st.cfg.workingDir mid { mode := cyberMode, revision := rev }
            discard <| writeBinding st.cfg.workingDir mid {
              revision := rev, key := s!"remote-launch:{mid}", model := effModel
            }
        let mut response := mkJson 201 respBody
        if !idemKey.isEmpty then
          match ← recordOrReplayIdempotency st.store createScope idemKey 201 respBody s!"{nowEpochSec}" with
          | .ok rec =>
            response := mkJson rec.statusCode rec.bodyJson
            if rec.replayed then return .ok response
          | .error e =>
            if !leaseReservationId.isEmpty then
              discard <| releaseDispatchTrackLease st.store leaseReservationId s!"{nowEpochSec}"
            discardUnbornMission st.store mid
            discard <| recoverDispatchLeases st.store.missionsDb st.store.projectsDb st.store.bootEpoch
            abortIdem
            return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        persistInitialCyber
        if isCloudBackendName backend then
          if let some cw := st.cloudWakeup? then
            discard <| notifyCloudWorker cw
        let spawnWanted :=
          (bodyJv.fieldBool? "spawn_harness").getD
            (!clientPlaced && remoteNodeId?.isNone && !isCloudBackendName backend)
        if spawnWanted then
          if let some p := prompt? then
            if !p.trimAscii.toString.isEmpty then
              let deliv := if selectedSkills.isEmpty then p else withDirective p selectedSkills
              if let some tSink := st.telemetrySink? then
                let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
                let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
                observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid p nowEpochSec
              let permMode := (bodyJv.fieldStr? "permission_mode").getD "supervised"
              let wtMode := (bodyJv.fieldStr? "worktree_mode").getD ""
              discard <| maybeSpawnWarmHarnessTurn st caller placeKind mid backend safeWorkDir deliv modelOverride normEffort permMode wtMode true
        if let some sIdx := st.searchIdx? then
          discard <| indexConversation sIdx mid title
        return .ok response

  -- Mission Search (`GET /api/control/missions/search`)
  if req.method == "GET" && cleanPath == "/api/control/missions/search" then
    let qParams := parseQueryParams rawTarget
    let q := (qParams.find? (fun p => p.1 == "q")).map Prod.snd |>.getD ""
    match st.searchIdx? with
    | none => return .ok (mkJson 200 "{\"hits\":[]}")
    | some sIdx =>
      let rawHits ← queryConversations sIdx q 64
      let mut hits : Array String := #[]
      if caller.isLegacyUnscoped then
        hits := rawHits.extract 0 (Nat.min 32 rawHits.size)
      else
        for hMid in rawHits do
          if hits.size < 32 then
            let (ex, isOwn, isPart) ← getMissionRelationship st.store hMid caller.userId
            if ex && (isOwn || isPart) then
              hits := hits.push hMid
      let hitJson := "[" ++ String.intercalate "," (hits.toList.map jsonEscape) ++ "]"
      return .ok (mkJson 200 s!"\{\"hits\":{hitJson}}")

  if let some res ← dispatchMissionControlAndGitRoutes? st req rawTarget cleanPath caller reqOrigin? nowEpochSec then
    return res

  if (matchRoutePattern? "/api/control/missions/:id/board-task" rawTarget).isSome then
    return .ok (mkJson 410 "{\"error\":\"removed\"}")

  -- Revisioned Mission Move (`POST /api/control/missions/move`, `#1545`)
  if cleanPath == "/api/control/missions/move" then
    if req.method != "POST" then
      return .ok (mkJson 405 "{\"error\":\"method_not_allowed\"}")
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    let missionIds : Array String :=
      match jv.fieldArr? "mission_ids" with
      | some xs => xs.filterMap JVal.asStr? |>.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      | none =>
        match jv.fieldStr? "mission_id" with
        | some s => let t := s.trimAscii.toString; if t.isEmpty then #[] else #[t]
        | none => #[]
    if missionIds.isEmpty || missionIds.size > 500 then
      return .ok (mkJson 400 "{\"error\":\"mission_ids must contain between 1 and 500 mission IDs\"}")
    let descendantIds : Array String :=
      match jv.fieldArr? "descendant_ids" with
      | some xs => xs.filterMap JVal.asStr? |>.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      | none => #[]
    let rawProjOpt : Option String :=
      match jv.field? "project" with
      | none | some .null => none
      | some (.str s) =>
        let t := s.trimAscii.toString
        if t.isEmpty || t == "__unassigned__" then none else some t
      | some _ => some "__INVALID__"
    if rawProjOpt == some "__INVALID__" then
      return .ok (mkJson 400 "{\"error\":\"invalid_project\"}")
    let rawProjSlug := rawProjOpt.getD ""
    let projSlugRes : Except String String :=
      if rawProjSlug.isEmpty || caller.isLegacyUnscoped then .ok rawProjSlug
      else match scopeProjectSlug caller.userId st.bootstrapAdminId rawProjSlug with
        | some sp => .ok sp
        | none => .error "invalid_project"
    let .ok projSlug := projSlugRes
      | return .ok (mkJson 400 "{\"error\":\"invalid_project\"}")
    let rawFolderStr :=
      match jv.field? "folder" with
      | none | some .null => ""
      | some (.str s) => s
      | some _ => "\x00"
    let .ok normReqFolder := normalizeMissionFolderStrict rawFolderStr
      | return .ok (mkJson 400 "{\"error\":\"invalid_folder\"}")
    if projSlug.isEmpty && !normReqFolder.isEmpty then
      return .ok (mkJson 400 "{\"error\":\"Folders require a project\"}")
    let policy := ((jv.fieldStr? "approval_policy").getD "check").trimAscii.toString.toLower
    if policy != "check" && policy != "revoke" && policy != "keep" then
      return .ok (mkJson 400 "{\"error\":\"invalid_approval_policy\"}")
    let clientOpIdNum? : Option UInt32 :=
      match jv.fieldNat? "client_op_id" with
      | some n => some n.toUInt32
      | none => ((jv.fieldStr? "client_op_id").bind String.toNat?).map (·.toUInt32)
    let clientId? := (jv.fieldStr? "client_id").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
    let plan ← match ← planExpandedMoveFamily st.store missionIds descendantIds normReqFolder callerOpt with
      | .ok p => pure p
      | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
    let crossProjIds := (plan.filter (fun m => m.currentProject != projSlug)).map (·.missionId)
    if !crossProjIds.isEmpty && policy == "check" then
      if let some confBody ← inspectCrossProjectSecretTransfer st.store.rootDir crossProjIds rawProjSlug nowEpochSec then
        return .ok (mkJson 409 confBody)
    if !projSlug.isEmpty && !caller.isLegacyUnscoped && !caller.userId.isEmpty then
      discard <| execParamQuery st.store.projectsDb
        "INSERT OR IGNORE INTO project_owners(slug,owner_user_id,created_at) VALUES(?1,?2,?3);"
        #[projSlug, caller.userId, s!"{nowEpochSec}"]
    let nowIso := formatEpochIso8601Utc nowEpochSec
    let updates : Array CheckedPlacementUpdate := plan.map fun m => {
      missionId       := m.missionId
      expectedProject := m.currentProject
      nextProject     := projSlug
      nextFolder      := m.targetFolder
    }
    let (allMoved, changedMoved) ← match ← MissionSettings.commitPlacementWithRecovery st.store updates caller.userId nowIso
      (pure (.ok ()))
      { ids := crossProjIds, target := rawProjSlug, policy, epoch := nowEpochSec } with
      | .ok pair => pure pair
      | .error (code, msg) => return .ok (mkJson code s!"\{\"error\":{jsonEscape msg}}")
    let unscopeItem (it : MissionPlacementItem) : MissionPlacementItem :=
      if caller.isLegacyUnscoped then it
      else
        let dispProj? := it.project?.map fun p =>
          if p.startsWith (caller.userId ++ ":") then (p.drop (caller.userId.length + 1)).toString else p
        { it with project? := dispProj? }
    let clientAll := allMoved.map unscopeItem
    let clientChanged := changedMoved.map unscopeItem
    let opJson := match clientOpIdNum? with | some n => s!"{n}" | none => "null"
    let cidJson := match clientId? with | some s => jsonEscape s | none => "null"
    if !clientChanged.isEmpty then
      let evPayload := renderMissionPlacementChangedEventJson clientChanged clientOpIdNum? clientId?
      publishControlEvent st.broadcastHub? "mission_placement_changed" evPayload
    let movedJson := "[" ++ String.intercalate "," (clientAll.map renderMissionPlacementItemJson).toList ++ "]"
    return .ok (mkJson 200 s!"\{\"moved\":{movedJson},\"client_op_id\":{opJson},\"client_id\":{cidJson}}")
  dispatchMissionQueries st req nowEpochSec rawTarget cleanPath reqOrigin? caller mkJson queueRefusal utcDay

private def dispatchMissionQueries
    (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64)
    (rawTarget cleanPath : String) (reqOrigin? : Option String) (caller : CallerPrincipal)
    (mkJson : Nat → String → CoreHttpResponse) (queueRefusal : String → String → CoreHttpResponse) (utcDay : String) :
    IO (Except ByteArray CoreHttpResponse) := do
  -- Mission Resolve (`GET /api/control/missions/resolve`)
  if req.method == "GET" && cleanPath == "/api/control/missions/resolve" then
    let qParams := parseQueryParams rawTarget
    let rawPrefix := ((qParams.find? (fun p => p.1 == "id" || p.1 == "prefix")).bind (fun p => percentDecodeStrict p.2)).getD ""
    let pfx := rawPrefix.trimAscii.toString
    if pfx.isEmpty then
      return .ok (mkJson 400 "{\"error\":\"missing_id\"}")
    let sql :=
      if caller.isLegacyUnscoped then
        "SELECT id FROM missions WHERE id=?1 OR id LIKE (?1 || '%') ORDER BY updated_at DESC LIMIT 2;"
      else
        "SELECT id FROM missions WHERE (id=?1 OR id LIKE (?1 || '%')) AND (owner_user_id=?2 OR EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id=missions.id AND s.user_id=?2)) ORDER BY updated_at DESC LIMIT 2;"
    let args := if caller.isLegacyUnscoped then #[pfx] else #[pfx, caller.userId]
    match ← execParamQuery st.store.missionsDb sql args with
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    | .ok rs =>
      if rs.size ≤ 1 then return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let resolvedId := (rs[1]?.bind (·[0]?)).getD ""
      let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
      match ← missionDetailJson st.store resolvedId callerOpt st.bootstrapAdminId with
      | .ok (some body) => return .ok (mkJson 200 body)
      | _ => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")

  -- Mission Control SSE Streams & Sync (`GET /api/control/stream`, `GET /api/control/missions/:id/stream`, `GET /api/control/sync`)
  if req.method == "GET" && cleanPath == "/api/control/stream" then
    let qParams := parseQueryParams rawTarget
    let missionFilter? := ((qParams.find? (fun p => p.1 == "mission")).bind (fun p => percentDecodeStrict p.2)).filter (!·.isEmpty)
    let kindsRaw := ((qParams.find? (fun p => p.1 == "kinds")).bind (fun p => percentDecodeStrict p.2)).getD ""
    let kindsFilter : Array String := ((kindsRaw.splitOn ",").map (·.trimAscii.toString)).toArray.filter (!·.isEmpty)
    let profileRaw := ((qParams.find? (fun p => p.1 == "profile")).bind (fun p => percentDecodeStrict p.2)).getD ""
    let effKinds := if !kindsFilter.isEmpty then kindsFilter
      else if profileRaw == "presentation" then #["mission_presentation"] else #[]
    let lastEventId? := (lookupHeaderCI req.headers "last-event-id").bind (fun s => s.trimAscii.toString.toNat?.map UInt64.ofNat)
    let sinceSeq? := (((qParams.find? (fun p => p.1 == "since_seq" || p.1 == "since")).bind (fun p => percentDecodeStrict p.2)).bind String.toNat?).map UInt64.ofNat
      |>.orElse (fun _ => lastEventId?)
    if let some mid := missionFilter? then
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let preSub? ← match st.broadcastHub? with
        | some hub => some <$> registerSseSubscriberFull hub (some mid)
        | none => pure none
      let (evJson, snapSeq, snapLagged) ← match ← queryMissionEventsPage st.store mid sinceSeq? none 500 #[] none with
        | .ok pg => pure (pg.eventsJson, pg.pageMaxSeq.getD (sinceSeq?.getD 0), pg.hasMore)
        | .error _ => pure ("[]", sinceSeq?.getD 0, false)
      let initId? := if snapSeq > 0 then some snapSeq else sinceSeq?
      let initFrame := formatSseFrame "snapshot" s!"\{\"mission_id\":{jsonEscape mid},\"events\":{evJson}}" initId?
      return .ok (sseStreamResponse st caller reqOrigin? (some mid) effKinds initFrame preSub? req.headers snapSeq snapLagged)
    let preSub? ← match st.broadcastHub? with
      | some hub => some <$> registerSseSubscriberFull hub none
      | none => pure none
    let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
    let listBody ← match ← listMissionsJson st.store none callerOpt { limit? := some 200 } with
      | .ok j => pure j
      | .error _ => pure "[]"
    let initFrame := formatSseFrame "missions_snapshot" s!"\{\"missions\":{listBody}}" lastEventId?
    return .ok (sseStreamResponse st caller reqOrigin? none effKinds initFrame preSub? req.headers)

  if let some params := matchRoutePattern? "/api/control/missions/:id/stream" rawTarget then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let qParams := parseQueryParams rawTarget
      let kindsRaw := ((qParams.find? (fun p => p.1 == "kinds")).bind (fun p => percentDecodeStrict p.2)).getD ""
      let kindsFilter : Array String := ((kindsRaw.splitOn ",").map (·.trimAscii.toString)).toArray.filter (!·.isEmpty)
      let profileRaw := ((qParams.find? (fun p => p.1 == "profile")).bind (fun p => percentDecodeStrict p.2)).getD ""
      let effKinds := if !kindsFilter.isEmpty then kindsFilter
        else if profileRaw == "presentation" then #["mission_presentation"] else #[]
      let lastEventId? := (lookupHeaderCI req.headers "last-event-id").bind (fun s => s.trimAscii.toString.toNat?.map UInt64.ofNat)
      let sinceSeq? := (((qParams.find? (fun p => p.1 == "since_seq" || p.1 == "since")).bind (fun p => percentDecodeStrict p.2)).bind String.toNat?).map UInt64.ofNat
        |>.orElse (fun _ => lastEventId?)
      let preSub? ← match st.broadcastHub? with
        | some hub => some <$> registerSseSubscriberFull hub (some mid)
        | none => pure none
      let (evJson, snapSeq, snapLagged) ← match ← queryMissionEventsPage st.store mid sinceSeq? none 500 #[] none with
        | .ok pg => pure (pg.eventsJson, pg.pageMaxSeq.getD (sinceSeq?.getD 0), pg.hasMore)
        | .error _ => pure ("[]", sinceSeq?.getD 0, false)
      let initId? := if snapSeq > 0 then some snapSeq else sinceSeq?
      let initFrame := formatSseFrame "snapshot" s!"\{\"mission_id\":{jsonEscape mid},\"events\":{evJson}}" initId?
      return .ok (sseStreamResponse st caller reqOrigin? (some mid) effKinds initFrame preSub? req.headers snapSeq snapLagged)

  if req.method == "GET" && cleanPath == "/api/control/sync" then
    let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
    let qParams := parseQueryParams rawTarget
    let since? := (qParams.find? (fun p => p.1 == "since" || p.1 == "updated_since")).bind (fun p => percentDecodeStrict p.2)
    let listBody ← match ← listMissionsJson st.store none callerOpt { updatedSince? := since?, limit? := some 500 } with
      | .ok j => pure j
      | .error _ => pure "[]"
    return .ok (mkJson 200 s!"\{\"missions\":{listBody},\"server_time\":{jsonEscape (formatEpochIso8601Utc nowEpochSec)}}")

  -- Mission Settings, Title, Project, Snapshot, Digest & Message Endpoints
  if let some params := (matchRoutePattern? "/api/control/missions/:id/settings" rawTarget).orElse
      (fun _ => (matchRoutePattern? "/api/control/missions/:id/project" rawTarget).orElse
      (fun _ => matchRoutePattern? "/api/control/missions/:id/title" rawTarget)) then
    if req.method == "PATCH" || req.method == "POST" || req.method == "PUT" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
        return .ok (mkJson cCode cBody)
      let some existing ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let settings ← match MissionSettings.resolve existing jv MissionSettings.restAllowedSettingsFields with
        | .ok settings => pure settings
        | .error e =>
          if e.startsWith "unsupported_field:" then
            return .ok (mkJson 501 (renderCompact (.obj #[
              ("ok", .bool false), ("error", .str "unsupported"),
              ("message", .str s!"Field `{(e.drop "unsupported_field:".length).toString}` is not supported by mission settings; no settings were changed.")
            ])))
          return .ok (mkJson 400 (renderCompact (.obj #[("error", .str e)])))
      if (jv.field? "backend").isSome then
        let isRemoteMission :=
          existing.placementKind == "remote" || existing.placementKind == "remote_node" ||
          existing.placementKind == "managed_vm" ||
          (← resolveMissionRemoteNode? st.store st.managedStore? mid).isSome
        if isRemoteMission then
          if let .error hErr := validateRemoteHarness settings.backend then
            return .ok (mkJson 400 (renderCompact (.obj #[("error", .str hErr)])))
          if existing.goalMode && !RemoteGoal.supportsHarness settings.backend then
            return .ok (mkJson 400 (renderCompact (.obj #[("error", .str "remote_goal_unsupported: This remote harness cannot continue a Goal.")])))
      let nowIso := formatEpochIso8601Utc nowEpochSec
      let sseEv? ←
        match ← MissionSettings.applyPlacementPatch st.store existing jv caller.userId caller.isLegacyUnscoped
            st.bootstrapAdminId nowIso nowEpochSec (some settings) with
        | .ok ev? => pure ev?
        | .error (code, errBody) => return .ok (mkJson code errBody)
      if let some evPayload := sseEv? then
        publishControlEvent st.broadcastHub? "mission_placement_changed" evPayload
      if settings.modelOverride != existing.modelOverride then
        let prevM := if existing.modelOverride.trimAscii.toString.isEmpty then "default" else existing.modelOverride.trimAscii.toString
        let nextM := if settings.modelOverride.trimAscii.toString.isEmpty then "default" else settings.modelOverride.trimAscii.toString
        let noticeText := s!"Modèle changé : {prevM} → {nextM}"
        let mcPayload := renderCompact (.obj #[
          ("type", .str "model_changed"),
          ("mission_id", .str mid),
          ("backend", .str settings.backend),
          ("previous_model", .str prevM),
          ("model_override", .str nextM),
          ("model_effort", .str settings.modelEffort),
          ("message", .str noticeText)
        ])
        discard <| appendMissionEvent st.store mid "model_changed" mcPayload nowIso
        publishControlEvent st.broadcastHub? "model_changed" mcPayload (some mid)
      let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
      match ← missionDetailJson st.store mid callerOpt st.bootstrapAdminId with
      | .ok (some body) => return .ok (mkJson 200 body)
      | _ => return .ok (mkJson 200 "{\"ok\":true}")

  if let some params := (matchRoutePattern? "/api/control/missions/:id/snapshot" rawTarget).orElse
      (fun _ => matchRoutePattern? "/api/control/missions/:id/digest" rawTarget) then
    if req.method == "GET" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
      let some mBody ← (match ← missionDetailJson st.store mid callerOpt st.bootstrapAdminId with | .ok b => pure b | .error _ => pure none)
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let evJson ← match ← queryMissionEventsPage st.store mid none none 100 #[] none with
        | .ok pg => pure pg.eventsJson
        | .error _ => pure "[]"
      return .ok (mkJson 200 s!"\{\"mission\":{mBody},\"events\":{evJson}}")

  if let some params := (matchRoutePattern? "/api/control/missions/:id/message" rawTarget).orElse
      (fun _ => (matchRoutePattern? "/api/control/missions/:id/adopt" rawTarget).orElse
      (fun _ => matchRoutePattern? "/api/control/missions/:id/acknowledge" rawTarget)) then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      let some mRec ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let nowIso := formatEpochIso8601Utc nowEpochSec
      if cleanPath.endsWith "/acknowledge" then
        discard <| mark_mission_opened st.store mid nowIso
        return .ok (mkJson 200 "{\"ok\":true}")
      let content := ((jv.fieldStr? "content").orElse (fun _ => jv.fieldStr? "message")).getD ""
      let receipt (queued : Bool) := mkJson 200 s!"\{\"ok\":true,\"queued\":{if queued then "true" else "false"},\"mission_id\":{jsonEscape mid},\"sender_user_id\":{jsonEscape caller.userId},\"sender_username\":{jsonEscape caller.username}}"
      let mut queued := false
      if !content.trimAscii.toString.isEmpty then
        let defMsgId ← nextUniqueId st "msg" nowEpochSec
        let msgId := (jv.fieldStr? "client_message_id").getD defMsgId
        if cleanPath.endsWith "/message" && (jv.fieldStr? "client_message_id").any (!·.isEmpty) then
          -- A committed enqueue survives removal of the live row and changes in placement.
          let replay ← execParamQuery st.store.missionsDb
            "SELECT 1 FROM queue_item_receipts WHERE mission_id=?1 AND message_id=?2 LIMIT 1;" #[mid, msgId]
          match replay with
          | .error _ => return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
          | .ok rows => if rows.size > 1 then return .ok (receipt true)
        let pl := renderCompact (.obj #[
          ("type", .str "user_message"),
          ("id", .str msgId),
          ("content", .str content),
          ("mission_id", .str mid),
          ("sender_user_id", .str caller.userId),
          ("sender_username", .str caller.username)
        ])
        match st.remoteSup?, (← resolveMissionRemoteNode? st.store st.managedStore? mid) with
        | some sup, some targetNode =>
          if mRec.status == "active" || mRec.status == "pending" then
            if let .error e ← enqueueStructuredFollowup st.store "core" msgId mid content "control" nowIso then
              return .ok (queueRefusal msgId e)
            queued := true
          else
            let isAutoManagedTarget :=
              let tl := targetNode.trimAscii.toString.toLower
              tl == "auto-managed" || tl.startsWith "auto-managed:"
            if isAutoManagedTarget && st.managedStore?.isSome then
              let (_, proxyBase) ← resolveRemoteCallbackUrls sup targetNode
              if let .error pErr := validateRemoteLaunchPlan mRec.backend content proxyBase then
                return .ok (mkJson (remoteDispatchHttpStatus pErr) s!"\{\"error\":{jsonEscape pErr}}")
            let (resolvedNode, rentedVmId) ← match ← resolveOrProvisionAutoManagedTarget st caller mid mRec.ownerUserId mRec.project targetNode jv nowEpochSec with
              | .ok pair => pure pair
              | .error (errCode, errBody) => return .ok (mkJson errCode errBody)
            let resolvedNode ← match ← resolveDirectTargetOrHungError st mid resolvedNode with
              | .ok n => pure n
              | .error (errCode, errBody) => return .ok (mkJson errCode errBody)
            let effTagsJson ← if !rentedVmId.isEmpty then
              updateMissionBoundManagedNode st.store mid resolvedNode nowIso
            else pure mRec.tagsJson
            if let .error _ ← appendMissionEvent st.store mid "user_message" pl nowIso then
              return .ok (mkJson 500 "{\"error\":\"message_append_failed\"}")
            if let some tSink := st.telemetrySink? then
              let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
              let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
              observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid content nowEpochSec
            let mut resumeSid? : Option String := none
            if let .ok sRows ← execParamQuery st.store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
              if sRows.size > 1 then
                let s := (cell sRows[1]! 0).trimAscii.toString
                if !s.isEmpty then resumeSid? := some s
            let isSide := (OrbBin.Json.parse effTagsJson).toOption.bind JVal.asArr? |>.getD #[] |>.any (fun v => v.asStr? == some "side-question")
            let spec : RemoteTurnSpec := {
              missionId        := mid
              targetNodeId     := resolvedNode
              backend          := mRec.backend
              modelOverride    := if (mRec.backend == "opencode" || mRec.backend == "pi") && mRec.modelOverride.isEmpty then "builtin/smart" else mRec.modelOverride
              modelEffort      := mRec.modelEffort
              workingDirectory := mRec.workingDirectory
              project          := mRec.project
              ownerUserId      := mRec.ownerUserId
              authorityMode    := mRec.authorityMode
              placementKind    := mRec.placementKind
              reservedDiskGib  := mRec.reservedDiskGib
              tagsJson         := effTagsJson
              prompt           := content
              resumeSessionId? := resumeSid?
              sideQuestion     := isSide
            }
            if let .error dispErr ← submitRemoteMissionTurn st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir spec nowEpochSec then
              if !(dispErr.startsWith "remote_dispatch_uncertain:" || dispErr.startsWith "remote_accept_persist_failed:") && !rentedVmId.isEmpty then
                if let some mst := st.managedStore? then
                  let mf0 ← st.managedRef.get
                  discard <| runConfiguredManagedLifecycle mst
                    { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
              return .ok (mkJson (remoteDispatchHttpStatus dispErr) (remoteDispatchErrorBody dispErr (← vpnExitShortageNote st dispErr)))
        | _, _ =>
          discard <| appendMissionEvent st.store mid "user_message" pl nowIso
          if let some tSink := st.telemetrySink? then
            let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
            let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
            observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid content nowEpochSec
          discard <| maybeSpawnWarmHarnessTurn
            st caller mRec.placementKind mid mRec.backend mRec.workingDirectory
            content mRec.modelOverride mRec.modelEffort "supervised" "" false
      else if cleanPath.endsWith "/adopt" then
        discard <| execParamQuery st.store.missionsDb
          "UPDATE missions SET status='awaiting_user', orphaned_at='', state_revision=state_revision+1, updated_at=?2 WHERE id=?1;"
          #[mid, nowIso]
      return .ok (receipt queued)

  -- Cloud Agent & Parity Sub-Routes before `/api/control/missions/:id`
  if cleanPath.startsWith "/api/cloud/" ||
     (cleanPath.startsWith "/api/control/missions/" && (
       (cleanPath.splitOn "/cloud").length > 1 ||
       cleanPath.endsWith "/inbox-digest" ||
       cleanPath.endsWith "/stats" ||
       cleanPath.endsWith "/messages/context" ||
       cleanPath.endsWith "/client-run" ||
       cleanPath.endsWith "/client-status" ||
       cleanPath.endsWith "/client-transcript" ||
       cleanPath.startsWith "/api/control/missions/search/")) then
    let cHub ← match st.cloudHub? with | some h => pure h | none => newCloudRuntimeHub
    if let some (cCode, cCtype, cBody) ← dispatchCloudHttpRoute
        cHub st.store st.broadcastHub? st.cfg.port
        req.method cleanPath rawTarget req.bodySlice.toByteArray
        caller.userId caller.username st.bootstrapAdminId
        (caller.isLegacyUnscoped || caller.role == "admin") caller.isLegacyUnscoped then
      return .ok { status := cCode, contentType := cCtype, corsOrigin? := reqOrigin?, body := cBody }
    let sHub ← match st.systemHub? with | some h => pure h | none => newSystemRuntimeHub
    let resPoolHints ← if req.method == "GET" && cleanPath == "/api/resources/overview" then
        collectResourcesPoolHealthHints st nowEpochSec else pure #[]
    if let some (sCode, sCtype, sBody) ← dispatchResourcesAndSystemRoute
        sHub st.store st.cfg.workingDir st.cfg.libraryRemote st.cfg.githubClientId
        st.bunkerStateRef? st.managedStore? st.relayHub? st.broadcastHub?
        req.method cleanPath rawTarget req.headers req.bodySlice.toByteArray
        caller.userId caller.username st.bootstrapAdminId
        (caller.isLegacyUnscoped || caller.role == "admin") caller.isLegacyUnscoped resPoolHints then
      return .ok (hardenedDownloadResponse req.method cleanPath rawTarget req.bodySlice.toByteArray sCode sCtype sBody reqOrigin?)

  -- Mission Detail & Delete (`GET|DELETE /api/control/missions/:id`, `SM-01`, `SM-07`)
  if let some params := matchRoutePattern? "/api/control/missions/:id" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if mid != "search" then
      if req.method == "GET" then
        if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
          return .ok (mkJson cCode cBody)
        let callerOpt := if caller.isLegacyUnscoped then none else some caller.userId
        let includeHistory := missionHistoryRequested rawTarget
        match ← missionDetailJson st.store mid callerOpt st.bootstrapAdminId includeHistory with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok none => return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
        | .ok (some body) => return .ok (mkJson 200 body)
      else if req.method == "DELETE" then
        if let some (cCode, cBody) := (← authorizeMissionOp st caller mid true) then
          return .ok (mkJson cCode cBody)
        revokeMissionProxyTokensForMission st.store mid
        revokeSessionScopedMacTethersForMission st.store st.macTether? mid nowEpochSec
        let delRes ← withImmediateTx st.store.missionsDb do
          discard <| execParamQueryUnlocked st.store.missionsDb "DELETE FROM mission_shares WHERE mission_id=?1;" #[mid]
          discard <| execParamQueryUnlocked st.store.missionsDb "DELETE FROM mission_events WHERE mission_id=?1;" #[mid]
          discard <| execParamQueryUnlocked st.store.missionsDb "DELETE FROM mission_runs WHERE mission_id=?1;" #[mid]
          discard <| execParamQueryUnlocked st.store.missionsDb "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]
          execParamQueryUnlocked st.store.missionsDb "DELETE FROM missions WHERE id=?1;" #[mid]
        match delRes with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok _ =>
          discard <| OrbCore.SecretAndApproval.reapPrivilegeLeases st.store nowEpochSec
          return .ok (mkJson 200 "{\"ok\":true}")

  if cleanPath == "/api/control/repair/borrowed-tracks" ||
      (matchRoutePattern? "/api/control/projects/:slug/decisions" rawTarget).isSome then
    return .ok (mkJson 410 "{\"error\":\"removed\"}")

  -- AI Providers CRUD, Usage, CLIProxy Login, Summary & Rate-Limit Metadata (`/api/ai/providers*`, `/api/ai/usage/*`, `/api/ai/proxy/*`)
  if cleanPath.startsWith "/api/ai/usage/" || cleanPath.startsWith "/api/ai/proxy/" then
    let pHub ← match st.providerHub? with | some h => pure h | none => newProviderRuntimeHub
    if let some (pCode, pCtype, pBody) ← dispatchProviderAndAiRoute
        pHub st.store st.cfg.workingDir st.cfg.port st.pacingTracker? st.proxyCooldownsRef
        req.method cleanPath rawTarget req.bodySlice.toByteArray
        caller.userId (caller.role == "admin") caller.isLegacyUnscoped (healthTracker? := st.healthTracker?) then
      return .ok { status := pCode, contentType := pCtype, corsOrigin? := reqOrigin?, body := pBody }

  if cleanPath == "/api/ai/providers" || cleanPath.startsWith "/api/ai/providers/" then
    if let some params := matchRoutePattern? "/api/ai/providers/:id/preference" rawTarget then
      if req.method == "PUT" || req.method == "PATCH" then
        let pid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
        let accounts ← loadHydratedProviders st.store st.cfg.workingDir
        let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
        let some account := accounts.find? (fun p => p.id == pid && providerListedFor p isAdm caller.userId)
          | return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let some userEn := jv.fieldBool? "enabled"
          | return .ok (mkJson 400 "{\"error\":\"missing_enabled_boolean\"}")
        let prefUid := if caller.userId.isEmpty then "admin" else caller.userId
        match ← setUserProviderPref st.store prefUid pid userEn s!"{nowEpochSec}" with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok () =>
          if let some stored ← getAIProvider? st.store pid then
            let obs? ← match st.pacingTracker? with
              | some tr => if isAdm then lookupObservedKeyRpm? tr pid else pure none
              | none => pure none
            return .ok (mkJson 200 (renderAIProviderForCallerJson stored isAdm userEn obs?
              (some (memberProviderDisplayName accounts account))))
          let response := if isAdm then renderHydratedProviderJv account (some userEn)
            else renderMemberHydratedProviderJv account (memberProviderDisplayName accounts account) (some userEn)
          return .ok (mkJson 200 (renderCompact (withMemberGovernanceFields account (some userEn) response)))
    if req.method == "GET" && cleanPath == "/api/ai/providers/audit" then
      if !caller.isLegacyUnscoped then
        if let some (cCode, cBody) := requireAdminPrincipal caller then
          return .ok (mkJson cCode cBody)
      return .ok (mkJson 200 (← listProviderAuditLogJson st.store))
    -- Delegate rich GET list/detail, `/usage`, `/types`, `/reorder`, `/for-backend/*`, `/cli-proxy-login*`, `/:id/{usage,default,health,reset-usage,antigravity/recheck,auth/methods}` BEFORE `:id` PUT/DELETE
    let pHub ← match st.providerHub? with | some h => pure h | none => newProviderRuntimeHub
    if let some (pCode, pCtype, pBody) ← dispatchProviderAndAiRoute
        pHub st.store st.cfg.workingDir st.cfg.port st.pacingTracker? st.proxyCooldownsRef
        req.method cleanPath rawTarget req.bodySlice.toByteArray
        caller.userId (caller.role == "admin") caller.isLegacyUnscoped (healthTracker? := st.healthTracker?) then
      if req.method == "POST" && cleanPath == "/api/ai/providers/reorder" && pCode == 200 then
        let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
        discard <| publishRoutingChainsUpdate st refreshed
      return .ok { status := pCode, contentType := pCtype, corsOrigin? := reqOrigin?, body := pBody }
    if caller.isLegacyUnscoped && req.method == "GET" && cleanPath == "/api/ai/providers" then
      let providers ← listAIProviders st.store
      let mut items : Array String := Array.mkEmpty providers.size
      for p in providers do
        let obs? ← match st.pacingTracker? with
          | some tr => lookupObservedKeyRpm? tr p.id
          | none => pure none
        items := items.push (renderAIProviderJson p obs?)
      return .ok (mkJson 200 ("[" ++ String.intercalate "," items.toList ++ "]"))
    else if req.method == "POST" && cleanPath == "/api/ai/providers" then
      -- Members may add accounts to the shared pool (docs/MULTI_USER.md "Shared inference
      -- providers"): Core picks the id, the key is write-only, `created_by_user_id` records them.
      let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
      if caller.disabled then
        return .ok (mkJson 403 "{\"error\":\"account_disabled\"}")
      let rawBody := String.fromUTF8? req.bodySlice.toByteArray |>.getD ""
      let .ok jv := OrbBin.Json.parse rawBody
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      if let some arVal := jv.field? "auto_reset_on_limit" then
        if arVal != .null && arVal != .bool false then
          return .ok (mkJson 501 "{\"ok\":false,\"error\":\"unsupported\",\"field\":\"auto_reset_on_limit\",\"message\":\"Automatic vendor usage reset redemption is not implemented; auto_reset_on_limit cannot be enabled.\"}")
      let defPid ← nextUniqueId st "prov" nowEpochSec
      let pid := if isAdm then ((jv.fieldStr? "id").getD defPid).trimAscii.toString else defPid
      let pType := ((jv.fieldStr? "provider_type").getD "custom").trimAscii.toString
      let nm := ((jv.fieldStr? "name").getD pType).trimAscii.toString
      let enabled := (jv.fieldBool? "enabled").getD true
      let baseUrl := ((jv.fieldStr? "base_url").getD "").trimAscii.toString
      let apiKey := ((jv.fieldStr? "api_key").getD "").trimAscii.toString
      if !isAdm && !baseUrl.isEmpty && (pType != "custom" || !memberProviderBaseUrlAllowed baseUrl) then
        return .ok (mkJson 403 "{\"error\":\"base_url_not_allowed\",\"field\":\"base_url\"}")
      if !isAdm && apiKey == "cli-proxy-managed" then
        return .ok (mkJson 400 "{\"error\":\"invalid_api_key\",\"field\":\"api_key\"}")
      let .ok rpm? := parseOptionalBoundedU32 jv "rpm_limit" 1 100000
        | return .ok (mkJson 400 "{\"error\":\"invalid_provider_limits\",\"field\":\"rpm_limit\"}")
      let .ok conc? := parseOptionalBoundedU32 jv "max_concurrency" 1 1024
        | return .ok (mkJson 400 "{\"error\":\"invalid_provider_limits\",\"field\":\"max_concurrency\"}")
      let customModelsRes : Except String (Array CustomModelConfig) :=
        match jv.field? "custom_models" with
        | none | some .null => .ok #[]
        | some (.arr arr) => parseCustomModelsStrict arr
        | some _ => .error "custom_models_must_be_array"
      let .ok cModels := customModelsRes
        | return .ok (mkJson 400 "{\"error\":\"invalid_provider_limits\",\"field\":\"custom_models\"}")
      let provRec : AIProviderRecord := {
        id := pid, providerType := pType, name := nm, enabled := enabled,
        baseUrl := baseUrl, apiKey := apiKey, rpmLimit? := rpm?, maxConcurrency? := conc?,
        customModels := cModels, updatedAt := s!"{nowEpochSec}",
        createdByUserId := caller.userId
      }
      match ← upsertAIProvider st.store provRec with
      | .error e => return .ok (mkJson 400 s!"\{\"error\":\"invalid_provider_limits\",\"detail\":{jsonEscape e}}")
      | .ok () =>
        let fields := #["provider_type", "name", "enabled"] ++ (if baseUrl.isEmpty then #[] else #["base_url"]) ++
          (if apiKey.isEmpty then #[] else #["api_key"]) ++ (if rpm?.isSome then #["rpm_limit"] else #[]) ++
          (if conc?.isSome then #["max_concurrency"] else #[]) ++ (if cModels.isEmpty then #[] else #["custom_models"])
        appendProviderAuditLog st.store caller.userId (if isAdm then "admin" else "member") "add" pid fields s!"{nowEpochSec}"
        let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
        discard <| publishRoutingChainsUpdate st refreshed
        return .ok (mkJson 201 (renderAIProviderJson provRec none))
    else if let some params := matchRoutePattern? "/api/ai/providers/:id" rawTarget then
      let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
      if caller.disabled then
        return .ok (mkJson 403 "{\"error\":\"account_disabled\"}")
      let pid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if req.method == "PUT" || req.method == "PATCH" then
        let rawBody := String.fromUTF8? req.bodySlice.toByteArray |>.getD ""
        let .ok jv := OrbBin.Json.parse rawBody
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        if let some arVal := jv.field? "auto_reset_on_limit" then
          if arVal != .null && arVal != .bool false then
            return .ok (mkJson 501 "{\"ok\":false,\"error\":\"unsupported\",\"field\":\"auto_reset_on_limit\",\"message\":\"Automatic vendor usage reset redemption is not implemented; auto_reset_on_limit cannot be enabled.\"}")
        let existing? ← getAIProvider? st.store pid
        if existing?.isNone then
          if !isAdm || !pid.startsWith "cliproxyapi:" then
            return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
          let newEnabled? := jv.fieldBool? "enabled"
          let newReserve? := jv.fieldBool? "reserve_only"
          if newEnabled?.isNone && newReserve?.isNone then
            return .ok (mkJson 400 "{\"error\":\"synthetic_provider_only_supports_enabled\"}")
          let hps ← loadHydratedProviders st.store st.cfg.workingDir (includeDisabledForAll := true)
          let some hp := hps.find? (fun h => h.id == pid)
            | return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
          let newEnabled := newEnabled?.getD hp.enabled
          let newReserve := newReserve?.getD hp.reserveOnly
          if newEnabled != hp.enabled then
            if let some (code, ctype, body) ← syncSidecarAuthFileDisabledForProvider st.store st.cfg.workingDir pid (!newEnabled) then
              return .ok { status := code, contentType := ctype, corsOrigin? := reqOrigin?, body := body }
          if newReserve?.isSome then
            let matRec : AIProviderRecord := {
              id := hp.id, providerType := hp.providerType, name := hp.name,
              enabled := newEnabled, baseUrl := hp.baseUrl, apiKey := hp.apiKey,
              rpmLimit? := hp.rpmLimit?, maxConcurrency? := hp.maxConcurrency?,
              cliProxyAuthFile := hp.boundOauthFile, accountEmail := hp.accountEmail,
              reserveOnly := newReserve, updatedAt := s!"{nowEpochSec}"
            }
            discard <| upsertAIProvider st.store matRec
          let auditFields := #[("enabled", newEnabled?.isSome), ("reserve_only", newReserve?.isSome)].filterMap
            (fun (k, c) => if c then some k else none)
          appendProviderAuditLog st.store caller.userId "admin" "edit" pid auditFields s!"{nowEpochSec}"
          let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
          discard <| publishRoutingChainsUpdate st refreshed
          if newEnabled && !hp.enabled then
            if let some hub := st.providerHub? then refreshProviderUsageOnEnable hub st.store st.cfg.workingDir pid
          let updatedHp := { hp with enabled := newEnabled, reserveOnly := newReserve }
          let uPrefs ← if caller.isLegacyUnscoped then pure #[] else getUserProviderPrefs st.store caller.userId
          let uEn? := if caller.isLegacyUnscoped then none else some (isUserProviderEnabled uPrefs pid)
          let row := withMemberGovernanceFields updatedHp uEn?
            (renderHydratedProviderForCaller hps updatedHp true caller.userId #[] uEn? none false)
          return .ok (mkJson 200 (renderCompact row))
        let some existing := existing?
          | return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
        let own := !existing.createdByUserId.isEmpty && existing.createdByUserId == caller.userId
        -- Members edit settings of any shared account; credentials, global enablement, and endpoint only on their own.
        if !isAdm then
          if !own && (jv.fieldBool? "enabled").any (· != existing.enabled) then
            return .ok (mkJson 403 "{\"error\":\"admin_required\",\"field\":\"enabled\"}")
          if !own && (jv.fieldBool? "reserve_only").any (· != existing.reserveOnly) then
            return .ok (mkJson 403 "{\"error\":\"admin_required\",\"field\":\"reserve_only\"}")
          let newKey := ((jv.fieldStr? "api_key").getD "").trimAscii.toString
          if !newKey.isEmpty && (!own || newKey == "cli-proxy-managed") then
            return .ok (mkJson 403 "{\"error\":\"not_account_owner\",\"field\":\"api_key\"}")
          match jv.field? "base_url" with
          | none => pure ()
          | some v =>
            let nb := (v.asStr?.getD "").trimAscii.toString
            if nb != existing.baseUrl then
              if !own || existing.providerType != "custom" || (!nb.isEmpty && !memberProviderBaseUrlAllowed nb) then
                return .ok (mkJson 403 "{\"error\":\"base_url_not_allowed\",\"field\":\"base_url\"}")
        let (nm, enabled) :=
          if !isAdm && !own then
            let merged := Orb.HarnessCloudSpec.mergeMemberAccountEdit
              { accountId := existing.id
                globalEnabled := existing.enabled
                ownerRole := if existing.createdByUserId.isEmpty then "admin" else "member"
                userEnabled := true
                displayName := existing.name }
              { requestedGlobalEnabled? := jv.fieldBool? "enabled"
                requestedOwnerRole? := jv.fieldStr? "owner_role"
                userEnabled? := none
                displayName? := jv.fieldStr? "name" }
            (merged.displayName, merged.globalEnabled)
          else
            let nm := match jv.fieldStr? "name" with
              | some s => let t := s.trimAscii.toString; if t.isEmpty then existing.name else t
              | none => existing.name
            (nm, (jv.fieldBool? "enabled").getD existing.enabled)
        let baseUrl := match jv.field? "base_url" with
          | none => existing.baseUrl
          | some .null => ""
          | some (.str s) => s.trimAscii.toString
          | some _ => existing.baseUrl
        let apiKey := match jv.fieldStr? "api_key" with
          | some s => let t := s.trimAscii.toString; if t.isEmpty then existing.apiKey else t
          | none => existing.apiKey
        let rpmRes : Except String (Option UInt32) :=
          match jv.field? "rpm_limit" with
          | none => .ok existing.rpmLimit?
          | some .null => .ok none
          | some _ => parseOptionalBoundedU32 jv "rpm_limit" 1 100000
        let .ok rpm? := rpmRes
          | return .ok (mkJson 400 "{\"error\":\"invalid_provider_limits\",\"field\":\"rpm_limit\"}")
        let concRes : Except String (Option UInt32) :=
          match jv.field? "max_concurrency" with
          | none => .ok existing.maxConcurrency?
          | some .null => .ok none
          | some _ => parseOptionalBoundedU32 jv "max_concurrency" 1 1024
        let .ok conc? := concRes
          | return .ok (mkJson 400 "{\"error\":\"invalid_provider_limits\",\"field\":\"max_concurrency\"}")
        let modelsRes : Except String (Array CustomModelConfig) :=
          match jv.field? "custom_models" with
          | none => .ok existing.customModels
          | some .null => .ok #[]
          | some (.arr arr) => parseCustomModelsStrict arr
          | some _ => .error "custom_models_must_be_array"
        let .ok cModels := modelsRes
          | return .ok (mkJson 400 "{\"error\":\"invalid_provider_limits\",\"field\":\"custom_models\"}")
        let reserveOnly := (jv.fieldBool? "reserve_only").getD existing.reserveOnly
        let updated : AIProviderRecord := {
          existing with
          name := nm, enabled := enabled, baseUrl := baseUrl, apiKey := apiKey,
          rpmLimit? := rpm?, maxConcurrency? := conc?, customModels := cModels,
          reserveOnly := reserveOnly,
          updatedAt := s!"{nowEpochSec}"
        }
        match ← upsertAIProvider st.store updated (memberEdit := !isAdm && !own) (credentialOwner := own) with
        | .error "provider_changed" => return .ok (mkJson 409 "{\"error\":\"provider_changed\"}")
        | .error e => return .ok (mkJson 400 s!"\{\"error\":\"invalid_provider_limits\",\"detail\":{jsonEscape e}}")
        | .ok () =>
          let changed := #[("name", existing.name != updated.name), ("enabled", existing.enabled != updated.enabled),
            ("base_url", existing.baseUrl != updated.baseUrl), ("api_key", existing.apiKey != updated.apiKey),
            ("rpm_limit", existing.rpmLimit? != updated.rpmLimit?),
            ("max_concurrency", existing.maxConcurrency? != updated.maxConcurrency?),
            ("reserve_only", existing.reserveOnly != updated.reserveOnly),
            ("custom_models", existing.customModels != updated.customModels)].filterMap
            (fun (k, c) => if c then some k else none)
          appendProviderAuditLog st.store caller.userId (if isAdm then "admin" else "member") "edit" pid changed s!"{nowEpochSec}"
          let syncErr? ← if existing.enabled != updated.enabled then
            syncSidecarAuthFileDisabledForProvider st.store st.cfg.workingDir pid (!updated.enabled)
          else pure none
          let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
          discard <| publishRoutingChainsUpdate st refreshed
          if let some (code, ctype, body) := syncErr? then
            return .ok { status := code, contentType := ctype, body := body }
          if updated.enabled && !existing.enabled then
            if let some hub := st.providerHub? then refreshProviderUsageOnEnable hub st.store st.cfg.workingDir pid
          if !isAdm && !own then
            let uPrefs ← getUserProviderPrefs st.store caller.userId
            return .ok (mkJson 200 (renderAIProviderForCallerJson updated false (isUserProviderEnabled uPrefs updated.id)))
          let obs? ← match st.pacingTracker? with
            | some tr => if isAdm then lookupObservedKeyRpm? tr updated.id else pure none
            | none => pure none
          return .ok (mkJson 200 (renderAIProviderJson updated obs?))
      else if req.method == "DELETE" then
        let existing? ← getAIProvider? st.store pid
        -- Members delete only accounts they added; operator/legacy rows stay admin-only.
        if !isAdm then
          match existing? with
          | none => return .ok (mkJson 404 "{\"error\":\"provider_not_found\"}")
          | some e =>
            if e.createdByUserId.isEmpty || e.createdByUserId != caller.userId then
              return .ok (mkJson 403 "{\"error\":\"not_account_owner\"}")
        if let some (code, ctype, body) ← deleteSidecarAuthFileForProvider st.store st.cfg.workingDir pid then
          return .ok { status := code, contentType := ctype, corsOrigin? := reqOrigin?, body := body }
        match ← deleteAIProvider st.store pid with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok () =>
          if isAdm then
            removeLegacyAIProviderJson st.cfg.workingDir st.store.rootDir pid
          if existing?.isSome || pid.startsWith "cliproxyapi:" then
            appendProviderAuditLog st.store caller.userId (if isAdm then "admin" else "member") "delete" pid #[] s!"{nowEpochSec}"
          let refreshed ← loadRoutingChainsFromStore st.store st.cfg.workingDir
          discard <| publishRoutingChainsUpdate st refreshed
          return .ok (mkJson 200 "{\"ok\":true}")

  -- Harness Backends & Curated Provider Model Catalog (`/api/backends`, `/api/providers`, `/api/providers/backend-models`, `/api/providers/antigravity-models`)
  if req.method == "GET" && cleanPath == "/api/backends" then
    let backendsJson :=
      "[" ++
      "{\"id\":\"claudecode\",\"name\":\"Claude Code\",\"native_plan\":true}," ++
      "{\"id\":\"codex\",\"name\":\"Codex\",\"native_plan\":true}," ++
      "{\"id\":\"grok\",\"name\":\"Grok\",\"native_plan\":false}," ++
      "{\"id\":\"pi\",\"name\":\"Pi\",\"native_plan\":true}," ++
      "{\"id\":\"opencode\",\"name\":\"OpenCode\",\"native_plan\":false}," ++
      "{\"id\":\"antigravity\",\"name\":\"Antigravity CLI\",\"native_plan\":true}," ++
      "{\"id\":\"vibe\",\"name\":\"Mistral Vibe\",\"native_plan\":true}" ++
      "]"
    return .ok (mkJson 200 backendsJson)

  if req.method == "GET" && cleanPath == "/api/providers" then
    return .ok (mkJson 200 (← renderProviderCatalogJson st.store st.cfg.workingDir caller))

  if req.method == "GET" && ["/api/providers/antigravity-models", "/api/antigravity-models",
      "/api/providers/backend-models"].contains cleanPath then
    if let some (_, rawNode) := (parseQueryParams rawTarget).find? (fun p => p.1 == "node_id") then
      let some node := percentDecodeStrict rawNode | return .ok (mkJson 400 "{}")
      let (_, nodes) ← loadStaticRemoteNodes
      unless (← NativeCanary.load).permitsNode node caller.userId do return .ok (mkJson 403 "{\"error\":\"node_owner_required\"}")
      if let some owner ← nativeNodeOwner? st.store nodes node then
        if owner.isEmpty || caller.userId != owner then return .ok (mkJson 403 "{\"error\":\"node_owner_required\"}")
        unless ← hasCurrentNativeEnrollment st.store node owner do
          return .ok (mkJson 409 "{\"error\":\"native_owner_enrollment_required\"}")
        return .ok (mkJson 503 "{\"error\":\"native_owner_executor_unavailable\"}")

  if cleanPath.startsWith "/api/providers/" || cleanPath == "/api/antigravity-models" then
    if cleanPath != "/api/providers/backend-models" then
      let pHub ← match st.providerHub? with | some h => pure h | none => newProviderRuntimeHub
      if let some (pCode, pCtype, pBody) ← dispatchProviderAndAiRoute
          pHub st.store st.cfg.workingDir st.cfg.port st.pacingTracker? st.proxyCooldownsRef
          req.method cleanPath rawTarget req.bodySlice.toByteArray
          caller.userId (caller.role == "admin") caller.isLegacyUnscoped (healthTracker? := st.healthTracker?) then
        return .ok { status := pCode, contentType := pCtype, corsOrigin? := reqOrigin?, body := pBody }

  if req.method == "GET" && cleanPath == "/api/providers/backend-models" then
    return .ok (mkJson 200 (← renderBackendModelsJson st caller rawTarget nowEpochSec))

  -- Model Routing Controls (`"/api/model-routing"` / `/api/model-routing/chains`)
  if cleanPath.startsWith "/api/model-routing" then
    let pHub ← match st.providerHub? with | some h => pure h | none => newProviderRuntimeHub
    let probeBearer? ← if ← authenticateProxyRequest st req.headers nowEpochSec then
        pure (extractProxyToken? req.headers nowEpochSec)
      else pure (if st.cfg.proxySecret.isEmpty then none else some st.cfg.proxySecret)
    if let some (mCode, mCtype, mBody) ← dispatchProviderAndAiRoute
        pHub st.store st.cfg.workingDir st.cfg.port st.pacingTracker? st.proxyCooldownsRef
        req.method cleanPath rawTarget req.bodySlice.toByteArray
        caller.userId (caller.role == "admin") caller.isLegacyUnscoped (healthTracker? := st.healthTracker?)
        (probeBearer? := probeBearer?) then
      return .ok { status := mCode, contentType := mCtype, corsOrigin? := reqOrigin?, body := mBody }
    if req.method != "GET" && !caller.isLegacyUnscoped then
      if let some (cCode, cBody) := requireAdminPrincipal caller then
        return .ok (mkJson cCode cBody)
    let resolveId? : Option String :=
      if cleanPath.startsWith "/api/model-routing/chains/" && cleanPath.endsWith "/resolve" then
        let mid := ((cleanPath.drop "/api/model-routing/chains/".length).toString.dropEnd "/resolve".length).toString
        let d := (percentDecodeStrict mid).getD mid
        if d.isEmpty then none else some d
      else none
    if let some resolveId := resolveId? then
      if req.method == "GET" then
        if !caller.isLegacyUnscoped then
          if let some (cCode, cBody) := requireAdminPrincipal caller then
            return .ok (mkJson cCode cBody)
        let cid := resolveId
        let chains ← loadRoutingChainsFromStore st.store st.cfg.workingDir
        discard <| publishRoutingChainsUpdate st chains (forceBump := false)
        match chains.find? (fun c => c.id == cid) with
        | none => return .ok (mkJson 404 "{\"error\":\"chain_not_found\"}")
        | some ch =>
          let resolvedJson ← renderResolvedChainJson ch st.pacingTracker?
          return .ok (mkJson 200 resolvedJson)
    -- Chain CRUD in the Rust `ChainResponse` shape. One loader serves list, get,
    -- create and update, so the clients' `ModelChain` type has a single producer.
    let isoOf := fun (raw : String) =>
      let t := raw.trimAscii.toString
      if t.isEmpty then formatEpochIso8601Utc nowEpochSec
      else match t.toNat? with
        | some n => formatEpochIso8601Utc n.toUInt64
        | none => t
    let loadChainRows : IO (Array JVal) := do
      let .ok rs ← execParamQuery st.store.missionsDb
          OrbCore.ProxyModelRouting.chainRowsSql #[]
        | throw (IO.userError "routing_chain_store_unavailable")
      return OrbCore.ProxyModelRouting.chainResponses (rs.extract 1 rs.size) isoOf (formatEpochIso8601Utc nowEpochSec)
    -- Built-in chain ids contain a slash (`builtin/smart`), and proxies may decode `%2F` before
    -- the request reaches Core: the id is everything after `/chains/`, decoded.
    let chainsPrefix := "/api/model-routing/chains/"
    let chainId? : Option String :=
      if cleanPath.startsWith chainsPrefix then
        let rest := (cleanPath.drop chainsPrefix.length).toString
        let decoded := (percentDecodeStrict rest).getD rest
        if decoded.isEmpty || decoded.endsWith "/resolve" || decoded.endsWith "/test" then none else some decoded
      else none
    if req.method == "GET" && cleanPath == "/api/model-routing/chains" then
      return .ok (mkJson 200 (renderCompact (.arr (← loadChainRows))))
    else if req.method == "GET" && chainId?.isSome then
      match (← loadChainRows).find? (fun c => c.fieldStr? "id" == chainId?) with
      | some c => return .ok (mkJson 200 (renderCompact c))
      | none => return .ok (mkJson 404 "{\"error\":\"chain_not_found\"}")
    else if req.method == "DELETE" && chainId?.isSome then
      let cid := chainId?.getD ""
      if cid.startsWith "builtin/" then
        return .ok (mkJson 400 "{\"error\":\"builtin_chain_cannot_be_deleted\"}")
      let .ok found ← execParamQuery st.store.missionsDb "SELECT 1 FROM model_routing_chains WHERE id=?1;" #[cid]
        | return .ok (mkJson 500 "{\"error\":\"routing_chain_store_unavailable\"}")
      if found.size ≤ 1 then return .ok (mkJson 404 "{\"error\":\"chain_not_found\"}")
      discard <| execParamQuery st.store.missionsDb "DELETE FROM model_routing_chains WHERE id=?1;" #[cid]
      discard <| publishRoutingChainsUpdate st (← loadRoutingChainsFromStore st.store st.cfg.workingDir)
      return .ok (mkJson 200 "{\"ok\":true}")
    else if (req.method == "POST" && cleanPath == "/api/model-routing/chains") ||
            (req.method == "PUT" && chainId?.isSome) then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let defCid ← nextUniqueId st "chain" nowEpochSec
      let cid := chainId?.orElse (fun _ => (jv.fieldStr? "id").map (·.trimAscii.toString) |>.filter (!·.isEmpty)) |>.getD defCid
      let existing? := (← loadChainRows).find? (fun c => c.fieldStr? "id" == some cid)
      if cid.startsWith "builtin/" && (req.method == "POST" || existing?.isNone) then
        return .ok (mkJson 400 "{\"error\":\"builtin_chain_id_reserved\"}")
      let .ok storedRows ← execParamQuery st.store.missionsDb "SELECT models_json FROM model_routing_chains WHERE id=?1;" #[cid]
        | return .ok (mkJson 500 "{\"error\":\"routing_chain_store_unavailable\"}")
      -- Entries are stored under one spelling per provider, whatever the editor sent.
      let chainProviders ← listAIProviders st.store
      -- A partial update keeps every field it does not name (the desktop's
      -- "set default" sends only `is_default`).
      let modelsJson? := match (jv.field? "entries").orElse (fun _ => jv.field? "models") with
        | some arr@(.arr _) => some (OrbCore.ProxyModelRouting.keepStoredEntrySettings
            (canonicalizeChainEntriesJson chainProviders (renderCompact arr))
            ((storedRows[1]?.bind (·[0]?)).getD "[]"))
        | _ => (jv.fieldStr? "models_json").orElse fun _ =>
            (storedRows[1]?.bind (·[0]?)).orElse fun _ =>
              existing?.map (fun (c : JVal) => renderCompact (c.fieldOrNull "entries"))
      let some modelsJson := modelsJson?
        | return .ok (mkJson 400 "{\"error\":\"entries_required\"}")
      if modelsJson == "[]" then return .ok (mkJson 400 "{\"error\":\"entries_required\"}")
      let nm := (jv.fieldStr? "name").orElse (fun _ => existing?.bind (·.fieldStr? "name")) |>.getD cid
      let strip := (jv.fieldBool? "strip_thinking").orElse (fun _ => existing?.bind (·.fieldBool? "strip_thinking")) |>.getD false
      let nowIso := formatEpochIso8601Utc nowEpochSec
      let created := (existing?.bind (·.fieldStr? "created_at")).getD nowIso
      if jv.fieldBool? "is_default" == some true then
        -- Materialise the current flags first so exactly one chain is the default.
        for c in (← loadChainRows) do
          discard <| execParamQuery st.store.missionsDb "UPDATE model_routing_chains SET is_default=0 WHERE id=?1;" #[(c.fieldStr? "id").getD ""]
      let isDefSql := match jv.fieldBool? "is_default" with
        | some true => "1" | some false => "0"
        | none => if (existing?.bind (·.fieldBool? "is_default")).getD false then "1" else "0"
      match ← execParamQuery st.store.missionsDb
        ("INSERT INTO model_routing_chains(id,name,models_json,updated_at,created_at,is_default,strip_thinking) VALUES(?1,?2,?3,?4,?5,CAST(?6 AS INTEGER),CAST(?7 AS INTEGER)) " ++
         "ON CONFLICT(id) DO UPDATE SET name=excluded.name,models_json=excluded.models_json,updated_at=excluded.updated_at,created_at=excluded.created_at,is_default=excluded.is_default,strip_thinking=excluded.strip_thinking;")
        #[cid, nm, modelsJson, nowIso, created, isDefSql, if strip then "1" else "0"] with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ =>
        discard <| publishRoutingChainsUpdate st (← loadRoutingChainsFromStore st.store st.cfg.workingDir)
        let saved := ((← loadChainRows).find? (fun (c : JVal) => c.fieldStr? "id" == some cid)).getD .null
        return .ok (mkJson (if req.method == "POST" then 201 else 200) (renderCompact saved))
    else
      return .ok (mkJson 404 "{\"error\":\"not_found\"}")

  -- Managed Compute Fleet (`/api/managed-machines*`, `/api/remote-nodes`)
  if let some params := matchRoutePattern? "/api/managed-machines/providers/:provider/preference" rawTarget then
    if req.method == "PUT" || req.method == "PATCH" then
      let prov := canonicalizeProvider ((params.find? (fun p => p.1 == "provider")).map Prod.snd |>.getD "")
      if !isKnownProvider prov then
        return .ok (mkJson 400 "{\"error\":\"unknown_provider\"}")
      let some mst := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let some en := jv.fieldBool? "enabled"
        | return .ok (mkJson 400 "{\"error\":\"missing_enabled_boolean\"}")
      let prefUid := if caller.userId.isEmpty then "admin" else caller.userId
      match ← setUserManagedPref mst prefUid prov en s!"{nowEpochSec}" with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok () =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"provider\":{jsonEscape prov},\"user_enabled\":{if en then "true" else "false"}}")

  if let some params := matchRoutePattern? "/api/managed-machines/providers/:provider" rawTarget then
    if req.method == "PUT" || req.method == "PATCH" || req.method == "DELETE" then
      if let some (cCode, cBody) := requireAdminPrincipal caller then
        return .ok (mkJson cCode cBody)
      let prov := canonicalizeProvider ((params.find? (fun p => p.1 == "provider")).map Prod.snd |>.getD "")
      if !isKnownProvider prov then
        return .ok (mkJson 400 "{\"error\":\"unknown_provider\"}")
      let some mst := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let cachedFleet ← st.managedRef.get
      let .ok mf ← loadManagedFleet mst cachedFleet.enabled cachedFleet.boatEnabled
          cachedFleet.dailyCapCents cachedFleet.spentTodayCents cachedFleet.maxConcurrent
        | return .ok (mkJson 503 "{\"error\":\"managed_fleet_unavailable\"}")
      let nextBoatEn := if prov == "boat" then (jv.fieldBool? "enabled").getD (if req.method == "DELETE" then false else mf.boatEnabled) else mf.boatEnabled
      let nextFleetEn := Orb.ManagedProviderAvailability.fleetAfterProviderUpdate mf.enabled (jv.fieldBool? "enabled")
      let providerEnabled? := if req.method == "DELETE" then some false else jv.fieldBool? "enabled"
      let nextMaxConc := (jv.fieldUInt64? "max_concurrent").getD mf.maxConcurrent
      if let some apiKey := (jv.fieldStr? "api_key").map (·.trimAscii.toString) |>.filter (!·.isEmpty) then
        if let .error error ← sealProviderSecret st.store.rootDir prov apiKey then
          return .ok (mkJson (if error == "managed_secret_seal_busy" then 409 else 500)
            (renderCompact (.obj #[("error", .str "managed_provider_secret_seal_failed")])))
      if let some enabled := providerEnabled?.filter (fun _ => prov != "boat") then
        if let .error error ← ManagedProviderSettings.setEnabled mst prov enabled (formatEpochIso8601Utc nowEpochSec) then
          return .ok (mkJson 500 (renderCompact (.obj #[("error", .str error)])))
      if let .error e ← saveManagedFleetConfig mst nextFleetEn nextBoatEn mf.dailyCapCents mf.spentTodayCents nextMaxConc then
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      if let .ok live ← loadManagedFleet mst nextFleetEn nextBoatEn mf.dailyCapCents mf.spentTodayCents nextMaxConc then
        st.managedRef.set live
      return .ok (mkJson 200 "{\"ok\":true}")

  if cleanPath == "/api/managed-machines/budget" && (req.method == "PUT" || req.method == "PATCH") then
    if let some (cCode, cBody) := requireAdminPrincipal caller then
      return .ok (mkJson cCode cBody)
    let some mst := st.managedStore?
      | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    let cachedFleet ← st.managedRef.get
    let .ok mf ← loadManagedFleet mst cachedFleet.enabled cachedFleet.boatEnabled
        cachedFleet.dailyCapCents cachedFleet.spentTodayCents cachedFleet.maxConcurrent
      | return .ok (mkJson 503 "{\"error\":\"managed_fleet_unavailable\"}")
    let nextEn := (jv.fieldBool? "enabled").getD mf.enabled
    let nextBoat := (jv.fieldBool? "boat_enabled").getD mf.boatEnabled
    let nextCap := (jv.fieldUInt64? "daily_cap_cents").getD mf.dailyCapCents
    let nextConc := (jv.fieldUInt64? "max_concurrent").getD mf.maxConcurrent
    if let .error e ← saveManagedFleetConfig mst nextEn nextBoat nextCap mf.spentTodayCents nextConc then
      return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    if let .ok live ← loadManagedFleet mst nextEn nextBoat nextCap mf.spentTodayCents nextConc then
      st.managedRef.set live
    return .ok (mkJson 200 "{\"ok\":true}")

  if req.method == "GET" && cleanPath == "/api/managed-machines/spend" then
    let mf ← st.managedRef.get
    let callerUidOpt := if caller.isLegacyUnscoped then none else some caller.userId
    let (infS, cmpS) ← if caller.userId.isEmpty then pure (0, 0) else getUserSpentTodayCents st.store caller.userId utcDay
    match st.managedStore? with
    | none =>
      return .ok (mkJson 200 (renderManagedBudgetJson mf callerUidOpt (infS + cmpS) caller.dailySpendCapCents?))
    | some mst =>
      match ← loadManagedFleet mst mf.enabled mf.boatEnabled mf.dailyCapCents mf.spentTodayCents mf.maxConcurrent with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok live =>
        st.managedRef.set live
        return .ok (mkJson 200 (renderManagedBudgetJson live callerUidOpt (infS + cmpS) caller.dailySpendCapCents?))

  if cleanPath == "/api/managed-machines" then
    if req.method == "GET" then
      let mf ← st.managedRef.get
      let callerUidOpt := if caller.isLegacyUnscoped then none else some caller.userId
      let (infS, cmpS) ← if caller.userId.isEmpty then pure (0, 0) else getUserSpentTodayCents st.store caller.userId utcDay
      match st.managedStore? with
      | none =>
        return .ok (mkJson 200 (renderManagedBudgetJson mf callerUidOpt (infS + cmpS) caller.dailySpendCapCents?))
      | some mst =>
        let uPrefs ← getUserManagedPrefs mst (if caller.userId.isEmpty then "admin" else caller.userId)
        match ← loadManagedFleet mst mf.enabled mf.boatEnabled mf.dailyCapCents mf.spentTodayCents mf.maxConcurrent with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok live =>
          st.managedRef.set live
          let .ok catalog ← loadManagedProviderCatalog mst st.store.rootDir live (caller.role == "admin") uPrefs
              (st.managedProvisioningOverride?.map Prod.fst)
            | return .ok (mkJson 503 "{\"error\":\"managed_provider_catalog_unavailable\"}")
          let machines ← annotateManagedQueueWaits ((OrbBin.Json.parse (renderManagedMachinesJson live callerUidOpt
            (caller.role == "admin") uPrefs (infS + cmpS) caller.dailySpendCapCents?
            (leanciRate := (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)))).toOption.getD (.obj #[]))
          return .ok (mkJson 200 (renderCompact (machines.setField "providers" catalog)))
    else if req.method == "POST" then
      if let some (cCode, cBody) := checkPlacementForCaller caller 3 0 then
        return .ok (mkJson cCode cBody)
      let some mst := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let rawProv := ((jv.fieldStr? "provider").getD "boat").trimAscii.toString.toLower
      let canonProv := canonicalizeProvider rawProv
      let uPrefs ← getUserManagedPrefs mst (if caller.userId.isEmpty then "admin" else caller.userId)
      let instanceDefault ← defaultManagedProvider
      let prov ←
        if rawProv == "auto" then
          -- The instance default first, then the first provider this user enabled.
          match (#[instanceDefault] ++ knownProviders).find? (fun p => isUserManagedProviderEnabled uPrefs p) with
          | some p => pure p
          | none => return .ok (mkJson 403 "{\"error\":\"provider_disabled_for_user\",\"message\":\"No cloud providers are enabled in your preferences.\"}")
        else if !isKnownProvider canonProv then
          return .ok (mkJson 400 "{\"error\":\"unknown_provider\"}")
        else if !isUserManagedProviderEnabled uPrefs canonProv then
          return .ok (mkJson 403 "{\"error\":\"provider_disabled_for_user\",\"message\":\"This cloud provider is disabled in your preferences.\"}")
        else
          pure canonProv
      -- A retry gets its receipt back before any admission is re-run.
      let waitReady := (jv.fieldBool? "wait").getD false
      let providerRetryKey := (lookupHeaderCI req.headers "idempotency-key").getD ""
      let actionArgs := jv.setField "provider" (.str prov)
      let actionOwner : ManagedSpawnActions.Owner := {
        userId := caller.userId, missionId := (jv.fieldStr? "owner_mission_id").getD "" }
      let actionReply (accepted preview : JVal) : CoreHttpResponse :=
        let stored := (accepted.field? "result").getD (.obj #[])
        let state := (accepted.fieldStr? "state").getD ""
        if (state == "failed" || state == "uncertain") && (stored.fieldStr? "error").isSome then
          mkJson ((stored.fieldNat? "http_status").getD 409) (renderCompact
            (stored.setField "action_id" ((accepted.field? "action_id").getD .null) |>.setField "action_state" (.str state)))
        else
          -- A replay returns the first request's machine, not this request's fresh ID.
          let machine := if (stored.fieldStr? "id").isSome then stored else preview
          mkJson 202 (renderCompact (machine.setField "action_id" ((accepted.field? "action_id").getD .null)
            |>.setField "action_state" (.str state)
            |>.setField "poll_url" ((accepted.field? "poll_url").getD .null)))
      if !waitReady then
        match ← ManagedSpawnActions.replay? st.store actionOwner providerRetryKey actionArgs with
        | .error e => return .ok (mkJson 409 (renderCompact (.obj #[("error", .str e)])))
        | .ok (some prior) => return .ok (actionReply prior (.obj #[]))
        | .ok none => pure ()
      let mf0 ← st.managedRef.get
      let live ← match ← loadManagedFleet mst mf0.enabled mf0.boatEnabled mf0.dailyCapCents mf0.spentTodayCents mf0.maxConcurrent with
        | .ok l => pure l
        | .error _ => pure mf0
      let ttlMins := (jv.fieldUInt64? "ttl_minutes").getD 60
      let sz := (jv.fieldStr? "size").getD "small"
      let estCents ← match quoteManagedSpawnCents prov sz ttlMins (st.managedProvisioningOverride?.map Prod.fst) (rate := (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)) with
        | .ok cents => pure cents
        | .error e => return .ok (mkJson 400 (renderCompact (.obj #[("error", .str e)])))
      let (infS, cmpS) ← if caller.userId.isEmpty then pure (0, 0) else getUserSpentTodayCents st.store caller.userId utcDay
      let userAdmission? := managedUserAdmissionOf caller.role caller.dailySpendCapCents?
        infS cmpS (← memberMaxMachines)
      -- Name the real refusal: a disabled fleet or provider is not a spend cap.
      if !live.enabled then
        return .ok (mkJson 409 "{\"error\":\"managed_fleet_disabled\",\"message\":\"Managed machines are turned off for this Core.\"}")
      let providerEnabled ← match ← ManagedProviderSettings.isEnabled mst prov with
        | .ok value => pure value
        | .error e => return .ok (mkJson 503 (renderCompact (.obj #[("error", .str e)])))
      if !providerEnabled then
        return .ok (mkJson 409 (renderCompact (.obj #[("error", .str "provider_disabled"), ("provider", .str prov)])))
      let denyCode :=
        admitManagedSpawnMultiUser live estCents (infS + cmpS) caller.dailySpendCapCents? ttlMins.toUInt32
      if denyCode == 2 then
        return .ok (mkJson 429 "{\"error\":\"daily_spend_cap_exceeded\",\"scope\":\"user\"}")
      if denyCode != 0 then
        -- The shared gate also refuses a full fleet; only report a cap that is really exceeded.
        if estCents > live.dailyCapCents || live.spentTodayCents > live.dailyCapCents - estCents then
          return .ok (mkJson 429 "{\"error\":\"daily_spend_cap_exceeded\",\"scope\":\"global\"}")
        return .ok (mkJson 429 (renderCompact (.obj #[("error", .str "managed_concurrency_limit_reached"),
          ("max_concurrent", JVal.uint64 live.maxConcurrent)])))
      let defVmId ← nextUniqueId st "vm" nowEpochSec
      let vmId := (jv.fieldStr? "id").getD defVmId
      let sbName ← newManagedSandboxName ((jv.fieldStr? "name").orElse (fun _ => jv.fieldStr? "sandbox_name") |>.getD "")
      let vmRec : ManagedMachine := {
        id := vmId
        sandboxName := sbName
        provider := prov
        size := sz
        status := "provisioning"
        ownerMission := (jv.fieldStr? "owner_mission_id").getD ""
        ttlMinutes := ttlMins
        spentCents := estCents
        cordoned := false
        nodeBootEpoch := 1
        deletableAtSec := nowEpochSec
        expiresAtSec := nowEpochSec + ttlMins * 60
        ownerKind := "user"
        requestedByMissionId := (jv.fieldStr? "owner_mission_id").getD ""
        ownerUserId := caller.userId
      }
      -- A saved snapshot is restored only inside one project: the owning mission's,
      -- when the caller owns that mission; an admin may name the project directly.
      let requestedSnapshot := ((jv.fieldStr? "from_snapshot").orElse
        (fun _ => jv.fieldStr? "managed_from_snapshot") |>.getD "").trimAscii.toString
      let resolvedSnapshot ← if requestedSnapshot.isEmpty then pure "" else do
        let privileged := caller.role == "admin" || caller.isLegacyUnscoped
        let ownerMission? ← getMission? st.store vmRec.ownerMission
        let missionProject := match ownerMission? with
          | some mission => if privileged || mission.ownerUserId == caller.userId then mission.project else ""
          | none => ""
        let askedProject := ((jv.fieldStr? "project").getD "").trimAscii.toString
        let snapshotProject := if privileged && !askedProject.isEmpty then askedProject else missionProject
        let snapshotProvider ← match st.managedProvisioningOverride? with
          | some pair => pure pair.1
          | none => match ← resolveManagedProvider st.store.rootDir prov with
            | .ok p => pure p
            | .error e => return .ok (mkJson 409 (renderCompact (.obj #[("error", .str e)])))
        match ← resolveProjectSnapshot st.store snapshotProvider snapshotProject requestedSnapshot with
        | .ok name => pure name
        | .error e => return .ok (mkJson 409 (renderCompact (.obj #[("error", .str e)])))
      let work : IO (Except String JVal) := do
        match ← spawnConfiguredManagedWorker mst st.store.rootDir live vmRec jv providerRetryKey st.managedProvisioningOverride? userAdmission? resolvedSnapshot with
        | .error e => return .error e
        | .ok spawned =>
          if spawned.created && !caller.userId.isEmpty && estCents > 0 then
            discard <| addUserSpendCents st.store caller.userId utcDay 0 estCents s!"{nowEpochSec}"
          if let .ok refreshed ← loadManagedFleet mst live.enabled live.boatEnabled live.dailyCapCents (live.spentTodayCents + estCents) live.maxConcurrent then
            st.managedRef.set refreshed
          return .ok ((OrbBin.Json.parse (renderManagedMachineItemJson spawned.machine (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))).toOption.getD (.obj #[]))
      -- `wait: true` keeps the blocking contract (Change machine needs a ready
      -- node). Otherwise answer at once with the provisioning machine and an
      -- action to poll; readiness takes minutes.
      if waitReady then
        match ← work with
        | .error e =>
          let status := if #["provider_at_capacity", "managed_provider_availability_unavailable", "provider_capacity_timeout", "provider_wait_exceeded"].contains e then 503 else 409
          return .ok (mkJson status s!"\{\"error\":{jsonEscape e}}")
        | .ok item => return .ok (mkJson 201 (renderCompact item))
      let actionKey ← if providerRetryKey.trimAscii.toString.isEmpty then newUuidV4 else pure providerRetryKey
      let preview := (OrbBin.Json.parse (renderManagedMachineItemJson vmRec (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour))).toOption.getD (.obj #[])
      -- What the spawn would refuse without renting is refused now, with the
      -- same status as before, so a client never sees a machine that vanishes.
      let admit := preflightConfiguredManagedSpawn mst st.store.rootDir live vmRec jv
        st.managedProvisioningOverride? resolvedSnapshot
      match ← ManagedSpawnActions.submit st.store actionOwner actionKey actionArgs work admit preview with
      | .error e =>
        let status := if #["provider_at_capacity", "managed_provider_availability_unavailable", "provider_capacity_timeout", "provider_wait_exceeded"].contains e then 503 else 409
        return .ok (mkJson status (renderCompact (.obj #[("error", .str e)])))
      | .ok accepted => return .ok (actionReply accepted preview)

  if let some params := ((matchRoutePattern? "/api/managed-machines/:id/stop" rawTarget).orElse
       (fun _ => matchRoutePattern? "/api/managed-machines/:id/resume" rawTarget)).orElse
       (fun _ => matchRoutePattern? "/api/managed-machines/:id/extend" rawTarget) then
    if req.method == "POST" then
      let vmId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let some mst := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
      let some (mRec, _) ← getManagedMachine? mst vmId
        | return .ok (mkJson 404 "{\"error\":\"managed_machine_not_found\"}")
      if !caller.isLegacyUnscoped && mRec.ownerUserId != caller.userId then
        return .ok (mkJson 404 "{\"error\":\"managed_machine_not_found\"}")
      let action := if cleanPath.endsWith "/stop" then "stop"
        else if cleanPath.endsWith "/extend" then "extend" else "resume"
      let body := req.bodySlice.toByteArray
      let .ok operationArgs := if body.isEmpty then Except.ok (.obj #[]) else OrbBin.Json.parseBytes body
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let ctx : ManagedLifecycleContext := {
        store := st.store, fleet := (← st.managedRef.get), override? := st.managedProvisioningOverride?
      }
      match ← runConfiguredManagedLifecycle mst ctx vmId action nowEpochSec operationArgs
          ((lookupHeaderCI req.headers "idempotency-key").getD "") with
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
      | .ok result =>
        let mf ← st.managedRef.get
        if let .ok live ← loadManagedFleet mst mf.enabled mf.boatEnabled mf.dailyCapCents mf.spentTodayCents mf.maxConcurrent then
          st.managedRef.set live
        return .ok (mkJson 200 (renderCompact result))
  dispatchFleetActions st req nowEpochSec rawTarget cleanPath reqOrigin? caller mkJson queueRefusal utcDay

private def dispatchFleetActions
    (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64)
    (rawTarget cleanPath : String) (reqOrigin? : Option String) (caller : CallerPrincipal)
    (mkJson : Nat → String → CoreHttpResponse) (queueRefusal : String → String → CoreHttpResponse) (utcDay : String) :
    IO (Except ByteArray CoreHttpResponse) := do
  if let some params := matchRoutePattern? "/api/managed-machines/actions/:id" rawTarget then
    if req.method == "GET" then
      let actionId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      match ← ManagedSpawnActions.read? st.store actionId { userId := caller.userId, missionId := "" }
          (caller.isLegacyUnscoped || caller.role == "admin") false with
      | .ok (some action) => return .ok (mkJson 200 (renderCompact action))
      | _ => return .ok (mkJson 404 "{\"error\":\"managed_action_not_found\"}")

  if let some params := matchRoutePattern? "/api/managed-machines/:id" rawTarget then
    let vmId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    -- Keep the provider settings/catalog routes out of the machine-ID matcher.
    let reserved := #["settings", "providers", "snapshots"]
    if (req.method == "DELETE" || req.method == "GET") && !reserved.contains vmId then
      let some mst := st.managedStore?
        | return .ok (mkJson 503 "{\"error\":\"managed_store_unavailable\"}")
      let some (mRec, _) ← getManagedMachine? mst vmId
        | return .ok (mkJson 404 "{\"error\":\"managed_machine_not_found\"}")
      if !caller.isLegacyUnscoped && mRec.ownerUserId != caller.userId then
        return .ok (mkJson 404 "{\"error\":\"managed_machine_not_found\"}")
      if req.method == "GET" then
        return .ok (mkJson 200 (renderManagedMachineItemJson mRec (← OrbCore.ManagedProvider.leanciMilliCentsPerVcpuHour)))
      let ctx : ManagedLifecycleContext := {
        store := st.store, fleet := (← st.managedRef.get), override? := st.managedProvisioningOverride?
      }
      match ← runConfiguredManagedLifecycle mst ctx vmId "destroy" nowEpochSec with
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
      | .ok _ =>
        let mf ← st.managedRef.get
        if let .ok live ← loadManagedFleet mst mf.enabled mf.boatEnabled mf.dailyCapCents mf.spentTodayCents mf.maxConcurrent then
          st.managedRef.set live
        return .ok (mkJson 200 "{\"ok\":true}")

  if req.method == "GET" && cleanPath == "/api/remote-nodes" then
    let mf ← st.managedRef.get
    let callerUidOpt := if caller.isLegacyUnscoped then none else some caller.userId
    let isRnAdmin := caller.isLegacyUnscoped || caller.role == "admin"
    let (infS, cmpS) ← if caller.userId.isEmpty then pure (0, 0) else getUserSpentTodayCents st.store caller.userId utcDay
    let nowIsoRn := formatEpochIso8601Utc nowEpochSec
    match st.managedStore? with
    | none =>
      let fv ← buildComputeFleetJVal st.relayHub? none mf callerUidOpt (infS + cmpS) caller.dailySpendCapCents? st.store.rootDir nowIsoRn (some st.store) 2500 isRnAdmin (some nowEpochSec)
      return .ok (mkJson 200 (renderCompact fv))
    | some mst =>
      match ← loadManagedFleet mst mf.enabled mf.boatEnabled mf.dailyCapCents mf.spentTodayCents mf.maxConcurrent with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok live =>
        st.managedRef.set live
        let fv ← buildComputeFleetJVal st.relayHub? (some mst) live callerUidOpt (infS + cmpS) caller.dailySpendCapCents? st.store.rootDir nowIsoRn (some st.store) 2500 isRnAdmin (some nowEpochSec)
        return .ok (mkJson 200 (renderCompact fv))

  -- Durable follow-up queue (`GET|POST /api/control/queue`, `PATCH /api/control/queue/:id`, `POST /api/control/queue/:id/step`, `POST /api/control/queue/:id/requeue`)
  if cleanPath == "/api/control/queue" then
    if req.method == "GET" then
      let missionId := ((parseQueryParams rawTarget).find? (fun p => p.1 == "mission_id")).map Prod.snd |>.getD ""
      if missionId.isEmpty then
        return .ok (mkJson 400 "{\"error\":\"missing_mission_id\"}")
      if let some (cCode, cBody) := (← authorizeMissionOp st caller missionId false) then
        return .ok (mkJson cCode cBody)
      match ← listRemoteQueueJson st.store "core" missionId with
      | .ok body => return .ok (mkJson 200 body)
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    else if req.method == "POST" then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let missionId := (jv.fieldStr? "mission_id").getD ""
      let rawContent := (jv.fieldStr? "content").getD ""
      if missionId.isEmpty || rawContent.trimAscii.toString.isEmpty then
        return .ok (mkJson 400 "{\"error\":\"missing_mission_or_content\"}")
      if let some (cCode, cBody) := (← authorizeMissionOp st caller missionId false) then
        return .ok (mkJson cCode cBody)
      let defMsgId ← nextUniqueId st "qmsg" nowEpochSec
      let messageId := (jv.fieldStr? "id").getD defMsgId
      let source := (jv.fieldStr? "source").getD (if caller.isLegacyUnscoped then "control" else s!"user:{caller.username}")
      match ← enqueueStructuredFollowup st.store "core" messageId missionId rawContent source s!"{nowEpochSec}" with
      | .ok stored =>
        return .ok (mkJson 201 s!"\{\"id\":{jsonEscape messageId},\"mission_id\":{jsonEscape missionId},\"content\":{jsonEscape stored},\"source\":{jsonEscape source},\"sender_user_id\":{jsonEscape caller.userId},\"sender_username\":{jsonEscape caller.username}}")
      | .error e =>
        if e.startsWith "deferred_batch_" then
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  -- Collection cancel: clients should not have to know every queued id to
  -- clear a mission's pending prefix. Item DELETE remains the single-item form (`FUP-01`).
  if req.method == "DELETE" && cleanPath == "/api/control/queue" then
    let missionId := ((parseQueryParams rawTarget).find? (fun p => p.1 == "mission_id")).map Prod.snd |>.getD ""
    if missionId.isEmpty then
      return .ok (mkJson 400 "{\"error\":\"missing_mission_id\"}")
    if let some (cCode, cBody) := (← authorizeMissionOp st caller missionId false) then
      return .ok (mkJson cCode cBody)
    match ← cancelMissionWaitingQueue st.store "core" missionId s!"{nowEpochSec}" with
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    | .ok cancelled =>
      return .ok (mkJson 200 s!"\{\"ok\":true,\"mission_id\":{jsonEscape missionId},\"cancelled\":{cancelled}}")

  if let some params := matchRoutePattern? "/api/control/queue/:id/step" rawTarget then
    if req.method == "POST" then
      let messageId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !caller.isLegacyUnscoped then
        let qRows ← execParamQuery st.store.missionsDb
          "SELECT mission_id FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;" #[messageId]
        let qMid? := match qRows with | .ok rs => (rs[1]?.bind (·[0]?)).filter (!·.isEmpty) | .error _ => none
        match qMid? with
        | none => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
        | some qMid =>
          if let some (cCode, cBody) := (← authorizeMissionOp st caller qMid false) then
            return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let op := ((jv.fieldNat? "op").getD 0).toUInt8
      let runGen := s!"{(jv.fieldNat? "run_generation").getD 1}"
      let bootEp := s!"{(jv.fieldNat? "node_boot_epoch").map Nat.toUInt64 |>.getD st.store.bootEpoch}"
      let delivSeq := s!"{(jv.fieldNat? "delivery_seq").getD 0}"
      let uncertain : UInt8 := if (jv.fieldBool? "uncertain_timeout").getD false then 1 else ((jv.fieldNat? "uncertain_timeout").getD 0).toUInt8
      let opConfirm : UInt8 := if (jv.fieldBool? "operator_confirmed").getD false then 1 else ((jv.fieldNat? "operator_confirmed").getD 0).toUInt8
      let nextContent := (jv.fieldStr? "content").getD ""
      match ← stepQueueItem st.store "core" messageId op runGen bootEp delivSeq s!"{nowEpochSec}" uncertain opConfirm nextContent with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok .notFound => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
      | .ok (.rejected reason) => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
      | .ok (.ok rec) =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape rec.messageId},\"mission_id\":{jsonEscape rec.missionId},\"phase\":{rec.phase.toNat},\"phase_name\":{jsonEscape (queuePhaseName rec.phase)},\"delivered_seq\":{rec.deliveredSeq}}")

  if let some params := matchRoutePattern? "/api/control/queue/:id/requeue" rawTarget then
    if req.method == "POST" then
      let messageId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !caller.isLegacyUnscoped then
        let qRows ← execParamQuery st.store.missionsDb
          "SELECT mission_id FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;" #[messageId]
        let qMid? := match qRows with | .ok rs => (rs[1]?.bind (·[0]?)).filter (!·.isEmpty) | .error _ => none
        match qMid? with
        | none => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
        | some qMid =>
          if let some (cCode, cBody) := (← authorizeMissionOp st caller qMid false) then
            return .ok (mkJson cCode cBody)
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let opConfirm : UInt8 := if (jv.fieldBool? "operator_confirmed").getD false then 1 else ((jv.fieldNat? "operator_confirmed").getD 0).toUInt8
      match ← stepQueueItem st.store "core" messageId 4 "0" s!"{st.store.bootEpoch}" "0" s!"{nowEpochSec}" 0 opConfirm "" with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok .notFound => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
      | .ok (.rejected reason) => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
      | .ok (.ok rec) =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape rec.messageId},\"phase\":{rec.phase.toNat}}")

  if let some params := matchRoutePattern? "/api/control/queue/:id/send-now" rawTarget then
    if req.method == "POST" then
      let msgId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let qRows ← execParamQuery st.store.missionsDb
        ("SELECT mission_id, COALESCE(sequence,0), COALESCE(state,''), COALESCE(phase,0)," ++
         "CASE WHEN json_valid(payload) AND json_extract(payload,'$.job_id') IS NOT NULL THEN 1 ELSE 0 END " ++
         "FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;") #[msgId]
      let .ok rs := qRows | return .ok (mkJson 500 "{\"error\":\"Queue query failed\"}")
      if rs.size ≤ 1 then return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
      let qMid := (rs[1]![0]?).getD ""
      if let some (cCode, cBody) := (← authorizeMissionOp st caller qMid false) then
        return .ok (mkJson cCode cBody)
      let qState := (rs[1]![2]?).getD ""
      let qPhase := ((rs[1]![3]?).bind String.toNat?).getD 0
      let qHasJob := ((rs[1]![4]?).bind String.toNat?).getD 0 != 0
      if qState != "waiting" || qPhase != 0 || qHasJob then
        return .ok (mkJson 409 "{\"error\":\"already_claimed_or_delivered\",\"message\":\"already_claimed_or_delivered\"}")
      let qParams := parseQueryParams rawTarget
      let interrupt := ((qParams.find? (fun p => p.1 == "interrupt")).map Prod.snd |>.getD "false") == "true"
      -- Promote `msgId` ahead of the mission's waiting prefix using the table-wide
      -- minimum `sequence - 1` so `sequence INTEGER PRIMARY KEY` can NEVER collide
      -- with another mission's row or a previously delivered row (`FUP-02`).
      let promoteWaitingHeadUnlocked : IO (Except String Bool) := do
        let .ok curRows ← execParamQueryUnlocked st.store.missionsDb
            ("SELECT COALESCE(sequence,0), COALESCE(state,''), COALESCE(phase,0)," ++
             "CASE WHEN json_valid(payload) AND json_extract(payload,'$.job_id') IS NOT NULL THEN 1 ELSE 0 END " ++
             "FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;") #[msgId]
          | return .error "queue_read_failed"
        if curRows.size ≤ 1 then return .error "message_not_in_queue"
        if (curRows[1]![1]?).getD "" != "waiting" || ((curRows[1]![2]?).bind String.toNat?).getD 0 != 0 ||
            ((curRows[1]![3]?).bind String.toNat?).getD 0 != 0 then
          return .error "already_claimed_or_delivered"
        let curSeq := ((curRows[1]![0]?).bind String.toInt?).getD 0
        let .ok minRows ← execParamQueryUnlocked st.store.missionsDb
            ("SELECT COALESCE(MIN(sequence), 0) FROM remote_message_queue " ++
             "WHERE user_id='core' AND mission_id=?1 AND state='waiting' AND COALESCE(phase,0)=0 " ++
             "AND (NOT json_valid(payload) OR json_extract(payload,'$.job_id') IS NULL);") #[qMid]
          | return .error "queue_read_failed"
        let missionMinSeq := if minRows.size > 1 then ((minRows[1]![0]?).bind String.toInt?).getD curSeq else curSeq
        if curSeq ≤ missionMinSeq then
          return .ok false
        let .ok globalRows ← execParamQueryUnlocked st.store.missionsDb
            "SELECT COALESCE(MIN(sequence), 1) FROM remote_message_queue;" #[]
          | return .error "queue_read_failed"
        let globalMinSeq := if globalRows.size > 1 then ((globalRows[1]![0]?).bind String.toInt?).getD 1 else 1
        let targetSeq := min (missionMinSeq - 1) (globalMinSeq - 1)
        if let .error e ← execParamQueryUnlocked st.store.missionsDb
            "UPDATE remote_message_queue SET sequence=?2 WHERE user_id='core' AND message_id=?1 AND state='waiting' AND COALESCE(phase,0)=0;"
            #[msgId, s!"{targetSeq}"] then
          return .error e
        return .ok true
      if !interrupt then
        match ← withImmediateTx st.store.missionsDb promoteWaitingHeadUnlocked with
        | .error "already_claimed_or_delivered" =>
          return .ok (mkJson 409 "{\"error\":\"already_claimed_or_delivered\",\"message\":\"already_claimed_or_delivered\"}")
        | .error "message_not_in_queue" =>
          return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
        | .error e =>
          return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok promoted =>
          return .ok (mkJson 200 (renderCompact (.obj #[("ok", .bool true), ("mission_id", .str qMid), ("delivered", .bool false), ("promoted", .bool promoted)])))
      let some mr ← getMission? st.store qMid
        | return .ok (mkJson 404 "{\"error\":\"mission_not_found\"}")
      let isTerminalStatus := ownerTerminalOfStatus mr.status == 1 ||
        #["succeeded", "acknowledged", "archived"].contains mr.status
      if isTerminalStatus then
        return .ok (mkJson 200 (renderCompact (.obj #[("ok", .bool true), ("mission_id", .str qMid), ("delivered", .bool false), ("promoted", .bool false)])))
      let remoteNode? := (← resolveMissionRemoteNode? st.store st.managedStore? qMid).map (·.trimAscii.toString) |>.filter (!·.isEmpty)
      if remoteNode?.isNone then
        return .ok (mkJson 409 "{\"error\":\"interrupt_not_supported\",\"message\":\"interrupt_not_supported\"}")
      let some sup := st.remoteSup?
        | return .ok (mkJson 503 "{\"error\":\"remote_dispatch_unavailable\",\"message\":\"remote_dispatch_unavailable\"}")
      -- Atomically promote this waiting row to the head and fence the active turn's
      -- `run_generation` (retaining `remote_message_queue`), then cancel any live remote
      -- job and wake the follow-up pump only once cancel is confirmed (or no live job existed).
      let nowIso := formatEpochIso8601Utc nowEpochSec
      let fenceRes ← withImmediateTx st.store.missionsDb do
        let .ok _ ← promoteWaitingHeadUnlocked | return .error "queue_promote_failed"
        let upd ← execParamQueryUnlocked st.store.missionsDb
          ("UPDATE missions SET status='active', terminal_reason='', run_generation=COALESCE(run_generation,1)+1, " ++
           "state_revision=COALESCE(state_revision,0)+1, updated_at=?2 " ++
           "WHERE id=?1 AND status NOT IN ('completed','succeeded','failed','cancelled','acknowledged','archived') RETURNING id;")
          #[qMid, nowIso]
        match upd with
        | .error e => return .error e
        | .ok rows =>
          if rows.size ≤ 1 then return .ok false
          let _ ← execParamQueryUnlocked st.store.missionsDb
            ("UPDATE mission_runs SET execution_state='terminal', terminal_reason='send_now_interrupt', updated_at=?2 " ++
             "WHERE mission_id=?1 AND execution_state NOT IN ('terminal','completed','failed','aborted');")
            #[qMid, nowIso]
          return .ok true
      match fenceRes with
      | .error e =>
        if e == "queue_promote_failed" then
          return .ok (mkJson 409 "{\"error\":\"already_claimed_or_delivered\",\"message\":\"already_claimed_or_delivered\"}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok false =>
        return .ok (mkJson 200 (renderCompact (.obj #[("ok", .bool true), ("mission_id", .str qMid), ("delivered", .bool false), ("promoted", .bool false)])))
      | .ok true =>
        discard <| IO.asTask (prio := .dedicated) do
          let hadLive : Bool ← match ← execParamQuery st.store.missionsDb
              "SELECT 1 FROM remote_node_jobs WHERE mission_id=?1 AND state NOT IN ('terminal','completed','succeeded','failed','aborted','cancelled','lost') LIMIT 1;"
              #[qMid] with
            | .ok rows => pure (decide (rows.size > 1))
            | .error _ => pure false
          let cancelled ← cancelActiveRemoteJobForMission st.store st.managedStore? st.relayHub? qMid "Interrupted by send-now"
          -- Only wake the pump immediately if there was no live remote job or cancellation
          -- was confirmed; if the node is partitioned, `cancel_requested` stays durable so
          -- the poller finishes cancelling before the pump submits the next turn (`FUP-02`).
          if !hadLive || cancelled then
            let wakeEpoch ← nowEpoch
            discard <| tickRemoteFollowupPump st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir wakeEpoch
        return .ok (mkJson 200 (renderCompact (.obj #[("ok", .bool true), ("mission_id", .str qMid), ("delivered", .bool false), ("promoted", .bool true)])))

  if let some params := matchRoutePattern? "/api/control/queue/:id" rawTarget then
    if req.method == "PATCH" then
      let messageId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !caller.isLegacyUnscoped then
        let qRows ← execParamQuery st.store.missionsDb
          "SELECT mission_id FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;" #[messageId]
        let qMid? := match qRows with | .ok rs => (rs[1]?.bind (·[0]?)).filter (!·.isEmpty) | .error _ => none
        match qMid? with
        | none => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
        | some qMid =>
          if let some (cCode, cBody) := (← authorizeMissionOp st caller qMid false) then
            return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let some rawContent := jv.fieldStr? "content"
        | return .ok (mkJson 400 "{\"error\":\"content must be a string\"}")
      let content := rawContent.trimAscii.toString
      if content.isEmpty then
        return .ok (mkJson 400 "{\"error\":\"A queued message cannot be empty; remove it instead\"}")
      match ← editRemoteMessage st.store "core" messageId content with
      | .error e =>
        if e.startsWith "deferred_batch_" then
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok .NotFound => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
      | .ok .AlreadyDelivered =>
        return .ok (mkJson 409 "{\"error\":\"This message was already sent; it can no longer be edited\"}")
      | .ok (.Edited missionId source?) =>
        let sourceJson := match source? with | some s => jsonEscape s | none => "null"
        let eventPayload := s!"\{\"type\":\"user_message\",\"id\":{jsonEscape messageId},\"content\":{jsonEscape content},\"queued\":true,\"mission_id\":{jsonEscape missionId},\"source\":{sourceJson},\"sender_user_id\":{jsonEscape caller.userId},\"sender_username\":{jsonEscape caller.username}}"
        let _ ← appendMissionEvent st.store missionId "user_message" eventPayload s!"{nowEpochSec}"
        return .ok (mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape messageId},\"content\":{jsonEscape content}}")
    else if req.method == "DELETE" then
      let messageId := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !caller.isLegacyUnscoped then
        let qRows ← execParamQuery st.store.missionsDb
          "SELECT mission_id FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;" #[messageId]
        let qMid? := match qRows with | .ok rs => (rs[1]?.bind (·[0]?)).filter (!·.isEmpty) | .error _ => none
        match qMid? with
        | none => return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
        | some qMid =>
          if let some (cCode, cBody) := (← authorizeMissionOp st caller qMid false) then
            return .ok (mkJson cCode cBody)
      -- Cancel through the same lifecycle step as `revokeContinuations` (`op = 5`, `SM-04`):
      -- only a queued row (`phase = 0`) admits it; claimed/delivered/tombstone rows are 409 no-ops,
      -- and an already-cancelled row (`phase = 4`, `queue_admit:4:5`) is a repeat delete (`404`).
      match ← stepQueueItem st.store "core" messageId 5 "0" s!"{st.store.bootEpoch}" "0" s!"{nowEpochSec}" 0 0 "" with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok .notFound | .ok (.rejected "queue_admit:4:5") =>
        return .ok (mkJson 404 "{\"error\":\"message not in queue\"}")
      -- Claimed rows are mid-send and delivered/tombstoned rows are consumed: answer a stable,
      -- client-understood code (clients drop the card), never the raw `queue_admit:x:y` reason.
      | .ok (.rejected "queue_admit:1:5") =>
        return .ok (mkJson 409 "{\"error\":\"already_claimed\"}")
      | .ok (.rejected "queue_admit:2:5") | .ok (.rejected "queue_admit:3:5") =>
        return .ok (mkJson 409 "{\"error\":\"already_delivered\"}")
      | .ok (.rejected _) => return .ok (mkJson 409 "{\"error\":\"not_cancellable\"}")
      | .ok (.ok rec) =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"id\":{jsonEscape rec.messageId},\"mission_id\":{jsonEscape rec.missionId},\"phase\":{rec.phase.toNat},\"phase_name\":{jsonEscape (queuePhaseName rec.phase)}}")

  -- Mission Cyber Access (`GET|PATCH /api/control/missions/:id/cyber`)
  if let some params := matchRoutePattern? "/api/control/missions/:id/cyber" rawTarget then
    let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
    if let some (cCode, cBody) := (← authorizeMissionOp st caller mid (req.method != "GET")) then
      return .ok (mkJson cCode cBody)
    let some mission ← getMission? st.store mid
      | return .ok (mkJson 404 "{\"error\":\"Mission not found\"}")
    if req.method == "GET" then
      match ← readSelection st.cfg.workingDir mid with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok sel =>
        let outBody ← match ← readReceipt? st.cfg.workingDir mid with
          | some r =>
            if receiptIsCurrent mission.backend mission.modelOverride false sel r then
              pure (confirmedResponse sel r)
            else pure (selectionResponse sel)
          | none => pure (selectionResponse sel)
        return .ok (mkJson 200 outBody)
    else if req.method == "PATCH" then
      if mission.backend != "codex" then
        return .ok (mkJson 400 "{\"error\":\"Cyber selection is available for Codex only.\"}")
      if !(← isMissionIdleForCyberChange st mission) then
        return .ok (mkJson 409 "{\"error\":\"Stop the running turn before changing Cyber Access; the choice applies on the next launch.\"}")
      let rawBody := String.fromUTF8? req.bodySlice.toByteArray |>.getD ""
      let .ok (.obj fields) := OrbBin.Json.parse rawBody
        | return .ok (mkJson 400 "{\"error\":\"invalid_cyber_mode\"}")
      if fields.any (fun (k, _) => k != "mode" && k != "expected_revision") then
        return .ok (mkJson 400 "{\"error\":\"unknown_cyber_field\"}")
      let some rawMode := (fields.find? (fun (k, _) => k == "mode")).bind (fun p => p.2.asStr?)
        | return .ok (mkJson 400 "{\"error\":\"invalid_cyber_mode\"}")
      let some mode := parseMode? rawMode
        | return .ok (mkJson 400 "{\"error\":\"invalid_cyber_mode\"}")
      if let some expRev := (fields.find? (fun (k, _) => k == "expected_revision")).bind (fun p => p.2.asStr?) then
        let cur ← match ← readSelection st.cfg.workingDir mid with
          | .ok s => pure s
          | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        if cur.revision != expRev then
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape clientSelectionConflict}}")
      let effectiveModel := if mission.modelOverride.isEmpty then defaultCodexModel else mission.modelOverride
      if let .error e := mode.program effectiveModel then
        return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
      let rawRev ← newUuidV4
      let sel : Selection := { mode := mode, revision := (parseUuidCanonical? rawRev).getD rawRev }
      match ← writePending st.cfg.workingDir mid sel with
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      | .ok () => return .ok (mkJson 200 (selectionResponse sel))

  -- Cyber capability probe (`GET /api/control/cyber-capabilities`)
  if req.method == "GET" && cleanPath == "/api/control/cyber-capabilities" then
    let q := parseQueryParams rawTarget
    let model? := ((q.find? (fun p => p.1 == "model")).map Prod.snd).filter (fun s => !s.trimAscii.toString.isEmpty)
    let mode := ((q.find? (fun p => p.1 == "mode")).bind (fun p => parseMode? p.2)).getD .standard
    let remote := ((q.find? (fun p => p.1 == "remote")).map Prod.snd).getD "" == "true"
    return .ok (mkJson 200 (capabilitiesJson remote mode model?))

  -- Mission Follow-up Message (`POST /api/control/message`)
  if req.method == "POST" && cleanPath == "/api/control/message" then
    let rawBody := String.fromUTF8? req.bodySlice.toByteArray |>.getD "{}"
    let bodyJv := (OrbBin.Json.parse rawBody).toOption.getD (.obj #[])
    let content := (bodyJv.fieldStr? "content").getD ""
    let mid? := (bodyJv.fieldStr? "mission_id").filter (fun s => !s.isEmpty)
    if let some mid := mid? then
      if !isSafeMissionId mid then
        return .ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}")
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid false) then
        return .ok (mkJson cCode cBody)
      if (← isCloudMission st.store mid) then
        let cHub ← match st.cloudHub? with | some h => pure h | none => newCloudRuntimeHub
        let (fCode, fCtype, fBody) ← handleCloudFollowUp cHub st.store st.broadcastHub? st.cfg.port mid bodyJv
        return .ok { status := fCode, contentType := fCtype, corsOrigin? := reqOrigin?, body := fBody }
    let defMsgId ← nextUniqueId st "msg" nowEpochSec
    let msgId := (bodyJv.fieldStr? "client_message_id").getD defMsgId
    let mission? ← match mid? with
      | some mid => getMission? st.store mid
      | none => pure none
    let mut remoteGoalFollowup? : Option String := none
    if let some rawGoalObj := parseGoalPrefix? content then
      if let some m := mission? then
        if m.placementKind == "remote" || m.placementKind == "remote_node" || m.placementKind == "managed_vm" ||
            (← resolveMissionRemoteNode? st.store st.managedStore? m.id).isSome then
          let capability := if RemoteGoal.supportsHarness m.backend && st.remoteSup?.isSome
            then RemoteGoal.Capability.coreEmulated else .unavailable
          match RemoteGoal.admit capability false rawGoalObj with
          | .error .emptyObjective =>
            return .ok (mkJson 400 "{\"error\":\"Goal mode requires a non-empty objective.\"}")
          | .error _ =>
            return .ok (mkJson 400 "{\"error\":\"remote_goal_unsupported: This remote harness cannot continue a Goal. Choose a Goal-capable harness or send a standard turn.\"}")
          | .ok obj =>
            remoteGoalFollowup? := some obj
    let mut promoteCyber? : Option (String × Selection × String) := none
    if let some mid := mid? then
      if let some m := mission? then
        if m.backend == "codex" then
          if let .error e := validateGoalMessage content (bodyHasImages bodyJv) then
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
          let isIdle ← isMissionIdleForCyberChange st m
          let saved ← match ← (if isIdle then readSelection st.cfg.workingDir mid else readCommittedSelection st.cfg.workingDir mid) with
            | .ok s => pure s
            | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
          let effectiveModel := if m.modelOverride.isEmpty then defaultCodexModel else m.modelOverride
          if let .error e := saved.mode.program effectiveModel then
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
          if (parseGoalPrefix? content).isSome then
            if let .error e := validateGoalSelection saved.mode true then
              return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
          let reqMode? ← match bodyJv.fieldStr? "cyber_access" with
            | none => pure none
            | some rawCyber =>
              match parseMode? rawCyber with
              | some rm => pure (some rm)
              | none => return .ok (mkJson 400 "{\"error\":\"invalid_cyber_mode\"}")
          let reqRev? := bodyJv.fieldStr? "cyber_revision"
          if isIdle && saved.mode != .automatic then
            if let .error e := validateClientSelection saved reqMode? reqRev? then
              return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
          else if reqMode?.isSome || reqRev?.isSome then
            if let some rm := reqMode? then
              if rm != saved.mode then
                return .ok (mkJson 409 s!"\{\"error\":{jsonEscape clientSelectionConflict}}")
            if let some rr := reqRev? then
              if rr != saved.revision then
                return .ok (mkJson 409 s!"\{\"error\":{jsonEscape clientSelectionConflict}}")
          if isIdle && saved.revision != nilRevision then
            promoteCyber? := some (mid, saved, effectiveModel)
    let mut selectedSkills : Array SelectedSkill := #[]
    if !(references content).isEmpty then
      let proj? := mission?.bind (fun m =>
        if m.project.isEmpty then none
        else if caller.isLegacyUnscoped then some m.project
        else some ((unscopeProjectSlugForOwner m.ownerUserId st.bootstrapAdminId m.project).getD m.project))
      let harness := (mission?.map (·.backend)).getD "opencode"
      match ← selectDelivered st.cfg.workingDir proj? harness content st.store.rootDir (mission?.map (·.ownerUserId) |>.getD caller.userId) st.bootstrapAdminId with
      | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
      | .ok sel => selectedSkills := sel
    if let some (mid, saved, effectiveModel) := promoteCyber? then
      match ← promote st.cfg.workingDir mid saved.mode saved.revision with
      | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
      | .ok promoted =>
        if promoted.mode != .automatic then
          discard <| writeBinding st.cfg.workingDir mid {
            revision := promoted.revision, key := s!"remote-launch:{mid}", model := effectiveModel
          }
    let nowIso := formatEpochIso8601Utc nowEpochSec
    let delivContent := if selectedSkills.isEmpty then content else withDirective content selectedSkills
    let mut queued := false
    -- A managed mission's Core-run turn is still running: the message waits in the queue
    -- for `tickLocalFollowupPump` instead of being refused (`local_run_busy`).
    let mut localQueued := false
    let mut dispatchedRemote := false
    let mut localRefused := false
    -- Reserve before enqueue, append or spawn. Never release an uncertain claim
    -- once dispatch begins. The authorized retry gets the original receipt.
    let receiptScope := controlMessageReceiptScope caller.userId (mid?.getD "")
    let keyed := mid?.isSome && (bodyJv.fieldStr? "client_message_id").any (!·.isEmpty)
    if keyed then
      match ← claimIdempotencySlot st.store receiptScope msgId nowIso with
      | .error _ => return .ok (mkJson 500 "{\"error\":\"message_claim_failed\"}")
      | .ok .InFlight => return .ok (mkJson 409 "{\"error\":\"message_outcome_uncertain\"}")
      | .ok (.Replayed rec) => return .ok (mkJson rec.statusCode rec.bodyJson)
      | .ok .Claimed => pure ()
    if let some mid := mid? then
      let evPayload :=
        s!"\{\"type\":\"user_message\",\"id\":{jsonEscape msgId},\"content\":{jsonEscape content}," ++
        s!"\"mission_id\":{jsonEscape mid},\"sender_user_id\":{jsonEscape caller.userId},\"sender_username\":{jsonEscape caller.username}}"
      if let (some sup, some m, some targetNode) := (st.remoteSup?, mission?, ← resolveMissionRemoteNode? st.store st.managedStore? mid) then
        dispatchedRemote := true
        if m.status == "active" || m.status == "pending" ||
            (m.backend == "antigravity" && (← OrbCore.RemoteDispatch.hasQuotaWait st.store mid)) then
          if let .error e ← enqueueStructuredFollowup st.store "core" msgId mid delivContent "control" nowIso then
            -- The enqueue transaction rolled back. A retry may safely reuse this message ID.
            if keyed then
              if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
            return .ok (queueRefusal msgId e)
          queued := true
        else
          let isAutoManagedTarget :=
            let tl := targetNode.trimAscii.toString.toLower
            tl == "auto-managed" || tl.startsWith "auto-managed:"
          if isAutoManagedTarget && st.managedStore?.isSome then
            let (_, proxyBase) ← resolveRemoteCallbackUrls sup targetNode
            if let .error pErr := validateRemoteLaunchPlan m.backend delivContent proxyBase then
              if keyed then
                if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                  return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
              return .ok (mkJson (remoteDispatchHttpStatus pErr) s!"\{\"error\":{jsonEscape pErr}}")
          let (resolvedNode, rentedVmId) ← match ← resolveManagedTarget st caller mid m.ownerUserId m.project targetNode bodyJv nowEpochSec with
            | .ok pair => pure pair
            | .error (.preflight (errCode, errBody)) =>
              if keyed then
                if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                  return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
              return .ok (mkJson errCode errBody)
            | .error (.provisioning (errCode, errBody)) => return .ok (mkJson errCode errBody)
          let resolvedNode ← match ← resolveDirectTargetOrHungError st mid resolvedNode with
            | .ok n => pure n
            | .error (errCode, errBody) =>
              if keyed && rentedVmId.isEmpty then
                if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                  return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
              return .ok (mkJson errCode errBody)
          let effTagsJson ← if !rentedVmId.isEmpty then
            updateMissionBoundManagedNode st.store mid resolvedNode nowIso
          else pure m.tagsJson
          let mut goalDispatch? : Option (String × UInt64) := none
          let mut launchPrompt := delivContent
          if let some goalObj := remoteGoalFollowup? then
            match ← activateRemoteGoalOnMission st.store mid goalObj nowIso false with
            | .error e =>
              if keyed && rentedVmId.isEmpty then
                discard <| abortIdempotencySlot st.store receiptScope msgId
              return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
            | .ok none =>
              if let .error e ← enqueueStructuredFollowup st.store "core" msgId mid delivContent "control" nowIso then
                if keyed && rentedVmId.isEmpty then
                  if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                    return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
                return .ok (queueRefusal msgId e)
              queued := true
            | .ok (some nextGen) =>
              goalDispatch? := some ("", nextGen)
              let goalPrompt := remoteGoalPrompt goalObj
              launchPrompt := if selectedSkills.isEmpty then goalPrompt else withDirective goalPrompt selectedSkills
          if !queued then
            if let .error _ ← appendMissionEvent st.store mid "user_message" evPayload nowIso then
              if keyed && rentedVmId.isEmpty then
                if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                  return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
              return .ok (mkJson 500 "{\"error\":\"message_append_failed\"}")
            if let some goalObj := remoteGoalFollowup? then
              let goalEv := renderCompact (.obj #[("status", .str "active"), ("objective", .str goalObj),
                ("iteration", .num "0"), ("reason", .str "remote_goal_started")])
              discard <| appendMissionEvent st.store mid "goal_status" goalEv nowIso
              if !(← isBroadcastHubBridged st.broadcastHub?) then
                publishControlEvent st.broadcastHub? "goal_status" goalEv (some mid)
            let mut resumeSid? : Option String := none
            if let .ok sRows ← execParamQuery st.store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
              if sRows.size > 1 then
                let s := (cell sRows[1]! 0).trimAscii.toString
                if !s.isEmpty then resumeSid? := some s
            let isSide := (OrbBin.Json.parse effTagsJson).toOption.bind JVal.asArr? |>.getD #[] |>.any (fun v => v.asStr? == some "side-question")
            if let some tSink := st.telemetrySink? then
              let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
              let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
              observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid content nowEpochSec
            let spec : RemoteTurnSpec := {
              missionId        := mid
              targetNodeId     := resolvedNode
              backend          := m.backend
              modelOverride    := if (m.backend == "opencode" || m.backend == "pi") && m.modelOverride.isEmpty then "builtin/smart" else m.modelOverride
              modelEffort      := m.modelEffort
              workingDirectory := m.workingDirectory
              project          := m.project
              ownerUserId      := m.ownerUserId
              authorityMode    := m.authorityMode
              placementKind    := m.placementKind
              reservedDiskGib  := m.reservedDiskGib
              tagsJson         := effTagsJson
              prompt           := launchPrompt
              resumeSessionId? := resumeSid?
              sideQuestion     := isSide
              goalDispatch?    := goalDispatch?
            }
            if let .error dispErr ← submitRemoteMissionTurn st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir spec nowEpochSec then
              if !(dispErr == "remote_goal_dispatch_fenced" || dispErr.startsWith "remote_dispatch_uncertain:" ||
                  dispErr.startsWith "remote_accept_persist_failed:") && !rentedVmId.isEmpty then
                if let some mst := st.managedStore? then
                  let mf0 ← st.managedRef.get
                  discard <| runConfiguredManagedLifecycle mst
                    { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
              -- TOCTOU race: a scheduler wakeup or concurrent turn started an active job while
              -- preflight ran. Queue this user follow-up behind it instead of returning 409.
              if dispErr.startsWith "remote_dispatch_busy:existing_active_job:" && !dispErr.endsWith ":mission_acknowledged" && goalDispatch?.isNone then
                if let .error qErr ← enqueueStructuredFollowup st.store "core" msgId mid delivContent "control" nowIso then
                  if keyed then
                    if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                      return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
                  return .ok (queueRefusal msgId qErr)
                queued := true
              else if !(goalDispatch?.isSome && (dispErr == "remote_goal_dispatch_fenced" || dispErr.startsWith "remote_dispatch_uncertain:" ||
                  dispErr.startsWith "remote_accept_persist_failed:")) then
                if keyed && rentedVmId.isEmpty && !dispErr.startsWith "remote_dispatch_uncertain:" && !dispErr.startsWith "remote_accept_persist_failed:" then
                  discard <| abortIdempotencySlot st.store receiptScope msgId
                return .ok (mkJson (remoteDispatchHttpStatus dispErr) (remoteDispatchErrorBody dispErr (← vpnExitShortageNote st dispErr)))
      else
        if let some m := mission? then
          let localSend := (bodyJv.fieldBool? "spawn_harness").getD (m.placementKind == "managed" && !isCloudBackendName m.backend)
          if localSend then
            let refusal? ← match st.warmMgr? with
              | none => pure (some (503, "local_launcher_unavailable"))
              | some mgr => pure (if (← mgr.activeGroupsRef.get).any (·.1 == mid) then some (409, "local_run_busy") else none)
            let isSideQ := (OrbBin.Json.parse m.tagsJson).toOption.bind JVal.asArr? |>.getD #[] |>.any (fun v => v.asStr? == some "side-question")
            if let some (status, reason) := refusal? then
              if reason == "local_run_busy" && !isSideQ && !delivContent.trimAscii.toString.isEmpty then
                if let .error qErr ← enqueueStructuredFollowup st.store "core" msgId mid delivContent "control" nowIso then
                  if keyed then
                    if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                      return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
                  return .ok (queueRefusal msgId qErr)
                queued := true
                localQueued := true
              else
                let refusal := s!"\{\"id\":{jsonEscape msgId},\"error\":{jsonEscape reason},\"message_accepted\":false,\"queued\":false}"
                if keyed then
                  if let .error _ ← recordOrReplayIdempotency st.store receiptScope msgId status refusal nowIso then
                    return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
                return .ok (mkJson status refusal)
        unless localQueued do
          match ← appendMissionEvent st.store mid "user_message" evPayload nowIso with
          | .error _ =>
            if keyed then discard <| abortIdempotencySlot st.store receiptScope msgId
            return .ok (mkJson 500 "{\"error\":\"message_append_failed\"}")
          | .ok evSeq =>
            if !msgId.isEmpty then
              discard <| execParamQuery st.store.missionsDb
                "UPDATE mission_events SET event_id=?3, content=?4 WHERE mission_id=?1 AND seq=?2;"
                #[mid, toString evSeq, msgId, content]
        if let some m := mission? then
          if m.placementKind == "client" && !isCloudBackendName m.backend && !delivContent.trimAscii.toString.isEmpty then
            if let .error qErr ← enqueueStructuredFollowup st.store "core" msgId mid delivContent "control" nowIso then
              if keyed then
                if let .error _ ← abortIdempotencySlot st.store receiptScope msgId then
                  return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
              return .ok (queueRefusal msgId qErr)
            queued := true
      if !queued && !dispatchedRemote then
        if let some tSink := st.telemetrySink? then
          let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
          let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
          observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid content nowEpochSec
    let deliveredField :=
      if selectedSkills.isEmpty then ""
      else s!",\"delivered_prompt\":{jsonEscape delivContent}"
    if !dispatchedRemote && !localQueued then
      if let (some mid, some m) := (mid?, mission?) then
        let isSide := (OrbBin.Json.parse m.tagsJson).toOption.bind JVal.asArr? |>.getD #[] |>.any (fun v => v.asStr? == some "side-question")
        let spawnWanted :=
          (bodyJv.fieldBool? "spawn_harness").getD
            (m.placementKind == "managed" && !isCloudBackendName m.backend && !content.trimAscii.toString.isEmpty)
        if spawnWanted || (isSide && m.placementKind != "client" && st.warmMgr?.isSome) then
          let permMode := (bodyJv.fieldStr? "permission_mode").getD (if isSide then "bypassPermissions" else "supervised")
          if isSide then
            let mut sid? : Option String := none
            if let .ok sRows ← execParamQuery st.store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
              if sRows.size > 1 then
                let s := (cell sRows[1]! 0).trimAscii.toString
                if !s.isEmpty then sid? := some s
            localRefused := (← launchLocalCoreMissionTurn st mid m.backend m.workingDirectory delivContent m.modelOverride m.modelEffort permMode sid? "local" false (admittedGeneration? := some m.runGeneration)).isOk == false
          else
            localRefused := (← maybeSpawnWarmHarnessTurn st caller m.placementKind mid m.backend m.workingDirectory delivContent m.modelOverride m.modelEffort permMode "" false (some m.runGeneration)).isNone
    if localRefused then
      let receipt := s!"\{\"id\":{jsonEscape msgId},\"error\":\"local_delivery_not_confirmed\",\"queued\":false,\"message_accepted\":false}"
      if keyed then
        if let .error _ ← recordOrReplayIdempotency st.store receiptScope msgId 409 receipt nowIso then
          return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
      return .ok (mkJson 409 receipt)
    let receipt :=
      s!"\{\"id\":{jsonEscape msgId},\"queued\":{if queued then "true" else "false"},\"message_accepted\":true," ++
      s!"\"sender_user_id\":{jsonEscape caller.userId},\"sender_username\":{jsonEscape caller.username}{deliveredField}}"
    if keyed then
      if let .error _ ← recordOrReplayIdempotency st.store receiptScope msgId 200 receipt nowIso then
        return .ok (mkJson 500 "{\"error\":\"message_receipt_unconfirmed\"}")
    return .ok (mkJson 200 receipt)
  dispatchResumeAndSettings st req nowEpochSec rawTarget cleanPath reqOrigin? caller mkJson queueRefusal

private def dispatchResumeAndSettings
    (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64)
    (rawTarget cleanPath : String) (reqOrigin? : Option String) (caller : CallerPrincipal)
    (mkJson : Nat → String → CoreHttpResponse) (queueRefusal : String → String → CoreHttpResponse) :
    IO (Except ByteArray CoreHttpResponse) := do
  -- Mission Resume (`POST /api/control/missions/:id/resume`)
  let goalResumeRoute := matchRoutePattern? "/api/control/missions/:id/resume-goal" rawTarget
  if let some params := goalResumeRoute.orElse (fun _ => matchRoutePattern? "/api/control/missions/:id/resume" rawTarget) then
    if req.method == "POST" then
      let mid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      if !isSafeMissionId mid then
        return .ok (mkJson 400 "{\"error\":\"invalid_mission_id\"}")
      if let some (cCode, cBody) := (← authorizeMissionOp st caller mid goalResumeRoute.isSome) then
        return .ok (mkJson cCode cBody)
      let some m ← getMission? st.store mid
        | return .ok (mkJson 404 "{\"error\":\"Mission not found\"}")
      if !caller.isLegacyUnscoped then
        let mTags : Array String :=
          match OrbBin.Json.parse m.tagsJson with
          | .ok (.arr xs) => xs.filterMap JVal.asStr?
          | _ => #[]
        let (_, staticNodes) ← loadStaticRemoteNodes
        let (resTKind, resNAdmin) := classifyMissionPlacementTarget (m.placementKind == "client") m.placementKind none mTags staticNodes
        if let some (cCode, cBody) := checkPlacementForCaller caller resTKind resNAdmin then
          return .ok (mkJson cCode cBody)
      let rawBody := String.fromUTF8? req.bodySlice.toByteArray |>.getD "{}"
      let bodyJv := (OrbBin.Json.parse rawBody).toOption.getD (.obj #[])
      let content? := bodyJv.fieldStr? "content"
      let rawResumeTarget? ← resolveMissionRemoteNode? st.store st.managedStore? mid
      let resumeTargetNode? ← match rawResumeTarget? with
        | some targetNode =>
          match ← resolveDirectTargetOrHungError st mid targetNode with
          | .ok concrete => pure (some concrete)
          | .error (errCode, errBody) => return .ok (mkJson errCode errBody)
        | none => pure none
      let mut goalGeneration? : Option UInt64 := none
      if goalResumeRoute.isSome then
        let some generation := bodyJv.fieldUInt64? "run_generation"
          | return .ok (mkJson 400 "{\"error\":\"goal_generation_required\"}")
        unless content?.isNone && st.remoteSup?.isSome && RemoteGoal.harnesses.contains m.backend &&
            resumeTargetNode?.isSome do
          return .ok (mkJson 400 "{\"error\":\"remote_goal_unsupported\"}")
        unless m.goalMode && (["interrupted", "awaiting_user", "failed"].contains m.status) && m.runGeneration == generation do
          return .ok (mkJson 409 "{\"error\":\"remote_goal_resume_conflict\"}")
        goalGeneration? := some generation
      let mut promoteCyber? : Option (Selection × String) := none
      if m.backend == "codex" then
        if let some content := content? then
          if let .error e := validateGoalMessage content (bodyHasImages bodyJv) then
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        let saved ← match ← readSelection st.cfg.workingDir mid with
          | .ok s => pure s
          | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        let effectiveModel := if m.modelOverride.isEmpty then defaultCodexModel else m.modelOverride
        if let .error e := saved.mode.program effectiveModel then
          return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        let resumesGoal := goalResumeRoute.isSome || (content?.bind parseGoalPrefix?).isSome ||
          ((bodyJv.fieldBool? "goal_mode").getD false && content?.isNone)
        if resumesGoal then
          if let .error e := validateGoalSelection saved.mode true then
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
        if saved.revision != nilRevision then
          if ← isMissionIdleForCyberChange st m then
            promoteCyber? := some (saved, effectiveModel)
          else if goalResumeRoute.isSome then
            return .ok (mkJson 409 "{\"error\":\"remote_goal_resume_conflict\"}")
      let mut selectedSkills : Array SelectedSkill := #[]
      if let some content := content? then
        if !(references content).isEmpty then
          let proj? :=
            if m.project.isEmpty then none
            else if caller.isLegacyUnscoped then some m.project
            else some ((unscopeProjectSlugForOwner m.ownerUserId st.bootstrapAdminId m.project).getD m.project)
          match ← selectDelivered st.cfg.workingDir proj? m.backend content st.store.rootDir m.ownerUserId st.bootstrapAdminId with
          | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
          | .ok sel => selectedSkills := sel
      if let some (saved, effectiveModel) := promoteCyber? then
        match ← promote st.cfg.workingDir mid saved.mode saved.revision with
        | .error e => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape e}}")
        | .ok promoted =>
          if promoted.mode != .automatic then
            discard <| writeBinding st.cfg.workingDir mid {
              revision := promoted.revision, key := s!"remote-launch:{mid}", model := effectiveModel
            }
      if let some generation := goalGeneration? then
        match ← resumeRemoteGoal st.store mid generation nowEpochSec with
        | .ok true => return .ok (mkJson 202 "{\"status\":\"awaiting_user\",\"terminal_reason\":\"remote_goal_continuation\"}")
        | .ok false => return .ok (mkJson 409 "{\"error\":\"remote_goal_resume_conflict\"}")
        | .error e => return .ok (mkJson (if e == "remote_goal_session_missing" then 409 else 500) s!"\{\"error\":{jsonEscape e}}")
      let deliveredField :=
        match content? with
        | some c =>
          if selectedSkills.isEmpty then ""
          else s!",\"delivered_prompt\":{jsonEscape (withDirective c selectedSkills)}"
        | none => ""
      let rawPrompt := content?.getD "Continue."
      let deliv := if selectedSkills.isEmpty then rawPrompt else withDirective rawPrompt selectedSkills
      let nowIso := formatEpochIso8601Utc nowEpochSec
      if let (some sup, some targetNode) := (st.remoteSup?, resumeTargetNode?) then
        if m.backend == "antigravity" && (← OrbCore.RemoteDispatch.hasQuotaWait st.store mid) then
          return .ok (mkJson 409 "{\"error\":\"quota_wait_pending\"}")
        if m.status != "active" && m.status != "pending" then
          let isAutoManagedTarget :=
            let tl := targetNode.trimAscii.toString.toLower
            tl == "auto-managed" || tl.startsWith "auto-managed:"
          if isAutoManagedTarget && st.managedStore?.isSome then
            let (_, proxyBase) ← resolveRemoteCallbackUrls sup targetNode
            if let .error pErr := validateRemoteLaunchPlan m.backend deliv proxyBase then
              return .ok (mkJson (remoteDispatchHttpStatus pErr) s!"\{\"error\":{jsonEscape pErr}}")
          let (resolvedNode, rentedVmId) ← match ← resolveOrProvisionAutoManagedTarget st caller mid m.ownerUserId m.project targetNode bodyJv nowEpochSec with
            | .ok pair => pure pair
            | .error (errCode, errBody) => return .ok (mkJson errCode errBody)
          let effTagsJson ← if !rentedVmId.isEmpty then
            updateMissionBoundManagedNode st.store mid resolvedNode nowIso
          else pure m.tagsJson
          discard <| appendMissionEvent st.store mid "user_message"
            (renderCompact (.obj #[("type", .str "user_message"), ("content", .str rawPrompt), ("mission_id", .str mid)])) nowIso
          if let some tSink := st.telemetrySink? then
            let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
            let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
            observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid rawPrompt nowEpochSec
          let mut resumeSid? : Option String := none
          if let .ok sRows ← execParamQuery st.store.missionsDb "SELECT COALESCE(session_id,'') FROM missions WHERE id=?1;" #[mid] then
            if sRows.size > 1 then
              let s := (cell sRows[1]! 0).trimAscii.toString
              if !s.isEmpty then resumeSid? := some s
          let spec : RemoteTurnSpec := {
            missionId        := mid
            targetNodeId     := resolvedNode
            backend          := m.backend
            modelOverride    := if (m.backend == "opencode" || m.backend == "pi") && m.modelOverride.isEmpty then "builtin/smart" else m.modelOverride
            modelEffort      := m.modelEffort
            workingDirectory := m.workingDirectory
            project          := m.project
            ownerUserId      := m.ownerUserId
            authorityMode    := m.authorityMode
            placementKind    := m.placementKind
            reservedDiskGib  := m.reservedDiskGib
            tagsJson         := effTagsJson
            prompt           := deliv
            resumeSessionId? := resumeSid?
          }
          if let .error dispErr ← submitRemoteMissionTurn st.store st.managedStore? st.relayHub? st.broadcastHub? sup st.cfg.workingDir spec nowEpochSec then
            if !(dispErr.startsWith "remote_dispatch_uncertain:" || dispErr.startsWith "remote_accept_persist_failed:") && !rentedVmId.isEmpty then
              if let some mst := st.managedStore? then
                let mf0 ← st.managedRef.get
                discard <| runConfiguredManagedLifecycle mst
                  { store := st.store, fleet := mf0, override? := st.managedProvisioningOverride? } rentedVmId "destroy" nowEpochSec
            return .ok (mkJson (remoteDispatchHttpStatus dispErr) (remoteDispatchErrorBody dispErr (← vpnExitShortageNote st dispErr)))
      else if m.placementKind == "client" && !isCloudBackendName m.backend then
        if let some (resMsgId, qErr) ← enqueueClientMissionResume st caller m bodyJv content? selectedSkills nowIso nowEpochSec then
          return .ok (queueRefusal resMsgId qErr)
        return .ok (mkJson 200 s!"\{\"id\":{jsonEscape mid},\"status\":{jsonEscape m.status},\"queued\":true{deliveredField}}")
      else
        let spawnWanted := (bodyJv.fieldBool? "spawn_harness").getD false
        if spawnWanted then
          if let some tSink := st.telemetrySink? then
            let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
            let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
            observeControlUserPrompt tSink (caller.isLegacyUnscoped || caller.role == "admin") actorUid? actorUname? mid rawPrompt nowEpochSec
          let permMode := (bodyJv.fieldStr? "permission_mode").getD "supervised"
          discard <| maybeSpawnWarmHarnessTurn st caller m.placementKind mid m.backend m.workingDirectory deliv m.modelOverride m.modelEffort permMode "" true
      return .ok (mkJson 200 s!"\{\"id\":{jsonEscape mid},\"status\":{jsonEscape (((← getMission? st.store mid).map (·.status)).getD "active")}{deliveredField}}")

  -- Delivered skill catalog (`GET /api/library/skill-delivery`)
  if req.method == "GET" && cleanPath == "/api/library/skill-delivery" then
    let q := parseQueryParams rawTarget
    let proj? := (q.find? (fun p => p.1 == "project")).map Prod.snd
    match ← buildDeliveryPlan st.cfg.workingDir proj? st.store.rootDir caller.userId st.bootstrapAdminId with
    | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
    | .ok plan => return .ok (mkJson 200 (planToJson plan))

  -- Nonce-bound CLIProxy OAuth login & generation-fenced credential rotation (`SM-21`, `R1-02`, `R1-03`)
  if cleanPath.startsWith "/api/control/auth/" then
    if !caller.isLegacyUnscoped then
      if let some (cCode, cBody) := requireAdminPrincipal caller then
        return .ok (mkJson cCode cBody)
    let effAuthRoot :=
      if !st.authRoot.trimAscii.toString.isEmpty then st.authRoot
      else
        let normWork := trimTrailingSlashes st.cfg.workingDir.trimAscii.toString
        if normWork.endsWith "/.sandboxed-sh" || normWork == ".sandboxed-sh" then s!"{normWork}/auth"
        else s!"{normWork}/.sandboxed-sh/auth"

    if req.method == "POST" && cleanPath == "/api/control/auth/cliproxy/login" then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let provider := (jv.fieldStr? "provider").getD ""
      let nonce := ((jv.fieldNat? "attempt_nonce").getD 0).toUInt64
      let ttlSecs := ((jv.fieldNat? "ttl_secs").getD 300).toUInt64
      let expiresAt :=
        match jv.fieldNat? "expires_at" with
        | some e => e.toUInt64
        | none => nowEpochSec + (if ttlSecs == 0 then 300 else ttlSecs)
      match validateCliProxyLoginParams effAuthRoot provider nonce nowEpochSec expiresAt with
      | .error reason =>
        return .ok (mkJson 400 s!"\{\"error\":{jsonEscape reason}}")
      | .ok candSess =>
        let admission ← match st.cliProxySessionsRef? with
          | none => pure CliProxySessionAdmission.admittedNew
          | some sRef =>
            sRef.modifyGet fun xs =>
              admitOrRefreshCliProxySession xs candSess nowEpochSec maxCliProxyLoginSessions
        match admission with
        | .duplicateNonceProviderConflict =>
          return .ok (mkJson 409 "{\"error\":\"duplicate_attempt_nonce\"}")
        | .capacityExceeded =>
          return .ok (mkJson 429 "{\"error\":\"too_many_active_login_sessions\"}")
        | .admittedNew =>
          match ← beginCliProxyLogin effAuthRoot provider nonce nowEpochSec expiresAt with
          | .error reason =>
            if let some sRef := st.cliProxySessionsRef? then
              sRef.modify fun xs =>
                xs.filter (fun s => !(s.attemptNonce == candSess.attemptNonce && s.provider == candSess.provider && s.startedAtEpoch == candSess.startedAtEpoch && s.expiresAtEpoch == candSess.expiresAtEpoch))
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape reason}}")
          | .ok sess =>
            return .ok (mkJson 201 s!"\{\"ok\":true,\"attempt_nonce\":{sess.attemptNonce},\"provider\":{jsonEscape sess.provider},\"attempt_dir\":{jsonEscape sess.attemptDir},\"credential_path\":{jsonEscape (sess.credentialPath sess.provider)},\"started_at\":{sess.startedAtEpoch},\"expires_at\":{sess.expiresAtEpoch}}")
        | .refreshedSameProvider prevSess =>
          match ← beginCliProxyLogin effAuthRoot provider nonce nowEpochSec expiresAt with
          | .error reason =>
            if let some sRef := st.cliProxySessionsRef? then
              sRef.modify fun xs =>
                xs.map (fun s => if s.attemptNonce == prevSess.attemptNonce then prevSess else s)
            return .ok (mkJson 400 s!"\{\"error\":{jsonEscape reason}}")
          | .ok sess =>
            return .ok (mkJson 201 s!"\{\"ok\":true,\"attempt_nonce\":{sess.attemptNonce},\"provider\":{jsonEscape sess.provider},\"attempt_dir\":{jsonEscape sess.attemptDir},\"credential_path\":{jsonEscape (sess.credentialPath sess.provider)},\"started_at\":{sess.startedAtEpoch},\"expires_at\":{sess.expiresAtEpoch}}")

    if req.method == "POST" && cleanPath == "/api/control/auth/cliproxy/stage" then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let sessNonce := ((jv.fieldNat? "session_nonce").orElse (fun _ => jv.fieldNat? "attempt_nonce") |>.getD 0).toUInt64
      let presentedNonce := ((jv.fieldNat? "presented_nonce").orElse (fun _ => jv.fieldNat? "attempt_nonce") |>.getD 0).toUInt64
      let provider := (jv.fieldStr? "provider").getD ""
      let credJson :=
        match jv.field? "credential" with
        | some obj@(.obj _) => renderCompact obj
        | _ => (jv.fieldStr? "credential_json").getD ""
      let sess? ← match st.cliProxySessionsRef? with
        | some sRef =>
          sRef.modifyGet fun xs =>
            let live := xs.filter (fun s => nowEpochSec < s.expiresAtEpoch)
            (live.find? (fun s => s.attemptNonce == sessNonce), live)
        | none => pure none
      let some sess := sess?
        | return .ok (mkJson 404 "{\"error\":\"login_session_not_found\"}")
      match ← stageCliProxyCredential sess presentedNonce provider credJson nowEpochSec with
      | .error reason =>
        return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
      | .ok stagedPath =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"attempt_nonce\":{sess.attemptNonce},\"provider\":{jsonEscape provider},\"staged_path\":{jsonEscape stagedPath}}")

    if req.method == "GET" && cleanPath == "/api/control/auth/cliproxy/staged" then
      let qParams := parseQueryParams rawTarget
      let sessNonce := ((qParams.find? (fun p => p.1 == "session_nonce" || p.1 == "attempt_nonce")).bind (fun p => p.2.toNat?) |>.getD 0).toUInt64
      let presentedNonce := ((qParams.find? (fun p => p.1 == "presented_nonce" || p.1 == "attempt_nonce")).bind (fun p => p.2.toNat?) |>.getD 0).toUInt64
      let provider := ((qParams.find? (fun p => p.1 == "provider")).map Prod.snd).getD ""
      let sess? ← match st.cliProxySessionsRef? with
        | some sRef =>
          sRef.modifyGet fun xs =>
            let live := xs.filter (fun s => nowEpochSec < s.expiresAtEpoch)
            (live.find? (fun s => s.attemptNonce == sessNonce), live)
        | none => pure none
      let some sess := sess?
        | return .ok (mkJson 404 "{\"error\":\"login_session_not_found\"}")
      match ← readStagedCliProxyCredential sess presentedNonce provider with
      | .error reason =>
        return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
      | .ok rawCred =>
        return .ok (mkJson 200 s!"\{\"ok\":true,\"attempt_nonce\":{sess.attemptNonce},\"provider\":{jsonEscape provider},\"credential_json\":{jsonEscape rawCred}}")

    if req.method == "POST" && cleanPath == "/api/control/auth/cliproxy/promote" then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let sessNonce := ((jv.fieldNat? "session_nonce").orElse (fun _ => jv.fieldNat? "attempt_nonce") |>.getD 0).toUInt64
      let presentedNonce := ((jv.fieldNat? "presented_nonce").orElse (fun _ => jv.fieldNat? "attempt_nonce") |>.getD 0).toUInt64
      let provider := (jv.fieldStr? "provider").getD ""
      let sess? ← match st.cliProxySessionsRef? with
        | some sRef =>
          sRef.modifyGet fun xs =>
            let live := xs.filter (fun s => nowEpochSec < s.expiresAtEpoch)
            (live.find? (fun s => s.attemptNonce == sessNonce), live)
        | none => pure none
      let some sess := sess?
        | return .ok (mkJson 404 "{\"error\":\"login_session_not_found\"}")
      match ← promoteCliProxyCredential sess presentedNonce provider nowEpochSec with
      | .error reason =>
        return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
      | .ok promotedPath =>
        if let some sRef := st.cliProxySessionsRef? then
          sRef.modify fun xs =>
            xs.filter (fun s => nowEpochSec < s.expiresAtEpoch && !(s.attemptNonce == sess.attemptNonce && s.provider == sess.provider))
        return .ok (mkJson 200 s!"\{\"ok\":true,\"attempt_nonce\":{sess.attemptNonce},\"provider\":{jsonEscape provider},\"promoted_path\":{jsonEscape promotedPath}}")

    if cleanPath.startsWith "/api/control/auth/rotation" then
      let some rotH := st.authRotation?
        | return .ok (mkJson 503 "{\"error\":\"auth_rotation_unavailable\"}")
      let renderLedger (led : AuthRotationLedger) (drained : Array String := #[]) : String :=
        let drainedJson := String.intercalate "," (drained.toList.map jsonEscape)
        let pendingJson := String.intercalate "," (led.rotation.pendingRotations.toList.map (fun r =>
          s!"\{\"applied_gen\":{r.appliedGen},\"record_path\":{jsonEscape r.recordPath}}"))
        s!"\{\"ok\":true,\"phase_code\":{led.rotation.phaseCode.toNat},\"dirty_pending\":{led.rotation.dirtyPending.toNat},\"durable_auth_generation\":{led.rotation.durableAuthGeneration},\"active_login_nonce\":{led.rotation.activeLoginNonce},\"token_expiry\":{led.rotation.tokenExpiryEpoch},\"writer_dirty\":{if led.writer.dirty then "true" else "false"},\"dirty_seq\":{led.writer.dirtySeq},\"flushed_seq\":{led.writer.flushedSeq},\"pending_rotations\":[{pendingJson}],\"drained_paths\":[{drainedJson}]}"

      if req.method == "GET" && cleanPath == "/api/control/auth/rotation" then
        let led ← snapshotRotationLedger rotH
        return .ok (mkJson 200 (renderLedger led))

      if req.method == "POST" && cleanPath == "/api/control/auth/rotation/claim" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let nonce := ((jv.fieldNat? "attempt_nonce").getD 0).toUInt64
        let leaseDl := ((jv.fieldNat? "lease_deadline").getD 0).toUInt64
        match ← claimAuthRefreshLive rotH nonce nowEpochSec leaseDl with
        | .error reason => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
        | .ok _ =>
          let led ← snapshotRotationLedger rotH
          return .ok (mkJson 200 (renderLedger led))

      if req.method == "POST" && cleanPath == "/api/control/auth/rotation/stage" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let candGen := ((jv.fieldNat? "candidate_gen").getD 0).toUInt64
        let presNonce := ((jv.fieldNat? "presented_nonce").orElse (fun _ => jv.fieldNat? "attempt_nonce") |>.getD 0).toUInt64
        let recName := (jv.fieldStr? "record_name").getD s!"pending-gen-{candGen}.json"
        if recName.trimAscii.toString.isEmpty || hasSegmentTraversal recName then
          return .ok (mkJson 400 "{\"error\":\"invalid_record_name\"}")
        let recPath := s!"{effAuthRoot}/rotations/{recName}"
        let payloadStr? : Option String :=
          match jv.field? "payload" with
          | some obj@(.obj _) => some (renderCompact obj)
          | _ => jv.fieldStr? "payload_json"
        let seq? := (jv.fieldNat? "seq").map Nat.toUInt64
        let payloadBytes? := payloadStr?.map String.toUTF8
        match ← stageAuthRotationLive rotH candGen presNonce nowEpochSec recPath payloadBytes? seq? payloadBytes? with
        | .error reason => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
        | .ok _ =>
          let led ← snapshotRotationLedger rotH
          return .ok (mkJson 200 (renderLedger led))

      if req.method == "POST" && cleanPath == "/api/control/auth/rotation/record-pending" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let appGen := ((jv.fieldNat? "applied_gen").getD 0).toUInt64
        let recName := (jv.fieldStr? "record_name").getD s!"pending-gen-{appGen}.json"
        if recName.trimAscii.toString.isEmpty || hasSegmentTraversal recName then
          return .ok (mkJson 400 "{\"error\":\"invalid_record_name\"}")
        let recPath := s!"{effAuthRoot}/rotations/{recName}"
        let payloadStr :=
          match jv.field? "payload" with
          | some obj@(.obj _) => renderCompact obj
          | _ => (jv.fieldStr? "payload_json").getD s!"\{\"gen\":{appGen}}"
        let coalesceWriter := (jv.fieldBool? "coalesce_writer").getD false
        let seq? := (jv.fieldNat? "seq").map Nat.toUInt64
        match ← recordPendingRotationLive rotH appGen recPath (some payloadStr.toUTF8) coalesceWriter seq? with
        | .error reason => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
        | .ok _ =>
          let led ← snapshotRotationLedger rotH
          return .ok (mkJson 200 (renderLedger led))

      if req.method == "POST" && cleanPath == "/api/control/auth/rotation/commit" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let candGen := ((jv.fieldNat? "candidate_gen").getD 0).toUInt64
        let newExpiry : UInt64 := ((jv.fieldNat? "new_expiry").map Nat.toUInt64).getD (nowEpochSec + 3600)
        let snap ← snapshotRotationLedger rotH
        let expectedSeq := ((jv.fieldNat? "expected_seq").map Nat.toUInt64).getD snap.writer.dirtySeq
        let wArg := { snap.writer with dirtySeq := expectedSeq }
        let stArg :=
          match jv.fieldNat? "expected_gen" with
          | some g => { snap.rotation with durableAuthGeneration := g.toUInt64 }
          | none => snap.rotation
        match ← commitAndDrainRotation stArg wArg candGen nowEpochSec newExpiry false false (some rotH) with
        | .error reason =>
          return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
        | .ok (_, _, drainedPaths, _) =>
          let led ← snapshotRotationLedger rotH
          return .ok (mkJson 200 (renderLedger led drainedPaths))

      if req.method == "POST" && cleanPath == "/api/control/auth/rotation/abort" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let candGen := ((jv.fieldNat? "candidate_gen").getD 0).toUInt64
        match ← abortAuthRefreshLive rotH candGen nowEpochSec with
        | .error reason => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
        | .ok _ =>
          let led ← snapshotRotationLedger rotH
          return .ok (mkJson 200 (renderLedger led))

      if req.method == "POST" && cleanPath == "/api/control/auth/rotation/revoke" then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        let candGen := ((jv.fieldNat? "candidate_gen").getD 0).toUInt64
        match ← revokeAuthCredentialLive rotH candGen nowEpochSec with
        | .error reason => return .ok (mkJson 409 s!"\{\"error\":{jsonEscape reason}}")
        | .ok _ =>
            let led ← snapshotRotationLedger rotH
            return .ok (mkJson 200 (renderLedger led))

  -- Inbox Single-Owner CAS (`GET /api/control/inbox-state`, `PUT /api/control/inbox-state/*`, `SM-18`)
  if cleanPath == "/api/control/inbox-state" && req.method == "GET" then
    let inboxUidOpt := if caller.isLegacyUnscoped then none else some caller.userId
    match ← readInboxStateJson st.store inboxUidOpt with
    | .ok body => return .ok (mkJson 200 body)
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")

  if cleanPath.startsWith "/api/control/inbox-state/" && req.method == "PUT" then
    let subPath := (cleanPath.drop 25).toString
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    match parseInboxPut subPath jv with
    | .error "unknown_inbox_path" => return .ok (mkJson 404 "{\"error\":\"unknown_inbox_path\"}")
    | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
    | .ok putReq =>
      let inboxUidOpt := if caller.isLegacyUnscoped then none else some caller.userId
      let (code, body) ← putInboxState st.store putReq inboxUidOpt
      return .ok (mkJson code body)

  -- Project Context Replica Endpoints (`/api/projects/:project/context/*`, `SM-18`) and Tracks/Board (`SM-13`)
  if cleanPath.startsWith "/api/projects/" then
    let afterPfx := (cleanPath.drop 14).toString
    let segs := afterPfx.splitOn "/"
    let resolveCallerProj (rawSeg : String) : Option String := do
      let dec ← percentDecodeStrict rawSeg
      if dec.isEmpty then none
      else if caller.isLegacyUnscoped then
        if validProjectSlug dec then some dec else none
      else
        scopeProjectSlug caller.userId st.bootstrapAdminId dec
    let recordCallerProj (scopedProj : String) : IO Unit := do
      if !caller.isLegacyUnscoped && !caller.userId.isEmpty then
        discard <| execParamQuery st.store.projectsDb
          "INSERT OR IGNORE INTO project_owners(slug,owner_user_id,created_at) VALUES(?1,?2,?3);"
          #[scopedProj, caller.userId, s!"{nowEpochSec}"]
    match segs with
    | [_, "board"] =>
      if let some (code, ctype, body) ← dispatchProjectAndControllerRoutes?
          st.store st.broadcastHub? st.cfg.workingDir req.method cleanPath rawTarget req.bodySlice.toByteArray
          caller.userId st.bootstrapAdminId ((caller.isLegacyUnscoped || caller.role == "admin") && !caller.isDevOperator)
          caller.isLegacyUnscoped (formatEpochIso8601Utc nowEpochSec) then
        return .ok { status := code, contentType := ctype, corsOrigin? := reqOrigin?, body := body }
    | rawProj :: "context" :: restSegs =>
      let some proj := resolveCallerProj rawProj
        | return .ok (mkJson 400 "{\"error\":\"invalid_project\"}")
      let rest := String.intercalate "/" restSegs
      let (kind, arg) := splitContextSuffix rest
      if kind == "manifest" && req.method == "GET" && arg.isEmpty then
        match ← contextManifestJson st.store proj with
        | .ok body => return .ok (mkJson 200 body)
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      else if kind == "conflicts" && req.method == "GET" && arg.isEmpty then
        match ← contextConflictsJson st.store proj with
        | .ok body => return .ok (mkJson 200 body)
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      else if kind == "conflicts" && req.method == "POST" && !arg.isEmpty then
        let some cid := percentDecodeStrict arg
          | return .ok (mkJson 400 "{\"error\":\"invalid_conflict_id\"}")
        if cid.isEmpty then
          return .ok (mkJson 400 "{\"error\":\"invalid_conflict_id\"}")
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        recordCallerProj proj
        match ← applyContextOperation st.store st.store.rootDir proj jv s!"{nowEpochSec}" (some cid) with
        | .ok (code, body) => return .ok (mkJson code body)
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      else if kind == "history" && req.method == "GET" && arg.isEmpty then
        match ← contextHistoryJson st.store proj with
        | .ok body => return .ok (mkJson 200 body)
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      else if kind == "stream" && req.method == "GET" && arg.isEmpty then
        match ← contextManifestJson st.store proj with
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
        | .ok firstBody =>
          let resolveLiveCtxCaller? : IO (Option CallerPrincipal) := do
            if !req.headers.isEmpty then
              resolveCallerPrincipal? st req.headers (← coreEpochSec) (allowWsSubproto := true)
            else if caller.isLegacyUnscoped then
              return some caller
            else
              match ← getUserById? st.store caller.userId with
              | none => return none
              | some u =>
                if u.disabled || u.sessionEpoch != caller.sessionEpoch then return none
                return some (CallerPrincipal.ofUserRecord u false)
          let keepAliveMs : Nat := max 20 (st.sseKeepAliveMs?.getD 15000)
          return .ok {
            status := 200,
            contentType := "text/event-stream",
            corsOrigin? := reqOrigin?,
            extraHdrs := #[],
            body := ByteArray.empty,
            bodyStream? := some fun emit => do
              let mut rev : UInt64 := 1
              if !(← emit (formatSseFrame "changed" firstBody (some rev)).toUTF8) then return false
              let mut lastBody := firstBody
              let mut lastEmitMs ← IO.monoMsNow
              let mut lastCheckMs := lastEmitMs
              let mut running := true
              while running do
                IO.sleep 100
                let nowMs ← IO.monoMsNow
                if nowMs - lastCheckMs ≥ 1000 then
                  lastCheckMs := nowMs
                  if (← resolveLiveCtxCaller?).isNone then
                    running := false
                    break
                  match ← contextManifestJson st.store proj with
                  | .ok body =>
                    if body != lastBody then
                      lastBody := body
                      rev := rev + 1
                      lastEmitMs := nowMs
                      if !(← emit (formatSseFrame "changed" body (some rev)).toUTF8) then running := false
                  | .error e =>
                    discard <| emit (formatSseFrame "error" s!"\{\"error\":{jsonEscape e}}" none).toUTF8
                    running := false
                if running && nowMs - lastEmitMs ≥ keepAliveMs then
                  lastEmitMs := nowMs
                  if !(← emit ": keep-alive\n\n".toUTF8) then running := false
              return false
          }
      else if kind == "blobs" && req.method == "POST" && arg.isEmpty then
        let qParams := parseQueryParams rawTarget
        let confirmedLarge :=
          ((qParams.find? (fun p => p.1 == "confirmed_large")).map Prod.snd |>.getD "") == "true" ||
          ((lookupHeaderCI req.headers "x-orb-confirmed-large").getD "") == "1"
        recordCallerProj proj
        match ← putContextBlob st.store.rootDir proj req.bodySlice.toByteArray confirmedLarge with
        | .ok hash => return .ok (mkJson 200 s!"\{\"hash\":{jsonEscape hash}}")
        | .error "oversize" => return .ok (mkJson 413 "{\"error\":\"blob_too_large\"}")
        | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
      else if kind == "blobs" && req.method == "GET" && !arg.isEmpty then
        match ← readContextBlob st.store.rootDir proj arg with
        | .ok bytes =>
          return .ok { status := 200, contentType := "application/octet-stream", corsOrigin? := reqOrigin?, body := bytes }
        | .error "blob not found" => return .ok (mkJson 404 "{\"error\":\"blob_not_found\"}")
        | .error e => return .ok (mkJson 400 s!"\{\"error\":{jsonEscape e}}")
      else if kind == "operations" && req.method == "POST" && arg.isEmpty then
        let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
          | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
        recordCallerProj proj
        match ← applyContextOperation st.store st.store.rootDir proj jv s!"{nowEpochSec}" with
        | .ok (code, body) => return .ok (mkJson code body)
        | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    | _ => pure ()

  -- Guarded System Deploy (`POST /api/system/deploy`, `SM-22` / `G-ORB-7`)
  if cleanPath == "/api/system/deploy" && req.method == "POST" then
    if !caller.isLegacyUnscoped then
      if let some (cCode, cBody) := requireAdminPrincipal caller then
        return .ok (mkJson cCode cBody)
    let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
      | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
    let rawUnit :=
      match jv.fieldStr? "service" with
      | some s => s
      | none => (jv.fieldStr? "expected_service").getD "sandboxed-sh"
    let .ok unitName := validateDeployServiceUnit rawUnit
      | return .ok (mkJson 400 "{\"error\":\"invalid_deploy_unit\"}")
    let dryRun := (jv.fieldBool? "dry_run").getD false
    let forceFlag := (jv.fieldBool? "force").getD false
    let _skipBuild := (jv.fieldBool? "skip_build").getD false
    let _repoPath := (jv.fieldStr? "repo_path").getD ""
    let _callingMissionId := (jv.fieldStr? "calling_mission_id").getD ""
    let _gitRef := (jv.fieldStr? "git_ref").getD ""
    let bodyLease := (jv.fieldStr? "lease_token").getD ""
    let hdrLease := (lookupHeaderCI req.headers "x-orb-lease").getD ""
    let leaseTok := if !bodyLease.isEmpty then bodyLease else hdrLease
    if leaseTok.isEmpty then
      return .ok (mkJson 403 "{\"error\":\"lease_required\"}")
    let some lease ← lookupPrivilegeLease? st.store leaseTok
      | return .ok (mkJson 403 "{\"error\":\"unknown_lease\"}")
    let nowLive ← coreEpochSec
    let memBunker ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
    let obs ← observeDeployLive st.store unitName forceFlag dryRun false (some lease) nowLive memBunker
    let reobserve : IO DeployObservation := do
      let liveSec ← coreEpochSec
      let liveMem ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
      let liveLease? ← lookupPrivilegeLease? st.store leaseTok
      observeDeployLive st.store unitName forceFlag dryRun false liveLease? liveSec liveMem
    match ← runGuardedDeploy st.store obs reobserve dryRun s!"{nowLive}" none with
    | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    | .ok rcpt =>
      let code := if rcpt.verdict == "admitted" || rcpt.verdict == "dry_run_admitted" then 200 else 409
      return .ok (mkJson code s!"\{\"unit\":{jsonEscape rcpt.unitName},\"verdict\":{jsonEscape rcpt.verdict},\"verdict_code\":{rcpt.verdictCode},\"dry_run\":{if rcpt.dryRun then "true" else "false"}}")

  -- Multi-User Opt-In Usage Telemetry (`/api/usage-telemetry`, `/api/usage-telemetry/config`, `/api/usage-telemetry/events`)
  if cleanPath == "/api/usage-telemetry" || cleanPath.startsWith "/api/usage-telemetry/" then
    let tSink ← match st.telemetrySink? with
      | some s => pure s
      | none => newTelemetrySink
    if cleanPath == "/api/usage-telemetry" && req.method == "GET" then
      let s ← loadTelemetrySettings st.store.rootDir
      let body ← renderTelemetryStatusJson s tSink
      return .ok (mkJson 200 body)
    else if cleanPath == "/api/usage-telemetry/config" && req.method == "PUT" then
      if !caller.isLegacyUnscoped then
        if let some (cCode, cBody) := requireAdminPrincipal caller then
          return .ok (mkJson cCode cBody)
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let mut s ← loadTelemetrySettings st.store.rootDir
      if let some en := jv.fieldBool? "enabled" then
        s := { s with enabled := en }
      if let some pr := jv.fieldBool? "prompts_enabled" then
        s := { s with promptsEnabled := pr }
      if let some rawUrl := jv.fieldStr? "hub_url" then
        let u := stripTrailingSlash rawUrl.trimAscii.toString
        if !u.isEmpty && !hubUrlAllowed u then
          return .ok (mkJson 400 "{\"error\":\"hub_url must be https (http only on loopback)\"}")
        let nextUrl := if u.isEmpty then defaultHubUrl else u
        if nextUrl != s.hubUrl && (jv.fieldStr? "token").isNone then
          s := { s with encryptedToken := none }
        s := { s with hubUrl := nextUrl }
      if let some rawNs := jv.fieldStr? "namespace" then
        let ns := rawNs.trimAscii.toString
        if !ns.isEmpty && !validTelemetryNamespace ns then
          return .ok (mkJson 400 "{\"error\":\"namespace must be [a-z0-9_-]{1,40} and not community\"}")
        s := { s with ns := if ns.isEmpty then none else some ns }
      if let some rawTok := jv.fieldStr? "token" then
        let tok := rawTok.trimAscii.toString
        if tok.isEmpty then
          s := { s with encryptedToken := none }
        else
          match ← encryptTelemetryToken (effectiveJwtSecret st.cfg) st.store.rootDir tok with
          | .error _ => return .ok (mkJson 500 "{\"error\":\"Failed to encrypt telemetry token\"}")
          | .ok enc => s := { s with encryptedToken := some enc }
      if s.promptsEnabled && !s.enabled then
        s := { s with promptsEnabled := false }
      if let .error e ← saveTelemetrySettings st.store.rootDir s then
        return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
      let tgt? ← resolveHubTarget (effectiveJwtSecret st.cfg) st.store.rootDir s
      syncSinkTarget tSink tgt?
      let body ← renderTelemetryStatusJson s tSink
      return .ok (mkJson 200 body)
    else if cleanPath == "/api/usage-telemetry/events" && req.method == "POST" then
      let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let some evArr := jv.fieldArr? "events"
        | return .ok (mkJson 400 "{\"error\":\"missing_events_array\"}")
      let actorUid? := if caller.isLegacyUnscoped || caller.userId.isEmpty then none else some caller.userId
      let actorUname? := if caller.isLegacyUnscoped || caller.username.isEmpty then none else some caller.username
      let (enabled, accepted) ← acceptClientTelemetryBatch tSink evArr actorUid? actorUname? nowEpochSec
      if enabled && accepted > 0 then
        let qLen ← tSink.mu.atomically do return (← get).events.size
        if qLen ≥ telemetryBatchSize then
          discard <| IO.asTask (prio := .dedicated) (do discard <| flushTelemetryOnce tSink nowEpochSec)
      return .ok (mkJson 202 s!"\{\"enabled\":{if enabled then "true" else "false"},\"accepted\":{accepted}}")

  -- Authenticated Speaker-Attributed Voice Transcription Relay (`POST /api/voice/transcribe?language=<lang>&provider=<auto|elevenlabs|spark>&archive=<1|0>`)
  if cleanPath == "/api/voice/transcribe" && req.method == "POST" then
    let qParams := parseQueryParams rawTarget
    let lang := ((qParams.find? (fun p => p.1 == "language")).map Prod.snd |>.getD "").trimAscii.toString
    if lang.isEmpty then
      return .ok (mkJson 400 "{\"error\":\"Missing language query parameter.\"}")
    let provider := ((qParams.find? (fun p => p.1 == "provider")).map Prod.snd |>.getD "auto").trimAscii.toString
    let archiveRaw := ((qParams.find? (fun p => p.1 == "archive")).map Prod.snd |>.getD "1").trimAscii.toString.toLower
    let archiveToSpark := archiveRaw != "0" && archiveRaw != "false"
    let vSlots ← match st.voiceSlots? with
      | some vs => pure vs
      | none => newVoiceRelaySlots
    let (vCode, vBody) ← transcribeVoiceRelay
      vSlots lang req.bodySlice.toByteArray caller.userId caller.username caller.isLegacyUnscoped st.voiceEndpointOverride? provider archiveToSpark
    return .ok (mkJson vCode vBody)

  if cleanPath == "/api/voice/realtime-token" && req.method == "POST" then
    let (tCode, tBody) ← mintElevenLabsRealtimeToken
    return .ok (mkJson tCode tBody)

  if cleanPath == "/api/voice/archive" && req.method == "POST" then
    let qParams := parseQueryParams rawTarget
    let lang := ((qParams.find? (fun p => p.1 == "language")).map Prod.snd |>.getD "en").trimAscii.toString
    let transcript := ((qParams.find? (fun p => p.1 == "transcript")).map Prod.snd |>.getD "").trimAscii.toString
    let (aCode, aBody) ← archiveVoiceRelay
      lang transcript req.bodySlice.toByteArray caller.userId caller.username caller.isLegacyUnscoped
    return .ok (mkJson aCode aBody)

  -- Settings, Proxy API Keys, Capabilities & Stats Parity Endpoints
  if cleanPath == "/api/settings" && (req.method == "GET" || req.method == "PUT" || req.method == "PATCH") then
    let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
    let ownsHostLibrary := OrbCore.Skills.isLibraryOwner caller.userId st.bootstrapAdminId
    if !ownsHostLibrary && (req.method == "PUT" || req.method == "PATCH") then
      let .ok patch := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let keys := (patch.asObj?.getD #[]).map Prod.fst
      if !keys.isEmpty && keys.all (fun k => k == "library_remote" || k == "library_revision") then
        let (code, _, bytes) ← handleUpdateLibraryRemote st.store st.cfg.workingDir isAdm
          req.bodySlice.toByteArray caller.userId st.bootstrapAdminId
        return .ok (mkJson code (String.fromUTF8? bytes |>.getD "{}"))
      if keys.any (fun k => k == "library_remote" || k == "library_revision") then
        return .ok (mkJson 400 "{\"error\":\"library_settings_require_scoped_update\"}")
    if !isAdm then
      return .ok (mkJson 403 "{\"error\":\"admin_required\"}")
    if req.method == "GET" then
      let rawSettings ← readSettingsJson st.store.rootDir
      let withLib :=
        if (rawSettings.field? "library_remote").isSome || st.cfg.libraryRemote.isEmpty then
          rawSettings
        else
          rawSettings.setField "library_remote" (.str st.cfg.libraryRemote)
      let scopedSettings ← scopeLibrarySettingsResponse st.store.rootDir st.cfg.workingDir caller.userId st.bootstrapAdminId withLib
      return .ok (mkJson 200 (renderCompact (redactSettingsSecrets scopedSettings)))
    else
      let .ok patchJv := OrbBin.Json.parseBytes req.bodySlice.toByteArray
        | return .ok (mkJson 400 "{\"error\":\"invalid_json\"}")
      let curSettings ← readSettingsJson st.store.rootDir
      let merged :=
        match curSettings, patchJv with
        | .obj basePairs, .obj patchPairs =>
          Id.run do
            let mut acc := JVal.obj basePairs
            for (k, v) in patchPairs do
              -- `bitwarden` is owned by `/api/bitwarden/*` and auth hashes are owned by `/api/auth/*`.
              if k != "password_hash" && k != "dashboard_password_hash" && k != "auth" && k != "bitwarden" && k != "bws_access_token" && k != "orb_telemetry" then
                acc := acc.setField k v
            return acc
        | _, _ => curSettings
      if let .error e ← writeSettingsJson st.store.rootDir merged (some curSettings) then
        return .ok (mkJson (OrbCore.SettingsFile.errorStatus e) s!"\{\"error\":{jsonEscape e}}")
      -- The Google cap is part of every published routing target: a change applies now, not at
      -- the next restart.
      if merged.fieldOrNull "google_max_concurrency" != curSettings.fieldOrNull "google_max_concurrency" then
        discard <| publishRoutingChainsUpdate st (← loadRoutingChainsFromStore st.store st.cfg.workingDir) (forceBump := false)
      let scopedSettings ← scopeLibrarySettingsResponse st.store.rootDir st.cfg.workingDir caller.userId st.bootstrapAdminId merged
      return .ok (mkJson 200 (renderCompact (redactSettingsSecrets scopedSettings)))

  if cleanPath == "/api/proxy-keys" || cleanPath.startsWith "/api/proxy-keys/" then
    let isAdm := caller.isLegacyUnscoped || caller.role == "admin"
    if !isAdm then
      return .ok (mkJson 403 "{\"error\":\"admin_required\"}")
    if req.method == "GET" && cleanPath == "/api/proxy-keys" then
      return .ok (mkJson 200 (← listProxyApiKeysJson st.store.rootDir))
    else if req.method == "POST" && cleanPath == "/api/proxy-keys" then
      let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
      let nm := (jv.fieldStr? "name").getD "Proxy Key"
      match ← createProxyApiKeyJson st.store.rootDir nm (formatEpochIso8601Utc nowEpochSec) with
      | .ok out => return .ok (mkJson 201 out)
      | .error e => return .ok (mkJson 500 s!"\{\"error\":{jsonEscape e}}")
    else if req.method == "DELETE" && cleanPath.startsWith "/api/proxy-keys/" then
      let kid := (cleanPath.drop 16).toString
      let deleted ← deleteProxyApiKey st.store.rootDir kid
      if deleted then return .ok (mkJson 200 "{\"ok\":true}")
      else return .ok (mkJson 404 "{\"error\":\"not_found\"}")

  if req.method == "GET" && cleanPath == "/api/capabilities" then
    let cap (available : Bool) (detail remedy : String) : JVal :=
      let base : Array (String × JVal) := #[("available", .bool available), ("detail", .str detail)]
      if remedy.isEmpty then .obj base else .obj (base.push ("remedy", .str remedy))
    let ghConfigured := !st.cfg.githubClientId.isEmpty
    let ghDetail :=
      if ghConfigured then "GitHub OAuth is configured."
      else "GitHub OAuth is not configured."
    let ghRemedy := if ghConfigured then "" else "Configure a GitHub OAuth client or connect GitHub."
    let caps := JVal.obj #[
      ("mission_dispatch", cap true "Mission dispatch is available on this Core." ""),
      ("github_push", cap ghConfigured ghDetail ghRemedy),
      ("dashboard_github_login", cap ghConfigured ghDetail ghRemedy)
    ]
    return .ok (mkJson 200 (renderCompact (.obj #[("capabilities", caps)])))

  if req.method == "GET" && cleanPath == "/api/stats" then
    let qParams := parseQueryParams rawTarget
    let since? := (qParams.find? (fun p => p.1 == "since" || p.1 == "updated_since")).bind (fun p => percentDecodeStrict p.2)
    let mut conds : Array String := #[]
    let mut params : Array String := #[]
    if !caller.isLegacyUnscoped then
      params := params.push caller.userId
      conds := conds.push s!"(m.owner_user_id = ?1 OR EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id = m.id AND s.user_id = ?1))"
    if let some rawSince := since? then
      let cleanSince := rawSince.trimAscii.toString
      if !cleanSince.isEmpty then
        params := params.push cleanSince
        let p := params.size
        conds := conds.push s!"((CASE WHEN m.updated_at != '' AND NOT (m.updated_at GLOB '*[^0-9]*') THEN CAST(m.updated_at AS INTEGER) ELSE COALESCE(CAST(strftime('%s', m.updated_at) AS INTEGER), 0) END) >= (CASE WHEN ?{p} != '' AND NOT (?{p} GLOB '*[^0-9]*') THEN CAST(?{p} AS INTEGER) ELSE COALESCE(CAST(strftime('%s', ?{p}) AS INTEGER), 9223372036854775807) END))"
    let whereSql := if conds.isEmpty then "" else " WHERE " ++ String.intercalate " AND " conds.toList
    let q :=
      "SELECT COUNT(*),COALESCE(SUM(CASE WHEN m.status IN ('active','running','starting','resuming','working','in_progress','processing','streaming','pending','queued','waiting_background','awaiting_user') THEN 1 ELSE 0 END),0)," ++
      "COALESCE(SUM(CASE WHEN m.status IN ('completed','succeeded','done') THEN 1 ELSE 0 END),0)," ++
      "COALESCE(SUM(CASE WHEN m.status IN ('failed','error','lost','cancelled') THEN 1 ELSE 0 END),0) FROM missions m" ++ whereSql ++ ";"
    let (total, active, completed, failed) ← match ← execParamQuery st.store.missionsDb q params with
      | .ok rs => pure (if rs.size > 1 then
          (((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0,
           ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0,
           ((rs[1]?.bind (·[2]?)).bind String.toNat?).getD 0,
           ((rs[1]?.bind (·[3]?)).bind String.toNat?).getD 0)
          else (0,0,0,0))
      | .error _ => pure (0,0,0,0)
    let sinceVal := match since? with | some sv => .str sv | none => .null
    return .ok (mkJson 200 (renderCompact (.obj #[
      ("missions", JVal.nat total),
      ("since", sinceVal),
      ("tasks", .obj #[("total", JVal.nat total), ("active", JVal.nat active),
        ("completed", JVal.nat completed), ("failed", JVal.nat failed)]),
      ("cost", .obj #[("actual_cents", JVal.nat 0), ("estimated_cents", JVal.nat 0),
        ("unknown_cents", JVal.nat 0), ("provenance", .str "unknown")])])))

  let isAdmCaller := caller.isLegacyUnscoped || caller.role == "admin"
  let nowIsoDisp := formatEpochIso8601Utc nowEpochSec
  let approvalHeader := String.intercalate "," <|
    ((req.headers.filter (fun h => h.1.toLower == "x-paloma-approval")).toList.map (·.2))

  -- MacBook tether broker (`/api/mac-tether/*`): laptop daemon, `orb-privd` and operator; never a dev pass.
  let tetherBunker ← match st.bunkerStateRef? with | some r => r.get | none => pure (0 : UInt8)
  if let some (tCode, tBody) ← dispatchMacTetherRoutes? st.store st.macTether? (st.managedStore?.map (·.db))
      tetherBunker (isAdmCaller && !caller.isDevOperator) req.method rawTarget cleanPath req.bodySlice.toByteArray nowEpochSec
      (some (fun mid evTy payload => do
        if !(← isBroadcastHubBridged st.broadcastHub?) then
          publishControlEvent st.broadcastHub? evTy payload (some mid))) approvalHeader then
    return .ok (mkJson tCode tBody)

  if let some (sCode, sCtype, sBody) ← dispatchSecretAndApprovalRoutes?
      st.store st.cfg.workingDir st.store.rootDir st.bunkerStateRef? isAdmCaller
      req.method rawTarget cleanPath req.bodySlice.toByteArray nowEpochSec
      approvalHeader
      (some (fun mid evTy payload => do
        if !(← isBroadcastHubBridged st.broadcastHub?) then
          publishControlEvent st.broadcastHub? evTy payload (some mid)))
      (if caller.isLegacyUnscoped || caller.isDevOperator then "" else caller.userId)
      (isAdmCaller && !caller.isDevOperator) then
    -- Revoking full access also ends the turn that was running with it, and only that one: the fence
    -- names its generation, and a turn that starts later is read-only already.
    if sCode == 200 && req.method == "DELETE" && cleanPath.startsWith "/api/mission-access/" then
      let stop? := (OrbBin.Json.parse sBody).toOption.bind (·.field? "stop")
      if let some mid := stop?.bind (·.fieldStr? "mission_id") then
        let gen := (stop?.bind (·.fieldNat? "run_generation")).getD 0
        for _ in [:10] do
          let some m ← getMission? st.store mid | break
          if m.runGeneration.toNat != gen || !#["active", "pending", "waiting_background"].contains m.status then break
          match ← hostedStopWithReceipt st.store mid nowIsoDisp "full_access_revoked" false
              (some (m.stateRevision.toNat, gen)) nowEpochSec (allowSubmitting := true) with
          | .ok (nextGen, _) =>
            if let some mgr := st.warmMgr? then OrbBin.ClaudeControl.stopHarnessBefore mgr mid nextGen
            break
          -- The row moved: read it again. A submission still on its way is refused on its own.
          | .error "transfer_source_changed" | .error "interrupt_cas_lost" => IO.sleep 100
          | .error _ => break
    let sBody ← if isAdmCaller && !caller.isDevOperator && sCode == 200 &&
        req.method == "GET" && cleanPath == "/api/approvals/queue" then do
        let items ← desktopApprovalItems st.store nowEpochSec
        let doc := (OrbBin.Json.parse sBody).toOption
        pure <| (doc.map (fun j => renderCompact (j.setField "desktop_controls" (.arr items)))).getD sBody
      else pure sBody
    let headers := if cleanPath.startsWith "/api/bitwarden/secrets/" then
        #[("Cache-Control", "no-store")] else #[]
    return .ok { status := sCode, contentType := sCtype, corsOrigin? := reqOrigin?, extraHdrs := headers, body := sBody.toUTF8 }

  if let some mst := st.managedStore? then
    if let some (rCode, rCtype, rBody) ← dispatchRemoteFleetAndRelayRoutes?
        st.store mst st.relayHub? (← st.managedRef.get)
        req.method cleanPath rawTarget req.headers req.bodySlice.toByteArray
        caller.userId isAdmCaller caller.isLegacyUnscoped nowEpochSec nowIsoDisp st.managedProvisioningOverride? then
      return .ok { status := rCode, contentType := rCtype, corsOrigin? := reqOrigin?, body := rBody }

  if let some (pCode, pCtype, pBody) ← dispatchProjectAndControllerRoutes?
      st.store st.broadcastHub? st.cfg.workingDir
      req.method cleanPath rawTarget req.bodySlice.toByteArray
      caller.userId st.bootstrapAdminId (isAdmCaller && !caller.isDevOperator) caller.isLegacyUnscoped nowIsoDisp then
    return .ok { status := pCode, contentType := pCtype, corsOrigin? := reqOrigin?, body := pBody }

  if let some (bCode, bCtype, bBody) ← OrbCore.MissionBoard.dispatchRest
      st.store.missionsDb st.store.projectsDb req.method cleanPath req.bodySlice.toByteArray
      { userId := caller.userId } "" ((parseQueryParams rawTarget).any (fun p => p.1 == "all" && p.2 == "true")) then
    return .ok { status := bCode, contentType := bCtype, corsOrigin? := reqOrigin?, body := bBody }

  let cHubFallback ← match st.cloudHub? with | some h => pure h | none => newCloudRuntimeHub
  if let some (cCode, cCtype, cBody) ← dispatchCloudHttpRoute
      cHubFallback st.store st.broadcastHub? st.cfg.port
      req.method cleanPath rawTarget req.bodySlice.toByteArray
      caller.userId caller.username st.bootstrapAdminId isAdmCaller caller.isLegacyUnscoped then
    return .ok { status := cCode, contentType := cCtype, corsOrigin? := reqOrigin?, body := cBody }

  let sHubFallback ← match st.systemHub? with | some h => pure h | none => newSystemRuntimeHub
  let resPoolHintsFb ← if req.method == "GET" && cleanPath == "/api/resources/overview" then
      collectResourcesPoolHealthHints st nowEpochSec else pure #[]
  if let some (sysCode, sysCtype, sysBody) ← dispatchResourcesAndSystemRoute
      sHubFallback st.store st.cfg.workingDir st.cfg.libraryRemote st.cfg.githubClientId
      st.bunkerStateRef? st.managedStore? st.relayHub? st.broadcastHub?
      req.method cleanPath rawTarget req.headers req.bodySlice.toByteArray
      caller.userId caller.username st.bootstrapAdminId isAdmCaller caller.isLegacyUnscoped resPoolHintsFb then
    return .ok (hardenedDownloadResponse req.method cleanPath rawTarget req.bodySlice.toByteArray sysCode sysCtype sysBody reqOrigin?)

  return .ok (mkJson 404 s!"\{\"error\":\"not_found\",\"path\":{jsonEscape cleanPath}}")
end

/-- Dispatch a parsed `HttpRequest` against `CoreAppState` (`routes` capability parity:
    `"/api/control/missions/:id/automations"`, `"/api/model-routing"`), emitting authorized
    `mission_presentation` notices on `2xx` control mutations and applying RFC 1952 `gzip`
    content encoding when requested via `Accept-Encoding: gzip` on bodies `>= 1 KiB`. -/
def dispatchCoreRequest (st : CoreAppState) (req : HttpRequest) (nowEpochSec : UInt64) : IO (Except ByteArray CoreHttpResponse) := do
  let hasListeners ← match st.store.eventListenersRef? with
    | some ref => pure (!(← ref.get).isEmpty)
    | none => pure false
  let mut preDeleteMeta? : Option (String × String × Array String × Option String) := none
  if hasListeners && req.method == "DELETE" then
    if let some params := matchRoutePattern? "/api/control/missions/:id" req.path then
      let rawMid := (params.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
      let mid := (percentDecodeStrict rawMid).getD rawMid
      if !mid.isEmpty && mid != "search" then
        let mut ownerUid := ""
        let mut btwParent? : Option String := none
        if let .ok mRs ← execParamQuery st.store.missionsDb
            "SELECT COALESCE(owner_user_id,''), COALESCE(tags,'[]') FROM missions WHERE id=?1;" #[mid] then
          if mRs.size > 1 then
            ownerUid := (mRs[1]![0]?).getD ""
            btwParent? := extractBtwParentIdFromTagsJson? ((mRs[1]![1]?).getD "[]")
        let mut sharedUids : Array String := #[]
        if let .ok sRs ← execParamQuery st.store.missionsDb
            "SELECT user_id FROM mission_shares WHERE mission_id=?1;" #[mid] then
          for i in [1:sRs.size] do
            let uid := (sRs[i]![0]?).getD ""
            if !uid.isEmpty then sharedUids := sharedUids.push uid
        preDeleteMeta? := some (mid, ownerUid, sharedUids, btwParent?)
  match ← dispatchCoreRequestRaw st req nowEpochSec with
  | .ok resp =>
    if hasListeners && req.method != "GET" && req.method != "HEAD" && req.method != "OPTIONS" &&
       resp.status ≥ 200 && resp.status < 300 then
      let cleanPath := (req.path.splitOn "?").headD req.path
      if let some (delMid, ownerUid, sharedUids, btwParent?) := preDeleteMeta? then
        emitMissionPresentationNotice st.store delMid "mission_deleted"
          (if ownerUid.isEmpty then none else some ownerUid) sharedUids btwParent?
      else if cleanPath == "/api/control/missions" then
        if let .ok jv := OrbBin.Json.parseBytes resp.body then
          if let some mid := (jv.fieldStr? "id").filter (!·.isEmpty) then
            emitMissionPresentationNotice st.store mid "mission_created"
      else if cleanPath == "/api/control/message" then
        if let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray then
          if let some mid := (jv.fieldStr? "mission_id").filter (!·.isEmpty) then
            emitMissionPresentationNotice st.store mid "user_message"
      else if cleanPath.startsWith "/api/control/missions/" then
        let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
        if segs.length ≥ 4 then
          let rawMid := segs[3]!
          let mid := (percentDecodeStrict rawMid).getD rawMid
          let sub := segs.drop 4
          let isCollectionAction :=
            mid == "search" || (segs.length == 4 && (mid == "reconcile" || mid == "reconcile-pending"))
          let isBtwContextOnly := sub == ["btw", "context"]
          -- Both routes use the same status handler. Only it knows whether
          -- the store committed a change or replayed a previous success.
          let handledStatus := req.method == "POST" && (sub == ["status"] || sub == ["transfer-archive"])
          if !mid.isEmpty && !isCollectionAction && !isBtwContextOnly && !handledStatus then
            let kind :=
              if sub == ["settings"] || sub == ["cyber"] || sub == ["permission-mode"] || sub == ["budget"] then
                "mission_settings_updated"
              else if sub == ["stop"] || sub == ["cancel"] || sub == ["interrupt"] || sub == ["resume"] ||
                      sub == ["rate-limit", "park"] || sub == ["rate-limit", "resume"] then
                "mission_status_changed"
              else
                "mission_updated"
            emitMissionPresentationNotice st.store mid kind
            if sub == ["btw", "agent"] || sub == ["fork"] then
              if let .ok jv := OrbBin.Json.parseBytes resp.body then
                if let some childId := (jv.fieldStr? "id").filter (fun s => !s.isEmpty && s != mid) then
                  emitMissionPresentationNotice st.store childId "mission_created" none #[] (some mid)
      else if cleanPath.startsWith "/api/control/automations/" ||
              cleanPath == "/api/control/queue" ||
              cleanPath.startsWith "/api/control/queue/" then
        let respMid? : Option String :=
          match OrbBin.Json.parseBytes resp.body with
          | .ok jv => (jv.fieldStr? "mission_id").filter (fun (s : String) => !s.isEmpty)
          | .error _ => none
        let effMid? : Option String :=
          match respMid? with
          | some m => some m
          | none =>
            match OrbBin.Json.parseBytes req.bodySlice.toByteArray with
            | .ok jv => (jv.fieldStr? "mission_id").filter (fun (s : String) => !s.isEmpty)
            | .error _ => none
        if let some mid := effMid? then
          emitMissionPresentationNotice st.store mid "mission_updated"
    return .ok (maybeGzipHttpResponse req resp)
  | .error raw101 => return .error raw101

/-- Live bidirectional PTY shell WebSocket transport for `/api/console/ws` and
    `/api/workspaces/:id/shell` (`RUN-06`). Allocates a real CLOEXEC PTY via
    `OrbNetLeaf.Pty`, spawns an interactive shell in `cwd`, bridges WebSocket input/resize
    and PTY stdout across arbitrary idle intervals (>2s, zero fixed step cap, 15s WS ping
    keepalive, 1s auth revalidation), and tears down the child process group on close. -/
def runPtyWebSocketSessionLoop
    (st : CoreAppState)
    (wsCaller : CallerPrincipal)
    (cfd : Fd)
    (cwd : String)
    (reqHdrs : Array (String × String) := #[]) : IO Unit := do
  let .ok pty ← OrbNetLeaf.Pty.openPty 24 80
    | do
      if let some cls := makeServerClose? 1011 "pty_open_failed" then
        discard <| writeAll cfd cls false
      return ()
  let shellBin := ((← IO.getEnv "SHELL").filter (!·.trimAscii.toString.isEmpty)).getD "/bin/sh"
  let spawnRes ← OrbNetLeaf.Pty.spawnPtyShell pty.slaveFd cwd shellBin
  -- Parent closes slave FD immediately so child exit delivers EOF on masterFd.
  discard <| closeFd pty.slaveFd
  let childPid : UInt32 ← match spawnRes with
    | .ok pid => pure pid
    | .error _ =>
      discard <| closeFd pty.masterFd
      if let some cls := makeServerClose? 1011 "pty_spawn_failed" then
        discard <| writeAll cfd cls false
      return ()
  let childReapedRef ← IO.mkRef false
  let drainPtyToWs : IO Bool := do
    let mut keepGoing := true
    let mut sentAny := true
    let mut passes : Nat := 0
    while keepGoing && sentAny && passes < 64 do
      passes := passes + 1
      match ← pollReadable pty.masterFd 0 with
      | .ok () =>
        let ptyChunk ← readStreamChunk pty.masterFd 16384
        if ptyChunk.isEmpty then
          keepGoing := false
          sentAny := false
        else
          -- Emit raw UTF-8 text frames (0x1) or binary frames (0x2) with NO JSON wrapper (`RUN-06`).
          let outPayload :=
            match String.fromUTF8? ptyChunk with
            | some _ => encodeFrame? { fin := true, opcode := .text, payload := ptyChunk } none
            | none => encodeFrame? { fin := true, opcode := .binary, payload := ptyChunk } none
          if let some frm := outPayload then
            if !(← writeAll cfd frm false).isOk then
              keepGoing := false
              sentAny := false
      | .error _ =>
        sentAny := false
    return keepGoing
  try
    let mut rxBuf := ByteArray.empty
    let mut openConn := true
    let startMs ← IO.monoMsNow
    let mut lastPingMs := startMs
    let mut lastAuthMs := startMs
    while openConn do
      let nowMs ← IO.monoMsNow
      if nowMs - lastAuthMs ≥ 1000 then
        lastAuthMs := nowMs
        let live? ←
          if !reqHdrs.isEmpty then
            resolveCallerPrincipal? st reqHdrs (← coreEpochSec) (allowWsSubproto := true)
          else if wsCaller.isLegacyUnscoped then pure (some wsCaller)
          else
            match ← getUserById? st.store wsCaller.userId with
            | none => pure none
            | some u => pure (if u.disabled || u.sessionEpoch != wsCaller.sessionEpoch then none else some wsCaller)
        if live?.isNone then
          if let some cls := makeServerClose? 1008 "session_expired" then
            discard <| writeAll cfd cls false
          openConn := false
          break
      -- Poll PTY output first (non-blocking 0ms) then WS socket (50ms) so both sides stay responsive.
      if !(← drainPtyToWs) then
        openConn := false
        break
      match ← pollReadable cfd 50 with
      | .error _ =>
        -- Check if child exited quietly while WS is idle; avoid PID-reuse SIGKILL race (`RUN-06`).
        let waitSt ← OrbBin.PosixExt.waitpidWnohang (Int64.ofNat childPid.toNat)
        if waitSt != 0xFFFFFFFF then
          childReapedRef.set true
          discard <| drainPtyToWs
          openConn := false
        else if nowMs - lastPingMs ≥ 15000 then
          lastPingMs := nowMs
          if let some pingFrm := encodeFrame? { fin := true, opcode := .ping, payload := "keepalive".toUTF8 } none then
            if !(← writeAll cfd pingFrm false).isOk then
              openConn := false
      | .ok () =>
        let chunk ← readStreamChunk cfd 65536
        if chunk.isEmpty then
          openConn := false
        else
          rxBuf := rxBuf ++ chunk
          let mut moreFrames := true
          while moreFrames && openConn do
            match decodeFramePrefix rxBuf true with
            | .error _ =>
              openConn := false
              moreFrames := false
            | .ok none =>
              moreFrames := false
            | .ok (some (frame, consumed)) =>
              rxBuf := rxBuf.extract consumed rxBuf.size
              match frame.opcode with
              | .ping =>
                if let some pong := makeServerPong? frame.payload then
                  if !(← writeAll cfd pong false).isOk then openConn := false
              | .pong =>
                lastPingMs := nowMs
              | .close =>
                if let some cls := makeServerClose? 1000 "" then
                  discard <| writeAll cfd cls false
                openConn := false
              | .text =>
                let txt := (String.fromUTF8? frame.payload).getD ""
                match OrbBin.Json.parse txt with
                | .ok (.obj fields) =>
                  let jv := JVal.obj fields
                  let shortT := (jv.fieldStr? "t").getD ""
                  let msgType := (jv.fieldStr? "type").getD ""
                  if shortT == "r" || msgType == "resize" then
                    let rows := ((jv.fieldNat? "r").orElse (fun _ => jv.fieldNat? "rows") |>.getD 24).toUInt16
                    let cols := ((jv.fieldNat? "c").orElse (fun _ => jv.fieldNat? "cols") |>.getD 80).toUInt16
                    if rows > 0 && cols > 0 then
                      discard <| OrbNetLeaf.Pty.resizePty pty.masterFd rows cols
                  else if shortT == "i" || msgType == "input" then
                    if let some data := (jv.fieldStr? "d").orElse (fun _ => jv.fieldStr? "data") then
                      discard <| writeAll pty.masterFd data.toUTF8 false
                  else if shortT == "ping" || msgType == "ping" then
                    if let some pong := makeServerPong? ByteArray.empty then
                      discard <| writeAll cfd pong false
                  else
                    -- Ignore unrecognized JSON control objects rather than writing raw JSON into shell stdin.
                    pure ()
                | _ =>
                  discard <| writeAll pty.masterFd frame.payload false
              | .binary =>
                discard <| writeAll pty.masterFd frame.payload false
              | _ => pure ()
    if openConn then
      if let some cls := makeServerClose? 1000 "" then
        discard <| writeAll cfd cls false
  finally
    discard <| closeFd pty.masterFd
    if !(← childReapedRef.get) then
      let pgid : Int64 := -(Int64.ofNat childPid.toNat)
      discard <| OrbBin.PosixExt.killSig pgid 15
      IO.sleep 50
      discard <| OrbBin.PosixExt.killSig pgid 9
      discard <| OrbBin.PosixExt.waitpidBlock (Int64.ofNat childPid.toNat)

/-- Authenticated WebSocket tunnel (`GET /api/control/account-vpn-relay`) into Core's local
    `AccountVpnRelay` listener so local computers (`orb-locald`) can reach per-account AirVPN
    exits over Core's standard HTTPS endpoint even when `wg-leanmesh0` (`10.88.0.1:8318`) is
    unreachable or filtered. Dials `AccountVpnRelay` lazily on the first non-empty binary frame
    so preflight liveness probes cost zero relay worker slots, and still enforces full per-account
    HMAC verification inside `AccountVpnRelay.serve`. -/
def runAccountVpnRelayWebSocketLoop
    (st : CoreAppState)
    (wsCaller : CallerPrincipal)
    (cfd : Fd)
    (reqHdrs : Array (String × String) := #[]) : IO Unit := do
  let some relayPort := st.vpnRelayPort? | do
    if let some cls := makeServerClose? 1011 "vpn_relay_unconfigured" then
      discard <| writeAll cfd cls false
    return ()
  let dialRelay : IO (Option Fd) := do
    let h1 := if st.vpnRelayConnectHost.trimAscii.toString.isEmpty then "127.0.0.1" else st.vpnRelayConnectHost.trimAscii.toString
    match ← tcpConnectTimed h1 relayPort 5000 with
    | .ok fd => return some fd
    | .error _ =>
      if h1 == "127.0.0.1" then return none
      match ← tcpConnectTimed "127.0.0.1" relayPort 5000 with
      | .ok fd => return some fd
      | .error _ => return none
  let uid := if wsCaller.userId.isEmpty then "__legacy__" else wsCaller.userId
  if let some cntRef := st.vpnRelayWsCountsRef? then
    let admitted ← cntRef.modifyGet fun arr =>
      let cur := (arr.find? (fun (k, _) => k == uid) |>.map Prod.snd).getD 0
      if cur ≥ 24 then
        (false, arr)
      else
        let rest := arr.filter (fun (k, _) => k != uid)
        (true, rest.push (uid, cur + 1))
    if !admitted then
      if let some cls := makeServerClose? 1008 "too_many_vpn_relay_connections" then
        discard <| writeAll cfd cls false
      return ()
  let relayFdRef ← IO.mkRef (none : Option Fd)
  try
    let mut rxBuf := ByteArray.empty
    let mut openConn := true
    let startMs ← IO.monoMsNow
    let mut lastActiveMs := startMs
    let mut lastAuthMs := startMs
    let mut lastPingMs := startMs
    while openConn do
      let nowMs ← IO.monoMsNow
      if nowMs - lastActiveMs ≥ 300000 then
        openConn := false
        break
      if nowMs - lastAuthMs ≥ 2000 then
        lastAuthMs := nowMs
        let live? ←
          if !reqHdrs.isEmpty then
            resolveCallerPrincipal? st reqHdrs (← coreEpochSec) (allowWsSubproto := true)
          else if wsCaller.isLegacyUnscoped then pure (some wsCaller)
          else
            match ← getUserById? st.store wsCaller.userId with
            | none => pure none
            | some u => pure (if u.disabled || u.sessionEpoch != wsCaller.sessionEpoch then none else some wsCaller)
        if live?.isNone then
          if let some cls := makeServerClose? 1008 "session_expired" then
            discard <| writeAll cfd cls false
          openConn := false
          break
      let curRelayFd? ← relayFdRef.get
      let fds := match curRelayFd? with | some rfd => #[cfd, rfd] | none => #[cfd]
      match ← pollFdSet fds 250 with
      | .error _ =>
        openConn := false
      | .ok ready =>
        if ready.isEmpty then
          if nowMs - lastPingMs ≥ 20000 then
            lastPingMs := nowMs
            if let some pingFrm := encodeFrame? { fin := true, opcode := .ping, payload := "keepalive".toUTF8 } none then
              if !(← writeAll cfd pingFrm false).isOk then openConn := false
        else
          if ready.contains 1 then
            if let some rfd := curRelayFd? then
              let upstreamChunk ← readStreamChunk rfd 16384
              if upstreamChunk.isEmpty then
                openConn := false
              else
                lastActiveMs := nowMs
                if let some frm := encodeFrame? { fin := true, opcode := .binary, payload := upstreamChunk } none then
                  if !(← writeAll cfd frm false).isOk then openConn := false
          if openConn && ready.contains 0 then
            let chunk ← readStreamChunk cfd 32768
            if chunk.isEmpty then
              openConn := false
            else
              rxBuf := rxBuf ++ chunk
              let mut moreFrames := true
              while moreFrames && openConn do
                match decodeFramePrefix rxBuf true with
                | .error _ =>
                  openConn := false
                  moreFrames := false
                | .ok none =>
                  moreFrames := false
                | .ok (some (frame, consumed)) =>
                  rxBuf := rxBuf.extract consumed rxBuf.size
                  match frame.opcode with
                  | .ping =>
                    if let some pong := makeServerPong? frame.payload then
                      if !(← writeAll cfd pong false).isOk then openConn := false
                  | .pong =>
                    lastPingMs := nowMs
                  | .close =>
                    if let some cls := makeServerClose? 1000 "" then
                      discard <| writeAll cfd cls false
                    openConn := false
                  | .binary | .continuation | .text =>
                    if !frame.payload.isEmpty then
                      lastActiveMs := nowMs
                      let rfd ← match ← relayFdRef.get with
                        | some existing => pure (some existing)
                        | none =>
                          let dialed ← dialRelay
                          relayFdRef.set dialed
                          pure dialed
                      match rfd with
                      | none =>
                        if let some cls := makeServerClose? 1011 "vpn_relay_unreachable" then
                          discard <| writeAll cfd cls false
                        openConn := false
                      | some upstreamFd =>
                        if !(← writeAll upstreamFd frame.payload false).isOk then
                          openConn := false
    if openConn then
      if let some cls := makeServerClose? 1000 "" then
        discard <| writeAll cfd cls false
  finally
    if let some rfd ← relayFdRef.get then
      discard <| closeFd rfd
    if let some cntRef := st.vpnRelayWsCountsRef? then
      cntRef.modify fun arr =>
        let cur := (arr.find? (fun (k, _) => k == uid) |>.map Prod.snd).getD 0
        let rest := arr.filter (fun (k, _) => k != uid)
        if cur > 1 then rest.push (uid, cur - 1) else rest

private def readProcCpuTicks : IO (Nat × Nat) := do
  try
    let raw ← IO.FS.readFile "/proc/stat"
    let first := (raw.splitOn "\n").headD ""
    let toks := ((first.splitOn " ").filter (!·.isEmpty)).drop 1
    let nums := toks.filterMap String.toNat?
    let idle := (nums[3]?.getD 0) + (nums[4]?.getD 0)
    let total := nums.foldl (· + ·) 0
    return (idle, total)
  catch _ => return (0, 0)

private def readProcMemBytes : IO (Nat × Nat) := do
  try
    let raw ← IO.FS.readFile "/proc/meminfo"
    let mut totalKb : Nat := 0
    let mut availKb : Nat := 0
    let mut freeKb : Nat := 0
    for ln in raw.splitOn "\n" do
      let parts := (ln.splitOn " ").filter (!·.isEmpty)
      if parts.length ≥ 2 then
        let k := parts[0]!
        let v := (parts[1]!.toNat?).getD 0
        if k == "MemTotal:" then totalKb := v
        else if k == "MemAvailable:" then availKb := v
        else if k == "MemFree:" then freeKb := v
    let totalB := totalKb * 1024
    let effAvailB := (if availKb > 0 then availKb else freeKb) * 1024
    let usedB := if totalB ≥ effAvailB then totalB - effAvailB else 0
    return (usedB, totalB)
  catch _ => return (0, 0)

private def readDiskBytes (dir : String) : IO (Nat × Nat) := do
  let target := if dir.trimAscii.toString.isEmpty then "/" else dir
  try
    let out ← IO.Process.output { cmd := "df", args := #["-B1", "-P", target] }
    if out.exitCode != 0 then return (0, 0)
    let lines := (out.stdout.splitOn "\n").filter (!·.trimAscii.toString.isEmpty)
    if lines.length < 2 then return (0, 0)
    let cols := (lines[1]!.splitOn " ").filter (!·.isEmpty)
    if cols.length < 4 then return (0, 0)
    let totalB := (cols[1]!.toNat?).getD 0
    let usedB := (cols[2]!.toNat?).getD 0
    return (usedB, totalB)
  catch _ => return (0, 0)

/-- Live host monitoring WebSocket transport for `/api/monitoring/ws` (`RUN-06`).
    Streams periodic live host metric samples matching `Machines.tsx`'s exact wire schema
    (`cpu_percent`, `memory_used`, `memory_total`, `disk_used`, `disk_total`, `timestamp_ms`),
    honors `{"t":"pause"}` / `{"t":"resume"}`, drains all coalesced inbound frames per tick,
    and revalidates caller auth every 1s without any fixed step cap. -/
def runMonitoringWebSocketSessionLoop
    (st : CoreAppState)
    (wsCaller : CallerPrincipal)
    (cfd : Fd)
    (intervalMs : Nat := 1000)
    (reqHdrs : Array (String × String) := #[]) : IO Unit := do
  let cadenceMs := max 100 (min intervalMs 15000)
  let prevCpuRef ← IO.mkRef (← readProcCpuTicks)
  let initDisk ← readDiskBytes st.cfg.workingDir
  let diskCacheRef ← IO.mkRef (initDisk, (← IO.monoMsNow))
  let buildMetricsFrame : IO String := do
    let nowSec ← coreEpochSec
    let nowMonoMs ← IO.monoMsNow
    let (prevIdle, prevTotal) ← prevCpuRef.get
    let (curIdle, curTotal) ← readProcCpuTicks
    prevCpuRef.set (curIdle, curTotal)
    let cpuTenths : Nat :=
      if curTotal > prevTotal && curIdle ≥ prevIdle then
        let dt := curTotal - prevTotal
        let di := curIdle - prevIdle
        let busy := if dt ≥ di then dt - di else 0
        min 1000 ((busy * 1000) / dt)
      else 0
    let cpuNumStr := s!"{cpuTenths / 10}.{cpuTenths % 10}"
    let (memUsed, memTotal) ← readProcMemBytes
    let ((diskUsed, diskTotal), lastDiskMs) ← diskCacheRef.get
    let (effDiskUsed, effDiskTotal) ←
      if nowMonoMs - lastDiskMs ≥ 10000 then
        let fresh ← readDiskBytes st.cfg.workingDir
        diskCacheRef.set (fresh, nowMonoMs)
        pure fresh
      else pure (diskUsed, diskTotal)
    let tsMs : UInt64 := nowSec * 1000 + (nowMonoMs % 1000).toUInt64
    return renderCompact (.obj #[
      ("cpu_percent", .num cpuNumStr),
      ("memory_used", JVal.nat memUsed),
      ("memory_total", JVal.nat memTotal),
      ("disk_used", JVal.nat effDiskUsed),
      ("disk_total", JVal.nat effDiskTotal),
      ("timestamp_ms", JVal.uint64 tsMs)
    ])
  let firstPayload ← buildMetricsFrame
  if let some firstFrm := encodeFrame? { fin := true, opcode := .text, payload := firstPayload.toUTF8 } none then
    if !(← writeAll cfd firstFrm false).isOk then return ()
  let mut rxBuf := ByteArray.empty
  let mut openConn := true
  let mut paused := false
  let startMs ← IO.monoMsNow
  let mut lastEmitMs := startMs
  let mut lastAuthMs := startMs
  while openConn do
    let nowMs ← IO.monoMsNow
    if nowMs - lastAuthMs ≥ 1000 then
      lastAuthMs := nowMs
      let live? ←
        if !reqHdrs.isEmpty then
          resolveCallerPrincipal? st reqHdrs (← coreEpochSec) (allowWsSubproto := true)
        else if wsCaller.isLegacyUnscoped then pure (some wsCaller)
        else
          match ← getUserById? st.store wsCaller.userId with
          | none => pure none
          | some u => pure (if u.disabled || u.sessionEpoch != wsCaller.sessionEpoch then none else some wsCaller)
      if live?.isNone then
        if let some cls := makeServerClose? 1008 "session_expired" then
          discard <| writeAll cfd cls false
        openConn := false
        break
    if !paused && nowMs - lastEmitMs ≥ cadenceMs then
      lastEmitMs := nowMs
      let payload ← buildMetricsFrame
      if let some frm := encodeFrame? { fin := true, opcode := .text, payload := payload.toUTF8 } none then
        if !(← writeAll cfd frm false).isOk then
          openConn := false
          break
    match ← pollReadable cfd 100 with
    | .error _ => pure ()
    | .ok () =>
      let chunk ← readStreamChunk cfd 16384
      if chunk.isEmpty then
        openConn := false
      else
        rxBuf := rxBuf ++ chunk
        let mut moreFrames := true
        while moreFrames && openConn do
          match decodeFramePrefix rxBuf true with
          | .error _ =>
            openConn := false
            moreFrames := false
          | .ok none =>
            moreFrames := false
          | .ok (some (frame, consumed)) =>
            rxBuf := rxBuf.extract consumed rxBuf.size
            match frame.opcode with
            | .ping =>
              if let some pong := makeServerPong? frame.payload then
                if !(← writeAll cfd pong false).isOk then openConn := false
            | .close =>
              if let some cls := makeServerClose? 1000 "" then
                discard <| writeAll cfd cls false
              openConn := false
            | .text =>
              let txt := (String.fromUTF8? frame.payload).getD ""
              if let .ok jv := OrbBin.Json.parse txt then
                let cmd := ((jv.fieldStr? "t").orElse (fun _ => jv.fieldStr? "type") |>.getD "").trimAscii.toString.toLower
                if cmd == "pause" then paused := true
                else if cmd == "resume" then
                  paused := false
                  lastEmitMs := 0
            | _ => pure ()

/-- Per-mission subscription entry on `/api/control/sync`, buffering concurrent live events
    while `replaying == true` so replay frames always precede live frames in strict `seq` order. -/
private structure SyncMissionSubState where
  maxPayload       : Nat
  replaying        : Bool := false
  queuedLive       : Array (UInt64 × String) := #[]
  incrementalDelta : Bool := false
  lastDeliveredSeq : UInt64 := 0

/-- Optional inline mission metadata attached to authorized `mission_presentation` frames
    (excluding `mission_deleted` and `mission_activity`) so clients can patch sidebar rows in 0ms. -/
private structure SyncPresentationMeta where
  status?    : Option String := none
  updatedAt? : Option String := none
  maxSeq?    : Option UInt64 := none
  title?     : Option String := none
  preview?   : Option String := none

/-- Normalize and clamp a plain-text sidebar preview snippet to at most 180 characters. -/
private def extractPresentationPreview? (evType payloadJson : String) (fallback : String := "") : Option String := Id.run do
  let fromEvent : String :=
    if evType == "assistant_message" || evType == "assistant_message_canonical" ||
       evType == "user_message" || evType == "error" then
      match OrbBin.Json.parse payloadJson with
      | .ok jv =>
        ((jv.fieldStr? "content").orElse (fun _ => jv.fieldStr? "message")).getD ""
      | .error _ => ""
    else ""
  let raw := if !fromEvent.trimAscii.toString.isEmpty then fromEvent else fallback
  let collapsed := raw.replace "\r" " " |>.replace "\n" " " |>.replace "\t" " "
  let trimmed := collapsed.trimAscii.toString
  if trimmed.isEmpty then
    return none
  return some (trimmed.take 180).toString

private structure SyncWsOutboundState where
  frames   : Array ByteArray := #[]
  bytes    : Nat := 0
  draining : Bool := false
  closed   : Bool := false
  overflow : Bool := false
  revoked  : Bool := false

/-- Multiplexed `/api/control/sync` WebSocket session (`orb-sync.v1`):
    supports `ping`/`pong`, `set_presentation`, `subscribe` (`since_seq` replay + `sync_caught_up`),
    `unsubscribe`, `sync_resume`, live `appendMissionEvent` push, and compact `inbox_answer_push`.
    Outbound frames are queued into a bounded per-session ring (`512` frames / `2 MiB`) and flushed
    asynchronously over a non-blocking socket so a slow or wedged client never blocks the store
    dispatcher or other sessions. -/
def runSyncWebSocketSessionLoop
    (st : CoreAppState)
    (wsCaller : CallerPrincipal)
    (cfd : Fd)
    (maxSteps? : Option Nat := none)
    (reqHdrs : Array (String × String) := #[]) : IO Unit := do
  discard <| setNonBlocking cfd true
  let subMu ← Std.Mutex.new ({} : Std.HashMap String SyncMissionSubState)
  let outMu ← Std.Mutex.new ({} : SyncWsOutboundState)
  let writeMu ← Std.Mutex.new ()
  let aliveRef ← IO.mkRef true
  let presRef ← IO.mkRef false
  let activeWriterRef ← IO.mkRef (none : Option (Task (Except IO.Error Unit)))
  let maxOutFrames : Nat := 512
  let maxOutBytes : Nat := 2 * 1024 * 1024
  let writeWsBounded (wire : ByteArray) (maxWaitSlices : Nat := 40) (ignoreAlive : Bool := false) : IO Bool := do
    writeMu.atomically do
      let mut off : Nat := 0
      let mut waits : Nat := 0
      let mut failed := false
      while off < wire.size && !failed do
        if !ignoreAlive && !(← aliveRef.get) then
          failed := true
        else
          match ← writeSlicePartial cfd { ba := wire, off := off, len := wire.size - off } with
          | .ok n =>
            if n == 0 then
              failed := true
            else
              off := off + n
              waits := 0
          | .error .eagain =>
            if waits >= maxWaitSlices then
              failed := true
            else
              waits := waits + 1
              discard <| pollFdSet #[cfd] 50 1
          | .error _ =>
            failed := true
      if failed then
        aliveRef.set false
        return false
      return true
  let popOutBatch : IO (Array ByteArray × Bool × Bool) :=
    outMu.atomically do
      let s ← get
      if s.frames.isEmpty && !s.overflow && !s.revoked then
        set { s with draining := false }
        return (#[], false, false)
      else
        let b := s.frames
        let ov := s.overflow
        let rv := s.revoked
        set { s with frames := #[], bytes := 0, overflow := false, revoked := false, draining := true }
        return (b, ov, rv)
  let markOutFinished (closeSession : Bool) : IO Unit :=
    outMu.atomically do
      modify fun s =>
        if closeSession then
          { s with frames := #[], bytes := 0, draining := false, closed := true, overflow := false, revoked := false }
        else
          { s with draining := false }
  let startDrainTask : IO Unit := do
    let t ← IO.asTask do
      let mut running := true
      while running do
        let (batch, didOverflow, didRevoke) ← popOutBatch
        if batch.isEmpty && !didOverflow && !didRevoke then
          running := false
        else
          let mut ok := true
          for wire in batch do
            if ok then
              ok ← writeWsBounded wire 40 false
          if didRevoke then
            if let some clsFrm := makeServerClose? 1008 "unauthorized" then
              discard <| writeWsBounded clsFrm 2 true
            aliveRef.set false
            markOutFinished true
            running := false
          else if didOverflow then
            if ok then
              if let some lagFrm := encodeFrame? { fin := true, opcode := .text, payload := "{\"type\":\"stream_lagged\"}".toUTF8 } none then
                discard <| writeWsBounded lagFrm 2 true
              if let some clsFrm := makeServerClose? 1008 "stream_lagged" then
                discard <| writeWsBounded clsFrm 2 true
            aliveRef.set false
            markOutFinished true
            running := false
          else if !ok then
            markOutFinished true
            running := false
    activeWriterRef.set (some t)
  let revokeSession : IO Unit := do
    aliveRef.set false
    presRef.set false
    subMu.atomically do set ({} : Std.HashMap String SyncMissionSubState)
    let shouldSpawn ← outMu.atomically do
      let s ← get
      let sp := !s.draining
      set { s with frames := #[], bytes := 0, draining := true, closed := true, revoked := true }
      return sp
    if shouldSpawn then
      startDrainTask
  let sendWsBytes (wire : ByteArray) : IO Bool := do
    if !(← aliveRef.get) then
      return false
    let res ← outMu.atomically do
      let s ← get
      if s.closed || s.overflow then
        return (false, false)
      else if s.frames.size ≥ maxOutFrames || s.bytes + wire.size > maxOutBytes then
        let shouldSpawn := !s.draining
        set { s with frames := #[], bytes := 0, draining := true, closed := true, overflow := true }
        return (false, shouldSpawn)
      else
        let shouldSpawn := !s.draining
        set { s with frames := s.frames.push wire, bytes := s.bytes + wire.size, draining := true }
        return (true, shouldSpawn)
    if !res.1 then
      aliveRef.set false
      if res.2 then
        startDrainTask
      return false
    if res.2 then
      startDrainTask
    return true
  let sendWsText (txt : String) : IO Bool := do
    match encodeFrame? { fin := true, opcode := .text, payload := txt.toUTF8 } none with
    | none => return false
    | some frm => sendWsBytes frm
  let liveSyncCaller? : IO (Option CallerPrincipal) := do
    if !(← aliveRef.get) then return none
    let resolved? ←
      if !reqHdrs.isEmpty then
        resolveCallerPrincipal? st reqHdrs (← coreEpochSec) (allowWsSubproto := true)
      else if wsCaller.isLegacyUnscoped then
        pure (some wsCaller)
      else
        match ← getUserById? st.store wsCaller.userId with
        | none => pure none
        | some u =>
          let epochMatch : UInt8 := if u.sessionEpoch == wsCaller.sessionEpoch then 1 else 0
          let disFlag : UInt8 := if u.disabled then 1 else 0
          let roleCode : UInt8 := if u.role == "admin" then 1 else 0
          let rbacWord := Orb.Kernel.multiuserRbacStep 1 disFlag epochMatch roleCode 0 1 0
          if (rbacWord &&& 1) == 1 then
            pure (some (CallerPrincipal.ofUserRecord u false))
          else
            pure none
    if resolved?.isNone then
      revokeSession
    return resolved?
  let authorizeAndGetMissionBtwParent? (mid : String) : IO (Bool × Option String) := do
    if mid.isEmpty then return (false, none)
    let some liveCaller ← liveSyncCaller?
      | return (false, none)
    if liveCaller.isLegacyUnscoped then
      match ← execParamQuery st.store.missionsDb "SELECT COALESCE(tags,'[]') FROM missions WHERE id=?1;" #[mid] with
      | .ok rows =>
        let tagsJson := if rows.size > 1 then (rows[1]![0]?).getD "[]" else "[]"
        return (true, extractBtwParentIdFromTagsJson? tagsJson)
      | .error _ => return (true, none)
    else
      match ← execParamQuery st.store.missionsDb
        ("SELECT COALESCE(m.owner_user_id,''), " ++
         "CASE WHEN EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id = m.id AND s.user_id = ?2) THEN '1' ELSE '0' END, " ++
         "COALESCE(m.tags,'[]') FROM missions m WHERE m.id = ?1;")
        #[mid, liveCaller.userId] with
      | .error _ => return (false, none)
      | .ok rows =>
        if rows.size ≤ 1 then return (false, none)
        let ownerId := (rows[1]![0]?).getD ""
        let isOwner := !liveCaller.userId.isEmpty && ownerId == liveCaller.userId
        let isPart := ((rows[1]![1]?).getD "0") == "1"
        let tagsJson := (rows[1]![2]?).getD "[]"
        let disFlag : UInt8 := if liveCaller.disabled then 1 else 0
        let roleCode : UInt8 := if liveCaller.role == "admin" then 1 else 0
        let rbacWord := Orb.Kernel.multiuserRbacStep
          1 disFlag 1 roleCode 2 (if isOwner then 1 else 0) (if isPart then 1 else 0)
        if (rbacWord &&& 1) == 1 then
          return (true, extractBtwParentIdFromTagsJson? tagsJson)
        else
          return (false, none)
  let isAuthorizedForMission (mid : String) : IO Bool := do
    return (← authorizeAndGetMissionBtwParent? mid).1
  let renderSyncPresentationJson (mid kind : String) (label? btwParent? : Option String)
      (presMeta : SyncPresentationMeta := {}) : String := Id.run do
    let mut fields : Array String := #[
      "\"type\":\"mission_presentation\"",
      s!"\"mission_id\":{jsonEscape mid}",
      s!"\"kind\":{jsonEscape kind}"
    ]
    if let some lbl := label? then
      fields := fields.push s!"\"label\":{jsonEscape lbl}"
    if let some bp := btwParent? then
      if !bp.isEmpty then
        fields := fields.push s!"\"btw_parent_id\":{jsonEscape bp}"
    if let some stStr := presMeta.status? then
      if !stStr.isEmpty then
        fields := fields.push s!"\"status\":{jsonEscape stStr}"
    if let some upd := presMeta.updatedAt? then
      if !upd.isEmpty then
        fields := fields.push s!"\"updated_at\":{jsonEscape upd}"
    if let some ms := presMeta.maxSeq? then
      fields := fields.push s!"\"max_seq\":{ms}"
    if let some ttl := presMeta.title? then
      if !ttl.isEmpty then
        fields := fields.push s!"\"title\":{jsonEscape ttl}"
    if let some prev := presMeta.preview? then
      if !prev.isEmpty then
        fields := fields.push s!"\"preview\":{jsonEscape prev}"
    return "{" ++ String.intercalate "," fields.toList ++ "}"
  let lookupAuthorizedPresentationMeta (mid evType payloadJson : String) (seq : UInt64) : IO SyncPresentationMeta := do
    match ← execParamQuery st.store.missionsDb
        ("SELECT COALESCE(m.status,''), COALESCE(m.updated_at,''), COALESCE(m.title,''), COALESCE(m.short_description,''), " ++
         "MAX(COALESCE((SELECT MAX(seq) FROM mission_events WHERE mission_id=m.id AND seq>0),0), " ++
         "COALESCE((SELECT MAX(sequence) FROM mission_events WHERE mission_id=m.id),0)) " ++
         "FROM missions m WHERE m.id=?1 LIMIT 1;")
        #[mid] with
    | .ok rows =>
      if rows.size > 1 then
        let r := rows[1]!
        let stStr := (r[0]?).getD ""
        let updAt := (r[1]?).getD ""
        let ttl := (r[2]?).getD ""
        let sDesc := (r[3]?).getD ""
        let dbMaxSeq : UInt64 := ((r[4]?.bind String.toNat?).getD 0).toUInt64
        let effMaxSeq := max seq dbMaxSeq
        return {
          status? := if stStr.isEmpty then none else some stStr
          updatedAt? := if updAt.isEmpty then none else some updAt
          maxSeq? := some effMaxSeq
          title? := if ttl.isEmpty then none else some ttl
          preview? := extractPresentationPreview? evType payloadJson sDesc
        }
      else
        return {
          maxSeq? := if seq > 0 then some seq else none
          preview? := extractPresentationPreview? evType payloadJson ""
        }
    | .error _ =>
      return {
        maxSeq? := if seq > 0 then some seq else none
        preview? := extractPresentationPreview? evType payloadJson ""
      }
  let unregister ← registerMissionEventListener st.store fun mid seq evType payloadJson createdAt => do
    if (← aliveRef.get) then
      if evType != "__presentation__" then
        let hasSub ← subMu.atomically do return (← get).contains mid
        if hasSub then
          let isAuth ← isAuthorizedForMission mid
          if !isAuth then
            let removed ← subMu.atomically do
              let m ← get
              if m.contains mid then
                set (m.erase mid)
                return true
              else
                return false
            if removed && (← aliveRef.get) then
              discard <| sendWsText s!"\{\"type\":\"unsubscribed\",\"mission_id\":{jsonEscape mid},\"error\":\"forbidden\"}"
          else
            subMu.atomically do
              let m ← get
              if let some sub := m[mid]? then
                let frameJson := renderSyncWsEventJson mid seq evType payloadJson createdAt (some sub.maxPayload) false sub.incrementalDelta
                if sub.replaying then
                  set (m.insert mid { sub with queuedLive := sub.queuedLive.push (seq, frameJson) })
                else if seq == 0 || seq > sub.lastDeliveredSeq then
                  if seq > sub.lastDeliveredSeq then
                    set (m.insert mid { sub with lastDeliveredSeq := seq })
                  discard <| sendWsText frameJson
        else if (evType == "assistant_message" || evType == "assistant_message_canonical") && payloadJson.utf8ByteSize ≤ 8192 then
          if ← isAuthorizedForMission mid then
            discard <| sendWsText (renderSyncWsEventJson mid seq evType payloadJson createdAt (some 4096) true)
      if ← presRef.get then
        if evType == "__presentation__" then
          let jv := (OrbBin.Json.parse payloadJson).toOption.getD (.obj #[])
          let kind := (jv.fieldStr? "kind").getD "mission_updated"
          let hintBtw? := (jv.fieldStr? "btw_parent_id").filter (!·.isEmpty)
          if kind == "mission_deleted" then
            if let some liveCaller ← liveSyncCaller? then
              let ownerUid := (jv.fieldStr? "owner_uid").getD ""
              let sharedUids : Array String :=
                match jv.fieldArr? "shared_uids" with
                | some xs => xs.filterMap JVal.asStr?
                | none => #[]
              let allowed : Bool :=
                if liveCaller.isLegacyUnscoped then true
                else
                  let isOwner := !liveCaller.userId.isEmpty && ownerUid == liveCaller.userId
                  let isPart := !liveCaller.userId.isEmpty && sharedUids.contains liveCaller.userId
                  let disFlag : UInt8 := if liveCaller.disabled then 1 else 0
                  let roleCode : UInt8 := if liveCaller.role == "admin" then 1 else 0
                  let rbacWord := Orb.Kernel.multiuserRbacStep
                    1 disFlag 1 roleCode 2 (if isOwner then 1 else 0) (if isPart then 1 else 0)
                  (rbacWord &&& 1) == 1
              if allowed then
                discard <| sendWsText (renderSyncPresentationJson mid kind none hintBtw?)
          else
            let (isAuth, dbBtw?) ← authorizeAndGetMissionBtwParent? mid
            if isAuth then
              let effBtw? : Option String := match hintBtw? with | some b => some b | none => dbBtw?
              let presMeta ← if kind == "mission_activity" then pure {} else lookupAuthorizedPresentationMeta mid kind payloadJson seq
              let activity? := if kind == "mission_activity" then jv.fieldStr? "label" else none
              discard <| sendWsText (renderSyncPresentationJson mid kind activity? effBtw? presMeta)
        else if evType == "tool_call" || evType == "thinking" then
          let (isAuth, dbBtw?) ← authorizeAndGetMissionBtwParent? mid
          if isAuth then
            let lbl := (deriveEventActivityLabel? evType payloadJson).getD (if evType == "thinking" then "Thinking…" else "Working…")
            discard <| sendWsText (renderSyncPresentationJson mid "mission_activity" (some lbl) dbBtw?)
        else if evType == "user_message" || evType == "assistant_message" ||
                evType == "assistant_message_canonical" || evType == "mission_status_changed" ||
                evType == "mission_settings_updated" || evType == "error" then
          let (isAuth, dbBtw?) ← authorizeAndGetMissionBtwParent? mid
          if isAuth then
            let presMeta ← lookupAuthorizedPresentationMeta mid evType payloadJson seq
            discard <| sendWsText (renderSyncPresentationJson mid evType none dbBtw? presMeta)
  try
    discard <| sendWsText "{\"type\":\"sync_ready\",\"server\":\"sandboxed-sh\",\"server_build\":\"orb-core-lean\"}"
    let replayForMission (mid : String) (sinceSeq? : Option UInt64) (maxP : Nat) : IO Unit := do
      let repRes ← queryMissionSyncReplayFrames st.store mid sinceSeq? (some maxP) 500
      let stillAuth ← isAuthorizedForMission mid
      if !stillAuth then
        subMu.atomically do modify (·.erase mid)
        if ← aliveRef.get then
          discard <| sendWsText s!"\{\"type\":\"unsubscribed\",\"mission_id\":{jsonEscape mid},\"error\":\"forbidden\"}"
      else
        match repRes with
        | .error _ =>
          subMu.atomically do
            let m ← get
            if let some sub := m[mid]? then
              set (m.insert mid { sub with maxPayload := maxP, replaying := false, queuedLive := #[] })
          discard <| sendWsText s!"\{\"type\":\"stream_lagged\",\"mission_id\":{jsonEscape mid}}"
        | .ok (frames, curSeq, lagged) =>
          subMu.atomically do
            let m ← get
            if let some sub := m[mid]? then
              if lagged then
                set (m.insert mid { sub with replaying := false, queuedLive := #[], lastDeliveredSeq := max sub.lastDeliveredSeq curSeq })
                discard <| sendWsText s!"\{\"type\":\"stream_lagged\",\"mission_id\":{jsonEscape mid}}"
              else
                for f in frames do
                  discard <| sendWsText f
                let mut finalSeq := curSeq
                let mut sentCount := frames.size
                for (qSeq, qFrame) in sub.queuedLive do
                  if qSeq == 0 || qSeq > finalSeq then
                    if qSeq > finalSeq then finalSeq := qSeq
                    sentCount := sentCount + 1
                    discard <| sendWsText qFrame
                set (m.insert mid { sub with replaying := false, queuedLive := #[], lastDeliveredSeq := finalSeq })
                discard <| sendWsText s!"\{\"type\":\"sync_caught_up\",\"mission_id\":{jsonEscape mid},\"cursor\":{finalSeq},\"replayed\":{sentCount}}"
    let mut rxBuf := ByteArray.empty
    let mut steps : Nat := 0
    let mut loopOpen := true
    let pollMs : UInt32 := if maxSteps?.isSome then 2000 else 15000
    while loopOpen && (← aliveRef.get) && (match maxSteps? with | some lim => decide (steps < lim) | none => true) do
      steps := steps + 1
      match ← pollReadable cfd pollMs with
      | .error .eagain =>
        if maxSteps?.isSome then
          loopOpen := false
        else if (← liveSyncCaller?).isSome then
          discard <| sendWsText "{\"type\":\"heartbeat\"}"
        else
          loopOpen := false
      | .error _ =>
        aliveRef.set false
        loopOpen := false
      | .ok () =>
        let chunk ← readStreamChunk cfd 65536
        if chunk.isEmpty then
          aliveRef.set false
          loopOpen := false
        else
          rxBuf := rxBuf ++ chunk
          let mut drainFrames := true
          while drainFrames && loopOpen && (← aliveRef.get) do
            match decodeFramePrefix rxBuf true with
            | .error _ =>
              aliveRef.set false
              loopOpen := false
              drainFrames := false
            | .ok none =>
              drainFrames := false
            | .ok (some (frame, consumed)) =>
              rxBuf := rxBuf.extract consumed rxBuf.size
              match frame.opcode with
              | .ping =>
                if let some pong := makeServerPong? frame.payload then
                  discard <| sendWsBytes pong
              | .close =>
                if let some cls := makeServerClose? 1000 "" then
                  discard <| sendWsBytes cls
                loopOpen := false
                drainFrames := false
              | .text | .binary =>
                if (← liveSyncCaller?).isNone then
                  loopOpen := false
                  drainFrames := false
                else if let some rawStr := String.fromUTF8? frame.payload then
                  if let .ok jv := OrbBin.Json.parse rawStr then
                    let op := (jv.fieldStr? "op").getD ""
                    if op == "ping" then
                      let tsVal := (jv.fieldNat? "ts").getD 0
                      discard <| sendWsText s!"\{\"type\":\"pong\",\"ts\":{tsVal}}"
                    else if op == "set_presentation" then
                      let en := (jv.fieldBool? "enabled").getD false
                      presRef.set en
                      discard <| sendWsText s!"\{\"type\":\"subscribed\",\"presentation\":{if en then "true" else "false"}}"
                    else if op == "unsubscribe" then
                      let mid := (jv.fieldStr? "mission_id").getD ""
                      if !mid.isEmpty then
                        subMu.atomically do modify (·.erase mid)
                        discard <| sendWsText s!"\{\"type\":\"unsubscribed\",\"mission_id\":{jsonEscape mid}}"
                    else if op == "subscribe" then
                      let mid := (jv.fieldStr? "mission_id").getD ""
                      let maxP := max 256 (min 65536 ((jv.fieldNat? "max_payload").getD 4096))
                      let sinceSeq? := (jv.fieldNat? "since_seq").map Nat.toUInt64
                      let incDelta := (jv.fieldStr? "delta_mode").map (·.trimAscii.toString.toLower) == some "incremental"
                      if !isSafeMissionId mid then
                        discard <| sendWsText s!"\{\"type\":\"unsubscribed\",\"mission_id\":{jsonEscape mid},\"error\":\"invalid_mission_id\"}"
                      else if !(← isAuthorizedForMission mid) then
                        if ← aliveRef.get then
                          discard <| sendWsText s!"\{\"type\":\"unsubscribed\",\"mission_id\":{jsonEscape mid},\"error\":\"forbidden\"}"
                      else
                        subMu.atomically do
                          modify (fun m => m.insert mid { maxPayload := maxP, replaying := true, queuedLive := #[], incrementalDelta := incDelta, lastDeliveredSeq := 0 })
                        replayForMission mid sinceSeq? maxP
                    else if op == "sync_resume" then
                      if let some (.obj pairs) := jv.field? "cursors" then
                        for (mid, curVal) in pairs do
                          if isSafeMissionId mid && (← isAuthorizedForMission mid) then
                            let sinceSeq? : Option UInt64 := curVal.asNat?.map Nat.toUInt64
                            let maxP ← subMu.atomically do
                              let m ← get
                              let mp := (m[mid]?.map (·.maxPayload)).getD 4096
                              let incD := (m[mid]?.map (·.incrementalDelta)).getD false
                              set (m.insert mid { maxPayload := mp, replaying := true, queuedLive := #[], incrementalDelta := incD, lastDeliveredSeq := 0 })
                              return mp
                            replayForMission mid sinceSeq? maxP
                          else if isSafeMissionId mid then
                            subMu.atomically do modify (·.erase mid)
              | _ => pure ()
    if loopOpen && (← aliveRef.get) then
      if let some cls := makeServerClose? 1000 "" then
        discard <| sendWsBytes cls
  finally
    unregister
    if (← aliveRef.get) then
      let mut flushTicks : Nat := 0
      while flushTicks < 40 && (← outMu.atomically (do return (← get).draining)) do
        IO.sleep 5
        flushTicks := flushTicks + 1
    aliveRef.set false
    outMu.atomically do
      modify fun s => { s with frames := #[], bytes := 0, closed := true }
    let mut stopTicks : Nat := 0
    while stopTicks < 100 && (← outMu.atomically (do return (← get).draining)) do
      IO.sleep 5
      stopTicks := stopTicks + 1
    if let some t ← activeWriterRef.get then
      let _ := t.get


/-- Answer one request; an API write is counted in `inFlightWrites` until it is answered. -/
def dispatchCountingWrites (st : CoreAppState) (req : HttpRequest) (nowSec : UInt64) :
    IO (Except ByteArray CoreHttpResponse) := do
  if req.method == "GET" || req.method == "HEAD" || req.method == "OPTIONS" || !req.path.startsWith "/api/" then
    return ← dispatchCoreRequest st req nowSec
  inFlightWrites.modify (· + 1)
  try
    dispatchCoreRequest st req nowSec
  finally
    inFlightWrites.modify (· - 1)

/-- Wait, bounded, until every counted write was answered. Returns how many were still open. -/
def awaitInFlightWrites (maxWaitMs : Nat) : IO Nat := do
  let deadline := (← IO.monoMsNow) + maxWaitMs
  while (← inFlightWrites.get) > 0 && (← IO.monoMsNow) < deadline do
    IO.sleep 50
  inFlightWrites.get

/-- Serve an accepted TCP connection on `cfd`, supporting bounded HTTP/1.1 keep-alive reuse
    when `allowKeepAlive == true` and RFC 6455 WebSocket upgrade (`/api/control/sync` et al.). -/
def handleClientConn (st : CoreAppState) (cfd : Fd) (allowKeepAlive : Bool := false)
    (responseWrite? : Option (ByteArray → IO Bool) := none) : IO Unit := do
  let responseWrite := responseWrite?.getD (fun bytes => return (← writeAll cfd bytes false).isOk)
  let maxReqs : Nat := if allowKeepAlive then 64 else 1
  let mut reqCount : Nat := 0
  let mut carryBuf := ByteArray.empty
  let mut keepGoing := true
  while keepGoing && reqCount < maxReqs do
    let timeoutMs : UInt32 := if reqCount == 0 then 5000 else 15000
    match ← readCoreHttpRequestBuffered cfd carryBuf timeoutMs with
    | .error errMsg =>
      if reqCount == 0 || errMsg != "empty_socket_read" then
        let code := statusForParseError errMsg
        let resp := encodeCoreHttpResponse (jsonResponse code s!"\{\"error\":{jsonEscape errMsg}}") false
        discard <| writeAll cfd resp false
      keepGoing := false
    | .ok (req, leftover) =>
      carryBuf := leftover
      reqCount := reqCount + 1
      let nowSec ← coreEpochSec
      match ← dispatchCountingWrites st req nowSec with
      | .ok httpResp =>
        let wantKeep :=
          allowKeepAlive &&
          reqCount < maxReqs &&
          req.version == "HTTP/1.1" &&
          !headerRequestsClose req.headers
        match httpResp.bodyStream? with
        | none =>
          let wrote ← writeCoreHttpResponse responseWrite httpResp wantKeep
          if !wrote || !wantKeep then
            keepGoing := false
        | some pump =>
          -- A relayed stream ends the connection: its length is unknown up front and a
          -- client that stopped reading must not hold a keep-alive slot.
          let wroteHead ← writeCoreHttpResponse responseWrite httpResp false
          let alive ← IO.mkRef wroteHead
          -- Always enter the pump once so it can close the upstream reader;
          -- a refused head must be propagated as a refused empty callback.
          if !wroteHead then
            discard <| pump (fun _ => pure false)
          else
            let complete ← pump fun piece => do
              if !(← alive.get) then return false
              if piece.isEmpty then return true
              let ok ← responseWrite (encodeHttpChunk piece)
              alive.set ok
              return ok
            if complete && (← alive.get) then
              discard <| responseWrite (encodeHttpChunk ByteArray.empty)
          keepGoing := false
      | .error rawUpgrade101 =>
        let wrote := (← writeAll cfd rawUpgrade101 false).isOk
        if wrote then
          let cleanP := (req.path.splitOn "?").headD req.path
          if let some wsCaller ← resolveCallerPrincipal? st req.headers nowSec (allowWsSubproto := true) then
            if cleanP == "/api/control/sync" then
              runSyncWebSocketSessionLoop st wsCaller cfd (if allowKeepAlive then none else some 64) req.headers
            else if cleanP == "/api/control/account-vpn-relay" then
              runAccountVpnRelayWebSocketLoop st wsCaller cfd req.headers
            else if cleanP == "/api/monitoring/ws" then
              let qParams := parseQueryParams req.path
              let ivMs := ((qParams.find? (fun p => p.1 == "interval_ms")).bind (fun p => p.2.toNat?)).getD 1000
              runMonitoringWebSocketSessionLoop st wsCaller cfd ivMs req.headers
            else if cleanP == "/api/console/ws" then
              let cwd := if st.cfg.workingDir.trimAscii.toString.isEmpty then "/" else st.cfg.workingDir
              runPtyWebSocketSessionLoop st wsCaller cfd cwd req.headers
            else if let some wsParams := matchRoutePattern? "/api/workspaces/:id/shell" req.path then
              let rawWid := (wsParams.find? (fun p => p.1 == "id")).map Prod.snd |>.getD ""
              match ← resolveWorkspaceShellCwd st rawWid with
              | .ok safeDir =>
                runPtyWebSocketSessionLoop st wsCaller cfd safeDir req.headers
              | .error _ =>
                if let some cls := makeServerClose? 1008 "workspace_invalid" then
                  discard <| writeAll cfd cls false
        keepGoing := false
  discard <| closeFd cfd

/-- Run the blocking HTTP/1.1 + WebSocket listener loop on `cfg.host:cfg.port`. -/
def runCoreServer (cfg : CoreConfig) (maxRequests? : Option Nat := none) : IO UInt32 := do
  match validateRuntimeSecurity cfg with
  | .error msg =>
    IO.eprintln s!"[sandboxed-sh] FATAL security configuration error: {msg}"
    return 1
  | .ok () =>
    let normWork := trimTrailingSlashes cfg.workingDir.trimAscii.toString
    let dataRoot :=
      if normWork.endsWith "/.sandboxed-sh" || normWork == ".sandboxed-sh" then normWork
      else s!"{normWork}/.sandboxed-sh"
    let store ← match ← openCoreStore dataRoot with
      | .ok s => pure s
      | .error storeErr =>
        IO.eprintln s!"[sandboxed-sh] FATAL: failed to open SQLite CoreStore at {dataRoot}: {storeErr}"
        return 1
    let managedStore ← match ← openManagedComputeStore s!"{dataRoot}/managed_compute.db" (some store.missionsDb) with
      | .ok ms => pure ms
      | .error msErr =>
        closeCoreStore store
        IO.eprintln s!"[sandboxed-sh] FATAL: failed to open managed_compute.db at {dataRoot}: {msErr}"
        return 1
    let nowBootSec ← coreEpochSec
    let seedAdmins :=
      let fromUsers := parseConfiguredUsers cfg.usersJson
      if !cfg.dashboardPassword.isEmpty && !fromUsers.any (fun (u, _) => u == "admin") then
        #[("admin", cfg.dashboardPassword)] ++ fromUsers
      else
        fromUsers
    let bootAdminId ←
      match ← bootstrapUsersAndBackfill store seedAdmins s!"{nowBootSec}" with
      | .ok aid => pure aid
      | .error _ => pure ""
    discard <| backfillManagedMachineOwner managedStore bootAdminId
    match ← migrateLegacySecurityState cfg.workingDir dataRoot (effectiveJwtSecret cfg) store with
    | .error e =>
      closeManagedComputeStore managedStore
      closeCoreStore store
      IO.eprintln s!"[sandboxed-sh] FATAL: legacy security-state migration failed closed: {e}"
      return 1
    | .ok () => pure ()
    hydrateLegacyDataDir cfg.workingDir dataRoot store managedStore bootAdminId cfg.devMode
    let repairedOwners ← repairManagedMachineOwners store managedStore
    if repairedOwners > 0 then
      IO.eprintln s!"[orb-core] repaired the owner of {repairedOwners} pre-cutover managed machine row(s)"
    if let .error e ← migrateManagedProviderOptIns managedStore bootAdminId (formatEpochIso8601Utc nowBootSec) then
      IO.eprintln s!"[orb-core] managed provider opt-in migration failed: {e}"
    let effAskTmpRoot : System.FilePath :=
      let fromCfg := cfg.askSandboxTmpRoot.trimAscii.toString
      if !fromCfg.isEmpty then System.FilePath.mk fromCfg else System.FilePath.mk "/tmp"
    let .ok (askPendingNotes, askReapedSandboxes) ← bootstrapAskSidecarOnStartup store.askDb effAskTmpRoot
      | do
        closeManagedComputeStore managedStore
        closeCoreStore store
        IO.eprintln s!"[sandboxed-sh] FATAL: failed to bootstrap Ask sidecar at {dataRoot}"
        return 1
    if askPendingNotes > 0 || !askReapedSandboxes.isEmpty then
      IO.eprintln s!"[sandboxed-sh] Ask sidecar bootstrap: pending_notes={askPendingNotes} reaped_sandboxes={askReapedSandboxes.size}"
    let searchRes ← openSearchIndex s!"{dataRoot}/search_index"
    let boatKeyPresent := (← getBoatApiKey? cfg.workingDir dataRoot).isSome
    let initialManaged :=
      match ← loadManagedFleet managedStore boatKeyPresent boatKeyPresent 2000 0 100 with
      | .ok mf => mf
      | .error _ => ({} : ManagedFleetState)
    let managedRef ← IO.mkRef initialManaged
    let initialChains ← loadRoutingChainsFromStore store cfg.workingDir
    let chainsRef ← IO.mkRef initialChains
    let proxyCooldownsRef ← IO.mkRef (#[] : Array AccountCooldown)
    let seqRef ← IO.mkRef (0 : UInt64)
    let healthTracker ← newProviderHealthTracker 1 2
    let authRootDir := s!"{dataRoot}/auth"
    match ← ensurePrivateDir0700 (System.FilePath.mk authRootDir) with
    | .error e =>
      closeManagedComputeStore managedStore
      closeCoreStore store
      IO.eprintln s!"[sandboxed-sh] FATAL: failed to create private auth root `{authRootDir}`: {e}"
      return 1
    | .ok () => pure ()
    let authRotation ← newAuthRotationHandle s!"{authRootDir}/oauth_credentials.json"
    let cliProxySessionsRef ← IO.mkRef (#[] : Array CliProxyLoginSession)
    let memTokenCache ← newMemoryTokenCache
    let cloudWakeup ← newCloudWorkerWakeup
    let bunkerRef ← IO.mkRef (← readPersistedBunkerState store)
    let telemetrySink ← newTelemetrySink
    let initTelSettings ← loadTelemetrySettings store.rootDir
    let initTelTarget? ← resolveHubTarget (effectiveJwtSecret cfg) store.rootDir initTelSettings
    syncSinkTarget telemetrySink initTelTarget?
    let voiceSlots ← newVoiceRelaySlots
    let warmMgr ← OrbBin.ClaudeControl.newWarmHarnessManager
    let pendingControlCallsRef ← IO.mkRef (#[] : Array (String × String))
    let broadcastHub ← newBroadcastHub
    let relayHub ← newRelayHub (if maxRequests?.isSome then 0 else 25000)
    let cloudHub ← newCloudRuntimeHub
    let baseProviderHub ← newProviderRuntimeHub
    let systemHub ← newSystemRuntimeHub
    let remoteSup ← newRemoteJobSupervisor (effectiveJwtSecret cfg) cfg.devMode (some telemetrySink)
    let macTetherRt ← startMacTetherRuntime store
    let vpnPool ← Std.Mutex.new ({} : AccountVpnPool.PoolState)
    let vpnCoordinatorDir := (← IO.getEnv "ORB_AIRVPN_COORDINATOR_DIR").getD ""
    let providerHub := { baseProviderHub with
      healthTracker? := some healthTracker
      resolveTransport? := some (fun provider account => AccountVpnRoutes.resolve store.missionsDb account fun pref =>
        AccountVpnPool.allocate vpnPool store.rootDir vpnCoordinatorDir store.missionsDb account provider pref) }
    let remoteSup := { remoteSup with
      providerHub? := some providerHub
      modelPolicies := fun owner keys => do
        harnessModelPolicies store cfg.workingDir (← chainsRef.get) owner keys }
    let appState : CoreAppState := {
      cfg := cfg
      store := store
      searchIdx? := searchRes.toOption
      managedRef := managedRef
      chainsRef := chainsRef
      vpnPool? := some vpnPool
      vpnCoordinatorDir := vpnCoordinatorDir
      proxyCooldownsRef := proxyCooldownsRef
      seqRef := seqRef
      pacingTracker? := some healthTracker.pacing
      healthTracker? := some healthTracker
      authRoot := authRootDir
      authRotation? := some authRotation
      cliProxySessionsRef? := some cliProxySessionsRef
      memTokenCache? := some memTokenCache
      cloudWakeup? := some cloudWakeup
      bunkerStateRef? := some bunkerRef
      managedStore? := some managedStore
      bootstrapAdminId := bootAdminId
      telemetrySink? := some telemetrySink
      voiceSlots? := some voiceSlots
      warmMgr? := some warmMgr
      pendingControlCallsRef? := some pendingControlCallsRef
      macTether? := some macTetherRt
      broadcastHub? := some broadcastHub
      relayHub? := some relayHub
      cloudHub? := some cloudHub
      providerHub? := some providerHub
      systemHub? := some systemHub
      remoteSup? := some remoteSup
    }
    let bindHost := if cfg.host == "localhost" then "127.0.0.1" else cfg.host
    let .ok (listenFd, boundPort) ← tcpListen bindHost cfg.port 128
      | do
        stopMacTetherRuntime macTetherRt
        closeManagedComputeStore managedStore
        closeCoreStore store
        IO.eprintln s!"[sandboxed-sh] FATAL: failed to bind {bindHost}:{cfg.port}"
        return 1
    remoteSup.boundPortRef.set boundPort
    if let .error e ← fenceInterruptedRemoteSubmissions store then
      discard <| LeanSys.Posix.closeFd listenFd
      stopMacTetherRuntime macTetherRt
      closeManagedComputeStore managedStore
      closeCoreStore store
      IO.eprintln s!"[sandboxed-sh] FATAL: remote submission startup fence failed: {e}"
      return 1
    let vpnRelayBind := ((← IO.getEnv "ORB_AIRVPN_RELAY_BIND").getD "127.0.0.1").trimAscii.toString
    let vpnRelay? ← match ← AccountVpnRelay.configured (← IO.getEnv "ORB_AIRVPN_RELAY_PORT")
        (effectiveJwtSecret cfg) vpnCoordinatorDir (!cfg.devMode) vpnPool store vpnRelayBind with
      | .ok listener => pure listener
      | .error e =>
        discard <| closeFd listenFd
        stopMacTetherRuntime macTetherRt
        closeManagedComputeStore managedStore
        closeCoreStore store
        IO.eprintln s!"[sandboxed-sh] Failed to initialize the AirVPN account relay: {e}"
        return 1
    let relayUrl? := vpnRelay?.map fun listener => AccountVpnRelay.proxyUrl (effectiveJwtSecret cfg) listener.port
    let meshRelayHost := ((← IO.getEnv "ORB_AIRVPN_MESH_RELAY_HOST").getD "").trimAscii.toString
    let effMeshHost :=
      if !meshRelayHost.isEmpty then meshRelayHost
      else if vpnRelayBind != "127.0.0.1" && vpnRelayBind != "0.0.0.0" && !vpnRelayBind.isEmpty then vpnRelayBind
      else ""
    let meshRelayUrl? := vpnRelay?.bind fun listener =>
      if effMeshHost.isEmpty then none
      else some fun provider account =>
        AccountVpnRelay.proxyUrl (effectiveJwtSecret cfg) listener.port provider account effMeshHost "socks5h"
    let providerHub := { providerHub with
      accountRelayUrl? := relayUrl?
      onModelLimitsChanged := do
        let fresh ← loadRoutingChainsFromStore store cfg.workingDir
        discard <| publishRoutingChainsUpdate appState fresh (forceBump := false) }
    let remoteSup := { remoteSup with
      providerHub? := some providerHub
      vpnPool? := some vpnPool
      vpnCoordinatorDir := vpnCoordinatorDir
      vpnMeshRelayUrl? := meshRelayUrl? }
    let effRelayConnectHost :=
      if vpnRelayBind == "0.0.0.0" || vpnRelayBind.isEmpty then "127.0.0.1" else vpnRelayBind
    let vpnRelayWsCountsRef ← IO.mkRef (#[] : Array (String × Nat))
    let appState := { appState with
      vpnRelayPort? := vpnRelay?.map (·.port)
      vpnRelayConnectHost := effRelayConnectHost
      vpnRelayWsCountsRef? := some vpnRelayWsCountsRef
      providerHub? := some providerHub
      remoteSup? := some remoteSup }
    let lostTurns ← interruptTurnsLostToRestart store.missionsDb
    if lostTurns > 0 then
      IO.eprintln s!"[sandboxed-sh] {lostTurns} mission turn(s) lost to the restart marked interrupted"
    -- A follow-up recorded just before the restart (a deploy) still gets its turn, once.
    let lostMessages ← recoverMessagesLostToRestart store (some managedStore) cfg.workingDir appState.bootstrapAdminId
      (← coreEpochSec)
    if lostMessages > 0 then
      IO.eprintln s!"[sandboxed-sh] settled {lostMessages} follow-up(s) a restart left unanswered"
    -- Bridge all persisted `appendMissionEvent` rows onto `BroadcastHub` with exact SQLite `seq` (`RUN-05`).
    let unsubSseBridge ← attachSseEventBridge store broadcastHub
    -- Event-driven Core scope teardown listener (`RUN-03`): when a mission transitions to a
    -- terminal/archived state, schedule grace-bounded cleanup of any lingering local process group.
    let unsubScopeListener ← registerMissionEventListener store fun mid _seq evType payloadJson _createdAt => do
      if evType == "mission_status_changed" then
        if let .ok jv := OrbBin.Json.parse payloadJson then
          let stName := (jv.fieldStr? "status").getD ""
          if #["completed", "cancelled", "failed", "not_feasible", "acknowledged"].contains stName then
            let graceSecs := ((← IO.getEnv "SCOPE_TEARDOWN_GRACE_SECS").bind String.toNat?).getD 30
            discard <| IO.asTask (prio := .dedicated) do
              if graceSecs > 0 then IO.sleep (min graceSecs 300 * 1000).toUInt32
              if !(← store.closedRef.get) then
                if let some mr ← getMission? store mid then
                  if #["completed", "cancelled", "failed", "not_feasible", "acknowledged"].contains mr.status then
                    stopObservedRun store warmMgr mid mr.runGeneration mr.status
                    stopCoreMissionScopes store mid mr.runGeneration mr.status
    -- Only the process that owns the port fences receipts a previous process left
    -- open: such a spawn cannot be resumed or safely replayed.
    if let .error e ← ManagedSpawnActions.fenceInterrupted store then
      IO.eprintln s!"[sandboxed-sh] managed spawn action recovery failed: {e}"
    if let .error e ← McpGateway.fenceInterruptedGenericActions store then
      IO.eprintln s!"[sandboxed-sh] generic action recovery failed: {e}"
    -- Install SIGTERM/SIGINT trap so production Core drains gracefully instead of exiting abruptly (`RUN-01`).
    if maxRequests?.isNone then
      OrbBin.PosixExt.installTermTrap
    IO.eprintln s!"[sandboxed-sh] listening on http://{bindHost}:{boundPort} (dev_mode={cfg.devMode})"
    if maxRequests?.isNone then
      OrbCore.MissionDependencies.start store
      startCloudSupervisorLoop cloudHub store (some broadcastHub) cfg.port
      -- Dedicated single-owner telemetry flusher independent of the HTTP accept loop (`RUN-12`).
      discard <| IO.asTask (prio := .dedicated) do
        while !(← store.closedRef.get) do
          IO.sleep 30000
          if (← store.closedRef.get) then break
          try
            let curSec ← coreEpochSec
            discard <| drainTelemetryBatches telemetrySink curSec
          catch e =>
            IO.eprintln s!"[sandboxed-sh] telemetry flush failed: {e}"
      discard <| IO.asTask (prio := .dedicated) do
        -- An error in one pass must never end the scheduler for the life of the process.
        try
          let reattached ← reattachActiveRemoteJobsOnStartup store (some managedStore) (some relayHub) (some broadcastHub) remoteSup cfg.workingDir
          if reattached > 0 then
            IO.eprintln s!"[sandboxed-sh] re-attached {reattached} active remote-node job(s)"
        catch e =>
          IO.eprintln s!"[sandboxed-sh] remote job re-attach failed: {e}"
        while !(← store.closedRef.get) do
           try
             discard <| tickContinuationScheduler store (some managedStore) (some relayHub) (some broadcastHub) remoteSup (some warmMgr) cfg.workingDir (some (launchLocalWakeup appState))
             let nowSec ← coreEpochSec
             discard <| tickLocalHarnessSupervisor appState (formatEpochIso8601Utc nowSec)
             discard <| tickBackgroundShellWatcher appState nowSec
             discard <| reapOrphanedCoreScopes appState nowSec
             discard <| tickRemoteFollowupPump store (some managedStore) (some relayHub) (some broadcastHub) remoteSup cfg.workingDir nowSec
             discard <| tickLocalFollowupPump appState nowSec
           catch e =>
             IO.eprintln s!"[sandboxed-sh] wake-up scheduler pass failed: {e}"
           -- Same column as the `try`: one column less puts the pause after the loop, and the pass
           -- then repeats without a break, holding the missions database mutex (18-30 Nov 2026).
           IO.sleep 2000
      -- A single owner drains persisted handoffs even when the requesting client disconnects.
      discard <| IO.asTask (prio := .dedicated) do
        while !(← store.closedRef.get) do
          try
            tickHandoffs appState (← coreEpochSec)
          catch _ => IO.eprintln "[handoff] worker pass failed"
          IO.sleep 750
      discard <| IO.asTask (prio := .dedicated) (providerUsageUpkeepLoop providerHub store cfg.workingDir)
      discard <| IO.asTask (prio := .dedicated) do
        let rawIntervalMs := ((← IO.getEnv "SANDBOXED_NODE_API_MONITOR_INTERVAL_MS").bind String.toNat?).getD 30000
        let monitorIntervalMs : UInt32 := (Nat.max 500 rawIntervalMs).toUInt32
        while !(← store.closedRef.get) do
          try
            monitorStaticNodeApis store
            discard <| reconcileUncertainRemoteSubmissions store (some managedStore) (some relayHub) (some broadcastHub) remoteSup cfg.workingDir false
          catch e => IO.eprintln s!"[sandboxed-sh] node API health check failed: {e}"
          IO.sleep monitorIntervalMs
      discard <| IO.asTask (prio := .dedicated) do
        let mut lastInventory : UInt64 := 0
        let mut checkedDestroyed : Array String := #[]
        let mut lastSampledMinute : UInt64 := 0
        let mut maintTracker : OrbCore.Maintenance.Tracker := {}
        while !(← store.closedRef.get) do
          let cached ← managedRef.get
          let observedAt ← coreEpochSec
          let (nextMaint, maintReport) ← OrbCore.Maintenance.tick store cfg.workingDir observedAt maintTracker
          maintTracker := nextMaint
          let maintRemoved := (maintReport.fieldNat? "removed").getD 0
          let maintProposed := (maintReport.fieldNat? "would_remove").getD 0
          if maintRemoved > 0 || maintProposed > 0 then
            IO.eprintln s!"[orb-core] workspace maintenance: proposed={maintProposed} removed={maintRemoved} execute={(maintReport.fieldBool? "execute").getD false}"
          -- One compute sample per minute feeds the Resources history.
          if observedAt / 60 != lastSampledMinute then
            lastSampledMinute := observedAt / 60
            if let .error e ← OrbCore.ResourcesAndSystem.sampleComputeRollup store (some managedStore) observedAt then
              IO.eprintln s!"[orb-core] compute sample skipped: {e}"
          if cached.enabled || cached.machines.any (fun m => m.status != "destroyed") then
            match ← ManagedTtl.tick managedStore store cached (resolveManagedProvider store.rootDir) observedAt with
            | .error e => IO.eprintln s!"[orb-core] managed TTL maintenance deferred: {e}"
            | .ok report =>
              let reaped := ((report.fieldArr? "reaped").getD #[]).size
              if reaped > 0 then IO.eprintln s!"[orb-core] verified expiry cleanup for {reaped} managed lease(s)"
          if observedAt ≥ lastInventory + 120 &&
              boatInventoryNeeded cached checkedDestroyed then
            lastInventory := observedAt
            match ← reconcileConfiguredBoatInventory managedStore store.rootDir observedAt with
            | .error e => IO.eprintln s!"[orb-core] Boat inventory reconciliation deferred: {e}"
            | .ok report =>
              let missing := (report.fieldArr? "missing").getD #[]
              let closedRecords := (report.fieldArr? "closed").getD #[]
              checkedDestroyed := cached.machines.filterMap (fun m =>
                if canonicalizeProvider m.provider == "boat" && m.status == "destroyed" &&
                    (missing.contains (.str m.id) || closedRecords.contains (.str m.id)) then some m.id else none)
              let bound := ((report.fieldArr? "backfilled").getD #[]).size
              let stopped := ((report.fieldArr? "stopped").getD #[]).size
              let closed := ((report.fieldArr? "closed").getD #[]).size
              if bound + stopped + closed > 0 then
                IO.eprintln s!"[orb-core] Boat inventory reconciled: {bound} bindings, {stopped} stopped, {closed} closed reservations"
              if let .ok fresh ← loadManagedFleet managedStore cached.enabled cached.boatEnabled
                  cached.dailyCapCents cached.spentTodayCents cached.maxConcurrent then
                managedRef.set fresh
          if let .ok fresh ← loadManagedFleet managedStore cached.enabled cached.boatEnabled
              cached.dailyCapCents cached.spentTodayCents cached.maxConcurrent then
            managedRef.set fresh
          let reapedPriv ← OrbCore.SecretAndApproval.reapPrivilegeLeases store observedAt
          if reapedPriv > 0 then
            IO.eprintln s!"[orb-core] reaped {reapedPriv} privilege lease(s) whose mission or session ended"
          IO.sleep 30000
    let notifySock := ((← IO.getEnv "NOTIFY_SOCKET").getD "").trimAscii.toString
    let simulateWedge := ((← IO.getEnv "SANDBOXED_SH_SIMULATE_WEDGE").getD "") == "1"
    let watchdogUsec := ((← IO.getEnv "WATCHDOG_USEC").bind String.toNat?).getD 0
    let wdIntervalSec : UInt64 :=
      if watchdogUsec > 0 then (max 1 (watchdogUsec / 2000000)).toUInt64 else 15
    if !notifySock.isEmpty then
      discard <| sdNotifyRaw notifySock s!"READY=1\nSTATUS=Listening on {bindHost}:{boundPort}\n"
    let mut lastWatchdogSec : UInt64 := nowBootSec
    let mut served : Nat := 0
    let mut keepServing : Bool := true
    while keepServing && (match maxRequests? with | some lim => decide (served < lim) | none => true) do
      if maxRequests?.isNone && (← OrbBin.PosixExt.pollTermTrap) != 0 then
        keepServing := false
        break
      match ← tcpAcceptPoll listenFd 250 with
      | .error _ =>
        if maxRequests?.isNone then
          let curSec ← coreEpochSec
          if !notifySock.isEmpty && !simulateWedge && curSec ≥ lastWatchdogSec + wdIntervalSec then
            lastWatchdogSec := curSec
            discard <| sdNotifyRaw notifySock "WATCHDOG=1\n"
      | .ok cfd =>
        if maxRequests?.isSome then
          handleClientConn appState cfd false
        else
          discard <| IO.asTask (prio := .dedicated) (handleClientConn appState cfd true)
          if !notifySock.isEmpty && !simulateWedge then
            let curSec ← coreEpochSec
            if curSec ≥ lastWatchdogSec + wdIntervalSec then
              lastWatchdogSec := curSec
              discard <| sdNotifyRaw notifySock "WATCHDOG=1\n"
        served := served + 1
    if !notifySock.isEmpty then
      discard <| sdNotifyRaw notifySock "STOPPING=1\n"
    -- Refuse new connections at once (the proxy answers 502 and clients re-post with the same
    -- key), then let every write already accepted finish: its user_message and its dispatch
    -- land together, never half (2 Dec 2026). The bound stays far below `TimeoutStopSec`.
    discard <| closeFd listenFd
    if maxRequests?.isNone then
      let stillOpen ← awaitInFlightWrites 60000
      if stillOpen > 0 then
        IO.eprintln s!"[sandboxed-sh] {stillOpen} write request(s) still running at shutdown; restart recovery settles them"
    -- Bounded graceful drain of local/warm harnesses and final telemetry flush (`RUN-01`, `RUN-12`).
    let drainedLocal ← drainLocalHarnessRunsOnShutdown appState
    if drainedLocal > 0 then
      IO.eprintln s!"[sandboxed-sh] gracefully drained {drainedLocal} active local harness run(s)"
    discard <| drainTelemetryBatches telemetrySink (← coreEpochSec) 3
    unsubScopeListener
    unsubSseBridge
    stopMacTetherRuntime macTetherRt
    if let some listener := vpnRelay? then listener.stop
    AccountVpnPool.shutdown vpnPool
    closeCoreStore store
    closeManagedComputeStore managedStore
    -- All stores, listeners, tunnels, and telemetry batches are drained and closed.
    -- Exit immediately in daemon mode so Lean's task manager does not block waiting
    -- on sleeping background upkeep loops (30s+ intervals) after SIGTERM (`RUN-01`).
    if maxRequests?.isNone then
      (← IO.getStdout).flush
      (← IO.getStderr).flush
      IO.Process.exit 0
    return 0

end OrbCore.Control
