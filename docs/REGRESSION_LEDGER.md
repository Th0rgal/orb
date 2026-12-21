# Bug & Regression Ledger

Authoritative index of verified regressions across Orb (`core`, `desktop`, `android`, `proxy`, `native`), linking each failure symptom to its root cause, governing spec/guarantee, and replayable regression test.

## Schema

Every row in the ledger table MUST have 6 columns:

| Column | Contract |
| --- | --- |
| `ID` | Unique identifier matching `REG-NNN` (3+ digits, zero-padded, never reused). |
| `Area` | One of `core`, `desktop`, `android`, `proxy`, `native`. |
| `Bug / Symptom` | Concise, non-empty description of the observable failure (with fixing commit SHA when recorded). |
| `Root Cause` | Concise, non-empty technical cause of the regression. |
| `Spec / Guarantee` | One or more backticked repo-relative paths to existing specs, spec cards, or invariants. |
| `Regression Test` | One or more backticked repo-relative paths to existing regression tests replaying the failing event order. |

Validated by `python3 scripts/check_regression_ledger.py` (unit tests: `python3 -m unittest scripts/test_regression_ledger.py`).

## Ledger

| ID | Area | Bug / Symptom | Root Cause | Spec / Guarantee | Regression Test |
| --- | --- | --- | --- | --- | --- |
| REG-001 | desktop | Duplicate `Mission failed` error cards rendered for the same failed turn (`9da0afba4`) | `TranscriptReducer` only replaced a previous error card when the new message was strictly longer, allowing raw JSON/stderr wrappers or differently worded Daybreak hardware-key errors to append a second card instead of collapsing | `docs/specs/typed-errors.md` | `orb/tests/terminal-notice.test.tsx`, `orb/tests/error-notice.test.tsx` |
| REG-002 | desktop | `/btw` thread scroll locked or snapped back to an old viewport position during streaming (`da3efcfcd`) | `createPinnedScroll` only queried `[data-virtual-transcript]` (missing `.btw-thread`), restored a stale pre-scroll anchor when `anchorDirty` was set after a reader scroll, and dropped `anchorDirty` cleanup on re-pinning | `docs/specs/side-questions.md` | `orb/tests/scroll-policy.test.ts` |
| REG-003 | desktop | Queued follow-up images were silently lost during inline queued edit (`da3efcfcd`) | `createQueuedEdit` and `SideQuestions` revision payloads carried only `{text, append}` without `DraftImage[]`, dropping staged/attached images on save, revert, or fallback replacement | `docs/specs/mission-attachments.md` | `orb/tests/queued-image-edit.test.tsx`, `orb/tests/image-attachments.test.ts` |
| REG-004 | desktop | Approval toasts appeared blurry with uneven strokes and shifted layout (`da3efcfcd`) | `Toaster` positioned itself with fractional `left`/`width` values and percentage centering, and `FingerprintIcon` used tight 16×16 stroke paths | `docs/ui/overlays.md` | `orb/tests/toast.test.tsx` |
| REG-005 | core | Daybreak YubiKey hardware-key login lacked recovery state and could show stale/overstated hardware-key status (`9da0afba4`, `6d85422b4`) | `account_cyber_access` had no `hardware_key_at` timestamp (or clearing on standard reconnect), and client UI needed exact copy matching completed Daybreak sign-in without claiming hardware attestation | `docs/specs/subscription-cyber-access.md` | `orb/tests/daybreak-hardware-key-recovery.test.tsx`, `orb/tests/account-cyber-access.test.tsx`, `lean/OrbCore/OrbCore/ProviderContractTests.lean` |
| REG-006 | android | Interrupted harness transfer handoff left desktop and Android out of sync on archive confirmation (`110fa161a`) | A transport deadline after submitting a transfer handoff was treated as ambiguous failure without reconciling against a fresh source read and versioned Core receipt while preserving the local journal | `docs/specs/harness-transfer-archive.md`, `docs/specs/mission-transfer-ux.md` | `android_dashboard/app/src/test/java/sh/sandboxed/dashboard/orb/OrbTransferJournalTest.kt`, `orb/tests/transfer-archive.test.ts` |
| REG-007 | core | Pending continuations/effects could race with transfer archive receipt retirement (`50189fcb1`) | `revokeContinuations` ran outside the atomic `setMissionStatusFromClientCascade` transaction after commit, leaving a window where reminders could wake an archived transfer source | `docs/specs/harness-transfer-archive.md` | `lean/OrbCore/OrbCore/R18LivenessTests.lean` |
| REG-008 | proxy | Stale quota cooldowns stayed stuck in Core and UI after live usage already reset (`a1a1c32bc`) | Provider usage polling did not consult or clear matching quota-reason entries in the live proxy `AccountCooldown` store when `wham.rate_limit` proved the window was open again | `docs/spec-cards/provider-cooldown-and-epochs.md` | `lean/OrbCore/OrbCore/ProviderContractTests.lean` |
| REG-009 | core | Antigravity single-call `research` subagent invocations were denied by the PreToolUse hook (`af4ce4437`) | `antigravityHooksJson` only checked `toolCall.args.Subagents` (batch shape) and rejected single-subagent calls carrying top-level `toolCall.args.TypeName == "research"` | `docs/ANTIGRAVITY_RECOVERY.md` | `lean/OrbCore/OrbCore/StreamableMcpTests.lean` |
| REG-010 | proxy | MiniMax-M4 adaptive thinking was stripped during OpenCode compaction (`a7777db22`) | Proxy request rewriting disabled adaptive thinking for MiniMax-M4 chat completions when OpenCode compacted context | `docs/INFERENCE_PROTOCOLS.md` | `lean/OrbCore/OrbCore/ProxyRoutingTests.lean` |
| REG-011 | core | Unattended wakeups kept retrying turns after manual-intervention errors (`87846ec88`) | Error classification did not fence unattended wakeup scheduling for terminal manual-intervention classes across Core, desktop, and Android | `docs/specs/typed-errors.md` | `lean/OrbCore/OrbCore/TurnOutcomeTests.lean`, `orb/tests/launch.test.ts` |
| REG-012 | core | Depleted logins were admitted and Antigravity quota wakeups lacked generation fencing (`ae24b21af`) | Launch admission and quota-wait wakeup paths did not uniformly reject depleted logins or bind deferred quota wakeups to the current run generation | `docs/spec-cards/launch-admission.md`, `docs/ANTIGRAVITY_RECOVERY.md` | `lean/OrbCore/OrbCore/TurnOutcomeTests.lean` |
| REG-013 | core | Umbrel sudo credential could be exposed through direct lookup outside Core and approval wakeups misfired (`9307c9d94`) | Secret lookup did not restrict the Core-only Umbrel credential from direct delivery, and approval wakeup / lease selection had gaps under concurrent grants | `docs/PRIVILEGE_BROKER_AND_BUNKER.md` | `lean/OrbCore/OrbCore/PrivdNodeAuthTests.lean` |
| REG-014 | native | Transferred workers jumped back under old parent controllers in native, desktop, and Android sidebars (`d94654f6c`) | Partial status updates and cache reloads lacked parent-revision ordering, letting stale inferred callbacks overwrite confirmed transfer successors | `docs/ui/native-chrome.md` | `lean/OrbDesktop/tests/test_live_delivery.py`, `orb/tests/mission-hierarchy.test.ts`, `android_dashboard/app/src/test/java/sh/sandboxed/dashboard/orb/OrbMissionTreeTest.kt` |
| REG-015 | native | Open sidebar missions dropped folder budgets and concurrent OpenCode plan turns contended on login refresh (`299950e7d`) | Unfinished sidebar missions were not budgeted per folder before loading project details, and simultaneous OpenCode plan turns lacked fenced login refresh and quiet queue retries | `docs/ui/sidebar-selection.md`, `docs/harnesses/google-ai-plan.md` | `lean/OrbDesktop/tests/test_live_delivery.py`, `lean/OrbCore/OrbCore/GoogleAiPlanAccountsTests.lean`, `orb/tests/sidebar-hierarchy.browser.spec.ts` |

## Adding an Entry

Per [`AGENTS.md`](../AGENTS.md) Principle 4 (**Specs before tricky fixes**):

1. Before fixing a recurring or subtle regression, write or update the governing spec/spec-card under `docs/` and record the invariant being restored.
2. Add a regression test that replays the failing order of events and fails when the guard is removed.
3. Append a new row using the next unused `REG-NNN` ID with an exact `Area` (`core`, `desktop`, `android`, `proxy`, or `native`), concise non-empty `Bug / Symptom` (include the fixing commit SHA if known) and `Root Cause`, and backticked repo-relative paths for both `Spec / Guarantee` and `Regression Test`.
4. Run `python3 scripts/check_regression_ledger.py` and `python3 -m unittest scripts/test_regression_ledger.py` locally before opening the PR.
