# Inference protocols and reasoning continuity

Core exposes several inference protocols because no single wire format
preserves every provider's reasoning state faithfully.

The routing rule is:

> Start from the measured policy in the table below. Prefer a provider-native
> stateful protocol only when it is the selected policy, its capability is
> advertised, and the route can guarantee provider/model/account affinity.
> Provider-specific Chat replay is opt-in evidence, not an automatic upgrade;
> otherwise use ordinary Chat Completions.

Protocol selection must use `GET /v1/capabilities`. Clients must not infer support
from a model-name prefix or silently translate one protocol into another.

## Endpoints

| Endpoint | Purpose |
|---|---|
| `POST /v1/chat/completions` | Portable OpenAI-compatible baseline and universal fallback |
| `POST /v1/responses` | Native OpenAI/xAI/Muse stateful inference |
| `POST /v1/messages` | Native Anthropic Messages inference |
| `GET /v1/capabilities` | Credential-aware protocol and continuity discovery |

Native endpoints rewrite only the selected `model`. Protocol-specific request
items, response bodies, and SSE events are relayed without Chat translation.

## Preferred protocol by provider and model family

| Provider / model family | Preferred protocol | Continuity contract | Fallback | Rationale |
|---|---|---|---|---|
| OpenAI reasoning models, including GPT-5.x | Chat Completions | visible transcript | capability-gated Responses as an explicit experimental cohort | Chat is the completed comparable baseline; Responses can retain provider reasoning items but must win a completed cohort before promotion |
| xAI Grok models that advertise Responses | Chat Completions | visible transcript | capability-gated Responses as an explicit experimental cohort | Chat is the completed baseline; the planned Responses cohort will test whether native state improves long tool loops |
| Muse Spark models | Responses | `previous_response_id` and `function_call_output` | Chat Completions | Benchmark evidence shows material improvement from retained reasoning continuity |
| Anthropic Claude/Opus/Fable with a direct API-key route | Chat Completions adapter | visible transcript | capability-gated Anthropic Messages as an explicit experimental cohort | Chat is the completed baseline; Messages preserves signed thinking blocks but must be measured before promotion |
| Anthropic Claude/Opus/Fable via the local CLI-proxy OAuth route | Anthropic Messages | replay signed `thinking`/`redacted_thinking`, `tool_use`, and `tool_result` blocks unchanged | Chat Completions adapter | The CLI-proxy route is Claude's native structured protocol; Chat translation can discard signed thinking blocks |
| OpenAI Codex OAuth / xAI Grok Build OAuth via the local CLI proxy | Responses (stateless) | replay prior output items (including reasoning items) in `input`; `previous_response_id` is rejected — the CLI proxy is stateless | Chat Completions | The CLI proxy exposes native Responses and preserves provider reasoning items on replay, but holds no server-side session state |
| Kimi K3 and compatible Kimi thinking models | Ordinary Chat Completions | visible transcript | Chat with capability-gated `reasoning_content` replay as an explicit experimental mode | On STRAT-50 v0.2, ordinary Chat scored 14/50 versus 12/50 with replay, while using fewer tokens; fidelity support remains available but is not the empirical default |
| Z.AI GLM thinking models | Chat Completions with `reasoning_content` replay | preserve the complete assistant message, including `reasoning_content` and `tool_calls` | ordinary Chat Completions | GLM returns `reasoning_content` and accepts full-message replay (verified live) — the same stateless contract as Kimi |
| MiniMax-M4-AS in OpenCode | Anthropic Messages | visible transcript | MiniMax API Platform | Chat Completions returns 2013. Core sends the concrete model to `/anthropic/v1/messages` and keeps the account key server-side. |
| MiniMax models other than M4-AS and other OpenAI-compatible models without advertised native state | Chat Completions | visible transcript only (MiniMax inlines `<think>` in `content`, so ordinary transcript replay already preserves it) | ordinary Chat Completions | Do not claim stateful reasoning without a provider contract and verified route |
| Other OAuth/CLI adapters | Chat Completions unless native support is explicitly advertised | adapter-defined | Chat Completions | Subscription OAuth credentials are not automatically valid native API credentials |

This table is a policy default, not proof that the preferred protocol always
scores better. Each model/protocol pair remains a separate benchmark cohort.

## Capability discovery

`GET /v1/capabilities` reports each visible model or chain and its provider
entries. Relevant fields include:

- `chat_completions`
- `responses`
- `anthropic_messages`
- `previous_response_id`
- `reasoning_content_replay`
- `thinking_blocks_replay`
- `native_function_tools`
- `currently_available`

Protocol support and health are distinct:

- a configured capability remains visible while an account is temporarily in
  cooldown;
- `currently_available` reports whether at least one matching account is healthy;
- stateful continuity flags (`previous_response_id`, `thinking_blocks_replay`)
  are cleared unless the route guarantees singleton provider/model/account
  affinity. `reasoning_content_replay` is exempt: it is stateless — the client
  replays the reasoning field inside each Chat request — so it needs no account
  affinity and stays set whenever the route is otherwise usable.

A client should select a protocol in this order:

1. Fetch capabilities for the exact requested model or chain.
2. For a stateful native session, require all three signals: the endpoint
   capability, `currently_available`, and its protocol-specific continuity flag.
   Responses requires `responses` plus `previous_response_id`; Anthropic Messages
   requires `anthropic_messages` plus `thinking_blocks_replay`. If the endpoint is
   available but its continuity flag is false, it may be used only as an
   explicitly stateless cohort; do not start a session that expects continuation.
3. For Kimi, use ordinary Chat Completions by default even when
   `reasoning_content_replay` is advertised. Enable replay only for an explicitly
   selected, separately labelled experimental cohort; that cohort must require
   the capability and preserve the complete assistant message on every subsequent
   tool turn.
4. Otherwise use ordinary Chat Completions.
5. If the preferred route is temporarily unavailable, either wait according to
   `Retry-After` or start a separately labelled Chat fallback session. Never move
   an existing stateful continuation to another provider, model, or account.

## Stateful affinity and fail-closed behavior

Only `previous_response_id` references upstream server-side state: the response
object lives on the provider account that produced it. A request carrying it is
accepted only when routing resolves to:

- one chain entry;
- one configured account;
- one currently resolved account.

If affinity cannot be guaranteed, the proxy returns
`stateful_affinity_required` rather than replaying state against a different
provider or account.

Everything else a client sends is client-side replay and is **not** gated:
`function_call_output` and reasoning items in `input`, signed `thinking` /
`redacted_thinking` blocks, and `tool_result` blocks all travel with the
request, so the ordered chain failover serves them like a fresh turn. A
multi-entry chain such as `builtin/assistant` therefore keeps working across
tool turns. Provider-bound items replayed to a different provider fail upstream
as an ordinary error for that entry, not as a proxy-level conflict.

A Chat fallback is a **new session**. It must not be presented as continuation of
a native Responses or Messages session.

## Client responsibilities

### Responses clients

- retain the returned response ID;
- send it as `previous_response_id`;
- return tool results as `function_call_output` with the original call ID;
- do not rebuild a parallel Chat transcript and call it equivalent.

### Anthropic Messages clients

- retain signed `thinking` and `redacted_thinking` blocks unchanged;
- preserve their order relative to `tool_use` blocks;
- return matching `tool_result` blocks;
- do not convert thinking blocks to plain assistant text.

### Kimi Chat clients

- default to ordinary Chat transcript continuity (`content` and `tool_calls`)
  without replaying `reasoning_content`, even when replay is advertised;
- enable `reasoning_content` replay only through an explicit experimental-cohort
  configuration, never by capability discovery alone;
- in that replay cohort, retain and replay `reasoning_content`, `content`, and
  `tool_calls` unchanged in the complete assistant message;
- keep replay capability-gated so unrelated models do not receive synthetic
  fields.

## Benchmark methodology

Wire protocol is part of cohort identity. Results may be compared, but must not
be silently merged when any of these differ:

- endpoint (`chat/completions`, `responses`, or `messages`);
- reasoning continuity policy;
- provider/model/account affinity policy;
- request shape and sampling policy;
- harness commit.

Every cohort should record:

- exact model ID and provider;
- protocol and native/adapted status;
- capability snapshot;
- harness and benchmark SHAs;
- panel hash and proof budget;
- request-shape policy;
- valid terminal verdicts, infrastructure retries, tokens, and requests.

Chat Completions remains the portable leaderboard baseline. A model's recommended
integration is the highest-scoring completed comparable cohort, not automatically
the most stateful protocol. Native-stateful and replay cohorts remain available as
separate evidence even when they lose. A gain can reflect both better continuity
and greater effective budget utilization, so report score and cost together.

## Current evidence and planned evaluations

Observed evidence motivating this architecture:

- Muse Spark Chat and Responses produced materially different solve rates and
  token use on the same frozen STRAT-50 panel.
- Grok Chat failures were dominated by repetition and absent Lean submissions,
  motivating a separate Responses ablation rather than rewriting its Chat score.
- Kimi responses already contained `reasoning_content`; the client was dropping
  it before later tool turns. Preserving it was protocol-faithful but did not
  improve this benchmark: ordinary Chat scored 14/50 at 1,595,122 tokens, while
  replay scored 12/50 at 1,868,907 tokens. Ordinary Chat therefore remains the
  recommended Kimi integration for this measured workload.
- Anthropic's Chat adapter cannot faithfully expose every signed native thinking
  block, motivating a separate Messages cohort.

Ordered evaluation roadmap:

1. Keep Chat Completions cohorts as the common baseline.
2. Retain ordinary Chat as the Kimi K3 winner; keep the completed
   `reasoning_content` replay cohort as a separately labelled negative ablation.
3. Run Grok via native xAI Responses after capability and affinity probes.
4. Run Claude Opus via native Anthropic Messages with thinking-block replay.
5. Run GPT-5.6 Sol via native Responses.
6. Consider GLM/MiniMax native-state experiments only when their provider contract
   advertises a real continuity mechanism.

Each lane requires an actual-shape preflight, native tool-call probe,
verifier-backed Lean canary, separate provenance, and infrastructure-invalid
retry exclusion before a full cohort is launched.

## Direct custom-provider models

A request names either a saved chain (`builtin/smart`, `infistar-neon`, …) or a
`provider/model` id. A named model is never rewritten to another model: only a
chain may fall back across models.

The one exception is a custom (DB-configured, OpenAI-compatible) provider's
model that is the **first target of a saved chain**. A request for
`infistar/gemini-4-neon` runs on the first such chain (by id) instead of a
one-target route, so the fallback its operator saved behind it (for example
Codex `gpt-6.1-sol`) applies to missions that name the model directly. The
chain's first target must be that exact model, on the same provider account
the direct route resolves or under the same provider name
(`OrbCore.ProxyModelRouting.customModelChain?`). Built-in providers
(`openai/…`, `anthropic/…`, `google/…`) never match, and a custom model that
appears only later in some chain keeps its one-target route.

To give a flaky custom model a fallback, save a chain whose first entry is
that model, and set its `first_byte_timeout_secs` (see
[pacing](#provider-rate-limit-and-concurrency-pacing)) so a silent gateway
can hand over to the next target. On a streamed request this is one deadline
from dispatch through first useful model output. A quick HTTP 200 followed by
SSE comments, pings or role-only events still consumes that budget. A burst
containing the full answer is valid. For a buffered request the same setting
bounds the whole reply. Choose it from observed healthy times for that model.

### Measuring fallback attempts

`GET /api/ai/proxy/health` includes up to 50 finished upstream attempts in
`recent_attempts`. For example, query `?attempt_model=gemini-4-neon`, then
use `?attempt_request_id=<request_id>` to see every retained attempt on that
request, ordered by `attempt_index` when reconstructing the sequence.
`upstream_request_id` is the provider's identifier for one attempt.

* `head_ms`, `first_output_ms` and `total_ms` are elapsed times from attempt
  start. Subtract the first two to measure silence after headers. A null
  means the milestone was unobserved, including on buffered transports.
* `keepalive_frames` counts upstream keepalive frames before useful output.
  A 200 with heartbeats, a null first-output time and an idle timeout
  identifies a backend that accepted the stream but never produced output.
* Use the logical request outcomes for success rates. Use attempt status,
  HTTP status, model and provider request ID to diagnose failed attempts
  hidden by a successful fallback. These observations cannot establish the
  provider's queue time, internal retries, cache hit or final charge.

## Context limits and automatic compaction

MiniMax-M4 requires adaptive thinking. For MiniMax chat completions, Core omits
`reasoning_effort: "none"` after selecting M4, including during OpenCode checkpoint
creation and retries. The summary still uses `tool_choice: "none"`. Each fallback
starts from the original guarded body so other models retain their own settings.

Core resolves the combined context window and maximum completion for each model and supplies them to OpenCode and Pi at launch. An explicit route or account limit takes precedence over endpoint discovery. A missing field falls back independently to the exact provider/model default, then the harness fallback. A fallback chain advertises the smallest limits among its eligible targets. The maximum completion describes provider capability. Each harness reserves space for the next reply using its own compaction policy.

| Endpoint and model | Context tokens | Maximum completion tokens | Evidence |
| --- | ---: | ---: | --- |
| Infistar Gemini 4 Neon | 1,048,576 | 65,536 | Orb operator account configuration, December 9, 2026 |
| Infistar Gemini 4 Carbon | 200,000 | 32,000 | Provisional Orb fallback. The authenticated endpoint returned the model ID with no numeric limits. |
| Surplus Intelligence Gemini 4 Neon | 1,048,576 | 65,536 | Endpoint discovery, December 9, 2026 |
| Surplus Intelligence Gemini 4 Carbon | 1,048,576 | 524,288 | Endpoint discovery, December 9, 2026 |

Surplus advertises the context in `context_length` and the maximum completion in `top_provider.max_completion_tokens`. Read the gateway that will serve the request. Google documents a unified Carbon context, and Infistar documents endpoint-dependent capabilities. [Surplus model list](https://api.surplusintelligence.ai/v1/models) · [Infistar models API](https://doc.infistar.ai/en/api-reference/models) · [Google Carbon model limits](https://docs.cloud.google.com/gemini/platform/models/gemini/4-carbon)

An automatic summary starts a recovery attempt. Its own small token count cannot prove that the ordinary conversation now fits. The first ordinary model request after a checkpoint must use the reduced context. If it is already over budget, the adapter may reuse the durable checkpoint and retained tool exchanges once without another summarization inference. If the rebuilt context still exceeds the budget, stop the turn and surface the context error. A successful ordinary request below budget rearms compaction for later conversation growth. Recovering a session must preserve this decision. The transcript presents the compaction as activity with an expandable summary.

The regression case has a 200,000-token Carbon window. Ordinary steps after compaction reported 226,489, 229,194 and 231,542 tokens, including cached input. Replaying these observations must admit at most one automatic summarization inference for the episode, including across restart. A separate replay must allow another compaction after a successful ordinary request and subsequent growth.

## Turn-level recovery

When a harness turn still fails, Core's one classifier
(`OrbCore.RemoteDispatch.classifyTransientTurnFailureText?`, shared by
Core-hosted turns and remote node jobs for every harness) reads the typed
error code in the harness's error text, never phrases
([specs/typed-errors.md](specs/typed-errors.md)): the `[orb:<code>]` tag the
proxy adds to every error message whose body names a registered code, the
error JSON's code fields, or else the HTTP status (503/504/529 is
`provider_unavailable`). `stream_incomplete`, `idle_timeout`,
`provider_unavailable` (`server_unavailable`, `model_cooldown`,
`overloaded_error`) and `harness_exited` (Pi ending before its final
`agent_end`) arm a durable retry continuation, at most twice per user
message, after 20 s and 40 s (`verifyTransientTurnRecovery`). Registered
permanent codes (`no_provider_for_model`, `skipped_configuration`,
`context_length_exceeded`, `client_or_auth_error`, `out_of_credit`,
`no_cyber_access_account`, …) are not retried. The registry and its test
vectors are `shared/orb-spec/fixtures/error-classes.json`.

## Mid-stream contract (`/v1/chat/completions`, streaming)

This is the canonical contract for what the router does after a stream's
headers were sent. Regression coverage lives in
`lean/OrbCore/OrbCore/ProxyRoutingTests.lean`.

1. **First output.** A configured per-model startup deadline stays active
   after the upstream headers arrive until a recognized model delta. This
   milestone is independent of the client commitment boundary below.
2. **Idleness is measured on raw upstream bytes**, before SSE translation:
   keepalive comments, thought-only events and partial lines count as
   activity even when the translator emits nothing for them.
3. **Idle limit** per provider: `PROXY_STREAM_IDLE_TIMEOUT_SECS_<PROVIDER>`,
   else 180 s for `google`/`gemini`/`antigravity`/`xai`
   (`PROXY_REASONING_STREAM_IDLE_SECS`) and 60 s for others
   (`PROXY_STREAM_IDLE_TIMEOUT_SECS`). It adapts up to 1.5x the p95 of the
   longest pauses seen in recent healthy streams of the same model, never above
   `PROXY_STREAM_IDLE_CEILING_SECS` (300 s).
4. **Keepalives.** During any silence toward the client the router sends
   `: keepalive\n\n` SSE comments every `PROXY_SSE_KEEPALIVE_SECS` (15 s),
   timed from the last byte the client received, and only between complete
   events (`\n\n` or `\r\n\r\n`), never inside one. Each keepalive and each
   upstream chunk also refreshes the mission's proxy liveness, so harness
   output-idle watchdogs (OpenCode: `PROXY_STREAM_RECENT`) do not kill a
   turn the router is still legitimately waiting on.
5. **Commitment.** A stream is committed once the client received answer
   text (`delta.content` non-empty), a legacy `function_call`, audio, or a
   complete tool call. A tool-call prefix whose JSON arguments are incomplete
   does not commit. Role-only, reasoning-only and keepalive chunks do not
   commit.
6. **Stall before commitment: transparent replay.** The stalled upstream
   is dropped and the same request is re-routed, at most
   `PROXY_MID_STREAM_STALL_RETRIES` (2) times: first to the same provider for
   warm-cache continuity, then to the next chain target when its context
   limit admits the request. When a configured first-output deadline expires,
   a context-compatible alternate takes precedence over that same-provider
   retry. Startup failover shares the remaining request startup budget.
   Provider-bound reasoning (OpenAI encrypted
   reasoning and Anthropic signed thinking) is stripped only on that target
   change. The proxy buffers the uncommitted prefix, so two attempts cannot
   mix and no tool call can be delivered twice. Keepalives continue while the
   replay waits.
7. **Stall after commitment: clean tool-call close.** If at least one
   complete tool call was received, the proxy closes at the last complete
   tool-call boundary with a normal tool-call finish and drops only the
   unfinished tail. A complete `choices` frame with nonempty `delta.content`
   reaches the client without waiting for upstream completion. Once that text
   is visible, a cut cannot replay the attempt: without a complete tool call
   the client receives an incomplete stream. Before commitment, exhausted
   recovery ends with `upstream_stream_error`.
8. **Core recovery.** A remote turn that failed with `upstream_stalled` or
   `upstream_stream_error` is a Transport failure: the first auto-resume is
   sent after 10 s, later ones back off as for other transport failures.
9. **Hedging** (opt-in, `PROXY_HEDGE_CHAINS=chain=target`): a stream that
   has not produced first content after an adaptive delay (p75 of recent
   first-content times, clamped to `PROXY_HEDGE_MIN_SECS`..`PROXY_HEDGE_MAX_SECS`)
   is also sent to `target`; the first successful response wins and the
   other request is dropped. Hedging can change which model answers, so it is
   never on by default.

## Provider rate-limit and concurrency pacing

Custom and OpenAI-compatible gateways often enforce both an account-wide
request-per-minute (RPM) budget and tighter per-model concurrency or RPM/TPM
quotas (for example LiteLLM gateways returning `x-litellm-key-rpm-limit` alongside
upstream `x-ratelimit-*` headers). Orb models, learns, and enforces these limits
directly in the proxy router (`src/ai_providers.rs`, `src/provider_health.rs`,
`src/api/proxy.rs`):

1. **Configured metadata (`POST` / `PUT /api/ai/providers`).**
   - Account level (`AIProvider`): optional `rpm_limit` (`1..=100_000`) and
     `max_concurrency` (`1..=1024`).
   - Per-model level (`CustomModel`): optional `rpm_limit` (`1..=100_000`),
     `tpm_limit` (`> 0`), and `max_concurrency` (`1..=1024`).
   - Per-model `first_byte_timeout_secs` (`5..=3600`) is not a pacing limit: it is
     a streaming startup deadline through first useful output (or a whole-reply
     deadline on buffered calls). When it passes, the attempt
     ends as `upstream_idle_timeout` and the chain moves to its next target. Unset
     keeps the proxy defaults (20 min shared pre-head budget for streamed calls,
     10 min for non-streamed ones). Use it for a provider that sometimes stays
     silent for minutes, and never leave such a provider alone in a chain.
   - A `429` whose head took 60 s or more, with no `Retry-After` and no quota or
     cooldown wording, is scored as a transient server failure rather than a rate
     limit: the account is not cooled down at once and the chain may fail over.
   - Each row of `proxy_outcomes` keeps the provider's own request id
     (`upstream_request_id`, from `x-request-id`, `request-id`,
     `x-oneapi-request-id`, `openai-request-id`, `x-amzn-requestid` or `cf-ray`)
     so a slow or failed request can be reported to the provider.
   - `GET /api/model-routing/chains/:id/resolve` surfaces both the account-level
     and resolved per-model caps on each chain entry.
2. **Automatic header learning.**
   - Every response from OpenAI, Custom, and OpenAI-compatible providers parses
     `x-ratelimit-limit-{requests,tokens}`,
     `x-ratelimit-remaining-{requests,tokens}`,
     `x-ratelimit-reset-{requests,tokens}`, and `x-litellm-key-rpm-limit`.
   - When `x-litellm-key-rpm-limit` is present, `RateLimitSnapshot.key_rpm_limit`
     is persisted across subsequent snapshots on that account and acts as the
     effective account RPM ceiling whenever an explicit `AIProvider.rpm_limit` is
     not configured.
3. **Proactive waterfall spillover & pacing (`pace_configured_entry_limits`).**
   - **Concurrency gates:** Per-model (`model_max_concurrency`) and per-account
     (`max_concurrency`) permits are held for the full lifetime of the upstream
     request, including SSE stream delivery (`with_concurrency_permit`). When a
     slot is busy and a later routable entry exists in the fallback chain, the
     router waits at most `PROXY_CUSTOM_SPILLOVER_WAIT_MS` (default `500 ms`)
     before spilling over to the next entry **without** marking the saturated
     account degraded or cooling it down. When no fallback entry remains, the
     request queues in FIFO order up to the upstream request timeout.
   - **Sliding 60 s RPM windows:** Separate 60-second sliding windows track
     account-wide (`rpm_limit` or learned `key_rpm_limit`) and per-model
     (`model_rpm_limit`) admissions. If a burst exceeds the window and another
     chain entry can serve immediately (different model on a per-model cap, or
     different account on an account cap), the router spills over after
     `PROXY_CUSTOM_SPILLOVER_WAIT_MS`; otherwise, when the next slot opens
     within `PROXY_RPM_MAX_PACE_WAIT_MS` (default `15_000 ms`), the router
     smoothly paces the request instead of triggering an upstream `429`.
