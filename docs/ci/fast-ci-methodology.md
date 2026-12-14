# Fast & Non-Blocking CI Methodology

> **Hindsight retention metadata:** `bank: thomas` · `document_id: methodology-fast-ci-v1` · `is_agent_summary: true`
> Cross-repository engineering methodology for keeping CI fast (`< 5 min` merge gates), deterministic, non-blocking, and cost-efficient across Lean 4 (`orb`, `verity`, `turbo-lean`), TypeScript/SolidJS, Kotlin/Android, and Nix repositories.

## 1. Two-Tier Gate (Blocking vs. Non-Blocking)

Separate **merge-gating verification** from **heavy packaging / visual parity / cold-build audits**:

- **Tier 1 — Blocking Merge Gate (target `< 5 min`, deterministic):**
  - Format & hygiene checks on changed files.
  - Typecheck (`tsc --noEmit`) and changed-domain unit tests.
  - Differential Lean verification (`turbo-lean pr-verify --base <base> --receipt ...` + `verify-receipt`) and parallelized `audit-spec`.
  - Never block merges on 30–60 minute packaging or full pixel-diff runs when a fast build + unit gate already covers the change.
- **Tier 2 — Async / Post-Merge / Nightly:**
  - Full Nix packaging (`nix.yml`, ~55 min unless backed by a binary cache).
  - Full headless visual/pixel-parity suites (`leanui-parity.yml`, ~26 min).
  - Cold clean-build exact-head receipts (`cold_project` / `clean_build` on daily schedule or manual dispatch).

## 2. Build Once, Test Once, Deploy Exact Artifacts

- CI compiles and tests once per exact Git tree hash; deployers (`orb-deploy`, Nix Attic/Cachix caches) consume those exact artifacts instead of recompiling on target hosts (see [`build-once.md`](build-once.md)).
- When landing multiple ready PRs, test them once together via batch merge (`scripts/batch_merge.py`, see [`batch-merge.md`](batch-merge.md)) or a merge queue rather than running N sequential full CI pipelines.

## 3. Fail-Safe Domain-Scoped Planning

- Maintain a declarative domain table (`ci/domains.toml`) tested in CI (`scripts/test_ci_plan.py`) so every tracked file is owned by a domain.
- Unclaimed paths, CI workflow edits, or uncomputable diffs fail safe to a full run.
- Keep disjoint domains granular (e.g. docs-only, desktop UI, Android APK, LeanUI parity, individual Lean packages) so a UI edit never triggers a Lean build and a LeanUI edit never triggers a 55-minute `orb-core` Nix build.

A late synchronize event can still say draft when the ready event named a
previous commit. Plan queries the live PR before checkout. A draft, a changed
base or head, or an API error fails Plan and CI OK without launching the
selected suites. Both receipt writers check the live PR again and verify the
original merge parents. A ready event cannot supply a different head.

If delivery order or an API outage leaves the current candidate blocked,
confirm GitHub shows the expected head and base, then rerun **all jobs** on
the matching PR run. A draft event can recover once that same pair is ready.
If there is no matching run, toggle draft then ready on the settled candidate.
Never use a previous head's green result.

## 4. Zero-Copy Warm Caches & Lean 4 Acceleration

- **Sticky disks with `main`/`master` fallback (Verity Labs pattern):** On `lean.ci` (`boost-jit-*` / `lean-*`) runners, mount persistent NVMe sticky disks for `.lake/packages`, `.lake/build`, `turbo-lean` CAS, and `ccache`, with PRs falling back to `ref-main` / `ref-master` so cold PRs start warm without tar/zstd download overhead.
- **Scale concurrency to the runner VM:** On `boost-jit-*` runners, scale `LEAN_NUM_THREADS`, `ORB_TURBO_LEAN_JOBS`, `RAYON_NUM_THREADS`, and `TURBO_LEAN_MAX_MEMORY_MB` to `nproc` and `MemTotal`, while keeping hosted runners bounded.
- **Cut setup waste:** Set `TURBO_LEAN_TELEMETRY=off` and `LEAN_NATIVE_TELEMETRY=off` in CI, guard `apt-get` installs with `dpkg -s` / `command -v`, and bump `CCACHE_MAXSIZE` (e.g. `2G`) so C shims and extracted kernels never evict across builds.

## 5. Aggressive Concurrency & Schedule Isolation

Every workflow should cancel superseded runs on **both** PRs and `main`/`master` pushes, while isolating scheduled cron runs and release tags so they never collide with or cancel each other:

```yaml
concurrency:
  group: ${{ github.workflow }}-${{ github.event_name == 'schedule' && format('schedule-{0}', github.ref) || (github.event.pull_request.number || github.ref) }}
  cancel-in-progress: ${{ github.event_name != 'schedule' && !startsWith(github.ref, 'refs/tags/') }}
```

## 6. Sharded Parallelism & Dynamic Runner Routing

- Shard slow test suites (Playwright browser tests, `audit-spec` checks, Lean test suites) to target ~2–3 minutes per shard.
- Route fan-out jobs across runner pools by live free capacity (`runner_route: auto` in Verity) so PR bursts never stall behind a single saturated pool.

## 7. Measure Before & After

- Record p50/p95 wall-clock durations per workflow and job before and after every CI change.
- Any blocking job that drifts above 10 minutes is a candidate for domain splitting, sharding, sticky-disk caching, or demotion to Tier 2.

## Orb review checklist for shared behavior

Apply these criteria when changing CI for [shared decisions](../shared-behavior.md).
They describe the intended checks. Verify enforcement in the live repository.

- **Selection.** Follow reverse dependencies on both sides of a change, including
  renames, generated ABI, compiler pins, fixtures and JNI consumers. Skip runtime
  work for proof edits only when no runtime target imports those modules.
  Exercise unknown inputs and missing graphs. Widen selection on uncertainty.
- **Scheduling.** Run independent jobs concurrently. Share common compilation
  per compatible target. Start consumers when their own artifacts are ready.
  Balance shards by duration and measure queue plus execution p50 and p95.
- **Reuse.** Include transitive inputs, tools, flags, ABI and target in object
  keys. Isolate untrusted writers. Rebuild on corruption. A reusable result
  also needs trusted evidence for the tests, environment and artifact digests.
- **Merge.** Compare required jobs and shards with successful results for the
  current candidate. Fail closed on missing, stale, skipped or cancelled
  required work. Include affected proofs, focused replay and binding checks.
- **Advisory.** Keep broad device, performance and mutation sweeps outside
  the required dependency graph. Assign failures for triage. Run full and
  clean audits separately. Disable any shortcut shown to miss a dependency.
- **Release.** Verify the tested artifacts on affected targets, including real
  JNI execution for Android changes. Check upgrade, canary health and rollback
  before wider rollout. Hold promotion for relevant unresolved failures.

### Reducer mutation audit

Every Wednesday at 05:29 UTC the advisory Reducer mutation audit recompiles
the original Lean modules and then changes one decision at a time in a
temporary directory. Recovery and draft replacement exercise exported
kernel functions. Unkeyed echoes and lineage ceilings exercise executable
models. Neither check establishes client wiring through the native ABI. A compiler failure, timeout or unrelated broken proof
does not count as detecting the regression. Each designated witness must
evaluate to false. Run locally with the pinned Lean on PATH using
`python3 scripts/audit_reducer_mutations.py`.

The Orb CI maintainer triages failed scheduled audits. Record the run, SHA
and witness, rerun on the last passing revision and identify the first bad
change. Route a surviving mutation to the reducer owner and pause rollout of
the affected behavior until the required proof or test catches it. Refresh
a moved mutation site only after checking that it still changes the same
decision. The ordinary required proof checks continue to run on affected PRs.
