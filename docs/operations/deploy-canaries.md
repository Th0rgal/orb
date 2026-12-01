# Deploy canaries

`orb-deploy` promotes prod only after `scripts/ops/orb-deploy-canary` passes on dev. The canary
exists because five bugs on 30 Nov 2026 passed CI and were found by using the app: a launch right
after a Core restart, VPN refusals for local harnesses, ghost missions from retried launches, a
503 that Pi did not recover from, and a Mythos request routed without a marked account.

## What it checks

1. **Restart, then launch at once.** Restarts `sandboxed-sh-dev` and launches the first mission
   the moment `/api/health` answers, on the exact build being deployed.
2. **Harness × placement.** One mission per harness (Claude Code, Codex, OpenCode, Pi,
   Antigravity) × placement (Core host; remote node `ORB_CANARY_NODE`, default `uruk`) on the
   fault upstream (`docs/specs/fault-upstream.md`). Each must reach a real first turn: an
   assistant message with the fault upstream's text. Antigravity runs on dev's own Google accounts,
   so it passes on a real reply or a refusal at launch that names an error code. A launched turn
   that fails is a failure. When every dev Antigravity account is banned, disabled or parked
   (`/api/model-routing/health`), the Antigravity cells are SKIPped with the reason, since a
   failed turn would say nothing about Orb.
3. **503 recovery.** A Pi mission on `fault-503x1` must answer after its first call got 503
   (typed errors: `docs/specs/typed-errors.md`).
4. **Proxy probes.** A cut stream reaches the client with `[orb:stream_incomplete]`; a late 429
   is a 429; a stalled first byte still answers; a 503 is a 503.
5. **Mythos.** `claude-mythos-*` with no CVP-marked account is `403 no_cyber_access_account`
   (dev must have no marked account).
6. **No ghost missions.** Every create is retried with the same `idempotency_key` and must
   coalesce; the only canary-titled missions are the ones the canary created.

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

`ORB_DEPLOY_CANARY=warn orb-deploy …` promotes despite a failure; `=skip` does not run them. Use
either only with a reason in the deploy note.
