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

**R1: A hung remote turn is stopped, not left `active` and `healthy`.** A turn is
hung when its mission is `active`, owns a live remote job, and has recorded no
transcript event or job-specific progress for the silence budget. The initial
clock starts at job creation. An in-place delta can advance the sequence of an
older row, so compare the newest current and legacy sequence timestamps.
Whether a wake-up is waiting does not matter.

On 19 December 2026 a parent was silent for an hour while its Antigravity
workers were still compiling. A successful poll alone proves nothing. Track
authenticated calls from the job's own MCP session and live inference lease,
and advances in the mission's Antigravity transcript times. Sample job CPU
during quiet periods. At least 250 ms of CPU per 10 s buys one more silence
window, but CPU alone can never extend a turn beyond four hours since its last
non-CPU progress (ORB_MAX_CPU_ONLY_SILENCE_SECS, at least the silence budget).
No CPU reading is unknown, not idle: a worker from before CPU reporting, or a job
it cannot measure, gets the same four-hour cap. So does a Claude Code turn that
ended with background jobs running. `claude -p` sends its `result`, stays open,
and starts a new turn itself when a job ends, so Core shows "Waiting for
background jobs" and leaves it alone. A job queued for a slot has not started:
the wait renews the window and never counts as silence, however long it lasts.
Core samples activity every minute while the log produces output that never
reaches the transcript, and every ten seconds while a measured job is quiet.
A first observation, idle timers, repeated measurements, or counter resets do
not renew that window. Activity labels are transient and never count as work.
Recheck generation, job identity and evidence before committing a stop. A
replaced job must never be cancelled on behalf of its predecessor.

For remote Antigravity turns, route writable delegation and workflows through
Orb child missions so the parent can track progress. Only research subagents
may use native delegation.

When the turn is hung, the scheduler persists `cancel_requested` for the job and asks
the node to cancel it. In one transaction it also:

- moves the mission to `interrupted` with `terminal_reason = hung_run`, at the
  same generation;
- closes the generation's `mission_runs` row.

Any due wake-up then fires in the same tick, and a parent waiting on the mission
is notified. The status event carries only the reason, so clients show one card.
The transcript says how long the turn was silent and names its last
event, for example a tool call that never returned.

The budget is `ORB_HUNG_RUN_SECS`: 3600 s by default, never below 300 s. It is
longer than any harness tool timeout. A turn that writes even one event within
the budget is never stopped. An unreadable event timestamp counts as activity.
Local (Core-host) turns are not covered, because they have no remote job.

This rule covers what the job poller's first-event watchdog
(`harness_no_output`, `SANDBOXED_TURN_FIRST_EVENT_SECS`, 15 min) does not. That
watchdog fires only for a turn that has written nothing at all. On 2026-12-09,
mission `947ca1fd…` was stopped by that watchdog after 15 minutes of silence.
Mission `fbd68afa…` on the same node went silent after a shell `tool_result` and
stayed `active`/`healthy` for over an hour.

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
   interrupted (`hung_run`) and its job is set to `cancel_requested`. Two turns on
   another node, with nothing scheduled, are stopped the same way: one has an open
   shell call, the other went silent after a `tool_result`. One stays running at
   20 minutes of silence; both are stopped once past the budget. Each stop names
   the last event.
4. The wake-up parks with `parked:node_cordoned:uruk`. No job is submitted and
   all twelve rows stay armed. The park event appears once, not once per tick.
5. The mission is moved off the node. One turn carries the wake-up and all eleven
   notices, no row is left armed, and nothing fires again.

## Timer ownership

Time is a scheduling condition. A mission timer may be replaced by another
mission timer and follows the mission across turns and handoffs. Empty-turn,
transient-turn, Antigravity quota and Google AI Plan retries are one-shot
occurrences owned by the originating run, even on older rows with an empty
job ID. Their source names are reserved for internal writers.

An unrelated timer cannot replace a claimed retry during failed-launch
settlement or restart recovery, and a retry cannot displace a timer. A new
turn fences an armed retry with `stale_run_generation`. Transfer leaves it
on the source, where archive retires it with `owner_terminal`. A retry on the
destination does not occupy its timer slot.

## RUN-02 local tool silence

`tickLocalHarnessSupervisor` in `OrbCore/Control.lean` checks unfinished
foreground tools against the longer of the ordinary local silence interval
and the existing `ORB_HUNG_RUN_SECS` limit (default one hour). A stale
activity cannot postpone interruption beyond that interval. Completing the
tool restores the ordinary interval. A live interactive request waits for
an answer, which restarts the silence clock. Neither condition changes the
exit grace for a dead process. Only active missions at the observed
generation can be claimed.

`R18LivenessTests.testLocalSupervisionAndScopes` exercises the tool deadline,
a completed tool, and a pending question with a real answer.
