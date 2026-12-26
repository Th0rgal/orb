/-
  OrbCore.ProviderUsageAndLogin:
  Production AI Provider Hydration, Subscription Rate-Limit Usage, CLIProxy Login,
  AI Usage Summary, Proxy Health/Timing, Model-Routing Health/Test, Antigravity Model Cache,
  and Provider Catalog/Discovery Surface (`0 import Lean`, `0 sorryAx`).

  Covers:
  - Rich `ProviderResponse` hydration merging SQLite `ai_providers` + `.sandboxed-sh/ai_providers.json`
    + `.sandboxed-sh/default_provider.json` + `.sandboxed-sh/provider_backends.json` + CLIProxy auth files
    across `/var/lib/cli-proxy-api`, `$HOME/.cli-proxy-api` (`/root/.cli-proxy-api`), and `{mgmt}/auth-files`
  - `GET /api/ai/providers/usage` & `GET /api/ai/providers/:id/usage` (with `optimize` block & 120s/600s cache)
  - `GET|POST /api/ai/providers/cli-proxy-login`, `GET|DELETE /api/ai/providers/cli-proxy-login/:id`,
    `POST /api/ai/providers/cli-proxy-login/:id/callback`
  - `GET /api/ai/providers/:id`, `POST /api/ai/providers/reorder`, `GET /api/ai/providers/types`,
    `GET /api/ai/providers/for-backend/:backend_id`, `POST /api/ai/providers/:id/{default,health,reset-usage,antigravity/recheck}`,
    `GET /api/ai/providers/:id/auth/methods`
  - `GET /api/ai/usage/summary`, `GET /api/ai/proxy/health`, `GET /api/ai/proxy/timing`
  - `GET /api/model-routing/health`, `POST /api/model-routing/health/:account_id/clear`, `POST /api/model-routing/chains/:id/test`
  - `GET /api/providers/discovery`, `GET /api/providers/catalog`, `GET /api/providers/snapshots`, `POST /api/providers/catalog/refresh`
  - 300s `AntigravityModelsCache` so `/api/providers/antigravity-models` and `/api/providers/backend-models` never block
-/
import OrbCore.ProcessState
import OrbCore.GoogleAiPlanAccounts
import Std.Sync.Mutex
import Orb.ProviderLogin
import Orb.LaunchAdmission
import Orb.HarnessCloudSpec
import OrbCore.NativeCanary
import OrbCore.ProviderCredentialIdentity
import OrbCore.AccountVpnRoutes
import OrbCore.AccountVpnSidecar
import OrbCore.Cyber
import LeanSys.Auth
import LeanSys.Http
import OrbBin.Json
import OrbBin.HarnessProxy
import OrbBin.PosixExt
import OrbBin.Sqlite
import OrbBin.HttpClient
import OrbBin.ClaudeControl
import OrbCore.Store
import OrbCore.Proxy
import OrbCore.ProxyModelRouting
import OrbCore.R7Core
import OrbCore.LegacyHydrate
import OrbCore.AuthSidecar

namespace OrbCore.ProviderUsageAndLogin

open LeanSys.Auth
open LeanSys.Http
open OrbBin.Json
open OrbBin.PosixExt
open OrbBin.Sqlite
open OrbBin.HttpClient
open OrbCore.Store
open OrbCore.Proxy
open OrbCore.ProxyModelRouting
open OrbCore.R7Core
open OrbCore.LegacyHydrate

/-- Caller-visible model overrides configured on provider accounts. Custom routes
    use the provider name understood by directEntry?, rather than the account UUID. -/
def configuredOpenCodeOptions (store : CoreStore) (userId : String) (admin : Bool) : IO (Array JVal) := do
  let prefs ← getUserProviderPrefs store userId
  let mut options : Array JVal := #[]
  for p in ← listAIProviders store do
    if p.enabled && (admin || !p.apiKey.isEmpty) && isUserProviderEnabled prefs p.id then
      let provider := if p.providerType == "custom" then customProviderName p.name else p.providerType
      for cm in p.customModels do
        let mid := cm.id.trimAscii.toString
        if !provider.isEmpty && !mid.isEmpty && customProviderModelAllowed provider p.baseUrl mid then
          let value := s!"{provider}/{mid}"
          unless options.any (fun opt => opt.fieldStr? "value" == some value) do
            let label := (cm.name?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)).getD mid
            options := options.push (.obj #[("value", .str value), ("label", .str s!"{p.name} — {label}")])
  return options

/-! ## Runtime Caches (`ProviderRuntimeHub`) -/

structure CachedUsageEntry where
  providerId     : String
  fetchedSec     : UInt64
  fetchedIso     : String
  payload        : JVal
  refreshing     : Bool := false
  /-- Epoch of the most recent refresh attempt (including transient failures that retained last-good). -/
  lastAttemptSec : UInt64 := 0
  /-- Epoch / ISO timestamp of the last verified non-error upstream observation (`PROV06`). -/
  lastSuccessSec? : Option UInt64 := none
  lastSuccessIso? : Option String := none
  /-- Sanitized transient error from the latest failed refresh when last-good data is retained (`PROV06`). -/
  lastError?     : Option String := none
  lastErrorIso?  : Option String := none
  deriving Repr, Inhabited

structure CliLoginSession where
  sessionId     : String
  providerSlug  : String
  authFileType  : String
  targetProvId? : Option String
  stateToken    : String
  authUrl       : String
  flow          : String
  createdSec    : UInt64
  beforeFiles   : Array (String × UInt64)
  routedFile? : Option String := none
  routeGeneration : Nat := 0
  completionStartedSec? : Option UInt64 := none
  status        : String := "pending"
  message?      : Option String := none
  /-- Caller who started the login; only they (or an admin) may poll, call back or cancel it. -/
  userId        : String := ""
  /-- True when the sign-in was initiated for Daybreak hardware-key (YubiKey) authentication. -/
  hardwareKey   : Bool := false
  /-- True when an admin also requested marking the resulting OpenAI account as Daybreak. -/
  markDaybreak  : Bool := false
  deriving Repr, Inhabited

/-- Ensure an OAuth authorization URL carries `prompt=login` so OpenAI performs a fresh
    interactive login (triggering hardware-key / YubiKey MFA) instead of silently reusing an
    existing non-hardware-key browser session. Preserves all other query parameters and fragments. -/
def ensureOAuthPromptLogin (url : String) : String :=
  let (baseAndQuery, frag) :=
    match url.splitOn "#" with
    | b :: f :: rest => (b, "#" ++ "#".intercalate (f :: rest))
    | _ => (url, "")
  match baseAndQuery.splitOn "?" with
  | [base] => s!"{base}?prompt=login{frag}"
  | base :: qs => Id.run do
    let query := "?".intercalate qs
    let parts := query.splitOn "&" |>.filter (!·.isEmpty)
    let mut replaced := false
    let mut out : List String := []
    for p in parts do
      let key := (p.splitOn "=").headD ""
      if key == "prompt" then
        if !replaced then
          out := out ++ ["prompt=login"]
          replaced := true
      else
        out := out ++ [p]
    if !replaced then
      out := out ++ ["prompt=login"]
    let joined := "&".intercalate out
    return s!"{base}?{joined}{frag}"
  | [] => url

private structure NativeCatalogRead where
  account : String
  credentialHash : String
  routeRevision : Nat
  started : UInt64
  result : Task (Except IO.Error (Array (String × String)))

private structure VibeLogin where
  id : String
  owner : String
  target : String
  process : String
  pollUrl : String
  verifier : String
  expires : UInt64
  busy : Bool := false
  status : String := "pending"

structure ProviderHubState where
  agyModelsCache? : Option (UInt64 × Array (String × String)) := none
  memberAgyCatalogs : Array NativeCatalogRead := #[]
  usageEntries    : Array CachedUsageEntry := #[]
  usageGenerations : Array (String × Nat) := #[]
  refreshingProviderIds : Array String := #[]
  inFlightUsageTasks : Array (String × Nat × Task (Except IO.Error (JVal × CachedUsageEntry × UInt64))) := #[]
  loginSessions   : Array CliLoginSession := #[]
  catalogRefreshedSec : UInt64 := 0
  discoveryRefreshing : Bool := false
  /-- Active Antigravity turns `(missionId, accountId, expiresAtSec)` for priority-order waterfilling. -/
  antigravityActiveTurns : Array (String × String × UInt64 × String) := #[]
  /-- Recent per-mission Antigravity account affinity `(missionId, accountId)` to preserve prompt cache. -/
  antigravityMissionAffinity : Array (String × String) := #[]

/-- JSON HTTP transport of the vendor usage adapters, in the shape of `sendJsonRequest`
    (method, url, bearer, body, extra headers, timeout ms, response byte cap). Production passes
    `liveUsageHttp`; tests replay recorded vendor responses through the same adapter code. -/
abbrev UsageHttp :=
  String → String → Option String → Option JVal → Array (String × String) → UInt32 → Nat →
    IO (Except String (Nat × String × Option JVal))

/-- The production transport. -/
def liveUsageHttp : UsageHttp :=
  fun method url bearer body headers timeoutMs maxBytes =>
    sendJsonRequest method url bearer body headers timeoutMs maxBytes

/-- Raw HTTP transport hook (`method, url, headers, body, timeoutMs, maxBytes`) used by
    header-probing usage adapters and legacy OAuth token renewal. Tests may replace it. -/
abbrev RawUsageHttp :=
  String → String → Array (String × String) → ByteArray → UInt32 → Nat →
    IO (Except String OrbNetLeaf.TlsHttp.HttpsResponse)

structure ProviderRuntimeHub where
  mu : Std.Mutex ProviderHubState
  vibeLogins : Std.Mutex (Array VibeLogin)
  legacyClearFence : Std.Mutex LegacyClearFenceState
  /-- Serialize load snapshot and reservation, never usage HTTP. -/
  antigravityAdmissionMu : Std.Mutex Unit
  /-- Serializes legacy Core-owned Anthropic OAuth refreshes (`PROV10`). -/
  anthropicRefreshMu : Std.Mutex Unit
  /-- Per-account generation-fenced `AuthSidecar` rotation handles (`PROV10`). -/
  anthropicRotations : IO.Ref (Array (String × OrbCore.AuthSidecar.AuthRotationHandle))
  usageProbe? : Option (String → IO JVal) := none
  onModelLimitsChanged : IO Unit := pure ()
  resolveTransport? : Option (String → String → ResolveTransport) := none
  accountRelayUrl? : Option (String → String → Option String) := none
  /-- Vendor JSON transport of the usage adapters. Only tests replace it. -/
  usageHttp : UsageHttp := liveUsageHttp
  /-- Optional raw HTTP transport override for Anthropic probes & legacy OAuth renewal tests. -/
  rawUsageHttp? : Option RawUsageHttp := none
  /-- Optional Cloud Code relay upstream override (`path, headers, body, socksPort?`) for hermetic native gateway tests. -/
  nativeAntigravityHttp? :
    Option (String → Array (String × String) → ByteArray → Option UInt16 → IO (Except String OrbNetLeaf.TlsHttp.HttpsResponse)) := none
  /-- Live proxy health tracker, used to reactivate subscription-parked accounts (e.g. Kimi) once usage reads active again. -/
  healthTracker? : Option ProviderHealthTracker := none
  /-- Live proxy account cooldown store, used to auto-clear stale quota cooldowns when live usage proves reset. -/
  proxyCooldownsRef? : Option (IO.Ref (Array AccountCooldown)) := none

def newProviderRuntimeHub : IO ProviderRuntimeHub := do
  let mu ← Std.Mutex.new ({} : ProviderHubState)
  let legacyClearFence ← Std.Mutex.new ({} : LegacyClearFenceState)
  let antigravityAdmissionMu ← Std.Mutex.new ()
  let anthropicRefreshMu ← Std.Mutex.new ()
  let anthropicRotations ← IO.mkRef (#[] : Array (String × OrbCore.AuthSidecar.AuthRotationHandle))
  let vibeLogins ← Std.Mutex.new (#[] : Array VibeLogin)
  return { mu, vibeLogins, legacyClearFence, antigravityAdmissionMu, anthropicRefreshMu, anthropicRotations }

/-- The soft-cap snapshot and reservation have one serial order across
client grants, Core and node launches. Do not hold this while probing usage. -/
def withAntigravityAdmission {α : Type} (hub? : Option ProviderRuntimeHub)
    (action : IO α) : IO α :=
  match hub? with
  | none => action
  | some hub => hub.antigravityAdmissionMu.atomically do liftM action

/-- Record an active Antigravity turn for `missionId` on `accountId` (with bounded TTL so leaked
    client turns auto-expire) and update the mission's sticky account affinity. -/
def recordAntigravityTurnStart (hub? : Option ProviderRuntimeHub) (missionId accountId : String)
    (nowSec : UInt64) (ttlSec : UInt64 := 1800) (attempt : String := "") : IO Unit := do
  let mid := missionId.trimAscii.toString
  let aid := accountId.trimAscii.toString
  if mid.isEmpty || aid.isEmpty then return
  let some hub := hub? | return
  let exp := nowSec + ttlSec
  hub.mu.atomically do
    let st ← get
    let live := st.antigravityActiveTurns.filter fun (m, _, e, _) => m != mid && e > nowSec
    let aff0 := st.antigravityMissionAffinity.filter fun (m, _) => m != mid
    let aff := (if aff0.size ≥ 256 then aff0.extract (aff0.size - 255) aff0.size else aff0).push (mid, aid)
    set { st with antigravityActiveTurns := live.push (mid, aid, exp, attempt), antigravityMissionAffinity := aff }

/-- Release `missionId`'s active Antigravity turn slot (keeping its affinity for the next turn). -/
def clearAntigravityTurn (hub? : Option ProviderRuntimeHub) (missionId : String) (attempt : String := "") : IO Unit := do
  let mid := missionId.trimAscii.toString
  if mid.isEmpty then return
  let some hub := hub? | return
  hub.mu.atomically do
    let st ← get
    let live := st.antigravityActiveTurns.filter fun (m, _, _, key) => m != mid || key != attempt
    set { st with antigravityActiveTurns := live }

/-- Snapshot current in-flight turn counts per Antigravity account (excluding `excludeMissionId` so
    a mission's own previous slot never blocks sticky affinity) and the mission's preferred account. -/
def snapshotAntigravityLoad (hub? : Option ProviderRuntimeHub) (nowSec : UInt64)
    (excludeMissionId : String := "") : IO ((String → Nat) × Option String) := do
  let some hub := hub? | return (fun _ => 0, none)
  let mid := excludeMissionId.trimAscii.toString
  let (turns, pref?) ← hub.mu.atomically do
    let st ← get
    let live := st.antigravityActiveTurns.filter fun (_, _, e, _) => e > nowSec
    if live.size != st.antigravityActiveTurns.size then
      set { st with antigravityActiveTurns := live }
    let pref? := if mid.isEmpty then none
      else (st.antigravityMissionAffinity.find? fun (m, _) => m == mid).map Prod.snd
    return (live, pref?)
  let loadFn : String → Nat := fun aid =>
    turns.foldl (fun n (m, a, _, _) => if a == aid && (mid.isEmpty || m != mid) then n + 1 else n) 0
  return (loadFn, pref?)

/-! ## Shared Helpers -/

private def execParamStmt (db : SqliteDb) (sql : String) (params : Array String) : IO (Except String Unit) := do
  match ← execParamQuery db sql params with
  | .ok _ => return .ok ()
  | .error e => return .error e

private def jsonResp (status : Nat) (jv : JVal) : Nat × String × ByteArray :=
  (status, "application/json", (renderCompact jv).toUTF8)

private def jsonErr (status : Nat) (msg : String) : Nat × String × ByteArray :=
  (status, "application/json", (renderCompact (.obj #[("error", .str msg), ("message", .str msg)])).toUTF8)

private def parseQueryMap (rawTarget : String) : Array (String × String) := Id.run do
  let qStr :=
    match rawTarget.splitOn "?" with
    | _ :: qs => String.intercalate "?" qs
    | [] => ""
  if qStr.isEmpty then return #[]
  let mut out : Array (String × String) := #[]
  for pair in qStr.splitOn "&" do
    if !pair.isEmpty then
      match pair.splitOn "=" with
      | [] => pure ()
      | [k] => out := out.push ((percentDecodeStrict k).getD k, "")
      | k :: vs =>
        let rawV := String.intercalate "=" vs
        out := out.push ((percentDecodeStrict k).getD k, (percentDecodeStrict rawV).getD rawV)
  return out

private def qParam? (qMap : Array (String × String)) (key : String) : Option String :=
  (qMap.find? (fun (k, _) => k == key)).map Prod.snd

private def isHermeticTestMode : IO Bool := do
  match ← IO.getEnv "ORB_HERMETIC_TEST" with
  | some v =>
    let tv := v.trimAscii.toString.toLower
    return tv == "1" || tv == "true" || tv == "yes"
  | none => return false

/-- Sidecar base URL used by hermetic tests that set no `CLI_PROXY_API_BASE_URL`: a closed loopback port. -/
def hermeticCliProxyBaseUrl : String := "http://127.0.0.1:1"

/-- A setting of this Core instance: its own process environment, trimmed, `none` when unset or
    empty. Never an env file: systemd already loads this instance's files (`core.env` plus
    `prod.env` or `dev.env`), and the legacy `/etc/open_agent/open_agent.env` belongs to prod.
    Reading it handed dev prod's router URL on 30 Nov 2026 (401 for every node turn). -/
def lookupInstanceEnv? (key : String) : IO (Option String) := do
  match ← IO.getEnv key with
  | some v =>
    let tv := v.trimAscii.toString
    return if tv.isEmpty then none else some tv
  | none => return none

/-! ## Cached Antigravity Models (`300s` TTL) -/

def getCachedAntigravityModels (hub : ProviderRuntimeHub) (force : Bool := false) : IO (Array (String × String)) := do
  let nowSec ← nowEpoch
  if !force then
    let hit? ← hub.mu.atomically do
      let st ← get
      match st.agyModelsCache? with
      | some (ts, pairs) => if nowSec ≤ ts + 300 then return some pairs else return none
      | none => return none
    if let some pairs := hit? then
      return pairs
  let pairs ← match ← OrbBin.ClaudeControl.resolveHarnessBinary? "agy" none with
    | none => pure #[]
    | some binPath =>
      match ← OrbBin.ClaudeControl.probeAntigravityModels binPath with
      | .ok ps => pure ps
      | .error _ => pure #[]
  hub.mu.atomically do
    let st ← get
    set { st with agyModelsCache? := some (nowSec, pairs) }
  return pairs

/-! ## CLIProxyAPI Discovery (Scanning BOTH `/var/lib/cli-proxy-api` AND `$HOME/.cli-proxy-api` / `/root/.cli-proxy-api`) -/

def resolveCliProxyBaseUrl : IO String := do
  for k in #["CLAUDE_CODE_PROXY_BASE_URL", "CLI_PROXY_API_BASE_URL", "CLIPROXY_API_BASE_URL", "CLIPROXY_BASE_URL"] do
    if let some v ← lookupInstanceEnv? k then
      let stripped := if v.endsWith "/v1" then (v.dropEnd 3).toString else if v.endsWith "/v1/" then (v.dropEnd 4).toString else v
      return stripped
  -- In hermetic tests the default must never reach a real sidecar. `orb-deploy` runs the suite on
  -- the production host, where CLIProxyAPI listens on 8317: fixture management keys sent there
  -- earned 401s, and after five of them the sidecar banned 127.0.0.1, locking production Core out of
  -- logins and auth-file management for 30 minutes. Port 1 refuses at once, like a host with no sidecar.
  if ← isHermeticTestMode then
    return hermeticCliProxyBaseUrl
  return "http://127.0.0.1:8317"

def resolveCliProxyMgmtKey? : IO (Option String) :=
  lookupInstanceEnv? "CLI_PROXY_MANAGEMENT_KEY"

def candidateCliProxyAuthDirs : IO (Array String) := do
  if let some explicitEnvDir ← lookupInstanceEnv? "CLI_PROXY_AUTH_DIR" then
    return #[explicitEnvDir]
  let mut dirs : Array String := #[]
  if ← isHermeticTestMode then
    return dirs
  if !dirs.contains "/var/lib/cli-proxy-api" then
    dirs := dirs.push "/var/lib/cli-proxy-api"
  let homeDir := (← IO.getEnv "HOME").getD "/root"
  let homeAuth := s!"{homeDir}/.cli-proxy-api"
  if !dirs.contains homeAuth then
    dirs := dirs.push homeAuth
  if !dirs.contains "/root/.cli-proxy-api" then
    dirs := dirs.push "/root/.cli-proxy-api"
  return dirs

def scanCliProxyAuthFiles : IO (Array CliAuthFileInfo) := do
  let dirs ← candidateCliProxyAuthDirs
  let mut out : Array CliAuthFileInfo := #[]
  let mut seenNames : Array String := #[]
  for d in dirs do
    let dfp := System.FilePath.mk d
    if (← dfp.pathExists) && (← dfp.isDir) then
      if let .ok entries ← dfp.readDir.toBaseIO then
        for e in entries do
          if e.fileName.endsWith ".json" && !seenNames.contains e.fileName then
            if let some raw ← (try some <$> IO.FS.readFile e.path catch _ => pure none) then
              if let .ok jv := OrbBin.Json.parse raw then
                let st ← statIdentity e.path.toString false
                let fType := ((jv.fieldStr? "type").getD "").trimAscii.toString.toLower
                let inferredType :=
                  if !fType.isEmpty then fType
                  else if e.fileName.startsWith "antigravity-" then "antigravity"
                  else if e.fileName.startsWith "codex-" then "codex"
                  else if e.fileName.startsWith "claude-" then "claude"
                  else if e.fileName.startsWith "kimi-" then "kimi"
                  else if e.fileName.startsWith "meta-" then "meta"
                  else if e.fileName.startsWith "xai-" then "xai"
                  else ""
                let email := ((jv.fieldStr? "email").orElse (fun _ => jv.fieldStr? "account_email") |>.getD "").trimAscii.toString
                let tok := ((jv.fieldStr? "access_token").orElse (fun _ => jv.fieldStr? "token") |>.getD "").trimAscii.toString
                let acctId := ((jv.fieldStr? "account_id").getD "").trimAscii.toString
                let sandboxedId := ((jv.fieldStr? "sandboxed_provider_id").getD "").trimAscii.toString
                let pfx := ((jv.fieldStr? "prefix").getD "").trimAscii.toString
                let dis := (jv.fieldBool? "disabled").getD false
                let deviceTok := if inferredType == "meta" then ((jv.fieldStr? "dca_token").getD "").trimAscii.toString else ""
                seenNames := seenNames.push e.fileName
                out := out.push {
                  fileName := e.fileName
                  fullPath := e.path.toString
                  authType := inferredType
                  email := email
                  accessToken := tok
                  accountId := acctId
                  prefixId := pfx
                  disabled := dis
                  mtimeSec := st.mtime
                  nativeOnly := inferredType == "antigravity" &&
                    ((AccountVpnSidecar.credentialModelExclusions? jv).map (·.contains "*")).getD true
                  fingerprint := hash raw
                  deviceToken := deviceTok
                  sandboxedProviderId := sandboxedId
                }
  return out

/-! ## Built-in Provider Metadata & Rich `ProviderResponse` Hydration -/

structure ProviderTypeMeta where
  id        : String
  name      : String
  usesOAuth : Bool
  envVar?   : Option String

def allProviderTypes : Array ProviderTypeMeta := #[
  { id := "anthropic", name := "Anthropic", usesOAuth := true, envVar? := some "ANTHROPIC_API_KEY" },
  { id := "openai", name := "OpenAI", usesOAuth := true, envVar? := some "OPENAI_API_KEY" },
  { id := "google", name := "Google AI", usesOAuth := true, envVar? := some "GOOGLE_GENERATIVE_AI_API_KEY" },
  { id := "open-router", name := "OpenRouter", usesOAuth := false, envVar? := some "OPENROUTER_API_KEY" },
  { id := "infistar", name := "Infistar", usesOAuth := false, envVar? := some "INFISTAR_API_KEY" },
  { id := "xai", name := "xAI (Grok)", usesOAuth := true, envVar? := some "XAI_API_KEY" },
  { id := "kimi", name := "Kimi", usesOAuth := true, envVar? := some "KIMI_API_KEY" },
  { id := "antigravity", name := "Antigravity", usesOAuth := true, envVar? := none },
  { id := "muse-code", name := "Muse Code", usesOAuth := true, envVar? := some "META_API_KEY" },
  { id := "mistral", name := "Mistral", usesOAuth := false, envVar? := some "MISTRAL_API_KEY" },
  { id := "zai", name := "Z.ai (GLM)", usesOAuth := false, envVar? := some "ZAI_API_KEY" },
  { id := "minimax", name := "MiniMax", usesOAuth := false, envVar? := some "MINIMAX_API_KEY" },
  { id := "cerebras", name := "Cerebras", usesOAuth := false, envVar? := some "CEREBRAS_API_KEY" },
  { id := "groq", name := "Groq", usesOAuth := false, envVar? := some "GROQ_API_KEY" },
  { id := "deepseek", name := "DeepSeek", usesOAuth := false, envVar? := some "DEEPSEEK_API_KEY" },
  { id := "together", name := "Together AI", usesOAuth := false, envVar? := some "TOGETHER_API_KEY" },
  { id := "perplexity", name := "Perplexity", usesOAuth := false, envVar? := some "PERPLEXITY_API_KEY" },
  { id := "cohere", name := "Cohere", usesOAuth := false, envVar? := some "COHERE_API_KEY" },
  { id := "github-copilot", name := "GitHub Copilot", usesOAuth := true, envVar? := some "GITHUB_TOKEN" },
  { id := "amp", name := "Sourcegraph Amp", usesOAuth := false, envVar? := some "AMP_API_KEY" },
  { id := "custom", name := "Custom (OpenAI-compatible)", usesOAuth := false, envVar? := none }
]

def lookupProviderMeta (pType : String) : ProviderTypeMeta :=
  let low := pType.trimAscii.toString.toLower
  (allProviderTypes.find? (fun m => m.id == low)).getD
    { id := low, name := pType, usesOAuth := false, envVar? := none }

def readDataJsonFile (workingDir storeRoot relName : String) : IO JVal := do
  let cands := #[
    s!"{workingDir}/.sandboxed-sh/{relName}",
    s!"{storeRoot}/{relName}"
  ]
  for p in cands do
    let fp := System.FilePath.mk p
    if (← fp.pathExists) then
      if let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) then
        if let .ok jv := OrbBin.Json.parse raw then
          return jv
  return .null

private def writeDataJsonFile (workingDir storeRoot relName : String) (jv : JVal) : IO Unit := do
  let dir := if (← (System.FilePath.mk s!"{workingDir}/.sandboxed-sh").pathExists) then
    s!"{workingDir}/.sandboxed-sh"
  else
    storeRoot
  let _ ← writeAtomicPrivate0600 (System.FilePath.mk s!"{dir}/{relName}") ((renderPretty jv) ++ "\n").toUTF8


/-- Remove a deleted provider ID from any legacy `ai_providers.json` file so
    `loadHydratedProviders` does not resurrect a deleted provider on the next read.
    Serialized via `legacyAiProvidersJsonMu` to prevent lost updates under concurrent deletes. -/
def removeLegacyAIProviderJson (workingDir storeRoot pid : String) : IO Unit := do
  let target := pid.trimAscii.toString
  if target.isEmpty then return
  legacyAiProvidersJsonMu.atomically do
    let cands := #[
      s!"{workingDir}/.sandboxed-sh/ai_providers.json",
      s!"{storeRoot}/ai_providers.json"
    ]
    let matchesId (item : JVal) : Bool :=
      ((item.fieldStr? "id").getD "").trimAscii.toString == target
    for p in cands do
      let fp := System.FilePath.mk p
      if ← fp.pathExists then
        if let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) then
          if let .ok jv := OrbBin.Json.parse raw then
            let pruned? : Option JVal :=
              match jv with
              | .arr xs =>
                let ys := xs.filter (!matchesId ·)
                if ys.size < xs.size then some (.arr ys) else none
              | .obj kvs => Id.run do
                let mut changed := false
                let mut next : Array (String × JVal) := #[]
                for (k, v) in kvs do
                  if k == "providers" || k == "items" then
                    match v with
                    | .arr xs =>
                      let ys := xs.filter (!matchesId ·)
                      if ys.size < xs.size then
                        changed := true
                        next := next.push (k, .arr ys)
                      else
                        next := next.push (k, v)
                    | _ => next := next.push (k, v)
                  else
                    next := next.push (k, v)
                if changed then some (.obj next) else none
              | _ => none
            if let some outJv := pruned? then
              let _ ← writeAtomicPrivate0600 fp ((renderPretty outJv) ++ "\n").toUTF8

structure HydratedProvider where
  mistralSubscription : Bool := false
  mistralCookie : String := ""
  id              : String
  name            : String
  providerType    : String
  googleProjectId : String
  baseUrl         : String
  apiKey          : String
  hasApiKey       : Bool
  hasOAuth        : Bool
  oauthToken      : String
  oauthFile       : String
  nativeOnly      : Bool := false
  /-- A credential matched to this account independently of legacy display fallbacks. -/
  boundOauthFile  : String := ""
  accountEmail    : String
  enabled         : Bool
  isDefault       : Bool
  priority        : Nat
  useForBackends  : Array String
  customModels    : Array JVal
  rpmLimit?       : Option UInt32
  maxConcurrency? : Option UInt32
  reserveOnly     : Bool := false
  createdAt       : String
  updatedAt       : String
  /-- User who added the account (`''` for operator/legacy rows). -/
  createdByUserId : String := ""
  modelPrefix : String := ""
  /-- Muse Code device credential (`dca_token` in the CLIProxyAPI auth file). The vendor quota
      endpoint accepts this credential, not the minted `access_token`. Never rendered. -/
  deviceToken     : String := ""
  /-- Legacy Core-owned OAuth refresh token (`ai_providers.json` `oauth.refresh_token` when not a
      `.json` filename). Used only by owner-scoped legacy Anthropic renewal (`PROV10`). Never rendered. -/
  oauthRefreshToken : String := ""
  /-- Legacy Core-owned OAuth access-token expiry in Unix milliseconds (`PROV10`). Never rendered. -/
  oauthExpiresAtMs? : Option UInt64 := none
  /-- True iff the live OAuth credential came from a CLIProxyAPI auth file (`PROV10`). -/
  oauthFromSidecar  : Bool := false
  /-- Persisted SHA-256 fingerprint of a permanently rejected legacy refresh token (`PROV10`). -/
  rejectedRefreshFingerprint : String := ""
  deriving Repr, Inhabited

/-- Parse an OAuth `expires_at` JSON value (Unix seconds, Unix milliseconds, or RFC3339 string) into Unix ms. -/
def parseOAuthExpiresAtMs? (v? : Option JVal) : Option UInt64 :=
  match v? with
  | some (.num raw) =>
    let clean := ((raw.trimAscii.toString).splitOn ".").headD ""
    if clean.startsWith "-" then some 0
    else clean.toNat?.map fun n => if n < 100000000000 then (n * 1000).toUInt64 else n.toUInt64
  | some (.str s) =>
    let t := s.trimAscii.toString
    match t.toNat? with
    | some n => some (if n < 100000000000 then (n * 1000).toUInt64 else n.toUInt64)
    | none => (parseIso8601EpochU64? t).map (· * 1000)
  | _ => none

/-- Muse Code device credential of a row: the matched CLIProxyAPI file's `dca_token`, else the
    legacy `oauth.refresh_token` when that holds a token and not an auth-file name. Empty for
    every other provider type, so no other adapter can pick it up. -/
private def museDeviceToken (providerType : String) (matchedAuth? : Option CliAuthFileInfo)
    (legacyRefresh : String) : String :=
  if providerType.toLower != "muse-code" then ""
  else
    let fromFile := (matchedAuth?.map (·.deviceToken)).getD ""
    let legacy := legacyRefresh.trimAscii.toString
    if !fromFile.isEmpty then fromFile
    else if !legacy.isEmpty && !legacy.endsWith ".json" then legacy
    else ""

/-- True when a CLIProxyAPI sidecar auth file is already represented by an existing
    hydrated provider row (same file, same row id, same non-empty email for the same
    operator provider type, or an operator `kimi` DB row when the auth file has no
    email/prefix). Applies to both enabled and disabled files so toggling or re-authenticating
    a Core row never spawns a duplicate `cliproxyapi:*` ghost row, while preserving
    multi-account email-less sidecar fixtures (e.g. multiple Antigravity files). -/
def sidecarAuthFileDuplicated (out : Array HydratedProvider) (pType : String) (af : CliAuthFileInfo) : Bool :=
  let afEmail := af.email.trimAscii.toString.toLower
  out.any fun hp =>
    hp.oauthFile == af.fileName ||
    (hp.providerType == pType && (
      authFileMatchesRowId af hp.id false ||
      (hp.createdByUserId.isEmpty && !afEmail.isEmpty &&
        hp.accountEmail.trimAscii.toString.toLower == afEmail) ||
      (pType == "kimi" && !hp.id.startsWith "cliproxyapi:" && hp.createdByUserId.isEmpty &&
        afEmail.isEmpty && af.prefixId.isEmpty && hp.hasOAuth &&
        hp.accountEmail.trimAscii.toString.isEmpty)))

def loadHydratedProviders (store : CoreStore) (workingDir : String)
    (includeDisabledForAll : Bool := false) : IO (Array HydratedProvider) := do
  let key32? ← loadPrivateKeyBytes? workingDir store.rootDir
  let dbProvs ← listAIProviders store
  let rawLegacy ← readDataJsonFile workingDir store.rootDir "ai_providers.json"
  let legacyJv ← decryptJsonTree key32? rawLegacy
  let legacyArr : Array JVal :=
    match legacyJv with
    | .arr xs => xs
    | .obj _ => (legacyJv.fieldArr? "providers").orElse (fun _ => legacyJv.fieldArr? "items") |>.getD #[]
    | _ => #[]
  let defJv ← readDataJsonFile workingDir store.rootDir "default_provider.json"
  let defaultId := (defJv.fieldStr? "default_provider_id").getD ""
  let backendsJv ← readDataJsonFile workingDir store.rootDir "provider_backends.json"
  let orderJv ← readDataJsonFile workingDir store.rootDir "provider_order.json"
  let dbSortOrders : Array (String × String × Nat) ←
    match ← execParamQuery store.missionsDb "SELECT id, provider_type, COALESCE(sort_order, 0) FROM ai_providers;" #[] with
    | .ok rows => pure ((rows.extract 1 rows.size).filterMap fun r =>
        match r[0]?, r[1]? with
        | some id, some pt => some (id, pt, (r[2]?.bind String.toNat?).getD 0)
        | _, _ => none)
    | .error _ => pure #[]
  let authFiles ← scanCliProxyAuthFiles
  let uniquePrefix := fun (file : CliAuthFileInfo) =>
    if !file.prefixId.isEmpty && !file.prefixId.contains '/' &&
        (authFiles.filter (fun f => f.prefixId == file.prefixId)).size == 1 then file.prefixId else ""
  let maxOrderJvForType (pType : String) : Option Nat := Id.run do
    let mut best : Option Nat := none
    let bump (cand : Option Nat) (cur : Option Nat) : Option Nat :=
      match cand, cur with
      | some v, some b => some (max v b)
      | some v, none => some v
      | none, b => b
    for p in dbProvs do
      if p.providerType == pType then best := bump (orderJv.fieldNat? p.id) best
    for leg in legacyArr do
      let lid := ((leg.fieldStr? "id").getD "").trimAscii.toString
      let lt := ((leg.fieldStr? "provider_type").getD "custom").trimAscii.toString
      if !lid.isEmpty && lt == pType then best := bump (orderJv.fieldNat? lid) best
    for af in authFiles do
      let afType := authTypeToProviderType af.authType
      if afType == pType then
        best := bump (orderJv.fieldNat? (fileAccountId afType af.fileName)) best
        if !af.prefixId.isEmpty then best := bump (orderJv.fieldNat? af.prefixId) best
    return best
  let maxDbSortOrderForType (pType : String) : Option Nat := Id.run do
    let mut best : Option Nat := none
    for (_, pt, so) in dbSortOrders do
      if pt == pType then
        best := match best with | some b => some (max b so) | none => some so
    return best
  let savedOrderFor (id pType : String) (fallback : Nat) : Nat :=
    match orderJv.fieldNat? id with
    | some p => p
    | none =>
      let hasPositiveDb := dbSortOrders.any (fun (_, pt, so) => pt == pType && so > 0)
      match dbSortOrders.find? (fun (rid, _, _) => rid == id) with
      | some (_, _, dbSo) =>
        match maxOrderJvForType pType with
        | some mJv => mJv + 1 + dbSo
        | none => if hasPositiveDb then dbSo else fallback
      | none =>
        match maxOrderJvForType pType, (if hasPositiveDb then maxDbSortOrderForType pType else none) with
        | some mJv, some mDb => mJv + 1 + mDb + 1 + fallback
        | some mJv, none => mJv + 1 + fallback
        | none, some mDb => mDb + 1 + fallback
        | none, none => fallback

  let nowIso := formatEpochIso8601Utc (← nowEpoch)
  -- Accounts added by a member never inherit the operator's credentials: no instance env-key
  -- fallback and no CLIProxy auth file joined by provider type or email, only by exact row id.
  let memberIds : Array String ← match ← execParamQuery store.missionsDb "SELECT id FROM users WHERE role='member';" #[] with
    | .ok rows => pure ((rows.extract 1 rows.size).filterMap (·[0]?))
    | .error _ => pure #[]

  -- Collect auth files strictly claimed by any configured DB or legacy row (tagged with
  -- claiming row id) so stale fallbacks, member rows, and unverified stale admin rows can
  -- never steal another row's verified credential (`PROV09`).
  let isStrongFileClaim (rowId email : String) (f : CliAuthFileInfo) : Bool :=
    let orbPfx := if f.authType.isEmpty then "" else s!"orb-{f.authType}-{rowId.replace "-" ""}"
    (!email.isEmpty && !f.email.isEmpty && email.toLower == f.email.toLower) ||
    (!f.sandboxedProviderId.isEmpty && f.sandboxedProviderId == rowId) ||
    (!orbPfx.isEmpty && f.prefixId == orbPfx) ||
    (isUuidLike rowId && f.prefixId == rowId) ||
    (!f.authType.isEmpty && f.fileName == s!"{f.authType}-sandboxed-{rowId}.json")
  let mut strictClaimedFiles : Array (String × String) := #[]
  let mut strongClaimedFiles : Array (String × String) := #[]
  let mut dbIds : Array String := #[]
  for p in dbProvs do
    dbIds := dbIds.push p.id
    let memberAdded := !p.createdByUserId.isEmpty && memberIds.contains p.createdByUserId
    let leg? := if memberAdded then none else legacyArr.find? (fun j => (j.fieldStr? "id") == some p.id)
    let legEmail := if !p.accountEmail.trimAscii.isEmpty then p.accountEmail.trimAscii.toString else (leg?.bind (fun j => j.fieldStr? "account_email")).getD ""
    let legOauthObj? := leg?.bind (fun j => j.field? "oauth")
    let legRefreshFile := (legOauthObj?.bind (fun o => o.fieldStr? "refresh_token")).getD ""
    let legAuthFile := if !p.cliProxyAuthFile.trimAscii.isEmpty then p.cliProxyAuthFile.trimAscii.toString else (leg?.bind (fun j => (j.fieldStr? "cli_proxy_auth_file").orElse (fun _ => j.fieldStr? "auth_file"))).getD ""
    let legSandboxedId := (leg?.bind (fun j => (j.fieldStr? "sandboxed_provider_id").orElse (fun _ => j.fieldStr? "account_id"))).getD ""
    let allTyped := authFiles.filter (fun f => providerTypeMatchesAuthType p.providerType f.authType)
    let typed := allTyped.filter (fun f => !f.disabled)
    let b? := (matchCredential? typed p.id memberAdded legAuthFile legRefreshFile legSandboxedId legEmail false)
      |>.orElse fun _ =>
        if p.enabled && !includeDisabledForAll then none
        else matchCredential? allTyped p.id memberAdded legAuthFile legRefreshFile legSandboxedId legEmail false
    if let some f := b? then
      if !strictClaimedFiles.any (fun (oid, fn) => oid == p.id && fn == f.fileName) then
        strictClaimedFiles := strictClaimedFiles.push (p.id, f.fileName)
      if isStrongFileClaim p.id legEmail f && !strongClaimedFiles.any (fun (oid, fn) => oid == p.id && fn == f.fileName) then
        strongClaimedFiles := strongClaimedFiles.push (p.id, f.fileName)
  let legacyOnlyArr := legacyArr.filter fun leg =>
    let lid := ((leg.fieldStr? "id").getD "").trimAscii.toString
    !lid.isEmpty && !dbIds.contains lid
  for leg in legacyOnlyArr do
    let lid := ((leg.fieldStr? "id").getD "").trimAscii.toString
    let pType := ((leg.fieldStr? "provider_type").getD "custom").trimAscii.toString
    let en := (leg.fieldBool? "enabled").getD true
    let email := ((leg.fieldStr? "account_email").getD "").trimAscii.toString
    let refFile := ((leg.field? "oauth").bind (fun o => o.fieldStr? "refresh_token")).getD ""
    let authFile := ((leg.fieldStr? "cli_proxy_auth_file").orElse fun _ => leg.fieldStr? "auth_file").getD ""
    let legSandboxedId := ((leg.fieldStr? "sandboxed_provider_id").orElse fun _ => leg.fieldStr? "account_id").getD ""
    let allTyped := authFiles.filter (fun f => providerTypeMatchesAuthType pType f.authType)
    let typed := allTyped.filter (fun f => !f.disabled)
    let b? := (matchCredential? typed lid false authFile refFile legSandboxedId email false)
      |>.orElse fun _ =>
        if en && !includeDisabledForAll then none
        else matchCredential? allTyped lid false authFile refFile legSandboxedId email false
    if let some f := b? then
      if !strictClaimedFiles.any (fun (oid, fn) => oid == lid && fn == f.fileName) then
        strictClaimedFiles := strictClaimedFiles.push (lid, f.fileName)
      if isStrongFileClaim lid email f && !strongClaimedFiles.any (fun (oid, fn) => oid == lid && fn == f.fileName) then
        strongClaimedFiles := strongClaimedFiles.push (lid, f.fileName)
  let fileClaimedByAny (fn : String) : Bool :=
    strictClaimedFiles.any (fun (_, cfn) => cfn == fn)
  let fileClaimedByOther (rowId fn : String) : Bool :=
    strictClaimedFiles.any (fun (oid, cfn) => cfn == fn && oid != rowId)
  let fileStrongClaimedByOther (rowId fn : String) : Bool :=
    strongClaimedFiles.any (fun (oid, cfn) => cfn == fn && oid != rowId)

  let countConfiguredOfType (pType : String) : Nat :=
    (dbProvs.filter (fun r => r.providerType.toLower == pType.toLower)).size +
    (legacyOnlyArr.filter (fun j => ((j.fieldStr? "provider_type").getD "custom").trimAscii.toString.toLower == pType.toLower)).size

  let mut out : Array HydratedProvider := #[]
  let mut seenIds : Array String := #[]

  for idx in [0:dbProvs.size] do
    let p := dbProvs[idx]!
    seenIds := seenIds.push p.id
    let memberAdded := !p.createdByUserId.isEmpty && memberIds.contains p.createdByUserId
    let leg? := if memberAdded then none else legacyArr.find? (fun j => (j.fieldStr? "id") == some p.id)
    let plainKey ← match ← decryptEnvValue key32? p.apiKey with | .ok s => pure s.trimAscii.toString | .error _ => pure p.apiKey.trimAscii.toString
    let legEmail := if !p.accountEmail.trimAscii.isEmpty then p.accountEmail.trimAscii.toString else (leg?.bind (fun j => j.fieldStr? "account_email")).getD ""
    let legGoogleProj := (leg?.bind (fun j => j.fieldStr? "google_project_id")).getD ""
    let legOauthObj? := leg?.bind (fun j => j.field? "oauth")
    let legRefreshFile := (legOauthObj?.bind (fun o => o.fieldStr? "refresh_token")).getD ""
    let legAuthFile := if !p.cliProxyAuthFile.trimAscii.isEmpty then p.cliProxyAuthFile.trimAscii.toString else (leg?.bind (fun j => (j.fieldStr? "cli_proxy_auth_file").orElse (fun _ => j.fieldStr? "auth_file"))).getD ""
    let legSandboxedId := (leg?.bind (fun j => (j.fieldStr? "sandboxed_provider_id").orElse (fun _ => j.fieldStr? "account_id"))).getD ""
    let legAccessTok := (legOauthObj?.bind (fun o => o.fieldStr? "access_token")).getD ""
    let legExpiresAtMs? := parseOAuthExpiresAtMs? (legOauthObj?.bind (fun o => o.field? "expires_at"))
    let legRejectedFp := (leg?.bind (fun j => j.fieldStr? "rejected_oauth_refresh_fingerprint")).getD ""

    let allTyped := authFiles.filter (fun f => providerTypeMatchesAuthType p.providerType f.authType)
    let typed := allTyped.filter (fun f => !f.disabled)
    let singleton := plainKey == "cli-proxy-managed" && countConfiguredOfType p.providerType == 1
    let resolveIn := fun (fs : Array CliAuthFileInfo) =>
      let avail :=
        if memberAdded then fs.filter (fun f => !fileClaimedByOther p.id f.fileName)
        else fs.filter (fun f => !fileStrongClaimedByOther p.id f.fileName || isStrongFileClaim p.id legEmail f)
      let b := matchCredential? avail p.id memberAdded legAuthFile legRefreshFile legSandboxedId legEmail false
      let unclaimed := fs.filter (fun f => !fileClaimedByAny f.fileName)
      let m := b
        |>.orElse (fun _ => matchCredential? unclaimed p.id memberAdded legAuthFile legRefreshFile legSandboxedId legEmail false true)
        |>.orElse (fun _ => if singleton then matchCredential? unclaimed p.id memberAdded legAuthFile legRefreshFile legSandboxedId legEmail true else none)
      (b, m)
    let (boundActive?, matchedActive?) := resolveIn typed
    let (boundAuth?, matchedAuth?) :=
      -- Operations that include disabled logins must prefer their strict binding to a display fallback.
      if boundActive?.isSome || (!includeDisabledForAll && (p.enabled || matchedActive?.isSome)) then (boundActive?, matchedActive?)
      else resolveIn allTyped

    let metaInfo := lookupProviderMeta p.providerType
    let envKeyVal ← match metaInfo.envVar? with
      | some ev => if memberAdded then pure "" else pure ((← lookupInstanceEnv? ev).getD "")
      | none => pure ""
    let cookie ←
      if p.mistralSubscription && !p.mistralUsageSession.isEmpty then do
        pure ((← decryptEnvValue key32? p.mistralUsageSession).toOption.getD "")
      else pure ""
    let effApiKey := if !plainKey.isEmpty && plainKey != "cli-proxy-managed" then plainKey else envKeyVal
    let hasApiKey := !effApiKey.isEmpty
    let hasOAuth := matchedAuth?.isSome || (!legAccessTok.isEmpty) || (p.providerType.toLower == "muse-code" && !legRefreshFile.isEmpty && !legRefreshFile.endsWith ".json") || plainKey == "cli-proxy-managed"
    let effEmail :=
      if !legEmail.isEmpty then legEmail
      else (matchedAuth?.map (·.email)).getD ""
    let effOauthTok :=
      match matchedAuth? with
      | some af => af.accessToken
      | none =>
        if !legAccessTok.isEmpty && legAccessTok != "cli-proxy-managed" then legAccessTok
        else if p.providerType.toLower == "muse-code" && !legRefreshFile.isEmpty && !legRefreshFile.endsWith ".json" then legRefreshFile
        else ""
    let effOauthFile := (matchedAuth?.map (·.fileName)).getD (if !legAuthFile.isEmpty then legAuthFile else legRefreshFile)
    let effDeviceTok := museDeviceToken p.providerType matchedAuth? legRefreshFile
    let effOauthRefresh :=
      if matchedAuth?.isSome || legRefreshFile.endsWith ".json" then ""
      else legRefreshFile.trimAscii.toString

    let bksFromFile : Array String :=
      match backendsJv.fieldArr? p.id with
      | some arr => arr.filterMap JVal.asStr?
      | none =>
        match leg?.bind (fun j => j.fieldArr? "use_for_backends") with
        | some arr => arr.filterMap JVal.asStr?
        | none => #[]

    let cModels : Array JVal := (p.customModels.filter (fun cm =>
      customProviderModelAllowed p.name p.baseUrl cm.id &&
      customProviderModelAllowed p.id p.baseUrl cm.id)).map fun cm =>
      .obj #[
        ("id", .str cm.id),
        ("name", match cm.name? with | some n => .str n | none => .null),
        ("context_limit", match cm.contextLimit? with | some c => JVal.uint64 c.toUInt64 | none => JVal.nat 128000),
        ("output_limit", match cm.outputLimit? with | some o => JVal.uint64 o.toUInt64 | none => JVal.nat 8192)
      ]
    let prio := savedOrderFor p.id p.providerType ((leg?.bind (fun j => j.fieldNat? "priority")).getD idx)
    let createdStr := (leg?.bind (fun j => j.fieldStr? "created_at")).getD (if p.updatedAt.isEmpty then nowIso else p.updatedAt)
    let updatedStr := if p.updatedAt.isEmpty then createdStr else p.updatedAt

    out := out.push {
      id := p.id
      name := p.name
      providerType := p.providerType
      googleProjectId := legGoogleProj
      baseUrl := p.baseUrl
      apiKey := effApiKey
      mistralSubscription := p.mistralSubscription
      mistralCookie := cookie
      hasApiKey := hasApiKey
      hasOAuth := hasOAuth
      oauthToken := effOauthTok
      oauthFile := effOauthFile
      nativeOnly := matchedAuth?.any (·.nativeOnly)
      boundOauthFile := (boundAuth?.map (·.fileName)).getD ""
      modelPrefix := (matchedAuth?.map uniquePrefix).getD ""
      accountEmail := effEmail
      enabled := p.enabled
      isDefault := (p.id == defaultId)
      priority := prio
      useForBackends := if p.mistralSubscription && bksFromFile.isEmpty then #["opencode"] else bksFromFile
      customModels := cModels
      rpmLimit? := p.rpmLimit?
      maxConcurrency? := p.maxConcurrency?
      reserveOnly := p.reserveOnly
      createdAt := createdStr
      updatedAt := updatedStr
      createdByUserId := p.createdByUserId
      deviceToken := effDeviceTok
      oauthRefreshToken := effOauthRefresh
      oauthExpiresAtMs? := if matchedAuth?.isSome then none else legExpiresAtMs?
      oauthFromSidecar := matchedAuth?.isSome
      rejectedRefreshFingerprint := legRejectedFp.trimAscii.toString
    }

  -- Include any entries present in `.sandboxed-sh/ai_providers.json` not yet in SQLite
  for leg in legacyOnlyArr do
    let lid := ((leg.fieldStr? "id").getD "").trimAscii.toString
    if !lid.isEmpty && !seenIds.contains lid then
      seenIds := seenIds.push lid
      let rawType := ((leg.fieldStr? "provider_type").getD "custom").trimAscii.toString
      let nm := ((leg.fieldStr? "name").getD rawType).trimAscii.toString
      let en := (leg.fieldBool? "enabled").getD true
      let rawBaseUrl := ((leg.fieldStr? "base_url").getD "").trimAscii.toString
      let (pType, bUrl) := normalizeLegacyInfistarProvider rawType nm rawBaseUrl
      let aKey := ((leg.fieldStr? "api_key").getD "").trimAscii.toString
      let email := ((leg.fieldStr? "account_email").getD "").trimAscii.toString
      let gProj := ((leg.fieldStr? "google_project_id").getD "").trimAscii.toString
      let oauthObj? := leg.field? "oauth"
      let refFile := (oauthObj?.bind (fun o => o.fieldStr? "refresh_token")).getD ""
      let accTok := (oauthObj?.bind (fun o => o.fieldStr? "access_token")).getD ""
      let legExpiresAtMs? := parseOAuthExpiresAtMs? (oauthObj?.bind (fun o => o.field? "expires_at"))
      let legRejectedFp := ((leg.fieldStr? "rejected_oauth_refresh_fingerprint").getD "").trimAscii.toString
      let allTyped := authFiles.filter (fun f => providerTypeMatchesAuthType pType f.authType)
      let typed := allTyped.filter (fun f => !f.disabled)
      let authFile := ((leg.fieldStr? "cli_proxy_auth_file").orElse fun _ => leg.fieldStr? "auth_file").getD ""
      let legSandboxedId := ((leg.fieldStr? "sandboxed_provider_id").orElse fun _ => leg.fieldStr? "account_id").getD ""
      let resolveLeg := fun (fs : Array CliAuthFileInfo) =>
        let avail := fs.filter (fun f => !fileStrongClaimedByOther lid f.fileName || isStrongFileClaim lid email f)
        let b := matchCredential? avail lid false authFile refFile legSandboxedId email false
        let unclaimed := fs.filter (fun f => !fileClaimedByAny f.fileName)
        let m := b.orElse fun _ => matchCredential? unclaimed lid false authFile refFile legSandboxedId email false true
        (b, m)
      let (boundActive?, matchedActive?) := resolveLeg typed
      let (boundAuth?, matchedAuth?) :=
        if boundActive?.isSome || (!includeDisabledForAll && (en || matchedActive?.isSome)) then (boundActive?, matchedActive?)
        else resolveLeg allTyped
      let hasApi := !aKey.isEmpty && aKey != "cli-proxy-managed"
      let hasOa := matchedAuth?.isSome || !accTok.isEmpty || (pType.toLower == "muse-code" && !refFile.isEmpty && !refFile.endsWith ".json")
      let effLegTok :=
        if !accTok.isEmpty then accTok
        else if pType.toLower == "muse-code" && !refFile.isEmpty && !refFile.endsWith ".json" then refFile
        else ""
      let effLegRefresh :=
        if matchedAuth?.isSome || refFile.endsWith ".json" then ""
        else refFile.trimAscii.toString
      out := out.push {
        id := lid
        name := nm
        providerType := pType
        googleProjectId := gProj
        baseUrl := bUrl
        apiKey := if hasApi then aKey else ""
        mistralSubscription := pType == "mistral" && leg.fieldBool? "mistral_subscription" == some true
        hasApiKey := hasApi
        hasOAuth := hasOa
        oauthToken := (matchedAuth?.map (·.accessToken)).getD effLegTok
        oauthFile := (matchedAuth?.map (·.fileName)).getD (if !authFile.isEmpty then authFile else refFile)
        nativeOnly := matchedAuth?.any (·.nativeOnly)
        boundOauthFile := (boundAuth?.map (·.fileName)).getD ""
        modelPrefix := (matchedAuth?.map uniquePrefix).getD ""
        accountEmail := if !email.isEmpty then email else (matchedAuth?.map (·.email)).getD ""
        enabled := en
        isDefault := (lid == defaultId)
        priority := savedOrderFor lid pType ((leg.fieldNat? "priority").getD out.size)
        useForBackends := ((leg.fieldArr? "use_for_backends").getD #[]).filterMap JVal.asStr?
        customModels := ((leg.fieldArr? "custom_models").getD #[]).filter (fun cm =>
          let mid := (cm.fieldStr? "id").getD ""
          customProviderModelAllowed nm bUrl mid && customProviderModelAllowed lid bUrl mid)
        rpmLimit? := none
        maxConcurrency? := none
        createdAt := (leg.fieldStr? "created_at").getD nowIso
        updatedAt := (leg.fieldStr? "updated_at").getD nowIso
        deviceToken := museDeviceToken pType matchedAuth? refFile
        oauthRefreshToken := effLegRefresh
        oauthExpiresAtMs? := if matchedAuth?.isSome then none else legExpiresAtMs?
        oauthFromSidecar := matchedAuth?.isSome
        rejectedRefreshFingerprint := legRejectedFp
      }

  -- Any sidecar login may precede creation of a Core provider row. Unmatched sidecar files
  -- stay visible so an operator can see the login and enable/disable it; any file already
  -- represented by a Core row (whether enabled or disabled) is never duplicated.
  let orderedAuthFiles := (authFiles.filter (!·.disabled)) ++ (authFiles.filter (·.disabled))
  for af in orderedAuthFiles do
    let pType := authTypeToProviderType af.authType
    if !sidecarAuthFileDuplicated out pType af then
      let synthId := if af.prefixId.isEmpty || af.prefixId == vpnModelPrefix af.fileName || out.any (fun hp => hp.id == af.prefixId) ||
          (authFiles.filter (fun f => f.prefixId == af.prefixId)).size != 1 then fileAccountId pType af.fileName else af.prefixId
      out := out.push { (default : HydratedProvider) with
        id := synthId
        name := (lookupProviderMeta pType).name
        providerType := pType
        hasOAuth := true
        oauthToken := af.accessToken
        oauthFile := af.fileName
        nativeOnly := af.nativeOnly
        boundOauthFile := af.fileName
        modelPrefix := uniquePrefix af
        accountEmail := af.email
        enabled := !af.disabled
        priority := savedOrderFor synthId pType out.size
        deviceToken := af.deviceToken
      }
  let indexed := out.mapIdx (fun i hp => (hp, i))
  return (indexed.qsort (fun a b => a.1.priority < b.1.priority || (a.1.priority == b.1.priority && a.2 < b.2))).map Prod.fst

/-- Legacy rows can claim the same file. Only an unambiguous strict binding authorizes routing. -/
def accountRoutingFile (accounts : Array HydratedProvider) (hp : HydratedProvider) : String :=
  if !hp.boundOauthFile.isEmpty &&
      (accounts.filter (fun p => !p.boundOauthFile.isEmpty && p.boundOauthFile == hp.boundOauthFile)).size == 1
    then hp.boundOauthFile else ""

/-- Discover from this subscription with the native CLI. The fresh private HOME
    contains only an access token. Reconnection and refresh stay with its owner. -/
private def probeNativeAccount (hp : HydratedProvider) (resolve : ResolveTransport) :
    IO (Array (String × String)) := do
  let unavailable := IO.userError "Native Antigravity model discovery unavailable"
  let .ok port? ← resolve | throw unavailable
  let some agy ← OrbBin.ClaudeControl.resolveHarnessBinary? "agy" | throw unavailable
  let some timeout ← OrbBin.ClaudeControl.resolveHarnessBinary? "timeout" | throw unavailable
  IO.FS.withTempDir fun home => do
    let profile := JVal.obj #[("auth_method", .str "consumer"), ("token", .obj #[
      ("access_token", .str hp.oauthToken), ("token_type", .str "Bearer")])]
    let file := home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
    let .ok _ ← writeAtomicPrivate0600 file (renderCompact profile).toUTF8 | throw unavailable
    let path := (← IO.getEnv "PATH").getD "/usr/local/bin:/usr/bin:/bin"
    let mut env := #[("HOME", some home.toString), ("NO_COLOR", some "1"), ("PATH", some path)]
    for key in #["SSL_CERT_FILE", "SSL_CERT_DIR"] do
      if let some value ← IO.getEnv key then env := env.push (key, some value)
    if let some port := port? then
      let proxy := some s!"socks5://127.0.0.1:{port}"
      env := env ++ #[("HTTPS_PROXY", proxy), ("HTTP_PROXY", proxy), ("ALL_PROXY", proxy)]
    let .ok out ← (IO.Process.output {
      cmd := timeout, args := #["-k", "1", "8", agy, "models"], cwd := some home
      inheritEnv := false, env }).toBaseIO | throw unavailable
    if out.exitCode != 0 then throw unavailable
    IO.ofExcept (OrbBin.ClaudeControl.parseAntigravityModelList out.stdout)

/-- The admin CLI profile has its own catalog. Members see positively discovered
    models of enabled, unambiguously bound accounts they have opted into. -/
def nativeAntigravityAccounts (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir userId : String)
    (probe : Bool) (onlyAccount : Option String := none) (force : Bool := false) : IO (Array (String × Array (String × String))) := do
  if userId.isEmpty then return #[]
  let effectiveProbe := probe || force
  let accounts ← loadHydratedProviders store workingDir
  let prefs ← getUserProviderPrefs store userId
  let now ← nowEpoch
  let mut reads : Array NativeCatalogRead := #[]
  let mut failed := false
  for hp in accounts do
    if !onlyAccount.all (· == hp.id) then continue
    let file := accountRoutingFile accounts hp
    if hp.providerType != "antigravity" || !hp.enabled || !hp.hasOAuth || hp.oauthToken.isEmpty ||
      file.isEmpty || !isUserProviderEnabled prefs hp.id then continue
    let .ok route ← AccountVpnRoutes.snapshot store.missionsDb hp.id |
      failed := true
      continue
    let credentialHash := bytesToHexLower (sha256Bytes (renderCompact (.arr #[.str file, .str hp.oauthToken])).toUTF8)
    let read? ← hub.mu.atomically do
      let state ← get
      let fresh := state.memberAgyCatalogs.filter (fun r => now ≤ r.started + 300)
      if !force then
        if let some row := fresh.find? (fun r => r.account == hp.id && r.credentialHash == credentialHash &&
            r.routeRevision == route.generation) then return some row
      if !effectiveProbe then return none
      let resolve := match hub.resolveTransport? with
        | some coordinator => coordinator hp.providerType hp.id
        | none => AccountVpnRoutes.resolve store.missionsDb hp.id fun _ => pure (.error "vpn_coordinator_unavailable")
      let task ← IO.asTask (prio := .dedicated) (probeNativeAccount hp resolve)
      let entry : NativeCatalogRead := ⟨hp.id, credentialHash, route.generation, now, task⟩
      set { state with memberAgyCatalogs := (fresh.filter (fun (row : NativeCatalogRead) => row.account != hp.id)).push entry }
      return some entry
    if let some entry := read? then reads := reads.push entry
  let mut catalogs := #[]
  for entry in reads do
    if !effectiveProbe && !(← IO.hasFinished entry.result) then continue
    let .ok rows ← IO.wait entry.result |
      failed := true
      hub.mu.atomically do
        modify fun st => { st with memberAgyCatalogs := st.memberAgyCatalogs.filter fun r =>
          !(r.account == entry.account && r.started == entry.started &&
            r.routeRevision == entry.routeRevision && r.credentialHash == entry.credentialHash) }
      continue
    catalogs := catalogs.push (entry.account, rows)
  if effectiveProbe && catalogs.isEmpty && failed then
    throw (IO.userError "Native Antigravity model discovery temporarily unavailable")
  return catalogs

def memberAntigravityModels (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir userId : String)
    (probe : Bool) (onlyAccount : Option String := none) (force : Bool := false) : IO (Array (String × String)) := do
  let mut models : Array (String × String) := #[]
  for (_, rows) in ← nativeAntigravityAccounts hub store workingDir userId probe onlyAccount force do
    for row in rows do
      unless models.any (fun m => m.1 == row.1) do models := models.push row
  return models

/-- True if any Antigravity account has a non-Direct AirVPN route configured.
    Fails closed on route store errors so admin catalog probes never bypass VPN. -/
def anyAntigravityVpnConfigured? (store : CoreStore) (workingDir : String) : IO (Except String Bool) := do
  let accounts ← loadHydratedProviders store workingDir
  for hp in accounts do
    if hp.providerType == "antigravity" then
      match ← AccountVpnRoutes.snapshot store.missionsDb hp.id with
      | .ok (.vpn _) => return .ok true
      | .ok (.direct _) => pure ()
      | .error _ => return .error "vpn_route_store_unavailable"
  return .ok false

def nativeCatalogForRequest (scope : NativeCanary.Scope) (hub : ProviderRuntimeHub) (store : CoreStore)
    (workingDir userId rawTarget : String) (admin probe force : Bool) : IO (Array (String × String)) := do
  match scope with
  | .unrestricted =>
    if admin then
      match ← anyAntigravityVpnConfigured? store workingDir with
      | .ok false => return ← getCachedAntigravityModels hub force
      | .error _ =>
        if probe || force then throw (IO.userError "Native Antigravity model discovery unavailable")
        return #[]
      | .ok true =>
        if userId.isEmpty then
          if probe || force then throw (IO.userError "Native Antigravity model discovery requires an authenticated account")
          return #[]
        return ← memberAntigravityModels hub store workingDir userId probe none force
    return ← memberAntigravityModels hub store workingDir userId probe none force
  | .invalid _ => return #[]
  | .selected node .. =>
    let target := (qParam? (parseQueryMap rawTarget) "node_id").getD node
    let .ok account := scope.accountFor target userId | return #[]
    return ← memberAntigravityModels hub store workingDir userId probe account force

def memberProviderDisplayName (hps : Array HydratedProvider) (hp : HydratedProvider) : String := Id.run do
  let metaInfo := lookupProviderMeta hp.providerType
  let sameType := hps.filter (fun p => (p.hasApiKey || p.hasOAuth) && p.providerType.toLower == hp.providerType.toLower)
  if sameType.size ≤ 1 then
    return metaInfo.name
  let idx := (sameType.findIdx? (fun p => p.id == hp.id)).getD 0
  return s!"{metaInfo.name} {idx + 1}"

/-- Apply a member preference/display edit onto a provider's governance projection via the proved
    `Orb.HarnessCloudSpec.mergeMemberAccountEdit`, strictly preserving `globalEnabled` and `ownerRole` (`85ba29c22`). -/
def projectMemberGovernanceState (hp : HydratedProvider) (userEnabled? : Option Bool)
    (requestedGlobalEnabled? : Option Bool := none)
    (requestedOwnerRole? : Option String := none)
    (displayName? : Option String := none) : Orb.HarnessCloudSpec.AccountGovernanceState :=
  let cur : Orb.HarnessCloudSpec.AccountGovernanceState := {
    accountId := hp.id
    globalEnabled := hp.enabled
    ownerRole := if hp.createdByUserId.isEmpty then "admin" else "member"
    userEnabled := true
    displayName := hp.name
  }
  Orb.HarnessCloudSpec.mergeMemberAccountEdit cur {
    requestedGlobalEnabled? := requestedGlobalEnabled?
    requestedOwnerRole? := requestedOwnerRole?
    userEnabled? := userEnabled?
    displayName? := displayName?
  }

/-- Attach `globally_enabled` and `effective_enabled` derived from `projectMemberGovernanceState`
    onto a rendered provider JSON row when a member preference (`userEnabled?`) is present. -/
def withMemberGovernanceFields (hp : HydratedProvider) (userEnabled? : Option Bool) (row : JVal) : JVal :=
  match userEnabled? with
  | some ue =>
    let gov := projectMemberGovernanceState hp (some ue)
    (row.setField "globally_enabled" (.bool gov.globalEnabled)).setField
      "effective_enabled" (.bool (gov.globalEnabled && gov.userEnabled))
  | none => row

/-- Attach `cyber_access` to a subscription account whose provider family can hold special
    cyber access (Daybreak, CVP). See `docs/specs/subscription-cyber-access.md`. -/
def withCyberAccessField (rows : Array OrbCore.Cyber.AccountAccessRow) (hp : HydratedProvider) (row : JVal) : JVal :=
  match (if hp.hasOAuth then OrbCore.Cyber.providerAccountAccess? hp.providerType else none) with
  | some available =>
    row.setField "cyber_access"
      (OrbCore.Cyber.accountAccessJv available (rows.find? (fun r => r.accountId == hp.id)))
  | none => row

def renderMemberHydratedProviderJv (hp : HydratedProvider) (displayName : String)
    (userEnabled? : Option Bool := none) (rejected : Bool := false)
    (statusOverride? : Option (String × String) := none) : JVal := Id.run do
  let metaInfo := lookupProviderMeta hp.providerType
  let hasCreds := hp.hasApiKey || hp.hasOAuth
  let gov := projectMemberGovernanceState hp userEnabled? (displayName? := some displayName)
  let effEn := gov.globalEnabled && gov.userEnabled
  let statusObj : JVal :=
    if !hasCreds then
      .obj #[
        ("type", .str "needs_auth"),
        ("message", .str "Credentials not configured")
      ]
    else match statusOverride? with
      | some (stType, stMsg) =>
        .obj #[
          ("type", .str stType),
          ("message", .str stMsg)
        ]
      | none =>
        if rejected then
          .obj #[
            ("type", .str "needs_reauth"),
            ("message", .str "Sign in again: the provider rejected this login")
          ]
        else
          .obj #[
            ("type", .str "connected"),
            ("message", .str (if hp.mistralSubscription then "Mistral Vibe configured" else if hp.hasOAuth then "Connected via OAuth" else "API key configured"))
          ]
  .obj #[
    ("id", .str gov.accountId),
    ("name", .str gov.displayName),
    ("provider_type", .str hp.providerType),
    ("provider_type_name", .str metaInfo.name),
    ("enabled", .bool gov.globalEnabled),
    ("globally_enabled", .bool gov.globalEnabled),
    ("user_enabled", .bool gov.userEnabled),
    ("effective_enabled", .bool effEn),
    ("has_credentials", .bool hasCreds),
    ("has_api_key", .bool hp.hasApiKey),
    ("has_oauth", .bool (hp.hasOAuth || hp.mistralSubscription)),
    ("uses_oauth", .bool (metaInfo.usesOAuth || hp.mistralSubscription)),
    ("auto_reset_on_limit", .bool false),
    ("status", statusObj),
    ("custom_models", .arr (hp.customModels.map fun model =>
      .obj ((#["id", "name", "context_limit", "output_limit"] : Array String).filterMap fun key =>
        (model.field? key).map fun value => (key, value))))
  ]

def projectMemberProviderUsageJv (jv : JVal) (displayName : String) : JVal :=
  match jv with
  | .obj fields =>
    let scrubbed := fields.filterMap fun (k, v) =>
      if k == "account_email" || k == "account_name" || k == "account" ||
         k == "organization" || k == "organization_id" || k == "google_project_id" ||
         k == "xai_key_name" || k == "xai_team_id" ||
         k == "label" || k == "diagnostic" || k == "verification_url" then
        none
      else if k == "provider_name" || k == "access_profile" then
        some (k, .str displayName)
      else
        some (k, v)
    .obj scrubbed
  | other => other

def renderHydratedProviderJv (hp : HydratedProvider) (userEnabled? : Option Bool := none) (observedRpm? : Option UInt32 := none)
    (rejected : Bool := false) (statusOverride? : Option (String × String) := none) : JVal := Id.run do
  let metaInfo := lookupProviderMeta hp.providerType
  let hasCreds := hp.hasApiKey || hp.hasOAuth
  let authMethods : Array JVal :=
    if hp.mistralSubscription then #[.str "oauth"]
    else if metaInfo.usesOAuth && metaInfo.envVar?.isSome then #[.str "oauth", .str "api_key"]
    else if metaInfo.usesOAuth then #[.str "oauth"]
    else #[.str "api_key"]
  let statusObj : JVal :=
    if !hasCreds then
      .obj #[
        ("type", .str "needs_auth"),
        ("auth_methods", .arr authMethods),
        ("message", .str "Credentials not configured")
      ]
    else match statusOverride? with
      | some (stType, stMsg) =>
        .obj #[
          ("type", .str stType),
          ("auth_methods", .arr authMethods),
          ("message", .str stMsg)
        ]
      | none =>
        if rejected then
          -- The vendor refused this login on the last usage probe or real request.
          .obj #[
            ("type", .str "needs_reauth"),
            ("auth_methods", .arr authMethods),
            ("message", .str "Sign in again: the provider rejected this login")
          ]
        else
          .obj #[
            ("type", .str "connected"),
            ("auth_methods", .arr authMethods),
            ("auth_type", .str (if hp.hasOAuth || hp.mistralSubscription then "oauth" else "api_key")),
            ("account", if hp.accountEmail.isEmpty then .null else .str hp.accountEmail),
            ("message", .str (if hp.mistralSubscription then "Mistral Vibe configured" else if hp.hasOAuth then "Connected via OAuth" else "API key configured"))
          ]
  let mut fields : Array (String × JVal) := #[
    ("id", .str hp.id),
    ("name", .str hp.name),
    ("provider_type", .str hp.providerType),
    ("provider_type_name", .str metaInfo.name),
    ("google_project_id", if hp.googleProjectId.isEmpty then .null else .str hp.googleProjectId),
    ("base_url", if hp.baseUrl.isEmpty then .null else .str hp.baseUrl),
    ("has_credentials", .bool hasCreds),
    ("has_api_key", .bool hp.hasApiKey),
    ("has_oauth", .bool (hp.hasOAuth || hp.mistralSubscription)),
    ("enabled", .bool hp.enabled),
    ("is_default", .bool hp.isDefault),
    ("uses_oauth", .bool (metaInfo.usesOAuth || hp.mistralSubscription)),
    ("env_var", match metaInfo.envVar? with | some ev => .str ev | none => .null),
    ("account_email", if hp.accountEmail.isEmpty then .null else .str hp.accountEmail),
    ("use_for_backends", .arr ((if hp.nativeOnly then #["antigravity"] else hp.useForBackends).map JVal.str)),
    ("custom_models", .arr hp.customModels),
    ("priority", JVal.nat hp.priority),
    ("reserve_only", .bool hp.reserveOnly),
    ("auto_reset_on_limit", .bool false),
    ("status", statusObj),
    ("created_at", .str hp.createdAt),
    ("updated_at", .str hp.updatedAt)
  ]
  if let some ue := userEnabled? then
    fields := fields.push ("user_enabled", .bool ue)
  if let some rpm := hp.rpmLimit? then
    fields := fields.push ("rpm_limit", JVal.uint64 rpm.toUInt64)
  if let some conc := hp.maxConcurrency? then
    fields := fields.push ("max_concurrency", JVal.uint64 conc.toUInt64)
  if let some obs := observedRpm? then
    fields := fields.push ("observed_rpm", JVal.uint64 obs.toUInt64)
  .obj fields

/-- Whether `callerUserId` added `hp` (never true for operator/legacy rows with no creator). -/
def providerAddedBy (hp : HydratedProvider) (callerUserId : String) : Bool :=
  !hp.createdByUserId.isEmpty && hp.createdByUserId == callerUserId

def providerVisibleTo (hp : HydratedProvider) (effAdmin : Bool) (callerUserId : String) : Bool :=
  effAdmin || providerAddedBy hp callerUserId || (hp.enabled && (hp.hasApiKey || hp.hasOAuth))

/-- Inventory and shared VPN settings include configured accounts even while routing is disabled. -/
def providerListedFor (hp : HydratedProvider) (effAdmin : Bool) (callerUserId : String)
    (planManager : Bool := false) : Bool :=
  effAdmin || providerAddedBy hp callerUserId || hp.hasApiKey || hp.hasOAuth ||
    (planManager && hp.providerType == "antigravity")

/-- Operator delegation is by immutable Orb user ID, never by display name. -/
def googlePlanManagerId (configured userId : String) : Bool :=
  !userId.trimAscii.isEmpty && (configured.splitOn ",").any (fun id => id.trimAscii.toString == userId)

def isGooglePlanManager (userId : String) : IO Bool := do
  return googlePlanManagerId ((← IO.getEnv "ORB_GOOGLE_PLAN_MANAGER_IDS").getD "") userId

/-- Render one provider for the caller: admins and the member who added the account get the
    full (credential-free) view plus who added it; other members get the reduced view. -/
def renderHydratedProviderForCaller (hps : Array HydratedProvider) (hp : HydratedProvider)
    (effAdmin : Bool) (callerUserId : String) (usernames : Array (String × String))
    (userEnabled? : Option Bool := none) (observedRpm? : Option UInt32 := none)
    (rejected : Bool := false) (statusOverride? : Option (String × String) := none)
    (planManager : Bool := false) : JVal :=
  if effAdmin || providerAddedBy hp callerUserId then
    let base := renderHydratedProviderJv hp userEnabled? (if effAdmin then observedRpm? else none) rejected statusOverride?
    let uname := (usernames.find? (·.1 == hp.createdByUserId)).map Prod.snd
    let base := base.setField "added_by_me" (.bool (providerAddedBy hp callerUserId))
    if hp.createdByUserId.isEmpty then base
    else (base.setField "created_by_user_id" (.str hp.createdByUserId)).setField "created_by_username"
      (match uname with | some u => .str u | none => .null)
  else
    let member := (renderMemberHydratedProviderJv hp (memberProviderDisplayName hps hp) userEnabled? rejected statusOverride?).setField
      "added_by_me" (.bool false)
    if planManager && hp.providerType == "antigravity" && !hp.accountEmail.isEmpty then
      member.setField "account_email" (.str hp.accountEmail)
    else member

/-! ## Provider Subscription & Rate-Limit Usage (`GET /api/ai/providers/usage` & `/:id/usage`) -/

private def findHeaderCI? (hdrs : Array (String × String)) (name : String) : Option String :=
  let nl := name.toLower
  (hdrs.find? (fun (k, _) => k.toLower == nl)).map Prod.snd

/-- Parse numeric or numeric-string JSON value into raw number string. -/
private def jvalNumRaw? (v : JVal) : Option String :=
  match v with
  | .num raw =>
    let t := raw.trimAscii.toString
    if t.isEmpty then none else some t
  | .str s =>
    let t := s.trimAscii.toString
    if t.isEmpty then none
    else if t.toInt?.isSome then some t
    else
      -- A vendor string is only passed on as a JSON number when it is one.
      match t.splitOn "." with
      | [whole, frac] =>
        if whole.toInt?.isSome && !frac.isEmpty && frac.all Char.isDigit then some t else none
      | _ => none
  | _ => none

/-- Parse numeric, numeric-string, or `{val: ...}` JSON value into Nat. -/
private def jvalNatFlex? (v : JVal) : Option Nat :=
  match v with
  | .num raw => ((raw.trimAscii.toString.splitOn ".").headD "").toNat?
  | .str s => ((s.trimAscii.toString.splitOn ".").headD "").toNat?
  | .obj _ => (v.field? "val").bind fun inner =>
    match inner with
    | .num r => ((r.trimAscii.toString.splitOn ".").headD "").toNat?
    | .str r => ((r.trimAscii.toString.splitOn ".").headD "").toNat?
    | _ => none
  | _ => none

/-- Parse an unsigned integer or decimal fractional timestamp string (`"1795450000"` or `"1795450000.5"`)
    into a normalized non-zero `UInt64` epoch second, returning `none` on zero, invalid syntax,
    or `UInt64` overflow (`n ≥ 2^64`). -/
private def parseUnsignedDecimalEpochU64? (raw : String) : Option UInt64 :=
  let t := raw.trimAscii.toString
  let whole? : Option Nat :=
    match t.splitOn "." with
    | [whole] => whole.toNat?
    | [whole, frac] =>
      if !frac.isEmpty && frac.all Char.isDigit then whole.toNat? else none
    | _ => none
  whole?.bind fun n =>
    if n == 0 || n ≥ UInt64.size then none
    else some (Orb.HarnessCloudSpec.normalizeEpochSec n.toUInt64).val

/-- Parse epoch seconds from integer/decimal number or string (normalizing ms/sub-second units via
    proved `Orb.HarnessCloudSpec.normalizeEpochSec`, rejecting `n ≥ 2^64` overflow), or RFC3339 string (`#2148`). -/
def jvalEpochSec? (v : JVal) : Option UInt64 :=
  match v with
  | .num raw => parseUnsignedDecimalEpochU64? raw
  | .str s =>
    match parseUnsignedDecimalEpochU64? s with
    | some ep => some ep
    | none => parseIso8601EpochU64? s.trimAscii.toString
  | _ => none

/-- Format tenths of a percent (`375` -> `"37.5"`, `750` -> `"75"`). -/
private def formatTenthsPct (tenths : Nat) : String :=
  let clamped := min tenths 1000
  if clamped % 10 == 0 then toString (clamped / 10)
  else s!"{clamped / 10}.{clamped % 10}"

/-- Parse a number string (`"37.5"`, `"75"`, `"0.42"`) into tenths (`375`, `750`, `4`). -/
private def parseNumTenths? (raw : String) : Option Nat := do
  let s := raw.trimAscii.toString
  if s.startsWith "-" then return 0
  match s.splitOn "." with
  | [w] =>
    let wn ← w.toNat?
    return wn * 10
  | [w, f] =>
    let wn ← (if w.isEmpty then some 0 else w.toNat?)
    let f1 := (f.take 1).toString
    let fn ← (if f1.isEmpty then some 0 else f1.toNat?)
    return wn * 10 + fn
  | _ => none

/-- Omitted remainingPercentage is unknown. A sub-tenth positive balance
    must never be rounded down into an account refusal. -/
def planQuotaReading? (body : JVal) : Option (Nat × Nat) := do
  let some (.num raw) := body.field? "remainingPercentage" | none
  guard (!raw.startsWith "-" && raw.toList.all (fun c => c.isDigit || c == '.'))
  let n ← parseNumTenths? raw
  guard (n ≤ 1000)
  let positive := raw.toList.any fun c => c.isDigit && c != '0'
  let reset := ((body.fieldStr? "resetTime").bind parseIso8601EpochU64?).getD 0
  return (1000 - (if positive then max 1 n else n), reset.toNat)

/-- Convert a `0..100` percentage string (`"12.0"`, `"7.5"`, `"100"`) into a `0..1` fraction string (`"0.12"`, `"0.075"`, `"1"`). -/
private def percentToFractionStr? (pctRaw : String) : Option String := do
  let tenths ← parseNumTenths? pctRaw
  let c := min tenths 1000
  if c == 0 then return "0"
  else if c >= 1000 then return "1"
  else
    let d1 := c / 100
    let d2 := (c / 10) % 10
    let d3 := c % 10
    if d3 != 0 then return s!"0.{d1}{d2}{d3}"
    else if d2 != 0 then return s!"0.{d1}{d2}"
    else return s!"0.{d1}"

private def buildOptimizeWindow
    (key label metric source : String)
    (pctUsed : String)
    (windowSecs : Nat)
    (resetAt? : Option String) : JVal :=
  let usedNat := match parseNumTenths? pctUsed with
    | some tenths => (min tenths 1000 + 5) / 10
    | none => ((pctUsed.splitOn ".").headD "0").toNat?.getD 0
  let remNat := if usedNat >= 100 then 0 else 100 - usedNat
  .obj #[
    ("key", .str key),
    ("label", .str label),
    ("metric", .str metric),
    ("source", .str source),
    ("pct_used", .num pctUsed),
    ("pct_remaining", JVal.nat remNat),
    ("limit", .null),
    ("remaining", .null),
    ("used", .null),
    ("window_seconds", JVal.nat windowSecs),
    ("reset_at", match resetAt? with | some r => if r.isEmpty then .null else .str r | none => .null),
    ("reset_in_seconds", .null)
  ]

/-- Pick the optimize window key with the lowest `pct_remaining` (matching `usage_optimize.rs`). -/
def selectPrimaryOptimizeWindow (windows : Array JVal) : JVal := Id.run do
  let mut bestKey? : Option String := none
  let mut bestRem : Nat := 1000000
  for w in windows do
    let some k := w.fieldStr? "key" | continue
    let rem := (w.fieldNat? "pct_remaining").getD 100
    if bestKey?.isNone || rem < bestRem then
      bestKey? := some k
      bestRem := rem
  match bestKey? with
  | some k => .str k
  | none => .null

/-- Match the historical serde `as_i64` reset contract: integer JSON only,
    including zero/negative values, without wrapping values outside signed i64. -/
private def codexResetEpoch? (window : JVal) : Option Int := do
  let epoch ← window.fieldInt? "reset_at"
  if epoch < (-9223372036854775808 : Int) then none
  else if epoch > (9223372036854775807 : Int) then none
  else some epoch

/-- Derive the `(key, label)` for a Codex optimize window from its reported duration in seconds,
    matching the actual window length rather than assuming `primary = 5h`. -/
private def codexOptimizeWindowKeyLabel (winSecs : Nat) (fallbackKey fallbackLabel : String) : String × String :=
  let mins := winSecs / 60
  if mins == 0 then (fallbackKey, fallbackLabel)
  else if mins == 10080 then ("7d", "7-day")
  else if mins >= 1440 && mins % 1440 == 0 then
    let d := mins / 1440
    (s!"{d}d", s!"{d}-day")
  else if mins >= 60 && mins % 60 == 0 then
    let h := mins / 60
    (s!"{h}h", s!"{h}-hour")
  else
    (s!"{mins}m", s!"{mins}-minute")

/-- Extract an optional human-readable window/limit name when upstream `wham/usage` provides one. -/
private def codexWindowUpstreamLabel? (w : JVal) : Option String :=
  let tryKey (k : String) : Option String :=
    (w.fieldStr? k).map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  tryKey "limit_name" <|> tryKey "label" <|> tryKey "name" <|> tryKey "title" <|> tryKey "window_name"

/-- The production wham projection, kept pure so wire fixtures need no vendor calls.
    Scalar Codex fields and optimize-window fields have separate client contracts. -/
def projectCodexUsage (wham : JVal) : Array (String × JVal) × Array JVal × JVal := Id.run do
  let mut fields : Array (String × JVal) := #[
    ("codex_plan_type", .str ((wham.fieldStr? "plan_type").getD "pro")),
    ("codex_source", .str "usage")]
  let mut windows : Array JVal := #[]
  if let some rl@(.obj _) := wham.field? "rate_limit" then
    if let some allowed := rl.fieldBool? "allowed" then
      fields := fields.push ("codex_allowed", .bool allowed)
    if let some limitReached := rl.fieldBool? "limit_reached" then
      fields := fields.push ("codex_limit_reached", .bool limitReached)
    let mut primaryBaseKey? : Option String := none
    let mut primaryBaseLabel? : Option String := none
    if let some pw@(.obj _) := rl.field? "primary_window" then
      let usedPct := ((pw.field? "used_percent").bind jvalNumRaw?).getD "0"
      let resetEpoch? := codexResetEpoch? pw
      let resetSec := (resetEpoch?.map (fun epoch => epoch.toNat.toUInt64)).getD 0
      let resetIso := if resetSec > 0 then formatEpochIso8601Utc resetSec else ""
      let winSecs := (pw.fieldNat? "limit_window_seconds").getD 18000
      fields := fields.push ("codex_primary_used_percent", .num usedPct)
      fields := fields.push ("codex_primary_window_minutes", JVal.nat (winSecs / 60))
      if let some epoch := resetEpoch? then
        fields := fields.push ("codex_primary_reset_at", JVal.int epoch)
      let upstreamLbl? := codexWindowUpstreamLabel? pw
      if let some lbl := upstreamLbl? then
        fields := fields.push ("codex_primary_window_label", .str lbl)
      let (baseKey, baseLabel) := codexOptimizeWindowKeyLabel winSecs "primary" "Primary"
      primaryBaseKey? := some baseKey
      primaryBaseLabel? := some baseLabel
      let optLabel := upstreamLbl?.getD baseLabel
      windows := windows.push (buildOptimizeWindow baseKey optLabel "used_pct" "codex_wham" usedPct winSecs (some resetIso))
    if let some sw@(.obj _) := rl.field? "secondary_window" then
      let usedPct := ((sw.field? "used_percent").bind jvalNumRaw?).getD "0"
      let resetEpoch? := codexResetEpoch? sw
      let resetSec := (resetEpoch?.map (fun epoch => epoch.toNat.toUInt64)).getD 0
      let resetIso := if resetSec > 0 then formatEpochIso8601Utc resetSec else ""
      let winSecs := (sw.fieldNat? "limit_window_seconds").getD 604800
      fields := fields.push ("codex_secondary_used_percent", .num usedPct)
      fields := fields.push ("codex_secondary_window_minutes", JVal.nat (winSecs / 60))
      if let some epoch := resetEpoch? then
        fields := fields.push ("codex_secondary_reset_at", JVal.int epoch)
      let upstreamLbl? := codexWindowUpstreamLabel? sw
      if let some lbl := upstreamLbl? then
        fields := fields.push ("codex_secondary_window_label", .str lbl)
      let (baseKey, baseLabel) := codexOptimizeWindowKeyLabel winSecs "secondary" "Secondary"
      let sameKey := primaryBaseKey? == some baseKey
      let sameLabel := primaryBaseLabel? == some baseLabel
      let optKey := if sameKey then s!"{baseKey}_secondary" else baseKey
      let optLabel := match upstreamLbl? with
        | some lbl => lbl
        | none => if sameLabel then s!"{baseLabel} (secondary)" else baseLabel
      windows := windows.push (buildOptimizeWindow optKey optLabel "used_pct" "codex_wham" usedPct winSecs (some resetIso))
  return (fields, windows, selectPrimaryOptimizeWindow windows)

/-- A JSON fraction (`1`, `0.9972415`, `2.5e-05`) as millionths, clamped to `[0, 1_000_000]`. -/
def antigravityFractionMicros? (raw : String) : Option Nat := do
  let s := raw.trimAscii.toString
  if s.startsWith "-" then return 0
  let (mant, exp) ← match s.splitOn "e" with
    | [m] => match m.splitOn "E" with
      | [m'] => some (m', (0 : Int))
      | [m', e] => (String.toInt? e).map (m', ·)
      | _ => none
    | [m, e] => (String.toInt? e).map (m, ·)
    | _ => none
  let (whole, frac) ← match mant.splitOn "." with
    | [w] => some (w, "")
    | [w, f] => some (w, f)
    | _ => none
  let digits ← (whole ++ frac).toNat?
  let shift : Int := 6 + exp - frac.length
  let micros := if shift ≥ 0 then digits * 10 ^ shift.toNat else digits / 10 ^ (-shift).toNat
  return min micros 1000000

/-- Used share of a remaining fraction, in tenths of a percent (`1000` = 100%). -/
def antigravityUsedTenths (remainingMicros : Nat) : Nat :=
  (1000000 - min remainingMicros 1000000 + 500) / 1000

private def antigravityWindowJv (label : String) (usedTenths : Nat) (reset? : Option UInt64) : JVal :=
  let base := #[("label", .str label), ("used_percent", .num s!"{usedTenths / 10}.{usedTenths % 10}")]
  .obj (match reset? with | some r => base.push ("reset_at", .num (toString r)) | none => base)

private def antigravityReset? (bucket : JVal) : Option UInt64 :=
  (bucket.fieldStr? "resetTime").bind parseIso8601EpochU64?

private def antigravityRemaining? (bucket : JVal) : Option Nat :=
  match bucket.field? "remainingFraction" with
  | some (.num raw) => antigravityFractionMicros? raw
  | _ => none

private def antigravityGroupLabel (group : JVal) : String :=
  let ids := ((group.fieldArr? "buckets").getD #[]).filterMap (·.fieldStr? "bucketId")
  if ids.any (·.startsWith "gemini-") then "Gemini"
  else if ids.any (·.startsWith "3p-") then "Claude & GPT"
  else
    let n := (group.fieldStr? "displayName").getD ""
    let n := if n.endsWith " models" || n.endsWith " Models" then (n.dropEnd 7).toString else n
    if n.isEmpty then "Models" else n

/-- Convert a `0..1` utilization fraction (`"0.12"`, `"0.125"`, `"1.0"`) into a `0..100`
    percentage string (`"12"`, `"12.5"`, `"100"`). -/
def utilizationFractionToPercent (raw : String) : String :=
  let t := raw.trimAscii.toString
  match antigravityFractionMicros? t with
  | some micros => formatTenthsPct ((micros + 500) / 1000)
  | none => t

private def antigravityBucketWindow (bucket : JVal) : String :=
  ((bucket.fieldStr? "window").orElse fun _ => bucket.fieldStr? "refreshWindowLabel").getD ""

private def antigravityBucketModelId? (bucket : JVal) : Option String :=
  (bucket.fieldStr? "modelId").orElse fun _ => (bucket.field? "model").bind (·.fieldStr? "modelId")

/-- `retrieveUserQuotaSummary` or `aicode.googleapis.com/v1alpha:fetchQuotaStatus`:
    one window per group and quota period (`5h`, `daily`, `weekly`). -/
def parseAntigravitySummary (payload : JVal) : Array JVal := Id.run do
  let summaryObj := match payload.field? "quotaSummary" with
    | some qs@(.obj _) => qs
    | _ => payload
  let rank (b : JVal) : Nat := match antigravityBucketWindow b with
    | "5h" => 0 | "daily" => 1 | "weekly" => 2 | _ => 3
  let mut out : Array JVal := #[]
  for group in (summaryObj.fieldArr? "groups").getD #[] do
    let name := antigravityGroupLabel group
    let buckets := ((group.fieldArr? "buckets").getD #[]).toList.mergeSort (fun a b => rank a ≤ rank b)
    for bucket in buckets do
      -- Google omits a zero remaining fraction: a bucket with a reset but no figure is spent.
      let some remaining := (antigravityRemaining? bucket).orElse
          (fun _ => (antigravityReset? bucket).map (fun _ => 0)) | continue
      let window := match antigravityBucketWindow bucket with
        | "weekly" => "Weekly"
        | "daily" => "Daily"
        | other => other
      if window.isEmpty then continue
      out := out.push (antigravityWindowJv s!"{name} · {window}" (antigravityUsedTenths remaining) (antigravityReset? bucket))
  return out

/-- Gemini quota from `retrieveUserQuota` or `fetchQuotaStatus` (`buckets` or `models.*.quotaInfo`)
    when the summary has no Gemini group: the tightest remaining fraction, named 5h or Weekly from its reset. -/
def antigravityGeminiWindow? (payload : JVal) (nowSec : UInt64) : Option JVal := Id.run do
  let isGemini (id : String) : Bool :=
    let m := id.toLower
    (m.splitOn "gemini").length > 1 || m.startsWith "agy-"
  let mut entries : Array (String × JVal) := #[]
  for b in (payload.fieldArr? "buckets").getD #[] do
    if let some id := antigravityBucketModelId? b then entries := entries.push (id, b)
  if let some (.obj models) := payload.field? "models" then
    for (id, m) in models do
      entries := entries.push (id, (m.field? "quotaInfo").getD .null)
  let mut remaining : Option Nat := none
  let mut reset : Option UInt64 := none
  for (id, info) in entries do
    if !isGemini id then continue
    let resetAt := antigravityReset? info
    let frac? : Option Nat := match info.field? "remainingFraction", resetAt with
      | some (.num raw), _ => antigravityFractionMicros? raw
      | _, some _ => some 0
      | _, none => none
    let some frac := frac? | continue
    remaining := some (match remaining with | some r => min r frac | none => frac)
    if frac < 1000000 then
      reset := match reset, resetAt with
        | some a, some b => some (min a b)
        | a, b => a <|> b
  let some rem := remaining | return none
  let window := match reset with
    | some r => if r > nowSec + 5 * 3600 + 600 then "Weekly" else "5h"
    | none => "5h"
  return some (antigravityWindowJv s!"Gemini · {window}" (antigravityUsedTenths rem) reset)

/-- Replace or add a quota window when another source reports the same pool as more used.
    A source that reports the pool untouched (`0%`) never overrides or adds anything, so an
    endpoint that does not track the pool cannot hide or invent usage. -/
def tightenAntigravityWindow (windows : Array JVal) (w : JVal) : Array JVal :=
  let used (j : JVal) : Nat := match j.field? "used_percent" with
    | some (.num raw) => (parseNumTenths? raw).getD 0
    | _ => 0
  if used w == 0 then windows
  else match windows.findIdx? (fun x => x.fieldStr? "label" == w.fieldStr? "label") with
    | some i => if used windows[i]! < used w then windows.set! i w else windows
    | none => #[w] ++ windows

private def antigravityFamily? (model : String) : Option String :=
  let m := model.toLower
  if (m.splitOn "claude").length > 1 then some "Claude"
  else if (m.splitOn "gpt").length > 1 then some "GPT-OSS"
  else if (m.splitOn "image").length > 1 then some "Image"
  else if (m.splitOn "gemini").length > 1 && (m.splitOn "pro").length > 1 then some "Gemini Pro"
  else if (m.splitOn "gemini").length > 1 && (m.splitOn "flash").length > 1 then some "Gemini Flash"
  else if (m.splitOn "gemini").length > 1 then some "Gemini"
  else if m.startsWith "agy-" then some "Gemini Agent"
  else none

/-- `retrieveUserQuota` fallback: per-model buckets merged into one window per model family.
    Google omits a zero remaining fraction, so a bucket with a reset but no figure is spent. -/
def parseAntigravityQuota (payload : JVal) : Array JVal := Id.run do
  let mut wins : Array (String × Nat × Option UInt64) := #[]
  for bucket in (payload.fieldArr? "buckets").getD #[] do
    let some label := (antigravityBucketModelId? bucket).bind antigravityFamily? | continue
    let reset := antigravityReset? bucket
    let remaining? : Option Nat := match bucket.field? "remainingFraction", reset with
      | some (.num raw), _ => antigravityFractionMicros? raw
      | _, some _ => some 0
      | _, none => none
    let some remaining := remaining? | continue
    let used := antigravityUsedTenths remaining
    if reset.isNone && used == 0 then continue
    match wins.findIdx? (·.1 == label) with
    | some i =>
      let (_, u, r) := wins[i]!
      let r' := match r, reset with
        | some a, some b => some (min a b)
        | a, b => a <|> b
      wins := wins.set! i (label, max u used, r')
    | none => wins := wins.push (label, used, reset)
  return wins.map fun (l, u, r) => antigravityWindowJv l u r

/-- Convert rendered `antigravity_windows` entries into `optimize` windows + `primary_window`. -/
def antigravityOptimizeWindows (windows : Array JVal) : Array JVal × JVal := Id.run do
  let slugify (s : String) : String :=
    let chars := s.toLower.toList.map fun c =>
      if ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') then c else '_'
    let parts := (String.ofList chars).splitOn "_" |>.filter (!·.isEmpty)
    if parts.isEmpty then "antigravity" else String.intercalate "_" parts
  let mut optWins : Array JVal := #[]
  for w in windows do
    let lbl := (w.fieldStr? "label").getD "Quota"
    let pctStr := match (w.field? "used_percent").bind jvalNumRaw? with
      | some raw => raw
      | none => if (w.field? "reset_at").isSome then "100" else "0"
    let low := lbl.toLower
    let winSecs : Nat :=
      if (low.splitOn "weekly").length > 1 then 604800
      else if (low.splitOn "daily").length > 1 then 86400
      else 18000
    let resetIso? := ((w.field? "reset_at").bind jvalEpochSec?).map formatEpochIso8601Utc
    optWins := optWins.push (buildOptimizeWindow (slugify lbl) lbl "quota_pct" "antigravity_quota" pctStr winSecs resetIso?)
  return (optWins, selectPrimaryOptimizeWindow optWins)

/-- `seven_day_<model>` objects of Anthropic's OAuth usage (`{utilization, resets_at}`, percent)
    as `{label: "<Model> · Weekly", used_percent, reset_at?}`. Unknown model keys pass through,
    so a newly metered model appears without a client change. -/
def anthropicModelWindows (usage : JVal) : Array JVal := Id.run do
  let .obj fields := usage | return #[]
  let mut out : Array JVal := #[]
  for (key, v) in fields do
    if !key.startsWith "seven_day_" || key == "seven_day_oauth_apps" then continue
    let some pct := (v.field? "utilization").bind jvalNumRaw? | continue
    let model := (key.drop 10).toString.replace "_" " "
    let label := (model.capitalize) ++ " · Weekly"
    let base := #[("label", JVal.str label), ("used_percent", JVal.num pct)]
    let reset? := (v.fieldStr? "resets_at").bind parseIso8601EpochU64?
    out := out.push (.obj (match reset? with
      | some r => base.push ("reset_at", JVal.num (toString r))
      | none => base))
  return out

/-- Pure Muse Code usage projector (`POST https://api.meta.ai/muse-code/key`).
    Never fabricates `muse_subscription_active = true` or 0% windows when idle. -/
def projectMuseCodeUsage (body : JVal) : Array (String × JVal) × Array JVal × JVal := Id.run do
  let mut fields : Array (String × JVal) := #[]
  let mut windows : Array JVal := #[]
  if let some tier := (body.fieldStr? "subs_tier_name").map (·.trimAscii.toString) then
    if !tier.isEmpty then
      fields := fields.push ("muse_plan", .str tier)
  if let some active := (body.fieldBool? "is_subs_active").orElse (fun _ => body.fieldBool? "subscription_active") then
    fields := fields.push ("muse_subscription_active", .bool active)
  let usage := body.fieldOrNull "subs_usage"
  let mut hasAnyWindow := false
  if let some w5 := usage.field? "window" then
    if let some pctRaw := (w5.field? "used_percent").bind jvalNumRaw? then
      hasAnyWindow := true
      fields := fields.push ("muse_5h_used_percent", .num pctRaw)
      let resetSec? := (w5.field? "resets_at").bind jvalEpochSec?
      if let some r := resetSec? then
        fields := fields.push ("muse_5h_reset", JVal.uint64 r)
      let resetIso? := resetSec?.map formatEpochIso8601Utc
      windows := windows.push (buildOptimizeWindow "muse_5h" "5-hour" "tokens" "muse_code" pctRaw 18000 resetIso?)
  if let some ww := usage.field? "weekly" then
    if let some pctRaw := (ww.field? "used_percent").bind jvalNumRaw? then
      hasAnyWindow := true
      fields := fields.push ("muse_weekly_used_percent", .num pctRaw)
      let resetSec? := (ww.field? "resets_at").bind jvalEpochSec?
      if let some r := resetSec? then
        fields := fields.push ("muse_weekly_reset", JVal.uint64 r)
      let resetIso? := resetSec?.map formatEpochIso8601Utc
      windows := windows.push (buildOptimizeWindow "muse_weekly" "weekly" "tokens" "muse_code" pctRaw 604800 resetIso?)
  if !hasAnyWindow then
    fields := fields.push ("usage_note", .str "No Muse Code usage in the current window.")
  return (fields, windows, selectPrimaryOptimizeWindow windows)

private def formatKimiMembershipLevel (raw : String) : Option String :=
  let t := raw.trimAscii.toString
  if t.isEmpty then none
  else
    let stripped := if t.toUpper.startsWith "LEVEL_" then (t.drop 6).toString else t
    let words := (stripped.replace "_" " ").splitOn " " |>.filter (!·.isEmpty)
    if words.isEmpty then none
    else some (String.intercalate " " (words.map fun w => w.toLower.capitalize))

/-- Length of a Kimi `window` object in minutes (`duration` + `timeUnit`); an unknown unit counts as hours. -/
private def kimiWindowMinutes? (win : JVal) : Option Nat :=
  ((win.field? "duration").bind jvalNatFlex?).map fun dur =>
    let unit := ((win.fieldStr? "timeUnit").orElse (fun _ => win.fieldStr? "time_unit") |>.getD "").toUpper
    let has (s : String) : Bool := (unit.splitOn s).length > 1
    if has "MINUTE" then dur
    else if has "HOUR" then dur * 60
    else if has "DAY" then dur * 1440
    else if has "WEEK" then dur * 10080
    else dur * 60

private def classifyKimiMinutes (minutes : Nat) : String :=
  if 294 < minutes && minutes < 306 then "5h"
  else if minutes ≥ 8640 then "weekly"
  else "other"

private def classifyKimiLabel (label : String) : String :=
  let l := label.toLower
  let has (s : String) : Bool := (l.splitOn s).length > 1
  if has "5h" || has "5-hour" || has "5 hour" || has "300m" || has "five" then "5h"
  else if l == "all" || has "week" || has "7d" || has "7-day" then "weekly"
  else "other"

/-- `"5h"`, `"weekly"` or `"other"`: the entry's `window` length when it has one, else its names. -/
private def classifyKimiEntry (entry : JVal) (label : String) : String :=
  match (entry.field? "window").bind kimiWindowMinutes? with
  | some minutes => classifyKimiMinutes minutes
  | none =>
    let name := ((entry.fieldStr? "name").orElse (fun _ => (entry.fieldStr? "type").orElse (fun _ => entry.fieldStr? "model_name")) |>.getD "")
    let kind := classifyKimiLabel name
    if kind != "other" then kind else classifyKimiLabel label

/-- Label of `limits[idx]` from its `window`; never a guessed 5h/weekly name. -/
private def kimiLimitLabel (item : JVal) (idx : Nat) : String :=
  let fallback := s!"Limit {idx + 1}"
  match item.field? "window" with
  | none => fallback
  | some win =>
    match kimiWindowMinutes? win with
    | none => fallback
    | some minutes =>
      let kind := classifyKimiMinutes minutes
      if kind == "5h" then "5h"
      else if kind == "weekly" then "Weekly"
      else
        let dur := ((win.field? "duration").bind jvalNumRaw?).getD ""
        let unit := ((win.fieldStr? "timeUnit").orElse (fun _ => win.fieldStr? "time_unit") |>.getD "").trimAscii.toString
        (s!"{dur} {unit}").trimAscii.toString

/-- One Kimi quota window as the vendor reported it. Absent values stay absent. -/
private structure KimiWindow where
  label       : String
  kind        : String := "other"
  used?       : Option String := none
  limit?      : Option String := none
  remaining?  : Option String := none
  usedTenths? : Option Nat := none
  reset?      : Option UInt64 := none
  deriving Inhabited

/-- Read one window from a `data[]` item, the `usage` object or a `limits[]` entry (its `detail`
    when present). `none` when it reports no used, limit, remaining or percentage value. -/
private def kimiWindowFrom? (entry : JVal) (defaultLabel : String) (nowSec : UInt64) : Option KimiWindow := Id.run do
  let detail := (entry.field? "detail").getD entry
  let raw (keys : Array String) : Option String := keys.findSome? fun k => (detail.field? k).bind jvalNumRaw?
  let nat (keys : Array String) : Option Nat := keys.findSome? fun k => (detail.field? k).bind jvalNatFlex?
  let limitKeys := #["limit", "limit_amount", "total"]
  let remainingKeys := #["remaining", "left", "remain"]
  let usedKeys := #["used", "used_amount", "consumed", "current"]
  let derivedUsed? : Option Nat :=
    match nat limitKeys, nat remainingKeys with
    | some lim, some rem => some (lim - rem)
    | _, _ => none
  let usedNat? := (nat usedKeys).orElse fun _ => derivedUsed?
  let used? := (raw usedKeys).orElse fun _ => derivedUsed?.map toString
  let reported? := ((raw #["used_percent", "usedPercent", "percentage", "percent"]).bind parseNumTenths?).map (min · 1000)
  let usedTenths? : Option Nat := reported?.orElse fun _ =>
    match usedNat?, nat limitKeys with
    | some u, some lim => if lim > 0 then some (min ((u * 1000 + lim / 2) / lim) 1000) else none
    | _, _ => none
  if used?.isNone && (raw limitKeys).isNone && (raw remainingKeys).isNone && usedTenths?.isNone then return none
  let named? := #["name", "title", "model_name"].findSome? fun k =>
    ((detail.fieldStr? k).map (·.trimAscii.toString)).filter (fun s => !s.isEmpty && s != "all")
  let reset? : Option UInt64 :=
    ((detail.field? "resetTime").orElse fun _ =>
     (detail.field? "reset_at").orElse fun _ =>
     (detail.field? "reset_time").orElse fun _ =>
     (detail.field? "nextResetTime").orElse fun _ =>
     (entry.field? "resetTime").orElse fun _ =>
     (entry.field? "reset_at").orElse fun _ =>
     entry.field? "reset_time").bind jvalEpochSec?
    <|> ((detail.fieldNat? "reset_in").orElse (fun _ => entry.fieldNat? "reset_in")).map (fun s => nowSec + s.toUInt64)
  return some {
    label := named?.getD defaultLabel
    used? := used?
    limit? := raw limitKeys
    remaining? := raw remainingKeys
    usedTenths? := usedTenths?
    reset? := reset?
  }

private def kimiWindowJv (w : KimiWindow) : JVal := Id.run do
  let mut fields : Array (String × JVal) := #[("label", .str w.label)]
  if let some v := w.used? then fields := fields.push ("used", .num v)
  if let some v := w.limit? then fields := fields.push ("limit", .num v)
  if let some v := w.remaining? then fields := fields.push ("remaining", .num v)
  if let some tenths := w.usedTenths? then
    fields := fields.push ("used_percent", .num (formatTenthsPct tenths))
    fields := fields.push ("remaining_percent", .num (formatTenthsPct (1000 - min tenths 1000)))
  if let some r := w.reset? then fields := fields.push ("reset_at", JVal.uint64 r)
  return .obj fields

/-- What the Inference row says for a Kimi login without an active Kimi Code subscription. -/
def kimiNoPlanMessage : String := "Kimi Code subscription inactive"

/-- Pure Kimi Coding usage projector (`GET https://api.kimi.com/coding/v1/usages`).
    Reads both payload families: a `data[]` list of windows, or `usage` (the weekly window) plus
    `limits[]`. Every reported window is kept in `kimi_windows` with the vendor's own label; the
    first 5-hour and first weekly window also fill the `kimi_5h_*` / `kimi_weekly_*` scalars and
    lead the list. A window that is neither is never renamed 5h or weekly. -/
def projectKimiUsage (body : JVal) (nowSec : UInt64 := 0) : Array (String × JVal) × Array JVal × JVal := Id.run do
  let mut fields : Array (String × JVal) := #[]
  let mut optWins : Array JVal := #[]
  let plan? : Option String :=
    (((body.field? "user").bind (·.field? "membership")).bind (·.fieldStr? "level")).bind formatKimiMembershipLevel
    <|> (body.fieldStr? "plan").orElse (fun _ => (body.fieldStr? "tier").orElse (fun _ => body.fieldStr? "plan_type"))
    <|> (body.field? "data").bind (·.fieldStr? "plan")
  if let some p := plan? then
    if !p.trimAscii.isEmpty then
      fields := fields.push ("kimi_plan", .str p.trimAscii.toString)

  let mut rows : Array KimiWindow := #[]
  match body.field? "data" with
  | some (.arr items) =>
    for item in items do
      let fallback := if item.fieldStr? "model_name" == some "all" then "Weekly" else "Quota"
      if let some w := kimiWindowFrom? item fallback nowSec then
        rows := rows.push { w with kind := classifyKimiEntry item w.label }
  | _ =>
    if let some usage := body.field? "usage" then
      if let some w := kimiWindowFrom? usage "Weekly" nowSec then
        rows := rows.push { w with kind := "weekly" }
    let limits := (body.fieldArr? "limits").getD #[]
    for idx in [0:limits.size] do
      let item := limits[idx]!
      let label := kimiLimitLabel item idx
      if let some w := kimiWindowFrom? item label nowSec then
        rows := rows.push { w with kind := classifyKimiEntry item label }

  let fiveIdx? := rows.findIdx? (·.kind == "5h")
  let weeklyIdx? := rows.findIdx? (·.kind == "weekly")
  let mut ordered : Array KimiWindow := #[]

  if let some w := fiveIdx?.bind (rows[·]?) then
    ordered := ordered.push w
    if let some tenths := w.usedTenths? then
      let usedStr := formatTenthsPct tenths
      fields := fields.push ("kimi_5h_used_percent", .num usedStr)
      fields := fields.push ("kimi_5h_remaining_percent", .num (formatTenthsPct (1000 - min tenths 1000)))
      optWins := optWins.push (buildOptimizeWindow "kimi_5h" "5-hour" "requests" "kimi_usage" usedStr 18000 (w.reset?.map formatEpochIso8601Utc))
    if let some r := w.reset? then
      fields := fields.push ("kimi_5h_reset", JVal.uint64 r)

  if let some w := weeklyIdx?.bind (rows[·]?) then
    ordered := ordered.push w
    if let some tenths := w.usedTenths? then
      let usedStr := formatTenthsPct tenths
      fields := fields.push ("kimi_weekly_used_percent", .num usedStr)
      fields := fields.push ("kimi_weekly_remaining_percent", .num (formatTenthsPct (1000 - min tenths 1000)))
      optWins := optWins.push (buildOptimizeWindow "kimi_weekly" "weekly" "requests" "kimi_usage" usedStr 604800 (w.reset?.map formatEpochIso8601Utc))
    if let some r := w.reset? then
      fields := fields.push ("kimi_weekly_reset", JVal.uint64 r)

  for idx in [0:rows.size] do
    if some idx != fiveIdx? && some idx != weeklyIdx? then
      ordered := ordered.push rows[idx]!

  if !ordered.isEmpty then
    fields := fields.push ("kimi_windows", .arr (ordered.map kimiWindowJv))
  -- `{}` (no plan, no window) is what Kimi answers for a login without an active Kimi Code
  -- subscription; such a login is refused with `403 permission_denied_error`, never healthy.
  if fields.isEmpty then
    fields := fields.push ("kimi_subscription_active", .bool false)
    fields := fields.push ("error", .str kimiNoPlanMessage)
  return (fields, optWins, selectPrimaryOptimizeWindow optWins)

/-- The usage `status` for a Kimi login whose usage payload reports neither a plan nor a window. -/
def kimiUsageStatus (fields : Array (String × JVal)) : String :=
  if fields.any (fun f => f.1 == "kimi_subscription_active" && f.2 == .bool false) then "no_plan"
  else "connected"

/-- Pure xAI / Grok billing + settings projector. -/
def projectXaiBillingUsage (billing : JVal) (settings? : Option JVal := none) : Array (String × JVal) × Array JVal × JVal := Id.run do
  let mut fields : Array (String × JVal) := #[]
  let mut optWins : Array JVal := #[]
  let cfg := (billing.field? "config").getD billing
  let plan? : Option String :=
    (settings?.bind (fun s => (s.fieldStr? "subscription_tier_display").orElse (fun _ => (s.fieldStr? "plan").orElse (fun _ => s.fieldStr? "tier"))))
    <|> (billing.fieldStr? "subscription_tier_display").orElse (fun _ => (billing.fieldStr? "plan").orElse (fun _ => billing.fieldStr? "tier"))
    <|> (cfg.fieldStr? "subscription_tier_display")
  if let some p := plan? then
    if !p.trimAscii.isEmpty then
      fields := fields.push ("xai_plan", .str p.trimAscii.toString)

  let period := (cfg.field? "currentPeriod").orElse (fun _ => (billing.field? "currentPeriod").orElse (fun _ => billing.field? "billingCycle")) |>.getD cfg
  let startSec? := ((period.field? "start").orElse (fun _ => period.field? "billingPeriodStart")).bind jvalEpochSec?
  let endSec? := ((period.field? "end").orElse (fun _ => (period.field? "billingPeriodEnd").orElse (fun _ => cfg.field? "billingPeriodEnd"))).bind jvalEpochSec?

  let spanSecs? : Option UInt64 :=
    match startSec?, endSec? with
    | some s, some e => if e > s then some (e - s) else none
    | _, _ => none

  let creditLabel : String :=
    match spanSecs? with
    | some span =>
      if span >= 5 * 86400 && span <= 9 * 86400 then "Weekly"
      else if span >= 20 * 86400 && span <= 35 * 86400 then "Monthly"
      else "Credits"
    | none => "Credits"

  let onDemandUsed? := ((cfg.field? "onDemandUsed").orElse (fun _ => billing.field? "onDemandUsed")).bind jvalNumRaw?
  let onDemandCap? := ((cfg.field? "onDemandCap").orElse (fun _ => billing.field? "onDemandCap")).bind jvalNumRaw?
  if let some u := onDemandUsed? then fields := fields.push ("xai_on_demand_used", .num u)
  if let some c := onDemandCap? then fields := fields.push ("xai_on_demand_cap", .num c)

  let explicitPct? : Option String :=
    ((cfg.field? "creditUsagePercent").orElse fun _ =>
     (billing.field? "creditUsagePercent").orElse fun _ =>
     (cfg.field? "used_percent").orElse fun _ =>
     billing.field? "used_percent").bind jvalNumRaw?

  let computedPct? : Option String := Id.run do
    let tenthsOf (v? : Option JVal) : Option Nat := v?.bind jvalNumRaw? |>.bind parseNumTenths?
    if let (some u, some c) := (tenthsOf ((cfg.field? "onDemandUsed").orElse (fun _ => billing.field? "onDemandUsed")),
                                tenthsOf ((cfg.field? "onDemandCap").orElse (fun _ => billing.field? "onDemandCap"))) then
      if c > 0 && explicitPct?.isNone then
        return some (formatTenthsPct ((u * 1000 + c / 2) / c))
    if let (some u, some lim) := (tenthsOf ((billing.field? "usage").bind (·.field? "totalUsed")),
                                  tenthsOf (billing.field? "monthlyLimit")) then
      if lim > 0 then
        return some (formatTenthsPct ((u * 1000 + lim / 2) / lim))
    if endSec?.isSome then
      return some "0"
    return none

  if let some pctRaw := explicitPct? <|> computedPct? then
    let tenths := (parseNumTenths? pctRaw).getD 0
    let remStr := formatTenthsPct (1000 - min tenths 1000)
    let winSecs := (spanSecs?.map (·.toNat)).getD 2592000
    fields := fields.push ("xai_credit_label", .str creditLabel)
    fields := fields.push ("xai_credit_used_percent", .num pctRaw)
    fields := fields.push ("xai_credit_remaining_percent", .num remStr)
    if let some r := endSec? then
      fields := fields.push ("xai_credit_reset", JVal.uint64 r)
    if let some sp := spanSecs? then
      fields := fields.push ("xai_credit_window_seconds", JVal.uint64 sp)
    optWins := optWins.push (buildOptimizeWindow "xai_credits" creditLabel.toLower "credits" "xai" pctRaw winSecs (endSec?.map formatEpochIso8601Utc))

  return (fields, optWins, selectPrimaryOptimizeWindow optWins)

/-- Pure MiniMax Coding Plan / Token Plan usage projector (`GET https://www.minimax.io/v1/api/openplatform/coding_plan/remains`).
    Note: MiniMax API's `current_interval_usage_count` and `current_weekly_usage_count` are REMAINING counts! -/
def projectMinimaxUsage (body : JVal) : Array (String × JVal) × Array JVal × JVal := Id.run do
  let baseResp := body.fieldOrNull "base_resp"
  let statusCode := (baseResp.fieldInt? "status_code").getD 0
  if statusCode == 2062 then
    return (#[("usage_note", .str "No active Token Plan subscription for this API key.")], #[], .null)
  if statusCode != 0 then
    return (#[("usage_note", .str "Token Plan usage unavailable for this API key.")], #[], .null)

  let remains := (body.fieldArr? "model_remains").getD #[]
  if remains.isEmpty then
    return (#[("usage_note", .str "No active Token Plan subscription for this API key.")], #[], .null)

  let mut modelUsage : Array JVal := #[]
  let mut primaryEntry? : Option JVal := none
  for item in remains do
    let mName := (item.fieldStr? "model_name").getD "unknown"
    if primaryEntry?.isNone || mName == "general" then
      primaryEntry? := some item
    let intRemPct : Nat :=
      if let some p := item.fieldNat? "current_interval_remaining_percent" then min p 100
      else
        let tot := (item.fieldNat? "current_interval_total_count").getD 0
        let remCnt := (item.fieldNat? "current_interval_usage_count").getD 0
        if tot > 0 then min ((remCnt * 100 + tot / 2) / tot) 100 else 100
    let wkRemPct : Nat :=
      if let some p := item.fieldNat? "current_weekly_remaining_percent" then min p 100
      else
        let tot := (item.fieldNat? "current_weekly_total_count").getD 0
        let remCnt := (item.fieldNat? "current_weekly_usage_count").getD 0
        if tot > 0 then min ((remCnt * 100 + tot / 2) / tot) 100 else 100
    let intResetSec : UInt64 := ((item.field? "end_time").bind jvalEpochSec?).getD 0
    let wkResetSec : UInt64 := ((item.field? "weekly_end_time").bind jvalEpochSec?).getD 0
    modelUsage := modelUsage.push (.obj #[
      ("model", .str mName),
      ("interval_remaining_percent", JVal.nat intRemPct),
      ("weekly_remaining_percent", JVal.nat wkRemPct),
      ("interval_reset", JVal.uint64 intResetSec),
      ("weekly_reset", JVal.uint64 wkResetSec)
    ])

  let mut fields : Array (String × JVal) := #[]
  let mut optWins : Array JVal := #[]
  let primary? :=
    (modelUsage.find? (fun m => (m.fieldStr? "model").getD "" == "general")).orElse (fun _ => modelUsage[0]?)
  if let some first := primary? then
    let intRem := (first.fieldNat? "interval_remaining_percent").getD 100
    let wkRem := (first.fieldNat? "weekly_remaining_percent").getD 100
    let intRst := (first.fieldUInt64? "interval_reset").getD 0
    let wkRst := (first.fieldUInt64? "weekly_reset").getD 0
    fields := fields.push ("minimax_interval_remaining_percent", JVal.nat intRem)
    if intRst > 0 then fields := fields.push ("minimax_interval_reset", JVal.uint64 intRst)
    fields := fields.push ("minimax_weekly_remaining_percent", JVal.nat wkRem)
    if wkRst > 0 then fields := fields.push ("minimax_weekly_reset", JVal.uint64 wkRst)
    fields := fields.push ("model_usage", .arr modelUsage)
    let used5h := toString (100 - min intRem 100)
    let usedWk := toString (100 - min wkRem 100)
    optWins := optWins.push (buildOptimizeWindow "minimax_5h" "5-hour" "prompts" "minimax_coding_plan" used5h 18000 (if intRst > 0 then some (formatEpochIso8601Utc intRst) else none))
    optWins := optWins.push (buildOptimizeWindow "minimax_weekly" "weekly" "prompts" "minimax_coding_plan" usedWk 604800 (if wkRst > 0 then some (formatEpochIso8601Utc wkRst) else none))

  return (fields, optWins, selectPrimaryOptimizeWindow optWins)

/-- Pure Z.ai quota monitor projector (`GET https://api.z.ai/api/monitor/usage/quota/limit`). -/
def projectZaiUsage (body : JVal) : Array (String × JVal) × Array JVal × JVal := Id.run do
  let mut fields : Array (String × JVal) := #[]
  let mut optWins : Array JVal := #[]
  let dObj := (body.field? "data").getD body
  if let some lvl := (dObj.fieldStr? "level").map (·.trimAscii.toString) then
    if !lvl.isEmpty then
      fields := fields.push ("zai_plan", .str lvl)
  let mut has5h := false
  let mut hasWeekly := false
  for lim in (dObj.fieldArr? "limits").getD #[] do
    let lType := (lim.fieldStr? "type").getD ""
    let pct? := (lim.field? "percentage").bind jvalNumRaw?
    let resetSec? := (lim.field? "nextResetTime").bind jvalEpochSec?
    let unit := (lim.fieldNat? "unit").getD 0
    let num := (lim.fieldNat? "number").getD 0
    if lType == "TOKENS_LIMIT" || lType.isEmpty then
      if let some pct := pct? then
        if (unit == 3 && num == 5) || (unit == 0 && num == 0 && !has5h) then
          has5h := true
          fields := fields.push ("zai_5h_used_percent", .num pct)
          if let some r := resetSec? then fields := fields.push ("zai_5h_reset", JVal.uint64 r)
          optWins := optWins.push (buildOptimizeWindow "zai_5h" "5-hour" "tokens" "zai_quota_limit" pct 18000 (resetSec?.map formatEpochIso8601Utc))
        else if unit == 6 && num == 1 then
          hasWeekly := true
          fields := fields.push ("zai_weekly_used_percent", .num pct)
          if let some r := resetSec? then fields := fields.push ("zai_weekly_reset", JVal.uint64 r)
          optWins := optWins.push (buildOptimizeWindow "zai_weekly" "weekly" "tokens" "zai_quota_limit" pct 604800 (resetSec?.map formatEpochIso8601Utc))
        else if !has5h && !hasWeekly then
          fields := fields.push ("zai_tokens_percentage", .num pct)
          if let some r := resetSec? then fields := fields.push ("zai_tokens_reset", JVal.uint64 r)
          optWins := optWins.push (buildOptimizeWindow "zai_tokens" "tokens" "tokens" "zai_quota_limit" pct 18000 (resetSec?.map formatEpochIso8601Utc))
    else if lType == "TIME_LIMIT" then
      if let some pct := pct? then
        fields := fields.push ("zai_mcp_percentage", .num pct)
        if let some r := resetSec? then fields := fields.push ("zai_mcp_reset", JVal.uint64 r)
  return (fields, optWins, selectPrimaryOptimizeWindow optWins)

/-- Pure Antigravity `loadCodeAssist` plan & verification projector.
    Never fabricates `"Pro"` when `paidTier.name` and `currentTier.name` are absent. -/
def projectAntigravityAssist (aJv : JVal) : Option String × Bool := Id.run do
  let tierName (k : String) : Option String :=
    ((aJv.field? k).bind (·.fieldStr? "name")).map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let plan? := tierName "paidTier" <|> tierName "currentTier"
  let projStr :=
    ((aJv.fieldStr? "cloudaicompanionProject").orElse fun _ =>
      (aJv.field? "cloudaicompanionProject").bind (·.fieldStr? "id")).getD ""
  let hasProject := !projStr.trimAscii.isEmpty
  let ineligible := ((aJv.fieldArr? "ineligibleTiers").getD #[]).size > 0
  let hasTierObj :=
    (match aJv.field? "currentTier" with | some (.obj _) => true | _ => false) ||
    (match aJv.field? "paidTier" with | some (.obj _) => true | _ => false)
  let needsVerification := !hasProject && ineligible && !hasTierObj
  return (plan?, needsVerification)

/-- Parsed CLIProxyAPI `/v0/management/auth-files` entry used internally to join sidecar
    parked credentials onto Core provider rows without exposing `name` or `email` on any
    API response. -/
private structure SidecarAuthFileEntry where
  name : String
  provider : String
  email : String := ""
  disabled : Bool := false
  needsReauth : Bool := false
  loginReason : UInt8 := 0
  remainingSecs : UInt64 := 0
  retryAt? : Option String := none
  reason? : Option String := none
  /-- Google refused this login until its owner verifies the account (a proxied Cloud Code
      403 `VALIDATION_REQUIRED` recorded by the sidecar). -/
  needsVerification : Bool := false
  /-- Google's `https://` verification link for that refusal, when it sent one. -/
  verificationUrl? : Option String := none
  deriving Inhabited

/-- Read a Cloud Code verification refusal from a sidecar auth-file `status_message` (the
    refusal as a JSON object, or the JSON string CLIProxyAPI stores). `some url?` only for a
    403 whose details carry reason `VALIDATION_REQUIRED` in domain `cloudcode-pa.googleapis.com`;
    the message text is never matched. The link is kept only when it is a plain `https://` URL. -/
def antigravityValidationRequired? (statusMessage : JVal) : Option (Option String) := do
  let body ← match statusMessage with
    | .str raw => (OrbBin.Json.parse raw).toOption
    | .obj _ => some statusMessage
    | _ => none
  let err ← body.field? "error"
  if err.fieldNat? "code" != some 403 then none
  let detail ← ((err.fieldArr? "details").getD #[]).find? fun d =>
    d.fieldStr? "reason" == some "VALIDATION_REQUIRED" &&
    d.fieldStr? "domain" == some "cloudcode-pa.googleapis.com"
  let url? := ((detail.field? "metadata").bind (·.fieldStr? "validation_url")).filter fun u =>
    u.startsWith "https://" && u.length ≤ 2048 && u.all (fun ch => ch.val > 32 && ch.val < 127)
  return url?

private def validSidecarReasonSlug (s : String) : Bool :=
  1 ≤ s.length && s.length ≤ 40 &&
  s.all (fun c => ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') || c == '_')

private def validSidecarRetryAt (s : String) : Bool :=
  1 ≤ s.length && s.length ≤ 35 &&
  s.all (fun c => ('0' ≤ c && c ≤ '9') || c == '-' || c == ':' || c == 'T' || c == 'Z' || c == '+' || c == '.')

/-- Read CLIProxyAPI `/v0/management/auth-files` with a strict 2-second timeout.
    Any transport error, missing management key, or malformed payload degrades to `#[]`. -/
private def fetchSidecarAuthFiles (http : UsageHttp := liveUsageHttp) : IO (Array SidecarAuthFileEntry) := do
  let mgmtBase ← resolveCliProxyBaseUrl
  let some mgmtKey ← resolveCliProxyMgmtKey?
    | return #[]
  match ← http "GET" s!"{mgmtBase}/v0/management/auth-files" (some mgmtKey) none #[] 2000 262144 with
  | .ok (200, _, some jv) =>
    let files := (jv.fieldArr? "files").getD #[]
    let mut out : Array SidecarAuthFileEntry := #[]
    for f in files do
      let name := (f.fieldStr? "name").getD ""
      let prov := ((f.fieldStr? "provider").orElse (fun _ => f.fieldStr? "type")).getD "" |>.trimAscii.toString.toLower
      if !name.isEmpty && !prov.isEmpty then
        let email := ((f.fieldStr? "email").getD "").trimAscii.toString
        let disabled := (f.fieldBool? "disabled").getD false
        let status := (f.fieldStr? "status").getD ""
        let message := (f.fieldStr? "status_message").getD ""
        let refreshFailed := isAuthRejection 0 status message
        let validation? := if prov == "antigravity" then (f.field? "status_message").bind antigravityValidationRequired? else none
        let cds := (f.fieldArr? "cooldowns").getD #[]
        let mut bestRem : UInt64 := 0
        let mut bestRetry? : Option String := none
        let mut bestReason? : Option String := none
        for cd in cds do
          let rem := (cd.fieldUInt64? "remaining_seconds").getD 0
          if rem > bestRem then
            bestRem := rem
            bestRetry? := (cd.fieldStr? "retry_at").filter validSidecarRetryAt
            bestReason? := (cd.fieldStr? "reason").filter validSidecarReasonSlug
        let loginReason := Orb.Kernel.providerLoginReason refreshFailed disabled
          (status == "expired" || (message.splitOn "token_expired").length > 1)
          (bestRem > 0 && (bestReason? == some "quota_exhausted" ||
            bestReason? == some "credential_quota" || bestReason? == some "quota"))
        out := out.push {
          name := name
          provider := prov
          email := email
          disabled := disabled
          needsReauth := loginReason == 1 || loginReason == 3
          loginReason := loginReason
          remainingSecs := bestRem
          retryAt? := bestRetry?
          reason? := bestReason?
          needsVerification := validation?.isSome
          verificationUrl? := validation?.join
        }
    return out
  | _ => return #[]

/-- Outcome of one Antigravity Cloud Code call. -/
private inductive AntigravityCall where
  | ok (body : JVal)
  /-- The access token Core read was refused. CLIProxyAPI owns its renewal. -/
  | unauthorized
  | unavailable (reason : String)

private def antigravityCall (http : UsageHttp) (token method : String) (body : JVal) (maxBytes : Nat) : IO AntigravityCall := do
  match ← http "POST" s!"https://cloudcode-pa.googleapis.com/v1internal:{method}" (some token) (some body)
      #[("User-Agent", "antigravity")] 10000 maxBytes with
  | .ok (code, _, body?) =>
    if 200 ≤ code && code < 300 then
      match body? with
      | some jv => return .ok jv
      | none => return .unavailable "Unreadable Antigravity quota"
    else if code == 401 || code == 403 then return .unauthorized
    else return .unavailable s!"Antigravity quota returned HTTP {code}"
  | .error _ => return .unavailable "Antigravity quota unreachable"

/-- `retrieveUserQuota` on the daily Cloud Code host, the one the Antigravity app and `agy` call.
    It is where Gemini usage is actually metered: the production host and AICode kept reporting the
    Gemini pool as untouched while requests were refused with `429 Individual quota reached`.
    A transport failure is reported as unavailable, never thrown. -/
private def antigravityDailyQuotaCall (http : UsageHttp) (token : String) (body : JVal) : IO AntigravityCall := do
  try
    match ← http "POST" "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota" (some token) (some body)
        #[("User-Agent", "antigravity")] 10000 1048576 with
    | .ok (code, _, body?) =>
      if 200 ≤ code && code < 300 then
        match body? with
        | some jv => return .ok jv
        | none => return .unavailable "Unreadable Antigravity daily quota"
      else if code == 401 || code == 403 then return .unauthorized
      else return .unavailable s!"Antigravity daily quota returned HTTP {code}"
    | .error _ => return .unavailable "Antigravity daily quota unreachable"
  catch _ => return .unavailable "Antigravity daily quota unreachable"

/-- Antigravity 2.0 / Gemini 4 quota summary endpoint (`GET https://aicode.googleapis.com/v1alpha:fetchQuotaStatus`). -/
private def antigravityAicodeQuotaCall (http : UsageHttp) (token : String) : IO AntigravityCall := do
  match ← http "GET" "https://aicode.googleapis.com/v1alpha:fetchQuotaStatus" (some token) none
      #[("User-Agent", "antigravity")] 10000 1048576 with
  | .ok (code, _, body?) =>
    if 200 ≤ code && code < 300 then
      match body? with
      | some jv => return .ok jv
      | none => return .unavailable "Unreadable Antigravity AICode quota"
    else if code == 401 || code == 403 then return .unauthorized
    else return .unavailable s!"Antigravity AICode quota returned HTTP {code}"
  | .error _ => return .unavailable "Antigravity AICode quota unreachable"

/-- Operator-only host `agy` token fallback when a pre-`aicode` CLIProxyAPI file lacks `https://www.googleapis.com/auth/aicode`
    for the exact same email address. Never read in hermetic tests or for member-added accounts. -/
private def matchingHostAgyToken? (hp : HydratedProvider) : IO (Option String) := do
  if (← isHermeticTestMode) || !hp.createdByUserId.isEmpty then return none
  let wantEmail := hp.accountEmail.trimAscii.toString.toLower
  if wantEmail.isEmpty then return none
  let homeDir := (← IO.getEnv "HOME").getD "/root"
  let fp := System.FilePath.mk s!"{homeDir}/.gemini/antigravity-cli/antigravity-oauth-token"
  if !(← fp.pathExists) then return none
  let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) | return none
  let .ok jv := OrbBin.Json.parse raw | return none
  let fileEmail := ((jv.fieldStr? "id_token_email").getD "").trimAscii.toString.toLower
  if fileEmail != wantEmail then return none
  let tok := (((jv.field? "token").bind (·.fieldStr? "access_token")).getD "").trimAscii.toString
  if tok.isEmpty || tok == hp.oauthToken then return none
  return some tok

def usageWindowAvailability (w : JVal) (nowSec : UInt64) : Orb.LaunchAdmission.Availability := Id.run do
  let rawPct := match w.field? "used_percent" with
    | some (.num raw) => raw.trimAscii.toString
    | some (.str raw) => raw.trimAscii.toString
    | _ => ""
  unless rawPct == "100" || rawPct.startsWith "100." do return .ready
  match (w.fieldUInt64? "reset_at").orElse (fun _ => (w.fieldStr? "resets_at").bind parseIso8601EpochU64?) with
  | some r => return if r > nowSec then .waitUntil r else .ready
  | none => return .unavailable

private def usageWindowExhaustedAt (w : JVal) (nowSec : UInt64) : Bool :=
  usageWindowAvailability w nowSec != .ready

/-- Persist exhausted Antigravity quota windows (e.g. `"Gemini · Weekly"` at 100%) and plan tier
    (`antigravity_plan`) into the sidecar auth file's `sandboxed_gemini_windows` whenever usage is
    read. After a Core restart, `RemoteDispatch.antigravityAvailability` reads
    `sandboxed_gemini_windows` from disk before the in-memory usage cache warms up, so exhausted
    accounts are skipped immediately instead of burning failover turns. -/
def persistAntigravityUsageWindows (oauthFile : String) (payload : JVal) (nowSec : UInt64) : IO Unit := do
  let cleanFile := oauthFile.trimAscii.toString
  if cleanFile.isEmpty then return
  let some (.arr windows) := payload.field? "antigravity_windows" | return
  let isLocalPark (lbl : String) : Bool := lbl == "cli_quota_429" || lbl.startsWith "cli_quota_429:"
  let exhausted := windows.filter fun w =>
    !isLocalPark ((w.fieldStr? "label").getD "") && usageWindowExhaustedAt w nowSec
  for dir in ← candidateCliProxyAuthDirs do
    let fp := System.FilePath.mk s!"{dir}/{cleanFile}"
    if ← fp.pathExists then
      if let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) then
        if let .ok jv := OrbBin.Json.parse raw then
          let prevArr : Array JVal := match jv.field? "sandboxed_gemini_windows" with
            | some (.arr ws) => ws
            | some (.obj kvs) => kvs.map Prod.snd
            | _ => #[]
          let keptLocalParks := prevArr.filter fun w =>
            isLocalPark ((w.fieldStr? "label").getD "") && usageWindowExhaustedAt w nowSec
          let nextArr := keptLocalParks ++ exhausted
          let withWins :=
            if nextArr.isEmpty then jv.removeField "sandboxed_gemini_windows"
            else jv.setField "sandboxed_gemini_windows" (.arr nextArr)
          let updated := match payload.fieldStr? "antigravity_plan" with
            | some plan =>
              let p := plan.trimAscii.toString
              if p.isEmpty then withWins else withWins.setField "antigravity_plan" (.str p)
            | none => withWins
          if renderCompact updated != renderCompact jv then
            try IO.FS.writeFile fp (renderCompact updated) catch _ => pure ()
      break

private def vibeApi := "https://console.mistral.ai/api/vibe"

private def vibeUsageUrl :=
  "https://console.mistral.ai/api-ui/trpc/billing.vibeUsage?batch=1&input=%7B%220%22%3A%7B%22json%22%3Anull%2C%22meta%22%3A%7B%22values%22%3A%5B%22undefined%22%5D%2C%22v%22%3A1%7D%7D%7D"

/-- Keep only the two console cookie types needed for read-only Vibe usage. -/
def vibeCookie? (raw : String) : Option (String × String) := do
  guard (raw.length ≤ 16384 && raw.all (fun c => c.val ≥ 32 && c.val < 127))
  let mut parts : Array String := #[]
  let mut csrf : String := ""
  let mut session : Bool := false
  for part in raw.splitOn ";" do
    let fields := part.trimAscii.toString.splitOn "="
    let name : String := fields.headD ""
    let value : String := String.intercalate "=" (fields.drop 1)
    if value.isEmpty || value.contains ' ' then continue
    if name == "csrftoken" then
      guard csrf.isEmpty
      csrf := value
    else if name.startsWith "ory_session_" && name.all (fun (c : Char) => c.isAlphanum || c == '_' || c == '-') then
      session := true
    else continue
    parts := parts.push (name ++ "=" ++ value)
  guard (session && !csrf.isEmpty)
  return (String.intercalate "; " parts.toList, csrf)

private def vibeMonthly? (payload : JVal) : Option (Array (String × JVal)) := do
  let .arr entries := payload | none
  let row ← entries[0]?
  let data := ((row.fieldOrNull "result").fieldOrNull "data").fieldOrNull "json"
  let .num pct ← data.field? "usage_percentage" | none
  let tenths ← parseNumTenths? pct
  guard (!pct.startsWith "-" && tenths ≤ 1000)
  let fields := #[("mistral_monthly_used_percent", JVal.num pct)]
  if let some ts := (data.fieldStr? "reset_at").bind parseIso8601EpochU64? then
    return fields.push ("mistral_monthly_reset", JVal.uint64 ts)
  return fields

private def vibeUsage (http : UsageHttp) (hp : HydratedProvider) : IO (String × Array (String × JVal)) := do
  let mut fields : Array (String × JVal) := #[]
  let mut status := "configured"
  match ← http "GET" (vibeApi ++ "/whoami") (some hp.apiKey) none #[] 6000 65536 with
  | .ok (200, _, some j) =>
    let name := ((j.fieldStr? "plan_name").getD "").trimAscii.toString
    let kind := ((j.fieldStr? "plan_type").getD "").trimAscii.toString
    unless name.isEmpty do
      let plan := if kind.isEmpty then name else kind ++ " · " ++ name
      fields := fields.push ("mistral_plan", .str plan)
      status := "connected"
  | .ok (401, _, _) => status := "needs_reauth"
  | _ => pure ()
  fields := fields.push ("mistral_verified", .bool (status == "connected"))
  let session (state : String) := fields.push ("mistral_usage_session", JVal.str state)
  let some (cookie, csrf) := vibeCookie? hp.mistralCookie | return (status, session "missing")
  let headers := #[("Cookie", cookie), ("X-CSRFToken", csrf), ("Referer", "https://console.mistral.ai/")]
  match ← http "GET" vibeUsageUrl none none headers 6000 131072 with
  | .ok (200, _, some payload) =>
    if let some monthly := vibeMonthly? payload then return (status, session "connected" ++ monthly)
  | .ok (code, _, _) =>
    if code == 401 || code == 403 || code == 200 || (300 ≤ code && code < 400) then
      return (status, session "expired")
  | _ => pure ()
  return (status, fields.push ("usage_note", .str "Mistral usage is temporarily unavailable."))

/-- Read one provider account's usage from its vendor. `http` is the only way out to the vendor
    for the Kimi, Muse Code and Antigravity adapters (and the sidecar row Antigravity joins). -/
def fetchLiveProviderUsage (hp : HydratedProvider) (managementHttp : UsageHttp := liveUsageHttp)
    (resolveTransport? : Option ResolveTransport := none)
    (rawHttp? : Option RawUsageHttp := none) : IO JVal := do
  let http : UsageHttp := match resolveTransport? with
    | none => managementHttp
    | some resolve => fun method url bearer body headers timeoutMs maxBytes =>
      sendJsonRequest method url bearer body headers timeoutMs maxBytes (some resolve)
  let rawReq : RawUsageHttp := match rawHttp? with
    | some rh => rh
    | none => fun method url hdrs body timeoutMs maxBytes =>
      sendRequest (resolveTransport? := resolveTransport?) method url hdrs body timeoutMs maxBytes
  let nowSec ← nowEpoch
  let nowIso := formatEpochIso8601Utc nowSec
  let pType := hp.providerType.toLower
  let hasCreds := hp.hasApiKey || hp.hasOAuth
  let emailJv : JVal := if hp.accountEmail.isEmpty then .null else .str hp.accountEmail

  if !hasCreds then
    return .obj #[
      ("provider_type", .str hp.providerType),
      ("provider_name", .str hp.name),
      ("account_email", emailJv),
      ("status", .str "no_credentials"),
      ("optimize", .obj #[("as_of", .str nowIso), ("primary_window", .null), ("windows", .arr #[])])
    ]

  let mut extraFields : Array (String × JVal) := #[]
  let mut optWindows : Array JVal := #[]
  let mut primaryWin : JVal := .null
  let mut statusStr := "connected"

  if pType == "mistral" && hp.mistralSubscription then
    let (state, fields) ← vibeUsage http hp
    extraFields := fields
    statusStr := state
  -- 1. OpenAI Codex OAuth (`wham/usage`) or OpenAI API Key rate-limit probe
  else if pType == "openai" then
    if hp.hasOAuth && !hp.oauthToken.isEmpty then
      match ← http "GET" "https://chatgpt.com/backend-api/wham/usage" (some hp.oauthToken) none #[] 6000 262144 with
      | .ok (code, _, body?) =>
        extraFields := extraFields.push ("status_code", JVal.nat code)
        if 200 ≤ code && code < 300 then
          if let some wham := body? then
            let (fields, windows, primary) := projectCodexUsage wham
            extraFields := extraFields ++ fields
            optWindows := windows
            primaryWin := primary
          else
            statusStr := "error"
            extraFields := extraFields.push ("error", .str "Unreadable OpenAI usage response")
        else if code == 401 || code == 403 then
          statusStr := "needs_reauth"
          extraFields := extraFields.push ("error", .str s!"OpenAI usage endpoint returned HTTP {code}")
        else if code == 429 then
          optWindows := optWindows.push (buildOptimizeWindow "rate_limit" "Rate Limit" "http_429" "openai_wham" "100.0" 60 none)
          primaryWin := selectPrimaryOptimizeWindow optWindows
        else
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"OpenAI usage endpoint returned HTTP {code}")
      | .error _ =>
        statusStr := "error"
        extraFields := extraFields.push ("error", .str "Failed to reach OpenAI usage API")
    else if !hp.apiKey.isEmpty then
      let hdrs := #[("Authorization", s!"Bearer {hp.apiKey}"), ("Content-Type", "application/json")]
      let probeBody := (renderCompact (.obj #[
        ("model", .str "gpt-4.1-nano"),
        ("max_tokens", JVal.nat 1),
        ("messages", .arr #[.obj #[("role", .str "user"), ("content", .str "hi")]])
      ])).toUTF8
      match ← rawReq "POST" "https://api.openai.com/v1/chat/completions" hdrs probeBody 6000 65536 with
      | .ok resp =>
        extraFields := extraFields.push ("status_code", JVal.nat resp.status)
        if let some org := findHeaderCI? resp.headers "openai-organization" then
          extraFields := extraFields.push ("organization", .str org.trimAscii.toString)
        for (hName, fName) in #[
          ("x-ratelimit-limit-requests", "requests_limit"),
          ("x-ratelimit-remaining-requests", "requests_remaining"),
          ("x-ratelimit-reset-requests", "requests_reset"),
          ("x-ratelimit-limit-tokens", "tokens_limit"),
          ("x-ratelimit-remaining-tokens", "tokens_remaining"),
          ("x-ratelimit-reset-tokens", "tokens_reset")
        ] do
          if let some v := findHeaderCI? resp.headers hName then
            extraFields := extraFields.push (fName, .str v.trimAscii.toString)
        let pushRlWin (key label : String) (winSecs : Nat) (limH remH rstH : String) (wins : Array JVal) : Array JVal :=
          let lim? := (findHeaderCI? resp.headers limH).bind (fun s => s.trimAscii.toString.toNat?)
          let rem? := (findHeaderCI? resp.headers remH).bind (fun s => s.trimAscii.toString.toNat?)
          let rst? := (findHeaderCI? resp.headers rstH).map (·.trimAscii.toString)
          match lim?, rem? with
          | some lim, some rem =>
            if lim > 0 then
              let used := if rem ≥ lim then 0 else lim - rem
              let tenths := Nat.min 1000 ((used * 1000 + lim / 2) / lim)
              wins.push (buildOptimizeWindow key label "rate_limit_headers" "openai_headers" (formatTenthsPct tenths) winSecs rst?)
            else if rem == 0 then
              wins.push (buildOptimizeWindow key label "rate_limit_headers" "openai_headers" "100.0" winSecs rst?)
            else wins
          | none, some 0 =>
            wins.push (buildOptimizeWindow key label "rate_limit_headers" "openai_headers" "100.0" winSecs rst?)
          | _, _ => wins
        optWindows := pushRlWin "requests" "Requests" 60 "x-ratelimit-limit-requests" "x-ratelimit-remaining-requests" "x-ratelimit-reset-requests" optWindows
        optWindows := pushRlWin "tokens" "Tokens" 60 "x-ratelimit-limit-tokens" "x-ratelimit-remaining-tokens" "x-ratelimit-reset-tokens" optWindows
        primaryWin := selectPrimaryOptimizeWindow optWindows
        if resp.status == 401 || resp.status == 403 then
          statusStr := "needs_reauth"
        else if resp.status == 429 then
          -- Even when HTTP 429 omits `x-ratelimit-remaining=0` (e.g., billing hard-cap, Retry-After only,
          -- or daily/budget exhaustion while minute RPM/TPM headers still show >0), record an explicit 0%
          -- exhausted window so health surfaces `remaining_quota_pct=0` and `rate_limited_or_quota`.
          if !optWindows.any (fun w => w.fieldNat? "pct_remaining" == some 0) then
            let retryRst? := (findHeaderCI? resp.headers "retry-after").map (·.trimAscii.toString)
            optWindows := optWindows.push (buildOptimizeWindow "rate_limit" "Rate Limit" "http_429" "openai_headers" "100.0" 60 retryRst?)
            primaryWin := selectPrimaryOptimizeWindow optWindows
        else if resp.status < 200 || resp.status ≥ 300 then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"OpenAI API returned HTTP {resp.status}")
      | .error _ =>
        statusStr := "error"
        extraFields := extraFields.push ("error", .str "Failed to reach OpenAI API")

  -- 2. Anthropic OAuth or API Key
  else if pType == "anthropic" then
    let tok := if !hp.oauthToken.isEmpty then hp.oauthToken else hp.apiKey
    if !tok.isEmpty then
      let hdrs :=
        if !hp.oauthToken.isEmpty then
          #[("Authorization", s!"Bearer {tok}"), ("anthropic-beta", "oauth-2025-04-20"), ("anthropic-version", "2023-06-01"), ("Content-Type", "application/json")]
        else
          #[("x-api-key", tok), ("anthropic-version", "2023-06-01"), ("Content-Type", "application/json")]
      let probeObj : Array (String × JVal) :=
        (if !hp.oauthToken.isEmpty then #[("system", .str "You are Claude Code, Anthropic's official CLI for Claude.")] else #[]) ++
        #[
          ("model", .str "claude-haiku-4-5-20251001"),
          ("max_tokens", JVal.nat 1),
          ("messages", .arr #[.obj #[("role", .str "user"), ("content", .str "hi")]])
        ]
      let probeBody := (renderCompact (.obj probeObj)).toUTF8
      let mut msgProbeErr? : Option String := none
      match ← rawReq "POST" "https://api.anthropic.com/v1/messages" hdrs probeBody 6000 65536 with
      | .ok resp =>
        extraFields := extraFields.push ("status_code", JVal.nat resp.status)
        if let some orgId := findHeaderCI? resp.headers "anthropic-organization-id" then
          extraFields := extraFields.push ("organization_id", .str orgId.trimAscii.toString)
        for (hName, fName) in #[
          ("anthropic-ratelimit-unified-status", "unified_status"),
          ("anthropic-ratelimit-unified-reset", "unified_reset"),
          ("anthropic-ratelimit-unified-5h-status", "unified_5h_status"),
          ("anthropic-ratelimit-unified-7d-status", "unified_7d_status"),
          ("anthropic-ratelimit-unified-representative-claim", "unified_representative_claim"),
          ("anthropic-ratelimit-unified-fallback-percentage", "unified_fallback_pct"),
          ("anthropic-ratelimit-unified-overage-status", "unified_overage_status"),
          ("anthropic-ratelimit-unified-overage-disabled-reason", "unified_overage_disabled_reason"),
          ("anthropic-ratelimit-requests-limit", "requests_limit"),
          ("anthropic-ratelimit-requests-remaining", "requests_remaining"),
          ("anthropic-ratelimit-requests-reset", "requests_reset"),
          ("anthropic-ratelimit-tokens-limit", "tokens_limit"),
          ("anthropic-ratelimit-tokens-remaining", "tokens_remaining"),
          ("anthropic-ratelimit-tokens-reset", "tokens_reset"),
          ("anthropic-ratelimit-input-tokens-limit", "input_tokens_limit"),
          ("anthropic-ratelimit-input-tokens-remaining", "input_tokens_remaining"),
          ("anthropic-ratelimit-output-tokens-limit", "output_tokens_limit"),
          ("anthropic-ratelimit-output-tokens-remaining", "output_tokens_remaining")
        ] do
          if let some v := findHeaderCI? resp.headers hName then
            extraFields := extraFields.push (fName, .str v.trimAscii.toString)
        if let some u5 := findHeaderCI? resp.headers "anthropic-ratelimit-unified-5h-utilization" then
          let u5Trim := u5.trimAscii.toString
          let pct5 := utilizationFractionToPercent u5Trim
          let r5 := (findHeaderCI? resp.headers "anthropic-ratelimit-unified-5h-reset").map (·.trimAscii.toString)
          let r5Iso := (r5.bind fun rv => (jvalEpochSec? (.str rv)).map formatEpochIso8601Utc) <|> r5
          extraFields := extraFields.push ("unified_5h_utilization", .num u5Trim)
          if let some rv := r5 then extraFields := extraFields.push ("unified_5h_reset", .str rv)
          optWindows := optWindows.push (buildOptimizeWindow "5h" "5-hour" "utilization_pct" "anthropic_unified_headers" pct5 18000 r5Iso)
        if let some u7 := findHeaderCI? resp.headers "anthropic-ratelimit-unified-7d-utilization" then
          let u7Trim := u7.trimAscii.toString
          let pct7 := utilizationFractionToPercent u7Trim
          let r7 := (findHeaderCI? resp.headers "anthropic-ratelimit-unified-7d-reset").map (·.trimAscii.toString)
          let r7Iso := (r7.bind fun rv => (jvalEpochSec? (.str rv)).map formatEpochIso8601Utc) <|> r7
          extraFields := extraFields.push ("unified_7d_utilization", .num u7Trim)
          if let some rv := r7 then extraFields := extraFields.push ("unified_7d_reset", .str rv)
          optWindows := optWindows.push (buildOptimizeWindow "7d" "7-day" "utilization_pct" "anthropic_unified_headers" pct7 604800 r7Iso)
        primaryWin := selectPrimaryOptimizeWindow optWindows
        if resp.status == 401 || resp.status == 403 then
          statusStr := "needs_reauth"
        else if resp.status == 429 then
          if !optWindows.any (fun w => w.fieldNat? "pct_remaining" == some 0) then
            let retryRst? := (findHeaderCI? resp.headers "retry-after").map (·.trimAscii.toString)
            optWindows := optWindows.push (buildOptimizeWindow "rate_limit" "Rate Limit" "http_429" "anthropic_headers" "100.0" 60 retryRst?)
            primaryWin := selectPrimaryOptimizeWindow optWindows
        else if resp.status < 200 || resp.status ≥ 300 then
          msgProbeErr? := some s!"Anthropic API returned HTTP {resp.status}"
      | .error _ =>
        msgProbeErr? := some "Failed to reach Anthropic usage API"
      -- Model-specific weekly limits (Opus, Sonnet, Fable, ...) and OAuth 5h/7d fallback when
      -- unified rate-limit headers were omitted or unreachable.
      let mut oauthUsageOk := false
      let mut oauthUsageErr? : Option String := none
      if !hp.oauthToken.isEmpty then
        match ← http "GET" "https://api.anthropic.com/api/oauth/usage"
            (some hp.oauthToken) none #[("anthropic-beta", "oauth-2025-04-20")] 6000 65536 with
        | .ok (code, _, body?) =>
          if 200 ≤ code && code < 300 then
            if let some uJv := body? then
              oauthUsageOk := true
              -- When `/api/oauth/usage` succeeds 200 OK after a non-429 `/v1/messages` failure (`5xx`/network),
              -- clear the stale error `status_code`; preserve HTTP `429` rate-limit status (`HTTP-08`/`PROV06`).
              if msgProbeErr?.isSome then
                extraFields := (extraFields.filter (·.1 != "status_code")).push ("status_code", JVal.nat code)
              let has5h := extraFields.any (·.1 == "unified_5h_utilization")
              if !has5h then
                if let some fh@(.obj _) := uJv.field? "five_hour" then
                  if let some pctRaw := (fh.field? "utilization").bind jvalNumRaw? then
                    if let some fracStr := percentToFractionStr? pctRaw then
                      extraFields := extraFields.push ("unified_5h_utilization", .num fracStr)
                      let rstSec? := (fh.fieldStr? "resets_at").bind parseIso8601EpochU64?
                      if let some rs := rstSec? then extraFields := extraFields.push ("unified_5h_reset", .str (toString rs))
                      optWindows := optWindows.push (buildOptimizeWindow "5h" "5-hour" "utilization_pct" "anthropic_oauth_usage"
                        (formatTenthsPct ((parseNumTenths? pctRaw).getD 0)) 18000 (rstSec?.map formatEpochIso8601Utc))
              let has7d := extraFields.any (·.1 == "unified_7d_utilization")
              if !has7d then
                if let some sd@(.obj _) := uJv.field? "seven_day" then
                  if let some pctRaw := (sd.field? "utilization").bind jvalNumRaw? then
                    if let some fracStr := percentToFractionStr? pctRaw then
                      extraFields := extraFields.push ("unified_7d_utilization", .num fracStr)
                      let rstSec? := (sd.fieldStr? "resets_at").bind parseIso8601EpochU64?
                      if let some rs := rstSec? then extraFields := extraFields.push ("unified_7d_reset", .str (toString rs))
                      optWindows := optWindows.push (buildOptimizeWindow "7d" "7-day" "utilization_pct" "anthropic_oauth_usage"
                        (formatTenthsPct ((parseNumTenths? pctRaw).getD 0)) 604800 (rstSec?.map formatEpochIso8601Utc))
              primaryWin := selectPrimaryOptimizeWindow optWindows
              let wins := anthropicModelWindows uJv
              if !wins.isEmpty then extraFields := extraFields.push ("anthropic_model_windows", .arr wins)
            else
              oauthUsageErr? := some "Unreadable Anthropic OAuth usage response"
          else if (code == 401 || code == 403) && statusStr != "needs_reauth" then
            statusStr := "needs_reauth"
          else
            oauthUsageErr? := some s!"Anthropic OAuth usage endpoint returned HTTP {code}"
        | .error _ =>
          oauthUsageErr? := some "Failed to reach Anthropic OAuth usage API"
      if statusStr != "needs_reauth" then
        if let some errMsg := msgProbeErr? then
          if !oauthUsageOk then
            statusStr := "error"
            extraFields := extraFields.push ("error", .str errMsg)
        else if optWindows.isEmpty then
          if let some oErr := oauthUsageErr? then
            statusStr := "error"
            extraFields := extraFields.push ("error", .str oErr)

  -- 3. Kimi Coding Usage (OAuth) + Moonshot Cash Balance (API Key)
  else if pType == "kimi" then
    let mut kimiOAuthOk := false
    if !hp.oauthToken.isEmpty then
      match ← http "GET" "https://api.kimi.com/coding/v1/usages" (some hp.oauthToken) none #[("User-Agent", "KimiCLI/1.5")] 5000 262144 with
      | .ok (code, _, body?) =>
        if 200 ≤ code && code < 300 then
          if let some kJv := body? then
            kimiOAuthOk := true
            let (fields, windows, primary) := projectKimiUsage kJv nowSec
            statusStr := kimiUsageStatus fields
            extraFields := extraFields ++ fields
            optWindows := windows
            primaryWin := primary
          else
            statusStr := "error"
            extraFields := extraFields.push ("error", .str "Unreadable Kimi usage response")
        else if code == 401 || code == 403 then
          statusStr := "needs_reauth"
          extraFields := extraFields.push ("error", .str s!"Kimi Code usage endpoint returned HTTP {code}")
        else
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"Kimi Code usage endpoint returned HTTP {code}")
      | .error _ =>
        statusStr := "error"
        extraFields := extraFields.push ("error", .str "Failed to reach Kimi usage API")
    if !hp.apiKey.isEmpty then
      match ← http "GET" "https://api.moonshot.ai/v1/users/me/balance" (some hp.apiKey) none #[] 5000 65536 with
      | .ok (bCode, _, body?) =>
        if 200 ≤ bCode && bCode < 300 then
          if let some bJv := body? then
            let dObj := (bJv.field? "data").getD bJv
            if let some avail := (dObj.field? "available_balance").bind jvalNumRaw? then
              extraFields := extraFields.push ("kimi_available_balance", .num avail)
            if let some cash := (dObj.field? "cash_balance").bind jvalNumRaw? then
              extraFields := extraFields.push ("kimi_cash_balance", .num cash)
            if let some voucher := (dObj.field? "voucher_balance").bind jvalNumRaw? then
              extraFields := extraFields.push ("kimi_voucher_balance", .num voucher)
          else if !kimiOAuthOk && statusStr == "connected" then
            statusStr := "error"
            extraFields := extraFields.push ("error", .str "Unreadable Moonshot balance response")
        else if bCode == 401 || bCode == 403 then
          if !kimiOAuthOk && statusStr != "needs_reauth" then
            statusStr := "needs_reauth"
            extraFields := extraFields.push ("error", .str s!"Moonshot balance endpoint returned HTTP {bCode}")
        else if !kimiOAuthOk && statusStr == "connected" then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"Moonshot balance endpoint returned HTTP {bCode}")
      | .error _ =>
        if !kimiOAuthOk && statusStr == "connected" then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str "Failed to reach Moonshot balance API")

  -- 4. Z.ai Quota Monitor
  else if pType == "zai" && !hp.apiKey.isEmpty then
    match ← http "GET" "https://api.z.ai/api/monitor/usage/quota/limit" none none #[("Authorization", hp.apiKey)] 5000 262144 with
    | .ok (code, _, body?) =>
      if 200 ≤ code && code < 300 then
        if let some zJv := body? then
          let (fields, windows, primary) := projectZaiUsage zJv
          extraFields := fields
          optWindows := windows
          primaryWin := primary
        else
          statusStr := "error"
          extraFields := extraFields.push ("error", .str "Unreadable Z.ai quota response")
      else if code == 401 || code == 403 then
        statusStr := "needs_reauth"
      else
        statusStr := "error"
        extraFields := extraFields.push ("error", .str s!"Z.ai quota endpoint returned HTTP {code}")
    | .error _ =>
      statusStr := "error"
      extraFields := extraFields.push ("error", .str "Failed to reach Z.ai quota API")

  -- 5. Muse Code subscription quota & Muse pay-as-you-go note
  else if pType == "muse-code" then
    -- The quota read takes the device credential. The minted key and the Meta API key are a
    -- different role: they are never sent here, and there is no fallback to them.
    if hp.deviceToken.isEmpty then
      extraFields := extraFields.push ("usage_note", .str "Muse Code subscription via CLIProxyAPI. No fallback to the Meta API account.")
    else
      let unavailable (reason : String) : String × JVal :=
        ("usage_note", .str s!"Muse Code quota is unavailable right now ({reason}).")
      match ← http "POST" "https://api.meta.ai/muse-code/key" (some hp.deviceToken) (some (.obj #[])) #[] 5000 262144 with
      | .ok (code, _, body?) =>
        if 200 ≤ code && code < 300 then
          match body? with
          | some mJv =>
            let (fields, windows, primary) := projectMuseCodeUsage mJv
            extraFields := fields
            optWindows := windows
            primaryWin := primary
          | none =>
            statusStr := "error"
            extraFields := extraFields.push (unavailable "Unreadable Muse Code quota")
            extraFields := extraFields.push ("error", .str "Unreadable Muse Code quota")
        else if code == 401 || code == 403 then
          statusStr := "needs_reauth"
          extraFields := extraFields.push ("error", .str "Muse Code rejected the saved login")
        else
          statusStr := "error"
          extraFields := extraFields.push (unavailable s!"Muse Code quota returned HTTP {code}")
          extraFields := extraFields.push ("error", .str s!"Muse Code quota returned HTTP {code}")
      | .error _ =>
        statusStr := "error"
        extraFields := extraFields.push (unavailable "Muse Code quota unreachable")
        extraFields := extraFields.push ("error", .str "Muse Code quota unreachable")

  else if pType == "muse" then
    extraFields := extraFields.push ("usage_note", .str "This API key uses pay-as-you-go billing. Muse Code subscription quota requires a separate Muse Code account connection.")

  -- 6. xAI / Grok OAuth CLI billing & API key introspection
  else if pType == "xai" then
    if !hp.oauthToken.isEmpty then
      let xHdrs := #[("x-xai-token-auth", "xai-grok-cli"), ("User-Agent", "grok-cli/0.1.0")]
      let mut settingsJv? : Option JVal := none
      if let .ok (sCode, _, some sJv) ← http "GET" "https://cli-chat-proxy.grok.com/v1/settings" (some hp.oauthToken) none xHdrs 5000 65536 then
        if 200 ≤ sCode && sCode < 300 then settingsJv? := some sJv
        else if sCode == 401 || sCode == 403 then statusStr := "needs_reauth"
      match ← http "GET" "https://cli-chat-proxy.grok.com/v1/billing?format=credits" (some hp.oauthToken) none xHdrs 5000 262144 with
      | .ok (bCode, _, body?) =>
        if 200 ≤ bCode && bCode < 300 then
          if let some bJv := body? then
            let (fields, windows, primary) := projectXaiBillingUsage bJv settingsJv?
            extraFields := extraFields ++ fields
            optWindows := windows
            primaryWin := primary
          else if statusStr != "needs_reauth" then
            statusStr := "error"
            extraFields := extraFields.push ("error", .str "Unreadable xAI billing response")
        else if bCode == 401 || bCode == 403 then
          statusStr := "needs_reauth"
        else if statusStr != "needs_reauth" then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"xAI billing endpoint returned HTTP {bCode}")
      | .error _ =>
        if statusStr != "needs_reauth" then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str "Failed to reach xAI billing API")
    if !hp.apiKey.isEmpty then
      match ← http "GET" "https://api.x.ai/v1/api-key" (some hp.apiKey) none #[] 5000 65536 with
      | .ok (kCode, _, body?) =>
        extraFields := extraFields.push ("status_code", JVal.nat kCode)
        if 200 ≤ kCode && kCode < 300 then
          if let some kJv := body? then
            if let some kn := (kJv.fieldStr? "name").orElse (fun _ => kJv.fieldStr? "apiKeyName") then
              if !kn.trimAscii.isEmpty then extraFields := extraFields.push ("xai_key_name", .str kn.trimAscii.toString)
            if let some tid := (kJv.fieldStr? "teamId").orElse (fun _ => (kJv.fieldStr? "team_id").orElse (fun _ => kJv.fieldStr? "teamID")) then
              if !tid.trimAscii.isEmpty then extraFields := extraFields.push ("xai_team_id", .str tid.trimAscii.toString)
            if let some rem := (kJv.field? "remainingCredits").bind jvalNumRaw? then
              extraFields := extraFields.push ("xai_prepaid_usd", .num rem)
          else if statusStr != "needs_reauth" then
            statusStr := "error"
            extraFields := extraFields.push ("error", .str "Unreadable xAI API key response")
        else if kCode == 401 || kCode == 403 then
          statusStr := "needs_reauth"
        else if kCode == 429 && statusStr != "needs_reauth" then
          statusStr := "connected"
          extraFields := extraFields.filter (·.1 != "error")
          if !optWindows.any (fun w => w.fieldNat? "pct_remaining" == some 0) then
            optWindows := optWindows.push (buildOptimizeWindow "rate_limit" "Rate Limit" "http_429" "xai_api" "100.0" 60 none)
            primaryWin := selectPrimaryOptimizeWindow optWindows
        else if statusStr != "needs_reauth" then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"xAI API key endpoint returned HTTP {kCode}")
      | .error _ =>
        if statusStr != "needs_reauth" then
          statusStr := "error"
          extraFields := extraFields.push ("error", .str "Failed to reach xAI API")

  -- 7. MiniMax Coding Plan / Token Plan remains
  else if pType == "minimax" then
    let tok := if !hp.apiKey.isEmpty then hp.apiKey else hp.oauthToken
    if !tok.isEmpty then
      match ← http "GET" "https://www.minimax.io/v1/api/openplatform/coding_plan/remains" (some tok) none #[] 6000 262144 with
      | .ok (code, _, body?) =>
        if 200 ≤ code && code < 300 then
          if let some mJv := body? then
            let (fields, windows, primary) := projectMinimaxUsage mJv
            extraFields := fields
            optWindows := windows
            primaryWin := primary
          else
            statusStr := "error"
            extraFields := extraFields.push ("error", .str "Unreadable MiniMax usage response")
        else if code == 401 || code == 403 then
          statusStr := "needs_reauth"
        else
          statusStr := "error"
          extraFields := extraFields.push ("error", .str s!"MiniMax usage endpoint returned HTTP {code}")
      | .error _ =>
        statusStr := "error"
        extraFields := extraFields.push ("error", .str "Failed to reach MiniMax usage API")

  -- 8. Cerebras rate-limit headers probe
  else if pType == "cerebras" && !hp.apiKey.isEmpty then
    let hdrs := #[("Authorization", s!"Bearer {hp.apiKey}"), ("Content-Type", "application/json")]
    let probeBody := (renderCompact (.obj #[
      ("model", .str "llama3.1-8b"),
      ("max_tokens", JVal.nat 1),
      ("messages", .arr #[.obj #[("role", .str "user"), ("content", .str "hi")]])
    ])).toUTF8
    match ← rawReq "POST" "https://api.cerebras.ai/v1/chat/completions" hdrs probeBody 6000 65536 with
    | .ok resp =>
      extraFields := extraFields.push ("status_code", JVal.nat resp.status)
      for (hName, fName) in #[
        ("x-ratelimit-limit-requests-day", "requests_limit_day"),
        ("x-ratelimit-remaining-requests-day", "requests_remaining_day"),
        ("x-ratelimit-reset-requests-day", "requests_reset_day"),
        ("x-ratelimit-limit-tokens-minute", "tokens_limit_minute"),
        ("x-ratelimit-remaining-tokens-minute", "tokens_remaining_minute"),
        ("x-ratelimit-reset-tokens-minute", "tokens_reset_minute")
      ] do
        if let some v := findHeaderCI? resp.headers hName then
          extraFields := extraFields.push (fName, .str v.trimAscii.toString)
      let pushCbWin (key label : String) (winSecs : Nat) (limH remH rstH : String) (wins : Array JVal) : Array JVal :=
        let lim? := (findHeaderCI? resp.headers limH).bind (fun s => s.trimAscii.toString.toNat?)
        let rem? := (findHeaderCI? resp.headers remH).bind (fun s => s.trimAscii.toString.toNat?)
        let rst? := (findHeaderCI? resp.headers rstH).map (·.trimAscii.toString)
        match lim?, rem? with
        | some lim, some rem =>
          if lim > 0 then
            let used := if rem ≥ lim then 0 else lim - rem
            let tenths := Nat.min 1000 ((used * 1000 + lim / 2) / lim)
            wins.push (buildOptimizeWindow key label "rate_limit_headers" "cerebras_headers" (formatTenthsPct tenths) winSecs rst?)
          else if rem == 0 then
            wins.push (buildOptimizeWindow key label "rate_limit_headers" "cerebras_headers" "100.0" winSecs rst?)
          else wins
        | none, some 0 =>
          wins.push (buildOptimizeWindow key label "rate_limit_headers" "cerebras_headers" "100.0" winSecs rst?)
        | _, _ => wins
      optWindows := pushCbWin "requests_day" "Requests · Day" 86400 "x-ratelimit-limit-requests-day" "x-ratelimit-remaining-requests-day" "x-ratelimit-reset-requests-day" optWindows
      optWindows := pushCbWin "tokens_minute" "Tokens · Min" 60 "x-ratelimit-limit-tokens-minute" "x-ratelimit-remaining-tokens-minute" "x-ratelimit-reset-tokens-minute" optWindows
      primaryWin := selectPrimaryOptimizeWindow optWindows
      if resp.status == 401 || resp.status == 403 then
        statusStr := "needs_reauth"
      else if resp.status == 429 then
        if !optWindows.any (fun w => w.fieldNat? "pct_remaining" == some 0) then
          let retryRst? := (findHeaderCI? resp.headers "retry-after").map (·.trimAscii.toString)
          optWindows := optWindows.push (buildOptimizeWindow "rate_limit" "Rate Limit" "http_429" "cerebras_headers" "100.0" 60 retryRst?)
          primaryWin := selectPrimaryOptimizeWindow optWindows
      else if resp.status < 200 || resp.status ≥ 300 then
        statusStr := "error"
        extraFields := extraFields.push ("error", .str s!"Cerebras API returned HTTP {resp.status}")
    | .error _ =>
      statusStr := "error"
      extraFields := extraFields.push ("error", .str "Failed to reach Cerebras API")

  -- 9. Antigravity Cloud Code: eligibility and plan from `loadCodeAssist`, then the shared
  -- 5h/weekly windows from `retrieveUserQuotaSummary`, falling back to per-model
  -- `retrieveUserQuota`. A refused access token is not a lost login: CLIProxyAPI renews it.
  else if pType == "antigravity" && !hp.oauthToken.isEmpty then
    let refreshNote : String × JVal :=
      ("usage_note", .str "Antigravity quota is unavailable until the Google login refreshes.")
    let unavailable (reason : String) : String × JVal :=
      ("usage_note", .str s!"Antigravity quota is unavailable right now ({reason}).")
    let verifyNote : String × JVal :=
      ("usage_note", .str "Google Cloud Code requires account verification before Antigravity quota can be used.")
    let assistBody : JVal := .obj #[("metadata", .obj #[
      ("ideType", .str "ANTIGRAVITY"), ("platform", .str "PLATFORM_UNSPECIFIED"), ("pluginType", .str "GEMINI")])]
    let mut verifyNoted := false
    match ← antigravityCall http hp.oauthToken "loadCodeAssist" assistBody 262144 with
    | .unauthorized =>
      statusStr := "error"
      extraFields := extraFields.push refreshNote
      extraFields := extraFields.push ("error", .str "Antigravity access token awaiting refresh")
    | .unavailable reason =>
      statusStr := "error"
      extraFields := extraFields.push (unavailable reason)
      extraFields := extraFields.push ("error", .str reason)
    | .ok aJv =>
      let (plan?, needsVerif) := projectAntigravityAssist aJv
      if needsVerif then
        -- Google serves nothing until the owner verifies the account: no plan, no quota read.
        statusStr := "needs_verification"
        extraFields := extraFields.push ("antigravity_eligibility", .str "needs_verification")
        for tier in (aJv.fieldArr? "ineligibleTiers").getD #[] do
          if tier.fieldStr? "reasonCode" == some "VALIDATION_REQUIRED" then
            if let some url := (tier.fieldStr? "validationUrl").filter (·.startsWith "https://") then
              extraFields := extraFields.push ("verification_url", .str url)
              break
        extraFields := extraFields.push verifyNote
        verifyNoted := true
      else
        if let some plan := plan? then
          extraFields := extraFields.push ("antigravity_plan", .str plan)
        let projStr :=
          ((aJv.fieldStr? "cloudaicompanionProject").orElse fun _ =>
            (aJv.field? "cloudaicompanionProject").bind (·.fieldStr? "id")).getD ""
        let quotaBody : JVal := if projStr.trimAscii.isEmpty then .obj #[] else .obj #[("project", .str projStr.trimAscii.toString)]
        let mut windows? : Option (Array JVal) := none
        let mut unauthorized := false
        let mut failure? : Option String := none
        match ← antigravityCall http hp.oauthToken "retrieveUserQuotaSummary" quotaBody 1048576 with
        | .ok sJv =>
          let summary := parseAntigravitySummary sJv
          if !summary.isEmpty then
            -- Antigravity 2.0 / Gemini 4 reports Gemini windows on `aicode.googleapis.com/v1alpha:fetchQuotaStatus`
            -- (`quotaSummary.groups` with `refreshWindowLabel`), omitting Gemini from `retrieveUserQuotaSummary`.
            let hasGemini := summary.any fun w => ((w.fieldStr? "label").getD "").startsWith "Gemini"
            let mut merged := summary
            if !hasGemini then
              let mut aicodeJv? : Option JVal := none
              let mut aicodeUnauthorized := false
              match ← antigravityAicodeQuotaCall http hp.oauthToken with
              | .ok aiJv => aicodeJv? := some aiJv
              | .unauthorized =>
                aicodeUnauthorized := true
                if let some hostTok ← matchingHostAgyToken? hp then
                  if let .ok aiJv ← antigravityAicodeQuotaCall http hostTok then
                    aicodeJv? := some aiJv
                    aicodeUnauthorized := false
              | .unavailable _ => pure ()
              if let some aiJv := aicodeJv? then
                let aiSummary := parseAntigravitySummary aiJv
                if !aiSummary.isEmpty then
                  let aiPools := aiSummary.map (fun w => (((w.fieldStr? "label").getD "").splitOn " · ").headD "")
                  let extra := summary.filter (fun w => !aiPools.contains ((((w.fieldStr? "label").getD "").splitOn " · ").headD ""))
                  merged := aiSummary ++ extra
                else if let some g := antigravityGeminiWindow? aiJv (← nowEpoch) then
                  merged := #[g] ++ merged
              if !(merged.any fun w => ((w.fieldStr? "label").getD "").startsWith "Gemini") then
                if let .ok qJv ← antigravityCall http hp.oauthToken "retrieveUserQuota" quotaBody 1048576 then
                  if let some g := antigravityGeminiWindow? qJv (← nowEpoch) then
                    -- When AICode refused with 401/403 (missing `aicode` OAuth scope), legacy Cloud Code
                    -- `gemini-2.5` buckets sit at `remainingFraction = 1`: never present missing Gemini 4 quota as 0%.
                    if !aicodeUnauthorized || g.field? "used_percent" != some (.num "0.0") then
                      merged := #[g] ++ merged
            windows? := some merged
        | .unauthorized => unauthorized := true
        | .unavailable reason => failure? := some reason
        if windows?.isNone && !unauthorized then
          if let .ok aiJv ← antigravityAicodeQuotaCall http hp.oauthToken then
            let aiSummary := parseAntigravitySummary aiJv
            if !aiSummary.isEmpty then windows? := some aiSummary
          if windows?.isNone then
            match ← antigravityCall http hp.oauthToken "retrieveUserQuota" quotaBody 1048576 with
            | .ok qJv => windows? := some (parseAntigravityQuota qJv)
            | .unauthorized => unauthorized := true
            | .unavailable reason => failure? := some reason
        -- The views above can report the Gemini pool as untouched while Google refuses requests.
        -- The daily host carries the metered figure; it may only raise what is shown, never lower it.
        if !unauthorized then
          if let some wins := windows? then
            if let .ok dJv ← antigravityDailyQuotaCall http hp.oauthToken quotaBody then
              if let some g := antigravityGeminiWindow? dJv (← nowEpoch) then
                windows? := some (tightenAntigravityWindow wins g)
        if unauthorized then
          statusStr := "error"
          extraFields := extraFields.push refreshNote
          extraFields := extraFields.push ("error", .str "Antigravity access token awaiting refresh")
        else
          match windows? with
          | some windows =>
            extraFields := extraFields.push ("antigravity_windows", .arr windows)
            let authFile := if !hp.boundOauthFile.isEmpty then hp.boundOauthFile else hp.oauthFile
            if !authFile.isEmpty then
              persistAntigravityUsageWindows authFile (.obj (extraFields)) nowSec
            let (agOptWins, agPrimary) := antigravityOptimizeWindows windows
            optWindows := agOptWins
            primaryWin := agPrimary
          -- Neither quota view answered: say so instead of reporting an empty quota.
          | none =>
            statusStr := "error"
            let reason := failure?.getD "Antigravity quota unreachable"
            extraFields := extraFields.push (unavailable reason)
            extraFields := extraFields.push ("error", .str reason)
    -- Google can accept the login and still refuse every request until its owner verifies the
    -- account. That refusal, and its link, exist only on the sidecar's row for this auth file.
    if !hp.oauthFile.isEmpty then
      let sidecarFiles ← fetchSidecarAuthFiles managementHttp
      if let some row := sidecarFiles.find? (fun f => f.name == hp.oauthFile && f.needsVerification) then
        statusStr := "needs_verification"
        if !verifyNoted then
          extraFields := (extraFields.filter (·.1 != "usage_note")).push verifyNote
        if let some url := row.verificationUrl? then
          extraFields := (extraFields.filter (·.1 != "verification_url")).push ("verification_url", .str url)

  let baseFields : Array (String × JVal) := #[
    ("provider_type", .str hp.providerType),
    ("provider_name", .str hp.name),
    ("account_email", emailJv),
    ("status", .str statusStr)
  ] ++ extraFields ++ #[
    ("optimize", .obj #[
      ("as_of", .str nowIso),
      ("primary_window", primaryWin),
      ("windows", .arr optWindows)
    ])
  ]
  return .obj baseFields

/-! ### Owner-Scoped Legacy Anthropic OAuth Renewal Handoff (`PROV10`) -/

def anthropicOAuthClientId : String := "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

/-- True when an OAuth access token is expired or within the 5-minute renewal buffer (`PROV10`). -/
def oauthTokenExpired (expiresAtMs nowMs : UInt64) : Bool :=
  expiresAtMs < nowMs + 300000

/-- SHA-256 fingerprint of a refresh token for dead-letter circuit breaking (`PROV10`). -/
def anthropicRefreshTokenFingerprint (tok : String) : String :=
  bytesToHexLower (sha256Bytes tok.trimAscii.toString.toUTF8)

/-- Pure OAuth ownership decision matching `docs/CREDENTIAL_OWNERSHIP.md` (`PROV10`).
    Core renews ONLY legacy Core-owned Anthropic logins (`!oauthFromSidecar`, `!hasApiKey`,
    non-empty `oauthRefreshToken`) when CLIProxyAPI does not own Anthropic OAuth. -/
def shouldCoreRenewAnthropic
    (ownerModeEnv? disableCliProxyEnv? : Option String)
    (hasMgmtKey hasLiveProxyClaude : Bool)
    (hp : HydratedProvider) : Bool :=
  if hp.providerType.toLower != "anthropic" || hp.hasApiKey || hp.oauthFromSidecar || hp.oauthRefreshToken.isEmpty then
    false
  else
    let cliProxyDisabled :=
      match disableCliProxyEnv? with
      | some v =>
        let t := v.trimAscii.toString.toLower
        t == "1" || t == "true" || t == "yes"
      | none => false
    let legacyMode :=
      cliProxyDisabled ||
      match ownerModeEnv? with
      | some v =>
        let t := v.trimAscii.toString.toLower
        t == "legacy" || t == "self" || t == "sandboxed"
      | none => false
    if legacyMode then true
    else !(hasMgmtKey || hasLiveProxyClaude)

private def resolveLegacyAiProvidersPath (workingDir storeRoot : String) : IO System.FilePath := do
  let p1 := System.FilePath.mk s!"{workingDir}/.sandboxed-sh/ai_providers.json"
  if ← p1.pathExists then return p1
  let p2 := System.FilePath.mk s!"{storeRoot}/ai_providers.json"
  if ← p2.pathExists then return p2
  return p1

/-- Atomically update a legacy `ai_providers.json` entry's OAuth credentials or rejected-refresh
    fingerprint (preserving AES-256-GCM encryption at rest when `private_key` exists). -/
private def updateLegacyAnthropicOAuthRecord
    (workingDir storeRoot providerId : String)
    (accessTok refreshTok : String) (expiresAtMs : UInt64)
    (rejectedFp? : Option String) : IO (Except String Unit) := do
  legacyAiProvidersJsonMu.atomically do
    let fp ← resolveLegacyAiProvidersPath workingDir storeRoot
    if !(← fp.pathExists) then return .error "legacy_providers_file_missing"
    let raw ← try IO.FS.readFile fp catch e => return .error s!"read_failed:{e}"
    let .ok jv := OrbBin.Json.parse raw | return .error "legacy_providers_parse_failed"
    let key32? ← loadPrivateKeyBytes? workingDir storeRoot
    let encVal (plain : String) : IO String := do
      match key32? with
      | some k32 =>
        match ← encryptEnvValue k32 plain with
        | .ok c => pure c
        | .error _ => pure plain
      | none => pure plain
    let patchItem (item : JVal) : IO (Bool × JVal) := do
      if ((item.fieldStr? "id").getD "").trimAscii.toString != providerId then
        return (false, item)
      match rejectedFp? with
      | some fpStr =>
        return (true, item.setField "rejected_oauth_refresh_fingerprint" (.str fpStr))
      | none =>
        let encAccess ← encVal accessTok
        let encRefresh ← encVal refreshTok
        let prevOauth := match item.field? "oauth" with | some o@(.obj _) => o | _ => .obj #[]
        let nextOauth :=
          ((prevOauth.setField "access_token" (.str encAccess))
            |>.setField "refresh_token" (.str encRefresh))
            |>.setField "expires_at" (JVal.uint64 expiresAtMs)
        let stripped : JVal :=
          match item with
          | .obj kvs => .obj (kvs.filter (fun (k, _) => k != "rejected_oauth_refresh_fingerprint"))
          | other => other
        return (true, stripped.setField "oauth" nextOauth)
    let mut changed := false
    let updatedJv : JVal ←
      match jv with
      | .arr xs =>
        let mut out : Array JVal := Array.mkEmpty xs.size
        for x in xs do
          let (c, nx) ← patchItem x
          if c then changed := true
          out := out.push nx
        pure (.arr out)
      | .obj kvs =>
        let mut outKvs : Array (String × JVal) := Array.mkEmpty kvs.size
        for (k, v) in kvs do
          if k == "providers" || k == "items" then
            match v with
            | .arr xs =>
              let mut out : Array JVal := Array.mkEmpty xs.size
              for x in xs do
                let (c, nx) ← patchItem x
                if c then changed := true
                out := out.push nx
              outKvs := outKvs.push (k, .arr out)
            | _ => outKvs := outKvs.push (k, v)
          else
            outKvs := outKvs.push (k, v)
        pure (.obj outKvs)
      | other => pure other
    if !changed then return .error "provider_record_not_found"
    writeAtomicPrivate0600 fp ((renderPretty updatedJv) ++ "\n").toUTF8

/-- Durably update `cli_proxy_auth_file` and `account_email` inside legacy `ai_providers.json`
    when a targeted CLIProxy reconnect binds a legacy-stored provider row (`PROV11`). -/
private def bindLegacyAIProviderAuthFile
    (workingDir storeRoot providerId authFile email : String) : IO Bool := do
  let pid := providerId.trimAscii.toString
  let af := authFile.trimAscii.toString
  let em := email.trimAscii.toString
  if pid.isEmpty || af.isEmpty then return false
  legacyAiProvidersJsonMu.atomically do
    let fp ← resolveLegacyAiProvidersPath workingDir storeRoot
    if !(← fp.pathExists) then return false
    let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) | return false
    let .ok jv := OrbBin.Json.parse raw | return false
    let patchItem (item : JVal) : Bool × JVal :=
      if ((item.fieldStr? "id").getD "").trimAscii.toString != pid then
        (false, item)
      else
        let existingEmail := ((item.fieldStr? "account_email").getD "").trimAscii.toString
        let withFile := item.setField "cli_proxy_auth_file" (.str af)
        let withEmail := if existingEmail.isEmpty && !em.isEmpty then withFile.setField "account_email" (.str em) else withFile
        (true, withEmail)
    let mut changed := false
    let updatedJv : JVal ←
      match jv with
      | .arr xs =>
        let mut out : Array JVal := Array.mkEmpty xs.size
        for x in xs do
          let (c, nx) := patchItem x
          if c then changed := true
          out := out.push nx
        pure (.arr out)
      | .obj kvs =>
        let mut outKvs : Array (String × JVal) := Array.mkEmpty kvs.size
        for (k, v) in kvs do
          if k == "providers" || k == "items" then
            match v with
            | .arr xs =>
              let mut out : Array JVal := Array.mkEmpty xs.size
              for x in xs do
                let (c, nx) := patchItem x
                if c then changed := true
                out := out.push nx
              outKvs := outKvs.push (k, .arr out)
            | _ => outKvs := outKvs.push (k, v)
          else
            outKvs := outKvs.push (k, v)
        pure (.obj outKvs)
      | other => pure other
    if !changed then return false
    match ← writeAtomicPrivate0600 fp ((renderPretty updatedJv) ++ "\n").toUTF8 with
    | .ok () => return true
    | .error _ => return false

private def getOrCreateAnthropicRotationHandle
    (hub : ProviderRuntimeHub) (storeRoot providerId tokFp : String) : IO OrbCore.AuthSidecar.AuthRotationHandle := do
  let key := s!"{providerId}:{tokFp}"
  let cur ← hub.anthropicRotations.get
  match cur.find? (fun (k, _) => k == key) with
  | some (_, h) => return h
  | none =>
    let safeId := providerId.replace "/" "_" |>.replace ".." "_"
    let safeFp := (tokFp.take 16).toString
    let targetPath := s!"{storeRoot}/oauth-rotations/{safeId}-{safeFp}.json"
    let h ← OrbCore.AuthSidecar.newAuthRotationHandle targetPath
    hub.anthropicRotations.modify (·.push (key, h))
    return h

/-- Owner-scoped, serialized, generation-fenced (`AuthSidecar`) Anthropic OAuth renewal for
    expired legacy Core-owned logins (`PROV10`).
    Returns `.ok hp'` with fresh credentials (or unchanged `hp` when CLIProxy owns renewal or
    token is not expired), or `.error (isPermanentReauth, sanitizedMessage)`. -/
def refreshLegacyAnthropicOAuthIfNeeded
    (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) (nowSec : UInt64) : IO (Except (Bool × String) HydratedProvider) := do
  if hp.providerType.toLower != "anthropic" || hp.hasApiKey || hp.oauthFromSidecar || hp.oauthRefreshToken.isEmpty then
    return .ok hp
  let persistedRejected :=
    !hp.rejectedRefreshFingerprint.isEmpty &&
    hp.rejectedRefreshFingerprint == anthropicRefreshTokenFingerprint hp.oauthRefreshToken
  let nowMs := nowSec * 1000
  let isExpired := match hp.oauthExpiresAtMs? with
    | some expMs => oauthTokenExpired expMs nowMs
    | none => false
  if !persistedRejected && !isExpired then return .ok hp
  let ownerEnv? ← IO.getEnv "SANDBOXED_OAUTH_OWNER"
  let disableEnv? ← IO.getEnv "CLAUDE_CODE_DISABLE_CLI_PROXY"
  let hasMgmtKey := (← resolveCliProxyMgmtKey?).isSome
  let hasLiveProxyClaude := (← scanCliProxyAuthFiles).any fun f =>
    !f.disabled && providerTypeMatchesAuthType "anthropic" f.authType && !f.accessToken.isEmpty
  let coreCanRenew := shouldCoreRenewAnthropic ownerEnv? disableEnv? hasMgmtKey hasLiveProxyClaude hp
  if !persistedRejected && !coreCanRenew then
    return .ok hp
  hub.anthropicRefreshMu.atomically do
    -- Re-read the legacy store record inside the serialized gate so a concurrent rotation
    -- is reused instead of re-consuming a rotated single-use refresh token.
    let key32? ← loadPrivateKeyBytes? workingDir store.rootDir
    let rawLegacy ← readDataJsonFile workingDir store.rootDir "ai_providers.json"
    let decLegacy ← decryptJsonTree key32? rawLegacy
    let legacyArr : Array JVal :=
      match decLegacy with
      | .arr xs => xs
      | .obj _ => (decLegacy.fieldArr? "providers").orElse (fun _ => decLegacy.fieldArr? "items") |>.getD #[]
      | _ => #[]
    let freshLeg? := legacyArr.find? (fun j => ((j.fieldStr? "id").getD "").trimAscii.toString == hp.id)
    let freshOauth? := freshLeg?.bind (fun j => j.field? "oauth")
    let curAccess := (freshOauth?.bind (fun o => o.fieldStr? "access_token")).filter (!·.trimAscii.isEmpty) |>.getD hp.oauthToken
    let curRefresh := (freshOauth?.bind (fun o => o.fieldStr? "refresh_token")).filter (fun s => !s.trimAscii.isEmpty && !s.endsWith ".json") |>.getD hp.oauthRefreshToken
    let curExpMs? := (parseOAuthExpiresAtMs? (freshOauth?.bind (fun o => o.field? "expires_at"))).orElse (fun _ => hp.oauthExpiresAtMs?)
    let curRejFp := ((freshLeg?.bind (fun j => j.fieldStr? "rejected_oauth_refresh_fingerprint")).getD hp.rejectedRefreshFingerprint).trimAscii.toString
    if curRefresh.isEmpty then
      return .error (true, "Anthropic OAuth refresh token missing; sign in again.")
    let tokFp := anthropicRefreshTokenFingerprint curRefresh
    if !curRejFp.isEmpty && curRejFp == tokFp then
      return .error (true, "Anthropic OAuth refresh token was previously rejected; sign in again.")
    if !coreCanRenew then
      return .ok { hp with oauthToken := curAccess, oauthRefreshToken := curRefresh, oauthExpiresAtMs? := curExpMs?, rejectedRefreshFingerprint := "" }
    let curStillExpired := match curExpMs? with
      | some expMs => oauthTokenExpired expMs nowMs
      | none => false
    if !curStillExpired && !curAccess.isEmpty then
      return .ok { hp with oauthToken := curAccess, oauthRefreshToken := curRefresh, oauthExpiresAtMs? := curExpMs?, rejectedRefreshFingerprint := "" }
    let rotHandle ← getOrCreateAnthropicRotationHandle hub store.rootDir hp.id tokFp
    let nonce : UInt64 := max 1 (hash s!"{hp.id}:{nowSec}:{tokFp}")
    let claimRes ← OrbCore.AuthSidecar.claimAuthRefreshLive rotHandle nonce nowSec (nowSec + 60)
    let claimedSt ← match claimRes with
      | .ok st => pure st
      | .error _ =>
        let snap ← OrbCore.AuthSidecar.snapshotRotationLedger rotHandle
        if snap.rotation.phaseCode == 3 then
          return .error (true, "Anthropic OAuth credential was revoked; sign in again.")
        return .error (false, "Anthropic OAuth refresh already in progress")
    let candGen := claimedSt.durableAuthGeneration
    let formBody :=
      s!"grant_type=refresh_token&refresh_token={urlEncodeComponent curRefresh}&client_id={urlEncodeComponent anthropicOAuthClientId}"
    let hdrs := #[("Content-Type", "application/x-www-form-urlencoded"), ("Accept", "application/json")]
    let rawReq : RawUsageHttp := match hub.rawUsageHttp? with
      | some rh => rh
      | none => fun method url hs body timeoutMs maxBytes =>
        sendRequest method url hs body timeoutMs maxBytes
    match ← rawReq "POST" "https://console.anthropic.com/v1/oauth/token" hdrs formBody.toUTF8 8000 65536 with
    | .error _ =>
      discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
      return .error (false, "Anthropic OAuth token endpoint unreachable")
    | .ok resp =>
      let respText := (String.fromUTF8? resp.body).getD ""
      if 200 ≤ resp.status && resp.status < 300 then
        let .ok jv := OrbBin.Json.parse respText
          | do
              discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
              return .error (false, "Unreadable Anthropic OAuth refresh response")
        let newAccess := ((jv.fieldStr? "access_token").getD "").trimAscii.toString
        let newRefresh := ((jv.fieldStr? "refresh_token").getD "").trimAscii.toString
        if newAccess.isEmpty || newRefresh.isEmpty then
          discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
          return .error (false, "Anthropic OAuth refresh response missing rotated tokens")
        let expiresIn : UInt64 := ((jv.fieldNat? "expires_in").filter (· > 0)).map Nat.toUInt64 |>.getD 3600
        let newExpSec := nowSec + expiresIn
        let newExpMs := nowMs + expiresIn * 1000
        let safeId := hp.id.replace "/" "_" |>.replace ".." "_"
        let safeFp := (tokFp.take 16).toString
        let recPath := s!"{store.rootDir}/oauth-rotations/{safeId}-{safeFp}.gen-{candGen}.pending"
        let stagePayload := (renderCompact (.obj #[
          ("provider_id", .str hp.id), ("gen", JVal.uint64 candGen), ("expires_at_ms", JVal.uint64 newExpMs)
        ])).toUTF8
        match ← OrbCore.AuthSidecar.stageAuthRotationLive rotHandle candGen nonce nowSec recPath (some stagePayload) with
        | .error e =>
          discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
          return .error (false, s!"Failed to stage Anthropic OAuth rotation ({e})")
        | .ok (stagedRot, stagedWriter) =>
          match ← updateLegacyAnthropicOAuthRecord workingDir store.rootDir hp.id newAccess newRefresh newExpMs none with
          | .error e =>
            discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
            return .error (false, s!"Failed to persist rotated Anthropic OAuth credentials ({e})")
          | .ok () =>
            match ← OrbCore.AuthSidecar.commitAndDrainRotation stagedRot stagedWriter candGen nowSec newExpSec
                (live? := some rotHandle) with
            | .error e =>
              discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
              return .error (false, s!"Failed to commit Anthropic OAuth rotation ({e})")
            | .ok _ =>
              return .ok { hp with
                oauthToken := newAccess
                oauthRefreshToken := newRefresh
                oauthExpiresAtMs? := some newExpMs
                rejectedRefreshFingerprint := ""
              }
      else
        let lowBody := respText.toLower
        let isPermanent :=
          (resp.status == 400 || resp.status == 401 || resp.status == 403) &&
          ((lowBody.splitOn "invalid_grant").length > 1 || (lowBody.splitOn "refresh token not found").length > 1)
        if isPermanent then
          discard <| OrbCore.AuthSidecar.revokeAuthCredentialLive rotHandle candGen nowSec
          discard <| updateLegacyAnthropicOAuthRecord workingDir store.rootDir hp.id "" "" 0 (some tokFp)
          return .error (true, "Anthropic OAuth refresh token was rejected; sign in again.")
        else
          discard <| OrbCore.AuthSidecar.abortAuthRefreshLive rotHandle candGen nowSec
          return .error (false, s!"Anthropic OAuth token refresh failed (HTTP {resp.status})")

private def probeProviderUsage (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) : IO JVal := do
  match hub.usageProbe? with
  | some probe => probe hp.id
  | none =>
    let nowSec ← nowEpoch
    match ← refreshLegacyAnthropicOAuthIfNeeded hub store workingDir hp nowSec with
    | .error (true, msg) =>
      let nowIso := formatEpochIso8601Utc nowSec
      let emailJv : JVal := if hp.accountEmail.isEmpty then .null else .str hp.accountEmail
      return .obj #[
        ("provider_type", .str hp.providerType),
        ("provider_name", .str hp.name),
        ("account_email", emailJv),
        ("status", .str "needs_reauth"),
        ("error", .str msg),
        ("optimize", .obj #[("as_of", .str nowIso), ("primary_window", .null), ("windows", .arr #[])])
      ]
    | .error (false, msg) =>
      let nowIso := formatEpochIso8601Utc nowSec
      let emailJv : JVal := if hp.accountEmail.isEmpty then .null else .str hp.accountEmail
      return .obj #[
        ("provider_type", .str hp.providerType),
        ("provider_name", .str hp.name),
        ("account_email", emailJv),
        ("status", .str "error"),
        ("error", .str msg),
        ("optimize", .obj #[("as_of", .str nowIso), ("primary_window", .null), ("windows", .arr #[])])
      ]
    | .ok hp' =>
      fetchLiveProviderUsage hp' hub.usageHttp (hub.resolveTransport?.map (fun resolve => resolve hp'.providerType hp'.id)) hub.rawUsageHttp?

/-- Seconds after which a cached usage entry is refreshed again. -/
def usageRefreshAfterSecs : UInt64 := 120

/-- Seconds after which a cached usage entry is stale and ordinary demand waits for a live fetch (`PROV06`). -/
def usageStaleAfterSecs : UInt64 := 600

/-- The Codex OAuth usage read is never polled on a timer: only an explicit request reads it. -/
private def usageProbeOnDemandOnly (hp : HydratedProvider) : Bool :=
  hp.providerType.toLower == "openai" && !hp.hasApiKey && hp.hasOAuth

private def isFileAccountHash (s : String) : Bool :=
  s.length == 64 && s.toList.all (fun c => ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f'))

/-- Canonical cooldown/health/auth-evidence keys owned by a hydrated provider row:
    its row id, optional routing `modelPrefix`, `custom:<id>` for custom providers,
    and `cliproxyapi:<provider_type>` for OAuth-only accounts. -/
def providerHealthKeys (hp : HydratedProvider) : Array String := Id.run do
  let mut keys : Array String := #[hp.id]
  if !hp.modelPrefix.isEmpty && !keys.contains hp.modelPrefix then
    keys := keys.push hp.modelPrefix
  if hp.providerType == "custom" then
    let ck := s!"custom:{hp.id}"
    if !keys.contains ck then keys := keys.push ck
  if hp.hasOAuth && !hp.hasApiKey then
    let sk := s!"cliproxyapi:{hp.providerType}"
    if !keys.contains sk then keys := keys.push sk
  return keys

/-- Whether a proxy account/cooldown/auth-health key belongs to `hp` (including
    Antigravity per-model pool keys `cliproxyapi:antigravity:<model>` while excluding
    64-hex per-file account hashes and IDs owned by another provider row). -/
def matchesProviderHealthKey (hps : Array HydratedProvider) (hp : HydratedProvider) (k : String) : Bool :=
  (providerHealthKeys hp).contains k ||
  (hp.hasOAuth && !hp.hasApiKey && hp.providerType == "antigravity" &&
    k.startsWith "cliproxyapi:antigravity:" &&
    !isFileAccountHash (k.drop "cliproxyapi:antigravity:".length).toString &&
    !hps.any (fun other => other.id == k && other.id != hp.id))

/-- Merge a fresh usage probe into cache while preserving last-good quota data across transient
    errors and surfacing explicit `last_success_at` / `last_error` / `last_error_at` (`PROV06`).
    Auth/verification refusals (`needs_reauth`, `needs_verification`) and inactive subscription
    states (`no_plan`) always supersede last-good. -/
def mergeUsageRefreshResult (prev? : Option CachedUsageEntry) (providerId : String)
    (fresh : JVal) (ts : UInt64) (tsIso : String) : CachedUsageEntry :=
  let st := ((fresh.fieldStr? "status").getD "").trimAscii.toString.toLower
  let errMsg := ((fresh.fieldStr? "error").getD "").trimAscii.toString
  let statusCode := (fresh.fieldNat? "status_code").getD 0
  let isAuthOrVerify := st == "needs_reauth" || st == "needs_verification" || st == "no_plan"
  let isRateLimited := !isAuthOrVerify && statusCode == 429
  let isTransientErr := !isAuthOrVerify && !isRateLimited && (st == "error" || !errMsg.isEmpty)
  if isAuthOrVerify then
    {
      providerId := providerId
      fetchedSec := ts
      fetchedIso := tsIso
      payload := fresh
      refreshing := false
      lastAttemptSec := ts
      lastSuccessSec? := prev?.bind (·.lastSuccessSec?)
      lastSuccessIso? := prev?.bind (·.lastSuccessIso?)
      lastError? := if errMsg.isEmpty then none else some errMsg
      lastErrorIso? := if errMsg.isEmpty then none else some tsIso
    }
  else if isTransientErr then
    let reason := if errMsg.isEmpty then "Provider usage refresh failed" else errMsg
    match prev? with
    | some prev =>
      if prev.lastSuccessSec?.isSome then
        { prev with
          refreshing := false
          lastAttemptSec := ts
          lastError? := some reason
          lastErrorIso? := some tsIso
        }
      else
        {
          providerId := providerId
          fetchedSec := ts
          fetchedIso := tsIso
          payload := fresh
          refreshing := false
          lastAttemptSec := ts
          lastSuccessSec? := none
          lastSuccessIso? := none
          lastError? := some reason
          lastErrorIso? := some tsIso
        }
    | none =>
      {
        providerId := providerId
        fetchedSec := ts
        fetchedIso := tsIso
        payload := fresh
        refreshing := false
        lastAttemptSec := ts
        lastSuccessSec? := none
        lastSuccessIso? := none
        lastError? := some reason
        lastErrorIso? := some tsIso
      }
  else
    {
      providerId := providerId
      fetchedSec := ts
      fetchedIso := tsIso
      payload := fresh
      refreshing := false
      lastAttemptSec := ts
      lastSuccessSec? := some ts
      lastSuccessIso? := some tsIso
      lastError? := none
      lastErrorIso? := none
    }

private def providerUsageGen (st : ProviderHubState) (pid : String) : Nat :=
  (st.usageGenerations.find? (fun (id, _) => id == pid)).map Prod.snd |>.getD 0

private def bumpProviderUsageGens (gens : Array (String × Nat)) (ids : Array String) : Array (String × Nat) :=
  ids.foldl (fun acc pid =>
    let cur := (acc.find? (fun (id, _) => id == pid)).map Prod.snd |>.getD 0
    (acc.filter (fun (id, _) => id != pid)).push (pid, cur + 1)) gens

private def isQuotaReasonSlug (s : String) : Bool :=
  s == "credential_quota" || s == "quota_exhausted" || s == "usage_limit" ||
  s == "quota" || s == "model_quota"

private def cooldownReasonSlug : CooldownReason → String
  | .rateLimit   => "rate_limit"
  | .usageLimit  => "usage_limit"
  | .authFailure => "auth_failure"
  | .overloaded  => "overloaded"
  | .serverError => "server_error"

/-- Format a cooldown duration in seconds as a concise human-readable string
    (`45s`, `5m 12s`, `45m`, `2h 15m`, `1d 19h`) instead of raw seconds like `156417s`. -/
def formatCooldownDuration (secs : UInt64) : String :=
  if secs < 60 then s!"{secs}s"
  else if secs < 3600 then
    let mins := secs / 60
    let rem := secs % 60
    if secs < 600 && rem > 0 then s!"{mins}m {rem}s" else s!"{mins}m"
  else if secs < 86400 then
    let hrs := secs / 3600
    let mins := (secs % 3600) / 60
    if mins > 0 then s!"{hrs}h {mins}m" else s!"{hrs}h"
  else
    let days := secs / 86400
    let hrs := (secs % 86400) / 3600
    if hrs > 0 then s!"{days}d {hrs}h" else s!"{days}d"

/-- True when a fresh live provider usage probe proves that an active quota cooldown
    (from an earlier 429 in CLIProxyAPI or Core) is stale because the provider's quota
    window has reset or now reports ample remaining capacity.
    Conservative by design: never clears auth/disabled states, short rate-limit bursts,
    or near-exhausted accounts (`pct_remaining < 10`) unless the live window's reset
    timestamp moved strictly past the parked cooldown's `retry_at`. -/
def shouldAutoClearStaleQuotaCooldown
    (freshUsage : JVal)
    (cooldownReason? : Option String)
    (cooldownRemSecs : UInt64)
    (cooldownRetryAtSec? : Option UInt64) : Bool := Id.run do
  if cooldownRemSecs == 0 then return false
  if !(cooldownReason?.any isQuotaReasonSlug) then return false
  let status := ((freshUsage.fieldStr? "status").getD "").trimAscii.toString.toLower
  if status != "connected" then return false
  if (freshUsage.fieldStr? "error").any (fun s => !s.trimAscii.toString.isEmpty) then return false
  if let some code := freshUsage.fieldNat? "status_code" then
    if !(200 ≤ code && code < 300) then return false
  if freshUsage.fieldBool? "codex_allowed" == some false then return false
  if freshUsage.fieldBool? "codex_limit_reached" == some true then return false
  if let some uSt := freshUsage.fieldStr? "unified_status" then
    if uSt.trimAscii.toString.toLower == "rejected" then return false
  let wins := (freshUsage.fieldArr? "optimize_windows").getD #[]
  if wins.isEmpty then return false
  let mut minRemPct : Nat := 100
  let mut maxLiveResetSec : UInt64 := 0
  for w in wins do
    match w.fieldNat? "pct_remaining" with
    | none => return false
    | some rem =>
      if rem == 0 then return false
      if rem < minRemPct then minRemPct := rem
    if let some rstIso := w.fieldStr? "reset_at" then
      if let some rstSec := parseIso8601EpochU64? rstIso then
        if rstSec > maxLiveResetSec then maxLiveResetSec := rstSec
  let movedToNewWindow : Bool :=
    match cooldownRetryAtSec? with
    | some retryAt => retryAt > 0 && maxLiveResetSec > retryAt + 300
    | none => false
  if movedToNewWindow then return true
  return cooldownRemSecs ≥ 1800 && minRemPct ≥ 10

/-- Match an OAuth-only Core provider row to a single CLIProxyAPI auth file:
    - (a) Row email set and 1 OAuth-only row + 1 file of that type carry it: match.
    - (b) Otherwise, 1 OAuth-only row and 1 file of that type, and the file's email is empty or equal to the row's: match.
    - (c) 1 row, 1 file, both emails set and different: no match.
    - (d) Anything else: no match.
    Disabled files are skipped unless `includeDisabled`: health and enable/disable need to see a
    login the provider itself disabled, while cooldown clearing prefers a live file. -/
private def matchSidecarFileForProvider?
    (hps : Array HydratedProvider)
    (files : Array SidecarAuthFileEntry)
    (hp : HydratedProvider)
    (includeDisabled : Bool := false) : Option SidecarAuthFileEntry :=
  if !(hp.hasOAuth && !hp.hasApiKey) then none
  else
    let candidateFiles := if includeDisabled then files else files.filter (fun f => !f.disabled)
    let typeFiles := candidateFiles.filter (fun (f : SidecarAuthFileEntry) =>
      providerTypeMatchesAuthType hp.providerType f.provider)
    let uniqueBound := !hp.oauthFile.isEmpty &&
      (hps.filter (fun p => p.oauthFile == hp.oauthFile)).size == 1
    let exactBound? := if uniqueBound then typeFiles.find? (fun f => f.name == hp.oauthFile) else none
    if exactBound?.isSome then exactBound?
    else
      let oauthRows := hps.filter (fun (p : HydratedProvider) =>
        p.hasOAuth && !p.hasApiKey && p.providerType == hp.providerType)
      let rowEmail := hp.accountEmail.trimAscii.toString.toLower
      let emailRows :=
        if rowEmail.isEmpty then #[]
        else oauthRows.filter (fun (p : HydratedProvider) => p.accountEmail.trimAscii.toString.toLower == rowEmail)
      let emailFiles :=
        if rowEmail.isEmpty then #[]
        else typeFiles.filter (fun (f : SidecarAuthFileEntry) => f.email.trimAscii.toString.toLower == rowEmail)
      if !rowEmail.isEmpty && emailRows.size == 1 && emailFiles.size == 1 then
        emailFiles[0]?
      else if oauthRows.size == 1 && typeFiles.size == 1 then
        let f := typeFiles[0]!
        let fileEmail := f.email.trimAscii.toString.toLower
        if fileEmail.isEmpty || fileEmail == rowEmail then some f else none
      else
        none

private def matchPreferredSidecarFileForProvider?
    (hps : Array HydratedProvider)
    (files : Array SidecarAuthFileEntry)
    (hp : HydratedProvider) : Option SidecarAuthFileEntry :=
  (matchSidecarFileForProvider? hps files hp).orElse
    (fun _ => matchSidecarFileForProvider? hps files hp (includeDisabled := true))

/-- Clear a matched sidecar auth file's parked state by toggling `disabled: true` then `disabled: false`
    via `PATCH /v0/management/auth-files/status` (2-second timeout per call).
    - If `file.remainingSecs == 0`, returns `none` without making any sidecar PATCH calls.
    - If the first PATCH (`disabled: true`) fails or the management key is missing, returns `some (502, ...)`
      naming `providerId` and stating that the sidecar cooldown was not cleared and the login was not disabled.
    - If the second PATCH (`disabled: false`) fails, retries once; if still failing, returns `some (502, ...)`
      naming `providerId`, stating that the login was left disabled, and advising to re-enable it in CLIProxyAPI
      (never exposing the file name or email). -/
private def clearSidecarAuthFileCooldown (providerId : String) (file : SidecarAuthFileEntry) : IO (Option (Nat × String × ByteArray)) := do
  if file.disabled then
    return some (jsonErr 409 "Sign in again: the login is disabled; clearing cooldown cannot re-enable it")
  if file.remainingSecs == 0 then return none
  let mgmtBase ← resolveCliProxyBaseUrl
  let some mgmtKey ← resolveCliProxyMgmtKey?
    | return some (jsonErr 502 s!"Sidecar cooldown for provider {providerId} was not cleared and the login was not disabled")
  let url := s!"{mgmtBase}/v0/management/auth-files/status"
  let disableBody : JVal := .obj #[("name", .str file.name), ("disabled", .bool true)]
  let enableBody : JVal := .obj #[("name", .str file.name), ("disabled", .bool false)]
  match ← sendJsonRequest "PATCH" url (some mgmtKey) (some disableBody) #[] 2000 65536 with
  | .ok (c, _, _) =>
    if !(200 ≤ c && c < 300) then
      return some (jsonErr 502 s!"Sidecar cooldown for provider {providerId} was not cleared and the login was not disabled")
  | .error _ =>
    return some (jsonErr 502 s!"Sidecar cooldown for provider {providerId} was not cleared and the login was not disabled")
  let tryEnable : IO Bool := do
    match ← sendJsonRequest "PATCH" url (some mgmtKey) (some enableBody) #[] 2000 65536 with
    | .ok (c, _, _) => return (200 ≤ c && c < 300)
    | .error _ => return false
  if ← tryEnable then return none
  if ← tryEnable then return none
  return some (jsonErr 502 s!"CLIProxyAPI login for provider {providerId} was left disabled because re-enabling failed after retry; re-enable it in CLIProxyAPI")

/-- Auto-clear stale Core and CLIProxyAPI quota cooldowns when a fresh live usage probe proves
    the provider's quota window has reset or now reports ample remaining capacity. -/
private def reconcileStaleQuotaCooldownAfterUsageRefresh
    (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) (fresh : JVal) (nowSec : UInt64) : IO Unit := do
  if ((fresh.fieldStr? "status").getD "").trimAscii.toString.toLower != "connected" then return
  if ((fresh.fieldArr? "optimize_windows").getD #[]).isEmpty then return
  let hps ← loadHydratedProviders store workingDir
  let matchKey := matchesProviderHealthKey hps hp
  -- 1. Check Core in-memory cooldowns (healthTracker + proxyCooldownsRef).
  let tracked ← match hub.healthTracker? with
    | some t => snapshotActiveHealthCooldowns t nowSec
    | none => pure #[]
  let refCds ← match hub.proxyCooldownsRef? with
    | some r => r.get
    | none => pure #[]
  let coreCds := (refCds ++ tracked).filter (fun c => matchKey c.accountId)
  let hasStaleCore := coreCds.any fun c =>
    let rem := c.remainingSecs nowSec
    shouldAutoClearStaleQuotaCooldown fresh (some (cooldownReasonSlug c.reason)) rem (some c.untilEpoch)
  if hasStaleCore then
    if let some r := hub.proxyCooldownsRef? then
      clearAccountCooldowns hub.healthTracker? r matchKey
        (explicitKeys := #[hp.id]) (maxOutcomeId := 0) (fallbackFence? := some hub.legacyClearFence)
    else if let some t := hub.healthTracker? then
      discard <| reactivateSubscriptionParkedAccounts t matchKey
    IO.eprintln s!"[provider-usage] auto-cleared stale Core quota cooldown for provider {hp.id} ({hp.providerType}) after live usage probe showed quota available"
  -- 2. Check CLIProxyAPI sidecar cooldown for OAuth-backed providers.
  let pType := hp.providerType.toLower
  if hp.hasOAuth && !hp.hasApiKey && (pType == "openai" || pType == "anthropic" || pType == "xai") then
    let sidecarFiles ← fetchSidecarAuthFiles
    if let some file := matchSidecarFileForProvider? hps sidecarFiles hp then
      if file.remainingSecs > 0 && !file.needsReauth then
        let retryAt? := file.retryAt?.bind parseIso8601EpochU64?
        if shouldAutoClearStaleQuotaCooldown fresh file.reason? file.remainingSecs retryAt? then
          match ← clearSidecarAuthFileCooldown hp.id file with
          | none =>
            IO.eprintln s!"[provider-usage] auto-cleared stale CLIProxyAPI quota cooldown ({formatCooldownDuration file.remainingSecs}) for provider {hp.id} ({hp.providerType}) after live usage probe showed quota available"
          | some _ => pure ()

/-- Probe a claimed provider and store the result, unless that provider's cache generation was reset
    meanwhile. Always releases the claim for its own `(providerId, generation)` and retains last-good
    data across transient failures (`PROV06`). -/
private def finishUsageRefreshWithResult (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) (generation : Nat) (releaseClaim : Bool := true) : IO (JVal × CachedUsageEntry × UInt64) := do
  let fresh ← (try probeProviderUsage hub store workingDir hp catch _ =>
    pure (.obj #[("provider_type", .str hp.providerType), ("provider_name", .str hp.name), ("status", .str "error"), ("error", .str "Provider usage probe failed")]))
  let ts ← nowEpoch
  let tsIso := formatEpochIso8601Utc ts
  let merged ← hub.mu.atomically do
    let st ← get
    let clearedTasks :=
      if releaseClaim then st.inFlightUsageTasks.filter (fun (pid, gen, _) => !(pid == hp.id && gen == generation))
      else st.inFlightUsageTasks
    let stillInFlight := clearedTasks.any (fun (pid, _, _) => pid == hp.id)
    let cleared :=
      if releaseClaim && !stillInFlight then st.refreshingProviderIds.filter (· != hp.id)
      else st.refreshingProviderIds
    let prev? := st.usageEntries.find? (fun e => e.providerId == hp.id)
    let entry := mergeUsageRefreshResult prev? hp.id fresh ts tsIso
    if providerUsageGen st hp.id == generation then
      let others := st.usageEntries.filter (fun e => e.providerId != hp.id)
      set { st with usageEntries := others.push entry, refreshingProviderIds := cleared, inFlightUsageTasks := clearedTasks }
    else if releaseClaim then
      set { st with refreshingProviderIds := cleared, inFlightUsageTasks := clearedTasks }
    return entry
  if hp.providerType.toLower == "kimi" &&
      ((fresh.fieldStr? "status").getD "").trimAscii.toString.toLower == "connected" then
    if let some tracker := hub.healthTracker? then
      let hps ← loadHydratedProviders store workingDir
      discard <| reactivateSubscriptionParkedAccounts tracker (matchesProviderHealthKey hps hp)
  reconcileStaleQuotaCooldownAfterUsageRefresh hub store workingDir hp fresh ts
  if hp.providerType.toLower == "antigravity" then
    let authFile := if !hp.boundOauthFile.isEmpty then hp.boundOauthFile else hp.oauthFile
    if !authFile.isEmpty then
      persistAntigravityUsageWindows authFile fresh ts
  return (fresh, merged, ts)

/-- Singleflight task joiner for provider usage refreshes (`PROV06`). If a refresh for `hp.id` at
    its current per-provider generation is already running, returns its existing `Task` so callers
    await one upstream probe; otherwise claims `hp.id`, spawns a single dedicated task, registers it
    atomically with its per-provider generation, and returns it. -/
private def ensureUsageRefreshTask (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) : IO (Task (Except IO.Error (JVal × CachedUsageEntry × UInt64))) :=
  hub.mu.atomically do
    let st ← get
    let generation := providerUsageGen st hp.id
    if let some (_, _, existing) := st.inFlightUsageTasks.find? (fun (pid, gen, _) => pid == hp.id && gen == generation) then
      return existing
    let updatedEntries := st.usageEntries.map (fun e => if e.providerId == hp.id then { e with refreshing := true } else e)
    let nextIds := if st.refreshingProviderIds.contains hp.id then st.refreshingProviderIds else st.refreshingProviderIds.push hp.id
    let task ← IO.asTask (prio := .dedicated) (finishUsageRefreshWithResult hub store workingDir hp generation (releaseClaim := true))
    set { st with
      usageEntries := updatedEntries
      refreshingProviderIds := nextIds
      inFlightUsageTasks := st.inFlightUsageTasks.push (hp.id, generation, task)
    }
    return task

private def awaitSingleflightUsageRefresh (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) : IO (JVal × CachedUsageEntry × UInt64) := do
  let task ← ensureUsageRefreshTask hub store workingDir hp
  match ← IO.wait task with
  | .ok res => return res
  | .error _ =>
    let ts ← nowEpoch
    let tsIso := formatEpochIso8601Utc ts
    let errJv : JVal := .obj #[("provider_type", .str hp.providerType), ("provider_name", .str hp.name), ("status", .str "error"), ("error", .str "Provider usage probe failed")]
    let entry := mergeUsageRefreshResult none hp.id errJv ts tsIso
    return (errJv, entry, ts)

private def refreshProviderUsageAsync (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (hp : HydratedProvider) : IO Unit := do
  discard <| ensureUsageRefreshTask hub store workingDir hp

/-- An account was just turned on: drop its cached usage (a fresh generation also orphans any
    probe still running for the old state) and start a probe now, so the bulk usage snapshot
    carries the account on the client's next read instead of after a later background pass. -/
def refreshProviderUsageOnEnable (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (providerId : String) : IO Unit := do
  hub.mu.atomically do
    modify fun st => { st with
      usageGenerations := bumpProviderUsageGens st.usageGenerations #[providerId]
      usageEntries := st.usageEntries.filter (·.providerId != providerId) }
  let hps ← loadHydratedProviders store workingDir
  if let some hp := hps.find? (·.id == providerId) then
    if hp.enabled && (hp.hasApiKey || hp.hasOAuth) && !usageProbeOnDemandOnly hp then
      refreshProviderUsageAsync hub store workingDir hp

/-- Join the existing observation-only probe for stale accounts. Never hold
the admission mutex or the hub state lock while waiting for the vendor. -/
def refreshStaleAntigravityUsage (hub : ProviderRuntimeHub) (store : CoreStore)
    (workingDir : String) (accounts : Array HydratedProvider) (now : UInt64) : IO Unit := do
  if ← isHermeticTestMode then return
  let entries ← hub.mu.atomically do return (← get).usageEntries
  let mut tasks := #[]
  for hp in accounts do
    if hp.providerType == "antigravity" && hp.enabled && !hp.boundOauthFile.isEmpty &&
        !entries.any (fun e => e.providerId == hp.id &&
          now < max e.fetchedSec e.lastAttemptSec + usageRefreshAfterSecs) then
      tasks := tasks.push (← ensureUsageRefreshTask hub store workingDir hp)
  for task in tasks do
    discard <| IO.wait task

/-- One pass of the background usage upkeep: refresh enabled observation-only adapters
    with credentials whose entry is missing or older than `refreshAfterSecs`, one at a time,
    `spreadMs` apart, through the shared singleflight task table (`PROV06`). It runs with no
    client open, so a login the vendor rejects is reported as `needs_reauth` before anyone looks.
    It only reads usage: renewing a login stays with CLIProxyAPI. Returns the ids it refreshed. -/
def runProviderUsageUpkeepPass (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (spreadMs : UInt32 := 2000) (refreshAfterSecs : UInt64 := usageRefreshAfterSecs) : IO (Array String) := do
  let hps ← loadHydratedProviders store workingDir
  if let some resolve := hub.resolveTransport? then
    for hp in hps do
      if hp.enabled && hp.providerType == "antigravity" then
        let now ← nowEpoch
        if now.toNat < OrbBin.GoogleAiPlan.pilotEndEpoch then
          try
            OrbCore.GoogleAiPlanAccounts.refreshMeter store.rootDir hp.id now.toNat fun token => do
              let .ok (200, _, some body) ← sendJsonRequest "GET"
                "https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota"
                (some token) none #[("Accept", "application/json")] 5000 65536
                (some (resolve "antigravity" hp.id)) | return none
              return planQuotaReading? body
          catch _ => pure ()
  let mut refreshed : Array String := #[]
  for hp in hps do
    -- Only observation-only adapters belong on a timer. Other adapters can mint a
    -- key or send billable inference even though their caller asks for usage.
    if hp.enabled && (hp.hasApiKey || hp.hasOAuth) &&
        #["antigravity", "kimi", "zai", "minimax", "xai"].contains hp.providerType.toLower then
      if !refreshed.isEmpty && spreadMs > 0 then IO.sleep spreadMs
      let nowSec ← nowEpoch
      let shouldStart ← hub.mu.atomically do
        let st ← get
        let curGen := providerUsageGen st hp.id
        let isFresh := st.usageEntries.any (fun e =>
          e.providerId == hp.id && nowSec < max e.fetchedSec e.lastAttemptSec + refreshAfterSecs)
        let isInFlight := st.inFlightUsageTasks.any (fun (pid, gen, _) => pid == hp.id && gen == curGen)
        return !isFresh && !isInFlight
      if shouldStart then
        discard <| awaitSingleflightUsageRefresh hub store workingDir hp
        refreshed := refreshed.push hp.id
  return refreshed

/-- The background usage upkeep duty of a serving Core: first pass after 20 s, then one every
    `usageRefreshAfterSecs`. An error in one pass never ends the duty. -/
def providerUsageUpkeepLoop (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String) : IO Unit := do
  if ← isHermeticTestMode then return
  IO.sleep 20000
  while !(← store.closedRef.get) do
    try discard <| runProviderUsageUpkeepPass hub store workingDir
    catch e => IO.eprintln s!"[sandboxed-sh] provider usage upkeep pass failed: {e}"
    IO.sleep (usageRefreshAfterSecs * 1000).toUInt32

private def decorateCachedUsage (entry : CachedUsageEntry) (nowSec : UInt64) : JVal :=
  let base := (entry.payload.setField "cached" (.bool true)).setField "fetched_at" (.str entry.fetchedIso)
  let withSuccess := match entry.lastSuccessIso? with
    | some iso => base.setField "last_success_at" (.str iso)
    | none => base
  let withErr := match entry.lastError?, entry.lastErrorIso? with
    | some msg, some iso =>
      (withSuccess.setField "last_error" (.str msg)).setField "last_error_at" (.str iso)
    | some msg, none =>
      withSuccess.setField "last_error" (.str msg)
    | none, _ => withSuccess
  if nowSec >= entry.fetchedSec + usageStaleAfterSecs then
    withErr.setField "stale" (.bool true)
  else
    withErr

/-! ## Fast Indexed `GET /api/ai/usage/summary` over `proxy_usage` -/

/-- Strictly parse `window` (`all`, `Nh`, `Nd`, `Nw` with `N >= 1` and at most 10 years).
    Returns `.error` on invalid values so callers return HTTP 400 (`PROV07`/`HTTP-09`). -/
def parseUsageWindow (raw? : Option String) (defaultWin : String := "24h") : Except String (String × Option UInt64) :=
  let raw := (raw?.map (·.trimAscii.toString)).filter (!·.isEmpty) |>.getD defaultWin
  let w := raw.toLower
  if w == "all" then .ok ("all", none)
  else if w.length < 2 then
    .error s!"Invalid window `{raw}`: use all, or a positive integer followed by h, d, or w (e.g. 1h, 24h, 7d)"
  else
    let unit := (w.drop (w.length - 1)).toString
    let digits := (w.dropEnd 1).toString
    let perUnitHours? : Option Nat :=
      match unit with
      | "h" => some 1
      | "d" => some 24
      | "w" => some 168
      | _ => none
    match perUnitHours?, digits.toNat? with
    | some perHr, some n =>
      if n == 0 || !digits.toList.all Char.isDigit then
        .error s!"Invalid window `{raw}`: duration must be a positive integer"
      else
        let hours := n * perHr
        if hours > 24 * 366 * 10 then
          .error s!"Invalid window `{raw}`: exceeds maximum 10-year span"
        else
          .ok (s!"{n}{unit}", some (hours * 3600).toUInt64)
    | _, _ =>
      .error s!"Invalid window `{raw}`: use all, or a positive integer followed by h, d, or w (e.g. 1h, 24h, 7d)"

/-- Parameterized SQL `AND ...` predicate fragment with positional `?N` bindings. -/
private structure SqlFilter where
  clause : String := ""
  args   : Array String := #[]

private def SqlFilter.append (a b : SqlFilter) : SqlFilter :=
  { clause := a.clause ++ b.clause, args := a.args ++ b.args }

private def mkInPlaceholders (startIdx : Nat) (vals : Array String) : String :=
  let parts := (List.range vals.size).map (fun i => s!"?{startIdx + i}")
  "(" ++ String.intercalate "," parts ++ ")"

/-- SQL expression classifying native harness usage (`account_id LIKE 'native:%'`) as `'harness'`
    and proxied router usage as `'router'` (`PROV07`). -/
private def usageSourceSqlExpr : String :=
  "CASE WHEN COALESCE(proxy_usage.account_id,'') LIKE 'native:%' THEN 'harness' ELSE 'router' END"

/-- Fail-closed parameterized caller scope predicate for `proxy_usage` (`PROV07`).
    Matches direct caller `owner_user_id` rows and legacy empty-owner mission-owned rows
    (never letting a spoofed `mission_id` pull another user's `owner_user_id` rows into view). -/
private def callerUsageScope (callerUserId : String) (effAdmin : Bool) (startIdx : Nat) : SqlFilter :=
  if effAdmin then {}
  else if callerUserId.trimAscii.isEmpty then { clause := " AND 1=0" }
  else
    { clause := s!" AND (COALESCE(proxy_usage.owner_user_id,'')=?{startIdx} OR (COALESCE(proxy_usage.owner_user_id,'')='' AND COALESCE(proxy_usage.mission_id,'')<>'' AND proxy_usage.mission_id IN (SELECT id FROM missions WHERE owner_user_id=?{startIdx})))"
      args := #[callerUserId] }

/-- Fail-closed parameterized caller scope predicate for `proxy_outcomes` (`HTTP-08`/`HTTP-09`). -/
private def callerOutcomeScope (callerUserId : String) (effAdmin : Bool) (startIdx : Nat) : SqlFilter :=
  if effAdmin then {}
  else if callerUserId.trimAscii.isEmpty then { clause := " AND 1=0" }
  else
    { clause := s!" AND (COALESCE(owner_user_id,'')=?{startIdx} OR (COALESCE(owner_user_id,'')='' AND COALESCE(mission_id,'')<>'' AND mission_id IN (SELECT id FROM missions WHERE owner_user_id=?{startIdx})))"
      args := #[callerUserId] }

/-- Parse a comma-separated, case-insensitive usage filter list (`PROV07`). -/
private def parseFilterList (qMap : Array (String × String)) (key : String) : Array String :=
  match qParam? qMap key with
  | none => #[]
  | some raw =>
    (raw.splitOn ",").toArray.filterMap fun part =>
      let t := part.trimAscii.toString.toLower
      if t.isEmpty then none else some t

/-- Build parameterized SQL `AND ...` predicates for all 7 documented `/api/ai/usage/summary`
    query filters (`source`, `provider`, `backend`, `mission`, `api_key`, `model`, `caller_kind`,
    `PROV07`). All values are bound via positional `?N` parameters (never string-interpolated). -/
private def buildUsageFilterSql (qMap : Array (String × String)) (startIdx : Nat) : SqlFilter := Id.run do
  let mut clause := ""
  let mut args : Array String := #[]
  let rawSources := parseFilterList qMap "source"
  if !rawSources.isEmpty then
    let normSources := rawSources.map fun s => if s == "proxy" then "router" else s
    let ph := mkInPlaceholders (startIdx + args.size) normSources
    clause := clause ++ s!" AND {usageSourceSqlExpr} IN {ph}"
    args := args ++ normSources
  let providers := parseFilterList qMap "provider"
  if !providers.isEmpty then
    let ph := mkInPlaceholders (startIdx + args.size) providers
    clause := clause ++ s!" AND LOWER(COALESCE(NULLIF(proxy_usage.provider,''),'unknown')) IN {ph}"
    args := args ++ providers
  let models := parseFilterList qMap "model"
  if !models.isEmpty then
    let ph := mkInPlaceholders (startIdx + args.size) models
    clause := clause ++ s!" AND LOWER(COALESCE(NULLIF(proxy_usage.model,''),'unknown')) IN {ph}"
    args := args ++ models
  let missions := parseFilterList qMap "mission"
  if !missions.isEmpty then
    let ph := mkInPlaceholders (startIdx + args.size) missions
    clause := clause ++ s!" AND LOWER(COALESCE(proxy_usage.mission_id,'')) IN {ph}"
    args := args ++ missions
  let callerKinds := parseFilterList qMap "caller_kind"
  if !callerKinds.isEmpty then
    let ph := mkInPlaceholders (startIdx + args.size) callerKinds
    clause := clause ++ s!" AND LOWER(COALESCE(NULLIF(proxy_usage.caller_kind,''),'mission')) IN {ph}"
    args := args ++ callerKinds
  let apiKeys := parseFilterList qMap "api_key"
  if !apiKeys.isEmpty then
    let ph := mkInPlaceholders (startIdx + args.size) apiKeys
    clause := clause ++ s!" AND LOWER(COALESCE(proxy_usage.api_key_id,'')) IN {ph}"
    args := args ++ apiKeys
  let backends := parseFilterList qMap "backend"
  if !backends.isEmpty then
    let ph := mkInPlaceholders (startIdx + args.size) backends
    clause := clause ++ s!" AND LOWER(COALESCE((SELECT NULLIF(m.backend,'') FROM missions m WHERE m.id = proxy_usage.mission_id LIMIT 1), 'proxy')) IN {ph}"
    args := args ++ backends
  return { clause, args }

private def mkUsageWhere (sinceIso? : Option String) (callerUserId : String) (effAdmin : Bool)
    (qMap : Array (String × String)) : String × Array String :=
  let (baseWhere, baseArgs) := match sinceIso? with
    | some s => ("WHERE proxy_usage.timestamp >= ?1", #[s])
    | none => ("WHERE 1=1", #[])
  let cScope := callerUsageScope callerUserId effAdmin (baseArgs.size + 1)
  let qFilter := buildUsageFilterSql qMap (baseArgs.size + cScope.args.size + 1)
  let combined := SqlFilter.append cScope qFilter
  (baseWhere ++ combined.clause, baseArgs ++ combined.args)

private def mkTotalsJv (ev inp outTok cRead cCreate reas costCents : Nat) : JVal :=
  -- Reasoning is a breakdown of output, already included by both Responses
  -- and Google usageMetadata. Keep it visible without counting it twice.
  let totalTok := ProxyUsage.total { input := inp, output := outTok, cacheRead := cRead, cacheCreate := cCreate }
  let billableTok := totalTok - cRead
  .obj #[
    ("events", JVal.nat ev),
    ("requests", JVal.nat ev),
    ("input_tokens", JVal.nat inp),
    ("output_tokens", JVal.nat outTok),
    ("cache_read_tokens", JVal.nat cRead),
    ("cache_creation_tokens", JVal.nat cCreate),
    ("reasoning_tokens", JVal.nat reas),
    ("total_tokens", JVal.nat totalTok),
    ("billable_tokens", JVal.nat billableTok),
    ("recorded_cost_cents", JVal.nat costCents),
    ("estimated_cost_cents", JVal.nat costCents)
  ]

private def queryTotalsSince (store : CoreStore) (sinceIso? : Option String)
    (callerUserId : String) (effAdmin : Bool) (qMap : Array (String × String)) : IO (Except String JVal) := do
  let (whereSql, args) := mkUsageWhere sinceIso? callerUserId effAdmin qMap
  let sql := s!"SELECT COUNT(*), COALESCE(SUM(input_tokens),0), COALESCE(SUM(output_tokens),0), COALESCE(SUM(cache_read_tokens),0), COALESCE(SUM(cache_creation_tokens),0), COALESCE(SUM(reasoning_tokens),0), COALESCE(SUM(cost_cents),0) FROM proxy_usage {whereSql};"
  match ← execParamQuery store.missionsDb sql args with
  | .ok rs =>
    if rs.size > 1 then
      let r := rs[1]!
      let n (i : Nat) := ((r[i]?).bind String.toNat?).getD 0
      return .ok (mkTotalsJv (n 0) (n 1) (n 2) (n 3) (n 4) (n 5) (n 6))
    return .ok (mkTotalsJv 0 0 0 0 0 0 0)
  | .error e => return .error e

private def queryGroupedUsageBuckets (store : CoreStore) (colExpr : String) (sinceIso? : Option String) (limit : Nat)
    (callerUserId : String) (effAdmin : Bool) (qMap : Array (String × String))
    (labelExpr? : Option String := none) (fromClause : String := "proxy_usage")
    (nullKeyVal : Option String := some "unknown") (nullLabelVal : Option String := none)
    (extraWhereSql : String := "") : IO (Except String (Array JVal)) := do
  let (whereSql, baseArgs) := mkUsageWhere sinceIso? callerUserId effAdmin qMap
  let limParam := s!"?{baseArgs.size + 1}"
  let args := baseArgs.push (toString limit)
  let lblCol := labelExpr?.getD colExpr
  let sql :=
    s!"SELECT {colExpr} AS k, {lblCol} AS lbl, COUNT(*), COALESCE(SUM(proxy_usage.input_tokens),0), COALESCE(SUM(proxy_usage.output_tokens),0), " ++
    s!"COALESCE(SUM(proxy_usage.cache_read_tokens),0), COALESCE(SUM(proxy_usage.cache_creation_tokens),0), COALESCE(SUM(proxy_usage.reasoning_tokens),0), COALESCE(SUM(proxy_usage.cost_cents),0) " ++
    s!"FROM {fromClause} {whereSql}{extraWhereSql} GROUP BY k ORDER BY SUM(proxy_usage.input_tokens + proxy_usage.output_tokens) DESC LIMIT {limParam};"
  match ← execParamQuery store.missionsDb sql args with
  | .error e => return .error e
  | .ok rs =>
    let mut out : Array JVal := #[]
    for i in [1:rs.size] do
      let r := rs[i]!
      let key := ((r[0]?).getD "").trimAscii.toString
      let lblRaw := ((r[1]?).getD "").trimAscii.toString
      let (keyJv, lblJv) : JVal × JVal :=
        if key.isEmpty then
          let kJv := match nullKeyVal with | some d => .str d | none => .null
          let lJv := match nullLabelVal.orElse (fun _ => nullKeyVal) with | some d => .str d | none => .null
          (kJv, lJv)
        else
          let effLbl := if lblRaw.isEmpty then key else lblRaw
          (.str key, .str effLbl)
      let n (idx : Nat) := ((r[idx]?).bind String.toNat?).getD 0
      let totObj := mkTotalsJv (n 2) (n 3) (n 4) (n 5) (n 6) (n 7) (n 8)
      let totPairs := totObj.asObj?.getD #[]
      out := out.push (.obj (#[("key", keyJv), ("label", lblJv)] ++ totPairs))
    return .ok out

/-- Walks `missions.parent_mission_id` to the root mission id, mirroring the bounded walk in
    `ResourcesAndSystem.resolveRootMission`: a depth cap of 8 plus a visited set means a parent
    cycle terminates, and a mission id with no `missions` row is its own root. -/
private def resolveRootMissionId (store : CoreStore) (mid : String) : IO String := do
  let mut cur := mid
  let mut visited : Array String := #[cur]
  for _hop in [0:8] do
    match ← execParamQuery store.missionsDb
        "SELECT COALESCE(parent_mission_id,'') FROM missions WHERE id=?1 LIMIT 1;" #[cur] with
    | .ok rs =>
      if rs.size ≤ 1 then return cur
      let parent := (rs[1]![0]?).getD ""
      if parent.isEmpty || parent == cur || visited.contains parent then return cur
      cur := parent
      visited := visited.push cur
    | .error _ => return cur
  return cur

/-- Rolls `by_mission` buckets up to their root mission (`missions.parent_mission_id`) and applies
    `limit` after the merge, so a parent never loses a child to a pre-merge top cut. -/
private def rollupByRootMission (store : CoreStore) (byMission : Array JVal) (limit : Nat) : IO (Array JVal) := do
  let mut roots : Array (String × Nat × Nat × Nat × Nat × Nat × Nat × Nat) := #[]
  let mut anyNull := false
  let mut nullAcc : Nat × Nat × Nat × Nat × Nat × Nat × Nat := (0, 0, 0, 0, 0, 0, 0)
  for b in byMission do
    let g (field : String) : Nat := (b.fieldNat? field).getD 0
    let ev := g "events"
    let inp := g "input_tokens"
    let outTok := g "output_tokens"
    let cRead := g "cache_read_tokens"
    let cCreate := g "cache_creation_tokens"
    let reas := g "reasoning_tokens"
    let costCents := g "recorded_cost_cents"
    match b.field? "key" with
    | some (.str key) =>
      let root ← resolveRootMissionId store key
      match roots.findIdx? (fun (k, _, _, _, _, _, _, _) => k == root) with
      | some idx =>
        let (k, e0, e1, e2, e3, e4, e5, e6) := roots[idx]!
        roots := roots.set! idx (k, e0 + ev, e1 + inp, e2 + outTok, e3 + cRead, e4 + cCreate, e5 + reas, e6 + costCents)
      | none =>
        roots := roots.push (root, ev, inp, outTok, cRead, cCreate, reas, costCents)
    | _ =>
      anyNull := true
      let (n0, n1, n2, n3, n4, n5, n6) := nullAcc
      nullAcc := (n0 + ev, n1 + inp, n2 + outTok, n3 + cRead, n4 + cCreate, n5 + reas, n6 + costCents)
  let mut out : Array (Nat × Option String × JVal) := #[]
  for (root, ev, inp, outTok, cRead, cCreate, reas, costCents) in roots do
    let totPairs := (mkTotalsJv ev inp outTok cRead cCreate reas costCents).asObj?.getD #[]
    out := out.push (inp + outTok, some root, .obj (#[("key", .str root), ("label", .str root)] ++ totPairs))
  if anyNull then
    let (ev, inp, outTok, cRead, cCreate, reas, costCents) := nullAcc
    let totPairs := (mkTotalsJv ev inp outTok cRead cCreate reas costCents).asObj?.getD #[]
    out := out.push (inp + outTok, none, .obj (#[("key", .null), ("label", .null)] ++ totPairs))
  let sorted := out.qsort fun (tA, kA, _) (tB, kB, _) =>
    if tA != tB then tA > tB
    else match kA, kB with
      | some a, some b => a < b
      | some _, none => true
      | none, _ => false
  return sorted.toList.take (Nat.min limit sorted.size) |>.toArray |>.map (fun (_, _, jv) => jv)

private def queryModelUsageBuckets (store : CoreStore) (sinceIso? : Option String) (limit : Nat)
    (callerUserId : String) (effAdmin : Bool) (qMap : Array (String × String)) : IO (Except String (Array JVal)) := do
  let (whereSql, baseArgs) := mkUsageWhere sinceIso? callerUserId effAdmin qMap
  let limParam := s!"?{baseArgs.size + 1}"
  let args := baseArgs.push (toString limit)
  let sql :=
    -- Clients key each model by source. Attribute that bucket only when
    -- every request identifies the same provider, including after filtering.
    "SELECT COALESCE(NULLIF(model,''),'unknown') AS m, " ++
    "CASE WHEN MIN(COALESCE(provider,'')) = MAX(COALESCE(provider,'')) THEN MAX(provider) ELSE '' END AS p, " ++
    s!"{usageSourceSqlExpr} AS src, " ++
    "COUNT(*), COALESCE(SUM(input_tokens),0), COALESCE(SUM(output_tokens),0), " ++
    "COALESCE(SUM(cache_read_tokens),0), COALESCE(SUM(cache_creation_tokens),0), COALESCE(SUM(reasoning_tokens),0), COALESCE(SUM(cost_cents),0) " ++
    s!"FROM proxy_usage {whereSql} GROUP BY m, src ORDER BY SUM(input_tokens + output_tokens) DESC LIMIT {limParam};"
  match ← execParamQuery store.missionsDb sql args with
  | .error e => return .error e
  | .ok rs =>
    let mut out : Array JVal := #[]
    for i in [1:rs.size] do
      let r := rs[i]!
      let mdl := ((r[0]?).getD "unknown").trimAscii.toString
      let effMdl := if mdl.isEmpty then "unknown" else mdl
      let prov := ((r[1]?).getD "").trimAscii.toString
      let src := ((r[2]?).getD "router").trimAscii.toString
      let n (idx : Nat) := ((r[idx]?).bind String.toNat?).getD 0
      let totObj := mkTotalsJv (n 3) (n 4) (n 5) (n 6) (n 7) (n 8) (n 9)
      let totPairs := totObj.asObj?.getD #[]
      out := out.push (.obj (#[
        ("key", .str effMdl),
        ("label", .str effMdl),
        ("model", .str effMdl),
        ("provider", if prov.isEmpty || prov == "unknown" then .null else .str prov),
        ("source", .str (if src.isEmpty then "router" else src))
      ] ++ totPairs))
    return .ok out

def buildAiUsageSummaryJson (store : CoreStore) (qMap : Array (String × String))
    (callerUserId : String := "") (effAdmin : Bool := true) : IO (Except (Nat × String) JVal) := do
  let nowSec ← nowEpoch
  let nowIso := formatEpochIso8601Utc nowSec
  let (win, winSecs?) ← match parseUsageWindow (qParam? qMap "window") "24h" with
    | .ok pair => pure pair
    | .error msg => return .error (400, msg)
  let compact := ((qParam? qMap "compact").getD "false") == "true"
  let topLimit := Nat.min 50 (Nat.max 1 (((qParam? qMap "top_limit").bind String.toNat?).getD 10))
  let winStartIso? := winSecs?.map (fun s => formatEpochIso8601Utc (if nowSec > s then nowSec - s else 0))
  let sinceJv : JVal := match winStartIso? with | some s => .str s | none => .null
  let dayStartSec := (nowSec / 86400) * 86400
  let todayIso := formatEpochIso8601Utc dayStartSec
  let weekIso := formatEpochIso8601Utc (if nowSec > 604800 then nowSec - 604800 else 0)
  let dbFail (e : String) : Except (Nat × String) JVal := .error (500, s!"Usage summary query failed: {e}")

  let .ok totals ← queryTotalsSince store winStartIso? callerUserId effAdmin qMap | return dbFail "totals"
  let .ok todayTotals ← queryTotalsSince store (some todayIso) callerUserId effAdmin qMap | return dbFail "today"
  let .ok weekTotals ← queryTotalsSince store (some weekIso) callerUserId effAdmin qMap | return dbFail "week"
  let .ok bySource ← queryGroupedUsageBuckets store usageSourceSqlExpr winStartIso? topLimit callerUserId effAdmin qMap
    (labelExpr? := some "CASE WHEN COALESCE(proxy_usage.account_id,'') LIKE 'native:%' THEN 'Harness' ELSE 'Router' END")
    | return dbFail "by_source"
  let .ok byRoute ← queryGroupedUsageBuckets store
    "CASE WHEN COALESCE(proxy_usage.account_id,'') LIKE 'native:%' THEN 'harness_direct' ELSE 'proxy' END"
    winStartIso? topLimit callerUserId effAdmin qMap
    (labelExpr? := some "CASE WHEN COALESCE(proxy_usage.account_id,'') LIKE 'native:%' THEN 'Harness direct' ELSE 'Proxy' END")
    | return dbFail "by_route"
  let .ok byBackend ← queryGroupedUsageBuckets store "COALESCE(NULLIF(m.backend,''), 'proxy')" winStartIso? topLimit callerUserId effAdmin qMap
    (fromClause := "proxy_usage LEFT JOIN missions m ON m.id = proxy_usage.mission_id")
    | return dbFail "by_backend"
  let .ok byApiKey ← queryGroupedUsageBuckets store "proxy_usage.api_key_id" winStartIso? topLimit callerUserId effAdmin qMap
    (labelExpr? := some "COALESCE(NULLIF(proxy_usage.api_key_name,''), proxy_usage.api_key_id)")
    (extraWhereSql := " AND COALESCE(proxy_usage.api_key_id,'')<>''")
    | return dbFail "by_api_key"
  let .ok byProvider ← queryGroupedUsageBuckets store "COALESCE(NULLIF(proxy_usage.provider,''),'unknown')" winStartIso? topLimit callerUserId effAdmin qMap
    | return dbFail "by_provider"
  let .ok byModel ← queryModelUsageBuckets store winStartIso? topLimit callerUserId effAdmin qMap
    | return dbFail "by_model"
  let .ok byAccount ← queryGroupedUsageBuckets store "COALESCE(NULLIF(proxy_usage.account_id,''),'unattributed')" winStartIso? topLimit callerUserId effAdmin qMap
    | return dbFail "by_account"
  let .ok byCaller ← queryGroupedUsageBuckets store "COALESCE(NULLIF(proxy_usage.caller_kind,''),'mission')" winStartIso? topLimit callerUserId effAdmin qMap
    | return dbFail "by_caller_kind"
  let .ok byPurpose ← queryGroupedUsageBuckets store "COALESCE(NULLIF(proxy_usage.purpose,''),'turn')" winStartIso? topLimit callerUserId effAdmin qMap
    | return dbFail "by_purpose"
  let .ok byMissionAll ← queryGroupedUsageBuckets store "COALESCE(NULLIF(proxy_usage.mission_id,''),'')" winStartIso? 1000 callerUserId effAdmin qMap
    (nullKeyVal := none) (nullLabelVal := none)
    | return dbFail "by_mission"
  let byMission := byMissionAll.toList.take topLimit |>.toArray
  let byRootMission ← rollupByRootMission store byMissionAll topLimit

  let (effWhere, dArgs) := mkUsageWhere winStartIso? callerUserId effAdmin qMap
  let dayLimit : Nat :=
    match winSecs? with
    | some s => Nat.min 366 (Nat.max 1 ((s.toNat + 86399) / 86400 + 1))
    | none => 14
  let mut dayCallers : Array (String × Array (String × JVal)) := #[]
  let .ok dcrs ← execParamQuery store.missionsDb
      s!"SELECT substr(proxy_usage.timestamp,1,10) AS d, COALESCE(NULLIF(proxy_usage.caller_kind,''),'mission') AS ck, COUNT(*) FROM proxy_usage {effWhere} GROUP BY d, ck;"
      dArgs | return dbFail "day_callers"
  for i in [1:dcrs.size] do
    let r := dcrs[i]!
    let d := ((r[0]?).getD "").trimAscii.toString
    let ck := ((r[1]?).getD "mission").trimAscii.toString
    let c := ((r[2]?).bind String.toNat?).getD 0
    if !d.isEmpty && c > 0 then
      match dayCallers.findIdx? (fun (dk, _) => dk == d) with
      | some idx =>
        let (_, cur) := dayCallers[idx]!
        dayCallers := dayCallers.set! idx (d, cur.push (ck, JVal.nat c))
      | none =>
        dayCallers := dayCallers.push (d, #[(ck, JVal.nat c)])

  let mut byDay : Array JVal := #[]
  let .ok drs ← execParamQuery store.missionsDb
      s!"SELECT substr(proxy_usage.timestamp,1,10) AS d, COUNT(*), COALESCE(SUM(proxy_usage.input_tokens),0), COALESCE(SUM(proxy_usage.output_tokens),0), COALESCE(SUM(proxy_usage.cache_read_tokens),0), COALESCE(SUM(proxy_usage.cache_creation_tokens),0), COALESCE(SUM(proxy_usage.reasoning_tokens),0), COALESCE(SUM(proxy_usage.cost_cents),0), COALESCE(SUM(CASE WHEN COALESCE(proxy_usage.account_id,'') LIKE 'native:%' THEN 0 ELSE 1 END),0) FROM proxy_usage {effWhere} GROUP BY d ORDER BY d DESC LIMIT ?{dArgs.size + 1};"
      (dArgs.push (toString dayLimit)) | return dbFail "by_day"
  for i in [1:drs.size] do
    let r := drs[i]!
    let dKey := ((r[0]?).getD "")
    let n (idx : Nat) := ((r[idx]?).bind String.toNat?).getD 0
    let dayTot := mkTotalsJv (n 1) (n 2) (n 3) (n 4) (n 5) (n 6) (n 7)
    let dayPairs := dayTot.asObj?.getD #[]
    let ckPairs := (dayCallers.find? (fun (dk, _) => dk == dKey)).map (·.2) |>.getD #[]
    byDay := byDay.push (.obj (#[
      ("day", .str dKey),
      ("router_requests", JVal.nat (n 8)),
      ("by_caller_kind", .obj ckPairs),
      ("totals", dayTot)
    ] ++ dayPairs))

  let mut byHour : Array JVal := #[]
  let mut recent : Array JVal := #[]
  if !compact then
    let mut hourCallers : Array (String × Array (String × JVal)) := #[]
    let .ok hcrs ← execParamQuery store.missionsDb
        s!"SELECT substr(proxy_usage.timestamp,1,13) AS h, COALESCE(NULLIF(proxy_usage.caller_kind,''),'mission') AS ck, COUNT(*) FROM proxy_usage {effWhere} GROUP BY h, ck;"
        dArgs | return dbFail "hour_callers"
    for i in [1:hcrs.size] do
      let r := hcrs[i]!
      let h := ((r[0]?).getD "").trimAscii.toString
      let ck := ((r[1]?).getD "mission").trimAscii.toString
      let c := ((r[2]?).bind String.toNat?).getD 0
      if !h.isEmpty && c > 0 then
        match hourCallers.findIdx? (fun (hk, _) => hk == h) with
        | some idx =>
          let (_, cur) := hourCallers[idx]!
          hourCallers := hourCallers.set! idx (h, cur.push (ck, JVal.nat c))
        | none =>
          hourCallers := hourCallers.push (h, #[(ck, JVal.nat c)])
    -- A rolling seven days can intersect 169 UTC hours including both partial ends.
    let .ok hrs ← execParamQuery store.missionsDb
        s!"SELECT substr(proxy_usage.timestamp,1,13) AS h, COUNT(*), COALESCE(SUM(proxy_usage.input_tokens),0), COALESCE(SUM(proxy_usage.output_tokens),0), COALESCE(SUM(proxy_usage.cache_read_tokens),0), COALESCE(SUM(proxy_usage.cache_creation_tokens),0), COALESCE(SUM(proxy_usage.reasoning_tokens),0), COALESCE(SUM(proxy_usage.cost_cents),0), COALESCE(SUM(CASE WHEN COALESCE(proxy_usage.account_id,'') LIKE 'native:%' THEN 0 ELSE 1 END),0) FROM proxy_usage {effWhere} GROUP BY h ORDER BY h DESC LIMIT 169;"
        dArgs | return dbFail "by_hour"
    for i in [1:hrs.size] do
      let r := hrs[i]!
      let hKey := ((r[0]?).getD "")
      let n (idx : Nat) := ((r[idx]?).bind String.toNat?).getD 0
      let hourTot := mkTotalsJv (n 1) (n 2) (n 3) (n 4) (n 5) (n 6) (n 7)
      let hourPairs := hourTot.asObj?.getD #[]
      let ckPairs := (hourCallers.find? (fun (hk, _) => hk == hKey)).map (·.2) |>.getD #[]
      byHour := byHour.push (.obj (#[
        ("hour", .str hKey),
        ("router_requests", JVal.nat (n 8)),
        ("by_caller_kind", .obj ckPairs)
      ] ++ hourPairs))
    let .ok rrs ← execParamQuery store.missionsDb
        s!"SELECT proxy_usage.timestamp, COALESCE(proxy_usage.mission_id,''), COALESCE(proxy_usage.provider,''), COALESCE(proxy_usage.account_id,''), proxy_usage.model, proxy_usage.input_tokens, proxy_usage.output_tokens, proxy_usage.cache_read_tokens, proxy_usage.cache_creation_tokens, proxy_usage.reasoning_tokens, proxy_usage.cost_cents, COALESCE(proxy_usage.caller_kind,''), COALESCE(proxy_usage.purpose,''), COALESCE(NULLIF(m.backend,''), 'proxy'), COALESCE(proxy_usage.api_key_id,''), COALESCE(proxy_usage.api_key_name,'') FROM proxy_usage LEFT JOIN missions m ON m.id = proxy_usage.mission_id {effWhere} ORDER BY proxy_usage.id DESC LIMIT 25;"
        dArgs | return dbFail "recent"
    for i in [1:rrs.size] do
      let r := rrs[i]!
      let n (idx : Nat) := ((r[idx]?).bind String.toNat?).getD 0
      let inp := n 5; let outT := n 6; let cr := n 7; let cc := n 8; let re := n 9; let cost := n 10
      let mid := (r[1]?).getD ""
      let aid := (r[3]?).getD ""
      let bkd := ((r[13]?).getD "proxy").trimAscii.toString
      let akId := ((r[14]?).getD "").trimAscii.toString
      let akName := ((r[15]?).getD "").trimAscii.toString
      let srcStr := if aid.startsWith "native:" then "harness" else "router"
      recent := recent.push (.obj #[
        ("timestamp", .str ((r[0]?).getD nowIso)),
        ("source", .str srcStr),
        ("mission_id", if mid.isEmpty then .null else .str mid),
        ("mission_title", .null),
        ("backend", .str (if bkd.isEmpty then "proxy" else bkd)),
        ("provider", .str ((r[2]?).getD "unknown")),
        ("account_id", if aid.isEmpty then .null else .str aid),
        ("account_label", .null),
        ("account_bound", .bool (!aid.isEmpty)),
        ("model", .str ((r[4]?).getD "")),
        ("api_key_id", if akId.isEmpty then .null else .str akId),
        ("api_key_name", if akId.isEmpty || akName.isEmpty then .null else .str akName),
        ("caller_kind", .str ((r[11]?).getD "mission")),
        ("purpose", .str ((r[12]?).getD "turn")),
        ("input_tokens", JVal.nat inp),
        ("output_tokens", JVal.nat outT),
        ("cache_read_tokens", JVal.nat cr),
        ("cache_creation_tokens", JVal.nat cc),
        ("reasoning_tokens", JVal.nat re),
        ("total_tokens", JVal.nat (ProxyUsage.total { input := inp, output := outT, cacheRead := cr, cacheCreate := cc })),
        ("recorded_cost_cents", JVal.nat cost),
        ("estimated_cost_cents", JVal.nat cost)
      ])

  return .ok (.obj #[
    ("window", .str win),
    ("window_start", sinceJv),
    ("since", sinceJv),
    ("generated_at", .str nowIso),
    ("totals", totals),
    ("today", todayTotals),
    ("this_week", weekTotals),
    ("by_source", .arr bySource),
    ("by_route", .arr byRoute),
    ("by_backend", .arr byBackend),
    ("by_provider", .arr byProvider),
    ("by_account", .arr byAccount),
    ("by_model", .arr byModel),
    ("by_api_key", .arr byApiKey),
    ("by_caller_kind", .arr byCaller),
    ("by_purpose", .arr byPurpose),
    ("by_mission", .arr byMission),
    ("by_root_mission", .arr byRootMission),
    ("by_day", .arr byDay),
    ("by_hour", .arr byHour),
    ("recent", .arr recent),
    ("filters_available", .obj #[
      ("backends", .arr (byBackend.filterMap (fun b => b.field? "key"))),
      ("providers", .arr (byProvider.filterMap (fun b => b.field? "key"))),
      ("models", .arr (byModel.filterMap (fun b => b.field? "key"))),
      ("caller_kinds", .arr (byCaller.filterMap (fun b => b.field? "key"))),
      ("api_keys", .arr (byApiKey.filterMap (fun b => b.field? "key")))
    ])
  ])

/-! ## CLIProxy Login Flow (`/api/ai/providers/cli-proxy-login*`) -/

private def mapLoginSlug (raw : String) : Option (String × String × String) :=
  match raw.trimAscii.toString.toLower with
  | "anthropic" | "claude" => some ("anthropic", "claude", "redirect")
  | "openai" | "codex" => some ("codex", "codex", "redirect")
  | "xai" | "grok" => some ("xai", "xai", "device")
  | "kimi" => some ("kimi", "kimi", "device")
  | "antigravity" => some ("antigravity", "antigravity", "redirect")
  | "muse-code" | "meta" => some ("meta", "meta", "redirect")
  | _ => none

private structure AccountOutcomeSummary where
  accountId        : String
  totalCount       : Nat := 0
  okCount          : Nat := 0
  rateLimitCount   : Nat := 0
  errorCount       : Nat := 0
  latestId         : Nat := 0
  latestStatus     : String := ""
  latestHttpStatus : Nat := 0
  deriving Inhabited

/-- Load all persisted real-request auth rejections from `provider_auth_health`. -/
def loadProviderAuthHealthRows (store : CoreStore) : IO (Array (String × String)) := do
  match ← execParamQuery store.missionsDb "SELECT account_key, code FROM provider_auth_health;" #[] with
  | .ok rows =>
    return (rows.extract 1 rows.size).filterMap fun r =>
      match r[0]? with
      | some k => if k.isEmpty then none else some (k, (r[1]?).getD "")
      | none => none
  | .error _ => return #[]

/-- Read the latest `proxy_outcomes.id` watermark for clear-time fencing. -/
private def latestProxyOutcomeId (store : CoreStore) : IO Nat := do
  match ← execParamQuery store.missionsDb "SELECT COALESCE(MAX(id), 0) FROM proxy_outcomes;" #[] with
  | .ok rows => return ((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
  | .error _ => return 0

/-- Atomically load caller-scoped per-account request-outcome counts and latest outcome status
    from `proxy_outcomes` in a single SQLite statement so concurrent inserts cannot split
    aggregate vs latest-row snapshots (`HTTP-08`/`R8`). -/
private def loadAccountOutcomeSummaries (store : CoreStore)
    (callerUserId : String := "") (effAdmin : Bool := true) : IO (Array AccountOutcomeSummary) := do
  let scope := callerOutcomeScope callerUserId effAdmin 1
  let .ok rows ← execParamQuery store.missionsDb
      ("WITH agg AS (" ++
       "  SELECT account_id, COUNT(*) AS cnt, " ++
       "    COALESCE(SUM(CASE WHEN status='ok' THEN 1 ELSE 0 END), 0) AS ok_cnt, " ++
       "    COALESCE(SUM(CASE WHEN status='rate_limited_or_quota' OR http_status=429 THEN 1 ELSE 0 END), 0) AS rl_cnt, " ++
       "    COALESCE(SUM(CASE WHEN status<>'ok' THEN 1 ELSE 0 END), 0) AS err_cnt, " ++
       "    MAX(id) AS max_id " ++
       s!"  FROM proxy_outcomes WHERE COALESCE(account_id,'') <> '' AND COALESCE(superseded,0)=0{scope.clause} GROUP BY account_id" ++
       ") " ++
       "SELECT a.account_id, a.cnt, a.ok_cnt, a.rl_cnt, a.err_cnt, a.max_id, COALESCE(p.status,''), COALESCE(p.http_status,0) " ++
       "FROM agg a JOIN proxy_outcomes p ON p.id = a.max_id;") scope.args
    | return #[]
  if rows.size ≤ 1 then return #[]
  let mut out : Array AccountOutcomeSummary := Array.mkEmpty (rows.size - 1)
  for i in [1:rows.size] do
    let r := rows[i]!
    let aid := ((r[0]?).getD "").trimAscii.toString
    if !aid.isEmpty then
      let tot := ((r[1]?).bind String.toNat?).getD 0
      let okc := ((r[2]?).bind String.toNat?).getD 0
      let rlc := ((r[3]?).bind String.toNat?).getD 0
      let errc := ((r[4]?).bind String.toNat?).getD 0
      let lid := ((r[5]?).bind String.toNat?).getD 0
      let lst := ((r[6]?).getD "").trimAscii.toString
      let lhttp := ((r[7]?).bind String.toNat?).getD 0
      out := out.push {
        accountId := aid, totalCount := tot, okCount := okc,
        rateLimitCount := rlc, errorCount := errc,
        latestId := lid, latestStatus := lst, latestHttpStatus := lhttp
      }
  return out

/-- Whether a cached provider usage payload indicates an authentication rejection (`needs_reauth`
    or HTTP `401`). Shared across `loginRejected`, `usageEntrySignals`, and `clearRequestAuthEvidenceForAccount`. -/
private def usagePayloadIsReauth (payload : JVal) : Bool :=
  ((payload.fieldStr? "status").getD "").trimAscii.toString.toLower == "needs_reauth" ||
  (payload.fieldNat? "status_code").getD 0 == 401

/-- Clear persisted `provider_auth_health` and any stale `needs_reauth` cached usage entry
    for the account (or shared OAuth pool) that just succeeded on a real proxied request. -/
def clearRequestAuthEvidenceForAccount
    (hub? : Option ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (accountKey : String) : IO Unit := do
  let cleanKey := accountKey.trimAscii.toString
  if cleanKey.isEmpty then return
  let existingKeys := (← loadProviderAuthHealthRows store).map Prod.fst
  let hps ← loadHydratedProviders store workingDir
  let exactMatches := hps.filter fun hp =>
    hp.id == cleanKey ||
    (!hp.modelPrefix.isEmpty && hp.modelPrefix == cleanKey) ||
    (hp.providerType == "custom" && s!"custom:{hp.id}" == cleanKey)
  let poolMatches := hps.filter (fun hp => matchesProviderHealthKey hps hp cleanKey)
  -- Disabled and `nativeOnly` accounts never receive shared proxy pool traffic, so they must not
  -- inflate `poolMatches` and block clearing the sole active routable OAuth account.
  let routablePoolMatches := poolMatches.filter (fun hp => hp.enabled && !hp.nativeOnly)
  let activePoolMatches := if !routablePoolMatches.isEmpty then routablePoolMatches else poolMatches
  let singleOwners : Array HydratedProvider :=
    if !exactMatches.isEmpty then exactMatches
    else if activePoolMatches.size == 1 then activePoolMatches
    else #[]
  let mut keysToDelete : Array String := #[cleanKey]
  let pushDel (xs : Array String) (k : String) : Array String :=
    if k.isEmpty || xs.contains k then xs else xs.push k
  if !singleOwners.isEmpty then
    for hp in singleOwners do
      for k in providerHealthKeys hp do
        keysToDelete := pushDel keysToDelete k
      for k in existingKeys do
        if matchesProviderHealthKey hps hp k then
          keysToDelete := pushDel keysToDelete k
  else if activePoolMatches.size > 1 then
    let pType := activePoolMatches[0]!.providerType
    let sharedTypeKey := s!"cliproxyapi:{pType}"
    let sharedTypePrefix := s!"{sharedTypeKey}:"
    keysToDelete := pushDel keysToDelete sharedTypeKey
    if pType == "antigravity" then
      for k in existingKeys do
        if k.startsWith sharedTypePrefix &&
           !isFileAccountHash (k.drop sharedTypePrefix.length).toString &&
           !hps.any (fun other => other.id == k) then
          keysToDelete := pushDel keysToDelete k
  for k in keysToDelete do
    discard <| execParamQuery store.missionsDb
      "DELETE FROM provider_auth_health WHERE account_key=?1;" #[k]
  if let some hub := hub? then
    if !singleOwners.isEmpty then
      let clearIds := singleOwners.map (·.id)
      hub.mu.atomically do
        modify fun st => {
          st with
          usageEntries := st.usageEntries.filter fun e =>
            !(clearIds.contains e.providerId && usagePayloadIsReauth e.payload)
        }
    else if activePoolMatches.size > 1 then
      -- In a multi-account routable OAuth pool, a shared-pool 200 OK only contradicts cached
      -- `needs_reauth`/`401` state when EVERY routable pool member is marked reauth; if any
      -- routable sibling is healthy or unprobed, it may have served the 200 OK so broken siblings
      -- must retain their `needs_reauth` cache entry.
      let poolIds := activePoolMatches.map (·.id)
      hub.mu.atomically do
        let st ← get
        let allMarkedReauth :=
          poolIds.all fun pid =>
            st.usageEntries.any fun e => e.providerId == pid && usagePayloadIsReauth e.payload
        if allMarkedReauth then
          set {
            st with
            usageEntries := st.usageEntries.filter fun e =>
              !(poolIds.contains e.providerId && usagePayloadIsReauth e.payload)
          }

/-- The last usage probe of this account was refused for authentication. -/
def loginRejected (hub : ProviderRuntimeHub) (providerId : String) : IO Bool := do
  let entries ← hub.mu.atomically (do return (← get).usageEntries)
  return (entries.find? (fun e => e.providerId == providerId)).any
    (fun e => usagePayloadIsReauth e.payload)

/-- True when a legacy Core-owned OAuth refresh token was permanently rejected (`invalid_grant`)
    and persisted via `rejected_oauth_refresh_fingerprint`, surviving Core restarts (`PROV10`). -/
def hasPersistedRejectedRefresh (hp : HydratedProvider) : Bool :=
  !hp.rejectedRefreshFingerprint.isEmpty && !hp.oauthRefreshToken.isEmpty &&
  hp.rejectedRefreshFingerprint == anthropicRefreshTokenFingerprint hp.oauthRefreshToken

/-- The login of this provider is known to be refused: by its last usage probe, by a persisted
    permanently rejected OAuth refresh fingerprint, or by the last real request the proxy sent
    with it. When CLIProxyAPI holds the login the proxy's evidence is per provider type
    (`cliproxyapi:<type>` or `cliproxyapi:antigravity:<model>`): it reports a refusal only when
    no login of that type could serve, and one success clears it. -/
def loginRejectedFor (hub : ProviderRuntimeHub) (store : CoreStore) (hp : HydratedProvider)
    (hps? : Option (Array HydratedProvider) := none)
    (authHealthRows? : Option (Array (String × String)) := none) : IO Bool := do
  if hasPersistedRejectedRefresh hp then return true
  if ← loginRejected hub hp.id then return true
  let rows ← match authHealthRows? with
    | some rs => pure rs
    | none => loadProviderAuthHealthRows store
  let hps := hps?.getD #[hp]
  return rows.any (fun (k, _) => matchesProviderHealthKey hps hp k)

def reconcileCliLoginCompletion
    (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir : String)
    (cooldowns : IO.Ref (Array AccountCooldown)) (tracker? : Option ProviderHealthTracker)
    (sess : CliLoginSession) (now : UInt64) : IO CliLoginSession := do
  if sess.status == "completed" || sess.status == "failed" then return sess
  let started := sess.completionStartedSec?.getD now
  let files ← scanCliProxyAuthFiles
  let providers ← loadHydratedProviders store workingDir
  let target? := sess.targetProvId?.bind (fun id => providers.find? (fun hp => hp.id == id))
  let beforeFileNames := sess.beforeFiles.map Prod.fst
  let otherBoundFileNames : Array String :=
    let isOtherConfigured (p : HydratedProvider) : Bool :=
      !p.oauthFile.isEmpty &&
      (beforeFileNames.contains p.oauthFile || !p.id.startsWith "cliproxyapi:")
    match target? with
    | some hp =>
      providers.filterMap fun p =>
        if p.id != hp.id && isOtherConfigured p then some p.oauthFile else none
    | none =>
      providers.filterMap fun p => if isOtherConfigured p then some p.oauthFile else none
  -- A routed reconnect rewrites one known credential file and the sidecar keeps its
  -- `disabled` flag, so a turned-off account's own file still counts here.
  let liveFile (f : CliAuthFileInfo) : Bool := !f.disabled || sess.routedFile? == some f.fileName
  let newTypedFiles := files.filter fun f =>
    f.authType == sess.authFileType && liveFile f && !f.accessToken.isEmpty &&
    !(sess.beforeFiles.contains (f.fileName, f.fingerprint))
  let newlyCreatedUnownedFiles := newTypedFiles.filter fun f =>
    !beforeFileNames.contains f.fileName && !otherBoundFileNames.contains f.fileName
  let unownedChangedFiles := newTypedFiles.filter fun f =>
    !otherBoundFileNames.contains f.fileName
  let emailConflictFor (hp : HydratedProvider) (f : CliAuthFileInfo) : Bool :=
    let exp := hp.accountEmail.trimAscii.toString.toLower
    let got := f.email.trimAscii.toString.toLower
    !exp.isEmpty && !got.isEmpty && exp != got
  let candidate (f : CliAuthFileInfo) : Bool :=
    f.authType == sess.authFileType && liveFile f && !f.accessToken.isEmpty &&
    !(sess.beforeFiles.contains (f.fileName, f.fingerprint)) &&
    match sess.routedFile?, target? with
    | some file, some hp => f.fileName == file && accountRoutingFile providers hp == file
    | some _, none => false
    | none, none => sess.targetProvId?.isNone && !otherBoundFileNames.contains f.fileName
    | none, some hp =>
      if sess.authFileType == "codex" then accountRoutingFile providers hp == f.fileName else
        let typeOk := providerTypeMatchesAuthType hp.providerType f.authType
        let idOk := f.prefixId == hp.id || f.sandboxedProviderId == hp.id || f.accountId == hp.id
        let emailOk := !hp.accountEmail.isEmpty && !f.email.isEmpty && hp.accountEmail.toLower == f.email.toLower
        let sidecarOk := unownedChangedFiles.size == 1 && !otherBoundFileNames.contains f.fileName &&
          (f.prefixId == s!"cliproxyapi:{hp.providerType}" || f.accountId == s!"cliproxyapi:{hp.providerType}" ||
            f.prefixId.isEmpty && f.accountId.isEmpty)
        typeOk && (idOk || emailOk || sidecarOk)
  let matchedFiles := files.filter candidate
  let directFileConflict? : Option (HydratedProvider × CliAuthFileInfo) :=
    target?.bind fun hp =>
      match sess.routedFile? with
      | some file =>
        (newTypedFiles.find? (fun f => f.fileName == file && emailConflictFor hp f)).map (fun f => (hp, f))
      | none =>
        let ownConflict? := newTypedFiles.find? fun f =>
          emailConflictFor hp f &&
          (f.fileName == hp.oauthFile || f.prefixId == hp.id || f.sandboxedProviderId == hp.id || f.accountId == hp.id)
        let createdConflict? := newlyCreatedUnownedFiles.find? (emailConflictFor hp)
        (ownConflict?.orElse (fun _ => createdConflict?)).map (fun f => (hp, f))
  let conflictingTargetFile? : Option (HydratedProvider × CliAuthFileInfo) :=
    directFileConflict?.orElse fun _ =>
      target?.bind fun hp =>
        (matchedFiles.find? (emailConflictFor hp)).map (fun f => (hp, f))
  let mut result := { sess with status := "completing", completionStartedSec? := some started }
  if let some (hp, badFile) := conflictingTargetFile? then
    -- Only disable a brand-new unowned conflicting file created during this session; NEVER disable
    -- any pre-existing file or any sibling account's live credential (`PROV11`).
    if sess.routedFile?.isNone && badFile.fileName != hp.oauthFile &&
        !beforeFileNames.contains badFile.fileName && !otherBoundFileNames.contains badFile.fileName then
      if let some mgmtKey ← resolveCliProxyMgmtKey? then
        let mgmtBase ← resolveCliProxyBaseUrl
        discard <| sendJsonRequest "PATCH" s!"{mgmtBase}/v0/management/auth-files/status"
          (some mgmtKey) (some (.obj #[("name", .str badFile.fileName), ("disabled", .bool true)])) #[] 2000 65536
    result := {
      result with
      status := "failed"
      message? := some s!"Reconnected account email ({badFile.email}) does not match target account ({hp.accountEmail}); refusing to overwrite account binding."
    }
  else if matchedFiles.size > 1 then
    result := {
      result with
      status := "failed"
      message? := some "Multiple new credentials appeared for this provider; refusing ambiguous account binding. Try reconnecting again."
    }
  else if matchedFiles.size == 1 then
    let newFile := matchedFiles[0]!
    let affected := match target? with
      | some hp => #[hp]
      | none => providers.filter (fun hp => providerTypeMatchesAuthType hp.providerType sess.authFileType)
    let ids := affected.map (·.id)
    let providerType := (affected[0]?.map (·.providerType)).getD
      (if sess.authFileType == "claude" then "anthropic" else if sess.authFileType == "codex" then "openai" else sess.authFileType)
    let matchedFile? := some newFile
    let mut completedProvId := sess.targetProvId?.getD ""
    let mut bindingOk := true
    let mut bindingErr := ""
    match target? with
    | some hp =>
      let cleanEmail :=
        if !hp.accountEmail.trimAscii.isEmpty then hp.accountEmail.trimAscii.toString
        else newFile.email.trimAscii.toString
      let dbBound ←
        if (← getAIProvider? store hp.id).isSome then
          match ← bindAIProviderAuthFile store hp.id newFile.fileName cleanEmail (formatEpochIso8601Utc now) with
          | .ok ok => pure ok
          | .error e =>
            bindingOk := false
            bindingErr := s!"Failed to persist provider credential binding ({e})."
            pure false
        else
          pure false
      let legBound ← bindLegacyAIProviderAuthFile workingDir store.rootDir hp.id newFile.fileName cleanEmail
      if bindingOk && !dbBound && !legBound && hp.id != fileAccountId providerType newFile.fileName then
        -- Row is a synthetic/unpersisted row or missing from both stores; persist a durable SQLite binding.
        match ← upsertAIProvider store {
          id := hp.id
          providerType := hp.providerType
          name := hp.name
          enabled := hp.enabled
          baseUrl := hp.baseUrl
          apiKey := if hp.hasApiKey then hp.apiKey else "cli-proxy-managed"
          updatedAt := formatEpochIso8601Utc now
          createdByUserId := hp.createdByUserId
          cliProxyAuthFile := newFile.fileName
          accountEmail := cleanEmail
        } with
        | .ok () => pure ()
        | .error e =>
          bindingOk := false
          bindingErr := s!"Failed to persist provider credential binding ({e})."
    | none =>
      let newProvId := fileAccountId providerType newFile.fileName
      completedProvId := newProvId
      let baseName := (lookupProviderMeta providerType).name
      let cleanEmail := newFile.email.trimAscii.toString
      let dispName := if cleanEmail.isEmpty then baseName else s!"{baseName} ({cleanEmail})"
      match ← getAIProvider? store newProvId with
      | some _ =>
        match ← bindAIProviderAuthFile store newProvId newFile.fileName cleanEmail (formatEpochIso8601Utc now) with
        | .ok _ => pure ()
        | .error e =>
          bindingOk := false
          bindingErr := s!"Failed to update provider credential binding ({e})."
      | none =>
        match ← upsertAIProvider store {
          id := newProvId
          providerType := providerType
          name := dispName
          enabled := !newFile.disabled
          baseUrl := ""
          apiKey := "cli-proxy-managed"
          updatedAt := formatEpochIso8601Utc now
          createdByUserId := sess.userId
          cliProxyAuthFile := newFile.fileName
          accountEmail := cleanEmail
        } with
        | .ok () => pure ()
        | .error e =>
          bindingOk := false
          bindingErr := s!"Failed to persist new provider account ({e})."
    if !bindingOk then
      result := { result with status := "failed", message? := some bindingErr }
    else
      let evictIds := if !completedProvId.isEmpty && !ids.contains completedProvId then ids.push completedProvId else ids
      hub.mu.atomically do
        modify fun st => { st with
          usageGenerations := bumpProviderUsageGens st.usageGenerations evictIds
          usageEntries := st.usageEntries.filter (fun e => !evictIds.contains e.providerId)
          refreshingProviderIds := st.refreshingProviderIds.filter (fun pid => !evictIds.contains pid)
          inFlightUsageTasks := st.inFlightUsageTasks.filter (fun (pid, _, _) => !evictIds.contains pid)
        }
      if let (some hp, some nf) := (target?, matchedFile?) then
        if !hp.oauthFile.isEmpty && nf.fileName != hp.oauthFile &&
            files.any (fun f => f.fileName == hp.oauthFile && !f.disabled) then
          if let some mgmtKey ← resolveCliProxyMgmtKey? then
            let mgmtBase ← resolveCliProxyBaseUrl
            discard <| sendJsonRequest "PATCH" s!"{mgmtBase}/v0/management/auth-files/status"
              (some mgmtKey) (some (.obj #[("name", .str hp.oauthFile), ("disabled", .bool true)])) #[] 2000 65536
      if sess.targetProvId?.isNone && sess.authFileType == "antigravity" then
        if let some mgmtKey ← resolveCliProxyMgmtKey? then
          let mgmtBase ← resolveCliProxyBaseUrl
          discard <| AccountVpnSidecar.alternativeRouterAccess mgmtBase mgmtKey newFile.fileName (some false)
      let sessIsAdmin : Bool ←
        if sess.userId.isEmpty then pure true
        else match ← getUserById? store sess.userId with
          | some u => pure (u.role == "admin")
          | none => pure false
      let typeKey := s!"cliproxyapi:{providerType}"
      let typePrefix := s!"{typeKey}:"
      -- On targeted reconnects, clear only the reconnected row; on untargeted "Add subscription"
      -- logins, clear ONLY the newly created/matched file's row (never sweeping unrelated existing
      -- accounts, 64-hex `fileAccountId` rows, or `TOS_VIOLATION`-banned sibling accounts).
      let mut oauthRowIds : Array String :=
        match target? with
        | some hp =>
          if hp.hasOAuth && !hp.hasApiKey then #[hp.id] else #[]
        | none =>
          match matchedFile? with
          | some nf =>
            let linked := providers.filter (fun hp =>
              hp.hasOAuth && !hp.hasApiKey &&
              (hp.oauthFile == nf.fileName || hp.boundOauthFile == nf.fileName))
            let linkedIds := linked.map (·.id)
            let nfId := fileAccountId providerType nf.fileName
            if linkedIds.contains nfId then linkedIds else linkedIds.push nfId
          | none => #[]
      if !completedProvId.isEmpty && !oauthRowIds.contains completedProvId then
        oauthRowIds := oauthRowIds.push completedProvId
      let targetedCodex := sess.authFileType == "codex" && sess.targetProvId?.isSome
      if targetedCodex then
        let fId := fileAccountId providerType newFile.fileName
        if !oauthRowIds.contains fId then oauthRowIds := oauthRowIds.push fId
      let otherRowIds := (providers.filter (fun p => !oauthRowIds.contains p.id)).map (·.id)
      -- Only non-hash shared pool keys (e.g. `cliproxyapi:antigravity:<model>`) match the shared pool;
      -- dedicated 64-hex per-file hashes and other providers' row IDs are never wiped cross-tenant.
      let isSharedPoolKey (k : String) : Bool :=
        k == typeKey ||
        (!targetedCodex &&
          k.startsWith typePrefix &&
          !isFileAccountHash (k.drop typePrefix.length).toString &&
          !otherRowIds.contains k)
      let matchesLoginKey (k : String) : Bool :=
        oauthRowIds.contains k || isSharedPoolKey k
      let explicitLoginPrefixes := if targetedCodex then #[] else #[typePrefix]
      -- Dekker-linearizable fencing: bump `clearSeq` & clear stores FIRST, then sample
      -- `latestProxyOutcomeId` and advance outcome watermarks, then wipe persisted auth rejections.
      if sessIsAdmin then
        let explicitLoginKeys := if oauthRowIds.contains typeKey then oauthRowIds else oauthRowIds.push typeKey
        clearAccountCooldowns tracker? cooldowns matchesLoginKey
          (explicitKeys := explicitLoginKeys) (explicitPrefixes := explicitLoginPrefixes)
          (excludedIds := otherRowIds) (maxOutcomeId := 0)
          (clearDisabledByProvider := true) (fallbackFence? := some hub.legacyClearFence)
        let maxOutcomeId ← latestProxyOutcomeId store
        advanceClearedOutcomeWatermarks tracker? matchesLoginKey explicitLoginKeys maxOutcomeId
          (fallbackFence? := some hub.legacyClearFence)
      else
        if !oauthRowIds.isEmpty then
          clearAccountCooldowns tracker? cooldowns (fun k => oauthRowIds.contains k)
            (explicitKeys := oauthRowIds) (maxOutcomeId := 0)
            (clearDisabledByProvider := true) (fallbackFence? := some hub.legacyClearFence)
          let maxOutcomeId ← latestProxyOutcomeId store
          advanceClearedOutcomeWatermarks tracker? (fun k => oauthRowIds.contains k) oauthRowIds maxOutcomeId
            (fallbackFence? := some hub.legacyClearFence)
        clearAccountCooldowns tracker? cooldowns isSharedPoolKey
          (explicitKeys := #[typeKey]) (explicitPrefixes := explicitLoginPrefixes)
          (excludedIds := otherRowIds) (maxOutcomeId := 0)
          (clearDisabledByProvider := false)
          (fenceAuthAndOutcomes := true)
          (fallbackFence? := some hub.legacyClearFence)
        let poolMaxOutcomeId ← latestProxyOutcomeId store
        advanceClearedOutcomeWatermarks tracker? isSharedPoolKey #[typeKey] poolMaxOutcomeId
          (fallbackFence? := some hub.legacyClearFence)
      -- A verified new auth file on disk recovers the shared pool's auth-rejection status too
      -- (for both admin and member logins), while never touching other tenants' dedicated rows.
      let existingAuthKeys := (← loadProviderAuthHealthRows store).map Prod.fst
      for k in existingAuthKeys do
        if matchesLoginKey k then
          discard <| execParamQuery store.missionsDb "DELETE FROM provider_auth_health WHERE account_key=?1;" #[k]
      for k in oauthRowIds do
        discard <| execParamQuery store.missionsDb "DELETE FROM provider_auth_health WHERE account_key=?1;" #[k]
      discard <| execParamQuery store.missionsDb "DELETE FROM provider_auth_health WHERE account_key=?1;" #[typeKey]
      let freshProviders ← loadHydratedProviders store workingDir
      let freshAffected :=
        let byId := freshProviders.filter (fun hp => ids.contains hp.id || (!completedProvId.isEmpty && hp.id == completedProvId))
        if byId.isEmpty then affected else byId
      for hp in freshAffected do
        refreshProviderUsageAsync hub store workingDir hp
      -- Reconnecting refreshes the credential only; a turned-off account stays off.
      if !completedProvId.isEmpty && sess.authFileType == "codex" then
        let tsIso := formatEpochIso8601Utc now
        if sess.hardwareKey then
          discard <| OrbCore.Cyber.recordHardwareKeySignIn store completedProvId tsIso (sess.markDaybreak && sessIsAdmin)
        else
          discard <| OrbCore.Cyber.clearHardwareKeySignIn store completedProvId
      let turnedOff := newFile.disabled || (target?.map (fun hp => !hp.enabled)).getD false
      let doneMsg :=
        if turnedOff then "Reconnected. This account is turned off; turn it on in Inference to use it."
        else "Connected"
      result := { result with status := "completed", message? := some doneMsg }
      appendProviderAuditLog store sess.userId "" "login_complete" completedProvId
        (if sess.hardwareKey then #[s!"provider_type:{sess.providerSlug}", "hardware_key"] else #[s!"provider_type:{sess.providerSlug}"])
        (formatEpochIso8601Utc now)
  else if now >= started + 60 then
    result := { result with status := "failed", message? := some "Authentication completed but the new auth file was not visible within 60 seconds. Try reconnecting again." }
  hub.mu.atomically do
    modify fun st => { st with loginSessions := st.loginSessions.map (fun s => if s.sessionId == sess.sessionId then result else s) }
  return result

private def changedLoginRoute? (store : CoreStore) (sess : CliLoginSession) :
    IO (Option (Nat × String × ByteArray)) := do
  let some account := sess.targetProvId? | return none
  match ← AccountVpnRoutes.checkGeneration store.missionsDb account sess.routeGeneration with
  | .ok () => return none
  | .error "vpn_route_changed" => return some (jsonErr 409 "The account connection changed. Start sign-in again.")
  | .error _ => return some (jsonErr 503 "VPN route storage unavailable")

private def loginSessionResponse (sess : CliLoginSession) : Nat × String × ByteArray :=
  jsonResp 200 (.obj #[("status", .str sess.status), ("auth_url", .str sess.authUrl),
    ("message", sess.message?.map JVal.str |>.getD .null)])

/-- Record a login session's new state and return what is stored. A terminal state
    (`completed`/`failed`) is final: a later write (a duplicate callback racing a poll)
    never reopens it, so polling clients always see the same ending. -/
private def storeLoginSession (hub : ProviderRuntimeHub) (next : CliLoginSession) : IO CliLoginSession :=
  hub.mu.atomically do
    let st ← get
    match st.loginSessions.find? (fun (s : CliLoginSession) => s.sessionId == next.sessionId) with
    | some cur =>
      if cur.status == "completed" || cur.status == "failed" then return cur
      set { st with loginSessions := st.loginSessions.map (fun (s : CliLoginSession) =>
        if s.sessionId == next.sessionId then next else s) }
      return next
    | none => return next

/-- Reporting-only hint for a failed routing chain. Does not alter selection or recovery. -/
def sidecarLoginFailureMessage (store : CoreStore) (workingDir : String)
    (accounts : Array String) : IO (Option String) := do
  let hps ← loadHydratedProviders store workingDir
  let files ← fetchSidecarAuthFiles
  let affected := hps.filter fun hp =>
    (accounts.contains hp.id || accounts.any (fun k =>
      k == s!"cliproxyapi:{hp.providerType}" || k.startsWith s!"cliproxyapi:{hp.providerType}:")) &&
    (matchPreferredSidecarFileForProvider? hps files hp).any (·.needsReauth)
  if affected.isEmpty then return none
  let emails := affected.filterMap fun hp =>
    (matchPreferredSidecarFileForProvider? hps files hp).bind fun file =>
      if file.email.trimAscii.toString.isEmpty then none else some file.email.trimAscii.toString
  let identity := if emails.isEmpty then "the provider login" else String.intercalate ", " emails.toList
  return some s!"Sign in again for {identity}: the login expired or its refresh was rejected."

/-- Set one CLIProxyAPI login's `disabled` flag through `PATCH /v0/management/auth-files/status`.
    Errors name only the Core provider id; file names and emails never appear in replies. -/
private def setSidecarAuthFileDisabled (providerId : String) (file : SidecarAuthFileEntry)
    (disabled : Bool) : IO (Option (Nat × String × ByteArray)) := do
  let mgmtBase ← resolveCliProxyBaseUrl
  let some mgmtKey ← resolveCliProxyMgmtKey?
    | return some (jsonErr 502 s!"CLIProxyAPI login for provider {providerId} was not updated")
  let body : JVal := .obj #[("name", .str file.name), ("disabled", .bool disabled)]
  match ← sendJsonRequest "PATCH" s!"{mgmtBase}/v0/management/auth-files/status"
      (some mgmtKey) (some body) #[] 2000 65536 with
  | .ok (c, _, _) =>
    if 200 ≤ c && c < 300 then return none
    else return some (jsonErr 502 s!"CLIProxyAPI login for provider {providerId} was not updated")
  | .error _ =>
    return some (jsonErr 502 s!"CLIProxyAPI login for provider {providerId} was not updated")

/-- Keep an OAuth-only Core provider row and its matched CLIProxyAPI auth file in sync:
    disabling the row disables the login, re-enabling restores it. Rows that do not map to a
    single sidecar file are left untouched. -/
def syncSidecarAuthFileDisabledForProvider
    (store : CoreStore) (workingDir : String) (providerId : String) (disabled : Bool) :
    IO (Option (Nat × String × ByteArray)) := do
  let hps ← loadHydratedProviders store workingDir (includeDisabledForAll := !disabled)
  match hps.find? (fun hp => hp.id == providerId) with
  | none => return none
  | some hp =>
    if !(hp.hasOAuth && !hp.hasApiKey) then return none
    else
      let files ← fetchSidecarAuthFiles
      let matched? :=
        if disabled then matchPreferredSidecarFileForProvider? hps files hp
        else matchSidecarFileForProvider? hps files hp (includeDisabled := true)
      match matched? with
      | none =>
        if hp.id.startsWith "cliproxyapi:" then
          return some (jsonErr 502 s!"CLIProxyAPI login for provider {providerId} was not updated")
        else return none
      | some file =>
        if file.disabled == disabled then return none
        else setSidecarAuthFileDisabled providerId file disabled

/-- Delete the credential uniquely bound to this account, including disabled orphan logins.
    A display-only match (for example, the only login of its type) cannot authorize deletion. -/
def deleteSidecarAuthFileForProvider (store : CoreStore) (workingDir providerId : String) :
    IO (Option (Nat × String × ByteArray)) := do
  let accounts ← loadHydratedProviders store workingDir (includeDisabledForAll := true)
  let some hp := accounts.find? (fun p => p.id == providerId) | return none
  let file := accountRoutingFile accounts hp
  -- A shared or display-only credential belongs to the pool. Only remove the Core row.
  if file.isEmpty then return none
  let failure := some (jsonErr 502 "CLIProxyAPI could not remove the provider login")
  let some key ← resolveCliProxyMgmtKey? | return failure
  let base ← resolveCliProxyBaseUrl
  match ← sendJsonRequest "DELETE" s!"{base}/v0/management/auth-files?name={urlEncodeComponent file}"
      (some key) none #[] 5000 65536 with
  | .ok (404, _, _) =>
    if (← scanCliProxyAuthFiles).any (fun af => af.fileName == file) then return failure
    return none
  | .ok (code, _, _) => if 200 ≤ code && code < 300 then return none else return failure
  | .error _ => return failure

/-- OpenAI-compatible model-list URL; preserve explicit API prefixes. -/
def customModelsUrl (baseUrl : String) : String := Id.run do
  let mut base := baseUrl.trimAscii.toString
  while base.endsWith "/" do base := (base.dropEnd 1).toString
  if base.endsWith "/models" then return base
  return base ++ "/models"

/-- Standard OpenAI-compatible `/models` discovery URL for built-in providers. -/
def builtinModelsUrl? : String → Option String
  | "minimax"     => some "https://api.minimax.io/v1/models"
  | "zai"         => some "https://api.z.ai/api/coding/paas/v4/models"
  | "open-router" => some "https://openrouter.ai/api/v1/models"
  | "infistar"    => some "https://infistar.ai/v1/models"
  | "cerebras"    => some "https://api.cerebras.ai/v1/models"
  | "groq"        => some "https://api.groq.com/openai/v1/models"
  | "mistral"     => some "https://api.mistral.ai/v1/models"
  | "muse"        => some "https://api.meta.ai/v1/models"
  | "xai"         => some "https://api.x.ai/v1/models"
  | "kimi"        => some "https://api.kimi.com/coding/v1/models"
  | _             => none

/-- Only persist positive, bounded token counts from model discovery. OpenRouter-compatible
    catalogs publish per-endpoint bounds under top_provider; prefer those over model-wide bounds. -/
def discoveryModelMetadata (row : JVal) (id : String) : JVal := Id.run do
  let positive := fun (n : Option Nat) => n.filter (fun v => 0 < v && v ≤ 1000000000)
  let top := row.fieldOrNull "top_provider"
  let ctx := (positive (top.fieldNat? "context_length")).orElse fun _ =>
    (positive (row.fieldNat? "context_length")).orElse fun _ => positive (row.fieldNat? "context_limit")
  let out := (positive (top.fieldNat? "max_completion_tokens")).orElse fun _ =>
    (positive (row.fieldNat? "max_completion_tokens")).orElse fun _ =>
    (positive (row.fieldNat? "max_output_tokens")).orElse fun _ => positive (row.fieldNat? "output_limit")
  let mut model := JVal.obj #[("id", .str id), ("name", .str id)]
  if let some n := ctx then model := model.setField "context_limit" (.nat n)
  if let some n := out then model := model.setField "output_limit" (.nat n)
  return model

/-- The catalog membership of a builtin provider is shared. Its token limits belong to the
    account and endpoint that returned them. The digest keeps endpoint parameters private. -/
private def modelPolicyEndpointKey (providerType modelsUrl : String) : String :=
  bytesToHexLower (sha256Bytes (renderCompact (.arr #[.str providerType, .str modelsUrl])).toUTF8)

private def accountModelsUrl? (providerType baseUrl : String) : Option String :=
  if !baseUrl.isEmpty then some (customModelsUrl baseUrl) else builtinModelsUrl? providerType

def recordAccountModelLimits (accounts : JVal) (providerType accountId modelsUrl : String)
    (models : Array JVal) : JVal :=
  let budgets := models.filterMap fun row => do
    let id ← row.fieldStr? "id"
    guard ((row.fieldNat? "context_limit").isSome || (row.fieldNat? "output_limit").isSome)
    return (id, (row.removeField "id").removeField "name")
  accounts.setField accountId (.obj #[("endpoint", .str (modelPolicyEndpointKey providerType modelsUrl)),
    ("models", .obj budgets)])

private def endpointModelDefaults (providerType baseUrl modelId : String) : OrbBin.HarnessProxy.ModelLimits :=
  let url :=
    if baseUrl.trimAscii.isEmpty then (builtinModelsUrl? providerType).getD (customModelsUrl baseUrl)
    else customModelsUrl baseUrl
  match url, modelId with
  | "https://infistar.ai/v1/models", "gemini-4-neon"
  | "https://api.surplusintelligence.ai/v1/models", "gemini-4-neon" => ⟨1048576, 65536⟩
  | "https://api.surplusintelligence.ai/v1/models", "gemini-4-carbon" => ⟨1048576, 524288⟩
  | _, _ =>
    let direct := baseUrl.isEmpty ||
      (providerType == "anthropic" && url == "https://api.anthropic.com/v1/models") ||
      (providerType == "openai" && url == "https://api.openai.com/v1/models")
    OrbBin.HarnessProxy.defaultModelLimits (if direct then s!"{providerType}/{modelId}" else "")

/-- Resolve independently configured bounds for the same provider account and exact model.
    A saved per-target setting takes precedence over that account's model setting. -/
def accountModelLimits (discovery : JVal) (providerType accountId baseUrl modelId : String)
    (configured? : Option CustomModelConfig) (entry : JVal) : OrbBin.HarnessProxy.ModelLimits :=
  let inlineUrl := (entry.fieldStr? "base_url").orElse (fun _ => entry.fieldStr? "baseUrl")
    |>.filter (!·.isEmpty)
  let effectiveUrl := inlineUrl.getD baseUrl
  let modelsUrl? := accountModelsUrl? providerType effectiveUrl
  let inlineKey := (entry.fieldStr? "api_key").orElse (fun _ => entry.fieldStr? "apiKey")
  let sameAccount := modelsUrl? == accountModelsUrl? providerType baseUrl &&
    !(inlineKey.any (fun key => !key.isEmpty))
  let defaults := endpointModelDefaults providerType effectiveUrl modelId
  let observed? := do
    guard sameAccount
    let modelsUrl ← modelsUrl?
    let account ← (discovery.fieldOrNull "account_limits").field? accountId
    guard (account.fieldStr? "endpoint" == some (modelPolicyEndpointKey providerType modelsUrl))
    (account.fieldOrNull "models").field? modelId
  let configured? := if sameAccount then configured? else none
  let bound := fun (field : String) (operator? : Option UInt32) (fallback : Nat) =>
    let valid := fun (n : Option Nat) => n.filter (fun v => 0 < v && v ≤ 1000000000)
    ((valid (entry.fieldNat? field)).orElse (fun _ => valid (operator?.map UInt32.toNat))
      |>.orElse (fun _ => valid (observed?.bind (·.fieldNat? field)))).getD fallback
  let ctx := bound "context_limit" (configured?.bind (·.contextLimit?)) defaults.context
  let out := bound "output_limit" (configured?.bind (·.outputLimit?)) defaults.output
  ⟨ctx, min ctx out⟩

/-- Refresh server-owned custom and built-in provider model discovery. Persist allowlisted
    model metadata, retaining the last successful observation when an upstream is unavailable. -/
def refreshCustomModelDiscovery (store : CoreStore) (workingDir : String) (hub : ProviderRuntimeHub) : IO Unit := do
  let old ← readDataJsonFile workingDir store.rootDir "model-discovery.json"
  let mut connections := (old.fieldArr? "connections").getD #[]
  let mut touched := false
  let oldLimits := (old.field? "account_limits").getD (.obj #[])
  let mut accountLimits := oldLimits
  let stamp := formatEpochIso8601Utc (← nowEpoch)
  for hp in (← loadHydratedProviders store workingDir) do
    let pType := hp.providerType.trimAscii.toString.toLower
    let kimiOAuth := pType == "kimi" && hp.hasOAuth && !hp.oauthToken.isEmpty
    if hp.enabled && (hp.hasApiKey || kimiOAuth) then
      let target? : Option (String × String) :=
        if pType == "custom" then
          if !hp.baseUrl.isEmpty then some (s!"custom:{hp.id}", customModelsUrl hp.baseUrl) else none
        else
          (builtinModelsUrl? pType).map fun defaultUrl =>
            (pType, if !hp.baseUrl.isEmpty then customModelsUrl hp.baseUrl else defaultUrl)
      if let some (pid, modelsUrl) := target? then
        touched := true
        let token := if kimiOAuth then hp.oauthToken else hp.apiKey
        let extraHeaders : Array (String × String) :=
          if pType == "kimi" then #[("User-Agent", "KimiCLI/1.5")] else #[]
        let legacyCustomPid := s!"custom:{hp.id}"
        let previous := (connections.find? (fun c =>
          let cid := c.fieldStr? "provider_id"
          cid == some pid || (pType != "custom" && cid == some legacyCustomPid))).getD (.obj #[])
        let mut observation := previous.setField "provider_id" (.str pid)
          |>.setField "access_profile" (.str (if kimiOAuth then "coding" else "api"))
          |>.setField "checked_at" (.str stamp)
          |>.setField "status" (.str "failed")
          |>.setField "source" (.str "stale_discovery")
        let resolve := match hub.resolveTransport? with
          | some transport => transport hp.providerType hp.id
          | none => AccountVpnRoutes.resolve store.missionsDb hp.id fun _ => pure (.error "vpn_coordinator_unavailable")
        match ← sendJsonRequest "GET" modelsUrl (some token) none extraHeaders 5000 1048576 (some resolve) with
        | .ok (code, _, some doc) =>
          if 200 ≤ code && code < 300 then
            if let some rows := doc.fieldArr? "data" then
              let mut models : Array JVal := #[]
              for row in rows do
                let id := ((row.fieldStr? "id").getD "").trimAscii.toString
                if !id.isEmpty && customProviderModelAllowed hp.name hp.baseUrl id &&
                    customProviderModelAllowed hp.id hp.baseUrl id &&
                    !models.any (fun m => m.fieldStr? "id" == some id) then
                  models := models.push (discoveryModelMetadata row id)
              accountLimits := recordAccountModelLimits accountLimits pType hp.id modelsUrl models
              let membership := models.map fun model => (model.removeField "context_limit").removeField "output_limit"
              observation := observation.setField "status" (.str "discovered")
                |>.setField "source" (.str "discovery")
                |>.setField "last_success" (.obj #[("observed_at", .str stamp),
                  ("completeness", .str "complete"), ("models", .arr membership)])
        | _ => pure ()
        connections := (connections.filter (fun c =>
          let cid := c.fieldStr? "provider_id"
          cid != some pid && !(pType != "custom" && cid == some legacyCustomPid))).push observation
  if touched then
    writeDataJsonFile workingDir store.rootDir "model-discovery.json"
      (.obj #[("schema_version", JVal.nat 1), ("connections", .arr connections), ("account_limits", accountLimits)])
    if accountLimits != oldLimits then hub.onModelLimitsChanged

/-- Trigger a non-blocking background refresh of `model-discovery.json` at most once per
    `maxAgeSecs` (default 6h), coalesced via `hub.mu` so concurrent callers never stampede. -/
def maybeRefreshDiscoveryAsync (store : CoreStore) (workingDir : String) (hub : ProviderRuntimeHub)
    (maxAgeSecs : UInt64 := 21600) : IO Unit := do
  let nowSec ← nowEpoch
  let shouldRun ← hub.mu.atomically do
    let st ← get
    if st.discoveryRefreshing || (st.catalogRefreshedSec > 0 && nowSec < st.catalogRefreshedSec + maxAgeSecs) then
      return false
    set { st with discoveryRefreshing := true }
    return true
  if shouldRun then
    discard <| IO.asTask (prio := .dedicated) do
      try
        refreshCustomModelDiscovery store workingDir hub
        let doneSec ← nowEpoch
        hub.mu.atomically do
          let st ← get
          set { st with discoveryRefreshing := false, catalogRefreshedSec := doneSec }
      catch _ =>
        hub.mu.atomically do
          let st ← get
          set { st with discoveryRefreshing := false }

/-- Discovered (and fallback) models for enabled providers with credentials, formatted as
    OpenCode / Pi `backend-models` options (`<provider>/<model_id>`). Excludes `antigravity`
    which has its own dedicated harness catalog. -/
def discoveredOpenCodeOptions (store : CoreStore) (workingDir userId : String) (admin : Bool) : IO (Array JVal) := do
  let prefs ← getUserProviderPrefs store userId
  let hps ← loadHydratedProviders store workingDir
  let discovery ← readDataJsonFile workingDir store.rootDir "model-discovery.json"
  let connections := (discovery.fieldArr? "connections").getD #[]
  let mut options : Array JVal := #[]
  for hp in hps do
    let pType := hp.providerType.trimAscii.toString.toLower
    if hp.enabled && (hp.hasApiKey || hp.hasOAuth) && pType != "antigravity" &&
        isUserProviderEnabled prefs hp.id then
      let routePrefix := if pType == "custom" then customProviderName hp.name else pType
      let pid := if pType == "custom" then s!"custom:{hp.id}" else pType
      let aliases := #[pid, hp.id, s!"custom:{hp.id}", pType, customProviderName hp.name]
      let groupName :=
        if pType == "custom" then
          if admin then hp.name else memberProviderDisplayName hps hp
        else
          (lookupProviderMeta pType).name
      if !routePrefix.isEmpty then
        let mut rawModels : Array JVal := #[]
        for c in connections do
          if aliases.contains ((c.fieldStr? "provider_id").getD "") then
            let success := c.fieldOrNull "last_success"
            rawModels := rawModels ++ (success.fieldArr? "models").getD #[]
            if success.isNull || success.fieldStr? "completeness" == some "partial" then
              rawModels := rawModels ++ (c.fieldArr? "fallback_models").getD #[]
        for m in rawModels do
          let mid := ((m.fieldStr? "id").getD "").trimAscii.toString
          if !mid.isEmpty &&
              customProviderModelAllowed hp.name hp.baseUrl mid &&
              customProviderModelAllowed routePrefix hp.baseUrl mid then
            let value := s!"{routePrefix}/{mid}"
            unless options.any (fun opt => opt.fieldStr? "value" == some value) do
              let label := ((m.fieldStr? "name").map (·.trimAscii.toString) |>.filter (!·.isEmpty)).getD mid
              let desc := ((m.fieldStr? "description").map (·.trimAscii.toString) |>.filter (!·.isEmpty)).getD ""
              let fields := #[("value", .str value), ("label", .str s!"{groupName} — {label}")]
              let fields := if desc.isEmpty then fields else fields.push ("description", .str desc)
              options := options.push (.obj fields)
  return options

private def filterDiscoveryConnectionModels (hps : Array HydratedProvider) (c : JVal) : JVal :=
  let pid := (c.fieldStr? "provider_id").getD ""
  let matched? := hps.find? (fun hp =>
    hp.id == pid || s!"custom:{hp.id}" == pid || hp.providerType.toLower == pid.toLower ||
    customProviderName hp.name == customProviderName pid)
  let pName := (matched?.map (·.name)).getD pid
  let bUrl := (matched?.map (·.baseUrl)).getD ""
  let pId := (matched?.map (·.id)).getD pid
  let keepModel (m : JVal) : Bool :=
    let mid := (m.fieldStr? "id").getD ""
    customProviderModelAllowed pName bUrl mid && customProviderModelAllowed pId bUrl mid
  let c1 := match c.field? "last_success" with
    | some ls@(.obj _) =>
      match ls.fieldArr? "models" with
      | some ms => c.setField "last_success" (ls.setField "models" (.arr (ms.filter keepModel)))
      | none => c
    | _ => c
  match c1.fieldArr? "fallback_models" with
  | some fms => c1.setField "fallback_models" (.arr (fms.filter keepModel))
  | none => c1

private structure ProviderHealthEvidence where
  coreRem : UInt64 := 0
  coreReason? : Option String := none
  sidecarDisabled : Bool := false
  sidecarNeedsReauth : Bool := false
  sidecarLoginReason : UInt8 := 0
  sidecarRem : UInt64 := 0
  sidecarRetryAt? : Option String := none
  sidecarReason? : Option String := none
  authRejectedByRequest : Bool := false
  authFailureCode? : Option String := none
  usageRejected : Bool := false
  usageErrorActive : Bool := false
  usageRateLimitedActive : Bool := false
  usageVerifiedProbe : Bool := false
  disabledByProvider : Bool := false
  disabledMessage : String := ""
  parkedQuota : Bool := false
  poisonedSub : Bool := false
  trackerFails : Nat := 0
  cdRem : UInt64 := 0
  parkedUntilJv : JVal := .null
  parkedReasonJv : JVal := .null
  parkedSourceJv : JVal := .null
  lastFailureReasonJv : JVal := .null
  loginUnavailable : Bool := false
  failCnt : Nat := 0
  isDegraded : Bool := false
  accountState : String := "unknown"
  observedRequests : Nat := 0
  observedOkRequests : Nat := 0
  observedRateLimits : Nat := 0
  observedErrors : Nat := 0
  latestOutcomeId : Nat := 0
  clearedOutcomeId : Nat := 0
  latestOutcomeStatus : String := ""
  latestOutcomeHttp : Nat := 0
  latestOutcomeOk : Bool := false
  latestOutcomeFailedActive : Bool := false
  deriving Inhabited

/-- Classify a cached usage probe into `(isReauth, isError, isRateLimited, isVerifiedProbe)`.
    No-op adapters that return bare `{"status":"connected"}` without windows, HTTP status,
    or vendor quota/usage metrics are NOT treated as verified upstream probes. HTTP 429 probes
    with observed rate-limit headers are classified as `isRateLimited` (degraded with
    `rate_limited_or_quota`), never healthy and never mislabeled `usage_probe_error`. -/
private def usageEntrySignals (u? : Option CachedUsageEntry) : Bool × Bool × Bool × Bool :=
  match u? with
  | none => (false, false, false, false)
  | some u =>
    let st := ((u.payload.fieldStr? "status").getD "").trimAscii.toString.toLower
    let errMsg := ((u.payload.fieldStr? "error").getD "").trimAscii.toString
    let statusCode := (u.payload.fieldNat? "status_code").getD 0
    let hasWindows := !(((u.payload.fieldOrNull "optimize").fieldArr? "windows").getD #[]).isEmpty
    let hasUsageMetrics :=
      (u.payload.field? "usage_percent").isSome ||
      (u.payload.field? "unified_5h_utilization").isSome ||
      (u.payload.field? "unified_7d_utilization").isSome ||
      (u.payload.field? "codex_primary_used_percent").isSome ||
      (u.payload.field? "remaining_fraction").isSome ||
      (u.payload.field? "total_balance").isSome ||
      (u.payload.field? "balance_usd").isSome ||
      (u.payload.field? "credits_remaining").isSome ||
      (u.payload.field? "quota_remaining").isSome ||
      (u.payload.field? "requests_remaining").isSome ||
      (u.payload.field? "tokens_remaining").isSome ||
      (u.payload.field? "requests_remaining_day").isSome ||
      (u.payload.field? "tokens_remaining_minute").isSome
    let isReauth := usagePayloadIsReauth u.payload
    let isRateLimited := !isReauth && statusCode == 429
    let isHttpErr := statusCode >= 400 && !isRateLimited
    let isError := !isReauth && !isRateLimited && (st == "error" || st == "needs_verification" || !errMsg.isEmpty || isHttpErr)
    let hasOkStatusCode := 200 ≤ statusCode && statusCode < 300
    let verifiedProbe := st == "connected" && !isError && !isReauth && !isRateLimited && (hasWindows || hasOkStatusCode || hasUsageMetrics)
    (isReauth, isError, isRateLimited, verifiedProbe)

private def evaluateProviderHealthEvidence
    (hps : Array HydratedProvider)
    (hp : HydratedProvider)
    (nowSec : UInt64)
    (cooldowns : Array AccountCooldown)
    (healthTracker? : Option ProviderHealthTracker)
    (sidecarFiles : Array SidecarAuthFileEntry)
    (authHealthRows : Array (String × String))
    (outcomeSummaries : Array AccountOutcomeSummary)
    (usageEntry? : Option CachedUsageEntry := none)
    (fallbackFence? : Option (Std.Mutex LegacyClearFenceState) := none) : IO ProviderHealthEvidence := do
  let coreCooldowns := cooldowns.filter (fun c => matchesProviderHealthKey hps hp c.accountId)
  let coreRem : UInt64 :=
    coreCooldowns.foldl (fun acc c => max acc (c.remainingSecs nowSec)) 0
  let coreReason? : Option String :=
    (coreCooldowns.foldl (fun (best : UInt64 × Option String) c =>
      let r := c.remainingSecs nowSec
      if r > best.1 then (r, some (cooldownReasonSlug c.reason)) else best) (0, none)).2
  let matchedSidecar? := matchPreferredSidecarFileForProvider? hps sidecarFiles hp
  let sidecarDisabled := (matchedSidecar?.map (·.disabled)).getD false
  let sidecarNeedsReauth := matchedSidecar?.any (·.needsReauth)
  let sidecarLoginReason := (matchedSidecar?.map (·.loginReason)).getD 0
  let sidecarRem : UInt64 := if sidecarDisabled then 0 else (matchedSidecar?.map (·.remainingSecs)).getD 0
  let sidecarRetryAt? := matchedSidecar?.bind (·.retryAt?)
  let sidecarReason? := matchedSidecar?.bind (·.reason?)
  let trackerRecs ← match healthTracker? with
    | some t => snapshotMatchingHealthRecords t (matchesProviderHealthKey hps hp)
    | none => pure #[]
  let disabledRec? := trackerRecs.find? (fun r => r.disabledByProvider)
  let disabledByProvider := disabledRec?.isSome
  let disabledMessage : String :=
    match disabledRec? with
    | some r => if r.disabledMessage.trimAscii.toString.isEmpty then "Provider disabled this account" else r.disabledMessage
    | none => ""
  let parkedQuota := trackerRecs.any (·.parkedQuota)
  let poisonedSub := trackerRecs.any (·.poisonedSub)
  let legacyClearedOutcomeId : Nat ← match healthTracker?, fallbackFence? with
    | none, some fence => lookupLegacyClearedOutcomeId fence (matchesProviderHealthKey hps hp)
    | _, _ => pure 0
  let clearedOutcomeId : Nat :=
    max legacyClearedOutcomeId (trackerRecs.foldl (fun acc r => max acc r.clearedOutcomeId) 0)
  let matchedOutcomes := outcomeSummaries.filter (fun o => matchesProviderHealthKey hps hp o.accountId)
  let observedRequests := matchedOutcomes.foldl (fun acc o => acc + o.totalCount) 0
  let observedOkRequests := matchedOutcomes.foldl (fun acc o => acc + o.okCount) 0
  let observedRateLimits := matchedOutcomes.foldl (fun acc o => acc + o.rateLimitCount) 0
  let observedErrors := matchedOutcomes.foldl (fun acc o => acc + o.errorCount) 0
  let latestOutcome? := matchedOutcomes.foldl (fun (best? : Option AccountOutcomeSummary) o =>
    match best? with
    | none => some o
    | some b => if o.latestId >= b.latestId then some o else some b) none
  let latestOutcomeId := (latestOutcome?.map (·.latestId)).getD 0
  let latestOutcomeStatus := (latestOutcome?.map (·.latestStatus)).getD ""
  let latestOutcomeHttp := (latestOutcome?.map (·.latestHttpStatus)).getD 0
  let latestOutcomeOk := observedOkRequests > 0 && latestOutcomeStatus == "ok"
  let latestOutcomeFailedActive :=
    observedRequests > 0 && latestOutcomeStatus != "ok" && latestOutcomeId > clearedOutcomeId
  let (usageRejectedCache, usageError, usageRateLimited, usageVerifiedProbe) := usageEntrySignals usageEntry?
  let usageRejected := usageRejectedCache || hasPersistedRejectedRefresh hp
  let usageErrorActive := usageError && !latestOutcomeOk
  let usageRateLimitedActive := usageRateLimited && !latestOutcomeOk
  let authMatch? := authHealthRows.find? (fun (k, _) => matchesProviderHealthKey hps hp k)
  let authRejectedByRequest := authMatch?.isSome
  let authFailureCode? := authMatch?.map (fun (_, code) => if code.trimAscii.toString.isEmpty then "auth_failure" else code.trimAscii.toString)
  let loginUnavailable := sidecarNeedsReauth || authRejectedByRequest || usageRejected
  let cdRem : UInt64 :=
    if disabledByProvider || sidecarDisabled then 0
    else if sidecarNeedsReauth then sidecarRem
    else max coreRem sidecarRem
  let (parkedUntilJv, parkedReasonJv, parkedSourceJv) : JVal × JVal × JVal :=
    if disabledByProvider then
      (.null, .str "disabled_by_provider", .str "provider")
    else if sidecarDisabled then
      (.null, .str "disabled", .str "sidecar")
    else if sidecarRem > 0 && (sidecarNeedsReauth || sidecarRem >= coreRem) then
      let uJv := match sidecarRetryAt? with
        | some iso => .str iso
        | none => .str (formatEpochIso8601Utc (nowSec + sidecarRem))
      let rJv := match sidecarReason? with
        | some r => .str r
        | none => .str "credential_quota"
      (uJv, rJv, .str "sidecar")
    else if coreRem > 0 && !sidecarNeedsReauth then
      (.str (formatEpochIso8601Utc (nowSec + coreRem)),
       .str (coreReason?.getD "rate_limit"),
       .str "core")
    else
      (.null, .null, .null)
  let lastFailureReasonJv : JVal :=
    if parkedReasonJv != .null then parkedReasonJv
    else match authFailureCode? with
      | some code => .str code
      | none =>
        if usageRejected then .str "needs_reauth"
        else if latestOutcomeFailedActive && !latestOutcomeStatus.isEmpty then .str latestOutcomeStatus
        else if usageRateLimitedActive then .str "rate_limited_or_quota"
        else if usageErrorActive then .str "usage_probe_error"
        else .null
  let trackerFails : Nat :=
    trackerRecs.foldl (fun acc r => max acc (max r.transientStreak.toNat r.consecutiveTrips.toNat)) 0
  let parkedOrPoisoned : Bool :=
    loginUnavailable || disabledByProvider || sidecarDisabled || cdRem > 0 || parkedQuota || poisonedSub
  let failCnt : Nat :=
    max trackerFails (if parkedOrPoisoned || latestOutcomeFailedActive || usageErrorActive || usageRateLimitedActive then 1 else 0)
  let isDegraded : Bool :=
    parkedOrPoisoned || latestOutcomeFailedActive || usageErrorActive || usageRateLimitedActive || failCnt > 0
  let isQuotaParked : Bool :=
    parkedQuota ||
    (match parkedReasonJv with | .str s => isQuotaReasonSlug s | _ => false)
  let accountState : String :=
    if disabledByProvider then "disabled_by_provider"
    else if sidecarDisabled then "disabled"
    else if authRejectedByRequest || usageRejected || coreReason? == some "auth_failure" then "auth_failed"
    else if isQuotaParked then "quota_exhausted"
    else if isDegraded then "degraded"
    else if latestOutcomeOk || usageVerifiedProbe then "healthy"
    else "unknown"
  return {
    coreRem, coreReason?, sidecarDisabled, sidecarNeedsReauth, sidecarLoginReason,
    sidecarRem, sidecarRetryAt?, sidecarReason?, authRejectedByRequest, authFailureCode?,
    usageRejected, usageErrorActive, usageRateLimitedActive, usageVerifiedProbe,
    disabledByProvider, disabledMessage, parkedQuota, poisonedSub, trackerFails,
    cdRem, parkedUntilJv, parkedReasonJv, parkedSourceJv, lastFailureReasonJv,
    loginUnavailable, failCnt, isDegraded, accountState, observedRequests, observedOkRequests,
    observedRateLimits, observedErrors,
    latestOutcomeId, clearedOutcomeId, latestOutcomeStatus, latestOutcomeHttp,
    latestOutcomeOk, latestOutcomeFailedActive
  }

/-- Map observed runtime/request evidence onto the `/api/ai/providers` `status` override.
    Returns `none` when no negative evidence overrides `connected` (or when `rejected` handles `needs_reauth`).
    When `redactDetails` is true (non-owning member view), raw upstream `disabledMessage` text is redacted. -/
private def providerStatusOverrideOf (ev : ProviderHealthEvidence) (rejected : Bool)
    (redactDetails : Bool := false) : Option (String × String) :=
  if ev.disabledByProvider then
    some ("disabled_by_provider", if redactDetails then "Provider disabled this account" else ev.disabledMessage)
  else if ev.sidecarDisabled then
    none
  else if rejected then
    none
  else if ev.coreReason? == some "auth_failure" then
    some ("auth_failed", "Provider rejected recent requests (auth failure)")
  else if ev.cdRem > 0 || ev.parkedQuota then
    let isQuota := ev.accountState == "quota_exhausted"
    if isQuota then
      let msg :=
        if ev.cdRem > 0 then s!"Provider quota exhausted (cooling down for {formatCooldownDuration ev.cdRem})"
        else "Provider quota exhausted"
      some ("quota_exhausted", msg)
    else
      let reasonStr :=
        (match ev.parkedReasonJv with | .str s => some s | _ => none)
        |>.orElse (fun _ => ev.coreReason?)
        |>.orElse (fun _ => ev.sidecarReason?)
        |>.getD "cooldown"
      some ("error", s!"Provider cooling down after recent request failures ({reasonStr}, {formatCooldownDuration ev.cdRem} remaining)")
  else if ev.trackerFails > 0 then
    some ("error", s!"Recent proxy requests failed ({ev.trackerFails} consecutive)")
  else
    none

/-! ## Unified Dispatcher for AI Providers, Proxy Analytics, Model-Routing Health/Test & Catalog -/

set_option maxHeartbeats 1200000 in
/-- Drop Orb's own Antigravity CLI `429` parks (`cli_quota_429`, `cli_quota_429:<pool>`, written by
    `RemoteDispatch.recordAntigravityQuotaExhaustion`) from the account's cached usage and its login
    file. An operator's Clear must reach them: on 9 Dec 2026 a laptop turn that signed in from the
    desktop keyring recorded the owner's 429 on the account Core had chosen, parking it for 83 h
    while Google reported its quota unused, and Clear left that park in place. -/
def clearAntigravityQuotaParks (hub : ProviderRuntimeHub) (accountId oauthFile : String) : IO Unit := do
  let isPark := fun (label : String) => label == "cli_quota_429" || label.startsWith "cli_quota_429:"
  hub.mu.atomically do
    let st ← get
    let entries := st.usageEntries.map fun e =>
      if e.providerId != accountId then e else
        let wins := (e.payload.fieldArr? "antigravity_windows").getD #[]
        let kept := wins.filter fun w => !isPark ((w.fieldStr? "label").getD "")
        let payload := e.payload.setField "antigravity_windows" (.arr kept)
        { e with payload := payload }
    set { st with usageEntries := entries }
  if oauthFile.isEmpty then return
  for dir in ← candidateCliProxyAuthDirs do
    let fp := System.FilePath.mk s!"{dir}/{oauthFile}"
    if ← fp.pathExists then
      if let some raw ← (try some <$> IO.FS.readFile fp catch _ => pure none) then
        if let .ok jv := OrbBin.Json.parse raw then
          let next? : Option JVal := match jv.field? "sandboxed_gemini_windows" with
            | some (.arr ws) => some (.arr (ws.filter fun w => !isPark ((w.fieldStr? "label").getD "")))
            | some (.obj kvs) => some (.obj (kvs.filter fun (k, _) => !isPark k))
            | _ => none
          if let some next := next? then
            -- In place, as `recordAntigravityQuotaExhaustion` writes it: the sidecar owns the file's mode.
            try IO.FS.writeFile fp (renderCompact (jv.setField "sandboxed_gemini_windows" next)) catch _ => pure ()
      break

/-! Mistral Vibe subscriptions use the vendor's PKCE flow, independent of CLIProxyAPI.
    One in-flight poll owns exchange. DELETE can retire it during either network round trip. -/
private abbrev VibeReply := Nat × String × ByteArray

private def vibeStart (hub : ProviderRuntimeHub) (store : CoreStore) (owner : String)
    (request : JVal) : IO VibeReply := do
  unless request.fieldStr? "provider" == some "mistral" do return jsonErr 400 "Expected Mistral"
  let target := (request.fieldStr? "provider_id").getD ""
  if !target.isEmpty then
    let some row ← getAIProvider? store target | return jsonErr 404 "Account not found"
    unless row.mistralSubscription && row.baseUrl.isEmpty do
      return jsonErr 409 "Select a Mistral Vibe subscription to reconnect"
  let .ok random ← OrbNetLeaf.Crypto.randBytes 64 | return jsonErr 503 "Cannot start sign-in"
  let verifier := OrbBin.PosixExt.base64Encode random true false
  let challenge := OrbBin.PosixExt.base64Encode (sha256Bytes verifier.toUTF8) true false
  let body := JVal.obj #[("code_challenge", .str challenge), ("code_challenge_method", .str "S256")]
  let .ok (code, _, some j) ← hub.usageHttp "POST" (vibeApi ++ "/sign-in") none (some body) #[] 20000 65536
    | return jsonErr 502 "Could not reach Mistral sign-in"
  let process := (j.fieldStr? "process_id").getD ""
  let authUrl := (j.fieldStr? "sign_in_url").getD ""
  let pollUrl := (j.fieldStr? "poll_url").getD ""
  let valid (url : String) := url.all (fun c => c.val > 32 && c.val < 127 && c != '#' && c != '\\')
  let now ← nowEpoch
  let expires := min (now + 900) (((j.fieldStr? "expires_at").bind parseIso8601EpochU64?).getD 0)
  unless code ≥ 200 && code < 300 && expires > now && !process.isEmpty &&
      process.all (fun c => c.isAlphanum || c == '-' || c == '_') &&
      valid authUrl && authUrl.startsWith "https://console.mistral.ai/" &&
      valid pollUrl && pollUrl.startsWith (vibeApi ++ "/sign-in/") do
    return jsonErr 502 "Invalid Mistral sign-in response"
  let id := "mistral-" ++ (← newUuidV4)
  hub.vibeLogins.atomically do
    let st ← get
    let active := st.filter fun l => l.expires > now
    if active.size ≥ 64 then return jsonErr 429 "Too many pending Mistral sign-ins"
    let login : VibeLogin := { id, owner, target, process, pollUrl, verifier, expires }
    -- A later reconnect supersedes an unfinished attempt for that row.
    set ((active.filter fun l => target.isEmpty || l.target != target).push login)
    return jsonResp 200 (.obj #[("session_id", .str id), ("auth_url", .str authUrl),
      ("flow", .str "device"), ("instructions", .str "Sign in to Mistral and approve Vibe access.")])

private def vibeCheck (http : UsageHttp) (login : VibeLogin) : IO (String × String) := do
  let .ok (code, _, payload) ← http "GET" login.pollUrl none none #[] 10000 65536
    | return ("pending", "")
  if code == 429 || code ≥ 500 then return ("pending", "")
  let some j := payload | return ("failed", "")
  if code != 200 then return ("failed", "")
  if j.fieldStr? "status" == some "pending" then return ("pending", "")
  let ticket := (j.fieldStr? "exchange_token").getD ""
  unless j.fieldStr? "status" == some "completed" && !ticket.isEmpty do return ("failed", "")
  let body := JVal.obj #[("exchange_token", .str ticket), ("code_verifier", .str login.verifier)]
  let url := vibeApi ++ "/sign-in/" ++ login.process ++ "/exchange"
  let .ok (status, _, some reply) ← http "POST" url none (some body) #[] 20000 65536
    | return ("failed", "")
  let key : String := (reply.fieldStr? "api_key").getD ""
  if status < 200 || status ≥ 300 || key.isEmpty || !key.all (fun (c : Char) => decide (c.val > 32 ∧ c.val < 127)) then
    return ("failed", "")
  return ("completed", key)

/-- Only the credential changes on reconnect. A renamed, disabled or reordered account keeps
    those settings. A deleted or manually converted account cannot be recreated. -/
private def saveVibeKey (store : CoreStore) (workingDir : String) (login : VibeLogin)
    (plain id now : String) : IO Bool := do
  let .ok k ← loadOrCreatePrivateKeyBytes workingDir store.rootDir | return false
  let .ok key ← encryptEnvValue k plain | return false
  let result ← if login.target.isEmpty then
      execParamQuery store.missionsDb
        ("INSERT INTO ai_providers(id,provider_type,name,api_key,mistral_subscription,updated_at,created_by_user_id,sort_order) " ++
         "VALUES(?1,'mistral','Mistral Vibe',?2,1,?3,?4,COALESCE((SELECT MAX(sort_order)+1 FROM ai_providers WHERE provider_type='mistral'),0)) RETURNING id;")
        #[id, key, now, login.owner]
    else
      execParamQuery store.missionsDb
        ("UPDATE ai_providers SET api_key=?2,updated_at=?3,mistral_usage_session='' " ++
         "WHERE id=?1 AND provider_type='mistral' AND mistral_subscription=1 AND base_url='' RETURNING id;")
        #[id, key, now]
  return result.toOption.any (fun rows => rows.size == 2)

private def vibePollReply (state : String) : VibeReply :=
  let msg := if state == "failed" then "Mistral sign-in failed or expired. Please start again." else ""
  jsonResp 200 (.obj #[("status", .str state), ("message", .str msg)])

private def vibePoll (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir owner id : String)
    (cancel : Bool) : IO VibeReply := do
  let now ← nowEpoch
  let claim : Option VibeLogin ← hub.vibeLogins.atomically do
    let st ← get
    let found := st.find? (fun l => l.owner == owner && l.id == id && l.expires > now)
    let active := st.filter fun l => l.expires > now && !(cancel && l.owner == owner && l.id == id)
    set <| active.map fun l =>
      if l.id == id && l.owner == owner && l.status == "pending" then { l with busy := true } else l
    return found
  if cancel then return jsonResp 200 (.obj #[("status", .str "ok")])
  let some login := claim | return vibePollReply "failed"
  if login.busy || login.status != "pending" then return vibePollReply login.status
  let (state, key) ← try vibeCheck hub.usageHttp login catch _ => pure ("failed", "")
  let account ← if login.target.isEmpty then newUuidV4 else pure login.target
  let outcome ← hub.vibeLogins.atomically do
    let st ← get
    let ts ← nowEpoch
    unless st.any (fun l => l.id == id && l.owner == owner && l.expires > ts) do
      return "failed"
    let mut result := state
    if state == "completed" then
      unless ← saveVibeKey store workingDir login key account (formatEpochIso8601Utc ts) do result := "failed"
    set <| st.map fun l =>
      if l.id != id then l else
        { l with busy := false, status := result, verifier := if result == "pending" then l.verifier else "" }
    return result
  if outcome == "completed" then
    clearRequestAuthEvidenceForAccount (some hub) store workingDir account
    refreshProviderUsageOnEnable hub store workingDir account
  return vibePollReply outcome

private def vibeSession (hub : ProviderRuntimeHub) (store : CoreStore) (workingDir id : String)
    (clear : Bool) (body : ByteArray) : IO VibeReply := do
  let some row ← getAIProvider? store id | return jsonErr 404 "Account not found"
  let some hp := (← loadHydratedProviders store workingDir).find? (·.id == id)
    | return jsonErr 404 "Account not found"
  unless row.mistralSubscription && hp.mistralSubscription do return jsonErr 400 "Select a Mistral Vibe subscription"
  let mut stored := ""
  unless clear do
    let .ok j := OrbBin.Json.parseBytes body | return jsonErr 400 "Invalid JSON"
    let some (cookie, _) := (j.fieldStr? "cookie").bind vibeCookie?
      | return jsonErr 400 "Incomplete Mistral console session"
    let (_, fields) ← vibeUsage hub.usageHttp { hp with mistralCookie := cookie }
    let status := (JVal.obj fields).fieldStr? "mistral_usage_session"
    if status == some "expired" then return jsonErr 400 "Sign in to the Mistral console again"
    if status != some "connected" then return jsonErr 503 "Mistral usage is temporarily unavailable"
    let .ok k ← loadOrCreatePrivateKeyBytes workingDir store.rootDir | return jsonErr 503 "Session storage unavailable"
    let .ok enc ← encryptEnvValue k cookie | return jsonErr 503 "Session storage unavailable"
    stored := enc
  let .ok rows ← execParamQuery store.missionsDb
    ("UPDATE ai_providers SET mistral_usage_session=?2 WHERE id=?1 AND provider_type='mistral' " ++
     "AND mistral_subscription=1 AND api_key=?3 AND mistral_usage_session=?4 RETURNING id;")
    #[id, stored, row.apiKey, row.mistralUsageSession]
    | return jsonErr 503 "Session storage unavailable"
  if rows.size != 2 then return jsonErr 409 "Mistral account changed while signing in"
  refreshProviderUsageOnEnable hub store workingDir id
  let some next := (← loadHydratedProviders store workingDir).find? (·.id == id)
    | return jsonErr 404 "Account not found"
  let (live, _, _) ← awaitSingleflightUsageRefresh hub store workingDir next
  return jsonResp 200 live

def dispatchProviderAndAiRoute
    (hub : ProviderRuntimeHub)
    (store : CoreStore)
    (workingDir : String)
    (serverPort : UInt16)
    (pacingTracker? : Option ProxyPacingTracker)
    (proxyCooldownsRef : IO.Ref (Array AccountCooldown))
    (method cleanPath rawTarget : String)
    (bodyBytes : ByteArray)
    (callerUserId : String)
    (isAdmin isLegacyUnscoped : Bool)
    (healthTracker? : Option ProviderHealthTracker := none)
    (probeBearer? : Option String := none) : IO (Option (Nat × String × ByteArray)) := do
  let hub := if hub.healthTracker?.isSome || healthTracker?.isNone then hub else { hub with healthTracker? := healthTracker? }
  let hub := if hub.proxyCooldownsRef?.isSome then hub else { hub with proxyCooldownsRef? := some proxyCooldownsRef }
  let segs := (cleanPath.splitOn "/").filter (!·.isEmpty)
  let qMap := parseQueryMap rawTarget
  let effAdmin := isLegacyUnscoped || isAdmin
  -- The proxy records a login held by CLIProxyAPI under `cliproxyapi:<type>` (and
  -- Antigravity pools models under `cliproxyapi:antigravity:<model>`), custom rows under
  -- `custom:<id>`, and pinned logins under `hp.modelPrefix`, not only the row id.
  let matchesHealthKey (hps : Array HydratedProvider) (hp : HydratedProvider) (k : String) : Bool :=
    matchesProviderHealthKey hps hp k

  -- 1. `GET /api/providers/antigravity-models` & `GET /api/antigravity-models` (300s cached!)
  if method == "GET" && (segs == ["api", "providers", "antigravity-models"] || segs == ["api", "antigravity-models"]) then
    let force := ((qParam? qMap "force").getD "") == "true"
    let lookup := nativeCatalogForRequest (← NativeCanary.load) hub store workingDir callerUserId rawTarget effAdmin true force
    let .ok pairs ← lookup.toBaseIO |
      return some (jsonResp 503 (.obj #[("error", .str "antigravity_catalog_unavailable")]))
    let arr := pairs.map (fun (mId, mLbl) => JVal.arr #[.str mId, .str mLbl])
    return some (jsonResp 200 (.arr arr))

  -- 2. `GET /api/providers/{discovery,catalog,snapshots}` & `POST /api/providers/catalog/refresh`
  if segs == ["api", "providers", "discovery"] && method == "GET" then
    maybeRefreshDiscoveryAsync store workingDir hub
    let disc ← readDataJsonFile workingDir store.rootDir "model-discovery.json"
    let rawRes := if disc.isNull then JVal.obj #[("schema_version", JVal.nat 1), ("connections", .arr #[])] else disc
    let hps ← loadHydratedProviders store workingDir
    let allConns := ((rawRes.fieldArr? "connections").getD #[]).map (filterDiscoveryConnectionModels hps)
    let res := (rawRes.removeField "account_limits").setField "connections" (.arr allConns)
    if effAdmin then
      return some (jsonResp 200 res)
    let conns := allConns.filterMap fun c =>
      let pid := (c.fieldStr? "provider_id").getD ""
      match hps.find? (fun hp => hp.enabled && (hp.hasApiKey || hp.hasOAuth) &&
          (hp.id == pid || hp.providerType.toLower == pid.toLower)) with
      | some hp => some (projectMemberProviderUsageJv c (memberProviderDisplayName hps hp))
      | none => none
    return some (jsonResp 200 (res.setField "connections" (.arr conns)))

  if segs == ["api", "providers", "catalog"] && method == "GET" then
    let hps ← loadHydratedProviders store workingDir
    let visibleHps := if effAdmin then hps else hps.filter (fun hp => hp.enabled && (hp.hasApiKey || hp.hasOAuth))
    let items := visibleHps.map (fun hp => JVal.obj #[
      ("id", .str hp.id),
      ("name", .str (if effAdmin then hp.name else memberProviderDisplayName hps hp)),
      ("provider_type", .str hp.providerType),
      ("enabled", .bool hp.enabled),
      ("has_credentials", .bool (hp.hasApiKey || hp.hasOAuth)),
      ("models", .arr hp.customModels)
    ])
    return some (jsonResp 200 (.obj #[("providers", .arr items)]))

  if segs == ["api", "providers", "snapshots"] && method == "GET" then
    return some (jsonResp 200 (.obj #[("snapshots", .arr #[])]))

  if segs == ["api", "providers", "catalog", "refresh"] && method == "POST" then
    refreshCustomModelDiscovery store workingDir hub
    discard <| (nativeCatalogForRequest (← NativeCanary.load) hub store workingDir callerUserId rawTarget effAdmin true true).toBaseIO
    let nowSec ← nowEpoch
    hub.mu.atomically do
      let st ← get
      set { st with catalogRefreshedSec := nowSec }
    return some (jsonResp 200 (.obj #[("ok", .bool true), ("refreshed_at", .str (formatEpochIso8601Utc nowSec))]))

  -- 3. `GET /api/ai/usage/summary`, `GET /api/ai/proxy/health`, `GET /api/ai/proxy/timing`
  if method == "GET" && segs == ["api", "ai", "usage", "summary"] then
    match ← buildAiUsageSummaryJson store qMap callerUserId effAdmin with
    | .ok summary => return some (jsonResp 200 summary)
    | .error (code, msg) => return some (jsonErr code msg)

  if method == "GET" && segs == ["api", "ai", "proxy", "health"] then
    let nowSec ← nowEpoch
    let nowIso := formatEpochIso8601Utc nowSec
    let (win, winSecs?) ← match parseUsageWindow (qParam? qMap "window") "24h" with
      | .ok pair => pure pair
      | .error msg => return some (jsonErr 400 msg)
    let winStartSec? := winSecs?.map (fun s => if nowSec > s then nowSec - s else 0)
    let winStart? := winStartSec?.map formatEpochIso8601Utc
    let sinceJv : JVal := match winStart? with | some s => .str s | none => .null
    let (baseWhere, baseArgs) := match winStart? with
      | some s => ("WHERE timestamp >= ?1", #[s])
      | none => ("WHERE 1=1", #[])
    let outScope := callerOutcomeScope callerUserId effAdmin (baseArgs.size + 1)
    let allWhere := baseWhere ++ outScope.clause
    let wArgs := baseArgs ++ outScope.args
    let wSql := allWhere ++ " AND COALESCE(superseded,0)=0"
    let errWhere := wSql ++ " AND status<>'ok'"
    let mut totalReqs : Nat := 0
    let mut okReqs : Nat := 0
    let mut failReqs : Nat := 0
    let mut supersededReqs : Nat := 0
    let mut retriedReqs : Nat := 0
    let mut totalRetries : Nat := 0
    let mut fallbackReqs : Nat := 0
    let mut recentFailures : Array JVal := #[]
    let mut groups : Array JVal := #[]
    let mut chains : Array JVal := #[]
    let mut totErrors : Array (String × JVal) := #[]
    let mut byStatusPairs : Array (String × JVal) := #[]
    let parseOptNat (s? : Option String) : Option Nat :=
      s?.bind fun raw =>
        let t := raw.trimAscii.toString
        if t.isEmpty then none else t.toNat?
    let errorKeyFor (status : String) (httpStatus : Nat) : String :=
      let s := status.trimAscii.toString
      if s == "timeout" || s == "stalled" || s == "empty_before_first_chunk" ||
         s == "stream_incomplete" || s == "upstream_idle_timeout" || s == "idle_timeout" ||
         s.startsWith "client_error:" || s.startsWith "server_error:" then s
      else if httpStatus >= 400 && httpStatus < 500 then s!"client_error:{httpStatus}"
      else if httpStatus >= 500 then s!"server_error:{httpStatus}"
      else if s.isEmpty || s == "error" then "server_error:502"
      else s
    let rateOf (okCnt reqCnt : Nat) : JVal :=
      if reqCnt == 0 then .null
      else if okCnt == reqCnt then .num "1.0"
      else if okCnt == 0 then .num "0.0"
      else .num (toString (Float.ofNat okCnt / Float.ofNat reqCnt))
    let addErrCount (m : Array (String × Nat)) (k : String) (c : Nat) : Array (String × Nat) :=
      if c == 0 then m
      else
        match m.findIdx? (fun (ek, _) => ek == k) with
        | some idx =>
          let (_, prev) := m[idx]!
          m.set! idx (k, prev + c)
        | none =>
          m.push (k, c)
    let percentileOf (sorted : Array Nat) (num den : Nat) : Option Nat :=
      if sorted.isEmpty || den == 0 then none
      else
        let rank := Nat.max 1 (Nat.min sorted.size ((sorted.size * num + den - 1) / den))
        sorted[rank - 1]?
    let quantilesObj (samples : Array Nat) : JVal × JVal × JVal :=
      let sorted := samples.qsort (· < ·)
      let p50 := (percentileOf sorted 50 100).map JVal.nat |>.getD .null
      let p95 := (percentileOf sorted 95 100).map JVal.nat |>.getD .null
      let maxV := (sorted.back?).map JVal.nat |>.getD .null
      (.obj #[("samples", JVal.nat sorted.size), ("p50", p50), ("p95", p95), ("max", maxV)], p50, p95)
    let .ok ors ← execParamQuery store.missionsDb
        s!"SELECT COALESCE(SUM(CASE WHEN COALESCE(superseded,0)=0 THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN COALESCE(superseded,0)=0 AND status='ok' THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN COALESCE(superseded,0)=0 AND status<>'ok' THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN COALESCE(superseded,0)=0 AND retries>0 THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN COALESCE(superseded,0)=0 THEN retries ELSE 0 END),0), COALESCE(SUM(CASE WHEN COALESCE(superseded,0)=0 AND fallback_depth>0 THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN COALESCE(superseded,0)<>0 THEN 1 ELSE 0 END),0) FROM proxy_outcomes {allWhere};"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    if ors.size > 1 then
      totalReqs := ((ors[1]![0]?).bind String.toNat?).getD 0
      okReqs := ((ors[1]![1]?).bind String.toNat?).getD 0
      failReqs := ((ors[1]![2]?).bind String.toNat?).getD 0
      retriedReqs := ((ors[1]![3]?).bind String.toNat?).getD 0
      totalRetries := ((ors[1]![4]?).bind String.toNat?).getD 0
      fallbackReqs := ((ors[1]![5]?).bind String.toNat?).getD 0
      supersededReqs := ((ors[1]![6]?).bind String.toNat?).getD 0
    let .ok srs ← execParamQuery store.missionsDb
        s!"SELECT COALESCE(NULLIF(status,''),'error'), COUNT(*) FROM proxy_outcomes {wSql} GROUP BY COALESCE(NULLIF(status,''),'error') ORDER BY COUNT(*) DESC;"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:srs.size] do
      let r := srs[i]!
      let sk := ((r[0]?).getD "error").trimAscii.toString
      let sc := ((r[1]?).bind String.toNat?).getD 0
      if !sk.isEmpty && sc > 0 then
        byStatusPairs := byStatusPairs.push (sk, JVal.nat sc)
    if !byStatusPairs.any (fun (k, _) => k == "ok") then
      byStatusPairs := #[("ok", JVal.nat okReqs)] ++ byStatusPairs
    let .ok ers ← execParamQuery store.missionsDb
        s!"SELECT status, COALESCE(http_status,0), COUNT(*) FROM proxy_outcomes {errWhere} GROUP BY status, COALESCE(http_status,0);"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    let mut errMap : Array (String × Nat) := #[]
    for i in [1:ers.size] do
      let r := ers[i]!
      let k := errorKeyFor ((r[0]?).getD "error") (((r[1]?).bind String.toNat?).getD 0)
      let c := ((r[2]?).bind String.toNat?).getD 0
      errMap := addErrCount errMap k c
    totErrors := errMap.map (fun (k, c) => (k, JVal.nat c))
    let mut allTtft : Array Nat := #[]
    let mut allTotalMs : Array Nat := #[]
    let mut grpTtft : Array ((String × String × String) × Array Nat) := #[]
    let mut grpTotalMs : Array ((String × String × String) × Array Nat) := #[]
    let mut chnTtft : Array (String × Array Nat) := #[]
    let mut chnTotalMs : Array (String × Array Nat) := #[]
    let pushSample {κ : Type} [BEq κ] (m : Array (κ × Array Nat)) (k : κ) (v : Nat) : Array (κ × Array Nat) :=
      match m.findIdx? (fun (ek, _) => ek == k) with
      | some idx =>
        match m[idx]? with
        | some (_, prev) => m.set! idx (k, prev.push v)
        | none => m.push (k, #[v])
      | none => m.push (k, #[v])
    let mut seriesRows : Array (UInt64 × Bool × Option Nat × Bool) := #[]
    let .ok lrs ← execParamQuery store.missionsDb
        s!"SELECT timestamp, COALESCE(chain_id,''), COALESCE(provider,''), COALESCE(model,''), COALESCE(account_id,''), status, COALESCE(CAST(ttft_ms AS TEXT),''), COALESCE(CAST(total_ms AS TEXT),''), COALESCE(retries,0) FROM proxy_outcomes {wSql};"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:lrs.size] do
      let r := lrs[i]!
      let tsStr := ((r[0]?).getD "").trimAscii.toString
      let cid := ((r[1]?).getD "").trimAscii.toString
      let prov := ((r[2]?).getD "").trimAscii.toString
      let mdl := ((r[3]?).getD "").trimAscii.toString
      let acct := ((r[4]?).getD "").trimAscii.toString
      let st := ((r[5]?).getD "").trimAscii.toString
      let ttft? := parseOptNat r[6]?
      let totMs? := parseOptNat r[7]?
      let rets := ((r[8]?).bind String.toNat?).getD 0
      let isOk := st == "ok"
      if isOk then
        if let some ttft := ttft? then
          allTtft := allTtft.push ttft
          grpTtft := pushSample grpTtft (prov, mdl, acct) ttft
          chnTtft := pushSample chnTtft cid ttft
        if let some totMs := totMs? then
          allTotalMs := allTotalMs.push totMs
          grpTotalMs := pushSample grpTotalMs (prov, mdl, acct) totMs
          chnTotalMs := pushSample chnTotalMs cid totMs
      if let some tsSec := parseIso8601EpochU64? tsStr then
        seriesRows := seriesRows.push (tsSec, isOk, if isOk then ttft? else none, rets > 0)
    let (ttftObj, totTtftP50, totTtftP95) := quantilesObj allTtft
    let (totalMsObj, totLatP50, totLatP95) := quantilesObj allTotalMs
    let mut grpErrByKey : Array ((String × String × String) × Array (String × Nat)) := #[]
    let .ok gers ← execParamQuery store.missionsDb
        s!"SELECT COALESCE(provider,''), COALESCE(model,''), COALESCE(account_id,''), status, COALESCE(http_status,0), COUNT(*) FROM proxy_outcomes {errWhere} GROUP BY COALESCE(provider,''), COALESCE(model,''), COALESCE(account_id,''), status, COALESCE(http_status,0);"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:gers.size] do
      let r := gers[i]!
      let gKey := (((r[0]?).getD "").trimAscii.toString, ((r[1]?).getD "").trimAscii.toString, ((r[2]?).getD "").trimAscii.toString)
      let k := errorKeyFor ((r[3]?).getD "error") (((r[4]?).bind String.toNat?).getD 0)
      let c := ((r[5]?).bind String.toNat?).getD 0
      if c > 0 then
        match grpErrByKey.findIdx? (fun (gk, _) => gk == gKey) with
        | some idx =>
          let (_, prevMap) := grpErrByKey[idx]!
          grpErrByKey := grpErrByKey.set! idx (gKey, addErrCount prevMap k c)
        | none =>
          grpErrByKey := grpErrByKey.push (gKey, #[(k, c)])
    -- A missing first token is invisible to TTFT percentiles. Count only long,
    -- output-free server failures in the last fifteen minutes of this scoped window.
    let cutoff := formatEpochIso8601Utc (nowSec - min nowSec 900)
    let .ok grs ← execParamQuery store.missionsDb
        s!"SELECT COALESCE(provider,''), COALESCE(model,''), COALESCE(account_id,''), COUNT(*), COALESCE(SUM(CASE WHEN status='ok' THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN retries>0 THEN 1 ELSE 0 END),0), SUM(CASE WHEN timestamp >= '{cutoff}' AND status<>'ok' AND http_status BETWEEN 500 AND 599 AND total_ms>=60000 AND ttft_ms IS NULL THEN 1 ELSE 0 END) FROM proxy_outcomes {wSql} GROUP BY COALESCE(provider,''), COALESCE(model,''), COALESCE(account_id,'') ORDER BY COUNT(*) DESC;"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:grs.size] do
      let r := grs[i]!
      let prov := ((r[0]?).getD "").trimAscii.toString
      let mdl := ((r[1]?).getD "").trimAscii.toString
      let acct := ((r[2]?).getD "").trimAscii.toString
      let gReqs := ((r[3]?).bind String.toNat?).getD 0
      let gOk := ((r[4]?).bind String.toNat?).getD 0
      let gRet := ((r[5]?).bind String.toNat?).getD 0
      let gKey := (prov, mdl, acct)
      let gErrMap :=
        match grpErrByKey.find? (fun (gk, _) => gk == gKey) with
        | some (_, em) => em
        | none => #[]
      let (_, gTtft50, gTtft95) := quantilesObj ((grpTtft.find? (fun (gk, _) => gk == gKey)).map Prod.snd |>.getD #[])
      let (_, gLat50, gLat95) := quantilesObj ((grpTotalMs.find? (fun (gk, _) => gk == gKey)).map Prod.snd |>.getD #[])
      groups := groups.push (.obj #[
        ("provider", if prov.isEmpty then .null else .str prov),
        ("model", if mdl.isEmpty then .null else .str mdl),
        ("account_id", if acct.isEmpty then .null else .str acct),
        ("requests", JVal.nat gReqs),
        ("ok", JVal.nat gOk),
        ("success_rate", rateOf gOk gReqs),
        ("ttft_p50_ms", gTtft50),
        ("ttft_p95_ms", gTtft95),
        ("latency_p50_ms", gLat50),
        ("latency_p95_ms", gLat95),
        ("retried", JVal.nat gRet),
        ("errors", .obj (gErrMap.map (fun (k, c) => (k, JVal.nat c)))),
        ("flags", .arr (if ((r[6]?.bind String.toNat?).getD 0) ≥ 2 then #[.str "stalls"] else #[]))
      ])
    let mut chnErrByKey : Array (String × Array (String × Nat)) := #[]
    let .ok cers ← execParamQuery store.missionsDb
        s!"SELECT COALESCE(chain_id,''), status, COALESCE(http_status,0), COUNT(*) FROM proxy_outcomes {errWhere} GROUP BY COALESCE(chain_id,''), status, COALESCE(http_status,0);"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:cers.size] do
      let r := cers[i]!
      let cidKey := ((r[0]?).getD "").trimAscii.toString
      let k := errorKeyFor ((r[1]?).getD "error") (((r[2]?).bind String.toNat?).getD 0)
      let c := ((r[3]?).bind String.toNat?).getD 0
      if c > 0 then
        match chnErrByKey.findIdx? (fun (ck, _) => ck == cidKey) with
        | some idx =>
          let (_, prevMap) := chnErrByKey[idx]!
          chnErrByKey := chnErrByKey.set! idx (cidKey, addErrCount prevMap k c)
        | none =>
          chnErrByKey := chnErrByKey.push (cidKey, #[(k, c)])
    let .ok crs ← execParamQuery store.missionsDb
        s!"SELECT COALESCE(chain_id,''), COUNT(*), COALESCE(SUM(CASE WHEN status='ok' THEN 1 ELSE 0 END),0), COALESCE(SUM(CASE WHEN retries>0 THEN 1 ELSE 0 END),0) FROM proxy_outcomes {wSql} GROUP BY COALESCE(chain_id,'') ORDER BY COUNT(*) DESC;"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:crs.size] do
      let r := crs[i]!
      let cid := ((r[0]?).getD "").trimAscii.toString
      let cReqs := ((r[1]?).bind String.toNat?).getD 0
      let cOk := ((r[2]?).bind String.toNat?).getD 0
      let cRet := ((r[3]?).bind String.toNat?).getD 0
      let cErrMap :=
        match chnErrByKey.find? (fun (ck, _) => ck == cid) with
        | some (_, em) => em
        | none => #[]
      let (_, cTtft50, cTtft95) := quantilesObj ((chnTtft.find? (fun (ck, _) => ck == cid)).map Prod.snd |>.getD #[])
      let (_, cLat50, cLat95) := quantilesObj ((chnTotalMs.find? (fun (ck, _) => ck == cid)).map Prod.snd |>.getD #[])
      chains := chains.push (.obj #[
        ("chain_id", .str cid),
        ("requests", JVal.nat cReqs),
        ("ok", JVal.nat cOk),
        ("success_rate", rateOf cOk cReqs),
        ("ttft_p50_ms", cTtft50),
        ("ttft_p95_ms", cTtft95),
        ("latency_p50_ms", cLat50),
        ("latency_p95_ms", cLat95),
        ("retried", JVal.nat cRet),
        ("errors", .obj (cErrMap.map (fun (k, c) => (k, JVal.nat c))))
      ])
    let .ok frs ← execParamQuery store.missionsDb
        s!"SELECT timestamp, chain_id, COALESCE(provider,''), COALESCE(account_id,''), COALESCE(model,''), status, COALESCE(http_status,0), retries, COALESCE(CAST(total_ms AS TEXT),''), fallback_depth FROM proxy_outcomes {errWhere} ORDER BY id DESC LIMIT 20;"
        wArgs | return some (jsonErr 500 "Proxy health query failed")
    for i in [1:frs.size] do
      let r := frs[i]!
      let hs := ((r[6]?).bind String.toNat?).getD 0
      let failTotJv := match parseOptNat r[8]? with
        | some ms => JVal.nat ms
        | none => .null
      recentFailures := recentFailures.push (.obj #[
        ("timestamp", .str ((r[0]?).getD nowIso)),
        ("chain_id", .str ((r[1]?).getD "")),
        ("provider", .str ((r[2]?).getD "")),
        ("account_id", .str ((r[3]?).getD "")),
        ("model", .str ((r[4]?).getD "")),
        ("status", .str ((r[5]?).getD "error")),
        ("http_status", if hs == 0 then .null else JVal.nat hs),
        ("retries", JVal.nat (((r[7]?).bind String.toNat?).getD 0)),
        ("total_ms", failTotJv),
        ("fallback_depth", JVal.nat (((r[9]?).bind String.toNat?).getD 0))
      ])
    -- Attempt rows describe upstream dispatches, including failed fallback targets. Keep
    -- their samples separate from the logical request counts above. The same owner/mission
    -- predicate protects both tables, including old mission-only attribution.
    let mut attemptWhere := baseWhere ++ outScope.clause
    let mut attemptArgs := wArgs
    for (param, column) in #[("attempt_provider", "provider"), ("attempt_model", "model"),
                             ("attempt_request_id", "request_id")] do
      if let some value := qParam? qMap param then
        attemptArgs := attemptArgs.push value
        attemptWhere := attemptWhere ++ s!" AND {column}=?{attemptArgs.size}"
    let .ok attempts ← execParamQuery store.missionsDb
        ("SELECT timestamp,request_id,attempt_index,chain_id,provider,model,account_id,upstream_request_id," ++
         "status,http_status,head_ms,first_output_ms,total_ms,stream,keepalive_frames FROM proxy_attempts " ++
         attemptWhere ++ " ORDER BY id DESC LIMIT 50;") attemptArgs
      | return some (jsonErr 500 "Proxy attempt timing query failed")
    let recentAttempts := (attempts.extract 1 attempts.size).map fun row =>
      let str (col : Nat) := JVal.str ((row[col]?).getD "")
      let num (col : Nat) := (parseOptNat row[col]?).map JVal.nat |>.getD .null
      JVal.obj #[
        ("timestamp", str 0), ("request_id", str 1), ("attempt_index", num 2),
        ("chain_id", str 3), ("provider", str 4), ("model", str 5),
        ("account_id", if effAdmin then str 6 else .null), ("upstream_request_id", str 7),
        ("status", str 8), ("http_status", num 9), ("head_ms", num 10),
        ("first_output_ms", num 11), ("total_ms", num 12),
        ("stream", .bool (row[13]? == some "1")), ("keepalive_frames", num 14)
      ]
    let mut seriesArr : Array JVal := #[]
    let mut bucketSecsJv : JVal := .null
    if let (some span, some startSec) := (winSecs?, winStartSec?) then
      let nBuckets : Nat := 12
      let bSecs : UInt64 := max 1 (span / nBuckets.toUInt64)
      bucketSecsJv := JVal.uint64 bSecs
      let mut bReqs : Array Nat := Array.replicate nBuckets 0
      let mut bOk : Array Nat := Array.replicate nBuckets 0
      let mut bRet : Array Nat := Array.replicate nBuckets 0
      let mut bTtft : Array (Array Nat) := Array.replicate nBuckets #[]
      for (tsSec, isOk, ttft?, isRet) in seriesRows do
        if tsSec >= startSec then
          let bi := Nat.min (nBuckets - 1) ((tsSec - startSec) / bSecs).toNat
          bReqs := bReqs.set! bi (bReqs[bi]! + 1)
          if isOk then bOk := bOk.set! bi (bOk[bi]! + 1)
          if isRet then bRet := bRet.set! bi (bRet[bi]! + 1)
          if let some ttft := ttft? then bTtft := bTtft.set! bi ((bTtft[bi]!).push ttft)
      for bi in [0:nBuckets] do
        let (_, bp50, bp95) := quantilesObj bTtft[bi]!
        seriesArr := seriesArr.push (.obj #[
          ("requests", JVal.nat bReqs[bi]!),
          ("ok", JVal.nat bOk[bi]!),
          ("ttft_p50_ms", bp50),
          ("ttft_p95_ms", bp95),
          ("retried", JVal.nat bRet[bi]!)
        ])
    return some (jsonResp 200 (.obj #[
      ("window", .str win),
      ("window_start", sinceJv),
      ("since", sinceJv),
      ("generated_at", .str nowIso),
      ("totals", .obj #[
        ("requests", JVal.nat totalReqs),
        ("succeeded", JVal.nat okReqs),
        ("ok", JVal.nat okReqs),
        ("failed", JVal.nat failReqs),
        ("superseded", JVal.nat supersededReqs),
        ("retried_requests", JVal.nat retriedReqs),
        ("total_retries", JVal.nat totalRetries),
        ("retried", JVal.nat retriedReqs),
        ("fallback_requests", JVal.nat fallbackReqs),
        ("success_rate", rateOf okReqs totalReqs),
        ("by_status", .obj byStatusPairs),
        ("errors", .obj totErrors),
        ("ttft_ms", ttftObj),
        ("total_ms", totalMsObj),
        ("ttft_p50_ms", totTtftP50),
        ("ttft_p95_ms", totTtftP95),
        ("latency_p50_ms", totLatP50),
        ("latency_p95_ms", totLatP95)
      ]),
      ("groups", .arr groups),
      ("chains", .arr chains),
      ("series", .arr seriesArr),
      ("bucket_secs", bucketSecsJv),
      ("by_chain", .arr chains),
      ("by_provider", .arr groups),
      ("recent_failures", .arr recentFailures),
      ("recent_attempts", .arr recentAttempts)
    ]))

  if method == "GET" && segs == ["api", "ai", "proxy", "timing"] then
    let multiUserMode : Bool ← match ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM users WHERE disabled=0;" #[] with
      | .ok rows => pure ((((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 1)
      | .error _ => pure true
    if !isLegacyUnscoped && (multiUserMode || !isAdmin) then
      return some (jsonErr 403 "timing_unavailable_in_multi_user_mode")
    let nowSec ← nowEpoch
    let mins := Nat.min 1440 (Nat.max 1 (((qParam? qMap "minutes").bind String.toNat?).getD 60))
    let winSecs : UInt64 := (mins * 60).toUInt64
    let sinceIso := formatEpochIso8601Utc (if nowSec > winSecs then nowSec - winSecs else 0)
    let nullQuant : JVal := .obj #[("p50", .null), ("p95", .null), ("p99", .null), ("max", .null)]
    let parseOptNat (s? : Option String) : Option Nat :=
      s?.bind fun raw =>
        let t := raw.trimAscii.toString
        if t.isEmpty then none else t.toNat?
    let timingQuantiles (samples : Array Nat) : JVal :=
      if samples.isEmpty then nullQuant
      else
        let sorted := samples.qsort (· < ·)
        let pct (num : Nat) : JVal :=
          let rank := Nat.max 1 (Nat.min sorted.size ((sorted.size * num + 99) / 100))
          (sorted[rank - 1]?).map JVal.nat |>.getD .null
        .obj #[
          ("p50", pct 50),
          ("p95", pct 95),
          ("p99", pct 99),
          ("max", (sorted.back?).map JVal.nat |>.getD .null)
        ]
    let mut totalCount : Nat := 0
    let mut errCount : Nat := 0
    let mut allTtfb : Array Nat := #[]
    let mut allTotal : Array Nat := #[]
    let mut byProv : Array (String × Nat × Nat × Array Nat × Array Nat) := #[]
    let mut slowRows : Array (Nat × JVal) := #[]
    let timingScope := callerOutcomeScope callerUserId (isAdmin || isLegacyUnscoped) 2
    let .ok trs ← execParamQuery store.missionsDb
        s!"SELECT timestamp, COALESCE(provider,''), COALESCE(model,''), status, COALESCE(CAST(ttft_ms AS TEXT),''), COALESCE(CAST(total_ms AS TEXT),''), COALESCE(http_status,0) FROM proxy_outcomes WHERE timestamp >= ?1 AND COALESCE(superseded,0)=0{timingScope.clause} ORDER BY id DESC LIMIT 5000;"
        (#[sinceIso] ++ timingScope.args) | return some (jsonErr 500 "Proxy timing query failed")
    for i in [1:trs.size] do
      let r := trs[i]!
      let tsStr := ((r[0]?).getD "").trimAscii.toString
      let prov := ((r[1]?).getD "").trimAscii.toString
      let mdl := ((r[2]?).getD "").trimAscii.toString
      let st := ((r[3]?).getD "").trimAscii.toString
      let ttfb? := parseOptNat r[4]?
      let totMs? := parseOptNat r[5]?
      let hs := ((r[6]?).bind String.toNat?).getD 0
      let isErr := st != "ok"
      totalCount := totalCount + 1
      if isErr then errCount := errCount + 1
      if let some ttfb := ttfb? then allTtfb := allTtfb.push ttfb
      if let some totMs := totMs? then allTotal := allTotal.push totMs
      let pKey := if prov.isEmpty then "unknown" else prov
      match byProv.findIdx? (fun (pk, _, _, _, _) => pk == pKey) with
      | some idx =>
        let (pk, c0, e0, tf0, tm0) := byProv[idx]!
        byProv := byProv.set! idx (pk, c0 + 1, e0 + (if isErr then 1 else 0),
          match ttfb? with | some v => tf0.push v | none => tf0,
          match totMs? with | some v => tm0.push v | none => tm0)
      | none =>
        byProv := byProv.push (pKey, 1, if isErr then 1 else 0,
          match ttfb? with | some v => #[v] | none => #[],
          match totMs? with | some v => #[v] | none => #[])
      if let some totMs := totMs? then
        slowRows := slowRows.push (totMs, .obj #[
          ("timestamp", .str tsStr),
          ("provider", .str pKey),
          ("model", if mdl.isEmpty then .null else .str mdl),
          ("status", .str st),
          ("http_status", if hs == 0 then .null else JVal.nat hs),
          ("ttfb_ms", match ttfb? with | some v => JVal.nat v | none => .null),
          ("total_ms", JVal.nat totMs)
        ])
    if totalCount == 0 then
      return some (jsonResp 200 (.obj #[
        ("available", .bool false),
        ("status", .str "unavailable"),
        ("window_seconds", JVal.nat (mins * 60)),
        ("samples", .null),
        ("overall", .obj #[
          ("count", .null), ("errors", .null),
          ("auth_us", nullQuant), ("resolve_ms", nullQuant),
          ("connect_ms", nullQuant), ("ttfb_ms", nullQuant), ("total_ms", nullQuant)
        ]),
        ("by_provider", .arr #[]),
        ("by_caller", .arr #[]),
        ("recent_slow", .arr #[])
      ]))
    else
      let provJv := byProv.map fun (pk, c, e, tf, tm) =>
        .obj #[
          ("provider", .str pk),
          ("count", JVal.nat c),
          ("errors", JVal.nat e),
          ("ttfb_ms", timingQuantiles tf),
          ("total_ms", timingQuantiles tm)
        ]
      let topSlow := ((slowRows.qsort (fun a b => a.1 > b.1)).toList.take 10).toArray.map Prod.snd
      return some (jsonResp 200 (.obj #[
        ("available", .bool true),
        ("status", .str "ok"),
        ("window_seconds", JVal.nat (mins * 60)),
        ("samples", JVal.nat totalCount),
        ("overall", .obj #[
          ("count", JVal.nat totalCount), ("errors", JVal.nat errCount),
          ("auth_us", nullQuant), ("resolve_ms", nullQuant),
          ("connect_ms", nullQuant), ("ttfb_ms", timingQuantiles allTtfb), ("total_ms", timingQuantiles allTotal)
        ]),
        ("by_provider", .arr provJv),
        ("by_caller", .arr #[]),
        ("recent_slow", .arr topSlow)
      ]))

  -- 4. Model Routing Health & Chain Test (`/api/model-routing/health*`, `/api/model-routing/chains/:id/test`)
  if method == "GET" && segs == ["api", "model-routing", "health"] then
    let nowSec ← nowEpoch
    let hps ← loadHydratedProviders store workingDir
    -- Both Core owners of a cooldown (`proxyCooldownsRef` and `ProviderHealthTracker`),
    -- persisted request auth/outcome evidence, plus CLIProxyAPI's `/v0/management/auth-files`.
    let tracked ← match healthTracker? with
      | some t => snapshotActiveHealthCooldowns t nowSec
      | none => pure #[]
    let cooldowns := (← proxyCooldownsRef.get) ++ tracked
    let sidecarFiles ← fetchSidecarAuthFiles
    let authHealthRows ← loadProviderAuthHealthRows store
    let outcomeSummaries ← loadAccountOutcomeSummaries store callerUserId effAdmin
    let usageCached ← hub.mu.atomically (do return (← get).usageEntries)
    let visibleHps := if effAdmin then hps else hps.filter (fun hp => hp.enabled && (hp.hasApiKey || hp.hasOAuth))
    let mut snaps : Array JVal := #[]
    for hp in visibleHps do
      let usageHit? := usageCached.find? (fun u => u.providerId == hp.id)
      let ev ← evaluateProviderHealthEvidence hps hp nowSec cooldowns
        healthTracker? sidecarFiles authHealthRows outcomeSummaries usageHit? (some hub.legacyClearFence)
      let isHealthyJv : JVal :=
        if ev.isDegraded then .bool false
        else if ev.latestOutcomeOk || ev.usageVerifiedProbe then .bool true
        else .null
      -- Emit positive `sample_count` only when active health evidence exists; freshly cleared
      -- accounts (`is_degraded=false, is_healthy=null`) return `null` so clients render "No data"
      -- instead of "Unavailable".
      let sampleCountJv : JVal :=
        if ev.isDegraded then
          if ev.observedRequests > 0 then JVal.nat ev.observedRequests
          else if ev.usageVerifiedProbe || ev.usageRejected || ev.usageErrorActive || ev.usageRateLimitedActive then JVal.nat 1
          else .null
        else if ev.latestOutcomeOk then JVal.nat ev.observedRequests
        else if ev.usageVerifiedProbe then JVal.nat 1
        else .null
      let totalReqJv : JVal := if ev.observedRequests > 0 then JVal.nat ev.observedRequests else .null
      let totalOkJv : JVal := if ev.observedRequests > 0 then JVal.nat ev.observedOkRequests else .null
      let totalRlJv : JVal := if ev.observedRequests > 0 then JVal.nat ev.observedRateLimits else .null
      let totalErrJv : JVal := if ev.observedRequests > 0 then JVal.nat ev.observedErrors else .null
      let disabledMsgJv : JVal :=
        if ev.disabledByProvider then
          .str (if effAdmin || providerAddedBy hp callerUserId then ev.disabledMessage else "Provider disabled this account")
        else .null
      let remQuota : JVal :=
        match usageHit? with
        | some u =>
          let opt := u.payload.fieldOrNull "optimize"
          let wins := (opt.fieldArr? "windows").getD #[]
          let pKey? := opt.fieldStr? "primary_window"
          let chosen? := (pKey?.bind fun pk => wins.find? (fun w => w.fieldStr? "key" == some pk)).orElse (fun _ => wins[0]?)
          match chosen?.bind (fun w => w.field? "pct_remaining") with
          | some v => v
          | none => .null
        | none => .null
      snaps := snaps.push (.obj #[
        ("account_id", .str hp.id),
        ("provider_id", .str hp.providerType),
        ("account_state", .str ev.accountState),
        ("disabled", .bool (ev.disabledByProvider || ev.sidecarDisabled)),
        ("disabled_by_provider", .bool ev.disabledByProvider),
        ("disabled_by_provider_message", disabledMsgJv),
        ("is_healthy", isHealthyJv),
        ("is_degraded", .bool ev.isDegraded),
        ("ewma_ttft_ms", .null),
        ("ewma_tps", .null),
        ("remaining_quota_pct", remQuota),
        ("consecutive_failures", JVal.nat ev.failCnt),
        ("cooldown_secs_remaining", JVal.uint64 ev.cdRem),
        ("cooldown_remaining_secs", JVal.uint64 ev.cdRem),
        ("parked_until", ev.parkedUntilJv),
        ("parked_reason", ev.parkedReasonJv),
        ("parked_source", ev.parkedSourceJv),
        ("last_failure_reason", ev.lastFailureReasonJv),
        ("login_status", if ev.loginUnavailable then .str "needs_reauth" else .null),
        ("login_reason_code", JVal.nat ev.sidecarLoginReason.toNat),
        ("login_message", if ev.loginUnavailable then .str "Sign in again" else .null),
        ("sample_count", sampleCountJv),
        ("total_requests", totalReqJv),
        ("total_successes", totalOkJv),
        ("total_rate_limits", totalRlJv),
        ("total_errors", totalErrJv),
        ("antigravity_refusal", .null)
      ])
    return some (jsonResp 200 (.arr snaps))

  if method == "POST" && segs.length >= 5 && segs[0]? == some "api" && segs[1]? == some "model-routing" && segs[2]? == some "health" && segs.getLast? == some "clear" then
    if !effAdmin then return some (jsonErr 403 "admin_required")
    let rawAcct := String.intercalate "/" ((segs.drop 3).take (segs.length - 4))
    let acctId := (percentDecodeStrict rawAcct).getD rawAcct
    let hps ← loadHydratedProviders store workingDir
    let matchedProv? :=
      (hps.find? (fun hp => hp.id == acctId))
      |>.orElse (fun _ => hps.find? (fun hp =>
        (!hp.modelPrefix.isEmpty && hp.modelPrefix == acctId) ||
        (hp.providerType == "custom" && s!"custom:{hp.id}" == acctId)))
      |>.orElse (fun _ =>
        let matching := hps.filter (fun hp => matchesHealthKey hps hp acctId)
        let routable := matching.filter (fun hp => hp.enabled && !hp.nativeOnly)
        let effMatching := if !routable.isEmpty then routable else matching
        if effMatching.size == 1 then effMatching[0]? else none)
    let matchClear (k : String) : Bool :=
      k == acctId ||
      (acctId == "cliproxyapi:antigravity" &&
        k.startsWith "cliproxyapi:antigravity:" &&
        !isFileAccountHash (k.drop "cliproxyapi:antigravity:".length).toString &&
        !hps.any (fun other => other.id == k)) ||
      match matchedProv? with
      | some hp => matchesHealthKey hps hp k
      | none => false
    let explicitClearKeys : Array String :=
      match matchedProv? with
      | some hp =>
        let ks := providerHealthKeys hp
        if ks.contains acctId then ks else ks.push acctId
      | none => #[acctId]
    let explicitClearPrefixes : Array String :=
      match matchedProv? with
      | some hp =>
        if hp.hasOAuth && !hp.hasApiKey && hp.providerType == "antigravity" then
          #["cliproxyapi:antigravity:"]
        else #[]
      | none =>
        if acctId == "cliproxyapi:antigravity" then #["cliproxyapi:antigravity:"] else #[]
    let excludedClearIds := (hps.filter (fun p => !explicitClearKeys.contains p.id)).map (·.id)
    -- Dekker-linearizable order: bump `clearSeq` and clear stores FIRST, then sample `MAX(id)`,
    -- then advance `clearedOutcomeId` watermarks so no concurrent `INSERT INTO proxy_outcomes` can slip through.
    clearAccountCooldowns healthTracker? proxyCooldownsRef matchClear
      (explicitKeys := explicitClearKeys) (explicitPrefixes := explicitClearPrefixes)
      (excludedIds := excludedClearIds) (maxOutcomeId := 0)
      (fallbackFence? := some hub.legacyClearFence)
    let maxOutcomeId ← latestProxyOutcomeId store
    advanceClearedOutcomeWatermarks healthTracker? matchClear explicitClearKeys maxOutcomeId
      (fallbackFence? := some hub.legacyClearFence)
    if let some hp := matchedProv? then
      if hp.providerType == "antigravity" then
        clearAntigravityQuotaParks hub hp.id hp.boundOauthFile
      let sidecarFiles ← fetchSidecarAuthFiles
      -- Recovery retains enabled-only matching even when reporting also sees old disabled files.
      let recoveryFile? := matchPreferredSidecarFileForProvider? hps sidecarFiles hp
      if let some file := recoveryFile? then
        if let some errResp ← clearSidecarAuthFileCooldown hp.id file then
          return some errResp
    return some (204, "text/plain", ByteArray.empty)

  -- The chain id may contain a slash (`builtin/smart`), so it is every segment between `chains` and `test`.
  if method == "POST" && segs.length >= 5 && segs[0]? == some "api" && segs[1]? == some "model-routing" && segs[2]? == some "chains" && segs.getLast? == some "test" then
    if !effAdmin then return some (jsonErr 403 "admin_required")
    let rawId := String.intercalate "/" ((segs.drop 3).take (segs.length - 4))
    let cid := (percentDecodeStrict rawId).getD rawId
    let testAll := ((qParam? qMap "all").getD "false") == "true"
    let probeModel := cid
    let probeBody : JVal := .obj #[
      ("model", .str probeModel),
      ("max_tokens", JVal.nat 4),
      ("messages", .arr #[.obj #[("role", .str "user"), ("content", .str "ping")]])
    ]
    let t0 ← IO.monoMsNow
    match ← sendJsonRequest "POST" s!"http://127.0.0.1:{serverPort}/v1/chat/completions"
        probeBearer? (some probeBody) #[] 15000 262144 with
    | .ok (code, _, jv?) =>
      let dt := (← IO.monoMsNow) - t0
      let okBool := 200 ≤ code && code < 300
      if testAll then
        return some (jsonResp 200 (.obj #[
          ("ok", .bool okBool),
          ("entries_total", JVal.nat 1),
          ("entries_live", JVal.nat (if okBool then 1 else 0)),
          ("entries", .arr #[.obj #[
            ("provider_id", .str cid),
            ("model_id", .str probeModel),
            ("ok", .bool okBool),
            ("status", JVal.nat code),
            ("latency_ms", JVal.nat dt)
          ]])
        ]))
      else
        return some (jsonResp 200 (.obj #[
          ("ok", .bool okBool),
          ("status", JVal.nat code),
          ("response", jv?.getD .null)
        ]))
    | .error e =>
      return some (jsonResp 200 (.obj #[("ok", .bool false), ("status", JVal.nat 502), ("error", .str e)]))

  -- 5. `/api/ai/providers*` Sub-Routes & Rich List/Get
  if segs.length >= 3 && segs[0]? == some "api" && segs[1]? == some "ai" && segs[2]? == some "providers" then
    if segs[3]? == some "mistral-login" then
      unless effAdmin do return some (jsonErr 403 "Administrator access required")
      if method == "POST" && segs.length == 4 then
        let .ok j := OrbBin.Json.parseBytes bodyBytes | return some (jsonErr 400 "Invalid JSON")
        return some (← vibeStart hub store callerUserId j)
      if segs.length == 5 && (method == "GET" || method == "DELETE") then
        return some (← vibePoll hub store workingDir callerUserId segs[4]! (method == "DELETE"))
      return some (jsonErr 405 "Unsupported Mistral login operation")
    if segs.length == 5 && segs[4]? == some "mistral-usage-session" then
      unless effAdmin do return some (jsonErr 403 "Administrator access required")
      if method != "PUT" && method != "DELETE" then return some (jsonErr 405 "Unsupported Mistral usage operation")
      return some (← vibeSession hub store workingDir segs[3]! (method == "DELETE") bodyBytes)
    let reorder := method == "POST" && segs == ["api", "ai", "providers", "reorder"]
    if reorder then
      let .ok reqJv := OrbBin.Json.parseBytes bodyBytes
        | return some (jsonErr 400 "Invalid JSON")
      let ids := ((reqJv.fieldArr? "ids").getD #[]).filterMap JVal.asStr?
      for idx in [0:ids.size] do
        let _ ← execParamStmt store.missionsDb
          "UPDATE ai_providers SET sort_order=?2 WHERE id=?1;" #[ids[idx]!, toString idx]
      legacyAiProvidersJsonMu.atomically do
        let curOrder ← readDataJsonFile workingDir store.rootDir "provider_order.json"
        let mut nextOrder := match curOrder with | .obj _ => curOrder | _ => .obj #[]
        for idx in [0:ids.size] do
          nextOrder := nextOrder.setField ids[idx]! (JVal.nat idx)
        writeDataJsonFile workingDir store.rootDir "provider_order.json" nextOrder
      if let some mgmtKey ← resolveCliProxyMgmtKey? then
        let mgmtBase ← resolveCliProxyBaseUrl
        if AccountVpnSidecar.validManagement mgmtBase then
          let curHps ← loadHydratedProviders store workingDir
          for idx in [0:ids.size] do
            if let some hp := curHps.find? (fun p => p.id == ids[idx]!) then
              let file := accountRoutingFile curHps hp
              if !file.isEmpty then
                discard <| AccountVpnSidecar.setCredentialPriority mgmtBase mgmtKey file ((ids.size - idx) * 10)
      appendProviderAuditLog store callerUserId (if effAdmin then "admin" else "member") "reorder" "" #["sort_order"]
        (formatEpochIso8601Utc (← nowEpoch))

    -- A reorder returns the same account inventory as a fresh list request.
    if reorder || (method == "GET" && segs.length == 3) then
      let nowSec ← nowEpoch
      let hps ← loadHydratedProviders store workingDir
      let uPrefs ← if isLegacyUnscoped then pure #[] else getUserProviderPrefs store callerUserId
      let usernames ← listUsernamesById store
      let sidecarFiles ← fetchSidecarAuthFiles
      let tracked ← match healthTracker? with
        | some t => snapshotActiveHealthCooldowns t nowSec
        | none => pure #[]
      let cooldowns := (← proxyCooldownsRef.get) ++ tracked
      let authHealthRows ← loadProviderAuthHealthRows store
      let usageCached ← hub.mu.atomically (do return (← get).usageEntries)
      let cyberRows := (← OrbCore.Cyber.listAccountAccess store).toOption.getD #[]
      let planManager ← isGooglePlanManager callerUserId
      let mut arr : Array JVal := #[]
      for hp in hps do
        if providerListedFor hp effAdmin callerUserId planManager then
          let uEn? := if isLegacyUnscoped then none else some (isUserProviderEnabled uPrefs hp.id)
          let usageHit? := usageCached.find? (fun u => u.providerId == hp.id)
          let ev ← evaluateProviderHealthEvidence hps hp nowSec cooldowns
            healthTracker? sidecarFiles authHealthRows #[] usageHit? (some hub.legacyClearFence)
          let rejected := (← loginRejected hub hp.id) || ev.loginUnavailable
          let redactDetails := !(effAdmin || providerAddedBy hp callerUserId)
          let statusOverride? := providerStatusOverrideOf ev rejected redactDetails
          let obs? ← match pacingTracker? with
            | some tr => if effAdmin then lookupObservedKeyRpm? tr hp.id else pure none
            | none => pure none
          let row := withCyberAccessField cyberRows hp (withMemberGovernanceFields hp uEn?
            (renderHydratedProviderForCaller hps hp effAdmin callerUserId usernames uEn? obs? rejected statusOverride? planManager))
          arr := arr.push row
      return some (jsonResp 200 (.arr arr))

    -- 5b. `GET /api/ai/providers/usage`
    if method == "GET" && segs == ["api", "ai", "providers", "usage"] then
      let nowSec ← nowEpoch
      let cachedOnly := ((qParam? qMap "cached_only").getD "false") == "true"
      let hps ← loadHydratedProviders store workingDir
      let cached ← hub.mu.atomically (do return (← get).usageEntries)
      let mut entryPairs : Array (String × JVal) := #[]
      for hp in hps do
        if hp.enabled && (hp.hasApiKey || hp.hasOAuth) && providerVisibleTo hp effAdmin callerUserId then
          match cached.find? (fun e => e.providerId == hp.id) with
          | some hit =>
            let rawUsage := decorateCachedUsage hit nowSec
            let projectedUsage :=
              if effAdmin || providerAddedBy hp callerUserId then rawUsage
              else projectMemberProviderUsageJv rawUsage (memberProviderDisplayName hps hp)
            entryPairs := entryPairs.push (hp.id, projectedUsage)
            -- Refresh in background if >= 120s old (skip OpenAI OAuth-only and `cached_only=true`)
            let isCodexOAuthOnly := usageProbeOnDemandOnly hp
            if !cachedOnly && nowSec >= max hit.fetchedSec hit.lastAttemptSec + usageRefreshAfterSecs && !isCodexOAuthOnly then
              refreshProviderUsageAsync hub store workingDir hp
          | none =>
            let isCodexOAuthOnly := usageProbeOnDemandOnly hp
            if !cachedOnly && !isCodexOAuthOnly then
              refreshProviderUsageAsync hub store workingDir hp
      return some (jsonResp 200 (.obj #[
        ("entries", .obj entryPairs),
        ("refresh_after_seconds", JVal.nat usageRefreshAfterSecs.toNat)
      ]))

    -- 5c. `GET /api/ai/providers/types`
    if method == "GET" && segs == ["api", "ai", "providers", "types"] then
      let arr := allProviderTypes.map fun m =>
        JVal.obj #[
          ("id", .str m.id),
          ("name", .str m.name),
          ("uses_oauth", .bool m.usesOAuth),
          ("env_var", match m.envVar? with | some ev => .str ev | none => .null)
        ]
      return some (jsonResp 200 (.arr arr))

    -- 5e. `GET /api/ai/providers/for-backend/:backend_id`
    if method == "GET" && segs.length == 5 && segs[3]? == some "for-backend" then
      let bid := segs[4]!.toLower
      if bid == "claudecode" then
        let hps ← loadHydratedProviders store workingDir
        match hps.find? (fun p =>
            Orb.HarnessCloudSpec.normalizeProviderType p.providerType == "anthropic" &&
            p.enabled && (p.hasApiKey || p.hasOAuth)) with
        | some p =>
          let pName := if effAdmin then p.name else memberProviderDisplayName hps p
          return some (jsonResp 200 (.obj #[
            ("configured", .bool true),
            ("provider_type", .str "anthropic"),
            ("provider_name", .str pName),
            ("api_key", .null),
            ("oauth", .null),
            ("has_credentials", .bool true),
            ("auth_method", .str (if p.hasOAuth then "oauth" else "api_key"))
          ]))
        | none => pure ()
      return some (jsonResp 200 (.obj #[
        ("configured", .bool false),
        ("provider_type", .null),
        ("provider_name", .null),
        ("api_key", .null),
        ("oauth", .null),
        ("has_credentials", .bool false),
        ("auth_method", .null)
      ]))

    -- 5f. CLIProxy Login: `/api/ai/providers/cli-proxy-login[/:id[/callback]]`
    if segs.length >= 4 && segs[3]? == some "cli-proxy-login" then
      let mgmtBase ← resolveCliProxyBaseUrl
      let mgmtKey? ← resolveCliProxyMgmtKey?

      if method == "GET" && segs.length == 4 then
        let avail := mgmtKey?.isSome
        let mut provList : Array JVal := #[
          .obj #[("id", .str "mistral"), ("name", .str "Mistral Vibe")],
          .obj #[("id", .str "anthropic"), ("name", .str "Anthropic (Claude)")],
          .obj #[("id", .str "openai"), ("name", .str "OpenAI (Codex)")],
          .obj #[("id", .str "xai"), ("name", .str "xAI (Grok)")],
          .obj #[("id", .str "kimi"), ("name", .str "Kimi")],
          .obj #[("id", .str "antigravity"), ("name", .str "Antigravity")]
        ]
        if let some mk := mgmtKey? then
          if let .ok (200, _, some cfgJv) ← sendJsonRequest "GET" s!"{mgmtBase}/v0/management/config" (some mk) none #[] 2500 262144 then
            if !((cfgJv.fieldStr? "meta-api-key").getD "").isEmpty then
              provList := provList.push (.obj #[("id", .str "muse-code"), ("name", .str "Muse Code")])
        return some (jsonResp 200 (.obj #[("available", .bool avail), ("providers", .arr provList)]))

      -- Members may start and complete subscription logins for the shared pool (owner decision
      -- 2026-11-14); re-login of an existing account is limited to accounts they added.
      let some mgmtKey := mgmtKey?
        | return some (jsonErr 503 "CLIProxy management key is not configured on Core")

      if method == "POST" && segs.length == 4 then
        let .ok reqJv := OrbBin.Json.parseBytes bodyBytes
          | return some (jsonErr 400 "Invalid JSON")
        let rawProv := (reqJv.fieldStr? "provider").getD ""
        let some (slug, authType, flow) := mapLoginSlug rawProv
          | return some (jsonErr 400 s!"Unsupported CLIProxy login provider `{rawProv}`")
        let targetProvId? := reqJv.fieldStr? "provider_id"
        let hardwareKey := authType == "codex" && (reqJv.fieldBool? "hardware_key").getD false
        let markDaybreak := effAdmin && hardwareKey && (reqJv.fieldBool? "mark_daybreak").getD false
        if let some tid := targetProvId? then
          if !effAdmin then
            let some trow ← getAIProvider? store tid
              | return some (jsonErr 403 "not_account_owner")
            unless !callerUserId.isEmpty && trow.createdByUserId == callerUserId do
              return some (jsonErr 403 "not_account_owner")
            unless providerTypeMatchesAuthType trow.providerType authType do
              return some (jsonErr 400 "provider_type_mismatch")
          else
            let accounts ← loadHydratedProviders store workingDir
            let some thp := accounts.find? (fun p => p.id == tid)
              | return some (jsonErr 404 "provider_not_found")
            unless providerTypeMatchesAuthType thp.providerType authType do
              return some (jsonErr 400 "provider_type_mismatch")
        -- Snapshot only enabled (`!disabled`) auth files before login starts so a previously deleted/disabled
        -- sidecar file re-enabled by CLIProxyAPI is not mistaken for an active sibling account (`PROV11`).
        let beforeFiles := ((← scanCliProxyAuthFiles).filter (fun af => !af.disabled)).map (fun af => (af.fileName, af.fingerprint))
        let mut routedRequest? : Option JVal := none
        let mut routeGeneration : Nat := 0
        if let some account := targetProvId? then
          let .ok route ← AccountVpnRoutes.snapshot store.missionsDb account
            | return some (jsonErr 503 "VPN route storage unavailable")
          routeGeneration := route.generation
          let usesVpn := match route with
            | .vpn _ => true
            | .direct _ => false
          -- Direct reconnects must update the selected credential, preserving account policy.
          if usesVpn || authType == "antigravity" || authType == "codex" then
            let accounts ← loadHydratedProviders store workingDir
            let some hp := accounts.find? (fun p => p.id == account)
              | return some (jsonErr 409 "Selected credential unavailable")
            let file := accountRoutingFile accounts hp
            if authType == "codex" && file.isEmpty then
              return some (jsonResp 409 (.obj #[
                ("code", .str "unlinked_subscription"),
                ("error", .str "The selected OpenAI account has no uniquely linked sign-in file. In Inference, use the connected account under Subscriptions or choose Add subscription account.")]))
            unless providerTypeMatchesAuthType hp.providerType authType && !file.isEmpty &&
                AccountVpnSidecar.validManagement mgmtBase &&
                (effAdmin || (!callerUserId.isEmpty && hp.createdByUserId == callerUserId)) do
              return some (jsonErr 403 "Credential ownership could not be verified")
            let mut request := JVal.obj #[("provider", .str authType), ("name", .str file)]
            if usesVpn then
              let some url := hub.accountRelayUrl?.bind (fun sign => sign hp.providerType hp.id)
                | return some (jsonErr 503 "VPN relay unavailable")
              request := request.setField "proxy_url" (.str url)
            routedRequest? := some request
        let login ← match routedRequest? with
          | some data => sendJsonRequest "POST" s!"{mgmtBase}/v8/management/oauth/auth-url" (some mgmtKey) (some data) #[] 15000 262144
          | none => sendJsonRequest "GET" s!"{mgmtBase}/v0/management/{slug}-auth-url" (some mgmtKey) none #[] 15000 262144
        match login with
        | .ok (code, rawTxt, some uJv) =>
          if 200 ≤ code && code < 300 then
            let rawAuthUrl := (uJv.fieldStr? "url").getD ""
            let stTok := (uJv.fieldStr? "state").getD ""
            if rawAuthUrl.isEmpty || stTok.isEmpty then
              return some (jsonErr 502 "CLIProxy returned incomplete auth URL response")
            let authUrl := if hardwareKey then ensureOAuthPromptLogin rawAuthUrl else rawAuthUrl
            let routedFile? := routedRequest?.bind (fun data => data.fieldStr? "name")
            if routedFile?.isSome && uJv.fieldStr? "target_auth_id" != routedFile? then
              return some (jsonErr 502 "Sidecar did not confirm the requested OAuth credential.")
            let sid ← newUuidV4
            let nowSec ← nowEpoch
            let sess : CliLoginSession := {
              sessionId := sid, providerSlug := slug, authFileType := authType,
              targetProvId? := targetProvId?, routedFile? := routedFile?, routeGeneration := routeGeneration, stateToken := stTok, authUrl := authUrl,
              flow := flow, createdSec := nowSec, beforeFiles := beforeFiles,
              userId := callerUserId,
              hardwareKey := hardwareKey,
              markDaybreak := markDaybreak
            }
            appendProviderAuditLog store callerUserId (if effAdmin then "admin" else "member") "login_start"
              (targetProvId?.getD "")
              (if hardwareKey then #[s!"provider_type:{slug}", "hardware_key"] else #[s!"provider_type:{slug}"])
              (formatEpochIso8601Utc nowSec)
            hub.mu.atomically do
              let st ← get
              let kept := st.loginSessions.filter (fun s => nowSec ≤ s.createdSec + 900)
              set { st with loginSessions := kept.push sess }
            let instr :=
              if hardwareKey then
                "Sign in with your authorized hardware key (YubiKey) in the browser window that opens. If your browser skips the hardware key prompt, open the link in a private window or sign out of ChatGPT first, then paste the callback URL here."
              else if flow == "device" then "Open the authorization URL and complete device verification."
              else "Open the login link in your browser, sign in, and paste the callback URL if prompted."
            return some (jsonResp 200 (.obj #[
              ("session_id", .str sid),
              ("auth_url", .str authUrl),
              ("flow", .str flow),
              ("instructions", .str instr),
              ("hardware_key", .bool hardwareKey)
            ]))
          else if routedRequest?.isNone then
            return some (jsonErr 502 s!"CLIProxy auth-url failed: {rawTxt}")
        | _ => pure ()
        if routedRequest?.isSome then
          return some (jsonErr 502 "The router could not reconnect this account with its saved settings. Check that the sidecar supports targeted OAuth reconnects.")
        return some (jsonErr 502 "Failed reaching CLIProxy management endpoint")

      if segs.length == 5 then
        let sid := segs[4]!
        let nowSec ← nowEpoch
        let sess? ← hub.mu.atomically do
          let st ← get
          return st.loginSessions.find? (fun s => s.sessionId == sid && nowSec ≤ s.createdSec + 900)
        let some sess := sess?
          | return some (jsonErr 404 "Login session not found or expired")
        if !effAdmin && sess.userId != callerUserId then
          return some (jsonErr 404 "Login session not found or expired")

        if method == "DELETE" then
          let path := if sess.routedFile?.isSome then "/v8/management/oauth/session" else "/v0/management/oauth-session"
          let _ ← sendJsonRequest "DELETE" s!"{mgmtBase}{path}?state={urlEncodeComponent sess.stateToken}" (some mgmtKey) none #[] 5000 65536
          hub.mu.atomically do
            let st ← get
            set { st with loginSessions := st.loginSessions.filter (fun s => s.sessionId != sid) }
          return some (jsonResp 200 (.obj #[("status", .str "ok")]))

        if method == "GET" then
          if sess.status == "completed" || sess.status == "failed" then
            return some (loginSessionResponse sess)
          if let some failed ← changedLoginRoute? store sess then return some failed
          -- While not terminal, keep asking the sidecar even mid-completion: it accepts a
          -- callback before it exchanges the code, so only a later `error` reports why a
          -- wrong or expired callback URL will never produce a file. `ok` alone still
          -- never completes: that belongs to `reconcileCliLoginCompletion`'s visibility
          -- check.
          let path := if sess.routedFile?.isSome then "/v8/management/oauth/status" else "/v0/management/get-auth-status"
          match ← sendJsonRequest "GET" s!"{mgmtBase}{path}?state={urlEncodeComponent sess.stateToken}" (some mgmtKey) none #[] 8000 262144 with
          | .ok (200, _, some stJv) =>
            let stStr := ((stJv.fieldStr? "status").getD "wait").toLower
            if stStr == "error" then
              let errMsg := (stJv.fieldStr? "error").getD "Authentication failed"
              return some (loginSessionResponse (← storeLoginSession hub { sess with status := "failed", message? := some errMsg }))
            if let some file := sess.routedFile? then
              if stStr == "ok" && (stJv.fieldStr? "auth_id" != some file || stJv.fieldBool? "adopted" != some true) then
                return some (loginSessionResponse (← storeLoginSession hub
                  { sess with status := "failed", message? := some "Sidecar could not confirm the reconnected credential." }))
            if (sess.routedFile?.isSome || sess.completionStartedSec?.isNone) && stStr != "ok" then
              -- `completing` once a callback was accepted, so the client keeps showing progress.
              return some (loginSessionResponse sess)
          | _ =>
            if sess.routedFile?.isSome || sess.completionStartedSec?.isNone then
              return some (jsonResp 200 (.obj #[("status", .str sess.status), ("auth_url", .str sess.authUrl), ("message", .null)]))
          return some (loginSessionResponse (← reconcileCliLoginCompletion hub store workingDir proxyCooldownsRef healthTracker? sess nowSec))

      if method == "POST" && segs.length == 6 && segs[5]? == some "callback" then
        let sid := segs[4]!
        let nowSec ← nowEpoch
        let sess? ← hub.mu.atomically do
          let st ← get
          return st.loginSessions.find? (fun s => s.sessionId == sid && nowSec ≤ s.createdSec + 900)
        let some sess := sess?
          | return some (jsonErr 404 "Login session not found or expired")
        if !effAdmin && sess.userId != callerUserId then
          return some (jsonErr 404 "Login session not found or expired")
        if sess.status == "completed" || sess.status == "failed" then
          return some (loginSessionResponse sess)
        let .ok reqJv := OrbBin.Json.parseBytes bodyBytes
          | return some (jsonErr 400 "Invalid JSON")
        let rawCb := ((reqJv.fieldStr? "url").getD "").trimAscii.toString
        let cbQ := parseQueryMap rawCb
        let codeParam :=
          (qParam? cbQ "code").getD (
            match rawCb.splitOn "#" with
            | [c, _] => c
            | _ => rawCb)
        let stateParam :=
          (qParam? cbQ "state").getD (
            match rawCb.splitOn "#" with
            | [_, s] => s
            | _ => sess.stateToken)
        if stateParam != sess.stateToken then
          return some (jsonErr 400 "Callback state does not match login session")
        if let some failed ← changedLoginRoute? store sess then return some failed
        let cbPayload : JVal := .obj #[
          ("provider", .str (if sess.routedFile?.isSome then sess.authFileType else sess.providerSlug)),
          ("code", .str codeParam),
          ("state", .str stateParam)
        ]
        let path := if sess.routedFile?.isSome then "/v8/management/oauth/callback" else "/v0/management/oauth-callback"
        match ← sendJsonRequest "POST" s!"{mgmtBase}{path}" (some mgmtKey) (some cbPayload) #[] 15000 262144 with
        | .ok (c, _, _) =>
          -- 409: the sidecar already consumed this state's callback (a repeated submit), so the
          -- sign-in is in progress, not refused; polling reports how it ends.
          let accepted := 200 ≤ c && c < 300
          if accepted || c == 409 then
            let note := if accepted then none else some "Callback already submitted. Checking the sign-in…"
            if sess.routedFile?.isSome || !accepted then
              return some (loginSessionResponse (← storeLoginSession hub
                { sess with status := "completing", message? := note }))
            return some (loginSessionResponse (← reconcileCliLoginCompletion hub store workingDir proxyCooldownsRef healthTracker? sess nowSec))
          return some (loginSessionResponse (← storeLoginSession hub
            { sess with status := "failed", message? := some s!"CLIProxy rejected the callback (HTTP {c})." }))
        | .error e =>
          return some (jsonResp 200 (.obj #[("status", .str "failed"), ("auth_url", .str sess.authUrl), ("message", .str e)]))

    -- 5g. Per-Provider Routes: `/api/ai/providers/:id[/{usage,default,health,reset-usage,antigravity/recheck,auth/methods}]`
    if segs.length >= 4 then
      let rawSeg := segs[3]!
      let pidOrType := (percentDecodeStrict rawSeg).getD rawSeg
      let hps ← loadHydratedProviders store workingDir
      let matchedProv? :=
        (hps.find? (fun p => p.id == pidOrType)).orElse fun _ =>
        hps.find? (fun p => p.providerType.toLower == pidOrType.toLower)

      -- `GET /api/ai/providers/:id`
      if method == "GET" && segs.length == 4 then
        let some hp := matchedProv?
          | return some (jsonErr 404 "Provider not found")
        let planManager ← isGooglePlanManager callerUserId
        if !providerListedFor hp effAdmin callerUserId planManager then
          return some (jsonErr 404 "Provider not found")
        let nowSec ← nowEpoch
        let sidecarFiles ← fetchSidecarAuthFiles
        let tracked ← match healthTracker? with
          | some t => snapshotActiveHealthCooldowns t nowSec
          | none => pure #[]
        let cooldowns := (← proxyCooldownsRef.get) ++ tracked
        let authHealthRows ← loadProviderAuthHealthRows store
        let usageHit? ← hub.mu.atomically (do return (← get).usageEntries.find? (fun u => u.providerId == hp.id))
        let ev ← evaluateProviderHealthEvidence hps hp nowSec cooldowns
          healthTracker? sidecarFiles authHealthRows #[] usageHit? (some hub.legacyClearFence)
        let rejected := (← loginRejected hub hp.id) || ev.loginUnavailable
        let redactDetails := !(effAdmin || providerAddedBy hp callerUserId)
        let statusOverride? := providerStatusOverrideOf ev rejected redactDetails
        let usernames ← listUsernamesById store
        let cyberRows := (← OrbCore.Cyber.listAccountAccess store).toOption.getD #[]
        if effAdmin then
          let obs? ← match pacingTracker? with
            | some tr => lookupObservedKeyRpm? tr hp.id
            | none => pure none
          return some (jsonResp 200 (withCyberAccessField cyberRows hp
            (renderHydratedProviderForCaller hps hp true callerUserId usernames none obs? rejected statusOverride?)))
        else
          let uPrefs ← if isLegacyUnscoped then pure #[] else getUserProviderPrefs store callerUserId
          let uEn? := if isLegacyUnscoped then none else some (isUserProviderEnabled uPrefs hp.id)
          let row := withCyberAccessField cyberRows hp (withMemberGovernanceFields hp uEn?
            (renderHydratedProviderForCaller hps hp false callerUserId usernames uEn? none rejected statusOverride? planManager))
          return some (jsonResp 200 row)

      -- `GET /api/ai/providers/:id/usage`
      if method == "GET" && segs.length == 5 && segs[4]? == some "usage" then
        let some hp := matchedProv?
          | return some (jsonErr 404 "Provider not found")
        if !providerVisibleTo hp effAdmin callerUserId then
          return some (jsonErr 404 "Provider not found")
        let force := ((qParam? qMap "force").getD "false") == "true"
        let cachedOnly := ((qParam? qMap "cached_only").getD "false") == "true"
        let nowSec ← nowEpoch
        let projectUsage (jv : JVal) : JVal :=
          if effAdmin || providerAddedBy hp callerUserId then jv else projectMemberProviderUsageJv jv (memberProviderDisplayName hps hp)
        let hit? ← hub.mu.atomically do
          let st ← get
          return st.usageEntries.find? (fun e => e.providerId == hp.id)
        if !force then
          if let some hit := hit? then
            let isStale := nowSec >= hit.fetchedSec + usageStaleAfterSecs
            let inRetryCooldown := hit.lastAttemptSec > 0 && nowSec < hit.lastAttemptSec + usageRefreshAfterSecs
            if !isStale || cachedOnly || inRetryCooldown then
              if !cachedOnly && nowSec >= max hit.fetchedSec hit.lastAttemptSec + usageRefreshAfterSecs then
                refreshProviderUsageAsync hub store workingDir hp
              return some (jsonResp 200 (projectUsage (decorateCachedUsage hit nowSec)))
        if cachedOnly then
          return some (jsonResp 200 (projectUsage (.obj #[
            ("provider_type", .str hp.providerType),
            ("provider_name", .str hp.name),
            ("account_email", if hp.accountEmail.isEmpty then .null else .str hp.accountEmail),
            ("status", .str "pending"),
            ("cached", .bool false)
          ])))
        let (live, mergedEntry, ts) ← awaitSingleflightUsageRefresh hub store workingDir hp
        let replyPayload :=
          if mergedEntry.lastError?.isSome && mergedEntry.lastSuccessSec?.isSome then
            decorateCachedUsage mergedEntry ts
          else
            live
        return some (jsonResp 200 (projectUsage replyPayload))

      -- `POST /api/ai/providers/:id/default`
      if method == "POST" && segs.length == 5 && segs[4]? == some "default" then
        if !effAdmin then return some (jsonErr 403 "admin_required")
        let some hp := matchedProv?
          | return some (jsonErr 404 "Provider not found")
        writeDataJsonFile workingDir store.rootDir "default_provider.json" (.obj #[("default_provider_id", .str hp.id)])
        return some (jsonResp 200 (renderHydratedProviderJv { hp with isDefault := true }))

      -- `POST /api/ai/providers/:id/health`
      if method == "POST" && segs.length == 5 && segs[4]? == some "health" then
        let some hp := matchedProv?
          | return some (jsonErr 404 "Provider not found")
        if !providerVisibleTo hp effAdmin callerUserId then
          return some (jsonErr 404 "Provider not found")
        if !hp.hasApiKey && !hp.hasOAuth then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "no_credentials"),
            ("message", .str "No credentials configured"),
            ("sample_count", JVal.nat 0),
            ("evidence_source", .str "config")
          ]))
        let nowSec ← nowEpoch
        let tracked ← match healthTracker? with
          | some t => snapshotActiveHealthCooldowns t nowSec
          | none => pure #[]
        let cooldowns := (← proxyCooldownsRef.get) ++ tracked
        let sidecarFiles ← fetchSidecarAuthFiles
        let authHealthRows ← loadProviderAuthHealthRows store
        let outcomeSummaries ← loadAccountOutcomeSummaries store callerUserId effAdmin
        let usageHit? ← hub.mu.atomically (do return (← get).usageEntries.find? (fun u => u.providerId == hp.id))
        let ev ← evaluateProviderHealthEvidence hps hp nowSec cooldowns
          healthTracker? sidecarFiles authHealthRows outcomeSummaries usageHit? (some hub.legacyClearFence)
        let rejected := (← loginRejected hub hp.id) || ev.loginUnavailable
        let canSeeDiagnostics := effAdmin || providerAddedBy hp callerUserId
        if ev.disabledByProvider then
          let msg := if canSeeDiagnostics then ev.disabledMessage else "Provider disabled this account"
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "disabled_by_provider"),
            ("message", .str msg),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", .str "provider")
          ]))
        if !hp.enabled || ev.sidecarDisabled then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "disabled"),
            ("message", .str "Provider is disabled"),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", .str (if ev.sidecarDisabled then "sidecar" else "config"))
          ]))
        if rejected || ev.coreReason? == some "auth_failure" then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str (if rejected then "needs_reauth" else "auth_failed")),
            ("message", .str "Sign in again: the provider rejected this login"),
            ("cooldown_secs_remaining", JVal.uint64 ev.cdRem),
            ("last_failure_reason", ev.lastFailureReasonJv),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", .str (if ev.authRejectedByRequest || ev.coreReason? == some "auth_failure" then "request_evidence" else if ev.sidecarNeedsReauth then "sidecar" else "usage_probe"))
          ]))
        if ev.cdRem > 0 || ev.parkedQuota then
          let stStr := if ev.accountState == "quota_exhausted" then "quota_exhausted" else "cooldown"
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str stStr),
            ("message", .str (if ev.cdRem > 0 then s!"Provider is in cooldown ({formatCooldownDuration ev.cdRem} remaining)" else "Provider quota exhausted")),
            ("cooldown_secs_remaining", JVal.uint64 ev.cdRem),
            ("parked_until", ev.parkedUntilJv),
            ("parked_reason", ev.parkedReasonJv),
            ("parked_source", ev.parkedSourceJv),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", if ev.parkedSourceJv == .str "sidecar" then .str "sidecar" else .str "request_evidence")
          ]))
        if ev.trackerFails > 0 then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "degraded"),
            ("message", .str s!"Recent proxy requests failed ({ev.trackerFails} consecutive)"),
            ("consecutive_failures", JVal.nat ev.trackerFails),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", .str "request_evidence")
          ]))
        if ev.latestOutcomeOk then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool true),
            ("status", .str "connected"),
            ("message", .str "Verified by recent proxy request evidence"),
            ("status_code", JVal.nat (if ev.latestOutcomeHttp > 0 then ev.latestOutcomeHttp else 200)),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", .str "request_evidence")
          ]))
        if ev.latestOutcomeFailedActive then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "degraded"),
            ("message", .str s!"Last proxy request failed ({ev.latestOutcomeStatus})"),
            ("last_failure_reason", .str ev.latestOutcomeStatus),
            ("status_code", JVal.nat ev.latestOutcomeHttp),
            ("sample_count", JVal.nat ev.observedRequests),
            ("evidence_source", .str "request_evidence")
          ]))
        if ev.usageRateLimitedActive then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "degraded"),
            ("message", .str "Provider rate limit or quota exhausted (HTTP 429)"),
            ("last_failure_reason", .str "rate_limited_or_quota"),
            ("status_code", JVal.nat 429),
            ("sample_count", JVal.nat 1),
            ("evidence_source", .str "usage_probe")
          ]))
        if ev.usageErrorActive then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool false),
            ("status", .str "degraded"),
            ("message", .str "Last provider usage probe failed"),
            ("sample_count", JVal.nat 1),
            ("evidence_source", .str "usage_probe")
          ]))
        if ev.usageVerifiedProbe then
          return some (jsonResp 200 (.obj #[
            ("healthy", .bool true),
            ("status", .str "connected"),
            ("message", .str "Verified by provider usage probe"),
            ("sample_count", JVal.nat 1),
            ("evidence_source", .str "usage_probe")
          ]))
        return some (jsonResp 200 (.obj #[
          ("healthy", .null),
          ("status", .str "unverified"),
          ("message", .str "Credentials configured; no proxy request evidence observed yet"),
          ("sample_count", JVal.nat 0),
          ("evidence_source", .str "none")
        ]))

      -- `POST /api/ai/providers/:id/reset-usage`
      if method == "POST" && segs.length == 5 && segs[4]? == some "reset-usage" then
        if !effAdmin then return some (jsonErr 403 "admin_required")
        let some hp := matchedProv?
          | return some (jsonErr 404 "Provider not found")
        return some (jsonResp 501 (.obj #[
          ("ok", .bool false),
          ("error", .str "unsupported"),
          ("message", .str "Vendor usage reset redemption is not implemented; no cooldown, grant, or mission state was changed."),
          ("provider_id", .str hp.id),
          ("reset_redeemed", .bool false),
          ("woken_missions", JVal.nat 0)
        ]))

      -- `POST /api/ai/providers/:id/antigravity/recheck`
      if method == "POST" && segs.length == 6 && segs[4]? == some "antigravity" && segs[5]? == some "recheck" then
        let some hp := matchedProv?
          | return some (jsonErr 404 "Provider not found")
        if !effAdmin && !providerAddedBy hp callerUserId then
          return some (jsonErr 403 "admin_required")
        if hp.providerType.toLower != "antigravity" then
          return some (jsonErr 409 "Provider is not an Antigravity account")
        if !effAdmin && !hp.enabled then
          return some (jsonErr 403 "Provider is disabled")
        if effAdmin then
          let adminKeys := providerHealthKeys hp
          let excludedIds := (hps.filter (fun p => !adminKeys.contains p.id)).map (·.id)
          clearAccountCooldowns healthTracker? proxyCooldownsRef (matchesHealthKey hps hp)
            (explicitKeys := adminKeys)
            (explicitPrefixes := #["cliproxyapi:antigravity:"])
            (excludedIds := excludedIds)
            (maxOutcomeId := 0)
            (clearDisabledByProvider := true)
            (fallbackFence? := some hub.legacyClearFence)
          let maxOutcomeId ← latestProxyOutcomeId store
          advanceClearedOutcomeWatermarks healthTracker? (matchesHealthKey hps hp) adminKeys maxOutcomeId
            (fallbackFence? := some hub.legacyClearFence)
        else
          let ownKeys : Array String :=
            if hp.modelPrefix.isEmpty then #[hp.id] else #[hp.id, hp.modelPrefix]
          clearAccountCooldowns healthTracker? proxyCooldownsRef (fun k => ownKeys.contains k)
            (explicitKeys := ownKeys)
            (maxOutcomeId := 0)
            (clearDisabledByProvider := false)
            (fallbackFence? := some hub.legacyClearFence)
        let (live, mergedEntry, ts) ← awaitSingleflightUsageRefresh hub store workingDir hp
        let replyPayload :=
          if mergedEntry.lastError?.isSome && mergedEntry.lastSuccessSec?.isSome then
            decorateCachedUsage mergedEntry ts
          else
            live
        let projected := if effAdmin || providerAddedBy hp callerUserId then replyPayload else projectMemberProviderUsageJv replyPayload (memberProviderDisplayName hps hp)
        return some (jsonResp 200 projected)

      -- `GET /api/ai/providers/:id/auth/methods`
      if method == "GET" && segs.length == 6 && segs[4]? == some "auth" && segs[5]? == some "methods" then
        let pType := match matchedProv? with | some hp => hp.providerType | none => pidOrType
        let metaInfo := lookupProviderMeta pType
        let mut methods : Array JVal := #[]
        if metaInfo.usesOAuth then
          methods := methods.push (.obj #[("label", .str s!"{metaInfo.name} Subscription (OAuth)"), ("type", .str "oauth")])
        if metaInfo.envVar?.isSome || pType == "custom" then
          methods := methods.push (.obj #[("label", .str "API Key"), ("type", .str "api")])
        return some (jsonResp 200 (.arr methods))

  return none

end OrbCore.ProviderUsageAndLogin
