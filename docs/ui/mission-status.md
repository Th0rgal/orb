# Mission status truth

`orb/src/missionStatus.ts` owns mission activity, effective status and presentation.
Sidebar glyphs, accessibility labels and the transcript header consume that owner;
components must not decide that a turn-end receipt means the mission is done.

## Facts and precedence

- A warm or focused status event replaces both status and reason, including a
  missing reason (clear). Lag and reconnect refresh the fenced detail snapshot.
  For `awaiting_user`, switching between `awaiting_wakeup` and `remote_goal_blocked`
  must change the Goal label and Resume Goal together, in either direction.
  Neither detached transcript catch-up nor warm subscription eviction certifies
  detail freshness. Reattach reads fresh detail even with a settled transcript.
  Only a read covering the latest gap in the same connection scope can clear it.
- Project history determines page membership, not freshness. Admit history then
  live observations per ID before filtering extras. Only nonnegative safe integers
  order generations and revisions; unavailable fences defer to the next comparison.
  Placement observations and acknowledgements accept the same integer range.
  Recheck effective placement after admission so a move out of a project also
  removes the row from that project's folder actions.

- A local run or current remote job executing/queued is running/queued. A bounded
  send-now handoff bridges the stop/start gap, never an old successful job.
- A failed job or failed Core status remains failed and visible, not successful.
- `live_children_count > 0` means background work is running, including children
  omitted from the sidebar page. It does not mean the parent's harness is running;
  do not show a parent's startup/progress timer for a child.
- A nonempty continuation summary (including count-only responses), or
  `terminal_reason = awaiting_wakeup` (top-level or execution receipt), means
  waiting for wake-up. Show the scheduled time when `next_at` is available.
  Overdue time is not proof of cancellation: only authoritative removal clears it.
- With no pending work, `awaiting_user` waits on the user; `completed`/`succeeded`
  is done. A turn ending is not sufficient proof of mission completion while
  children or a wake-up remain.
- A finished remote job may override a stale running status, but may not erase
  the mission's pending work. Unknown status is quiet, never green success.

Explicit permission/question requests remain actionable. Wake-up delivery errors
remain attention states. Status derivation does not mutate the Core status, queue,
or stop-button semantics. The glyph occupies the same space for all states and
uses existing light/dark tokens and keyboard-accessible wake-up controls.

## Remote launch feedback

The desktop transcript shows “Preparing launch” while the request is in flight.
On the first remote turn, an active Core snapshot or a running job shows
“Waiting for <harness> output”. Acceptance confirms dispatch, not the time of an
upstream model request. A tool call, thinking or assistant text in the current
turn changes the row to “Working”. Queue, handoff and termination keep their
existing precedence. Elapsed time never advances a phase.

## Required replay

Reproduce ldgr: running parent → arm wake-up → parent turn completes while a
child is live → child ends → awaiting_user/awaiting_wakeup arrives → refreshed
completed snapshot still has the continuation → continuation explicitly removed.
Neither the sidebar nor header may show done before the final removal. Repeat
with the job-end event arriving before the mission status event and with only
terminal_reason available. A plain awaiting_user mission without pending work
must not be shown as running. Tests cover the pure owner and rendered glyph;
header tests consume the same derivation.

## Terminal snapshot reconciliation

A mission read (`GET /api/control/missions/:id`, a list row) is a full snapshot.
On desktop, `orb/src/missionSnapshot.ts` (consumed by `mergeIncomingMission` in
`orb/src/mission/MissionView.tsx`) owns snapshot admission and follow-up
reconciliation:

- Fence by `run_generation`, then `state_revision`, then `updated_at`. When
  either side omits `run_generation` (for example a mission list row, which
  carries `state_revision` and `updated_at` without `run_generation`), ordering
  falls through to `state_revision`, then `updated_at`. A snapshot from an older
  run generation, or with a lower state revision in the same (or unrecorded)
  generation, is discarded even when its `updated_at` is equal or newer. A late
  terminal snapshot never ends a newer turn.
- Core emits `status`, `terminal_reason`, `run_generation`, `state_revision`,
  and `updated_at` on mission snapshots (and omits `remote_job`, `queue_wait`,
  `execution`, and `recovery`). An admitted snapshot clears any stale execution
  fields the client still holds (`withOwnedExecution`), so a terminal snapshot
  clears the `"Starting …"` working row and any launch/status banner. The
  network-health Reconnecting chip (`orb/src/networkHealth.ts`) reflects client
  link and poll health rather than mission snapshots, so a mission snapshot
  cannot decide it.
- A follow-up that Core has not acknowledged when an admitted ended snapshot
  (`completed`, `succeeded`, `failed`, `not_feasible`, `error`, `errored`,
  `timed_out`, `cancelled`, `interrupted` — never `READY_STATUSES` such as
  `awaiting_user`, where the turn ended and Core hands over the next queued row)
  newer than the send arrives is shown as **Not sent** with Retry, unless its id
  is still listed in `GET /api/control/queue` or its content was delivered after
  it was posted. A row Core still lists in the queue is real and is never marked
  `not_sent` or `discard`; on an ended mission, listed queue rows are labeled
  as not delivered (`Not delivered`) and Send uses delete-then-send (sending
  only after `DELETE /api/control/queue/:id` returns `200` or `404` with
  `"message not in queue"`).
- A queued card comes only from Core's live queue (`GET /api/control/queue`) or
  from this client's own not-yet-acknowledged send. A transcript receipt
  (`user_message` with `queued: true`) only bridges the gap until a queue poll
  that started after the receipt was seen settles; if that poll does not list
  the id, the card is gone (`RemoteQueue.tsx`, `confirmedSeenAt`). Core's
  delivered `user_message` for a queue follow-up carries the queue message `id`,
  so the receipt also retires by id.
- `DELETE /api/control/queue/:id` answers `200` (cancelled), `404 "message not in
  queue"` (unknown or already cancelled), `409 {"error":"already_claimed"}` (being
  sent) or `409 {"error":"already_delivered"}` (delivered / crash tombstone). Clients
  drop the card silently on `already_*` and never show a raw JSON body.
- A terminal mission shows no pending-turn row ("Starting <Harness> on <node>…")
  unless this client has its own send in flight (`pendingTurnAllowed`).

Required replay (`shared/orb-spec/fixtures/mission-terminal-reconcile.json`):
the 734c3bb7 order from Core-emitted fields (`status`, `terminal_reason`,
`run_generation`, `state_revision`, `updated_at`: running turn, Core restart,
completion from another session, and a stale replay), list-row vs detail-snapshot
ordering when `run_generation` is absent on the list row, a Core restart that
replays an older generation, and a delayed terminal snapshot after a newer turn
started.

## Mobile gap

Desktop derivation and `live_children_count` consumption are not yet mirrored by
iOS/Android. Port the same precedence and replay fixtures, rather than inventing
platform-specific completion rules.

### Live status ordering and stable footer

For each mission and connection, compare a status event with the displayed
snapshot and the last accepted stream position before changing execution
state. Use the existing kernel snapshot ordering (generation before revision,
then server time). Arrival time is never evidence of freshness. An event at
the same revision cannot contradict the snapshot. A legacy notice without
ordering evidence against a versioned snapshot requests reconciliation.
A late list read cannot undo a newer accepted revision. A reconnect may
reset the stream position but cannot reset the displayed revision.

Replay generation 163, revision 329, waiting for wakeup. Deliver alternating
active/waiting notices from revision 328. Neither the reminder, Stop,
transcript offset nor goal visibility may change. Revision 330 active must
still start a turn. A finished job losing its node cannot erase an explicitly
remote goal. A scheduled wakeup is waiting even when the goal remains active.
Main and side threads preserve an in-flight wheel movement across dock resize.
These are client regression obligations, not a proof of transport ordering.

### Desktop sidebar after a stream gap

On presentation reconnect, coalesce a list read with pending invalidations.
If the live window still says running and a project page reports a newer
blocked turn, project the newer execution facts onto both native copies before
selection. Use the same snapshot admission as projectPageRows. Equal fences
keep the live optimistic send. A later generation can start running again.
Warm up to three recent top-level attention rows through the existing background
transcript queue, independent of Inbox settings. Opening must never wait for
this speculation. See nativeChromeBridge.test.ts and priority-render-and-sync.test.tsx.
