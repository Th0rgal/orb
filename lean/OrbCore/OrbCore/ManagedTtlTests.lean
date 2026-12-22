import OrbCore.ManagedTtl
import OrbCore.ManagedProvisioningTests

namespace OrbCore.ManagedTtlTests

open OrbCore.Managed OrbCore.ManagedProvider OrbCore.ManagedTtl OrbCore.Store OrbBin.Json

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"managed TTL: {label}")

private def requireOk {α : Type} (result : Except String α) (label : String) : IO α := do
  match result with
  | .ok value => return value
  | .error e => throw (IO.userError s!"managed TTL: {label}: {e}")

private def checkError {α : Type} (result : Except String α) (expected label : String) : IO Unit := do
  match result with
  | .error e => check (e == expected) s!"{label}: expected {expected}, got {e}"
  | .ok _ => throw (IO.userError s!"managed TTL: {label}: unexpectedly succeeded")

private def fleet : ManagedFleetState := {
  enabled := true, boatEnabled := true, dailyCapCents := 100000, maxConcurrent := 1000
}

private def machine (mc : ManagedComputeStore) (id : String) : IO ManagedMachine := do
  let some (m, _) ← getManagedMachine? mc id
    | throw (IO.userError s!"managed TTL: missing fixture {id}")
  return m

private def sql (mc : ManagedComputeStore) (query : String) (args : Array String := #[]) :
    IO (Array (Array String)) := do
  requireOk (← execParamQuery mc.db query args) "fixture/query"

/-- Exercise real reservation/readiness methods, with no bootstrap or real guest.
    The store's trusted fixture poll accepts an explicit virtual timestamp. -/
private def seed (mc : ManagedComputeStore) (id : String) (start : UInt64 := 1000)
    (ttl : UInt64 := 5) (deletable : UInt64 := 1000) (owner : String := "") : IO ManagedMachine := do
  discard <| requireOk (← provisionManagedMachine mc fleet {
    id, sandboxName := s!"orb-managed-{id}", provider := "boat", ownerUserId := "alice",
    ownerMission := owner, ttlMinutes := ttl, spentCents := ttl, deletableAtSec := deletable
  } start) "reserve fixture"
  discard <| requireOk (← bindManagedProviderId mc id s!"remote-{id}" 1) "bind fixture"
  discard <| requireOk (← recordAuthenticatedManagedPoll mc id 1 start) "ready fixture"
  machine mc id

private def stop (mc : ManagedComputeStore) (m : ManagedMachine) (now : UInt64) : IO Unit := do
  discard <| requireOk (← applyVmLifecycle mc m.id {
    opCode := Orb.ManagedNode.VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
    presentedBootEpoch := m.nodeBootEpoch, nowEpoch := now
  }) "stop fixture"

private def extensionTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-extensions.db") "open extensions"
  try
    let calls ← IO.mkRef (#[] : Array (String × UInt64))
    let response ← IO.mkRef (none : Option ProviderError)
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let provider : Provider := { template with
      quoteCents := fun _ ttl => .ok ttl
      extend := fun id seconds => do
        calls.modify (·.push (id, seconds))
        if let some e ← response.get then return .error e
        return .ok ()
    }
    let original ← seed mc "explicit"
    let updated ← requireOk (← extendWorker mc fleet provider original.id "explicit-key" 5 1100)
      "explicit extension"
    check ((← calls.get) == #[(original.providerId, 500)])
      "provider receives remaining seconds to absolute target 1600, not added duration 300"
    check (updated.expiresAtSec == 1600 && updated.ttlMinutes == 10 && updated.spentCents == 10 &&
      updated.id == original.id && updated.providerId == original.providerId &&
      updated.nodeBootEpoch == original.nodeBootEpoch && updated.sandboxName == original.sandboxName &&
      updated.ownerUserId == original.ownerUserId && updated.createdAtSec == original.createdAtSec)
      "successful extension preserves public/node/provider identity and charges once"
    let replay ← requireOk (← extendWorker mc fleet provider original.id "explicit-key" 5 1150) "replay"
    check (replay.expiresAtSec == 1600 && replay.spentCents == 10 && (← calls.get).size == 1)
      "completed same-key retry neither adds duration nor performs provider I/O"
    checkError (← extendWorker mc fleet provider original.id "explicit-key" 10 1150)
      "managed_idempotency_conflict" "retry cannot change duration"
    let charges ← sql mc "SELECT COUNT(*),SUM(cents) FROM managed_cost_reservations WHERE machine_id=?1;" #[original.id]
    check (cell charges[1]! 0 == "2" && cell charges[1]! 1 == "10") "one create plus one extension charge"

    let capped ← seed mc "hard-cap" 1000 715
    let capResult ← requireOk (← extendWorker mc fleet provider capped.id "hard-cap-key" 10 1100) "hard cap"
    check (capResult.expiresAtSec == 44200 && capResult.ttlMinutes == 720 &&
      (← calls.get).back! == (capped.providerId, 43100)) "deadline clamps to current boot start plus 720 minutes"
    let beforeMax := (← calls.get).size
    checkError (← extendWorker mc fleet provider capped.id "over-hard-cap" 5 1101)
      "managed_max_lifetime_reached" "cannot extend past hard limit"
    check ((← calls.get).size == beforeMax) "hard-limit rejection precedes I/O"

    -- Resume uses the actual durable resume intent, not a synthetic created_at.
    let predecessor ← seed mc "resumed"
    stop mc predecessor 1100
    let (intent, _) ← requireOk (← prepareManagedResume mc fleet predecessor.id "ttl-resume"
      "resume-enroll" 5 5 10000 10100) "reserve resumed boot"
    discard <| requireOk (← bindManagedResumeProvider mc intent.id "remote-resumed-boot-two") "bind resumed boot"
    discard <| requireOk (← recordAuthenticatedManagedPoll mc predecessor.id 2 10001) "commit resumed boot"
    let resumed ← requireOk (← extendWorker mc fleet provider predecessor.id "resumed-cap" 720 10010) "extend resumed boot"
    check (resumed.createdAtSec == 1000 && resumed.nodeBootEpoch == 2 &&
      resumed.providerId == "remote-resumed-boot-two" && resumed.expiresAtSec == 53200 &&
      resumed.ttlMinutes == 720 && (← calls.get).back! == (resumed.providerId, 43190))
      "resumed lifetime starts at 10000, not the original machine creation or readiness poll"

    let refused ← seed mc "refused"
    let beforeRefusal ← sql mc "SELECT spent_today_cents FROM managed_fleet_state WHERE singleton_id=1;"
    response.set (some { code := "denied", status := 403 })
    checkError (← extendWorker mc fleet provider refused.id "refused-key" 5 1100)
      "managed_provider_extension_failed" "definitive provider error is propagated"
    let unchanged ← machine mc refused.id
    let refund ← sql mc "SELECT COUNT(*) FROM managed_cost_reservations WHERE id='extend:refused-key';"
    let failedIntent ← sql mc "SELECT state FROM managed_extension_intents WHERE id='refused-key';"
    let afterRefusal ← sql mc "SELECT spent_today_cents FROM managed_fleet_state WHERE singleton_id=1;"
    check (unchanged.expiresAtSec == 1300 && unchanged.spentCents == 5 &&
      cell beforeRefusal[1]! 0 == cell afterRefusal[1]! 0 &&
      cell refund[1]! 0 == "0" && cell failedIntent[1]! 0 == "failed")
      "definitive refusal never claims success and releases its durable reservation"
    let beforeFailedReplay := (← calls.get).size
    checkError (← extendWorker mc fleet provider refused.id "refused-key" 5 1110)
      "managed_extension_failed" "failed-key replay cannot manufacture success"
    check ((← calls.get).size == beforeFailedReplay) "definitively failed key is not sent again"
    response.set none
    discard <| requireOk (← extendWorker mc fleet provider refused.id "new-after-refusal" 5 1120)
      "released pending slot permits a new key"

    let uncertain ← seed mc "uncertain"
    response.set (some { code := "timeout", status := 0 })
    checkError (← extendWorker mc fleet provider uncertain.id "uncertain-key" 5 1100)
      "managed_extension_outcome_uncertain" "uncertain provider error"
    check ((← machine mc uncertain.id).expiresAtSec == 1300 &&
      (← machine mc uncertain.id).spentCents == 5) "uncertain result does not claim local success"
    let pending ← requireOk (← pendingManagedExtensions mc) "pending extension read"
    let some pendingIntent := pending[0]?
      | throw (IO.userError "managed TTL: missing uncertain extension intent")
    check (pending.size == 1 && pendingIntent.newExpiry == 1600 && pendingIntent.cost == 5)
      "uncertain extension retains fixed target and reserved cost"
    -- A 5xx retry is also uncertain, not a release of the reservation.
    response.set (some { code := "unavailable", status := 503 })
    checkError (← extendWorker mc fleet provider uncertain.id "uncertain-key" 5 1200)
      "managed_extension_outcome_uncertain" "server error retains retry intent"
    check ((← calls.get).back! == (uncertain.providerId, 400)) "uncertain retry keeps target 1600"
    response.set none
    let recovered ← requireOk (← extendWorker mc fleet provider uncertain.id "uncertain-key" 5 1250) "uncertain retry success"
    let retainedCharge ← sql mc "SELECT COUNT(*),SUM(cents) FROM managed_cost_reservations WHERE machine_id=?1;" #[uncertain.id]
    check (recovered.expiresAtSec == 1600 && recovered.spentCents == 10 &&
      (← calls.get).back! == (uncertain.providerId, 350) &&
      cell retainedCharge[1]! 0 == "2" && cell retainedCharge[1]! 1 == "10")
      "uncertain retries shorten remaining seconds without adding duration or cost"

    let budgeted ← seed mc "budgeted"
    let beforeBudget := (← calls.get).size
    let totals ← sql mc "SELECT spent_today_cents FROM managed_fleet_state WHERE singleton_id=1;"
    let total := cellU64 totals[1]! 0
    discard <| requireOk (← saveManagedFleetConfig mc true true total total 1000) "set exact fleet cap"
    checkError (← extendWorker mc fleet provider budgeted.id "fleet-cap" 5 1100)
      "managed_spawn_rejected" "durable fleet cap beats stale caller defaults"
    discard <| requireOk (← saveManagedFleetConfig mc true true 100000 total 1000) "restore fleet cap"
    checkError (← extendWorker mc fleet provider budgeted.id "user-cap" 5 1100
      (some { capCents := 1, inferenceCents := 0, computeCents := 0 }))
      "managed_user_spend_cap_exceeded" "durable user reservations beat stale spend snapshot"
    check ((← calls.get).size == beforeBudget) "fleet and user cost rejection both precede provider I/O"
    let rejectedIntents ← sql mc "SELECT COUNT(*) FROM managed_extension_intents WHERE id IN ('fleet-cap','user-cap');"
    check (cell rejectedIntents[1]! 0 == "0") "rejected admission leaves no pending extension"
  finally
    closeManagedComputeStore mc

private def fencingTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-fencing.db") "open fencing"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-fencing-core") "open fencing core"
  try
    let m ← seed mc "pending"
    let calls ← IO.mkRef (#[] : Array String)
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let provider : Provider := { template with
      quoteCents := fun _ ttl => .ok ttl
      extend := fun _ seconds => do
        calls.modify (·.push s!"extend:{seconds}")
        return .error { code := "timeout", status := 0 }
      get := fun id => do
        calls.modify (·.push "get")
        return .ok { providerId := id, state := "running" }
      destroy := fun _ => do calls.modify (·.push "destroy"); return .ok ()
    }
    let resolve : Resolver := fun _ => pure (.ok provider)
    checkError (← extendWorker mc fleet provider m.id "pending-key" 5 1200)
      "managed_extension_outcome_uncertain" "prepare uncertain fencing fixture"
    checkError (← claimManagedExpiry mc m.id 1300) "managed_extension_pending"
      "pending target protects old deadline from expiry claim"
    discard <| requireOk (← tick mc core fleet resolve 1301) "tick pending extension"
    check ((← calls.get) == #["extend:400", "extend:299"] &&
      (← machine mc m.id).status == "ready" && !(← machine mc m.id).cordoned)
      "reaper retries fixed target but cannot observe/destroy guest at the old deadline"
    discard <| requireOk (← recordAuthenticatedManagedPoll mc m.id 1 1301) "pending target permits heartbeat"
    checkError (← recordAuthenticatedManagedPoll mc m.id 2 1302) "stale_boot_epoch"
      "pending extension never authorizes another boot"
    checkError (← recordAuthenticatedManagedPoll mc m.id 1 1600) "managed_machine_expired"
      "pending extension cannot let heartbeat cross its fixed target"
    discard <| requireOk (← claimManagedExpiry mc m.id 1600) "claim at fixed target"
    checkError (← finishManagedExtension mc "pending-key" true) "managed_expiry_already_claimed"
      "expiry wins against an in-flight late provider acknowledgement"
    -- Use a pre-expiry timestamp to distinguish the durable claim fence from
    -- mere now >= expires rejection; this is an intentional interleaving replay.
    checkError (← prepareManagedExtension mc fleet m.id "race-after-claim" 5 1299
      (fun _ ttl => .ok ttl)) "managed_expiry_already_claimed"
      "durable expiry claim blocks racing extension even with a stale clock"
    check ((← machine mc m.id).expiresAtSec == 1300 && (← machine mc m.id).status == "destroying")
      "late completion cannot resurrect a claimed lease"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

private def reaperTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-reaper.db") "open reaper"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-reaper-core") "open reaper core"
  try
    discard <| requireOk (← execParamQuery core.missionsDb
      "INSERT INTO missions(id,owner_user_id,project) VALUES('ttl-owner','alice','ttl-tests');" #[]) "owner fixture"
    let active ← seed mc "active" 1000 5 1000 "ttl-owner"
    let archived ← seed mc "archived" 1000 5 1000 "ttl-owner"
    stop mc archived 1100
    let archiveObserved ← seed mc "archive-observed" 1000 5 1000 "ttl-owner"
    let retry ← seed mc "destroy-retry" 1000 5 1000 "ttl-owner"
    let minimum ← seed mc "minimum" 1000 5 1500 "ttl-owner"
    let fresh ← seed mc "fresh" 1250 5 1250 "ttl-owner"
    let destroys ← IO.mkRef (#[] : Array String)
    let gets ← IO.mkRef (#[] : Array String)
    let usageCalls ← IO.mkRef (#[] : Array String)
    let failDestroy ← IO.mkRef true
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let provider : Provider := { template with
      isStopped := fun state => state == "archived" || state == "stopped"
      get := fun id => do
        gets.modify (·.push id)
        return .ok {
          providerId := id
          state := if id == archived.providerId || id == archiveObserved.providerId then "archived" else "running"
        }
      destroy := fun id => do
        destroys.modify (·.push id)
        if id == retry.providerId && (← failDestroy.get) then
          return .error { code := "unavailable", status := 503 }
        return .ok ()
      usageCents := fun id => do
        usageCalls.modify (·.push id)
        return .ok (if id == active.providerId then some 17 else none)
    }
    let resolve : Resolver := fun _ => pure (.ok provider)
    -- Actively polling guests stay within `silentProbeDelaySec` before the warning tick.
    for vm in #[active, archiveObserved, retry, minimum] do
      discard <| requireOk (← recordAuthenticatedManagedPoll mc vm.id 1 1190) s!"poll {vm.id} before warning"
    -- Warning is owner-scoped and idempotent, with no provider work beforehand.
    discard <| requireOk (← tick mc core fleet resolve 1200) "warning tick"
    discard <| requireOk (← tick mc core fleet resolve 1200) "repeat warning tick"
    check ((← gets.get).isEmpty && (← destroys.get).isEmpty && (← usageCalls.get).isEmpty)
      "unexpired and fresh guests incur no provider I/O"
    let warnings ← requireOk (← execParamQuery core.missionsDb
      "SELECT COUNT(*) FROM mission_events WHERE mission_id='ttl-owner' AND json_extract(payload,'$.code')='managed_machine_expiring';" #[]) "warning count"
    check (cell warnings[1]! 0 == "5") "one owner warning per expiring guest despite repeated tick"

    discard <| requireOk (← recordAuthenticatedManagedPoll mc minimum.id 1 1290) "poll minimum before expiry"
    let first ← requireOk (← tick mc core fleet resolve 1300) "expiry tick"
    check (((first.fieldArr? "reaped").getD #[]).size == 3 &&
      ((first.fieldArr? "pending").getD #[]) == #[.str retry.id]) "active and archived cleanup succeeds; failed destroy stays pending"
    check ((← destroys.get).size == 2 && (← destroys.get).contains active.providerId &&
      (← destroys.get).contains retry.providerId && !(← destroys.get).contains archived.providerId &&
      !(← destroys.get).contains archiveObserved.providerId) "never delete already nonbilling archived disks"
    check ((← gets.get).size == 4 && !(← gets.get).contains minimum.providerId &&
      !(← gets.get).contains fresh.providerId) "minimum lease and fresh guest both defer all provider work"
    check ((← machine mc active.id).status == "destroyed" &&
      (← machine mc archived.id).status == "stopped" &&
      (← machine mc archiveObserved.id).status == "stopped") "running guest destroyed; archived disks retained under stopped lifecycle"
    let pendingMachine ← machine mc retry.id
    check (pendingMachine.status == "destroying" &&
      pendingMachine.expiryCleanupState == "pending") "failed destroy is fenced, not falsely closed"
    checkError (← recordAuthenticatedManagedPoll mc retry.id 1 1300) "managed_machine_expired"
      "fresh heartbeat cannot revive an expired cleanup-pending guest"
    let deferred ← machine mc minimum.id
    check (!deferred.cordoned && deferred.status == "ready" &&
      (← machine mc fresh.id).lastPollSec == 1250) "minimum lease deferral and fresh state preserved"
    let usage ← sql mc
      "SELECT spend_cents,spend_source,state FROM managed_expirations WHERE machine_id=?1;" #[active.id]
    let estimate ← sql mc
      "SELECT spend_cents,spend_source,state FROM managed_expirations WHERE machine_id=?1;" #[archived.id]
    check (cell usage[1]! 0 == "17" && cell usage[1]! 1 == "provider_usage" && cell usage[1]! 2 == "completed" &&
      cell estimate[1]! 0 == "5" && cell estimate[1]! 1 == "lease_reservation_estimate")
      "recorded provider usage is distinct from an explicitly labeled reservation estimate"
    let cleanedEvents ← requireOk (← execParamQuery core.missionsDb
      ("SELECT json_extract(payload,'$.machine_id'),json_extract(payload,'$.spend_cents'),json_extract(payload,'$.spend_source') " ++
       "FROM mission_events WHERE mission_id='ttl-owner' AND json_extract(payload,'$.code')='managed_machine_expiry_cleaned';") #[]) "cleanup event payloads"
    check ((cleanedEvents.extract 1 cleanedEvents.size).any (fun row =>
        cell row 0 == active.id && cell row 1 == "17" && cell row 2 == "provider_usage") &&
      (cleanedEvents.extract 1 cleanedEvents.size).any (fun row =>
        cell row 0 == archived.id && cell row 1 == "5" && cell row 2 == "lease_reservation_estimate"))
      "owner cleanup events report actual usage or honestly labeled estimates"

    failDestroy.set false
    let second ← requireOk (← tick mc core fleet resolve 1301) "retry destroy tick"
    check (((second.fieldArr? "reaped").getD #[]).size == 1 &&
      ((second.fieldArr? "pending").getD #[]).isEmpty &&
      (← machine mc retry.id).status == "destroyed" && (← destroys.get).size == 3)
      "provider destroy failure retries and closes only after acknowledgement"
    let eventsBefore ← requireOk (← execParamQuery core.missionsDb
      "SELECT COUNT(*) FROM mission_events WHERE mission_id='ttl-owner';" #[]) "event count before replay"
    let ioBefore := ((← gets.get).size, (← destroys.get).size, (← usageCalls.get).size)
    discard <| requireOk (← tick mc core fleet resolve 1301) "repeat completed tick"
    let eventsAfter ← requireOk (← execParamQuery core.missionsDb
      "SELECT COUNT(*) FROM mission_events WHERE mission_id='ttl-owner';" #[]) "event count after replay"
    check (cell eventsBefore[1]! 0 == cell eventsAfter[1]! 0 &&
      ioBefore == ((← gets.get).size, (← destroys.get).size, (← usageCalls.get).size))
      "completed repeat tick duplicates neither owner events nor provider work"
    let eventCounts ← requireOk (← execParamQuery core.missionsDb
      ("SELECT json_extract(payload,'$.machine_id'),json_extract(payload,'$.code'),COUNT(*) FROM mission_events " ++
       "WHERE json_extract(payload,'$.code') IN ('managed_machine_expired','managed_machine_expiry_cleaned') " ++
       "GROUP BY json_extract(payload,'$.machine_id'),json_extract(payload,'$.code');") #[]) "expiry event counts"
    let counted := eventCounts.extract 1 eventCounts.size
    let has (id code : String) := counted.any (fun row => cell row 0 == id && cell row 1 == code)
    -- Three guests were serving work at expiry; `archived` was stopped earlier, so it
    -- gets the cleanup notice without the error-level expiry event.
    check (counted.size == 7 && counted.all (fun row => cell row 2 == "1") &&
      #[active.id, archiveObserved.id, retry.id].all (fun id => has id "managed_machine_expired") &&
      #[active.id, archived.id, archiveObserved.id, retry.id].all (fun id => has id "managed_machine_expiry_cleaned") &&
      !has archived.id "managed_machine_expired")
      "live guests get one expired and one cleaned event; an earlier-stopped guest gets only the cleanup notice"
    discard <| requireOk (← tick mc core fleet resolve 1500) "minimum lease boundary tick"
    check ((← machine mc minimum.id).status == "destroyed" &&
      (← destroys.get).contains minimum.providerId && (← machine mc fresh.id).status == "ready" &&
      !(← destroys.get).contains fresh.providerId) "minimum lease cleans exactly at boundary without reaping unexpired guest"
    -- Operator probe: read-only, both id forms, provider view beside Core's row.
    let destroysBefore := (← destroys.get).size
    let live ← inspectMachine mc resolve s!"managed-{fresh.id}" 1500
    let stoppedView ← inspectMachine mc resolve archived.id 1500
    check (live.fieldStr? "id" == some fresh.id && live.fieldStr? "provider_state" == some "running" &&
      live.fieldBool? "provider_billable" == some true && live.fieldBool? "expired" == some false)
      "inspect reports a live billable guest through its node id"
    check (stoppedView.fieldStr? "provider_state" == some "archived" &&
      stoppedView.fieldBool? "provider_billable" == some false) "inspect reports an archived nonbilling guest"
    check ((← inspectMachine mc resolve "x' OR 1=1" 1500).fieldStr? "error" == some "invalid_machine_id" &&
      (← inspectMachine mc resolve "no-such-machine" 1500).fieldStr? "error" == some "managed_machine_not_found" &&
      (← destroys.get).size == destroysBefore && (← machine mc fresh.id).status == "ready")
      "inspect rejects malformed ids and mutates nothing"
    -- A retained stopped disk is kept for `stoppedRetentionSec` after its expiry, then deleted.
    discard <| requireOk (← tick mc core fleet resolve (1300 + stoppedRetentionSec - 1)) "before retention ends"
    check (!(← destroys.get).contains archived.providerId && !(← destroys.get).contains archiveObserved.providerId &&
      (← machine mc archived.id).status == "stopped" && (← machine mc archiveObserved.id).status == "stopped")
      "a stopped disk is kept for the whole retention period"
    let retentionEnd ← requireOk (← tick mc core fleet resolve (1300 + stoppedRetentionSec)) "retention end tick"
    let reapedIds := ((retentionEnd.fieldArr? "reaped").getD #[]).map (·.fieldStr? "id")
    check ((← destroys.get).contains archived.providerId && (← destroys.get).contains archiveObserved.providerId &&
      (← machine mc archived.id).status == "destroyed" && (← machine mc archiveObserved.id).status == "destroyed" &&
      reapedIds.contains (some archived.id) && reapedIds.contains (some archiveObserved.id))
      "after the retention period the stopped disk is deleted at the provider and the row destroyed"
    let deletedEvents ← requireOk (← execParamQuery core.missionsDb
      ("SELECT COUNT(*) FROM mission_events WHERE mission_id='ttl-owner' AND " ++
       "json_extract(payload,'$.code')='managed_machine_stopped_disk_deleted';") #[]) "deleted disk events"
    let destroysAfterReap := (← destroys.get).size
    discard <| requireOk (← tick mc core fleet resolve (1301 + stoppedRetentionSec)) "after retention tick"
    check (cell deletedEvents[1]! 0 == "2" && (← destroys.get).size == destroysAfterReap)
      "the owner is told once per deleted disk and nothing is deleted twice"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

/-- Live rows without a deadline get one; an expired row with no sandbox closes; a row
    never bound to a provider id is bound by exact name before anything is destroyed. -/
private def deadlineTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-deadline.db") "open deadline"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-deadline-core") "open deadline core"
  try
    let legacy (id status phase : String) : IO Unit := do
      discard <| requireOk (← execParamQuery mc.db
        ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents,cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id) " ++
         "VALUES(?1,?2,'boat','xlarge',?3,'',60,0,0,1,0,'user','',?4,1,'');")
        #[id, s!"orb-managed-{id}", status, phase]) "legacy fixture"
    legacy "no-deadline-gone" "ready" "1"
    legacy "no-deadline-live" "ready" "1"
    legacy "no-deadline-stopped" "stopped" "2"
    let destroys ← IO.mkRef (#[] : Array String)
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let provider : Provider := { template with
      list := pure (.ok #[{ providerId := "bx-live", name := "orb-managed-no-deadline-live", state := "idle" }])
      get := fun id => pure (.ok { providerId := id, state := "idle" })
      destroy := fun id => do destroys.modify (·.push id); return .ok ()
    }
    let resolve : Resolver := fun _ => pure (.ok provider)
    discard <| requireOk (← tick mc core fleet resolve 5000) "deadline assignment tick"
    check ((← machine mc "no-deadline-gone").expiresAtSec == 5000 + 3600 &&
      (← machine mc "no-deadline-live").expiresAtSec == 5000 + 3600 &&
      (← machine mc "no-deadline-stopped").expiresAtSec == 5000 + 3600 && (← destroys.get).isEmpty)
      "live and stopped rows get one TTL from discovery; the provider is untouched"
    discard <| requireOk (← tick mc core fleet resolve 8599) "before deadline"
    check ((← machine mc "no-deadline-gone").status == "ready" && (← destroys.get).isEmpty) "nothing is reaped before the deadline"
    discard <| requireOk (← tick mc core fleet resolve 8600) "deadline tick"
    check ((← machine mc "no-deadline-gone").status == "destroyed" && (← destroys.get).isEmpty)
      "an expired row with no sandbox closes without a provider delete"
    check ((← machine mc "no-deadline-live").providerId == "bx-live" && (← destroys.get).isEmpty)
      "an unbound live row is bound by exact name first"
    discard <| requireOk (← tick mc core fleet resolve 8630) "cleanup tick"
    check ((← destroys.get) == #["bx-live"] && (← machine mc "no-deadline-live").status == "destroyed" &&
      (← machine mc "no-deadline-live").expiryCleanupState == "completed")
      "the bound billable guest is destroyed at the provider and its lease closed"
    discard <| requireOk (← tick mc core fleet resolve 8660) "repeat"
    check ((← destroys.get).size == 1) "cleanup is not repeated"
    check ((← machine mc "no-deadline-stopped").status == "stopped" &&
      (← machine mc "no-deadline-stopped").expiryCleanupState == "completed")
      "a legacy stopped row with no sandbox expires and keeps its stopped state for the retention period"
    discard <| requireOk (← tick mc core fleet resolve (8600 + stoppedRetentionSec)) "legacy stopped retention end"
    check ((← machine mc "no-deadline-stopped").status == "destroyed" && (← destroys.get).size == 1)
      "after retention a legacy stopped row with no sandbox closes without a provider delete"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

/-- The owner hears 20 and 5 minutes ahead, once each, and again after an extension. -/
private def warningTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-warning.db") "open warning"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-warning-core") "open warning core"
  try
    discard <| requireOk (← execParamQuery core.missionsDb
      "INSERT INTO missions(id,owner_user_id,project) VALUES('warn-owner','alice','ttl-tests');" #[]) "owner fixture"
    let hour ← seed mc "hour" 1000 60 1000 "warn-owner"
    let brief ← seed mc "brief" 1000 15 1000 "warn-owner"
    let provider := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let resolve : Resolver := fun _ => pure (.ok provider)
    let stages (machineId : String) : IO (Array String) := do
      let rows ← requireOk (← execParamQuery core.missionsDb
        ("SELECT json_extract(payload,'$.minutes_before') FROM mission_events WHERE mission_id='warn-owner' " ++
         "AND json_extract(payload,'$.code')='managed_machine_expiring' AND json_extract(payload,'$.machine_id')=?1 ORDER BY sequence;")
        #[machineId]) "warning rows"
      return (rows.extract 1 rows.size).map (cell · 0)
    let tickAt (now : UInt64) : IO Unit := do
      discard <| requireOk (← tick mc core fleet resolve now) s!"tick {now}"
      discard <| requireOk (← tick mc core fleet resolve now) s!"repeat tick {now}"
    -- `hour` lives 1000..4600, `brief` 1000..1900.
    tickAt 1010
    check ((← stages hour.id).isEmpty && (← stages brief.id).isEmpty)
      "no warning early, and none at birth for a VM shorter than the 20-minute notice"
    check (warningDue (← machine mc hour.id) 3399 == none && warningDue (← machine mc hour.id) 3400 == some 20 &&
      warningDue (← machine mc hour.id) 4299 == some 20 && warningDue (← machine mc hour.id) 4300 == some 5 &&
      warningDue (← machine mc hour.id) 4600 == none) "the thresholds are 20 and 5 minutes before expiry"
    tickAt 1650
    check ((← stages brief.id) == #["5"]) "a short VM still gets the 5-minute warning"
    tickAt 3400
    check ((← stages hour.id) == #["20"]) "one warning 20 minutes ahead"
    tickAt 4350
    check ((← stages hour.id) == #["20", "5"]) "one warning 5 minutes ahead"
    let text ← requireOk (← execParamQuery core.missionsDb
      ("SELECT json_extract(payload,'$.message'), event_type FROM mission_events WHERE mission_id='warn-owner' " ++
       "AND json_extract(payload,'$.machine_id')=?1 ORDER BY sequence DESC LIMIT 1;") #[hour.id]) "warning text"
    check ((cell text[1]! 0).startsWith s!"Managed VM {hour.sandboxName} (managed-{hour.id}) expires in at most 5 minutes" &&
      ((cell text[1]! 0).splitOn "extend_managed_machine").length == 2 && cell text[1]! 1 == "system")
      "the warning names the machine and what to do"
    -- A later deadline re-arms both warnings.
    discard <| requireOk (← execParamQuery mc.db "UPDATE managed_machines SET expires_at_sec=8200 WHERE id=?1;" #[hour.id]) "extend fixture"
    tickAt 4400
    check ((← stages hour.id) == #["20", "5"]) "an extended VM is quiet again"
    tickAt 7000
    tickAt 7950
    check ((← stages hour.id) == #["20", "5", "20", "5"]) "both warnings repeat for the new deadline"
    -- Core down across the 20-minute mark: only the warning that is still true is sent.
    let late ← seed mc "late" 1000 60 1000 "warn-owner"
    discard <| requireOk (← execParamQuery mc.db "UPDATE managed_machines SET expires_at_sec=20000 WHERE id=?1;" #[late.id]) "late fixture"
    tickAt 19800
    check ((← stages late.id) == #["5"]) "a missed 20-minute warning is not sent late"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

private def provisioningArchiveTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-provisioning-archive.db") "open archive"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-provisioning-archive-core") "open archive core"
  try
    for id in #["archived-provisioning", "stopped-provisioning", "missing-provisioning"] do
      discard <| requireOk (← provisionManagedMachine mc fleet {
        id, sandboxName := s!"orb-managed-{id}", ttlMinutes := 5, deletableAtSec := 1000
      } 1000) "reserve provisioning"
      discard <| requireOk (← bindManagedProviderId mc id ("bx-" ++ id) 1) "bind provisioning"
      discard <| requireOk (← putEnrollmentToken mc id "old-enrollment") "enrollment fixture"
    let .ok stoppedObservation := observeProviderPayload "boat" "stopped-provisioning" 200
        (.obj #[("state", .str "stopped")])
      | throw (IO.userError "stopped observation invalid")
    check (!(← applyProviderObservation mc { stoppedObservation with
        expectedProviderId? := some "wrong-provider", expectedBootEpoch? := some 1 } 1299 0 1).isOk &&
      !(← applyProviderObservation mc { stoppedObservation with
        expectedProviderId? := some "bx-stopped-provisioning", expectedBootEpoch? := some 2 } 1299 0 1).isOk)
      "phase-zero stopped normalization requires matching provider and boot fences"
    let destroys ← IO.mkRef (#[] : Array String)
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let provider := { template with
      isStopped := fun state => state == "archived" || state == "stopped"
      get := fun id => if id == "bx-missing-provisioning" then
        pure (.error { code := "provider_http_404", status := 404 })
        else pure (.ok { providerId := id, state := if id == "bx-stopped-provisioning" then "stopped" else "archived" })
      destroy := fun id => do destroys.modify (·.push id); return .ok ()
    }
    let result ← requireOk (← tick mc core fleet (fun _ => pure (.ok provider)) 1300) "archive expiry"
    let saved ← machine mc "archived-provisioning"
    check (saved.status == "stopped" && saved.providerId == "bx-archived-provisioning" &&
      saved.nodeBootEpoch == 1 && saved.expiryCleanupState == "completed" &&
      (← machine mc "missing-provisioning").status == "destroyed" && (← destroys.get).isEmpty &&
      ((result.fieldArr? "pending").getD #[]).isEmpty)
      "phase-zero archived disk stays stopped; genuine 404 closes without delete"
    check (!(← enrollManagedNode mc saved.id "old-enrollment" (some 1)).isOk)
      "archive correction revokes provisioning credentials"
    let stopped ← machine mc "stopped-provisioning"
    let some (_, stoppedSlice) ← getManagedMachine? mc stopped.id
      | throw (IO.userError "stopped provisioning missing")
    check (stopped.status == "stopped" && stopped.expiryCleanupState == "completed" &&
      stopped.providerId == "bx-stopped-provisioning" && stopped.nodeBootEpoch == 1 &&
      stoppedSlice.phaseCode == 2 && stoppedSlice.activeComputeEligible == 0 &&
      !(← enrollManagedNode mc stopped.id "old-enrollment" (some 1)).isOk)
      "phase-zero stopped payload normalizes without deletion or credential revival"
    for (providerName, states) in #[("leanci", #["stopped", "failed", "error", "reaped"]),
        ("colab", #["stopped", "failed", "error", "offline"]),
        ("boat", #["error", "archiving"])] do
      for state in states do
        let id := providerName ++ "-" ++ state
        discard <| requireOk (← provisionManagedMachine mc fleet {
          id, sandboxName := s!"orb-managed-{id}", ttlMinutes := 5, deletableAtSec := 1000
        } 1000) "reserve provider-stopped fixture"
        discard <| requireOk (← bindManagedProviderId mc id ("remote-" ++ id) 1) "bind provider-stopped fixture"
        discard <| sql mc "UPDATE managed_machines SET provider=?2 WHERE id=?1;" #[id, providerName]
        discard <| requireOk (← putEnrollmentToken mc id "old-enrollment") "provider-stopped enrollment"
        let stoppedProvider := { provider with
          name := providerName
          isStopped := fun s => states.contains s
          get := fun remoteId => pure (.ok { providerId := remoteId, state })
        }
        let cleaned ← requireOk (← tick mc core fleet (fun _ => pure (.ok stoppedProvider)) 1300)
          "provider-stopped expiry"
        let normalized ← machine mc id
        let some (_, slice) ← getManagedMachine? mc id
          | throw (IO.userError "provider-stopped fixture missing")
        check (normalized.status == "stopped" && normalized.expiryCleanupState == "completed" &&
          slice.phaseCode == 2 && slice.activeComputeEligible == 0 &&
          !(← enrollManagedNode mc id "old-enrollment" (some 1)).isOk &&
          ((cleaned.fieldArr? "pending").getD #[]).isEmpty && (← destroys.get).isEmpty)
          s!"{providerName} {state} releases phase-zero capacity: status={normalized.status} cleanup={normalized.expiryCleanupState} phase={slice.phaseCode} active={slice.activeComputeEligible} result={renderCompact cleaned} destroys={repr (← destroys.get)}"
    let repeated ← requireOk (← tick mc core fleet (fun _ => pure (.ok provider)) 1301) "repeat stopped expiry"
    check (((repeated.fieldArr? "reaped").getD #[]).isEmpty &&
      ((repeated.fieldArr? "pending").getD #[]).isEmpty && (← destroys.get).isEmpty)
      "completed stopped cleanup is not repeated"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

private def expiredResumeTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-resume.db") "open resume"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-resume-core") "open resume core"
  try
    let original ← seed mc "expired-in-place"
    stop mc original 1050
    discard <| sql mc "UPDATE managed_machines SET provider='leanci' WHERE id=?1;" #[original.id]
    discard <| requireOk (← prepareManagedResume mc fleet original.id "resume" "enrollment" 5 5 1100 1200)
      "reserve in-place resume before lost provider response"
    let observed ← IO.mkRef "unavailable"
    let provider : Provider := { OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "leanci" with
      resumeInPlace := true
      get := fun id => do
        let state ← observed.get
        if state == "unavailable" then return .error { code := "unavailable", status := 503 }
        return .ok { providerId := id, state }
      isStopped := fun state => state == "reaped"
      destroy := fun _ => throw (IO.userError "cannot destroy reaped fixture")
    }
    let advance := fun (now : UInt64) => tick mc core fleet (fun _ => pure (.ok provider)) now
    observed.set "reaped"
    discard <| requireOk (← advance 1300) "old lease expires before successor"
    check ((← machine mc original.id).status == "provisioning") "live resume lease stays fenced"
    for state in #["unavailable", "running"] do
      observed.set state
      discard <| requireOk (← advance 1401) "uncertain provider observation"
      check ((← machine mc original.id).status == "provisioning") "uncertain resume remains owned"
    let racing ← seed mc "racing-identity"
    stop mc racing 1050
    discard <| sql mc "UPDATE managed_machines SET provider='leanci' WHERE id=?1;" #[racing.id]
    discard <| requireOk (← prepareManagedResume mc fleet racing.id "racing-resume" "second-enrollment"
      5 5 1100 1200) "reserve second resume"
    let changedProvider := { provider with get := fun id => do
      if id == racing.providerId then
        discard <| requireOk (← bindManagedResumeProvider mc "racing-resume" "different-vm") "racing bind"
        return .ok { providerId := id, state := "reaped" }
      return .ok { providerId := id, state := "running" } }
    discard <| requireOk (← tick mc core fleet (fun _ => pure (.ok changedProvider)) 1401)
      "provider probe races a different binding"
    let changed ← machine mc racing.id
    check (changed.status == "provisioning" && changed.providerId == "different-vm" &&
      changed.expiryCleanupState.isEmpty) "provider observation cannot roll back a different successor"
    observed.set "reaped"
    discard <| requireOk (← advance 1401) "both leases expired and exact VM reaped"
    let ended ← machine mc original.id
    check (ended.status == "stopped" && ended.expiryCleanupState == "completed" &&
      ended.expiryProviderState == "reaped") "expired unbound resume reconciles the reaped in-place VM"
    checkError (← bindManagedResumeProvider mc "resume" original.providerId) "stale_boot_epoch"
      "late acknowledgement cannot resurrect expired resume"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

/-- A `ready` managed VM that goes silent on the relay before its TTL expires is probed
    at its provider; conclusive loss (`reaped`, `deleted`, 404/410) closes the lease early
    and records a completed `managed_expirations` row so `verifiedManagedWorkerLoss` can
    settle in-flight remote jobs without waiting hours for TTL expiry. -/
private def silentProviderLossTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-silent-loss.db") "open silent loss"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-silent-loss-core") "open silent loss core"
  try
    let owner := "owner-silent-loss"
    discard <| requireOk (← execParamQuery core.missionsDb
      "INSERT INTO missions(id,title,status,backend,owner_user_id,created_at,updated_at) VALUES(?1,'Silent Loss','completed','antigravity','alice','t0','t0');"
      #[owner]) "owner mission"
    let reapedVm ← seed mc "silent-reaped" 1000 360 1000 owner
    let liveVm ← seed mc "silent-live" 1000 360 1000 owner
    let errVm ← seed mc "silent-err" 1000 360 1000 owner
    for vm in #[reapedVm, liveVm, errVm] do
      discard <| sql mc "UPDATE managed_machines SET provider='leanci' WHERE id=?1;" #[vm.id]
    let gets ← IO.mkRef (#[] : Array String)
    let provider : Provider := { OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "leanci" with
      get := fun id => do
        gets.modify (·.push id)
        if id == reapedVm.providerId then return .ok { providerId := id, state := "reaped" }
        if id == liveVm.providerId then return .ok { providerId := id, state := "running" }
        return .error { code := "unavailable", status := 503 }
      destroy := fun _ => throw (IO.userError "must not call destroy on already-reaped VM")
    }
    let resolve : Resolver := fun _ => pure (.ok provider)
    -- Before the silent probe threshold (180s), healthy VMs are not probed at the provider.
    let early ← requireOk (← tick mc core fleet resolve 1179) "before silent threshold"
    check ((← gets.get).isEmpty && ((early.fieldArr? "reaped").getD #[]).isEmpty &&
      (← machine mc reapedVm.id).status == "ready")
      "recent pollers are not probed before silentProbeDelaySec"
    -- Once silent >= 180s, only the provider-confirmed reaped VM is closed early.
    let after ← requireOk (← tick mc core fleet resolve 1180) "after silent threshold"
    let afterReaped := (after.fieldArr? "reaped").getD #[]
    let closed ← machine mc reapedVm.id
    let stillLive ← machine mc liveVm.id
    let stillErr ← machine mc errVm.id
    check (afterReaped.size == 1 && closed.status == "destroyed" &&
      closed.expiryCleanupState == "completed" && closed.expiryProviderState == "reaped")
      "provider-reaped silent VM closes early with verified expiration record"
    check (stillLive.status == "ready" && stillLive.expiryCleanupState.isEmpty &&
      stillErr.status == "ready" && stillErr.expiryCleanupState.isEmpty)
      "running and transiently failing silent VMs remain ready"
    let evRows ← requireOk (← execParamQuery core.missionsDb
      "SELECT COUNT(*) FROM mission_events WHERE mission_id=?1 AND payload LIKE '%managed_machine_provider_lost%';"
      #[owner]) "provider lost event count"
    check (evRows.size > 1 && cell evRows[1]! 0 == "1") "owner receives provider_lost event once"
    -- Re-running tick is a no-op for the already closed VM.
    let repeatTick ← requireOk (← tick mc core fleet resolve 1240) "repeat silent tick"
    check (((repeatTick.fieldArr? "reaped").getD #[]).isEmpty) "closed VM is not reaped twice"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

/-- A VM lost or parked before its TTL wakes the coordinator that waits on it, also when the
    worker already ended `interrupted`; an owner with nothing on the VM is not woken. A parked VM
    becomes `stopped`, so it can be resumed, and its disk outlives the TTL. -/
private def silentLossWakesOwnerTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-loss-wake.db") "open loss wake"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-loss-wake-core") "open loss wake core"
  try
    discard <| requireOk (← OrbCore.QueueCont.ensureQueueContSchema core) "loss wake schema"
    let seedOwned (name childStatus : String) : IO ManagedMachine := do
      discard <| requireOk (← execParamQuery core.missionsDb
        ("INSERT INTO missions(id,title,status,backend,owner_user_id,run_generation,created_at,updated_at) " ++
         "VALUES(?1,'Coordinator','awaiting_user','antigravity','alice',2,'t0','t0');") #[s!"owner-{name}"]) "loss owner"
      let vm ← seed mc name 1000 60 1000 s!"owner-{name}"
      discard <| sql mc "UPDATE managed_machines SET provider='leanci' WHERE id=?1;" #[vm.id]
      unless childStatus.isEmpty do
        discard <| requireOk (← execParamQuery core.missionsDb
          ("INSERT INTO missions(id,title,status,backend,owner_user_id,parent_mission_id,tags,run_generation,created_at,updated_at) " ++
           "VALUES(?1,'Worker',?2,'antigravity','alice',?3,?4,1,'t0','t0');")
          #[s!"child-{name}", childStatus, s!"owner-{name}", s!"[\"remote-node:managed-{vm.id}\"]"]) "loss child"
      return vm
    let lost ← seedOwned "wake-lost" "interrupted"
    let parked ← seedOwned "wake-parked" "active"
    let idle ← seedOwned "wake-idle" ""
    let provider : Provider := { OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "leanci" with
      isStopped := fun s => s == "parked" || s == "reaped"
      get := fun id => pure (.ok { providerId := id, error := "preempted_by_ci"
                                   state := if id == parked.providerId then "parked" else "reaped" })
      destroy := fun _ => throw (IO.userError "must not destroy a parked or reaped VM")
    }
    let resolve : Resolver := fun _ => pure (.ok provider)
    let wakes (m : ManagedMachine) : IO (Array (Array String)) := do
      requireOk (← execParamQuery core.missionsDb
        "SELECT reason,prompt FROM mission_continuations WHERE mission_id=?1 AND source='managed-ttl';" #[m.ownerMission]) "loss wakes"
    discard <| requireOk (← tick mc core fleet resolve 1180) "loss wake tick"
    discard <| requireOk (← tick mc core fleet resolve 1240) "loss wake repeat tick"
    let lostWakes ← wakes lost
    check (lostWakes.size == 2 && cell lostWakes[1]! 0 == "managed_machine_provider_lost" &&
      (← machine mc lost.id).status == "destroyed") "a lost VM wakes its owner once, with the worker already interrupted"
    let parkedWakes ← wakes parked
    check (parkedWakes.size == 2 && cell parkedWakes[1]! 0 == "managed_machine_parked" &&
      ((cell parkedWakes[1]! 1).splitOn "temporarily parked by CI preemption").length == 2 &&
      ((cell parkedWakes[1]! 1).splitOn "resume_managed_machine").length == 2)
      "a VM parked by CI wakes its owner once, with the call that resumes it"
    let stopped ← machine mc parked.id
    check (stopped.status == "stopped" && stopped.expiryCleanupState.isEmpty)
      "a parked VM is stopped, not lost, so a resume is admitted"
    check ((← wakes idle).size ≤ 1) "an owner with no work on the lost VM is not woken"
    -- At its TTL the parked disk is retained; `destroy` above throws if it is not.
    discard <| requireOk (← tick mc core fleet resolve 4600) "parked expiry tick"
    let expired ← machine mc parked.id
    check (expired.status == "stopped" && expired.expiryCleanupState == "completed" &&
      expired.expiryProviderState == "parked") "a parked VM keeps its disk past the TTL"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

def dispatchRefusalTests : IO Unit := do
  check (managedDispatchRefusal? "m1" 0 == none && managedDispatchRefusal? "m1" 1 == none)
    "provisioning and ready managed machines accept turns"
  check (managedDispatchRefusal? "m1" 2 == some "managed_machine_stopped:m1" &&
    managedDispatchRefusal? "m1" 3 == some "managed_machine_destroyed:m1")
    "a stopped or provider-deleted machine refuses a turn before the launch intent"

/-- A coordinator mission parked in `awaiting_user` while waiting on a child running on a managed VM
    is woken at the 5-minute TTL warning and again if the VM expires onto a stopped archived disk
    (breaking the deadlock where the child turn stays `active` on the recoverable disk). -/
private def coordinatorWakeupOnTtlTests (root : String) : IO Unit := do
  let mc ← requireOk (← openManagedComputeStore s!"{root}/ttl-coord-wake.db") "open coord wake"
  let core ← requireOk (← openCoreStore s!"{root}/ttl-coord-wake-core") "open coord wake core"
  try
    discard <| requireOk (← OrbCore.QueueCont.ensureQueueContSchema core) "ensure queue cont schema"
    let owner := "coord-owner"
    let child := "coord-child"
    discard <| requireOk (← execParamQuery core.missionsDb
      ("INSERT INTO missions(id,title,status,backend,owner_user_id,run_generation,created_at,updated_at) " ++
       "VALUES(?1,'Coordinator','awaiting_user','antigravity','alice',2,'t0','t0');") #[owner]) "coord owner"
    let vm ← seed mc "coord-vm" 1000 10 1000 owner
    discard <| requireOk (← execParamQuery core.missionsDb
      ("INSERT INTO missions(id,title,status,backend,owner_user_id,parent_mission_id,tags,run_generation,created_at,updated_at) " ++
       "VALUES(?1,'Worker','active','antigravity','alice',?2,?3,1,'t0','t0');")
      #[child, owner, s!"[\"remote-node:managed-{vm.id}\"]"]) "coord child"
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let provider : Provider := { template with
      isStopped := fun state => state == "archived" || state == "stopped"
      get := fun id => pure (.ok { providerId := id, state := "archived" })
    }
    let resolve : Resolver := fun _ => pure (.ok provider)
    -- Actively polling guest stays live up to the 5-minute warning at 1300 before expiring onto its archived disk at 1600.
    discard <| requireOk (← recordAuthenticatedManagedPoll mc vm.id 1 1290) "poll coord-vm before warning"
    -- `vm` lives 1000..1600; 5-minute warning at 1300 wakes `coord-owner`.
    discard <| requireOk (← tick mc core fleet resolve 1300) "coord 5m warning tick"
    let warnCont ← requireOk (← execParamQuery core.missionsDb
      "SELECT reason,due_epoch,phase FROM mission_continuations WHERE mission_id=?1 AND source='managed-ttl';" #[owner]) "warn cont"
    check (warnCont.size == 2 && cell warnCont[1]! 0 == "managed_machine_expiring" &&
      cell warnCont[1]! 1 == "1301" && cell warnCont[1]! 2 == "1")
      "coordinating owner receives immediate wakeup at 5-minute TTL warning"
    -- Simulate the warning wakeup having fired and completed at generation 3.
    discard <| requireOk (← execParamQuery core.missionsDb
      "UPDATE mission_continuations SET phase=4 WHERE mission_id=?1;" #[owner]) "consume warn cont"
    discard <| requireOk (← execParamQuery core.missionsDb
      "UPDATE missions SET run_generation=3, status='awaiting_user' WHERE id=?1;" #[owner]) "advance owner gen"
    -- At 1600 the Boat VM expires onto a retained archived disk (`stopped`), waking `coord-owner` to resume/harvest.
    discard <| requireOk (← tick mc core fleet resolve 1600) "coord archived expiry tick"
    let expCont ← requireOk (← execParamQuery core.missionsDb
      "SELECT reason,due_epoch,phase FROM mission_continuations WHERE mission_id=?1 AND source='managed-ttl' AND phase=1;" #[owner]) "exp cont"
    check (expCont.size == 2 && cell expCont[1]! 0 == "managed_machine_expired_stopped" &&
      cell expCont[1]! 1 == "1601" && (← machine mc vm.id).status == "stopped")
      "coordinating owner receives immediate wakeup when expired VM retains stopped archived disk"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

def run (root : String) : IO Unit := do
  dispatchRefusalTests
  coordinatorWakeupOnTtlTests root
  silentProviderLossTests root
  silentLossWakesOwnerTests root
  expiredResumeTests root
  provisioningArchiveTests root
  warningTests root
  extensionTests root
  fencingTests root
  reaperTests root
  deadlineTests root

end OrbCore.ManagedTtlTests
