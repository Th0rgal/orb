/**
 * Optimistic client state never reaches a persistent cache
 * (docs/specs/client-persistence.md). The rule is checked against the fixture
 * iOS and Android load too; the choke point is checked end to end, with
 * callers that forget to filter.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterEach, describe, expect, it } from "vitest";
import { OPTIMISTIC_MISSION_PREFIX, persistableMissionRows } from "../src/persistableState";
import { loadPersistedSidebar, loadPersistedTranscript, resetPersistentCacheMemoryForTest, savePersistedSidebar, savePersistedTranscript } from "../src/persistentCache";

type Row = { id: string; [key: string]: unknown };
const fixture = JSON.parse(readFileSync(
  join(dirname(fileURLToPath(import.meta.url)), "..", "..", "shared", "orb-spec", "fixtures", "persistable-missions.json"),
  "utf8",
)) as { optimistic_prefix: string; cases: Array<{ name: string; rows: Row[]; persisted: string[] }> };

describe("shared/orb-spec/fixtures/persistable-missions.json", () => {
  it("uses the same optimistic prefix", () => {
    expect(OPTIMISTIC_MISSION_PREFIX).toBe(fixture.optimistic_prefix);
  });
  for (const c of fixture.cases) {
    it(c.name, () => {
      expect(persistableMissionRows(c.rows).map((row) => row.id)).toEqual(c.persisted);
    });
  }
  it("returns the same array when nothing is dropped", () => {
    const rows = [{ id: "m-1" }];
    expect(persistableMissionRows(rows)).toBe(rows);
  });
});

describe("the persistent cache is the choke point", () => {
  const win = window as unknown as { __ORB_DESKTOP__?: unknown };
  const disk = new Map<string, string>();
  const installDisk = () => {
    win.__ORB_DESKTOP__ = {
      core: {
        invoke: async (cmd: string, args?: Record<string, unknown>) => {
          if (cmd === "ui_cache_put") { disk.set(`${args?.kind}:${args?.key}`, String(args?.raw ?? "")); return null; }
          if (cmd === "ui_cache_get") return disk.get(`${args?.kind}:${args?.key}`) ?? null;
          throw new Error("unknown desktop command");
        },
      },
    };
  };
  afterEach(() => {
    delete win.__ORB_DESKTOP__;
    disk.clear();
    resetPersistentCacheMemoryForTest();
  });

  const placeholder = { id: `${OPTIMISTIC_MISSION_PREFIX}launch-9`, title: "Starting", status: "pending" };
  const parent = { id: "m-parent", status: "unknown", orb_placeholder: true };
  const real = { id: "m-1", title: "Real", status: "active" };

  it("a caller that forgets to filter still writes no client-made row", async () => {
    installDisk();
    await savePersistedSidebar("scope", {
      missions: [placeholder, real, parent],
      completedMissions: [placeholder],
      projects: [],
      projectMissions: { orb: [placeholder, real] },
    });
    const raw = disk.get("sidebar:scope") ?? "";
    expect(raw).toContain("m-1");
    expect(raw).not.toContain(OPTIMISTIC_MISSION_PREFIX);
    expect(raw).not.toContain("orb_placeholder");
    // The in-memory mirror holds what disk holds.
    const mem = await loadPersistedSidebar<Row>("scope");
    expect(mem?.missions.map((m) => m.id)).toEqual(["m-1"]);
    expect(mem?.projectMissions?.orb.map((m) => m.id)).toEqual(["m-1"]);
  });

  it("rows an older build stored are dropped on read", async () => {
    installDisk();
    disk.set("sidebar:old", JSON.stringify({ scope: "old", savedAt: 1, missions: [placeholder, real], completedMissions: [parent], projects: [] }));
    const restored = await loadPersistedSidebar<Row>("old");
    expect(restored?.missions.map((m) => m.id)).toEqual(["m-1"]);
    expect(restored?.completedMissions).toEqual([]);
  });

  it("a placeholder's transcript is never persisted", async () => {
    installDisk();
    await savePersistedTranscript("scope", placeholder.id, { stream: [], items: [] });
    expect([...disk.keys()].some((key) => key.includes(OPTIMISTIC_MISSION_PREFIX))).toBe(false);
    expect(await loadPersistedTranscript("scope", placeholder.id)).toBeNull();
  });
});
