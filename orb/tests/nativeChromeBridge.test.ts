import { afterEach, describe, expect, it, vi } from "vitest";
import { missionSnapshotOwners } from "../src/missionHierarchy";
import type { Mission } from "../src/api";
import {
  applyPendingFileMoves,
  createNativeChromeSyncer,
  installNativeChromeWindowHandlers,
  serializeNativeChromeMission,
  withLiveExecution,
  type NativeChromeSyncSnapshot,
} from "../src/nativeChromeBridge";

const base = { id: "m1", title: "T", status: "failed", created_at: "2026-11-19T00:00:00Z" } as Mission;

const makeSnap = (overrides: Partial<NativeChromeSyncSnapshot> = {}): NativeChromeSyncSnapshot => ({
  scope: "https://orb.example:1",
  selected: "m:m1",
  onSettings: false,
  isAdmin: true,
  inboxEnabled: true,
  inboxUnread: 0,
  settingsBadge: 0,
  settingsDots: [],
  projects: [],
  missions: [base],
  completedMissions: [],
  projectMissions: {},
  ...overrides,
});

afterEach(() => {
  vi.useRealTimers();
  delete (window as unknown as Record<string, unknown>).__ORB_NATIVE_SYNC_BRIDGE__;
  delete (window as unknown as Record<string, unknown>).webkit;
});

describe("serializeNativeChromeMission", () => {
  it("marks a mission tagged archived as acknowledged", () => {
    expect(serializeNativeChromeMission({ ...base, tags: ["pr-writer", "archived"] }).acknowledged).toBe(true);
  });
  it("keeps an untagged failed mission visible", () => {
    expect(serializeNativeChromeMission({ ...base, tags: ["pr-writer"] }).acknowledged).toBe(false);
  });
});

describe("withLiveExecution", () => {
  it("settles both copies before selection and accepts the next live turn", () => {
    const running = { ...base, status: "running", run_generation: 1, state_revision: 10 };
    const blocked = { ...running, status: "awaiting_user", state_revision: 11,
      terminal_reason: "remote_goal_blocked" };
    const copies = [running, blocked];
    const owners = missionSnapshotOwners([blocked], [running]);
    expect(withLiveExecution(copies, owners).map(m => m.status)).toEqual(["awaiting_user", "awaiting_user"]);
    for (const resumed of [{ ...running, state_revision: 11 }, { ...running, run_generation: 2 }]) {
      const next = missionSnapshotOwners([blocked], [resumed]);
      expect(withLiveExecution(copies, next).map(m => m.status)).toEqual(["running", "running"]);
    }
  });

  it("propagates fresher renamed title from live owner onto stale per-project copy", () => {
    const staleProjectCopy = {
      ...base,
      title: "Razr 60 Ultra AirDrop",
      updated_at: "2026-11-24T18:53:51Z",
    } as Mission;
    const liveOwner = {
      ...base,
      title: "airdrop",
      status: "active",
      updated_at: "2026-11-24T18:53:51Z",
      metadata_updated_at: "2026-11-26T08:59:23Z",
    } as Mission;
    const [merged] = withLiveExecution([staleProjectCopy], new Map([["m1", liveOwner]]));
    expect(merged.title).toBe("airdrop");
    expect(merged.status).toBe("active");
    expect(merged.metadata_updated_at).toBe("2026-11-26T08:59:23Z");
  });
});

describe("createNativeChromeSyncer", () => {
  it("flushes selection and immediate rename changes synchronously without waiting for 16ms timer", async () => {
    vi.useFakeTimers();
    const calls: Array<Record<string, unknown>> = [];
    const invoke = vi.fn(async (_cmd: string, args?: Record<string, unknown>) => {
      calls.push(args ?? {});
      return { applied: true };
    });
    const syncer = createNativeChromeSyncer(invoke as never, 100);
    syncer.schedule(makeSnap({ selected: "m:m1" }));
    expect(calls).toHaveLength(1);
    expect(calls[0].selected).toBe("m:m1");

    // Switching selected mission flushes immediately without advancing timers.
    syncer.schedule(makeSnap({ selected: "m:m2" }));
    await Promise.resolve();
    expect(calls).toHaveLength(2);
    expect(calls[1].selected).toBe("m:m2");

    // Identical snapshot is deduplicated.
    syncer.schedule(makeSnap({ selected: "m:m2" }));
    vi.advanceTimersByTime(20);
    await Promise.resolve();
    expect(calls).toHaveLength(2);

    // Immediate rename flushes synchronously without waiting 16ms.
    syncer.schedule(makeSnap({ selected: "m:m2", missions: [{ ...base, title: "airdrop" }] }), true);
    await Promise.resolve();
    expect(calls).toHaveLength(3);
    expect((calls[2].missions as Array<{ title: string }>)[0].title).toBe("airdrop");
    syncer.dispose();
  });

  it("coalesces concurrent schedules behind a single in-flight RPC", async () => {
    let resolveFirst!: () => void;
    const calls: Array<Record<string, unknown>> = [];
    let count = 0;
    const invoke = vi.fn((_cmd: string, args?: Record<string, unknown>) => {
      calls.push(args ?? {});
      count += 1;
      if (count === 1) {
        return new Promise((res) => {
          resolveFirst = () => res({ applied: true });
        });
      }
      return Promise.resolve({ applied: true });
    });
    const syncer = createNativeChromeSyncer(invoke as never, 200);
    syncer.schedule(makeSnap({ selected: "m:first" }));
    expect(calls).toHaveLength(1);

    // Rapid updates while first RPC is in flight must NOT open additional concurrent RPCs.
    syncer.schedule(makeSnap({ selected: "m:second" }));
    syncer.schedule(makeSnap({ selected: "m:third" }));
    expect(calls).toHaveLength(1);

    resolveFirst();
    await Promise.resolve();
    await Promise.resolve();
    expect(calls).toHaveLength(2);
    expect(calls[1].selected).toBe("m:third");
    syncer.dispose();
  });

  it("uses orbNative postMessage fast path when __ORB_NATIVE_SYNC_BRIDGE__ is enabled", () => {
    const posted: Array<Record<string, unknown>> = [];
    (window as unknown as Record<string, unknown>).__ORB_NATIVE_SYNC_BRIDGE__ = true;
    (window as unknown as Record<string, unknown>).webkit = {
      messageHandlers: {
        orbNative: {
          postMessage: (msg: Record<string, unknown>) => posted.push(msg),
        },
      },
    };
    const syncer = createNativeChromeSyncer(undefined, 300);
    syncer.schedule(makeSnap({ selected: "m:d186" }));
    expect(posted).toHaveLength(1);
    expect(posted[0].command).toBe("native_chrome_sync_state");
    const parsed = JSON.parse(String(posted[0].args));
    expect(parsed.command).toBe("native_chrome_sync_state");
    expect(parsed.args.selected).toBe("m:d186");
    expect(parsed.args.revision).toBe(301);
    syncer.dispose();
  });

  it("falls back from orbNative postMessage to direct invoke when payload exceeds WPE IPC cap", async () => {
    const posted: Array<Record<string, unknown>> = [];
    const invoked: Array<{ cmd: string; args?: Record<string, unknown> }> = [];
    (window as unknown as Record<string, unknown>).__ORB_NATIVE_SYNC_BRIDGE__ = true;
    (window as unknown as Record<string, unknown>).webkit = {
      messageHandlers: {
        orbNative: {
          postMessage: (msg: Record<string, unknown>) => posted.push(msg),
        },
      },
    };
    (window as unknown as Record<string, unknown>).__TAURI__ = {
      core: {
        invoke: async (cmd: string, args?: Record<string, unknown>) => {
          invoked.push({ cmd, args });
          return { applied: true };
        },
      },
    };
    const bigMissions = Array.from({ length: 1200 }, (_, i) => ({
      id: `m-big-${i}`,
      title: `Mission ${i} with enough title padding to exceed the 192 KiB IPC threshold`,
      status: i === 0 ? "active" : "completed",
      project: "refinery",
      folder: "layer-3",
      created_at: "2026-12-16T10:00:00Z",
      updated_at: "2026-12-16T10:18:40Z",
      history: [],
    }));
    const syncer = createNativeChromeSyncer(undefined, 400);
    syncer.schedule(makeSnap({ selected: "m:m-big-0", missions: bigMissions }));
    await Promise.resolve();
    await Promise.resolve();
    expect(invoked).toHaveLength(1);
    expect(invoked[0].cmd).toBe("native_chrome_sync_state");
    expect(invoked[0].args?.selected).toBe("m:m-big-0");
    expect(invoked[0].args?.revision).toBe(401);
    expect(posted).toEqual([{ command: "__leanui_rows_changed" }]);
    syncer.dispose();
    delete (window as unknown as Record<string, unknown>).__TAURI__;
  });
});

describe("applyPendingFileMoves and cancel-cut", () => {
  it("optimistically moves cut folders, nested subfolders, and files into destination", () => {
    const folders = { ethereum: ["audits", "audits/pareto", "audits/pareto/notes"], perso: ["rzr"] };
    const files = { ethereum: ["audits/pareto/report.md", "readme.md"], perso: [] };
    const moves = new Map([
      [
        "file:ethereum:audits/pareto",
        {
          kind: "file" as const,
          fromProject: "ethereum",
          toProject: "perso",
          fromPath: "audits/pareto",
          path: "rzr/pareto",
          directory: true,
        },
      ],
    ]);
    const next = applyPendingFileMoves(folders, files, moves);
    expect(next.folders.ethereum).toEqual(["audits"]);
    expect(next.folders.perso).toEqual(["rzr", "rzr/pareto", "rzr/pareto/notes"]);
    expect(next.files.ethereum).toEqual(["readme.md"]);
    expect(next.files.perso).toEqual(["rzr/pareto/report.md"]);
  });

  it("dispatches cancel-cut through __ORB_NATIVE_PROJECT_ACTION__", () => {
    const actions: Array<{ action: string; slug: string }> = [];
    const cleanup = installNativeChromeWindowHandlers({
      open: () => true,
      leaveSettings: () => {},
      getSidebarOpen: () => true,
      setSidebarOpen: () => {},
      projectAction: (action, slug) => {
        actions.push({ action, slug });
        return true;
      },
    });
    const win = window as unknown as { __ORB_NATIVE_PROJECT_ACTION__?: (a: string, s: string) => boolean };
    expect(win.__ORB_NATIVE_PROJECT_ACTION__?.("cancel-cut", "_")).toBe(true);
    expect(actions).toEqual([{ action: "cancel-cut", slug: "_" }]);
    cleanup();
  });
});

it("recovers navigation when the previous locald reply never arrives", async () => {
  vi.useFakeTimers();
  let resolveFirst!: () => void;
  const invoke = vi.fn().mockImplementationOnce(() => new Promise<void>(r => { resolveFirst = r; }))
    .mockResolvedValue({ applied: true });
  const syncer = createNativeChromeSyncer(invoke, 25);
  syncer.schedule(makeSnap({ selected: "m:relay" }));
  syncer.schedule(makeSnap({ selected: "m:lucid" }));
  await vi.advanceTimersByTimeAsync(5001);
  expect(invoke.mock.calls[1][1].selected).toBe("m:lucid");
  resolveFirst();
  await Promise.resolve();
  syncer.schedule(makeSnap({ selected: "m:lucid" }), true);
  expect(invoke).toHaveBeenCalledTimes(2);
  syncer.dispose();
});
