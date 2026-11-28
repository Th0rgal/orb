# Spec Card: Provider Cooldowns, Epochs, Pin Isolation & Member Governance (`Orb.HarnessCloudSpec` / `OrbCore`)

- **Repository & sync commit:** `Th0rgal/orb@7c2879e933c87510820aa1f3807c316a90270437` (branch `feat/spec-w1-c4-provider-cooldown-epochs`, Category C4)
- **Covered files:**
  - `lean/Orb/HarnessCloudSpec.lean` (`EpochSec`, `normalizeEpochSec`, `AccountCandidate`, `isExplicitAccountPin`, `resolvePinnedAccount`, `AccountGovernanceState`, `MemberAccountPatch`, `mergeMemberAccountEdit`, `CooldownRetryDecision`, `classifyCooldownRetry`, `DualCooldownEntry`, `DualCooldownStore`, `hasCoolingEntry`, `clearAccountCooldowns`, plus core contracts, invariants, and two-sided mutant refutations)
  - `lean/OrbCore/OrbCore/ProviderUsageAndLogin.lean` (`jvalEpochSec?`, `resolveRoutablePinnedProvider`, `projectMemberGovernanceState`, `/api/ai/providers`, `/api/ai/providers/for-backend/:backend_id`)
  - `lean/OrbCore/OrbCore/Proxy.lean` (`AccountCooldown.remainingSecs`, `activeCooldowns`, `ChainPlan.retryDecision`, `resolvePinnedTarget`, `clearAccountCooldowns`, `cooldownReply`, `forwardProxyChain`)
  - `lean/OrbCore/OrbCore/ProviderContractTests.lean` (`c4ProviderCooldownAndEpochContract`)
- **Intent & violation harm (1 sentence):** Prevent millisecond-vs-second OAuth timestamp drift (`#2148`), deleted or disabled account pins silently routing to a sibling (`52e16ef9a`), member preference edits overwriting operator-owned global enablement or ownership role (`85ba29c22`), single-cooling-target 429 retry hangs (`#2260`), and dual-store cooldown drift leaving stale cooling views after operator clear (`#2282`/`#2159`).

## Requirement Mapping

| Req | Domain requirement | Formal declaration / theorem | Location |
| --- | --- | --- | --- |
| `R1` | Idempotent ms-to-sec epoch normalization (`≥ 10^10` → `/ 1000`, `< 10^10` unchanged) | `EpochSec`, `normalizeEpochSec`, `normalizeEpochSec_idempotent`, `normalizeEpochSec_converts_ms`, `normalizeEpochSec_preserves_sec`, `EpochNormalizeSpec` | `lean/Orb/HarnessCloudSpec.lean`, `lean/OrbCore/OrbCore/ProviderUsageAndLogin.lean`, `lean/OrbCore/OrbCore/Proxy.lean` |
| `R2` | Explicit pinned account never falls back to a provider sibling when deleted or disabled | `resolvePinnedAccount`, `disabled_or_deleted_pin_never_resolves_sibling`, `PinResolveSpec`, `resolveRoutablePinnedProvider`, `resolvePinnedTarget` | `lean/Orb/HarnessCloudSpec.lean`, `lean/OrbCore/OrbCore/ProviderUsageAndLogin.lean`, `lean/OrbCore/OrbCore/Proxy.lean` |
| `R3` | Member account/preference edits strictly preserve `globalEnabled`, `ownerRole`, and `accountId` | `mergeMemberAccountEdit`, `member_edit_preserves_global_enabled`, `MemberAccountEditSpec`, `projectMemberGovernanceState` | `lean/Orb/HarnessCloudSpec.lean`, `lean/OrbCore/OrbCore/ProviderUsageAndLogin.lean` |
| `R4` | All cooling / single-cooling-target 429 fails fast immediately with bounded `Retry-After ∈ [1, 3600]` | `classifyCooldownRetry`, `single_cooling_target_fails_fast`, `all_cooling_targets_fail_fast`, `CooldownRetrySpec`, `ChainPlan.retryDecision`, `forwardProxyChain` | `lean/Orb/HarnessCloudSpec.lean`, `lean/OrbCore/OrbCore/Proxy.lean` |
| `R5` | Dual-store cooldown clear removes all matching entries from both primary and secondary stores while preserving unrelated accounts | `clearAccountCooldowns`, `clear_cooldowns_leaves_no_cooling_entry`, `clear_cooldowns_preserves_unmatched`, `DualCooldownClearSpec`, `OrbCore.Proxy.clearAccountCooldowns` | `lean/Orb/HarnessCloudSpec.lean`, `lean/OrbCore/OrbCore/Proxy.lean` |

## Reachable Positive Trace

1. **Epoch normalization (`R1`):** `jvalEpochSec? (.num "1795450000000")` calls `normalizeEpochSec 1795450000000` → `⟨1795450000⟩`; re-normalizing `1795450000` yields `⟨1795450000⟩` unchanged, and `AccountCooldown.remainingSecs` at `now = 1795450000` for `untilEpoch = 1795453600000` returns `3600` (`c4ProviderCooldownAndEpochContract`).
2. **Pin resolution (`R2`):** `resolveRoutablePinnedProvider "c4-active-pin" "openai" #[activePinHp, siblingHp]` returns `some activePinHp`; `resolveRoutablePinnedProvider "c4-deleted-pin" "openai" #[siblingHp]` and `resolveRoutablePinnedProvider "c4-disabled-pin" "openai" #[disabledPinHp, siblingHp]` both return `none`, and `forwardProxyChain` with `pinnedAccount? := some "c4-deleted-pin"` fails closed (`503`, `0` upstream hits).
3. **Member governance (`R3`):** `projectMemberGovernanceState disabledPinHp (some true) (requestedGlobalEnabled? := some true) (requestedOwnerRole? := some "member")` returns `{ globalEnabled := false, ownerRole := "admin", userEnabled := true, ... }`.
4. **Single-cooling-target 429 fail-fast (`R4`):** `planChain singleChain #[cooldown(now+120)] now` has `retryDecision now = .failFast429 120`, and `forwardProxyChain` on `singleChain` with `c4-single-cool` cooling for `90s` in `ProviderHealthTracker` returns HTTP `429` with `Retry-After: 90` and `0` upstream transport calls.
5. **Atomic dual-store clear (`R5`):** Seeding `"c4-dual-target"` and `"c4-dual-other"` in both `ProviderHealthTracker` and `proxyCooldownsRef`, then calling `OrbCore.Proxy.clearAccountCooldowns (some dualTracker) dualLegacyRef (· == "c4-dual-target")`, yields `hasCoolingEntry postDual (· == "c4-dual-target") = false` while `"c4-dual-other"` remains active in both stores.

## Epistemic Boundary

- **Proved (`kernel-checked`, `0 import Lean`, `0 sorryAx`, `0 native_decide`):**
  - `normalizeEpochSec_idempotent`, `normalizeEpochSec_converts_ms`, `normalizeEpochSec_preserves_sec`, `normalizeEpochSec_satisfies_spec`, `epoch_spec_forbids_ms_drift`.
  - `disabled_or_deleted_pin_never_resolves_sibling`, `resolvePinnedAccount_satisfies_spec`, `pin_spec_forbids_sibling_fallback`.
  - `member_edit_preserves_global_enabled`, `mergeMemberAccountEdit_satisfies_spec`, `member_edit_spec_forbids_global_overwrite`.
  - `single_cooling_target_fails_fast`, `all_cooling_targets_fail_fast`, `classifyCooldownRetry_satisfies_spec`, `cooldown_retry_spec_forbids_single_target_hang`.
  - `clear_cooldowns_leaves_no_cooling_entry`, `clear_cooldowns_preserves_unmatched`, `clearAccountCooldowns_satisfies_spec`, `clear_cooldowns_spec_forbids_drift`.
- **Counterexample / mutant-refuted (`kernel-checked`):**
  - `normalizeEpochSecMutantMsPassthrough` → hits `MsTimestampDriftBug` on `1795450000000` (`epoch_mutant_hits_ms_drift`) and is rejected by `EpochNormalizeSpec` (`epoch_mutant_not_spec`).
  - `resolvePinnedAccountMutantFallbackOnDeleted` → hits `SiblingFallbackBug` on deleted pin `"acct-deleted"` (`pin_mutant_resolves_sibling_on_deleted`) and is rejected by `PinResolveSpec` (`pin_mutant_not_spec`).
  - `mergeMemberAccountEditMutantOverwriteGlobal` → hits `MemberGlobalOverwriteBug` (`member_edit_mutant_overwrites_global`) and is rejected by `MemberAccountEditSpec` (`member_edit_mutant_not_spec`).
  - `classifyCooldownRetryMutantRetrySingle` → hits `SingleCoolingTargetHangBug` (`cooldown_retry_mutant_hangs_on_single_target`) and is rejected by `CooldownRetrySpec` (`cooldown_retry_mutant_not_spec`).
  - `clearAccountCooldownsMutantPrimaryOnly` → hits `DualStoreCooldownDriftBug` (`clear_cooldowns_mutant_leaves_stale_secondary`) and is rejected by `DualCooldownClearSpec` (`clear_cooldowns_mutant_not_spec`).
- **Unchecked (caller obligations & TCB):**
  - Raw JSON / header string extraction (`OrbBin.Json.parse`, `parseIso8601EpochU64?`, `parseRetryAfterValue?`) and integer saturation (`natToSaturatedUInt64`) before `UInt64` enters `normalizeEpochSec`.
  - `Std.Mutex` locking, `IO.Ref` atomicity, and Dekker-ordered `clearSeq` / `proxy_outcomes` SQLite watermarks in `OrbCore.Proxy` and `OrbCore.ProviderUsageAndLogin`.
  - Wall-clock sources (`nowEpoch`, `IO.monoMsNow`) and CLIProxyAPI sidecar HTTP `PATCH /v0/management/auth-files/status` execution.
  - Other repository call sites outside this change's owned surface (`OrbCore/Control.lean`, `OrbCore/Store.lean`, `OrbCore/RemoteDispatch.lean`), which enforce their own SQLite/HTTP guards and are verified by existing `orb-core-test` suites rather than re-wired here.
- **Outside scope:**
  - Multi-host wall-clock skew, external OAuth vendor / CLIProxyAPI internal retry scheduling, TLS/network transport errors, and signed/negative JSON epoch integers preserved intentionally by Codex `codexResetEpoch?`.
