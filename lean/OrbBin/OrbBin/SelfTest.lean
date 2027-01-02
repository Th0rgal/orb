/-
  OrbBin.SelfTest: End-to-End Verification Suite (`orb-bin-test`) for Wave 1 Companion Binaries.
-/
import OrbBin.Spec
import OrbBin.MutantSuite
import OrbBin.PosixExt
import OrbBin.Json
import OrbBin.HttpClient
import OrbBin.McpCatalog
import OrbBin.McpRegistry
import OrbBin.StdioMcpServer
import OrbBin.FidoAgentProxyMain
import OrbBin.PrivdShared
import OrbBin.PrivdMain
import OrbBin.MeshCli
import OrbBin.PalomaCtlMain
import OrbBin.SandboxedMcpMain
import OrbBin.WorkspaceMcpMain
import OrbBin.DesktopMcpMain
import OrbBin.AutomationMcpMain
import OrbBin.GitWorkspace
import OrbBin.ClaudeControl

namespace OrbBin.SelfTest

open OrbBin.Spec
open OrbBin.PosixExt
open OrbBin.Json
open OrbBin.HttpClient
open OrbBin.StdioMcpServer
open OrbBin.FidoAgentProxy
open OrbBin.PrivdShared
open OrbBin.Privd
open OrbBin.MeshCli
open OrbBin.PalomaCtl
open OrbBin.SandboxedMcp
open OrbBin.WorkspaceMcp
open OrbBin.GitWorkspace
open OrbBin.ClaudeControl

private def assertEq {α : Type} [BEq α] [Repr α] (label : String) (got expected : α) : IO Unit := do
  if got != expected then
    throw <| IO.userError s!"FAIL [{label}]: got {repr got}, expected {repr expected}"
  IO.println s!"  [OK] {label}"

private def isErr {ε α : Type} : Except ε α → Bool
  | .error _ => true
  | .ok _ => false

private def assertTrue (label : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw <| IO.userError s!"FAIL [{label}]: expected true"
  IO.println s!"  [OK] {label}"

private def runR7bMcpAndPrivdTests (tmpDir : System.FilePath) : IO Unit := do
  IO.println "--- R7-B / R7-C: SM-22 Control MCP Outcome, Stdio MCP Lifecycle & orb-privd TOCTOU ---"

  -- 1. SM-22 Control MCP `receipt_settled` vs `action_outcome`
  assertEq "verifyMcpActionOutcome reconciliation_required is settled (259) and never accepted"
    (verifyMcpActionOutcome 4 1 4 0 0) 259
  assertEq "verifyMcpActionOutcome transportDropped forces reconciliation_required (259)"
    (verifyMcpActionOutcome 2 1 2 1 1) 259
  assertEq "verifyMcpActionOutcome accepted:\"unknown\" forces reconciliation_required (259)"
    (verifyMcpActionOutcome 2 3 2 0 1) 259
  assertEq "verifyMcpActionOutcome pre-commit rejected permits fresh retry (16777474)"
    (verifyMcpActionOutcome 3 2 3 0 0) 16777474
  assertEq "verifyMcpActionOutcome accepted completed with result is 65793"
    (verifyMcpActionOutcome 2 0 2 0 1) 65793

  let recReceipt := JVal.obj #[
    ("action_id", .str "11111111-1111-4111-8111-111111111111"),
    ("state", .str "reconciliation_required"),
    ("accepted", .str "unknown")
  ]
  let clsRec := classifyMcpActionReceipt recReceipt false
  assertEq "classifyMcpActionReceipt reconciliation_required settled=true" clsRec.receiptSettled true
  assertEq "classifyMcpActionReceipt reconciliation_required durableSuccess=false" clsRec.durableSuccess false
  assertEq "classifyMcpActionReceipt reconciliation_required mayRetryFreshKey=false" clsRec.mayRetryFreshKey false
  assertEq "classifyMcpActionReceipt reconciliation_required outcome" clsRec.outcome .uncertainReconciliationRequired

  let dropReceipt := JVal.obj #[
    ("error", .obj #[("code", .str "transport_unavailable"), ("accepted", .str "unknown")])
  ]
  let clsDrop := classifyMcpActionReceipt dropReceipt true
  assertEq "classifyMcpActionReceipt dropped mutation outcome" clsDrop.outcome .uncertainReconciliationRequired
  assertEq "classifyMcpActionReceipt dropped mutation mayRetryFreshKey=false" clsDrop.mayRetryFreshKey false

  let okReceipt := JVal.obj #[
    ("action_id", .str "22222222-2222-4222-8222-222222222222"),
    ("state", .str "completed"),
    ("result", .obj #[("mission_id", .str "33333333-3333-4333-8333-333333333333")])
  ]
  let clsOk := classifyMcpActionReceipt okReceipt false
  assertEq "classifyMcpActionReceipt Core completed receipt outcome" clsOk.outcome .accepted
  assertEq "classifyMcpActionReceipt Core completed receipt durableSuccess=true" clsOk.durableSuccess true

  let batchPayload := JVal.obj #[("receipts", .arr #[okReceipt, recReceipt])]
  let normBatch := normalizeWaitActionsResult batchPayload false
  assertEq "normalizeWaitActionsResult batch receipt_settled=true"
    (normBatch.fieldBool? "receipt_settled") (some true)
  assertEq "normalizeWaitActionsResult batch all_succeeded=false when any needs reconciliation"
    (normBatch.fieldBool? "all_succeeded") (some false)
  assertEq "normalizeWaitActionsResult batch reconciliation_required=true"
    (normBatch.fieldBool? "reconciliation_required") (some true)
  assertEq "normalizeWaitActionsResult batch action_outcome"
    (normBatch.fieldStr? "action_outcome") (some "reconciliation_required")

  -- 1b. Boolean / non-string `accepted` tags never count as durable acceptance
  let boolFalseReceipt := JVal.obj #[
    ("accepted", .bool false),
    ("result", .obj #[])
  ]
  let clsBoolFalse := classifyMcpActionReceipt boolFalseReceipt false
  assertEq "parseAcceptedTag bool false is rejected tag 2" (parseAcceptedTag boolFalseReceipt) 2
  assertEq "classifyMcpActionReceipt accepted:false + result is rejected" clsBoolFalse.outcome .rejected
  assertEq "classifyMcpActionReceipt accepted:false durableSuccess=false" clsBoolFalse.durableSuccess false
  let boolTrueReceipt := JVal.obj #[
    ("accepted", .bool true),
    ("result", .obj #[("ok", .bool true)])
  ]
  let clsBoolTrue := classifyMcpActionReceipt boolTrueReceipt false
  assertEq "parseAcceptedTag bool true is accepted tag 1" (parseAcceptedTag boolTrueReceipt) 1
  assertEq "classifyMcpActionReceipt accepted:true + result is accepted" clsBoolTrue.outcome .accepted
  let numAcceptedReceipt := JVal.obj #[("accepted", .nat 1), ("result", .obj #[])]
  assertEq "parseAcceptedTag numeric accepted is non-canonical tag 4" (parseAcceptedTag numAcceptedReceipt) 4
  assertEq "classifyMcpActionReceipt numeric accepted is rejected"
    (classifyMcpActionReceipt numAcceptedReceipt false).outcome .rejected
  let errBoolReceipt := JVal.obj #[("error", .obj #[("accepted", .bool false), ("message", .str "no")])]
  assertEq "parseAcceptedTag error.accepted bool false is tag 2" (parseAcceptedTag errBoolReceipt) 2
  assertEq "classifyMcpActionReceipt error.accepted=false is rejected"
    (classifyMcpActionReceipt errBoolReceipt false).outcome .rejected
  let core400 := JVal.obj #[
    ("ok", .bool false),
    ("error", .obj #[
      ("code", .str "invalid_json"),
      ("message", .str "Malformed JSON body"),
      ("accepted", .str "no"),
      ("retryable", .bool false)
    ])
  ]
  let cls400 := classifyMcpActionReceipt (JVal.obj #[("error", core400.fieldOrNull "error")]) false
  assertEq "Core HTTP 400 JSON stays rejected pre-commit" cls400.outcome .rejected
  assertEq "Core HTTP 400 JSON mayRetryFreshKey=true" cls400.mayRetryFreshKey true
  let preflightErr := JVal.obj #[("error", .obj #[("code", .str "preflight_failed"), ("accepted", .str "no")])]
  let clsPre := classifyMcpActionReceipt preflightErr false
  assertEq "pre-send token failure accepted:no is rejected" clsPre.outcome .rejected
  assertTrue "pre-send token failure is not reconciliation_required"
    (clsPre.outcome != .uncertainReconciliationRequired)
  let midFlight := JVal.obj #[("error", .obj #[("code", .str "transport_unavailable"), ("accepted", .str "unknown")])]
  let clsMid := classifyMcpActionReceipt midFlight true
  assertEq "mid-flight socket drop is reconciliation_required" clsMid.outcome .uncertainReconciliationRequired
  assertEq "mid-flight socket drop may_retry_fresh_key=false" clsMid.mayRetryFreshKey false

  -- 1c. Live `McpClient.handleRpc` end-to-end tests: HTTP 400 vs pre-send failure vs mid-flight socket drop
  let (coreListenFd, corePort) ← match (← LeanSys.Posix.tcpListen "127.0.0.1" 0 16) with
    | .ok pair => pure pair
    | .error e => throw <| IO.userError s!"tcpListen mock core failed: {e}"
  let coreBaseUrl := s!"http://127.0.0.1:{corePort}"
  let validTok := "mcp1.01234567-89ab-4def-8123-456789abcdef.secret"
  let futureExp : Int := Int.ofNat ((← nowEpoch).toNat + 3600)
  let mkLiveClient (tok : String) (tokenFile? : Option System.FilePath) (primeCache : Bool) : IO McpClient := do
    match (← McpClient.create coreBaseUrl tok tokenFile? "executor" none none none none (some (tmpDir / "mcp-secrets").toString) none) with
    | .error e => throw <| IO.userError s!"McpClient.create failed: {e}"
    | .ok c =>
      if primeCache then
        c.sessionLock.atomically (set (some (tok, futureExp)))
      pure c

  -- (a) Core HTTP 400 JSON error on mutating `tools/call` -> accepted:"no", action_outcome=="rejected"
  let srv400Task ← IO.asTask do
    match (← LeanSys.Posix.tcpAcceptPoll coreListenFd 5000) with
    | .error _ => pure false
    | .ok cfd =>
      let _ ← LeanSys.Posix.readStreamChunk cfd 8192
      let body400 := "{\"ok\":false,\"error\":{\"code\":\"invalid_json\",\"message\":\"Bad args\",\"accepted\":\"no\",\"retryable\":false}}"
      let resp400 := s!"HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: {body400.utf8ByteSize}\r\nConnection: close\r\n\r\n{body400}"
      let _ ← LeanSys.Posix.writeAll cfd resp400.toUTF8
      let _ ← LeanSys.Posix.closeFd cfd
      pure true
  let liveClient ← mkLiveClient validTok none true
  let cancelRef1 ← IO.mkRef false
  let rpc400 ← liveClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 10),
    ("method", .str "tools/call"),
    ("params", .obj #[
      ("name", .str "start_mission"),
      ("arguments", .obj #[("title", .str "t"), ("prompt", .str "p"), ("idempotency_key", .str "k-400")])
    ])
  ]) cancelRef1
  let _ ← IO.ofExcept srv400Task.get
  let res400 := rpc400.fieldOrNull "result"
  let sc400 := res400.fieldOrNull "structuredContent"
  assertEq "Live mutating HTTP 400 sets isError=true" (res400.fieldBool? "isError") (some true)
  assertEq "Live mutating HTTP 400 error.accepted == no" ((sc400.fieldOrNull "error").fieldStr? "accepted") (some "no")
  assertEq "Live mutating HTTP 400 action_outcome == rejected" (sc400.fieldStr? "action_outcome") (some "rejected")
  assertEq "Live mutating HTTP 400 may_retry_fresh_key == true" (sc400.fieldBool? "may_retry_fresh_key") (some true)

  -- (b) Pre-send token/preflight failure on mutating `tools/call` -> accepted:"no" (NOT reconciliation_required),
  --     and read-only tool failure never synthesizes mutation lockout fields
  let missingClient ← mkLiveClient "" (some (tmpDir / "does-not-exist.tok")) false
  let cancelRef2 ← IO.mkRef false
  let rpcPreMut ← missingClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 11),
    ("method", .str "tools/call"),
    ("params", .obj #[
      ("name", .str "start_mission"),
      ("arguments", .obj #[("title", .str "t"), ("prompt", .str "p"), ("idempotency_key", .str "k-pre")])
    ])
  ]) cancelRef2
  let scPreMut := (rpcPreMut.fieldOrNull "result").fieldOrNull "structuredContent"
  assertEq "Live mutating pre-send failure error.accepted == no"
    ((scPreMut.fieldOrNull "error").fieldStr? "accepted") (some "no")
  assertEq "Live mutating pre-send failure action_outcome == rejected"
    (scPreMut.fieldStr? "action_outcome") (some "rejected")
  assertTrue "Live mutating pre-send failure is never reconciliation_required"
    ((scPreMut.fieldStr? "action_outcome") != some "reconciliation_required")

  let rpcPreRo ← missingClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 12),
    ("method", .str "tools/call"),
    ("params", .obj #[
      ("name", .str "get_mission"),
      ("arguments", .obj #[("mission_id", .str "01234567-89ab-4def-8123-456789abcdef")])
    ])
  ]) cancelRef2
  let scPreRo := (rpcPreRo.fieldOrNull "result").fieldOrNull "structuredContent"
  assertTrue "Read-only preflight failure omits mutation action_outcome"
    (scPreRo.fieldStr? "action_outcome").isNone
  assertTrue "Read-only preflight failure omits accepted lockout tag"
    ((scPreRo.fieldOrNull "error").field? "accepted").isNone

  -- (c) Mid-flight socket drop after request write on mutating `tools/call` -> reconciliation_required
  let srvDropTask ← IO.asTask do
    match (← LeanSys.Posix.tcpAcceptPoll coreListenFd 5000) with
    | .error _ => pure false
    | .ok cfd =>
      let _ ← LeanSys.Posix.readStreamChunk cfd 8192
      let _ ← LeanSys.Posix.closeFd cfd
      pure true
  let rpcDrop ← liveClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 13),
    ("method", .str "tools/call"),
    ("params", .obj #[
      ("name", .str "start_mission"),
      ("arguments", .obj #[("title", .str "t"), ("prompt", .str "p"), ("idempotency_key", .str "k-drop")])
    ])
  ]) cancelRef1
  let _ ← IO.ofExcept srvDropTask.get
  let scDrop := (rpcDrop.fieldOrNull "result").fieldOrNull "structuredContent"
  assertEq "Live mutating mid-flight socket drop action_outcome == reconciliation_required"
    (scDrop.fieldStr? "action_outcome") (some "reconciliation_required")
  assertEq "Live mutating mid-flight socket drop error.accepted == unknown"
    ((scDrop.fieldOrNull "error").fieldStr? "accepted") (some "unknown")
  assertEq "Live mutating mid-flight socket drop may_retry_fresh_key == false"
    (scDrop.fieldBool? "may_retry_fresh_key") (some false)

  -- (d) Live settled `start_mission` / `resume_mission` / `cancel_mission` / `send_message_to_mission` / `schedule_wakeup`
  --     receipts (status:"completed" + result) and pending (`state:"accepted"`, `status:"accepted"`) receipts via `McpClient.handleRpc`
  for (idx, toolName, midStatus, rKey) in #[
      (14, "start_mission", "awaiting_user", "k-start-ok"),
      (15, "resume_mission", "active", "k-resume-ok"),
      (16, "cancel_mission", "cancelled", "k-cancel-ok"),
      (17, "send_message_to_mission", "awaiting_user", "k-send-ok"),
      (18, "schedule_wakeup", "awaiting_user", "k-wake-ok")] do
    let srvOkTask ← IO.asTask do
      match (← LeanSys.Posix.tcpAcceptPoll coreListenFd 5000) with
      | .error _ => pure false
      | .ok cfd =>
        let _ ← LeanSys.Posix.readStreamChunk cfd 8192
        let resPayload := s!"\{\"mission_id\":\"m-r5-1\",\"status\":\"{midStatus}\"}"
        let bodyOk :=
          s!"\{\"ok\":true,\"result\":\{\"mission_id\":\"m-r5-1\",\"status\":\"completed\",\"action_id\":\"a-{idx}\",\"tool_name\":\"{toolName}\",\"state\":\"succeeded\",\"accepted\":\"yes\",\"result\":{resPayload}}}"
        let respOk := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {bodyOk.utf8ByteSize}\r\nConnection: close\r\n\r\n{bodyOk}"
        let _ ← LeanSys.Posix.writeAll cfd respOk.toUTF8
        let _ ← LeanSys.Posix.closeFd cfd
        pure true
    let rpcOk ← liveClient.handleRpc (.obj #[
      ("jsonrpc", .str "2.0"),
      ("id", .nat idx),
      ("method", .str "tools/call"),
      ("params", .obj #[
        ("name", .str toolName),
        ("arguments", .obj #[("mission_id", .str "m-r5-1"), ("title", .str "t"), ("prompt", .str "p"), ("content", .str "c"), ("reason", .str "r"), ("delay_seconds", .nat 60), ("idempotency_key", .str rKey)])
      ])
    ]) cancelRef1
    let _ ← IO.ofExcept srvOkTask.get
    let resOk := rpcOk.fieldOrNull "result"
    let scOk := resOk.fieldOrNull "structuredContent"
    assertEq s!"Live {toolName} success sets isError=false" (resOk.fieldBool? "isError") (some false)
    assertEq s!"Live {toolName} success action_outcome == accepted" (scOk.fieldStr? "action_outcome") (some "accepted")
    assertEq s!"Live {toolName} success durable_success == true" (scOk.fieldBool? "durable_success") (some true)
    assertEq s!"Live {toolName} success receipt_settled == true" (scOk.fieldBool? "receipt_settled") (some true)
    assertEq s!"Live {toolName} success may_retry_fresh_key == false" (scOk.fieldBool? "may_retry_fresh_key") (some false)
    assertEq s!"Live {toolName} success preserves result.status == {midStatus}"
      ((scOk.fieldOrNull "result").fieldStr? "status") (some midStatus)

  let srvPendTask ← IO.asTask do
    match (← LeanSys.Posix.tcpAcceptPoll coreListenFd 5000) with
    | .error _ => pure false
    | .ok cfd =>
      let _ ← LeanSys.Posix.readStreamChunk cfd 8192
      let bodyPend :=
        "{\"ok\":true,\"result\":{\"action_id\":\"a-pend-1\",\"accepted\":\"yes\",\"state\":\"accepted\",\"status\":\"accepted\",\"tool_name\":\"spawn_managed_machine\",\"result\":{},\"next_tool\":\"get_action\"}}"
      let respPend := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {bodyPend.utf8ByteSize}\r\nConnection: close\r\n\r\n{bodyPend}"
      let _ ← LeanSys.Posix.writeAll cfd respPend.toUTF8
      let _ ← LeanSys.Posix.closeFd cfd
      pure true
  let rpcPend ← liveClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 19),
    ("method", .str "tools/call"),
    ("params", .obj #[
      ("name", .str "spawn_managed_machine"),
      ("arguments", .obj #[("idempotency_key", .str "k-pend")])
    ])
  ]) cancelRef1
  let _ ← IO.ofExcept srvPendTask.get
  let resPend := rpcPend.fieldOrNull "result"
  let scPend := resPend.fieldOrNull "structuredContent"
  assertEq "Live pending receipt sets isError=false" (resPend.fieldBool? "isError") (some false)
  assertEq "Live pending receipt action_outcome == pending" (scPend.fieldStr? "action_outcome") (some "pending")
  assertEq "Live pending receipt durable_success == false" (scPend.fieldBool? "durable_success") (some false)
  assertEq "Live pending receipt receipt_settled == false" (scPend.fieldBool? "receipt_settled") (some false)
  assertEq "Live pending receipt may_retry_fresh_key == false" (scPend.fieldBool? "may_retry_fresh_key") (some false)

  let srvCancelTask ← IO.asTask do
    match (← LeanSys.Posix.tcpAcceptPoll coreListenFd 5000) with
    | .error _ => pure false
    | .ok cfd =>
      let _ ← LeanSys.Posix.readStreamChunk cfd 8192
      let bodyCancel :=
        "{\"ok\":true,\"result\":{\"action_id\":\"a-pend-1\",\"cancelled\":true,\"state\":\"cancelled\",\"accepted\":\"yes\"}}"
      let respCancel := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {bodyCancel.utf8ByteSize}\r\nConnection: close\r\n\r\n{bodyCancel}"
      let _ ← LeanSys.Posix.writeAll cfd respCancel.toUTF8
      let _ ← LeanSys.Posix.closeFd cfd
      pure true
  let rpcCancel ← liveClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 20),
    ("method", .str "tools/call"),
    ("params", .obj #[
      ("name", .str "cancel_action"),
      ("arguments", .obj #[("action_id", .str "a-pend-1"), ("idempotency_key", .str "k-can-1")])
    ])
  ]) cancelRef1
  let _ ← IO.ofExcept srvCancelTask.get
  let resCancel := rpcCancel.fieldOrNull "result"
  let scCancel := resCancel.fieldOrNull "structuredContent"
  assertEq "Live cancel_action sets isError=false" (resCancel.fieldBool? "isError") (some false)
  assertEq "Live cancel_action preserves cancelled == true" (scCancel.fieldBool? "cancelled") (some true)
  assertEq "Live cancel_action preserves state == cancelled" (scCancel.fieldStr? "state") (some "cancelled")

  let _ ← LeanSys.Posix.closeFd coreListenFd

  -- 2. Generation-fenced external stdio MCP lifecycle + `/proc/<pid>/stat` start-ticks reaping
  assertEq "verifyMcpStdioLifecycleStep stale generation event ignored without reap"
    (verifyMcpStdioLifecycleStep 2 5 4 0 1) (65536 + 2)
  assertEq "verifyMcpStdioLifecycleStep current child exit transitions Connected->Disconnected + mustReap"
    (verifyMcpStdioLifecycleStep 2 5 5 1 1) 256
  assertEq "verifyMcpStdioLifecycleStep Connecting handshake failure transitions Connecting->Errored + mustReap"
    (verifyMcpStdioLifecycleStep 1 5 5 0 0) (256 + 3)
  let parsedStat := OrbBin.McpRegistry.parseProcStatContent
    "4242 (mcp server (v2)) S 1 4242 4242 0 -1 4194304 10 0 0 0 1 2 0 0 20 0 1 0 987654321 1234 56\n"
  assertEq "parseProcStatContent handles spaces & parens in comm (actualStartTicks)"
    parsedStat.actualStartTicks 987654321
  assertEq "parseProcStatContent handles spaces & parens in comm (procReadError=0)"
    parsedStat.procReadError 0
  let obsLive2000 : OrbBin.McpRegistry.ProcStatObservation :=
    { procMissing := 0, procReadError := 0, isZombieOrDeadState := 0, fieldsAfterComm := 22, actualStartTicks := 2000 }
  let obsLive1000 : OrbBin.McpRegistry.ProcStatObservation :=
    { procMissing := 0, procReadError := 0, isZombieOrDeadState := 0, fieldsAfterComm := 22, actualStartTicks := 1000 }
  assertEq "classifyChildLiveness refuses PID-reused foreign startTicks"
    (OrbBin.McpRegistry.classifyChildLiveness 4242 1000 obsLive2000) 0
  assertEq "classifyChildLiveness confirms matching live startTicks"
    (OrbBin.McpRegistry.classifyChildLiveness 4242 1000 obsLive1000) 1

  let mcpGoodScript := tmpDir / "mock-mcp-good.sh"
  IO.FS.writeFile mcpGoodScript
    "#!/bin/sh\nread init_line\nprintf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2024-11-05\"}}'\nread list_line\nprintf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"demo_tool\"}]}}'\nsleep 5\n"
  let mcpBadScript := tmpDir / "mock-mcp-bad.sh"
  IO.FS.writeFile mcpBadScript
    "#!/bin/sh\nread init_line\nprintf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2024-11-05\"}}'\nread list_line\nprintf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32000,\"message\":\"boom\"}}'\n"

  let reg ← OrbBin.McpRegistry.McpStdioRegistry.new
  let st1 ← OrbBin.McpRegistry.connect reg "ext" "/bin/sh" #[mcpGoodScript.toString]
  assertEq "McpStdioRegistry connect 1 reaches connected" st1 OrbBin.McpRegistry.McpConnState.connected
  let (gen1, pid1?, ticks1) ← match (← OrbBin.McpRegistry.getEntry? reg "ext") with
    | some ent =>
      assertEq "McpStdioRegistry gen1 == 1" ent.generation 1
      assertEq "McpStdioRegistry entry connected" ent.state OrbBin.McpRegistry.McpConnState.connected
      pure (ent.generation, ent.child?.map (·.pid), (ent.child?.map (·.startTicks)).getD 0)
    | none => throw <| IO.userError "missing ext entry"
  -- Reconnect increments generation and reaps gen1's process group
  let st2 ← OrbBin.McpRegistry.connect reg "ext" "/bin/sh" #[mcpGoodScript.toString]
  assertEq "McpStdioRegistry connect 2 reaches connected" st2 OrbBin.McpRegistry.McpConnState.connected
  let gen2 ← match (← OrbBin.McpRegistry.getEntry? reg "ext") with
    | some ent =>
      assertEq "McpStdioRegistry gen2 == 2" ent.generation 2
      pure ent.generation
    | none => throw <| IO.userError "missing ext entry after reconnect"
  -- Late child-exit callback from stale gen1 must be fenced (ignored)
  OrbBin.McpRegistry.noteChildExit reg "ext" gen1
  match (← OrbBin.McpRegistry.getEntry? reg "ext") with
  | some ent => assertEq "Stale generation exit leaves gen2 connected" ent.state OrbBin.McpRegistry.McpConnState.connected
  | none => throw <| IO.userError "missing ext entry after stale exit"
  if let some p1 := pid1? then
    let obs1 ← OrbBin.McpRegistry.observeProcStat p1
    let live1 := OrbBin.McpRegistry.classifyChildLiveness p1 ticks1 obs1
    assertEq "Replaced gen1 child was reaped" live1 0
  -- Current-generation exit transitions Connected -> Disconnected & reaps child
  OrbBin.McpRegistry.noteChildExit reg "ext" gen2
  match (← OrbBin.McpRegistry.getEntry? reg "ext") with
  | some ent =>
    assertEq "Current generation exit transitions to disconnected" ent.state OrbBin.McpRegistry.McpConnState.disconnected
    assertTrue "Current generation exit clears child reference" ent.child?.isNone
  | none => throw <| IO.userError "missing ext entry after active exit"

  let stBad ← OrbBin.McpRegistry.connect reg "bad" "/bin/sh" #[mcpBadScript.toString]
  assertEq "Handshake tools/list error moves entry to errored" stBad OrbBin.McpRegistry.McpConnState.errored
  match (← OrbBin.McpRegistry.getEntry? reg "bad") with
  | some ent =>
    assertEq "Failed handshake leaves entry in errored state" ent.state OrbBin.McpRegistry.McpConnState.errored
    assertTrue "Failed handshake reaps child reference" ent.child?.isNone
  | none => throw <| IO.userError "missing bad entry"

  -- (e) Wedged stdio MCP child (partial bytes without `\n`, sleeps) times out promptly and is reaped (`killSig pid 0 != 0`)
  let wedgePidFile := tmpDir / "wedge-mcp.pid"
  let mcpWedgeScript := tmpDir / "mock-mcp-wedge.sh"
  IO.FS.writeFile mcpWedgeScript (
    "#!/bin/sh\necho $$ > '" ++ wedgePidFile.toString ++ "'\n" ++
    "read init_line\nprintf '%s' '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":'\nsleep 30\n"
  )
  let tWedge0 ← IO.monoMsNow
  let stWedge ← OrbBin.McpRegistry.connect reg "wedged" "/bin/sh" #[mcpWedgeScript.toString] 180
  let tWedge1 ← IO.monoMsNow
  assertTrue "Wedged stdio MCP connect times out promptly (< 2500ms)" (tWedge1 - tWedge0 < 2500)
  assertTrue "Wedged stdio MCP connect is non-connected" (stWedge != OrbBin.McpRegistry.McpConnState.connected)
  match (← OrbBin.McpRegistry.getEntry? reg "wedged") with
  | some ent =>
    assertTrue "Wedged stdio MCP entry clears child reference" ent.child?.isNone
  | none => throw <| IO.userError "missing wedged entry"
  let wedgePidStr := (← IO.FS.readFile wedgePidFile).trimAscii.toString
  let some wedgePidNat := wedgePidStr.toNat?
    | throw <| IO.userError s!"invalid wedge pid: {wedgePidStr}"
  let wedgeAliveRc ← killSig (Int64.ofNat wedgePidNat) 0
  assertTrue "Wedged stdio MCP child process was deterministically reaped" (wedgeAliveRc != 0)

  -- (f) Concurrent `McpRegistry.connect` calls on same server name serialize cleanly without orphan processes
  let concLogFile := tmpDir / "conc-mcp.pids"
  IO.FS.writeFile concLogFile ""
  let mcpConcScript := tmpDir / "mock-mcp-conc.sh"
  IO.FS.writeFile mcpConcScript (
    "#!/bin/sh\necho $$ >> '" ++ concLogFile.toString ++ "'\n" ++
    "read init_line\nprintf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2024-11-05\"}}'\n" ++
    "read list_line\nprintf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"echo_val\",\"description\":\"echo\"}]}}'\n" ++
    "while read req_line; do\n  printf '%s\\n' '{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"echoed\":\"ok-from-stdio\"}}'\ndone\n"
  )
  let concT1 ← IO.asTask (OrbBin.McpRegistry.connect reg "conc" "/bin/sh" #[mcpConcScript.toString] 2000)
  let concT2 ← IO.asTask (OrbBin.McpRegistry.connect reg "conc" "/bin/sh" #[mcpConcScript.toString] 2000)
  let concR1 ← IO.ofExcept concT1.get
  let concR2 ← IO.ofExcept concT2.get
  assertEq "Concurrent connect 1 reaches connected" concR1 OrbBin.McpRegistry.McpConnState.connected
  assertEq "Concurrent connect 2 reaches connected" concR2 OrbBin.McpRegistry.McpConnState.connected
  let activeConcPid ← match (← OrbBin.McpRegistry.getEntry? reg "conc") with
    | some ent =>
      assertEq "Concurrent connect reaches generation 2" ent.generation 2
      assertEq "Concurrent connect final state connected" ent.state OrbBin.McpRegistry.McpConnState.connected
      match ent.child? with
      | some ch => pure ch.rawPid
      | none => throw <| IO.userError "missing active child after concurrent connect"
    | none => throw <| IO.userError "missing conc entry"
  let spawnedLines := ((← IO.FS.readFile concLogFile).splitOn "\n").filterMap (fun l => l.trimAscii.toString.toNat?)
  assertEq "Concurrent connects spawned 2 sequential generations" spawnedLines.length 2
  for spPid in spawnedLines do
    let p64 := Int64.ofNat spPid
    if p64 != activeConcPid then
      let rc ← killSig p64 0
      assertTrue "Superseded concurrent child process was reaped" (rc != 0)
  OrbBin.McpRegistry.shutdownAll reg
  let postShutRc ← killSig activeConcPid 0
  assertTrue "shutdownAll reaped active concurrent child" (postShutRc != 0)

  -- Live `McpClient.handleRpc` stdio MCP integration (`tools/list` + namespaced `tools/call` + `shutdown`)
  let missionUuid := "11111111-2222-4333-8444-555555555555"
  let cacheFile := tmpDir / "mcp-preflight-cache.json"
  let capsPayload := JVal.obj #[
    ("contract_version", .str contractVersion),
    ("identity", .obj #[("mission_id", .str missionUuid), ("role", .str "executor"), ("session_id", .str missionUuid)]),
    ("tools", .arr #[.obj #[("name", .str "get_mission"), ("description", .str "core tool")]])
  ]
  let wrCache ← writePreflightCache cacheFile missionUuid "executor" validTok futureExp capsPayload
  assertTrue "writePreflightCache succeeds" wrCache.isOk
  let extClient ← match (← McpClient.create "http://127.0.0.1:1" validTok none "executor" (some missionUuid) none none none (some (tmpDir / "ext-sec").toString) (some cacheFile)) with
    | .ok c => pure c
    | .error e => throw <| IO.userError s!"extClient create: {e}"
  let stExtLive ← OrbBin.McpRegistry.connect extClient.stdioRegistry "helper" "/bin/sh" #[mcpConcScript.toString] 2000
  assertEq "extClient.stdioRegistry connect connected" stExtLive OrbBin.McpRegistry.McpConnState.connected
  let extPid ← match (← OrbBin.McpRegistry.getEntry? extClient.stdioRegistry "helper") with
    | some ent =>
      match ent.child? with
      | some ch => pure ch.rawPid
      | none => throw <| IO.userError "missing helper child"
    | none => throw <| IO.userError "missing helper entry"
  let cancelExt ← IO.mkRef false
  let listRpc ← extClient.handleRpc (.obj #[("jsonrpc", .str "2.0"), ("id", .nat 20), ("method", .str "tools/list")]) cancelExt
  let listedTools := ((listRpc.fieldOrNull "result").fieldArr? "tools").getD #[]
  assertTrue "McpClient tools/list includes namespaced helper.echo_val"
    (listedTools.any (fun t => t.fieldStr? "name" == some "helper.echo_val"))
  let callExtRpc ← extClient.handleRpc (.obj #[
    ("jsonrpc", .str "2.0"),
    ("id", .nat 21),
    ("method", .str "tools/call"),
    ("params", .obj #[("name", .str "helper.echo_val"), ("arguments", .obj #[("x", .nat 1)])])
  ]) cancelExt
  let callExtRes := callExtRpc.fieldOrNull "result"
  assertEq "Namespaced stdio tools/call isError=false" (callExtRes.fieldBool? "isError") (some false)
  assertEq "Namespaced stdio tools/call returns structuredContent"
    ((callExtRes.fieldOrNull "structuredContent").fieldStr? "echoed") (some "ok-from-stdio")
  extClient.shutdown
  let extAfterShut ← killSig extPid 0
  assertTrue "extClient.shutdown reaps stdio child" (extAfterShut != 0)

  -- 3. `orb-privd` TOCTOU (`verifyPrivdToctouStep`) & reply enforcement tests
  let tSelf := targetIdWord (normalizeTargetLabel "self" "node-alpha")
  let tHost := targetIdWord (normalizeTargetLabel "node-alpha" "node-alpha")
  let tOther := targetIdWord (normalizeTargetLabel "node-beta" "node-alpha")
  assertEq "normalizeTargetLabel maps self to hostLabel" tSelf tHost
  let d1 := commandDigestU64 #["/bin/ls", "-la"] "/root"
  let d2 := commandDigestU64 #["/bin/rm", "-rf", "/tmp/x"] "/root"
  let l1 := leaseEpochWord "orb-jit-tok-1" "grant-1"
  assertEq "verifyPrivdToctouStep admits matching lease/target/digest"
    (verifyPrivdToctouStep 3 0 tSelf tHost l1 l1 100 200 d1 d1 1 1) 257
  assertEq "verifyPrivdToctouStep blocks bunker mode (513)"
    (verifyPrivdToctouStep 3 1 tSelf tHost l1 l1 100 200 d1 d1 1 1) 513
  assertEq "verifyPrivdToctouStep blocks expired lease (515)"
    (verifyPrivdToctouStep 3 0 tSelf tHost l1 l1 200 200 d1 d1 1 1) 515
  assertEq "verifyPrivdToctouStep blocks swapped lease epoch (516)"
    (verifyPrivdToctouStep 3 0 tSelf tHost l1 (l1 + 1) 100 200 d1 d1 1 1) 516
  assertEq "verifyPrivdToctouStep blocks target drift (517)"
    (verifyPrivdToctouStep 3 0 tSelf tOther l1 l1 100 200 d1 d1 1 1) 517
  assertEq "verifyPrivdToctouStep blocks command digest swap (518)"
    (verifyPrivdToctouStep 3 0 tSelf tHost l1 l1 100 200 d1 d2 1 1) 518
  assertEq "verifyPrivdToctouStep blocks missing grant or allow_exec=false (519)"
    (verifyPrivdToctouStep 3 0 tSelf tHost l1 l1 100 200 d1 d1 0 1) 519

  -- End-to-end `handleUpdateHarness` & `handleExec` rejection when non-root / Core unreachable
  let auditPath := (tmpDir / "privd-audit.jsonl").toString
  let privCfg : PrivdConfig := {
    socketPath := (tmpDir / "privd.sock").toString
    groupName := "sandboxed-node"
    apiUrl := "http://127.0.0.1:1"
    apiToken := some "test-token"
    auditLog := auditPath
    hostLabel := "node-alpha"
  }
  let nonRootPeer : PeerCred := { uid := some 1000, gid := some 1000, pid := some 4242 }
  let repPath1 := tmpDir / "privd-reply-1.json"
  IO.FS.writeFile repPath1 ""
  let repFd1 ← match (← LeanSys.Posix.openFd repPath1.toString 4 0 0) with
    | .ok fd => pure fd
    | .error e => throw <| IO.userError s!"open repPath1: {e}"
  handleUpdateHarness repFd1 privCfg nonRootPeer (.obj #[("name", .str "codex"), ("version", .str "1.2.3")])
  let _ ← LeanSys.Posix.closeFd repFd1
  match Json.parse (← IO.FS.readFile repPath1) with
  | .ok rj =>
    assertEq "Non-root update_harness without lease rejected (ok=false)" (rj.fieldBool? "ok") (some false)
    assertEq "Non-root update_harness without lease returns exit_code 126" (rj.fieldInt? "exit_code") (some 126)
  | .error e => throw <| IO.userError s!"parse privd reply 1: {e}"

  let repPath2 := tmpDir / "privd-reply-2.json"
  IO.FS.writeFile repPath2 ""
  let repFd2 ← match (← LeanSys.Posix.openFd repPath2.toString 4 0 0) with
    | .ok fd => pure fd
    | .error e => throw <| IO.userError s!"open repPath2: {e}"
  handleExec repFd2 privCfg nonRootPeer (.obj #[
    ("mission_id", .str "m-1"),
    ("lease_token", .str "orb-jit-dead"),
    ("target_host", .str "self"),
    ("argv", .arr #[.str "true"])
  ])
  let _ ← LeanSys.Posix.closeFd repFd2
  match Json.parse (← IO.FS.readFile repPath2) with
  | .ok rj2 =>
    assertEq "Unverified Core lease handleExec rejected (ok=false)" (rj2.fieldBool? "ok") (some false)
    assertEq "Unverified Core lease handleExec returns exit_code 126" (rj2.fieldInt? "exit_code") (some 126)
  | .error e => throw <| IO.userError s!"parse privd exec reply: {e}"

  -- (g) & (h) Live `Privd.handleExec` TOCTOU binary/cwd swap & deadline/bunker rejection tests
  assertEq "verifyExecWindowAndToctou rejects stalled execution past 30s window (515)"
    (verifyExecWindowAndToctou 3 0 tSelf tHost l1 l1 1000 1030 none d1 d1 1 1) 515
  assertEq "verifyExecWindowAndToctou rejects expired Core lease before 30s window (515)"
    (verifyExecWindowAndToctou 3 0 tSelf tHost l1 l1 1000 1010 (some 1005) d1 d1 1 1) 515
  assertEq "verifyExecWindowAndToctou admits execution within window and Core expiry (257)"
    (verifyExecWindowAndToctou 3 0 tSelf tHost l1 l1 1000 1010 (some 1050) d1 d1 1 1) 257

  let privTrustedRaw := tmpDir / "privd-trusted-bin"
  IO.FS.createDirAll privTrustedRaw
  let privTrustedDir ← try IO.FS.realPath privTrustedRaw catch _ => pure privTrustedRaw
  let privWorkDirA := tmpDir / "privd-cwd-a"
  let privWorkDirB := tmpDir / "privd-cwd-b"
  let markerSwap := tmpDir / "swap-executed.marker"
  IO.FS.createDirAll privWorkDirA
  IO.FS.createDirAll privWorkDirB
  let _ ← chmod privTrustedDir.toString 0o755
  let _ ← chmod privWorkDirA.toString 0o755
  let _ ← chmod privWorkDirB.toString 0o755
  let safeBin := privTrustedDir / "safe-cmd"
  let evilBin := privTrustedDir / "evil-cmd"
  let runLink := privTrustedDir / "run-cmd"
  IO.FS.writeFile safeBin "#!/bin/sh\nprintf 'SAFE_OK'\n"
  IO.FS.writeFile evilBin s!"#!/bin/sh\necho PWN > '{markerSwap}'\n"
  let _ ← chmod safeBin.toString 0o755
  let _ ← chmod evilBin.toString 0o755
  let lnSafe ← IO.Process.output { cmd := "ln", args := #["-sfn", safeBin.toString, runLink.toString] }
  assertEq "ln -sfn safe-cmd -> run-cmd" lnSafe.exitCode 0

  let (privHttpFd, privHttpPort) ← match (← LeanSys.Posix.tcpListen "127.0.0.1" 0 16) with
    | .ok pair => pure pair
    | .error e => throw <| IO.userError s!"tcpListen mock privd core failed: {e}"
  let livePrivCfg : PrivdConfig := {
    socketPath  := (tmpDir / "privd-live.sock").toString
    groupName   := "sandboxed-node"
    apiUrl      := s!"http://127.0.0.1:{privHttpPort}"
    apiToken    := some "privd-core-tok"
    auditLog    := auditPath
    hostLabel   := "node-alpha"
    trustedDirs := #[privTrustedDir.toString]
  }
  let serveOneCoreVerify (respBody : String) : IO (Task (Except IO.Error Bool)) := do
    IO.asTask do
      match (← LeanSys.Posix.tcpAcceptPoll privHttpFd 5000) with
      | .error _ => pure false
      | .ok cfd =>
        let _ ← LeanSys.Posix.readStreamChunk cfd 8192
        let wire := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {respBody.utf8ByteSize}\r\nConnection: close\r\n\r\n{respBody}"
        let _ ← LeanSys.Posix.writeAll cfd wire.toUTF8
        let _ ← LeanSys.Posix.closeFd cfd
        pure true

  let nowSecPriv ← nowEpoch
  let validGrantJson := renderCompact <| JVal.obj #[
    ("allowed", .bool true),
    ("allow_exec", .bool true),
    ("scope", .str "root_exec"),
    ("grant_id", .str "grant-live-1"),
    ("bunker_state", .nat 0),
    ("expires_at", .uint64 (nowSecPriv + 120))
  ]

  -- (g1) Binary symlink/inode swap between Core HTTP verify and exec is rejected (exit_code=126) without executing evilBin
  let tVerifySwap ← serveOneCoreVerify validGrantJson
  let repSwapPath := tmpDir / "privd-reply-swap.json"
  IO.FS.writeFile repSwapPath ""
  let repSwapFd ← match (← LeanSys.Posix.openFd repSwapPath.toString 4 0 0) with
    | .ok fd => pure fd
    | .error e => throw <| IO.userError s!"open repSwapPath: {e}"
  let swapHook : IO Unit := do
    let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", evilBin.toString, runLink.toString] }
  handleExec repSwapFd livePrivCfg nonRootPeer (.obj #[
    ("mission_id", .str "m-swap"),
    ("lease_token", .str "orb-jit-live-1"),
    ("target_host", .str "self"),
    ("cwd", .str privWorkDirA.toString),
    ("argv", .arr #[.str runLink.toString])
  ]) (some swapHook)
  let _ ← LeanSys.Posix.closeFd repSwapFd
  let _ ← IO.ofExcept tVerifySwap.get
  match Json.parse (← IO.FS.readFile repSwapPath) with
  | .ok rSwap =>
    assertEq "Binary swap between verify and exec rejected (ok=false)" (rSwap.fieldBool? "ok") (some false)
    assertEq "Binary swap between verify and exec exit_code == 126" (rSwap.fieldInt? "exit_code") (some 126)
  | .error e => throw <| IO.userError s!"parse repSwapPath: {e}"
  let markerSt ← statPath markerSwap.toString
  assertTrue "Swapped evil binary was never executed" (!markerSt.exists_)

  -- Restore runLink -> safeBin, then test (g2) cwd swap to symlink between verify and exec
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", safeBin.toString, runLink.toString] }
  let tVerifyCwd ← serveOneCoreVerify validGrantJson
  let repCwdPath := tmpDir / "privd-reply-cwd.json"
  IO.FS.writeFile repCwdPath ""
  let repCwdFd ← match (← LeanSys.Posix.openFd repCwdPath.toString 4 0 0) with
    | .ok fd => pure fd
    | .error e => throw <| IO.userError s!"open repCwdPath: {e}"
  let cwdSwapHook : IO Unit := do
    try IO.FS.removeDirAll privWorkDirA catch _ => pure ()
    let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", privWorkDirB.toString, privWorkDirA.toString] }
  handleExec repCwdFd livePrivCfg nonRootPeer (.obj #[
    ("mission_id", .str "m-cwd"),
    ("lease_token", .str "orb-jit-live-2"),
    ("target_host", .str "self"),
    ("cwd", .str privWorkDirA.toString),
    ("argv", .arr #[.str runLink.toString])
  ]) (some cwdSwapHook)
  let _ ← LeanSys.Posix.closeFd repCwdFd
  let _ ← IO.ofExcept tVerifyCwd.get
  match Json.parse (← IO.FS.readFile repCwdPath) with
  | .ok rCwd =>
    assertEq "Cwd symlink swap between verify and exec rejected (ok=false)" (rCwd.fieldBool? "ok") (some false)
    assertEq "Cwd symlink swap between verify and exec exit_code == 126" (rCwd.fieldInt? "exit_code") (some 126)
  | .error e => throw <| IO.userError s!"parse repCwdPath: {e}"

  -- (h) Expired lease / past-deadline response from Core is rejected by handleExec TOCTOU gate (515 -> exit_code 126)
  let expiredGrantJson := renderCompact <| JVal.obj #[
    ("allowed", .bool true),
    ("allow_exec", .bool true),
    ("scope", .str "root_exec"),
    ("grant_id", .str "grant-expired-1"),
    ("bunker_state", .nat 0),
    ("expires_at", .uint64 (nowSecPriv - 1))
  ]
  let tVerifyExp ← serveOneCoreVerify expiredGrantJson
  let repExpPath := tmpDir / "privd-reply-exp.json"
  IO.FS.writeFile repExpPath ""
  let repExpFd ← match (← LeanSys.Posix.openFd repExpPath.toString 4 0 0) with
    | .ok fd => pure fd
    | .error e => throw <| IO.userError s!"open repExpPath: {e}"
  handleExec repExpFd livePrivCfg nonRootPeer (.obj #[
    ("mission_id", .str "m-exp"),
    ("lease_token", .str "orb-jit-exp-1"),
    ("target_host", .str "self"),
    ("cwd", .str privWorkDirB.toString),
    ("argv", .arr #[.str runLink.toString])
  ])
  let _ ← LeanSys.Posix.closeFd repExpFd
  let _ ← IO.ofExcept tVerifyExp.get
  match Json.parse (← IO.FS.readFile repExpPath) with
  | .ok rExp =>
    assertEq "Expired lease rejected at exec gate (ok=false)" (rExp.fieldBool? "ok") (some false)
    assertEq "Expired lease returns exit_code == 126" (rExp.fieldInt? "exit_code") (some 126)
    assertTrue "Expired lease stderr mentions TOCTOU gate 515"
      ((((rExp.fieldStr? "stderr").getD "").splitOn "515").length > 1)
  | .error e => throw <| IO.userError s!"parse repExpPath: {e}"

  -- Unmodified execution within window succeeds end-to-end (sanity positive check)
  let tVerifyOk ← IO.asTask do
    -- Accept pre-exec verify AND post-exec audit log
    for _ in [0:2] do
      if let .ok cfd ← LeanSys.Posix.tcpAcceptPoll privHttpFd 5000 then
        let _ ← LeanSys.Posix.readStreamChunk cfd 8192
        let wire := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {validGrantJson.utf8ByteSize}\r\nConnection: close\r\n\r\n{validGrantJson}"
        let _ ← LeanSys.Posix.writeAll cfd wire.toUTF8
        let _ ← LeanSys.Posix.closeFd cfd
    pure true
  let repOkPath := tmpDir / "privd-reply-ok.json"
  IO.FS.writeFile repOkPath ""
  let repOkFd ← match (← LeanSys.Posix.openFd repOkPath.toString 4 0 0) with
    | .ok fd => pure fd
    | .error e => throw <| IO.userError s!"open repOkPath: {e}"
  handleExec repOkFd livePrivCfg nonRootPeer (.obj #[
    ("mission_id", .str "m-ok"),
    ("lease_token", .str "orb-jit-ok-1"),
    ("target_host", .str "self"),
    ("cwd", .str privWorkDirB.toString),
    ("argv", .arr #[.str runLink.toString])
  ])
  let _ ← LeanSys.Posix.closeFd repOkFd
  let _ ← IO.ofExcept tVerifyOk.get
  match Json.parse (← IO.FS.readFile repOkPath) with
  | .ok rOk =>
    assertEq "Unmodified verified exec succeeds (ok=true)" (rOk.fieldBool? "ok") (some true)
    assertEq "Unmodified verified exec stdout == SAFE_OK" (rOk.fieldStr? "stdout") (some "SAFE_OK")
  | .error e => throw <| IO.userError s!"parse repOkPath: {e}"

  let _ ← LeanSys.Posix.closeFd privHttpFd

private def callTestPrivdSocket (sockPath : String) (payload : JVal) : IO JVal := do
  let fd ← match (← LeanSys.Posix.unixConnect sockPath) with
    | .ok f => pure f
    | .error e => throw <| IO.userError s!"unixConnect {sockPath} failed: {e}"
  let wire := ((renderCompact payload) ++ "\n").toUTF8
  let _ ← LeanSys.Posix.writeAll fd wire
  let _ ← shutdownWr (Int32.ofBitVec (BitVec.ofNat 32 fd.raw.toNat))
  let mut respBytes := ByteArray.emptyWithCapacity 4096
  while true do
    match (← readSocketTimed fd 65536 15000) with
    | .eof => break
    | .timeout => break
    | .fatal _ => break
    | .bytes chunk => respBytes := respBytes ++ chunk
  let _ ← LeanSys.Posix.closeFd fd
  match Json.parseBytes respBytes with
  | .ok j => return j
  | .error e => throw <| IO.userError s!"privd parseBytes failed: {e}"

private def runMultiUserPrivdBrokerTests (tmpDir : System.FilePath) : IO Unit := do
  IO.println "--- Multi-User orb-privd Confined User Execution & Symlink Confinement ---"
  assertTrue "checkUserExecAdmission admits valid dedicated uid/gid >= 2000"
    ((checkUserExecAdmission true true false "member" "orb-alice" 2500 2500 true true true &&& 1) == 1)
  assertTrue "checkUserExecAdmission rejects uid < 2000"
    ((checkUserExecAdmission true true false "member" "orb-alice" 1000 2500 true true true &&& 1) == 0)
  assertTrue "checkUserExecAdmission rejects reserved root username"
    ((checkUserExecAdmission true true false "member" "root" 2500 2500 true true true &&& 1) == 0)
  assertTrue "checkUserExecAdmission rejects member on admin-only node"
    ((checkUserExecAdmission true true true "member" "orb-alice" 2500 2500 true true true &&& 1) == 0)
  assertTrue "checkUserExecAdmission rejects privileged group membership"
    ((checkUserExecAdmission true true false "member" "orb-alice" 2500 2500 false true true &&& 1) == 0)
  let scrubbed := scrubUserJobEnv #[
    ("ORB_CORE_API_TOKEN", "secret-core"),
    ("ORB_NODE_TOKEN", "secret-node"),
    ("SANDBOXED_NODE_TOKEN", "secret-snode"),
    ("LD_PRELOAD", "/tmp/evil.so"),
    ("USER", "node-user"),
    ("LOGNAME", "node-user"),
    ("ANTHROPIC_API_KEY", "orb-mpt-v1_ok"),
    ("ANTHROPIC_BASE_URL", "http://127.0.0.1:3000/v1")
  ] "/home/orb-alice"
  assertTrue "scrubUserJobEnv strips node/core tokens and LD_PRELOAD"
    (!scrubbed.any (fun (k, _) => k == "ORB_CORE_API_TOKEN" || k == "ORB_NODE_TOKEN" || k == "SANDBOXED_NODE_TOKEN" || k == "LD_PRELOAD"))
  assertTrue "scrubUserJobEnv does not pass the node's own user name to another user's job"
    (!scrubbed.any (fun (k, _) => k == "USER" || k == "LOGNAME"))
  assertTrue "scrubUserJobEnv preserves mission_proxy_token env and pins HOME"
    (scrubbed.any (fun (k, v) => k == "ANTHROPIC_API_KEY" && v == "orb-mpt-v1_ok") &&
     scrubbed.any (fun (k, v) => k == "HOME" && v == "/home/orb-alice"))
  let privdForkSnippet := "fork_root=$(pwd -P); fork_root=${fork_root%/*}; printf '%s' \"$fork_root\""
  let privdSdCmd := buildPrivdSystemdRunCmd "orb-job-u1" 2500 2500
    "/home/orb-alice/.orb-missions/m1" "/home/orb-alice" "/var/log/orb/j1.log"
    3600 (some 2147483648) (some 1932735283) (some 100) (some "200%")
    scrubbed #["bash", "-lc", privdForkSnippet] true
  assertTrue "failed member units remain available until their status is recorded"
    (!privdSdCmd.contains "--collect" && privdSdCmd.contains "--property=RemainAfterExit=yes")
  let idxPrivdNoExp := (privdSdCmd.findIdx? (· == "--expand-environment=no")).getD 999
  let idxPrivdDash := (privdSdCmd.findIdx? (· == "--")).getD 999
  assertTrue "buildPrivdSystemdRunCmd passes --expand-environment=no before '--' and preserves ${fork_root%/*}"
    (privdSdCmd[0]? == some "/usr/bin/systemd-run" &&
     privdSdCmd[1]? == some "--system" &&
     idxPrivdNoExp < idxPrivdDash &&
     privdSdCmd.back? == some privdForkSnippet)
  let privdLegacyCmd := buildPrivdSystemdRunCmd "orb-job-u1" 2500 2500
    "/home/orb-alice/.orb-missions/m1" "/home/orb-alice" "/var/log/orb/j1.log"
    3600 (some 2147483648) (some 1932735283) (some 100) (some "200%")
    scrubbed #["bash", "-lc", privdForkSnippet] false
  assertTrue "buildPrivdSystemdRunCmd omits --expand-environment=no and doubles $ on pre-254 systemd"
    (!privdLegacyCmd.contains "--expand-environment=no" &&
     privdLegacyCmd.back? == some "fork_root=$$(pwd -P); fork_root=$${fork_root%/*}; printf '%s' \"$$fork_root\"")

  let homeRoot := tmpDir / "privd-homes"
  let stateDir := tmpDir / "privd-state"
  let sharedElan := tmpDir / "shared-elan"
  let logDir := tmpDir / "privd-logs"
  IO.FS.createDirAll (sharedElan / "bin")
  IO.FS.createDirAll (sharedElan / "toolchains" / "leanprover--lean4---v4.36.0")
  IO.FS.writeFile (sharedElan / "bin" / "lean") "#!/bin/sh\necho lean-mock\n"
  IO.FS.writeFile (sharedElan / "settings.toml") "default_toolchain = \"leanprover/lean4:v4.36.0\"\n"
  IO.FS.createDirAll homeRoot
  IO.FS.createDirAll stateDir
  IO.FS.createDirAll logDir

  setenvVar "ORB_PRIVD_ALLOW_NONROOT_TEST" "1"
  setenvVar "ORB_PRIVD_HOME_ROOT" homeRoot.toString
  setenvVar "ORB_PRIVD_STATE_DIR" stateDir.toString
  setenvVar "ORB_PRIVD_SHARED_ELAN" sharedElan.toString
  let cleanupPrivdEnv : IO Unit := do
    unsetenvVar "ORB_PRIVD_ALLOW_NONROOT_TEST"
    unsetenvVar "ORB_PRIVD_HOME_ROOT"
    unsetenvVar "ORB_PRIVD_STATE_DIR"
    unsetenvVar "ORB_PRIVD_SHARED_ELAN"
  let runInner : IO Unit := do
    let pidU ← getpid
    let sockPath := s!"/tmp/opd-{pidU}.sock"
    try IO.FS.removeFile sockPath catch _ => pure ()
    let lfd ← match (← LeanSys.Posix.unixListen sockPath 16) with
      | .ok f => pure f
      | .error e => throw <| IO.userError s!"unixListen {sockPath} failed: {e}"
    let cfg : PrivdConfig := {
      socketPath := sockPath
      groupName := "staff"
      apiUrl := "http://127.0.0.1:9"
      apiToken := some "tok"
      auditLog := (tmpDir / "privd-audit.jsonl").toString
      hostLabel := "self"
    }
    let serveOne : IO Unit := do
      match (← LeanSys.Posix.tcpAcceptPoll lfd 5000) with
      | .ok cfd => handleConnection cfd cfg
      | .error e => throw <| IO.userError s!"tcpAcceptPoll failed: {e}"

    let tBad ← IO.asTask serveOne
    let rBad ← callTestPrivdSocket sockPath (.obj #[
      ("action", .str "ensure_mission_user"),
      ("unix_username", .str "root"),
      ("mission_id", .str "11111111-1111-4111-8111-111111111111")
    ])
    let _ ← IO.ofExcept tBad.get
    assertEq "ensure_mission_user rejects root username" (rBad.fieldBool? "ok") (some false)

    let mid := "11111111-1111-4111-8111-111111111111"
    let tEns ← IO.asTask serveOne
    let rEns ← callTestPrivdSocket sockPath (.obj #[
      ("action", .str "ensure_mission_user"),
      ("unix_username", .str "orb-alice"),
      ("mission_id", .str mid),
      ("workspace_files", .arr #[.obj #[("path", .str "opencode.json"), ("content", .str "{\"ok\":true}\n")]])
    ])
    let _ ← IO.ofExcept tEns.get
    assertEq "ensure_mission_user orb-alice ok" (rEns.fieldBool? "ok") (some true)
    assertTrue "shared elan bin copied into ~/.elan/bin/lean"
      (← (homeRoot / "orb-alice" / ".elan" / "bin" / "lean").pathExists)
    assertTrue "workspace_files written inside mission cwd"
      (← (homeRoot / "orb-alice" / ".orb-missions" / mid / "opencode.json").pathExists)

    let logFile := (logDir / "job-u1.log").toString
    let tSp ← IO.asTask serveOne
    let rSp ← callTestPrivdSocket sockPath (.obj #[
      ("action", .str "spawn_user_job"),
      ("unix_username", .str "orb-alice"),
      ("job_id", .str "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"),
      ("mission_id", .str mid),
      ("argv", .arr #[.str "bash", .str "-lc", .str "printf 'MPT=%s|NT=%s\\n' \"$ANTHROPIC_API_KEY\" \"$ORB_NODE_TOKEN\" > result.txt; cat result.txt"]),
      ("env", .obj #[
        ("ANTHROPIC_API_KEY", .str "orb-mpt-v1_test123"),
        ("ORB_NODE_TOKEN", .str "MUST_NOT_LEAK")
      ]),
      ("log_path", .str logFile)
    ])
    let _ ← IO.ofExcept tSp.get
    assertEq "spawn_user_job orb-alice ok" (rSp.fieldBool? "ok") (some true)

    let mut jobDone := false
    let mut jobRc : Int := -1
    for _ in [0:40] do
      IO.sleep 50
      let tSt ← IO.asTask serveOne
      let rSt ← callTestPrivdSocket sockPath (.obj #[
        ("action", .str "control_user_job"),
        ("op", .str "status"),
        ("job_id", .str "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"),
        ("unix_username", .str "orb-alice")
      ])
      let _ ← IO.ofExcept tSt.get
      if (rSt.fieldBool? "done") == some true then
        jobDone := true
        jobRc := (rSt.fieldInt? "exit_code").getD (-1)
        break
    assertTrue "control_user_job observed completion rc==0" (jobDone && jobRc == 0)

    let tFsRead ← IO.asTask serveOne
    let rFsRead ← callTestPrivdSocket sockPath (.obj #[
      ("action", .str "user_fs_op"),
      ("unix_username", .str "orb-alice"),
      ("mission_id", .str mid),
      ("subop", .str "file_browser"),
      ("req_json", .obj #[("action", .str "read"), ("path", .str "result.txt")])
    ])
    let _ ← IO.ofExcept tFsRead.get
    let readContent := ((rFsRead.fieldOrNull "result").fieldStr? "content").getD ""
    assertEq "user_fs_op read verifies MPT present and ORB_NODE_TOKEN scrubbed"
      readContent.trimAscii.toString "MPT=orb-mpt-v1_test123|NT="

    let outsideSecret := tmpDir / "outside-secret.txt"
    IO.FS.writeFile outsideSecret "TOP_SECRET"
    let evilLink := homeRoot / "orb-alice" / ".orb-missions" / mid / "evil-link.txt"
    let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", outsideSecret.toString, evilLink.toString] }
    let tFsSym ← IO.asTask serveOne
    let rFsSym ← callTestPrivdSocket sockPath (.obj #[
      ("action", .str "user_fs_op"),
      ("unix_username", .str "orb-alice"),
      ("mission_id", .str mid),
      ("subop", .str "file_browser"),
      ("req_json", .obj #[("action", .str "read"), ("path", .str "evil-link.txt")])
    ])
    let _ ← IO.ofExcept tFsSym.get
    assertEq "user_fs_op rejects symlink escape with O_NOFOLLOW/lstat" (rFsSym.fieldBool? "ok") (some false)

    let _ ← LeanSys.Posix.closeFd lfd
    try IO.FS.removeFile sockPath catch _ => pure ()
  try
    runInner
    cleanupPrivdEnv
  catch e =>
    cleanupPrivdEnv
    throw e

/-- Pi 1.9 `--mode json` events captured on 2026-12-10 (reasoning text redacted, cut to the
    first 12 text deltas; `agent_end` carries their concatenation, as Pi sends it). -/
def piCapturedStream : Array String := #[
  "{\"type\":\"agent_start\"}",
  "{\"type\":\"message_start\",\"message\":{\"role\":\"assistant\",\"content\":[],\"api\":\"openai-completions\",\"provider\":\"orb\",\"model\":\"builtin/fast\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"thinking_start\",\"contentIndex\":0}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"thinking_delta\",\"contentIndex\":0,\"delta\":\"(reasoning)\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"thinking_delta\",\"contentIndex\":0,\"delta\":\"(reasoning)\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_start\",\"contentIndex\":1}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\"The bicycle's\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" origins trace back to\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" the early nineteenth\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" century, when Germans\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" began building\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" \\\"\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\"running\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" machines\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\"\\\" \\u2014\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" wooden\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" devices\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"totalTokens\":0,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0}},\"assistantMessageEvent\":{\"type\":\"text_delta\",\"contentIndex\":1,\"delta\":\" with two\"}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":4273,\"output\":372,\"cacheRead\":0,\"cacheWrite\":0,\"reasoning\":26,\"totalTokens\":4645,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0,\"totalFromProvider\":false}},\"assistantMessageEvent\":{\"type\":\"thinking_end\",\"contentIndex\":0}}",
  "{\"type\":\"message_update\",\"usage\":{\"input\":4273,\"output\":372,\"cacheRead\":0,\"cacheWrite\":0,\"reasoning\":26,\"totalTokens\":4645,\"cost\":{\"input\":0,\"output\":0,\"cacheRead\":0,\"cacheWrite\":0,\"total\":0,\"totalFromProvider\":false}},\"assistantMessageEvent\":{\"type\":\"text_end\",\"contentIndex\":1}}",
  "{\"type\":\"agent_end\",\"messages\":[{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"The bicycle's origins trace back to the early nineteenth century, when Germans began building \\\"running machines\\\" \\u2014 wooden devices with two\"}],\"stopReason\":\"stop\",\"usage\":{\"input\":12,\"output\":40,\"cacheRead\":0}}],\"willRetry\":false}"]

/-- Replays a captured Pi stream through the one-shot parser and the text join that Core's
    remote poller (`ingestRemoteHarnessLine`) and orb-locald local runs apply line by line:
    every `text_delta` becomes its own growing snapshot, reasoning never enters the reply, and
    the closing `agent_end` (whole text, `finalTextFallback`) adds nothing after a streamed reply. -/
def runPiStreamReplayTests : IO Unit := do
  let mut text := ""
  let mut last? : Option String := none
  let mut snapshots : Array String := #[]
  let mut thoughts : Nat := 0
  for ln in piCapturedStream do
    let parsed := parseOneShotHarnessEvent "pi" ln
    if parsed.thinking?.isSome then thoughts := thoughts + 1
    if parsed.textDelta.isEmpty then continue
    let (piece, nextLast) := joinHarnessText "pi" text last? parsed
    last? := nextLast
    if piece.isEmpty then continue
    text := text ++ piece
    snapshots := snapshots.push text
  let deltas := piCapturedStream.filterMap fun ln =>
    match OrbBin.Json.parse ln with
    | .ok jv =>
      let ame := jv.fieldOrNull "assistantMessageEvent"
      if ame.fieldStr? "type" == some "text_delta" then ame.fieldStr? "delta" else none
    | .error _ => none
  assertEq "Pi: one streamed snapshot per captured text_delta" snapshots.size 12
  assertEq "Pi: fixture holds 12 text deltas" deltas.size 12
  assertTrue "Pi: each snapshot extends the previous one by exactly its delta"
    ((List.range snapshots.size).all fun i =>
      snapshots[i]! == (if i == 0 then "" else snapshots[i - 1]!) ++ deltas[i]!)
  assertEq "Pi: the streamed text equals the final message" text (String.join deltas.toList)
  assertTrue "Pi: reasoning is surfaced separately, never as reply text" (thoughts == 2 && (text.splitOn "(reasoning)").length == 1)

/-- OpenCode over ACP against a scripted mock agent (`python3`). -/
def runOpenCodeAcpTests : IO Unit := do
  let tmpDir : System.FilePath := s!"/tmp/orb-bin-acp-{← IO.monoNanosNow}"
  IO.FS.createDirAll tmpDir
  -- OpenCode over ACP: chunks reach the caller while the agent is still producing them
  -- (regression: `opencode run --format json` printed a reply only once it was finished).
  let mockAcpBin := tmpDir / "mock-opencode-acp.py"
  let acpLog := tmpDir / "mock-acp-methods.log"
  let acpPy :=
    "#!/usr/bin/env python3\n" ++
    "import sys, json, time, os\n" ++
    s!"log = open('{acpLog}', 'w')\n" ++
    "def out(o):\n    print(json.dumps(o), flush=True)\n" ++
    "def upd(u):\n    out({'jsonrpc':'2.0','method':'session/update','params':{'sessionId':'ses_mock','update':u}})\n" ++
    "for line in sys.stdin:\n" ++
    "    m = json.loads(line)\n" ++
    "    meth = m.get('method')\n" ++
    "    if meth is None:\n        log.write('reply ' + json.dumps(m.get('result')) + '\\n'); log.flush(); continue\n" ++
    "    log.write(meth + ' ' + json.dumps(m.get('params', {}).get('configId', m.get('params', {}).get('sessionId', ''))) + '\\n'); log.flush()\n" ++
    "    if meth == 'initialize': out({'jsonrpc':'2.0','id':m['id'],'result':{'protocolVersion':1}})\n" ++
    "    elif meth == 'session/resume': out({'jsonrpc':'2.0','id':m['id'],'error':{'code':-32602,'message':'no such session'}})\n" ++
    "    elif meth == 'session/new': out({'jsonrpc':'2.0','id':m['id'],'result':{'sessionId':'ses_mock'}})\n" ++
    "    elif meth == 'session/set_config_option': out({'jsonrpc':'2.0','id':m['id'],'result':{}})\n" ++
    "    elif meth == 'session/prompt':\n" ++
    "        if 'ORB_FIXTURE_PAUSE_SESSION' in os.environ:\n" ++
    "            with open(os.environ['ORB_COMPACTION_RECEIPT'],'w') as f: f.write(os.environ['ORB_FIXTURE_PAUSE_SESSION'])\n" ++
    "            out({'jsonrpc':'2.0','id':m['id'],'error':{'code':-32603,'message':'Unexpected server error'}}); continue\n" ++
    "        out({'jsonrpc':'2.0','id':99,'method':'session/request_permission','params':{'options':[{'optionId':'no','kind':'reject_once'},{'optionId':'yes','kind':'allow_once'}]}})\n" ++
    "        upd({'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':'thinking'}})\n" ++
    "        upd({'sessionUpdate':'agent_thought_chunk','messageId':'thought-part','content':{'text':'internal deliberation'}})\n" ++
    "        for piece in ['Internal ', 'recap.']:\n" ++
    "            upd({'sessionUpdate':'agent_message_chunk','messageId':'recap','content':{'text':piece}})\n" ++
    "        for piece in ['Hello', ' world', '!']:\n" ++
    "            upd({'sessionUpdate':'agent_message_chunk','messageId':'msg_1','content':{'type':'text','text':piece}})\n" ++
    "            time.sleep(0.3)\n" ++
    "        upd({'sessionUpdate':'tool_call','toolCallId':'t1','name':'shell','kind':'execute','status':'pending','rawInput':{'command':'ls'}})\n" ++
    "        upd({'sessionUpdate':'tool_call_update','toolCallId':'t1','kind':'execute','status':'completed','title':'ls'})\n" ++
    "        upd({'sessionUpdate':'agent_message_chunk','messageId':'msg_2','content':{'type':'text','text':'Done.'}})\n" ++
    "        out({'jsonrpc':'2.0','id':m['id'],'result':{'stopReason':'end_turn'}})\n"
  IO.FS.writeFile mockAcpBin acpPy
  let _ ← chmod mockAcpBin.toString 0o755
  let acpLinesRef ← IO.mkRef (#[] : Array (Nat × String))
  let acpT0 ← IO.monoMsNow
  let dbPath := (tmpDir / "metadata.db").toString
  let db ← OrbBin.Sqlite.sqliteOpenRaw dbPath
  let .ok _ ← OrbBin.Sqlite.sqliteExecRaw db
      ("CREATE TABLE message (id TEXT,session_id TEXT,data TEXT); CREATE TABLE part (id TEXT,session_id TEXT,message_id TEXT);" ++
       "INSERT INTO message VALUES ('recap','ses_mock','{\"role\":\"assistant\",\"summary\":true,\"agent\":\"compaction\"}');" ++
       "INSERT INTO part VALUES ('thought-part','ses_mock','recap');")
    | throw (IO.userError "create OpenCode message metadata fixture")
  OrbBin.Sqlite.sqliteCloseRaw db
  let acpEnv := ((← currentEnvPairs).map fun (k, v) => s!"{k}={v}").push s!"OPENCODE_DB={dbPath}"
  let acpCode ← runOpenCodeAcpTurn mockAcpBin.toString acpEnv
    { cwd := tmpDir.toString, prompt := "hi", model? := some "builtin/smart", sessionId? := some "ses_gone" }
    (fun ln => do acpLinesRef.modify (·.push ((← IO.monoMsNow) - acpT0, ln)))
  let acpLines ← acpLinesRef.get
  let parsedAcp := acpLines.map (fun (_, ln) => parseOneShotHarnessEvent "opencode" ln)
  let mut acpText := ""
  let mut acpLast : Option String := none
  for pl in parsedAcp do
    if !pl.textDelta.isEmpty then
      let (piece, nextLast) := joinHarnessText "opencode" acpText acpLast pl
      acpText := acpText ++ piece
      acpLast := nextLast
  let chunkTimes := (acpLines.zip parsedAcp).filterMap (fun ((t, _), pl) => if pl.isChunk then some t else none)
  assertEq "OpenCode ACP turn exits cleanly" acpCode 0
  assertEq "OpenCode ACP chunks of one message join, a new message starts a paragraph" acpText "Hello world!\n\nDone."
  assertTrue "OpenCode ACP chunks arrive as produced"
    (chunkTimes.size ≥ 3 && chunkTimes[0]! + 400 ≤ chunkTimes[2]!)
  assertTrue "OpenCode ACP reports the new session after a failed resume"
    (parsedAcp.any (fun pl => pl.sessionId? == some "ses_mock"))
  assertTrue "OpenCode ACP maps thinking and tool updates"
    (parsedAcp.any (fun pl => pl.thinking? == some "thinking") &&
     parsedAcp.any (fun pl => (pl.activity?.map (fun a => a.done && a.label == "shell" && a.kind == "command")) == some true))
  let recapRows := parsedAcp.filterMap fun p => p.activity?.filter (·.label == "Compacted conversation")
  assertTrue "legacy ACP summary chunks become one expandable activity without leaking internal reasoning"
    (recapRows.size == 1 && (recapRows[0]?.bind (·.result?)) == some "Internal recap." &&
     !parsedAcp.any (fun p => p.thinking? == some "internal deliberation"))
  let modern := parseOpenCodeAcpUpdate (.obj #[("sessionUpdate", .str "compaction_update"),
    ("compactionId", .str "c1"), ("status", .str "completed"),
    ("summary", .arr #[.obj #[("type", .str "text"), ("text", .str "Modern recap.")]])])
  let piSummary := parsePiRpcEvent "{\"type\":\"compaction_end\",\"result\":{\"summary\":\"Pi recap.\",\"firstKeptEntryId\":\"e1\"}}"
  assertTrue "ACP 2 and Pi summaries use activity results, not assistant text"
    (modern.textDelta.isEmpty && modern.activity?.bind (·.result?) == some "Modern recap." &&
     piSummary.textDelta.isEmpty && piSummary.activity?.bind (·.result?) == some "Pi recap.")
  -- Read before the pause fixtures below: each mock run truncates the method log.
  let acpMethods ← IO.FS.readFile acpLog
  for (receiptSession, expected) in [("ses_mock", OrbBin.OpenCodeCompaction.pauseMessage), ("ses_other", "Unexpected server error")] do
    let emitted ← IO.mkRef (#[] : Array String)
    let rc ← runOpenCodeAcpTurn mockAcpBin.toString (acpEnv.push s!"ORB_FIXTURE_PAUSE_SESSION={receiptSession}")
      { cwd := tmpDir.toString, prompt := "compact" } (fun ln => emitted.modify (·.push ln))
    let error? := (← emitted.get).findSome? (fun ln => (parseOneShotHarnessEvent "opencode" ln).errorMsg?)
    assertTrue "only a matching ACP session pause receipt replaces the generic server error" (rc != 0 && error? == some expected)
  let cliReceipt ← IO.Process.output { cmd := "/bin/sh", args := #["-c",
    OrbBin.OpenCodeCompaction.withCliPauseReceipt "printf ses_mock > \"$ORB_COMPACTION_RECEIPT\"; exit 0"] }
  assertTrue "OpenCode CLI fallback emits a terminal pause even when the CLI reports success"
    (cliReceipt.exitCode != 0 && (parseOneShotHarnessEvent "opencode" cliReceipt.stdout).errorMsg? == some OrbBin.OpenCodeCompaction.pauseMessage)
  -- Seeding satisfies OpenCode 1.x's `Npm.install` skip check, and never touches a directory
  -- that already has its own dependencies or a project `.opencode` that does not exist.
  let seedHome := tmpDir / "oc-seed-home"
  IO.FS.createDirAll (seedHome / ".opencode" / "skills")
  IO.FS.createDirAll (seedHome / "own" / ".config" / "opencode")
  IO.FS.writeFile (seedHome / "own" / ".config" / "opencode" / "package.json") "{\"dependencies\":{\"x\":\"1\"}}"
  let seeded ← IO.Process.output {
    cmd := "/bin/sh", cwd := some seedHome.toString,
    args := #["-c", OrbBin.OpenCodeCompaction.seedConfigDepsShell ++
      "XDG_CONFIG_HOME=\"$HOME/own/.config\"; " ++ OrbBin.OpenCodeCompaction.seedConfigDepsShell],
    env := #[("HOME", some seedHome.toString), ("XDG_CONFIG_HOME", none)] }
  let lock ← IO.FS.readFile (seedHome / ".opencode" / "package-lock.json")
  assertTrue "OpenCode config directories are seeded so plugin loading skips the dependency install"
    (seeded.exitCode == 0 && (← (seedHome / ".opencode" / "node_modules").isDir) &&
     (← (seedHome / ".config" / "opencode" / "node_modules").isDir) &&
     (lock.splitOn "\"@opencode-ai/plugin\"").length == 2 &&
     !(← (seedHome / "own" / ".config" / "opencode" / "node_modules").pathExists))
  let acpFailed := parseOneShotHarnessEvent "opencode"
    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"update\":{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t9\",\"kind\":\"other\",\"status\":\"failed\",\"title\":\"sandboxed_memory_recall\",\"content\":[{\"type\":\"content\",\"content\":{\"type\":\"text\",\"text\":\"Upstream Hindsight MCP transport failed\"}}],\"rawOutput\":{\"error\":\"Upstream Hindsight MCP transport failed\"}}}}"
  let jsonFailed := parseOneShotHarnessEvent "opencode"
    "{\"type\":\"tool_use\",\"part\":{\"id\":\"p9\",\"tool\":\"grep\",\"state\":{\"status\":\"error\",\"error\":\"file not found\",\"input\":{\"pattern\":\"PPL\"}}}}"
  let acpDone := parseOneShotHarnessEvent "opencode"
    "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"update\":{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t1\",\"status\":\"completed\",\"content\":[{\"type\":\"content\",\"content\":{\"type\":\"text\",\"text\":\"ok\"}}]}}}"
  assertTrue "OpenCode failed tool calls keep their error text; successful ones carry none"
    ((acpFailed.activity?.bind (·.error?)) == some "Upstream Hindsight MCP transport failed" &&
     ((acpFailed.activity?.map (fun a => (a.toJVal.fieldStr? "error"))).join) == some "Upstream Hindsight MCP transport failed" &&
     (jsonFailed.activity?.bind (·.error?)) == some "file not found" &&
     (acpDone.activity?.bind (·.error?)) == none)
  assertTrue "OpenCode ACP resumes, falls back to a new session, sets the model, then prompts"
    ((acpMethods.splitOn "session/resume \"ses_gone\"").length > 1 &&
     (acpMethods.splitOn "session/set_config_option \"model\"").length > 1 &&
     (acpMethods.splitOn "session/prompt").length > 1)
  assertTrue "OpenCode ACP permission prompts pick the allow option"
    ((acpMethods.splitOn "\"optionId\": \"yes\"").length > 1)

  assertEq "ACP model keeps an advertised name" (resolveAcpModel "orbrouter/builtin/smart" #["orbrouter/builtin/smart"]) (some "orbrouter/builtin/smart")
  assertEq "ACP model maps another provider prefix" (resolveAcpModel "opencode/builtin/smart" #["x/a", "orbrouter/builtin/smart"]) (some "orbrouter/builtin/smart")
  assertEq "ACP model maps a bare name" (resolveAcpModel "builtin/smart" #["orbrouter/builtin/smart"]) (some "orbrouter/builtin/smart")
  assertEq "ACP model unknown to the agent" (resolveAcpModel "nope/zzz" #["orbrouter/builtin/smart"]) none

  -- OpenCode ACP Goal loop: parsing, completion marker, multi-turn continuation, empty-output guard, and budget cap.
  assertEq "parseGoalPrompt? extracts objective" (parseGoalPrompt? "/goal ship it") (some "ship it")
  assertEq "parseGoalPrompt? handles newline after /goal" (parseGoalPrompt? "  /goal\nship it  ") (some "ship it")
  assertEq "parseGoalPrompt? returns empty string on bare /goal" (parseGoalPrompt? "/goal") (some "")
  assertEq "parseGoalPrompt? returns empty string on whitespace /goal" (parseGoalPrompt? "/goal   ") (some "")
  assertEq "parseGoalPrompt? ignores /goals" (parseGoalPrompt? "/goals foo") none
  assertEq "parseGoalPrompt? ignores plain prompt" (parseGoalPrompt? "ship it") none
  assertTrue "hasAcpGoalCompletionMarker accepts standalone final marker"
    (hasAcpGoalCompletionMarker "All done.\n<!-- GOAL_COMPLETE -->\n")
  assertTrue "hasAcpGoalCompletionMarker accepts CRLF final marker"
    (hasAcpGoalCompletionMarker "All done.\r\n<!-- GOAL_COMPLETE -->\r\n")
  assertTrue "hasAcpGoalCompletionMarker rejects marker inside code fence"
    (!hasAcpGoalCompletionMarker "```md\n<!-- GOAL_COMPLETE -->\n")
  assertTrue "hasAcpGoalCompletionMarker ignores 4-space-indented fence closer inside fence"
    (!hasAcpGoalCompletionMarker "```md\n    ```\n<!-- GOAL_COMPLETE -->\n")
  assertTrue "hasAcpGoalCompletionMarker accepts 3-space-indented fence closer"
    (hasAcpGoalCompletionMarker "```md\n   ```\n<!-- GOAL_COMPLETE -->\n")
  assertTrue "hasAcpGoalCompletionMarker ignores inline backtick code span at column 0"
    (hasAcpGoalCompletionMarker "```<!-- GOAL_COMPLETE -->``` is the marker.\n<!-- GOAL_COMPLETE -->\n")
  assertTrue "hasAcpGoalCompletionMarker rejects mid-message marker"
    (!hasAcpGoalCompletionMarker "<!-- GOAL_COMPLETE -->\nmore text")
  assertTrue "formatAcpGoalPrompt round 0 never starts with /goal"
    (!(formatAcpGoalPrompt "/goal nested" 0).startsWith "/goal")
  assertTrue "formatAcpGoalPrompt round 1 never starts with /goal"
    (!(formatAcpGoalPrompt "/goal nested" 1).startsWith "/goal")
  assertEq "stepAcpGoalRound finishes cleanly when stopping=true"
    (stepAcpGoalRound "Ship" 0 5 true "end_turn" "" false) .finishOk
  assertEq "stepAcpGoalRound finishes cleanly when stopReason=cancelled"
    (stepAcpGoalRound "Ship" 0 5 false "cancelled" "" false) .finishOk
  assertEq "stepAcpGoalRound fails closed on empty text and no activity"
    (stepAcpGoalRound "Ship" 0 5 false "end_turn" "   \n\t " false)
    (.failClosed acpGoalEmptyOutputError)
  assertEq "stepAcpGoalRound continues when empty text had tool activity"
    (stepAcpGoalRound "Ship" 0 5 false "end_turn" "" true)
    (.continueNext 1 101 (formatAcpGoalPrompt "Ship" 1))
  assertEq "stepAcpGoalRound stops cleanly on standalone completion marker"
    (stepAcpGoalRound "Ship" 0 5 false "end_turn" "Done\n<!-- GOAL_COMPLETE -->\n" false) .finishOk
  assertEq "stepAcpGoalRound stops cleanly at maxGoalRounds budget"
    (stepAcpGoalRound "Ship" 1 2 false "end_turn" "Step 2" false) .finishOk
  assertEq "stepAcpGoalRound advances round and reqId under budget"
    (stepAcpGoalRound "Ship" 0 3 false "end_turn" "Step 1" false)
    (.continueNext 1 101 (formatAcpGoalPrompt "Ship" 1))
  assertEq "bindFlagPromptArg binds Antigravity --print= inline for flag-shaped prompts"
    (bindFlagPromptArg "--print=" "--help") #["--print=--help"]
  assertEq "bindFlagPromptArg emits -- separator for empty flag on -v prompt"
    (bindFlagPromptArg "" "-v") #["--", "-v"]
  assertEq "bindFlagPromptArg emits flag pair for -p on --help prompt"
    (bindFlagPromptArg "-p" "--help") #["-p", "--help"]
  assertEq "bindFlagPromptArg emits -- pair for POSIX separator"
    (bindFlagPromptArg "--" "--model foo") #["--", "--model foo"]
  assertEq "parseOpenCodeAcpChildStatus? parses _opencode/session/child_update created"
    (parseOpenCodeAcpChildStatus? (.obj #[
      ("method", .str "_opencode/session/child_update"),
      ("params", .obj #[("type", .str "status"), ("childSessionId", .str "ses_c1"), ("status", .str "created")])]))
    (some ("ses_c1", "created"))
  assertEq "parseOpenCodeAcpChildStatus? parses unprefixed opencode/session/child_update completed"
    (parseOpenCodeAcpChildStatus? (.obj #[
      ("method", .str "opencode/session/child_update"),
      ("params", .obj #[("type", .str "status"), ("childSessionId", .str "ses_c1"), ("status", .str "completed")])]))
    (some ("ses_c1", "completed"))
  assertEq "parseOpenCodeAcpChildStatus? ignores non-status child updates"
    (parseOpenCodeAcpChildStatus? (.obj #[
      ("method", .str "_opencode/session/child_update"),
      ("params", .obj #[("type", .str "update"), ("childSessionId", .str "ses_c1")])]))
    none
  let oc1 := updateOpenCodeAcpChildren #[] "ses_c1" "created"
  let oc2 := updateOpenCodeAcpChildren (updateOpenCodeAcpChildren oc1 "ses_c2" "created") "ses_c1" "running"
  assertEq "updateOpenCodeAcpChildren tracks deduplicated live children" oc2 #["ses_c1", "ses_c2"]
  assertEq "updateOpenCodeAcpChildren drains completed and failed children"
    (updateOpenCodeAcpChildren (updateOpenCodeAcpChildren oc2 "ses_c1" "completed") "ses_c2" "failed") #[]
  assertEq "extractOpenCodeBgShellId? extracts shell ID from content text"
    (extractOpenCodeBgShellId? (.obj #[
      ("sessionUpdate", .str "tool_call_update"),
      ("content", .arr #[.obj #[("type", .str "text"),
        ("text", .str "Command moved to the background (shell ID: sh_22417a659001Fc1WhMzzPd49an).\nOutput is streaming to: /tmp/out")]])]))
    (some "sh_22417a659001Fc1WhMzzPd49an")
  assertEq "extractOpenCodeBgShellId? extracts shell ID from rawOutput.shellID"
    (extractOpenCodeBgShellId? (.obj #[
      ("sessionUpdate", .str "tool_call_update"),
      ("rawOutput", .obj #[("shellID", .str "sh_abc123")])]))
    (some "sh_abc123")
  assertEq "extractOpenCodeBgShellId? returns none for foreground shell output"
    (extractOpenCodeBgShellId? (.obj #[
      ("sessionUpdate", .str "tool_call_update"),
      ("content", .arr #[.obj #[("type", .str "text"), ("text", .str "BUILD SUCCESSFUL")]])]))
    none

  let goalAcpBin := tmpDir / "mock-opencode-goal-acp.py"
  let goalPromptLog := tmpDir / "mock-goal-prompts.log"
  let goalPy :=
    "#!/usr/bin/env python3\n" ++
    "import sys, json, os\n" ++
    s!"log = open('{goalPromptLog}', 'w')\n" ++
    "mode = os.environ.get('MOCK_GOAL_MODE', 'complete_on_2')\n" ++
    "round_idx = 0\n" ++
    "def out(o):\n    print(json.dumps(o), flush=True)\n" ++
    "def upd(u):\n    out({'jsonrpc':'2.0','method':'session/update','params':{'sessionId':'ses_goal','update':u}})\n" ++
    "for line in sys.stdin:\n" ++
    "    m = json.loads(line)\n" ++
    "    meth = m.get('method')\n" ++
    "    if meth == 'initialize': out({'jsonrpc':'2.0','id':m['id'],'result':{'protocolVersion':1}})\n" ++
    "    elif meth == 'session/new': out({'jsonrpc':'2.0','id':m['id'],'result':{'sessionId':'ses_goal'}})\n" ++
    "    elif meth == 'session/prompt':\n" ++
    "        round_idx += 1\n" ++
    "        txt = m['params']['prompt'][0]['text']\n" ++
    "        log.write(json.dumps({'id': m['id'], 'round': round_idx, 'text': txt}, ensure_ascii=False) + '\\n'); log.flush()\n" ++
    "        if mode == 'empty':\n" ++
    "            out({'jsonrpc':'2.0','id':m['id'],'result':{'stopReason':'end_turn'}})\n" ++
    "        elif mode == 'never_complete':\n" ++
    "            upd({'sessionUpdate':'agent_message_chunk','messageId':f'gm_{round_idx}','content':{'type':'text','text':f'Step {round_idx}.'}})\n" ++
    "            out({'jsonrpc':'2.0','id':m['id'],'result':{'stopReason':'end_turn'}})\n" ++
    "        else:\n" ++
    "            if round_idx == 1:\n" ++
    "                upd({'sessionUpdate':'agent_message_chunk','messageId':'gm_1','content':{'type':'text','text':'Working on step 1.'}})\n" ++
    "            else:\n" ++
    "                upd({'sessionUpdate':'agent_message_chunk','messageId':'gm_2','content':{'type':'text','text':'Finished!\\n<!-- GOAL_COMPLETE -->'}})\n" ++
    "            out({'jsonrpc':'2.0','id':m['id'],'result':{'stopReason':'end_turn'}})\n"
  IO.FS.writeFile goalAcpBin goalPy
  let _ ← chmod goalAcpBin.toString 0o755

  -- 1. Multi-turn goal completes on round 2 without ever sending raw `/goal`.
  let goalLinesRef ← IO.mkRef (#[] : Array String)
  let goalCode ← runOpenCodeAcpTurn goalAcpBin.toString (acpEnv.push "MOCK_GOAL_MODE=complete_on_2")
    { cwd := tmpDir.toString, prompt := "/goal Ship the fix", goalObjective? := some "Ship the fix", maxGoalRounds := 5 }
    (fun ln => goalLinesRef.modify (·.push ln))
  let goalPrompts ← IO.FS.readFile goalPromptLog
  let goalPromptLines := (goalPrompts.splitOn "\n").filter (!·.trimAscii.toString.isEmpty)
  assertEq "OpenCode ACP goal loop exits 0 when marker arrives" goalCode 0
  assertEq "OpenCode ACP goal loop runs 2 rounds until completion marker" goalPromptLines.length 2
  assertTrue "OpenCode ACP goal loop formats round 0 and continuation without raw /goal"
    ((goalPrompts.splitOn "[Goal mode]").length > 1 &&
     (goalPrompts.splitOn "[Goal mode — continuation 2]").length > 1 &&
     (goalPrompts.splitOn "\"/goal ").length == 1)

  -- 2. Empty output fails closed instead of looping infinitely.
  let emptyLinesRef ← IO.mkRef (#[] : Array String)
  let emptyCode ← runOpenCodeAcpTurn goalAcpBin.toString (acpEnv.push "MOCK_GOAL_MODE=empty")
    { cwd := tmpDir.toString, prompt := "/goal Ship the fix", goalObjective? := some "Ship the fix", maxGoalRounds := 5 }
    (fun ln => emptyLinesRef.modify (·.push ln))
  let emptyLines ← emptyLinesRef.get
  assertEq "OpenCode ACP goal loop fails closed on empty output" emptyCode 1
  assertTrue "OpenCode ACP goal loop reports empty output error"
    (emptyLines.any (fun ln => (ln.splitOn "OpenCode goal turn ended with empty output").length > 1))

  -- 3. Budget cap stops cleanly after maxGoalRounds.
  let capCode ← runOpenCodeAcpTurn goalAcpBin.toString (acpEnv.push "MOCK_GOAL_MODE=never_complete")
    { cwd := tmpDir.toString, prompt := "/goal Keep going", goalObjective? := some "Keep going", maxGoalRounds := 2 }
    (fun _ => pure ())
  let capPrompts ← IO.FS.readFile goalPromptLog
  let capPromptLines := (capPrompts.splitOn "\n").filter (!·.trimAscii.toString.isEmpty)
  assertEq "OpenCode ACP goal loop exits 0 at maxGoalRounds cap" capCode 0
  assertEq "OpenCode ACP goal loop respects maxGoalRounds cap" capPromptLines.length 2

  IO.FS.removeDirAll tmpDir

open OrbBin.ClaudeControl in
private def runCodexMessageBoundaryTests : IO Unit := do
  let localSid := some "local-thread"
  assertEq "Codex Core fallback never inherits a rejected local thread"
    (turnSessionId true none localSid) none
  assertEq "Codex follow-up resumes the successful Core thread"
    (turnSessionId false none (some "core-thread")) (some "core-thread")
  assertEq "An explicit session takes precedence on ordinary turns"
    (turnSessionId false localSid (some "previous")) localSid
  -- Codex emits complete assistant items on either side of a tool call.
  let mut codexText := ""
  for line in #[
    "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"id\":\"a\",\"text\":\"Checking.\"}}",
    "{\"type\":\"item.started\",\"item\":{\"type\":\"command_execution\",\"id\":\"tool\"}}",
    "{\"type\":\"item.completed\",\"item\":{\"type\":\"command_execution\",\"id\":\"tool\"}}",
    "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"id\":\"b\",\"text\":\"abc123\"}}"
  ] do
    let parsed := parseOneShotHarnessEvent "codex" line
    if !parsed.textDelta.isEmpty then
      codexText := codexText ++ (joinHarnessText "codex" codexText none parsed).1
  assertEq "Codex tool commentary and final item retain a paragraph boundary" codexText "Checking.\n\nabc123"
  let usage := fun (h fields : String) =>
    let ev := parseOneShotHarnessEvent h ("{\"type\":\"turn.completed\",\"usage\":{" ++ fields ++ "}}")
    (ev.inputTokens?, ev.cacheReadTokens?, ev.outputTokens?)
  assertEq "Codex cached input is included in input, not a second prompt"
    (usage "codex" "\"input_tokens\":100,\"cached_input_tokens\":80,\"output_tokens\":7") (some 20, some 80, some 7)
  assertEq "Codex inclusive cache cannot underflow a UInt64 prompt"
    (usage "codex" "\"input_tokens\":2,\"cached_input_tokens\":3") (some 0, some 2, none)
  assertEq "Responses details cached input is also inclusive"
    (usage "codex" "\"input_tokens\":100,\"input_tokens_details\":{\"cached_tokens\":80}") (some 20, some 80, none)
  assertEq "Codex without cache keeps full input"
    (usage "codex" "\"input_tokens\":100") (some 100, none, none)
  assertEq "Separate cache reads stay additive"
    (usage "codex" "\"input_tokens\":20,\"cache_read_tokens\":80") (some 20, some 80, none)
  assertEq "OpenCode separate cache accounting stays additive"
    (usage "opencode" "\"input\":20,\"cache\":{\"read\":80}") (some 20, some 80, none)
  let codexChunk := parseOneShotHarnessEvent "codex" "{\"type\":\"text\",\"text\":\"lo\"}"
  assertEq "Codex partial text frames stay contiguous" (joinHarnessText "codex" "Hel" none codexChunk).1 "lo"

private def testAntigravityProviderDenial : IO Unit := do
  let agEvent := OrbBin.ClaudeControl.parseOneShotHarnessEvent "antigravity"
  let denied := "HTTP 403 PERMISSION_DENIED: terms of service (private-fixture.invalid)"
  let refusal := some "Google denied this Antigravity request and cited its terms of service. Review the account status with Google."
  assertEq "Provider terms refusal takes priority over a subsequent sign-in link"
    (agEvent (denied ++ " " ++ "Authentication required. Please visit https://accounts.google.com/o/oauth2/auth?state=test-marker")).errorMsg? refusal
  let structured := agEvent (renderCompact (.obj #[("event", .str "result"), ("result",
    .obj #[("status", .str "ERROR"), ("error", .obj #[("status", .str "PERMISSION_DENIED"),
      ("message", .str denied)])])]))
  assertEq "Structured provider refusal omits identifiers" structured.errorMsg? refusal
  assertEq "Other provider denials do not imply a terms violation" (agEvent "HTTP 403 forbidden").errorMsg?
    (some "Google denied this Antigravity request. Check the account’s access to the selected model.")
  assertEq "A terms reference alone does not classify a denial" (agEvent "terms of service").errorMsg? none
  -- 1 Dec 2026, node turn on dev: agy's result names the ban without any 403 marker.
  let banned := agEvent (renderCompact (.obj #[("event", .str "result"), ("result", .obj #[
    ("status", .str "ERROR"), ("response", .str ""),
    ("error", .str "This service has been disabled in this account for violation of Terms of Service. Please submit an appeal to continue using this product.")])]))
  assertEq "A ToS ban without a 403 marker is named, not 'Antigravity turn failed'" banned.errorMsg? refusal
  assertEq "The published ToS refusal is itself recognised (Core parks on it)"
    (OrbBin.ClaudeControl.isAntigravityTosBan refusal.get!) true
  -- 3 Dec 2026, ashur turn (0c4fde68): Google returned 503 UNAVAILABLE no capacity available.
  let capacityMsg := some "[orb:provider_unavailable] Google Antigravity servers are temporarily overloaded (503 UNAVAILABLE: no capacity available). Please retry in a moment."
  let capacityErr := agEvent (renderCompact (.obj #[("event", .str "result"), ("result", .obj #[
    ("status", .str "ERROR"), ("response", .str ""),
    ("error", .str "Our servers are experiencing high traffic right now, please try again in a minute. (UNAVAILABLE (code 503): No capacity available for model gemini-4-neon-medium on the server)")])]))
  assertEq "503 UNAVAILABLE capacity error surfaces a retryable provider_unavailable diagnostic" capacityErr.errorMsg? capacityMsg
  assertEq "AGY_ERROR 503 line also classifies as capacity error"
    (agEvent "AGY_ERROR: {\"short_error\":\"UNAVAILABLE (code 503): No capacity available\",\"error_code\":503,\"retryable\":true}").errorMsg? capacityMsg
  -- 5 Dec 2026, ashur turn (50ce5cd8): agy keyringAuth timed out after 10s over AirVPN relay even with a valid token.
  let authTimeoutMsg := some "[orb:provider_unavailable] Antigravity sign-in timed out while contacting Google (a VPN-routed account needs the node to reach the Core relay). Check its connection in Inference if retries keep failing."
  let authTimeoutErr := agEvent (renderCompact (.obj #[("event", .str "result"), ("result", .obj #[
    ("status", .str "ERROR"), ("response", .str ""),
    ("error", .str "authentication failed or timed out")])]))
  assertEq "Silent keyringAuth timeout tags [orb:provider_unavailable] for automatic transient retry" authTimeoutErr.errorMsg? authTimeoutMsg
  -- 8 Dec 2026, uruk (027dff7e) & local (ed796de3): transient upstream SSE EOF must surface
  -- a clear `[orb:provider_unavailable]` diagnostic so Goal Mode / retries recover automatically.
  let networkEofMsg := some "[orb:provider_unavailable] Antigravity lost its connection to Google mid-stream (transient network EOF). Please retry in a moment."
  assertEq "AGY_ERROR streamGenerateContent EOF classifies as retryable provider_unavailable"
    (agEvent "AGY_ERROR: {\"short_error\":\"agent executor error: generating and executing: request failed: Post \\\"https://daily-cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse\\\": EOF\",\"status\":\"UNKNOWN\",\"error_code\":2,\"retryable\":true}").errorMsg? networkEofMsg
  let localEofErr := agEvent (renderCompact (.obj #[("event", .str "result"), ("result", .obj #[
    ("status", .str "ERROR"), ("response", .str ""),
    ("error", .str "API error (attempt 4): request failed: Post \"https://daily-cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse\": EOF")])]))
  assertEq "Result event streamGenerateContent EOF classifies as retryable provider_unavailable"
    localEofErr.errorMsg? networkEofMsg
  let networkIssueErr := agEvent (renderCompact (.obj #[("event", .str "result"), ("result", .obj #[
    ("status", .str "ERROR"), ("response", .str ""),
    ("error", .str "There was a network issue connecting to the server, please try again.")])]))
  assertEq "Result event network issue message classifies as retryable provider_unavailable"
    networkIssueErr.errorMsg? networkEofMsg
  let tokenExpiredErr := agEvent "error: agent executor error: generating and executing: request failed: Post \"https://daily-cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse\": oauth2: token expired and refresh token is not set"
  assertEq "Mid-turn lent OAuth access-token expiry tags [orb:token_expired] for Core grant renewal"
    (tokenExpiredErr.errorMsg?.any (fun m => m.startsWith "[orb:token_expired]" && !m.contains "daily-cloudcode-pa")) true
  let interactiveLoginErr := agEvent "Authentication required. Please visit https://accounts.google.com/o/oauth2/auth?state=test"
  assertEq "Interactive OAuth sign-in prompt stays permanent (no provider_unavailable retry tag)"
    interactiveLoginErr.errorMsg?
    (some "Antigravity needs a native Google sign-in for the account on this machine, or the machine could not reach Google to use it (a VPN-routed account needs the node to reach the Core relay). Check its connection in Inference before retrying.")
  -- Antigravity spool watchdog prevents post-result / post-error / silent zombie hangs (3 Dec 2026).
  assertEq "Watchdog ignores non-antigravity harnesses"
    (OrbBin.ClaudeControl.antigravitySpoolWatchdogDecision "codex" true true 1000000 1000000) none
  assertEq "Watchdog reaps post-result zombie agy cleanly after 15s"
    (OrbBin.ClaudeControl.antigravitySpoolWatchdogDecision "antigravity" true false 20000 15000) (some (0, none))
  assertEq "Watchdog does not reap active agy during brief 503 backoff (<90s)"
    (OrbBin.ClaudeControl.antigravitySpoolWatchdogDecision "antigravity" false true 45000 0) none
  assertEq "Watchdog reaps hung agy 90s after repeated error_message steps"
    ((OrbBin.ClaudeControl.antigravitySpoolWatchdogDecision "antigravity" false true 90000 0).map Prod.fst) (some 124)
  assertEq "Watchdog reaps completely silent agy after 15m"
    ((OrbBin.ClaudeControl.antigravitySpoolWatchdogDecision "antigravity" false false 900000 0).map Prod.fst) (some 124)

  let nativeError := fun (code message : String) =>
    agEvent (renderCompact (.obj #[("event", .str "error"), ("code", .str code), ("message", .str message)]))
  assertEq "Core legacy error is visible before the node exit" (nativeError "" "Native turn unavailable").errorMsg?
    (some "Native turn unavailable")
  assertEq "Unknown native error does not echo text or codes"
    (nativeError "secret-code" "Native turn unavailable secret-value").errorMsg? (some "Antigravity turn failed")
  assertEq "Known native code ignores external message text" (nativeError "native_turn_timeout" "secret-value").errorMsg?
    (some "The native Antigravity turn reached its time limit.")
  assertEq "Native holder diagnostic is retained" (nativeError "" "Native profile or bound workspace unavailable").errorMsg?
    (some "Native profile or bound workspace unavailable")

private def checkRetiredGroupIdentity : IO Unit := do
  -- Simulate numerical PGID reuse: this live child now owns the number in a
  -- completed generation's handle. A delayed Stop must never signal it.
  let other ← spawnPgrp "/bin/sh" #["-c", "exec sleep 10"] (← environList)
  let expired : HarnessProcessGroup := {
    toSpawnedPgrp := other
    lock := ← Std.Mutex.new ()
    state := ← IO.mkRef (.reaped 0) }
  let warmMgr ← newWarmHarnessManager
  warmMgr.activeGroupsRef.set #[("stale-generation", expired)]
  stopHarnessRun warmMgr "stale-generation"
  let stillRunning := (← waitpidWnohang other.pid) == 0xFFFFFFFF
  if stillRunning then
    discard <| killSig (-other.pid) 9
    discard <| waitpidBlock other.pid
  assertTrue "delayed Stop preserves the process that reused a reaped PGID" stillRunning

private def testInterruptedPoll : IO Unit := do
  let t ← IO.mkRef 100
  let calls ← IO.mkRef (#[] : Array UInt32)
  let poll := fun ms => do
    calls.modify (·.push ms)
    t.modify (· + 4)
    pure (.error .eintr : LeanSys.Posix.SysResult Unit)
  let result ← pollUntil t.get poll 10
  assertTrue "EINTR expires" (matchesTimeout result)
  assertEq "EINTR retains deadline" (← calls.get) #[10, 6, 2]
  let ok ← pollUntil t.get (fun ms => if ms == 10 then poll ms else pure (.ok ())) 10
  assertTrue "EINTR then readable" (!isErr ok)
  let immediate ← pollUntil t.get (fun _ => pure (.ok ())) 0
  assertTrue "zero timeout still polls" (!isErr immediate)
  let bad ← pollUntil t.get (fun _ => pure (.error .ebadf)) 10
  assertTrue "fatal poll error preserved" (match bad with | .error .ebadf => true | _ => false)
where
  matchesTimeout : LeanSys.Posix.SysResult Unit → Bool
    | .error .eagain => true
    | _ => false

set_option maxRecDepth 2048 in
def runAllTests : IO UInt32 := do
  testInterruptedPoll
  checkRetiredGroupIdentity
  runCodexMessageBoundaryTests
  let prompt := "--model is part of this prompt\nwith 'quotes' and a trailing newline\n"
  assertEq "Antigravity delivers a flag-shaped prompt verbatim on stdin alongside model, effort, resume, and --disable-slash-commands"
    (OrbBin.ClaudeControl.buildOneShotHarnessInvocation "antigravity" prompt (some "custom-model") (some "high") (some "session"))
    { args := #["--model", "custom-model", "--effort", "high", "--conversation", "session", "--dangerously-skip-permissions", "--disable-slash-commands", "--output-format", "stream-json"],
      stdinPrompt? := some prompt }
  assertEq "Antigravity plan mode omits --dangerously-skip-permissions and keeps --disable-slash-commands"
    (OrbBin.ClaudeControl.buildOneShotHarnessInvocation "antigravity" prompt (some "custom-model") none none .plan)
    { args := #["--model", "custom-model", "--disable-slash-commands", "--output-format", "stream-json"], stdinPrompt? := some prompt }
  let proseGoalMention := "Please propose a plan and give me a /goal mentioning PLAN.md that I can send you"
  assertEq "Antigravity mid-sentence /goal mention keeps --disable-slash-commands so agy Stop Hook does not fire"
    (OrbBin.ClaudeControl.buildOneShotHarnessInvocation "antigravity" proseGoalMention (some "custom-model") none none)
    { args := #["--model", "custom-model", "--dangerously-skip-permissions", "--disable-slash-commands", "--output-format", "stream-json"],
      stdinPrompt? := some proseGoalMention }
  let realGoalPrompt := "/goal Execute PLAN.md end-to-end"
  assertEq "Antigravity canonical /goal turn enables native slash-command loop"
    (OrbBin.ClaudeControl.buildOneShotHarnessInvocation "antigravity" realGoalPrompt (some "custom-model") none none)
    { args := #["--model", "custom-model", "--dangerously-skip-permissions", "--output-format", "stream-json"],
      stdinPrompt? := some realGoalPrompt }
  -- 30 Nov 2026: a remote Antigravity turn failed with E2BIG ("Argument list too long") because
  -- its prompt was one argv element. No harness that reads stdin may take the prompt as an argument.
  let bigPrompt := String.join (List.replicate 20000 "line ünïcode -p --print=x\n")
  assertTrue "regression prompt exceeds twice the 128 KiB exec argument limit" (bigPrompt.utf8ByteSize > 256 * 1024)
  for harness in #["codex", "opencode", "antigravity", "grok", "pi"] do
    let inv := OrbBin.ClaudeControl.buildOneShotHarnessInvocation harness bigPrompt (some "m") (some "high") (some "ses_1") .bypassPermissions #["/tmp/a.png"]
    let argBytes := inv.args.foldl (fun n a => n + a.utf8ByteSize + 1) 0
    assertTrue s!"{harness}: >256 KiB prompt travels on stdin; no argument exceeds 64 KiB and argv stays under 4 KiB"
      (inv.stdinPrompt? == some bigPrompt && inv.args.all (·.utf8ByteSize ≤ 64 * 1024) && argBytes < 4096)

  let agEvent := OrbBin.ClaudeControl.parseOneShotHarnessEvent "antigravity"
  let sid := "a0d4056b-b8c8-476b-937e-e87917513ec0"
  let init := agEvent (renderCompact (.obj #[("event", .str "init"), ("conversation_id", .str sid)]))
  assertEq "Antigravity init binds native conversation" init.sessionId? (some sid)
  let chunk := agEvent "{\"event\":\"step_update\",\"step_update\":{\"step_type\":\"agent_response\",\"text_delta\":\"answer\"}}"
  assertEq "Antigravity response delta" chunk.textDelta "answer"
  let finalEvent := agEvent "{\"event\":\"result\",\"result\":{\"status\":\"SUCCESS\",\"response\":\"answer\",\"usage\":{\"input_tokens\":3}}}"
  assertEq "Antigravity terminal response is not repeated"
    (OrbBin.ClaudeControl.joinHarnessText "antigravity" chunk.textDelta none finalEvent).1 ""
  assertEq "Antigravity result-only response remains visible"
    (OrbBin.ClaudeControl.joinHarnessText "antigravity" "" none finalEvent).1 "answer"
  assertEq "Antigravity usage comes from the final event" finalEvent.inputTokens? (some 3)
  -- Distinct Antigravity `step_index` response steps get a clean paragraph break while chunks in one step stay contiguous.
  let agStepChunk := fun (idx : Nat) (txt : String) =>
    agEvent (renderCompact (.obj #[("event", .str "step_update"), ("step_update",
      .obj #[("step_index", .nat idx), ("step_type", .str "agent_response"), ("text_delta", .str txt)])]))
  let foldAgSteps := fun (evs : Array OrbBin.ClaudeControl.OneShotLineParsed) => Id.run do
    let mut full := ""
    let mut lastId? : Option String := none
    let mut tr : OrbBin.ClaudeControl.GoalEchoTracker := {}
    for p in evs do
      if p.activity?.isSome && !tr.currStep.isEmpty then tr := { tr with toolAfterCurr := true }
      if !p.textDelta.isEmpty then
        let (piece, nextId) := OrbBin.ClaudeControl.joinHarnessText "antigravity" full lastId? p
        tr := OrbBin.ClaudeControl.stepGoalEchoTracker tr full p piece
        full := full ++ piece
        lastId? := nextId
    return (full, OrbBin.ClaudeControl.finalizeGoalEchoText full tr)
  let (rawMultiStep, settledEcho) := foldAgSteps #[
    agStepChunk 10 "Checking...\n\n",
    agStepChunk 12 "Result: ",
    agStepChunk 12 "23\n",
    agStepChunk 14 "Result: 23\n\n<!-- GOAL_COMPLETE -->"
  ]
  assertEq "Antigravity step_index chunks stay contiguous within a step and add a paragraph break across steps"
    rawMultiStep "Checking...\n\nResult: 23\n\nResult: 23\n\n<!-- GOAL_COMPLETE -->"
  assertEq "Verbatim Antigravity Stop-Hook Goal echo folds to a single final answer while preserving earlier commentary"
    settledEcho "Checking...\n\nResult: 23\n\n<!-- GOAL_COMPLETE -->"
  let toolBetween := agEvent (renderCompact (.obj #[("event", .str "step_update"), ("step_update",
    .obj #[("conversation_id", .str sid), ("step_index", .nat 13), ("tool_name", .str "read_file"), ("state", .str "DONE")])]))
  let (rawToolBetween, settledToolBetween) := foldAgSteps #[
    agStepChunk 12 "Result: 23\n",
    toolBetween,
    agStepChunk 14 "Result: 23\n\n<!-- GOAL_COMPLETE -->"
  ]
  assertEq "Goal echo folding never collapses steps separated by a tool call" settledToolBetween rawToolBetween
  let toolStep := fun phase => agEvent (renderCompact (.obj #[("event", .str "step_update"), ("step_update",
    .obj #[("conversation_id", .str sid), ("step_index", .nat 2), ("tool_name", .str "write_file"), ("state", .str phase),
      ("tool_info", .obj #[("name", .str "write_file"), ("parameters", .obj #[("Path", .str "/tmp/demo.lean")]), ("output", .str "wrote 42 bytes")])])]))
  let began := (toolStep "ACTIVE").activity?
  let ended := (toolStep "DONE").activity?
  assertEq "Antigravity tool event retains its step id" (began.map (·.id)) (some s!"agy-{sid}-2")
  assertEq "Antigravity tool event captures detail and args" (began.map (fun t => (t.detail?, t.args?.isSome))) (some (some "/tmp/demo.lean", true))
  assertEq "Antigravity tool end settles the same card with result" (ended.map (fun t => (t.id, t.done, t.result?))) (some (s!"agy-{sid}-2", true, some "wrote 42 bytes"))
  let endedJv := ended.map (·.toJVal)
  assertEq "Antigravity tool JVal emits standard tool_call_id and tool_name"
    (endedJv.map (fun j => (j.fieldStr? "tool_call_id", j.fieldStr? "tool_name", j.fieldStr? "result")))
    (some (some s!"agy-{sid}-2", some "write_file", some "wrote 42 bytes"))
  let failure := agEvent "{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"fixture refusal\"}}"
  assertEq "Antigravity redacts unrecognized terminal errors" failure.errorMsg? (some "Antigravity turn failed")
  assertEq "Antigravity diagnostics are not displayed as assistant text" (agEvent "diagnostic").textDelta ""
  let authLine := "Authentication required. Please visit the URL to log in: https://accounts.google.com/o/oauth2/auth?state=test-marker"
  let authMessage := (agEvent authLine).errorMsg?
  assertEq "Antigravity login challenge gives an actionable, redacted error"
    (authMessage.any fun m => m.contains "native Google sign-in" && !m.contains "test-marker") true
  let verifyLine := "error: Eligibility check failed: Your current account is not eligible for Antigravity. Verify your account to continue.\n\nPlease verify your account in your browser to continue:\nhttps://accounts.google.com/v3/signin/continue?plt=test-marker"
  let verifyMessage := (agEvent (renderCompact (.obj #[("event", .str "result"),
    ("result", .obj #[("status", .str "ERROR"), ("error", .str verifyLine)])]))).errorMsg?
  assertEq "Antigravity verification request is named and redacted"
    (verifyMessage.any fun m => m.contains "verify this Antigravity account" && !m.contains "test-marker") true
  let starterModelErr := "Print mode: invalid model selection (--model \"gemini-4-neon-medium\" --effort \"\"): model gemini-4-neon-medium is not recognized as a known model or custom model in settings"
  let starterModelMsg := OrbBin.ClaudeControl.antigravityAccountError? starterModelErr
  assertEq "Antigravity Starter plan missing model is classified and surfaced cleanly"
    (OrbBin.ClaudeControl.isAntigravityModelUnavailable starterModelErr,
     starterModelMsg.any (·.contains "plan does not include the selected model"),
     starterModelMsg.any OrbBin.ClaudeControl.isAntigravityModelUnavailable)
    (true, true, true)
  assertEq "The published verification diagnostic is still recognized"
    (verifyMessage.any OrbBin.ClaudeControl.isAntigravityVerificationError,
     OrbBin.ClaudeControl.isAntigravityVerificationError "Antigravity account quota reached (429 RESOURCE_EXHAUSTED).") (true, false)
  -- 30 Nov: agy used this computer's keyring login, the local relay refused it, and the turn
  -- said Google wanted the account verified. An Orb refusal is never a verification request.
  let relayResult := fun (err : String) => (agEvent (renderCompact (.obj #[("event", .str "result"),
    ("result", .obj #[("status", .str "ERROR"), ("error", .str err)])]))).errorMsg?
  let oldRelay := "Eligibility check failed: request failed (code 403): HTML response \"Error response\". Please log out (/logout) and log back in (/login)."
  let newRelay := "Eligibility check failed: request failed (code 403): orb_local_relay_refused: the CLI did not use the mission login"
  let coreRefusal := "Eligibility check failed: request failed (code 503): {\"error\":\"native_vpn_route_required\"}"
  assertEq "An Orb relay or Core refusal is named as Orb's, never as Google's verification request"
    ([oldRelay, newRelay, coreRefusal].map fun e =>
      ((relayResult e).any (fun m => m.contains "not a problem with the Google account" && !m.contains "verify"),
       OrbBin.ClaudeControl.isAntigravityVerificationError e))
    [(true, false), (true, false), (true, false)]
  let outdated := "Your Orb desktop is out of date (build 684693f57). Run `rebuild`, then reopen Orb."
  assertEq "Core's outdated-desktop refusal is shown as written, never as verification"
    ((relayResult s!"Core accounts: {outdated}"), OrbBin.ClaudeControl.isAntigravityVerificationError outdated)
    (some outdated, false)
  assertEq "Core's refusal names its code"
    ((relayResult coreRefusal).any (·.contains "native_vpn_route_required")) true
  let authFailure := agEvent (renderCompact (.obj #[("event", .str "result"),
    ("result", .obj #[("status", .str "ERROR"), ("error", .str authLine)])]))
  assertEq "Structured Antigravity login failures use the same diagnostic" authFailure.errorMsg? authMessage
  let agGrouped := OrbBin.ClaudeControl.groupAntigravityModels #[
    ("gemini-4-carbon-low", "Carbon (Low)"),
    ("agy-model-high", "Carbon (High)"),
    ("gemini-4-argon-high", "Argon (High)"),
    ("agy-demo-medium", "Argon (Medium)"),
    ("gemini-4-neon-low", "Neon (Low)"),
    ("gemini-4-neon-high", "Neon (High)"),
    ("custom-v1", "Custom Model")
  ]
  assertEq "groupAntigravityModels deduplicates Carbon/Argon/Neon effort tiers"
    agGrouped #[("gemini-4-carbon", "Carbon"), ("gemini-4-argon", "Argon"), ("gemini-4-neon", "Neon"), ("custom-v1", "Custom Model")]
  assertEq "normalizeAntigravityCliModel defaults gemini-4-neon to medium"
    (OrbBin.ClaudeControl.normalizeAntigravityCliModel "gemini-4-neon" none) ("gemini-4-neon-medium", none)
  assertEq "normalizeAntigravityCliModel defaults bare Carbon and legacy Argon to medium"
    (OrbBin.ClaudeControl.normalizeAntigravityCliModel "gemini-4-carbon-eap" (some " "),
     OrbBin.ClaudeControl.normalizeAntigravityCliModel "agy-demo" none)
    (("gemini-4-carbon-medium", none), ("gemini-4-argon-medium", none))
  assertEq "normalizeAntigravityCliModel keeps an explicit high effort"
    (OrbBin.ClaudeControl.normalizeAntigravityCliModel "gemini-4-neon" (some "high")) ("gemini-4-neon-high", none)
  assertEq "an unset effort resolves to medium on the harnesses that take one"
    (#["claudecode", "codex", "pi"].map (OrbBin.ClaudeControl.resolveModelEffort · none))
    #[some "medium", some "medium", some "medium"]
  assertEq "a blank effort is unset; an explicit effort is kept as chosen"
    (OrbBin.ClaudeControl.resolveModelEffort "codex" (some "  "),
     OrbBin.ClaudeControl.resolveModelEffort "codex" (some " xhigh "),
     OrbBin.ClaudeControl.resolveModelEffort "claudecode" (some "high"))
    (some "medium", some "xhigh", some "high")
  assertEq "harnesses without an effort argument keep their own default"
    (#["antigravity", "opencode", "grok", "vibe"].map (OrbBin.ClaudeControl.resolveModelEffort · none))
    #[none, none, none, none]
  assertEq "normalizeAntigravityCliModel maps gemini-4-neon-eap + medium"
    (OrbBin.ClaudeControl.normalizeAntigravityCliModel "gemini-4-neon-eap" (some "medium")) ("gemini-4-neon-medium", none)
  assertEq "normalizeAntigravityCliModel keeps explicit variant when effort is none"
    (OrbBin.ClaudeControl.normalizeAntigravityCliModel "antigravity/gemini-4-neon-low" none) ("gemini-4-neon-low", none)
  testAntigravityProviderDenial
  runOpenCodeAcpTests
  runPiStreamReplayTests
  IO.println "=== OrbBin Wave 1 Companion Binaries Self-Test ==="

  -- 1. Spec gates & framing
  assertEq "verifySshSignForward blocks unapproved SK sign"
    (verifySshSignForward 64 13 1 0 1) 0
  assertEq "verifySshSignForward admits approved SK sign"
    (verifySshSignForward 64 13 1 1 1) 1
  assertEq "verifySshSignForward admits non-SK sign without FIDO"
    (verifySshSignForward 64 13 0 0 1) 1
  assertEq "verifyMcpSecretPersistence rejects non-mcp1 token"
    (verifyMcpSecretPersistence 0 1 1 1 1) 0
  assertEq "verifyMcpSecretPersistence admits private 0600 mcp1"
    (verifyMcpSecretPersistence 1 1 1 1 1) 1
  assertEq "verifyStdioJsonRpcFrame rejects >1 MiB line"
    (verifyStdioJsonRpcFrame 1048577 1 0 8) 0
  assertEq "verifyStdioJsonRpcFrame rejects 9th concurrent slot"
    (verifyStdioJsonRpcFrame 128 1 8 8) 0
  assertEq "verifyStdioJsonRpcFrame admits valid frame"
    (verifyStdioJsonRpcFrame 128 1 7 8) 1

  -- 2. Base64, UUID v4, private 0700/0600 atomic files
  let sample := "mcp1.session-test-payload!@#".toUTF8
  let b64Std := base64Encode sample false true
  assertTrue "Base64 std round-trip" (base64Decode? b64Std == some sample)
  let b64Url := base64Encode sample true false
  assertTrue "Base64 URL-safe nopad round-trip" (base64Decode? b64Url == some sample)
  let u1 ← newUuidV4
  assertTrue "UUID v4 canonical parse" (parseUuidCanonical? u1 == some u1)

  let tmpDir := System.FilePath.mk "/tmp" / s!"orb-bin-selftest-{u1}"
  let dirRes ← ensurePrivateDir0700 tmpDir
  assertTrue "ensurePrivateDir0700 succeeds" dirRes.isOk
  let stDir ← statPath tmpDir.toString
  assertTrue "tmpDir mode is 0700" (stDir.exists_ && stDir.isDir && (stDir.mode &&& 0o777) == 0o700)
  let secFile := tmpDir / "credential"
  let wrRes ← persistScopedCredential secFile "mcp1.valid-token"
  assertTrue "persistScopedCredential accepts mcp1.*" wrRes.isOk
  let wrBad ← persistScopedCredential secFile "owner-jwt-token"
  assertTrue "persistScopedCredential rejects non-mcp1.*" (isErr wrBad)
  let stFile ← statPath secFile.toString
  assertTrue "credential mode is 0600" (stFile.exists_ && stFile.isReg && (stFile.mode &&& 0o777) == 0o600)

  -- 3. RFC 8259 JSON parser & escape round-trip
  let complexJson := "{\"a\":123,\"b\":[true,false,null,\"hello\\n\\\"world\\\"\\u0041\"],\"nested\":{\"k\":-42}}"
  match Json.parse complexJson with
  | .error e => throw <| IO.userError s!"JSON parse failed: {e}"
  | .ok parsed =>
    assertEq "JSON field a" (parsed.fieldNat? "a") (some 123)
    let reparsed := Json.parse (renderCompact parsed)
    match reparsed with
    | .ok rp => assertEq "JSON renderCompact round-trip" rp parsed
    | .error e => throw <| IO.userError s!"JSON reparse failed: {e}"

  -- 4. SSH SK sign request parser (`fido-agent-proxy`)
  let ktBytes := "sk-ssh-ed25519@openssh.com".toUTF8
  let mkSshStr := fun (bs : ByteArray) =>
    let n := bs.size.toUInt32
    ByteArray.mk #[((n >>> 24) &&& 0xFF).toUInt8, ((n >>> 16) &&& 0xFF).toUInt8, ((n >>> 8) &&& 0xFF).toUInt8, (n &&& 0xFF).toUInt8] ++ bs
  let keyBlob := mkSshStr ktBytes ++ mkSshStr (ByteArray.mk #[1, 2, 3, 4])
  let signPayload := ByteArray.mk #[13] ++ mkSshStr keyBlob ++ mkSshStr "challenge".toUTF8 ++ ByteArray.mk #[0, 0, 0, 0]
  match parseSignRequestKeyInfo? signPayload with
  | none => throw <| IO.userError "Failed parsing SSH_AGENTC_SIGN_REQUEST"
  | some (kt, fp) =>
    assertEq "Parsed SK key type" kt "sk-ssh-ed25519@openssh.com"
    assertTrue "Parsed SK fingerprint prefix" (fp.startsWith "SHA256:")
    assertTrue "isSkKeyType true" (isSkKeyType kt)

  -- 5. `orb-privd` / `orb-sudo` policy & `Orb.Kernel.privdCommandStep`
  assertTrue "isStrictSemver accepts 1.3.0" (isStrictSemver "1.3.0")
  assertTrue "isStrictSemver rejects 1.3.0-beta;rm" (!isStrictSemver "1.3.0-beta;rm")
  assertEq "hasUnsafeClientEnv blocks LD_PRELOAD"
    (hasUnsafeClientEnv #[("LD_PRELOAD", "/tmp/evil.so")]) 1
  assertEq "hasUnsafeClientEnv allows LANG"
    (hasUnsafeClientEnv #[("LANG", "C.UTF-8")]) 0
  assertEq "checkScopeRestrictions ops_read journalctl == 1793"
    (← checkScopeRestrictions "ops_read" #[] #["journalctl", "-u", "orb-core", "-n", "20", "--no-pager"] (some "/var/log")).toOption
    (some 1793)
  assertEq "checkScopeRestrictions service_deploy systemctl == 1794"
    (← checkScopeRestrictions "service_deploy" #["orb-core"] #["systemctl", "restart", "orb-core.service"] (some "/root")).toOption
    (some 1794)
  assertTrue "checkScopeRestrictions rejects metachar"
    (isErr (← checkScopeRestrictions "ops_read" #[] #["ps; id"] (some "/root")))
  assertTrue "checkScopeRestrictions rejects cwd traversal"
    (isErr (← checkScopeRestrictions "root_exec" #[] #["id"] (some "/var/lib/../../etc")))
  assertTrue "checkScopeRestrictions rejects wrong deploy unit"
    (isErr (← checkScopeRestrictions "service_deploy" #["orb-core"] #["systemctl", "restart", "postgres.service"] (some "/root")))
  assertTrue "checkScopeRestrictions rejects untrusted exe path"
    (isErr (← checkScopeRestrictions "ops_read" #[] #["/attacker-controlled/ps"] (some "/root")))

  -- 6. `palomactl` diagnostic clustering & PR gate recommendation
  let clustered := clusterDiagnostics "Foo.lean:12:4: error: type mismatch\nFoo.lean:99:1: error: type mismatch\nBar.lean:3:2: warning: unused\n"
  match clustered.asArr? with
  | none => throw <| IO.userError "clusterDiagnostics expected JSON array"
  | some clsArr =>
    assertEq "clusterDiagnostics unique_clusters" clsArr.size 2
    assertEq "clusterDiagnostics top count" (clsArr[0]!.fieldNat? "count") (some 2)
  assertEq "prGateRecommendation 8" (prGateRecommendation 8) "ready_for_review_or_merge"

  -- 7. `sandboxed-mcp` catalogue, overlays, ACP injection & Antigravity lock
  for (role, expectedMin) in [("executor", 44), ("coordinator", 56), ("operator", 71)] do
    let some catTxt := OrbBin.McpCatalog.catalogPrettyJsonForRole role
      | throw <| IO.userError s!"Missing catalog for {role}"
    match Json.parse catTxt with
    | .ok (.arr tools) =>
      assertTrue s!"Catalog {role} count ({tools.size} >= {expectedMin})" (tools.size ≥ expectedMin)
      for memTool in ["memory_search_knowledge", "memory_get_knowledge_page", "memory_get_knowledge_tree", "memory_recall",
                      "request_macbook_tether", "list_macbook_tethers", "revoke_macbook_tether",
                      "request_full_access", "request_privileged_access", "list_privileged_access", "revoke_privileged_access", "execute_privileged_command"] do
        assertTrue s!"Catalog {role} includes {memTool}"
          (tools.any (fun t => (t.fieldStr? "name") == some memTool))
      for removed in ["accept_project_track", "accept_project_track_evidence", "accept_task", "add_project_steer", "answer_project_decision", "board_status", "cancel_project_task", "get_project_tasks", "get_situation", "invalidate_project_track_evidence", "plan_project_tasks", "plan_tasks", "record_project_decision", "reject_task", "reopen_project_track", "review_task", "set_project_track", "update_project_task"] do
        assertTrue s!"Catalog {role} omits retired {removed}" (!(tools.any (·.fieldStr? "name" == some removed)))
        assertTrue s!"Retired {removed} is not mutating" (!OrbBin.McpCatalog.isMutatingControlTool removed)
      for unimpl in ["secret_put", "secret_delete", "secret_move", "start_workspace_job", "get_workspace_job", "cancel_workspace_job", "create_worktree", "remove_worktree", "merge_branch", "create_workspace", "update_workspace", "delete_workspace", "get_backend_auth_status", "deploy_sandboxed_sh", "list_cloud_models"] do
        assertTrue s!"Catalog {role} omits unimplemented {unimpl}" (!(tools.any (·.fieldStr? "name" == some unimpl)))
      for secMut in ["secret_put", "secret_delete", "secret_move"] do
        assertTrue s!"{secMut} is classified mutating" (OrbBin.McpCatalog.isMutatingControlTool secMut)
      if let some ums := tools.find? (·.fieldStr? "name" == some "update_mission_settings") then
        let mo := ((ums.fieldOrNull "inputSchema").fieldOrNull "properties").fieldOrNull "model_override"
        assertEq s!"Catalog {role} update_mission_settings model_override type is portable string"
          (mo.fieldStr? "type") (some "string")
      let some spawn := tools.find? (·.fieldStr? "name" == some "spawn_managed_machine")
        | throw <| IO.userError s!"Missing spawn_managed_machine for {role}"
      let schema := spawn.fieldOrNull "inputSchema"
      let props := schema.fieldOrNull "properties"
      let provider := props.fieldOrNull "provider"
      assertEq s!"Catalog {role} managed provider enum"
        (provider.fieldArr? "enum") (some #[.str "boat", .str "leanci", .str "colab"])
      -- The default is the instance's (`SANDBOXED_MANAGED_DEFAULT_PROVIDER`), never a schema constant.
      assertTrue s!"Catalog {role} managed provider has no fixed default" ((provider.field? "default").isNone)
      let spawnDesc := (spawn.fieldStr? "description").getD ""
      for term in ["instance's default provider", "provider_fallback", "supports_extend=false", "covers the whole task"] do
        assertTrue s!"Catalog {role} spawn description includes {term}" ((spawnDesc.splitOn term).length > 1)
      assertTrue s!"Catalog {role} spawn description names no fixed default provider"
        ((spawnDesc.splitOn "boat.dev, default").length == 1)
      let some extendTool := tools.find? (·.fieldStr? "name" == some "extend_managed_machine")
        | throw <| IO.userError s!"Missing extend_managed_machine for {role}"
      assertTrue s!"Catalog {role} extend says some providers cannot be extended"
        ((((extendTool.fieldStr? "description").getD "").splitOn "supports_extend=true").length > 1)
      assertTrue s!"Catalog {role} managed provider optional"
        (!((schema.fieldArr? "required").getD #[]).contains (.str "provider"))
      let size := props.fieldOrNull "size"
      assertEq s!"Catalog {role} catalog profile is string" (size.fieldStr? "type") (some "string")
      for restriction in ["enum", "const", "pattern", "anyOf", "oneOf"] do
        assertTrue s!"Catalog {role} live profiles not restricted by {restriction}"
          ((size.field? restriction).isNone)
      for (resource, needed) in [("cpu", 32), ("ram_gb", 96)] do
        let field := props.fieldOrNull resource
        assertEq s!"Catalog {role} {resource} integer" (field.fieldStr? "type") (some "integer")
        assertEq s!"Catalog {role} {resource} positive" (field.fieldNat? "minimum") (some 1)
        assertTrue s!"Catalog {role} {resource} accepts leanci 2xlarge"
          ((field.fieldNat? "maximum").getD needed ≥ needed)
      let some listMachines := tools.find? (·.fieldStr? "name" == some "list_managed_machines")
        | throw <| IO.userError s!"Missing list_managed_machines for {role}"
      for tool in [spawn, listMachines] do
        let desc := (tool.fieldStr? "description").getD ""
        for term in ["boat", "leanci", "colab", "opt-in", "catalog", "2xlarge", "32 vCPU/96 GiB", "t4", "disk"] do
          assertTrue s!"Catalog {role} managed description includes {term}" ((desc.splitOn term).length > 1)
      let some start := tools.find? (·.fieldStr? "name" == some "start_mission")
        | throw <| IO.userError s!"Missing start_mission for {role}"
      assertEq s!"Catalog {role} controller is optional boolean"
        ((((start.fieldOrNull "inputSchema").fieldOrNull "properties").fieldOrNull "controller").fieldStr? "type") (some "boolean")
      assertTrue s!"Catalog {role} start_mission omits unimplemented cloud property"
        ((((start.fieldOrNull "inputSchema").fieldOrNull "properties").field? "cloud").isNone)
      assertEq s!"Catalog {role} start_mission folder visibility matches root vs child launches"
        ((((start.fieldOrNull "inputSchema").fieldOrNull "properties").field? "folder").isSome) (role == "operator")
      for name in ["read_project_board", "write_project_board", "start_preview", "list_previews", "stop_preview"] do
        assertTrue s!"Catalog {role} includes {name}" (tools.any (·.fieldStr? "name" == some name))
      assertTrue "Project board writes are mutating" (OrbBin.McpCatalog.isMutatingControlTool "write_project_board")
      assertTrue "start_preview is mutating" (OrbBin.McpCatalog.isMutatingControlTool "start_preview")
      assertTrue "stop_preview is mutating" (OrbBin.McpCatalog.isMutatingControlTool "stop_preview")
      assertTrue "list_previews is read-only" (!OrbBin.McpCatalog.isMutatingControlTool "list_previews")
      let some requestDecision := tools.find? (·.fieldStr? "name" == some "request_user_decision")
        | throw <| IO.userError s!"Missing request_user_decision for {role}"
      let decisionProps := (requestDecision.fieldOrNull "inputSchema").fieldOrNull "properties"
      assertEq s!"Catalog {role} decision timeout defaults to 300 seconds"
        ((decisionProps.fieldOrNull "timeout_seconds").fieldNat? "default") (some 300)
      assertEq s!"Catalog {role} decision defaults to reversible"
        ((decisionProps.fieldOrNull "reversible").fieldBool? "default") (some true)
      assertTrue "Decision requests are mutating" (OrbBin.McpCatalog.isMutatingControlTool "request_user_decision")
      let remote := ((start.fieldOrNull "inputSchema").fieldOrNull "properties").fieldOrNull "remote_node_id"
      assertTrue s!"Catalog {role} provider-qualified managed placement"
        ((((remote.fieldStr? "description").getD "").splitOn "auto-managed:<provider>:<size>").length > 1)
    | _ => throw <| IO.userError s!"Failed parsing catalog JSON for {role}"

  -- 7b. `sandboxed-mcp` `--preflight-cache` zero-RTT hit & fail-closed rejection
  let cacheMission ← newUuidV4
  let cacheFile := tmpDir / "preflight.json"
  let expFuture : Int := Int.ofNat (← nowEpoch).toNat + 3600
  let mockCaps := JVal.obj #[
    ("contract_version", .str OrbBin.McpCatalog.contractVersion),
    ("identity", .obj #[("mission_id", .str cacheMission), ("role", .str "executor")]),
    ("limits", .obj #[("session_expires_at", .int expFuture)]),
    ("tools", .arr #[.obj #[("name", .str "memory_search_knowledge")]])
  ]
  let wrCache ← writePreflightCache cacheFile cacheMission "executor" "mcp1.cached-token" expFuture mockCaps
  assertTrue "writePreflightCache 0600 succeeds" wrCache.isOk
  let unreachableUrl := "http://127.0.0.1:9"
  let cachedClient ← match (← McpClient.create unreachableUrl "mcp1.cached-token" none "executor" (some cacheMission) none none none none (some cacheFile)) with
    | .ok c => pure c
    | .error e => throw <| IO.userError s!"McpClient.create failed: {e}"
  let cancelRef0 ← IO.mkRef false
  let initResp ← cachedClient.handleRpc (.obj #[("jsonrpc", .str "2.0"), ("id", .nat 1), ("method", .str "initialize")]) cancelRef0
  assertTrue "preflight-cache serves initialize in 0 HTTP RTTs" ((initResp.field? "result").isSome)
  let listResp ← cachedClient.handleRpc (.obj #[("jsonrpc", .str "2.0"), ("id", .nat 2), ("method", .str "tools/list")]) cancelRef0
  assertEq "preflight-cache serves tools/list in 0 HTTP RTTs"
    ((((listResp.fieldOrNull "result").fieldArr? "tools").getD #[]).size) 1
  -- Wrong mission_id must fail closed to live HTTP (and fail against 127.0.0.1:9)
  let otherMission ← newUuidV4
  let mismatchClient ← match (← McpClient.create unreachableUrl "mcp1.cached-token" none "executor" (some otherMission) none none none none (some cacheFile)) with
    | .ok c => pure c
    | .error e => throw <| IO.userError s!"McpClient.create mismatch failed: {e}"
  let mismatchPreflight ← mismatchClient.preflight
  assertTrue "preflight-cache fails closed on mission_id mismatch" (isErr mismatchPreflight)
  -- World-readable 0644 mode must fail closed
  let chmodOut ← IO.Process.output { cmd := "chmod", args := #["0644", cacheFile.toString] }
  assertEq "chmod 0644 preflight.json" chmodOut.exitCode 0
  let insecureClient ← match (← McpClient.create unreachableUrl "mcp1.cached-token" none "executor" (some cacheMission) none none none none (some cacheFile)) with
    | .ok c => pure c
    | .error e => throw <| IO.userError s!"McpClient.create insecure failed: {e}"
  let insecurePreflight ← insecureClient.preflight
  assertTrue "preflight-cache fails closed when mode != 0600" (isErr insecurePreflight)

  -- 7c. MCP-17 desktop_mcp fractional/scientific wait_seconds bounds, region & strict desktop_get_text validation + dispatchTool
  assertEq "MCP-17 parseWaitMillis 0.5" (OrbBin.DesktopMcp.parseWaitMillis (.num "0.5")) (some 500)
  assertEq "MCP-17 parseWaitMillis 1.25" (OrbBin.DesktopMcp.parseWaitMillis (.num "1.25")) (some 1250)
  assertEq "MCP-17 parseWaitMillis 2" (OrbBin.DesktopMcp.parseWaitMillis (.num "2")) (some 2000)
  assertEq "MCP-17 parseWaitMillis 1e0" (OrbBin.DesktopMcp.parseWaitMillis (.num "1e0")) (some 1000)
  assertEq "MCP-17 parseWaitMillis 5e-1" (OrbBin.DesktopMcp.parseWaitMillis (.num "5e-1")) (some 500)
  assertEq "MCP-17 parseWaitMillis 30" (OrbBin.DesktopMcp.parseWaitMillis (.num "30")) (some 30000)
  assertEq "MCP-17 parseWaitMillis 30.0000" (OrbBin.DesktopMcp.parseWaitMillis (.num "30.0000")) (some 30000)
  assertEq "MCP-17 parseWaitMillis 1e-300" (OrbBin.DesktopMcp.parseWaitMillis (.num "1e-300")) (some 0)
  assertEq "MCP-17 parseWaitMillis rejects above 30s cap" (OrbBin.DesktopMcp.parseWaitMillis (.num "30.001")) none
  assertEq "MCP-17 parseWaitMillis rejects sub-ms above 30s (30.0009)" (OrbBin.DesktopMcp.parseWaitMillis (.num "30.0009")) none
  assertEq "MCP-17 parseWaitMillis rejects sci sub-ms above 30s (3.00009e1)" (OrbBin.DesktopMcp.parseWaitMillis (.num "3.00009e1")) none
  assertEq "MCP-17 parseWaitMillis rejects DoS/wraparound 86400" (OrbBin.DesktopMcp.parseWaitMillis (.num "86400")) none
  assertEq "MCP-17 parseWaitMillis rejects 5000000" (OrbBin.DesktopMcp.parseWaitMillis (.num "5000000")) none
  assertEq "MCP-17 parseWaitMillis rejects negative" (OrbBin.DesktopMcp.parseWaitMillis (.num "-1")) none
  assertEq "MCP-17 parseWaitMillis rejects non-number" (OrbBin.DesktopMcp.parseWaitMillis (.str "0.5")) none
  assertTrue "MCP-17 validateScreenshotArgs accepts wait_seconds=null"
    (OrbBin.DesktopMcp.validateScreenshotArgs (.obj #[("display", .str ":99"), ("wait_seconds", .null)]) |>.isOk)
  assertTrue "MCP-17 validateScreenshotArgs rejects non-object region"
    (!(OrbBin.DesktopMcp.validateScreenshotArgs (.obj #[("display", .str ":99"), ("region", .str "full")]) |>.isOk))
  assertTrue "MCP-17 validateScreenshotArgs rejects non-positive region width"
    (!(OrbBin.DesktopMcp.validateScreenshotArgs (.obj #[("display", .str ":99"), ("region", .obj #[("x", .nat 0), ("y", .nat 0), ("width", .nat 0), ("height", .nat 10)])]) |>.isOk))
  assertTrue "MCP-17 desktop_get_text accepts omitted method"
    (OrbBin.DesktopMcp.validateGetTextArgs (.obj #[("display", .str ":99")]) |>.isOk)
  assertTrue "MCP-17 desktop_get_text accepts method=ocr"
    (OrbBin.DesktopMcp.validateGetTextArgs (.obj #[("display", .str ":99"), ("method", .str "ocr")]) |>.isOk)
  assertTrue "MCP-17 desktop_get_text rejects method=accessibility"
    (!(OrbBin.DesktopMcp.validateGetTextArgs (.obj #[("display", .str ":99"), ("method", .str "accessibility")]) |>.isOk))
  assertTrue "MCP-17 desktop_get_text rejects non-string method"
    (!(OrbBin.DesktopMcp.validateGetTextArgs (.obj #[("display", .str ":99"), ("method", .nat 1)]) |>.isOk))
  assertTrue "MCP-17 desktop_get_text rejects unsupported max_depth"
    (!(OrbBin.DesktopMcp.validateGetTextArgs (.obj #[("display", .str ":99"), ("method", .str "ocr"), ("max_depth", .nat 4)]) |>.isOk))
  assertTrue "MCP-17 desktop_get_text rejects unknown element_id"
    (!(OrbBin.DesktopMcp.validateGetTextArgs (.obj #[("display", .str ":99"), ("element_id", .str "btn-1")]) |>.isOk))
  let dmCounterLock ← Std.Mutex.new (99 : Nat)
  let dmDisplayLocks ← Std.Mutex.new (#[] : Array (Nat × Std.Mutex Unit))
  let dmCapErr ← OrbBin.DesktopMcp.dispatchTool dmCounterLock dmDisplayLocks "desktop_screenshot"
    (.obj #[("display", .str ":99"), ("wait_seconds", .num "86400")])
  assertEq "MCP-17 dispatchTool desktop_screenshot rejects unbounded wait_seconds immediately"
    (dmCapErr.fieldBool? "isError") (some true)
  let dmRegErr ← OrbBin.DesktopMcp.dispatchTool dmCounterLock dmDisplayLocks "desktop_screenshot"
    (.obj #[("display", .str ":99"), ("region", .str "full")])
  assertEq "MCP-17 dispatchTool desktop_screenshot rejects non-object region"
    (dmRegErr.fieldBool? "isError") (some true)
  let dmTxtErr ← OrbBin.DesktopMcp.dispatchTool dmCounterLock dmDisplayLocks "desktop_get_text"
    (.obj #[("display", .str ":99"), ("role", .str "button")])
  assertEq "MCP-17 dispatchTool desktop_get_text rejects unknown role arg"
    (dmTxtErr.fieldBool? "isError") (some true)

  let srvDummy := JVal.obj #[("name", .str "sandboxed"), ("command", .str "/bin/sandboxed-mcp"), ("args", .arr #[]), ("env", .arr #[])]
  let acpNew := "{\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"/work\",\"mcpServers\":[{\"name\":\"other\"},{\"name\":\"sandboxed\",\"command\":\"stale\"}]}}".toUTF8
  match transformGrokAcpFrame acpNew srvDummy with
  | .error e => throw <| IO.userError s!"ACP frame transform failed: {e}"
  | .ok outBytes =>
    let .ok j := Json.parseBytes outBytes | throw <| IO.userError "ACP output invalid JSON"
    let some srvs := (j.fieldOrNull "params").fieldArr? "mcpServers" | throw <| IO.userError "missing mcpServers"
    assertEq "ACP preserved sibling + injected sandboxed" srvs.size 2
    assertEq "ACP first server is other" (srvs[0]!.fieldStr? "name") (some "other")
    assertEq "ACP second server is sandboxed" (srvs[1]!.fieldStr? "command") (some "/bin/sandboxed-mcp")

  let agyWs := tmpDir / "agy-ws"
  IO.FS.createDirAll (agyWs / ".agents")
  let origCfg := "{\"mcpServers\":{\"user\":{\"command\":\"user-server\"}}}".toUTF8
  IO.FS.writeBinFile (agyWs / ".agents" / "mcp_config.json") origCfg
  let agyInstallCfg := JVal.obj #[("mcpServers", .obj #[("sandboxed", .obj #[("command", .str "scoped-srv")])])]
  match (← installAntigravityOverlay agyWs agyInstallCfg) with
  | .error e => throw <| IO.userError s!"Antigravity overlay install failed: {e}"
  | .ok ov =>
    let secondAttempt ← installAntigravityOverlay agyWs agyInstallCfg
    assertTrue "Antigravity flock blocks concurrent run" (isErr secondAttempt)
    restoreAntigravityOverlay ov
    let restored ← IO.FS.readBinFile (agyWs / ".agents" / "mcp_config.json")
    assertTrue "Antigravity overlay restores exact original bytes" (restored == origCfg)

  -- Stale Orb-managed runtime entry (no sibling servers) is replaced and cleaned up on restore.
  let staleOnlyWs := tmpDir / "agy-stale-only"
  IO.FS.createDirAll (staleOnlyWs / ".agents")
  let staleEntry := JVal.obj #[
    ("command", .str "/usr/local/bin/sandboxed-mcp"),
    ("args", .arr #[
      .str "--api-url", .str "https://orbcore.thomas.md",
      .str "--token-file", .str "/tmp/sandboxed-mcp-44f416f9-ad23-4a80-b093-1511c3de695a/credential",
      .str "--mission-id", .str "f5e86c78-23ef-4745-9ea2-82e6a02e3188",
      .str "--profile", .str "executor"
    ])
  ]
  IO.FS.writeBinFile (staleOnlyWs / ".agents" / "mcp_config.json")
    (renderPretty (.obj #[("mcpServers", .obj #[("sandboxed", staleEntry)])])).toUTF8
  match (← installAntigravityOverlay staleOnlyWs agyInstallCfg) with
  | .error e => throw <| IO.userError s!"Antigravity stale-only overlay recovery failed: {e}"
  | .ok ov =>
    restoreAntigravityOverlay ov
    let existsAfter ← (staleOnlyWs / ".agents" / "mcp_config.json").pathExists
    assertTrue "Antigravity stale-only overlay removes file on restore" (!existsAfter)

  -- Stale Orb-managed runtime entry with sibling user server preserves sibling on restore.
  let staleSiblingWs := tmpDir / "agy-stale-sibling"
  IO.FS.createDirAll (staleSiblingWs / ".agents")
  IO.FS.writeBinFile (staleSiblingWs / ".agents" / "mcp_config.json")
    (renderPretty (.obj #[("mcpServers", .obj #[
      ("user", .obj #[("command", .str "user-server")]),
      ("sandboxed", staleEntry)
    ])])).toUTF8
  match (← installAntigravityOverlay staleSiblingWs agyInstallCfg) with
  | .error e => throw <| IO.userError s!"Antigravity stale-sibling overlay recovery failed: {e}"
  | .ok ov =>
    restoreAntigravityOverlay ov
    let restoredBytes ← IO.FS.readBinFile (staleSiblingWs / ".agents" / "mcp_config.json")
    let .ok restoredJson := Json.parseBytes restoredBytes | throw <| IO.userError "restored mcp_config invalid JSON"
    let srvs := restoredJson.fieldOrNull "mcpServers"
    assertTrue "Antigravity stale-sibling preserves user server" (srvs.field? "user").isSome
    assertTrue "Antigravity stale-sibling strips stale sandboxed entry" (srvs.field? "sandboxed").isNone

  -- User-defined `sandboxed` MCP server is still rejected.
  let userConflictWs := tmpDir / "agy-user-conflict"
  IO.FS.createDirAll (userConflictWs / ".agents")
  IO.FS.writeBinFile (userConflictWs / ".agents" / "mcp_config.json")
    "{\"mcpServers\":{\"sandboxed\":{\"command\":\"custom-user-mcp\"}}}".toUTF8
  let conflictAttempt ← installAntigravityOverlay userConflictWs agyInstallCfg
  assertTrue "Antigravity rejects non-managed user sandboxed server" (isErr conflictAttempt)

  -- 8. Companion MCP tool counts + HS256 JWT minting
  assertEq "workspace-mcp tool count" OrbBin.WorkspaceMcp.toolDefinitions.size 8
  assertEq "desktop-mcp tool count" OrbBin.DesktopMcp.toolDefinitions.size 9
  assertEq "automation-manager-mcp tool count" OrbBin.AutomationMcp.toolDefinitions.size 7
  let jwt ← OrbBin.AutomationMcp.mintServiceJwt "unit-test-secret"
  assertEq "HS256 JWT has 3 dot-separated segments" (jwt.splitOn ".").length 3

  -- 9. `palomactl` snapshot-directory models, RFC3339 validation & task-based `dispatch-plan`
  let snapDir := tmpDir / "snaps"
  IO.FS.createDirAll snapDir
  let snapBase := JVal.obj #[
    ("schema_version", .nat 1),
    ("provider_id", .str "openai"),
    ("access_profile", .str "api_key"),
    ("source", .str "curated"),
    ("completeness", .str "complete"),
    ("models", .arr #[
      .obj #[("id", .str "gpt-5"), ("name", .str "GPT-5")],
      .obj #[("id", .str "gpt-4o"), ("name", .str "GPT-4o")]
    ])
  ]
  IO.FS.writeFile (snapDir / "openai-api_key.json") (renderPretty snapBase ++ "\n")
  let loadedSnaps ← loadSnapshotDir snapDir
  assertTrue "loadSnapshotDir validates matching filename" loadedSnaps.isOk
  let snapPartial := JVal.obj #[
    ("schema_version", .nat 1),
    ("provider_id", .str "openai"),
    ("access_profile", .str "api_key"),
    ("source", .str "discovery"),
    ("observed_at", .str "2026-11-06T08:00:00Z"),
    ("completeness", .str "partial"),
    ("models", .arr #[
      .obj #[("id", .str "gpt-5-mini"), ("name", .str "GPT-5 Mini")]
    ])
  ]
  match mergeSnapshotJson snapBase snapPartial with
  | .error e => throw <| IO.userError s!"mergeSnapshotJson failed: {e}"
  | .ok mergedSnap =>
    assertEq "partial snapshot merge preserves existing + adds incoming"
      ((mergedSnap.fieldArr? "models").getD #[]).size 3
  let diffJ := snapshotDiffJson snapBase snapPartial
  assertEq "partial diff marks removals non-authoritative"
    (diffJ.fieldBool? "removals_authoritative") (some false)

  IO.FS.writeFile (snapDir / "mismatch-name.json") (renderPretty snapBase ++ "\n")
  let badSnapLoad ← loadSnapshotDir snapDir
  assertTrue "loadSnapshotDir rejects filename/provider mismatch" (isErr badSnapLoad)

  assertTrue "parseRfc3339Epoch? accepts UTC Z" (parseRfc3339Epoch? "2099-01-01T00:00:00Z").isSome
  assertTrue "parseRfc3339Epoch? accepts fractional UTC Z" (parseRfc3339Epoch? "2099-01-01T00:00:00.125Z").isSome
  assertTrue "parseRfc3339Epoch? accepts +02:00" (parseRfc3339Epoch? "2099-01-01T02:00:00+02:00").isSome
  assertTrue "parseRfc3339Epoch? rejects invalid timestamp" (parseRfc3339Epoch? "not-a-timestamp").isNone
  assertTrue "parseRfc3339Epoch? rejects non-digit fractional suffix" (parseRfc3339Epoch? "2099-01-01T00:00:00.garbageZ").isNone
  assertTrue "parseRfc3339Epoch? rejects empty fractional suffix" (parseRfc3339Epoch? "2099-01-01T00:00:00.Z").isNone
  assertTrue "parseRfc3339Epoch? rejects double dot fractional suffix" (parseRfc3339Epoch? "2099-01-01T00:00:00.1.2Z").isNone

  assertTrue "resolveTrustedBinary? resolves /bin/sh (even when symlinked)"
    (← resolveTrustedBinary? "/bin/sh").isSome
  assertTrue "resolveTrustedBinary? resolves bare sh"
    (← resolveTrustedBinary? "sh").isSome

  let palomaWs := tmpDir / "paloma-ws"
  IO.FS.createDirAll (palomaWs / ".paloma" / "fixtures")
  IO.FS.createDirAll (palomaWs / ".paloma" / "modes")
  IO.FS.createDirAll (palomaWs / ".paloma" / "projects")
  IO.FS.createDirAll (palomaWs / "docs")
  IO.FS.writeFile (palomaWs / ".paloma" / "modes" / "orb.json")
    "{\"project\":\"orb\",\"mode\":\"conservative\",\"until\":\"2099-01-01T00:00:00Z\"}\n"
  IO.FS.writeFile (palomaWs / ".paloma" / "fixtures" / "tasks.json")
    "[{\"id\":\"t-exp\",\"project\":\"orb\",\"status\":\"ready\",\"intent\":\"explore alternative proof\"},{\"id\":\"t-std\",\"project\":\"orb\",\"status\":\"ready\",\"intent\":\"fix bug\"}]\n"
  match (← buildDispatchPlanJson palomaWs "orb") with
  | .error e => throw <| IO.userError s!"buildDispatchPlanJson failed: {e}"
  | .ok plan =>
    let disp := (plan.fieldArr? "dispatch").getD #[]
    assertEq "conservative mode dispatches only 1 safe task" disp.size 1
    assertEq "conservative mode selects standard task over exploration"
      (disp[0]!.fieldStr? "task_id") (some "t-std")
    assertEq "conservative mode sets null reason when safe task is dispatched"
      (plan.field? "reason") (some .null)

  -- Local tracker doc scan + drift detection (`ShortMissionId`, `StaleMissionRef`, `LiveMismatch`, `PrListedOpenButMerged`)
  IO.FS.writeFile (palomaWs / ".paloma" / "fixtures" / "missions.json")
    "[{\"id\":\"11111111-1111-4111-8111-111111111111\",\"status\":\"active\"}]\n"
  IO.FS.writeFile (palomaWs / ".paloma" / "fixtures" / "pr-lfglabs-dev__verity-103.json")
    "{\"state\":\"closed\",\"draft\":false,\"merged\":true,\"checks\":[]}\n"
  IO.FS.writeFile (palomaWs / ".paloma" / "projects" / "verity.md")
    "Repo: lfglabs-dev/verity\nmission abc1234\nmission: 22222222-2222-4222-8222-222222222222\nmission: 11111111-1111-4111-8111-111111111111\nstatus: blocked\nPR #103 open\n"
  IO.FS.writeFile (palomaWs / "docs" / "PALOMA_EXTRA.md")
    "- [x]UX1: wire feature\n"
  let localSt ← buildLocalState palomaWs
  let docArr := (localSt.fieldArr? "project_docs").getD #[]
  let driftArr := (localSt.fieldArr? "drift").getD #[]
  assertEq "scanProjectDocs finds .paloma/projects + docs/PALOMA_*.md" docArr.size 2
  assertTrue "detectLocalDrift finds short_mission_id"
    (driftArr.any (fun d => d.fieldStr? "kind" == some "short_mission_id"))
  assertTrue "detectLocalDrift finds stale_mission_ref"
    (driftArr.any (fun d => d.fieldStr? "kind" == some "stale_mission_ref"))
  assertTrue "detectLocalDrift finds live_mismatch"
    (driftArr.any (fun d => d.fieldStr? "kind" == some "live_mismatch"))
  assertTrue "detectLocalDrift finds pr_listed_open_but_merged"
    (driftArr.any (fun d => d.fieldStr? "kind" == some "pr_listed_open_but_merged"))
  let parsedChecklist := parseTrackerMarkdown "- [x] A1: ship feature\n- [ ] no code item here\n- [ ] Réparer interface Δ1\n"
  assertEq "parseTrackerMarkdown item count" parsedChecklist.size 3
  assertEq "parseTrackerMarkdown normalizes code key" parsedChecklist[0]!.key "a1"
  assertEq "parseTrackerMarkdown derives title key" parsedChecklist[1]!.key "no-code-item-here"
  assertEq "parseTrackerMarkdown preserves & lowercases Unicode alphanumeric title"
    parsedChecklist[2]!.key "réparer-interface-δ1"

  -- TOML validation-matrix syntax (single-quoted literal strings, multiline arrays, trailing commas, inline-table gates, 4/5-quote multiline strings)
  let tomlMatrix :=
    "version = 1\nproject = 'verity-core'\n\n[[gates]]\nid = 'build'\ncommand = [\n  'lake',\n  \"build\",\n] # trailing comma + multiline\nrequired = true\n"
  match parseValidationMatrixText tomlMatrix >>= validateMatrixJson with
  | .error e => throw <| IO.userError s!"parseValidationMatrixText TOML failed: {e}"
  | .ok mat =>
    assertEq "TOML validation matrix project" (mat.fieldStr? "project") (some "verity-core")
    let gs := (mat.fieldArr? "gates").getD #[]
    assertEq "TOML validation matrix gate count" gs.size 1
    let cmdArr := ((gs[0]!.fieldArr? "command").getD #[]).filterMap JVal.asStr?
    assertEq "TOML validation matrix multiline command" cmdArr #["lake", "build"]

  let inlineMatrix :=
    "project = \"orb\"\ngates = [{ id = \"build\", command = [\"sh\", \"-c\", \"\"\"echo \"hello\"\"\"\", '''say ''hi'''''] }]\n"
  match parseValidationMatrixText inlineMatrix >>= validateMatrixJson with
  | .error e => throw <| IO.userError s!"parseValidationMatrixText inline gates failed: {e}"
  | .ok mat2 =>
    let gs2 := (mat2.fieldArr? "gates").getD #[]
    assertEq "TOML inline gates count" gs2.size 1
    let cmdArr2 := ((gs2[0]!.fieldArr? "command").getD #[]).filterMap JVal.asStr?
    assertEq "TOML multiline 4/5-quote endings" cmdArr2 #["sh", "-c", "echo \"hello\"", "say ''hi''"]
  assertTrue "validateMatrixJson rejects invalid mode enum"
    (isErr (parseValidationMatrixText "project = \"orb\"\ngates = [{ id = \"g\", command = [\"true\"], mode = \"cleen\" }]\n" >>= validateMatrixJson))
  assertTrue "validateMatrixJson rejects negative timeout_secs"
    (isErr (parseValidationMatrixText "project = \"orb\"\ngates = [{ id = \"g\", command = [\"true\"], timeout_secs = -1 }]\n" >>= validateMatrixJson))
  assertTrue "validateMatrixJson rejects non-string dependencies"
    (isErr (parseValidationMatrixText "project = \"orb\"\ngates = [{ id = \"g\", command = [\"true\"], dependencies = [123] }]\n" >>= validateMatrixJson))
  assertTrue "validateMatrixJson rejects timeout_secs > u64::MAX"
    (isErr (parseValidationMatrixText "project = \"orb\"\ngates = [{ id = \"g\", command = [\"true\"], timeout_secs = 18446744073709551616 }]\n" >>= validateMatrixJson))
  assertTrue "validateMatrixJson detects cycle through JSON depends_on alias"
    (isErr (parseValidationMatrixText "{\"project\":\"orb\",\"gates\":[{\"id\":\"a\",\"command\":[\"true\"],\"depends_on\":[\"b\"]},{\"id\":\"b\",\"command\":[\"true\"],\"depends_on\":[\"a\"]}]}" >>= validateMatrixJson))
  assertTrue "validateMatrixJson rejects duplicate dependencies + depends_on"
    (isErr (parseValidationMatrixText "{\"project\":\"orb\",\"gates\":[{\"id\":\"a\",\"command\":[\"true\"],\"dependencies\":[],\"depends_on\":[]}]}" >>= validateMatrixJson))
  assertTrue "parseValidationMatrixText rejects duplicate TOML inline table dependencies"
    (isErr (parseValidationMatrixText "project = \"orb\"\ngates = [{ id = \"a\", command = [\"true\"], dependencies = [\"a\"], dependencies = [] }]\n" >>= validateMatrixJson))
  assertTrue "parseValidationMatrixText rejects duplicate TOML inline table depends_on"
    (isErr (parseValidationMatrixText "project = \"orb\"\ngates = [{ id = \"a\", command = [\"true\"], depends_on = [\"a\"], depends_on = [] }]\n" >>= validateMatrixJson))
  assertEq "parseRfc3339Epoch? accepts pre-1970 timestamp"
    (parseRfc3339Epoch? "1969-12-31T23:59:59Z") (some (-1))
  assertTrue "parseRfc3339Epoch? rejects padded whitespace"
    (parseRfc3339Epoch? " 2026-01-01T00:00:00Z ").isNone
  let badModelSnap :=
    "{\"schema_version\":1,\"provider_id\":\"openai\",\"access_profile\":\"api\",\"source\":\"curated\",\"observed_at\":null,\"completeness\":\"complete\",\"models\":[{\"id\":\"gpt-5\"}]}"
  let parsedBadModel ← match Json.parse badModelSnap with
    | .ok j => pure j
    | .error e => throw <| IO.userError e
  assertTrue "mergeSnapshotJson rejects snapshot model missing name"
    (isErr (mergeSnapshotJson parsedBadModel parsedBadModel))
  let win1252Bytes := ByteArray.mk #[0x43, 0x61, 0x66, 0xE9, 0x20, 0x80]
  assertEq "decodeHttpBodyText decodes windows-1252 / iso-8859-1"
    (decodeHttpBodyText "text/html; charset=ISO-8859-1" win1252Bytes) "Café €"
  let brokenUtf8 := ByteArray.mk #[0x68, 0x69, 0xFF, 0x21]
  assertEq "decodeHttpBodyText replaces malformed UTF-8 byte with U+FFFD"
    (decodeHttpBodyText "text/plain; charset=utf-8" brokenUtf8) "hi\uFFFD!"

  -- HTTP redirect URL resolution (RFC 3986 relative, query-only, dot segments, fragment stripping)
  assertEq "resolveRedirectUrl relative root path"
    (resolveRedirectUrl "http://example.com:8080/docs/old" "/docs/new").toOption
    (some "http://example.com:8080/docs/new")
  assertEq "resolveRedirectUrl scheme-relative URL"
    (resolveRedirectUrl "https://example.com/a" "//cdn.example.com/b").toOption
    (some "https://cdn.example.com/b")
  assertEq "resolveRedirectUrl query-only preserves base path"
    (resolveRedirectUrl "https://example.com/docs/page?old=1" "?v=2#frag").toOption
    (some "https://example.com/docs/page?v=2")
  assertEq "resolveRedirectUrl dot-segment normalization"
    (resolveRedirectUrl "https://example.com/a/b/c" "../d/./e#sec").toOption
    (some "https://example.com/a/d/e")
  assertEq "resolveRedirectUrl preserves slash-containing query with empty path"
    (resolveRedirectUrl "https://example.com/start" "http://example.com?next=/a/b#frag").toOption
    (some "http://example.com/?next=/a/b")
  assertEq "resolveRedirectUrl scheme-relative preserves slash-containing query with empty path"
    (resolveRedirectUrl "https://example.com/start" "//cdn.example.com?next=/a/b").toOption
    (some "https://cdn.example.com/?next=/a/b")

  -- `workspace-mcp` directory symlink root traversal
  let realSubDir := tmpDir / "ws-real-dir"
  let linkSubDir := tmpDir / "ws-link-dir"
  IO.FS.createDirAll realSubDir
  IO.FS.writeFile (realSubDir / "hello.txt") "hi\n"
  let lnOut ← IO.Process.output { cmd := "ln", args := #["-sfn", realSubDir.toString, linkSubDir.toString] }
  assertEq "ln -sfn ws-link-dir exitCode" lnOut.exitCode 0
  let listSymRes ← execListDirectory (.obj #[("path", .str "ws-link-dir")]) tmpDir
  assertEq "execListDirectory follows explicitly requested directory symlink"
    listSymRes.toOption (some "hello.txt")

  -- 10. `StdioMcpServer` cancel + reused ID ownership & 8-slot `inFlight` retention
  let inPath := tmpDir / "rpc-in.jsonl"
  let outPath := tmpDir / "rpc-out.jsonl"
  let rpcFrames :=
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"slow\"}\n" ++
    "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}\n" ++
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"fast\"}\n"
  IO.FS.writeFile inPath rpcFrames
  IO.FS.writeFile outPath ""
  let inFd ← match (← LeanSys.Posix.openFd inPath.toString 0 0 0) with
    | .ok fd => pure (Int32.ofBitVec (BitVec.ofNat 32 fd.raw.toNat))
    | .error e => throw <| IO.userError s!"open inPath: {e}"
  let outFd ← match (← LeanSys.Posix.openFd outPath.toString 4 0 0) with
    | .ok fd => pure (Int32.ofBitVec (BitVec.ofNat 32 fd.raw.toNat))
    | .error e => throw <| IO.userError s!"open outPath: {e}"
  serveFd inFd outFd (fun req cancelRef => do
    let m := (req.fieldStr? "method").getD ""
    let idv := req.fieldOrNull "id"
    if m == "slow" then
      IO.sleep 60
      let _ ← cancelRef.get
      return jsonRpcSuccess idv (.str "stale-slow")
    else
      IO.sleep 15
      return jsonRpcSuccess idv (.str "fresh-fast"))
  closeFdRaw inFd
  closeFdRaw outFd
  let outLines := ((← IO.FS.readFile outPath).splitOn "\n").filter (!·.trimAscii.toString.isEmpty)
  assertEq "cancel + reused ID emits exactly 2 responses (-32800 + fresh-fast)" outLines.length 2
  assertTrue "reused ID never emits stale-slow response" (!outLines.any (fun l => (l.splitOn "stale-slow").length > 1))
  assertTrue "reused ID emits fresh-fast response" (outLines.any (fun l => (l.splitOn "fresh-fast").length > 1))

  -- 11. R7-B / R7-C SM-22 + G-ORB-7 MCP & orb-privd lifecycle / TOCTOU tests
  runR7bMcpAndPrivdTests tmpDir
  runMultiUserPrivdBrokerTests tmpDir

  -- 12. Warm Claude bidirectional stdio control protocol, hidden git checkpoints & sibling worktrees
  IO.println "--- Warm Claude Control Protocol, Hidden Git Checkpoints & Worktree Isolation ---"
  assertEq "parsePermissionMode supervised -> default CLI wire"
    (parsePermissionMode "supervised").toCliWire "default"
  assertEq "parsePermissionMode acceptEdits -> acceptEdits CLI wire"
    (parsePermissionMode "auto-edit").toCliWire "acceptEdits"
  assertEq "parsePermissionMode auto -> auto CLI wire"
    (parsePermissionMode "auto").toCliWire "auto"
  assertEq "parsePermissionMode full-access -> bypassPermissions CLI wire"
    (parsePermissionMode "full-access").toCliWire "bypassPermissions"

  let sampleCtrlEv := JVal.obj #[
    ("type", .str "control_request"),
    ("request_id", .str "req-perm-1"),
    ("request", .obj #[
      ("subtype", .str "can_use_tool"),
      ("tool_name", .str "Bash"),
      ("input", .obj #[("command", .str "cargo test")]),
      ("permission_suggestions", .arr #[.obj #[("type", .str "addRules"), ("destination", .str "session")]])
    ])
  ]
  let parsedPerm? := parseClaudeControlRequest? sampleCtrlEv
  assertTrue "parseClaudeControlRequest? recognizes Bash can_use_tool" parsedPerm?.isSome
  let parsedPerm := parsedPerm?.get!
  assertEq "parsedPerm.method == permission" parsedPerm.method "permission"
  let (allowSessJson, _) := buildClaudeControlResponse parsedPerm (.obj #[("action", .str "accept_session")])
  assertTrue "accept_session includes updatedPermissions"
    ((allowSessJson.splitOn "updatedPermissions").length > 1)
  let (denyJson, _) := buildClaudeControlResponse parsedPerm (.obj #[("action", .str "revise"), ("feedback", .str "Use pnpm test instead")])
  assertTrue "revise sends behavior:deny with inline feedback"
    ((denyJson.splitOn "\"behavior\":\"deny\"").length > 1 && (denyJson.splitOn "Use pnpm test instead").length > 1)

  let initRespRaw := "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"orb-model-discovery\",\"response\":{\"models\":[{\"value\":\"default\",\"resolvedModel\":\"claude-sonnet-5-5\"},{\"value\":\"opus\",\"resolvedModel\":\"claude-opus-5-5\"},{\"value\":\"sonnet\",\"resolvedModel\":\"claude-sonnet-5-5\"}]}}}"
  let initModels := (OrbBin.Json.parse initRespRaw).toOption.bind (parseClaudeInitializeModels? · "orb-model-discovery")
  assertEq "parseClaudeInitializeModels? extracts class releases"
    initModels (some #[("claude-opus-5-5", "Claude Opus 5.5"), ("claude-sonnet-5-5", "Claude Sonnet 5.5")])

  let initFableMythosRaw := "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"orb-model-discovery\",\"response\":{\"models\":[{\"value\":\"default\",\"resolvedModel\":\"claude-fable-5-1\"},{\"value\":\"fable\",\"resolvedModel\":\"claude-fable-5-2\"},{\"value\":\"claude-fable-5-1\"},{\"value\":\"claude-mythos-5-1\"},{\"value\":\"claude-mythos-5-2\"},{\"value\":\"claude-mythos-5-2[1m]\"},{\"value\":\"sonnet\",\"resolvedModel\":\"claude-sonnet-5-5\"},{\"value\":\"opus\",\"resolvedModel\":\"claude-opus-5-5\"}]}}}"
  let initFableMythos := (OrbBin.Json.parse initFableMythosRaw).toOption.bind (parseClaudeInitializeModels? · "orb-model-discovery")
  assertEq "parseClaudeInitializeModels? keeps Opus first and picks Fable 5.2 + Mythos 5.2"
    initFableMythos (some #[
      ("claude-opus-5-5", "Claude Opus 5.5"),
      ("claude-fable-5-2", "Claude Fable 5.2"),
      ("claude-mythos-5-2", "Claude Mythos 5.2"),
      ("claude-sonnet-5-5", "Claude Sonnet 5.5")
    ])

  -- Live mock warm Claude process test (2 turns + interactive `can_use_tool` over open stdin/stdout pipes!)
  let mockClaudeScript := tmpDir / "mock-warm-claude.py"
  let pyCode :=
    "#!/usr/bin/env python3\n" ++
    "import sys, json\n" ++
    "turn = 0\n" ++
    "for raw in sys.stdin:\n" ++
    "    line = raw.strip()\n" ++
    "    if not line: continue\n" ++
    "    msg = json.loads(line)\n" ++
    "    if msg.get('type') == 'control_request' and msg.get('request', {}).get('subtype') == 'initialize':\n" ++
    "        print(json.dumps({'type':'system','subtype':'init','session_id':'warm-sid-42'}), flush=True)\n" ++
    "        continue\n" ++
    "    if msg.get('type') == 'user':\n" ++
    "        turn += 1\n" ++
    "        if turn == 1:\n" ++
    "            print(json.dumps({'type':'control_request','request_id':'req-1','request':{'subtype':'can_use_tool','tool_name':'Bash','input':{'command':'ls'}}}), flush=True)\n" ++
    "        else:\n" ++
    "            print(json.dumps({'type':'stream_event','event':{'type':'content_block_delta','delta':{'type':'text_delta','text':'Warm turn 2!'}}}), flush=True)\n" ++
    "            print(json.dumps({'type':'result','num_turns':1,'is_error':False,'result':'Warm turn 2!','session_id':'warm-sid-42'}), flush=True)\n" ++
    "    elif msg.get('type') == 'control_response':\n" ++
    "        beh = msg.get('response', {}).get('response', {}).get('behavior', '')\n" ++
    "        txt = f'Turn 1 ({beh})'\n" ++
    "        print(json.dumps({'type':'stream_event','event':{'type':'content_block_delta','delta':{'type':'text_delta','text':txt}}}), flush=True)\n" ++
    "        print(json.dumps({'type':'result','num_turns':1,'is_error':False,'result':txt,'session_id':'warm-sid-42'}), flush=True)\n"
  IO.FS.writeFile mockClaudeScript pyCode
  let _ ← chmod mockClaudeScript.toString 0o755

  -- Set up a temporary git repository to test hidden checkpoints, diffing, restore & worktree isolation simultaneously
  let repoDir := tmpDir / "git-checkpoint-repo"
  IO.FS.createDirAll repoDir
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoDir.toString, "init", "-b", "main"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoDir.toString, "config", "user.email", "test@orb.local"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoDir.toString, "config", "user.name", "Orb Test"] }
  IO.FS.writeFile (repoDir / "app.txt") "v1\n"
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoDir.toString, "add", "app.txt"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", repoDir.toString, "commit", "-m", "initial"] }

  let warmMgr ← newWarmHarnessManager
  let warmMissionId := s!"m-warm-{← IO.monoNanosNow}"
  let seenCtrlRef ← IO.mkRef (none : Option PendingControlRequest)
  let cbs : HarnessCallbacks := {
    onControlRequest := fun req => seenCtrlRef.set (some req)
  }
  let launch1 ← startHarnessTurn warmMgr warmMissionId "claudecode" mockClaudeScript.toString repoDir.toString "Run ls"
    1 none none none .supervised "local" #[] cbs
  assertTrue "Warm Claude turn 1 launches cleanly" launch1.toOption.isSome

  let mut waitedCtrl := 0
  while waitedCtrl < 3000 && (← seenCtrlRef.get).isNone do
    IO.sleep 25
    waitedCtrl := waitedCtrl + 25
  let some pendingCtrl ← seenCtrlRef.get
    | throw <| IO.userError "Expected warm Claude control_request on turn 1"
  assertEq "Warm Claude emits Bash permission request" pendingCtrl.toolName "Bash"
  let answered ← respondToControlRequest warmMgr warmMissionId pendingCtrl.requestId (.obj #[("action", .str "accept_session")])
  assertEq "respondToControlRequest succeeds over open stdin" answered true

  let mut waitedTurn1 := 0
  while waitedTurn1 < 3000 do
    if let some st ← getRunState? warmMgr warmMissionId then
      if st.done then break
    IO.sleep 25
    waitedTurn1 := waitedTurn1 + 25
  let st1 := (← getRunState? warmMgr warmMissionId).get!
  assertEq "Warm Claude turn 1 completes with allow response" st1.text "Turn 1 (allow)"
  assertEq "Warm Claude turn 1 binds session_id" st1.sessionId? (some "warm-sid-42")

  -- Mutate working tree between turns, then run Turn 2 on the SAME warm process (zero respawn!)
  IO.FS.writeFile (repoDir / "app.txt") "v2-modified\n"
  IO.FS.writeFile (repoDir / "extra.txt") "untracked-file\n"
  let launch2 ← startHarnessTurn warmMgr warmMissionId "claudecode" mockClaudeScript.toString repoDir.toString "Second prompt"
    2 none none st1.sessionId? .acceptEdits "local" #[] cbs
  assertTrue "Warm Claude turn 2 reuses open process" launch2.toOption.isSome
  let mut waitedTurn2 := 0
  while waitedTurn2 < 3000 do
    if let some st ← getRunState? warmMgr warmMissionId then
      if st.done then break
    IO.sleep 25
    waitedTurn2 := waitedTurn2 + 25
  let st2 := (← getRunState? warmMgr warmMissionId).get!
  assertEq "Warm Claude turn 2 output" st2.text "Warm turn 2!"
  stopHarnessRun warmMgr warmMissionId

  -- Verify hidden git checkpoints (`refs/orb/checkpoints/...`), diffing, and atomic rollback!
  let cpsRes ← listCheckpoints repoDir.toString warmMissionId
  let cps := cpsRes.toOption.getD #[]
  assertTrue "Hidden git checkpoints captured automatically across turns (Turn 0, 1, 2)" (cps.size == 3)
  assertEq "Checkpoint 0 turn_index == 0" cps[0]!.turnIndex 0
  assertEq "Checkpoint 1 turn_index == 1" cps[1]!.turnIndex 1
  assertEq "Checkpoint 2 turn_index == 2" cps[2]!.turnIndex 2
  let crossRefRej ← restoreCheckpoint repoDir.toString "other-mission" cps[0]!.ref
  assertTrue "restoreCheckpoint rejects cross-mission checkpoint ref" crossRefRej.isOk.not
  let badBranchRej ← createMissionWorktree repoDir.toString "m-wt-bad" (some "--upload-pack=evil")
  assertTrue "createMissionWorktree rejects leading-dash baseBranch" badBranchRej.isOk.not
  let diffRes ← diffCheckpoints repoDir.toString "HEAD" "WORKTREE"
  let diffRep := diffRes.toOption.get!
  assertTrue "diffCheckpoints detects modified + untracked files" (diffRep.files.size == 2)
  assertTrue "diffCheckpoints includes unified patch hunks" (diffRep.files.any (fun f => !f.patch.isEmpty))

  -- Restore to turn 1 pre-checkpoint (`app.txt == "v1\n"` and `extra.txt` removed!)
  let firstCp := cps[0]!
  let restoreRes ← restoreCheckpoint repoDir.toString warmMissionId firstCp.ref
  assertTrue "restoreCheckpoint succeeds" restoreRes.toOption.isSome
  let restoredContent ← IO.FS.readFile (repoDir / "app.txt")
  assertEq "restoreCheckpoint reverts tracked file to v1" restoredContent "v1\n"
  let extraStillExists ← System.FilePath.pathExists (repoDir / "extra.txt")
  assertEq "restoreCheckpoint cleans untracked file added after checkpoint" extraStillExists false

  -- Verify `inspectWorktreeStatus` (`Orb.Kernel.worktreeDecisionStep`) + `createMissionWorktree` + `removeMissionWorktree`
  let wtBusy ← inspectWorktreeStatus repoDir.toString "m-wt-2" #[repoDir.toString] false
  assertEq "Occupied repo triggers worktreeDecisionStep == 513" wtBusy.decisionWord 513
  assertEq "Occupied repo recommends isolated worktree" wtBusy.createWorktree true
  let wtCreatedRes ← createMissionWorktree repoDir.toString "m-wt-2" none
  assertTrue "createMissionWorktree succeeds" wtCreatedRes.toOption.isSome
  let wtCreated := wtCreatedRes.toOption.get!
  assertTrue "Sibling worktree path exists on disk" (← System.FilePath.pathExists wtCreated.worktreePath)
  let wtRemovedRes ← removeMissionWorktree wtCreated.worktreePath true
  assertTrue "removeMissionWorktree cleans up sibling worktree" wtRemovedRes.toOption.isSome

  let coordSeed ← OrbBin.MeshCli.generateCsprngSeed32
  let initFleetRes ← OrbBin.MeshCli.initPalomaFleet 1700000000 coordSeed
  assertTrue "initPalomaFleet signs and verifies Ed25519 manifest" initFleetRes.toOption.isSome

  -- 10. MacBook tether helpers: loopback UDP, WireGuard mac1, X25519/ChaCha20-Poly1305 PSK seal, OpenSSH Ed25519 keygen
  let (.ok (ufdA, uportA)) ← udpBind "127.0.0.1" 0 | throw <| IO.userError "udpBind A failed"
  let (.ok (ufdB, uportB)) ← udpBind "127.0.0.1" 0 | throw <| IO.userError "udpBind B failed"
  let loIp := (parseIpv4U32? "127.0.0.1").get!
  let sendRc ← udpSendTo ufdA loIp uportB "ping-lean-udp".toUTF8
  assertEq "udpSendTo loopback succeeds" sendRc 0
  let rxOpt ← udpRecvFromPoll ufdB 500 256
  closeFdRaw ufdA
  closeFdRaw ufdB
  let (some rxPkt) := rxOpt | throw <| IO.userError "udpRecvFromPoll timed out"
  assertEq "udpRecvFromPoll payload matches" (String.fromUTF8! rxPkt.payload) "ping-lean-udp"
  assertEq "udpRecvFromPoll srcPort matches" rxPkt.srcPort uportA

  let (.ok (kemPrivA, kemPubA, _)) ← generateWireguardKeypair | throw <| IO.userError "WG keygen A failed"
  let (.ok (kemPrivB, kemPubB, _)) ← generateWireguardKeypair | throw <| IO.userError "WG keygen B failed"
  let (.ok (_, pskSampleB64, _)) ← generateWireguardKeypair | throw <| IO.userError "PSK sample gen failed"
  let mac1Val ← wgMac1 (ByteArray.mk ((Array.range 32).map (·.toUInt8))) (ByteArray.mk (Array.replicate 116 0x42))
  assertEq "wgMac1 matches the BLAKE2s reference" (LeanSys.Auth.bytesToHexLower mac1Val) "fe7603c3fa9d38645bc6b67fd06b6f78"
  let (.ok sealedPsk) ← sealTetherPsk kemPrivA kemPubB "req-uuid-1" pskSampleB64 | throw <| IO.userError "sealTetherPsk failed"
  let (.ok openedPsk) ← openTetherPsk kemPrivB kemPubA "req-uuid-1" sealedPsk | throw <| IO.userError "openTetherPsk failed"
  assertEq "E2EE X25519+ChaCha20-Poly1305 PSK round-trip matches" openedPsk pskSampleB64
  let wrongReqOpen ← openTetherPsk kemPrivB kemPubA "req-uuid-2" sealedPsk
  assertTrue "openTetherPsk rejects mismatched requestId AAD" wrongReqOpen.isOk.not
  let (.ok (sshPem, sshPub)) ← generateOpenSshEd25519Keypair "orb-tether-test" | throw <| IO.userError "SSH keygen failed"
  assertTrue "OpenSSH PEM header present" (sshPem.startsWith "-----BEGIN OPENSSH PRIVATE KEY-----")
  assertTrue "OpenSSH authorized_keys line valid" (sshPub.startsWith "ssh-ed25519 ")

  -- 11. File-backed one-shot spool + restart reattach + completed-while-down + reattached Stop
  assertEq "parseLinuxProcStat? handles parens/spaces in comm"
    (parseLinuxProcStat? "12345 (my (proc) name) S 1 12345 12345 0 -1 4194304 10 0 0 0 1 2 0 0 20 0 1 0 98765432 0 0")
    (some ('S', 98765432))
  assertEq "sanitizeSpoolId? accepts UUIDs" (sanitizeSpoolId? "5a49ed7a-14cf-426c-a9e6-2e1cf346d7b7") (some "5a49ed7a-14cf-426c-a9e6-2e1cf346d7b7")
  assertEq "sanitizeSpoolId? rejects path traversal" (sanitizeSpoolId? "../escape") none
  assertEq "sanitizeSpoolId? rejects slashes" (sanitizeSpoolId? "a/b") none

  -- A >256 KiB prompt reaches a locally launched harness on stdin, through both launch paths
  -- (file-spooled and direct). Before the fix `exec` refused it with E2BIG.
  for (label, spool?) in #[("spooled", some (tmpDir / "stdin-prompt-spool")), ("direct", none)] do
    let capture := tmpDir / s!"agy-stdin-{label}"
    let mock := tmpDir / s!"mock_agy_stdin_{label}.sh"
    IO.FS.writeFile mock (
      "#!/bin/sh\n" ++
      s!"printf '%s' \"$*\" | wc -c > '{capture}.argbytes'\n" ++
      s!"cat > '{capture}.tmp' && mv '{capture}.tmp' '{capture}'\n" ++
      "printf '{\"event\":\"result\",\"result\":{\"status\":\"SUCCESS\"}}\\n'\n")
    let _ ← IO.Process.output { cmd := "chmod", args := #["+x", mock.toString] }
    let stdinMgr ← newWarmHarnessManager spool?
    let spawned ← IO.mkRef false
    let launched ← startHarnessTurn stdinMgr s!"m-stdin-{label}" "antigravity" mock.toString repoDir.toString bigPrompt
      1 none none none .bypassPermissions "local" #[] { oneShotSpawned? := some spawned }
    assertTrue s!"{label}: spawn transfers one-shot ownership" (← spawned.get)
    assertTrue s!"{label}: >256 KiB Antigravity prompt launches" launched.toOption.isSome
    let mut waited := 0
    while waited < 10000 && !(← capture.pathExists) do
      IO.sleep 25
      waited := waited + 25
    let got ← IO.FS.readFile capture
    assertTrue s!"{label}: harness reads the exact >256 KiB prompt on stdin" (got == bigPrompt)
    let argBytes := (← IO.FS.readFile s!"{capture}.argbytes").trimAscii.toString.toNat?
    assertTrue s!"{label}: the prompt is not an argument ({argBytes})" (argBytes.any (· < 4096))

  let spoolDir := tmpDir / "local-runs-spool"
  let gateFile := tmpDir / "reattach_live_gate"
  let testConvId := "7f215fc9-db49-4e98-ba81-b0ef9b5f3f11"
  let mockAgyLive := tmpDir / "mock_agy_live.sh"
  IO.FS.writeFile mockAgyLive (
    "#!/bin/sh\n" ++
    s!"printf '\{\"event\":\"init\",\"conversation_id\":\"{testConvId}\"}\\n'\n" ++
    "printf '{\"event\":\"step_update\",\"step_update\":{\"step_type\":\"agent_response\",\"step_index\":1,\"text_delta\":\"part1 \"}}\\n'\n" ++
    "i=0\n" ++
    s!"while [ ! -f \"{gateFile.toString}\" ] && [ \"$i\" -lt 300 ]; do sleep 0.05; i=$((i+1)); done\n" ++
    "printf '{\"event\":\"step_update\",\"step_update\":{\"step_type\":\"agent_response\",\"step_index\":1,\"text_delta\":\"part2\"}}\\n'\n" ++
    s!"printf '\{\"event\":\"result\",\"result\":\{\"status\":\"SUCCESS\",\"conversation_id\":\"{testConvId}\"}}\\n'\n"
  )
  let _ ← IO.Process.output { cmd := "chmod", args := #["+x", mockAgyLive.toString] }

  let mgr1 ← newWarmHarnessManager (some spoolDir)
  let liveLaunch ← startHarnessTurn mgr1 "m-reattach-live" "antigravity" mockAgyLive.toString repoDir.toString "Go"
    1 none none none .bypassPermissions "local" #[] {}
  assertTrue "Spooled one-shot turn launches cleanly" liveLaunch.toOption.isSome

  -- Wait until part1 is flushed to the spool and manifest is written.
  let mut waitedLive := 0
  while waitedLive < 5000 do
    let manifestExists ← (spoolDir / "m-reattach-live.json").pathExists
    if manifestExists then
      if let some st ← getRunState? mgr1 "m-reattach-live" then
        if !st.text.isEmpty then break
    IO.sleep 25
    waitedLive := waitedLive + 25

  -- Simulate orb-locald restart while child is still alive (blocked on gateFile).
  let mgr2 ← newWarmHarnessManager (some spoolDir)
  let finishedRef ← IO.mkRef false
  ensurePersistedRunsReattached mgr2 (fun _ => { onTurnFinished := fun _ => finishedRef.set true })
  let st2Init := (← getRunState? mgr2 "m-reattach-live").get!
  assertEq s!"Reattached manager sees live run as not done (exit={repr st2Init.exitCode?} err={repr st2Init.error?})" st2Init.done false
  assertEq "Reattached manager restores session_id from spool" st2Init.sessionId? (some testConvId)
  assertEq "Reattached manager replays initial text from spool" st2Init.text "part1 "

  -- Release the child so it emits part2 and exits 0.
  IO.FS.writeFile gateFile "go\n"

  -- Wait for reattached tailer to observe completion and part2.
  let mut waitedDone := 0
  while waitedDone < 5000 do
    if let some st ← getRunState? mgr2 "m-reattach-live" then
      if st.done then break
    IO.sleep 25
    waitedDone := waitedDone + 25
  let st2Final := (← getRunState? mgr2 "m-reattach-live").get!
  assertEq "Reattached run completes cleanly" st2Final.done true
  assertEq "Reattached run captures exit code 0" st2Final.exitCode? (some 0)
  assertEq "Reattached run captures full streamed text" st2Final.text "part1 part2"
  assertEq "Reattached run fires onTurnFinished callback" (← finishedRef.get) true

  -- Simulate orb-locald restart AFTER the run already finished while down.
  let mgr3 ← newWarmHarnessManager (some spoolDir)
  ensurePersistedRunsReattached mgr3 (fun _ => {})
  let st3 := (← getRunState? mgr3 "m-reattach-live").get!
  assertEq "Completed-while-down manager recovers done=true" st3.done true
  assertEq "Completed-while-down manager recovers exit_code=0" st3.exitCode? (some 0)
  assertEq "Completed-while-down manager recovers full text" st3.text "part1 part2"
  assertEq "Completed-while-down manager recovers session_id" st3.sessionId? (some testConvId)

  -- Verify Stop works on a reattached live process and removes its manifest.
  let mockAgySleep := tmpDir / "mock_agy_sleep.sh"
  IO.FS.writeFile mockAgySleep (
    "#!/bin/sh\n" ++
    s!"printf '\{\"event\":\"init\",\"conversation_id\":\"{testConvId}\"}\\n'\n" ++
    "sleep 30\n"
  )
  let _ ← IO.Process.output { cmd := "chmod", args := #["+x", mockAgySleep.toString] }
  let stopLaunch ← startHarnessTurn mgr1 "m-reattach-stop" "antigravity" mockAgySleep.toString repoDir.toString "Sleep"
    1 none none none .bypassPermissions "local" #[] {}
  assertTrue "Long-running spooled turn launches cleanly" stopLaunch.toOption.isSome
  let mut waitedStopManifest := 0
  while waitedStopManifest < 3000 do
    if ← (spoolDir / "m-reattach-stop.json").pathExists then break
    IO.sleep 25
    waitedStopManifest := waitedStopManifest + 25
  let mgr4 ← newWarmHarnessManager (some spoolDir)
  ensurePersistedRunsReattached mgr4 (fun _ => {})
  let st4Before := (← getRunState? mgr4 "m-reattach-stop").get!
  assertEq "Reattached sleeping run is alive before Stop" st4Before.done false
  stopHarnessRun mgr4 "m-reattach-stop"
  let st4After := (← getRunState? mgr4 "m-reattach-stop").get!
  assertEq "Stop marks reattached run done" st4After.done true
  assertEq "Stop marks reattached run stopping" st4After.stopping true
  assertEq "Stop deletes persisted manifest" (← (spoolDir / "m-reattach-stop.json").pathExists) false

  try IO.FS.removeDirAll tmpDir catch _ => pure ()
  IO.println "=== ALL ORB-BIN WAVE 1 SELF-TESTS PASSED ==="
  return 0


end OrbBin.SelfTest
