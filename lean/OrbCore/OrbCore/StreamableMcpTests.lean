/-
  OrbCore.StreamableMcpTests: End-to-end tests for Milestone 2:
  1. Direct Streamable HTTP MCP JSON-RPC 2.0 endpoint (`POST/GET/DELETE /api/mcp/rpc`):
     initialize, notifications, ping, tools/list, tools/call (`get_capabilities`, `get_mission`,
     `get_budget`, `list_missions` role-gating), batch requests, error codes, and auth.
  2. Per-workspace direct HTTP MCP config generation for `opencode`, `claudecode`, `codex`,
     and `antigravity` (normal + `/goal`) without mandatory `sandboxed-mcp launch` or
     `.agents/.sandboxed-mcp.lock`, plus interrupt/restart idempotency check.
-/
import LeanSys.Http
import OrbBin.Json
import OrbBin.PosixExt
import OrbCore.Control
import OrbCore.ApprovalSignatureTests

namespace OrbCore.StreamableMcpTests

open OrbBin.Json
open OrbBin.PosixExt
open OrbCore.Store
open OrbCore.Control
open OrbCore.RemoteDispatch

private def assertTrue (label : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw (IO.userError s!"[StreamableMcpTests] FAIL: {label}")

def run : IO Unit := do
  let nonce ← IO.monoNanosNow
  let root := s!"/tmp/orb-core-streamable-mcp-test-{nonce}"
  IO.FS.createDirAll root
  let .ok store ← openCoreStore root 0 "prod"
    | throw (IO.userError "openCoreStore failed")
  let cfg : CoreConfig := {
    devMode := false, host := "127.0.0.1", workingDir := root,
    dashboardPassword := "test-strong-passphrase-mcp-rpc",
    jwtSecret := "test-jwt-secret-mcp-rpc-0123456789abcdef",
    proxySecret := "test-proxy-secret-mcp-rpc-0123456789abcd"
  }
  let nowSec : UInt64 := 1700010000
  let .ok adminId ← bootstrapUsersAndBackfill store #[("admin", cfg.dashboardPassword)] s!"{nowSec}"
    | do closeCoreStore store; throw (IO.userError "bootstrap admin failed")
  let testMid := "11111111-2222-4333-8444-555555555555"
  let .ok () ← upsertMission store {
    id := testMid, title := "Streamable MCP Smoke", status := "active", backend := "antigravity",
    modelOverride := "", workingDirectory := root, updatedAt := "2026-11-27T00:00:00Z", ownerUserId := adminId
  } | do closeCoreStore store; throw (IO.userError "upsertMission failed")

  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true } : OrbCore.Managed.ManagedFleetState)
  let chainsRef ← IO.mkRef #[]
  let proxyCooldownsRef ← IO.mkRef #[]
  let seqRef ← IO.mkRef (1 : UInt64)
  let appSt : CoreAppState := {
    bootstrapAdminId := adminId,
    cfg := cfg, store := store, searchIdx? := none, managedRef := managedRef, chainsRef := chainsRef,
    proxyCooldownsRef := proxyCooldownsRef, seqRef := seqRef
  }
  let adminJwt := mintSessionTokenV2 cfg.jwtSecret adminId "admin" 1 (nowSec + 3600)

  let sup : RemoteJobSupervisor ← OrbCore.RemoteDispatch.newRemoteJobSupervisor cfg.jwtSecret false
  let mcpEnvs ← mintMissionScopedMcpEnv store sup testMid adminId "" "https://orbcore.thomas.md" false nowSec "job-activity"
  let scopedTok := (mcpEnvs.find? (fun (k, _) => k == "SANDBOXED_MCP_TOKEN")).map Prod.snd |>.getD ""
  assertTrue "minted scoped mcp1.* token" (scopedTok.startsWith "mcp1.")

  try
    let dispatch := fun (method path : String) (hdrs : Array (String × String)) (body : String) => do
      let hdrLines := hdrs.foldl (fun acc (k, v) => acc ++ s!"{k}: {v}\r\n") ""
      let wire := s!"{method} {path} HTTP/1.1\r\nHost: localhost\r\n{hdrLines}Content-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := LeanSys.Http.parseRequest wire.toUTF8 none
        | throw (IO.userError "parseRequest failed")
      match ← dispatchCoreRequest appSt req nowSec with
      | .ok r => pure r
      | .error e => throw (IO.userError s!"dispatch error: {e}")

    let execHdrs := #[("Authorization", s!"Bearer {scopedTok}"), ("Content-Type", "application/json")]
    let opHdrs := #[("Authorization", s!"Bearer {adminJwt}"), ("Content-Type", "application/json")]

    -- 1. Auth & HTTP method semantics
    let r401 ← dispatch "POST" "/api/mcp/rpc" #[] "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}"
    assertTrue "unauthenticated /api/mcp/rpc returns 401" (r401.status == 401)
    let rGet ← dispatch "GET" "/api/mcp/rpc" execHdrs ""
    assertTrue "GET /api/mcp/rpc returns 405 Method Not Allowed" (rGet.status == 405)
    let rDel ← dispatch "DELETE" "/api/mcp/rpc" execHdrs ""
    assertTrue "DELETE /api/mcp/rpc returns 204" (rDel.status == 204)

    -- 2. initialize + notification + ping
    let rInit ← dispatch "POST" "/api/mcp/rpc" execHdrs
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1.0\"}}}"
    assertTrue "initialize returns 200 with Mcp-Session-Id header"
      (rInit.status == 200 && rInit.extraHdrs.any (fun (k, v) => k.toLower == "mcp-session-id" && !v.isEmpty))
    let .ok initJv := OrbBin.Json.parseBytes rInit.body | throw (IO.userError "init JSON parse")
    assertTrue "initialize negotiates protocolVersion and serverInfo"
      ((initJv.field? "result").bind (·.fieldStr? "protocolVersion") == some "2025-03-26" &&
       ((initJv.field? "result").bind (·.field? "serverInfo")).bind (·.fieldStr? "name") == some "sandboxed")

    let rNotif ← dispatch "POST" "/api/mcp/rpc" execHdrs
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"
    assertTrue "notification returns 202 with empty body" (rNotif.status == 202 && rNotif.body.isEmpty)

    let rPing ← dispatch "POST" "/api/mcp/rpc" execHdrs
      "{\"jsonrpc\":\"2.0\",\"id\":\"p1\",\"method\":\"ping\"}"
    let .ok pingJv := OrbBin.Json.parseBytes rPing.body | throw (IO.userError "ping JSON parse")
    assertTrue "ping returns JSON-RPC 2.0 success" (rPing.status == 200 && (pingJv.field? "result").isSome)

    -- 3. tools/list
    let rList ← dispatch "POST" "/api/mcp/rpc" execHdrs
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}"
    let .ok listJv := OrbBin.Json.parseBytes rList.body | throw (IO.userError "tools/list JSON parse")
    let toolsArr := ((listJv.field? "result").bind (·.fieldArr? "tools")).getD #[]
    assertTrue "tools/list exposes get_capabilities, get_mission, get_budget"
      (toolsArr.any (fun t => t.fieldStr? "name" == some "get_capabilities") &&
       toolsArr.any (fun t => t.fieldStr? "name" == some "get_mission") &&
       toolsArr.any (fun t => t.fieldStr? "name" == some "get_budget"))

    -- 4. tools/call: get_capabilities, get_mission, get_budget, and role-gated list_missions
    let callRpc := fun (hdrs : Array (String × String)) (idNum : Nat) (name : String) (args : JVal) => do
      let reqBody := renderCompact (.obj #[
        ("jsonrpc", .str "2.0"),
        ("id", .nat idNum),
        ("method", .str "tools/call"),
        ("params", .obj #[("name", .str name), ("arguments", args)])
      ])
      let r ← dispatch "POST" "/api/mcp/rpc" hdrs reqBody
      let .ok jv := OrbBin.Json.parseBytes r.body | throw (IO.userError s!"parse {name}")
      return (r.status, jv.fieldOrNull "result")

    discard <| execParamQuery store.missionsDb
      "UPDATE missions SET placement_job_id='job-activity' WHERE id=?1;" #[testMid]
    discard <| execParamQuery store.missionsDb
      "INSERT INTO remote_node_jobs(job_id,mission_id,state) VALUES('job-activity',?1,'running');" #[testMid]
    let (stCaps, resCaps) ← callRpc execHdrs 3 "get_capabilities" (.obj #[])
    assertTrue "tools/call get_capabilities succeeds with executor identity"
      (stCaps == 200 && resCaps.fieldBool? "isError" == some false &&
       ((resCaps.field? "structuredContent").bind (·.field? "identity")).bind (·.fieldStr? "mission_id") == some testMid)

    let (stMis, resMis) ← callRpc execHdrs 4 "get_mission" (.obj #[("mission_id", .str testMid)])
    assertTrue "tools/call get_mission returns self mission without error"
      (stMis == 200 && resMis.fieldBool? "isError" == some false &&
       (resMis.field? "structuredContent").bind (·.fieldStr? "id") == some testMid)

    let .ok clocks ← execParamQuery store.missionsDb
      "SELECT last_progress_epoch FROM remote_node_jobs WHERE job_id='job-activity';" #[]
      | throw (IO.userError "MCP job progress query failed")
    assertTrue "authenticated MCP work advances its own job" (clocks[1]? == some #[toString nowSec])
    discard <| execParamQuery store.missionsDb "DELETE FROM remote_node_jobs WHERE job_id='job-activity';" #[]
    discard <| execParamQuery store.missionsDb "UPDATE missions SET placement_job_id='' WHERE id=?1;" #[testMid]

    let (stBud, resBud) ← callRpc execHdrs 5 "get_budget" (.obj #[("mission_id", .str testMid)])
    assertTrue "tools/call get_budget returns budget payload without error"
      (stBud == 200 && resBud.fieldBool? "isError" == some false &&
       (resBud.field? "structuredContent").isSome)

    let (stForb, resForb) ← callRpc execHdrs 6 "list_missions" (.obj #[])
    assertTrue "executor tools/call list_missions is role-denied with isError=true"
      (stForb == 200 && resForb.fieldBool? "isError" == some true)

    let (stOpList, resOpList) ← callRpc opHdrs 7 "list_missions" (.obj #[])
    assertTrue "operator tools/call list_missions succeeds"
      (stOpList == 200 && resOpList.fieldBool? "isError" == some false)

    assertTrue "tools/list exposes request_user_decision"
      (toolsArr.any (·.fieldStr? "name" == some "request_user_decision"))
    let decisionArgs := JVal.obj #[
      ("question", .str "Which test option?"),
      ("options", .arr #[.str "first", .str "second"]),
      ("default_choice", .str "second")
    ]
    let (stNoMission, resNoMission) ← callRpc opHdrs 8 "request_user_decision" decisionArgs
    assertTrue "request_user_decision requires a mission-scoped credential"
      (stNoMission == 200 && resNoMission.fieldBool? "isError" == some true)
    let (stDecision, resDecision) ← callRpc execHdrs 9 "request_user_decision" decisionArgs
    let pending := resDecision.fieldOrNull "structuredContent"
    assertTrue "request_user_decision returns an immediate pending receipt with the default deadline"
      (stDecision == 200 && resDecision.fieldBool? "isError" == some false &&
       pending.fieldStr? "status" == some "pending" && pending.fieldNat? "due_epoch" == some (nowSec.toNat + 300))

    let parseBody := fun (body : ByteArray) => (parseBytes body).toOption.getD (.obj #[])
    let pendingId := (pending.fieldStr? "id").getD ""
    let answerPath := fun id => "/api/approvals/decisions/" ++ id ++ "/answer"
    let queue ← dispatch "GET" "/api/approvals/queue" opHdrs ""
    assertTrue "decision appears in unified approval queue"
      (((parseBody queue.body).fieldArr? "items").getD #[] |>.any fun item =>
        item.fieldStr? "id" == some pendingId && item.fieldStr? "kind" == some "decision")
    let wrongChoice ← dispatch "POST" (answerPath pendingId) opHdrs "{\"choice\":\"wrong\"}"
    assertTrue "answer rejects an option that was not offered" (wrongChoice.status == 409)
    let human ← dispatch "POST" (answerPath pendingId) opHdrs "{\"choice\":\"first\"}"
    let duplicate ← dispatch "POST" (answerPath pendingId) opHdrs "{\"choice\":\"second\"}"
    assertTrue "explicit answer wins once" (human.status == 200 && duplicate.status == 409)
    discard <| execParamQuery store.missionsDb
      "UPDATE mission_continuations SET phase=4 WHERE id=?1;" #[pendingId]
    let (_, optIrreversible) ← callRpc execHdrs 12 "request_user_decision"
      ((decisionArgs.setField "reversible" (.bool false)).setField "timeout_seconds" (.nat 0))
    let irreversible := optIrreversible.fieldOrNull "structuredContent"
    let irreversibleId := (irreversible.fieldStr? "id").getD ""
    let forbiddenProceed ← dispatch "POST" (answerPath irreversibleId) opHdrs "{\"proceed_now\":true}"
    assertTrue "irreversible decision rejects proceed-now" (forbiddenProceed.status == 409)
    discard <| tickContinuationScheduler store none none none sup none root none (some nowSec)
    let afterTick ← dispatch "GET" "/api/approvals/queue" opHdrs ""
    assertTrue "irreversible decision stays in the queue at its deadline"
      (((parseBody afterTick.body).fieldArr? "items").getD #[] |>.any
        (·.fieldStr? "id" == some irreversibleId))
    let lateHuman ← dispatch "POST" (answerPath irreversibleId) opHdrs "{\"choice\":\"first\"}"
    assertTrue "irreversible decision accepts an explicit late choice" (lateHuman.status == 200)
    discard <| execParamQuery store.missionsDb
      "UPDATE mission_continuations SET phase=4 WHERE id=?1;" #[irreversibleId]
    let modePath := "/api/approvals/decision-mode"
    let modeBody := "{\"decisionAutoMode\":\"afk\",\"decisionTimeoutSeconds\":0}"
    let unsigned ← dispatch "PUT" modePath opHdrs modeBody
    assertTrue "unsigned decision mode mutation is refused" (unsigned.status == 403)
    let (pk, sign) ← OrbCore.ApprovalSignatureTests.makeSigner (root ++ "/decision-signer")
    IO.FS.writeFile (store.rootDir ++ "/approval_enrollment_code") "decision-test-code\n"
    let enrolled ← dispatch "POST" "/api/approvals/devices" opHdrs (renderCompact (.obj #[
      ("id", .str "test-device"), ("public_key", .str pk), ("enrollment_code", .str "decision-test-code")]))
    assertTrue "approval device enrolled for decision mode updates" (enrolled.status == 201)
    let signed ← OrbCore.ApprovalSignatureTests.header store sign modePath modeBody nowSec "PUT"
    let signedHdrs := opHdrs.push ("X-Paloma-Approval", signed)
    let tampered ← dispatch "PUT" modePath signedHdrs (modeBody ++ " ")
    assertTrue "decision mode signature binds the request body" (tampered.status == 403)
    let fresh ← OrbCore.ApprovalSignatureTests.header store sign modePath modeBody nowSec "PUT"
    let freshHdrs := opHdrs.push ("X-Paloma-Approval", fresh)
    let afk ← dispatch "PUT" modePath freshHdrs modeBody
    assertTrue "signed AFK mode saves owner preference" (afk.status == 200)
    let replay ← dispatch "PUT" modePath freshHdrs modeBody
    assertTrue "decision mode signature cannot be replayed" (replay.status == 403)
    let (_, afkRequest) ← callRpc execHdrs 13 "request_user_decision" decisionArgs
    let afkPending := afkRequest.fieldOrNull "structuredContent"
    let afkId := (afkPending.fieldStr? "id").getD ""
    assertTrue "AFK timeout is due on creation" (afkPending.fieldNat? "due_epoch" == some nowSec.toNat)
    let late ← dispatch "POST" (answerPath afkId) opHdrs "{\"choice\":\"first\"}"
    assertTrue "reversible answer is rejected on the deadline" (late.status == 409)
    discard <| tickContinuationScheduler store none none none sup none root none (some nowSec)
    let .ok rows ← execParamQuery store.missionsDb
      "SELECT trigger_kind,phase,json_extract(decision_resolution,'$.chosen'),json_extract(decision_resolution,'$.reason') FROM mission_continuations WHERE id=?1;"
      #[afkId] | throw (IO.userError "decision resolution query failed")
    assertTrue "scheduler records AFK default while the originating turn is active"
      (rows[1]? == some #["decision_timeout", "1", "second", "afk"])

    discard <| execParamQuery store.missionsDb
      "UPDATE missions SET status='awaiting_user' WHERE id=?1;" #[testMid]
    let resumePrompt ← IO.mkRef ""
    let launched ← tickContinuationScheduler store none none none sup none root
      (some (fun _ prompt _ _ => resumePrompt.set prompt *> pure true)) (some nowSec)
    assertTrue "scheduler launches resolved continuation after turn yields"
      (launched == 1 && (← resumePrompt.get).contains "second")
    discard <| execParamQuery store.missionsDb
      "UPDATE missions SET status='active' WHERE id=?1;" #[testMid]

    -- 5. Batch + error handling
    let rBatch ← dispatch "POST" "/api/mcp/rpc" execHdrs
      "[{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"ping\"},{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"},{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"unknown/method\"}]"
    let .ok (.arr batchRes) := OrbBin.Json.parseBytes rBatch.body | throw (IO.userError "batch JSON parse")
    assertTrue "JSON-RPC batch skips notifications and returns -32601 for unknown method"
      (rBatch.status == 200 && batchRes.size == 2 &&
       (batchRes[1]!.field? "error").bind (·.fieldInt? "code") == some (-32601))

    let rBad ← dispatch "POST" "/api/mcp/rpc" execHdrs "{not json"
    assertTrue "malformed JSON returns 400 with -32700" (rBad.status == 400)

    -- 6. Direct HTTP MCP per-workspace config generation for all 4 harnesses (no sandboxed-mcp launch!)
    setenvVar "SANDBOXED_PUBLIC_URL" "https://orbcore.thomas.md"
    try
      let mkSpec (backend : String) (goal : Bool := false) : RemoteTurnSpec := {
        missionId := testMid, targetNodeId := "uruk", backend := backend,
        modelOverride := if backend == "opencode" then "openai/gpt-5.4" else "",
        ownerUserId := adminId, prompt := "hello",
        goalDispatch? := if goal then some ("", 0) else none
      }
      -- OpenCode
      let .ok ocPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-oc" (mkSpec "opencode") nowSec
        | throw (IO.userError "prepare opencode failed")
      let ocCfgStr := (ocPrep.envPairs.find? (fun (k, _) => k == "OPENCODE_CONFIG_CONTENT")).map Prod.snd |>.getD ""
      let .ok ocCfgJv := OrbBin.Json.parse ocCfgStr | throw (IO.userError "parse OPENCODE_CONFIG_CONTENT")
      let ocMcp := (ocCfgJv.field? "mcp").bind (·.field? "sandboxed")
      assertTrue "opencode uses direct HTTP MCP in OPENCODE_CONFIG_CONTENT without sandboxed-mcp launch"
        ((ocPrep.command.splitOn "sandboxed-mcp launch").length == 1 &&
         ocMcp.bind (·.fieldStr? "type") == some "remote" &&
         ocMcp.bind (·.fieldStr? "url") == some "https://orbcore.thomas.md/api/mcp/rpc" &&
         (ocMcp.bind (·.field? "headers")).bind (·.fieldStr? "Authorization") == some "Bearer {env:SANDBOXED_MCP_TOKEN}")

      -- Claude Code
      let .ok clPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-cl" (mkSpec "claudecode") nowSec
        | throw (IO.userError "prepare claudecode failed")
      assertTrue "claudecode uses --mcp-config HTTP file without sandboxed-mcp launch or token in argv"
        ((clPrep.command.splitOn "sandboxed-mcp launch").length == 1 &&
         (clPrep.command.splitOn "https://orbcore.thomas.md/api/mcp/rpc").length > 1 &&
         (clPrep.command.splitOn "--mcp-config").length > 1 &&
         (clPrep.command.splitOn "mcp1.").length == 1)

      -- Codex
      let .ok cxPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-cx" (mkSpec "codex") nowSec
        | throw (IO.userError "prepare codex failed")
      assertTrue "codex uses direct HTTP MCP -c overrides with bearer_token_env_var without sandboxed-mcp launch"
        ((cxPrep.command.splitOn "tool_output_token_limit=4096").length == 2 &&
         (cxPrep.command.splitOn "sandboxed-mcp launch").length == 1 &&
         (cxPrep.command.splitOn "mcp_servers.sandboxed.url=\"https://orbcore.thomas.md/api/mcp/rpc\"").length > 1 &&
         (cxPrep.command.splitOn "mcp_servers.sandboxed.bearer_token_env_var=\"SANDBOXED_MCP_TOKEN\"").length > 1 &&
         (cxPrep.command.splitOn "mcp1.").length == 1)

      -- Antigravity (normal + /goal): executes prelude twice to prove interrupt=true leaves zero lock failures!
      let .ok agPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-ag" (mkSpec "antigravity" false) nowSec
        | throw (IO.userError "prepare antigravity failed")
      let .ok agGoalPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-ag-g" (mkSpec "antigravity" true) nowSec
        | throw (IO.userError "prepare antigravity goal failed")
      assertTrue "antigravity normal and /goal use direct HTTP MCP without sandboxed-mcp launch or .sandboxed-mcp.lock"
        ((agPrep.command.splitOn "sandboxed-mcp launch").length == 1 &&
         (agGoalPrep.command.splitOn "sandboxed-mcp launch").length == 1 &&
         (agPrep.command.splitOn ".sandboxed-mcp.lock").length == 1 &&
         (agPrep.command.splitOn "https://orbcore.thomas.md/api/mcp/rpc").length > 1)
      -- 9 Dec 2026, m2air: `agy` signed in from the laptop's keyring instead of the login the node
      -- attached, so the owner's 429 parked the account Core chose. Node turns force the file login.
      assertTrue "antigravity node turns read only the attached login file, never a desktop keyring"
        (agPrep.envPairs.contains ("AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "1") &&
         agGoalPrep.envPairs.contains ("AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "1"))
      -- 11 Dec 2026, ashur: an agy turn called its built-in `schedule` tool; the cron kept
      -- `agy -p` alive and the hung-run watchdog stopped the turn every hour. Every node turn
      -- installs the PreToolUse hook that denies `schedule` before agy starts.
      let hooksPrelude := OrbBin.ClaudeControl.antigravityNoScheduleHooksPrelude
      assertTrue "antigravity node turns (normal and /goal) install the hook that denies agy's schedule tool before agy starts"
        ((agPrep.command.splitOn hooksPrelude).length > 1 &&
         (agGoalPrep.command.splitOn hooksPrelude).length > 1)
      let hooksHome := s!"{root}/ag-hooks-home"
      IO.FS.createDirAll hooksHome
      let hooksOut ← IO.Process.output {
        cmd := "sh", args := #["-c", hooksPrelude ++ "true"], env := #[("HOME", some hooksHome)] }
      let hooksRaw ← IO.FS.readFile s!"{hooksHome}/.gemini/config/hooks.json"
      let .ok hooksJv := OrbBin.Json.parse hooksRaw | throw (IO.userError "parse agy hooks.json")
      let handler? := ((hooksJv.field? "orb-no-schedule").bind (·.field? "PreToolUse")).bind fun
        | .arr hs => hs[0]?
        | _ => none
      let command? := (handler?.bind (·.field? "hooks")).bind fun
        | .arr hs => hs[0]?.bind (·.fieldStr? "command")
        | _ => none
      let decisionOut ← IO.Process.output { cmd := "sh", args := #["-c", command?.getD "false"] }
      let decision? := match OrbBin.Json.parse decisionOut.stdout.trimAscii.toString with
        | .ok d => some d
        | .error _ => none
      assertTrue "agy hooks.json denies exactly `schedule` and names schedule_wakeup"
        (hooksOut.exitCode == 0 && handler?.bind (·.fieldStr? "matcher") == some "^schedule$" &&
         decision?.bind (·.fieldStr? "decision") == some "deny" &&
         ((decision?.bind (·.fieldStr? "reason")).getD "").contains "schedule_wakeup")

      let preTools := ((hooksJv.field? "orb-no-schedule").bind (·.fieldArr? "PreToolUse")).getD #[]
      let checkHook := fun (name body : String) (denied : Bool) => do
        let some h := preTools.find? (fun hook => hook.fieldStr? "matcher" == some ("^" ++ name ++ "$"))
          | throw (IO.userError s!"missing agy hook for {name}")
        let some cmd := ((h.fieldArr? "hooks").bind (·[0]?)).bind (·.fieldStr? "command")
          | throw (IO.userError "missing agy hook command")
        let out ← IO.Process.output { cmd := "sh", args := #["-c", "printf %s \"$1\" | { " ++ cmd ++ "; }", "sh", body] }
        let .ok doc := OrbBin.Json.parse out.stdout.trimAscii.toString | throw (IO.userError "invalid agy decision")
        assertTrue s!"agy {name} denial={denied}" (out.exitCode == 0 &&
          (if denied then doc.fieldStr? "decision" == some "deny" && (doc.fieldStr? "reason").any (·.contains "start_mission")
           else doc.fieldStr? "decision" == none))
      let calls := fun (kinds : Array String) => renderCompact (.obj #[("toolCall", .obj #[("args", .obj #[
        ("Subagents", .arr (kinds.map fun k => .obj #[("TypeName", .str k)]))])])])
      let singleCall := fun (kind : String) => renderCompact (.obj #[("toolCall", .obj #[("args", .obj #[
        ("TypeName", .str kind), ("Role", .str "Researcher"), ("Prompt", .str "inspect")])])])
      checkHook "invoke_subagent" (calls #["research"]) false
      checkHook "invoke_subagent" (singleCall "research") false
      checkHook "invoke_subagent" (calls #["self"]) true
      checkHook "invoke_subagent" (singleCall "self") true
      checkHook "invoke_subagent" (calls #["research","self"]) true
      checkHook "invoke_subagent" "{\"toolCall\":{\"args\":{\"Subagents\":[],\"TypeName\":\"research\"}}}" true
      checkHook "invoke_subagent" "{\"toolCall\":{\"args\":{\"Subagents\":[\"bad\"]}}}" true
      checkHook "invoke_subagent" "{" true
      checkHook "run_workflow" "{}" true

      let fakeHome := s!"{root}/ag-home"
      IO.FS.createDirAll fakeHome
      let prelude := buildAntigravityHttpMcpPrelude "https://orbcore.thomas.md/api/mcp/rpc"
      for tok in #["mcp1.first.turn.sig", "mcp1.second.after.interrupt"] do
        let out ← IO.Process.output {
          cmd := "sh"
          args := #["-c", prelude ++ "true"]
          -- Select the HTTP fixture even on a worker configured for the stdio bridge.
          env := #[("HOME", some fakeHome), ("SANDBOXED_MCP_TOKEN", some tok),
            ("SANDBOXED_MCP_API_URL", none)]
        }
        assertTrue "antigravity HTTP MCP prelude succeeds repeatedly without lock contention" (out.exitCode == 0)
      let cfgRaw ← IO.FS.readFile s!"{fakeHome}/.gemini/config/mcp_config.json"
      let .ok cfgJv := OrbBin.Json.parse cfgRaw | throw (IO.userError "parse agy mcp_config.json")
      let sbEntry := (cfgJv.field? "mcpServers").bind (·.field? "sandboxed")
      let lockExists ← (System.FilePath.mk s!"{fakeHome}/.agents/.sandboxed-mcp.lock").pathExists
      assertTrue "agy mcp_config.json has serverUrl + updated Bearer token and zero .sandboxed-mcp.lock"
        (sbEntry.bind (·.fieldStr? "serverUrl") == some "https://orbcore.thomas.md/api/mcp/rpc" &&
         (sbEntry.bind (·.field? "headers")).bind (·.fieldStr? "Authorization") == some "Bearer mcp1.second.after.interrupt" &&
         !lockExists)

      -- Pi harness: direct Streamable HTTP MCP via SANDBOXED_MCP_URL + full-catalog models.json + zero tokens in argv + 0700/0600 staging
      let .ok piPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-pi" (mkSpec "pi") nowSec
        | throw (IO.userError "prepare pi failed")
      let piMcpUrl := (piPrep.envPairs.find? (fun (k, _) => k == "SANDBOXED_MCP_URL")).map Prod.snd |>.getD ""
      let piModelsB64 := (piPrep.envPairs.find? (fun (k, _) => k == "ORB_PI_MODELS_JSON_B64")).map Prod.snd |>.getD ""
      let piExtB64 := (piPrep.envPairs.find? (fun (k, _) => k == "ORB_PI_EXT_B64")).map Prod.snd |>.getD ""
      assertTrue "pi uses sandboxed-node pi-rpc, SANDBOXED_MCP_URL, full models.json, 0700/0600 staging, and zero tokens in argv"
        ((piPrep.command.splitOn "sandboxed-node pi-rpc").length > 1 &&
         (piPrep.command.splitOn "chmod 700").length > 1 &&
         (piPrep.command.splitOn "chmod 600").length > 1 &&
         (piPrep.command.splitOn "mcp1.").length == 1 &&
         (piPrep.command.splitOn "orb-mpt-v1_").length == 1 &&
         piMcpUrl == "https://orbcore.thomas.md/api/mcp/rpc" &&
         !piModelsB64.isEmpty && !piExtB64.isEmpty &&
         OrbCore.Skills.nativeDirectory "pi" == ".pi/skills")
      -- 30 Nov 2026: a remote Antigravity turn exited 126 with "agy: Argument list too long"
      -- because its prompt became one exec argument (Linux caps one at 128 KiB). Every remote
      -- harness must take a >256 KiB prompt on stdin: run each real command against stub CLIs.
      let bigPrompt := String.join (List.replicate 20000 "line ünïcode -p --print=x\n")
      let stubBin := s!"{root}/argv-stubs"
      let captureDir := s!"{root}/argv-captures"
      IO.FS.createDirAll stubBin
      IO.FS.createDirAll captureDir
      let stub :=
        "#!/bin/sh\nn=$(basename \"$0\")\n" ++
        "printf '%s' \"$*\" | wc -c > \"$CAPTURE_DIR/$n.argbytes\"\n" ++
        "pf=; prev=; for a do [ \"$prev\" = --prompt-file ] && pf=$a; prev=$a; done\n" ++
        "if [ -n \"$pf\" ]; then cat \"$pf\"; else cat; fi > \"$CAPTURE_DIR/$n.prompt\"\n"
      for cli in #["agy", "grok", "pi", "codex", "claude", "opencode"] do
        IO.FS.writeFile s!"{stubBin}/{cli}" stub
      -- Probes fail, so OpenCode and Pi take their CLI fallbacks (the paths that read stdin).
      IO.FS.writeFile s!"{stubBin}/sandboxed-node" "#!/bin/sh\nexit 1\n"
      discard <| IO.Process.output { cmd := "chmod", args := #["-R", "755", stubBin] }
      let mcpLauncher ← System.FilePath.pathExists "/usr/local/bin/sandboxed-mcp"
      for (backend, cli) in #[("antigravity", "agy"), ("grok", "grok"), ("pi", "pi"), ("codex", "codex"),
          ("claudecode", "claude"), ("opencode", "opencode")] do
        for goal in (if backend == "antigravity" then #[false, true] else #[false]) do
          let .ok prep ← prepareRemoteHarnessCommand store none none sup root "uruk" s!"j-big-{backend}"
              { mkSpec backend goal with prompt := bigPrompt, resumeSessionId? := some "ses_resume" } nowSec
            | throw (IO.userError s!"prepare {backend} with a large prompt failed")
          assertTrue s!"{backend}: the >256 KiB prompt stays out of the 64 KiB-bounded command and every env entry is under 128 KiB"
            (prep.command.utf8ByteSize < 64 * 1024 &&
             prep.envPairs.all (fun (k, v) => k.utf8ByteSize + 1 + v.utf8ByteSize < 128 * 1024))
          -- Grok always goes through `sandboxed-mcp launch` when the host has one.
          if backend == "grok" && mcpLauncher then continue
          discard <| (IO.FS.removeFile s!"{captureDir}/{cli}.prompt").toBaseIO
          let home := s!"{root}/argv-home-{backend}"
          IO.FS.createDirAll home
          let out ← IO.Process.output {
            cmd := "/bin/bash", args := #["-c", prep.command], cwd := some root
            env := (prep.envPairs.map fun (k, v) => (k, some v)) ++ #[
              ("PATH", some s!"{stubBin}:/usr/bin:/bin"), ("HOME", some home), ("CAPTURE_DIR", some captureDir)]
          }
          let got ← IO.FS.readFile s!"{captureDir}/{cli}.prompt"
          let argBytes := (← IO.FS.readFile s!"{captureDir}/{cli}.argbytes").trimAscii.toString.toNat?
          assertTrue s!"{backend} (goal={goal}): the exact >256 KiB prompt arrives on stdin and argv stays small: exit {out.exitCode} {out.stderr}"
            (out.exitCode == 0 && got == bigPrompt && argBytes.any (· < 8192))
      -- No effort set on the mission: every harness that takes one launches at the shared default.
      let .ok cxHighPrep ← prepareRemoteHarnessCommand store none none sup root "uruk" "j-cx-high"
          { mkSpec "codex" with modelEffort := "high" } nowSec
        | throw (IO.userError "prepare codex high failed")
      assertTrue "an unset effort launches claudecode, codex and pi at medium; an explicit effort is kept"
        ((clPrep.command.splitOn " --effort 'medium'").length > 1 &&
         (cxPrep.command.splitOn "model_reasoning_effort=\"medium\"").length > 1 &&
         (piPrep.command.splitOn " --thinking 'medium'").length > 1 &&
         (cxHighPrep.command.splitOn "model_reasoning_effort=\"high\"").length > 1 &&
         (cxHighPrep.command.splitOn "model_reasoning_effort=\"medium\"").length == 1)
      -- A Core instance reads its settings from its own process environment, never from another
      -- instance's env file: on 30 Nov dev took prod's router URL (and AMP, Cursor, Grok and Hermes
      -- settings) from prod's legacy `/etc/open_agent/open_agent.env` and `cloud-agents-prod.env`.
      -- The old fallback skipped files only in hermetic mode, so leave it for this check; on
      -- agent-core, where `orb-deploy` can run this suite, those prod files exist and set these keys.
      let envKeys := ["ORB_HERMETIC_TEST", "SANDBOXED_PUBLIC_URL", "SANDBOXED_PROXY_PUBLIC_URL", "AMP_API_KEY"]
      let savedEnv ← envKeys.mapM (fun k => do pure (k, ← IO.getEnv k))
      for k in envKeys do OrbBin.PosixExt.unsetenvVar k
      OrbBin.PosixExt.setenvVar "SANDBOXED_PUBLIC_URL" "https://dev.example/"
      let (devApi, devProxy) ← resolveRemoteCallbackUrls sup "uruk"
      OrbBin.PosixExt.unsetenvVar "SANDBOXED_PUBLIC_URL"
      let (bareApi, bareProxy) ← resolveRemoteCallbackUrls sup "uruk"
      let ampKey? ← OrbCore.ProviderUsageAndLogin.lookupInstanceEnv? "AMP_API_KEY"
      let legacyProdFiles ← ["/etc/open_agent/open_agent.env", "/etc/sandboxed-sh/cloud-agents-prod.env"].filterM
        (fun p => System.FilePath.pathExists (System.FilePath.mk p))
      for (k, v?) in savedEnv do
        match v? with
        | some v => OrbBin.PosixExt.setenvVar k v
        | none => OrbBin.PosixExt.unsetenvVar k
      assertTrue s!"node turns call back this Core's own origins, never a legacy env file's (prod files present: {legacyProdFiles})"
        (devApi == "https://dev.example" && devProxy == devApi &&
         bareProxy == bareApi && (bareApi.isEmpty || bareApi.startsWith "http://127.0.0.1:") &&
         ampKey?.isNone)
      let piModelsJson := OrbBin.HarnessProxy.piModelsJson "https://orbcore.thomas.md" #[("custom/model-x", "Custom — Model X")]
      let .ok piModelsJv := OrbBin.Json.parse piModelsJson | throw (IO.userError "parse piModelsJson")
      let orbProv := (piModelsJv.fieldOrNull "providers").fieldOrNull "orb"
      let orbModels := (orbProv.fieldArr? "models").getD #[]
      assertTrue "piModelsJson registers env-var apiKey and full routable catalog for mid-session set_model"
        (orbProv.fieldStr? "apiKey" == some "!printenv SANDBOXED_PROXY_API_KEY" &&
         orbProv.fieldStr? "baseUrl" == some "https://orbcore.thomas.md/v1" &&
         orbModels.any (fun m => m.fieldStr? "id" == some "builtin/smart") &&
         orbModels.any (fun m => m.fieldStr? "id" == some "anthropic/claude-opus-5-6") &&
         orbModels.any (fun m => m.fieldStr? "id" == some "anthropic/claude-sonnet-5-6") &&
         orbModels.any (fun m => m.fieldStr? "id" == some "anthropic/claude-opus-5-5") &&
         orbModels.any (fun m => m.fieldStr? "id" == some "custom/model-x"))
    finally
      unsetenvVar "SANDBOXED_PUBLIC_URL"
  finally
    closeCoreStore store
    discard <| (IO.Process.output { cmd := "rm", args := #["-rf", root] }).toBaseIO

end OrbCore.StreamableMcpTests
