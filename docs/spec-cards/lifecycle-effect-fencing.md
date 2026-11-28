# Spec Card: Lifecycle Effect Fencing (`Orb.LifecycleEffectFence` / `Orb.LifecycleSpec` / `OrbCore`)

- **Repository & branch:** `Th0rgal/orb` (branch `feat/spec-w1-c2-lifecycle-effect-fencing`, Category C2: `#2176`, `#2276`, `837f5a988`, `f7bec9812`)
- **Covered files:**
  - `lean/Orb/LifecycleEffectFence.lean` (`isBusyMissionStatus`, `isArchivedMissionStatus`, `isSettledOrTerminalStatus`, `admitRemoteDispatch`, `admitLateRemoteCancel`, `admitArchiveFence`)
  - `lean/Orb/LifecycleSpec.lean` (§7 independent domain predicates, two-sided `↔` contracts, stub-rejection theorems, equivalence proofs, safety theorems, positive witnesses, and two-sided mutant regressions)
  - `lean/audit/AuditSpec.lean` & `.github/workflows/kernel-abi.yml` (direct compiler build order and axiom/declaration audit for `Orb.LifecycleEffectFence`)
  - `lean/OrbCore/OrbCore/RemoteDispatch.lean` (transactional wiring in `submitRemoteMissionTurn`, `applyLateRemoteCancelFence`, `spawnRemoteJobPoller`, `reattachActiveRemoteJobsOnStartup`, `checkRemoteArchiveFenceUnlocked`, `archiveRemoteMissionFenced`)
  - `lean/OrbCore/OrbCore/Store.lean` (`setMissionStatusFromClientCascade` archive gating via `admitArchiveFence`)
  - `lean/OrbCore/OrbCore/Control.lean` (`POST /api/control/missions/:id/status` live archive handler invoking `checkRemoteArchiveFenceUnlocked`)
  - `lean/OrbCore/OrbCore/McpGateway.lean` (`start_mission`/`consult_model` explicit `allowFreshInitialLaunch := true`; `cancel_mission` guarded via `applyLateRemoteCancelFence` and settled-status SQL fence)
  - `lean/OrbCore/OrbCore/R18LivenessTests.lean` (`testCategoryC2LifecycleFencing` end-to-end runtime regressions)
- **Intent & violation harm (1 sentence):** Prevent Category C2 lifecycle race corruption by ensuring remote dispatch never spawns a second concurrent job on an active/busy, archived, or missing mission or mismatched generation (`#2276`), late remote cancellations never overwrite already-settled/parked/terminal turns or mismatched generations/jobs (`#2176`), and mission archival never proceeds on an empty/busy status or while live children, unreaped Stop-claimed children (`837f5a988`), or accepted-but-uninserted turns (`f7bec9812`) exist.

## Requirement Mapping

| Req | Domain requirement | Formal declaration / theorem | Location |
| --- | --- | --- | --- |
| `R1` | Unique live remote job: reject dispatch on empty `missionStatus`, non-empty `activeJobId` (unified across `submitting`/`uncertain`/`running`/`queued`/`cancel_requested`), busy/archived mission status, or generation mismatch (`#2276`) | `admitRemoteDispatch`, `RemoteDispatchAllowed`, `admitRemoteDispatch_iff`, `remote_dispatch_unique_live_job`, `RemoteDispatchContract`, `remote_dispatch_contract_rejects_false_stub`, `remote_dispatch_contract_forbids_concurrent_job` | `lean/Orb/LifecycleEffectFence.lean`, `lean/Orb/LifecycleSpec.lean` |
| `R2` | Late remote cancel fencing: reject cancel settlement on any settled/parked/terminal status (including `"paused"`, `"blocked"`, `"waiting_rate_limit"`), any generation mismatch (`cancelGen ≠ missionGen`), empty `cancelJobId`, or `cancelJobId ≠ currentJobId` (`#2176`) | `admitLateRemoteCancel`, `isSettledOrTerminalStatus`, `settled_status_not_busy`, `LateRemoteCancelAllowed`, `admitLateRemoteCancel_iff`, `late_cancel_never_overwrites_settled_or_newer_gen`, `LateRemoteCancelContract`, `late_cancel_contract_rejects_false_stub`, `late_cancel_contract_forbids_overwrite` | `lean/Orb/LifecycleEffectFence.lean`, `lean/Orb/LifecycleSpec.lean` |
| `R3` | Archive fencing: reject archive whenever `missionStatus` is empty or busy, `liveChildrenCount > 0`, `unreapedStopCount > 0` (`837f5a988`), or `pendingTurnAccepted = true` (`f7bec9812`) | `admitArchiveFence`, `ArchiveFenceAllowed`, `admitArchiveFence_iff`, `archive_fence_blocks_live_or_unreaped`, `ArchiveFenceContract`, `archive_fence_contract_rejects_false_stub`, `archive_fence_contract_forbids_race` | `lean/Orb/LifecycleEffectFence.lean`, `lean/Orb/LifecycleSpec.lean` |
| `R4` | Production runtime wiring & end-to-end tests across `RemoteDispatch`, `Store`, `Control`, `McpGateway`, and `R18LivenessTests` | `submitRemoteMissionTurn` (fail-closed on missing mission, unified non-terminal job query, explicit `allowFreshInitialLaunch`), `applyLateRemoteCancelFence`, `checkRemoteArchiveFenceUnlocked`, `setMissionStatusFromClientCascade`, `POST /api/control/missions/:id/status`, `McpGateway` `cancel_mission`, `testCategoryC2LifecycleFencing` | `lean/OrbCore/OrbCore/{RemoteDispatch,Store,Control,McpGateway,R18LivenessTests}.lean` |

## Reachable Positive Trace

Verified by `c2_fencing_positive_witnesses` (`kernel-checked`) and `OrbCore.R18LivenessTests.testCategoryC2LifecycleFencing` (`executable-reproduced`):

1. **Dispatch admission:** Idle mission `status = "awaiting_user"`, `activeJobId = ""`, `missionGen = 1`, `reqGen = 1` → `admitRemoteDispatch "awaiting_user" "" 1 1 = true`.
2. **Active cancel admission:** Live mission `status = "active"`, `missionGen = 2`, `cancelGen = 2`, `currentJobId = "job-2"`, `cancelJobId = "job-2"` → `admitLateRemoteCancel "active" 2 2 "job-2" "job-2" = true` (`applyLateRemoteCancelFence` transitions `m-c2-busy` to `"cancelled"`).
3. **Archive admission:** Settled mission `status = "completed"` (or `"interrupted"` after Stop reaps `cancel_requested` → `"cancelled"`), `liveChildrenCount = 0`, `unreapedStopCount = 0`, `pendingTurnAccepted = false` → `admitArchiveFence "completed" 0 0 false = true` (`POST /api/control/missions/m-c2-arch/status` transitions `m-c2-arch` to `"acknowledged"`).

## Epistemic Boundary

- **Proved (`kernel-checked`, `0 import Lean`, `0 sorryAx`, `0 native_decide`):**
  - Independent propositional domain predicates (`IsBusyStatusProp`, `IsArchivedStatusProp`, `IsSettledOrTerminalStatusProp`), exact equivalences to executable helpers, and strict disjointness between settled/parked/terminal and busy statuses (`settled_status_not_busy`, `settled_prop_not_busy_prop`).
  - Exact biconditionals (`admitRemoteDispatch_iff`, `admitLateRemoteCancel_iff`, `admitArchiveFence_iff`).
  - Core safety theorems covering empty statuses, `cancelGen ≠ missionGen`, and `cancelJobId = ""`: `remote_dispatch_unique_live_job`, `late_cancel_never_overwrites_settled_or_newer_gen`, `archive_fence_blocks_live_or_unreaped`.
  - Non-vacuity positive witnesses (`c2_fencing_positive_witnesses`) and explicit rejection of trivial always-`false` stubs by the two-sided (`↔`) contracts (`remote_dispatch_contract_rejects_false_stub`, `late_cancel_contract_rejects_false_stub`, `archive_fence_contract_rejects_false_stub`).
  - Positive side of two-sided regressions: `admitRemoteDispatch_satisfies_contract`, `remote_dispatch_contract_forbids_concurrent_job`, `admitLateRemoteCancel_satisfies_contract`, `late_cancel_contract_forbids_overwrite`, `admitArchiveFence_satisfies_contract`, `archive_fence_contract_forbids_race`.
- **Counterexample / mutant-refuted (`kernel-checked`):**
  - `admitRemoteDispatchMutantOnlyUncertainJob` (pre-#2276 bug: only fences `"uncertain"`, misses live `running` jobs) → hits `ConcurrentRemoteDispatchBug` and violates `RemoteDispatchContract`.
  - `admitRemoteDispatchMutantDropBusyStatus` (omits `!isBusyMissionStatus`) → hits `ConcurrentRemoteDispatchBug` and violates `RemoteDispatchContract`.
  - `admitLateRemoteCancelMutantAllowOlderGen` (weakens `missionGen == cancelGen` to `cancelGen ≤ missionGen`) → hits `LateCancelOverwriteBug` and violates `LateRemoteCancelContract`.
  - `admitLateRemoteCancelMutantPre2176` (exact pre-#2176 SQL bug: excludes only `"cancelled"`/`"interrupted"`, overwriting `"completed"`) → hits `LateCancelOverwriteBug` and violates `LateRemoteCancelContract`.
  - `admitArchiveFenceMutantIgnoreUnreapedOnStop` (exact `837f5a988` bug: allows archive on `"interrupted"` while `unreapedStopCount > 0`) → hits `ArchiveRaceBug` and violates `ArchiveFenceContract`.
  - `admitArchiveFenceMutantPendingOnlyIfLiveRun` (exact `f7bec9812` bug: allows archive while `pendingTurnAccepted = true` before run insertion) → hits `ArchiveRaceBug` and violates `ArchiveFenceContract`.
- **Unchecked (caller obligations & SQLite/OS TCB):**
  - **SQLite transaction atomicity & serialization (`withImmediateTx`, `execParamQueryUnlocked`, `Std.Mutex`):** The proofs assume the `(missionStatus, activeJobId, missionGen, currentJobId, liveChildrenCount, unreapedStopCount, pendingTurnAccepted)` snapshot passed into each pure gate is read and committed atomically without TOCTOU races or concurrent writers outside `missionsDb`.
  - **SQL extractor faithfulness (`extractInTcb`):** The SQL queries in `RemoteDispatch.lean` (`submitRemoteMissionTurn`, `readMissionCancelFenceRowUnlocked`, `checkRemoteArchiveFenceUnlocked`), `Store.lean` (`setMissionStatusFromClientCascade`), and `McpGateway.lean` (`cancel_mission`) must accurately project `missions`, `mission_runs`, `remote_node_jobs`, and `remote_message_queue` state (including caller-authorized `allowFreshInitialLaunch` for fresh `start_mission`/`consult_model` inserts and `allowFollowupHandoff` for zero-live-run poller/pump handoffs) into the pure gate arguments.
  - **OS process / network / remote-node boundary:** Local warm-process reaping (`waitpid` / `OrbBin.ClaudeControl` / `warmMgr?` refs), remote `OrbNode` HTTP `/jobs` and `/jobs/:id/cancel` delivery, and wall-clock timestamps are outside the pure Lean kernel boundary.
- **Outside scope:**
  - Remote node internal execution scheduling, network partition healing semantics beyond Core's durable ledger, and desktop UI optimistic state projection.
