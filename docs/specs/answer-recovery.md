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
A conflicting immutable row cannot be replaced by reloading. Retry requests a
fresh tail without sending a message. The recovery loop contributes rows only
on a verified complete answer.
An exact body request uses `since_seq=sequence-1`, `limit=1`, `spine_limit=0`
and `recovery=1`. Its coverage cannot move the range cursor. The application
keeps observations in memory and still uses the normal message and event
cache writers. Android's current list keys constrain this pilot to sequences
that fit positive signed 32-bit integers. Release builds ignore the file.

Remove the selector and reopen the conversation to restore observation only.
The operation retains cached messages and unsent drafts.

```sh
adb shell run-as md.thomas.orb.preview unlink files/answer-recovery-canary
```
