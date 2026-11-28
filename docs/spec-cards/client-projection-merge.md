### Spec Card: `OrbClient.Spec` Category C6 Client Projection & Merge (`Th0rgal/orb@fa14d34c3ec04b337010e33ab97feab0e1c62c67`)

Covered files:
- `lean/OrbClient/OrbClient/Spec.lean`
- `shared/orb-spec/client_projection_merge_fixtures.json`
- `orb/src/clientProjectionMerge.ts`
- `orb/src/localOrigins.ts`
- `orb/src/nativeChromeBridge.ts`
- `orb/src/transcriptModel.ts`
- `orb/src/mission/MissionView.tsx`
- `orb/src/QueuedMessages.tsx`
- `orb/src/api.ts`
- `orb/tests/client-projection-merge.test.ts`

- **Intent & violation harm (1 sentence):** Ensure Orb client projections preserve confirmed mission titles against stale/unstamped responses, keep queued follow-ups disjoint from active transcript turns in FIFO order without inflating multiplicity, close every open thinking/tool/text block elementwise on stopped or terminal missions, and never log out the user's Core session on an upstream provider HTTP 401 — preventing silent title reverts (`12abcab54`/`3f1bec668`), duplicate/reordered user messages (`#2269`/`#2231`), perpetually spinning or corrupted transcript blocks (`#2212`), and spurious logouts (`efbee9bf4`).

- **Requirement mapping:**
  - `R1 (Confirmed title monotonic merge — 12abcab54 / 3f1bec668)` -> `OrbClient.Spec.mergeConfirmedTitle` (`lean/OrbClient/OrbClient/Spec.lean:387`), `ConfirmedTitleMergeContract` (`:399`), `mergeConfirmedTitle_preserves_confirmed_against_unstamped_and_older` (`:412`), `mergeTitleUnstampedOverwriteMutant_not_contract` (`:477`); wired into `orb/src/localOrigins.ts` (`rememberCoreState`) and `orb/src/nativeChromeBridge.ts` (`withLiveExecution`, comparing parsed numeric epoch timestamps and preserving confirmed empty `""` titles).
  - `R2 (Queued messages disjoint from active transcript, FIFO & multiplicity preserving — #2269 / #2231)` -> `OrbClient.Spec.filterQueuedAgainstTranscript` (`lean/OrbClient/OrbClient/Spec.lean:491`), `QueuedTranscriptDisjointContract` (`:496`, requiring exact set difference and `(filterFn queuedIds transcriptIds).Sublist queuedIds`), `filterQueuedAgainstTranscript_sublist` (`:527`), `filterQueuedAgainstTranscript_disjoint` (`:532`), `filterQueuedNoDedupeMutant_not_contract` (`:561`), `filterQueuedReverseMutant_not_contract` (`:579`), `filterQueuedDuplicateMutant_not_contract` (`:609`); wired into `orb/src/QueuedMessages.tsx`.
  - `R3 (Settle open blocks elementwise on terminal/stopped status — #2212)` -> `OrbClient.Spec.isTerminalOrStoppedStatus` (`lean/OrbClient/OrbClient/Spec.lean:633`), `settleBlocksForStatus` (`:652`), `ListForall₂` (`:661`), `SettleBlocksContract` (`:687`, requiring `ListForall₂ (fun b b' => b'.id = b.id ∧ b'.kind = b.kind ∧ b'.isOpen = false)` on terminal/stopped statuses and exact preservation on live statuses), `settleBlocksForStatus_forall₂_on_terminal` (`:697`), `settleBlocksForStatus_closes_all_on_terminal` (`:707`), `settleBlocksLeavesThinkingOpenOnStoppedMutant_not_contract` (`:771`), `settleBlocksWipesMetadataMutant_not_contract` (`:796`); wired into `orb/src/transcriptModel.ts` (`case "mission_status_changed"`) and `orb/src/mission/MissionView.tsx` (`settleTranscriptForStoppedMission` guard).
  - `R4 (Core session vs. upstream provider 401 disconnect policy — efbee9bf4)` -> `OrbClient.Spec.shouldDisconnectOn401` (`lean/OrbClient/OrbClient/Spec.lean:815`), `DisconnectOn401Contract` (`:822`), `upstream_provider_401_never_disconnects` (`:827`), `disconnectOnUpstream401Mutant_not_contract` (`:865`); wired into `orb/src/api.ts` (`api()` HTTP 401 handler).

- **Reachable positive traces:**
  1. `mergeConfirmedTitle "Final title" (some 1763452800000) "Draft title" none` -> `("Final title", some 1763452800000)` and `mergeConfirmedTitle "Final title" (some 1763452800000) "Renamed again" (some 1763456400000)` -> `("Renamed again", some 1763456400000)` (`shared/orb-spec/client_projection_merge_fixtures.json`, `orb/tests/client-projection-merge.test.ts`).
  2. `filterQueuedAgainstTranscript ["msg-delivered-1", "q-first", "q-second"] ["msg-delivered-1"]` -> `["q-first", "q-second"]` preserving FIFO order (`shared/orb-spec/client_projection_merge_fixtures.json`, `orb/tests/client-projection-merge.test.ts`).
  3. `settleBlocksForStatus "stopped" [{ id := "think-1", kind := .thinking, isOpen := true }, { id := "tool-1", kind := .tool, isOpen := true }]` -> both blocks keep exact `id`/`kind`/order with `isOpen := false`; on `"active"`, both remain `isOpen := true` (`shared/orb-spec/client_projection_merge_fixtures.json`).
  4. `shouldDisconnectOn401 .upstreamProvider false` -> `false`; `shouldDisconnectOn401 .coreSession true` -> `true` (`shared/orb-spec/client_projection_merge_fixtures.json`, `orb/tests/client-projection-merge.test.ts`).

- **Epistemic boundary:**
  - **Proved (`kernel-checked`):** All 4 pure functions, their 4 tightened observable contract predicates (`ConfirmedTitleMergeContract`, `QueuedTranscriptDisjointContract` with `Sublist` FIFO/multiplicity preservation, `SettleBlocksContract` with elementwise `ListForall₂` identity/kind preservation, `DisconnectOn401Contract`), all safety/preservation theorems, and `0 sorryAx` / `0 native_decide` / `0 warnings` under `turbo-lean audit-spec` and Lean 4 kernel compilation.
  - **Counterexample / mutant-refuted (`kernel-checked` + `executable-reproduced`):** Seven realistic mutants (`mergeTitleUnstampedOverwriteMutant`, `filterQueuedNoDedupeMutant`, `filterQueuedReverseMutant`, `filterQueuedDuplicateMutant`, `settleBlocksLeavesThinkingOpenOnStoppedMutant`, `settleBlocksWipesMetadataMutant`, `disconnectOnUpstream401Mutant`) are proved in-kernel to exhibit their failure mode and violate their contract predicate. All 28 shared fixture cases in `shared/orb-spec/client_projection_merge_fixtures.json` are cross-checked against `orb/src/clientProjectionMerge.ts`, and live `orb/src/` call sites (`localOrigins.rememberCoreState`, `nativeChromeBridge.withLiveExecution`, `missionHierarchy.mergeMission`, `transcriptModel.buildTranscript` / `settleTranscriptForStoppedMission`, `QueuedMessages`, and `api.ts`) are verified via Vitest.
  - **Unchecked (caller obligations & TCB):**
    - TypeScript/Lean correspondence is validated by shared fixtures and live call-site integration tests rather than verified transpilation.
    - ISO-8601 timestamp parsing (`parseMetadataUpdatedAt` / `Date.parse`) runs outside the Lean kernel.
    - `OrbLocald` (`lean/OrbLocald/OrbLocald/Rpc.lean`, `local_origin_confirm`) does **not** yet persist `metadata_updated_at` in `local-origins.json` (it persists `status`, `title`, `localSyncPending`, `localRunActive`, and `observedAt`), so local-origin entries loaded from disk remain unstamped until Core supplies a `metadata_updated_at` stamp in memory.
    - Callers must normalize status strings to lowercase before calling `isTerminalOrStoppedStatus`, and the mapping between `StreamItem` (`done`/`live`/`unresolved`) and the modeled `TranscriptBlock` (`isOpen`) is in TypeScript (`transcriptModel.ts`, `MissionView.tsx`).
    - SolidJS reactive memo scheduling, text-based pending deduplication, and DOM rendering (`QueuedMessages.tsx`, `MissionView.tsx`, `Transcript.tsx`).
    - HTTP fetch/auth-header classification and `/api/auth/me` routing in `orb/src/api.ts`, as well as direct 401 handling in SSE/device-approval paths (`orb/src/stream.ts`, `orb/src/deviceApproval.ts`).
  - **Outside scope:** Server-side Core mission persistence and metadata clock generation, `OrbLocald` schema migration for `local-origins.json`, iOS (`ios_dashboard/`) and Android (`android_dashboard/`) projection parity, browser Playwright E2E layout tests, and multi-device wall-clock skew across independent clients.
