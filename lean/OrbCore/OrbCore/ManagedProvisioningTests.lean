import OrbCore.ManagedProviderColab
import OrbCore.ManagedProvisioning
import OrbCore.ManagedSpawnActions

namespace OrbCore.ManagedProvisioningTests

open OrbCore.Managed OrbCore.ManagedProvider OrbCore.ManagedProvisioning OrbCore.Store OrbBin.Json

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"managed provisioning: {label}")

/-- lean.ci's queue, in virtual time: a spawn lean.ci accepts as `queued` waits for
    capacity within `CapacityWait`. A big size waits past the readiness deadline and
    boots; one that never gets room is cancelled at its maximum wait; a size Boat can
    match is cancelled after the short threshold so the caller can rent from Boat; and
    a cancelled queued VM never boots or receives anything. -/
def runQueueWaits (root : String) : IO Unit := do
  let .ok mc ← openManagedComputeStore s!"{root}/queue-waits.db"
    | throw (IO.userError "queue store open failed")
  try
    let clock ← IO.mkRef (0 : UInt64)
    let runtime : Runtime := {
      nowEpoch := do return 1000 + (← clock.get) / 1000
      monotonicMs := clock.get
      sleepMs := fun ms => clock.modify (· + ms.toUInt64)
    }
    -- The mock lean.ci: a VM stays `queued` until `bootAtMs`; DELETE cancels it for
    -- good, as lean.ci's `finalize_vm` drops it from `pending_spawns`.
    let bootAtMs ← IO.mkRef (none : Option UInt64)
    let deleted ← IO.mkRef (#[] : Array String)
    let created ← IO.mkRef (0 : Nat)
    let requests ← IO.mkRef (#[] : Array Request)
    let seenWaits ← IO.mkRef (#[] : Array ManagedQueueWait)
    let vmId (n : Nat) : String := s!"aaaaaaaa-0000-4000-8000-{String.ofList (List.replicate (12 - (toString n).length) '0')}{n}"
    let statusOf (id : String) : IO String := do
      if (← deleted.get).contains id then return "deleted"
      match ← bootAtMs.get with
      | some at_ => if (← clock.get) ≥ at_ then return "running" else return "queued"
      | none => return "queued"
    let transport : Transport := fun req => do
      requests.modify (·.push req)
      if req.method == "POST" && req.path == "/vms" then
        created.modify (· + 1)
        let id := vmId (← created.get)
        return .ok (202, .obj #[("vm", .obj #[("id", .str id), ("name", .str ((req.body.getD .null).fieldStr? "name" |>.getD "")),
          ("status", .str "queued"), ("queue", .obj #[("position", .nat 1), ("ahead", .nat 0), ("eta_secs", .nat 300)])])])
      let id := ((req.path.splitOn "/").toArray[2]?).getD ""
      if req.method == "GET" && req.path == "/vms/" ++ id then
        let status ← statusOf id
        if status == "queued" then seenWaits.set (← managedQueueWaits.get)
        return .ok (200, .obj #[("vm", .obj #[("id", .str id), ("status", .str status),
          ("queue", if status == "queued" then .obj #[("position", .nat 1), ("ahead", .nat 0), ("eta_secs", .nat 300),
            ("eta_basis", .str "mock")] else .null)])])
      if req.method == "DELETE" && req.path == "/vms/" ++ id then
        deleted.modify (·.push id)
        return .ok (200, .obj #[])
      if (← statusOf id) != "running" then return .ok (409, .null)
      if req.method == "PUT" && req.path == "/vms/" ++ id ++ "/files" then return .ok (200, .obj #[])
      if req.method == "POST" && req.path == "/vms/" ++ id ++ "/exec" then
        let script := (((req.body.getD .null).fieldArr? "command").bind (·[2]?)).bind JVal.asStr? |>.getD ""
        if (script.splitOn "sudo bash").length > 1 then
          let .ok rows ← execParamQuery mc.db
              "SELECT m.id,t.enroll_token,t.node_boot_epoch FROM managed_machines m JOIN managed_node_tokens t ON t.machine_id=m.id WHERE m.provider_id=?1;" #[id]
            | return .error { code := "mock_enrollment_missing" }
          if rows.size < 2 then return .error { code := "mock_enrollment_missing" }
          let mid := cell rows[1]! 0
          let boot := cellU64 rows[1]! 2
          let .ok (_, token) ← enrollManagedNode mc mid (cell rows[1]! 1) (some boot)
            | return .error { code := "mock_enrollment_failed" }
          let .ok booted ← authenticateNodeToken mc mid token (some boot)
            | return .error { code := "mock_authentication_failed" }
          let .ok _ ← recordAuthenticatedManagedPoll mc mid booted (← runtime.nowEpoch)
            | return .error { code := "mock_poll_failed" }
        return .ok (200, .obj #[("ok", .bool true), ("exit_code", .nat 0)])
      return .ok (404, .null)
    let leanciProvider := leanci transport (← IO.mkRef #[]) (do return (← clock.get).toNat)
    -- Capacity is busy but the pool can boot the size: lean.ci queues it.
    let provider : Provider := { leanciProvider with
      availability := fun _ => pure (.ok { status := .degraded, reason := "waits_for_capacity" }) }
    let fleet : ManagedFleetState := { enabled := true, boatEnabled := true }
    let cfg : BootstrapConfig := { coreUrl := "https://core.example", script := "#!/bin/bash\nexit 0\n" }
    let machineFor (id size : String) : ManagedMachine := {
      id := id, sandboxName := s!"orb-managed-{id}", provider := "leanci", size := size, ttlMinutes := 120,
      spentCents := 1, nodeBootEpoch := 1, deletableAtSec := 1000 }
    let specFor (m : ManagedMachine) : SpawnSpec := {
      name := m.sandboxName, size := m.size, ttlSeconds := m.ttlMinutes * 60, idempotencyKey := s!"key-{m.id}" }
    let callsTo (id : String) : IO (Array Request) := do
      return (← requests.get).filter (fun r => r.path.startsWith ("/vms/" ++ id ++ "/"))

    -- The wait policy: a big size only waits; a size Boat can match waits briefly
    -- when the request may move to Boat; never more than half the lease.
    let bigSpec := specFor (machineFor "policy" "xlarge")
    let smallSpec := specFor (machineFor "policy" "large")
    let bigWait ← capacityWaitOf (.obj #[]) bigSpec true
    let smallWait ← capacityWaitOf (.obj #[]) smallSpec true
    let namedWait ← capacityWaitOf (.obj #[]) smallSpec false
    let askedWait ← capacityWaitOf (.obj #[("max_wait_minutes", .nat 10)]) bigSpec false
    let shortLease ← capacityWaitOf (.obj #[]) { bigSpec with ttlSeconds := 1800 } false
    check (bigWait == ({ maxWaitSecs := 1800 } : CapacityWait) &&
      smallWait == ({ maxWaitSecs := 1800, fallbackAfterSecs? := some 180 } : CapacityWait) &&
      namedWait == ({ maxWaitSecs := 1800 } : CapacityWait) && askedWait.maxWaitSecs == 600 && shortLease.maxWaitSecs == 900)
      "wait policy: 30 min by default, 3 min before Boat for sizes it matches, bounded by half the lease"

    -- 1. A big size waits 20 minutes in lean.ci's queue, far past the 480 s readiness
    --    deadline, then boots and enrols; the list showed it waiting meanwhile.
    clock.set 0
    bootAtMs.set (some (20 * 60 * 1000))
    let big := machineFor "queue-big" "xlarge"
    let .ok waited ← spawnManagedWorker mc fleet big provider (specFor big) cfg runtime none bigWait
      | throw (IO.userError "a queued big size must boot once lean.ci has room")
    let shown ← seenWaits.get
    check (waited.machine.status == "ready" && waited.machine.lastPollSec > 0 && (← clock.get) ≥ 20 * 60 * 1000 &&
      shown.any (fun w => w.machineId == big.id && w.maxWaitSecs == 1800 && w.fallbackAfterSecs?.isNone &&
        w.position? == some 1 && w.etaSecs? == some 300 && w.queuedSinceSec == 1000) &&
      (← managedQueueWaits.get).isEmpty && (← deleted.get).isEmpty)
      "a big size waits in lean.ci's queue past the readiness deadline, then boots; its wait was visible"
    let listed ← annotateManagedQueueWaits (.obj #[("machines", .arr #[.obj #[("id", .str "other")]])])
    noteManagedQueueWait { machineId := "other", queuedSinceSec := 1000, waitedSecs := 90, maxWaitSecs := 1800 }
    let listedWaiting ← annotateManagedQueueWaits (.obj #[("machines", .arr #[.obj #[("id", .str "other")]])])
    clearManagedQueueWait "other"
    let queueOf (doc : JVal) := ((doc.fieldArr? "machines").bind (·[0]?)).bind (·.field? "queue")
    check ((queueOf listed).isNone &&
      ((queueOf listedWaiting).bind (·.fieldStr? "state")) == some "waiting_for_capacity" &&
      ((queueOf listedWaiting).bind (·.fieldNat? "waited_secs")) == some 90 &&
      ((queueOf listedWaiting).bind (·.field? "eta_secs")) == some .null)
      "the machine list shows a waiting machine's queue, with a null ETA when lean.ci gives none"

    -- 2. A big size that never gets room is cancelled at its maximum wait.
    clock.set 0
    bootAtMs.set none
    let stuck := machineFor "queue-timeout" "xlarge"
    let timedOut ← spawnManagedWorker mc fleet stuck provider (specFor stuck) cfg runtime none bigWait
    let stuckId := vmId (← created.get)
    check (match timedOut with | .error e => e == "provider_capacity_timeout" | .ok _ => false)
      "a big size still queued at its maximum wait fails with provider_capacity_timeout"
    let some (stuckRow, _) ← getManagedMachine? mc stuck.id | throw (IO.userError "timed-out row missing")
    check ((← clock.get) ≥ 1800 * 1000 && (← clock.get) < 1800 * 1000 + 10000 &&
      (← deleted.get).contains stuckId && stuckRow.status == "destroyed" && (← managedQueueWaits.get).isEmpty)
      "the timed-out VM is cancelled at lean.ci and its reservation closed"

    -- 3. A size Boat can match, when the request may move to Boat, is cancelled after
    --    the short threshold; the caller then rents from Boat (`provider_wait_exceeded`).
    clock.set 0
    let small := machineFor "queue-small" "large"
    let exceeded ← spawnManagedWorker mc fleet small provider (specFor small) cfg runtime none smallWait
    let smallId := vmId (← created.get)
    check (match exceeded with | .error e => e == "provider_wait_exceeded" | .ok _ => false)
      "a size Boat can match gives up on lean.ci's queue after the threshold"
    check ((← clock.get) ≥ 180 * 1000 && (← clock.get) < 190 * 1000 && (← deleted.get).contains smallId)
      "it is cancelled at lean.ci about 3 minutes in"
    check (Id.run (chooseManagedProviderAfterRefusal none false { provider := "leanci" } "provider_wait_exceeded"
        (fun _ => pure none) (some "large")) ==
      some { provider := "boat", fallbackFrom := "leanci", fallbackReason := "provider_wait_exceeded", size? := some "xlarge" })
      "the fallback rents Boat's closest size and records provider_wait_exceeded"

    -- 4. A cancelled queued VM never boots: capacity frees up after the cancellation,
    --    yet lean.ci reports it deleted and Orb never sent it a file or a command.
    bootAtMs.set (some 0)
    let .ok after ← provider.get stuckId | throw (IO.userError "cancelled VM lookup failed")
    let .ok afterSmall ← provider.get smallId | throw (IO.userError "cancelled VM lookup failed")
    check (after.state == "deleted" && afterSmall.state == "deleted" && provider.isStopped after.state &&
      (← callsTo stuckId).isEmpty && (← callsTo smallId).isEmpty)
      "a cancelled queued VM never boots and never receives the enrolment"
  finally
    closeManagedComputeStore mc

/-- A notebook can disappear or deny lookup before its worker becomes usable.
    Only the final refusal ends the wait, even if a URL appeared earlier. -/
private def runColabLookupFailures (mc : ManagedComputeStore) : IO Unit := do
  let machine : ManagedMachine := {
    id := "test-colab", provider := "colab", providerId := "rt~a@example.com",
    sandboxName := "orb-managed-test-colab", size := "t4", status := "provisioning" }
  let cfg : BootstrapConfig := { coreUrl := "https://core.example", script := "exit 0" }
  for status in #[401, 403, 404] do
    let clock ← IO.mkRef (0 : UInt64)
    let runtime : Runtime := {
      nowEpoch := pure 1000, monotonicMs := clock.get
      sleepMs := fun ms => clock.modify (· + ms.toUInt64) }
    let api : Transport := fun req => do
      check (req.method == "GET" && req.path == "/notebooks/rt~a%40example.com") "lookup only"
      match ← clock.get with
      | 0 => return .ok (502, .null)
      | 1000 => return .ok (200, .obj #[("id", .str machine.providerId),
          ("worker_url", .str "https://worker.invalid"), ("worker_token", .null)])
      | _ => return .ok (status, .obj #[("error", .str "private pool detail")])
    let worker : String → String → Transport := fun _ _ _ => throw (IO.userError "unexpected worker call")
    let provider := colab api worker (← IO.mkRef none) (pure 0) runtime.sleepMs
    let .error reason ← bootstrapAndWait mc provider machine cfg runtime 0
      | throw (IO.userError "refused notebook lookup succeeded")
    check (reason == "provider_bootstrap_unavailable" && (← clock.get) == 2000)
      "retry incomplete details and stop immediately on refused lookup with a safe error"

/-- Virtual-time full provisioning replay, including token exchange and a first
    authenticated poll. The mock guest never executes scripts or opens a socket. -/
def run (root : String) : IO Unit := do
  runQueueWaits root
  -- A managed VM's node shares one job-memory budget (80 % of RAM), not a per-slot split.
  let env := enrollmentEnv { id := "mm-env", sandboxName := "orb-managed-mm-env" } "https://core.example" "tok"
  check ((env.splitOn "\n").contains "SANDBOXED_NODE_JOB_MEMORY_POOL=\"shared\"" &&
    (env.splitOn "\n").contains "SANDBOXED_NODE_ID=\"managed-mm-env\"")
    "enrollment env asks the node for a shared job-memory pool"
  let .ok mc ← openManagedComputeStore s!"{root}/provisioning.db"
    | throw (IO.userError "provisioning store open failed")
  try
    runColabLookupFailures mc
    let clock ← IO.mkRef (0 : UInt64)
    let requests ← IO.mkRef (#[] : Array Request)
    let shouldPoll ← IO.mkRef true
    let createStatus ← IO.mkRef (201 : Nat)
    let currentId ← IO.mkRef "core-id-1"
    let providerIdOverride ← IO.mkRef (none : Option String)
    let runtime : Runtime := {
      nowEpoch := do return 1000 + (← clock.get) / 1000
      monotonicMs := clock.get
      sleepMs := fun ms => clock.modify (· + ms.toUInt64)
    }
    let transport : Transport := fun req => do
      requests.modify (·.push req)
      let providerId := (← providerIdOverride.get).getD ("provider-" ++ (← currentId.get))
      let providerPath := "/sandboxes/" ++ providerId
      if req.method == "POST" && (req.path == "/sandboxes" || req.path.endsWith "/fork") then
        return .ok (← createStatus.get, .obj #[("sandbox", .obj #[("id", .str providerId), ("state", .str "idle")])])
      if req.method == "GET" && req.path == providerPath then
        return .ok (200, .obj #[("id", .str providerId), ("state", .str "idle")])
      if req.method == "POST" && req.path == providerPath ++ "/commands" then
        let cmd := ((req.body.getD .null).fieldStr? "command").getD ""
        if (cmd.splitOn "sudo bash").length > 1 && (← shouldPoll.get) then
          let mid ← currentId.get
          let .ok rows ← execParamQuery mc.db "SELECT enroll_token,node_boot_epoch FROM managed_node_tokens WHERE machine_id=?1;" #[mid]
            | return .error { code := "mock_missing_enrollment" }
          let token := if rows.size > 1 then cell rows[1]! 0 else ""
          let expected := if rows.size > 1 then cellU64 rows[1]! 1 else 0
          let .ok (_, nodeToken) ← enrollManagedNode mc mid token (some expected)
            | return .error { code := "mock_enrollment_failed" }
          let .ok boot ← authenticateNodeToken mc mid nodeToken (some expected)
            | return .error { code := "mock_authentication_failed" }
          let .ok _ ← recordAuthenticatedManagedPoll mc mid boot (← runtime.nowEpoch)
            | return .error { code := "mock_poll_failed" }
        return .ok (200, .obj #[("exitCode", .nat 0)])
      if req.method == "PUT" && req.path == providerPath ++ "/files" then return .ok (200, .null)
      if req.method == "DELETE" && req.path == providerPath then return .ok (204, .null)
      return .error { code := "mock_unexpected_request" }
    let provider := boat transport runtime.sleepMs
    let fleet : ManagedFleetState := { enabled := true, boatEnabled := true }
    let baseMachine : ManagedMachine := {
      id := "core-id-1", sandboxName := "orb-managed-test-1", provider := "boat",
      size := "small", ttlMinutes := 5, spentCents := 1, nodeBootEpoch := 1,
      deletableAtSec := 1000
    }
    let baseSpec : SpawnSpec := {
      name := baseMachine.sandboxName, size := "small", ttlSeconds := 300,
      idempotencyKey := "request-1", fromSnapshot := "warm-snapshot"
    }
    let cfg : BootstrapConfig := { coreUrl := "https://core.example", script := "#!/bin/bash\nexit 0\n" }
    let .ok spawned ← spawnManagedWorker mc fleet baseMachine provider baseSpec cfg runtime
      | throw (IO.userError "mock provisioning failed")
    let ready := spawned.machine
    check spawned.created "initial request reports a newly created reservation"
    check (ready.id == "core-id-1" && ready.providerId == "provider-core-id-1" &&
      ready.status == "ready" && ready.lastPollSec == 1000) "readiness comes from authenticated guest poll"
    let .ok replayed ← spawnManagedWorker mc fleet { baseMachine with id := "retry-generated-id" }
        provider baseSpec cfg runtime
      | throw (IO.userError "idempotent replay failed")
    check (replayed.machine.id == ready.id && !replayed.created && (← requests.get).size == 6) "retry reuses durable reservation without provider I/O"
    let conflict ← spawnManagedWorker mc fleet baseMachine provider
      { baseSpec with fromSnapshot := "different-snapshot" } cfg runtime
    check (!conflict.isOk && (← requests.get).size == 6) "retry key cannot change snapshot"
    let sent ← requests.get
    check (sent.size == 6 && (sent[0]!.body.getD .null).fieldStr? "from" == some "warm-snapshot") "spawn snapshot then bootstrap"
    let delivered := (sent[3]!.body.getD .null).fieldStr? "content" |>.getD ""
    check ((delivered.splitOn "SANDBOXED_NODE_MANAGED_ID=\"core-id-1\"").length == 2 &&
      (delivered.splitOn "SANDBOXED_NODE_ENROLL_TOKEN=").length == 2) "enrollment delivered as file"
    let commands := sent.filter (fun r => r.path.endsWith "/commands")
    for request in commands do
      let cmd := ((request.body.getD .null).fieldStr? "command").getD ""
      check ((cmd.splitOn "SANDBOXED_NODE_ENROLL_TOKEN").length == 1) "enrollment token is not in command argv"

    -- Provider-backed resume preserves the public ID, uses Boat fork, and
    -- replays without another provider request. A failed successor never deletes
    -- the retained source.
    let .ok _ ← applyVmLifecycle mc ready.id {
      opCode := Orb.ManagedNode.VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
      presentedBootEpoch := 1, nowEpoch := 1000
    } | throw (IO.userError "resume source stop failed")
    providerIdOverride.set (some "resumed-provider-one")
    let .ok resumed ← resumeManagedWorker mc fleet ready.id "provider-resume-one" 5 provider cfg runtime
      | throw (IO.userError "provider resume failed")
    check (resumed.id == ready.id && resumed.providerId == "resumed-provider-one" && resumed.nodeBootEpoch == 2 &&
      resumed.status == "ready") "provider-backed resume commits the successor poll"
    check ((← requests.get).any (fun r => r.method == "POST" && r.path == "/sandboxes/provider-core-id-1/fork")) "resume calls provider fork, never start"
    let beforeResumeReplay := (← requests.get).size
    let .ok resumedReplay ← resumeManagedWorker mc fleet ready.id "provider-resume-one" 5 provider cfg runtime
      | throw (IO.userError "resume replay failed")
    check (resumedReplay.providerId == resumed.providerId && (← requests.get).size == beforeResumeReplay) "resume retry performs no duplicate I/O"
    let .ok _ ← applyVmLifecycle mc ready.id {
      opCode := Orb.ManagedNode.VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
      presentedBootEpoch := 2, nowEpoch := 1000
    } | throw (IO.userError "second resume source stop failed")
    providerIdOverride.set (some "failed-resume-child")
    shouldPoll.set false
    clock.set 0
    check (!(← resumeManagedWorker mc fleet ready.id "provider-resume-timeout" 5 provider cfg runtime).isOk) "resume timeout propagated"
    let some (retained, retainedSlice) ← getManagedMachine? mc ready.id
      | throw (IO.userError "retained source missing")
    check (retained.providerId == "resumed-provider-one" && retained.status == "stopped" && retainedSlice.nodeBootEpoch == 2 &&
      (← requests.get).back!.path == "/sandboxes/failed-resume-child") "resume timeout deletes only the new guest and retains the source"
    providerIdOverride.set none

    -- Timeout runs 360 seconds of virtual time, destroys at provider, then
    -- closes the reservation through the same verified lifecycle reducer.
    clock.set 0
    requests.set #[]
    shouldPoll.set false
    currentId.set "core-id-timeout"
    let timed := { baseMachine with id := "core-id-timeout", sandboxName := "orb-managed-timeout" }
    let result ← spawnManagedWorker mc fleet timed provider { baseSpec with name := timed.sandboxName, idempotencyKey := "timeout" } cfg runtime
    check (!result.isOk && (← clock.get) == 360000) "bounded bootstrap deadline"
    let some (failed, failedSlice) ← getManagedMachine? mc timed.id
      | throw (IO.userError "timeout reservation disappeared")
    check (failed.status == "destroyed" && failedSlice.activeComputeEligible == 0 &&
      (← requests.get).back!.method == "DELETE") "timeout destroys provider and closes local lifecycle"
    let .ok failedTokens ← execParamQuery mc.db "SELECT node_token FROM managed_node_tokens WHERE machine_id=?1;" #[timed.id]
      | throw (IO.userError "token query failed")
    check (failedTokens.size > 1 && cell failedTokens[1]! 0 == "") "timed out guest did not acquire node credential"

    requests.set #[]
    let rejected ← spawnManagedWorker mc { fleet with maxConcurrent := 0 }
      { baseMachine with id := "reject-before-io" } provider { baseSpec with idempotencyKey := "admission-reject" } cfg runtime
    check (!rejected.isOk && (← requests.get).isEmpty) "admission precedes provider I/O"
    let invalidCfg ← spawnManagedWorker mc fleet { baseMachine with id := "bad-config" }
      provider baseSpec { cfg with coreUrl := "http://core.example" } runtime
    check (!invalidCfg.isOk && (← requests.get).isEmpty) "invalid bootstrap config rents nothing"

    clock.set 0
    createStatus.set 403
    currentId.set "provider-refused"
    let refused := { baseMachine with id := "provider-refused" }
    let refusal ← spawnManagedWorker mc fleet refused provider { baseSpec with idempotencyKey := "refusal" } cfg runtime
    check (match refusal with | .error e => !ManagedSpawnActions.uncertain e | .ok _ => false)
      "a definitive provider refusal is a clean failure, not a row to reconcile"
    let some (refusedRow, _) ← getManagedMachine? mc refused.id
      | throw (IO.userError "refused reservation missing")
    check (refusedRow.status == "destroyed" && refusedRow.providerId.isEmpty) "provider refusal cannot manufacture ready machine"
    createStatus.set 503
    let uncertain := { baseMachine with id := "provider-uncertain" }
    let uncertainResult ← spawnManagedWorker mc fleet uncertain provider { baseSpec with idempotencyKey := "uncertain" } cfg runtime
    check (match uncertainResult with | .error e => ManagedSpawnActions.uncertain e | .ok _ => false) "uncertain provider outcome preserved"
    let some (uncertainRow, _) ← getManagedMachine? mc uncertain.id
      | throw (IO.userError "uncertain reservation missing")
    check (uncertainRow.status == "provisioning" && uncertainRow.providerId.isEmpty) "uncertain reservation retained for reconciliation"

    -- Neither caller-supplied estimates nor a stale daily-spend snapshot can
    -- bypass a cap: the second lease is checked against durable reservations.
    createStatus.set 201
    shouldPoll.set true
    clock.set 0
    currentId.set "user-capped-first"
    let capped := { baseMachine with id := "user-capped-first", ownerUserId := "capped-user", spentCents := 0 }
    let budget : ManagedUserAdmission := { capCents := 1, inferenceCents := 0, computeCents := 0 }
    let .ok cappedResult ← spawnManagedWorker mc fleet capped provider
        { baseSpec with idempotencyKey := "user-first" } cfg runtime (some budget)
      | throw (IO.userError "first capped reservation failed")
    check (cappedResult.machine.spentCents == 1) "caller estimate cannot lower the provider quote"
    let beforeCapReject := (← requests.get).size
    check (!(← spawnManagedWorker mc fleet { capped with id := "user-capped-second" } provider
      { baseSpec with idempotencyKey := "user-second" } cfg runtime (some budget)).isOk &&
      (← requests.get).size == beforeCapReject) "pending reservations enforce user cap before I/O"

    let .ok admissionStore ← openManagedComputeStore s!"{root}/stale-admission.db"
      | throw (IO.userError "admission fixture open failed")
    try
      let staleFleet := { fleet with maxConcurrent := 1 }
      let .ok _ ← provisionManagedMachine admissionStore staleFleet baseMachine 1000
        | throw (IO.userError "first reservation admission failed")
      check (!(← provisionManagedMachine admissionStore staleFleet
        { baseMachine with id := "second-stale-reservation" } 1000).isOk) "transaction rejects stale concurrency snapshot"
    finally
      closeManagedComputeStore admissionStore

    -- Provisioning script contract for bare provider guests (lean.ci Ubuntu 26.04 rootfs):
    -- installs pinned CLI harnesses (opencode/claude/codex) into /opt/orb/bin when absent,
    -- exposes /opt/elan at /opt/orb/elan and on PATH, and passes bash -n syntax check.
    let mut scriptText := ""
    for cand in #["scripts/orb-node-provision.sh", "../scripts/orb-node-provision.sh", "../../scripts/orb-node-provision.sh"] do
      if scriptText.isEmpty then
        if let .ok s ← (IO.FS.readFile cand).toBaseIO then
          if !s.trimAscii.toString.isEmpty then scriptText := s
    if !scriptText.isEmpty then
      let tmpScript := s!"{root}/orb-node-provision-syntax.sh"
      IO.FS.writeFile tmpScript scriptText
      let bashSyntax ← IO.Process.output { cmd := "bash", args := #["-n", tmpScript] }
      check (bashSyntax.exitCode == 0) "orb-node-provision.sh passes bash -n syntax check"
      check ((scriptText.splitOn "OPENCODE_VERSION=").length > 1 &&
        (scriptText.splitOn "/opt/orb/bin/opencode").length > 1 &&
        (scriptText.splitOn "/opt/orb/bin/claude").length > 1 &&
        (scriptText.splitOn "/opt/orb/bin/codex").length > 1 &&
        (scriptText.splitOn "/opt/elan/toolchains").length > 1 &&
        (scriptText.splitOn "PATH=/opt/orb/bin:/opt/elan/bin:").length > 1)
        "orb-node-provision.sh provisions pinned harnesses and /opt/elan for bare lean.ci/Colab guests"
      check ((scriptText.splitOn "/usr/lib64-nvidia").length > 1 &&
        (scriptText.splitOn "/etc/ld.so.conf.d/99-colab-nvidia.conf").length > 1 &&
        (scriptText.splitOn "ldconfig").length > 1 &&
        (scriptText.splitOn "COLAB_TPU_ADDR").length > 1 &&
        (scriptText.splitOn "/proc/1/environ").length > 1)
        "orb-node-provision.sh registers /usr/lib64-nvidia via ldconfig and preserves Colab accelerator env"
  finally
    closeManagedComputeStore mc

/-- Policy-only provider for REST/MCP tenant tests. This implements no real
    provider protocol (in particular, it is not a lean.ci client). -/
def mockPolicyProvider (mc : ManagedComputeStore) (providerName : String) : Provider := {
  name := providerName
  availability := fun _ => pure (.ok { status := .available, reason := "synthetic_policy_fixture" })
  readinessDeadlineSecs := 360
  isReady := fun state => state == "ready"
  isStopped := fun state => state == "stopped"
  quoteCents := fun _ _ => .ok 10
  spawn := fun spec => do
    return .ok { providerId := (← OrbBin.PosixExt.newUuidV4), name := spec.name, state := "ready" }
  get := fun id => pure (.ok { providerId := id, state := "ready" })
  list := pure (.ok #[])
  destroy := fun _ => pure (.ok ())
  stop := fun _ => pure (.ok ())
  resume := fun _ spec => do
    return .ok { providerId := (← OrbBin.PosixExt.newUuidV4), name := spec.name, state := "ready" }
  fork := fun _ _ => pure (.error { code := "mock_not_implemented" })
  extend := fun _ _ => pure (.error { code := "mock_not_implemented" })
  saveSnapshot := fun _ _ => pure (.error { code := "mock_not_implemented" })
  getSnapshot := fun _ => pure (.error { code := "mock_not_implemented" })
  listSnapshots := pure (.ok #[])
  deleteSnapshot := fun _ => pure (.error { code := "mock_not_implemented" })
  writeFile := fun _ _ _ => pure (.ok ())
  exec := fun providerId command _ => do
    if (command.splitOn "sudo bash").length > 1 then
      let .ok rows ← execParamQuery mc.db
          "SELECT m.id,t.enroll_token,t.node_boot_epoch FROM managed_machines m JOIN managed_node_tokens t ON t.machine_id=m.id WHERE m.provider_id=?1;" #[providerId]
        | return .error { code := "mock_enrollment_missing" }
      if rows.size < 2 then return .error { code := "mock_enrollment_missing" }
      let mid := cell rows[1]! 0
      let boot := cellU64 rows[1]! 2
      let .ok (_, token) ← enrollManagedNode mc mid (cell rows[1]! 1) (some boot)
        | return .error { code := "mock_enrollment_failed" }
      let .ok _ ← authenticateNodeToken mc mid token (some boot)
        | return .error { code := "mock_authentication_failed" }
      let .ok _ ← recordAuthenticatedManagedPoll mc mid boot (← coreEpochSec)
        | return .error { code := "mock_poll_failed" }
    return .ok (.obj #[("exitCode", .nat 0)])
}

end OrbCore.ManagedProvisioningTests
