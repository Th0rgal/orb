/**
 * Hybrid Native Chrome bridge (`window.__ORB_NATIVE_CHROME__ === true`).
 *
 * When a desktop shell opts into Hybrid Native Chrome (`ORB_NATIVE_CHROME=1` injecting
 * `window.__ORB_NATIVE_CHROME__ = true`), the native shell (AppKit `NSSplitView` + `NSTableView` +
 * `NSPanel` on macOS, GTK3 `GtkPaned` + `GtkListBox` + `GtkPopover` on Linux) renders the sidebar
 * navigation tree and `Cmd+K` / `Ctrl+K` quick-switcher natively, backed by
 * `OrbLocald.NativeChrome` (`docs/ui/native-chrome.md`).
 *
 * WebView responsibilities in Native Chrome mode:
 * - Omit mounting the HTML `<aside id="orb-sidebar">` subtree to save DOM/style/layout cost.
 * - Sync canonical sidebar inputs (`native_chrome_sync_state`) fenced by a monotonic `revision`.
 * - Expose `window.__ORB_SELECT_MISSION__(id)` (`~0.2 ms` `keepAlivePool` slot switch),
 *   `window.__ORB_NATIVE_NAV__(target)`, and `window.__ORB_TOGGLE_NATIVE_SIDEBAR__(open?)`.
 *   The native "+" buttons call `__ORB_NATIVE_NAV__("new-project" | "new-agent:<slug>[:<path>]")`.
 */

import type { Mission, ProjectSummary } from "./api";
import { mergeConfirmedTitle, parseMetadataUpdatedAt } from "./clientProjectionMerge";
import type { PendingMove } from "./moves";
import { isBtwMission, normalizeMissionFolder, suppressShadowedOptimisticMissions, withHierarchy } from "./missionHierarchy";
import { isArchivedMission } from "./missionStatus";
import { forkSource, hasTypedSuperseded, linkSupersedeChains, missionParent, supersededSuccessorId } from "./missionTree";
import { nativeInvoke } from "./native";

export type NativeChromeMissionWire = {
  id: string;
  title: string;
  status: string;
  project?: string | null;
  folder?: string;
  parent_mission_id: string;
  fork_of: string;
  is_fork: boolean;
  is_btw: boolean;
  acknowledged: boolean;
  superseded: boolean;
  /** The successor that replaced this mission; `orb-locald` links supersede chains with it (F3). */
  superseded_by_mission_id: string;
  created_at_ms: number;
  updated_at_ms: number;
};

export type NativeChromeProjectWire = {
  slug: string;
  name: string;
  color?: string;
  folders: string[];
  files?: string[];
};

export type NativeChromeSyncSnapshot = {
  scope: string;
  selected: string | null;
  onSettings: boolean;
  isAdmin: boolean;
  inboxEnabled: boolean;
  inboxUnread: number;
  settingsBadge: number;
  settingsDots: readonly string[];
  projects: readonly ProjectSummary[];
  projectColors?: Readonly<Record<string, string | undefined>>;
  projectFolders?: Readonly<Record<string, readonly string[]>>;
  projectFiles?: Readonly<Record<string, readonly string[]>>;
  missions: readonly Mission[];
  completedMissions: readonly Mission[];
  /** Explicitly archived conversations (`listArchivedMissions`), listed under the native Archived section. */
  archivedMissions?: readonly Mission[];
  projectMissions: Readonly<Record<string, readonly Mission[]>>;
};

type NativeChromeWindow = Window & {
  __ORB_NATIVE_CHROME__?: boolean;
  __ORB_NATIVE_SYNC_BRIDGE__?: boolean;
  __ORB_SELECT_MISSION__?: (missionId: string) => boolean;
  __ORB_NATIVE_NAV__?: (target: string) => boolean;
  __ORB_NATIVE_EXPAND__?: (rowId: string) => boolean;
  __ORB_TOGGLE_NATIVE_SIDEBAR__?: (open?: boolean) => boolean;
  __ORB_NATIVE_MISSION_ACTION__?: (action: string, missionId: string, arg?: string) => boolean;
  __ORB_NATIVE_PROJECT_ACTION__?: (action: string, slug: string, arg?: string) => boolean;
  webkit?: {
    messageHandlers?: {
      orbNative?: {
        postMessage: (msg: Record<string, unknown>) => void;
      };
    };
  };
};

/** True when the native desktop shell installed Hybrid Native Chrome (`window.__ORB_NATIVE_CHROME__ === true`). */
export function isNativeChromeEnabled(win: Window | undefined = typeof window === "undefined" ? undefined : window): boolean {
  if (!win) return false;
  return (win as NativeChromeWindow).__ORB_NATIVE_CHROME__ === true;
}

/**
 * Whether the WebView should collapse its own sidebar because the viewport is narrow.
 *
 * In Hybrid Native Chrome the sidebar and its toolbar (toggle, search, back, forward) live in
 * the native pane beside the WebView, so the WebView's width says nothing about room for a
 * sidebar. Collapsing on a narrow WebView changed only the WebView's idea of the sidebar: the
 * native pane stayed open with its toolbar and the WebView drew a second one.
 */
export function shouldAutoCollapseSidebar(narrowViewport: boolean, nativeChrome: boolean): boolean {
  return narrowViewport && !nativeChrome;
}

function wireTimestamp(value?: string | null): number {
  return Math.max(0, Date.parse(value || "") || 0);
}

export function serializeNativeChromeMission(m: Mission): NativeChromeMissionWire {
  return serializeProjectedMission(m, withHierarchy(m));
}

function serializeProjectedMission(m: Mission, placement: Mission, resolved = false): NativeChromeMissionWire {
  const forkOf = (forkSource(placement) ?? "").trim();
  const hasProject = m.project !== undefined;
  const hasFolder = m.folder !== undefined;
  return {
    id: m.id,
    title: (m.title ?? "").trim() || "Untitled",
    status: m.status || "completed",
    ...(hasProject ? { project: (m.project ?? "").trim() || null } : {}),
    ...(hasFolder ? { folder: (m.folder ?? "").trim() } : {}),
    parent_mission_id: (missionParent(placement) ?? "").trim(),
    fork_of: forkOf,
    is_fork: Boolean(forkOf),
    is_btw: isBtwMission(m),
    // Core archives by tagging `archived` (`POST /missions/:id/archive`), not only by status.
    acknowledged: isArchivedMission(m),
    superseded: hasTypedSuperseded(placement),
    // Do not let the compatibility walker in older orb-locald reconstruct a
    // partial or conflicting path from a projected source.
    superseded_by_mission_id: resolved || placement.lineage !== undefined ? "" : supersededSuccessorId(placement) ?? "",
    created_at_ms: wireTimestamp(m.created_at),
    updated_at_ms: wireTimestamp(m.updated_at || m.created_at),
  };
}

/** Project the admitted execution snapshot onto every native copy before timestamp ties are resolved. */
export function withLiveExecution(rows: readonly Mission[], live: ReadonlyMap<string, Mission>): Mission[] {
  return rows.map((row) => {
    const owner = live.get(row.id);
    if (!owner || owner === row) return row;
    let titlePatch: { title: string; metadata_updated_at?: string | null } | undefined;
    if (typeof owner.title === "string") {
      const rowTs = parseMetadataUpdatedAt(row.metadata_updated_at);
      const ownerTs = parseMetadataUpdatedAt(owner.metadata_updated_at);
      const merged = mergeConfirmedTitle(row.title ?? "", rowTs, owner.title, ownerTs);
      const nextMetadataUpdatedAt =
        merged.updatedAt === null
          ? undefined
          : ownerTs !== null && merged.updatedAt === ownerTs && (rowTs === null || ownerTs >= rowTs)
            ? owner.metadata_updated_at
            : row.metadata_updated_at;
      titlePatch = {
        title: merged.title,
        ...(nextMetadataUpdatedAt !== undefined ? { metadata_updated_at: nextMetadataUpdatedAt } : {}),
      };
    }
    return {
      ...row,
      ...(titlePatch ?? {}),
      status: owner.status,
      run_generation: owner.run_generation,
      state_revision: owner.state_revision,
      updated_at: owner.updated_at,
      terminal_reason: owner.terminal_reason,
      ...(owner.continuation !== undefined ? { continuation: owner.continuation } : {}),
      ...(owner.live_children_count !== undefined ? { live_children_count: owner.live_children_count } : {}),
      remote_job: owner.remote_job,
      execution: owner.execution,
      queue_wait: owner.queue_wait,
    };
  });
}

/** Project optimistic file/folder moves (`moves.ts`) onto Native Chrome folder & file maps. */
export function applyPendingFileMoves(
  rawFolders: Readonly<Record<string, readonly string[]>>,
  rawFiles: Readonly<Record<string, readonly string[]>>,
  moves: ReadonlyMap<string, PendingMove>,
): { folders: Record<string, string[]>; files: Record<string, string[]> } {
  let hasFileMove = false;
  for (const m of moves.values()) {
    if (m.kind === "file") {
      hasFileMove = true;
      break;
    }
  }
  if (!hasFileMove) {
    return {
      folders: rawFolders as Record<string, string[]>,
      files: rawFiles as Record<string, string[]>,
    };
  }
  const folders: Record<string, string[]> = {};
  for (const [k, v] of Object.entries(rawFolders)) folders[k] = [...v];
  const files: Record<string, string[]> = {};
  for (const [k, v] of Object.entries(rawFiles)) files[k] = [...v];
  const addUnique = (arr: string[], item: string) => {
    if (item && !arr.includes(item)) arr.push(item);
  };
  for (const move of moves.values()) {
    if (move.kind !== "file" || !move.fromProject || !move.fromPath) continue;
    const srcSlug = move.fromProject;
    const srcPath = move.fromPath;
    if (move.directory) {
      const prevFolders = folders[srcSlug] ?? [];
      const movedSubs = prevFolders.filter((f) => f === srcPath || f.startsWith(`${srcPath}/`));
      folders[srcSlug] = prevFolders.filter((f) => f !== srcPath && !f.startsWith(`${srcPath}/`));
      const prevFiles = files[srcSlug] ?? [];
      const movedSubFiles = prevFiles.filter((f) => f.startsWith(`${srcPath}/`));
      files[srcSlug] = prevFiles.filter((f) => !f.startsWith(`${srcPath}/`));
      if (!move.delete && move.toProject && move.path) {
        const dstFolders = (folders[move.toProject] ??= []);
        addUnique(dstFolders, move.path);
        for (const sub of movedSubs) {
          addUnique(dstFolders, move.path + sub.slice(srcPath.length));
        }
        if (movedSubFiles.length) {
          const dstFiles = (files[move.toProject] ??= []);
          for (const sf of movedSubFiles) {
            addUnique(dstFiles, move.path + sf.slice(srcPath.length));
          }
        }
      }
    } else {
      files[srcSlug] = (files[srcSlug] ?? []).filter((f) => f !== srcPath);
      if (!move.delete && move.toProject && move.path) {
        addUnique((files[move.toProject] ??= []), move.path);
      }
    }
  }
  return { folders, files };
}

export function buildNativeChromeSyncArgs(
  snap: NativeChromeSyncSnapshot,
  revision: number,
): Record<string, unknown> {
  const projects: NativeChromeProjectWire[] = snap.projects.map((p) => {
    const col = snap.projectColors?.[p.slug] ?? p.color ?? "";
    const files = snap.projectFiles?.[p.slug];
    return {
      slug: p.slug,
      name: (p.title ?? "").trim() || p.slug,
      ...(col ? { color: col } : {}),
      folders: [...(snap.projectFolders?.[p.slug] ?? [])],
      ...(files && files.length > 0 ? { files: [...files] } : {}),
    };
  });
  const allMissionsPool: Mission[] = [
    ...snap.missions,
    ...snap.completedMissions,
    ...(snap.archivedMissions ?? []),
    ...Object.values(snap.projectMissions).flat(),
  ];
  // Resolve once over all loaded pages before splitting the wire into buckets.
  const enriched = allMissionsPool.map(m => withHierarchy(m));
  // Mixed pages can have a legacy prefix before a projected conflict.
  // Once resolved here, never let locald re-walk a truncated prefix.
  const resolved = enriched.some(m => m.lineage !== undefined);
  const placements = resolved
    ? linkSupersedeChains(enriched) : enriched;
  const projected = new Map<Mission, Mission>();
  allMissionsPool.forEach((m, i) => projected.set(m, placements[i]));
  const serialize = (m: Mission) => serializeProjectedMission(m, projected.get(m) ?? withHierarchy(m), resolved);
  const projectMissionsWire: Record<string, NativeChromeMissionWire[]> = {};
  for (const [slug, rows] of Object.entries(snap.projectMissions)) {
    projectMissionsWire[slug] = suppressShadowedOptimisticMissions(rows, allMissionsPool).map(serialize);
  }
  return {
    scope: snap.scope,
    revision,
    selected: snap.selected ?? "new-agent",
    on_settings: snap.onSettings,
    is_admin: snap.isAdmin,
    inbox_enabled: snap.inboxEnabled,
    inbox_unread: snap.inboxUnread,
    settings_badge: snap.settingsBadge,
    settings_dots: [...snap.settingsDots],
    projects,
    missions: suppressShadowedOptimisticMissions(snap.missions, allMissionsPool).map(serialize),
    completed_missions: snap.completedMissions.map(serialize),
    archived_missions: (snap.archivedMissions ?? []).map(serialize),
    project_missions: projectMissionsWire,
  };
}

export type NativeChromeBridgeHandlers = {
  open: (id: string | null) => boolean;
  leaveSettings: () => void;
  openSearch?: () => void;
  navHistory?: (delta: -1 | 1) => void;
  getSidebarOpen: () => boolean;
  setSidebarOpen: (open: boolean) => void;
  selectProject?: (slug: string) => void;
  /** Native "+" on a project or folder row (`new-agent:<slug>[:<folder path>]`): the HTML row's "New agent". */
  newAgent?: (slug: string, path: string) => void;
  /** Native "+" on the Projects section row (`new-project`): the HTML header's "New project". */
  newProject?: () => void;
  getScope?: () => string;
  toggleFolderExpand?: (rowId: string) => void;
  /** Native sidebar context menu: `rename` (arg = new title), `move` (arg = `<slug>` or `<slug>:<folder>`),
   *  `move-picker`, `cut`, `archive`, `restore`, `copy-id`, `settings`, `delete` (arg = space-separated ids or "current"). */
  missionAction?: (action: NativeMissionAction, missionId: string, arg: string) => boolean;
  /** Native sidebar project/folder/file context menu: `new-agent`, `new-cloud-agent`, `new-folder`,
   *  `new-file`, `settings`, `rename`, `archive`, `delete`, `paste`, `cut`, `copy`, `move-picker`,
   *  `cut-file`, `copy-file`, `rename-file`, `delete-file`, `move-file`. */
  projectAction?: (action: NativeProjectAction, slug: string, arg?: string) => boolean;
};

/** Parse `<slug>` or `<slug>:<folder/path>` (stripping optional `project:`, `proj:`, `folder:`, `pf:` prefixes). */
export function parseNativeDestination(raw: string): { slug: string; folder: string } {
  const clean = (raw ?? "").trim().replace(/^(?:project:|proj:|folder:|pf:)/, "");
  const sep = clean.indexOf(":");
  const slug = (sep < 0 ? clean : clean.slice(0, sep)).trim();
  return { slug, folder: normalizeMissionFolder(sep < 0 ? "" : clean.slice(sep + 1)) };
}

/** Expand a destination project and all of its ancestor folders in `orb-locald` so moved/pasted items stay visible. */
export function expandNativeDestination(slug: string, folder: string, scope?: string): void {
  const inv = nativeInvoke();
  if (!inv || !slug) return;
  const base = scope ? { scope } : {};
  void inv("native_chrome_toggle_expand", { ...base, row_id: `proj:${slug}`, expanded: true }).catch(() => {});
  if (!folder) return;
  const parts = folder.split("/").filter(Boolean);
  for (let i = 1; i <= parts.length; i++) {
    const anc = parts.slice(0, i).join("/");
    void inv("native_chrome_toggle_expand", { ...base, row_id: `folder:${slug}:${anc}`, expanded: true }).catch(() => {});
  }
}

/** Mission ids a native action applies to: `delete` lists them in `arg` ("current" = the open
 *  conversation), a bulk `move` / `move-picker` / `cut` lists them in `id`; every other action targets `id` alone. */
export function nativeActionTargets(action: NativeMissionAction, id: string, arg: string, current: string | null): string[] {
  const split = (s: string) =>
    s
      .split(/\s+/)
      .map((t) => t.replace(/^m:/, "").trim())
      .filter(Boolean);
  if (action === "delete") return arg === "current" ? (current ? [current] : []) : split(arg);
  return action === "move" || action === "move-picker" || action === "cut" ? split(id) : id ? [id.replace(/^m:/, "")] : [];
}

export type NativeMissionAction =
  | "rename"
  | "move"
  | "move-picker"
  | "cut"
  | "archive"
  | "restore"
  | "copy-id"
  | "settings"
  | "delete";
const NATIVE_MISSION_ACTIONS: readonly string[] = [
  "rename",
  "move",
  "move-picker",
  "cut",
  "archive",
  "restore",
  "copy-id",
  "settings",
  "delete",
];

export type NativeProjectAction =
  | "new-agent"
  | "new-cloud-agent"
  | "new-folder"
  | "new-file"
  | "settings"
  | "rename"
  | "archive"
  | "delete"
  | "paste"
  | "cut"
  | "copy"
  | "move-picker"
  | "cut-file"
  | "copy-file"
  | "rename-file"
  | "delete-file"
  | "move-file"
  | "cancel-cut";
const NATIVE_PROJECT_ACTIONS: readonly string[] = [
  "new-agent",
  "new-cloud-agent",
  "new-folder",
  "new-file",
  "settings",
  "rename",
  "archive",
  "delete",
  "paste",
  "cut",
  "copy",
  "move-picker",
  "cut-file",
  "copy-file",
  "rename-file",
  "delete-file",
  "move-file",
  "cancel-cut",
];

/** Notify native macOS/Linux shell when the titlebar sidebar toggle, history state, or Cmd+K shortcut fires inside WebView. */
export function notifyNativeChromeShell(
  command: "set_native_sidebar" | "set_native_history",
  args: Record<string, unknown> = {},
): void {
  if (typeof window === "undefined") return;
  const nw = window as NativeChromeWindow;
  try {
    nw.webkit?.messageHandlers?.orbNative?.postMessage({ command, args });
  } catch {
    // Ignore when running outside WKWebView.
  }
  try {
    window.dispatchEvent(new CustomEvent(`orb:${command}`, { detail: args }));
  } catch {
    // Ignore in synthetic environments.
  }
}

/** Install global `window.__ORB_SELECT_MISSION__` / `window.__ORB_NATIVE_NAV__` handlers and return cleanup. */
export function installNativeChromeWindowHandlers(
  handlers: NativeChromeBridgeHandlers,
  win: Window | undefined = typeof window === "undefined" ? undefined : window,
): () => void {
  if (!win) return () => {};
  const nw = win as NativeChromeWindow;
  const selectMission = (missionId: string): boolean => {
    const clean = (missionId ?? "").trim();
    if (!clean) return false;
    return handlers.open(clean.startsWith("m:") ? clean : `m:${clean}`);
  };
  const nativeNav = (target: string): boolean => {
    const clean = (target ?? "").trim();
    if (!clean || clean === "new-agent") return handlers.open(null);
    if (clean === "search") {
      handlers.openSearch?.();
      return Boolean(handlers.openSearch);
    }
    if (clean === "settings-back") {
      handlers.leaveSettings();
      return true;
    }
    if (clean === "history-back") {
      handlers.navHistory?.(-1);
      return true;
    }
    if (clean === "history-forward") {
      handlers.navHistory?.(1);
      return true;
    }
    if (clean === "new-project") {
      handlers.newProject?.();
      return Boolean(handlers.newProject);
    }
    if (clean.startsWith("new-agent:")) {
      // Slugs never contain ":", so the first one separates the slug from the folder path.
      const rest = clean.slice("new-agent:".length), cut = rest.indexOf(":");
      const slug = (cut < 0 ? rest : rest.slice(0, cut)).trim(), path = cut < 0 ? "" : rest.slice(cut + 1).trim();
      if (!slug || !handlers.newAgent) return false;
      handlers.newAgent(slug, path);
      return true;
    }
    if (clean.startsWith("m:")) return handlers.open(clean);
    if (clean.startsWith("folder:")) {
      if (handlers.toggleFolderExpand) {
        handlers.toggleFolderExpand(clean);
      } else {
        const scope = handlers.getScope?.();
        void nativeInvoke()?.("native_chrome_toggle_expand", {
          ...(scope ? { scope } : {}),
          row_id: clean,
        }).catch(() => {});
      }
      return true;
    }
    if (clean.startsWith("project:")) {
      const slug = clean.slice("project:".length).trim();
      if (!slug) return false;
      handlers.selectProject?.(slug);
      return handlers.open(null);
    }
    return handlers.open(clean);
  };
  const nativeExpand = (rowId: string): boolean => {
    const clean = (rowId ?? "").trim();
    if (!clean) return false;
    try {
      win.dispatchEvent(new CustomEvent("orb:native-expand", { detail: { rowId: clean } }));
    } catch {
      // Ignore in synthetic environments.
    }
    return true;
  };
  const toggleSidebar = (open?: boolean): boolean => {
    const next = typeof open === "boolean" ? open : !handlers.getSidebarOpen();
    handlers.setSidebarOpen(next);
    return next;
  };
  const missionAction = (action: string, missionId: string, arg?: string): boolean => {
    const id = (missionId ?? "")
      .trim()
      .split(/\s+/)
      .map((t) => t.replace(/^m:/, ""))
      .filter(Boolean)
      .join(" ");
    if (!id || !NATIVE_MISSION_ACTIONS.includes(action) || !handlers.missionAction) return false;
    return handlers.missionAction(action as NativeMissionAction, id, (arg ?? "").trim());
  };
  const projectAction = (action: string, slug: string, arg?: string): boolean => {
    const clean = (slug ?? "").trim().replace(/^(?:project:|proj:|folder:|pf:)/, "");
    if (!clean || !NATIVE_PROJECT_ACTIONS.includes(action) || !handlers.projectAction) return false;
    const trimmedArg = typeof arg === "string" ? arg.trim() : undefined;
    return trimmedArg !== undefined && trimmedArg.length > 0
      ? handlers.projectAction(action as NativeProjectAction, clean, trimmedArg)
      : handlers.projectAction(action as NativeProjectAction, clean);
  };
  const bindings = {
    __ORB_SELECT_MISSION__: selectMission,
    __ORB_NATIVE_NAV__: nativeNav,
    __ORB_NATIVE_EXPAND__: nativeExpand,
    __ORB_TOGGLE_NATIVE_SIDEBAR__: toggleSidebar,
    __ORB_NATIVE_MISSION_ACTION__: missionAction,
    __ORB_NATIVE_PROJECT_ACTION__: projectAction,
  } satisfies Partial<NativeChromeWindow>;
  Object.assign(nw, bindings);
  return () => {
    for (const key of Object.keys(bindings) as (keyof typeof bindings)[]) {
      if (nw[key] === bindings[key]) delete nw[key];
    }
  };
}

/** Max serialized `native_chrome_sync_state` payload sent over `orbNative.postMessage`.
 *  Linux WPE (`orb-webview-host`) caps `SOCK_SEQPACKET` packets at 1 MiB (`ORB_WV_MAX_PACKET`)
 *  and bounces `native_chrome_sync_state` back through `evalJs` (`jsSync`), which escapes quotes
 *  and backslashes again. Above 192 KiB, call `invoke("native_chrome_sync_state")` directly
 *  (orb-locald HTTP RPC accepts up to 36 MiB) and send a tiny `__leanui_rows_changed` nudge. */
export const NATIVE_SYNC_BRIDGE_MAX_CHARS = 196_608;

/** Monotonic microtask/timer-coalesced `native_chrome_sync_state` dispatcher.
 *  Seeds `revision` from `Date.now() * 1024` so WebView reloads (`Cmd+R` or process crash recovery)
 *  always outrank revisions retained in `orb-locald` from an earlier page lifetime. */
export function createNativeChromeSyncer(
  invokeOverride?: ReturnType<typeof nativeInvoke>,
  initialBaseRevision?: number,
) {
  let revision =
    typeof initialBaseRevision === "number" && Number.isFinite(initialBaseRevision) && initialBaseRevision >= 0
      ? Math.floor(initialBaseRevision)
      : Math.max(1, Date.now()) * 1024;
  let pendingSnap: NativeChromeSyncSnapshot | null = null;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let inFlight = false;
  let watchdog: ReturnType<typeof setTimeout> | undefined;
  let retries = 0;
  let disposed = false;
  let unsupported = false;
  let lastImmediateKey = "";
  let lastPayloadJson = "";

  const flushNow = async (): Promise<void> => {
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
    if (inFlight || disposed || unsupported) return;
    const snap = pendingSnap;
    pendingSnap = null;
    if (!snap || !snap.scope) return;
    const nw = typeof window === "undefined" ? undefined : (window as NativeChromeWindow);
    const postNative =
      !invokeOverride && nw?.__ORB_NATIVE_SYNC_BRIDGE__ === true
        ? nw.webkit?.messageHandlers?.orbNative
        : undefined;
    const invoke = invokeOverride ?? nativeInvoke();
    if (!postNative && !invoke) return;
    const args = buildNativeChromeSyncArgs(snap, 0);
    const dedupJson = JSON.stringify(args);
    if (dedupJson === lastPayloadJson) return;
    revision += 1;
    const sentRevision = revision;
    args.revision = sentRevision;
    inFlight = true;
    try {
      const wire = postNative ? JSON.stringify({ command: "native_chrome_sync_state", args }) : "";
      const usePostNative = Boolean(postNative) && (!invoke || wire.length <= NATIVE_SYNC_BRIDGE_MAX_CHARS);
      if (usePostNative && postNative) {
        postNative.postMessage({
          command: "native_chrome_sync_state",
          args: wire,
        });
      } else if (invoke) {
        // A lost locald reply must not pin the sidebar to the previous mission.
        // locald rejects out-of-order revisions. Ignore late completions here too.
        watchdog = setTimeout(() => {
          if (disposed || sentRevision !== revision) return;
          inFlight = false;
          lastPayloadJson = "";
          revision++;
          if (!pendingSnap && retries++ < 1) pendingSnap = snap;
          if (pendingSnap) void flushNow();
        }, 5000);
        await invoke("native_chrome_sync_state", args);
        if (disposed || sentRevision !== revision) return;
        if (postNative) {
          try {
            postNative.postMessage({ command: "__leanui_rows_changed" });
          } catch {
            // Best-effort refresh nudge for WPE; orb-locald SSE also emits native_chrome_rows_changed.
          }
        }
      }
      retries = 0;
      lastPayloadJson = dedupJson;
    } catch (err) {
      if (disposed || sentRevision !== revision) return;
      const msg = String((err as Error)?.message ?? err ?? "");
      if (/unknown desktop command|is not supported in this local runtime/i.test(msg)) {
        unsupported = true;
      }
    } finally {
      if (sentRevision !== revision) return;
      clearTimeout(watchdog);
      inFlight = false;
      if (pendingSnap && !disposed && !unsupported) {
        void flushNow();
      }
    }
  };

  const isWindowUnfocused = (): boolean =>
    typeof document !== "undefined" && document.documentElement?.dataset?.windowFocused === "false";

  const onWindowFocus = (ev?: Event): void => {
    if (disposed || unsupported) return;
    if (ev?.type === "orb:window-focus" && !(ev as CustomEvent).detail) return;
    if (pendingSnap) void flushNow();
  };
  if (typeof window !== "undefined") {
    window.addEventListener("focus", onWindowFocus);
    window.addEventListener("orb:window-focus", onWindowFocus);
  }

  const schedule = (snap: NativeChromeSyncSnapshot, immediate = false): void => {
    if (disposed) return;
    pendingSnap = snap;
    const immKey = `${snap.scope}\0${snap.selected ?? ""}\0${snap.onSettings ? 1 : 0}`;
    const navChanged = immKey !== lastImmediateKey;
    lastImmediateKey = immKey;
    if (immediate || navChanged) {
      void flushNow();
      return;
    }
    if (timer !== null || inFlight) return;
    const delayMs = isWindowUnfocused() ? 2500 : 16;
    timer = setTimeout(() => {
      timer = null;
      void flushNow();
    }, delayMs);
  };

  const dispose = (): void => {
    disposed = true;
    clearTimeout(watchdog);
    pendingSnap = null;
    if (typeof window !== "undefined") {
      window.removeEventListener("focus", onWindowFocus);
      window.removeEventListener("orb:window-focus", onWindowFocus);
    }
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
  };

  return { schedule, flushNow, dispose, currentRevision: () => revision };
}
