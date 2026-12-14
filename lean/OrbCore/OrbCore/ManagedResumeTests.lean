import OrbCore.Managed
import OrbCore.RemoteFleetAndRelay
import OrbCore.ManagedProvisioningTests

namespace OrbCore.ManagedResumeTests

open OrbCore.Managed OrbCore.Store Orb.ManagedNode

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"managed resume: {label}")

private def runInventoryTests (root : String) : IO Unit := do
  let .ok mc ← openManagedComputeStore s!"{root}/boat-inventory.db" | throw (IO.userError "inventory open failed")
  let .ok core ← openCoreStore s!"{root}/inventory-core" | throw (IO.userError "inventory core open failed")
  try
    let now ← coreEpochSec
    let seedLegacy (id label : String) : IO Unit := do
      let .ok _ ← execParamQuery mc.db
          ("INSERT INTO managed_machines(id,sandbox_name,provider,size,status,owner_mission,ttl_minutes,spent_cents,cordoned,node_boot_epoch,deletable_at_sec,owner_kind,requested_by_mission_id,phase_code,active_compute_eligible,owner_user_id) " ++
           "VALUES(?1,?2,'boat','small','ready','',60,7,0,1,0,'user','',1,1,'');") #[id, label]
        | throw (IO.userError "legacy fixture failed")
    for (id, label) in #[ ("mm72guzp66", "small-a"), ("mmavnctzce", "small-b"),
        ("mmhbh4dmg9", "pareto-worker"), ("mmkryf6rxn", "ldgr-worker"), ("mmambiguous", "ambiguous") ] do
      seedLegacy id label
    let fleet : ManagedFleetState := { enabled := true, boatEnabled := true }
    for provider in #["leanci", "colab"] do
      let id := s!"unsupported-{provider}"
      let .ok _ ← provisionManagedMachine mc fleet {
        id, sandboxName := s!"orb-managed-{id}", provider, size := "small", ttlMinutes := 60,
        spentCents := 1, deletableAtSec := 0
      } now | throw (IO.userError "unsupported provider fixture failed")
      let ctx : OrbCore.RemoteFleetAndRelay.ManagedLifecycleContext := { store := core, fleet }
      for action in #["stop", "resume"] do
        let outcome ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc ctx id action now
        check (match outcome with | .error e => e == "managed_provider_stop_resume_unsupported" | .ok _ => false) "unsupported actions fail before provider resolution"
      if provider == "leanci" then
        let outcome ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc ctx id "extend" now
        check (match outcome with | .error e => e == "managed_provider_extend_unsupported" | .ok _ => false) "fixed lean.ci lease cannot be extended"
        let .ok _ ← backfillManagedProviderIdentity mc id "leanci" "lci-ext-vm-1"
          | throw (IO.userError "leanci provider identity fixture failed")
        let .ok _ ← recordAuthenticatedManagedPoll mc id 1 now
          | throw (IO.userError "leanci ready poll fixture failed")
        let leanciExtCalls ← IO.mkRef (0 : Nat)
        let leanciExtSupported ← IO.mkRef false
        let leanciProvider : OrbCore.ManagedProvider.Provider := {
          OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "leanci" with
          supportsExtend := leanciExtSupported.get
          quoteCents := fun _ _ => .ok 0
          extend := fun _ _ => do leanciExtCalls.modify (· + 1); return .ok ()
        }
        let leanciCtx : OrbCore.RemoteFleetAndRelay.ManagedLifecycleContext := {
          store := core, fleet,
          override? := some (leanciProvider, { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
        }
        let .ok catOff ← OrbCore.RemoteFleetAndRelay.loadManagedProviderCatalog mc core.rootDir fleet true #[] (some leanciProvider)
          | throw (IO.userError "leanci catalog off failed")
        let offOutcome ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc leanciCtx id "extend" now
          (.obj #[("ttl_minutes", .nat 5)]) "leanci-ext-off"
        leanciExtSupported.set true
        let .ok catOn ← OrbCore.RemoteFleetAndRelay.loadManagedProviderCatalog mc core.rootDir fleet true #[] (some leanciProvider)
          | throw (IO.userError "leanci catalog on failed")
        let onOutcome ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc leanciCtx id "extend" now
          (.obj #[("ttl_minutes", .nat 5)]) "leanci-ext-on"
        let leanciSupports (cat : OrbBin.Json.JVal) :=
          ((cat.asArr?).getD #[]).find? (·.fieldStr? "provider" == some "leanci") |>.bind (·.fieldBool? "supports_extend")
        check (leanciSupports catOff == some false &&
          (match offOutcome with | .error e => e == "managed_provider_extend_unsupported" | .ok _ => false) &&
          leanciSupports catOn == some true && onOutcome.isOk && (← leanciExtCalls.get) == 1)
          "lean.ci catalog and extend lifecycle follow provider.supportsExtend"
        -- `ManagedProviderCatalogCache` SWR + singleflight contract across `loadManagedProviderCatalog`
        -- and `ManagedColabAccounts.handle?` (<15 ms warm/stale reads + deduplicated background refresh).
        let catClock ← IO.mkRef (1000 : Nat)
        let catColabCache ← IO.mkRef none
        let catColabHub ← OrbCore.ManagedProvider.newColabPoolSwrHub
        let colabAccelCalls ← IO.mkRef (0 : Nat)
        let colabDelayMs ← IO.mkRef (30 : UInt32)
        let colabAvailTier ← IO.mkRef "SUBSCRIPTION_TIER_PRO_PLUS"
        let mockColabTr : OrbCore.ManagedProvider.Transport := fun req => do
          let d ← colabDelayMs.get
          if d > 0 then IO.sleep d
          if req.method == "GET" && req.path == "/accounts" then
            return .ok (200, .obj #[("accounts", .arr #[
              .obj #[("email", .str "p@x"), ("usable", .bool true), ("needs_login", .bool false), ("disabled", .bool false)]])])
          if req.method == "GET" && req.path == "/notebooks" then
            return .ok (200, .obj #[("notebooks", .arr #[])])
          if req.method == "GET" && req.path == "/accelerators" then
            colabAccelCalls.modify (· + 1)
            let tier ← colabAvailTier.get
            let avail := if tier == "SUBSCRIPTION_TIER_FREE" then
                #[.obj #[("accelerator", .str "T4"), ("eligible", .bool true)]]
              else
                #[.obj #[("accelerator", .str "A100"), ("eligible", .bool true)],
                  .obj #[("accelerator", .str "T4"), ("eligible", .bool true)]]
            return .ok (200, .obj #[("accounts", .arr #[
              .obj #[("account", .str "p@x"), ("tier", .str tier), ("available", .arr avail)]])])
          return .ok (404, .obj #[("error", .str "not_found")])
        let catCache ← OrbCore.RemoteFleetAndRelay.newManagedProviderCatalogCache 60000 catClock.get
          catColabHub catColabCache (some fun name => if name == "colab" then some mockColabTr else none)
        let coldCatTasks ← (Array.range 4).mapM fun _ => IO.asTask (prio := .dedicated) do
          OrbCore.RemoteFleetAndRelay.loadManagedProviderCatalog mc core.rootDir fleet true #[] none catCache
        for t in coldCatTasks do
          let .ok (.ok catJv) ← IO.wait t | throw (IO.userError "cold catalog SWR load failed")
          let colabRow := ((catJv.asArr?).getD #[]).find? (·.fieldStr? "provider" == some "colab")
          check ((colabRow.bind (·.field? "availability") |>.bind (·.fieldStr? "status")) == some "available")
            "cold catalog singleflight observes colab availability"
        check ((← colabAccelCalls.get) == 1) "concurrent cold catalog loads share 1 colab probe"
        -- Warm `/colab/accounts` shares the already-warmed `catColabCache` (<15 ms, 0 extra calls).
        colabDelayMs.set 150
        catClock.set 15000
        let tAcc0 ← IO.monoMsNow
        let some (200, acctBody) ← OrbCore.ManagedColabAccounts.handle? mc core.rootDir "GET" [] (.obj #[]) now
          catColabCache catColabHub catClock.get (some (mockColabTr, mockColabTr))
          | throw (IO.userError "warm colab accounts SWR failed")
        let accElapsed := (← IO.monoMsNow) - tAcc0
        check (accElapsed < 15 && (← colabAccelCalls.get) == 1 &&
          (((acctBody.fieldArr? "accounts").bind (·[0]?)).bind (·.fieldStr? "tier")) == some "SUBSCRIPTION_TIER_PRO_PLUS")
          s!"warm /colab/accounts shares catalog cache in <15 ms ({accElapsed} ms)"
        -- Stale (>60s) `loadManagedProviderCatalog` returns last-known `available` in <15 ms and refreshes in background.
        colabAvailTier.set "SUBSCRIPTION_TIER_FREE"
        catClock.set 80000
        let tCatStale0 ← IO.monoMsNow
        let .ok staleCat ← OrbCore.RemoteFleetAndRelay.loadManagedProviderCatalog mc core.rootDir fleet true #[] none catCache
          | throw (IO.userError "stale catalog SWR load failed")
        let catStaleElapsed := (← IO.monoMsNow) - tCatStale0
        let staleColabStatus := ((staleCat.asArr?).getD #[]).find? (·.fieldStr? "provider" == some "colab")
          |>.bind (·.field? "availability") |>.bind (·.fieldStr? "status")
        check (catStaleElapsed < 15 && staleColabStatus == some "available")
          s!"stale catalog SWR returns last-known availability in <15 ms ({catStaleElapsed} ms)"
        -- Three 150 ms RPCs can run serially. Observe only work started by
        -- the stale read, without requesting another refresh. Publication
        -- and removal from inFlight are atomic. Wait outside the mutex.
        let pending ← catCache.mu.atomically do return (← get).inFlight
        for (_, _, task) in pending do
          let .ok _ ← IO.wait task | throw (IO.userError "background catalog probe failed")
        let published ← catCache.mu.atomically do
          let state ← get
          return state.inFlight.isEmpty && state.entries.any fun e =>
            e.provider == "colab" && e.fetchedMs == 80000 && e.availability.fieldStr? "status" == some "degraded"
        check (published && (← colabAccelCalls.get) == 2)
          "stale read alone publishes degraded Colab availability with one new probe"
        catClock.set 81000
        let .ok postRefreshCat ← OrbCore.RemoteFleetAndRelay.loadManagedProviderCatalog mc core.rootDir fleet true #[] none catCache
          | throw (IO.userError "post-refresh catalog SWR load failed")
        let refreshedStatus := ((postRefreshCat.asArr?).getD #[]).find? (·.fieldStr? "provider" == some "colab")
          |>.bind (·.field? "availability") |>.bind (·.fieldStr? "status")
        check (refreshedStatus == some "degraded" && (← colabAccelCalls.get) == 2)
          "background catalog SWR refresh updates cached availability without duplicate upstream probes"
    let .ok _ ← provisionManagedMachine mc fleet {
      id := "orphan-reservation", sandboxName := "orb-managed-orphan-reservation", ttlMinutes := 60,
      spentCents := 1, deletableAtSec := 0
    } (now - 500) | throw (IO.userError "orphan fixture failed")
    let .ok _ ← provisionManagedMachine mc fleet {
      id := "recent-reservation", sandboxName := "orb-managed-recent-reservation", ttlMinutes := 60,
      spentCents := 1, deletableAtSec := 0
    } (now - 100) | throw (IO.userError "recent fixture failed")
    let inventory : Array OrbCore.ManagedProvider.Machine := #[
      { providerId := "bx_wsja57zz", name := "orb-managed-mm72guzp66", state := "archived" },
      { providerId := "bx_d6nrdma7", name := "orb-managed-mmavnctzce", state := "archived" },
      { providerId := "bx_pareto_test", name := "orb-managed-mmhbh4dmg9", state := "archived" },
      { providerId := "bx_ae42drr8", name := "orb-managed-mmkryf6rxn", state := "archived" },
      { providerId := "duplicate-a", name := "orb-managed-mmambiguous", state := "archived" },
      { providerId := "duplicate-b", name := "orb-managed-mmambiguous", state := "archived" },
      { providerId := "unrelated", name := "orb-managed-unregistered", state := "idle" }
    ]
    let .ok report ← OrbCore.RemoteFleetAndRelay.reconcileManagedProviderInventory mc "boat" "orb-managed-" inventory now
      | throw (IO.userError "inventory reconcile failed")
    check (((report.fieldArr? "backfilled").getD #[]).size == 4 &&
      ((report.fieldArr? "stopped").getD #[]).size == 4 &&
      ((report.fieldArr? "ambiguous").getD #[]).size == 1) "exact names recover archived pre-cutover records"
    for (id, providerId) in #[ ("mm72guzp66", "bx_wsja57zz"), ("mmavnctzce", "bx_d6nrdma7"),
        ("mmhbh4dmg9", "bx_pareto_test"), ("mmkryf6rxn", "bx_ae42drr8") ] do
      let some (m, slice) ← getManagedMachine? mc id | throw (IO.userError "legacy record missing")
      check (m.id == id && m.providerId == providerId && m.status == "stopped" &&
        m.spentCents == 7 && slice.nodeBootEpoch == 1 && slice.activeComputeEligible == 0) "backfill changes no Core identity, cost or boot"
    let some (ambiguous, _) ← getManagedMachine? mc "mmambiguous" | throw (IO.userError "ambiguous record missing")
    let some (orphan, _) ← getManagedMachine? mc "orphan-reservation" | throw (IO.userError "orphan record missing")
    let some (recent, _) ← getManagedMachine? mc "recent-reservation" | throw (IO.userError "recent record missing")
    check (ambiguous.providerId.isEmpty && ambiguous.status == "ready" && orphan.status == "destroyed" &&
      recent.status == "provisioning") "ambiguous names and fresh requests are never guessed or reaped"
    let .ok repeated ← OrbCore.RemoteFleetAndRelay.reconcileManagedProviderInventory mc "boat" "orb-managed-" inventory now
      | throw (IO.userError "repeat reconcile failed")
    check (((repeated.fieldArr? "stopped").getD #[]).isEmpty) "reconciliation is idempotent"

    -- The real resume entry point repairs a legacy record before attempting fork.
    let prefixName := sandboxNamePrefixFor (← IO.appPath).toString
    seedLegacy "mmondemand" "on-demand-worker"
    let source : OrbCore.ManagedProvider.Machine := {
      providerId := "bx_on_demand", name := prefixName ++ "mmondemand", state := "archived"
    }
    let template := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "boat"
    let requestedSource ← IO.mkRef ""
    let requestedName ← IO.mkRef ""
    let provider := { template with
      list := pure (.ok (inventory.push source))
      get := fun id => if id == source.providerId then pure (.ok source) else template.get id
      resume := fun id spec => do
        requestedSource.set id
        requestedName.set spec.name
        template.resume id spec
    }
    let ctx : OrbCore.RemoteFleetAndRelay.ManagedLifecycleContext := {
      store := core, fleet,
      override? := some (provider, { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
    }
    let .ok resumed ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc ctx "mmondemand" "resume" now
        (.obj #[("ttl_minutes", .nat 5)]) "restore-existing-boat"
      | throw (IO.userError "on-demand legacy resume failed")
    let some (current, _) ← getManagedMachine? mc "mmondemand" | throw (IO.userError "resumed legacy missing")
    check ((← requestedSource.get) == "bx_on_demand" && (← requestedName.get) == prefixName ++ "mmondemand" &&
      current.id == "mmondemand" && current.nodeBootEpoch == 2 &&
      current.status == "ready" && current.providerId != "bx_on_demand" &&
      (((resumed.field? "machine").getD .null).fieldStr? "node_id") == some "managed-mmondemand") "archived source forks under the same machine and node ID"
    let stale : ProviderObservation := {
      provider := "boat", machineId := current.id, observedStatus := "stopped",
      expectedProviderId? := some "bx_on_demand", expectedBootEpoch? := some 1
    }
    check (!(← applyProviderObservation mc stale now 0 1).isOk) "stale source observations cannot stop the successor"
    let some (stillReady, _) ← getManagedMachine? mc current.id | throw (IO.userError "successor missing")
    check (stillReady.status == "ready" && stillReady.nodeBootEpoch == 2) "reconciliation preserves the live successor"
    let replayCalls ← IO.mkRef (0 : Nat)
    for failing in #[true, false] do
      let replayProvider := { provider with
        get := fun id => do
          replayCalls.modify (· + 1)
          if failing then return .error { code := "provider_unavailable", status := 503 }
          return .ok { providerId := id, state := "archived" }
        resume := fun _ _ => do
          replayCalls.modify (· + 1)
          return .error { code := "unexpected_resume", status := 503 }
      }
      let replayCtx := { ctx with override? := some (replayProvider,
        { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" }) }
      let .ok replayed ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc replayCtx current.id "resume" now
          (.obj #[("ttl_minutes", .nat 5)]) "restore-existing-boat"
        | throw (IO.userError "completed wrapper replay failed")
      check (replayed.fieldStr? "state" == some "ready" && (← replayCalls.get) == 0)
        "completed wrapper replay ignores provider failure and archived successor payload"
      check (!(← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc replayCtx current.id "resume" now
        (.obj #[("ttl_minutes", .nat 10)]) "restore-existing-boat").isOk && (← replayCalls.get) == 0)
        "wrapper TTL conflict precedes provider observation"
    let .ok _ ← applyVmLifecycle mc current.id {
      opCode := VmOp.encode .stop, ownerLive := 0, idleElapsed := 0, presentedBootEpoch := 2, nowEpoch := now
    } | throw (IO.userError "pending wrapper stop failed")
    let pendingKey := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes
      (OrbBin.Json.renderCompact (.arr #[.str "managed-resume", .str current.id, .str current.ownerUserId,
        .str "pending-wrapper"])).toUTF8)
    let .ok _ ← prepareManagedResume mc fleet current.id pendingKey "pending-wrapper-token" 5 1 now (now + 360)
      | throw (IO.userError "pending wrapper prepare failed")
    let .ok () ← bindManagedResumeProvider mc pendingKey "pending-wrapper-child"
      | throw (IO.userError "pending wrapper binding failed")
    for failing in #[true, false] do
      let replayProvider := { provider with
        get := fun id => do
          replayCalls.modify (· + 1)
          if failing then return .error { code := "provider_unavailable", status := 503 }
          return .ok { providerId := id, state := "archived" }
      }
      let replayCtx := { ctx with override? := some (replayProvider,
        { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" }) }
      let outcome ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc replayCtx current.id "resume" now
        (.obj #[("ttl_minutes", .nat 5)]) "pending-wrapper"
      check (match outcome with | .error e => e == "managed_resume_pending:" ++ pendingKey | _ => false)
        "pending wrapper returns durable pending outcome"
      let some (unchanged, unchangedSlice) ← getManagedMachine? mc current.id
        | throw (IO.userError "pending wrapper machine missing")
      let .ok (some pendingIntent) ← getManagedResumeIntent? mc pendingKey
        | throw (IO.userError "pending wrapper intent missing")
      check ((← replayCalls.get) == 0 && unchanged.providerId == "pending-wrapper-child" &&
        unchanged.nodeBootEpoch == 2 && unchangedSlice.phaseCode == 2 && pendingIntent.state == "pending")
        "pending replay never observes or mutates the successor"

    let actualId := "a6fed7e9-950b-40e8-ad83-4c599ceee4b4"
    let seedDestroyed (id providerId : String) : IO Unit := do
      seedLegacy id (prefixName ++ id)
      let .ok _ ← execParamQuery mc.db
          "UPDATE managed_machines SET status='destroyed',phase_code=3,active_compute_eligible=0,provider_id=?2 WHERE id=?1;"
          #[id, providerId] | throw (IO.userError "destroyed fixture failed")
      let .ok () ← putEnrollmentToken mc id "stale-enrollment" | throw (IO.userError "stale fixture failed")
    seedDestroyed actualId "bx_xcew9qru"
    let destroyedFleet : ManagedFleetState := { machines := #[{
      id := actualId, sandboxName := prefixName ++ actualId, provider := "boat", status := "destroyed", providerId := "bx_xcew9qru"
    }] }
    check (OrbCore.RemoteFleetAndRelay.boatInventoryNeeded destroyedFleet #[] &&
      !OrbCore.RemoteFleetAndRelay.boatInventoryNeeded destroyedFleet #[actualId] &&
      OrbCore.RemoteFleetAndRelay.boatInventoryNeeded { destroyedFleet with boatEnabled := true } #[actualId] &&
      OrbCore.RemoteFleetAndRelay.boatInventoryNeeded
        { destroyedFleet with machines := destroyedFleet.machines.push { id := "new-destroyed", sandboxName := prefixName ++ "new-destroyed", provider := "boat", status := "destroyed" } }
        #[actualId]) "disabled Boat checks destroyed records once and discovers newly destroyed records"
    check (!(← prepareManagedResume mc fleet actualId "unobserved" "new-token" 5 1 now (now + 360)).isOk)
      "destroyed resume requires provider observation"
    let retained : OrbCore.ManagedProvider.Machine := {
      providerId := "bx_xcew9qru", name := prefixName ++ actualId, state := "archived"
    }
    let .ok _ ← execParamQuery mc.db
        "UPDATE managed_node_tokens SET node_token='stale-node-token' WHERE machine_id=?1;" #[actualId]
      | throw (IO.userError "stale node fixture failed")
    let .ok archivedObservation := observeProviderPayload "boat" actualId 200 (.obj #[("state", .str "archived")])
      | throw (IO.userError "archive adapter failed")
    check (!(← applyProviderObservation mc { archivedObservation with
        expectedProviderId? := some "wrong-source", expectedBootEpoch? := some 1 } now 0 1).isOk &&
      !(← applyProviderObservation mc { archivedObservation with
        expectedProviderId? := some "bx_xcew9qru", expectedBootEpoch? := some 2 } now 0 1).isOk)
      "archive repair requires matching provider and boot fences"
    let .ok _ ← OrbCore.RemoteFleetAndRelay.reconcileManagedProviderInventory mc "boat" prefixName #[retained] now
      | throw (IO.userError "destroyed archive reconciliation failed")
    let some (repaired, repairedSlice) ← getManagedMachine? mc actualId | throw (IO.userError "repair missing")
    check (repaired.status == "stopped" && repaired.providerId == "bx_xcew9qru" &&
      repaired.nodeBootEpoch == 1 && repairedSlice.activeComputeEligible == 0 &&
      !(← enrollManagedNode mc actualId "stale-enrollment" (some 1)).isOk &&
      !(← authenticateNodeToken mc actualId "stale-node-token" (some 1)).isOk)
      "archived observation repairs false destruction without reviving enrollment"
    check (!(← prepareManagedResume mc fleet actualId
      "budget-recovery" "new-token" 5 1 now (now + 360)
      (some { capCents := 0, inferenceCents := 0, computeCents := 0 })).isOk)
      "archive correction does not bypass user budget admission"
    let .ok _ ← execParamQuery mc.db
        "UPDATE managed_machines SET status='destroyed',phase_code=3 WHERE id=?1;" #[actualId]
      | throw (IO.userError "on-demand destroyed fixture failed")
    let observedIds ← IO.mkRef (#[] : Array String)
    let recoveryProvider := { provider with
      get := fun id => do
        observedIds.modify (·.push id)
        if id == "bx_xcew9qru" then return .ok retained
        if #["mm5xvnw6ha", "mm3dagt4ua", "mmp2t4xd94"].contains id then
          return .error { code := "provider_http_404", status := 404 }
        template.get id
    }
    let recoveryCtx := { ctx with override? := some (recoveryProvider,
      { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" }) }
    let .ok recovered ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc recoveryCtx actualId "resume" now
        (.obj #[("ttl_minutes", .nat 5)]) "recover-false-destroy"
      | throw (IO.userError "destroyed bound resume failed")
    check ((← requestedSource.get) == "bx_xcew9qru" &&
      (((recovered.field? "machine").getD .null).fieldStr? "node_id") == some ("managed-" ++ actualId))
      "fork uses Boat id while retaining actual Core and node identity"
    for id in #["mm5xvnw6ha", "mm3dagt4ua", "mmp2t4xd94"] do
      seedDestroyed id id
      requestedSource.set ""
      check (!(← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc recoveryCtx id "resume" now
        (.obj #[("ttl_minutes", .nat 5)]) ("missing-" ++ id)).isOk) "genuine 404 resume rejected"
      let some (gone, _) ← getManagedMachine? mc id | throw (IO.userError "404 fixture missing")
      check (gone.status == "destroyed" && (← requestedSource.get).isEmpty && (← observedIds.get).contains id)
        "genuine 404 stays destroyed and never forks"

    -- Orphaned `provisioning` VM with empty `provider_id`: protected while in-flight (< 120s),
    -- reconcilable via `provider.list` on `destroy` once stale (>= 120s).
    let orphanId := "orphan-colab-spawn"
    let .ok _ ← provisionManagedMachine mc fleet {
      id := orphanId, sandboxName := "orb-managed-orphan-colab", provider := "colab",
      size := "gpu-l4", ttlMinutes := 60, spentCents := 0, deletableAtSec := 0
    } 3000 | throw (IO.userError "orphan colab fixture failed")
    let orphanProvider : OrbCore.ManagedProvider.Provider := {
      OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "colab" with
      list := pure (.ok #[])
    }
    let orphanCtx : OrbCore.RemoteFleetAndRelay.ManagedLifecycleContext := {
      store := core, fleet,
      override? := some (orphanProvider, { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" })
    }
    let tooSoon ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc orphanCtx orphanId "destroy" 3050
    check (match tooSoon with | .error e => e == "managed_provider_identity_pending" | .ok _ => false)
      "recent provisioning VM without provider_id rejects destroy while spawn may still be in flight"
    let .ok reapedOrphan ← OrbCore.RemoteFleetAndRelay.runConfiguredManagedLifecycle mc orphanCtx orphanId "destroy" 3200
      | throw (IO.userError "stale orphan provisioning VM destroy should succeed once absent from provider.list")
    check (reapedOrphan.fieldStr? "state" == some "destroyed")
      "stale provisioning VM absent on provider transitions cleanly to destroyed"
  finally
    closeManagedComputeStore mc
    closeCoreStore core

def run (root : String) : IO Unit := do
  runInventoryTests root
  let .ok mc ← openManagedComputeStore s!"{root}/resume.db"
    | throw (IO.userError "resume store open failed")
  try
    let fleet : ManagedFleetState := { enabled := true, boatEnabled := true }
    let machine : ManagedMachine := {
      id := "resume-core-id", sandboxName := "orb-managed-resume", provider := "boat",
      size := "small", ttlMinutes := 5, spentCents := 1, deletableAtSec := 1000
    }
    let .ok _ ← provisionManagedMachine mc fleet machine 1000 | throw (IO.userError "reserve failed")
    let .ok () ← bindManagedProviderId mc machine.id "source-provider-id" 1 | throw (IO.userError "bind failed")
    let .ok () ← putEnrollmentToken mc machine.id "boot-one-enroll" 1100 | throw (IO.userError "token failed")
    let .ok (_, firstToken) ← enrollManagedNode mc machine.id "boot-one-enroll" (some 1)
      | throw (IO.userError "enroll failed")
    let .ok firstBoot ← authenticateAndRecordManagedPoll mc machine.id firstToken (some 1) 1001
      | throw (IO.userError "initial poll failed")
    check (firstBoot == 1) "first boot ready"
    let .ok () ← enqueueRelayCommand mc machine.id "old-boot-command" "{}"
      | throw (IO.userError "old command fixture failed")
    let .ok _ ← applyVmLifecycle mc machine.id {
      opCode := VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
      presentedBootEpoch := 1, nowEpoch := 1002
    } | throw (IO.userError "stop failed")
    check (!(← authenticateAndRecordManagedPoll mc machine.id firstToken (some 1) 1003).isOk) "stopped poll cannot revive a boot"

    let .ok (intent, fresh) ← prepareManagedResume mc fleet machine.id "resume-one" "boot-two-enroll" 5 1 1010 1100
      | throw (IO.userError "prepare failed")
    check (fresh && intent.expectedBoot == 2 && intent.oldProviderId == "source-provider-id") "successor reserved before provider I/O"
    let some (pending, pendingSlice) ← getManagedMachine? mc machine.id | throw (IO.userError "pending missing")
    check (pending.status == "provisioning" && pending.nodeBootEpoch == 1 && pendingSlice.phaseCode == 2 &&
      pendingSlice.activeComputeEligible == 0) "pending successor remains ineligible"
    check (!(← authenticateNodeToken mc machine.id firstToken (some 1)).isOk) "predecessor token revoked before fork"
    check (!(← enrollManagedNode mc machine.id "boot-two-enroll" (some 2)).isOk) "unbound provider cannot enroll"
    let .ok (replayPending, wasNew) ← prepareManagedResume mc fleet machine.id "resume-one" "ignored-token" 5 1 1011 1100
      | throw (IO.userError "pending replay failed")
    check (!wasNew && replayPending.id == intent.id) "concurrent retry cannot rent a second successor"
    check (!(← prepareManagedResume mc fleet machine.id "another-resume" "other-token" 5 1 1011 1100).isOk) "one pending resume per VM"

    -- A pending resume consumes a real fleet slot even though its old boot is stopped.
    let .ok () ← saveManagedFleetConfig mc true true 2000 2 1 | throw (IO.userError "config failed")
    check (!(← provisionManagedMachine mc fleet { machine with id := "capacity-bypass" } 1011).isOk) "pending resume counts toward capacity"
    let .ok () ← saveManagedFleetConfig mc true true 2000 2 100 | throw (IO.userError "config failed")
    let .ok () ← bindManagedResumeProvider mc intent.id "successor-provider-id" | throw (IO.userError "resume bind failed")
    check (!(← enrollManagedNode mc machine.id "boot-two-enroll" (some 1)).isOk) "old boot cannot consume successor enrollment"
    let .ok (_, secondToken) ← enrollManagedNode mc machine.id "boot-two-enroll" (some 2)
      | throw (IO.userError "successor enroll failed")
    let some (_, beforePoll) ← getManagedMachine? mc machine.id | throw (IO.userError "pending missing")
    check (beforePoll.phaseCode == 2 && beforePoll.nodeBootEpoch == 1) "enrollment is not resume completion"
    check (!(← authenticateAndRecordManagedPoll mc machine.id secondToken (some 1) 1019).isOk) "successor token cannot claim old epoch"
    let .ok resumedBoot ← authenticateAndRecordManagedPoll mc machine.id secondToken (some 2) 1020
      | throw (IO.userError "successor poll failed")
    let some (ready, readySlice) ← getManagedMachine? mc machine.id | throw (IO.userError "ready missing")
    check (resumedBoot == 2 && ready.id == machine.id && ready.providerId == "successor-provider-id" &&
      ready.status == "ready" && ready.nodeBootEpoch == 2 && readySlice.activeComputeEligible == 1) "atomic first poll commits successor boot"
    let .ok newLease ← pollRelayLease mc machine.id 2 1020 1080 | throw (IO.userError "resumed lease poll failed")
    check newLease.isNone "successor never receives predecessor commands"
    let .ok (replayed, replayFresh) ← prepareManagedResume mc fleet machine.id "resume-one" "ignored" 5 1 1021 1100
      | throw (IO.userError "completed replay failed")
    check (!replayFresh && replayed.state == "completed") "completed retry is durable"
    check (!(← prepareManagedResume mc fleet machine.id "resume-one" "ignored" 10 1 1021 1100).isOk) "retry cannot change TTL"
    check (!(← authenticateNodeToken mc machine.id firstToken (some 1)).isOk) "old credential stays fenced after resume"

    let .ok _ ← applyVmLifecycle mc machine.id {
      opCode := VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
      presentedBootEpoch := 2, nowEpoch := 1025
    } | throw (IO.userError "second stop failed")
    let .ok (failedIntent, _) ← prepareManagedResume mc fleet machine.id "resume-timeout" "boot-three-enroll" 5 1 1030 1050
      | throw (IO.userError "second prepare failed")
    let .ok () ← bindManagedResumeProvider mc failedIntent.id "timed-out-provider-id" | throw (IO.userError "bind failed")
    let .ok (_, thirdToken) ← enrollManagedNode mc machine.id "boot-three-enroll" (some 3)
      | throw (IO.userError "third enroll failed")
    check (!(← authenticateAndRecordManagedPoll mc machine.id thirdToken (some 3) 1050).isOk) "deadline rejects late readiness"
    let .ok fenced ← fenceManagedResumeCleanup mc failedIntent.id | throw (IO.userError "cleanup fence failed")
    check (fenced.state == "aborting" &&
      !(← authenticateAndRecordManagedPoll mc machine.id thirdToken (some 3) 1040).isOk) "cleanup fence survives a backward clock jump"
    -- Provider destruction is a precondition of this rollback, mocked by this store test.
    let .ok () ← abortManagedResume mc failedIntent.id | throw (IO.userError "rollback failed")
    let some (restored, restoredSlice) ← getManagedMachine? mc machine.id | throw (IO.userError "restored missing")
    check (restored.status == "stopped" && restored.providerId == "successor-provider-id" &&
      restored.nodeBootEpoch == 2 && restoredSlice.activeComputeEligible == 0) "failed child preserves stopped source"
    check (!(← authenticateNodeToken mc machine.id secondToken).isOk &&
      !(← authenticateNodeToken mc machine.id thirdToken).isOk) "rollback revives no credential"
    let .ok charges ← execParamQuery mc.db "SELECT COUNT(*) FROM managed_cost_reservations;" #[]
      | throw (IO.userError "charges query failed")
    check (charges.size > 1 && cell charges[1]! 0 == "3") "replays reserve no duplicate cost"

    -- In-place resume (lean.ci): retains the same provider ID, advances boot epoch on
    -- authenticated poll, and on bootstrap timeout re-parks (stops) instead of destroying
    -- the parked rootfs disk.
    let .ok () ← ManagedProviderSettings.setEnabled mc "leanci" true "2026-11-15T00:00:00Z"
      | throw (IO.userError "enable leanci failed")
    let leanciId := "leanci-park-resume-id"
    let leanciRemoteId := "aaaaaaaa-0000-4000-8000-000000000099"
    let .ok _ ← provisionManagedMachine mc fleet {
      id := leanciId, sandboxName := "orb-managed-leanci-park", provider := "leanci",
      size := "small", ttlMinutes := 5, spentCents := 0, deletableAtSec := 1000
    } 1000 | throw (IO.userError "leanci reserve failed")
    let .ok () ← bindManagedProviderId mc leanciId leanciRemoteId 1 | throw (IO.userError "leanci bind failed")
    let .ok _ ← recordAuthenticatedManagedPoll mc leanciId 1 1001 | throw (IO.userError "leanci initial poll failed")
    let leanciStops ← IO.mkRef (#[] : Array String)
    let leanciDestroys ← IO.mkRef (#[] : Array String)
    let leanciResumes ← IO.mkRef (#[] : Array (String × UInt64 × String))
    let leanciShouldPoll ← IO.mkRef true
    let leanciClock ← IO.mkRef (0 : UInt64)
    let leanciBaseNow ← coreEpochSec
    let leanciRuntime : OrbCore.ManagedProvisioning.Runtime := {
      nowEpoch := do return leanciBaseNow + (← leanciClock.get) / 1000
      monotonicMs := leanciClock.get
      sleepMs := fun ms => leanciClock.modify (· + ms.toUInt64)
    }
    let leanciTemplate := OrbCore.ManagedProvisioningTests.mockPolicyProvider mc "leanci"
    let leanciProvider : OrbCore.ManagedProvider.Provider := { leanciTemplate with
      readinessDeadlineSecs := 60
      isReady := fun s => s == "running"
      isStopped := fun s => s == "parked" || s == "stopped"
      quoteCents := OrbCore.ManagedProvider.leanciQuoteCents
      supportsStopResume := pure true
      resumeInPlace := true
      stop := fun id => do leanciStops.modify (·.push id); return .ok ()
      destroy := fun id => do leanciDestroys.modify (·.push id); return .ok ()
      resume := fun id spec => do
        leanciResumes.modify (·.push (id, spec.ttlSeconds, spec.idempotencyKey))
        return .ok { providerId := id, name := spec.name, state := "running" }
      get := fun id => pure (.ok { providerId := id, state := "running" })
      exec := fun providerId command timeout => do
        if !(← leanciShouldPoll.get) then return .ok (.obj #[("exitCode", .nat 0)])
        leanciTemplate.exec providerId command timeout
    }
    let .ok _ ← applyVmLifecycle mc leanciId {
      opCode := VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
      presentedBootEpoch := 1, nowEpoch := 1500
    } | throw (IO.userError "leanci stop failed")
    let cfg : OrbCore.ManagedProvisioning.BootstrapConfig := {
      coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n"
    }
    let .ok leanciResumed ← OrbCore.ManagedProvisioning.resumeManagedWorker mc fleet leanciId
        "leanci-resume-ok" 10 leanciProvider cfg leanciRuntime
      | throw (IO.userError "leanci in-place resume failed")
    check (leanciResumed.id == leanciId && leanciResumed.providerId == leanciRemoteId &&
      leanciResumed.nodeBootEpoch == 2 && leanciResumed.status == "ready" &&
      (← leanciResumes.get) == #[(leanciRemoteId, 600, "leanci-resume-ok")] &&
      (← leanciDestroys.get).isEmpty)
      "in-place resume accepts unchanged provider ID and commits boot epoch 2"
    -- Now stop again and simulate bootstrap timeout on resume: must call stop, NOT destroy.
    let .ok _ ← applyVmLifecycle mc leanciId {
      opCode := VmOp.encode .stop, ownerLive := 0, idleElapsed := 0,
      presentedBootEpoch := 2, nowEpoch := 2100
    } | throw (IO.userError "leanci second stop failed")
    leanciShouldPoll.set false
    leanciClock.set 0
    let timedOut ← OrbCore.ManagedProvisioning.resumeManagedWorker mc fleet leanciId
      "leanci-resume-timeout" 10 leanciProvider cfg leanciRuntime
    check (!timedOut.isOk && (← leanciDestroys.get).isEmpty &&
      (← leanciStops.get) == #[leanciRemoteId])
      "in-place resume timeout re-parks the VM via stop and never destroys the parked disk"
    let some (afterTimeout, afterTimeoutSlice) ← getManagedMachine? mc leanciId
      | throw (IO.userError "leanci after timeout missing")
    check (afterTimeout.status == "stopped" && afterTimeout.providerId == leanciRemoteId &&
      afterTimeout.nodeBootEpoch == 2 && afterTimeoutSlice.phaseCode == 2 &&
      afterTimeoutSlice.activeComputeEligible == 0)
      "in-place resume rollback preserves parked machine state and provider ID for a later resume"
  finally
    closeManagedComputeStore mc

end OrbCore.ManagedResumeTests
