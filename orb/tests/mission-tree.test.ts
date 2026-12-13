import { expect, test } from "vitest";
import { countNested, countVersions, forkLeaders, forkTitle, missionParent, versionLabel, holds, nestMissions, missionSubtree, missionTreeRows, archiveOnlyRows, isClientPlacement, isSupersededMission, isSupersededInTree, ARCHIVE_DAY_MS, ARCHIVE_WEEK_MS, filterArchivedMissionsByAge, expandMissionDescendants } from "../src/missionTree";

const m = (id: string, parent?: string, status = "completed", tags?: string[], superseded_by_mission_id?: string) => ({ id, parent_mission_id: parent, status, tags, superseded_by_mission_id });

test("missions are placed inside the mission that launched them", () => {
  const roots = nestMissions([m("boss"), m("w1", "boss", "active"), m("other"), m("w2", "boss"), m("w1a", "w1", "active")]);
  expect(roots.map(r => r.mission.id)).toEqual(["boss", "other"]);
  expect(roots[0].children.map(c => c.mission.id)).toEqual(["w1", "w2"]);
  expect(roots[0].children[0].children.map(c => c.mission.id)).toEqual(["w1a"]);
  expect(countNested(roots[0])).toBe(3);
  expect(countNested(roots[0], mission => mission.status === "active")).toBe(2);
  expect(holds(roots[0], "w1a")).toBe(true);
  expect(holds(roots[1], "w1a")).toBe(false);
});

test("a mission whose parent is absent, or that would close a loop, stays at the top", () => {
  expect(nestMissions([m("orphan", "archived-boss")]).map(r => r.mission.id)).toEqual(["orphan"]);
  const loop = nestMissions([m("a", "b"), m("b", "a"), m("self", "self")]);
  const all = (nodes: typeof loop): string[] => nodes.flatMap(n => [n.mission.id, ...all(n.children)]);
  expect(all(loop).sort()).toEqual(["a", "b", "self"]);
  expect(loop.map(r => r.mission.id)).toContain("self");
});

test("callback-created reviews nest under their verified source, with explicit ownership taking priority", () => {
 const roots=nestMissions([m("source"),m("owner"),{...m("review"),callback_parent_mission_id:"source"},{...m("explicit","owner"),callback_parent_mission_id:"source"}]);
 expect(roots.map(r=>r.mission.id)).toEqual(["source","owner"]);
 expect(roots[0].children.map(r=>r.mission.id)).toEqual(["review"]);
 expect(roots[1].children.map(r=>r.mission.id)).toEqual(["explicit"]);
});

test("missionSubtree collects spawned subagents at any depth, including callback children, without looping", () => {
  const rows = [
    m("grandchild", "child"),
    { ...m("callback-child"), callback_parent_mission_id: "parent" },
    m("child", "parent"),
    m("parent"),
    m("unrelated"),
    m("loop-a", "loop-b"),
    m("loop-b", "loop-a"),
  ];
  expect(missionSubtree(rows, ["parent"]).map(r => r.id)).toEqual([
    "grandchild",
    "callback-child",
    "child",
    "parent",
  ]);
  expect(missionSubtree(rows, ["loop-a"]).map(r => r.id)).toEqual(["loop-a", "loop-b"]);
});

test("archiving a parent does not turn its visible worker into a root conversation",()=>{
 const rows=[m('parent',undefined,'acknowledged'),m('child','parent'),m('archived',undefined,'acknowledged')];
 const roots=nestMissions(missionTreeRows(rows,m=>m.status!=='acknowledged'));
 expect(roots.map(r=>r.mission.id)).toEqual(['parent']);
 expect(roots[0].children.map(r=>r.mission.id)).toEqual(['child']);
 expect(roots[0].mission.status).toBe('acknowledged');
});

test("an archived ancestor is shown once and returns to archives when its last child is archived",()=>{
 const parent=m("parent",undefined,"acknowledged"), child=m("child","parent");
 const rows=[parent,child,m("other",undefined,"acknowledged")];
 expect(archiveOnlyRows(rows,missionTreeRows(rows,m=>m.status!=="acknowledged")).map(m=>m.id)).toEqual(["other"]);
 child.status="acknowledged";
 expect(archiveOnlyRows(rows,missionTreeRows(rows,m=>m.status!=="acknowledged")).map(m=>m.id)).toEqual(["parent","child","other"]);
});

test("filterArchivedMissionsByAge filters all, older than 1 day, and older than 1 week", () => {
  const now = Date.UTC(2026, 9, 6, 12, 0, 0);
  const rows = [
    { id: "fresh", updated_at: new Date(now - 2 * 60 * 60 * 1000).toISOString() },
    { id: "two-days", updated_at: new Date(now - 2 * ARCHIVE_DAY_MS).toISOString() },
    { id: "eight-days", updated_at: new Date(now - 8 * ARCHIVE_DAY_MS).toISOString() },
    { id: "created-fallback", updated_at: "", created_at: new Date(now - 10 * ARCHIVE_DAY_MS).toISOString() },
  ];
  expect(filterArchivedMissionsByAge(rows, undefined, now).map(r => r.id)).toEqual(["fresh", "two-days", "eight-days", "created-fallback"]);
  expect(filterArchivedMissionsByAge(rows, ARCHIVE_DAY_MS, now).map(r => r.id)).toEqual(["two-days", "eight-days", "created-fallback"]);
  expect(filterArchivedMissionsByAge(rows, ARCHIVE_WEEK_MS, now).map(r => r.id)).toEqual(["eight-days", "created-fallback"]);
});

test("expandMissionDescendants transitively includes known children and callback reviews", () => {
  const rows = [
    m("root"),
    m("child-1", "root"),
    m("grandchild", "child-1"),
    { ...m("callback-child"), callback_parent_mission_id: "root" },
    m("unrelated"),
  ];
  expect(expandMissionDescendants(["root"], rows)).toEqual([
    "root",
    "child-1",
    "grandchild",
    "callback-child",
  ]);
});

test("superseded child missions and their stopped descendants are excluded unless selected or still running", () => {
  const rows = [
    m("yukon-all", undefined, "active"),
    m("tier1-superseded", "yukon-all", "interrupted", ["superseded", "superseded_by:yukon-all"], "yukon-all"),
    m("tier1-failed-grandchild", "tier1-superseded", "failed"),
    m("tier1-hyphen", "yukon-all", "paused", ["superseded-by:yukon-all"], "yukon-all"),
    m("tier1-still-running", "yukon-all", "running", ["superseded"], "yukon-all"),
    m("tier1-live-child", "yukon-all", "completed"),
  ];
  const byId = new Map(rows.map(r => [r.id, r]));
  expect(isSupersededMission(rows[1])).toBe(true);
  expect(isSupersededMission(rows[4])).toBe(false);
  expect(isSupersededInTree(rows[2], byId)).toBe(true);

  const visible = missionTreeRows(rows, r => r.status !== "acknowledged" && !isSupersededInTree(r, byId));
  expect(visible.map(r => r.id)).toEqual(["yukon-all", "tier1-still-running", "tier1-live-child"]);

  const withSelected = missionTreeRows(
    rows,
    r => r.status !== "acknowledged" && (r.id === "tier1-superseded" || !isSupersededInTree(r, byId)),
  );
  expect(withSelected.map(r => r.id)).toEqual([
    "yukon-all",
    "tier1-superseded",
    "tier1-still-running",
    "tier1-live-child",
  ]);
});

test("the most recently active fork leads and earlier versions fold inside it", () => {
  const original = { id: "ev", title: "EV Bench", backend: "claudecode", model_override: "claude-opus-5-5", updated_at: "2026-10-14T10:00:00Z" };
  const legacyFork = { id: "ev-fork", parent_mission_id: "ev", title: "EV Bench · fork", backend: "codex", model_override: "gpt-6.1-sol", updated_at: "2026-10-14T12:00:00Z" };
  const worker = { id: "w", parent_mission_id: "ev-fork", title: "worker", updated_at: "2026-10-14T12:30:00Z" };
  const roots = nestMissions([original, legacyFork, worker, { id: "other", updated_at: "2026-10-13T00:00:00Z" }]);
  expect(roots.map(r => r.mission.id)).toEqual(["ev-fork", "other"]);
  expect(roots[0].children.map(c => [c.mission.id, !!c.version])).toEqual([["w", false], ["ev", true]]);
  expect(countNested(roots[0])).toBe(1);
  expect(countVersions(roots[0])).toBe(1);
  expect(versionLabel(original)).toBe("Claude Code · claude-opus-5-5");
  expect(forkTitle(legacyFork.title)).toBe("EV Bench");
  // Actively returning to the original makes it lead while running; a stopped ancestor's
  // late `updated_at` write never steals leadership back from its unretired descendant.
  const back = nestMissions([{ ...original, status: "active", updated_at: "2026-10-15T09:00:00Z" }, legacyFork]);
  expect(back.map(r => r.mission.id)).toEqual(["ev"]);
  expect(back[0].children.map(c => c.mission.id)).toEqual(["ev-fork"]);
});

test("a tagged fork of a worker stays inside the worker's parent", () => {
  const roots = nestMissions([
    { id: "boss", updated_at: "2026-10-14T09:00:00Z" },
    { id: "w", parent_mission_id: "boss", updated_at: "2026-10-14T10:00:00Z" },
    { id: "w2", tags: ["fork-of:w"], updated_at: "2026-10-14T11:00:00Z" },
  ]);
  expect(roots.map(r => r.mission.id)).toEqual(["boss"]);
  expect(roots[0].children.map(c => c.mission.id)).toEqual(["w2"]);
  expect(roots[0].children[0].children.map(c => [c.mission.id, c.version])).toEqual([["w", true]]);
  expect(missionParent({ id: "w2", tags: ["fork-of:w"] })).toBeUndefined();
});

test("F1: unretired and live forks never nest under archived, stopped, or post-fork-settled ancestors (65407660 replay)", () => {
  // Exact production shapes from 65407660-f9a2-440c-965f-50f6bd2589fb ("Orb: leaninification"):
  // 86d91cc3 was archived with retained worker 9bfbb6e4, then resurrected and stalled into interrupted at 05:48:22Z;
  // sibling fork d65744b9 completed earlier; 65407660 ran actively until 06:02:22Z.
  const worker = { id: "9bfbb6e4", parent_mission_id: "86d91cc3", status: "completed", updated_at: "2026-10-29T05:00:00Z" };
  const archivedRoot = { id: "86d91cc3", status: "acknowledged", created_at: "2026-10-28T23:00:00Z", updated_at: "2026-10-29T05:50:00Z" };
  const completedSibling = { id: "d65744b9", status: "completed", tags: ["fork-of:86d91cc3"], created_at: "2026-10-29T05:05:00Z", updated_at: "2026-10-29T05:49:00Z" };
  const activeTarget = { id: "65407660", status: "active", tags: ["fork-of:86d91cc3"], created_at: "2026-10-29T05:31:00Z", updated_at: "2026-10-29T05:31:00Z" };

  const retained = missionTreeRows([archivedRoot, worker, completedSibling, activeTarget], r => r.status !== "acknowledged");
  const step1 = nestMissions(retained);
  expect(step1.map(r => r.mission.id)).toEqual(["65407660"]);
  expect(step1[0].children.map(c => [c.mission.id, !!c.version])).toEqual([
    ["86d91cc3", true],
    ["d65744b9", true],
  ]);

  // Even when 86d91cc3 was spuriously bumped to interrupted at 05:48:22Z, live 65407660 still leads.
  const stalledRoot = { ...archivedRoot, status: "interrupted", updated_at: "2026-10-29T05:48:22Z" };
  expect(nestMissions([stalledRoot, worker, completedSibling, activeTarget]).map(r => r.mission.id)).toEqual(["65407660"]);

  // Once 65407660 itself stops at 06:02:22Z, it still leads cleanly as the most recently active unretired version.
  const stoppedTarget = { ...activeTarget, status: "interrupted", updated_at: "2026-10-29T06:02:22Z" };
  expect(nestMissions([stalledRoot, worker, completedSibling, stoppedTarget]).map(r => r.mission.id)).toEqual(["65407660"]);
});

test("F1: converting Codex to OpenCode builtin/smart never lets source stop/cleanup timestamps outrank the new fork", () => {
  const codexSource = {
    id: "codex-src",
    title: "Refactor parser",
    backend: "codex",
    model_override: "gpt-6.1-sol",
    status: "interrupted",
    created_at: "2026-10-29T02:00:00Z",
    updated_at: "2026-10-29T02:25:17Z", // stopSource / cleanup landed 6s after fork creation
  };
  const opencodeFork = {
    id: "opencode-fork",
    title: "Refactor parser",
    backend: "opencode",
    model_override: "builtin/smart",
    status: "interrupted",
    tags: ["fork-of:codex-src"],
    created_at: "2026-10-29T02:25:11Z",
    updated_at: "2026-10-29T02:25:11Z",
  };
  expect(nestMissions([codexSource, opencodeFork]).map(r => r.mission.id)).toEqual(["opencode-fork"]);
  expect(nestMissions([opencodeFork, codexSource]).map(r => r.mission.id)).toEqual(["opencode-fork"]);
});

test("isClientPlacement honors authoritative placement_kind and falls back to legacy origin/tags only when placement_kind is absent", () => {
  expect(isClientPlacement({ placement_kind: "client" })).toBe(true);
  expect(isClientPlacement({ placement_kind: "client:macos" })).toBe(true);
  expect(isClientPlacement({ origin: "orb-client", tags: ["placement:client"] })).toBe(true);
  expect(isClientPlacement({ placement_kind: null, origin: "orb-client" })).toBe(true);
  expect(isClientPlacement({ placement_kind: "", tags: ["placement:client"] })).toBe(true);
  // Explicit non-client SM-02 placement_kind wins over stale legacy tags after machine transfer:
  expect(isClientPlacement({ placement_kind: "managed", origin: "orb-client", tags: ["placement:client"] })).toBe(false);
  expect(isClientPlacement({ placement_kind: "remote", tags: ["placement:client"] })).toBe(false);
  expect(isClientPlacement({ origin: "web", tags: [] })).toBe(false);
});

test("stopped ancestor never inverts back to top on late updated_at writes", () => {
  const older = {
    id: "m-old",
    title: "orb",
    status: "completed",
    created_at: "2026-12-11T10:00:00Z",
    // Background/cleanup write 10 hours AFTER the fork was created:
    updated_at: "2026-12-12T10:00:00Z",
    tags: [],
  };
  const newer = {
    id: "m-new",
    title: "orb",
    status: "awaiting_user",
    parent_mission_id: "m-old",
    created_at: "2026-12-11T14:00:00Z",
    updated_at: "2026-12-12T08:00:00Z",
    tags: ["fork-of:m-old"],
  };
  expect(forkLeaders([older, newer]).get("m-old")?.id).toBe("m-new");
  expect(forkLeaders([newer, older]).get("m-old")?.id).toBe("m-new");
});

test("superseded mission stuck in active status never beats unretired waiting successor", () => {
  const supersededActive = {
    id: "m-old-stuck",
    title: "orb",
    status: "active",
    superseded_by_mission_id: "m-new-wait",
    created_at: "2026-12-11T10:00:00Z",
    updated_at: "2026-12-12T11:00:00Z",
    tags: [],
  };
  const waitingSuccessor = {
    id: "m-new-wait",
    title: "orb",
    status: "awaiting_user",
    parent_mission_id: "m-old-stuck",
    created_at: "2026-12-11T14:00:00Z",
    updated_at: "2026-12-12T10:00:00Z",
    tags: ["fork-of:m-old-stuck"],
  };
  expect(forkLeaders([supersededActive, waitingSuccessor]).get("m-old-stuck")?.id).toBe("m-new-wait");
  expect(forkLeaders([waitingSuccessor, supersededActive]).get("m-old-stuck")?.id).toBe("m-new-wait");
});
