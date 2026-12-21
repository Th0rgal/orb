# Transcript lattice — human spec card

`Th0rgal/orb` base `6e90a9ff44b5edda4194f5bed02ef395993daa6a`, contract `72f017db2`.
Model: `lean/OrbCore/OrbCore/Spec/TranscriptLattice.lean`. Replay:
`fixtures/transcript-lattice.json` in `OrbCore.TurnOutcomeTests`.

Within one history epoch each sequence, finalized turn, boundary, and row identity
is a fact. Zero means absent. Positive row ranks 1–3 mean spine, truncated,
and full. Interval coverage is modeled pointwise, not by interval encoding.

- **Proved:** `idem`, `comm`, `assoc`, `grows`, and `monotone` for pointwise join;
  `raw_coverage`, `stays_final`, and `turns_never_shrink` for a fixed enumeration
  of nonqueued IDs. `classification_immutable` assumes a stable server registry
  by identity. `updates_iff` admits strictly newer epoch/revision pairs only.
- **Executable trace:** disk detail 3 survives open detail 2 and spine detail 1.
  Usage 490 ignores stale 310 and equal-version 390, then drops to 220 on
  revision 5. Epoch 2 admits 80 and rejects epoch 1 revision 9.
- **Not proved:** JSON extraction, scheduler provenance, SQL selection, and
  provider usage reporting. HTTP regressions exercise these boundaries; no
  mutation score is claimed. Identity normalization, explicit resets, tombstones,
  client rendering, and native ABI conformance are outside this model.
