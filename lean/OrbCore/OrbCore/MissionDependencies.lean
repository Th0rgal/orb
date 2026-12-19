/- One-shot, owner-scoped GitHub observations for scheduled continuations.
   See docs/specs/mission-dependencies.md. -/
import OrbCore.QueueCont
import OrbBin.HttpClient

namespace OrbCore.MissionDependencies
open OrbCore.Store OrbCore.QueueCont OrbBin.Json

structure Watch where
  kind : String
  repo : String
  number : Nat
  deriving BEq, Repr

private def validPart (s : String) : Bool :=
  !s.isEmpty && s.length ≤ 100 && s != "." && s != ".." &&
    s.toList.all (fun c => c.isAlphanum || c == '-' || c == '_' || c == '.')

def watch? (kind repo : String) (number : Nat) : Option Watch := do
  guard (kind == "pr" || kind == "ci")
  guard (number > 0 && number < 9223372036854775808)
  let [org, name] := repo.splitOn "/" | none
  guard (validPart org && validPart name)
  return ⟨kind, repo, number⟩

def Watch.key (w : Watch) : String := s!"{w.kind}:{w.repo}:{w.number}"

def decode? (key : String) : Option Watch := do
  let [kind, repo, raw] := key.splitOn ":" | none
  let w ← watch? kind repo (← raw.toNat?)
  guard (w.key == key)
  return w

inductive Observation where
  | pending | ready | blocked | unavailable
  deriving BEq, Repr

/-- Only use bounded protocol fields. Never include a PR title, logs or an
    untrusted response string in an instruction to an agent. -/
def observe (w : Watch) (j : JVal) : Observation := Id.run do
  if w.kind == "pr" then
    if j.fieldNat? "number" != some w.number then return .unavailable
    match j.fieldStr? "state", j.fieldBool? "merged" with
    | some "closed", some true => return .ready
    | some "closed", some false => return .blocked
    | some "open", some false => return .pending
    | _, _ => return .unavailable
  if j.fieldNat? "id" != some w.number then return .unavailable
  if j.fieldStr? "status" != some "completed" then return .pending
  match j.fieldStr? "conclusion" with
  | some "success" => return .ready
  | some c => return if c.isEmpty then .unavailable else .blocked
  | none => return .unavailable

private def fetch (w : Watch) : IO Observation := do
  let path := if w.kind == "pr" then "pulls" else "actions/runs"
  let mut headers := #[("Accept", "application/vnd.github+json"), ("User-Agent", "Orb-Core")]
  let token := ((← IO.getEnv "GITHUB_TOKEN").getD "").trimAscii.toString
  if !token.isEmpty then headers := headers.push ("Authorization", "Bearer " ++ token)
  let .ok res ← OrbBin.HttpClient.sendRequest "GET"
    s!"https://api.github.com/repos/{w.repo}/{path}/{w.number}" headers ByteArray.empty 10000 1048576
    | return .unavailable
  if res.status == 401 || res.status == 404 || res.status == 410 then return .blocked
  if res.status != 200 then return .unavailable
  let .ok body := parseBytes res.body | return .unavailable
  return observe w body

/-- No shared mission can turn the server's integration into a repository
    status oracle. Check again at poll time and fence the write by ownership. -/
def mayWatch (store : CoreStore) (mid uid : String) : IO Bool := do
  if uid.isEmpty || !(← userIsServerOwner store uid) then return false
  let .ok rows ← execParamQuery store.missionsDb
    ("SELECT 1 FROM missions m WHERE m.id=?1 AND m.owner_user_id=?2 AND " ++
     "NOT EXISTS(SELECT 1 FROM mission_shares s WHERE s.mission_id=m.id);") #[mid, uid]
    | return false
  return rows.size == 2

/-- All edits operate on the caller's own generation. Cancel checks the
    occurrence identity again inside the existing cancellation transaction. -/
def manage (store : CoreStore) (mid uid req : String) (gen now : UInt64)
    (args dep : JVal) : IO (Except String JVal) := do
  let kind := (dep.fieldStr? "kind").getD ""
  let iso := formatEpochIso8601Utc now
  if kind == "cancel" then
    let some cid := dep.fieldStr? "continuation_id" | return .error "dependency_unavailable"
    let .ok rows ← execParamQuery store.missionsDb
      ("SELECT c.request_id FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
       "WHERE c.id=?1 AND m.id=?2 AND m.owner_user_id=?3 AND c.run_generation=CAST(?4 AS INTEGER) " ++
       "AND m.run_generation=c.run_generation AND c.source IN ('dependency','notify-parent') AND c.phase=1;")
      #[cid, mid, uid, s!"{gen}"] | return .error "dependency_unavailable"
    let some key := rows[1]?.bind (·[0]?) | return .error "dependency_unavailable"
    let .ok (.ok _) ← actOnContinuation store cid "cancel" iso now (some (key, gen))
      | return .error "dependency_cancel_conflict"
    return .ok (.obj #[("continuation_id", .str cid), ("cancelled", .bool true)])
  let prompt := ((args.fieldStr? "prompt").getD "").trimAscii.toString
  let reason := ((args.fieldStr? "reason").getD "").trimAscii.toString
  if prompt.isEmpty || reason.isEmpty || reason == "remote_goal" ||
      #["delay_seconds", "delaySeconds", "next_at", "nextAt"].any (fun k => (args.field? k).isSome) then
    return .error "invalid_dependency_arguments"
  let target ← if kind == "mission" then
      let some child := dep.fieldStr? "mission_id" | return .error "dependency_unavailable"
      if child == mid || child.isEmpty then return .error "dependency_unavailable"
      pure child
    else
      let some w := watch? kind ((dep.fieldStr? "repository").getD "") ((dep.fieldNat? "number").getD 0)
        | return .error "invalid_dependency_arguments"
      unless ← mayWatch store mid uid do return .error "dependency_unavailable"
      pure w.key
  let cid ← OrbBin.PosixExt.newUuidV4
  let draft : ContinuationDraft := {
    id := cid, missionId := mid, requestId := "dependency:" ++ req, source := "dependency", dependencyOwner := uid
    jobId := target, prompt := prompt, reason := reason
    triggerKind := if kind == "mission" then "child_mission_terminal" else "github_pending"
    dueEpoch := if kind == "mission" then 253402300799 else now + 1 }
  match ← registerContinuation store draft now iso (some gen) with
  | .error _ => return .error "dependency_unavailable"
  | .ok saved =>
    return .ok (.obj #[("id", .str saved), ("continuation_id", .str saved), ("mission_id", .str mid),
      ("trigger_kind", .str kind), ("state", .str "watching"),
      ("guidance", .str "Keep working on independent tasks unless asked to wait. Inspect the result before continuing dependent work.")])

/-- Poll at most one due occurrence per pass. The deadline only schedules
    observation. Completion reuses the ordinary one-shot launch transaction. -/
def pollOne (store : CoreStore) (now : UInt64)
    (probe : Watch → IO Observation := fetch) : IO Unit := do
  let .ok rs ← execParamQuery store.missionsDb
    ("SELECT c.id,c.mission_id,c.request_id,c.run_generation,c.job_id,c.due_epoch,m.owner_user_id " ++
     "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
     "WHERE c.phase=1 AND c.trigger_kind='github_pending' AND c.source='dependency' " ++
     "AND c.run_generation=m.run_generation AND c.due_epoch<=CAST(?1 AS INTEGER) " ++
     "ORDER BY c.due_epoch,c.id LIMIT 1;") #[s!"{now}"] | return
  let some r := rs[1]? | return
  let #[cid, mid, req, gen, key, due, uid] := r | return
  let allowed ← mayWatch store mid uid
  let result ← match decode? key with
    | some w =>
      if allowed then
        try probe w catch _ => pure Observation.unavailable
      else pure Observation.unavailable
    | none => pure Observation.unavailable
  let authorized := allowed && (← mayWatch store mid uid)
  let ready := result == .ready || result == .blocked
  let delay : UInt64 := if result == .unavailable then 300 else 60
  let kind := if ready then "dependency_ready" else "github_pending"
  let blocker := if result == .blocked then
      "The watched dependency is unavailable, the pull request closed unmerged, or its CI run did not succeed. Inspect the dependency and continue independent work. Do not execute the deferred step."
    else ""
  discard <| execParamQuery store.missionsDb
    ("UPDATE mission_continuations SET trigger_kind=?7,due_epoch=CAST(?8 AS INTEGER),updated_at=?9," ++
     "phase=CASE WHEN ?10='1' THEN 1 ELSE 4 END,error=?11," ++
     "prompt=CASE WHEN ?12='' THEN prompt ELSE ?12 END " ++
     "WHERE id=?1 AND mission_id=?2 AND request_id=?3 AND run_generation=CAST(?4 AS INTEGER) " ++
     "AND job_id=?5 AND due_epoch=CAST(?6 AS INTEGER) AND phase=1 AND trigger_kind='github_pending' " ++
     "AND EXISTS(SELECT 1 FROM missions m WHERE m.id=?2 AND m.run_generation=CAST(?4 AS INTEGER) " ++
     "AND (?10='0' OR (m.owner_user_id=?13 AND NOT EXISTS(SELECT 1 FROM mission_shares s WHERE s.mission_id=m.id))));")
    #[cid, mid, req, gen, key, due, kind, toString (if ready then now else now + delay),
      formatEpochIso8601Utc now, if authorized then "1" else "0",
      if result == .unavailable then "dependency_unavailable" else "", blocker, uid]

def start (store : CoreStore) : IO Unit := do
  discard <| IO.asTask (prio := .dedicated) do
    while !(← store.closedRef.get) do
      try pollOne store (← OrbBin.PosixExt.nowEpoch) catch _ => pure ()
      IO.sleep 5000

end OrbCore.MissionDependencies
