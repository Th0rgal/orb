# CI latency: where the time goes

Measured from the GitHub API over 759 workflow runs (3,500 jobs) created
29 Nov – 1 Dec 2026, plus the logs of 54 successful `CI / Test` jobs.
Re-run the measurement with the `gh api .../actions/runs` and
`.../runs/<id>/jobs` endpoints; `started_at - created_at` is queue time.

## Findings

| Where | Measured | Cause |
| --- | --- | --- |
| Short gates on lean.ci (`Plan` ×2, `Format & Hygiene`, `Capability Matrix`, `Orb build`, `Orb unit`) | 1,063 jobs ran 648 min in total and **queued 1,324 min**. CI `Plan`: p50 0.2, p90 5.8, p99 74, max **104 min** | lean.ci did not start VMs: 30 Nov 22:40–23:10 it ran **0 jobs** while 11 waited, and lean jobs also waited at 0 vCPU in use (178 sampled minutes). Every job waits for `Plan`, so its queue is added to every run |
| Same jobs on hosted runners | 2,380 hosted Linux jobs: queue p50 0.05, p99 0.08, max 0.4 min | The repository is public: hosted runners are free and never queued in the window |
| `CI / Test` (lean-8vcpu) queue | PR p90 8.8 min, push p90 31 min, max 67 min | Same lean.ci provisioning stalls |
| `CI / Test` run time | PR p50 24, push p50 22 min | Build step p50 21.6 min, tests ~1 min |
| …elaboration (turbo-lean native) | p50 438 s | — |
| …C compile + link (Lake `link_exe`) | p50 **627 s**, up to 1,202 s | ccache misses compiled through 2 locks picked by **PID parity**, so two misses often queued on one lock while the other was idle. Even 4–5 misses cost 360–460 s: one `-O3` compile of a giant module (`OrbCore/Control.lean` is 710 KB) is the long pole |
| Lean cache save (post step) | p50 1.1 min, max **16 min**; master 1 Dec: 7.4 GB archive (restored 3.3 GB), 9.7 min of `FinalizeCacheEntryUpload` timeouts | Unlinked CAS blobs accumulate in the archive; `Harness Contract` and `Docker` `need` Test, so they wait for this post step |
| Master push runs | 31 of 87 cancelled | Not `cancel-in-progress`: a third push to `master` replaces the pending one in the concurrency group. Intermediate master commits never get a CI release |
| `orb-deploy` CI release | 0 of 6 deploys on 30 Nov – 1 Dec found one. Releases landed 30, 42, 113 and 163 min after merge (two never: cancelled or docs-only). A warm local build + self-test on agent-core took 9–13 min | Deploys start seconds after the merge, before master's Test has even been scheduled; the merged tree differs from the PR's tested merge ref whenever master moved after the PR's run |

## What changed (PR "ci: stop queueing short gates on lean.ci…")

- `Plan` (CI and Kernel ABI), `Format & Hygiene`, `Capability Matrix`,
  `Orb build` and `Orb unit` run on hosted runners. lean.ci keeps the jobs that
  need its cores or Ubuntu 26.04 binaries: `Test`, `kernel-abi`,
  `Policy Lint`, `Harness Contract Tests`. The planner test asserts the split.
- The clang miss pool takes the first free slot and is sized from the VM's
  memory: one slot per 3 GiB, at least 2 (what ran before), at most `nproc`
  (`ORB_CC_SLOTS` overrides). lean.ci's 4-vCPU VMs report 5 GiB and keep 2;
  larger or burst VMs get more.
- `CI / Test` runs `turbo-lean gc --max-reclaimable-bytes 1GiB` before the
  cache save and prints the sizes of the CAS and `.lake` trees.

## Not changed, with reasons

- **Deploys do not wait for CI.** A bounded wait would have made every
  observed deploy slower (30–163 min against 9–13 min for the local build).
  The release path pays off when the PR's artifact already matches the merged
  tree: merge PRs that are up to date with master (or through
  `scripts/batch_merge.py`), so the squash tree equals the tested merge-ref tree
  and `orb-deploy` installs the PR's binaries at once.
- **Test is not split into parallel jobs.** Tests take ~1 min of the job;
  every shard would have to rebuild or download the same binaries.
- **Master runs still cancel superseded pending runs.** Testing every master
  commit would add ~15 Test runs a day to the pool that is already the
  bottleneck. Deploy the newest master, whose run is not cancelled.

## Outside the repository

- **lean.ci provisioning** is the dominant queue: jobs waited with idle
  capacity (0 vCPU in use) for 178 sampled minutes and the pool ran nothing for
  30 min on 30 Nov. Alert on a lean job queued > 5 min, and have the controller
  fall back or page instead of holding jobs. With the gates hosted, lean.ci
  serves 4 jobs per CI run instead of 9.
- **Split `OrbCore/Control.lean`** (710 KB of Lean, the largest `-O3` C file):
  any change that reaches it recompiles that C file for ~5 min, serially.

## Setup phases and the cas.lean.ci consumer build (9 Dec 2026)

Every job that uses `setup-turbo-lean` now times its phases and writes them
to its step summary and, one JSON line per phase (job, run, phase, seconds,
bytes, cache hit/partial/miss), to the `ci-phase-timing-<job>` artifact.
The Test job adds the cache-client install, the cas.lean.ci pull and the
build, and a consumer-build table: per package and the binaries it
produces, how many compile actions came from the turbo-lean CAS, from a
restored `.lake` tree, and were rebuilt. `scripts/ci_phase_timing.py
from-log <job log> --jobs-json <job json>` computes the same rows from a
downloaded log, from the runner's per-step `duration_ms` markers.

Measured over the 15 successful lean.ci `Test` jobs of 7–9 Dec 2026
(`lean-8vcpu-ubuntu-2604`):

| Phase | p50 s | min–max s | What it is |
| --- | ---: | ---: | --- |
| `lean-toolchain` | 10 | 8–16 | download and unpack Lean 4.36.0 (fresh VM every job) |
| `turbo-lean-restore` + `-build` | 0.2 | 0.1–169 | cargo build of turbo-lean when the binary cache misses (2 of 15) |
| `ccache-install` | **162** | 3–253 | `apt-get install ccache clang`: the image lacks clang on most VMs |
| `ccache-restore`, `lean-cas-restore` | 0.3, 4 | ≤ 12 | 3 MB and ~325 MB archives |
| `cache-client-install` | 165–275 | | builds the cache client on a cache miss (saved on master only) |
| `cas-pull` | 1 | | 404: master has never published an index |
| `build` | 887 | 107–2,419 | 12 native binaries plus self-tests |

Consumer build, every one of those jobs: `lean`, `LeanMesh`, `OrbNetLeaf`
and `OrbClient` build through turbo-lean (40 of 46 modules cached).
`OrbBin`, `OrbNode`, `OrbCore` and `OrbLocald` – 11 of the 12 binaries –
**fall back to raw Lake on every run**, so no CAS can serve them: 571 of
1,264 Lake jobs rebuilt on a PR that touches Lean, the rest replayed from
the restored `.lake` trees. The cause is the first refusal: OrbNetLeaf's
turbo-lean run (targets `LeanSys`, `OrbNetLeaf`) leaves `OrbNetLeaf.Spec`
/ `OrbNetLeaf.HpackQpack` unbuilt, so OrbBin's turbo-lean refuses the
"outside this project" dependency, falls back to Lake, and each downstream
package refuses OrbBin the same way. The same cause made the master-only
`cache scope --project-dir lean/OrbCore` export (#2522) fail every Test run
("Cannot resolve cache scope for OrbCore"), so master never published an
index and every PR pull got a 404 until #2527 switched the export to the
`Orb`, `LeanMesh` and `OrbClient` cones. PRs now pull into an empty
`TURBO_LEAN_HOME`, so the consumer table's `Cached (CAS)` column counts
exactly what cas.lean.ci served.

### Consumer build against the first published index (9 Dec, 21:13 UTC)

Master `6caeb85d8` published the first index at 20:46 UTC: 35 modules, 105
blobs, 43.6 MB uploaded, with a fresh read-back. The Test job of PR #2548
(run 48405874956, `boost-jit`, empty `TURBO_LEAN_HOME`) then pulled 35
modules and 105 blobs (155 MiB unpacked) in 4.2 s:

| Package | Binaries | Engine | Actions | From cas.lean.ci | Local `.lake` | Rebuilt |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| lean | — | turbo-lean | 29 | **29** | 0 | 0 |
| LeanMesh | — | turbo-lean | 2 | **2** | 0 | 0 |
| OrbNetLeaf | — | turbo-lean | 11 | 5 | 0 | 6 |
| OrbBin | 9 companion binaries | Lake fallback | 202 | 0 | 178 | 24 |
| OrbNode | `sandboxed-node` | Lake fallback | 195 | 0 | 193 | 2 |
| OrbCore | `orb-core` | Lake fallback | 697 | 0 | 693 | 4 |
| OrbLocald | `orb-locald` | Lake fallback | 192 | 0 | 190 | 2 |
| OrbClient | — | turbo-lean | 4 | **4** | 0 | 0 |

cas.lean.ci served everything it holds: the `Orb`, `LeanMesh` and
`OrbClient` cones, 35 of 35 modules, and 5 OrbNetLeaf modules through them.
It serves none of the compile work behind the shipped binaries, because
those packages still fall back to Lake (lever 1). The build took 172 s
because the restored `.lake` trees replayed 1,254 Lake jobs.

### Cache entries do not survive a change of lean.ci image

lean.ci currently runs two images: one with the workspace at
`/home/user/actions-runner/_work` and `HOME=/home/user`, and one at
`/opt/actions-runner/_work` with `HOME=/home/runner`. `actions/cache` stores
`~/.cache/...` as a path relative to the workspace. An entry saved on one
image fails to unpack on the other ("Cannot mkdir:
../../../../.cache/turbo-lean"), and actions/cache reports it as not found.
The `.lake` trees inside the workspace still unpack, but the turbo-lean
binary, the ccache directory and the turbo-lean CAS do not. That is why PR
jobs rebuilt turbo-lean (160–210 s) and missed ccache after the new image
appeared on 9 Dec. Pin one layout per label in lean.ci, or keep these
caches under the workspace (`$GITHUB_WORKSPACE/.cache`) so their paths stay
relative to it.

`setup-turbo-lean` now keeps the turbo-lean binary, ccache and the turbo-lean
CAS under `$RUNNER_TEMP/orb-ci-cache`, which is `../../_temp` from the
workspace on every image (PR #2557).

### Why downstream packages refused their dependencies (10 Dec 2026)

Reproduced on spark with the pinned turbo-lean. OrbBin, OrbNode, OrbCore and
OrbLocald read their path dependencies read-only, and turbo-lean reuses a
dependency module only when it can verify it from disk. Five things stopped
it, in the order a build met them:

1. A package-level `moreLinkArgs` marks every module of the package
   link-unsupported, and the warm-adoption probe rejects those. OrbNetLeaf,
   OrbBin and OrbNode now set it per executable, as OrbCore already did.
2. turbo-lean a49cea4 treated every `@[extern]` module of a path dependency
   as an elaboration host effect. 539bdff honors the `[ffi]` allowlist there
   (turbo-lean #663) and keeps extern_lib archive bytes, which depend on the
   host C compiler, out of non-precompiled module keys (#708).
3. `include_str` of a file outside the package (OrbBin embedded
   `harness/compaction`) can never be verified from another package. The
   files now live in `lean/OrbBin/harness/compaction` and are Lake inputs the
   library `needs`, with `native_job_file.py`.
4. `initialize` in a module that also does I/O is an elaboration host effect,
   and taints every importer. Core imported `OrbNode.AutoUpdate` and
   `OrbNode.FileBrowser` only for pure helpers; those moved to
   `OrbNode.ReleaseArtifact` and the login lock to `OrbNode.Server`.
   `OrbNode.SelfTest` still imported `OrbBin.PrivdMain` and
   `OrbBin.MacTetherNetwork`, which had `initialize`, so the OrbNode package
   kept falling back to Lake (PR #2557: "its module `OrbBin.MacTetherNetwork`
   is stale or unbuilt").
5. `turbo-lean export --cone` expanded the DAG untrusted and rejected packages
   with custom C targets ("Untrusted verification rejects dynamic Lake
   recipes"), so master exported only the Orb, LeanMesh and OrbClient cones.

### OrbNode through turbo-lean, every cone exported (10 Dec 2026)

turbo-lean `19b3f3c` (pinned in `lean/turbo-lean-revision`, and the
`stage-cache-cones` action pin in `ci.yml`) fixes both remaining causes:

- #717 and #719 honor `[host_effects] trust_pure_elab` for path-dependency
  modules on the cached-analysis path too. The attestation only admits: a
  listed module is still refused if its source reads host state, uses
  `unsafe*IO`, `@[extern]` or an unallowlisted `@[implemented_by]`.
- #718 lets `export --cone` export a package whose C targets and
  `extern_lib`s the trusted producer built, since their outputs are already
  bound into every module key.

Orb's side: the three `initialize` declarations of `orb-privd`
(`privdSystemdExpandEnvCache`, `desktopLeaseLock`, and `networkLock` from
`MacTetherNetwork`) moved, unchanged and in their original namespaces, to
`OrbBin.PrivdState`, which reads no host state. `lean/turbo-lean.toml` lists
exactly that module under `trust_pure_elab` (generated by
`scripts/gen_turbo_lean_ffi.py`). `PrivdMain` and `MacTetherNetwork` keep
their I/O but no longer contain `initialize`, so they stop tainting
`OrbNode.SelfTest`.

The master-only export now also stages the OrbNetLeaf, OrbBin, OrbNode,
OrbCore and OrbLocald cones, each with its library and the executables CI
builds.

Expected effect: no package falls back to Lake, so the consumer table shows
turbo-lean for all eight packages, and a PR that touches no Lean can take
every module of the 12 binaries from cas.lean.ci: 5 of 528 actions came
from it on PR #2557, 35 on PR #2548. Measured numbers follow below once master has
published.

PR #2568's own Test job confirmed the build side: every package, OrbNode
included (31 actions), built through turbo-lean, and the export staged 274
trusted module actions across 28 target cones.

### Every tested master commit publishes (10 Dec 2026)

After #2568, master's runs for `36c4680f1` and `f1fe89470` passed Test but
published nothing: the publish job skipped itself ("A newer master commit
will publish the module index") whenever master had moved on by the time it
ran, and on a busy master that is almost always. PRs then pull an index that
lacks the new cones.

The publish job now always pushes the tested commit's cones. That is safe:
modules are content-addressed, `latest.json` holds one entry per tree, and
`cache pull` takes the entry of the nearest first-parent ancestor of the PR's
merge commit (within 30 commits; the Test checkout has full history), falling
back only when none is published. The index keeps 20 entries (`--keep 20`,
the client's maximum; the default 5 is too few for a busy master). Publish
jobs share one concurrency group, so a burst of merges publishes the newest
pending commit and skips the ones in between.

On 13 Dec, run 49136311968 published tree `be99622064c4` and reported no
matching ancestor 65 ms later. The same public index subsequently listed
the exact tree. It allows 15 seconds of freshness plus 60 seconds of stale
responses during revalidation. The publisher now polls that URL up to five
times with 95 seconds of total backoff and an eight-second limit per request.
The index only controls timing. The clean, untrusted readback still runs once
and must download verified CAS blobs for the checked-out tree.

### Consumer build against the full index (10 Dec 2026, 19:03 UTC)

Master `16707aa5c` published 274 modules (472 blobs, 307 new, 38.9 MB).
Throwaway PR #2586 (a comment in a test script, no Lean input changed)
pulled the entry of its base's parent `16707aa5c` (`ancestor_distance` 1):
274 modules, 354 MiB, in 5.0 s, into an empty `TURBO_LEAN_HOME`:

| Package | Engine | Actions | From cas.lean.ci | Rebuilt |
| --- | --- | ---: | ---: | ---: |
| lean | turbo-lean | 29 | 29 | 0 |
| LeanMesh | turbo-lean | 2 | 2 | 0 |
| OrbNetLeaf | turbo-lean | 26 | 4 | 22 |
| OrbBin | turbo-lean | 59 | 26 | 33 |
| OrbNode | turbo-lean | 59 | 45 | 14 |
| OrbCore | turbo-lean | 226 | 107 | 119 |
| OrbLocald | turbo-lean | 57 | 53 | 4 |
| OrbClient | turbo-lean | 4 | 4 | 0 |
| **all** | | **462** | **270** | **192** |

That is 270 served, up from 5 on PR #2557 and 35 on PR #2548, and no package
fell back to Lake. The first attempt of the same job had OrbBin fall back
anyway: the runner ran out of memory spawning `clang` (ENOMEM) in the native
compile step, a runner limit rather than a cache refusal. The build phase still
took 1,238 s (Test job 23 min 22 s, against 24 min 33 s on #2557) because
192 actions rebuild and ccache was cold. Open question: why 192 modules of an
unchanged tree miss the index the producer just published (OrbNetLeaf 22 of
26, OrbCore 119 of 226). Compare the consumer's module keys with `scope.json`
from master's export to find which input differs.

### Why an unchanged tree still rebuilt (10 Dec 2026)

No key input differs between producer and consumer. The 192 rebuilt modules
are exactly turbo-lean's `tainted` count in each package (OrbNode 14, OrbCore
119, …): root-package modules turbo-lean never caches, plus every module of
the same package that imports one. There are two kinds of taint source:

1. `@[extern]` modules (OrbNetLeaf.Crypto/Pty/TlsHttp, OrbBin.PosixExt/Sqlite,
   OrbNode.Posix, OrbCore.Store/ConformanceRunner). turbo-lean caches them only
   when the project binds the shim sources: `[ffi] cache_sources = ["c/**"]`
   (#2591). That clears OrbNetLeaf and OrbBin completely.
2. A root module whose file has both `initialize` and a host read (the
   whole-file rule for root packages): OrbCore.Control, GoogleAiPlanAccounts,
   ManagedProviderColab, ManagedProviderLeanci, NodeRelease,
   ProviderUsageAndLogin; OrbNode.AutoUpdate, Runner, Server; OrbLocald.Rpc. A
   static model of the rule (it reproduces the observed counts) leaves OrbCore
   at 103 of 149 tainted modules after (1), OrbNode at 9 and OrbLocald at 4. The
   cure is the `OrbBin.PrivdState` pattern: move each `initialize` into a module
   with no host reads. `ManagedProviderLeanci` reads
   `SANDBOXED_MANAGED_LEANCI_CENTS_PER_VCPU_HOUR` *in* its `initialize`, and the
   pure `registry` depends on that value, so it alone keeps 101 OrbCore modules
   tainted until the rate becomes a runtime value.

   Fixed (#2593 for OrbNode, then OrbCore and OrbLocald): each package's
   `initialize` declarations moved, unchanged and in their namespaces, into a
   `ProcessState` module (`OrbLocald.RpcState`, with the types it needs in
   `OrbLocald.RpcBase`). The lean.ci rate is now read from the environment on
   first use and cached (`leanciMilliCentsPerVcpuHour : IO UInt64`); every path
   that quotes, charges, caps or shows a lean.ci price passes it, and pure
   helpers default to 0.835 cents, the value when the variable is unset. orb-locald's
   import-time settle hook is installed at startup by `installReattachedSettleHook`,
   which the self-test checks. The static model now finds no tainted module in
   any package.

The LeanSys library was also missing from the exported cones (OrbNetLeaf's
build compiles all of it), so 16 LeanSys modules rebuilt; #2591 exports it.

Module compilation was not the larger cost, though. Lake's `link_exe` step
(compiling each module's `.c` to an object, then linking) took 667 s of the
1,238 s build on PR #2586: OrbCore 467 s, OrbNode 118 s, OrbLocald 54 s,
OrbBin 27 s. It recompiles cached modules' C too, so only ccache saves it. The
PR's ccache missed 325 of 331 compiles, because the Test job's ccache was gone:

- The Actions cache is at its 10 GB limit and evicts the least recently used
  entries. Each master push saved another ~850 MB `.lake` tree for
  `orb-desktop-shell` (six copies, 4.85 GB) and never removed the old ones, so
  the Test job's ccache, saved at the end of each master run, was evicted
  within the hour. The PR restored `kernel-abi`'s 6.8 MiB ccache instead.
- The pull-request `.lake` restore key put the job after the source hash, the
  reverse of master's save key, so its fallback restored whichever job saved
  last (`kernel-abi`), never the Test job's tree.

`cache-prune.yml` now keeps only the newest master entry of each
`lean-build-…-<job>` and `orb-cc-v2-…-<job>` family after every master build
(no checkout; pull request code never gets `actions: write`), and the PR
restore key uses master's layout.

An exact-tree receipt can skip Test after a merge. The scheduled warm
audit and warm manual audits of master therefore also save Test's ccache
on success. PRs only restore it. Cold audits neither restore nor publish
project caches. This exception is limited to ccache, which checks compiler
content, flags and preprocessed input. It does not publish `.lake` trees or
change what builds, links or runs. Check `ccache-restore` in the timing
artifact and the delegated compilation list in `native.jsonl` on a later
PR. A partial-key restore by itself does not demonstrate a compiler hit.

When Test did not run, Harness Contract Tests still builds Core and runs
all contracts. On read-only restores it tries its own compiler objects, then
Test's, then any matching job. A newer parity or desktop cache can otherwise
displace the Core objects. A miss still compiles locally.

The clang out-of-memory fallback (ENOMEM spawning `clang` in OrbBin's native
step) happened once in seven Test runs, so clang concurrency stays as it is.

Remaining levers:

1. Bake `ccache` and `clang` into the lean.ci image. `ccache-install` takes
   3–6 s on lean.ci today (apt is fast); it installs only what is missing.
2. Split `OrbCore/Control.lean` if compile time still dominates once
   OrbCore builds through turbo-lean.

## Jobs lean.ci never picks up

CI run 46548967300 (PR #2378, 1 Dec): `Test` (`lean-8vcpu`) was queued at
00:55:13 and never got a runner in 9 h. Its `Plan`, `Format & Hygiene`,
`Capability Matrix` and `Policy Lint` got `boost-jit-*` runners within 3 min,
and master's 8vcpu `Test`, queued at 01:21:53, got one in 19 s, so no other
job took this job's runner: lean.ci never dispatched it.

The provisioner is lean.ci's controller (`lfglabs-dev/lean.ci`,
`crates/leanci-ctrl`, `api.lean.ci`): the GitHub App's `workflow_job` webhook
creates a job and an engine boots a JIT runner for it. Its reconciler
(`reconcile_workspace_queued_jobs`, every `reconcile_interval_secs`) only
re-dispatches jobs it already holds in `queued` state, and its GitHub sync
reads the newest 10 `queued` and 10 `in_progress` runs. A job can stay queued
on GitHub forever when:

- the webhook was refused or lost and the run was never among those 10 runs
  while the sync ran;
- the stored job is past `MAX_STRANDED_GITHUB_REQUEUE_ATTEMPTS = 3`
  (`requeue_stranded_github_job` gives up);
- the stored job counts as dispatched (`is_job_dispatched`) or `provisioning`
  without the engine ever booting it, which only `recover_lost_attempts` would
  clear.

Which of these happened needs the controller's log for GitHub job
142307589900 (`journalctl -u leanci-ctrl` on the controller host).

In this repository, `.github/workflows/lean-runner-watchdog.yml` (hosted,
every 10 min) cancels and re-runs a run whose `lean-*` job has been queued
with no runner for 30 min, when nothing else in the run is running and the
run is below attempt 3; at the cap it reports and fails, which shows up as a
red check. A re-run gives the job a new GitHub job id and a fresh webhook.
In lean.ci itself: page through all active runs in the sync, keep
re-dispatching while GitHub still reports the job queued and unclaimed (no
attempt cap), and alert on a job queued > 15 min.

### Android candidate verification

For a selected Android PR, the debug job runs unit tests and uploads the APK.
An independent runner builds the unsigned release with R8 and resource
shrinking. CI OK requires the checked-out Git SHA from both jobs. Missing,
skipped or stale release evidence is a failure even if the reusable workflow
reports success. The separate lint job follows the same selection and uploads
the `android-lint` artifact. It remains advisory until the lint baseline is
clean. The signed release workflow is unchanged.

Compare the interval from workflow creation through CI OK and the sum of
runner minutes across all three jobs. Separate runners duplicate checkout,
Gradle setup and some compilation. Compare like-for-like changes and report
queue time, sample counts and cache state before claiming a speedup.

### Native package and test timing

The Test job sets `ORB_NATIVE_TIMINGS=1` for the combined build. Its existing
phase artifact now includes `package-*` rows for each completed package
invocation and `suite-*` rows for individual test programs. The aggregate
`build` interval includes these measurements, staging and other overhead.
Do not sum parent and child rows. A failed operation has no completed duration.
Package times include dependency preparation, compilation and linking.

## PR runner reliability for Policy Lint and Kernel ABI

On 14 December a sample of 100 recent CI runs plus 20 manual runs
(deduplicated, first attempts only, cancelled and skipped jobs excluded)
showed 7/56 Policy Lint and 4/46 Kernel ABI failures on the 4c/8g pool.
GitHub reported lost runner communication on all eleven jobs after 600–601s.
One runner lost [Policy Lint](https://github.com/Th0rgal/orb/actions/runs/49184869049/job/151306180696)
and [Kernel ABI](https://github.com/Th0rgal/orb/actions/runs/49187063467/job/151313528555)
on different PRs.

Hosted jobs had zero failures in 17 and 7 observations respectively.
Successful median times from creation to completion were 291s vs 285s for
Policy Lint and 368s vs 292.5s for Kernel ABI (hosted vs self-hosted).
These are small, unmatched samples. Expect a possible slowdown for successful
runs. Route PRs for both jobs to Ubuntu 24.04 and retain default-branch and
manual runner controls. Keep the tests, cache checks and aggregate unchanged.
Reconsider after the pool recovers using failure rate and time to green
including retries.
