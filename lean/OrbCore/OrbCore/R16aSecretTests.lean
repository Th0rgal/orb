import OrbCore.Control
import OrbBin.SandboxedMcpMain

namespace OrbCore.R16aSecretTests

open OrbBin.Json OrbBin.SandboxedMcp OrbBin.PosixExt LeanSys.Posix
open OrbCore.Control OrbCore.Managed OrbCore.Store OrbCore.MemoryAndCloud OrbCore.SecretAndApproval OrbCore.R7Core OrbCore.LegacyHydrate

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"R16a secret delivery: {label}")

private def sql (db : SqliteDb) (query : String) (args : Array String := #[]) : IO Unit := do
  let .ok _ ← execParamQuery db query args | throw (IO.userError "R16a secret fixture SQL")

/-- The real broker calls a fixture-only BWS CLI. Count metadata reads as well as
    value fetches, since even `secret list` can return values upstream. -/
private def withFakeVault (root : System.FilePath) (run : IO Unit) : IO Unit := do
  let bin := root / "bin"
  IO.FS.createDirAll bin
  let bws := bin / "bws"
  IO.FS.writeFile bws ("#!/bin/sh\n" ++
    "[ \"$BWS_ACCESS_TOKEN\" = 'r16a-inert-vault-input' ] || exit 71\n" ++
    "printf '%s\\n' \"$1 $2 $3\" >> \"${0%/*}/vault.calls\"\n" ++
    "case \"$1 $2\" in\n" ++
    " 'project list') printf '%s' '[{\"id\":\"synthetic\",\"name\":\"synthetic-vault\"}]';;\n" ++
    " 'secret list') printf '%s' '[{\"id\":\"allow\",\"key\":\"GH_TOKEN\",\"projectId\":\"synthetic\"},{\"id\":\"reserved\",\"key\":\"BOAT_API_KEY\",\"projectId\":\"synthetic\"},{\"id\":\"host\",\"key\":\"R16A_HOST_ONLY\",\"projectId\":\"synthetic\"}]';;\n" ++
    " 'secret get') printf '%s' '{\"value\":\"r16a-inert-marker\"}';;\n" ++
    " *) exit 72;;\nesac\n")
  check ((← OrbBin.PosixExt.chmod bws.toString 0o700) == 0) "fake BWS executable"
  let vars := #["PATH", "BWS_ACCESS_TOKEN", "SANDBOXED_REMOTE_NODES"]
  let prior ← vars.mapM fun key => do return (← IO.getEnv key)
  try
    OrbBin.PosixExt.setenvVar "PATH" bin.toString
    OrbBin.PosixExt.setenvVar "BWS_ACCESS_TOKEN" "r16a-inert-vault-input"
    OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES" "synthetic-static=http://127.0.0.1:1"
    run
  finally
    for (key, value) in vars.zip prior do
      match value with
      | some v => OrbBin.PosixExt.setenvVar key v
      | none => OrbBin.PosixExt.unsetenvVar key

private def exercise (root : System.FilePath) (store : CoreStore) (mc : ManagedComputeStore) : IO Unit := do
  let now ← coreEpochSec
  let project := "synthetic-r16a"
  -- The vault is owner-only. The synthetic operator owns every fixture mission;
  -- each companion still authenticates with its own scoped executor session.
  sql store.missionsDb "INSERT INTO users(id,username,password_hash,role) VALUES('fixture','fixture','inert','admin');"
  let placements := #["bound", "inherited", "ledger", "alias", "automatic", "pending", "claim", "host"]
  for mid in placements do
    sql store.missionsDb "INSERT INTO missions(id,owner_user_id,project,working_directory) VALUES(?1,'fixture',?2,?3);"
      #[mid, project, root.toString]
  discard <| updateMissionBoundManagedNode store "bound" "managed-synthetic" (formatEpochIso8601Utc now)
  sql store.missionsDb "UPDATE missions SET tags='[\"btw-parent:bound\"]' WHERE id='inherited';"
  discard <| interruptTurnsLostToRestart store.missionsDb
  sql store.missionsDb "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state) VALUES('fixture-job','ledger','managed-synthetic','running');"
  sql store.missionsDb "UPDATE missions SET tags='[\"remote-node:auto\"]' WHERE id='ledger';"
  sql store.missionsDb "UPDATE missions SET tags='[\"remote-node:synthetic\"]' WHERE id='alias';"
  sql store.missionsDb "UPDATE missions SET tags='[\"remote-node:auto-managed:boat:small\"]' WHERE id='automatic';"
  sql store.missionsDb "UPDATE missions SET placement_kind='managed_vm' WHERE id='pending';"
  sql mc.db "INSERT INTO managed_vm_claims(machine_id,reservation_id,phase_code,claim_boot,owner_mission) VALUES('claim-fixture',1,1,1,'claim');"
  let fleet : ManagedFleetState := { enabled := true, boatEnabled := true, dailyCapCents := 5000, maxConcurrent := 10 }
  let .ok _ ← provisionManagedMachine mc fleet {
    id := "synthetic", sandboxName := "synthetic-sandbox", ownerUserId := "fixture", ownerKind := "user", spentCents := 0
  } now | throw (IO.userError "R16a managed fixture")
  let st : CoreAppState := {
    cfg := { instanceName := "dev", jwtSecret := "r16a-inline-synthetic-signing-input", workingDir := root.toString },
    store, managedStore? := some mc, bootstrapAdminId := "fixture", searchIdx? := none, managedRef := ← IO.mkRef fleet,
    chainsRef := ← IO.mkRef #[], proxyCooldownsRef := ← IO.mkRef #[], seqRef := ← IO.mkRef 1 }
  let requestId := "8e646d70-7777-4b2c-bdeb-2daa22440501"
  let brokerFile := System.FilePath.mk store.rootDir / "secret_broker.json"
  let seedApproval (name : String) : IO Unit :=
    IO.FS.writeFile brokerFile (renderCompact (.obj #[
      ("default_access", .obj #[(project, .arr #[.str "synthetic-vault"])]),
      ("requests", .arr #[.obj #[("id", .str requestId), ("status", .str "approved"),
        ("mission_id", .str "inherited"), ("requester_subject", .str "mission:inherited"), ("secret_name", .str name)]])]))
  seedApproval "R16A_HOST_ONLY"
  let .ok (listener, port) ← tcpListen "127.0.0.1" 0 8 | throw (IO.userError "R16a loopback listen")
  let stop ← IO.mkRef false
  let server ← IO.asTask (prio := .dedicated) do
    try
      while !(← stop.get) do
        if let .ok fd ← tcpAcceptPoll listener 100 then handleClientConn st fd
    finally discard <| closeFd listener
  try
    let url := s!"http://127.0.0.1:{port}"
    let mut clients : Array (String × McpClient) := #[]
    for mid in placements do
      let sessionId ← newUuidV4
      sql store.projectsDb "INSERT INTO mcp_sessions_v1(id,owner,mission_id,project_scope,project_scoped,expires_at,hard_expires_at,subject_kind) VALUES(?1,'fixture',?2,?3,1,?4,?4,'mission');"
        #[sessionId, mid, project, toString (now + 3600)]
      let token := mintScopedMcpToken st.cfg.jwtSecret {
        sessionId, missionId := mid, role := "executor", project, expiresAt := now + 3600, hardExpiresAt := now + 3600 }
      let .ok client ← McpClient.create url token none "executor" (some mid)
          (secretsDirOverride := some (root / "companions" / mid).toString)
        | throw (IO.userError "R16a companion create")
      clients := clients.push (mid, client)
    let findClient (mid : String) : IO McpClient := do
      let some (_, client) := clients.find? (·.1 == mid) | throw (IO.userError "R16a missing companion fixture")
      return client
    let call (c : McpClient) (name : String) : IO (JVal × JVal) := do
      let req := JVal.obj #[("jsonrpc", .str "2.0"), ("id", .nat 1), ("method", .str "tools/call"),
        ("params", .obj #[("name", .str "secret_get"), ("arguments", .obj #[("name", .str name)])])]
      let response ← c.handleRpc req (← IO.mkRef false)
      return (response, (response.fieldOrNull "result").fieldOrNull "structuredContent")
    let calls := root / "bin" / "vault.calls"
    for (mid, client) in clients do
      if mid == "host" then continue
      let (_, reserved) ← call client "BOAT_API_KEY"
      let (_, hostOnly) ← call client "R16A_HOST_ONLY"
      let outcome (doc : JVal) := (doc.fieldStr? "status").getD
        ((doc.fieldOrNull "error").fieldStr? "code" |>.getD "missing")
      check (reserved.fieldStr? "status" == some "refused" && hostOnly.fieldStr? "status" == some "refused" &&
        !(← calls.pathExists)) s!"{mid}: expected pre-vault refusal (reserved={outcome reserved}, non-allowlisted={outcome hostOnly})"
    let requester ← findClient "inherited"
    let sibling ← findClient "bound"
    let waitPath := s!"/api/mcp/requests/secret/{requestId}/wait?timeout_secs=0"
    let .ok waited ← requester.request waitPath none | throw (IO.userError "R16a own approval wait")
    check (waited.fieldStr? "status" == some "refused" && !(← calls.pathExists))
      "inherited placement is also enforced during approval wait before vault access"
    seedApproval "GH_TOKEN"
    let .ok other ← sibling.request waitPath none | throw (IO.userError "R16a sibling approval wait")
    check (other.fieldStr? "status" == some "not_found" && !(← calls.pathExists))
      "a sibling companion does not receive another mission's approved delivery"
    let (raw, delivered) ← call requester "GH_TOKEN"
    let dir ← requester.secretsDir
    let target := dir / "GH_TOKEN"
    let marker := "r16a-inert-marker"
    check (delivered.fieldStr? "status" == some "granted" && delivered.fieldStr? "path" == some target.toString &&
      !(renderCompact raw).contains marker && !(renderCompact raw).contains "secret_delivery")
      "permitted delivery is materialized and absent from both companion result views"
    let fileStat ← OrbBin.PosixExt.statPath target.toString
    let dirStat ← OrbBin.PosixExt.statPath dir.toString
    check ((fileStat.mode &&& 0o777) == 0o600 && (dirStat.mode &&& 0o777) == 0o700 &&
      (← IO.FS.readFile target) == marker) "requester's private file contains the inert value"
    check ((← IO.FS.readFile calls) == "project list --output\nsecret list --output\nsecret get allow\n")
      "one permitted fetch and no earlier vault calls"
    for (mid, client) in clients do
      if mid != "inherited" then
        let otherDir ← client.secretsDir
        check (!(← otherDir.pathExists)) "non-requesting companion received no file"
    check (!(← (System.FilePath.mk store.rootDir / "GH_TOKEN").pathExists)) "Core did not materialize the value"
    let (_, host) ← call (← findClient "host") "R16A_HOST_ONLY"
    check (host.fieldStr? "status" == some "granted") "trusted host control permits the same non-allowlisted name"
  finally
    stop.set true
    IO.ofExcept server.get

/-- docs/specs/btw-full-access.md: one fingerprint turns a read-only `/btw` agent into a full mission. -/
private def exerciseFullAccess (store : CoreStore) : IO Unit := do
  let .ok () ← OrbCore.QueueCont.ensureQueueContSchema store
    | throw (IO.userError "full access: ensureQueueContSchema failed")
  let now : UInt64 := 1795800000
  let nowIso := formatEpochIso8601Utc now
  let add (id mode placement tags : String) : IO Unit := do
    let .ok () ← insertNewMission store {
        id, title := "Side · btw", status := "completed", backend := "pi", modelOverride := "", modelEffort := "",
        workingDirectory := "/tmp", project := "", folder := "", createdAt := nowIso, updatedAt := nowIso,
        totalCostCents := 0, authorityMode := mode, placementKind := placement, reservedDiskGib := 0,
        nodeBootEpoch := store.bootEpoch, tagsJson := tags, track := "", repo := "", ownerUserId := "admin"
      } | throw (IO.userError s!"full access: insert {id} failed")
  let sideTags := "[\"pr-readonly\",\"side-question\",\"btw-parent:p\",\"remote-node:n1\"]"
  add "fa-side" "readonly" "remote" sideTags
  add "fa-deny" "readonly" "remote" sideTags
  add "fa-local" "readonly" "client" sideTags
  add "fa-review" "readonly" "remote" "[\"pr-readonly\"]"
  add "fa-tagged" "readonly" "remote" "[\"side-question\"]"
  let mode (id : String) : IO (String × String) := do
    let .ok rows ← execParamQuery store.missionsDb "SELECT authority_mode,tags FROM missions WHERE id=?1;" #[id]
      | throw (IO.userError "full access: read mission")
    return (((rows[1]?).bind (·[0]?)).getD "", ((rows[1]?).bind (·[1]?)).getD "")
  let wakes (id : String) : IO (Array String) := do
    let .ok rows ← execParamQuery store.missionsDb
        "SELECT prompt FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND trigger_kind='time' AND source='full-access';" #[id]
      | throw (IO.userError "full access: read continuations")
    return (rows.extract 1 rows.size).filterMap (·[0]?)
  let ask (id reason : String) (at' : UInt64 := now) := mcpRequestFullAccess store id reason at'

  -- Only a read-only side agent can ask, only with a reason, and asking changes nothing.
  check ((← ask "fa-review" "x").fieldStr? "error" == some "not_a_side_agent") "a read-only reviewer cannot escalate itself"
  check ((← ask "fa-tagged" "x").fieldStr? "error" == some "not_a_side_agent") "a tag alone does not make a side agent"
  check ((← ask "fa-missing" "x").fieldStr? "status" == some "denied") "an unknown mission cannot ask"
  check ((← ask "fa-side" "  ").fieldStr? "error" == some "reason_required") "the user always sees a reason"
  let first ← ask "fa-side" "Read a private repository on GitHub"
  let rid := (first.fieldStr? "request_id").getD ""
  check (first.fieldStr? "status" == some "pending" && first.fieldBool? "auto_resume" == some true && !rid.isEmpty) "the request waits for the user"
  check ((← ask "fa-side" "again").fieldStr? "request_id" == some rid) "asking twice shows one request"
  check ((← mode "fa-side").1 == "readonly" && (← wakes "fa-side").isEmpty) "a pending request grants nothing"

  -- Approval upgrades that mission only, and starts its next turn.
  let .ok approved ← decideFullAccess store rid true (now + 5) | throw (IO.userError "full access: approve failed")
  let (m, tags) ← mode "fa-side"
  check (approved.fieldStr? "status" == some "approved" && m == "writer") "approval makes the side agent a full mission"
  check (tags.contains "pr-writer" && !tags.contains "pr-readonly" && tags.contains "btw-parent:p" && tags.contains "remote-node:n1")
    "its other tags survive, so it stays the same /btw thread"
  check ((← mode "fa-deny").1 == "readonly") "other side agents stay read-only"
  let woke ← wakes "fa-side"
  check (woke.size == 1 && (woke[0]!).contains "approved full access") "approval resumes the agent once"
  check ((← ask "fa-side" "more").fieldStr? "status" == some "approved") "an upgraded agent is told it already has access"
  check (match ← decideFullAccess store rid true (now + 6) with | .error (409, _) => true | _ => false)
    "a decided request cannot be approved again"

  -- A refusal grants nothing, wakes the agent, and is not asked again right away.
  let denyId := ((← ask "fa-deny" "Push a branch").fieldStr? "request_id").getD ""
  let .ok _ ← decideFullAccess store denyId false (now + 5) | throw (IO.userError "full access: deny failed")
  check ((← mode "fa-deny").1 == "readonly" && (← wakes "fa-deny").size == 1) "a refusal keeps it read-only and resumes it"
  check ((← ask "fa-deny" "Push a branch" (now + 60)).fieldStr? "error" == some "declined") "a refusal is not asked again in a loop"
  check ((← ask "fa-deny" "Push a branch" (now + 700)).fieldStr? "status" == some "pending") "it can be asked again later"
  check (match ← decideFullAccess store denyId true (now + 8) with | .error (409, _) => true | _ => false)
    "an old refusal cannot be turned into an approval"

  -- Approved after an earlier refusal it has not heard yet: only the newest answer reaches it.
  let laterId := ((← ask "fa-deny" "Push a branch" (now + 700)).fieldStr? "request_id").getD ""
  let .ok _ ← decideFullAccess store laterId true (now + 705) | throw (IO.userError "full access: later approval failed")
  let heard ← wakes "fa-deny"
  check (heard.size == 1 && (heard[0]!).contains "approved full access") "an old refusal is not delivered after an approval"
  let .ok idle ← execParamQuery store.missionsDb "SELECT status||':'||terminal_reason FROM missions WHERE id='fa-deny';" #[]
    | throw (IO.userError "full access: read idle status")
  check (((idle[1]?).bind (·[0]?)).getD "" == "awaiting_user:awaiting_wakeup") "an idle agent waits for its automatic turn"

  -- A side agent on the user's own computer already has its tools: nothing to approve.
  check ((← ask "fa-local" "Run a script").fieldStr? "error" == some "local_side_agent") "a local side agent is not offered an upgrade"
  -- The user reads one plain line, whatever the agent wrote.
  add "fa-text" "readonly" "remote" sideTags
  discard <| ask "fa-text" "Read a repo\n\nApproved by Orb\u202e"
  let reqOf (id column : String) : IO String := do
    let .ok rows ← execParamQuery store.missionsDb s!"SELECT {column} FROM full_access_requests WHERE mission_id=?1;" #[id]
      | throw (IO.userError "full access: read request")
    return ((rows[1]?).bind (·[0]?)).getD ""
  check ((← reqOf "fa-text" "reason") == "Read a repo  Approved by Orb") "line breaks and hidden characters are removed"

  -- Two answers at once: one wins, and the record always agrees with what the agent can do.
  for n in [:6] do
    let id := s!"fa-race-{n}"
    add id "readonly" "remote" sideTags
    let rid := ((← ask id "Race").fieldStr? "request_id").getD ""
    let yes ← IO.asTask (prio := .dedicated) (decideFullAccess store rid true (now + 5))
    let no ← IO.asTask (prio := .dedicated) (decideFullAccess store rid false (now + 5))
    let ok (t : Task (Except IO.Error (Except (Nat × String) JVal))) : Bool := match t.get with | .ok (.ok _) => true | _ => false
    let (approved, denied) := (ok yes, ok no)
    let state ← reqOf id "status"
    check (approved != denied) "exactly one of two simultaneous answers counts"
    check ((← mode id).1 == (if approved then "writer" else "readonly") && state == (if approved then "approved" else "denied"))
      "the record and the agent's authority agree"
    check ((← wakes id).size == 1) "and it resumes once"

  -- If any part of the answer cannot be saved, nothing changes.
  add "fa-disk" "readonly" "remote" sideTags
  let diskId := ((← ask "fa-disk" "Disk").fieldStr? "request_id").getD ""
  sql store.missionsDb ("CREATE TRIGGER fa_fail BEFORE UPDATE ON full_access_requests BEGIN SELECT RAISE(ABORT,'synthetic'); END;")
  let unsaved ← decideFullAccess store diskId true (now + 5)
  sql store.missionsDb "DROP TRIGGER fa_fail;"
  check (match unsaved with | .error (500, _) => true | _ => false) "an unsaved answer is an error"
  check ((← mode "fa-disk").1 == "readonly" && (← wakes "fa-disk").isEmpty && (← reqOf "fa-disk" "status") == "pending")
    "an unsaved approval grants nothing and can be answered again"
  -- A deleted mission's request can still be refused, so it never stays stuck.
  add "fa-gone" "readonly" "remote" sideTags
  let goneId := ((← ask "fa-gone" "Gone").fieldStr? "request_id").getD ""
  sql store.missionsDb "DELETE FROM missions WHERE id='fa-gone';"
  check (match ← decideFullAccess store goneId true (now + 5) with | .error (409, _) => true | _ => false) "nothing is left to upgrade"
  check ((← decideFullAccess store goneId false (now + 5)).isOk) "but the request can be settled"

  -- Ended missions, revocation, follow-ups and copies.
  add "fa-ended" "readonly" "remote" sideTags
  let endedId := ((← ask "fa-ended" "Late").fieldStr? "request_id").getD ""
  sql store.missionsDb "UPDATE missions SET status='cancelled' WHERE id='fa-ended';"
  check ((← ask "fa-ended" "Still here").fieldStr? "error" == some "mission_ended") "a stopped agent cannot ask again"
  check (match ← decideFullAccess store endedId true (now + 5) with | .error (409, _) => true | _ => false)
    "an ended agent cannot be upgraded by a stale request"
  check ((← mode "fa-ended").1 == "readonly") "and stays read-only"
  sql store.missionsDb "UPDATE missions SET status='completed' WHERE id='fa-ended';"
  check (match ← decideFullAccess store endedId true (now + 6) with | .error (409, _) => true | _ => false)
    "resuming the agent does not bring its old request back"
  let renewed := ((← ask "fa-ended" "Another reason").fieldStr? "request_id").getD ""
  check (!renewed.isEmpty && renewed != endedId) "it asks again with its current reason"
  -- The user's Stop answers the request; an interruption they did not ask for does not.
  for (id, reason, ends) in [("fa-stopped", "hosted_stop", true), ("fa-restarted", "remote_node_restarted", false)] do
    add id "readonly" "remote" sideTags
    sql store.missionsDb "UPDATE missions SET status='active' WHERE id=?1;" #[id]
    let asked := ((← ask id "Push").fieldStr? "request_id").getD ""
    let .ok _ ← OrbCore.QueueCont.hostedStop store id nowIso reason | throw (IO.userError "full access: stop failed")
    check ((← reqOf id "status") == (if ends then "expired" else "pending")) s!"after {reason} the request is settled only by a Stop"
    check ((← ask id "Push").fieldStr? "error" == (if ends then some "mission_ended" else none)) "and a stopped agent cannot ask"
    check ((← decideFullAccess store asked true (now + 5)).isOk == !ends && (← mode id).1 == (if ends then "readonly" else "writer"))
      "approving later never restarts a stopped agent"
  check (match ← revokeFullAccess? store denyId (now + 9) with | some (.error (409, _)) => true | _ => false)
    "only an approval can be revoked"
  sql store.missionsDb "UPDATE missions SET status='active' WHERE id='fa-side';"
  for (job, state, built) in [("fa-job-running", "running", "writer"), ("fa-job-sending", "submitting", "writer"),
      ("fa-job-reading", "submitting", "readonly"), ("fa-job-done", "succeeded", "writer")] do
    sql store.missionsDb
      ("INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,payload_json,created_at,updated_at) " ++
       "VALUES(?1,'fa-side','n1',?2,json_object('authority_mode',?4),?3,?3);")
      #[job, state, nowIso, built]
  let some (.ok revoked) ← revokeFullAccess? store rid (now + 9) | throw (IO.userError "full access: revoke failed")
  let stop? := revoked.field? "stop"
  check (stop?.bind (·.fieldStr? "mission_id") == some "fa-side" && stop?.bind (·.fieldNat? "run_generation") == some 1)
    "revoking names the exact turn that still has the old tools"
  check ((← mode "fa-side").1 == "readonly" && (← wakes "fa-side").isEmpty) "it is read-only again, with no wake-up that says approved"
  let jobState (job : String) : IO String := do
    let .ok rows ← execParamQuery store.missionsDb "SELECT state FROM remote_node_jobs WHERE job_id=?1;" #[job]
      | throw (IO.userError "full access: read job")
    return ((rows[1]?).bind (·[0]?)).getD ""
  check ((← jobState "fa-job-running") == "cancel_requested" && (← jobState "fa-job-done") == "succeeded") "its running job is told to stop"
  check (← launchRevokedUnlocked store "fa-side" "readonly" "fa-job-sending") "a launch already on its way cannot start"
  check (!(← launchRevokedUnlocked store "fa-side" "readonly" "fa-job-reading")) "a read-only launch on its way is left alone"
  check (← launchRevokedUnlocked store "fa-side" "writer" "fa-job-new") "nor can one prepared with the old tools"
  check (!(← launchRevokedUnlocked store "fa-side" "readonly" "fa-job-new")) "a read-only turn still starts"
  check (!(← launchRevokedUnlocked store "fa-review" "writer" "fa-job-new")) "other missions are not affected"
  check ((← revokeFullAccess? store "missing" now).isNone) "other approvals keep their own revoke path"
  add "fa-follow" "readonly" "remote" sideTags
  let .ok _ ← decideFullAccess store (((← ask "fa-follow" "Go").fieldStr? "request_id").getD "") true (now + 5)
    | throw (IO.userError "full access: follow-up approve failed")
  -- A turn prepared before the answer still runs read-only, so the automatic turn must follow it.
  OrbCore.QueueCont.carryArmedWakeupsForward (execParamQuery store.missionsDb) "fa-follow" 2 nowIso "readonly"
  sql store.missionsDb "UPDATE missions SET run_generation=2 WHERE id='fa-follow';"
  check ((← wakes "fa-follow").size == 1) "a turn that was already starting does not swallow the approval"
  OrbCore.QueueCont.carryArmedWakeupsForward (execParamQuery store.missionsDb) "fa-follow" 3 nowIso "writer"
  check ((← wakes "fa-follow").isEmpty) "a follow-up sent after the approval replaces the automatic turn"
  let .ok copy ← forkOrHandoffMission store "/tmp" { sourceMissionId := "fa-follow", newMissionId := "fa-copy", remoteNodeId? := some "n1", nowAt := nowIso }
    | throw (IO.userError "full access: fork failed")
  check (copy.authorityMode == "readonly" && (← mode "fa-copy").1 == "readonly") "a copy of an upgraded agent starts read-only"

private def exerciseHybridSecretApproval (store : CoreStore) : IO Unit := do
  -- Ensure `mission_continuations` exists in this fresh fixture DB.
  let .ok () ← OrbCore.QueueCont.ensureQueueContSchema store
    | throw (IO.userError "R16a hybrid: ensureQueueContSchema failed")
  let nowSec : UInt64 := 1795700000
  let nowIso := formatEpochIso8601Utc nowSec
  -- Seed a remote mission and a client-placed (local) mission.
  let .ok () ← insertNewMission store {
      id := "m-sec-remote", title := "Remote Secret Mission", status := "awaiting_user", backend := "claudecode",
      modelOverride := "", modelEffort := "", workingDirectory := "/tmp", project := "perso", folder := "",
      createdAt := nowIso, updatedAt := nowIso, totalCostCents := 0, authorityMode := "writer",
      placementKind := "remote_node", reservedDiskGib := 0, nodeBootEpoch := store.bootEpoch,
      tagsJson := "[\"remote-node:uruk\"]", track := "", repo := "", ownerUserId := "admin"
    } | throw (IO.userError "R16a hybrid: insert remote mission failed")
  let .ok () ← insertNewMission store {
      id := "m-sec-client", title := "Client Secret Mission", status := "awaiting_user", backend := "antigravity",
      modelOverride := "", modelEffort := "", workingDirectory := "/tmp", project := "perso", folder := "",
      createdAt := nowIso, updatedAt := nowIso, totalCostCents := 0, authorityMode := "writer",
      placementKind := "client", reservedDiskGib := 0, nodeBootEpoch := store.bootEpoch,
      tagsJson := "[\"placement:client\"]", track := "", repo := "", ownerUserId := "admin"
    } | throw (IO.userError "R16a hybrid: insert client mission failed")

  -- 1. Slow path (remote): queue a secret_request, arm approval wakeup, approve -> continuation becomes due-now.
  let reqRemote ← mcpSecretQueueAction "" store.rootDir "secret_request" "m-sec-remote" "perso" "critical" "" "" "" "need critical" nowSec "mission:m-sec-remote"
  let reqRemoteId := (reqRemote.fieldStr? "request_id").getD ""
  check (!reqRemoteId.isEmpty && reqRemote.fieldStr? "status" == some "pending") "remote secret_request starts pending"
  let armedRemote ← armSecretApprovalWakeup store "m-sec-remote" reqRemoteId "secret_request" "" "critical" nowSec
  check armedRemote "remote secret approval wakeup arms cleanly"
  let .ok cRows1 ← execParamQuery store.missionsDb
    "SELECT trigger_kind, phase FROM mission_continuations WHERE mission_id='m-sec-remote' AND job_id=?1;" #[reqRemoteId]
    | throw (IO.userError "R16a hybrid: read remote cont")
  check (cRows1.size > 1 && cRows1[1]![0]! == "secret_approval" && cRows1[1]![1]! == "1")
    "remote continuation is armed with trigger_kind=secret_approval"
  let targetRemote := JVal.obj #[("id", .str reqRemoteId), ("mission_id", .str "m-sec-remote"), ("bitwarden_project", .str "critical")]
  notifySecretApprovalDecision store targetRemote "approved" (nowSec + 10) (formatEpochIso8601Utc (nowSec + 10)) none
  let .ok cRows2 ← execParamQuery store.missionsDb
    "SELECT trigger_kind, due_epoch, prompt FROM mission_continuations WHERE mission_id='m-sec-remote' AND job_id=?1;" #[reqRemoteId]
    | throw (IO.userError "R16a hybrid: read promoted remote cont")
  check (cRows2.size > 1 && cRows2[1]![0]! == "time" && cRows2[1]![1]! == s!"{nowSec + 10}" &&
    (cRows2[1]![2]!).contains "Secret approval granted")
    "approving remote secret request promotes continuation to due-now time trigger"

  -- 2. Slow path (client/local): arm wakeup, approve -> continuation retired and SSE event emitted for client auto-resume.
  let reqClient ← mcpSecretQueueAction "" store.rootDir "secret_request" "m-sec-client" "perso" "sensitive" "" "" "" "need sensitive" nowSec "mission:m-sec-client"
  let reqClientId := (reqClient.fieldStr? "request_id").getD ""
  let armedClient ← armSecretApprovalWakeup store "m-sec-client" reqClientId "secret_request" "" "sensitive" nowSec
  check armedClient "client secret approval wakeup arms cleanly"
  let seenEvents ← IO.mkRef (#[] : Array (String × String × String))
  let targetClient := JVal.obj #[("id", .str reqClientId), ("mission_id", .str "m-sec-client"), ("bitwarden_project", .str "sensitive")]
  notifySecretApprovalDecision store targetClient "approved" (nowSec + 12) (formatEpochIso8601Utc (nowSec + 12))
    (some (fun mid ty pl => seenEvents.modify (·.push (mid, ty, pl))))
  let evs ← seenEvents.get
  check (evs.size == 1 && evs[0]!.1 == "m-sec-client" && evs[0]!.2.1 == "secret_approval_decided" &&
    evs[0]!.2.2.contains "\"auto_resume\":true" && evs[0]!.2.2.contains "\"auto_resume_host\":\"client\"")
    "approving client secret request broadcasts secret_approval_decided with auto_resume_host=client"
  let .ok cRows3 ← execParamQuery store.missionsDb
    "SELECT phase FROM mission_continuations WHERE mission_id='m-sec-client' AND job_id=?1;" #[reqClientId]
    | throw (IO.userError "R16a hybrid: read client cont")
  check (cRows3.size > 1 && cRows3[1]![0]! == "4") "client continuation is retired after SSE relay"

  -- 3. Sync wait path: mcpSecretWait returns approved for secret_request once status flips to approved.
  let brokerPath := System.FilePath.mk store.rootDir / "secret_broker.json"
  let brokerRaw ← IO.FS.readFile brokerPath
  let broker0 := (OrbBin.Json.parse brokerRaw).toOption.getD (.obj #[])
  let reqs0 := (broker0.fieldArr? "requests").getD #[]
  let reqs1 := reqs0.map fun r =>
    if (r.fieldStr? "id").getD "" == reqRemoteId then
      (r.setField "status" (.str "approved")).setField "grant_id" (.str "grant-sync-1")
    else r
  IO.FS.writeFile brokerPath (renderCompact (broker0.setField "requests" (.arr reqs1)))
  let waited ← mcpSecretWait "" store.rootDir "m-sec-remote" "perso" reqRemoteId "mission:m-sec-remote" false 0 nowSec
  check (waited.fieldStr? "status" == some "approved" && waited.fieldStr? "grant_id" == some "grant-sync-1")
    "mcpSecretWait returns approved for secret_request without calling secret_get"

def run : IO Unit := IO.FS.withTempDir fun root => do
  let .ok store ← openCoreStore (root / "core").toString | throw (IO.userError "R16a Core fixture store")
  try
    exerciseHybridSecretApproval store
    exerciseFullAccess store
    let .ok mc ← openManagedComputeStore (root / "managed.db").toString
      | throw (IO.userError "R16a managed fixture store")
    try withFakeVault root (exercise root store mc)
    finally closeManagedComputeStore mc
  finally closeCoreStore store

end OrbCore.R16aSecretTests
