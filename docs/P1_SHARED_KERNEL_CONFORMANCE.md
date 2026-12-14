# Shared-kernel conformance: implementation and limits

`scripts/run_shared_kernel_conformance.py` executes every public symbol in
`shared/orb-spec/kernel_abi.json`: 152 Orb exports and 41 LeanSys exports (193
public exports across the 194-entry manifest after `#1488` added
`orb_slot_bypass_step`, live node resize / coordinator lane added
`orb_node_resize_step` and `orb_node_lane_step`, Phase R2b added
`orb_wire_verify_slice_io`, `orb_wire_encode_slice_step`, and
`orb_wire_decode_slice_step`, the `dgx-spark` / `lean-sys` `c8449e0` bump added 8 `leansys_*` gates plus `orb_fleet_endpoint_gate` and `orb_prefill_deadline_ms`, Phase R4 added `orb_scroll_policy_gap`,
`orb_scroll_policy_correct`, `orb_scroll_policy_step`, `orb_wire_scroll_slice_step`,
`orb_wire_stream_slice_step`, and `orb_wire_transcript_slice_step`, mission placement monotonicity added `orb_placement_merge_step`, Wave 4 added the 10 hot-path scanner, rate-limit, fleet-argmin, pool-pacer, confinement, 256-bit job-identity, validation-DAG, FTS5-lexer, and UTF-8/UTF-16 window steppers, Antigravity EAP account routing added `orb_model_account_admit` and `orb_model_account_score`, Phase R2-A added `orb_epoch_fence_step`, `orb_effect_outbox_step`, and `orb_crash_boundary_step`, remote replay rollback / stranded-pending recovery added `orb_activation_rollback_admit` and `orb_remote_replay_step`, fast memory / Paloma handoff added `orb_memory_tool_gate`, `orb_upload_cleanup_gate`, `orb_proxy_exhaustion_step`, `orb_composer_default_step`, `orb_cloud_handoff_step`, `orb_fast_poll_delay_ms`, and `orb_mcp_preflight_cache_gate`, Codex Cyber `/goal` (`#1497`), `/skill:<name>` delivery (`#1553`), occupied-worktree (`#1552`), and bounded-diff (`#352`) gates added `orb_codex_goal_launch_step`, `orb_codex_goal_preact_filter`, `orb_skill_slash_step`, `orb_worktree_decision_step`, and `orb_repo_diff_budget_step`, sidebar long-press / drag move added `orb_sidebar_move_target_admit` and `orb_sidebar_drag_step`, Phase R6-A added `orb_followup_queue_step`, `orb_transport_epoch_step`, and `orb_stream_open_tail_cap_step`, client link-budget / EWMA RTT pacing added `orb_rtt_ewma_step` and `orb_client_link_budget_step`, and multi-user RBAC / placement / spend / `orb-privd` user confinement added `orb_multiuser_rbac_step`, `orb_placement_role_admit`, `orb_user_spend_cap_step`, and `orb_privd_user_exec_step`). The inventoried compiler helper is excluded from the
public surface. The complete [P0–P7 roadmap](TRUSTWORTHY_SHARED_LEAN_ROADMAP.md)
and acceptance gates still apply. No phase is accepted by this harness.

Use reviewed compiler executables and the pinned LeanSys checkout explicitly:

```sh
python3 scripts/run_shared_kernel_conformance.py \
  --turbo-root /path/to/turbo-lean \
  --lean-sys-root /path/to/lean-sys \
  --lean-bin-dir /path/to/lean-4.36.0/bin \
  --expected-orb-head FULL_REVIEWED_ORB_SHA \
  --expected-turbo-head FULL_REVIEWED_TURBO_SHA \
  --out /path/to/new-evidence-directory
```

The output directory must not exist and should be outside the source worktrees.
The harness requires clean Orb, Turbo and pinned LeanSys inputs, checks the
caller-supplied full revisions, records resolved tools and version responses,
and hashes participating harness modules and generated artifacts recursively.
It requires POSIX process groups. Only Linux execution is established here;
Darwin command support is not a native Apple qualification receipt.
Each run preserves command arguments,
working directories, exit codes, stdout/stderr, source and tool hashes,
generated sources, binaries, inputs and observed values. Per-case SHA-256 receipts
bind the input, result, engine and the shared provenance hash. They are unsigned
consistency records, not authenticated execution attestations or proofs. Hashes
of command logs bind the supplied local receipts; dynamic libraries, operating
system, compiler correctness and hardware execution remain assumptions.

For each export the corpus includes six boundary vectors (0, 1, 2, 3, maximum,
maximum minus one) and two reproducibly seeded random vectors: 1544 base cases
across the current 193 public exports (1024 base / 1044 total at the 128-export
execution head `3c70e5ada` recorded below). Lean-witnessed domain mutation
vectors, 30 answer recovery fixtures, 16 send reconciliation fixtures,
29 answer measurement fixtures and 64 snapshot admission fixtures extend a current 193-export run to 1718 cases.
This small scalar corpus is not exhaustive fuzzing. Stock Lean executes wrappers
calling the actual exported Lean definitions. Those wrappers also compile via
stock `lean -c` and `leanc`. Native C is compiled from the vendored artifact;
generated Rust FFI calls exercise the same C ABI. Scalar WASM compiles that C
using Clang's freestanding headers and explicit LLD WASM mode, then runs in Node.
UInt64 values cross JavaScript boundaries as decimal strings and BigInt.
LNIR uses the actual source frontend and interpreter; errors remain failures.
No handwritten behavioral oracle, precomputed answer, or mocked engine supplies
an execution result.

Native calls execute in supervised subprocesses, with active case markers and
flushed observations. Timeouts, crash signals and SIGTERM preserve command
receipts; partial valid rows remain separate from complete engines and are
compared when a complete stock reference exists. LNIR uses one request per
input/case and validates a strict decimal UInt64 result, avoiding positional
identity within repeated-declaration batches and unbounded command lines.
Missing tools, unsuccessful commands, bad row identities and incomplete engines
remain visible. A mismatch or mutation-qualification failure exits 1.
Malformed output retains independently valid expected-ID observations for
comparison, including rows after a malformed line. All occurrences of a duplicate
identity are excluded as ambiguous, with the engine explicitly blocked. Extra IDs
cannot discard valid observations. Once a built mutant is invoked, malformed,
missing or duplicate results, crashes and timeouts fail qualification (exit 1);
unavailable build/reference prerequisites remain incomplete (exit 2).
The harness exits `0` (`PASS`) only when all six required scalar engines
(`stock_lean`, `stock_extracted_c`, `vendored_native_c`, `rust_abi`, `wasm`,
`lnir`) complete every public-export and witness case with zero mismatches, all
production host adapters (`rust_orb_spec` via `crates/orb-spec`,
`projection_invariants` shared fixtures, and `jni_x86_64` via the shipped
`liborb_kernel.so`) agree with `stock_lean`, the 3-way loop/alias/RC corpus
(`scripts/conformance_loop_alias_rc.lean`) agrees across `stock_lean`,
`stock_extracted_c`, `lnir`, and `lnir --opt` with `live_objects == 0` and
passing `validate-tv`, and all 39 Lean-witnessed domain mutants (`lean/Orb/MutantSuite.lean`,
3 per family across all 13 roadmap families) plus the low-bit scalar shims are
killed in both native C and WebAssembly. Otherwise any missing engine or
unqualified stage exits `2` (`INCOMPLETE`) and any mismatch or surviving mutant
exits `1` (`FAIL`). Physical iPhone 13 mini and Pixel 8 hardware remain
explicitly recorded as `BLOCKED_PHYSICAL_DEVICE`.

The initial workspace run executed all 896 cases in stock Lean, extracted C,
vendored native C, generated Rust ABI and WASM with zero observed mismatches.
LNIR failed on missing UInt casts, scalar type errors and unresolved calls; it was
not counted as a successful engine. Subsequent runs must retain their own exact
source/command receipts. The mandatory missing NTT binding and failed/missing CI
checks in turbo-lean PR264 remain blockers; this harness does not waive them.
P2 bootstrap/deduplication is still open. Physical iPhone13 mini and Pixel8 remain
`BLOCKED_PHYSICAL_DEVICE`. No merge or production deployment follows from these
local observations.


The exact `c02351a5` full run terminated with exit **2 / INCOMPLETE**:
five complete scalar paths (896 rows each), 16 agreeing partial LNIR observations,
880 failed LNIR requests, 3,600 comparisons and zero observed mismatches. Native
and WASM low-bit mutants were detected on exactly cases 96–103. These paths share
implementations: Rust FFI and WASM both exercise the vendored C; this is not five
independent implementations. The mandatory NTT binding and broader P1 gates
remain open.

Follow-up evidence repairs include partial observations in schema-v2 case
receipts with `engine_complete: false`. Missing cases receive no synthetic rows.
The provenance hash also binds all three repository identities (including
LeanSys), clean-state observations and environment metadata. Command outputs
require unsigned decimal tokens, matching the LNIR value contract; decimal
leading zeros are not an additional canonical-format requirement. LNIR failures
retain their count and point to the raw error/command files. Hashes remain
unsigned consistency checks, not execution attestations. These reporting repairs
do not turn prior-run receipts into a fresh engine execution at the repair head.

A subsequent fresh run at Orb `10252589` / Turbo `854184b7` terminated with
**exit 2 / INCOMPLETE**. Thirteen harness tests passed. Five scalar paths
completed 896 cases each; LNIR produced 333 agreeing partial observations and
563 failed requests: 432 UInt8 equality, 91 UInt8 less-or-equal, 16 UInt8
less-than and 24 local-helper calls. There were 3,917 comparisons, zero observed
mismatches and 4,813 case receipts, including 333 partial records. Both mutants
were killed on exactly cases 96–103. This is fresh evidence for those exact
heads, separate from the earlier reporting-only replay.

Full-receipt review exposed a reporter boundary: failed compile/link commands
could print valid-looking rows and have them admitted as partial execution.
Commands now default to the prerequisite role; only explicitly marked case
execution can contribute failed-command stdout as observations. An actual
nonzero subprocess regression verifies rejection for prerequisites and retention
of a real execution mismatch. Engines inherit an explicit path/home/temp
environment allowlist; credentials and injection variables are excluded. The
effective environment and Python binary identity are recorded in provenance.
These follow-up repairs do not rerun or retroactively relabel the prior run.
Clean source heads plus tool digests do not alone establish binary-to-source
build lineage; build receipts and the trusted build/toolchain remain separate
assumptions, not a compiler-correctness proof.

Subsequent review also reproduced dropped LNIR observations when a process emitted
valid one-row JSON then exited nonzero. The per-case path now applies the same
identity/value checks to preserved execution stdout while retaining the request
failure. Such rows are partial evidence and a mismatching row forces exit 1;
invalid JSON or wrong identity contributes no observation. Both baseline and
mutant WASM calls share the explicit execution role. These reporter tests use
fixture subprocesses, not real engine qualification or a new full conformance run.
The environment allowlist currently targets the qualified Linux toolchain;
non-default SDK/Rustup/Nix environments may require explicit future support.
PATH/HOME/configuration, interpreter libraries and tool-resolution mediators are
trusted dependencies; binary hashes do not attest those dependencies. Command
history is hashed in provenance separately from the artifact inventory.

Response processing stays inside each request's ordinary-exception boundary.
A real subprocess regression emits an earlier valid mismatch then deeply nested
JSON (both zero and nonzero exits): parser recursion failure retains the earlier
partial mismatch and forces FAIL. SystemExit/KeyboardInterrupt remain outside
that catch. Early tool-resolution failures can leave only commands.json rather
than a normal report; such setup failures establish no engine qualification and
must retain their original evidence directory rather than retrying over it.

## Exact-head qualification, 2026-10-31

Fresh execution at Orb `3c70e5ada278a4e37e0180255f360aa2ff5fe86c`,
Turbo `e585ba96f58cb06414ce5e3216f3ffc0ce235300` (merged Stage 1D #280),
and LeanSys `c089f3e31dbd36f2bde2219913d5b9c90da670be` exited **0 / PASS**.
All three input checkouts were clean. Later documentation commits are not new
execution heads and do not retroactively change these receipts.

All six engines executed 1044 cases over 128 public exports: 5220 comparisons,
zero observed mismatches. Rust production wrappers passed 1044 rows; shipped
x86_64 JNI passed 524 rows over 64 JNI exports; 19 projection fixture cases passed.
The loop/alias/RC corpus passed 42 cases across stock Lean, extracted C, LNIR and
optimized LNIR, with seven probes, zero live objects and passing symbolic TV.
All seven mutation families killed three domain mutants each: **21 distinct
domain mutants**, each executed in native and WASM (42 kills), plus two scalar
shim executions, giving **44 killed mutation executions**, not 44 distinct mutants.
The conformance harness unit suite passed 21 tests.

Evidence directory: `/srv/sandboxed-storage/host-tmp/opencode/p1-final-e585ba9-20261031`.

| Receipt | SHA-256 |
| --- | --- |
| `report.json` | `88acaae9c5c7add56e9258ef51c83925f35a446d9d9ca8a4b807f55df0d8ad70` |
| `provenance.json` | `8f1a3af1c0f7040561953d630d59e10774bc7770242be4197c0f4066dff51016` |
| `commands.json` | `e93caaf14b6b1f43c3465ea1177949419df5a7cc6f3b2ad49922a9041f03c907` |
| `case-receipts.jsonl` | `c34b6a17857a35845ad8d6ec3c925fac7e8afb252dd216f0cc88cef19dd16939` |

These are local unsigned receipts, not durable public artifact hosting or proof
of complete host wiring. On current `master` (194 manifest entries including
`orb_slot_bypass_step`, `orb_node_resize_step`, `orb_node_lane_step`, the Phase R2b `orb_wire_*_slice_*` exports, Phase R3 Cluster 1–4 partial evidence, the `dgx-spark` / `lean-sys` `c8449e0` gates, Phase R4 Scroll / Stream / Transcript zero-copy slice ABI exports, `orb_placement_merge_step`, Wave 3.2 / Wave 4 scanner, pacer, confinement, DAG, FTS5, UTF-16, and `LeanSys` host-gate evidence, `orb_model_account_{admit,score}`, the Phase R2-A `orb_epoch_fence_step`, `orb_effect_outbox_step`, and `orb_crash_boundary_step` exports, `orb_activation_rollback_admit` / `orb_remote_replay_step`, the fast memory / Paloma handoff exports, the `#1497` / `#1553` / `#1552` / `#352` gates, `orb_sidebar_{move_target_admit,drag_step}`, the Phase R6-A `orb_followup_queue_step`, `orb_transport_epoch_step`, and `orb_stream_open_tail_cap_step` exports, client link-budget / EWMA RTT pacing `orb_{rtt_ewma,client_link_budget}_step`, and multi-user RBAC / placement / spend / `orb-privd` user confinement `orb_{multiuser_rbac_step,placement_role_admit,user_spend_cap_step,privd_user_exec_step}`), the coverage registry remains **127 partial / 67
unconnected** (`acceptance: INCOMPLETE`; 23 partial / 106 unconnected across the
129 entries at execution head `3c70e5ada`). Physical iPhone/Pixel execution
remains blocked. See [P3 target qualification](P3_TARGET_QUALIFICATION_REPORT.md)
for the separate execution-versus-cross-compilation scope. Earlier incomplete
runs above remain historical evidence; they are not relabeled by this successful
run.
