# Recovering the final answer

The regression is a finished mission whose last visible message still promises
work. A terminal notification can arrive before a sparse history page. Even
after the page arrives the client can have just a preview of the answer.
A high event ID alone cannot distinguish these states.

## Contract

The decision lives in `Orb.Kernel.recoverAnswerStep`. Both desktop WASM and
Android JNI observe it in shadow mode by default. Observation alone never
schedules a request, updates a durable cursor or replaces a message.

Use one authenticated history per account, mission, attempt (generation and
job), epoch and projection. The adapter checks these identities and encodes
their equality in the scope bit. Only a server guarantee of coverage for
`(after, through]` permits progress from `after`. A bounded tail starts at
its lower bound and makes no claim about older history. A projection may
exclude events within the interval. An answer references an immutable row
by sequence and revision. In version 1 every correction gets a new sequence,
which doubles as its revision. Zero row sequence means that the named body
has not been materialized.

The low four bits encode refusal (0), pending (1), fetch range (2), fetch
body (3), display text (4), no output (5), failure (6), cancellation (7) or
retry (8). Bit 4 permits committing the page and its cursor together. A failed
transaction keeps the previous cursor. No output requires an explicit terminal
outcome. Incomplete evidence must never synthesize one. Legacy responses
without evidence remain on the existing path.

## History and live event identity

Core controls the sync envelope including `event_type` and `inbox_push`. On
WebSocket frames `id_synthetic: true` means Core supplied a compatibility
`seq-N` ID. It cannot confirm a send. A false marker means the payload
supplied an ID field, which still needs validation. Without a marker an
`id` matching that fallback is ambiguous. A stored row's numeric `id` is a
database key. Compare the explicit `event_id` instead.

Stored messages retain top-level `bubble_id`, `revision`, `success`,
`partial`, `truncated`, `inbox_preview` and `completion_evidence`. Missing
metadata keys inherit their top-level values for older readers. Keep
conflicting values separate. A conflicting or malformed completion signal
cannot establish a complete answer. The common examples live in
[`sync-wire-events.json`](../../shared/orb-spec/fixtures/sync-wire-events.json).

## What Lean checks

In `lean/Orb/RecoverySpec.lean`, `display_safe` and `commit_safe` constrain
the actual exported decision for arbitrary unsigned inputs. For admitted
decisions, `outcome_iff` distinguishes explicit no output, failure and
cancellation. `retry_iff` requires exhaustion and a missing range or body
for a text answer. Shared fixtures witness every action with and without
cursor advancement, plus refusal. `advance`,
`replay`, `split_page` and `catches_up` reason about consuming the commit
bit across sparse deliveries. `isolated`, `lookup_sound` and `matches_history`
compare visible text to a scoped lookup over an immutable history.
`recovery` requires a chain reaching the terminal sequence and delivery
of the referenced body. The delayed suffix example witnesses these premises.
Counterexamples distinguish a maximum-seen cursor and a revision-blind match
from the specified behavior.

## From committed history to a recovered view

The proof-only `History.named` filters an arbitrary finite authority log by
account, mission, generation, job, epoch, projection, sequence and revision.
It never uses the client cache or action codes. A canonical answer has one
immutable row at that key. The initial committed cursor is trusted. The
cache may contain any subset of the authority log, including no answer.

- `accept_iff` characterizes the actual commit bit with and without a
  materialized body. `trace_safe` extracts a contiguous subtrace from any
  interleaving and proves that all retained rows came from the authority.
  This assumes truthful coverage and authentic records on in-scope pages.
- `display_iff_committed` says the text displayed after reconciliation equals
  the canonical answer if and only if coverage reaches the terminal and
  the exact record is in the resulting cache. `lookup_refines` proves that
  condition using membership, with no client lookup success premise.
- `finite_history_recovery` delivers any adjacent partition of the remaining
  coverage and the named response. It proves exact display and idempotent
  materialization. `named_body_recovery` supplies the 84–92–94 witness
  with an empty first range and a different revision in the second.
- `scope_filter`, `replay_records` and `split_records` preserve both fields
  of the cache. Splitting uses strictly advancing bounds and partitions
  the same payload. The counterexamples reject advancing across a gap,
  dropping the revision or scope, appending a replay and never completing.

These are guarantees for a fixed authoritative terminal. Updating that
terminal, rejecting conflicting records at ingress, authenticating the
initial cursor, and writing the page transaction are adapter obligations.
The proof models a successful response for the named body and makes no
claim of eventual network delivery. Repeated entries already present in
one response or in distinct ranges are not deduplicated by this model.

Proofs assume faithful decoding, authenticated coverage, stable row identities,
a materialized body and atomic storage. They do not prove the SQL query, UI,
network delivery, compiler, host identity checks or eventual success of retries.
The coverage registry therefore leaves the new export unconnected until
authoritative callers and corresponding evidence are reviewed.

## Scalar boundary

For all twelve inputs, including malformed discriminants and ranges,
`packed_decision` and `decode_decision` relate the exported step to a typed
decision with eight actions and a separate commit flag. `admitted_iff`
characterizes exactly when the result is nonzero. `valid_tag` proves that
each accepted code lies between 1 and 24 and preserves the action in the
low nibble. `commit_bit_iff` and `committed_watermark` show that applying
bit 4 advances coverage precisely on an admitted extension. Replays and
refused inputs leave the cursor unchanged.

A cached body can arrive first, as in `body-ahead-of-coverage`. A different
body does not invalidate a page, but cannot satisfy the named answer.
The scalar ABI treats revision as opaque, including zero on a present row.
The v1 wire convention uses the positive message sequence as revision.
Transport parsing, host decoding and durable writes remain adapter obligations.

## Desktop overlap on the selected canary

The sequence of a live event can exceed the locally covered cursor. Before
merging the first page, its spine or an exact read, compare overlapping
saved and live answers. A server row may add a missing storage ID, but
cannot change a known storage or event ID. A complete answer cannot
become a preview or change content, success, bubble ID or revision at the
same position. Reject conflicts before advancing the cursor and retain the
previous snapshot for Retry. Check every row in the initial tail and
spine against the requested mission before publishing either. Recheck
each delivery against the latest cache after the final read. Keep later
live observations beyond the returned range without crossing a cursor gap.

An unavailable next page ends this bounded attempt. Publish the already
validated pages with their covered cursor and Retry state. A resumed open
is itself a range request. If it made no progress, do not request the same
range again in that attempt. Retry or reconnect can start a new attempt
from that cursor. An exact body lookup is a separate request.
A refusal or stale delivery keeps the prior snapshot,
even when the initial page was cold or followed a reset. Core can report
a reset without a terminal reference when the old cursor exceeds its log.

A fresh request drops the client's coverage claim. It does not erase the evidence of a conflicting identity.

An authenticated reset or a new validated history epoch permits replacement
after reloading the server tail. A new job or run generation alone does not.
An old server without recovery evidence keeps the existing read path.

Capture the canary selection before the first read and recheck it at
publication. Within one attempt a terminal reference may advance. It must
not regress or change the outcome or message of the same immutable terminal.

The selected desktop canary saves a coverage checkpoint in the same
transcript record as its rows. It includes the scoped cursor, terminal
reference, retry state and any materialized answer identity. Restore checks
scope, cursor and that identity against the hydrated rows. A missing body
requires reanchoring. A restored row never authorizes completion by itself.
The next authenticated open must attest it again. A transport stall resumes
the accepted prefix. A conflicting delivery or rollback requires a fresh
anchor before reusing a cursor. Shadow observations remain
volatile. A sparse covered suffix can resume even if it contains no chat rows.

## Reproduction

Run the kernel ABI workflow to check Lean, regenerate the recovery fixture
from `scripts/gen_recovery_fixtures.lean`, and compare the checked-in
`shared/orb-spec/fixtures/answer-recovery.json` against WASM and Android
via `orb-kernel.test.ts` and `OrbKernelTest.kt`. Adapter regressions live
in `answer-recovery.test.ts` and `OrbAnswerRecoveryTest.kt`.

For native regeneration use the standalone Th0rgal/lean-native checkout at
`LEAN_NATIVE_REV` in `scripts/gen_orb_kernel_leannative_ll.py` with its pinned
Lean toolchain. Build its lean-native executable, set `LEAN_NATIVE_ROOT` to
the checkout, run that generator, then run `scripts/build_android_kernel_so.sh`
with the pinned NDK. Check both with `--check`. The two LLVM targets must
remain closed over the scalar ABI and match stock C on the differential
corpus. The NDK outputs must remain loadable without a Lean runtime.

## Android debug canary

With a preview build on a test device, place one exact mission ID in the
app's private files directory. Replace MISSION_ID with the selected ID.

```sh
adb shell "run-as md.thomas.orb.preview sh -c 'echo MISSION_ID > files/answer-recovery-canary'"
```

Open that conversation. A disk-only cursor or a page from before the
terminal notice lacks a scoped witness. The canary requests one fresh tail
before merging the reply, checking that the attempt and terminal still match.
This counts toward the limit of three additional authenticated `/open` reads.
A conflicting immutable row cannot be replaced by reloading. On exhaustion
retain each validated range with its covered cursor. Poll and Retry use this
in-memory cursor even when a newer live row is visible. Without a scoped
observation Retry requests a fresh tail. Neither operation sends a message.
A response for a strictly newer generation in the same account, mission
and epoch triggers one fresh tail read within that budget. The tail must
repeat the new notice and independently establish coverage. Never reuse
the old attempt's body. A stale or conflicting suffix cannot publish
partial recovery results. A refusal offers Retry without applying mission
details, rewriting rows or replacing the last trusted observation. Repeated
reads therefore retain the same scope and covered cursor.
An exact body request uses `since_seq=sequence-1`, `limit=1`, `spine_limit=0`
and `recovery=1`. Its coverage cannot move the range cursor.

For a single mission, keep the scoped terminal reference and covered cursor
in a non-row trailer of the existing event list. Older clients skip the
trailer. Only a complete retained page set qualifies. An ordinary rewrite
drops the hint. A stale snapshot or failed atomic rename cannot install it.
Capture the pending or persisted event list before fetching, even after
memory eviction. If a single mission loses covered rows during compaction,
has ephemeral rows or loses the exact answer object, save ordinary filtered
rows without the trailer. The same account, immutable row and writer checks
still apply. Multi-mission views also keep recovery progress in memory. Message history remains a derived projection. On restart
rebuild that projection from the event rows and ask Core to re-attest the
terminal and body. A restored cursor alone cannot mark an answer complete.
Android's current list keys constrain this pilot to sequences
that fit positive signed 32-bit integers. Release builds ignore the file.

Eviction from the memory cache does not cancel a pending disk write. A
reload uses the current account's pending rows until the write settles.
A cold read holds the same per-key lock as the writer until it publishes
the rows in memory. A completed write followed by eviction cannot revive
an older disk snapshot. Flushing wakes the same writer. Clearing the cache,
publishing a newer event snapshot or accepting a checkpoint revokes the
prior writer before it can rename its file. A cold checkpoint based on an
empty read cannot overwrite a populated file even after eviction.

Core sends a numeric storage row ID and an optional string event ID.
Android live frames have no database row ID. Keep their sequence as a
display key only. Core's generated `seq-N` fallback in the live payload ID
slot supplies no opaque identity. An explicit `id_synthetic=false` preserves
even a literal `seq-N` ID. For older servers the ambiguous fallback remains
unidentified. Use the original `event_type` of an `inbox_answer_push` for
both ordinary and canonical answers. A gap may display a preview but supplies
no sequence coverage. A stored replacement must carry a numeric
ID and match every known identifier. An existing numeric ID remains binding
even when it happens to equal the sequence. A role-only history projection
can match the corresponding user or assistant event, including canonical
messages when its canonical flag agrees. It cannot certify an answer.
A missing or null event ID supplies no evidence. A known ID must match
exactly, including during preview replacement. Treat opaque identifiers
as given, without trimming. Reject blank account, mission or job names.
At the row or metadata level, only true marks a preview and false or
absence clears that copy of the marker. Preserve both locations so neither
can mask a preview or malformed value in the other. Reject inconsistent
success, bubble ID or revision copies and malformed completion evidence.
Malformed flags authorize neither completion
nor replacement. A stored answer cannot regress to a preview or change
success, bubble ID or revision at the same sequence.

Remove the selector and reopen the conversation to restore observation only.
The operation retains cached messages and unsent drafts.

```sh
adb shell run-as md.thomas.orb.preview unlink files/answer-recovery-canary
```

## Accounting during remote recovery

Saving an answer and settling its run can straddle a restart. For each
mission, job and generation a replayed native counter adds only the increase
above its previous maximum. A partial 4 followed by 14 and 14 adds 4, 10 and 0.
Identified Antigravity conversations retain their cross-job cursor.
Check the current owner and placement inside the write transaction. Cancellation
requires the matching terminal run and reason. Poller cancellation commits
usage before clearing the transaction that closes the run. A concurrent
confirmed stop admits accounting only, never further mission changes. Commit the receipt, any Antigravity
conversation cursor and the ledger change together. Failed inserts leave the
sample retryable. Duplicate receipts allow answer recovery to continue.
Zero samples leave the receipt free. Separate proxied requests retain their
own accounting. These receipts cannot identify older, unkeyed ledger rows.

## Observing one selected open

`Orb.AnswerMeasurement.step` is a passive decision. Nothing here enables
measurement, telemetry, recovery reads or cursor writes. A later client
integration requires explicit local consent, a prevalidated observation
plan and a private, bounded aggregate store. Revocation purges the store.
Neither client may send data from this pilot to a server.

Before any outcome, reserve one eligible and one provisional unobserved
count in the entry bucket for a foreground navigation. Use `begin` with
fresh, nonzero local scope and navigation epochs. The scope covers the
connection, account and mission. Never reuse an epoch while callbacks can
remain. A new navigation settles the old one before reserving another.
Prefetch does not qualify. Polls, retries, reconnects and remounts stay in
the current open. Serialize events with monotonic elapsed microseconds.
Only `next` may receive further events. On a single `finish`, atomically
replace the reservation with its outcome. An unobserved finish or a crash
leaves the provisional count in place. An uncovered bucket is missing,
never a measured zero. No epoch, witness, precise timestamp, text or
identifier belongs in an aggregate.

The adapter must attest a complete recovery row and compare the current
checked and rendered objects after final projection and layout. Assign
distinct nonzero transient tokens to distinct objects. Require current
scope, active foreground pane, full body and viewport visibility. A key,
equal text, cached copy or previous render cannot supply this evidence.
Uncertain projection, occlusion or lost instrumentation cannot certify a
timeout. Send `lost` for permanently lost observation or set `covered`
false at expiry when visibility could not be determined.

An actionable visible retry or refusal can supply the first usable result
while a later confirmed body can still win. Retain the latest pending
disposition and the first visible result time. A refusal is a protocol
outcome even when offscreen. It can replace a pending retry but cannot
supply or replace a first visible timestamp. An invisible retry supplies
neither. Permanent evidence loss always leaves the observation unobserved,
including when loss is detected before a delayed timer is delivered.
A completed observation never reopens. Explicit terminal no-output,
failure or cancellation settles immediately. Departure before the deadline
is abandoned. Unobserved, abandoned and timed-out opens have no result
sample. Only confirmed bodies have a body time.

A frame must precede the deadline strictly. Round sample times up to
milliseconds only after checking that bound. The timer at or after the
deadline closes the open even if late callbacks ran first. Use evidence
from the observation window. With continuous coverage and an active visible
pane, it reports retry, refused/stale or timeout. Otherwise it reports
unobserved. Neither the decision nor its proofs can certify that a host
supplied truthful visibility or that a person read the answer.

## Desktop visibility witness

A successful recovery decision does not establish that the answer was
visible. A preview with identical text, sequence and DOM key can replace the
checked event before projection. For a passive layout check, bind the current
open and the exact in-memory observation to the projection of its unmodified
row. Require the exact projected item in the current input, the active pane, exact
rendered text and successful viewport hit tests. A different open,
ambiguous sequence, restored copy, replaced item or hidden pane loses this
witness. A missing witness means unknown visibility. It does not change
recovery, cursor advancement, rendering or retry behavior. The conservative
plain-text check cannot certify arbitrary rendered Markdown or user attention.

An observed transcript declares the optional row hook at mount, even if its
value is initially absent. Its keyed Solid store receives separate text
objects. When a preview or live bubble becomes final, the mounted node can
remain the same. Rebind against the verified input object and the current
rendered sequence, key and text. Detaching the hook clears that binding.
Transcripts without this prop create no observer effects.

A positive sample covers one plain text run after layout. Both DOM text
and visible text must match exactly, so collapsed whitespace and trailing
newlines may withhold the witness. Each line must fit the viewport and
pass hit tests at its center, inset corners and edge midpoints. This catches
scroll clipping and ordinary interactive overlays at those points. It
cannot rule out masks, overlays with `pointer-events: none`, subpixel
clipping or occlusion between probes. The caller must report the pane
inactive when a known overlay obscures it. This is a conservative layout
signal, never a delivery receipt or proof that every pixel was painted.

## Completion on the Core host

Host completion requires the launch owner, active generation and sole running
local-core reservation. In the status event transaction, settle that exact row,
update the session, record eligible direct usage and revoke mission proxy
tokens. A missing insert rolls back the transaction. Replaying a committed
callback cannot publish a second status or charge the turn twice. Retry the
transaction alone on temporary storage errors. External account maintenance
and the scheduler's retry decisions have separate lifetimes and are outside
this transaction.

### Metadata-only refresh

On mission detail and open, an explicit `include_history=false` omits history
and skips both stored history and cloud fallback reads. Omission does not
clear cached turns. Desktop and Android request this on cursor refreshes.
Event pages and recovery markers still apply. A metadata-only response
cannot satisfy a later full history read.

### Long transcript staged rendering

On a slow first paint, the newest turns may appear before the full stored
stream has been rendered. Writing the same staged snapshot back with merged
queue items must keep its scheduled hydration. A completed hydration wins
over a late write of its preview. The mounted mission consumes the completed
snapshot even after its network request has finished, then stops following
ordinary cache updates. Switching mission or connection must not apply an
old callback. A replay of 459 messages previously stopped at seven items.
