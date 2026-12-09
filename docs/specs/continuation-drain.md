# Draining continuations of a busy mission

A mission's continuations (time wake-ups, `notify-parent` child-completion
notices, job wake-ups) fire only while the mission is idle. This spec covers
what happens when they pile up behind a busy or stuck mission. The scheduler is
`tickContinuationScheduler` in `lean/OrbCore/OrbCore/RemoteDispatch.lean`. The
general contract is in [SCHEDULED_CONTINUATIONS.md](../SCHEDULED_CONTINUATIONS.md).

## Incident (2026-12-09)

Two coordinator missions (`24baa92d…`, `947ca1fd…`) stopped for hours:

1. A turn ran a shell tool call that hung on node `uruk` (scope launch failure,
   PR #2539). The mission stayed `active`.
2. A time wake-up came due (10:08:56Z, `automation-manager`) and eleven child
   missions settled (`child_mission_completed`, `notify-parent`). While the mission
   was `active`, none of them could fire. It was still `scheduled` at 16:15Z.
3. `uruk` was then cordoned. Each `POST …/interrupt` let the scheduler release
   exactly one continuation. That continuation dispatched a new turn to `uruk`,
   because placement sticks to the recorded node. That turn hung as well. It took
   11–12 interrupts to drain the queue.

## Rules

**R1: A hung turn does not hold a wake-up indefinitely.** A turn is hung when all
of the following hold:

- its mission is `active` and owns a live remote job;
- a time wake-up of the current `run_generation` is overdue by the silence budget;
- the turn has recorded no transcript event for the same budget. Without a newer
  event, the job's start time counts as its last activity.

When this happens, the scheduler persists `cancel_requested` for the job and
asks the node to cancel it. In one transaction it also:

- moves the mission to `interrupted` with `terminal_reason = wakeup_hung_run`,
  at the same generation;
- closes the generation's `mission_runs` row.

The overdue wake-up therefore fires in the same tick. The transcript shows why
the turn was stopped.

The budget is `ORB_WAKEUP_HUNG_RUN_SECS`: 3600 s by default, never below 300 s.
It is longer than any harness tool timeout. A turn that writes even one event
within the budget is never stopped.

An unreadable event timestamp counts as activity. Local (Core-host) turns are
not covered, because they have no remote job.

**R2: Child-completion notices are folded into a single turn.** A continuation
can win its claim and launch. Every other armed `child_mission_terminal` row of
that mission and generation in the same scheduler page that is due and outside
launch backoff is then folded into the turn:

- its prompt is appended to the launched prompt, with one transcript
  `user_message` that lists `coalesced_continuation_ids`;
- once the launch is accepted, the row is retired as `phase = 4`,
  `error = coalesced:<primary id>`.

If the launch fails, the folded rows stay armed. A remote Goal dispatch is never
folded.

**R3: A continuation never dispatches onto a cordoned or hung node.** Before a
continuation is claimed, the scheduler resolves the mission's node. If the node
has an operator cordon (`node_state.json`) or a node-monitor hang cordon
(`node_api_hangs`, two or more strikes), the continuation is parked:

- it stays armed (`phase = 1`), and its retry budget is not used;
- `error = parked:node_cordoned:<node>` (or `parked:node_hung:<node>`) appears in
  the mission's `continuation.items`;
- one `error` transcript event names the node;
- no other row of that mission is examined in this tick.

The continuation fires once the node is uncordoned or the mission is moved, for
example by a machine transfer. `auto` targets are already placed away from
cordoned nodes by `AutoPlacement`.

## Replay test

`verifyBusyMissionDrain` in `lean/OrbCore/OrbCore/WakeupRestartTests.lean`
replays the incident in order:

1. A mission is pinned to `uruk` and its turn is running. A time wake-up comes due
   and eleven children settle.
2. A transcript event inside the budget keeps the turn alive.
3. `uruk` is cordoned and the turn stays silent past the budget. The turn is
   interrupted (`wakeup_hung_run`) and its job is set to `cancel_requested`.
4. The wake-up parks with `parked:node_cordoned:uruk`. No job is submitted and
   all twelve rows stay armed. The park event appears once, not once per tick.
5. The mission is moved off the node. One turn carries the wake-up and all eleven
   notices, no row is left armed, and nothing fires again.
