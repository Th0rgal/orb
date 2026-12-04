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
