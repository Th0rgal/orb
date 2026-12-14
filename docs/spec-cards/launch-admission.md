# Spec Card: Launch admission (`Orb.LaunchAdmission` / `OrbCore.LaunchAdmission`)

- **Covered files:**
  - `lean/Orb/LaunchAdmission.lean`: the pure decision (`harnessRoute`, `vpnBlocksOwnLogin`,
    `chooseAccount`, `chooseAccountDetailed`, `antigravityHostRoute`, `antigravityClientRoute`,
    `antigravityNodeCandidates`, `vpnExitRefusal`).
  - `lean/OrbCore/OrbCore/LaunchAdmission.lean`: the per-request gate on Core's router
    (`proxyAccountRefusal?`, `admitRequest`) and `admitLaunch`, launch then first request.
  - Callers: `Control.resolveLocalCoreHarnessSetup` (Core host), `Control.handleProxyRequest`
    (`/v1`), `RemoteDispatch.prepareRemoteHarnessCommand` / `adminDirectAntigravityStaticTarget?` /
    `chooseAntigravityAccount?` / `launchAccounts` (nodes), `RemoteFleetAndRelay.remoteRequiresProxyHarnesses`,
    `OrbLocald.Rpc.coreAccountsSetup` (this computer).
  - Matrix: `shared/orb-spec/fixtures/launch-admission.json`, replayed by
    `lean/OrbCore/OrbCore/LaunchAdmissionTests.lean` (in `orb-core-test`).
- **Intent:** a mission is admitted or refused by one rule wherever it runs, and a refusal names
  its cause with a stable code. A harness never reaches a provider from an address its account's
  VPN route forbids, and a Daybreak/CVP request never goes to an account not marked with it.

## The rule

A launch picks a **route**: `router` (Core's model router, mission proxy token), `own_login` (the
login on the machine that runs the harness), or `account:<id>` (Antigravity as that Core account,
its own login, through its exit when routed). `router` means: Core host, the router is bound;
node, Core's public proxy URL is set; this computer, the mission is on Core accounts.

| Placement | Harness | Router | Decision |
| --- | --- | --- | --- |
| this computer | any | no (Local login) | `own_login` |
| this computer | Claude Code, Codex, OpenCode | yes | `router` |
| this computer | Antigravity | yes | `antigravityClientRoute`: `chooseAccountDetailed` over the enabled VPN-routed accounts; `antigravity_vpn_route_waiting` when every usable one's exit is unavailable, `antigravity_accounts_unavailable` when none is usable, `antigravity_vpn_required` when no account is VPN-routed. Never a Direct account. |
| this computer | Pi, Grok | yes | `core_accounts_harness_unavailable` |
| Core host | Claude Code, Codex, OpenCode, Pi, Grok | yes | `router` |
| Core host | Claude Code / Codex / Grok | no | `local_harness_vpn_requires_router` if an account of its own provider has a VPN route, else `own_login` |
| Core host | OpenCode, Pi | no | `local_harness_vpn_requires_router` if any account has a route, else `own_login` |
| Core host | Antigravity (unbound) | — | no route on any Antigravity account: `own_login`; else `chooseAccount` over the enabled accounts, or `antigravity_vpn_requires_account_binding` |
| node | Claude Code, Codex, OpenCode, Pi | no | `REMOTE_AUTH_REQUIRED` |
| node | Grok | no | `grok_vpn_requires_proxy_base_url` if an xAI account has a route, else `own_login` |
| node | Antigravity (admin node path) | — | `chooseAccount` over the enabled accounts (routed ones only when the node reaches their exit) |

`chooseAccount`: in priority order, the first account with a login that is usable and whose VPN
route is not waiting; else the first usable one that is waiting (its route then refuses with
`antigravity_vpn_unavailable:<reason>`, `vpnExitRefusal`); else the first with a login.

A `router` turn is then admitted per request (`admitRequest`): after
`Proxy.applyCyberAccountPolicy`, a model with targets the owner may use but none left answers
`403 no_cyber_access_account` when the request needs Daybreak/CVP (also when no account is
marked), else `403 only_reserved_accounts`.

## Regressions the matrix replays

- **#2355:** an xAI or ChatGPT route refused every local Claude Code/Codex mission (now only
  a route on the harness's own provider does); Core-host Antigravity was refused when its first
  account's exit was in use (now the next account runs); a Mythos request with no marked account
  must answer `403 no_cyber_access_account`.
- **#2359:** missions on this computer on Core accounts go through the router for Claude Code,
  Codex and OpenCode, with the same cyber gate; Pi and Grok are refused.
- **#2365:** Antigravity on this computer on Core accounts runs as a VPN-routed account through
  its exit; a busy exit or no routed account is refused, never served from Core's address.

## Epistemic boundary

- **Tested, not proved:** every cell of harness (6) × placement (3) × router (2) × VPN state (4) ×
  marks (3 for Claude/ChatGPT, else 1) × request (2 for Claude/ChatGPT, else 1) is decided by
  `admitLaunch` and must equal the first matching fixture rule; every rule must decide a cell.
- **Not covered by the matrix:** quota exhaustion (every account usable), bound Antigravity
  missions, the native Antigravity subscription path, VPN pool and relay failures, and per-request
  VPN routing inside the proxy. These keep their per-path tests (`ProviderContractTests`,
  `HarnessProxyTests`).

## Selection under fixed observations

For the owner-authorized accounts in order, admit the first account with
a login, a usable status and an available route. A waiting route, an
unusable login and no login yield different refusals. Probe no account
after success. A route probe can start a tunnel.

`LaunchAdmissionTests.first_eligible` compares the actual monadic scan,
specialized to fixed observations, against a list search.
`grant_progress` proves that a ready result exists exactly when an
eligible account exists. These guarantees concern the supplied candidates
and observations. The launch matrix tests placement and the adapters must
recheck mutable state when lending. A new sign-in must be immediately
eligible even if a retired turn reports a failure. See the
[plan grant tests](../../lean/OrbCore/OrbCore/GoogleAiPlanAccountsTests.lean)
and [plan lifecycle](../harnesses/google-ai-plan.md).
