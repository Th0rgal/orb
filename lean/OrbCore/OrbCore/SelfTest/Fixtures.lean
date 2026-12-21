/-
  OrbCore.SelfTest.Fixtures: part of `orb-core-test` (see `OrbCore/SelfTest.lean`).
  Split out so its elaboration and clang compile run in parallel with the other parts.
-/
import OrbCore
import OrbCore.ManagedProviderTests
import OrbCore.ManagedProviderLeanciTests
import OrbCore.ManagedProviderColabTests
import OrbCore.ManagedProviderSealingTests
import OrbCore.AirVpnSettingsTests
import OrbCore.ManagedProviderAvailabilityTests
import OrbCore.ManagedSpawnActionsTests
import OrbCore.ManagedProvisioningTests
import OrbCore.ManagedResumeTests
import OrbCore.WakeupRestartTests
import OrbCore.TurnOutcomeTests
import OrbCore.RemoteGoalTests
import OrbCore.ManagedAccessTests
import OrbCore.MissionSettingsTests
import OrbCore.R17Tests
import OrbCore.R16aSecretTests
import OrbCore.LocalOriginTests
import OrbCore.FileResourcesTests
import OrbCore.ManagedTtlTests
import OrbCore.ManagedHarvestTests
import OrbCore.AutoPlacementTests
import OrbCore.HarnessProxyTests
import OrbCore.ManagedReuseTests
import OrbCore.ManagedSnapshotLifecycleTests
import OrbCore.NodeLivenessTests
import OrbCore.ComputeRollupTests
import OrbCore.MissionEventsToolTests
import OrbCore.ManagedSnapshotCatalogTests
import OrbCore.ProviderContractTests
import OrbCore.ProxyRoutingTests
import OrbCore.SettingsDocumentTests
import OrbCore.LegacyMigrationTests
import OrbCore.TenantIsolationTests
import OrbCore.DevSpendingTests
import OrbCore.ManagedBudgetTests
import OrbCore.R18LivenessTests
import OrbCore.DevOperatorTests
import OrbCore.ApprovalSignatureTests
import OrbCore.SettingsTransferTests
import OrbCore.MacTetherTests
import OrbCore.PrivdNodeAuthTests
import OrbCore.NodeReleaseTests
import OrbCore.StreamableMcpTests
import OrbCore.MachineTransferTests

namespace OrbCore.SelfTest


open LeanSys.Posix
open LeanSys.Http
open LeanSys.Auth
open OrbCore.Spec
open OrbCore.Store
open OrbCore.Search
open OrbCore.Harness
open OrbCore.Proxy
open OrbCore.Managed
open OrbCore.CloudAgents
open OrbCore.MemoryAndCloud
open OrbCore.Cyber
open OrbCore.Skills
open OrbCore.QueueCont
open OrbCore.R7Core
open OrbCore.TelemetryAndVoice
open OrbCore.LegacyHydrate
open OrbCore.SecretAndApproval
open OrbCore.RemoteFleetAndRelay
open OrbCore.ProjectFilesAndController
open OrbCore.RemoteDispatch
open OrbCore.McpGateway
open OrbCore.CloudHttpAndWorker
open OrbCore.ProviderUsageAndLogin
open OrbCore.ResourcesAndSystem
open OrbCore.Control
open OrbCore.HostTests
open OrbCore.HarnessSessionRegistry
open OrbNetLeaf.TlsHttp
open OrbNetLeaf.Gzip
open LeanSys.WebSocket

def findFlag? (args : List String) (flag : String) : Option String :=
  match args with
  | [] => none
  | a :: b :: rest => if a == flag then some b else findFlag? (b :: rest) flag
  | [_] => none

def exceptStrEq (a b : Except String String) : Bool :=
  match a, b with
  | .ok x, .ok y => x == y
  | .error x, .error y => x == y
  | _, _ => false

/-- Fixtures which need a live VM must explicitly replay its first relay poll. -/
def provisionReadyFixture (st : ManagedComputeStore) (fleet : ManagedFleetState)
    (machine : ManagedMachine) (nowEpoch : UInt64) : IO (Except String ManagedMachine) := do
  let .ok m ← provisionManagedMachine st fleet machine nowEpoch
    | return .error "fixture_reservation_failed"
  let .ok _ ← recordAuthenticatedManagedPoll st m.id m.nodeBootEpoch nowEpoch
    | return .error "fixture_poll_failed"
  return .ok { m with status := "ready", lastPollSec := nowEpoch }

def runManagedMcpProviderContractTests (root : String) : IO Unit := do
  let check (condition : Bool) (label : String) : IO Unit := do
    unless condition do throw (IO.userError s!"managed MCP provider contract: {label}")
  let .ok core ← openCoreStore s!"{root}/provider-contract-core"
    | throw (IO.userError "managed MCP provider contract: core store open failed")
  let .ok mc ← openManagedComputeStore s!"{root}/provider-contract-managed.db"
    | do closeCoreStore core; throw (IO.userError "managed MCP provider contract: managed store open failed")
  try
    let .ok user ← createUserRecord core "provider-contract-user" "provider-contract-passphrase-1234" "member" none none "t"
      | throw (IO.userError "managed MCP provider contract: user fixture failed")
    let .ok () ← upsertMission core {
        id := "provider-contract-parent", title := "Provider contract parent", status := "active",
        backend := "opencode", modelOverride := "", workingDirectory := root, updatedAt := "t",
        ownerUserId := user.id, project := "provider-contract"
      } | throw (IO.userError "managed MCP provider contract: parent fixture failed")
    let .ok () ← saveManagedFleetConfig mc true true 100000 0 100
      | throw (IO.userError "managed MCP provider contract: fleet fixture failed")
    -- This contract rents every size of every provider for one member: lift both holding limits.
    OrbBin.PosixExt.setenvVar "SANDBOXED_MANAGED_LEANCI_MAX_CONCURRENT" "1000"
    OrbBin.PosixExt.setenvVar "SANDBOXED_MANAGED_MEMBER_MAX_MACHINES" "1000"
    let fleet : ManagedFleetState := { enabled := true, boatEnabled := true }
    let cfg : ManagedProvisioning.BootstrapConfig := { coreUrl := "https://core.example", script := "#!/bin/sh\nexit 0\n" }
    let now ← coreEpochSec
    let claims : McpSessionClaims := {
      sessionId := "provider-contract-session", missionId := "provider-contract-parent",
      role := "executor", expiresAt := now + 3600
    }
    let rented ← IO.mkRef (#[] : Array (String × String))
    let call (provider tool : String) (args : OrbBin.Json.JVal) : IO OrbBin.Json.JVal := do
      let template := ManagedProvisioningTests.mockPolicyProvider mc provider
      let mock := { template with spawn := fun spec => do
        rented.modify (·.push (provider, spec.size))
        template.spawn spec
      }
      let raw ← dispatchMcpToolCall core (some mc) none none fleet root claims tool args now none (some (mock, cfg))
      let .ok reply := OrbBin.Json.parse raw
        | throw (IO.userError s!"managed MCP provider contract: invalid response: {raw}")
      return reply
    let resultOf (reply : OrbBin.Json.JVal) := (reply.field? "result").getD .null
    let denied (reply : OrbBin.Json.JVal) :=
      ((OrbBin.Json.renderCompact reply).splitOn "provider_disabled_for_user").length == 2
    let spawn (provider expected : String) (args : Array (String × OrbBin.Json.JVal)) : IO Unit := do
      let before := (← rented.get).size
      let reply ← call provider "spawn_managed_machine" (.obj (args ++ #[("ttl_minutes", .nat 60)]))
      let result := resultOf reply
      check (result.fieldStr? "provider" == some provider && result.fieldStr? "size" == some expected &&
        (← rented.get).size == before + 1 && (← rented.get).back? == some (provider, expected))
        s!"spawn must rent {provider}:{expected}: {OrbBin.Json.renderCompact reply}"
      let some id := result.fieldStr? "id"
        | throw (IO.userError "managed MCP provider contract: spawn returned no machine id")
      let some (machine, _) ← getManagedMachine? mc id
        | throw (IO.userError "managed MCP provider contract: spawned machine missing")
      check (machine.provider == provider && machine.size == expected && machine.ownerUserId == user.id &&
        machine.ownerMission == claims.missionId && machine.status == "ready")
        s!"spawn must persist provider, size, owner and readiness for {provider}:{expected}"
    spawn "boat" "small" #[]
    for entry in ManagedProvider.registry do
      let some firstSize := entry.sizes[0]? | continue
      let provider := entry.name
      let size := firstSize.name
      let before ← rented.get
      if provider != "boat" then
        let freshSpawn ← call provider "spawn_managed_machine"
          (.obj #[("provider", .str provider), ("size", .str size)])
        let freshStart ← call provider "start_mission"
          (.obj #[("title", .str "fresh provider child"), ("remote_node_id", .str s!"auto-managed:{provider}:{size}")])
        check (denied freshSpawn && denied freshStart && (← rented.get) == before)
          s!"fresh user must opt in before MCP spawn or start on {provider}"
        let .ok () ← setUserManagedPref mc user.id provider true "contract-opt-in"
          | throw (IO.userError "managed MCP provider contract: opt-in fixture failed")
      let catalogReply ← call provider "list_managed_machines" (.obj #[])
      let catalog := ((resultOf catalogReply).fieldArr? "providers").getD #[]
      let some item := catalog.find? (·.fieldStr? "provider" == some provider)
        | throw (IO.userError s!"managed MCP provider contract: {provider} absent from MCP catalog")
      let sizes := (item.fieldArr? "sizes").getD #[]
      check (item.fieldBool? "implemented" == some true && item.fieldBool? "user_enabled" == some true &&
        sizes.size == entry.sizes.size && !sizes.isEmpty) s!"implemented {provider} must advertise its rentable sizes"
      for shape in sizes do
        let some advertised := shape.fieldStr? "size"
          | throw (IO.userError "managed MCP provider contract: catalog size name missing")
        spawn provider advertised #[("provider", .str provider), ("size", .str advertised)]
    spawn "leanci" "2xlarge" #[("provider", .str "leanci"), ("cpu", .nat 32), ("ram_gb", .nat 96)]
    spawn "leanci" "2xlarge" #[("provider", .str "leanci"), ("cpu", .nat 32)]
    spawn "leanci" "lean-24vcpu" #[("provider", .str "leanci"), ("ram_gb", .nat 96)]
    spawn "leanci" "xlarge" #[("provider", .str "leanci"), ("cpu", .nat 8), ("ram_gb", .nat 32)]
    spawn "leanci" "arm64-large" #[("provider", .str "leanci"), ("cpu", .nat 8), ("ram_gb", .nat 32), ("arch", .str "aarch64")]
    check (exceptStrEq (resolveManagedSpawnSize "leanci" (.obj #[("size", .str "arm64-large"), ("arch", .str "x86_64")])) (.error "managed_size_arch_mismatch"))
      "explicit size/arch mismatch must be rejected"
    spawn "colab" "t4" #[("provider", .str "colab"), ("size", .str "t4")]
    for (target, provider, size) in #[
        ("auto-managed", "leanci", "small"), ("auto-managed:large", "leanci", "large"),
        ("auto-managed:boat", "boat", "small"), ("auto-managed:boat:xlarge", "boat", "xlarge"),
        ("auto-managed:leanci:2xlarge", "leanci", "2xlarge"), ("auto-managed:colab:t4", "colab", "t4")] do
      let args : OrbBin.Json.JVal := .obj #[("title", .str "provider contract child"),
        ("remote_node_id", .str target), ("managed_ttl_minutes", .nat 60)]
      let before := (← rented.get).size
      let reply ← call provider "start_mission" args
      let result := resultOf reply
      let some child := result.fieldStr? "mission_id"
        | throw (IO.userError s!"managed MCP provider contract: start {target} failed: {OrbBin.Json.renderCompact reply}")
      let machineId := (((result.fieldStr? "remote_node_id").getD "").drop 8).toString
      let some (machine, _) ← getManagedMachine? mc machineId
        | throw (IO.userError "managed MCP provider contract: child machine missing")
      check (machine.provider == provider && machine.size == size && machine.ownerMission == child &&
        machine.ownerUserId == user.id && machine.requestedByMissionId == claims.missionId &&
        result.fieldBool? "managed_machine_reused" != some true && (← rented.get).size == before + 1 &&
        (← rented.get).back? == some (provider, size)) s!"{target} must rent and assign the requested provider and size"
      if target.startsWith "auto-managed:" && provider != "boat" &&
          (target.startsWith "auto-managed:leanci" || target.startsWith "auto-managed:colab") then
        let .ok _ ← execParamQuery core.missionsDb "UPDATE missions SET status='completed' WHERE id=?1;" #[child]
          | throw (IO.userError "managed MCP provider contract: completed child fixture failed")
        let .ok _ ← execParamQuery mc.db
            "UPDATE managed_machines SET expires_at_sec=?2,last_poll_sec=?3 WHERE id=?1;"
            #[machineId, s!"{now + 3600}", s!"{now}"]
          | throw (IO.userError "managed MCP provider contract: reusable machine fixture failed")
        let .ok () ← setUserManagedPref mc user.id provider false "contract-opt-out"
          | throw (IO.userError "managed MCP provider contract: opt-out fixture failed")
        let blocked ← call provider "start_mission" args
        let some (unchanged, _) ← getManagedMachine? mc machineId
          | throw (IO.userError "managed MCP provider contract: reusable machine disappeared")
        check (denied blocked && unchanged.ownerMission == child && (← rented.get).size == before + 1)
          s!"{provider} opt-out must deny start before claiming an eligible reusable machine"
        let .ok () ← setUserManagedPref mc user.id provider true "contract-re-opt-in"
          | throw (IO.userError "managed MCP provider contract: re-opt-in fixture failed")
        let reused ← call provider "start_mission" args
        let reusedResult := resultOf reused
        let some (reassigned, _) ← getManagedMachine? mc machineId
          | throw (IO.userError "managed MCP provider contract: reused machine disappeared")
        check (reusedResult.fieldBool? "managed_machine_reused" == some true &&
          reusedResult.fieldStr? "remote_node_id" == some s!"managed-{machineId}" &&
          reusedResult.fieldStr? "mission_id" == some reassigned.ownerMission &&
          reassigned.ownerMission != child && reassigned.provider == provider && reassigned.size == size &&
          (← rented.get).size == before + 1) s!"re-opted-in {provider} must reuse the same eligible provider and size without renting"
    -- Instance default lean.ci (with SANDBOXED_MANAGED_DEFAULT_PROVIDER unset) and fallback to boat.
    -- Each call below has exactly one configured provider (the mock), so the other one "cannot take it".
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_MANAGED_DEFAULT_PROVIDER"
    try
      let fallbackOf (reply : OrbBin.Json.JVal) := ((resultOf reply).field? "provider_fallback").getD .null
      let lease : Array (String × OrbBin.Json.JVal) := #[("ttl_minutes", .nat 60)]
      let beforeDefault := (← rented.get).size
      let onDefault ← call "leanci" "spawn_managed_machine" (.obj lease)
      let defaultId := ((resultOf onDefault).fieldStr? "id").getD ""
      check ((resultOf onDefault).fieldStr? "provider" == some "leanci" &&
        fallbackOf onDefault == .null &&
        (← rented.get).size == beforeDefault + 1 && (← rented.get).back? == some ("leanci", "small"))
        s!"an unnamed spawn uses the instance default: {OrbBin.Json.renderCompact onDefault}"
      -- When lean.ci's supportsExtend flips true (via lifecycle.extend discovery),
      -- list_managed_machines and extend_managed_machine reflect it immediately.
      let extCalls ← IO.mkRef (0 : Nat)
      let extEnabled ← IO.mkRef false
      let extProvider : ManagedProvider.Provider := { ManagedProvisioningTests.mockPolicyProvider mc "leanci" with
        supportsExtend := extEnabled.get
        quoteCents := fun _ _ => .ok 0
        extend := fun _ _ => do extCalls.modify (· + 1); return .ok ()
      }
      let extCall (tool : String) (args : OrbBin.Json.JVal) : IO OrbBin.Json.JVal := do
        let raw ← dispatchMcpToolCall core (some mc) none none fleet root claims tool args now none (some (extProvider, cfg))
        return (OrbBin.Json.parse raw).toOption.getD .null
      let leanciSupportsExtendOf (reply : OrbBin.Json.JVal) : Option Bool :=
        (((resultOf reply).fieldArr? "providers").getD #[]).find?
          (·.fieldStr? "provider" == some "leanci") |>.bind (·.fieldBool? "supports_extend")
      let catOff ← extCall "list_managed_machines" (.obj #[])
      let extOff ← extCall "extend_managed_machine"
        (.obj #[("machine_id", .str defaultId), ("ttl_minutes", .nat 5), ("idempotency_key", .str "leanci-ext-off")])
      extEnabled.set true
      let catOn ← extCall "list_managed_machines" (.obj #[])
      let extOn ← extCall "extend_managed_machine"
        (.obj #[("machine_id", .str defaultId), ("ttl_minutes", .nat 5), ("idempotency_key", .str "leanci-ext-on")])
      check (leanciSupportsExtendOf catOff == some false &&
        extOff.fieldBool? "ok" == some false &&
        ((OrbBin.Json.renderCompact extOff).splitOn "managed_provider_extend_unsupported").length >= 2 &&
        leanciSupportsExtendOf catOn == some true &&
        extOn.fieldBool? "ok" == some true && (← extCalls.get) == 1)
        s!"lean.ci supports_extend and extend_managed_machine follow provider.supportsExtend: off={OrbBin.Json.renderCompact extOff} on={OrbBin.Json.renderCompact extOn}"
      let moved ← call "boat" "spawn_managed_machine" (.obj lease)
      check ((resultOf moved).fieldStr? "provider" == some "boat" &&
        (fallbackOf moved).fieldStr? "from" == some "leanci" && (fallbackOf moved).fieldStr? "to" == some "boat" &&
        (fallbackOf moved).fieldStr? "reason" == some "managed_provider_unavailable" &&
        (← rented.get).size == beforeDefault + 2 && (← rented.get).back? == some ("boat", "small"))
        s!"an unnamed spawn falls back to boat and says why: {OrbBin.Json.renderCompact moved}"
      let started ← call "boat" "start_mission" (.obj #[("title", .str "fallback child"),
        ("remote_node_id", .str "auto-managed:large"), ("managed_ttl_minutes", .nat 60)])
      check ((fallbackOf started).fieldStr? "from" == some "leanci" && (fallbackOf started).fieldStr? "to" == some "boat" &&
        (← rented.get).size == beforeDefault + 3 && (← rented.get).back? == some ("boat", "large"))
        s!"auto-managed:<size> falls back with the same size name: {OrbBin.Json.renderCompact started}"
      let named ← call "boat" "spawn_managed_machine" (.obj (#[("provider", OrbBin.Json.JVal.str "leanci")] ++ lease))
      let namedStart ← call "boat" "start_mission" (.obj #[("title", .str "named child"),
        ("remote_node_id", .str "auto-managed:leanci:small"), ("managed_ttl_minutes", .nat 60)])
      check (((resultOf named).fieldStr? "id").isNone && ((resultOf namedStart).fieldStr? "mission_id").isNone &&
        (← rented.get).size == beforeDefault + 3)
        s!"a named provider is never replaced: {OrbBin.Json.renderCompact named} {OrbBin.Json.renderCompact namedStart}"
      let unsized ← call "boat" "spawn_managed_machine" (.obj (#[("size", OrbBin.Json.JVal.str "2xlarge")] ++ lease))
      check (((resultOf unsized).fieldStr? "id").isNone && (← rented.get).size == beforeDefault + 3)
        s!"a size the fallback does not offer is not moved: {OrbBin.Json.renderCompact unsized}"
      let .ok () ← setUserManagedPref mc user.id "leanci" false "fallback-opt-out"
        | throw (IO.userError "managed MCP provider contract: fallback opt-out fixture failed")
      let optedOut ← call "boat" "spawn_managed_machine" (.obj lease)
      check ((resultOf optedOut).fieldStr? "provider" == some "boat" &&
        (fallbackOf optedOut).fieldStr? "reason" == some "provider_disabled_for_user" &&
        (← rented.get).size == beforeDefault + 4)
        s!"a default the user has not enabled falls back to boat: {OrbBin.Json.renderCompact optedOut}"
      -- The instance cap on lean.ci machines: unnamed moves to boat, named is refused.
      let .ok () ← setUserManagedPref mc user.id "leanci" true "cap-opt-in"
        | throw (IO.userError "managed MCP provider contract: cap opt-in fixture failed")
      OrbBin.PosixExt.setenvVar "SANDBOXED_MANAGED_LEANCI_MAX_CONCURRENT" "1"
      let capped ← call "boat" "spawn_managed_machine" (.obj lease)
      let cappedNamed ← call "leanci" "spawn_managed_machine" (.obj (#[("provider", OrbBin.Json.JVal.str "leanci")] ++ lease))
      let cappedOnly ← call "leanci" "spawn_managed_machine" (.obj lease)
      let refusedBy (reply : OrbBin.Json.JVal) (code : String) :=
        ((resultOf reply).fieldStr? "id").isNone && ((OrbBin.Json.renderCompact reply).splitOn code).length > 1
      check ((resultOf capped).fieldStr? "provider" == some "boat" &&
        (fallbackOf capped).fieldStr? "reason" == some "default_provider_at_capacity" &&
        refusedBy cappedNamed "provider_concurrency_limit_reached" &&
        refusedBy cappedOnly "provider_concurrency_limit_reached" && (← rented.get).size == beforeDefault + 5)
        s!"at the lean.ci cap an unnamed spawn moves to boat and a named one is refused: {OrbBin.Json.renderCompact capped} {OrbBin.Json.renderCompact cappedNamed} {OrbBin.Json.renderCompact cappedOnly}"
      -- A member holds at most the configured number of machines, whatever the provider.
      OrbBin.PosixExt.setenvVar "SANDBOXED_MANAGED_MEMBER_MAX_MACHINES" "2"
      let overLimit ← call "boat" "spawn_managed_machine" (.obj (#[("provider", OrbBin.Json.JVal.str "boat")] ++ lease))
      check (refusedBy overLimit "managed_user_machine_limit_reached" && (← rented.get).size == beforeDefault + 5)
        s!"a member over the machine limit is refused: {OrbBin.Json.renderCompact overLimit}"
    finally
      OrbBin.PosixExt.unsetenvVar "SANDBOXED_MANAGED_DEFAULT_PROVIDER"
  finally
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_MANAGED_LEANCI_MAX_CONCURRENT"
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_MANAGED_MEMBER_MAX_MACHINES"
    closeManagedComputeStore mc
    closeCoreStore core

def runR2bRound2Extras (store : CoreStore) (appSt : CoreAppState) (validJwt fixtureAdminId : String) (nowSec : UInt64) : IO UInt32 := do
  -- Same-boot orphan mission cleanup: if a mission row is deleted while an intent/lease exists at the current boot,
  -- `recoverDispatchLeases` rolls back the orphaned reservation so the track is never wedged.
  let .ok () ← releaseDispatchTrackLease store "rsv-post-crash" "t5b"
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: release rsv-post-crash failed"; return 1
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO dispatch_lease_intents(reservation_id,mission_id,project_slug,track,repo,authority_mode,reserved_disk_gib,phase,boot_epoch,created_at,updated_at) VALUES('rsv-ghost','m-deleted-ghost','orb','r2-track','Th0rgal/orb','writer',4,'active',2,'t5c','t5c');" #[]
  let _ ← execParamQuery store.projectsDb
    "INSERT INTO project_track_leases(project_slug,track,reservation_id,mission_id,repo,authority_mode,phase,boot_epoch,updated_at) VALUES('orb','r2-track','rsv-ghost','m-deleted-ghost','Th0rgal/orb','writer','active',2,'t5c');" #[]
  let .ok () ← recoverDispatchLeases store.missionsDb store.projectsDb 2
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: ghost-mission recoverDispatchLeases failed"; return 1
  let .ok () ← acquireDispatchTrackLease store {
    reservationId := "rsv-after-ghost", missionId := "m-w1", projectSlug := "orb",
    track := "r2-track", repo := "Th0rgal/orb", authorityMode := "writer",
    reservedDiskGib := 3, bootEpoch := 2, nowAt := "t5d"
  } | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: ghost mission wedged track lease"; return 1
  -- Duplicate caller-supplied mission `id` on `POST /api/control/missions` returns 409 without deleting or overwriting `m-w1`
  let dupCreateBody := "{\"id\":\"m-w1\",\"title\":\"Attempt overwrite\",\"project\":\"orb\",\"track\":\"r2-track\",\"repo\":\"Th0rgal/orb\",\"writer\":true}"
  let dupCreateRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {dupCreateBody.utf8ByteSize}\r\n\r\n{dupCreateBody}".toUTF8
  let .ok dupCreateReq := parseRequest dupCreateRaw none | do closeCoreStore store; return 1
  let .ok dupCreateResp ← dispatchCoreRequest appSt dupCreateReq nowSec | do closeCoreStore store; return 1
  let mW1Rows ← execParamQuery store.missionsDb "SELECT title,tags FROM missions WHERE id='m-w1';" #[]
  let .ok mW1Rs := mW1Rows
    | do closeCoreStore store; IO.eprintln "[orb-core-test] FAIL: duplicate POST /api/control/missions deleted existing m-w1"; return 1
  let mW1Title := (mW1Rs[1]?.bind (·[0]?)).getD ""
  let mW1Tags := (mW1Rs[1]?.bind (·[1]?)).getD ""
  if dupCreateResp.status != 409 || mW1Title == "Attempt overwrite" || (mW1Tags.splitOn "disk-gib:3").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: duplicate mission id guard or lease tags projection failed: status={dupCreateResp.status} title={mW1Title} tags={mW1Tags}"
    return 1
  -- Cross-project repository/PR writer split-brain (`SM-08`): `m-w1` holds active writer lease on `Th0rgal/orb` under `orb`;
  -- a writer under a different project (`other-proj`) targeting the same `Th0rgal/orb` MUST fail with `repo_writer_conflict:m-w1` (HTTP 409),
  -- while a `readonly` consultant on the same repo under `other-proj` succeeds!
  let crossProjConflictBody := "{\"id\":\"m-cross-proj-w\",\"title\":\"Cross-project PR writer\",\"project\":\"other-proj\",\"track\":\"t-other\",\"github_pr\":\"Th0rgal/orb\",\"writer\":true}"
  let crossProjConflictRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {crossProjConflictBody.utf8ByteSize}\r\n\r\n{crossProjConflictBody}".toUTF8
  let .ok crossProjConflictReq := parseRequest crossProjConflictRaw none | do closeCoreStore store; return 1
  let .ok crossProjConflictResp ← dispatchCoreRequest appSt crossProjConflictReq nowSec | do closeCoreStore store; return 1
  let crossProjConflictStr := String.fromUTF8! crossProjConflictResp.body
  if crossProjConflictResp.status != 409 || (crossProjConflictStr.splitOn "repo_writer_conflict:m-w1").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cross-project repo writer split-brain not blocked: status={crossProjConflictResp.status} body={crossProjConflictStr}"
    return 1
  let crossProjRoBody := "{\"id\":\"m-cross-proj-ro\",\"title\":\"Cross-project readonly\",\"project\":\"other-proj\",\"track\":\"t-other-ro\",\"github_pr\":\"Th0rgal/orb\",\"writer\":false,\"estimated_disk_gib\":2,\"tags\":[\"custom:keep-me\"]}"
  let crossProjRoRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {crossProjRoBody.utf8ByteSize}\r\n\r\n{crossProjRoBody}".toUTF8
  let .ok crossProjRoReq := parseRequest crossProjRoRaw none | do closeCoreStore store; return 1
  let .ok crossProjRoResp ← dispatchCoreRequest appSt crossProjRoReq nowSec | do closeCoreStore store; return 1
  if crossProjRoResp.status != 201 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: cross-project readonly mission rejected: status={crossProjRoResp.status}"
    return 1
  -- Verify custom non-system tag (`custom:keep-me`) survives lease acquisition and release
  let roTagRows ← execParamQuery store.missionsDb "SELECT tags FROM missions WHERE id='m-cross-proj-ro';" #[]
  let roTags := match roTagRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if (roTags.splitOn "custom:keep-me").length != 2 || (roTags.splitOn "disk-gib:2").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: custom mission tag lost on lease acquisition: {roTags}"
    return 1
  -- 64-bit wraparound disk-budget bypass (`2^34 + 1 = 17179869185`) MUST fail closed on both HTTP (`400`) and store (`invalid_reserved_disk_gib`)!
  let wrapDiskBody := "{\"id\":\"m-disk-wrap\",\"title\":\"Disk wrap\",\"project\":\"other-proj\",\"track\":\"t-wrap\",\"estimated_disk_gib\":17179869185,\"writer\":false}"
  let wrapDiskRaw := s!"POST /api/control/missions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {wrapDiskBody.utf8ByteSize}\r\n\r\n{wrapDiskBody}".toUTF8
  let .ok wrapDiskReq := parseRequest wrapDiskRaw none | do closeCoreStore store; return 1
  let .ok wrapDiskResp ← dispatchCoreRequest appSt wrapDiskReq nowSec | do closeCoreStore store; return 1
  let wrapStoreLease ← acquireDispatchTrackLease store {
    reservationId := "rsv-wrap-direct", missionId := "m-cross-proj-ro", projectSlug := "other-proj",
    track := "t-wrap-2", repo := "", authorityMode := "readonly",
    reservedDiskGib := 17179869185, bootEpoch := 2, nowAt := "t5e"
  }
  if wrapDiskResp.status != 400 || wrapStoreLease.isOk then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: 64-bit disk wraparound was not rejected: http={wrapDiskResp.status}"
    return 1

  -- Remote replay rollback & `ashur` `9409f9a9` consecutive `ENOSPC` regression suite:
  -- 1. Create mission `m-ashur-9409f9a9` and arm a scheduled-origin `RemoteWait` (`failed_job_id = "job-origin-0"`, `scheduled_origin_job_id = "job-origin-0"`).
  let .ok () ← upsertMission store {
    id := "m-ashur-9409f9a9", title := "evm.fast (claude takeover)", status := "interrupted",
    ownerUserId := fixtureAdminId,
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    project := "evm-fast", updatedAt := "t-w0", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let armBody := "{\"node_id\":\"ashur\",\"failed_job_id\":\"job-origin-0\",\"scheduled_origin_job_id\":\"job-origin-0\",\"max_retries\":10,\"terminal_reason\":\"usage_limit_wait\"}"
  let armRaw := s!"POST /api/control/missions/m-ashur-9409f9a9/remote-wait HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {armBody.utf8ByteSize}\r\n\r\n{armBody}".toUTF8
  let .ok armReq := parseRequest armRaw none | do closeCoreStore store; return 1
  let .ok armResp ← dispatchCoreRequest appSt armReq nowSec | do closeCoreStore store; return 1
  if armResp.status != 200 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: arm remote-wait failed: {armResp.status}"
    return 1

  -- 2. Retry #1 hits HTTP 500 `ENOSPC` pre-dispatch (`dispatch_outcome = 1`, `has_recovery_handle = 0`, `scheduled_origin = true`, `candidate_job_id = "job-enospc-1"`):
  --    MUST roll `pending -> interrupted` (`usage_limit_wait`), restore `scheduled_remote_job_id = "job-origin-0"`, and advance `failed_job_id = "job-enospc-1"` (`retries = 1`).
  let rep1Body := "{\"node_id\":\"ashur\",\"candidate_job_id\":\"job-enospc-1\",\"scheduled_origin\":true,\"dispatch_outcome\":1,\"has_recovery_handle\":0,\"retry_fits_deadline\":1}"
  let rep1Raw := s!"POST /api/control/missions/m-ashur-9409f9a9/remote-replay HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {rep1Body.utf8ByteSize}\r\n\r\n{rep1Body}".toUTF8
  let .ok rep1Req := parseRequest rep1Raw none | do closeCoreStore store; return 1
  let .ok rep1Resp ← dispatchCoreRequest appSt rep1Req nowSec | do closeCoreStore store; return 1
  let rep1Str := String.fromUTF8! rep1Resp.body
  if rep1Resp.status != 200 ||
     (rep1Str.splitOn "\"action\":4").length != 2 ||
     (rep1Str.splitOn "\"status\":\"waiting_rate_limit\"").length != 2 ||
     (rep1Str.splitOn "\"scheduled_remote_job_id\":\"job-origin-0\"").length != 2 ||
     (rep1Str.splitOn "\"failed_job_id\":\"job-enospc-1\"").length != 2 ||
     (rep1Str.splitOn "\"retries\":1").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: ENOSPC retry #1 rollback mismatch ({rep1Resp.status}): {rep1Str}"
    return 1

  -- 3. Retry #2 also hits HTTP 500 `ENOSPC` (`candidate_job_id = "job-enospc-2"`):
  --    MUST NOT fail with `400 scheduled_recovery_missing_remote_job` or `409 scheduled_recovery_superseded`!
  let rep2Body := "{\"node_id\":\"ashur\",\"candidate_job_id\":\"job-enospc-2\",\"scheduled_origin\":true,\"dispatch_outcome\":1,\"has_recovery_handle\":0,\"retry_fits_deadline\":1}"
  let rep2Raw := s!"POST /api/control/missions/m-ashur-9409f9a9/remote-replay HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {rep2Body.utf8ByteSize}\r\n\r\n{rep2Body}".toUTF8
  let .ok rep2Req := parseRequest rep2Raw none | do closeCoreStore store; return 1
  let .ok rep2Resp ← dispatchCoreRequest appSt rep2Req nowSec | do closeCoreStore store; return 1
  let rep2Str := String.fromUTF8! rep2Resp.body
  if rep2Resp.status != 200 ||
     (rep2Str.splitOn "\"action\":4").length != 2 ||
     (rep2Str.splitOn "\"scheduled_remote_job_id\":\"job-origin-0\"").length != 2 ||
     (rep2Str.splitOn "\"failed_job_id\":\"job-enospc-2\"").length != 2 ||
     (rep2Str.splitOn "\"retries\":2").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: ENOSPC retry #2 rollback mismatch ({rep2Resp.status}): {rep2Str}"
    return 1

  -- 4. Retry #3 succeeds after disk recovery on `ashur` (`dispatch_outcome = 0`, `candidate_job_id = "job-ok-3"`):
  --    MUST transition to `active` (`action = 3`), clear `mission_remote_waits`, and record a live `running` run!
  let rep3Body := "{\"node_id\":\"ashur\",\"candidate_job_id\":\"job-ok-3\",\"scheduled_origin\":true,\"dispatch_outcome\":0,\"has_recovery_handle\":1,\"retry_fits_deadline\":1}"
  let rep3Raw := s!"POST /api/control/missions/m-ashur-9409f9a9/remote-replay HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {rep3Body.utf8ByteSize}\r\n\r\n{rep3Body}".toUTF8
  let .ok rep3Req := parseRequest rep3Raw none | do closeCoreStore store; return 1
  let .ok rep3Resp ← dispatchCoreRequest appSt rep3Req nowSec | do closeCoreStore store; return 1
  let rep3Str := String.fromUTF8! rep3Resp.body
  if rep3Resp.status != 200 ||
     (rep3Str.splitOn "\"action\":3").length != 2 ||
     (rep3Str.splitOn "\"status\":\"active\"").length != 2 ||
     (rep3Str.splitOn "\"wait_active\":false").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: ENOSPC retry #3 resume mismatch ({rep3Resp.status}): {rep3Str}"
    return 1

  -- 5. Manual user resume supersession fence (`verifyRemoteReplaySupersession`):
  --    When a manual resume advances `placement_job_id` with a non-`remote_dispatch_failed` run,
  --    `POST /api/control/missions/:id/remote-replay` MUST return `409 scheduled_recovery_superseded` and clear the stale wait!
  let .ok () ← upsertMission store {
    id := "m-manual-sup", title := "Manual Supersession Test", status := "waiting_rate_limit",
    ownerUserId := fixtureAdminId,
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    updatedAt := "t-sup0", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let .ok () ← armRemoteMissionWait store "m-manual-sup" "ashur" "job-wait-1" "job-wait-1" 10 0 "usage_limit_wait" "t-sup1"
    | do closeCoreStore store; return 1
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET placement_job_id='job-manual-2' WHERE id='m-manual-sup';" #[]
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at) VALUES('run-manual-2','m-manual-sup',2,'terminal','completed','job-manual-2','t-sup2');" #[]
  let supBody := "{\"node_id\":\"ashur\",\"candidate_job_id\":\"job-stale-replay\",\"scheduled_origin\":true,\"dispatch_outcome\":0}"
  let supRaw := s!"POST /api/control/missions/m-manual-sup/remote-replay HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Length: {supBody.utf8ByteSize}\r\n\r\n{supBody}".toUTF8
  let .ok supReq := parseRequest supRaw none | do closeCoreStore store; return 1
  let .ok supResp ← dispatchCoreRequest appSt supReq nowSec | do closeCoreStore store; return 1
  if supResp.status != 409 || ((String.fromUTF8! supResp.body).splitOn "scheduled_recovery_superseded").length != 2 then
    closeCoreStore store
    IO.eprintln s!"[orb-core-test] FAIL: manual resume did not supersede remote-replay ({supResp.status})"
    return 1

  -- 6. `restoreMissionStatus` `StickyFence` on `acknowledged` & live-run protection:
  let .ok () ← upsertMission store {
    id := "m-rb-ack", title := "Archived Mission", status := "acknowledged",
     backend := "codex", modelOverride := "gpt-6.1-sol", modelEffort := "", workingDirectory := store.rootDir,
    updatedAt := "t-rb0", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let .ok ackRb ← restoreMissionStatus store "m-rb-ack" "interrupted" "usage_limit_wait" "t-rb1"
    | do closeCoreStore store; return 1
  if ackRb then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: restoreMissionStatus un-archived acknowledged mission"
    return 1
  let .ok () ← upsertMission store {
    id := "m-rb-pend", title := "Pending Pre-Dispatch", status := "pending",
    backend := "codex", modelOverride := "", modelEffort := "", workingDirectory := store.rootDir,
    updatedAt := "t-rb0", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let .ok pendRb ← restoreMissionStatus store "m-rb-pend" "interrupted" "usage_limit_wait" "t-rb2"
    | do closeCoreStore store; return 1
  if !pendRb then
    closeCoreStore store
    IO.eprintln "[orb-core-test] FAIL: restoreMissionStatus failed to roll back pending -> interrupted"
    return 1
  return 0

def runPostCrashAndReconcileExtras (store : CoreStore) (tmpRoot : String) : IO UInt32 := do
  -- Seed one crash-stranded `pending` mission (`m-crash-pend`, latest run `remote_dispatch_failed`) and one legitimate `deferred_goal` `pending` mission (`m-deferred-pend`) before closing `store`:
  let .ok () ← upsertMission store {
    id := "m-crash-pend", title := "Crash Stranded Pending", status := "pending",
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := tmpRoot,
    updatedAt := "t-cp0", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET terminal_reason='usage_limit_wait' WHERE id='m-crash-pend';" #[]
  let _ ← execParamQuery store.missionsDb
    "INSERT INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at) VALUES('run-cp-1','m-crash-pend',1,'terminal','remote_dispatch_failed','job-cp-1','t-cp1');" #[]
  let .ok () ← upsertMission store {
    id := "m-deferred-pend", title := "Deferred Goal Pending", status := "pending",
    backend := "claude", modelOverride := "", modelEffort := "", workingDirectory := tmpRoot,
    updatedAt := "t-dp0", totalCostCents := 0
  } | do closeCoreStore store; return 1
  let _ ← execParamQuery store.missionsDb
    "UPDATE missions SET deferred_goal='run after dependency',terminal_reason='remote_dispatch_failed' WHERE id='m-deferred-pend';" #[]
  let _ ← enqueueStructuredFollowup store "core" "q-boot1-inflight" "m-r3c-local" "claimed before crash" "desktop" "t-qb1"
  let _ ← stepQueueItem store "core" "q-boot1-inflight" 0 "1" s!"{store.bootEpoch}" "0" "t-qb2"
  let _ ← enqueueStructuredFollowup store "core" "q-boot1-delivered" "m-r3c-local" "delivered before crash" "desktop" "t-qd1"
  let _ ← stepQueueItem store "core" "q-boot1-delivered" 0 "1" s!"{store.bootEpoch}" "0" "t-qd2"
  let _ ← stepQueueItem store "core" "q-boot1-delivered" 1 "1" s!"{store.bootEpoch}" "77" "t-qd3"

  closeCoreStore store
  -- Re-opening `openCoreStore tmpRoot` MUST auto-increment persistent `bootEpoch` (`1 -> 2`), recover stale boot-1 leases,
  -- heal `m-crash-pend` (`pending -> waiting_rate_limit` with `usage_limit_wait`), preserve `m-deferred-pend` (`pending`),
  -- and convert boot-1 claimed `q-boot1-inflight` into `crash_tombstone` (`phase=3`) via `outboxCrashReconcileStep`!
  let .ok storeBoot2 ← openCoreStore tmpRoot
    | do IO.eprintln "[orb-core-test] FAIL: second openCoreStore failed"; return 1
  if storeBoot2.bootEpoch != 2 then
    closeCoreStore storeBoot2
    IO.eprintln s!"[orb-core-test] FAIL: expected persistent bootEpoch=2 on reopen, got {storeBoot2.bootEpoch}"
    return 1
  let cpRows ← execParamQuery storeBoot2.missionsDb "SELECT status,COALESCE(terminal_reason,'') FROM missions WHERE id='m-crash-pend';" #[]
  let dpRows ← execParamQuery storeBoot2.missionsDb "SELECT status FROM missions WHERE id='m-deferred-pend';" #[]
  let qtRows ← execParamQuery storeBoot2.missionsDb "SELECT phase,state FROM remote_message_queue WHERE message_id='q-boot1-inflight';" #[]
  let cpStatus := match cpRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let cpReason := match cpRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  let dpStatus := match dpRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let qtPhase := match qtRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  let qtState := match qtRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
  if cpStatus != "waiting_rate_limit" || cpReason != "usage_limit_wait" || dpStatus != "pending" ||
     qtPhase != "3" || qtState != "crash_tombstone" then
    closeCoreStore storeBoot2
    IO.eprintln s!"[orb-core-test] FAIL: startup reconcile mismatch: cp=({cpStatus},{cpReason}) dp={dpStatus} qt=({qtPhase},{qtState})"
    return 1
  -- Verify restart durability: accepted id (`q-boot1-delivered`) is preserved (never overwritten/re-inserted) across restart,
  -- delivered & crash tombstone rows cannot be re-claimed or edited without operator requeue,
  -- and `mission_supervision` `bg_wait_arms` survived restart without zeroing!
  let dupAfterBoot ← enqueueStructuredFollowup storeBoot2 "core" "q-boot1-delivered" "m-r3c-local" "replay after restart" "desktop" "t-qd4"
  let reclaimDeliveredAfterBoot ← stepQueueItem storeBoot2 "core" "q-boot1-delivered" 0 "2" s!"{storeBoot2.bootEpoch}" "0" "t-qd5"
  let reclaimTombstoneAfterBoot ← stepQueueItem storeBoot2 "core" "q-boot1-inflight" 0 "2" s!"{storeBoot2.bootEpoch}" "0" "t-qb3"
  let editTombstoneAfterBoot ← stepQueueItem storeBoot2 "core" "q-boot1-inflight" 6 "2" s!"{storeBoot2.bootEpoch}" "0" "t-qb4" 0 0 "tampered"
  let .ok (bgBoot2, _) ← readSupervision storeBoot2 "m-r3d-place"
    | do closeCoreStore storeBoot2; IO.eprintln "[orb-core-test] FAIL: readSupervision boot2 failed"; return 1
  let sameDupContent := match dupAfterBoot with | .ok c => c == "delivered before crash" | .error _ => false
  let rejDelivered := match reclaimDeliveredAfterBoot with | .ok (.rejected _) => true | _ => false
  let rejTombstone := match reclaimTombstoneAfterBoot with | .ok (.rejected _) => true | _ => false
  let rejEditTombstone := match editTombstoneAfterBoot with | .ok (.rejected _) => true | _ => false
  if !sameDupContent || !rejDelivered || !rejTombstone || !rejEditTombstone || bgBoot2 == 0 then
    closeCoreStore storeBoot2
    IO.eprintln s!"[orb-core-test] FAIL: restart durability failed: sameDupContent={sameDupContent} rejD={rejDelivered} rejT={rejTombstone} rejEditT={rejEditTombstone} bgBoot2={bgBoot2}"
    return 1
  let bgStatusRows ← execParamQuery storeBoot2.missionsDb "SELECT status FROM missions WHERE id='m-r3d-place';" #[]
  let bgStatus := match bgStatusRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
  if bgStatus != "interrupted" then
    closeCoreStore storeBoot2
    IO.eprintln s!"[orb-core-test] FAIL: undurable waiting_background survived restart as {bgStatus}"
    return 1
  closeCoreStore storeBoot2
  return 0

def sendTestHttp
    (appSt : CoreAppState) (validJwt method target body : String) (nowSec : UInt64) :
    IO (Except String (Nat × String)) := do
  let raw :=
    if body.isEmpty then
      s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\n\r\n".toUTF8
    else
      s!"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {validJwt}\r\nContent-Type: application/json\r\nContent-Length: {body.utf8ByteSize}\r\n\r\n{body}".toUTF8
  let .ok req := parseRequest raw none | return .error s!"parseRequest failed for {method} {target}"
  let .ok resp ← dispatchCoreRequest appSt req nowSec | return .error s!"dispatch failed for {method} {target}"
  return .ok (resp.status, String.fromUTF8! resp.body)

end OrbCore.SelfTest
