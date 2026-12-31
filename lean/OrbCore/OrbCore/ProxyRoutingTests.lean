/-
  Rust proxy model admission regressions. No vendor calls: all transport is mocked.
  Saved aliases are test-only configurations, not guessed production definitions.
-/
import OrbCore.Control

namespace OrbCore.ProxyRoutingTests
open LeanSys.Http LeanSys.Posix OrbBin.Json OrbBin.PosixExt OrbBin.Sqlite
open OrbCore.Control OrbCore.Store OrbCore.Proxy OrbCore.Managed OrbNetLeaf.TlsHttp

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"proxy routing contract: {label}")

set_option maxRecDepth 8000

private def verifyInfistarPresetAndMigration : IO Unit := do
  let infTarget : ProviderTarget := {
    accountId := "a", provider := "infistar",
    baseUrl := defaultProviderBaseUrl "infistar", apiKey := "k", modelId := "gemini-4-neon"
  }
  let (_, infHost1, _, infPath1, _, _) := upstreamRequest infTarget "/v1/responses" #[] "{}".toUTF8
  let (_, infHost2, _, infPath2, _, _) := upstreamRequest infTarget "/v1/messages" #[] "{}".toUTF8
  let (_, infHost3, _, infPath3, _, _) := upstreamRequest infTarget "/v1beta/models/gemini-4-neon:generateContent" #[] "{}".toUTF8
  check (infHost1 == "infistar.ai" && infPath1 == "/v1/responses" &&
      infHost2 == "infistar.ai" && infPath2 == "/v1/messages" &&
      infHost3 == "infistar.ai" && infPath3 == "/v1beta/models/gemini-4-neon:generateContent")
    s!"infistar preset supports OpenAI responses, Anthropic messages, and Gemini /v1beta endpoints: {infPath1} {infPath2} {infPath3}"
  let migDir := s!"/tmp/orb-infistar-mig-{← newUuidV4}"
  try
    let .ok migSt1 ← openCoreStore migDir | throw (IO.userError "infistar mig open 1 failed")
    discard <| upsertAIProvider migSt1 {
      id := "prov-legacy-inf", providerType := "custom", name := "Infistar",
      enabled := true, baseUrl := "https://infistar.ai/v1/", apiKey := "sk-inf-mig",
      rpmLimit? := some 240, maxConcurrency? := some 12
    }
    let untouchedSeeds : Array (String × String × String) := #[
      ("prov-lookalike-1", "Infistar", "https://infistar.ai.evil.example/v1"),
      ("prov-lookalike-2", "Infistar", "https://infistar.airouter.io/v1"),
      ("prov-lookalike-3", "Infistar", "https://infistar.ai@collector.example/v1"),
      ("prov-lookalike-4", "Infistar", "https://infistar.cc.example.net/v1"),
      ("prov-distinct-slug", "Infistar CN", "https://infistar.ai/v1")
    ]
    for (sid, sname, surl) in untouchedSeeds do
      discard <| upsertAIProvider migSt1 {
        id := sid, providerType := "custom", name := sname,
        enabled := true, baseUrl := surl, apiKey := "sk-keep-custom"
      }
      let (normT, normU) := normalizeLegacyInfistarProvider "custom" sname surl
      check (normT == "custom" && normU == surl)
        s!"normalizeLegacyInfistarProvider must keep {sid} ({sname} / {surl}) as custom, got {normT} / {normU}"
    check (normalizeLegacyInfistarProvider "custom" "Infistar" "https://infistar.ai/v1/" == ("infistar", "") &&
        normalizeLegacyInfistarProvider "custom" "Infistar" "https://infistar.cc/v1" == ("infistar", "https://infistar.cc/v1"))
      "normalizeLegacyInfistarProvider upgrades official Infistar .ai/.cc rows"
    closeCoreStore migSt1
    let .ok migSt2 ← openCoreStore migDir | throw (IO.userError "infistar mig open 2 failed")
    let migrated? ← getAIProvider? migSt2 "prov-legacy-inf"
    let mut keptCustomOk := true
    for (sid, _, surl) in untouchedSeeds do
      match ← getAIProvider? migSt2 sid with
      | some row =>
        if row.providerType != "custom" || row.baseUrl != surl then keptCustomOk := false
      | none => keptCustomOk := false
    closeCoreStore migSt2
    let some migrated := migrated?
      | throw (IO.userError "migrated infistar row missing")
    check (migrated.providerType == "infistar" && migrated.baseUrl == "" &&
        migrated.apiKey == "sk-inf-mig" && migrated.rpmLimit? == some 240 &&
        migrated.maxConcurrency? == some 12 && keptCustomOk)
      s!"custom Infistar row migrated in place and lookalike/distinct-slug custom rows stayed custom: type={migrated.providerType} url={migrated.baseUrl} keptCustomOk={keptCustomOk}"
  finally
    discard <| (IO.FS.removeDirAll migDir).toBaseIO

private def chain (id name model : String) : RoutingChain := {
  id := id
  name := name
  targets := #[{ accountId := id, provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "fixture-only", modelId := model }]
}

private def verifyMiniMaxCompaction (initial retry stripped explicitEff : ByteArray) : IO Unit := do
  let messages := "/v1/messages"
  let platform := chain "minimax/MiniMax-M4-AS" "Platform" "MiniMax-M4-AS"
  let exact := chain "minimax-m4-as" "Explicit" "fixture"
  let lookup := OrbCore.ProxyModelRouting.storedChain?
  check ((lookup #[platform] "minimax-m4-as").map (·.id) == some platform.id &&
      (lookup #[platform, exact] "minimax-m4-as").map (·.id) == some exact.id &&
      (lookup #[platform] "other/MiniMax-M4-AS").isNone)
    "The canonical platform pin covers M4-AS spellings without stealing explicit aliases"
  for key in #["minimax/MiniMax-M4-AS", "minimax/minimax-m4-as", "minimax-m4-as"] do
    check (OrbCore.ProxyModelRouting.directEntry? key messages == some ("minimax", "MiniMax-M4-AS"))
      "M4-AS selects the MiniMax account and canonical model"
  let target : ProviderTarget := {
    accountId := "a", provider := "minimax", apiKey := "fixture",
    baseUrl := defaultProviderBaseUrl "minimax", modelId := "MiniMax-M4-AS"
  }
  let body := "{\"model\":\"minimax/MiniMax-M4-AS\",\"stream\":true}".toUTF8
  for (url, expected) in #[(target.baseUrl, "/anthropic/v1/messages"),
      ("https://api.minimax.io/v1", "/anthropic/v1/messages"),
      ("https://api.minimax.io/anthropic", "/anthropic/v1/messages"),
      ("https://gateway.invalid/custom", "/custom/v1/messages")] do
    let (_, _, _, path, headers, bytes) := upstreamRequest { target with baseUrl := url } messages #[] body
    let obj := ((String.fromUTF8? bytes).bind fun s => (OrbBin.Json.parse s).toOption).getD .null
    check (path == expected && headers.contains ("anthropic-version", "2023-06-01") &&
        headers.contains ("Authorization", "Bearer fixture") &&
        obj.fieldStr? "model" == some "MiniMax-M4-AS" && obj.fieldBool? "stream" == some true)
      "MiniMax Messages preserves streaming and gateway prefixes"
  let chat := "/v1/chat/completions"
  let wire := fun (model path : String) (body : ByteArray) =>
    let target := { (chain "fixture" "fixture" model).targets[0]! with provider := "minimax" }
    let (_, _, _, _, _, bytes) := upstreamRequest target path #[] body
    ((String.fromUTF8? bytes).bind fun s => (OrbBin.Json.parse s).toOption).getD .null
  for body in #[initial, retry] do
    let m4 := wire "MiniMax-M4" chat body
    check (m4.fieldStr? "model" == some "MiniMax-M4" && (m4.field? "reasoning_effort").isNone &&
      m4.fieldStr? "tool_choice" == some "none" && (m4.fieldArr? "tools").isSome)
      "M4 compaction keeps the tool guard and uses default adaptive thinking"
    check ((wire "MiniMax-M3" chat body).fieldStr? "reasoning_effort" == some "none")
      "a fallback to M3 retains the original compaction guard"
  let direct := "{\"model\":\"MiniMax-M4\",\"reasoning_effort\":\"none\"}".toUTF8
  check ((wire "" chat direct).field? "reasoning_effort").isNone "M4 without a target model override"
  check ((wire "MiniMax-M4" chat stripped).field? "reasoning_effort").isNone "M4 overrides strip_thinking"
  check ((wire "MiniMax-M4" chat explicitEff).fieldStr? "reasoning_effort" == some "high") "M4 keeps explicit effort"
  check ((wire "MiniMax-M4" "/v1/messages" stripped).fieldStr? "reasoning_effort" == some "none") "other protocols unchanged"

private class PumpOutcome (α : Type) where
  unpack : α → ByteArray × Bool
private instance : PumpOutcome ByteArray := ⟨(·, true)⟩
private instance : PumpOutcome (ByteArray × Bool) := ⟨id⟩

/-- A slow or silent provider (Infistar, Nov 2026: 10 s to 5 min before the first byte, then a
    `429`): its own first-byte limit hands the call to the next target, a late `429` is not this
    account's rate limit, and the provider's request id is kept for its support. -/
def slowProviderPolicy : IO Unit := do
  -- A quick 429 is a rate limit; one that took a minute with no retry time or quota wording is not.
  check (!isLateUpstreamRateLimit 429 200 #[] "{\"error\":\"too many requests\"}") "quick 429 stays a rate limit"
  check (isLateUpstreamRateLimit 429 300000 #[] "{\"error\":\"upstream error\"}") "late bare 429 is an upstream timeout"
  check (!isLateUpstreamRateLimit 429 300000 #[("Retry-After", "30")] "{}") "late 429 with Retry-After stays a rate limit"
  check (!isLateUpstreamRateLimit 429 300000 #[] "{\"error\":{\"message\":\"You exceeded your current quota\"}}")
    "late 429 with quota wording stays a quota answer"
  check (!isLateUpstreamRateLimit 502 300000 #[] "") "only 429 is rescored"
  check (cooldownReasonFor 504 "" == some .serverError && cooldownReasonFor 429 "" == some .rateLimit)
    "rescored status is a transient server failure"
  -- Request id: first known header, trimmed to printable ASCII and 128 characters.
  check (upstreamRequestId #[("Content-Type", "x"), ("X-Oneapi-Request-Id", " 2026abc ")] == "2026abc") "oneapi request id"
  check (upstreamRequestId #[("x-request-id", "a b\tc")] == "abc" && upstreamRequestId #[] == "") "request id sanitized"
  check ((upstreamRequestId #[("request-id", String.ofList (List.replicate 300 'x'))]).length == 128) "request id bounded"
  -- The per-model setting survives storage and is bounded.
  let parsed := match OrbBin.Json.parse "[{\"id\":\"m\",\"first_byte_timeout_secs\":90}]" with
    | .ok (.arr a) => parseCustomModelsStrict a
    | _ => .error "fixture"
  match parsed with
  | .ok models =>
    check ((models[0]?.bind (·.firstByteTimeoutSecs?)) == some 90) "first_byte_timeout_secs parsed"
    check (parseCustomModelsStored (renderCustomModelsJson models) == models) "first_byte_timeout_secs round trip"
  | .error e => check false s!"first_byte_timeout_secs parse: {e}"
  let tooShort := match OrbBin.Json.parse "[{\"id\":\"m\",\"first_byte_timeout_secs\":1}]" with
    | .ok (.arr a) => (parseCustomModelsStrict a).isOk
    | _ => true
  check (!tooShort) "first_byte_timeout_secs below 5 s is refused"
  -- A silent first target with a 300 ms limit: the second target answers well before the
  -- shared 20 min pre-head budget.
  let .ok (silentFd, silentPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "slow provider: listen")
  let .ok (okFd, okPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "slow provider: listen")
  let done ← IO.Promise.new
  let silent ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll silentFd 5000 then
      discard <| IO.wait done.result?
      discard <| closeFd cfd
    discard <| closeFd silentFd
  let sse := "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
  let answering ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll okFd 10000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (s!"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nX-Request-Id: req-second\r\nContent-Length: {sse.utf8ByteSize}\r\n\r\n" ++ sse).toUTF8 false
      discard <| closeFd cfd
    discard <| closeFd okFd
  let slowChain : RoutingChain := {
    id := "slow", name := "slow",
    targets := #[
      { accountId := "silent", provider := "custom", baseUrl := s!"http://127.0.0.1:{silentPort}", apiKey := "k",
        modelId := "m", firstByteTimeoutMs? := some 300 },
      { accountId := "answers", provider := "custom", baseUrl := s!"http://127.0.0.1:{okPort}", apiKey := "k", modelId := "m" }] }
  let t0 ← IO.monoMsNow
  let out ← try
      forwardProxyChain slowChain "POST" "/v1/chat/completions" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
    finally done.resolve ()
  let waited := (← IO.monoMsNow) - t0
  let some pump := out.stream? | throw (IO.userError "slow provider: missing fallback stream")
  let (burst, complete) ← pump (fun _ => pure true)
  check (complete && burst == sse.toUTF8) "single-write fallback must preserve the complete burst"
  discard <| IO.wait silent
  discard <| IO.wait answering
  check (out.status == 200 && out.selectedAccount == "answers" && out.attemptsUsed == 2)
    s!"silent target hands over to the next one: status {out.status} account {out.selectedAccount} attempts {out.attemptsUsed}"
  check (waited ≥ 300 && waited < 4000) s!"hand-over follows the target's own limit, waited {waited} ms"
  check (out.upstreamRequestId == "req-second") s!"request id of the answering target: {out.upstreamRequestId}"

/-- A streamed reply reaches the client while the upstream is still producing it
    (regression: every `/v1/*` reply used to be buffered until its last byte). -/
def runStreaming : IO Unit := do
  -- Framing and request detection.
  check (requestWantsStream "/v1/chat/completions" "{\"stream\":true}".toUTF8) "stream flag"
  check (!requestWantsStream "/v1/chat/completions" "{\"stream\":false}".toUTF8) "stream false"
  check (requestWantsStream "/v1beta/models/g:streamGenerateContent" ByteArray.empty) "gemini stream path"
  check (encodeHttpChunk "hello".toUTF8 == "5\r\nhello\r\n".toUTF8 &&
    encodeHttpChunk ByteArray.empty == "0\r\n\r\n".toUTF8) "chunk frames"
  match stepBodyFraming (.length 3) "abcdef".toUTF8 with
  | .ok (out, _, fin) => check (out == "abc".toUTF8 && fin) "content-length framing"
  | .error _ => check false "content-length framing"
  for withTool in [false, true] do
    runRelayCut withTool
  runRelayHttpE2E
  runProtocolIncrementalRelay
  runMultiToolCutRecovery
  runPreCommitRecovery
  runAnthropicServerToolTests
  runPreCommitTimeoutClassification
  runPinnedStreamNoFailover
  runLargeIncrementalStreamBeyondCap
  runR30ContextSizeAndReasoningStrip
  slowProviderPolicy
where
 runRelayCut (withTool : Bool) : IO Unit := do
  -- The test client alone releases the upstream. A buffered relay cannot
  -- pass by delivering several events together just before the socket closes.
  let delta := "data: {\"choices\":[{\"delta\":{\"content\":\"visible\"}}]}\n\n"
  let tool := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\"call_once\",\"function\":{\"name\":\"test\",\"arguments\":\"{}\"}}]}}]}\n\n"
  let finish := "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n"
  let sendDelta ← IO.Promise.new
  let release ← IO.Promise.new
  let .ok (lfd, port) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "proxy streaming: listen failed")
  let upstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll lfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 false
      discard <| IO.wait sendDelta.result?
      discard <| writeAll cfd (encodeHttpChunk delta.toUTF8) false
      discard <| IO.wait release.result?
      if withTool then discard <| writeAll cfd (encodeHttpChunk tool.toUTF8) false
      -- Cut before either the model finish or the HTTP zero chunk.
      discard <| closeFd cfd
    -- A real, distinguishable second attempt is available if the relay retries.
    -- The test wakes this accept with an empty connection on the correct path.
    if let .ok retryFd ← tcpAcceptPoll lfd 10000 then
      discard <| pollReadable retryFd 5000
      unless (← readStreamChunk retryFd 65536).isEmpty do
        discard <| writeAll retryFd "HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\nsecond-answer".toUTF8 false
      discard <| closeFd retryFd
    discard <| closeFd lfd
  let streamChain : RoutingChain := {
    id := "s", name := "s",
    targets := #[{ accountId := "s", provider := "openai", baseUrl := s!"http://127.0.0.1:{port}", apiKey := "k", modelId := "m" }] }
  let out ← forwardProxyChain streamChain "POST" "/v1/chat/completions" #[]
    "{\"model\":\"m\",\"stream\":true}".toUTF8
  check (out.status == 200) s!"streamed status {out.status}"
  let some pump := out.stream?
    | throw (IO.userError "proxy streaming: 2xx stream reply was buffered")
  let .ok (clientListener, clientPort) ← tcpListen "127.0.0.1" 0 1
    | throw (IO.userError "stream client listen")
  let .ok client ← tcpConnect "127.0.0.1" clientPort | throw (IO.userError "stream client connect")
  let .ok downstream ← tcpAcceptPoll clientListener 2000 | throw (IO.userError "stream client accept")
  discard <| closeFd clientListener
  let relay ← IO.asTask (prio := .dedicated) do
    try pump fun piece => do return (← writeAll downstream piece false).isOk
    finally discard <| closeFd downstream
  sendDelta.resolve ()
  let receive (size : Nat) : IO ByteArray := do
    let mut bytes := ByteArray.empty
    while bytes.size < size do
      unless (← pollReadable client 5000).isOk do break
      let part ← readStreamChunk client 65536
      if part.isEmpty then break
      bytes := bytes ++ part
    return bytes
  try
    check ((← receive delta.utf8ByteSize) == delta.toUTF8) "client sees choices delta before upstream release"
  finally release.resolve ()
  let suffix ← receive (tool.utf8ByteSize + finish.utf8ByteSize + (streamCutErrorFrame false).utf8ByteSize + 1)
  discard <| closeFd client
  let (copy, complete) ← IO.ofExcept relay.get
  if let .ok wake ← tcpConnect "127.0.0.1" port then discard <| closeFd wake
  IO.ofExcept upstream.get
  -- Without a complete tool call the reply cannot be closed cleanly: the client gets one explicit
  -- cut error after the text it already saw, never a silent end it could take for a finished reply.
  let expected := if withTool then tool ++ finish else streamCutErrorFrame false
  check (complete == withTool && suffix == expected.toUTF8 && copy == (delta ++ expected).toUTF8)
    s!"cut after visible text never mixes attempts and closes only a complete tool call: {withTool}"
  let some attempts := out.streamAttemptsRef? | throw (IO.userError "missing stream attempt count")
  check ((← attempts.get) == 1) "visible text pins the first attempt"

 runRelayHttpE2E : IO Unit := do
  check (classifyProxyStreamOutcome "text/event-stream" true "data: {}\r\nevent: ping\r\n\r\n".toUTF8 true false == "stream_incomplete")
    "a clean close after only a named heartbeat reports missing model output"
  -- Full HTTP chunked server path (`handleClientConn` -> `handleProxyRequest` -> `forwardProxyChain`):
  -- client must receive the first delayed `choices` delta before releasing upstream completion.
  let delta1 := "data: {\"choices\":[{\"delta\":{\"content\":\"e2e-first\"}}]}\n\n"
  let delta2 := "data: {\"choices\":[{\"delta\":{\"content\":\"-second\"}}]}\n\n"
  let tail := "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
  -- First target accepts immediately but only supplies keepalives and an assistant role
  -- until after its first-output deadline. It would otherwise finish successfully.
  let .ok (stalledLfd, stalledPort) ← tcpListen "127.0.0.1" 0 2
    | throw (IO.userError "proxy streaming e2e: stalled listen failed")
  let stalled ← IO.asTask (prio := .dedicated) do
    let accepted ← tcpAcceptPoll stalledLfd 5000
    discard <| closeFd stalledLfd
    if let .ok fd := accepted then
      discard <| pollReadable fd 2000
      discard <| readStreamChunk fd 65536
      let role := "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n"
      let head := "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nX-Request-Id: e2e-stalled\r\n\r\n"
      -- A named SSE ping need not repeat its type in the data. Let it reach the
      -- proxy alone before the role frame so a mistaken pass-through commits the attempt.
      let ping := "event: ping\ndata: {}\n\n"
      discard <| writeAll fd (head.toUTF8 ++ encodeHttpChunk ping.toUTF8) false
      IO.sleep 50
      discard <| writeAll fd (encodeHttpChunk (role ++ ": pulse\n\n").toUTF8) false
      for _ in [:24] do
        IO.sleep 50
        unless (← writeAll fd (encodeHttpChunk ": pulse\n\n".toUTF8) false).isOk do break
      let late := "data: {\"choices\":[{\"delta\":{\"content\":\"too late\"}}]}\n\n" ++ tail
      discard <| writeAll fd (encodeHttpChunk late.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd fd
  let release ← IO.Promise.new
  let .ok (uLfd, uPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "proxy streaming e2e: upstream listen failed")
  let upstream ← IO.asTask (prio := .dedicated) do
    if let .ok ufd ← tcpAcceptPoll uLfd 5000 then
      discard <| pollReadable ufd 2000
      discard <| readStreamChunk ufd 65536
      let head := "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nX-Request-Id: e2e-answer\r\n\r\n"
      discard <| writeAll ufd head.toUTF8 false
      IO.sleep 100
      discard <| writeAll ufd (encodeHttpChunk delta1.toUTF8) false
      discard <| IO.wait release.result?
      discard <| writeAll ufd (encodeHttpChunk delta2.toUTF8 ++ encodeHttpChunk tail.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd ufd
    discard <| closeFd uLfd
  let root := s!"/tmp/orb-stream-e2e-{← newUuidV4}"
  let .ok store ← openCoreStore root | throw (IO.userError "proxy streaming e2e: openCoreStore failed")
  try
    let managed ← IO.mkRef ({} : ManagedFleetState)
    let chains ← IO.mkRef #[({
      id := "e2e-stream", name := "e2e-stream",
      targets := #[
        { accountId := "e2e-stalled", provider := "custom", baseUrl := s!"http://127.0.0.1:{stalledPort}",
          apiKey := "k", modelId := "stalled", firstByteTimeoutMs? := some 300 },
        { accountId := "e2e-acct", provider := "openai", baseUrl := s!"http://127.0.0.1:{uPort}", apiKey := "k", modelId := "m" }]
    } : RoutingChain)]
    let cooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let seq ← IO.mkRef (1 : UInt64)
    let cfg : CoreConfig := {
      workingDir := root
      dashboardPassword := "e2e-stream-pass-1234"
      proxySecret := "e2e-stream-secret-0123456789"
      jwtSecret := "e2e-stream-jwt-secret-0123456789"
    }
    let app : CoreAppState := {
      cfg := cfg, store := store, searchIdx? := none,
      managedRef := managed, chainsRef := chains,
      proxyCooldownsRef := cooldowns, seqRef := seq
    }
    let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming e2e: client listen failed")
    let srv ← IO.asTask (prio := .dedicated) do
      if let .ok sfd ← tcpAcceptPoll cLfd 5000 then
        handleClientConn app sfd false
      discard <| closeFd cLfd
    let reqBody := "{\"model\":\"e2e-stream\",\"stream\":true}"
    let reqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {cfg.proxySecret}\r\nContent-Length: {reqBody.utf8ByteSize}\r\n\r\n{reqBody}"
    let .ok cfd ← tcpConnect "127.0.0.1" cPort | throw (IO.userError "proxy streaming e2e: client connect failed")
    let mut wire := ByteArray.empty
    try
      discard <| writeAll cfd reqWire.toUTF8 false
      let mut sawFirst := false
      while !sawFirst do
        unless (← pollReadable cfd 5000).isOk do break
        let part ← readStreamChunk cfd 65536
        if part.isEmpty then break
        wire := wire ++ part
        if (((String.fromUTF8? wire).getD "").splitOn delta1).length > 1 then
          sawFirst := true
      check sawFirst "HTTP client receives delayed choices delta before upstream release"
    finally
      release.resolve ()
    let mut done := false
    while !done do
      match ← pollReadable cfd 5000 with
      | .ok () =>
        let part ← readStreamChunk cfd 65536
        if part.isEmpty then done := true else wire := wire ++ part
      | .error _ => done := true
    discard <| closeFd cfd
    let _ := srv.get
    IO.ofExcept upstream.get
    IO.ofExcept stalled.get
    let wireText := (String.fromUTF8? wire).getD ""
    check ((wireText.splitOn delta2).length > 1 && (wireText.splitOn "data: [DONE]").length > 1 && wireText.endsWith "0\r\n\r\n")
      s!"HTTP E2E stream completes cleanly after release: {wireText}"
    check (!(wireText.contains "too late") && !(wireText.contains "\"role\":\"assistant\""))
      "stalled target's buffered role and late output never leak into the fallback stream"
    let .ok rows ← execParamQuery store.missionsDb
        "SELECT status, http_status FROM proxy_outcomes ORDER BY id DESC LIMIT 1;" #[]
      | throw (IO.userError "proxy streaming e2e: query proxy_outcomes failed")
    check (rows.size > 1 && rows[1]! == #["ok", "200"])
      s!"HTTP E2E stream records ok/200 in proxy_outcomes: {rows}"
    let .ok timings ← execParamQuery store.missionsDb
        ("SELECT upstream_request_id, http_status, stream, " ++
         "keepalive_frames > 0, head_ms IS NOT NULL AND total_ms >= head_ms, " ++
         "first_output_ms IS NULL, first_output_ms BETWEEN head_ms AND total_ms " ++
         "FROM proxy_attempts WHERE chain_id='e2e-stream' " ++
         "ORDER BY attempt_index;") #[]
      | throw (IO.userError "proxy streaming e2e: query attempt timings failed")
    check (timings.size == 3 && timings[1]!.extract 0 6 == #["e2e-stalled","200","1","1","1","1"] &&
        timings[2]! == #["e2e-answer","200","1","0","1","0","1"])
      s!"stalled response has a head only; fallback has its own ordered head/output/completion: {timings}"
  finally
    closeCoreStore store
    discard <| (IO.FS.removeDirAll root).toBaseIO

 runProtocolIncrementalRelay : IO Unit := do
  -- Non-Chat-Completions protocols (Anthropic Messages, OpenAI Responses, Gemini) must also
  -- relay visible text deltas incrementally before upstream completion and never retry after commit.
  let specs : Array (String × String × String × String × String) := #[
    ("anthropic", "/v1/messages", "{\"model\":\"m\",\"stream\":true}",
      "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_1\"}}\n\n" ++
      "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"hmm\"}}\n\n",
      "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"anth-visible\"}}\n\n"),
    ("responses", "/v1/responses", "{\"model\":\"m\",\"stream\":true}",
      "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp_1\"}}\n\n",
      "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"resp-visible\"}\n\n"),
    ("gemini", "/v1beta/models/g:streamGenerateContent", "{}",
      "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"internal\",\"thought\":true}]}}]}\n\n",
      "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"gem-visible\"}]}}]}\n\n")
  ]
  for (label, path, reqBody, prefixFrames, visibleFrame) in specs do
    let sendVisible ← IO.Promise.new
    let release ← IO.Promise.new
    let .ok (lfd, port) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError s!"protocol streaming {label}: listen failed")
    let upstream ← IO.asTask (prio := .dedicated) do
      if let .ok cfd ← tcpAcceptPoll lfd 5000 then
        discard <| pollReadable cfd 2000
        discard <| readStreamChunk cfd 65536
        discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
          "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk prefixFrames.toUTF8) false
        discard <| IO.wait sendVisible.result?
        discard <| writeAll cfd (encodeHttpChunk visibleFrame.toUTF8) false
        discard <| IO.wait release.result?
        discard <| closeFd cfd
      if let .ok retryFd ← tcpAcceptPoll lfd 10000 then
        discard <| pollReadable retryFd 5000
        unless (← readStreamChunk retryFd 65536).isEmpty do
          discard <| writeAll retryFd "HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\nsecond-answer".toUTF8 false
        discard <| closeFd retryFd
      discard <| closeFd lfd
    let ch : RoutingChain := {
      id := label, name := label,
      targets := #[{ accountId := label, provider := "openai", baseUrl := s!"http://127.0.0.1:{port}", apiKey := "k", modelId := "m" }]
    }
    let out ← forwardProxyChain ch "POST" path #[] reqBody.toUTF8
    check (out.status == 200) s!"protocol streaming {label}: status {out.status}"
    let some pump := out.stream? | throw (IO.userError s!"protocol streaming {label}: missing pump")
    let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 1 | throw (IO.userError s!"protocol streaming {label}: client listen")
    let .ok client ← tcpConnect "127.0.0.1" cPort | throw (IO.userError s!"protocol streaming {label}: client connect")
    let .ok downstream ← tcpAcceptPoll cLfd 2000 | throw (IO.userError s!"protocol streaming {label}: client accept")
    discard <| closeFd cLfd
    let relay ← IO.asTask (prio := .dedicated) do
      try pump fun piece => do return (← writeAll downstream piece false).isOk
      finally discard <| closeFd downstream
    sendVisible.resolve ()
    let expectedHead := (prefixFrames ++ visibleFrame).toUTF8
    let mut gotHead := ByteArray.empty
    try
      while gotHead.size < expectedHead.size do
        unless (← pollReadable client 5000).isOk do break
        let part ← readStreamChunk client 65536
        if part.isEmpty then break
        gotHead := gotHead ++ part
      check (gotHead == expectedHead)
        s!"protocol streaming {label}: client must receive visible delta before upstream release"
    finally
      release.resolve ()
    let mut tail := ByteArray.empty
    while true do
      unless (← pollReadable client 2000).isOk do break
      let part ← readStreamChunk client 65536
      if part.isEmpty then break
      tail := tail ++ part
    discard <| closeFd client
    let (copy, complete) ← IO.ofExcept relay.get
    if let .ok wake ← tcpConnect "127.0.0.1" port then discard <| closeFd wake
    IO.ofExcept upstream.get
    check (!complete && tail.isEmpty && copy == expectedHead)
      s!"protocol streaming {label}: cut after visible text must not retry or mix attempts"
    let some attempts := out.streamAttemptsRef? | throw (IO.userError s!"protocol streaming {label}: missing attempts ref")
    check ((← attempts.get) == 1) s!"protocol streaming {label}: expected 1 attempt, got {← attempts.get}"

 runMultiToolCutRecovery : IO Unit := do
  -- (1) OpenAI Chat Completions: visible text arrives before release, then 2 complete tool calls
  --     followed by an unfinished 3rd tool call before cut -> closes after the LAST complete tool call
  --     (preserving both call_1 and call_2, dropping only unfinished call_3, never retrying or duplicating).
  let delta := "data: {\"choices\":[{\"delta\":{\"content\":\"working\"}}]}\n\n"
  let tool1 := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"read\",\"arguments\":\"{\\\"p\\\":\\\"a\\\"}\"}}]}}]}\n\n"
  let tool2a := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"id\":\"call_2\",\"function\":{\"name\":\"read\",\"arguments\":\"{\\\"p\\\":\"}}]}}]}\n\n"
  let tool2b := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"function\":{\"arguments\":\"\\\"b\\\"}\"}}]}}]}\n\n"
  let tool3Cut := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":2,\"id\":\"call_3\",\"function\":{\"name\":\"read\",\"arguments\":\"{\\\"p\\\":\"}}]}}]}\n\n"
  let finish := "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n"
  let release ← IO.Promise.new
  let .ok (lfd, port) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "multi-tool cut: listen failed")
  let upstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll lfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk delta.toUTF8) false
      discard <| IO.wait release.result?
      discard <| writeAll cfd (encodeHttpChunk (tool1 ++ tool2a ++ tool2b ++ tool3Cut).toUTF8) false
      discard <| closeFd cfd
    if let .ok retryFd ← tcpAcceptPoll lfd 10000 then
      discard <| pollReadable retryFd 5000
      unless (← readStreamChunk retryFd 65536).isEmpty do
        discard <| writeAll retryFd "HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\nsecond-answer".toUTF8 false
      discard <| closeFd retryFd
    discard <| closeFd lfd
  let ch : RoutingChain := {
    id := "mt", name := "mt",
    targets := #[{ accountId := "mt", provider := "openai", baseUrl := s!"http://127.0.0.1:{port}", apiKey := "k", modelId := "m" }]
  }
  let out ← forwardProxyChain ch "POST" "/v1/chat/completions" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some pump := out.stream? | throw (IO.userError "multi-tool cut: missing pump")
  let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 1 | throw (IO.userError "multi-tool cut: client listen")
  let .ok client ← tcpConnect "127.0.0.1" cPort | throw (IO.userError "multi-tool cut: client connect")
  let .ok downstream ← tcpAcceptPoll cLfd 2000 | throw (IO.userError "multi-tool cut: client accept")
  discard <| closeFd cLfd
  let relay ← IO.asTask (prio := .dedicated) do
    try pump fun piece => do return (← writeAll downstream piece false).isOk
    finally discard <| closeFd downstream
  let mut gotDelta := ByteArray.empty
  try
    while gotDelta.size < delta.utf8ByteSize do
      unless (← pollReadable client 5000).isOk do break
      let part ← readStreamChunk client 65536
      if part.isEmpty then break
      gotDelta := gotDelta ++ part
    check (gotDelta == delta.toUTF8) "multi-tool cut: client receives delta before upstream release"
  finally
    release.resolve ()
  let mut suffix := ByteArray.empty
  while true do
    unless (← pollReadable client 5000).isOk do break
    let part ← readStreamChunk client 65536
    if part.isEmpty then break
    suffix := suffix ++ part
  discard <| closeFd client
  let (copy, complete) ← IO.ofExcept relay.get
  if let .ok wake ← tcpConnect "127.0.0.1" port then discard <| closeFd wake
  IO.ofExcept upstream.get
  let expectedSuffix := tool1 ++ tool2a ++ tool2b ++ finish
  let copyText := (String.fromUTF8? copy).getD ""
  check (complete && suffix == expectedSuffix.toUTF8 && copy == (delta ++ expectedSuffix).toUTF8 &&
      (copyText.splitOn "call_1").length == 2 && (copyText.splitOn "call_2").length == 2 &&
      (copyText.splitOn "call_3").length == 1)
    s!"multi-tool cut must preserve both complete calls once and drop only unfinished call_3: complete={complete} body={copyText}"
  let some attempts := out.streamAttemptsRef? | throw (IO.userError "multi-tool cut: missing attempts ref")
  check ((← attempts.get) == 1) s!"multi-tool cut: expected 1 attempt, got {← attempts.get}"

  -- (2) Anthropic Messages tool_use with placeholder `"input":{}` + `input_json_delta` chunks + cut:
  --     complete tool #1 closes cleanly with `message_delta`/`message_stop`; unfinished tool #2 is dropped.
  let anthTool1 :=
    "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"bash\",\"input\":{}}}\n\n" ++
    "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"cmd\\\":\"}}\n\n" ++
    "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"\\\"ls\\\"}\"}}\n\n" ++
    "data: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
  let anthTool2Cut :=
    "data: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_2\",\"name\":\"bash\",\"input\":{}}}\n\n" ++
    "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"cmd\\\":\"}}\n\n"
  let anthFinish :=
    "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\",\"stop_sequence\":null},\"usage\":{\"output_tokens\":0}}\n\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
  let .ok (aLfd, aPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "anth tool cut: listen failed")
  let aUpstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll aLfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk (anthTool1 ++ anthTool2Cut).toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd aLfd
  let aCh : RoutingChain := {
    id := "anth-tool", name := "anth-tool",
    targets := #[{ accountId := "anth-tool", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{aPort}", apiKey := "k", modelId := "m" }]
  }
  let aOut ← forwardProxyChain aCh "POST" "/v1/messages" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some aPump := aOut.stream? | throw (IO.userError "anth tool cut: missing pump")
  let aEmitted ← IO.mkRef ByteArray.empty
  let (aCopy, aComplete) ← aPump fun piece => do
    aEmitted.modify (· ++ piece)
    return true
  IO.ofExcept aUpstream.get
  let aExpected := (anthTool1 ++ anthFinish).toUTF8
  check (aComplete && (← aEmitted.get) == aExpected && aCopy == aExpected)
    s!"anthropic tool_use with input_json_delta must close cleanly after toolu_1 and drop toolu_2: complete={aComplete} body={String.fromUTF8? aCopy}"

  -- (3) OpenAI Responses function_call cut recovery:
  --     - preserves response.id from `response.created` and emits `event: response.completed`
  --     - matches `output_item.added` (empty id) to `output_item.done` (populated id) via `output_index`
  --     - drops unfinished second `function_call` item cleanly
  --     - also verifies a Chat Completions tool named `"functionCall"` does NOT misclassify as Gemini.
  let respCreated := "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp_cut_42\",\"status\":\"in_progress\"}}\n\n"
  let respTool1 :=
    "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"id\":\"\",\"call_id\":\"call_r1\",\"name\":\"bash\",\"arguments\":\"\"}}\n\n" ++
    "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"delta\":\"{\\\"cmd\\\":\\\"ls\\\"}\"}\n\n" ++
    "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"id\":\"fc_1\",\"call_id\":\"call_r1\",\"name\":\"bash\",\"arguments\":\"{\\\"cmd\\\":\\\"ls\\\"}\"}}\n\n"
  let respTool2Cut :=
    "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"type\":\"function_call\",\"id\":\"fc_2\",\"call_id\":\"call_r2\",\"name\":\"bash\",\"arguments\":\"\"}}\n\n" ++
    "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"delta\":\"{\\\"cmd\\\":\"}\n\n"
  let respFinish :=
    "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_cut_42\",\"status\":\"completed\"}}\n\n"
  let .ok (rLfd, rPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "responses tool cut: listen failed")
  let rUpstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll rLfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk (respCreated ++ respTool1 ++ respTool2Cut).toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd rLfd
  let rCh : RoutingChain := {
    id := "resp-tool", name := "resp-tool",
    targets := #[{ accountId := "resp-tool", provider := "openai", baseUrl := s!"http://127.0.0.1:{rPort}", apiKey := "k", modelId := "m" }]
  }
  let rOut ← forwardProxyChain rCh "POST" "/v1/responses" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some rPump := rOut.stream? | throw (IO.userError "responses tool cut: missing pump")
  let rEmitted ← IO.mkRef ByteArray.empty
  let (rCopy, rComplete) ← rPump fun piece => do
    rEmitted.modify (· ++ piece)
    return true
  IO.ofExcept rUpstream.get
  let rExpected := (respCreated ++ respTool1 ++ respFinish).toUTF8
  check (rComplete && (← rEmitted.get) == rExpected && rCopy == rExpected)
    s!"responses tool_call cut must preserve response.id and close after output_index 0: complete={rComplete} body={String.fromUTF8? rCopy}"

  let namedTool := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_fc\",\"function\":{\"name\":\"functionCall\",\"arguments\":\"{\"}}]}}]}\n\n"
  let namedToolEnd := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"}\"}}]}}]}\n\n"
  let .ok (fcLfd, fcPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "named functionCall tool: listen failed")
  let fcUpstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll fcLfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk namedTool.toUTF8) false
      IO.sleep 650
      discard <| writeAll cfd (encodeHttpChunk namedToolEnd.toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd fcLfd
  let fcCh : RoutingChain := {
    id := "fc-tool", name := "fc-tool",
    targets := #[{ accountId := "fc-tool", provider := "openai", baseUrl := s!"http://127.0.0.1:{fcPort}", apiKey := "k", modelId := "m", firstByteTimeoutMs? := some 300 }]
  }
  let fcOut ← forwardProxyChain fcCh "POST" "/v1/chat/completions" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some fcPump := fcOut.stream? | throw (IO.userError "named functionCall tool: missing pump")
  let (fcCopy, fcComplete) ← fcPump (fun _ => pure true)
  IO.ofExcept fcUpstream.get
  check (fcComplete && fcCopy == (namedTool ++ namedToolEnd ++ finish).toUTF8)
    s!"chat tool literally named functionCall must close as chat completions, not Gemini: {String.fromUTF8? fcCopy}"

  -- (4) Anthropic zero-argument `tool_use` sending empty `"partial_json": ""` must keep `"{}"`
  --     intact so both the zero-arg tool and subsequent complete tools close cleanly.
  let anthZero :=
    "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_zero\",\"name\":\"get_time\",\"input\":{}}}\n\n" ++
    "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"\"}}\n\n" ++
    "data: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
  let anthArg :=
    "data: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_arg\",\"name\":\"bash\",\"input\":{}}}\n\n" ++
    "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"cmd\\\":\\\"pwd\\\"}\"}}\n\n" ++
    "data: {\"type\":\"content_block_stop\",\"index\":1}\n\n"
  let anthCut2 :=
    "data: {\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_cut\",\"name\":\"bash\",\"input\":{}}}\n\n" ++
    "data: {\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"cmd\\\":\"}}\n\n"
  let .ok (zLfd, zPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "anth zero-arg: listen failed")
  let zUpstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll zLfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk (anthZero ++ anthArg ++ anthCut2).toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd zLfd
  let zCh : RoutingChain := {
    id := "anth-zero", name := "anth-zero",
    targets := #[{ accountId := "anth-zero", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{zPort}", apiKey := "k", modelId := "m" }]
  }
  let zOut ← forwardProxyChain zCh "POST" "/v1/messages" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some zPump := zOut.stream? | throw (IO.userError "anth zero-arg: missing pump")
  let (zCopy, zComplete) ← zPump (fun _ => pure true)
  IO.ofExcept zUpstream.get
  check (zComplete && zCopy == (anthZero ++ anthArg ++ anthFinish).toUTF8)
    s!"anthropic zero-arg tool_use with empty partial_json must preserve both complete tools and drop toolu_cut: complete={zComplete} body={String.fromUTF8? zCopy}"

 runPreCommitRecovery : IO Unit := do
  -- Cut BEFORE any client-committed output (after leading keepalive comment + role-only + partial tool call):
  -- retry 0 tries same provider (returns 503), then falls back to t2 (cuts pre-commit),
  -- then retry 1 advances to t3 (never repeating t2!) with provider-bound thinking stripped.
  -- Client receives only the leading keepalive + t3's clean stream (zero t1/t2 frames mixed in).
  let .ok (lfd1, port1) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pre-commit recovery: listen1 failed")
  let .ok (lfd2, port2) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pre-commit recovery: listen2 failed")
  let .ok (lfd3, port3) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pre-commit recovery: listen3 failed")
  let hits1 ← IO.mkRef (0 : Nat)
  let hits2 ← IO.mkRef (0 : Nat)
  let hits3 ← IO.mkRef (0 : Nat)
  let t3BodyRef ← IO.mkRef ""
  let up1 ← IO.asTask (prio := .dedicated) do
    -- Initial attempt on t1: sends keepalive + role-only + incomplete tool call, then cuts.
    if let .ok cfd ← tcpAcceptPoll lfd1 5000 then
      hits1.modify (· + 1)
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      let t1Payload :=
        ": keepalive\n\n" ++
        "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n" ++
        "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"t1_aborted\",\"function\":{\"name\":\"bash\",\"arguments\":\"{\\\"cmd\\\":\"}}]}}]}\n\n"
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk t1Payload.toUTF8) false
      discard <| closeFd cfd
    -- Retry 0 same-provider probe on t1: fails with 503 so recovery falls back to t2.
    if let .ok cfd2 ← tcpAcceptPoll lfd1 5000 then
      hits1.modify (· + 1)
      discard <| pollReadable cfd2 2000
      discard <| readStreamChunk cfd2 65536
      discard <| writeAll cfd2 "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 12\r\n\r\n{\"e\":\"busy\"}".toUTF8 false
      discard <| closeFd cfd2
    discard <| closeFd lfd1
  let up2 ← IO.asTask (prio := .dedicated) do
    -- Fallback target t2: sends only reasoning_content and cuts before commitment.
    if let .ok cfd ← tcpAcceptPoll lfd2 5000 then
      hits2.modify (· + 1)
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      let t2Payload := "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"t2-uncommitted\"}}]}\n\n"
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk t2Payload.toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd lfd2
  let t3Ok :=
    "data: {\"choices\":[{\"delta\":{\"content\":\"recovered-from-t3\"}}]}\n\n" ++
    "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
  let up3 ← IO.asTask (prio := .dedicated) do
    -- Fallback target t3: succeeds cleanly.
    if let .ok cfd ← tcpAcceptPoll lfd3 5000 then
      hits3.modify (· + 1)
      discard <| pollReadable cfd 2000
      let rawReq ← readStreamChunk cfd 65536
      t3BodyRef.set ((String.fromUTF8? rawReq).getD "")
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk t3Ok.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd cfd
    discard <| closeFd lfd3
  let recChain : RoutingChain := {
    id := "pre-commit-rec", name := "pre-commit-rec",
    targets := #[
      { accountId := "t1", provider := "openai", baseUrl := s!"http://127.0.0.1:{port1}", apiKey := "k1", modelId := "m1" },
      { accountId := "t2", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{port2}", apiKey := "k2", modelId := "m2" },
      { accountId := "t3", provider := "openai", baseUrl := s!"http://127.0.0.1:{port3}", apiKey := "k3", modelId := "m3" }
    ]
  }
  let reqBody := "{\"model\":\"pre-commit-rec\",\"stream\":true,\"messages\":[{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"secret-sig\"},{\"type\":\"text\",\"text\":\"hi\"}]}]}"
  let out ← forwardProxyChain recChain "POST" "/v1/chat/completions" #[] reqBody.toUTF8
  let some pump := out.stream? | throw (IO.userError "pre-commit recovery: missing pump")
  let emitted ← IO.mkRef ByteArray.empty
  let (copy, complete) ← pump fun piece => do
    emitted.modify (· ++ piece)
    return true
  IO.ofExcept up1.get
  IO.ofExcept up2.get
  IO.ofExcept up3.get
  let expected := (": keepalive\n\n" ++ t3Ok).toUTF8
  let copyText := (String.fromUTF8? copy).getD ""
  check (complete && (← emitted.get) == expected && copy == expected)
    s!"pre-commit recovery must never mix uncommitted t1/t2 frames into t3 output: complete={complete} body={copyText}"
  check ((copyText.splitOn "t1_aborted").length == 1 && (copyText.splitOn "t2-uncommitted").length == 1)
    s!"pre-commit recovery leaked uncommitted prefix: {copyText}"
  check ((← hits1.get) == 2 && (← hits2.get) == 1 && (← hits3.get) == 1)
    s!"pre-commit recovery must try t1 (x2), t2 (x1), then advance to t3 (x1) without repeating t2: hits=({← hits1.get},{← hits2.get},{← hits3.get})"
  let t3Req ← t3BodyRef.get
  check ((t3Req.splitOn "secret-sig").length == 1 && (t3Req.splitOn "\"model\":\"m3\"").length > 1)
    s!"cross-target recovery must strip provider-bound thinking and rewrite model for t3: {t3Req}"
  let some selRef := out.streamSourceRef? | throw (IO.userError "pre-commit recovery: missing selected account ref")
  let some attRef := out.streamAttemptsRef? | throw (IO.userError "pre-commit recovery: missing attempts ref")
  check ((← selRef.get).target.accountId == "t3" && (← attRef.get) == 3)
    s!"pre-commit recovery metadata expected account=t3 attempts=3, got account={(← selRef.get).target.accountId} attempts={← attRef.get}"

 runAnthropicServerToolTests : IO Unit := do
  -- (a) Anthropic `server_tool_use` `input_json_delta` must NOT block subsequent `text_delta`
  --     from streaming incrementally before upstream release.
  let serverToolPrefix :=
    "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_srv_1\"}}\n\n" ++
    "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"server_tool_use\",\"id\":\"srvtoolu_1\",\"name\":\"web_search\",\"input\":{}}}\n\n" ++
    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"query\\\":\\\"orb\\\"}\"}}\n\n" ++
    "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
  let visibleText :=
    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"server-tool-answer\"}}\n\n"
  let endFrames :=
    "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n" ++
    "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
  let release ← IO.Promise.new
  let .ok (lfd, port) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "anth server_tool_use: listen failed")
  let upstream ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll lfd 5000 then
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++
        encodeHttpChunk serverToolPrefix.toUTF8 ++ encodeHttpChunk visibleText.toUTF8) false
      discard <| IO.wait release.result?
      discard <| writeAll cfd (encodeHttpChunk endFrames.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd cfd
    discard <| closeFd lfd
  let ch : RoutingChain := {
    id := "srv-tool", name := "srv-tool",
    targets := #[{ accountId := "srv-tool", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{port}", apiKey := "k", modelId := "m" }]
  }
  let out ← forwardProxyChain ch "POST" "/v1/messages" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some pump := out.stream? | throw (IO.userError "anth server_tool_use: missing pump")
  let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 1 | throw (IO.userError "anth server_tool_use: client listen")
  let .ok client ← tcpConnect "127.0.0.1" cPort | throw (IO.userError "anth server_tool_use: client connect")
  let .ok downstream ← tcpAcceptPoll cLfd 2000 | throw (IO.userError "anth server_tool_use: client accept")
  discard <| closeFd cLfd
  let relay ← IO.asTask (prio := .dedicated) do
    try pump fun piece => do return (← writeAll downstream piece false).isOk
    finally discard <| closeFd downstream
  let expectedHead := (serverToolPrefix ++ visibleText).toUTF8
  let mut gotHead := ByteArray.empty
  try
    while gotHead.size < expectedHead.size do
      unless (← pollReadable client 5000).isOk do break
      let part ← readStreamChunk client 65536
      if part.isEmpty then break
      gotHead := gotHead ++ part
    check (gotHead == expectedHead) "anthropic server_tool_use must not block delayed text_delta before release"
  finally
    release.resolve ()
  let mut rest := ByteArray.empty
  while true do
    unless (← pollReadable client 5000).isOk do break
    let part ← readStreamChunk client 65536
    if part.isEmpty then break
    rest := rest ++ part
  discard <| closeFd client
  let (_, complete) ← IO.ofExcept relay.get
  IO.ofExcept upstream.get
  check (complete && rest == endFrames.toUTF8) "anthropic server_tool_use completes cleanly after release"

  -- (b) Cut during/after `server_tool_use` before any visible `text_delta` or client `tool_use`
  --     must NOT fabricate `stop_reason: "tool_use"`; it must retry cleanly into attempt 2.
  let retryOk :=
    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"retried-clean\"}}\n\n" ++
    endFrames
  let .ok (c2Lfd, c2Port) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "anth server_tool_use cut: listen failed")
  let c2Hits ← IO.mkRef (0 : Nat)
  let c2Up ← IO.asTask (prio := .dedicated) do
    if let .ok cfd1 ← tcpAcceptPoll c2Lfd 5000 then
      c2Hits.modify (· + 1)
      discard <| pollReadable cfd1 2000
      discard <| readStreamChunk cfd1 65536
      discard <| writeAll cfd1 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk serverToolPrefix.toUTF8) false
      discard <| closeFd cfd1
    if let .ok cfd2 ← tcpAcceptPoll c2Lfd 5000 then
      c2Hits.modify (· + 1)
      discard <| pollReadable cfd2 2000
      discard <| readStreamChunk cfd2 65536
      discard <| writeAll cfd2 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk retryOk.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd cfd2
    discard <| closeFd c2Lfd
  let c2Ch : RoutingChain := {
    id := "srv-tool-cut", name := "srv-tool-cut",
    targets := #[{ accountId := "srv-tool-cut", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{c2Port}", apiKey := "k", modelId := "m" }]
  }
  let c2Out ← forwardProxyChain c2Ch "POST" "/v1/messages" #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
  let some c2Pump := c2Out.stream? | throw (IO.userError "anth server_tool_use cut: missing pump")
  let (c2Copy, c2Complete) ← c2Pump (fun _ => pure true)
  IO.ofExcept c2Up.get
  check (c2Complete && c2Copy == retryOk.toUTF8 && (← c2Hits.get) == 2)
    s!"cut after server_tool_use must retry instead of fabricating stop_reason=tool_use: hits={← c2Hits.get} body={String.fromUTF8? c2Copy}"

 runPreCommitTimeoutClassification : IO Unit := do
  -- Pre-commit idle timeout on attempt 1 followed by failed recovery probe (503) must preserve
  -- `proxy_outcomes.status = "upstream_idle_timeout"` (not overwrite `bodyTimedOutRef` with false).
  let .ok (uLfd, uPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pre-commit timeout: listen failed")
  let upstream ← IO.asTask (prio := .dedicated) do
    if let .ok ufd1 ← tcpAcceptPoll uLfd 5000 then
      discard <| pollReadable ufd1 2000
      discard <| readStreamChunk ufd1 65536
      let roleOnly := "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n"
      discard <| writeAll ufd1 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk roleOnly.toUTF8) false
      -- Stall past idleMs (150ms), then close cleanly on a background task so retry accept proceeds.
      discard <| IO.asTask (prio := .dedicated) do
        IO.sleep 1500
        discard <| closeFd ufd1
    if let .ok ufd2 ← tcpAcceptPoll uLfd 5000 then
      discard <| pollReadable ufd2 2000
      discard <| readStreamChunk ufd2 65536
      discard <| writeAll ufd2 "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 12\r\n\r\n{\"e\":\"busy\"}".toUTF8 false
      discard <| closeFd ufd2
    discard <| closeFd uLfd
  let root := s!"/tmp/orb-precommit-to-{← newUuidV4}"
  let .ok store ← openCoreStore root | throw (IO.userError "pre-commit timeout: openCoreStore failed")
  try
    let managed ← IO.mkRef ({} : ManagedFleetState)
    let chains ← IO.mkRef #[({
      id := "pre-to", name := "pre-to",
      targets := #[{ accountId := "pre-to-acct", provider := "openai", baseUrl := s!"http://127.0.0.1:{uPort}", apiKey := "k", modelId := "m" }]
    } : RoutingChain)]
    let cooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let seq ← IO.mkRef (1 : UInt64)
    let cfg : CoreConfig := {
      workingDir := root
      dashboardPassword := "pre-to-pass-1234"
      proxySecret := "pre-to-secret-0123456789"
      jwtSecret := "pre-to-jwt-secret-0123456789"
    }
    let app : CoreAppState := {
      cfg := cfg, store := store, searchIdx? := none,
      managedRef := managed, chainsRef := chains,
      proxyCooldownsRef := cooldowns, seqRef := seq,
      proxyStreamLimits? := some { idleMs := 150, totalMs := 10000, preHeadBudgetMs := 5000 }
    }
    let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pre-commit timeout: client listen failed")
    let srv ← IO.asTask (prio := .dedicated) do
      if let .ok sfd ← tcpAcceptPoll cLfd 5000 then
        handleClientConn app sfd false
      discard <| closeFd cLfd
    let reqBody := "{\"model\":\"pre-to\",\"stream\":true}"
    let reqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {cfg.proxySecret}\r\nContent-Length: {reqBody.utf8ByteSize}\r\n\r\n{reqBody}"
    if let .ok cfd ← tcpConnect "127.0.0.1" cPort then
      discard <| writeAll cfd reqWire.toUTF8 false
      let mut done := false
      while !done do
        match ← pollReadable cfd 5000 with
        | .ok () =>
          let part ← readStreamChunk cfd 65536
          if part.isEmpty then done := true
        | .error _ => done := true
      discard <| closeFd cfd
    let _ := srv.get
    let _ := upstream.get
    let .ok rows ← execParamQuery store.missionsDb
        "SELECT status, http_status FROM proxy_outcomes ORDER BY id DESC LIMIT 1;" #[]
      | throw (IO.userError "pre-commit timeout: query proxy_outcomes failed")
    check (rows.size > 1 && rows[1]! == #["upstream_idle_timeout", "200"])
      s!"pre-commit idle timeout followed by failed recovery probe must record upstream_idle_timeout: {rows}"
  finally
    closeCoreStore store
    discard <| (IO.FS.removeDirAll root).toBaseIO

 runPinnedStreamNoFailover : IO Unit := do
  -- `headersAlreadyCommitted = true` + pinned account (`SM-21` sticky fence) must never retry
  -- or fail over to an unpinned target when the pinned account cuts before visible text.
  let .ok (lfdA, portA) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pinned stream: listenA failed")
  let .ok (lfdB, portB) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "pinned stream: listenB failed")
  let hitsA ← IO.mkRef (0 : Nat)
  let hitsB ← IO.mkRef (0 : Nat)
  let upA ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll lfdA 5000 then
      hitsA.modify (· + 1)
      discard <| pollReadable cfd 2000
      discard <| readStreamChunk cfd 65536
      let roleOnly := "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n"
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk roleOnly.toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd lfdA
  let upB ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll lfdB 10000 then
      discard <| pollReadable cfd 2000
      unless (← readStreamChunk cfd 65536).isEmpty do
        hitsB.modify (· + 1)
        discard <| writeAll cfd "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nunpinned!".toUTF8 false
      discard <| closeFd cfd
    discard <| closeFd lfdB
  let pinChain : RoutingChain := {
    id := "pin-stream", name := "pin-stream",
    targets := #[
      { accountId := "acct_A", provider := "openai", baseUrl := s!"http://127.0.0.1:{portA}", apiKey := "kA", modelId := "mA" },
      { accountId := "acct_B", provider := "openai", baseUrl := s!"http://127.0.0.1:{portB}", apiKey := "kB", modelId := "mB" }
    ]
  }
  let out ← forwardProxyChain pinChain "POST" "/v1/chat/completions" #[]
    "{\"model\":\"pin-stream\",\"stream\":true}".toUTF8
    (headersAlreadyCommitted := true) (pinnedAccount? := some "acct_A")
  let some pump := out.stream? | throw (IO.userError "pinned stream: missing pump")
  let (_, complete) ← pump (fun _ => pure true)
  if let .ok wake ← tcpConnect "127.0.0.1" portB then discard <| closeFd wake
  IO.ofExcept upA.get
  IO.ofExcept upB.get
  check (!complete && (← hitsA.get) == 1 && (← hitsB.get) == 0)
    s!"pinned committed stream must never fail over to unpinned target: complete={complete} hitsA={← hitsA.get} hitsB={← hitsB.get}"

 runLargeIncrementalStreamBeyondCap : IO Unit := do
  -- (a) Incrementally flushed streams exceeding `maxCopyBytes` must retain complete SSE tail frames
  --     so `recoverBufferedStream`, `classifyProxyStreamOutcome`, and `extractProxyUsage` stay healthy.
  let chunk := "data: {\"choices\":[{\"delta\":{\"content\":\"0123456789abcdef0123456789abcdef\"}}]}\n\n"
  let finalFrame := "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":12,\"completion_tokens\":99}}\n\ndata: [DONE]\n\n"
  let emittedCount ← IO.mkRef (0 : Nat)
  let rawPump : BodyPump := fun emit => do
    for _ in [0:12] do
      if !(← emit chunk.toUTF8) then return (ByteArray.empty, false)
    if !(← emit finalFrame.toUTF8) then return (ByteArray.empty, false)
    return (ByteArray.empty, true)
  let (copy, ok) ← recoverBufferedStream "text/event-stream" rawPump (pure ()) (fun _ => pure none) none
    (fun piece => do
      if !piece.isEmpty then emittedCount.modify (· + piece.size)
      return true)
    (maxCopyBytes := 512)
  let totalSent := chunk.utf8ByteSize * 12 + finalFrame.utf8ByteSize
  let streamClass := classifyProxyStreamOutcome "text/event-stream" true copy ok false
  let usage := extractProxyUsage copy
  check (ok && copy.size ≤ 512 && (← emittedCount.get) == totalSent &&
      streamClass == "ok" && usage.input == 12 && usage.output == 99)
    s!"stream exceeding maxCopyBytes must finish ok with bounded head+tail copy and intact usage: ok={ok} copySize={copy.size} sent={← emittedCount.get}/{totalSent} class={streamClass} usage=({usage.input},{usage.output})"

  -- (b) Oversized terminal frame (`> tailCap`, e.g. OpenAI Responses `response.completed` embedding
  --     a large `output` array and Gemini `candidates` with large `functionCall` + `usageMetadata`)
  --     must condense to a compact summary frame rather than wiping `emittedTailRef` to empty.
  let padStr := String.ofList (List.replicate 400 'x')
  let respDelta := "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"0123456789abcdef0123456789abcdef\"}\n\n"
  let respBigCompleted :=
    s!"event: response.completed\ndata: \{\"type\":\"response.completed\",\"response\":\{\"id\":\"resp_big_1\",\"status\":\"completed\",\"output\":[\{\"text\":\"{padStr}\"}],\"usage\":\{\"input_tokens\":120,\"output_tokens\":340,\"input_tokens_details\":\{\"cached_tokens\":20},\"output_tokens_details\":\{\"reasoning_tokens\":15}}}}\n\n"
  let respBigPump : BodyPump := fun emit => do
    for _ in [0:8] do
      if !(← emit respDelta.toUTF8) then return (ByteArray.empty, false)
    if !(← emit respBigCompleted.toUTF8) then return (ByteArray.empty, false)
    return (ByteArray.empty, true)
  let (rbCopy, rbOk) ← recoverBufferedStream "text/event-stream" respBigPump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 768)
  let rbClass := classifyProxyStreamOutcome "text/event-stream" true rbCopy rbOk false
  let rbUsage := extractProxyUsage rbCopy
  check (rbOk && rbCopy.size ≤ 768 && rbClass == "ok" &&
      rbUsage.input == 100 && rbUsage.output == 340 && rbUsage.cacheRead == 20 && rbUsage.reasoning == 15)
    s!"oversized (> tailCap) response.completed must finish ok with exact usage: ok={rbOk} size={rbCopy.size} class={rbClass} usage={repr rbUsage}"

  -- Gemini `:streamGenerateContent` top-level `usageMetadata` must be extracted in BOTH
  -- verbatim (`≤ tailCap` / non-truncated) and condensed (`> tailCap`) paths.
  let gemDelta := "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"0123456789abcdef0123456789abcdef\"}]}}]}\n\n"
  let gemSmallFinal :=
    "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"done\"}]},\"finishReason\": \"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":40,\"cachedContentTokenCount\":10,\"candidatesTokenCount\":25,\"thoughtsTokenCount\":5}}\n\n"
  let gemBigFinal :=
    s!"data: \{\"candidates\":[\{\"content\":\{\"parts\":[\{\"functionCall\":\{\"name\":\"write\",\"args\":\{\"body\":\"{padStr}\"}}}]},\"finishReason\": \"STOP\"}],\"usageMetadata\":\{\"promptTokenCount\":90,\"cachedContentTokenCount\":20,\"candidatesTokenCount\":35,\"thoughtsTokenCount\":7}}\n\n"
  let gemSmallUsage := extractProxyUsage (gemDelta ++ gemSmallFinal).toUTF8
  check (gemSmallUsage.input == 30 && gemSmallUsage.cacheRead == 10 && gemSmallUsage.output == 30 && gemSmallUsage.reasoning == 5)
    s!"verbatim top-level Gemini usageMetadata must extract exact usage: {repr gemSmallUsage}"
  let gemBigPump : BodyPump := fun emit => do
    for _ in [0:8] do
      if !(← emit gemDelta.toUTF8) then return (ByteArray.empty, false)
    if !(← emit gemBigFinal.toUTF8) then return (ByteArray.empty, false)
    return (ByteArray.empty, true)
  let (gbCopy, gbOk) ← recoverBufferedStream "text/event-stream" gemBigPump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 768)
  let gbClass := classifyProxyStreamOutcome "text/event-stream" true gbCopy gbOk false
  let gbUsage := extractProxyUsage gbCopy
  check (gbOk && gbCopy.size ≤ 768 && gbClass == "ok" &&
      gbUsage.input == 70 && gbUsage.cacheRead == 20 && gbUsage.output == 42 && gbUsage.reasoning == 7)
    s!"oversized (> tailCap) Gemini functionCall + top-level usageMetadata must finish ok with exact usage: ok={gbOk} size={gbCopy.size} class={gbClass} usage={repr gbUsage}"

  -- (c) Single terminal frame exceeding `maxCopyBytes` (split across small chunks, flipping `modeRef`
  --     to `some false`) must:
  --     1. Preserve usage even when `"metadata": {"category": "usage"}` appears AFTER `"usage": {...}`
  --     2. Recognize spaced JSON finish reasons (`"finishReason": "SAFETY"`, `"finish_reason": "content_filter"`)
  --     3. Detect top-level `"error": {"type": "server_error", ...}` as `stream_incomplete`.
  let hugePad := String.ofList (List.replicate 1100 'y')
  let hugeCompleted :=
    s!"event: response.completed\ndata: \{\"type\": \"response.completed\", \"response\": \{\"id\": \"resp_huge\", \"status\": \"completed\", \"output\": [\{\"text\": \"{hugePad}\"}], \"usage\": \{\"input_tokens\": 50, \"output_tokens\": 77}, \"metadata\": \{\"category\": \"usage\"}}}\n\n"
  let hugeBytes := hugeCompleted.toUTF8
  let hugePump : BodyPump := fun emit => do
    for _ in [0:6] do
      if !(← emit respDelta.toUTF8) then return (ByteArray.empty, false)
    let mut off := 0
    while off < hugeBytes.size do
      let next := Nat.min hugeBytes.size (off + 97)
      if !(← emit (hugeBytes.extract off next)) then return (ByteArray.empty, false)
      off := next
    return (ByteArray.empty, true)
  let (hCopy, hOk) ← recoverBufferedStream "text/event-stream" hugePump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 768)
  let hClass := classifyProxyStreamOutcome "text/event-stream" true hCopy hOk false
  let hUsage := extractProxyUsage hCopy
  check (hOk && hCopy.size ≤ 768 && hClass == "ok" && hUsage.input == 50 && hUsage.output == 77)
    s!"single terminal frame > maxCopyBytes with trailing metadata=usage must finish ok with intact usage: ok={hOk} size={hCopy.size} class={hClass} usage={repr hUsage}"

  let hugeSpacedGem :=
    s!"data: \{\"candidates\": [\{\"content\": \{\"parts\": [\{\"text\": \"{hugePad}\"}]}, \"finishReason\": \"SAFETY\"}], \"usageMetadata\": \{\"promptTokenCount\": 30, \"candidatesTokenCount\": 11}}\n\n"
  let hugeSpacedBytes := hugeSpacedGem.toUTF8
  let hugeSpacedPump : BodyPump := fun emit => do
    for _ in [0:6] do
      if !(← emit gemDelta.toUTF8) then return (ByteArray.empty, false)
    let mut off := 0
    while off < hugeSpacedBytes.size do
      let next := Nat.min hugeSpacedBytes.size (off + 89)
      if !(← emit (hugeSpacedBytes.extract off next)) then return (ByteArray.empty, false)
      off := next
    return (ByteArray.empty, true)
  let (hsCopy, hsOk) ← recoverBufferedStream "text/event-stream" hugeSpacedPump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 768)
  let hsClass := classifyProxyStreamOutcome "text/event-stream" true hsCopy hsOk false
  let hsUsage := extractProxyUsage hsCopy
  check (hsOk && hsCopy.size ≤ 768 && hsClass == "ok" && hsUsage.input == 30 && hsUsage.output == 11)
    s!"oversized spaced Gemini finishReason=SAFETY must finish ok with intact usage: ok={hsOk} size={hsCopy.size} class={hsClass} usage={repr hsUsage}"

  let hugeErrBytes := (s!"data: \{\"error\": \{\"message\": \"{hugePad}\", \"type\": \"server_error\"}}\n\n").toUTF8
  let hugeErrPump : BodyPump := fun emit => do
    let mut off := 0
    while off < hugeErrBytes.size do
      let next := Nat.min hugeErrBytes.size (off + 83)
      if !(← emit (hugeErrBytes.extract off next)) then return (ByteArray.empty, false)
      off := next
    return (ByteArray.empty, true)
  let (heCopy, heOk) ← recoverBufferedStream "text/event-stream" hugeErrPump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 768)
  let heClass := classifyProxyStreamOutcome "text/event-stream" true heCopy heOk false
  check (heClass == "stream_incomplete")
    s!"oversized top-level error object frame must classify as stream_incomplete: ok={heOk} class={heClass} copy={String.fromUTF8? heCopy}"

  -- (d) Large uncommitted prefix exceeding `headCap` on the very first flush must still populate
  --     `emittedHeadRef` with the opening `message_start` frame so Anthropic input tokens survive.
  let msgStart := "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_big_init\",\"usage\":{\"input_tokens\":88,\"cache_read_input_tokens\":11}}}\n\n"
  let thinkChunk := "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"0123456789abcdef0123456789abcdef0123456789abcdef\"}}\n\n"
  let txtDelta := "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"hello\"}}\n\n"
  let msgEnd := "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":22}}\n\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
  let initFlushPump : BodyPump := fun emit => do
    if !(← emit msgStart.toUTF8) then return (ByteArray.empty, false)
    for _ in [0:4] do
      if !(← emit thinkChunk.toUTF8) then return (ByteArray.empty, false)
    if !(← emit txtDelta.toUTF8) then return (ByteArray.empty, false)
    if !(← emit msgEnd.toUTF8) then return (ByteArray.empty, false)
    return (ByteArray.empty, true)
  let (ifCopy, ifOk) ← recoverBufferedStream "text/event-stream" initFlushPump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 1024)
  let ifClass := classifyProxyStreamOutcome "text/event-stream" true ifCopy ifOk false
  let ifUsage := extractProxyUsage ifCopy
  check (ifOk && ifCopy.size ≤ 1024 && ifClass == "ok" &&
      ifUsage.input == 88 && ifUsage.cacheRead == 11 && ifUsage.output == 22)
    s!"large first flush crossing headCap must preserve opening message_start usage and terminal finish: ok={ifOk} size={ifCopy.size} class={ifClass} usage={repr ifUsage}"

  -- (e) Raw passthrough (`modeRef = some false` entered via unrecognized leading `event: open\n\n`)
  --     crossing `headCap` mid-line and mid-multibyte UTF-8 (`é`) must keep valid UTF-8 and SSE boundaries.
  let openEvt := "event: open\n\n"
  let utf8Frame := "data: {\"choices\":[{\"delta\":{\"content\":\"café-0123456789abcdef0123456789\"}}]}\n\n"
  let passthroughStream := (openEvt ++ String.join (List.replicate 8 utf8Frame) ++ finalFrame).toUTF8
  let ptPump : BodyPump := fun emit => do
    let mut off := 0
    while off < passthroughStream.size do
      let next := Nat.min passthroughStream.size (off + 23)
      if !(← emit (passthroughStream.extract off next)) then return (ByteArray.empty, false)
      off := next
    return (ByteArray.empty, true)
  let (ptCopy, ptOk) ← recoverBufferedStream "text/event-stream" ptPump (pure ()) (fun _ => pure none) none
    (fun _ => pure true) (maxCopyBytes := 512)
  let ptClass := classifyProxyStreamOutcome "text/event-stream" true ptCopy ptOk false
  let ptUsage := extractProxyUsage ptCopy
  check (ptOk && ptCopy.size ≤ 512 && (String.fromUTF8? ptCopy).isSome &&
      ptClass == "ok" && ptUsage.input == 12 && ptUsage.output == 99)
    s!"raw passthrough crossing headCap mid-UTF8/mid-line must keep valid UTF-8, ok status, and usage: ok={ptOk} size={ptCopy.size} validUtf8={(String.fromUTF8? ptCopy).isSome} class={ptClass} usage={repr ptUsage}"

  -- (f) Multi-hundred-chunk buffered tool-call stream (held after `signals.tool` without advancing
  --     `flushEnd`) must scan incrementally in linear time and emit exact bytes on completion.
  let leadComment := ": keepalive\n\n"
  let leadStart := "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}],\"model\":\"gpt-test\"}\n\n"
  let leadVisible := "data: {\"choices\":[{\"delta\":{\"content\":\"Checking...\"}}]}\n\n"
  let toolStart := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"write\",\"arguments\":\"{\\\"text\\\":\\\"\"}}]}}]}\n\n"
  let toolDelta := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"0123456789abcdef0123456789abcdef\"}}]}}]}\n\n"
  let toolFinish := "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":31,\"completion_tokens\":77}}\n\ndata: [DONE]\n\n"
  let fullToolStream := (leadComment ++ leadStart ++ leadVisible ++ toolStart ++
      String.join (List.replicate 600 toolDelta) ++ toolFinish).toUTF8
  let emittedRef ← IO.mkRef ByteArray.empty
  let toolChunkPump : BodyPump := fun emit => do
    let mut off := 0
    while off < fullToolStream.size do
      let next := Nat.min fullToolStream.size (off + 47)
      if !(← emit (fullToolStream.extract off next)) then return (ByteArray.empty, false)
      off := next
    return (ByteArray.empty, true)
  let t0 ← IO.monoMsNow
  let (tcCopy, tcOk) ← recoverBufferedStream "text/event-stream" toolChunkPump (pure ()) (fun _ => pure none) none
    (fun chunk => do emittedRef.modify (· ++ chunk); pure true) (maxCopyBytes := fullToolStream.size + 4096)
  let dtMs := (← IO.monoMsNow) - t0
  let downstreamBytes ← emittedRef.get
  let tcClass := classifyProxyStreamOutcome "text/event-stream" true tcCopy tcOk false
  let tcUsage := extractProxyUsage tcCopy
  check (tcOk && downstreamBytes == fullToolStream && tcClass == "ok" &&
      tcUsage.input == 31 && tcUsage.output == 77 && dtMs < 2000)
    s!"chunked buffered tool-call SSE stream must emit exact bytes in linear time: ok={tcOk} eq={downstreamBytes == fullToolStream} class={tcClass} usage={repr tcUsage} dtMs={dtMs}"

 runR30ContextSizeAndReasoningStrip : IO Unit := do
  -- Helper: read a full HTTP/1.1 request (headers + exact Content-Length body) over loopback.
  let readFullHttpRequest (fd : Fd) : IO String := do
    let mut raw := ByteArray.empty
    let mut bodyStart? : Option Nat := none
    let mut expectedLen : Nat := 0
    for _ in [0:32] do
      if let some bs := bodyStart? then
        if raw.size ≥ bs + expectedLen then break
      match ← pollReadable fd 2000 with
      | .ok () =>
        let part ← readStreamChunk fd 65536
        if part.isEmpty then break
        raw := raw ++ part
        if bodyStart?.isNone then
          let s := (String.fromUTF8? raw).getD ""
          match s.splitOn "\r\n\r\n" with
          | head :: _ :: _ =>
            let bs := head.utf8ByteSize + 4
            bodyStart? := some bs
            for line in head.splitOn "\r\n" do
              if line.toLower.startsWith "content-length:" then
                expectedLen := ((line.drop 15).toString.trimAscii.toString.toNat?).getD 0
          | _ => pure ()
      | .error _ => break
    return (String.fromUTF8? raw).getD ""

  -- (1) `stripProviderBoundReasoning` strips OpenAI encrypted reasoning, Anthropic signed/redacted
  --     thinking, Chat reasoning fields + `thinking_blocks` + `provider_specific_fields`, and
  --     Gemini thoughts/signatures, drops thinking-only empty messages (`content: []` / `parts: []`),
  --     and preserves tool_use.input and tool_calls arguments verbatim.
  let respBody :=
    "{\"model\":\"gpt-6\",\"include\":[\"reasoning.encrypted_content\",\"other.field\"]," ++
    "\"input\":[{\"type\":\"reasoning\",\"encrypted_content\":\"enc-blob-1\",\"summary\":[{\"text\":\"s\"}]}," ++
    "{\"role\":\"user\",\"content\":\"hello\"}]}"
  let respStripped := (String.fromUTF8? (stripProviderBoundReasoning respBody.toUTF8)).getD ""
  check ((respStripped.splitOn "enc-blob-1").length == 1 &&
         (respStripped.splitOn "reasoning.encrypted_content").length == 1 &&
         (respStripped.splitOn "other.field").length > 1 &&
         (respStripped.splitOn "hello").length > 1)
    s!"R30 responses reasoning strip failed: {respStripped}"

  let anthBody :=
    "{\"model\":\"claude-opus\",\"messages\":[" ++
    "{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"only-think\",\"signature\":\"sig-only\"}]}," ++
    "{\"role\":\"assistant\",\"content\":[" ++
    "{\"type\":\"thinking\",\"thinking\":\"priv-thought\",\"signature\":\"anth-sig-99\"}," ++
    "{\"type\":\"redacted_thinking\",\"data\":\"redacted-blob\"}," ++
    "{\"type\":\"text\",\"text\":\"visible-msg\"}," ++
    "{\"type\":\"tool_use\",\"id\":\"tu_1\",\"name\":\"inspect\",\"input\":{\"type\":\"thinking\",\"keep\":\"tool-arg\"}}]}]}"
  let anthStripped := (String.fromUTF8? (stripProviderBoundReasoning anthBody.toUTF8)).getD ""
  check ((anthStripped.splitOn "priv-thought").length == 1 &&
         (anthStripped.splitOn "only-think").length == 1 &&
         (anthStripped.splitOn "sig-only").length == 1 &&
         (anthStripped.splitOn "\"content\":[]").length == 1 &&
         (anthStripped.splitOn "anth-sig-99").length == 1 &&
         (anthStripped.splitOn "redacted-blob").length == 1 &&
         (anthStripped.splitOn "visible-msg").length > 1 &&
         (anthStripped.splitOn "tool-arg").length > 1)
    s!"R30 anthropic reasoning strip must drop thinking-only messages and preserve tool_use.input: {anthStripped}"

  let chatGemBody :=
    "{\"model\":\"m\",\"messages\":[{\"role\":\"assistant\",\"reasoning_content\":\"rc-1\"," ++
    "\"encrypted_content\":\"ec-1\",\"reasoning_details\":[{\"x\":1}]," ++
    "\"thinking_blocks\":[{\"type\":\"thinking\",\"thinking\":\"tb-secret\",\"signature\":\"tb-sig\"}]," ++
    "\"provider_specific_fields\":{\"thought_signature\":\"psf-sig\"},\"content\":\"hi\"," ++
    "\"tool_calls\":[{\"id\":\"c1\",\"function\":{\"name\":\"bash\",\"arguments\":\"{\\\"cmd\\\":\\\"ls\\\"}\"}," ++
    "\"extra_content\":{\"google\":{\"thought_signature\":\"gsig-1\"}}}]}]," ++
    "\"contents\":[{\"role\":\"model\",\"parts\":[{\"thought\":true,\"text\":\"gem-only-secret\"}]}," ++
    "{\"role\":\"model\",\"parts\":[{\"thought\":true,\"text\":\"gem-secret\"},{\"text\":\"gem-ok\",\"thoughtSignature\":\"gsig-2\"}]}]}"
  let chatGemStripped := (String.fromUTF8? (stripProviderBoundReasoning chatGemBody.toUTF8)).getD ""
  check ((chatGemStripped.splitOn "rc-1").length == 1 &&
         (chatGemStripped.splitOn "ec-1").length == 1 &&
         (chatGemStripped.splitOn "reasoning_details").length == 1 &&
         (chatGemStripped.splitOn "tb-secret").length == 1 &&
         (chatGemStripped.splitOn "tb-sig").length == 1 &&
         (chatGemStripped.splitOn "psf-sig").length == 1 &&
         (chatGemStripped.splitOn "provider_specific_fields").length == 1 &&
         (chatGemStripped.splitOn "gsig-1").length == 1 &&
         (chatGemStripped.splitOn "gem-only-secret").length == 1 &&
         (chatGemStripped.splitOn "\"parts\":[]").length == 1 &&
         (chatGemStripped.splitOn "gem-secret").length == 1 &&
         (chatGemStripped.splitOn "gsig-2").length == 1 &&
         (chatGemStripped.splitOn "gem-ok").length > 1 &&
         (chatGemStripped.splitOn "\\\"cmd\\\":\\\"ls\\\"").length > 1)
    s!"R30 chat/gemini reasoning strip failed: {chatGemStripped}"

  -- (2) Same-provider warm-cache retry keeps provider-bound reasoning intact AND succeeds even
  --     when attempt 1 cut AFTER `preHeadBudgetMs` elapsed (fresh retry head deadline).
  -- A first-output timeout also permits a warm retry when the alternate pacing slot is busy.
  for busyAlternate in #[false, true] do
    let .ok (wLfd, wPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "R30 warm-cache: listen failed")
    let wHits ← IO.mkRef (0 : Nat)
    let wRetryReq ← IO.mkRef ""
    let wOk := "data: {\"choices\":[{\"delta\":{\"content\":\"warm-recovered\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
    let wUp ← IO.asTask (prio := .dedicated) do
      if let .ok cfd1 ← tcpAcceptPoll wLfd 5000 then
        wHits.modify (· + 1)
        discard <| readFullHttpRequest cfd1
        discard <| writeAll cfd1 ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 false
        if busyAlternate then
          discard <| pollReadable cfd1 5000
        else
          IO.sleep 450
        let roleOnly := "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n"
        unless busyAlternate do
          discard <| writeAll cfd1 (encodeHttpChunk roleOnly.toUTF8) false
        discard <| closeFd cfd1
      if let .ok cfd2 ← tcpAcceptPoll wLfd 5000 then
        wHits.modify (· + 1)
        wRetryReq.set (← readFullHttpRequest cfd2)
        discard <| writeAll cfd2 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk wOk.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
        discard <| closeFd cfd2
      discard <| closeFd wLfd
    let wTarget : ProviderTarget := {
      accountId := "w1", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{wPort}",
      apiKey := "k", modelId := "m1", contextLimit := 8,
      firstByteTimeoutMs? := if busyAlternate then some 300 else none }
    let busyTarget : ProviderTarget := {
      accountId := "busy", provider := "openai", baseUrl := "http://127.0.0.1:1",
      apiKey := "k", modelId := "m2", accountMaxConcurrency? := some 1 }
    let wChain : RoutingChain := {
      id := "r30-warm", name := "r30-warm",
      targets := if busyAlternate then #[wTarget, busyTarget] else #[wTarget] }
    let tracker ← newProxyPacingTracker
    let wReqBody := "{\"model\":\"r30-warm\",\"stream\":true,\"messages\":[{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"keep-on-same\",\"signature\":\"sig-same\"},{\"type\":\"text\",\"text\":\"hi\"}]}]}"
    let wOut ← forwardProxyChain wChain "POST" "/v1/chat/completions" #[] wReqBody.toUTF8
      (pacingTracker? := some tracker)
      (streamLimits? := some { idleMs := 5000, totalMs := 10000,
                               preHeadBudgetMs := if busyAlternate then 3000 else 350 })
    if busyAlternate then
      check (← tryAcquireTargetSlot tracker busyTarget (← IO.monoMsNow).toUInt64)
        "R30 warm-cache: hold the alternate pacing slot before the first-output deadline"
    let some wPump := wOut.stream? | throw (IO.userError "R30 warm-cache: missing pump")
    let (wCopy, wComplete) ← wPump (fun _ => pure true)
    if busyAlternate then releaseTargetSlot tracker busyTarget
    IO.ofExcept wUp.get
    let wReq2Text ← wRetryReq.get
    check (wComplete && wCopy == wOk.toUTF8 && (← wHits.get) == 2 &&
        (wReq2Text.splitOn "sig-same").length > 1)
      s!"R30 same-provider retry must keep reasoning (busyAlternate={busyAlternate}): complete={wComplete} hits={← wHits.get} req2={wReq2Text}"

  -- (3) Context-size check on cross-target switch: skips undersized `t2` without opening a socket
  --     or burning `t2`'s 1-RPM pacing slot, and switches to fitting `t3` with encrypted reasoning stripped.
  let .ok (cLfd1, cPort1) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "R30 ctx: listen1 failed")
  let .ok (cLfd2, cPort2) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "R30 ctx: listen2 failed")
  let .ok (cLfd3, cPort3) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "R30 ctx: listen3 failed")
  let cHits1 ← IO.mkRef (0 : Nat)
  let cHits2BeforeDone ← IO.mkRef (0 : Nat)
  let cDoneRef ← IO.mkRef false
  let cHits3 ← IO.mkRef (0 : Nat)
  let cReq3Ref ← IO.mkRef ""
  let cUp1 ← IO.asTask (prio := .dedicated) do
    for _ in [0:2] do
      if let .ok cfd ← tcpAcceptPoll cLfd1 5000 then
        cHits1.modify (· + 1)
        discard <| readFullHttpRequest cfd
        -- Non-object JSON argument (`"123"`) must NOT trigger clean tool-call close.
        let badTool := "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"bad_1\",\"function\":{\"name\":\"bash\",\"arguments\":\"123\"}}]}}]}\n\n"
        discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk badTool.toUTF8) false
        discard <| closeFd cfd
    discard <| closeFd cLfd1
  let cUp2 ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll cLfd2 5000 then
      if !(← cDoneRef.get) then
        cHits2BeforeDone.modify (· + 1)
      discard <| closeFd cfd
    discard <| closeFd cLfd2
  let cOk3 := "data: {\"choices\":[{\"delta\":{\"content\":\"from-t3-fit\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
  let cUp3 ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll cLfd3 5000 then
      cHits3.modify (· + 1)
      cReq3Ref.set (← readFullHttpRequest cfd)
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
        encodeHttpChunk cOk3.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd cfd
    discard <| closeFd cLfd3
  let ctxPacing ← newProxyPacingTracker
  let t2Small : ProviderTarget := {
    accountId := "ctx-t2-small", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{cPort2}",
    apiKey := "k2", modelId := "m2", contextLimit := 10, accountRpmLimit? := some 1
  }
  let ctxChain : RoutingChain := {
    id := "r30-ctx", name := "r30-ctx",
    targets := #[
      { accountId := "ctx-t1", provider := "openai", baseUrl := s!"http://127.0.0.1:{cPort1}", apiKey := "k1", modelId := "m1", contextLimit := 128000 },
      t2Small,
      { accountId := "ctx-t3-fit", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{cPort3}", apiKey := "k3", modelId := "m3", contextLimit := 128000 }
    ]
  }
  let ctxUserPayload := "01234567890123456789012345678901234567890123456789"
  let ctxReqBody :=
    "{\"model\":\"r30-ctx\",\"stream\":true,\"include\":[\"reasoning.encrypted_content\"]," ++
    s!"\"input\":[\{\"type\":\"reasoning\",\"encrypted_content\":\"oai-enc-77\"},\{\"role\":\"user\",\"content\":\"{ctxUserPayload}\"}]}"
  let cOut ← forwardProxyChain ctxChain "POST" "/v1/chat/completions" #[] ctxReqBody.toUTF8
    (pacingTracker? := some ctxPacing)
  let some cPump := cOut.stream? | throw (IO.userError "R30 ctx: missing pump")
  let (cCopy, cComplete) ← cPump (fun _ => pure true)
  cDoneRef.set true
  if let .ok wake ← tcpConnect "127.0.0.1" cPort2 then discard <| closeFd wake
  IO.ofExcept cUp1.get
  IO.ofExcept cUp2.get
  IO.ofExcept cUp3.get
  let cReq3Text ← cReq3Ref.get
  check (cComplete && cCopy == cOk3.toUTF8 &&
      (← cHits1.get) == 2 && (← cHits2BeforeDone.get) == 0 && (← cHits3.get) == 1 &&
      (cReq3Text.splitOn "oai-enc-77").length == 1 &&
      (cReq3Text.splitOn "reasoning.encrypted_content").length == 1 &&
      (cReq3Text.splitOn "\"model\":\"m3\"").length > 1 &&
      (cReq3Text.splitOn ctxUserPayload).length > 1)
    s!"R30 context-size gate must skip undersized t2 without hitting it, strip encrypted reasoning, and preserve model+prompt for t3: complete={cComplete} hits=({← cHits1.get},{← cHits2BeforeDone.get},{← cHits3.get}) req3={cReq3Text}"
  -- Verify skipping `t2Small` did NOT burn `t2Small`'s 1-RPM pacing slot.
  let nowMs ← IO.monoMsNow
  let t2StillAdmitted ← tryAcquireTargetSlot ctxPacing t2Small nowMs.toUInt64
  check t2StillAdmitted "R30 skipping undersized fallback target must not consume its RPM pacing slot"
  releaseTargetSlot ctxPacing t2Small

  -- (4) `[DONE]data: {"error":...}` arriving AFTER a complete tool call closes cleanly at the
  --     complete tool call boundary and drops the concatenated error frame.
  let tcOk := "data: {\"id\":\"chatcmpl-tc-err\",\"object\":\"chat.completion.chunk\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"tool_calls\":[{\"index\":0,\"id\":\"call_clean_1\",\"type\":\"function\",\"function\":{\"name\":\"bash\",\"arguments\":\"{\\\"command\\\":\\\"ls\\\"}\"}}]},\"finish_reason\":null}]}\n\n"
  let tcErr := "data: [DONE]data: {\"error\":{\"message\":\"upstream stream reset\",\"type\":\"server_error\"}}\n\n"
  let tcFinish := "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n"
  let .ok (teLfd, tePort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "R30 tc+err: listen failed")
  let teUp ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll teLfd 5000 then
      discard <| readFullHttpRequest cfd
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
        encodeHttpChunk (tcOk ++ tcErr).toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd cfd
    discard <| closeFd teLfd
  let teChain : RoutingChain := {
    id := "r30-tc-err", name := "r30-tc-err",
    targets := #[{ accountId := "te-1", provider := "openai", baseUrl := s!"http://127.0.0.1:{tePort}", apiKey := "k", modelId := "m" }]
  }
  let teOut ← forwardProxyChain teChain "POST" "/v1/chat/completions" #[] "{\"model\":\"r30-tc-err\",\"stream\":true}".toUTF8
  let some tePump := teOut.stream? | throw (IO.userError "R30 tc+err: missing pump")
  let (teCopy, teComplete) ← tePump (fun _ => pure true)
  IO.ofExcept teUp.get
  check (teComplete && teCopy == (tcOk ++ tcFinish).toUTF8)
    s!"R30 complete tool call followed by [DONE]error must close cleanly and drop error tail: complete={teComplete} body={String.fromUTF8? teCopy}"

  -- (5) Pre-commit SSE error frames, bare `[DONE]`, concatenated `[DONE]data: {"error":...}`,
  --     and Azure/Copilot `prompt_filter_results` preambles stay in model recovery mode and
  --     recover cleanly via R30 Ending (a) without leaking error frames to the client.
  let preCommitFailCases : Array (String × String) := #[
    ("openai_error", "data: {\"error\":{\"message\":\"server_error\",\"type\":\"server_error\"}}\n\n"),
    ("anthropic_error", "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"),
    ("done_then_err", "data: [DONE]data: {\"error\":{\"message\":\"upstream stream reset\"}}\n\n"),
    ("bare_done", "data: [DONE]\n\n"),
    ("prompt_filter_then_mid_tool",
      "data: {\"id\":\"\",\"object\":\"\",\"created\":0,\"model\":\"\",\"prompt_filter_results\":[{\"prompt_index\":0}]}\n\n" ++
      "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"pf_cut\",\"function\":{\"name\":\"bash\",\"arguments\":\"{\\\"cmd\\\":\"}}]}}]}\n\n")
  ]
  for (caseName, failPayload) in preCommitFailCases do
    let .ok (pLfd, pPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError s!"R30 precommit {caseName}: listen failed")
    let pHits ← IO.mkRef (0 : Nat)
    let pOk := s!"data: \{\"choices\":[\{\"delta\":\{\"content\":\"recovered-{caseName}\"}}]}\n\ndata: \{\"choices\":[\{\"delta\":\{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
    let pUp ← IO.asTask (prio := .dedicated) do
      if let .ok cfd1 ← tcpAcceptPoll pLfd 5000 then
        pHits.modify (· + 1)
        discard <| readFullHttpRequest cfd1
        discard <| writeAll cfd1 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk failPayload.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
        discard <| closeFd cfd1
      if let .ok cfd2 ← tcpAcceptPoll pLfd 5000 then
        pHits.modify (· + 1)
        discard <| readFullHttpRequest cfd2
        discard <| writeAll cfd2 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk pOk.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
        discard <| closeFd cfd2
      discard <| closeFd pLfd
    let pChain : RoutingChain := {
      id := s!"r30-pre-{caseName}", name := caseName,
      targets := #[{ accountId := s!"pre-{caseName}", provider := "openai", baseUrl := s!"http://127.0.0.1:{pPort}", apiKey := "k", modelId := "m" }]
    }
    let pOut ← forwardProxyChain pChain "POST" "/v1/chat/completions" #[] s!"\{\"model\":\"r30-pre-{caseName}\",\"stream\":true}".toUTF8
    let some pPump := pOut.stream? | throw (IO.userError s!"R30 precommit {caseName}: missing pump")
    let pEmitted ← IO.mkRef ByteArray.empty
    let (pCopy, pComplete) ← pPump fun piece => do
      pEmitted.modify (· ++ piece)
      return true
    IO.ofExcept pUp.get
    check (pComplete && (← pHits.get) == 2 && (← pEmitted.get) == pOk.toUTF8 && pCopy == pOk.toUTF8)
      s!"R30 pre-commit {caseName} must retry cleanly without leaking error/preamble: complete={pComplete} hits={← pHits.get} body={String.fromUTF8? pCopy}"

  -- (6) Multi-protocol `completeToolCallBoundary?` validation:
  --     - Gemini valid `functionCall` closes cleanly; non-object `args` or mixed `[valid, invalid]` part retries.
  --     - Anthropic empty-name `tool_use` retries instead of closing.
  --     - OpenAI Responses `status: "incomplete"` or empty-name `output_item.done` retries instead of closing.
  let gemValid := "data: {\"candidates\":[{\"content\":{\"parts\":[{\"functionCall\":{\"name\":\"bash\",\"args\":{\"cmd\":\"ls\"}}}]}}]}\n\n"
  let gemBadMixed := "data: {\"candidates\":[{\"content\":{\"parts\":[{\"functionCall\":{\"name\":\"bash\",\"args\":{}}},{\"functionCall\":{\"name\":\"\",\"args\":\"bad\"}}]}}]}\n\n"
  let gemFinish := "data: {\"candidates\":[{\"finishReason\":\"STOP\"}]}\n\n"
  let .ok (gLfd, gPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "R30 gem tool: listen failed")
  let gUp ← IO.asTask (prio := .dedicated) do
    if let .ok cfd ← tcpAcceptPoll gLfd 5000 then
      discard <| readFullHttpRequest cfd
      discard <| writeAll cfd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
        encodeHttpChunk (gemValid ++ gemBadMixed).toUTF8) false
      discard <| closeFd cfd
    discard <| closeFd gLfd
  let gChain : RoutingChain := {
    id := "r30-gem-fc", name := "r30-gem-fc",
    targets := #[{ accountId := "gem-fc", provider := "google", baseUrl := s!"http://127.0.0.1:{gPort}", apiKey := "k", modelId := "m" }]
  }
  let gOut ← forwardProxyChain gChain "POST" "/v1beta/models/g:streamGenerateContent" #[] "{}".toUTF8
  let some gPump := gOut.stream? | throw (IO.userError "R30 gem tool: missing pump")
  let (gCopy, gComplete) ← gPump (fun _ => pure true)
  IO.ofExcept gUp.get
  check (gComplete && gCopy == (gemValid ++ gemFinish).toUTF8)
    s!"R30 Gemini valid functionCall followed by malformed mixed frame must close after valid frame only: complete={gComplete} body={String.fromUTF8? gCopy}"

  let malformedToolCases : Array (String × String × String) := #[
    ("gemini_non_obj_args", "/v1beta/models/g:streamGenerateContent",
      "data: {\"candidates\":[{\"content\":{\"parts\":[{\"functionCall\":{\"name\":\"bash\",\"args\":\"123\"}}]}}]}\n\n"),
    ("anthropic_empty_name", "/v1/messages",
      "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"tu_e\",\"name\":\"\",\"input\":{}}}\n\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"),
    ("responses_incomplete_status", "/v1/responses",
      "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"status\":\"incomplete\",\"name\":\"bash\",\"arguments\":\"{}\"}}\n\n")
  ]
  for (label, path, badFrame) in malformedToolCases do
    let .ok (mLfd, mPort) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError s!"R30 malformed {label}: listen failed")
    let mHits ← IO.mkRef (0 : Nat)
    let mOk := "data: {\"choices\":[{\"delta\":{\"content\":\"retried-malformed\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
    let mUp ← IO.asTask (prio := .dedicated) do
      if let .ok cfd1 ← tcpAcceptPoll mLfd 5000 then
        mHits.modify (· + 1)
        discard <| readFullHttpRequest cfd1
        discard <| writeAll cfd1 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk badFrame.toUTF8) false
        discard <| closeFd cfd1
      if let .ok cfd2 ← tcpAcceptPoll mLfd 5000 then
        mHits.modify (· + 1)
        discard <| readFullHttpRequest cfd2
        discard <| writeAll cfd2 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk mOk.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
        discard <| closeFd cfd2
      discard <| closeFd mLfd
    let mChain : RoutingChain := {
      id := s!"r30-mal-{label}", name := label,
      targets := #[{ accountId := s!"mal-{label}", provider := "openai", baseUrl := s!"http://127.0.0.1:{mPort}", apiKey := "k", modelId := "m" }]
    }
    let mOut ← forwardProxyChain mChain "POST" path #[] "{\"model\":\"m\",\"stream\":true}".toUTF8
    let some mPump := mOut.stream? | throw (IO.userError s!"R30 malformed {label}: missing pump")
    let (mCopy, mComplete) ← mPump (fun _ => pure true)
    IO.ofExcept mUp.get
    check (mComplete && (← mHits.get) == 2 && mCopy == mOk.toUTF8)
      s!"R30 malformed tool {label} must retry instead of closing as complete tool call: complete={mComplete} hits={← mHits.get} body={String.fromUTF8? mCopy}"

def runStreamingPumpContracts : IO Unit := do
  let failures ← IO.mkRef (#[] : Array String)
  let expect (ok : Bool) (label : String) : IO Unit := do
    if !ok then failures.modify (·.push label)
  let binary := ByteArray.mk #[0, 255, 13, 10]
  let payload := binary ++ "é".toUTF8
  let wire := encodeHttpChunk payload ++ encodeHttpChunk ByteArray.empty
  let cursor ← IO.mkRef (0 : Nat)
  let closes ← IO.mkRef (0 : Nat)
  let reader : UpstreamReader := {
    read := do
      let i ← cursor.get
      if i ≥ wire.size then return none
      cursor.set (i + 1)
      return some (wire.extract i (i + 1))
    close := closes.modify (· + 1)
  }
  let emitted ← IO.mkRef ByteArray.empty
  let (copy, copyComplete) := PumpOutcome.unpack <| ← pumpUpstreamBody reader (bodyFramingFor true none) ByteArray.empty fun bytes => do
    emitted.modify (· ++ bytes)
    return true
  expect (copy == payload && copyComplete && (← emitted.get) == payload) "byte-fragmented binary and UTF-8 body"
  expect ((← closes.get) == 1) "successful pump closes upstream exactly once"
  let reads ← IO.mkRef (0 : Nat)
  let cancelCloses ← IO.mkRef (0 : Nat)
  let cancelledReader : UpstreamReader := {
    read := do
      reads.modify (· + 1)
      return some "unexpected".toUTF8
    close := cancelCloses.modify (· + 1)
  }
  discard <| pumpUpstreamBody cancelledReader .untilClose "first".toUTF8 (fun _ => pure false)
  expect ((← reads.get) == 0 && (← cancelCloses.get) == 1)
    "failed downstream emit prevents further reads and closes upstream"
  let headOnlyReads ← IO.mkRef (0 : Nat)
  let headOnlyCloses ← IO.mkRef (0 : Nat)
  let headOnlyReader : UpstreamReader := {
    read := do
      headOnlyReads.modify (· + 1)
      return some "unexpected".toUTF8
    close := headOnlyCloses.modify (· + 1)
  }
  discard <| pumpUpstreamBody headOnlyReader (bodyFramingFor true none) ByteArray.empty (fun _ => pure false)
  expect ((← headOnlyReads.get) == 0 && (← headOnlyCloses.get) == 1)
    "aborted pump with empty tail closes upstream without reading"
  let truncatedCloses ← IO.mkRef (0 : Nat)
  let truncatedReader : UpstreamReader := {
    read := pure none
    close := truncatedCloses.modify (· + 1)
  }
  let (truncCopy, truncComplete) := PumpOutcome.unpack <|
    ← pumpUpstreamBody truncatedReader (.length 5) "ab".toUTF8 (fun _ => pure true)
  expect ((← truncatedCloses.get) == 1) "truncated pump closes upstream exactly once"
  expect (truncCopy == "ab".toUTF8 && !truncComplete)
    "truncated content-length must not report normal stream completion"

  let chunkCloses ← IO.mkRef (0 : Nat)
  let chunkReader : UpstreamReader := {
    read := pure none
    close := chunkCloses.modify (· + 1)
  }
  let (chunkCopy, chunkComplete) := PumpOutcome.unpack <|
    ← pumpUpstreamBody chunkReader (bodyFramingFor true none) (encodeHttpChunk "ab".toUTF8) (fun _ => pure true)
  expect ((← chunkCloses.get) == 1) "incomplete chunked pump closes upstream exactly once"
  expect (chunkCopy == "ab".toUTF8 && !chunkComplete)
    "chunked body without its final chunk must not report normal stream completion"

  let badChunkCloses ← IO.mkRef (0 : Nat)
  let badChunkReader : UpstreamReader := {
    read := pure none
    close := badChunkCloses.modify (· + 1)
  }
  let (badChunkCopy, badChunkComplete) := PumpOutcome.unpack <|
    ← pumpUpstreamBody badChunkReader (bodyFramingFor true none) "zz\r\n".toUTF8 (fun _ => pure true)
  expect ((← badChunkCloses.get) == 1) "malformed chunk pump closes upstream exactly once"
  expect (badChunkCopy.isEmpty && !badChunkComplete)
    "chunk decoding error must not report normal stream completion"

  let timeoutStep ← IO.mkRef (0 : Nat)
  let timeoutCloses ← IO.mkRef (0 : Nat)
  let timeoutEmitted ← IO.mkRef ByteArray.empty
  let timeoutReader : UpstreamReader := {
    read := do
      let n ← timeoutStep.get
      timeoutStep.set (n + 1)
      return if n == 0 then some "event-1\n".toUTF8 else none
    close := timeoutCloses.modify (· + 1)
    eof := pure false
  }
  let (timeoutCopy, timeoutComplete) := PumpOutcome.unpack <|
    ← pumpUpstreamBody timeoutReader .untilClose ByteArray.empty fun bytes => do
      timeoutEmitted.modify (· ++ bytes)
      return true
  expect (timeoutCopy == "event-1\n".toUTF8 && (← timeoutEmitted.get) == "event-1\n".toUTF8 &&
    !timeoutComplete && (← timeoutCloses.get) == 1)
    "untilClose reader ending on timeout or failure must not report normal stream completion"

  let eofStep ← IO.mkRef (0 : Nat)
  let eofCloses ← IO.mkRef (0 : Nat)
  let eofEmitted ← IO.mkRef ByteArray.empty
  let eofReader : UpstreamReader := {
    read := do
      let n ← eofStep.get
      eofStep.set (n + 1)
      return if n == 0 then some "event-1\n".toUTF8 else none
    close := eofCloses.modify (· + 1)
    eof := pure true
  }
  let (eofCopy, eofComplete) := PumpOutcome.unpack <|
    ← pumpUpstreamBody eofReader .untilClose ByteArray.empty fun bytes => do
      eofEmitted.modify (· ++ bytes)
      return true
  expect (eofCopy == "event-1\n".toUTF8 && (← eofEmitted.get) == "event-1\n".toUTF8 &&
    eofComplete && (← eofCloses.get) == 1)
    "untilClose reader ending on clean EOF reports normal stream completion"

  let .ok (ucLfd, ucPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "proxy streaming untilClose: listen failed")
  let ucTask ← IO.asTask (prio := .dedicated) do
    if let .ok ufd ← tcpAcceptPoll ucLfd 5000 then
      discard <| pollReadable ufd 2000
      discard <| readStreamChunk ufd 65536
      discard <| writeAll ufd ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: clean\n\n").toUTF8 false
      discard <| closeFd ufd
    discard <| closeFd ucLfd
  let mut ucCopy := ByteArray.empty
  let mut ucComplete := false
  if let .ok (_, some ucPump) ← streamingUpstreamRequest false "POST" "127.0.0.1" ucPort "/v1/chat/completions" #[]
      "{\"model\":\"m\",\"stream\":true}".toUTF8 then
    let (c, ok) ← ucPump (fun _ => pure true)
    ucCopy := c
    ucComplete := ok
  let _ := ucTask.get
  expect (ucCopy == "data: clean\n\n".toUTF8 && ucComplete)
    "loopback untilClose socket closed cleanly reports normal stream completion"

  -- Defect 1 (downstream wire) & (b): a cut-off upstream stream must not get a closing chunk
  -- from Core, and its partial SSE copy must still be accounted in proxy_usage.
  -- Defect 2 & (e): a refused downstream head write must immediately close the upstream
  -- connection even when the upstream sent only the response head and no body bytes.
  -- (c): a non-2xx error reply whose body is cut off preserves its HTTP status and partial body.
  let .ok (upLfd, upPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "proxy streaming head-fail: listen failed")
  let upClosed ← IO.mkRef false
  let partialSse := "data: {\"usage\":{\"input_tokens\":42,\"output_tokens\":7}}\n\n"
  let partialErr := "{\"error\":\"rate_limited\"}"
  let upTask ← IO.asTask (prio := .dedicated) do
    -- First connection: upstream cuts off a chunked stream without the final 0-length chunk.
    if let .ok ufd1 ← tcpAcceptPoll upLfd 5000 then
      discard <| pollReadable ufd1 2000
      discard <| readStreamChunk ufd1 65536
      discard <| writeAll ufd1 (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk partialSse.toUTF8) false
      discard <| closeFd ufd1
    -- Second connection: upstream sends only the head; downstream head write is refused.
    if let .ok ufd2 ← tcpAcceptPoll upLfd 5000 then
      discard <| pollReadable ufd2 2000
      discard <| readStreamChunk ufd2 65536
      discard <| writeAll ufd2 ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n").toUTF8 false
      let mut observedClose := false
      let mut pollTicks := 0
      while !observedClose && pollTicks < 10 do
        match ← pollReadable ufd2 200 with
        | .ok () =>
          let rest ← readStreamChunk ufd2 65536
          observedClose := rest.isEmpty
        | .error _ => pure () -- Poll timeouts do not establish peer closure.
        pollTicks := pollTicks + 1
      upClosed.set observedClose
      discard <| closeFd ufd2
    discard <| closeFd upLfd
  let .ok (errLfd, errPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "proxy streaming err-trunc: listen failed")
  let errTask ← IO.asTask (prio := .dedicated) do
    if let .ok ufd3 ← tcpAcceptPoll errLfd 5000 then
      discard <| pollReadable ufd3 2000
      discard <| readStreamChunk ufd3 65536
      discard <| writeAll ufd3 (s!"HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\n" ++
        s!"Content-Length: 100\r\n\r\n{partialErr}").toUTF8 false
      discard <| closeFd ufd3
    discard <| closeFd errLfd
  let headFailRoot := s!"/tmp/orb-stream-head-fail-{← newUuidV4}"
  let .ok headFailStore ← openCoreStore headFailRoot
    | throw (IO.userError "proxy streaming head-fail: store failed")
  let mut downstreamWire := ByteArray.empty
  let mut usageRows : Array (Array String) := #[]
  let mut truncErrStatus : Nat := 0
  let mut truncErrBody := ByteArray.empty
  try
    let hfManaged ← IO.mkRef ({} : ManagedFleetState)
    let hfChains ← IO.mkRef #[({
      id := "s", name := "s",
      targets := #[{ accountId := "s", provider := "openai", baseUrl := s!"http://127.0.0.1:{upPort}",
                     apiKey := "k", modelId := "m" }]
    } : RoutingChain)]
    let hfCooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let hfSeq ← IO.mkRef (1 : UInt64)
    let hfCfg : CoreConfig := {
      workingDir := headFailRoot
      dashboardPassword := "proxy-head-fail-password"
      proxySecret := "proxy-head-fail-secret-0123456789"
      jwtSecret := "proxy-head-fail-jwt-secret-0123456789"
    }
    let hfApp : CoreAppState := {
      cfg := hfCfg, store := headFailStore, searchIdx? := none,
      managedRef := hfManaged, chainsRef := hfChains,
      proxyCooldownsRef := hfCooldowns, seqRef := hfSeq
    }
    let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming head-fail: client listen failed")
    let srvTask ← IO.asTask (prio := .dedicated) do
      if let .ok sfd1 ← tcpAcceptPoll cLfd 5000 then
        handleClientConn hfApp sfd1 false
      if let .ok sfd2 ← tcpAcceptPoll cLfd 5000 then
        handleClientConn hfApp sfd2 false (some fun _ => pure false)
      discard <| closeFd cLfd
    let body := "{\"model\":\"s\",\"stream\":true}"
    let req := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {hfCfg.proxySecret}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    if let .ok cfd1 ← tcpConnect "127.0.0.1" cPort then
      discard <| writeAll cfd1 req.toUTF8 false
      let mut done1 := false
      while !done1 do
        match ← pollReadable cfd1 2000 with
        | .ok () =>
          let part ← readStreamChunk cfd1 65536
          if part.isEmpty then done1 := true else downstreamWire := downstreamWire ++ part
        | .error _ => done1 := true
      discard <| closeFd cfd1
    if let .ok cfd2 ← tcpConnect "127.0.0.1" cPort then
      discard <| writeAll cfd2 req.toUTF8 false
      discard <| closeFd cfd2
    discard <| IO.wait srvTask
    if let .ok (errResp, none) ← streamingUpstreamRequest false "POST" "127.0.0.1" errPort "/v1/chat/completions" #[] body.toUTF8 then
      truncErrStatus := errResp.status
      truncErrBody := errResp.body
    discard <| IO.wait upTask
    discard <| IO.wait errTask
    if let .ok rows ← execParamQuery headFailStore.missionsDb
        "SELECT input_tokens, output_tokens FROM proxy_usage ORDER BY id DESC LIMIT 1;" #[] then
      usageRows := rows
  finally
    closeCoreStore headFailStore
    discard <| (IO.FS.removeDirAll headFailRoot).toBaseIO
  let downstreamText := String.fromUTF8! downstreamWire
  expect (!downstreamText.endsWith "0\r\n\r\n")
    "cut-off upstream stream must not write closing chunk to client"
  expect (usageRows.size > 1 && usageRows[1]! == #["42", "7"])
    s!"cut-off upstream stream still accounts partial usage: {usageRows}"
  expect (← upClosed.get) "refused downstream head write still closes head-only upstream stream"
  expect (truncErrStatus == 429 && truncErrBody == partialErr.toUTF8)
    s!"truncated non-2xx reply keeps status and partial body: status={truncErrStatus}"

  -- Defect 3: the pacing concurrency slot must stay held until the stream body is relayed.
  let .ok (pLfd, pPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "proxy streaming pacing: listen failed")
  let pUpTask ← IO.asTask (prio := .dedicated) do
    if let .ok ufd ← tcpAcceptPoll pLfd 5000 then
      discard <| pollReadable ufd 2000
      discard <| readStreamChunk ufd 65536
      discard <| writeAll ufd ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
        "Transfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n").toUTF8 false
      discard <| closeFd ufd
    discard <| closeFd pLfd
  let pTgt : ProviderTarget := {
    accountId := "paced-stream", provider := "openai",
    baseUrl := s!"http://127.0.0.1:{pPort}", apiKey := "k", modelId := "m",
    accountMaxConcurrency? := some 1, modelMaxConcurrency? := some 1
  }
  let pChain : RoutingChain := { id := "ps", name := "ps", targets := #[pTgt] }
  let tracker ← newProxyPacingTracker
  let pOut ← forwardProxyChain pChain "POST" "/v1/chat/completions" #[]
    "{\"model\":\"m\",\"stream\":true}".toUTF8 (pacingTracker? := some tracker)
  let some pPump := pOut.stream?
    | throw (IO.userError "proxy streaming pacing: expected a stream pump")
  let heldWhileOpen ← tryAcquireTargetSlot tracker pTgt (← IO.monoMsNow).toUInt64
  if heldWhileOpen then releaseTargetSlot tracker pTgt
  expect (!heldWhileOpen) "pacing concurrency slot stays held while the stream body is open"
  discard <| pPump (fun _ => pure true)
  let _ := pUpTask.get
  let admittedAfter ← tryAcquireTargetSlot tracker pTgt (← IO.monoMsNow).toUInt64
  if admittedAfter then releaseTargetSlot tracker pTgt
  expect admittedAfter "pacing concurrency slot is released once the stream body is relayed"

  -- Streamed idle-timeout budget across attempts and post-head stream idle behavior:
  -- (a) Fake upstream accepts and never answers, three targets in the chain (idleMs 200,
  --     preHeadBudgetMs 350): client gets 504 {"error":"upstream_idle_timeout"} with
  --     X-Orb-Exhaustion-Class: upstream_idle_timeout, attemptsUsed == 2, and the fake
  --     upstream accepted exactly 2 connections (the third target is never tried).
  let .ok (hangLfd, hangPort) ← tcpListen "127.0.0.1" 0 8
    | throw (IO.userError "proxy streaming idle-budget: listen failed")
  let hangAccepted ← IO.mkRef (0 : Nat)
  let hangRunning ← IO.mkRef true
  let hangTask ← IO.asTask (prio := .dedicated) do
    while (← hangRunning.get) && (← hangAccepted.get) < 3 do
      if let .ok ufd ← tcpAcceptPoll hangLfd 50 then
        hangAccepted.modify (· + 1)
        discard <| IO.asTask (prio := .dedicated) do
          discard <| pollReadable ufd 2000
          discard <| readStreamChunk ufd 65536
          IO.sleep 3000
          discard <| closeFd ufd
    while (← hangAccepted.get) < 3 do
      match ← tcpAcceptPoll hangLfd 20 with
      | .ok ufd =>
        hangAccepted.modify (· + 1)
        discard <| closeFd ufd
      | .error _ => break
    discard <| closeFd hangLfd
  let hangChain : RoutingChain := {
    id := "hang-chain", name := "hang-chain",
    targets := #[
      { accountId := "h1", provider := "openai", baseUrl := s!"http://127.0.0.1:{hangPort}", apiKey := "k1", modelId := "m1" },
      { accountId := "h2", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{hangPort}", apiKey := "k2", modelId := "m2" },
      { accountId := "h3", provider := "google", baseUrl := s!"http://127.0.0.1:{hangPort}", apiKey := "k3", modelId := "m3" }
    ]
  }
  let idleRoot := s!"/tmp/orb-stream-idle-{← newUuidV4}"
  let .ok idleStore ← openCoreStore idleRoot
    | throw (IO.userError "proxy streaming idle-budget: store failed")
  try
    let idleManaged ← IO.mkRef ({} : ManagedFleetState)
    let idleChains ← IO.mkRef #[hangChain]
    let idleCooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let idleSeq ← IO.mkRef (1 : UInt64)
    let idleCfg : CoreConfig := {
      workingDir := idleRoot
      dashboardPassword := "proxy-idle-password"
      proxySecret := "proxy-idle-secret-0123456789"
      jwtSecret := "proxy-idle-jwt-secret-0123456789"
    }
    let idleApp : CoreAppState := {
      cfg := idleCfg, store := idleStore, searchIdx? := none,
      managedRef := idleManaged, chainsRef := idleChains,
      proxyCooldownsRef := idleCooldowns, seqRef := idleSeq,
      proxyStreamLimits? := some { idleMs := 200, totalMs := 10000, preHeadBudgetMs := 350 }
    }
    let .ok (cHangLfd, cHangPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming idle-budget: client listen failed")
    let cHangSrv ← IO.asTask (prio := .dedicated) do
      if let .ok sfd ← tcpAcceptPoll cHangLfd 10000 then
        handleClientConn idleApp sfd false
      discard <| closeFd cHangLfd
    let hangReqBody := "{\"model\":\"hang-chain\",\"stream\":true}"
    let hangReqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {idleCfg.proxySecret}\r\nContent-Length: {hangReqBody.utf8ByteSize}\r\n\r\n{hangReqBody}"
    let tHang0 ← IO.monoMsNow
    let mut hangClientWire := ByteArray.empty
    if let .ok cfd ← tcpConnect "127.0.0.1" cHangPort then
      discard <| writeAll cfd hangReqWire.toUTF8 false
      let mut doneH := false
      while !doneH do
        match ← pollReadable cfd 10000 with
        | .ok () =>
          let part ← readStreamChunk cfd 65536
          if part.isEmpty then doneH := true else hangClientWire := hangClientWire ++ part
        | .error _ => doneH := true
      discard <| closeFd cfd
    let hangElapsed := (← IO.monoMsNow) - tHang0
    let _ := cHangSrv.get
    hangRunning.set false
    let _ := hangTask.get
    let .ok hangParsed := OrbNetLeaf.TlsHttp.parseHttpResponseWire hangClientWire 65536 true "POST"
      | throw (IO.userError s!"proxy streaming idle-budget: client wire parse failed: {String.fromUTF8? hangClientWire}")
    let hangBodyStr := (String.fromUTF8? hangParsed.body).getD ""
    let exhHdr := lookupHeader? hangParsed.headers "x-orb-exhaustion-class"
    let attHdr := lookupHeader? hangParsed.headers "x-orb-attempts-used"
    let acceptedCount ← hangAccepted.get
    expect (hangParsed.status == 504) s!"(a) expected 504 on pre-head idle budget exhaustion, got {hangParsed.status}"
    expect (hangBodyStr == "{\"error\":\"upstream_idle_timeout\"}")
      s!"(a) expected exact upstream_idle_timeout body, got {hangBodyStr}"
    expect (exhHdr == some "upstream_idle_timeout")
      s!"(a) expected X-Orb-Exhaustion-Class: upstream_idle_timeout, got {exhHdr}"
    expect (attHdr == some "2" && acceptedCount == 2)
      s!"(a) expected 2 attempts (third target never tried) across 3-target chain within budget, got header={attHdr} accepted={acceptedCount}"
    expect (hangElapsed ≥ 300 && hangElapsed < 10000)
      s!"(a) expected completion within 350ms budget .. 10000ms bound, took {hangElapsed}ms"
    if let .ok rows ← execParamQuery idleStore.missionsDb
        "SELECT status, http_status, retries FROM proxy_outcomes ORDER BY id DESC LIMIT 1;" #[] then
      expect (rows.size > 1 && rows[1]! == #["upstream_idle_timeout", "504", "1"])
        s!"(a) proxy_outcomes records upstream_idle_timeout and retries: {rows}"

    -- Distinct pre-head idle timeout reason on a single attempt within a larger budget:
    -- attempt 1 idles out at 150ms (recorded as upstream_idle_timeout), attempt 2 returns 503,
    -- chain exhaustion body names upstream_idle_timeout for attempt 1 (not generic transport_error).
    let .ok (mixLfd, mixPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming distinct-idle: listen failed")
    let mixTask ← IO.asTask (prio := .dedicated) do
      if let .ok ufd1 ← tcpAcceptPoll mixLfd 10000 then
        discard <| IO.asTask (prio := .dedicated) do
          discard <| pollReadable ufd1 2000
          discard <| readStreamChunk ufd1 65536
          IO.sleep 3000
          discard <| closeFd ufd1
      if let .ok ufd2 ← tcpAcceptPoll mixLfd 10000 then
        discard <| pollReadable ufd2 2000
        discard <| readStreamChunk ufd2 65536
        let b2 := "{\"error\":{\"code\":\"overloaded\"}}"
        discard <| writeAll ufd2 (s!"HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/json\r\nContent-Length: {b2.utf8ByteSize}\r\n\r\n{b2}").toUTF8 false
        discard <| closeFd ufd2
      discard <| closeFd mixLfd
    let mixChain : RoutingChain := {
      id := "mix", name := "mix",
      targets := #[
        { accountId := "m1", provider := "openai", baseUrl := s!"http://127.0.0.1:{mixPort}", apiKey := "k1", modelId := "m1" },
        { accountId := "m2", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{mixPort}", apiKey := "k2", modelId := "m2" }
      ]
    }
    let mixOut ← forwardProxyChain mixChain "POST" "/v1/chat/completions" #[]
      "{\"model\":\"mix\",\"stream\":true}".toUTF8
      (streamLimits? := some { idleMs := 150, totalMs := 10000, preHeadBudgetMs := 5000 })
    let _ := mixTask.get
    let mixBodyStr := (String.fromUTF8? mixOut.body).getD ""
    expect (mixOut.attemptsUsed == 2 && (mixBodyStr.splitOn "\"code\":\"upstream_idle_timeout\"").length > 1)
      s!"(c-distinct) pre-head idle attempt recorded as upstream_idle_timeout before failover: {mixBodyStr}"

    -- Non-2xx upstream answer finishing after preHeadBudgetMs is not relabelled 504:
    -- target 1 sends 429 headers before the 150ms pre-head budget, then sends the 429 body
    -- at 200ms (after the budget is spent). Failover stops at attempt 1 and returns the real 429.
    let .ok (rlLfd, rlPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming non2xx-after-budget: listen failed")
    let rlTask ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll rlLfd 10000 then
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        let b429 := "{\"error\":{\"code\":\"rate_limit_exceeded\"}}"
        discard <| writeAll ufd (s!"HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\nContent-Length: {b429.utf8ByteSize}\r\n\r\n").toUTF8 false
        IO.sleep 200
        discard <| writeAll ufd b429.toUTF8 false
        discard <| closeFd ufd
      discard <| closeFd rlLfd
    let rlChain : RoutingChain := {
      id := "rl-budget", name := "rl-budget",
      targets := #[
        { accountId := "r1", provider := "openai", baseUrl := s!"http://127.0.0.1:{rlPort}", apiKey := "k1", modelId := "m1" },
        { accountId := "r2", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{rlPort}", apiKey := "k2", modelId := "m2" }
      ]
    }
    let rlOut ← forwardProxyChain rlChain "POST" "/v1/chat/completions" #[]
      "{\"model\":\"rl-budget\",\"stream\":true}".toUTF8
      (streamLimits? := some { idleMs := 2000, totalMs := 10000, preHeadBudgetMs := 150 })
    let _ := rlTask.get
    expect (rlOut.status == 429 && rlOut.attemptsUsed == 1 && rlOut.exhaustionClass != "upstream_idle_timeout")
      s!"(a-non2xx) real 429 after pre-head budget stops failover and keeps 429: status={rlOut.status} attempts={rlOut.attemptsUsed} class={rlOut.exhaustionClass}"

    -- (b) Upstream sends a head and one chunk, then nothing: client receives the chunk,
    --     then the connection is closed without the zero chunk within idle plus margin,
    --     and proxy_outcomes records upstream_idle_timeout.
    let postIdleApp : CoreAppState := {
      idleApp with
      proxyStreamLimits? := some { idleMs := 200, totalMs := 10000, preHeadBudgetMs := 5000 }
    }
    let .ok (postIdleLfd, postIdlePort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming post-head-idle: listen failed")
    let oneChunk := "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}],\"usage\":{\"input_tokens\":10,\"output_tokens\":2}}\n\n"
    let postIdleTask ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll postIdleLfd 10000 then
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        discard <| writeAll ufd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
          "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++ encodeHttpChunk oneChunk.toUTF8) false
        discard <| IO.asTask (prio := .dedicated) do
          IO.sleep 3000
          discard <| closeFd ufd
      discard <| closeFd postIdleLfd
    idleChains.set #[{
      id := "post-idle", name := "post-idle",
      targets := #[{ accountId := "p1", provider := "openai", baseUrl := s!"http://127.0.0.1:{postIdlePort}", apiKey := "k", modelId := "m" }]
    }]
    let .ok (cPostLfd, cPostPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming post-head-idle: client listen failed")
    let cPostSrv ← IO.asTask (prio := .dedicated) do
      if let .ok sfd ← tcpAcceptPoll cPostLfd 10000 then
        handleClientConn postIdleApp sfd false
      discard <| closeFd cPostLfd
    let postReqBody := "{\"model\":\"post-idle\",\"stream\":true}"
    let postReqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {idleCfg.proxySecret}\r\nContent-Length: {postReqBody.utf8ByteSize}\r\n\r\n{postReqBody}"
    let tPost0 ← IO.monoMsNow
    let mut postClientWire := ByteArray.empty
    if let .ok cfd ← tcpConnect "127.0.0.1" cPostPort then
      discard <| writeAll cfd postReqWire.toUTF8 false
      let mut doneP := false
      while !doneP do
        match ← pollReadable cfd 10000 with
        | .ok () =>
          let part ← readStreamChunk cfd 65536
          if part.isEmpty then doneP := true else postClientWire := postClientWire ++ part
        | .error _ => doneP := true
      discard <| closeFd cfd
    let postElapsed := (← IO.monoMsNow) - tPost0
    let _ := cPostSrv.get
    let _ := postIdleTask.get
    let postWireStr := (String.fromUTF8? postClientWire).getD ""
    expect ((postWireStr.splitOn oneChunk).length > 1 && !postWireStr.endsWith "0\r\n\r\n")
      s!"(b) client receives chunk and closes without terminating 0 chunk: {postWireStr}"
    expect (postElapsed ≥ 180 && postElapsed < 10000)
      s!"(b) post-head idle closes within 200ms idle .. 10000ms bound, took {postElapsed}ms"
    if let .ok rows ← execParamQuery idleStore.missionsDb
        "SELECT status, http_status FROM proxy_outcomes ORDER BY id DESC LIMIT 1;" #[] then
      expect (rows.size > 1 && rows[1]! == #["upstream_idle_timeout", "200"])
        s!"(b) post-head idle timeout recorded in proxy_outcomes.status: {rows}"

    -- (c) Normal stream is unchanged under injected limits.
    let .ok (normLfd, normPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming normal: listen failed")
    let normTask ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll normLfd 10000 then
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        discard <| writeAll ufd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
          "Transfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk "data: {\"n\":1}\n\n".toUTF8 ++
          encodeHttpChunk ByteArray.empty) false
        discard <| closeFd ufd
      discard <| closeFd normLfd
    idleChains.set #[{
      id := "norm", name := "norm",
      targets := #[{ accountId := "n1", provider := "openai", baseUrl := s!"http://127.0.0.1:{normPort}", apiKey := "k", modelId := "m" }]
    }]
    let .ok (cNormLfd, cNormPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming normal: client listen failed")
    let cNormSrv ← IO.asTask (prio := .dedicated) do
      if let .ok sfd ← tcpAcceptPoll cNormLfd 10000 then
        handleClientConn postIdleApp sfd false
      discard <| closeFd cNormLfd
    let normReqBody := "{\"model\":\"norm\",\"stream\":true}"
    let normReqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {idleCfg.proxySecret}\r\nContent-Length: {normReqBody.utf8ByteSize}\r\n\r\n{normReqBody}"
    let mut normClientWire := ByteArray.empty
    if let .ok cfd ← tcpConnect "127.0.0.1" cNormPort then
      discard <| writeAll cfd normReqWire.toUTF8 false
      let mut doneN := false
      while !doneN do
        match ← pollReadable cfd 10000 with
        | .ok () =>
          let part ← readStreamChunk cfd 65536
          if part.isEmpty then doneN := true else normClientWire := normClientWire ++ part
        | .error _ => doneN := true
      discard <| closeFd cfd
    let _ := cNormSrv.get
    let _ := normTask.get
    let normWireStr := (String.fromUTF8? normClientWire).getD ""
    expect ((normWireStr.splitOn "data: {\"n\":1}\n\n").length > 1 && normWireStr.endsWith "0\r\n\r\n")
      s!"(c) normal stream completes with terminating 0 chunk: {normWireStr}"
    if let .ok rows ← execParamQuery idleStore.missionsDb
        "SELECT status, http_status FROM proxy_outcomes ORDER BY id DESC LIMIT 1;" #[] then
      expect (rows.size > 1 && rows[1]! == #["ok", "200"])
        s!"(c) normal stream records ok in proxy_outcomes.status: {rows}"

    -- (d) Upstream sends only a keep-alive line every 80ms while idleMs is 200ms:
    --     any upstream byte resets the idle clock, so the stream stays open across 350ms
    --     (> idleMs) until the total limit (450ms) cuts it off.
    let .ok (kaLfd, kaPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "proxy streaming keepalive: listen failed")
    let kaTask ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll kaLfd 10000 then
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        discard <| writeAll ufd ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++
          "Transfer-Encoding: chunked\r\n\r\n").toUTF8 false
        for _ in [0:10] do
          IO.sleep 80
          discard <| writeAll ufd (encodeHttpChunk ": keepalive\n\n".toUTF8) false
        discard <| closeFd ufd
      discard <| closeFd kaLfd
    let kaChain : RoutingChain := {
      id := "ka", name := "ka",
      targets := #[{ accountId := "ka1", provider := "openai", baseUrl := s!"http://127.0.0.1:{kaPort}", apiKey := "k", modelId := "m" }]
    }
    let tKa0 ← IO.monoMsNow
    let kaOut ← forwardProxyChain kaChain "POST" "/v1/chat/completions" #[]
      "{\"model\":\"ka\",\"stream\":true}".toUTF8
      (streamLimits? := some { idleMs := 200, totalMs := 450, preHeadBudgetMs := 5000 })
    let some kaPump := kaOut.stream?
      | throw (IO.userError "proxy streaming keepalive: expected stream pump")
    let (kaCopy, kaComplete) := PumpOutcome.unpack <| ← kaPump (fun _ => pure true)
    let kaElapsed := (← IO.monoMsNow) - tKa0
    let _ := kaTask.get
    let kaText := (String.fromUTF8? kaCopy).getD ""
    expect (!kaComplete && kaElapsed ≥ 350 && kaElapsed < 10000 && (kaText.splitOn ": keepalive").length ≥ 3)
      s!"(d) keep-alive lines every 80ms reset the 200ms idle timer until the 450ms total limit fires: elapsed={kaElapsed}ms complete={kaComplete}"
  finally
    closeCoreStore idleStore
    discard <| (IO.FS.removeDirAll idleRoot).toBaseIO

  let bad ← failures.get
  check bad.isEmpty (String.intercalate "; " bad.toList)


/-- R26: a replayed Antigravity `403 TOS_VIOLATION` fixture parks the login terminally.
    The first request reaches the upstream and records the provider's message; the second and
    every later request makes zero upstream attempts until an operator clears the account. -/
def r26ProviderDisabledIsTerminal
    (fixturePath : String := "shared/orb-spec/fixtures/provider-disabled-by-provider.json") : IO Unit := do
  let fixtureRaw ← IO.FS.readFile fixturePath
  let .ok fixture := OrbBin.Json.parse fixtureRaw
    | throw (IO.userError "provider-disabled fixture parse failed")
  let status := fixture.fieldNat? "status" |>.getD 403
  let body := fixture.fieldStr? "body" |>.getD ""
  let expectedMessage := fixture.fieldStr? "expected_message" |>.getD ""
  check (providerFailureReasonCode status body == 6)
    s!"a provider-disabled 403 must be reason 6, got {providerFailureReasonCode status body}"
  check (providerDisabledMessage? status body == some expectedMessage)
    s!"provider message must be preserved, got {providerDisabledMessage? status body}"
  let tracker ← newProviderHealthTracker 1 2
  let hits ← IO.mkRef (0 : Nat)
  let target : ProviderTarget := {
    accountId := "r26-disabled", provider := "antigravity",
    baseUrl := "http://127.0.0.1:1", apiKey := "fixture-only", modelId := "m"
  }
  let disabledChain : RoutingChain := { id := "r26", name := "r26", targets := #[target] }
  let mock : ProviderTarget → IO (Except String HttpsResponse) := fun _ => do
    hits.modify (· + 1)
    pure (.ok { status := status, headers := #[("Content-Type", "application/json")], body := body.toUTF8 })
  let first ← forwardProxyChain disabledChain "POST" "/v1/chat/completions" #[]
    "{}".toUTF8 (mockTransport? := some mock) (healthTracker? := some tracker) (nowEpoch? := some 1000)
  check (first.status == 403) s!"disabled upstream answer must pass through on first refusal, got {first.status}"
  let rec ← lookupAccountHealthRecord tracker "r26-disabled"
  check (rec.disabledByProvider && rec.cooldown?.isNone && rec.disabledMessage == expectedMessage)
    s!"provider disable must be terminal without a cooldown, got disabled={rec.disabledByProvider} cool={rec.cooldown?.isSome} msg={rec.disabledMessage}"
  let plan ← planChainFromHealth tracker disabledChain 1001
  check plan.eligible.isEmpty s!"a provider-disabled account must not stay in the routing chain"
  let second ← forwardProxyChain disabledChain "POST" "/v1/chat/completions" #[]
    "{}".toUTF8 (mockTransport? := some mock) (healthTracker? := some tracker) (nowEpoch? := some 1001)
  check (second.status == 503 && (← hits.get) == 1)
    s!"a provider-disabled account must make zero further upstream attempts, got status={second.status} hits={← hits.get}"

/-- A Kimi account parked for an inactive Kimi Code subscription (`subscriptionAccessHint`) is
    automatically reactivated when a usage read reports an active plan or a proxy request succeeds,
    whereas a terminal provider/TOS ban stays parked. -/
def kimiSubscriptionParkAutoReactivates : IO Unit := do
  let subRaw ← IO.FS.readFile "shared/orb-spec/fixtures/provider-subscription-inactive.json"
  let .ok subFx := OrbBin.Json.parse subRaw
    | throw (IO.userError "provider-subscription-inactive fixture parse failed")
  let subBody := subFx.fieldStr? "body" |>.getD ""
  let banRaw ← IO.FS.readFile "shared/orb-spec/fixtures/provider-disabled-by-provider.json"
  let .ok banFx := OrbBin.Json.parse banRaw
    | throw (IO.userError "provider-disabled-by-provider fixture parse failed")
  let banBody := banFx.fieldStr? "body" |>.getD ""
  let tracker ← newProviderHealthTracker 1 2
  let kimiTarget : ProviderTarget := {
    accountId := "cliproxyapi:kimi"
    provider := "kimi"
    baseUrl := "http://127.0.0.1:1"
    apiKey := "fixture-only"
    modelId := "kimi-for-coding"
  }
  let kimiChain : RoutingChain := { id := "kimi-auto", name := "kimi-auto", targets := #[kimiTarget] }
  let mockRefuse : ProviderTarget → IO (Except String HttpsResponse) := fun _ =>
    pure (.ok { status := 403, headers := #[("Content-Type", "application/json")], body := subBody.toUTF8 })
  discard <| forwardProxyChain kimiChain "POST" "/v1/chat/completions" #[]
    "{}".toUTF8 (mockTransport? := some mockRefuse) (healthTracker? := some tracker) (nowEpoch? := some 1000)
  let parked1 ← lookupAccountHealthRecord tracker "cliproxyapi:kimi"
  check parked1.disabledByProvider "Kimi 403 subscription refusal must park the account"
  -- 1. Usage refresh reading an active plan reactivates the subscription-parked Kimi account.
  let clearedByUsage ← reactivateSubscriptionParkedAccounts tracker (· == "cliproxyapi:kimi")
  let afterUsage ← lookupAccountHealthRecord tracker "cliproxyapi:kimi"
  let planAfterUsage ← planChainFromHealth tracker kimiChain 1002
  check (clearedByUsage && !afterUsage.disabledByProvider && afterUsage.disabledMessage.isEmpty && planAfterUsage.eligible.size == 1)
    s!"active Kimi usage refresh must reactivate subscription-parked account, got cleared={clearedByUsage} disabled={afterUsage.disabledByProvider} eligible={planAfterUsage.eligible.size}"
  -- 2. A succeeded proxy request (HTTP 200) also reactivates a subscription-parked Kimi account.
  discard <| forwardProxyChain kimiChain "POST" "/v1/chat/completions" #[]
    "{}".toUTF8 (mockTransport? := some mockRefuse) (healthTracker? := some tracker) (nowEpoch? := some 1003)
  check (← lookupAccountHealthRecord tracker "cliproxyapi:kimi").disabledByProvider
    "second Kimi 403 subscription refusal must park again"
  let initSlice : Orb.HarnessCloud.ProviderAttemptSliceState := {
    firstByteCommitted := 0
    pinnedAccountId := 0
    attemptsUsed := 0
    transientStreak := 0
    routeGeneration := 1
    cooldownUntilEpoch := 0
  }
  discard <| recordHealthAttempt tracker initSlice "cliproxyapi:kimi" 200 #[] "{}" true 2 1 1004
  let after200 ← lookupAccountHealthRecord tracker "cliproxyapi:kimi"
  check (!after200.disabledByProvider && after200.disabledMessage.isEmpty)
    s!"a succeeded proxy request must reactivate subscription-parked Kimi account, got disabled={after200.disabledByProvider} msg={after200.disabledMessage}"
  -- 3. Terminal provider/TOS bans are never reactivated by usage refresh or a stray 200.
  let mockBan : ProviderTarget → IO (Except String HttpsResponse) := fun _ =>
    pure (.ok { status := 403, headers := #[("Content-Type", "application/json")], body := banBody.toUTF8 })
  let banTarget : ProviderTarget := { kimiTarget with accountId := "banned-acct", provider := "antigravity" }
  let banChain : RoutingChain := { id := "ban-auto", name := "ban-auto", targets := #[banTarget] }
  discard <| forwardProxyChain banChain "POST" "/v1/chat/completions" #[]
    "{}".toUTF8 (mockTransport? := some mockBan) (healthTracker? := some tracker) (nowEpoch? := some 1005)
  let banCleared ← reactivateSubscriptionParkedAccounts tracker (· == "banned-acct")
  discard <| recordHealthAttempt tracker initSlice "banned-acct" 200 #[] "{}" true 2 1 1006
  let afterBan ← lookupAccountHealthRecord tracker "banned-acct"
  check (!banCleared && afterBan.disabledByProvider)
    "terminal provider/TOS ban must never auto-reactivate without operator clear"

/-- What a new-api/one-api gateway such as Infistar answers when no upstream channel can serve. -/
private def infistarNoChannelBody (model : String) : ByteArray :=
  (renderCompact (.obj #[("error", .obj #[
    ("message", .str s!"No available channel for model {model} under group default (request id: 2026fixture)"),
    ("type", .str "new_api_error"), ("code", .str "")])])).toUTF8

/-- The error text an OpenAI-SDK client (Pi's `openai-completions` provider) reports, per the
    SDK's `APIError.makeMessage`: `"<status> <error.message>"`, or `"<status> <JSON of error>"`
    when `error` has no string `message`. An SSE error frame has no status: `error.message` alone. -/
private def openAiSdkErrorMessage (status? : Option Nat) (json : String) : String :=
  let err := match OrbBin.Json.parse json with
    | .ok jv => jv.fieldOrNull "error"
    | .error _ => .null
  let msg := (err.fieldStr? "message").getD (if err.isNull then json else renderCompact err)
  match status? with
  | some st => s!"{st} {msg}"
  | none => msg

/-- The SSE error frame in a relayed stream, as JSON. -/
private def sseErrorFrame? (wire : String) : Option String :=
  (wire.splitOn "\n").findSome? fun ln =>
    let t := ln.trimAscii.toString
    if t.startsWith "data:" && (t.splitOn "\"error\"").length > 1 then
      some ((t.drop 5).toString.trimAscii.toString)
    else none

/-- Infistar-style provider failures end to end: a fake upstream that answers 503 "No available
    channel", stays silent past its first-byte limit, or cuts a stream mid-reply. Each one either
    fails over inside the chain or reaches the client (Pi) as an error that Core's one transient
    classifier recognises, and the mission then arms a durable retry instead of failing. -/
def infistarRecoveryFixture : IO Unit := do
  let classify := OrbCore.RemoteDispatch.classifyTransientTurnFailureText?
  -- (1) Slow first byte: the Infistar target never sends its head within its own
  --     `first_byte_timeout`; the chain moves to the Codex target, which answers.
  let .ok (lfd, port) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "infistar fixture: listen failed")
  let up ← IO.asTask (prio := .dedicated) do
    if let .ok slow ← tcpAcceptPoll lfd 5000 then
      discard <| IO.asTask (prio := .dedicated) do
        discard <| pollReadable slow 2000
        discard <| readStreamChunk slow 65536
        IO.sleep 2000
        discard <| closeFd slow
    if let .ok fast ← tcpAcceptPoll lfd 5000 then
      discard <| pollReadable fast 2000
      discard <| readStreamChunk fast 65536
      let sse := "data: {\"choices\":[{\"delta\":{\"content\":\"codex answer\"}}]}\n\n" ++
        "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
      discard <| writeAll fast (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
        encodeHttpChunk sse.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
      discard <| closeFd fast
    discard <| closeFd lfd
  let slowChain : RoutingChain := { id := "infistar-neon", name := "Infistar Neon", targets := #[
    { accountId := "prov-infistar", provider := "infistar", baseUrl := s!"http://127.0.0.1:{port}",
      apiKey := "k1", modelId := "gemini-4-neon", firstByteTimeoutMs? := some 300 },
    { accountId := "codex-fixture", provider := "openai", baseUrl := s!"http://127.0.0.1:{port}",
      apiKey := "k2", modelId := "gpt-6.1-sol" }] }
  let t0 ← IO.monoMsNow
  let slowOut ← forwardProxyChain slowChain "POST" "/v1/chat/completions" #[]
    "{\"model\":\"infistar/gemini-4-neon\",\"stream\":true}".toUTF8
  let slowMs := (← IO.monoMsNow) - t0
  let relayed ← IO.mkRef ByteArray.empty
  if let some pump := slowOut.stream? then
    discard <| pump (fun piece => do relayed.modify (· ++ piece); pure true)
  let _ := up.get
  let slowWire := (String.fromUTF8? (← relayed.get)).getD ""
  check (slowOut.status == 200 && slowOut.attemptsUsed == 2 && slowOut.selectedAccount == "codex-fixture" &&
      (slowWire.splitOn "codex answer").length > 1)
    s!"infistar slow first byte fails over to Codex: status={slowOut.status} attempts={slowOut.attemptsUsed} acct={slowOut.selectedAccount}"
  check (slowMs < 1800) s!"infistar slow first byte gives up at its own limit, not the 20 min budget: {slowMs}ms"

  -- (2) Cut mid-stream after visible text: no transparent replay is possible, so the client gets
  --     the proxy's `stream_incomplete` frame; Pi reports its message and Core retries the turn.
  let .ok (cutLfd, cutPort) ← tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "infistar fixture: cut listen failed")
  let cutUp ← IO.asTask (prio := .dedicated) do
    if let .ok ufd ← tcpAcceptPoll cutLfd 5000 then
      discard <| pollReadable ufd 2000
      discard <| readStreamChunk ufd 65536
      discard <| writeAll ufd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
        encodeHttpChunk "data: {\"choices\":[{\"delta\":{\"content\":\"partial neon\"}}]}\n\n".toUTF8) false
      discard <| closeFd ufd
    discard <| closeFd cutLfd
  let cutChain : RoutingChain := { id := "infistar-cut", name := "cut", targets := #[
    { accountId := "prov-infistar", provider := "infistar", baseUrl := s!"http://127.0.0.1:{cutPort}",
      apiKey := "k1", modelId := "gemini-4-neon" }] }
  let cutOut ← forwardProxyChain cutChain "POST" "/v1/chat/completions" #[]
    "{\"model\":\"infistar/gemini-4-neon\",\"stream\":true}".toUTF8
  let cutBytes ← IO.mkRef ByteArray.empty
  if let some pump := cutOut.stream? then
    discard <| pump (fun piece => do cutBytes.modify (· ++ piece); pure true)
  let _ := cutUp.get
  let cutWire := (String.fromUTF8? (← cutBytes.get)).getD ""
  let some cutFrame := sseErrorFrame? cutWire
    | throw (IO.userError s!"infistar mid-stream cut: no error frame reached the client: {cutWire}")
  let cutPiMsg := openAiSdkErrorMessage none cutFrame
  check (classify cutPiMsg == some .streamIncomplete)
    s!"infistar mid-stream cut is a transient stream_incomplete for Pi: {cutPiMsg}"

  -- (3) Exhaustion bodies keep the proxy's code in Pi's error text.
  let refused ← forwardProxyChain { id := "dead", name := "dead", targets := #[
      { accountId := "prov-infistar", provider := "infistar", baseUrl := "http://127.0.0.1:1",
        apiKey := "k1", modelId := "gemini-4-neon" }] }
    "POST" "/v1/chat/completions" #[] "{\"model\":\"infistar/gemini-4-neon\"}".toUTF8
  let refusedMsg := openAiSdkErrorMessage (some refused.status) ((String.fromUTF8? refused.body).getD "")
  check (classify refusedMsg == some .providerUnavailable)
    s!"a single unreachable target reports server_unavailable to Pi: {refusedMsg}"
  for (msg, expected) in #[
      ("503 No available channel for model gemini-4-neon under group default", some OrbCore.Spec.TransientTurnFailureReason.providerUnavailable),
      ("502 \"server_unavailable\"", some .providerUnavailable),
      ("503 \"model_cooldown\"", some .providerUnavailable),
      ("529 Overloaded", some .providerUnavailable),
      ("504 \"upstream_idle_timeout\"", some .idleTimeout),
      (Orb.Kernel.piRpcEndedBeforeAgentEnd, some .harnessExited),
      ("503 No configured provider account can serve model 'x'. [orb:no_provider_for_model]", none),
      -- Phrases are not codes: only tags, JSON codes and the status count (`docs/specs/typed-errors.md`).
      ("upstream said: overloaded, no available channel", none),
      ("503 \"skipped_configuration\"", none),
      ("502 \"client_or_auth_error\"", none),
      ("400 Prompt exceeds context window (context_length_exceeded)", none),
      ("tool failed: permission denied", none)] do
    check (classify msg == expected) s!"transient classifier on {msg}"

  -- (4) The mission continues: Core arms a durable retry for the Pi-reported failure.
  let root := s!"/tmp/orb-infistar-recovery-{← newUuidV4}"
  let .ok store ← openCoreStore root
    | throw (IO.userError "infistar fixture: store failed")
  try
    let nowSec : UInt64 := 1700002000
    let nowIso := formatEpochIso8601Utc nowSec
    for mid in #["m-inf-503", "m-inf-exit", "m-inf-cfg", "m-inf-oom"] do
      let .ok _ ← execParamQuery store.missionsDb
        ("INSERT INTO missions(id,title,status,backend,model_override,working_directory,owner_user_id,run_generation,state_revision,created_at,updated_at) " ++
         "VALUES(?1,?1,'active','pi','infistar/gemini-4-neon',?2,'',1,1,?3,?3);") #[mid, root, nowIso]
        | throw (IO.userError s!"infistar fixture: seed {mid}")
      let .ok _ ← execParamQuery store.missionsDb
        ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id) " ++
         "VALUES('local-'||?1||'-1',?1,1,'running','local-core');") #[mid]
        | throw (IO.userError s!"infistar fixture: reserve {mid}")
    let noChannel := openAiSdkErrorMessage (some 503) ((String.fromUTF8? (infistarNoChannelBody "gemini-4-neon")).getD "")
    let v503 ← OrbCore.RemoteDispatch.settleTransientTurnFailure store none "m-inf-503" nowIso nowSec ⟨1, "", ""⟩ (some noChannel)
    let vExit ← OrbCore.RemoteDispatch.settleTransientTurnFailure store none "m-inf-exit" nowIso nowSec ⟨1, "", ""⟩
      (some Orb.Kernel.piRpcEndedBeforeAgentEnd)
    let vCfg ← OrbCore.RemoteDispatch.settleTransientTurnFailure store none "m-inf-cfg" nowIso nowSec ⟨1, "", ""⟩
      (some "503 No configured provider account can serve model 'infistar/x' [orb:no_provider_for_model]")
    check (v503 == some ("awaiting_user", "transient_turn_retry") && vExit == some ("awaiting_user", "transient_turn_retry") &&
        vCfg.isNone)
      s!"Infistar 503 and a Pi exit before agent_end arm a retry; a configuration refusal does not: {v503} {vExit} {vCfg}"
    let vOom ← OrbCore.RemoteDispatch.settleTransientTurnFailure store none "m-inf-oom" nowIso nowSec ⟨1, "", ""⟩
      (some (OrbCore.RemoteDispatch.remoteExitError "antigravity"
        "command exited with code 137: killed by cgroup OOM limit" ""))
    let .ok oomRows ← execParamQuery store.missionsDb
      ("SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-inf-oom' " ++
       "AND prompt LIKE '%Do not run the last command again unchanged%';") #[]
      | throw (IO.userError "infistar fixture: OOM prompt query")
    check (vOom == some ("awaiting_user", "transient_turn_retry") && oomRows.drop 1 == #[#["1"]])
      s!"a turn killed for memory resumes with a prompt that forbids repeating the command: {vOom} {oomRows}"
    let .ok rows ← execParamQuery store.missionsDb
      "SELECT mission_id, reason FROM mission_continuations WHERE phase=1 ORDER BY mission_id;" #[]
      | throw (IO.userError "infistar fixture: continuations query")
    check (rows.drop 1 == #[#["m-inf-503", "transient_turn_retry:1:provider_unavailable"],
        #["m-inf-exit", "transient_turn_retry:1:harness_exited"],
        #["m-inf-oom", "transient_turn_retry:1:harness_exited"]])
      s!"durable retry continuations: {rows}"
  finally
    discard <| IO.Process.output { cmd := "rm", args := #["-rf", root] }

/-- A direct custom-provider model that leads a saved chain runs on that chain (`run` fixture). -/
private def infistarDirectRouting (store : CoreStore) (chainsRef : IO.Ref (Array RoutingChain))
    (attempts : IO.Ref (Array String)) (post : String → IO CoreHttpResponse) : IO Unit := do
  -- A direct custom-provider model that leads a saved chain runs on that chain, so Infistar's
  -- 503 "No available channel" fails over to the chain's Codex target. A custom model without
  -- such a chain stays a one-target route, and a known provider's model is never redirected.
  let .ok () ← upsertAIProvider store {
    id := "prov-infistar", providerType := "custom", name := "Infistar", enabled := true,
    baseUrl := "http://127.0.0.1:9", apiKey := "sk-infistar-fixture",
    customModels := #[{ id := "fail503-neon" }, { id := "lone-neon", contextLimit? := some 1048576, outputLimit? := some 65536 }]
  } | throw (IO.userError "infistar provider fixture")
  let infChain : RoutingChain := { id := "infistar-neon-fallback", name := "Infistar Neon", targets := #[
    { accountId := "prov-infistar", provider := "infistar", baseUrl := "http://127.0.0.1:9",
      apiKey := "sk-infistar-fixture", modelId := "fail503-neon", contextLimit := 1048576, outputLimit := 65536 },
    { accountId := "codex-fixture", provider := "openai", baseUrl := "http://127.0.0.1:9",
      apiKey := "k", modelId := "gpt-6.1-sol" }] }
  let codexLed : RoutingChain := { id := "codex-led", name := "Codex led", targets := #[
    { accountId := "codex-fixture", provider := "openai", baseUrl := "http://127.0.0.1:9",
      apiKey := "k", modelId := "gpt-6.1-sol" },
    { accountId := "prov-infistar", provider := "infistar", baseUrl := "http://127.0.0.1:9",
      apiKey := "sk-infistar-fixture", modelId := "lone-neon" }] }
  chainsRef.modify fun cs => (cs.push infChain).push codexLed
  let policies ← harnessModelPolicies store store.rootDir (← chainsRef.get) ""
    #["infistar/fail503-neon", "infistar-neon-fallback", "infistar/lone-neon"]
  let budget := OrbBin.HarnessProxy.limitsFor policies
  check (budget "infistar/fail503-neon" == ⟨128000, 32000⟩ &&
      budget "infistar-neon-fallback" == budget "infistar/fail503-neon" &&
      budget "infistar/lone-neon" == ⟨1048576, 65536⟩)
    "direct Infistar model uses configured caps; saved chain and first-target alias both fit smaller fallback"
  attempts.set #[]
  let infResp ← post "infistar/fail503-neon"
  check (infResp.status == 200 && (← attempts.get) == #["fail503-neon", "gpt-6.1-sol"])
    s!"direct Infistar model uses its saved chain and fails over to Codex: {infResp.status} {← attempts.get}"
  attempts.set #[]
  let loneResp ← post "infistar/lone-neon"
  check (loneResp.status == 200 && (← attempts.get) == #["lone-neon"])
    s!"a custom model that only appears later in a chain keeps its one-target route: {← attempts.get}"
  check ((OrbCore.ProxyModelRouting.customModelChain? #[codexLed] "openai" "gpt-6.1-sol" #["codex-fixture"]).isNone)
    "a known provider's model is never moved onto a chain"
  check ((OrbCore.ProxyModelRouting.customModelChain? #[infChain] "infistar" "fail503-neon" #[]).map (·.id) ==
      some "infistar-neon-fallback")
    "the chain is found by provider name when the account differs"
  chainsRef.modify fun cs => cs.filter (fun c => c.id != infChain.id && c.id != codexLed.id)
  attempts.set #[]
  let soloResp ← post "infistar/fail503-neon"
  let soloMsg := openAiSdkErrorMessage (some soloResp.status) ((String.fromUTF8? soloResp.body).getD "")
  check (soloResp.status == 503 && (← attempts.get) == #["fail503-neon"] &&
      OrbCore.RemoteDispatch.classifyTransientTurnFailureText? soloMsg == some .providerUnavailable)
    s!"without a chain, Infistar's own 503 reaches Pi and is a transient failure: {soloResp.status} {soloMsg}"
  discard <| execParamQuery store.missionsDb "DELETE FROM ai_providers WHERE id='prov-infistar';" #[]

/-- Every failure Pi recovers from (#2358) still reaches turn settlement with its typed code
    (`docs/specs/typed-errors.md`): the body or frame the proxy really sends, through
    `tagProxyErrorResponse`, the error text the OpenAI SDK makes of it, Pi's `agent_end` line, both
    Pi event parsers (Core host: `Harness.stepPiJsonLine`; node: `ClaudeControl.parsePiRpcEvent`,
    which cut the text to 1000 characters), then the classifier. Pi's process death goes through the
    driver's own `error` line. -/
def piFailurePathsEndToEnd : IO Unit := do
  let tagged := fun (status : Nat) (body : String) =>
    (String.fromUTF8? (tagProxyErrorResponse { status, body := body.toUTF8 }).body).getD ""
  let frameMessage := fun (frame : String) =>
    let json := ((frame.splitOn "data: ").getD 1 "").trimAscii.toString
    (((OrbBin.Json.parse json).toOption.getD .null).fieldOrNull "error").fieldStr? "message" |>.getD ""
  let longModel := "".pushn 'm' 1500
  let cases : Array (String × String × Option OrbCore.Spec.TransientTurnFailureReason) := #[
    ("proxy mid-stream cut", frameMessage (OrbCore.Proxy.streamCutErrorFrame false), some .streamIncomplete),
    ("proxy mid-stream idle cut", frameMessage (OrbCore.Proxy.streamCutErrorFrame true), some .idleTimeout),
    ("pre-head 504 idle timeout", openAiSdkErrorMessage (some 504) (tagged 504 "{\"error\":\"upstream_idle_timeout\"}"), some .idleTimeout),
    ("chain exhausted 502", openAiSdkErrorMessage (some 502)
      (tagged 502 (String.fromUTF8? (OrbCore.Proxy.chainExhaustedBody "server_unavailable" "all failed" #[])).get!), some .providerUnavailable),
    ("upstream 503 with no Orb code (Infistar)", openAiSdkErrorMessage (some 503)
      (tagged 503 ((String.fromUTF8? (infistarNoChannelBody "gemini-4-neon")).getD "")), some .providerUnavailable),
    ("Anthropic 529 overloaded", s!"529 {tagged 529 "{\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}"}",
      some .providerUnavailable),
    ("no provider for a long model id stays permanent after the 1000-character cut", openAiSdkErrorMessage (some 503)
      (tagged 503 (OrbCore.ProxyModelRouting.noProviderBody longModel)), none)]
  for (name, sdkMsg, expected) in cases do
    let agentEnd := renderCompact (.obj #[("type", .str "agent_end"), ("messages", .arr #[.obj #[
      ("role", .str "assistant"), ("stopReason", .str "error"), ("errorMessage", .str sdkMsg)]])])
    let coreText := ((OrbCore.Harness.stepPiJsonLine { missionId := "m-pi" } agentEnd).emittedEvents.findSome? fun
      | .TurnResult _ true msg => some msg
      | _ => none).getD ""
    let nodeText := ((OrbBin.ClaudeControl.parsePiRpcEvent agentEnd).errorMsg?).getD ""
    for (where_, text) in #[("core", coreText), ("node", nodeText)] do
      check (OrbCore.RemoteDispatch.classifyTransientTurnFailureText? text == expected)
        s!"Pi path '{name}' ({where_} parser) classifies as {repr expected}: {(text.take 160).toString}"
  -- Pi's process death: the driver's own error line (`OrbNode.PiRpc`).
  let death := renderCompact (.obj #[("type", .str "error"), ("error", .obj #[("message", .str Orb.Kernel.piRpcEndedBeforeAgentEnd)])])
  let deathCore := ((OrbCore.Harness.stepPiJsonLine { missionId := "m-pi" } death).emittedEvents.findSome? fun
    | .TurnResult _ true msg => some msg
    | _ => none).getD ""
  let deathNode := ((OrbBin.ClaudeControl.parsePiRpcEvent death).errorMsg?).getD ""
  check (OrbCore.RemoteDispatch.classifyTransientTurnFailureText? deathCore == some .harnessExited &&
      OrbCore.RemoteDispatch.classifyTransientTurnFailureText? deathNode == some .harnessExited)
    s!"Pi process death is harness_exited on both parsers: {deathCore} | {deathNode}"

/-- The fault upstream (`docs/specs/fault-upstream.md`): off without a key, refuses a wrong key,
    and each model id behaves as documented on every protocol. -/
def faultUpstreamFixture : IO Unit := do
  let key := "fault-fixture-key"
  let mkReq : String → String → Bool → String → IO LeanSys.Http.HttpRequest := fun path model stream auth => do
    let body := renderCompact (.obj #[("model", .str model), ("stream", .bool stream), ("messages", .arr #[])])
    let raw := s!"POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {auth}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok req := parseRequest raw.toUTF8 none
      | throw (IO.userError "fault fixture: request parse failed")
    pure req
  let drain : CoreHttpResponse → IO (String × Bool) := fun r => do
    match r.bodyStream? with
    | none => pure ((String.fromUTF8? r.body).getD "", true)
    | some pump =>
      let acc ← IO.mkRef ""
      let complete ← pump fun piece => do acc.modify (· ++ (String.fromUTF8? piece).getD ""); pure true
      pure (← acc.get, complete)
  let r0 ← mkReq "/__fault/v1/chat/completions" "fault-ok" false key
  check ((← handleFaultUpstream? "" r0 "/__fault/v1/chat/completions").isNone) "fault upstream is off without a key"
  let some wrong ← handleFaultUpstream? key (← mkReq "/__fault/v1/chat/completions" "fault-ok" false "nope") "/__fault/v1/chat/completions"
    | throw (IO.userError "fault fixture: no reply")
  check (wrong.status == 401) s!"fault upstream refuses a wrong key: {wrong.status}"
  let serve : String → String → Bool → IO (Nat × String × Bool) := fun path model stream => do
    let some r ← handleFaultUpstream? key (← mkReq path model stream key) path
      | throw (IO.userError s!"fault fixture: no reply for {model}")
    let (text, complete) ← drain r
    pure (r.status, text, complete)
  for (path, done) in #[("/__fault/v1/chat/completions", "[DONE]"), ("/__fault/v1/messages", "message_stop"),
      ("/__fault/v1/responses", "response.completed")] do
    let (st, text, complete) ← serve path "fault/fault-ok" true
    check (st == 200 && complete && (text.splitOn OrbCore.FaultUpstream.replyText).length > 1 && (text.splitOn done).length > 1)
      s!"fault-ok streams a finished reply on {path}: {st} {complete}"
    let (cst, ctext, ccomplete) ← serve path "fault-cut" true
    check (cst == 200 && !ccomplete && (ctext.splitOn done).length == 1)
      s!"fault-cut ends {path} without a finish: {cst} {ccomplete}"
    let (bst, btext, _) ← serve path "fault-ok" false
    check (bst == 200 && (OrbBin.Json.parse btext).isOk) s!"fault-ok answers {path} unstreamed: {bst}"
  let chat := "/__fault/v1/chat/completions"
  let (s503, b503, _) ← serve chat "fault-503" false
  check (s503 == 503 && OrbCore.ErrorClass.classifyText? s!"503 {b503}" == some (.transient .providerUnavailable))
    s!"fault-503 is a transient provider outage by status alone: {s503}"
  let (a1, _, _) ← serve chat "fault-503x1" false
  let (a2, _, _) ← serve chat "fault-503x1" false
  check (a1 == 503 && a2 == 200) s!"fault-503x1 fails once, then answers: {a1} {a2}"
  let t0 ← IO.monoMsNow
  let (s429, _, _) ← serve chat "fault-late429-300" false
  let (sStall, _, _) ← serve chat "fault-stall-300" false
  check (s429 == 429 && sStall == 200 && (← IO.monoMsNow) - t0 ≥ 600)
    s!"fault-late429 and fault-stall wait before answering: {s429} {sStall}"
  let (sUnknown, _, _) ← serve chat "gpt-6" false
  check (sUnknown == 404) s!"a non-fault model is refused: {sUnknown}"

/-- Actual request routing, including unknown errors and no default/name/suffix aliasing. -/
def run : IO Unit := do
  runStreaming
  faultUpstreamFixture
  piFailurePathsEndToEnd
  infistarRecoveryFixture
  runStreamingPumpContracts
  r26ProviderDisabledIsTerminal
  -- Kimi's `403 permission_denied_error` for a login without a Kimi Code plan parks the same way,
  -- and automatically returns to routing once a usage read or proxy request succeeds again.
  r26ProviderDisabledIsTerminal "shared/orb-spec/fixtures/provider-subscription-inactive.json"
  kimiSubscriptionParkAutoReactivates
  -- A spent Antigravity quota cools only that model: Opus 4.6 and Gemini stay eligible.
  let agClaude := OrbCore.ProxyModelRouting.antigravityPoolAccount "claude-opus-5-5-high"
  let agGemini := OrbCore.ProxyModelRouting.antigravityPoolAccount "gemini-4-carbon-eap"
  let agOpus46 := OrbCore.ProxyModelRouting.antigravityPoolAccount "claude-opus-4-6-thinking"
  check (agClaude != agGemini && agClaude != agOpus46) "each Antigravity model is its own pool"
  let opus55Spent : AccountCooldown := { accountId := agClaude, untilEpoch := 2000, reason := .usageLimit }
  let fallbackChain : RoutingChain := { id := "google-opus", name := "g", targets := #[
    { accountId := agClaude, provider := "antigravity", baseUrl := "", apiKey := "", modelId := "claude-opus-5-5-high" },
    { accountId := agOpus46, provider := "antigravity", baseUrl := "", apiKey := "", modelId := "claude-opus-4-6-thinking" }] }
  check ((planChain fallbackChain #[opus55Spent] 1000).eligible.size == 1) "Opus 5.5 limit leaves Opus 4.6 eligible"
  let agChain : RoutingChain := { id := "google-opus", name := "g", targets := #[
    { accountId := agClaude, provider := "antigravity", baseUrl := "", apiKey := "", modelId := "claude-opus-5-5-high" }] }
  let geminiSpent : AccountCooldown := { accountId := agGemini, untilEpoch := 2000, reason := .usageLimit }
  check ((planChain agChain #[geminiSpent] 1000).eligible.size == 1) "Gemini limit leaves Claude eligible"
  let fixtureRaw ← IO.FS.readFile "shared/orb-spec/fixtures/proxy-model-aliases.json"
  let .ok fixture := OrbBin.Json.parse fixtureRaw
    | throw (IO.userError "proxy alias reference fixture failed to parse")
  for pair in (fixture.fieldArr? "provider_prefixes").getD #[] do
    let values := pair.asArr?.getD #[]
    let providerPrefix := (values[0]?.bind JVal.asStr?).getD ""
    let provider := (values[1]?.bind JVal.asStr?).getD ""
    check (OrbCore.ProxyModelRouting.directEntry? s!"{providerPrefix}/org/model-x" "/v1/chat/completions" ==
      some (provider, "org/model-x")) s!"direct prefix {providerPrefix}"
  for c in (fixture.fieldArr? "bare_cases").getD #[] do
    let model := (c.fieldStr? "model").getD ""
    let path := (c.fieldStr? "path").getD ""
    let expected := c.fieldOrNull "expected"
    let actual := OrbCore.ProxyModelRouting.directEntry? model path
    if expected.isNull then check actual.isNone s!"unexpected bare model {model}"
    else
      let pair := expected.asArr?.getD #[]
      check (actual == some ((pair[0]?.bind JVal.asStr?).getD "", (pair[1]?.bind JVal.asStr?).getD "")) s!"bare model {model}"
  for c in (fixture.fieldArr? "stock_entries").getD #[] do
    let id := (c.fieldStr? "id").getD ""
    let some (_, _, entries) := OrbCore.ProxyModelRouting.stockChains.find? (fun (i, _, _) => i == id)
      | throw (IO.userError s!"missing stock reference {id}")
    let encoded := JVal.arr (entries.map (fun (p, m) => .arr #[.str p, .str m]))
    check (encoded == c.fieldOrNull "entries") s!"stock target order {id}"
  for (alias, expected) in #[
      ("opus-5.6", some "anthropic/claude-opus-5-6"), ("sonnet-5.6", some "anthropic/claude-sonnet-5-6"),
      ("fable-5.2", some "anthropic/claude-fable-5-2"), ("opus-5.5", some "anthropic/claude-opus-5-5"),
      ("claude-fable-5-2", some "anthropic/claude-fable-5-2"), ("gpt-6-astra", some "openai/gpt-6-astra"),
      ("anthropic/claude-fable-5-2", some "anthropic/claude-fable-5-2"),
      ("github-copilot/claude-fable-5.2", some "github-copilot/claude-fable-5.2"),
      ("builtin/smart", some "builtin/smart"), ("no-such-family", none), ("nowhere/model", none), ("", none)] do
    check (OrbCore.ProxyModelRouting.consultModel? alias == expected) s!"consult alias {alias}"
  let root := s!"/tmp/orb-proxy-routing-{← newUuidV4}"
  let .ok store ← openCoreStore root
    | throw (IO.userError "proxy routing fixture store failed")
  try
    let managedRef ← IO.mkRef ({} : ManagedFleetState)
    let chainsRef ← IO.mkRef #[
      chain "builtin/smart" "Smart (Default)" "stock-smart-model",
      chain "smart" "Custom smart" "exact-smart-model",
      chain "reviewer" "Reviewer" "review-model",
      chain "MiniMax-M3" "Scout" "scout-model",
      chain "user/review" "Friendly review display" "namespaced-review-model"]
    let cooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let seqRef ← IO.mkRef (1 : UInt64)
    let attempts ← IO.mkRef (#[] : Array String)
    let cfg : CoreConfig := {
      workingDir := root
      dashboardPassword := "proxy-routing-fixture-password"
      proxySecret := "proxy-routing-fixture-secret-0123456789"
      jwtSecret := "proxy-routing-fixture-jwt-secret-0123456789"
    }
    let app : CoreAppState := {
      cfg, store, searchIdx? := none, managedRef, chainsRef,
      proxyCooldownsRef := cooldowns, seqRef,
      proxyMockTransport? := some (fun target => do
        attempts.modify (·.push target.modelId)
        if target.modelId.startsWith "fail400-" then
          return .ok {
            status := 400
            headers := #[("content-type", "application/json")]
            body := "{\"error\":{\"message\":\"unknown provider for model k3\",\"code\":\"model_not_found\"}}".toUTF8
          }
        if target.modelId.startsWith "fail404-" then
          return .ok {
            status := 404
            headers := #[("content-type", "text/plain")]
            body := "Not Found".toUTF8
          }
        if target.modelId.startsWith "fail401-" then
          return .ok {
            status := 401
            headers := #[("content-type", "application/json")]
            body := "{\"error\":{\"type\":\"auth_unavailable\",\"message\":\"account someone@example.test: invalid_grant\"}}".toUTF8
          }
        if target.modelId.startsWith "fail503-" then
          return .ok {
            status := 503
            headers := #[("content-type", "application/json")]
            body := infistarNoChannelBody target.modelId
          }
        if target.modelId.startsWith "claude-" then
          return .ok {
            status := 503
            headers := #[("content-type", "application/json")]
            body := "{\"error\":{\"type\":\"auth_unavailable\",\"message\":\"no auth available\"}}".toUTF8
          }
        return .ok {
          status := 200
          headers := #[("content-type", "application/json")]
          body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"fixture output\"},\"finish_reason\":\"stop\"}]}".toUTF8
        })
    }
    let postAt := fun (path model : String) => do
      let body := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
      let raw := s!"POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {cfg.proxySecret}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := parseRequest raw.toUTF8 none
        | throw (IO.userError "proxy routing fixture request parse failed")
      let .ok response ← dispatchCoreRequest app req 1700001000
        | throw (IO.userError "unexpected proxy routing websocket upgrade")
      return response
    let post := postAt "/v1/chat/completions"
    let mut failures : Array String := #[]
    -- Exact id wins even when a builtin compatibility id occurs earlier.
    for (model, expected) in #[
        ("smart", "exact-smart-model"), ("builtin/smart", "stock-smart-model"),
        ("reviewer", "review-model"), ("builtin/reviewer", "review-model"),
        ("MiniMax-M3", "scout-model"), ("builtin/MiniMax-M3", "scout-model"),
        ("user/review", "namespaced-review-model"),
        ("builtin/user/review", "namespaced-review-model")] do
      attempts.set #[]
      let response ← post model
      if response.status != 200 || (← attempts.get) != #[expected] then
        failures := failures.push s!"{model}: wrong saved-chain target or status"
    -- Neither display names, arbitrary namespace suffixes, case-folding nor an
    -- unknown id may silently choose the default chain.
    for model in #["Friendly review display", "Smart (Default)", "Smart", " smart ",
        "BUILTIN/smart", "other/smart", "missing-model", "unknown\"quoted-model"] do
      attempts.set #[]
      let response ← post model
      let body := (OrbBin.Json.parseBytes response.body).toOption.getD .null
      let error := body.fieldOrNull "error"
      if response.status != 400 || error.fieldStr? "code" != some "model_not_found" ||
          (((error.fieldStr? "message").getD "").splitOn model).length ≤ 1 ||
          !(← attempts.get).isEmpty then
        failures := failures.push s!"{model}: expected named 400 before transport"
      -- Typed errors: the code also rides in the message, so a harness that prints only the
      -- message keeps it, and turn settlement calls it permanent.
      let sdkMsg := s!"400 {(error.fieldStr? "message").getD ""}"
      if !(((error.fieldStr? "message").getD "").startsWith "[orb:model_not_found] ") ||
          OrbCore.ErrorClass.classifyText? sdkMsg != some .permanent then
        failures := failures.push s!"{model}: proxy error message lacks its [orb:model_not_found] tag"
    -- Exercise every saved id and its compatibility spelling, not an allowlist
    -- containing only today's smart/reviewer incidents.
    for c in (← chainsRef.get) do
      for requested in #[c.id, s!"builtin/{c.id}"] do
        let expected := if let some exactChain := (← chainsRef.get).find? (fun x => x.id == requested) then
            exactChain.targets[0]!.modelId
          else c.targets[0]!.modelId
        attempts.set #[]
        let response ← post requested
        if response.status != 200 || (← attempts.get) != #[expected] then
          failures := failures.push s!"configured alias {requested}: not resolved"
    if !failures.isEmpty then
      throw (IO.userError (String.intercalate "\n" failures.toList))
    -- No silent substitution: a model owned by a provider whose login is dead
    -- surfaces that provider's error. It never reaches the smart chain's model.
    let .ok () ← upsertAIProvider store { id := "anth-fixture", providerType := "anthropic", name := "Anthropic fixture", apiKey := "fixture-only" }
      | throw (IO.userError "anthropic fixture provider failed")
    for (path, model, bare) in #[
        ("/v1/messages", "claude-fable-5-2", "claude-fable-5-2"),
        ("/v1/messages", "claude-sonnet-5-5", "claude-sonnet-5-5"),
        ("/v1/chat/completions", "claude-fable-5-2", "claude-fable-5-2"),
        ("/v1/chat/completions", "anthropic/claude-fable-5-2", "claude-fable-5-2")] do
      attempts.set #[]
      let response ← postAt path model
      let text := (String.fromUTF8? response.body).getD ""
      let hdr := fun (k : String) => ((response.extraHdrs.find? (fun h => h.1 == k)).map (·.2)).getD ""
      check (response.status == 503 && (text.splitOn "auth_unavailable").length == 2)
        s!"{model} on {path}: upstream error must be relayed, got {response.status} {text}"
      check ((← attempts.get) == #[bare]) s!"{model} on {path}: served by another model {← attempts.get}"
      check (hdr "X-Orb-Requested-Model" == model && hdr "X-Orb-Effective-Model" == bare && hdr "X-Orb-Route" == "direct")
        s!"{model}: requested/effective headers"
    let .ok recorded ← execParamQuery store.missionsDb
        "SELECT COUNT(*), COALESCE(SUM(CASE WHEN model IN ('claude-fable-5-2','claude-sonnet-5-5') THEN 1 ELSE 0 END),0) FROM proxy_outcomes WHERE chain_id='direct';" #[]
      | throw (IO.userError "proxy_outcomes query failed")
    check (recorded[1]? == some #["4", "4"]) s!"direct outcomes must record the unchanged effective model: {recorded}"
    let .ok chainRows ← execParamQuery store.missionsDb
        "SELECT COUNT(*) FROM proxy_outcomes WHERE requested_model='reviewer' AND chain_id='reviewer' AND model='review-model' AND status='ok';" #[]
      | throw (IO.userError "proxy_outcomes chain query failed")
    check ((((chainRows[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0) "chain alias outcome records requested and effective model"
    -- Fallback Chains contract: every row decodes as the clients' `ModelChain`.
    let .ok authAdmin ← createUserRecord store "routing-admin" "fixture-password" "admin" none none "2026-11-16T00:00:00Z"
      | throw (IO.userError "routing admin fixture")
    let jwt := mintSessionTokenV2 cfg.jwtSecret authAdmin.id authAdmin.role authAdmin.sessionEpoch (1700001000 + 3600)
    let api := fun (method path body : String) => do
      let raw := s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := parseRequest raw.toUTF8 none
        | throw (IO.userError "chain contract request parse failed")
      let .ok response ← dispatchCoreRequest app req 1700001000
        | throw (IO.userError "chain contract unexpected upgrade")
      return (response.status, (OrbBin.Json.parseBytes response.body).toOption.getD .null)
    let .ok contract := OrbBin.Json.parse (← IO.FS.readFile "shared/orb-spec/fixtures/model-chains-response.json")
      | throw (IO.userError "model-chains-response fixture failed to parse")
    let typeOf := fun (v : JVal) => match v with
      | .str _ => "string" | .bool _ => "boolean" | .arr _ => "array" | .num _ => "number" | .obj _ => "object" | .null => "null"
    let conforms := fun (row : JVal) =>
      ((contract.fieldOrNull "required").asObj?.getD #[]).all (fun (k, t) => (row.field? k).map typeOf == t.asStr?) &&
      ((row.fieldArr? "entries").getD #[]).all (fun e =>
        ((contract.fieldOrNull "entry_required").asObj?.getD #[]).all (fun (k, t) => (e.field? k).map typeOf == t.asStr?)) &&
      ((contract.fieldArr? "forbidden").getD #[]).all (fun k => !((renderCompact row).splitOn s!"\"{k.asStr?.getD "?"}\"").length > 1)
    let (createSt, created) ← api "POST" "/api/model-routing/chains"
      "{\"id\":\"contract\",\"name\":\"Contract\",\"entries\":[{\"provider_id\":\"zai\",\"model_id\":\"glm-5.3\",\"api_key\":\"sk-inline-secret\"}]}"
    check (createSt == 201 && conforms created) s!"create returns the chain row: {createSt} {renderCompact created}"
    let (listSt, listed) ← api "GET" "/api/model-routing/chains" ""
    let rows := listed.asArr?.getD #[]
    check (listSt == 200 && rows.size ≥ 5 && rows.all conforms) s!"chain list rows must match the client type: {renderCompact listed}"
    check ((rows.filter (fun r => r.fieldBool? "is_default" == some true)).map (·.fieldStr? "id") == #[some "builtin/smart"])
      "exactly the stock default chain is default before anyone chooses one"
    -- Built-in ids contain a slash; the desktop saves them as `builtin%2Fsmart` and a proxy may
    -- decode that before Core sees it. Both spellings update the same row and create no stray chain.
    for target in #["/api/model-routing/chains/builtin/smart", "/api/model-routing/chains/builtin%2Fsmart"] do
      let (bSt, bRow) ← api "PUT" target "{\"strip_thinking\":false}"
      check (bSt == 200 && conforms bRow && bRow.fieldStr? "id" == some "builtin/smart" &&
        bRow.fieldBool? "is_default" == some true && ((bRow.fieldArr? "entries").getD #[]).size ≥ 1)
        s!"a built-in chain is saved under its own id via {target}: {bSt} {renderCompact bRow}"
    let (_, afterBuiltin) ← api "GET" "/api/model-routing/chains" ""
    check ((afterBuiltin.asArr?.getD #[]).all (fun r =>
        r.fieldStr? "id" != some "smart" && r.fieldStr? "id" != some "builtin%2Fsmart") &&
      (afterBuiltin.asArr?.getD #[]).size == rows.size)
      "saving a built-in chain creates no stray chain"
    -- Saved entries use one spelling per provider: a custom provider by the slug of its name,
    -- a built-in type in lower case; unknown ids are kept.
    let .ok () ← upsertAIProvider store {
      id := "prov-canon-1", providerType := "custom", name := "Surplus Intelligence",
      enabled := true, apiKey := "sk-canon-fixture"
    } | throw (IO.userError "canonical provider fixture")
    let (canonSt, canon) ← api "POST" "/api/model-routing/chains"
      "{\"id\":\"canon\",\"name\":\"Canon\",\"entries\":[{\"provider_id\":\"custom:prov-canon-1\",\"model_id\":\"m1\"},{\"provider_id\":\"prov-canon-1\",\"model_id\":\"m2\"},{\"provider_id\":\"Surplus-Intelligence\",\"model_id\":\"m3\"},{\"provider_id\":\"no-such-provider\",\"model_id\":\"m4\"}]}"
    check (canonSt == 201 && ((canon.fieldArr? "entries").getD #[]).map (·.fieldStr? "provider_id") ==
        #[some "surplusintelligence", some "surplusintelligence", some "surplusintelligence", some "no-such-provider"])
      s!"saved entries carry the canonical provider id: {canonSt} {renderCompact canon}"
    discard <| api "DELETE" "/api/model-routing/chains/canon" ""
    discard <| execParamQuery store.missionsDb "DELETE FROM ai_providers WHERE id='prov-canon-1';" #[]
    -- The desktop's "set default" sends only `is_default`; entries and name survive.
    let (putSt, updated) ← api "PUT" "/api/model-routing/chains/contract" "{\"is_default\":true}"
    check (putSt == 200 && conforms updated && updated.fieldBool? "is_default" == some true &&
      updated.fieldStr? "name" == some "Contract" && ((updated.fieldArr? "entries").getD #[]).size == 1)
      s!"partial update must keep entries and name: {putSt} {renderCompact updated}"
    let (_, relisted) ← api "GET" "/api/model-routing/chains" ""
    check (((relisted.asArr?.getD #[]).filter (fun r => r.fieldBool? "is_default" == some true)).map (·.fieldStr? "id") == #[some "contract"])
      "setting a default leaves exactly one default chain"
    let (getSt, got) ← api "GET" "/api/model-routing/chains/contract" ""
    let (missSt, _) ← api "GET" "/api/model-routing/chains/absent-chain" ""
    let (delBuiltinSt, _) ← api "DELETE" "/api/model-routing/chains/builtin/smart" ""
    let (delSt, _) ← api "DELETE" "/api/model-routing/chains/contract" ""
    let (delAgainSt, _) ← api "DELETE" "/api/model-routing/chains/contract" ""
    let (emptySt, _) ← api "POST" "/api/model-routing/chains" "{\"id\":\"empty\",\"entries\":[]}"
    let (unknownSt, _) ← api "GET" "/api/model-routing/no-such-route" ""
    check (getSt == 200 && conforms got && missSt == 404 && delBuiltinSt != 200 && delSt == 200 && delAgainSt == 404 &&
      emptySt == 400 && unknownSt == 404)
      s!"chain get/delete/create must not fabricate success: get={getSt} miss={missSt} builtin={delBuiltinSt} del={delSt} again={delAgainSt} empty={emptySt} unknown={unknownSt}"
    -- A client can only echo provider + model: saving must not erase a stored inline
    -- setting for an entry it kept, and must drop the entries it removed.
    check (OrbCore.ProxyModelRouting.keepStoredEntrySettings
        "[{\"provider_id\":\"b\",\"model_id\":\"m2\"},{\"provider_id\":\"a\",\"model_id\":\"m1\"}]"
        "[{\"provider_id\":\"a\",\"model_id\":\"m1\",\"base_url\":\"http://h\"},{\"provider_id\":\"c\",\"model_id\":\"m3\"}]"
      == "[{\"provider_id\":\"b\",\"model_id\":\"m2\"},{\"provider_id\":\"a\",\"model_id\":\"m1\",\"base_url\":\"http://h\"}]")
      "saving a chain keeps stored entry settings"
    check (OrbCore.ProxyModelRouting.directEntry? "my_spark_42/org/model-x" "/v1/chat/completions"
      #[("my_spark_42", "org/model-x")] == some ("my_spark_42", "org/model-x")) "advertised custom namespace"
    check ((OrbCore.ProxyModelRouting.directEntry? "my_spark_42/typo" "/v1/chat/completions"
      #[("my_spark_42", "org/model-x")]).isNone) "unadvertised custom model"
    -- Fresh stores carry the four stock chain ids, without guessing
    -- targets for arbitrary reviewer/scout aliases.
    let stock ← loadRoutingChainsFromStore store root
    for id in #["builtin/smart", "builtin/cheap", "builtin/fast", "builtin/assistant"] do
      check (stock.any (fun c => c.id == id)) s!"missing stock chain {id}"
    -- The Antigravity-only chains were retired; a deleted one must not come back.
    for id in #["google-opus", "google-sonnet"] do
      check (!stock.any (fun c => c.id == id)) s!"retired stock chain {id} is back"
    chainsRef.set stock
    -- A chain saved behind the running snapshot (import, another process) is found
    -- in the store before its name is refused.
    let .ok _ ← execParamQuery store.missionsDb
        "INSERT INTO model_routing_chains(id,name,models_json,updated_at) VALUES('late-reviewer','Late','[{\"provider_id\":\"zai\",\"model_id\":\"glm-5.3\"}]','t0');" #[]
      | throw (IO.userError "late chain insert failed")
    attempts.set #[]
    let late ← post "late-reviewer"
    check (late.status == 200 && !(← attempts.get).isEmpty) s!"a chain saved behind the snapshot is served, got {late.status}"
    -- A target that cannot serve the request (unknown model, wrong endpoint, dead login)
    -- hands over to the next target of the SAME chain; nothing has reached the client yet.
    let multi := fun (id : String) (models : Array String) =>
      { chain id id "" with targets := models.map fun m => (chain s!"{id}-{m}" id m).targets[0]! }
    chainsRef.modify fun cs => ((cs.push (multi "fo-recover" #["fail400-a", "fail404-b", "good-c"])).push
      (multi "fo-dead" #["fail400-a", "fail404-b", "fail401-c"])).push (multi "fo-single" #["fail400-a"])
    attempts.set #[]
    let recovered ← post "fo-recover"
    check (recovered.status == 200 && (← attempts.get) == #["fail400-a", "fail404-b", "good-c"])
      s!"a chain fails over past unservable targets: {recovered.status} {← attempts.get}"
    attempts.set #[]
    let dead ← post "fo-dead"
    let deadText := (String.fromUTF8? dead.body).getD ""
    check (dead.status == 502 && (← attempts.get).size == 3 &&
        (deadText.splitOn ("\"targets\":[{\"provider\":\"openai\",\"model\":\"fail400-a\",\"status\":400,\"code\":\"model_not_found\"}," ++
          "{\"provider\":\"openai\",\"model\":\"fail404-b\",\"status\":404,\"code\":\"\"}," ++
          "{\"provider\":\"openai\",\"model\":\"fail401-c\",\"status\":401,\"code\":\"auth_unavailable\"}]")).length == 2)
      s!"an exhausted chain lists each target's failure: {dead.status} {deadText}"
    check ((deadText.splitOn "example.test").length == 1) "upstream messages are not relayed in the failure list"
    -- The refused login is recorded for that upstream account only, and an account
    -- that serves a request is cleared.
    let evidence := fun (key : String) => do
      let .ok rows ← execParamQuery store.missionsDb "SELECT code FROM provider_auth_health WHERE account_key=?1;" #[key]
        | throw (IO.userError "auth health query failed")
      return (rows[1]?.bind (·[0]?))
    check ((← evidence "fo-dead-fail401-c") == some "auth_unavailable" && (← evidence "fo-dead-fail400-a").isNone)
      s!"a refused login is recorded for its account: {← evidence "fo-dead-fail401-c"}"
    discard <| execParamQuery store.missionsDb "INSERT INTO provider_auth_health(account_key,code,observed_at) VALUES('fo-recover-good-c','auth_unavailable','t0');" #[]
    discard <| post "fo-recover"
    check ((← evidence "fo-recover-good-c").isNone) "an account that served a request is no longer marked refused"
    attempts.set #[]
    let single ← post "fo-single"
    check (single.status == 400 && (((String.fromUTF8? single.body).getD "").splitOn "unknown provider for model k3").length == 2)
      s!"a single target keeps the upstream's own answer: {single.status}"

    -- Request each provider adapter sends, as the Rust proxy built it (base URL with its
    -- API version + /chat/completions, JSON content type, bearer key, only `model` rewritten).
    let sent := fun (provider base model : String) =>
      let target := { (chain "a" "a" model).targets[0]! with provider := provider, baseUrl := base, apiKey := "k" }
      let (tls, host, _, path, hdrs, body) := upstreamRequest target
        "/v1/chat/completions" #[] "{\"model\":\"chain-name\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}".toUTF8
      (s!"{if tls then "https" else "http"}://{host}{path}", hdrs, (OrbBin.Json.parse ((String.fromUTF8? body).getD "")).toOption.getD .null)
    for (provider, model, url) in #[
        ("minimax", "MiniMax-M3", "https://api.minimax.io/v1/chat/completions"),
        ("zai", "glm-5.3", "https://api.z.ai/api/coding/paas/v4/chat/completions"),
        ("kimi", "kimi-k3", "https://api.kimi.com/coding/v1/chat/completions"),
        ("cerebras", "zai-glm-4.7", "https://api.cerebras.ai/v1/chat/completions"),
        ("openai", "gpt-6-astra", "https://api.openai.com/v1/chat/completions"),
        ("xai", "grok-4.6", "https://api.x.ai/v1/chat/completions"),
        ("muse", "muse-spark-1.3", "https://api.meta.ai/v1/chat/completions"),
        ("groq", "m", "https://api.groq.com/openai/v1/chat/completions"),
        ("infistar", "gemini-4-neon", "https://infistar.ai/v1/chat/completions"),
        ("google", "gemini-4-argon", "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")] do
      let (gotUrl, hdrs, body) := sent provider (defaultProviderBaseUrl provider) model
      check (gotUrl == url) s!"{provider} upstream URL: {gotUrl}"
      check (hdrs.contains ("Content-Type", "application/json") && hdrs.contains ("Authorization", "Bearer k")) s!"{provider} headers"
      check (body.fieldStr? "model" == some model && ((body.fieldArr? "messages").getD #[]).size == 1) s!"{provider} body keeps messages, names its model"
      check (hdrs.any (fun h => h.1 == "User-Agent") == (provider == "kimi") &&
          ((body.field? "temperature").isSome == (provider == "kimi"))) s!"{provider}: only Kimi's own endpoint gets its CLI agent and temperature"
    check ((sent "custom:lab" "https://llm.example/v1" "m").1 == "https://llm.example/v1/chat/completions") "custom base ending in /v1"
    verifyInfistarPresetAndMigration
    check ((sent "kimi" "http://127.0.0.1:8317" "kimi-k3").1 == "http://127.0.0.1/v1/chat/completions") "CLIProxy base without a version"
    check (((sent "zai" (defaultProviderBaseUrl "zai") "glm-5.3[1m]").2.2.fieldStr? "model") == some "glm-5.3") "z.ai has no [1m] suffix"
    -- strip_thinking injects `"reasoning_effort":"none"` on /v1/chat/completions unless caller specified it.
    let stripSample := "{\"model\":\"ethereumfoundation/deepseek-v4.1-flash\",\"messages\":[]}".toUTF8
    let stripApplied := applyStripThinkingToChatBody true "/v1/chat/completions" stripSample
    let stripJv := (String.fromUTF8? stripApplied).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD .null
    check (stripJv.fieldStr? "reasoning_effort" == some "none") "strip_thinking injects reasoning_effort=none on chat/completions"
    let explicitEff := "{\"model\":\"ethereumfoundation/deepseek-v4.1-flash\",\"reasoning_effort\":\"high\"}".toUTF8
    let keepApplied := applyStripThinkingToChatBody true "/v1/chat/completions" explicitEff
    let keepJv := (String.fromUTF8? keepApplied).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD .null
    check (keepJv.fieldStr? "reasoning_effort" == some "high") "strip_thinking preserves explicit reasoning_effort"
    check (applyStripThinkingToChatBody false "/v1/chat/completions" stripSample == stripSample) "strip_thinking=false leaves payload untouched"
    check (applyStripThinkingToChatBody true "/v1/messages" stripSample == stripSample) "strip_thinking does not alter /v1/messages"
    -- Compaction guards inject `tool_choice="none"` (when tools present) and `reasoning_effort="none"` on OpenCode compaction prompts.
    let compactInit := ("{\"model\":\"obliterated\",\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"bash\"}}]," ++
      "\"messages\":[{\"role\":\"user\",\"content\":\"You MUST summarize the conversation above into a structured summary.\\n\\nDo not continue the task or call tools.\"}]}").toUTF8
    let compactInitOut := applyCompactionGuardsToChatBody "/v1/chat/completions" compactInit
    let compactInitJv := (String.fromUTF8? compactInitOut).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD .null
    check (compactInitJv.fieldStr? "reasoning_effort" == some "none" && compactInitJv.fieldStr? "tool_choice" == some "none")
      "compaction guard injects reasoning_effort=none and tool_choice=none on initial prompt"
    let compactRetry := ("{\"model\":\"obliterated\",\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"bash\"}}]," ++
      "\"messages\":[{\"role\":\"user\",\"content\":\"The previous response did not fill in the required summary template. Do not call tools.\"}]}").toUTF8
    let compactRetryOut := applyCompactionGuardsToChatBody "/v1/chat/completions" compactRetry
    let compactRetryJv := (String.fromUTF8? compactRetryOut).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD .null
    check (compactRetryJv.fieldStr? "reasoning_effort" == some "none" && compactRetryJv.fieldStr? "tool_choice" == some "none")
      "compaction guard injects reasoning_effort=none and tool_choice=none on retry prompt"
    verifyMiniMaxCompaction compactInitOut compactRetryOut stripApplied explicitEff
    let compactExplicit := ("{\"model\":\"obliterated\",\"reasoning_effort\":\"low\",\"tool_choice\":\"auto\",\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"bash\"}}]," ++
      "\"messages\":[{\"role\":\"user\",\"content\":\"You MUST summarize the conversation above into a structured summary.\\n\\nDo not continue the task or call tools.\"}]}").toUTF8
    let compactExplicitOut := applyCompactionGuardsToChatBody "/v1/chat/completions" compactExplicit
    let compactExplicitJv := (String.fromUTF8? compactExplicitOut).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD .null
    check (compactExplicitJv.fieldStr? "reasoning_effort" == some "low" && compactExplicitJv.fieldStr? "tool_choice" == some "auto")
      "compaction guard preserves explicit reasoning_effort and tool_choice"
    let normalChat := "{\"model\":\"obliterated\",\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"bash\"}}],\"messages\":[{\"role\":\"user\",\"content\":\"hello\"}]}".toUTF8
    check (applyCompactionGuardsToChatBody "/v1/chat/completions" normalChat == normalChat)
      "compaction guard leaves normal chat turns untouched"
    check (applyCompactionGuardsToChatBody "/v1/messages" compactInit == compactInit)
      "compaction guard does not alter /v1/messages"
    -- GET /v1/models enrichment adds routing chains + enabled custom models with context_limit/output_limit.
    let sampleModelsUpstream := "{\"object\":\"list\",\"data\":[{\"id\":\"claude-sonnet-4-6\",\"object\":\"model\",\"owned_by\":\"anthropic\"}]}".toUTF8
    let efProv : AIProviderRecord := {
      id := "ef-1", providerType := "custom", name := "Ethereum Foundation", enabled := true,
      customModels := #[{ id := "glm-5.3-flash-uncensored", name? := some "EF GLM 5.3 Flash Uncensored",
                          contextLimit? := some 1048576, outputLimit? := some 32768 }]
    }
    let oblitChain : RoutingChain := {
      id := "obliterated", name := "Obliterated",
      targets := #[{ accountId := "ef-1", provider := "ethereumfoundation", baseUrl := "https://inference.ethereum.foundation/v1",
                     apiKey := "fixture-only", modelId := "glm-5.3-flash-uncensored", contextLimit := 1048576, outputLimit := 32768 }]
    }
    let enrichedModels := enrichProxyModelsResponse #[oblitChain] #[efProv] sampleModelsUpstream
    let enrichedJv := (String.fromUTF8? enrichedModels).bind (fun s => (OrbBin.Json.parse s).toOption) |>.getD .null
    let enrichedData := (enrichedJv.fieldArr? "data").getD #[]
    let findModel (mid : String) : Option JVal := enrichedData.find? (fun m => m.fieldStr? "id" == some mid)
    check (findModel "claude-sonnet-4-6" |>.isSome) "enriched /v1/models preserves upstream entries"
    check ((findModel "obliterated").bind (·.fieldNat? "context_limit") == some 1048576 &&
           (findModel "obliterated").bind (·.fieldNat? "output_limit") == some 32768)
      "enriched /v1/models exposes obliterated chain with 1M context_limit and 32768 output_limit"
    check ((findModel "glm-5.3-flash-uncensored").bind (·.fieldNat? "context_limit") == some 1048576 &&
           (findModel "glm-5.3-flash-uncensored").bind (·.fieldNat? "output_limit") == some 32768)
      "enriched /v1/models exposes enabled custom provider models with limits"
    for (provider, entry, upstream) in #[("kimi", "k3", "kimi-k3"), ("kimi", "kimi-for-coding", "kimi-k3"),
        ("kimi", "kimi-for-coding-highspeed", "kimi-k2.7-code-highspeed"), ("kimi", "kimi-k3.1-pro", "kimi-k3.1-pro"),
        ("xai", "grok-4.6-latest", "grok-4.6"), ("minimax", "MiniMax-M3", "MiniMax-M3")] do
      check (OrbCore.ProxyModelRouting.cliProxyModelId provider entry == upstream) s!"CLIProxy model id for {provider}/{entry}"
    for c in stock do
      let bare := if c.id.startsWith "builtin/" then (c.id.drop 8).toString else c.id
      for alias in #[c.id, bare, s!"builtin/{bare}"] do
        attempts.set #[]
        let response ← post alias
        check (response.status == 200 && !(← attempts.get).isEmpty) s!"stock alias {alias}"

    infistarDirectRouting store chainsRef attempts post

    -- Cooling-chain & unconfigured-chain mission turn termination (`wip/h-cooling-chain-ends-turn`):
    -- When a mission-bound proxy request hits a chain with no eligible target and the soonest
    -- cooling target is > 60s away (or no target is configured at all, 503 `skipped_configuration`),
    -- Core immediately emits one mission `error` event (naming the chain and return time, with
    -- zero account identifiers), stops the running turn via the same entry point user Stop uses,
    -- and leaves the mission in a state (`interrupted`, `terminal_reason = "remote_quota"` or
    -- `"remote_configuration"`) from which a follow-up message starts a new turn.
    let nowT : UInt64 := 1700001000
    let nowIso := formatEpochIso8601Utc nowT
    let coolChain : RoutingChain := {
      id := "cool-test", name := "Cool Test",
      targets := #[{
        accountId := "acct-secret-alice@example.test",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "gpt-6-astra"
      }]
    }
    let emptyChain : RoutingChain := {
      id := "empty-test", name := "Empty Test",
      targets := #[]
    }
    let sideCoolChain : RoutingChain := {
      id := "side-cool-test", name := "Side Cool Test",
      targets := #[{
        accountId := "acct-secret-alice@example.test",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "gpt-6-astra"
      }]
    }
    chainsRef.modify fun cs => ((cs.push coolChain).push emptyChain).push sideCoolChain
    let seedRunningMissionWithModel := fun (mid ownerUid modelOverride : String) => do
      let .ok _ ← execParamQuery store.missionsDb
        ("INSERT INTO missions(id,title,status,backend,model_override,working_directory,owner_user_id,run_generation,state_revision,created_at,updated_at) " ++
         "VALUES(?1,?2,'active','opencode',?3,?4,?5,1,1,?6,?6);")
        #[mid, s!"Mission {mid}", modelOverride, root, ownerUid, nowIso]
        | throw (IO.userError s!"seed mission {mid} failed")
      let .ok _ ← execParamQuery store.missionsDb
        ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at) " ++
         "VALUES(?1,?2,1,'running','','',?3);")
        #[s!"run-{mid}-1", mid, nowIso]
        | throw (IO.userError s!"seed mission_run {mid} failed")
      let .ok mpt ← mintMissionProxyToken store mid ownerUid (nowT + 3600)
        | throw (IO.userError s!"mint proxy token {mid} failed")
      return mpt
    let seedRunningMission := fun (mid ownerUid : String) =>
      seedRunningMissionWithModel mid ownerUid "cool-test"
    let postBoundWithHeader := fun (bearer model : String) (execKey? : Option String) => do
      let body := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
      let execHdr := match execKey? with
        | some k => s!"X-Sandboxed-Execution-Key: {k}\r\n"
        | none => ""
      let raw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bearer}\r\n{execHdr}Content-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := parseRequest raw.toUTF8 none
        | throw (IO.userError "proxy bound request parse failed")
      let .ok response ← dispatchCoreRequest app req nowT
        | throw (IO.userError "unexpected proxy bound websocket upgrade")
      return response
    let postBound := fun (bearer model : String) =>
      postBoundWithHeader bearer model none
    let readMissionState := fun (mid : String) => do
      let .ok mRows ← execParamQuery store.missionsDb
        "SELECT status, COALESCE(terminal_reason,''), COALESCE(run_generation,1) FROM missions WHERE id=?1;" #[mid]
        | throw (IO.userError "mission state query failed")
      let st := (mRows[1]?.bind (·[0]?)).getD ""
      let tr := (mRows[1]?.bind (·[1]?)).getD ""
      let gen := ((mRows[1]?.bind (·[2]?)).bind String.toNat?).getD 0
      let .ok rRows ← execParamQuery store.missionsDb
        "SELECT COUNT(*) FROM mission_runs WHERE mission_id=?1 AND execution_state NOT IN ('terminal','completed','failed','aborted');" #[mid]
        | throw (IO.userError "mission live runs query failed")
      let liveRuns := ((rRows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
      let .ok eRows ← execParamQuery store.missionsDb
        "SELECT payload FROM mission_events WHERE mission_id=?1 AND event_type='error' ORDER BY seq ASC;" #[mid]
        | throw (IO.userError "mission error events query failed")
      let errs := (eRows.drop 1).map (fun r => (r[0]?).getD "")
      return (st, tr, gen, liveRuns, errs)

    let tok1 ← seedRunningMission "m-cool-2400" ""
    let _tokOther ← seedRunningMission "m-other-member" "user-other"
    -- (i) All-cooling chain, 2400 seconds left: mission gets one `error` event, turn is no longer
    -- running, status='interrupted' and terminal_reason='remote_quota', no account identifier in text.
    cooldowns.set #[{
      accountId := "acct-secret-alice@example.test",
      untilEpoch := nowT + 2400,
      reason := .usageLimit,
      label := "acct-secret-alice@example.test"
    }]
    let r2400 ← postBound tok1 "cool-test"
    check (r2400.status == 429) s!"2400s cooling proxy status: {r2400.status}"
    let (st1, tr1, gen1, live1, errs1) ← readMissionState "m-cool-2400"
    check (errs1.size == 1 && live1 == 0 && st1 == "interrupted" && tr1 == "remote_quota" && gen1 == 2)
      s!"(i) 2400s cooling chain must emit 1 error event and stop turn with interrupted/remote_quota: errs={errs1.size} live={live1} status={st1} reason={tr1} gen={gen1}"
    let errText1 := errs1[0]?.getD ""
    check ((errText1.splitOn "cool-test").length > 1 &&
           ((errText1.splitOn "2400").length > 1 || (errText1.splitOn "40m").length > 1 || (errText1.splitOn (formatEpochIso8601Utc (nowT + 2400))).length > 1) &&
           (errText1.splitOn "acct-secret").length == 1 &&
           (errText1.splitOn "alice@example.test").length == 1 &&
           (errText1.splitOn "sk-super-secret").length == 1)
      s!"(i) error event must name chain and return time without account identifiers: {errText1}"

    -- (ii) Same turn, second request: still one event and no second cancel/generation bump.
    let r2400Again ← postBound tok1 "cool-test"
    check (r2400Again.status == 429) s!"second 2400s cooling status: {r2400Again.status}"
    let (st2, tr2, gen2, live2, errs2) ← readMissionState "m-cool-2400"
    check (errs2.size == 1 && live2 == 0 && st2 == "interrupted" && tr2 == "remote_quota" && gen2 == 2)
      s!"(ii) second request from same stopped turn must not add a second event or cancel: errs={errs2.size} gen={gen2}"

    -- (v) Another member's mission is untouched.
    let (stOther, trOther, genOther, liveOther, errsOther) ← readMissionState "m-other-member"
    check (stOther == "active" && trOther == "" && genOther == 1 && liveOther == 1 && errsOther.isEmpty)
      s!"(v) another member's mission must remain untouched: status={stOther} reason={trOther} gen={genOther} live={liveOther} errs={errsOther.size}"

    -- (iii) 30 seconds left: no event, mission still running.
    let tokShort ← seedRunningMission "m-cool-30" ""
    cooldowns.set #[{
      accountId := "acct-secret-alice@example.test",
      untilEpoch := nowT + 30,
      reason := .rateLimit,
      label := ""
    }]
    let r30 ← postBound tokShort "cool-test"
    check (r30.status == 429) s!"30s cooling proxy status: {r30.status}"
    let (st30, tr30, gen30, live30, errs30) ← readMissionState "m-cool-30"
    check (errs30.isEmpty && live30 == 1 && st30 == "active" && tr30 == "" && gen30 == 1)
      s!"(iii) <=60s wait must leave mission running with no error event: errs={errs30.size} live={live30} status={st30}"

    -- (iv) Unbound caller: reply bytes unchanged, no event anywhere.
    cooldowns.set #[{
      accountId := "acct-secret-alice@example.test",
      untilEpoch := nowT + 2400,
      reason := .rateLimit,
      label := ""
    }]
    let .ok evBeforeRows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM mission_events;" #[]
      | throw (IO.userError "count mission_events before unbound failed")
    let evBefore := ((evBeforeRows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
    let rUnbound ← post "cool-test"
    let expectedUnbound := cooldownReply "cool-test" 2400
    let .ok evAfterRows ← execParamQuery store.missionsDb "SELECT COUNT(*) FROM mission_events;" #[]
      | throw (IO.userError "count mission_events after unbound failed")
    let evAfter := ((evAfterRows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
    check (rUnbound.status == expectedUnbound.status &&
           String.fromUTF8? rUnbound.body == some expectedUnbound.body &&
           evAfter == evBefore)
      s!"(iv) unbound caller reply bytes and event count must be unchanged: status={rUnbound.status} evBefore={evBefore} evAfter={evAfter}"

    -- 503 `skipped_configuration` (nothing eligible, nothing cooling) on a mission-bound request:
    -- gets the same treatment with an error event saying the chain has no configured target.
    cooldowns.set #[]
    let tokEmpty ← seedRunningMissionWithModel "m-empty-chain" "" "empty-test"
    let rEmpty ← postBound tokEmpty "empty-test"
    check (rEmpty.status == 503) s!"empty chain status: {rEmpty.status}"
    let (stEmp, trEmp, genEmp, liveEmp, errsEmp) ← readMissionState "m-empty-chain"
    check (errsEmp.size == 1 && liveEmp == 0 && stEmp == "interrupted" && trEmp == "remote_configuration" && genEmp == 2)
      s!"503 skipped_configuration must emit 1 error event and stop turn with interrupted/remote_configuration: errs={errsEmp.size} live={liveEmp} status={stEmp} reason={trEmp} gen={genEmp}"
    let errTextEmp := errsEmp[0]?.getD ""
    check ((errTextEmp.splitOn "empty-test").length > 1 && (errTextEmp.splitOn "no configured target").length > 1)
      s!"503 skipped_configuration error event must name chain and say it has no configured target: {errTextEmp}"

    -- Point 1 (proven per-mission proxy token):
    -- (1a) Token of mission A + X-Sandboxed-Execution-Key header naming running mission B + cooling chain:
    -- B stays active, no error event on B.
    cooldowns.set #[{
      accountId := "acct-secret-alice@example.test",
      untilEpoch := nowT + 2400,
      reason := .usageLimit,
      label := "acct-secret-alice@example.test"
    }]
    let tokA ← seedRunningMission "m-pt1-caller-a" ""
    let _tokB ← seedRunningMission "m-pt1-victim-b" ""
    let rSpoofFromA ← postBoundWithHeader tokA "cool-test" (some "remote-launch:m-pt1-victim-b")
    check (rSpoofFromA.status == 429) s!"(1a) spoof from A status: {rSpoofFromA.status}"
    let (stB1, trB1, genB1, liveB1, errsB1) ← readMissionState "m-pt1-victim-b"
    check (stB1 == "active" && trB1 == "" && genB1 == 1 && liveB1 == 1 && errsB1.isEmpty)
      s!"(1a) token of A with header naming B must leave B active with 0 errors: status={stB1} reason={trB1} gen={genB1} live={liveB1} errs={errsB1.size}"

    -- (1b) Global proxy secret + X-Sandboxed-Execution-Key header naming running mission B + cooling chain:
    -- B stays active, no error event on B.
    let _tokB2 ← seedRunningMission "m-pt1-victim-b2" ""
    let rSpoofGlobal ← postBoundWithHeader cfg.proxySecret "cool-test" (some "remote-launch:m-pt1-victim-b2")
    check (rSpoofGlobal.status == 429) s!"(1b) spoof with global proxy secret status: {rSpoofGlobal.status}"
    let (stB2, trB2, genB2, liveB2, errsB2) ← readMissionState "m-pt1-victim-b2"
    check (stB2 == "active" && trB2 == "" && genB2 == 1 && liveB2 == 1 && errsB2.isEmpty)
      s!"(1b) global proxy secret with header naming B2 must leave B2 active with 0 errors: status={stB2} reason={trB2} gen={genB2} live={liveB2} errs={errsB2.size}"

    -- (1c) Token of B + header naming B: B is stopped as today.
    let tokB3 ← seedRunningMission "m-pt1-valid-b3" ""
    let rValidB ← postBoundWithHeader tokB3 "cool-test" (some "remote-launch:m-pt1-valid-b3")
    check (rValidB.status == 429) s!"(1c) valid token B3 + matching header B3 status: {rValidB.status}"
    let (stB3, trB3, genB3, liveB3, errsB3) ← readMissionState "m-pt1-valid-b3"
    check (errsB3.size == 1 && liveB3 == 0 && stB3 == "interrupted" && trB3 == "remote_quota" && genB3 == 2)
      s!"(1c) token of B3 with matching header B3 must stop B3: status={stB3} reason={trB3} gen={genB3} live={liveB3} errs={errsB3.size}"

    -- Point 2 (wrong chain — side calls on another model must not stop the turn):
    -- Mission's own stored model is `cool-test`, but it makes a side call on `side-cool-test` which is cooling.
    let tokSide ← seedRunningMissionWithModel "m-pt2-side-chain" "" "cool-test"
    let rSide ← postBound tokSide "side-cool-test"
    check (rSide.status == 429) s!"(2) side chain cooling status: {rSide.status}"
    let (stSide, trSide, genSide, liveSide, errsSide) ← readMissionState "m-pt2-side-chain"
    check (stSide == "active" && trSide == "" && genSide == 1 && liveSide == 1 && errsSide.isEmpty)
      s!"(2) side-call on a different cooling chain must not stop mission turn: status={stSide} reason={trSide} gen={genSide} live={liveSide} errs={errsSide.size}"

    -- R33: a transient cooldown (rate limit, overload, server error) never stops a running turn,
    -- however long it is; the harness retries. Only quota and authentication refusals stop it.
    for (label, reason) in [("ratelimit", OrbCore.Proxy.CooldownReason.rateLimit),
                            ("overloaded", .overloaded), ("servererror", .serverError)] do
      cooldowns.set #[{
        accountId := "acct-secret-alice@example.test",
        untilEpoch := nowT + 2400,
        reason := reason,
        label := "acct-secret-alice@example.test"
      }]
      let mid := s!"m-r33-{label}"
      let tokT ← seedRunningMission mid ""
      let rT ← postBound tokT "cool-test"
      check (rT.status == 429) s!"(R33) {label} cooling status: {rT.status}"
      let (stT, trT, genT, liveT, errsT) ← readMissionState mid
      check (stT == "active" && trT == "" && genT == 1 && liveT == 1 && errsT.isEmpty)
        s!"(R33) a transient {label} cooldown must not stop the turn: status={stT} reason={trT} errs={errsT.size}"
    check (OrbCore.Proxy.cooldownSecsFor .rateLimit 3600 15 == OrbCore.Proxy.maxTransientCooldownSecs)
      "(R33) an announced hour-long rate-limit Retry-After is capped to the transient maximum"
    check (OrbCore.Proxy.cooldownSecsFor .usageLimit 3600 300 == 3600)
      "(R33) quota exhaustion keeps the announced cooldown"

    -- Point 3 (non-quota cooldown reason label and message):
    -- When the soonest cooldown is `.authFailure`, `terminal_reason` is `"provider_unavailable"`
    -- (not `"remote_quota"`) and the `error` event says the provider is unavailable while naming
    -- the chain and return time with zero account identifiers.
    cooldowns.set #[{
      accountId := "acct-secret-alice@example.test",
      untilEpoch := nowT + 2400,
      reason := .authFailure,
      label := "acct-secret-alice@example.test"
    }]
    let tokNonQuota ← seedRunningMission "m-pt3-overloaded" ""
    let rNonQuota ← postBound tokNonQuota "cool-test"
    check (rNonQuota.status == 429) s!"(3) auth-failure cooling status: {rNonQuota.status}"
    let (stNq, trNq, genNq, liveNq, errsNq) ← readMissionState "m-pt3-overloaded"
    let errTextNq := errsNq[0]?.getD ""
    check (errsNq.size == 1 && liveNq == 0 && stNq == "interrupted" && trNq == "provider_unavailable" && genNq == 2 &&
           (errTextNq.splitOn "Provider is unavailable").length > 1 &&
           (errTextNq.splitOn "cool-test").length > 1 &&
           (errTextNq.splitOn "2400").length > 1 &&
           (errTextNq.splitOn "acct-secret").length == 1 &&
           (errTextNq.splitOn "alice@example.test").length == 1)
      s!"(3) non-quota cooldown must set terminal_reason=provider_unavailable and say provider is unavailable: status={stNq} reason={trNq} errs={errsNq.size} text={errTextNq}"

    -- Post-forward `503 model_cooldown`, uncapped `Retry-After` clamping, shared `cliproxyapi:*`
    -- sibling-model eligibility, and R33 transient `503` preservation:
    let headerVal := fun (resp : CoreHttpResponse) (k : String) =>
      ((resp.extraHdrs.find? (fun h => h.1.toLower == k.toLower)).map (·.2)).getD ""
    let astraChain : RoutingChain := {
      id := "gpt-6.2-astra", name := "Astra",
      targets := #[{
        accountId := "cliproxyapi:openai",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "gpt-6.2-astra"
      }]
    }
    let siblingChain : RoutingChain := {
      id := "gpt-5.4", name := "GPT 5.4",
      targets := #[{
        accountId := "cliproxyapi:openai",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "gpt-5.4"
      }]
    }
    let r33TransientChain : RoutingChain := {
      id := "r33-transient-503", name := "R33 Transient 503",
      targets := #[{
        accountId := "acct-r33-503",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "r33-transient-503"
      }]
    }
    let auth503LongChain : RoutingChain := {
      id := "auth-503-long", name := "Auth 503 Long",
      targets := #[{
        accountId := "acct-auth-503",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "auth-503-long"
      }]
    }
    let quotaPostChain : RoutingChain := {
      id := "quota-429-post", name := "Quota 429 Post",
      targets := #[{
        accountId := "acct-post-quota",
        provider := "openai",
        baseUrl := "http://127.0.0.1:1",
        apiKey := "sk-super-secret-key-999",
        modelId := "quota-429-post"
      }]
    }
    chainsRef.modify fun cs =>
      ((((cs.push astraChain).push siblingChain).push r33TransientChain).push auth503LongChain).push quotaPostChain
    let mcMock : ProviderTarget → IO (Except String HttpsResponse) := fun target => do
      if target.modelId == "gpt-6.2-astra" then
        return .ok {
          status := 503
          headers := #[("Content-Type", "application/json"), ("Retry-After", "101648")]
          body := "{\"error\":{\"type\":\"model_cooldown\",\"message\":\"All credentials for model gpt-6.2-astra are cooling down (acct-secret-alice@example.test)\"}}".toUTF8
        }
      else if target.modelId == "r33-transient-503" then
        return .ok {
          status := 503
          headers := #[("Content-Type", "application/json"), ("Retry-After", "101648")]
          body := "{\"error\":{\"type\":\"server_error\",\"message\":\"upstream overloaded\"}}".toUTF8
        }
      else if target.modelId == "auth-503-long" then
        return .ok {
          status := 503
          headers := #[("Content-Type", "application/json"), ("Retry-After", "120")]
          body := "{\"error\":{\"type\":\"auth_unavailable\",\"message\":\"account acct-secret-alice@example.test: no auth\"}}".toUTF8
        }
      else if target.modelId == "quota-429-post" then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json")]
          body := "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"quota exceeded\"}}".toUTF8
        }
      else
        return .ok {
          status := 200
          headers := #[("Content-Type", "application/json")]
          body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"sibling ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
        }
    let runPostForwardSuite := fun (label : String) (testApp : CoreAppState) => do
      cooldowns.set #[]
      let postWithApp := fun (bearer model : String) => do
        let body := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
        let raw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bearer}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
        let .ok req := parseRequest raw.toUTF8 none
          | throw (IO.userError "post-forward request parse failed")
        let .ok response ← dispatchCoreRequest testApp req nowT
          | throw (IO.userError "unexpected post-forward websocket upgrade")
        return response
      let mAstraId := s!"m-astra-{label}"
      let tokAstra ← seedRunningMissionWithModel mAstraId "" "gpt-6.2-astra"
      let rAstra ← postWithApp tokAstra "gpt-6.2-astra"
      let raHdr := headerVal rAstra "Retry-After"
      let raNum := raHdr.toNat?.getD 0
      check (rAstra.status == 503 && raNum > 0 && raNum ≤ 3600 && raHdr == "3600")
        s!"[{label}] (1) Retry-After: 101648 must be clamped <= 3600 (got {raHdr}, status={rAstra.status})"
      let (stA, trA, genA, liveA, errsA) ← readMissionState mAstraId
      let errTextA := errsA[0]?.getD ""
      check (stA == "interrupted" && trA == "remote_quota" && genA == 2 && liveA == 0 && errsA.size == 1 &&
             (errTextA.splitOn "cliproxyapi:openai").length == 1 &&
             (errTextA.splitOn "acct-secret").length == 1 &&
             (errTextA.splitOn "alice@example.test").length == 1 &&
             (errTextA.splitOn "sk-super-secret").length == 1)
        s!"[{label}] (2) 503 model_cooldown + Retry-After: 101648 must interrupt mission with remote_quota and zero leaked identifiers: status={stA} reason={trA} gen={genA} live={liveA} errs={errsA.size} text={errTextA}"
      -- Repeat 503 model_cooldown hit to confirm healthTracker transientStreak never parks `cliproxyapi:openai` globally
      let tokAstra2 ← seedRunningMissionWithModel s!"m-astra2-{label}" "" "gpt-6.2-astra"
      let rAstra2 ← postWithApp tokAstra2 "gpt-6.2-astra"
      check (rAstra2.status == 503) s!"[{label}] second 503 model_cooldown status: {rAstra2.status}"
      let mSiblingId := s!"m-sib-{label}"
      let tokSibling ← seedRunningMissionWithModel mSiblingId "" "gpt-5.4"
      let rSibling ← postWithApp tokSibling "gpt-5.4"
      check (rSibling.status == 200)
        s!"[{label}] (3) sibling model gpt-5.4 on shared cliproxyapi:openai must stay eligible and dispatch (got {rSibling.status})"
      let mR33Id := s!"m-r33-503-{label}"
      let tokR33 ← seedRunningMissionWithModel mR33Id "" "r33-transient-503"
      let rR33 ← postWithApp tokR33 "r33-transient-503"
      let (stR33, trR33, genR33, liveR33, errsR33) ← readMissionState mR33Id
      check (rR33.status == 503 && stR33 == "active" && trR33 == "" && genR33 == 1 && liveR33 == 1 && errsR33.isEmpty)
        s!"[{label}] (4) plain transient 503 (R33) must not stop running turn: http={rR33.status} status={stR33} reason={trR33} errs={errsR33.size}"
      let mAuthId := s!"m-auth-503-{label}"
      let tokAuth ← seedRunningMissionWithModel mAuthId "" "auth-503-long"
      let rAuth ← postWithApp tokAuth "auth-503-long"
      let (stAuth, trAuth, genAuth, liveAuth, errsAuth) ← readMissionState mAuthId
      let errTextAuth := errsAuth[0]?.getD ""
      check (rAuth.status == 503 && stAuth == "interrupted" && trAuth == "provider_unavailable" &&
             genAuth == 2 && liveAuth == 0 && errsAuth.size == 1 &&
             (errTextAuth.splitOn "acct-secret").length == 1 &&
             (errTextAuth.splitOn "alice@example.test").length == 1)
        s!"[{label}] post-forward auth_unavailable + Retry-After > 60 must stop with provider_unavailable and zero leaked identifiers: status={stAuth} reason={trAuth} text={errTextAuth}"
      let mQuotaId := s!"m-quota-429-{label}"
      let tokQuota ← seedRunningMissionWithModel mQuotaId "" "quota-429-post"
      let rQuota ← postWithApp tokQuota "quota-429-post"
      let (stQ, trQ, genQ, liveQ, errsQ) ← readMissionState mQuotaId
      check (rQuota.status == 429 && stQ == "interrupted" && trQ == "remote_quota" &&
             genQ == 2 && liveQ == 0 && errsQ.size == 1)
        s!"[{label}] post-forward non-shared 429 quota exhaustion (a) must stop with remote_quota: http={rQuota.status} status={stQ} reason={trQ}"
    runPostForwardSuite "ref" { app with proxyMockTransport? := some mcMock }
    let mcHealthTracker ← newProviderHealthTracker 1 2
    runPostForwardSuite "health" { app with proxyMockTransport? := some mcMock, healthTracker? := some mcHealthTracker }

    -- Dedicated 3-segment `fileAccountId` (`cliproxyapi:<provider>:<sha256>`) is NOT a shared
    -- wildcard: `model_cooldown` records a cooldown so failover chains route around it.
    let hashA := "cliproxyapi:openai:29b740ffb1b48a3f2b5c3b0b12564542c77b2d8ff73c0c9def17d338a58e0819"
    let hashB := "cliproxyapi:openai:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    check (isSharedCliProxyAccount "cliproxyapi:openai" == true)
      "2-segment cliproxyapi:openai is a shared sidecar wildcard"
    check (isSharedCliProxyAccount hashA == false)
      "3-segment cliproxyapi:openai:<sha256> is a dedicated per-account ID, not a shared wildcard"
    check (isSharedCliProxyAccount "cliproxyapi:antigravity" == false)
      "cliproxyapi:antigravity is not treated as a shared wildcard"
    let hashCooldown := cooldownForOutcome {
      status := 503
      headers := #[("Retry-After", "101648")]
      body := "{\"error\":{\"type\":\"model_cooldown\",\"message\":\"cooling down\"}}".toUTF8
      selectedAccount := hashA
      attemptsUsed := 1
    } nowT
    check (match hashCooldown with
           | some c => c.accountId == hashA && c.reason == .usageLimit && c.untilEpoch == nowT + 3600
           | none => false)
      "3-segment cliproxyapi:openai:<sha256> records clamped 3600s .usageLimit cooldown on 503 model_cooldown"
    let hashChain : RoutingChain := {
      id := "hash-failover", name := "Hash Failover",
      targets := #[
        { accountId := hashA, provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-a", modelId := "gpt-6.2-astra" },
        { accountId := hashB, provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-b", modelId := "gpt-6.2-astra" }
      ]
    }
    let hashHtr ← newProviderHealthTracker 1 2
    let hashAttempts ← IO.mkRef (#[] : Array String)
    let hashMock : ProviderTarget → IO (Except String HttpsResponse) := fun target => do
      hashAttempts.modify (·.push target.accountId)
      if target.accountId == hashA then
        return .ok {
          status := 503
          headers := #[("Content-Type", "application/json"), ("Retry-After", "101648")]
          body := "{\"error\":{\"type\":\"model_cooldown\",\"message\":\"All credentials for model gpt-6.2-astra are cooling down\"}}".toUTF8
        }
      else
        return .ok {
          status := 200
          headers := #[("Content-Type", "application/json")]
          body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"hashB ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
        }
    let hOut1 ← forwardProxyChain hashChain "POST" "/v1/chat/completions" #[]
      "{\"model\":\"gpt-6.2-astra\",\"messages\":[]}".toUTF8
      (mockTransport? := some hashMock) (healthTracker? := some hashHtr) (nowEpoch? := some nowT)
    check (hOut1.status == 200 && hOut1.selectedAccount == hashB && (← hashAttempts.get) == #[hashA, hashB])
      s!"failover chain hashA -> hashB must route around hashA on 503 model_cooldown: status={hOut1.status} sel={hOut1.selectedAccount} attempts={← hashAttempts.get}"
    let hashARec ← lookupAccountHealthRecord hashHtr hashA
    check (match hashARec.cooldown? with
           | some c => c.reason == .usageLimit && c.untilEpoch == nowT + 3600
           | none => false)
      "hashA must have a 3600s .usageLimit cooldown recorded in ProviderHealthTracker"
    hashAttempts.set #[]
    let hOut2 ← forwardProxyChain hashChain "POST" "/v1/chat/completions" #[]
      "{\"model\":\"gpt-6.2-astra\",\"messages\":[]}".toUTF8
      (mockTransport? := some hashMock) (healthTracker? := some hashHtr) (nowEpoch? := some (nowT + 10))
    check (hOut2.status == 200 && hOut2.selectedAccount == hashB && (← hashAttempts.get) == #[hashB])
      s!"subsequent request in hashA -> hashB chain must skip cooling hashA directly to hashB: status={hOut2.status} attempts={← hashAttempts.get}"

    -- Fractional Retry-After ceiling, JSON-body resets_in_seconds fallback, and multi-target
    -- 503 model_cooldown exhaustion -> mission stops with `remote_quota` and zero leaked IDs.
    check (parseRetryAfterValue? "120.5" == some 121 && parseRetryAfterValue? "60.0" == some 60 &&
           retryAfterBodySecs? "{\"error\":{\"type\":\"model_cooldown\",\"resets_in_seconds\":185}}" == some 185 &&
           announcedRetryAfterSecs? #[("Retry-After", "120.2")] "{}" == some 121)
      "decimal Retry-After ceiling and JSON body resets_in_seconds parsing"
    let multiMcChain : RoutingChain := {
      id := "multi-mc-chain", name := "Multi MC",
      targets := #[
        { accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "sk-secret-1", modelId := "gpt-6.2-astra" },
        { accountId := "cliproxyapi:anthropic", provider := "anthropic", baseUrl := "http://127.0.0.1:1", apiKey := "sk-secret-2", modelId := "claude-opus-5-5" }
      ]
    }
    chainsRef.modify fun cs => cs.push multiMcChain
    let multiMcMock : ProviderTarget → IO (Except String HttpsResponse) := fun target => do
      return .ok {
        status := 503
        headers := #[("Content-Type", "application/json")]
        body := s!"\{\"error\":\{\"type\":\"model_cooldown\",\"message\":\"model {target.modelId} cooling down\",\"resets_in_seconds\":240}}".toUTF8
      }
    let multiHtr ← newProviderHealthTracker 1 2
    let multiApp := { app with proxyMockTransport? := some multiMcMock, healthTracker? := some multiHtr }
    let mMultiId := "m-multi-mc-v2"
    let tokMulti ← seedRunningMissionWithModel mMultiId "" "multi-mc-chain"
    let multiBody := renderCompact (.obj #[("model", .str "multi-mc-chain"), ("messages", .arr #[])])
    let multiRaw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {tokMulti}\r\nContent-Length: {multiBody.utf8ByteSize}\r\n\r\n{multiBody}"
    let .ok multiReq := parseRequest multiRaw.toUTF8 none | throw (IO.userError "multi-mc request parse failed")
    let .ok multiResp ← dispatchCoreRequest multiApp multiReq nowT | throw (IO.userError "multi-mc unexpected upgrade")
    let (stM, trM, genM, liveM, errsM) ← readMissionState mMultiId
    check (multiResp.status == 503 && stM == "interrupted" && trM == "remote_quota" && genM == 2 && liveM == 0 && errsM.size == 1 &&
           ((errsM[0]?.getD "").splitOn "sk-secret").length == 1)
      s!"multi-target 503 model_cooldown exhaustion with JSON resets_in_seconds must stop mission with remote_quota: http={multiResp.status} status={stM} reason={trM} errs={errsM.size}"
  finally
    closeCoreStore store
    IO.FS.removeDirAll root

/-- R27: Stream-cut truth across `shared/orb-spec/fixtures/stream-cut-truth.json`,
    `proxy_outcomes`, `orb_breaker_step` (`ProviderHealthTracker`), chain failover, and
    `GET /api/ai/proxy/health`. -/
def r27_stream_cut_truth_fixtures_and_breaker : IO Unit := do
  let fixtureRaw ← IO.FS.readFile "shared/orb-spec/fixtures/stream-cut-truth.json"
  let .ok fixture := OrbBin.Json.parse fixtureRaw
    | throw (IO.userError "r27: failed to parse shared/orb-spec/fixtures/stream-cut-truth.json")
  let cases := (fixture.fieldArr? "cases").getD #[]
  check (cases.size == 6) s!"r27: expected 6 stream-cut-truth fixture cases, got {cases.size}"
  let r27Root := s!"/tmp/orb-r27-stream-cut-{← newUuidV4}"
  let .ok r27Store ← openCoreStore r27Root
    | throw (IO.userError "r27: openCoreStore failed")
  try
    let r27Managed ← IO.mkRef ({} : ManagedFleetState)
    let r27Cooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let r27Seq ← IO.mkRef (1 : UInt64)
    let r27Cfg : CoreConfig := {
      workingDir := r27Root
      dashboardPassword := "r27-stream-cut-password"
      proxySecret := "r27-stream-cut-secret-0123456789"
      jwtSecret := "r27-stream-cut-jwt-secret-0123456789"
    }
    -- 1. Replay all 6 fixtures through live loopback HTTP streaming & `ProviderHealthTracker`:
    --    Each fixture must classify as `stream_incomplete`, record `status = 'stream_incomplete'` in `proxy_outcomes`,
    --    and step `ProviderHealthTracker` (`orb_breaker_step` reason 4).
    for c in cases do
      let cid := (c.fieldStr? "id").getD ""
      let expectedStatus := (c.fieldStr? "expected_status").getD ""
      let cleanFraming := (c.fieldBool? "clean_framing").getD true
      let chunks := ((c.fieldArr? "chunks").getD #[]).filterMap JVal.asStr?
      let joined := String.join chunks.toList
      let pureClass := classifyProxyStreamOutcome "text/event-stream" true joined.toUTF8 cleanFraming false
      check (pureClass == expectedStatus)
        s!"r27 fixture {cid}: classifyProxyStreamOutcome expected {expectedStatus}, got {pureClass}"
      let htr ← newProviderHealthTracker 1 2
      let .ok (uLfd, uPort) ← tcpListen "127.0.0.1" 0 4
        | throw (IO.userError s!"r27 fixture {cid}: upstream listen failed")
      let uTask ← IO.asTask (prio := .dedicated) do
        if let .ok ufd ← tcpAcceptPoll uLfd 5000 then
          discard <| pollReadable ufd 2000
          discard <| readStreamChunk ufd 65536
          discard <| writeAll ufd ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 false
          for ch in chunks do
            discard <| writeAll ufd (encodeHttpChunk ch.toUTF8) false
          if cleanFraming then
            discard <| writeAll ufd (encodeHttpChunk ByteArray.empty) false
          discard <| closeFd ufd
        discard <| closeFd uLfd
      let chRef ← IO.mkRef #[({
        id := s!"chain-{cid}", name := cid,
        targets := #[{ accountId := s!"acct-{cid}", provider := "openai", baseUrl := s!"http://127.0.0.1:{uPort}", apiKey := "k", modelId := "m-cut" }]
      } : RoutingChain)]
      let app : CoreAppState := {
        cfg := r27Cfg, store := r27Store, searchIdx? := none,
        managedRef := r27Managed, chainsRef := chRef,
        proxyCooldownsRef := r27Cooldowns, seqRef := r27Seq,
        pacingTracker? := some htr.pacing, healthTracker? := some htr
      }
      let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 4
        | throw (IO.userError s!"r27 fixture {cid}: client listen failed")
      let cSrv ← IO.asTask (prio := .dedicated) do
        if let .ok sfd ← tcpAcceptPoll cLfd 5000 then
          handleClientConn app sfd false
        discard <| closeFd cLfd
      let reqBody := s!"\{\"model\":\"chain-{cid}\",\"stream\":true}"
      let reqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {r27Cfg.proxySecret}\r\nContent-Length: {reqBody.utf8ByteSize}\r\n\r\n{reqBody}"
      let mut clientBytes := ByteArray.empty
      if let .ok cfd ← tcpConnect "127.0.0.1" cPort then
        discard <| writeAll cfd reqWire.toUTF8 false
        let mut done := false
        while !done do
          match ← pollReadable cfd 5000 with
          | .ok () =>
            let part ← readStreamChunk cfd 65536
            if part.isEmpty then done := true
            else clientBytes := clientBytes ++ part
          | .error _ => done := true
        discard <| closeFd cfd
      let _ := cSrv.get
      let _ := uTask.get
      -- A reply that committed visible text and was then cut must reach the client as an explicit
      -- error, never as `[DONE]`: otherwise the harness accepts truncated output as a finished turn.
      let clientText := (String.fromUTF8? clientBytes).getD ""
      if cid == "cut_mid_text" || cid == "done_without_finish_reason" || cid == "done_then_error_frame" then
        check (containsSubstring clientText "\"code\":\"stream_incomplete\"")
          s!"r27 fixture {cid}: client must receive a stream_incomplete error frame, got {clientText}"
        check (!containsSubstring clientText "[DONE]")
          s!"r27 fixture {cid}: client must not receive [DONE] for a cut reply, got {clientText}"
      if cid == "cut_after_complete_tool_call" then
        check (containsSubstring clientText "[DONE]" && !containsSubstring clientText "stream_incomplete")
          s!"r27 fixture {cid}: a cleanly closed tool call keeps [DONE] and carries no error frame, got {clientText}"
      let .ok oRows ← execParamQuery r27Store.missionsDb
          "SELECT status, http_status FROM proxy_outcomes WHERE chain_id=?1 ORDER BY id DESC LIMIT 1;" #[s!"chain-{cid}"]
        | throw (IO.userError s!"r27 fixture {cid}: query proxy_outcomes failed")
      -- A complete tool-call boundary is safely closed in-place, so it does not
      -- create a transient stream-cut outcome or breaker streak. Every other
      -- fixture must be recovered by a second attempt and recorded as a cut.
      let expectedLiveStatus := if cid == "cut_after_complete_tool_call" then "ok" else expectedStatus
      let expectedStreak := if cid == "cut_after_complete_tool_call" then 0 else 1
      check (oRows.size > 1 && oRows[1]! == #[expectedLiveStatus, "200"])
        s!"r27 fixture {cid}: expected proxy_outcomes=[{expectedLiveStatus}, 200], got {oRows}"
      let hRec ← lookupAccountHealthRecord htr s!"acct-{cid}"
      check (hRec.transientStreak == expectedStreak)
        s!"r27 fixture {cid}: expected transientStreak={expectedStreak}, got {hRec.transientStreak}"

    -- 2. Breaker trip & chain failover after 2 consecutive stream cuts on primary target:
    --    Primary target cuts mid-stream twice (reaching transientThreshold = 2), which cools down
    --    primary via `orb_breaker_step` and routes the 3rd request to backup target (`acct-backup`).
    let hFailover ← newProviderHealthTracker 1 2
    let .ok (primLfd, primPort) ← tcpListen "127.0.0.1" 0 8
      | throw (IO.userError "r27 failover: primary listen failed")
    let primHits ← IO.mkRef (0 : Nat)
    let primTask ← IO.asTask (prio := .dedicated) do
      for _ in [0:2] do
        if let .ok ufd ← tcpAcceptPoll primLfd 5000 then
          primHits.modify (· + 1)
          discard <| pollReadable ufd 2000
          discard <| readStreamChunk ufd 65536
          let cutFrame :=
            "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"},\"finish_reason\":null}]}\n\n" ++
            "data: [DONE]data: {\"error\":{\"message\":\"cut\"}}\n\n"
          discard <| writeAll ufd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
            encodeHttpChunk cutFrame.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
          discard <| closeFd ufd
      discard <| closeFd primLfd
    let .ok (bakLfd, bakPort) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "r27 failover: backup listen failed")
    let bakHits ← IO.mkRef (0 : Nat)
    let bakTask ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll bakLfd 5000 then
        bakHits.modify (· + 1)
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        let okFrame := "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        discard <| writeAll ufd (("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").toUTF8 ++
          encodeHttpChunk okFrame.toUTF8 ++ encodeHttpChunk ByteArray.empty) false
        discard <| closeFd ufd
      discard <| closeFd bakLfd
    let foChains ← IO.mkRef #[({
      id := "r27-failover", name := "r27-failover",
      targets := #[
        { accountId := "r27-prim", provider := "openai", baseUrl := s!"http://127.0.0.1:{primPort}", apiKey := "k1", modelId := "m-prim" },
        { accountId := "r27-bak", provider := "anthropic", baseUrl := s!"http://127.0.0.1:{bakPort}", apiKey := "k2", modelId := "m-bak" }
      ]
    } : RoutingChain)]
    let foCooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let foApp : CoreAppState := {
      cfg := r27Cfg, store := r27Store, searchIdx? := none,
      managedRef := r27Managed, chainsRef := foChains,
      proxyCooldownsRef := foCooldowns, seqRef := r27Seq,
      pacingTracker? := some hFailover.pacing, healthTracker? := some hFailover
    }
    for _ in [0:3] do
      let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 4
        | throw (IO.userError "r27 failover: client listen failed")
      let cSrv ← IO.asTask (prio := .dedicated) do
        if let .ok sfd ← tcpAcceptPoll cLfd 5000 then
          handleClientConn foApp sfd false
        discard <| closeFd cLfd
      let reqBody := "{\"model\":\"r27-failover\",\"stream\":true}"
      let reqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {r27Cfg.proxySecret}\r\nContent-Length: {reqBody.utf8ByteSize}\r\n\r\n{reqBody}"
      if let .ok cfd ← tcpConnect "127.0.0.1" cPort then
        discard <| writeAll cfd reqWire.toUTF8 false
        let mut done := false
        while !done do
          match ← pollReadable cfd 5000 with
          | .ok () =>
            let part ← readStreamChunk cfd 65536
            if part.isEmpty then done := true
          | .error _ => done := true
        discard <| closeFd cfd
      let _ := cSrv.get
    let _ := primTask.get
    let _ := bakTask.get
    let primRec ← lookupAccountHealthRecord hFailover "r27-prim"
    check (primRec.transientStreak == 2 && primRec.consecutiveTrips == 1 && primRec.cooldown?.isSome)
      s!"r27 failover: expected r27-prim breaker tripped after 2 cuts, got streak={primRec.transientStreak} trips={primRec.consecutiveTrips} cool={primRec.cooldown?.isSome}"
    check ((← primHits.get) == 2 && (← bakHits.get) == 1)
      s!"r27 failover: expected 2 hits on primary and 1 hit on backup, got prim={← primHits.get} bak={← bakHits.get}"

    -- 3. `GET /api/ai/proxy/health` reports all 7 cut streams (`5` fixtures + `2` failover cuts) as failed
    --    under `errors.stream_incomplete`, and only the 1 complete backup stream as `ok`.
    let nowSec ← coreEpochSec
    let .ok adminUser ← createUserRecord r27Store "r27-admin" "r27-admin-pass-1234" "admin" none none "2026-11-17T00:00:00Z"
      | throw (IO.userError "r27: createUserRecord failed")
    let adminJwt := mintSessionTokenV2 r27Cfg.jwtSecret adminUser.id "admin" adminUser.sessionEpoch (nowSec + 3600)
    let healthRaw := s!"GET /api/ai/proxy/health?window=24h HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {adminJwt}\r\n\r\n"
    let .ok healthReq := parseRequest healthRaw.toUTF8 none
      | throw (IO.userError "r27: parse health request failed")
    let .ok healthResp ← dispatchCoreRequest foApp healthReq nowSec
      | throw (IO.userError "r27: dispatch health request failed")
    check (healthResp.status == 200) s!"r27: expected 200 from /api/ai/proxy/health, got {healthResp.status}"
    let .ok healthJv := OrbBin.Json.parseBytes healthResp.body
      | throw (IO.userError "r27: failed to parse /api/ai/proxy/health JSON")
    let totals := healthJv.fieldOrNull "totals"
    let totReqs := (totals.fieldNat? "requests").getD 0
    let totOk := (totals.fieldNat? "ok").getD 0
    let totFailed := (totals.fieldNat? "failed").getD 0
    let streamIncCnt := ((totals.fieldOrNull "errors").fieldNat? "stream_incomplete").getD 0
    check (totReqs == 9 && totOk == 2 && totFailed == 7 && streamIncCnt == 7)
      s!"r27: /api/ai/proxy/health expected requests=9 ok=2 failed=7 stream_incomplete=7, got reqs={totReqs} ok={totOk} failed={totFailed} stream_incomplete={streamIncCnt}"
  finally
    closeCoreStore r27Store
    discard <| (IO.FS.removeDirAll r27Root).toBaseIO

/-- R7: A 429 from a chain with one cooling target deterministically surfaces as a mission
    `error` within a minute across `ProviderHealthTracker` + `proxyCooldownsRef` merging,
    on-demand store-loaded chains, `sandboxed-sh/` / default-Claude model ownership,
    JSON-body retry-after fields, and live loopback HTTP replay — without regressing
    multi-target failover or R33 transient rate-limit preservation. -/
def r7_single_cooling_target_429_mission_error : IO Unit := do
  -- 1. Pure retry-after parsing (integer, decimal ceiling, UInt64 saturation, Retry-After: 0 body fallback, header clamping)
  check (parseRetryAfterValue? "120" == some 120) "r7: integer Retry-After parses cleanly"
  check (parseRetryAfterValue? "120.5" == some 121) "r7: fractional Retry-After rounds up"
  check (parseRetryAfterValue? "60.0" == some 60) "r7: exact .0 decimal Retry-After preserves value"
  check (parseRetryAfterValue? "18446744073709551616" == some 0xFFFFFFFFFFFFFFFF)
    "r7: 2^64 Retry-After saturates to UInt64 max instead of wrapping to 0"
  check (parseRetryAfterValue? "18446744073709551626.5" == some 0xFFFFFFFFFFFFFFFF)
    "r7: >2^64 fractional Retry-After saturates to UInt64 max instead of wrapping"
  check (parseRetryAfterValue? "" == none && parseRetryAfterValue? "not-a-number" == none)
    "r7: invalid Retry-After values return none"
  check (retryAfterBodySecs? "{\"error\":{\"type\":\"usage_limit_reached\",\"resets_in_seconds\":900}}" == some 900)
    "r7: JSON error.resets_in_seconds parses cleanly"
  check (retryAfterBodySecs? "{\"retry_after_secs\":240}" == some 240)
    "r7: JSON top-level retry_after_secs parses cleanly"
  check (announcedRetryAfterSecs? #[("Retry-After", "180")] "{\"resets_in_seconds\":900}" == some 180)
    "r7: positive HTTP Retry-After header takes precedence over JSON body"
  check (announcedRetryAfterSecs? #[("Retry-After", "0")] "{\"error\":{\"resets_in_seconds\":900}}" == some 900)
    "r7: Retry-After: 0 falls back to JSON body resets_in_seconds"
  check (announcedRetryAfterSecs? #[("Retry-After", "0.0")] "{\"retry_after_secs\":240}" == some 240)
    "r7: Retry-After: 0.0 falls back to JSON body retry_after_secs"
  let (_, sanDecHdrs) := sanitizeUpstreamHeaders #[("Retry-After", "101648.5")]
  check (sanDecHdrs.any (fun h => h.1.toLower == "retry-after" && h.2 == "3600"))
    "r7: fractional Retry-After above maxCooldownRetryAfterSecs clamps to 3600"
  let (_, sanOverflowHdrs) := sanitizeUpstreamHeaders #[("Retry-After", "18446744073709551616")]
  check (sanOverflowHdrs.any (fun h => h.1.toLower == "retry-after" && h.2 == "3600"))
    "r7: 2^64 Retry-After saturates and clamps to 3600"
  let (_, sanZeroHdrs) := sanitizeUpstreamHeaders #[("Retry-After", "0")]
  check (sanZeroHdrs.any (fun h => h.1.toLower == "retry-after" && h.2 == "0"))
    "r7: Retry-After: 0 is preserved as 0 rather than rewritten to 1"

  let r7Root := s!"/tmp/orb-r7-cooling-{← newUuidV4}"
  let .ok r7Store ← openCoreStore r7Root
    | throw (IO.userError "r7: openCoreStore failed")
  try
    let nowT : UInt64 := 1700005000
    let nowIso := formatEpochIso8601Utc nowT
    let r7Managed ← IO.mkRef ({} : ManagedFleetState)
    let r7Chains ← IO.mkRef (#[] : Array RoutingChain)
    let r7Cooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let r7Seq ← IO.mkRef (1 : UInt64)
    let r7Htr ← newProviderHealthTracker 1 2
    let r7Cfg : CoreConfig := {
      workingDir := r7Root
      dashboardPassword := "r7-cooling-test-password"
      proxySecret := "r7-cooling-proxy-secret-0123456789"
      jwtSecret := "r7-cooling-jwt-secret-0123456789"
    }
    let baseApp : CoreAppState := {
      cfg := r7Cfg, store := r7Store, searchIdx? := none,
      managedRef := r7Managed, chainsRef := r7Chains,
      proxyCooldownsRef := r7Cooldowns, seqRef := r7Seq,
      pacingTracker? := some r7Htr.pacing, healthTracker? := some r7Htr
    }
    let seedMissionAt := fun (mid backend modelOverride : String) (tsEpoch : UInt64) => do
      let tsIso := formatEpochIso8601Utc tsEpoch
      let .ok _ ← execParamQuery r7Store.missionsDb
        ("INSERT INTO missions(id,title,status,backend,model_override,working_directory,owner_user_id,run_generation,state_revision,created_at,updated_at) " ++
         "VALUES(?1,?2,'active',?3,?4,?5,'',1,1,?6,?6);")
        #[mid, s!"R7 {mid}", backend, modelOverride, r7Root, tsIso]
        | throw (IO.userError s!"r7: seed mission {mid} failed")
      let .ok _ ← execParamQuery r7Store.missionsDb
        ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at) " ++
         "VALUES(?1,?2,1,'running','','',?3);")
        #[s!"run-{mid}-1", mid, tsIso]
        | throw (IO.userError s!"r7: seed mission_run {mid} failed")
      let .ok mpt ← mintMissionProxyToken r7Store mid "" (tsEpoch + 3600)
        | throw (IO.userError s!"r7: mint proxy token {mid} failed")
      return mpt
    let seedMission := fun (mid backend modelOverride : String) =>
      seedMissionAt mid backend modelOverride nowT
    let readMission := fun (mid : String) => do
      let .ok mRows ← execParamQuery r7Store.missionsDb
        "SELECT status, COALESCE(terminal_reason,''), COALESCE(run_generation,1) FROM missions WHERE id=?1;" #[mid]
        | throw (IO.userError "r7: mission state query failed")
      let st := (mRows[1]?.bind (·[0]?)).getD ""
      let tr := (mRows[1]?.bind (·[1]?)).getD ""
      let gen := ((mRows[1]?.bind (·[2]?)).bind String.toNat?).getD 0
      let .ok rRows ← execParamQuery r7Store.missionsDb
        "SELECT COUNT(*) FROM mission_runs WHERE mission_id=?1 AND execution_state NOT IN ('terminal','completed','failed','aborted');" #[mid]
        | throw (IO.userError "r7: live runs query failed")
      let liveRuns := ((rRows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
      let .ok eRows ← execParamQuery r7Store.missionsDb
        "SELECT payload FROM mission_events WHERE mission_id=?1 AND event_type='error' ORDER BY seq ASC;" #[mid]
        | throw (IO.userError "r7: error events query failed")
      let errs := (eRows.drop 1).map (fun r => (r[0]?).getD "")
      return (st, tr, gen, liveRuns, errs)
    let postProxy := fun (app : CoreAppState) (path bearer model : String) => do
      let body := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
      let raw := s!"POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bearer}\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := parseRequest raw.toUTF8 none
        | throw (IO.userError "r7: proxy request parse failed")
      let .ok resp ← dispatchCoreRequest app req nowT
        | throw (IO.userError "r7: unexpected websocket upgrade")
      return resp

    -- 2. Stale `proxyCooldownsRef` `.rateLimit` (15s) must NOT shadow `ProviderHealthTracker`'s
    --    `.usageLimit` (300s) for the same single cooling account.
    let shadowAcct := "acct-r7-shadow-secret@example.test"
    let shadowChain : RoutingChain := {
      id := "r7-shadow", name := "R7 Shadow",
      targets := #[{
        accountId := shadowAcct, provider := "openai",
        baseUrl := "http://127.0.0.1:1", apiKey := "sk-r7-shadow", modelId := "gpt-6-astra"
      }]
    }
    r7Chains.set #[shadowChain]
    let initSlice : Orb.HarnessCloud.ProviderAttemptSliceState := {
      firstByteCommitted := 0, pinnedAccountId := 0, attemptsUsed := 0,
      transientStreak := 0, routeGeneration := 1, cooldownUntilEpoch := 0
    }
    discard <| recordHealthAttempt r7Htr initSlice shadowAcct 429 #[]
      "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"quota exceeded\"}}" false 0 1 nowT
    r7Cooldowns.set #[{ accountId := shadowAcct, untilEpoch := nowT + 15, reason := .rateLimit, label := "" }]
    let tokShadow ← seedMission "m-r7-shadow" "opencode" "r7-shadow"
    let rShadow ← postProxy baseApp "/v1/chat/completions" tokShadow "r7-shadow"
    let (stS, trS, genS, liveS, errsS) ← readMission "m-r7-shadow"
    let errTextS := errsS[0]?.getD ""
    let shadowBody := (String.fromUTF8? rShadow.body).getD ""
    check (rShadow.status == 429 && (shadowBody.splitOn "usage_limit_reached").length > 1 &&
           stS == "interrupted" && trS == "remote_quota" && genS == 2 && liveS == 0 && errsS.size == 1 &&
           (errTextS.splitOn "r7-shadow").length > 1 &&
           (errTextS.splitOn "acct-r7-shadow").length == 1)
      s!"r7 shadow: expected 429 usage_limit_reached + interrupted/remote_quota with 1 error event and zero account leak; http={rShadow.status} st={stS} tr={trS} gen={genS} live={liveS} errs={errsS.size} text={errTextS}"

    -- 3. `disabledByProvider` account in `ProviderHealthTracker` must NOT be resurrected into
    --    `eligible` when `proxyCooldownsRef` holds a cooldown for a sibling target.
    let bannedAcct := "acct-r7-banned"
    let coolSibling := "acct-r7-cool-sibling"
    discard <| recordHealthAttempt r7Htr initSlice bannedAcct 403 #[]
      "{\"error\":{\"status\":\"PERMISSION_DENIED\",\"message\":\"TOS_VIOLATION\"}}" false 0 1 nowT
    r7Cooldowns.set #[{ accountId := coolSibling, untilEpoch := nowT + 600, reason := .usageLimit, label := "" }]
    let disabledMixChain : RoutingChain := {
      id := "r7-disabled-mix", name := "R7 Disabled Mix",
      targets := #[
        { accountId := bannedAcct, provider := "google", baseUrl := "http://127.0.0.1:1", apiKey := "k-b", modelId := "gemini-4-neon" },
        { accountId := coolSibling, provider := "google", baseUrl := "http://127.0.0.1:1", apiKey := "k-c", modelId := "gemini-4-neon" }
      ]
    }
    r7Chains.modify (·.push disabledMixChain)
    let tokDis ← seedMission "m-r7-disabled-mix" "opencode" "r7-disabled-mix"
    let rDis ← postProxy baseApp "/v1/chat/completions" tokDis "r7-disabled-mix"
    let (stD, trD, genD, liveD, errsD) ← readMission "m-r7-disabled-mix"
    check (rDis.status == 429 && stD == "interrupted" && trD == "remote_quota" && genD == 2 && liveD == 0 && errsD.size == 1)
      s!"r7 disabled-mix: disabled account must not be resurrected; http={rDis.status} st={stD} tr={trD} gen={genD} live={liveD} errs={errsD.size}"

    -- 4. On-demand store-loaded chain (absent from initial `chainsRef`) still matches
    --    `isMissionOwnedChain` and stops the turn on 429 quota exhaustion.
    let storeModelsJson := "[{\"provider_id\":\"openai\",\"account_id\":\"acct-r7-store-only\",\"model_id\":\"r7-store-model\",\"base_url\":\"http://127.0.0.1:1\",\"api_key\":\"k-store\"}]"
    let .ok _ ← execParamQuery r7Store.missionsDb
      "INSERT INTO model_routing_chains(id,name,models_json,updated_at,created_at,is_default,strip_thinking) VALUES('r7-store-only','R7 Store Only',?1,?2,?2,0,0);"
      #[storeModelsJson, nowIso]
      | throw (IO.userError "r7: insert store-only chain failed")
    let storeMock : ProviderTarget → IO (Except String HttpsResponse) := fun tgt => do
      if tgt.modelId == "r7-store-model" then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json")]
          body := "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"quota exhausted\"}}".toUTF8
        }
      else if tgt.modelId == "r7-body-mc" then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json")]
          body := "{\"error\":{\"type\":\"model_cooldown\",\"message\":\"All credentials for model r7-body-mc are cooling down\",\"resets_in_seconds\":900}}".toUTF8
        }
      else if tgt.modelId == "r7-body-mc-zero-ra" then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json"), ("Retry-After", "0")]
          body := "{\"error\":{\"type\":\"model_cooldown\",\"message\":\"All credentials for model r7-body-mc-zero-ra are cooling down\",\"resets_in_seconds\":900}}".toUTF8
        }
      else if tgt.modelId == "r7-dec-quota" then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json"), ("Retry-After", "120.5")]
          body := "{\"error\":{\"type\":\"usage_limit_reached\",\"message\":\"usage limit reached\"}}".toUTF8
        }
      else if tgt.modelId == "r7-transient-429" then
        return .ok {
          status := 429
          headers := #[("Content-Type", "application/json"), ("Retry-After", "300")]
          body := "{\"error\":{\"type\":\"rate_limit_exceeded\",\"message\":\"slow down\",\"retry_after_secs\":300}}".toUTF8
        }
      else
        return .ok {
          status := 200
          headers := #[("Content-Type", "application/json")]
          body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
        }
    let mockApp := { baseApp with proxyMockTransport? := some storeMock }
    let tokStore ← seedMission "m-r7-store-only" "opencode" "r7-store-only"
    let rStore ← postProxy mockApp "/v1/chat/completions" tokStore "r7-store-only"
    let (stSt, trSt, genSt, liveSt, errsSt) ← readMission "m-r7-store-only"
    check (rStore.status == 429 && stSt == "interrupted" && trSt == "remote_quota" && genSt == 2 && liveSt == 0 && errsSt.size == 1)
      s!"r7 store-only: on-demand store chain 429 must stop mission; http={rStore.status} st={stSt} tr={trSt} gen={genSt} live={liveSt} errs={errsSt.size}"

    -- 5. `isMissionOwnedChain`: `sandboxed-sh/` prefix (opencode) and empty `model_override` (`claudecode`),
    --    excluding auxiliary Haiku side-calls from stopping a healthy default Claude turn.
    let slashAcct := "acct-r7-slash"
    let claudeAcct := "acct-r7-claude"
    let claudeHaikuAcct := "acct-r7-claude-haiku"
    r7Chains.modify fun cs =>
      ((cs.push {
        id := "team/r7-slash", name := "Team Slash",
        targets := #[{ accountId := slashAcct, provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-sl", modelId := "gpt-6-astra" }]
      }).push {
        id := "r7-claude-holder", name := "Claude Holder",
        targets := #[{ accountId := claudeAcct, provider := "anthropic", baseUrl := "http://127.0.0.1:1", apiKey := "k-cl", modelId := "claude-sonnet-4-6" }]
      }).push {
        id := "r7-claude-haiku-holder", name := "Claude Haiku Holder",
        targets := #[{ accountId := claudeHaikuAcct, provider := "anthropic", baseUrl := "http://127.0.0.1:1", apiKey := "k-hk", modelId := "claude-haiku-4-5-20251001" }]
      }
    r7Cooldowns.set #[
      { accountId := slashAcct, untilEpoch := nowT + 900, reason := .usageLimit, label := "" },
      { accountId := claudeAcct, untilEpoch := nowT + 1800, reason := .usageLimit, label := "" },
      { accountId := claudeHaikuAcct, untilEpoch := nowT + 1800, reason := .usageLimit, label := "" }
    ]
    let tokSlash ← seedMission "m-r7-slash" "opencode" "sandboxed-sh/team/r7-slash"
    let rSlash ← postProxy baseApp "/v1/chat/completions" tokSlash "team/r7-slash"
    let (stSl, trSl, genSl, liveSl, errsSl) ← readMission "m-r7-slash"
    check (rSlash.status == 429 && stSl == "interrupted" && trSl == "remote_quota" && genSl == 2 && liveSl == 0 && errsSl.size == 1)
      s!"r7 sandboxed-sh prefix: opencode mission with sandboxed-sh/ prefix must stop; http={rSlash.status} st={stSl} tr={trSl} errs={errsSl.size}"

    let tokClaudeHaiku ← seedMission "m-r7-claude-haiku-neg" "claudecode" ""
    let rClaudeHaiku ← postProxy baseApp "/v1/messages" tokClaudeHaiku "claude-haiku-4-5-20251001"
    let (stHk, trHk, genHk, liveHk, errsHk) ← readMission "m-r7-claude-haiku-neg"
    check (rClaudeHaiku.status == 429 && stHk == "active" && trHk == "" && genHk == 1 && liveHk == 1 && errsHk.isEmpty)
      s!"r7 claudecode auxiliary haiku negative control: cooling Haiku side-call must NOT stop default claudecode mission; http={rClaudeHaiku.status} st={stHk} tr={trHk} errs={errsHk.size}"

    let tokClaude ← seedMission "m-r7-claude-default" "claudecode" ""
    let rClaude ← postProxy baseApp "/v1/messages" tokClaude "claude-sonnet-4-6"
    let (stCl, trCl, genCl, liveCl, errsCl) ← readMission "m-r7-claude-default"
    check (rClaude.status == 429 && stCl == "interrupted" && trCl == "remote_quota" && genCl == 2 && liveCl == 0 && errsCl.size == 1)
      s!"r7 claudecode default: empty model_override claudecode mission hitting cooling Anthropic Sonnet target must stop; http={rClaude.status} st={stCl} tr={trCl} errs={errsCl.size}"

    -- 5b. 17-target chain failover: when targets 0..15 are disabled/cooling across both
    --     `ProviderHealthTracker` and `proxyCooldownsRef`, target 16 remains eligible and serves 200.
    let bigRouteGen ← currentRouteGeneration r7Htr
    let bigSlice := { initSlice with routeGeneration := bigRouteGen }
    let mut bigTargets : Array ProviderTarget := #[]
    let mut bigExtraCooldowns : Array AccountCooldown := #[]
    for idx in [0:17] do
      let aid := s!"acct-r7-big-{idx}"
      bigTargets := bigTargets.push {
        accountId := aid, provider := "openai", baseUrl := "http://127.0.0.1:1",
        apiKey := s!"k-big-{idx}", modelId := s!"r7-big-model-{idx}"
      }
      if idx == 0 then
        discard <| recordHealthAttempt r7Htr bigSlice aid 403 #[]
          "{\"error\":{\"status\":\"PERMISSION_DENIED\",\"message\":\"TOS_VIOLATION\"}}" false 0 bigRouteGen nowT
      else if idx < 9 then
        discard <| recordHealthAttempt r7Htr bigSlice aid 429 #[]
          "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"quota exceeded\"}}" false 0 bigRouteGen nowT
      else if idx < 16 then
        bigExtraCooldowns := bigExtraCooldowns.push {
          accountId := aid, untilEpoch := nowT + 900, reason := .usageLimit, label := ""
        }
    let bigChain : RoutingChain := { id := "r7-big-17", name := "R7 Big 17", targets := bigTargets }
    r7Chains.modify (·.push bigChain)
    r7Cooldowns.set bigExtraCooldowns
    let bigSelectedRef ← IO.mkRef ""
    let bigMock : ProviderTarget → IO (Except String HttpsResponse) := fun tgt => do
      bigSelectedRef.set tgt.accountId
      return .ok {
        status := 200
        headers := #[("Content-Type", "application/json")]
        body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"t16 ok\"},\"finish_reason\":\"stop\"}]}".toUTF8
      }
    let tokBig ← seedMission "m-r7-big-17" "opencode" "r7-big-17"
    let rBig ← postProxy { baseApp with proxyMockTransport? := some bigMock } "/v1/chat/completions" tokBig "r7-big-17"
    let (stBig, trBig, genBig, liveBig, errsBig) ← readMission "m-r7-big-17"
    check (rBig.status == 200 && (← bigSelectedRef.get) == "acct-r7-big-16" &&
           stBig == "active" && trBig == "" && genBig == 1 && liveBig == 1 && errsBig.isEmpty)
      s!"r7 17-target failover: healthy target 16 must survive disabled+cooling 0..15; http={rBig.status} sel={← bigSelectedRef.get} st={stBig} errs={errsBig.size}"

    -- 6. JSON body `resets_in_seconds` on shared `cliproxyapi:openai` 429 `model_cooldown`
    --    (without `Retry-After` header AND with `Retry-After: 0`) + decimal `Retry-After: 120.5` + R33 transient preservation.
    r7Cooldowns.set #[]
    r7Chains.modify fun cs =>
      ((((cs.push {
        id := "r7-body-mc", name := "R7 Body MC",
        targets := #[{ accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-mc", modelId := "r7-body-mc" }]
      }).push {
        id := "r7-body-mc-zero-ra", name := "R7 Body MC Zero RA",
        targets := #[{ accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-mc", modelId := "r7-body-mc-zero-ra" }]
      }).push {
        id := "r7-body-sib", name := "R7 Body Sibling",
        targets := #[{ accountId := "cliproxyapi:openai", provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-mc", modelId := "gpt-5.4" }]
      }).push {
        id := "r7-dec-quota", name := "R7 Dec Quota",
        targets := #[{ accountId := "acct-r7-dec", provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-dec", modelId := "r7-dec-quota" }]
      }).push {
        id := "r7-transient-429", name := "R7 Transient 429",
        targets := #[{ accountId := "acct-r7-transient", provider := "openai", baseUrl := "http://127.0.0.1:1", apiKey := "k-tr", modelId := "r7-transient-429" }]
      }
    let tokBodyMc ← seedMission "m-r7-body-mc" "opencode" "r7-body-mc"
    let rBodyMc ← postProxy mockApp "/v1/chat/completions" tokBodyMc "r7-body-mc"
    let (stBm, trBm, genBm, liveBm, errsBm) ← readMission "m-r7-body-mc"
    check (rBodyMc.status == 429 && stBm == "interrupted" && trBm == "remote_quota" && genBm == 2 && liveBm == 0 && errsBm.size == 1 &&
           ((errsBm[0]?.getD "").splitOn "900s").length > 1)
      s!"r7 body-mc: shared cliproxyapi 429 model_cooldown with JSON resets_in_seconds=900 must stop mission; http={rBodyMc.status} st={stBm} tr={trBm} errs={errsBm.size} text={errsBm[0]?.getD ""}"
    let tokBodyMcZero ← seedMission "m-r7-body-mc-zero" "opencode" "r7-body-mc-zero-ra"
    let rBodyMcZero ← postProxy mockApp "/v1/chat/completions" tokBodyMcZero "r7-body-mc-zero-ra"
    let (stBmz, trBmz, genBmz, liveBmz, errsBmz) ← readMission "m-r7-body-mc-zero"
    check (rBodyMcZero.status == 429 && stBmz == "interrupted" && trBmz == "remote_quota" && genBmz == 2 && liveBmz == 0 && errsBmz.size == 1 &&
           ((errsBmz[0]?.getD "").splitOn "900s").length > 1)
      s!"r7 body-mc zero-ra: Retry-After: 0 must fall back to JSON resets_in_seconds=900 and stop mission; http={rBodyMcZero.status} st={stBmz} tr={trBmz} errs={errsBmz.size} text={errsBmz[0]?.getD ""}"
    let tokSib ← seedMission "m-r7-body-sib" "opencode" "r7-body-sib"
    let rSib ← postProxy mockApp "/v1/chat/completions" tokSib "r7-body-sib"
    check (rSib.status == 200) s!"r7 body-mc sibling: gpt-5.4 on cliproxyapi:openai must stay eligible (got {rSib.status})"

    let tokDec ← seedMission "m-r7-dec-quota" "opencode" "r7-dec-quota"
    let rDec ← postProxy mockApp "/v1/chat/completions" tokDec "r7-dec-quota"
    let (stDec, trDec, genDec, liveDec, errsDec) ← readMission "m-r7-dec-quota"
    let decRa := ((rDec.extraHdrs.find? (fun h => h.1.toLower == "retry-after")).map (·.2)).getD ""
    let decRec ← lookupAccountHealthRecord r7Htr "acct-r7-dec"
    check (rDec.status == 429 && decRa == "121" &&
           (match decRec.cooldown? with | some c => c.untilEpoch == nowT + 121 && c.reason == .usageLimit | none => false) &&
           stDec == "interrupted" && trDec == "remote_quota" && genDec == 2 && liveDec == 0 && errsDec.size == 1)
      s!"r7 dec-quota: fractional Retry-After 120.5 must ceil to 121 and stop mission; http={rDec.status} ra={decRa} st={stDec} tr={trDec} errs={errsDec.size}"

    let tokTr ← seedMission "m-r7-transient" "opencode" "r7-transient-429"
    let rTr ← postProxy mockApp "/v1/chat/completions" tokTr "r7-transient-429"
    let (stTr, trTr, genTr, liveTr, errsTr) ← readMission "m-r7-transient"
    let trRec ← lookupAccountHealthRecord r7Htr "acct-r7-transient"
    check (rTr.status == 429 && stTr == "active" && trTr == "" && genTr == 1 && liveTr == 1 && errsTr.isEmpty &&
           (match trRec.cooldown? with | some c => c.reason == .rateLimit && c.untilEpoch == nowT + maxTransientCooldownSecs | none => false))
      s!"r7 transient R33: plain 429 rate_limit_exceeded must cap cooldown to 120s and keep mission active; http={rTr.status} st={stTr} errs={errsTr.size}"

    -- 7. Live loopback TCP replay: single-target chain hitting a real mock HTTP upstream returning
    --    429 surfaces a mission error in < 5s (well within 1 minute), short-circuits subsequent
    --    requests without re-hitting upstream, and multi-target failover still succeeds.
    let .ok (u429Lfd, u429Port) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "r7 loopback: upstream 429 listen failed")
    let u429Hits ← IO.mkRef (0 : Nat)
    let u429Task ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll u429Lfd 5000 then
        u429Hits.modify (· + 1)
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        let body := "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"quota exceeded\",\"resets_in_seconds\":600}}"
        let respWire := s!"HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\nRetry-After: 600\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}"
        discard <| writeAll ufd respWire.toUTF8 false
        discard <| closeFd ufd
      discard <| closeFd u429Lfd
    let .ok (u200Lfd, u200Port) ← tcpListen "127.0.0.1" 0 4
      | throw (IO.userError "r7 loopback: upstream 200 listen failed")
    let u200Task ← IO.asTask (prio := .dedicated) do
      if let .ok ufd ← tcpAcceptPoll u200Lfd 5000 then
        discard <| pollReadable ufd 2000
        discard <| readStreamChunk ufd 65536
        let body := "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"failover ok\"},\"finish_reason\":\"stop\"}]}"
        let respWire := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}"
        discard <| writeAll ufd respWire.toUTF8 false
        discard <| closeFd ufd
      discard <| closeFd u200Lfd

    let liveHtr ← newProviderHealthTracker 1 2
    let liveCooldowns ← IO.mkRef (#[] : Array AccountCooldown)
    let liveChains ← IO.mkRef #[
      ({
        id := "r7-live-single", name := "R7 Live Single",
        targets := #[{
          accountId := "acct-r7-live-429", provider := "openai",
          baseUrl := s!"http://127.0.0.1:{u429Port}", apiKey := "k-live-429", modelId := "r7-live-model"
        }]
      } : RoutingChain),
      ({
        id := "r7-live-failover", name := "R7 Live Failover",
        targets := #[
          { accountId := "acct-r7-live-429", provider := "openai",
            baseUrl := s!"http://127.0.0.1:{u429Port}", apiKey := "k-live-429", modelId := "r7-live-model" },
          { accountId := "acct-r7-live-200", provider := "openai",
            baseUrl := s!"http://127.0.0.1:{u200Port}", apiKey := "k-live-200", modelId := "r7-live-ok" }
        ]
      } : RoutingChain)
    ]
    let liveApp : CoreAppState := {
      cfg := r7Cfg, store := r7Store, searchIdx? := none,
      managedRef := r7Managed, chainsRef := liveChains,
      proxyCooldownsRef := liveCooldowns, seqRef := r7Seq,
      pacingTracker? := some liveHtr.pacing, healthTracker? := some liveHtr
    }
    let liveNow ← coreEpochSec
    let tokLive1 ← seedMissionAt "m-r7-live-1" "opencode" "r7-live-single" liveNow
    let tokLive2 ← seedMissionAt "m-r7-live-2" "opencode" "r7-live-single" liveNow
    let tokLiveFo ← seedMissionAt "m-r7-live-fo" "opencode" "r7-live-failover" liveNow
    let sendLoopback := fun (bearer model : String) => do
      let .ok (cLfd, cPort) ← tcpListen "127.0.0.1" 0 4
        | throw (IO.userError "r7 loopback: client listen failed")
      let srv ← IO.asTask (prio := .dedicated) do
        if let .ok sfd ← tcpAcceptPoll cLfd 5000 then
          handleClientConn liveApp sfd false
        discard <| closeFd cLfd
      let reqBody := renderCompact (.obj #[("model", .str model), ("messages", .arr #[])])
      let reqWire := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {bearer}\r\nContent-Length: {reqBody.utf8ByteSize}\r\nConnection: close\r\n\r\n{reqBody}"
      let mut respBuf := ByteArray.empty
      if let .ok cfd ← tcpConnect "127.0.0.1" cPort then
        discard <| writeAll cfd reqWire.toUTF8 false
        let mut done := false
        while !done do
          match ← pollReadable cfd 5000 with
          | .ok () =>
            let part ← readStreamChunk cfd 65536
            if part.isEmpty then done := true else respBuf := respBuf ++ part
          | .error _ => done := true
        discard <| closeFd cfd
      let _ := srv.get
      return (String.fromUTF8? respBuf).getD ""

    let tStart ← IO.monoMsNow
    let wire1 ← sendLoopback tokLive1 "r7-live-single"
    let elapsed1 := (← IO.monoMsNow) - tStart
    let (stL1, trL1, genL1, liveL1, errsL1) ← readMission "m-r7-live-1"
    check ((wire1.splitOn "HTTP/1.1 429").length > 1 && elapsed1 < 5000 &&
           stL1 == "interrupted" && trL1 == "remote_quota" && genL1 == 2 && liveL1 == 0 && errsL1.size == 1 &&
           ((errsL1[0]?.getD "").splitOn "acct-r7-live-429").length == 1)
      s!"r7 live 1: first 429 must surface mission error quickly (<5s); elapsed={elapsed1}ms st={stL1} tr={trL1} errs={errsL1.size} wire={(wire1.take 120).toString}"

    -- Second mission hitting the now-cooling single target gets immediate 429 + mission error
    -- without re-hitting the upstream TCP server (`u429Hits == 1`).
    let tStart2 ← IO.monoMsNow
    let wire2 ← sendLoopback tokLive2 "r7-live-single"
    let elapsed2 := (← IO.monoMsNow) - tStart2
    let (stL2, trL2, genL2, liveL2, errsL2) ← readMission "m-r7-live-2"
    check ((wire2.splitOn "HTTP/1.1 429").length > 1 && (wire2.splitOn "usage_limit_reached").length > 1 &&
           elapsed2 < 5000 && stL2 == "interrupted" && trL2 == "remote_quota" && genL2 == 2 && liveL2 == 0 && errsL2.size == 1)
      s!"r7 live 2: pre-cooled single target must immediately surface mission error; elapsed={elapsed2}ms st={stL2} tr={trL2} errs={errsL2.size}"

    -- Multi-target failover chain skips the cooling primary and succeeds on healthy backup.
    let wireFo ← sendLoopback tokLiveFo "r7-live-failover"
    let (stFo, trFo, genFo, liveFo, errsFo) ← readMission "m-r7-live-fo"
    let _ := u429Task.get
    let _ := u200Task.get
    check ((wireFo.splitOn "HTTP/1.1 200").length > 1 && (wireFo.splitOn "failover ok").length > 1 &&
           (← u429Hits.get) == 1 && stFo == "active" && trFo == "" && genFo == 1 && liveFo == 1 && errsFo.isEmpty)
      s!"r7 live failover: cooling primary must fail over to healthy backup with 0 mission errors; hits={← u429Hits.get} st={stFo} errs={errsFo.size} wire={(wireFo.take 120).toString}"

    -- 8. HTTP control API & sync-replay visibility (guards against SQL 3-valued NULL filter
    --    swallowing `error` events without a `reason` field, and missing `terminal_reason` on
    --    `GET /api/control/missions/:id`).
    let .ok r7Admin ← createUserRecord r7Store "r7-admin" "r7-admin-pass-1234" "admin" none none nowIso
      | throw (IO.userError "r7: createUserRecord failed")
    discard <| execParamQuery r7Store.missionsDb
      "UPDATE missions SET owner_user_id=?2 WHERE id=?1;" #["m-r7-live-1", r7Admin.id]
    let r7Jwt := mintSessionTokenV2 r7Cfg.jwtSecret r7Admin.id "admin" r7Admin.sessionEpoch (liveNow + 3600)
    let apiApp := { liveApp with bootstrapAdminId := r7Admin.id }
    let apiGet := fun (path : String) => do
      let raw := s!"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {r7Jwt}\r\n\r\n"
      let .ok req := parseRequest raw.toUTF8 none
        | throw (IO.userError s!"r7: parse GET {path} failed")
      let .ok resp ← dispatchCoreRequest apiApp req liveNow
        | throw (IO.userError s!"r7: unexpected ws on GET {path}")
      return resp
    let m1DetailResp ← apiGet "/api/control/missions/m-r7-live-1"
    let m1DetailBody := (String.fromUTF8? m1DetailResp.body).getD ""
    let .ok m1DetailJv := OrbBin.Json.parse m1DetailBody
      | throw (IO.userError s!"r7: parse mission detail failed: {m1DetailBody}")
    check (m1DetailResp.status == 200 &&
           m1DetailJv.fieldStr? "status" == some "interrupted" &&
           m1DetailJv.fieldStr? "terminal_reason" == some "remote_quota")
      s!"r7 detail API: expected status=interrupted terminal_reason=remote_quota, got http={m1DetailResp.status} body={m1DetailBody}"
    -- Historical `mission_terminal_evidence` must NOT override `missions.terminal_reason` on an
    -- interrupted mission, nor leak `terminal_reason` onto reactivated (`active`) or `completed` turns.
    discard <| execParamQuery r7Store.missionsDb
      ("INSERT INTO mission_terminal_evidence(mission_id,terminal_reason,summary,artifact_ref,verified,evidence,recorded_at) " ++
       "VALUES('m-r7-live-1','completed','prior run','',1,'{}',?1) " ++
       "ON CONFLICT(mission_id) DO UPDATE SET terminal_reason='completed',recorded_at=excluded.recorded_at;") #[nowIso]
    let m1WithHistResp ← apiGet "/api/control/missions/m-r7-live-1"
    let m1WithHistBody := (String.fromUTF8? m1WithHistResp.body).getD ""
    let .ok m1WithHistJv := OrbBin.Json.parse m1WithHistBody
      | throw (IO.userError s!"r7: parse detail with hist evidence failed: {m1WithHistBody}")
    check (m1WithHistResp.status == 200 && m1WithHistJv.fieldStr? "terminal_reason" == some "remote_quota")
      s!"r7 detail API: historical terminal_evidence must not clobber mReason; body={m1WithHistBody}"
    -- Reactivate via `beginMissionRun` -> `terminal_reason` cleared and omitted in JSON detail.
    let .ok _ ← OrbCore.QueueCont.beginMissionRun r7Store "m-r7-live-1" "run-reactivate-1" nowIso 1
      | throw (IO.userError "r7: beginMissionRun reactivation failed")
    let m1ActiveResp ← apiGet "/api/control/missions/m-r7-live-1"
    let m1ActiveBody := (String.fromUTF8? m1ActiveResp.body).getD ""
    let .ok m1ActiveJv := OrbBin.Json.parse m1ActiveBody
      | throw (IO.userError s!"r7: parse reactivated detail failed: {m1ActiveBody}")
    check (m1ActiveResp.status == 200 && m1ActiveJv.fieldStr? "status" == some "active" &&
           (m1ActiveJv.field? "terminal_reason").isNone)
      s!"r7 detail API: reactivated non-goal mission must omit terminal_reason; body={m1ActiveBody}"
    -- Completed non-goal mission with historical evidence must also omit top-level `terminal_reason`,
    -- and a subsequent failed turn must NOT inherit stale `remote_quota`.
    discard <| execParamQuery r7Store.missionsDb
      "UPDATE missions SET status='completed',terminal_reason='' WHERE id='m-r7-live-1';" #[]
    let m1CompResp ← apiGet "/api/control/missions/m-r7-live-1"
    let m1CompBody := (String.fromUTF8? m1CompResp.body).getD ""
    let .ok m1CompJv := OrbBin.Json.parse m1CompBody
      | throw (IO.userError s!"r7: parse completed detail failed: {m1CompBody}")
    check (m1CompResp.status == 200 && m1CompJv.fieldStr? "status" == some "completed" &&
           (m1CompJv.field? "terminal_reason").isNone)
      s!"r7 detail API: completed non-goal mission must omit terminal_reason; body={m1CompBody}"
    discard <| execParamQuery r7Store.missionsDb
      "UPDATE missions SET status='failed',terminal_reason='' WHERE id='m-r7-live-1';" #[]
    let m1FailResp ← apiGet "/api/control/missions/m-r7-live-1"
    let m1FailBody := (String.fromUTF8? m1FailResp.body).getD ""
    let .ok m1FailJv := OrbBin.Json.parse m1FailBody
      | throw (IO.userError s!"r7: parse failed detail failed: {m1FailBody}")
    check (m1FailResp.status == 200 && m1FailJv.fieldStr? "status" == some "failed" &&
           (m1FailJv.field? "terminal_reason").isNone)
      s!"r7 detail API: failed Turn 2 without terminal_reason must not leak historical evidence or stale remote_quota; body={m1FailBody}"

    -- Insert: (a) a resolved hung_node error (no node_api_hangs row -> MUST stay hidden),
    --         (b) an unresolved hung_node error (node_api_hangs strikes=2 -> MUST stay visible),
    --         (c) a non-JSON error payload (MUST stay visible),
    -- alongside the real R7 429 error event (JSON without `reason` field -> MUST stay visible).
    let .ok _ ← execParamQuery r7Store.missionsDb
      "INSERT OR REPLACE INTO node_api_hangs(node_id,incident_id,strikes) VALUES('active-hung-node','inc-r7-1',2);" #[]
      | throw (IO.userError "r7: insert node_api_hangs failed")
    discard <| appendMissionEvent r7Store "m-r7-live-1" "error"
      "{\"reason\":\"hung_node\",\"node_id\":\"resolved-node\",\"message\":\"cleared node hang\"}" nowIso
    discard <| appendMissionEvent r7Store "m-r7-live-1" "error"
      "{\"reason\":\"hung_node\",\"node_id\":\"active-hung-node\",\"message\":\"active node hang\"}" nowIso
    discard <| appendMissionEvent r7Store "m-r7-live-1" "error"
      "plain non-json error text" nowIso
    let m1EventsResp ← apiGet "/api/control/missions/m-r7-live-1/events"
    let m1EventsBody := (String.fromUTF8? m1EventsResp.body).getD ""
    let .ok m1EventsJv := OrbBin.Json.parse m1EventsBody
      | throw (IO.userError s!"r7: parse mission events failed: {m1EventsBody}")
    let m1EvArr := m1EventsJv.asArr?.getD #[]
    let m1ErrEvs := m1EvArr.filter (fun e => e.fieldStr? "event_type" == some "error")
    check (m1EventsResp.status == 200 && m1ErrEvs.size == 3 &&
           (m1EventsBody.splitOn "r7-live-single").length > 1 &&
           (m1EventsBody.splitOn "active node hang").length > 1 &&
           (m1EventsBody.splitOn "plain non-json error text").length > 1 &&
           (m1EventsBody.splitOn "cleared node hang").length == 1)
      s!"r7 events API: expected 3 visible error events (R7 + unresolved hung_node + non-JSON) and resolved hung_node hidden; http={m1EventsResp.status} errCount={m1ErrEvs.size} body={m1EventsBody}"
    let .ok (replayFrames, _, replayLagged) ← queryMissionSyncReplayFrames r7Store "m-r7-live-1" (some 0)
      | throw (IO.userError "r7: queryMissionSyncReplayFrames failed")
    let replayJoined := String.intercalate "\n" replayFrames.toList
    check (!replayLagged && replayFrames.size == 3 &&
           (replayJoined.splitOn "r7-live-single").length > 1 &&
           (replayJoined.splitOn "active node hang").length > 1 &&
           (replayJoined.splitOn "plain non-json error text").length > 1 &&
           (replayJoined.splitOn "cleared node hang").length == 1)
      s!"r7 sync replay: expected 3 visible error frames and resolved hung_node hidden; count={replayFrames.size} frames={replayJoined}"
  finally
    closeCoreStore r7Store
    discard <| (IO.FS.removeDirAll r7Root).toBaseIO

end OrbCore.ProxyRoutingTests
