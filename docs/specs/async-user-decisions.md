# Async user decisions

`request_user_decision` parks the calling mission on a choice. It returns a
pending receipt with the decision ID and `due_epoch`. The mission yields its turn
after receiving the receipt. Core binds the request to the authenticated mission,
its owner and its current run generation.

| Argument | Contract |
| --- | --- |
| `question` | Nonblank string shown in the unified queue |
| `options` | Nonempty array of distinct nonblank strings |
| `default_choice` | Exact member of `options` |
| `timeout_seconds` | Optional nonnegative integer, defaults to 300 |
| `reversible` | Boolean, defaults to true |

The effective preferences come from the mission owner's existing Inbox
`preferences` entry, with the global `default` entry supplying missing fields.
`decisionAutoMode` accepts `focus` and `afk` and defaults to `focus`.
`decisionTimeoutSeconds`, when present, overrides the tool timeout. Zero
makes a reversible choice due immediately. AFK mode makes reversible choices
due immediately even when a nonzero tool timeout was supplied. Core snapshots the effective settings
at creation and uses its own clock to calculate `due_epoch`. Autonomous decisions
record `afk` in AFK mode and `timeout` in Focus mode.

`PUT /api/approvals/decision-mode` requires administrator authentication and
a one-use signature from an enrolled approval device. The challenge binds the
HTTP method, request path, and exact body. The desktop bridge gets and signs
the challenge before sending the update.

## Queue and continuation

Store the pending decision payload on the existing `mission_continuations`
row. `GET /api/approvals/queue` projects the pending rows as `kind: "decision"`
items alongside existing items, with ID, mission ID, question, options,
default choice, deadline and reversibility. Use existing authenticated mission
access rules and require the owner or an authorized operator to submit a choice.
The answer goes through the approvals API and must name an exact option. An
answer requires an explicit choice, so bulk approval cannot resolve a decision.

| Pending decision and event | Outcome |
| --- | --- |
| Valid answer before `due_epoch` | Record the answer and make the existing continuation due immediately with that choice |
| Reversible, at or after `due_epoch` | Record the default and make the existing continuation due with `trigger_kind = 'decision_timeout'` |
| Irreversible, at or after `due_epoch`, with no valid answer | Keep the decision pending and the mission blocked on it |
| Irreversible, valid explicit answer at or after `due_epoch` | Record the answer and make the existing continuation due immediately |
| Invalid choice, stale generation, or already resolved | Reject without changing the decision |

A reversible answer at the deadline or later is rejected even if the scheduler
has yet to process the deadline. Core serializes the resolution against the
pending row, verifies the current generation and commits the selected choice,
continuation eligibility and autonomous log data atomically. The continuation
uses the existing launch claim and retry path. A turn still running at
resolution time hands off through that path after yielding. Retries preserve the
resolved choice and timestamp.

## Mission recap

Expose `autonomous_decisions` as an ordered array in mission metadata. Each
timeout resolution contributes one entry with `question`, `chosen`, `reason`
(`timeout` or `afk`) and `timestamp`. Derive the array from durable resolved
continuation data so the log survives Core restarts and launch retries. Human
answers and continuations dropped with `stale_run_generation` contribute no entries. Unresolved and older missions with no autonomous
choices return an empty array.

Include the array in `inbox-digest` input and its source revision. Surface the
entries as structured recap data so summary generation or caching cannot omit
them.

## Human Spec Card

Repository `Th0rgal/orb`, base `43c231008b8a4f85aa4d134725ab7b293decf938`,
covered file `lean/Orb/Spec.lean`.

- `userDecisionOutcome` models a single pending decision after authentication,
  generation checks and input validation. Choice membership and the Core clock
  determine eligibility.
- `irreversibleDecisionNeverAutonomous` covers all deadlines, defaults and
  offered choices. `userDecisionAnswerBeforeDue` covers any offered early
  answer. `userDecisionTimeoutAtDue` covers default selection on the deadline
  and at every later scheduler tick. Additional lemmas cover early ticks,
  unoffered choices, late reversible answers and explicit irreversible answers.
- Positive trace. A reversible decision offers “retry” and “pause”, defaults
  to “pause” and is due at epoch 100. An answer of “retry” at 99 resumes with
  “retry”. With no answer, a tick at 100 resumes with “pause”.
- Unchecked by this model. Persistence, authorization, claim and retry
  behavior, preference resolution and recap delivery. No mutations were tested.
- Runtime integration spans the queue and MCP handlers, the scheduler in
  `RemoteDispatch.lean`, Core dispatch wiring in `Control.lean`, and the digest
  in `ResourcesAndSystem.lean`. The mission metadata projection lives in
  `Store.lean`. The runtime accepts Core and remote placements. Client placement requires a
  durable client wakeup path before it can accept requests.
