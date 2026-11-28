# Spec Card: `OrbLocald.Spec.{reconcileOriginOnBoot, applyCoreSettleToOrigin}`

- **Repository / Base Commit:** `Th0rgal/orb@7c2879e933c87510820aa1f3807c316a90270437` (`origin/master`, `#2289`)
- **Covered Files:**
  - `lean/OrbLocald/OrbLocald/Spec.lean` (pure executable transitions, contracts, and two-sided regressions)
  - `lean/OrbLocald/OrbLocald/Rpc.lean` (`ensurePersistedOriginsLoaded`, `terminalStatusForLocalRun`, `reconcileCoreClientRunIfSupported`)
  - `lean/OrbLocald/OrbLocald/SelfTest.lean` (`runBootReconcileAndSettleChecks`, `runLocalOpenCodeE2eChecks`)
- **Intent & Violation Harm (1 sentence):** Ensure `orb-locald` never leaves a persisted `local-origins.json` row stuck with `local_run_active: true` or a live status (`active`/`pending`/`starting`) across daemon restarts without a live reattached process or after Core `client-run` settlement; violating this wedges the mission in a phantom running state and blocks follow-up reconciliation (Category C1, `#2289`).

## Requirement Mapping

| Req | Domain requirement | Formal declaration / theorem | Location |
| --- | --- | --- | --- |
| `R1` | Boot reconciliation clears `localRunActive` to `false` and transitions live statuses (`active`/`pending`/`starting`) to a terminal status (`interrupted`/`failed`/`awaiting_user`) whenever no live run is attached (`liveRun = none` or `r.done = true`) | `reconcileOriginOnBoot`, `terminalStatusForRunSummary_isTerminal`, `boot_no_orphan_active`, `BootReconcileContract` | `lean/OrbLocald/OrbLocald/Spec.lean#L1253-L1330`, `#L1371-L1378` |
| `R2` | Boot reconciliation preserves `status` and keeps `localRunActive = true` with `repaired = false` when a reattached run is genuinely still running (`some r` with `r.done = false`) | `boot_preserves_live_reattached_run`, `reconcileOriginOnBoot_satisfies_contract` | `lean/OrbLocald/OrbLocald/Spec.lean#L1332-L1336`, `#L1408-L1410` |
| `R3` | Already-inactive non-live rows are untouched regardless of `liveRun` (justifying lazy `WarmHarnessManager` initialization on boot) | `boot_terminal_inactive_is_noop` | `lean/OrbLocald/OrbLocald/Spec.lean#L1340-L1348` |
| `R4` | Core `client-run` settlement clears `localRunActive = false`, updates `status = settleStatus`, and sets `changed = true` whenever `localRunActive = true ∨ status = "active"`, while leaving inactive non-active rows untouched | `applyCoreSettleToOrigin`, `core_settle_clears_active_even_when_stale`, `core_settle_inactive_non_active_is_noop`, `CoreSettleContract`, `applyCoreSettleToOrigin_satisfies_contract` | `lean/OrbLocald/OrbLocald/Spec.lean#L1286-L1293`, `#L1352-L1367`, `#L1381-L1388`, `#L1428-L1430` |
| `R5` | Executable `Rpc.lean` calls the exact proved pure functions directly (zero duplicated status/flag logic) | `ensurePersistedOriginsLoaded`, `terminalStatusForLocalRun`, `reconcileCoreClientRunIfSupported` | `lean/OrbLocald/OrbLocald/Rpc.lean#L1803-L1882`, `#L4592-L4593`, `#L4681-L4699` |
| `R6` | Two-sided regressions refute the pre-`#2289` no-boot-reconcile and `!localRunActive && status == "active"` bugs plus partial/over-eager boot mutants | `boot_contract_forbids_orphan_active`, `core_settle_contract_forbids_stale_active`, `buggyPre2289NoBootReconcile_*`, `buggyBootOnlyChecksLocalRunActive_*`, `buggyBootUnconditionalClear_not_contract`, `buggyPre2289CoreSettle_*` | `lean/OrbLocald/OrbLocald/Spec.lean#L1392-L1517` |

## Reachable Positive Trace

1. **Daemon restart with mixed persisted `local-origins.json` rows** (`ensure_persisted_origins_loaded_uses_proved_reconcile_and_preserves_live` in `lean/OrbLocald/OrbLocald/SelfTest.lean`):
   - `m-orphan-active-true` (`status = "active"`, `local_run_active = true`, `liveRun = none`) → `("interrupted", false, true)`
   - `m-orphan-active-false` (`status = "active"`, `local_run_active = false`, `liveRun = none`) → `("interrupted", false, true)`
   - `m-orphan-pending` (`status = "pending"`, `local_run_active = false`, `liveRun = none`) → `("interrupted", false, true)`
   - `m-orphan-flag-only` (`status = "awaiting_user"`, `local_run_active = true`, `liveRun = none`) → `("awaiting_user", false, true)`
   - `m-clean-terminal` (`status = "awaiting_user"`, `local_run_active = false`, `liveRun = none`) → `("awaiting_user", false, false)`
   - `m-done-reattached` (`status = "active"`, `local_run_active = true`, `liveRun = some { done := true, exitCode? := some 0 }`) → `("awaiting_user", false, true)`
   - `m-live-reattached` (`status = "active"`, `local_run_active = true`, `liveRun = some { done := false }`) → `("active", true, false)` (preserved on disk as the sole `"local_run_active":true` entry).
2. **Core `client-run` settlement with stale `localRunActive = true`** (`boot_reconcile_and_core_settle_pure_spec_transitions` in `lean/OrbLocald/OrbLocald/SelfTest.lean`):
   - `applyCoreSettleToOrigin "active" true "interrupted"` → `("interrupted", false, true)`, whereas `buggyPre2289CoreSettle "active" true "interrupted"` leaves `("active", true, false)`.

## Epistemic Boundary

- **Proved (`kernel-checked`, `0 import Lean`, `0 sorryAx`, `0 native_decide`):**
  - `terminalStatusForRunSummary_isTerminal`, `boot_no_orphan_active`, `boot_preserves_live_reattached_run`, `boot_terminal_inactive_is_noop`, `core_settle_clears_active_even_when_stale`, `core_settle_inactive_non_active_is_noop`.
  - Positive sides of the two-sided regressions: `reconcileOriginOnBoot_satisfies_contract`, `boot_contract_forbids_orphan_active`, `applyCoreSettleToOrigin_satisfies_contract`, `core_settle_contract_forbids_stale_active`.
  - Because `OrbLocald.Rpc` calls `reconcileOriginOnBoot`, `terminalStatusForRunSummary`, and `applyCoreSettleToOrigin` directly, there is no separate model-to-implementation translation gap for the pure state transitions.
- **Counterexample / mutant-refuted (`kernel-checked` & `executable-reproduced`):**
  - `buggyPre2289NoBootReconcile` (`status = "active"`, `localRunActive = true`, `liveRun = none`) → hits `OrphanActiveAfterBootBug`, fails `BootReconcileContract`.
  - `buggyBootOnlyChecksLocalRunActive` (`status = "active"`, `localRunActive = false`, `liveRun = none`) → hits `OrphanActiveAfterBootBug`, fails `BootReconcileContract`.
  - `buggyBootUnconditionalClear` (`status = "active"`, `localRunActive = true`, `liveRun = some { done := false }`) → fails `BootReconcileContract` (destroys live reattached runs).
  - `buggyPre2289CoreSettle` (`!localRunActive && status == "active"` on `status = "active"`, `localRunActive = true`, `settleStatus = "interrupted"`) → hits `StaleActiveSurvivesSettleBug`, fails `CoreSettleContract`.
- **Unchecked (caller obligations & TCB):**
  - **OS PID & spool detection (`OrbBin.ClaudeControl`):** `ensurePersistedRunsReattached` and `getRunState?` inspect `~/.orb/local-runs/*.json` spool manifests and POSIX process/PID liveness to construct `LocalRunState` (projected via `toLocalRunSummary`). If the OS reports a dead process as alive (e.g., PID reuse) or misses a live spool file, `reconcileOriginOnBoot` receives an inaccurate `LocalRunSummary`.
  - **Persistence & JSON serialization:** `LocalOriginEntry.fromMissionJson?`, `LocalOriginEntry.toMissionJson`, `OrbBin.Json.parse`, and atomic private writes (`OrbBin.PosixExt.writeAtomicPrivate0600`) in `ensurePersistedOriginsLoaded` and `persistOriginsSnapshot`.
  - **Core HTTP protocol:** `postCoreJson`, `/api/control/missions/{id}/client-run` (`inspect`), and `settleCoreClientRunReceipt` in `reconcileCoreClientRunIfSupported`.
  - **Caller-side event emission:** enqueuing `"orb-local-origins-changed"` and persisting when `changed`/`repairedAny` is `true` in `Rpc.lean`.
- **Outside scope:**
  - Multi-process concurrent writes/locking races on `local-origins.json` between overlapping daemon instances.
  - Core server-side run state machine, receipt expiry, and desktop frontend rendering of `local_origin_list` / `"orb-local-origins-changed"` events.
  - Other mutating RPC commands (`local_origin_confirm`, `local_agents_stop`, `local_origin_launch`) outside boot load and Core settlement.
