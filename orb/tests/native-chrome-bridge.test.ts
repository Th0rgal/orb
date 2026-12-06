import { describe, expect, it, vi } from "vitest";
import {
  buildNativeChromeSyncArgs,
  createNativeChromeSyncer,
  installNativeChromeWindowHandlers,
  isNativeChromeEnabled,
  serializeNativeChromeMission,
  withLiveExecution,
  nativeActionTargets,
  parseNativeDestination,
  type NativeChromeSyncSnapshot,
} from "../src/nativeChromeBridge";
import { mergeIncomingMission } from "../src/mission/MissionView";
import { renameOptimistically, resetRenames, withRenamedTitles } from "../src/renames";
import type { Mission, ProjectSummary } from "../src/api";

function makeMission(overrides: Partial<Mission> = {}): Mission {
  return {
    id: "m-1",
    status: "active",
    title: "Fast SQLite Cache",
    history: [],
    created_at: "2026-11-11T10:00:00Z",
    updated_at: "2026-11-11T10:05:00Z",
    project: "orb",
    folder: "desktop/perf",
    ...overrides,
  };
}

describe("nativeChromeBridge", () => {
  it("enables native chrome only when the desktop shell sets window.__ORB_NATIVE_CHROME__ = true", () => {
    expect(isNativeChromeEnabled({ location: { search: "" } } as unknown as Window)).toBe(false);
    expect(
      isNativeChromeEnabled({
        __ORB_NATIVE_CHROME__: true,
        location: { search: "" },
      } as unknown as Window),
    ).toBe(true);
    expect(
      isNativeChromeEnabled({
        location: { search: "?chrome=native" },
      } as unknown as Window),
    ).toBe(false);
    expect(
      isNativeChromeEnabled({
        __ORB_NATIVE_CHROME__: false,
        location: { search: "?chrome=native" },
      } as unknown as Window),
    ).toBe(false);
  });

  it("serializes mission metadata and monotonic sync payload cleanly", () => {
    const m = makeMission({ parent_mission_id: "m-0" });
    const wire = serializeNativeChromeMission(m);
    expect(wire.id).toBe("m-1");
    expect(wire.project).toBe("orb");
    expect(wire.folder).toBe("desktop/perf");
    expect(wire.parent_mission_id).toBe("m-0");
    expect(wire.fork_of).toBe("");
    expect(wire.is_fork).toBe(false);
    expect(wire.is_btw).toBe(false);
    expect(wire.created_at_ms).toBe(Date.parse("2026-11-11T10:00:00Z"));
    expect(wire.updated_at_ms).toBe(Date.parse("2026-11-11T10:05:00Z"));

    const forkedWorker = makeMission({
      id: "m-2",
      parent_mission_id: "m-1",
      tags: ["fork-of:m-1"],
      project: undefined,
    });
    const forkedWire = serializeNativeChromeMission(forkedWorker);
    expect(forkedWire.fork_of).toBe("m-1");
    expect(forkedWire.is_fork).toBe(true);
    expect(forkedWire.parent_mission_id).toBe("");
    expect("project" in forkedWire).toBe(false);

    const unassignedRoot = makeMission({
      id: "m-root-unassigned",
      project: null,
      folder: "",
    });
    const unassignedWire = serializeNativeChromeMission(unassignedRoot);
    expect(unassignedWire.project).toBeNull();
    expect(unassignedWire.folder).toBe("");

    const btwSession = makeMission({
      id: "m-btw",
      tags: ["btw-parent:m-1"],
    });
    expect(serializeNativeChromeMission(btwSession).is_btw).toBe(true);

    const proj: ProjectSummary = {
      slug: "orb",
      title: "Orb Core",
      status: "active",
      updated_at: "2026-11-11T10:00:00Z",
    };
    const snap: NativeChromeSyncSnapshot = {
      scope: "scope:test:1",
      selected: "m:m-1",
      onSettings: false,
      isAdmin: true,
      inboxEnabled: true,
      inboxUnread: 4,
      settingsBadge: 1,
      settingsDots: ["security"],
      projects: [proj],
      projectColors: { orb: "blue" },
      projectFolders: { orb: ["audits"] },
      projectFiles: { orb: ["audits/report.md", "README.md"] },
      missions: [m],
      completedMissions: [],
      projectMissions: {},
    };
    const args = buildNativeChromeSyncArgs(snap, 7);
    expect(args.revision).toBe(7);
    expect(args.scope).toBe("scope:test:1");
    expect(args.selected).toBe("m:m-1");
    expect(args.inbox_unread).toBe(4);
    expect((args.projects as Array<{ name: string; color?: string; folders?: string[]; files?: string[] }>)[0]?.name).toBe("Orb Core");
    expect((args.projects as Array<{ name: string; color?: string; folders?: string[]; files?: string[] }>)[0]?.color).toBe("blue");
    expect((args.projects as Array<{ name: string; color?: string; folders?: string[]; files?: string[] }>)[0]?.folders).toEqual(["audits"]);
    expect((args.projects as Array<{ name: string; color?: string; folders?: string[]; files?: string[] }>)[0]?.files).toEqual(["audits/report.md", "README.md"]);
  });

  it("routes the native sidebar \"+\" buttons to New project and New agent in a project or folder", () => {
    const opened: Array<string | null> = [];
    const agents: Array<[string, string]> = [];
    let newProjects = 0;
    const fakeWin = { dispatchEvent: () => true } as unknown as Window & { __ORB_NATIVE_NAV__?: (t: string) => boolean };
    const base = { open: (id: string | null) => { opened.push(id); return true; }, leaveSettings: () => {}, getSidebarOpen: () => true, setSidebarOpen: () => {} };
    const cleanup = installNativeChromeWindowHandlers(
      { ...base, newAgent: (slug, path) => agents.push([slug, path]), newProject: () => { newProjects += 1; } },
      fakeWin,
    );
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-project")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-agent:orb")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-agent:orb:audits/2026: q4")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-agent:")).toBe(false);
    expect(newProjects).toBe(1);
    expect(agents).toEqual([["orb", ""], ["orb", "audits/2026: q4"]]);
    // The handlers own navigation; the bridge must not also open a page named after the target.
    expect(opened).toEqual([]);
    cleanup();
    // A WebView that predates the handlers reports failure instead of navigating somewhere else.
    const cleanupOld = installNativeChromeWindowHandlers(base, fakeWin);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-project")).toBe(false);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-agent:orb")).toBe(false);
    expect(opened).toEqual([]);
    cleanupOld();
  });

  it("installs window.__ORB_SELECT_MISSION__, __ORB_NATIVE_NAV__, __ORB_NATIVE_EXPAND__, and __ORB_TOGGLE_NATIVE_SIDEBAR__", () => {
    const opened: Array<string | null> = [];
    const projects: string[] = [];
    const toggledFolders: string[] = [];
    const expandedEvents: string[] = [];
    const historySteps: Array<-1 | 1> = [];
    let leftSettings = 0;
    let sbOpen = true;
    const fakeWin = {
      dispatchEvent: (ev: Event) => {
        const ce = ev as CustomEvent<{ rowId?: string }>;
        if (ce.type === "orb:native-expand" && ce.detail?.rowId) {
          expandedEvents.push(ce.detail.rowId);
        }
        return true;
      },
    } as unknown as Window & {
      __ORB_SELECT_MISSION__?: (id: string) => boolean;
      __ORB_NATIVE_NAV__?: (t: string) => boolean;
      __ORB_NATIVE_EXPAND__?: (r: string) => boolean;
      __ORB_TOGGLE_NATIVE_SIDEBAR__?: (o?: boolean) => boolean;
    };
    const cleanup = installNativeChromeWindowHandlers(
      {
        open: (id) => {
          opened.push(id);
          return true;
        },
        leaveSettings: () => {
          leftSettings += 1;
        },
        navHistory: (d) => historySteps.push(d),
        getSidebarOpen: () => sbOpen,
        setSidebarOpen: (next) => {
          sbOpen = next;
        },
        selectProject: (slug) => projects.push(slug),
        toggleFolderExpand: (rowId) => toggledFolders.push(rowId),
      },
      fakeWin,
    );

    expect(fakeWin.__ORB_SELECT_MISSION__?.("abc")).toBe(true);
    expect(fakeWin.__ORB_SELECT_MISSION__?.("m:xyz")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("new-agent")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("inbox")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("project:orb")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("folder:orb:audits/2026")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("settings-back")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("history-back")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_NAV__?.("history-forward")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_EXPAND__?.("proj:orb")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_EXPAND__?.("folder:orb:audits")).toBe(true);
    expect(fakeWin.__ORB_TOGGLE_NATIVE_SIDEBAR__?.()).toBe(false);
    expect(sbOpen).toBe(false);

    expect(opened).toEqual(["m:abc", "m:xyz", null, "inbox", null]);
    expect(projects).toEqual(["orb"]);
    expect(toggledFolders).toEqual(["folder:orb:audits/2026"]);
    expect(expandedEvents).toEqual(["proj:orb", "folder:orb:audits"]);
    expect(leftSettings).toBe(1);
    expect(historySteps).toEqual([-1, 1]);

    cleanup();
    expect(fakeWin.__ORB_SELECT_MISSION__).toBeUndefined();
    expect(fakeWin.__ORB_NATIVE_NAV__).toBeUndefined();
    expect(fakeWin.__ORB_NATIVE_EXPAND__).toBeUndefined();
  });

  it("keeps an optimistic live status when a stale project copy has the same updated_at", () => {
    // Send on a stopped mission: the open view patches the live row to running without a newer updated_at.
    const live = makeMission({ id: "m-1", status: "running", updated_at: "2026-11-11T10:05:00Z" });
    const staleProjectCopy = makeMission({ id: "m-1", status: "interrupted", updated_at: "2026-11-11T10:05:00Z", folder: "lean" });
    const other = makeMission({ id: "m-2", status: "completed" });
    const [fixed, untouched] = withLiveExecution([staleProjectCopy, other], new Map([[live.id, live]]));
    expect(fixed.status).toBe("running");
    expect(fixed.folder).toBe("lean");
    expect(untouched).toBe(other);
  });

  it("preserves an optimistic mission rename through withLiveExecution + withRenamedTitles when metadata_updated_at is tied or absent", async () => {
    resetRenames();
    let finishSave!: () => void;
    const pendingSave = new Promise<void>(resolve => {
      finishSave = resolve;
    });
    try {
      const rawLiveRow = makeMission({
        id: "m-1",
        title: "Old Title",
        status: "running",
        metadata_updated_at: "2026-11-11T10:00:00Z",
      });
      const rawProjRow = makeMission({
        id: "m-1",
        title: "Old Title",
        status: "interrupted",
        folder: "lean",
        metadata_updated_at: "2026-11-11T10:00:00Z",
      });
      const unstampedRow = makeMission({
        id: "m-2",
        title: "Unstamped Old",
        status: "completed",
      });

      const op1 = renameOptimistically("mission", "m-1", "Renamed Live Mission", "Old Title", () => pendingSave);
      const op2 = renameOptimistically("mission", "m-2", "Renamed Unstamped", "Unstamped Old", () => pendingSave);

      const liveRows = withRenamedTitles("mission", [rawLiveRow, unstampedRow], m => m.id);
      const liveMap = new Map(liveRows.map(m => [m.id, m]));
      const projectProjected = withRenamedTitles("mission", withLiveExecution([rawProjRow, unstampedRow], liveMap), m => m.id);
      const liveProjected = withRenamedTitles("mission", withLiveExecution(liveRows, liveMap), m => m.id);

      expect(liveProjected.map(m => m.title)).toEqual(["Renamed Live Mission", "Renamed Unstamped"]);
      expect(projectProjected.map(m => [m.title, m.status, m.folder])).toEqual([
        ["Renamed Live Mission", "running", "lean"],
        ["Renamed Unstamped", "completed", "desktop/perf"],
      ]);

      finishSave();
      await Promise.all([op1, op2]);
    } finally {
      resetRenames();
    }
  });

  it("propagates a newer stamped rename into MissionView and resists older getMission snapshots", () => {
    const open = makeMission({
      id: "m-1",
      title: "Old Title",
      metadata_updated_at: "2026-11-11T10:00:00Z",
      updated_at: "2026-11-11T10:10:00Z",
    });
    // Initial row from sidebar has an older updated_at but a newer metadata_updated_at from rename.
    const renamedInitial = makeMission({
      id: "m-1",
      title: "New Title",
      metadata_updated_at: "2026-11-11T10:12:00Z",
      updated_at: "2026-11-11T10:05:00Z",
    });
    const afterRename = mergeIncomingMission(open, renamedInitial);
    expect(afterRename.title).toBe("New Title");
    expect(afterRename.metadata_updated_at).toBe("2026-11-11T10:12:00Z");
    expect(afterRename.updated_at).toBe("2026-11-11T10:10:00Z");

    // A stale poll arriving with newer updated_at but older metadata_updated_at must not revert the title.
    const stalePoll = makeMission({
      id: "m-1",
      title: "Old Title",
      metadata_updated_at: "2026-11-11T10:00:00Z",
      updated_at: "2026-11-11T10:15:00Z",
    });
    const afterStalePoll = mergeIncomingMission(afterRename, stalePoll);
    expect(afterStalePoll.title).toBe("New Title");
    expect(afterStalePoll.metadata_updated_at).toBe("2026-11-11T10:12:00Z");
  });

  it("resolves bulk and keyboard native targets before any single-mission lookup", () => {
    expect(nativeActionTargets("delete", "m-1", "m-1 m-2", "m-9")).toEqual(["m-1", "m-2"]);
    expect(nativeActionTargets("delete", "current", "current", "m-9")).toEqual(["m-9"]);
    expect(nativeActionTargets("delete", "current", "current", null)).toEqual([]);
    expect(nativeActionTargets("move", "m-1 m-2", "default", null)).toEqual(["m-1", "m-2"]);
    expect(nativeActionTargets("archive", "m-1", "", null)).toEqual(["m-1"]);
  });

  it("syncs archived conversations for the native Archived section", () => {
    const snap: NativeChromeSyncSnapshot = {
      scope: "s", selected: null, onSettings: false, isAdmin: false, inboxEnabled: false, inboxUnread: 0,
      settingsBadge: 0, settingsDots: [], projects: [], missions: [], completedMissions: [], projectMissions: {},
      archivedMissions: [makeMission({ id: "m-old", status: "acknowledged" })],
    };
    const args = buildNativeChromeSyncArgs(snap, 1) as { archived_missions: Array<{ id: string; acknowledged: boolean }> };
    expect(args.archived_missions.map(m => [m.id, m.acknowledged])).toEqual([["m-old", true]]);
    expect((buildNativeChromeSyncArgs({ ...snap, archivedMissions: undefined }, 2) as { archived_missions: unknown[] }).archived_missions).toEqual([]);
  });

  it("routes native context-menu actions through __ORB_NATIVE_MISSION_ACTION__", () => {
    const calls: Array<[string, string, string]> = [];
    const fakeWin = { dispatchEvent: () => true } as unknown as Window & {
      __ORB_NATIVE_MISSION_ACTION__?: (a: string, id: string, arg?: string) => boolean;
    };
    const cleanup = installNativeChromeWindowHandlers({
      open: () => true, leaveSettings: () => {}, getSidebarOpen: () => true, setSidebarOpen: () => {},
      missionAction: (action, id, arg) => { calls.push([action, id, arg]); return true; },
    }, fakeWin);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("rename", "m:m-1", "  New title ")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("move", "m-1", "default")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("purge", "m-1")).toBe(false);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("archive", "  ")).toBe(false);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("delete", "m-1", "m-1 m-2")).toBe(true);
    expect(calls).toEqual([["rename", "m-1", "New title"], ["move", "m-1", "default"], ["delete", "m-1", "m-1 m-2"]]);
    cleanup();
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__).toBeUndefined();
  });

  it("routes native project context-menu actions through __ORB_NATIVE_PROJECT_ACTION__", () => {
    const calls: Array<[string, string]> = [];
    const fakeWin = { dispatchEvent: () => true } as unknown as Window & {
      __ORB_NATIVE_PROJECT_ACTION__?: (a: string, slug: string) => boolean;
    };
    const cleanup = installNativeChromeWindowHandlers({
      open: () => true, leaveSettings: () => {}, getSidebarOpen: () => true, setSidebarOpen: () => {},
      projectAction: (action, slug) => { calls.push([action, slug]); return true; },
    }, fakeWin);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("new-agent", "project:verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("new-cloud-agent", "verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("new-folder", "verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("settings", "verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("rename", "verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("archive", "verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("delete", "verity")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("unknown", "verity")).toBe(false);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("delete", "  ")).toBe(false);
    expect(calls).toEqual([
      ["new-agent", "verity"],
      ["new-cloud-agent", "verity"],
      ["new-folder", "verity"],
      ["settings", "verity"],
      ["rename", "verity"],
      ["archive", "verity"],
      ["delete", "verity"],
    ]);
    cleanup();
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__).toBeUndefined();
  });

  it("parses folder destinations and routes cut/paste, move-picker, and inline folder/project rename", () => {
    expect(parseNativeDestination("perso")).toEqual({ slug: "perso", folder: "" });
    expect(parseNativeDestination("proj:perso")).toEqual({ slug: "perso", folder: "" });
    expect(parseNativeDestination("folder:perso:pareto/v2")).toEqual({ slug: "perso", folder: "pareto/v2" });
    expect(parseNativeDestination("perso:/pareto//../v2/")).toEqual({ slug: "perso", folder: "pareto/v2" });
    expect(nativeActionTargets("cut", "m:m-1 m:m-2", "", null)).toEqual(["m-1", "m-2"]);
    expect(nativeActionTargets("move-picker", "m:m-3", "", null)).toEqual(["m-3"]);

    const mCalls: Array<[string, string, string]> = [];
    const pCalls: Array<[string, string, string | undefined]> = [];
    const fakeWin = { dispatchEvent: () => true } as unknown as Window & {
      __ORB_NATIVE_MISSION_ACTION__?: (a: string, id: string, arg?: string) => boolean;
      __ORB_NATIVE_PROJECT_ACTION__?: (a: string, slug: string, arg?: string) => boolean;
    };
    const cleanup = installNativeChromeWindowHandlers({
      open: () => true, leaveSettings: () => {}, getSidebarOpen: () => true, setSidebarOpen: () => {},
      missionAction: (action, id, arg) => { mCalls.push([action, id, arg]); return true; },
      projectAction: (action, slug, arg) => { pCalls.push([action, slug, arg]); return true; },
    }, fakeWin);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("move", "m-1 m-2", "perso:pareto/v2")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("cut", "m:m-1 m:m-2", "")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_MISSION_ACTION__?.("move-picker", "m:m-1", "")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("rename", "folder:perso:pareto", "  pareto-next ")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("paste", "folder:perso:pareto/v2")).toBe(true);
    expect(fakeWin.__ORB_NATIVE_PROJECT_ACTION__?.("cut", "folder:perso:pareto")).toBe(true);
    expect(mCalls).toEqual([
      ["move", "m-1 m-2", "perso:pareto/v2"],
      ["cut", "m-1 m-2", ""],
      ["move-picker", "m-1", ""],
    ]);
    expect(pCalls).toEqual([
      ["rename", "perso:pareto", "pareto-next"],
      ["paste", "perso:pareto/v2", undefined],
      ["cut", "perso:pareto", undefined],
    ]);
    cleanup();
  });

  it("coalesces rapid schedule calls with strictly monotonic revisions", async () => {
    vi.useFakeTimers();
    try {
      const calls: Array<{ cmd: string; args: Record<string, unknown> }> = [];
      const invoke = vi.fn(async (cmd: string, args?: Record<string, unknown>) => {
        calls.push({ cmd, args: args ?? {} });
        return { applied: true };
      });
      const syncer = createNativeChromeSyncer(invoke, 0);
      const baseSnap: NativeChromeSyncSnapshot = {
        scope: "scope:1",
        selected: null,
        onSettings: false,
        isAdmin: true,
        inboxEnabled: true,
        inboxUnread: 0,
        settingsBadge: 0,
        settingsDots: [],
        projects: [],
        missions: [],
        completedMissions: [],
        projectMissions: {},
      };
      // Cold-start snapshot flushes immediately without waiting 16ms.
      syncer.schedule({ ...baseSnap, inboxUnread: 1 });
      expect(calls).toHaveLength(1);
      expect(calls[0]?.args.revision).toBe(1);
      expect(calls[0]?.args.inbox_unread).toBe(1);
      await Promise.resolve();

      // Subsequent non-urgent updates coalesce within the 16ms debounce window.
      syncer.schedule({ ...baseSnap, inboxUnread: 2 });
      syncer.schedule({ ...baseSnap, inboxUnread: 3 });
      expect(calls).toHaveLength(1);
      await vi.advanceTimersByTimeAsync(20);
      expect(calls).toHaveLength(2);
      expect(calls[1]?.args.revision).toBe(2);
      expect(calls[1]?.args.inbox_unread).toBe(3);

      syncer.schedule({ ...baseSnap, inboxUnread: 5 }, true);
      await Promise.resolve();
      expect(calls).toHaveLength(3);
      expect(calls[2]?.args.revision).toBe(3);
      expect(calls[2]?.args.inbox_unread).toBe(5);
      syncer.dispose();

      // A fresh syncer created after a WebView reload starts strictly above prior wall-clock revisions.
      vi.setSystemTime(new Date("2026-11-12T04:30:00Z"));
      const reloadedA = createNativeChromeSyncer(invoke);
      reloadedA.schedule(baseSnap, true);
      await Promise.resolve();
      const revBeforeReload = calls[3]?.args.revision as number;
      expect(revBeforeReload).toBeGreaterThan(1_000_000_000_000);
      reloadedA.dispose();

      vi.setSystemTime(new Date("2026-11-12T04:30:01Z"));
      const reloadedB = createNativeChromeSyncer(invoke);
      reloadedB.schedule(baseSnap, true);
      await Promise.resolve();
      const revAfterReload = calls[4]?.args.revision as number;
      expect(revAfterReload).toBeGreaterThan(revBeforeReload);
      reloadedB.dispose();
    } finally {
      vi.useRealTimers();
    }
  });
});

it("a narrow WebView collapses its sidebar only when it draws the sidebar itself", async () => {
  const { shouldAutoCollapseSidebar } = await import("../src/nativeChromeBridge");
  expect(shouldAutoCollapseSidebar(true, false)).toBe(true);
  expect(shouldAutoCollapseSidebar(false, false)).toBe(false);
  // Hybrid Native Chrome: the sidebar is a native pane beside the WebView.
  expect(shouldAutoCollapseSidebar(true, true)).toBe(false);
  expect(shouldAutoCollapseSidebar(false, true)).toBe(false);
});
