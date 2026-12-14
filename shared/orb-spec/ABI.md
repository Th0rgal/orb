# Orb kernel ABI

`kernel_abi.json` is the single source of truth for the verified kernel's C
surface: every exported symbol, its return type, and the order, name and C
type of each argument. The proofs live in `lean/Orb/Kernel.lean` (orb-spec)
and in `lean-sys` (`leansys_*`). The vendored C is
`cabi/orb_kernel_unboxed.c`.

## Generated files

`scripts/gen_kernel_bindings.py` writes these files. Do not edit them by hand.

| File | Contents |
| --- | --- |
| `shared/orb-spec/cabi/orb_kernel.h` | one prototype per manifest entry, in manifest order |
| `android_dashboard/app/src/main/jni/orb_kernel_jni.c` | a `Java_sh_sandboxed_dashboard_orb_OrbKernel_<method>` thunk for every entry with a `jni` block |
| `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbKernel.kt` | Kotlin `external fun` declarations and typed JNI wrappers (zero fallback duplication) |

```sh
python3 scripts/gen_kernel_bindings.py          # regenerate
python3 scripts/gen_kernel_bindings.py --check  # CI: fail if stale
```

## Answer measurement v1

`orb_measure_answer_step` is an observer only. No collector runs by default.
The host supplies an open measurement, a plan-validated deadline in 1–60000 ms,
and monotonic elapsed microseconds. Use nonzero, session-local scope and
navigation IDs. Use equality-preserving frame IDs for the checked and rendered
objects. Preserve the full unsigned 64 bits with BigInt or ULong, including
through signed JNI Long slots.

Pending values 0–2 are waiting, retry and refusal. Signals 0–8 are body, retry,
refusal, no output, failure, cancellation, departure, observer loss and deadline.
Flags 1 and 2 mean active and in view. Only body accepts attestation (4),
full body (8) and frame IDs. Only deadline accepts coverage (16). Departure and
loss take no flags. Unused inputs are zero.

The result low byte 1–3 retains the pending value plus one. Values 4–12 finish
the open in `Orb.AnswerMeasurement.Outcome` order, and 255 rejects the call.
Bits 8–23 carry the first observed result and bits 24–39 the body time. Each
time slot, including input `first`, is zero for absent or milliseconds plus one.
A retained result can be fed back into the same open. Never feed back a terminal
or invalid result. `Orb.AnswerMeasurement.Wire.wire_refines` checks the mapping
against the typed step. It assumes correct host timing and identity evidence.

## Manifest schema

```jsonc
{
  "name": "leansys_sse_frame_scan",           // exported C symbol
  "ret": "uint8_t",                           // uint8_t | uint32_t | uint64_t
  "params": [
    {"name": "frameOff", "type": "uint64_t"}, // JNI: uint64_t -> jlong, others -> jint
    {"name": "lastByte", "type": "uint8_t"},
    {"name": "utilizationPct", "type": "uint8_t", "jni": "sat_u8"} // clamp jint to 0..255
  ],
  "jni": {"method": "leansysSseFrameScan", "ret": "jbyte"},       // optional
  "internal": true                            // optional: helper, never JNI-exported
}
```

The generator rejects duplicate symbols, duplicate JNI methods, duplicate
parameter names, unsupported types, and `sat_u8` on anything other than `uint8_t`.

## Changing a kernel signature

1. Change the Lean spec (`lean/Orb/Kernel.lean` and `lean/Orb/Spec.lean`, pinned to `leanprover/lean4:v4.36.0`) and regenerate `cabi/orb_kernel_unboxed.c` with
   `scripts/gen_orb_kernel_unboxed.py` (which uses `turbo-lean build --project-dir lean` or direct `lean` compilation with zero `lake`/`elan` dependency; CI runs it with `--check`).
2. Update the entry in `kernel_abi.json` and run `python3 scripts/gen_kernel_bindings.py`.
3. Update the matching Rust signature in `crates/orb-spec/src/lib.rs` (`crates/orb-spec/build.rs` compiles `cabi/orb_kernel_unboxed.c` directly into `liborb_spec_cabi.a` and verifies via `nm` that all 101 `orb_*` and 33 `leansys_*` public symbols plus inventoried helpers in `kernel_abi.json` are defined with zero undefined runtime references) and the matching `external fun` in `OrbKernel.kt`. The lint compares its arity and Kotlin types with the manifest.
4. Rebuild the host test library
   `android_dashboard/app/src/test/resources/jni/liborb_kernel.so` and the
   Android `jniLibs` with `scripts/build_android_kernel_so.sh` (NDK; CI checks
   the recorded source hash and the exported ABI with `--check`).

For example, `leansys_sse_frame_scan` takes six arguments. The last,
`lastByte`, is the final byte of the frame, so a frame can only be admitted
when it ends on a line terminator.

## Call-site lint

`scripts/lint_kernel_calls.py` scans the TypeScript, Kotlin and Swift clients.
Each rule targets a bug class that has shipped before:

| Rule | Rejects |
| --- | --- |
| `duplicated-count` | `gfmPipeRowAdmitted(..., cells.size, cells.size)`: passing the same count as `colCount` and `sepCols` makes the separator check vacuous |
| `synthetic-length` | fabricated spans (`len + 7`, `max(1, n)`, an offset-0 row with `rowLen == bufLen`) instead of real offsets in the source buffer |
| `stale-tag-kind` | tag-kind ranges that still admit kind 4 (`tagKind <= 4`, `1...4`, `in 1..4`); the kernel admits kinds 1..3 |
| `jni-arity` | a Kotlin `external fun` that disagrees with the manifest |

`scripts/test_kernel_abi.py` covers the manifest, the generator and every lint
rule. `.github/workflows/kernel-abi.yml` runs all of the above and compiles the
C-ABI and JNI into a host `.so`, then checks that it exports every manifest
symbol.
