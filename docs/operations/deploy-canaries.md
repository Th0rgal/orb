# Deploy canaries

`orb-deploy` promotes prod only after `scripts/ops/orb-deploy-canary` passes on dev. The canary
exists because five bugs on 30 Nov 2026 passed CI and were found by using the app: a launch right
after a Core restart, VPN refusals for local harnesses, ghost missions from retried launches, a
503 that Pi did not recover from, and a Mythos request routed without a marked account.

## What it checks

Every promotion uses the revision reported by production health as the baseline. The planner
compares that tree with the complete candidate tree, including deletions. The deployer restarts
dev once, checks the build SHA, and immediately runs the selected checks on dev.

- Every promotion launches Codex on Core and on an online remote node against the deterministic
  fault upstream. Each launch must return a real first turn and settle in `completed` or
  `awaiting_user`. The canary drains error and reply events in sequence. A native crash in
  an error event blocks promotion even after a reply or a later cleanup error.
  Repeating each create must confirm
  the original mission ID. The final mission inventory checks for duplicate launches.
- Client and documentation changes require only that smoke check. Pi-specific changes add Pi on
  both placements and its 503 recovery test. Antigravity-specific changes add live Google turns.
- Shared execution, proxy, access, deployment, and unrecognized paths select all four deterministic
  harnesses, the Pi recovery test, proxy stream/429/503 probes, and the Mythos access check.
  Changed runtime files that name Antigravity in either revision also select the live probe.
  An unavailable revision or diff selects every check.
- The nightly systemd timer checks Antigravity on both placements against dev without restarting
  Core. A confirmed Google quota error is reported as unverified, including the reset interval
  when supplied. Launch, authentication, routing, and other turn failures fail the check. A missing
  remote node fails coverage. Nightly checks share the deployment lock.

Install `deploy/systemd/orb-antigravity-canary.{service,timer}` into `/etc/systemd/system`, run
`systemctl daemon-reload` and `systemctl enable --now orb-antigravity-canary.timer`.
Preview a promotion from the release checkout with
`scripts/ops/orb-deploy-canary --deployed <prod-sha> --sha <candidate-sha> --plan`.

Not covered: the client/locald placement (needs a desktop `orb-locald`); list it under
"Not verified live" in the PR when a change touches it.

## Which remote node

The remote cells use `ORB_CANARY_NODE` when dev lists it online. Otherwise they use the online
node running Core's current node release (the manifest's `sandboxed-node` sha256), then one
reporting a build, then the most free slots. The report's `INFO remote node:` line names the node
and says why. A node is only useful if dev lists it under the id the node uses for itself:
leases carry that id. On 1 Dec, dev listed uruk as `old-agent`, so every dev lease was refused.

## Running

```bash
/var/tmp/orbcore-lean-build/scripts/ops/orb-deploy-canary --plan          # what it would run
/var/tmp/orbcore-lean-build/scripts/ops/orb-deploy-canary --no-restart     # against dev as it is
```

`devapi METHOD PATH [JSON]` (installed by `orb-deploy`) makes one admin call to dev Core,
authenticated the same way as the canary.

`orb-deploy` runs it with `--sha <deployed sha> --report`. The report (PASS/FAIL per check) goes
to the Orb monitor (`orb-monitor --report`: Paloma and the "Orb monitor" Inbox mission) whether it
passed or not. Canary missions are deleted after a pass and kept on dev after a failure, titled
`[canary <run>]`.

`ORB_DEPLOY_CANARY=warn orb-deploy …` promotes despite non-crash failures only (native crash exit 42 always blocks); `=skip` does not run them. Use
either only with a reason in the deploy note.
