import OrbCore.Store

namespace OrbCore.RemoteProxyLeaseTests

open OrbCore.Store OrbBin.PosixExt OrbBin.Sqlite

private def exercise (store : CoreStore) : IO Unit := do
  let start : UInt64 := 1800000000
  let token ← IO.ofExcept (← mintMissionProxyToken store "mission" "owner" (start + 86400))
  let localToken ← IO.ofExcept (← mintMissionProxyToken store "mission" "owner" (start + 86400))
  let execute := fun (sql : String) (params : Array String) => do
    discard <| IO.ofExcept (← execParamQuery store.missionsDb sql params)
  let observe := fun (elapsed : UInt64) => execute observeRemoteProxySql
    #["mission", "job", "7", toString (start + elapsed)]
  let check := fun (elapsed : UInt64) (allowed : Bool) (label : String) => do
    let actual ← resolveMissionProxyToken? store token (start + elapsed)
    unless actual == (if allowed then some ("mission", "owner") else none) do
      throw (IO.userError s!"remote proxy lease: {label} at +{elapsed}")
  execute "INSERT INTO missions(id,status,owner_user_id,placement_job_id,run_generation) VALUES('mission','active','owner','job',7);" #[]
  execute "INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) VALUES('run','mission',7,'running','job');" #[]
  execute "INSERT INTO remote_node_jobs(job_id,mission_id,state,payload_json) VALUES('job','mission','running',json_object('proxy_token_sha256',?1));"
    #[missionProxyTokenSha256 token]
  check 86400 false "missing observation"
  observe 0
  check 299 true "transient poll failure"
  check 300 false "stale even before original expiry"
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

def run : IO Unit := do
  let root := s!"/tmp/orb-proxy-lease-{← newUuidV4}"
  IO.FS.createDirAll root
  try
    let store ← IO.ofExcept (← openCoreStore root)
    try exercise store finally closeCoreStore store
  finally
    IO.FS.removeDirAll root
  IO.println "Remote proxy lease tests passed"

end OrbCore.RemoteProxyLeaseTests
