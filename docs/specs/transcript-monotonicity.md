# Transcript Monotonicity, Wire Contract & Two-Tier Streaming

Status: authoritative behavioral specification governing `OrbCore` (`/open`, `/stream`, `/sync`), `liborb_kernel` (`TranscriptLattice`), Desktop (`orb/src/`), and Android (`android_dashboard/`).

## 1. Motivation & Core Principle

A conversation view must behave like revealing an existing document, never like several competing clients reconstructing it. Disk hydration, HTTP `/open`, upward pagination, and live WebSocket deltas are transports feeding **one monotonic join-semilattice reducer**. None may shrink a materialized view, flip a message's presentation class, or regress an authoritative context-usage measurement.

## 2. State Decomposition & Join-Semilattice

Every open conversation `(missionId, epoch)` separates three orthogonal dimensions:

1. **Content State (Join-Semilattice):**
   - `epoch`: monotonic history epoch (changes only on explicit server `reset: true`).
   - `rawIntervals: IntervalSet<Seq>`: disjoint union of contiguous covered raw-event sequence intervals `[lo, hi]` (e.g., cached `[1, 300] ∪ fresh tail [1001, 1200]`).
   - `spineSeqs: Set<Seq>`: conversational spine events (`user_message`, finalized `assistant_message`, `error`) bridging unhydrated gaps between `rawIntervals`.
   - `rows: Map<RowKey, Row>`: normalized rows keyed by immutable server identity (`<kind>:seq:<sequence>` or `user:client:<client_message_id>`), never by slice-relative reducer ordinals (`++next`).
   - `historyStart: Option<Seq>`: authoritative earliest sequence boundary when known.
2. **Transport State:** `Offline ↔ Connecting ↔ CatchingUp ↔ Live` (never clears or shrinks `Content`).
3. **Authoritative Telemetry:**
   - `generation: Versioned<GenerationState>`
   - `context: Versioned<ContextUsage>` (`{ epoch, revision, used_tokens, limit_tokens }`).

### Required Invariants (Fixed `epoch`, Absent Explicit `reset: true` or Tombstone)

| Invariant | Rule |
| --- | --- |
| **Semilattice convergence** | `join s s = s`, `join a b = join b a`, `join (join a b) c = join a (join b c)`, `s ≤ join s t`. Out-of-order disk, `/open`, `gap_spine`, `loadOlder`, and WS frames converge to the same projection. |
| **Turn non-shrinkage** | Finalized non-queued turn count is monotonically non-decreasing: `|turns(join s t)| ≥ |turns(s)|` and `rawIntervals ⊆ rawIntervals'`. |
| **Detail monotonicity** | Per-row detail only increases: `Absent < SpineSummary < TruncatedRaw(256B) < EnrichedFullRaw`. Cached `/tool-calls/:callId` expansions survive subsequent summary refreshes. |
| **Context-free classification** | `presentation ∈ {"user", "automatic_reminder", "child_settled", "background_wake"}` is stamped at write time on `user_message` metadata (with a deterministic server-side fallback for legacy rows) and is invariant across slicing. Clients must never infer reminders by scanning neighboring `schedule_wakeup` tool calls. |
| **Irreversible finalization** | Late `text_delta` frames cannot reopen a finalized assistant bubble. |
| **Revision-ordered context** | `context` updates iff `(in.epoch, in.revision) > (cur.epoch, cur.revision)`. Slicing/pagination never recomputes header `%` from `viewItems()`. |
| **Cursor coverage** | `appliedThrough` / `sub.cursor` advances to `S` only when `rawIntervals` (or contiguous `rawIntervals ∪ gap_spine`) covers through `S`. Unopened live subscriptions with empty streams must not latch `sync_caught_up.cursor`. |

## 3. Wire Contract (`OrbCore`)

### 3.1 `GET /api/control/missions/:id/open`
- **Defaults:** `include_history=false`, `max_payload=256` (truncating only `tool_call` / `tool_result` payloads; `user_message` and `assistant_message*` stay intact; full tool details load on demand via `GET /api/control/missions/:id/tool-calls/:callId`).
- **Bounded Tail (`tail_turns=N`):** `queryTailTurnsMinSeq?` selects the `N`-th newest **human** (`presentation == "user"`) non-queued turn (accounting for SQLite header rows with `LIMIT N + 1`) and respects `max_tail_bytes` (`131072` default).
- **O(1) Idle Reopen:** When `since_seq == max_seq` and `known_revision == state_revision`, returns `{ "protocol": 1, "unchanged": true, "max_seq": max_seq, "state_revision": state_revision }` without serializing events or mission history. When `orb-sync.v1` presentation sync is unbroken and local `appliedThrough == serverMaxSeq`, clients skip HTTP `/open` altogether (`0` requests).
- **Tail by activity:** `limit` counts every event except `thinking`, so thoughts never push recent tool calls and messages out of the page. The page still covers one contiguous range. Within `max_tail_bytes`, thoughts get at most half: past that, they are cut to what is left, at least 256 bytes, with `truncated: true`. A page that returns every row since the cursor reports no `gap`, even when a rewritten row left unused sequences behind.
- **1-RTT Gap Reconciliation (`tail_on_lag=1`):** When `since_seq = C` and `max_seq - C > limit`, `/open` returns the newest `limit` raw events (`events: [T..max_seq]`), conversational `gap_spine` rows in `(C, T)`, and `gap: { "from_seq": C + 1, "to_seq": T - 1 }`. Clients merge without wiping `[1..C]` (`forceFull` is never used for lag).
- **Bundled Telemetry & `/btw` Pointer:** Returns revisioned `context: { epoch, revision, used_tokens, limit_tokens }` and indexed `active_btw: { mission_id, status, max_seq, unread_count, updated_at, preview }` so `/btw` opens in 1 RTT without crawling `btw-parent:*` tags.

### 3.1.1 Thoughts
- **One thought is one event.** Claude Code, Pi and OpenCode over ACP stream thoughts. Core keeps one `thinking` row per thought and rewrites it, with a new sequence, at most twice a second: `{ content, thought_id, done }`. `content` is always the whole thought so far. Clients key the row by `thought_id` and never shorten it. The log's end closes a thought that was cut off. Other harnesses report whole thoughts, with `done: true` and no `thought_id`, and these are never joined or replaced.
- **Rows stored before 22 December 2026** hold one piece each. On `claudecode` and `pi` missions Core marks them `fragment: true`. `/open` joins neighbouring pieces into one row at the last piece's sequence, with `from_sequence` naming the first. When such a row opens the page, `gap` and `next_cursor` still end at its own sequence, as installed clients expect. Pieces read again below it are dropped. Clients join adjacent pieces, and a joined row replaces the pieces it covers unless it is a shortened copy. OpenCode rows from before that date stay as stored, because they can be either pieces or whole thoughts.
- **Names:** a `tool_result` without a tool name, or with the placeholder `tool`, keeps the name of its call.

### 3.2 Two-Tier `orb-sync.v1` Streaming & L0–L4 Preloading
- **One WebSocket per client** (`/api/control/sync`):
  - **L0 (Background missions):** Multiplexed `mission_presentation` + `inbox_answer_push` summaries (`≤ 1 Hz` activity, status, `max_seq`, context revision, finalized answer `≤ 8 KiB`); **0 background `text_delta` streams and 0 per-mission background SSE connections**.
  - **L1 (Visible Inbox settle):** Validate top 3–5 unread/live missions via `< 15 KiB` local `mission_tail_<id>` cache (`≤ 2` concurrent `P2` fetches, gated by link budget).
  - **L2 (Intent pre-warm):** `pointerdown` / `ACTION_DOWN`, `/btw` typing, and push-notification arrival trigger `P1` `/open` delta fetch + off-UI Markdown pre-parse.
  - **L3 (Focused mission + open `/btw`, max 2):** Full live `delta_mode: "incremental"` subscription (`max_payload: 256`), coalesced once per VSync (`requestAnimationFrame` + `batch` on Desktop, `withFrameNanos` on Android).
  - **L4 (On-demand):** `/tool-calls/:callId` on `WorkFold` expand; `before_seq` / `gap` fill on upward scroll.

## 4. UI Rendering & Scroll Anchoring

- **No competing preview/staging overwrites:** `startPreview` (`/snapshot`) and `buildColdTranscriptStaged` (`stagedPending`) are removed. `<ActivitySkeleton />` renders only when `awaiting() && items.length === 0`.
- **Running turn without activity:** until the first read finishes, the working row says "Loading activity…". After 8 seconds, or when the read fails, a Retry starts a new read. Nothing already shown is removed, and live events held for that read appear once it stalls.
- **Android Frame-0 bottom anchoring:** `LazyColumn(reverseLayout = true)` eliminates the `alpha = 0f` mask and multi-frame bottom-scroll startup; turns flatten into per-`OrbMdBlock` lazy items keyed by `(seq, blockIdx)` with `contentType` recycling.
- **Desktop virtualization & bounded pagination:** Sequence-keyed rows with `content-visibility: auto`, `reuseUnchanged` on every `loadOlder` commit, and bounded upward auto-fill (max 2 pages, never looping on collapsed reminder histories).

## 5. Verification & Conformance

- **Lean Proof & Kernel Gate:** `lean/OrbCore/OrbCore/Spec/TranscriptLattice.lean` + `liborb_kernel` exports + shared fixture `shared/orb-spec/fixtures/transcript-lattice.json` executed by Lean, Vitest (`orb/tests/`), and JUnit (`android_dashboard/`).
- **Chaos Replay (`c1797eda`):** 50-turn / 600-tool / 6-trailing-reminder fixture replayed under randomized disk, `/open`, `gap_spine`, `loadOlder`, and WS arrival orders asserting 0 turn shrinks, 0 bubble↔reminder flips, 0 downward context regressions, 0 reconnect skeletons, `< 64 KiB` cold `/open`, `0` idle-reopen HTTP GETs on live WS, and Android Frame-0 `alpha == 1f` with `0` background SSE connections.

### Scheduled messages on reconnect

A multiplex `seq-N` placeholder identifies the same log position as stored
sequence N. It is not a client message ID. Replay of a delivered reminder
must keep its original position, including when a reconnect races the open
response. Six hourly wakes interleaved with answers must still end on the
last answer. Two identical instructions at different sequences remain two
turns. Preserve explicit client IDs, genuine opaque IDs and pending sends.
See the multiplex replay in `orb/tests/zero-wait-perf.test.ts`.
