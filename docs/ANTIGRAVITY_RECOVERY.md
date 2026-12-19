# Antigravity recovery

A remote node process may exit zero while Antigravity's final result reports a
stream interruption or HTTP 503. The native result, not the process exit code,
decides whether the turn finished. An intentional pause remains a pause. Both
local Orb and remote Core observers share the transient-error classifier.
Recoverable native result errors no longer trigger immediate process
cancellation while the CLI may still retry. A later SUCCESS clears the previous
attempt's error. Authentication/identity failures
and the no-progress startup timeout retain their cancellation safeguards.

A response exceeding the provider output-token limit uses the same bounded
recovery path, with an instruction to keep responses short, move large output to
workspace files, and avoid duplicating running tasks. This cannot increase or
eliminate the provider's response-length limit.

Core owns recovery, including when Orb is closed. It keeps the native conversation
and remote placement, waits for the old job to terminate, then uses the existing
fenced continuation path. The prompt asks the agent to inspect existing work and
background tasks before proceeding; it does not resubmit the original task.
This preserves conversational state, but cannot guarantee exactly-once execution
of arbitrary external tools: the agent must reconcile their results before retrying.

## Hosted recovery policy

Core's typed transient gate R28 permits two recoveries for one instruction,
after 20 and 40 seconds. Permanent errors take precedence over HTTP status.
The circuit breaker requires intervention on the third cut. Do not retry
ambiguous submissions as fresh jobs. Reconcile the original job identity.

Antigravity admission shares one load snapshot and reservation lock across
Core, nodes and local grants. Usage older than the existing freshness
interval is refreshed through the provider's shared probe before that lock.
A reset is a reason to check capacity again. All applicable windows on one
login must clear, and one eligible login suffices. Unknown deadlines and
invalid sign-ins cannot supply a wake time.

An ordinary remote instruction refused before submission can be held intact.
A 429 after launch instead uses a reconciliation prompt. Both use the durable
continuation table with the reason Waiting for Antigravity quota. A scheduler
claim denied before submission can move to a later reset without using up
its transient transport attempts. A side question, native goal claim or
handoff cannot be converted into a fresh user instruction. Local-login
clients own their own process and are outside Core's quota wait queue.

Authentication, policy and budget denials with explicit intervention codes
and a Codex process crash stop automatic dispatch. After review a user can
resume the existing session. See [typed errors](specs/typed-errors.md)
and [mission dependencies](specs/mission-dependencies.md).

### Waiting and follow-ups

A preflight wait retains the original instruction. Its launch owns the transcript
entry, so a scheduler wake does not create a second user message. A waiting
child keeps its parent watch armed. Later messages stay queued behind the wait.
An explicit resume during that wait returns HTTP 409.

Core allows ten quota rechecks per wake-up, tracked separately from transport
retries. A mission deadline takes priority. After a provider response, quota
failovers and waits share a budget of eight per user instruction. Reservations
belong to a specific job or local generation, so cleanup from an older turn
cannot release a replacement.

## Incident evidence (2026-10-09)

- `85cce150-8b72-4a5f-be57-61aea8043104` on `old-agent`: native
  stream interruptions and `UNAVAILABLE (503)` appeared alongside intentional
  pauses. Earlier automatic resumes were already present, but were presented
  as quota recovery and could reset their backoff after a single large response.
- `3d921fb4-c533-4b37-8a8b-ab9dc0dc3c3b` on `ashur`, job
  `5bbb0be9-e528-4cef-ab77-1bcde1f8bd59`: the native result reported
  `Your previous response was cut off because it exceeded the output token limit`
  and `Retries remaining: 3`; the node receipt was `cancelled`. The old observer
  cancelled on any Antigravity result error, including this recoverable case.

These are distinct from operator cancellation and from exhausted subscription
allowances. The provider may still truncate a response; recovery must not turn
that event into permanent failure or restart work that is already running.
