import transfer from "../../shared/orb-spec/fixtures/transfer-parent-revision.json";
import { serializeNativeChromeMission } from "../src/nativeChromeBridge";
import type { Mission } from "../src/api";
import { beforeEach, expect, test } from "vitest";
import { authoritativePlacement, commitAuthoritativePlacements, inProjectScope, projectPageRows } from "../src/missionHierarchy";
import { configureParentResolver, excludeBtwMissions, isBtwMission, mergeMission, observeMission, openBeyondPage, partialList, partitionArchivedMissions, reconcileMissionList, removedMissionId, reparentMission, resetMissionHierarchy, resolvedParents, resolveParent, stickHierarchy, withHierarchy, type HierarchyFields, type Misses } from "../src/missionHierarchy";
import { nestMissions, type NestedMission } from "../src/missionTree";

type Row = HierarchyFields & { status: string; updated_at?: string; status_message?: string | null; [k: string]: unknown };
const row = (id: string, extra: Partial<Row> = {}): Row => ({ id, status: "active", title: id, tags: [], updated_at: "2026-10-20T00:00:00Z", ...extra });

beforeEach(() => resetMissionHierarchy());

test.each([[-1, 0], [1.5, 0], [2 ** 53, 0], [Number.MAX_SAFE_INTEGER, Number.MAX_SAFE_INTEGER], [4.0, 4]])(
  "placement revision %s is validated for observations and acknowledgements", (value, expected) => {
    stickHierarchy(row("observed", { project: "a", placement_revision: value }));
    commitAuthoritativePlacements([{ mission_id: "ack", project: "b", folder: "", placement_revision: value }]);
    expect(authoritativePlacement("observed")?.rev).toBe(expected);
    expect(authoritativePlacement("ack")?.rev ?? 0).toBe(expected);
  });

test("a newer overlapping move no longer belongs to the original project", () => {
  const original = row("move", { project: "a", folder: "same", placement_revision: 1, run_generation: 1 });
  const moved = { ...original, project: "b", placement_revision: 2, run_generation: 2 };
  const { pageRows } = projectPageRows([original], [moved]);
  expect(pageRows.map(stickHierarchy).filter(item => inProjectScope(item, "a"))).toEqual([]);
  expect(inProjectScope(withHierarchy(original), "a")).toBe(false);
});

test("a status patch arriving before the transfer never advances the cached parent revision", () => {
  const prior = row(transfer.child, transfer.before);
  const updated = mergeMission(prior, { id: prior.id, ...transfer.partial, status: "running" }, "partial");
  resetMissionHierarchy();
  const moved = mergeMission(JSON.parse(JSON.stringify(updated)) as Row, row(transfer.child, transfer.after));
  expect(moved.parent_mission_id).toBe(transfer.after.parent_mission_id);
  expect(mergeMission(moved, { id: prior.id, parent_mission_id: "original" }, "partial").parent_mission_id).toBe(transfer.after.parent_mission_id);
});

test("a delayed project or detail row cannot undo a transferred worker's parent", () => {
  const prior = row(transfer.child, { ...transfer.before, updated_at: transfer.activity });
  const moved = row(transfer.child, { ...transfer.after, updated_at: transfer.activity });
  stickHierarchy(prior);
  stickHierarchy(moved);
  expect(serializeNativeChromeMission(prior as Mission).parent_mission_id).toBe(transfer.after.parent_mission_id);
  expect(mergeMission(moved, prior).parent_mission_id).toBe(transfer.after.parent_mission_id);
  expect(stickHierarchy({ ...prior, state_revision: undefined }).parent_mission_id).toBe(transfer.after.parent_mission_id);
  expect(mergeMission(prior, { id: prior.id, ...transfer.partial, status: "running" }, "partial").parent_mission_id).toBe(transfer.after.parent_mission_id);
});

test("a full row replaces the old one but never drops its parent links", () => {
  const child = row("c", { parent_mission_id: "p", callback_parent_mission_id: null, tags: ["worker-dispatch:x"], status_message: "busy" });
  const fresh = mergeMission(undefined, child);
  // A settings PATCH answer: no derived callback link, no tags, status_message cleared.
  const patched = mergeMission(fresh, { id: "c", status: "active", title: "c", parent_mission_id: null });
  expect(patched.parent_mission_id).toBe("p");
  expect(patched.tags).toContain("worker-dispatch:x");
  expect(patched.status_message).toBeUndefined();
});

test("a partial patch changes only the fields it names", () => {
  const prev = mergeMission(undefined, row("c", { callback_parent_mission_id: "p", status_message: "x" }));
  const next = mergeMission(prev, { id: "c", status: "running" }, "partial");
  expect(next).toMatchObject({ status: "running", status_message: "x", callback_parent_mission_id: "p" });
});

test.each(["2026-11-18T07:00:00Z", undefined])("a stale full detail response (%s) cannot restore an older renamed title", metadata_updated_at => {
  const renamed = mergeMission(undefined, row("c", {
    title: "Final title",
    metadata_updated_at: "2026-11-18T08:00:00Z",
  }));
  const stale = mergeMission(renamed, {
    id: "c",
    title: "Draft title",
    metadata_updated_at,
  });
  expect(stale.title).toBe("Final title");
  expect(stale.metadata_updated_at).toBe("2026-11-18T08:00:00Z");
});

test.each(["full", "partial"] as const)("a %s pre-rename row with no metadata clock can update status but cannot restore its title", mode => {
  const draft = row("m", { title: "Draft title", status: "active" });
  const renamed = mergeMission(draft, {
    id: "m", title: "Final title", metadata_updated_at: "2026-11-18T08:00:00Z",
  }, "partial");
  const late = mergeMission(renamed, { ...draft, status: "paused" }, mode);
  expect(late).toMatchObject({ title: "Final title", metadata_updated_at: renamed.metadata_updated_at, status: "paused" });
  const renamedBack = mergeMission(late, {
    id: "m", title: "Draft title", metadata_updated_at: "2026-11-18T09:00:00Z",
  }, mode);
  expect(renamedBack.title).toBe("Draft title");
});

test("an independent pre-rename read reuses the latest Core title within its connection", () => {
  const old = row("m", { title: "Original" });
  stickHierarchy({ ...old, title: "Renamed", metadata_updated_at: "2026-11-18T08:00:00Z" });
  expect(stickHierarchy(old).title).toBe("Renamed");
  resetMissionHierarchy();
  expect(stickHierarchy(old).title).toBe("Original");
  expect(stickHierarchy({ ...old, title: "Legacy rename" }).title).toBe("Legacy rename");
});

test("the derived callback link Core puts only on list/read answers sticks to later answers", () => {
  stickHierarchy(row("c", { callback_parent_mission_id: "p" }));
  const resumed = stickHierarchy(row("c", { status: "pending" }));
  expect(resumed.callback_parent_mission_id).toBe("p");
});

test("withHierarchy returns the same object when nothing is missing", () => {
  const r = row("c", { parent_mission_id: "p" });
  observeMission(r);
  expect(withHierarchy(r)).toBe(r);
});

test("only an explicit re-parent changes or clears a remembered parent", () => {
  observeMission(row("c", { parent_mission_id: "p" }));
  expect(withHierarchy(row("c")).parent_mission_id).toBe("p");
  reparentMission("c", { parent_mission_id: "q" });
  expect(withHierarchy(row("c")).parent_mission_id).toBe("q");
  reparentMission("c", { parent_mission_id: null });
  expect(withHierarchy(row("c")).parent_mission_id).toBeUndefined();
});

test("an orphan child is held under a placeholder, a confirmed-gone parent lets it go to the root", () => {
  const rows = [row("a"), row("c1", { parent_mission_id: "p" }), row("c2", { parent_mission_id: "p" })];
  const stand = (id: string) => ({ ...row(id), orb_placeholder: true });
  const held = nestMissions(rows, { placeholder: stand });
  expect(held.map(n => n.mission.id)).toEqual(["a", "p"]);
  expect(held[1].children.map(n => n.mission.id)).toEqual(["c1", "c2"]);
  const gone = nestMissions(rows, { placeholder: () => undefined });
  expect(gone.map(n => n.mission.id)).toEqual(["a", "c1", "c2"]);
});

test("the resolver fetches a missing parent, retries transient failures and accepts a 404 as gone", async () => {
  const calls: string[] = [];
  const timers: (() => void)[] = [];
  let fail = true;
  configureParentResolver(async id => {
    calls.push(id);
    if (id === "gone") return null;
    if (fail) { fail = false; throw new Error("offline"); }
    return row(id, { title: "Parent" });
  }, fn => { timers.push(fn); });
  expect(resolveParent("p")).toBe("loading");
  expect(resolveParent("gone")).toBe("loading");
  await new Promise(r => setTimeout(r, 0));
  expect(resolveParent("p")).toBe("loading");
  expect(resolveParent("gone")).toBe("gone");
  timers.shift()!();
  await new Promise(r => setTimeout(r, 0));
  expect(resolveParent("p")).toBe("found");
  expect(calls).toEqual(["p", "gone", "p"]);
});

// ---------------------------------------------------------------------------
// Property test: every ordering of the same events gives the same tree, and no
// frame ever shows a known child at the root.

const truth: Row[] = [
  row("P", { folder: "" }),
  row("C1", { parent_mission_id: "P", tags: ["worker-dispatch:a"] }),
  row("C2", { callback_parent_mission_id: "P" }),
  row("G", { parent_mission_id: "C1" }),
  row("Q"),
  row("X", { parent_mission_id: "OTHER" }), // parent filed in another project, never listed here
];
const truthById = new Map(truth.map(r => [r.id, r]));
const parentOf = (r: Row) => r.parent_mission_id || r.callback_parent_mission_id || undefined;

type Event = { kind: "full" | "stripped" | "status" | "page"; ids: string[] };
function events(): Event[] {
  const out: Event[] = [];
  for (const r of truth) {
    out.push({ kind: "full", ids: [r.id] });          // GET /missions/:id
    out.push({ kind: "stripped", ids: [r.id] });      // PATCH/resume answer without derived links or tags
    out.push({ kind: "status", ids: [r.id] });        // stream status stub
  }
  out.push({ kind: "page", ids: ["C1", "C2", "G", "X"] }); // a page whose parent fell off
  out.push({ kind: "page", ids: truth.map(r => r.id) });
  return out;
}
function rng(seed: number) { return () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x7fffffff; }; }
function shuffle<T>(xs: T[], r: () => number): T[] { const a = [...xs]; for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(r() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; }

function apply(store: Map<string, Row>, e: Event, statusCounter: number) {
  for (const id of e.ids) {
    const t = truthById.get(id)!;
    if (e.kind === "full" || e.kind === "page") store.set(id, mergeMission(store.get(id), stickHierarchy({ ...t })));
    // A mutation answer: no tags; Core now attaches the callback link, but an
    // older Core did not, which the sticky store must cover once it saw the link.
    else if (e.kind === "stripped") store.set(id, mergeMission(store.get(id), stickHierarchy({ id, status: "pending", title: t.title, parent_mission_id: t.parent_mission_id ?? null, tags: [],
      ...(store.has(id) ? {} : { callback_parent_mission_id: t.callback_parent_mission_id ?? null }) })));
    // A stream status only updates a row the sidebar already lists.
    else if (store.has(id)) store.set(id, mergeMission(store.get(id), { id, status: statusCounter % 2 ? "running" : "active" }, "partial"));
  }
}
function parentMap(roots: NestedMission<Row>[], parent: string | undefined, out = new Map<string, string | undefined>()) {
  for (const n of roots) { out.set(n.mission.id, parent); parentMap(n.children, n.mission.id, out); }
  return out;
}

test("event order never changes the final tree, and no frame shows a known child at the root", () => {
  let reference: string | undefined;
  for (let seed = 1; seed <= 300; seed++) {
    resetMissionHierarchy();
    const store = new Map<string, Row>();
    const order = shuffle(events(), rng(seed));
    order.forEach((e, i) => {
      apply(store, e, i);
      const roots = nestMissions([...store.values()], { placeholder: id => ({ ...row(id), orb_placeholder: true }) });
      for (const root of roots) {
        // A row reaches the root only if Core says it has no parent.
        const real = truthById.get(root.mission.id);
        if (real && !root.mission.orb_placeholder) expect(parentOf(real), `seed ${seed} step ${i}: ${root.mission.id} at root`).toBeUndefined();
      }
    });
    // Converge on the full list (what the next poll delivers) and compare.
    apply(store, { kind: "page", ids: truth.map(r => r.id) }, 0);
    const map = parentMap(nestMissions([...store.values()], { placeholder: id => ({ ...row(id), orb_placeholder: true }) }), undefined);
    const canonical = JSON.stringify([...map].sort());
    reference ??= canonical;
    expect(canonical, `seed ${seed}`).toBe(reference);
  }
  expect(reference).toBe(JSON.stringify([["C1", "P"], ["C2", "P"], ["G", "C1"], ["OTHER", undefined], ["P", undefined], ["Q", undefined], ["X", "OTHER"]]));
});

test("a failed, empty or partial list never removes rows; two full misses over time do", () => {
  const misses: Misses = new Map();
  const h = [row("h1", { backend: "cloud_hermes" }), row("h2")];
  let shown = reconcileMissionList([], h, misses, false, 0);
  // Desktop journal only (Core unreachable): partial, never a miss.
  shown = reconcileMissionList(shown, partialList([row("local")]), misses, undefined, 1000);
  expect(shown.map(m => m.id).sort()).toEqual(["h1", "h2", "local"]);
  // A restart serves an empty list, twice within one poll: still kept.
  shown = reconcileMissionList(shown, [], misses, false, 2000);
  shown = reconcileMissionList(shown, [], misses, false, 2100);
  expect(shown.map(m => m.id).sort()).toEqual(["h1", "h2", "local"]);
  // Crossing the miss window on a journal-only answer cannot evict a row.
  shown = reconcileMissionList(shown, partialList([]), misses, undefined, 8000);
  expect(shown.map(m => m.id).sort()).toEqual(["h1", "h2", "local"]);
  // A full answer that lists them resets the count.
  shown = reconcileMissionList(shown, h, misses, false, 9000);
  shown = reconcileMissionList(shown, [h[0]], misses, false, 10000);
  expect(shown.map(m => m.id)).toContain("h2");
  // Omitted by full answers over the window: gone.
  shown = reconcileMissionList(shown, [h[0]], misses, false, 15500);
  expect(shown.map(m => m.id)).toEqual(["h1"]);
});

test("reconciling keeps object identity for unchanged rows", () => {
  const misses: Misses = new Map();
  const a = row("a");
  const [kept] = reconcileMissionList([a], [{ ...a }], misses, false);
  expect(kept).toBe(a);
});

test("open missions beyond the page: live always, stopped only while recent, children only if live or nested", () => {
  const now = Date.parse("2026-10-22T12:00:00Z");
  const day = (n: number) => new Date(now - n * 86_400_000).toISOString();
  const history = [row("page-parent")];
  const extra = [
    row("old-live", { status: "awaiting_user", updated_at: day(80) }),
    row("old-dead", { status: "interrupted", updated_at: day(40) }),
    row("old-failed-child", { status: "failed", updated_at: day(50), parent_mission_id: "done-parent" }),
    row("recent-root", { status: "interrupted", updated_at: day(2) }),
    row("recent-orphan-child", { status: "interrupted", updated_at: day(1), parent_mission_id: "done-parent" }),
    row("recent-nested-child", { status: "failed", updated_at: day(1), parent_mission_id: "page-parent" }),
    row("live-child", { status: "running", updated_at: day(30), parent_mission_id: "done-parent" }),
    row("page-parent", { status: "active" }),
  ];
  expect(openBeyondPage(history, extra, now).map(m => m.id)).toEqual(["old-live", "recent-root", "recent-nested-child", "live-child"]);
});

test("backfills non-archived root missions when sub-agents fill the history page (Ethereum / audits incident)", () => {
  const now = Date.parse("2026-12-12T10:00:00Z");
  const day = (n: number) => new Date(now - n * 86_400_000).toISOString();
  const sphincs = row("lean-sphincs", { status: "paused", project: "ethereum", updated_at: day(0) });
  // 199 recent child missions + 1 root fill the 200-row history page.
  const history = [
    sphincs,
    ...Array.from({ length: 199 }, (_, i) =>
      row(`sphincs-child-${i}`, { status: "completed", project: "ethereum", parent_mission_id: "lean-sphincs", updated_at: day(0) }),
    ),
  ];
  const audit1 = row("audit-1", { status: "completed", project: "ethereum", folder: "audits", updated_at: day(10) });
  const audit2 = row("audit-2", { status: "completed", project: "ethereum", folder: "audits", updated_at: day(15) });
  const archivedAudit = row("audit-archived", { status: "archived", project: "ethereum", folder: "audits", updated_at: day(5) });
  const orphanChild = row("old-child", { status: "completed", project: "ethereum", parent_mission_id: "gone-parent", updated_at: day(10) });
  const rescued = openBeyondPage(history, [audit1, audit2, archivedAudit, orphanChild], now);
  expect(rescued.map(m => m.id)).toEqual(["audit-1", "audit-2"]);
});

test("excludes /btw side sessions and descendant workers even when resolved asynchronously (incident 0c532a32 -> 23af9c91 -> 6b1abe32)", async () => {
  const main = row("0c532a32", { title: "evm.fast", project: "verity-core", folder: "Ethereum" });
  const btw = row("23af9c91", { title: "evm.fast · btw", project: "verity-core", tags: ["fork-workspace:52bbf658", "btw-parent:0c532a32"] });
  const worker = row("6b1abe32", { title: "Carbon 4 strategy consult", status: "completed", project: "verity-core", parent_mission_id: "23af9c91", tags: ["consult-model", "origin:mission"] });
  const grandchild = row("9911aa22", { title: "Verifier leaf", status: "completed", project: "verity-core", parent_mission_id: "6b1abe32" });
  const taggedSubagent = row("7788ccdd", { title: "Tagged subagent", status: "completed", project: "verity-core", tags: ["btw-subagent"] });

  // 1. In-batch exclusion regardless of child-before-parent ordering:
  expect(excludeBtwMissions([grandchild, worker, btw, taggedSubagent, main]).map(m => m.id)).toEqual(["0c532a32"]);

  // 2. Async parent resolution replay: suppose a page omitted `23af9c91` (e.g. archived page or filtered list)
  // and `placeholderParent` called `resolveParent("23af9c91")` for `6b1abe32`.
  resetMissionHierarchy();
  stickHierarchy(worker);
  stickHierarchy(grandchild);
  configureParentResolver(async id => (id === "23af9c91" ? btw : undefined));
  expect(resolveParent("23af9c91")).toBe("loading");
  await new Promise(r => setTimeout(r, 0));

  // `23af9c91` must NOT enter `resolvedParents()` (which would inject `evm.fast · btw  1 >` into the sidebar),
  // and sticky lineage now marks both `6b1abe32` and `9911aa22` as `/btw` descendants.
  expect(resolvedParents()).toEqual([]);
  expect(resolveParent("23af9c91")).toBe("gone");
  expect(isBtwMission(btw)).toBe(true);
  expect(isBtwMission(worker)).toBe(true);
  expect(isBtwMission(grandchild)).toBe(true);
  expect(openBeyondPage([main], [btw, worker, grandchild]).map(m => m.id)).toEqual([]);
});

test("snapshot with explicit project: null and folder: '' at higher placement_revision clears cached placement when SSE was missed", () => {
  resetMissionHierarchy();
  const inFolder = stickHierarchy(row("root-move", { project: "assistant", folder: "Research", placement_revision: 1 }));
  expect(inFolder.project).toBe("assistant");
  expect(inFolder.folder).toBe("Research");

  // Another client unassigned `project: null` and moved `root-move` back to root (`folder: ""`, `placement_revision: 2`),
  // and this client missed the SSE event and observes the authoritative snapshot on poll.
  const movedToRoot = stickHierarchy(row("root-move", { project: null, folder: "", placement_revision: 2 }));
  expect(movedToRoot.project).toBeNull();
  expect(movedToRoot.folder).toBe("");
  expect(movedToRoot.placement_revision).toBe(2);

  // Subsequent stale poll from before the move (`placement_revision: 1`) cannot revert either project or folder.
  const stale = stickHierarchy(row("root-move", { project: "assistant", folder: "Research", placement_revision: 1 }));
  expect(stale.project).toBeNull();
  expect(stale.folder).toBe("");
  expect(stale.placement_revision).toBe(2);
});

test("partitionArchivedMissions evicts missions archived elsewhere from delta partialList updates", () => {
  const prev = [
    row("m-keep", { status: "completed" }),
    row("m-ack", { status: "completed" }),
    row("m-tag", { status: "completed" }),
  ];
  const delta = partialList([
    row("m-ack", { status: "acknowledged" }),
    row("m-tag", { status: "completed", tags: ["archived"] }),
  ]);
  const { open, archived } = partitionArchivedMissions(delta);
  expect(archived.map(m => m.id)).toEqual(["m-ack", "m-tag"]);
  expect(open).toEqual([]);
  const archivedIds = new Set(archived.map(m => m.id));
  const misses: Misses = new Map();
  const next = reconcileMissionList(prev.filter(m => !archivedIds.has(m.id)), open, misses, true);
  expect(next.map(m => m.id)).toEqual(["m-keep"]);
});

// 30 Nov 2026: a launch Core refused stayed in the sidebar, once per transport
// retry. A partial list keeps a row it does not mention, so only the explicit
// removal event takes the row out.
test("a refused launch leaves the list on Core's removal event, not on a list answer", () => {
  const row = (id: string): HierarchyFields => ({ id });
  const misses: Misses = new Map();
  const shown = reconcileMissionList([row("m-keep"), row("m-unborn")], partialList([row("m-keep")]), misses);
  expect(shown.map(m => m.id)).toEqual(["m-keep", "m-unborn"]);
  expect(removedMissionId({ type: "mission_presentation", mission_id: "m-unborn", kind: "mission_deleted" })).toBe("m-unborn");
  for (const kind of ["mission_updated", "mission_created", "user_message", "mission_activity", undefined]) {
    expect(removedMissionId({ mission_id: "m-unborn", kind })).toBeNull();
  }
  expect(removedMissionId({ kind: "mission_deleted" })).toBeNull();
  expect(removedMissionId({ kind: "mission_deleted", mission_id: "" })).toBeNull();
});

test("suppressShadowedOptimisticMissions drops pending:* placeholder once real mission arrives", async () => {
  const { suppressShadowedOptimisticMissions } = await import("../src/missionHierarchy");
  const pending = { id: "pending:v1", title: "Dive into this", project: "perso", folder: "rzr" };
  const real = { id: "95b06adc-ec5a-4965-a372-06b6069c3d50", title: "Dive into this", project: "perso", folder: "rzr" };
  const other = { id: "pending:v2", title: "Still creating", project: "perso", folder: "rzr" };
  expect(suppressShadowedOptimisticMissions([pending, real, other]).map(m => m.id)).toEqual([real.id, other.id]);
});
