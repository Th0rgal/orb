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
desktop composer, next to "Local login"). It runs the way a fleet node runs a
VPN-routed account: with the account's own login, and with every request going
out through that account's VPN exit. Google never sees the computer's address.

Core turns this on only with `ORB_LOCAL_ANTIGRAVITY_ENABLED=1` (and
`DEV_MODE=false`). Without it the endpoint answers `403 local_antigravity_disabled`.

**Trade-off.** `agy` checks its account with Google directly
(`www.googleapis.com/oauth2/v2/userinfo`), so it cannot run on a borrowed
nonce. The relay launcher of #2365 to #2376 always failed that check, and so
does `scripts/test_antigravity_native_eligibility.py`. The computer therefore
holds the account's short-lived access token for the length of one turn.
Thomas chose this on 2 Dec 2026. Unlike a node slot, no refresh token leaves
Core: `agy` 1.5.13 accepts a login without one (checked on 2 Dec 2026), so a
turn runs at most as long as the token lasts (up to about an hour). A longer
turn ends with an authentication error, and the next turn gets a fresh token.

### One turn

1. `orb-locald` asks Core with the user's session:
   `POST /api/control/missions/:id/antigravity-grant` with `{"model",
   "relay_protocol", "client_build"}`.
   - Core accepts only the caller's own mission whose placement is `client` and
     whose backend is `antigravity`.
   - Below `minAntigravityRelayProtocol` (3; revisions 1 and 2 ran the relay
     launcher), the answer is `409 local_client_outdated`: "Your Orb desktop is
     out of date (build <x>). Run `rebuild`, then reopen Orb.". It is shown as
     written, never as a Google verification request.
2. Core chooses the account with `Orb.LaunchAdmission.antigravityClientRoute`.
   This is `chooseAccountDetailed`, the rule behind `chooseAntigravityAccount?`
   for Core-host and node turns, checked by the launch admission matrix.
   - It considers only the enabled, VPN-routed accounts the caller may use (an
     administrator: all; a member: those they added) and has not switched off.
   - In priority order, it takes the first that is not out of quota, parked or
     signed out, and whose exit `AccountVpnPool` can allocate now.
   - It never chooses a Direct account.
3. Core answers `201` with the account id, a display label (the account's
   email for its owner or an administrator, "Shared Antigravity account"
   otherwise), and:
   - `login`: the access token and its expiry from the payload a node's
     account slot receives (`RemoteDispatch.readAdminAntigravitySyncPayload?`),
     without the refresh token. A token with less than 15 minutes left is not
     lent (`503 antigravity_login_expiring`): Core's sidecar renews it shortly;
   - `proxy_env`: `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY` set to Core's
     account relay for that account over the mesh (`socks5h`, a per-account
     HMAC user), with `NO_PROXY` only for loopback, GitHub (`gh` cannot use a
     `socks5h` proxy) and Core's API host. This is
     the same function as on nodes,
     `RemoteDispatch.antigravityVpnProxyEnvPairs`.
4. `orb-locald` writes the login only into the mission's private home,
   `<orb state>/core-accounts/agy-home/<mission>` (`0700`, file `0600`).
   It uses `OrbBin.HarnessProxy.antigravityLoginDocument`, the node slot's
   format. It never touches the user's own `~/.gemini` or keyring.
5. It starts `agy` with `OrbBin.HarnessProxy.antigravityTurnEnv`:
   - `HOME` is that home;
   - there is no desktop session bus (`DBUS_SESSION_BUS_ADDRESS` and
     `XDG_RUNTIME_DIR` point inside the home), because on a desktop `agy`
     reads a login from the keyring before the file and would otherwise use
     the user's own account. `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` also tells
     it to read only the login file, as on fleet nodes;
   - it has its own `XDG_CONFIG_HOME`;
   - it gets the proxy environment above. Every request of `agy`, and of the
     commands it runs, goes through the account's exit. If the relay or the
     exit is down, the requests fail; nothing falls back to a direct
     connection.
6. When the turn ends, `orb-locald` deletes the login. It also deletes any
   login left by a crash when it starts. Nothing of the account outlives the
   turn on the computer, so a mission that ends or moves elsewhere leaves
   nothing behind.

When the computer is on the lean mesh (`wg-leanmesh0`), `orb-locald` uses Core's
account relay (`10.88.0.1:8318`) directly. When `10.88.0.1:8318` is unreachable
from the computer, `orb-locald` automatically starts a turn-scoped loopback
listener (`127.0.0.1:<port>`) that tunnels the account's SOCKS5 / HTTP `CONNECT`
traffic over Core's authenticated HTTPS WebSocket endpoint
(`GET /api/control/account-vpn-relay`) into `AccountVpnRelay`, preserving the
per-account HMAC check and AirVPN exit fail-closed without requiring a mesh
interface on the user's computer.

### Rotation

Google's answers no longer pass through Core, so the computer reports a failed
turn: `POST /api/control/missions/:id/antigravity-outcome` with
`{"account_id", "error"}`. Core parks the account by the rule node turns
follow (`RemoteDispatch.antigravityFailureParkSecs?`):

- terms-of-service ban: a day;
- verification needed: six hours;
- out of quota: until the reset, else an hour.

The next turn then goes to the next usable account. Refusals of the grant are
`409` with an `error` code and a plain `message`, shown as the turn's error:

| `error` | When |
|---|---|
| `antigravity_accounts_unavailable` | every VPN-routed account is out of quota, parked or signed out |
| `antigravity_vpn_route_waiting` | no usable account's VPN exit can be allocated now |
| `antigravity_vpn_required` | none of the caller's accounts has a VPN route |
| `no_antigravity_account` | no Antigravity account with a login the caller may use |
| `antigravity_vpn_relay_unconfigured` (503) | Core has no mesh account relay |
| `local_client_outdated` | the desktop is older than revision 3 |

**Exhaustion in the middle of a turn.** A turn keeps its one account. `agy`
reports Google's quota error and the turn ends; the report parks the account.
The user's next message gets another account, and `agy` continues the same
conversation from the private home.

Linux only: elsewhere `agy`'s keyring is not the D-Bus one this isolates.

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
