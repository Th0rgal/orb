import OrbCore.Control

namespace OrbCore.RemoteProxyLeaseTests

open OrbCore.Store OrbBin.PosixExt OrbBin.Sqlite
open OrbCore.Control OrbCore.RemoteDispatch OrbBin.Json

private def authorized (app : CoreAppState) (token : String) (now : UInt64) : IO Bool := do
  let body := "{\"model\":\"missing-lease-test-model\",\"messages\":[]}"
  let raw := s!"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}"
  let .ok req := LeanSys.Http.parseRequest raw.toUTF8 none | throw (IO.userError "lease request parse")
  let .ok response ← dispatchCoreRequest app req now | throw (IO.userError "unexpected lease request upgrade")
  let result := (OrbBin.Json.parseBytes response.body).toOption.getD .null
  if response.status == 401 && result.fieldStr? "error" == some "unauthorized_proxy" then return false
  if response.status == 400 && (result.fieldOrNull "error").fieldStr? "code" == some "model_not_found" then return true
  throw (IO.userError s!"unexpected lease routing result: HTTP {response.status}")

private def exercise (app : CoreAppState) (owner : String) : IO Unit := do
  let store := app.store
  let start : UInt64 := 1800000000
  let token ← IO.ofExcept (← mintMissionProxyToken store "mission" owner (start + 86400))
  let localToken ← IO.ofExcept (← mintMissionProxyToken store "mission" owner (start + 86400))
  let execute := fun (sql : String) (params : Array String) => do
    discard <| IO.ofExcept (← execParamQuery store.missionsDb sql params)
  let observe := fun (elapsed : UInt64) => execute observeRemoteProxySql
    #["mission", "job", "7", toString (start + elapsed)]
  let check := fun (elapsed : UInt64) (allowed : Bool) (label : String) => do
    let actual ← resolveMissionProxyToken? store token (start + elapsed)
    unless actual == (if allowed then some ("mission", owner) else none) &&
        (← authorized app token (start + elapsed)) == allowed do
      throw (IO.userError s!"remote proxy lease: {label} at +{elapsed}")
  execute "INSERT INTO missions(id,status,owner_user_id,placement_job_id,run_generation) VALUES('mission','active',?1,'job',7);" #[owner]
  execute "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('run','mission',7,'running','job');" #[]
  execute "INSERT INTO remote_node_jobs(job_id,mission_id,state,payload_json) VALUES('job','mission','running',json_object('proxy_token_sha256',?1));"
    #[missionProxyTokenSha256 token]
  check 86400 false "missing observation"
  observe 0
  check 299 true "transient poll failure"
  check 300 false "stale even before original expiry"
  let work ← IO.ofExcept (← execParamQuery store.missionsDb
    "SELECT last_progress_epoch FROM remote_node_jobs WHERE job_id='job';" #[])
  unless (work[1]?.bind (·[0]?)) == some (toString (start + 299)) do
    throw (IO.userError "only a valid job-bound proxy request counts as work")
  for elapsed in #[86400, 86589, 172800] do
    observe (elapsed - 1)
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

private def recoveryProbe (app : CoreAppState) (owner state : String) : IO Unit := do
  let shutdown ← IO.mkRef false
  let store := { app.store with closedRef := shutdown }
  let absent := state == "startup-absent"
  let startup := state == "startup" || absent
  let now := (← coreEpochSec) - 301
  let mid := "mission-" ++ state
  let jid := "job-" ++ state
  let expires := if state == "queued" then now + 86400 else now - 189
  let token ← IO.ofExcept (← mintMissionProxyToken store mid owner expires)
  discard <| IO.ofExcept (← execParamQuery store.missionsDb
    "INSERT INTO missions(id,status,owner_user_id,run_generation,placement_job_id) VALUES(?1,'active',?2,7,?3);"
    #[mid, owner, if startup then jid else ""])
  discard <| IO.ofExcept (← execParamQuery store.missionsDb
    ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json) " ++
     "VALUES(?1,?2,'leaseprobe',?4,CASE WHEN ?3='' THEN '{}' ELSE json_object('proxy_token_sha256',?3) END);")
    #[jid, mid, if absent then "" else missionProxyTokenSha256 token, if startup then "running" else "uncertain"])
  if startup then
    discard <| IO.ofExcept (← execParamQuery store.missionsDb
      ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id,owner_actor_id,scope_unit) " ++
       "VALUES('run-'||?2,?1,7,'running',?2,'remote-job:'||?2,'remote-node:leaseprobe');") #[mid, jid])
  let sup ← newRemoteJobSupervisor
  let idle := sup.mu.atomically do return (← get).isEmpty
  let .ok (listener, port) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 4 | throw (IO.userError "lease probe listen")
  let env := #[("SANDBOXED_REMOTE_NODES_ENABLED", "true"), ("LEASE_PROBE_TOKEN", "fixture"),
    ("SANDBOXED_REMOTE_NODES", s!"leaseprobe=http://127.0.0.1:{port}|LEASE_PROBE_TOKEN")]
  let previous ← env.mapM fun (key, _) => IO.getEnv key
  try
    for (key, value) in env do setenvVar key value
    let requests ← IO.mkRef (#[] : Array (String × String))
    let serve := fun (path body : String) (beforeReply : IO Unit) => do
      let .ok conn ← LeanSys.Posix.tcpAcceptPoll listener 5000 | throw (IO.userError "lease probe accept")
      try
        let .ok req ← OrbCore.R7Core.readCoreHttpRequestFromFd conn | throw (IO.userError "lease probe request")
        requests.modify (·.push (req.method, req.path))
        unless req.method == "GET" && req.path == path do
          throw (IO.userError s!"unexpected remote request: {req.method} {req.path}")
        beforeReply
        let response := s!"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\nConnection: close\r\n\r\n{body}"
        let .ok _ ← LeanSys.Posix.writeAll conn response.toUTF8 | throw (IO.userError "lease probe response")
        pure ()
      finally discard <| LeanSys.Posix.closeFd conn
    let path := s!"/jobs/{jid}"
    let status := fun (phase : String) => renderCompact (.obj #[
      ("job_id", .str jid), ("mission_id", .str mid), ("state", .str phase)])
    let attached ← if absent then do
        unless (← remotePollResume store mid jid) == (0, none) do
          throw (IO.userError "expected successful startup read without a proxy digest")
        reattachActiveRemoteJobsOnStartup store none none none sup store.rootDir
      else if startup then do
        discard <| IO.ofExcept (← execParamQuery store.missionsDb
          "CREATE TEMP VIEW remote_log_offsets AS SELECT * FROM missing_offset_table;" #[])
        try
          if let .ok _ ← (remotePollResume store mid jid).toBaseIO then
            throw (IO.userError "startup fault did not block the metadata read")
          reattachActiveRemoteJobsOnStartup store none none none sup store.rootDir
        finally
          discard <| IO.ofExcept (← execParamQuery store.missionsDb "DROP VIEW temp.remote_log_offsets;" #[])
      else do
        let probe ← IO.asTask (prio := .dedicated) (serve path (status state) (pure ()))
        let count ← reconcileUncertainRemoteSubmissions store none none none sup store.rootDir true (some now)
        IO.ofExcept probe.get
        pure count
    unless attached == 1 && !(← idle) do throw (IO.userError s!"{state}: no unique poller")
    let chunk := "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_0\",\"type\":\"agent_message\",\"text\":\"done\"}}\n" ++
      "{\"type\":\"turn.completed\"}\n"
    let len := chunk.utf8ByteSize
    let logPath := fun (offset : Nat) => s!"{path}/log?offset={offset}&max_bytes=262144"
    let page := fun (offset : Nat) => renderCompact (.obj #[
      ("offset", .nat offset), ("next_offset", .nat len), ("log_len", .nat len),
      ("data", .str (if offset == 0 then chunk else ""))])
    serve (logPath 0) (page 0) do
      unless (← authorized app token now) == (state == "running") do
        throw (IO.userError s!"incorrect immediate proxy auth for {state} recovery")
      if ← authorized app token (← coreEpochSec) then throw (IO.userError "unobserved or stale lease accepted")
    serve path (status "running") do
      if absent then
        discard <| IO.ofExcept (← execParamQuery store.missionsDb
          ("UPDATE remote_node_jobs SET payload_json=json_object('proxy_token_sha256',?3) " ++
           "WHERE job_id=?1 AND mission_id=?2 AND payload_json='{}';") #[jid, mid, missionProxyTokenSha256 token])
        if ← authorized app token (← coreEpochSec) then throw (IO.userError "digest alone granted proxy access")
    serve (logPath len) (page len) do
      unless ← authorized app token (← coreEpochSec) do throw (IO.userError s!"{state}: real poll did not renew")
    serve path (status "succeeded") (pure ())
    serve (logPath len) (page len) do
      if ← authorized app token (← coreEpochSec) then throw (IO.userError "terminal receipt did not revoke before EOF")
    let deadline := (← IO.monoMsNow) + 10000
    while !(← idle) && (← IO.monoMsNow) < deadline do IO.sleep 20
    let seen ← requests.get
    let submitCount := (seen.filter fun (method, _) => method == "POST").size
    unless (← idle) && submitCount == 0 && seen.size == (if startup then 5 else 6) do
      throw (IO.userError s!"{state}: poller failed to settle exactly once, {submitCount} POSTs")
    let rows ← IO.ofExcept (← execParamQuery store.missionsDb
      ("SELECT m.status,r.execution_state,j.state FROM missions m JOIN mission_runs r ON r.mission_id=m.id " ++
       "JOIN remote_node_jobs j ON j.mission_id=m.id AND j.job_id=r.remote_job_id WHERE m.id=?1;") #[mid])
    unless rows.size == 2 && rows[1]? == some #["completed", "terminal", "succeeded"] do
      throw (IO.userError s!"{state}: expected one completed job and terminal run")
    if ← authorized app token (← coreEpochSec) then throw (IO.userError s!"{state}: completed job retained proxy access")
  finally
    shutdown.set true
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
      let .ok owner ← createUserRecord store "lease-owner" "fixture-password" "admin" none none "2026-12-14T00:00:00Z"
        | throw (IO.userError "lease fixture owner")
      for state in #["startup", "startup-absent", "running", "queued"] do recoveryProbe app owner.id state
      exercise app owner.id
    finally closeCoreStore store
  finally
    IO.FS.removeDirAll root
  IO.println "Remote proxy lease tests passed"

end OrbCore.RemoteProxyLeaseTests
