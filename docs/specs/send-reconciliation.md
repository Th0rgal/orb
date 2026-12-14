# Confirming an outgoing message

One accepted send retires one journal entry. Core owns acceptance. The client
owns the immutable send intent and any later draft. A queue disappearing, a
later job in the same mission, or equal message text cannot confirm a send.

Two sends with the same text were pending at turn 20. A single unkeyed turn
at 21 retired both desktop projections. Keep both intents until a keyed
receipt or canonical echo identifies one. A transport conflict can precede
that echo. If the user has since written a new draft, leave it intact.

## Spec card

Orb baseline 8d11ba65f. The new decision is in `lean/Orb/Send.lean`. Its
proofs and negative controls are in `lean/Orb/SendSpec.lean`.

- `reconcile` compares exact scope and message ID. Call it for one journal
  entry. The first matching acceptance wins over earlier refusal or
  uncertainty. Only this transition requests a conditional draft clear.
- `afterClear` describes storage at commit time. Compare both scope and
  revision, including for a draft with identical text. A stale operation
  must leave a replacement draft intact.
- A matching acceptance after a 409 advances the original intent even if
  the composer now holds a newer revision. Duplicates and later failures
  cannot undo that acceptance or trigger another clear.

Lean proves exact attribution (`acceptance_requires_identity`,
`one_echo_one_send`, `foreign_ignored`), conditional progress and stability
(`confirmation_settles`, `accepted_stable`), and safe draft removal
(`clear_safe`, `replacement_survives`, `matching_draft_cleared`).
`Regression.late_echo` checks a conflict, refusal, confirmation, duplicate
and stale failure with adjacent revisions at 2⁵³ and 2⁵³ + 1.
`kill_content_match` and `kill_scope_only` expose the damage from guessing
identity by text and deleting without a revision check.

The adapter must authenticate evidence, preserve opaque IDs, supply an
unambiguous scope (server, account, mission and composer), and never reuse
an ID for a different payload or recycle a revision in that scope. Decode
absent or malformed identity as unkeyed. Keep revisions as exact UInt64.
Commit the journal transition and conditional clear atomically or replay
from the prior state. Explicit user discard is a separate operation.

The desktop adapter in `orb/src/sendReconciliation.ts` checks keyed remote
receipts and cloud echoes. The composer applies the decision to its live
revision before clearing and transfers retry ownership only when a consumer
retains that specific attempt. Protocol decoding, durable storage,
Core dispatch uniqueness, generated bindings and device behavior need
separate integration tests.

In an open desktop cloud conversation, keep a row for each composer
attempt while attachments are prepared. If preparation fails after a
new edit, keep Retry on that row and leave the editor intact. A retry
before dispatch prepares a fresh attempt in the same position. After
dispatch, replay the original request body and ID on transport failure.
`hermes-end-to-end.test.tsx` exercises two preparation failures followed
by one successful send with a newer draft still present.

## Scalar boundary

At baseline 0c12f2dcb the typed journal is the reference. The production
export in `lean/Orb/Kernel.lean` is `orb_send_reconcile_step`. The theorem
`Orb.Send.scalar_refines` proves that its complete result equals the phase
and observable deletion computed by the journal for every typed input.
The same export produces WASM and LeanNative JNI. An adapter must supply
exact comparisons, including both scope and message ID. Never hash IDs,
compare payload text, normalize opaque IDs or convert revisions to floats.

Pass version 1. Phase codes 0 through 3 are pending, uncertain, rejected
and accepted. Evidence codes 0 through 3 are unkeyed, confirmed, refused
and uncertain. The three flags indicate a nonempty intent key in both
fields, exact key equality, and presence of a draft in the same scope.
Pass both the intent revision and current draft revision as unsigned
64-bit words. Use zero for an absent draft with its scope flag unset.
Read the draft inside the same transaction that applies the outcome.

The theorem `invalid_scalar_refused` covers out-of-range tags and flags.
Reject result 255 before inspecting any bits. Otherwise the low two bits
are the new phase. Bit 2 authorizes a conditional delete in this transaction.
For example, a keyed echo after a refusal yields 7 with the original draft
and 3 with a replacement. `scripts/gen_send_fixtures.lean` computes expected
outputs from the typed journal. The proof assumes correct input extraction.
The generated bindings, compiler and storage transaction remain outside
the proof. The coverage inventory lists source locations for review. These
references alone cannot establish production authority or promote status.

## Desktop remote follow-ups

A regular mission follow-up reserves a journal entry before posting.
The key includes the endpoint, authentication mode, account and mission.
Multi-user sessions need an identified account. Staged text contains the
resolved image paths and mode. Retrying uses that string, the original
attachment references and the original opaque ID. Core preconditions
such as continuation identity are still validated for each request.

The editor releases its backup only after the journal owns the payload,
and only while it still owns that attempt. On reload, present a pending
entry for explicit retry or discard. An exact transcript or queue echo can
retire it before the user acts. A retry cannot reinsert a retired entry.

The IndexedDB journal update is transactional. The locald variant uses
webview serialization and same-origin Web Locks where available. Neither
makes a journal write, a separate editor write and Core acceptance one
transaction. A crash before backup release may expose both copies, but
recovery alone never posts either. The journal stores staged references,
so remote retention still matters. Cloud provider conversations and
local runs have separate storage and lifecycle rules.

## Send now

Capture the terminal flag before inserting the preview. That insertion
can itself change the observed working state. Live promotion retains
the original queue ID. A malformed response must leave the queue intact.

For a regular remote mission, the terminal and explicit no-delivery
fallbacks reserve a separate ID and attachment references before each
DELETE. The old ID can describe an edited queue entry. Reuse the new
ID for the complete replacement dispatch, including retries. Release
the reservation only after a successful removal or Core's specific
already-removed response. Never restore successfully removed rows on a
partial failure. If removal is uncertain after restart, preserve a copy
for inspection and keep it ineligible for automatic or manual dispatch.

When a queue operation finishes in the same webview, notify the current
observer of the original journal scope, even after navigation. A reopened
panel that read a blocked reservation must offer Retry upon release. The
notification refreshes the projection and clears the matching retired retry.
It never authorizes or posts a send. A conclusive claim, promotion, delivery
or cancellation of the source can retire only the original blocked reservation.
A later edit with a different reservation ID, another scope or a released
transfer survives. Reject mismatching source receipts and unrelated errors.
Late retry acceptance removes only the confirmed dispatch ID.

An archive-and-fork response moves the remaining reservations to the new
scope before forwarding. Each copy precedes retirement in the old scope.
The two writes are separate, so a crash can expose both copies. Cross-scope
atomic recovery requires a Core transaction. A side question still uses
its own send path. The shared queue receipt checks apply to both paths.

## Editing while sending

Main and side composers keep queue editing unavailable until every
outstanding composer submit settles, including attachment preparation
and draft restoration. Another ordinary send may still overlap. Changing
the edit target cannot reroute an earlier submit. Inside a queue edit,
`/btw` is part of the submitted text and never opens a new side question.
