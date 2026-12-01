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
  memory: one slot per 5 GiB after a 4 GiB reserve, between 1 and `nproc`
  (`ORB_CC_SLOTS` overrides). A 16 GiB 4-vCPU VM keeps 2 slots; a 32 GiB
  8-vCPU VM gets 5.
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
