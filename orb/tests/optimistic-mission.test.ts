import { afterEach, expect, it, vi } from "vitest";
import { clearConnection, setConnection } from "../src/api";
import { prefetchTranscript } from "../src/missionCache";
import { isOptimisticMissionId, OPTIMISTIC_MISSION_PREFIX, reconcileMissionList, type Misses } from "../src/missionHierarchy";

afterEach(() => {
  clearConnection();
  vi.unstubAllGlobals();
});

it("preserves optimistic pending:* missions across full server reconciliations", () => {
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

  // Even after many full (non-partial) refreshes over time, the optimistic row stays intact.
  let cur = prev;
  for (let i = 0; i < 10; i++) {
    cur = reconcileMissionList(cur, next, misses, false, 1_000_000 + i * 60_000);
  }
  expect(cur.map((m) => m.id)).toEqual(["m-1", optId]);
  expect(misses.has(optId)).toBe(false);
});

it("prefetchTranscript ignores optimistic pending:* mission IDs", () => {
  setConnection("http://opt-prefetch.test", "test");
  const fetcher = vi.fn();
  vi.stubGlobal("fetch", fetcher);

  prefetchTranscript(`${OPTIMISTIC_MISSION_PREFIX}launch-2`);
  expect(fetcher).not.toHaveBeenCalled();
});
