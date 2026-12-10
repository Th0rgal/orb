# Hybrid Native Chrome (`OrbLocald` Sidebar & `Cmd+K` Palette Projection)

By default on desktop shells (`ORB_NATIVE_CHROME` unset or `1`; pass `ORB_NATIVE_CHROME=0`
to fall back to the WebView-rendered sidebar, exposed to the WebView as
`window.__ORB_NATIVE_CHROME__ === true`), the native shell
(`macos_shell/main.swift` via `NSSplitView` + `NSTableView` + `NSPanel`, and
`lean/OrbDesktop/OrbDesktop/WpeShell.lean` on Linux via Wayland + Vulkan 1.3 + `orb-webview-host` WPE WebKit)
renders the sidebar navigation tree and quick-switcher (`Cmd+K` on macOS, `Ctrl+Shift+F` / `Super+Shift+F`
on Linux) natively, while the WebView renders transcripts, Markdown, diffs, KaTeX, Mermaid, PDFs, and the composer.

## Native LeanUI + WPE WebKit shell on Linux (`--leanui-wpe`)

Hovering a clickable sidebar control shows the Wayland pointer cursor (`wp_cursor_shape_device_v1`). Leaving the control restores the cursor for the next surface (deferring to the web page's CSS cursor over the web pane). Returning to a sidebar row shows the pointer again.

Build the desktop package with `nix build .#orb-desktop` and run
`./result/bin/orb-desktop` (which defaults to `orb-desktop-wpe`, i.e. `orb-desktop-native --leanui-wpe`; pass `--leanui` for pure LeanUI without a WebView). On `m2air` the flake selects `aarch64-linux`.

In `--leanui-wpe` (`docs/ui/leanui-wpe.md`), a single Wayland + Vulkan 1.3 window composites the native LeanUI sidebar (`WpeSidebar.lean` + `EmbeddedSidebar.lean`) on the left (`220 px` logical, frosted alpha) and the out-of-process WPE WebKit view (`orb-webview-host`, imported zero-copy via DMA-BUF when supported) on the right, with `WpePalette.lean` rendering the full-window quick-jump palette overlay. `orb-webview-host` spawns `orb-locald` with a per-window loopback port and CSPRNG token and serves the bundled `dist/` over `tauri://localhost`. Locald supplies the same scoped rows and selection to the native sidebar.

## New Agent destination during fleet loading

The shared desktop composer may select a default machine while the draft is empty.
Once a draft contains text, a command, or attachments, fleet discovery and load
updates preserve its destination. The user can still choose another machine.
Clearing the draft restores automatic selection unless the user chose a machine
explicitly. Role restrictions still apply, and Send checks the selected remote
machine's current launch capability before creating the mission.

## Single Owner & Cold-Start Hydration (`AGENTS.md` Principle 3)

`OrbLocald.NativeChrome` (`lean/OrbLocald/OrbLocald/NativeChrome.lean`, `0 import Lean`,
`0 sorryAx`) is the single canonical owner of the flattened native chrome row model:

1. **Monotonic revision fencing (`syncRevision` vs `viewRevision`)**: `native_chrome_sync_state`
   accepts state snapshots scoped by `scope` (`historyScope()`) and producer `revision : UInt64`
   (`sync_revision`). Any payload whose `revision` is strictly older than `syncRevision` for the
   same `scope` is ignored without erasing newer state, while local `native_chrome_toggle_expand`
   updates bump only the output `viewRevision` (`revision`) so local expand/collapse toggles never
   fence out subsequent WebView snapshots. Switching `scope` resets the active scope view cleanly
   while preserving per-scope expand/collapse sets (`maxScopes = 8`).
   `orb-locald` is the single owner of disclosure: a sync carries the roster and the selection,
   never expansion. Before applying it, every row the previous projection showed open, including
   rows open only by default (path to the selection, a sole project, a folder with missions), is
   pinned into `expandedIds` (`pinVisibleExpansion`), so a new selection may open its ancestors but
   no refresh, selection change, new mission, archive or move collapses a row. Only an explicit
   `native_chrome_toggle_expand` collapses.
2. **`0 ms` cold-start hydration from `~/.orb/ui-cache.sqlite3`**: When `native_chrome_get_rows`
   or `native_chrome_palette_query` is called before the WebView has pushed its first live
   `native_chrome_sync_state` (or with `scope` omitted, defaulting to the most recently saved
   `ui_sidebar` scope), `OrbLocald` hydrates projects and missions directly from the existing
   `ui_sidebar` table in `~/.orb/ui-cache.sqlite3` so native sidebar rows paint on frame 0
   before WebKit finishes booting JavaScript.

## Formal Kernel Gate Wiring (`lean/Orb/Kernel.lean`)

Every hierarchy, deduplication, and move-admission decision in `OrbLocald.NativeChrome`
routes through the verified unboxed kernel functions in `Orb.Kernel`:

- **Mission deduplication & monotonic merge (`Orb.Kernel.sidebarMergeStep`)**:
  Merges `missions`, `completedMissions`, and `projectMissions` by mission ID ordinal and
  `updatedAtMs`, dropping superseded/archived duplicates and keeping the newer snapshot
  (`uniqueSidebarBit = 1024`).
- **Cycle-safe hierarchy & filter retention (`Orb.Kernel.sidebarVisibility`)**:
  Computes `retainInMainTree` (`bit 0`), `showInArchiveOnly` (`bit 8`), and
  `isCycleSafeChild` (`bit 16`, blocking `isFork == 1` and `parentReachesSelf == 1`
  parent cycles) before flattening launched child missions beneath their parent.
- **Move target admission (`Orb.Kernel.sidebarMoveTargetAdmit`)**:
  Validates project/folder move targets (`itemKind` `0..3`), rejecting folder
  self/subtree cycles (`dstIsSelfOrSubtree == 1`) and same-container no-op moves while
  admitting cross-project moves to identical relative folder paths.
- **Gesture state machine (`Orb.Kernel.sidebarDragStep`)**:
  Governs press-and-hold (`260 ms`), drag threshold (`6 px`), and spring-loaded folder
  expansion (`450 ms`) consistently across WebView and native chrome surfaces.

## Default Project, Archived Section & Context Menu

- A mission Core files under no project (`project: null` or `""`) is projected into the
  catch-all `default` project (shown as "Default"), never at the sidebar root.
- Archived (`acknowledged`) conversations never appear inside projects. The WebView syncs
  `archived_missions` (first page of `listArchivedMissions`, reloaded on
  `orb:mission-archived` and after native actions) and `OrbLocald` lists their roots,
  newest first, under the `archive` row, collapsed unless a selected conversation is in it.
  An archived root that still has a live descendant stays in its project.
- Core’s live roster supplies project headings. Live missions whose project leaves the roster appear under the catch-all project. Loading archived history alone never adds a heading.
- Right-clicking a Linux project row opens the shared desktop project actions menu beside the sidebar.
- Archiving B while A is open keeps A selected. A rejected Archive restores B’s prior sidebar status and shows the reason in the visible desktop, including when the project tree runs headless.
- Right-clicking a Linux mission row anchors an in-window floating menu to that row (`WpeShell.lean` / `WpeSidebar.lean` in `--leanui-wpe`, `OrbDesktop/Chrome.lean` in `--leanui`). The open transcript stays selected. In `--leanui-wpe` each item calls
  `window.__ORB_NATIVE_MISSION_ACTION__(action, id, arg)`, which reuses the HTML sidebar's
  API calls (`renameOptimistically`, `moveMission`, `archiveMission`, `reopenMission`) and `NameDialog`, so
  optimistic updates, dialogs, and error toasts have one implementation. macOS (`NSTableView`) does
  not have this menu yet.
- In the focused rename field (`NameDialog` in `--leanui-wpe`, inline composer buffer in `--leanui`), Return and keypad Enter submit the new name to Core; Escape discards the edited title and preserves the mission title and current selection.
- "+" buttons (`WpeSidebar.lean` `actionFor` / `OrbDesktop/Chrome.lean`), matching the HTML sidebar: the
  `section:projects` row always shows "+" (New project); `project` and `folder` rows show "+"
  (New agent in that project or folder) on row hover or keyboard focus. They occupy space the row
  already reserves, so nothing moves when they appear. A click calls
  `window.__ORB_NATIVE_NAV__("new-project")` or `("new-agent:<slug>[:<folder path>]")`; `App.tsx`
  runs the same `startNewProject` / `newAgentIn` as the HTML rows. The target is derived from
  `row_id` / `target`, so the `OrbLocald` row model is unchanged. macOS (`NSTableView`) uses
  always-visible, keyboard-accessible native buttons with the same targets. Activating a
  button does not select or expand its row. Buttons carry row identities rather than row
  indices: after insertion, removal or retargeting, activation resolves the current row;
  a button for a removed row does nothing. Labels and badges reserve the button's space.
  The composer retains the chosen project slug and folder while the WebView refreshes its
  project list. Send verifies the explicit project against the current backend. An unavailable
  project leaves the draft open for retry or a new selection.
- Multi-selection: Ctrl/Super-click toggles a mission, project, folder or file row, Shift-click
  extends from the anchor, a plain click or Escape clears it. Right-click inside a selection of
  more than one shows only bulk actions: for missions Move N to ▸, Archive/Restore N and Delete N…
  (the HTML sidebar's selection menu); other selections show the count and Clear selection.
- Ctrl/Super+Delete deletes the selected missions, or the open one, through the headless
  `ProjectFiles` confirmation (running workers and descendants included). With WebView focus the
  same shortcut (Cmd+Backspace too on macOS) is handled by `ProjectFiles`, never while typing.

## Loopback JSON-RPC & SSE Contract

All commands run over `127.0.0.1:<rpcPort>/__orb_rpc` gated by the 32-byte launch token:

| Command | Arguments | Response |
| --- | --- | --- |
| `native_chrome_sync_state` | `{ scope, revision, selected, on_settings?, is_admin?, inbox_enabled?, inbox_unread?, settings_badge?, settings_dots?, filter_query?, projects, missions, completed_missions?, project_missions? }` | `{ revision, sync_revision, scope, applied, row_count }` |
| `native_chrome_get_rows` | `{ scope?, filter_query? }` | `{ scope, revision, sync_revision, on_settings, selected, rows: SidebarRow[], footer: SidebarRow }` |
| `native_chrome_toggle_expand` | `{ scope?, row_id, expanded? }` | `{ scope, revision, row_id, expanded, rows: SidebarRow[], footer: SidebarRow }` |
| `native_chrome_move_admit` | `{ item_kind, src_project, src_path?, dst_project, dst_path? }` | `{ admitted: Bool }` |
| `native_chrome_palette_query` | `{ scope?, query, limit? }` | `{ scope, query, items: PaletteItem[] }` |

Each `SidebarRow` and `PaletteItem` includes `icon`, `color`, and `status` metadata (plus
`child_count` and `live_child_count` on expandable mission rows) so native shells
(`macos_shell/` SF Symbols and `lean/OrbDesktop/` LeanUI vector glyphs) render:
- the `35 px` top header toolbar (`[Sidebar toggle] [Search] ··· [Back] [Forward]`, synced via
  `set_native_history` / `set_native_sidebar` and hidden in the WebView `.titlebar` while the
  native sidebar is open),
- per-project folder colors, neutral robot (`bot`) glyphs with bottom-right status cutout badges
  (including a 12-step spinner active only while visible rows are running),
- collapsed-by-default subagent/version trees (`expandedIds` / `collapsedIds` overrides, auto-opening
  only along the selected mission's ancestor chain) with a right-aligned `[live/total ▸]` toggle
  button separate from mission row selection,
- non-selectable `section` / `note` rows, and the pinned bottom `Settings` `footer` button
  identically to the standard WebView sidebar.

Whenever `native_chrome_sync_state` applies a state change or `native_chrome_toggle_expand`
flips a container's expansion state, `orb-locald` broadcasts SSE event
`native_chrome_rows_changed` (`{ scope, revision, row_count }`) on `/__orb_events` so
attached native shells update in place without polling.

## Cross-Client Fixture & Self-Test Coverage

- `shared/orb-spec/fixtures/native-chrome-sidebar.json` defines deterministic test vectors
  for top-level navigation rows, project/folder/child-mission flattening, parent-cycle
  rejection, monotonic merge deduplication, folder move cycle rejection, and `Cmd+K`
  trigram/prefix/substring palette ranking (`LeanSys.Search`).
- `lean/OrbLocald/OrbLocald/SelfTest.lean` replays the fixture end-to-end against
  `dispatchRpcCommand` and verifies cold-start SQLite hydration from `ui_sidebar`.


### Harness transfer and stale sidebar pages

When Core transfers a controller to another harness, a worker can change
`parent_mission_id` while keeping the same activity timestamp. The largest
Core `state_revision` carrying a parent determines where the worker nests.
A project page or detail response from before the transfer can arrive after
the new row. The web sidebar, native chrome and Android still show the worker
under the successor. A partial response that omits its parent keeps the
known link. The shared replay is `transfer-parent-revision.json`.
