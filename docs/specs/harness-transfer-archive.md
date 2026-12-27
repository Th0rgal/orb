# Archiving the source of a harness transfer

"Transfer to another agent" replaces a conversation (the **source**) with a fork
on another harness (the **destination**). This spec covers the last step:
archiving the source. The steps before it are in
[mission-transfer-ux.md](mission-transfer-ux.md).

## The failure (production, 30 Nov 2026)

Source `cd03d8bd` (Codex, remote node) was a long-lived coordinator: 215
descendant missions, live workers, and armed `child_mission_terminal`
(`notify-parent`) and time wake-ups. Transferring it to Antigravity went:

1. The client stops the source.
2. `POST /fork` creates the destination `e284b2f5` with
   `parent_mission_id = source` and tags `forked-from:`, `fork-of:`,
   `fork-workspace:`. It starts.
3. A worker child of the source completes.
4. Its `notify-parent` wake-up, still owned by the source, wakes the source
   (`active` again).
5. The client archives the source: `409 mission_running`. Every retry answers
   the same.

The archive walked the whole `parent_mission_id` tree and refused because (a)
the destination, stored as a child, was live, (b) worker children were live,
(c) the source had been re-woken. Had it not refused, it would have archived
the destination with the source.

### Second failure: a receipt nobody settles (30 Nov 2026)

After the fix below, archiving `cd03d8bd` still answered `409 mission_running`
with `blocking_mission_ids: ["cd03d8bd"]` and `source_blocking: true`, though
the source was `cancelled` and nothing in its tree was busy or had an open run.
The real blocker was descendant worker `c47bb334` (`interrupted`): its remote
job `02de78b4` sat in `uncertain` on managed VM `managed-8c7e1209`, which leanci
had already destroyed. Every 30 s `reconcileUncertainRemoteSubmissions`
rotated the row's `updated_at`, probed the gone node, got a transport error and
left the receipt `uncertain`, forever. The archive fence counts an `uncertain`
job anywhere in the tree as a pending accepted turn, and the cascade blamed the
mission being archived instead of the one holding the job.

## Rules

**T1. A transfer-archive names its successor.** The client sends
`POST /api/control/missions/:source/status` with
`{"status":"acknowledged","successor_mission_id":"<destination>"}`.
Desktop also includes both numeric preconditions from the fresh stopped
source as specified in [confirmed lineage](confirmed-lineage.md). Core
accepts the successor only if the caller may owner-mutate both missions, the
successor carries `fork-of:<source>` (a conversation fork; a side question is
not one), it is not archived, and both have the same owner. Otherwise nothing
changes:

| Answer | When |
| --- | --- |
| `400 successor_requires_archive` | `successor_mission_id` with a status other than `acknowledged` |
| `404 successor_not_found` | unknown successor, or one the caller cannot owner-mutate |
| `400 successor_not_fork` | the successor is not a `fork-of:` the source |
| `409 successor_archived` | the successor is archived |
| `403 successor_owner_mismatch` | different owners (reachable only by an unscoped legacy caller) |

**T1a. Bind the selected destination at commit.** On the dedicated
`/transfer-archive` route, a client can send `expected_successor_backend`
and optional `expected_successor_model` and `expected_successor_effort` for
explicit choices alongside the source version. Core trims these fields and
lowercases backend and effort. A model or effort without a backend, a
blank or non-string field, or any of these fields on the
legacy status route returns `400 invalid_transfer_target`.

Before moving any worker or wake-up, Core compares the selection with the
fork in the same write transaction. A mismatch or a destination that has
failed, been interrupted or been cancelled returns `409 successor_changed`
and preserves both conversations. This includes a failed current remote job
while the mission still reports active. Older generations do not block
adoption. An omitted model or effort leaves that
setting unconstrained because Core may resolve a provider default. A valid
receipt replay performs no new adoption, so a later settings edit cannot
invalidate the completed transfer. The destination status check also applies
when no settings are supplied. Deploy Core first because earlier servers
ignore unsupported selection fields.

**T2. A fork is a continuation, not a sub-task.** In a transfer-archive,
children tagged `fork-of:<their parent>` and everything below them are neither
archived with the source nor able to block it. Forks stay stored as children
of their source (`parent_mission_id`), which is what the sidebar, `forkSource`
and `forkLeaders` read on all three clients, so existing and new forks display
as before and old rows need no migration.

**T3. The successor takes over the coordinator role.** In the same transaction
as the archive:

- each same-owner direct sub-mission follows the controller to its successor.
  Its status, folder and descendants stay intact, including completed, interrupted
  and already archived submissions. Conversation versions retain their fork links.
  The transaction first moves live work, then checks the existing archive fences
  before moving settled work. An unresolved remote receipt can still refuse the transfer;
- the source's armed `child_mission_terminal` wake-ups move to the successor
  with the successor's `run_generation`, so the new agent receives the
  completions of the workers it inherited. The earliest armed `time` wake-up
  moves too, unless the successor already holds one (a mission holds at most
  one). Other wake-ups (decisions, tethers, jobs) belong to the source's own
  runs and are revoked with it, as in any archive;
- the source records `superseded_by_mission_id = successor`.

Only the replaced controller is archived. A refusal rolls back the entire transfer.

**T4. A plain archive stops at superseded successors.** Without
`successor_mission_id` the whole tree — ordinary forks included — must be
stopped and is archived together, **except** that the walk never crosses a
`superseded_by_mission_id` link (`m.id = t.superseded_by`). Once an
intermediate mission has been transfer-archived into a successor, archiving an
older ancestor (e.g. `3dd662c2` → archived `cd03d8bd` → active `076e5b25`)
neither archives the successor nor lets the successor block the ancestor.

**T5. A refusal says what is running.** `409 mission_running` keeps its
`error` and `message` and adds `blocking_mission_ids` (at most 20),
`blocking_count` and `source_blocking`. This holds for plain archives too.

A blocker is the mission that holds the live work, not the mission whose
archive walk found it: `blocking_mission_ids` lists each member of the tree
whose own status, open run, remote job (live, `cancel_requested`, `submitting`
or `uncertain`) or claimed queued turn refuses the fence, and
`source_blocking` is `true` only when the source itself is one of them. A
local harness still running blames the mission it runs for. Only a failed read
falls back to naming the mission being archived.

**T6. The client stops a re-woken source and retries once.** Before the
archive the client stops the source if it is running again. If Core still
answers `409 mission_running`, it stops the source again and repeats the
archive once. A second refusal is shown as text built from T5
(`transferArchiveRefusal`, cases in
`shared/orb-spec/fixtures/transfer-archive-refusal.json`), never as raw JSON.
"Retry archiving" runs the same sequence and never forks again.

Desktop restricts re-stopping to the very same source revision and generation
with no successor. A new execution, including a wake-up that changed either
value, needs operator review. A conflict refetches the source without
retargeting the request. A lost response replays the original version pair,
even for an acknowledged source. A valid status response and fresh Core
detail must confirm the requested link before the desktop hides the source.
Desktop only uses the versioned `/transfer-stop` and `/transfer-archive`
routes. A rolled-back server refuses the route before making a change.
A hosted stop must match both the source ID and the committed version in
fresh detail. Only this positively confirmed re-stop can advance the saved
version before an archive retry. Automatic retries never stop a local process
by ID or re-stop a cloud turn whose cancellation only acknowledges a request.

Desktop and Android send the saved `expected_successor_backend` and any
nonblank `expected_successor_model` on the versioned archive route. A
`409 successor_changed` refusal requires review. Neither client takes
replacement settings from a conflict read or retries with weaker checks.

After a stale source, refused successor or lineage conflict, the desktop permits an explicit
**Dismiss this transfer**. It reads the source again and clears only the
reviewed local receipt if both the live attempt and durable receipt still
match. This does not stop, archive or delete either conversation. An offline
read or a newer receipt keeps the transfer locked. A new selection creates
a fresh fork ID. Reload alone never discards a pending archive or treats
a lost reply as a conflict. Retry the original archive to check its status.

**T6a. The original conversation outlives an unfinished transfer.** A fork
reply can be lost while the user keeps working in the original. The saved
request then names a version Core will never accept again, and it must not lock
the agent menu. When the menu opens, or on Retry, a client that finds a request
that never reached a running destination reads the source again. Desktop does so
on opening only if the conversation it shows has already run again. If the source is
still the original, is not archived, and has a higher `run_generation` than the
saved one, the client forgets the request and enables every agent. If the
request had created a conversation, the menu says so, and desktop links to it.
Nothing is stopped, archived or deleted. An offline read, a newer receipt or
another window's transfer keeps the request. A destination that started running
still needs the review above, because its archive may be pending.

**T7. Reopening the original ends the replacement.** Changing an archived
source back to a non-archived status clears a `superseded_by_mission_id` that
points at one of its own forks, so the conversation can be resumed and shows
in the sidebar again. Its workers and wake-ups stay with the successor.

**T8. A receipt whose node is gone is settled `lost`.** An `uncertain` (or,
at startup, `submitting`) row of `remote_node_jobs` is Core's claim that a node
may have accepted a turn (`FLT-05`): it blocks archives until a probe of
`GET /jobs/:id` settles it. When no probe can ever answer, the periodic
reconcile settles it `lost` instead of probing:

- the node is a managed machine its provider confirmed gone: `destroyed`
  (`phase_code = 3`), or a completed expiration of the current boot and
  provider id observed `reaped`/`deleted`/`destroyed`/`absent`, with no
  pending resume intent (`verifiedManagedWorkerLoss`, the same evidence the
  job poller uses for running jobs) → reason `managed_worker_lost`;
- the node is in neither the static roster nor `managed_machines`
  → `remote_node_unknown`. A non-`managed-` id is judged only while a static
  roster is loaded; a failed read is never evidence;
- the node still fails every probe transport-wise 24 h after the receipt was
  created (`uncertainReceiptUnreachableSecs`), long after any submission lease
  → `remote_node_unreachable`.

Settling uses the same branches as an authoritative `job not found` (ordinary,
Goal, completed-Goal and wake-up receipts, without waiting for their leases,
which a gone node can no longer honour), but writes `lost` instead of
`failed`, revokes the turn's proxy token, closes the `remote_jobs` ledger row
and appends a `recovery_receipt` event (`kind: remote_job_lost`, `job_id`,
`node_id`, `reason`) to the owning mission. A still-`active` owner whose
receipt was its last live job becomes `interrupted` with that reason. `lost`
is terminal everywhere Core reads job state, so the archive fence then admits.
`uncertain → lost` is a Core ledger transition: the node-side `RemoteJobLedger`
(`SM-20`, `Orb.ManagedNode`) has no `lost` phase and is not consulted, since
there is no node left to hold that ledger.

## Where it lives

- Core: `setMissionStatusFromClientCascade` and `adoptTransferSuccessorUnlocked`
  (`lean/OrbCore/OrbCore/Store.lean`), `checkRemoteArchiveFenceUnlocked`
  (`RemoteDispatch.lean`), the status handler (`Control.lean`). The pure fence
  `Orb.LifecycleEffectFence.admitArchiveFence` and the kernel are unchanged;
  `remoteArchiveFenceBlockersUnlocked` (`RemoteDispatch.lean`) names the
  blockers. Lost receipts: `reconcileUncertainRemoteSubmissions` and
  `uncertainReceiptNodeGone?` (`RemoteDispatch.lean`), run every
  `SANDBOXED_NODE_API_MONITOR_INTERVAL_MS` (30 s) from `Control.lean`.
- Tests replaying the orders above: `testTransferArchiveSuccessor` and
  `testTransferArchiveLostReceipt` (`lean/OrbCore/OrbCore/R18LivenessTests.lean`).
- Desktop: `archiveReplacedSource`, `transferArchiveRefusal`
  (`orb/src/forkTransfer.ts`), `archiveMission(id, successorId, fence)`
  (`orb/src/api.ts`); tests `orb/tests/transfer-archive.test.ts`.
- iOS: `OrbForkSheet.archiveReplacedSource` / `transferArchiveRefusal`.
  Android: `OrbTransferJournal.transfer` /
  `OrbHarnessTransfer.transferArchiveRefusal`. Both replay the shared fixture.

## Android transfer checks

Android uses the [fenced transfer protocol](confirmed-lineage.md). It journals
the source version before asking Core to stop that run. It passes both
fences to `/transfer-stop` and verifies the returned version pair against the
stopped mission. A pending cancellation does not prove process exit. The
client saves the stop receipt before polling so a restart resumes the poll.
It uses `/transfer-archive` to commit and checks the new revision and run
generation against the stopped pair. Neither route falls back to an
ordinary operator endpoint if an older server refuses it. A missing stop receipt requires explicit review before
another attempt. From one stopped snapshot it stores both
version numbers, a generated destination ID and the target selection in the
account and source journal. A lost fork response prompts a lookup of that
same ID. If absent, only the original source version may retry the same fork
payload. A stale archive or busy source cannot trigger an automatic stop.

The Android transfer sheet previews the destination without switching the
active conversation. Android sends a plain fork without a new prompt. Core
normally settles it at `awaiting_user`. The client checks fresh destination
identity and readiness before archiving. A pending transfer requires the
requested backend and any explicit model on that fresh destination. An
uncommitted archive retry repeats these checks, since another client may
have changed the destination settings. Once the source already confirms the
link, later edits to the destination do not invalidate the original transfer.
Copied transcript text cannot prove startup. When the archive reply is lost,
retry replays the original version
pair. Switching requires both the scoped archive response and a fresh source
row naming that acknowledged successor. A cloud continuation creates an
independent fork and leaves the original open.

## Durable completion after destination startup

A scoped owner can opt into durable completion either after confirming
destination startup or while creating a no-prompt hosted fork. The first
path adds `durable: true` on the fenced `POST /transfer-archive`. The second includes
`archive_after_fork` in `POST /fork`, with the original `expected_state_revision` and `expected_run_generation` from the stopped source.
The latter requires explicit matching destination ID and idempotency key and
a backend. Copied transcript text never counts as readiness. Core creates
a plain hosted destination in `awaiting_user` and atomically enqueues its archive,
or rolls back both. A different concurrent destination cannot win admission.
The worker rechecks that initial destination status, revision and generation.
Do not opt in for edits, side questions, prompt launches, client-local
reconnects or cloud continuations. Those retain explicit client readiness
handling. Closing the picker before dispatch cannot submit anything.
After dispatch a disconnected client cannot cancel an accepted request.
Legacy and developer-operator clients retain the synchronous path.

Core accepts a job only after recording the source, destination, selected
settings, original version pair, owner and session epoch in `mission_handoff_jobs`.
A 202 response with `status: "pending"`, both mission IDs and
`retry_after_ms` means acceptance only. Poll with the same selection and fences. A
different outstanding selection returns 409. Never issue another fork or stop
to poll. A matching receipt returns 200 with the acknowledged source, successor,
committed `state_revision` and `run_generation`. Polls can continue after
the submitting device disconnects. The committed lineage remains visible to
all authorized devices through ordinary mission synchronization.

The single Core worker drains up to eight jobs per pass. It checks the owner's
live session epoch, disabled flag, source ownership and five-minute deadline
inside the archive transaction. The original source and destination checks
above are unchanged. Any worker refusal leaves both conversations untouched.
Database failures back off exponentially with jitter for up to five retries.
After acceptance, clients set `poll_only` to true. These read-only requests
replay terminal refusals, never enqueue and return 409 `transfer_not_submitted` if no
job or matching receipt exists. A fresh matching submission consumes a
previous refusal and immediately retries mission_running or worker 503 after revalidation.
For other refusals it returns the saved error. A later explicit submission may start again.
Other selections proceed independently after refusal. Only one live job per
source can run. Commit retires all prior selections for that source.
A new session may supersede a revoked session. Synchronous archives cannot
override active handoffs. Durable requests require an authenticated owner.
Job retirement and archive receipt commit together. Event fanout remains
best effort and the periodic privilege reaper reconciles expired leases.
No retry may stop an agent.
A crash before commit leaves a pending request. A crash after commit leaves a
matching receipt, so another pass cannot move new workers or reminders.

The remote fence checks the entire retained tree once under the writer lock.
Local process fences still run for each retained member. Core logs monotonic
database wait, transaction, remote fence, stop and post-commit durations.
No message text, selected model, credentials or conversation IDs are logged.
`testTransferArchiveSuccessor` exercises duplicate acceptance, competing
settings, session change, rollback, timer-driven recovery, worker adoption,
and receipt replay without any duplicate presentation hints.

## Known gaps

- Clients learn a worker's new parent from the next incremental mission list or read. Each
  moved row advances its state revision and metadata timestamp. Core
  sends no event for it. Until then a desktop that already listed the worker
  keeps it under the archived source.
- This replaces, for a transfer-archive, the older rule W2 of
  `orb/docs/specs/sidebar-hierarchy.md` that a fork retires the source's
  reminders: they now move to the successor.
- iOS still archives right after the fork instead of waiting for
  the destination to start (gap already tracked in mission-transfer-ux.md).
- A participant who forks a conversation they do not own cannot transfer-archive
  it (T1); the source stays for its owner to archive.

### Proxy retry ownership

For a transfer-archive POST locald forwards the idempotency key and makes one
origin attempt. It budgets 4 seconds to connect and 9 seconds for the response,
allowing for the H2 pool's one unprocessed retry within the client's 30 second
window. An ambiguous timeout goes back to the caller for receipt reconciliation.
Other writes retain their existing failover policy.

When the API commits a transfer receipt, it cancels remaining reminders,
outbox effects and queued deliveries of archived missions in that same
transaction. A failed receipt restores those effects. A poll that lost a
race with successful job retirement reads the current receipt again.

### Archive confirmation after transport loss

A deadline is an unknown outcome. Reconcile against a fresh source read with the
original destination, acknowledged state and exact version transition. A durable
pending reply may only poll the same source, destination and fence after checking
the current receipt. Polling is bounded and cannot fork or stop an execution.
A complete versioned Core receipt avoids a second round trip. Legacy success
still requires the fresh read. Preserve the journal on uncertainty. Only the
transfer owns a transient conversation-load timeout for its participants while
confirmation is pending. Other errors remain visible.

Presentation bursts concurrent with archive confirmation are delivered in
order, in batches of at most 256 records per 16 ms interval. Deletion or
placement flushes the preceding records first. Reconcile one pass per global
or project list, preserving the per-row ordering and existing version checks.
A poll uses poll_only after acceptance so it cannot rearm a refused operation.
