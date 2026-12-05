/-
  OrbCore.TelemetryAndVoice: Multi-User Opt-In Usage Telemetry (`/api/usage-telemetry/*`) &
  Authenticated Speaker-Attributed Voice Transcription Relay (`/api/voice/transcribe`)
  (`0 import Lean`, `0 sorryAx`).

  Security & Isolation Invariants:
  1. Strict Allowlist Sanitization: Client events (`orb.approval.v1`, `orb.page.v1`, `orb.action.v1`)
     are reduced strictly to the schema fields in `shared/orb-spec/fixtures/usage-telemetry.json`.
  2. Authoritative Server-Side Actor Stamping: Any client-supplied `user_id` or `username` is stripped;
     Core stamps `user_id` and `username` exclusively from the authenticated session (`CallerPrincipal`)
     so one user (`benjamin`) can never spoof another (`thomas`).
  3. Admin-Only Configuration & Prompt Isolation: `PUT /api/usage-telemetry/config` requires `admin`;
     token is stored AES-256-GCM encrypted in a private `0600` file (`telemetry_config.json`), never
     logged and never returned by `GET /api/usage-telemetry`. Scrubbed `orb.prompt.v1` blobs are emitted
     only for `admin` turns when `prompts_enabled` is true, never for `member` accounts.
  4. Authenticated Voice Relay (`/api/voice/transcribe`): Validates mono 16 kHz 16-bit PCM WAV (`<= 4 MiB`,
     `0.1s..121s`), enforces a 2-slot concurrency cap, and stamps `X-Spark-Audio-Source: orb-voice`,
     `X-Spark-Speaker-Id: <username>`, `X-Orb-Username: <username>`, and `X-Orb-User-Id: <user_id>`
     so downstream `spark-memory` cleanly separates multi-user speakers (`thomas` vs `benjamin`).
-/
import Std.Sync.Mutex
import LeanSys
import OrbBin.Json
import OrbBin.Redact
import OrbBin.PosixExt
import OrbBin.HttpClient
import OrbNetLeaf.Crypto
import OrbCore.Store

namespace OrbCore.TelemetryAndVoice

open LeanSys.Auth
open OrbBin.Json
open OrbBin.PosixExt
open OrbBin.HttpClient
open OrbNetLeaf.Crypto
open OrbNetLeaf.TlsHttp
open OrbCore.Store

/-! ### 1. Shared Allowlist & Identifier Validation (`usage-telemetry.json`) -/

def defaultHubUrl : String := "https://telemetry.thomas.md"
def defaultVoiceTranscriptionUrl : String := "http://10.88.0.2:8000/v1/audio/transcriptions"
def telemetryBatchSize : Nat := 200
def telemetryQueueCap : Nat := 5000
def quickCloseMs : UInt64 := 2000
def maxVoiceAudioBytes : Nat := 4 * 1024 * 1024
def maxConcurrentVoiceSlots : Nat := 2

def isTelemetryIdentChar (c : Char) : Bool :=
  ('A' ≤ c && c ≤ 'Z') || ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') ||
  c == '_' || c == '.' || c == ':' || c == '/' || c == '+' || c == '@' || c == '-'

/-- Matches `^[A-Za-z0-9_.:/+@-]{1,120}$` from `shared/orb-spec/fixtures/usage-telemetry.json`. -/
def isTelemetryIdent (s : String) : Bool :=
  let n := s.length
  1 ≤ n && n ≤ 120 && s.all isTelemetryIdentChar

/-- Matches `^[a-z0-9_-]{1,40}$` and rejects `"community"`. -/
def validTelemetryNamespace (ns : String) : Bool :=
  let n := ns.length
  ns != "community" && 1 ≤ n && n ≤ 40 &&
  ns.all (fun c => ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') || c == '_' || c == '-')

/-- Hub URL must be `https://...` (or `http://` strictly on loopback `127.0.0.1` / `localhost` / `[::1]`)
    without embedded URL credentials (`user:pass@`). -/
def hubUrlAllowed (rawUrl : String) : Bool :=
  let u := rawUrl.trimAscii.toString
  if (u.splitOn "@").length > 1 then false
  else
    match OrbBin.HttpClient.parseUrl u with
    | .error _ => false
    | .ok p =>
      if p.isHttps then !p.host.isEmpty
      else p.host == "127.0.0.1" || p.host == "localhost" || p.host == "::1"

inductive FieldSpec where
  | uint
  | bool
  | ident
  | client
  | schema
  | enumOf (allowed : Array String)
  deriving Repr, BEq

def allowedClients : Array String := #["desktop", "ios", "android", "core"]
def allowedClientSchemas : Array String := #["orb.approval.v1", "orb.page.v1", "orb.action.v1"]

def commonFieldSpecs : Array (String × FieldSpec) := #[
  ("schema", .schema),
  ("event_id", .ident),
  ("ts", .ident),
  ("client", .client),
  ("app_version", .ident),
  ("user_id", .ident),
  ("username", .ident)
]

def schemaFieldSpecs? (schema : String) : Option (Array (String × FieldSpec)) :=
  if schema == "orb.approval.v1" then
    some #[
      ("kind", .enumOf #["tool", "command_class", "grant", "payment"]),
      ("decision", .enumOf #["approved", "denied", "expired", "dismissed"]),
      ("method", .enumOf #["face_id", "touch_id", "passcode", "desktop_click", "none"]),
      ("wait_ms", .uint),
      ("tool_name", .ident),
      ("command_class", .ident)
    ]
  else if schema == "orb.page.v1" then
    some #[
      ("screen", .ident),
      ("surface", .enumOf #["screen", "sheet", "pane"]),
      ("dwell_ms", .uint),
      ("entry_point", .ident)
    ]
  else if schema == "orb.action.v1" then
    some #[
      ("action", .enumOf #[
        "sidebar_move", "btw", "fork", "queue", "file_viewer_open",
        "inbox_open", "inbox_archive", "inbox_snooze", "inbox_done",
        "message_edit", "message_resend"
      ]),
      ("count", .uint),
      ("surface", .ident)
    ]
  else if schema == "orb.turn.v1" then
    some #[
      ("model", .ident),
      ("harness", .ident),
      ("session_id", .ident),
      ("input_tokens", .uint),
      ("output_tokens", .uint),
      ("cache_read_tokens", .uint),
      ("cost_cents", .uint),
      ("latency_ms", .uint),
      ("interrupted", .bool),
      ("resent", .bool)
    ]
  else if schema == "orb.prompt.v1" then
    some #[
      ("session_id", .ident),
      ("prompt_digest", .ident),
      ("chars", .uint)
    ]
  else
    none

private def keepFieldValue (spec : FieldSpec) (v : JVal) : Option JVal :=
  match spec with
  | .uint =>
    match v.asUInt64? with
    | some n => some (.uint64 n)
    | none => none
  | .bool =>
    match v.asBool? with
    | some b => some (.bool b)
    | none => none
  | .ident =>
    match v.asStr? with
    | some s => if isTelemetryIdent s then some (.str s) else none
    | none => none
  | .client =>
    match v.asStr? with
    | some s => if allowedClients.contains s then some (.str s) else none
    | none => none
  | .schema =>
    match v.asStr? with
    | some s => some (.str s)
    | none => none
  | .enumOf allowed =>
    match v.asStr? with
    | some s => if allowed.contains s then some (.str s) else none
    | none => none

/-- Sanitize an event against `shared/orb-spec/fixtures/usage-telemetry.json`, strip any client-supplied
    `user_id`/`username` when `fromClient == true`, and stamp authoritative `actorUserId?`/`actorUsername?`
    when valid identifiers. -/
def sanitizeTelemetryEvent
    (ev : JVal)
    (fromClient : Bool)
    (actorUserId? : Option String := none)
    (actorUsername? : Option String := none) : Except String JVal := do
  let some schema := ev.fieldStr? "schema"
    | throw "missing schema"
  let some sFields := schemaFieldSpecs? schema
    | throw "unknown schema"
  if fromClient && !allowedClientSchemas.contains schema then
    throw "core-only schema"
  let some clientStr := ev.fieldStr? "client"
    | throw "unknown client"
  if !allowedClients.contains clientStr then
    throw "unknown client"
  let mut out : Array (String × JVal) := #[]
  for (k, spec) in commonFieldSpecs ++ sFields do
    if fromClient && (k == "user_id" || k == "username") then
      pure ()
    else if let some rawV := ev.field? k then
      if let some cleanV := keepFieldValue spec rawV then
        out := out.push (k, cleanV)
  if schema == "orb.page.v1" then
    if let some dwell := (JVal.obj out).fieldUInt64? "dwell_ms" then
      out := out.push ("quick_close", .bool (dwell < quickCloseMs))
  let mut res := JVal.obj out
  if let some uid := actorUserId? then
    let t := uid.trimAscii.toString
    if isTelemetryIdent t then
      res := res.setField "user_id" (.str t)
  if let some uname := actorUsername? then
    let t := uname.trimAscii.toString
    if isTelemetryIdent t then
      res := res.setField "username" (.str t)
  return res

/-! ### 2. Secret scrubber: one implementation in `OrbBin.Redact` (`scrub_secrets` fixture parity),
also used for harness stderr kept in a failed turn's error. -/

def scrubSecrets (raw : String) : String := OrbBin.Redact.scrubSecrets raw

/-! ### 3. Encrypted Telemetry Config & Bounded Queue (`TelemetrySink`) -/

structure PersistedTelemetrySettings where
  enabled        : Bool   := false
  promptsEnabled : Bool   := false
  hubUrl         : String := defaultHubUrl
  ns             : Option String := none
  encryptedToken : Option String := none
  deriving Repr, BEq

structure HubTarget where
  url       : String
  ns        : String
  token     : String
  prompts   : Bool
  deriving BEq

structure TurnTelemetryState where
  missionId          : String
  startedMs?         : Option UInt64 := none
  lastPromptDigest   : Option String := none
  lastScrubbedDigest : Option String := none
  resent             : Bool := false
  actorUserId?       : Option String := none
  actorUsername?     : Option String := none
  deriving Repr, BEq

structure TurnUsageTelemetry where
  harness          : String
  model?           : Option String := none
  inputTokens?     : Option UInt64 := none
  outputTokens?    : Option UInt64 := none
  cacheReadTokens? : Option UInt64 := none
  costCents        : UInt64 := 0
  interrupted      : Bool := false
  latencyMs?       : Option UInt64 := none
  deriving Repr, BEq

structure TelemetryQueueState where
  target?    : Option HubTarget := none
  events     : Array JVal := #[]
  blobs      : Array (String × String) := #[]
  turns      : Array TurnTelemetryState := #[]
  failures   : UInt32 := 0
  retryAtSec : UInt64 := 0
  lastError? : Option String := none
  flushing   : Bool := false

structure TelemetrySink where
  mu : Std.Mutex TelemetryQueueState

def newTelemetrySink : IO TelemetrySink := do
  let m ← Std.Mutex.new {}
  return { mu := m }

private def deriveTelemetryAeadKey (jwtSecret rootDir : String) : ByteArray :=
  let material := if jwtSecret.isEmpty then s!"orb-dev-telemetry:{rootDir}" else jwtSecret
  hmacSha256Bytes material.toUTF8 "orb-usage-telemetry-token-v1".toUTF8

def encryptTelemetryToken (jwtSecret rootDir plainToken : String) : IO (Except String String) := do
  let key32 := deriveTelemetryAeadKey jwtSecret rootDir
  let .ok nonce12 ← randBytes 12
    | return .error "csprng_failed"
  let .ok ctTag ← aeadSeal .aes256Gcm key32 nonce12 "orb-telemetry-v1".toUTF8 plainToken.toUTF8
    | return .error "aead_seal_failed"
  return .ok ("v1:" ++ base64Encode (nonce12 ++ ctTag) true false)

def decryptTelemetryToken? (jwtSecret rootDir encToken : String) : IO (Option String) := do
  let t := encToken.trimAscii.toString
  if !t.startsWith "v1:" then return none
  let some raw := base64Decode? (t.drop 3).toString
    | return none
  if raw.size < 28 then return none
  let nonce12 := raw.extract 0 12
  let ctTag := raw.extract 12 raw.size
  let key32 := deriveTelemetryAeadKey jwtSecret rootDir
  match ← aeadOpen .aes256Gcm key32 nonce12 "orb-telemetry-v1".toUTF8 ctTag with
  | .error _ => return none
  | .ok pt => return (String.fromUTF8? pt).map (·.trimAscii.toString) |>.filter (!·.isEmpty)

private def telemetryConfigPath (rootDir : String) : System.FilePath :=
  System.FilePath.mk rootDir / "telemetry_config.json"

def loadTelemetrySettings (rootDir : String) : IO PersistedTelemetrySettings := do
  let p := telemetryConfigPath rootDir
  if !(← p.pathExists) then return {}
  let raw ← try IO.FS.readFile p catch _ => pure ""
  match OrbBin.Json.parse raw with
  | .error _ => return {}
  | .ok jv =>
    let en := (jv.fieldBool? "enabled").getD false
    let pr := en && ((jv.fieldBool? "prompts_enabled").getD false)
    let url := ((jv.fieldStr? "hub_url").map (·.trimAscii.toString)).filter (!·.isEmpty) |>.getD defaultHubUrl
    let ns? := ((jv.fieldStr? "namespace").map (·.trimAscii.toString)).filter (!·.isEmpty)
    let tok? := ((jv.fieldStr? "encrypted_token").map (·.trimAscii.toString)).filter (!·.isEmpty)
    return { enabled := en, promptsEnabled := pr, hubUrl := url, ns := ns?, encryptedToken := tok? }

def saveTelemetrySettings (rootDir : String) (s : PersistedTelemetrySettings) : IO (Except String Unit) := do
  let obj := JVal.obj #[
    ("enabled", .bool s.enabled),
    ("prompts_enabled", .bool (s.enabled && s.promptsEnabled)),
    ("hub_url", .str s.hubUrl),
    ("namespace", match s.ns with | some n => .str n | none => .null),
    ("encrypted_token", match s.encryptedToken with | some t => .str t | none => .null)
  ]
  writeAtomicPrivate0600 (telemetryConfigPath rootDir) (OrbBin.Json.renderPretty obj).toUTF8

def resolveHubTarget (jwtSecret rootDir : String) (s : PersistedTelemetrySettings) : IO (Option HubTarget) := do
  if !s.enabled then return none
  let some ns := s.ns.filter validTelemetryNamespace
    | return none
  if !hubUrlAllowed s.hubUrl then return none
  let some enc := s.encryptedToken
    | return none
  let some tok ← decryptTelemetryToken? jwtSecret rootDir enc
    | return none
  return some { url := stripTrailingSlash s.hubUrl, ns := ns, token := tok, prompts := s.promptsEnabled }

def syncSinkTarget (sink : TelemetrySink) (target? : Option HubTarget) : IO Unit :=
  sink.mu.atomically do
    if target?.isNone then
      set ({} : TelemetryQueueState)
    else
      modify fun q => { q with target? := target? }

/-- Generic settings responses must not project the legacy `orb_telemetry` object:
    the private `telemetry_config.json` is the only owner and its token must never
    be exposed as stored ciphertext. -/
def redactLegacyTelemetry (settings : JVal) : JVal :=
  settings.removeField "orb_telemetry"

def renderTelemetryStatusJson (s : PersistedTelemetrySettings) (sink : TelemetrySink) : IO String := do
  let (active, queued, lastErr?) ← sink.mu.atomically do
    let q ← get
    return (q.target?.isSome, q.events.size, q.lastError?)
  let nsJson := match s.ns with | some n => .str n | none => .null
  let errJson := match lastErr? with | some e => .str e | none => .null
  let out := JVal.obj #[
    ("enabled", .bool s.enabled),
    ("prompts_enabled", .bool s.promptsEnabled),
    ("active", .bool active),
    ("hub_url", .str s.hubUrl),
    ("namespace", nsJson),
    ("token_configured", .bool s.encryptedToken.isSome),
    ("queued", .nat queued),
    ("last_error", errJson)
  ]
  return OrbBin.Json.renderCompact out

private def formatIsoSimple (epochSec : UInt64) : String :=
  s!"epoch-{epochSec}"

private def enqueueSanitizedEvent
    (sink : TelemetrySink)
    (ev : JVal)
    (blob? : Option (String × String))
    (nowEpochSec : UInt64) : IO Bool := do
  let newId ← newUuidV4
  sink.mu.atomically do
    let q ← get
    if q.target?.isNone then
      return false
    let mut finalEv := ev
    if (finalEv.fieldStr? "event_id").isNone then
      finalEv := finalEv.setField "event_id" (.str newId)
    if (finalEv.fieldStr? "ts").isNone then
      finalEv := finalEv.setField "ts" (.str (formatIsoSimple nowEpochSec))
    let pushed := q.events.push finalEv
    let bounded :=
      if pushed.size > telemetryQueueCap then
        pushed.extract (pushed.size - telemetryQueueCap) pushed.size
      else
        pushed
    let nextBlobs :=
      match blob? with
      | none => q.blobs
      | some (dg, txt) =>
        let filtered := q.blobs.filter (fun (k, _) => k != dg)
        let b2 := filtered.push (dg, txt)
        if b2.size > telemetryQueueCap then b2.extract (b2.size - telemetryQueueCap) b2.size else b2
    set { q with events := bounded, blobs := nextBlobs }
    return true

/-- Accept a batch of client events (`POST /api/usage-telemetry/events`), stamping `actorUserId?`
    and `actorUsername?` from the authenticated Core session. Returns `(enabled, acceptedCount)`. -/
def acceptClientTelemetryBatch
    (sink : TelemetrySink)
    (rawEvents : Array JVal)
    (actorUserId? actorUsername? : Option String)
    (nowEpochSec : UInt64) : IO (Bool × Nat) := do
  let isEnabled ← sink.mu.atomically do return (← get).target?.isSome
  if !isEnabled then
    return (false, 0)
  let capped := if rawEvents.size > telemetryBatchSize then rawEvents.extract 0 telemetryBatchSize else rawEvents
  let mut accepted : Nat := 0
  for item in capped do
    match sanitizeTelemetryEvent item true actorUserId? actorUsername? with
    | .error _ => pure ()
    | .ok cleanEv =>
      if (← enqueueSanitizedEvent sink cleanEv none nowEpochSec) then
        accepted := accepted + 1
  return (true, accepted)

/-- Record a user turn start in `sink.turns` (tracking `startedMs?` and `resent` on identical
    consecutive prompt digests) and, when `isCallerAdmin && target.prompts`, emit a scrubbed
    `orb.prompt.v1` event + blob. Strictly skips `orb.prompt.v1` for non-admin (`member`) callers
    so another user's prompt text is never exported into the instance owner's telemetry blobs. -/
def observeControlUserPrompt
    (sink : TelemetrySink)
    (isCallerAdmin : Bool)
    (actorUserId? actorUsername? : Option String)
    (missionId content : String)
    (nowEpochSec : UInt64) : IO Unit := do
  if missionId.trimAscii.toString.isEmpty || content.trimAscii.toString.isEmpty then
    return
  let nowMs := (← IO.monoNanosNow).toUInt64 / 1000000
  let rawDigest := bytesToHexLower (sha256Bytes content.toUTF8)
  let (enabled, promptsOn) ← sink.mu.atomically do
    let q ← get
    match q.target? with
    | none => return (false, false)
    | some t =>
      let prev? := q.turns.find? (fun ts => ts.missionId == missionId)
      let isResent := prev?.bind (·.lastPromptDigest) == some rawDigest
      let nextTurn : TurnTelemetryState := {
        missionId := missionId
        startedMs? := some nowMs
        lastPromptDigest := some rawDigest
        lastScrubbedDigest := prev?.bind (·.lastScrubbedDigest)
        resent := isResent
        actorUserId? := actorUserId?.orElse (fun _ => prev?.bind (·.actorUserId?))
        actorUsername? := actorUsername?.orElse (fun _ => prev?.bind (·.actorUsername?))
      }
      let filtered := q.turns.filter (fun ts => ts.missionId != missionId)
      let nextTurns :=
        let pushed := filtered.push nextTurn
        if pushed.size > telemetryQueueCap then
          pushed.extract (pushed.size - telemetryQueueCap) pushed.size
        else
          pushed
      set { q with turns := nextTurns }
      return (true, t.prompts)
  if !enabled || !isCallerAdmin || !promptsOn then
    return
  let scrubbed := scrubSecrets content
  let digest := bytesToHexLower (sha256Bytes scrubbed.toUTF8)
  let rawEv := JVal.obj #[
    ("schema", .str "orb.prompt.v1"),
    ("client", .str "core"),
    ("session_id", .str missionId),
    ("prompt_digest", .str digest),
    ("chars", .nat scrubbed.length)
  ]
  if let .ok cleanEv := sanitizeTelemetryEvent rawEv false actorUserId? actorUsername? then
    discard <| enqueueSanitizedEvent sink cleanEv (some (digest, scrubbed)) nowEpochSec

/-- Record a turn start for `missionId` when one has not already been recorded by `observeControlUserPrompt`
    (or refresh `startedMs?` if the previous turn already finished). -/
def ensureTurnTelemetryStarted
    (sink : TelemetrySink)
    (missionId : String)
    (prompt : String := "")
    (actorUserId? : Option String := none)
    (actorUsername? : Option String := none) : IO Unit := do
  if missionId.trimAscii.toString.isEmpty then
    return
  let nowMs := (← IO.monoNanosNow).toUInt64 / 1000000
  let rawDigest? :=
    if prompt.trimAscii.toString.isEmpty then none
    else some (bytesToHexLower (sha256Bytes prompt.toUTF8))
  sink.mu.atomically do
    let q ← get
    if q.target?.isNone then
      return
    let prev? := q.turns.find? (fun ts => ts.missionId == missionId)
    if let some prev := prev? then
      if prev.startedMs?.isSome then
        return
    let isResent :=
      match prev?.bind (·.lastPromptDigest), rawDigest? with
      | some p, some r => p == r
      | _, _ => false
    let nextTurn : TurnTelemetryState := {
      missionId := missionId
      startedMs? := some nowMs
      lastPromptDigest := rawDigest?.orElse (fun _ => prev?.bind (·.lastPromptDigest))
      lastScrubbedDigest := prev?.bind (·.lastScrubbedDigest)
      resent := isResent
      actorUserId? := actorUserId?.orElse (fun _ => prev?.bind (·.actorUserId?))
      actorUsername? := actorUsername?.orElse (fun _ => prev?.bind (·.actorUsername?))
    }
    let filtered := q.turns.filter (fun ts => ts.missionId != missionId)
    set { q with turns := filtered.push nextTurn }

/-- Emit an `orb.turn.v1` event on turn completion, computing `latency_ms` and `resent` from the
    tracked `TurnTelemetryState` for `missionId` and preserving `lastPromptDigest` so a subsequent
    resend of the same prompt is still detected. -/
def observeControlTurnFinished
    (sink : TelemetrySink)
    (missionId : String)
    (usage : TurnUsageTelemetry)
    (actorUserId? : Option String := none)
    (actorUsername? : Option String := none)
    (nowEpochSec : UInt64 := 0) : IO Unit := do
  if missionId.trimAscii.toString.isEmpty then
    return
  let nowMs := (← IO.monoNanosNow).toUInt64 / 1000000
  let turn? ← sink.mu.atomically do
    let q ← get
    if q.target?.isNone then
      return none
    let found? := q.turns.find? (fun ts => ts.missionId == missionId)
    let nextTurns := q.turns.map fun ts =>
      if ts.missionId == missionId then
        { ts with startedMs? := none, resent := false }
      else
        ts
    set { q with turns := nextTurns }
    return some found?
  let some prevTurn? := turn?
    | return
  let resent := (prevTurn?.map (·.resent)).getD false
  let computedLatency? :=
    usage.latencyMs?.orElse fun _ =>
      (prevTurn?.bind (·.startedMs?)).map fun stMs =>
        if nowMs ≥ stMs then nowMs - stMs else 0
  let effUid? := actorUserId?.orElse (fun _ => prevTurn?.bind (·.actorUserId?))
  let effUname? := actorUsername?.orElse (fun _ => prevTurn?.bind (·.actorUsername?))
  let mut fields : Array (String × JVal) := #[
    ("schema", .str "orb.turn.v1"),
    ("client", .str "core"),
    ("session_id", .str missionId),
    ("cost_cents", .uint64 usage.costCents),
    ("interrupted", .bool usage.interrupted),
    ("resent", .bool resent)
  ]
  let hClean := usage.harness.trimAscii.toString
  if !hClean.isEmpty then
    fields := fields.push ("harness", .str hClean)
  if let some m := usage.model?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) then
    fields := fields.push ("model", .str m)
  if let some inTok := usage.inputTokens? then
    fields := fields.push ("input_tokens", .uint64 inTok)
  if let some outTok := usage.outputTokens? then
    fields := fields.push ("output_tokens", .uint64 outTok)
  if let some crTok := usage.cacheReadTokens? then
    fields := fields.push ("cache_read_tokens", .uint64 crTok)
  if let some lat := computedLatency? then
    fields := fields.push ("latency_ms", .uint64 lat)
  let rawEv := JVal.obj fields
  let tsSec ← if nowEpochSec > 0 then pure nowEpochSec else nowEpoch
  if let .ok cleanEv := sanitizeTelemetryEvent rawEv false effUid? effUname? then
    discard <| enqueueSanitizedEvent sink cleanEv none tsSec

/-- Flush up to one batch (`200` events) from `sink` to `<hub_url>/v2/ns/<namespace>/ingest`.
    Coalesces concurrent callers via `flushing : Bool` so two simultaneous ticks can never
    double-send the same batch or double-drop newly enqueued events. -/
def flushTelemetryOnce (sink : TelemetrySink) (nowEpochSec : UInt64) : IO (Except String Nat) := do
  let snap? ← sink.mu.atomically do
    let q ← get
    if q.flushing then return none
    match q.target? with
    | none => return none
    | some tgt =>
      if q.events.isEmpty || nowEpochSec < q.retryAtSec then
        return none
      let batch := if q.events.size > telemetryBatchSize then q.events.extract 0 telemetryBatchSize else q.events
      let mut batchBlobs : Array (String × JVal) := #[]
      for ev in batch do
        if let some dg := ev.fieldStr? "prompt_digest" then
          if let some (_, txt) := q.blobs.find? (fun (k, _) => k == dg) then
            if !batchBlobs.any (fun (k, _) => k == dg) then
              batchBlobs := batchBlobs.push (dg, .str txt)
      set { q with flushing := true }
      return some (tgt, batch, batchBlobs)
  let some (tgt, batch, batchBlobs) := snap?
    | return .ok 0
  let clearFlushing : IO Unit :=
    sink.mu.atomically do
      let q ← get
      set { q with flushing := false }
  try
    let ingestUrl := s!"{stripTrailingSlash tgt.url}/v2/ns/{tgt.ns}/ingest"
    let payload := OrbBin.Json.renderCompact (JVal.obj #[
      ("events", .arr batch),
      ("blobs", .obj batchBlobs)
    ])
    let hdrs := #[
      ("Authorization", s!"Bearer {tgt.token}"),
      ("Content-Type", "application/json")
    ]
    let resp ← OrbBin.HttpClient.sendRequest "POST" ingestUrl hdrs payload.toUTF8 15000 1048576
    sink.mu.atomically do
      let q ← get
      let dropBatch (st : TelemetryQueueState) : TelemetryQueueState :=
        let remEvents := st.events.extract (Nat.min batch.size st.events.size) st.events.size
        let sentDigests := batchBlobs.map Prod.fst
        let remBlobs := st.blobs.filter (fun (k, _) => !sentDigests.contains k)
        { st with events := remEvents, blobs := remBlobs }
      match resp with
      | .ok r =>
        if 200 ≤ r.status && r.status < 300 then
          let q' := dropBatch q
          set { q' with failures := 0, retryAtSec := 0, lastError? := none, flushing := false }
          return .ok batch.size
        else
          let retry := r.status ≥ 500 || r.status == 429 || r.status == 408
          let msg := s!"hub returned {r.status}"
          if retry then
            let f := q.failures + 1
            let shift := Nat.min f.toNat 5
            let backoff := Nat.min (30 * (1 <<< shift)) 600
            set { q with failures := f, retryAtSec := nowEpochSec + backoff.toUInt64, lastError? := some msg, flushing := false }
          else
            let q' := dropBatch q
            set { q' with lastError? := some msg, flushing := false }
          return .error msg
      | .error _ =>
        let f := q.failures + 1
        let shift := Nat.min f.toNat 5
        let backoff := Nat.min (30 * (1 <<< shift)) 600
        let msg := "hub unreachable"
        set { q with failures := f, retryAtSec := nowEpochSec + backoff.toUInt64, lastError? := some msg, flushing := false }
        return .error msg
  catch e =>
    clearFlushing
    throw e

/-- Drain up to `maxBatches` pending telemetry batches in one pass, stopping as soon as the
    queue is empty, another flush is already in flight, or backoff is entered (`RUN-12`). -/
def drainTelemetryBatches (sink : TelemetrySink) (nowEpochSec : UInt64) (maxBatches : Nat := 10) : IO Nat := do
  let mut total : Nat := 0
  for _ in [:maxBatches] do
    match ← flushTelemetryOnce sink nowEpochSec with
    | .ok 0 => break
    | .ok n => total := total + n
    | .error _ => break
  return total

/-! ### 4. Authenticated Speaker-Attributed Voice Relay (`POST /api/voice/transcribe`) -/

def supportedVoiceLanguages : Array String := #[
  "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko"
]

private def readWavU16LE (b : ByteArray) (p : Nat) : UInt16 :=
  (b.get! p).toUInt16 ||| ((b.get! (p + 1)).toUInt16 <<< 8)

private def readWavU32LE (b : ByteArray) (p : Nat) : Nat :=
  (b.get! p).toNat |||
  ((b.get! (p + 1)).toNat <<< 8) |||
  ((b.get! (p + 2)).toNat <<< 16) |||
  ((b.get! (p + 3)).toNat <<< 24)

private def ascii4Eq (b : ByteArray) (off : Nat) (s4 : String) : Bool :=
  let p := s4.toUTF8
  off + 4 ≤ b.size && p.size == 4 &&
  b.get! off == p.get! 0 &&
  b.get! (off + 1) == p.get! 1 &&
  b.get! (off + 2) == p.get! 2 &&
  b.get! (off + 3) == p.get! 3

/-- Validate mono 16 kHz, 16-bit PCM WAV (`3200 .. 121 * 32000` sample bytes, `<= 4 MiB`),
    matching `voice.rs` chunk framing byte-for-byte. -/
def validateVoiceWav (wav : ByteArray) : Except String Unit := Id.run do
  let invalid := "Expected a mono 16 kHz, 16-bit PCM WAV (up to 120 seconds)."
  if wav.size < 44 || wav.size > maxVoiceAudioBytes ||
     !ascii4Eq wav 0 "RIFF" || !ascii4Eq wav 8 "WAVE" then
    return .error invalid
  if readWavU32LE wav 4 + 8 != wav.size then
    return .error invalid
  let mut offset : Nat := 12
  let mut sawFmt := false
  let mut sawData := false
  while offset + 8 ≤ wav.size do
    let sz := readWavU32LE wav (offset + 4)
    let start := offset + 8
    let chunkEnd := start + sz
    if chunkEnd > wav.size then
      return .error invalid
    if ascii4Eq wav offset "fmt " then
      if sawFmt || sz < 16 ||
         readWavU16LE wav start != 1 ||
         readWavU16LE wav (start + 2) != 1 ||
         readWavU32LE wav (start + 4) != 16000 ||
         readWavU32LE wav (start + 8) != 32000 ||
         readWavU16LE wav (start + 12) != 2 ||
         readWavU16LE wav (start + 14) != 16 then
        return .error invalid
      sawFmt := true
    else if ascii4Eq wav offset "data" then
      if sawData || sz < 3200 || sz > 121 * 32000 || sz % 2 != 0 then
        return .error invalid
      sawData := true
    offset := chunkEnd + (sz % 2)
  if !sawFmt || !sawData || offset != wav.size then
    return .error invalid
  return .ok ()

/-- Normalize an authenticated Orb username/userId into a safe header/form speaker identifier,
    failing closed to `"unknown"` when absent or malformed so non-Thomas speakers never collide with `"thomas"`. -/
def canonicalOrbSpeakerId (username userId : String) (isLegacyUnscoped : Bool) : String :=
  if isLegacyUnscoped then "unknown"
  else
    let clean (s : String) : String :=
      let t := s.trimAscii.toString.toLower
      if t.isEmpty || t.length > 64 then ""
      else if t.all (fun c => ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') || c == '_' || c == '-' || c == '.') then t
      else ""
    let u := clean username
    if !u.isEmpty && u != "default" then u
    else
      let uid := clean userId
      if !uid.isEmpty && uid != "default" then uid else "unknown"

private def buildVoiceMultipartBody
    (boundary language speakerId userId : String)
    (wav : ByteArray) : ByteArray := Id.run do
  let addTextField (acc : ByteArray) (name val : String) : ByteArray :=
    acc ++
    s!"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{val}\r\n".toUTF8
  let mut out := ByteArray.emptyWithCapacity (wav.size + 512)
  out := addTextField out "model" "cohere-transcribe"
  out := addTextField out "language" language
  out := addTextField out "response_format" "json"
  out := addTextField out "speaker_id" speakerId
  if !userId.isEmpty then
    out := addTextField out "user_id" userId
  out := out ++
    s!"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".toUTF8 ++
    wav ++
    s!"\r\n--{boundary}--\r\n".toUTF8
  return out

private def defaultElevenLabsSttUrl : String :=
  "https://api.elevenlabs.io/v1/speech-to-text"

private def defaultElevenLabsRealtimeTokenUrl : String :=
  "https://api.elevenlabs.io/v1/single-use-token/realtime_scribe"

private def defaultSparkVoiceIngestUrl : String :=
  "http://10.88.50.30:8890/api/voice/ingest"

private def buildElevenLabsMultipartBody
    (boundary language : String)
    (wav : ByteArray) : ByteArray := Id.run do
  let addTextField (acc : ByteArray) (name val : String) : ByteArray :=
    acc ++
    s!"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{val}\r\n".toUTF8
  let mut out := ByteArray.emptyWithCapacity (wav.size + 512)
  out := addTextField out "model_id" "scribe_v2"
  if !language.isEmpty then
    out := addTextField out "language_code" language
  out := out ++
    s!"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".toUTF8 ++
    wav ++
    s!"\r\n--{boundary}--\r\n".toUTF8
  return out

private def buildSparkArchiveMultipartBody
    (boundary metadataJson : String)
    (wav : ByteArray) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity (wav.size + metadataJson.utf8ByteSize + 512)
  out := out ++
    s!"--{boundary}\r\nContent-Disposition: form-data; name=\"metadata_json\"\r\n\r\n{metadataJson}\r\n".toUTF8 ++
    s!"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".toUTF8 ++
    wav ++
    s!"\r\n--{boundary}--\r\n".toUTF8
  return out

private def resolveSparkVoiceIngestUrl : IO String := do
  if let some u ← getEnvNonEmpty "SPARK_MEMORY_VOICE_INGEST_URL" then
    return u
  if let some mcp ← getEnvNonEmpty "SPARK_MEMORY_MCP_BASE_URL" then
    let trimmed := (mcp.splitOn "/mcp").head?.getD mcp
    let base := if trimmed.endsWith "/" then (trimmed.dropEnd 1).toString else trimmed
    if !base.isEmpty then
      return s!"{base}/api/voice/ingest"
  return defaultSparkVoiceIngestUrl

private def archiveVoiceToSparkAsync
    (wav : ByteArray)
    (language detectedLang transcript speakerId userId : String)
    (latencyMs : Nat) : IO Unit := do
  let token? ← do
    match ← getEnvNonEmpty "SPARK_MEMORY_API_TOKEN" with
    | some t => pure (some t)
    | none => getEnvNonEmpty "HINDSIGHT_API_KEY"
  let some tok := token? | return ()
  let ingestUrl ← resolveSparkVoiceIngestUrl
  let dataBytes : Nat := if wav.size > 44 then wav.size - 44 else 0
  let durTenths : Nat := (dataBytes * 10) / 32000
  let durWhole : Nat := durTenths / 10
  let durFrac : Nat := durTenths % 10
  let durStr := s!"{durWhole}.{durFrac}"
  let metaJson :=
    s!"\{\"original_filename\":\"dictation.wav\",\"mime_type\":\"audio/wav\"," ++
    s!"\"duration_seconds\":{durStr}," ++
    s!"\"requested_language\":{escapeJsonString language}," ++
    s!"\"detected_language\":{escapeJsonString detectedLang}," ++
    s!"\"language_source\":\"elevenlabs\"," ++
    s!"\"model\":\"elevenlabs-scribe-v2\"," ++
    s!"\"initial_transcript\":{escapeJsonString transcript}," ++
    s!"\"client_source\":\"orb-voice\"," ++
    s!"\"speaker_id\":{escapeJsonString speakerId}," ++
    s!"\"user_id\":{escapeJsonString userId}," ++
    s!"\"latency_ms\":{latencyMs}," ++
    s!"\"status_code\":200," ++
    s!"\"metadata\":\{\"provider\":\"elevenlabs\",\"model_id\":\"scribe_v2\",\"archived_for_finetune\":true}}"
  discard <| IO.asTask (prio := .dedicated) do
    let boundaryHex ← match ← randBytes 12 with
      | .ok b => pure (bytesToHexLower b)
      | .error _ => pure "0123456789abcdef01234567"
    let boundary := s!"----OrbVoiceArchive{boundaryHex}"
    let body := buildSparkArchiveMultipartBody boundary metaJson wav
    let hdrs : Array (String × String) := #[
      ("Content-Type", s!"multipart/form-data; boundary={boundary}"),
      ("Authorization", s!"Bearer {tok.trimAscii.toString}"),
      ("X-Spark-Audio-Source", "orb-voice"),
      ("X-Spark-Speaker-Id", speakerId)
    ]
    discard <| OrbBin.HttpClient.sendRequest "POST" ingestUrl hdrs body 30000 16384

structure VoiceRelaySlots where
  active : Std.Mutex Nat

def newVoiceRelaySlots : IO VoiceRelaySlots := do
  let m ← Std.Mutex.new 0
  return { active := m }

/-- Validate and transcribe a mobile/desktop dictation WAV.
    By default (`provider = "auto"`), prefers ElevenLabs Scribe v2 when `ELEVENLABS_API_KEY` is
    configured and asynchronously archives the raw 16 kHz WAV + transcript to Spark (`spark-memory`
    `/api/voice/ingest`) for voice fine-tuning when `archiveToSpark = true`, with seamless fallback
    to Spark (`SANDBOXED_VOICE_TRANSCRIPTION_URL`). -/
def transcribeVoiceRelay
    (slots : VoiceRelaySlots)
    (language : String)
    (wav : ByteArray)
    (callerUserId callerUsername : String)
    (isLegacyUnscoped : Bool)
    (endpointOverride? : Option String := none)
    (provider : String := "auto")
    (archiveToSpark : Bool := true) : IO (Nat × String) := do
  let lang := language.trimAscii.toString
  if !supportedVoiceLanguages.contains lang then
    return (400, "{\"error\":\"Unsupported dictation language.\"}")
  if let .error msg := validateVoiceWav wav then
    return (400, s!"\{\"error\":{escapeJsonString msg}}")
  let acquired ← slots.active.atomically do
    let cur ← get
    if cur ≥ maxConcurrentVoiceSlots then
      return false
    set (cur + 1)
    return true
  if !acquired then
    return (503, "{\"error\":\"Dictation is busy. Please retry shortly.\"}")
  try
    let speakerId := canonicalOrbSpeakerId callerUsername callerUserId isLegacyUnscoped
    let safeUid := if isTelemetryIdent callerUserId.trimAscii.toString then callerUserId.trimAscii.toString else ""
    let safeUname := if isTelemetryIdent callerUsername.trimAscii.toString then callerUsername.trimAscii.toString else speakerId
    let prov := provider.trimAscii.toString.toLower

    -- Priority 1: ElevenLabs Scribe v2 (when enabled & configured), with async Spark fine-tuning archive.
    if prov != "spark" && endpointOverride?.isNone then
      if let some elKey ← getEnvNonEmpty "ELEVENLABS_API_KEY" then
        let elUrl ← match ← getEnvNonEmpty "ELEVENLABS_STT_URL" with
          | some u => pure u
          | none => pure defaultElevenLabsSttUrl
        let boundaryHex ← match ← randBytes 12 with
          | .ok b => pure (bytesToHexLower b)
          | .error _ => pure "0123456789abcdef01234567"
        let boundary := s!"----OrbVoiceEL{boundaryHex}"
        let elBody := buildElevenLabsMultipartBody boundary lang wav
        let elHdrs : Array (String × String) := #[
          ("Content-Type", s!"multipart/form-data; boundary={boundary}"),
          ("xi-api-key", elKey.trimAscii.toString),
          ("Accept", "application/json")
        ]
        let t0 ← IO.monoMsNow
        match ← OrbBin.HttpClient.sendRequest "POST" elUrl elHdrs elBody 45000 131072 with
        | .ok resp =>
          let elapsedMs := (← IO.monoMsNow) - t0
          if resp.status ≥ 200 && resp.status < 300 then
            if let .ok jv := OrbBin.Json.parseBytes resp.body then
              if let some txt := jv.fieldStr? "text" then
                let cleanTxt := txt.trimAscii.toString
                let detectedLang := (jv.fieldStr? "language_code").getD lang
                if archiveToSpark && !cleanTxt.isEmpty then
                  archiveVoiceToSparkAsync wav lang detectedLang cleanTxt speakerId safeUid elapsedMs
                return (200, OrbBin.Json.renderCompact (JVal.obj #[
                  ("text", .str cleanTxt),
                  ("provider", .str "elevenlabs"),
                  ("model", .str "scribe_v2"),
                  ("archived", .bool archiveToSpark)
                ]))
        | .error _ => pure ()

    -- Fallback / explicit Spark path: forward to DGX Spark (`SANDBOXED_VOICE_TRANSCRIPTION_URL`).
    let endpoint ← match endpointOverride? with
      | some ov => pure ov
      | none =>
        match ← getEnvNonEmpty "SANDBOXED_VOICE_TRANSCRIPTION_URL" with
        | some u => pure u
        | none => pure defaultVoiceTranscriptionUrl
    let token? ← getEnvNonEmpty "SANDBOXED_VOICE_TRANSCRIPTION_TOKEN"
    let boundaryHex ← match ← randBytes 12 with
      | .ok b => pure (bytesToHexLower b)
      | .error _ => pure "0123456789abcdef01234567"
    let boundary := s!"----OrbVoiceBoundary{boundaryHex}"
    let body := buildVoiceMultipartBody boundary lang speakerId safeUid wav
    let mut hdrs : Array (String × String) := #[
      ("Content-Type", s!"multipart/form-data; boundary={boundary}"),
      ("X-Spark-Audio-Source", "orb-voice"),
      ("X-Spark-Speaker-Id", speakerId),
      ("X-Orb-Username", safeUname)
    ]
    if !safeUid.isEmpty then
      hdrs := hdrs.push ("X-Orb-User-Id", safeUid)
    if let some tok := token? then
      hdrs := hdrs.push ("Authorization", s!"Bearer {tok.trimAscii.toString}")
    let unavail := (503, "{\"error\":\"Transcription is unavailable. Your recording can be retried.\"}")
    match ← OrbBin.HttpClient.sendRequest "POST" endpoint hdrs body 90000 65536 with
    | .error _ => return unavail
    | .ok resp =>
      if resp.status < 200 || resp.status ≥ 300 || resp.body.size > 64 * 1024 then
        return unavail
      match OrbBin.Json.parseBytes resp.body with
      | .error _ => return unavail
      | .ok jv =>
        let some txt := jv.fieldStr? "text"
          | return unavail
        return (200, OrbBin.Json.renderCompact (JVal.obj #[
          ("text", .str txt.trimAscii.toString),
          ("provider", .str "spark"),
          ("model", .str "cohere-transcribe"),
          ("archived", .bool true)
        ]))
  finally
    slots.active.atomically do
      modify fun n => if n > 0 then n - 1 else 0

/-- Mint a short-lived single-use ElevenLabs Scribe v2 Realtime WebSocket token
    (`POST /api/voice/realtime-token`) so clients can stream live dictation without holding
    `ELEVENLABS_API_KEY`. -/
def mintElevenLabsRealtimeToken : IO (Nat × String) := do
  let some elKey ← getEnvNonEmpty "ELEVENLABS_API_KEY"
    | return (503, "{\"error\":\"ElevenLabs realtime dictation is not configured.\"}")
  let url ← match ← getEnvNonEmpty "ELEVENLABS_REALTIME_TOKEN_URL" with
    | some u => pure u
    | none => pure defaultElevenLabsRealtimeTokenUrl
  let hdrs : Array (String × String) := #[
    ("xi-api-key", elKey.trimAscii.toString),
    ("Accept", "application/json")
  ]
  match ← OrbBin.HttpClient.sendRequest "POST" url hdrs ByteArray.empty 15000 16384 with
  | .error _ => return (503, "{\"error\":\"Could not reach ElevenLabs realtime token service.\"}")
  | .ok resp =>
    if resp.status < 200 || resp.status ≥ 300 then
      return (503, "{\"error\":\"ElevenLabs realtime token request failed.\"}")
    match OrbBin.Json.parseBytes resp.body with
    | .error _ => return (503, "{\"error\":\"Invalid ElevenLabs realtime token response.\"}")
    | .ok jv =>
      let some tok := jv.fieldStr? "token"
        | return (503, "{\"error\":\"Missing token in ElevenLabs realtime response.\"}")
      let clean := tok.trimAscii.toString
      if clean.isEmpty then
        return (503, "{\"error\":\"Empty token in ElevenLabs realtime response.\"}")
      return (200, OrbBin.Json.renderCompact (JVal.obj #[
        ("token", .str clean),
        ("model", .str "scribe_v2_realtime")
      ]))

/-- Archive a client-streamed realtime dictation WAV + transcript asynchronously to Spark
    (`spark-memory` `/api/voice/ingest`) for personal voice fine-tuning (`POST /api/voice/archive`). -/
def archiveVoiceRelay
    (language transcript : String)
    (wav : ByteArray)
    (callerUserId callerUsername : String)
    (isLegacyUnscoped : Bool) : IO (Nat × String) := do
  let lang := language.trimAscii.toString
  if !lang.isEmpty && !supportedVoiceLanguages.contains lang then
    return (400, "{\"error\":\"Unsupported dictation language.\"}")
  if let .error msg := validateVoiceWav wav then
    return (400, s!"\{\"error\":{escapeJsonString msg}}")
  let speakerId := canonicalOrbSpeakerId callerUsername callerUserId isLegacyUnscoped
  let safeUid := if isTelemetryIdent callerUserId.trimAscii.toString then callerUserId.trimAscii.toString else ""
  let effLang := if lang.isEmpty then "en" else lang
  archiveVoiceToSparkAsync wav effLang effLang transcript.trimAscii.toString speakerId safeUid 0
  return (202, "{\"archived\":true}")

end OrbCore.TelemetryAndVoice
