import OrbBin.Json
import Orb.Kernel

/-!
  Node liveness and capacity as evidence, not assumption.

  A managed node is online only while an authenticated relay poll is recent. The
  poll time Core persisted counts as well as the in-memory relay hub, so a Core
  restart neither marks every machine offline nor, as before, every `ready`
  machine online with the current time as its last contact.

  A static node that misses a heartbeat stays online for the same window after its last
  answer: one slow reply says nothing about the machine (`docs/specs/machine-liveness.md`).

  A static node that does not answer its heartbeat keeps what its last successful
  heartbeat reported (when it was seen, how many CPUs, how much memory and disk),
  marked as cached, instead of losing its capacity and history.
-/

namespace OrbCore.NodeLiveness

open OrbBin.Json

/-- A relay poll older than this no longer proves the node is reachable. -/
def pollWindowSecs : UInt64 := 90

/-- The most recent authenticated contact, from the relay hub or the persisted poll. -/
def lastSeen (hubSeen? : Option UInt64) (persistedPollSec : UInt64) : Option UInt64 :=
  let persisted? := if persistedPollSec == 0 then none else some persistedPollSec
  match hubSeen?, persisted? with
  | some a, some b => some (max a b)
  | some a, none => some a
  | none, b => b

def relayConnected (seen? : Option UInt64) (now : UInt64) : Bool :=
  match seen? with
  | some s => now ≤ s + pollWindowSecs
  | none => false

/-- Status shown for a managed machine. `ready` in the database is a claim; only a
    recent poll makes it `online`. -/
def managedStatus (machineStatus : String) (seen? : Option UInt64) (now : UInt64) : String :=
  if machineStatus == "ready" then (if relayConnected seen? now then "online" else "offline")
  else if machineStatus == "provisioning" then "provisioning"
  else "offline"

/-- What the node says about its role. The roster only guesses it, so the last answer always wins. -/
def roleKeys : Array String := #["labels", "admin_only", "core_colocated"]

/-- What a successful heartbeat tells us that stays true while the node is away. -/
def cachedKeys : Array String :=
  #["last_seen", "cpu_total", "mem_total_bytes", "disk_total_bytes", "capacity_total", "version",
    "feature_level"] ++ roleKeys

private def fieldsOf (value : JVal) : Array (String × JVal) :=
  match value with
  | .obj fields => fields
  | _ => #[]

private def isOnline (item : JVal) : Bool := item.fieldStr? "status" == some "online"

/-- REST and MCP both treat null or omission as the default. Supplied estimates
    must be whole GiB in range. Reject invalid syntax before any narrowing. -/
def estimateGiB? (args : JVal) (upper : UInt64) : Option UInt64 := do
  match args.fieldOrNull "estimated_disk_gib" with
  | .null => return 0
  | value =>
    let gib ← value.asNat?
    guard (0 < gib && gib ≤ upper.toNat)
    return gib.toUInt64

/-- New jobs reserve a small baseline unless the caller supplies a peak estimate.
    This hint is advisory. The serialized node dispatcher checks the live ledger. -/
def missionDiskGiB (requested : UInt64) : UInt64 :=
  if requested == 0 then 2 else requested

def diskAdmission? (item : JVal) (requestedGiB : UInt64) : Option UInt64 := do
  let free ← item.fieldUInt64? "disk_available_bytes"
  let reserved := (item.fieldUInt64? "disk_reserved_bytes").getD 0
  let floorBytes := (item.fieldUInt64? "min_free_disk_bytes").getD 0
  -- Keep 20 GiB on builders. The same reserve would consume over half a
  -- small volume. The worker's explicit minimum always remains binding.
  let total := (item.fieldUInt64? "disk_total_bytes").getD 0
  let coreFloor := if total > 0 && total >= free then min 21474836480 (total / 8) else 21474836480
  let pinned := (item.fieldBool? "disk_pressure_pinned").getD false
  let bytes := reserved.toNat + (missionDiskGiB requestedGiB).toNat * 1073741824
  return Orb.Kernel.nodeDiskAdmissionStep free (min 0xffffffffffffffff bytes).toUInt64
    floorBytes coreFloor 21474836480 (if pinned then 1 else 0)

/-- Forecasts expire even when the last fleet view stayed open. They never
    replace observed capacity in offline rows. -/
def cachedDiskAdmission? (entry : JVal) (now requestedGiB : UInt64)
    (acceptedGiB : Nat := 0) (submittingGiB : Nat := 0) : Option UInt64 := do
  let sample ← entry.field? "disk_sample"
  let observed ← sample.fieldUInt64? "observed"
  guard (observed ≤ now && now - observed ≤ pollWindowSecs)
  -- The worker and Core normally observe the same accepted jobs. Count
  -- their larger commitment once, plus work in flight to the worker.
  let workerBytes := ((sample.fieldUInt64? "disk_reserved_bytes").getD 0).toNat
  let committed := max workerBytes (acceptedGiB * 1073741824) + submittingGiB * 1073741824
  let current := sample.setField "disk_reserved_bytes" (JVal.nat (min 0xffffffffffffffff committed))
  diskAdmission? current requestedGiB

/-- Fold this round's probes into the cache: an online node replaces its entry, a
    silent one keeps it, and a node no longer configured is dropped. -/
def updateCache (previous : JVal) (items : Array JVal) (observed : UInt64 := 0) : JVal :=
  .obj (items.filterMap fun item => do
    let id ← item.fieldStr? "id"
    if isOnline item then
      let capacity := cachedKeys.filterMap fun key =>
        match item.field? key with
        | some .null | none => none
        | some value => some (key, value)
      let capacity := match item.field? "coding_identity" with
        | some (.obj fields) => capacity.push ("coding_identity", .obj fields)
        | _ => capacity
      let answered := (item.fieldUInt64? "answered").getD observed
      -- A slow sweep must not put an older answer, or any part of it, over a newer one.
      if let some newer := (previous.field? id).filter fun entry => (entry.fieldUInt64? "answered").any (· > answered) then
        return (id, newer)
      let capacity := if answered == 0 then capacity else capacity.push ("answered", JVal.uint64 answered)
      if answered == 0 || (item.fieldUInt64? "disk_available_bytes").isNone then
        some (id, .obj capacity)
      else
        let sample := JVal.obj #[("observed", JVal.uint64 answered),
          ("disk_total_bytes", item.fieldOrNull "disk_total_bytes"),
          ("disk_available_bytes", item.fieldOrNull "disk_available_bytes"),
          ("disk_reserved_bytes", item.fieldOrNull "disk_reserved_bytes"),
          ("min_free_disk_bytes", item.fieldOrNull "min_free_disk_bytes"),
          ("disk_pressure_pinned", item.fieldOrNull "disk_pressure_pinned")]
        some (id, .obj (capacity.push ("disk_sample", sample)))
    else
      (previous.field? id).map fun entry => (id, entry.removeField "coding_identity"))

/-- The node answered a heartbeat within the liveness window. -/
def answeredRecently (entry : JVal) (now : UInt64) : Bool :=
  relayConnected (entry.fieldUInt64? "answered") now

/-- A node that did not answer shows its last known contact and size. Live fields
    (free memory, free slots, running jobs) stay unknown. It counts as offline only once
    its last answer is older than the liveness window. Until it answers again the apps do not
    pick it by themselves (`disk_auto_admissible`): it may just have died. -/
def applyCache (cache : JVal) (item : JVal) (now : UInt64 := 0) : JVal :=
  if isOnline item then item else
  let item :=
    if now != 0 && item.fieldStr? "status" == some "offline" &&
        ((item.fieldStr? "id").bind (cache.field? ·)).any (answeredRecently · now) then
      (item.setField "status" (.str "online")).setField "disk_auto_admissible" (.bool false)
    else item
  match item.fieldStr? "id" with
  | none => item
  | some id =>
    let entry := (fieldsOf ((cache.field? id).getD .null)).filter fun pair => cachedKeys.contains pair.1
    if entry.isEmpty then item else
    let known (key : String) : Option JVal := (entry.find? (·.1 == key)).map (·.2)
    let filled := (fieldsOf item).map fun (key, value) =>
      if roleKeys.contains key || (cachedKeys.contains key && value == JVal.null) then (key, (known key).getD value) else (key, value)
    let missing := entry.filter fun (key, _) => !filled.any (·.1 == key)
    .obj (filled ++ missing ++ #[("capacity_cached", .bool true)])

end OrbCore.NodeLiveness
