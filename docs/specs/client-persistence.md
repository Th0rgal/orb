# Client persistence: optimistic state never reaches disk

Status: enforced by `scripts/check_state_inventory.py` (CI) and the
`persistable-missions.json` fixture on desktop and Android.

## Why

PR #2354: an optimistic `pending:` sidebar row was written to the desktop's
persistent cache by a refresh during a create, restored after a restart, and
kept forever. The fix filtered at one call site; nothing stopped the next
caller, or the Android app, from writing the same kind of row.

## Rule

A mission row is **ephemeral** when the client made it up and Core never
listed it. Only explicit markers count:

| Marker | Made by | Lives |
| --- | --- | --- |
| `id` starts with `pending:` (`OPTIMISTIC_MISSION_PREFIX`) | launch placeholder | while its create is in flight in this process |
| `orb_placeholder: true` | stand-in parent for a child whose parent is not loaded | while it is being drawn |

Everything else is kept, including a mission whose *status* is `pending` (that
is Core's state) and non-object values. Because the rule only looks for
explicit markers, it is safe to apply to any list a cache writes.

One pure function per platform, same names everywhere:

| Platform | Rule | Disk choke point |
| --- | --- | --- |
| Desktop | `persistableMissionRows`, `isEphemeralMissionRow` in `orb/src/persistableState.ts` | `persistentCache.ts`: `savePersistedSidebar` (and the reader, for rows an older build stored), `savePersistedTranscript` (skips a placeholder id) |
| Android | `OrbPersistable.persistableMissionRows` in `OrbPersistable.kt` | `OrbDisk.writeScoped` via `OrbPersistable.persistablePayload` |

The filter sits *inside* the choke point, not at its callers: a caller that
forgets to filter still writes nothing ephemeral. The Android payload filter
handles both shapes a mission list is saved in, a list and Core's
`{ "missions": [...] }` answer.

Rows that are real but carry an optimistic overlay (an `orb_projected_move`
placement preview) are Core's rows; persisting them is harmless because the
next list answer from Core replaces them. Removal of a real row comes only from
an explicit event (`mission_deleted`) or repeated misses, never from a cache.

Shared fixture: `shared/orb-spec/fixtures/persistable-missions.json` (rows in,
ids persisted out), read by `orb/tests/client-persistence.test.ts` and
`android_dashboard/app/src/test/java/sh/sandboxed/dashboard/orb/OrbPersistableTest.kt`.

## Inventory (checked in CI)

`scripts/check_state_inventory.py` scans for direct storage API calls by
file. On desktop it covers `setItem`, `indexedDB.open` and `ui_cache_put`.
On Android it covers preference edits, Kotlin file write and append helpers,
stream and writer creation (including `File.outputStream()`), content URI
exports and NIO file writes. The check is textual. It cannot infer receiver
types or follow arbitrary aliases and wrapper calls. Review data passed to
existing storage helpers when adding a caller.

The check fails when:

- a file that writes is not in the table below (a new persistence site);
- a row names a file that no longer writes (a stale row);
- a row with `mission_rows = yes` names a `writer` whose body does not call its
  `filter`, or a `filter` that does not apply `persistableMissionRows`
  (`isOptimisticMissionId` is accepted for single-mission records);
- a platform has no mission-row choke point, or its rule file no longer defines
  `persistableMissionRows`.

Adding a site: add a row saying what it stores. If it can ever hold mission
rows, set `mission_rows` to `yes` and route it through the platform's choke
point instead of writing directly.

| platform | file | store | mission_rows | writer | filter |
| --- | --- | --- | --- | --- | --- |
| desktop | `orb/src/persistentCache.ts` | sidebar cache (orb-locald SQLite / IndexedDB) | yes | `savePersistedSidebar` | `persistableSidebar` |
| desktop | `orb/src/persistentCache.ts` | transcript cache (orb-locald SQLite / IndexedDB) | yes | `savePersistedTranscript` | `isOptimisticMissionId` |
| desktop | `orb/src/api.ts` | connection, JWT, last username, browser-only refresh credential (`docs/specs/session-refresh.md`), catalogs, outbox, mission delta cursor (localStorage) | no | - | - |
| desktop | `orb/src/ApprovalDevicesPanel.tsx` | approval device id (localStorage) | no | - | - |
| desktop | `orb/src/cloudAgentApi.ts` | cloud provider choice (localStorage) | no | - | - |
| desktop | `orb/src/composerDrafts.ts` | composer drafts (IndexedDB) | no | - | - |
| desktop | `orb/src/desktopPrefs.ts` | desktop preferences | no | - | - |
| desktop | `orb/src/deviceApproval.ts` | device id, grace period (localStorage) | no | - | - |
| desktop | `orb/src/FilePanel.tsx` | file panel layout (localStorage); open state, tabs, active file and expanded folders per mission/project scope key (sessionStorage `orb.files:<scope>`, written only under the scope that owns them) | no | - | - |
| desktop | `orb/src/forkTransfer.ts` | pending handoff intent, target settings, source version fence, idempotency key and destination ID scoped to server, auth mode, account and source (localStorage), empty orb-transfer-mutex database for window exclusion (IndexedDB version only) | no | - | - |
| desktop | `orb/src/folderLabels.ts` | folder labels (localStorage) | no | - | - |
| desktop | `orb/src/githubSignIn.ts` | GitHub sign-in attempt (sessionStorage) | no | - | - |
| desktop | `orb/src/inboxDigest.ts` | Inbox digests per mission (localStorage) | no | - | - |
| desktop | `orb/src/inboxSettings.tsx` | Inbox settings (localStorage) | no | - | - |
| desktop | `orb/src/linuxDraftMigration.ts` | draft migration (IndexedDB) | no | - | - |
| desktop | `orb/src/localFolder.ts` | local folder seeds (localStorage) | no | - | - |
| desktop | `orb/src/missionLaunch.tsx` | launch receipts (sessionStorage) | no | - | - |
| desktop | `orb/src/missionUnread.ts` | seen markers per mission (localStorage) | no | - | - |
| desktop | `orb/src/NativeInteraction.tsx` | native interaction target (local/sessionStorage) | no | - | - |
| desktop | `orb/src/pageCache.ts` | recent pages (sessionStorage) | no | - | - |
| desktop | `orb/src/projectAppearance.ts` | project colors (localStorage) | no | - | - |
| desktop | `orb/src/providerGroups.ts` | provider group preferences (localStorage) | no | - | - |
| desktop | `orb/src/resourceCache.ts` | resource reads (sessionStorage) | no | - | - |
| desktop | `orb/src/storage.ts` | generic key/value helper | no | - | - |
| desktop | `orb/src/theme.ts` | theme preference (localStorage) | no | - | - |
| desktop | `orb/src/voice.ts` | dictation language (localStorage) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbCore.kt` | `OrbDisk` read cache and bootstrap lists (filesDir) | yes | `OrbDisk.writeScoped` | `persistablePayload` |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbApprovals.kt` | approval device id, grants panel state (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbAttachmentsAndImages.kt` | shared file temp copy | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbBackgroundSync.kt` | sync mode (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbDebugInfo.kt` | server settings backup archive exported to a user-selected document URI | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbDictation.kt` | dictation language (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbDocuments.kt` | document drafts (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbFidoTrust.kt` | FIDO trust window (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbFileService.kt` | cached file bytes and .origin sidecar with resolved source, optional opaque source revision and path for document links (app cache) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbGitHubSignIn.kt` | GitHub sign-in attempt (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbInbox.kt` | Inbox settings, digests, seen markers (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbLog.kt` | crash and activity markers (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbNotifications.kt` | notification settings and signatures (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbProjects.kt` | enrollment prompt dismissal (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbProvidersSettings.kt` | providers panel state (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbSendJournal.kt` | scoped composer drafts, attachments, handoff markers and immutable send intents (noBackupFilesDir) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbSideAgent.kt` | side-agent harness and model (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbTheme.kt` | theme settings (SharedPreferences) | no | - | - |
| android | `android_dashboard/app/src/main/java/sh/sandboxed/dashboard/orb/OrbTransferJournal.kt` | native transfer receipt scoped to account and source, including stopped version and fork identity (noBackupFilesDir) | no | - | - |

A direct Antigravity report link can be opened and restored as a file tab.
Its protected .gemini ancestors must never be auto-expanded or listed,
including when restoring expansion keys saved by older clients.
