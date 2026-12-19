# 1000-turn typing benchmark evidence

From the repository root, after building the native desktop binary:

```sh
target/native/orb-desktop-native --bench-typing 20 > typing.jsonl
```

This launches a deterministic **headless** 1000-turn fixture (distinct markdown/code,
ten Mermaid diagrams, history banner and active mission). No running Core, database,
network feed or paid service is needed. It warms a 20-edit trace, then measures
20 text events with reuse and 20 with assembled reuse cleared. The fixture is
created inside `typingTranscriptSelfTest`; this command does not populate a live
interactive mission. `--self-test` also runs this fixture.

`timing_scope=text_event_to_cpu_frame` starts before `stepDesktopEvent (.text "x")`
and ends after `Runtime.stepFrameWithRegions` returns with its CPU framebuffer.
It includes event reduction, view/layout/scene construction and damage painting.
It excludes input dispatch/queueing, compositor presentation, display scanout and
process startup. It is not physical key-to-display latency. `view_us` isolates
view construction; `event_cpu_us` contains every unsorted measured event in µs.
Summary percentiles use sorted index `n/2` and `min(n-1,n*95/100)`; with 20 events,
the p95 is the maximum. Frames rendered and the complete final composer text
are asserted, in addition to production hit/miss counts and differential checks.
`work_units=20,error_count=0` is emitted only after these measured-arm assertions;
a later parity failure still makes the process exit nonzero.

`candidate-{0,1,2}.jsonl` and `fifo-{0,1,2}.jsonl` are three fresh processes
per variant, executed sequentially in alternating order. Matching `*-time.txt`
files are raw `/usr/bin/time -v` output (the whole harness includes setup, warmup
and differential validation, not just measured events). No samples were removed.

`fifo.patch` applies to this PR's `lean/OrbDesktop/OrbDesktop/Main.lean` to
reconstruct the old 512 FIFO loop and disable assembled reuse. It changes only
the cache policy and corresponding work assertions. This is an instrumented
reconstruction, **not an unmodified master executable**. Both arms of the FIFO
binary deliberately use the same old policy. Use its non-ablated arm when comparing
with the candidate; the second arm is another repeated FIFO trace.

To reconstruct without touching the checkout:

```sh
mkdir -p .cache/typing-fifo/lean/OrbDesktop/OrbDesktop
cp lean/OrbDesktop/OrbDesktop/Main.lean .cache/typing-fifo/lean/OrbDesktop/OrbDesktop/
(cd .cache/typing-fifo && patch -p1 < ../../docs/ui/typing-transcript-bench/fifo.patch)
```

Compile that Main with the same dependency oleans, Lean toolchain and C flags as
the candidate, then link it instead of `Main.c.o.export` in the generated native
response file. The patch also preserves the identical timing scope, text/frame
assertions, full-render oracle and raw sample output. `fifo.patch` is evidence,
not a supported production cache option. For the local Lean4.36/toolchain linker
workaround, see the parent evidence document.

Final candidate validation logs are `self-test.txt` (lavapipe with required GPU
window effects), `repaint.jsonl` (`--verify-repaint --bench 20 --width 1470 --height 923`)
and `repaint-long.jsonl` (`--verify-repaint --bench-long 60` at the same size).
All exited 0; `InputU6Sweep` and `Spec/StreamDamage.lean` also passed.
