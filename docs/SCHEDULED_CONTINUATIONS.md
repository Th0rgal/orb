# Scheduled continuations

Core owns wake-up delivery. An idle turn with a pending continuation is not a
completed mission. Orb renders a small ticking clock, preserves the running
spinner and permission/error priority, and disables animation for reduced motion.
The clock opens the pending wake-ups with their reason, local date/time and
Resume now / Cancel actions. Folder badges prefer running work over scheduled work.

## Contract

Mission list and detail responses add optional `continuation: {count, items}`.
Each item has `id`, `state`, `next_at`, `trigger`, `reason` and optional `error`.
States are `scheduled`, `queued`, `waiting_for_client`, `error`; local requests
not yet acknowledged by Core use `pending_sync`. Armed wake-ups superseded by a
newer `run_generation` (`WakeupPhase.superseded`, `phase = 3`) and one-shot
occurrences whose turn has already launched (`phase = 4` or `run_generation`
behind `missions.run_generation`) are retired from `continuation.items` rather
than projected as delivery errors or stale queued items. `scheduling` describes the
integration's transport and native support; it is not a probe of the installed CLI.

`POST /api/control/automations/:id/action` accepts `{"action":"resume"}` or
`{"action":"cancel"}` for one-shot wake-ups. A cancel that loses the race to
delivery returns 409. `POST /api/control/missions/:id/continuations/cancel`
revokes future wake-ups and undelivered server outbox entries for that mission.
Stopping a hosted mission or explicitly stopping a local mission invokes this
revocation. Reporting an interrupted local process preserves its wake-ups so
queue advancement and machine transfer can continue safely. Hosted Stop also persists
a run-generation fence before terminating the runner, including each child in the
cancellation cascade. Late wake-up registrations from that generation are rejected,
even after a Core restart; a new mission run can register wake-ups again. The actor
also rejects already-queued delivery commands whose occurrence was revoked by Stop.
The main queue rechecks revocation at dequeue; scheduled messages cannot bypass
that check through a parked native session.

Core-hosted local launches reserve a running `mission_runs` row in the same
transaction that advances the mission and claimed wake-up generation. A live
owner, a previously consumed generation or a missing insert prevents launch.
A failed launch after reservation leaves a terminal run with `launch_failed`.
The scheduler can then retry at a new generation.

The scheduler records its generation when claiming an occurrence. Once Core
owns its listen socket, it can return an unbound claim to the schedule when
the mission is idle and the original generation still owns the claim.
An ordinary completed mission is idle. Terminal owners, including completed
remote goals, retire unbound claims without replay.
A newer timer supersedes the old one. Local launches advance the occurrence
generation and remote submissions bind a dispatch job, so neither is replayed.
Restart checks for a prompt by continuation and request ID after the event
sequence captured at the first claim. Replacement clears that boundary so
an earlier occurrence cannot suppress a new prompt. Merely opening the store never takes
over a claim. Remote Goals retain their own recovery except for unbound scheduler claims
on finished or dead owners, which retire without replay.

On upgrade, Core recognizes a resolved, non-client user decision by its
original decision payload, resolution, source and one-shot request identity.
An idle, unbound decision at the current generation can resume if there is
no local run receipt. A local receipt could be the asking turn or a reserved
answer. Core shows `decision_delivery_uncertain` and allows a fresh decision
instead of replaying the choice. Manual, client and bound claims are untouched.

Before a remote POST, Core binds each folded child notice's ID and request
ID to the pending job. Acceptance and reconciliation retire those exact
occurrences in the same transaction as the primary. A replaced notice
stays armed. A lost reply alone never consumes a notice. Older jobs without
a companion receipt cannot authorize retiring children by ID alone.
Core logs and ignores malformed child entries while reconciling the
primary and all independently identified children.

A restored turn uses its saved companion IDs, request identities and prompt.
While the primary is claimed or waits to retry, those exact child occurrences stay off the
global scheduler page until the primary settles or is superseded.
A newly due child gets a separate turn. If the original prompt cannot be
reconstructed, Core stops automatic retries and reports
`wakeup_delivery_uncertain` in the mission list and details. For either
warning, inspect the transcript and run history, then send a new follow-up
if work is missing. Cancel wake-up dismisses the warning without resuming
or changing the original terminal claim.

An ordinary follow-up does not cancel the next wake-up. Reading/acknowledging
the preceding response also preserves automatic delivery of its wake-up.
Continuations that pile up behind a busy mission follow
[specs/continuation-drain.md](specs/continuation-drain.md). A turn that stays
silent past the hung-run budget is interrupted. Child-completion notices fold
into one turn. A continuation parks instead of dispatching onto a cordoned node.

Requests may include `variables.__wakeup_request_id`. Its mission-scoped UUID is
stable across retries; retrying returns the original automation. A replacement
wall-clock wake-up disables the previous timer and cancels its not-yet-dispatched
execution in the same SQLite transaction. Job-terminal watchers replace only a
watcher for the same job; they remain independent of wall-clock wake-ups.

Due one-shot wake-ups are staged transactionally in `automation_executions`, with
`trigger_source=durable_schedule`, a stable occurrence/message ID and the resolved
prompt. Admission retries reuse that ID; the normal message queue handles replay.
The record remains retryable until acknowledgement, including if completion raced
with acknowledgement. Delivery errors back off to five minutes. This is durable
at-least-once admission with message deduplication, not an exactly-once guarantee
for arbitrary external actions executed by the agent. General recurring
non-wake-up automations keep their existing scheduler behavior.

## Backend integration

| Execution mode | Transport |
|---|---|
| Hosted Claude print mode | Native `ScheduleWakeup` receipt awaited by the adapter; MCP also available |
| Hosted Codex / OpenCode | Common sandboxed MCP with mission-scoped action receipts and idempotency keys |
| Hosted Grok ACP | Common sandboxed MCP injected by the native launcher on session/new and session/load; legacy automation-manager fallback |
| Local Claude / Codex / OpenCode | Per-run orb-wakeups stdio MCP |
| Local Claude print mode | Successful native `ScheduleWakeup` also enters the local outbox |
| Local Grok | Same local transport via a credential-free Python command |

Native cron ownership is deliberately not advertised. Claude CronCreate/Delete/List
are disabled in managed print-mode runs so they cannot introduce an independent
scheduler. Grok native timers and its legacy hosted streaming transport are not
bridged; ACP MCP is the supported hosted path. Live CLI compatibility still needs
a smoke test against the versions deployed on each machine. Python 3 is required
for the local MCP/helper. Existing native timers created outside this integration
are not imported or cancelled.

The common MCP exposes `schedule_wakeup` and `schedule_job_wakeup` to executors.
The target mission comes from the authenticated session, never tool arguments.
Mutations return the standard durable action receipt; inspect `get_action` before
claiming registration succeeded. Job wake-ups enforce the existing job ownership
checks. The legacy automation-manager binary remains compatible.

## Local durability

Requests live in `~/.orb/wakeups/<account digest>/<mission>/`. The account digest
includes Core URL and JWT subject; no credentials are written into request files
or passed to the MCP process. A successful local tool response explicitly says
`pending_sync`. Orb syncs while open; Core alone decides when the wake-up is due.
An absolute UTC due time preserves the original deadline across offline periods.
Delivery back to the originating computer uses the existing durable client inbox
and local message queue. Neither another computer nor the API host executes it.
The computer must reconnect before local execution can start.

A validation rejection (400, 413 or 422) quarantines the local request without
blocking later requests. Orb shows the rejection with a Dismiss action. Missing
missions, authentication failures, conflicts and rate limits remain retryable.
Rejected, acked and cancelled request files are deduplication tombstones. Do not delete them
while an originating tool request could still be replayed. Stop also saves an
outgoing cancellation offline and removes queued local scheduled messages; an
already-dispatching message is governed by the existing local launch/stop fence.
Stop first persists a queue cancellation token. Inbox snapshots captured before or
during Stop cannot enqueue a scheduled message after it. Core's acknowledged
cancellation token releases this block; the acknowledgement survives frontend
reloads, and older tokens cannot release a newer Stop. Local result reports include
`scheduled_execution_id`, so a predecessor's completion cannot settle its successor.

## Validation

Focused Rust tests cover competing staging, restart recovery, replacement,
completion/acknowledgement races and cancellation of a client outbox entry.
Orb tests cover clock/spinner/attention precedence, the details dialog, folder
precedence and the existing local queue. `orb/tests/wakeup_mcp_test.py` exercises
actual independent helper processes, request deduplication, MCP receipts and
invalid requests. No deployment or live provider invocation is part of these tests.

ACP wire format reference: https://agentclientprotocol.com/protocol/v1/session-setup

Opt-in native checks in `orb/src-tauri/src/live_mcp_tests.rs` use a private
`ORB_MCP_LIVE_CONNECTION_FILE` and dedicated `local-runs` directory. Set
`ORB_MCP_LIVE_WAKEUP=1` for `live_native_mcp_roundtrip` to exercise the real CLI's
wake-up MCP, synchronize its receipt and cancel the timer. The separate
`live_native_wakeup_transport` check reuses that dedicated test mission to verify
the Python helper → native sync → Core → cancellation path without a provider.
Both tests are ignored by default and require an explicitly configured test Core.

Hosted and local turn completion uses the delivered message/occurrence ID, including crash and forced-stop paths. A predecessor cannot settle a later durable occurrence. Local connection recovery closes its process receipt without settling the occurrence until recovery finishes or its retry budget is exhausted.

Hosted transport retries reuse the completed message identity and postpone settlement until recovery succeeds or is exhausted. A parked remote build hands its occurrence to the stable terminal-receipt message ID; the stored alias survives admission races and restarts. Deferred terminal receipts retain that logical execution ID when no control actor is running; their scheduler dispatch keeps a separate outer ID to avoid self-deduplication during admission.

When capacity coalesces several deferred messages, every constituent execution is atomically bound to the actual turn before completion. The whole batch follows transport retries or a remote-build handoff together; unrelated occurrences are excluded.

Native remote-node continuations persist their owning job before submission. Only a
terminal node receipt settles that occurrence; poll loss does not. Quota replays
transfer the job binding while preserving the delivery identity and late ACKs.
Cloud mission details expose the same pending continuation projection as lists.
Lost remote admission ACKs are deduplicated against the persisted job binding and
accepted node handle. Terminal receipts acknowledge delivery durably; a quota wait
keeps the occurrence running, and a stale rejection cannot undo that acceptance.
