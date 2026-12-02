# Google Antigravity

Core and Orb run Google's native `agy` CLI with backend ID
`antigravity`. It replaces the retired Gemini CLI harness and does not route
through an API-key proxy. Historical Gemini CLI session IDs cannot be resumed
with Antigravity. Install the official CLI from
https://antigravity.google/docs/cli/install/ on each machine.

## One Google sign-in

Connect **Google Antigravity** once in Providers. That login (stored by
CLIProxyAPI for model routing) is also the login of every native run: both use
the same Google OAuth client, so Core copies it into the native CLI file
`$HOME/.gemini/antigravity-cli/antigravity-oauth-token` before `agy` starts in
a Core workspace, and pushes it to a node over the node's authenticated
`PUT /managed-auth/antigravity` before model discovery, transfer, or dispatch.
The refresh token travels with it, so `agy` refreshes long runs itself. A token
the CLI already refreshed for the same login is kept; a different login
replaces it. With no Antigravity login connected, an existing `agy` sign-in on
the machine is left alone.

The Providers card shows the Google plan (`paidTier`, e.g. Google AI Ultra) and
one quota bar per model family from Cloud Code `retrieveUserQuota`, each with
its reported reset. Google sets the window length per plan (5 hours, weekly…);
it is read from the reset time, never hard-coded. Reading the quota costs no
request.

Run `agy models` to see the signed-in account's available model IDs. Orb's
local agent scan and Core's model endpoint use that command rather than a
hardcoded catalog. Select the exact account-supported model. An unavailable
model fails in the native CLI; it is never silently replaced. During validation
with CLI 1.2.16, Gemini 4 Argon was reported as `agy-demo`.

## Remote nodes

Install `agy` on the node's service PATH. No sign-in on the node is needed:
the Core's login lands in `<work root>/managed-auth/antigravity` (mode 0600),
or in `SANDBOXED_NODE_ANTIGRAVITY_HOME` when set. To keep a node on its own
`agy` sign-in instead, set `SANDBOXED_NODE_ANTIGRAVITY_LOCAL_ONLY=1`, run `agy`
interactively as the `sandboxed-node` service user, and configure:

```ini
SANDBOXED_NODE_ANTIGRAVITY_HOME=/var/lib/sandboxed-node/.gemini/antigravity-cli
```

This value names the native CLI profile directory, not the user's whole home.
On Linux, CLI 1.2.16 stores `antigravity-oauth-token` there with mode 0600.
The node advertises the managed profile only while that file is private and
readable. This is a local credential-presence check; expired/revoked credentials
still require native sign-in. Verify `agy models` as the service user after
provisioning.

Jobs retain their isolated HOME. The node binds only
`$HOME/.gemini/antigravity-cli` to the operator-configured profile. Existing
workspace symlinks or conflicting destinations are rejected. The profile holds
both native authentication and conversations; it must stay on the same node
for continuation. No credential value travels in a Core job payload or the
node job database.

A VPN-routed account runs only from its own node slot
(`accounts/<slot>`), so Core writes the login there
(`PUT /managed-auth/antigravity?slot=<slot>&default=false`) before every
dispatch and refuses to launch without it. Several dispatches for one mission
can overlap (a wake-up and the user's messages), so:

- the node handles the write outside its runtime lock, serializes writers on
  one lock, and answers an identical payload with `200 {"changed": false}`;
  every failure is JSON with a stable `error` code (`bad_request`,
  `managed_auth_local_only`, `write_failed`), and an exception in any route
  answers `500` and is logged instead of closing the connection unanswered;
- Core serializes the write per (node, slot), retries transport errors,
  timeouts, 408/409/423/425/429 and 5xx (3 tries, 0.4 s and 1.5 s apart), and
  logs each failed try as `[antigravity-login-sync] … (http_409)`, never the
  payload; the dispatch error names the reason, e.g.
  `antigravity_vpn_login_sync_failed:timeout`;
- a wake-up whose dispatch fails this way is re-armed quietly; the transcript
  shows the error only when the wake-up will not run again.

Upgrade both `sandboxed-node` and its `sandboxed-mcp` companion before enabling
this backend. Existing production deployment and draining rules apply.

## Local missions on Core accounts

A mission placed on the user's computer (`orb-locald`, placement `client`) can
run `agy` there on the Antigravity accounts Core holds ("Core accounts" in the
desktop composer, next to "Local login"). The Google login never leaves Core,
and Google never sees the computer or Core's own address: every Cloud Code
call goes out through the VPN exit of the chosen account, and only accounts
with a VPN route (`account_vpn_routes`) are used.

Core turns this on only with `ORB_LOCAL_ANTIGRAVITY_ENABLED=1` (and
`DEV_MODE=false`). It does not need the shared-workspace holder, the canary
setting or `ORB_NATIVE_SUBSCRIPTION_ENABLED`. Without it the grant endpoint
answers `403 local_antigravity_disabled` and the relay refuses local grants.

### One turn

1. `orb-locald` asks for a grant with the user's Core session:
   `POST /api/control/missions/:id/antigravity-grant` with `{"model": …}`.
   Core accepts only the caller's own mission whose placement is `client` and
   whose backend is `antigravity`.
2. Core chooses the account with `Orb.LaunchAdmission.antigravityClientRoute`
   (`chooseAccountDetailed`, the same rule as Core-host and node turns, checked by the
   launch admission matrix):
   among the enabled, VPN-routed Antigravity accounts the caller may use (an
   administrator: all; a member: those they added) and has not switched off,
   in priority order, the first that is not out of quota, parked or signed out
   and whose VPN exit `AccountVpnPool` can allocate now
   (`ProviderRuntimeHub.resolveTransport?`, the same allocation the relay then
   uses). Direct accounts are never chosen for a local mission.
3. Core answers `201` with the grant (`orb-agy-v1_…`, 24 hours), the account
   id, a display label (the account's email for its owner or an
   administrator, "Shared Antigravity account" otherwise) and the model group.
   Minting a grant revokes the mission's earlier local grants.
4. `orb-locald` starts `python3 -I -c <launcher> agy …`. The launcher is
   `antigravity_native_launch.py`, the one Core's native holder runs
   (`OrbBin.HarnessProxy.antigravityGrantSetup`). It writes a login whose only
   secret is a random nonce into a private home per mission
   (`<orb state>/core-accounts/agy-home/<mission>`, `0700`; conversations stay
   there across turns), starts a loopback relay, points `agy` at it with
   `CLOUD_CODE_URL`, and execs `agy` with `HOME` set to that home. On a desktop
   `agy` reads a Google login from the OS keyring (Secret Service over D-Bus) before
   that file, so it would use the computer's own account (the relay refuses it). The
   launcher therefore gives `agy` no session bus (`DBUS_SESSION_BUS_ADDRESS` and
   `XDG_RUNTIME_DIR` point inside the private home) and its own `XDG_CONFIG_HOME`.
   A relay refusal is a JSON error marked `orb_local_relay_refused`, which Orb reports
   as Orb's refusal, never as Google asking to verify the account. The relay
   forwards only `/v1internal:` calls bearing the nonce, to Core's
   `/api/native/antigravity` over HTTPS, with the grant.
5. Core (`handleNativeAntigravity`) checks the grant, the mission (still
   `client`, still Antigravity, same owner), the account (enabled, signed in,
   not switched off) and, on generation, that the model belongs to the
   granted model group. It attaches the account's Google access token and
   sends the call through `resolveTransport?`, which allocates the account's
   own VPN exit (`AccountVpnRoutes.resolve` → `AccountVpnPool.allocate`, one
   exit per account, never shared between two accounts of the category). If
   the account has no exit at that moment, the call is refused
   (`503 native_transport_unavailable` or `native_vpn_route_required`); it
   never falls back to Core's own address.

The desktop shows the account the latest turn ran on next to the model
(`coreAccount` in the mission's local binding).

### Rotation

Google's answers pass through Core, so Core parks the account there
(`RemoteDispatch.antigravityRelayParkSecs?`, recorded with the same
`cli_quota_429` marker that `settleAntigravityQuotaFailover` uses):

| Google's answer | Park |
|---|---|
| `429` naming the account quota or its reset | until the reset; one hour when unstated |
| `429` without either (a short rate limit `agy` retries) | none |
| Verification needed: `loadCodeAssist` with only ineligible tiers, or a refusal saying so | six hours, as in #2342 |
| Account disabled for Google's terms of service (`TOS_VIOLATION`, or agy's "disabled in this account for violation of Terms of Service") | a day; a failed node or Core turn on it also fails over to another account |

The next turn's grant then goes to the next usable account. A refusal is
`409` with an `error` code and a `message` that `orb-locald` shows as the
turn's error:

| `error` | When |
|---|---|
| `antigravity_accounts_unavailable` | every account is out of quota, parked or signed out |
| `antigravity_vpn_route_waiting` | no usable account's VPN exit can be allocated now |
| `antigravity_vpn_required` | none of the caller's accounts has a VPN route |
| `no_antigravity_account` | no Antigravity account with a login the caller may use |

**Exhaustion in the middle of a turn.** A grant names one account for the
whole turn, so the turn does not switch accounts. `agy` reports Google's
quota error and the turn ends with it; Core has already parked the account
while relaying that answer. The user's next message (or a resume) gets a new
grant on another account, and `agy` continues the same conversation from the
private home. Local missions get no automatic continuation: Core-run turns
re-arm one (`antigravity-quota-failover`, up to three per user turn), but a
local turn is not run by Core.

### What the computer holds

Only the grant, in the launcher's environment (never on a command line, in a
file or in an error), and the nonce in the private home. The grant works for
one mission, one model group and one account, while the mission is on the
user's computer and the setting is on; it is not a model-router token
(`/v1`) and not a node job's grant. `agy` itself only sees the nonce.

Limits:

- Linux only: the relay ends with `agy` through the parent-death signal.
  On macOS the picker offers only Local login.
- `python3` must be on the computer's `PATH`.
- Only Cloud Code calls go through the relay. `agy` makes other requests of
  its own from the computer, such as its identity check on
  `www.googleapis.com` (traced by `scripts/test_antigravity_native_eligibility.py`);
  they carry only the nonce, which Google rejects, never an account
  credential. The same holds on Core's native holder. Shell commands `agy`
  runs use the computer's own network.
- A turn longer than the 24-hour grant loses model access.

## Lifecycle and project context

Every turn uses `--output-format stream-json`. Success requires both an explicit
native `SUCCESS` result and a successful process exit. Missing terminal output,
a changed conversation identity, or a failed native result cannot become a
successful mission. Follow-ups use the stored `--conversation` ID, never the
CLI's most-recent conversation. Per-step token usage avoids counting the native
result's lifetime usage again on continuation.

Project skills use `.agents/skills`; user-level global skills use
`~/.gemini/config/skills`. The MCP supervisor temporarily merges its
scoped server into `.agents/mcp_config.json`, holds an exclusive checkout lock,
and restores the original configuration on normal exit or handled cancellation.
User-defined servers are preserved. Concurrent runs need separate worktrees.
After a supervisor crash or SIGKILL, a stale `sandboxed` MCP entry fails closed;
remove that stale entry after confirming the old run has stopped. External
configuration edits during a run are preserved rather than overwritten.

Rebuild Orb and its bundled MCP companion after updating the source; refreshing
only the frontend cannot install native harness support. Orb Settings shows the
CLI path, account model count, or a sign-in/discovery error.

## Validation evidence

The shared stream parser is tested against a sanitized real Argon trajectory
in `tests/fixtures/antigravity_turn.jsonl`, including file writes, terminal
commands, tool results, usage, and the explicit terminal result. Focused tests
also cover duplicate completed steps, missing results, identity changes,
argument boundaries, managed-profile binding, and MCP restoration/locking.

On 2026-10-04, native CLI 1.2.16 passed a disposable multi-file feature task on
macOS: module and UI edits, two Node tests, a browser click changing a counter
from 0 to 1, and a screenshot inspected separately. Exact-session continuation
also passed. Native file-write/assertion and exact-session resume tests passed
as `sandboxed-node` on Core, old-agent, Ashur, Babylon, Nippur, and DGX Spark.
These CLI checks verify the account and protocol; deployed Core/Orb validation
must also be completed before calling the integration shipped.

A real Argon MCP probe also passed through the built `sandboxed-mcp` launcher
against an isolated loopback test gateway: the advertised tool was called,
its marker was returned, and the temporary project MCP configuration was
removed afterward. Core and Orb native test binaries both compile and pass
their focused Antigravity checks.

An isolated Linux Core instance also passed initial and follow-up Argon turns,
with file assertions, scoped MCP calls, and an unchanged persisted native
conversation ID. Production services and the installed Orb app still require
a coordinated upgrade.

Orb discovers remote models from the selected node's managed login through
an authenticated node endpoint; Core and local accounts are not substituted.
`agy` reads the prompt from stdin (a piped prompt runs in print mode), never from
`--print=<prompt>`, so a prompt of any size stays clear of Linux's 128 KiB
per-argument limit ([specs/harness-prompt-transport.md](specs/harness-prompt-transport.md)).

Core records native launch intent before starting the CLI. An ambiguous attempt
without a persisted conversation ID requires reconciliation; a proven failure
before launch can be retried. Backend handoffs carry bounded conversation
history. A committed machine transfer clears Antigravity's source-machine
identity and launch guard, then starts a fresh conversation with portable
history on the destination.

Orb also records an unbound native launch durably before starting the process.
If no conversation ID is recovered, retrying that mission is blocked even after
an app restart. Reconcile the native conversation and restore its exact ID before
continuing; do not remove the launch marker to blindly replay repository work.
Node transfer readiness requires both the installed CLI and managed profile.

An isolated Core-to-node mission passed three immediate turns with scoped MCP
calls, independent file assertions, a stable native conversation ID, and durable
per-turn input/output/cache usage. Its node model endpoint rejected unauthenticated
requests and returned the selected account's Argon model when authenticated.

Core's native model catalog runs discovery through the selected workspace's
execution environment (`workspace_id` on `/api/providers/antigravity-models`,
defaulting to the host workspace). Discovery uses a separate request so a slow
or stale login cannot block other harnesses in the shared catalog. Container account models are never inferred
from the API process login. Antigravity transfer history is always archived in
the checkpoint and referenced by a short prompt, including medium conversations.

Fresh backend configuration enables Antigravity even when `agy` is installed
only inside a workspace. Existing saved enable/disable settings are preserved;
if an older host-only probe disabled it, enable Antigravity in backend settings.
The selected workspace must still pass native model discovery and launch preflight.

Legacy assistant/Telegram channels configured for Gemini, or linked to a Gemini
mission, are deactivated before webhook registration. Configure Antigravity and
a workspace-native model, migrate linked missions without reusing Gemini native
session IDs, then reactivate the channel. Historical mission records are retained.

### Development qualification on a separate member worker

The trusted native profile runs on Core. Authenticated Core requires `DEV_MODE=false`.
Set `ORB_NATIVE_SUBSCRIPTION_ENABLED=1` after provisioning the holder and worker.
Leaving this setting unset or setting it to `0` disables enrollment and admission.
Set `ORB_NATIVE_WORKSPACE_NODE` to one
explicit static worker with HTTPS and a valid server certificate. Configure
`ORB_NATIVE_PROFILE_RUNTIME` and `ORB_NATIVE_PROFILE_USER` for the private
holder, and persist the account's Direct or VPN selection before testing.
For a temporary rollout on the Core that holds the subscriptions, set
`ORB_NATIVE_SUBSCRIPTION_CANARY=<member-id>/<provider-account-id>` and
`ORB_NATIVE_WORKSPACE_NODE` to the isolated HTTPS worker. This optional operator
setting narrows profile admission to those three identities. Other members
cannot select the worker and automatic placement excludes it. Existing sessions
and newly issued grants are checked against the same selection. The account
inventory and personal provider choices retain their ordinary meaning. The
separate dedicated-owner enrollment and relay endpoints remain closed during
this rollout. Disable the opt-in and remove the worker roster entry before
clearing the canary setting.

The selected member must have an enabled account, a Linux identity, and a
permitted fleet placement. Core and administration nodes are reserved. Nodes
reserved for a specific account's dedicated enrollment retain their launch gate.

The profile exposes a file MCP with UTF-8 reads and writer-only writes up to
256 KiB inside the currently running job's checkout. Core revalidates the grant
and route on each operation. The worker checks the stored job, mission, owner,
UID and authority. Its existing privilege service drops to that UID and applies
a filesystem rule tied to the opened checkout. This development transport
requires Linux Landlock ABI 3 or later on aarch64 or x86_64. File requests
and model output travel in separate message types on the holder's private
pipe. The worker receives only its job grant. The Google profile remains on
Core. Run `python3 scripts/test_native_worker_files.py` for the offline file
and authority checks. Native Goal dispatch awaits end-to-end qualification.

### Native subscription delegation qualification

In an isolated qualification on 2026-11-22, the real Antigravity subscription CLI on aarch64 Linux generated a response with Neon over Direct. Separate invocations resumed the same conversation and appended to a workspace file. Credentials stayed with the CLI profile. A separate, client-placed parent in private Orb Core used its own scoped MCP and loopback-only worker for the delegation checks.

| Native CLI flow | Calls reaching the Orb MCP | Children recorded under the parent |
| --- | ---: | ---: |
| 1.5.14 headless, full catalog and an exact permission | 0 | 0 |
| 1.5.14 headless, single-tool server, enabledTools limited to start_mission and exact permission | 1 | 1 |
| ACP, permission request cancelled | 0 | 0 |
| ACP, allow_once for the specific private node, model and arguments | 1 | 1 |

The exact permission was `mcp(sandboxed/start_mission)`. The single-tool server filtered tool discovery and enforced the same restriction on every call. An explicit private node gave an accepted Core receipt with a Codex child selecting `gpt-6.2-astra`. Without a node the same request returned `no_remote_nodes_available`. The worker's network isolation kept external inference out of the child test. A successful CLI exit accompanied a denied tool in the broad-catalog run. Inspect the tool result and parent linkage before counting a delegation.

To reproduce the Core portion offline, run the following inside a disposable Linux namespace with only loopback enabled, a private home and a private temporary directory. The package directory must contain the three Orb binaries. The replay creates a fresh Core and node and checks the persisted parent after resending the same MCP request.

```sh
python3 scripts/test_native_parent_delegation.py /path/to/orb/package/bin
```

The shared-profile holder in this branch still requires a verified VPN and exposes the workspace MCP. Its stream-json process has no ACP permission reply channel. Native Goal dispatch and member-owned interactive decisions still need an integrated Core-to-worker test. The public Google CLI supports both headless output and interactive permissions. [Headless CLI](https://antigravity.google/docs/cli/headless/) · [CLI permissions](https://antigravity.google/docs/cli-permissions) · [ACP tool permissions](https://agentclientprotocol.com/protocol/v1/tool-calls)
