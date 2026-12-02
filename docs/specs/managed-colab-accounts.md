# Colab accounts in Configure

The Colab machine provider rents runtimes through `colab-api`
(`Th0rgal/colab-api`, Docker `colab-api` on Core's host, `127.0.0.1:8790`),
which rotates across a pool of Google accounts. Until now an operator could
only see or repair that pool with `curl` on the host. Configure → Machine
providers → Google Colab → **Accounts** now shows it, with the same rows,
priority control and sign-in dialog as Inference accounts.

## Ownership

- **colab-api owns the pool**: `accounts.json`, its order (= priority),
  cooldowns, `needs_login`, refresh tokens. Core never stores or returns a
  token; it forwards to colab-api with the sealed `COLAB_API_TOKEN`.
- **Core owns usage**: its `managed_machines` rows for `provider='colab'`
  carry provider IDs `<runtime>~<account email>`; the last 30 days are summed
  per account (runtimes, live runtimes, shadow cost).
- Tier (Pro+, Pro, Free) comes from colab-api's last accelerator listing,
  which Core already caches for availability; it is absent until one ran.

## API (admin only)

`/api/managed-machines/providers/colab/accounts` (`OrbCore.ManagedColabAccounts`):

| Method and path | colab-api call | Notes |
| --- | --- | --- |
| `GET` | `GET /v1/accounts` | Rows in pool order, `priority` from 1, `usage`, `tier`; `supports_order` / `supports_disable` are true only when colab-api reports `disabled` on accounts |
| `POST /login {email?}` | `POST /v1/accounts/login` | Returns the Google consent `url` |
| `POST /callback {url}` | `GET /auth/callback?code&state` | `url` is the address the browser landed on (`http://127.0.0.1:8790/auth/callback?…`, which does not load on the operator's computer). Only `code` and `state` are forwarded, still percent-encoded; colab-api checks `state` |
| `POST /reset {email}` | `POST /v1/accounts/reset` | Clears a cooldown |
| `POST /remove {email}` | `POST /v1/accounts/remove` | Forgets the account and its token |
| `POST /disable {email, disabled}` | `POST /v1/accounts/disable` | 501 `colab_api_update_required` on a colab-api without the route |
| `POST /order {emails}` | `POST /v1/accounts/order` | `emails` must list every pool account once; 501 as above |

Every write answers with the new list, so a client replaces its state with
Core's answer.

## Clients

- Desktop: `orb/src/ColabAccounts.tsx` (lazy) under the Colab provider row;
  model `orb/src/colabAccountsModel.ts`. Rows use `AccountRowFrame`,
  `EmailLabel`, `RankBadge`, `RankControls`, `rankMenuItems` and
  `OAuthLoginDialog` from `orb/src/AccountRows.tsx`, the same components as the
  Inference page (`Providers.tsx`).
- Android: `OrbColabAccounts.kt` (`OrbColabAccountsSection`) under the Colab
  provider row, with the Inference page's `OrbProviderPill`.
- Reorder, disable and clear cooldown are optimistic and roll back with an
  inline error and Retry. Remove is not optimistic (it deletes a credential).
- Shared fixture: `shared/orb-spec/fixtures/colab-accounts.json` (labels for
  status, tier and usage).

## Needs colab-api

Order and disable need two routes and an account flag in colab-api (proposed
in `Th0rgal/colab-api`, not deployed). Until then the clients hide those
controls and say why.
