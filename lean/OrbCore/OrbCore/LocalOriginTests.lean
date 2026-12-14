import OrbCore.ResourcesAndSystem

namespace OrbCore.LocalOriginTests

open OrbBin.Sqlite OrbCore.Store

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"local origin: {label}")

/-- The mission table as it exists in databases created before `workspace_id`
    had a default (prod on 16 Nov 2026): the column is `NOT NULL` without one. -/
private def legacyMissionsDdl : String :=
  "CREATE TABLE IF NOT EXISTS missions (id TEXT PRIMARY KEY NOT NULL, status TEXT NOT NULL DEFAULT 'active', " ++
  "title TEXT, workspace_id TEXT NOT NULL, backend TEXT NOT NULL DEFAULT 'opencode', model_override TEXT, " ++
  "model_effort TEXT, working_directory TEXT, project TEXT, folder TEXT NOT NULL DEFAULT '', " ++
  "placement_revision INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, origin TEXT, " ++
  "resumable INTEGER NOT NULL DEFAULT 0, tags TEXT, history_json TEXT NOT NULL DEFAULT '[]', " ++
  "authority_mode TEXT NOT NULL DEFAULT 'writer', placement_kind TEXT NOT NULL DEFAULT 'managed', " ++
  "owner_user_id TEXT NOT NULL DEFAULT '', state_revision INTEGER NOT NULL DEFAULT 1);" ++
  "CREATE TABLE IF NOT EXISTS mission_runs (run_id TEXT PRIMARY KEY NOT NULL, id TEXT, " ++
  "mission_id TEXT NOT NULL, generation INTEGER NOT NULL, execution_state TEXT NOT NULL, " ++
  "owner_actor_id TEXT NOT NULL, scope_unit TEXT, terminal_reason TEXT, remote_job_id TEXT, " ++
  "started_at TEXT NOT NULL, heartbeat_at TEXT NOT NULL, updated_at TEXT, " ++
  "UNIQUE(mission_id, generation));"

def run (root : String) : IO Unit := do
  IO.FS.createDirAll root
  let .ok db ← openSqliteDb s!"{root}/local-origin-legacy.db" legacyMissionsDdl
    | throw (IO.userError "local origin: legacy db open failed")
  let mid := "624d42f0-3f2f-47ab-8c56-58d252049855"
  let runId := "a1b2c3d4-3f2f-47ab-8c56-58d252049855"
  let params := #[mid, "Local mission", "active", "opencode", "orbrouter/builtin/smart", "", "/home/u/.orb/workspaces/now",
    "now", "", "2026-11-16T16:10:00Z", "2026-11-16T16:10:00Z", "[\"pr-writer\",\"placement:client\"]", "[]", "admin"]
  let r ← execParamQuery db OrbCore.ResourcesAndSystem.localOriginMissionUpsertSql params
  check r.isOk s!"upsert into the legacy mission table fails: {match r with | .error e => e | .ok _ => ""}"
  let runRes ← insertMissionRun db runId mid "1" "running" "" "" "2026-11-16T16:10:00Z" true "orb-client"
  check runRes.isOk s!"insert into legacy mission_runs fails: {match runRes with | .error e => e | .ok _ => ""}"
  let .ok rows ← execParamQuery db "SELECT project, placement_kind, workspace_id FROM missions WHERE id=?1;" #[mid]
    | throw (IO.userError "local origin: read back failed")
  check (rows.size == 2) "a local mission is stored as a mission row"
  check ((rows[1]!)[0]? == some "now" && (rows[1]!)[1]? == some "client") "the stored row keeps its project and client placement"
  -- A second sync of the same mission updates, never duplicates.
  let r2 ← execParamQuery db OrbCore.ResourcesAndSystem.localOriginMissionUpsertSql (params.set! 2 "completed")
  check r2.isOk "a repeated sync of the same mission succeeds"
  let runRes2 ← insertMissionRun db runId mid "1" "terminal" "client_runner" "" "2026-11-16T16:11:00Z" true "orb-client"
  check runRes2.isOk s!"repeated insert into legacy mission_runs fails: {match runRes2 with | .error e => e | .ok _ => ""}"
  let .ok rows2 ← execParamQuery db "SELECT status FROM missions WHERE id=?1;" #[mid]
    | throw (IO.userError "local origin: second read back failed")
  check (rows2.size == 2 && (rows2[1]!)[0]? == some "completed") "a repeated sync updates the status"
  let .ok runRows ← execParamQuery db "SELECT run_id, id, execution_state, terminal_reason FROM mission_runs WHERE mission_id=?1;" #[mid]
    | throw (IO.userError "local origin: mission_runs read back failed")
  check (runRows.size == 2 && (runRows[1]!)[0]? == some runId && (runRows[1]!)[1]? == some runId && (runRows[1]!)[2]? == some "terminal" && (runRows[1]!)[3]? == some "client_runner")
    "legacy mission_runs keeps run_id/id in sync and updates terminal state"
  let reserve := fun (gen : UInt64) => withImmediateTx db
    (reserveLocalRunUnlocked db mid gen "2026-11-16T16:12:00Z")
  let .error "local_run_busy_or_fenced" ← reserve 1
    | throw (IO.userError "local generation must not overwrite a terminal client receipt")
  let .ok () ← reserve 2 | throw (IO.userError "local launch rejected on upgraded database")
  let .error "local_run_busy_or_fenced" ← reserve 3
    | throw (IO.userError "new generation displaced a running owner")
  let .ok localRows ← execParamQuery db
    "SELECT owner_actor_id,scope_unit,execution_state FROM mission_runs WHERE mission_id=?1 AND generation=2;" #[mid]
    | throw (IO.userError "local run missing on upgraded database")
  check (localRows.size == 2 && localRows[1]? == some #["local-core", s!"local-run:{mid}:2", "running"])
    "legacy launch keeps the original live owner and scope"
  let .ok _ ← execParamQuery db
    "UPDATE mission_runs SET execution_state='cancelled' WHERE mission_id=?1 AND generation=2;" #[mid]
    | throw (IO.userError "legacy cancellation fixture")
  let .ok () ← reserve 3 | throw (IO.userError "cancelled history blocked the next launch")
  -- A deferred constraint exercises the gap after a successful INSERT but
  -- before COMMIT. The failed write must never publish an in-memory owner.
  let .ok _ ← execParamQuery db "PRAGMA foreign_keys=ON;" #[]
    | throw (IO.userError "enable deferred constraint")
  let .ok _ ← execParamQuery db
    "CREATE TABLE deferred_owner(mid TEXT REFERENCES missions(id) DEFERRABLE INITIALLY DEFERRED);" #[]
    | throw (IO.userError "deferred owner fixture")
  let published ← IO.mkRef false
  let failed ← withImmediateTxAndPublish db (published.set true) do
    sqliteQueryRowsRaw db.handle "INSERT INTO deferred_owner VALUES('missing');" #[]
  check ((match failed with | .error e => e.startsWith "tx_commit_failed:" | _ => false) && !(← published.get))
    "failed commit never publishes the owner"
  let .ok _ ← withImmediateTxAndPublish db (published.set true)
      (sqliteQueryRowsRaw db.handle "INSERT INTO deferred_owner VALUES(?1);" #[mid])
    | throw (IO.userError "post-rollback retry failed")
  check (← published.get) "successful commit publishes the owner"
  IO.println "PASS local_origin_upsert_on_legacy_schema"
  let .ok oldDb ← openSqliteDb s!"{root}/client-run-pre-heartbeat.db"
      (legacyMissionsDdl.replace "heartbeat_at TEXT NOT NULL, " "")
    | throw (IO.userError "local origin: pre-heartbeat db open failed")
  try
    let inserted ← insertMissionRun oldDb runId mid "1" "running" "" "" "2026-11-16T16:10:00Z" false "orb-client" "orb-client:owner"
    check inserted.isOk "insert client permit without heartbeat column"
    let .ok permits ← execParamQuery oldDb
        "SELECT id,owner_actor_id,started_at,scope_unit FROM mission_runs WHERE run_id=?1;" #[runId]
      | throw (IO.userError "local origin: pre-heartbeat permit read failed")
    check (permits[1]? == some #[runId,"orb-client","2026-11-16T16:10:00Z","orb-client:owner"])
      "pre-heartbeat permits retain the owner required by client-status"
  finally
    closeSqliteDb oldDb
  -- The mission records which device runs it (`docs/client-placement-device.md`).
  let cid := "6b0f3c2a-1d2e-4f50-9a8b-7c6d5e4f3a21"
  let tagsOf (xs : Array OrbBin.Json.JVal) := OrbCore.ResourcesAndSystem.localOriginTagsJson cid xs
  check (tagsOf #[] == s!"[\"pr-writer\",\"placement:client\",\"client-device:{cid}\"]")
    "a local mission is tagged with its client's machine id"
  check (tagsOf #[.str "orb-folder:a", .str "client-device-label:  motorola razr 2025 "] ==
      s!"[\"pr-writer\",\"placement:client\",\"client-device:{cid}\",\"client-device-label:motorola razr 2025\"]")
    "the device label is kept, trimmed, and other origin tags are not copied"
  check (tagsOf #[.str "client-device-label:\u0007   "] == s!"[\"pr-writer\",\"placement:client\",\"client-device:{cid}\"]")
    "an empty or control-only label is dropped"
  check ((tagsOf #[.str ("client-device-label:" ++ String.ofList (List.replicate 100 'x'))]).length ==
      (tagsOf #[]).length + ",\"client-device-label:\"".length + 64)
    "a long label is cut to 64 characters"
  IO.println "PASS local_origin_records_client_device"

end OrbCore.LocalOriginTests
