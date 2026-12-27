import Lake
open System Lake DSL

package «orb-core» where
  version := v!"0.7.10"
  leanOptions := #[
    ⟨`autoImplicit, false⟩,
    ⟨`warningAsError, true⟩
  ]

-- These libraries are needed by the final executable link. Putting the flags
-- on the package also marks every library module as having a custom linker
-- configuration, preventing turbo-lean from reusing its verified Lake trace.

require «orb-spec» from ".."
require «orb-net-leaf» from "../OrbNetLeaf"
require «orb-bin» from "../OrbBin"
require «orb-node» from "../OrbNode"

target orb_core_sqlite_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_core_sqlite.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_core_sqlite.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liborb_core_sqlite pkg := do
  let shimO ← orb_core_sqlite_o.fetch
  let name := nameToStaticLib "orb_core_sqlite"
  buildStaticLib (pkg.staticLibDir / name) #[shimO]

-- Files the library embeds with `include_str`. Declared as inputs inside the package so
-- turbo-lean can verify, cache and reuse the embedding modules and everything importing them.
input_file embeddedAntigravityGoalSettings where
  path := "OrbCore/antigravity_goal_settings.json"
  text := true

input_file embeddedAntigravityWorkspaceTurn where
  path := "OrbCore/antigravity_workspace_turn.py"
  text := true

input_file embeddedBitwardenEdit where
  path := "OrbCore/bitwarden_edit.py"
  text := true

input_file embeddedAnswerRecovery where
  path := "OrbCore/answer_recovery.sql"
  text := true

input_file embeddedCurrentBubble where
  path := "OrbCore/current_bubble.sql"
  text := true

input_file embeddedNativeDirectChildIds where
  path := "OrbCore/native_direct_child_ids.sql"
  text := true

input_file embeddedNativeDirectChild where
  path := "OrbCore/native_direct_child.sql"
  text := true

input_file embeddedNativeGoalPlacement where
  path := "OrbCore/native_goal_placement.sql"
  text := true

input_file embeddedNativeSharedWorkspace where
  path := "OrbCore/native_shared_workspace.sql"
  text := true

input_file embeddedResumeRemoteGoal where
  path := "OrbCore/resume_remote_goal.sql"
  text := true

input_file embeddedPiOrbExtensionIndex where
  path := "pi/orb-extension/index.ts"
  text := true

@[default_target]
lean_lib «OrbCore» where
  roots := #[`OrbCore]
  precompileModules := false
  needs := #[embeddedAntigravityGoalSettings, embeddedAntigravityWorkspaceTurn, embeddedBitwardenEdit, embeddedCurrentBubble, embeddedAnswerRecovery, embeddedNativeDirectChildIds, embeddedNativeDirectChild, embeddedNativeGoalPlacement, embeddedNativeSharedWorkspace, embeddedResumeRemoteGoal, embeddedPiOrbExtensionIndex]

/-- Test-only modules, compiled with clang `-O0` instead of `-O3`: the generated C of
    `SelfTest` and the large `*Tests` modules dominated native build time and none of
    it ships in `orb-core`. On agent-core `SelfTest.c` took 421 s at `-O3`, 293 s at
    `-O1` and 20 s at `-O0`.
    Declared after «OrbCore» because Lake resolves a module to the last library that
    claims it. `HostTests` stays in «OrbCore»: `OrbCore.lean` imports it. -/
lean_lib «OrbCoreTests» where
  roots := #[]
  globs := #[
    .andSubmodules `OrbCore.SelfTest,
    .one `OrbCore.AccountVpnRelayTests,
    .one `OrbCore.AccountVpnSidecarTestMain,
    .one `OrbCore.AccountVpnWireGuardTests,
    .one `OrbCore.AirVpnSettingsTests,
    .one `OrbCore.ApprovalSignatureTests,
    .one `OrbCore.AutoPlacementTests,
    .one `OrbCore.CloudHttpAndWorkerTests,
    .one `OrbCore.ComputeRollupTests,
    .one `OrbCore.DevOperatorTests,
    .one `OrbCore.SessionRefreshTests,
    .one `OrbCore.DevSpendingTests,
    .one `OrbCore.FileResourcesTests,
    .one `OrbCore.ForceSlotTests,
    .one `OrbCore.HarnessProxyTests,
    .one `OrbCore.LegacyMigrationTests,
    .one `OrbCore.LocalOriginTests,
    .one `OrbCore.MacTetherTests,
    .one `OrbCore.NodeLoginSyncTests,
    .one `OrbCore.GoogleAiPlanAccountsTests,
    .one `OrbCore.MachineTransferTests,
    .one `OrbCore.MissionAttachmentsTests,
    .one `OrbCore.ManagedAccessTests,
    .one `OrbCore.ManagedAttackLeaseTests,
    .one `OrbCore.ManagedAttackTransportTests,
    .one `OrbCore.ManagedAttackPreflightTests,
    .one `OrbCore.ManagedAttackRelayTests,
    .one `OrbCore.ManagedBudgetTests,
    .one `OrbCore.ManagedColabAccountsTests,
    .one `OrbCore.ManagedHarvestTests,
    .one `OrbCore.ManagedProviderAvailabilityTests,
    .one `OrbCore.ManagedProviderColabTests,
    .one `OrbCore.ManagedProviderLeanciTests,
    .one `OrbCore.ManagedProviderSealingTests,
    .one `OrbCore.ManagedProviderTestMain,
    .one `OrbCore.ManagedProviderTests,
    .one `OrbCore.ManagedProvisioningTests,
    .one `OrbCore.ManagedResumeTests,
    .one `OrbCore.ManagedReuseTests,
    .one `OrbCore.ManagedSnapshotCatalogTests,
    .one `OrbCore.ManagedSnapshotLifecycleTests,
    .one `OrbCore.ManagedSpawnActionsTests,
    .one `OrbCore.ManagedTtlTests,
    .one `OrbCore.MissionEventsToolTests,
    .one `OrbCore.MissionSettingsTests,
    .one `OrbCore.NodeLivenessTests,
    .one `OrbCore.NodeReleaseTests,
    .one `OrbCore.PrivdNodeAuthTests,
    .one `OrbCore.ProviderContractTests,
    .one `OrbCore.ProxyRoutingTests,
    .one `OrbCore.R16aSecretTests,
    .one `OrbCore.R17Tests,
    .one `OrbCore.R18LivenessTests,
    .one `OrbCore.RemoteGoalTests,
    .one `OrbCore.RemoteProxyLeaseTests,
    .one `OrbCore.SettingsDocumentTests,
    .one `OrbCore.SettingsTransferTests,
    .one `OrbCore.Spec.SyncDelta,
    .one `OrbCore.Spec.TranscriptLattice,
    .one `OrbCore.StreamableMcpTests,
    .one `OrbCore.TenantIsolationTests,
    .one `OrbCore.TurnOutcomeTests,
    .one `OrbCore.WakeupRestartTests
  ]
  precompileModules := false
  moreLeancArgs := #["-O0"]

@[default_target]
lean_exe «orb-core» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  exeName := "orb-core"
  root := `OrbCore.CliMain
  supportInterpreter := false

@[default_target]
lean_exe «orb-core-test» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  -- The executable's root module is compiled with the executable's own flags.
  moreLeancArgs := #["-O0"]
  root := `OrbCore.SelfTest
  supportInterpreter := false

/-- Explicit private dev qualification; excluded from defaults, packages and service startup. -/
lean_exe «orb-native-read-probe» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbCore.NativeReadProbeMain
  supportInterpreter := false

/-- Credential-owner integration fixture for scripts/test_airvpn_sidecar.py. -/
lean_exe «orb-airvpn-sidecar-test» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbCore.AccountVpnSidecarTestMain
  supportInterpreter := false

/-- Focused inner loop; reuses the tests in orb-core-test without compiling Control. -/
lean_exe «orb-managed-provider-test» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbCore.ManagedProviderTestMain
  supportInterpreter := false

@[default_target]
lean_exe «orb-spec-runner» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbCore.SpecRunnerMain
  supportInterpreter := false

lean_exe «r24-focused» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `R24Focused
  supportInterpreter := false
