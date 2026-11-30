# Archiving the source of a harness transfer

"Transfer to another agent" replaces a conversation (the **source**) with a fork
on another harness (the **destination**). This spec covers the last step:
archiving the source. The steps before it are in
[mission-transfer-ux.md](mission-transfer-ux.md).

## The failure (production, 30 Nov 2026)

Source `cd03d8bd` (Codex, remote node) was a long-lived coordinator: 215
descendant missions, live workers, and armed `child_mission_terminal`
(`notify-parent`) and time wake-ups. Transferring it to Antigravity went:

1. The client stops the source.
2. `POST /fork` creates the destination `e284b2f5` with
   `parent_mission_id = source` and tags `forked-from:`, `fork-of:`,
   `fork-workspace:`. It starts.
3. A worker child of the source completes.
4. Its `notify-parent` wake-up, still owned by the source, wakes the source
   (`active` again).
5. The client archives the source: `409 mission_running`. Every retry answers
   the same.

The archive walked the whole `parent_mission_id` tree and refused because (a)
the destination, stored as a child, was live, (b) worker children were live,
(c) the source had been re-woken. Had it not refused, it would have archived
the destination with the source.

## Rules

**T1. A transfer-archive names its successor.** The client sends
`POST /api/control/missions/:source/status` with
`{"status":"acknowledged","successor_mission_id":"<destination>"}`. Core
accepts the successor only if the caller may owner-mutate both missions, the
successor carries `fork-of:<source>` (a conversation fork; a side question is
not one), it is not archived, and both have the same owner. Otherwise nothing
changes:

| Answer | When |
| --- | --- |
| `400 successor_requires_archive` | `successor_mission_id` with a status other than `acknowledged` |
| `404 successor_not_found` | unknown successor, or one the caller cannot owner-mutate |
| `400 successor_not_fork` | the successor is not a `fork-of:` the source |
| `409 successor_archived` | the successor is archived |
| `403 successor_owner_mismatch` | different owners (reachable only by an unscoped legacy caller) |

**T2. A fork is a continuation, not a sub-task.** In a transfer-archive,
children tagged `fork-of:<their parent>` and everything below them are neither
archived with the source nor able to block it. Forks stay stored as children
of their source (`parent_mission_id`), which is what the sidebar, `forkSource`
and `forkLeaders` read on all three clients, so existing and new forks display
as before and old rows need no migration.

**T3. The successor takes over the coordinator role.** In the same transaction
as the archive:

- each direct child of the source that is still live moves under the successor
  (`parent_mission_id = successor`). Live means: it or a mission below it is
  `active`, `pending` or `waiting_background`, has an open run, or holds an
  armed wake-up. Forks of the source, archived children and children of another
  owner do not move;
- the source's armed `child_mission_terminal` wake-ups move to the successor
  with the successor's `run_generation`, so the new agent receives the
  completions of the workers it inherited. The earliest armed `time` wake-up
  moves too, unless the successor already holds one (a mission holds at most
  one). Other wake-ups (decisions, tethers, jobs) belong to the source's own
  runs and are revoked with it, as in any archive;
- the source records `superseded_by_mission_id = successor`.

Settled children stay under the source and are archived with it, as before. If
the archive is refused, none of this is kept.

**T4. A plain archive is unchanged.** Without `successor_mission_id` the rules
are exactly those before this spec: the whole tree, forks included, must be
stopped, and is archived together.

**T5. A refusal says what is running.** `409 mission_running` keeps its
`error` and `message` and adds `blocking_mission_ids` (at most 20),
`blocking_count` and `source_blocking`. This holds for plain archives too.

**T6. The client stops a re-woken source and retries once.** Before the
archive the client stops the source if it is running again. If Core still
answers `409 mission_running`, it stops the source again and repeats the
archive once. A second refusal is shown as text built from T5
(`transferArchiveRefusal`, cases in
`shared/orb-spec/fixtures/transfer-archive-refusal.json`), never as raw JSON.
"Retry archiving" runs the same sequence and never forks again.

**T7. Reopening the original ends the replacement.** Changing an archived
source back to a non-archived status clears a `superseded_by_mission_id` that
points at one of its own forks, so the conversation can be resumed and shows
in the sidebar again. Its workers and wake-ups stay with the successor.

## Where it lives

- Core: `setMissionStatusFromClientCascade` and `adoptTransferSuccessorUnlocked`
  (`lean/OrbCore/OrbCore/Store.lean`), `checkRemoteArchiveFenceUnlocked`
  (`RemoteDispatch.lean`), the status handler (`Control.lean`). The pure fence
  `Orb.LifecycleEffectFence.admitArchiveFence` and the kernel are unchanged.
- Test replaying the order above: `testTransferArchiveSuccessor`
  (`lean/OrbCore/OrbCore/R18LivenessTests.lean`).
- Desktop: `archiveReplacedSource`, `transferArchiveRefusal`
  (`orb/src/forkTransfer.ts`), `archiveMission(id, successorId)`
  (`orb/src/api.ts`); tests `orb/tests/transfer-archive.test.ts`.
- iOS: `OrbForkSheet.archiveReplacedSource` / `transferArchiveRefusal`.
  Android: `OrbHarnessTransfer.archiveReplacedSource` /
  `transferArchiveRefusal`. Both replay the shared fixture.

## Known gaps

- Clients learn a worker's new parent from the next mission list or read; Core
  sends no event for it. Until then a desktop that already listed the worker
  keeps it under the archived source.
- This replaces, for a transfer-archive, the older rule W2 of
  `orb/docs/specs/sidebar-hierarchy.md` that a fork retires the source's
  reminders: they now move to the successor.
- iOS and Android still archive right after the fork instead of waiting for
  the destination to start (gap already tracked in mission-transfer-ux.md).
- A participant who forks a conversation they do not own cannot transfer-archive
  it (T1); the source stays for its owner to archive.
