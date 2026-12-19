# Native transcript reuse on composer edits

Contract frozen against Th0rgal/orb master 01e425e98 (#2913 included).
Covered code: `lean/OrbDesktop/OrbDesktop/{TranscriptReuse,Main}.lean`.

A composer edit, selection, caret or IME update must preserve the transcript's
visible pixels, hit regions, focus order and scroll regions. Reuse applies only
to shaped, measured, viewport-virtualized transcript rows. The composer, chrome,
layout, focus decoration, scene construction and renderer/image uploads still
run. Explicit full repaint remains an independent uncached oracle.

Reuse requires exact equality of the transcript inputs: runtime session, atlas
generation, the IDs and face pointers of all five fonts, full effective theme, scale, logical viewport,
image dimensions/generations, screen, mission, completed turns, displayed stream
and active-stream mode, scroll policy, history banner state, selected status and
hover target. No content hash is an equality witness. A miss takes the existing
assembly path. Completed-turn storage retains only the current transcript's
working set; a 512-entry FIFO cannot hold a 1000-turn sequential scan.

Regression traces must include typing/IME/caret changes after warming 1000 turns;
recent-first history followed by older-page prepend (including banner/error and
scroll-anchor changes); streaming and turn boundaries; mission/session switches;
scroll/hover, side panel, viewport, theme, scale, font, atlas and image changes.
Keep offscreen focus placeholders and exact-height spacers.

## Human Spec Card

- Positive trace: warm a live transcript, type in its composer, reuse its rows,
  rebuild the frame and compare with forced full repaint.
- Kernel checks: projection independence from composer/IME state and concrete
  positive/negative key traces in `Spec/StreamDamage.lean`.
- Executable checks: production cache counters and full-frame parity in the
  native self-test. This is the oracle for IO/shaping/virtualization correspondence;
  the projection proofs do not prove the FFI renderer.
- Outside scope: renderer/font/driver correctness and constant-space storage for
  arbitrarily large loaded histories. Android uses its own native rendering cache;
  this change introduces no shared behavioral decision or visible feature gap.

See [cache lifecycle and invalidation](typing-transcript-fixup.md) for the font,
session and atlas regression tests.

Measurement protocol: headless native runtime, 1280x800, 1000 distinct completed
turns, warm then repeated composer edits. Timing starts before text-event reduction
and ends after CPU framebuffer completion. Input queueing, compositor presentation
and display scanout are excluded; this is not physical key-to-display latency. Report actual assembly/turn hit/miss
counts, work units, errors, wall-clock distributions and process peak RSS. Ablate
only assembled-row reuse, keeping the same current-turn working set, then run the
same edits. Timings are local observations, not a device-wide frame-budget claim.

## Local evidence (2026-12-19)

Existing local x86_64 i7-7700, Lean 4.36.0, clang 18 `-O3` with generic x86_64
codegen, headless CPU renderer, scale120=120, 1280x800. Three fresh processes per
variant; each warms the same 20-event text trace and measures 20 events per arm.
The 1000 distinct turns include markdown, code and ten Mermaid diagrams. Each
process also runs the full-render differential invalidation suite. All processes
exited 0. `work_units=20`, `error_count=0` for every measured arm. The harness
asserts 20 newly rendered frames and the complete 20-character composer edit result
in each arm. Cold misses are 1000; retained entries are 1000 (candidate) or 512
(FIFO). Every event has an unsorted raw sample, with separate view timings.

Reproduce the deterministic fixture from the repository root:

```sh
target/native/orb-desktop-native --bench-typing 20 > typing.jsonl
```

The fixture is built into the benchmark; it needs no Core or live mission feed.
See [raw samples, process measurements and FIFO reconstruction patch](typing-transcript-bench/README.md).
The two JSONL records are the candidate and assembled-reuse ablation arms.

| Variant | Event → CPU frame p50, ms | p95, ms | View p50, ms | Cache work per 20 edits |
| --- | --- | --- | --- | --- |
| Original 512 FIFO loop, assembled reuse disabled | 20.66–22.20 | 42.36–44.56 | 20.44–21.95 | 20,000 misses, 0 hits |
| Current working set, assembled reuse disabled | 0.88–0.90 | 1.20–1.24 | 0.68–0.69 | 20,000 hits, 0 misses |
| Current working set + assembled reuse | 0.58–0.59 | 0.75–0.78 | 0.39 | 20 reuse hits, 0 assemblies/turn lookups |

The FIFO baseline is an instrumented reconstruction, not an unmodified master
binary: the same current harness/renderer and guards, with the completed-turn
loop copied from master `01e425e9893fdd230d2bc83d6b951950d0e5ef72` and assembled
reuse disabled. Only cache-work assertions were adjusted to require 512 retained
entries and 1000 misses per event. Its differential suite also passed. This
isolates the two cache changes without shipping a second production path.

`/usr/bin/time -v` measured whole-harness peak RSS of 95,600–95,712 KiB for the
candidate versus 81,116–82,200 KiB for the FIFO reconstruction (about 14 MiB
more at the mean process peak). Whole-process elapsed time, including setup/warmup/parity, was 1.84–1.97 s
versus 3.15–3.29 s. These are process peaks, not isolated retained-cache byte counts.
Storage scales with the loaded history. The measurements above predate the
lifecycle fix. The next render after leaving a live transcript now releases
the owning session's retained rows.

Why not twice as fast again: with both cache changes, view construction still
costs about 0.39 ms (exact key comparisons, chrome/composer shaping, layout and
scene construction), and the rest of the CPU frame costs about 0.20 ms. The
remaining key comparison is linear in loaded turns; these results are not a
constant-time or universal 60 Hz claim. The separate 120-turn streaming benchmark
had p95=35.35 ms, so this does not establish a general stream frame budget.

The native self-test passed with `ORB_REQUIRE_WINDOW_EFFECTS_GPU=1` on lavapipe,
including image/atlas upload and fallback checks. The new parity suite compares
pixels using each frame's own atlas; scroll/editor metadata compares geometry
and clusters after removing atlas addresses, since cold packing order can differ.
`InputU6Sweep`, the 20-frame and 60-frame long-stream forced-full repaint checks,
and the pure `StreamDamage` guards passed. `#print axioms` for the new projection
theorem reports only `propext`, `Classical.choice`, `Quot.sound` (no sorry/custom
axioms). Its selected `audit-spec` passes. Whole-shard heuristic audit still
reports the same two pre-existing tautology flags as master, with no vacuity or
horizontal-packing warnings; that whole audit is not reported as passing.

Local build limitation: installed turbo-lean's zygote does not handle Lean 4.36's
`CtorFieldInfo.spilled`. The master CI CAS pack was imported first, then the
repository's raw-Lake debug fallback was used. The system linker also selected
an older libc++; the final executable used the same generated objects/response
file with the matching Lean toolchain `lib` directory first in its search path.
No source dependency or pin was changed to accommodate either local issue.
