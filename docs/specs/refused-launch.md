# Refused launches

A launch that Core refuses leaves nothing behind: no mission, no row in any
client, and no second attempt made by a transport on the user's behalf.

## Incident (30 Nov 2026)

One click on an Antigravity launch answered
`antigravity_vpn_unavailable:airvpn_device_in_use` and left three missions in
the sidebar. None of them existed in Core.

1. Core writes the mission row and appends its first `user_message` before it
   asks the node to run the turn. Both reach live clients at once: the event
   through the mission stream, the row through the list refresh that every
   `mission_presentation` hint triggers.
2. The dispatch was refused (the VPN route, see
   [account-vpn.md](account-vpn.md)). Core deleted the row without telling
   anyone. The desktop list is reconciled, never replaced, so a row that a
   later answer omits stays.
3. The refusal was answered `502`. `orb-locald` forwards a write that carries
   an `Idempotency-Key` to the next of its three origins on `429` and any
   `5xx` (`lean/OrbLocald/OrbLocald/CliMain.lean`). All three origins reach
   the same Core, and the refusal had released the key, so each forward
   created, announced and deleted another mission.

## Rules

**One rollback.** Every path that removes a mission whose creation did not
commit (create, fork, `/btw`, MCP `start_mission` / `consult_model`) calls
`discardUnbornMission` (`lean/OrbCore/OrbCore/Store.lean`). It deletes the
mission with its events and runs, then emits the same
`mission_presentation` / `mission_deleted` notice as an explicit delete, with
the owner so the frame is authorized after the row is gone.

**Removal is an event.** A client removes the row when it receives
`mission_deleted`, and keeps it out of a list answer that was requested
earlier. Desktop: `removedMissionId` in `orb/src/missionHierarchy.ts`, applied
in `App.tsx` and the sidebar tree. iOS and Android refresh their roster on the
same hint and do not yet remove the row on the event itself.

**A refusal keeps its answer.** A create that is refused after real work
(placement, track lease, auto-managed machine, dispatch) records the refusal
on its idempotency key (`refuseIdempotencySlot`, phase `refused`) instead of
releasing it. A repeat of the key within `idempotencyRefusalReplaySecs`
(10 s) gets the same status and body and does no work. After that the key
reserves a fresh attempt, so a person who retries the same draft later is not
stuck with an old refusal. Refusals do not survive a Core restart. Validation
errors (`400`) still release the key at once.

**A status that says who refused.** A launch refused by Core itself for an
account or VPN-route reason (`antigravity_*`, `native_*`) answers `409`, not a
gateway status. A node that rejects the job still answers `502`, and the
replay window above covers the forwards that follow. When the cause clears by
itself the body carries `message` in plain words and `retry_after_secs` next
to the `error` code, and the composer shows the message.

## Placeholder rows

While a desktop create runs, the sidebar shows a client placeholder
`pending:<launch view key>` (`OPTIMISTIC_MISSION_PREFIX`). It is not a
mission: Core never knows its id, and it opens only from the launch view that
made it.

### Incident (30 Nov 2026)

A `pending:79e29e5c-…` row sat in the sidebar, unclickable, with no mission in
Core. The order of events:

1. A create started and its placeholder joined the mission list.
2. A list refresh during the create wrote the whole list, placeholder
   included, to the sidebar cache (`~/.orb/ui-cache.sqlite3` through
   orb-locald, or IndexedDB `orb-cache-v1`).
3. The app quit before the create settled, or before a later refresh wrote
   the list again.
4. On the next start the cache was restored first. `reconcileMissionList` kept
   every `pending:` row through every answer, and `open` refused it because
   its launch view was gone.

### Rules

**A placeholder lives only as long as its create.** `create` registers the
placeholder with `trackOptimisticCreate` and settles it in `finally`.
`reconcileMissionList` keeps a `pending:` row only while it is registered; any
answer after that, partial or full, drops it. A success replaces it with the
real mission and a failure removes it, as before.

**The cache never holds a placeholder.** `sidebarCacheRows` is the one filter
for sidebar rows written to and read from the persistent cache: no
transcripts and no `pending:` rows. Reading through it removes rows that an
older build already wrote.

**A launch cannot stay "starting".** The create POST is `p0` and bounded by
`REQUEST_TIMEOUT_MS` (30 s). The checks before it (project, fleet capability,
Codex access, image staging) are GETs that can wait in the transport queue
behind a degraded link before their own deadline starts, so they run under
`launchDeadline` (`LAUNCH_CHECK_TIMEOUT_MS`, 45 s). Either timeout fails the
launch with `LAUNCH_TIMEOUT_MESSAGE`. The launch view shows it inline with
**Retry**, which resends the draft with the same `Idempotency-Key` and so
cannot make a second mission, and **Discard**, which returns to the composer
with the draft kept.

iOS and Android show no placeholder row in the mission list (the launch is
held by the new-mission composer), so they have nothing to strand.

## Tests

- `TurnOutcomeTests.lean`: a create whose dispatch the node rejects leaves no
  mission and no event, a repeat with the same key returns the same answer
  without reaching the node, and listeners receive `mission_deleted` after the
  `user_message`.
- `SelfTest.lean`: a refusal replays inside the window, the key reserves again
  after it, and a refusal without a reservation writes nothing.
- `orb/tests/mission-hierarchy.test.ts`, `orb/tests/launch.test.ts`: a partial
  list keeps the row, only `mission_deleted` names it for removal, and the
  composer shows Core's explanation.
- `orb/tests/optimistic-mission.test.ts`: a placeholder survives refreshes
  only while its create is in flight; create, persist, restart leaves no
  placeholder, including from a cache an older build wrote; a hung launch fails
  after the deadline with the Retry-is-safe message.
