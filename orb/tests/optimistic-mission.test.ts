import { afterEach, describe, expect, it, vi } from "vitest";
import { clearConnection, isAbortError, RequestTimeoutError, setConnection } from "../src/api";
import { prefetchTranscript } from "../src/missionCache";
import { isOptimisticMissionId, OPTIMISTIC_MISSION_PREFIX, reconcileMissionList, sidebarCacheRows, trackOptimisticCreate, type Misses } from "../src/missionHierarchy";
import { LAUNCH_CHECK_TIMEOUT_MS, LAUNCH_TIMEOUT_MESSAGE, launchDeadline, launchRefusal } from "../src/missionLaunch";
import { loadPersistedSidebar, resetPersistentCacheMemoryForTest, savePersistedSidebar } from "../src/persistentCache";

afterEach(() => {
  clearConnection();
  vi.unstubAllGlobals();
});

it("keeps an optimistic pending:* row only while its create is in flight", () => {
  const optId = `${OPTIMISTIC_MISSION_PREFIX}launch-1`;
  expect(isOptimisticMissionId(optId)).toBe(true);
  expect(isOptimisticMissionId("m-real-1")).toBe(false);
  expect(isOptimisticMissionId(null)).toBe(false);

  const misses: Misses = new Map();
  const prev = [
    { id: optId, title: "Analyse ce plan", status: "pending" },
    { id: "m-1", title: "Existing", status: "active" },
  ];
  const next = [{ id: "m-1", title: "Existing", status: "active" }];

  // While the create runs, full refreshes keep the placeholder and never count it missing.
  const settle = trackOptimisticCreate(optId);
  let cur = prev;
  for (let i = 0; i < 10; i++) {
    cur = reconcileMissionList(cur, next, misses, false, 1_000_000 + i * 60_000);
  }
  expect(cur.map((m) => m.id)).toEqual(["m-1", optId]);
  expect(misses.has(optId)).toBe(false);

  // Once it settles, the next answer (partial or full) drops it at once.
  settle();
  expect(reconcileMissionList(cur, next, misses, true).map((m) => m.id)).toEqual(["m-1"]);
  expect(reconcileMissionList(cur, next, misses, false).map((m) => m.id)).toEqual(["m-1"]);
});

it("a placeholder no create owns (restored from an old cache) goes on the first answer", () => {
  const stranded = { id: `${OPTIMISTIC_MISSION_PREFIX}79e29e5c`, title: "Never started", status: "pending" };
  const out = reconcileMissionList([stranded], [{ id: "m-1", status: "active" }], new Map(), true);
  expect(out.map((m) => m.id)).toEqual(["m-1"]);
});

describe("create → persist → restart", () => {
  const win = window as unknown as { __ORB_DESKTOP__?: unknown };
  afterEach(() => {
    delete win.__ORB_DESKTOP__;
    resetPersistentCacheMemoryForTest();
  });

  it("never writes a placeholder to the sidebar cache, and drops one an older cache still holds", async () => {
    const disk = new Map<string, string>();
    win.__ORB_DESKTOP__ = {
      core: {
        invoke: async (cmd: string, args?: Record<string, unknown>) => {
          if (cmd === "ui_cache_put") { disk.set(`${args?.kind}:${args?.key}`, String(args?.raw ?? "")); return null; }
          if (cmd === "ui_cache_get") return disk.get(`${args?.kind}:${args?.key}`) ?? null;
          throw new Error("unknown desktop command");
        },
      },
    };
    const optId = `${OPTIMISTIC_MISSION_PREFIX}launch-3`;
    const rows = [
      { id: optId, title: "Starting", status: "pending", history: [] },
      { id: "m-1", title: "Existing", status: "active", history: [{ role: "user" }] },
    ];

    // The create is in flight when a refresh persists the sidebar; then the app quits.
    const settle = trackOptimisticCreate(optId);
    await savePersistedSidebar("scope", { missions: sidebarCacheRows(rows), completedMissions: [], projects: [] });
    settle();
    resetPersistentCacheMemoryForTest();
    const restored = await loadPersistedSidebar<{ id: string; history?: unknown[] }>("scope");
    expect(restored?.missions.map((m) => m.id)).toEqual(["m-1"]);
    expect(restored?.missions[0]?.history).toBeUndefined();

    // A cache written by an older build still holds the placeholder: the reader drops it too.
    await savePersistedSidebar("old", { missions: rows, completedMissions: [], projects: [] });
    resetPersistentCacheMemoryForTest();
    const old = await loadPersistedSidebar<{ id: string; history?: unknown[] }>("old");
    expect(sidebarCacheRows(old?.missions ?? []).map((m) => m.id)).toEqual(["m-1"]);
  });
});

describe("a create that hangs", () => {
  afterEach(() => { vi.useRealTimers(); });

  it("fails after the launch deadline with a message that says Retry is safe", async () => {
    vi.useFakeTimers();
    const hung = launchDeadline(new Promise<never>(() => {}));
    const caught = hung.catch((e: unknown) => e);
    await vi.advanceTimersByTimeAsync(LAUNCH_CHECK_TIMEOUT_MS);
    const error = await caught;
    expect(isAbortError(error)).toBe(true);
    expect(launchRefusal(error)).toEqual({ kind: "other", message: LAUNCH_TIMEOUT_MESSAGE });
    // The create POST's own deadline gets the same answer.
    expect(launchRefusal(new RequestTimeoutError()).message).toBe(LAUNCH_TIMEOUT_MESSAGE);
  });

  it("passes the checks' answer through when they finish in time", async () => {
    await expect(launchDeadline(Promise.resolve(7))).resolves.toBe(7);
  });
});

it("prefetchTranscript ignores optimistic pending:* mission IDs", () => {
  setConnection("http://opt-prefetch.test", "test");
  const fetcher = vi.fn();
  vi.stubGlobal("fetch", fetcher);

  prefetchTranscript(`${OPTIMISTIC_MISSION_PREFIX}launch-2`);
  expect(fetcher).not.toHaveBeenCalled();
});
