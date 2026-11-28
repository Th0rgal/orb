### Spec Card: `OrbClient.Spec` Category C6 Client Projection & Merge (`Th0rgal/orb@7c2879e933c87510820aa1f3807c316a90270437`)

Covered files:
- `lean/OrbClient/OrbClient/Spec.lean`
- `shared/orb-spec/client_projection_merge_fixtures.json`
- `orb/src/clientProjectionMerge.ts`
- `orb/src/localOrigins.ts`
- `orb/tests/client-projection-merge.test.ts`

- **Intent & violation harm (1 sentence):** Ensure Orb client projections preserve confirmed mission titles against stale/unstamped responses, keep queued follow-ups disjoint from active transcript turns, close every open thinking/tool/text block on stopped or terminal missions, and never log out the user's Core session on an upstream provider HTTP 401 — preventing silent title reverts (`12abcab54`/`3f1bec668`), duplicate user messages (`#2269`/`#2231`), perpetually spinning transcript blocks (`#2212`), and spurious logouts (`efbee9bf4`).

- **Requirement mapping:**
  - `R1 (Confirmed title monotonic merge — 12abcab54 / 3f1bec668)` -> `OrbClient.Spec.mergeConfirmedTitle` (`lean/OrbClient/OrbClient/Spec.lean:386`), `ConfirmedTitleMergeContract` (`:399`), `mergeConfirmedTitle_preserves_confirmed_against_unstamped_and_older` (`:412`), `mergeTitleUnstampedOverwriteMutant_not_contract` (`:477`)
  - `R2 (Queued messages disjoint from active transcript — #2269 / #2231)` -> `OrbClient.Spec.filterQueuedAgainstTranscript` (`lean/OrbClient/OrbClient/Spec.lean:491`), `QueuedTranscriptDisjointContract` (`:495`), `filterQueuedAgainstTranscript_disjoint` (`:524`), `filterQueuedNoDedupeMutant_not_contract` (`:553`)
  - `R3 (Settle open blocks on terminal/stopped status — #2212)` -> `OrbClient.Spec.settleBlocksForStatus` (`lean/OrbClient/OrbClient/Spec.lean:597`), `isTerminalOrStoppedStatus` (`:578`), `SettleBlocksContract` (`:608`), `settleBlocksForStatus_closes_all_on_terminal` (`:620`), `settleBlocksLeavesThinkingOpenOnStoppedMutant_not_contract` (`:677`)
  - `R4 (Core session vs. upstream provider 401 disconnect policy — efbee9bf4)` -> `OrbClient.Spec.shouldDisconnectOn401` (`lean/OrbClient/OrbClient/Spec.lean:697`), `DisconnectOn401Contract` (`:704`), `upstream_provider_401_never_disconnects` (`:709`), `disconnectOnUpstream401Mutant_not_contract` (`:747`)

- **Reachable positive traces:**
  1. `mergeConfirmedTitle "Final title" (some 1763452800000) "Draft title" none` -> `("Final title", some 1763452800000)` and `mergeConfirmedTitle "Final title" (some 1763452800000) "Renamed again" (some 1763456400000)` -> `("Renamed again", some 1763456400000)` (`shared/orb-spec/client_projection_merge_fixtures.json`, `orb/tests/client-projection-merge.test.ts`)
  2. `filterQueuedAgainstTranscript ["msg-delivered-1", "draft-next"] ["msg-delivered-1"]` -> `["draft-next"]` (`shared/orb-spec/client_projection_merge_fixtures.json`)
  3. `settleBlocksForStatus "stopped" [{ id := "think-1", kind := .thinking, isOpen := true }, { id := "tool-1", kind := .tool, isOpen := true }]` -> both blocks with `isOpen := false`; on `"active"`, both remain `isOpen := true` (`shared/orb-spec/client_projection_merge_fixtures.json`)
  4. `shouldDisconnectOn401 .upstreamProvider false` -> `false`; `shouldDisconnectOn401 .coreSession true` -> `true` (`shared/orb-spec/client_projection_merge_fixtures.json`, `orb/tests/client-projection-merge.test.ts`)

- **Epistemic boundary:**
  - **Proved (`kernel-checked`):** All 4 pure functions, their 4 observable contract predicates (`ConfirmedTitleMergeContract`, `QueuedTranscriptDisjointContract`, `SettleBlocksContract`, `DisconnectOn401Contract`), all 4 required safety theorems (`mergeConfirmedTitle_preserves_confirmed_against_unstamped_and_older`, `filterQueuedAgainstTranscript_disjoint`, `settleBlocksForStatus_closes_all_on_terminal`, `upstream_provider_401_never_disconnects`), positive-direction upgrade/preservation theorems, and `0 sorryAx` / `0 native_decide` / `0 warnings` under `turbo-lean audit-spec` and Lean 4 kernel compilation.
  - **Counterexample / mutant-refuted (`kernel-checked` + `executable-reproduced`):** Four realistic historical-bug mutants (`mergeTitleUnstampedOverwriteMutant`, `filterQueuedNoDedupeMutant`, `settleBlocksLeavesThinkingOpenOnStoppedMutant`, `disconnectOnUpstream401Mutant`) are proved in-kernel to exhibit the failure mode and to violate their respective contract predicate. All 28 shared fixture cases in `shared/orb-spec/client_projection_merge_fixtures.json` are cross-checked against both `OrbClient.Spec` (by kernel reduction) and `orb/src/clientProjectionMerge.ts` plus live `orb/src/` integration paths (`localOrigins.rememberCoreState`, `missionHierarchy.mergeMission`, `transcriptModel.buildTranscript` / `settleTranscriptForStoppedMission`, `api.ts`) via Vitest.
  - **Unchecked (caller obligations & TCB):** TypeScript/Lean correspondence is validated by shared fixtures rather than verified transpilation; ISO-8601 timestamp parsing (`parseMetadataUpdatedAt` / `Date.parse`), lowercase status normalization by callers before calling `isTerminalOrStoppedStatus`, SolidJS reactive memo scheduling and DOM rendering (`QueuedMessages.tsx`, `Transcript.tsx`), HTTP fetch/auth-header classification in `orb/src/api.ts`, and native Tauri journal persistence (`local_origin_confirm`).
  - **Outside scope:** Server-side Core mission persistence and metadata clock generation, iOS (`ios_dashboard/`) and Android (`android_dashboard/`) projection parity, browser Playwright E2E layout tests, and multi-device wall-clock skew across independent clients.
