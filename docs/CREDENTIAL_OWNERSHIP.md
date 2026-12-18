# OAuth credential ownership

Anthropic and OpenAI OAuth refresh tokens rotate: each refresh returns a new
refresh token and revokes the previous one. Two processes holding copies of the
same token race each other, and the loser is stuck with `invalid_grant` until
the user logs in again. This can cause recurring "login expired" states for Claude Code and Codex.

## Policy

`src/api/oauth_owner.rs` decides who owns a provider's OAuth credential.

- With server-only `CLI_PROXY_MANAGEMENT_KEY` configured and ownership set to
  `cli-proxy`, **CLIProxyAPI owns Anthropic, OpenAI, xAI, Kimi, Antigravity and Muse Code subscriptions**,
  including missing/expired logins. Core never resumes token renewal
  when a proxy login fails: the user reconnects through the UI instead.
- `CLI_PROXY_AUTH_DIR` is the authoritative account store. Core projects
  read-only quota snapshots and binds accounts by filename/email, preserving
  account UUIDs, labels, priorities, backend settings and independent API keys.
- Without management integration, the previous ownership detection remains:
  refreshable proxy files select proxy ownership; other logins use legacy flows.
- API keys and unsupported Google/GitHub subscription integrations retain their
  existing owners. Gemini CLI and Copilot are not native login providers in the
  deployed CLIProxyAPI version; Antigravity is a distinct Google integration.
- The Grok CLI harness keeps its own cached login in `~/.grok/auth.json`
  (its ACP transport accepts nothing else). Treat that as a second login on
  the same account, never a copy of the proxy's token.

Switch: `SANDBOXED_OAUTH_OWNER=cli-proxy` (default) or `legacy` (Core
refreshes its own copies, pre-refactor behaviour). `CLAUDE_CODE_DISABLE_CLI_PROXY=1`
also forces legacy.

## What each harness does when the proxy owns the credential

| Harness | Mechanism |
|---|---|
| Claude Code | `ANTHROPIC_BASE_URL`/`ANTHROPIC_API_KEY` point at the proxy; any mission `.claude/.credentials.json` is deleted; host tiers are not read, copied or back-synced. |
| Codex | `auth.json` in apikey mode with the proxy key; `config.toml` gets `model_provider = "cliproxy"` and a `[model_providers.cliproxy]` section (`wire_api = "responses"`, `env_key = "OPENAI_API_KEY"`); `OPENAI_API_KEY` env carries the proxy key. Rotation sees one `cliproxy` credential; CLIProxyAPI rotates across its own accounts. |
| OpenCode | `opencode.json` gets native `anthropic`/`openai` blocks with `options.baseURL` = proxy `/v1` and the proxy key; the workspace `auth.json` entries become `type: "api"` with the proxy key; the OAuth plugins are not installed. |
| Inference proxy (`/v1/*`) | Anthropic OAuth records are no longer hoisted to a Bearer token; all Anthropic OAuth traffic takes the existing CLIProxyAPI branch. |

Containers: CLIProxyAPI listens on the host loopback. A container workspace
needs a shared network to reach it; host workspaces always can.

Native Codex model choices are read from the same proxy's `/v1/models` endpoint.
The picker retains exact model IDs rather than translating an unavailable model
to another model. If the catalog is temporarily unavailable, the existing picker
is retained; this does not establish that those fallback choices are routable.

Account UUID bindings identify credentials for reconnect and quota display; they
do not pin a native mission to one OAuth account. CLIProxyAPI can select different
accounts for successive requests in the same mission. Account attribution must
use the response `X-CPA-TRACE-ID` auth index, rather than a model's self-report or
global counters while other missions are active. Native pool selection does not
establish enforcement of Core's per-backend account priorities.

## Local missions on Core accounts

A mission placed on the user's computer (`orb-locald`) runs Claude Code, Codex,
OpenCode or Antigravity either on that computer's own CLI login ("Local login", the
default) or on the accounts Core holds ("Core accounts"). The choice is per
harness in the desktop composer for a new local mission and is stored in the
mission's local binding (`accountSource: "core"`), so later turns keep it.
The laptop is not a fleet node: placement stays `client`, and CLIProxyAPI
keeps sole ownership of the OAuth credentials; the laptop never sees them.

Each turn on Core accounts:

1. A new mission is first recorded on Core (the usual `POST
   /api/control/local-origins` sync, done before launch instead of after),
   because Core scopes the credential to a mission it knows. A mission without
   a project stays local-only and cannot use Core accounts.
2. `orb-locald` asks Core for a fresh mission proxy token with the user's Core
   session: `POST /api/control/missions/:id/proxy-token` (owner only, 24 hours,
   revocable through `mission_proxy_tokens`).
3. The harness starts with the environment and arguments from
   `OrbBin.HarnessProxy.harnessProxySetup` — the same function Core uses for
   its own turns and for fleet nodes — pointed at Core's public origin (the
   connection's HTTPS API URL; `/v1` is appended where a harness wants it):

| Harness | Environment and arguments |
|---|---|
| Claude Code | `ANTHROPIC_BASE_URL=<core>`, `ANTHROPIC_AUTH_TOKEN=<token>`; model without `anthropic/`. A warm Claude started this way is never reused (its credential expires), and a later local-login turn retires it rather than reuse it. |
| Codex | `SANDBOXED_PROXY_API_KEY=<token>`; `-c model_provider="sandboxed"` with `base_url="<core>/v1"`, `wire_api="responses"`, `env_key="SANDBOXED_PROXY_API_KEY"`; a per-mission `CODEX_HOME` under the locald state directory (`core-accounts/codex-home/<mission>`, Core uses `<root>/core-turns/codex-home/<mission>`) so `~/.codex` logins and MCP servers are not read. |
| OpenCode | `SANDBOXED_PROXY_API_KEY=<token>`, `OPENCODE_CONFIG_CONTENT` with a `builtin` provider at `<core>/v1`; model `builtin/<key>`. |
| Antigravity | `agy` takes no base URL and checks its account with Google itself, so it does not use a proxy token. Each turn gets, as a fleet node does, the chosen VPN-routed account's login (`POST /api/control/missions/:id/antigravity-grant`, behind `ORB_LOCAL_ANTIGRAVITY_ENABLED=1`), written only into the mission's private home and deleted when the turn ends, and every request goes out through that account's VPN exit via Core's account relay. **Exception to "the laptop never sees them":** the Antigravity account's short-lived access token (no refresh token) is on the computer for the length of a turn (decided 2 Dec 2026). See [ANTIGRAVITY.md](ANTIGRAVITY.md#local-missions-on-core-accounts). Linux only. |

The token is a secret: it lives only in the harness process environment. It is
never logged, written to disk, put on a command line, or quoted in an error
(`orb-locald` quotes Core's response only when Core refused). A new token is
minted every turn, so a resumed mission never carries an expired one; a single
turn longer than 24 hours would lose model access. Tokens are not revoked when
a local turn ends; they expire after 24 hours. Requests are attributed to the
mission and its owner like any other mission-token traffic.

With Core accounts the model picker lists Core's catalog for that harness
instead of probing the local CLI, and `orb-locald` skips its local OpenCode
model mapping. Core's public `/v1` already accepts a mission token from off
the mesh over TLS (verified on 2026-11-30 against `/v1/models`,
`/v1/messages`, `/v1/responses` and `/v1/chat/completions`); no Core change is
needed. A connection over plain HTTP is refused.

Mobile apps run no local harnesses, so this choice exists only on desktop.

## UI login and reconnect

Orb, web and iOS call `/api/ai/providers/cli-proxy-login`. The backend requests a
login URL from the loopback `/v0/management` API. The browser performs consent;
Claude codes or Codex localhost redirects are pasted into the UI, while xAI and
Kimi device flows complete automatically. The backend forwards the OAuth state
and code to CLIProxyAPI; CLIProxyAPI exchanges, stores and renews the tokens.
The management key and tokens are never returned to the UI.

Reconnect includes `provider_id` and verifies that the selected account received
new credentials before reporting completion. Disable keeps the login file for
re-enabling. Delete removes the uniquely bound login file from CLIProxyAPI
before removing the Core row, including when the login is disabled.
Login sessions expire after 15 minutes and can be cancelled
with `DELETE /api/ai/providers/cli-proxy-login/:id`.

## Deployment

Configure CLIProxyAPI `remote-management.secret-key` and the matching backend
`CLI_PROXY_MANAGEMENT_KEY` using a secret manager. Keep `allow-remote: false`.
Set `CLI_PROXY_AUTH_DIR` to the proxy auth directory and ensure the backend can
read it. Management access requires a loopback proxy endpoint; never distribute
this key in desktop/mobile builds or workspace configuration.

Enable strict ownership before importing usable, non-rejected credentials; never
replace an existing proxy login with an older Core snapshot. Codex needs
its account/ID-token metadata and Kimi needs its device metadata, so reconnect
through the UI when those are unavailable. Rejected refresh tokens require new
browser consent. Verify login, inference and automatic renewal after deploying.

The one-time `scripts/migrate-cli-proxy-accounts.py` defaults to dry-run and
imports through management `auth-files` only with `--apply`. It skips rejected
or expired snapshots and preserves existing proxy files by default. The optional
`--replace-unusable` replaces only a single matching proxy file expired more than
24 hours ago with a currently usable source. It checks the proxy refresh token
generation again before upload and never replaces a live proxy login. Pass `--codex-auth`
for each matching native `auth.json`, and `--kimi-device-file` for the existing
`sandboxed-sh/kimi_device_id`. Imported metadata preserves the original row UUID,
including identityless Kimi accounts. Enable strict ownership before applying
the import, so Core has stopped renewing the source token generation.

## Antigravity subscriptions and native agents

Orb Providers → Add subscription account obtains the supported login types from
`GET /api/ai/providers/cli-proxy-login`. Select Google Antigravity, open the
consent link, then paste the complete localhost callback URL into Orb. Additional
accounts use the same flow. Reconnect preserves the existing account identity;
a different Google account must be added as a new account.

Antigravity is a distinct provider type, not Gemini CLI OAuth. Its proxy auth
files use the `antigravity` prefix, and model discovery reads that account's
management catalog. Requests retain `antigravity/<model>` all the way to the
proxy, so a Claude model selected through Google cannot consume a Claude
subscription by accident. No Google refresh token is exported to a workspace.

A mission on the user's computer can use these accounts too, as a VPN-routed
fleet node does: the account's access token (not its refresh token) for one
turn, in the mission's private home, and every request through its VPN exit; see
[ANTIGRAVITY.md](ANTIGRAVITY.md#local-missions-on-core-accounts).

For remote native missions, the worker runs `agy` in the mission workspace.
Core discovers models on each enabled subscription using that account’s configured
route. The first turn binds the mission to an account. On subsequent turns Core
checks that account’s availability and the mission owner’s preference again.

The worker gives the CLI a loopback credential. Its relay forwards native
requests to Core using a grant scoped to the active job, mission, account and
model. Core attaches the Google access token and uses the configured Direct
or VPN transport. The native conversation stays in its private workspace
across turns. Separate provider settings control whether alternative routers
can also use the subscription. When no Antigravity subscription is configured,
the bootstrap administrator can still use the node’s own native login.

After rollout, reconnect any account marked as needing authentication. A
rejected refresh token requires fresh browser consent; importing it again
cannot repair it. Account disable and removal act on the connected backend's
proxy store. Cancellation and retry are available in the login dialog.

Muse Code uses a separate `muse-code/` namespace and requires an active subscription
receipt. See [Muse Code setup and billing boundaries](MUSE_CODE.md).

### Google AI Ultra sign-in managers

An operator may configure Core with `ORB_GOOGLE_PLAN_MANAGER_IDS`, a comma-separated
list of exact Orb user IDs. Empty and missing values delegate nothing. Restart
Core after changing this list. A listed member can see the account email and
manage OpenCode and Pi plan sign-ins on all Antigravity accounts, including
future accounts. The plan overview and mutations use the same permission.
The member does not become an owner or admin. Other provider details, native
OAuth management, other users' pending login sessions and mission routing
retain their existing access checks.

A cold sign-in can require VPN allocation before the harness waits up to 40
seconds for Google. Allow 120 seconds for startup only. Callback and status
requests retain their ordinary deadlines.
