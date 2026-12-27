/-
  OrbCore.QueueCont: R3-C / R3-D persistence for row-level control queues (`SM-04`),
  structured deferred batches (`SM-05`), unified `waiting_rate_limit` (`SM-06`),
  generation-fenced `mission_continuations` (`SM-07`), shared reconcile + supervision
  counters (`SM-09`, `SM-01`), typed-placement `beginMissionRun` (`SM-10`).
  `0 import Lean`, `0 sorryAx`.
-/
import Orb.Lifecycle
import Orb.Kernel
import OrbBin.Json
import OrbBin.PosixExt
import OrbCore.Store

namespace OrbCore.QueueCont

open Orb.Lifecycle
open Orb.Kernel
open OrbBin.Json
open OrbBin.PosixExt
open OrbCore.Store

def deferredBatchSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS deferred_message_batches (" ++
  "mission_id TEXT NOT NULL, batch_seq INTEGER NOT NULL, message_id TEXT NOT NULL, " ++
  "content TEXT NOT NULL, source TEXT NOT NULL DEFAULT '', unpacked INTEGER NOT NULL DEFAULT 1, " ++
  "created_at TEXT NOT NULL DEFAULT '', PRIMARY KEY(mission_id, batch_seq, message_id));"

def queueReceiptsSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS queue_item_receipts (" ++
  "message_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, phase INTEGER NOT NULL DEFAULT 0, " ++
  "claimed_generation INTEGER NOT NULL DEFAULT 0, claim_boot_epoch INTEGER NOT NULL DEFAULT 0, " ++
  "delivered_seq INTEGER NOT NULL DEFAULT 0, edit_revision INTEGER NOT NULL DEFAULT 0, " ++
  "content TEXT NOT NULL DEFAULT '', source TEXT NOT NULL DEFAULT '', " ++
  "updated_at TEXT NOT NULL DEFAULT '');"

def continuationsSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS mission_continuations (" ++
  "id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, run_generation INTEGER NOT NULL, " ++
  "phase INTEGER NOT NULL DEFAULT 1, due_epoch INTEGER NOT NULL DEFAULT 0, " ++
  "trigger_kind TEXT NOT NULL DEFAULT 'time', reason TEXT NOT NULL DEFAULT '', " ++
  "prompt TEXT NOT NULL DEFAULT '', request_id TEXT NOT NULL DEFAULT '', " ++
  "job_id TEXT NOT NULL DEFAULT '', dispatch_job_id TEXT NOT NULL DEFAULT '', scheduler_generation INTEGER, scheduler_prompt_after INTEGER, " ++
  "decision_payload TEXT NOT NULL DEFAULT '{}', decision_resolution TEXT NOT NULL DEFAULT '{}', dependency_owner TEXT NOT NULL DEFAULT '', " ++
  "source TEXT NOT NULL DEFAULT '', " ++
  "error TEXT NOT NULL DEFAULT '', recurrence TEXT NOT NULL DEFAULT '', " ++
  "stop_after_first INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT '', " ++
  "updated_at TEXT NOT NULL DEFAULT '', UNIQUE(mission_id, request_id));"

def supervisionSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS mission_supervision (" ++
  "mission_id TEXT PRIMARY KEY, bg_wait_arms INTEGER NOT NULL DEFAULT 0, " ++
  "stall_consecutive_arms INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '');"

def queueContSchemaSql : String :=
  deferredBatchSchemaSql ++ queueReceiptsSchemaSql ++ continuationsSchemaSql ++ supervisionSchemaSql

def queueContAdditiveAlters : Array String := #[
  "ALTER TABLE missions ADD COLUMN not_before INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN resume_intent INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE mission_continuations ADD COLUMN scheduler_generation INTEGER;",
  "ALTER TABLE mission_continuations ADD COLUMN scheduler_prompt_after INTEGER;",
  "ALTER TABLE mission_continuations ADD COLUMN dispatch_job_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_continuations ADD COLUMN decision_payload TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE mission_continuations ADD COLUMN decision_resolution TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE mission_continuations ADD COLUMN dependency_owner TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE remote_message_queue ADD COLUMN phase INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN claimed_generation INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN claim_boot_epoch INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN delivered_seq INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN edit_revision INTEGER NOT NULL DEFAULT 0;",
  "CREATE UNIQUE INDEX IF NOT EXISTS deferred_message_batches_uuid ON deferred_message_batches(mission_id, message_id);"
]

def isQueueContIntegerCol (col : String) : Bool :=
  col == "not_before" || col == "resume_intent" || col == "phase" ||
  col == "claimed_generation" || col == "claim_boot_epoch" || col == "delivered_seq" ||
  col == "edit_revision" || col == "batch_seq" || col == "unpacked" ||
  col == "run_generation" || col == "scheduler_generation" || col == "scheduler_prompt_after" || col == "due_epoch" || col == "stop_after_first" ||
  col == "bg_wait_arms" || col == "stall_consecutive_arms"

def missionPhaseOfStatus (status : String) : UInt8 :=
  if status == "awaiting_user" || status == "acknowledged" then 0
  else if status == "active" || status == "pending" then 1
  else if status == "waiting_background" then 2
  else if status == "waiting_rate_limit" then 3
  else if status == "interrupted" || status == "paused" || status == "blocked" then 4
  else if status == "completed" then 5
  else if status == "failed" || status == "not_feasible" then 6
  else if status == "cancelled" then 7
  else 1

def statusOfMissionPhase (phase : UInt8) : String :=
  if phase == 0 then "awaiting_user"
  else if phase == 1 then "active"
  else if phase == 2 then "waiting_background"
  else if phase == 3 then "waiting_rate_limit"
  else if phase == 4 then "interrupted"
  else if phase == 5 then "completed"
  else if phase == 6 then "failed"
  else "cancelled"

def ownerTerminalOfStatus (status : String) : UInt8 :=
  if status == "completed" || status == "failed" || status == "cancelled" || status == "not_feasible" then 1 else 0

def ownerBusyOfStatus (status : String) : UInt8 :=
  if status == "active" || status == "pending" || status == "waiting_background" then 1 else 0

def queuePhaseName (phase : UInt8) : String :=
  if phase == 0 then "queued"
  else if phase == 1 then "claimed"
  else if phase == 2 then "delivered"
  else if phase == 3 then "crash_tombstone"
  else "cancelled"

def wakeupPhaseName (phase : UInt8) : String :=
  if phase == 0 then "disarmed"
  else if phase == 1 then "scheduled"
  else if phase == 2 then "queued"
  else if phase == 3 then "superseded"
  else "cancelled"

def continuationApiState (phase : UInt8) (triggerKind : String) : String :=
  if phase == 2 then
    if triggerKind == "delivery" then "waiting_for_client" else "queued"
  else if phase == 3 then "error"
  else if phase == 4 || phase == 0 then "cancelled"
  else "scheduled"

structure QueueClaimResult where
  messageId   : String
  missionId   : String
  content     : String
  source      : String
  deliveredSeq : UInt64
  phase        : UInt8
  deriving Repr

inductive QueueStepCode where
  | ok (rec : QueueClaimResult)
  | notFound
  | rejected (reason : String)
  deriving Repr

private def cell (row : Array String) (i : Nat) : String :=
  (row[i]?).getD ""

private def cellNat (row : Array String) (i : Nat) : Nat :=
  (cell row i).toNat?.getD 0

private def changesOf (rows : Array (Array String)) : Nat :=
  ((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0

private def queuePayloadObj (content missionId : String) (source? : Option String) : String :=
  let sourceJson := match source? with | some s => jsonEscape s | none => "null"
  s!"\{\"message\":\{\"id\":\"\",\"content\":{jsonEscape content},\"mission_id\":{jsonEscape missionId},\"source\":{sourceJson}},\"job_id\":null}"

private def queuePayloadContent? (payload : String) : Option String :=
  (OrbBin.Json.parse payload).toOption.bind (·.field? "message") |>.bind (·.fieldStr? "content")

private def queuePayloadSource? (payload : String) : Option String :=
  (OrbBin.Json.parse payload).toOption.bind (·.field? "message") |>.bind (·.fieldStr? "source")

def stripDeferredTrailer (goal : String) : String × Option String :=
  let nlMarker := "\n<!-- sandboxed:messages:v1:"
  let nlParts := goal.splitOn nlMarker
  if nlParts.length ≥ 2 && (nlParts.getLast!).endsWith " -->" then
    let head := String.intercalate nlMarker (nlParts.dropLast)
    let b64 := ((nlParts.getLast!).dropEnd 4).toString
    (head, some b64)
  else
    let marker := "<!-- sandboxed:messages:v1:"
    let parts := goal.splitOn marker
    if parts.length < 2 then
      (goal, none)
    else
      let head := String.intercalate marker (parts.dropLast)
      let tail := parts.getLast!
      if tail.endsWith " -->" then
        let b64 := (tail.dropEnd 4).toString
        (head, some b64)
      else
        (goal, none)

def hasRawDeferredTrailerMarker (s : String) : Bool :=
  (s.splitOn "<!-- sandboxed:messages:v1:").length > 1

private def isCanonicalUuid (s : String) : Bool :=
  (parseUuidCanonical? s) == some s.toLower

def parseDeferredBatch? (b64 : String) : Except String (Array (String × String)) := do
  let some bytes := base64Decode? b64 | throw "deferred_batch_b64"
  let some txt := String.fromUTF8? bytes | throw "deferred_batch_utf8"
  let .ok jv := OrbBin.Json.parse txt | throw "deferred_batch_json"
  let some arr := jv.fieldArr? "messages" | throw "deferred_batch_messages"
  if arr.isEmpty then throw "deferred_batch_empty"
  let mut out : Array (String × String) := #[]
  let mut seen : Array String := #[]
  for item in arr do
    let some pair := item.asArr? | throw "deferred_batch_pair"
    if pair.size < 2 then throw "deferred_batch_pair"
    let some mid := pair[0]!.asStr? | throw "deferred_batch_id"
    let some content := pair[1]!.asStr? | throw "deferred_batch_content"
    let canon := mid.trimAscii.toString.toLower
    if !isCanonicalUuid canon then throw "deferred_batch_uuid"
    if content.trimAscii.toString.isEmpty then throw "deferred_batch_content"
    if hasRawDeferredTrailerMarker content then throw "deferred_batch_nested_trailer"
    if seen.any (· == canon) then throw "deferred_batch_dup"
    seen := seen.push canon
    out := out.push (canon, content)
  return out

def extractDeferredTrailerStrict (raw : String) : Except String (String × Option (Array (String × String))) := do
  let (plain, b64?) := stripDeferredTrailer raw
  match b64? with
  | none =>
    if hasRawDeferredTrailerMarker raw then
      throw "deferred_batch_unterminated"
    return (raw, none)
  | some b64 =>
    if hasRawDeferredTrailerMarker plain then
      throw "deferred_batch_multiple"
    let msgs ← parseDeferredBatch? b64
    return (plain, some msgs)

def persistDeferredBatch
    (st : CoreStore) (missionId source createdAt : String) (msgs : Array (String × String)) :
    IO (Except String Nat) :=
  withImmediateTx st.missionsDb do
    let seqRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(MAX(batch_seq),0) FROM deferred_message_batches WHERE mission_id=?1;" #[missionId]
    let .ok srs := seqRows | return .error "deferred_seq_failed"
    let nextSeq := changesOf srs + 1
    let mut n : Nat := 0
    for (mid, content) in msgs do
      let dup ← execParamQueryUnlocked st.missionsDb
        "SELECT 1 FROM deferred_message_batches WHERE mission_id=?1 AND message_id=?2 LIMIT 1;"
        #[missionId, mid]
      let .ok drs := dup | return .error "deferred_dup_select_failed"
      if drs.size > 1 then return .error "deferred_batch_dup"
      let ins ← execParamQueryUnlocked st.missionsDb
        ("INSERT INTO deferred_message_batches(mission_id,batch_seq,message_id,content,source,unpacked,created_at) " ++
         "VALUES(?1,?2,?3,?4,?5,1,?6);")
        #[missionId, s!"{nextSeq}", mid, content, source, createdAt]
      if let .error e := ins then
        if (e.toLower.splitOn "unique").length > 1 then return .error "deferred_batch_dup"
        return .error e
      n := n + 1
    return .ok n

def unpackDeferredGoal
    (st : CoreStore) (missionId source createdAt : String) : IO (Except String Nat) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(deferred_goal,'') FROM missions WHERE id=?1;" #[missionId]
    let .ok rs := rows | return .error "deferred_goal_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    let goal := cell (rs[1]!) 0
    match extractDeferredTrailerStrict goal with
    | .error e => return .error e
    | .ok (_, none) => return .ok 0
    | .ok (stripped, some msgs) =>
        let seqRows ← execParamQueryUnlocked st.missionsDb
          "SELECT COALESCE(MAX(batch_seq),0) FROM deferred_message_batches WHERE mission_id=?1;" #[missionId]
        let .ok srs := seqRows | return .error "deferred_seq_failed"
        let nextSeq := changesOf srs + 1
        for (mid, content) in msgs do
          let dup ← execParamQueryUnlocked st.missionsDb
            "SELECT 1 FROM deferred_message_batches WHERE mission_id=?1 AND message_id=?2 LIMIT 1;"
            #[missionId, mid]
          let .ok drs := dup | return .error "deferred_dup_select_failed"
          if drs.size > 1 then return .error "deferred_batch_dup"
          let ins ← execParamQueryUnlocked st.missionsDb
            ("INSERT INTO deferred_message_batches(mission_id,batch_seq,message_id,content,source,unpacked,created_at) " ++
             "VALUES(?1,?2,?3,?4,?5,1,?6);")
            #[missionId, s!"{nextSeq}", mid, content, source, createdAt]
          if let .error e := ins then
            if (e.toLower.splitOn "unique").length > 1 then return .error "deferred_batch_dup"
            return .error e
        let upd ← execParamQueryUnlocked st.missionsDb
          "UPDATE missions SET deferred_goal=?2 WHERE id=?1;" #[missionId, stripped]
        match upd with
        | .error e => return .error e
        | .ok _ => return .ok msgs.size

def enqueueStructuredFollowup
    (st : CoreStore) (userId messageId missionId content source createdAt : String) :
    IO (Except String String) := do
  match extractDeferredTrailerStrict content with
  | .error e => return .error e
  | .ok (plain, msgs?) =>
    withImmediateTx st.missionsDb do
      let existing ← execParamQueryUnlocked st.missionsDb
        "SELECT payload FROM remote_message_queue WHERE user_id=?1 AND message_id=?2;" #[userId, messageId]
      let .ok ers := existing | return .error "queue_select_failed"
      if ers.size > 1 then
        return .ok ((queuePayloadContent? (cell (ers[1]!) 0)).getD plain)
      let recExisting ← execParamQueryUnlocked st.missionsDb
        "SELECT content FROM queue_item_receipts WHERE message_id=?1;" #[messageId]
      let .ok rers := recExisting | return .error "queue_receipt_select_failed"
      if rers.size > 1 then
        return .ok (cell (rers[1]!) 0)
      if plain.trimAscii.toString.isEmpty then return .error "deferred_batch_content"
      let stored := plain
      let ins ← execParamQueryUnlocked st.missionsDb
        ("INSERT INTO remote_message_queue(user_id,message_id,mission_id,payload,state,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision) " ++
         "VALUES(?1,?2,?3,?4,'waiting',0,0,0,0,0);")
        #[userId, messageId, missionId, queuePayloadObj stored missionId (some source)]
      if let .error e := ins then return .error e
      if let some msgs := msgs? then
        let seqRows ← execParamQueryUnlocked st.missionsDb
          "SELECT COALESCE(MAX(batch_seq),0) FROM deferred_message_batches WHERE mission_id=?1;" #[missionId]
        let .ok srs := seqRows | return .error "deferred_seq_failed"
        let nextSeq := changesOf srs + 1
        for (mid, body) in msgs do
          let dup ← execParamQueryUnlocked st.missionsDb
            "SELECT 1 FROM deferred_message_batches WHERE mission_id=?1 AND message_id=?2 LIMIT 1;"
            #[missionId, mid]
          let .ok drs := dup | return .error "deferred_dup_select_failed"
          if drs.size > 1 then return .error "deferred_batch_dup"
          let bins ← execParamQueryUnlocked st.missionsDb
            ("INSERT INTO deferred_message_batches(mission_id,batch_seq,message_id,content,source,unpacked,created_at) " ++
             "VALUES(?1,?2,?3,?4,?5,1,?6);")
            #[missionId, s!"{nextSeq}", mid, body, source, createdAt]
          if let .error e := bins then
            if (e.toLower.splitOn "unique").length > 1 then return .error "deferred_batch_dup"
            return .error e
      let rec ← execParamQueryUnlocked st.missionsDb
        ("INSERT INTO queue_item_receipts(message_id,mission_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content,source,updated_at) " ++
         "VALUES(?1,?2,0,0,0,0,0,?3,?4,?5) ON CONFLICT(message_id) DO NOTHING;")
        #[messageId, missionId, stored, source, createdAt]
      match rec with
      | .error e => return .error e
      | .ok _ => return .ok stored

private def loadQueueRow
    (st : CoreStore) (userId messageId : String) :
    IO (Except String (Option (Array String))) := do
  let rows ← execParamQueryUnlocked st.missionsDb
    ("SELECT message_id,mission_id,payload,COALESCE(phase,0),COALESCE(claimed_generation,0)," ++
     "COALESCE(claim_boot_epoch,0),COALESCE(delivered_seq,0),COALESCE(edit_revision,0),state," ++
     "CASE WHEN json_valid(payload) AND json_extract(payload,'$.job_id') IS NOT NULL THEN 1 ELSE 0 END " ++
     "FROM remote_message_queue WHERE user_id=?1 AND message_id=?2;")
    #[userId, messageId]
  match rows with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok none else return .ok (some (rs[1]!))

/-- Compute the effective queue phase, respecting legacy `state` strings and
    job-bound rows (`payload.job_id IS NOT NULL`) so started/delivered/job-bound
    rows can never be cancelled, edited, or double-claimed even if `phase` is `0`. -/
private def effectiveQueuePhase (rawPhase : UInt8) (state : String) (hasJobId : Bool) : UInt8 :=
  if rawPhase != 0 then rawPhase
  else if hasJobId then 1
  else
    let st := state.trimAscii.toString.toLower
    if st == "claimed" then 1
    else if st == "delivered" then 2
    else if st == "crash_tombstone" then 3
    else if st == "cancelled" then 4
    else 0

def stepQueueItem
    (st : CoreStore) (userId messageId : String) (op : UInt8)
    (runGeneration nodeBootEpoch deliverySeq nowAt : String)
    (uncertain operatorConfirmed : UInt8 := 0) (nextContent : String := "") :
    IO (Except String QueueStepCode) :=
  withImmediateTx st.missionsDb do
    let loaded ← loadQueueRow st userId messageId
    let .ok row? := loaded | return .error "queue_load_failed"
    let some row := row? | return .ok .notFound
    let mid := cell row 1
    let payload := cell row 2
    let rawPhase := cellNat row 3 |>.toUInt8
    let claimedGen := cellNat row 4 |>.toUInt64
    let claimBoot := cellNat row 5 |>.toUInt64
    let delivered := cellNat row 6 |>.toUInt64
    let editRev := cellNat row 7 |>.toUInt32
    let state := cell row 8
    let hasJobId := cellNat row 9 != 0
    let phase := effectiveQueuePhase rawPhase state hasJobId
    let content := (queuePayloadContent? payload).getD ""
    let source := (queuePayloadSource? payload).getD ""
    let runGen := (runGeneration.toNat?.getD 0).toUInt64
    let boot := (nodeBootEpoch.toNat?.getD 0).toUInt64
    let seq := (deliverySeq.toNat?.getD 0).toUInt64
    let pendingRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id=?1 AND unpacked=0;" #[mid]
    let .ok prs := pendingRows | return .error "deferred_pending_select_failed"
    let pendingUnpacked := changesOf prs
    let mGoalRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(deferred_goal,'') FROM missions WHERE id=?1;" #[mid]
    let .ok mgrs := mGoalRows | return .error "deferred_goal_select_failed"
    let mGoal := if mgrs.size > 1 then cell (mgrs[1]!) 0 else ""
    let deferred : UInt8 :=
      if hasRawDeferredTrailerMarker content || hasRawDeferredTrailerMarker payload ||
         hasRawDeferredTrailerMarker mGoal || pendingUnpacked > 0 then 0 else 1
    let editContent : Except String String :=
      if op != 6 then .ok content
      else match extractDeferredTrailerStrict nextContent with
        | .error e => .error e
        | .ok (_plain, some _) => .error "deferred_batch_edit_trailer"
        | .ok (plain, none) =>
          if plain.trimAscii.toString.isEmpty then .error "deferred_batch_content" else .ok plain
    let .ok nextPlain := editContent | return .error (match editContent with | .error e => e | .ok _ => "err")
    let (nextSlice, effs) := stepQueueSlice
      { phaseCode := phase, claimedGeneration := claimedGen, claimBootEpoch := claimBoot,
        deliveredSeq := delivered, editRevision := editRev }
      { opCode := op, deferredUnpacked := deferred, durablyStarted := 1,
        uncertainTimeout := (if uncertain == 1 then 1 else 0),
        operatorConfirmedNotDelivered := operatorConfirmed,
        contentNonEmpty := (if nextPlain.trimAscii.toString.isEmpty then 0 else 1),
        runGeneration := runGen, nodeBootEpoch := boot, deliverySeq := seq }
    if effs.isEmpty then
      return .ok (.rejected s!"queue_admit:{phase}:{op}")
    let (nextPhase, nextClaimed, nextSeq) :=
      match effs with
      | .persistQueuePhase ph cg ds :: _ => (ph, cg, ds)
      | _ => (nextSlice.phaseCode, nextSlice.claimedGeneration, nextSlice.deliveredSeq)
    let nextBoot := nextSlice.claimBootEpoch
    let nextEdit : UInt32 := nextSlice.editRevision
    let nextContentStored := if op == 6 then nextPlain else content
    let nextState :=
      if nextPhase == 0 then "waiting"
      else if nextPhase == 1 then "claimed"
      else if nextPhase == 2 then "delivered"
      else if nextPhase == 3 then "crash_tombstone"
      else "cancelled"
    let upd ← execParamQueryUnlocked st.missionsDb
      ("UPDATE remote_message_queue SET phase=?3,claimed_generation=?4,claim_boot_epoch=?5,delivered_seq=?6," ++
       "edit_revision=?7,state=?8,payload=CASE WHEN ?9='' THEN payload ELSE json_set(payload,'$.message.content',?9) END " ++
       "WHERE user_id=?1 AND message_id=?2 AND COALESCE(phase,0)=CAST(?10 AS INTEGER) AND COALESCE(edit_revision,0)=CAST(?11 AS INTEGER);")
      #[userId, messageId, s!"{nextPhase.toNat}", s!"{nextClaimed}", s!"{nextBoot}", s!"{nextSeq}",
        s!"{nextEdit}", nextState, if op == 6 then nextContentStored else "", s!"{rawPhase.toNat}", s!"{editRev}"]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "queue_changes_failed"
    if changesOf crs == 0 then return .ok (.rejected "queue_cas_lost")
    let rec ← execParamQueryUnlocked st.missionsDb
      ("INSERT INTO queue_item_receipts(message_id,mission_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content,source,updated_at) " ++
       "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10) " ++
       "ON CONFLICT(message_id) DO UPDATE SET phase=excluded.phase,claimed_generation=excluded.claimed_generation," ++
       "claim_boot_epoch=excluded.claim_boot_epoch,delivered_seq=excluded.delivered_seq,edit_revision=excluded.edit_revision," ++
       "content=excluded.content,updated_at=excluded.updated_at;")
      #[messageId, mid, s!"{nextPhase.toNat}", s!"{nextClaimed}", s!"{nextBoot}", s!"{nextSeq}",
        s!"{nextEdit}", nextContentStored, source, nowAt]
    match rec with
    | .error e => return .error e
    | .ok _ =>
      return .ok (.ok {
        messageId := messageId, missionId := mid, content := nextContentStored, source := source,
        deliveredSeq := nextSeq, phase := nextPhase
      })

def queueItemBlocksEdit (st : CoreStore) (userId messageId : String) : IO (Except String Bool) := do
  let rows ← execParamQuery st.missionsDb
    ("SELECT COALESCE(phase,0),state," ++
     "CASE WHEN json_valid(payload) AND json_extract(payload,'$.job_id') IS NOT NULL THEN 1 ELSE 0 END " ++
     "FROM remote_message_queue WHERE user_id=?1 AND message_id=?2;")
    #[userId, messageId]
  match rows with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok false
    let phase := cellNat (rs[1]!) 0
    let state := cell (rs[1]!) 1
    let hasJobId := cellNat (rs[1]!) 2 != 0
    return .ok (hasJobId || phase == 1 || phase == 2 || phase == 3 || phase == 4 ||
      state == "claimed" || state == "delivered" || state == "crash_tombstone" || state == "cancelled")

/-- Atomically cancel all eligible waiting (unclaimed, non-job-bound) queued rows
    for `missionId` inside one `BEGIN IMMEDIATE` transaction (`FUP-01`). -/
def cancelMissionWaitingQueue (st : CoreStore) (userId missionId nowAt : String) : IO (Except String Nat) :=
  withImmediateTx st.missionsDb do
    let qRows ← execParamQueryUnlocked st.missionsDb
      ("SELECT message_id, COALESCE(payload,''), COALESCE(edit_revision,0) " ++
       "FROM remote_message_queue WHERE user_id=?1 AND mission_id=?2 AND state='waiting' AND COALESCE(phase,0)=0 " ++
       "AND (NOT json_valid(payload) OR json_extract(payload,'$.job_id') IS NULL) ORDER BY rowid ASC;")
      #[userId, missionId]
    let .ok rs := qRows | return .error "queue_read_failed"
    let mut cancelled : Nat := 0
    for i in [1:rs.size] do
      let messageId := (cell rs[i]! 0).trimAscii.toString
      if messageId.isEmpty then continue
      let payload := cell rs[i]! 1
      let editRev := cellNat rs[i]! 2
      let content := (queuePayloadContent? payload).getD ""
      let source := (queuePayloadSource? payload).getD ""
      let upd ← execParamQueryUnlocked st.missionsDb
        ("UPDATE remote_message_queue SET phase=4, state='cancelled' " ++
         "WHERE user_id=?1 AND message_id=?2 AND state='waiting' AND COALESCE(phase,0)=0 " ++
         "AND (NOT json_valid(payload) OR json_extract(payload,'$.job_id') IS NULL);")
        #[userId, messageId]
      if let .error e := upd then return .error e
      let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok crs := ch | return .error "queue_changes_failed"
      if changesOf crs > 0 then
        let rec ← execParamQueryUnlocked st.missionsDb
          ("INSERT INTO queue_item_receipts(message_id,mission_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content,source,updated_at) " ++
           "VALUES(?1,?2,4,0,0,0,?3,?4,?5,?6) " ++
           "ON CONFLICT(message_id) DO UPDATE SET phase=4,updated_at=excluded.updated_at;")
          #[messageId, missionId, s!"{editRev}", content, source, nowAt]
        if let .error e := rec then return .error e
        cancelled := cancelled + 1
    return .ok cancelled

/-- Release a claimed (`phase=1`) queue row back to `waiting` (`phase=0`) after a
    definite pre-accept dispatch refusal (never after uncertain acceptance) so the
    remote follow-up pump can retry without losing the message (`RUN-10`/`FUP-02`). -/
def releaseClaimedQueueItem (st : CoreStore) (userId messageId nowAt : String) : IO (Except String Bool) :=
  withImmediateTx st.missionsDb do
    let upd ← execParamQueryUnlocked st.missionsDb
      ("UPDATE remote_message_queue SET phase=0, state='waiting', claimed_generation=0, claim_boot_epoch=0 " ++
       "WHERE user_id=?1 AND message_id=?2 AND COALESCE(phase,0)=1 AND state='claimed';")
      #[userId, messageId]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "queue_changes_failed"
    if changesOf crs == 0 then return .ok false
    let rec ← execParamQueryUnlocked st.missionsDb
      "UPDATE queue_item_receipts SET phase=0, claimed_generation=0, claim_boot_epoch=0, updated_at=?2 WHERE message_id=?1 AND phase=1;"
      #[messageId, nowAt]
    if let .error e := rec then return .error e
    return .ok true

def parkRateLimit
    (st : CoreStore) (missionId : String) (notBefore nowEpoch : UInt64) (resumeIntent : UInt8)
    (updatedAt : String) : IO (Except String Unit) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT status,superseded_by_mission_id,COALESCE(owner_epoch,1),COALESCE(state_revision,1) FROM missions WHERE id=?1;" #[missionId]
    let .ok rs := rows | return .error "rate_limit_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    let status := cell (rs[1]!) 0
    let superseded : UInt8 := if (cell (rs[1]!) 1).isEmpty then 0 else 1
    let ownerEpoch := cellNat (rs[1]!) 2 |>.toUInt64
    let stateRev := cellNat (rs[1]!) 3 |>.toUInt32
    let phase := missionPhaseOfStatus status
    let (nextState, effs) := stepMissionSlice
      { phaseCode := phase, superseded := superseded, resumeIntent := 0, ownerEpoch := ownerEpoch, notBeforeEpoch := 0, stateRevision := stateRev }
      { opCode := 3, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := resumeIntent, callerEpoch := ownerEpoch, nowEpoch := nowEpoch, reqNotBefore := notBefore, markSuperseded := 0 }
    if effs.isEmpty then return .error s!"rate_limit_park_rejected:{status}"
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET status='waiting_rate_limit',not_before=?2,resume_intent=?3,terminal_reason='usage_limit_wait',state_revision=?4,updated_at=?5 WHERE id=?1 AND status=?6 AND COALESCE(state_revision,1)=CAST(?7 AS INTEGER);"
      #[missionId, s!"{nextState.notBeforeEpoch}", s!"{nextState.resumeIntent.toNat}", s!"{nextState.stateRevision}", updatedAt, status, s!"{stateRev}"]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "rate_limit_changes_failed"
    if changesOf crs == 0 then return .error "rate_limit_cas_lost"
    return .ok ()

def resumeRateLimit
    (st : CoreStore) (missionId : String) (nowEpoch : UInt64) (updatedAt : String) :
    IO (Except String Unit) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT status,COALESCE(not_before,0),COALESCE(resume_intent,0),superseded_by_mission_id,COALESCE(owner_epoch,1),COALESCE(state_revision,1) FROM missions WHERE id=?1;" #[missionId]
    let .ok rs := rows | return .error "rate_limit_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    let status := cell (rs[1]!) 0
    let notBefore := cellNat (rs[1]!) 1 |>.toUInt64
    let intent := cellNat (rs[1]!) 2 |>.toUInt8
    let superseded : UInt8 := if (cell (rs[1]!) 3).isEmpty then 0 else 1
    let ownerEpoch := cellNat (rs[1]!) 4 |>.toUInt64
    let stateRev := cellNat (rs[1]!) 5 |>.toUInt32
    let phase := missionPhaseOfStatus status
    let (nextState, effs) := stepMissionSlice
      { phaseCode := phase, superseded := superseded, resumeIntent := intent, ownerEpoch := ownerEpoch, notBeforeEpoch := notBefore, stateRevision := stateRev }
      { opCode := 4, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := intent, callerEpoch := ownerEpoch, nowEpoch := nowEpoch, reqNotBefore := notBefore, markSuperseded := 0 }
    if effs.isEmpty then return .error s!"rate_limit_resume_rejected:{status}"
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET status='active',not_before=0,resume_intent=0,terminal_reason='',state_revision=?2,updated_at=?3 WHERE id=?1 AND status='waiting_rate_limit' AND COALESCE(state_revision,1)=CAST(?4 AS INTEGER);"
      #[missionId, s!"{nextState.stateRevision}", updatedAt, s!"{stateRev}"]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "rate_limit_changes_failed"
    if changesOf crs == 0 then return .error "rate_limit_cas_lost"
    return .ok ()

structure ContinuationDraft where
  id           : String
  missionId    : String
  requestId    : String
  prompt       : String
  reason       : String
  source       : String
  triggerKind  : String
  jobId        : String := ""
  dueEpoch     : UInt64
  recurrence   : String := ""
  stopAfterFirst : Bool := true
  dependencyOwner : String := ""
  deriving Repr

def registerContinuation
    (st : CoreStore) (d : ContinuationDraft) (nowEpoch : UInt64) (nowAt : String)
    (callerGeneration? : Option UInt64 := none) :
    IO (Except String String) :=
  withImmediateTx st.missionsDb do
    let isoNow := normalizeContinuationIso8601 nowAt nowEpoch
    let mrows ← execParamQueryUnlocked st.missionsDb
      "SELECT status,COALESCE(run_generation,1) FROM missions WHERE id=?1;" #[d.missionId]
    let .ok mrs := mrows | return .error "continuation_mission_select_failed"
    if mrs.size ≤ 1 then return .error "mission_not_found"
    let status := cell (mrs[1]!) 0
    let runGen := cellNat (mrs[1]!) 1 |>.toUInt64
    let effTrigger := if d.triggerKind == "job" then "durable_job_terminal" else d.triggerKind
    -- Only internal run-owned writers may arm retries, and only the user's answer arms `full-access`. Automation payloads
    -- supply their own source and must never overwrite a timer as a retry.
    if status == "acknowledged" || runRetrySources.contains d.source || d.source == "full-access" then
      return .error "continuation_arm_rejected"
    if let some callerGen := callerGeneration? then
      if callerGen != runGen then
        return .error "stale_run_generation"
    if d.source == "dependency" then
      -- Recheck the caller and the direct child under the write lock. A
      -- concurrent transfer or reparent must not create a cross-tenant watch.
      let .ok scope ← execParamQueryUnlocked st.missionsDb
        ("SELECT 1 FROM missions m WHERE m.id=?1 AND m.owner_user_id=?2 AND " ++
         "((?3='child_mission_terminal' AND EXISTS(SELECT 1 FROM missions ch WHERE ch.id=?4 " ++
         "AND ch.parent_mission_id=m.id AND ch.owner_user_id=m.owner_user_id)) OR " ++
         "(?3='github_pending' AND ?2<>'' AND EXISTS(SELECT 1 FROM users u WHERE u.id=?2 AND u.role='admin' AND u.disabled=0) " ++
         "AND NOT EXISTS(SELECT 1 FROM mission_shares s WHERE s.mission_id=m.id)));")
        #[d.missionId, d.dependencyOwner, effTrigger, d.jobId] | return .error "dependency_unavailable"
      if scope.size != 2 then return .error "dependency_unavailable"
    let existing ← execParamQueryUnlocked st.missionsDb
      "SELECT id,phase,run_generation,dependency_owner FROM mission_continuations WHERE mission_id=?1 AND request_id=?2;"
      #[d.missionId, d.requestId]
    let .ok ers := existing | return .error "continuation_select_failed"
    if ers.size > 1 then
      if d.source == "dependency" && cell (ers[1]!) 3 != d.dependencyOwner then
        return .error "dependency_unavailable"
      let prevId := cell (ers[1]!) 0
      let prevPhase := cellNat (ers[1]!) 1 |>.toUInt8
      let prevGen := cellNat (ers[1]!) 2 |>.toUInt64
      if prevGen != runGen || prevPhase == 4 || prevPhase == 3 then
        return .error "stale_run_generation"
      return .ok prevId
    if effTrigger == "time" then
      let prior ← execParamQueryUnlocked st.missionsDb
        ("SELECT id,phase,run_generation,due_epoch FROM mission_continuations WHERE mission_id=?1 AND " ++
         missionTimerSql "" ++ " AND phase=1 ORDER BY id ASC;")
        #[d.missionId]
      let .ok prs := prior | return .error "continuation_prior_failed"
      if prs.size > 1 then
        let row1 := prs[1]!
        let prevId := cell row1 0
        let admit1 := verifyWakeupContinuationAdmit
          (cellNat row1 1 |>.toUInt8) 1 (ownerTerminalOfStatus status) (ownerBusyOfStatus status)
          (cellNat row1 2 |>.toUInt64) runGen d.dueEpoch nowEpoch
        if admit1 != 1 then return .error "continuation_replace_rejected"
        for i in [2:prs.size] do
          let extra := prs[i]!
          let cancelAdmit := verifyWakeupContinuationAdmit
            (cellNat extra 1 |>.toUInt8) 4 (ownerTerminalOfStatus status) (ownerBusyOfStatus status)
            (cellNat extra 2 |>.toUInt64) runGen d.dueEpoch nowEpoch
          if cancelAdmit != 1 then return .error "continuation_replace_rejected"
          let rev ← execParamQueryUnlocked st.missionsDb
            "UPDATE mission_continuations SET phase=4,updated_at=?2 WHERE id=?1 AND phase=1;"
            #[cell extra 0, isoNow]
          if let .error e := rev then return .error e
          let rch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
          let .ok rcrs := rch | return .error "continuation_changes_failed"
          if changesOf rcrs == 0 then return .error "continuation_replace_rejected"
        let upd ← execParamQueryUnlocked st.missionsDb
          "UPDATE mission_continuations SET phase=1,run_generation=?2,due_epoch=?3,prompt=?4,reason=?5,source=?6,request_id=?7,error='',dispatch_job_id='',scheduler_generation=NULL,scheduler_prompt_after=NULL,recurrence=?9,stop_after_first=CAST(?10 AS INTEGER),updated_at=?8 WHERE id=?1 AND phase=1;"
          #[prevId, s!"{runGen}", s!"{d.dueEpoch}", d.prompt, d.reason, d.source, d.requestId, isoNow, d.recurrence, if d.stopAfterFirst then "1" else "0"]
        if let .error e := upd then return .error e
        let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
        let .ok crs := ch | return .error "continuation_changes_failed"
        if changesOf crs == 0 then return .error "continuation_replace_rejected"
        return .ok prevId
    else if !d.jobId.isEmpty then
      let prior ← execParamQueryUnlocked st.missionsDb
        ("SELECT id,phase,run_generation FROM mission_continuations WHERE mission_id=?1 AND job_id=?2 AND phase=1 " ++
         "AND (trigger_kind=?3 OR (?3='github_pending' AND trigger_kind='dependency_ready') " ++
         "OR (?3='durable_job_terminal' AND trigger_kind='job')) ORDER BY id ASC;")
        #[d.missionId, d.jobId, effTrigger]
      let .ok prs := prior | return .error "continuation_job_prior_failed"
      if prs.size > 1 then
        let row := prs[1]!
        let prevId := cell row 0
        let admit := verifyWakeupContinuationAdmit
          (cellNat row 1 |>.toUInt8) 1 (ownerTerminalOfStatus status) (ownerBusyOfStatus status)
          (cellNat row 2 |>.toUInt64) runGen d.dueEpoch nowEpoch
        if admit != 1 then return .error "continuation_replace_rejected"
        for i in [2:prs.size] do
          let extra := prs[i]!
          let cancelAdmit := verifyWakeupContinuationAdmit
            (cellNat extra 1 |>.toUInt8) 4 (ownerTerminalOfStatus status) (ownerBusyOfStatus status)
            (cellNat extra 2 |>.toUInt64) runGen d.dueEpoch nowEpoch
          if cancelAdmit != 1 then return .error "continuation_replace_rejected"
          let rev ← execParamQueryUnlocked st.missionsDb
            "UPDATE mission_continuations SET phase=4,updated_at=?2 WHERE id=?1 AND phase=1;"
            #[cell extra 0, isoNow]
          if let .error e := rev then return .error e
          let rch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
          let .ok rcrs := rch | return .error "continuation_changes_failed"
          if changesOf rcrs == 0 then return .error "continuation_replace_rejected"
        let upd ← execParamQueryUnlocked st.missionsDb
          "UPDATE mission_continuations SET run_generation=?2,due_epoch=?3,prompt=?4,reason=?5,source=?6,request_id=?7,error='',dispatch_job_id='',scheduler_generation=NULL,scheduler_prompt_after=NULL,recurrence=?9,stop_after_first=CAST(?10 AS INTEGER),trigger_kind=?11,dependency_owner=?12,updated_at=?8 WHERE id=?1 AND phase=1;"
          #[prevId, s!"{runGen}", s!"{d.dueEpoch}", d.prompt, d.reason, d.source, d.requestId, isoNow, d.recurrence, if d.stopAfterFirst then "1" else "0", effTrigger, d.dependencyOwner]
        if let .error e := upd then return .error e
        let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
        let .ok crs := ch | return .error "continuation_changes_failed"
        if changesOf crs == 0 then return .error "continuation_replace_rejected"
        return .ok prevId
    let admit := verifyWakeupContinuationAdmit
      0 0 (ownerTerminalOfStatus status) (ownerBusyOfStatus status) 0 runGen d.dueEpoch nowEpoch
    if admit != 1 then
      if runGen == 0 then return .error "stale_run_generation"
      return .error "continuation_arm_rejected"
    let ins ← execParamQueryUnlocked st.missionsDb
      ("INSERT INTO mission_continuations(id,mission_id,run_generation,phase,due_epoch,trigger_kind,reason,prompt,request_id,job_id,source,error,recurrence,stop_after_first,created_at,updated_at,dependency_owner) " ++
       "VALUES(?1,?2,?3,1,?4,?5,?6,?7,?8,?9,?10,'',?11,?12,?13,?13,?14);")
      #[d.id, d.missionId, s!"{runGen}", s!"{d.dueEpoch}", effTrigger, d.reason, d.prompt, d.requestId,
        d.jobId, d.source, d.recurrence, if d.stopAfterFirst then "1" else "0", isoNow, d.dependencyOwner]
    match ins with
    | .error e => return .error e
    | .ok _ => return .ok d.id

def bumpRunGenerationFence (st : CoreStore) (missionId nowAt : String) : IO (Except String UInt64) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(run_generation,1),status,COALESCE(state_revision,0) FROM missions WHERE id=?1;" #[missionId]
    let .ok rs := rows | return .error "fence_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    if ownerTerminalOfStatus (cell (rs[1]!) 1) == 1 then return .error "mission_terminal"
    let cur := cellNat (rs[1]!) 0 |>.toUInt64
    let curRev := cellNat (rs[1]!) 2 |>.toUInt32
    if cur == 0xFFFFFFFFFFFFFFFF then return .error "run_generation_overflow"
    if curRev == 0xFFFFFFFF then return .error "state_revision_overflow"
    let next := cur + 1
    let nextRev := curRev + 1
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET run_generation=?2,state_revision=?3,updated_at=?4 WHERE id=?1 AND COALESCE(run_generation,1)=CAST(?5 AS INTEGER) AND COALESCE(state_revision,0)=CAST(?6 AS INTEGER) AND status NOT IN ('completed','failed','cancelled','not_feasible');"
      #[missionId, s!"{next}", s!"{nextRev}", nowAt, s!"{cur}", s!"{curRev}"]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "fence_changes_failed"
    if changesOf crs == 0 then return .error "fence_cas_lost"
    return .ok next

/-- Caller holds the immediate mission transaction, including its ownership check. -/
def revokeContinuationsUnlocked
    (st : CoreStore) (missionId nowAt : String) (alsoOutbox : Bool) : IO (Except String Nat) := do
  let isoNow := normalizeContinuationIso8601 nowAt
  let armed ← execParamQueryUnlocked st.missionsDb
    "SELECT id,phase,run_generation FROM mission_continuations WHERE mission_id=?1 AND phase=1;" #[missionId]
  let .ok ars := armed | return .error "continuation_list_failed"
  let mut n : Nat := 0
  for i in [1:ars.size] do
    let row := ars[i]!
    let admit := verifyWakeupContinuationAdmit (cellNat row 1 |>.toUInt8) 4 0 0 (cellNat row 2 |>.toUInt64) (cellNat row 2 |>.toUInt64) 0 1
    if admit == 1 then
      let upd ← execParamQueryUnlocked st.missionsDb
        "UPDATE mission_continuations SET phase=4,error='revoked',updated_at=?2 WHERE id=?1 AND phase=1 AND run_generation=CAST(?3 AS INTEGER);"
        #[cell row 0, isoNow, s!"{cellNat row 2}"]
      if let .error e := upd then return .error e
      let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok crs := ch | return .error "continuation_changes_failed"
      if changesOf crs > 0 then
        n := n + 1
  if alsoOutbox then
    let q ← execParamQueryUnlocked st.missionsDb
      "UPDATE effect_outbox SET delivered=0,phase=5,updated_at=?2 WHERE mission_id=?1 AND delivered=0 AND phase<2;"
      #[missionId, isoNow]
    if let .error e := q then return .error e
    let boot : UInt64 := if st.bootEpoch == 0 then 1 else st.bootEpoch
    let pendingRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id=?1 AND unpacked=0;" #[missionId]
    let .ok prs := pendingRows | return .error "deferred_pending_select_failed"
    let pendingUnpacked := changesOf prs
    let mGoalRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(deferred_goal,'') FROM missions WHERE id=?1;" #[missionId]
    let .ok mgrs := mGoalRows | return .error "deferred_goal_select_failed"
    let mGoal := if mgrs.size > 1 then cell (mgrs[1]!) 0 else ""
    let qRows ← execParamQueryUnlocked st.missionsDb
      ("SELECT user_id,message_id,payload,COALESCE(phase,0),COALESCE(claimed_generation,0)," ++
       "COALESCE(claim_boot_epoch,0),COALESCE(delivered_seq,0),COALESCE(edit_revision,0),state " ++
       "FROM remote_message_queue WHERE mission_id=?1 AND state='waiting' AND COALESCE(phase,0)=0;")
      #[missionId]
    let .ok qrs := qRows | return .error "queue_revoke_select_failed"
    for i in [1:qrs.size] do
      let qrow := qrs[i]!
      let qUser := cell qrow 0
      let qMsgId := cell qrow 1
      let qPayload := cell qrow 2
      let qPhase := cellNat qrow 3 |>.toUInt8
      let qClaimed := cellNat qrow 4 |>.toUInt64
      let qBoot := cellNat qrow 5 |>.toUInt64
      let qDeliv := cellNat qrow 6 |>.toUInt64
      let qEdit := cellNat qrow 7 |>.toUInt32
      let qState := cell qrow 8
      let qContent := (queuePayloadContent? qPayload).getD ""
      let qSource := (queuePayloadSource? qPayload).getD ""
      let effPhase : UInt8 :=
        if qPhase != 0 then qPhase
        else if qState == "claimed" then 1
        else if qState == "delivered" then 2
        else if qState == "crash_tombstone" then 3
        else if qState == "cancelled" then 4
        else 0
      let deferred : UInt8 :=
        if hasRawDeferredTrailerMarker qContent || hasRawDeferredTrailerMarker qPayload ||
           hasRawDeferredTrailerMarker mGoal || pendingUnpacked > 0 then 0 else 1
      let contentNonEmpty : UInt8 := if qContent.trimAscii.toString.isEmpty then 0 else 1
      let (nextSlice, qEffs) := stepQueueSlice
        { phaseCode := effPhase, claimedGeneration := qClaimed, claimBootEpoch := qBoot,
          deliveredSeq := qDeliv, editRevision := qEdit }
        { opCode := 5, deferredUnpacked := deferred, durablyStarted := 1,
          uncertainTimeout := 0, operatorConfirmedNotDelivered := 0,
          contentNonEmpty := contentNonEmpty, runGeneration := 0, nodeBootEpoch := boot, deliverySeq := 0 }
      if !qEffs.isEmpty then
        let (nextPhase, nextClaimed, nextSeq) :=
          match qEffs with
          | .persistQueuePhase ph cg ds :: _ => (ph, cg, ds)
          | _ => (nextSlice.phaseCode, nextSlice.claimedGeneration, nextSlice.deliveredSeq)
        let nextBoot := nextSlice.claimBootEpoch
        let nextEdit := nextSlice.editRevision
        let nextState :=
          if nextPhase == 0 then "waiting"
          else if nextPhase == 1 then "claimed"
          else if nextPhase == 2 then "delivered"
          else if nextPhase == 3 then "crash_tombstone"
          else "cancelled"
        let qupd ← execParamQueryUnlocked st.missionsDb
          ("UPDATE remote_message_queue SET phase=?3,claimed_generation=?4,claim_boot_epoch=?5,delivered_seq=?6," ++
           "edit_revision=?7,state=?8 " ++
           "WHERE user_id=?1 AND message_id=?2 AND state='waiting' AND COALESCE(phase,0)=CAST(?9 AS INTEGER) AND COALESCE(edit_revision,0)=CAST(?10 AS INTEGER);")
          #[qUser, qMsgId, s!"{nextPhase.toNat}", s!"{nextClaimed}", s!"{nextBoot}", s!"{nextSeq}",
            s!"{nextEdit}", nextState, s!"{qPhase.toNat}", s!"{qEdit}"]
        if let .error e := qupd then return .error e
        let qch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
        let .ok qcrs := qch | return .error "queue_changes_failed"
        if changesOf qcrs == 0 then return .error "queue_cas_lost"
        let qrec ← execParamQueryUnlocked st.missionsDb
          ("INSERT INTO queue_item_receipts(message_id,mission_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content,source,updated_at) " ++
           "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10) " ++
           "ON CONFLICT(message_id) DO UPDATE SET phase=excluded.phase,claimed_generation=excluded.claimed_generation," ++
           "claim_boot_epoch=excluded.claim_boot_epoch,delivered_seq=excluded.delivered_seq,edit_revision=excluded.edit_revision," ++
           "content=excluded.content,updated_at=excluded.updated_at;")
          #[qMsgId, missionId, s!"{nextPhase.toNat}", s!"{nextClaimed}", s!"{nextBoot}", s!"{nextSeq}",
            s!"{nextEdit}", qContent, qSource, isoNow]
        if let .error e := qrec then return .error e
    let orphanRecs ← execParamQueryUnlocked st.missionsDb
      ("SELECT message_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision " ++
       "FROM queue_item_receipts WHERE mission_id=?1 AND phase=0;")
      #[missionId]
    let .ok orrs := orphanRecs | return .error "queue_receipt_revoke_select_failed"
    for i in [1:orrs.size] do
      let orow := orrs[i]!
      let rMsgId := cell orow 0
      let rPhase := cellNat orow 1 |>.toUInt8
      let rClaimed := cellNat orow 2 |>.toUInt64
      let rBoot := cellNat orow 3 |>.toUInt64
      let rDeliv := cellNat orow 4 |>.toUInt64
      let rEdit := cellNat orow 5 |>.toUInt32
      let (nextRSlice, rEffs) := stepQueueSlice
        { phaseCode := rPhase, claimedGeneration := rClaimed, claimBootEpoch := rBoot,
          deliveredSeq := rDeliv, editRevision := rEdit }
        { opCode := 5, deferredUnpacked := 1, durablyStarted := 1,
          uncertainTimeout := 0, operatorConfirmedNotDelivered := 0,
          contentNonEmpty := 1, runGeneration := 0, nodeBootEpoch := boot, deliverySeq := 0 }
      if !rEffs.isEmpty then
        let (rNextPhase, rNextClaimed, rNextSeq) :=
          match rEffs with
          | .persistQueuePhase ph cg ds :: _ => (ph, cg, ds)
          | _ => (nextRSlice.phaseCode, nextRSlice.claimedGeneration, nextRSlice.deliveredSeq)
        let rUpd ← execParamQueryUnlocked st.missionsDb
          ("UPDATE queue_item_receipts SET phase=?2,claimed_generation=?3,claim_boot_epoch=?4,delivered_seq=?5,updated_at=?6 " ++
           "WHERE message_id=?1 AND phase=CAST(?7 AS INTEGER) AND edit_revision=CAST(?8 AS INTEGER);")
          #[rMsgId, s!"{rNextPhase.toNat}", s!"{rNextClaimed}", s!"{nextRSlice.claimBootEpoch}", s!"{rNextSeq}",
            isoNow, s!"{rPhase.toNat}", s!"{rEdit}"]
        if let .error e := rUpd then return .error e
        let rch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
        let .ok rcrs := rch | return .error "queue_changes_failed"
        if changesOf rcrs == 0 then return .error "queue_cas_lost"
  return .ok n

/-- Revoke armed continuations (`phase=1 -> phase=4`) and, when `alsoOutbox`, undelivered `effect_outbox` + `remote_message_queue` + `queue_item_receipts` rows. -/
def revokeContinuations (st : CoreStore) (missionId nowAt : String) (alsoOutbox : Bool) :
    IO (Except String Nat) :=
  withImmediateTx st.missionsDb (revokeContinuationsUnlocked st missionId nowAt alsoOutbox)

private def applyMissionInterrupt
    (st : CoreStore) (missionId nowAt terminalReason : String) : IO (Except String Unit) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT status,superseded_by_mission_id,COALESCE(owner_epoch,1),COALESCE(state_revision,1),COALESCE(not_before,0),COALESCE(resume_intent,0) FROM missions WHERE id=?1;"
      #[missionId]
    let .ok rs := rows | return .error "interrupt_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    let status := cell (rs[1]!) 0
    let superseded : UInt8 := if (cell (rs[1]!) 1).isEmpty then 0 else 1
    let ownerEpoch := cellNat (rs[1]!) 2 |>.toUInt64
    let stateRev := cellNat (rs[1]!) 3 |>.toUInt32
    let notBefore := cellNat (rs[1]!) 4 |>.toUInt64
    let resumeIntent := cellNat (rs[1]!) 5 |>.toUInt8
    let phase := missionPhaseOfStatus status
    let effPhase : UInt8 :=
      if status == "paused" || status == "awaiting_user" || status == "interrupted" then 1 else phase
    let (nextState, effs) := stepMissionSlice
      { phaseCode := effPhase, superseded := superseded, resumeIntent := resumeIntent, ownerEpoch := ownerEpoch, notBeforeEpoch := notBefore, stateRevision := stateRev }
      { opCode := 5, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := 0, callerEpoch := ownerEpoch, nowEpoch := 0, reqNotBefore := 0, markSuperseded := 0 }
    if effs.isEmpty then return .error s!"interrupt_rejected:{status}"
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET status='interrupted',terminal_reason=?2,not_before=0,resume_intent=0,state_revision=?3,updated_at=?4 WHERE id=?1 AND status=?5 AND COALESCE(state_revision,1)=CAST(?6 AS INTEGER);"
      #[missionId, terminalReason, s!"{nextState.stateRevision}", nowAt, status, s!"{stateRev}"]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "interrupt_changes_failed"
    if changesOf crs == 0 then return .error "interrupt_cas_lost"
    return .ok ()

/-- Empty bodies and objects without a version pair are legacy stops.
    A partial or malformed request must never degrade to an unfenced one. -/
def parseStopFence (body : ByteArray) : Except String (Option (Nat × Nat)) := do
  if body.isEmpty then return none
  let .ok jv := OrbBin.Json.parseBytes body | throw "invalid_json"
  let .obj _ := jv | throw "invalid_transfer_fence"
  if (jv.field? "expected_state_revision").isNone && (jv.field? "expected_run_generation").isNone then
    return none
  let some rev := jv.fieldNat? "expected_state_revision" | throw "invalid_transfer_fence"
  let some gen := jv.fieldNat? "expected_run_generation" | throw "invalid_transfer_fence"
  return some (rev, gen)

/-- Hosted Stop: interrupt + run-generation fence + continuation/outbox/queue revocation inside ONE `BEGIN IMMEDIATE` transaction. -/
def hostedStopWithReceipt (st : CoreStore) (missionId nowAt : String)
    (terminalReason : String) (onlyWhenRunning : Bool)
    (expected? : Option (Nat × Nat)) (nowSec : UInt64) (allowSubmitting : Bool := false) :
    IO (Except String (UInt64 × UInt32)) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT status,superseded_by_mission_id,COALESCE(owner_epoch,1),COALESCE(state_revision,0),COALESCE(not_before,0),COALESCE(resume_intent,0),COALESCE(run_generation,1) FROM missions WHERE id=?1;"
      #[missionId]
    let .ok rs := rows | return .error "interrupt_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    if let some (revision, generation) := expected? then
      if !(cell rs[1]! 1).isEmpty || (cell rs[1]! 3).toNat? != some revision ||
          (cell rs[1]! 6).toNat? != some generation then
        return .error "transfer_source_changed"
    let status := cell (rs[1]!) 0
    if onlyWhenRunning && status != "active" && status != "pending" then
      return .error s!"interrupt_rejected:{status}"
    let superseded : UInt8 := if (cell (rs[1]!) 1).isEmpty then 0 else 1
    let ownerEpoch := cellNat (rs[1]!) 2 |>.toUInt64
    let stateRev := cellNat (rs[1]!) 3 |>.toUInt32
    let notBefore := cellNat (rs[1]!) 4 |>.toUInt64
    let resumeIntent := cellNat (rs[1]!) 5 |>.toUInt8
    let curGen := cellNat (rs[1]!) 6 |>.toUInt64
    if ownerTerminalOfStatus status == 1 then return .error "mission_terminal"
    let phase := missionPhaseOfStatus status
    let effPhase : UInt8 :=
      if status == "paused" || status == "awaiting_user" || status == "interrupted" then 1 else phase
    let (nextState, effs) := stepMissionSlice
      { phaseCode := effPhase, superseded := superseded, resumeIntent := resumeIntent, ownerEpoch := ownerEpoch, notBeforeEpoch := notBefore, stateRevision := stateRev }
      { opCode := 5, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := 0, callerEpoch := ownerEpoch, nowEpoch := 0, reqNotBefore := 0, markSuperseded := 0 }
    if effs.isEmpty then return .error s!"interrupt_rejected:{status}"
    if curGen == 0xFFFFFFFFFFFFFFFF then return .error "run_generation_overflow"
    if nextState.stateRevision == 0xFFFFFFFF then return .error "state_revision_overflow"
    let nextGen := curGen + 1
    let nextRev := nextState.stateRevision + 1
    let effReason := if terminalReason.trimAscii.toString.isEmpty then "hosted_stop" else terminalReason
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET status='interrupted',terminal_reason=?8,not_before=0,resume_intent=0,run_generation=?2,state_revision=?3,updated_at=?4 WHERE id=?1 AND status=?5 AND COALESCE(state_revision,0)=CAST(?6 AS INTEGER) AND COALESCE(run_generation,1)=CAST(?7 AS INTEGER);"
      #[missionId, s!"{nextGen}", s!"{nextRev}", nowAt, status, s!"{stateRev}", s!"{curGen}", effReason]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "interrupt_changes_failed"
    if changesOf crs == 0 then return .error "interrupt_cas_lost"
    let isoNow := normalizeContinuationIso8601 nowAt
    let runs ← execParamQueryUnlocked st.missionsDb
      "UPDATE mission_runs SET execution_state='terminal',terminal_reason=?3,updated_at=?2 WHERE mission_id=?1 AND execution_state NOT IN ('terminal','completed','failed','aborted');"
      #[missionId, isoNow, effReason]
    if let .error e := runs then return .error e
    if expected?.isSome then
      let .ok pending ← execParamQueryUnlocked st.missionsDb
          "SELECT 1 FROM remote_node_jobs WHERE mission_id=?1 AND state IN ('submitting','uncertain') LIMIT 1;" #[missionId]
        | return .error "interrupt_jobs_failed"
      if pending.size > 1 && !allowSubmitting then return .error "transfer_source_changed"
      -- FLT-06 pollers deliver each intent by job ID. Never look up the
      -- latest job after committing the stop. FLT-05 owns uncertain rows.
      let jobs ← execParamQueryUnlocked st.missionsDb
        ("UPDATE remote_node_jobs SET state='cancel_requested', updated_at=?2 WHERE mission_id=?1 " ++
         "AND state NOT IN ('terminal','completed','succeeded','failed','aborted','cancelled','lost','submitting','uncertain','cancel_requested');")
        #[missionId, isoNow]
      if let .error e := jobs then return .error e
      let leases ← execParamQueryUnlocked st.missionsDb
        ("UPDATE mac_tether_requests SET state='revoked', lease_token='', revoked_at=?2, updated_at=?2 " ++
         "WHERE mission_id=?1 AND session_scoped=1 AND state IN ('pending','approved');")
        #[missionId, toString nowSec]
      if let .error e := leases then return .error e
    match ← revokeContinuationsUnlocked st missionId nowAt true with
    | .error e => return .error e
    | .ok _ => return .ok (nextGen, nextRev)

def hostedStop (st : CoreStore) (missionId nowAt : String)
    (terminalReason : String := "hosted_stop")
    (onlyWhenRunning : Bool := false) : IO (Except String UInt64) := do
  return (← hostedStopWithReceipt st missionId nowAt terminalReason onlyWhenRunning none 0).map Prod.fst

def reportLocalInterrupt (st : CoreStore) (missionId nowAt : String) : IO (Except String Unit) :=
  applyMissionInterrupt st missionId nowAt "local_process_interrupted"

inductive ContinuationActOutcome where
  | ok (missionId : String)
  | superseded
  deriving Repr

/-- The exact scheduler occurrence admitted for a launch, not just a mission ID. -/
structure WakeupClaim where
  id : String
  requestId : String
  generation : UInt64
  companions : Array (String × String)
  deriving Repr

/-- A new turn is starting at `nextGen`. "An ordinary follow-up does not cancel the next
    wake-up" (docs/SCHEDULED_CONTINUATIONS.md): wake-ups armed at the mission's current
    generation move to the new one. Wake-ups from an older generation stay fenced and are
    superseded, as is a pending empty-turn retry, which the new turn replaces. So is the wake-up of a
    full-access answer, unless the turn was prepared (`launchedAs`) before that answer.
    `query` is the locked or in-transaction query function of the caller. -/
def carryArmedWakeupsForward
    (query : String → Array String → IO (Except String (Array (Array String))))
    (missionId : String) (nextGen : Nat) (nowIso : String) (launchedAs : String := "") : IO Unit := do
  discard <| query
    ("UPDATE mission_continuations SET run_generation=CAST(?2 AS INTEGER), updated_at=?3 WHERE mission_id=?1 AND phase=1 " ++
     "AND (COALESCE(source,'') NOT IN (" ++ runRetrySourcesSql ++ ",'user-decision','full-access') OR (source='full-access' " ++
     "AND ?4<>'' AND ?4<>(SELECT COALESCE(authority_mode,'') FROM missions WHERE id=?1))) AND run_generation<CAST(?2 AS INTEGER) " ++
     "AND run_generation=(SELECT COALESCE(run_generation,1) FROM missions WHERE id=?1);")
    #[missionId, s!"{nextGen}", nowIso, launchedAs]
  discard <| query
    "UPDATE mission_continuations SET phase=3, error='stale_run_generation', updated_at=?3 WHERE mission_id=?1 AND phase=1 AND run_generation<CAST(?2 AS INTEGER);"
    #[missionId, s!"{nextGen}", nowIso]

def schedulerSavedPromptSql : String :=
  -- Only previously claimed rows can have a persisted wake-up prompt.
  "CASE WHEN c.scheduler_prompt_after IS NOT NULL THEN (" ++
  "SELECT e.payload FROM mission_events e WHERE e.mission_id=c.mission_id AND e.event_type='user_message' " ++
  "AND e.seq>c.scheduler_prompt_after AND CASE WHEN json_valid(e.payload) THEN " ++
  "json_extract(e.payload,'$.source')='wakeup' AND json_extract(e.payload,'$.continuation_id')=c.id AND " ++
  "(json_extract(e.payload,'$.wakeup_request_id')=c.request_id OR (c.source='user-decision' " ++
  "AND c.request_id=c.id AND json_type(e.payload,'$.wakeup_request_id') IS NULL)) END " ++
  "ORDER BY e.seq DESC LIMIT 1) END"

/-- The global page must not dispatch a child independently during the primary's
    retry delay or while a claimed launch is in flight. Its own replay lookup
    still needs the original child. Match both
    identities so replacement immediately releases a new occurrence. -/
def schedulerHeldSql (primaryFilter : String) : String :=
  "WITH saved AS MATERIALIZED (SELECT c.mission_id,c.run_generation," ++ schedulerSavedPromptSql ++
  " AS receipt FROM mission_continuations c WHERE " ++ primaryFilter ++ " AND c.scheduler_prompt_after IS NOT NULL), " ++
  "held AS MATERIALIZED (SELECT s.mission_id,s.run_generation,i.value AS id,r.value AS request_id " ++
  "FROM saved s JOIN json_each(s.receipt,'$.coalesced_continuation_ids') i " ++
  "JOIN json_each(s.receipt,'$.coalesced_request_ids') r ON r.key=i.key) "

/-- Verify inside the caller's write transaction that every coalesced companion in `companions`
    still owns an armed (`phase = 1`, unbound) child occurrence for `(mid, gen)`. -/
def verifyWakeupCompanionsOwnedUnlocked
    (db : SqliteDb) (mid : String) (gen : UInt64) (companions : Array (String × String)) :
    IO (Except String Bool) := do
  for (oid, oreq) in companions do
    let .ok crs ← execParamQueryUnlocked db
        ("SELECT 1 FROM mission_continuations WHERE id=?1 AND request_id=?2 AND mission_id=?3 " ++
         "AND run_generation=CAST(?4 AS INTEGER) AND phase=1 AND COALESCE(dispatch_job_id,'')='' " ++
         "AND trigger_kind IN ('child_mission_terminal','child_mission') LIMIT 1;")
        #[oid, oreq, mid, s!"{gen}"]
      | return .error "wakeup_companion_read_failed"
    if crs.size ≤ 1 then return .ok false
  return .ok true

def actOnContinuationUnlocked
    (st : CoreStore) (contId action nowAt : String) (nowEpoch : UInt64)
    (expectedSnapshot? : Option (String × UInt64) := none) (scheduler : Bool := false) :
    IO (Except String ContinuationActOutcome) := do
    let isoNow := normalizeContinuationIso8601 nowAt nowEpoch
    let rows ← execParamQueryUnlocked st.missionsDb
      ("SELECT c.phase,c.run_generation,c.due_epoch,c.mission_id,m.status,COALESCE(m.run_generation,1),c.request_id,c.trigger_kind," ++
       githubWatchAllowedSql ++ " FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE c.id=?1;")
      #[contId]
    let .ok rs := rows | return .error "continuation_select_failed"
    if rs.size ≤ 1 then return .error "continuation_not_found"
    let row := rs[1]!
    let phase := cellNat row 0 |>.toUInt8
    let armed := cellNat row 1 |>.toUInt64
    let due := cellNat row 2 |>.toUInt64
    let mid := cell row 3
    let status := cell row 4
    let runGen := cellNat row 5 |>.toUInt64
    let reqId := cell row 6
    -- A scheduler scan is not the claimed occurrence: replacement can reuse
    -- the row ID, and a follow-up can carry it into another generation.
    if let some (requestId, generation) := expectedSnapshot? then
      if reqId != requestId || armed != generation then
        return .error "continuation_snapshot_changed"
    if action == "cancel" then
      -- The client offers Cancel on an error. Acknowledge the warning
      -- without transitioning the terminal claim or touching its successor.
      if phase == 3 && armed == runGen then
        let .ok dismissed ← execParamQueryUnlocked st.missionsDb
            ("UPDATE mission_continuations SET error=error||'_dismissed',updated_at=?2 " ++
             "WHERE id=?1 AND phase=3 AND error IN ('decision_delivery_uncertain','wakeup_delivery_uncertain') RETURNING id;")
            #[contId, isoNow] | return .error "continuation_dismiss_failed"
        if dismissed.size == 2 then return .ok (.ok mid)
        return .error "continuation_cancel_race"
      if phase != 1 then return .error "continuation_cancel_race"
      -- B-01: A companion held by an actively claimed (phase=2) primary is already in flight.
      let .ok heldActive ← execParamQueryUnlocked st.missionsDb
          (schedulerHeldSql "c.phase=2" ++
           "SELECT 1 FROM held h WHERE h.mission_id=?1 AND h.run_generation=CAST(?2 AS INTEGER) " ++
           "AND h.id=?3 AND h.request_id=?4 LIMIT 1;")
          #[mid, s!"{armed}", contId, reqId]
        | return .error "continuation_cancel_held_read_failed"
      if heldActive.size > 1 then return .error "continuation_cancel_race"
      let admit := verifyWakeupContinuationAdmit phase 4 (ownerTerminalOfStatus status) (ownerBusyOfStatus status) armed runGen due nowEpoch
      if admit != 1 then return .error "continuation_cancel_race"
      let upd ← execParamQueryUnlocked st.missionsDb
        "UPDATE mission_continuations SET phase=4,error='revoked',updated_at=?2 WHERE id=?1 AND phase=1;" #[contId, isoNow]
      if let .error e := upd then return .error e
      let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok crs := ch | return .error "continuation_changes_failed"
      if changesOf crs == 0 then return .error "continuation_cancel_race"
      return .ok (.ok mid)
    else if action == "resume" then
      let trigger := cell row 7
      if phase == 1 && cellNat row 8 != 1 then
        let .ok _ ← execParamQueryUnlocked st.missionsDb
          "UPDATE mission_continuations SET phase=4,error='dependency_revoked',updated_at=?2 WHERE id=?1 AND phase=1;"
          #[contId, isoNow] | return .error "dependency_revoke_failed"
        return .ok .superseded
      if trigger == "github_pending" then return .error "dependency_pending"
      if trigger == "decision_pending" || (trigger.startsWith "decision_" && expectedSnapshot?.isNone) then
        return .error "decision_choice_required"
      if status == "acknowledged" then return .error "continuation_resume_rejected"
      if phase == 1 && armed < runGen then
        let supAdmit := verifyWakeupContinuationAdmit phase 3 (ownerTerminalOfStatus status) (ownerBusyOfStatus status) armed runGen due nowEpoch
        if supAdmit != 1 then return .error "continuation_resume_rejected"
        let supUpd ← execParamQueryUnlocked st.missionsDb
          "UPDATE mission_continuations SET phase=3,error='stale_run_generation',updated_at=?2 WHERE id=?1 AND phase=1 AND run_generation=CAST(?3 AS INTEGER);"
          #[contId, isoNow, s!"{armed}"]
        if let .error e := supUpd then return .error e
        let supCh ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
        let .ok supCrs := supCh | return .error "continuation_changes_failed"
        if changesOf supCrs == 0 then return .error "stale_run_generation"
        return .ok .superseded
      let admit := verifyWakeupContinuationAdmit phase 2 (ownerTerminalOfStatus status) (ownerBusyOfStatus status) armed runGen due nowEpoch
      if admit != 1 then return .error "continuation_resume_rejected"
      -- B-02: Enforce companion hold inside the write transaction so overlapping scheduler snapshots
      -- or concurrent callers cannot independently claim a companion held by a primary.
      let .ok heldPrimary ← execParamQueryUnlocked st.missionsDb
          (schedulerHeldSql "c.phase IN (1,2)" ++
           "SELECT 1 FROM held h WHERE h.mission_id=?1 AND h.run_generation=CAST(?2 AS INTEGER) " ++
           "AND h.id=?3 AND h.request_id=?4 LIMIT 1;")
          #[mid, s!"{armed}", contId, reqId]
        | return .error "continuation_resume_held_read_failed"
      if heldPrimary.size > 1 then return .error "continuation_resume_rejected"
      let upd ← execParamQueryUnlocked st.missionsDb
        ("UPDATE mission_continuations SET phase=2,updated_at=?2, " ++
         "scheduler_generation=CASE WHEN ?4='1' THEN run_generation END, " ++
         "scheduler_prompt_after=CASE WHEN ?4='1' THEN COALESCE(scheduler_prompt_after, " ++
         "(SELECT MAX(e.seq) FROM mission_events e WHERE e.mission_id=mission_continuations.mission_id AND e.seq>0),0) END " ++
         "WHERE id=?1 AND phase=1 AND run_generation=CAST(?3 AS INTEGER);")
        #[contId, isoNow, s!"{armed}", if scheduler then "1" else "0"]
      if let .error e := upd then return .error e
      let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok crs := ch | return .error "continuation_changes_failed"
      if changesOf crs == 0 then return .error "continuation_resume_rejected"
      return .ok (.ok mid)
    else
      return .error "continuation_bad_action"

def actOnContinuation
    (st : CoreStore) (contId action nowAt : String) (nowEpoch : UInt64)
    (expectedSnapshot? : Option (String × UInt64) := none) (scheduler : Bool := false) : IO (Except String ContinuationActOutcome) :=
  withImmediateTx st.missionsDb do
    actOnContinuationUnlocked st contId action nowAt nowEpoch expectedSnapshot? scheduler

/-- A local launch advances the occurrence generation together with the mission.
    A remote launch binds a job before sending anything. Neither is replayable. -/
def restartWakeupPhase (phase claimed occurrence owner : Nat) (bound retired : Bool) : Nat :=
  if phase != 2 || bound || claimed != occurrence then phase
  else if retired || owner != claimed then 3
  else 1

theorem restartWakeupPhase_idempotent (p c o m : Nat) (b r : Bool) :
    restartWakeupPhase (restartWakeupPhase p c o m b r) c o m b r =
      restartWakeupPhase p c o m b r := by
  unfold restartWakeupPhase
  split <;> simp_all <;> split <;> simp_all

theorem restartWakeupPhase_unbound (g : Nat) :
    restartWakeupPhase 2 g g g false false = 1 := by simp [restartWakeupPhase]

theorem restartWakeupPhase_localLaunch (g : Nat) (r : Bool) :
    restartWakeupPhase 2 g (g+1) (g+1) false r = 2 := by
  simp [restartWakeupPhase]

theorem restartWakeupPhase_rearm_iff (c o m : Nat) (b r : Bool) :
    restartWakeupPhase 2 c o m b r = 1 ↔ b = false ∧ c = o ∧ r = false ∧ m = c := by
  cases b <;> cases r <;> by_cases claimed : c = o <;> by_cases current : m = c <;>
    simp_all [restartWakeupPhase]

theorem restartWakeupPhase_retired (g m : Nat) :
    restartWakeupPhase 2 g g m false true = 3 := by simp [restartWakeupPhase]

theorem restartWakeupPhase_remoteBound (g o m : Nat) (r : Bool) :
    restartWakeupPhase 2 g o m true r = 2 := by simp [restartWakeupPhase]

/-- Server startup only, after listen ownership. Opening a store for a CLI
    must never steal a live scheduler claim. The writer lock covers selection
    through mutation. An unmarked legacy/manual claim has unknown delivery. -/
def recoverSchedulerClaims (st : CoreStore) : IO (Except String Unit) :=
  withImmediateTx st.missionsDb do
    let query := execParamQueryUnlocked st.missionsDb
    -- Local reservation commits the generation increment before launch.
    -- A crash can skip settlement. Retire only children named in the exact
    -- saved occurrence, even if a follow-up already carried them forward.
    let reserved := "c.phase=2 AND c.dispatch_job_id='' AND c.run_generation=c.scheduler_generation+1"
    if let .error e ← query
        (schedulerHeldSql reserved ++
         "UPDATE mission_continuations AS child SET phase=4,error='coalesced:local_reservation' " ++
         "WHERE child.phase=1 AND child.dispatch_job_id='' AND child.trigger_kind IN ('child_mission_terminal','child_mission') " ++
         "AND EXISTS(SELECT 1 FROM held h WHERE h.mission_id=child.mission_id AND h.id=child.id AND h.request_id=child.request_id);") #[] then
      return .error e
    -- Before scheduler markers, only Core could claim a resolved non-client
    -- decision. A local reservation advances both generations atomically and
    -- records the new run. Equality alone therefore cannot rule out delivery.
    -- Keep ambiguous decisions visible and permit a fresh decision instead.
    if let .error e ← query
        ("UPDATE mission_continuations AS c SET scheduler_generation=run_generation, scheduler_prompt_after=0, " ++
         "(phase,error)=(SELECT CASE WHEN reserved THEN 3 ELSE 2 END, " ++
         "CASE WHEN reserved THEN 'decision_delivery_uncertain' ELSE c.error END FROM " ++
         "(SELECT EXISTS(SELECT 1 FROM mission_runs r WHERE r.mission_id=c.mission_id " ++
         "AND r.generation=c.run_generation AND COALESCE(r.remote_job_id,'')='') AS reserved)) " ++
         "WHERE phase=2 AND scheduler_generation IS NULL AND dispatch_job_id='' AND job_id='' " ++
         "AND source='user-decision' AND reason='user_decision' AND request_id=id AND prompt<>'' " ++
         "AND trigger_kind IN ('decision_answer','decision_timeout') " ++
         "AND CASE WHEN json_valid(decision_payload) AND json_valid(decision_resolution) THEN " ++
         "json_extract(decision_payload,'$.id')=id AND json_extract(decision_payload,'$.mission_id')=mission_id " ++
         "AND json_extract(decision_resolution,'$.chosen')<>'' END " ++
         "AND EXISTS(SELECT 1 FROM missions m WHERE m.id=c.mission_id AND m.run_generation=c.run_generation " ++
         "AND m.placement_kind<>'client' AND m.status='awaiting_user');") #[] then return .error e
    let .ok rows ← query
        ("SELECT c.id,c.scheduler_generation,c.run_generation,m.run_generation,c.dispatch_job_id, " ++
         wakeupReplacedSql ++ ",m.status,m.terminal_reason,c.reason " ++
         "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
         "WHERE c.phase=2 AND c.scheduler_generation IS NOT NULL " ++
         -- A Goal binds job_id before POST. Only terminal, unbound Goals
         -- belong here. The Goal scheduler owns live recovery.
         "AND (c.reason<>'remote_goal' OR (c.job_id='' AND m.status NOT IN ('awaiting_user','interrupted'))) " ++
         "AND m.placement_kind<>'client' AND m.status IN ('awaiting_user','interrupted','completed'," ++
         deadContinuationOwnerStatusesSql ++ ");") #[]
      | return .error "scheduler_claim_read_failed"
    for r in rows.extract 1 rows.size do
      let some claimed := (cell r 1).toNat? | return .error "scheduler_claim_generation_invalid"
      let some occurrence := (cell r 2).toNat? | return .error "scheduler_occurrence_generation_invalid"
      let some owner := (cell r 3).toNat? | return .error "scheduler_owner_generation_invalid"
      let retired := cell r 5 == "1" || cell r 8 == "remote_goal" || isDeadContinuationOwnerStatus (cell r 6) ||
        (cell r 6 == "completed" && cell r 7 == "remote_goal_complete")
      let phase := restartWakeupPhase 2 claimed occurrence owner (!(cell r 4).isEmpty) retired
      if phase != 2 then
        let .ok changed ← query
            ("UPDATE mission_continuations SET phase=CAST(?2 AS INTEGER) " ++
             "WHERE id=?1 AND phase=2 AND dispatch_job_id='' RETURNING id;") #[cell r 0, toString phase]
          | return .error "scheduler_claim_update_failed"
        if changed.size != 2 then return .error "scheduler_claim_update_lost"
    return .ok ()

def continuationJsonForMission (st : CoreStore) (missionId : String) : IO (Except String String) := do
  let rows ← execParamQuery st.missionsDb
    ("SELECT c.id,c.phase,c.due_epoch,c.trigger_kind,c.reason,c.source,c.error,c.recurrence " ++
     "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id " ++
     "WHERE c.mission_id=?1 AND " ++ visibleContinuationSql ++
     "ORDER BY c.due_epoch ASC, c.id ASC;")
    #[missionId]
  match rows with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok "{\"count\":0,\"items\":[]}"
    let mut items : Array String := #[]
    for i in [1:rs.size] do
      let r := rs[i]!
      let phase := cellNat r 1 |>.toUInt8
      let due := cellNat r 2
      let trigger := cell r 3
      let reason := cell r 4
      let source := cell r 5
      let err := cell r 6
      let recur := cell r 7
      let errJson := if err.isEmpty then "" else s!",\"error\":{jsonEscape err}"
      let recJson := if recur.isEmpty then "" else s!",\"recurrence\":{jsonEscape recur}"
      let srcJson := if source.isEmpty then "" else s!",\"source\":{jsonEscape source}"
      items := items.push (
        s!"\{\"id\":{jsonEscape (cell r 0)},\"state\":{jsonEscape (continuationApiState phase trigger)}," ++
        s!"\"next_at\":{renderContinuationNextAtJson trigger due.toUInt64},\"trigger\":{jsonEscape (renderContinuationApiTrigger trigger)},\"reason\":{jsonEscape reason}{srcJson}{errJson}{recJson}}")
    return .ok s!"\{\"count\":{rs.size - 1},\"items\":[{String.intercalate "," items.toList}]}"

def bumpSupervision
    (st : CoreStore) (missionId field nowAt : String) : IO (Except String Nat) :=
  withImmediateTx st.missionsDb do
    let col := if field == "stall_consecutive_arms" then "stall_consecutive_arms" else "bg_wait_arms"
    let ins ← execParamQueryUnlocked st.missionsDb
      "INSERT INTO mission_supervision(mission_id,bg_wait_arms,stall_consecutive_arms,updated_at) VALUES(?1,0,0,?2) ON CONFLICT(mission_id) DO NOTHING;"
      #[missionId, nowAt]
    if let .error e := ins then return .error e
    let upd ← execParamQueryUnlocked st.missionsDb
      s!"UPDATE mission_supervision SET {col}={col}+1,updated_at=?2 WHERE mission_id=?1;"
      #[missionId, nowAt]
    if let .error e := upd then return .error e
    let q ← execParamQueryUnlocked st.missionsDb
      s!"SELECT {col} FROM mission_supervision WHERE mission_id=?1;" #[missionId]
    match q with
    | .error e => return .error e
    | .ok rs => return .ok (cellNat (rs[1]!) 0)

def readSupervision (st : CoreStore) (missionId : String) : IO (Except String (Nat × Nat)) := do
  let rows ← execParamQuery st.missionsDb
    "SELECT bg_wait_arms,stall_consecutive_arms FROM mission_supervision WHERE mission_id=?1;" #[missionId]
  match rows with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok (0, 0)
    return .ok (cellNat (rs[1]!) 0, cellNat (rs[1]!) 1)

def reconcileMissionRow (status placementKind : String) (sameBoot liveRun hasEvents : Bool) : UInt8 :=
  let statusCode : UInt8 :=
    if status == "active" then 0
    else if status == "awaiting_user" then 1
    else if status == "interrupted" then 2
    else 3
  let isClient : UInt8 := if placementKind == "client" then 1 else 0
  reconcileStep statusCode isClient (if sameBoot then 1 else 0) 0 0 0
    (if liveRun then 1 else 0) 0 (if hasEvents then 1 else 0) 0 0 0 0

def runSharedReconcile (st : CoreStore) (nowAt : String) : IO (Except String Nat) :=
  runStartupAndHealthReconcile st.missionsDb st.bootEpoch nowAt

structure BeginRunResult where
  runId        : String
  generation   : UInt64
  placementKind : String
  deriving Repr

def beginMissionRun
    (st : CoreStore) (missionId runId updatedAt : String)
    (callerOwnerEpoch : UInt64) : IO (Except String BeginRunResult) :=
  withImmediateTx st.missionsDb do
    let isoNow := normalizeContinuationIso8601 updatedAt
    let rows ← execParamQueryUnlocked st.missionsDb
      ("SELECT placement_kind,COALESCE(run_generation,0),COALESCE(owner_epoch,1),superseded_by_mission_id," ++
       "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=missions.id AND r.execution_state NOT IN ('terminal','completed','failed','aborted'))," ++
       "status,COALESCE(state_revision,1),COALESCE(not_before,0),COALESCE(resume_intent,0) " ++
       "FROM missions WHERE id=?1;")
      #[missionId]
    let .ok rs := rows | return .error "begin_run_select_failed"
    if rs.size ≤ 1 then return .error "mission_not_found"
    let placement := cell (rs[1]!) 0
    if placement != "managed" && placement != "managed_vm" && !(placement.startsWith "managed-") &&
       placement != "client" && placement != "local" && placement != "remote" && placement != "remote_node" then
      return .error s!"invalid_placement_kind:{placement}"
    let curGen := cellNat (rs[1]!) 1 |>.toUInt64
    let owner := cellNat (rs[1]!) 2 |>.toUInt64
    let superseded : UInt8 := if (cell (rs[1]!) 3).isEmpty then 0 else 1
    let liveRuns := cellNat (rs[1]!) 4
    let status := cell (rs[1]!) 5
    let stateRev := cellNat (rs[1]!) 6 |>.toUInt32
    let notBefore := cellNat (rs[1]!) 7 |>.toUInt64
    let resumeIntent := cellNat (rs[1]!) 8 |>.toUInt8
    let dispatchPhase := missionPhaseOfStatus status
    let (nextMState, mEffs) := stepMissionSlice
      { phaseCode := dispatchPhase, superseded := superseded, resumeIntent := resumeIntent, ownerEpoch := owner, notBeforeEpoch := notBefore, stateRevision := stateRev }
      { opCode := 0, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := 0, callerEpoch := callerOwnerEpoch, nowEpoch := 0, reqNotBefore := 0, markSuperseded := 0 }
    if mEffs.isEmpty then return .error s!"begin_run_mission_rejected:{status}"
    let phase : UInt8 :=
      if liveRuns > 0 || status == "active" || status == "pending" then 2
      else if curGen == 0 then 0
      else 4
    if curGen == 0xFFFFFFFFFFFFFFFF then return .error "run_generation_overflow"
    let proposed := curGen + 1
    let admit := verifyRunLifecycleAdmit phase 0 superseded 0 0 0 0 curGen proposed owner callerOwnerEpoch
    if admit != 1 then return .error "begin_run_rejected"
    let ins ← insertMissionRunUnlocked st.missionsDb
      runId missionId s!"{proposed}" "claimed" "" "" updatedAt
    if let .error e := ins then return .error e
    let staleRows ← execParamQueryUnlocked st.missionsDb
      "SELECT id,phase,run_generation,due_epoch FROM mission_continuations WHERE mission_id=?1 AND phase=1 AND run_generation<CAST(?2 AS INTEGER);"
      #[missionId, s!"{proposed}"]
    let .ok srs := staleRows | return .error "continuation_select_failed"
    for i in [1:srs.size] do
      let srow := srs[i]!
      let cid := cell srow 0
      let cPhase := cellNat srow 1 |>.toUInt8
      let cArmed := cellNat srow 2 |>.toUInt64
      let cDue := cellNat srow 3 |>.toUInt64
      let supAdmit := verifyWakeupContinuationAdmit cPhase 3 (ownerTerminalOfStatus status) (ownerBusyOfStatus status) cArmed proposed cDue 0
      if supAdmit != 1 then return .error "begin_run_cas_lost"
      let supUpd ← execParamQueryUnlocked st.missionsDb
        "UPDATE mission_continuations SET phase=3,error='stale_run_generation',updated_at=?3 WHERE id=?1 AND mission_id=?2 AND phase=1 AND run_generation=CAST(?4 AS INTEGER);"
        #[cid, missionId, isoNow, s!"{cArmed}"]
      if let .error e := supUpd then return .error e
      let supCh ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok supCrs := supCh | return .error "begin_run_changes_failed"
      if changesOf supCrs == 0 then return .error "begin_run_cas_lost"
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET run_generation=?2,status='active',terminal_reason='',state_revision=?3,updated_at=?4 WHERE id=?1 AND status=?5 AND COALESCE(run_generation,0)=CAST(?6 AS INTEGER) AND COALESCE(state_revision,1)=CAST(?7 AS INTEGER);"
      #[missionId, s!"{proposed}", s!"{nextMState.stateRevision}", updatedAt, status, s!"{curGen}", s!"{stateRev}"]
    if let .error e := upd then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok crs := ch | return .error "begin_run_changes_failed"
    if changesOf crs == 0 then return .error "begin_run_cas_lost"
    return .ok { runId := runId, generation := proposed, placementKind := placement }

def isMcpWakeupPayload (jv : JVal) : Bool :=
  let vars? := jv.field? "variables"
  let reqId? := vars?.bind (·.fieldStr? "__wakeup_request_id")
  let stopType? := (jv.field? "stop_policy").bind (·.fieldStr? "type")
  reqId?.isSome || stopType? == some "after_first_fire" ||
    ((jv.field? "trigger").bind (·.fieldStr? "type")) == some "durable_job_terminal"

def parseMcpWakeupPayload?
    (jv : JVal) (missionId fallbackId : String) (nowEpoch : UInt64) :
    Option ContinuationDraft := Id.run do
  let vars? := jv.field? "variables"
  let reqId? := vars?.bind (·.fieldStr? "__wakeup_request_id")
  let stopType? := (jv.field? "stop_policy").bind (·.fieldStr? "type")
  let trig? := jv.field? "trigger"
  let trigType := (trig?.bind (·.fieldStr? "type")).getD "interval"
  if reqId?.isNone && stopType? != some "after_first_fire" && trigType != "durable_job_terminal" then
    return none
  let prompt :=
    match (jv.field? "command_source").bind (·.fieldStr? "content") with
    | some p => p
    | none => (jv.fieldStr? "prompt").getD ""
  let reason :=
    match vars?.bind (·.fieldStr? "__wakeup_reason") with
    | some r => r
    | none => (jv.fieldStr? "reason").getD ""
  let source :=
    match vars?.bind (·.fieldStr? "__wakeup_source") with
    | some s => s
    | none => (jv.fieldStr? "source").getD "automation-manager"
  let reqId := reqId?.getD fallbackId
  if trigType == "durable_job_terminal" then
    let jobId := ((trig?.bind (·.fieldStr? "job_id")).getD "").trimAscii.toString
    if jobId.isEmpty then
      return none
    return some {
      id := fallbackId, missionId := missionId, requestId := reqId,
      prompt := prompt, reason := reason, source := source,
      triggerKind := "durable_job_terminal", jobId := jobId, dueEpoch := nowEpoch + 86400
    }
  else
    let delay := (trig?.bind (·.fieldNat? "seconds")).getD 60
    let dueFromIso? :=
      match vars?.bind (·.fieldStr? "__wakeup_due_at") with
      | some iso => parseIso8601EpochU64? iso
      | none =>
        match jv.fieldStr? "next_at" with
        | some iso => parseIso8601EpochU64? iso
        | none => none
    let due :=
      match dueFromIso? with
      | some ep => ep
      | none => (jv.fieldNat? "due_epoch").map Nat.toUInt64 |>.getD (nowEpoch + delay.toUInt64)
    return some {
      id := fallbackId, missionId := missionId, requestId := reqId,
      prompt := prompt, reason := reason, source := source,
      triggerKind := "time", dueEpoch := due
    }

def sanitizeAutomationVariablesJson (jv : JVal) : String :=
  match jv.field? "variables" with
  | some (.obj pairs) =>
    let kept := pairs.filter (fun (k, _) => !k.startsWith "__wakeup_")
    renderCompact (.obj kept)
  | _ => "{}"

/-- The model that last answered for a mission `m` whose own choice only names a route, such as
    `builtin/smart`: "provider/model", or '' when the choice already is the model or nothing answered yet.
    A harness also calls other models for side work, so only requests for that choice count. -/
def servedModelSql : String :=
  "COALESCE((SELECT CASE WHEN u.requested_model IN (u.model,u.provider||'/'||u.model) THEN '' ELSE u.provider||'/'||u.model END " ++
  "FROM (SELECT requested_model,provider,model FROM proxy_usage WHERE mission_id=m.id ORDER BY id DESC LIMIT 200) u " ++
  "WHERE u.requested_model=COALESCE(NULLIF(m.model_override,''),'builtin/smart') LIMIT 1),'')"

def missionDetailJson
    (st : CoreStore)
    (missionId : String)
    (callerUserId? : Option String := none)
    (bootstrapAdminId : String := "")
    (includeHistory : Bool := true) : IO (Except String (Option String)) := do
  let sql :=
    "SELECT m.id,m.title,m.status,m.backend,COALESCE(m.model_override,''),COALESCE(m.model_effort,'')," ++
    "m.working_directory,m.updated_at,m.total_cost_cents,m.authority_mode,m.placement_kind," ++
    "m.superseded_by_mission_id,m.orphaned_at,m.reserved_disk_gib,m.state_revision,m.node_boot_epoch," ++
    "COALESCE(m.terminal_reason,''),COALESCE(m.not_before,0),COALESCE(m.resume_intent,0),COALESCE(m.run_generation,1)," ++
    "COALESCE(e.terminal_reason,''),COALESCE(e.summary,''),COALESCE(e.artifact_ref,''),COALESCE(e.recorded_at,'')," ++
    "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal')," ++
    "(SELECT COUNT(*) FROM mission_events ev WHERE ev.mission_id=m.id),m.tags," ++
    "(SELECT COUNT(*) FROM mission_continuations c WHERE c.mission_id=m.id AND c.phase=1)," ++
    "COALESCE(e.verified,1)," ++
    "COALESCE(m.project,''),COALESCE(m.track,''),COALESCE(NULLIF(m.github_pr,''),m.repo,''),COALESCE(m.working_directory,''),COALESCE(m.total_cost_cents,0)," ++
    "COALESCE(m.owner_user_id,''),COALESCE((SELECT u.username FROM users u WHERE u.id = m.owner_user_id),'')," ++
    "COALESCE(m.folder,''),COALESCE(m.placement_revision,0),COALESCE(m.parent_mission_id,'')," ++
    "COALESCE(NULLIF(m.created_at,''),m.updated_at),COALESCE(m.metadata_updated_at,'')," ++
    "COALESCE(m.short_description,''),COALESCE(m.workspace_id,'00000000-0000-0000-0000-000000000000')," ++
    "COALESCE(m.workspace_name,''),COALESCE(m.agent,''),COALESCE(m.config_profile,''),COALESCE(m.resumable,0)," ++
    (if includeHistory then "COALESCE(m.history_json,'[]')," else "NULL,") ++
    liveChildrenCountSql ++ " AS live_children_count,COALESCE(m.goal_mode,0),COALESCE(m.goal_objective,'')," ++
    "(SELECT COUNT(*) FROM mission_continuations c WHERE c.mission_id=m.id AND c.source='remote-goal')," ++
    autonomousDecisionsSql ++ " AS autonomous_decisions," ++ missionRemoteJobJsonSql ++ "," ++
    missionLineageSql (callerUserId?.map fun _ => 2) ++ "," ++ servedModelSql ++ " " ++
    "FROM missions m LEFT JOIN mission_terminal_evidence e ON e.mission_id=m.id " ++ missionRemoteJobJoinSql ++ "WHERE m.id=?1;"
  let rows ← execParamQuery st.missionsDb sql (#[missionId] ++ callerUserId?.toArray)
  match rows with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok none
    let r := rs[1]!
    let status := cell r 2
    let modelOverride := cell r 4
    let modelEffort := cell r 5
    let authMode := cell r 9
    let place := cell r 10
    let superBy := cell r 11
    let orph := cell r 12
    let diskGib := cellNat r 13
    let mReason := cell r 16
    let evReason := cell r 20
    let evSummary := cell r 21
    let evArtifact := cell r 22
    let evRecorded := cell r 23
    let hasEv := !evRecorded.isEmpty || !evReason.isEmpty
    let effReason := if !evReason.isEmpty then evReason else mReason
    let armedWakeups := cellNat r 27
    let evVerified := (cellNat r 28) != 0
    let rawProj := cell r 29
    let proj :=
      match callerUserId? with
      | some uid =>
        if !rawProj.isEmpty && rawProj.startsWith (uid ++ ":") then
          (rawProj.drop (uid.length + 1)).toString
        else if !bootstrapAdminId.isEmpty && uid == bootstrapAdminId then
          rawProj
        else
          match rawProj.splitOn ":" with
          | [_, rest] => rest
          | _ => rawProj
      | none => rawProj
    let projJson := if proj.isEmpty then "null" else jsonEscape proj
    let track := cell r 30
    let githubPr := cell r 31
    let workDir := cell r 32
    let totalCostCents := cellNat r 33
    let ownerUid := cell r 34
    let ownerUname := cell r 35
    let folderVal := normalizeMissionFolder (cell r 36)
    let placeRev := cellNat r 37
    let parentMid := cell r 38
    let parentJson := if parentMid.isEmpty then "null" else jsonEscape parentMid
    let createdAtVal := cell r 39
    let metaUpdVal := cell r 40
    let metaUpdJson := if metaUpdVal.isEmpty then "null" else jsonEscape metaUpdVal
    let shortDescVal := cell r 41
    let shortDescJson := if shortDescVal.isEmpty then "null" else jsonEscape shortDescVal
    let wsIdVal := cell r 42
    let wsNameVal := cell r 43
    let wsNameJson := if wsNameVal.isEmpty then "null" else jsonEscape wsNameVal
    let agentVal := cell r 44
    let agentJson := if agentVal.isEmpty then "null" else jsonEscape agentVal
    let cfgProfVal := cell r 45
    let cfgProfJson := if cfgProfVal.isEmpty then "null" else jsonEscape cfgProfVal
    let resumableBool := (cellNat r 46) != 0
    let liveChildrenCount := cellNat r 48
    let goalMode := cellNat r 49 != 0
    let goalObjective := cell r 50
    let rawHist := cell r 47
    let mut histOut := if rawHist.startsWith "[" then rawHist else "[]"
    if includeHistory && (cell r 3).startsWith "cloud_" && histOut == "[]" then
      if let .ok cRows ← execParamQuery st.missionsDb
          "SELECT COALESCE(data,'{}') FROM cloud_executions WHERE mission_id=?1 ORDER BY revision DESC, rowid DESC LIMIT 1;"
          #[missionId] then
        if cRows.size > 1 then
          let dataStr := (cRows[1]?.bind (·[0]?)).getD "{}"
          if let .ok dataJv := OrbBin.Json.parse dataStr then
            if let some turns := dataJv.fieldArr? "turns" then
              let startIdx := if turns.size > 100 then turns.size - 100 else 0
              let mut items : Array JVal := #[]
              for idx in [startIdx:turns.size] do
                let t := turns[idx]!
                let p := (t.fieldStr? "prompt").getD ""
                if !p.trimAscii.toString.isEmpty then
                  items := items.push (.obj #[("role", .str "user"), ("content", .str p)])
                if let some res := t.fieldStr? "result" then
                  if !res.trimAscii.toString.isEmpty then
                    items := items.push (.obj #[("role", .str "assistant"), ("content", .str res)])
              histOut := renderCompact (.arr items)
    let viewerRole :=
      match callerUserId? with
      | some uid => if ownerUid == uid then "owner" else "participant"
      | none => "owner"
    let sharedWithJson ← match ← listMissionSharesJson st missionId with
      | .ok sj => pure sj
      | .error _ => pure "[]"
    let verdict := deriveMissionHealthVerdict status effReason orph superBy place
      ((cellNat r 15).toUInt64 == st.bootEpoch) false ((cellNat r 24) > 0) ((cellNat r 25) > 0) (armedWakeups > 0) hasEv
    let evJson :=
      if hasEv then
        s!"\{\"terminal_reason\":{jsonEscape evReason},\"summary\":{jsonEscape evSummary},\"artifact_ref\":{jsonEscape evArtifact},\"verified\":{if evVerified then "true" else "false"},\"recorded_at\":{jsonEscape evRecorded}}"
      else "null"
    let cont ← continuationJsonForMission st missionId
    let .ok contJson := cont | return .error "continuation_json_failed"
    let tags := cell r 26
    let tagsOut :=
      if tags.startsWith "[" then tags
      else projectCompatibilityTagsJson authMode place superBy orph diskGib.toUInt64
    return .ok (some (
      s!"\{\"id\":{jsonEscape (cell r 0)},\"title\":{jsonEscape (cell r 1)},\"status\":{jsonEscape status}," ++
      s!"\"backend\":{jsonEscape (cell r 3)},\"model_override\":{jsonEscape modelOverride},\"model_effort\":{jsonEscape modelEffort}," ++
      s!"\"served_model\":{if (cell r 55).isEmpty then "null" else jsonEscape (cell r 55)}," ++
      s!"\"project\":{projJson},\"folder\":{jsonEscape folderVal},\"placement_revision\":{placeRev}," ++
      s!"\"parent_mission_id\":{parentJson},\"live_children_count\":{liveChildrenCount},\"track\":{jsonEscape track},\"github_pr\":{jsonEscape githubPr}," ++
      s!"\"working_directory\":{jsonEscape workDir},\"workspace_id\":{jsonEscape wsIdVal},\"workspace_name\":{wsNameJson}," ++
      s!"\"agent\":{agentJson},\"config_profile\":{cfgProfJson},\"resumable\":{if resumableBool then "true" else "false"}," ++
      s!"\"short_description\":{shortDescJson},\"created_at\":{jsonEscape createdAtVal}," ++
      s!"\"updated_at\":{jsonEscape (cell r 7)},\"metadata_updated_at\":{metaUpdJson},\"total_cost_cents\":{totalCostCents}," ++
      s!"\"authority_mode\":{jsonEscape authMode},\"placement_kind\":{jsonEscape place}," ++
      s!"\"superseded_by_mission_id\":{jsonEscape superBy},\"orphaned_at\":{jsonEscape orph},\"reserved_disk_gib\":{diskGib}," ++
      s!"\"viewer_role\":{jsonEscape viewerRole},\"owner_username\":{jsonEscape ownerUname},\"shared_with\":{sharedWithJson}," ++
      s!"\"lineage\":{missionLineageJson (cell r 0) superBy (cell r 14) (cell r 54)}," ++
      s!"\"state_revision\":{cellNat r 14},\"not_before\":{cellNat r 17},\"resume_intent\":{cellNat r 18}," ++
      s!"\"run_generation\":{cellNat r 19},\"health_verdict\":{jsonEscape verdict}," ++
      s!"\"terminal_evidence\":{evJson},\"continuation\":{contJson},\"tags\":{tagsOut}," ++
      (if includeHistory then s!"\"history\":{histOut}," else "") ++
      s!"\"autonomous_decisions\":{cell r 52},\"remote_job\":{cell r 53}," ++
      s!"\"goal_mode\":{if goalMode then "true" else "false"},\"goal_objective\":{jsonEscape goalObjective},\"goal_iteration\":{cellNat r 51}" ++
      (if goalMode || (!mReason.isEmpty && (status == "interrupted" || status == "failed" || status == "cancelled" || status == "canceled" || status == "not_feasible" || (status == "awaiting_user" && mReason == "awaiting_wakeup")))
       then s!",\"terminal_reason\":{jsonEscape mReason}" else "") ++ "}"))

def ensureQueueContSchema (st : CoreStore) : IO (Except String Unit) := do
  match ← st.missionsDb.mu.atomically (sqliteExecRaw st.missionsDb.handle queueContSchemaSql) with
  | .error e => return .error e
  | .ok () =>
    let r1 : Except String Unit ← st.missionsDb.mu.atomically (do
      for stmt in queueContAdditiveAlters do
        match ← sqliteExecRaw st.missionsDb.handle stmt with
        | .ok () => pure ()
        | .error e =>
          if (e.toLower.splitOn "duplicate column name").length ≤ 1 then
            return Except.error e
      return Except.ok ())
    match r1 with
    | .error e => return .error e
    | .ok () => return .ok ()

/-- When a multi-turn mission starts a fresh harness session (`resumeSid? = none`: a harness
    transfer fork, or `backend` changed via `PATCH /api/control/missions/:id/settings`), carry over
    the mission board and recent completed conversation turns so the new harness retains full
    continuity. Every placement delivers its prompt through this: node turns
    (`RemoteDispatch.prepareRemoteHarnessCommand`), Core-host turns (`launchLocalCoreMissionTurn`)
    and turns on the user's computer (the `client-run` `begin` receipt). -/
def buildFreshSessionTranscriptHandoff
    (store : CoreStore) (missionId currentPrompt : String) : IO String := do
  if missionId.isEmpty || currentPrompt.utf8ByteSize ≥ 12000 then return currentPrompt
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT event_type, COALESCE(payload,''), COALESCE(content,'') " ++
       "FROM mission_events WHERE mission_id=?1 " ++
       "AND event_type IN ('user_message','assistant_message') " ++
       "ORDER BY id DESC LIMIT 13;") #[missionId]
    | return currentPrompt
  if rows.size ≤ 1 then return currentPrompt
  let mut revTurns : Array (String × String) := #[]
  let mut sawAssistant := false
  for i in [1:rows.size] do
    let r := rows[i]!
    let evType := cell r 0
    let payload := cell r 1
    let fallback := cell r 2
    let text :=
      (((OrbBin.Json.parse payload).toOption.bind fun j =>
          (j.fieldStr? "content").orElse (fun _ => j.fieldStr? "text")).getD fallback).trimAscii.toString
    if !text.isEmpty then
      if evType == "assistant_message" then sawAssistant := true
      revTurns := revTurns.push (evType, text)
  unless sawAssistant do return currentPrompt
  let chron := revTurns.reverse
  let trimmedCurr := currentPrompt.trimAscii.toString
  let prior :=
    if h : chron.size > 0 then
      let last := chron[chron.size - 1]
      if last.1 == "user_message" && last.2 == trimmedCurr then chron.pop else chron
    else chron
  let mut boardText := ""
  if let .ok bRows ← execParamQuery store.missionsDb
      "SELECT COALESCE(text,'') FROM mission_board WHERE mission_id=?1 LIMIT 1;" #[missionId] then
    if bRows.size > 1 then
      boardText := (cell bRows[1]! 0).trimAscii.toString
  if prior.isEmpty && boardText.isEmpty then return currentPrompt
  let clip (s : String) (limit : Nat) : String :=
    if s.length ≤ limit then s else (s.take limit).toString ++ "\n...[truncated]"
  let maxHandoffBytes : Nat := 13500 - min currentPrompt.utf8ByteSize 12000
  let mut sections : Array String := #[
    "[Mission Context Handoff — new harness session on existing mission]",
    "Earlier turns ran under a previous session or harness; workspace files and git state on disk are preserved."
  ]
  let mut budget : Nat := 240
  if !boardText.isEmpty then
    let bClip := clip boardText 2200
    let sec := s!"--- Mission Board ---\n{bClip}"
    if budget + sec.utf8ByteSize + 80 ≤ maxHandoffBytes then
      sections := sections.push sec
      budget := budget + sec.utf8ByteSize + 4
  for (evType, txt) in prior do
    let role := if evType == "assistant_message" then "Assistant" else "User"
    let tClip := clip txt 1600
    let sec := s!"--- Prior {role} ---\n{tClip}"
    if budget + sec.utf8ByteSize + 80 ≤ maxHandoffBytes then
      sections := sections.push sec
      budget := budget + sec.utf8ByteSize + 4
  if sections.size ≤ 2 then return currentPrompt
  sections := sections.push "[End Mission Context Handoff — Current Turn Instruction]"
  return String.intercalate "\n\n" sections.toList ++ "\n\n" ++ currentPrompt

/-- Whether a `placement_kind = 'client'` mission belongs to `clientId`.
    Missions tagged with `client-device:<uuid>` or `worker-client:<uuid>` match only that computer;
    untagged client missions match when explicitly addressed (`explicitSingleMission`) or already
    bound on `clientId` (`knownMissionIds`). -/
def missionBelongsToClientDevice
    (tagsJson clientId : String)
    (knownMissionIds : Array String)
    (missionId : String)
    (explicitSingleMission : Bool) : Bool :=
  let tags : Array String :=
    match OrbBin.Json.parse tagsJson with
    | .ok (.arr xs) => xs.filterMap JVal.asStr?
    | _ => #[]
  let deviceTags := tags.filter (fun (t : String) => t.startsWith "client-device:" || t.startsWith "worker-client:")
  if !deviceTags.isEmpty then
    deviceTags.any (fun (t : String) => t == s!"client-device:{clientId}" || t == s!"worker-client:{clientId}")
  else
    explicitSingleMission || knownMissionIds.contains missionId

/-- List at most one earliest waiting message per idle client-placed mission owned by `clientId`
    from `remote_message_queue` (`user_id = 'core'`, `state = 'waiting'`, `phase = 0`). -/
def listClientInboxMessages
    (st : CoreStore)
    (clientId : String)
    (targetMissionId? : Option String)
    (knownMissionIds : Array String)
    (allowMission : String → IO Bool) : IO (Array JVal) := do
  let baseSql :=
    "SELECT q.message_id, q.mission_id, q.payload, COALESCE(m.tags,'[]'), COALESCE(m.backend,''), " ++
    "COALESCE(m.working_directory,''), COALESCE(m.model_override,''), COALESCE(m.model_effort,''), COALESCE(m.session_id,'') " ++
    "FROM remote_message_queue q JOIN missions m ON m.id = q.mission_id " ++
    "WHERE q.user_id='core' AND q.state='waiting' AND COALESCE(q.phase,0)=0 " ++
    "AND COALESCE(m.placement_kind,'')='client' " ++
    "AND COALESCE(m.status,'') NOT IN ('active','pending','acknowledged','cancelled') " ++
    "AND NOT EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id = m.id AND r.execution_state NOT IN ('terminal','completed','failed','aborted')) "
  let (sql, args) :=
    match targetMissionId? with
    | some mid => (baseSql ++ "AND q.mission_id=?1 ORDER BY q.sequence ASC LIMIT 128;", #[mid])
    | none => (baseSql ++ "ORDER BY q.sequence ASC LIMIT 256;", #[])
  let .ok rows ← execParamQuery st.missionsDb sql args
    | return #[]
  let mut out : Array JVal := #[]
  let mut seenMissions : Array String := #[]
  for i in [1:rows.size] do
    let r := rows[i]!
    let msgId := (cell r 0).trimAscii.toString
    let mid := (cell r 1).trimAscii.toString
    let payload := cell r 2
    let tagsJson := cell r 3
    let backend := (cell r 4).trimAscii.toString
    let workDir := cell r 5
    let modelOv := (cell r 6).trimAscii.toString
    let modelEff := (cell r 7).trimAscii.toString
    let sessionId := (cell r 8).trimAscii.toString
    let content := (queuePayloadContent? payload).getD ""
    if !msgId.isEmpty && !mid.isEmpty && !content.isEmpty && !seenMissions.contains mid then
      if missionBelongsToClientDevice tagsJson clientId knownMissionIds mid targetMissionId?.isSome then
        if ← allowMission mid then
          seenMissions := seenMissions.push mid
          out := out.push (.obj #[
            ("id", .str msgId),
            ("target_mission_id", .str mid),
            ("content", .str content),
            ("backend", .str backend),
            ("working_directory", .str workDir),
            ("model_override", .str modelOv),
            ("model_effort", .str modelEff),
            ("session_id", .str sessionId)
          ])
  return out

/-- Mark a client-inbox message (`user_id = 'core'`) delivered (`phase = 2`, `state = 'delivered'`). -/
def ackClientInboxMessage
    (st : CoreStore)
    (messageId nowIso : String)
    (allowMission : String → IO Bool) : IO (Except String Bool) := do
  let cleanId := messageId.trimAscii.toString
  if cleanId.isEmpty then return .ok false
  let mid ← match ← execParamQuery st.missionsDb
      "SELECT mission_id FROM remote_message_queue WHERE user_id='core' AND message_id=?1 LIMIT 1;" #[cleanId] with
    | .ok rows =>
      if rows.size > 1 then pure ((cell rows[1]! 0).trimAscii.toString)
      else
        match ← execParamQuery st.missionsDb
            "SELECT mission_id FROM queue_item_receipts WHERE message_id=?1 LIMIT 1;" #[cleanId] with
        | .ok rrows => pure (if rrows.size > 1 then (cell rrows[1]! 0).trimAscii.toString else "")
        | .error e => return .error e
    | .error e => return .error e
  if mid.isEmpty then return .ok false
  if !(← allowMission mid) then return .error "forbidden"
  withImmediateTx st.missionsDb do
    let u1 ← execParamQueryUnlocked st.missionsDb
      ("UPDATE remote_message_queue SET state='delivered', phase=2 " ++
       "WHERE user_id='core' AND message_id=?1 AND COALESCE(phase,0) IN (0,1,2);")
      #[cleanId]
    if let .error e := u1 then return .error e
    let u2 ← execParamQueryUnlocked st.missionsDb
      ("UPDATE queue_item_receipts SET phase=2, updated_at=?2 " ++
       "WHERE message_id=?1 AND COALESCE(phase,0) IN (0,1,2);")
      #[cleanId, nowIso]
    if let .error e := u2 then return .error e
    return .ok true

end OrbCore.QueueCont
