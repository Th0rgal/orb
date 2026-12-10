import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { isArchivedMission } from "../src/missionStatus";
import { latestVersionId, linkSupersedeChains, missionTreeRows, isSupersededInTree, nestMissions, type NestedMission } from "../src/missionTree";

type Row = { id: string; title?: string; status: string; project?: string; parent_mission_id?: string | null; superseded_by_mission_id?: string; tags?: string[]; created_at?: string; updated_at?: string };
type Case = { name: string; missions: Row[]; expected: [string, number, boolean][]; open: [string, string][] };
const fixture = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), "..", "..", "shared", "orb-spec", "fixtures", "supersede-chain.json"), "utf8")) as { cases: Case[] };

/** The project tree as `ProjectFiles.tsx` builds it: link chains, hide archived/superseded rows, nest with every known row. */
function projectTree(rows: Row[]): [string, number, boolean][] {
  const all = linkSupersedeChains(rows);
  const byId = new Map(all.map(m => [m.id, m]));
  const visible = missionTreeRows(all, m => !isArchivedMission(m) && !isSupersededInTree(m, byId));
  const out: [string, number, boolean][] = [];
  const walk = (node: NestedMission<Row>, depth: number) => {
    out.push([node.mission.id, depth, Boolean(node.version)]);
    for (const child of node.children) walk(child, depth + 1);
  };
  for (const root of nestMissions(visible, { known: all })) walk(root, 0);
  return out;
}

describe("F3 supersede chains (shared fixture)", () => {
  for (const c of fixture.cases) {
    it(`${c.name}: one row for the chain`, () => {
      expect(projectTree(c.missions)).toEqual(c.expected);
    });
    it(`${c.name}: an old id opens the newest version`, () => {
      const byId = new Map(c.missions.map(m => [m.id, m]));
      for (const [id, head] of c.open) expect(latestVersionId(id, x => byId.get(x))).toBe(head);
    });
  }

  it("keeps the natation head at the root when only the live version is listed", () => {
    const natation = fixture.cases.find(c => c.name === "natation_chain")!.missions;
    const head = natation[2];
    const roots = nestMissions([head], { known: natation });
    expect(roots.map(r => [r.mission.id, r.children.length])).toEqual([[head.id, 0]]);
  });

  it("returns the same rows when no chain exists", () => {
    const rows: Row[] = [{ id: "a", status: "active" }, { id: "b", status: "active", parent_mission_id: "a" }];
    expect(linkSupersedeChains(rows)).toBe(rows);
  });
});
