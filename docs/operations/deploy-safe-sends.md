# A deploy never loses or half-sends a message

On 2 Dec 2026 a follow-up reached prod Core at 07:08:29 UTC, one second before
`orb-deploy` restarted it. Core recorded the `user_message`, then exited about
two seconds later while the handler was still dispatching the turn: Core's
`SIGTERM` drain waited for local harnesses but not for HTTP handlers. The
mission stayed `awaiting_user`, the key stayed reserved (a retry got
`409 message_outcome_uncertain`), and the desktop showed nginx's raw
`502 Bad Gateway` page.

Three layers now make a restart safe. Each one alone closes part of the gap.

## 1. Core drains writes before it stops (`lean/OrbCore/OrbCore/Control.lean`)

On `SIGTERM` Core closes its listening socket at once, so new connections are
refused and nginx answers `502` immediately, then waits up to 60 s
(`awaitInFlightWrites`) for every `/api/` write it already accepted
(`inFlightWrites`, counted in `dispatchCountingWrites`) before it drains
harnesses and closes its stores. Reads, streams and the model proxy (`/v1/`)
are not counted. A write is answered completely or not at all.

Chosen over the alternatives:

- **nginx retries** (`proxy_next_upstream`) cannot wait: with one upstream it
  fails at once, and the nginx sites are not in git
  (`/etc/nginx/sites-enabled/agent-backend.thomas.md`, `orbcore.thomas.md`, ...).
  Nothing changes there.
- **systemd socket activation** would keep the port open across the restart,
  but needs Core to adopt an inherited listener and new units. Not worth it
  while clients retry (layer 3) and the gap is a few seconds.

## 2. Startup settles what a dead process left open (`recoverMessagesLostToRestart`)

Before the first request is served, Core looks at every keyed follow-up
(`POST /api/control/message` with `client_message_id`) whose idempotency slot
is still `in_progress` from a previous process, reserved in the 10 minutes
before this start (`recoverMessagesWindowSecs`; an older open key belongs to a
send that already failed in front of its user):

| What the dead process left | What startup does |
| --- | --- |
| The message is in the follow-up queue | Commit the receipt (`queued: true`); the pump delivers it |
| `user_message` recorded, a remote job created at or after it | Commit the receipt; the turn exists |
| `user_message` recorded on a remote mission, no job | Queue it (`restart_recovery`) and commit `queued: true`; `tickRemoteFollowupPump` dispatches it once and does not repeat the transcript entry |
| Nothing recorded, or a Core-host/client mission | Release the key; the client's retry runs the send again |

A client retry with the same key then gets the committed receipt, never a
second turn. Test: `RST-01` in `lean/OrbCore/OrbCore/R18LivenessTests.lean`.

## 3. Clients re-post with the same key (desktop and Android)

A send retries for about 30 s with backoff (0.5, 1, 2, 3, 5 s ...) when Core is
away: a gateway status (502/503/504/522/524) whose body is the proxy's page or
empty, a refused connection, or `409 message_outcome_uncertain`. Core's own 5xx
(a refused remote dispatch, JSON body) is an answer and surfaces at once. Every
attempt carries the same `client_message_id` and `Idempotency-Key`. Meanwhile
the composer shows "Orb is restarting, retrying…"; after 30 s it fails in plain
words with Retry. A proxy's HTML page is never shown (`plainErrorDetail`).

- Desktop: `postWhileTurnRuns`, `isCoreRestarting`, `plainErrorDetail` in
  `orb/src/api.ts`; tests in `orb/tests/send-turn-running.test.ts` and
  `orb/tests/request-timeouts.test.ts` (502 twice then 200: sent once).
- Android: `OrbSendRetry` (applied to every `POST /api/control/message` in
  `OrbCore.request`), `OrbCore.coreRestarting`; tests in `OrbSendRetryTest`.
