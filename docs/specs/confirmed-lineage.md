# Confirmed mission versions

A worker created by a controller may use a different harness. It cannot change
which conversation the operator addresses. A transfer changes that answer only
when Core commits the handoff. A historical tab keeps its original transcript
and harness. A link to the current version must point to a resolved identity.

## Input and ownership

Use one authorized snapshot and an injective mapping between mission IDs and
local ordinals. Ordinal order has no meaning. Core owns revisions per source.
Feed `Orb.Lineage.resolve` facts, a revision ceiling for each source, the
viewed ID and a fixed inspection budget. Do not compare revisions between
missions. A caller seeking an older view must retain the facts for that view.

- A child or even a newly created fork supplies no successor evidence.
- `confirmed source revision (some target)` requires a durable transfer
  commitment. Authorize the fork, validate the owner, source revision and
  execution generation, and commit the transfer before publishing this fact.
- `confirmed source revision none` means a source with no current successor,
  including a committed reopen. An omitted field, an unavailable destination
  and a partial status update supply no fact. A generic retry supersession
  is not a harness transfer.

## Core transfer writes

For a transfer archive, send numeric `expected_state_revision` and
`expected_run_generation` from the same source snapshot with
`successor_mission_id`. Partial, null or malformed fences and fences on a
plain status change return 400. Legacy callers may omit both and cannot
distinguish a stale request after a reopen. Core's schema and additive
migration require a non-null revision. Never guess a missing revision.

Inside the write transaction, Core checks the direct authorized fork and
resolves the proposed two-row view. The only acceptable terminal ID is the
named successor. A competing link, cycle or unresolved third row returns
409 `transfer_lineage_conflict`. A stale precondition cannot authorize any
writes. Refetch on 409 `transfer_source_changed`.

Core saves one handoff receipt per source with the request and committed
version pairs in the archive transaction. While the acknowledged link and
committed version still match, a retry with the exact original pair can
return success without moving workers or reminders again. A current or
unfenced retry of a receipted link also has no effects. An old link without
a receipt can still repair retained workers under the normal archive fences.
The repair creates a receipt. A refused fence or failed receipt rolls back
the entire handoff.

Only a new link advances the source revision, even if the source was
already acknowledged. Each committed handoff or legacy repair invalidates
each endpoint once without changing the successor's status. A replay emits
no presentation hints. Both the dedicated `/transfer-archive` and legacy
`/status` route leave these hints to the committed handoff. A plain status change invalidates the requested view
once, and repeating the unchanged status adds no hint when nothing changed.
See `testTransferArchiveSuccessor`.

## Review card

The executable definitions are in `lean/Orb/Lineage.lean`. The following
claims and concrete traces are in `lean/Orb/LineageSpec.lean`.

- **Identity.** `current_has_confirmed_path` requires an actual commitment
  at every hop, no repeated ID and an explicit end. `child_invisible` covers
  insertion anywhere in the history. Eight workers leave mission 1 current.
  Two confirmed hops from 1 through 2 to 10 select 10.
- **Freshness.** `backed_by_record`, `newest_undisputed` and
  `newest_selected` characterize exactly when a visible record wins.
  `late_record_invisible` and `replay_permutation` cover stale deliveries
  and arbitrary reorderings. At source revision 4 the same chain ends at 1.
  A revision 6 clear defeats a delayed revision 5 link.
- **Completeness.** `resolve_complete` proves that every acyclic chain
  of uncontested latest visible commitments ending in an explicit clear
  resolves to that endpoint when the budget covers every row, including
  the clear. `CompleteChain` uses snapshot facts directly. It assumes
  neither successful selection nor resolution. `four_rows_reachable`
  witnesses three transfers and a clear. `rejects_three_row_cap` checks
  that four inspections succeed where a hidden cap of three would truncate.
- **Refusal.** `closed_chain_never_current` covers arbitrary closed cycles.
  A repeated ID or disagreement at the newest revision reports conflict.
  Missing rows and an exhausted budget report incomplete evidence. Neither
  authorizes sending to an intermediate row. Concrete cases also check
  repairing a tie with a newer clear and detecting a cycle at the budget bound.

The kernel ABI workflow compiles these modules and runs the axiom, structural
and tightness audits. Core uses the reducer on transfer writes and reads.
The proofs do not establish completeness of a received snapshot, Core
storage atomicity, identity interning, ABI decoding or live UI behavior.

## Read projection

List, detail and open read the source and up to 15 subsequent rows in
one SQLite statement. Only archived or acknowledged sources can yield
edges. Every destination needs the same owner, a matching parent and
`fork-of:` tag, and access for the viewer. An unlinked source skips the
recursive query. A missing row, denied hop or exhausted budget yields
`incomplete`. A cycle yields `conflict`. Neither includes a path.
The pre-existing direct supersession field still identifies replacement
attempts and cannot independently authorize a redirect.

`lineage.revision` belongs to the source. When `lineage.kind` is
`current`, an absent path denotes an explicit clear and a nonempty
`lineage.path` contains the successive destination IDs, each with its
own revision and generation. Its final ID identifies the current version.
This is a navigation result. Selecting another version must load its own
execution, transcript and controls. A write still needs its own fences.

Desktop and Android validate wire shape and reject contradictory cached
versions without deriving a partial destination. When a cached hop also
carries a decision, it must confirm the same remaining path, including
each revision and generation. An explicit conflict or incomplete decision
keeps navigation on the viewed mission until refresh. A missing page alone
does not contradict Core. The native sidebar receives the projected worker
parents and superseded flags. Readers keep a bounded compatibility walk
for servers predating this field. `shared/orb-spec/fixtures/confirmed-lineage.json`
exercises both readers, including the case of a missing intermediate page.

### Stopping a source for transfer

Send both numeric `expected_state_revision` and `expected_run_generation`
to `POST /api/control/missions/:id/transfer-stop`. Partial pairs are invalid.
A stale pair, a successor or unresolved node submission returns 409 with
no cancellation. The hosted transaction interrupts the source, records
job-specific cancellation intents and revokes session tethers. A delayed
warm-process stop cannot claim a newer generation. Match the returned
`mission_id`, `state_revision` and `run_generation` against fresh stopped
detail before proceeding. A job intent alone does not establish process exit.

Cloud cancellation at `/cloud/transfer-stop` checks the same pair and execution revision in one
transaction. Its acknowledgement means cancellation was requested. Wait
for stopped detail before using its version. Ordinary operator stops without
a version pair retain their prior semantics. Use `/transfer-archive` for the handoff and never retry these routes through ordinary `/status` or `/cancel`
because older servers can ignore the version fields.

### Overlapping pages

Desktop and Android compare two observations of the same mission with
`orb_snapshot_admitted`. Each adapter compares the incoming generation,
revision and timestamp with the stored field. Equal or unavailable fields
encode 0, older fields 1 and newer fields 2. The Lean kernel uses the first
ordered field in that priority order. A tie admits the incoming observation.
Missing fields make this a pairwise decision, unsuitable for sorting.
Neither the proof nor the ABI authenticates a timestamp or reconstructs
missing revisions.

The web client requires the checked WASM at startup. Android delegates to
lean-native through JNI when different rows share an ID. If that entry
point is unavailable, the client retains the original navigation target
and shows the unresolved rows with an error. The fixture
`shared/orb-spec/fixtures/snapshot-admission.json` covers both raw adapter
inputs and the scalar decision. `Orb.SnapshotAdmissionSpec` proves the
priority rule and rejects invalid codes. Mutant m46 swaps the first two
priorities.
