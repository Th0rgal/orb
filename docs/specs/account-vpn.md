# Per-account VPN routing

A connected account defaults to Direct. Choosing VPN reserves a route to a
country for that account, including when a sidecar selects the credential.
Core owns the setting and the route lifecycle. Desktop and mobile display
the verified route as country code and server name (for example, **CH · Achird**),
with each public exit address on its own line. Country choices and pending routes
show the country code until Core verifies a server.

A signed-in member can read and change the connection of any provider account visible to them. The route belongs to the account. Other users of that account see the same country and use the same exit. An administrator can configure any account and manages the shared AirVPN credentials and profiles on the dedicated `Models → AirVPN` settings page (`airvpn-settings`). `GET /api/settings/airvpn` returns non-secret profile metadata (`device`, `country`, `server`), the AirVPN session limit, and live verified tunnel summaries (`device`, `country`, `server`, `exits`, `accounts`); `DELETE /api/settings/airvpn` drains any active tunnel using the named `device_id` under the pool lock before removing its sealed secret. A personal choice to skip a shared provider affects only the member’s missions.

## Admission contract

The pure kernel is in `lean/Orb/AccountVpn.lean` (Orb base `9c6b94da2`).
Ready bindings use the stable credential identity, canonical provider
category, verified country, and every public address the transport can use.
Address observations belong to a particular tunnel generation. Core must
invalidate them before reconnecting, changing a profile, or resuming after a
restart. Persisted server preference is safe to reuse after fresh verification.

| Obligation | Evidence |
| --- | --- |
| Each ready account occurs once. Within a category, each pair has disjoint public exit addresses. | `admission_preserves_isolation` preserves the invariant across a successful admission from a valid starting state. |
| One overlapping observed address rejects a candidate in the same canonical category. Distinct accounts in other categories may share all addresses of a verified tunnel. | `shared_exit_rejects_admission` and `other_categories_allow_sharing` quantify over the entire ready list and both address families. |
| Every admitted candidate has exit evidence and the requested country. | `admission_country_and_evidence`. |
| Admitting a handshake reservation fits the configured account-wide session limit. | `reservation_within_budget` and `reservation_refused_iff_full`, conditional on accurate occupied and pending counts and atomic use by the caller. |
| Selection prefers the saved server and reuses a compatible verified exit. | Checked selection examples cover reordered inventory, shared IPv6 across servers, compatible different categories, unavailable exits and saturation. |

For example, a first OpenAI login uses a Dutch server with two observed
addresses. A second OpenAI login seeking the Netherlands skips every tunnel
with either address. An Anthropic login can reuse the first server. This saves
one session and keeps the OpenAI exits disjoint.

## Runtime obligations

Only the transport owner can establish which credential was used, which address
families are reachable and which exit a provider observes. These facts are
inputs to the kernel. In particular, a WireGuard entry address, a sidecar's
provider-level routing label and an observation from Core's default network
are insufficient evidence. The runtime must canonicalize provider aliases and
IP representations before admission. Serialize reservation and admission across
competing requests, drain old transports before releasing a binding, and
reconcile failed handshakes and external sessions without disconnecting them.

Independent end-to-end tests must observe concurrent requests from two ChatGPT
accounts, a different provider category and a Direct account. Cover credential
selection, streaming, retry, token refresh, discovery and quota requests, a
tunnel interruption, Core restart, and a full session budget. A VPN transport
failure must never open a direct connection for the credential. Settings
responses, settings exports, logs and client state must omit secret material
after submission. These are deployment acceptance obligations.

## Live account selection

Use two connected ChatGPT accounts on dev and one connected ChatGPT account
for the production canary. Record the selected account identifiers in the
restricted deployment receipt. Exercise cross-category sharing with a fixture
until a live account in another category is designated. Use the existing admin
login for Settings. Never include credentials in the receipt.

### Live rollout and rollback

1. Capture the current dev and production Core revisions, sidecar versions and
   service paths. Identify the qBittorrent session by its server, exit and
   connection start time in AirVPN. Record these in a restricted receipt so a
   later check can distinguish a surviving connection from a reconnect.
2. On the native Core host, provision the pinned WireGuard proxy with
   `scripts/install_wireproxy.sh <bin-directory>` from the candidate revision.
   Choose a directory on the Core service’s PATH. Check each service user can execute
   `setpriv --pdeathsig KILL -- wireproxy --version`. Configure one stable
   loopback relay port per Core instance and one shared, writable
   `ORB_AIRVPN_COORDINATOR_DIR` for all instances using this subscription
   on the host. Each sidecar must reach its own Core on loopback. Confirm that
   dev and production have separate writable auth-file directories before
   changing a dev credential’s proxy or model prefix.
3. Run `orb-deploy --detach <full-sha> --dev-only` and verify the build in
   dev’s `/api/health`. Use admin Settings on that instance to import the key
   and profiles. Test the saved key, enable two designated ChatGPT accounts
   concurrently, exercise the request matrix above, and compare observed
   addresses with the selected accounts in Settings. Recheck the media session
   and one Direct account after the tunnel interruption and Core restart.
4. Promote the verified revision through the normal production deploy gate.
   Enable VPN on the designated canary account first. Record the observed exit,
   results of a provider request and a Direct control request, and whether the
   media session retained its connection start time. Keep promotion pending if
   the canary exits directly, another account changes exit unexpectedly, or the
   media session reconnects.
5. On regression, stop admission and drain requests for the affected credential
   at every owner, including sidecar background refresh. Before restoring a
   Core revision that predates account routing, take protected credentials out
   of service. An older Core can ignore saved VPN preferences. Restore the
   recorded Core and sidecar revisions through the deployment procedure, verify
   Direct and media traffic, and resume protected accounts only after their
   routes pass an independent exit check.

### Sidecar version and reconnect acceptance

The binary inspected on agent-core reports CLIProxyAPI 8.0.26, commit
`a27799ec`; its SHA-256 is
`65e5de542296ea80293711d91393b7dbd655d40eb64461e993cd46fd9865b31e`.
In that revision, PATCH `/v8/management/credentials/fields` sets
`proxy_url` on a named OAuth credential. The Codex executor passes that
credential's proxy URL to its refresh client. Its WebSocket transport also
honors a request-level override ahead of the credential setting. The OAuth
login handler constructs its exchange client from global configuration.

A passing per-file PATCH therefore cannot activate a verified route on its
own. Exercise a reconnect/token exchange and a request-level override against
an independent receiver before enabling a routed ChatGPT account. The
selected account's route must cover both flows. Core can display a legacy provider using the only matching file in its category.
VPN configuration, pinned inference and targeted reconnects require an
independently matched credential file. A display fallback or a stale legacy
filename cannot authorize a sidecar operation.

The fixture in `scripts/test_airvpn_sidecar.py` exercises that binary with
three synthetic Codex credentials inside a loopback-only Linux network
namespace. A TLS receiver recorded buffered inference as `fixture-a` from
127.0.0.2 and streaming inference as `fixture-b` from 127.0.0.3. The
management request for the Direct credential reached its receiver from
127.0.0.1. After changing only account A to an unavailable SOCKS proxy, its
management request and inference request failed. Run the fixture with
`unshare -n sh -c 'ip link set lo up && python3 scripts/test_airvpn_sidecar.py /usr/local/bin/cli-proxy-api'`.
A forced refresh of each synthetic login reached a TLS token receiver over its own exit.
The fixture covers per-file routing on this binary; reconnect,
Orb-driven configuration and live AirVPN sessions require separate receipts.

Core's sidecar listener binds to loopback when `ORB_AIRVPN_RELAY_PORT` is
configured. Use a distinct fixed port per Core instance and the same
operator-owned `ORB_AIRVPN_COORDINATOR_DIR` for instances on one host.
The relay authenticates an account-specific SOCKS5 credential and re-reads
that account's preference for each CONNECT. The downstream name goes to the
verified WireGuard gateway. A missing preference or unavailable gateway
rejects the connection.

### Mesh nodes must reach the relay

A VPN-routed Antigravity account runs `agy` on a fleet node with the Core
relay as its proxy (`10.88.0.1:8318` for production, `:18318` for dev). The
lean-mesh policy only allows workers to reach Core on `3000-3002`, so both
ends need an extra rule until the signed manifest carries these ports:

- Core, in `/usr/local/sbin/lean-mesh-up`: accept `tcp dport { 8318, 18318 }`
  on `mesh_input` from the worker overlay addresses (added 25 Nov 2026).
- Each worker, appended to its `/usr/local/sbin/lean-mesh-up`:
  `nft insert rule inet lean_mesh mesh_output oifname "wg-leanmesh0" ip saddr <self> ip daddr 10.88.0.1 tcp dport { 8318, 18318 } accept`
  (added 30 Nov 2026 on ashur, babylon, nippur, nimrud and lagash; uruk and
  dgx-spark run without the mesh output chain).

Without the worker rule the proxy connection times out and `agy` reports
`Authentication required` after 60 s, which Orb shows as "Antigravity needs a
native Google sign-in". Check a node with
`timeout 4 bash -c '</dev/tcp/10.88.0.1/8318' && echo open`.

`agy` gives its silent sign-in 10 s. Five jobs started at the same moment
through one tunnel pushed one of them past that limit on 30 Nov 2026; the same
job alone signed in within 5 s.

For targeted OAuth reconnects, CLIProxyAPIPlus v8.0.56-0 at
`0341bcc440583738d7d0e673abefc63bbe99e131` provides the v8 per-login
proxy and target credential fields. Run the same isolated fixture with
`--reconnect` after the binary path. Its authorization-code receiver checks
the source address for each account. It also checks the adopted credential
ID, rotated refresh token and retained proxy URL for each file. This test
uses synthetic identities and the released aarch64 Linux binary.

Build the driver with `scripts/build_orb_bins.sh --only orb-airvpn-sidecar-test`
and pass its absolute path with `--orb-configure` to the fixture above. The CI
Test job runs this exchange in a fresh loopback-only network namespace.
This runs Core’s credential configuration client and authenticated relay against
the real sidecar. Only the verified gateway lookup and the upstream services
are fixtures. The independent receiver checks both accounts through the relay,
including requests with a conflicting `proxy_url` field in the public inference
JSON. Blocking account A in the relay leaves account B usable. Choosing Direct
for B clears its sidecar proxy and the receiver observes the direct source.

For a routing-chain entry that names a sidecar account, Core selects the model
using that credential’s unique sidecar prefix. When enabling VPN for a file
with an empty prefix, Core sets a deterministic prefix and the account relay
URL in one management PATCH. The account keeps its original Orb identifier.
Disabling VPN removes the generated prefix and preserves a pre-existing
operator prefix. Before forwarding a pinned VPN request to CLIProxyAPI,
Core checks the file’s current proxy URL and prefix against its route. The
local request carries the sidecar service credential. The sidecar sends the
provider credential through the authenticated relay.

The cross-category sidecar fixture uses a synthetic Claude credential with
the same gateway as ChatGPT A. The independent TLS receiver checks the
messages request and OAuth refresh and authorization-code exchanges. Claude
continues to use that gateway when the relay refuses ChatGPT A. Orb checks
the account’s saved route revision before accepting a targeted login callback
or reconciling an unfinished login. A Direct → VPN → Direct round trip
invalidates an earlier Direct login. Retrying the same saved mode and country
preserves its revision.

On Linux, run `python3 scripts/test_airvpn_wireguard.py /path/to/orb-airvpn-sidecar-test`
with `wireproxy`, `setpriv` (util-linux), `wg`, `ip`, `iptables`, `ip6tables`, `mount`, `unshare`, and OpenSSL on PATH.
The test creates private network and mount namespaces, generates ephemeral
WireGuard keys, and starts three kernel peers. The AirVPN userinfo fixture
counts three external sessions plus each connected test peer. Independent
HTTPS requests traverse the production SOCKS and WireGuard transport. The
receiver checks distinct ChatGPT source addresses, sharing with Claude,
Direct traffic, refusal at capacity, and restoration of both addresses
after both orderly shutdown and SIGKILL. The crash test checks that both
wireproxy processes exit before a new Core process opens the same store in
reverse account order. Linux Core uses util-linux `setpriv --pdeathsig` to
release its tunnels even when systemd signals only the main process.

A running WireGuard child may reuse its matching AirVPN session metadata for
ten seconds from the successful lookup. Each reuse independently probes the
public exit addresses through that child. Opening a new tunnel always reads
the current account-wide session count under the reservation lock. Restarting
the child discards its session metadata.

### A device after its tunnel stopped

AirVPN keeps listing the session of a tunnel for a few minutes after the
tunnel is gone. Until 30 Nov 2026 every start in that window was refused with
`airvpn_device_in_use`, so no VPN-routed account worked for minutes after each
Core restart, and after any retired tunnel.

Core records who last started each device. After a verified start, and still
under `airvpn.lock`, it replaces `holder-<device>.json` in the coordinator
directory with its instance (`prod` or `dev`, the identity that also scopes
managed machines), its process id and the start time of that process from
`/proc/<pid>/stat`. A start that cannot write the record stops its tunnel and
fails with `vpn_coordinator_unavailable`: an older record must never go on
naming someone else.

When AirVPN lists a session on the device being started, the start may
replace it only if the record names this same instance and either:

- the recorded process no longer exists (missing, a zombie, or its process id
  now belongs to a process with another start time). This is decided on Linux
  only, where the parent-death signal ends a tunnel with its Core process; or
- the record names this very process, with a known start time. A process
  starts a device only while it runs no tunnel on it, so the listed session is
  the one it stopped itself.

A replaced session does not count against the session limit, since the
handshake takes its place. Every other session still counts and still needs
readable evidence.

No record, an unreadable record, a record of the other instance, or a
recorded process that still runs or cannot be observed keeps the old answer,
`airvpn_device_in_use`. Dev never takes over a device last started by prod,
and the reverse. The record says nothing about a consumer outside Orb that
uses the same device key: device profiles imported into Orb are for Orb only.
`AirVpnTunnel.ownStaleSession` is the rule, `checkStart` the reservation.

### When a route is only waiting

Three refusals clear without an operator: `vpn_coordinator_busy` (another
start holds the lock), `airvpn_device_in_use` (the case above, when the
takeover is not allowed) and `vpn_exit_in_use` (another account of the
category occupies the exit). `AccountVpnPool.transientRetrySecs?` lists them
with the time after which a retry is worth it.

When Core chooses the Antigravity account for an admin turn
(`adminDirectAntigravityStaticTarget?`), an account whose route is waiting is
passed over for the next usable account, VPN-routed or Direct, in priority
order. The route is checked only for accounts that are otherwise usable, and
only up to the chosen one, because the check starts the tunnel. A waiting
account never runs without its route. If no other account can take the turn,
the waiting account is kept, so the refusal names its route: the answer is
`409` with the `error` code, a `message` in plain words and
`retry_after_secs`. See [refused-launch.md](refused-launch.md).

A turn that runs on the Core host itself (`Control.resolveLocalCoreHarnessSetup`)
uses the same choice, `RemoteDispatch.chooseAntigravityAccount?`. While no
Antigravity account is VPN-routed it keeps the host's own `agy` login. Once one
is, the host login could belong to any of them, so the turn runs as the chosen
account: its login is written to a private home of the mission
(`<root>/core-turns/agy-home/<mission>`, `HOME` for that turn), and a
VPN-routed account goes only through its relay. Until 30 Nov 2026 this path
accepted exactly one enabled VPN account and otherwise failed with
`antigravity_vpn_requires_account_binding`.

A local Claude Code, Codex or Grok turn without Core's router uses the host's
login of its own provider. Only a VPN route on an account of that provider
(`RemoteDispatch.harnessVpnCategory?`, `anyVpnConfiguredFor?`) refuses it with
`local_harness_vpn_requires_router`; OpenCode and Pi, which can reach any
provider, are refused by a route on any account. Until 30 Nov 2026 any route
refused every local harness.

### Exits needed against exits configured

Two accounts of one provider category never share an exit, so a country needs
one server per VPN-routed account of the category. Allocation walks every
running and configured profile of the country before refusing; when a profile
exists but its exit is held by another account of the category, the answer is
`vpn_exit_in_use` (it used to be `vpn_no_compatible_profile`, which account
selection does not pass over). When the accounts routed to a country outnumber
its distinct configured servers, the refusal says so in numbers, in the account
row and in a refused launch (`AccountVpnPool.exitDemand`, `exitShortageNote`).

The WireGuard test changes the actual source address using SNAT inside the
test namespace. Each tunnel has IPv4 and IPv6 addresses. An IPv6-only
collision forces one ChatGPT account onto a verified third peer even though
its original IPv4 address is still unique. A subsequent IPv4 collision on
the third peer leaves no compatible candidate. The provider receives zero
requests for that account while the other account retains its original exit.

Custom model discovery resolves the owning account’s transport before sending
its API key to the configured models endpoint. If routing fails, catalog
refresh records the failure and retains the previous successful model list.

Admin Settings serializes secret replacement with local tunnel admission.
Each admitted account has its own revocation flag, including accounts on a
shared tunnel. Changing the account’s country or switching to Direct revokes
its existing relay connections. A sidecar with a pooled connection must
connect again. Other accounts can continue using the same tunnel.

Changing or deleting a device profile retires every Orb connection using that profile.
Changing the API key retires all local Orb tunnels for fresh verification.
Retired tunnels record `vpn_tunnel_stopped` for every occupant so clients offer
Retry verification rather than polling indefinitely. Invalid or identical edits
preserve running tunnels.

A tunnel process that exits on its own counts as stopped. Core records the
exit the first time it observes it. Collecting the exit status frees the
process id, which the system may give to another process, so Core never
polls, signals or waits for that process again. Settings then reports the
route as blocked with the reason `vpn_tunnel_stopped` and offers Retry
verification. It does not report the route as awaiting verification, because
nothing replaces the tunnel on its own. The account's next request or a retry
retires the tunnel, revokes its relay connections and must verify a new
tunnel before any provider is contacted. Accounts in other categories may
share that tunnel. Each of them is reported as `vpn_tunnel_stopped` too, until
its own next request or retry.

For a Google Antigravity OAuth file, the candidate sidecar fixture verifies
buffered and streaming Gemini requests, catalog discovery, forced token
refresh, and a targeted sign-in. The token exchange, user-info lookup and
project lookup must traverse that credential’s Orb relay. Blocking the
relay must prevent a subsequent inference request from reaching Google.

For Kimi Code, the fixture exercises device authorization and polling through
the account relay, checks adoption into the original credential file, and
observes token refresh, buffered inference and streaming inference. When the
relay refuses Kimi, the mock vendor receives neither the inference request
nor a new device authorization request.

## Alternative router access for native Antigravity accounts

An administrator or the member who added an Antigravity account can choose whether alternative routers may use that credential for inference. Account connection and alternative router access are independent settings. The native agy harness retains its native login and account connection. Other credentials keep their own routing choices.

Core resolves the account to a single credential before reading or changing its exclusions through the sidecar management API. Disabling alternative routers adds the wildcard model exclusion. Enabling them removes only the wildcard and keeps model-specific exclusions. A successful update requires a readback. An unavailable sidecar or an ambiguous credential binding leaves the control unavailable.

Reconnecting an existing Antigravity account targets its exact credential in both Direct and VPN mode, so the login preserves its routing exclusions. A sidecar that cannot acknowledge the target must fail the reconnect.

A targeted reconnect also preserves whether the account is turned on. The sidecar keeps the file's `disabled` flag when it adopts the new credential, so Core accepts the account's own file even when it is disabled, completes the sign-in and tells the user that the account stays turned off. Core records each step of the login session: an accepted callback is `completing`, and a repeated callback that the sidecar answers with 409 (already received) is `completing` too, not a failure. `completed` and `failed` are final, so a client stops polling and a late duplicate callback cannot reopen the session. `scripts/test_routed_reconnect_callback.py` replays this order of events from 1 Dec 2026 against Core, which had left the session waiting until it failed after 60 seconds.

The isolated sidecar test sends buffered and streaming requests before restricting the account. It then requests the model by its account prefix and its unqualified ID, checks that neither request reaches the simulated Google generation endpoint, and checks another provider during the restriction. Refresh and targeted reconnect must preserve the exclusion before the operator can restore access.

Before confirming a native-only Antigravity setting, Core checks both the saved wildcard and the sidecar’s live model registry for the selected credential. If any model is still registered or the registry cannot be queried, the client must surface an unconfirmed setting. A sibling credential may continue serving the same model.


An open account rereads the shared VPN and alternative-router settings when
the desktop window regains focus or visibility, or the mobile app resumes. The observing window performs a
read. A member’s enabled-account preference stays personal across reorder and
reload. Credential owners and administrators control the account-wide exclusion.

When an older Core reports the requested settings endpoint missing, the row
explains the version requirement and offers Retry. A failed read leaves the
route and permission unconfirmed.

While an exit awaits verification, the open row rereads the route every five
seconds and offers Retry only once Core reports a failure. A native account
whose Direct route was never saved offers Confirm Direct route. Desktop, iOS
and Android derive the row from the same model, checked against
`shared/orb-spec/fixtures/account-vpn.json`.

A VPN answer that does not name its country confirms nothing, like an answer
without a mode. Only a VPN route shows a country, an exit or a failure to
retry. Entries of the country list that are not non-empty text are ignored.

A reread never disables the row. A selection made while a reread is in
flight is sent, and the answer to that older reread is discarded. While a
selection is being saved, no reread and no second selection starts. Retry
connection settings appears only while the route is unread. A selection that
Core refused keeps its message until the next selection.

The pure `--leanui` row (`lean/OrbDesktop/OrbDesktop/live_transport.py` and
`Core.lean`) derives from the same model, checks every case of
`shared/orb-spec/fixtures/account-vpn.json` in
`lean/OrbDesktop/tests/test_live_delivery.py`, rereads pending exits every five
seconds, and explains missing routing endpoints on older Cores with Retry.

### Reconnecting a Direct Codex subscription

Reconnect updates the credential file uniquely bound to the selected Orb account.
The sidecar must acknowledge that file before Core opens consent, and Core waits
for a changed credential at that binding before it reports completion. Another
file with the same email cannot complete the session. A legacy account with a
missing or ambiguous file is reported in Inference before the browser opens.
The user can return to Subscriptions and use a connected account or add one.
