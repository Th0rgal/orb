/-
  A scheduled wake-up must survive a Core restart and a failed launch:
  it fires late, never not at all. All state and launcher inputs are isolated.
-/
import OrbCore.Control

namespace OrbCore.WakeupRestartTests
open OrbBin.Sqlite OrbBin.PosixExt
open OrbCore.Store OrbCore.RemoteDispatch
open OrbCore.QueueCont OrbCore.Control LeanSys.Http

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"wakeup restart: {label}")

private def cellOf (db : SqliteDb) (sql : String) (params : Array String := #[]) : IO String := do
  let .ok rows ← execParamQuery db sql params | throw (IO.userError s!"query failed: {sql}")
  return (rows[1]?.bind (·[0]?)).getD ""

private def sql (db : SqliteDb) (stmt : String) (params : Array String := #[]) : IO Unit := do
  let .ok _ ← execParamQuery db stmt params | throw (IO.userError s!"fixture setup failed: {stmt}")

private def verifyLegacyMigration (store : CoreStore) (now : UInt64) : IO Unit := do
  let db := store.missionsDb
  sql db ("CREATE TABLE automations(id TEXT PRIMARY KEY,mission_id TEXT,command_source_type TEXT DEFAULT 'inline', " ++
    "command_source_data TEXT,trigger_type TEXT,trigger_data TEXT,variables TEXT DEFAULT '{}',stop_policy TEXT, " ++
    "fresh_session TEXT DEFAULT 'keep',driver TEXT DEFAULT 'scheduler',active INTEGER);")
  sql db "CREATE TABLE mission_wakeup_fences(mission_id TEXT PRIMARY KEY, stopped_generation INTEGER NOT NULL);"
  let unsupported : Array (String × String × String × String × String × String × String × String × String) := #[
    ("unknown", "inline", "{\"content\":\"legacy intent\"}", "future_trigger", "{\"job_id\":\"unrelated\"}", "{}", "never", "keep", "scheduler"),
    ("cron", "inline", "{\"content\":\"legacy intent\"}", "cron", "{\"expression\":\"0 0 * * *\"}", "{}", "after_first_fire", "keep", "scheduler"),
    ("webhook", "inline", "{\"content\":\"legacy intent\"}", "webhook", "{\"path\":\"/hook\"}", "{}", "after_first_fire", "keep", "scheduler"),
    ("agent-fin", "inline", "{\"content\":\"legacy intent\"}", "agent_finished", "{}", "{}", "after_first_fire", "keep", "scheduler"),
    ("telegram", "inline", "{\"content\":\"legacy intent\"}", "telegram", "{\"chat_id\":1}", "{}", "after_first_fire", "keep", "scheduler"),
    ("empty-trig", "inline", "{\"content\":\"legacy intent\"}", "", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("policy", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "consecutive_failures:2", "keep", "scheduler"),
    ("term-done", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "when_mission_terminal", "keep", "scheduler"),
    ("cmd-lib", "library", "{\"name\":\"nightly\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("cmd-file", "local_file", "{\"path\":\"/tmp/run.md\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("cmd-loop", "native_loop", "{\"harness\":\"codex\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("cmd-obj", "inline", "{\"name\":\"not-inline-content\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("cmd-badjson", "inline", "{\"content\":\"broken", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("cmd-empty", "inline", "", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("cmd-noninline-type", "inline", "{\"type\":\"library\",\"content\":\"sneaky\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("drv-loop", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "harness_loop"),
    ("fresh-sw", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "always", "scheduler"),
    ("has-vars", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{\"env\":\"prod\"}", "after_first_fire", "keep", "scheduler"),
    ("stale-wgen", "inline", "{\"content\":\"stale wakeup\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-stale\",\"__wakeup_run_generation\":\"1\",\"__wakeup_source\":\"mcp\"}", "after_first_fire", "keep", "scheduler"),
    ("stale-gen0-local", "inline", "{\"content\":\"stale gen0 after local turn\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-stale-gen0\",\"__wakeup_run_generation\":\"0\",\"__wakeup_source\":\"mcp\"}", "after_first_fire", "keep", "scheduler"),
    ("stale-runs-gen", "inline", "{\"content\":\"stale turn1\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-stale-runs\",\"__wakeup_run_generation\":\"1\",\"__wakeup_source\":\"mcp\"}", "after_first_fire", "keep", "scheduler"),
    ("fenced-wgen", "inline", "{\"content\":\"fenced wakeup\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-fenced\",\"__wakeup_run_generation\":\"2\",\"__wakeup_source\":\"mcp\"}", "after_first_fire", "keep", "scheduler"),
    ("local-client-var", "inline", "{\"content\":\"desktop local\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-local-var\",\"__wakeup_local\":\"true\",\"__wakeup_source\":\"orb-local\"}", "after_first_fire", "keep", "scheduler"),
    ("local-client-num", "inline", "{\"content\":\"desktop local num\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-local-num\",\"__wakeup_local\":1,\"__wakeup_source\":\"durable-job-terminal\"}", "after_first_fire", "keep", "scheduler"),
    ("fenced-untagged", "inline", "{\"content\":\"fenced untagged\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("bad-json", "inline", "{\"content\":\"legacy intent\"}", "interval", "not-json", "{}", "after_first_fire", "keep", "scheduler"),
    ("bad-at", "inline", "{\"content\":\"legacy intent\"}", "time", "{\"at\":\"not-a-date\",\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("bad-insert", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("bad-retire", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler")
  ]
  let supported : Array (String × String × String × String × String × String × String × String × String) := #[
    ("valid", "inline", "{\"content\":\"legacy intent\"}", "interval", "{\"seconds\":300}", "{}", "after_first_fire", "keep", "scheduler"),
    ("valid-recur", "inline", "{\"content\":\"recurring intent\"}", "interval", "{\"seconds\":300}", "{}", "never", "keep", "scheduler"),
    ("valid-job", "inline", "{\"content\":\"job intent\"}", "durable_job_terminal", "{\"job_id\":\"job-leg-1\"}", "{}", "after_first_fire", "keep", "scheduler"),
    ("valid-wakeup-meta", "inline", "{\"content\":\"meta wakeup\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-meta-1\",\"__wakeup_reason\":\"poll\",\"__wakeup_source\":\"mcp\",\"__wakeup_run_generation\":\"3\"}", "after_first_fire", "keep", "scheduler"),
    ("valid-gen0", "inline", "{\"content\":\"pre-run wakeup\"}", "interval", "{\"seconds\":300}", "{\"__wakeup_request_id\":\"req-gen0\",\"__wakeup_run_generation\":\"0\",\"__wakeup_source\":\"mcp\"}", "after_first_fire", "keep", "scheduler")
  ]
  for (aid, cmdType, cmdData, kind, payload, vars, policy, fresh, drv) in unsupported ++ supported do
    let mGen := if aid == "stale-wgen" || aid == "fenced-wgen" || aid == "stale-gen0-local" then "2" else if aid == "valid-gen0" then "0" else "1"
    sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES(?1,'legacy','completed','claudecode',CAST(?2 AS INTEGER),'t0','t0');" #[s!"m-legacy-{aid}", mGen]
    sql db "INSERT INTO automations VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,1);"
      #[aid, s!"m-legacy-{aid}", cmdType, cmdData, kind, payload, vars, policy, fresh, drv]
  -- Simulate upgraded legacy DB where `missions.run_generation` defaulted to 1 while `mission_runs` reached generation 3.
  sql db "INSERT INTO mission_runs(id,mission_id,generation,execution_state,updated_at) VALUES('r-leg-meta','m-legacy-valid-wakeup-meta',3,'terminal','t0');"
  sql db "INSERT INTO mission_runs(id,mission_id,generation,execution_state,updated_at) VALUES('r-leg-stale','m-legacy-stale-runs-gen',3,'terminal','t0');"
  sql db "INSERT INTO mission_wakeup_fences(mission_id,stopped_generation) VALUES('m-legacy-fenced-wgen',2);"
  sql db "INSERT INTO mission_wakeup_fences(mission_id,stopped_generation) VALUES('m-legacy-fenced-untagged',1);"
  -- SQL NULL command_source_data, archived mission, client-placed mission, already-retired duplicate request_id,
  -- revoked/UI-cancelled/fired-replacement continuations, and remote_goal_stopped mission.
  sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES('m-legacy-cmd-null','legacy','completed','claudecode',1,'t0','t0');"
  sql db "INSERT INTO automations(id,mission_id,command_source_type,command_source_data,trigger_type,trigger_data,variables,stop_policy,fresh_session,driver,active) VALUES('cmd-null','m-legacy-cmd-null','inline',NULL,'interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES('m-legacy-archived','legacy','acknowledged','claudecode',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('archived','m-legacy-archived','inline','{\"content\":\"archived intent\"}','interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) VALUES('m-legacy-client','legacy','completed','claudecode','client',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('client-place','m-legacy-client','inline','{\"content\":\"client intent\"}','interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES('m-legacy-dup-req','legacy','completed','claudecode',1,'t0','t0');"
  sql db "INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) VALUES('c-prior-dup','m-legacy-dup-req',1,4,100,'time','test','prior','req-dup-retired','','mcp','','',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('dup-req','m-legacy-dup-req','inline','{\"content\":\"dup intent\"}','interval','{\"seconds\":300}','{\"__wakeup_request_id\":\"req-dup-retired\"}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES('m-legacy-revoked','legacy','completed','claudecode',1,'t0','t0');"
  sql db "INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) VALUES('c-prior-rev','m-legacy-revoked',1,4,100,'time','test','revoked','req-rev','','mcp','revoked','',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('revoked-src','m-legacy-revoked','inline','{\"content\":\"do not resurrect\"}','interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES('m-legacy-fired-rep','legacy','completed','claudecode',1,'t0','t0');"
  sql db "INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) VALUES('c-prior-fired','m-legacy-fired-rep',1,4,100,'time','test','fired','req-fired','','mcp','','',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('fired-rep-src','m-legacy-fired-rep','inline','{\"content\":\"do not resurrect fired\"}','interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) VALUES('m-legacy-ui-cancel','legacy','awaiting_user','claudecode',1,'t0','t0');"
  sql db "INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) VALUES('c-ui-cancel','m-legacy-ui-cancel',1,1,CAST(?1 AS INTEGER),'time','test','armed','req-ui-cancel','','mcp','','',1,'t0','t0');" #[s!"{now + 600}"]
  sql db "INSERT INTO automations VALUES('ui-cancel-src','m-legacy-ui-cancel','inline','{\"content\":\"do not resurrect cancelled\"}','interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,terminal_reason,backend,run_generation,created_at,updated_at) VALUES('m-legacy-goal-stop','legacy','interrupted','remote_goal_stopped','claudecode',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('goal-stop-src','m-legacy-goal-stop','inline','{\"content\":\"do not resurrect goal stop\"}','interval','{\"seconds\":300}','{}','after_first_fire','keep','scheduler',1);"
  sql db "INSERT INTO missions(id,title,status,terminal_reason,backend,run_generation,created_at,updated_at) VALUES('m-legacy-tagged-stop','legacy','interrupted','hosted_stop','claudecode',1,'t0','t0');"
  sql db "INSERT INTO automations VALUES('tagged-stop-src','m-legacy-tagged-stop','inline','{\"content\":\"do not resurrect tagged stop\"}','interval','{\"seconds\":300}','{\"__wakeup_request_id\":\"req-tagged-stop\",\"__wakeup_run_generation\":\"1\"}','after_first_fire','keep','scheduler',1);"
  sql db ("CREATE TRIGGER reject_legacy_insert BEFORE INSERT ON mission_continuations " ++
    "WHEN NEW.id='leg-auto-bad-insert' BEGIN SELECT RAISE(ABORT,'fixture insert failure'); END;")
  sql db ("CREATE TRIGGER reject_legacy_retirement BEFORE UPDATE ON automations " ++
    "WHEN OLD.id='bad-retire' BEGIN SELECT RAISE(IGNORE); END;")
  let totalSkippedActive := unsupported.size + 8
  check ((← migrateLegacyAutomations store now) == supported.size && (← migrateLegacyAutomations store now) == 0)
    "only supported, fully written sources migrate, once"
  let .ok (.ok _) ← actOnContinuation store "c-ui-cancel" "cancel" "t1" now
    | throw (IO.userError "ui cancel continuation failed")
  check ((← migrateLegacyAutomations store (now + 5)) == 0 &&
    (← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-legacy-ui-cancel' AND phase=1;" #[]) == "0")
    "UI per-item cancel does not resurrect an unmigrated legacy automation"
  check ((← cellOf db "SELECT COUNT(*) FROM automations WHERE active=1 AND id NOT IN ('valid','valid-recur','valid-job','valid-wakeup-meta','valid-gen0','dup-req');" #[]) == s!"{totalSkippedActive}")
    "unsupported triggers, unsupported intent, archived/client missions, fenced/stale metadata, cancelled/revoked/fired rows, and failed writes retain their active source"
  check ((← cellOf db "SELECT active FROM automations WHERE id='dup-req';" #[]) == "0" &&
    (← cellOf db "SELECT status FROM missions WHERE id='m-legacy-dup-req';" #[]) == "completed")
    "duplicate already-retired request_id retires legacy row without un-completing mission"
  check ((← cellOf db "SELECT run_generation FROM missions WHERE id='m-legacy-valid-wakeup-meta';" #[]) == "3" &&
    (← cellOf db "SELECT run_generation FROM missions WHERE id='m-legacy-valid-gen0';" #[]) == "1")
    "migrating legacy wakeups syncs missions.run_generation from both MAX(mission_runs.generation) and stored 0"
  check ((← cellOf db "SELECT COUNT(*) FROM missions WHERE id LIKE 'm-legacy-%' AND status='completed';" #[]) == s!"{unsupported.size + 5}")
    "skipped rows, duplicate retirements, and failed writes do not park completed owning missions"
  check ((← cellOf db "SELECT status FROM missions WHERE id='m-legacy-archived';" #[]) == "acknowledged")
    "archived missions stay acknowledged during legacy migration"
  check ((← cellOf db "SELECT group_concat(id || ':' || trigger_kind || ':' || prompt || ':' || stop_after_first || ':' || recurrence || ':' || request_id || ':' || run_generation, '|') FROM (SELECT * FROM mission_continuations WHERE source='legacy-automations-migration' ORDER BY id);" #[]) ==
    "leg-auto-valid:time:legacy intent:1::legacy-automation:valid:1|leg-auto-valid-gen0:time:pre-run wakeup:1::req-gen0:1|leg-auto-valid-job:durable_job_terminal:job intent:1::legacy-automation:valid-job:1|leg-auto-valid-recur:time:recurring intent:0:interval:300:legacy-automation:valid-recur:1|leg-auto-valid-wakeup-meta:time:meta wakeup:1::req-meta-1:3")
    "supported legacy one-shot, recurring, durable-job, and __wakeup_* automations preserve exact intent and run generation"
  -- Verify a migrated gen=0 wakeup survives a scheduler tick without being killed as stale_run_generation.
  let gen0Fired ← IO.mkRef false
  let gen0Launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
    if mr.id == "m-legacy-valid-gen0" then gen0Fired.set true
    return true
  discard <| tickContinuationScheduler store none none none (← newRemoteJobSupervisor) none "/tmp" (some gen0Launch) (some (now + 305))
  check (← gen0Fired.get) "migrated gen=0 legacy wakeup fires on tick instead of being retired as stale_run_generation"
  -- Single-column `command_source` legacy schema: non-inline `"type"` stays intact, inline migrates.
  let singleRoot := s!"/tmp/orb-wakeup-singlecmd-{← newUuidV4}"
  try
    let .ok singleStore ← openCoreStore singleRoot | throw (IO.userError "single-cmd store open")
    try
      let sdb := singleStore.missionsDb
      sql sdb "CREATE TABLE automations(id TEXT PRIMARY KEY,mission_id TEXT,command_source TEXT,trigger_type TEXT,trigger_data TEXT,stop_policy TEXT,active INTEGER);"
      sql sdb "INSERT INTO missions(id,title,status,backend,created_at,updated_at) VALUES('m-sc-bad','legacy','completed','claudecode','t0','t0');"
      sql sdb "INSERT INTO automations VALUES('sc-bad','m-sc-bad','{\"type\":\"library\",\"content\":\"do not flatten\"}','interval','{\"seconds\":300}','after_first_fire',1);"
      sql sdb "INSERT INTO missions(id,title,status,backend,created_at,updated_at) VALUES('m-sc-ok','legacy','completed','claudecode','t0','t0');"
      sql sdb "INSERT INTO automations VALUES('sc-ok','m-sc-ok','{\"type\":\"inline\",\"content\":\"inline ok\"}','interval','{\"seconds\":300}','after_first_fire',1);"
      check ((← migrateLegacyAutomations singleStore now) == 1) "single-column command_source migrates only inline type"
      check ((← cellOf sdb "SELECT active FROM automations WHERE id='sc-bad';" #[]) == "1" &&
        (← cellOf sdb "SELECT status FROM missions WHERE id='m-sc-bad';" #[]) == "completed")
        "single-column non-inline command_source leaves source and mission intact"
    finally
      closeCoreStore singleStore
  finally
    IO.FS.removeDirAll singleRoot

private def verifyProductionLocalFailure (store : CoreStore) (sup : RemoteJobSupervisor)
    (root : String) (due : UInt64) : IO Unit := do
  let db := store.missionsDb
  -- A stored native session makes the real launcher advance the generation
  -- before it discovers the deliberately missing CLI.
  sql db ("INSERT INTO missions(id,title,status,backend,session_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-real-local','wakeup','interrupted',?1,'old-fixture-session',1,'t0','t0');") #[s!"missing-cli-{← newUuidV4}"]
  let .ok _ ← registerContinuation store
    { id := "c-real-local", missionId := "m-real-local", requestId := "real-local", prompt := "retry me",
      reason := "test", source := "mcp", triggerKind := "time", dueEpoch := due } (due - 1) "t0"
    | throw (IO.userError "production local continuation registration")
  let warmMgr ← OrbBin.ClaudeControl.newWarmHarnessManager
  let app : CoreAppState := {
    cfg := { workingDir := root }, store, searchIdx? := none, managedRef := ← IO.mkRef {},
    chainsRef := ← IO.mkRef #[], proxyCooldownsRef := ← IO.mkRef #[], seqRef := ← IO.mkRef 0,
    warmMgr? := some warmMgr, remoteSup? := some sup }
  let tick := fun now => tickContinuationScheduler store none none none sup none root (some (launchLocalWakeup app)) (some now)
  let state := cellOf db ("SELECT c.phase||':'||c.run_generation||':'||c.error||':'||m.status||':'||m.run_generation " ++
    "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE c.id='c-real-local';") #[]
  discard <| tick due
  check ((← state) == "1:2:launch_retry:1:interrupted:2") "real failed launch advances the generation and re-arms once"
  check ((← cellOf db ("SELECT execution_state||':'||terminal_reason||':'||owner_actor_id||':'||scope_unit " ++
    "FROM mission_runs WHERE mission_id='m-real-local' AND generation=2;") #[]) ==
    "terminal:launch_failed:local-core:local-run:m-real-local:2")
    "the failed local launch leaves a durable terminal run for its generation"
  check ((← warmMgr.launchGenerations.get).get? "m-real-local" == none)
    "real failed launch clears its launch-generation slot"
  discard <| tick (due + 59)
  check ((← state) == "1:2:launch_retry:1:interrupted:2") "real retry respects its deadline"
  discard <| tick (due + 60)
  discard <| tick (due + 60)
  check ((← state) == "1:3:launch_retry:2:interrupted:3") "the real launcher retries once at the deadline"
  check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-real-local' AND event_type='user_message';" #[]) == "1")
    "real retries do not duplicate the wake-up prompt"
  -- Replacing a re-armed wake-up clears its prior launch_retry count so the replacement
  -- gets its own transcript entry and full bounded retry budget.
  let repDue := due + 500
  let .ok repId ← registerContinuation store
    { id := "c-real-local-rep", missionId := "m-real-local", requestId := "real-local-rep", prompt := "fresh replacement",
      reason := "test", source := "mcp", triggerKind := "time", dueEpoch := repDue } (due + 61) "t1"
    | throw (IO.userError "production local continuation replacement")
  check (repId == "c-real-local") "time replacement reuses the armed row"
  check ((← cellOf db "SELECT error || ':' || dispatch_job_id FROM mission_continuations WHERE id='c-real-local';" #[]) == ":")
    "replacing a failed wake-up clears prior retry state"
  discard <| tick repDue
  check ((← state) == "1:4:launch_retry:1:interrupted:4") "replaced wake-up starts from launch_retry:1 after generation advance"
  check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-real-local' AND event_type='user_message';" #[]) == "2")
    "replaced wake-up records its own user_message once"
  -- Bounded retries through the real production launcher: never spin infinitely.
  let mut t := repDue
  for _ in [0:maxWakeupLaunchTries + 2] do
    t := t + 1000
    discard <| tick t
  check ((← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id='c-real-local';" #[]) == "4:launch_failed")
    "real production launcher bounds retries and retires as launch_failed"
  check ((← cellOf db "SELECT status FROM missions WHERE id='m-real-local';" #[]) == "interrupted")
    "exhausted production local failures never strand a ghost-active mission"
  -- Successful SQL execution without a durable run must not publish the
  -- generation or release the corresponding claim to a harness.
  sql db ("INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) " ++
    "VALUES('m-run-write','wakeup','interrupted',?1,1,'t0','t0');") #[s!"missing-cli-{← newUuidV4}"]
  sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,request_id) " ++
    "VALUES('c-run-write','m-run-write',1,2,'run-write');")
  let some mr ← getMission? store "m-run-write" | throw (IO.userError "missing run-write mission")
  let attempt := launchLocalWakeup app mr "run write" (some "old-fixture-session") ⟨"c-run-write","run-write",1,#[]⟩
  sql db ("CREATE TRIGGER ignore_local_run BEFORE INSERT ON mission_runs " ++
    "WHEN NEW.mission_id='m-run-write' BEGIN SELECT RAISE(IGNORE); END;")
  check (!(← attempt)) "an ignored run insert rejects the launch"
  sql db "DROP TRIGGER ignore_local_run;"
  check ((← cellOf db ("SELECT m.status||':'||m.run_generation||':'||c.phase||':'||c.run_generation " ++
    "FROM missions m JOIN mission_continuations c ON m.id=c.mission_id WHERE m.id='m-run-write';") #[]) ==
    "interrupted:1:2:1" && (← warmMgr.launchGenerations.get).get? "m-run-write" == none)
    "missing run rolls back claim and owner before registration"
  check (!(← attempt)) "retry reaches the deliberately missing CLI"
  check ((← cellOf db "SELECT execution_state||':'||terminal_reason FROM mission_runs WHERE mission_id='m-run-write';" #[]) ==
    "terminal:launch_failed") "the same claim can try again after rollback"
  check (!(← attempt) && (← cellOf db "SELECT COUNT(*) FROM mission_runs WHERE mission_id='m-run-write';" #[]) == "1")
    "an old claim cannot start another generation"
  -- Proxied local failure: blocking `codex-home/<id>` with a regular file forces a pre-spawn
  -- exception AFTER `mintMissionProxyToken`, verifying exception handling and token revocation.
  let prevPort ← sup.boundPortRef.get
  sup.boundPortRef.set 18080
  try
    sql db ("INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) " ++
      "VALUES('m-real-proxy-fail','wakeup','awaiting_user','codex',1,'t0','t0');")
    IO.FS.createDirAll s!"{store.rootDir}/core-turns/codex-home"
    IO.FS.writeFile s!"{store.rootDir}/core-turns/codex-home/m-real-proxy-fail" "block-dir"
    let .ok _ ← registerContinuation store
      { id := "c-real-proxy-fail", missionId := "m-real-proxy-fail", requestId := "real-proxy-fail", prompt := "proxy fail",
        reason := "test", source := "mcp", triggerKind := "time", dueEpoch := t + 10 } t "t0"
      | throw (IO.userError "proxied local failure registration")
    discard <| tick (t + 10)
    check ((← cellOf db "SELECT c.phase||':'||c.run_generation||':'||c.error||':'||m.status||':'||m.run_generation FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE c.id='c-real-proxy-fail';" #[]) == "1:2:launch_retry:1:interrupted:2")
      "proxied pre-spawn setup exception settles mission and re-arms once"
    check ((← cellOf db "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id='m-real-proxy-fail' AND revoked=0;" #[]) == "0" &&
      (← cellOf db "SELECT COUNT(*) FROM mission_proxy_tokens WHERE mission_id='m-real-proxy-fail' AND revoked=1;" #[]) == "1")
      "proxied failed launch revokes its minted mission proxy token"
  finally
    sup.boundPortRef.set prevPort
  -- Job-wakeup replacement updates legacy `trigger_kind='job'` to `'durable_job_terminal'`.
  sql db ("INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) " ++
    "VALUES('m-job-kind','wakeup','awaiting_user','claudecode',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-job-kind", missionId := "m-job-kind", requestId := "job-kind-1", prompt := "old",
      reason := "test", source := "mcp", triggerKind := "job", jobId := "job-kind-id", dueEpoch := t + 5000 } t "t0"
    | throw (IO.userError "job-kind initial registration")
  let .ok _ ← registerContinuation store
    { id := "c-job-kind-2", missionId := "m-job-kind", requestId := "job-kind-2", prompt := "new",
      reason := "test", source := "mcp", triggerKind := "durable_job_terminal", jobId := "job-kind-id", dueEpoch := t + 5000 } t "t1"
    | throw (IO.userError "job-kind replacement registration")
  check ((← cellOf db "SELECT trigger_kind || ':' || error FROM mission_continuations WHERE id='c-job-kind';" #[]) == "durable_job_terminal:")
    "replacing a job wake-up updates trigger_kind to durable_job_terminal"
  -- Production launcher with Stop race through `tickContinuationScheduler`.
  sql db ("INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) " ++
    "VALUES('m-real-stop','wakeup','awaiting_user',?1,1,'t0','t0');") #[s!"missing-cli-{← newUuidV4}"]
  let .ok _ ← registerContinuation store
    { id := "c-real-stop", missionId := "m-real-stop", requestId := "real-stop", prompt := "stopped before launch",
      reason := "test", source := "mcp", triggerKind := "time", dueEpoch := t + 20 } t "t0"
    | throw (IO.userError "production stop-race registration")
  let stopBeforeProdLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt sid? claim => do
    let .ok _ ← hostedStop store mr.id "t-stop" | throw (IO.userError "production stop-race hostedStop")
    launchLocalWakeup app mr prompt sid? claim
  discard <| tickContinuationScheduler store none none none sup none root (some stopBeforeProdLaunch) (some (t + 20))
  check ((← cellOf db "SELECT status || ':' || terminal_reason FROM missions WHERE id='m-real-stop';" #[]) == "interrupted:hosted_stop" &&
    (← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id='c-real-stop';" #[]) == "4:wakeup_claim_fenced" &&
    (← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-real-stop' AND event_type='error';" #[]) == "0")
    "fenced production launch through scheduler preserves hosted_stop, retires claim fenced, and emits no spurious error"
  -- Archived (acknowledged) mission wake-ups are retired as owner_terminal, never woken.
  sql db ("INSERT INTO missions(id,title,status,backend,run_generation,created_at,updated_at) " ++
    "VALUES('m-arch-wake','wakeup','acknowledged',?1,1,'t0','t0');") #[s!"missing-cli-{← newUuidV4}"]
  sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
    "VALUES('c-arch-wake','m-arch-wake',1,1,CAST(?1 AS INTEGER),'time','test','do not wake','c-arch-wake','','mcp','','',1,'t0','t0');") #[s!"{t + 20}"]
  discard <| tick (t + 20)
  check ((← cellOf db "SELECT status FROM missions WHERE id='m-arch-wake';" #[]) == "acknowledged" &&
    (← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id='c-arch-wake';" #[]) == "4:owner_terminal")
    "archived mission wake-ups are retired without waking or retry-spinning"
  let archArm ← registerContinuation store
    { id := "c-arch-arm", missionId := "m-arch-wake", requestId := "arch-arm", prompt := "no",
      reason := "test", source := "mcp", triggerKind := "time", dueEpoch := t + 100 } t "t0"
  check (match archArm with | .error "continuation_arm_rejected" => true | _ => false)
    "registerContinuation refuses to arm a wake-up on an archived mission"
  -- Client-placed missions must never be claimed or executed on the Core API host,
  -- nor starve hosted wakeups behind the bounded 256-row scheduler page.
  for ci in [0:260] do
    let cmid := s!"m-client-wake-{ci}"
    let ccid := s!"c-client-wake-{ci}"
    sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) " ++
      "VALUES(?1,'wakeup','awaiting_user','claudecode','client',1,'t0','t0');") #[cmid]
    sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
      "VALUES(?1,?2,1,1,CAST(?3 AS INTEGER),'time','test','run on client',?1,'','mcp','','',1,'t0','t0');") #[ccid, cmid, s!"{t - 100}"]
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) " ++
    "VALUES('m-hosted-unstarved','wakeup','awaiting_user','claudecode','managed',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-hosted-unstarved", missionId := "m-hosted-unstarved", requestId := "hosted-unstarved", prompt := "hosted fires",
      reason := "test", source := "mcp", triggerKind := "time", dueEpoch := t + 20 } t "t0"
    | throw (IO.userError "hosted unstarved wake-up registration")
  let hostedFired ← IO.mkRef false
  let countHostedLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
    if mr.id == "m-hosted-unstarved" then hostedFired.set true
    return true
  discard <| tickContinuationScheduler store none none none sup none root (some countHostedLaunch) (some (t + 20))
  check (← hostedFired.get) "hosted wakeups are not starved behind >256 due client-placed continuations"
  check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE id LIKE 'c-client-wake-%' AND phase=1;" #[]) == "260")
    "client-placed mission wake-ups are never claimed or executed on the Core host"
  let hasSubstr := fun (s sub : String) => (s.splitOn sub).length > 1
  -- Wire contract: job wake-ups serialize `"trigger":"job"` and `"next_at":null` in both endpoints.
  check (renderContinuationNextAtJson "durable_job_terminal" (t + 86400) == "null" &&
    renderContinuationApiTrigger "durable_job_terminal" == "job")
    "durable_job_terminal continuations render next_at as null and wire trigger as job"
  let .ok cJson ← continuationJsonForMission store "m-job-kind" | throw (IO.userError "continuationJsonForMission failed")
  check (hasSubstr cJson "\"trigger\":\"job\"" && hasSubstr cJson "\"next_at\":null" && !hasSubstr cJson "durable_job_terminal")
    "continuationJsonForMission preserves the client UI wire contract for durable_job_terminal"
  let .ok listJson ← listMissionsJson store | throw (IO.userError "listMissionsJson failed")
  check (hasSubstr listJson "\"id\":\"c-job-kind\"" && !hasSubstr listJson "\"trigger\":\"durable_job_terminal\"")
    "listMissionsJson preserves the client UI wire contract for durable_job_terminal"
  -- `child_mission_terminal` wake-ups fire for remote/hosted parents as soon as the child settles.
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) " ++
    "VALUES('m-parent-remote','parent','awaiting_user','opencode','managed',1,'t0','t0');")
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-child-remote','child','active','opencode','managed','m-parent-remote',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-child-remote", missionId := "m-parent-remote", requestId := "notify-parent:m-child-remote",
      prompt := "child done", reason := "child_mission_completed", source := "notify-parent",
      triggerKind := "child_mission_terminal", jobId := "m-child-remote", dueEpoch := t + 86400 } t "t0"
    | throw (IO.userError "child_mission_terminal registration")
  let childParentFired ← IO.mkRef false
  let countChildParentLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
    if mr.id == "m-parent-remote" then childParentFired.set true
    return true
  discard <| tickContinuationScheduler store none none none sup none root (some countChildParentLaunch) (some (t + 5))
  check (!(← childParentFired.get)) "child_mission_terminal does not fire while child mission is active"
  sql db "UPDATE missions SET status='awaiting_user', updated_at='t1' WHERE id='m-child-remote';"
  discard <| tickContinuationScheduler store none none none sup none root (some countChildParentLaunch) (some (t + 6))
  check (← childParentFired.get) "child_mission_terminal fires once child mission settles to awaiting_user"
  -- `child_mission_terminal` also wakes a remote parent immediately when a child stops with `interrupted` (e.g. `remote_quota`).
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) " ++
    "VALUES('m-parent-int','parent-int','awaiting_user','opencode','managed',1,'t0','t0');")
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-child-int','child-int','active','codex','managed','m-parent-int',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-child-int", missionId := "m-parent-int", requestId := "notify-parent:m-child-int",
      prompt := "child interrupted", reason := "child_mission_completed", source := "notify-parent",
      triggerKind := "child_mission_terminal", jobId := "m-child-int", dueEpoch := t + 86400 } t "t0"
    | throw (IO.userError "child_mission_terminal interrupted registration")
  let childIntParentFired ← IO.mkRef false
  let countChildIntLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
    if mr.id == "m-parent-int" then childIntParentFired.set true
    return true
  sql db "UPDATE missions SET status='interrupted', terminal_reason='remote_quota', updated_at='t1' WHERE id='m-child-int';"
  discard <| tickContinuationScheduler store none none none sup none root (some countChildIntLaunch) (some (t + 6))
  check (← childIntParentFired.get) "child_mission_terminal fires once child mission settles to interrupted"
  -- Client-placed parent with `child_mission_terminal` is exposed via `/api/control/local-wakeups` and claimed atomically.
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,working_directory,owner_user_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-parent-client','local-parent','awaiting_user','opencode','client','/tmp/local-ws','admin',1,'t0','t0');")
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-child-for-client','child','active','opencode','managed','m-parent-client',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-child-client", missionId := "m-parent-client", requestId := "notify-parent:m-child-for-client",
      prompt := "local child done", reason := "child_mission_completed", source := "notify-parent",
      triggerKind := "child_mission_terminal", jobId := "m-child-for-client", dueEpoch := t + 86400 } t "t0"
    | throw (IO.userError "client child_mission_terminal registration")
  let .ok _ ← registerContinuation store
    { id := "c-client-discard", missionId := "m-parent-client", requestId := "req-client-discard",
      prompt := "discard me", reason := "test", source := "mcp",
      triggerKind := "time", jobId := "", dueEpoch := t + 9000 } t "t0"
    | throw (IO.userError "client discard registration")
  sql db "INSERT OR IGNORE INTO users(id,username,password_hash,role) VALUES('admin','admin','synthetic-hash','admin');"
  let localApp : CoreAppState := { app with bootstrapAdminId := "admin", cfg := { app.cfg with devMode := true } }
  let dispatchLocalReq := fun (method target : String) (nowTs : UInt64) => do
    let raw := s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    let .ok req := parseRequest raw.toUTF8 none
      | throw (IO.userError s!"failed to parse test request {method} {target}")
    dispatchCoreRequest localApp req nowTs
  let rNotDue ← dispatchLocalReq "POST" "/api/control/local-wakeups/c-child-client/claim" (t + 6)
  check (match rNotDue with | .ok resp => resp.status == 409 | .error _ => false)
    "client local-wakeups claim rejects child_mission_terminal while child is active"
  sql db "UPDATE missions SET status='awaiting_user', updated_at='t2' WHERE id='m-child-for-client';"
  let rList ← dispatchLocalReq "GET" "/api/control/local-wakeups" (t + 7)
  let listBody := match rList with | .ok resp => String.fromUTF8! resp.body | .error _ => ""
  check (hasSubstr listBody "\"id\":\"c-child-client\"" && hasSubstr listBody "\"due\":true")
    "GET /api/control/local-wakeups reports due=true once child settles"
  let rClaim1 ← dispatchLocalReq "POST" "/api/control/local-wakeups/c-child-client/claim" (t + 7)
  check (match rClaim1 with | .ok resp => resp.status == 200 | .error _ => false)
    "POST /api/control/local-wakeups/:id/claim succeeds once child settles"
  let rClaim2 ← dispatchLocalReq "POST" "/api/control/local-wakeups/c-child-client/claim" (t + 7)
  check (match rClaim2 with | .ok resp => resp.status == 409 | .error _ => false)
    "second POST /api/control/local-wakeups/:id/claim is rejected with 409"
  let rDiscard ← dispatchLocalReq "POST" "/api/control/local-wakeups/c-client-discard/discard" (t + 7)
  check (match rDiscard with | .ok resp => resp.status == 200 | .error _ => false)
    "POST /api/control/local-wakeups/:id/discard cancels armed client continuation"
  -- Client-placed parent also sees `due:true` and can claim when child settles to `interrupted`.
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-child-client-int','child-int','interrupted','codex','managed','m-parent-client',1,'t0','t2');")
  let .ok _ ← registerContinuation store
    { id := "c-child-client-int", missionId := "m-parent-client", requestId := "notify-parent:m-child-client-int",
      prompt := "local child interrupted", reason := "child_mission_completed", source := "notify-parent",
      triggerKind := "child_mission_terminal", jobId := "m-child-client-int", dueEpoch := t + 86400 } t "t0"
    | throw (IO.userError "client child_mission_terminal interrupted registration")
  let rListInt ← dispatchLocalReq "GET" "/api/control/local-wakeups" (t + 8)
  let listIntBody := match rListInt with | .ok resp => String.fromUTF8! resp.body | .error _ => ""
  check (hasSubstr listIntBody "\"id\":\"c-child-client-int\"" && hasSubstr listIntBody "\"due\":true")
    "GET /api/control/local-wakeups reports due=true once child settles to interrupted"
  let rClaimInt ← dispatchLocalReq "POST" "/api/control/local-wakeups/c-child-client-int/claim" (t + 8)
  check (match rClaimInt with | .ok resp => resp.status == 200 | .error _ => false)
    "POST /api/control/local-wakeups/:id/claim succeeds once child settles to interrupted"
  -- An archived child settles its parent's `child_mission_terminal` wake-up.
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) " ++
    "VALUES('m-parent-arch','parent-arch','awaiting_user','opencode','managed',1,'t0','t0');")
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-child-arch','child-arch','active','opencode','managed','m-parent-arch',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-child-arch", missionId := "m-parent-arch", requestId := "notify-parent:m-child-arch",
      prompt := "child archived", reason := "child_mission_completed", source := "notify-parent",
      triggerKind := "child_mission_terminal", jobId := "m-child-arch", dueEpoch := t + 86400 } t "t0"
    | throw (IO.userError "child_mission_terminal archived registration")
  let archParentFired ← IO.mkRef false
  let countArchParentLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
    if mr.id == "m-parent-arch" then archParentFired.set true
    return true
  sql db "UPDATE missions SET status='archived', updated_at='t1' WHERE id='m-child-arch';"
  discard <| tickContinuationScheduler store none none none sup none root (some countArchParentLaunch) (some (t + 9))
  check (← archParentFired.get) "child_mission_terminal fires once the child is archived"
  -- A terminal or archived direct child holding an armed wake-up (even far in the future) is
  -- settled `owner_terminal` on the next tick and never keeps its parent live.
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,run_generation,created_at,updated_at) " ++
    "VALUES('m-parent-dead','parent-dead','awaiting_user','opencode','managed',1,'t0','t0');")
  let deadChildren := #["acknowledged", "archived", "cancelled", "failed", "completed"]
  for idx in [0:deadChildren.size] do
    let st := deadChildren[idx]!
    let reason := if st == "completed" then "remote_goal_complete" else ""
    sql db ("INSERT INTO missions(id,title,status,terminal_reason,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
      "VALUES(?1,'dead-child',?2,?3,'opencode','managed','m-parent-dead',1,'t0','t0');") #[s!"m-dead-child-{idx}", st, reason]
    sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
      "VALUES(?1,?2,1,1,CAST(?3 AS INTEGER),'time','test','never',?1,'','mcp','','',1,'t0','t0');")
      #[s!"c-dead-child-{idx}", s!"m-dead-child-{idx}", s!"{t + 86400}"]
  let deadCount : Unit → IO (Option Nat) := fun () => do
    let .ok (some body) ← missionDetailJson store "m-parent-dead" | throw (IO.userError "dead parent detail")
    let .ok j := OrbBin.Json.parse body | throw (IO.userError "dead parent detail json")
    return j.fieldNat? "live_children_count"
  check ((← deadCount ()) == some 0) "terminal/archived children holding armed wake-ups are not live"
  discard <| tickContinuationScheduler store none none none sup none root (some countArchParentLaunch) (some (t + 10))
  check ((← cellOf db "SELECT group_concat(phase || ':' || error, ',') FROM (SELECT * FROM mission_continuations WHERE id LIKE 'c-dead-child-%' ORDER BY id);" #[]) ==
      "4:owner_terminal,4:owner_terminal,4:owner_terminal,4:owner_terminal,4:owner_terminal")
    "terminal/archived owners' armed wake-ups settle owner_terminal immediately, before their due time"
  -- Positive: an idle child waiting on an active grandchild keeps its parent live.
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-wait-child','wait-child','awaiting_user','opencode','managed','m-parent-dead',1,'t0','t0');")
  sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,run_generation,created_at,updated_at) " ++
    "VALUES('m-wait-grandchild','wait-grandchild','active','opencode','managed','m-wait-child',1,'t0','t0');")
  let .ok _ ← registerContinuation store
    { id := "c-wait-child", missionId := "m-wait-child", requestId := "notify-parent:m-wait-grandchild",
      prompt := "grandchild done", reason := "child_mission_completed", source := "notify-parent",
      triggerKind := "child_mission_terminal", jobId := "m-wait-grandchild", dueEpoch := t + 86400 } t "t0"
    | throw (IO.userError "grandchild child_mission_terminal registration")
  check ((← deadCount ()) == some 1) "child waiting on an active grandchild counts as live"
  for target in #["completed", "acknowledged", "cancelled", "failed", "archived"] do
    sql db "UPDATE missions SET status=?1 WHERE id='m-wait-grandchild';" #[target]
    check ((← deadCount ()) == some 0) s!"child waiting on a {target} grandchild is not live"
  sql db "DELETE FROM missions WHERE id='m-wait-grandchild';"
  check ((← deadCount ()) == some 0) "child waiting on a deleted grandchild is not live"

/-- Replays the 2026-12-09 coordinator stall (`docs/specs/continuation-drain.md`): a turn
    hangs on a node that is then cordoned while a time wake-up comes due and eleven child
    missions settle. The hung turn is detected after the silence budget, the wake-up parks
    on the cordoned node instead of dispatching there, and once the mission is moved one
    turn delivers the wake-up and all eleven notices. -/
private def verifyBusyMissionDrain : IO Unit := do
  let root := s!"/tmp/orb-wakeup-drain-{← newUuidV4}"
  let t : UInt64 := 1700100000
  let iso := formatEpochIso8601Utc
  try
    let .ok store ← openCoreStore root | throw (IO.userError "drain store open failed")
    try
      let db := store.missionsDb
      let mid := "m-coordinator"
      OrbCore.RemoteFleetAndRelay.ensureDurableJobsTable store
      sql db ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
        "VALUES(?1,'coordinator','active','codex','','','managed','[\"remote-node:uruk\"]',1,1,'t0','t0');") #[mid]
      sql db "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) VALUES('job-hung',?1,'uruk','running','{}',?2,?2);"
        #[mid, iso t]
      sql db "INSERT INTO mission_events(mission_id,event_type,payload,created_at,timestamp) VALUES(?1,'tool_call','{}',?2,?2);" #[mid, iso t]
      let .ok _ ← registerContinuation store
        { id := "c-time", missionId := mid, requestId := "req-time", prompt := "poll the stack",
          reason := "poll", source := "automation-manager", triggerKind := "time", dueEpoch := t + 600 } t "t0"
        | throw (IO.userError "drain time wake-up registration")
      for k in [0:11] do
        let .ok _ ← registerContinuation store
          { id := s!"c-child-{k}", missionId := mid, requestId := s!"notify-parent:m-child-{k}",
            prompt := s!"Child mission `m-child-{k}` has settled.", reason := "child_mission_completed",
            source := "notify-parent", triggerKind := "child_mission_terminal", jobId := s!"m-child-{k}",
            dueEpoch := t + 86400 } t "t0"
          | throw (IO.userError "drain child notice registration")
      -- Two more turns on another node, with nothing scheduled: one is stuck in an open
      -- shell call, the other went silent after a tool result (ashur, 2026-12-09, where the
      -- first-event watchdog never applied because the turn had already written events).
      for (sid, lastKind) in #[("m-open-shell", "tool_call"), ("m-after-result", "tool_result")] do
        sql db ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
          "VALUES(?1,'worker','active','opencode','','','managed','[\"remote-node:ashur\"]',1,1,'t0','t0');") #[sid]
        sql db "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) VALUES(?1,?2,'ashur','running','{}',?3,?3);"
          #[s!"job-{sid}", sid, iso t]
        sql db "INSERT INTO mission_events(mission_id,event_type,payload,created_at,timestamp) VALUES(?1,'tool_call','{}',?2,?2);" #[sid, iso (t + 30)]
        if lastKind == "tool_result" then
          sql db "INSERT INTO mission_events(mission_id,event_type,payload,created_at,timestamp) VALUES(?1,'tool_result','{}',?2,?2);" #[sid, iso (t + 60)]
      let workerStatus := fun (sid : String) =>
        cellOf db "SELECT status || ':' || COALESCE(terminal_reason,'') FROM missions WHERE id=?1;" #[sid]
      let sup ← newRemoteJobSupervisor "wakeup-drain-fixture-secret" false
      let prompts ← IO.mkRef (#[] : Array String)
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun _ prompt _ _ => do
        prompts.modify (·.push prompt)
        return true
      let tick := fun (now : UInt64) =>
        discard <| tickContinuationScheduler store none none none sup none root (some launch) (some now)
      let status := cellOf db "SELECT status || ':' || COALESCE(terminal_reason,'') FROM missions WHERE id=?1;" #[mid]
      let armed := cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=1;" #[mid]
      -- The wake-up is due but the turn is running: it waits, as before.
      tick (t + 1200)
      check ((← status).startsWith "active:") "a running turn keeps an overdue wake-up waiting"
      check ((← workerStatus "m-open-shell").startsWith "active:") "a turn silent for 20 min is left running"
      -- A sign of life inside the budget keeps the turn alive.
      sql db "INSERT INTO mission_events(mission_id,event_type,payload,created_at,timestamp) VALUES(?1,'text_delta','{}',?2,?2);" #[mid, iso (t + 3000)]
      tick (t + 4300)
      check ((← status).startsWith "active:") "a turn that made progress within the budget is not hung"
      -- The node is cordoned while the turn hangs.
      discard <| OrbCore.RemoteFleetAndRelay.setPersistedNodeCordoned store.rootDir "uruk" true
      tick (t + 3000 + 3700)
      check ((← status) == "interrupted:hung_run") "a silent turn past the budget is detected as hung"
      for sid in #["m-open-shell", "m-after-result"] do
        check ((← workerStatus sid) == "interrupted:hung_run")
          s!"{sid}: a silent turn is stopped even with no wake-up waiting, never left `active`"
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-open-shell' AND event_type='error' AND payload LIKE '%tool call that never returned%';" #[]) == "1")
        "the stop names the open tool call"
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-after-result' AND event_type='error' AND payload LIKE '%tool_result%';" #[]) == "1")
        "the stop names the last event"
      check ((← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id='job-hung';" #[]) == "cancel_requested")
        "the hung job's cancellation is persisted"
      check ((← prompts.get).isEmpty) "nothing is launched for a mission pinned to a cordoned node"
      check ((← cellOf db "SELECT COUNT(*) FROM remote_node_jobs WHERE mission_id=?1;" #[mid]) == "1")
        "no job is submitted to the cordoned node"
      check ((← cellOf db "SELECT phase || ':' || error FROM mission_continuations WHERE id='c-time';" #[]) == "1:parked:node_cordoned:uruk")
        "the parked wake-up stays armed with its reason"
      check ((← armed) == "12") "the parked notices all stay armed"
      tick (t + 3000 + 3800)
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='error' AND payload LIKE '%parked:node_cordoned:uruk%';" #[mid]) == "1")
        "the park reason is shown once, not every tick"
      -- The mission is moved off the node (here: to Core); one turn drains everything.
      sql db ("INSERT INTO machine_transfers(id,mission_id,request_key,revision,phase,data,created_at) " ++
        "VALUES('tx-1',?1,'k1',1,'activated','{\"destination\":{\"kind\":\"core\"}}','t1');") #[mid]
      tick (t + 3000 + 3900)
      let launched ← prompts.get
      check (launched.size == 1) "the wake-up and the eleven child notices launch one turn"
      let body := launched[0]!
      check ((body.splitOn "poll the stack").length == 2) "the coalesced turn carries the wake-up prompt"
      check ((List.range 11).all fun k => (body.splitOn s!"`m-child-{k}`").length == 2)
        "the coalesced turn carries every child notice exactly once"
      check ((← armed) == "0") "no continuation is left to drain one interrupt at a time"
      check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id=?1 AND phase=4 AND error='coalesced:c-time';" #[mid]) == "11")
        "the folded notices are retired against the turn that delivered them"
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='user_message';" #[mid]) == "1")
        "one transcript entry for the coalesced turn"
      tick (t + 3000 + 9000)
      check ((← prompts.get).size == 1) "nothing fires again"
    finally
      closeCoreStore store
  finally
    IO.FS.removeDirAll root

/-- Replay the quiet parent, active child and an in-place delta alongside the
    deadlocked shell in verifyBusyMissionDrain. Polling alone never buys time. -/
private def verifySilentWorker : IO Unit := do
  let root := s!"/tmp/orb-silent-worker-{← newUuidV4}"
  let t : UInt64 := 1700100000
  let iso := formatEpochIso8601Utc
  let prev : JobActivitySample := { observed := t, cpuUsec? := some 1000000, transcript := 20 }
  let sample : JobActivitySample := { prev with observed := t + 10, cpuUsec? := some 1250000 }
  check ((sampledWork {} sample).isNone && (sampledWork prev sample).isSome)
    "only a measured CPU delta at or above the threshold counts"
  check ((sampledWork prev { sample with cpuUsec? := some 1249999 }).isNone &&
    (sampledWork prev { sample with cpuUsec? := some 0 }).isNone &&
    (sampledWork prev { sample with observed := t + 20 }).isNone) "noise, resets and late samples"
  check ((sampledWork prev { sample with cpuUsec? := none, transcript := 21 }).isSome)
    "a low-CPU subagent step advances work"
  -- The records `claude -p` 2.1.332 writes when a turn ends with a job still running.
  let replay := fun (lines : Array String) => lines.foldl (init := ((0 : Nat), false)) fun state line =>
    claudeBackground state ((OrbBin.Json.parse line).toOption.getD .null)
  let started := #["{\"type\":\"assistant\",\"message\":{}}",
    "{\"type\":\"system\",\"subtype\":\"background_tasks_changed\",\"tasks\":[{\"task_id\":\"b1\",\"task_type\":\"local_bash\"}]}",
    "{\"type\":\"assistant\",\"message\":{}}", "{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"WAITING\"}"]
  check (replay started == (1, true)) "a finished turn with a running job is waiting"
  check (replay (started.push "{\"type\":\"assistant\",\"parent_tool_use_id\":\"t1\",\"message\":{}}") == (1, true))
    "a subagent record does not reopen the turn"
  check (replay (started.push "{\"type\":\"assistant\",\"parent_tool_use_id\":\"\",\"message\":{}}") == (1, false))
    "an empty parent is the turn itself"
  check (samplePause false false prev == 10 && samplePause true false prev == 60 && samplePause false true prev == 60 &&
    samplePause false false {} == 60) "output outside the transcript slows sampling but never stops it"
  check (replay (started ++ #["{\"type\":\"system\",\"subtype\":\"background_tasks_changed\",\"tasks\":[]}",
      "{\"type\":\"assistant\",\"message\":{}}"]) == (0, false)) "the next turn clears it"
  check (!remoteTurnSilent (t+14399) 3600 14400 t (t+14398) &&
    remoteTurnSilent (t+14400) 3600 14400 t (t+14399)) "busy loop hits the hard deadline"
  try
    let .ok store ← openCoreStore root | throw (IO.userError "silent worker store")
    try
      let db := store.missionsDb
      for mid in #["cpu", "child", "delta", "idle"] do
        sql db "INSERT INTO missions(id,status,placement_job_id,run_generation) VALUES(?1,'active',?1,2);" #[mid]
        sql db "INSERT INTO remote_node_jobs(job_id,mission_id,state,created_at,updated_at) VALUES(?1,?1,'running',?2,?3);"
          #[mid,iso t,iso (t+3699)]
        sql db ("INSERT INTO mission_events(mission_id,event_type,seq,sequence,created_at) " ++
          "VALUES(?1,'text_delta',1,1,?2),(?1,'tool_result',2,2,?2);") #[mid,iso t]
      sql db "UPDATE mission_events SET seq=3,sequence=3,created_at=?1 WHERE mission_id='delta' AND seq=1;" #[iso (t+3600)]
      sql db "INSERT INTO remote_node_jobs(job_id,mission_id,state,created_at) VALUES('old','idle','running',?1);" #[iso t]
      check (!(← noteRemoteJobWork store "idle" "old" (t+3600))) "an old job cannot refresh its replacement"
      check (← noteRemoteJobWork store "cpu" "cpu" (t+3600) true) "persist measured CPU"
      check (← noteRemoteJobWork store "child" "child" (t+3600)) "persist child progress"
      let expired ← interruptHungRemoteTurns store none none none (t+3700) 3600
      check (expired == #["idle"]) "only an idle job expires after one hour"
      check ((← cellOf db "SELECT state FROM remote_node_jobs WHERE job_id='old';") == "running")
        "the exact stale placement is stopped, not its sibling"
      let late ← interruptHungRemoteTurns store none none none (t+7200) 3600
      check (late == #["child","cpu","delta"]) "a stale sample cannot keep a job alive"
      -- Mission a51cdf43: a node from before CPU reporting ran a build and a benchmark for an hour
      -- after the turn's last event. Mission d90160e7: the job was still queued for a slot.
      for (mid, state) in #[("old-node", "running"), ("queued", "queued"), ("waiting", "running"), ("measured-idle", "running")] do
        sql db "INSERT INTO missions(id,status,placement_job_id,run_generation) VALUES(?1,'active',?1,1);" #[mid]
        sql db "INSERT INTO remote_node_jobs(job_id,mission_id,state,created_at) VALUES(?1,?1,?2,?3);" #[mid, state, iso t]
      let quiet : JobActivitySample := { observed := t + 3590, cpuUsec? := some 1000000 }
      let next : JobActivitySample := { quiet with observed := t + 3600 }
      check ((← noteQuietPoll store "old-node" "old-node" "running" { quiet with cpuUsec? := none }
        { next with cpuUsec? := none }).isNone) "an unknown reading is not shown as work"
      check ((← noteQuietPoll store "queued" "queued" "queued" {} { observed := t + 3600 }).isNone) "a queued job shows no work"
      check ((← noteQuietPoll store "waiting" "waiting" "running" quiet next true) == some waitingForBackground)
        "a turn waiting for its background jobs says so"
      check ((← noteQuietPoll store "measured-idle" "measured-idle" "running" quiet next).isNone) "no CPU use is idle"
      check ((← interruptHungRemoteTurns store none none none (t+3700) 3600) == #["measured-idle"])
        "unknown CPU, a queue wait and background jobs are not a hung turn; a measured idle one is"
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='measured-idle' AND event_type='mission_status_changed' AND json_extract(payload,'$.content')='' AND json_extract(payload,'$.reason')='hung_run';") == "1")
        "the status carries the reason and no second message"
      -- A sample right before the cap would keep them alive if it counted as progress.
      let capped : JobActivitySample := { observed := t + 14390 }
      for (mid, waiting) in #[("old-node", false), ("waiting", true)] do
        discard <| noteQuietPoll store mid mid "running" {} capped waiting
      check ((← interruptHungRemoteTurns store none none none (t+14395) 3600).isEmpty) "both live until the cap"
      discard <| noteQuietPoll store "queued" "queued" "queued" {} capped
      check ((← interruptHungRemoteTurns store none none none (t+14400) 3600) == #["old-node","waiting"])
        "unknown CPU and background jobs still end at the four-hour cap; a queue wait does not count"
      -- The same records through the log parser, with and without a Core restart between pages.
      for restart in #[false, true] do
        let mid := s!"replay-{restart}"
        sql db "INSERT INTO missions(id,status,backend,run_generation) VALUES(?1,'active','claudecode',1);" #[mid]
        check (← replayHarnessPages store "claudecode" mid mid (started.map (· ++ "\n")) restart false)
          "the parser loses track of background jobs"
    finally closeCoreStore store
  finally IO.FS.removeDirAll root

private def verifyDecisionUpgrade : IO Unit := do
  let root := s!"/tmp/orb-decision-upgrade-{← newUuidV4}"
  let due : UInt64 := 1700003600
  try
    let .ok old ← openCoreStore root | throw (IO.userError "decision seed")
    try
      let db := old.missionsDb
      sql db "ALTER TABLE mission_continuations DROP COLUMN scheduler_generation;"
      sql db "ALTER TABLE mission_continuations DROP COLUMN scheduler_prompt_after;"
      for key in #["answer","timeout","manual","bound","reserved","client"] do
        sql db ("INSERT INTO missions(id,status,owner_user_id,authority_mode,placement_kind,run_generation) " ++
          "VALUES(?1,'awaiting_user','owner','writer',CASE WHEN ?1='client' THEN 'client' ELSE 'core' END,1);") #[key]
        sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind," ++
          "source,reason,prompt,decision_payload,decision_resolution,dispatch_job_id) " ++
          "VALUES(?1,?1,1,2,1,?1,CASE ?1 WHEN 'timeout' THEN 'decision_timeout' WHEN 'manual' THEN 'time' ELSE 'decision_answer' END," ++
          "'user-decision','user_decision','go',json_object('id',?1,'mission_id',?1),json_object('chosen','go')," ++
          "CASE WHEN ?1='bound' THEN 'job' ELSE '' END);") #[key]
      sql db ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id) " ++
        "VALUES('local-reserved-1','reserved',1,'terminal','local-core');")
      let .ok _ ← appendMissionEvent old "answer" "user_message"
          "{\"content\":\"go\",\"source\":\"wakeup\",\"continuation_id\":\"answer\"}" "t1"
        | throw (IO.userError "pre-upgrade prompt")
    finally closeCoreStore old
    let launched ← IO.mkRef (#[] : Array String)
    for step in [:3] do
      let .ok st ← openCoreStore root | throw (IO.userError "decision reopen")
      try
        let db := st.missionsDb
        let phase := fun id => cellOf db "SELECT phase FROM mission_continuations WHERE id=?1;" #[id]
        if step == 0 then
          sql db ("CREATE TRIGGER fail_recovery BEFORE UPDATE ON mission_continuations WHEN NEW.phase=1 " ++
            "BEGIN SELECT RAISE(ABORT,'crash during recovery'); END;")
          check (!(← fenceInterruptedRemoteSubmissions st).isOk) "upgrade rollback reports failure"
          sql db "DROP TRIGGER fail_recovery;"
          check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE scheduler_generation IS NOT NULL;") == "0")
            "failed recovery leaves legacy claims untouched"
        let .ok () ← fenceInterruptedRemoteSubmissions st | throw (IO.userError "decision fence")
        for key in #["bound","client","manual"] do
          check ((← phase key) == "2") s!"preserve {key}"
        check ((← phase "reserved") == "3") "ambiguous local reservation never replayed"
        if step == 0 then
          let .ok status ← continuationJsonForMission st "reserved" | throw (IO.userError "decision status")
          check (status.contains "decision_delivery_uncertain") "operator can see uncertain delivery"
          let .ok summary ← listMissionsJson st | throw (IO.userError "decision summary")
          check (summary.contains "decision_delivery_uncertain") "mission list shows uncertain delivery"
          let .ok (.ok _) ← actOnContinuation st "reserved" "cancel" "t2" due
            | throw (IO.userError "cannot dismiss warning")
          let .ok dismissed ← continuationJsonForMission st "reserved" | throw (IO.userError "decision dismissal")
          check (!dismissed.contains "decision_delivery_uncertain" && (← phase "reserved") == "3")
            "dismissing the warning does not change delivery state"
          let .ok _ ← OrbCore.SecretAndApproval.requestUserDecision st "reserved" "owner" 1
              (.obj #[("question", .str "Retry?"), ("options", .arr #[.str "yes", .str "no"]),
                ("default_choice", .str "no"), ("reversible", .bool false)]) due
            | throw (IO.userError "uncertain delivery blocked a fresh decision")
          check ((← phase "answer") == "1" && (← phase "timeout") == "1") "unbound decisions rearmed"
          -- Exit before a tick. The next startup must keep the same occurrence.
        else
          let sup ← newRemoteJobSupervisor "decision-test" false
          let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt _ _ => do
            check (prompt == "go") "decision prompt preserved"
            launched.modify (·.push mr.id)
            return true
          discard <| tickContinuationScheduler st none none none sup none root (some launch) (some due)
          check ((← launched.get) == #["answer","timeout"]) "each unbound decision fires once across restarts"
          check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE event_type='user_message';") == "2")
            "pre-upgrade prompt not duplicated"
          check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='reserved' AND trigger_kind='decision_pending' AND phase=1;") == "1")
            "fresh decision remains pending"
      finally closeCoreStore st
  finally IO.FS.removeDirAll root

private def verifyCompletedRetry : IO Unit := do
  let root := s!"/tmp/orb-completed-retry-{← newUuidV4}"
  try
    let .ok first ← openCoreStore root | throw (IO.userError "completed store")
    try
      let db := first.missionsDb
      sql db ("INSERT INTO missions(id,status,run_generation,terminal_reason) VALUES " ++
        "('m','completed',1,''),('goal','completed',1,'remote_goal_complete')," ++
        "('stop','cancelled',1,''),('bad','failed',1,''),('ack','acknowledged',1,'')," ++
        "('bound','failed',1,''),('advanced','failed',2,'');")
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id," ++
        "scheduler_generation,scheduler_prompt_after,prompt,dispatch_job_id) " ++
        "SELECT id,id,run_generation,2,1,id,1,0,'go',CASE WHEN id='bound' THEN 'job' ELSE '' END " ++
        "FROM missions WHERE id IN ('m','goal','stop','bad','ack','bound','advanced');")
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,due_epoch,request_id,trigger_kind,prompt) " ++
        "VALUES('child','m',1,2,'r','child_mission_terminal','notice');")
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt) " ++
        "VALUES('folded','advanced',3,1,2000000000,'original','child_mission_terminal','notice')," ++
        "('replaced-child','advanced',3,1,2000000000,'new','child_mission_terminal','replacement');")
      let .ok _ ← appendMissionEvent first "advanced" "user_message"
          (OrbBin.Json.renderCompact (.obj #[("source", .str "wakeup"), ("continuation_id", .str "advanced"),
            ("wakeup_request_id", .str "advanced"), ("coalesced_continuation_ids", .arr #[.str "folded", .str "replaced-child"]),
            ("coalesced_request_ids", .arr #[.str "original", .str "old"])])) "t1"
        | throw (IO.userError "local wakeup receipt")
      sql db "UPDATE missions SET run_generation=3 WHERE id='advanced';"
      sql db "INSERT INTO missions(id,status,run_generation) VALUES('live','awaiting_user',1);"
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,request_id," ++
        "scheduler_generation,reason,job_id) VALUES " ++
        "('finished','goal',1,2,'finished',1,'remote_goal','')," ++
        "('cancelled','stop',1,2,'cancelled',1,'remote_goal','')," ++
        "('submitted','bad',1,2,'submitted',1,'remote_goal','job-B')," ++
        "('current','live',1,2,'current',1,'remote_goal','');")
    finally closeCoreStore first
    let .ok st ← openCoreStore root | throw (IO.userError "completed reopen")
    try
      let db := st.missionsDb
      for _ in [:2] do
        let .ok () ← fenceInterruptedRemoteSubmissions st | throw (IO.userError "completed startup")
        check ((← cellOf db "SELECT phase FROM mission_continuations WHERE id='folded';") == "4")
          "reserved companion cannot reappear after carry-forward"
        check ((← cellOf db "SELECT phase FROM mission_continuations WHERE id='replaced-child';") == "1")
          "replacement request survives reservation recovery"
        check ((← cellOf db "SELECT phase FROM mission_continuations WHERE id='m';") == "1")
          "ordinary completed owner recovers"
        check ((← cellOf db ("SELECT COUNT(*) FROM mission_continuations WHERE phase=3 " ++
          "AND id IN ('goal','stop','bad','ack');")) == "4") "terminal owners retire"
        check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE phase=2 AND id IN ('bound','advanced');") == "2")
          "bound or advanced claims remain fenced"
        check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE phase=3 AND id IN ('finished','cancelled');") == "2")
          "terminal unbound Goal claims retire"
        check ((← cellOf db "SELECT COUNT(*) FROM mission_continuations WHERE phase=2 AND id IN ('submitted','current');") == "2")
          "submitted and live Goal claims stay with the Goal scheduler"
      let sup ← newRemoteJobSupervisor "completed-test" false
      let prompts ← IO.mkRef (#[] : Array String)
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun _ prompt _ _ => do
        prompts.modify (·.push prompt)
        return (← prompts.get).size > 1
      let tick := fun t => tickContinuationScheduler st none none none sup none root (some launch) (some t)
      discard <| tick 100
      check ((← cellOf db "SELECT error FROM mission_continuations WHERE id='m';") == "launch_retry:1")
        "primary backs off after refusal"
      discard <| tick 101
      discard <| tick 159
      -- A second scan can see a retry after it is claimed but before
      -- launch settlement. Its companion still belongs to the same turn.
      let .ok (.ok _) ← actOnContinuation st "m" "resume" "t2" 160 (some ("m",1)) (scheduler := true)
        | throw (IO.userError "claim primary retry")
      discard <| tick 160
      let .ok () ← fenceInterruptedRemoteSubmissions st | throw (IO.userError "recover primary retry")
      check ((← prompts.get) == #["go\n\nnotice"]) "child must wait for primary retry"
      discard <| tick 160
      discard <| tick 161
      check ((← prompts.get) == #["go\n\nnotice","go\n\nnotice"]) "retry delivers exactly the saved prompt"
      check ((← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='child';") == "4:coalesced:m")
        "retry consumes the recorded child"
      check ((← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m' AND event_type='user_message';") == "1")
        "retry has one transcript entry"
    finally closeCoreStore st
  finally IO.FS.removeDirAll root

private def verifyPlanRetrySlot : IO Unit := do
  let root := s!"/tmp/orb-retry-slot-{← newUuidV4}"
  let due : UInt64 := 1700003600
  try
    let .ok first ← openCoreStore root | throw (IO.userError "retry store")
    try
      let db := first.missionsDb
      sql db "INSERT INTO missions(id,status,run_generation,placement_job_id) VALUES('m','active',7,'job-A');"
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,due_epoch,request_id) " ++
        "VALUES('later','m',7,2000000000,'later');")
      sql db ("INSERT INTO mission_runs(id,mission_id,generation,execution_state,remote_job_id) " ++
        "VALUES('run-A','m',7,'running','job-A');")
      check (← armPlanFailover first "m" "retry original" "t0" due ⟨7, "", "job-A"⟩) "arm plan retry"
      sql db "UPDATE mission_runs SET execution_state='terminal' WHERE id='run-A';"
      sql db "UPDATE missions SET status='awaiting_user' WHERE id='m';"
      let id ← cellOf db "SELECT id FROM mission_continuations WHERE source='google-ai-plan-failover';"
      let requestId ← cellOf db "SELECT request_id FROM mission_continuations WHERE source='google-ai-plan-failover';"
      check (requestId.startsWith "orb-retry:" && requestId != id) "retry carries its own occurrence identity"
      let .ok (.ok _) ← actOnContinuation first id "resume" "t1" due (some (requestId,7)) (scheduler := true)
        | throw (IO.userError "claim plan retry")
    finally closeCoreStore first
    let .ok st ← openCoreStore root | throw (IO.userError "reopen retry store")
    try
      let .ok () ← fenceInterruptedRemoteSubmissions st | throw (IO.userError "retry startup fence")
      let state := cellOf st.missionsDb "SELECT phase||':'||error FROM mission_continuations WHERE source='google-ai-plan-failover';"
      check ((← state) == "1:") "the older timer cannot supersede the interrupted retry"
      let sup ← newRemoteJobSupervisor "retry-test" false
      let prompts ← IO.mkRef (#[] : Array String)
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun _ prompt _ _ => do
        prompts.modify (·.push prompt)
        return false
      discard <| tickContinuationScheduler st none none none sup none root (some launch) (some due)
      check ((← prompts.get) == #["retry original"] && (← state) == "1:launch_retry:1")
        "failed launch of the recovered retry re-arms it independently"
      check ((← cellOf st.missionsDb "SELECT phase||':'||due_epoch FROM mission_continuations WHERE id='later';") == "1:2000000000")
        "the user timer remains armed at its original deadline"
    finally closeCoreStore st
  finally IO.FS.removeDirAll root

private def verifyUnboundClaims : IO Unit := do
  let root := s!"/tmp/orb-wakeup-claims-{← newUuidV4}"
  let due : UInt64 := 1700003600
  try
    let .ok first ← openCoreStore root | throw (IO.userError "claim store")
    try
      for key in #["before","after","local","remote","stale","manual","replaced","decision","retry"] do
        sql first.missionsDb "INSERT INTO missions(id,status,run_generation) VALUES(?1,'awaiting_user',1);" #[key]
        sql first.missionsDb
          ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt) " ++
           "VALUES(?1,?1,1,1,1,?1,?2,'wake up');")
          #[key, if key == "decision" then "decision_answer" else "time"]
        if key == "before" then
          let .ok _ ← appendMissionEvent first key "user_message"
              "{\"content\":\"old\",\"source\":\"wakeup\",\"continuation_id\":\"before\",\"wakeup_request_id\":\"before\"}" "t0"
            | throw (IO.userError "past occurrence")
        let .ok (.ok _) ← actOnContinuation first key "resume" "t1" due (some (key,1)) (scheduler := key != "manual")
          | throw (IO.userError s!"claim {key}")
      for key in #["changed","deleted"] do
        sql first.missionsDb "INSERT INTO missions(id,status,run_generation) VALUES(?1,'awaiting_user',1);" #[key]
        sql first.missionsDb ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,prompt) " ++
          "VALUES(?1,?1,1,1,10,?1,'primary');") #[key]
        let .ok (.ok _) ← actOnContinuation first key "resume" "t1" due (some (key,1)) (scheduler := true)
          | throw (IO.userError "drift claim")
        let .ok _ ← appendMissionEvent first key "user_message"
            (OrbBin.Json.renderCompact (.obj #[("content", .str "primary\n\nold child"), ("source", .str "wakeup"),
              ("continuation_id", .str key), ("wakeup_request_id", .str key),
              ("coalesced_continuation_ids", .arr #[.str (key ++ "-child")]),
              ("coalesced_request_ids", .arr #[.str "old"])])) "t1"
          | throw (IO.userError "drift prompt")
      sql first.missionsDb ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt,job_id) " ++
        "VALUES('changed-child','changed',1,1,1,'new','child_mission_terminal','new child','job');")
      -- Crash either side of prompt append, local generation advance, or remote bind.
      sql first.missionsDb ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt,job_id) " ++
        "VALUES('z-early','after',1,1,0,'req-early','child_mission_terminal','early child','child-c')," ++
        "('prior','after',1,1,2,'req-prior','child_mission_terminal','prior child','child-a')," ++
        "('late','after',1,1,0,'req-late','child_mission_terminal','late child','child-b');")
      let .ok _ ← appendMissionEvent first "after" "user_message"
          (OrbBin.Json.renderCompact (.obj #[("content", .str "wake up\n\nearly child\n\nprior child"), ("source", .str "wakeup"),
            ("continuation_id", .str "after"), ("wakeup_request_id", .str "after"),
            ("coalesced_continuation_ids", .arr #[.str "z-early", .str "prior"]),
            ("coalesced_request_ids", .arr #[.str "req-early", .str "req-prior"])])) "t1"
        | throw (IO.userError "wakeup event")
      let .ok _ ← appendMissionEvent first "retry" "user_message"
          "{\"content\":\"wake up\",\"source\":\"wakeup\",\"continuation_id\":\"retry\",\"wakeup_request_id\":\"retry\"}" "t1"
        | throw (IO.userError "initial wakeup")
      sql first.missionsDb "UPDATE mission_continuations SET phase=1,error='launch_retry:1' WHERE id='retry';"
      let .ok (.ok _) ← actOnContinuation first "retry" "resume" "t2" due (some ("retry",1)) (scheduler := true)
        | throw (IO.userError "retry claim")
      sql first.missionsDb "UPDATE missions SET run_generation=2 WHERE id IN ('local','stale');"
      sql first.missionsDb "UPDATE mission_continuations SET run_generation=2 WHERE id='local';"
      sql first.missionsDb "UPDATE mission_continuations SET dispatch_job_id='bound' WHERE id='remote';"
      sql first.missionsDb ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id) " ++
        "VALUES('later','replaced',1,1,2000000000,'later');")
    finally closeCoreStore first
    let .ok st ← openCoreStore root | throw (IO.userError "reopen claim store")
    try
      let phase := fun id => cellOf st.missionsDb "SELECT phase FROM mission_continuations WHERE id=?1;" #[id]
      check ((← phase "decision") == "2") "opening a store cannot steal a live decision"
      for _ in [:2] do
        let .ok () ← fenceInterruptedRemoteSubmissions st | throw (IO.userError "startup claim fence")
        for id in #["before","after","decision","retry"] do
          check ((← phase id) == "1") s!"recovered {id}"
        for id in #["manual","local","remote"] do
          check ((← phase id) == "2") s!"left bound or manual claim {id}"
        for id in #["stale","replaced"] do
          check ((← phase id) == "3") s!"superseded {id}"
      -- The original child is still eligible but 255 unrelated, stale
      -- timers now sort before it. They occupy page slots without launching.
      sql st.missionsDb "INSERT INTO missions(id,status,run_generation) VALUES('unrelated','awaiting_user',2);"
      sql st.missionsDb ("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<255) " ++
        "INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id) " ++
        "SELECT 'timer-'||i,'unrelated',1,1,1,'request-'||i FROM n;")
      let sup ← newRemoteJobSupervisor "claim-test" false
      let launched ← IO.mkRef (#[] : Array String)
      let delivered ← IO.mkRef (#[] : Array String)
      let replacements ← IO.mkRef (#[] : Array String)
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt _ _ => do
        launched.modify (·.push mr.id)
        if mr.id == "after" then delivered.modify (·.push prompt)
        if mr.id == "changed" || mr.id == "deleted" then replacements.modify (·.push prompt)
        return true
      let tick := tickContinuationScheduler st none none none sup none root (some launch) (some due)
      discard <| tick
      check ((← launched.get).size == 4) "only unbound claims fire once"
      check ((← cellOf st.missionsDb "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='unrelated' AND phase=1;").toNat?.getD 0 > 0)
        "unrelated timers overflowed the first scheduler page"
      for key in #["changed","deleted"] do
        let .ok state ← continuationJsonForMission st key | throw (IO.userError "drift status")
        check ((← phase key) == "3" && state.contains "wakeup_delivery_uncertain")
          "missing or replaced child is visible and cannot replay a stale prompt"
      let .ok summary ← listMissionsJson st | throw (IO.userError "drift summary")
      check (summary.contains "wakeup_delivery_uncertain") "mission list shows uncertain wakeup"
      check ((← delivered.get) == #["wake up\n\nearly child\n\nprior child"] && (← phase "late") == "1" &&
          (← cellOf st.missionsDb "SELECT error FROM mission_continuations WHERE id='z-early';") == "coalesced:after" &&
          (← cellOf st.missionsDb "SELECT error FROM mission_continuations WHERE id='prior';") == "coalesced:after")
        "out-of-page recorded companion delivered exactly once by the recovered turn"
      for id in #["before","after","decision","retry"] do
        check ((← launched.get).contains id && (← cellOf st.missionsDb
          "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND event_type='user_message';" #[id]) == (if id == "before" then "2" else "1"))
          s!"one launch and one prompt for {id}"
      discard <| tick
      discard <| tick
      check ((← replacements.get) == #["new child"] && (← phase "changed") == "3" && (← phase "deleted") == "3")
        "an uncertain primary is never retried, a replacement child is delivered exactly once"
      check ((← delivered.get) == #["wake up\n\nearly child\n\nprior child","late child"] && (← phase "late") == "4")
        "a child becoming due during downtime gets a separate turn once"
      check ((← cellOf st.missionsDb ("SELECT group_concat(body,'|') FROM (SELECT json_extract(payload,'$.content') AS body " ++
        "FROM mission_events WHERE mission_id='after' AND event_type='user_message' ORDER BY seq);")) ==
        String.intercalate "|" (← delivered.get).toList) "saved transcript matches delivered prompts"
    finally closeCoreStore st
  finally IO.FS.removeDirAll root

private def verifyCompanionFencing : IO Unit := do
  let root := s!"/tmp/orb-wakeup-companion-fence-{← newUuidV4}"
  let due : UInt64 := 1700007200
  let sup ← newRemoteJobSupervisor
  try
    let .ok st ← openCoreStore root | throw (IO.userError "companion fence store open")
    try
      let db := st.missionsDb
      -- 1. B-01 & B-02: While primary `p-live` is actively claimed (`phase = 2`) with companion `c-live`:
      --    - concurrent user cancellation on `c-live` loses cleanly (`continuation_cancel_race`),
      --    - concurrent scheduler/snapshot claim (`resume`) on `c-live` loses (`continuation_resume_rejected`),
      --    - an overlapping `tickContinuationScheduler` fires 0 duplicate turns for `c-live`.
      sql db "INSERT INTO missions(id,status,run_generation) VALUES('m-live','awaiting_user',1);"
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt) VALUES " ++
        "('p-live','m-live',1,1,10,'req-p-live','time','primary live')," ++
        "('c-live','m-live',1,1,11,'req-c-live','child_mission_terminal','companion live');")
      let inFlightChecked ← IO.mkRef false
      let deliveredLive ← IO.mkRef (#[] : Array String)
      let launchInFlight : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt _ _ => do
        if mr.id == "m-live" then
          deliveredLive.modify (·.push prompt)
          let cancelRes ← actOnContinuation st "c-live" "cancel" "t1" due
          check (match cancelRes with | .error "continuation_cancel_race" => true | _ => false)
            s!"active phase-2 primary must fence concurrent companion cancel (B-01), got {reprStr cancelRes}"
          let resumeRes ← actOnContinuation st "c-live" "resume" "t1" due (some ("req-c-live", 1)) (scheduler := true)
          check (match resumeRes with | .error "continuation_resume_rejected" => true | _ => false)
            s!"active phase-2 primary must fence overlapping snapshot resume (B-02), got {reprStr resumeRes}"
          let overlapFired ← tickContinuationScheduler st none none none sup none root
            (some fun _ _ _ _ => pure true) (some due)
          check (overlapFired == 0) s!"overlapping scheduler tick must not fire held companion (B-02), got {overlapFired}"
          inFlightChecked.set true
        return true
      let firedLive ← tickContinuationScheduler st none none none sup none root (some launchInFlight) (some due)
      check (firedLive == 1 && (← inFlightChecked.get) &&
        (← deliveredLive.get) == #["primary live\n\ncompanion live"] &&
        (← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='c-live';") == "4:coalesced:p-live")
        "coalesced companion is fenced while in flight and retired once on launch"

      -- 2. B-01 defense-in-depth: `launchLocalWakeup` (and `settleWakeupClaimUnlocked`) refuses a
      --    stale `WakeupClaim` whose companion was already cancelled (`phase = 4, error = 'revoked'`),
      --    without advancing `missions.run_generation`, and transitions the primary to `phase = 3`.
      let warmMgr ← OrbBin.ClaudeControl.newWarmHarnessManager
      let app : CoreAppState := {
        cfg := { workingDir := root }, store := st, searchIdx? := none, managedRef := ← IO.mkRef {},
        chainsRef := ← IO.mkRef #[], proxyCooldownsRef := ← IO.mkRef #[], seqRef := ← IO.mkRef 0,
        warmMgr? := some warmMgr, remoteSup? := some sup }
      sql db ("INSERT INTO missions(id,title,status,backend,session_id,run_generation,created_at,updated_at) " ++
        "VALUES('m-fenced-local','wakeup','awaiting_user',?1,'sess-1',1,'t0','t0');") #[s!"missing-cli-{← newUuidV4}"]
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt,scheduler_generation,scheduler_prompt_after) VALUES " ++
        "('p-fenced','m-fenced-local',1,2,10,'req-p-fenced','time','p',1,0)," ++
        "('c-revoked','m-fenced-local',1,4,11,'req-c-revoked','child_mission_terminal','revoked child',NULL,NULL);")
      sql db "UPDATE mission_continuations SET error='revoked' WHERE id='c-revoked';"
      let some mrFenced ← getMission? st "m-fenced-local" | throw (IO.userError "missing m-fenced-local")
      let staleClaim : WakeupClaim := ⟨"p-fenced", "req-p-fenced", 1, #[("c-revoked", "req-c-revoked")]⟩
      let localAllowed ← launchLocalWakeup app mrFenced "p\n\nrevoked child" (some "sess-1") staleClaim
      check (!localAllowed &&
        (← cellOf db "SELECT run_generation||':'||status FROM missions WHERE id='m-fenced-local';") == "1:awaiting_user")
        "local launch reservation fences a claim whose companion was already cancelled (B-01)"

      -- 3. B-03: A transient failure persisting the first `user_message` on `tries == 0` rolls back
      --    the primary claim (`phase` remains 1, `tries == 0`), launches nothing, and preserves full
      --    companion coalescing + backoff holding once persistence recovers.
      sql db "INSERT INTO missions(id,status,run_generation) VALUES('m-evfail','awaiting_user',1);"
      sql db ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,request_id,trigger_kind,prompt) VALUES " ++
        "('p-ev','m-evfail',1,1,10,'req-p-ev','time','primary ev')," ++
        "('c-ev','m-evfail',1,1,11,'req-c-ev','child_mission_terminal','companion ev');")
      sql db ("CREATE TRIGGER fail_wakeup_user_msg BEFORE INSERT ON mission_events " ++
        "WHEN NEW.mission_id='m-evfail' AND NEW.event_type='user_message' " ++
        "BEGIN SELECT RAISE(ABORT, 'simulated_event_write_failure'); END;")
      let evAttempts ← IO.mkRef (0 : Nat)
      let evDelivered ← IO.mkRef (#[] : Array String)
      let launchEv : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt _ _ => do
        if mr.id == "m-evfail" then
          let n ← evAttempts.modifyGet fun c => (c + 1, c + 1)
          if n == 1 then return false
          evDelivered.modify (·.push prompt)
        return true
      let firedWhileTrigger ← tickContinuationScheduler st none none none sup none root (some launchEv) (some due)
      check (firedWhileTrigger == 0 && (← evAttempts.get) == 0 &&
        (← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='p-ev';") == "1:" &&
        (← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='c-ev';") == "1:" &&
        (← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-evfail' AND event_type='user_message';") == "0")
        "failed first transcript append rolls back claim without launching or advancing tries (B-03)"
      sql db "DROP TRIGGER fail_wakeup_user_msg;"
      -- Next tick: transcript persists durably, launch fails transiently (`n == 1`), primary re-arms `launch_retry:1`,
      -- and companion `c-ev` stays held during backoff instead of firing independently!
      let firedTransient ← tickContinuationScheduler st none none none sup none root (some launchEv) (some due)
      check (firedTransient == 0 && (← evAttempts.get) == 1 &&
        (← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='p-ev';") == "1:launch_retry:1" &&
        (← cellOf db "SELECT phase FROM mission_continuations WHERE id='c-ev';") == "1" &&
        (← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-evfail' AND event_type='user_message';") == "1")
        "recovered transcript append persists once and re-arms primary on transient launch failure"
      let firedDuringBackoff ← tickContinuationScheduler st none none none sup none root (some launchEv) (some (due + 10))
      check (firedDuringBackoff == 0 && (← evAttempts.get) == 1 &&
        (← cellOf db "SELECT phase FROM mission_continuations WHERE id='c-ev';") == "1")
        "companion remains held during primary's retry backoff (B-03)"
      let firedAfterBackoff ← tickContinuationScheduler st none none none sup none root (some launchEv) (some (due + 60))
      check (firedAfterBackoff == 1 && (← evDelivered.get) == #["primary ev\n\ncompanion ev"] &&
        (← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='p-ev';") == "4:" &&
        (← cellOf db "SELECT phase||':'||error FROM mission_continuations WHERE id='c-ev';") == "4:coalesced:p-ev" &&
        (← cellOf db "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-evfail' AND event_type='user_message';") == "1")
        "retry after backoff delivers coalesced bundle once without duplicating transcript"
    finally closeCoreStore st
  finally IO.FS.removeDirAll root

open OrbCore.MissionDependencies OrbBin.Json in
private def verifyMissionDependencies : IO Unit := do
  let root := s!"/tmp/orb-watch-{← newUuidV4}"
  let t : UInt64 := 1700100000
  let some pr := watch? "pr" "org/project" 7 | throw (IO.userError "valid PR rejected")
  let some ci := watch? "ci" "org/project" 99 | throw (IO.userError "valid run rejected")
  for bad in #["../foo", "org/name?url", "org/name#id", "org/name/path", "a/%2F", "a/b:c"] do
    check (watch? "pr" bad 7).isNone "reject URL injection"
  check (decode? ci.key == some ci) "durable watch key round trip"
  check (observe pr (.obj #[("number", .nat 7), ("state", .str "open"), ("merged", .bool false)]) == .pending)
    "open PR cannot release work"
  check (observe pr (.obj #[("number", .nat 7), ("state", .str "closed"), ("merged", .bool true)]) == .ready)
    "merged PR ready"
  check (observe pr (.obj #[("number", .nat 7), ("state", .str "closed"), ("merged", .bool false)]) == .blocked)
    "unmerged PR blocked"
  let result := fun (id : Nat) (c : String) =>
    observe ci (.obj #[("id", .nat id), ("status", .str "completed"), ("conclusion", .str c)])
  check (result 100 "success" == .unavailable && result 99 "failure" == .blocked && result 99 "success" == .ready)
    "only the requested run can succeed"
  try
    let .ok store ← openCoreStore root | throw (IO.userError "dependency store")
    try
      let db := store.missionsDb
      sql db "INSERT INTO users(id,username,password_hash,role) VALUES('u','admin','fixture','admin');"
      for (id, parent, owner) in #[("p","","u"), ("child","p","u"), ("other","p","v")] do
        sql db ("INSERT INTO missions(id,title,status,backend,placement_kind,parent_mission_id,owner_user_id,run_generation,created_at,updated_at) " ++
          "VALUES(?1,?1,'active','codex','managed',?2,?3,1,'t0','t0');") #[id,parent,owner]
      let args := JVal.obj #[("prompt", .str "dependent step"), ("reason", .str "wait")]
      let arm := fun (req : String) (dep : JVal) => manage store "p" "u" req 1 t args dep
      let child := fun (id : String) => JVal.obj #[("kind", .str "mission"), ("mission_id", .str id)]
      let .error _ ← arm "other" (child "other") | throw (IO.userError "foreign child accepted")
      let .ok _ ← arm "child" (child "child") | throw (IO.userError "child watch rejected")
      let gh := JVal.obj #[("kind", .str "ci"), ("repository", .str ci.repo), ("number", .nat ci.number)]
      let .error _ ← arm " " gh | throw (IO.userError "blank request accepted")
      let .ok registered ← arm "check" gh | throw (IO.userError "CI watch rejected")
      let some cid := registered.fieldStr? "continuation_id" | throw (IO.userError "no id")
      let .ok _ ← registerContinuation store
        { id := "timer", missionId := "p", requestId := "timer", triggerKind := "time",
          dueEpoch := t + 10, prompt := "independent", reason := "independent", source := "automation-manager" }
        t (formatEpochIso8601Utc t) | throw (IO.userError "timer registration")
      sql db "UPDATE missions SET status='awaiting_user' WHERE id='p';"
      let sup ← newRemoteJobSupervisor "dependency-test" false
      let prompts ← IO.mkRef (#[] : Array String)
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun _ body _ _ => do
        prompts.modify (·.push body)
        return true
      let tick := fun (now : UInt64) =>
        discard <| tickContinuationScheduler store none none none sup none root (some launch) (some now)
      pollOne store (t + 1) (fun _ => pure .pending)
      tick (t + 11)
      check ((← prompts.get) == #["independent"]) "waiting on CI must not replace the ordinary timer"
      let .error "dependency_pending" ← actOnContinuation store cid "resume" "t1" (t + 61)
        | throw (IO.userError "poll deadline incorrectly released work")
      pollOne store (t + 62) fun _ => do
        let .ok _ ← arm "cancel" (.obj #[("kind", .str "cancel"), ("continuation_id", .str cid)])
          | throw (IO.userError "cancel failed")
        return .ready
      check ((← cellOf db "SELECT phase FROM mission_continuations WHERE id=?1;" #[cid]) == "4")
        "late successful poll cannot revive a cancelled watch"
      sql db "UPDATE missions SET status='blocked' WHERE id='child';"
      sql db "UPDATE mission_continuations SET error='launch_retry:0' WHERE request_id='dependency:child';"
      tick (t + 69)
      check ((← prompts.get) == #["independent"]) "a settled child cannot bypass a quota retry deadline"
      sql db "UPDATE mission_continuations SET error='' WHERE request_id='dependency:child';"
      tick (t + 70)
      tick (t + 71)
      check ((← prompts.get) == #["independent", "dependent step"]) "blocked child wakes parent exactly once"
      let .ok _ ← arm "failure" gh | throw (IO.userError "new CI watch rejected")
      pollOne store (t + 80) (fun _ => pure .blocked)
      tick (t + 81)
      let observed ← prompts.get
      check (observed.size == 3 && observed[2]!.contains "did not succeed" && observed[2]! != "dependent step")
        "failed run sends only a blocker notice"
      sql db "INSERT INTO users(id,username,password_hash,role) VALUES('v','second','fixture','admin');"
      sql db "UPDATE missions SET status='active' WHERE id='p';"
      let .ok _ ← arm "first" gh | throw (IO.userError "first watch rejected")
      pollOne store (t + 90) (fun _ => pure .ready)
      check ((← cellOf db "SELECT trigger_kind FROM mission_continuations WHERE request_id='dependency:first';") == "dependency_ready")
        "an active owner can have a ready watch"
      let .ok _ ← arm "shared" gh | throw (IO.userError "replacement rejected")
      check ((← cellOf db "SELECT count(*) FROM mission_continuations WHERE phase=1 AND trigger_kind='dependency_ready';") == "0")
        "replacement removes the ready result"
      pollOne store (t + 91) (fun _ => pure .ready)
      check ((← cellOf db "SELECT trigger_kind FROM mission_continuations WHERE request_id='dependency:shared';") == "dependency_ready")
        "replacement requires its own observation"
      sql db "INSERT INTO mission_shares(mission_id,user_id) VALUES('p','v');"
      sql db "UPDATE missions SET status='awaiting_user' WHERE id='p';"
      tick (t + 92)
      check ((← prompts.get).size == 3 &&
        (← cellOf db "SELECT phase FROM mission_continuations WHERE request_id='dependency:shared';") == "4")
        "sharing a ready watch before settlement retires it without dispatch"
      sql db "DELETE FROM mission_shares WHERE mission_id='p';"
      let .ok legacy ← arm "legacy" gh | throw (IO.userError "legacy fixture rejected")
      let some legacyId := legacy.fieldStr? "continuation_id" | throw (IO.userError "legacy id missing")
      pollOne store (t + 93) (fun _ => pure .ready)
      sql db "UPDATE mission_continuations SET dependency_owner='' WHERE id=?1;" #[legacyId]
      let .ok .superseded ← actOnContinuation store legacyId "resume" "t2" (t + 94)
        | throw (IO.userError "claim did not retire an unbound watch")
      let .ok _ ← arm "transfer" gh | throw (IO.userError "transfer fixture rejected")
      sql db "UPDATE missions SET owner_user_id='v' WHERE id='p';"
      let queried ← IO.mkRef false
      pollOne store (t + 95) fun _ => do
        queried.set true
        return .ready
      check (!(← queried.get) &&
        (← cellOf db "SELECT phase FROM mission_continuations WHERE request_id='dependency:transfer';") == "4")
        "another administrator cannot inherit the original watch"
    finally
      closeCoreStore store
  finally
    IO.FS.removeDirAll root

def run : IO Unit := do
  verifyMissionDependencies
  verifyDecisionUpgrade
  verifyUnboundClaims
  verifyPlanRetrySlot
  verifyCompletedRetry
  verifyBusyMissionDrain
  verifySilentWorker
  verifyCompanionFencing
  let root := s!"/tmp/orb-wakeup-restart-{← newUuidV4}"
  let due : UInt64 := 1700003600
  try
    let .ok first ← openCoreStore root | throw (IO.userError "wakeup store open failed")
    -- A local turn is in flight (mission active, no run row) with a wake-up armed for later,
    -- and a second mission waits on a job wake-up armed with its far deadline.
    for (mid, status) in #[("m-wk-time", "active"), ("m-wk-job", "awaiting_user")] do
      let .ok _ ← execParamQuery first.missionsDb
          ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
           "VALUES(?1,'wakeup',?2,'claudecode','','','managed','[]',1,CAST(?3 AS INTEGER),'t0','t0');") #[mid, status, s!"{first.bootEpoch}"]
        | throw (IO.userError "wakeup mission insert failed")
    for (cid, mid, kind, dueAt, job) in #[
        ("c-time", "m-wk-time", "time", due, ""), ("c-job", "m-wk-job", "durable_job_terminal", due + 86400, "job-done")] do
      let .ok _ ← execParamQuery first.missionsDb
          ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
           "VALUES(?1,?2,1,1,CAST(?3 AS INTEGER),?4,'test','continue',?1,?5,'mcp','','',1,'t0','t0');") #[cid, mid, s!"{dueAt}", kind, job]
        | throw (IO.userError "wakeup continuation insert failed")
    let bootBefore := first.bootEpoch
    closeCoreStore first
    -- Core restarts before the due time.
    let .ok store ← openCoreStore root | throw (IO.userError "wakeup store reopen failed")
    try
      check (store.bootEpoch == bootBefore + 1) "reopen must be a new boot"
      check ((← cellOf store.missionsDb "SELECT phase FROM mission_continuations WHERE id='c-time';" #[]) == "1")
        "armed wake-up must survive the restart"
      check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id='m-wk-time';" #[]) == "active")
        "opening the store alone (CLI, second process) must not touch a running turn"
      -- What the server does once its listen socket is bound.
      check ((← interruptTurnsLostToRestart store.missionsDb) == 1) "exactly the lost turn is marked"
      check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id='m-wk-time';" #[]) == "interrupted")
        "a turn lost to the restart must not leave the mission active"
      let sup ← newRemoteJobSupervisor "wakeup-restart-fixture-secret" false
      let launches ← IO.mkRef (#[] : Array String)
      let succeed ← IO.mkRef false
      let launch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
        launches.modify (·.push mr.id)
        succeed.get
      let tick := fun (now : UInt64) =>
        discard <| tickContinuationScheduler store none none none sup none root (some launch) (some now)
      tick (due - 1)
      check ((← launches.get).isEmpty) "nothing fires before it is due"
      -- Due, but the launch fails: the wake-up is kept and retried, not consumed.
      tick (due + 1)
      check ((← launches.get) == #["m-wk-time"]) "the due wake-up fires after the restart"
      check ((← cellOf store.missionsDb "SELECT phase || ':' || error FROM mission_continuations WHERE id='c-time';" #[]) == "1:launch_retry:1")
        "a failed launch re-arms the wake-up"
      check ((← cellOf store.missionsDb "SELECT status FROM missions WHERE id='m-wk-time';" #[]) != "active")
        "a failed launch must not leave the mission active"
      tick (due + 2)
      check ((← launches.get).size == 1) "the retry waits for its backoff"
      succeed.set true
      tick (due + 120)
      check ((← launches.get) == #["m-wk-time", "m-wk-time"]) "the retry fires late"
      check ((← cellOf store.missionsDb "SELECT phase FROM mission_continuations WHERE id='c-time';" #[]) == "4")
        "a launched one-shot wake-up is retired"
      tick (due + 5000)
      check ((← launches.get).size == 2) "a retired wake-up never fires twice"
      -- Job wake-up: not due while the job runs, due as soon as it is terminal.
      let .ok _ ← execParamQuery store.missionsDb
          "CREATE TABLE IF NOT EXISTS remote_node_jobs (job_id TEXT PRIMARY KEY, state TEXT NOT NULL DEFAULT '');" #[]
        | throw (IO.userError "job table")
      let .ok _ ← execParamQuery store.missionsDb
          "INSERT OR REPLACE INTO remote_node_jobs(job_id,state) VALUES('job-done','succeeded');" #[]
        | throw (IO.userError "job row")
      tick (due + 5001)
      check ((← launches.get).back? == some "m-wk-job") "a job wake-up fires when its job is terminal"
      -- A job wake-up whose launch fails backs off like any other, then is retired with an error.
      succeed.set false
      let .ok _ ← execParamQuery store.missionsDb
          ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
           "SELECT 'c-job2',id,run_generation,1,CAST(?1 AS INTEGER),'durable_job_terminal','test','continue','c-job2','job-done','mcp','','',1,'t0','t0' FROM missions WHERE id='m-wk-job';")
          #[s!"{due + 200000}"]
        | throw (IO.userError "wakeup second job continuation insert failed")
      let before := (← launches.get).size
      tick (due + 6000)
      tick (due + 6002)
      check ((← launches.get).size == before + 1) "a failed job wake-up waits for its backoff"
      let mut retryNow := due + 6002
      for _ in [0:maxWakeupLaunchTries + 2] do
        retryNow := retryNow + 1000
        tick retryNow
      check ((← launches.get).size == before + maxWakeupLaunchTries) "launch attempts are bounded"
      check ((← cellOf store.missionsDb "SELECT phase || ':' || error FROM mission_continuations WHERE id='c-job2';" #[]) == "4:launch_failed")
        "an abandoned wake-up is retired with a stated error"
      check ((← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_events WHERE mission_id='m-wk-job' AND event_type='user_message';" #[]) == "2")
        "one transcript entry per wake-up, not per attempt"
      -- An ordinary follow-up turn keeps the next wake-up; older generations stay fenced.
      let .ok _ ← execParamQuery store.missionsDb
          ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
           "VALUES('m-follow','wakeup','awaiting_user','claudecode','','','managed','[]',3,1,'t0','t0');") #[]
        | throw (IO.userError "follow-up mission insert failed")
      for (cid, gen, phase, source) in #[("f-keep", "3", "1", "mcp"), ("f-old", "2", "1", "mcp"),
          ("f-plan", "3", "1", "google-ai-plan-failover"),
          ("f-retry", "3", "1", "empty-turn-retry"), ("f-fired", "3", "2", "mcp")] do
        let .ok _ ← execParamQuery store.missionsDb
            ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at) " ++
             "VALUES(?1,'m-follow',CAST(?2 AS INTEGER),CAST(?3 AS INTEGER),1900000000,'time','test','continue',?1,'',?4,'','',1,'t0','t0');") #[cid, gen, phase, source]
          | throw (IO.userError "follow-up continuation insert failed")
      let reserved : ContinuationDraft := {
        id := "reserved", missionId := "m-follow", requestId := "reserved",
        prompt := "must not replace timer", reason := "test", source := "google-ai-plan-failover",
        triggerKind := "time", dueEpoch := 1900000001 }
      let .error "continuation_arm_rejected" ← registerContinuation store reserved 1800000000 "t1"
        | throw (IO.userError "automation cannot register an internal retry")
      OrbCore.QueueCont.carryArmedWakeupsForward (execParamQuery store.missionsDb) "m-follow" 4 "t1"
      check ((← cellOf store.missionsDb "SELECT group_concat(id || ':' || run_generation || ':' || phase, ' ') FROM (SELECT * FROM mission_continuations WHERE mission_id='m-follow' ORDER BY id);" #[])
          == "f-fired:3:2 f-keep:4:1 f-old:2:3 f-plan:3:3 f-retry:3:3")
        "a follow-up turn carries the armed wake-up forward and fences the rest"
      let staleClaim ← OrbCore.QueueCont.actOnContinuation store "f-keep" "resume" "t2" 2000000000 (some ("f-keep", 3))
      check (match staleClaim with | .error "continuation_snapshot_changed" => true | _ => false)
        "a carried occurrence rejects its old scheduler generation"
      check ((← cellOf store.missionsDb "SELECT phase FROM mission_continuations WHERE id='f-keep';" #[]) == "1")
        "a stale claim must leave the carried wake-up armed"
      -- Same row, same generation and already-due deadline, different request:
      -- only request identity distinguishes the new payload from the scan.
      let .ok _ ← execParamQuery store.missionsDb
          "UPDATE missions SET run_generation=4 WHERE id='m-follow';" #[]
        | throw (IO.userError "claim mission generation")
      let replacement : OrbCore.QueueCont.ContinuationDraft := {
        id := "unused-replacement-id", missionId := "m-follow", requestId := "f-new",
        prompt := "new due prompt", reason := "test", source := "mcp",
        triggerKind := "time", dueEpoch := 1900000001 }
      let .ok replacedId ← OrbCore.QueueCont.registerContinuation store replacement 1800000000 "t2"
        | throw (IO.userError "due replacement registration")
      check (replacedId == "f-keep") "replacement must exercise same-row identity"
      let .ok replayId ← OrbCore.QueueCont.registerContinuation store replacement 1800000000 "t2"
        | throw (IO.userError "replacement registration replay")
      check (replayId == replacedId) "same-request registration replay preserves identity"
      let oldClaim ← OrbCore.QueueCont.actOnContinuation store replacedId "resume" "t3" 2000000000 (some ("f-keep", 4))
      check (match oldClaim with | .error "continuation_snapshot_changed" => true | _ => false)
        "old same-generation snapshot cannot claim new due payload"
      check ((← cellOf store.missionsDb "SELECT phase || ':' || prompt FROM mission_continuations WHERE id='f-keep';" #[]) == "1:new due prompt")
        "rejected old claim leaves replacement payload armed"
      let newClaim ← OrbCore.QueueCont.actOnContinuation store replacedId "resume" "t3" 2000000000 (some ("f-new", 4))
      check (match newClaim with | .ok (.ok "m-follow") => true | _ => false)
        "matching replacement snapshot claims normally"
      let duplicateClaim ← OrbCore.QueueCont.actOnContinuation store replacedId "resume" "t3" 2000000000 (some ("f-new", 4))
      check (match duplicateClaim with | .error _ => true | _ => false)
        "a claimed occurrence cannot be claimed twice"
      -- A throw before launch and a throw after acceptance look identical to
      -- today's Bool callback. Neither may blindly reset a claimed occurrence.
      -- Record both event orders explicitly before attempting any recovery fix.
      for accepted in #[false, true] do
        let mid := if accepted then "m-accepted-throw" else "m-presubmit-throw"
        let cid := if accepted then "c-accepted-throw" else "c-presubmit-throw"
        let .ok _ ← execParamQuery store.missionsDb
            ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
             "VALUES(?1,'wakeup','awaiting_user','claudecode','','','managed','[]',1,1,'t0','t0');") #[mid]
          | throw (IO.userError "fault mission insert failed")
        let .ok _ ← OrbCore.QueueCont.registerContinuation store
            { id := cid, missionId := mid, requestId := cid, prompt := "fault probe",
              reason := "test", source := "mcp", triggerKind := "time", dueEpoch := due + 250000 }
            due "t0"
          | throw (IO.userError "fault continuation registration")
        let attempts ← IO.mkRef (0 : Nat)
        let acceptedInputs ← IO.mkRef (#[] : Array String)
        let faultyLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun _ prompt _ _ => do
          check ((← cellOf store.missionsDb "SELECT phase FROM mission_continuations WHERE id=?1;" #[cid]) == "2")
            "fault injection must occur after durable claim"
          attempts.modify (· + 1)
          if accepted then acceptedInputs.modify (·.push prompt)
          throw (IO.userError "injected launch boundary fault")
        let tickFault := fun t => tickContinuationScheduler store none none none sup none root (some faultyLaunch) t
        let threw ← try
          discard <| tickFault (some (due + 250001))
          pure false
        catch _ => pure true
        check threw "baseline launch boundary fault must escape the scheduler pass"
        discard <| tickFault (some (due + 250100))
        check ((← attempts.get) == 1) "claimed uncertain launch must not be blindly replayed"
        check ((← acceptedInputs.get).size == (if accepted then 1 else 0))
          "pre-submit and accepted-before-error have different external effects"
        check ((← cellOf store.missionsDb "SELECT phase FROM mission_continuations WHERE id=?1;" #[cid]) == "2")
          "baseline fault leaves the claimed occurrence outside future scans"
      -- The due scan is a snapshot. While A launches, B's same-job watcher is
      -- replaced. B must not consume the replacement using the old prompt.
      for mid in #["m-snapshot-a", "m-snapshot-b", "m-stop-retry"] do
        let .ok _ ← execParamQuery store.missionsDb
            ("INSERT INTO missions(id,title,status,backend,working_directory,project,placement_kind,tags,run_generation,node_boot_epoch,created_at,updated_at) " ++
             "VALUES(?1,'wakeup','awaiting_user','claudecode','','','managed','[]',1,1,'t0','t0');") #[mid]
          | throw (IO.userError "snapshot mission insert failed")
      let now := due + 300000
      let register := fun (id mid prompt kind job : String) (dueAt : UInt64) =>
        OrbCore.QueueCont.registerContinuation store
          { id := id, missionId := mid, requestId := id, prompt := prompt,
            reason := "test", source := "mcp", triggerKind := kind, jobId := job, dueEpoch := dueAt }
          (now - 100) "t0"
      let .ok _ ← register "snapshot-a" "m-snapshot-a" "first" "time" "" (now - 1)
        | throw (IO.userError "snapshot A registration")
      let .ok _ ← register "snapshot-b" "m-snapshot-b" "old" "durable_job_terminal" "job-done" (now + 86400)
        | throw (IO.userError "snapshot B registration")
      let delivered ← IO.mkRef (#[] : Array String)
      let replaceDuringLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr prompt _ _ => do
        if mr.id == "m-snapshot-a" then
          let .ok _ ← register "snapshot-b-new" "m-snapshot-b" "replacement" "durable_job_terminal" "job-done" (now + 86400)
            | throw (IO.userError "replace B during A launch")
        else if mr.id == "m-snapshot-b" then
          -- Observe actual local process input/output, not just a callback Bool.
          -- This verifies local delivery only, not a remote node/provider ACK.
          let receipt ← IO.Process.output { cmd := "/usr/bin/printf", args := #["%s", prompt] }
          check (receipt.exitCode == 0) "local scheduled-input process must exit successfully"
          delivered.modify (·.push receipt.stdout)
        return true
      discard <| tickContinuationScheduler store none none none sup none root (some replaceDuringLaunch) (some now)
      discard <| tickContinuationScheduler store none none none sup none root (some replaceDuringLaunch) (some (now + 1))
      check ((← delivered.get) == #["replacement"])
        "snapshot replacement must deliver only the replacement prompt exactly once"
      -- Stop wins while the admitted launch is returning a definite failure.
      -- Retry must never adopt Stop's newer generation and resurrect the wake.
      let .ok _ ← register "stop-retry" "m-stop-retry" "stop me" "time" "" now
        | throw (IO.userError "stop retry registration")
      let stoppedLaunches ← IO.mkRef (0 : Nat)
      let stopDuringLaunch : MissionRecord → String → Option String → WakeupClaim → IO Bool := fun mr _ _ _ => do
        stoppedLaunches.modify (· + 1)
        let .ok _ ← OrbCore.QueueCont.hostedStop store mr.id "t-stop"
          | throw (IO.userError "stop during failed launch")
        return false
      discard <| tickContinuationScheduler store none none none sup none root (some stopDuringLaunch) (some now)
      discard <| tickContinuationScheduler store none none none sup none root (some stopDuringLaunch) (some (now + 120))
      check ((← stoppedLaunches.get) == 1) "Stop must fence a failed launch retry"
      check ((← cellOf store.missionsDb "SELECT COUNT(*) FROM mission_continuations WHERE mission_id='m-stop-retry' AND phase=1;" #[]) == "0")
        "Stop must leave no rearmed wake-up"
      verifyProductionLocalFailure store sup root (now + 5000)
      verifyLegacyMigration store (now + 10000)
    finally
      closeCoreStore store
  finally
    IO.FS.removeDirAll root

end OrbCore.WakeupRestartTests
