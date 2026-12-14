import OrbCore.Control

namespace OrbCore.RemoteProxyLeaseTests

open OrbCore.Store OrbBin.PosixExt OrbBin.Sqlite
open OrbCore.Control OrbCore.RemoteDispatch OrbBin.Json

private def authorized (app : CoreAppState) (token : String) (now : UInt64) : IO Bool :=
  authenticateProxyRequest app #[("Authorization", "Bearer " ++ token)] now

private def exercise (app : CoreAppState) : IO Unit := do
  let store := app.store
  let start : UInt64 := 1800000000
  let token ← IO.ofExcept (← mintMissionProxyToken store "mission" "owner" (start + 86400))
  let localToken ← IO.ofExcept (← mintMissionProxyToken store "mission" "owner" (start + 86400))
  let execute := fun (sql : String) (params : Array String) => do
    discard <| IO.ofExcept (← execParamQuery store.missionsDb sql params)
  let observe := fun (elapsed : UInt64) => execute observeRemoteProxySql
    #["mission", "job", "7", toString (start + elapsed)]
  let check := fun (elapsed : UInt64) (allowed : Bool) (label : String) => do
    let actual ← resolveMissionProxyToken? store token (start + elapsed)
    unless actual == (if allowed then some ("mission", "owner") else none) &&
        (← authorized app token (start + elapsed)) == allowed do
      throw (IO.userError s!"remote proxy lease: {label} at +{elapsed}")
  execute "INSERT INTO missions(id,status,owner_user_id,placement_job_id,run_generation) VALUES('mission','active','owner','job',7);" #[]
  execute "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('run','mission',7,'running','job');" #[]
  execute "INSERT INTO remote_node_jobs(job_id,mission_id,state,payload_json) VALUES('job','mission','running',json_object('proxy_token_sha256',?1));"
    #[missionProxyTokenSha256 token]
  check 86400 false "missing observation"
  observe 0
  check 299 true "transient poll failure"
  check 300 false "stale even before original expiry"
  let running := JVal.obj #[("job_id", .str "job"), ("mission_id", .str "mission"), ("state", .str "running")]
  execute "CREATE TEMP VIEW remote_log_offsets AS SELECT * FROM missing_offset_table;" #[]
  if let .ok _ ← (remotePollResume store "mission" "job").toBaseIO then
    throw (IO.userError "resume SQL failure was reported as a known route")
  let (missing?, retryAt) ← observePolledProxy store "mission" "job" 7 (start + 86398) running none 0
  unless missing?.isNone && retryAt == 0 do throw (IO.userError "failed reload delayed retry")
  execute "DROP VIEW temp.remote_log_offsets;" #[]
  let (loaded?, _) ← observePolledProxy store "mission" "job" 7 (start + 86399) running missing? retryAt
  unless loaded? == some ("sha256:" ++ missionProxyTokenSha256 token) do
    throw (IO.userError "poller did not recover the durable digest")
  check 86400 true "first confirmed poll after read recovery"
  let counts ← IO.ofExcept (← execParamQuery store.missionsDb
    "SELECT COUNT(*),(SELECT COUNT(*) FROM mission_runs) FROM remote_node_jobs;" #[])
  unless counts[1]? == some #["1", "1"] do throw (IO.userError "resume duplicated a job or run")
  for elapsed in #[86400, 86589, 172800] do
    discard <| observePolledProxy store "mission" "job" 7 (start + elapsed - 1) running loaded? 0
    check elapsed true "same cached bearer"
    if (← resolveMissionProxyToken? store localToken (start + elapsed)).isSome then
      throw (IO.userError "unbound token inherited remote lease")
  for mutation in #["missions SET status='interrupted'", "missions SET status='completed'",
      "missions SET superseded_by_mission_id='next'", "missions SET owner_user_id='other'",
      "missions SET placement_job_id='next'", "missions SET run_generation=8",
      "mission_runs SET generation=8", "mission_runs SET execution_state='terminal'",
      "remote_node_jobs SET state='cancel_requested'", "remote_node_jobs SET state='cancelled'",
      "remote_node_jobs SET state='succeeded'", "remote_node_jobs SET payload_json='{}'"] do
    execute "SAVEPOINT mutation;" #[]
    execute ("UPDATE " ++ mutation ++ ";") #[]
    observe 172801
    check 172801 false mutation
    execute "ROLLBACK TO mutation;" #[]
    execute "RELEASE mutation;" #[]
  check 173099 false "requests do not renew"
  observe 173100
  check 173100 true "recovered observation"
  observe 2591999
  check 2591999 true "last second"
  check 2592000 false "absolute ceiling"
  revokeSingleMissionProxyToken store token
  observe 2591999
  check 2591999 false "revoked"

private def recoveryProbe (app : CoreAppState) (state : String) : IO Unit := do
  let store := app.store
  let now : UInt64 := 1800086589
  let mid := "mission-" ++ state
  let jid := "job-" ++ state
  let expires := if state == "running" then now - 189 else now + 86400
  let token ← IO.ofExcept (← mintMissionProxyToken store mid "owner" expires)
  discard <| IO.ofExcept (← execParamQuery store.missionsDb
    "INSERT INTO missions(id,status,owner_user_id,run_generation) VALUES(?1,'active','owner',7);" #[mid])
  discard <| IO.ofExcept (← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) " ++
     "VALUES(?1,?2,'leaseprobe','uncertain',json_object('proxy_token_sha256',?3));")
    #[jid, mid, missionProxyTokenSha256 token])
  let sup ← newRemoteJobSupervisor
  sup.mu.atomically do set #[jid]
  let .ok (listener, port) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 4 | throw (IO.userError "lease probe listen")
  let env := #[("SANDBOXED_REMOTE_NODES_ENABLED", "true"), ("LEASE_PROBE_TOKEN", "fixture"),
    ("SANDBOXED_REMOTE_NODES", s!"leaseprobe=http://127.0.0.1:{port}|LEASE_PROBE_TOKEN")]
  let previous ← env.mapM fun (key, _) => IO.getEnv key
  try
    for (key, value) in env do setenvVar key value
    let node ← IO.asTask (prio := .dedicated) do
      let .ok conn ← LeanSys.Posix.tcpAcceptPoll listener 5000 | throw (IO.userError "lease probe accept")
      try
        let .ok req ← OrbCore.R7Core.readCoreHttpRequestFromFd conn | throw (IO.userError "lease probe request")
        unless req.method == "GET" && req.path == s!"/jobs/{jid}" do
          throw (IO.userError "recovery must probe the original job, not submit")
        let body := renderCompact (.obj #[("job_id", .str jid), ("mission_id", .str mid), ("state", .str state)])
        let response := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}"
        let .ok _ ← LeanSys.Posix.writeAll conn response.toUTF8 | throw (IO.userError "lease probe response")
        pure ()
      finally discard <| LeanSys.Posix.closeFd conn
    let attached ← reconcileUncertainRemoteSubmissions store none none none sup store.rootDir true (some now)
    IO.ofExcept node.get
    unless attached == 1 && (← authorized app token now) == (state == "running") do
      throw (IO.userError s!"incorrect immediate proxy auth for {state} recovery")
    let running := JVal.obj #[("job_id", .str jid), ("mission_id", .str mid), ("state", .str "running")]
    discard <| observePolledProxy store mid jid 7 (now + 1) running none 0
    unless ← authorized app token (now + 1) do throw (IO.userError "confirmed poll failed to refresh recovery")
  finally
    discard <| LeanSys.Posix.closeFd listener
    for (key, _) in env, value? in previous do
      match value? with
      | some value => setenvVar key value
      | none => unsetenvVar key

def run : IO Unit := do
  let root := s!"/tmp/orb-proxy-lease-{← newUuidV4}"
  IO.FS.createDirAll root
  try
    let store ← IO.ofExcept (← openCoreStore root)
    try
      let app : CoreAppState := {
        cfg := { workingDir := root }, store, searchIdx? := none, managedRef := ← IO.mkRef {},
        chainsRef := ← IO.mkRef #[], proxyCooldownsRef := ← IO.mkRef #[], seqRef := ← IO.mkRef 0 }
      exercise app
      recoveryProbe app "running"
      recoveryProbe app "queued"
    finally closeCoreStore store
  finally
    IO.FS.removeDirAll root
  IO.println "Remote proxy lease tests passed"

end OrbCore.RemoteProxyLeaseTests
