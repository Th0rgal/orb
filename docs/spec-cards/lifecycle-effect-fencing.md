# Spec Card: Lifecycle Effect Fencing (`Orb.LifecycleEffectFence` / `Orb.LifecycleSpec` / `OrbCore.RemoteDispatch`)

- **Repository & sync commit:** `Th0rgal/orb@7c2879e933c87510820aa1f3807c316a90270437` (branch `feat/spec-w1-c2-lifecycle-effect-fencing`, Category C2: `#2176`, `#2276`, `837f5a988`, `f7bec9812`)
- **Covered files:**
  - `lean/Orb/LifecycleEffectFence.lean` (`isBusyMissionStatus`, `isArchivedMissionStatus`, `isSettledOrTerminalStatus`, `admitRemoteDispatch`, `admitLateRemoteCancel`, `admitArchiveFence`)
  - `lean/Orb/LifecycleSpec.lean` (§7 Category C2 contracts, equivalence proofs, safety theorems, positive witnesses, and two-sided mutant regressions)
  - `lean/OrbCore/OrbCore/RemoteDispatch.lean` (transactional wiring in `submitRemoteMissionTurn`, `applyLateRemoteCancelFence`, `spawnRemoteJobPoller`, `reattachActiveRemoteJobsOnStartup`, `checkRemoteArchiveFenceUnlocked`, `archiveRemoteMissionFenced`)
  - `lean/OrbCore/OrbCore/R18LivenessTests.lean` (`testCategoryC2LifecycleFencing` end-to-end runtime regressions)
- **Intent & violation harm (1 sentence):** Prevent Category C2 lifecycle race corruption by ensuring remote dispatch never spawns a second concurrent job on an active/busy mission or mismatched generation (`#2276`), late remote cancellations never overwrite already-settled turns or newer generations/jobs (`#2176`), and mission archival never proceeds while live children, unreaped Stop-claimed children (`837f5a988`), or accepted-but-uninserted turns (`f7bec9812`) exist.

## Requirement Mapping

| Req | Domain requirement | Formal declaration / theorem | Location |
| --- | --- | --- | --- |
| `R1` | Unique live remote job: reject dispatch on non-empty `activeJobId`, busy/archived mission status, or generation mismatch (`#2276`) | `admitRemoteDispatch`, `admitRemoteDispatch_iff`, `remote_dispatch_unique_live_job`, `RemoteDispatchContract`, `remote_dispatch_contract_forbids_concurrent_job` | `lean/Orb/LifecycleEffectFence.lean`, `lean/Orb/LifecycleSpec.lean` |
| `R2` | Late remote cancel fencing: reject cancel settlement on any settled/terminal status, stale generation (`cancelGen < missionGen`), empty cancel job ID, or `cancelJobId ≠ currentJobId` (`#2176`) | `admitLateRemoteCancel`, `settled_status_not_busy`, `admitLateRemoteCancel_iff`, `late_cancel_never_overwrites_settled_or_newer_gen`, `LateRemoteCancelContract`, `late_cancel_contract_forbids_overwrite` | `lean/Orb/LifecycleEffectFence.lean`, `lean/Orb/LifecycleSpec.lean` |
| `R3` | Archive fencing: reject archive whenever mission status is busy, `liveChildrenCount > 0`, `unreapedStopCount > 0` (`837f5a988`), or `pendingTurnAccepted = true` (`f7bec9812`) | `admitArchiveFence`, `admitArchiveFence_iff`, `archive_fence_blocks_live_or_unreaped`, `ArchiveFenceContract`, `archive_fence_contract_forbids_race` | `lean/Orb/LifecycleEffectFence.lean`, `lean/Orb/LifecycleSpec.lean` |
| `R4` | Runtime wiring & integration tests in `OrbCore.RemoteDispatch` and `OrbCore.R18LivenessTests` | `submitRemoteMissionTurn`, `applyLateRemoteCancelFence`, `checkRemoteArchiveFenceUnlocked`, `archiveRemoteMissionFenced`, `testCategoryC2LifecycleFencing` | `lean/OrbCore/OrbCore/RemoteDispatch.lean`, `lean/OrbCore/OrbCore/R18LivenessTests.lean` |

## Reachable Positive Trace

Verified by `c2_fencing_positive_witnesses` (`kernel-checked`) and `OrbCore.R18LivenessTests.testCategoryC2LifecycleFencing` (`executable-reproduced`):

1. **Dispatch admission:** Idle mission `status = "awaiting_user"`, `activeJobId = ""`, `missionGen = 1`, `reqGen = 1` → `admitRemoteDispatch "awaiting_user" "" 1 1 = true`.
2. **Active cancel admission:** Live mission `status = "active"`, `missionGen = 2`, `cancelGen = 2`, `currentJobId = "job-2"`, `cancelJobId = "job-2"` → `admitLateRemoteCancel "active" 2 2 "job-2" "job-2" = true` (`applyLateRemoteCancelFence` transitions `m-c2-busy` to `"cancelled"`).
3. **Archive admission:** Settled mission `status = "completed"` (or `"interrupted"` after Stop reaps `cancel_requested` → `"cancelled"`), `liveChildrenCount = 0`, `unreapedStopCount = 0`, `pendingTurnAccepted = false` → `admitArchiveFence "completed" 0 0 false = true` (`archiveRemoteMissionFenced` transitions `m-c2-arch` to `"acknowledged"`).

## Epistemic Boundary

- **Proved (`kernel-checked`, `0 import Lean`, `0 sorryAx`, `0 native_decide`):**
  - Exact biconditionals (`admitRemoteDispatch_iff`, `admitLateRemoteCancel_iff`, `admitArchiveFence_iff`) and strict disjointness between settled/terminal and busy mission statuses (`settled_status_not_busy`).
  - Core safety theorems: `remote_dispatch_unique_live_job`, `late_cancel_never_overwrites_settled_or_newer_gen`, `archive_fence_blocks_live_or_unreaped`.
  - Non-vacuity positive witnesses: `c2_fencing_positive_witnesses`.
  - Positive side of two-sided regressions: `admitRemoteDispatch_satisfies_contract`, `remote_dispatch_contract_forbids_concurrent_job`, `admitLateRemoteCancel_satisfies_contract`, `late_cancel_contract_forbids_overwrite`, `admitArchiveFence_satisfies_contract`, `archive_fence_contract_forbids_race`.
- **Counterexample / mutant-refuted (`kernel-checked`):**
  - `admitRemoteDispatchMutantOnlyUncertainJob` (pre-#2276 bug: only fences `uncertain:` job IDs, misses live `running` jobs) → hits `ConcurrentRemoteDispatchBug` and violates `RemoteDispatchContract`.
  - `admitRemoteDispatchMutantDropBusyStatus` (omits `!isBusyMissionStatus`) → hits `ConcurrentRemoteDispatchBug` and violates `RemoteDispatchContract`.
  - `admitLateRemoteCancelMutantAllowOlderGen` (weakens `missionGen == cancelGen` to `cancelGen ≤ missionGen`) → hits `LateCancelOverwriteBug` and violates `LateRemoteCancelContract`.
  - `admitLateRemoteCancelMutantPre2176` (exact pre-#2176 SQL bug: excludes only `"cancelled"`/`"interrupted"`, overwriting `"completed"`) → hits `LateCancelOverwriteBug` and violates `LateRemoteCancelContract`.
  - `admitArchiveFenceMutantIgnoreUnreapedOnStop` (exact `837f5a988` bug: allows archive on `"interrupted"` while `unreapedStopCount > 0`) → hits `ArchiveRaceBug` and violates `ArchiveFenceContract`.
  - `admitArchiveFenceMutantPendingOnlyIfLiveRun` (exact `f7bec9812` bug: allows archive while `pendingTurnAccepted = true` before run insertion) → hits `ArchiveRaceBug` and violates `ArchiveFenceContract`.
- **Unchecked (caller obligations & SQLite/OS TCB):**
  - **SQLite transaction atomicity & serialization (`withImmediateTx`, `execParamQueryUnlocked`, `Std.Mutex`):** The proofs assume the `(missionStatus, activeJobId, missionGen, currentJobId, liveChildrenCount, unreapedStopCount, pendingTurnAccepted)` snapshot passed into each pure gate is read and committed atomically without TOCTOU races or concurrent writers outside `missionsDb`.
  - **SQL extractor faithfulness (`extractInTcb`):** The SQL queries in `RemoteDispatch.lean` (`submitRemoteMissionTurn`, `readMissionCancelFenceRowUnlocked`, `checkRemoteArchiveFenceUnlocked`) must accurately project `missions`, `mission_runs`, `remote_node_jobs`, and `remote_message_queue` state (including `isFreshInitialLaunch` and `isCleanFollowupHandoff` status normalization for `start_mission` and zero-live-run follow-up handoffs) into the pure gate arguments.
  - **OS process / network / remote-node boundary:** Subprocess reaping (`waitpid` / process-group signals in `OrbBin.ClaudeControl` and `OrbCore.Control`), remote `OrbNode` HTTP `/jobs` and `/jobs/:id/cancel` delivery, and wall-clock timestamps are outside the pure Lean kernel boundary.
- **Outside scope:**
  - Local warm-process archive gating inside `OrbCore.Control` / `OrbCore.Store` (out of disjoint file ownership for this PR; `OrbCore.RemoteDispatch.checkRemoteArchiveFenceUnlocked` provides the proved remote-subtree fence callback compatible with `Store.setMissionStatusFromClientCascade`).
  - Remote node internal execution scheduling, network partition healing semantics beyond Core's durable ledger, and desktop UI optimistic state projection.
