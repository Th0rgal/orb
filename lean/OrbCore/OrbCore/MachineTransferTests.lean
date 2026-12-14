/-
  OrbCore.MachineTransferTests: End-to-end tests for Milestone 4 (`machine-transfer` v1):
  1. `GET /api/control/missions/:id/machine-transfer` returns v1 `TransferView`
     (`version: 1`, `source`, `features`, `actions`, `destinations`) with tenant filtering.
  2. `POST` `prepare` fencing via `startMachineTransfer` / `verifyTransferFence`
     (active mission rejected, concurrent transfer rejected, `idempotency_key` idempotent).
  3. Full light transfer from remote node to `client` (`This computer`):
     `prepare(light=true)` -> `files(read conversation.txt)` -> `client_verified` -> `activate`,
     verifying mission `placement_kind='client'`, cleared `remote-node:` tag, bumped `placement_revision`.
  4. Full workspace transfer `core` -> `client` (`inventory`, `snapshot`, `read`, `client_verified`, `activate`)
     and `client` -> `core` (`client_snapshot`, `stage`, `write`, `verify`, `activate`), plus `cancel`.
  5. A harness transfer (fork) of the conversation on this computer: its first run on a fresh
     harness session gets the earlier conversation in the `client-run` `begin` prompt.
-/
import LeanSys.Auth
import LeanSys.Http
import OrbBin.Json
import OrbBin.PosixExt
import OrbCore.Control

namespace OrbCore.MachineTransferTests

open LeanSys.Auth
open OrbBin.Json
open OrbBin.PosixExt
open OrbCore.Store
open OrbCore.Managed
open OrbCore.Control

private def assertTrue (label : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw (IO.userError s!"[MachineTransferTests] FAIL: {label}")

private def clientRunSnapshot (db : SqliteDb) (forkId : String) : IO (Array (Array String)) := do
  let .ok rows ← execParamQuery db
      ("SELECT m.status,m.state_revision,r.id,r.execution_state,r.terminal_reason FROM missions m " ++
       "JOIN mission_runs r ON m.id=r.mission_id WHERE m.id=?1 ORDER BY r.generation;") #[forkId]
    | throw (IO.userError "read client runs")
  return rows

private def checkClientSettlement (db : SqliteDb) (forkId clientUuid : String)
    (beginJv resumeJv : JVal) (post : String → String → IO CoreHttpResponse) : IO Unit := do
  let settle := post "client-status"
  let some oldId := beginJv.fieldStr? "run_id" | throw (IO.userError "missing first run id")
  let some oldGen := beginJv.fieldNat? "generation" | throw (IO.userError "missing first generation")
  let some newId := resumeJv.fieldStr? "run_id" | throw (IO.userError "missing resumed run id")
  let some newGen := resumeJv.fieldNat? "generation" | throw (IO.userError "missing resumed generation")
  let statusBody := fun (rid : String) (gen : Nat) (status : String) =>
    renderCompact (.obj #[("run_id", .str rid), ("generation", JVal.nat gen), ("status", .str status)])
  let snapshot := clientRunSnapshot db forkId
  let inspect := post "client-run"
    (renderCompact (.obj #[("op", .str "inspect"), ("client_id", .str clientUuid)]))
  let observed ← inspect
  let .ok current := OrbBin.Json.parseBytes observed.body | throw (IO.userError "inspect client run")
  assertTrue "inspect exposes the current permit only" (observed.status == 200 &&
    current.fieldStr? "run_id" == some newId && current.fieldNat? "generation" == some newGen &&
    current.fieldStr? "generation_decimal" == some (toString newGen) &&
    resumeJv.fieldStr? "generation_decimal" == some (toString newGen))
  let active ← snapshot
  let notifyInbox := post "status" (renderCompact (.obj #[("status", .str "awaiting_user")]))
  assertTrue "a monitor notification cannot settle a live client run"
    ((← notifyInbox).status == 409 && (← snapshot) == active)
  assertTrue "two distinct client permits" (oldId != newId && newGen > oldGen &&
    active.back?.map (·[2]!) == some newId && active.back?.map (·[3]!) == some "running")
  for operation in #["inspect", "begin"] do
    let foreign ← post "client-run"
      (renderCompact (.obj #[("op", .str operation), ("client_id", .str "eeeeeeee-1111-4222-8333-444444444444")]))
    assertTrue s!"another computer cannot {operation} this permit" (foreign.status == 409 && (← snapshot) == active)
  for bad in #["{\"status\":\"interrupted\"}",
               renderCompact (.obj #[("status", .str "interrupted"), ("run_id", .str newId)]),
               renderCompact (.obj #[("status", .str "interrupted"), ("run_id", .str newId), ("generation", .str (toString newGen))])] do
    assertTrue "missing or malformed receipt rejected" ((← settle bad).status == 400)
  for (rid, gen) in #[(oldId,oldGen), (oldId,newGen), (newId,oldGen)] do
    let stale ← settle (statusBody rid gen "failed")
    assertTrue "late or mixed receipts conflict" (stale.status == 409 &&
      ((String.fromUTF8? stale.body).getD "").contains "stale_receipt")
  assertTrue "rejected settlements cannot alter history or replace the active run" ((← snapshot) == active)
  let setActor := fun (owner : String) => execParamQuery db
    "UPDATE mission_runs SET owner_actor_id=?2 WHERE id=?1;" #[newId, owner]
  let .ok _ ← setActor "orb-core" | throw (IO.userError "model foreign run")
  assertTrue "inspect does not hand out a Core permit" ((← inspect).status == 409)
  let beginAgainstCore ← post "client-run"
    (renderCompact (.obj #[("op", .str "begin"), ("client_id", .str clientUuid)]))
  assertTrue "a client cannot supersede or settle a Core run" (beginAgainstCore.status == 409 &&
    (← settle (statusBody newId newGen "failed")).status == 409 && (← snapshot) == active)
  let .ok _ ← setActor "orb-client" | throw (IO.userError "restore client permit")
  let stopBody := statusBody newId newGen "interrupted"
  let .ok _ ← execParamQuery db
      ("CREATE TRIGGER reject_client_status BEFORE UPDATE OF status ON missions " ++
       "BEGIN SELECT RAISE(ABORT,'no status write'); END;") #[]
    | throw (IO.userError "install client status failure")
  let failed ← settle stopBody
  let .ok _ ← execParamQuery db "DROP TRIGGER reject_client_status;" #[]
    | throw (IO.userError "remove client status failure")
  assertTrue "status write failure also rolls back the run" (failed.status == 500 && (← snapshot) == active)
  let rSettleIdle ← settle stopBody
  let settled ← snapshot
  assertTrue "only the matching permit becomes terminal" (rSettleIdle.status == 200 &&
    settled.back?.map (·[0]!) == some "interrupted" && settled.back?.map (·[3]!) == some "terminal" &&
    settled.back?.map (·[4]!) == some "client_runner" && settled[1]![4]? == some "superseded_client_run")
  assertTrue "inspect after settlement leaves all run history alone" ((← inspect).status == 409 && (← snapshot) == settled)
  assertTrue "exact replay leaves revision unchanged" ((← settle stopBody).status == 200 && (← snapshot) == settled)
  assertTrue "a different result cannot overwrite the receipt" (
    (← settle (statusBody newId newGen "completed")).status == 409 && (← snapshot) == settled)

private def checkIdleMonitor (db : SqliteDb) (forkId : String)
    (notifyInbox : IO CoreHttpResponse) : IO Unit := do
  let snapshot := clientRunSnapshot db forkId
  let settled ← snapshot
  assertTrue "queueing resume leaves the interrupted run terminal until the client begins"
    (settled.back?.map (·[0]!) == some "interrupted" && settled.back?.map (·[3]!) == some "terminal" &&
     settled.back?.map (·[4]!) == some "client_runner")
  assertTrue "a monitor notification can reopen an idle mission without a receipt" ((← notifyInbox).status == 200)
  let reopened ← snapshot
  assertTrue "the notification changes Inbox status without rewriting run history"
    (reopened.back?.map (·[0]!) == some "awaiting_user" &&
     (reopened.map fun row => row.extract 2 row.size) == (settled.map fun row => row.extract 2 row.size))

/-- Exercise the two independently delivered HTTP requests in both orders. -/
private def checkClientAnswers (db : SqliteDb) (mid client : String)
    (post : String → String → IO CoreHttpResponse) : IO Unit := do
  let query := fun (sql : String) => do
    let .ok rows ← execParamQuery db sql #[mid] | throw (IO.userError "client answer query")
    return rows
  let evidence : IO JVal := do
    let rows ← query "SELECT run_generation,state_revision FROM missions WHERE id=?1;"
    let .ok data ← execParamQuery db (include_str "answer_recovery.sql")
        #[mid, rows[1]![0]!, rows[1]![1]!, "1", "0"] | throw (IO.userError "client recovery query")
    let some payload := data[1]?.bind (·[0]?) | return .null
    let .ok doc := OrbBin.Json.parse payload | throw (IO.userError "client recovery json")
    return doc
  let start := fun (id : String) => do
    let res ← post "client-run" (renderCompact (.obj #[("op", .str "begin"),
      ("client_id", .str client), ("run_id", .str id)]))
    let .ok permit := OrbBin.Json.parseBytes res.body | throw (IO.userError "client permit")
    let some gen := permit.fieldNat? "generation" | throw (IO.userError "missing generation")
    return gen
  let submit := fun (id : String) (gen : Nat) (text : String) =>
    post "client-transcript" (renderCompact (.obj #[("id", .str id), ("run_id", .str id),
      ("role", .str "assistant"), ("generation", JVal.nat gen), ("content", .str text),
      ("activities", .arr #[.obj #[("kind", .str "command"), ("id", .str "tool-1"), ("result", .str "ok")]])]))
  let settle := fun (id : String) (gen : Nat) (status : String) (stop : Bool) =>
    post "client-status" (renderCompact (.obj #[("status", .str status), ("run_id", .str id),
      ("generation", JVal.nat gen), ("cancelled", .bool stop)]))
  let first := "31111111-2222-4333-8444-555555555555"
  let second := "32222222-2222-4333-8444-555555555555"
  let third := "33333333-2222-4333-8444-555555555555"
  let one ← start first
  let history := query "SELECT seq,event_type,payload FROM mission_events WHERE mission_id=?1 ORDER BY seq;"
  let before ← history
  -- RAISE(IGNORE) returns success from sqlite3_step without inserting a row.
  -- Every missing member must abort the whole batch, even in the middle.
  for kind in #["tool_call", "tool_result", "assistant_message"] do
    let .ok _ ← execParamQuery db
      ("CREATE TRIGGER ignore_client_row BEFORE INSERT ON mission_events WHEN NEW.event_type='" ++
       kind ++ "' BEGIN SELECT RAISE(IGNORE); END;") #[] | throw (IO.userError "ignore client row")
    assertTrue ("ignored " ++ kind ++ " rolls back all client events")
      ((← submit first one "same answer").status == 500 && (← history) == before)
    let .ok _ ← execParamQuery db "DROP TRIGGER ignore_client_row;" #[] | throw (IO.userError "drop ignore")
  let .ok _ ← execParamQuery db
    ("CREATE TRIGGER reject_client_body BEFORE INSERT ON mission_events WHEN NEW.event_type='assistant_message' " ++
     "BEGIN SELECT RAISE(ABORT,'no body'); END;") #[] | throw (IO.userError "body trigger")
  assertTrue "failed body also rolls back activities" ((← submit first one "same answer").status == 500 &&
    (← history) == before)
  let .ok _ ← execParamQuery db "DROP TRIGGER reject_client_body;" #[] | throw (IO.userError "drop trigger")
  assertTrue "body alone cannot finish" ((← submit first one "same answer").status == 200 && (← evidence).isNull)
  let accepted ← query
    "SELECT event_type,event_id,content FROM mission_events WHERE mission_id=?1 ORDER BY seq DESC LIMIT 3;"
  assertTrue "retry preserves ordered activities and the client answer fields"
    (accepted.size == 4 && accepted[1]! == #["assistant_message", first, "same answer"] &&
      accepted[2]![0]! == "tool_result" && accepted[3]![0]! == "tool_call")
  let priorStatus ← history
  let activeRun ← clientRunSnapshot db mid
  let .ok _ ← execParamQuery db
    ("CREATE TRIGGER ignore_client_terminal BEFORE INSERT ON mission_events " ++
     "WHEN NEW.event_type='mission_status_changed' BEGIN SELECT RAISE(IGNORE); END;") #[]
    | throw (IO.userError "ignore terminal")
  assertTrue "ignored terminal rolls back client settlement"
    ((← settle first one "awaiting_user" false).status == 500 && (← history) == priorStatus &&
      (← evidence).isNull && (← clientRunSnapshot db mid) == activeRun)
  let .ok _ ← execParamQuery db "DROP TRIGGER ignore_client_terminal;" #[] | throw (IO.userError "drop ignore")
  assertTrue "different data cannot replace a receipt" ((← submit first one "changed").status == 409)
  let .ok _ ← execParamQuery db
    ("CREATE TRIGGER reject_client_terminal BEFORE INSERT ON mission_events WHEN NEW.event_type='mission_status_changed' " ++
     "BEGIN SELECT RAISE(ABORT,'no terminal'); END;") #[] | throw (IO.userError "terminal trigger")
  assertTrue "terminal insert aborts status" ((← settle first one "awaiting_user" false).status == 500 &&
    (← evidence).isNull && (← query "SELECT status FROM missions WHERE id=?1;")[1]![0]! == "active")
  let .ok _ ← execParamQuery db "DROP TRIGGER reject_client_terminal;" #[] | throw (IO.userError "drop trigger")
  assertTrue "retry from persisted body" ((← settle first one "awaiting_user" false).status == 200)
  let doc ← evidence
  assertTrue "local receipt names its own body" (doc.fieldStr? "job" == some first &&
    doc.fieldStr? "outcome" == some "text" && (doc.fieldStr? "message").isSome)
  let two ← start second
  assertTrue "new permit supersedes old evidence" ((← evidence).isNull &&
    (← submit first one "same answer").status == 409)
  assertTrue "status ahead of body cannot establish no output" ((← settle second two "completed" false).status == 200 &&
    (← evidence).fieldStr? "outcome" == some "incomplete")
  assertTrue "late answer repairs only its own receipt" ((← submit second two "same answer").status == 200)
  let repaired ← evidence
  assertTrue "equal text is distinct across attempts" (repaired.fieldStr? "job" == some second &&
    repaired.fieldStr? "outcome" == some "text" && repaired.fieldStr? "message" != doc.fieldStr? "message")
  let saved ← history
  assertTrue "run and body replay leave one terminal reference" ((← submit second two "same answer").status == 200 &&
    (← settle second two "completed" false).status == 200 && (← history) == saved)
  let tools := "34444444-2222-4333-8444-555555555555"
  let four ← start tools
  let preTools ← history
  let skipped ← post "client-transcript" (renderCompact (.obj #[("id", .str tools),
    ("run_id", .str tools), ("generation", JVal.nat four), ("role", .str "assistant"),
    ("activities", .arr #[.obj #[("kind", .str "status")]])]))
  assertTrue "status-only replay writes no empty events" (skipped.status == 200 && (← history) == preTools)
  assertTrue "activities alone are not answer evidence" ((← submit tools four "").status == 200 &&
    (← submit tools four "").status == 200 && (← history).size == preTools.size + 2 &&
    (← settle tools four "awaiting_user" false).status == 200 && (← evidence).fieldStr? "outcome" == some "incomplete")
  let three ← start third
  assertTrue "interruption without stop evidence is ambiguous" (
    (← submit third three "partial").status == 200 && (← settle third three "interrupted" false).status == 200 &&
    (← evidence).fieldStr? "outcome" == some "incomplete")
  assertTrue "partial output cannot override explicit cancellation" (
    (← settle third three "interrupted" true).status == 200 &&
    (← evidence).fieldStr? "outcome" == some "cancelled" && (← evidence).fieldStr? "message" == none)

def run : IO Unit := do
  let nonce ← IO.monoNanosNow
  let root := s!"/tmp/orb-core-machine-transfer-test-{nonce}"
  let wsDir := s!"{root}/ws-core"
  IO.FS.createDirAll wsDir
  IO.FS.writeFile s!"{wsDir}/hello.txt" "hello from orb core workspace\n"
  let .ok store ← openCoreStore root 0 "prod"
    | throw (IO.userError "openCoreStore failed")
  let .ok mc ← openManagedComputeStore s!"{root}/managed.db" (some store.missionsDb)
    | do closeCoreStore store; throw (IO.userError "openManagedComputeStore failed")
  let cfg : CoreConfig := {
    devMode := false, host := "127.0.0.1", workingDir := root,
    dashboardPassword := "test-strong-passphrase-mt",
    jwtSecret := "test-jwt-secret-mt-0123456789abcdef0123",
    proxySecret := "test-proxy-secret-mt-0123456789abcdef01"
  }
  let nowSec : UInt64 := 1700020000
  let .ok adminId ← bootstrapUsersAndBackfill store #[("admin", cfg.dashboardPassword)] s!"{nowSec}"
    | do closeManagedComputeStore mc; closeCoreStore store; throw (IO.userError "bootstrap admin failed")
  let memberId := "user-member-mt-1"
  discard <| execParamQuery store.missionsDb
    "INSERT INTO users(id,username,password_hash,role,unix_username,disabled) VALUES(?1,'alice','x','member','orb-alice',0);"
    #[memberId]
  discard <| execParamQuery mc.db
    ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
     "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id,provider_id) " ++
     "VALUES('vm-adm-1','Admin VM','boat','small','ready','',60,0,0,1,0,'user','',1,1,?1,'p-1');") #[adminId]
  discard <| execParamQuery mc.db
    ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
     "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id,provider_id) " ++
     "VALUES('vm-mem-1','Alice VM','boat','small','ready','',60,0,0,1,0,'user','',1,1,?1,'p-2');") #[memberId]

  let midNode := "aaaaaaaa-1111-4222-8333-444444444444"
  let midCore := "bbbbbbbb-1111-4222-8333-444444444444"
  let midMember := "cccccccc-1111-4222-8333-444444444444"
  let .ok () ← upsertMission store {
    id := midNode, title := "Node To Desktop", status := "awaiting_user", backend := "antigravity",
    modelOverride := "gemini-3-pro", workingDirectory := "/var/lib/sandboxed-node/work/m1",
    updatedAt := "2026-11-27T01:00:00Z", ownerUserId := adminId,
    placementKind := "remote", tagsJson := "[\"remote-node:uruk\"]"
  } | throw (IO.userError "upsert midNode failed")
  discard <| appendMissionEvent store midNode "user_message" "{\"content\":\"Move me to This computer\"}" "2026-11-27T01:00:01Z"
  discard <| appendMissionEvent store midNode "assistant_message" "{\"content\":\"Ready to move!\"}" "2026-11-27T01:00:02Z"
  let .ok () ← upsertMission store {
    id := midCore, title := "Core Full Transfer", status := "awaiting_user", backend := "codex",
    modelOverride := "gpt-5.4", workingDirectory := wsDir,
    updatedAt := "2026-11-27T01:00:00Z", ownerUserId := adminId,
    placementKind := "core", tagsJson := "[]"
  } | throw (IO.userError "upsert midCore failed")
  let .ok () ← upsertMission store {
    id := midMember, title := "Member Mission", status := "awaiting_user", backend := "codex",
    modelOverride := "", workingDirectory := "/tmp/alice",
    updatedAt := "2026-11-27T01:00:00Z", ownerUserId := memberId,
    placementKind := "remote", tagsJson := "[\"remote-node:uruk\"]"
  } | throw (IO.userError "upsert midMember failed")

  let managedRef ← IO.mkRef ({ enabled := true, boatEnabled := true } : ManagedFleetState)
  let chainsRef ← IO.mkRef #[]
  let proxyCooldownsRef ← IO.mkRef #[]
  let seqRef ← IO.mkRef (1 : UInt64)
  let appSt : CoreAppState := {
    bootstrapAdminId := adminId,
    cfg := cfg, store := store, searchIdx? := none, managedRef := managedRef,
    managedStore? := some mc, chainsRef := chainsRef,
    proxyCooldownsRef := proxyCooldownsRef, seqRef := seqRef
  }
  let adminJwt := mintSessionTokenV2 cfg.jwtSecret adminId "admin" 1 (nowSec + 3600)
  let memberJwt := mintSessionTokenV2 cfg.jwtSecret memberId "member" 1 (nowSec + 3600)
  let adminHdrs := #[("Authorization", s!"Bearer {adminJwt}"), ("Content-Type", "application/json")]
  let memberHdrs := #[("Authorization", s!"Bearer {memberJwt}"), ("Content-Type", "application/json")]

  setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "1"
  setenvVar "SANDBOXED_REMOTE_NODES"
    "[{\"id\":\"uruk\",\"base_url\":\"http://127.0.0.1:9\",\"token_env\":\"MT_T1\"},{\"id\":\"ashur-adm\",\"base_url\":\"http://127.0.0.1:9\",\"token_env\":\"MT_T2\",\"labels\":[\"admin-only\"]}]"
  setenvVar "MT_T1" "t1"
  setenvVar "MT_T2" "t2"

  try
    let dispatch := fun (method path : String) (hdrs : Array (String × String)) (body : String) => do
      let hdrLines := hdrs.foldl (fun acc (k, v) => acc ++ s!"{k}: {v}\r\n") ""
      let wire := s!"{method} {path} HTTP/1.1\r\nHost: localhost\r\n{hdrLines}Content-Length: {body.utf8ByteSize}\r\n\r\n{body}"
      let .ok req := LeanSys.Http.parseRequest wire.toUTF8 none
        | throw (IO.userError "parseRequest failed")
      match ← dispatchCoreRequest appSt req nowSec with
      | .ok r => pure r
      | .error e => throw (IO.userError s!"dispatch error: {e}")

    -- 1. GET returns TransferView v1 with source, features, actions, destinations (and tenant isolation)
    let rGetAdm ← dispatch "GET" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs ""
    assertTrue "GET machine-transfer returns 200" (rGetAdm.status == 200)
    let .ok viewAdm := OrbBin.Json.parseBytes rGetAdm.body | throw (IO.userError "parse admin view")
    let destsAdm := (viewAdm.fieldArr? "destinations").getD #[]
    assertTrue "admin TransferView has version=1, source=node:uruk, features, Core + static + admin VM destinations"
      (viewAdm.fieldNat? "version" == some 1 &&
       (viewAdm.field? "source").bind (·.fieldStr? "kind") == some "node" &&
       (viewAdm.field? "source").bind (·.fieldStr? "id") == some "uruk" &&
       ((viewAdm.fieldArr? "features").getD #[]).contains (.str "links") &&
       destsAdm.any (fun d => (d.field? "machine").bind (·.fieldStr? "kind") == some "core") &&
       destsAdm.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "uruk") &&
       destsAdm.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "ashur-adm") &&
       destsAdm.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "managed-vm-adm-1") &&
       !destsAdm.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "managed-vm-mem-1"))

    let rGetMem ← dispatch "GET" s!"/api/control/missions/{midMember}/machine-transfer" memberHdrs ""
    let .ok viewMem := OrbBin.Json.parseBytes rGetMem.body | throw (IO.userError "parse member view")
    let destsMem := (viewMem.fieldArr? "destinations").getD #[]
    assertTrue "member TransferView hides Core, admin-only nodes, and admin VMs while showing own VM"
      (rGetMem.status == 200 &&
       viewMem.fieldNat? "version" == some 1 &&
       !destsMem.any (fun d => (d.field? "machine").bind (·.fieldStr? "kind") == some "core") &&
       !destsMem.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "ashur-adm") &&
       !destsMem.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "managed-vm-adm-1") &&
       destsMem.any (fun d => (d.field? "machine").bind (·.fieldStr? "id") == some "managed-vm-mem-1"))

    let rDenyCore ← dispatch "POST" s!"/api/control/missions/{midMember}/machine-transfer" memberHdrs
      "{\"op\":\"prepare\",\"light\":true,\"destination\":{\"kind\":\"core\"}}"
    assertTrue "member cannot prepare transfer targeting Core" (rDenyCore.status == 403)

    -- The node can settle a queued job before hostedStop completes. Replay
    -- ChangeMachine's cancel, detail poll, and prepare requests in that order.
    let stoppedMid := "dddddddd-1111-4222-8333-444444444444"
    let .ok () ← upsertMission store {
      id := stoppedMid, title := "Cancelled remote source", status := "cancelled", backend := "pi",
      modelOverride := "", workingDirectory := wsDir, updatedAt := "t0", ownerUserId := adminId,
      placementKind := "remote", runGeneration := 4, tagsJson := "[\"remote-node:uruk\"]"
    } | throw (IO.userError "seed stopped source")
    let updateStop := fun (stmt : String) => do
      let .ok _ ← execParamQuery store.missionsDb stmt #[stoppedMid]
        | throw (IO.userError "seed source job receipt")
      pure ()
    updateStop "UPDATE missions SET placement_job_id='stop-bound' WHERE id=?1;"
    updateStop "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('stop-run',?1,4,'terminal','stop-bound');"
    let stopPath := s!"/api/control/missions/{stoppedMid}"
    let prepareStopped := dispatch "POST" (stopPath ++ "/machine-transfer") adminHdrs
      "{\"op\":\"prepare\",\"light\":true,\"destination\":{\"kind\":\"node\",\"id\":\"ashur-adm\"}}"
    assertTrue "a cancelled remote mission needs the bound job's receipt" ((← prepareStopped).status == 409)
    updateStop "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES('stop-bound',?1,'uruk','cancelled'),('stop-other',?1,'uruk','queued');"
    let cancelled ← dispatch "POST" (stopPath ++ "/cancel") adminHdrs ""
    assertTrue "stop acknowledges a mission already settled as cancelled" (cancelled.status == 200)
    let detail ← dispatch "GET" (stopPath ++ "?include_history=false") adminHdrs ""
    let .ok stopped := OrbBin.Json.parseBytes detail.body | throw (IO.userError "parse stopped source")
    assertTrue "the client observes the stopped mission" (detail.status == 200 && stopped.fieldStr? "status" == some "cancelled")
    let .ok pending ← execParamQuery store.missionsDb
      "SELECT state FROM remote_node_jobs WHERE mission_id=?1 AND job_id='stop-other';" #[stoppedMid]
      | throw (IO.userError "read sibling cancellation")
    assertTrue "other jobs retain cancellation intent until their own node replies"
      ((pending[1]?.bind (·[0]?)) == some "cancel_requested")
    assertTrue "the bound job's receipt cannot settle another queued or cancelling job" ((← prepareStopped).status == 409)
    updateStop "UPDATE remote_node_jobs SET state='cancelled' WHERE mission_id=?1 AND job_id='stop-other';"
    assertTrue "prepare after confirmed cancellation succeeds" ((← prepareStopped).status == 200)

    -- 2. Light transfer: remote node (uruk) -> client (This computer)
    let prepBody := renderCompact (.obj #[
      ("op", .str "prepare"),
      ("light", .bool true),
      ("destination", .obj #[("kind", .str "client"), ("id", .str "dddddddd-1111-4222-8333-444444444444")]),
      ("client_id", .str "dddddddd-1111-4222-8333-444444444444"),
      ("idempotency_key", .str "idem-light-1"),
      ("backend", .str "claudecode"),
      ("model", .str "claude-sonnet-4-6")
    ])
    let rPrep ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs prepBody
    assertTrue "prepare light transfer to client returns 200" (rPrep.status == 200)
    let .ok act1 := OrbBin.Json.parseBytes rPrep.body | throw (IO.userError "parse act1")
    let tid1 := (act1.fieldStr? "id").getD ""
    let convPath1 := OrbCore.MachineTransfer.conversationRelPath tid1
    let manFiles1 := ((act1.field? "manifest").bind (·.fieldArr? "files")).getD #[]
    assertTrue "light transfer returns snapshotted action with conversation.txt manifest"
      (!tid1.isEmpty &&
       act1.fieldStr? "phase" == some "snapshotted" &&
       act1.fieldBool? "light" == some true &&
       manFiles1.any (fun f => f.fieldStr? "path" == some convPath1))

    -- Idempotency check & concurrent transfer fence check
    let rPrepDup ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs prepBody
    let .ok actDup := OrbBin.Json.parseBytes rPrepDup.body | throw (IO.userError "parse actDup")
    assertTrue "idempotency_key returns same active transfer" (rPrepDup.status == 200 && actDup.fieldStr? "id" == some tid1)

    let rFence ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs
      "{\"op\":\"prepare\",\"light\":true,\"destination\":{\"kind\":\"core\"},\"idempotency_key\":\"different-key\"}"
    assertTrue "concurrent transfer fenced with 409 via verifyTransferFence" (rFence.status == 409)

    -- Read conversation.txt from Core
    let rReadConv ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs
      (renderCompact (.obj #[
        ("op", .str "files"),
        ("transfer_id", .str tid1),
        ("side", .str "source"),
        ("operation", .obj #[("op", .str "read"), ("path", .str convPath1), ("offset", .nat 0)])
      ]))
    let .ok readJv := OrbBin.Json.parseBytes rReadConv.body | throw (IO.userError "parse read conv")
    let decodedConv := ((readJv.fieldStr? "data").bind base64Decode?).bind String.fromUTF8? |>.getD ""
    assertTrue "Core serves conversation.txt with mission transcript"
      (rReadConv.status == 200 &&
       (decodedConv.splitOn "Move me to This computer").length > 1 &&
       (decodedConv.splitOn "Ready to move!").length > 1)

    -- Activate before verify must fail with 409
    let rPremature ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs
      (renderCompact (.obj #[("op", .str "activate"), ("transfer_id", .str tid1)]))
    assertTrue "activate before client_verified is rejected with 409" (rPremature.status == 409)

    -- Client verifies and activates
    let rVer ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs
      (renderCompact (.obj #[
        ("op", .str "client_verified"),
        ("transfer_id", .str tid1),
        ("client_id", .str "dddddddd-1111-4222-8333-444444444444"),
        ("receipt", .obj #[("root", .str "/Users/thomas/orb/m1"), ("bytes", .nat 120), ("files", .nat 1), ("digest", .str "abc")])
      ]))
    let .ok actVer := OrbBin.Json.parseBytes rVer.body | throw (IO.userError "parse actVer")
    assertTrue "client_verified sets phase=verified and destination_root"
      (rVer.status == 200 && actVer.fieldStr? "phase" == some "verified" &&
       actVer.fieldStr? "destination_root" == some "/Users/thomas/orb/m1")

    let rAct ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs
      (renderCompact (.obj #[("op", .str "activate"), ("transfer_id", .str tid1), ("client_label", .str " Linux computer\u0007")]))
    let .ok actDone := OrbBin.Json.parseBytes rAct.body | throw (IO.userError "parse actDone")
    assertTrue "activate transitions transfer to activated" (rAct.status == 200 && actDone.fieldStr? "phase" == some "activated")

    -- Verify mission placement updated to client (`This computer`) and GET reflects new source!
    let .ok mRows ← execParamQuery store.missionsDb
      "SELECT placement_kind, tags, working_directory, backend, placement_revision FROM missions WHERE id=?1;" #[midNode]
      | throw (IO.userError "select mission after activate")
    assertTrue "activated client transfer updates placement_kind=client, clears remote-node tag, bumps placement_revision"
      (mRows.size > 1 &&
       cell mRows[1]! 0 == "client" &&
       (cell mRows[1]! 1 |>.splitOn "remote-node:").length == 1 &&
       cell mRows[1]! 2 == "/Users/thomas/orb/m1" &&
       cell mRows[1]! 3 == "claudecode" &&
       cell mRows[1]! 4 == "1")
    -- Other devices name it by the label the receiving computer sent (1 Dec 2026 e2e: it was lost).
    assertTrue "a move to a client records its device, its label and the client placement tag"
      ((cell mRows[1]! 1 |>.splitOn "\"client-device-label:Linux computer\"").length == 2 &&
       (cell mRows[1]! 1 |>.splitOn "\"client-device:dddddddd-1111-4222-8333-444444444444\"").length == 2 &&
       (cell mRows[1]! 1 |>.splitOn "\"placement:client\"").length == 2)

    let rGetAfter ← dispatch "GET" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs ""
    let .ok viewAfter := OrbBin.Json.parseBytes rGetAfter.body | throw (IO.userError "parse viewAfter")
    assertTrue "GET after activation reports source=client:dddddddd-1111-4222-8333-444444444444"
      ((viewAfter.field? "source").bind (·.fieldStr? "kind") == some "client" &&
       (viewAfter.field? "source").bind (·.fieldStr? "id") == some "dddddddd-1111-4222-8333-444444444444")

    -- Cancel already-activated transfer fails with 409
    let rCancelDone ← dispatch "POST" s!"/api/control/missions/{midNode}/machine-transfer" adminHdrs
      (renderCompact (.obj #[("op", .str "cancel"), ("transfer_id", .str tid1)]))
    assertTrue "cancel of activated transfer returns 409" (rCancelDone.status == 409)

    -- 3. Full Core workspace transfer (`inventory` -> `snapshot` -> `read` -> `cancel`)
    let rPrepCore ← dispatch "POST" s!"/api/control/missions/{midCore}/machine-transfer" adminHdrs
      "{\"op\":\"prepare\",\"light\":false,\"destination\":{\"kind\":\"client\",\"id\":\"dddddddd-1111-4222-8333-444444444444\"},\"client_id\":\"dddddddd-1111-4222-8333-444444444444\"}"
    let .ok actCore := OrbBin.Json.parseBytes rPrepCore.body | throw (IO.userError "parse actCore")
    let tid2 := (actCore.fieldStr? "id").getD ""
    assertTrue "full core transfer starts in preparing phase" (rPrepCore.status == 200 && actCore.fieldStr? "phase" == some "preparing")

    let rInv ← dispatch "POST" s!"/api/control/missions/{midCore}/machine-transfer" adminHdrs
      (renderCompact (.obj #[("op", .str "files"), ("transfer_id", .str tid2), ("side", .str "source"),
                             ("operation", .obj #[("op", .str "inventory")])]))
    assertTrue "core source inventory returns 200 with hello.txt"
      (rInv.status == 200 && ((String.fromUTF8? rInv.body).getD "" |>.splitOn "hello.txt").length > 1)

    let rSnap ← dispatch "POST" s!"/api/control/missions/{midCore}/machine-transfer" adminHdrs
      (renderCompact (.obj #[("op", .str "files"), ("transfer_id", .str tid2), ("side", .str "source"),
                             ("operation", .obj #[("op", .str "snapshot")])]))
    let .ok actSnap := OrbBin.Json.parseBytes rSnap.body | throw (IO.userError "parse actSnap")
    let snapFiles := ((actSnap.field? "manifest").bind (·.fieldArr? "files")).getD #[]
    assertTrue "core source snapshot merges hello.txt + conversation.txt and moves phase to snapshotted"
      (rSnap.status == 200 &&
       actSnap.fieldStr? "phase" == some "snapshotted" &&
       snapFiles.any (fun f => f.fieldStr? "path" == some "hello.txt") &&
       snapFiles.any (fun f => f.fieldStr? "path" == some (OrbCore.MachineTransfer.conversationRelPath tid2)))

    let rCancel2 ← dispatch "POST" s!"/api/control/missions/{midCore}/machine-transfer" adminHdrs
      (renderCompact (.obj #[("op", .str "cancel"), ("transfer_id", .str tid2)]))
    let .ok actCancel2 := OrbBin.Json.parseBytes rCancel2.body | throw (IO.userError "parse actCancel2")
    assertTrue "cancel active transfer transitions phase to cancelled"
      (rCancel2.status == 200 && actCancel2.fieldStr? "phase" == some "cancelled")

    -- 5. Harness transfer of the conversation now on this computer (1 Dec 2026: the fork's first
    --    turn reached the new agent without the conversation). Fork it to another agent, then
    --    begin its first run on this computer with no harness session: the receipt's prompt
    --    carries the earlier turns. A run that resumes its own session gets the prompt unchanged.
    let rFork ← dispatch "POST" s!"/api/control/missions/{midNode}/fork" adminHdrs
      "{\"backend\":\"codex\",\"model_override\":\"\",\"model_effort\":\"\",\"idempotency_key\":\"mt-fork-1\"}"
    let .ok forkJv := OrbBin.Json.parseBytes rFork.body | throw (IO.userError "parse fork")
    let forkId := (forkJv.fieldStr? "id").getD ""
    assertTrue s!"fork of the client conversation succeeds ({rFork.status})" (rFork.status < 300 && !forkId.isEmpty)
    let clientUuid := "dddddddd-1111-4222-8333-444444444444"
    let rBegin ← dispatch "POST" s!"/api/control/missions/{forkId}/client-run" adminHdrs
      (renderCompact (.obj #[("op", .str "begin"), ("client_id", .str clientUuid),
                             ("prompt", .str "What did I ask you to do?")]))
    let .ok beginJv := OrbBin.Json.parseBytes rBegin.body | throw (IO.userError "parse begin")
    let delivered := (beginJv.fieldStr? "prompt").getD ""
    assertTrue "a fresh session on the fork receives the earlier conversation"
      (rBegin.status == 200 && (delivered.splitOn "Move me to This computer").length > 1 &&
       (delivered.splitOn "Ready to move!").length > 1 && delivered.endsWith "What did I ask you to do?")
    let rResume ← dispatch "POST" s!"/api/control/missions/{forkId}/client-run" adminHdrs
      (renderCompact (.obj #[("op", .str "begin"), ("client_id", .str clientUuid),
                             ("prompt", .str "And then?"), ("session_id", .str "sess-1")]))
    let .ok resumeJv := OrbBin.Json.parseBytes rResume.body | throw (IO.userError "parse resume")
    assertTrue "a resumed session gets the prompt unchanged"
      (rResume.status == 200 && resumeJv.fieldStr? "prompt" == some "And then?")

    -- 6. Client-placed messages & `resume` sent via Core queue in `remote_message_queue` and are
    --    served to the owning computer's `orb-locald` via `/api/control/client-inbox` and `client-run`.
    let otherUuid := "eeeeeeee-1111-4222-8333-444444444444"
    checkClientSettlement store.missionsDb forkId clientUuid beginJv resumeJv fun route =>
      dispatch "POST" s!"/api/control/missions/{forkId}/{route}" adminHdrs
    checkClientAnswers store.missionsDb forkId clientUuid fun route =>
      dispatch "POST" s!"/api/control/missions/{forkId}/{route}" adminHdrs
    discard <| execParamQuery store.missionsDb
      "UPDATE missions SET tags=?2 WHERE id=?1;"
      #[forkId, s!"[\"pr-writer\",\"placement:client\",\"client-device:{clientUuid}\"]"]
    let rSendCore ← dispatch "POST" "/api/control/message" adminHdrs
      (renderCompact (.obj #[
        ("mission_id", .str forkId),
        ("content", .str "Hello from Core to orb-locald"),
        ("client_message_id", .str "cmsg-11111111-2222-4333-8444-555555555555")
      ]))
    let .ok sendCoreJv := OrbBin.Json.parseBytes rSendCore.body | throw (IO.userError "parse sendCore")
    assertTrue "POST /api/control/message queues follow-up for client-placed mission"
      (rSendCore.status == 200 && sendCoreJv.fieldBool? "queued" == some true &&
       sendCoreJv.fieldBool? "message_accepted" == some true)
    let rOtherInbox ← dispatch "POST" "/api/control/client-inbox" adminHdrs
      (renderCompact (.obj #[("op", .str "inbox_all"), ("client_id", .str otherUuid)]))
    let .ok otherInboxJv := OrbBin.Json.parseBytes rOtherInbox.body | throw (IO.userError "parse otherInbox")
    assertTrue "another computer does not receive this computer's client inbox message"
      (rOtherInbox.status == 200 && ((otherInboxJv.fieldArr? "messages").getD #[]).isEmpty)
    let rMyInbox ← dispatch "POST" "/api/control/client-inbox" adminHdrs
      (renderCompact (.obj #[("op", .str "inbox_all"), ("client_id", .str clientUuid)]))
    let .ok myInboxJv := OrbBin.Json.parseBytes rMyInbox.body | throw (IO.userError "parse myInbox")
    let myMsgs := (myInboxJv.fieldArr? "messages").getD #[]
    assertTrue "owning computer receives queued message from /api/control/client-inbox"
      (rMyInbox.status == 200 && myMsgs.size == 1 &&
       myMsgs[0]!.fieldStr? "id" == some "cmsg-11111111-2222-4333-8444-555555555555" &&
       myMsgs[0]!.fieldStr? "target_mission_id" == some forkId &&
       myMsgs[0]!.fieldStr? "content" == some "Hello from Core to orb-locald")
    let rAck ← dispatch "POST" "/api/control/client-inbox" adminHdrs
      (renderCompact (.obj #[
        ("op", .str "received"),
        ("client_id", .str clientUuid),
        ("message_id", .str "cmsg-11111111-2222-4333-8444-555555555555")
      ]))
    assertTrue "received acknowledgement succeeds" (rAck.status == 200)
    let rAfterAck ← dispatch "POST" "/api/control/client-inbox" adminHdrs
      (renderCompact (.obj #[("op", .str "inbox_all"), ("client_id", .str clientUuid)]))
    let .ok afterAckJv := OrbBin.Json.parseBytes rAfterAck.body | throw (IO.userError "parse afterAck")
    assertTrue "acknowledged message is not redelivered"
      (rAfterAck.status == 200 && ((afterAckJv.fieldArr? "messages").getD #[]).isEmpty)
    let rCoreResume ← dispatch "POST" s!"/api/control/missions/{forkId}/resume" adminHdrs "{}"
    assertTrue "POST /api/control/missions/:id/resume queues resume turn for interrupted client mission"
      (rCoreResume.status == 200)
    let rResumeInbox ← dispatch "POST" s!"/api/control/missions/{forkId}/client-run" adminHdrs
      (renderCompact (.obj #[("op", .str "inbox_all"), ("client_id", .str clientUuid)]))
    let .ok resumeInboxJv := OrbBin.Json.parseBytes rResumeInbox.body | throw (IO.userError "parse resumeInbox")
    let resumeMsgs := (resumeInboxJv.fieldArr? "messages").getD #[]
    assertTrue "client-run inbox_all delivers the interrupted resume prompt"
      (rResumeInbox.status == 200 && resumeMsgs.size == 1 &&
       (((resumeMsgs[0]!.fieldStr? "content").getD "").splitOn "Your previous turn was interrupted").length > 1)
    -- Reopening switches the default resume prompt to "Continue.". Exercise
    -- this transition only after verifying delivery from the interrupted state.
    checkIdleMonitor store.missionsDb forkId <|
      dispatch "POST" s!"/api/control/missions/{forkId}/status" adminHdrs
        (renderCompact (.obj #[("status", .str "awaiting_user")]))
  finally
    unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
    unsetenvVar "SANDBOXED_REMOTE_NODES"
    unsetenvVar "MT_T1"
    unsetenvVar "MT_T2"
    closeManagedComputeStore mc
    closeCoreStore store
    discard <| (IO.Process.output { cmd := "rm", args := #["-rf", root] }).toBaseIO

end OrbCore.MachineTransferTests
