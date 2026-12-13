# Build Lean once per change

Before this, one Orb change compiled its Lean binaries three times: the agent
built and tested on spark or uruk, CI's Test job built and tested again, and
`orb-deploy` on agent-core built and tested a third time before promoting prod.
A change to `Control.lean` or `RemoteDispatch.lean` cost each of them 15–25
minutes; on 30 Nov the deploy of `f4b5c46` spent 17 min building on agent-core
after CI had already built and tested the same tree.

Now CI is the only place that compiles a change.

## CI publishes what it tested

The Test job (`.github/workflows/ci.yml`) builds every native binary and runs
every Lean self-test suite. As its last steps, after every test step passed, it
runs `scripts/orb_release.py`:

| Artifact | Contents | Kept |
| --- | --- | --- |
| `orb-release-x86_64-<tree>` | `release.tar` (`orb-core`, `orb-core-test`, `orb-spec-runner`, `sandboxed-node`, `orb-node-test`, `sandboxed-mcp`, `orb-privd`) and `manifest.json` with each binary's SHA-256, the tree, commit and run | 14 days |
| `lean-cas-<tree>` | the runner's turbo-lean CAS, portable artifacts only (`.olean`, `.ilean`, `.c`), with toolchain and turbo-lean revision | 7 days |

`<tree>` is the Git tree hash, not the commit: a squash merge onto an unchanged
master has exactly the tree its PR's merge ref was tested with, so the PR's
artifact serves the master commit (whose push then skips the Test job by the
verified-tree receipt). Only pushes and PRs from this repository's own branches
publish; fork PRs never do, and `fetch` rejects artifacts from any other run.

The CI binaries need glibc 2.34 at most (the Lean toolchain links against its own
old sysroot), so binaries built on the 26.04 lean.ci runners run on agent-core's
Ubuntu 24.04.

Before creating the x86-64 archive, packaging runs GNU `readelf` on every
release binary. A required ISA above x86-64-v2 makes the loader refuse startup
on Ivy Bridge. Inspect the reported binary with `LC_ALL=C readelf -n BINARY`.
Rebuild it with a compatible compiler, sysroot and libraries if the
`x86 ISA needed` property includes v3 or v4. Do not strip the note.
An optional `x86 ISA used` property can describe runtime-dispatched code.
This check covers declared ISA levels only. Older CPU smoke tests still
need to execute the binaries and their dependencies.

## orb-deploy installs them

`orb-deploy <sha>` checks out the commit, computes its tree and runs
`orb_release.py fetch`:

1. finds the newest unexpired `orb-release-x86_64-<tree>` uploaded by a
   `.github/workflows/ci.yml` run whose head repository is this repository;
2. downloads it with the development-identity GitHub token, which is sent only to
   `api.github.com` and not to the blob storage the download redirects to;
3. checks the manifest's tree and arch, the tar's SHA-256 and every binary's
   SHA-256, and unpacks into root-only `/var/lib/orb-deploy/releases/<tree>`;
4. checks each binary resolves its libraries on this host and `orb-core --version` runs.

Then it continues unchanged: dev, health check on the exact SHA, prod with a
backup and automatic rollback. CI ran every suite against these exact files, so
the host self-test is skipped (`ORB_DEPLOY_SELFTEST=1` runs it anyway).

With no release for the tree (CI still running, a docs-only push that skipped
the Test job, no token) it falls back to the previous path: it builds with
`build_orb_bins.sh` in its persistent, already-warm tree and runs
`orb-core-test` and `orb-node-test`. `ORB_DEPLOY_BUILD=1` forces this path. It
does not import a `lean-cas` pack: on 30 Nov that import took 11 min on
agent-core for no measured gain over the warm tree.

## Shared Lean cache

`python3 scripts/orb_release.py cache-pull [--rev REV]` walks first-parent
history from `REV` (default `HEAD`, up to 30 commits), picks the nearest commit
whose tree has a `lean-cas` pack built with the same Lean toolchain and
turbo-lean revision, verifies its SHA-256 and imports it into the local
turbo-lean CAS (`$TURBO_LEAN_HOME` or `~/.cache/turbo-lean`). The pack holds
only architecture-independent artifacts, so it serves agent-core (x86_64) and
spark (aarch64) alike; native objects are still compiled locally. Run it before
a local build on a new checkout. Whether it saves time is not yet measured.
The Test job also reads from Orb's public module cache at `https://cas.lean.ci`.
Use the cache-client revision pinned in `.github/workflows/ci.yml`, the `lean/` Orb kernel package,
and the `master` index when pulling it locally. The compiler stays pinned separately
in `lean/turbo-lean-revision` for the Nix toolchain that bundles LeanNative.

```bash
turbo-lean --json cache pull --url https://cas.lean.ci --repo Th0rgal/orb \
  --branch master --project-dir lean
```

A successful master Test job exports the portable records reachable from `Orb`,
`LeanMesh`, and `OrbClient` (including its self-test) with the verifier that
built them. `OrbNetLeaf` has dynamic Lake recipes that the scoped exporter rejects. The producer
checks that the package cones belong to the same checkout and toolchain. Other
executables retain their existing cache paths.
A separate job publishes those records with GitHub OIDC and checks a fresh
download against the tested tree. Pull requests can read the master namespace
without credentials. Each PR imports into its own temporary module store in
the same local trust domain used by the Orb build. The cold-project benchmark skips this cache. Native objects and
deployable binaries still follow their existing paths.

## When to build locally

Only to debug a compile error or iterate on a failing test. Otherwise push and
let CI build; see AGENTS.md.
