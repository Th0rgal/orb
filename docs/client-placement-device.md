# Which device runs a client mission

A mission started on a client (Orb desktop, or the Android phone's SideSystem
`orb-locald`) is client-placed: Core never runs it, the device that started it
does. Every client used to show such a mission as its own ("This computer"),
so a mission run on the phone appeared on the desktop as running there.

## Record

Core keeps `placement_kind = "client"`; its reconcile, dispatch and transfer
rules compare that value exactly, so the device is not packed into it. The
device is recorded in the mission's tags:

- `client-device:<machine id>`: the `orb-locald` machine id
  (`local_machine_identity`), which `orb-locald` already sends as
  `origin.client_id` on `POST /api/control/local-origins`. Core adds the tag
  when it stores the mission, and replaces it when a machine transfer moves
  the mission to another client (removes it when it moves to Core or a node).
- `client-device-label:<label>`: how other devices name it. The client puts it
  in the launch draft's tags (desktop: "Mac", "Linux computer"; Android: the
  phone model, or "Phone"), `orb-locald` forwards it with the folder tags, and
  Core keeps the first one, trimmed, without control characters, at most 64
  characters. A machine transfer to a client records the label that client
  sends with `activate` (`client_label`), so the conversation keeps a name on
  other devices after moving back from a node.

A conversation that a machine transfer moves off this computer loses its local
binding (`releaseMovedAwayBinding` → `local_binding_set` with `binding: null`):
otherwise the binding would still make it "This computer" and a later agent
transfer would bind its fork here. `placement:client` follows the placement.

Clients also read a device id from `placement_kind = "client:<id>"`, so either
form works if Core ever stores it there.

## Display

One helper set, with the same names on desktop (`orb/src/missionTree.ts`) and
Android (`OrbRow` in `OrbCore.kt`):

- `clientPlacementDevice(mission)`: the device id and label, or none for a
  mission that does not run on a client.
- `isOnThisDevice(mission, thisDeviceId, hasLocalBinding)`: true when this
  device holds the mission's local binding, or the recorded id equals this
  device's machine id (case-insensitive).
- `clientMachineLabel(...)`: "This computer" (or the platform's word) when it
  runs here, else the stored label, else "Another device".

Missions stored before the tag (bare `client`) count as this device's only
when it holds their local binding. A mission that does not run here is not
run locally: the desktop machine chip, Inbox machine, machine menu and fork
menu name that device (forks are offered on the server), and sending a
follow-up says to open Orb on that device. The file browser still never sends
a client mission's paths to Core. iOS never runs client missions and always names the
device.

Cases: `shared/orb-spec/fixtures/client-placement-device.json`, checked by
`orb/tests/client-placement-device.test.ts`, `OrbClientPlacementDeviceTest`
(Android) and `ClientPlacementDeviceTests` (iOS).

### Merging local history with Core's events

A mission running here has two records of its conversation: orb-locald's
local-origin history (every user message and final reply, but no tool rows,
no hidden prompts such as "Resumed after interruption", and no Core id on
replies) and Core's event stream (sequence-ordered, possibly a window, and
missing what the local run has not synced yet). `reconcileLocalOriginEvents`
(`orb/src/mission/MissionView.tsx`) is the only place they meet:

- Both lists are already in the order things happened; the merge keeps both
  orders and never sorts by timestamp.
- A local row is aligned to the next Core row with the same message id, or,
  without an id, the same role and text, never past a Core row carrying
  another local row's id. The aligned Core row is shown, so later live
  replays dedupe against Core's identity.
- Rows only one side holds stay between the same aligned neighbours; Core-only
  rows (tool calls, the resume prompt) follow the gap's last local user
  message. Nothing is appended after the newest local row, and a message id
  is shown once.

Regression (mission "Relay", 2026-12-10): an interrupted turn's resume prompt
and reply were recorded by Core before the next user message, but the old
merge appended Core's rows after the last local id it recognised, showing the
reply again below the newer message. `orb/tests/client-transcript-delivery.test.ts`
replays it. Android shows the local history alone for its own SideSystem runs
and does not merge with Core, so it has no counterpart.

### Reconnecting a local conversation fork

Desktop transcript edits, Inbox edits, and agent transfers use the same local fork
binding flow. Opening an older unbound fork retries the same operation. Core
must identify the caller as owner of both missions, name this device on both,
and confirm the direct fork, project, and shared workspace. The immediate
parent must already have a native binding on this computer. The child inherits
the parent's local directory and launch settings, starts with a fresh session,
and uses its own backend and model. A different harness must be installed locally.
An existing child binding wins. Reconnecting neither sends a message nor alters
a draft. A different device, a participant, or an unverified fork cannot acquire
the workspace through this operation.

Android SideSystem launches follow-ups through its local run RPC and does not
look up this desktop binding. A phone cannot reconnect a laptop workspace.

### Moving a running desktop conversation

For both light and workspace moves, stop the local process without cancelling
wakeups. Once polling confirms exit, reconcile through the native owner, which
matches the saved run ID and generation with Core before delivering output and
settling the run. A concurrent completion may already have settled it. If Core
still reports active work or a nonterminal execution, keep the conversation
on its source and allow retry without issuing prepare.
