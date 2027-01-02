/-
  OrbCore.Proxy: Verified `/v1/*` Multi-Provider LLM Proxy, Model-Routing Chain Resolver &
  Bounded Pre-First-Byte Failover Engine (`0 import Lean`, `0 sorryAx`).

  Phase R4-D (`SM-21`): Consolidates proxy commitment, circuit-breaker transitions, proactive
  pacing, and exponential account cooldowns behind one single-owner state machine wired
  authoritatively to `Orb.HarnessCloud.classifyProviderAttempt` / `stepProviderAttemptSlice`
  and `Orb.Kernel.proxyStep` / `breakerStep` / `accountCooldownSecs`.
-/
import Std.Sync.Mutex
import LeanSys.Posix
import Orb.Kernel
import Orb.HarnessCloud
import Orb.HarnessCloudSpec
import Orb.ErrorCode
import OrbBin.Json
import OrbBin.ClaudeControl
import OrbCore.Spec
import OrbCore.Store
import OrbNetLeaf.TlsHttp

namespace OrbCore.Proxy

open LeanSys.Posix
open Orb.HarnessCloud
open OrbBin.Json
open OrbCore.Spec
open OrbCore.Store
open OrbNetLeaf.TlsHttp

structure SidecarCredential where
  provider : String
  file : String
  modelPrefix : String
  deriving Repr, DecidableEq, Inhabited

/-- Single upstream provider target inside a model-routing fallback chain. -/
structure ProviderTarget where
  accountId             : String
  provider              : String
  baseUrl               : String
  apiKey                : String
  modelId               : String
  accountRpmLimit?      : Option UInt32 := none
  accountMaxConcurrency? : Option UInt32 := none
  modelRpmLimit?        : Option UInt32 := none
  modelTpmLimit?        : Option UInt64 := none
  modelMaxConcurrency?  : Option UInt32 := none
  /-- Maximum input context accepted by this target, used before cross-target recovery. -/
  contextLimit            : UInt32 := 128000
  outputLimit             : UInt32 := 32000
  /-- Longest wait for this target's response head. When it passes the attempt ends as
      `upstream_idle_timeout` and the chain moves to its next target. Unset keeps the proxy
      defaults (`StreamLimits`). -/
  firstByteTimeoutMs?     : Option Nat := none
  sidecarCredential? : Option SidecarCredential := none
  /-- Underlying Core provider row IDs that map to this target (including pooled `cliproxyapi:*` targets)
      so per-user `user_provider_prefs` apply to OAuth/sidecar accounts as well as direct API-key accounts. -/
  sourceAccountIds        : Array String := #[]
  /-- Per-source-account sidecar credentials (`(accountId, SidecarCredential)`) so partial per-user
      opt-outs on a pooled `cliproxyapi:*` target can narrow routing strictly to the user-enabled accounts. -/
  sourceCredentials       : Array (String × SidecarCredential) := #[]
  /-- Per-source-account effective concurrency limits (`(accountId, maxConcurrency)`) so pooled
      `cliproxyapi:*` targets sum caps across accounts and restore each account's own cap on opt-out (`SEC-12`). -/
  sourceAccountCaps       : Array (String × UInt32) := #[]
  deriving Repr, DecidableEq, Inhabited

/-- In-memory sliding-window RPM, active in-flight concurrency & learned upstream header state. -/
structure ProxyPacingState where
  accountWindows  : Array (String × Array UInt64) := #[]
  modelWindows    : Array (String × Array UInt64) := #[]
  accountInflight : Array (String × Nat)          := #[]
  modelInflight   : Array (String × Nat)          := #[]
  observedKeyRpm  : Array (String × UInt32)       := #[]
  deriving Inhabited

/-- Mutex-protected runtime pacing tracker shared across concurrent HTTP worker tasks. -/
abbrev ProxyPacingTracker := Std.Mutex ProxyPacingState

def newProxyPacingTracker : IO ProxyPacingTracker :=
  Std.Mutex.new {}

private def modelSlotKey (accountId modelId : String) : String :=
  s!"{accountId}\x00{modelId}"

private def lookupAssoc {α : Type} (xs : Array (String × α)) (k : String) : Option α :=
  (xs.find? (fun (ek, _) => ek == k)).map Prod.snd

private def upsertAssoc {α : Type} (xs : Array (String × α)) (k : String) (v : α) : Array (String × α) :=
  if xs.any (fun (ek, _) => ek == k) then
    xs.map (fun (ek, ev) => if ek == k then (k, v) else (ek, ev))
  else
    xs.push (k, v)

private def pruneWindowMs (stamps : Array UInt64) (nowMs : UInt64) : Array UInt64 :=
  let cutoff : UInt64 := if nowMs > 60000 then nowMs - 60000 else 0
  stamps.filter (fun ts => ts ≥ cutoff)

private def parseBoundedRpmHeader? (raw : String) : Option UInt32 := do
  let n ← raw.trimAscii.toString.toNat?
  if 1 ≤ n && n ≤ 100000 then some n.toUInt32 else none

/-- Extract learned account/key RPM limit from upstream LiteLLM / OpenAI-compatible rate-limit headers.
    Prefers `x-litellm-key-rpm-limit` over generic `x-ratelimit-limit-requests` / `x-ratelimit-limit`. -/
def extractObservedRpmLimit? (hdrs : Array (String × String)) : Option UInt32 := Id.run do
  let mut genericRpm? : Option UInt32 := none
  for (k, v) in hdrs do
    let low := k.trimAscii.toString.toLower
    if low == "x-litellm-key-rpm-limit" then
      if let some lim := parseBoundedRpmHeader? v then
        return some lim
    else if low == "x-ratelimit-limit-requests" || low == "x-ratelimit-limit" then
      if genericRpm?.isNone then
        genericRpm? := parseBoundedRpmHeader? v
  return genericRpm?

/-- Look up the learned upstream `x-litellm-key-rpm-limit` / `x-ratelimit-limit-requests` for `accountId`. -/
def lookupObservedKeyRpm? (tracker : ProxyPacingTracker) (accountId : String) : IO (Option UInt32) :=
  tracker.atomically do
    let st ← get
    return lookupAssoc st.observedKeyRpm accountId

/-- Record upstream response rate-limit headers for `accountId` when present. -/
def recordObservedHeaders (tracker : ProxyPacingTracker) (accountId : String) (hdrs : Array (String × String)) : IO Unit := do
  if let some lim := extractObservedRpmLimit? hdrs then
    tracker.atomically do
      let st ← get
      set { st with observedKeyRpm := upsertAssoc st.observedKeyRpm accountId lim }

private def clampLoadU32 (n : Nat) : UInt32 :=
  if n > 4000000000 then 4000000000 else n.toUInt32

/-- Canonical per-account (or per-pool) pacing bucket key (`SEC-12`).
    Unpinned Antigravity targets share one bucket across all models on the same account/pool
    instead of multiplying the concurrency cap by the number of distinct models. -/
def pacingAccountKey (tgt : ProviderTarget) : String :=
  if tgt.sourceAccountIds.size == 1 then
    let only := tgt.sourceAccountIds[0]!.trimAscii.toString
    if !only.isEmpty then only else tgt.accountId
  else if tgt.sourceAccountIds.size > 1 then
    let sorted := (tgt.sourceAccountIds.filter (!·.trimAscii.isEmpty)).qsort (· < ·)
    if sorted.isEmpty then tgt.accountId
    else "pool:" ++ String.intercalate "," sorted.toList
  else if tgt.accountId.startsWith "cliproxyapi:antigravity:" then
    "cliproxyapi:antigravity"
  else
    tgt.accountId

/-- Atomically check `verifyProviderPacingAdmission` (`OrbCore.Spec`) against live RPM windows and
    active in-flight slots; when admitted (`1`), records the timestamp and increments in-flight counters. -/
def tryAcquireTargetSlot (tracker : ProxyPacingTracker) (tgt : ProviderTarget) (nowMs : UInt64) : IO Bool :=
  tracker.atomically do
    let st ← get
    let acctKey := pacingAccountKey tgt
    let mKey := modelSlotKey acctKey tgt.modelId
    let acctWin := pruneWindowMs ((lookupAssoc st.accountWindows acctKey).getD #[]) nowMs
    let mdlWin := pruneWindowMs ((lookupAssoc st.modelWindows mKey).getD #[]) nowMs
    let acctInf := (lookupAssoc st.accountInflight acctKey).getD 0
    let mdlInf := (lookupAssoc st.modelInflight mKey).getD 0
    let effAcctRpm := (tgt.accountRpmLimit?.orElse (fun _ => lookupAssoc st.observedKeyRpm acctKey)).getD 0
    let effAcctConc := tgt.accountMaxConcurrency?.getD 0
    let effMdlRpm := tgt.modelRpmLimit?.getD 0
    let effMdlConc := tgt.modelMaxConcurrency?.getD 0
    let admitted :=
      verifyProviderPacingAdmission
        effAcctRpm effAcctConc effMdlRpm effMdlConc
        (clampLoadU32 acctWin.size) (clampLoadU32 acctInf)
        (clampLoadU32 mdlWin.size) (clampLoadU32 mdlInf) == 1
    if !admitted then
      set {
        st with
        accountWindows := upsertAssoc st.accountWindows acctKey acctWin
        modelWindows   := upsertAssoc st.modelWindows mKey mdlWin
      }
      return false
    else
      set {
        st with
        accountWindows  := upsertAssoc st.accountWindows acctKey (acctWin.push nowMs)
        modelWindows    := upsertAssoc st.modelWindows mKey (mdlWin.push nowMs)
        accountInflight := upsertAssoc st.accountInflight acctKey (acctInf + 1)
        modelInflight   := upsertAssoc st.modelInflight mKey (mdlInf + 1)
      }
      return true

/-- Release an acquired in-flight slot for `tgt` upon upstream completion or transport error. -/
def releaseTargetSlot (tracker : ProxyPacingTracker) (tgt : ProviderTarget) : IO Unit :=
  tracker.atomically do
    let st ← get
    let acctKey := pacingAccountKey tgt
    let mKey := modelSlotKey acctKey tgt.modelId
    let acctInf := (lookupAssoc st.accountInflight acctKey).getD 0
    let mdlInf := (lookupAssoc st.modelInflight mKey).getD 0
    set {
      st with
      accountInflight := upsertAssoc st.accountInflight acctKey (if acctInf > 0 then acctInf - 1 else 0)
      modelInflight   := upsertAssoc st.modelInflight mKey (if mdlInf > 0 then mdlInf - 1 else 0)
    }

/-- Canonicalize Antigravity proxy model IDs so retired `agy-model*` / `agy-demo*` and base
    `gemini-4-{carbon,argon,neon}` identifiers resolve to CLIProxyAPI's effort-baked IDs.
    A base identifier names no effort and takes `OrbBin.ClaudeControl.defaultModelEffort`. -/
def canonicalAntigravityProxyModelId (raw : String) : String :=
  let m0 := raw.trimAscii.toString
  -- Preserve `orb-vpn-<hash>/` routing prefixes while canonicalizing the underlying model ID,
  -- so VPN-routed Antigravity accounts (which require `orb-vpn-<hash>/<model>-<effort>`)
  -- never send bare `gemini-4-carbon` / `gemini-4-neon` / `gemini-4-argon` to CLIProxyAPI.
  let (vpnPrefix, stripped) :=
    if m0.startsWith "orb-vpn-" then
      match m0.splitOn "/" with
      | p :: rest =>
        if rest.isEmpty then ("", m0)
        else (p ++ "/", String.intercalate "/" rest)
      | _ => ("", m0)
    else ("", m0)
  let m := if stripped.startsWith "antigravity/" then (stripped.drop 12).toString else stripped
  let dflt := OrbBin.ClaudeControl.defaultModelEffort
  let canon? : Option String :=
    if m == "agy-model" || m == "gemini-4-carbon" || m == "gemini-4-carbon-eap" then
      some s!"gemini-4-carbon-{dflt}"
    else if m == "agy-model-high" || m == "gemini-4-carbon-high" then
      some "gemini-4-carbon-high"
    else if m == "agy-model-medium" || m == "gemini-4-carbon-medium" then
      some "gemini-4-carbon-medium"
    else if m == "agy-model-low" || m == "gemini-4-carbon-low" then
      some "gemini-4-carbon-low"
    else if m == "agy-demo" || m == "gemini-4-argon" || m == "gemini-4-argon-eap" then
      some s!"gemini-4-argon-{dflt}"
    else if m == "agy-demo-high" || m == "gemini-4-argon-high" then
      some "gemini-4-argon-high"
    else if m == "agy-demo-medium" || m == "gemini-4-argon-medium" then
      some "gemini-4-argon-medium"
    else if m == "agy-demo-low" || m == "gemini-4-argon-low" then
      some "gemini-4-argon-low"
    else if m == "gemini-4-neon" || m == "gemini-4-neon-eap" then
      some s!"gemini-4-neon-{dflt}"
    else if m == "gemini-4-neon-xhigh" then
      some "gemini-4-neon-xhigh"
    else if m == "gemini-4-neon-high" then
      some "gemini-4-neon-high"
    else if m == "gemini-4-neon-medium" then
      some "gemini-4-neon-medium"
    else if m == "gemini-4-neon-low" then
      some "gemini-4-neon-low"
    else
      none
  match canon? with
  | some c => if vpnPrefix.isEmpty then c else vpnPrefix ++ c
  | none => m0

/-- Rewrite `"model"` in JSON request `body` when `tgt.modelId` is non-empty so fallback targets
    receive their concrete upstream model identifier (canonicalizing Antigravity Carbon/Argon IDs). -/
def rewriteTargetModelBody (tgt : ProviderTarget) (relPath : String) (body : ByteArray) : ByteArray :=
  let isAg := tgt.provider == "antigravity" || tgt.provider.startsWith "antigravity:"
  let miniMaxChat := tgt.provider == "minimax" && relPath.endsWith "/chat/completions"
  let rewriteModel := !tgt.modelId.isEmpty || isAg
  if !rewriteModel && !miniMaxChat then body
  else
    match String.fromUTF8? body with
    | none => body
    | some raw =>
      match OrbBin.Json.parse raw with
      | .ok obj@(.obj _) =>
        let chosen := if !tgt.modelId.isEmpty then tgt.modelId else (obj.fieldStr? "model").getD ""
        let effMdl := if isAg then canonicalAntigravityProxyModelId chosen else chosen
        -- Both compaction and strip_thinking can request "none" before routing.
        -- M4 requires adaptive thinking (2013). Let it use its default without
        -- changing tool_choice or the request used for another fallback target.
        let omitNone := miniMaxChat && effMdl.toLower == "minimax-m4" &&
          obj.fieldStr? "reasoning_effort" == some "none"
        let obj := if omitNone then obj.removeField "reasoning_effort" else obj
        if rewriteModel && !effMdl.isEmpty then (renderCompact (obj.setField "model" (.str effMdl))).toUTF8
        else if omitNone then (renderCompact obj).toUTF8
        else body
      | _ => body

/-- When a routing chain has `stripThinking = true` (e.g. `builtin/assistant`),
    inject `"reasoning_effort": "none"` into `/v1/chat/completions` payloads
    unless the caller already specified `reasoning_effort`. -/
def applyStripThinkingToChatBody (stripThinking : Bool) (relPath : String) (body : ByteArray) : ByteArray :=
  if !stripThinking || !relPath.endsWith "/chat/completions" then body
  else
    match String.fromUTF8? body with
    | none => body
    | some raw =>
      match OrbBin.Json.parse raw with
      | .ok obj@(.obj _) =>
        match obj.field? "reasoning_effort" with
        | none | some .null => (renderCompact (obj.setField "reasoning_effort" (.str "none"))).toUTF8
        | some _ => body
      | _ => body

/-- True when a `/v1/chat/completions` JSON payload is an OpenCode auto-compaction
    summary prompt (initial checkpoint or template-retry turn). -/
def isOpenCodeCompactionChatRequest (obj : JVal) : Bool :=
  match obj.fieldArr? "messages" with
  | none => false
  | some msgs =>
    match msgs.back? with
    | none => false
    | some lastMsg =>
      if (lastMsg.fieldStr? "role").getD "" != "user" then false
      else
        let text : String :=
          match lastMsg.field? "content" with
          | some (.str s) => s
          | some (.arr parts) =>
            String.intercalate "\n" (parts.toList.filterMap fun p => p.fieldStr? "text")
          | _ => ""
        let has (needle : String) : Bool := (text.splitOn needle).length > 1
        let isTemplatePrompt :=
          (has "You MUST summarize the conversation above into a structured summary" ||
           has "Update the existing checkpoint in the conversation above into one consolidated summary.") &&
          has "Do not continue the task or call tools."
        let isRetryPrompt :=
          has "The previous response did not fill in the required summary template." &&
          has "Do not call tools."
        isTemplatePrompt || isRetryPrompt

/-- On OpenCode compaction requests to `/v1/chat/completions`, inject `"tool_choice": "none"`
    (when `tools` are present and `tool_choice` is omitted) and `"reasoning_effort": "none"`
    (when omitted) so tool/reasoning-capable models cannot drop the summary text while keeping
    the `tools` prefix intact for KV-cache reuse. -/
def applyCompactionGuardsToChatBody (relPath : String) (body : ByteArray) : ByteArray :=
  if !relPath.endsWith "/chat/completions" then body
  else
    match String.fromUTF8? body with
    | none => body
    | some raw =>
      if (raw.splitOn "Do not continue the task or call tools.").length ≤ 1 &&
         (raw.splitOn "The previous response did not fill in the required summary template.").length ≤ 1 then
        body
      else
        match OrbBin.Json.parse raw with
        | .ok obj@(.obj _) =>
          if !isOpenCodeCompactionChatRequest obj then body
          else
            let obj := match obj.field? "reasoning_effort" with
              | none | some .null => obj.setField "reasoning_effort" (.str "none")
              | some _ => obj
            let hasTools := match obj.fieldArr? "tools" with
              | some ts => !ts.isEmpty
              | none => false
            let obj :=
              if hasTools then
                match obj.field? "tool_choice" with
                | none | some .null => obj.setField "tool_choice" (.str "none")
                | some _ => obj
              else obj
            (renderCompact obj).toUTF8
        | _ => body

/-- Model-routing chain configuration (`/api/model-routing/chains`). -/
structure RoutingChain where
  id            : String
  name          : String
  targets       : Array ProviderTarget
  stripThinking : Bool := false
  isDefault     : Bool := false
  deriving Repr, DecidableEq

/-- Hands decoded body bytes to the client; `false` means the client went away.
    An empty piece is a liveness check and must not be written. -/
abbrev BodyEmit := ByteArray → IO Bool

/-- Relays an upstream body through `BodyEmit` and returns a bounded copy of it for
    usage accounting along with whether the body completed normally. -/
abbrev BodyPump := BodyEmit → IO (ByteArray × Bool)

/-- Identity and response headers of the attempt whose body is being relayed. -/
structure StreamSource where
  target : ProviderTarget
  headers : Array (String × String)

/-- Upstream proxy attempt outcome. -/
structure ProxyOutcome where
  status             : Nat
  contentType        : String := "application/json"
  headers            : Array (String × String)
  body               : ByteArray
  selectedAccount    : String
  attemptsUsed       : Nat
  exhaustionClass    : String := ""
  firstByteCommitted : Bool := false
  pinnedAccountId    : UInt32 := 0
  verdictCode        : UInt8 := 0
  /-- The upstream's own request identifier for the answer returned here (`upstreamRequestId`),
      kept so a slow or failed request can be reported to the provider. -/
  upstreamRequestId  : String := ""
  /-- Set for a committed 2xx streamed reply: `body` is empty and the pump relays it. -/
  stream?            : Option BodyPump := none
  /-- Mutable metadata updated if recovery opens a different target after headers are sent. -/
  streamSourceRef? : Option (IO.Ref StreamSource) := none
  streamAttemptsRef?       : Option (IO.Ref Nat) := none
  deriving Inhabited

/-- Why a routing-chain target is temporarily unavailable. -/
inductive CooldownReason where
  | rateLimit
  | usageLimit
  | authFailure
  | overloaded
  | serverError
  deriving Repr, DecidableEq, Inhabited

/-- A per-account cooldown recorded after an upstream failure. -/
structure AccountCooldown where
  accountId  : String
  untilEpoch : UInt64
  reason     : CooldownReason
  label      : String := ""
  deriving Repr, DecidableEq, Inhabited

/-- Cooldown-derived HTTP response (kept independent of `OrbCore.Control`). -/
structure ProxyHttpReply where
  status  : Nat
  headers : Array (String × String)
  body    : String
  deriving Repr, Inhabited

/-- Upper bound for an announced retry delay. Long enough to reflect a real
    quota cooldown instead of making clients re-poll every minute, but short
    enough that a weekly limit still gets re-checked periodically. -/
abbrev maxCooldownRetryAfterSecs : UInt64 := Orb.HarnessCloudSpec.maxCooldownRetryAfterSecs

/-- Longest cooldown a transient refusal (rate limit, overload, server error) may
    impose, whatever `Retry-After` announces. On 18 Nov a few dozen 429s among
    four thousand successful requests on one subscription parked the account for
    up to an hour each time and stopped every mission on it (R33). Quota
    exhaustion and authentication failures keep the long, announced cooldown. -/
def maxTransientCooldownSecs : UInt64 := 120

/-- The one cooldown policy: transient refusals stay short, quota and
    authentication refusals keep the announced (or computed) delay. -/
def cooldownSecsFor (reason : CooldownReason) (announced computed : UInt64) : UInt64 :=
  let secs := Orb.HarnessCloudSpec.clampRetryAfterSecs (if announced == 0 then computed else announced)
  match reason with
  | .rateLimit | .overloaded | .serverError => min secs maxTransientCooldownSecs
  | .usageLimit | .authFailure => secs

def AccountCooldown.remainingSecs (c : AccountCooldown) (now : UInt64) : UInt64 :=
  let untilSec := (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val
  let nowSec := (Orb.HarnessCloudSpec.normalizeEpochSec now).val
  if untilSec > nowSec then untilSec - nowSec else 0

def activeCooldowns (cooldowns : Array AccountCooldown) (now : UInt64) : Array AccountCooldown :=
  let nowSec := (Orb.HarnessCloudSpec.normalizeEpochSec now).val
  cooldowns.filter (fun c => (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val > nowSec)

def coolingFor (targets : Array ProviderTarget) (cooldowns : Array AccountCooldown) : Array AccountCooldown :=
  cooldowns.filter (fun c => targets.any (fun t => t.accountId == c.accountId))

def eligibleTargets (targets : Array ProviderTarget) (cooldowns : Array AccountCooldown) : Array ProviderTarget :=
  targets.filter (fun t => !cooldowns.any (fun c => c.accountId == t.accountId))

def soonestCooldown? (cooldowns : Array AccountCooldown) : Option AccountCooldown :=
  cooldowns.foldl
    (fun (best : Option AccountCooldown) (c : AccountCooldown) =>
      match best with
      | none => some c
      | some b =>
        if (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val <
           (Orb.HarnessCloudSpec.normalizeEpochSec b.untilEpoch).val then some c else best)
    none

structure ChainPlan where
  eligible : Array ProviderTarget
  cooling  : Array AccountCooldown
  deriving Repr, Inhabited

/-- Spec-aligned failover bound (`verifyProxyFailoverStep`: `chainLen ≤ 16 && attemptIdx < 16`). -/
def maxProxyChainTargets : Nat := 16

/-- Truncate a planned/forwarded candidate chain to the 16-target spec bound. -/
def capProxyTargets (targets : Array ProviderTarget) : Array ProviderTarget :=
  if targets.size ≤ maxProxyChainTargets then targets else targets.extract 0 maxProxyChainTargets

/-- Split a chain into still-usable targets (capped to `maxProxyChainTargets = 16`) and cooling accounts. -/
def planChain (chain : RoutingChain) (cooldowns : Array AccountCooldown) (now : UInt64) : ChainPlan :=
  let active := activeCooldowns cooldowns now
  let cooling := coolingFor chain.targets active
  { eligible := capProxyTargets (eligibleTargets chain.targets cooling), cooling := cooling }

def ChainPlan.retryAfterSecs? (plan : ChainPlan) (now : UInt64) : Option UInt64 :=
  (soonestCooldown? plan.cooling).map (fun c => Orb.HarnessCloudSpec.clampRetryAfterSecs (c.remainingSecs now))

/-- Classify a `ChainPlan`'s dispatch/fail-fast decision via the proved
    `Orb.HarnessCloudSpec.classifyCooldownRetry` (`#2260`). -/
def ChainPlan.retryDecision (plan : ChainPlan) (now : UInt64) :
    Orb.HarnessCloudSpec.CooldownRetryDecision :=
  let soonestRem := (soonestCooldown? plan.cooling).map (fun c => c.remainingSecs now) |>.getD 0
  Orb.HarnessCloudSpec.classifyCooldownRetry plan.eligible.size plan.cooling.size soonestRem

/-- Resolve an explicit account pin against `targets` via the proved
    `Orb.HarnessCloudSpec.resolvePinnedAccount`, never falling back to a sibling when the
    pinned account is deleted or disabled (`52e16ef9a`). -/
def resolvePinnedTarget (pinId providerType : String) (targets : Array ProviderTarget)
    (disabledIds : Array String := #[]) : Option ProviderTarget :=
  let cands := targets.toList.map fun t =>
    ({ accountId := t.accountId
       providerType := t.provider
       enabled := !disabledIds.any (· == t.accountId) } : Orb.HarnessCloudSpec.AccountCandidate)
  match Orb.HarnessCloudSpec.resolvePinnedAccount pinId providerType cands with
  | some chosen => targets.find? (fun t => t.accountId == chosen.accountId)
  | none => none

def ChainPlan.allUsageLimited (plan : ChainPlan) : Bool :=
  !plan.cooling.isEmpty &&
  plan.cooling.foldl (fun acc c => acc && c.reason == .usageLimit) true

def containsSubstring (haystack needle : String) : Bool :=
  (haystack.splitOn needle).length > 1

def quotaHint (body : String) : Bool :=
  let low := body.toLower
  containsSubstring low "usage limit" || containsSubstring low "usage_limit" ||
  containsSubstring low "quota" || containsSubstring low "insufficient_quota" ||
  containsSubstring low "billing" || containsSubstring low "exhausted"

/-- Per-model sidecar cooldown (`503 model_cooldown` / `"cooling down"`), scoped to one model
    rather than the entire shared `cliproxyapi:*` provider account. -/
def modelCooldownHint (body : String) : Bool :=
  let low := body.toLower
  containsSubstring low "model_cooldown" || containsSubstring low "cooling down"

/-- Shared CLIProxyAPI sidecar wildcards (`cliproxyapi` or `cliproxyapi:<provider>`,
    excluding `antigravity` and 3-segment dedicated per-account `fileAccountId` IDs such as
    `cliproxyapi:openai:<sha256>`) serve multiple models under one `accountId`; per-model
    `model_cooldown` must not park the shared wildcard globally for unrelated models. -/
def isSharedCliProxyAccount (accountId : String) : Bool :=
  match accountId.splitOn ":" with
  | ["cliproxyapi"] => true
  | ["cliproxyapi", prov] => !prov.isEmpty && prov != "antigravity"
  | _ => false

def authHint (body : String) : Bool :=
  let low := body.toLower
  containsSubstring low "invalid api key" || containsSubstring low "invalid_api_key" ||
  containsSubstring low "unauthorized" || containsSubstring low "authentication"

def lookupHeader? (headers : Array (String × String)) (name : String) : Option String :=
  let target := name.toLower
  headers.foldl
    (fun (acc : Option String) (kv : String × String) =>
      match acc with
      | some _ => acc
      | none =>
        if kv.1.trimAscii.toString.toLower == target then some kv.2.trimAscii.toString else none)
    none

private def natToSaturatedUInt64 (n : Nat) : UInt64 :=
  if n ≥ 0xFFFFFFFFFFFFFFFF then 0xFFFFFFFFFFFFFFFF else n.toUInt64

/-- Parse a positive integer or decimal `Retry-After` seconds value (rounding fractional seconds up). -/
def parseRetryAfterValue? (raw : String) : Option UInt64 :=
  let s := raw.trimAscii.toString
  if s.isEmpty then none
  else
    match s.toNat? with
    | some n => some (natToSaturatedUInt64 n)
    | none =>
      match s.splitOn "." with
      | [wholeStr, fracStr] =>
        if fracStr.isEmpty || !fracStr.toList.all Char.isDigit then none
        else
          match wholeStr.toNat? with
          | none => none
          | some w =>
            let hasNonZeroFrac := fracStr.toList.any (· != '0')
            some (natToSaturatedUInt64 (w + if hasNonZeroFrac then 1 else 0))
      | _ => none

def retryAfterSecs? (headers : Array (String × String)) : Option UInt64 :=
  match lookupHeader? headers "retry-after" with
  | some v => parseRetryAfterValue? v
  | none => none

private def retryAfterFieldSecs? (jv : JVal) (key : String) : Option UInt64 :=
  match jv.field? key with
  | some (.num raw) | some (.str raw) =>
    match parseRetryAfterValue? raw with
    | some secs => if secs > 0 then some secs else none
    | none => none
  | _ => none

/-- Parse an announced retry delay (seconds) from a JSON error body (`resets_in_seconds`,
    `retry_after_secs`, or `retry_after` under `error` or at top level). -/
def retryAfterBodySecs? (body : String) : Option UInt64 :=
  match OrbBin.Json.parse body with
  | .ok jv =>
    let errObj := jv.fieldOrNull "error"
    let fromObj (o : JVal) : Option UInt64 :=
      (retryAfterFieldSecs? o "resets_in_seconds").orElse
        (fun _ => retryAfterFieldSecs? o "retry_after_secs") |>.orElse
        (fun _ => retryAfterFieldSecs? o "retry_after")
    (fromObj errObj).orElse (fun _ => fromObj jv)
  | .error _ => none

/-- Announced upstream retry delay (seconds), preferring a positive `Retry-After` header
    over JSON body fields (so `Retry-After: 0` falls back to JSON `resets_in_seconds`). -/
def announcedRetryAfterSecs? (headers : Array (String × String)) (body : String) : Option UInt64 :=
  ((retryAfterSecs? headers).filter (· > 0)).orElse (fun _ => retryAfterBodySecs? body)

def defaultCooldownBaseSecs (reason : CooldownReason) : UInt64 :=
  match reason with
  | .usageLimit  => 300
  | .rateLimit   => 15
  | .authFailure => 15
  | .overloaded  => 15
  | .serverError => 15

/-- A head that took at least this long is a slow upstream, not a quick refusal. -/
def lateUpstreamFailureMs : Nat := 60000

/-- A `429` that arrives after a long wait, with no quota or cooldown wording and no announced
    retry time, is the provider's gateway giving up on its own upstream (Infistar answers `429`
    after about five minutes of silence). It says nothing about this account's rate limit, so it is
    scored as a transient server failure: no immediate cooldown, and the chain may fail over. -/
def isLateUpstreamRateLimit (status headMs : Nat) (headers : Array (String × String))
    (body : String) : Bool :=
  status == 429 && headMs ≥ lateUpstreamFailureMs &&
    !quotaHint body && !modelCooldownHint body &&
    (announcedRetryAfterSecs? headers body).isNone

/-- The provider's request identifier from its response headers, bounded and printable. -/
def upstreamRequestId (headers : Array (String × String)) : String :=
  let names := #["x-request-id", "request-id", "x-oneapi-request-id", "openai-request-id",
    "x-amzn-requestid", "cf-ray"]
  match names.findSome? (fun n => (lookupHeader? headers n).filter (!·.trimAscii.toString.isEmpty)) with
  | some v =>
    String.ofList ((v.trimAscii.toString.toList.filter fun c => c.val > 32 && c.val < 127).take 128)
  | none => ""

def defaultCooldownSecs (reason : CooldownReason) : UInt64 :=
  Orb.Kernel.accountCooldownSecs (defaultCooldownBaseSecs reason) maxCooldownRetryAfterSecs 1

def exponentialCooldownSecs (reason : CooldownReason) (consecutive : UInt32 := 1) : UInt64 :=
  Orb.Kernel.accountCooldownSecs (defaultCooldownBaseSecs reason) maxCooldownRetryAfterSecs consecutive

/-- An account-ban answer: the provider itself disabled this login. Google Antigravity answers
    `403 PERMISSION_DENIED` with reason `TOS_VIOLATION`; equivalent account-ban messages are
    matched so they do not become a retryable `permission` failure. -/
def providerDisabledHint (body : String) : Bool :=
  let low := body.toLower
  containsSubstring low "tos_violation" ||
  containsSubstring low "account_disabled" ||
  containsSubstring low "account has been disabled" ||
  containsSubstring low "account was disabled" ||
  containsSubstring low "account is disabled" ||
  containsSubstring low "account_deactivated" ||
  containsSubstring low "account has been suspended" ||
  containsSubstring low "account suspended" ||
  containsSubstring low "account has been banned" ||
  containsSubstring low "account banned" ||
  containsSubstring low "account_terminated" ||
  containsSubstring low "violation of terms" ||
  containsSubstring low "violation of our terms"

/-- A `403` saying the login's subscription does not cover this product. Kimi answers
    `403 permission_denied_error` "Your current subscription does not have access to Kimi Code
    right now. Upgrade your plan …" for a login without an active Kimi Code plan. Retrying or
    re-authenticating does not help, so the account is parked like a provider disable, with the
    provider's message, until an operator clears it or signs in again. -/
def subscriptionAccessHint (body : String) : Bool :=
  let low := body.toLower
  containsSubstring low "subscription does not have access" ||
  containsSubstring low "subscription doesn't have access" ||
  containsSubstring low "subscription does not include" ||
  containsSubstring low "no active subscription" ||
  containsSubstring low "subscription is not active" ||
  containsSubstring low "subscription is inactive" ||
  containsSubstring low "subscription has expired"

/-- A `403` that refuses the account as a whole: banned/disabled, or no subscription for this product. -/
def providerAccountRefusedHint (body : String) : Bool :=
  providerDisabledHint body || subscriptionAccessHint body

/-- True when `disabledMessage` comes from an inactive subscription / missing plan
    (`subscriptionAccessHint` or `"Kimi Code subscription inactive"`), never a terminal
    provider/TOS ban (`providerDisabledHint`). Such an account automatically returns to
    routing once a proxy request or usage read succeeds again. -/
def isSubscriptionAccessParkMessage (msg : String) : Bool :=
  !providerDisabledHint msg &&
  (subscriptionAccessHint msg || msg.trimAscii.toString == "Kimi Code subscription inactive")

/-- Provider-supplied explanation for a terminal account disable, when the response carries one. -/
def providerDisabledMessage? (status : Nat) (body : String) : Option String :=
  if status != 403 || !providerAccountRefusedHint body then none
  else
    let fallback := "Provider disabled this account"
    match OrbBin.Json.parse body with
    | .ok jv =>
      let err := jv.fieldOrNull "error"
      let msg := (err.fieldStr? "message").orElse (fun _ => jv.fieldStr? "message") |>.getD ""
      some (if msg.trimAscii.toString.isEmpty then fallback else msg.trimAscii.toString)
    | .error _ =>
      let raw := body.trimAscii.toString
      some (if raw.isEmpty then fallback else raw)

/-- Map an upstream HTTP status + response body to `Orb.HarnessCloud.classifyProviderAttempt` /
    `Orb.Kernel.breakerStep` failure reason code (`0..6`):
    `0 = ok_fresh`, `1 = rate_limit_429`, `2 = quota_exhausted`, `3 = payment_required_402`,
    `4 = transient_502_stall`, `5 = auth_401_403`, `6 = disabled_by_provider`. -/
def providerFailureReasonCode (status : Nat) (body : String) : UInt8 :=
  if status ≥ 200 && status < 300 then 0
  else if status == 429 then
    if quotaHint body || modelCooldownHint body then 2 else 1
  else if status == 402 then 3
  else if status == 401 then 5
  else if status == 403 then
    if providerAccountRefusedHint body then 6
    else if authHint body then 5 else 0
  else if status == 503 && (modelCooldownHint body || quotaHint body) then 2
  else if status ≥ 500 && status < 600 then 4
  else 0

def cooldownReasonFor (status : Nat) (body : String) : Option CooldownReason :=
  let code := providerFailureReasonCode status body
  if code == 2 || code == 3 then some .usageLimit
  else if code == 1 then some .rateLimit
  else if code == 5 then some .authFailure
  else if code == 4 then
    if status == 529 || status == 503 then some .overloaded else some .serverError
  else none

/-- Authoritative circuit-breaker & exponential cooldown evaluation via `Orb.Kernel.breakerStep`
    + `Orb.Kernel.accountCooldownSecs`. When `transientThreshold > 0` and `status` is a `5xx`
    transient failure (`reason == 4`) with `transientStreak < transientThreshold`, `breakerStep`
    returns `0` (`applyCooldown == 0`) so transient blips do not prematurely cool down the account. -/
def cooldownForOutcomeWithBreaker
    (out : ProxyOutcome)
    (now : UInt64)
    (consecutive : UInt32 := 1)
    (transientStreak : UInt32 := 1)
    (transientThreshold : UInt32 := 1) : Option AccountCooldown :=
  let body := (String.fromUTF8? out.body).getD ""
  if out.selectedAccount.isEmpty ||
      (isSharedCliProxyAccount out.selectedAccount &&
       (out.status == 503 || out.status == 429) && modelCooldownHint body) then none
  else
    let failCode := providerFailureReasonCode out.status body
    if failCode == 0 then none
    else
      let breakerWord := Orb.Kernel.breakerStep failCode transientStreak transientThreshold
      let applyCooldown := ((breakerWord >>> 16) &&& 0xFF) == 1
      if !applyCooldown then none
      else
        match cooldownReasonFor out.status body with
        | none => none
        | some reason =>
          let announced := (announcedRetryAfterSecs? out.headers body).getD 0
          let secs := cooldownSecsFor reason announced (exponentialCooldownSecs reason consecutive)
          some { accountId := out.selectedAccount, untilEpoch := now + secs, reason := reason, label := "" }

/-- Record the failed selected account's cooldown after a proxy outcome. -/
def cooldownForOutcome (out : ProxyOutcome) (now : UInt64) : Option AccountCooldown :=
  cooldownForOutcomeWithBreaker out now 1 1 2

/-! ### Unified Generation-Fenced `ProviderHealthTracker` (`SM-21`) -/

/-- Stable non-zero 32-bit candidate account slot hash (`≥ 1`) for `stepProviderAttemptSlice`. -/
def accountSlotId (accountId : String) : UInt32 := Id.run do
  let bytes := accountId.toUTF8
  let mut h : UInt32 := 2166136261
  for i in [0:bytes.size] do
    let b := bytes.get! i
    h := (h ^^^ b.toUInt32) * 16777619
  return if h == 0 then 1 else h

/-- Per-account circuit-breaker, streak, parking & exponential cooldown state owned by `ProviderHealthTracker`.
    `disabledByProvider` is terminal: it survives cooldown expiry and is cleared only by an operator
    health-clear or a completed sign-in. `disabledMessage` is the provider's own explanation, if any. -/
structure AccountHealthRecord where
  accountId           : String
  slotId              : UInt32
  transientStreak     : UInt32 := 0
  consecutiveTrips    : UInt32 := 0
  parkedQuota         : Bool   := false
  poisonedSub         : Bool   := false
  cooldown?           : Option AccountCooldown := none
  lastVerdictCode     : UInt8  := 0
  disabledByProvider  : Bool   := false
  disabledMessage     : String := ""
  clearedAtSeq        : UInt64 := 0
  authClearedAtSeq    : UInt64 := 0
  banClearedAtSeq     : UInt64 := 0
  clearedOutcomeId    : Nat    := 0
  deriving Repr, DecidableEq, Inhabited

/-- Scope checked against clear/reconnect fence events:
    - `.cooldown`: transient cooldowns, streaks, and stream cuts
    - `.auth`: HTTP 401 auth rejections, `provider_auth_health`, and `proxy_outcomes` watermarks
    - `.ban`: terminal `403 TOS_VIOLATION` (`disabledByProvider`) bans -/
inductive ClearFenceScope where
  | cooldown
  | auth
  | ban
  deriving Repr, DecidableEq, Inhabited

/-- Recorded clear/reconnect fence event used to prevent pre-clear in-flight requests from
    resurrecting cleared cooldowns, streaks, bans, or auth-rejection evidence. -/
structure ClearFenceEvent where
  seq         : UInt64
  exactKeys   : Array String := #[]
  prefixes    : Array String := #[]
  excludedIds : Array String := #[]
  fencesAuth  : Bool := true
  fencesBans  : Bool := true
  deriving Repr, Inhabited

/-- Fallback fence state used when `CoreAppState.healthTracker? = none` (legacy cooldown-ref mode). -/
structure LegacyClearFenceState where
  clearSeq        : UInt64 := 0
  events          : Array ClearFenceEvent := #[]
  clearedOutcomes : Array (String × Nat) := #[]
  deriving Repr, Inhabited

/-- Single-owner provider health, circuit-breaker, route-generation, and pacing state (`SM-21`). -/
structure ProviderHealthState where
  routeGeneration    : UInt64 := 1
  transientThreshold : UInt32 := 2
  accounts           : Array AccountHealthRecord := #[]
  clearSeq           : UInt64 := 0
  /-- Bounded history of clear/reconnect fence events for in-flight requests. -/
  clearEvents        : Array ClearFenceEvent := #[]
  deriving Repr, Inhabited

/-- Unified single-owner runtime tracker consolidating `proxy.rs` commitment, `provider_health.rs`
    transient streaks / circuit-breaker trips, and `account_limits.rs` pacing & cooldowns (`SM-21`). -/
structure ProviderHealthTracker where
  pacing : ProxyPacingTracker
  health : Std.Mutex ProviderHealthState

def newProviderHealthTracker
    (routeGeneration : UInt64 := 1)
    (transientThreshold : UInt32 := 2) : IO ProviderHealthTracker := do
  let pacing ← newProxyPacingTracker
  let effGen : UInt64 := if routeGeneration == 0 then 1 else routeGeneration
  let health ← Std.Mutex.new { routeGeneration := effGen, transientThreshold := transientThreshold }
  return { pacing := pacing, health := health }

private def lookupAccountHealth (xs : Array AccountHealthRecord) (accountId : String) : AccountHealthRecord :=
  match xs.find? (fun r => r.accountId == accountId) with
  | some r => r
  | none => { accountId := accountId, slotId := accountSlotId accountId }

private def upsertAccountHealth (xs : Array AccountHealthRecord) (rec : AccountHealthRecord) : Array AccountHealthRecord :=
  if xs.any (fun r => r.accountId == rec.accountId) then
    xs.map (fun r => if r.accountId == rec.accountId then rec else r)
  else
    xs.push rec

/-- Read current `routeGeneration` from `ProviderHealthTracker`. -/
def currentRouteGeneration (tracker : ProviderHealthTracker) : IO UInt64 :=
  tracker.health.atomically do
    return (← get).routeGeneration

/-- Advance `routeGeneration` monotonically (`+ 1`) so in-flight attempts carrying an older
    `attemptGeneration` fail closed (`0 = rejectStaleOrPin`) without mutating cooldowns or streaks. -/
def bumpRouteGeneration (tracker : ProviderHealthTracker) : IO UInt64 :=
  tracker.health.atomically do
    let st ← get
    let nextGen := if st.routeGeneration < 0xFFFFFFFFFFFFFFFF then st.routeGeneration + 1 else st.routeGeneration
    set { st with routeGeneration := nextGen }
    return nextGen

/-- Inspect per-account health record (`transientStreak`, `consecutiveTrips`, `cooldown?`, `parkedQuota`). -/
def lookupAccountHealthRecord (tracker : ProviderHealthTracker) (accountId : String) : IO AccountHealthRecord :=
  tracker.health.atomically do
    let st ← get
    return lookupAccountHealth st.accounts accountId

/-- Snapshot all active cooldowns (`normalizeEpochSec untilEpoch > normalizeEpochSec nowEpoch`)
    currently enforced by `ProviderHealthTracker`, lazy-expiring elapsed cooldown windows so
    recovered accounts become eligible again automatically (`#2148`). -/
def snapshotActiveHealthCooldowns (tracker : ProviderHealthTracker) (nowEpoch : UInt64) : IO (Array AccountCooldown) :=
  let nowSec := (Orb.HarnessCloudSpec.normalizeEpochSec nowEpoch).val
  tracker.health.atomically do
    let st ← get
    let mut updated : Array AccountHealthRecord := Array.mkEmpty st.accounts.size
    let mut active : Array AccountCooldown := #[]
    for rec in st.accounts do
      match rec.cooldown? with
      | some c =>
        let untilSec := (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val
        if untilSec > nowSec then
          let normC := { c with untilEpoch := untilSec }
          updated := updated.push { rec with cooldown? := some normC }
          active := active.push normC
        else
          updated := updated.push { rec with cooldown? := none, parkedQuota := false, poisonedSub := false }
      | none =>
        updated := updated.push rec
    set { st with accounts := updated }
    return active

/-- Accounts the provider itself disabled. These are terminal: unlike cooldowns they never expire
    on their own, so every routing decision must exclude them until `clearAccountCooldowns` runs. -/
def snapshotDisabledHealthAccountIds (tracker : ProviderHealthTracker) : IO (Array String) :=
  tracker.health.atomically do
    let st ← get
    return st.accounts.filterMap (fun r => if r.disabledByProvider then some r.accountId else none)

/-- Read current `clearSeq` from `ProviderHealthTracker`. -/
def currentClearSeq (tracker : ProviderHealthTracker) : IO UInt64 :=
  tracker.health.atomically do
    return (← get).clearSeq

/-- Read current `clearSeq` from a legacy fallback clear fence (`healthTracker? = none`). -/
def currentLegacyClearSeq (fence : Std.Mutex LegacyClearFenceState) : IO UInt64 :=
  fence.atomically do
    return (← get).clearSeq

private def isHex64 (s : String) : Bool :=
  s.length == 64 && s.toList.all (fun c => ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f'))

private def clearEventMatchesAccount
    (ev : ClearFenceEvent) (accountId : String) (seq : UInt64) (scope : ClearFenceScope := .cooldown) : Bool :=
  let scopeAllowed :=
    match scope with
    | .cooldown => true
    | .auth => ev.fencesAuth
    | .ban => ev.fencesBans
  ev.seq > seq &&
  scopeAllowed &&
  (ev.exactKeys.contains accountId ||
    (!ev.excludedIds.contains accountId &&
      ev.prefixes.any (fun p =>
        accountId.startsWith p && !isHex64 (accountId.drop p.length).toString)))

private def accountClearedSincePure
    (hst : ProviderHealthState) (accountId : String) (seq : UInt64) (scope : ClearFenceScope := .cooldown) : Bool :=
  let rec0 := lookupAccountHealth hst.accounts accountId
  let recSeq :=
    match scope with
    | .cooldown => rec0.clearedAtSeq
    | .auth => rec0.authClearedAtSeq
    | .ban => rec0.banClearedAtSeq
  if recSeq > seq then
    true
  else
    hst.clearEvents.any (fun ev => clearEventMatchesAccount ev accountId seq scope)

/-- Whether `accountId` was cleared (directly or via matching non-excluded prefix) after `seq`
    for `scope` (`.cooldown`, `.auth`, or `.ban`). -/
def accountClearedSince
    (tracker : ProviderHealthTracker) (accountId : String) (seq : UInt64)
    (scope : ClearFenceScope := .cooldown) : IO Bool :=
  tracker.health.atomically do
    return accountClearedSincePure (← get) accountId seq scope

/-- Legacy fallback equivalent of `accountClearedSince` when `healthTracker? = none`. -/
def legacyAccountClearedSince
    (fence : Std.Mutex LegacyClearFenceState) (accountId : String) (seq : UInt64)
    (scope : ClearFenceScope := .cooldown) : IO Bool :=
  fence.atomically do
    return (← get).events.any (fun ev => clearEventMatchesAccount ev accountId seq scope)

/-- If `accountId` was cleared by an auth/outcome-authorized clear or reconnect after `attemptClearSeq`,
    advance its `clearedOutcomeId` watermark to at least `outcomeId` so a pre-clear failure
    written to `proxy_outcomes` after the clear cannot resurrect degraded health. -/
def advanceClearedOutcomeIfFenced
    (tracker : ProviderHealthTracker) (accountId : String) (attemptClearSeq : UInt64) (outcomeId : Nat) : IO Unit :=
  if accountId.isEmpty || outcomeId == 0 then pure ()
  else
    tracker.health.atomically do
      let hst ← get
      if accountClearedSincePure hst accountId attemptClearSeq .auth then
        let rec0 := lookupAccountHealth hst.accounts accountId
        let rec1 := { rec0 with clearedOutcomeId := max rec0.clearedOutcomeId outcomeId }
        set { hst with accounts := upsertAccountHealth hst.accounts rec1 }

private def upsertClearedOutcomePair (xs : Array (String × Nat)) (k : String) (oid : Nat) : Array (String × Nat) :=
  if xs.any (fun p => p.1 == k) then
    xs.map (fun p => if p.1 == k then (k, max p.2 oid) else p)
  else
    xs.push (k, oid)

/-- Legacy fallback equivalent of `advanceClearedOutcomeIfFenced` when `healthTracker? = none`. -/
def advanceLegacyClearedOutcomeIfFenced
    (fence : Std.Mutex LegacyClearFenceState) (accountId : String) (attemptClearSeq : UInt64) (outcomeId : Nat) : IO Unit :=
  if accountId.isEmpty || outcomeId == 0 then pure ()
  else
    fence.atomically do
      let st ← get
      if st.events.any (fun ev => clearEventMatchesAccount ev accountId attemptClearSeq .auth) then
        set { st with clearedOutcomes := upsertClearedOutcomePair st.clearedOutcomes accountId outcomeId }

/-- Read the highest `clearedOutcomeId` watermark in `LegacyClearFenceState` matching `pick`. -/
def lookupLegacyClearedOutcomeId
    (fence : Std.Mutex LegacyClearFenceState) (pick : String → Bool) : IO Nat :=
  fence.atomically do
    let st ← get
    return st.clearedOutcomes.foldl (fun acc (k, oid) => if pick k then max acc oid else acc) 0

/-- Atomically check the legacy clear fence and update `proxyCooldownsRef` under the same
    `LegacyClearFenceState` mutex used by `clearAccountCooldowns`, eliminating TOCTOU races
    when `healthTracker? = none`. -/
def applyLegacyCooldownIfNotFenced
    (fence? : Option (Std.Mutex LegacyClearFenceState))
    (cooldownsRef : IO.Ref (Array AccountCooldown))
    (accountId : String)
    (attemptClearSeq? : Option UInt64)
    (scope : ClearFenceScope)
    (nowEpoch : UInt64)
    (newCooldown? : Option AccountCooldown) : IO Unit :=
  let updateRef (fenced : Bool) : IO Unit :=
    cooldownsRef.modify fun cooldowns =>
      let stillActive := activeCooldowns cooldowns nowEpoch
      let withoutSelected := stillActive.filter (fun c => c.accountId != accountId)
      if fenced then withoutSelected
      else match newCooldown? with
        | some c => withoutSelected.push c
        | none => withoutSelected
  match fence?, attemptClearSeq? with
  | some fence, some s =>
    fence.atomically do
      let st ← get
      let fenced :=
        if accountId.isEmpty then false
        else st.events.any (fun ev => clearEventMatchesAccount ev accountId s scope)
      updateRef fenced
  | _, _ => updateRef false

/-- Advance `clearedOutcomeId` watermarks AFTER `clearAccountCooldowns` has already bumped `clearSeq`
    and `latestProxyOutcomeId` has been sampled (Dekker-linearizable order: clear bumps `clearSeq`
    first, then samples `MAX(id)`, then advances watermarks; proxy inserts `proxy_outcomes` first,
    then checks `clearSeq`). -/
def advanceClearedOutcomeWatermarks
    (tracker? : Option ProviderHealthTracker)
    (pick : String → Bool)
    (explicitKeys : Array String := #[])
    (maxOutcomeId : Nat)
    (fallbackFence? : Option (Std.Mutex LegacyClearFenceState) := none) : IO Unit :=
  if maxOutcomeId == 0 then pure ()
  else
    match tracker? with
    | some tracker =>
      tracker.health.atomically do
        let st ← get
        let mut nextAccounts := st.accounts.map fun r =>
          if pick r.accountId || explicitKeys.contains r.accountId then
            { r with clearedOutcomeId := max r.clearedOutcomeId maxOutcomeId }
          else r
        for k in explicitKeys do
          let ck := k.trimAscii.toString
          if !ck.isEmpty && !nextAccounts.any (fun r => r.accountId == ck) then
            nextAccounts := nextAccounts.push {
              accountId := ck
              slotId := accountSlotId ck
              clearedAtSeq := st.clearSeq
              authClearedAtSeq := st.clearSeq
              clearedOutcomeId := maxOutcomeId
            }
        set { st with accounts := nextAccounts }
    | none =>
      match fallbackFence? with
      | some fence =>
        fence.atomically do
          let st ← get
          let mut nextPairs := st.clearedOutcomes.map fun (k, oid) =>
            if pick k || explicitKeys.contains k then (k, max oid maxOutcomeId) else (k, oid)
          for k in explicitKeys do
            let ck := k.trimAscii.toString
            if !ck.isEmpty then
              nextPairs := upsertClearedOutcomePair nextPairs ck maxOutcomeId
          set { st with clearedOutcomes := nextPairs }
      | none => pure ()

/-- Snapshot every `AccountHealthRecord` in `ProviderHealthTracker` matching `pick`
    (including uncooled records carrying transient streaks, trips, or clear watermarks). -/
def snapshotMatchingHealthRecords (tracker : ProviderHealthTracker) (pick : String → Bool) :
    IO (Array AccountHealthRecord) :=
  tracker.health.atomically do
    let st ← get
    return st.accounts.filter (fun r => pick r.accountId)

/-- Atomically clear matching account health records from BOTH `ProviderHealthTracker` and legacy
    `proxyCooldownsRef` in a single O(N) pass via `Orb.HarnessCloudSpec.clearDualCooldownRecords`
    under `tracker.health`'s mutex (when present), advancing `clearSeq` so pre-clear in-flight
    proxy requests cannot resurrect cleared cooldowns, streaks, bans, or auth-rejection evidence. -/
def clearAccountCooldowns
    (tracker? : Option ProviderHealthTracker)
    (cooldownsRef : IO.Ref (Array AccountCooldown))
    (pick : String → Bool)
    (explicitKeys : Array String := #[])
    (explicitPrefixes : Array String := #[])
    (excludedIds : Array String := #[])
    (maxOutcomeId : Nat := 0)
    (clearDisabledByProvider : Bool := true)
    (fenceAuthAndOutcomes : Bool := clearDisabledByProvider)
    (fallbackFence? : Option (Std.Mutex LegacyClearFenceState) := none) : IO Unit :=
  match tracker? with
  | some tracker =>
    tracker.health.atomically do
      let st ← get
      let prevLegacy ← cooldownsRef.get
      let nextClearSeq := if st.clearSeq < 0xFFFFFFFFFFFFFFFF then st.clearSeq + 1 else st.clearSeq
      let clearPrimaryRec (r : AccountHealthRecord) : AccountHealthRecord := {
        accountId := r.accountId
        slotId := r.slotId
        cooldown? := none
        disabledByProvider := if clearDisabledByProvider then false else r.disabledByProvider
        disabledMessage := if clearDisabledByProvider then "" else r.disabledMessage
        clearedAtSeq := nextClearSeq
        authClearedAtSeq := if fenceAuthAndOutcomes then nextClearSeq else r.authClearedAtSeq
        banClearedAtSeq := if clearDisabledByProvider then nextClearSeq else r.banClearedAtSeq
        clearedOutcomeId := if fenceAuthAndOutcomes then max r.clearedOutcomeId maxOutcomeId else r.clearedOutcomeId
      }
      let (clearedPrimaryList, clearedSecondaryList) :=
        Orb.HarnessCloudSpec.clearDualCooldownRecords
          (·.accountId) (·.accountId) clearPrimaryRec st.accounts.toList prevLegacy.toList pick
      let mut nextAccounts : Array AccountHealthRecord := clearedPrimaryList.toArray
      let mut clearedExact : Array String := #[]
      for r in st.accounts do
        if pick r.accountId && !clearedExact.contains r.accountId then
          clearedExact := clearedExact.push r.accountId
      for c in prevLegacy do
        if pick c.accountId then
          if !clearedExact.contains c.accountId then clearedExact := clearedExact.push c.accountId
          if !nextAccounts.any (fun r => r.accountId == c.accountId) then
            nextAccounts := nextAccounts.push {
              accountId := c.accountId
              slotId := accountSlotId c.accountId
              clearedAtSeq := nextClearSeq
              authClearedAtSeq := if fenceAuthAndOutcomes then nextClearSeq else 0
              banClearedAtSeq := if clearDisabledByProvider then nextClearSeq else 0
              clearedOutcomeId := if fenceAuthAndOutcomes then maxOutcomeId else 0
            }
      for k in explicitKeys do
        let ck := k.trimAscii.toString
        if !ck.isEmpty then
          if !clearedExact.contains ck then clearedExact := clearedExact.push ck
          if !nextAccounts.any (fun r => r.accountId == ck) then
            nextAccounts := nextAccounts.push {
              accountId := ck
              slotId := accountSlotId ck
              clearedAtSeq := nextClearSeq
              authClearedAtSeq := if fenceAuthAndOutcomes then nextClearSeq else 0
              banClearedAtSeq := if clearDisabledByProvider then nextClearSeq else 0
              clearedOutcomeId := if fenceAuthAndOutcomes then maxOutcomeId else 0
            }
      let ev : ClearFenceEvent := {
        seq := nextClearSeq
        exactKeys := clearedExact
        prefixes := explicitPrefixes
        excludedIds := excludedIds
        fencesAuth := fenceAuthAndOutcomes
        fencesBans := clearDisabledByProvider
      }
      let nextEventsRaw := st.clearEvents.push ev
      let nextEvents :=
        if nextEventsRaw.size > 64 then nextEventsRaw.extract (nextEventsRaw.size - 64) nextEventsRaw.size
        else nextEventsRaw
      set { st with clearSeq := nextClearSeq, accounts := nextAccounts, clearEvents := nextEvents }
      cooldownsRef.modify fun cs =>
        if cs == prevLegacy then clearedSecondaryList.toArray
        else (Orb.HarnessCloudSpec.clearDualCooldownRecords
          (fun s : String => s) (·.accountId) id [] cs.toList pick).2.toArray
  | none =>
    match fallbackFence? with
    | some fence =>
      fence.atomically do
        let st ← get
        let nextClearSeq := if st.clearSeq < 0xFFFFFFFFFFFFFFFF then st.clearSeq + 1 else st.clearSeq
        let prevLegacy ← cooldownsRef.get
        let mut clearedExact : Array String := #[]
        for c in prevLegacy do
          if pick c.accountId && !clearedExact.contains c.accountId then
            clearedExact := clearedExact.push c.accountId
        for k in explicitKeys do
          let ck := k.trimAscii.toString
          if !ck.isEmpty && !clearedExact.contains ck then
            clearedExact := clearedExact.push ck
        let ev : ClearFenceEvent := {
          seq := nextClearSeq
          exactKeys := clearedExact
          prefixes := explicitPrefixes
          excludedIds := excludedIds
          fencesAuth := fenceAuthAndOutcomes
          fencesBans := clearDisabledByProvider
        }
        let nextEventsRaw := st.events.push ev
        let nextEvents :=
          if nextEventsRaw.size > 64 then nextEventsRaw.extract (nextEventsRaw.size - 64) nextEventsRaw.size
          else nextEventsRaw
        let mut nextCleared := st.clearedOutcomes
        if fenceAuthAndOutcomes && maxOutcomeId > 0 then
          nextCleared := nextCleared.map fun (k, oid) =>
            if pick k || clearedExact.contains k then (k, max oid maxOutcomeId) else (k, oid)
          for k in clearedExact do
            nextCleared := upsertClearedOutcomePair nextCleared k maxOutcomeId
        set ({ clearSeq := nextClearSeq, events := nextEvents, clearedOutcomes := nextCleared } : LegacyClearFenceState)
        cooldownsRef.modify fun cs =>
          (Orb.HarnessCloudSpec.clearDualCooldownRecords
            (fun s : String => s) (·.accountId) id [] cs.toList pick).2.toArray
    | none =>
      cooldownsRef.modify fun cs =>
        (Orb.HarnessCloudSpec.clearDualCooldownRecords
          (fun s : String => s) (·.accountId) id [] cs.toList pick).2.toArray

/-- Clear `disabledByProvider` on accounts matching `pick` that were parked for an inactive
    subscription (`isSubscriptionAccessParkMessage`), leaving terminal provider/TOS bans untouched. -/
def reactivateSubscriptionParkedAccounts (tracker : ProviderHealthTracker) (pick : String → Bool) : IO Bool :=
  tracker.health.atomically do
    let st ← get
    let anyHit := st.accounts.any fun r =>
      pick r.accountId && r.disabledByProvider && isSubscriptionAccessParkMessage r.disabledMessage
    if !anyHit then return false
    let nextClearSeq := if st.clearSeq < 0xFFFFFFFFFFFFFFFF then st.clearSeq + 1 else st.clearSeq
    let nextAccounts := st.accounts.map fun r =>
      if pick r.accountId && r.disabledByProvider && isSubscriptionAccessParkMessage r.disabledMessage then
        { r with
          disabledByProvider := false
          disabledMessage := ""
          cooldown? := none
          consecutiveTrips := 0
          transientStreak := 0
          clearedAtSeq := nextClearSeq
          banClearedAtSeq := nextClearSeq }
      else r
    set { st with accounts := nextAccounts, clearSeq := nextClearSeq }
    return true

/-- Atomically expire elapsed cooldowns in `ProviderHealthTracker` and mirror the active set into
    `proxyCooldownsRef` under `tracker.health`'s mutex, normalizing epoch units via
    `Orb.HarnessCloudSpec.normalizeEpochSec` and preserving active legacy-only cooldowns
    whose account has no record in `ProviderHealthTracker` (`#2148`). -/
def syncCooldownsFromHealthTracker
    (tracker : ProviderHealthTracker)
    (cooldownsRef : IO.Ref (Array AccountCooldown))
    (nowEpoch : UInt64) : IO Unit :=
  let nowSec := (Orb.HarnessCloudSpec.normalizeEpochSec nowEpoch).val
  tracker.health.atomically do
    let st ← get
    let mut updated : Array AccountHealthRecord := Array.mkEmpty st.accounts.size
    let mut active : Array AccountCooldown := #[]
    for rec in st.accounts do
      match rec.cooldown? with
      | some c =>
        let untilSec := (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val
        if untilSec > nowSec then
          let normC := { c with untilEpoch := untilSec }
          updated := updated.push { rec with cooldown? := some normC }
          active := active.push normC
        else
          updated := updated.push { rec with cooldown? := none, parkedQuota := false, poisonedSub := false }
      | none =>
        updated := updated.push rec
    let trackedIds := updated.map (·.accountId)
    set { st with accounts := updated }
    cooldownsRef.modify fun prev =>
      let legacyOnly := prev.filterMap fun c =>
        let untilSec := (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val
        if untilSec > nowSec &&
           !trackedIds.contains c.accountId &&
           !active.any (fun a => a.accountId == c.accountId) then
          some { c with untilEpoch := untilSec }
        else none
      legacyOnly ++ active

/-- Plan a `RoutingChain` directly from `ProviderHealthTracker`'s single-owner state at `nowEpoch`.
    Provider-disabled accounts are removed from `eligible` and are not reported as cooling down. -/
def planChainFromHealth (tracker : ProviderHealthTracker) (chain : RoutingChain) (nowEpoch : UInt64) : IO ChainPlan := do
  let active ← snapshotActiveHealthCooldowns tracker nowEpoch
  let disabled ← snapshotDisabledHealthAccountIds tracker
  let enabledChain : RoutingChain := {
    chain with targets := chain.targets.filter (fun t => !disabled.contains t.accountId)
  }
  let enabledActive := active.filter (fun c => !disabled.contains c.accountId)
  return planChain enabledChain enabledActive nowEpoch

/-- Pure single-step reconciliation of an attempt outcome against `(ProviderHealthState, ProviderAttemptSliceState)`
    using `Orb.HarnessCloud.stepProviderAttemptSlice`, `Orb.Kernel.breakerStep`, and `Orb.Kernel.accountCooldownSecs`.
    - Stale `attemptGeneration != routeGeneration` or pin mismatch returns verdict `0` (`rejectStaleOrPin`) with zero state mutation.
    - Committed stream (`s.firstByteCommitted == 1`) with `status` 2xx (`failureReason == 0`) returns verdict `8` (`passCommittedStream`)
      without resetting `transientStreak` or opening a second upstream attempt.
    - Committed stream (`s.firstByteCommitted == 1`) with any failure returns verdict `4` (`abortCommittedLock`) and emits `.abortLockedStream`. -/
def stepHealthAttemptPure
    (hst : ProviderHealthState)
    (slice : ProviderAttemptSliceState)
    (accountId : String)
    (status : Nat)
    (respHeaders : Array (String × String))
    (respBody : String)
    (chunkCommits : Bool)
    (maxRetries : UInt32)
    (attemptGeneration : UInt64)
    (nowEpoch : UInt64) :
    ProviderHealthState × ProviderAttemptSliceState × UInt8 × List ProviderAttemptEffect :=
  let rec0 := lookupAccountHealth hst.accounts accountId
  let nowSec := (Orb.HarnessCloudSpec.normalizeEpochSec nowEpoch).val
  let activeCoolUntil : UInt64 :=
    match rec0.cooldown? with
    | some c =>
      let untilSec := (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val
      if untilSec > nowSec then untilSec else 0
    | none => 0
  let failCode :=
    let raw := providerFailureReasonCode status respBody
    if slice.firstByteCommitted == 1 && raw == 0 && !(status ≥ 200 && status < 300) then 4 else raw
  let candId :=
    if slice.pinnedAccountId != 0 && slice.firstByteCommitted == 1 && accountId.isEmpty then
      slice.pinnedAccountId
    else
      rec0.slotId
  let sliceIn : ProviderAttemptSliceState := {
    slice with
    transientStreak := rec0.transientStreak
    routeGeneration := hst.routeGeneration
    cooldownUntilEpoch := (Orb.HarnessCloudSpec.normalizeEpochSec slice.cooldownUntilEpoch).val
  }
  let nextConsecutive := if rec0.consecutiveTrips < 0xFFFFFFFF then rec0.consecutiveTrips + 1 else rec0.consecutiveTrips
  let proposedCooldownSecs : UInt64 :=
    match cooldownReasonFor status respBody with
    | none => 0
    | some reason =>
      let announced := (announcedRetryAfterSecs? respHeaders respBody).getD 0
      cooldownSecsFor reason announced (exponentialCooldownSecs reason nextConsecutive)
  let nextCooldownEpoch :=
    if proposedCooldownSecs > 0 then nowSec + proposedCooldownSecs else activeCoolUntil
  -- The generic attempt classifier treats a provider-disable like an account-level quota park;
  -- `breakerStep 6` below is what makes it terminal instead of a cooldown.
  let classifyCode : UInt8 := if failCode == 6 then 5 else failCode
  let ev : ProviderAttemptSliceEvent := {
    chunkCommits := if chunkCommits then 1 else 0
    failureReason := classifyCode
    candidateAccountId := candId
    maxRetries := maxRetries
    transientThreshold := hst.transientThreshold
    attemptGeneration := attemptGeneration
    nowEpoch := nowSec
    nextCooldownEpoch := nextCooldownEpoch
  }
  let verdict := classifyProviderAttempt
    sliceIn.firstByteCommitted ev.failureReason
    sliceIn.pinnedAccountId ev.candidateAccountId
    sliceIn.attemptsUsed ev.maxRetries
    sliceIn.transientStreak ev.transientThreshold
    sliceIn.routeGeneration ev.attemptGeneration
    ev.nowEpoch sliceIn.cooldownUntilEpoch
  let (sliceOut, effs) := stepProviderAttemptSlice sliceIn ev
  if verdict == 0 || verdict == 8 then
    (hst, sliceIn, verdict, effs)
  else if verdict != 4 && isSharedCliProxyAccount accountId &&
      (status == 503 || status == 429) && modelCooldownHint respBody then
    (hst, { sliceOut with cooldownUntilEpoch := sliceIn.cooldownUntilEpoch }, verdict, effs)
  else
    let breakerWord := Orb.Kernel.breakerStep failCode sliceOut.transientStreak hst.transientThreshold
    let parkAcct := (breakerWord &&& 0xFF) == 1
    let poisonSub := ((breakerWord >>> 8) &&& 0xFF) == 1
    let breakerCooldown := ((breakerWord >>> 16) &&& 0xFF) == 1
    let sliceTripped := effs.any (fun e => match e with | .tripAccountBreaker _ _ => true | _ => false)
    let tripped := sliceTripped || breakerCooldown
    let targetCoolUntil :=
      if sliceTripped && sliceOut.cooldownUntilEpoch > nowSec then sliceOut.cooldownUntilEpoch
      else nextCooldownEpoch
    let nextCool? : Option AccountCooldown :=
      if tripped && targetCoolUntil > nowSec then
        match cooldownReasonFor status respBody with
        | some reason =>
          some { accountId := accountId, untilEpoch := targetCoolUntil, reason := reason, label := "" }
        | none =>
          some { accountId := accountId, untilEpoch := nowSec + Orb.HarnessCloudSpec.clampRetryAfterSecs 15, reason := .serverError, label := "" }
      else if verdict == 1 then
        none
      else if activeCoolUntil > nowSec then
        rec0.cooldown?.map (fun c => { c with untilEpoch := activeCoolUntil })
      else
        none
    let nextTrips : UInt32 :=
      if verdict == 1 then 0
      else if tripped then nextConsecutive
      else rec0.consecutiveTrips
    let subParkCleared :=
      verdict == 1 && rec0.disabledByProvider && isSubscriptionAccessParkMessage rec0.disabledMessage
    let disabledMessage :=
      if failCode == 6 then (providerDisabledMessage? status respBody).getD rec0.disabledMessage
      else if subParkCleared then ""
      else rec0.disabledMessage
    let rec1 : AccountHealthRecord := {
      rec0 with
      transientStreak := sliceOut.transientStreak
      consecutiveTrips := nextTrips
      parkedQuota := if verdict == 1 then false else (rec0.parkedQuota || parkAcct)
      poisonedSub := if verdict == 1 then false else (rec0.poisonedSub || poisonSub)
      cooldown? := if failCode == 6 then none else nextCool?
      lastVerdictCode := verdict
      disabledByProvider := (rec0.disabledByProvider && !subParkCleared) || failCode == 6
      disabledMessage := disabledMessage
    }
    ({ hst with accounts := upsertAccountHealth hst.accounts rec1 }, sliceOut, verdict, effs)

/-- Record an attempt outcome atomically on `ProviderHealthTracker`.
    When `attemptClearSeq?` is supplied and the target account was cleared after that sequence,
    non-2xx outcomes are fenced off so a pre-clear failure cannot resurrect cooldowns or bans. -/
def recordHealthAttempt
    (tracker : ProviderHealthTracker)
    (slice : ProviderAttemptSliceState)
    (accountId : String)
    (status : Nat)
    (respHeaders : Array (String × String))
    (respBody : String)
    (chunkCommits : Bool)
    (maxRetries : UInt32)
    (attemptGeneration : UInt64)
    (nowEpoch : UInt64)
    (attemptClearSeq? : Option UInt64 := none) :
    IO (ProviderAttemptSliceState × UInt8 × List ProviderAttemptEffect) :=
  tracker.health.atomically do
    let hst ← get
    let (hst', slice', v, effs) :=
      stepHealthAttemptPure hst slice accountId status respHeaders respBody
        chunkCommits maxRetries attemptGeneration nowEpoch
    let failCode := providerFailureReasonCode status respBody
    let fenceScope : ClearFenceScope :=
      if failCode == 6 then .ban
      else if failCode == 5 then .auth
      else .cooldown
    let clearedDuringAttempt :=
      match attemptClearSeq? with
      | some s => accountClearedSincePure hst accountId s fenceScope
      | none => false
    if clearedDuringAttempt && !(status ≥ 200 && status < 300) then
      return (slice', v, effs)
    set hst'
    return (slice', v, effs)

/-- Pure circuit-breaker evaluation for a post-head stream cut (`stream_incomplete` or `upstream_idle_timeout`).
    Increments `transientStreak` from `prevTransientStreak` (preserving the pre-stream streak across the 200 head)
    and steps `Orb.Kernel.breakerStep 4` so reaching `transientThreshold` trips an exponential cooldown via
    `Orb.Kernel.accountCooldownSecs`. -/
def stepStreamCutHealthPure
    (hst : ProviderHealthState)
    (accountId : String)
    (prevTransientStreak : UInt32)
    (nowEpoch : UInt64) : ProviderHealthState × UInt32 × Option AccountCooldown :=
  if accountId.isEmpty then
    (hst, 0, none)
  else
    let rec0 := lookupAccountHealth hst.accounts accountId
    let nowSec := (Orb.HarnessCloudSpec.normalizeEpochSec nowEpoch).val
    let baseStreak := max rec0.transientStreak prevTransientStreak
    let nextStreak := if baseStreak < 0xFFFFFFFF then baseStreak + 1 else baseStreak
    let breakerWord := Orb.Kernel.breakerStep 4 nextStreak hst.transientThreshold
    let breakerCooldown := ((breakerWord >>> 16) &&& 0xFF) == 1
    let nextConsecutive := if rec0.consecutiveTrips < 0xFFFFFFFF then rec0.consecutiveTrips + 1 else rec0.consecutiveTrips
    let coolSecs := exponentialCooldownSecs .serverError nextConsecutive
    let nextCool? : Option AccountCooldown :=
      if breakerCooldown then
        some { accountId := accountId, untilEpoch := nowSec + Orb.HarnessCloudSpec.clampRetryAfterSecs coolSecs, reason := .serverError, label := "" }
      else
        rec0.cooldown?
    let nextTrips : UInt32 := if breakerCooldown then nextConsecutive else rec0.consecutiveTrips
    let rec1 : AccountHealthRecord := {
      rec0 with
      transientStreak := nextStreak
      consecutiveTrips := nextTrips
      cooldown? := nextCool?
      lastVerdictCode := ProviderAttemptVerdict.encode .abortCommittedLock
    }
    ({ hst with accounts := upsertAccountHealth hst.accounts rec1 }, breakerWord, nextCool?)

/-- Atomically record a post-head stream cut (`stream_incomplete` or `upstream_idle_timeout`) on `ProviderHealthTracker`.
    If the account was cleared after `attemptClearSeq?`, skip mutating so a pre-clear stream
    cannot resurrect a wiped streak or cooldown. -/
def recordStreamCutHealth
    (tracker : ProviderHealthTracker)
    (accountId : String)
    (prevTransientStreak : UInt32)
    (nowEpoch : UInt64)
    (attemptClearSeq? : Option UInt64 := none) : IO (UInt32 × Option AccountCooldown) :=
  tracker.health.atomically do
    let hst ← get
    let clearedDuringAttempt :=
      match attemptClearSeq? with
      | some s => accountClearedSincePure hst accountId s
      | none => false
    if clearedDuringAttempt then
      return (0, none)
    let (hst', bw, cool?) := stepStreamCutHealthPure hst accountId prevTransientStreak nowEpoch
    set hst'
    return (bw, cool?)

private def jsonFieldIndicatesError (jv : JVal) : Bool :=
  match jv.field? "error" with
  | some .null | none =>
    match jv.fieldStr? "type" with
    | some "error" | some "response.failed" | some "response.incomplete" => true
    | _ =>
      match jv.fieldStr? "finish_reason" with
      | some "error" | some "network_error" => true
      | _ => false
  | some (.bool false) => false
  | some (.str s) => !s.trimAscii.toString.isEmpty
  | some _ => true

private def jsonChoiceHasTerminalFinish (choice : JVal) : Bool :=
  match choice.fieldStr? "finish_reason" with
  | some fr =>
    let clean := fr.trimAscii.toString
    !clean.isEmpty && clean != "null" && clean != "error" && clean != "network_error"
  | none =>
    match choice.fieldStr? "stop_reason" with
    | some sr => !sr.trimAscii.toString.isEmpty && sr.trimAscii.toString != "null"
    | none =>
      match choice.fieldStr? "finishReason" with
      | some gr =>
        let clean := gr.trimAscii.toString
        !clean.isEmpty && clean != "null" && clean != "FINISH_REASON_UNSPECIFIED"
      | none => false

private def jsonEventHasTerminalFinish (jv : JVal) : Bool :=
  match jv.fieldStr? "type" with
  | some "message_stop" | some "response.completed" | some "content_block_stop" =>
    match jv.fieldStr? "type" with
    | some "message_stop" | some "response.completed" => true
    | _ => false
  | _ =>
    match jv.fieldStr? "stop_reason" with
    | some sr => !sr.trimAscii.toString.isEmpty && sr.trimAscii.toString != "null"
    | none =>
      match (jv.fieldOrNull "delta").fieldStr? "stop_reason" with
      | some sr => !sr.trimAscii.toString.isEmpty && sr.trimAscii.toString != "null"
      | none =>
        match (jv.fieldOrNull "response").fieldStr? "status" with
        | some "completed" => true
        | _ =>
          let choices := (jv.fieldArr? "choices").getD #[]
          let candidates := (jv.fieldArr? "candidates").getD #[]
          choices.any jsonChoiceHasTerminalFinish || candidates.any jsonChoiceHasTerminalFinish

private def jsonEventIsStructuredModelPayload (jv : JVal) : Bool :=
  (jv.field? "choices").isSome ||
  (jv.field? "candidates").isSome ||
  (jv.field? "delta").isSome ||
  (jv.field? "response").isSome ||
  (jv.field? "prompt_filter_results").isSome ||
  jsonFieldIndicatesError jv ||
  match jv.fieldStr? "object" with
  | some o => containsSubstring o "chat.completion" || containsSubstring o "response"
  | none =>
    match jv.fieldStr? "type" with
    | some t =>
      t.startsWith "message_" || t.startsWith "content_block_" || t.startsWith "response."
    | none => false

private def isSsePingEvent (line : String) : Bool :=
  line.startsWith "event:" && (line.drop 6).toString.trimAscii.toString == "ping"

/-- Classify a completed or cut streamed body into `"ok"`, `"stream_incomplete"`, or `"upstream_idle_timeout"`.
    - If `timedOut` is true, returns `"upstream_idle_timeout"`.
    - If `!framingComplete` (missing terminating chunk, short `Content-Length`, or unclean EOF), returns `"stream_incomplete"`.
    - For SSE replies (`text/event-stream`), inspects `data:` frames:
      * Any concatenated frame after `[DONE]` (`[DONE]data:...`), any frame after `[DONE]`, or any JSON error frame
        (`"error":...`, `"type":"error"`, `"type":"response.failed"`) returns `"stream_incomplete"`.
      * Any structured model SSE stream (`choices`, `candidates`, `message_start`/`content_block_*`, `response.*`)
        or stream ending with `[DONE]` that never emitted a terminal finish (`finish_reason`, `stop_reason`,
        `finishReason`, `message_stop`, `response.completed`) returns `"stream_incomplete"`. -/
def classifyProxyStreamOutcome
    (contentType : String)
    (wantsStream : Bool)
    (body : ByteArray)
    (framingComplete : Bool)
    (timedOut : Bool) : String := Id.run do
  if timedOut then
    return "upstream_idle_timeout"
  if !framingComplete then
    return "stream_incomplete"
  let isSse := containsSubstring contentType.toLower "text/event-stream" || wantsStream
  if !isSse then
    return "ok"
  let some text := String.fromUTF8? body
    | return "stream_incomplete"
  let mut sawDataFrame := false
  let mut sawNonPingData := false
  let mut frameHasOpaqueData := false
  let mut frameIsPing := false
  let mut sawModelProtocol := false
  let mut sawTerminalFinish := false
  let mut sawDone := false
  let mut sawError := false
  for rawLine in text.splitOn "\n" do
    let line := rawLine.trimAscii.toString
    if line.isEmpty then
      if frameHasOpaqueData && !frameIsPing then sawNonPingData := true
      frameHasOpaqueData := false
      frameIsPing := false
      continue
    if line.startsWith "event:" then frameIsPing := isSsePingEvent line
    if line.startsWith "data:" then
      sawDataFrame := true
      let payload := (line.drop 5).toString.trimAscii.toString
      if sawDone then
        sawError := true
      else if payload == "[DONE]" then
        sawDone := true
      else if payload.startsWith "[DONE]" then
        sawDone := true
        let tail := (payload.drop 6).toString.trimAscii.toString
        if !tail.isEmpty then
          sawError := true
      else if !payload.isEmpty then
        match OrbBin.Json.parse payload with
        | .ok jv =>
          if jv.fieldStr? "type" != some "ping" then frameHasOpaqueData := true
          if jsonFieldIndicatesError jv then
            sawError := true
          if jsonEventIsStructuredModelPayload jv then
            sawModelProtocol := true
            sawNonPingData := true
          if jsonEventHasTerminalFinish jv then
            sawTerminalFinish := true
        | .error _ =>
          frameHasOpaqueData := true
          if containsSubstring payload "[DONE]" || containsSubstring payload "\"error\"" ||
             containsSubstring payload "\"choices\"" || containsSubstring payload "\"tool_calls\"" ||
             containsSubstring payload "\"delta\"" then
            sawError := true
  if frameHasOpaqueData && !frameIsPing then sawNonPingData := true
  if sawError || (containsSubstring contentType.toLower "text/event-stream" && !sawNonPingData && !sawDone) then
    return "stream_incomplete"
  if sawDataFrame && (sawModelProtocol || sawDone) && !sawTerminalFinish then
    return "stream_incomplete"
  return "ok"

def cooldownReply (chainId : String) (retryAfterSecs : UInt64) : ProxyHttpReply :=
  let secs := Orb.HarnessCloudSpec.clampRetryAfterSecs retryAfterSecs
  { status := 429
    headers := #[("Retry-After", toString secs)]
    body :=
      s!"\{\"error\":\{\"message\":{jsonEscape s!"All providers in chain '{chainId}' are currently in cooldown or unconfigured"},\"type\":\"rate_limit_exceeded\",\"code\":\"rate_limit_exceeded\",\"retry_after_secs\":{secs}}}" }

def usageLimitReply (chainId : String) (c : AccountCooldown) (now : UInt64) : ProxyHttpReply :=
  let resetIn := c.remainingSecs now
  let secs := Orb.HarnessCloudSpec.clampRetryAfterSecs resetIn
  let untilSec := (Orb.HarnessCloudSpec.normalizeEpochSec c.untilEpoch).val
  let label := if c.label.isEmpty then "usage limit" else c.label
  let msg :=
    s!"You've hit your usage limit on every account configured for '{chainId}' ({label}). Try again in {secs} seconds."
  { status := 429
    headers := #[("Retry-After", toString secs)]
    body :=
      s!"\{\"error\":\{\"message\":{jsonEscape msg},\"type\":\"rate_limit_exceeded\",\"code\":\"usage_limit_reached\",\"resets_at\":{untilSec},\"resets_in_seconds\":{resetIn}}}" }

private def isForbiddenResponseHeader (name : String) : Bool :=
  let low := name.trimAscii.toString.toLower
  low == "transfer-encoding" || low == "content-length" || low == "connection" ||
  low == "keep-alive" || low == "te" || low == "trailer" || low == "upgrade" ||
  low == "proxy-connection" || low == "content-type" ||
  low.startsWith "access-control-"

private def hasHeaderCtl (s : String) : Bool :=
  s.toList.any (fun ch => ch == '\r' || ch == '\n' || ch.toNat == 0)

/-- Strip hop-by-hop / framing headers (`Transfer-Encoding`, `Content-Length`, `Connection`, etc.),
    clamp numeric `Retry-After` delays to `maxCooldownRetryAfterSecs`, and extract safe upstream
    `Content-Type` so downstream HTTP/1.1 framing never suffers CL.TE desync. -/
def sanitizeUpstreamHeaders (hdrs : Array (String × String)) : String × Array (String × String) := Id.run do
  let mut ctype := "application/json"
  let mut safe : Array (String × String) := #[]
  for (k, v) in hdrs do
    if !hasHeaderCtl k && !hasHeaderCtl v then
      let kClean := k.trimAscii.toString
      let vClean := v.trimAscii.toString
      if kClean.toLower == "content-type" && !vClean.isEmpty then
        ctype := vClean
      else if !isForbiddenResponseHeader kClean && !kClean.isEmpty then
        let outVal :=
          if kClean.toLower == "retry-after" then
            match parseRetryAfterValue? vClean with
            | some secs => if secs == 0 then "0" else toString (Orb.HarnessCloudSpec.clampRetryAfterSecs secs)
            | none => vClean
          else vClean
        safe := safe.push (kClean, outVal)
  return (ctype, safe)

private def parseBoundedPort? (s : String) : Option UInt16 := do
  let n ← s.trimAscii.toString.toNat?
  if 1 ≤ n && n ≤ 65535 then some n.toUInt16 else none

/-- Parse `https://<host>[:<port>][/<prefix>]` or `http://<host>[:<port>][/<prefix>]` (including `[::1]:8443`)
    into `(isTls, host, port, pathPrefix)`, returning `port = 0` on out-of-range port numbers. -/
def splitUpstreamBaseUrl (raw : String) : Bool × String × UInt16 × String :=
  let (isTls, rest) :=
    if raw.startsWith "https://" then (true, (raw.drop 8).toString)
    else if raw.startsWith "http://" then (false, (raw.drop 7).toString)
    else (true, raw)
  let defPort : UInt16 := if isTls then 443 else 80
  let (hostPort, pfx) :=
    match rest.splitOn "/" with
    | [] => ("127.0.0.1", "")
    | h :: ps =>
      let tail := String.intercalate "/" ps
      (h, if tail.isEmpty then "" else "/" ++ tail)
  let (host, port) :=
    if hostPort.startsWith "[" then
      match hostPort.splitOn "]:" with
      | [h6, pStr] => ((h6.drop 1).toString, (parseBoundedPort? pStr).getD 0)
      | _ =>
        if hostPort.endsWith "]" then (((hostPort.drop 1).dropEnd 1).toString, defPort)
        else (hostPort, 0)
    else
      match hostPort.splitOn ":" with
      | [h] => (h, defPort)
      | [h, pStr] => (h, (parseBoundedPort? pStr).getD 0)
      | _ => (hostPort, 0)
  (isTls, host, port, pfx)

/-- The request sent to one chain target, as the Rust proxy built it (`proxy.rs`,
    `default_base_url` + `completions_url`): `(tls, host, port, path, headers, body)`.
    - A base URL that already carries its API version (`/v1`, `/api/coding/paas/v4`,
      `/v1beta/openai`) replaces the client's `/v1`; it is never doubled.
    - JSON bodies are declared as such (MiniMax rejects the body otherwise).
    - Kimi's own endpoint needs its CLI user agent and `temperature: 1`; z.ai has no
      `[1m]` model suffix. -/
def upstreamRequest (tgt : ProviderTarget) (relPath : String)
    (extraHeaders : Array (String × String)) (body : ByteArray) :
    Bool × String × UInt16 × String × Array (String × String) × ByteArray :=
  let (isTls, host, port, pfx) := splitUpstreamBaseUrl tgt.baseUrl
  let versioned := (pfx.splitOn "/").any fun seg =>
    match seg.toList with
    | 'v' :: d :: _ => d.isDigit
    | _ => false
  let rel :=
    if pfx == "/v1" && relPath.startsWith "/v1beta/" then relPath
    else if versioned && relPath.startsWith "/v1/" then (relPath.drop 3).toString
    else if versioned && relPath == "/v1" then ""
    else relPath
  let fullPath :=
    if pfx.isEmpty || (pfx == "/v1" && relPath.startsWith "/v1beta/") then rel
    else pfx ++ rel
  let direct := fun (name : String) => tgt.provider == name && (host.splitOn name).length > 1
  -- MiniMax hosts Messages under /anthropic, alongside its OpenAI-compatible API.
  -- Leave explicitly configured gateway paths alone.
  let miniMaxMessages := relPath == "/v1/messages" &&
    (tgt.provider == "minimax" || (host == "api.minimax.io" && pfx == "/anthropic"))
  let fullPath := if miniMaxMessages && (pfx.isEmpty || pfx == "/v1") &&
      #["api.minimax.io", "api-us.minimax.io", "api.minimaxi.com"].contains host.toLower then
    "/anthropic/v1/messages"
  else fullPath
  let kimiDirect := direct "kimi"
  let tgt' := if tgt.provider == "zai" && tgt.modelId.endsWith "[1m]" then { tgt with modelId := (tgt.modelId.dropEnd 4).toString } else tgt
  let rewritten := rewriteTargetModelBody tgt' relPath body
  let outBody :=
    if !kimiDirect then rewritten
    else match (String.fromUTF8? rewritten).bind (fun raw => (OrbBin.Json.parse raw).toOption) with
      | some obj@(.obj _) => (renderCompact (obj.setField "temperature" (.nat 1))).toUTF8
      | _ => rewritten
  let has := fun (name : String) => extraHeaders.any (fun h => h.1.toLower == name)
  let hdrs := extraHeaders.push ("Authorization", s!"Bearer {tgt.apiKey}")
  let hdrs := if outBody.isEmpty || has "content-type" then hdrs else hdrs.push ("Content-Type", "application/json")
  let hdrs := if miniMaxMessages && !has "anthropic-version" then
    hdrs.push ("anthropic-version", "2023-06-01")
  else hdrs
  let hdrs := if kimiDirect && !has "user-agent" then hdrs.push ("User-Agent", "KimiCLI/1.5") else hdrs
  (isTls, host, port, fullPath, hdrs, outBody)

/-- Short machine code from an upstream error body (`error.code`, `error.type`, `code`,
    `type`), for the per-target failure list. Never the message: it can name accounts. -/
def upstreamErrorCode (body : String) : String :=
  match OrbBin.Json.parse body with
  | .ok jv =>
    let err := jv.fieldOrNull "error"
    let code := (err.fieldStr? "code").orElse (fun _ => err.fieldStr? "type")
      |>.orElse (fun _ => jv.fieldStr? "code") |>.orElse (fun _ => jv.fieldStr? "type")
      |>.orElse (fun _ => err.asStr?) |>.getD ""
    if code.length ≤ 64 && code.all (fun c => c.isAlphanum || c == '_' || c == '-' || c == '.') then code else ""
  | .error _ => ""

/-- An upstream answer that means "this account's login is no longer accepted": a 401, or
    the auth error codes of CLIProxyAPI and the vendors' OAuth endpoints. A 403 alone is
    not enough (it is also used for model or region permission). -/
def isAuthRejection (status : Nat) (code body : String) : Bool :=
  status == 401 || code == "auth_unavailable" || code == "invalid_grant" ||
    code == "invalid_refresh_token" ||
    code == "authentication_error" || code == "invalid_api_key" ||
    (body.splitOn "invalid_grant").length > 1 ||
    (body.splitOn "invalid_refresh_token").length > 1

/-- Body returned when every target of a chain failed: the class, and each target's outcome. -/
def chainExhaustedBody (errCode errMsg : String) (failures : Array (String × String × Nat × String)) : ByteArray :=
  (renderCompact (.obj #[("error", .str errCode), ("message", .str errMsg),
    ("targets", .arr (failures.map fun (provider, model, status, code) =>
      .obj #[("provider", .str provider), ("model", .str model), ("status", .nat status), ("code", .str code)]))])).toUTF8

/-- Decide whether upstream `status` may fail over to `attemptIdx + 1` in `chainLen`.
    Chains longer than 16 are compared against the capped length so `attemptIdx = 0` is not
    disabled solely because `targets.size > 16`. Still gated by `Orb.Kernel.proxyStep`
    (no transparent reroute once `firstByteCommitted == 1`) and `verifyProxyFailoverStep`. -/
def canFailoverUpstream (attemptIdx chainLen : Nat) (status : Nat) (headersCommitted : Bool) : Bool :=
  let effLen := if chainLen > maxProxyChainTargets then maxProxyChainTargets else chainLen
  if attemptIdx > 255 || effLen > 255 then false
  else
    let commBit : UInt8 := if headersCommitted then 1 else 0
    let maxRet : UInt32 := if effLen > 1 then (effLen - 1).toUInt32 else 0
    let proxyWord := Orb.Kernel.proxyStep commBit 0 1 attemptIdx.toUInt32 maxRet
    let proxyAction := (proxyWord >>> 8) &&& 0xFF
    let kernelAllows := proxyAction == 1 || proxyAction == 2
    let specAllows :=
      verifyProxyFailoverStep
        attemptIdx.toUInt8
        effLen.toUInt8
        status.toUInt32
        commBit == 1
    kernelAllows && specAllows && attemptIdx + 1 < effLen && !headersCommitted

/-- Map `Orb.Kernel.proxyExhaustionStep` class code (`1..7`) to its canonical HTTP status and error code
    so HTTP `402` (`out_of_credit`, e.g. `particle-ai/particle-1`) is never misreported as `"client_or_auth_error"`. -/
def classifyExhaustionOutcome
    (rateLimitCount paymentRequiredCount clientAuthErrorCount
     serverErrorCount transportValidationCount : UInt32)
    (hasContextOverflow : Bool) : Nat × String × String :=
  let code :=
    Orb.Kernel.proxyExhaustionStep
      rateLimitCount paymentRequiredCount clientAuthErrorCount
      serverErrorCount transportValidationCount
      (if hasContextOverflow then 1 else 0)
  match code with
  | 1 => (503, "skipped_configuration", "No eligible providers configured in routing chain")
  | 2 => (502, "transport_validation", "All providers in routing chain failed transport validation")
  | 3 => (400, "context_length_exceeded", "Prompt exceeds context window across routing chain")
  | 4 => (502, "out_of_credit", "All providers in routing chain exhausted credits (HTTP 402 Payment Required)")
  | 5 => (502, "client_or_auth_error", "All providers in routing chain rejected the request (client/auth errors)")
  | 6 => (502, "server_unavailable", "All providers in routing chain returned upstream 5xx / transport errors")
  | _ => (429, "rate_limited_or_quota", "All providers in routing chain are rate-limited or quota-exhausted")

private def bodyIndicatesContextOverflow (body : ByteArray) : Bool :=
  let low := (String.fromUTF8? body |>.getD "").toLower
  (low.splitOn "context_length_exceeded").length > 1 ||
  (low.splitOn "maximum context length").length > 1

private def isPrivatePlaintextHost (host : String) : Bool :=
  host == "127.0.0.1" || host == "localhost" ||
  host.startsWith "10." || host.startsWith "100." || host.startsWith "192.168." ||
  host.startsWith "172.16." || host.startsWith "172.17." || host.startsWith "172.18." ||
  host.startsWith "172.19." || host.startsWith "172.2" || host.startsWith "172.30." ||
  host.startsWith "172.31."

/-- Longest silence tolerated from a plaintext upstream before the response is abandoned. -/
def upstreamIdleLimitMs : Nat := 600000

/-- Longest total duration of one plaintext upstream call. -/
def upstreamTotalLimitMs : Nat := 3600000

/-- Longest total pre-header wait across all attempts of one streamed proxy call (`1200000` ms = 20 min). -/
def upstreamStreamPreHeadBudgetMs : Nat := 1200000

/-- Injectable per-read idle, per-call total, and cross-attempt pre-head budget limits for streamed proxy calls. -/
structure StreamLimits where
  idleMs          : Nat := upstreamIdleLimitMs
  totalMs         : Nat := upstreamTotalLimitMs
  preHeadBudgetMs : Nat := upstreamStreamPreHeadBudgetMs
  deriving Repr, DecidableEq, Inhabited

private def loopbackHttpRequest
    (method host : String) (port : UInt16) (path : String)
    (headers : Array (String × String)) (body : ByteArray) :
    IO (Except String HttpsResponse) := do
  let connectHost := if host == "localhost" then "127.0.0.1" else host
  let hostAuth := formatHostAuthority host port 80
  let reqWire ← match buildOutboundHttp11Request method hostAuth path headers body with
    | .ok w => pure w
    | .error e => return .error e
  let .ok fd ← tcpConnect connectHost port
    | return .error "loopback_connect_failed"
  let mut rawBuf := ByteArray.empty
  try
    if let .error _ ← writeAll fd reqWire false then
      return .error "loopback_write_failed"
    -- A model can think for minutes before its first byte and pause between stream chunks, so a
    -- quiet socket is not the end of the response: only EOF, a socket error, `upstreamIdleLimitMs`
    -- without a byte, or `upstreamTotalLimitMs` overall end the read.
    let t0 ← IO.monoMsNow
    let mut lastByteMs := t0
    let mut eof := false
    while !eof && rawBuf.size ≤ 16777216 do
      let nowMs ← IO.monoMsNow
      if nowMs - t0 > upstreamTotalLimitMs || nowMs - lastByteMs > upstreamIdleLimitMs then
        eof := true
      else
        match ← pollReadable fd 5000 with
        | .error .eagain => pure ()
        | .error _ => eof := true
        | .ok () =>
          let chunk ← readStreamChunk fd 65536
          if chunk.isEmpty then eof := true
          else
            rawBuf := rawBuf ++ chunk
            lastByteMs ← IO.monoMsNow
  finally
    discard <| closeFd fd
  return parseHttpResponseWire rawBuf 16777216 true method

/-! ### Streaming passthrough

A model reply asked for with `"stream": true` is relayed to the client as the upstream
produces it instead of after the last byte. Failover still happens only before the
response head: a non-2xx head is drained and handled exactly like a buffered reply. -/

/-- Largest body copy kept for accounting; the relay itself is not bounded by it. -/
def maxStreamCopyBytes : Nat := 16777216

/-- Raw response bytes from one upstream connection; `none` ends the read
    (EOF, socket error, or an idle/total limit). `eof` reports whether the
    read ended cleanly: TLS `close_notify` only over TLS, or an orderly close
    (`read == 0`) over plain TCP. `timedOut` reports whether the read ended on
    an idle or total timeout rather than a peer close or socket error. -/
structure UpstreamReader where
  read     : IO (Option ByteArray)
  close    : IO Unit
  eof      : IO Bool := pure true
  timedOut : IO Bool := pure false

/-- How the response body is delimited on the wire. -/
inductive BodyFraming where
  | chunked (st : ChunkedStreamState)
  | length (remaining : Nat)
  | untilClose
  deriving Inhabited

/-- Decode one wire piece: `(payload, nextFraming, finished)`. -/
def stepBodyFraming : BodyFraming → ByteArray → Except String (ByteArray × BodyFraming × Bool)
  | .chunked st, input => do
    let (out, st', fin) ← stepChunkedStream st input
    return (out, .chunked st', fin)
  | .length rem, input =>
    let take := Nat.min rem input.size
    .ok (input.extract 0 take, .length (rem - take), rem - take == 0)
  | .untilClose, input => .ok (input, .untilClose, false)

/-- Framing for a response head: `chunked`, then `Content-Length`, else read until close. -/
def bodyFramingFor (isChunked : Bool) (contentLen? : Option Nat) : BodyFraming :=
  if isChunked then .chunked (.readSizeLine ByteArray.empty)
  else match contentLen? with
    | some n => .length n
    | none => .untilClose

/-- Whether a client asked for a streamed reply (OpenAI/Anthropic `"stream": true`,
    Gemini `:streamGenerateContent`). -/
def requestWantsStream (relPath : String) (body : ByteArray) : Bool :=
  (relPath.splitOn "streamGenerateContent").length > 1 ||
  match OrbBin.Json.parseBytes body with
  | .ok jv => match jv.field? "stream" with
    | some (.bool true) => true
    | _ => false
  | .error _ => false

/-- Relay the body: `tail` first, then reads from `r`, until framing ends, the upstream
    closes, or `emit` reports the client gone. Always closes `r`. -/
def pumpUpstreamBody (r : UpstreamReader) (framing0 : BodyFraming) (tail : ByteArray)
    (emit : BodyEmit) : IO (ByteArray × Bool) := do
  let mut framing := framing0
  let mut copy := ByteArray.empty
  let mut pending : Option ByteArray := some tail
  let mut complete := match framing0 with | .length 0 => true | _ => false
  let mut aborted := false
  let mut done := complete
  try
    while !done do
      let fromTail := pending.isSome
      let piece? ← match pending with
        | some p => pure (some p)
        | none => r.read
      pending := none
      match piece? with
      | none =>
        if let .untilClose := framing then complete ← r.eof
        done := true
      | some piece =>
        match stepBodyFraming framing piece with
        | .error _ => done := true
        | .ok (out, next, fin) =>
          framing := next
          if !out.isEmpty then
            if copy.size + out.size ≤ maxStreamCopyBytes then
              copy := copy ++ out
            if !(← emit out) then
              aborted := true
              done := true
          else if fromTail && !fin then
            if !(← emit ByteArray.empty) then
              aborted := true
              done := true
          if fin && !aborted then
            complete := true
            done := true
  finally
    r.close
  return (copy, complete && !aborted)

/-- Read until the response head (after any `1xx`) is complete. -/
def readUpstreamHead (r : UpstreamReader) :
    IO (Except String (Nat × Array (String × String) × Bool × Option Nat × ByteArray)) := do
  let mut acc := ByteArray.empty
  while true do
    match ← r.read with
    | none =>
      if ← r.timedOut then
        return .error "upstream_idle_timeout"
      return .error "upstream_closed_before_headers"
    | some c =>
      acc := acc ++ c
      match extractStreamingResponseHeadEx? acc with
      | .error e => return .error e
      | .ok none => pure ()
      | .ok (some head) => return .ok head
  return .error "upstream_head_unreachable"

private def openTlsUpstreamReader (method host : String) (port : UInt16) (path : String)
    (headers : Array (String × String)) (body : ByteArray)
    (idleLimitMs : Nat := upstreamIdleLimitMs)
    (totalLimitMs : Nat := upstreamTotalLimitMs)
    (headDeadlineMs? : Option Nat := none)
    (headCommittedRef? : Option (IO.Ref Bool) := none)
    (socksPort? : Option UInt16 := none) : IO (Except String UpstreamReader) := do
  let connWaitMs : Nat ←
    match headDeadlineMs? with
    | some dl => do
      let now0 ← IO.monoMsNow
      pure (if now0 ≥ dl then 0 else Nat.min 15000 (dl - now0))
    | none => pure (Nat.min 15000 idleLimitMs)
  if connWaitMs == 0 then
    return .error "upstream_idle_timeout"
  match ← openHttps11Stream method host port path headers body true connWaitMs.toUInt32 (socksPort? := socksPort?) with
  | .error e => return .error e
  | .ok sess =>
    let t0 ← IO.monoMsNow
    let sawEof ← IO.mkRef false
    let sawTimeout ← IO.mkRef false
    return .ok {
      -- A model can think for minutes before its first byte: `idleLimitMs`
      -- bounds silence between reads and `totalLimitMs` bounds total wall time.
      read := do
        let nowMs ← IO.monoMsNow
        let elapsed := nowMs - t0
        let headDone ← match headCommittedRef? with
          | some ref => ref.get
          | none => pure false
        let budgetExpired :=
          match headDeadlineMs? with
          | some dl => !headDone && nowMs ≥ dl
          | none => false
        if elapsed ≥ totalLimitMs || budgetExpired then
          sawTimeout.set true
          return none
        let remTotal := totalLimitMs - elapsed
        let remBudget :=
          match headDeadlineMs? with
          | some dl => if headDone then remTotal else dl - nowMs
          | none => remTotal
        let waitMs := Nat.max 1 (Nat.min idleLimitMs (Nat.min remTotal remBudget))
        match ← readTlsSessionChunk sess 16384 waitMs.toUInt32 with
        | .chunk c => return if c.isEmpty then none else some c
        | .closeNotify =>
          sawEof.set true
          return none
        | .timeout =>
          sawTimeout.set true
          return none
        | .tcpEof | .transportError => return none
      close := closeTlsSession sess
      eof := sawEof.get
      timedOut := sawTimeout.get
    }

private def openLoopbackUpstreamReader (method host : String) (port : UInt16) (path : String)
    (headers : Array (String × String)) (body : ByteArray)
    (idleLimitMs : Nat := upstreamIdleLimitMs)
    (totalLimitMs : Nat := upstreamTotalLimitMs)
    (headDeadlineMs? : Option Nat := none)
    (headCommittedRef? : Option (IO.Ref Bool) := none) : IO (Except String UpstreamReader) := do
  if let some dl := headDeadlineMs? then
    if (← IO.monoMsNow) ≥ dl then
      return .error "upstream_idle_timeout"
  let connectHost := if host == "localhost" then "127.0.0.1" else host
  let hostAuth := formatHostAuthority host port 80
  let reqWire ← match buildOutboundHttp11Request method hostAuth path headers body with
    | .ok w => pure w
    | .error e => return .error e
  let .ok fd ← tcpConnect connectHost port
    | return .error "loopback_connect_failed"
  if let .error _ ← writeAll fd reqWire false then
    discard <| closeFd fd
    return .error "loopback_write_failed"
  let t0 ← IO.monoMsNow
  let lastByte ← IO.mkRef t0
  let sawEof ← IO.mkRef false
  let sawTimeout ← IO.mkRef false
  return .ok {
    read := do
      while true do
        let nowMs ← IO.monoMsNow
        let lastMs ← lastByte.get
        let headDone ← match headCommittedRef? with
          | some ref => ref.get
          | none => pure false
        let budgetExpired :=
          match headDeadlineMs? with
          | some dl => !headDone && nowMs ≥ dl
          | none => false
        if nowMs - t0 ≥ totalLimitMs || nowMs - lastMs ≥ idleLimitMs || budgetExpired then
          sawTimeout.set true
          return none
        let remTotal := totalLimitMs - (nowMs - t0)
        let remIdle := idleLimitMs - (nowMs - lastMs)
        let remBudget :=
          match headDeadlineMs? with
          | some dl => if headDone then remTotal else dl - nowMs
          | none => remTotal
        let waitMs := Nat.max 1 (Nat.min 5000 (Nat.min remIdle (Nat.min remTotal remBudget)))
        match ← pollReadable fd waitMs.toUInt32 with
        | .error .eagain => pure ()
        | .error _ => return none
        | .ok () =>
          let chunk ← readStreamChunk fd 65536
          if chunk.isEmpty then
            sawEof.set true
            return none
          lastByte.set (← IO.monoMsNow)
          return some chunk
      return none
    close := discard <| closeFd fd
    eof := sawEof.get
    timedOut := sawTimeout.get
  }

/-- Return `(start, endExclusive)` byte ranges of every complete SSE event
    delimited by `\n\n` or `\r\n\r\n` in `body` starting from `fromOffset`. -/
private def sseCompleteFrameRanges (body : ByteArray) (fromOffset : Nat := 0)
    (scannedBytes : Nat := 0) : Array (Nat × Nat) := Id.run do
  let mut ranges : Array (Nat × Nat) := #[]
  let mut start := fromOffset
  let mut i := Nat.max fromOffset scannedBytes
  while i < body.size do
    if body[i]! == 10 &&
        ((i ≥ start + 1 && body[i - 1]! == 10) ||
         (i ≥ start + 2 && body[i - 1]! == 13 && body[i - 2]! == 10)) then
      ranges := ranges.push (start, i + 1)
      start := i + 1
    i := i + 1
  return ranges

private def jsonEventHasToolCall (jv : JVal) : Bool :=
  let hasOpenAiTool := ((jv.fieldArr? "choices").getD #[]).any fun c =>
    match (c.fieldOrNull "delta").fieldArr? "tool_calls" with
    | some arr => !arr.isEmpty
    | none => false
  let hasGeminiTool := ((jv.fieldArr? "candidates").getD #[]).any fun cand =>
    (((cand.fieldOrNull "content").fieldArr? "parts").getD #[]).any fun part =>
      match part.field? "functionCall" with
      | some .null | none => false
      | some _ => true
  let typ := (jv.fieldStr? "type").getD ""
  -- Only client-executed `tool_use` starts enter the tool-call buffer; server-side
  -- `server_tool_use` / `mcp_tool_use` `input_json_delta` frames must not block
  -- subsequent visible `text_delta` streaming.
  let hasAnthropicTool :=
    typ == "content_block_start" &&
      (jv.fieldOrNull "content_block").fieldStr? "type" == some "tool_use"
  let hasResponsesTool :=
    typ == "response.function_call_arguments.delta" ||
    typ == "response.function_call_arguments.done" ||
    ((typ == "response.output_item.added" || typ == "response.output_item.done") &&
      (jv.fieldOrNull "item").fieldStr? "type" == some "function_call")
  hasOpenAiTool || hasGeminiTool || hasAnthropicTool || hasResponsesTool

private def jsonEventCommitsVisibleOutput (jv : JVal) : Bool :=
  let openAiCommit := ((jv.fieldArr? "choices").getD #[]).any fun c =>
    let d := c.fieldOrNull "delta"
    !((d.fieldStr? "content").getD "").isEmpty ||
    !((d.fieldStr? "refusal").getD "").isEmpty ||
    (match d.field? "audio" with | some .null | none => false | some _ => true) ||
    (match d.field? "function_call" with | some .null | none => false | some _ => true)
  let geminiCommit := ((jv.fieldArr? "candidates").getD #[]).any fun cand =>
    (((cand.fieldOrNull "content").fieldArr? "parts").getD #[]).any fun part =>
      part.fieldBool? "thought" != some true && !((part.fieldStr? "text").getD "").isEmpty
  let typ := (jv.fieldStr? "type").getD ""
  let anthropicCommit :=
    typ == "content_block_delta" &&
    (jv.fieldOrNull "delta").fieldStr? "type" == some "text_delta" &&
    !(((jv.fieldOrNull "delta").fieldStr? "text").getD "").isEmpty
  let responsesCommit :=
    (typ == "response.output_text.delta" || typ == "response.refusal.delta") &&
    !((jv.fieldStr? "delta").getD "").isEmpty
  openAiCommit || geminiCommit || anthropicCommit || responsesCommit

private structure SseFrameSignals where
  commentOnly : Bool := false
  pingOnly : Bool := false
  model : Bool := false
  tool : Bool := false
  visible : Bool := false
  done : Bool := false

/-- Startup timing and the downstream replay fence recognize the same model events. -/
private def classifySseFrame (frame : String) : SseFrameSignals := Id.run do
  let mut signals : SseFrameSignals := {}
  let mut comment := false
  let mut otherLine := false
  let mut ping := false
  let mut namedPing := false
  let mut otherData := false
  for rawLine in frame.splitOn "\n" do
    let line := rawLine.trimAscii.toString
    if line.isEmpty then continue
    if line.startsWith ":" then
      comment := true
      continue
    otherLine := true
    if line.startsWith "event:" then
      namedPing := isSsePingEvent line
      if (line.drop 6).toString.trimAscii.toString == "error" then
        signals := { signals with model := true }
      continue
    if line.startsWith "id:" || line.startsWith "retry:" then continue
    if line.startsWith "data:" then
      let payload := (line.drop 5).toString.trimAscii.toString
      if payload.startsWith "[DONE]" then
        signals := { signals with model := true, done := true }
      else if let .ok jv := OrbBin.Json.parse payload then
        if jv.fieldStr? "type" == some "ping" then
          ping := true
          continue
        signals := { signals with
          model := signals.model || jsonEventIsStructuredModelPayload jv
          tool := signals.tool || jsonEventHasToolCall jv
          visible := signals.visible || jsonEventCommitsVisibleOutput jv }
    otherData := true
  let heartbeat := (ping && !otherData) || (namedPing && !signals.model && !signals.tool && !signals.visible)
  return { signals with commentOnly := comment && !otherLine, pingOnly := heartbeat }

/-- One upstream call that relays a 2xx body as it arrives. A non-2xx (or bodyless)
    reply is read whole so the failover logic sees the same `HttpsResponse` as before. -/
def streamingUpstreamRequest (isTls : Bool) (method host : String) (port : UInt16) (path : String)
    (headers : Array (String × String)) (body : ByteArray)
    (idleLimitMs : Nat := upstreamIdleLimitMs)
    (totalLimitMs : Nat := upstreamTotalLimitMs)
    (headDeadlineMs? : Option Nat := none)
    (bodyTimedOutRef? : Option (IO.Ref Bool) := none)
    (socksPort? : Option UInt16 := none)
    (throughFirstOutput : Bool := false)
    (onHead : IO Unit := pure ()) (onFirstOutput : IO Unit := pure ())
    (onKeepalive : IO Unit := pure ())
    (firstOutputTimedOut? : Option (IO.Ref Bool) := none) :
    IO (Except String (HttpsResponse × Option BodyPump)) := do
  if socksPort?.isSome && !isTls then return .error "vpn_requires_tls"
  let headCommitted ← IO.mkRef false
  let opened ← if isTls then
      openTlsUpstreamReader method host port path headers body idleLimitMs totalLimitMs headDeadlineMs? (some headCommitted) socksPort?
    else
      openLoopbackUpstreamReader method host port path headers body idleLimitMs totalLimitMs headDeadlineMs? (some headCommitted)
  let r ← match opened with
    | .ok r => pure r
    | .error e => return .error e
  match ← readUpstreamHead r with
  | .error e =>
    r.close
    return .error e
  | .ok (status, hdrs, isChunked, contentLen?, tail) =>
    onHead
    let isSse := ((lookupHeader? hdrs "content-type").getD "").toLower.startsWith "text/event-stream"
    let hasBody := status ≥ 200 && status < 300 && !isBodylessHttpResponse method status
    headCommitted.set (!(throughFirstOutput && hasBody))
    let framing := bodyFramingFor isChunked contentLen?
    if hasBody then
      return .ok ({ status, headers := hdrs, body := ByteArray.empty },
        some fun emit => do
          if !(← emit ByteArray.empty) then
            r.close
            return (ByteArray.empty, false)
          let pending ← IO.mkRef ByteArray.empty
          let skippingOversize ← IO.mkRef false
          let observed ← IO.mkRef false
          let markOutput := do
            observed.set true
            headCommitted.set true
            onFirstOutput
          let observe (piece : ByteArray) : IO Unit := do
            if piece.isEmpty || (← observed.get) then return
            if !isSse then return ← markOutput
            let previous ← pending.swap ByteArray.empty
            let scanned := previous.size
            let combined := previous ++ piece
            let mut consumed := 0
            for (start, stop) in sseCompleteFrameRanges combined (scannedBytes := scanned) do
              consumed := stop
              if ← skippingOversize.swap false then continue
              if stop - start > maxStreamCopyBytes then continue
              let some frame := String.fromUTF8? (combined.extract start stop) | continue
              let signals := classifySseFrame frame
              if signals.commentOnly || signals.pingOnly then onKeepalive
              if signals.tool || signals.visible then return ← markOutput
            if combined.size - consumed > maxStreamCopyBytes || (← skippingOversize.get) then
              skippingOversize.set true
              pending.set (combined.extract (combined.size - 2) combined.size)
            else if consumed == 0 then pending.set combined
            else pending.set (combined.extract consumed combined.size)
          let (copy, complete) ← pumpUpstreamBody r framing tail fun piece => do
            observe piece
            emit piece
          let timedOut := !complete && (← r.timedOut)
          if let some ref := firstOutputTimedOut? then
            ref.set (throughFirstOutput && timedOut && !(← observed.get))
          if let some ref := bodyTimedOutRef? then ref.set timedOut
          return (copy, complete))
    else
      let whole ← if isBodylessHttpResponse method status then do r.close; pure ByteArray.empty
        else (·.1) <$> pumpUpstreamBody r framing tail (fun _ => pure true)
      return .ok ({ status, headers := hdrs, body := whole }, none)

private def isCompleteToolArgsJson (raw : String) : Bool :=
  match OrbBin.Json.parse raw with
  | .ok (.obj _) => true
  | _ => false

private def completeToolCallBoundary? (body : ByteArray) : Option Nat := Id.run do
  let mut lastBoundary : Option Nat := none
  let mut openAiCalls : Array (Nat × Bool × String) := #[]
  let mut anthropicToolBlocks : Array (Nat × Bool × String × Bool × Bool) := #[]
  let mut responsesTools : Array (String × Bool) := #[]
  let mut geminiValid : Array Bool := #[]
  for (s, e) in sseCompleteFrameRanges body do
    let some frame := String.fromUTF8? (body.extract s e)
      | continue
    let mut updatedCall := false
    for rawLine in frame.splitOn "\n" do
      let trimmed := rawLine.trimAscii.toString
      if !trimmed.startsWith "data:" then continue
      let payload := (trimmed.drop 5).toString.trimAscii.toString
      if payload == "[DONE]" || payload.isEmpty then continue
      let .ok jv := OrbBin.Json.parse payload | continue
      let choices := (jv.fieldArr? "choices").getD #[]
      for choice in choices do
        let calls := ((choice.fieldOrNull "delta").fieldArr? "tool_calls").getD #[]
        for call in calls do
          let index := (call.fieldNat? "index").getD 0
          let (prevHasName, previous) :=
            match openAiCalls.find? (fun x => x.1 == index) with
            | some (_, hn, args) => (hn, args)
            | none => (false, "")
          let fnObj := call.fieldOrNull "function"
          let fragName := (fnObj.fieldStr? "name").getD ""
          let hasName := prevHasName || !fragName.trimAscii.toString.isEmpty
          let fragment := (fnObj.fieldStr? "arguments").getD ""
          let combined := previous ++ fragment
          openAiCalls := openAiCalls.filter (fun x => x.1 != index)
          openAiCalls := openAiCalls.push (index, hasName, combined)
          updatedCall := true
      let candidates := (jv.fieldArr? "candidates").getD #[]
      for candidate in candidates do
        let parts := ((candidate.fieldOrNull "content").fieldArr? "parts").getD #[]
        for part in parts do
          match part.field? "functionCall" with
          | none | some .null => pure ()
          | some functionCall =>
            let nameOk := functionCall.asObj?.isSome &&
              !((functionCall.fieldStr? "name").getD "").trimAscii.toString.isEmpty
            let argsOk := match functionCall.field? "args" with
              | none | some .null => true
              | some (.obj _) => true
              | some _ => false
            geminiValid := geminiValid.push (nameOk && argsOk)
            updatedCall := true
      if jv.fieldStr? "type" == some "content_block_start" then
        if (jv.fieldOrNull "content_block").fieldStr? "type" == some "tool_use" then
          let index := (jv.fieldNat? "index").getD 0
          let cb := jv.fieldOrNull "content_block"
          let hasName := !((cb.fieldStr? "name").getD "").trimAscii.toString.isEmpty
          let input := match cb.field? "input" with
            | some value => renderCompact value
            | none => ""
          anthropicToolBlocks := anthropicToolBlocks.filter (fun x => x.1 != index)
          anthropicToolBlocks := anthropicToolBlocks.push (index, hasName, input, false, false)
          updatedCall := true
      else if jv.fieldStr? "type" == some "content_block_delta" then
        let delta := jv.fieldOrNull "delta"
        if delta.fieldStr? "type" == some "input_json_delta" then
          let index := (jv.fieldNat? "index").getD 0
          if let some fragment := delta.fieldStr? "partial_json" then
            -- Ignore `input_json_delta` for blocks that were not started as client `tool_use`
            -- (e.g. `server_tool_use` / `mcp_tool_use`), and do not let an empty `""` delta
            -- wipe the placeholder `"{}"` of a zero-argument `tool_use`.
            if !fragment.isEmpty then
              if let some (_, hasName, prevBuf, hasDelta, stopped) := anthropicToolBlocks.find? (fun x => x.1 == index) then
                let nextBuf :=
                  if !hasDelta && (prevBuf.isEmpty || prevBuf == "{}") then fragment
                  else prevBuf ++ fragment
                anthropicToolBlocks := anthropicToolBlocks.filter (fun x => x.1 != index)
                anthropicToolBlocks := anthropicToolBlocks.push (index, hasName, nextBuf, true, stopped)
                updatedCall := true
      else if jv.fieldStr? "type" == some "content_block_stop" then
        let index := (jv.fieldNat? "index").getD 0
        if let some (_, hasName, buf, hasDelta, _) := anthropicToolBlocks.find? (fun x => x.1 == index) then
          anthropicToolBlocks := anthropicToolBlocks.filter (fun x => x.1 != index)
          anthropicToolBlocks := anthropicToolBlocks.push (index, hasName, buf, hasDelta, true)
          updatedCall := true
      else if jv.fieldStr? "type" == some "response.output_item.added" then
        let item := jv.fieldOrNull "item"
        if item.fieldStr? "type" == some "function_call" then
          let key :=
            match jv.fieldNat? "output_index" with
            | some oi => s!"idx:{oi}"
            | none =>
              ((item.fieldStr? "call_id").filter (!·.isEmpty)).orElse
                (fun _ => (item.fieldStr? "id").filter (!·.isEmpty)) |>.getD "idx:0"
          responsesTools := responsesTools.filter (fun (k, _) => k != key)
          responsesTools := responsesTools.push (key, false)
          updatedCall := true
      else if jv.fieldStr? "type" == some "response.output_item.done" then
        let item := jv.fieldOrNull "item"
        if item.fieldStr? "type" == some "function_call" then
          let key :=
            match jv.fieldNat? "output_index" with
            | some oi => s!"idx:{oi}"
            | none =>
              ((item.fieldStr? "call_id").filter (!·.isEmpty)).orElse
                (fun _ => (item.fieldStr? "id").filter (!·.isEmpty)) |>.getD "idx:0"
          let hasName := !((item.fieldStr? "name").getD "").trimAscii.toString.isEmpty
          let status := item.fieldStr? "status"
          let statusOk := status != some "incomplete" && status != some "failed"
          let args := (item.fieldStr? "arguments").getD ""
          let isDone := hasName && statusOk && isCompleteToolArgsJson args
          responsesTools := responsesTools.filter (fun (k, _) => k != key)
          responsesTools := responsesTools.push (key, isDone)
          updatedCall := true
    if updatedCall then
      let hasAny := !openAiCalls.isEmpty || !anthropicToolBlocks.isEmpty || !responsesTools.isEmpty || !geminiValid.isEmpty
      let allComplete :=
        openAiCalls.all (fun (_, hasName, a) => hasName && isCompleteToolArgsJson a) &&
        anthropicToolBlocks.all (fun (_, hasName, b, _, stopped) => hasName && stopped && isCompleteToolArgsJson b) &&
        responsesTools.all (fun (_, done) => done) &&
        geminiValid.all id
      if hasAny && allComplete then
        lastBoundary := some e
  return lastBoundary

private def isProviderReasoningBlock (jv : JVal) : Bool :=
  match jv with
  | .obj _ =>
    let typ := jv.fieldStr? "type"
    typ == some "reasoning" || typ == some "thinking" || typ == some "redacted_thinking" ||
    jv.fieldBool? "thought" == some true
  | _ => false

private def isProviderReasoningField (k : String) : Bool :=
  k == "reasoning_content" || k == "reasoning_details" || k == "encrypted_content" ||
  k == "reasoning_opaque" || k == "thought_signature" || k == "thoughtSignature" ||
  k == "thinking_blocks"

private partial def stripProviderReasoningPart : JVal → JVal
  | .arr xs => .arr (xs.filterMap fun x =>
      if isProviderReasoningBlock x then none
      else some (stripProviderReasoningPart x))
  | .obj fields => .obj (fields.filterMap fun (k, v) =>
      if isProviderReasoningField k then none
      else if k == "provider_specific_fields" then
        let cleaned := stripProviderReasoningPart v
        match cleaned with
        | .obj #[] => none
        | _ => some (k, cleaned)
      else if k == "content" || k == "parts" || k == "tool_calls" || k == "extra_content" || k == "google" then
        some (k, stripProviderReasoningPart v)
      else
        some (k, v))
  | other => other

private def stripProviderReasoningMessage (msg : JVal) : Option JVal :=
  if isProviderReasoningBlock msg then none
  else match msg with
    | .obj fields =>
      let hasToolCalls :=
        match (JVal.obj fields).fieldArr? "tool_calls" with
        | some arr => !arr.isEmpty
        | none => false
      let hadNonEmptyContentArr :=
        match (JVal.obj fields).fieldArr? "content" with
        | some arr => !arr.isEmpty
        | none => false
      let hadNonEmptyPartsArr :=
        match (JVal.obj fields).fieldArr? "parts" with
        | some arr => !arr.isEmpty
        | none => false
      let cleanedFields := fields.filterMap fun (k, v) =>
        if isProviderReasoningField k || k == "reasoning" then none
        else if k == "provider_specific_fields" then
          let cleaned := stripProviderReasoningPart v
          match cleaned with
          | .obj #[] => none
          | _ => some (k, cleaned)
        else if k == "content" || k == "parts" || k == "tool_calls" || k == "extra_content" || k == "google" then
          some (k, stripProviderReasoningPart v)
        else
          some (k, v)
      let outObj := JVal.obj cleanedFields
      let contentBecameEmpty := hadNonEmptyContentArr && ((outObj.fieldArr? "content").map Array.isEmpty).getD false
      let partsBecameEmpty := hadNonEmptyPartsArr && ((outObj.fieldArr? "parts").map Array.isEmpty).getD false
      if contentBecameEmpty || partsBecameEmpty then
        if hasToolCalls && contentBecameEmpty then
          some (.obj (cleanedFields.map fun (k, v) => if k == "content" then (k, .null) else (k, v)))
        else
          none
      else
        some outObj
    | other => some other

private def stripProviderReasoningJVal : JVal → JVal
  | .obj fields => .obj (fields.filterMap fun (k, v) =>
      if k == "messages" || k == "input" || k == "contents" then
        match v with
        | .arr xs => some (k, .arr (xs.filterMap stripProviderReasoningMessage))
        | _ => some (k, stripProviderReasoningPart v)
      else if k == "include" then
        match v with
        | .arr xs =>
          let kept := xs.filter fun item => item.asStr? != some "reasoning.encrypted_content"
          some (k, .arr kept)
        | _ => some (k, v)
      else
        some (k, v))
  | other => other

/-- Strip provider-bound reasoning (OpenAI encrypted reasoning items/include, Anthropic signed
    `thinking` / `redacted_thinking` blocks, Chat `reasoning_content` / `reasoning_details`,
    and Gemini `thought` / `thoughtSignature`) before switching to another chain target,
    without modifying tool-call `arguments` or `tool_use.input` payloads. -/
def stripProviderBoundReasoning (body : ByteArray) : ByteArray :=
  match String.fromUTF8? body with
  | some raw => match OrbBin.Json.parse raw with
    | .ok jv => (renderCompact (stripProviderReasoningJVal jv)).toUTF8
    | .error _ => body
  | none => body

private def extractResponsesId? (bytes : ByteArray) : Option String := Id.run do
  for (s, e) in sseCompleteFrameRanges bytes do
    let some frame := String.fromUTF8? (bytes.extract s e)
      | continue
    for rawLine in frame.splitOn "\n" do
      let trimmed := rawLine.trimAscii.toString
      if !trimmed.startsWith "data:" then continue
      let payload := (trimmed.drop 5).toString.trimAscii.toString
      if payload == "[DONE]" || payload.isEmpty then continue
      if let .ok jv := OrbBin.Json.parse payload then
        if let some rid := ((jv.fieldOrNull "response").fieldStr? "id").filter (!·.isEmpty) then
          return some rid
  return none

private def synthesizeToolCallClose (contentType : String) (emitted head : ByteArray) : ByteArray := Id.run do
  let mut isAnthropic := containsSubstring contentType.toLower "anthropic"
  let mut isResponses := false
  let mut isGemini := false
  for (s, e) in sseCompleteFrameRanges head do
    let some frame := String.fromUTF8? (head.extract s e)
      | continue
    for rawLine in frame.splitOn "\n" do
      let trimmed := rawLine.trimAscii.toString
      if !trimmed.startsWith "data:" then continue
      let payload := (trimmed.drop 5).toString.trimAscii.toString
      if payload == "[DONE]" || payload.isEmpty then continue
      if let .ok jv := OrbBin.Json.parse payload then
        let typ := (jv.fieldStr? "type").getD ""
        if typ == "content_block_start" || typ == "content_block_delta" || typ == "content_block_stop" then
          isAnthropic := true
        else if typ.startsWith "response." then
          isResponses := true
        else if ((jv.fieldArr? "candidates").getD #[]).any (fun cand =>
            (((cand.fieldOrNull "content").fieldArr? "parts").getD #[]).any (fun part =>
              (part.field? "functionCall").isSome)) then
          isGemini := true
  if isAnthropic then
    head ++ ("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\",\"stop_sequence\":null},\"usage\":{\"output_tokens\":0}}\n\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n".toUTF8)
  else if isResponses then
    let respId := ((extractResponsesId? emitted).orElse (fun _ => extractResponsesId? head)).getD "resp_recovered"
    head ++ (s!"event: response.completed\ndata: \{\"type\":\"response.completed\",\"response\":\{\"id\":{jsonEscape respId},\"status\":\"completed\"}}\n\n").toUTF8
  else if isGemini then
    head ++ ("data: {\"candidates\":[{\"finishReason\":\"STOP\"}]}\n\n".toUTF8)
  else
    head ++ ("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n".toUTF8)

/-- Keep a bounded prefix aligned to complete SSE event boundaries so head truncation
    never splits a `data:` line or multi-byte UTF-8 character and preserves opening
    frames (`message_start`, `response.created`) even when the first flush exceeds `maxBytes`. -/
private def trimHeadToCompleteSseFrames (buf : ByteArray) (maxBytes : Nat) : ByteArray := Id.run do
  let limit := Nat.min buf.size maxBytes
  let mut lastEnd := 0
  for (_, e) in sseCompleteFrameRanges buf do
    if e ≤ limit then lastEnd := e else break
  return buf.extract 0 lastEnd

/-- Keep a bounded trailing suffix aligned to complete SSE event boundaries so
    long (> `maxCopyBytes`) incrementally streamed replies still preserve terminal
    `finish_reason` / `usage` frames for `classifyProxyStreamOutcome` and accounting. -/
private def trimTailToCompleteSseFrames (buf : ByteArray) (maxBytes : Nat) : ByteArray :=
  if buf.size ≤ maxBytes then buf
  else
    let dropTarget := buf.size - maxBytes
    match (sseCompleteFrameRanges buf).find? (fun (_, e) => e ≥ dropTarget) with
    | some (_, e) => buf.extract e buf.size
    | none => ByteArray.empty

private def renderCompactSseSummary (hasFinish hasError : Bool) (input output cacheCreate cacheRead reasoning : Nat) : ByteArray :=
  if hasError then
    "data: {\"error\":\"stream_error\"}\n\n".toUTF8
  else if !hasFinish && input + output + cacheCreate + cacheRead == 0 then
    ByteArray.empty
  else
    let usageFields : Array (String × JVal) :=
      if input + output + cacheCreate + cacheRead == 0 then #[]
      else #[("usage", .obj #[
        ("input_tokens", .nat (input + cacheRead)),
        ("output_tokens", .nat output),
        ("cache_creation_input_tokens", .nat cacheCreate),
        ("cache_read_input_tokens", .nat cacheRead),
        ("input_tokens_details", .obj #[("cached_tokens", .nat cacheRead)]),
        ("output_tokens_details", .obj #[("reasoning_tokens", .nat reasoning)])
      ])]
    let finishFields : Array (String × JVal) :=
      if hasFinish then
        #[("choices", .arr #[.obj #[("delta", .obj #[]), ("finish_reason", .str "stop")]])]
      else #[]
    (s!"data: {renderCompact (.obj (finishFields ++ usageFields))}\n\n").toUTF8

private def extractUsageTupleOfObject (u : JVal) : Nat × Nat × Nat × Nat × Nat :=
  let detail (obj key : String) : Nat := ((u.field? obj).bind (·.fieldNat? key)).getD 0
  let cachedInPrompt := Nat.max (detail "prompt_tokens_details" "cached_tokens") (detail "input_tokens_details" "cached_tokens")
  let anthropicCacheRead := (u.fieldNat? "cache_read_input_tokens").getD 0
  let rawInput := ((u.fieldNat? "input_tokens").orElse (fun _ => u.fieldNat? "prompt_tokens")).getD 0
  let input := rawInput - Nat.min rawInput cachedInPrompt
  let output := ((u.fieldNat? "output_tokens").orElse (fun _ => u.fieldNat? "completion_tokens")).getD 0
  let cacheCreate := (u.fieldNat? "cache_creation_input_tokens").getD 0
  let cacheRead := Nat.max cachedInPrompt anthropicCacheRead
  let reasoning := Nat.max (detail "completion_tokens_details" "reasoning_tokens") (detail "output_tokens_details" "reasoning_tokens")
  (input, output, cacheCreate, cacheRead, reasoning)

private def mergeUsageTuples (a b : Nat × Nat × Nat × Nat × Nat) : Nat × Nat × Nat × Nat × Nat :=
  (Nat.max a.1 b.1, Nat.max a.2.1 b.2.1, Nat.max a.2.2.1 b.2.2.1,
   Nat.max a.2.2.2.1 b.2.2.2.1, Nat.max a.2.2.2.2 b.2.2.2.2)

private def extractUsageTupleOfEvent (jv : JVal) : Nat × Nat × Nat × Nat × Nat := Id.run do
  let checkUsageMeta (metaObj : JVal) : Nat × Nat × Nat × Nat × Nat :=
    let cached := (metaObj.fieldNat? "cachedContentTokenCount").getD 0
    let thought := (metaObj.fieldNat? "thoughtsTokenCount").getD 0
    let prompt := (metaObj.fieldNat? "promptTokenCount").getD 0
    let cand := (metaObj.fieldNat? "candidatesTokenCount").getD 0
    (prompt - Nat.min prompt cached, cand + thought, 0, cached, thought)
  if let some usageMeta := (jv.fieldOrNull "response").field? "usageMetadata" then
    return checkUsageMeta usageMeta
  if let some usageMeta := jv.field? "usageMetadata" then
    return checkUsageMeta usageMeta
  let fromField (holder : JVal) : Nat × Nat × Nat × Nat × Nat :=
    ((holder.field? "usage").map extractUsageTupleOfObject).getD (0, 0, 0, 0, 0)
  return #["message", "response"].foldl
    (fun acc key => mergeUsageTuples acc (((jv.field? key).map fromField).getD (0, 0, 0, 0, 0)))
    (fromField jv)

/-- Condense a single complete SSE frame larger than `tailCap` (e.g. an OpenAI Responses
    `response.completed` embedding a large `output` array or a Gemini frame carrying a large
    `functionCall`) into a compact canonical SSE summary frame preserving finish, error, and usage. -/
private def summarizeOversizedCompleteSseFrame (frame : ByteArray) : ByteArray := Id.run do
  let some text := String.fromUTF8? frame
    | return ByteArray.empty
  let mut hasFinish := false
  let mut hasError := false
  let mut acc : Nat × Nat × Nat × Nat × Nat := (0, 0, 0, 0, 0)
  for rawLine in text.splitOn "\n" do
    let line := rawLine.trimAscii.toString
    if !line.startsWith "data:" then continue
    let payload := (line.drop 5).toString.trimAscii.toString
    if payload == "[DONE]" || payload.isEmpty then continue
    if payload.startsWith "[DONE]" then
      if !(payload.drop 6).toString.trimAscii.toString.isEmpty then
        hasError := true
    else
      match OrbBin.Json.parse payload with
      | .ok jv =>
        if jsonFieldIndicatesError jv then hasError := true
        if jsonEventHasTerminalFinish jv then hasFinish := true
        acc := mergeUsageTuples acc (extractUsageTupleOfEvent jv)
      | .error _ =>
        if containsSubstring payload "[DONE]" || containsSubstring payload "\"error\"" ||
           containsSubstring payload "\"choices\"" || containsSubstring payload "\"tool_calls\"" ||
           containsSubstring payload "\"delta\"" then
          hasError := true
  return renderCompactSseSummary hasFinish hasError acc.1 acc.2.1 acc.2.2.1 acc.2.2.2.1 acc.2.2.2.2

/-- Extract a balanced `{...}` JSON object immediately following `"<key>" <ws>* : <ws>*`
    scanning right-to-left across occurrences so a later string value equal to `key`
    (e.g. `"metadata":{"category":"usage"}`) does not hide the real `"usage":{...}` object. -/
private def extractBalancedFieldObject? (text key : String) : Option JVal := Id.run do
  let needle := s!"\"{key}\""
  let parts := (text.splitOn needle).toArray
  if parts.size ≤ 1 then return none
  let mut idx := parts.size - 1
  while idx ≥ 1 do
    let bytes := parts[idx]!.toUTF8
    let mut i := 0
    while i < bytes.size && (bytes[i]! == 32 || bytes[i]! == 9 || bytes[i]! == 10 || bytes[i]! == 13) do
      i := i + 1
    if i < bytes.size && bytes[i]! == 58 then
      i := i + 1
      while i < bytes.size && (bytes[i]! == 32 || bytes[i]! == 9 || bytes[i]! == 10 || bytes[i]! == 13) do
        i := i + 1
      if i < bytes.size && bytes[i]! == 123 then
        let start := i
        let mut depth : Nat := 0
        let mut inStr := false
        let mut escaped := false
        while i < bytes.size do
          let b := bytes[i]!
          if inStr then
            if escaped then escaped := false
            else if b == 92 then escaped := true
            else if b == 34 then inStr := false
          else
            if b == 34 then inStr := true
            else if b == 123 then depth := depth + 1
            else if b == 125 then
              depth := depth - 1
              if depth == 0 then
                let slice := (String.fromUTF8? (bytes.extract start (i + 1))).getD ""
                if let .ok jv := OrbBin.Json.parse slice then
                  return some jv
                break
          i := i + 1
    idx := idx - 1
  return none

/-- Extract JSON string values following `"<key>" <ws>* : <ws>* "..."` in a bounded chunk. -/
private def extractFieldStringValues (text key : String) : Array String := Id.run do
  let needle := s!"\"{key}\""
  let parts := (text.splitOn needle).toArray
  if parts.size ≤ 1 then return #[]
  let mut vals : Array String := #[]
  for idx in [1:parts.size] do
    let bytes := parts[idx]!.toUTF8
    let mut i := 0
    while i < bytes.size && (bytes[i]! == 32 || bytes[i]! == 9 || bytes[i]! == 10 || bytes[i]! == 13) do
      i := i + 1
    if i < bytes.size && bytes[i]! == 58 then
      i := i + 1
      while i < bytes.size && (bytes[i]! == 32 || bytes[i]! == 9 || bytes[i]! == 10 || bytes[i]! == 13) do
        i := i + 1
      if i < bytes.size && bytes[i]! == 34 then
        let start := i
        i := i + 1
        let mut escaped := false
        while i < bytes.size do
          let b := bytes[i]!
          if escaped then escaped := false
          else if b == 92 then escaped := true
          else if b == 34 then
            let rawLit := (String.fromUTF8? (bytes.extract start (i + 1))).getD ""
            if let .ok (.str s) := OrbBin.Json.parse rawLit then
              vals := vals.push s.trimAscii.toString
            break
          i := i + 1
  return vals

/-- Detect a JSON `"error" <ws>* : <ws>* <truthy>` field (object, array, `true`, or non-empty string),
    matching `jsonFieldIndicatesError` without requiring the full oversized frame in memory. -/
private def hasTruthyErrorField (text : String) : Bool := Id.run do
  let parts := (text.splitOn "\"error\"").toArray
  if parts.size ≤ 1 then return false
  for idx in [1:parts.size] do
    let bytes := parts[idx]!.toUTF8
    let mut i := 0
    while i < bytes.size && (bytes[i]! == 32 || bytes[i]! == 9 || bytes[i]! == 10 || bytes[i]! == 13) do
      i := i + 1
    if i < bytes.size && bytes[i]! == 58 then
      i := i + 1
      while i < bytes.size && (bytes[i]! == 32 || bytes[i]! == 9 || bytes[i]! == 10 || bytes[i]! == 13) do
        i := i + 1
      if i < bytes.size then
        let b := bytes[i]!
        if b == 123 || b == 91 || b == 116 then -- '{', '[', 't' (true)
          return true
        if b == 34 then -- string: non-empty after trim
          let start := i
          i := i + 1
          let mut escaped := false
          while i < bytes.size do
            let cb := bytes[i]!
            if escaped then escaped := false
            else if cb == 92 then escaped := true
            else if cb == 34 then
              let rawLit := (String.fromUTF8? (bytes.extract start (i + 1))).getD ""
              if let .ok (.str s) := OrbBin.Json.parse rawLit then
                if !s.trimAscii.toString.isEmpty then
                  return true
              break
            i := i + 1
  return false

/-- Decode a bounded byte slice that may start or end mid-UTF-8 codepoint across arbitrary
    TCP chunk or rolling-window boundaries. -/
private def utf8SafeSlice (bytes : ByteArray) : String := Id.run do
  if let some s := String.fromUTF8? bytes then
    return s
  let mut lo := 0
  while lo < bytes.size && (bytes[lo]! &&& 0xC0) == 0x80 do
    lo := lo + 1
  let mut hi := bytes.size
  let mut back := 0
  while hi > lo && back < 4 do
    if let some s := String.fromUTF8? (bytes.extract lo hi) then
      return s
    hi := hi - 1
    back := back + 1
  return (String.fromUTF8? (bytes.extract lo hi)).getD ""

/-- Heuristic metadata scan on a bounded chunk of an active `> maxCopyBytes` single SSE frame. -/
private def scanOversizedFrameChunk (chunk : ByteArray) : Bool × Bool × (Nat × Nat × Nat × Nat × Nat) := Id.run do
  let text := utf8SafeSlice chunk
  let mut hasError := hasTruthyErrorField text
  let mut hasFinish := false
  for t in extractFieldStringValues text "type" do
    if t == "error" || t == "response.failed" || t == "response.incomplete" then
      hasError := true
    else if t == "message_stop" || t == "response.completed" then
      hasFinish := true
  for fr in extractFieldStringValues text "finish_reason" do
    if fr == "error" || fr == "network_error" then
      hasError := true
    else if !fr.isEmpty && fr != "null" then
      hasFinish := true
  for sr in extractFieldStringValues text "stop_reason" do
    if !sr.isEmpty && sr != "null" then
      hasFinish := true
  for gr in extractFieldStringValues text "finishReason" do
    if !gr.isEmpty && gr != "null" && gr != "FINISH_REASON_UNSPECIFIED" then
      hasFinish := true
  let mut usage : Nat × Nat × Nat × Nat × Nat := (0, 0, 0, 0, 0)
  if let some uObj := extractBalancedFieldObject? text "usage" then
    usage := mergeUsageTuples usage (extractUsageTupleOfObject uObj)
  if let some mObj := extractBalancedFieldObject? text "usageMetadata" then
    usage := mergeUsageTuples usage (extractUsageTupleOfEvent (.obj #[("usageMetadata", mObj)]))
  return (hasFinish, hasError, usage)

/-- Compute `(flushEnd, sawCommit, sawModel)` across complete SSE events in `body`:
    - Stops before the first tool-call frame so tool-call suffixes stay in the
      recovery buffer for R30 clean close or pre-commit retry.
    - Stops before a `[DONE]` frame, which is released only by the end-of-stream
      classification (`recoverBufferedStream`).
    - Flushes complete visible output deltas (OpenAI Chat, Anthropic Messages,
      OpenAI Responses, Gemini) immediately without waiting for upstream EOF.
    - Once already committed (`alreadyCommitted || sawCommit`), flushes subsequent
      non-tool-call frames immediately as well.
    - Leading SSE keepalive comments flush immediately without committing or
      disabling model recovery. -/
private structure CommittingScanCursor where
  frameStart   : Nat := 0
  scannedBytes : Nat := 0
  sawModel     : Bool := false
  halted       : Bool := false
  deriving Inhabited

/-- Incremental O(1)-per-chunk step matching `committingPrefixBoundary` across growing SSE buffers:
    each complete frame is sliced, UTF-8-validated, and classified at most once, and scanning stops
    as soon as a hold frame (`tool` / `done` / invalid UTF-8) is reached. -/
private def committingPrefixBoundaryStep
    (body : ByteArray) (alreadyCommitted : Bool) (cur : CommittingScanCursor) :
    Nat × Bool × Bool × CommittingScanCursor := Id.run do
  if cur.halted then
    return (0, false, cur.sawModel, cur)
  let mut flushEnd := 0
  let mut sawCommit := false
  let mut sawModel := cur.sawModel
  let mut nextFrameStart := cur.frameStart
  let mut halted := false
  for (s, e) in sseCompleteFrameRanges body (fromOffset := cur.frameStart) (scannedBytes := cur.scannedBytes) do
    let some frame := String.fromUTF8? (body.extract s e)
      | halted := true; break
    let signals := classifySseFrame frame
    if signals.commentOnly then
      if alreadyCommitted || sawCommit || flushEnd == s then
        flushEnd := e
      nextFrameStart := e
      continue
    if signals.model || signals.pingOnly then sawModel := true
    -- `[DONE]` tells the client the reply is complete. It stays in the recovery buffer until the
    -- end-of-stream classification confirms a terminal finish, so a relay that closes a truncated
    -- reply with `[DONE]` cannot make the client accept partial output as a finished turn.
    if signals.tool || signals.done then
      halted := true
      break
    if signals.visible then
      sawCommit := true
      flushEnd := e
    else if alreadyCommitted || sawCommit then
      flushEnd := e
    nextFrameStart := e
  let nextScanned := if halted then nextFrameStart else body.size
  let nextCur : CommittingScanCursor :=
    if flushEnd > 0 then
      { frameStart := nextFrameStart - flushEnd
        scannedBytes := nextScanned - flushEnd
        sawModel := sawModel
        halted := halted }
    else
      { frameStart := nextFrameStart
        scannedBytes := nextScanned
        sawModel := sawModel
        halted := halted }
  return (flushEnd, sawCommit, sawModel, nextCur)

private def committingPrefixBoundary (body : ByteArray) (alreadyCommitted : Bool) : Nat × Bool × Bool :=
  let (flushEnd, sawCommit, sawModel, _) := committingPrefixBoundaryStep body alreadyCommitted {}
  (flushEnd, sawCommit, sawModel)

/-- The one SSE frame that tells a Chat Completions client its reply was cut. -/
def streamCutErrorFrame (timedOut : Bool) : String :=
  let (code, message) :=
    if timedOut then
      ("upstream_idle_timeout", "upstream_idle_timeout: the upstream provider stopped sending data before the reply finished")
    else
      ("stream_incomplete", "stream_incomplete: upstream stream ended without a finish_reason")
  -- The tag carries the code to Core's turn settlement: clients report a stream error frame by
  -- its message alone (`docs/specs/typed-errors.md`).
  let message := s!"{Orb.ErrorCode.tag code} {message}"
  s!"data: \{\"error\":\{\"message\":{jsonEscape message},\"type\":\"upstream_error\",\"code\":{jsonEscape code}}}\n\n"

/-- Tail sent to the client when a streamed reply ends without recovery (`stream_incomplete` or
    `upstream_idle_timeout`).

    For an OpenAI Chat Completions stream it forwards the held complete frames without `[DONE]`,
    drops a trailing partial frame, and appends one explicit error frame naming the cause. The
    client then reports a failed request instead of treating truncated output as a finished reply,
    and the mission-level transient classifier (`stream_incomplete` / `idle_timeout`) can retry the
    turn. Other protocols (Anthropic Messages, OpenAI Responses, Gemini) mark completion with their
    own terminal events, so their held bytes are forwarded unchanged. -/
def streamCutTail (contentType : String) (emitted buffered : ByteArray) (timedOut : Bool) : ByteArray := Id.run do
  if containsSubstring contentType.toLower "anthropic" then return buffered
  let mut sawChat := false
  let mut otherProtocol := false
  for part in #[emitted, buffered] do
    for (s, e) in sseCompleteFrameRanges part do
      let some frame := String.fromUTF8? (part.extract s e)
        | continue
      for rawLine in frame.splitOn "\n" do
        let trimmed := rawLine.trimAscii.toString
        if !trimmed.startsWith "data:" then continue
        let payload := (trimmed.drop 5).toString.trimAscii.toString
        if payload.isEmpty || payload.startsWith "[DONE]" then continue
        if let .ok jv := OrbBin.Json.parse payload then
          let typ := (jv.fieldStr? "type").getD ""
          if (jv.field? "choices").isSome then
            sawChat := true
          if typ.startsWith "response." || typ.startsWith "message_" || typ.startsWith "content_block_" ||
              (jv.field? "candidates").isSome then
            otherProtocol := true
  if !sawChat || otherProtocol then return buffered
  -- A reply that already carries its terminal finish is complete for the client even when the
  -- transport framing ended uncleanly; forward it as received.
  if classifyProxyStreamOutcome contentType true (emitted ++ buffered) true false == "ok" then return buffered
  let mut kept := ByteArray.empty
  for (s, e) in sseCompleteFrameRanges buffered do
    let isDone := match String.fromUTF8? (buffered.extract s e) with
      | some frame => (frame.splitOn "\n").any fun rawLine =>
          let trimmed := rawLine.trimAscii.toString
          trimmed.startsWith "data:" && ((trimmed.drop 5).toString.trimAscii.toString).startsWith "[DONE]"
      | none => false
    if !isDone then
      kept := kept ++ buffered.extract s e
  kept ++ (streamCutErrorFrame timedOut).toUTF8

def recoverBufferedStream
    (contentType : String)
    (initial : BodyPump)
    (releaseInitial : IO Unit)
    (retry : Nat → IO (Option BodyPump))
    (bodyTimedOutRef? : Option (IO.Ref Bool))
    (emit : BodyEmit)
    (initiallyCommitted : Bool := false)
    (maxCopyBytes : Nat := maxStreamCopyBytes)
    (probeRecovery? : Option (IO (Bool × Bool × Bool)) := none)
    (maxRetries : Nat := 2) : IO (ByteArray × Bool) := do
  let mut retriesUsed : Nat := 0
  let mut pump := initial
  let mut result : Option (ByteArray × Bool) := none
  let tailCap := Nat.min 65536 (maxCopyBytes / 2)
  let headCap := maxCopyBytes - tailCap
  let emittedHeadRef ← IO.mkRef ByteArray.empty
  let emittedTailRef ← IO.mkRef ByteArray.empty
  let tailCarryRef ← IO.mkRef ByteArray.empty
  let oversizedActiveRef ← IO.mkRef false
  let oversizedFinishRef ← IO.mkRef false
  let oversizedErrorRef ← IO.mkRef false
  let oversizedUsageRef ← IO.mkRef ((0, 0, 0, 0, 0) : Nat × Nat × Nat × Nat × Nat)
  let oversizedWindowRef ← IO.mkRef ByteArray.empty
  let truncatedRef ← IO.mkRef false
  let committedRef ← IO.mkRef initiallyCommitted
  let appendTailFrame (frame : ByteArray) : IO Unit := do
    if frame.isEmpty then return
    let compact :=
      if frame.size ≤ tailCap then frame
      else summarizeOversizedCompleteSseFrame frame
    if !compact.isEmpty then
      emittedTailRef.modify fun oldTail =>
        trimTailToCompleteSseFrames (oldTail ++ compact) tailCap
  let feedOversizedBytes (bytes : ByteArray) : IO Unit := do
    let prevWin ← oversizedWindowRef.get
    let merged := prevWin ++ bytes
    let (fin, err, u) := scanOversizedFrameChunk merged
    if fin then oversizedFinishRef.set true
    if err then oversizedErrorRef.set true
    oversizedUsageRef.modify (fun cur => mergeUsageTuples cur u)
    let keep := Nat.min 8192 merged.size
    let mut startIdx := merged.size - keep
    while startIdx < merged.size && (merged[startIdx]! &&& 0xC0) == 0x80 do
      startIdx := startIdx + 1
    oversizedWindowRef.set (merged.extract startIdx merged.size)
  let flushOversizedSummary : IO Unit := do
    let fin ← oversizedFinishRef.get
    let err ← oversizedErrorRef.get
    let u ← oversizedUsageRef.get
    let summary := renderCompactSseSummary fin err u.1 u.2.1 u.2.2.1 u.2.2.2.1 u.2.2.2.2
    if !summary.isEmpty then
      emittedTailRef.modify fun oldTail =>
        trimTailToCompleteSseFrames (oldTail ++ summary) tailCap
    oversizedActiveRef.set false
    oversizedFinishRef.set false
    oversizedErrorRef.set false
    oversizedUsageRef.set (0, 0, 0, 0, 0)
    oversizedWindowRef.set ByteArray.empty
  let ingestTruncatedTail (chunk : ByteArray) : IO Unit := do
    if chunk.isEmpty then return
    let mut work := chunk
    if ← oversizedActiveRef.get then
      let prevWin ← oversizedWindowRef.get
      let probe := (if prevWin.size ≥ 2 then prevWin.extract (prevWin.size - 2) prevWin.size else prevWin) ++ work
      let prefixLen := if prevWin.size ≥ 2 then 2 else prevWin.size
      let ranges := sseCompleteFrameRanges probe
      if let some (_, endInProbe) := ranges[0]? then
        let endInWork := endInProbe - Nat.min endInProbe prefixLen
        feedOversizedBytes (work.extract 0 endInWork)
        flushOversizedSummary
        work := work.extract endInWork work.size
      else
        feedOversizedBytes work
        return
    if work.isEmpty then return
    let prevCarry ← tailCarryRef.swap ByteArray.empty
    let scanned := prevCarry.size
    let combined := prevCarry ++ work
    let ranges := sseCompleteFrameRanges combined (scannedBytes := scanned)
    let mut consumed := 0
    for (s, e) in ranges do
      appendTailFrame (combined.extract s e)
      consumed := e
    let rem := combined.extract consumed combined.size
    if rem.size > tailCap then
      tailCarryRef.set ByteArray.empty
      oversizedActiveRef.set true
      oversizedFinishRef.set false
      oversizedErrorRef.set false
      oversizedUsageRef.set (0, 0, 0, 0, 0)
      oversizedWindowRef.set ByteArray.empty
      feedOversizedBytes rem
    else
      tailCarryRef.set rem
  let readEmittedCopy : IO ByteArray := do
    let head ← emittedHeadRef.get
    if !(← truncatedRef.get) then
      return head
    let mut tail ← emittedTailRef.get
    if ← oversizedActiveRef.get then
      let fin ← oversizedFinishRef.get
      let err ← oversizedErrorRef.get
      let u ← oversizedUsageRef.get
      let summary := renderCompactSseSummary fin err u.1 u.2.1 u.2.2.1 u.2.2.2.1 u.2.2.2.2
      if !summary.isEmpty then
        tail := trimTailToCompleteSseFrames (tail ++ summary) tailCap
    let carry ← tailCarryRef.get
    if !carry.isEmpty then
      let carrySummary := summarizeOversizedCompleteSseFrame carry
      if !carrySummary.isEmpty then
        tail := trimTailToCompleteSseFrames (tail ++ carrySummary) tailCap
    return head ++ tail
  let recordEmit : BodyEmit := fun piece => do
    let clientOpen ← emit piece
    if clientOpen && !piece.isEmpty then
      if !(← truncatedRef.get) then
        let old ← emittedHeadRef.swap ByteArray.empty
        if old.size + piece.size ≤ headCap then
          emittedHeadRef.set (old ++ piece)
        else
          truncatedRef.set true
          let combined := old ++ piece
          let head := trimHeadToCompleteSseFrames combined headCap
          emittedHeadRef.set head
          ingestTruncatedTail (combined.extract head.size combined.size)
      else
        ingestTruncatedTail piece
    pure clientOpen
  while result.isNone do
    let bufferRef ← IO.mkRef ByteArray.empty
    let scanCursorRef ← IO.mkRef ({} : CommittingScanCursor)
    let modeRef : IO.Ref (Option Bool) ← IO.mkRef none
    let downstreamOpenRef ← IO.mkRef true
    let firstAttempt := retriesUsed == 0
    let pumpResult ← try
      pump (fun piece => do
        if !(← downstreamOpenRef.get) then
          return false
        if piece.isEmpty then
          let clientOpen ← recordEmit piece
          downstreamOpenRef.set clientOpen
          return clientOpen
        match ← modeRef.get with
        | some false =>
          let clientOpen ← recordEmit piece
          downstreamOpenRef.set clientOpen
          return clientOpen
        | _ =>
          let buffered ← bufferRef.swap ByteArray.empty
          if buffered.size + piece.size > maxCopyBytes then
            -- Once the bounded analysis buffer is full, stop trying to recover this
            -- attempt. Flush it exactly once and relay the rest without duplication.
            modeRef.set (some false)
            committedRef.set true
            let firstOpen ← recordEmit buffered
            if !firstOpen then
              downstreamOpenRef.set false
              return false
            let clientOpen ← recordEmit piece
            downstreamOpenRef.set clientOpen
            return clientOpen
          let nextBuffer := buffered ++ piece
          let alreadyCommitted ← committedRef.get
          let cur ← scanCursorRef.get
          let (boundary, sawCommit, sawModel, nextCur) :=
            committingPrefixBoundaryStep nextBuffer alreadyCommitted cur
          scanCursorRef.set nextCur
          if sawModel || sawCommit then
            modeRef.set (some true)
          if sawCommit then
            committedRef.set true
          if boundary > 0 then
            bufferRef.set (nextBuffer.extract boundary nextBuffer.size)
            let clientOpen ← recordEmit (nextBuffer.extract 0 boundary)
            downstreamOpenRef.set clientOpen
            return clientOpen
          bufferRef.set nextBuffer
          if (← modeRef.get).isNone then
            let text := (String.fromUTF8? nextBuffer).getD ""
            let model := containsSubstring text "\"choices\"" ||
              containsSubstring text "\"candidates\"" ||
              containsSubstring text "\"tool_calls\"" ||
              containsSubstring text "\"response\"" ||
              containsSubstring text "\"message_start\"" ||
              containsSubstring text "\"content_block_start\"" ||
              containsSubstring text "\"content_block_delta\"" ||
              containsSubstring text "\"functionCall\"" ||
              containsSubstring text "\"prompt_filter_results\"" ||
              containsSubstring text "\"error\"" ||
              containsSubstring text "event: error" ||
              containsSubstring text "[DONE]"
            if model then
              modeRef.set (some true)
            else if text.contains "\n\n" || text.contains "\r\n\r\n" then
              -- An unrecognized complete SSE frame is safe to relay as-is. Holding
              -- only the first frame avoids replay while preserving event latency.
              modeRef.set (some false)
              committedRef.set true
              let clientOpen ← recordEmit nextBuffer
              bufferRef.set ByteArray.empty
              downstreamOpenRef.set clientOpen
              return clientOpen
          downstreamOpenRef.get)
      finally
        if firstAttempt then
          releaseInitial
    let (_, complete) := pumpResult
    let buffered ← bufferRef.get
    if !(← downstreamOpenRef.get) then
      result := some (← readEmittedCopy, false)
      continue
    if (← modeRef.get) == some false then
      result := some (← readEmittedCopy, complete)
      continue
    if (← modeRef.get) == none && complete && !containsSubstring contentType.toLower "text/event-stream" then
      discard <| recordEmit buffered
      result := some (← readEmittedCopy, true)
      continue
    let emitted ← readEmittedCopy
    let committed ← committedRef.get
    let streamStatus := classifyProxyStreamOutcome contentType true
      (emitted ++ buffered) complete false
    let cutTail (sent held : ByteArray) : IO ByteArray := do
      let timedOut ← match bodyTimedOutRef? with
        | some ref => ref.get
        | none => pure false
      return streamCutTail contentType sent held timedOut
    if complete && streamStatus == "ok" then
      discard <| recordEmit buffered
      if let some ref := bodyTimedOutRef? then
        ref.set false
      result := some (← readEmittedCopy, true)
    else
      let completeCalls : UInt32 := if (completeToolCallBoundary? buffered).isSome then 1 else 0
      let commBit : UInt8 := if committed then 1 else 0
      let (sameAvail, nextAvail, ctxFits) ← match probeRecovery? with
        | some probe => probe
        | none => pure (retriesUsed == 0, retriesUsed < maxRetries, true)
      let ending := Orb.Kernel.streamRecoveryStep
        1 commBit completeCalls retriesUsed.toUInt32 maxRetries.toUInt32
        (if sameAvail then 1 else 0)
        (if nextAvail then 1 else 0)
        (if ctxFits then 1 else 0)
      let code := ending &&& 0xFF
      if code == 3 then
        let some boundary := completeToolCallBoundary? buffered
          | result := some (← readEmittedCopy, false); continue
        let clean := synthesizeToolCallClose contentType emitted (buffered.extract 0 boundary)
        discard <| recordEmit clean
        if let some ref := bodyTimedOutRef? then
          ref.set false
        result := some (← readEmittedCopy, true)
      else if code == 1 then
        match ← retry 0 with
        | some nextPump =>
          retriesUsed := retriesUsed + 1
          pump := nextPump
        | none =>
          -- Same provider could not reopen; re-query the kernel with same-provider exhausted
          -- so any switch to the next chain target still passes context-size and strip gates.
          let (_, nextAvail2, ctxFits2) ← match probeRecovery? with
            | some probe => probe
            | none => pure (false, retriesUsed < maxRetries, true)
          let ending2 := Orb.Kernel.streamRecoveryStep
            1 commBit completeCalls retriesUsed.toUInt32 maxRetries.toUInt32
            0 (if nextAvail2 then 1 else 0) (if ctxFits2 then 1 else 0)
          if (ending2 &&& 0xFF) == 2 && (ending2 &&& 256) != 0 then
            match ← retry 1 with
            | some nextPump =>
              retriesUsed := retriesUsed + 1
              pump := nextPump
            | none =>
              discard <| recordEmit (← cutTail emitted buffered)
              result := some (← readEmittedCopy, false)
          else
            discard <| recordEmit (← cutTail emitted buffered)
            result := some (← readEmittedCopy, false)
      else if code == 2 && (ending &&& 256) != 0 then
        let mut next ← retry 1
        if next.isNone then
          -- A context-fitting alternate can lose its pacing slot before it opens.
          -- Recheck the shared deadline and warm-retry gate after scanning alternates.
          if let some probe := probeRecovery? then
            let (warmAvailable, _, _) ← probe
            let warm := Orb.Kernel.streamRecoveryStep
              1 commBit completeCalls retriesUsed.toUInt32 maxRetries.toUInt32
              (if warmAvailable then 1 else 0) 0 0
            if (warm &&& 0xFF) == 1 then
              next ← retry 0
        match next with
        | some nextPump =>
          retriesUsed := retriesUsed + 1
          pump := nextPump
        | none =>
          discard <| recordEmit (← cutTail emitted buffered)
          result := some (← readEmittedCopy, false)
      else
        discard <| recordEmit (← cutTail emitted buffered)
        result := some (← readEmittedCopy, false)
  return result.get!

/-- Resolve the chosen credential on each transport open, including a stream retry. -/
abbrev ResolveAccountTransport := ProviderTarget → IO (Except String (Option UInt16))

private def openAccountRequest (resolve : ResolveAccountTransport) (target : ProviderTarget)
    (stream tls : Bool) (method host : String) (port : UInt16) (path : String)
    (headers : Array (String × String)) (body : ByteArray) (limits : StreamLimits)
    (deadline : Option Nat) (timedOut : Option (IO.Ref Bool))
    (onHead : IO Unit := pure ()) (onFirstOutput : IO Unit := pure ())
    (onKeepalive : IO Unit := pure ())
    (firstOutputTimedOut? : Option (IO.Ref Bool) := none) :
    IO (Except String (HttpsResponse × Option BodyPump)) := do
  let startupDeadline ← match stream, target.firstByteTimeoutMs? with
    | true, some ms => do
      let own := (← IO.monoMsNow) + ms
      pure (some (Nat.min own (deadline.getD own)))
    | _, _ => pure deadline
  if port == 0 then return .error "invalid_upstream_port"
  let .ok socksPort? ← resolve target | return .error "account_vpn_unavailable"
  if !tls then
    if socksPort?.isSome then return .error "vpn_requires_tls"
    if !isPrivatePlaintextHost host then return .error "plaintext_upstream_disabled"
  if stream then
    return ← streamingUpstreamRequest tls method host port path headers body
      limits.idleMs limits.totalMs startupDeadline timedOut socksPort?
      target.firstByteTimeoutMs?.isSome onHead onFirstOutput onKeepalive firstOutputTimedOut?
  if tls then
    -- A non-streamed reply arrives in one piece after the whole generation, so the 30 s transport
    -- default would cut any upstream slower than that. Wait as long as a streamed call may stay idle,
    -- unless the target sets its own first-byte limit.
    let firstByteMs := (Nat.min (target.firstByteTimeoutMs?.getD (Nat.max 30000 limits.idleMs)) 3600000).toUInt32
    return (← httpsRequest method host port path headers body (timeoutMs := firstByteMs)
      (socksPort? := socksPort?)).map (·, none)
  return (← loopbackHttpRequest method host port path headers body).map (·, none)

/-- The caller supplies one ID per logical request; transport retries share that ID. -/
structure AttemptRecorder where
  requestId : String
  write : ProxyAttemptRecord → IO Unit
  beginAttempt : Nat → IO Unit := fun _ => pure ()
  firstOutput : Nat → IO Unit := fun _ => pure ()

private def measuredOpenAccountRequest (recorder? : Option AttemptRecorder) (counter : IO.Ref Nat)
    (resolve : ResolveAccountTransport) (target : ProviderTarget) (stream tls : Bool)
    (method host : String) (port : UInt16) (path : String) (headers : Array (String × String))
    (body : ByteArray) (limits : StreamLimits) (deadline : Option Nat)
    (timedOut : Option (IO.Ref Bool)) (firstOutputTimedOut? : Option (IO.Ref Bool) := none) :
    IO (Except String (HttpsResponse × Option BodyPump)) := do
  let some recorder := recorder? | do
    return ← openAccountRequest resolve target stream tls method host port path headers body limits deadline timedOut
      (firstOutputTimedOut? := firstOutputTimedOut?)
  let timedOut ← match timedOut with
    | some ref => pure (some ref)
    | none => some <$> IO.mkRef false
  let index ← counter.modifyGet fun n => (n + 1, n + 1)
  let startedAt := formatEpochIso8601Utc (← coreEpochSec)
  let start ← IO.monoMsNow
  recorder.beginAttempt index
  let head ← IO.mkRef (none : Option Nat)
  let output ← IO.mkRef (none : Option Nat)
  let keepalives ← IO.mkRef 0
  let finish (status : String) (httpStatus? : Option Nat) (upstreamId : String) : IO Unit := do
    -- Telemetry failure must not change the result of a provider call.
    try
      recorder.write {
        requestId := recorder.requestId
        attemptIndex := index
        startedAt := startedAt
        provider := target.provider
        model := target.modelId
        accountId := target.accountId
        status := status
        upstreamRequestId := upstreamId
        httpStatus? := httpStatus?
        headMs? := ← head.get
        firstOutputMs? := ← output.get
        keepaliveFrames := ← keepalives.get
        totalMs := (← IO.monoMsNow) - start
        stream := stream
      }
    catch _ => pure ()
  let opened ← try
    openAccountRequest resolve target stream tls method host port path headers body limits deadline timedOut
      (onHead := do head.set (some ((← IO.monoMsNow) - start)))
      (onFirstOutput := do
        output.set (some ((← IO.monoMsNow) - start))
        recorder.firstOutput index)
      (onKeepalive := keepalives.modify (· + 1)) (firstOutputTimedOut? := firstOutputTimedOut?)
  catch err =>
    finish "transport_error" none ""
    throw err
  match opened with
  | .error reason =>
    finish (if reason == "upstream_idle_timeout" then reason else "transport_error") none ""
    return .error reason
  | .ok (resp, pump?) =>
    let httpStatus := some resp.status
    let upstreamId := upstreamRequestId resp.headers
    let some pump := pump? | do
      finish (if resp.status ≥ 200 && resp.status < 300 then "ok" else "http_error") httpStatus upstreamId
      return .ok (resp, none)
    return .ok (resp, some fun emit => do
      let bytesSeen ← IO.mkRef 0
      let closed ← IO.mkRef false
      try
        let (copy, ok) ← pump fun chunk => do
          bytesSeen.modify (· + chunk.size)
          let accepted ← emit chunk
          unless accepted do closed.set true
          return accepted
        let timeout ← match timedOut with | some r => r.get | none => pure false
        let consumerClosed ← closed.get
        let totalBytes ← bytesSeen.get
        let status := if consumerClosed then "consumer_closed"
          else if timeout then "upstream_idle_timeout"
          else if !ok then "stream_incomplete"
          else if copy.size != totalBytes then "framing_complete"
          else classifyProxyStreamOutcome (sanitizeUpstreamHeaders resp.headers).1 stream copy true false
        finish status httpStatus upstreamId
        return (copy, ok)
      catch err =>
        finish "transport_error" httpStatus upstreamId
        throw err)

/- Execute a bounded `/v1/*` proxy forward across `chain.targets` with proactive pacing spillover,
    sticky `firstByteCommitted` pin enforcement via `Orb.HarnessCloud.stepProviderAttemptSlice` /
    `classifyProviderAttempt` (`SM-21`), pre-header failover on `402`, `429`, and `5xx` via
    `Orb.Kernel.proxyStep` + `verifyProxyFailoverStep`, and deterministic exhaustion classification via
    `Orb.Kernel.proxyExhaustionStep`. Targets in `skipAccountIds` or active cooldowns in `healthTracker?`
    are not attempted. -/
def forwardProxyChain
    (chain : RoutingChain)
    (method relPath : String)
    (extraHeaders : Array (String × String))
    (body : ByteArray)
    (mockTransport? : Option (ProviderTarget → IO (Except String HttpsResponse)) := none)
    (headersAlreadyCommitted : Bool := false)
    (pacingTracker? : Option ProxyPacingTracker := none)
    (skipAccountIds : Array String := #[])
    (healthTracker? : Option ProviderHealthTracker := none)
    (attemptGeneration? : Option UInt64 := none)
    (nowEpoch? : Option UInt64 := none)
    (pinnedAccount? : Option String := none)
    (authEvidence? : Option (IO.Ref (Array (String × String))) := none)
    (streamLimits? : Option StreamLimits := none)
    (bodyTimedOutRef? : Option (IO.Ref Bool) := none)
    (resolveTransport : ResolveAccountTransport := fun _ => pure (.ok none))
    (attemptClearSeq? : Option UInt64 := none)
    (attemptRecorder? : Option AttemptRecorder := none) :
    IO ProxyOutcome := do
  let body := applyStripThinkingToChatBody chain.stripThinking relPath body
  let body := applyCompactionGuardsToChatBody relPath body
  let wantsStream := requestWantsStream relPath body
  let effStreamLimits := streamLimits?.getD {}
  let transportAttempts ← IO.mkRef 0
  let callStartMs ← IO.monoMsNow
  let streamHeadDeadlineMs? : Option Nat :=
    if wantsStream then some (callStartMs + effStreamLimits.preHeadBudgetMs) else none
  let nowSec ← match nowEpoch? with
    | some ep => pure (Orb.HarnessCloudSpec.normalizeEpochSec ep).val
    | none => coreEpochSec
  let currentNowSec : IO UInt64 := do
    pure (nowSec + (((← IO.monoMsNow) - callStartMs) / 1000).toUInt64)
  let healthActiveCooldowns ← match healthTracker? with
    | none => pure #[]
    | some htr => do
      if headersAlreadyCommitted then
        pure #[]
      else
        snapshotActiveHealthCooldowns htr nowSec
  let healthCooldownIds := healthActiveCooldowns.map (fun c => c.accountId)
  let disabledIds ← match healthTracker? with
    | none => pure #[]
    | some htr =>
      if headersAlreadyCommitted then pure #[] else snapshotDisabledHealthAccountIds htr
  let explicitPin? : Option String :=
    pinnedAccount?.map Orb.HarnessCloudSpec.normalizePinSelector
  let isExplicitPin := explicitPin?.any Orb.HarnessCloudSpec.isExplicitAccountPin
  let pinnedCandidate? : Option ProviderTarget :=
    if !headersAlreadyCommitted then
      explicitPin?.bind fun pinId =>
        if Orb.HarnessCloudSpec.isExplicitAccountPin pinId then
          resolvePinnedTarget pinId "" chain.targets disabledIds
        else none
    else none
  let targets :=
    if !headersAlreadyCommitted && isExplicitPin then
      match pinnedCandidate? with
      | some t =>
        if !skipAccountIds.any (fun id => id == t.accountId) &&
           !healthCooldownIds.any (fun id => id == t.accountId) then
          #[t]
        else
          #[]
      | none => #[]
    else
      capProxyTargets (chain.targets.filter (fun t =>
        !skipAccountIds.any (fun id => id == t.accountId) &&
        !healthCooldownIds.any (fun id => id == t.accountId) &&
        !disabledIds.any (fun id => id == t.accountId)))
  let n := targets.size
  let routeGen ← match healthTracker? with
    | some htr => currentRouteGeneration htr
    | none => pure 1
  let attemptGen := attemptGeneration?.getD routeGen
  if attemptGen == 0 || routeGen == 0 || attemptGen != routeGen then
    let candSlot0 : UInt32 :=
      match targets[0]? with
      | some t => accountSlotId t.accountId
      | none => 0
    let pinSlot0 : UInt32 :=
      if headersAlreadyCommitted then
        match explicitPin? with
        | some p => if p.isEmpty then 0 else accountSlotId p
        | none => candSlot0
      else
        0
    let v0 := classifyProviderAttempt
      (if headersAlreadyCommitted then 1 else 0) 0 pinSlot0 candSlot0
      0 (if n > 1 then (n - 1).toUInt32 else 0) 0 2 routeGen attemptGen nowSec 0
    return {
      status := 409
      contentType := "application/json"
      headers := #[("X-Orb-Exhaustion-Class", "stale_route_generation")]
      body := "{\"error\":\"stale_route_generation\"}".toUTF8
      selectedAccount := ""
      attemptsUsed := 0
      exhaustionClass := "stale_route_generation"
      firstByteCommitted := headersAlreadyCommitted
      pinnedAccountId := pinSlot0
      verdictCode := v0
    }
  if headersAlreadyCommitted then
    if let some pinnedAcct := explicitPin? then
      if pinnedAcct.isEmpty then
        let candSlot0 : UInt32 :=
          match targets[0]? with
          | some t => accountSlotId t.accountId
          | none => 0
        let vPin0 := classifyProviderAttempt
          1 0 0 candSlot0 0 (if n > 1 then (n - 1).toUInt32 else 0) 0 2 routeGen attemptGen nowSec 0
        return {
          status := 502
          contentType := "application/json"
          headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
          body := "{\"error\":\"committed_stream_missing_pin\"}".toUTF8
          selectedAccount := ""
          attemptsUsed := 0
          exhaustionClass := "committed_stream_aborted"
          firstByteCommitted := true
          pinnedAccountId := 0
          verdictCode := vPin0
        }
  if n == 0 then
    if headersAlreadyCommitted then
      let pinSlot0 : UInt32 :=
        match explicitPin? with
        | some p => if p.isEmpty then 0 else accountSlotId p
        | none => 0
      return {
        status := 502
        contentType := "application/json"
        headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
        body := "{\"error\":\"committed_stream_pin_mismatch\"}".toUTF8
        selectedAccount := ""
        attemptsUsed := 0
        exhaustionClass := "committed_stream_aborted"
        firstByteCommitted := true
        pinnedAccountId := pinSlot0
        verdictCode := ProviderAttemptVerdict.encode .rejectStaleOrPin
      }
    let enabledTargetsForCool : Array ProviderTarget :=
      if isExplicitPin then
        match pinnedCandidate? with
        | some t => #[t]
        | none => #[]
      else
        chain.targets.filter (fun t => !disabledIds.any (fun id => id == t.accountId))
    let coolPlan : ChainPlan := {
      eligible := #[]
      cooling := coolingFor enabledTargetsForCool healthActiveCooldowns
    }
    match coolPlan.retryDecision nowSec with
    | .failFast429 retryAfter =>
      let reply :=
        if coolPlan.allUsageLimited then
          let limit := (soonestCooldown? coolPlan.cooling).getD
            { accountId := "", untilEpoch := nowSec + retryAfter, reason := .usageLimit, label := "" }
          usageLimitReply chain.id limit nowSec
        else
          cooldownReply chain.id retryAfter
      return {
        status := reply.status
        contentType := "application/json"
        headers := reply.headers.push ("X-Orb-Exhaustion-Class", "rate_limited_or_quota")
        body := reply.body.toUTF8
        selectedAccount := ""
        attemptsUsed := 0
        exhaustionClass := "rate_limited_or_quota"
        firstByteCommitted := headersAlreadyCommitted
      }
    | .failFastUnconfigured | .dispatchEligible =>
      let (st, errCode, errMsg) := classifyExhaustionOutcome 0 0 0 0 0 false
      return {
        status := st
        contentType := "application/json"
        headers := #[("X-Orb-Exhaustion-Class", errCode)]
        body := s!"\{\"error\":{jsonEscape errCode},\"message\":{jsonEscape errMsg}}".toUTF8
        selectedAccount := ""
        attemptsUsed := 0
        exhaustionClass := errCode
        firstByteCommitted := headersAlreadyCommitted
      }
  let effPacing? : Option ProxyPacingTracker :=
    pacingTracker?.orElse (fun _ => healthTracker?.map (fun h => h.pacing))
  let initPin : UInt32 :=
    if headersAlreadyCommitted then
      match explicitPin? with
      | some pinnedAcct => if pinnedAcct.isEmpty then 0 else accountSlotId pinnedAcct
      | none => accountSlotId targets[0]!.accountId
    else
      0
  let maxRetriesU32 : UInt32 := if n > 1 then (n - 1).toUInt32 else 0
  if headersAlreadyCommitted && initPin == 0 then
    let vMissing := classifyProviderAttempt
      1 0 0 (accountSlotId targets[0]!.accountId) 0 maxRetriesU32 0 2 routeGen attemptGen nowSec 0
    return {
      status := 502
      contentType := "application/json"
      headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
      body := "{\"error\":\"committed_stream_missing_pin\"}".toUTF8
      selectedAccount := ""
      attemptsUsed := 0
      exhaustionClass := "committed_stream_aborted"
      firstByteCommitted := true
      pinnedAccountId := 0
      verdictCode := vMissing
    }
  if headersAlreadyCommitted && !targets.any (fun t => accountSlotId t.accountId == initPin) then
    let vGone := classifyProviderAttempt
      1 0 initPin (accountSlotId targets[0]!.accountId) 0 maxRetriesU32 0 2 routeGen attemptGen nowSec 0
    return {
      status := 502
      contentType := "application/json"
      headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
      body := "{\"error\":\"committed_stream_pin_mismatch\"}".toUTF8
      selectedAccount := ""
      attemptsUsed := 0
      exhaustionClass := "committed_stream_aborted"
      firstByteCommitted := true
      pinnedAccountId := initPin
      verdictCode := vGone
    }
  let mut attemptSlice : ProviderAttemptSliceState := {
    firstByteCommitted := if headersAlreadyCommitted then 1 else 0
    pinnedAccountId := initPin
    attemptsUsed := 0
    transientStreak := 0
    routeGeneration := routeGen
    cooldownUntilEpoch := 0
  }
  let mut idx : Nat := 0
  let mut rateLimitCount : UInt32 := 0
  let mut paymentRequiredCount : UInt32 := 0
  let mut clientAuthErrorCount : UInt32 := 0
  let mut failures : Array (String × String × Nat × String) := #[]
  let mut serverErrorCount : UInt32 := 0
  let mut transportValidationCount : UInt32 := 0
  let mut hasContextOverflow : Bool := false
  let mut soonestCooldownRetry? : Option UInt64 := none
  let mut allModelCooldownOrQuota : Bool := true
  while idx < n do
    let tgt := targets[idx]!
    let candSlot := accountSlotId tgt.accountId
    let isCommitted := attemptSlice.firstByteCommitted == 1
    if isCommitted && attemptSlice.pinnedAccountId != 0 && candSlot != attemptSlice.pinnedAccountId then
      return {
        status := 502
        contentType := "application/json"
        headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
        body := "{\"error\":\"committed_stream_pin_mismatch\"}".toUTF8
        selectedAccount := tgt.accountId
        attemptsUsed := idx
        exhaustionClass := "committed_stream_aborted"
        firstByteCommitted := true
        pinnedAccountId := attemptSlice.pinnedAccountId
        verdictCode := ProviderAttemptVerdict.encode .rejectStaleOrPin
      }
    let slotAdmitted ← match effPacing? with
      | none => pure true
      | some tracker => do
        let nowMs ← IO.monoMsNow
        tryAcquireTargetSlot tracker tgt nowMs.toUInt64
    if !slotAdmitted then
      rateLimitCount := rateLimitCount + 1
      let (nextSlice, vCode, _) ← match healthTracker? with
        | some htr =>
          recordHealthAttempt htr attemptSlice tgt.accountId 429 #[] "provider_pacing_limit_exceeded"
            false maxRetriesU32 attemptGen (← currentNowSec) attemptClearSeq?
        | none =>
          let curSec ← currentNowSec
          let ev : ProviderAttemptSliceEvent := {
            chunkCommits := 0
            failureReason := 1
            candidateAccountId := candSlot
            maxRetries := maxRetriesU32
            transientThreshold := 2
            attemptGeneration := attemptGen
            nowEpoch := curSec
            nextCooldownEpoch := curSec + defaultCooldownSecs .rateLimit
          }
          let v := classifyProviderAttempt
            attemptSlice.firstByteCommitted ev.failureReason
            attemptSlice.pinnedAccountId ev.candidateAccountId
            attemptSlice.attemptsUsed ev.maxRetries
            attemptSlice.transientStreak ev.transientThreshold
            attemptSlice.routeGeneration ev.attemptGeneration
            ev.nowEpoch attemptSlice.cooldownUntilEpoch
          let (s', effs) := stepProviderAttemptSlice attemptSlice ev
          pure (s', v, effs)
      attemptSlice := nextSlice
      if !isCommitted && vCode == ProviderAttemptVerdict.encode .rejectStaleOrPin then
        return {
          status := 409
          contentType := "application/json"
          headers := #[("X-Orb-Exhaustion-Class", "stale_route_generation")]
          body := "{\"error\":\"stale_route_generation\"}".toUTF8
          selectedAccount := tgt.accountId
          attemptsUsed := idx + 1
          exhaustionClass := "stale_route_generation"
          firstByteCommitted := false
          pinnedAccountId := attemptSlice.pinnedAccountId
          verdictCode := vCode
        }
      else if !isCommitted && vCode != ProviderAttemptVerdict.encode .abortCommittedLock &&
         canFailoverUpstream idx n 429 isCommitted then
        attemptSlice := { attemptSlice with cooldownUntilEpoch := 0 }
        idx := idx + 1
      else if vCode == ProviderAttemptVerdict.encode .abortCommittedLock then
        return {
          status := 502
          contentType := "application/json"
          headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
          body := "{\"error\":\"committed_stream_aborted\",\"reason\":\"provider_pacing_limit_exceeded\"}".toUTF8
          selectedAccount := tgt.accountId
          attemptsUsed := idx + 1
          exhaustionClass := "committed_stream_aborted"
          firstByteCommitted := true
          pinnedAccountId := attemptSlice.pinnedAccountId
          verdictCode := vCode
        }
      else
        return {
          status := 429
          contentType := "application/json"
          headers := #[("X-Orb-Exhaustion-Class", "rate_limited_or_quota")]
          body := "{\"error\":\"provider_pacing_limit_exceeded\"}".toUTF8
          selectedAccount := tgt.accountId
          attemptsUsed := idx + 1
          exhaustionClass := "rate_limited_or_quota"
          firstByteCommitted := attemptSlice.firstByteCommitted == 1
          pinnedAccountId := attemptSlice.pinnedAccountId
          verdictCode := vCode
        }
    else
      let (isTls, host, port, fullPath, reqHdrs, outBody) := upstreamRequest tgt relPath extraHeaders body
      let attemptStartMs ← IO.monoMsNow
      let firstOutputTimedOut ← IO.mkRef false
      let respRes : Except String (HttpsResponse × Option BodyPump) ←
        try
          match mockTransport? with
          | some mockFn => pure ((← mockFn tgt).map (·, none))
          | none =>
            measuredOpenAccountRequest attemptRecorder? transportAttempts resolveTransport tgt wantsStream isTls method host port fullPath
              reqHdrs outBody effStreamLimits streamHeadDeadlineMs? bodyTimedOutRef? (some firstOutputTimedOut)
        catch e =>
          if let some tracker := effPacing? then
            releaseTargetSlot tracker tgt
          throw e
      let releaseSlot : IO Unit := do
        if let some tracker := effPacing? then
          releaseTargetSlot tracker tgt
      let slotReleasedRef ← IO.mkRef false
      let releaseSlotOnce : IO Unit := do
        if !(← slotReleasedRef.get) then
          slotReleasedRef.set true
          releaseSlot
      let respRes : Except String (HttpsResponse × Option BodyPump) := match respRes with
        | .ok (resp, some rawPump) =>
          .ok (resp, some fun emit => do
            try
              rawPump emit
            finally
              releaseSlotOnce)
        | other => other
      if let .ok (_, some _) := respRes then
        pure ()
      else
        releaseSlot
      match respRes with
      | .ok (resp, pump?) =>
        if let some tracker := effPacing? then
          recordObservedHeaders tracker (pacingAccountKey tgt) resp.headers
        let respBodyStr := (String.fromUTF8? resp.body).getD ""
        if resp.status ≥ 200 && resp.status < 300 then
          let (nextSlice, vCode, _) ← match healthTracker? with
            | some htr =>
              recordHealthAttempt htr attemptSlice tgt.accountId resp.status resp.headers respBodyStr
                true maxRetriesU32 attemptGen (← currentNowSec) attemptClearSeq?
            | none =>
              let curSec ← currentNowSec
              let ev : ProviderAttemptSliceEvent := {
                chunkCommits := 1
                failureReason := 0
                candidateAccountId := candSlot
                maxRetries := maxRetriesU32
                transientThreshold := 2
                attemptGeneration := attemptGen
                nowEpoch := curSec
                nextCooldownEpoch := 0
              }
              let v := classifyProviderAttempt
                attemptSlice.firstByteCommitted ev.failureReason
                attemptSlice.pinnedAccountId ev.candidateAccountId
                attemptSlice.attemptsUsed ev.maxRetries
                attemptSlice.transientStreak ev.transientThreshold
                attemptSlice.routeGeneration ev.attemptGeneration
                ev.nowEpoch attemptSlice.cooldownUntilEpoch
              let (s', effs) := stepProviderAttemptSlice attemptSlice ev
              pure (s', v, effs)
          let (ctype, safeHdrs) := sanitizeUpstreamHeaders resp.headers
          if vCode == ProviderAttemptVerdict.encode .rejectStaleOrPin && !isCommitted then
            if let some pump := pump? then
              discard <| pump (fun _ => pure false)
            return {
              status := 409
              contentType := "application/json"
              headers := #[("X-Orb-Exhaustion-Class", "stale_route_generation")]
              body := "{\"error\":\"stale_route_generation\"}".toUTF8
              selectedAccount := tgt.accountId
              attemptsUsed := idx + 1
              exhaustionClass := "stale_route_generation"
              firstByteCommitted := false
              pinnedAccountId := nextSlice.pinnedAccountId
              verdictCode := vCode
            }
          let streamSourceRef ← IO.mkRef ({ target := tgt, headers := resp.headers } : StreamSource)
          let streamAttemptsRef ← IO.mkRef (idx + 1)
          let recoveryPump? : Option BodyPump ←
            match pump? with
            | none => pure none
            | some rawPump =>
              if !wantsStream then
                pure (some rawPump)
              else
                let nextFallbackIdxRef ← IO.mkRef (idx + 1)
                let sameProviderTriedRef ← IO.mkRef false
                let strippedBody := stripProviderBoundReasoning body
                let targetFitsContext (candidate : ProviderTarget) (candidateBody : ByteArray) : Bool :=
                  let (_, _, _, _, _, wireBody) := upstreamRequest candidate relPath extraHeaders candidateBody
                  let estimatedTokens := (wireBody.size + 3) / 4
                  estimatedTokens ≤ candidate.contextLimit.toNat
                let openRecoveryTarget (retryTarget : ProviderTarget) (retryBody : ByteArray)
                    (checkContext : Bool) : IO (Option BodyPump) := do
                  let (retryTls, retryHost, retryPort, retryPath, retryHdrs, retryWireBody) :=
                    upstreamRequest retryTarget relPath extraHeaders retryBody
                  let estimatedTokens := (retryWireBody.size + 3) / 4
                  if checkContext && estimatedTokens > retryTarget.contextLimit.toNat then
                    return none
                  let startupRecovery ← firstOutputTimedOut.get
                  if startupRecovery then
                    if let some deadline := streamHeadDeadlineMs? then
                      if (← IO.monoMsNow) ≥ deadline then return none
                  let admitted ← match effPacing? with
                    | none => pure true
                    | some tracker => do
                      let nowMs ← IO.monoMsNow
                      tryAcquireTargetSlot tracker retryTarget nowMs.toUInt64
                  if !admitted then
                    return none
                  sameProviderTriedRef.set true
                  let retryStartMs ← IO.monoMsNow
                  -- Startup failover shares the original deadline. A stream that already
                  -- produced output may get a fresh head budget for buffered recovery.
                  let retryHeadDeadlineMs? := if startupRecovery then streamHeadDeadlineMs?
                    else some (retryStartMs + effStreamLimits.preHeadBudgetMs)
                  match ← measuredOpenAccountRequest attemptRecorder? transportAttempts resolveTransport retryTarget true retryTls method retryHost
                    retryPort retryPath retryHdrs retryWireBody effStreamLimits retryHeadDeadlineMs? bodyTimedOutRef? (some firstOutputTimedOut) with
                  | .ok (retryResp, some p) =>
                    if let some ref := bodyTimedOutRef? then
                      ref.set false
                    if let some tracker := effPacing? then
                      recordObservedHeaders tracker (pacingAccountKey retryTarget) retryResp.headers
                    streamSourceRef.set { target := retryTarget, headers := retryResp.headers }
                    streamAttemptsRef.modify (· + 1)
                    pure (some fun emit => do
                      try
                        p emit
                      finally
                        if let some tracker := effPacing? then
                          releaseTargetSlot tracker retryTarget)
                  | .error "upstream_idle_timeout" =>
                    if let some ref := bodyTimedOutRef? then
                      ref.set true
                    if let some tracker := effPacing? then
                      releaseTargetSlot tracker retryTarget
                    pure none
                  | _ =>
                    if let some tracker := effPacing? then
                      releaseTargetSlot tracker retryTarget
                    pure none
                let probeRecovery : IO (Bool × Bool × Bool) := do
                  if isCommitted then
                    return (false, false, false)
                  let sameAvail := !(← sameProviderTriedRef.get)
                  let nextIdx ← nextFallbackIdxRef.get
                  let mut hasNext := false
                  let mut anyFits := false
                  for k in [nextIdx:targets.size] do
                    hasNext := true
                    if targetFitsContext targets[k]! strippedBody then
                      anyFits := true
                      break
                  if ← firstOutputTimedOut.get then
                    if let some deadline := streamHeadDeadlineMs? then
                      if (← IO.monoMsNow) ≥ deadline then return (false, false, false)
                    if anyFits then return (false, true, true)
                  return (sameAvail, hasNext, anyFits)
                let openNextFallback : IO (Option BodyPump) := do
                  if isCommitted then
                    return none
                  let mut opened : Option BodyPump := none
                  while opened.isNone do
                    let nextIdx ← nextFallbackIdxRef.get
                    match targets[nextIdx]? with
                    | none => break
                    | some nextTarget =>
                      nextFallbackIdxRef.set (nextIdx + 1)
                      opened ← openRecoveryTarget nextTarget strippedBody (checkContext := true)
                  return opened
                let reopen (retryMode : Nat) : IO (Option BodyPump) := do
                  if isCommitted then
                    return none
                  if retryMode == 0 then
                    sameProviderTriedRef.set true
                    openRecoveryTarget tgt body (checkContext := false)
                  else
                    openNextFallback
                pure (some fun emit => recoverBufferedStream ctype rawPump releaseSlotOnce reopen
                  bodyTimedOutRef? emit (initiallyCommitted := isCommitted)
                  (probeRecovery? := some probeRecovery))
          return {
            status := resp.status
            contentType := ctype
            headers := safeHdrs
            body := resp.body
            selectedAccount := tgt.accountId
            upstreamRequestId := upstreamRequestId resp.headers
            attemptsUsed := idx + 1
            firstByteCommitted := nextSlice.firstByteCommitted == 1
            pinnedAccountId := nextSlice.pinnedAccountId
            verdictCode := vCode
            stream? := recoveryPump?
            streamSourceRef? := if recoveryPump?.isSome then some streamSourceRef else none
            streamAttemptsRef? := if recoveryPump?.isSome then some streamAttemptsRef else none
          }
        -- A `429` that took minutes to arrive is the provider timing out, not this account's rate
        -- limit: score it as a transient server failure so it neither cools the account down at
        -- once nor counts as a rate limit when the chain is exhausted.
        let headMs := (← IO.monoMsNow) - attemptStartMs
        let lateRateLimit := isLateUpstreamRateLimit resp.status headMs resp.headers respBodyStr
        let healthStatus := if lateRateLimit then 504 else resp.status
        let healthBody := if lateRateLimit then "" else respBodyStr
        let upstreamCode := upstreamErrorCode respBodyStr
        failures := failures.push (tgt.provider, tgt.modelId, resp.status, upstreamCode)
        let isCooldownOrQuota := (resp.status == 503 || resp.status == 429) &&
          (modelCooldownHint respBodyStr || quotaHint respBodyStr)
        if !isCooldownOrQuota then
          allModelCooldownOrQuota := false
        else if let some ra := announcedRetryAfterSecs? resp.headers respBodyStr then
          if ra > 0 then
            let clamped := Orb.HarnessCloudSpec.clampRetryAfterSecs ra
            soonestCooldownRetry? := match soonestCooldownRetry? with
              | none => some clamped
              | some prev => some (min prev clamped)
        -- The upstream refused this account's login: evidence for the provider's status.
        if let some evidence := authEvidence? then
          if isAuthRejection resp.status upstreamCode respBodyStr then
            evidence.modify (·.push (tgt.accountId, if upstreamCode.isEmpty then s!"http_{resp.status}" else upstreamCode))
        if lateRateLimit then
          serverErrorCount := serverErrorCount + 1
        else if resp.status == 429 then
          rateLimitCount := rateLimitCount + 1
        else if resp.status == 402 then
          paymentRequiredCount := paymentRequiredCount + 1
        else if resp.status ≥ 500 && resp.status ≤ 599 then
          serverErrorCount := serverErrorCount + 1
        else if resp.status ≥ 400 && resp.status < 500 then
          clientAuthErrorCount := clientAuthErrorCount + 1
          if bodyIndicatesContextOverflow resp.body then
            hasContextOverflow := true
        let failCode := providerFailureReasonCode healthStatus healthBody
        let (nextSlice, vCode, _) ← match healthTracker? with
          | some htr =>
            if failCode == 0 && !isCommitted then
              pure (attemptSlice, ProviderAttemptVerdict.encode .dispatchFresh, [])
            else
              recordHealthAttempt htr attemptSlice tgt.accountId healthStatus resp.headers healthBody
                false maxRetriesU32 attemptGen (← currentNowSec) attemptClearSeq?
          | none =>
            let curSec ← currentNowSec
            let effFail : UInt8 := if isCommitted && failCode == 0 then 4 else failCode
            let ev : ProviderAttemptSliceEvent := {
              chunkCommits := 0
              failureReason := effFail
              candidateAccountId := candSlot
              maxRetries := maxRetriesU32
              transientThreshold := 2
              attemptGeneration := attemptGen
              nowEpoch := curSec
              nextCooldownEpoch :=
                match cooldownReasonFor healthStatus healthBody with
                | some r => curSec + defaultCooldownSecs r
                | none => 0
            }
            let v := classifyProviderAttempt
              attemptSlice.firstByteCommitted ev.failureReason
              attemptSlice.pinnedAccountId ev.candidateAccountId
              attemptSlice.attemptsUsed ev.maxRetries
              attemptSlice.transientStreak ev.transientThreshold
              attemptSlice.routeGeneration ev.attemptGeneration
              ev.nowEpoch attemptSlice.cooldownUntilEpoch
            let (s', effs) := stepProviderAttemptSlice attemptSlice ev
            pure (s', v, effs)
        attemptSlice := nextSlice
        let budgetSpent1 : Bool ← match streamHeadDeadlineMs? with
          | some dl => do
            let nowMs ← IO.monoMsNow
            pure (decide (nowMs ≥ dl))
          | none => pure false
        if vCode == ProviderAttemptVerdict.encode .abortCommittedLock || isCommitted then
          return {
            status := if resp.status ≥ 400 then resp.status else 502
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
            body := s!"\{\"error\":\"committed_stream_aborted\",\"upstream_status\":{resp.status}}".toUTF8
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := "committed_stream_aborted"
            firstByteCommitted := true
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := ProviderAttemptVerdict.encode .abortCommittedLock
          }
        else if vCode == ProviderAttemptVerdict.encode .rejectStaleOrPin then
          return {
            status := 409
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", "stale_route_generation")]
            body := "{\"error\":\"stale_route_generation\"}".toUTF8
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := "stale_route_generation"
            firstByteCommitted := false
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
        else if !budgetSpent1 && canFailoverUpstream idx n healthStatus false then
          attemptSlice := { attemptSlice with cooldownUntilEpoch := 0 }
          idx := idx + 1
        else if paymentRequiredCount > 0 || failures.size > 1 ||
                paymentRequiredCount + rateLimitCount + serverErrorCount > 1 then
          -- Every target of the chain failed: one classified error naming each target's
          -- outcome. A single-target request keeps the upstream's own answer (below).
          let (st0, errCode0, errMsg0) :=
            classifyExhaustionOutcome rateLimitCount paymentRequiredCount clientAuthErrorCount
              serverErrorCount transportValidationCount hasContextOverflow
          let (st, errCode, errMsg) :=
            if allModelCooldownOrQuota && !failures.isEmpty && rateLimitCount == 0 then
              (503, "model_cooldown", "All providers in routing chain are in model cooldown")
            else
              (st0, errCode0, errMsg0)
          let exhaustedHdrs : Array (String × String) :=
            #[("X-Orb-Exhaustion-Class", errCode)] ++
            (if allModelCooldownOrQuota && !failures.isEmpty then
              (match soonestCooldownRetry? with
               | some secs => #[("Retry-After", toString secs)]
               | none => #[]) ++
              #[("X-Orb-Retry-Reason", "model_cooldown")]
            else #[])
          return {
            status := st
            contentType := "application/json"
            headers := exhaustedHdrs
            body := chainExhaustedBody errCode errMsg failures
            selectedAccount := tgt.accountId
            upstreamRequestId := upstreamRequestId resp.headers
            attemptsUsed := idx + 1
            exhaustionClass := errCode
            firstByteCommitted := attemptSlice.firstByteCommitted == 1
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
        else
          let (ctype, safeHdrs) := sanitizeUpstreamHeaders resp.headers
          return {
            status := resp.status
            contentType := ctype
            headers := safeHdrs
            body := resp.body
            selectedAccount := tgt.accountId
            upstreamRequestId := upstreamRequestId resp.headers
            attemptsUsed := idx + 1
            firstByteCommitted := attemptSlice.firstByteCommitted == 1
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
      | .error errMsg =>
        let failLabel := if errMsg == "upstream_idle_timeout" then "upstream_idle_timeout" else "transport_error"
        failures := failures.push (tgt.provider, tgt.modelId, 0, failLabel)
        allModelCooldownOrQuota := false
        serverErrorCount := serverErrorCount + 1
        if errMsg == "invalid_upstream_port" || errMsg == "plaintext_upstream_disabled" then
          transportValidationCount := transportValidationCount + 1
        let (nextSlice, vCode, _) ← match healthTracker? with
          | some htr =>
            recordHealthAttempt htr attemptSlice tgt.accountId 503 #[] errMsg
              false maxRetriesU32 attemptGen (← currentNowSec) attemptClearSeq?
          | none =>
            let curSec ← currentNowSec
            let ev : ProviderAttemptSliceEvent := {
              chunkCommits := 0
              failureReason := 4
              candidateAccountId := candSlot
              maxRetries := maxRetriesU32
              transientThreshold := 2
              attemptGeneration := attemptGen
              nowEpoch := curSec
              nextCooldownEpoch := curSec + defaultCooldownSecs .overloaded
            }
            let v := classifyProviderAttempt
              attemptSlice.firstByteCommitted ev.failureReason
              attemptSlice.pinnedAccountId ev.candidateAccountId
              attemptSlice.attemptsUsed ev.maxRetries
              attemptSlice.transientStreak ev.transientThreshold
              attemptSlice.routeGeneration ev.attemptGeneration
              ev.nowEpoch attemptSlice.cooldownUntilEpoch
            let (s', effs) := stepProviderAttemptSlice attemptSlice ev
            pure (s', v, effs)
        attemptSlice := nextSlice
        let budgetSpent2 : Bool ← match streamHeadDeadlineMs? with
          | some dl => do
            let nowMs ← IO.monoMsNow
            pure (decide (nowMs ≥ dl))
          | none => pure false
        if vCode == ProviderAttemptVerdict.encode .abortCommittedLock || isCommitted then
          return {
            status := 502
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", "committed_stream_aborted")]
            body := s!"\{\"error\":{jsonEscape errMsg},\"exhaustion_class\":\"committed_stream_aborted\"}".toUTF8
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := "committed_stream_aborted"
            firstByteCommitted := true
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := ProviderAttemptVerdict.encode .abortCommittedLock
          }
        else if vCode == ProviderAttemptVerdict.encode .rejectStaleOrPin then
          return {
            status := 409
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", "stale_route_generation")]
            body := "{\"error\":\"stale_route_generation\"}".toUTF8
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := "stale_route_generation"
            firstByteCommitted := false
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
        else if budgetSpent2 then
          return {
            status := 504
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", "upstream_idle_timeout")]
            body := "{\"error\":\"upstream_idle_timeout\"}".toUTF8
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := "upstream_idle_timeout"
            firstByteCommitted := false
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
        else if canFailoverUpstream idx n 503 false then
          attemptSlice := { attemptSlice with cooldownUntilEpoch := 0 }
          idx := idx + 1
        else if errMsg == "upstream_idle_timeout" then
          return {
            status := 504
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", "upstream_idle_timeout")]
            body := "{\"error\":\"upstream_idle_timeout\"}".toUTF8
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := "upstream_idle_timeout"
            firstByteCommitted := false
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
        else
          let (st, errCode, _) :=
            classifyExhaustionOutcome rateLimitCount paymentRequiredCount clientAuthErrorCount
              serverErrorCount transportValidationCount hasContextOverflow
          -- Same shape as every other exhausted chain: `error` carries the code, so an OpenAI-SDK
          -- client (Pi) reports `"<status> \"server_unavailable\""` and Core's transient-failure
          -- classifier can match it; the transport detail stays in `message`.
          return {
            status := st
            contentType := "application/json"
            headers := #[("X-Orb-Exhaustion-Class", errCode)]
            body := chainExhaustedBody errCode errMsg failures
            selectedAccount := tgt.accountId
            attemptsUsed := idx + 1
            exhaustionClass := errCode
            firstByteCommitted := attemptSlice.firstByteCommitted == 1
            pinnedAccountId := attemptSlice.pinnedAccountId
            verdictCode := vCode
          }
  let (st0, errCode0, errMsg0) :=
    classifyExhaustionOutcome rateLimitCount paymentRequiredCount clientAuthErrorCount
      serverErrorCount transportValidationCount hasContextOverflow
  let (st, errCode, errMsg) :=
    if allModelCooldownOrQuota && !failures.isEmpty && rateLimitCount == 0 then
      (503, "model_cooldown", "All providers in routing chain are in model cooldown")
    else
      (st0, errCode0, errMsg0)
  let exhaustedHdrs : Array (String × String) :=
    #[("X-Orb-Exhaustion-Class", errCode)] ++
    (if allModelCooldownOrQuota && !failures.isEmpty then
      (match soonestCooldownRetry? with
       | some secs => #[("Retry-After", toString secs)]
       | none => #[]) ++
      #[("X-Orb-Retry-Reason", "model_cooldown")]
    else #[])
  return {
    status := st
    contentType := "application/json"
    headers := exhaustedHdrs
    body := chainExhaustedBody errCode errMsg failures
    selectedAccount := ""
    attemptsUsed := n
    exhaustionClass := errCode
    firstByteCommitted := attemptSlice.firstByteCommitted == 1
    pinnedAccountId := attemptSlice.pinnedAccountId
  }

/-- One backing account of a pooled `cliproxyapi:*` target, addressed alone through its sidecar
    model prefix. `none` when the account has no routing prefix and so cannot be addressed alone. -/
def narrowPooledTarget? (tgt : ProviderTarget) (eid : String) : Option ProviderTarget :=
  match tgt.sourceCredentials.find? (fun (aid, _) => aid == eid) with
  | none => none
  | some (_, cred) =>
    if cred.modelPrefix.isEmpty then none
    else
      let routedModel :=
        if tgt.modelId.isEmpty || tgt.modelId.startsWith (cred.modelPrefix ++ "/") then tgt.modelId
        else cred.modelPrefix ++ "/" ++ tgt.modelId
      let eidCap? := (tgt.sourceAccountCaps.find? (fun (aid, _) => aid == eid)).map Prod.snd
      some {
        tgt with
        accountId := eid
        modelId := routedModel
        sidecarCredential? := some cred
        accountMaxConcurrency? := eidCap?.orElse (fun _ => if tgt.sourceAccountCaps.isEmpty then tgt.accountMaxConcurrency? else none)
        sourceAccountIds := #[eid]
        sourceCredentials := #[(eid, cred)]
        sourceAccountCaps := match eidCap? with | some c => #[(eid, c)] | none => #[]
      }

/-- Filter `chain.targets` according to a user's `user_provider_prefs` (`(providerId, enabled)` pairs;
    providers omitted from `prefs` default to `true`). Matches strictly by account identity
    (`tgt.accountId`, `tgt.sourceAccountIds`, and `custom:<id>`), never bare provider-type slugs shared
    across distinct accounts. When a pooled `cliproxyapi:*` target has a subset of its backing OAuth
    accounts disabled by `userPrefs`, narrows it into prefix-pinned targets for only the enabled accounts
    (or drops it if no enabled account has a routing prefix) so disabled OAuth accounts are never used. -/
def filterChainTargetsForUserPrefs (chain : RoutingChain) (userPrefs : Array (String × Bool)) : RoutingChain :=
  if userPrefs.isEmpty then chain
  else
    let narrowed : Array ProviderTarget := Id.run do
      let mut out : Array ProviderTarget := #[]
      for tgt in chain.targets do
        let customAllowed :=
          if tgt.provider.startsWith "custom:" then
            let stripped := (tgt.provider.drop 7).toString
            isUserProviderEnabled userPrefs tgt.provider && isUserProviderEnabled userPrefs stripped
          else if tgt.accountId.isEmpty && tgt.sourceAccountIds.isEmpty then
            isUserProviderEnabled userPrefs tgt.provider
          else
            true
        if !customAllowed || !isUserProviderEnabled userPrefs tgt.accountId then
          continue
        if tgt.sourceAccountIds.isEmpty then
          out := out.push tgt
        else
          let enabledIds := tgt.sourceAccountIds.filter (isUserProviderEnabled userPrefs)
          if enabledIds.isEmpty then
            continue
          else if enabledIds.size == tgt.sourceAccountIds.size then
            out := out.push tgt
          else
            -- Partial opt-out on a pooled target: steer strictly to enabled accounts via their modelPrefix.
            for eid in enabledIds do
              if let some pinnedTgt := narrowPooledTarget? tgt eid then
                out := out.push pinnedTgt
      return out
    { chain with targets := narrowed }

/-! ## Subscription cyber access (`docs/specs/subscription-cyber-access.md`)

`caps` lists `(accountId, access)` for the subscription accounts recorded with special cyber
access (`"daybreak"` on Codex/ChatGPT, `"cvp"` on Claude). An account that is not listed has none. -/

/-- Recorded special access of an account; `"none"` when nothing is recorded. -/
def subscriptionCyberAccessOf (caps : Array (String × String)) (accountId : String) : String :=
  ((caps.find? (fun (aid, _) => aid == accountId)).map Prod.snd).getD "none"

/-- Core account ids behind a target: the pooled sources, else the target's own account. -/
def targetBackingAccountIds (tgt : ProviderTarget) : Array String :=
  if tgt.sourceAccountIds.isEmpty then #[tgt.accountId] else tgt.sourceAccountIds

/-- A target served by a subscription login through the sidecar, not by an API key. -/
def targetUsesSubscription (tgt : ProviderTarget) : Bool :=
  tgt.sidecarCredential?.isSome || !tgt.sourceCredentials.isEmpty || tgt.accountId.startsWith "cliproxyapi"

/-- The target's model without the sidecar prefix that pins it to one account. -/
def targetUnpinnedModel (tgt : ProviderTarget) : String :=
  match tgt.sidecarCredential? with
  | some cred =>
    if !cred.modelPrefix.isEmpty && tgt.modelId.startsWith (cred.modelPrefix ++ "/") then
      (tgt.modelId.drop (cred.modelPrefix.length + 1)).toString
    else tgt.modelId
  | none => tgt.modelId

/-- The one place subscription accounts are ordered or excluded by cyber access.

    * `need? = some access` (the request asks for that access): subscription targets keep only
      the accounts recorded with it. A pooled target is narrowed to those accounts; one that
      cannot be narrowed is dropped. API-key targets are left alone. While no account is recorded
      with it, every subscription target is dropped: an unmarked account may lack the access, and
      the caller answers `403 no_cyber_access_account` rather than guessing.
    * `need? = none` (an ordinary request): an account in `reserved` that holds a special access
      is never used. Of the others, accounts without special access are tried first and the
      special ones last, inside each run of consecutive targets for the same provider and model,
      so the request never changes model or provider earlier than it did before. A pooled target
      mixing both kinds is split; if its accounts cannot be addressed one by one it stays pooled,
      unless one of them is reserved: then it is dropped, since the pool could pick that login.
      A chain with no recorded account is returned unchanged.

    The proxy walks the result in order and skips cooled accounts, so quota failover follows the
    same rule. -/
def applyCyberAccountPolicy (chain : RoutingChain) (caps : Array (String × String))
    (need? : Option String) (reserved : Array String := #[]) : RoutingChain :=
  let isSpecial (accountId : String) : Bool := subscriptionCyberAccessOf caps accountId != "none"
  let isReserved (accountId : String) : Bool := isSpecial accountId && reserved.contains accountId
  match need? with
  | some need =>
    let kept : Array ProviderTarget := Id.run do
      let mut out : Array ProviderTarget := #[]
      for tgt in chain.targets do
        if !targetUsesSubscription tgt then
          out := out.push tgt
        else
          let ids := targetBackingAccountIds tgt
          let okIds := ids.filter (fun aid => subscriptionCyberAccessOf caps aid == need)
          if okIds.size == ids.size then
            out := out.push tgt
          else
            out := out ++ okIds.filterMap (narrowPooledTarget? tgt)
      return out
    { chain with targets := kept }
  | none =>
    if !chain.targets.any (fun tgt => (targetBackingAccountIds tgt).any isSpecial) then chain
    else
      let tagged : Array (ProviderTarget × Bool) := Id.run do
        let mut out : Array (ProviderTarget × Bool) := #[]
        for tgt in chain.targets do
          let allIds := targetBackingAccountIds tgt
          let ids := allIds.filter (fun aid => !isReserved aid)
          if ids.size < allIds.size then
            -- Some account behind this target is reserved: keep only the others, one by one.
            let narrowed := ids.filterMap (fun aid => (narrowPooledTarget? tgt aid).map (·, isSpecial aid))
            if narrowed.size == ids.size then out := out ++ narrowed
            continue
          let specialIds := ids.filter isSpecial
          if specialIds.isEmpty then
            out := out.push (tgt, false)
          else if specialIds.size == ids.size then
            out := out.push (tgt, true)
          else
            let ordinaryIds := ids.filter (fun aid => !isSpecial aid)
            let ordinaryTargets := ordinaryIds.filterMap (narrowPooledTarget? tgt)
            let specialTargets := specialIds.filterMap (narrowPooledTarget? tgt)
            if ordinaryTargets.size == ordinaryIds.size && specialTargets.size == specialIds.size then
              out := out ++ ordinaryTargets.map (fun t => (t, false)) ++ specialTargets.map (fun t => (t, true))
            else
              out := out.push (tgt, false)
        return out
      let ordered : Array ProviderTarget := Id.run do
        let mut out : Array ProviderTarget := #[]
        let mut runKey : Option (String × String) := none
        let mut ordinaryRun : Array ProviderTarget := #[]
        let mut specialRun : Array ProviderTarget := #[]
        for (tgt, special) in tagged do
          let key := (tgt.provider, targetUnpinnedModel tgt)
          if runKey != some key then
            out := out ++ ordinaryRun ++ specialRun
            ordinaryRun := #[]
            specialRun := #[]
            runKey := some key
          if special then
            specialRun := specialRun.push tgt
          else
            ordinaryRun := ordinaryRun.push tgt
        return out ++ ordinaryRun ++ specialRun
      { chain with targets := ordered }

/-- Estimate inference cost in USD cents from a `2xx` upstream JSON response body or explicit
    `X-Orb-Cost-Cents` header (`minimum 1 cent` whenever positive token usage is reported). -/
def estimateProxyUsageCostCents (respHdrs : Array (String × String)) (respBody : ByteArray) : UInt64 := Id.run do
  for (hk, hv) in respHdrs do
    if hk.trimAscii.toString.toLower == "x-orb-cost-cents" then
      if let some n := hv.trimAscii.toString.toNat? then
        return n.toUInt64
  let rawStr := (String.fromUTF8? respBody).getD ""
  match OrbBin.Json.parse rawStr with
  | .ok jv =>
    if let some usageObj := jv.field? "usage" then
      let inToks :=
        (usageObj.fieldNat? "input_tokens").orElse (fun _ => usageObj.fieldNat? "prompt_tokens") |>.getD 0
      let outToks :=
        (usageObj.fieldNat? "output_tokens").orElse (fun _ => usageObj.fieldNat? "completion_tokens") |>.getD 0
      let totalToks :=
        (usageObj.fieldNat? "total_tokens").getD (inToks + outToks)
      if totalToks == 0 && inToks == 0 && outToks == 0 then
        return 0
      -- Conservative blended estimate (~$3/1M input + ~$15/1M output => cents = ceil((3*in + 15*out)/10000), min 1 cent)
      let weighted := inToks * 3 + outToks * 15 + (if inToks == 0 && outToks == 0 then totalToks * 5 else 0)
      let cents := (weighted + 9999) / 10000
      return (Nat.max 1 cents).toUInt64
    return 0
  | .error _ =>
    return 0

/-- Token counts of one inference call. `input` excludes cached tokens, so the four counts add up
    to the tokens the provider processed. -/
structure ProxyUsage where
  input       : Nat := 0
  output      : Nat := 0
  cacheCreate : Nat := 0
  cacheRead   : Nat := 0
  reasoning   : Nat := 0
  deriving Repr, DecidableEq, Inhabited

def ProxyUsage.total (u : ProxyUsage) : Nat := u.input + u.output + u.cacheCreate + u.cacheRead

/-- Reads a `usage` object in Chat Completions, Responses or Anthropic Messages spelling. -/
def proxyUsageOfObject (u : JVal) : ProxyUsage :=
  let detail (obj key : String) : Nat := ((u.field? obj).bind (·.fieldNat? key)).getD 0
  let cachedInPrompt := Nat.max (detail "prompt_tokens_details" "cached_tokens") (detail "input_tokens_details" "cached_tokens")
  let anthropicCacheRead := (u.fieldNat? "cache_read_input_tokens").getD 0
  let rawInput := ((u.fieldNat? "input_tokens").orElse (fun _ => u.fieldNat? "prompt_tokens")).getD 0
  { input := rawInput - Nat.min rawInput cachedInPrompt
    output := ((u.fieldNat? "output_tokens").orElse (fun _ => u.fieldNat? "completion_tokens")).getD 0
    cacheCreate := (u.fieldNat? "cache_creation_input_tokens").getD 0
    cacheRead := Nat.max cachedInPrompt anthropicCacheRead
    reasoning := Nat.max (detail "completion_tokens_details" "reasoning_tokens") (detail "output_tokens_details" "reasoning_tokens") }

private def proxyUsageOfEvent (jv : JVal) : ProxyUsage := Id.run do
  let ofUsageMeta (usageMeta : JVal) : ProxyUsage :=
    let cached := (usageMeta.fieldNat? "cachedContentTokenCount").getD 0
    let thought := (usageMeta.fieldNat? "thoughtsTokenCount").getD 0
    let prompt := (usageMeta.fieldNat? "promptTokenCount").getD 0
    { input := prompt - Nat.min prompt cached, cacheRead := cached
      reasoning := thought, output := (usageMeta.fieldNat? "candidatesTokenCount").getD 0 + thought }
  if let some usageMeta := (jv.fieldOrNull "response").field? "usageMetadata" then
    return ofUsageMeta usageMeta
  if let some usageMeta := jv.field? "usageMetadata" then
    return ofUsageMeta usageMeta
  let fromField (holder : JVal) : ProxyUsage := ((holder.field? "usage").map proxyUsageOfObject).getD {}
  let merge (a b : ProxyUsage) : ProxyUsage :=
    { input := Nat.max a.input b.input, output := Nat.max a.output b.output
      cacheCreate := Nat.max a.cacheCreate b.cacheCreate, cacheRead := Nat.max a.cacheRead b.cacheRead
      reasoning := Nat.max a.reasoning b.reasoning }
  #["message", "response"].foldl (fun acc key => merge acc (((jv.field? key).map fromField).getD {})) (fromField jv)

/-- Token usage of a buffered upstream response: a JSON body, or an SSE stream whose events report
    usage piecemeal (Anthropic sends input counts first and output counts last), merged per field. -/
def extractProxyUsage (body : ByteArray) : ProxyUsage := Id.run do
  let text := (String.fromUTF8? body).getD ""
  if let .ok jv := OrbBin.Json.parse text then
    return proxyUsageOfEvent jv
  let mut acc : ProxyUsage := {}
  for line in text.splitOn "\n" do
    let t := line.trimAscii.toString
    if t.startsWith "data:" then
      if let .ok jv := OrbBin.Json.parse ((t.drop 5).toString.trimAscii.toString) then
        let u := proxyUsageOfEvent jv
        acc := { input := Nat.max acc.input u.input, output := Nat.max acc.output u.output
                 cacheCreate := Nat.max acc.cacheCreate u.cacheCreate, cacheRead := Nat.max acc.cacheRead u.cacheRead
                 reasoning := Nat.max acc.reasoning u.reasoning }
  return acc

/-- Estimated cost in cents at the blended list price `estimateProxyUsageCostCents` assumes
    ($3 / $15 per million input / output tokens, cache writes at 1.25x and cache reads at 0.1x of input),
    rounded to the nearest cent. Core has no per-model price table. -/
def estimateUsageCostCents (u : ProxyUsage) : UInt64 :=
  Orb.Kernel.costCentsStep (u.input + u.cacheCreate).toUInt64 u.output.toUInt64 u.cacheCreate.toUInt64 u.cacheRead.toUInt64
    3000 15000 3750 300

private def insertUsageUnlocked (store : CoreStore) (nowEpochSec : UInt64) (model provider accountId apiKeyName missionId callerKind : String)
    (u : ProxyUsage) (requestedModel : String := "") (ownerUserId : String := "") (apiKeyId : String := "") : IO (Except String Unit) := do
  if u.total == 0 then return .ok ()
  let result ← execParamQueryUnlocked store.missionsDb
    ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cache_creation_tokens,cache_read_tokens,cost_cents," ++
     "provider,account_id,api_key_id,api_key_name,mission_id,caller_kind,reasoning_tokens,requested_model,owner_user_id) " ++
     "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,NULLIF(?10,''),?11,NULLIF(?12,''),?13,?14,NULLIF(?15,''),?16) RETURNING id;")
    #[formatEpochIso8601Utc nowEpochSec, model, toString u.input, toString u.output, toString u.cacheCreate, toString u.cacheRead,
      toString (estimateUsageCostCents u), provider, accountId, apiKeyId, apiKeyName, missionId, callerKind, toString u.reasoning,
      requestedModel, ownerUserId]
  match result with
  | .error e => return .error e
  | .ok rows => if rows.size == 2 then return .ok () else return .error "native_usage_insert_missing"

/-- Appends one `proxy_usage` row; calls that report no tokens are not recorded. -/
def recordProxyUsage (store : CoreStore) (nowEpochSec : UInt64) (model provider accountId apiKeyName missionId callerKind : String)
    (u : ProxyUsage) (requestedModel : String := "") (ownerUserId : String := "") (apiKeyId : String := "") : IO Unit := do
  if u.total == 0 then return
  discard <| store.missionsDb.mu.atomically do
    insertUsageUnlocked store nowEpochSec model provider accountId apiKeyName missionId callerKind
      u requestedModel ownerUserId apiKeyId

/-- A resumed agy conversation reports cumulative counters. Replayed or
    out-of-order samples cannot move a component's high-water mark back. -/
def agyIncrement (previous current : Nat) : Nat := current - previous

theorem agy_increment_conserves (previous current : Nat) :
    previous + agyIncrement previous current = max previous current := by
  unfold agyIncrement
  omega

theorem agy_replay_is_free (previous current : Nat) :
    agyIncrement (previous + agyIncrement previous current) current = 0 := by
  unfold agyIncrement
  omega

private def recordAgySnapshot (store : CoreStore) (owner conversation : String) (sample : ProxyUsage)
    (appendUsage : ProxyUsage → IO (Except String Unit)) : IO (Except String Unit) := do
  let query := execParamQueryUnlocked store.missionsDb
  let rows ← query "SELECT inp,outp,cached FROM agy_usage_cursor WHERE owner=?1 AND conversation=?2;" #[owner,conversation]
  let .ok rows := rows | return rows.map fun _ => ()
  let mut previous : ProxyUsage := {}
  if let some row := rows[1]? then
    if row[0]? == some "" then
      previous := sample
    else
      let some i := row[0]?.bind String.toNat? | return .error "invalid agy input cursor"
      let some o := row[1]?.bind String.toNat? | return .error "invalid agy output cursor"
      let some c := row[2]?.bind String.toNat? | return .error "invalid agy cache cursor"
      previous := { input := i, output := o, cacheRead := c }
  let delta : ProxyUsage := {
    input := agyIncrement previous.input sample.input
    output := agyIncrement previous.output sample.output
    cacheRead := agyIncrement previous.cacheRead sample.cacheRead }
  let saved ← query
    ("INSERT INTO agy_usage_cursor(owner,conversation,inp,outp,cached) VALUES(?1,?2,?3,?4,?5) " ++
     "ON CONFLICT(owner,conversation) DO UPDATE SET inp=excluded.inp,outp=excluded.outp,cached=excluded.cached;")
    #[owner, conversation, toString (previous.input + delta.input), toString (previous.output + delta.output),
      toString (previous.cacheRead + delta.cacheRead)]
  if let .error e := saved then return .error e
  appendUsage delta

/-- Caller owns the missions transaction, including any remote run receipt. -/
def recordNativeHarnessUsageUnlocked (store : CoreStore) (nowEpochSec : UInt64)
    (harness model missionId parentMissionId requestedModel : String)
    (inputTokens outputTokens cacheReadTokens : Nat) (ownerUserId : String := "")
    (conversationId : String := "") : IO (Except String Unit) := do
  if inputTokens + outputTokens + cacheReadTokens == 0 then return .ok ()
  let h := harness.trimAscii.toString.toLower
  let provider := match h with
    | "antigravity" | "agy" => "antigravity"
    | "grok" => "xai"
    | "claudecode" | "claude" => "anthropic"
    | "codex" => "openai"
    | "vibe" => "mistral"
    | other => if other.isEmpty then "unknown" else other
  let callerKind := if parentMissionId.trimAscii.toString.isEmpty then "mission" else "subagent"
  let effModel := if model.trimAscii.toString.isEmpty then provider else model.trimAscii.toString
  if provider == "antigravity" && !conversationId.isEmpty then
    let sample : ProxyUsage := { input := inputTokens, output := outputTokens, cacheRead := cacheReadTokens }
    recordAgySnapshot store ownerUserId conversationId sample fun delta =>
      insertUsageUnlocked store nowEpochSec effModel provider "native:antigravity" "" missionId callerKind
        delta requestedModel ownerUserId
  else
    insertUsageUnlocked store nowEpochSec effModel provider s!"native:{provider}" "" missionId callerKind
      { input := inputTokens, output := outputTokens, cacheRead := cacheReadTokens } requestedModel ownerUserId

/-- Records turn-level token usage from a native harness that did not pass through Core's HTTP proxy
    (such as direct Antigravity or Grok turns) so `GET /api/resources/overview` accounts for it without
    double-counting proxied runs. -/
def recordNativeHarnessUsage (store : CoreStore) (nowEpochSec : UInt64)
    (harness model missionId parentMissionId requestedModel : String)
    (inputTokens outputTokens cacheReadTokens : Nat) (ownerUserId : String := "")
    (conversationId : String := "") : IO Unit := do
  if inputTokens + outputTokens + cacheReadTokens == 0 then return
  let result ← withImmediateTx store.missionsDb <|
    recordNativeHarnessUsageUnlocked store nowEpochSec harness model missionId parentMissionId requestedModel
      inputTokens outputTokens cacheReadTokens ownerUserId conversationId
  if let .error _ := result then IO.eprintln "failed to persist native usage"

end OrbCore.Proxy
