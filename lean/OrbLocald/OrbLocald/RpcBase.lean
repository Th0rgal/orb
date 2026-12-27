import Std.Sync.Mutex
import LeanSys
import Orb.Kernel
import Orb.LaunchAdmission
import OrbNetLeaf
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.Sqlite
import OrbBin.GitWorkspace
import OrbBin.ClaudeControl
import OrbBin.HarnessProxy
import OrbBin.GoogleAiPlan
import OrbLocald.Spec
import OrbLocald.NativeChrome

/-
  OrbLocald.RpcBase: orb-locald's state record (`LocaldState`) and the definitions it is built
  from, split out of `OrbLocald.Rpc` so `OrbLocald.RpcState` can hold the process-wide state
  without `OrbLocald.Rpc` itself containing `initialize` (turbo-lean never caches a module with
  both `initialize` and host reads, nor anything importing it). `0 import Lean`.
-/

namespace OrbLocald.Rpc

open OrbBin.Json
open OrbLocald.Spec

def defaultFailoverOrigins : Array String := #[
  "https://orbcore.thomas.md",
  "https://agent-backend.thomas.md",
  "https://agent-backend.nico-best-pc-ever.ovh"
]

/-- Ordered Edge-diverse candidate HTTPS origins matching `candidateApiUrls` in `orb/src/api.ts`:
    - Hosted Orb endpoints rotate across distinct network edges (`orbcore.thomas.md` -> Cloudflare BBR `agent-backend.thomas.md` -> direct OVH `agent-backend.nico-best-pc-ever.ovh`).
    - Custom/self-hosted origins never leak requests to hosted failover endpoints. -/
def candidateOriginsFor (raw : String) : Array String :=
  let clean := OrbBin.PosixExt.stripTrailingSlash raw.trimAscii.toString
  if clean.isEmpty || !clean.startsWith "https://" ||
     clean.toList.any (fun c => c.toNat ≤ 0x20 || c.toNat == 0x7F) then
    defaultFailoverOrigins
  else
    let low := clean.toLower
    if low == "https://orbcore.thomas.md" then
      #[clean, "https://agent-backend.thomas.md", "https://agent-backend.nico-best-pc-ever.ovh"]
    else if low == "https://agent-backend.nico-best-pc-ever.ovh" then
      #[clean, "https://agent-backend.thomas.md", "https://orbcore.thomas.md"]
    else if low == "https://agent-backend.thomas.md" then
      #[clean, "https://orbcore.thomas.md", "https://agent-backend.nico-best-pc-ever.ovh"]
    else
      #[clean]

abbrev candidateFailoverOrigins := candidateOriginsFor

/-- Classify local transport proxy requests into `P0` (`0`), `P1` (`1`), or `P2` (`2`) priority lanes. -/
def classifyProxyRequestPriority (method relPath : String) (explicitPrio? : Option String := none) : UInt8 :=
  match explicitPrio? with
  | some "p0" | some "0" => 0
  | some "p2" | some "2" => 2
  | some "p1" | some "1" => 1
  | _ =>
    let m := method.trimAscii.toString.toUpper
    let p := (relPath.splitOn "?").head?.getD relPath
    if p == "/api/file-resources" || p.endsWith "/inbox-digest" || p.endsWith "/opened" ||
       p.startsWith "/api/control/inbox-state/seen/" then
      1
    else if m != "GET" && m != "HEAD" && m != "OPTIONS" then
      0
    else if p == "/api/health" || p.startsWith "/api/auth/" || p.startsWith "/api/bitwarden/" || p.startsWith "/api/privilege-access/" then
      0
    else if p.startsWith "/api/software" || p.startsWith "/api/stats" ||
            p.startsWith "/api/providers/antigravity-models" ||
            p.startsWith "/api/antigravity-models" || p.startsWith "/api/crons" ||
            p.startsWith "/api/library/skill-delivery" || p.startsWith "/api/ai/providers/usage" ||
            p.startsWith "/api/usage-telemetry" || p.startsWith "/api/remote-nodes" ||
            p.endsWith "/context/conflicts" || p.endsWith "/context/manifest" ||
            p.endsWith "/automations" || p.endsWith "/machine-transfer" ||
            p.endsWith "/files" || (p.splitOn "/files/").length > 1 then
      2
    else
      1

/-- True when an upstream proxy request's latency reflects server-side subprocess/provider work
    rather than network link RTT, so it must not update `originHealth.srttMs`. -/
def isComputeBoundProxyRequest (method relPath : String) : Bool :=
  let m := method.trimAscii.toString.toUpper
  let p := (relPath.splitOn "?").head?.getD relPath
  (m != "GET" && m != "HEAD" && m != "OPTIONS") ||
  p == "/api/file-resources" ||
  p.endsWith "/inbox-digest" ||
  p.startsWith "/api/software" ||
  p.startsWith "/api/stats" ||
  p.startsWith "/api/resources/" ||
  p.startsWith "/api/usage" ||
  p.startsWith "/api/proxy-health" ||
  p.startsWith "/api/providers/antigravity-models" ||
  p.startsWith "/api/antigravity-models" ||
  p == "/api/ai/providers/usage" ||
  (p.startsWith "/api/ai/providers/" && p.endsWith "/usage")

/-- Per-origin EWMA RTT and cooldown health tracked inside `orb-locald`. -/
structure OriginHealthEntry where
  origin              : String
  srttMs              : UInt32 := 0
  rttVarMs            : UInt32 := 0
  consecutiveFailures : UInt32 := 0
  cooldownUntilMs     : Nat := 0
  deriving Repr, Inhabited

/-- Rank candidate origins so non-cooled origins come first while preserving configured tie-break order. -/
def rankFailoverOrigins (origins : Array String) (health : Array OriginHealthEntry) (nowMs : Nat) : Array String :=
  let isCooled (orig : String) : Bool :=
    match health.find? (fun h => h.origin == orig) with
    | some h => h.cooldownUntilMs > nowMs
    | none => false
  let healthy := origins.filter (fun o => !isCooled o)
  let cooled := origins.filter isCooled
  healthy ++ cooled

def defaultDohEndpoints : Array String := #[
  "https://1.1.1.1/dns-query",
  "https://8.8.8.8/dns-query"
]

structure TransportBridgeState where
  proxyPort        : UInt16 := 19480
  bridgeUuid       : String := "00000000-0000-4000-8000-000000000001"
  shardPorts       : Array UInt16 := #[19481, 19482, 19483, 19484, 19485, 19486]
  configuredTarget : String := "https://orbcore.thomas.md"
  failoverOrigins  : Array String := defaultFailoverOrigins
  dohEndpoints     : Array String := defaultDohEndpoints
  deriving Repr, Inhabited

def TransportBridgeState.proxyBaseUrl (st : TransportBridgeState) : String :=
  s!"http://127.0.0.1:{st.proxyPort}/__orb_tx/{st.bridgeUuid}"

def TransportBridgeState.streamProxyBaseUrls (st : TransportBridgeState) : Array String :=
  st.shardPorts.map fun p => s!"http://127.0.0.1:{p}/__orb_tx/{st.bridgeUuid}"

def TransportBridgeState.toJson (st : TransportBridgeState) : JVal :=
  .obj #[
    ("proxy_base_url", .str st.proxyBaseUrl),
    ("stream_proxy_base_urls", .arr (st.streamProxyBaseUrls.map .str)),
    ("configured_target", .str st.configuredTarget),
    ("failover_origins", .arr (st.failoverOrigins.map .str)),
    ("doh_endpoints", .arr (st.dohEndpoints.map .str))
  ]

/-- Read `n` CSPRNG bytes from `/dev/urandom` as lowercase hex (`2*n` chars). -/
def randomHexBytes (nBytes : Nat := 16) : IO String := do
  let h ← IO.FS.Handle.mk "/dev/urandom" .read
  let bs ← h.read nBytes.toUSize
  return LeanSys.Auth.bytesToHexLower bs

/-- Generate a RFC 4122 v4 random UUID (`8-4-4-4-12` lowercase hex) from `/dev/urandom`. -/
def randomUuidV4 : IO String := do
  let h ← IO.FS.Handle.mk "/dev/urandom" .read
  let raw ← h.read 16
  if raw.size < 16 then
    return "550e8400-e29b-41d4-a716-446655440000"
  let b6 := ((raw.get! 6) &&& 0x0F) ||| 0x40
  let b8 := ((raw.get! 8) &&& 0x3F) ||| 0x80
  let mut patched := ByteArray.emptyWithCapacity 16
  for i in [0:16] do
    if i == 6 then patched := patched.push b6
    else if i == 8 then patched := patched.push b8
    else patched := patched.push (raw.get! i)
  let hex := LeanSys.Auth.bytesToHexLower patched
  return (hex.take 8).toString ++ "-" ++
         ((hex.drop 8).take 4).toString ++ "-" ++
         ((hex.drop 12).take 4).toString ++ "-" ++
         ((hex.drop 16).take 4).toString ++ "-" ++
         (hex.drop 20).toString

/-- Check if an HTTP method is safe to retry across failover origins without Idempotency-Key. -/
def isSafeHttpMethod (m : String) : Bool :=
  let u := m.toUpper
  u == "GET" || u == "HEAD" || u == "OPTIONS"

/-- The caller reconciles archive receipts. Keep one origin attempt even with a
    key. The H2 pool can retry one explicitly unprocessed stream, so budget
    both connection + response windows inside the caller’s 30 second timeout. -/
def transferArchiveBudget? (method path : String) : Option (UInt32 × UInt32) :=
  match ((path.splitOn "?").headD "").splitOn "/" with
  | ["", "api", "control", "missions", mid, "transfer-archive"] =>
    if method.toUpper == "POST" && !mid.isEmpty then some (4000, 9000) else none
  | _ => none

/-- Decide whether a transport request may fail over to `nextOriginIdx`. -/
def canFailoverRequest (method : String) (hasIdempotencyKey : Bool)
    (nextOriginIdx : Nat) (origins : Array String) : Bool :=
  let safeFlag : UInt8 := if isSafeHttpMethod method then 1 else 0
  let idemFlag : UInt8 := if hasIdempotencyKey then 1 else 0
  let nextU8 : UInt8 := UInt8.ofNat (min nextOriginIdx 255)
  let countU8 : UInt8 := UInt8.ofNat (min origins.size 255)
  verifyTransportWriteRetry safeFlag idemFlag nextU8 countU8 == 1

/-- Every hosted edge fronts the same Core, so a Core restart (a deploy: ~10–15 s) fails them all
    at once. A request that may fail over (`canFailoverRequest`'s notion: a safe method or an
    `Idempotency-Key`) starts the rotation again after a short backoff while fewer than
    `coreRestartRetryStartMs` have passed, which bounds the whole wait to about 20 s, under the
    desktop's 30 s request timeout. -/
def coreRestartRetryStartMs : Nat := 16000

def coreRestartBackoffMs (round : Nat) : Nat :=
  match round with
  | 0 => 500
  | 1 => 1000
  | 2 => 2000
  | _ => 3000

def canRetryOriginRound (method : String) (hasIdempotencyKey : Bool) (elapsedMs round : Nat) : Bool :=
  (isSafeHttpMethod method || hasIdempotencyKey) &&
    elapsedMs + coreRestartBackoffMs round < coreRestartRetryStartMs

/-- An edge answering for a Core it cannot reach (gateway errors, Cloudflare 52x), as opposed to
    an error Core itself returned. -/
def isEdgeGatewayStatus (status : Nat) : Bool :=
  status == 502 || status == 504 || (520 ≤ status && status ≤ 524) || status == 530

/-- The 502 body when no edge answered: names the origin the user configured (`primary`), not the
    last edge tried, plus every edge tried, the last failure, and how long Orb kept trying. -/
def upstreamUnreachablePayload (primary : String) (tried : Array String) (reason : String)
    (attempts elapsedMs : Nat) : JVal :=
  .obj #[
    ("error", .str "upstream_unreachable"),
    ("reason", .str reason),
    ("origin", .str primary),
    ("tried", .arr (tried.map .str)),
    ("attempts", JVal.nat attempts),
    ("elapsed_ms", JVal.nat elapsedMs)
  ]

private def isHexChar (c : Char) : Bool :=
  ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f') || ('A' ≤ c && c ≤ 'F')

/-- Strict canonical `8-4-4-4-12` hex UUID check matching `macos_shell/signer/main.swift`. -/
def isCanonicalUuid (s : String) : Bool :=
  if s.utf8ByteSize != 36 then false
  else
    match s.splitOn "-" with
    | [p1, p2, p3, p4, p5] =>
      p1.utf8ByteSize == 8 && p2.utf8ByteSize == 4 && p3.utf8ByteSize == 4 &&
      p4.utf8ByteSize == 4 && p5.utf8ByteSize == 12 &&
      [p1, p2, p3, p4, p5].all (fun part => part.toList.all isHexChar)
    | _ => false

/-- Check whether a Paloma approval payload is eligible to reuse Touch ID grace
    (matches `macos_shell/signer/main.swift` line-by-line: `paloma-approval-v1`, non-empty summary,
    exact `/api/bitwarden/requests/<canonical-uuid>/approve|reject` without `//` collapse). -/
def isPalomaPayloadGraceEligible (payload : String) : Bool :=
  let lines := (payload.splitOn "\n").toArray
  if lines.size >= 6 && lines[0]! == "paloma-approval-v1" && !(lines[5]!).trimAscii.toString.isEmpty then
    let routeParts := ((lines[2]!).splitOn " ").toArray
    if routeParts.size == 2 then
      let isPost : UInt8 := if routeParts[0]! == "POST" then 1 else 0
      let rawPath := routeParts[1]!
      let segs := (rawPath.splitOn "/").toArray
      if rawPath.startsWith "/" && segs.size == 6 && segs[0]! == "" then
        let isBw : UInt8 :=
          if segs[1]! == "api" && segs[2]! == "bitwarden" && segs[3]! == "requests" then 1 else 0
        let u := segs[4]!
        let uuidLen : UInt32 := if isCanonicalUuid u then UInt32.ofNat u.utf8ByteSize else 0
        let act := segs[5]!
        let actCode : UInt8 := if act == "approve" then 1 else if act == "reject" then 2 else 0
        verifyPalomaGraceEligible isPost isBw uuidLen actCode == 1
      else false
    else false
  else false

structure SubscriptionEntry where
  token   : Nat
  channel : String
  target? : Option String := none
  active  : Bool := true
  deriving Repr, Inhabited

/-- Lifecycle states for a run-scoped interactive tool / bridge slot (`SM-11`).
    `"native-*"` request ids share this exact lifecycle with zero prefix bypass. -/
inductive InteractiveToolSlotLifecycle where
  | waitingAck
  | earlyBuffered
  | answered (responseJson : JVal)
  | cancelled (reason : String)
  deriving Repr, Inhabited, BEq

def InteractiveToolSlotLifecycle.isActive : InteractiveToolSlotLifecycle → Bool
  | .waitingAck | .earlyBuffered => true
  | .answered _ | .cancelled _   => false

def InteractiveToolSlotLifecycle.label : InteractiveToolSlotLifecycle → String
  | .waitingAck     => "waiting_ack"
  | .earlyBuffered  => "early_buffered"
  | .answered _     => "answered"
  | .cancelled _    => "cancelled"

structure InteractiveToolSlot where
  runId         : String
  sessionEpoch  : UInt64
  requestId     : String
  payload       : JVal
  payloadDigest : String
  lifecycle     : InteractiveToolSlotLifecycle
  deriving Repr, Inhabited, BEq

structure RunToolSlotTable where
  runId        : String
  currentEpoch : UInt64 := 1
  slots        : Array InteractiveToolSlot := #[]
  deriving Repr, Inhabited

structure InteractiveToolHubState where
  maxCap : UInt16 := maxInteractiveToolSlots.toUInt16
  runs   : Array RunToolSlotTable := #[]
  deriving Repr, Inhabited

private partial def canonicalizeJsonValue : JVal → JVal
  | .null => .null
  | .bool b => .bool b
  | .num raw => .num raw.trimAscii.toString
  | .str s => .str s
  | .arr xs => .arr (xs.map canonicalizeJsonValue)
  | .obj kvs =>
    let mapped := kvs.map fun (k, v) => (k, canonicalizeJsonValue v)
    let sorted := mapped.qsort (fun a b => a.1 < b.1)
    .obj sorted

def digestToolPayload (payload : JVal) : String :=
  let canon := renderCompact (canonicalizeJsonValue payload)
  LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes canon.toUTF8)

def InteractiveToolSlot.toSummaryJson (s : InteractiveToolSlot) : JVal :=
  let base : Array (String × JVal) := #[
    ("run_id", .str s.runId),
    ("session_epoch", JVal.uint64 s.sessionEpoch),
    ("request_id", .str s.requestId),
    ("state", .str s.lifecycle.label),
    ("active", .bool s.lifecycle.isActive),
    ("payload_digest", .str s.payloadDigest),
    ("payload", s.payload)
  ]
  let extra : Array (String × JVal) := match s.lifecycle with
    | .answered resp => #[("answer", resp)]
    | .cancelled r   => #[("cancel_reason", .str r)]
    | _              => #[]
  .obj (base ++ extra)

def InteractiveToolSlot.toClientRequestJson (s : InteractiveToolSlot) : JVal :=
  match s.payload with
  | .obj _ =>
    if (s.payload.fieldStr? "id").isSome then s.payload
    else s.payload.setField "id" (.str s.requestId)
  | _ =>
    .obj #[("id", .str s.requestId), ("method", .str "questions"), ("params", s.payload)]

def RunToolSlotTable.activeCount (tbl : RunToolSlotTable) : Nat :=
  (tbl.slots.filter fun s => s.sessionEpoch == tbl.currentEpoch && s.lifecycle.isActive).size

def RunToolSlotTable.firstActiveSlot? (tbl : RunToolSlotTable) : Option InteractiveToolSlot :=
  tbl.slots.find? fun s => s.sessionEpoch == tbl.currentEpoch && s.lifecycle.isActive

def InteractiveToolHubState.findRun? (hub : InteractiveToolHubState) (runId : String) : Option RunToolSlotTable :=
  hub.runs.find? fun r => r.runId == runId

private def upsertRunTable (hub : InteractiveToolHubState) (tbl : RunToolSlotTable) : InteractiveToolHubState :=
  if hub.runs.any (fun r => r.runId == tbl.runId) then
    { hub with runs := hub.runs.map (fun r => if r.runId == tbl.runId then tbl else r) }
  else
    { hub with runs := hub.runs.push tbl }

private def cancelPriorEpochs (slots : Array InteractiveToolSlot) (newEpoch : UInt64) (reason : String) :
    Array InteractiveToolSlot :=
  slots.map fun s =>
    if s.sessionEpoch < newEpoch && s.lifecycle.isActive then
      { s with lifecycle := .cancelled reason }
    else s

/-- Admit or replay a run-scoped interactive tool slot (`register` or `offer_early`),
    gated authoritatively by `OrbLocald.Spec.verifyInteractiveToolSlotAdmit`.
    Never evicts active `waitingAck` or `earlyBuffered` slots; returns explicit errors on
    stale epoch, conflicting duplicate payload, or capacity exhaustion (`interactive_slot_backpressure`). -/
def InteractiveToolHubState.admitSlot
    (hub : InteractiveToolHubState)
    (runId : String)
    (sessionEpoch : UInt64)
    (requestId : String)
    (payload : JVal)
    (isEarly : Bool) : Except String (InteractiveToolSlot × Bool × InteractiveToolHubState) := do
  let cleanRun := runId.trimAscii.toString
  let cleanReq := requestId.trimAscii.toString
  let hasRunFlag : UInt8 := if cleanRun.isEmpty then 0 else 1
  let hasReqFlag : UInt8 := if cleanReq.isEmpty then 0 else 1
  let existingTbl : RunToolSlotTable :=
    (hub.findRun? cleanRun).getD { runId := cleanRun, currentEpoch := (if sessionEpoch > 0 then sessionEpoch else 1), slots := #[] }
  let curEpoch := existingTbl.currentEpoch
  let effectiveTbl : RunToolSlotTable :=
    if sessionEpoch > curEpoch then
      { existingTbl with
          currentEpoch := sessionEpoch,
          slots := cancelPriorEpochs existingTbl.slots sessionEpoch "superseded_epoch" }
    else existingTbl
  let digest := digestToolPayload payload
  let existingSlot? := effectiveTbl.slots.find? fun s =>
    s.sessionEpoch == sessionEpoch && s.requestId == cleanReq
  let (dupFlag, sameFlag, confFlag) : (UInt8 × UInt8 × UInt8) :=
    match existingSlot? with
    | none => (0, 0, 0)
    | some prev =>
      if prev.payloadDigest == digest then (1, 1, 0) else (1, 0, 1)
  let activeU16 : UInt16 := UInt16.ofNat (min effectiveTbl.activeCount 65535)
  let maxCapU16 : UInt16 := hub.maxCap
  let gateVerdict := verifyInteractiveToolSlotAdmit
    activeU16 maxCapU16 sessionEpoch curEpoch
    hasRunFlag hasReqFlag dupFlag sameFlag confFlag
  if gateVerdict != 1 then
    if hasRunFlag == 0 || hasReqFlag == 0 then
      throw "invalid_tool_slot_identity"
    else if sessionEpoch == 0 || curEpoch == 0 || sessionEpoch < curEpoch then
      throw "stale_session_epoch"
    else if dupFlag == 1 then
      match classifyToolSlotDuplicate sameFlag confFlag with
      | some .conflictingDuplicate => throw "duplicate_request_id_conflict"
      | _ => throw "invalid_tool_slot_duplicate"
    else if maxCapU16 < 1 || maxCapU16 > 256 then
      throw "invalid_tool_slot_capacity"
    else
      throw "interactive_slot_backpressure"
  match existingSlot? with
  | some prev =>
    -- Idempotent replay: promote `earlyBuffered` to `waitingAck` if `register` arrives after `offer_early`,
    -- while preserving `answered` / `cancelled` receipts verbatim without consuming an extra slot.
    let updatedSlot : InteractiveToolSlot :=
      match prev.lifecycle with
      | .earlyBuffered =>
        if !isEarly then { prev with lifecycle := .waitingAck } else prev
      | _ => prev
    let nextSlots := effectiveTbl.slots.map fun s =>
      if s.sessionEpoch == sessionEpoch && s.requestId == cleanReq then updatedSlot else s
    let nextHub := upsertRunTable hub { effectiveTbl with slots := nextSlots }
    return (updatedSlot, true, nextHub)
  | none =>
    let fresh : InteractiveToolSlot := {
      runId := cleanRun
      sessionEpoch := sessionEpoch
      requestId := cleanReq
      payload := payload
      payloadDigest := digest
      lifecycle := if isEarly then .earlyBuffered else .waitingAck
    }
    let nextTbl := { effectiveTbl with slots := effectiveTbl.slots.push fresh }
    let nextHub := upsertRunTable hub nextTbl
    return (fresh, false, nextHub)

def InteractiveToolHubState.answerSlot
    (hub : InteractiveToolHubState)
    (runId : String)
    (sessionEpoch? : Option UInt64)
    (requestId : String)
    (answerJson : JVal) : Except String (InteractiveToolSlot × InteractiveToolHubState) := do
  let cleanRun := runId.trimAscii.toString
  let cleanReq := requestId.trimAscii.toString
  if cleanRun.isEmpty || cleanReq.isEmpty then
    throw "invalid_tool_slot_identity"
  let some tbl := hub.findRun? cleanRun
    | throw "unknown_interactive_slot"
  let targetEpoch := sessionEpoch?.getD tbl.currentEpoch
  if targetEpoch == 0 || targetEpoch < tbl.currentEpoch then
    throw "stale_session_epoch"
  if targetEpoch > tbl.currentEpoch then
    throw "unknown_interactive_slot"
  let some slot := tbl.slots.find? (fun s => s.sessionEpoch == targetEpoch && s.requestId == cleanReq)
    | throw "unknown_interactive_slot"
  match slot.lifecycle with
  | .cancelled _ =>
    throw "cancelled_interactive_slot"
  | .answered prevAns =>
    if digestToolPayload prevAns == digestToolPayload answerJson then
      return (slot, hub)
    else
      throw "duplicate_answer_conflict"
  | .waitingAck | .earlyBuffered =>
    let updated := { slot with lifecycle := .answered answerJson }
    let nextSlots := tbl.slots.map fun s =>
      if s.sessionEpoch == targetEpoch && s.requestId == cleanReq then updated else s
    let nextHub := upsertRunTable hub { tbl with slots := nextSlots }
    return (updated, nextHub)

def InteractiveToolHubState.cancelRunSlots
    (hub : InteractiveToolHubState)
    (runId : String)
    (reason : String)
    (bumpEpoch : Bool) : (Nat × UInt64 × InteractiveToolHubState) :=
  let cleanRun := runId.trimAscii.toString
  match hub.findRun? cleanRun with
  | none => (0, 1, hub)
  | some tbl =>
    let cancelledCount := (tbl.slots.filter (·.lifecycle.isActive)).size
    let nextSlots := tbl.slots.map fun s =>
      if s.lifecycle.isActive then { s with lifecycle := .cancelled reason } else s
    let nextEpoch := if bumpEpoch then tbl.currentEpoch + 1 else tbl.currentEpoch
    let nextTbl := { tbl with currentEpoch := nextEpoch, slots := nextSlots }
    (cancelledCount, nextEpoch, upsertRunTable hub nextTbl)

def InteractiveToolHubState.reconcileRun
    (hub : InteractiveToolHubState)
    (runId : String)
    (sessionEpoch? : Option UInt64) : Except String (RunToolSlotTable × InteractiveToolHubState) := do
  let cleanRun := runId.trimAscii.toString
  if cleanRun.isEmpty then
    throw "invalid_tool_slot_identity"
  let existingTbl : RunToolSlotTable :=
    (hub.findRun? cleanRun).getD { runId := cleanRun, currentEpoch := (sessionEpoch?.filter (· > 0) |>.getD 1), slots := #[] }
  match sessionEpoch? with
  | none =>
    let nextHub := upsertRunTable hub existingTbl
    return (existingTbl, nextHub)
  | some reqEpoch =>
    if reqEpoch == 0 || reqEpoch < existingTbl.currentEpoch then
      throw "stale_session_epoch"
    else if reqEpoch > existingTbl.currentEpoch then
      let nextTbl : RunToolSlotTable := {
        existingTbl with
          currentEpoch := reqEpoch
          slots := cancelPriorEpochs existingTbl.slots reqEpoch "superseded_epoch"
      }
      let nextHub := upsertRunTable hub nextTbl
      return (nextTbl, nextHub)
    else
      let nextHub := upsertRunTable hub existingTbl
      return (existingTbl, nextHub)

/-- Outbound journal frame buffered on `orb-locald` until Core acknowledges `seq` (`SM-26`). -/
structure ClientLinkJournalFrame where
  seq       : UInt64
  missionId : String
  payload   : JVal
  deriving Repr, Inhabited, BEq

/-- Start-result receipt recorded by `client_link_start_result` (`SM-26`). -/
structure ClientLinkStartReceipt where
  requestId : String
  ok        : Bool
  missionId : Option String := none
  errorMsg  : Option String := none
  deriving Repr, Inhabited, BEq

/-- Epoch-scoped capability latch, 256-frame outbound journal ring, and reconnect resync state (`SM-26`). -/
structure ClientLinkState where
  connected          : Bool := false
  endpoint           : String := ""
  serverBuild        : String := ""
  unsupportedLatched : Bool := false
  maxCap             : UInt16 := maxClientLinkOutboundFrames.toUInt16
  lastAckedSeq       : UInt64 := 0
  headSeq            : UInt64 := 0
  unackedFrames      : Array ClientLinkJournalFrame := #[]
  carriedMissions    : Array String := #[]
  harnesses          : JVal := .arr #[]
  startReceipts      : Array ClientLinkStartReceipt := #[]
  deriving Repr, Inhabited

def normalizeEndpointKey (raw : String) : String :=
  OrbBin.PosixExt.stripTrailingSlash raw.trimAscii.toString

/-- Update `(endpoint, server_build)` capability latch via `verifyCapabilityLatch` (`OrbLocald.Spec`). -/
def ClientLinkState.stepEndpointEpoch
    (cl : ClientLinkState)
    (rawEndpoint : String)
    (observedBuild? : Option String := none)
    (observedHttpStatus : UInt16 := 0) : ClientLinkState :=
  let nextEp := normalizeEndpointKey rawEndpoint
  let cleanBuild? := observedBuild?.map (·.trimAscii.toString) |>.filter (fun s => !s.isEmpty)
  let sameEp : UInt8 := if !cl.endpoint.isEmpty && cl.endpoint == nextEp then 1 else 0
  let hasObsB : UInt8 := if cleanBuild?.isSome then 1 else 0
  let sameB : UInt8 :=
    match cleanBuild? with
    | none => 1
    | some b => if !cl.serverBuild.isEmpty && cl.serverBuild == b then 1 else 0
  let prevL : UInt8 := if cl.unsupportedLatched then 1 else 0
  let latchedNext : Bool :=
    verifyCapabilityLatch prevL sameEp sameB observedHttpStatus hasObsB == 1
  let nextBuild : String :=
    if sameEp == 0 then cleanBuild?.getD ""
    else match cleanBuild? with
      | some b => b
      | none => cl.serverBuild
  let nextConnected : Bool :=
    if latchedNext then false
    else if sameEp == 0 then false
    else cl.connected
  { cl with
      endpoint := if nextEp.isEmpty then cl.endpoint else nextEp
      serverBuild := nextBuild
      unsupportedLatched := latchedNext
      connected := nextConnected
      carriedMissions := if sameEp == 0 then #[] else cl.carriedMissions }

/-- Enqueue one outbound client-link journal frame gated by `verifyJournalRingStep` (`op = 0`).
    Returns `"client_link_journal_backpressure"` at 256 unacked frames instead of overwriting. -/
def ClientLinkState.enqueueFrame
    (cl : ClientLinkState)
    (missionId : String)
    (payload : JVal) : Except String (ClientLinkJournalFrame × ClientLinkState) := do
  if cl.unsupportedLatched then
    throw "client_link_unsupported_for_epoch"
  let unackedU16 := UInt16.ofNat (min cl.unackedFrames.size 65535)
  let targetSeq := if cl.headSeq < 0xFFFFFFFFFFFFFFFF then cl.headSeq + 1 else cl.headSeq
  if verifyJournalRingStep 0 unackedU16 cl.maxCap cl.lastAckedSeq cl.headSeq targetSeq != 1 then
    throw "client_link_journal_backpressure"
  let cleanMission := missionId.trimAscii.toString
  let frame : ClientLinkJournalFrame := {
    seq := targetSeq
    missionId := cleanMission
    payload := payload
  }
  let nextFrames := cl.unackedFrames.push frame
  let nextCarried :=
    if cleanMission.isEmpty || cl.carriedMissions.contains cleanMission then cl.carriedMissions
    else cl.carriedMissions.push cleanMission
  return (frame, { cl with headSeq := targetSeq, unackedFrames := nextFrames, carriedMissions := nextCarried })

/-- Apply cumulative `ackSeq` gated by `verifyJournalRingStep` (`op = 1`). -/
def ClientLinkState.ackUpTo
    (cl : ClientLinkState)
    (ackSeq : UInt64) : Except String ClientLinkState := do
  let unackedU16 := UInt16.ofNat (min cl.unackedFrames.size 65535)
  if verifyJournalRingStep 1 unackedU16 cl.maxCap cl.lastAckedSeq cl.headSeq ackSeq != 1 then
    throw "client_link_invalid_ack_seq"
  let remaining := cl.unackedFrames.filter (fun f => f.seq > ackSeq)
  return { cl with lastAckedSeq := ackSeq, unackedFrames := remaining }

/-- Compute reconnect resync replay window `(replayFromSeq, framesToReplay)` gated by `verifyJournalRingStep` (`op = 2`). -/
def ClientLinkState.resyncWindow
    (cl : ClientLinkState)
    (peerAckSeq : UInt64) : Except String (UInt64 × Array ClientLinkJournalFrame) := do
  let unackedU16 := UInt16.ofNat (min cl.unackedFrames.size 65535)
  if verifyJournalRingStep 2 unackedU16 cl.maxCap cl.lastAckedSeq cl.headSeq peerAckSeq != 1 then
    throw "client_link_invalid_resync_cursor"
  let floorSeq := if peerAckSeq > cl.lastAckedSeq then peerAckSeq else cl.lastAckedSeq
  let window := cl.unackedFrames.filter (fun f => f.seq > floorSeq)
  return (floorSeq, window)

def ClientLinkState.hasPendingForMission (cl : ClientLinkState) (missionId : String) : Bool :=
  let clean := missionId.trimAscii.toString
  if clean.isEmpty then !cl.unackedFrames.isEmpty
  else cl.unackedFrames.any (fun f => f.missionId == clean)

def ClientLinkState.hasCarriedMission (cl : ClientLinkState) (missionId : String) : Bool :=
  let clean := missionId.trimAscii.toString
  if clean.isEmpty then !cl.carriedMissions.isEmpty
  else cl.carriedMissions.contains clean

def ClientLinkState.toSummaryJson (cl : ClientLinkState) : JVal :=
  .obj #[
    ("active", .bool (cl.connected && !cl.unsupportedLatched)),
    ("connected", .bool cl.connected),
    ("endpoint", .str cl.endpoint),
    ("server_build", .str cl.serverBuild),
    ("unsupported_latched", .bool cl.unsupportedLatched),
    ("max_cap", JVal.nat cl.maxCap.toNat),
    ("last_acked_seq", JVal.uint64 cl.lastAckedSeq),
    ("head_seq", JVal.uint64 cl.headSeq),
    ("unacked_count", JVal.nat cl.unackedFrames.size)
  ]

/-- Parse a typed `409 Conflict` tag (`1..5`) from explicit code or structured payload (`SM-23` / `SM-26`). -/
def parseConflictTagCode (code : String) : UInt8 :=
  let c := code.trimAscii.toString.toLower
  if c == "stopping" || c == "remote_job_still_running" then 1
  else if c == "non_terminal_run" || c == "already_running" then 2
  else if c == "already_ended" then 3
  else if c == "moved" || c == "transferred" then 4
  else if c == "stale_receipt" || c == "fenced_receipt" then 5
  else 0

def conflictTagName : UInt8 → String
  | 1 => "stopping"
  | 2 => "non_terminal_run"
  | 3 => "already_ended"
  | 4 => "moved"
  | 5 => "stale_receipt"
  | _ => "unclassified"

/-- Classify an HTTP status + typed conflict code via `verifyLocalConflictDisposition` (`OrbLocald.Spec`). -/
def classifyLocalOriginConflict (httpStatus : UInt16) (code : String) : Option (UInt8 × Bool) :=
  let tag := parseConflictTagCode code
  if verifyLocalConflictDisposition httpStatus tag 1 == 1 then
    some (tag, true)
  else if verifyLocalConflictDisposition httpStatus tag 0 == 1 then
    some (tag, false)
  else
    none

/-- Durable in-memory local-origin mission row managed by `local_origin_*` (`SM-26`). -/
structure LocalOriginEntry where
  id                : String
  runId             : String := ""
  endpoint          : String
  title             : String
  status            : String := "active"
  statusMessage     : Option String := none
  backend           : String := "opencode"
  workingDirectory  : String := "."
  rawPrompt         : String := ""
  deliveredPrompt   : String := ""
  localSyncPending  : Bool := true
  localRunActive    : Bool := true
  syncSeq           : UInt64 := 1
  ackedSeq          : UInt64 := 0
  syncText          : String := ""
  syncError         : Option String := none
  syncLocalOnly     : Bool := false
  observedAt        : UInt64 := 0
  lastConflictCode  : Option String := none
  retryableConflict : Bool := false
  project           : String := ""
  folder            : Option String := none
  tags              : Array String := #["placement:client"]
  modelOverride     : Option String := none
  modelEffort       : Option String := none
  serviceTier       : Option String := none
  cyberAccess       : Option String := none
  createdAt         : String := ""
  updatedAt         : String := ""
  history           : Array JVal := #[]
  deriving Repr, Inhabited

def LocalOriginEntry.toMissionJson (e : LocalOriginEntry) : JVal :=
  let base : Array (String × JVal) := #[
    ("id", .str e.id),
    ("endpoint", .str e.endpoint),
    ("title", .str e.title),
    ("status", .str e.status),
    ("backend", .str e.backend),
    ("working_directory", .str e.workingDirectory),
    ("delivered_prompt", .str e.deliveredPrompt),
    ("placement_kind", .str "client"),
    ("local_sync_pending", .bool e.localSyncPending),
    ("local_run_active", .bool e.localRunActive),
    ("sync_seq", JVal.uint64 e.syncSeq),
    ("acked_seq", JVal.uint64 e.ackedSeq),
    ("sync_text", .str e.syncText),
    ("total_cost_cents", JVal.nat 0),
    ("tags", .arr (e.tags.map .str)),
    ("history", .arr e.history),
    ("created_at", .str (if e.createdAt.isEmpty then "1970-01-01T00:00:00Z" else e.createdAt)),
    ("updated_at", .str (if e.updatedAt.isEmpty then "1970-01-01T00:00:00Z" else e.updatedAt))
  ]
  let withStatusMsg :=
    match e.statusMessage with | some sm => base.push ("status_message", .str sm) | none => base
  let withRun :=
    if e.runId.isEmpty then withStatusMsg else withStatusMsg.push ("run_id", .str e.runId)
  let withRawPrompt :=
    if e.rawPrompt.isEmpty then withRun else withRun.push ("raw_prompt", .str e.rawPrompt)
  let withSyncErr :=
    match e.syncError with | some se => withRawPrompt.push ("local_sync_error", .str se) | none => withRawPrompt
  let withLocalOnly :=
    if e.syncLocalOnly then withSyncErr.push ("local_sync_local_only", .bool true) else withSyncErr
  let withProj :=
    if e.project.isEmpty then withLocalOnly else withLocalOnly.push ("project", .str e.project)
  let withFolder :=
    match e.folder with | some f => withProj.push ("folder", .str f) | none => withProj
  let withModel :=
    match e.modelOverride with | some m => withFolder.push ("model_override", .str m) | none => withFolder
  let withEffort :=
    match e.modelEffort with | some ef => withModel.push ("model_effort", .str ef) | none => withModel
  let withTier :=
    match e.serviceTier with | some st => withEffort.push ("service_tier", .str st) | none => withEffort
  let withCyber :=
    match e.cyberAccess with | some cy => withTier.push ("cyber_access", .str cy) | none => withTier
  let withConflict := match e.lastConflictCode with
    | some code =>
      (withCyber.push ("conflict_code", .str code)).push ("conflict_retryable", .bool e.retryableConflict)
    | none => withCyber
  .obj withConflict

def LocalOriginEntry.fromMissionJson? (jv : JVal) : Option LocalOriginEntry := do
  let id ← jv.fieldStr? "id"
  let runId := (jv.fieldStr? "run_id").getD ""
  let ep := (jv.fieldStr? "endpoint").getD ""
  let title := (jv.fieldStr? "title").getD "Local Mission"
  let status := (jv.fieldStr? "status").getD "active"
  let rawStatusMsg := (jv.fieldStr? "status_message").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let rawSyncErr := (jv.fieldStr? "local_sync_error").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let migratedTurnErr :=
    match rawStatusMsg, rawSyncErr with
    | none, some se => if status == "failed" && !(se.startsWith "Core synchronization ") then some se else none
    | _, _ => none
  let statusMessage := rawStatusMsg.orElse (fun _ => migratedTurnErr)
  let syncError := if migratedTurnErr.isSome then none else rawSyncErr
  let syncLocalOnly := (jv.fieldBool? "local_sync_local_only").getD false
  let backend := (jv.fieldStr? "backend").getD "opencode"
  let cwd := (jv.fieldStr? "working_directory").getD "."
  let prompt := (jv.fieldStr? "delivered_prompt").getD ""
  let rawPrompt := (jv.fieldStr? "raw_prompt").getD prompt
  let syncPend := (jv.fieldBool? "local_sync_pending").getD false
  let runAct := (jv.fieldBool? "local_run_active").getD false
  let syncSeq := (jv.fieldUInt64? "sync_seq").getD 1
  let ackedSeq := (jv.fieldUInt64? "acked_seq").getD (if syncPend then 0 else syncSeq)
  let syncText := (jv.fieldStr? "sync_text").getD ""
  let obsAt := (jv.fieldUInt64? "observed_at").getD 0
  let confCode := jv.fieldStr? "conflict_code"
  let confRetry := (jv.fieldBool? "conflict_retryable").getD false
  let proj := (jv.fieldStr? "project").getD ""
  let folder := jv.fieldStr? "folder"
  let tags : Array String := match jv.fieldArr? "tags" with
    | some xs => xs.filterMap (·.asStr?)
    | none => #["placement:client"]
  let modelOv := jv.fieldStr? "model_override"
  let modelEf := jv.fieldStr? "model_effort"
  let svcTier := jv.fieldStr? "service_tier"
  let cyberAcc := jv.fieldStr? "cyber_access"
  let createdAt := (jv.fieldStr? "created_at").getD ""
  let updatedAt := (jv.fieldStr? "updated_at").getD ""
  let hist := (jv.fieldArr? "history").getD #[]
  return {
    id, runId, endpoint := ep, title, status, statusMessage, backend, workingDirectory := cwd,
    rawPrompt, deliveredPrompt := prompt, localSyncPending := syncPend, localRunActive := runAct,
    syncSeq, ackedSeq, syncText, syncError, syncLocalOnly,
    observedAt := obsAt, lastConflictCode := confCode, retryableConflict := confRetry,
    project := proj, folder, tags, modelOverride := modelOv, modelEffort := modelEf,
    serviceTier := svcTier, cyberAccess := cyberAcc, createdAt, updatedAt, history := hist
  }

structure LocaldState where
  launchToken          : String
  rpcPort              : UInt16 := 19479
  bridge               : TransportBridgeState := {}
  nextSubToken         : Nat := 1
  subscriptions        : Array SubscriptionEntry := #[]
  queuedChannelEvents  : Array (Nat × Nat × JVal) := #[]
  nextSseSubId         : Nat := 1
  sseSeq               : Nat := 0
  sseSubscribers       : Array (Nat × Array JVal) := #[]
  bindingsLoaded       : Bool := false
  bindingsRevision     : Nat := 0
  bindingsEntries      : Array (String × JVal) := #[]
  originsLoaded        : Bool := false
  toolHub              : InteractiveToolHubState := {}
  clientLink           : ClientLinkState := {}
  localOrigins         : Array LocalOriginEntry := #[]
  softwareJobs         : Array JVal := #[]
  approvalGraceSecs    : Nat := 300
  approvalGraceUntil   : UInt64 := 0
  approvalKeyPath      : String := ""
  orbStateDir          : String := ""
  homeDir              : String := ""
  machineId            : String := ""
  grantedFolders       : Array String := #[]
  grantedUploadFiles   : Array String := #[]
  offeredUploadBatches : Array (String × Array String × Array (String × String)) := #[]
  grantedUploadBatches : Array (String × Array String) := #[]
  grantedBrowseRoots   : Array String := #[]
  cachedMemTotal       : Nat := 0
  cachedLogicalCpu     : Nat := 0
  prevCpuTotal         : Nat := 0
  prevCpuIdle          : Nat := 0
  lastMetricsMonoMs    : Nat := 0
  lastMetricsDetails   : Bool := false
  lastMetricsSnap      : JVal := .null
  metricsHistory       : Array (Nat × JVal) := #[]
  connectionJson       : JVal := .null
  connectionGeneration : Nat := 0
  hostOs               : String := "linux"
  signerBin?           : Option String := none
  originHealth         : Array OriginHealthEntry := #[]
  h2Pool?              : Option OrbNetLeaf.H2Pool.H2ClientPool := none
  warmMgr?             : Option OrbBin.ClaudeControl.WarmHarnessManager := none
  runGenerations       : Array (String × UInt64) := #[]
  syncingOriginIds     : Array String := #[]
  unsupportedOriginSyncEndpoints : Array String := #[]
  nativeChrome         : OrbLocald.NativeChrome.NativeChromeHub := {}
  deriving Inhabited

structure SignerServerProc where
  signerBin : String
  keyPath   : String
  graceSecs : Nat
  stdinH    : IO.FS.Handle
  child     : IO.Process.Child { stdin := .null, stdout := .piped, stderr := .null }

structure VoiceWorkerProc where
  pythonBin : String
  scriptPath : String
  nextReqId : Nat := 1
  stdinH    : IO.FS.Handle
  child     : IO.Process.Child { stdin := .null, stdout := .piped, stderr := .null }

structure VoiceRecorderProc where
  recorder      : String
  startedAtMs   : Nat
  maxBytes      : Nat
  child?        : Option (IO.Process.Child { stdin := .null, stdout := .piped, stderr := .null })
  readerTask?   : Option (Task (Except IO.Error Unit))
  pcmRef        : IO.Ref ByteArray
  levelMilliRef : IO.Ref Nat
  runningRef    : IO.Ref Bool
  maxReachedRef : IO.Ref Bool

structure AgentVersionCacheEntry where
  canonPath : String
  byteSize  : UInt64
  mtimeSec  : Int
  mtimeNsec : UInt32
  cachedMs  : Nat
  version?  : Option String

end OrbLocald.Rpc
