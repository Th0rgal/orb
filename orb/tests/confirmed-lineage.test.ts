import { afterEach, expect, it, vi } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/confirmed-lineage.json";
import { buildNativeChromeSyncArgs } from "../src/nativeChromeBridge";
import * as api from "../src/api";
import { latestVersionId, linkSupersedeChains } from "../src/missionTree";
import { mergeMission, resetMissionHierarchy, stickHierarchy } from "../src/missionHierarchy";
import { lookupMissionById, resetMissionLookup, seedKnownMissions } from "../src/missionLookup";

afterEach(() => {
  resetMissionHierarchy();
  resetMissionLookup();
  vi.restoreAllMocks();
});

for (const { name, missions, expected } of fixture.cases) {
  it(name, () => {
    const rows = missions as unknown as api.Mission[];
    const byId = new Map(rows.map(row => [row.id, row]));
    expect(latestVersionId("a", id => byId.get(id))).toBe(expected);
    const worker = { id: "worker", parent_mission_id: "a" };
    const [linked] = linkSupersedeChains([worker], rows);
    expect(linked.parent_mission_id).toBe(expected);
    if (rows.some(m => m.lineage)) {
      const args = buildNativeChromeSyncArgs({
        scope:"test", selected:null, onSettings:false, isAdmin:false, inboxEnabled:false,
        inboxUnread:0, settingsBadge:0, settingsDots:[], projects:[], projectMissions:{},
        missions:[worker as api.Mission], completedMissions:rows,
      }, 1);
      expect(args.missions).toMatchObject([{parent_mission_id:expected}]);
      expect((args.completed_missions as api.Mission[])[0].superseded_by_mission_id).toBe("");
    }
  });
}

const original = fixture.cases[0].missions[0] as unknown as api.Mission;
const reopened = { ...original, status:"active", superseded_by_mission_id:"", state_revision:91,
  lineage:{ kind:"current" as const, revision:91 } };

it("keeps a confirmed reopen through a stale detail read and a partial patch", () => {
  const result = mergeMission(original, reopened);
  expect(result).toMatchObject({ status:"active", superseded_by_mission_id:"", state_revision:91 });
  expect(mergeMission(result, original)).toMatchObject(reopened);
  expect(stickHierarchy(original).superseded_by_mission_id).toBe("");
  expect(mergeMission(result, {id:"a", status:"running"}, "partial").superseded_by_mission_id).toBe("");
});

it("accepts an explicit reopen even for a source-only viewer", () => {
  const hidden = { ...original, lineage: { kind:"incomplete" as const, revision:90 } };
  expect(mergeMission(hidden, reopened)).toMatchObject(reopened);
});

it("refuses conflicting direct links at the same revision", () => {
  const disputed = mergeMission(original, { ...original, superseded_by_mission_id:"d" });
  expect(disputed.lineage?.kind).toBe("conflict");
  expect(latestVersionId("a", () => disputed)).toBe("a");
  expect(mergeMission(disputed, reopened)).toMatchObject(reopened);
});

it("retains generic supersession when an unverified clear arrives", () => {
  const generic = { ...original, lineage:undefined, status:"superseded" };
  expect(mergeMission(generic,reopened).superseded_by_mission_id).toBe("b");
});

it("does not accept an older refresh with a later wall clock timestamp", async () => {
  let finish!: (row:api.Mission) => void;
  vi.spyOn(api,"getMission").mockImplementation(() => new Promise(resolve => {finish=resolve;}));
  seedKnownMissions([original],0);
  lookupMissionById("a",60001);
  seedKnownMissions([reopened],60002);
  finish({...original,updated_at:"2099-01-01T00:00:00Z"});
  await Promise.resolve();
  expect(lookupMissionById("a",60003)).toMatchObject(reopened);
});

it("uses the freshest overlapping snapshot for native placement and worker routing", () => {
  const rows = fixture.cases[0].missions as unknown as api.Mission[];
  const worker = { id:"worker", parent_mission_id:"a" } as api.Mission;
  for (const duplicate of [
    { ...rows[1], state_revision:2 },
    { ...rows[1], run_generation:1, state_revision:99 },
  ]) {
    for (const [first, last] of [[rows[1], duplicate], [duplicate, rows[1]]]) {
      const args = buildNativeChromeSyncArgs({
        scope:"test", selected:null, onSettings:false, isAdmin:false, inboxEnabled:false,
        inboxUnread:0, settingsBadge:0, settingsDots:[], projects:[], projectMissions:{p:[last]},
        missions:[worker], completedMissions:[rows[0], first, rows[2]],
      }, 1);
      expect(args.missions).toMatchObject([{parent_mission_id:"c"}]);
    }
  }
  expect(linkSupersedeChains([worker], [reopened, ...rows])[0].parent_mission_id).toBe("a");
});
