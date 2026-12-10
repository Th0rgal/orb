import OrbCore.Control

/-! `POST /api/control/missions/:id/force-slot` ("Run now"): the route is served and authorized
    like other mission operations; a mission whose job is queued on a full node starts in the
    node's one operator slot (Core signs a `job:force` lease and calls `POST /jobs/:id/force`);
    the reply is the mission as `GET` returns it, with `remote_job.forced`; the idempotency key
    replays without a second node call; a second bypass on the same node, a mission that is not
    queued and an agent caller are refused before the node is asked; a node refusal withdraws
    Core's reservation. -/

namespace OrbCore.ForceSlotTests

open LeanSys.Posix LeanSys.Http
open OrbBin.Json OrbBin.PosixExt
open OrbCore.Store OrbCore.RemoteFleetAndRelay OrbCore.RemoteDispatch OrbCore.Control

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"force slot: {label}")

private def contains (hay needle : String) : Bool := (hay.splitOn needle).length > 1

private def midQueued : String := "5f0c2b1e-0000-4000-8000-000000000001"
private def midQueued2 : String := "5f0c2b1e-0000-4000-8000-000000000002"
private def midRefused : String := "5f0c2b1e-0000-4000-8000-000000000003"
private def midRunning : String := "5f0c2b1e-0000-4000-8000-000000000004"

def run (root : String) : IO Unit := do
  let workDir := s!"{root}/force-slot"
  IO.FS.createDirAll workDir
  let .ok store ← openCoreStore s!"{workDir}/store" 0 "prod"
    | throw (IO.userError "force slot: open store")
  ensureDurableJobsTable store
  let sql (q : String) (params : Array String) : IO Unit := do
    match ← execParamQuery store.missionsDb q params with
    | .ok _ => pure ()
    | .error e => throw (IO.userError s!"force slot: {q}: {e}")
  sql "INSERT INTO users(id,username,password_hash,role) VALUES('fs-admin','fsadmin','synthetic-hash','admin');" #[]
  sql "INSERT INTO users(id,username,password_hash,role) VALUES('fs-owner','fsowner','synthetic-hash','member');" #[]
  sql "INSERT INTO users(id,username,password_hash,role) VALUES('fs-other','fsother','synthetic-hash','member');" #[]
  let jobs : Array (String × String × String) := #[
    (midQueued, "job-fs-1", "queued"), (midQueued2, "job-fs-2", "queued"),
    (midRefused, "job-fs-3", "queued"), (midRunning, "job-fs-4", "running")]
  for (mid, job, state) in jobs do
    sql ("INSERT INTO missions(id,title,status,backend,working_directory,owner_user_id,placement_kind,placement_job_id) " ++
      "VALUES(?1,'queued on node','active','codex','','fs-owner','remote',?2);") #[mid, job]
    sql ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
      "VALUES(?1,?2,'fsnode',?3,'{}','2026-12-10T00:00:00Z','2026-12-10T00:00:00Z');") #[job, mid, state]

  -- Fake node: `POST /jobs/:id/force` accepts, except `job-fs-3`, which answers like a node whose
  -- own operator slot is taken.
  let .ok (listenFd, nodePort) ← tcpListen "127.0.0.1" 0 16
    | throw (IO.userError "force slot: tcpListen failed")
  let stopRef ← IO.mkRef false
  let seenRef ← IO.mkRef (#[] : Array (String × JVal))
  let mockTask ← IO.asTask (prio := .dedicated) do
    while !(← stopRef.get) do
      match ← tcpAcceptPoll listenFd 40 with
      | .error _ => pure ()
      | .ok cfd =>
        match ← readHttpRequestFromFd cfd none 2000 with
        | .error _ => discard <| closeFd cfd
        | .ok req =>
          let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
          seenRef.modify (·.push (s!"{req.method} {req.path}", jv))
          let (stLine, body) : String × String :=
            if req.path == "/jobs/job-fs-3/force" then
              ("409 Conflict", "Force-start slot is already in use on this node")
            else
              ("200 OK", "{\"state\":\"queued\",\"forced\":true}")
          let b := body.toUTF8
          let wire := (s!"HTTP/1.1 {stLine}\r\nContent-Type: application/json\r\nContent-Length: {b.size}\r\nConnection: close\r\n\r\n").toUTF8 ++ b
          discard <| writeAll cfd wire false
          discard <| closeFd cfd
    discard <| closeFd listenFd
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES" s!"fsnode=http://127.0.0.1:{nodePort}|ORB_FORCE_SLOT_TEST_TOKEN"
  OrbBin.PosixExt.setenvVar "ORB_FORCE_SLOT_TEST_TOKEN" "force-slot-test-token"

  let now : UInt64 := 1765324800
  let st : CoreAppState := {
    bootstrapAdminId := "fs-admin",
    cfg := { jwtSecret := "synthetic-force-slot-jwt-secret-0123456789" }, store := store,
    searchIdx? := none, managedRef := ← IO.mkRef {}, chainsRef := ← IO.mkRef #[],
    proxyCooldownsRef := ← IO.mkRef #[], seqRef := ← IO.mkRef 1 }
  let ownerJwt := mintSessionTokenV2 st.cfg.jwtSecret "fs-owner" "member" 1 (now + 600)
  let otherJwt := mintSessionTokenV2 st.cfg.jwtSecret "fs-other" "member" 1 (now + 600)
  let post (mid token idemKey : String) : IO (Nat × String) := do
    let auth := if token.isEmpty then "" else s!"Authorization: Bearer {token}\r\n"
    let idem := if idemKey.isEmpty then "" else s!"Idempotency-Key: {idemKey}\r\n"
    let wire := s!"POST /api/control/missions/{mid}/force-slot HTTP/1.1\r\nHost: localhost\r\n{auth}{idem}Content-Length: 0\r\n\r\n"
    let .ok request := parseRequest wire.toUTF8 none | throw (IO.userError "force slot: HTTP fixture")
    let .ok response ← dispatchCoreRequest st request now | throw (IO.userError "force slot: HTTP dispatch")
    return (response.status, (String.fromUTF8? response.body).getD "")
  let forcedFlag (job : String) : IO Bool := do
    let .ok rows ← execParamQuery store.missionsDb
        ("SELECT " ++ operatorForcedJobSql ++ " FROM remote_node_jobs WHERE job_id=?1;") #[job]
      | return false
    return rows.size > 1 && (rows[1]!.getD 0 "") == "1"
  let nodeCalls : IO Nat := return (← seenRef.get).size

  try
    -- Served and authorized: no session is 401; a member who cannot see the mission gets 404.
    check ((← post midQueued "" "").1 == 401) "unauthenticated request is refused"
    let (otherSt, _) ← post midQueued otherJwt ""
    check (otherSt == 404 || otherSt == 403) s!"another member cannot force someone else's mission ({otherSt})"
    check ((← nodeCalls) == 0 && !(← forcedFlag "job-fs-1")) "refused callers reach no node and reserve nothing"

    -- Not queued: a running job is refused with a reason, before the node is asked.
    let (runSt, runBody) ← post midRunning ownerJwt ""
    check (runSt == 409 && contains runBody "not_waiting_for_slot") s!"running mission is not waiting ({runSt} {runBody})"

    -- An agent pass never takes the operator slot.
    match ← forceQueuedRemoteJobForMission store none none midQueued true now with
    | .error (403, "operator_required", _) => pure ()
    | _ => check false "agent caller is refused by orb_slot_bypass_step"
    check ((← nodeCalls) == 0) "agent refusal reaches no node"

    -- The owner starts the queued mission in the operator slot.
    let (okSt, okBody) ← post midQueued ownerJwt "fs-key-1"
    check (okSt == 200) s!"queued mission starts via the bypass ({okSt} {okBody})"
    let okJv := (OrbBin.Json.parse okBody).toOption.getD .null
    check (okJv.fieldStr? "id" == some midQueued &&
      ((okJv.field? "remote_job").bind (·.fieldBool? "forced")) == some true)
      s!"reply is the mission with remote_job.forced ({okBody})"
    let seen ← seenRef.get
    check (seen.size == 1) s!"one node call ({seen.size})"
    let (callLine, callBody) := seen[0]!
    let wantLease := signRemoteNodeLeaseToken "force-slot-test-token" midQueued "fsnode" "job:force" (now + 300)
      (some "job-fs-1") "fs-owner" "member" none
    check (callLine == "POST /jobs/job-fs-1/force" && callBody.fieldStr? "mission_id" == some midQueued &&
      callBody.fieldStr? "lease_token" == some wantLease)
      s!"node receives a job:force lease bound to the mission and job ({callLine})"
    check (← forcedFlag "job-fs-1") "Core records the operator reservation"

    -- The same idempotency key replays the answer without asking the node again.
    let (replaySt, replayBody) ← post midQueued ownerJwt "fs-key-1"
    check (replaySt == 200 && replayBody == okBody && (← nodeCalls) == 1) "idempotency key replays"
    -- A fresh click on the forced mission is refused: it no longer waits.
    let (againSt, againBody) ← post midQueued ownerJwt "fs-key-2"
    check (againSt == 409 && contains againBody "not_waiting_for_slot") s!"already forced ({againSt} {againBody})"

    -- A second bypass on the same node is refused while the first forced job is live.
    let (busySt, busyBody) ← post midQueued2 ownerJwt "fs-key-3"
    check (busySt == 409 && contains busyBody "force_slot_busy" && (← nodeCalls) == 1 && !(← forcedFlag "job-fs-2"))
      s!"second concurrent bypass refused before the node ({busySt} {busyBody})"

    -- Once the forced job ends, the slot is free again; a node refusal withdraws the reservation.
    sql "UPDATE remote_node_jobs SET state='succeeded' WHERE job_id='job-fs-1';" #[]
    let (nodeBusySt, nodeBusyBody) ← post midRefused ownerJwt ""
    check (nodeBusySt == 409 && contains nodeBusyBody "force_slot_busy" && (← nodeCalls) == 2 &&
      !(← forcedFlag "job-fs-3")) s!"node refusal is reported and released ({nodeBusySt} {nodeBusyBody})"
    let (secondSt, _) ← post midQueued2 ownerJwt ""
    check (secondSt == 200 && (← nodeCalls) == 3 && (← forcedFlag "job-fs-2")) s!"freed slot admits the next bypass ({secondSt})"
  finally
    stopRef.set true
    discard <| IO.wait mockTask
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
    OrbBin.PosixExt.unsetenvVar "ORB_FORCE_SLOT_TEST_TOKEN"
    closeCoreStore store

end OrbCore.ForceSlotTests
