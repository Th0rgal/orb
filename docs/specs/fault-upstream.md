# Fault-injection upstream

A fake inference provider inside Core that fails on purpose, for dev canaries and tests. Code:
`lean/OrbCore/OrbCore/FaultUpstream.lean` (behaviour) and `Control.handleFaultUpstream?` (route).

## Enabling

Served under `/__fault/v1/*` only when `ORB_FAULT_UPSTREAM_KEY` is set, and only to a caller that
presents that key (`Authorization: Bearer` or `x-api-key`). Without the key the path is an unknown
route. `orb-deploy` sets it for `sandboxed-sh-dev` only, from `/etc/orb/fault-upstream.env`
(created once, mode 0600); prod never has it.

Register it as a custom provider:

```json
{"id": "prov-orb-fault", "provider_type": "custom", "name": "orbfault",
 "base_url": "http://127.0.0.1:3002/__fault/v1", "api_key": "<ORB_FAULT_UPSTREAM_KEY>",
 "custom_models": [{"id": "fault-ok"}, {"id": "fault-503x1"}]}
```

and address models as `orbfault/<model>`.

## Protocols

OpenAI Chat Completions (`/chat/completions`), OpenAI Responses (`/responses`, Codex) and
Anthropic Messages (`/messages`, Claude Code), streamed or not; `GET /models` lists the models.

## Models

| Model | Behaviour |
| --- | --- |
| `fault-ok` | a short normal reply, text `Orb fault upstream: ok.` |
| `fault-503` | `503` with a new-api style body and no Orb code, every call |
| `fault-503x<n>` | `503` for the first `n` calls of that model since Core started, then `fault-ok` |
| `fault-cut` | a streamed reply cut after its first text: no finish, no terminating chunk |
| `fault-stall-<ms>` | nothing for `<ms>` (max 600000), then `fault-ok` |
| `fault-late429-<ms>` | nothing for `<ms>`, then `429` with `Retry-After: 30` |

Tests: `ProxyRoutingTests.faultUpstreamFixture`. Live use: `docs/operations/deploy-canaries.md`.
