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

This slice checks a pure journal decision. Existing desktop and Android
queue projections remain unchanged. Protocol decoding, durable storage,
Core dispatch uniqueness, generated bindings and device behavior need
separate integration tests.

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
the proof. This export stays unconnected in the coverage inventory until
production callers are verified.
