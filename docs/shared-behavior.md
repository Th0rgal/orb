# Shared behavior in Orb

Use this guidance when migrating a repeated decision or fixing a recurring
cross-client failure. Keep small, platform-specific details local.

## Give each fact an owner

Core commits shared lineage, accepted sends, leases and scheduled work.
A client journals its drafts and pending sends until a matching acknowledgement
or explicit discard. A local executor records scoped attempts until sync.
Workers report observations tagged with attempt and generation. Resource
owners recheck grants at use time. Clients receive redacted reasons.

Extend an existing pure Lean 4 decision in Orb or OrbClient. Pass observed
facts in and return next state, visible outcome and requested effects.
Adapters persist, render or execute those effects and report their outcomes.
An open request alone cannot establish that a link launched. Keep clocks,
network, storage, credentials, text layout and platform input at the edges.

## Write a small contract beside the incident

Use a few lines in the relevant spec. Record the observable promise, owner,
assumptions, smallest failing trace, expected state and effects. Link the
shipping callers, theorem, regression and platform evidence. Reuse existing
audit tools and fixtures. Avoid a new specification language.

For example, if a terminal notice references event 94 while coverage ends at
84, keep the preview and request recovery. Completion with text requires
contiguous coverage and the referenced body in the same attempt and revision.
Given those inputs, recovery must reach the saved answer. Explicit no-output,
failure and cancellation have separate outcomes. Exhaustion exposes retry.

Prove the production decision against independent observations. Show reachable
accepted and rejected cases and state the delivery assumptions for progress.
A reducer that always waits must fail the progress check. Break a relevant
guard and confirm the proof or regression catches it. Audit axiom dependencies
and keep proof imports downstream of production. Distinguish this guarantee
from evidence about networking, compiled code and UI behavior.

## Cross the platform boundary once

Extend [the ABI](../shared/orb-spec/kernel_abi.json) when needed. Generate
bindings with stable tags, bounded lengths and exact 64-bit identifiers.
Pass compact summaries per logical transition. Keep payloads in host storage.
Use [lean-native](https://github.com/Th0rgal/lean-native) through the
[IR generator](../scripts/gen_orb_kernel_leannative_ll.py), NDK and JNI
for Android. Retain Kotlin and Compose for lifecycle and presentation.
Use existing desktop WASM and native LeanUI paths where applicable.

Replay the same sanitized inputs through direct Lean and each affected
shipping adapter. Compare state, rejection reasons and effects after every
step. Include malformed input and version skew. Shadow decisions without
executing effects twice. Resolve discrepancies before switching consumers,
exercise rollback and retire the superseded policy.

Verify device-specific behavior on target. For example, check link opening
after resize and scrolling on WPE and process recreation on Android.
See [CI methodology](ci/fast-ci-methodology.md) for selection and promotion.
