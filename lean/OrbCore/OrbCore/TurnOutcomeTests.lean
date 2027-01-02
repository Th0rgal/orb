/-
  A turn that ends with no output is a failure, retried a bounded number of
  times and then `failed`; a mission whose first turn cannot be dispatched is
  not created `active`. Remote dispatch uses a loopback node fixture.
-/
import OrbCore.Control
import OrbCore.CloudHttpAndWorkerTests
import OrbCore.Spec.SyncDelta
import OrbCore.Spec.TranscriptLattice

namespace OrbCore.TurnOutcomeTests
open OrbBin.Json OrbBin.Sqlite OrbBin.PosixExt
open OrbCore.Store OrbCore.Control OrbCore.R7Core OrbCore.Proxy OrbCore.Managed
open OrbCore.RemoteDispatch OrbCore.MemoryAndCloud OrbCore.QueueCont

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"turn outcome: {label}")

private def stateTagOf (s : String) : UInt8 :=
  match s.trimAscii.toString.toLower with
  | "" | "queued" | "pending" | "accepted" => 0
  | "running" | "dispatching" | "in_progress" => 1
  | "completed" | "succeeded" | "settled" => 2
  | "failed" | "rejected" | "cancelled" | "canceled" => 3
  | "reconciliation_required" | "uncertain" => 4
  | _ => 5

private def acceptedTagOf (receipt : JVal) : UInt8 :=
  let v := (receipt.field? "accepted").orElse (fun _ => (receipt.fieldOrNull "error").field? "accepted") |>.getD .null
  match v with
  | .null => 0
  | .bool true => 1
  | .bool false => 2
  | .str s =>
    match s.trimAscii.toString.toLower with
    | "yes" | "true" => 1
    | "no" | "false" => 2
    | "unknown" => 3
    | _ => 4
  | _ => 4

private def verifyReceiptWord (receipt : JVal) (transportDropped : Bool := false) : UInt32 :=
  let stateRaw := ((receipt.fieldStr? "state").orElse (fun _ => receipt.fieldStr? "status")).getD ""
  let statusRaw := ((receipt.fieldStr? "status").orElse (fun _ => receipt.fieldStr? "state")).getD ""
  let stTag := stateTagOf stateRaw
  let hasErr := match receipt.field? "error" with | some .null | none => false | some _ => true
  let hasRes : UInt8 := match receipt.field? "result" with | some .null | none => 0 | some _ => if hasErr then 0 else 1
  let accTag := acceptedTagOf receipt
  let base := stateTagOf statusRaw
  let rsTag : UInt8 :=
    if base == 0 && statusRaw.isEmpty then
      if accTag == 3 then 4 else if hasErr || accTag == 2 then 3 else if hasRes == 1 then 2 else 0
    else if base == 2 && hasErr then 3 else base
  let stClean : UInt8 := if stTag ≤ 4 then stTag else 3
  OrbBin.Spec.verifyMcpActionOutcome rsTag accTag stClean (if transportDropped then 1 else 0) hasRes

private def cellOf (db : SqliteDb) (sql : String) (params : Array String := #[]) : IO String := do
  let .ok rows ← execParamQuery db sql params | throw (IO.userError s!"query failed: {sql}")
  return (rows[1]?.bind (·[0]?)).getD ""

private def mockNodeReply (fd : LeanSys.Posix.Fd) (status body : String) : IO Unit := do
  let response := s!"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}"
  let .ok _ ← LeanSys.Posix.writeAll fd response.toUTF8 | throw (IO.userError "Goal mock node reply failed")

private def withMockNodeRequest (fd : LeanSys.Posix.Fd) (f : LeanSys.Posix.Fd → LeanSys.Http.HttpRequest → IO Unit) : IO Unit := do
  let .ok conn ← LeanSys.Posix.tcpAcceptPoll fd 5000 | throw (IO.userError "Goal mock node accept failed")
  try
    let .ok req ← readCoreHttpRequestFromFd conn | throw (IO.userError "Goal mock node read failed")
    f conn req
  finally
    discard <| LeanSys.Posix.closeFd conn

private def seedPlanLoan (store : CoreStore) (mid jid : String) : IO Unit := do
  OrbCore.GoogleAiPlanAccounts.update store.rootDir fun st =>
    ({ st with leases := st.leases.push {
       mission := mid, jobId := jid, account := "fixture",
       harness := "pi", tokenSha := "fixture-" ++ jid, startedAt := 1, expires := 4102444800 } }, ())

private def hasPlanLoan (store : CoreStore) (mid jid : String) : IO Bool := do
  return (← OrbCore.GoogleAiPlanAccounts.load store.rootDir).leases.any
    (fun l => l.mission == mid && l.jobId == jid)

/-- A missing enrollment token can mean a transient failure. Both ledgers
    and the turn stay owned until the current boot has a definitive loss receipt. -/
def verifyManagedWorkerLoss (root : String) : IO Unit := do
  let .ok store ← openCoreStore s!"{root}/loss-core" | throw (IO.userError "managed loss core fixture")
  let sup ← newRemoteJobSupervisor "managed-loss-test" false
  let .ok mc ← openManagedComputeStore s!"{root}/remote-loss.db" | throw (IO.userError "managed loss fixture")
  try
    let machineId := "missing-worker"
    let node := s!"managed-{machineId}"
    discard <| fenceInterruptedRemoteSubmissions store
    let mid := "managed-loss-mission"
    let job := "managed-loss-job"
    let insert := fun db sql args => do
      if let .error reason ← execParamQuery db sql args then throw (IO.userError s!"managed loss fixture insert: {reason}")
    insert mc.db
      ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
       "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,provider_id) " ++
       "VALUES(?1,'worker','leanci','small','stopped',?2,10,0,0,2,0,'mission',?2,2,0,'provider-worker');") #[machineId,mid]
    insert store.missionsDb
      "INSERT INTO missions(id,status,run_generation,placement_job_id,placement_kind) VALUES(?1,'active',3,?2,'managed');" #[mid,job]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "loss-run" mid "3" "running" "" job "t0" true job node
      | throw (IO.userError "managed loss fixture run")
    insert store.missionsDb
      "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES(?1,?2,?3,'unreachable','t0');" #[job,mid,node]
    insert store.projectsDb
      "INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,updated_at) VALUES(?1,?2,?3,'mission','unreachable','t0','t0');" #[job,mid,node]
    let receipt := fun epoch state observed => insert mc.db
      ("INSERT OR REPLACE INTO managed_expirations(machine_id,boot_epoch,provider_id,expires_at_sec,state,observed_state) " ++
       "VALUES(?1,?2,'provider-worker',100,?3,?4);") #[machineId,epoch,state,observed]
    seedPlanLoan store mid job
    receipt "1" "completed" "reaped"
    receipt "2" "pending" "reaped"
    spawnRemoteJobPoller store (some mc) none none sup root mid "codex" node job ""
    IO.sleep 900
    check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]) == "active")
      "stale boot and unverified loss preserve the turn"
    receipt "2" "completed" "archived"
    IO.sleep 600
    check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]) == "active")
      "recoverable archived disk keeps the job"
    check (← hasPlanLoan store mid job) "transient loss retains the plan grant"
    receipt "2" "completed" "reaped"
    for _ in [:100] do
      if (← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]) == "interrupted" then break
      IO.sleep 50
    check ((← cellOf store.missionsDb "SELECT terminal_reason FROM missions WHERE id=?1;" #[mid]) == "managed_worker_lost" &&
      (← cellOf store.missionsDb "SELECT execution_state FROM mission_runs WHERE mission_id=?1;" #[mid]) == "terminal" &&
      (← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[job]) == "lost" &&
      (← cellOf store.projectsDb "SELECT state FROM remote_jobs WHERE job_id=?1;" #[job]) == "lost")
      "confirmed managed worker loss settles its job, run and owner"
    for _ in [:100] do
      if !(← hasPlanLoan store mid job) then break
      IO.sleep 20
    check (!(← hasPlanLoan store mid job)) "confirmed attached loss releases its plan grant"
    seedPlanLoan store mid job
    recoverLostPlanGrants store
    check (!(← hasPlanLoan store mid job)) "restart recovers a crash after the loss commit"
    seedPlanLoan store mid job
    -- An older callback may still own the same handle after recovery of a newer generation.
    insert store.missionsDb "UPDATE missions SET status='active',run_generation=4 WHERE id=?1;" #[mid]
    insert store.missionsDb "UPDATE remote_node_jobs SET state='running' WHERE job_id=?1;" #[job]
    insert store.projectsDb "UPDATE remote_jobs SET state='running',finished_at=NULL WHERE job_id=?1;" #[job]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "next-run" mid "4" "running" "" job "t1" true job node
      | throw (IO.userError "managed loss fixture replacement")
    let resolveLoss := fun gen => settleLostRemoteJob store mid job "managed_worker_lost" "t2" gen
    check ((← resolveLoss 3).toOption == some false &&
      (← cellOf store.missionsDb "SELECT execution_state FROM mission_runs WHERE id='next-run';") == "running" &&
      (← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[job]) == "running" &&
      (← cellOf store.projectsDb "SELECT state FROM remote_jobs WHERE job_id=?1;" #[job]) == "running")
      "stale callback cannot settle a handle reused for a later generation"
    insert store.projectsDb "UPDATE remote_jobs SET state='succeeded' WHERE job_id=?1;" #[job]
    check ((← resolveLoss 4).toOption == some false &&
      (← cellOf store.projectsDb "SELECT state FROM remote_jobs WHERE job_id=?1;" #[job]) == "succeeded" &&
      (← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]) == "active")
      "existing success evidence takes precedence over a later loss observation"
    check (← hasPlanLoan store mid job) "neither an old handle nor conflicting success releases a live grant"
    -- An explicitly destroyed managed VM (phase_code=3, status='destroyed') has no
    -- managed_expirations row, yet its unreachable remote jobs must still settle.
    let dMachine := "destroyed-worker"
    let dNode := s!"managed-{dMachine}"
    let dMid := "managed-destroyed-mission"
    let dJob := "managed-destroyed-job"
    insert mc.db
      ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
       "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,provider_id) " ++
       "VALUES(?1,'destroyed-worker','boat','xlarge','destroyed',?2,60,0,0,1,0,'mission',?2,3,0,'bx_destroyed');") #[dMachine, dMid]
    insert store.missionsDb
      "INSERT INTO missions(id,status,run_generation,placement_job_id,placement_kind) VALUES(?1,'active',2,?2,'managed');" #[dMid, dJob]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "destroyed-run" dMid "2" "running" "" dJob "t0" true dJob dNode
      | throw (IO.userError "managed destroyed fixture run")
    insert store.missionsDb
      "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES(?1,?2,?3,'unreachable','t0');" #[dJob, dMid, dNode]
    insert store.projectsDb
      "INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,updated_at) VALUES(?1,?2,?3,'mission','unreachable','t0','t0');" #[dJob, dMid, dNode]
    spawnRemoteJobPoller store (some mc) none none sup root dMid "claudecode" dNode dJob ""
    for _ in [:100] do
      if (← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[dMid]) == "interrupted" then break
      IO.sleep 50
    check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[dMid]) == "interrupted" &&
      (← cellOf store.missionsDb "SELECT terminal_reason FROM missions WHERE id=?1;" #[dMid]) == "managed_worker_lost" &&
      (← cellOf store.missionsDb "SELECT execution_state FROM mission_runs WHERE mission_id=?1;" #[dMid]) == "terminal" &&
      (← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[dJob]) == "lost" &&
      (← cellOf store.projectsDb "SELECT state FROM remote_jobs WHERE job_id=?1;" #[dJob]) == "lost")
      "explicitly destroyed managed VM settles unreachable job without expiration row"
    -- An active mission whose placement_job_id is already cancelled in remote_node_jobs
    -- must be settled on startup reconciliation instead of staying active forever.
    let cMid := "managed-cancelled-orphan-mission"
    let cJob := "managed-cancelled-orphan-job"
    insert store.missionsDb
      "INSERT INTO missions(id,status,run_generation,placement_job_id,placement_kind) VALUES(?1,'active',1,?2,'managed');" #[cMid, cJob]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "cancelled-orphan-run" cMid "1" "running" "" cJob "t0" true cJob dNode
      | throw (IO.userError "cancelled orphan fixture run")
    insert store.missionsDb
      "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES(?1,?2,?3,'cancelled','t0');" #[cJob, cMid, dNode]
    let lMid := "managed-lost-orphan"
    let lJob := "managed-lost-job"
    insert store.missionsDb
      "INSERT INTO missions(id,status,run_generation,placement_job_id) VALUES(?1,'active',1,?2);" #[lMid,lJob]
    let .ok _ ← insertMissionRun store.missionsDb "lost-orphan-run" lMid "1" "running" "" lJob "t0"
      | throw (IO.userError "lost orphan fixture run")
    insert store.missionsDb
      "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES(?1,?2,?3,'lost','t0');" #[lJob,lMid,dNode]
    seedPlanLoan store lMid lJob
    seedPlanLoan store lMid "replacement"
    -- REG-035: a job whose run is already over is still closed when its machine is gone.
    -- `stopped`: the silent-turn watchdog ended the run before the node confirmed the stop.
    -- `replaced`: a newer turn owns the mission, and Core restarted.
    for (mid, job, status, jobState, gen) in #[
        ("managed-stopped-mission", "managed-stopped-job", "interrupted", "cancel_requested", "1"),
        ("managed-replaced-mission", "managed-replaced-job", "active", "unreachable", "2")] do
      insert store.missionsDb
        ("INSERT INTO missions(id,status,terminal_reason,run_generation,placement_job_id,placement_kind) " ++
         "VALUES(?1,?2,'hung_run',CAST(?3 AS INTEGER),?4,'managed');")
        #[mid, status, gen, if gen == "1" then job else "managed-newer-job"]
      let .ok _ ← store.missionsDb.mu.atomically do
        insertMissionRunUnlocked store.missionsDb s!"{job}-run" mid "1" "terminal" "hung_run" job "t0" true job dNode
        | throw (IO.userError "finished run fixture")
      insert store.missionsDb
        ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at,payload_json) " ++
         "VALUES(?1,?2,?3,?4,'t0',json_object('proxy_token_sha256',?5));") #[job, mid, dNode, jobState, missionProxyTokenSha256 job]
      insert store.missionsDb
        ("INSERT INTO mission_proxy_tokens(token_sha256,mission_id,owner_user_id,expires_at_epoch,revoked) " ++
         "VALUES(?1,?2,'alice',9999999999,0);") #[missionProxyTokenSha256 job, mid]
      -- The turn was cut off in the middle of a thought.
      insert store.missionsDb
        "INSERT INTO remote_log_offsets(job_id,published_offset,updated_at,terminal_code,answer_checkpoint) VALUES(?1,64,'t0','',?2);"
        #[job, renderCompact (.obj #[("mission", .str mid), ("job", .str job), ("generation", .str "1"), ("offset", .str "64"),
          ("text", .str ""), ("partial", .bool false), ("tool", .bool false), ("last_id", .str ""),
          ("thought", .str "an old thought"), ("thought_id", .str s!"{job}-thought")])]
      insert store.projectsDb
        "INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,updated_at) VALUES(?1,?2,?3,'mission',?4,'t0','t0');" #[job, mid, dNode, jobState]
    discard <| reattachActiveRemoteJobsOnStartup store (some mc) none none sup root
    for (mid, job, status) in #[
        ("managed-stopped-mission", "managed-stopped-job", "interrupted"),
        ("managed-replaced-mission", "managed-replaced-job", "active")] do
      for _ in [:200] do
        if (← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[job]) == "lost" then break
        IO.sleep 50
      let jobNow ← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[job]
      let ledgerNow ← cellOf store.projectsDb "SELECT state FROM remote_jobs WHERE job_id=?1;" #[job]
      check (jobNow == "lost" && ledgerNow == "lost")
        s!"{mid}: a job on a destroyed machine is closed although its run is over: {jobNow}/{ledgerNow}"
      check ((← cellOf store.missionsDb "SELECT status||':'||terminal_reason FROM missions WHERE id=?1;" #[mid]) == s!"{status}:hung_run" &&
        (← cellOf store.missionsDb "SELECT execution_state||':'||terminal_reason FROM mission_runs WHERE mission_id=?1;" #[mid]) == "terminal:hung_run")
        s!"{mid}: closing the job changes neither the mission nor the finished run"
      for _ in [:40] do
        if (← cellOf store.missionsDb "SELECT revoked FROM mission_proxy_tokens WHERE mission_id=?1;" #[mid]) == "1" then break
        IO.sleep 50
      let thoughts ← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='thinking';" #[mid]
      let revoked ← cellOf store.missionsDb "SELECT revoked FROM mission_proxy_tokens WHERE mission_id=?1;" #[mid]
      check (thoughts == "0" && revoked == "1")
        s!"{mid}: a closed job adds no thought to the mission and loses its token: thoughts={thoughts} revoked={revoked}"
    check (!(← hasPlanLoan store lMid lJob) && (← hasPlanLoan store lMid "replacement") &&
      (← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[lMid]) == "interrupted")
      "startup loss retires only the interrupted job's grant"
    check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[cMid]) == "cancelled" &&
      (← cellOf store.missionsDb "SELECT terminal_reason FROM missions WHERE id=?1;" #[cMid]) == "cancelled" &&
      (← cellOf store.missionsDb "SELECT execution_state FROM mission_runs WHERE mission_id=?1;" #[cMid]) == "terminal")
      "startup reconciliation settles active mission whose remote_node_jobs row is already cancelled"
    -- A-02: A direct-billed cancelled orphan with checkpointed native token usage must commit
    -- those counters on startup reconciliation before clearing answer_checkpoint, while
    -- proxied jobs and anonymous partial agy pages remain uncharged.
    let cuMid := "managed-cancelled-orphan-usage-mission"
    let cuJob := "managed-cancelled-orphan-usage-job"
    insert store.missionsDb
      ("INSERT INTO missions(id,status,backend,model_override,owner_user_id,run_generation,placement_job_id,placement_kind) " ++
       "VALUES(?1,'active','grok','grok-4','alice',1,?2,'managed');") #[cuMid, cuJob]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "cancelled-orphan-usage-run" cuMid "1" "running" "" cuJob "t0" true cuJob dNode
      | throw (IO.userError "cancelled orphan usage fixture run")
    insert store.missionsDb
      ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,updated_at) " ++
       "VALUES(?1,?2,?3,'cancelled',json_object('proxy_token_sha256',NULL),'t0');") #[cuJob, cuMid, dNode]
    let cuCheckpoint := renderCompact (.obj #[
      ("mission", .str cuMid), ("job", .str cuJob), ("generation", .str "1"), ("offset", .str "128"),
      ("text", .str "partial"), ("partial", .bool true), ("tool", .bool false), ("last_id", .str ""),
      ("activity", .bool true), ("session", .null), ("error", .null), ("model", .str "grok-4"),
      ("input", .nat 29), ("output", .nat 11), ("cached", .nat 5)
    ])
    insert store.missionsDb
      "INSERT INTO remote_log_offsets(job_id,published_offset,updated_at,terminal_code,answer_checkpoint) VALUES(?1,128,'t0','',?2);"
      #[cuJob, cuCheckpoint]
    let cpProxiedMid := "managed-cancelled-proxied-mission"
    let cpProxiedJob := "managed-cancelled-proxied-job"
    let proxiedDigest := missionProxyTokenSha256 "proxied-orphan-token"
    insert store.missionsDb
      ("INSERT INTO missions(id,status,backend,owner_user_id,run_generation,placement_job_id,placement_kind) " ++
       "VALUES(?1,'active','grok','alice',1,?2,'managed');") #[cpProxiedMid, cpProxiedJob]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "cancelled-proxied-run" cpProxiedMid "1" "running" "" cpProxiedJob "t0" true cpProxiedJob dNode
      | throw (IO.userError "cancelled proxied fixture run")
    insert store.missionsDb
      ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,updated_at) " ++
       "VALUES(?1,?2,?3,'cancelled',json_object('proxy_token_sha256',?4),'t0');") #[cpProxiedJob, cpProxiedMid, dNode, proxiedDigest]
    let cpProxiedCk := renderCompact (.obj #[
      ("mission", .str cpProxiedMid), ("job", .str cpProxiedJob), ("generation", .str "1"), ("offset", .str "64"),
      ("text", .str "p"), ("partial", .bool true), ("tool", .bool false), ("last_id", .str ""),
      ("activity", .bool true), ("session", .null), ("error", .null), ("model", .str "grok-4"),
      ("input", .nat 50), ("output", .nat 20), ("cached", .nat 0)
    ])
    insert store.missionsDb
      "INSERT INTO remote_log_offsets(job_id,published_offset,updated_at,terminal_code,answer_checkpoint) VALUES(?1,64,'t0','',?2);"
      #[cpProxiedJob, cpProxiedCk]
    let agyAnonMid := "managed-cancelled-agy-anon-mission"
    let agyAnonJob := "managed-cancelled-agy-anon-job"
    insert store.missionsDb
      ("INSERT INTO missions(id,status,backend,owner_user_id,run_generation,placement_job_id,placement_kind) " ++
       "VALUES(?1,'active','antigravity','alice',1,?2,'managed');") #[agyAnonMid, agyAnonJob]
    let .ok _ ← store.missionsDb.mu.atomically do
      insertMissionRunUnlocked store.missionsDb "cancelled-agy-anon-run" agyAnonMid "1" "running" "" agyAnonJob "t0" true agyAnonJob dNode
      | throw (IO.userError "cancelled agy anon fixture run")
    insert store.missionsDb
      ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,updated_at) " ++
       "VALUES(?1,?2,?3,'cancelled',json_object('proxy_token_sha256',NULL),'t0');") #[agyAnonJob, agyAnonMid, dNode]
    let agyAnonCk := renderCompact (.obj #[
      ("mission", .str agyAnonMid), ("job", .str agyAnonJob), ("generation", .str "1"), ("offset", .str "64"),
      ("text", .str "p"), ("partial", .bool true), ("tool", .bool false), ("last_id", .str ""),
      ("activity", .bool true), ("session", .null), ("error", .null), ("model", .str "gemini-3"),
      ("input", .nat 80), ("output", .nat 10), ("cached", .nat 0)
    ])
    insert store.missionsDb
      "INSERT INTO remote_log_offsets(job_id,published_offset,updated_at,terminal_code,answer_checkpoint) VALUES(?1,64,'t0','',?2);"
      #[agyAnonJob, agyAnonCk]
    discard <| reattachActiveRemoteJobsOnStartup store (some mc) none none sup root
    discard <| reattachActiveRemoteJobsOnStartup store (some mc) none none sup root
    check ((← cellOf store.missionsDb "SELECT status||':'||terminal_reason FROM missions WHERE id=?1;" #[cuMid]) == "cancelled:cancelled" &&
      (← cellOf store.missionsDb "SELECT answer_checkpoint FROM remote_log_offsets WHERE job_id=?1;" #[cuJob]) == "" &&
      (← cellOf store.missionsDb "SELECT inp||':'||outp||':'||cached FROM remote_usage_receipts WHERE mission_id=?1 AND job_id=?2 AND generation=1;" #[cuMid, cuJob]) == "29:11:5" &&
      (← cellOf store.missionsDb "SELECT COUNT(*)||':'||COALESCE(SUM(input_tokens),0)||':'||COALESCE(SUM(output_tokens),0)||':'||COALESCE(SUM(cache_read_tokens),0) FROM proxy_usage WHERE mission_id=?1;" #[cuMid]) == "1:29:11:5" &&
      (← cellOf store.missionsDb "SELECT COUNT(*) FROM proxy_usage WHERE mission_id IN (?1,?2);" #[cpProxiedMid, agyAnonMid]) == "0")
      "startup cancellation recovers direct-billed checkpointed native usage once before clearing checkpoint and skips proxied or anonymous agy checkpoints"
  finally
    closeCoreStore store
    closeManagedComputeStore mc

private def verifyPollResumeUsage (store : CoreStore) : IO Unit := do
  let db := store.missionsDb
  let mid := "m-resume-usage"
  let digest := missionProxyTokenSha256 "synthetic-poller-test"
  let insert := fun (jid payload : String) => do
    let .ok _ ← execParamQuery db
      "INSERT INTO remote_node_jobs(job_id,mission_id,state,payload_json) VALUES(?1,?2,'completed',?3);"
      #[jid, mid, payload] | throw (IO.userError "poll resume fixture")
    pure ()
  insert "j-proxy" (renderCompact (.obj #[("proxy_token_sha256", .str digest)]))
  insert "j-direct" (renderCompact (.obj #[("proxy_token_sha256", .null)]))
  insert "j-legacy" "{}"
  insert "j-invalid" (renderCompact (.obj #[("proxy_token_sha256", .str "bad")]))
  check ((← remotePollResume store mid "j-proxy") == (0, some ("sha256:" ++ digest)))
    "restart before first log retains proxy attribution"
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_log_offsets(job_id,published_offset) VALUES('j-proxy',72),('j-direct',87);"
    #[] | throw (IO.userError "poll resume offset fixture")
  check ((← remotePollResume store mid "j-proxy") == (72, some ("sha256:" ++ digest)) &&
         (← remotePollResume store mid "j-direct") == (87, some ""))
    "restart restores each job's offset and explicit native vs proxy ownership"
  for jid in #["j-legacy", "j-invalid", "j-missing"] do
    check ((← remotePollResume store mid jid).2.isNone) "unknown route cannot become native"
  check ((← remotePollResume store "other" "j-proxy").2.isNone)
    "a different mission cannot recover this job's proxy reference"

private def usageFixtureSql (store : CoreStore) (sql : String) : IO Unit := do
  let .ok _ ← execParamQuery store.missionsDb sql #[] | throw (IO.userError s!"usage fixture: {sql}")

private def checkUsageTotals (store : CoreStore) (expected : String) : IO Unit := do
  let actual ← cellOf store.missionsDb
    ("SELECT (SELECT COUNT(*) FROM remote_usage_receipts)||':'||COUNT(*)||':'||" ++
     "COALESCE(SUM(input_tokens),0)||':'||COALESCE(SUM(output_tokens),0)||':'||COALESCE(SUM(cache_read_tokens),0) " ++
     "FROM proxy_usage;")
  check (actual == expected) s!"remote receipts:rows:input:output:cached expected {expected}, got {actual}"

private def expectUsageFence (attempt : IO (Except String Unit)) : IO Unit := do
  let .error "event_generation_fenced" ← attempt | throw (IO.userError "stale usage was not fenced")

private def verifyRemoteUsageOwnership (store : CoreStore) : IO Unit := do
  let sql := usageFixtureSql store
  sql ("INSERT INTO missions(id,status,backend,owner_user_id,run_generation,placement_job_id) " ++
       "VALUES('usage','active','grok','alice',2,'first');")
  sql ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) " ++
       "SELECT value,'usage','node','succeeded',json_object('proxy_token_sha256',NULL) " ++
       "FROM json_each('[\"first\",\"second\",\"cancel\",\"agy\",\"next\"]');")
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
       "VALUES('r1','usage',2,'running','first');")
  let charge := fun (gen : UInt64) (owner : String) =>
    recordRemoteNativeUsage store "first" gen false 100 "grok" "model" "usage" "" "" 100 10 20 owner ""
  expectUsageFence <| charge 1 "alice"
  expectUsageFence <| charge 2 "bob"
  sql "UPDATE missions SET placement_job_id='second';"
  expectUsageFence <| charge 2 "alice"
  sql "UPDATE missions SET placement_job_id='first';"
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
       "VALUES('r2','usage',2,'running','second');")
  expectUsageFence <| charge 2 "alice"
  sql "DELETE FROM mission_runs WHERE id='r2';"
  let .ok () ← recordRemoteNativeUsage store "first" 2 false 99 "grok" "model" "usage" "" "" 0 0 0 "alice" ""
    | throw (IO.userError "empty usage must not consume the receipt")
  checkUsageTotals store "0:0:0:0:0"
  let .ok () ← charge 2 "alice" | throw (IO.userError "owned direct usage failed")
  checkUsageTotals store "1:1:100:10:20"

private def verifyRemoteUsageReplay (store : CoreStore) : IO Unit := do
  let sql := usageFixtureSql store
  let charge := fun (job : String) (cancelled : Bool) =>
    recordRemoteNativeUsage store job 2 cancelled 101 "grok" "model" "usage" "" "" 100 10 20 "alice" ""
  -- A crash after usage but before settlement leaves the first run active.
  let .ok () ← charge "first" false | throw (IO.userError "usage replay blocked settlement")
  checkUsageTotals store "1:1:100:10:20"
  sql "UPDATE mission_runs SET execution_state='terminal' WHERE id='r1';"
  sql "UPDATE missions SET placement_job_id='second';"
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
       "VALUES('r2','usage',2,'running','second');")
  let .ok () ← charge "second" false | throw (IO.userError "distinct job lost its usage")
  checkUsageTotals store "2:2:200:20:40"
  sql "UPDATE mission_runs SET execution_state='terminal' WHERE id='r2';"
  sql "UPDATE remote_node_jobs SET state='cancelled' WHERE job_id='cancel';"
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id) " ++
       "VALUES('rc','usage',2,'terminal','cancelled','cancel');")
  sql "UPDATE missions SET status='cancelled', terminal_reason='cancelled';"
  expectUsageFence <| charge "cancel" true
  sql "UPDATE missions SET placement_job_id='cancel';"
  expectUsageFence <| charge "cancel" false
  checkUsageTotals store "2:2:200:20:40"
  let .ok () ← charge "cancel" true | throw (IO.userError "cancelled owner lost usage")
  let .ok () ← charge "cancel" true | throw (IO.userError "cancelled usage replay failed")
  checkUsageTotals store "3:3:300:30:60"

private def verifyRemoteUsageRollback (store : CoreStore) : IO Unit := do
  let sql := usageFixtureSql store
  sql "UPDATE missions SET run_generation=3,placement_job_id='agy',status='active',terminal_reason='',backend='antigravity';"
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
       "VALUES('ra','usage',3,'running','agy');")
  let charge := fun (job : String) (gen : UInt64) (cached : Nat) =>
    recordRemoteNativeUsage store job gen false 102 "antigravity" "model" "usage" "" "" 40 4 cached "alice" "conversation"
  sql "CREATE TRIGGER reject_usage BEFORE INSERT ON proxy_usage BEGIN SELECT RAISE(ABORT,'usage failure'); END;"
  let .error _ ← charge "agy" 3 80 | throw (IO.userError "ledger failure acknowledged")
  checkUsageTotals store "3:3:300:30:60"
  check ((← cellOf store.missionsDb "SELECT COUNT(*) FROM agy_usage_cursor;") == "0")
    "failed ledger write advanced the conversation cursor"
  sql "DROP TRIGGER reject_usage;"
  let .ok () ← charge "agy" 3 80 | throw (IO.userError "usage retry lost its receipt")
  checkUsageTotals store "4:4:340:34:140"
  sql "UPDATE mission_runs SET execution_state='terminal' WHERE id='ra';"
  sql "UPDATE missions SET run_generation=4,placement_job_id='next';"
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
       "VALUES('rn','usage',4,'running','next');")
  let .ok () ← charge "next" 4 90 | throw (IO.userError "resumed usage failed")
  checkUsageTotals store "5:5:340:34:150"

private def verifyRemoteUsageReceipts (root : String) : IO Unit := do
  let data := s!"{root}/usage-receipts"
  let .ok initial ← openCoreStore data | throw (IO.userError "usage fixture open failed")
  try
    verifyRemoteUsageOwnership initial
  finally closeCoreStore initial
  let .ok resumed ← openCoreStore data | throw (IO.userError "usage fixture restart failed")
  try
    verifyRemoteUsageReplay resumed
    verifyRemoteUsageRollback resumed
  finally closeCoreStore resumed

private def verifyAtomicCancelUsage (store : CoreStore) : IO Unit := do
  let sql := usageFixtureSql store
  sql "UPDATE remote_node_jobs SET state='cancelled' WHERE job_id='progress';"
  sql ("INSERT INTO remote_log_offsets(job_id,published_offset,answer_checkpoint) " ++
       "VALUES('progress',72,json_object('mission','partial','generation','3','job','progress','offset','72'));")
  let cancel := applyLateRemoteCancelFence store none "partial" "progress" "cancelled" "cancelled" "" "t1" 3
    (recordUsage := recordRemoteNativeUsageUnlocked store "progress" 3 true 123 "grok" "model" "partial" "" "" 17 3 2 "alice" "")
  let state := cellOf store.missionsDb
    ("SELECT m.status||':'||r.execution_state||':'||(o.answer_checkpoint<>'')||':'||" ++
     "(SELECT COUNT(*) FROM mission_events WHERE mission_id='partial' AND event_type='mission_status_changed') " ++
     "FROM missions m JOIN mission_runs r ON r.mission_id=m.id JOIN remote_log_offsets o ON o.job_id=r.remote_job_id " ++
     "WHERE m.id='partial';")
  sql "CREATE TRIGGER ignore_usage BEFORE INSERT ON proxy_usage BEGIN SELECT RAISE(IGNORE); END;"
  let .error _ ← cancel | throw (IO.userError "ignored ledger insertion acknowledged cancellation")
  check ((← state) == "active:running:1:0") "usage failure committed cancellation or lost checkpoint"
  checkUsageTotals store "1:2:14:0:0"
  sql "DROP TRIGGER ignore_usage;"
  let .ok true ← cancel | throw (IO.userError "atomic cancellation retry failed")
  check ((← state) == "cancelled:terminal:0:1") "cancellation did not settle run and clear checkpoint"
  checkUsageTotals store "1:3:17:3:2"
  let .ok false ← cancel | throw (IO.userError "cancellation applied twice")
  check ((← state) == "cancelled:terminal:0:1") "duplicate cancellation notice"
  checkUsageTotals store "1:3:17:3:2"

private def verifyRemoteUsageProgress (root : String) : IO Unit := do
  let data := s!"{root}/usage-progress"
  let sample := fun (store : CoreStore) (n : Nat) =>
    recordRemoteNativeUsage store "progress" 3 false 101 "grok" "model" "partial" "" "" n 0 0 "alice" ""
  let .ok initial ← openCoreStore data | throw (IO.userError "progress fixture open failed")
  try
    let sql := usageFixtureSql initial
    sql ("INSERT INTO missions(id,status,backend,owner_user_id,run_generation,placement_job_id) " ++
         "VALUES('partial','active','grok','alice',3,'progress');")
    sql ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) " ++
         "VALUES('progress','partial','node','running',json_object('proxy_token_sha256',NULL));")
    sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
         "VALUES('rp','partial',3,'running','progress');")
    let .ok () ← sample initial 4 | throw (IO.userError "partial usage failed")
    checkUsageTotals initial "1:1:4:0:0"
  finally closeCoreStore initial
  let .ok resumed ← openCoreStore data | throw (IO.userError "progress fixture restart failed")
  try
    for n in [14, 4, 14] do
      let .ok () ← sample resumed n | throw (IO.userError "usage replay failed")
      checkUsageTotals resumed "1:2:14:0:0"
    verifyAtomicCancelUsage resumed
  finally closeCoreStore resumed

private def seedPollerRun (store : CoreStore) (mid jid : String) : IO Unit := do
  let .ok _ ← insertMissionRun store.missionsDb ("run-" ++ mid) mid "1" "running" "" jid "t0"
    | throw (IO.userError "remote poller run fixture")

private def verifyHistoricalLoss (root : String) : IO Unit := do
  for mode in #["advanced","completed","changed","success","reused"] do
    let .ok store ← openCoreStore s!"{root}/old-loss-{mode}" | throw (IO.userError "old loss store")
    try
      discard <| fenceInterruptedRemoteSubmissions store
      let sql := usageFixtureSql store
      sql "INSERT INTO missions(id,status,run_generation,placement_job_id) VALUES('m','active',2,'new');"
      if mode == "completed" then sql "UPDATE missions SET status='completed',run_generation=1,placement_job_id='old';"
      seedPollerRun store "m" "old"
      sql "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES('old','m','node','lost');"
      let .ok _ ← execParamQuery store.projectsDb
          "INSERT INTO remote_jobs(job_id,mission_id,node_id,kind,state,started_at,updated_at) VALUES('old','m','node','mission',?1,'t0','t0');"
          #[if mode == "success" then "succeeded" else "running"] | throw (IO.userError "old job fixture")
      seedPlanLoan store "m" "old"
      seedPlanLoan store "m" "new"
      let .ok rows ← execParamQuery store.missionsDb startupOrphansSql #[] | throw (IO.userError "orphan scan")
      check (rows.size == 2 && rows[1]![3]? == some "1") s!"{mode} scan includes historical generation"
      if mode == "changed" then sql "UPDATE remote_node_jobs SET state='running';"
      if mode == "reused" then sql "UPDATE missions SET placement_job_id='old';"
      let .ok false ← settleLostRemoteJob store "m" "old" "managed_worker_lost" "t2" 1 true
        | throw (IO.userError "historical settlement changed mission")
      if mode == "reused" then
        let .ok false ← settleLostRemoteJob store "m" "old" "managed_worker_lost" "t3" 2 true
          | throw (IO.userError "old generation misattributed to current placement")
      let retire := mode == "completed" || mode == "advanced"
      check ((← cellOf store.missionsDb "SELECT execution_state FROM mission_runs;") == (if retire then "terminal" else "running") &&
        (← cellOf store.projectsDb "SELECT state FROM remote_jobs;") == (if retire then "lost" else if mode == "success" then "succeeded" else "running") &&
        (← cellOf store.missionsDb "SELECT status FROM missions;") == (if mode == "completed" then "completed" else "active") &&
        (← hasPlanLoan store "m" "old") != retire && (← hasPlanLoan store "m" "new")) s!"{mode} isolated retirement"
    finally closeCoreStore store

private def verifyTurnDiagnostics (root : String) : IO Unit := do
  let .ok store ← openCoreStore s!"{root}/turn-diagnostics" | throw (IO.userError "diagnostic store")
  try
    let sql := usageFixtureSql store
    sql "INSERT INTO missions(id,status,run_generation,placement_job_id,owner_user_id) VALUES('m','active',1,'job','owner');"
    seedPollerRun store "m" "job"
    let live : RetryTurn := ⟨1,"owner","job"⟩
    let report := fun (turn : RetryTurn) (msg : String) =>
      recordTurnDiagnostic store none "m" turn (renderCompact (.obj #[("message", .str msg)])) "t1"
    let count := fun (n : String) => do
      check ((← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_events WHERE mission_id='m' AND event_type='error';") == n)
        s!"expected {n} visible diagnostics"
    report live "first"
    report live "first"
    count "1"
    report { live with generation := 2 } "wrong generation"
    report { live with owner := "other" } "wrong owner"
    report { live with job := "other" } "wrong job"
    sql "UPDATE missions SET placement_job_id='replacement';"
    report live "superseded"
    sql "UPDATE missions SET placement_job_id='job',status='cancelled';"
    report live "cancelled"
    sql "UPDATE missions SET status='active';"
    count "1"
    report live "second"
    report live "first"
    count "3"
    check (← armPlanFailover store "m" "continue" "t2" 100 live) "arm diagnostic replay"
    report live "provider authentication required"
    count "3"
    sql "UPDATE mission_runs SET id='local-m-1',owner_actor_id='local-core',remote_job_id='';"
    sql "UPDATE missions SET placement_job_id='';"
    let host := recordTurnDiagnostic store none "m" { live with job := "" }
    host (renderCompact (.obj #[("content", .str "host")])) "t3"
    count "4"
    sql "UPDATE mission_runs SET execution_state='terminal';"
    host (renderCompact (.obj #[("content", .str "late")])) "t4"
    count "4"
    sql "UPDATE missions SET status='interrupted',terminal_reason='launch_failed';"
    recordLaunchFailure store "m" "owner" 1 "failed" "t5"
    count "5"
    recordLaunchFailure store "m" "other" 1 "wrong owner" "t6"
    sql "UPDATE missions SET run_generation=2;"
    recordLaunchFailure store "m" "owner" 1 "late" "t7"
    count "5"
  finally closeCoreStore store

private def verifyUsagePollerRestart (store : CoreStore) (fd : LeanSys.Posix.Fd)
    (root : String) : IO Unit := do
  let mid := "m-usage-restart"
  let db := store.missionsDb
  let jid := "job-" ++ mid
  let .ok _ ← execParamQuery db
    "UPDATE missions SET backend='codex',placement_job_id=?2,terminal_reason='remote_node_job' WHERE id=?1;"
    #[mid, jid] | throw (IO.userError "usage restart fixture")
  seedPollerRun store mid jid
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) VALUES(?1,?2,'mockgoalchecks','running',?3);"
    #[jid, mid, renderCompact (.obj #[("proxy_token_sha256", .null)])]
    | throw (IO.userError "direct submission fixture")
  let chunk := "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_0\",\"type\":\"agent_message\",\"text\":\"done\"}}\n" ++
    "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"cached_input_tokens\":80,\"output_tokens\":7}}\n"
  let len := chunk.utf8ByteSize
  let slice := fun (offset : Nat) (data : String) => renderCompact (.obj #[
    ("offset", .nat offset), ("next_offset", .nat len), ("log_len", .nat len), ("data", .str data)])
  let poll := fun (off : Nat) => do
    let sup ← newRemoteJobSupervisor "turn-outcome-fixture-secret" false
    let responder ← IO.asTask do
      withMockNodeRequest fd fun conn req => do
        check (req.path.contains s!"/log?offset={off}&") "poller resumes at durable offset"
        mockNodeReply conn "200 OK" (slice off (if off == 0 then chunk else ""))
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (slice len "")
    let (resumeOff, ref?) ← remotePollResume store mid jid
    check (resumeOff == off && ref? == some "") "durable direct job restores native route and offset"
    let shutdown ← IO.mkRef false
    spawnRemoteJobPoller { store with closedRef := shutdown } none none none sup root mid "codex" "mockgoalchecks" jid
      (ref?.getD "") resumeOff 1 (usageRouteKnown := ref?.isSome)
    IO.ofExcept responder.get
    let idle := sup.mu.atomically do return (← get).isEmpty
    if off == 0 then
      -- Exceed the 2.1 s fast retry budget, then signal this poller's shutdown.
      IO.sleep 3300
      check (!(← idle)) "ledger outage keeps a poller attached beyond fast retries"
      shutdown.set true
    let deadline := (← IO.monoMsNow) + 10000
    while !(← idle) && (← IO.monoMsNow) < deadline do
      IO.sleep 20
    check (← idle) "usage poller released its claim"
  let .ok _ ← execParamQuery db
    "CREATE TRIGGER deny_poll_usage BEFORE INSERT ON proxy_usage WHEN NEW.mission_id='m-usage-restart' BEGIN SELECT RAISE(ABORT,'usage down'); END;" #[]
    | throw (IO.userError "usage failure trigger")
  poll 0
  let .ok _ ← execParamQuery db "DROP TRIGGER deny_poll_usage;" #[]
    | throw (IO.userError "remove usage failure trigger")
  check ((← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) == "active" &&
    (← cellOf db "SELECT execution_state FROM mission_runs WHERE remote_job_id=?1;" #[jid]) == "running" &&
    (← cellOf db "SELECT published_offset FROM remote_log_offsets WHERE job_id=?1 AND answer_checkpoint<>'';" #[jid]) == toString len &&
    (← cellOf db "SELECT count(*) FROM remote_usage_receipts WHERE job_id=?1;" #[jid]) == "0")
    "exhausted ledger retries preserve the live run and checkpoint without consuming the receipt"
  poll len
  check ((← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) == "completed" &&
    (← cellOf db "SELECT execution_state FROM mission_runs WHERE remote_job_id=?1;" #[jid]) == "terminal" &&
    (← cellOf db "SELECT count(*) FROM remote_usage_receipts WHERE job_id=?1;" #[jid]) == "1" &&
    (← cellOf db "SELECT count(*) FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message';" #[mid]) == "1" &&
    (← cellOf db "SELECT count(*)||':'||sum(input_tokens)||':'||sum(output_tokens)||':'||sum(cache_read_tokens) FROM proxy_usage WHERE mission_id=?1;" #[mid]) == "1:20:7:80")
    "fresh poller restores the answer and charges the checkpoint once without replaying log bytes"

private def verifyCodexGoalEcho (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) : IO Unit := do
  let jid := "job-" ++ mid
  let db := store.missionsDb
  let .ok _ ← execParamQuery db
    "UPDATE missions SET backend='codex',goal_mode=1,goal_objective='Count',placement_job_id=?2,terminal_reason='remote_node_job' WHERE id=?1;"
    #[mid, jid] | throw (IO.userError "Codex echo fixture")
  seedPollerRun store mid jid
  let finalText := "23\n<!-- GOAL_COMPLETE -->"
  let raw := "23\n\n" ++ finalText
  let line := fun (id text : String) => renderCompact (.obj #[("type", .str "item.completed"),
    ("item", .obj #[("id", .str id), ("type", .str "agent_message"), ("text", .str text)])]) ++ "\n"
  let chunk := line "item_0" "23" ++ line "item_1" finalText
  let len := chunk.utf8ByteSize
  let slice := fun (offset : Nat) (data : String) => renderCompact (.obj #[
    ("offset", .nat offset), ("next_offset", .nat len), ("log_len", .nat len), ("data", .str data)])
  let responder ← IO.asTask do
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (slice 0 chunk)
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (slice len "")
  spawnRemoteJobPoller store none none none sup root mid "codex" "mockgoalchecks" jid ""
  IO.ofExcept responder.get
  for _ in [:100] do
    if (← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) != "active" then break
    IO.sleep 20
  let .ok deltas ← execParamQuery db
    "SELECT json_extract(payload,'$.content'),json_extract(payload,'$.codex_item_id') FROM mission_events WHERE mission_id=?1 AND event_type='text_delta' ORDER BY id;" #[mid]
    | throw (IO.userError "Codex echo snapshots")
  check (deltas.size == 3 && cell deltas[1]! 0 == "23" && cell deltas[2]! 0 == raw &&
    cell deltas[1]! 1 == "item_0" && cell deltas[2]! 1 == "item_1")
    "both original Codex events retain their cumulative content and item IDs"
  check ((← codexGoalFinalText store mid jid raw) == finalText)
    "recovery after a committed answer applies the same Codex echo rule"
  check ((← cellOf db "SELECT json_extract(payload,'$.content') FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message';" #[mid]) == finalText &&
    (← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) == "completed")
    "the Goal is completed and its final message contains a single answer and the marker"

private def verifyPiOutputLimit (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) (reattach : Bool) : IO Unit := do
  let db := store.missionsDb
  let jid := "job-" ++ mid
  let .ok _ ← execParamQuery db
    "UPDATE missions SET backend='pi',placement_job_id=?2,terminal_reason='remote_node_job' WHERE id=?1;" #[mid, jid]
    | throw (IO.userError "Pi output limit fixture")
  seedPollerRun store mid jid
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES(?1,?2,'mockgoalchecks','running');" #[jid, mid]
    | throw (IO.userError "Pi job fixture")
  -- Split agent_end inside an earlier tool result. Completed tools are real work, but
  -- their presence cannot turn the final assistant length stop into an answer.
  let page1 := "{\"type\":\"tool_execution_end\",\"toolCallId\":\"t\",\"toolName\":\"read\",\"result\":\"ok\"}\n" ++
    "{\"type\":\"agent_end\",\"messages\":[{\"role\":\"toolResult\",\"content\":[{\"type\":\"text\",\"text\":\""
  let page2 := "ok\"}]},{\"role\":\"assistant\",\"stopReason\":\"length\",\"content\":[]}]}\n"
  let split := page1.utf8ByteSize
  let len := split + page2.utf8ByteSize
  let window := fun (off next : Nat) (chunk : String) => renderCompact (.obj #[
    ("offset", .nat off), ("next_offset", .nat next), ("log_len", .nat len), ("data", .str chunk)])
  if reattach then
    let .ok _ ← execParamQuery db
      "INSERT INTO remote_log_offsets(job_id,published_offset,terminal_code) VALUES(?1,CAST(?2 AS INTEGER),'pi_output_limit');"
      #[jid, s!"{len}"] | throw (IO.userError "Pi restart fixture")
  let responder ← IO.asTask do
    if reattach then
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (window len len "")
    else
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (window 0 split page1)
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (window split len page2)
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" (window len len "")
  spawnRemoteJobPoller store none none none sup root mid "pi" "mockgoalchecks" jid "" (if reattach then len else 0)
  IO.ofExcept responder.get
  for _ in [:100] do
    if (← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) != "active" then break
    IO.sleep 20
  check ((← cellOf db "SELECT status || ':' || terminal_reason FROM missions WHERE id=?1;" #[mid]) == "failed:pi_output_limit" &&
    (← cellOf db "SELECT json_extract(payload,'$.code') FROM mission_events WHERE mission_id=?1 AND event_type='error';" #[mid]) == "pi_output_limit" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1;" #[mid]) == "0")
    "Pi output limit produces a durable failed turn with an actionable transcript error and no replay"
  check ((← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "succeeded" &&
    (← cellOf db "SELECT published_offset || ':' || terminal_code FROM remote_log_offsets WHERE job_id=?1;" #[jid]) == s!"{len}:pi_output_limit")
    "Pi output limit preserves the node receipt and its log checkpoint"
  unless reattach do
    check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='tool_result';" #[mid]) == "1")
      "Pi output-limit settlement preserves already completed tools"

private def verifyCodexGoalEchoBoundaries (store : CoreStore) (mid : String) : IO Unit := do
  let marker := "<!-- GOAL_COMPLETE -->"
  let jid := "codex-boundary"
  let snap := fun (job id text : String) (length : Nat) => renderCompact (.obj #[("content", .str text),
    ("codex_goal_job", .str job), ("codex_item_id", .str id), ("codex_item_chars", .nat length)])
  let replay := fun (earlier prev next prevJob nextId : String) (tool : Bool) => do
    let prior := earlier ++ prev
    let raw := prior ++ "\n\n" ++ next
    discard <| appendMissionEvent store mid "text_delta" (snap prevJob "a" prior prev.length) "t0"
    if tool then discard <| appendMissionEvent store mid "tool_result" "{}" "t0"
    discard <| appendMissionEvent store mid "text_delta" (snap jid nextId raw next.length) "t1"
    return (← codexGoalFinalText store mid jid raw, raw)
  for (prev, next, job, id, tool) in #[
      ("23", "23", jid, "b", false), ("checked", "23\n" ++ marker, jid, "b", false),
      ("23", "23 " ++ marker, jid, "b", false), ("~~~", "~~~\n" ++ marker, jid, "b", false), ("23", "23\n" ++ marker, "other-job", "b", false),
      ("23", "23\n" ++ marker, jid, "a", false), ("23", "23\n" ++ marker, jid, "b", true)] do
    let (actual, raw) ← replay "" prev next job id tool
    check (actual == raw) "nonmatching, interrupted and unmarked messages remain intact"
  let para := "é🧮\n\né🧮"
  let prefixText := "Checking progress\n\n"
  let (actual, _) ← replay prefixText para (para ++ "\r\n" ++ marker) jid "b" false
  check (actual == prefixText ++ para ++ "\r\n" ++ marker) "retain earlier commentary, internal paragraphs and CRLF"

private def verifyRemoteAnswerRestart (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) (valid : Bool) : IO Unit := do
  let jid := "job-" ++ mid
  let db := store.missionsDb
  let .ok _ ← execParamQuery db
    "UPDATE missions SET backend='codex',status='pending',placement_job_id=?2,terminal_reason='remote_node_job' WHERE id=?1;"
    #[mid, jid] | throw (IO.userError "restart fixture setup")
  seedPollerRun store mid jid
  let checkpoint := renderCompact (.obj #[("mission", .str mid), ("job", .str jid),
    ("generation", .str (if valid then "1" else "2")), ("offset", .str "91"),
    ("text", .str "recovered"), ("partial", .bool false), ("tool", .bool false), ("last_id", .str "id")])
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_log_offsets(job_id,published_offset,answer_checkpoint) VALUES(?1,91,?2);"
    #[jid,checkpoint] | throw (IO.userError "restart checkpoint")
  let eof := "{\"offset\":91,\"next_offset\":91,\"log_len\":91,\"data\":\"\"}"
  let responder ← IO.asTask do
    withMockNodeRequest fd fun conn req => do
      check (req.path.contains "/log?offset=91") "restart resumes at saved offset"
      mockNodeReply conn "200 OK" eof
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
    withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" eof
  spawnRemoteJobPoller store none none none sup root mid "codex" "mockgoalchecks" jid "" 91
  IO.ofExcept responder.get
  for _ in [:100] do
    if (← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) != "pending" then break
    IO.sleep 20
  let status ← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]
  let bodies ← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message';" #[mid]
  if valid then
    let body ← cellOf db
      ("SELECT json_extract(a.payload,'$.content') FROM mission_events a JOIN mission_events s " ++
       "ON a.mission_id=s.mission_id AND CAST(a.seq AS TEXT)=json_extract(s.payload,'$.metadata.answer_sequence') " ++
       "WHERE a.mission_id=?1 AND s.event_type='mission_status_changed' AND json_extract(s.payload,'$.metadata.answer_job')=?2;")
      #[mid,jid]
    check (status == "completed" && bodies == "1" && body == "recovered") "pending restart links its saved answer once"
  else
    check (status == "interrupted" && bodies == "0") "foreign generation checkpoint cannot prove an answer"

private def verifyIncompleteGoalDrain (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) (capped : Bool) : IO Unit := do
  let jid := s!"job-{mid}"
  let .ok _ ← execParamQuery store.missionsDb
    "UPDATE missions SET backend='opencode',goal_mode=1,goal_objective='Ship it',placement_job_id=?2,terminal_reason='remote_node_job' WHERE id=?1;"
    #[mid, jid] | throw (IO.userError "Goal drain fixture setup failed")
  seedPollerRun store mid jid
  let line := if capped then "Still working" else "<!-- GOAL_COMPLETE -->"
  let chunk := s!"\{\"type\":\"text\",\"sessionID\":\"ses_goal_drain\",\"part\":\{\"type\":\"text\",\"text\":{jsonEscape line}}}\n"
  let slice := fun (offset next len : Nat) (data : String) =>
    s!"\{\"offset\":{offset},\"next_offset\":{next},\"log_len\":{len},\"data\":{jsonEscape data}}"
  let responder ← IO.asTask do
    withMockNodeRequest fd fun conn req => do
      check (req.path.contains "/log?offset=0") "first Goal log read starts at zero"
      mockNodeReply conn "200 OK" (slice 0 chunk.utf8ByteSize chunk.utf8ByteSize chunk)
    withMockNodeRequest fd fun conn req => do
      check (req.path == s!"/jobs/{jid}") "job status fetched before final drain"
      mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
    if capped then
      for i in [:8] do
        withMockNodeRequest fd fun conn req => do
          let off := chunk.utf8ByteSize + i
          check (req.path.contains s!"/log?offset={off}&") "final drain advances one bounded slice at a time"
          mockNodeReply conn "200 OK" (slice off (off + 1) (chunk.utf8ByteSize + 9) "\n")
      let off := chunk.utf8ByteSize + 8
      let stall := fun conn => mockNodeReply conn "200 OK" (slice off off (off + 1) "")
      withMockNodeRequest fd fun conn _ => stall conn
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
      withMockNodeRequest fd fun conn _ => stall conn
    else
      withMockNodeRequest fd fun conn _ => mockNodeReply conn "503 Service Unavailable" "{}"
    -- After the first failed terminal read the poller permits three more
    -- ticks, each with a log read, an ownership/status check and an EOF probe.
    let off := chunk.utf8ByteSize + (if capped then 8 else 0)
    let unavailable := fun conn => if capped then
        mockNodeReply conn "200 OK" (slice off off (off + 1) "")
      else mockNodeReply conn "503 Service Unavailable" "{}"
    for _ in [:3] do
      withMockNodeRequest fd fun conn req => do
        check (req.path.contains s!"/log?offset={off}&") "retry preserves unpublished offset"
        unavailable conn
      withMockNodeRequest fd fun conn req => do
        check (req.path == s!"/jobs/{jid}") "retry verifies terminal state again"
        mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
      withMockNodeRequest fd fun conn req => do
        check (req.path.contains s!"/log?offset={off}&") "retry checks final EOF at same offset"
        unavailable conn
  spawnRemoteJobPoller store none none none sup root mid "opencode" "mockgoalchecks" jid ""
  IO.ofExcept responder.get
  for _ in [:100] do
    if (← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]) != "active" then break
    IO.sleep 20
  check ((← cellOf store.missionsDb "SELECT status || ':' || terminal_reason FROM missions WHERE id=?1;" #[mid]) ==
    "awaiting_user:remote_goal_evidence_incomplete" &&
    (← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message';" #[mid]) == "0" &&
    (← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1;" #[mid]) == "0")
    "a failed or stalled final read cannot complete or continue a Goal"

private def verifyRemoteLogGrowPastStatRecovery (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) : IO Unit := do
  let jid := s!"job-{mid}"
  let .ok _ ← execParamQuery store.missionsDb
    "UPDATE missions SET backend='opencode',placement_job_id=?2,terminal_reason='remote_node_job' WHERE id=?1;"
    #[mid, jid] | throw (IO.userError "grow-past-stat fixture setup failed")
  seedPollerRun store mid jid
  let chunk := "{\"type\":\"text\",\"sessionID\":\"ses_toctou\",\"part\":{\"type\":\"text\",\"text\":\"Complete answer\"}}\n"
  let chunkLen := chunk.utf8ByteSize
  let slice := fun (offset next len : Nat) (data : String) =>
    s!"\{\"offset\":{offset},\"next_offset\":{next},\"log_len\":{len},\"data\":{jsonEscape data}}"
  let responder ← IO.asTask do
    -- Tick 1: older node returns `next_offset > log_len` due to fstat/pread growth race;
    -- Core must skip without advancing `offset` and without poisoning `evidenceIntact`.
    withMockNodeRequest fd fun conn req => do
      check (req.path.contains "/log?offset=0") "first read starts at offset 0"
      mockNodeReply conn "200 OK" (slice 0 chunkLen (chunkLen - 5) chunk)
    withMockNodeRequest fd fun conn req => do
      check (req.path == s!"/jobs/{jid}") "tick 1 checks job status"
      mockNodeReply conn "200 OK" "{\"state\":\"running\"}"
    -- Tick 2: same offset 0 now returns a valid window, then job succeeds and drains cleanly at EOF.
    withMockNodeRequest fd fun conn req => do
      check (req.path.contains "/log?offset=0") "tick 2 retries unconsumed offset 0"
      mockNodeReply conn "200 OK" (slice 0 chunkLen chunkLen chunk)
    withMockNodeRequest fd fun conn req => do
      check (req.path == s!"/jobs/{jid}") "tick 2 checks job status"
      mockNodeReply conn "200 OK" "{\"state\":\"succeeded\",\"exit_code\":0}"
    withMockNodeRequest fd fun conn req => do
      check (req.path.contains s!"/log?offset={chunkLen}&") "terminal drain confirms EOF at chunkLen"
      mockNodeReply conn "200 OK" (slice chunkLen chunkLen chunkLen "")
  spawnRemoteJobPoller store none none none sup root mid "opencode" "mockgoalchecks" jid ""
  IO.ofExcept responder.get
  for _ in [:100] do
    if (← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]) != "active" then break
    IO.sleep 20
  let status ← cellOf store.missionsDb "SELECT status FROM missions WHERE id=?1;" #[mid]
  let bodies ← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message';" #[mid]
  let body ← cellOf store.missionsDb "SELECT COALESCE(json_extract(payload,'$.content'),'') FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message' ORDER BY id DESC LIMIT 1;" #[mid]
  check (status == "completed" && bodies == "1" && body == "Complete answer")
    s!"live next_offset>log_len TOCTOU must not poison evidenceIntact (got status={status} bodies={bodies} body={body})"

private def verifyRemoteGoalResume (store : CoreStore) (mid : String) : IO Unit := do
  let db := store.missionsDb
  discard <| execParamQuery db
    ("UPDATE missions SET backend='antigravity',goal_mode=1,goal_objective='Add seven',status='interrupted', " ++
     "terminal_reason='remote_goal_stopped',run_generation=8 WHERE id=?1;") #[mid]
  let noSession ← resumeRemoteGoal store mid 8 20
  check (match noSession with | .error "remote_goal_session_missing" => true | _ => false) "missing native session leaves the stopped Goal intact"
  discard <| execParamQuery db "UPDATE missions SET session_id='019ad719-730d-7777-9221-e0eabcd44611' WHERE id=?1;" #[mid]
  let stale ← resumeRemoteGoal store mid 7 20
  let first ← resumeRemoteGoal store mid 8 20
  let second ← resumeRemoteGoal store mid 8 20
  check ((stale.toOption == some false) && (first.toOption == some true) && (second.toOption == some false) &&
    (← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND reason='remote_goal' AND run_generation=8;" #[mid]) == "1")
    "explicit resume queues exactly one Goal on the current stopped generation"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]
  discard <| execParamQuery db "UPDATE missions SET status='awaiting_user',terminal_reason='remote_goal_evidence_incomplete' WHERE id=?1;" #[mid]
  let incomplete ← resumeRemoteGoal store mid 8 20
  discard <| execParamQuery db "UPDATE missions SET terminal_reason='remote_goal_blocked' WHERE id=?1;" #[mid]
  let blockedStale ← resumeRemoteGoal store mid 7 20
  let blocked ← resumeRemoteGoal store mid 8 20
  let duplicate ← resumeRemoteGoal store mid 8 20
  check (incomplete.toOption == some false && blockedStale.toOption == some false &&
    blocked.toOption == some true && duplicate.toOption == some false &&
    (← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND reason='remote_goal' AND run_generation=8;" #[mid]) == "1")
    "only an explicitly blocked Goal on the displayed generation can resume once"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]

  -- Only claimed (phase=2) work and an already queued Goal resume block Resume Goal;
  -- pending phase=1 wake-ups and notify-parent rows must not deadlock it.
  let addCont : String → String → String → String → String → IO Unit := fun rid phase source reason trigger => do
    if let .error e ← execParamQuery db
        ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,source,created_at,updated_at) " ++
         "VALUES(?1,?2,8,CAST(?3 AS INTEGER),0,?4,?5,'fixture',?6,?7,'t0','t0');")
        #[s!"{mid}-{rid}", mid, phase, trigger, reason, rid, source] then
      throw (IO.userError s!"Resume Goal continuation fixture: {e}")
  let stopGoal : IO Unit := do
    discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]
    discard <| execParamQuery db "UPDATE missions SET status='interrupted',terminal_reason='remote_goal_stopped' WHERE id=?1;" #[mid]
  stopGoal
  addCont "claimed-wakeup" "2" "mcp" "scheduled_wakeup" "time"
  let claimedBlocks ← resumeRemoteGoal store mid 8 20
  stopGoal
  addCont "pending-wakeup" "1" "mcp" "scheduled_wakeup" "time"
  addCont "pending-notify" "1" "notify-parent" "child_mission_settled" "child_mission_terminal"
  let pendingAllowed ← resumeRemoteGoal store mid 8 20
  let pendingQueued ← cellOf db
    "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND reason='remote_goal' AND run_generation=8;" #[mid]
  let pendingDuplicate ← resumeRemoteGoal store mid 8 20
  check (claimedBlocks.toOption == some false && pendingAllowed.toOption == some true &&
    pendingQueued == "1" && pendingDuplicate.toOption == some false)
    "a phase=2 claim blocks Resume Goal; pending non-Goal continuations do not, and a duplicate click conflicts"
  stopGoal
  addCont "goal-reason" "1" "other" "remote_goal" "time"
  let goalReasonBlocks ← resumeRemoteGoal store mid 8 20
  stopGoal
  addCont "goal-source" "1" "remote-goal" "other" "time"
  let goalSourceBlocks ← resumeRemoteGoal store mid 8 20
  check (goalReasonBlocks.toOption == some false && goalSourceBlocks.toOption == some false)
    "a pending Goal continuation by source or reason still blocks Resume Goal"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]

  let jid := "failed-native-goal-job"
  discard <| execParamQuery db "UPDATE missions SET status='failed',terminal_reason='remote_job_failed',placement_job_id=?2 WHERE id=?1;" #[mid,jid]
  discard <| execParamQuery db "INSERT INTO remote_node_jobs(job_id,mission_id,state,payload_json) VALUES(?1,?2,'failed','{}');" #[jid,mid]
  let .ok _ ← db.mu.atomically do
    insertMissionRunUnlocked db "failed-goal-run" mid "8" "terminal" "remote_job_failed" jid "t1"
    | throw (IO.userError "failed Goal fixture run")
  let ordinaryFailed ← resumeRemoteGoal store mid 8 20
  discard <| execParamQuery db "UPDATE remote_node_jobs SET payload_json=?2 WHERE job_id=?1;" #[jid,"{\"goal_claim\":\"native\",\"goal_generation\":7}"]
  discard <| execParamQuery db "INSERT INTO remote_node_jobs(job_id,mission_id,state) VALUES('busy-native-goal-job',?1,'unreachable');" #[mid]
  let stillRunning ← resumeRemoteGoal store mid 8 20
  discard <| execParamQuery db "DELETE FROM remote_node_jobs WHERE job_id='busy-native-goal-job';" #[]
  let failedStale ← resumeRemoteGoal store mid 7 20
  let failed ← resumeRemoteGoal store mid 8 20
  let failedTwice ← resumeRemoteGoal store mid 8 20
  check (ordinaryFailed.toOption == some false && stillRunning.toOption == some false &&
    failedStale.toOption == some false && failed.toOption == some true && failedTwice.toOption == some false)
    "only the current failed native Goal run with no live job can resume once"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]

  -- A wake-up dispatched inside an active Goal that fails stays resumable via Resume Goal.
  let failWith : String → IO (Except String Bool) := fun payload => do
    discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]
    discard <| execParamQuery db "UPDATE missions SET status='failed',terminal_reason='remote_job_failed' WHERE id=?1;" #[mid]
    discard <| execParamQuery db "UPDATE remote_node_jobs SET payload_json=?2 WHERE job_id=?1;" #[jid,payload]
    resumeRemoteGoal store mid 8 20
  let wakeZero ← failWith "{\"wakeup_claim\":\"c-wake\",\"wakeup_generation\":0}"
  let wakeFuture ← failWith "{\"wakeup_claim\":\"c-wake\",\"wakeup_generation\":9}"
  let wakeNull ← failWith "{\"wakeup_claim\":null,\"wakeup_generation\":7}"
  check (wakeZero.toOption == some false && wakeFuture.toOption == some false && wakeNull.toOption == some false)
    "a failed wake-up turn needs a text claim and a generation within 1..generation"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]
  discard <| execParamQuery db "UPDATE missions SET status='failed',terminal_reason='remote_job_failed' WHERE id=?1;" #[mid]
  discard <| execParamQuery db "UPDATE remote_node_jobs SET payload_json=?2 WHERE job_id=?1;"
    #[jid,"{\"goal_claim\":null,\"goal_generation\":null,\"wakeup_claim\":\"c-wake\",\"wakeup_generation\":7}"]
  addCont "failed-wake-notify" "1" "notify-parent" "child_mission_settled" "child_mission_terminal"
  let wakeFailed ← resumeRemoteGoal store mid 8 20
  let wakeFailedTwice ← resumeRemoteGoal store mid 8 20
  check (wakeFailed.toOption == some true && wakeFailedTwice.toOption == some false &&
    (← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND reason='remote_goal' AND run_generation=8;" #[mid]) == "1")
    "a failed wake-up turn inside a Goal resumes once despite a pending notify-parent continuation"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]

  -- A lost job alone is ambiguous. Only a confirmed worker restart with
  -- the current terminal wake-up receipt may arm a replacement.
  let receipt := OrbBin.Json.JVal.obj #[("error", .str "node restarted while the job was in flight")]
  check (OrbCore.RemoteDispatch.workerRestartReceipt "lost" receipt &&
    !OrbCore.RemoteDispatch.workerRestartReceipt "failed" receipt &&
    !OrbCore.RemoteDispatch.workerRestartReceipt "lost" (.obj #[]))
    "restart classification requires a lost worker receipt"
  discard <| execParamQuery db "UPDATE remote_node_jobs SET state='lost' WHERE job_id=?1;" #[jid]
  discard <| execParamQuery db "UPDATE missions SET status='failed',terminal_reason='remote_node_restarted' WHERE id=?1;" #[mid]
  let ambiguous ← resumeRemoteGoal store mid 8 20
  discard <| execParamQuery db "UPDATE mission_runs SET terminal_reason='remote_node_restarted' WHERE remote_job_id=?1;" #[jid]
  let staleRestart ← resumeRemoteGoal store mid 7 20
  let restart ← resumeRemoteGoal store mid 8 20
  let duplicate ← resumeRemoteGoal store mid 8 20
  check (ambiguous.toOption == some false && staleRestart.toOption == some false &&
    restart.toOption == some true && duplicate.toOption == some false)
    "only a confirmed restart of the current wake-up allows one explicit resume"
  discard <| execParamQuery db "DELETE FROM mission_continuations WHERE mission_id=?1;" #[mid]

private def verifyTerminalGoalFollowupRecovery (store : CoreStore) (fd : LeanSys.Posix.Fd)
    (root mid : String) (replaced stopped : Bool) : IO Unit := do
  let db := store.missionsDb
  let status := if stopped then "interrupted" else "completed"
  let reason := if stopped then "remote_goal_stopped" else "remote_goal_complete"
  let .ok _ ← execParamQuery db
    ("UPDATE missions SET status=?2,terminal_reason=?3,goal_mode=1, " ++
     "goal_objective='Old objective',placement_job_id='completed-job' WHERE id=?1;") #[mid, status, reason]
    | throw (IO.userError "completed Goal follow-up setup")
  let sup ← newRemoteJobSupervisor "goal-follow-up-recovery"
  let submit ← IO.asTask do
    submitRemoteMissionTurn store none none none sup root {
      missionId := mid, targetNodeId := "mockgoalchecks", backend := "codex", prompt := "Add seven"
    } 24
  let job ← IO.mkRef ""
  withMockNodeRequest fd fun _ req => do
    check (req.method == "POST" && req.path == "/jobs") "follow-up reached the node before transport loss"
    let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "follow-up body")
    let jid := (body.fieldStr? "job_id").getD ""
    check (!jid.isEmpty) "follow-up job identity"
    job.set jid
    sup.mu.atomically do modify (·.push jid)
  let jid ← job.get
  let submitted ← IO.ofExcept submit.get
  check (match submitted with | .error e => e.startsWith "remote_dispatch_uncertain:" | _ => false)
    "a lost follow-up acknowledgement leaves a probeable job"
  if replaced then
    discard <| execParamQuery db
      "UPDATE missions SET run_generation=run_generation+1,placement_job_id='successor-goal' WHERE id=?1;" #[mid]
  let node ← IO.asTask do
    withMockNodeRequest fd fun conn req => do
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "probe the accepted follow-up identity"
      mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "running")]))
    if replaced then
      withMockNodeRequest fd fun conn req => do
        check (req.method == "POST" && req.path == s!"/jobs/{jid}/cancel") "cancel only the superseded job"
        mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "cancelled")]))
  let attached ← reconcileUncertainRemoteSubmissions store none none none sup root false
  IO.ofExcept node.get
  let state ← cellOf db "SELECT status||':'||goal_mode||':'||placement_job_id FROM missions WHERE id=?1;" #[mid]
  let runs ← cellOf db "SELECT COUNT(*) FROM mission_runs WHERE mission_id=?1 AND remote_job_id=?2;" #[mid, jid]
  if replaced then
    check (attached == 0 && state == s!"{status}:1:successor-goal" && runs == "0") "a stale receipt preserves the successor"
  else
    check (attached == 1 && state == s!"active:0:{jid}" && runs == "1") "recover the ordinary run without its old Goal"

/-- docs/specs/btw-full-access.md: a revoke or an approval that overlaps a launch, on the real launch paths. -/
private def verifyFullAccessLaunches (store : CoreStore) (fd : LeanSys.Posix.Fd)
    (root : String) (newMission : String → String → IO Unit) : IO Unit := do
  let db := store.missionsDb
  let now : UInt64 := 1795800000
  let sup ← newRemoteJobSupervisor "full-access-launches"
  let exec := fun (sql : String) (params : Array String) => do
    if let .error e ← execParamQuery db sql params then throw (IO.userError s!"full access launch fixture: {e}")
  -- An idle side agent the user just upgraded.
  let upgraded := fun (mid : String) => do
    newMission mid "[\"remote-node:mockgoalchecks\",\"side-question\",\"btw-parent:p\"]"
    exec "UPDATE missions SET status='completed',authority_mode='readonly' WHERE id=?1;" #[mid]
    let asked ← OrbCore.SecretAndApproval.mcpRequestFullAccess store mid "Push a branch" now
    let id := (asked.fieldStr? "request_id").getD ""
    check (← (OrbCore.SecretAndApproval.decideFullAccess store id true now).map Except.isOk) "fixture approval"
    return id
  let revoke := fun (id : String) => do
    check (match ← OrbCore.SecretAndApproval.revokeFullAccess? store id (now + 1) with | some (.ok _) => true | _ => false) "fixture revoke"
  let spec := fun (mid : String) (goal : Bool) => ({
    missionId := mid, targetNodeId := "mockgoalchecks", backend := "codex", prompt := "Push it", authorityMode := "writer",
    goalDispatch? := if goal then some ("", 1) else none } : RemoteTurnSpec)
  let cancelled := fun (jid : String) => withMockNodeRequest fd fun conn req => do
    check (req.method == "POST" && req.path == s!"/jobs/{jid}/cancel") "the revoked job is cancelled on its machine"
    mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "cancelled")]))
  let runs := fun (jid : String) => cellOf db "SELECT COUNT(*) FROM mission_runs WHERE remote_job_id=?1;" #[jid]
  -- Prepared with write tools, revoked before it was sent: nothing reaches the machine.
  for goal in #[false, true] do
    let mid := s!"m-full-access-unsent-{goal}"
    revoke (← upgraded mid)
    let refused ← submitRemoteMissionTurn store none none none sup root (spec mid goal) 24
    check (match refused with | .error e => e.contains "remote_authority_revoked" | _ => false)
      s!"a launch prepared before the revoke is refused (goal={goal})"
    check ((← cellOf db "SELECT COUNT(*) FROM remote_node_jobs WHERE mission_id=?1;" #[mid]) == "0") "and leaves no job"
  -- Revoked while the machine is accepting it: the job is cancelled and never becomes the mission's turn.
  let id ← upgraded "m-full-access-sending"
  let submit ← IO.asTask (submitRemoteMissionTurn store none none none sup root (spec "m-full-access-sending" false) 24)
  let job ← IO.mkRef ""
  withMockNodeRequest fd fun conn req => do
    let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "full access launch body")
    job.set ((body.fieldStr? "job_id").getD "")
    revoke id
    mockNodeReply conn "200 OK" "{\"accepted\":true}"
  cancelled (← job.get)
  check (match ← IO.ofExcept submit.get with | .error "remote_authority_revoked" => true | _ => false) "a launch in flight is refused"
  check ((← runs (← job.get)) == "0") "and never runs as this mission's turn"
  -- The machine's answer was lost, so the job is found again later.
  let uncertain := fun (mid authority : String) => do
    let jid := s!"job-{mid}"
    exec ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
      "VALUES(?1,?2,'mockgoalchecks','uncertain',?3,'t0','t0');")
      #[jid, mid, "{\"backend\":\"codex\",\"authority_mode\":\"" ++ authority ++ "\"}"]
    exec "INSERT INTO mission_runs(id,mission_id,generation,execution_state) VALUES(?1,?2,1,'terminal');" #[s!"run-{mid}", mid]
    sup.mu.atomically do modify (·.push jid)
    return jid
  let found := fun (jid : String) => withMockNodeRequest fd fun conn req => do
    check (req.method == "GET" && req.path == s!"/jobs/{jid}") "the lost job is probed"
    mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "running")]))
  revoke (← upgraded "m-full-access-lost-writer")
  let writerJob ← uncertain "m-full-access-lost-writer" "writer"
  let writerNode ← IO.asTask do
    found writerJob
    cancelled writerJob
  let attached ← reconcileUncertainRemoteSubmissions store none none none sup root false
  IO.ofExcept writerNode.get
  check (attached == 0 && (← runs writerJob) == "0") "a lost job with revoked tools is cancelled, not adopted"
  -- A read-only turn that overlapped the approval must not swallow the turn the approval starts.
  discard <| upgraded "m-full-access-lost-reader"
  let readerJob ← uncertain "m-full-access-lost-reader" "readonly"
  let readerNode ← IO.asTask (found readerJob)
  let adopted ← reconcileUncertainRemoteSubmissions store none none none sup root false
  IO.ofExcept readerNode.get
  let wake ← cellOf db
    "SELECT phase||':'||run_generation FROM mission_continuations WHERE mission_id='m-full-access-lost-reader' AND source='full-access';"
  let generation ← cellOf db "SELECT run_generation FROM missions WHERE id='m-full-access-lost-reader';"
  check (adopted == 1 && generation == "2" && wake == "1:2") s!"the approved turn still follows it (wake={wake} generation={generation})"
  exec "DELETE FROM mission_continuations WHERE mission_id='m-full-access-lost-reader';" #[]

private def verifyGoalStartupRetry (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) (stop : Bool) : IO Unit := do
  let jid := s!"job-{mid}"
  let db := store.missionsDb
  let .ok _ ← execParamQuery db "UPDATE missions SET status='awaiting_user',backend='opencode',goal_mode=1 WHERE id=?1;" #[mid]
    | throw (IO.userError "Goal startup fixture mission")
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) VALUES(?1,?2,'mockgoalchecks','submitting',?3,'t0','t0');"
    #[jid, mid, "{\"backend\":\"opencode\",\"goal_generation\":1,\"goal_claim\":\"\"}"]
    | throw (IO.userError "Goal startup fixture job")
  let reconcile := fun startup => reconcileUncertainRemoteSubmissions store none none none sup root startup
  check ((← reconcile false) == 0 && (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "submitting")
    "periodic reconciliation leaves an in-flight POST alone"
   let .ok () ← fenceInterruptedRemoteSubmissions store | throw (IO.userError "Goal startup fixture fence")
  let failedProbe ← IO.asTask do
    withMockNodeRequest fd fun _ req =>
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "startup probes original job before losing transport"
  let startupAttached ← reconcile true
  IO.ofExcept failedProbe.get
  check (startupAttached == 0 && (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "uncertain")
    "startup leaves a failed probe eligible for retry"
  if stop then
    check (← (hostedStop store mid "2026-11-19T00:00:00Z" "remote_goal_stopped").map Except.isOk)
      "Stop commits before the periodic probe"
  let recovered ← IO.asTask do
    withMockNodeRequest fd fun conn req => do
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "periodic probe retries the original job"
      mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "running")]))
    if stop then
      withMockNodeRequest fd fun conn req => do
        check (req.method == "POST" && req.path == s!"/jobs/{jid}/cancel") "recovery cancels the same fenced job"
        mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "cancelled")]))
  let attached ← reconcile false
  IO.ofExcept recovered.get
  let state ← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]
  let status ← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]
  if stop then
    check (attached == 0 && state == "cancelled" && status == "interrupted") "periodic recovery preserves Stop"
  else
    check (attached == 1 && state == "running" && status == "active" &&
      (← cellOf db "SELECT placement_job_id FROM missions WHERE id=?1;" #[mid]) == jid)
      "periodic recovery attaches the accepted job without another submission"

private def verifyRemoteWakeupRecovery (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) (found : Bool) : IO Unit := do
  let db := store.missionsDb
  let cid := s!"c-{mid}"
  let due ← nowEpoch
  let .ok _ ← registerContinuation store
    { id := cid, missionId := mid, requestId := cid, prompt := "one remote delivery", reason := "test",
      source := "mcp", triggerKind := "time", dueEpoch := due } (due - 1) "t0"
    | throw (IO.userError "remote wake-up registration")
  -- Lose the ACK after two child notices ride along. One is replaced before adoption.
  let child := s!"z-child-{mid}"
  let changed := s!"z-replaced-{mid}"
  if found then
    for id in #[child, changed] do
      let .ok _ ← execParamQuery db
        ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,request_id,prompt) " ++
         "SELECT ?1,mission_id,run_generation,1,due_epoch,'child_mission_terminal',?2,?1 FROM mission_continuations WHERE id=?3;")
        #[id, "occ-" ++ id, cid] | throw (IO.userError "child notice fixture")
  let tick := fun t => tickContinuationScheduler store none none none sup none root none (some t)
  let reconcile := fun now => reconcileUncertainRemoteSubmissions store none none none sup root false (some now)
  let state := cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id=?1;" #[cid]
  let launch ← IO.asTask (tick due)
  let posted ← IO.mkRef ""
  withMockNodeRequest fd fun _ req => do
    let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "remote wake-up POST body")
    let jid := (body.fieldStr? "job_id").getD ""
    check (req.method == "POST" && req.path == "/jobs" && !jid.isEmpty) "real remote scheduler submits the wake-up"
    check ((← cellOf db "SELECT dispatch_job_id FROM mission_continuations WHERE id=?1;" #[cid]) == jid &&
      (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "submitting")
      "the occurrence and original job are bound before the POST can be accepted"
    if found then
      check ((← cellOf db
        ("SELECT COUNT(*) FROM remote_node_jobs j,json_each(j.payload_json,'$.wakeup_companions') p " ++
         "WHERE j.job_id=?1 AND json_extract(p.value,'$.id') IN (?2,?3) " ++
         "AND json_extract(p.value,'$.request')='occ-'||json_extract(p.value,'$.id');")
        #[jid, child, changed]) == "2") "both exact child occurrences are durable before POST"
    posted.set jid
    -- Lose the reply after the node has observed the POST.
  check ((← IO.ofExcept launch.get) == 0 && (← state) == "2:") "transport loss leaves a bound claim"
  let jid ← posted.get
  if found then
    check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1;" #[mid]) == "2")
      "unknown acceptance preserves both companion notices"
    let .ok _ ← execParamQuery db
      "UPDATE mission_continuations SET request_id='replacement',prompt='later notice' WHERE id=?1;" #[changed]
      | throw (IO.userError "replace a notice during remote uncertainty")
  let expiryText ← cellOf db
    "SELECT json_extract(payload_json,'$.wakeup_lease_expires') FROM remote_node_jobs WHERE job_id=?1;" #[jid]
  let some expiry := expiryText.toNat? | throw (IO.userError "missing remote wake-up submit lease expiry")
  let jobs := cellOf db "SELECT COUNT(*) FROM remote_node_jobs WHERE mission_id=?1;" #[mid]
  check ((← tick (due + 600)) == 0 && (← jobs) == "1") "scheduler cannot retry before reconciliation"
  if found then
    check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND dispatch_job_id='';" #[mid]) == "2")
      "an intervening tick cannot claim child notices while the remote job is uncertain"
    -- An invalid extra entry must not wedge the real job or hide the valid pairs.
    let .ok _ ← execParamQuery db
      "UPDATE remote_node_jobs SET payload_json=json_insert(payload_json,'$.wakeup_companions[#]',json_object('id',?2)) WHERE job_id=?1;"
      #[jid, changed] | throw (IO.userError "inject malformed companion")
  let probe ← IO.asTask (reconcile (due + 1))
  withMockNodeRequest fd fun _ req =>
    check (req.method == "GET" && req.path == s!"/jobs/{jid}") "unavailable probe uses the original job"
  check ((← IO.ofExcept probe.get) == 0 && (← state) == "2:" && (← jobs) == "1")
    "an unavailable probe cannot grant a retry"
  if !found then
    let early ← IO.asTask (reconcile (due + 60))
    withMockNodeRequest fd fun conn req => do
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "early negative probe uses the original job"
      mockNodeReply conn "404 Not Found" "job not found"
    check ((← IO.ofExcept early.get) == 0 && (← state) == "2:")
      "absence while the original POST can still be admitted does not authorize another job"
  let probe ← IO.asTask (reconcile (if found then due + 61 else expiry.toUInt64 + 31))
  withMockNodeRequest fd fun conn req => do
    check (req.method == "GET" && req.path == s!"/jobs/{jid}") "authoritative probe uses the original job"
    if found then mockNodeReply conn "200 OK" s!"\{\"job_id\":\"{jid}\",\"state\":\"running\"}"
    else mockNodeReply conn "404 Not Found" "job not found"
  let attached ← IO.ofExcept probe.get
  if found then
    check (attached == 1 && (← state) == "4:" && (← jobs) == "1" &&
      (← cellOf db "SELECT placement_job_id FROM missions WHERE id=?1;" #[mid]) == jid &&
      (← cellOf store.projectsDb "SELECT state FROM remote_jobs WHERE job_id=?1;" #[jid]) == "running")
      "reconciliation adopts acceptance and retires the original occurrence"
    check ((← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id=?1;" #[child]) == s!"4:coalesced:{cid}" &&
      (← cellOf db "SELECT phase || ':' || request_id FROM mission_continuations WHERE id=?1;" #[changed]) == "1:replacement")
      "lost ACK retires only the exact companion occurrence in the accepted turn"
    check ((← tick (due + 600)) == 0 && (← jobs) == "1") "accepted wake-up never creates a second job"
  else
    check (attached == 0 && (← state) == "1:launch_retry:1" && (← jobs) == "1")
      "authoritative absence re-arms the same occurrence"
    let deadline := (← cellOf db "SELECT due_epoch FROM mission_continuations WHERE id=?1;" #[cid]).toNat?.getD 0
    check (deadline > 0 && (← tick (deadline.toUInt64 - 1)) == 0 && (← jobs) == "1") "remote retry waits for backoff"
    let retry ← IO.asTask (tick deadline.toUInt64)
    withMockNodeRequest fd fun conn req => do
      let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "remote wake-up retry body")
      check (req.method == "POST" && req.path == "/jobs" && body.fieldStr? "job_id" != some jid)
        "only after a negative receipt can a later attempt mint another job"
      mockNodeReply conn "422 Unprocessable Entity" "fixture rejection"
    check ((← IO.ofExcept retry.get) == 0 && (← jobs) == "2" && (← state) == "1:launch_retry:2")
      "one definite failure schedules one later attempt"
    -- Remove the fixture's next retry before the rest of this suite advances the clock.
    discard <| hostedStop store mid "t-stop"
  check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='user_message';" #[mid]) == "1")
    "remote retries record the wake-up prompt once"

/-- The node's log can contain an old authentication failure even when MCP
    cancelled the turn. Only a committed provider interruption can park a login. -/
private def verifyPlanCancelOrder (root : String) : IO Unit := do
  for mode in #["mcp-first","poll-first","watchdog","provider"] do
    let .ok store ← openCoreStore s!"{root}/plan-cancel-{mode}" | throw (IO.userError "cancel store")
    try
      let sql := usageFixtureSql store
      sql "INSERT INTO missions(id,status,run_generation,placement_job_id) VALUES('m','active',1,'job');"
      sql "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) VALUES('job','m','node','cancelled','{}');"
      if mode == "watchdog" then
        sql "UPDATE remote_node_jobs SET payload_json=json_object('core_stop_source','watchdog');"
      else if mode != "provider" then
        sql "UPDATE remote_node_jobs SET payload_json=json_object('core_stop_source','mcp');"
      seedPollerRun store "m" "job"
      seedPlanLoan store "m" "job"
      OrbCore.GoogleAiPlanAccounts.update store.rootDir fun st =>
        ({ st with logins := #[{ account := "fixture", harness := "pi" }] }, ())
      let poll := applyLateRemoteCancelFence store none "m" "job" "interrupted" "provider_error" "" "t1" 1
        (planFailure? := some ("provider authentication required", 100))
      let stop := applyLateRemoteCancelFence store none "m" "job" "cancelled" "cancelled" "" "t1" 1
      let first := if mode == "mcp-first" then stop else poll
      let late := if mode == "mcp-first" then poll else stop
      let .ok true ← first | throw (IO.userError s!"{mode} cancellation commit")
      check (!(← hasPlanLoan store "m" "job")) s!"{mode} winner released the grant"
      seedPlanLoan store "m" "replacement"
      let .ok false ← late | throw (IO.userError s!"{mode} cancellation replay")
      check (← hasPlanLoan store "m" "replacement") s!"{mode} replay preserves replacement"
      let state ← OrbCore.GoogleAiPlanAccounts.load store.rootDir
      let expected := if mode == "provider" then "reconnect" else "ok"
      check ((state.logins[0]?.map (·.status)) == some expected) s!"{mode} committed cause controls provider outcome"
      let reason := if mode == "provider" then "provider_error" else if mode == "watchdog" then "harness_no_output" else "cancelled"
      check ((← cellOf store.missionsDb "SELECT terminal_reason FROM mission_runs WHERE remote_job_id='job';") == reason)
        s!"{mode} committed run cause"
      if mode == "provider" then
        -- Recreate the interval between receipt commit and plan settlement.
        seedPlanLoan store "m" "job"
        OrbCore.GoogleAiPlanAccounts.update store.rootDir fun st =>
          ({ st with logins := #[{ account := "fixture", harness := "pi" }] }, ())
        sql ("UPDATE remote_node_jobs SET payload_json=json_set(" ++
             "CASE WHEN json_valid(payload_json) THEN payload_json ELSE '{}' END," ++
             "'$.pending_plan_settlement','provider_error'," ++
             "'$.pending_plan_error','provider authentication required'," ++
             "'$.pending_plan_at',100) WHERE mission_id='m' AND job_id='job';")
        let .ok false ← late | throw (IO.userError "provider winner replay")
        check (← hasPlanLoan store "m" "job") "late stop stole the provider winner's loan"
        -- A-01: Restart recovery must finish the committed provider_error obligation,
        -- park the sign-in as reconnect, clear pending_plan_settlement, and keep replacement loans.
        recoverLostPlanGrants store
        check (!(← hasPlanLoan store "m" "job") && (← hasPlanLoan store "m" "replacement"))
          "restart finishes crashed provider_error grant without touching replacement"
        let recoveredState ← OrbCore.GoogleAiPlanAccounts.load store.rootDir
        check ((recoveredState.logins[0]?.map (·.status)) == some "reconnect")
          "restart preserves provider_error sign-in reconnect outcome after crash"
        check ((← cellOf store.missionsDb
            "SELECT COALESCE(json_extract(payload_json,'$.pending_plan_settlement'),'') FROM remote_node_jobs WHERE job_id='job';") == "")
          "restart clears completed pending_plan_settlement obligation"
      else
        -- A-01 (non-provider cancel/watchdog crash before abandonRemoteTurn):
        seedPlanLoan store "m" "job"
        sql ("UPDATE remote_node_jobs SET payload_json=json_set(" ++
             "CASE WHEN json_valid(payload_json) THEN payload_json ELSE '{}' END," ++
             "'$.pending_plan_settlement','abandon') WHERE mission_id='m' AND job_id='job';")
        recoverLostPlanGrants store
        check (!(← hasPlanLoan store "m" "job") && (← hasPlanLoan store "m" "replacement"))
          s!"{mode} restart abandons crashed cancel grant without touching replacement"
        let recoveredState ← OrbCore.GoogleAiPlanAccounts.load store.rootDir
        check ((recoveredState.logins[0]?.map (·.status)) == some "ok")
          s!"{mode} restart abandon leaves sign-in ok"
    finally closeCoreStore store
  -- A-03: Definite submission rejection (`submitting -> failed` with zero `mission_runs` rows)
  -- crashing before post-transaction grant abandonment and proxy-token revocation must recover
  -- on restart without disturbing still-ambiguous `uncertain`/`submitting` submissions.
  let .ok rejStore ← openCoreStore s!"{root}/plan-rejected-submission-crash" | throw (IO.userError "rejected submission store")
  try
    let rsql := usageFixtureSql rejStore
    rsql "INSERT INTO missions(id,status,run_generation) VALUES('m-rej','awaiting_user',1);"
    let .ok rejTok ← mintMissionProxyToken rejStore "m-rej" "" 2000000000
      | throw (IO.userError "rejected submission proxy token mint")
    let rejSha := missionProxyTokenSha256 rejTok
    rsql ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) " ++
          s!"VALUES('j-rej-failed','m-rej','node','failed',json_object('proxy_token_sha256','{rejSha}'));")
    rsql ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) " ++
          "VALUES('j-rej-uncertain','m-rej','node','uncertain','{}');")
    seedPlanLoan rejStore "m-rej" "j-rej-failed"
    seedPlanLoan rejStore "m-rej" "j-rej-uncertain"
    recoverLostPlanGrants rejStore
    check (!(← hasPlanLoan rejStore "m-rej" "j-rej-failed") &&
      (← hasPlanLoan rejStore "m-rej" "j-rej-uncertain") &&
      (← cellOf rejStore.missionsDb "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id='m-rej' AND revoked=0;") == "0")
      "restart abandons definitively failed unattached submission grant and revokes its proxy token while retaining uncertain submissions"
  finally closeCoreStore rejStore

/-- A 404 that lost the race to attachment must not interrupt the winner
    or release its grant. A negative probe at the lease boundary is premature. -/
private def verifyMissingPlanReceipt (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root : String) (attach : Bool) : IO Unit := do
  let db := store.missionsDb
  let mid := if attach then "plan-attach" else "plan-missing"
  let jid := s!"job-{mid}"
  let .ok _ ← execParamQuery db
    "INSERT INTO missions(id,title,status,backend,placement_kind,created_at,updated_at) VALUES(?1,'turn','active','pi','managed','t0','t0');" #[mid]
    | throw (IO.userError "missing plan mission")
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) VALUES(?1,?2,'mockwakeup','uncertain',?3,'t0','t0');"
    #[jid, mid, "{\"backend\":\"pi\",\"submit_lease_expires\":1000}"]
    | throw (IO.userError "missing plan job")
  seedPlanLoan store mid jid
  let probe := fun (now : UInt64) (body : String) (wins : Bool) => do
    let task ← IO.asTask (reconcileUncertainRemoteSubmissions store none none none sup root false (some now))
    withMockNodeRequest fd fun conn req => do
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "probe pending plan job"
      if wins then
        let .ok _ ← execParamQuery db
          "UPDATE remote_node_jobs SET state='running' WHERE job_id=?1;" #[jid]
          | throw (IO.userError "concurrent plan attach")
        pure ()
      mockNodeReply conn "404 Not Found" body
    check ((← IO.ofExcept task.get) == 0) "no second attach"
  for body in #["{}", "{\"job_id\":\"other\"}", renderCompact (.obj #[("job_id", .str jid), ("mission_id", .str "other")])] do
    let task ← IO.asTask (reconcileUncertainRemoteSubmissions store none none none sup root false (some 1030))
    withMockNodeRequest fd fun conn req => do
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "probe pending plan job identity"
      mockNodeReply conn "200 OK" body
    check ((← IO.ofExcept task.get) == 0 && (← hasPlanLoan store mid jid) &&
      (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "uncertain")
      "generic and foreign 200 replies cannot claim a pending plan job"
  probe 1030 "job not found" false
  probe 1031 "gateway not found" false
  check ((← hasPlanLoan store mid jid) &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "uncertain")
    "early and ambiguous 404s retain the pending job and plan loan"
  probe 1031 s!"job {jid} not found" attach
  check ((← hasPlanLoan store mid jid) == attach &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == (if attach then "running" else "failed") &&
    (← cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]) == (if attach then "active" else "interrupted"))
    "the pending receipt winner alone owns plan cleanup and interruption"

private def verifyRemoteWakeupHttp503AndStopFence (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) : IO Unit := do
  let db := store.missionsDb
  let cid := s!"c-{mid}"
  let due ← nowEpoch
  let .ok _ ← registerContinuation store
    { id := cid, missionId := mid, requestId := cid, prompt := "uncertain 503 then stop", reason := "test",
      source := "mcp", triggerKind := "time", dueEpoch := due } (due - 1) "t0"
    | throw (IO.userError "remote 503 wake-up registration")
  let tick := fun t => tickContinuationScheduler store none none none sup none root none (some t)
  let reconcile := fun now => reconcileUncertainRemoteSubmissions store none none none sup root false (some now)
  let launch ← IO.asTask (tick due)
  let posted ← IO.mkRef ""
  withMockNodeRequest fd fun conn req => do
    let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "remote 503 POST body")
    let jid := (body.fieldStr? "job_id").getD ""
    check (req.method == "POST" && req.path == "/jobs" && !jid.isEmpty) "503 fixture submits remote wake-up"
    posted.set jid
    mockNodeReply conn "503 Service Unavailable" "upstream proxy timeout"
  let jid ← posted.get
  check ((← IO.ofExcept launch.get) == 0 &&
    (← cellOf db "SELECT phase || ':' || dispatch_job_id FROM mission_continuations WHERE id=?1;" #[cid]) == s!"2:{jid}" &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "uncertain")
    "HTTP 503 leaves the original job bound and uncertain instead of blindly retrying"
  check ((← tick (due + 600)) == 0 && (← cellOf db "SELECT COUNT(*) FROM remote_node_jobs WHERE mission_id=?1;" #[mid]) == "1")
    "HTTP 503 uncertain claim blocks duplicate submissions before reconciliation"
  -- Operator stops the mission before reconciliation learns the node had accepted the job.
  let .ok _ ← hostedStop store mid "t-stop" | throw (IO.userError "stop during uncertain remote wake-up")
  seedPlanLoan store mid jid
  for reply in #["{}", "{\"job_id\":\"other\",\"state\":\"cancelled\"}",
      renderCompact (.obj #[("job_id", .str jid), ("state", .str "running"), ("cancel_requested", .bool true)])] do
    let attempt ← IO.asTask (reconcile (due + 60))
    withMockNodeRequest fd fun conn req => do
      check (req.method == "GET" && req.path == s!"/jobs/{jid}") "retry probes original job"
      mockNodeReply conn "200 OK" s!"\{\"job_id\":\"{jid}\",\"state\":\"running\"}"
    withMockNodeRequest fd fun conn req => do
      check (req.method == "POST" && req.path == s!"/jobs/{jid}/cancel") "retry cancels original job"
      mockNodeReply conn "200 OK" reply
    check ((← IO.ofExcept attempt.get) == 0 && (← hasPlanLoan store mid jid) &&
      (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "uncertain")
      "only the exact terminal cancellation can release a fenced submission"
  let probe ← IO.asTask (reconcile (due + 61))
  withMockNodeRequest fd fun conn req => do
    check (req.method == "GET" && req.path == s!"/jobs/{jid}") "fenced reconciliation probes the original job"
    mockNodeReply conn "200 OK" s!"\{\"job_id\":\"{jid}\",\"state\":\"running\"}"
  withMockNodeRequest fd fun conn req => do
    check (req.method == "POST" && req.path == s!"/jobs/{jid}/cancel") "fenced accepted job is cancelled on the node"
    mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "cancelled")]))
  check ((← IO.ofExcept probe.get) == 0 && !(← hasPlanLoan store mid jid) &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "cancelled" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id=?1 AND revoked=0;" #[mid]) == "0" &&
    (← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id=?1;" #[cid]) == "4:wakeup_claim_fenced" &&
    (← cellOf db "SELECT status || ':' || terminal_reason FROM missions WHERE id=?1;" #[mid]) == "interrupted:hosted_stop")
    "Stop-fenced uncertain remote wake-up cancels the original job, revokes proxy token, and retires as wakeup_claim_fenced"

private def verifyRemoteWakeupDirectStopAndStartupFence (store : CoreStore) (sup : RemoteJobSupervisor)
    (fd : LeanSys.Posix.Fd) (root mid : String) : IO Unit := do
  let db := store.missionsDb
  let cid := s!"c-{mid}"
  let due ← nowEpoch
  let .ok _ ← registerContinuation store
    { id := cid, missionId := mid, requestId := cid, prompt := "direct 200 stop race", reason := "test",
      source := "mcp", triggerKind := "time", dueEpoch := due } (due - 1) "t0"
    | throw (IO.userError "direct stop-race wake-up registration")
  let tick := fun t => tickContinuationScheduler store none none none sup none root none (some t)
  let launch ← IO.asTask (tick due)
  let posted ← IO.mkRef ""
  withMockNodeRequest fd fun conn req => do
    let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "direct stop POST body")
    let jid := (body.fieldStr? "job_id").getD ""
    check (req.method == "POST" && req.path == "/jobs" && !jid.isEmpty) "direct stop fixture submits remote wake-up"
    posted.set jid
    -- Stop commits while POST /jobs is in flight, before the node replies 200 OK.
    let .ok _ ← hostedStop store mid "t-stop" | throw (IO.userError "direct stop during POST")
    mockNodeReply conn "200 OK" s!"\{\"job_id\":\"{jid}\",\"state\":\"queued\"}"
  let jid ← posted.get
  withMockNodeRequest fd fun conn req => do
    check (req.method == "POST" && req.path == s!"/jobs/{jid}/cancel") "direct Stop-fenced 200 cancels the original job"
    mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str jid), ("state", .str "cancelled")]))
  check ((← IO.ofExcept launch.get) == 0 &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "cancelled" &&
    (← cellOf store.projectsDb "SELECT COUNT(*) FROM remote_jobs WHERE job_id=?1 AND state='running';" #[jid]) == "0" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id=?1 AND revoked=0;" #[mid]) == "0" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='error';" #[mid]) == "0" &&
    (← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id=?1;" #[cid]) == "4:wakeup_claim_fenced" &&
    (← cellOf db "SELECT status || ':' || terminal_reason FROM missions WHERE id=?1;" #[mid]) == "interrupted:hosted_stop")
    "direct Stop-fenced remote wake-up cancels job, leaves no running projectsDb row, revokes proxy token, emits no spurious error, and retires fenced"
  -- Simulate Core crashing mid-POST (`state='submitting'`): startup fence moves it to `uncertain`
  -- and startup reconciliation probes the original job before allowing retry.
  let midCrash := s!"{mid}-crash"
  let cidCrash := s!"c-{midCrash}"
  let jidCrash := "job-wake-crash-submitting"
  let .ok _ ← execParamQuery db
    ("INSERT INTO missions(id,title,status,backend,placement_kind,tags,run_generation,created_at,updated_at) " ++
     "VALUES(?1,'turn','awaiting_user','opencode','managed','[\"remote-node:mockwakeup\"]',1,'t0','t0');") #[midCrash]
    | throw (IO.userError "crash wake-up mission insert")
  let .ok _ ← execParamQuery db
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,dispatch_job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "VALUES(?1,?2,1,2,CAST(?3 AS INTEGER),'time','test','crash recovery',?1,'',?4,'mcp','','',1,'t0','t0');")
    #[cidCrash, midCrash, s!"{due}", jidCrash]
    | throw (IO.userError "crash wake-up continuation insert")
  let .ok crashTok ← mintMissionProxyToken store midCrash "" (due + 86400)
    | throw (IO.userError "crash wake-up proxy token mint")
  let crashTokSha := missionProxyTokenSha256 crashTok
  let payloadMeta := renderCompact (.obj #[
    ("backend", .str "opencode"), ("wakeup_claim", .str cidCrash), ("wakeup_request", .str cidCrash),
    ("wakeup_generation", .num "1"), ("wakeup_lease_expires", JVal.uint64 (due + 900)),
    ("proxy_token_sha256", .str crashTokSha)])
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) VALUES(?1,?2,'mockwakeup','submitting',?3,'t0','t0');"
    #[jidCrash, midCrash, payloadMeta]
    | throw (IO.userError "crash wake-up job insert")
  let .ok () ← fenceInterruptedRemoteSubmissions store | throw (IO.userError "startup fence failed")
  check ((← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jidCrash]) == "uncertain")
    "startup fence transitions crashed submitting remote wake-up to uncertain"
  let startupProbe ← IO.asTask (reconcileUncertainRemoteSubmissions store none none none sup root true (some (due + 950)))
  withMockNodeRequest fd fun conn req => do
    check (req.method == "GET" && req.path == s!"/jobs/{jidCrash}") "startup reconciliation probes the crashed original job"
    mockNodeReply conn "404 Not Found" "job not found"
  check ((← IO.ofExcept startupProbe.get) == 0 &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jidCrash]) == "failed" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id=?1 AND revoked=0;" #[midCrash]) == "0" &&
    (← cellOf db "SELECT phase || ':' || error || ':' || dispatch_job_id FROM mission_continuations WHERE id=?1;" #[cidCrash]) == "1:launch_retry:1:")
    "startup reconciliation re-arms a crashed remote wake-up once and revokes its proxy token after authoritative absence past lease expiry"
  -- A wake-up launched on an `interrupted:remote_goal_stopped` mission carries both `wakeup_*`
  -- and `completed_goal_*` metadata; authoritative 404 past lease expiry must still settle and re-arm the wake-up.
  let midGoalWake := s!"{mid}-goal-wake"
  let cidGoalWake := s!"c-{midGoalWake}"
  let jidGoalWake := "job-wake-goal-stopped-404"
  let .ok _ ← execParamQuery db
    ("INSERT INTO missions(id,title,status,terminal_reason,backend,placement_kind,tags,run_generation,created_at,updated_at) " ++
     "VALUES(?1,'turn','interrupted','remote_goal_stopped','opencode','managed','[\"remote-node:mockwakeup\"]',1,'t0','t0');") #[midGoalWake]
    | throw (IO.userError "goal-stopped wake-up mission insert")
  let .ok _ ← execParamQuery db
    ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,dispatch_job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
     "VALUES(?1,?2,1,2,CAST(?3 AS INTEGER),'time','test','goal stopped wakeup',?1,'',?4,'mcp','','',1,'t0','t0');")
    #[cidGoalWake, midGoalWake, s!"{due}", jidGoalWake]
    | throw (IO.userError "goal-stopped wake-up continuation insert")
  let .ok gwTok ← mintMissionProxyToken store midGoalWake "" (due + 86400)
    | throw (IO.userError "goal-stopped wake-up proxy token mint")
  let gwMeta := renderCompact (.obj #[
    ("backend", .str "opencode"), ("wakeup_claim", .str cidGoalWake), ("wakeup_request", .str cidGoalWake),
    ("wakeup_generation", .num "1"), ("wakeup_lease_expires", JVal.uint64 (due + 900)),
    ("completed_goal_generation", .num "1"), ("completed_goal_lease_expires", JVal.uint64 (due + 900)),
    ("proxy_token_sha256", .str (missionProxyTokenSha256 gwTok))])
  let .ok _ ← execParamQuery db
    "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) VALUES(?1,?2,'mockwakeup','uncertain',?3,'t0','t0');"
    #[jidGoalWake, midGoalWake, gwMeta]
    | throw (IO.userError "goal-stopped wake-up job insert")
  let gwProbe ← IO.asTask (reconcileUncertainRemoteSubmissions store none none none sup root false (some (due + 950)))
  withMockNodeRequest fd fun conn req => do
    check (req.method == "GET" && req.path == s!"/jobs/{jidGoalWake}") "reconciliation probes goal-stopped remote wake-up job"
    mockNodeReply conn "404 Not Found" "job not found"
  check ((← IO.ofExcept gwProbe.get) == 0 &&
    (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jidGoalWake]) == "failed" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id=?1 AND revoked=0;" #[midGoalWake]) == "0" &&
    (← cellOf db "SELECT phase || ':' || error || ':' || dispatch_job_id FROM mission_continuations WHERE id=?1;" #[cidGoalWake]) == "1:launch_retry:1:")
    "reconciliation of a wake-up on an interrupted:remote_goal_stopped mission settles and re-arms the claim instead of stranding phase=2"

def r24_lost_reply_is_uncertain_not_rejected : IO Unit := do
  let receipt := JVal.obj #[
    ("action_id", .str "r24-lost"), ("state", .str "uncertain"),
    ("status", .str "uncertain"), ("accepted", .str "unknown"),
    ("error", .str "transport_unavailable")]
  check (verifyReceiptWord receipt true == 259 && receipt.fieldStr? "accepted" == some "unknown") "lost reply is uncertain"

def r24_failed_enqueue_is_not_success : IO Unit := do
  let receipt := JVal.obj #[("state", .str "failed"), ("status", .str "failed"), ("accepted", .str "no"), ("error", .str "enqueue_failed")]
  check (verifyReceiptWord receipt == 16777474) "failed enqueue is rejected"

def r24_failed_dispatch_is_not_success : IO Unit := do
  let receipt := JVal.obj #[("state", .str "failed"), ("status", .str "failed"), ("accepted", .str "no"), ("error", .str "remote_dispatch_failed")]
  check (verifyReceiptWord receipt == 16777474) "failed dispatch is rejected"

def r24_failed_cancel_is_not_success : IO Unit := do
  let receipt := JVal.obj #[("state", .str "failed"), ("status", .str "failed"), ("accepted", .str "no"), ("error", .str "cancel_failed")]
  check (verifyReceiptWord receipt == 16777474) "failed cancel is rejected"

def r24_cancel_without_remote_job_is_success (receipt : JVal) : IO Unit := do
  check (verifyReceiptWord receipt == 65793 &&
    (receipt.fieldOrNull "result").fieldStr? "status" == some "cancelled")
    "local cancellation succeeds when no remote job exists"

def r24_concurrent_same_key_mutates_once (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let args := .obj #[("mission_id", .str "m-tools"), ("content", .str "r24 concurrent"), ("idempotency_key", .str "r24-concurrent-key")]
  let t1 ← IO.asTask (OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000)
  let t2 ← IO.asTask (OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000)
  let a := match t1.get with | .ok x => x | .error _ => ""
  let b := match t2.get with | .ok x => x | .error _ => ""
  let aid x := (((OrbBin.Json.parse x).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
  check (aid a == aid b && aid a != "") "same-key callers share one stored receipt"
  check ((← cellOf store.askDb "SELECT COUNT(*) FROM operator_notes WHERE content='r24 concurrent';") == "1")
    "same-key concurrent callers insert exactly one note"

def r24_receipt_insert_failure_blocks_mutation (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let args := .obj #[("mission_id", .str "m-tools"), ("content", .str "r24 reservation"), ("idempotency_key", .str "r24-reservation-key")]
  let .ok _ ← execParamQuery store.projectsDb
      "CREATE TRIGGER r24_deny_reservation BEFORE INSERT ON mcp_actions_v1 BEGIN SELECT RAISE(ABORT,'injected reservation failure'); END;" #[]
    | throw (IO.userError "reservation failure trigger failed")
  try
    let raw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000
    check ((raw.splitOn "receipt_reservation_failed").length > 1) "reservation failure is reported"
    check ((← cellOf store.askDb "SELECT COUNT(*) FROM operator_notes WHERE content='r24 reservation';") == "0")
      "failed reservation prevents note mutation"
  finally
    let .ok _ ← execParamQuery store.projectsDb "DROP TRIGGER r24_deny_reservation;" #[]
      | throw (IO.userError "reservation failure trigger cleanup failed")

def r24_same_key_retry_returns_stored_receipt (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let args := .obj #[("mission_id", .str "m-tools"), ("content", .str "r24 replay"), ("idempotency_key", .str "r24-replay-key")]
  let first ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000
  let second ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000
  let aid x := (((OrbBin.Json.parse x).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
  check (aid first == aid second && aid first != "") "same-key retry returns stored receipt"
  check ((← cellOf store.askDb "SELECT COUNT(*) FROM operator_notes WHERE content='r24 replay';") == "1")
    "replay does not insert another note"

def r24_failed_remote_cancel_survives_ledger_rewrite (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  -- Keep the local write-failure case independent. A job without a current
  -- run or a node ID is fenced before delivery and cannot test missing transport.
  let claims := { claims with missionId := "r24-remote" }
  let setup (sql : String) : IO Unit := do
    let .ok _ ← execParamQuery store.missionsDb sql #[] | throw (IO.userError sql)
  setup "INSERT INTO missions(id,status,run_generation,placement_job_id) VALUES('r24-remote','active',1,'r24-cancel-job');"
  setup "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('r24-run','r24-remote',1,'running','r24-cancel-job');"
  setup "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES('r24-cancel-job','r24-remote','r24-missing-node','running');"
  setup "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES('r24-unowned','r24-remote','r24-missing-node','running');"
  let args := JVal.obj #[("mission_id", .str claims.missionId), ("idempotency_key", .str "r24-cancel-failed")]
  discard <| OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "cancel_mission" args 4000000000
  check ((← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id='r24-cancel-job';") == "cancel_requested")
    "missing node leaves the owned stop pending until a receipt arrives"
  check ((← cellOf store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id='r24-unowned';") == "running")
    "a newer unowned job is not a cancellation target"
  check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE retry_key='r24-cancel-failed';") == "uncertain")
    "failed cancellation remains uncertain after ledger rewrite"
  let replay ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "cancel_mission" args 4000000000
  let receipt := ((OrbBin.Json.parse replay).toOption.getD .null).fieldOrNull "result"
  check (receipt.fieldStr? "state" == some "uncertain" && receipt.fieldStr? "accepted" == some "unknown" &&
    receipt.fieldStr? "message" == some "remote cancellation not confirmed for this job")
    "retry preserves the unconfirmed delivery outcome for the owned job"
  check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id='r24-remote';") == "active")
    "failed remote cancellation does not claim mission termination"

def r24_invalid_send_settles (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let args := JVal.obj #[("mission_id", .str "m-tools"), ("idempotency_key", .str "r24-invalid-send")]
  discard <| OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000
  check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE retry_key='r24-invalid-send';") == "failed")
    "invalid send settles reserved row as failed"
  let before ← cellOf store.projectsDb "SELECT updated_at FROM mcp_actions_v1 WHERE retry_key='r24-invalid-send';"
  discard <| OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000001
  check ((← cellOf store.projectsDb "SELECT updated_at FROM mcp_actions_v1 WHERE retry_key='r24-invalid-send';") == before)
    "refusal replay does not resettle"

def r24_note_write_failure_is_not_success (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let .ok _ ← execParamQuery store.askDb
      "CREATE TRIGGER r24_deny_note BEFORE INSERT ON operator_notes BEGIN SELECT RAISE(ABORT,'injected note failure'); END;" #[]
    | throw (IO.userError "note trigger failed")
  try
    let args := JVal.obj #[("mission_id", .str "m-tools"), ("content", .str "r24 denied note"), ("idempotency_key", .str "r24-note-failed")]
    discard <| OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000
    check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE retry_key='r24-note-failed';") == "uncertain")
      "failed note write is not successful delivery"
  finally
    let .ok _ ← execParamQuery store.askDb "DROP TRIGGER r24_deny_note;" #[]
      | throw (IO.userError "note trigger cleanup failed")

def r24_exception_and_restart (store : CoreStore) (claims : McpSessionClaims) : IO Unit := do
  for (id, tool, state) in #[("r24-throw", "send_message_to_mission", "accepted"),
      ("r24-abandoned", "cancel_mission", "running"), ("r24-provider", "spawn_managed_machine", "accepted")] do
    let .ok _ ← execParamQuery store.projectsDb
        "INSERT INTO mcp_actions_v1(id,owner,scope,retry_key,fingerprint,principal,tool,arguments,state,result,created_at,updated_at) VALUES(?1,'m-tools',?2,?1,'{}','test',?3,'{}',?4,'{}','t0','t0');"
        #[id, s!"{claims.sessionId}:{claims.missionId}:{tool}", tool, state]
      | throw (IO.userError "exception/restart fixture failed")
  -- The current-master startup hook does not recover generic rows.
  let .ok _ ← OrbCore.ManagedSpawnActions.fenceInterrupted store | throw (IO.userError "spawn fence failed")
  check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE id='r24-abandoned';") == "running")
    "reproduce spawn-only hook leaving generic action abandoned"
  let providerBefore ← cellOf store.projectsDb "SELECT result FROM mcp_actions_v1 WHERE id='r24-provider';"
  let raw ← OrbCore.McpGateway.withReservedMcpOutcome store claims "" "send_message_to_mission" "r24-throw" "t1"
    (throw (IO.userError "injected throw after reservation"))
  check (((OrbBin.Json.parse raw).toOption.getD .null |>.fieldOrNull "result").fieldStr? "accepted" == some "unknown")
    "exception first response is unknown"
  check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE id='r24-throw';") == "uncertain")
    "exception settles accepted row"
  let .ok _ ← OrbCore.McpGateway.fenceInterruptedGenericActions store | throw (IO.userError "generic fence failed")
  check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE id='r24-abandoned';") == "uncertain") "generic restart fences abandoned row"
  check ((← cellOf store.projectsDb "SELECT result FROM mcp_actions_v1 WHERE id='r24-provider';") == providerBefore) "generic fence excludes provider"
  check ((← cellOf store.projectsDb "SELECT updated_at FROM mcp_actions_v1 WHERE id='r24-throw';") == "t1") "restart leaves settled rows unchanged"

def r24_settlement_write_failure (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let .ok _ ← execParamQuery store.projectsDb
      "CREATE TRIGGER r24_deny_success BEFORE UPDATE ON mcp_actions_v1 WHEN NEW.state='succeeded' BEGIN SELECT RAISE(ABORT,'injected settlement failure'); END;" #[]
    | throw (IO.userError "settlement trigger failed")
  try
    let args := JVal.obj #[("mission_id", .str "m-tools"), ("content", .str "r24 settlement"), ("idempotency_key", .str "r24-settlement-failed")]
    for _ in [0:2] do
      let raw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "send_message_to_mission" args 4000000000
      let receipt := ((OrbBin.Json.parse raw).toOption.getD .null).fieldOrNull "result"
      check (receipt.fieldStr? "state" == some "uncertain" && receipt.fieldStr? "accepted" == some "unknown") "failed success settlement is uncertain on first response and retry"
      let reply := (OrbBin.Json.parse raw).toOption.getD .null
      if reply.fieldBool? "ok" == some false then
        let err := reply.fieldOrNull "error"
        check (err.fieldStr? "accepted" == some "unknown" && err.fieldBool? "retryable" == some false)
          "adapter error envelope cannot authorize a fresh retry after settlement failure"
    check ((← cellOf store.askDb "SELECT COUNT(*) FROM operator_notes WHERE content='r24 settlement';") == "1") "failed settlement replay cannot duplicate mutation"
  finally
    let .ok _ ← execParamQuery store.projectsDb "DROP TRIGGER r24_deny_success;" #[]
      | throw (IO.userError "settlement trigger cleanup failed")

def r24_cancel_write_failure (store : CoreStore) (root : String) (claims : McpSessionClaims) : IO Unit := do
  let .ok _ ← execParamQuery store.missionsDb
      "CREATE TRIGGER r24_deny_cancel BEFORE UPDATE ON missions WHEN NEW.status='cancelled' BEGIN SELECT RAISE(ABORT,'injected cancellation write failure'); END;" #[]
    | throw (IO.userError "cancel trigger failed")
  try
    let args := JVal.obj #[("mission_id", .str "m-tools"), ("idempotency_key", .str "r24-cancel-write")]
    let raw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims "cancel_mission" args 4000000000
    let receipt := ((OrbBin.Json.parse raw).toOption.getD .null).fieldOrNull "result"
    check (receipt.fieldStr? "state" == some "uncertain" &&
      receipt.fieldStr? "message" == some "mission cancellation write failed")
      "the local cancellation reached the failing write and did not report success"
  finally
    let .ok _ ← execParamQuery store.missionsDb "DROP TRIGGER r24_deny_cancel;" #[]
      | throw (IO.userError "cancel trigger cleanup failed")

def r24_startup_fences_spawn_only (store : CoreStore) : IO Unit := do
  let .ok _ ← execParamQuery store.projectsDb
      ("INSERT INTO mcp_actions_v1(id,owner,scope,retry_key,fingerprint,principal,tool,arguments,state,result,created_at,updated_at) " ++
       "VALUES('r24-fence','m-tools','r24-fence-scope','r24-fence-key','{}','coordinator','spawn_managed_machine','{}','accepted','{}','t0','t0');") #[]
    | throw (IO.userError "fence fixture insert failed")
  let .ok _ ← OrbCore.ManagedSpawnActions.fenceInterrupted store | throw (IO.userError "fence failed")
  check ((← cellOf store.projectsDb "SELECT state FROM mcp_actions_v1 WHERE id='r24-fence';") == "uncertain") "startup fences generic accepted action"

/-- Exercise the actual startup path with an ephemeral listener, not just the helper. -/
private def startupRecovery (root : String) : IO Unit := do
  let work := s!"{root}/recovery-server"
  let data := s!"{work}/.sandboxed-sh"
  IO.FS.createDirAll data
  let .ok seeded ← openCoreStore data | throw (IO.userError "startup recovery seed store")
  try
    for (id, tool, state) in #[("generic-accepted", "start_mission", "accepted"),
        ("generic-running", "resume_mission", "running"),
        ("generic-succeeded", "start_mission", "succeeded"),
        ("generic-failed", "start_mission", "failed"),
        ("generic-uncertain", "start_mission", "uncertain"),
        ("provider-settled", "spawn_managed_machine", "succeeded")] do
      let .ok _ ← execParamQuery seeded.projectsDb
          "INSERT INTO mcp_actions_v1(id,owner,scope,retry_key,fingerprint,principal,tool,arguments,state,result,created_at,updated_at) VALUES(?1,'',?1,?1,'{}','test',?2,'{}',?3,'{}','t0','t0');"
          #[id, tool, state] | throw (IO.userError "startup recovery insert")
  finally
    closeCoreStore seeded
  let exitCode ← runCoreServer {
    host := "127.0.0.1"
    port := 0
    workingDir := work
    devMode := true
  } (some 0)
  check (exitCode == 0) "isolated startup exits zero"
  let .ok recovered ← openCoreStore data | throw (IO.userError "startup recovery read store")
  try
    for id in #["generic-accepted", "generic-running"] do
      check ((← cellOf recovered.projectsDb "SELECT state FROM mcp_actions_v1 WHERE id=?1;" #[id]) == "uncertain")
        s!"actual startup fences {id}"
    for (id, state) in #[("generic-succeeded", "succeeded"), ("generic-failed", "failed"),
        ("generic-uncertain", "uncertain"), ("provider-settled", "succeeded")] do
      check ((← cellOf recovered.projectsDb "SELECT state || ':' || updated_at || ':' || result FROM mcp_actions_v1 WHERE id=?1;" #[id]) == state ++ ":t0:{}")
        s!"actual startup preserves terminal receipt {id}"
  finally
    closeCoreStore recovered

private def verifyNativeOAuthRotation (root : String) : IO Unit := do
  let workRoot := s!"{root}/native-oauth-rot"
  let authDir := s!"{workRoot}/auth"
  IO.FS.createDirAll s!"{workRoot}/.sandboxed-sh"
  IO.FS.createDirAll authDir
  let prevAuthDir ← IO.getEnv "CLI_PROXY_AUTH_DIR"
  let prevCanary ← IO.getEnv "ORB_NATIVE_SUBSCRIPTION_CANARY"
  let prevWsNode ← IO.getEnv "ORB_NATIVE_WORKSPACE_NODE"
  setenvVar "CLI_PROXY_AUTH_DIR" authDir
  unsetenvVar "ORB_NATIVE_SUBSCRIPTION_CANARY"
  unsetenvVar "ORB_NATIVE_WORKSPACE_NODE"
  try
    let .ok store ← openCoreStore s!"{workRoot}/.sandboxed-sh"
      | throw (IO.userError "native oauth rotation store open failed")
    try
      OrbCore.RemoteFleetAndRelay.ensureDurableJobsTable store
      let db := store.missionsDb
      let execute (sql : String) (params : Array String := #[]) : IO Unit := do
        if let .error err ← execParamQuery db sql params then throw (IO.userError err)
      execute "INSERT INTO users(id,username,password_hash,role,unix_username,disabled) VALUES('u-oauth','u-oauth','x','member','orb-oauth',0);"
      execute "INSERT INTO missions(id,owner_user_id,placement_job_id,backend,authority_mode,status,run_generation,owner_epoch,placement_revision) VALUES('m-oauth','u-oauth','j-oauth','antigravity','writer','active',1,1,1);"
      execute "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) VALUES('j-oauth','m-oauth','node-oauth','running','{}');"
      IO.ofExcept (← upsertAIProvider store {
        id := "acct-oauth", name := "Antigravity", providerType := "antigravity",
        apiKey := "cli-proxy-managed", enabled := true
      })
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set db "acct-oauth" none)
      let authFile := s!"{authDir}/antigravity-alice.json"
      let writeAuth := fun (path token email : String) (disabled : Bool) =>
        IO.FS.writeFile path (renderCompact (.obj #[
          ("type", .str "antigravity"), ("prefix", .str "acct-oauth"),
          ("access_token", .str token), ("email", .str email), ("disabled", .bool disabled)
        ]))
      writeAuth authFile "tok-1" "alice@example.test" false
      let now ← coreEpochSec
      let grant ← IO.ofExcept (← mintNativeAntigravityToken store "m-oauth" "u-oauth" "j-oauth" "acct-oauth" "gemini-4-neon" (now + 300) (some "node-oauth"))
      let portRef ← IO.mkRef (none : Option UInt16)
      let baseHub ← OrbCore.ProviderUsageAndLogin.newProviderRuntimeHub
      let hub := { baseHub with resolveTransport? := some fun _ _ => .ok <$> portRef.get }
      let .ok initTuple ← NativeSharedWorkspace.withVerifiedProfile store hub workRoot grant "j-oauth" "node-oauth" "u-oauth"
          fun p tok binding port => pure (.ok (p, tok, binding, port))
        | throw (IO.userError "initial native OAuth profile verification failed")
      let (p0, tok0, binding0, port0) := initTuple
      check (tok0 == "tok-1" && binding0.accountId == "acct-oauth" &&
        binding0.routingFile == "antigravity-alice.json" && binding0.email == "alice@example.test")
        "initial account binding captures accountId, routingFile, and email"
      check ((← NativeSharedWorkspace.authorize store hub workRoot grant "j-oauth" "node-oauth" "u-oauth").toOption == some p0)
        "authorize remains compatible and returns initial placement"

      let verifyCurrent := do
        let accounts ← OrbCore.ProviderUsageAndLogin.loadHydratedProviders store workRoot
        let watchOk := (← NativeSharedWorkspace.placement? store grant "j-oauth" "node-oauth" "u-oauth" (← coreEpochSec)) == some p0 &&
          NativeSharedWorkspace.accountBinding? accounts p0.account == some binding0
        let rpcRes ← NativeSharedWorkspace.withVerifiedProfile store hub workRoot grant "j-oauth" "node-oauth" "u-oauth"
          fun current _ currentBinding currentPort => do
            unless current == p0 && currentBinding == binding0 && currentPort == port0 do
              return .error "native_shared_workspace_denied"
            pure (.ok ())
        return (watchOk && rpcRes.isOk)

      -- 1. Routine access_token rotation on disk preserves accountBinding? and allows turn continuation.
      writeAuth authFile "tok-2-rotated" "alice@example.test" false
      let rotatedAccounts ← OrbCore.ProviderUsageAndLogin.loadHydratedProviders store workRoot
      check (NativeSharedWorkspace.accountBinding? rotatedAccounts "acct-oauth" == some binding0)
        "routine access_token rotation preserves accountBinding?"
      check (← verifyCurrent) "routine access_token rotation allows watch and RPC verification to continue"

      -- 2a. disabled: true immediately fails verification.
      writeAuth authFile "tok-2-rotated" "alice@example.test" true
      check (!(← verifyCurrent)) "disabled: true on auth file fails mid-turn verification"
      writeAuth authFile "tok-2-rotated" "alice@example.test" false
      check (← verifyCurrent) "restored auth file verifies again"

      -- 2b. Emptied access_token immediately fails verification.
      writeAuth authFile "" "alice@example.test" false
      check (!(← verifyCurrent)) "emptied access_token fails mid-turn verification"
      writeAuth authFile "tok-3" "alice@example.test" false
      check (← verifyCurrent) "non-empty access_token verifies again"

      -- 2c. SQLite enabled = 0 immediately fails verification.
      execute "UPDATE ai_providers SET enabled=0 WHERE id='acct-oauth';"
      check (!(← verifyCurrent)) "enabled = 0 in ai_providers fails mid-turn verification"
      execute "UPDATE ai_providers SET enabled=1 WHERE id='acct-oauth';"
      check (← verifyCurrent) "re-enabled ai_providers verifies again"

      -- 2d. Duplicate claim / file rebinding immediately fails verification.
      IO.ofExcept (← upsertAIProvider store {
        id := "acct-oauth-dup", name := "Antigravity Dup", providerType := "antigravity",
        apiKey := "cli-proxy-managed", enabled := true
      })
      IO.FS.writeFile s!"{workRoot}/.sandboxed-sh/ai_providers.json"
        (renderCompact (.arr #[.obj #[("id", .str "acct-oauth-dup"), ("provider_type", .str "antigravity"), ("cli_proxy_auth_file", .str "antigravity-alice.json")]]))
      check (!(← verifyCurrent)) "duplicate claim on routing file fails mid-turn verification"
      IO.FS.removeFile s!"{workRoot}/.sandboxed-sh/ai_providers.json"
      execute "DELETE FROM ai_providers WHERE id='acct-oauth-dup';"
      check (← verifyCurrent) "clearing duplicate claim verifies again"

      let altFile := s!"{authDir}/antigravity-bob.json"
      writeAuth altFile "tok-3" "alice@example.test" false
      IO.FS.removeFile authFile
      check (!(← verifyCurrent)) "routing file rebinding fails mid-turn verification"
      writeAuth authFile "tok-3" "alice@example.test" false
      IO.FS.removeFile altFile
      check (← verifyCurrent) "restored routing file verifies again"

      -- 2e. Email change immediately fails verification.
      writeAuth authFile "tok-3" "changed@example.test" false
      check (!(← verifyCurrent)) "email change on auth file fails mid-turn verification"
      writeAuth authFile "tok-3" "alice@example.test" false
      check (← verifyCurrent) "restored email verifies again"

      -- 2f. Placement / country / port change immediately fails verification.
      portRef.set (some 41001)
      check (!(← verifyCurrent)) "transport port mismatch fails mid-turn verification"
      portRef.set none
      execute "UPDATE account_vpn_routes SET country='DE', generation=2 WHERE account_id='acct-oauth';"
      check (!(← verifyCurrent)) "country / route_generation change fails mid-turn verification"
      execute "UPDATE account_vpn_routes SET country='', generation=1 WHERE account_id='acct-oauth';"
      execute "UPDATE missions SET run_generation=2 WHERE id='m-oauth';"
      check (!(← verifyCurrent)) "mission run_generation placement change fails mid-turn verification"
    finally
      closeCoreStore store
  finally
    match prevAuthDir with | some v => setenvVar "CLI_PROXY_AUTH_DIR" v | none => unsetenvVar "CLI_PROXY_AUTH_DIR"
    match prevCanary with | some v => setenvVar "ORB_NATIVE_SUBSCRIPTION_CANARY" v | none => unsetenvVar "ORB_NATIVE_SUBSCRIPTION_CANARY"
    match prevWsNode with | some v => setenvVar "ORB_NATIVE_WORKSPACE_NODE" v | none => unsetenvVar "ORB_NATIVE_WORKSPACE_NODE"

private def verifyNativeApprovalBudget (root : String) : IO Unit := do
  -- Production Neon spent 158 seconds on one turn with three sequential permissions.
  let openWait : NativeSharedWorkspace.ApprovalWait := ⟨20000, some 130000⟩
  check (!(NativeSharedWorkspace.turnExpired 0 158000 openWait)) "approval wait preserves active model time"
  let finishedWait : NativeSharedWorkspace.ApprovalWait := ⟨openWait.totalMs 158000, none⟩
  check (!(NativeSharedWorkspace.turnExpired 0 197999 finishedWait) &&
    NativeSharedWorkspace.turnExpired 0 198000 finishedWait) "model budget resumes after consent"
  check (NativeSharedWorkspace.turnExpired 0 150000 {} &&
    NativeSharedWorkspace.turnExpired 0 600000 ⟨0, some 0⟩) "ordinary and absolute Goal limits"
  check (NativeSharedWorkspace.turnReadTimeoutSecs false == 155 &&
    NativeSharedWorkspace.turnReadTimeoutSecs true == 605) "worker waits through the holder's hard deadline"
  let .ok store ← openCoreStore s!"{root}/native-ticket" | throw (IO.userError "native approval fixture")
  try
    OrbCore.RemoteFleetAndRelay.ensureDurableJobsTable store
    let db := store.missionsDb
    let execute := fun sql => do
      if let .error err ← execParamQuery db sql #[] then throw (IO.userError err)
    execute "INSERT INTO missions(id,owner_user_id,placement_job_id,goal_mode,status,run_generation) VALUES('m','member','j',1,'active',8);"
    execute "INSERT INTO remote_node_jobs(job_id,mission_id,state,payload_json) VALUES('j','m','running','{\"goal_claim\":\"c\",\"goal_generation\":7}');"
    execute "INSERT INTO mission_runs(id,mission_id,remote_job_id,generation,execution_state) VALUES('r','m','j',8,'running');"
    let placement : NativeSharedWorkspace.Placement :=
      ⟨"m", "member", "orb-member", "j", "node", "account", "model", false, 8, 1, 1, "", 1, 200⟩
    let empty ← NativeSharedWorkspace.childContext store placement
    check (empty.contains "no direct child" && empty.contains "sandboxed/start_mission") "empty Goal starts with creation guidance"
    let child ← newUuidV4
    let foreign ← newUuidV4
    let elsewhere ← newUuidV4
    discard <| execParamQuery db
      "INSERT INTO missions(id,parent_mission_id,owner_user_id) VALUES(?1,'m','member'),(?2,'m','other'),(?3,'elsewhere','member');"
      #[child,foreign,elsewhere]
    let resumed ← NativeSharedWorkspace.childContext store placement
    check (resumed.contains child && resumed.contains "sandboxed/get_mission" && !resumed.contains foreign &&
      !resumed.contains elsewhere) "resumed Goal receives only its own existing child UUID"
    let args := JVal.obj #[("title", .str "test"), ("prompt", .str "test"),
      ("model_override", .str "test"), ("backend", .str "codex")]
    let closed ← IO.mkRef false
    let result ← NativeGoalApproval.ask store placement args 100 (fun id _ => do
      check ((← cellOf db "SELECT decision FROM native_goal_approvals WHERE id=?1;" #[id]) == "pending")
        "permission was pending when the holder expired"
      closed.set true) (do return !(← closed.get))
    check ((← closed.get) && result == .null &&
      (← cellOf db "SELECT COUNT(*) FROM native_goal_approvals;") == "0")
      "holder closure withdraws the ticket before the permission timeout"
    let write := JVal.obj #[("path", .str "summary.md"), ("content", .str "fixture contents")]
    check (!NativeGoalApproval.validWrite (write.setField "path" (.str "../outside")) &&
      !NativeGoalApproval.validWrite (write.setField "path" (.str ".git/config"))) "private and escaping write paths refused"
    let readonly ← NativeGoalApproval.ask store {placement with readonly := true} write 100
      (fun _ _ => throw (IO.userError "readonly approval unexpectedly announced")) (pure true) "write_file"
    check (readonly == .null) "read-only workspace cannot request a write"
    let approved ← NativeGoalApproval.ask store placement write 100 (fun id notice => do
      let label := renderCompact notice
      check (label.contains "summary.md" && label.contains "SHA-256" && !label.contains "fixture contents")
        "approval shows path and hash and omits file contents"
      check ((← NativeGoalApproval.answer store id "other" "m" "accept" 101).isNone)
        "another member cannot accept the file"
      check ((← NativeGoalApproval.answer store id "member" "m" "accept" 101).isSome) "member accepted"
    ) (pure true) "write_file"
    let some ticket := approved.fieldStr? "ticket" | throw (IO.userError "missing approved file ticket")
    for changed in #[write.setField "path" (.str "other.md"), write.setField "content" (.str "different")] do
      check (!(← NativeGoalApproval.consume store placement changed ticket 101 "write_file")) "changed operation refused"
    check ((← NativeGoalApproval.consume store placement write ticket 101 "write_file") &&
      !(← NativeGoalApproval.consume store placement write ticket 101 "write_file")) "one exact write per decision"
  finally
    closeCoreStore store

private def verifyAdminDirectAntigravityStaticTarget (root : String) : IO Unit := do
  let workRoot := s!"{root}/admin-direct-ag"
  let authDir := s!"{workRoot}/auth"
  IO.FS.createDirAll s!"{workRoot}/.sandboxed-sh"
  IO.FS.createDirAll authDir
  let prevAuthDir ← IO.getEnv "CLI_PROXY_AUTH_DIR"
  setenvVar "CLI_PROXY_AUTH_DIR" authDir
  try
    let .ok store ← openCoreStore s!"{workRoot}/.sandboxed-sh"
      | throw (IO.userError "admin direct ag store open failed")
    try
      let db := store.missionsDb
      let execute (sql : String) (params : Array String := #[]) : IO Unit := do
        if let .error err ← execParamQuery db sql params then throw (IO.userError err)
      execute "INSERT INTO users(id,username,password_hash,role,unix_username,disabled) VALUES('u-admin','admin','x','admin','orb-admin',0);"
      execute "INSERT INTO users(id,username,password_hash,role,unix_username,disabled) VALUES('u-member','ben','x','member','orb-ben',0);"
      IO.ofExcept (← upsertAIProvider store {
        id := "ag-admin", name := "Antigravity Admin", providerType := "antigravity",
        apiKey := "cli-proxy-managed", enabled := true
      })
      IO.FS.writeFile s!"{authDir}/antigravity-admin.json" (renderCompact (.obj #[
        ("type", .str "antigravity"), ("prefix", .str "ag-admin"),
        ("access_token", .str "tok-adm"), ("refresh_token", .str "ref-adm"),
        ("email", .str "admin@example.test"), ("disabled", .bool false)
      ]))
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set db "ag-admin" none)
      let staticNodes : Array OrbCore.RemoteFleetAndRelay.StaticRemoteNode := #[
        { id := "ashur", baseUrl := "http://127.0.0.1:9", tokenEnv := "T1", dedicatedOwner? := none },
        { id := "ded-node", baseUrl := "http://127.0.0.1:9", tokenEnv := "T2", dedicatedOwner? := some "u-member" }
      ]
      -- 1. Bootstrap admin on Direct static non-dedicated node resolves to bound OAuth file.
      let okAdmin ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes
      check (okAdmin == some "antigravity-admin.json") "admin on Direct static node resolves bound OAuth file"

      -- 2. Member never qualifies for admin static managed_auth.
      let denyMember ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-member" "u-admin" none .unrestricted false staticNodes
      check (denyMember == none) "member never qualifies for admin static managed_auth"

      -- 3. Dedicated static node is denied; ephemeral managed-* VM requires ManagedComputeStore
      --    and admin ownership (strict tenant isolation for non-admin/member users & member VMs).
      let denyDed ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ded-node" "u-admin" "u-admin" none .unrestricted false staticNodes
      let denyManagedNoStore ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "managed-1234" "u-admin" "u-admin" none .unrestricted false staticNodes
      check (denyDed == none && denyManagedNoStore == none) "dedicated node and managed node without store never qualify"

      let .ok mc ← openManagedComputeStore s!"{workRoot}/managed.db"
        | throw (IO.userError "admin direct ag managed store open failed")
      try
        let insertMc (sql : String) (args : Array String := #[]) : IO Unit := do
          if let .error err ← execParamQuery mc.db sql args then throw (IO.userError err)
        insertMc
          ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
           "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id,provider_id) " ++
           "VALUES('admin-vm-1','sbx-a','boat','small','running','m-a',60,0,0,1,0,'mission','m-a',1,1,'u-admin','p-a');")
        insertMc
          ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents," ++
           "cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id,provider_id) " ++
           "VALUES('member-vm-1','sbx-m','boat','small','running','m-m',60,0,0,1,0,'mission','m-m',1,1,'u-member','p-m');")
        let okAdminManaged ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
          store workRoot "managed-admin-vm-1" "u-admin" "u-admin" none .unrestricted false staticNodes none 0 (some mc)
        let denyMemberOnAdminManaged ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
          store workRoot "managed-admin-vm-1" "u-member" "u-admin" none .unrestricted false staticNodes none 0 (some mc)
        let denyAdminOnMemberManaged ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
          store workRoot "managed-member-vm-1" "u-admin" "u-admin" none .unrestricted false staticNodes none 0 (some mc)
        let denyMemberOnMemberManaged ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
          store workRoot "managed-member-vm-1" "u-member" "u-admin" none .unrestricted false staticNodes none 0 (some mc)
        let denyUnknownManaged ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
          store workRoot "managed-nonexistent" "u-admin" "u-admin" none .unrestricted false staticNodes none 0 (some mc)
        check (okAdminManaged == some "antigravity-admin.json")
          s!"admin-owned managed-* VM resolves bound OAuth file, got {reprStr okAdminManaged}"
        check (denyMemberOnAdminManaged == none && denyAdminOnMemberManaged == none &&
               denyMemberOnMemberManaged == none && denyUnknownManaged == none)
          "strict tenant isolation: members, member-owned VMs, and unknown managed-* VMs are denied"
      finally
        closeManagedComputeStore mc

      -- 4. Holder-backed node or canary-reserved node stays on NativeSharedWorkspace.
      let denyHolder ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted true staticNodes
      let denyCanary ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none (.selected "ashur" "u-member" "ag-admin") false staticNodes
      check (denyHolder == none && denyCanary == none) "holder and canary-reserved nodes stay on NativeSharedWorkspace"

      -- 5. VPN-routed admin account never bypasses VPN via direct node managed_auth.
      execute "UPDATE account_vpn_routes SET country='NL', generation=2 WHERE account_id='ag-admin';"
      let denyVpn ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes
      check (denyVpn == none) "VPN-routed admin account never bypasses VPN"

      -- 5b. Multiple Direct Antigravity accounts follow provider sort_order (Ben ahead of Thomas)
      --     and fall back automatically when the top-priority account is at 100% quota exhaustion.
      execute "UPDATE account_vpn_routes SET country='', generation=3 WHERE account_id='ag-admin';"
      IO.ofExcept (← upsertAIProvider store {
        id := "ag-ben", name := "Antigravity (Ben)", providerType := "antigravity",
        apiKey := "cli-proxy-managed", enabled := true
      })
      IO.FS.writeFile s!"{authDir}/antigravity-ben.json" (renderCompact (.obj #[
        ("type", .str "antigravity"), ("prefix", .str "ag-ben"),
        ("access_token", .str "tok-ben"), ("refresh_token", .str "ref-ben"),
        ("email", .str "ben@example.test"), ("disabled", .bool false)
      ]))
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set db "ag-ben" none)
      execute "UPDATE ai_providers SET sort_order=0 WHERE id='ag-ben';"
      execute "UPDATE ai_providers SET sort_order=1 WHERE id='ag-admin';"
      IO.FS.writeFile s!"{workRoot}/.sandboxed-sh/provider_order.json"
        "{\"ag-ben\":0,\"ag-admin\":1}"
      let preferBen ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000
      check (preferBen == some "antigravity-ben.json")
        s!"expected priority-0 account antigravity-ben.json, got {reprStr preferBen}"
      -- 5b-i. A VPN route on the priority-0 account leaves the Direct account usable: the VPN account
      --       is skipped (never served from the node's shared login), not a reason to refuse everyone.
      execute "INSERT INTO account_vpn_routes(account_id,country,generation) VALUES('ag-ben','NL',7) ON CONFLICT(account_id) DO UPDATE SET country='NL', generation=7;"
      let skipVpnBen ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000
      check (skipVpnBen == some "antigravity-admin.json")
        s!"a VPN-routed priority-0 account must be skipped for the Direct one, got {reprStr skipVpnBen}"
      -- 5b-i'. Where the caller can serve it through its VPN exit (static mesh node, relay configured),
      --        the VPN-routed priority-0 account is selected again, to run from its own login slot.
      let vpnBenAllowed ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000 (allowVpn := true)
      check (vpnBenAllowed == some "antigravity-ben.json")
        s!"with the account relay available the VPN-routed priority-0 account must be selected, got {reprStr vpnBenAllowed}"
      -- 5b-i''. The VPN route of the priority-0 account is only waiting (after a Core restart AirVPN
      --         still lists the previous tunnel): the turn goes to the next account instead of failing.
      let nextWhenWaiting ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000
        (allowVpn := true) (vpnBlocked := fun acct => pure (acct == "ag-ben"))
      check (nextWhenWaiting == some "antigravity-admin.json")
        s!"a waiting VPN route must hand the turn to the next account, got {reprStr nextWhenWaiting}"
      let allWaiting ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000
        (allowVpn := true) (vpnBlocked := fun _ => pure true)
      check (allWaiting == some "antigravity-ben.json")
        s!"with no other account the waiting one is kept, so its route is what gets reported, got {reprStr allWaiting}"
      let slotA := OrbCore.RemoteDispatch.antigravityLoginSlot "cliproxyapi:antigravity:97f0d738b610be9f288f402bcb431aaacf677667c077c620850cc039a21005ce"
      let slotB := OrbCore.RemoteDispatch.antigravityLoginSlot "6DB8666D-1d0a-4935-b562-4a35fa9e0847"
      check (slotA == "cf677667c077c620850cc039a21005ce" && slotA.length == 32 &&
          slotB == "6db8666d1d0a4935b5624a35fa9e0847" && OrbCore.RemoteDispatch.antigravityLoginSlot "::" == "")
        s!"login slots are the last 32 lowercase alphanumerics of the account id, got {slotA} {slotB}"
      execute "UPDATE account_vpn_routes SET country='', generation=8 WHERE account_id='ag-ben';"
      IO.FS.writeFile s!"{authDir}/antigravity-ben.json" (renderCompact (.obj #[
        ("type", .str "antigravity"), ("prefix", .str "ag-ben"),
        ("access_token", .str "tok-ben"), ("refresh_token", .str "ref-ben"),
        ("email", .str "ben@example.test"), ("disabled", .bool false),
        ("sandboxed_gemini_windows", .arr #[.obj #[("used_percent", .num "100.0"), ("reset_at", .num "2000")]])
      ]))
      let fallbackAdmin ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000
      check (fallbackAdmin == some "antigravity-admin.json")
        s!"expected fallback to antigravity-admin.json when priority-0 is at 100%, got {reprStr fallbackAdmin}"

      -- 5b-ii. Live Antigravity CLI 429 RESOURCE_EXHAUSTED parser, durable exhaustion recording,
      --        and automatic quota failover continuation onto the remaining healthy account.
      let scopeFailure := "job preparation I/O error: [orb:harness_exited] Node user manager could not start a transient scope."
      check ((OrbCore.RemoteDispatch.classifyTransientTurnFailureText? scopeFailure).isSome &&
          (OrbCore.RemoteDispatch.antigravityFailureParkSecs? scopeFailure).isNone)
        "scope failure must recover the turn without parking its account"
      let quotaDiag := "RESOURCE_EXHAUSTED (code 429): Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 131h28m56s."
      check (OrbBin.ClaudeControl.parseAntigravityQuotaResetSecs? quotaDiag == some 473336)
        s!"expected 131h28m56s = 473336s, got {reprStr (OrbBin.ClaudeControl.parseAntigravityQuotaResetSecs? quotaDiag)}"
      check (OrbBin.ClaudeControl.parseAntigravityQuotaResetSecs? "Resets in 1d2h3m4s" == some 93784)
        "expected 1d2h3m4s = 93784s"
      let agyErr? := OrbBin.ClaudeControl.antigravityAccountError? quotaDiag
      check (agyErr? == some "Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 131h28m56s).")
        s!"unexpected antigravityAccountError?: {reprStr agyErr?}"
      -- Reset ag-ben auth file back to unexhausted, then trigger live 429 failover settlement.
      IO.FS.writeFile s!"{authDir}/antigravity-ben.json" (renderCompact (.obj #[
        ("type", .str "antigravity"), ("prefix", .str "ag-ben"),
        ("access_token", .str "tok-ben"), ("refresh_token", .str "ref-ben"),
        ("email", .str "ben@example.test"), ("disabled", .bool false)
      ]))
      execute "INSERT INTO missions(id,status,title,backend,run_generation,created_at,updated_at) VALUES('m-agy-quota','active','Acier','antigravity',36,'2026-11-27T19:00:00Z','2026-11-27T19:00:00Z');"
      execute "INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id) VALUES('local-m-agy-quota-36','m-agy-quota',36,'running','local-core');"
      let failoverVerdict? ← OrbCore.RemoteDispatch.settleAntigravityQuotaFailover
        store none none workRoot "m-agy-quota" "2026-11-27T19:33:00Z" 1000 ⟨36, "", ""⟩
        (some quotaDiag) (some "ag-ben") (some "antigravity-ben.json")
      check (failoverVerdict? == some ("awaiting_user", "antigravity_quota_failover"))
        s!"expected quota failover verdict, got {reprStr failoverVerdict?}"
      let afterFailover ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000
      check (afterFailover == some "antigravity-admin.json")
        s!"expected automatic rotation to antigravity-admin.json after live 429, got {reprStr afterFailover}"
      let contRows ← match ← execParamQuery db "SELECT source, phase FROM mission_continuations WHERE mission_id='m-agy-quota' AND source='antigravity-quota-failover';" #[] with
        | .ok rs => pure rs
        | .error e => throw (IO.userError e)
      check (contRows.size == 2) s!"expected 1 armed antigravity-quota-failover continuation, got {contRows.size - 1}"
      -- 5b-iii. Replay of 9 Dec 2026 (mission 947ca1fd on `gemini-4-neon`): a 429 on the account that
      --         ran parks it for Neon's pool, the next Neon dispatch moves to the other account, and
      --         Carbon (another pool) may still use the first. On prod the second dispatch went back
      --         to the exhausted account only because the one healthy account had been parked by a
      --         laptop turn that signed in from its keyring (`antigravityFileLoginEnv`).
      IO.FS.writeFile s!"{authDir}/antigravity-ben.json" (renderCompact (.obj #[
        ("type", .str "antigravity"), ("prefix", .str "ag-ben"),
        ("access_token", .str "tok-ben"), ("refresh_token", .str "ref-ben"),
        ("email", .str "ben@example.test"), ("disabled", .bool false)
      ]))
      let neonBefore ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000 (model := "gemini-4-neon")
      check (neonBefore == some "antigravity-ben.json") s!"Neon starts on the priority-0 account, got {reprStr neonBefore}"
      execute "INSERT INTO missions(id,status,title,backend,model_override,run_generation,created_at,updated_at) VALUES('m-agy-neon','active','Neon','antigravity','gemini-4-neon',1,'2026-12-09T19:31:50Z','2026-12-09T19:31:50Z');"
      execute "INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id) VALUES('local-m-agy-neon-1','m-agy-neon',1,'running','local-core');"
      let neonVerdict? ← OrbCore.RemoteDispatch.settleAntigravityQuotaFailover
        store none none workRoot "m-agy-neon" "2026-12-09T19:32:12Z" 1000 ⟨1, "", ""⟩
        (some "RESOURCE_EXHAUSTED (code 429): Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 96h23m35s.")
        (some "ag-ben") (some "antigravity-ben.json")
      check (neonVerdict? == some ("awaiting_user", "antigravity_quota_failover"))
        s!"a Neon 429 with another healthy account must fail over, got {reprStr neonVerdict?}"
      let neonAfter ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000 (model := "gemini-4-neon")
      check (neonAfter == some "antigravity-admin.json")
        s!"the next Neon dispatch must pick the other account, got {reprStr neonAfter}"
      let carbonAfter ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000 (model := "gemini-4-carbon")
      check (carbonAfter == some "antigravity-ben.json")
        s!"a Neon park must leave Carbon's pool on the first account, got {reprStr carbonAfter}"

      check (OrbCore.ErrorClass.interventionReason? "503 [orb:budget_exhausted]" == some "provider_budget_exhausted" &&
          OrbCore.ErrorClass.interventionReason? "This content was flagged for possible cybersecurity risk." == some "remote_provider_policy" &&
          OrbCore.ErrorClass.interventionReason? "this session was not authenticated with one of your authorized hardware keys" == some "remote_auth_required" &&
          (OrbCore.ErrorClass.interventionReason? "HTTP 503").isNone)
        "manual holds take precedence over transient errors"

      -- A later reset on the failing account must not mask another login's earlier reset.
      execute "INSERT INTO missions(id,status,title,backend,model_override,run_generation,created_at,updated_at) VALUES('m-agy-wait','active','Wait','antigravity','gemini-4-neon',1,'2026-12-19T20:55:17Z','2026-12-19T20:55:17Z');"
      execute "INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id) VALUES('local-m-agy-wait-1','m-agy-wait',1,'running','local-core');"
      let waitVerdict ← OrbCore.RemoteDispatch.settleAntigravityQuotaFailover
        store none none workRoot "m-agy-wait" "2026-12-19T20:56:23Z" 1000 ⟨1, "", ""⟩
        (some "Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in 100h0m0s).")
        (some "ag-admin") (some "antigravity-admin.json")
      check (waitVerdict == some ("awaiting_user", "antigravity_quota_wait"))
        s!"all exhausted must wait, got {reprStr waitVerdict}"
      let waitRows ← execParamQuery db "SELECT due_epoch FROM mission_continuations WHERE mission_id='m-agy-wait' AND phase=1 AND source='antigravity-quota-wait';" #[]
      let expectedDue : Nat := 1000 + 96 * 3600 + 23 * 60 + 35
      check (waitRows.toOption.any fun rows => rows.size == 2 && rows[1]![0]! == toString expectedDue)
        "wake at the earlier Neon reset"
      let refused ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none 1000 (model := "gemini-4-neon")
      check (refused == some "") "do not run on the first exhausted login"
      let readyAtReset ← OrbCore.RemoteDispatch.adminDirectAntigravityStaticTarget?
        store workRoot "ashur" "u-admin" "u-admin" none .unrestricted false staticNodes none expectedDue.toUInt64 (model := "gemini-4-neon")
      check (readyAtReset == some "antigravity-ben.json") "the quota window is open at equality"
      let slots ← OrbCore.ProviderUsageAndLogin.newProviderRuntimeHub
      OrbCore.ProviderUsageAndLogin.recordAntigravityTurnStart (some slots) "m" "a" 10 1800 "first"
      OrbCore.ProviderUsageAndLogin.recordAntigravityTurnStart (some slots) "m" "b" 11 1800 "second"
      OrbCore.ProviderUsageAndLogin.clearAntigravityTurn (some slots) "m" "first"
      let (during, _) ← OrbCore.ProviderUsageAndLogin.snapshotAntigravityLoad (some slots) 12
      check (during "a" == 0 && during "b" == 1) "late cleanup must preserve the newer turn"
      OrbCore.ProviderUsageAndLogin.clearAntigravityTurn (some slots) "m" "second"
      let (afterRelease, _) ← OrbCore.ProviderUsageAndLogin.snapshotAntigravityLoad (some slots) 13
      check (afterRelease "b" == 0) "matching cleanup releases the reservation"
      check ((OrbCore.RemoteDispatch.classifyTransientTurnFailureText? "HTTP 502 Bad Gateway").isSome &&
          (OrbCore.RemoteDispatch.classifyTransientTurnFailureText? "502 [orb:client_or_auth_error]").isNone)
        "transient gateway failure cannot override a permanent code"

      execute "INSERT INTO missions(id,status,backend,model_override,run_generation,deadline) VALUES('m-agy-before','awaiting_user','antigravity','gemini-4-neon',7,'1970-01-01T00:25:00Z');"
      let held : OrbCore.RemoteDispatch.RemoteTurnSpec := {
        missionId := "m-agy-before", targetNodeId := "ashur", backend := "antigravity",
        modelOverride := "gemini-4-neon", prompt := "held instruction", expectedGeneration? := some 7 }
      let tooLate ← OrbCore.RemoteDispatch.parkUndeliveredTurn store held 1500 1000
      check (match tooLate with | .error "quota_wait_past_deadline" => true | _ => false) "the deadline wins at equality"
      let armed ← OrbCore.RemoteDispatch.parkUndeliveredTurn store held 1400 1000
      check (← OrbCore.RemoteDispatch.hasQuotaWait store "m-agy-before") "follow-ups must queue during a quota wait"
      let again ← OrbCore.RemoteDispatch.parkUndeliveredTurn store held 1400 1000
      check (armed.isOk && !again.isOk) "only one preflight wait owns an instruction"
      let heldRows ← execParamQuery db "SELECT prompt,due_epoch FROM mission_continuations WHERE mission_id='m-agy-before' AND phase=1;" #[]
      check (heldRows.toOption.any fun rows => rows.size == 2 && rows[1]! == #["held instruction", "1400"])
        "a preflight wait must preserve the undelivered instruction"

      let settled ← execParamQuery db
        ("SELECT 1 FROM (SELECT 'm-agy-before' AS job_id) c WHERE " ++ settledChildContinuationSql "c" ++ ";") #[]
      check (settled.toOption.any fun rows => rows.size ≤ 1) "quota-parked children cannot spend a parent watch"

      -- 5c. Cross-harness migration (`session_id = NULL` on a mission with prior assistant turns)
      --     carries over mission board + recent conversation history without altering brand-new missions.
      execute "INSERT INTO missions(id,status,title,backend,created_at,updated_at) VALUES('m-handoff','awaiting_user','Pareto','antigravity','2026-11-26T00:00:00Z','2026-11-26T00:00:00Z');"
      let freshOnly ← OrbCore.QueueCont.buildFreshSessionTranscriptHandoff store "m-handoff" "Initial prompt."
      check (freshOnly == "Initial prompt.") "brand-new mission prompt is unchanged"
      discard <| appendMissionEvent store "m-handoff" "user_message" "{\"content\":\"Prove B0 backing.\"}" "2026-11-26T00:01:00Z"
      discard <| appendMissionEvent store "m-handoff" "assistant_message" "{\"content\":\"Tick 38 complete on integ2.\"}" "2026-11-26T00:02:00Z"
      discard <| appendMissionEvent store "m-handoff" "user_message" "{\"content\":\"Continue on Gemini 4 Neon.\"}" "2026-11-26T00:03:00Z"
      let handedOff ← OrbCore.QueueCont.buildFreshSessionTranscriptHandoff store "m-handoff" "Continue on Gemini 4 Neon."
      check ((handedOff.splitOn "Tick 38 complete on integ2.").length > 1 &&
             (handedOff.splitOn "Prove B0 backing.").length > 1 &&
             handedOff.endsWith "Continue on Gemini 4 Neon." &&
             handedOff.utf8ByteSize ≤ 14000)
        "migrated fresh session carries prior user/assistant turns into new harness prompt within 16 KiB limit"

      -- 5c'. A chain of transfers on a node keeps one workspace (dev e2e, 1 Dec 2026: from the
      --      second hop the fork named its parent's never-created directory and lost the files).
      check (forkWorkspaceOwner "m-b" "[\"remote-node:uruk\",\"fork-workspace:m-a\"]" == "m-a" &&
             forkWorkspaceOwner "m-a" "[\"remote-node:uruk\"]" == "m-a") "fork workspace owner follows the borrowed workspace"
      execute "INSERT INTO missions(id,status,title,backend,working_directory,placement_kind,tags,created_at,updated_at) VALUES('m-hop1','awaiting_user','Hop','pi','','remote','[\"remote-node:uruk\",\"fork-of:m-hop0\",\"fork-workspace:m-hop0\"]','2026-12-01T00:00:00Z','2026-12-01T00:00:00Z');"
      discard <| appendMissionEvent store "m-hop1" "user_message" "{\"content\":\"Write the codeword.\"}" "2026-12-01T00:01:00Z"
      discard <| appendMissionEvent store "m-hop1" "assistant_message" "{\"content\":\"stored.\"}" "2026-12-01T00:02:00Z"
      discard <| appendMissionEvent store "m-hop1" "tool_result" "{\"content\":\"skip\"}" "2026-12-01T00:02:01Z"
      discard <| appendMissionEvent store "m-hop1" "agent_message" "{\"content\":\"legacy\"}" "2026-12-01T00:02:02Z"
      let edited ← loadCanonicalMissionTurns store "m-hop1" false (some "seq:3") (some "changed")
      check (edited == #[("user", "Write the codeword."), ("assistant", "stored."), ("user", "changed")])
        "editing at a tool event still cuts off subsequent messages"
      let hopReq : ForkMissionRequest := {
        sourceMissionId := "m-hop1"
        newMissionId := "m-hop2"
        targetBackend? := some "claudecode"
        remoteNodeId? := some "uruk"
        nowAt := "2026-12-01T00:03:00Z" }
      execute "CREATE TEMP TRIGGER skip_copy BEFORE INSERT ON mission_events WHEN NEW.mission_id='m-hop2' AND NEW.seq=2 BEGIN SELECT RAISE(IGNORE); END;"
      match ← forkOrHandoffMission store "/tmp" hopReq with
      | .error (500, "mission_event_insert_missing") => pure ()
      | _ => check false "a missing copied event must fail the transfer"
      execute "DROP TRIGGER skip_copy;"
      check ((← cellOf store.missionsDb "SELECT COUNT(*) FROM missions WHERE id='m-hop2';") == "0" &&
             (← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-hop2';") == "0")
        "an interrupted fork rolls back both the destination and the first event"
      match ← forkOrHandoffMission store "/tmp" hopReq with
      | .ok out =>
        check ((out.tagsJson.splitOn "\"fork-workspace:m-hop0\"").length == 2 &&
               (out.tagsJson.splitOn "fork-workspace:m-hop1").length == 1)
          s!"a fork of a fork on a node uses the root workspace, got {out.tagsJson}"
      | .error (code, msg) => check false s!"fork of a node fork failed: {code} {msg}"

      match ← forkOrHandoffMission store "/tmp" hopReq with
      | .error (409, "mission_already_exists") => pure ()
      | _ => check false "retry after commit preserves the existing child"
      let copied ← loadCanonicalMissionTurns store "m-hop2" false
      check (copied == #[("user", "Write the codeword."), ("assistant", "stored."), ("assistant", "legacy")] &&
             (← cellOf store.missionsDb "SELECT json_array_length(history_json) FROM missions WHERE id='m-hop2';") == "3" &&
             (← cellOf store.missionsDb "SELECT count(*) FROM mission_events WHERE mission_id='m-hop2';") == "3")
        "retry copies only canonical messages once in order"

      -- 5d. Flapping `observeNodeApi` incidents without intervening mission events do not append
      --     duplicate consecutive `hung_node` error rows; after new turn progress, a later hang does.
      execute "CREATE TABLE IF NOT EXISTS remote_node_jobs (job_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL DEFAULT '', node_id TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'queued', payload_json TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');"
      execute "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,created_at,updated_at) VALUES('j-flap','m-handoff','ashur','running','2026-11-26T00:00:00Z','2026-11-26T00:00:00Z');"
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "offline" "2026-11-26T01:00:00Z" (pure true)
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "offline" "2026-11-26T01:00:30Z" (pure true)
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "online"  "2026-11-26T01:01:00Z" (pure true)
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "offline" "2026-11-26T01:02:00Z" (pure true)
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "offline" "2026-11-26T01:02:30Z" (pure true)
      let .ok flapRows ← execParamQuery db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-handoff' AND event_type='error';" #[]
        | throw (IO.userError "flapRows query failed")
      check ((flapRows[1]?.bind (·[0]?)).getD "" == "1")
        s!"expected 1 hung_node error across flapping incidents without progress, got {reprStr flapRows}"
      let .ok pgWhileHung ← queryMissionEventsPage store "m-handoff" none none 50 #["error"] none none
        | throw (IO.userError "pgWhileHung failed")
      check ((pgWhileHung.eventsJson.splitOn "answers ping").length == 2)
        s!"expected active hang to surface in queryMissionEventsPage, got {pgWhileHung.eventsJson}"
      discard <| appendMissionEvent store "m-handoff" "tool_result" "{\"id\":\"t1\",\"done\":true}" "2026-11-26T01:03:00Z"
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "online"  "2026-11-26T01:03:10Z" (pure true)
      let .ok pgAfterOnline ← queryMissionEventsPage store "m-handoff" none none 50 #["error"] none none
        | throw (IO.userError "pgAfterOnline failed")
      check (pgAfterOnline.eventsJson == "[]")
        s!"expected resolved hang to be omitted from queryMissionEventsPage once node recovers, got {pgAfterOnline.eventsJson}"
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "offline" "2026-11-26T01:04:00Z" (pure true)
      OrbCore.RemoteFleetAndRelay.observeNodeApi store "ashur" "offline" "2026-11-26T01:04:30Z" (pure true)
      let .ok flapRows2 ← execParamQuery db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-handoff' AND event_type='error';" #[]
        | throw (IO.userError "flapRows2 query failed")
      check ((flapRows2[1]?.bind (·[0]?)).getD "" == "2")
        s!"expected 2nd hung_node error after intervening tool progress, got {reprStr flapRows2}"

      -- 6. Cloud owner alias (`HERMES_CLOUD_OWNER="prod"`) binds uniquely to bootstrapAdminId
      --    even when active members exist, while strictly denying members and non-bootstrap users.
      let hermesAdminOk ← OrbCore.CloudHttpAndWorker.matchesCloudOwner
        store "prod" "u-admin" "admin" "u-admin" true false
      let hermesMemberDeny ← OrbCore.CloudHttpAndWorker.matchesCloudOwner
        store "prod" "u-member" "ben" "u-admin" false false
      let hermesMemberProdNameDeny ← OrbCore.CloudHttpAndWorker.matchesCloudOwner
        store "prod" "u-member-prod" "prod" "u-admin" false false
      let hermesOtherAdmDeny ← OrbCore.CloudHttpAndWorker.matchesCloudOwner
        store "prod" "u-admin-2" "admin2" "u-admin" true false
      check (hermesAdminOk && !hermesMemberDeny && !hermesMemberProdNameDeny && !hermesOtherAdmDeny)
        "HERMES_CLOUD_OWNER=prod binds uniquely to bootstrapAdminId in multi-user mode"
      let nowSec ← nowEpoch
      OrbCore.Proxy.recordNativeHarnessUsage store nowSec "antigravity" "gemini-4-neon" "m-agy-res" "" "gemini-4-neon" 12000 3500 8000
      OrbCore.Proxy.recordNativeHarnessUsage store nowSec "antigravity" "gemini-4-neon" "m-agy-zero" "" "gemini-4-neon" 0 0 0
      let .ok agRows ← execParamQuery store.missionsDb
        "SELECT provider, model, input_tokens, output_tokens, cache_read_tokens, account_id FROM proxy_usage WHERE mission_id='m-agy-res';" #[]
        | throw (IO.userError "proxy_usage query failed")
      check (agRows.size == 2 &&
             (agRows[1]![0]?).getD "" == "antigravity" &&
             (agRows[1]![1]?).getD "" == "gemini-4-neon" &&
             (agRows[1]![2]?).getD "" == "12000" &&
             (agRows[1]![3]?).getD "" == "3500" &&
             (agRows[1]![4]?).getD "" == "8000" &&
             (agRows[1]![5]?).getD "" == "native:antigravity")
        s!"unexpected native antigravity proxy_usage row: {reprStr agRows}"
      let .ok zRows ← execParamQuery store.missionsDb
        "SELECT COUNT(*) FROM proxy_usage WHERE mission_id='m-agy-zero';" #[]
        | throw (IO.userError "proxy_usage zero query failed")
      check ((zRows[1]?.bind (·[0]?)).getD "" == "0") "zero-token native turn must not insert proxy_usage row"
      -- Price-adjusted tokens: Antigravity (6x out, 0.1x cache_read): 12000 + 3500*6 + 8000*0.1 = 33800
      -- Anthropic Claude (5x out, 0.1x cache_read, 1.25x cache_write): 1000 + 1000*5 + 10000*0.1 + 400*1.25 = 7500
      -- OpenAI GPT-6 (8x out, 0.1x cache_read): 1000 + 1000*8 + 5000*0.1 = 9500
      OrbCore.Proxy.recordProxyUsage store nowSec "claude-opus-5-5" "anthropic" "acct-c" "" "m-adj-claude" "mission"
        { input := 1000, output := 1000, cacheCreate := 400, cacheRead := 10000 }
      OrbCore.Proxy.recordProxyUsage store nowSec "gpt-6-astra" "openai" "acct-o" "" "m-adj-gpt6" "mission"
        { input := 1000, output := 1000, cacheCreate := 0, cacheRead := 5000 }
      let .ok adjRows ← execParamQuery store.missionsDb
        s!"SELECT mission_id, SUM({OrbCore.ResourcesAndSystem.adjustedTokenSumSql}) FROM proxy_usage WHERE mission_id IN ('m-agy-res','m-adj-claude','m-adj-gpt6') GROUP BY 1 ORDER BY 1;" #[]
        | throw (IO.userError "adjustedTokenSumSql query failed")
      check (adjRows.size == 4 &&
             (adjRows[1]![0]?).getD "" == "m-adj-claude" && (adjRows[1]![1]?).getD "" == "7500" &&
             (adjRows[2]![0]?).getD "" == "m-adj-gpt6" && (adjRows[2]![1]?).getD "" == "9500" &&
             (adjRows[3]![0]?).getD "" == "m-agy-res" && (adjRows[3]![1]?).getD "" == "33800")
        s!"unexpected adjustedTokenSumSql results: {reprStr adjRows}"
      -- Three result events on a single resumed conversation, plus replay,
      -- stale delivery, a different conversation and a different owner.
      let snapshot := fun (owner sid : String) (i o c : Nat) =>
        OrbCore.Proxy.recordNativeHarnessUsage store nowSec "antigravity" "gemini" "m-agy-series"
          "" "gemini" i o c owner sid
      snapshot "a" "first" 11023 29 0
      snapshot "a" "first" 13458 58 8826
      snapshot "a" "first" 15745 87 18038
      snapshot "a" "first" 15745 87 18038
      snapshot "a" "first" 13458 58 8826
      snapshot "a" "second" 7 4 5
      snapshot "b" "first" 9 2 3
      let .ok rows ← execParamQuery store.missionsDb
        "SELECT input_tokens,output_tokens,cache_read_tokens FROM proxy_usage WHERE mission_id='m-agy-series' ORDER BY id;" #[]
        | throw (IO.userError "agy snapshot query failed")
      check (rows.extract 1 rows.size == #[#["11023","29","0"], #["2435","29","8826"],
        #["2287","29","9212"], #["7","4","5"], #["9","2","3"]]) "agy snapshots must charge only new usage"
      check (OrbBin.ClaudeControl.accumulateUsageCounter "antigravity" (some 87) (some 87) == some 87 &&
        OrbBin.ClaudeControl.accumulateUsageCounter "codex" (some 87) (some 87) == some 174)
        "only cumulative harnesses may coalesce equal samples"
      let .ok _ ← execParamQuery store.missionsDb
        "INSERT INTO missions(id,owner_user_id) VALUES('m-agy-legacy','old-agy-alias');" #[]
        | throw (IO.userError "legacy owner fixture failed")
      snapshot "old-agy-alias" "merged" 11 90 600
      snapshot "new-agy-admin" "merged" 10 100 150
      adoptLegacyOwnerAlias store "old-agy-alias" "new-agy-admin"
      snapshot "new-agy-admin" "merged" 11 100 600
      let .ok afterAlias ← execParamQuery store.missionsDb
        "SELECT COUNT(*) FROM proxy_usage WHERE mission_id='m-agy-series';" #[]
        | throw (IO.userError "alias replay query failed")
      check (afterAlias[1]![0]! == "7") "alias migration must preserve each counter maximum"
    finally
      closeCoreStore store
  finally
    match prevAuthDir with | some v => setenvVar "CLI_PROXY_AUTH_DIR" v | none => unsetenvVar "CLI_PROXY_AUTH_DIR"

private def checkSidecarAuthFileDuplicated : IO Unit := do
  let existingProvs : Array OrbCore.ProviderUsageAndLogin.HydratedProvider := #[
    { (default : OrbCore.ProviderUsageAndLogin.HydratedProvider) with
      id := "anth-row", providerType := "anthropic", hasOAuth := true, enabled := false,
      accountEmail := "ben@example.com", oauthFile := "claude-old.json" },
    { (default : OrbCore.ProviderUsageAndLogin.HydratedProvider) with
      id := "kimi-row", providerType := "kimi", hasOAuth := true, enabled := true,
      accountEmail := "", oauthFile := "kimi-1.json" }
  ]
  let dupEnabledAnth : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo :=
    { (default : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo) with
      fileName := "claude-new.json", authType := "claude", email := "BEN@example.com", disabled := false }
  let distinctAnth : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo :=
    { (default : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo) with
      fileName := "claude-other.json", authType := "claude", email := "alice@example.com", disabled := false }
  let dupKimi : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo :=
    { (default : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo) with
      fileName := "kimi-2.json", authType := "kimi", email := "", disabled := false }
  let agyFirst : OrbCore.ProviderUsageAndLogin.HydratedProvider :=
    { (default : OrbCore.ProviderUsageAndLogin.HydratedProvider) with
      id := "cliproxyapi:antigravity:first", providerType := "antigravity", hasOAuth := true,
      enabled := true, accountEmail := "", oauthFile := "antigravity-first.json" }
  let agySecond : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo :=
    { (default : OrbCore.ProviderUsageAndLogin.CliAuthFileInfo) with
      fileName := "antigravity-second.json", authType := "antigravity", email := "", disabled := false }
  check (OrbCore.ProviderUsageAndLogin.sidecarAuthFileDuplicated existingProvs "anthropic" dupEnabledAnth &&
         !OrbCore.ProviderUsageAndLogin.sidecarAuthFileDuplicated existingProvs "anthropic" distinctAnth &&
         OrbCore.ProviderUsageAndLogin.sidecarAuthFileDuplicated existingProvs "kimi" dupKimi &&
         !OrbCore.ProviderUsageAndLogin.sidecarAuthFileDuplicated #[agyFirst] "antigravity" agySecond)
    "sidecarAuthFileDuplicated suppresses duplicate enabled/kimi cliproxyapi rows while keeping distinct and multi-account email-less antigravity files"

private def verifyConcurrentResumeFenced
    (store : CoreStore) (sup : RemoteJobSupervisor) (root : String)
    (claims : McpSessionClaims) (startedMid : String) : IO Unit := do
  -- A second `resume_mission` while a live `running` remote job exists must fail closed
  -- (`mission_already_active`), never append a stray `user_message`, and never spawn a competing job.
  let db := store.missionsDb
  let userMsgCountBefore ← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='user_message';" #[startedMid]
  let jobCountBefore ← cellOf db "SELECT COUNT(*) FROM remote_node_jobs WHERE mission_id=?1;" #[startedMid]
  let resumeBusyRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
    "resume_mission" (.obj #[("mission_id", .str startedMid), ("content", .str "Competing resume."), ("idempotency_key", .str "resume-busy-2")]) 4000000001 (some sup)
  let resumeBusyRes := ((OrbBin.Json.parse resumeBusyRaw).toOption.getD .null).fieldOrNull "result"
  check (verifyReceiptWord resumeBusyRes == 16777474 &&
         resumeBusyRes.fieldStr? "accepted" == some "no" &&
         resumeBusyRes.fieldStr? "code" == some "mission_already_active")
    s!"competing resume_mission while job is running must reject with mission_already_active: {resumeBusyRaw}"
  let userMsgCountAfter ← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='user_message';" #[startedMid]
  let jobCountAfter ← cellOf db "SELECT COUNT(*) FROM remote_node_jobs WHERE mission_id=?1;" #[startedMid]
  check (userMsgCountAfter == userMsgCountBefore && jobCountAfter == jobCountBefore)
    s!"competing resume_mission must not append user_message ({userMsgCountBefore}->{userMsgCountAfter}) or job ({jobCountBefore}->{jobCountAfter})"
  -- Direct `submitRemoteMissionTurn` must also fence any competing turn while a live job exists.
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES" "mockres=http://127.0.0.1:9|TURN_OUTCOME_MOCK_TOK"
  OrbBin.PosixExt.setenvVar "TURN_OUTCOME_MOCK_TOK" "secret-mock-tok"
  OrbBin.PosixExt.setenvVar "SANDBOXED_PUBLIC_URL" "http://127.0.0.1:3000"
  let busySubmitRes ← submitRemoteMissionTurn store none none none sup root {
    missionId := startedMid, targetNodeId := "mockres", backend := "codex",
    prompt := "Competing turn"
  } 4000000002
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
  OrbBin.PosixExt.unsetenvVar "TURN_OUTCOME_MOCK_TOK"
  OrbBin.PosixExt.unsetenvVar "SANDBOXED_PUBLIC_URL"
  match busySubmitRes with
  | .error e =>
    check (e.startsWith "remote_dispatch_busy:existing_active_job:")
      s!"direct submitRemoteMissionTurn while job is running must return remote_dispatch_busy, got: {e}"
  | .ok jid =>
    throw (IO.userError s!"direct submitRemoteMissionTurn must not launch competing job {jid} while active job exists")

private def reserveHostFixture (db : SqliteDb) (mid : String) : IO Unit := do
  let .ok () ← withImmediateTx db (reserveLocalRunUnlocked db mid 1 "t0")
    | throw (IO.userError s!"host fixture reservation failed for {mid}")

private def relaunchHostFixture (db : SqliteDb) (mid : String) (gen : UInt64)
    (claim? : Option WakeupClaim := none) : IO Unit := do
  let next := gen + 1
  let advance : IO (Except String Unit) := do
    let query := execParamQueryUnlocked db
    if let some claim := claim? then
      let .ok rs ← query
        ("UPDATE mission_continuations SET run_generation=?5 WHERE id=?1 AND request_id=?2 " ++
         "AND phase=2 AND mission_id=?3 AND run_generation=?4 RETURNING id;")
        #[claim.id, claim.requestId, mid, toString gen, toString next] | return .error "claim"
      if rs.size != 2 then return .error "stale claim"
    let .ok rows ← query
      ("UPDATE missions SET status='active',terminal_reason='',run_generation=?3,state_revision=state_revision+1 " ++
       "WHERE id=?1 AND run_generation=?2 AND status IN ('awaiting_user','failed') RETURNING id;")
      #[mid, toString gen, toString next] | return .error "advance"
    if rows.size != 2 then return .error "stale generation"
    reserveLocalRunUnlocked db mid next "t1"
  let .ok () ← withImmediateTx db advance | throw (IO.userError s!"host retry failed for {mid}")

private def verifyHostUsageFence (app : CoreAppState) : IO Unit := do
  let db := app.store.missionsDb
  let sql := usageFixtureSql app.store
  sql ("INSERT INTO missions(id,status,backend,owner_user_id,run_generation,placement_kind,placement_job_id) " ++
       "VALUES('host-receipt','awaiting_user','grok','alice',0,'managed','prior-job');")
  let activate := execParamQuery db hostActivationSql #["host-receipt","1","t0","0","alice"]
  let .ok miss ← activate | throw (IO.userError "host activation query failed")
  check (miss.size ≤ 1) "host took an unknown placement"
  sql ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
       "VALUES('prior-run','host-receipt',0,'running','prior-job');")
  let .ok busy ← activate | throw (IO.userError "host busy query failed")
  check (busy.size ≤ 1) "host took a live remote placement"
  sql "UPDATE mission_runs SET execution_state='terminal' WHERE id='prior-run';"
  let .ok activated ← activate | throw (IO.userError "host activation failed")
  check (activated.size == 2) "host failed to take over a finished remote placement"
  reserveHostFixture db "host-receipt"
  -- New schemas enforce NOT NULL. Project the legacy row through the
  -- actual ownership query without changing the fixture's table constraints.
  let legacy := fun (owner : String) => execParamQuery db
    ("WITH missions AS (SELECT id,run_generation,status,placement_job_id,NULL AS owner_user_id " ++
     "FROM main.missions) SELECT 1" ++ retryTurnFromSql) #["host-receipt","1",owner,""]
  let .ok unowned ← legacy "" | throw (IO.userError "legacy owner check")
  let .ok named ← legacy "alice" | throw (IO.userError "legacy wrong owner check")
  check (unowned.size == 2 && named.size == 1) "legacy NULL owner admits only the unowned turn"
  let cb := buildCoreHarnessCallbacks app "host-receipt" (some 1) (launchOwner? := some "alice")
  let finish := cb.onTurnFinished {
    runId := "host-receipt", generation := 1, harness := "grok", cwd := app.store.rootDir,
    text := "done", done := true, exitCode? := some 0, model? := some "model", sessionId? := some "sid",
    inputTokens? := some 7, outputTokens? := some 3, cacheReadTokens? := some 2 }
  let state := cellOf db
    ("SELECT status||':'||COALESCE(session_id,'')||':'||r.execution_state||':'||" ++
     "(SELECT COUNT(*) FROM mission_events WHERE mission_id=m.id AND event_type='mission_status_changed')||':'||" ++
     "(SELECT COUNT(*) FROM proxy_usage WHERE mission_id=m.id) FROM missions m JOIN mission_runs r ON r.mission_id=m.id " ++
     "WHERE m.id='host-receipt' AND r.generation=m.run_generation;")
  sql "UPDATE missions SET owner_user_id='bob' WHERE id='host-receipt';"
  finish
  check ((← state) == "active::running:0:0") "finish billed or settled a different owner"
  sql "UPDATE missions SET owner_user_id='alice' WHERE id='host-receipt';"
  sql "UPDATE mission_runs SET remote_job_id='other',owner_actor_id='node' WHERE mission_id='host-receipt' AND generation=1;"
  finish
  check ((← state) == "active::running:0:0") "finish settled a same-generation replacement"
  sql "UPDATE mission_runs SET remote_job_id='',owner_actor_id='local-core' WHERE mission_id='host-receipt' AND generation=1;"
  sql "CREATE TRIGGER ignore_host BEFORE INSERT ON proxy_usage BEGIN SELECT RAISE(IGNORE); END;"
  finish
  check ((← state) == "active::running:0:0") "lost host ledger insert still committed completion"
  sql "DROP TRIGGER ignore_host;"
  sql ("CREATE TRIGGER ignore_status BEFORE INSERT ON mission_events WHEN NEW.event_type='mission_status_changed' " ++
       "BEGIN SELECT RAISE(IGNORE); END;")
  finish
  check ((← state) == "active::running:0:0") "lost host notice still committed usage"
  sql "DROP TRIGGER ignore_status;"
  finish
  check ((← state) == "awaiting_user:sid:terminal:1:1") "retry did not settle host usage with status"
  finish
  check ((← state) == "awaiting_user:sid:terminal:1:1") "duplicate host callback committed twice"
  let payload ← cellOf db
    "SELECT payload FROM mission_events WHERE mission_id='host-receipt' AND event_type='mission_status_changed';"
  let revision ← cellOf db "SELECT state_revision FROM missions WHERE id='host-receipt';"
  let kind := "mission_status_changed"
  let replay := renderSyncWsEventJson "host-receipt" 1 kind payload "t1"
  let history := renderStoredMissionEventJson 1 "host-receipt" 1 kind payload "t1"
  let metadata := ((OrbBin.Json.parse history).toOption.getD .null).fieldOrNull "metadata"
  for doc in #[(OrbBin.Json.parse payload).toOption.getD .null,
      (OrbBin.Json.parse replay).toOption.getD .null, metadata] do
    check (doc.fieldNat? "run_generation" == some 1 && revision.toNat?.isSome &&
      doc.fieldNat? "state_revision" == revision.toNat?) "status version lost between commit and replay"
  check ((← cellOf db
    ("SELECT COUNT(*) FROM proxy_usage WHERE mission_id='host-receipt' AND owner_user_id='alice' " ++
     "AND input_tokens=7 AND output_tokens=3 AND cache_read_tokens=2;")) == "1") "incorrect host usage"

private def replayTranscriptFixture : IO Unit := do
  let .ok fixture := OrbBin.Json.parse (include_str "../../../shared/orb-spec/fixtures/transcript-lattice.json")
    | throw (IO.userError "invalid lattice fixture")
  let frames := (fixture.fieldArr? "frames").getD #[]
  let expected := (fixture.fieldArr? "expectedUsed").getD #[]
  check (frames.size == 6 && expected.size == frames.size) "missing lattice frames"
  let mut context : TranscriptLattice.Context := ⟨0,0,0,0⟩
  let mut content : TranscriptLattice.Content := fun _ => 0
  for frame in frames, value in expected do
    let #[epoch, revision, used, capacity] := ((frame.fieldArr? "context").getD #[]).filterMap JVal.asNat?
      | throw (IO.userError "invalid context fixture")
    if epoch > context.epoch then
      if context.epoch > 0 then
        check (some (content (.row "tool:1")) == fixture.fieldNat? "expectedDetailBeforeReset") "detail shrank"
      content := fun _ => 0
    if epoch ≥ context.epoch then
      content := TranscriptLattice.join content (fun key => match key with
        | .row "tool:1" => (frame.fieldNat? "detail").getD 0
        | _ => 0)
    context := TranscriptLattice.update context ⟨epoch, revision, used, capacity⟩
    check (some context.used == value.asNat?) "context ordering or compaction"

private def verifyContextFrames (store : CoreStore) (mid : String) : IO Unit := do
  let usage := JVal.obj #[("input_tokens", .nat 20), ("cache_read_input_tokens", .nat 3),
    ("cache_creation_input_tokens", .nat 4)]
  let frame := JVal.obj #[("message", .obj #[("usage", usage)])]
  check (claudeParentContext? frame == some 27 &&
    claudeParentContext? (frame.setField "parent_tool_use_id" .null) == some 27 &&
    claudeParentContext? (frame.setField "parent_tool_use_id" (.str "")) == some 27 &&
    (claudeParentContext? (frame.setField "parent_tool_use_id" (.str "tool-parent"))).isNone)
    "subagent context escaped into parent or parent cache was omitted"
  let payload := "{\"used_tokens\":27,\"limit_tokens\":1000}"
  let seq ← emitMissionEventAndBroadcastSeq store none mid "context" payload "2026-01-02"
  let .ok (frames, _, false) ← queryMissionSyncReplayFrames store mid (some (seq - 1))
    | throw (IO.userError "context replay failed")
  let persisted ← cellOf store.missionsDb "SELECT payload FROM mission_events WHERE mission_id=?1 ORDER BY seq DESC LIMIT 1" #[mid]
  check (seq > 0 && frames.size == 1) "context not committed"
  for raw in #[persisted, frames[0]!, renderSyncWsEventJson mid seq "context" payload "2026-01-02"] do
    let reading := (OrbBin.Json.parse raw).toOption.getD .null
    check (reading.fieldNat? "epoch" == some 0 && reading.fieldNat? "revision" == some seq.toNat &&
      reading.fieldNat? "used_tokens" == some 27 && reading.fieldNat? "limit_tokens" == some 1000)
      "context version differed between append, live and replay"

private def verifyLegacyPresentation (store : CoreStore) (mid : String) : IO Unit := do
  let mut lastHuman := 0
  for (body, human) in #[("{\"metadata\":{\"backgroundWake\":null}}", true),
      ("{\"backgroundWake\":{}}", false), ("{\"resumePrompt\":true}", false),
      ("{\"metadata\":{\"resumePrompt\":false},\"resumePrompt\":true}", true),
      ("{\"metadata\":{\"backgroundWake\":null},\"backgroundWake\":true}", false)], pos in [1:6] do
    let .ok _ ← execParamQuery store.missionsDb
      "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload) VALUES(?1,?2,?2,'user_message',?3);"
      #[mid, toString pos, body] | throw (IO.userError "legacy fixture insert failed")
    if human then lastHuman := pos
    let event := renderStoredMissionEventJson 1 mid pos.toUInt64 "user_message" body ""
    let metadata := ((OrbBin.Json.parse event).toOption.getD .null).fieldOrNull "metadata"
    check (metadata.fieldStr? "presentation" == some (if human then "user" else "background_wake") &&
      (← queryTailTurnsMinSeq? store mid 1) == some lastHuman.toUInt64) s!"legacy classification mismatch: {pos}"

private def verifyTranscriptOpen (store : CoreStore) (mid : String) (request : String → IO JVal) : IO Unit := do
  replayTranscriptFixture
  check ((← queryTailTurnsMinSeq? store mid 2) == some 5) "queued turn counted"
  check ((← queryTailTurnsMinSeq? store mid 4) == some 1) "exact human boundary"
  check ((← queryTailTurnsMinSeq? store mid 5).isNone) "header counted as data"
  let first ← request ""
  check (((first.fieldOrNull "mission").field? "history").isNone && first.field? "active_btw" == some .null)
    "default history or phantom side thread"
  let revision := (first.fieldNat? "state_revision").getD 0
  let idle ← request s!"since_seq=9&known_revision={revision}"
  check (idle.fieldBool? "unchanged" == some true && (idle.field? "mission").isNone &&
    (idle.field? "events").isNone && (renderCompact idle).utf8ByteSize < 150) "idle response"
  let stale ← request "since_seq=9&known_revision=0&include_history=true"
  check (((stale.fieldOrNull "mission").field? "history").isSome) "revision mismatch or history opt-in"
  let append := fun (kind body : String) => do
    let .ok _ ← appendMissionEvent store mid kind body "2026-12-17T01:00:00Z"
      | throw (IO.userError "fixture append failed")
    pure ()
  let huge := String.ofList (List.replicate 400 'λ')
  append "tool_result" (renderCompact (.obj #[("result", .str huge)]))
  append "assistant_message" (renderCompact (.obj #[("content", .str huge)]))
  let lag ← request "since_seq=2&tail_on_lag=1&limit=2"
  let gap := lag.fieldOrNull "gap"
  let events := (lag.fieldArr? "events").getD #[]
  check (gap.fieldNat? "from_seq" == some 3 && gap.fieldNat? "to_seq" == some 9 &&
    ((lag.fieldArr? "gap_spine").getD #[]).filterMap (·.fieldNat? "sequence") == #[3,4,5,6,7,8,9] &&
    events.filterMap (·.fieldNat? "sequence") == #[10,11]) "gap boundaries or order"
  check (((events[0]!.fieldStr? "content").getD "").utf8ByteSize == 256 &&
    events[1]!.fieldStr? "content" == some huge) "tool byte cap affected prose"
  let exact ← request "since_seq=9&tail_on_lag=1&limit=2"
  check ((exact.field? "gap").isNone) "lag at exact limit"
  for (source, expected) in #[("scheduler","automatic_reminder"), ("child_mission_terminal","child_settled"),
      ("background-task","background_wake")] do
    append "user_message" (renderCompact (.obj #[("source",.str source),("delay_seconds",.nat 42)]))
    let payload ← cellOf store.missionsDb "SELECT payload FROM mission_events WHERE mission_id=?1 ORDER BY seq DESC LIMIT 1" #[mid]
    let metadata := ((OrbBin.Json.parse payload).toOption.getD .null).fieldOrNull "metadata"
    check (metadata.fieldStr? "presentation" == some expected && metadata.fieldStr? "origin" == some source &&
      metadata.fieldNat? "delay_seconds" == some 42) "presentation not persisted"
  discard <| execParamQuery store.missionsDb
    "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload) VALUES(?1,15,15,'user_message','{\"source\":\"wakeup\"}');" #[mid]
  check ((← queryTailTurnsMinSeq? store mid 1) == some 8) "automatic turn counted"
  let legacy ← request "since_seq=14"
  check (((legacy.fieldArr? "events").getD #[]).any (fun event =>
    (event.fieldOrNull "metadata").fieldStr? "presentation" == some "automatic_reminder")) "legacy fallback"
  append "context" "{\"epoch\":1,\"used_tokens\":400,\"limit_tokens\":1000}"
  let before := (← request "limit=1").fieldOrNull "context"
  append "context" "{\"epoch\":1,\"used_tokens\":100,\"limit_tokens\":1000}"
  let after := (← request "since_seq=1&limit=1").fieldOrNull "context"
  check (before.fieldNat? "revision" == some 16 && after.fieldNat? "revision" == some 17 &&
    after.fieldNat? "used_tokens" == some 100 && after.fieldNat? "limit_tokens" == some 1000 &&
    after.fieldNat? "epoch" == some 1) "context depended on page"
  discard <| execParamQuery store.missionsDb
    ("INSERT INTO missions(id,status,owner_user_id,tags,updated_at) VALUES " ++
     "('side-live','active','goal-test-admin',?1,'2026-01-01'),('side-old','archived','goal-test-admin',?1,'2026-01-02')," ++
     "('side-other','active','other',?1,'2026-01-03');") #[s!"[\"extra\",\"btw-parent:{mid}\"]"]
  discard <| appendMissionEvent store "side-live" "assistant_message" "{\"content\":\"answer\"}" "2026-01-01"
  discard <| appendMissionEvent store "side-live" "assistant_message_canonical" "{\"content\":\"canonical\"}" "2026-01-02"
  let side := (← request "").fieldOrNull "active_btw"
  check (side.fieldStr? "mission_id" == some "side-live" && side.fieldNat? "max_seq" == some 2 &&
    side.fieldStr? "preview" == some "canonical" && side.fieldNat? "unread_count" == some 2) "side thread selection"
  verifyContextFrames store "side-live"
  verifyLegacyPresentation store "side-old"
  append "user_message" (renderCompact (.obj #[("content", .str huge)]))
  for cap in #[512, 900] do
    let newest ← request s!"tail_turns=8&max_tail_bytes={cap}"
    let tailEvents := (newest.fieldArr? "events").getD #[]
    check (tailEvents.size == 1 && tailEvents[0]!.fieldStr? "content" == some huge &&
      newest.fieldNat? "next_cursor" == some 18 && newest.fieldBool? "has_more" == some true)
      "oversized newest message dropped or truncated"
  append "assistant_message" "{\"content\":\"small\"}"
  let bounded ← request "tail_turns=8&max_tail_bytes=512"
  check (((bounded.fieldArr? "events").getD #[]).filterMap (·.fieldNat? "sequence") == #[19] &&
    bounded.fieldBool? "has_more" == some true) "byte cap lost continuation"
  append "context" "{\"epoch\":2,\"revision\":1,\"used_tokens\":9,\"limit_tokens\":2000}"
  append "context" "{\"epoch\":1,\"revision\":100,\"used_tokens\":99,\"limit_tokens\":1000}"
  append "context" "{\"epoch\":2,\"revision\":1,\"used_tokens\":12,\"limit_tokens\":2000}"
  discard <| execParamQuery store.missionsDb "UPDATE missions SET tags='[]' WHERE id='side-live';" #[]
  let refreshed ← request "since_seq=19"
  check ((refreshed.fieldOrNull "context").fieldNat? "used_tokens" == some 9 &&
    refreshed.field? "active_btw" == some .null) "stale/equal context or stale side index"
  discard <| execParamQuery store.missionsDb
    ("WITH RECURSIVE numbers(pos) AS (VALUES(23) UNION ALL SELECT pos+1 FROM numbers WHERE pos<527) " ++
     "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload) SELECT ?1,pos,pos," ++
     "CASE WHEN pos=25 THEN 'tool_call' ELSE 'assistant_message' END,'{}' FROM numbers;") #[mid]
  let wide ← request "since_seq=22&tail_on_lag=1&limit=2"
  let spine := ((wide.fieldArr? "gap_spine").getD #[]).filterMap (·.fieldNat? "sequence")
  check (spine == ((Array.range 503).map (· + 23)).filter (· != 25)) "gap page lost rows or included tools"
  discard <| execParamQuery store.missionsDb
    ("WITH RECURSIVE numbers(pos) AS (VALUES(528) UNION ALL SELECT pos+1 FROM numbers WHERE pos<2531) " ++
     "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload) SELECT ?1,pos,pos,'assistant_message','{}' FROM numbers;") #[mid]
  let capped ← request "since_seq=527&tail_on_lag=1&limit=2"
  check (((capped.fieldArr? "gap_spine").getD #[]).size == 2000 &&
    capped.fieldBool? "gap_spine_has_more" == some true && capped.fieldNat? "gap_spine_next_cursor" == some 2527 &&
    ((capped.fieldArr? "events").getD #[]).filterMap (·.fieldNat? "sequence") == #[2530,2531])
    "capped gap failed to preserve the newest tail and continuation"

private def insertThoughtMission (store : CoreStore) (mid backend : String) : IO Unit := do
  let .ok _ ← execParamQuery store.missionsDb
      ("INSERT OR REPLACE INTO missions(id,title,status,backend,created_at,updated_at,owner_user_id) " ++
       "VALUES(?1,'Thoughts','active',?2,'2026-12-22T00:00:00Z','2026-12-22T00:00:00Z','goal-test-admin');") #[mid, backend]
    | throw (IO.userError "thought mission insert failed")
  discard <| appendMissionEvent store mid "user_message" "{\"content\":\"go\"}" "2026-12-22T00:00:01Z"

/-- One streamed thought is one event, in its place among the tool calls. -/
private def verifyThoughtIngest (store : CoreStore) : IO Unit := do
  let mission := insertThoughtMission store
  let rows := fun (mid kind : String) => cellOf store.missionsDb
    ("SELECT COUNT(*)||':'||COALESCE(group_concat(json_extract(payload,'$.content'),'|'),'') FROM " ++
     "(SELECT payload FROM mission_events WHERE mission_id=?1 AND event_type=?2 ORDER BY seq);") #[mid, kind]
  let stream := fun (event : JVal) => renderCompact (.obj #[("type", .str "stream_event"), ("event", event)]) ++ "\n"
  let thinks := fun (text : String) => stream (.obj #[("type", .str "content_block_delta"),
    ("delta", .obj #[("type", .str "thinking_delta"), ("thinking", .str text)])])
  let stop := stream (.obj #[("type", .str "content_block_stop")])
  let tool := "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"c1\",\"name\":\"Bash\",\"input\":{}}]}}\n"
  for (mid, restart) in #[("thought-live", false), ("thought-restart", true)] do
    mission mid "claudecode"
    discard <| replayHarnessPages store "claudecode" mid (mid ++ "-job")
      #[thinks "Read ", thinks "the " ++ thinks "log", stop ++ tool, thinks "Now ", thinks "fix it"] restart
    check ((← rows mid "thinking") == "2:Read the log|Now fix it") s!"thoughts: {← rows mid "thinking"}"
    let order ← cellOf store.missionsDb
      "SELECT group_concat(event_type) FROM (SELECT event_type FROM mission_events WHERE mission_id=?1 ORDER BY seq);" #[mid]
    check (order == "user_message,thinking,tool_call,thinking") s!"thought order: {order}"
    let open_ ← cellOf store.missionsDb
      ("SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='thinking' AND " ++
       "(json_extract(payload,'$.done') IS NOT 1 OR COALESCE(json_extract(payload,'$.thought_id'),'')='');") #[mid]
    check (open_ == "0") "a finished thought stayed open or has no identity"
  -- A callback from a stopped turn writes nothing.
  mission "thought-fenced" "opencode"
  let late := fun (generation : UInt64) => upsertMissionThought store "thought-fenced" "t1"
    "{\"content\":\"late\",\"thought_id\":\"t1\"}" "2026-12-22T00:00:02Z" (some generation)
  discard <| execParamQuery store.missionsDb "UPDATE missions SET run_generation=3 WHERE id='thought-fenced';" #[]
  check ((← late 2).toOption.isNone && (← late 3).toOption.isSome) "the thought fence ignores the generation"
  discard <| execParamQuery store.missionsDb "UPDATE missions SET status='interrupted' WHERE id='thought-fenced';" #[]
  check ((← late 3).toOption.isNone && (← rows "thought-fenced" "thinking") == "1:late") "a stopped turn wrote a thought"
  -- A turn killed mid-thought keeps every word, although its last log read is empty.
  mission "thought-cut" "claudecode"
  discard <| replayHarnessPages store "claudecode" "thought-cut" "thought-cut-job" #[thinks "Half ", thinks "a thought"]
  check ((← rows "thought-cut" "thinking") == "1:Half a thought") s!"cut thought: {← rows "thought-cut" "thinking"}"
  check ((← cellOf store.missionsDb "SELECT json_extract(payload,'$.done') FROM mission_events WHERE mission_id='thought-cut' AND event_type='thinking';") == "1")
    "a cut thought stayed open"
  -- Pi and OpenCode over ACP stream pieces too. Codex reports whole thoughts.
  check (OrbBin.ClaudeControl.parseOpenCodeAcpUpdate (.obj #[("sessionUpdate", .str "agent_thought_chunk"),
    ("content", .obj #[("text", .str "Look")])])).thinkingChunk "an OpenCode thought chunk is not a whole thought"
  mission "thought-pi" "pi"
  let piThinks := fun (text : String) => renderCompact (.obj #[("type", .str "message_update"),
    ("assistantMessageEvent", .obj #[("type", .str "thinking_delta"), ("delta", .str text)])]) ++ "\n"
  discard <| replayHarnessPages store "pi" "thought-pi" "thought-pi-job" #[piThinks "Check ", piThinks "it"]
  check ((← rows "thought-pi" "thinking") == "1:Check it") s!"pi thoughts: {← rows "thought-pi" "thinking"}"

/-- `/open` keeps the tool calls that thoughts used to crowd out. -/
private def verifyThoughtTail (store : CoreStore) (request : String → String → IO JVal) : IO Unit := do
  let mission := insertThoughtMission store
  -- Rows as older Core stored them: three tool calls, each behind a run of pieces.
  let old := fun (mid backend : String) => do
    mission mid backend
    for call in [0:3] do
      for piece in [0:30] do
        discard <| appendMissionEvent store mid "thinking" s!"\{\"content\":\"{call}.{piece} \"}" "2026-12-22T00:00:02Z"
      discard <| appendMissionEvent store mid "tool_call"
        s!"\{\"tool_call_id\":\"c{call}\",\"tool_name\":\"Bash\",\"args\":\{}}" "2026-12-22T00:00:03Z"
  let events := fun (page : JVal) => (page.fieldArr? "events").getD #[]
  let kinds := fun (page : JVal) => (events page).filterMap (·.fieldStr? "event_type")
  old "thought-old" "claudecode"
  for query in #["tail_turns=8&limit=4", "since_seq=1&tail_on_lag=1&limit=4"] do
    let page ← request "thought-old" query
    check ((kinds page).filter (· == "tool_call") == #["tool_call", "tool_call", "tool_call"])
      s!"thoughts crowded out tool calls ({query}): {kinds page}"
    let thoughts := (events page).filter (·.fieldStr? "event_type" == some "thinking")
    check (thoughts.size == 3 && thoughts.all (fun t => ((t.fieldStr? "content").getD "").endsWith ".29 "))
      s!"stored pieces were not joined ({query}): {thoughts.size}"
    check ((page.field? "gap").isNone && page.fieldNat? "page_max_seq" == some 94 &&
      (query.startsWith "tail" || page.fieldNat? "next_cursor" == some 94)) s!"a complete page reports a gap ({query})"
    let last := thoughts[2]!
    let meta_ := last.fieldOrNull "metadata"
    check (meta_.fieldBool? "fragment" == some true && meta_.fieldNat? "from_sequence" == some 64 &&
      last.fieldNat? "sequence" == some 93) "a joined thought lost its range"
  -- A smaller window keeps the gap contract: the page starts right after the gap.
  let lag ← request "thought-old" "since_seq=1&tail_on_lag=1&limit=1"
  let first := ((events lag)[0]?.bind (·.fieldNat? "sequence")).getD 0
  check ((lag.fieldOrNull "gap").fieldNat? "from_seq" == some 2 &&
    (lag.fieldOrNull "gap").fieldNat? "to_seq" == some (first - 1)) "gap no longer ends where the page starts"
  let some frames := (← queryMissionSyncReplayFrames store "thought-old" (some 90)).toOption
    | throw (IO.userError "thought replay failed")
  check (frames.1.any (·.contains "\"fragment\":true")) "a replayed piece carries no mark"
  -- Whole thoughts of other harnesses stay separate and still leave room for tool calls.
  old "thought-codex" "codex"
  let whole ← request "thought-codex" "tail_turns=8&limit=4"
  check ((kinds whole).size == 94 && ((kinds whole).filter (· == "tool_call")).size == 3)
    s!"whole thoughts were joined or dropped: {(kinds whole).size}"
  -- Long thoughts are shortened before they cost a tool call. The page stays under its cap.
  mission "thought-long" "codex"
  discard <| appendMissionEvent store "thought-long" "tool_call"
    "{\"tool_call_id\":\"early\",\"tool_name\":\"Bash\",\"args\":{}}" "2026-12-22T00:00:02Z"
  let long := renderCompact (.obj #[("content", .str (String.ofList (List.replicate 30000 'x')))])
  for _ in [0:8] do
    discard <| appendMissionEvent store "thought-long" "thinking" long "2026-12-22T00:00:03Z"
  let page ← request "thought-long" "tail_turns=8"
  check ((kinds page).contains "tool_call" && (renderCompact (.arr (events page))).utf8ByteSize ≤ 131072)
    "long thoughts pushed a tool call out of the page"
  check ((((events page).back?.bind (·.fieldStr? "content")).getD "").length == 30000) "the newest thought was shortened"
  let small ← request "thought-long" "tail_turns=8&max_tail_bytes=40000"
  check ((((events small).back?.bind (·.fieldStr? "content")).getD "").length == 20000) "the newest thought gets what fits"

private def verifySyncDeltaAndRbac (store : CoreStore) (app : CoreAppState) (cfg : CoreConfig) : IO Unit := do
  -- Incremental text_delta in-place upsert, cleanup on assistant_message, codexGoalFinalText,
  -- incremental vs legacy WS framing, ?tail_turns=N, POST /ack-read, and GET /bootstrap.
  let midDelta := "m-delta-100"
  discard <| execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO missions(id,title,status,backend,created_at,updated_at,owner_user_id) VALUES(?1,'Delta 100','active','claudecode','2026-12-17T00:00:00Z','2026-12-17T00:00:00Z','');"
    #[midDelta]
  discard <| appendMissionEvent store midDelta "user_message" "{\"content\":\"stream 100\"}" "2026-12-17T00:00:01Z"
  let mut accFull := ""
  for i in [0:100] do
    let piece := s!"tok-{i} "
    accFull := accFull ++ piece
    let tsIso := if i == 99 then "2026-12-17T00:00:09Z" else "2026-12-17T00:00:02Z"
    upsertMissionTextDeltaAndBroadcast store none midDelta
      (renderCompact (.obj #[("content", .str accFull)]))
      (renderCompact (.obj #[("content", .str accFull), ("delta", .str piece)]))
      tsIso none
  let cntStreaming ← cellOf store.missionsDb
    "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='text_delta';" #[midDelta]
  check (cntStreaming == "1") s!"100 streamed deltas leave <=1 text_delta row during streaming, got {cntStreaming}"
  -- F4: in-place update must refresh BOTH created_at and timestamp to match live event timestamp
  let createdAtRow ← cellOf store.missionsDb
    "SELECT created_at FROM mission_events WHERE mission_id=?1 AND event_type='text_delta' LIMIT 1;" #[midDelta]
  let tsRow ← cellOf store.missionsDb
    "SELECT timestamp FROM mission_events WHERE mission_id=?1 AND event_type='text_delta' LIMIT 1;" #[midDelta]
  check (createdAtRow == "2026-12-17T00:00:09Z" && tsRow == "2026-12-17T00:00:09Z")
    s!"in-place text_delta update refreshes both created_at and timestamp: created_at={createdAtRow} timestamp={tsRow}"
  let snapContent ← cellOf store.missionsDb
    "SELECT json_extract(payload,'$.content') FROM mission_events WHERE mission_id=?1 AND event_type='text_delta' LIMIT 1;" #[midDelta]
  check (snapContent == accFull) "in-place text_delta row preserves full cumulative snapshot"
  match ← queryMissionSyncReplayFrames store midDelta (some 50) (some 4096) 500 with
  | .ok (replayFrames, replaySeq, lagged) =>
    let repJv := (replayFrames[0]?.bind (fun s => (OrbBin.Json.parse s).toOption)).getD .null
    let repTs := (repJv.fieldStr? "timestamp").orElse (fun _ => repJv.fieldStr? "created_at")
    check (!lagged && replayFrames.size == 1 && replaySeq == 101 &&
           replayFrames[0]!.contains "tok-99 " && repTs == some "2026-12-17T00:00:09Z")
      s!"since_seq reconnect sees 1 snapshot row with refreshed timestamp: frames={replayFrames.size} seq={replaySeq} ts={repTs}"
  | .error e => check false s!"since_seq replay failed: {e}"
  discard <| appendMissionEvent store midDelta "assistant_message"
    (renderCompact (.obj #[("content", .str accFull)])) "2026-12-17T00:00:03Z"
  let cntAfterFinal ← cellOf store.missionsDb
    "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='text_delta';" #[midDelta]
  check (cntAfterFinal == "1")
    s!"assistant_message retains the 1 coalesced text_delta snapshot row (ACP ingest/smoke parity), got {cntAfterFinal}"
  -- F1 + F3: Codex Goal with two distinct codex_item_id values, reattach-after-commit recovery, and A, B, A ordering
  let midCodexUp := "m-codex-upsert"
  let cJob := "codex-upsert-job"
  let cMarker := "<!-- GOAL_COMPLETE -->"
  discard <| execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO missions(id,title,status,backend,created_at,updated_at,owner_user_id) VALUES(?1,'Codex Upsert','active','codex','2026-12-17T00:00:00Z','2026-12-17T00:00:00Z','');"
    #[midCodexUp]
  discard <| appendMissionEvent store midCodexUp "user_message" "{\"content\":\"goal\"}" "2026-12-17T00:00:01Z"
  let item1 := "Done summary"
  let item2 := item1 ++ "\n" ++ cMarker
  let rawCodex := item1 ++ "\n\n" ++ item2
  let p1 := renderCompact (.obj #[("content", .str item1), ("codex_goal_job", .str cJob), ("codex_item_id", .str "item-1"), ("codex_item_chars", .nat item1.length)])
  let p2 := renderCompact (.obj #[("content", .str rawCodex), ("codex_goal_job", .str cJob), ("codex_item_id", .str "item-2"), ("codex_item_chars", .nat item2.length)])
  upsertMissionTextDeltaAndBroadcast store none midCodexUp p1 p1 "2026-12-17T00:00:02Z" (some "item-1")
  upsertMissionTextDeltaAndBroadcast store none midCodexUp p1 p1 "2026-12-17T00:00:02Z" (some "item-1")
  upsertMissionTextDeltaAndBroadcast store none midCodexUp p2 p2 "2026-12-17T00:00:03Z" (some "item-2")
  let cntCodex ← cellOf store.missionsDb
    "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='text_delta';" #[midCodexUp]
  check (cntCodex == "2") s!"distinct codex_item_id values keep 2 text_delta rows, got {cntCodex}"
  let foldedCodex ← codexGoalFinalText store midCodexUp cJob rawCodex
  check (foldedCodex == item1 ++ "\n" ++ cMarker) s!"codexGoalFinalText folds two distinct upserted items: {foldedCodex}"
  -- F1 reattach-after-commit recovery: committing assistant_message must NOT delete Codex Goal provenance rows
  discard <| appendMissionEvent store midCodexUp "assistant_message"
    (renderCompact (.obj #[("content", .str foldedCodex), ("metadata", .obj #[("answer_job", .str cJob)])]))
    "2026-12-17T00:00:04Z"
  let cntCodexAfterCommit ← cellOf store.missionsDb
    "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='text_delta';" #[midCodexUp]
  check (cntCodexAfterCommit == "2")
    s!"F1: assistant_message preserves Codex Goal provenance text_delta rows, got {cntCodexAfterCommit}"
  let foldedAfterCommit ← codexGoalFinalText store midCodexUp cJob rawCodex
  check (foldedAfterCommit == foldedCodex)
    s!"F1: codexGoalFinalText reattach-after-commit returns same folded text: {foldedAfterCommit}"
  -- F3: A, B, A codex_item_id sequence must insert a new row for the second A (3 rows, not 2)
  let midABA := "m-codex-aba"
  let abaJob := "codex-aba-job"
  discard <| execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO missions(id,title,status,backend,created_at,updated_at,owner_user_id) VALUES(?1,'Codex ABA','active','codex','2026-12-17T00:00:00Z','2026-12-17T00:00:00Z','');"
    #[midABA]
  discard <| appendMissionEvent store midABA "user_message" "{\"content\":\"aba\"}" "2026-12-17T00:00:01Z"
  let abaA1 := "First A"
  let abaB := abaA1 ++ "\n\nMiddle B"
  let abaA2Item := "Middle B\n" ++ cMarker
  let abaRaw := abaB ++ "\n\n" ++ abaA2Item
  let pA1 := renderCompact (.obj #[("content", .str abaA1), ("codex_goal_job", .str abaJob), ("codex_item_id", .str "item-A"), ("codex_item_chars", .nat abaA1.length)])
  let pB := renderCompact (.obj #[("content", .str abaB), ("codex_goal_job", .str abaJob), ("codex_item_id", .str "item-B"), ("codex_item_chars", .nat ("Middle B".length))])
  let pA2 := renderCompact (.obj #[("content", .str abaRaw), ("codex_goal_job", .str abaJob), ("codex_item_id", .str "item-A"), ("codex_item_chars", .nat abaA2Item.length)])
  upsertMissionTextDeltaAndBroadcast store none midABA pA1 pA1 "2026-12-17T00:00:02Z" (some "item-A")
  upsertMissionTextDeltaAndBroadcast store none midABA pB pB "2026-12-17T00:00:03Z" (some "item-B")
  upsertMissionTextDeltaAndBroadcast store none midABA pA2 pA2 "2026-12-17T00:00:04Z" (some "item-A")
  let cntABA ← cellOf store.missionsDb
    "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='text_delta';" #[midABA]
  check (cntABA == "3") s!"F3: A, B, A codex_item_id inserts 3 distinct rows, got {cntABA}"
  let foldedABA ← codexGoalFinalText store midABA abaJob abaRaw
  check (foldedABA == abaB ++ "\n" ++ cMarker) s!"F3: codexGoalFinalText folds B + second A in seq order: {foldedABA}"
  -- F2: deterministic replay-to-live handoff watermark suppresses delayed seq <= finalSeq incremental delta
  let midHandoff := "m-sync-handoff"
  discard <| execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO missions(id,title,status,backend,created_at,updated_at,owner_user_id) VALUES(?1,'Sync Handoff','active','claudecode','2026-12-17T00:00:00Z','2026-12-17T00:00:00Z','goal-test-admin');"
    #[midHandoff]
  discard <| appendMissionEvent store midHandoff "user_message" "{\"content\":\"hi\"}" "2026-12-17T00:00:01Z"
  upsertMissionTextDeltaAndBroadcast store none midHandoff
    "{\"content\":\"hel\"}" "{\"content\":\"hel\",\"delta\":\"hel\"}" "2026-12-17T00:00:02Z" none
  upsertMissionTextDeltaAndBroadcast store none midHandoff
    "{\"content\":\"hello\"}" "{\"content\":\"hello\",\"delta\":\"lo\"}" "2026-12-17T00:00:03Z" none
  let .ok (hListenFd, hPort) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "F2 handoff listen failed")
  try
    let adminCaller : CallerPrincipal := { userId := "goal-test-admin", username := "goal-test-admin", role := "admin", sessionEpoch := 1 }
    -- The blocking session must leave the single CI worker free for its async writer.
    let srvTask ← IO.asTask (prio := .dedicated) do
      match ← LeanSys.Posix.tcpAcceptPoll hListenFd 2000 with
      | .ok cfd =>
        try
          runSyncWebSocketSessionLoop app adminCaller cfd (some 32) #[]
        finally
          discard <| LeanSys.Posix.closeFd cfd
      | .error _ => pure ()
    let .ok wfd ← LeanSys.Posix.tcpConnect "127.0.0.1" hPort
      | throw (IO.userError "F2 handoff connect failed")
    try
      let mask4 := ByteArray.mk #[0x37, 0xFA, 0x21, 0x3D]
      let sendWsClient := fun (txt : String) => do
        if let some frm := LeanSys.WebSocket.encodeFrame? { fin := true, opcode := .text, payload := txt.toUTF8 } (some mask4) then
          discard <| LeanSys.Posix.writeAll wfd frm false
      sendWsClient s!"\{\"op\":\"subscribe\",\"mission_id\":\"{midHandoff}\",\"since_seq\":0,\"delta_mode\":\"incremental\"}"
      let mut rxBuf := ByteArray.empty
      let mut frames : Array String := #[]
      let readUntil := fun (needle : String) (rxInit : ByteArray) (fInit : Array String) => do
        let mut rb := rxInit
        let mut fs := fInit
        for _ in [0:40] do
          if fs.any (·.contains needle) then break
          if let .ok () ← LeanSys.Posix.pollReadable wfd 100 then
            let ch ← LeanSys.Posix.readStreamChunk wfd 16384
            if ch.isEmpty then break
            rb := rb ++ ch
            let mut more := true
            while more do
              match LeanSys.WebSocket.decodeFramePrefix rb false with
              | .ok (some (frm, cons)) =>
                rb := rb.extract cons rb.size
                if frm.opcode == .text then
                  fs := fs.push ((String.fromUTF8? frm.payload).getD "")
              | _ => more := false
        return (rb, fs)
      (rxBuf, frames) ← readUntil "\"type\":\"sync_caught_up\"" rxBuf frames
      check (frames.any (·.contains "\"type\":\"sync_caught_up\""))
        s!"F2: subscriber received sync_caught_up, frames={frames}"
      -- Simulate delayed async listener callback for already-replayed seq=3 ("lo"), then fresh seq=4 (" world")
      if let some lRef := store.eventListenersRef? then
        let listeners ← lRef.get
        for (_, cb) in listeners do
          try cb midHandoff 3 "text_delta" "{\"content\":\"hello\",\"delta\":\"lo\"}" "2026-12-17T00:00:03Z" catch _ => pure ()
          try cb midHandoff 4 "text_delta" "{\"content\":\"hello world\",\"delta\":\" world\"}" "2026-12-17T00:00:04Z" catch _ => pure ()
      sendWsClient "{\"op\":\"ping\",\"ts\":9901}"
      (rxBuf, frames) ← readUntil "\"ts\":9901" rxBuf frames
      let mut foldedWs := ""
      let mut sawDupSeq3Delta := false
      for f in frames do
        let jv := (OrbBin.Json.parse f).toOption.getD .null
        if jv.fieldStr? "type" == some "text_delta" &&
            jv.fieldStr? "event_type" == some "text_delta" &&
            jv.fieldStr? "mission_id" == some midHandoff then
          if jv.fieldStr? "mode" == some "delta" then
            if jv.fieldNat? "sequence" == some 3 then sawDupSeq3Delta := true
            foldedWs := foldedWs ++ (jv.fieldStr? "delta").getD ""
          else
            foldedWs := (jv.fieldStr? "content").getD foldedWs
      check (!sawDupSeq3Delta && foldedWs == "hello world")
        s!"F2: delayed seq<=finalSeq incremental delta suppressed (no 'hellolo'): sawDup={sawDupSeq3Delta} folded='{foldedWs}' frames={frames}"
    finally
      discard <| LeanSys.Posix.closeFd wfd
    let _ := srvTask.get
  finally
    discard <| LeanSys.Posix.closeFd hListenFd
  -- Incremental vs legacy WS text_delta frame rendering
  let dualPayload := renderCompact (.obj #[("content", .str "hello world"), ("delta", .str "world")])
  let incFrame := renderSyncWsEventJson midDelta 7 "text_delta" dualPayload "2026-12-17T00:00:02Z" (some 4096) false true
  let legFrame := renderSyncWsEventJson midDelta 7 "text_delta" dualPayload "2026-12-17T00:00:02Z" (some 4096) false false
  let incJv := (OrbBin.Json.parse incFrame).toOption.getD .null
  let legJv := (OrbBin.Json.parse legFrame).toOption.getD .null
  check (incJv.fieldStr? "delta" == some "world" && incJv.fieldStr? "mode" == some "delta" && (incJv.field? "content").isNone)
    s!"delta_mode:incremental strips content and emits delta+mode: {incFrame}"
  check (legJv.fieldStr? "content" == some "hello world" && (legJv.field? "mode").isNone && (legJv.field? "delta").isNone)
    s!"legacy WS subscriber receives full content without mode=delta: {legFrame}"
  -- ?tail_turns=N on /open, POST /ack-read, and GET /bootstrap
  let midTail := "m-tail-turns"
  discard <| execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO missions(id,title,status,backend,created_at,updated_at,owner_user_id) VALUES(?1,'Tail Turns','awaiting_user','codex','2026-12-17T00:00:00Z','2026-12-17T00:00:00Z','goal-test-admin');"
    #[midTail]
  for t in [1:5] do
    discard <| appendMissionEvent store midTail "user_message"
      (renderCompact (.obj #[("content", .str s!"turn-{t}")])) s!"2026-12-17T00:00:0{t}Z"
    if t == 3 then
      discard <| appendMissionEvent store midTail "user_message"
        (renderCompact (.obj #[("content", .str "queued-mid-turn"), ("queued", .bool true)])) "2026-12-17T00:00:03Z"
    discard <| appendMissionEvent store midTail "assistant_message"
      (renderCompact (.obj #[("content", .str s!"reply-{t}")])) s!"2026-12-17T00:00:0{t}Z"
  let syncJwt := mintSessionTokenV2 cfg.jwtSecret "goal-test-admin" "goal-test-admin" 1 3600
  let sendCtrl := fun (method path body : String) => do
    let rawReq := s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {syncJwt}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok req := LeanSys.Http.parseRequest rawReq.toUTF8 none | throw (IO.userError s!"parseRequest failed: {method} {path}")
    let .ok resp ← dispatchCoreRequest app req 100 | throw (IO.userError s!"dispatch failed: {method} {path}")
    return resp
  let openResp ← sendCtrl "GET" s!"/api/control/missions/{midTail}/open?tail_turns=2" ""
  check (openResp.status == 200) s!"/open?tail_turns=2 status={openResp.status}"
  let openBodyStr := (String.fromUTF8? openResp.body).getD ""
  let openJv := (OrbBin.Json.parse openBodyStr).toOption.getD .null
  let evArr := (openJv.fieldArr? "events").getD #[]
  check (openJv.fieldBool? "has_more" == some true && evArr.size == 5 &&
         (evArr[0]?.bind (·.fieldStr? "content")) == some "turn-3")
    s!"/open?tail_turns=2 slices at 2nd newest non-queued user_message with has_more=true: {openBodyStr}"
  verifyThoughtIngest store
  verifyThoughtTail store fun mid query => do
    let response ← sendCtrl "GET" s!"/api/control/missions/{mid}/open?{query}" ""
    check (response.status == 200) s!"open {query}: {response.status}"
    return (OrbBin.Json.parse ((String.fromUTF8? response.body).getD "")).toOption.getD .null
  verifyTranscriptOpen store midTail fun query => do
    let response ← sendCtrl "GET" s!"/api/control/missions/{midTail}/open?{query}" ""
    let body := (String.fromUTF8? response.body).getD ""
    check (response.status == 200) s!"open failed: {body}"
    return (OrbBin.Json.parse body).toOption.getD .null
  let ackResp ← sendCtrl "POST" s!"/api/control/missions/{midTail}/ack-read" "{}"
  check (ackResp.status == 200) s!"/ack-read status={ackResp.status}"
  let ackBodyStr := (String.fromUTF8? ackResp.body).getD ""
  let ackJv := (OrbBin.Json.parse ackBodyStr).toOption.getD .null
  check (ackJv.fieldBool? "ok" == some true && ackJv.fieldBool? "opened" == some true)
    s!"/ack-read returns ok+opened: {ackBodyStr}"
  let openedAt ← cellOf store.missionsDb "SELECT COALESCE(opened_at,'') FROM missions WHERE id=?1;" #[midTail]
  check (!openedAt.isEmpty) "/ack-read updates missions.opened_at"
  let bootResp ← sendCtrl "GET" "/api/control/bootstrap" ""
  check (bootResp.status == 200) s!"/bootstrap status={bootResp.status}"
  let bootBodyStr := (String.fromUTF8? bootResp.body).getD ""
  let bootJv := (OrbBin.Json.parse bootBodyStr).toOption.getD .null
  check ((bootJv.fieldArr? "missions").isSome && (bootJv.fieldArr? "projects").isSome &&
         ((bootJv.field? "inbox_state").bind (·.field? s!"seen:{midTail}")).isSome)
    s!"/bootstrap returns missions, projects, and updated inbox_state: {bootBodyStr}"
  -- F5: Multi-tenant RBAC denial tests for /ack-read, /bootstrap, and inline mission_presentation
  discard <| execParamQuery store.missionsDb
    "INSERT OR REPLACE INTO users(id,username,password_hash,role,session_epoch) VALUES('goal-test-other','goal-test-other','synthetic-hash','member',1);" #[]
  let otherJwt := mintSessionTokenV2 cfg.jwtSecret "goal-test-other" "goal-test-other" 1 3600
  let sendOtherCtrl := fun (method path body : String) => do
    let rawReq := s!"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {otherJwt}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
    let .ok req := LeanSys.Http.parseRequest rawReq.toUTF8 none | throw (IO.userError s!"parseRequest failed: {method} {path}")
    let .ok resp ← dispatchCoreRequest app req 100 | throw (IO.userError s!"dispatch failed: {method} {path}")
    return resp
  let unauthAckResp ← sendOtherCtrl "POST" s!"/api/control/missions/{midTail}/ack-read" "{}"
  check (unauthAckResp.status == 403 || unauthAckResp.status == 404)
    s!"RBAC: unauthorized user denied /ack-read on admin mission, got status={unauthAckResp.status}"
  let openedAtAfterUnauth ← cellOf store.missionsDb "SELECT COALESCE(opened_at,'') FROM missions WHERE id=?1;" #[midTail]
  check (openedAtAfterUnauth == openedAt)
    s!"RBAC: denied /ack-read left missions.opened_at untouched: before={openedAt} after={openedAtAfterUnauth}"
  let otherSeenCnt ← cellOf store.askDb
    "SELECT COUNT(*) FROM user_inbox_state WHERE user_id='goal-test-other' AND entry_key=?1;" #[s!"seen:{midTail}"]
  check (otherSeenCnt == "0") s!"RBAC: denied /ack-read wrote no seen state for unauthorized user, got {otherSeenCnt}"
  let unauthBootResp ← sendOtherCtrl "GET" "/api/control/bootstrap" ""
  check (unauthBootResp.status == 200) s!"RBAC: unauthorized user /bootstrap status={unauthBootResp.status}"
  let unauthBootStr := (String.fromUTF8? unauthBootResp.body).getD ""
  let unauthBootJv := (OrbBin.Json.parse unauthBootStr).toOption.getD .null
  let unauthMissions := (unauthBootJv.fieldArr? "missions").getD #[]
  let leakedInBoot := unauthMissions.any (fun m => m.fieldStr? "id" == some midTail) ||
    ((unauthBootJv.field? "inbox_state").bind (·.field? s!"seen:{midTail}")).isSome
  check (!leakedInBoot) s!"RBAC: /bootstrap does not leak admin mission or seen state to unauthorized user: {unauthBootStr}"
  let .ok (rbacListenFd, rbacPort) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 4
    | throw (IO.userError "RBAC presentation listen failed")
  try
    let otherCaller : CallerPrincipal := { userId := "goal-test-other", username := "goal-test-other", role := "member", sessionEpoch := 1 }
    let rbacSrvTask ← IO.asTask (prio := .dedicated) do
      match ← LeanSys.Posix.tcpAcceptPoll rbacListenFd 2000 with
      | .ok cfd =>
        try
          runSyncWebSocketSessionLoop app otherCaller cfd (some 32) #[]
        finally
          discard <| LeanSys.Posix.closeFd cfd
      | .error _ => pure ()
    let .ok rfd ← LeanSys.Posix.tcpConnect "127.0.0.1" rbacPort
      | throw (IO.userError "RBAC presentation connect failed")
    try
      let mask4 := ByteArray.mk #[0x37, 0xFA, 0x21, 0x3D]
      let sendOtherWs := fun (txt : String) => do
        if let some frm := LeanSys.WebSocket.encodeFrame? { fin := true, opcode := .text, payload := txt.toUTF8 } (some mask4) then
          discard <| LeanSys.Posix.writeAll rfd frm false
      sendOtherWs "{\"op\":\"set_presentation\",\"enabled\":true}"
      let mut rBuf := ByteArray.empty
      let mut rFrames : Array String := #[]
      let readRbacUntil := fun (needle : String) (rxInit : ByteArray) (fInit : Array String) => do
        let mut rb := rxInit
        let mut fs := fInit
        for _ in [0:40] do
          if fs.any (·.contains needle) then break
          if let .ok () ← LeanSys.Posix.pollReadable rfd 100 then
            let ch ← LeanSys.Posix.readStreamChunk rfd 16384
            if ch.isEmpty then break
            rb := rb ++ ch
            let mut more := true
            while more do
              match LeanSys.WebSocket.decodeFramePrefix rb false with
              | .ok (some (frm, cons)) =>
                rb := rb.extract cons rb.size
                if frm.opcode == .text then
                  fs := fs.push ((String.fromUTF8? frm.payload).getD "")
              | _ => more := false
        return (rb, fs)
      (rBuf, rFrames) ← readRbacUntil "\"presentation\":true" rBuf rFrames
      discard <| appendMissionEvent store midTail "assistant_message"
        "{\"content\":\"top-secret-admin-reply\"}" "2026-12-17T00:00:10Z"
      IO.sleep 30
      sendOtherWs "{\"op\":\"ping\",\"ts\":9902}"
      (rBuf, rFrames) ← readRbacUntil "\"ts\":9902" rBuf rFrames
      let leakedPres := rFrames.any (fun f => f.contains midTail || f.contains "top-secret-admin-reply")
      check (!leakedPres)
        s!"RBAC: inline mission_presentation does not leak admin mission metadata/preview to unauthorized user: {rFrames}"
    finally
      discard <| LeanSys.Posix.closeFd rfd
    let _ := rbacSrvTask.get
  finally
    discard <| LeanSys.Posix.closeFd rbacListenFd

set_option maxRecDepth 2000 in
def run : IO Unit := do
  let pending : InferenceSample := { mission := "a", generation := 1, request := "first", started := 0 }
  let later := { pending with request := "second", started := 302000 }
  let failed := { pending with finished := true, http := 500 }
  check (inferenceLabel #[pending] "a" 1 9999 == "" &&
    inferenceLabel #[pending] "a" 1 10000 == "Waiting for provider · 10s without output" &&
    inferenceLabel #[pending] "a" 1 60000 == "Provider slow · 60s without output")
    "first-output wait thresholds"
  check ((inferenceLabel #[pending, later] "a" 1 303000).endsWith "2 requests pending" &&
    (inferenceLabel #[failed, later] "a" 1 408000).startsWith "Provider returned HTTP 500" &&
    inferenceLabel #[failed, { later with output := true }] "a" 1 409000 == "Streaming")
    "overlapping requests and delayed provider failure"
  check (inferenceLabel #[failed] "b" 1 409000 == "" &&
    inferenceLabel #[failed] "a" 2 409000 == "" &&
    inferenceLabel #[failed] "a" 1 3600000 == "")
    "no cross-mission, cross-generation or expired hints"
  -- A 28-minute slot wait followed by the first running poll still has 15 minutes to emit.
  let queued := firstOutputDeadline none false 1680 900
  let started := firstOutputDeadline queued true 1681 900
  check (queued.isNone && started == some 2581) "queued time consumed the first-output budget"
  check (firstOutputDeadline started true 2581 900 == started) "polling extended the running deadline"
  check ((firstOutputDeadline none true 1681 0).isNone) "disabled first-output watchdog armed"
  OrbCore.CloudHttpAndWorkerTests.run
  checkSidecarAuthFileDuplicated
  r24_lost_reply_is_uncertain_not_rejected
  r24_failed_enqueue_is_not_success
  r24_failed_dispatch_is_not_success
  r24_failed_cancel_is_not_success
  let root := s!"/tmp/orb-turn-outcome-{← newUuidV4}"
  IO.FS.createDirAll s!"{root}/.sandboxed-sh"
  try
    verifyNativeApprovalBudget root
    verifyNativeOAuthRotation root
    verifyAdminDirectAntigravityStaticTarget root
    verifyManagedWorkerLoss root
    verifyRemoteUsageReceipts root
    verifyHistoricalLoss root
    verifyTurnDiagnostics root
    verifyPlanCancelOrder root
    verifyRemoteUsageProgress root
    startupRecovery root
    let .ok store ← openCoreStore s!"{root}/.sandboxed-sh" | throw (IO.userError "turn outcome store open failed")
    let sup ← newRemoteJobSupervisor "turn-outcome-fixture-secret" false
    try
      let cfg : CoreConfig := {
        workingDir := root
        dashboardPassword := "turn-outcome-fixture-password"
        jwtSecret := "turn-outcome-fixture-jwt-secret-0123456789"
      }
      let app : CoreAppState := {
        cfg := cfg, store := store, searchIdx? := none,
        managedRef := (← IO.mkRef ({} : ManagedFleetState)), chainsRef := (← IO.mkRef (#[] : Array RoutingChain)),
        proxyCooldownsRef := (← IO.mkRef (#[] : Array AccountCooldown)), seqRef := (← IO.mkRef (1 : UInt64))
      }
      let db := store.missionsDb
      verifyPollResumeUsage store
      verifyHostUsageFence app
      let newMission := fun (mid tags : String) => do
        let .ok _ ← execParamQuery db
            ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
             "VALUES(?1,'turn','active','claudecode','','','managed',?2,1,1,'t0','t0');") #[mid, tags]
          | throw (IO.userError "turn outcome mission insert failed")
        discard <| appendMissionEvent store mid "user_message" "{\"content\":\"do the task\"}" "t0"
      -- Use the production setup and finish callback, without spawning Codex.
      for (mid, port) in #[("m-local-codex-direct", (0 : UInt16)), ("m-local-codex-router", 3123)] do
        newMission mid "[]"
        reserveHostFixture db mid
        let .ok _ ← execParamQuery db "UPDATE missions SET backend='codex' WHERE id=?1;" #[mid]
          | throw (IO.userError "local Codex backend fixture")
        let minted ← IO.mkRef (none : Option String)
        let .ok setup ← resolveLocalCoreHarnessSetup app mid "" "Codex" "gpt-6-astra" port (← coreEpochSec) minted 1
          | throw (IO.userError "local Codex launch setup")
        check (setup.directCodex == (port == 0) && (← minted.get).isSome == (port != 0))
          "only an admitted own-login Codex launch has direct usage"
        let parsed := OrbBin.ClaudeControl.parseOneShotHarnessEvent "codex"
          "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"cached_input_tokens\":80,\"output_tokens\":7}}"
        let callbacks := buildCoreHarnessCallbacks app mid (some 1) (directCodex := setup.directCodex)
        callbacks.onTurnFinished {
          runId := mid, generation := 1, harness := "codex", cwd := root, text := "ok", done := true,
          exitCode? := some 0, model? := setup.model, inputTokens? := parsed.inputTokens?,
          outputTokens? := parsed.outputTokens?, cacheReadTokens? := parsed.cacheReadTokens? }
        let count ← cellOf db "SELECT COUNT(*) FROM proxy_usage WHERE mission_id=?1;" #[mid]
        check (count == if port == 0 then "1" else "0") "proxied Codex cannot append a native row"
        if port == 0 then
          check ((← cellOf db
            "SELECT COUNT(*) FROM proxy_usage WHERE mission_id=?1 AND provider='openai' AND account_id='native:openai' AND input_tokens=20 AND cache_read_tokens=80 AND output_tokens=7;"
            #[mid]) == "1") "direct Codex stores disjoint usage buckets"
      -- What every local harness reports when it exits 0 having said and done nothing.
      let finishEmpty := fun (mid : String) => do
        let some mr ← getMission? store mid | throw (IO.userError "missing host fixture")
        (buildCoreHarnessCallbacks app mid (some mr.runGeneration)).onTurnFinished
          { runId := "r", generation := mr.runGeneration, harness := "claudecode", cwd := root, done := true, exitCode? := some 0 }
      let statusOf := fun (mid : String) => cellOf db "SELECT status FROM missions WHERE id=?1;" #[mid]
      let retries := fun (mid : String) =>
        cellOf db "SELECT COALESCE(group_concat(reason || '/' || phase, ','),'') FROM (SELECT reason,phase FROM mission_continuations WHERE mission_id=?1 ORDER BY rowid);" #[mid]
      let emptyErrors := fun (mid : String) =>
        cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='error' AND payload LIKE '%empty_turn%';" #[mid]

      -- A stale provider hint and an unconfirmed tool call must never cause
      -- the command to be repeated after an actual Codex process crash.
      do
        let mid := "m-codex-crash-101"
        newMission mid "[]"
        reserveHostFixture db mid
        discard <| execParamQuery db "UPDATE missions SET backend='codex' WHERE id=?1;" #[mid]
        discard <| appendMissionEvent store mid "tool_call" "{\"tool_call_id\":\"pending\"}" "t1"
        let callbacks := buildCoreHarnessCallbacks app mid (some 1)
        callbacks.onStructuredEvent "error" OrbBin.ClaudeControl.codexCrashPayload
        callbacks.onTurnFinished {
          runId := mid, generation := 1, harness := "codex", cwd := root, done := true
          exitCode? := some 101, error? := some "[orb:stream_incomplete] stale", sessionId? := some "session-101"
        }
        check ((← retries mid).isEmpty && (← cellOf db
          "SELECT status||':'||terminal_reason||':'||session_id FROM missions WHERE id=?1;" #[mid]) ==
          "blocked:codex_exit_101:session-101") "Codex process crash preserves manual resume without replay"

      -- Force a crash between the body and the terminal. Retrying the
      -- settlement must reuse the committed body and never publish twice.
      let answerMid := "m-answer-reference"
      newMission answerMid "[]"
      let .ok _ ← execParamQuery db
          "UPDATE missions SET status='pending',placement_job_id='job-a' WHERE id=?1;" #[answerMid]
        | throw (IO.userError "pending remote fixture")
      let .ok _ ← execParamQuery db
          "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('answer-run',?1,1,'running','job-a');" #[answerMid]
        | throw (IO.userError "remote run fixture")
      let setupAnswer (sql : String) : IO Unit := do
        let .ok _ ← execParamQuery db sql #[] | throw (IO.userError sql)
      setupAnswer "UPDATE missions SET placement_job_id='' WHERE id='m-answer-reference';"
      setupAnswer "UPDATE mission_runs SET execution_state='terminal' WHERE id='answer-run';"
      let .error "event_generation_fenced" ← saveRemoteAnswer store none answerMid "job-a" "late" "t1" 1
        | throw (IO.userError "terminal history supplied unplaced ownership")
      setupAnswer "UPDATE mission_runs SET execution_state='running' WHERE id='answer-run';"
      setupAnswer "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('ambiguous-run','m-answer-reference',1,'running','job-b');"
      let .error "event_generation_fenced" ← saveRemoteAnswer store none answerMid "job-a" "late" "t1" 1
        | throw (IO.userError "ambiguous unplaced ownership admitted")
      setupAnswer "DELETE FROM mission_runs WHERE id='ambiguous-run';"
      let .error "event_generation_fenced" ← saveRemoteAnswer store none answerMid "wrong-job" "late" "t1" 1
        | throw (IO.userError "different job in the same generation not fenced")
      let .ok seq ← saveRemoteAnswer store none answerMid "job-a" "saved" "t1" 1
        | throw (IO.userError "pending job's answer rejected")
      let finishAnswer := settleRemoteAnswer store none answerMid "job-a" 1 20
        "completed" "completed" "saved" (some seq) true false
      let .ok _ ← execParamQuery db
          ("CREATE TRIGGER reject_terminal BEFORE INSERT ON mission_events WHEN NEW.mission_id='m-answer-reference' " ++
           "AND NEW.event_type='mission_status_changed' BEGIN SELECT RAISE(ABORT,'injected'); END;") #[]
        | throw (IO.userError "terminal fault fixture")
      let .error _ ← finishAnswer | throw (IO.userError "failed terminal write reported success")
      check ((← statusOf answerMid) == "pending" &&
        (← cellOf db "SELECT execution_state FROM mission_runs WHERE id='answer-run';" #[]) == "running")
        "failed terminal insert rolls back both status and run closure"
      let .ok _ ← execParamQuery db "DROP TRIGGER reject_terminal;" #[]
        | throw (IO.userError "terminal fault cleanup")
      let .ok replay ← saveRemoteAnswer store none answerMid "job-a" "saved" "t2" 1
        | throw (IO.userError "could not retry answer")
      let .error "answer_conflict" ← saveRemoteAnswer store none answerMid "job-a" "different" "t2" 1
        | throw (IO.userError "replay allowed a conflicting second answer")
      check (replay == seq) "retry preserves the original answer sequence"
      let .error "answer_reference_missing" ← settleRemoteAnswer store none answerMid "job-a" 1 20
          "completed" "completed" "saved" (some (seq + 1)) true false
        | throw (IO.userError "accepted a nonexistent answer")
      let .ok _ ← finishAnswer | throw (IO.userError "answer settlement failed")
      check ((← cellOf db "SELECT placement_job_id FROM missions WHERE id=?1;" #[answerMid]) == "job-a")
        "legacy owner backfilled for recovery"
      let .error "event_generation_fenced" ← finishAnswer
        | throw (IO.userError "second terminal accepted")
      let reference ← cellOf db
        ("SELECT json_extract(s.payload,'$.metadata.answer_sequence') FROM mission_events s " ++
         "JOIN mission_events a ON a.mission_id=s.mission_id AND a.sequence=?2 " ++
         "WHERE s.mission_id=?1 AND s.event_type='mission_status_changed' AND a.event_type='assistant_message' " ++
         "AND json_extract(a.payload,'$.metadata.answer_generation')='1' " ++
         "AND json_extract(s.payload,'$.metadata.answer_outcome')='text' " ++
         "AND json_extract(s.payload,'$.metadata.answer_job')='job-a' " ++
         "AND json_extract(s.payload,'$.metadata.answer_generation')='1';") #[answerMid, toString seq]
      check (reference == toString seq) "terminal names the committed answer in the same generation"
      let .ok (some detail) ← missionDetailJson store answerMid
        | throw (IO.userError "missing settled mission detail")
      -- A route names the model that last answered it; side calls and direct choices do not show.
      let served := fun (choice : String) => do
        let .ok _ ← execParamQuery db "UPDATE missions SET model_override=?2 WHERE id=?1;" #[answerMid, choice]
          | throw (IO.userError "served model choice")
        let .ok (some body) ← missionDetailJson store answerMid | throw (IO.userError "served model detail")
        return ((OrbBin.Json.parse body).toOption.bind (·.fieldStr? "served_model")).getD ""
      check ((← served "builtin/smart") == "") "nothing is named before a model answers"
      for (asked, provider, model) in [("builtin/smart", "openai", "gpt-old"), ("builtin/smart", "anthropic", "claude-new"),
          ("other/side-call", "xai", "grok-side"), ("claude-direct", "anthropic", "claude-direct"), ("xai/grok", "xai", "grok")] do
        let .ok _ ← execParamQuery db
            "INSERT INTO proxy_usage(timestamp,model,provider,mission_id,requested_model) VALUES('t0',?3,?2,?4,?1);"
            #[asked, provider, model, answerMid] | throw (IO.userError "served model usage")
      check ((← served "builtin/smart") == "anthropic/claude-new") "a route shows the model that answered last"
      check ((← served "claude-direct") == "" && (← served "xai/grok") == "") "a direct choice needs no second name"
      check ((← served "") == "anthropic/claude-new") "no choice means the default route"
      let .ok firstPage ← queryMissionEventsPage store answerMid (some 0) none 1
        | throw (IO.userError "missing first covered page")
      for cursor in #[none, some (0 : UInt64)] do
        let invalid := { firstPage with hasMore := true, nextCursor := cursor }
        check ((← answerRecoveryJson store answerMid detail none invalid) == "null")
          "missing tail boundary cannot certify a prefix"
      let .ok evidence := OrbBin.Json.parse (← answerRecoveryJson store answerMid detail (some 0) firstPage)
        | throw (IO.userError "invalid recovery response")
      check (evidence.fieldStr? "through" == some "1" &&
          evidence.fieldStr? "message" == some (toString seq) &&
          evidence.fieldStr? "terminal" == some (toString (seq + 1)))
        "the terminal is visible but its page is not covered yet"
      let .ok _ ← execParamQuery db
          "UPDATE missions SET run_generation=2,status='active' WHERE id=?1;" #[answerMid]
        | throw (IO.userError "takeover fixture")
      check ((← answerRecoveryJson store answerMid detail (some 0) firstPage) == "null")
        "an old mission detail cannot certify a newer generation"
      let .error "event_generation_fenced" ← saveRemoteAnswer store none answerMid "job-a" "late" "t3" 1
        | throw (IO.userError "stale answer not fenced")
      let .error "event_generation_fenced" ← finishAnswer
        | throw (IO.userError "stale terminal not fenced")
      let .error "event_generation_fenced" ← settleRemoteAnswer store none answerMid "job-a" 2 21
          "completed" "completed" "" none true true
        | throw (IO.userError "placement alone cannot certify missing run")
      setupAnswer "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('answer-run-2','m-answer-reference',2,'running','job-a');"
      setupAnswer "CREATE TRIGGER skip_run_close BEFORE UPDATE ON mission_runs WHEN OLD.id='answer-run-2' BEGIN SELECT RAISE(IGNORE); END;"
      let .error "remote_run_closure_failed" ← settleRemoteAnswer store none answerMid "job-a" 2 21
          "completed" "completed" "" none true true
        | throw (IO.userError "zero-row run closure was accepted")
      setupAnswer "DROP TRIGGER skip_run_close;"
      check ((← statusOf answerMid) == "active") "failed run closure rolls back status"
      let .error "answer_incomplete" ← settleRemoteAnswer store none answerMid "job-a" 2 21
          "completed" "completed" "partial" none false true
        | throw (IO.userError "unconfirmed EOF cannot complete a turn")
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1;" #[answerMid]) == "3")
        "stale job and incomplete evidence leave the user, answer and terminal rows intact"
      let .ok _ ← settleRemoteAnswer store none answerMid "job-a" 2 22
          "completed" "completed" "" none true true
        | throw (IO.userError "tool-only success rejected")
      check ((← cellOf db
        "SELECT json_extract(payload,'$.metadata.answer_outcome') FROM mission_events WHERE mission_id=?1 ORDER BY id DESC LIMIT 1;"
        #[answerMid]) == "no_output") "tool-only success needs no invented answer"

      -- A failed remote turn must NOT write partial assistant prose into mission_status_changed.content.
      newMission "m-fail-prose" "[]"
      discard <| execParamQuery db
        "UPDATE missions SET placement_job_id='job-fail',run_generation=1,status='active' WHERE id='m-fail-prose';" #[]
      let .ok _ ← db.mu.atomically do
        insertMissionRunUnlocked db "run-fail-prose" "m-fail-prose" "1" "running" "" "job-fail" "t0"
        | throw (IO.userError "failed prose fixture run")
      let .ok _ ← settleRemoteAnswer store none "m-fail-prose" "job-fail" 1 23
          "failed" "remote_job_failed" "Long partial assistant prose that must not become a second Mission failed card." none true true
        | throw (IO.userError "failed settleRemoteAnswer rejected")
      check ((← cellOf db
        "SELECT COALESCE(json_extract(payload,'$.content'),'') FROM mission_events WHERE mission_id='m-fail-prose' AND event_type='mission_status_changed' ORDER BY id DESC LIMIT 1;"
        #[]) == "") "failed settleRemoteAnswer omits partial assistant prose from mission_status_changed.content"
      let parsedTurnFailed := OrbBin.ClaudeControl.parseOneShotHarnessEvent "codex"
        "{\"type\":\"turn.failed\",\"error\":{\"message\":\"You're approved for Daybreak Blue, but this session was not authenticated with an authorized hardware key.\"}}"
      check (parsedTurnFailed.errorMsg?.any (fun s => (s.splitOn "Daybreak Blue").length > 1))
        "codex turn.failed extracts error.message cleanly"

      newMission "m-empty" "[]"
      reserveHostFixture db "m-empty"
      finishEmpty "m-empty"
      check ((← retries "m-empty") == "empty_turn_retry:1/1") s!"an empty turn arms one retry, got '{← retries "m-empty"}'"
      check ((← statusOf "m-empty") == "awaiting_user" && (← emptyErrors "m-empty") == "1") "the empty turn is reported as an error"

      -- The durable scheduler relaunches it; each relaunch that is empty again counts.
      let launches ← IO.mkRef (0 : Nat)
      let prompts ← IO.mkRef (#[] : Array String)
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt _ claim => do
        launches.modify (· + 1)
        prompts.modify (·.push prompt)
        relaunchHostFixture db mr.id claim.generation (some claim)
        return true
      let tick := fun (now : UInt64) =>
        discard <| tickContinuationScheduler store none none none sup none root (some launch) (some now)
      -- A committed Stop between turns revokes the otherwise due Goal intent.
      newMission "m-goal" "[]"
      discard <| execParamQuery db
        "UPDATE missions SET backend='opencode',goal_mode=1,goal_objective='Ship it',placement_job_id='job-goal',terminal_reason='remote_node_job' WHERE id='m-goal';" #[]
      let settled ← settleRemoteGoal store "m-goal" "job-goal" "Ship it" "One step done" 1 3 true true
      check (match settled with | .ok (some ("awaiting_user", "remote_goal_continuation", 1)) => true | _ => false)
        "an unfinished Goal arms a durable continuation"
      let replay ← settleRemoteGoal store "m-goal" "job-goal" "Ship it" "One step done" 1 4 true true
      check (match replay with | .ok none => true | _ => false) "repeat settlement does not arm again"
      let stopped ← hostedStop store "m-goal" "2026-11-19T00:00:00Z" "remote_goal_stopped"
      check stopped.isOk "Goal can stop between turns"
      let late ← settleRemoteGoal store "m-goal" "job-goal" "Ship it" "<!-- GOAL_COMPLETE -->" 1 5 true true
      check (match late with | .ok none => true | _ => false) "late success cannot undo Stop"
      discard <| tickContinuationScheduler store none none none sup none root (some launch) (some 10)
      check ((← launches.get) == 0 && (← retries "m-goal") == "remote_goal/4" && (← statusOf "m-goal") == "interrupted")
        "no automatic continuation dispatches after Stop"
      newMission "m-goal-dispatch" "[\"remote-node:mockgoal\"]"
      discard <| execParamQuery db
        ("UPDATE missions SET backend='codex',goal_mode=1,goal_objective='Ship it',session_id='019ad719-730d-7777-9221-e0eabcd44611'," ++
         "placement_job_id='first-goal-job',terminal_reason='remote_node_job' WHERE id='m-goal-dispatch';") #[]
      let .ok (some _) ← settleRemoteGoal store "m-goal-dispatch" "first-goal-job" "Ship it" "Still working" 1 20 true true
        | throw (IO.userError "Goal dispatch fixture did not arm")
      discard <| execParamQuery db "UPDATE mission_continuations SET phase=2 WHERE mission_id='m-goal-dispatch';" #[]
      let .ok (fd, port) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 8
        | throw (IO.userError "Goal mock node listen failed")
      setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
      setenvVar "SANDBOXED_REMOTE_NODES" s!"mockgoal=http://127.0.0.1:{port}|TURN_OUTCOME_MOCK_TOK"
      setenvVar "TURN_OUTCOME_MOCK_TOK" "goal-mock-token"
      setenvVar "SANDBOXED_PUBLIC_URL" "http://127.0.0.1:3000"
      let .ok (checksFd, checksPort) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 8
        | throw (IO.userError "Goal checks mock node listen failed")
      try
         let .ok _ ← execParamQuery db
           "INSERT INTO users(id,username,password_hash,role) VALUES('goal-test-admin','goal-test-admin','synthetic-hash','admin');" #[]
           | throw (IO.userError "Goal admission fixture user")
         let jwt := mintSessionTokenV2 cfg.jwtSecret "goal-test-admin" "goal-test-admin" 1 3600
         let send := fun (path body : String) => do
           let request := s!"POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {jwt}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
           let .ok req := LeanSys.Http.parseRequest request.toUTF8 none | throw (IO.userError "Goal fixture REST request")
           let .ok response ← dispatchCoreRequest { app with remoteSup? := some sup } req 24
             | throw (IO.userError "Goal fixture REST dispatch")
           return response
         let rejected ← send "/api/control/missions" "{\"id\":\"unsupported-goal\",\"backend\":\"vibe\",\"remote_node_id\":\"mockgoal\",\"prompt\":\"/goal Ship it\"}"
         check (rejected.status == 400 && ((String.fromUTF8? rejected.body).getD "").contains "remote_goal_unsupported" &&
           (← statusOf "unsupported-goal").isEmpty) "Core rejects unsupported direct Goal creation before inserting a mission"
         newMission "m-nongoal-remote" "[\"remote-node:mockgoal\"]"
         discard <| execParamQuery db "UPDATE missions SET backend='vibe',owner_user_id='goal-test-admin' WHERE id='m-nongoal-remote';" #[]
         let eventCount ← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-nongoal-remote';" #[]
         let rejected ← send "/api/control/message" "{\"mission_id\":\"m-nongoal-remote\",\"content\":\"/goal Ship it\"}"
         let rejection := (String.fromUTF8? rejected.body).getD ""
         check (rejected.status == 400 && rejection.contains "remote_goal_unsupported" &&
           (← cellOf db "SELECT COUNT(*) FROM remote_message_queue WHERE mission_id='m-nongoal-remote';" #[]) == "0" &&
           (← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-nongoal-remote';" #[]) == eventCount)
           s!"Core rejects an unsupported remote Goal follow-up before appending or queueing (got {rejected.status}: {rejection})"
         let .ok (followupFd, followupPort) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 8
           | throw (IO.userError "Goal followup mock node listen failed")
         try
           newMission "m-goal-followup" "[\"remote-node:mockgoalfollowup\"]"
           discard <| execParamQuery db
             ("UPDATE missions SET backend='antigravity',status='awaiting_user',terminal_reason='remote_goal_complete'," ++
              "goal_mode=1,goal_objective='Old goal',owner_user_id='goal-test-admin' WHERE id='m-goal-followup';") #[]
           discard <| execParamQuery db
             ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
              "VALUES('old-goal-cont','m-goal-followup',1,1,999999,'time','remote_goal','Old','req-old','','remote-goal','','',1,'2026-11-19T00:00:00Z','2026-11-19T00:00:00Z');") #[]
           let emptyGoalFollowup ← send "/api/control/message" "{\"mission_id\":\"m-goal-followup\",\"content\":\"/goal   \"}"
           check (emptyGoalFollowup.status == 400) "Core rejects empty /goal follow-up"
           setenvVar "SANDBOXED_REMOTE_NODES" s!"mockgoal=http://127.0.0.1:{port}|TURN_OUTCOME_MOCK_TOK,mockgoalfollowup=http://127.0.0.1:{followupPort}|TURN_OUTCOME_MOCK_TOK"
           let replacing ← IO.asTask (send "/api/control/message" "{\"mission_id\":\"m-goal-followup\",\"content\":\"/goal New objective\"}")
           withMockNodeRequest followupFd fun conn req => do
             let bodyStr := (String.fromUTF8? req.bodySlice.toByteArray).getD ""
             check (req.method == "POST" && req.path == "/jobs" && bodyStr.contains "New objective" && bodyStr.contains "GOAL_COMPLETE")
               "remote /goal follow-up dispatches wrapped objective"
             mockNodeReply conn "200 OK" "{\"accepted\":true}"
           let replaced ← IO.ofExcept replacing.get
           check (replaced.status == 200 &&
             (← cellOf db "SELECT goal_mode || ':' || goal_objective FROM missions WHERE id='m-goal-followup';" #[]) == "1:New objective" &&
             (← cellOf db "SELECT source || ':' || phase || ':' || error FROM mission_continuations WHERE id='old-goal-cont';" #[]) == "remote-goal-replaced:4:goal_replaced")
             "remote /goal follow-up activates/replaces the goal and retires prior continuations"
         finally
           discard <| LeanSys.Posix.closeFd followupFd
           setenvVar "SANDBOXED_REMOTE_NODES" s!"mockgoal=http://127.0.0.1:{port}|TURN_OUTCOME_MOCK_TOK"
         -- Start the blocking peer only when its client runs. An earlier accept
         -- can occupy the sole Lean worker needed by the unrelated follow-up test.
         let accepted ← IO.asTask (prio := .dedicated) do
           withMockNodeRequest fd fun conn req => do
             mockNodeReply conn "200 OK" "{\"accepted\":true}"
             check (req.method == "POST" && req.path == "/jobs" &&
               ((String.fromUTF8? req.bodySlice.toByteArray).getD "").contains "resume '019ad719-730d-7777-9221-e0eabcd44611' -")
               "Goal scheduler submits a resume of the existing Codex session"
         let fired ← tickContinuationScheduler store none none none sup none root (some launch) (some 22)
         IO.ofExcept accepted.get
         check (fired == 1 && (← launches.get) == 0 &&
           (← statusOf "m-goal-dispatch") == "active") "Goal scheduler recovers a claimed intent in the same Codex thread"
         let replayed ← tickContinuationScheduler store none none none sup none root (some launch) (some 22)
         check (replayed == 0) "a recovered claim is not dispatched twice"
         let jobId ← cellOf db "SELECT placement_job_id FROM missions WHERE id='m-goal-dispatch';"
         let gen ← cellOf db "SELECT run_generation FROM missions WHERE id='m-goal-dispatch';"
         let completed ← settleRemoteGoal store "m-goal-dispatch" jobId "Ship it" "Done\n<!-- GOAL_COMPLETE -->" (gen.toNat?.getD 0).toUInt64 23 true true
         check (match completed with | .ok (some ("completed", "remote_goal_complete", _)) => true | _ => false)
           "only the current Goal job can settle completion"
         setenvVar "SANDBOXED_REMOTE_NODES" s!"mockgoalchecks=http://127.0.0.1:{checksPort}|TURN_OUTCOME_MOCK_TOK"
         -- A normal turn after a completed Goal must not arm its old objective.
         -- The live poller retires both the remote job and the run before settleRemoteGoal.
         discard <| execParamQuery db
           "UPDATE remote_node_jobs SET state='succeeded' WHERE mission_id='m-goal-dispatch';" #[]
         discard <| execParamQuery db
           "UPDATE mission_runs SET execution_state='terminal' WHERE mission_id='m-goal-dispatch';" #[]
         let followSup ← newRemoteJobSupervisor "goal-follow-up-fixture"
         let standard ← IO.asTask do
           submitRemoteMissionTurn store none none none followSup root {
             missionId := "m-goal-dispatch", targetNodeId := "mockgoalchecks", backend := "codex",
             prompt := "Add seven", resumeSessionId? := some "019ad719-730d-7777-9221-e0eabcd44611"
           } 24
         withMockNodeRequest checksFd fun conn req => do
           check (req.method == "POST" && req.path == "/jobs") "standard follow-up dispatched"
           let .ok body := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "standard follow-up body")
           -- This test exercises settlement itself after the transaction commits.
           followSup.mu.atomically do modify (·.push ((body.fieldStr? "job_id").getD ""))
           mockNodeReply conn "200 OK" "{\"accepted\":true}"
         let .ok standardJob ← IO.ofExcept standard.get | throw (IO.userError "standard follow-up refused")
         let newGen ← cellOf db "SELECT run_generation FROM missions WHERE id='m-goal-dispatch';"
         let staleObjective ← settleRemoteGoal store "m-goal-dispatch" standardJob "Ship it" "26"
           (newGen.toNat?.getD 0).toUInt64 25 true true
         check ((match staleObjective with | .ok none => true | _ => false) &&
             (← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-goal-dispatch' AND phase=1;") == "0")
           "standard follow-up after Goal completion cannot rearm the settled objective"
         for (replaced, stopped) in #[(false,false), (true,false), (false,true), (true,true)] do
           let mid := s!"m-terminal-goal-followup-{replaced}-{stopped}"
           newMission mid "[\"remote-node:mockgoalchecks\"]"
           verifyTerminalGoalFollowupRecovery store checksFd root mid replaced stopped
         verifyFullAccessLaunches store checksFd root newMission
         newMission "m-explicit-goal-resume" "[\"remote-node:mockgoalchecks\"]"
         verifyRemoteGoalResume store "m-explicit-goal-resume"
         newMission "m-usage-restart" "[\"remote-node:mockgoalchecks\"]"
         verifyUsagePollerRestart store checksFd root
         newMission "m-codex-goal-echo" "[\"remote-node:mockgoalchecks\"]"
         verifyCodexGoalEcho store sup checksFd root "m-codex-goal-echo"
         verifyCodexGoalEchoBoundaries store "m-codex-goal-echo"
         for (mid, reattach) in #[("m-pi-length", false), ("m-pi-length-restart", true)] do
           newMission mid "[\"remote-node:mockgoalchecks\"]"
           verifyPiOutputLimit store sup checksFd root mid reattach
         for (mid, valid) in #[("m-answer-restart", true), ("m-answer-foreign", false)] do
           newMission mid "[\"remote-node:mockgoalchecks\"]"
           verifyRemoteAnswerRestart store sup checksFd root mid valid
         for (mid, capped) in #[("m-goal-log-failed", false), ("m-goal-log-capped", true)] do
           newMission mid "[\"remote-node:mockgoalchecks\"]"
           verifyIncompleteGoalDrain store sup checksFd root mid capped
         newMission "m-log-grow-past-stat" "[\"remote-node:mockgoalchecks\"]"
         verifyRemoteLogGrowPastStatRecovery store sup checksFd root "m-log-grow-past-stat"
         let createBody := "{\"id\":\"m-initial-goal-stop\",\"backend\":\"opencode\",\"remote_node_id\":\"mockgoalchecks\",\"prompt\":\"/goal Ship it\"}"
         let creating ← IO.asTask (send "/api/control/missions" createBody)
         let postedJob ← IO.mkRef ""
         withMockNodeRequest checksFd fun conn req => do
           let .ok jv := OrbBin.Json.parseBytes req.bodySlice.toByteArray | throw (IO.userError "Goal launch fixture body")
           let jid := (jv.fieldStr? "job_id").getD ""
           check (req.method == "POST" && req.path == "/jobs" && !jid.isEmpty) "initial Goal POST received"
           postedJob.set jid
           -- The synchronous boot fence has already run. A late background startup scan
           -- can overlap this live request, but must not probe or demote its intent.
           let startupAttached ← reconcileUncertainRemoteSubmissions store none none none sup root
           check (startupAttached == 0 && (← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[jid]) == "submitting")
             "background startup scan leaves a live Goal POST owned by its submitter"
           let stopped ← send "/api/control/missions/m-initial-goal-stop/stop" "{}"
           check (stopped.status == 200) "Stop commits while initial remote POST is in flight"
           mockNodeReply conn "200 OK" "{\"accepted\":true}"
         withMockNodeRequest checksFd fun conn req => do
           check (req.method == "POST" && req.path == s!"/jobs/{← postedJob.get}/cancel") "late initial acceptance cancels the same job"
           mockNodeReply conn "200 OK" (renderCompact (.obj #[("job_id", .str (← postedJob.get)), ("state", .str "cancelled")]))
         let created ← IO.ofExcept creating.get
         check (created.status == 201 && ((String.fromUTF8? created.body).getD "").contains "interrupted" &&
           (← cellOf db "SELECT status || ':' || terminal_reason FROM missions WHERE id='m-initial-goal-stop';" #[]) == "interrupted:remote_goal_stopped" &&
           (← cellOf db "SELECT COUNT(*) FROM mission_runs WHERE mission_id='m-initial-goal-stop';" #[]) == "0")
           "late initial acceptance cannot undo Stop or erase the mission"
         newMission "m-btw-disk" "[\"remote-node:mockgoalchecks\"]"
         -- The side route requires ownership even for the fixture admin.
         let .ok _ ← execParamQuery db
           "UPDATE missions SET owner_user_id='goal-test-admin' WHERE id='m-btw-disk';" #[]
           | throw (IO.userError "side question fixture owner")
         let diskBody := "{\"id\":\"m-btw-disk-child\",\"backend\":\"pi\",\"side_context_mode\":\"incremental\",\"side_question\":\"Progress?\",\"idempotency_key\":\"btw-disk-key\"}"
         -- Manual Retry must be able to submit the same key after cleanup.
         for _ in [:2] do
           let asking ← IO.asTask do
             let response ← send "/api/control/missions/m-btw-disk/btw/agent" diskBody
             if response.status != 422 then
               IO.eprintln s!"Unexpected disk refusal status {response.status}"
             return response
           withMockNodeRequest checksFd fun conn req => do
             check (req.method == "POST" && req.path == "/jobs") "side question reaches the parent node"
             mockNodeReply conn "422 Unprocessable Entity" "insufficient free disk space below min_free_disk_bytes floor"
           let response ← IO.ofExcept asking.get
           let body := (String.fromUTF8? response.body).getD ""
           check (response.status == 422 && body.contains "remote_disk_floor" && body.contains "Free up space" &&
             (← cellOf db "SELECT COUNT(*) FROM missions WHERE id='m-btw-disk-child';" #[]) == "0")
             "disk refusal preserves the cause and removes the unstarted side mission"
         -- Production order of 30 Nov 2026: a launch is refused after its mission row was written
         -- and its first event streamed, and the transport repeats the request with the same key.
         let unbornNotices ← IO.mkRef (#[] : Array String)
         let stopUnbornNotices ← registerMissionEventListener store fun mid _ evType payload _ => do
           if mid == "m-unborn-refused" then unbornNotices.modify (·.push s!"{evType}:{payload}")
         let unbornBody := "{\"id\":\"m-unborn-refused\",\"backend\":\"opencode\",\"remote_node_id\":\"mockgoalchecks\",\"prompt\":\"hi\",\"idempotency_key\":\"unborn-key-1\"}"
         let unbornCount := cellOf db "SELECT (SELECT COUNT(*) FROM missions WHERE id='m-unborn-refused') + (SELECT COUNT(*) FROM mission_events WHERE mission_id='m-unborn-refused');" #[]
         let refusing ← IO.asTask (send "/api/control/missions" unbornBody)
         withMockNodeRequest checksFd fun conn req => do
           check (req.method == "POST" && req.path == "/jobs") "the refused launch reached the node"
           mockNodeReply conn "400 Bad Request" "{\"error\":\"refused\"}"
         let refused ← IO.ofExcept refusing.get
         let refusedBody := (String.fromUTF8? refused.body).getD ""
         let leftAfterRefusal ← unbornCount
         check (refused.status == 502 && refusedBody.contains "remote_node_rejected_400" && leftAfterRefusal == "0")
           s!"a refused launch leaves no mission or event behind, got {refused.status} {refusedBody}"
         -- The node is not asked again: an unanswered second POST would be kept as uncertain.
         let repeated ← send "/api/control/missions" unbornBody
         let leftAfterRepeat ← unbornCount
         check (repeated.status == refused.status && (String.fromUTF8? repeated.body).getD "" == refusedBody &&
           leftAfterRepeat == "0") "a repeat of the refused request gets the same answer and creates nothing"
         let isRemoval := fun (n : String) => n.startsWith "__presentation__:" && n.contains "\"kind\":\"mission_deleted\""
         for _ in [:100] do
           if (← unbornNotices.get).any isRemoval then break
           IO.sleep 20
         stopUnbornNotices
         let unbornSeen ← unbornNotices.get
         check (unbornSeen.any (·.startsWith "user_message:") && unbornSeen.any isRemoval &&
           (unbornSeen[0]?.map isRemoval) == some false &&
           (unbornSeen.filter isRemoval).all (·.contains "\"owner_uid\":\"goal-test-admin\""))
           s!"clients that saw the unborn mission are told it is gone, got {unbornSeen}"
          let .ok (wakeFd, wakePort) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 8
            | throw (IO.userError "remote wake-up mock node listen failed")
          try
            setenvVar "SANDBOXED_REMOTE_NODES" s!"mockwakeup=http://127.0.0.1:{wakePort}|TURN_OUTCOME_MOCK_TOK"
            -- Run non-poller cases before the found case, which starts a background poller on this listener.
            let .ok stopStore ← openCoreStore s!"{root}/m-remote-wakeup-503-stop" | throw (IO.userError "remote 503 fixture store")
            try
              let .ok _ ← execParamQuery stopStore.missionsDb
                ("INSERT INTO missions(id,title,status,backend,placement_kind,tags,created_at,updated_at) " ++
                 "VALUES('m-remote-wakeup-503-stop','turn','awaiting_user','opencode','managed','[\"remote-node:mockwakeup\"]','t0','t0');") #[]
                | throw (IO.userError "remote 503 fixture mission")
              verifyRemoteWakeupHttp503AndStopFence stopStore sup wakeFd root "m-remote-wakeup-503-stop"
              let .ok _ ← execParamQuery stopStore.missionsDb
                ("INSERT INTO missions(id,title,status,backend,placement_kind,tags,created_at,updated_at) " ++
                 "VALUES('m-remote-wakeup-direct-stop','turn','awaiting_user','opencode','managed','[\"remote-node:mockwakeup\"]','t0','t0');") #[]
                | throw (IO.userError "remote direct-stop fixture mission")
              verifyRemoteWakeupDirectStopAndStartupFence stopStore sup wakeFd root "m-remote-wakeup-direct-stop"
              verifyMissingPlanReceipt stopStore sup wakeFd root false
              verifyMissingPlanReceipt stopStore sup wakeFd root true
            finally
              closeCoreStore stopStore
            for (mid, found) in #[("m-remote-wakeup-missing", false), ("m-remote-wakeup-found", true)] do
              let .ok wakeStore ← openCoreStore s!"{root}/{mid}" | throw (IO.userError "remote wake-up fixture store")
              try
                let .ok _ ← execParamQuery wakeStore.missionsDb
                  ("INSERT INTO missions(id,title,status,backend,placement_kind,tags,created_at,updated_at) " ++
                   "VALUES(?1,'turn','awaiting_user','opencode','managed','[\"remote-node:mockwakeup\"]','t0','t0');") #[mid]
                  | throw (IO.userError "remote wake-up fixture mission")
                verifyRemoteWakeupRecovery wakeStore sup wakeFd root mid found
              finally
                closeCoreStore wakeStore
          finally
            discard <| LeanSys.Posix.closeFd wakeFd
            setenvVar "SANDBOXED_REMOTE_NODES" s!"mockgoalchecks=http://127.0.0.1:{checksPort}|TURN_OUTCOME_MOCK_TOK"
          -- The attach case starts a poller, so run it last on this listener.
         for (mid, stop) in #[("m-goal-startup-stop", true), ("m-goal-startup-attach", false)] do
           newMission mid "[\"remote-node:mockgoalchecks\"]"
           verifyGoalStartupRetry store sup checksFd root mid stop
      finally
        discard <| LeanSys.Posix.closeFd fd
        discard <| LeanSys.Posix.closeFd checksFd
        unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
        unsetenvVar "SANDBOXED_REMOTE_NODES"
        unsetenvVar "TURN_OUTCOME_MOCK_TOK"
        unsetenvVar "SANDBOXED_PUBLIC_URL"
      tick 4000000000
      check ((← launches.get) == 1 && (← statusOf "m-empty") == "active") "the retry relaunches the turn"
      -- The retry is a NEW user turn for every backend: the conversation the harness
      -- resumes never ends on the empty assistant message (vendors reject that).
      check ((← prompts.get).all (fun p => (p.splitOn "ended without any output").length == 2))
        s!"the retry delivers a continuation prompt: {← prompts.get}"
      check ((← cellOf db "SELECT event_type || ':' || (instr(payload,'ended without any output')>0) FROM mission_events WHERE mission_id='m-empty' ORDER BY id DESC LIMIT 1;") == "user_message:1")
        "the retry is recorded as a user message after the empty turn"
      finishEmpty "m-empty"
      check ((← retries "m-empty") == "empty_turn_retry:1/4,empty_turn_retry:2/1") s!"second empty turn, got '{← retries "m-empty"}'"
      tick 4000000100
      finishEmpty "m-empty"
      check ((← launches.get) == 2 && (← statusOf "m-empty") == "failed")
        s!"after the bounded retries the mission is failed, got {← statusOf "m-empty"}"
      check ((← retries "m-empty") == "empty_turn_retry:1/4,empty_turn_retry:2/4") "no third retry is armed"
      tick 4000000200
      check ((← launches.get) == 2) "a failed mission is not relaunched"

      -- A new instruction from the user starts a fresh count.
      relaunchHostFixture db "m-empty" 3
      discard <| appendMissionEvent store "m-empty" "user_message" "{\"content\":\"try again\"}" "t1"
      finishEmpty "m-empty"
      check ((← statusOf "m-empty") == "awaiting_user" && ((← retries "m-empty").splitOn "empty_turn_retry:1/1").length == 2)
        "a new user message resets the retry count"
      discard <| execParamQuery db "UPDATE mission_continuations SET phase=4 WHERE mission_id='m-empty' AND phase=1;" #[]

      -- A turn that only called tools did work: not empty.
      newMission "m-tools" "[]"
      reserveHostFixture db "m-tools"
      discard <| appendMissionEvent store "m-tools" "tool_call" "{\"tool_name\":\"Bash\"}" "t0"
      finishEmpty "m-tools"
      check ((← statusOf "m-tools") == "awaiting_user" && (← retries "m-tools").isEmpty && (← emptyErrors "m-tools") == "0")
        "a tool-only turn is not an empty turn"

      -- A side question is answered once: empty means failed, never completed.
      newMission "m-side" "[\"side-question\"]"
      reserveHostFixture db "m-side"
      finishEmpty "m-side"
      check ((← statusOf "m-side") == "failed" && (← retries "m-side").isEmpty) s!"empty side question, got {← statusOf "m-side"}"

      -- R28: Transient turn failure recovery (`stream_incomplete` and `idle_timeout`).
      -- (1) Forced stream cut recovers once and completes on the next turn.
      let finishStreamCut := fun (mid errMsg : String) => do
        let some mr ← getMission? store mid | throw (IO.userError "missing host fixture")
        (buildCoreHarnessCallbacks app mid (some mr.runGeneration)).onTurnFinished
          { runId := "r-cut", generation := mr.runGeneration, harness := "opencode", cwd := root, done := true,
            exitCode? := some 1, error? := some errMsg }
      let finishSuccessWithText := fun (mid txt : String) => do
        let some mr ← getMission? store mid | throw (IO.userError "missing host fixture")
        (buildCoreHarnessCallbacks app mid (some mr.runGeneration)).onTurnFinished
          { runId := "r-ok", generation := mr.runGeneration, harness := "opencode", cwd := root, text := txt, done := true,
            exitCode? := some 0 }
      let recoveredEvents := fun (mid : String) =>
        cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='recovered';" #[mid]
      let termReasonOf := fun (mid : String) =>
        cellOf db "SELECT COALESCE(terminal_reason,'') FROM missions WHERE id=?1;" #[mid]

      newMission "m-r28-recover" "[]"
      reserveHostFixture db "m-r28-recover"
      finishStreamCut "m-r28-recover" "JSON parsing failed: [DONE]data: {\"error\":{\"message\":\"upstream stream ended without a finish_reason\",\"code\":\"stream_incomplete\"}}"
      check ((← statusOf "m-r28-recover") == "awaiting_user")
        s!"r28 first stream cut parks mission in awaiting_user for retry, got '{← statusOf "m-r28-recover"}'"
      check ((← retries "m-r28-recover") == "transient_turn_retry:1:stream_incomplete/1")
        s!"r28 first stream cut arms transient_turn_retry:1:stream_incomplete, got '{← retries "m-r28-recover"}'"
      check ((← recoveredEvents "m-r28-recover") == "1")
        s!"r28 first stream cut emits a visible recovered event, got '{← recoveredEvents "m-r28-recover"}'"
      let prevLaunches ← launches.get
      let dueEp1 := ((← cellOf db "SELECT COALESCE(due_epoch,0) FROM mission_continuations WHERE mission_id='m-r28-recover' ORDER BY rowid DESC LIMIT 1;").toNat?).getD 0
      tick (dueEp1.toUInt64 + 10)
      check ((← launches.get) == prevLaunches + 1 && (← statusOf "m-r28-recover") == "active")
        "r28 due continuation relaunches the cut turn on the same mission"
      finishSuccessWithText "m-r28-recover" "Completed after transient stream cut recovery."
      check ((← statusOf "m-r28-recover") == "awaiting_user" && (← retries "m-r28-recover") == "transient_turn_retry:1:stream_incomplete/4")
        s!"r28 recovered turn finishes cleanly after 1 retry, status='{← statusOf "m-r28-recover"}', retries='{← retries "m-r28-recover"}'"

      -- (2) Third consecutive cut (`stream_incomplete` / `idle_timeout`) ends `failed` with the reason.
      newMission "m-r28-three-cuts" "[]"
      reserveHostFixture db "m-r28-three-cuts"
      finishStreamCut "m-r28-three-cuts" "[orb:stream_incomplete] stream_incomplete: upstream stream ended without a finish_reason"
      check ((← retries "m-r28-three-cuts") == "transient_turn_retry:1:stream_incomplete/1" && (← recoveredEvents "m-r28-three-cuts") == "1")
        "r28 cut #1 arms retry 1 and emits recovered #1"
      let dueEpCut1 := ((← cellOf db "SELECT COALESCE(due_epoch,0) FROM mission_continuations WHERE mission_id='m-r28-three-cuts' ORDER BY rowid DESC LIMIT 1;").toNat?).getD 0
      tick (dueEpCut1.toUInt64 + 10)
      finishStreamCut "m-r28-three-cuts" "[orb:upstream_idle_timeout] upstream_idle_timeout: stream stalled"
      check ((← retries "m-r28-three-cuts") == "transient_turn_retry:1:stream_incomplete/4,transient_turn_retry:2:idle_timeout/1" &&
             (← recoveredEvents "m-r28-three-cuts") == "2" && (← statusOf "m-r28-three-cuts") == "awaiting_user")
        s!"r28 cut #2 arms retry 2 and emits recovered #2, got retries='{← retries "m-r28-three-cuts"}'"
      let dueEpCut2 := ((← cellOf db "SELECT COALESCE(due_epoch,0) FROM mission_continuations WHERE mission_id='m-r28-three-cuts' ORDER BY rowid DESC LIMIT 1;").toNat?).getD 0
      tick (dueEpCut2.toUInt64 + 10)
      let launchesBeforeThirdCut ← launches.get
      finishStreamCut "m-r28-three-cuts" "[orb:stream_incomplete] stream_incomplete: upstream stream ended without a finish_reason"
      check ((← statusOf "m-r28-three-cuts") == "failed" && (← termReasonOf "m-r28-three-cuts") == "stream_incomplete")
        s!"r28 third consecutive cut ends failed with reason stream_incomplete, got status='{← statusOf "m-r28-three-cuts"}' reason='{← termReasonOf "m-r28-three-cuts"}'"
      check ((← retries "m-r28-three-cuts") == "transient_turn_retry:1:stream_incomplete/4,transient_turn_retry:2:idle_timeout/4" &&
             (← recoveredEvents "m-r28-three-cuts") == "2")
        "r28 third consecutive cut does not arm a third retry or emit a third recovered event"
      tick (dueEpCut2.toUInt64 + 100)
      check ((← launches.get) == launchesBeforeThirdCut) "r28 failed mission after 3rd cut is not relaunched"

      -- A first turn with nowhere to run is refused; nothing is left `active`.
      let claims : McpSessionClaims := { sessionId := "turn-outcome", missionId := "m-tools", role := "coordinator", expiresAt := 4100000000 }
      r24_concurrent_same_key_mutates_once store root claims
      r24_receipt_insert_failure_blocks_mutation store root claims
      r24_same_key_retry_returns_stored_receipt store root claims
      r24_invalid_send_settles store root claims
      r24_note_write_failure_is_not_success store root claims
      r24_settlement_write_failure store root claims
      r24_exception_and_restart store claims
      r24_failed_remote_cancel_survives_ledger_rewrite store root claims
      r24_cancel_write_failure store root claims
      r24_startup_fences_spawn_only store
      let reply ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "start_mission" (.obj #[("title", .str "ghost"), ("prompt", .str "work that can never start")]) 4000000000
      check ((reply.splitOn "no_execution_placement").length > 1) s!"an undispatchable start is refused: {reply}"
      check ((← cellOf db "SELECT COUNT(*) FROM missions WHERE title='ghost';") == "0") "no ghost mission is left behind"
      let refusedArgs := JVal.obj #[("title", .str "ghost"), ("prompt", .str "cannot start"),
        ("idempotency_key", .str "refused-start")]
      let refusedRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims
        "start_mission" refusedArgs 4000000000
      let refusedReplay ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims
        "start_mission" refusedArgs 4000000001
      let refused := (OrbBin.Json.parse refusedRaw).toOption.getD .null |>.fieldOrNull "result"
      check (refusedRaw == refusedReplay && verifyReceiptWord refused == 16777474 &&
        refused.fieldStr? "code" == some "no_execution_placement") "refused start replays the same settled refusal"
      check ((← cellOf db "SELECT COUNT(*) FROM missions WHERE title='ghost';") == "0") "refused replay leaves no ghost"

      -- Receipts name the model asked for and the model the turn is launched with;
      -- afterwards the mission reports which model and provider actually answered.
      let receipt ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "start_mission" (.obj #[("title", .str "receipt"), ("backend", .str "opencode"), ("idempotency_key", .str "start-receipt-1")]) 4000000000
      let receiptReplay ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "start_mission" (.obj #[("title", .str "receipt"), ("backend", .str "opencode"), ("idempotency_key", .str "start-receipt-1")]) 4000000000
      -- Tool results may carry their JSON as an escaped string: compare without the escapes.
      let flat := fun (raw : String) => raw.replace "\\" ""
      check (((flat receipt).splitOn "\"effective_model\":\"builtin/smart\"").length >= 2)
        s!"an opencode start with no model reports the chain it will use: {receipt}"
      check (((flat receipt).splitOn "\"requested_model\":null").length >= 2) "no model was requested"
      -- Settled mutating receipts (`start_mission`, `resume_mission`, `cancel_mission`) must carry `status:"completed"` + `result`
      -- (including on idempotent retry and `get_action`) so `verifyMcpActionOutcome` reports `65793` (`action_outcome:"accepted"`,
      -- `receipt_settled:true`, `durable_success:true`, `may_retry_fresh_key:false`) rather than `action_outcome:"rejected"`.
      for (label, raw) in #[("start_mission", receipt), ("start_mission replay", receiptReplay)] do
        let .ok env := OrbBin.Json.parse raw | throw (IO.userError s!"{label} invalid JSON: {raw}")
        let res := env.fieldOrNull "result"
        check (verifyReceiptWord res == 65793 &&
               res.fieldStr? "status" == some "completed" &&
               res.fieldStr? "state" == some "succeeded" &&
               res.fieldStr? "accepted" == some "yes" &&
               (res.fieldOrNull "result").fieldStr? "effective_model" == some "builtin/smart")
          s!"{label} receipt must normalize to accepted (65793) with durable_success=true: {raw}"
      let startedMid := (((OrbBin.Json.parse receipt).toOption.getD .null).fieldOrNull "result").fieldStr? "mission_id" |>.getD ""
      let startActId := (((OrbBin.Json.parse receipt).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
      check (!startedMid.isEmpty && receipt == receiptReplay &&
        (← cellOf db "SELECT COUNT(*) FROM missions WHERE title='receipt';") == "1")
        "start replay preserves exact receipt and creates exactly one mission"
      let startGetActRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_action" (.obj #[("action_id", .str startActId)]) 4000000000
      let startGetRes := (((OrbBin.Json.parse startGetActRaw).toOption.getD .null).fieldOrNull "result")
      check (verifyReceiptWord startGetRes == 65793 &&
             (startGetRes.fieldOrNull "result").fieldStr? "mission_id" == some startedMid)
        s!"get_action on start_mission must normalize to accepted (65793): {startGetActRaw}"
      let cancelRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "cancel_mission" (.obj #[("mission_id", .str startedMid), ("idempotency_key", .str "cancel-receipt-1")]) 4000000000
      let cancelReplayRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "cancel_mission" (.obj #[("mission_id", .str startedMid), ("idempotency_key", .str "cancel-receipt-1")]) 4000000000
      r24_cancel_without_remote_job_is_success ((OrbBin.Json.parse cancelRaw).toOption.getD .null |>.fieldOrNull "result")
      for (label, raw) in #[("cancel_mission", cancelRaw), ("cancel_mission replay", cancelReplayRaw)] do
        let .ok env := OrbBin.Json.parse raw | throw (IO.userError s!"{label} invalid JSON: {raw}")
        let res := env.fieldOrNull "result"
        check (verifyReceiptWord res == 65793 &&
               res.fieldStr? "status" == some "completed" &&
               res.fieldStr? "state" == some "succeeded" &&
               (res.fieldOrNull "result").fieldStr? "mission_id" == some startedMid &&
               (res.fieldOrNull "result").fieldStr? "status" == some "cancelled")
          s!"{label} receipt must normalize to accepted (65793) with cancelled result: {raw}"
      let adoptRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "adopt_mission" (.obj #[("mission_id", .str startedMid), ("idempotency_key", .str "adopt-receipt-1")]) 4000000000
      let adoptRes := (((OrbBin.Json.parse adoptRaw).toOption.getD .null).fieldOrNull "result")
      check (verifyReceiptWord adoptRes == 65793 &&
             (adoptRes.fieldOrNull "result").fieldStr? "status" == some "awaiting_user")
        s!"adopt_mission receipt must normalize to accepted (65793): {adoptRaw}"
      -- Unplaced `resume_mission` fails closed with `accepted:"no"` -> `16777474` (`action_outcome:"rejected"`, `durable_success:false`, `may_retry_fresh_key:true`)
      let resumeFailRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "resume_mission" (.obj #[("mission_id", .str startedMid), ("idempotency_key", .str "resume-fail-1")]) 4000000000
      let resumeFailRes := ((OrbBin.Json.parse resumeFailRaw).toOption.getD .null).fieldOrNull "result"
      let resumeFailReplay ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims
        "resume_mission" (.obj #[("mission_id", .str startedMid), ("idempotency_key", .str "resume-fail-1")]) 4000000001
      check (verifyReceiptWord resumeFailRes == 16777474 &&
        resumeFailRes.fieldStr? "accepted" == some "no" &&
        resumeFailRes.fieldStr? "code" == some "no_execution_placement" &&
        resumeFailRaw == resumeFailReplay)
        s!"failed resume_mission must normalize to rejected (16777474): {resumeFailRaw}"
      -- Placed `resume_mission` on a loopback node settles with `65793` (`action_outcome:"accepted"`, `result.status:"active"`) and replays idempotently
      let (nodeListenFd, nodePort) ← match ← LeanSys.Posix.tcpListen "127.0.0.1" 0 8 with
        | .ok p => pure p
        | .error e => throw (IO.userError s!"resume mock node listen failed: {e}")
      let nodeTask ← IO.asTask do
        match ← LeanSys.Posix.tcpAcceptPoll nodeListenFd 5000 with
        | .error _ => pure false
        | .ok cfd =>
          let _ ← LeanSys.Posix.readStreamChunk cfd 8192
          let body := "{\"accepted\":true,\"job_id\":\"j-res-1\"}"
          let resp := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}"
          let _ ← LeanSys.Posix.writeAll cfd resp.toUTF8
          let _ ← LeanSys.Posix.closeFd cfd
          pure true
      OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
      OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES" s!"mockres=http://127.0.0.1:{nodePort}|TURN_OUTCOME_MOCK_TOK"
      OrbBin.PosixExt.setenvVar "TURN_OUTCOME_MOCK_TOK" "secret-mock-tok"
      OrbBin.PosixExt.setenvVar "SANDBOXED_PUBLIC_URL" "http://127.0.0.1:3000"
      discard <| execParamQuery db "UPDATE missions SET tags='[\"remote-node:mockres\"]' WHERE id=?1;" #[startedMid]
      let resumeOkRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "resume_mission" (.obj #[("mission_id", .str startedMid), ("content", .str "Continue."), ("idempotency_key", .str "resume-ok-1")]) 4000000000 (some sup)
      let _ ← IO.ofExcept nodeTask.get
      let _ ← LeanSys.Posix.closeFd nodeListenFd
      OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES_ENABLED"
      OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
      OrbBin.PosixExt.unsetenvVar "TURN_OUTCOME_MOCK_TOK"
      OrbBin.PosixExt.unsetenvVar "SANDBOXED_PUBLIC_URL"
      let resumeReplayRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "resume_mission" (.obj #[("mission_id", .str startedMid), ("content", .str "Continue."), ("idempotency_key", .str "resume-ok-1")]) 4000000000 (some sup)
      let resumeActId := (((OrbBin.Json.parse resumeOkRaw).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
      let resumeGetActRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_action" (.obj #[("action_id", .str resumeActId)]) 4000000000
      for (label, raw) in #[("resume_mission", resumeOkRaw), ("resume_mission replay", resumeReplayRaw), ("resume_mission get_action", resumeGetActRaw)] do
        let .ok env := OrbBin.Json.parse raw | throw (IO.userError s!"{label} invalid JSON: {raw}")
        let res := env.fieldOrNull "result"
        check (verifyReceiptWord res == 65793 &&
               res.fieldStr? "status" == some "completed" &&
               res.fieldStr? "state" == some "succeeded" &&
               (res.fieldOrNull "result").fieldStr? "mission_id" == some startedMid &&
               (res.fieldOrNull "result").fieldStr? "status" == some "active")
          s!"{label} receipt must normalize to accepted (65793) with active result: {raw}"
      verifyConcurrentResumeFenced store sup root claims startedMid
      let cancelActId := (((OrbBin.Json.parse cancelRaw).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
      let cancelGetActRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_action" (.obj #[("action_id", .str cancelActId)]) 4000000000
      let cancelGetRes := (((OrbBin.Json.parse cancelGetActRaw).toOption.getD .null).fieldOrNull "result")
      check (verifyReceiptWord cancelGetRes == 65793 &&
             cancelGetRes.fieldStr? "status" == some "completed" &&
             (cancelGetRes.fieldOrNull "result").fieldStr? "status" == some "cancelled")
        s!"cancel_mission get_action must normalize to accepted (65793) with cancelled result: {cancelGetActRaw}"
      -- `send_message_to_mission` and `schedule_wakeup` also go through `recordSettledMcpAction`:
      -- first answer, retry, and `get_action` must agree (`65793`).
      let sendRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "send_message_to_mission" (.obj #[("mission_id", .str startedMid), ("content", .str "hello"), ("idempotency_key", .str "send-msg-1")]) 4000000000
      let sendReplayRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "send_message_to_mission" (.obj #[("mission_id", .str startedMid), ("content", .str "hello"), ("idempotency_key", .str "send-msg-1")]) 4000000000
      let sendActId := (((OrbBin.Json.parse sendRaw).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
      let sendGetActRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_action" (.obj #[("action_id", .str sendActId)]) 4000000000
      for (label, raw) in #[("send_message_to_mission", sendRaw), ("send_message_to_mission replay", sendReplayRaw), ("send_message_to_mission get_action", sendGetActRaw)] do
        let res := (((OrbBin.Json.parse raw).toOption.getD .null).fieldOrNull "result")
        check (verifyReceiptWord res == 65793 &&
               res.fieldStr? "status" == some "completed" &&
               (res.fieldOrNull "result").fieldBool? "ok" == some true &&
               (res.fieldOrNull "result").fieldStr? "mission_id" == some startedMid)
          s!"{label} must normalize to accepted (65793): {raw}"
      let wakeRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "schedule_wakeup" (.obj #[("mission_id", .str startedMid), ("delay_seconds", JVal.uint64 60), ("prompt", .str "wake"), ("reason", .str "test"), ("idempotency_key", .str "wake-1")]) 4000000000
      let wakeReplayRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "schedule_wakeup" (.obj #[("mission_id", .str startedMid), ("delay_seconds", JVal.uint64 60), ("prompt", .str "wake"), ("reason", .str "test"), ("idempotency_key", .str "wake-1")]) 4000000000
      let wakeActId := (((OrbBin.Json.parse wakeRaw).toOption.getD .null).fieldOrNull "result").fieldStr? "action_id" |>.getD ""
      let wakeGetActRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_action" (.obj #[("action_id", .str wakeActId)]) 4000000000
      for (label, raw) in #[("schedule_wakeup", wakeRaw), ("schedule_wakeup replay", wakeReplayRaw), ("schedule_wakeup get_action", wakeGetActRaw)] do
        let res := (((OrbBin.Json.parse raw).toOption.getD .null).fieldOrNull "result")
        check (verifyReceiptWord res == 65793 &&
               res.fieldStr? "status" == some "completed" &&
               (res.fieldOrNull "result").fieldStr? "mission_id" == some startedMid &&
               (res.fieldOrNull "result").fieldStr? "trigger_kind" == some "time")
          s!"{label} must normalize to accepted (65793): {raw}"
      -- Old-shape row recorded before the fix (`result` column holds the partially enriched JSON with mission `status`
      -- and no inner `result` field): both `get_action` and a retry with the same key must still normalize to `65793`
      -- (`action_outcome:"accepted"`, `durable_success:true`, `may_retry_fresh_key:false`) and preserve `result.status`.
      let oldRowJson := s!"\{\"ok\":true,\"mission_id\":\"{startedMid}\",\"status\":\"cancelled\",\"action_id\":\"act-old-cancel\",\"state\":\"succeeded\",\"accepted\":\"yes\"}"
      let oldArgs := JVal.obj #[("mission_id", .str startedMid), ("idempotency_key", .str "old-cancel-key")]
      discard <| execParamQuery store.projectsDb
        ("INSERT INTO mcp_actions_v1(id,owner,scope,retry_key,fingerprint,principal,tool,arguments,state,result,created_at,updated_at) " ++
         "VALUES('act-old-cancel',?1,'turn-outcome:m-tools:cancel_mission','old-cancel-key','old-cancel-key','coordinator::m-tools','cancel_mission',?3,'succeeded',?2,'t0','t0');")
        #[startedMid, oldRowJson, renderCompact oldArgs]
      let oldGetRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_action" (.obj #[("action_id", .str "act-old-cancel")]) 4000000000
      let oldReplayRaw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "cancel_mission" oldArgs 4000000000
      let oldConflict ← OrbCore.McpGateway.dispatchMcpToolCall store none none none {} root claims
        "cancel_mission" (oldArgs.setField "mission_id" (.str "m-tools")) 4000000000
      check ((oldConflict.splitOn "mcp_idempotency_conflict").length > 1)
        "legacy retry-key fingerprint still refuses changed arguments"
      for (label, raw) in #[("old-shape get_action", oldGetRaw), ("old-shape retry", oldReplayRaw)] do
        let res := (((OrbBin.Json.parse raw).toOption.getD .null).fieldOrNull "result")
        check (verifyReceiptWord res == 65793 &&
               res.fieldStr? "action_id" == some "act-old-cancel" &&
               res.fieldStr? "status" == some "completed" &&
               res.fieldStr? "state" == some "succeeded" &&
               (res.fieldOrNull "result").fieldStr? "mission_id" == some startedMid &&
               (res.fieldOrNull "result").fieldStr? "status" == some "cancelled")
          s!"{label} must normalize pre-deploy row to accepted (65793) with result.status=='cancelled': {raw}"
      -- Pending (`state:"accepted"`, `status:"accepted"`) and unknown acceptance (`transportDropped=true` or `accepted:"unknown"`)
      let pendSpawnReceipt := JVal.obj #[("action_id", .str "act-pend-spawn"), ("accepted", .str "yes"), ("state", .str "accepted"), ("status", .str "accepted"), ("tool_name", .str "spawn_managed_machine"), ("result", .obj #[])]
      check (verifyReceiptWord pendSpawnReceipt == 0)
        "pending spawn receipt (state='accepted', status='accepted') must normalize to pending (0, may_retry_fresh_key=false)"
      check (verifyReceiptWord pendSpawnReceipt true == 259)
        "mid-flight transport drop on receipt must normalize to uncertain_reconciliation_required (259, may_retry_fresh_key=false)"
      let .ok _ ← execParamQuery db
          ("INSERT INTO proxy_usage(timestamp,model,input_tokens,output_tokens,cost_cents,mission_id,provider,requested_model) " ++
           "VALUES('t0','glm-5.3',10,5,1,'m-tools','zai','smart');") #[]
        | throw (IO.userError "usage row insert failed")
      let served ← OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
        "get_mission" (.obj #[("mission_id", .str "m-tools")]) 4000000000
      check (((flat served).splitOn "\"served_models\":[{\"requested_model\":\"smart\",\"effective_model\":\"glm-5.3\",\"provider\":\"zai\",\"requests\":1}]").length == 2)
        s!"the mission reports the model that served it: {served}"

      -- `get_mission_events` pages from the newest event unless a cursor says otherwise.
      for i in [0:5] do
        discard <| appendMissionEvent store "m-tools" "assistant_message" s!"\{\"content\":\"reply-{i}\"}" "t2"
      let evPage := fun (extra : Array (String × JVal)) =>
        OrbCore.McpGateway.dispatchMcpToolCall store none none none ({} : ManagedFleetState) root claims
          "get_mission_events" (.obj (#[("mission_id", .str "m-tools"), ("limit", JVal.uint64 2)] ++ extra)) 4000000000
      let newest := flat (← evPage #[])
      check ((newest.splitOn "reply-4").length == 2 && (newest.splitOn "reply-3").length == 2 &&
             (newest.splitOn "reply-2").length == 1) s!"no cursor returns the newest page: {newest}"
      let maxSeq := ((flat (← evPage #[])).splitOn "\"max_seq\":")[1]? |>.bind (fun s => (s.takeWhile Char.isDigit).toString.toNat?) |>.getD 0
      let back := flat (← evPage #[("before_seq", JVal.uint64 (maxSeq - 1).toUInt64)])
      check ((back.splitOn "reply-2").length == 2 && (back.splitOn "reply-4").length == 1) s!"before_seq pages backwards: {back}"
      let fwd := flat (← evPage #[("since_seq", JVal.uint64 (maxSeq - 1).toUInt64)])
      check ((fwd.splitOn "reply-4").length == 2 && (fwd.splitOn "reply-3").length == 1) s!"since_seq returns newer events: {fwd}"

      -- Library skills reach a node workspace in the directory each harness reads,
      -- including companion `references/**` files (even when `SKILL.md` already exists).
      IO.FS.createDirAll s!"{root}/library/skills/lean-audit/references"
      IO.FS.writeFile s!"{root}/library/skills/lean-audit/SKILL.md" "---\nname: lean-audit\n---\nAudit it's \"proofs\".\n"
      IO.FS.writeFile s!"{root}/library/skills/lean-audit/references/long-running.md" "# Long-running\nKeep checkpoints.\n"
      IO.FS.writeFile s!"{root}/library/skills/lean-audit/references/proof.md" "# Proof\nCheck kernel.\n"
      IO.FS.writeFile s!"{root}/library/skills/lean-audit/references/.hidden.md" "hidden"
      IO.FS.writeFile s!"{root}/library/skills/lean-audit/references/bad name.md" "unsafe"
      IO.FS.writeFile s!"{root}/library/skills/lean-audit/references/id_ed25519" "secret"
      IO.FS.createDirAll s!"{root}/library/skills/Bad Name"
      IO.FS.writeFile s!"{root}/library/skills/Bad Name/SKILL.md" "x"
      let prelude ← OrbCore.Skills.remoteInstallPrelude root none "opencode" "" "" ""
      check ((prelude.splitOn "'.opencode/skills/lean-audit/SKILL.md'").length > 1) s!"opencode skill path: {prelude}"
      check ((prelude.splitOn "'.opencode/skills/lean-audit/references/long-running.md'").length > 1 &&
             (prelude.splitOn "'.opencode/skills/lean-audit/references/proof.md'").length > 1)
        s!"opencode skill companion reference paths: {prelude}"
      check ((prelude.splitOn "Bad Name").length == 1 && (prelude.splitOn "Audit it").length == 1 &&
             (prelude.splitOn ".hidden.md").length == 1 && (prelude.splitOn "bad name.md").length == 1 &&
             (prelude.splitOn "id_ed25519").length == 1)
        "unsafe names, hidden files, and secret filenames are skipped and content is never inlined as shell text"
      let claudePrelude ← OrbCore.Skills.remoteInstallPrelude root none "claude" "" "" ""
      check ((claudePrelude.splitOn "'.claude/skills/lean-audit/SKILL.md'").length > 1 &&
             (claudePrelude.splitOn "'.claude/skills/lean-audit/references/proof.md'").length > 1)
        "claude skill and reference paths"
      -- The script really installs SKILL.md and references/**, and populates missing references even if SKILL.md already exists.
      let ws := s!"{root}/node-workspace"
      IO.FS.createDirAll s!"{ws}/.opencode/skills/lean-audit"
      IO.FS.writeFile s!"{ws}/.opencode/skills/lean-audit/SKILL.md" "---\nname: lean-audit\n---\nAudit it's \"proofs\".\n"
      let sh ← IO.Process.output {
        cmd := "/bin/sh",
        args := #["-c", prelude ++ prelude ++ "cat .opencode/skills/lean-audit/SKILL.md .opencode/skills/lean-audit/references/long-running.md .opencode/skills/lean-audit/references/proof.md"],
        cwd := some ws
      }
      check (sh.exitCode == 0 &&
             sh.stdout == "---\nname: lean-audit\n---\nAudit it's \"proofs\".\n# Long-running\nKeep checkpoints.\n# Proof\nCheck kernel.\n")
        s!"installed skill and references content: {sh.stdout} {sh.stderr}"
      -- A Library whose references exceed the exec argument limit (the 2026-11-15 outage:
      -- every node turn exited 127) ships every SKILL.md and reference via a staged file.
      for i in [0:12] do
        IO.FS.createDirAll s!"{root}/library/skills/big-{i}/references"
        IO.FS.writeFile s!"{root}/library/skills/big-{i}/SKILL.md" s!"---\nname: big-{i}\n---\n{String.ofList (List.replicate 2000 'a')}\n"
        IO.FS.writeFile s!"{root}/library/skills/big-{i}/references/ref.md" (String.ofList (List.replicate 20000 'r'))
      let bigPrelude ← OrbCore.Skills.remoteInstallPrelude root none "opencode" "" "" ""
      check (bigPrelude.utf8ByteSize > 128 * 1024 && bigPrelude.utf8ByteSize ≤ OrbCore.Skills.remoteSkillTotalBytes)
        s!"regression bundle exceeds the exec argument limit: {bigPrelude.utf8ByteSize} bytes"
      check ((List.range 12).all fun i => (bigPrelude.splitOn s!"'.opencode/skills/big-{i}/SKILL.md'").length > 1)
        "every SKILL.md ships before any reference file"
      let (staged, skillEnvs) := OrbCore.RemoteDispatch.stageSkillBundle bigPrelude
      let (promptStage, promptEnvs) := OrbCore.RemoteDispatch.stagePromptOnFd3 "prompt survives skill staging"
      check (staged.utf8ByteSize < 4096 && skillEnvs.all (fun (k, v) => k.utf8ByteSize + 1 + v.utf8ByteSize < 128 * 1024))
        "bundle bytes never enter argv and every environment entry stays below MAX_ARG_STRLEN"
      let bigSh ← IO.Process.output {
        cmd := "/bin/bash", args := #["-lc", staged ++ promptStage ++ "cat <&3; test -z \"${SANDBOXED_SKILL_PART_0+x}\""], cwd := some ws
        env := (skillEnvs ++ promptEnvs).map fun (k, v) => (k, some v)
      }
      check (bigSh.exitCode == 0 && bigSh.stdout == "prompt survives skill staging")
        s!"bash -lc runs the staged bundle and preserves prompt stdin: {bigSh.exitCode} {bigSh.stderr}"
      for i in [0:12] do
        let ref ← IO.FS.readFile s!"{ws}/.opencode/skills/big-{i}/references/ref.md"
        check (ref == String.ofList (List.replicate 20000 'r')) s!"complete reference {i} arrives"
      check (OrbCore.RemoteDispatch.normalizeAntigravityExpiresAtMs 1795450000000 3600 == 1795453600000 &&
             OrbCore.RemoteDispatch.normalizeAntigravityExpiresAtMs 1795450000 3600 == 1795453600000 &&
             OrbCore.RemoteDispatch.normalizeAntigravityExpiresAtMs 0 3600 == 1893456000000)
        "Antigravity OAuth sync normalizes both millisecond and second timestamps to epoch ms"
      -- High-rate Antigravity streaming: 80 ms structured delta throttle + BroadcastHub full-text
      -- `text_delta` coalescing prevent 256-frame `stream_lagged` overflow and keep terminal events.
      check (OrbBin.ClaudeControl.shouldFlushStructuredDelta 0 100 &&
             !OrbBin.ClaudeControl.shouldFlushStructuredDelta 100 150 &&
             OrbBin.ClaudeControl.shouldFlushStructuredDelta 100 180)
        "ClaudeControl.shouldFlushStructuredDelta emits immediately on first chunk and after 80 ms"
      let agyHub ← OrbCore.LegacyHydrate.newBroadcastHub
      let agySub ← OrbCore.LegacyHydrate.registerSseSubscriberFull agyHub (some "agy-stream-m")
      for i in [0:400] do
        OrbCore.LegacyHydrate.publishControlEvent (some agyHub) "text_delta"
          (renderCompact (.obj #[("content", .str s!"chunk-{i}")]))
          (some "agy-stream-m") (some (i + 1).toUInt64)
      OrbCore.LegacyHydrate.publishControlEvent (some agyHub) "assistant_message"
        (renderCompact (.obj #[("content", .str "chunk-399")]))
        (some "agy-stream-m") (some 401)
      OrbCore.LegacyHydrate.publishControlEvent (some agyHub) "mission_status_changed"
        (renderCompact (.obj #[("status", .str "awaiting_user"), ("content", .str "chunk-399")]))
        (some "agy-stream-m") (some 402)
      let dropped ← agySub.droppedRef.get
      let evs ← agySub.eventsRef.get
      check (dropped == 0 && evs.size == 3 &&
             evs[0]!.eventType == "text_delta" && evs[0]!.frame.contains "chunk-399" &&
             evs[1]!.eventType == "assistant_message" &&
             evs[2]!.eventType == "mission_status_changed")
        s!"400 full-text text_delta bursts coalesce without stream_lagged or dropping terminal events: dropped={dropped} size={evs.size}"
      -- `queryMissionEventsPage` omits settled `text_delta` events superseded by a later
      -- `assistant_message`, while preserving live in-flight `text_delta` events and explicit
      -- `types=text_delta` queries.
      let deltaMid := "settled-delta-filter-m"
      discard <| appendMissionEvent store deltaMid "user_message" (renderCompact (.obj #[("content", .str "q1")])) "2026-12-17T00:00:01Z"
      discard <| appendMissionEvent store deltaMid "text_delta" (renderCompact (.obj #[("content", .str "settled-1")])) "2026-12-17T00:00:02Z"
      discard <| appendMissionEvent store deltaMid "text_delta" (renderCompact (.obj #[("content", .str "settled-2")])) "2026-12-17T00:00:03Z"
      discard <| appendMissionEvent store deltaMid "assistant_message" (renderCompact (.obj #[("content", .str "final-1")])) "2026-12-17T00:00:04Z"
      discard <| appendMissionEvent store deltaMid "user_message" (renderCompact (.obj #[("content", .str "q2")])) "2026-12-17T00:00:05Z"
      discard <| appendMissionEvent store deltaMid "text_delta" (renderCompact (.obj #[("content", .str "live-tail")])) "2026-12-17T00:00:06Z"
      let defaultPage ← queryMissionEventsPage store deltaMid none none 50
      let explicitPage ← queryMissionEventsPage store deltaMid none none 50 #["text_delta"]
      check (match defaultPage, explicitPage with
        | .ok dp, .ok ep =>
          !dp.eventsJson.contains "settled-1" &&
          !dp.eventsJson.contains "settled-2" &&
          dp.eventsJson.contains "final-1" &&
          dp.eventsJson.contains "live-tail" &&
          ep.eventsJson.contains "settled-1" &&
          ep.eventsJson.contains "settled-2" &&
          ep.eventsJson.contains "live-tail"
        | _, _ => false)
        "queryMissionEventsPage omits settled text_delta events while preserving live tail and explicit types=text_delta"
      verifySyncDeltaAndRbac store app cfg
    finally
      closeCoreStore store
    -- The resume fixture shuts down its mock node without a terminal job reply.
    -- The observer must release that job when the store closes.
    let pollersIdle := sup.mu.atomically do return (← get).isEmpty
    let deadline := (← IO.monoMsNow) + 5000
    while !(← pollersIdle) && (← IO.monoMsNow) < deadline do
      IO.sleep 10
    check (← pollersIdle) "the mock resume poller exits after its store closes"
  finally
    IO.FS.removeDirAll root

end OrbCore.TurnOutcomeTests
