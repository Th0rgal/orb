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
