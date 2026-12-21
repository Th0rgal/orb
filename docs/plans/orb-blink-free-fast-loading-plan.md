# Orb Blink-Free, Instant & 120Hz Transcript + `/btw` Architecture Plan (2026-12-21)

## North Star
**Opening or reconnecting a conversation must feel like revealing an existing document—never watching several competing clients reconstruct it.**

One transcript state, one join-semilattice reducer, one multiplexed resumable sync channel (`orb-sync.v1`). Disk cache, HTTP `/open`, upward pagination, and live WebSocket deltas are **transports feeding the same monotonic state machine**; none of them may overwrite, shrink, reclassify, or regress an already-materialized view.

---

## 1. Root-Cause Audit (Why `c1797eda` / `lean 4.37` Blinked & Why Mobile Stalls)

### A. Desktop Blinking & Context-Ring Regressions (`49% → 43% → 39% → 31%`)
1. **Six competing non-monotonic writers overwrite `TranscriptSnap` / `items()`:**
   - `hydrateTranscriptFromDisk` (`orb/src/missionCache.ts:711-820`): tail-sliced disk events + `prefixSpine`.
   - `startPreview()` (`orb/src/missionCache.ts:1810-1834`, `orb/src/stream.ts:361-378`): races `GET /api/control/missions/:id/snapshot?profile=presentation` (which in `lean/OrbCore/OrbCore/Control.lean:4770` returns only `limit=2, view=transcript` with hardcoded `"activity":""`, shadowing a duplicate handler at `Control.lean:9392`) and writes a 2-row `detailsPending: true` snapshot.
   - `buildColdTranscriptStaged` (`orb/src/missionCache.ts:320-386`): whenever `> 80` events take `> 6ms` to reduce, slices `items` down to **only the last 4 turns** (`stagedPending: true`) and schedules a `50ms` idle rebuild—**even during background `resync(true)` when 50+ turns are already rendered on screen**, shrinking the live DOM from 50 turns to 4 turns and cancelling idle expansion whenever live events or `loadOlder` arrive.
   - `partialDelta → forceFull: true` (`orb/src/missionCache.ts:1864-1868, 2123-2138`): when `previous.cursor !== undefined && bundle.has_more`, `fetchTranscript` discards `previous` and recursively refetches from scratch, wiping loaded scrollback.
   - Runaway `older(false)` loop (`orb/src/mission/MissionView.tsx:1154-1173`): checks `short = !hasDeliveredUser || (sh <= ch && ready.spineComplete === false)` and loops via `requestAnimationFrame`. Because `userMessageText` returns `null` for scheduler/wakeup prompts and collapsed 1-line `<AutomaticReminder>` rows keep `scrollHeight` short, scheduler-heavy missions auto-page backwards uncontrollably and call `setItems` (`line 1424`) without `reuseUnchanged`.
   - Client-slice token estimation (`orb/src/mission/MissionView.tsx:1981-1982`, `orb/src/missionContext.ts:35-48`): `estimateTokens(viewItems())` computes `chars / 4` over whatever partial slice is currently in `viewItems()`, causing the context meter to jump wildly as slices swap.
2. **`withOptimisticUsers` re-appends historical delivered wakeup turns at the bottom (`orb/src/missionCache.ts:98-106, 2408-2410`):**
   - Iterates over *every* `u.kind === "user" && u.messageId` in `prior` without checking `u.receipt === true`, and omits `source: u.source`. Whenever a smaller slice (`forceFull` or 4-turn `staged`) replaces `prior`, older delivered user/wakeup messages from `prior` are re-appended **below the latest assistant reply** with their `"wakeup"`/`"scheduler"` source stripped!
3. **Cross-item heuristic reminder classification flips bubbles ↔ collapsed rows (`orb/src/AutomaticReminder.tsx:11-29`):**
   - `reminderMessages(items)` classifies a user row as an automatic reminder iff `isSchedulerSource(item.source)` **or** an earlier `schedule_wakeup` tool call in `items` matches `item.text`. Spine/preview slices omit tool calls (and `child_settled` prompts lacked scheduler presentation metadata), so the exact same rows flip between full `<UserTurn>` bubbles and 32px `<AutomaticReminder>` rows when tool pages arrive.
4. **`TranscriptReducer.key()` slice-ordinal collisions (`orb/src/transcriptModel.ts:100, 344, 510`):**
   - `++this.next` assigns slice-relative keys (`user-1`, `text-2`). Prepending older slices shifts every key by `+K`, invalidating `VirtualTurns` height caches and Solid keyed DOM nodes.
5. **Flashing `<ActivitySkeleton />` (`orb/src/mission/MissionView.tsx:2559`) & Double 16ms Timer Latency (`orb/src/stream.ts:1182` → `orb/src/missionCache.ts:122`):**
   - `<ActivitySkeleton />` ("Loading earlier messages and activity…") mounts whenever `syncing() && !working()` and the last row is a `user` turn (e.g. a trailing reminder tick).
   - `streamMission` batches for 16ms via `setTimeout`, and `bumpTranscriptVersion` adds a second 16ms `setTimeout` (~32–40ms synthetic streaming latency, out of phase with VSync).
6. **Unopened warm-sub false cursor latch (`orb/src/missionCache.ts:1384, 1507-1521`):**
   - Subscribing an unopened live mission with `since_seq = undefined` on `stream: []` receives `sync_caught_up { cursor: maxSeq }` and latches `maxSeq`, falsely certifying coverage of `1..maxSeq`.

### B. Backend (`lean/OrbCore`) Bottlenecks & Bugs
1. **Cold `/open` ships full legacy `mission.history` (`lean/OrbCore/OrbCore/Control.lean:4784` + `orb/src/stream.ts:322-325`):**
   - `include_history=false` is only sent when `since !== undefined`. Every cold `/open` (and every `forceFull`) serializes the entire legacy `mission.history` JSON inside `bundle.mission` alongside `events` + `spine`.
2. **`queryTailTurnsMinSeq?` double bug (`lean/OrbCore/OrbCore/Store.lean:6181-6197`):**
   - `execParamQuery` returns `#[headerRow] ++ dataRows` (`Store.lean:1703`) and `LIMIT CAST(?2 AS INTEGER)` fetches `clamped` rows, making `rows.size <= clamped` / `rows[clamped]?` off-by-one so `tail_turns` fails to slice properly.
   - Scheduler/wakeup `user_message` rows are counted as turns, so 4 consecutive monitor ticks exclude the last real human prompt from the tail.
3. **Oversized collapsed tool payloads (`max_payload=4096` instead of `256`):**
   - `Store.lean:6244` already truncates *only* `tool_call`/`tool_result` while leaving `user_message`/`assistant_message` untouched, and `GET /api/control/missions/:id/tool-calls/:callId` (`Control.lean:4833`) already exists for lazy expansion, yet clients request `4096` (~800KB per 200-tool `/open`) instead of `256` (~45KB).

### C. Mobile (Android Compose) & `/btw` Bottlenecks
1. **Android 24-SSE connection storm (`OrbBackgroundSync.kt:1118, 1274`):**
   - Opens up to **24 concurrent individual SSE HTTP streams** (12 warm missions + 12 `/btw` missions) with `maxPayload = none`, streaming intermediate `text_delta`s for 12 unfocused conversations instead of sharing one `orb-sync.v1` WebSocket.
2. **Android Frame-0 `alpha = 0f` blanking & monolithic turn `Column` (`OrbConversation.kt:2929-2980, 3080-3089`, `OrbRichText.kt:128-132`):**
   - Renders `LazyColumn` invisible (`alpha = 0f`) until multi-frame bottom scrolling finishes, and puts all `OrbMdBlock`s of a long/streaming response inside one `Column` (forcing Compose to re-measure entire 30KB turns on layout).
3. **`/btw` N-thread fan-out (`OrbSideAgent.kt:865-1025`, `SideQuestionPanel.tsx`):**
   - Crawls `/missions?tag=btw-parent:...` and `awaitAll()`s historical `/btw` threads before rendering instead of reading an indexed `active_btw` pointer from `/open` and rendering the latest thread in 1 RTT.

---

## 2. Radical Subtraction: Delete Competing Mechanisms

| Mechanism to Delete | Location | Replacement |
| --- | --- | --- |
| `startPreview()` + `/missions/:id/snapshot` | `missionCache.ts:1810-1834, 2600-2615`, `stream.ts:361-378`, `Control.lean:4761, 9392` | Fast bounded `/open?tail_turns=8&max_payload=256&include_history=false` + local instant-tail disk seed |
| `buildColdTranscriptStaged` + `stagedPending` + `waitingForHistory` | `missionCache.ts:263-386, 771, 2015, 2150`, `MissionView.tsx:835-844, 1347-1351` | Server `tail_turns` slicing + UI block/turn virtualization (never truncate materialized state) |
| `partialDelta → forceFull: true` wipe | `missionCache.ts:1864-1868, 2123-2138` | `IntervalSet<Seq>` coverage + 1-RTT `tail_on_lag=1` (`gap_spine` + newest raw tail) |
| `reminderMessages()` tool-scan heuristic | `AutomaticReminder.tsx:11-29` | Server-persisted `presentation` metadata stamped on `user_message` at creation (+ legacy backfill) |
| `syncing() && !working()` `<ActivitySkeleton />` | `MissionView.tsx:2559` | Skeleton shown **only** when `awaiting() && viewItems().length === 0`; non-shifting status badge otherwise |
| Slice-derived `estimateTokens(viewItems())` header | `MissionView.tsx:1981-1982` | Server-authoritative revisioned `context: { epoch, revision, used_tokens, limit_tokens }` |
| Default `include_history=true` on `/open` | `Control.lean:4679, 4784`, `stream.ts:322-325` | `/open` defaults to `include_history=false` |
| Android 24 background SSE streams & `alpha = 0f` | `OrbBackgroundSync.kt:1118, 1274`, `OrbConversation.kt:3086` | Single `orb-sync.v1` WebSocket + `reverseLayout = true` block-virtualized `LazyColumn` |

---

## 3. Target Architecture

### 3.1 Monotonic Transcript Join-Semilattice (`Lean Spec` + `liborb_kernel` + Shared Fixtures)
Separate three orthogonal state dimensions per conversation `(missionId, epoch)`:
- **Content State (Semilattice):**
  $$\mathcal{C} = \langle \text{epoch},\; I_{\text{raw}}: \text{IntervalSet}\langle\text{Seq}\rangle,\; S_{\text{spine}}: \text{Set}\langle\text{Seq}\rangle,\; \text{rows}: \text{Map}\langle\text{RowKey}, \text{Row}\rangle,\; \text{historyStart}: \text{Option}\langle\text{Seq}\rangle \rangle$$
- **Transport State:** `Offline ↔ Connecting ↔ CatchingUp ↔ Live` (never clears or shrinks `Content`).
- **Authoritative Telemetry:** `generation: Versioned<GenerationState>`, `context: Versioned<ContextUsage>`.

**Semilattice Laws (proved in `lean/OrbCore/OrbCore/Spec/TranscriptLattice.lean` & enforced via `liborb_kernel` admission stepper + `shared/orb-spec/fixtures/transcript-lattice.json`):**
1. **Algebraic Convergence:** `join s s = s`, `join a b = join b a`, `join (join a b) c = join a (join b c)`, `s ≤ join s t` within a fixed `epoch`. Out-of-order arrival of disk cache, `/open`, gap pages, and live WS frames converges to the **exact same projection**.
2. **Row Monotonicity & Immutable Identity:**
   - Stable deterministic keys (`kind:seq:<sequence>` or `user:client:<client_message_id>`), never slice-relative ordinals (`++this.next`).
   - `presentation` (`"user" | "automatic_reminder" | "child_settled" | "background_wake"`) is immutable once written.
   - Row detail only increases: `SpineSummary ≤ TruncatedRaw(256B) ≤ EnrichedFullRaw` (cached `/tool-calls/:callId` expansions survive subsequent summary refreshes).
   - Finalization is irreversible: late `text_delta` frames cannot reopen a finalized bubble.
3. **Non-Shrinkage Gate:** Within an `epoch` (absent explicit server `reset: true` or redaction tombstone), visible finalized turn count `|turns(join s t)| >= |turns(s)|` and `I_raw ⊆ I'_raw`.
4. **Revision-Ordered Context Meter:** `context` updates iff `(incoming.epoch, incoming.revision) > (current.epoch, current.revision)`. Real compaction or model changes advance `revision` (legitimately lowering `%`), whereas pagination/slicing never touches `context`.

### 3.2 Minimal 1-RTT Wire Contract (`OrbCore`)
1. **Bounded Cold `/open`:**
   `GET /api/control/missions/:id/open?tail_turns=8&max_payload=256&include_history=false&tail_on_lag=1`
   - Fix `queryTailTurnsMinSeq?` (`Store.lean:6181`): account for `execParamQuery`'s leading header row, query `LIMIT (clamped + 1)` over **human** turns (`presentation == 'user'`), and cap total tail bytes (`max_tail_bytes = 131072`) so 8 huge turns cannot blow memory.
   - Stamp `metadata.presentation` & `metadata.origin` / `delay_seconds` on every `user_message` at creation time (`Control.lean`, scheduler, child-settled continuations, background task wakes) + deterministic server-side classification fallback for legacy rows.
   - Include `context: { epoch, revision, used_tokens, limit_tokens }` and `active_btw: { mission_id, status, max_seq, unread_count, updated_at, preview }` (backed by an indexed parent→active-btw lookup in `Store.lean`).
2. **O(1) Idle Reopen (`0` bytes on clean WS, `< 150` bytes on HTTP validation):**
   - If `orb-sync.v1` `mission_presentation` is connected and local `appliedThrough == serverMaxSeq` with matching `state_revision`, skip HTTP `/open` completely (`0` requests).
   - On HTTP `/open?since_seq=H&known_revision=R`, check mission head metadata before `missionDetailJson`; when `H == max_seq && R == state_revision`, return `{ "protocol": 1, "unchanged": true, "max_seq": H, "state_revision": R }` immediately.
3. **1-RTT Gap-Preserving Reconnect (`tail_on_lag=1`):**
   - When `since_seq = C` and `max_seq - C > limit`, `/open` returns:
     - `events`: newest `limit` raw events `[T .. max_seq]`,
     - `gap_spine`: conversational `view=transcript` rows in `(C, T)`,
     - `gap`: `{ "from_seq": C + 1, "to_seq": T - 1 }`.
   - Client keeps `[1 .. C]`, merges `gap_spine` + `[T .. max_seq]` into `IntervalSet<Seq>`, and lazy-fills raw tool folds in `(C, T)` only if the user scrolls there.
4. **First-Class `/btw` Instant Load:**
   - Desktop (`SideQuestionPanel.tsx`) and Android (`OrbSideAgent.kt`) read `active_btw` directly from parent mission state and fetch `/open?tail_turns=8&max_payload=256` for `active_btw.mission_id` in **1 RTT**—rendering immediately without enumerating or awaiting archived `btw-parent:*` threads. Older rotated `/btw` threads paginate lazily on upward scroll.

### 3.3 120Hz UI Virtualization, Anchoring & Two-Tier Streaming
1. **Android Frame-0 Bottom-Anchored Block Virtualization (`OrbConversation.kt`, `OrbRichText.kt`):**
   - Switch `LazyColumn` to `reverseLayout = true` (newest block at index `0`), removing the `alpha = 0f` mask and multi-frame `scrollToAbsoluteBottom()` startup delay.
   - Flatten turns into block-level `LazyColumn` items (`TurnHeader`, `MdParagraph`, `MdCodeBlock`, `MdTable`, `MdList`, `WorkFold`, `TurnFooter`) with deterministic keys (`seq:blockIdx`) and `contentType` for node recycling. Verify TalkBack traversal order and multi-block copy/selection.
   - Parse committed Markdown prefixes once (`OrbStreamBlocks`); during streaming, only the open trailing block recomposes.
2. **Desktop Virtualization & Bounded Viewport Fill (`VirtualTurns.tsx`, `Transcript.tsx`, `MissionView.tsx`):**
   - Sequence-based `StreamItem.key` + `content-visibility: auto; contain-intrinsic-size: auto <est>px` on settled offscreen turns + `reuseUnchanged` on every `loadOlder` commit.
   - Bound `older()` auto-pagination: only fire when measured viewport is genuinely underfilled, a novel `before` cursor exists, no `resync`/`older` request is in flight, and cap automatic viewport-fill to at most 2 pages per open (recognizing collapsed reminder-only histories as valid content).
   - Scroll anchoring state machine shared across platforms: `FollowingTail` (preserve bottom distance without per-token smooth-scroll resets) vs `ReadingHistory` (preserve `(anchorKey, pixelOffset)` across upward prepend and tool expansion).
3. **Single VSync Frame Gate (Desktop `rAF` + `batch`, Android `withFrameNanos`):**
   - Remove the double `setTimeout(..., 16)` pipeline in `stream.ts` + `missionCache.ts`. Accumulate incoming `text_delta` chunks in a non-reactive buffer and flush at most once per animation frame (`requestAnimationFrame` on Desktop, `withFrameNanos` on Android), debouncing disk cache writes to 1.5s / turn completion.
4. **Two-Tier `orb-sync.v1` Streaming & L0–L4 Predictive Preloading:**
   - Migrate Android `OrbBackgroundSync.kt` from 24 individual SSE streams onto the single `orb-sync.v1` WebSocket.
   - **L0 (Background missions):** Multiplexed `mission_presentation` + `inbox_answer_push` summaries (`<= 1Hz` activity label, status, `max_seq`, context revision, finalized answer `<= 8KB`) — **0 background `text_delta` subscriptions**.
   - **L1 (Visible Inbox top 3–5 on scroll settle):** Seed `< 15KB` local `mission_tail_<id>` cache + validate `max_seq` (`<= 2` concurrent `P2` fetches, respecting `OrbBackgroundSync` constrained-link budget).
   - **L2 (Intent pre-warm — `pointerdown` / `ACTION_DOWN` / `/btw` typing / push notification arrival):** Immediate `P1` `/open` delta fetch + off-main-thread Markdown pre-parse (~100–150ms head start before navigation transition completes).
   - **L3 (Focused mission + open `/btw`, max 2):** Full live `delta_mode: "incremental"` subscription (`max_payload: 256`).
   - **L4 (On-demand detail):** `/tool-calls/:callId` on `WorkFold` expand; `before_seq` / `gap` fill on upward scroll.

---

## 4. Parallel Execution Tracks (Disjoint File Ownership)

### Track 1 — Lean Spec, `OrbCore` Wire Contract & `liborb_kernel` Gate (`lean/OrbCore/**`, `lean/Orb/**`, `shared/orb-spec/**`)
- Author `lean/OrbCore/OrbCore/Spec/TranscriptLattice.lean` proving semilattice convergence, turn non-shrinkage, immutable classification, and revision-ordered context updates; export scalar admission/merge steppers in `liborb_kernel` and generate `shared/orb-spec/fixtures/transcript-lattice.json`.
- Fix `queryTailTurnsMinSeq?` (`Store.lean:6181`) header-row + `LIMIT (clamped + 1)` + human-turn filter + byte cap.
- Update `/api/control/missions/:id/open` (`Control.lean:4776`): default `include_history=false` and `max_payload=256`, support `known_revision` O(1) `unchanged: true` short-circuit, implement `tail_on_lag=1` (`gap_spine` + `gap` + newest raw tail), return revisioned `context` and indexed `active_btw` summary, and remove dead/duplicate `/snapshot` routes once clients migrate.
- Stamp authoritative `metadata.presentation` (`"user" | "automatic_reminder" | "child_settled" | "background_wake"`) and `origin` / `delay_seconds` at `user_message` write time + deterministic legacy fallback.
- Add `OrbCore` unit/integration tests (`TurnOutcomeTests.lean`).

### Track 2 — Desktop Monotonic Store, Blink Elimination & VSync Coalescer (`orb/src/**`, `orb/tests/**`)
- Delete `startPreview` / `/snapshot`, `buildColdTranscriptStaged` / `stagedPending` / `waitingForHistory`, `partialDelta → forceFull`, `reminderMessages()` tool-scan heuristic, `syncing() && !working()` `<ActivitySkeleton />`, and double 16ms `setTimeout` batching.
- Replace `missionCache.ts` snapshot overwrites with the `IntervalSet<Seq>` monotonic reducer (`TranscriptLattice` conformance tested against `shared/orb-spec/fixtures/transcript-lattice.json`), fix `withOptimisticUsers` (`receipt === true` only + preserve `source`), switch `TranscriptReducer` to deterministic sequence/ID keys, and fix unopened warm-sub cursor latching.
- Wire revisioned `context` ring, bounded `older()` pagination with `reuseUnchanged` + anchor preservation, single `requestAnimationFrame` + `batch()` live delta gate, `pointerdown` `P1` pre-warm, and 1-RTT `active_btw` loading in `SideQuestionPanel.tsx`.
- Add chaos permutation replay test (`orb/tests/transcript-monotonic-c1797eda.test.tsx`) + Playwright browser E2E test verifying zero DOM shrink, zero bubble↔reminder flips, and zero context-% regressions.

### Track 3 — Android 120Hz Block Virtualization, Multiplex Sync & Instant `/btw` (`android_dashboard/**`)
- Implement `TranscriptLattice` conformance test (`OrbTranscriptLatticeTest.kt`) reading `shared/orb-spec/fixtures/transcript-lattice.json` + JNI `liborb_kernel.so` gate.
- Migrate `OrbBackgroundSync.kt` from 24 individual SSE connections to 1 multiplexed `orb-sync.v1` WebSocket (L0 summaries for background, L3 full delta stream for focused mission + open `/btw` only) + push-notification delta prefetch, Inbox settle L1 prefetch, and `PressInteraction.Press` L2 pre-warm + `< 15KB` `mission_tail_<id>` fast cache (updating `docs/specs/client-persistence.md` & passing `scripts/check_state_inventory.py`).
- Upgrade `OrbConversation.kt` + `OrbRichText.kt` to `reverseLayout = true` Frame-0 bottom anchoring (removing `alpha = 0f`) and per-`OrbMdBlock` `LazyColumn` virtualization + on-demand `/tool-calls/:callId` expansion (`max_payload=256` on `/open`).
- Upgrade `OrbSideAgent.kt` to 1-RTT `active_btw` latest-thread-first rendering + `/btw` typing/settle pre-warm, paginating older rotated `/btw` threads lazily.

### Track 4 — Specs, Regression Ledger & End-to-End Verification (`docs/**`, `scripts/**`)
- Author `docs/specs/transcript-monotonicity.md` documenting the semilattice, wire contract, and L0–L4 streaming tiers.
- Record verified regression entries (`REG-016`..`REG-019`) in `docs/REGRESSION_LEDGER.md` and validate with `python3 scripts/check_regression_ledger.py` and `python3 scripts/check_state_inventory.py`.

---

## 5. Acceptance Gates & Operational Rules
1. **Zero-Blink Chaos Property (CI Gate):** Replaying the `c1797eda` 50-turn / 600-tool / 6-trailing-reminder fixture under all random permutations of disk cache, `/open`, `gap_spine`, `loadOlder`, and live WS arrival orders produces **0 turn-count decreases**, **0 bubble↔reminder classification flips**, **0 downward context-revision regressions**, **0 reconnect `<ActivitySkeleton />` mounts**, and **identical final projections** on Lean, Desktop, and Android.
2. **Wire & Frame Budgets:**
   - Warm idle reopen on unbroken WS: **0 HTTP GETs** (`< 150B` `unchanged: true` when HTTP-validated).
   - Cold 200-tool `/open` payload: **`< 64 KB`** (down from `~850 KB` + legacy `history`).
   - Android cold cached open: **`alpha == 1f` on Frame 0** (`< 16ms` to visible bottom turn), **`<= 1` WebSocket / `0` background SSE streams**, and **`< 4ms` per-frame layout** while streaming a 30 KB Markdown response.
3. **Fleet & CI Hygiene:**
   - Run Lean/PR/build workers strictly on build-capable fleet hosts (**`uruk`**, **`ashur`**, or **`dgx-spark`**—never `babylon`, `nippur`, or `lagash`), bounded by `ORB_TURBO_LEAN_JOBS=2 ORB_TURBO_LEAN_MAX_MB=6144`.
   - Two-tier review on every PR: read-only **Gemini 4 Carbon** architecture/invariant audit first, targeted fix verification second; merge only when all required CI checks (`Test`, `Orb Desktop Shell`, `leanui-parity`, `Orb browser`, Android unit/lint, `check_regression_ledger.py`, `check_state_inventory.py`) are 100% green.
