# Subscription cyber access (Daybreak, CVP)

Status: Core rule, API, operator mark and desktop UI are written on
`feat/subscription-cyber-access`. Nothing here has been compiled or run against
Core. Detection, the mission-to-account binding, the Claude Code isolation fix
and the mobile UI are specified below and not implemented.

## What this is for

Orb can hold several subscription logins per provider. Some of them carry
special cyber access:

- **Daybreak**: OpenAI's cyber access on a Codex/ChatGPT subscription
  (`docs/ORB_CYBER_ACCESS.md`, `lean/OrbCore/OrbCore/Cyber.lean`).
- **CVP**: Anthropic's Cyber Verification Program on a Claude subscription.

Two things were wrong. Orb did not know which account has the access, so a
mission that needs it could be served by an account without it, and an ordinary
mission could spend the quota of the one account that has it. And nothing ties
a Claude Code mission to one account.

## Findings (state of `master` at `0cd62e6d9`)

### 1. Daybreak is not known per account

- `GET /api/control/cyber-capabilities` (`Control.lean`, the handler under
  "Cyber capability probe") calls `Cyber.capabilitiesJson`. It reads only its
  query string (`model`, `mode`, `remote`) and checks that the mode fits the
  model (`Cyber.capabilityRefusal?`). It probes no account and no provider.
- A mission's `cyber_access` is a mode (`standard` / `daybreak` / `automatic`)
  stored per mission in `mission-cyber/<id>.json`. It is a request, never a
  statement about an account ("Saving a preference means requested, never
  active", `docs/ORB_CYBER_ACCESS.md`).
- The only per-account probe the docs describe is the native Codex app-server's
  `model/list.availableAccessPrograms.cyber`. No Lean code reads it:
  `local_agents_cyber_capabilities` in `OrbLocald/Rpc.lean` returns the constant
  `2`. On remote nodes the Codex driver uses API-key mode against Core's proxy
  and only sets the `x-sandboxed-cyber-program` header
  (`scripts/remote_codex_app_server.py`).
- There is no `selectCodexAccount`. Every Core-run harness (on the Core host
  and on nodes) talks to Core's `/v1` proxy with a per-mission token
  (`RemoteDispatch.harnessProxySetup`). The account is chosen per request in
  `Control.handleProxyRequest`: the routing chain is filtered by
  `Proxy.filterChainTargetsForUserPrefs`, then walked in order by
  `forwardProxyChain`, skipping cooled accounts. Subscription logins of one
  provider are one pooled target, `cliproxyapi:<provider>`
  (`Control.lean`, chain construction), inside which the CLIProxyAPI sidecar
  picks the login. Core can address one login only through its sidecar model
  prefix, which is what the per-user opt-out already does.
- An explicit Daybreak program is accepted only on a direct OpenAI API-key
  route (`Control.targetSupportsExplicitCyber` passes `hasOauth = false`), so
  a subscription can serve a Daybreak-only model only in Automatic mode.

So: Daybreak was assumed globally. Nothing recorded it per account.

### 2. There was no notion of CVP

A case-insensitive search for `cvp`, `cyber verification`, `trusted access` and
`verified access` in `lean/`, `orb/src`, `docs/`, `ios_dashboard/` and
`android_dashboard/` finds nothing. The nearest thing is the catalog text for
`claude-mythos-5-2`: "requires verified organization access"
(`Control.lean` model catalog, `catalog/snapshots/anthropic-oauth.json`).

For a Claude login Orb fetches `POST /v1/messages` (rate-limit headers) and
`GET /api/oauth/usage` (5-hour, 7-day and per-model windows). For a Codex login
it fetches `chatgpt.com/backend-api/wham/usage` and keeps `plan_type` and the
windows (`ProviderUsageAndLogin.projectCodexUsage`). None of the fields Orb
reads says anything about cyber access. **No reliable signal exists in what Orb
already fetches, for either provider.** The operator's mark is therefore the
source of truth, and detection is an open question (see the end).

### 3. How a Claude Code account reaches a harness, and what is shared

| Where it runs | What the harness gets | Shared between two missions |
| --- | --- | --- |
| Core host (`Control.resolveLocalCoreHarnessSetup`) | `ANTHROPIC_BASE_URL` + `ANTHROPIC_AUTH_TOKEN` = a per-mission proxy token (`mission_proxy_tokens`), plus `IS_SANDBOX=1`. No `HOME`, no `CLAUDE_CONFIG_DIR`: the child inherits Core's environment. Codex, by contrast, gets a per-mission `CODEX_HOME`. | Core's `$HOME/.claude` and `$HOME/.claude.json` (sessions, settings). No credential. |
| Core host, router port not bound | No environment at all (`{ model := model? }`). | The login in Core's `$HOME`: one account for every mission. |
| Remote node, shared runner (`RemoteDispatch.lean`, claudecode branch; `OrbNode/LeanBuild.lean`) | The same two variables; `managedAuth := #[]`; `HOME` = the mission directory. | Nothing. |
| Remote node, user-confined runner (`OrbBin/PrivdShared.lean`) | The same two variables; `HOME` = the Unix user's home. | That user's `~/.claude` (sessions). No credential. |
| Desktop, local run (`OrbLocald/Rpc.lean`, `startHarnessTurn` without extra environment) | Nothing from Orb: the CLI uses the desktop user's own login. | The whole login, and `$HOME/.claude.json`. |

No code writes a Claude credential file for a mission. The
`.claude/.credentials.json` copy described in `docs/CREDENTIAL_OWNERSHIP.md`
("legacy mode") and the `ANTHROPIC_API_KEY` name are from the Rust backend and
are not in the Lean tree; `CLAUDE_CONFIG_DIR` and `CLAUDE_CODE_OAUTH_TOKEN`
appear nowhere in `lean/` or `scripts/`.

The concrete shared state behind "two Claude Code missions with different
accounts on one machine":

1. **Desktop local runs: the single CLI login of the OS user.** Both missions
   read the same login, so two accounts at once are impossible, and signing in
   to another account in a terminal changes the account under every running and
   every resumed mission, without a word. This is the real collision.
2. **Core-run missions: no mission-to-account binding.** The proxy token names
   a mission and its owner, not an account (`Store.issueProxyToken`).
   `mission_runs` and `harness_continuity` have no account column. Each request
   is routed afresh, and inside the pooled target the sidecar picks the login,
   so one mission can change account between two requests, and a resumed
   mission has no account to return to. Only Antigravity has a binding
   (`native_antigravity_grants`).
3. **Core host: the shared `$HOME/.claude`** for session files and settings,
   and the unbound-port fallback that silently uses the host login.

There is no credential file that one mission's token refresh could rewrite
under another: on Core-run missions the token never leaves Core or the sidecar.

### 4. Where accounts are listed

- Desktop: `orb/src/Providers.tsx`, `LiveRow`; row type `AIProvider` in
  `orb/src/api.ts`. Quiet pills use `.p-rank`; per-account settings sit in
  `.p-acc-settings` as `SettingsRow`s (`AlternativeRouterSettings.tsx`).
- iOS: `OrbProvidersSettings.swift` keeps each row as untyped `OrbJSON` and
  joins its badges into one subtitle in `status(_:accountHint:)`.
- Android: `OrbProvidersSettings.kt` keeps each row as `OrbRow` and builds the
  same subtitle in `providerStatusSubtitle`.
- `GET /api/ai/providers` returns, per account: `id`, `name`, `provider_type`,
  `provider_type_name`, `enabled`, `has_api_key`, `has_oauth`, `uses_oauth`,
  `account_email`, `priority`, `rpm_limit`, `max_concurrency`, `custom_models`,
  `status`, the member fields (`globally_enabled`, `user_enabled`,
  `effective_enabled`, `added_by_me`, `created_by_*`) and, new, `cyber_access`.

## Intended behaviour

### Per-account capability

Each subscription account (an OAuth login of type `openai` or `anthropic`) has
one value:

| Field | Values |
| --- | --- |
| `access` | `none`, `daybreak` (Codex/ChatGPT only), `cvp` (Claude only) |
| `available` | the access this provider can hold, so a client knows what to offer |
| `source` | `operator` (set by hand) or `detected` (learned by Orb); `null` for `none` |
| `updated_at` | when it was last set, ISO 8601 UTC; `null` for `none` |
| `reserved` | `true`: kept for requests that ask for the access; ordinary requests never use it. Always `false` for `none` |

Storage: table `account_cyber_access(account_id, access, source, updated_at, reserved)`
in the missions database. A row exists only for an account that has the access.

API:

- `GET /api/ai/providers` and `GET /api/ai/providers/:id` carry `cyber_access`
  on every account that can hold one. Members see it too: it explains routing
  and holds no secret.
- `GET /api/ai/providers/:id/cyber-access` returns the object above.
- `PUT /api/ai/providers/:id/cyber-access` with `{"access": "none" | "daybreak"
  | "cvp", "reserved"?: bool}` sets it with `source = operator`. Without
  `reserved` the saved choice is kept; clearing the mark clears it, and
  `reserved: true` with `access: "none"` is `400 cyber_access_reserve_needs_mark`. Admin only. The access must be the
  one the account's provider can hold, else `400 cyber_access_not_applicable`.
  The change is written to the provider audit log (field name only).

A manual mark is never overwritten by detection. Detection may add a mark where
there is none, and may never remove one the operator set.

### What counts as asking for the access

`Cyber.requiredAccountAccess?`:

- **Daybreak**: the mission's enforced program is `daybreak_blue` or
  `daybreak_red` (mode Daybreak), or the model is Daybreak-only
  (`gpt-5.6-cyber`, `gpt-daybreak-*`).
- **CVP**: the model is `claude-mythos-*`, the one Claude model the catalog
  lists as needing verified access. Claude has no per-mission mode; the model
  is the request. Whether CVP is what gates this model is an open question.
- Anything else, including Codex in Automatic or Standard mode on a
  general-purpose model, is an ordinary request.

### Selection rule

One function, `Proxy.applyCyberAccountPolicy`, applied in
`Control.handleProxyRequest` right after the per-user filter. It is the only
place accounts are ordered or excluded by cyber access.

- **Ordinary request**: accounts without special access are tried first, the
  special ones last. Orb uses a special account only when no ordinary account
  of the same provider and model is usable. The request never moves to another
  model or provider earlier than it did before.
- **Request that asks for the access**: only accounts recorded with that access
  are used. If none is enabled and allowed for the mission's owner, the request
  fails with `403 no_cyber_access_account` and a sentence that names the access
  and says nothing was sent to another account. This includes the case where no
  account is marked at all: until 30 Nov 2026 such a request (a
  `claude-mythos-*` model, say) went to whichever subscription the pool picked;
  now the message asks the operator to mark the account that has the access.
- **Reserved account** (opt-in, per marked account, `reserved` below): an
  ordinary request never uses it, not even as the last resort. A pool that
  contains a reserved login and cannot be split login by login is dropped, since
  the sidecar could pick that login. When only reserved accounts serve the model
  the request fails with `403 only_reserved_accounts` and a sentence saying so.
- **Failover**: the proxy walks the resulting list in order and skips cooled
  accounts, so quota failover obeys the same rule with no second code path.
- **Nothing recorded**: an ordinary request is routed exactly as before. A
  request that asks for an access no account is recorded with is refused (see
  above): Orb never guesses which login has it.
- **API-key accounts** are outside the rule: they are neither marked nor
  filtered. The provider enforces access per key, as today.

Consequences worth knowing:

- Once one login of a provider is marked, an ordinary request addresses that
  provider's logins one by one in priority order (through their sidecar
  prefix) instead of leaving the choice to the sidecar pool. Load is no longer
  spread across them; the next one is used when the first cools down.
- A login without a sidecar prefix cannot be addressed alone. An ordinary
  request then keeps the pool as it was; a request that asks for the access is
  refused rather than sent into a pool that may pick the wrong login.
- An explicit Daybreak program still needs a direct OpenAI API-key route. A
  subscription serves Daybreak-only models in Automatic mode.

### Isolation of two Claude Code accounts on one machine (not implemented)

Rule: a mission's credential is bound to that mission, through a proxy token or
a config directory of its own, never a machine-wide login another mission can
change. A mission keeps the account it started with; when that account is gone
it stops with a clear message instead of continuing on another one.

1. **Mission-to-account binding in Core.** New table
   `mission_account_bindings(mission_id, provider, account_id, bound_at)`. The
   first request of a mission that a subscription login answers binds it. Later
   requests put the bound account first, still under the selection rule above.
   Quota failover moves the binding and records a mission event naming both
   accounts. If the bound account was removed, disabled or needs sign-in, the
   request fails with `409 mission_account_unavailable` and the account's label,
   and the user chooses to continue on another account. The replay test must
   cover: two missions, two accounts, interleaved requests, one account cooling
   mid-turn, a resume after the bound account was disabled.
2. **Core host.** Give Claude Code a per-mission
   `CLAUDE_CONFIG_DIR = <root>/core-turns/claude-home/<mission>`, as Codex has
   `CODEX_HOME`, and refuse a Claude Code turn when the router port is not
   bound instead of falling back to the host login.
3. **Desktop local runs.** One config directory per Claude account
   (`CLAUDE_CONFIG_DIR`), chosen when the mission starts and stored with the
   mission; resume uses the stored one or fails with the account's name.

None of this is written. Item 1 changes the hot path of every proxied request
and needs the replay test before the code. Items 2 and 3 depend on how the
Claude CLI behaves with a fresh config directory (where it keeps the login on
macOS and Linux, whether `--resume` finds sessions started under the old
directory, what it asks on first run in `-p` mode), which this repository does
not show and which was not tested.

### UI

Desktop (`orb/src/accountCyberAccess.ts`, `AccountCyberAccessSetting.tsx`,
`Providers.tsx`):

- A quiet pill next to the account's rank, "Daybreak" or "CVP", in the shared
  `.p-rank` style. Its tooltip gives the rule.
- In the expanded account, one `SettingsRow` "Daybreak access" / "CVP access".
  Its description says how it was learned ("Set manually on 2026-11-30." or
  "Detected on …") and the rule in one sentence: "Kept for missions that ask
  for it; other missions use this account only when no other account is
  available." An admin gets a switch. A member sees the row without a switch,
  and only on a marked account.
- The switch changes at once, the provider list confirms it, and a refusal
  returns it to the listed state with the reason and Retry.

The wording and the view model are fixed by
`shared/orb-spec/fixtures/account-cyber-access.json`.

iOS and Android (follow-up, not implemented): add the badge word to the
account subtitle (`status(_:accountHint:)`, `providerStatusSubtitle`) and the
same row with a switch in the expanded account, mirroring
`accountCyberAccessView` under the same name and checked against the same
fixture. It was left out because it needs a build and a version bump on both
platforms (`CURRENT_PROJECT_VERSION`, `MARKETING_VERSION`, `orbVersionCode`),
and neither could be built or tested here. Until then a mark set on desktop
takes effect for missions started from mobile, but mobile does not show it.

## Tests

- `ProviderContractTests.lean`, block 8b, next to the per-user narrowing tests:
  ordinary request prefers ordinary accounts and keeps the special one last for
  the same model; a request that asks gets only the recorded account; fallback
  when every account is special; refusal when the recorded account is not
  available; unaddressable pools; API-key targets untouched; nothing recorded
  means no change; what counts as asking.
- `orb/tests/account-cyber-access.test.tsx`: the view model against the shared
  fixture; the switch, its confirmation, its rollback and Retry; the member view.

- `ProviderContractTests.lean`, VPN settings block: the HTTP contract of
  `/api/ai/providers/:id/cyber-access` (member read, admin-only write, wrong
  family, API-key account, unknown account, reserve round trip, clearing) and
  `cyber_access` on the list.

Missing: a proxy test that sends a `claude-mythos-*` and a `gpt-5.6-cyber`
request through `handleProxyRequest` with a marked account.

## Open questions

1. Which accounts have Daybreak, and which have CVP? Nothing is marked until
   an admin does it.
2. Is CVP what Anthropic requires for `claude-mythos-*`, or a separate
   programme with no model of its own? If separate, the CVP half of "asking"
   must be removed or replaced by a per-mission choice.
3. Detection for Codex: the documented signal is
   `model/list.availableAccessPrograms.cyber` on a ChatGPT-authenticated
   app-server. Core holds no such session per account (the logins live in the
   sidecar). Is a short native probe per account, with a private home holding
   only an access token, acceptable?
4. Detection for Claude: no known field. Does the OAuth profile or any response
   header state CVP membership?
5. Should an API-key account be markable too, so a Daybreak request never goes
   to a key without Daybreak?
6. Is addressing logins one by one in priority order (no spreading inside the
   sidecar pool) acceptable once a provider has a marked account?
7. Should a Codex mission in Automatic mode on a general model count as
   ordinary, as specified here? On a Daybreak account OpenAI may apply the
   account's programme by itself.
8. Binding: should quota failover move a mission to another account by itself
   (as specified), or stop and ask?
