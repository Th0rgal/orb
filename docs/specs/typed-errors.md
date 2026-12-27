# Typed errors: transient or permanent

**Rule.** Whether a failed turn is retried is decided by a typed error code, never by matching
phrases in the error text. One registry, one parser, one fixture:

| Piece | Where |
| --- | --- |
| Registry (code → transient reason or permanent) | `lean/Orb/ErrorCode.lean` |
| Parser of a harness's error text, body tagger | `lean/OrbCore/OrbCore/ErrorClass.lean` |
| Turn settlement (retry or fail) | `RemoteDispatch.classifyTransientTurnFailureText?` → `settleTransientTurnFailure` |
| Shared test vectors (registry, texts, tagged bodies) | `shared/orb-spec/fixtures/error-classes.json`, replayed by `orb-spec-runner --fixtures` |

## Why a tag

Every harness reports a provider failure to its driver as text: the OpenAI SDK (Pi, OpenCode) as
`"<status> <error.message>"`, or `"<status> <JSON of error>"` when `error` is a string; Claude
Code as `API Error: <status> <body>`; an SSE error frame by its message alone. A code in a JSON
field is lost when the SDK prints only the message. So the code also rides in the message as
`[orb:<code>]`:

- **Proxy responses.** Every `/v1/*` error response from Core whose `error` object names a
  registered code (`error.code` or `error.type`) gets `[orb:<code>]` put at the start of
  `error.message` (`tagProxyErrorResponse` in `Control.lean`). At the start, because harness
  drivers cut error text to 1000 characters. Orb's own `{"error":"<code>"}` bodies need no tag:
  the OpenAI SDK prints them as `<status> "<code>"`. Upstream bodies with unknown codes are left
  alone.
- **Stream cuts.** `streamCutErrorFrame` starts its message with `[orb:stream_incomplete]` or
  `[orb:upstream_idle_timeout]`.
- **Harness drivers.** The Pi driver's "ended before `agent_end`" error starts with
  `[orb:harness_exited]` (`Orb.Kernel.piRpcEndedBeforeAgentEnd`).
- **End to end.** `ProxyRoutingTests.piFailurePathsEndToEnd` runs each real failure (proxy cut,
  idle cut, pre-head 504, upstream 503 with no Orb code, Anthropic 529, Pi process death) through
  the text Pi reports, both Pi event parsers (Core host and node), and the classifier.

## Classification

`ErrorClass.classifyText?` reads, in order: `[orb:<code>]` tags; the error JSON's code fields
(`error.code`, `error` string, `error.type`, top-level `code`, a bare JSON string); and the HTTP
status at the head of the text (bare, or after `API Error:` / `unexpected status`). The first
registered code decides. With no registered code, status 502, 503, 504 or 529 means
`provider_unavailable` (a new-api gateway's "No available channel", Anthropic overloaded).
Anything else is not transient.

A phrase is never a code: "overloaded" or "no available channel" in prose with no status means
nothing. A number in prose is not a status.

## Adding a code

Add it to `Orb.ErrorCode.registry` and to `codes` in `error-classes.json` (the runner fails when
they differ), with a `text_cases` vector. A refusal that retrying cannot fix is `permanent`.

## History

Replaces the substring classifier from #1880/#2358, which matched `stream_incomplete`,
`overloaded`, `no available channel` and similar phrases anywhere in the text (Pi on Infistar,
30 Nov 2026).

## Harness killed by SIGKILL (exit 137)

On 22 December 2026 mission `0709299d` ran a Lean build inside an Antigravity
turn on a worker. The build printed millions of repeated warnings and the
harness buffered them. After 32 minutes the job reached its 8 GiB limit and the
kernel killed the harness (6.8 GiB), not the build (`lake`, 0.9 GiB). The node
reported a bare exit code, which matches no registered code, so Core failed the
goal without a retry.

- `RemoteDispatch.remoteExitError` tags a remote harness exit of 137 with
  `harness_out_of_memory` when the node recorded a cgroup OOM kill, otherwise
  with `harness_exited`. Both use the bounded R28 recovery (two retries per
  instruction). A cancelled job never reaches this path.
- The retry prompt tells the agent to check what the last command completed.
  After an OOM kill it also forbids running the same command unchanged, because
  the same command would reach the same limit.
- Other exit codes keep their policy. A tool that returns 137 *inside* a turn is
  not a process receipt. Codex process deaths are not retried automatically.

## Codex process exits during large tool reads

On 19 December 2026 a Codex process exited with status 101 after a large
file read. The final 64 KiB of a log can start inside a JSON string containing
tool data. That fragment is neither an error message nor evidence that a
command did or did not run.

- Keep at most 4096 tokens per tool output in managed Codex history using
  [tool_output_token_limit](https://learn.chatgpt.com/docs/config-file/config-reference).
  This bounds retained context. It cannot bound the subprocess's own memory.
  Preserve the job log and its authenticated offset-based pages.
- A failed Codex process with receipt 101, including a legacy node's bare
  exit receipt, interrupts the turn with reason `codex_exit_101`. Prefer the
  receipt to protocol errors, stderr and truncated log fragments. The
  transcript remains available for review. Cancellation still wins.
- Never infer replay safety from a quiet or incomplete transcript. Even a
  fully drained job log cannot establish whether a command produced effects
  just before the process died. Skip automatic retries and require review
  before manual resume. A command *inside* Codex returning 101 is not a
  process receipt. Other harnesses keep their existing failure policy.

Manual holds use blocked so that a timer cannot wake the mission before
review. Core recognizes explicit provider policy, hardware authentication
and budget denials before transient classification. Native denial messages
without a code are stop-only evidence. They never authorize account rotation.
Exit 101 uses the same scheduler hold while preserving the original session.
