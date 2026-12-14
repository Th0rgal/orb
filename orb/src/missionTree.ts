import { snapshotAdmitted } from "./missionSnapshot";
import { harnessName } from "./harnesses";
import { isArchivedMission, isWorking } from "./missionStatus";
/** Missions launched by a mission are shown inside it, like files in a folder.
 * Forks are versions of one conversation, not launched work: the current
 * version leads and earlier versions are listed inside it (`version`). */
export interface NestedMission<M> { mission: M; children: NestedMission<M>[]; version?: boolean }

export function isClientPlacement(
  mission: {
    placement_kind?: string | null;
    origin?: string | null;
    tags?: readonly string[] | null;
  } | null | undefined,
): boolean {
  const pk = mission?.placement_kind?.trim();
  if (pk) return pk === "client" || pk.startsWith("client:");
  return mission?.origin === "orb-client" || Boolean(mission?.tags?.includes("placement:client"));
}

type ClientPlaced = Parameters<typeof isClientPlacement>[0];
export const CLIENT_DEVICE_TAG = "client-device:";
export const CLIENT_DEVICE_LABEL_TAG = "client-device-label:";
export const ANOTHER_DEVICE_LABEL = "Another device";

/** The device that runs a client-placed mission, as Core recorded it
 * (docs/client-placement-device.md). Null for missions not on a client. */
export function clientPlacementDevice(mission: ClientPlaced): { id: string | null; label: string | null } | null {
  if (!isClientPlacement(mission)) return null;
  const tag = (prefix: string) => mission?.tags?.find(t => t.startsWith(prefix))?.slice(prefix.length).trim() || null;
  const pk = mission?.placement_kind?.trim() ?? "";
  const id = (pk.startsWith("client:") ? pk.slice(7).trim() : "") || tag(CLIENT_DEVICE_TAG);
  return { id: id || null, label: tag(CLIENT_DEVICE_LABEL_TAG) };
}

/** A client mission runs here when this device holds its local binding or
 * Core recorded this device's machine id. Legacy missions without an id need the binding. */
export function isOnThisDevice(mission: ClientPlaced, thisDeviceId: string | null | undefined, hasLocalBinding: boolean): boolean {
  if (hasLocalBinding) return true;
  const id = clientPlacementDevice(mission)?.id;
  return !!id && !!thisDeviceId && id.toLowerCase() === thisDeviceId.trim().toLowerCase();
}

/** The machine label of a mission that runs on a device, or null when it runs on a server. */
export function clientMachineLabel(mission: ClientPlaced, thisDeviceId: string | null | undefined, hasLocalBinding: boolean, thisDeviceLabel = "This computer"): string | null {
  if (isOnThisDevice(mission, thisDeviceId, hasLocalBinding)) return thisDeviceLabel;
  const device = clientPlacementDevice(mission);
  return device ? device.label ?? ANOTHER_DEVICE_LABEL : null;
}

export function isMissionWriter(
  mission: { authority_mode?: string | null } | null | undefined,
): boolean {
  return mission?.authority_mode === "writer";
}

export function supersededSuccessorId(
  mission: { superseded_by_mission_id?: string | null } | null | undefined,
): string | undefined {
  const next = mission?.superseded_by_mission_id?.trim();
  return next ? next : undefined;
}

export function hasTypedSuperseded(
  mission: { status?: string | null; superseded_by_mission_id?: string | null } | null | undefined,
): boolean {
  return (
    mission?.status?.trim().toLowerCase() === "superseded" ||
    Boolean(supersededSuccessorId(mission))
  );
}

export type MissionLineage = {
  kind: "current" | "incomplete" | "conflict";
  revision: number;
  path?: { id: string; revision: number; generation: number }[];
};

type Linked = { id: string; lineage?: MissionLineage; state_revision?: number; run_generation?: number; parent_mission_id?: string | null; callback_parent_mission_id?: string | null; title?: string | null; tags?: readonly string[] | null; status?: string | null; superseded_by_mission_id?: string | null };
type Dated = { updated_at?: string | null; created_at?: string | null };

const LEGACY_FORK_TITLE = /\s·\sfork$/i;
/** Grace window so post-cancel/cleanup/metadata writes on a stopped source
 * within 15s of fork creation never outrank the newly created fork. */
const FORK_SETTLE_MS = 15_000;

/** The conversation this one was forked from. Older forks were stored as
 * children titled "… · fork"; newer ones carry a `fork-of:` tag instead. */
export function forkSource(mission: Omit<Linked, "id">): string | undefined {
  const tag = mission.tags?.find(t => t.startsWith("fork-of:"))?.slice(8);
  if (tag) return tag;
  return mission.parent_mission_id && LEGACY_FORK_TITLE.test(mission.title ?? "") ? mission.parent_mission_id : undefined;
}

/** F3: a harness transfer stores its destination X as a child of the source P (`fork-of:P`)
 * and sets `P.superseded_by_mission_id = X`. The chain is one conversation, shown as one row:
 * - a copy of X that lost its `fork-of:` tag gets it back from that link, so a successor is a
 *   version of its predecessor, never launched work inside it;
 * - work launched by a stopped, superseded version belongs to the newest version of the chain
 *   (Core moves it on a transfer-archive; older rows are re-homed here, for display only).
 * Only a successor that is a version (child or `fork-of:` of P) forms a chain: a retried
 * attempt superseded by its own controller still hides with its descendants.
 * Returns the same row objects when nothing changes. */
export function linkSupersedeChains<M extends Linked>(rows: readonly M[], known: readonly Linked[] = rows): M[] {
  const byId = new Map<string, Linked>();
  for (const page of known === rows ? [rows] : [known, rows]) {
    for (const m of page) {
      const prev = byId.get(m.id);
      if (prev !== m && (!prev || snapshotAdmitted(prev, m))) byId.set(m.id, m);
    }
  }
  const versionSuccessor = (p: Linked): string | undefined => {
    const next = supersededSuccessorId(p);
    const x = next ? byId.get(next) : undefined;
    return x && (x.parent_mission_id?.trim() === p.id || forkSource(x) === p.id) ? next : undefined;
  };
  if (![...byId.values()].some(supersededSuccessorId)) return rows as M[];
  const heads = new Map<string, string>();
  const newest = (id: string) => {
    if (!heads.has(id)) heads.set(id, latestVersionId(id, key => byId.get(key)));
    return heads.get(id)!;
  };
  return rows.map(m => {
    const parent = m.parent_mission_id?.trim();
    const p = parent ? byId.get(parent) : undefined;
    if (!parent || !p) return m;
    if (versionSuccessor(p) === m.id && newest(parent) !== parent) return forkSource(m) ? m : { ...m, tags: [...(m.tags ?? []), `fork-of:${parent}`] };
    if (forkSource(m) === parent) return m;
    const head = newest(parent);
    return head === parent || head === m.id ? m : { ...m, parent_mission_id: head };
  });
}

export const transferArchived = (status?: string | null) => status === "acknowledged" || status === "archived";

/** Core resolved this chain in one authorized snapshot. Check known rows for
 * contradictions, including an intermediate source that has since reopened.
 * An absent page is not evidence against Core. Never redirect partway. */
export function latestVersionId(id: string, lookup: (id: string) => Linked | undefined): string {
  const source = lookup(id);
  if (!source) return id;
  if (source.lineage === undefined) return legacyVersion(id, lookup);
  return projectedVersion(source, id, lookup, new Set([id]));
}

function projectedVersion(source: Linked, id: string, lookup: (id: string) => Linked | undefined, seen: Set<string>): string {
  const lineage = source.lineage;
  const path = lineage?.path;
  if (source.id !== id || !transferArchived(source.status) || lineage?.kind !== "current" ||
      !Number.isSafeInteger(lineage.revision) || lineage.revision < 0 || lineage.revision !== source.state_revision ||
      !Array.isArray(path) || !path.length || seen.size + path.length > 16 || path[0]?.id !== supersededSuccessorId(source)) return id;
  for (const [index, hop] of path.entries()) {
    if (typeof hop?.id !== "string" || !hop.id.trim() || seen.has(hop.id) ||
        !Number.isSafeInteger(hop.revision) || hop.revision < 0 ||
        !Number.isSafeInteger(hop.generation) || hop.generation < 0) return id;
    seen.add(hop.id);
    const row = lookup(hop.id);
    // A cached projection is stronger evidence than its direct successor alone.
    if (row && row.lineage !== undefined) {
      const nested = row.lineage;
      if (nested?.kind !== "current" || nested.revision !== hop.revision) return id;
      const suffix = nested.path === undefined ? [] : nested.path;
      if (!Array.isArray(suffix) || suffix.length !== path.length - index - 1) return id;
      for (const [offset, entry] of suffix.entries()) {
        const expected = path[index + 1 + offset];
        if (!expected || !entry || entry.id !== expected.id || entry.revision !== expected.revision ||
            entry.generation !== expected.generation) return id;
      }
    }
    if (row && (row.id !== hop.id || row.state_revision !== hop.revision ||
        row.run_generation !== hop.generation || (path[index + 1] && !transferArchived(row.status)) ||
        supersededSuccessorId(row) !== path[index + 1]?.id)) return id;
  }
  return path[path.length - 1].id;
}

// Compatibility for older Core snapshots. Refuse missing links and cycles.
function legacyVersion(id: string, lookup: (id: string) => Linked | undefined): string {
  const seen = new Set([id]);
  let current = id;
  while (seen.size <= 16) {
    const row = lookup(current);
    if (!row) return id;
    const next = supersededSuccessorId(row);
    // A legacy prefix cannot override an explicit decision on the suffix.
    if (row.lineage !== undefined) {
      if (!next) {
        const d = row.lineage;
        return d?.kind === "current" && Number.isSafeInteger(d.revision) && d.revision >= 0 &&
          d.revision === row.state_revision && (d.path === undefined || (Array.isArray(d.path) && !d.path.length)) ? current : id;
      }
      const head = projectedVersion(row, current, lookup, seen);
      return head === current ? id : head;
    }
    if (!next) return current;
    if (isWorking(row.status?.toLowerCase()) || seen.has(next)) return id;
    const successor = lookup(next);
    if (!successor || (successor.parent_mission_id?.trim() !== current && forkSource(successor) !== current)) return id;
    seen.add(next);
    current = next;
  }
  return id;
}

/** The mission that launched this one. A fork is never launched work. */
export const missionParent = (mission: Omit<Linked, "id">): string | undefined =>
  (forkSource(mission) === mission.parent_mission_id ? undefined : mission.parent_mission_id) || mission.callback_parent_mission_id || undefined;

/** A fork shares its conversation's name; versions are told apart by harness and model. */
export const forkTitle = (title: string | null | undefined): string => (title ?? "").replace(LEGACY_FORK_TITLE, "");

/** "Codex · gpt-6.1-sol": how an earlier version is told apart from the current one. */
export const versionLabel = (mission: { backend?: string | null; model_override?: string | null }): string =>
  [mission.backend ? harnessName(mission.backend) : "", mission.model_override ?? ""].filter(Boolean).join(" · ") || "Earlier version";

const activity = (mission: Dated) => Date.parse(mission.updated_at || mission.created_at || "") || 0;
const createdAt = (mission: Dated) => Date.parse(mission.created_at || "") || 0;
const isRetiredVersion = (mission: Omit<Linked, "id">) =>
  isArchivedMission(mission) || hasTypedSuperseded(mission);

/** Groups the listed forks of one conversation; maps each version to its group's leader
 * using the normative (unretired, live, effectiveActivity, forkDepth) rank (F1). */
export function forkLeaders<M extends Linked & Dated>(missions: readonly M[], known: readonly Linked[] = []): Map<string, M> {
  return forkGroups(missions, known).leaders;
}

/** Lineage resolves through `known` rows too (archived or superseded versions hidden from
 * the tree), so the listed versions of one conversation form one group (F3). */
function forkGroups<M extends Linked & Dated>(missions: readonly M[], known: readonly Linked[]): { leaders: Map<string, M>; rootOf: (id: string) => Linked | undefined } {
  const byId = new Map<string, Linked>(known.map(m => [m.id, m]));
  for (const m of missions) byId.set(m.id, m);
  const lineage = (mission: Linked): { rootId: string; depth: number; ancestors: string[] } => {
    const seen = new Set<string>();
    const ancestors: string[] = [];
    let current = mission;
    for (let source = forkSource(current); source && byId.has(source) && !seen.has(source); source = forkSource(current)) {
      seen.add(current.id);
      current = byId.get(source)!;
      ancestors.push(current.id);
    }
    return { rootId: current.id, depth: ancestors.length, ancestors };
  };
  const info = new Map(missions.map(m => [m.id, lineage(m)]));
  const rootOf = (id: string): Linked | undefined => {
    const row = byId.get(id);
    return row ? byId.get((info.get(id) ?? lineage(row)).rootId) : undefined;
  };
  const groups = new Map<string, M[]>();
  for (const mission of missions) {
    const rootId = info.get(mission.id)!.rootId;
    groups.set(rootId, [...(groups.get(rootId) ?? []), mission]);
  }
  const leaders = new Map<string, M>();
  for (const group of groups.values()) {
    if (group.length < 2) continue;
    const effective = new Map(group.map(m => [m.id, activity(m)]));
    const hasUnretiredDescendant = new Set<string>();
    for (const m of group) {
      const ancs = info.get(m.id)!.ancestors;
      if (!isRetiredVersion(m)) {
        for (const ancId of ancs) hasUnretiredDescendant.add(ancId);
      }
      const created = createdAt(m);
      if (created <= 0) continue;
      for (const ancId of ancs) {
        const ancAct = effective.get(ancId);
        if (ancAct !== undefined && ancAct <= created + FORK_SETTLE_MS) {
          effective.set(ancId, Math.min(ancAct, created));
        }
      }
    }
    const rank = (m: M): [number, number, number, number, number] => {
      const working = isWorking(m.status?.toLowerCase());
      return [
        isRetiredVersion(m) ? 0 : 1,
        working ? 1 : 0,
        // A stopped ancestor with an unretired descendant never steals leadership back
        // from its successor on late metadata/cleanup/watchdog `updated_at` writes.
        !working && hasUnretiredDescendant.has(m.id) ? 0 : 1,
        effective.get(m.id) ?? 0,
        info.get(m.id)!.depth,
      ];
    };
    const beats = (a: M, b: M): boolean => {
      const ra = rank(a), rb = rank(b);
      for (let i = 0; i < 5; i++) if (ra[i] !== rb[i]) return ra[i] > rb[i];
      return a.id > b.id;
    };
    const leader = group.reduce((best, m) => beats(m, best) ? m : best);
    for (const mission of group) leaders.set(mission.id, leader);
  }
  return { leaders, rootOf };
}

/** Roots keep the order of the list, and so do the children of each mission.
 * A mission whose parent is not in the list is held under `opts.placeholder`
 * (one stand-in per missing parent, placed where its first child would be);
 * without one, or when it returns undefined (parent confirmed gone), it is a root. */
export function nestMissions<M extends Linked & Dated>(listed: M[], opts: { placeholder?: (parentId: string, child: M) => M | undefined; known?: readonly Linked[] } = {}): NestedMission<M>[] {
  const known = opts.known?.length ? linkSupersedeChains(opts.known, [...opts.known, ...listed]) : [];
  const missions = linkSupersedeChains(listed, [...known, ...listed]);
  const { leaders, rootOf } = forkGroups(missions, known);
  const nodes = new Map(missions.map(mission => [mission.id, { mission, children: [] as NestedMission<M>[] }]));
  const roots: NestedMission<M>[] = [];
  const versions = new Map<string, NestedMission<M>[]>();
  const placeholders = new Map<string, NestedMission<M>>();
  for (const mission of missions) {
    const node = nodes.get(mission.id)!;
    const leader = leaders.get(mission.id);
    if (leader && leader.id !== mission.id) {
      versions.set(leader.id, [...(versions.get(leader.id) ?? []), { ...node, version: true }]);
      continue;
    }
    // The current version takes the place of the conversation it continues: where its first
    // version sits, even when that version is archived and not listed (F3).
    const placeOf = forkSource(mission) ? (rootOf(mission.id) as M | undefined) ?? mission : mission;
    const parentId = missionParent(placeOf);
    const parent = parentId ? nodes.get(parentId) : undefined;
    if (parent && parent !== node && !reaches(nodes, parent.mission, mission.id)) parent.children.push(node);
    else if (parentId && !parent && opts.placeholder) {
      // Its parent is not loaded (yet): hold it under a stand-in, never at the root.
      let held = placeholders.get(parentId);
      if (!held) {
        const stand = opts.placeholder(parentId, placeOf);
        if (stand) { held = { mission: stand, children: [] }; placeholders.set(parentId, held); roots.push(held); }
      }
      (held ? held.children : roots).push(node);
    }
    else roots.push(node);
  }
  for (const [leaderId, earlier] of versions) {
    earlier.sort((a, b) => activity(b.mission) - activity(a.mission));
    nodes.get(leaderId)!.children.push(...earlier);
  }
  return roots;
}

/** True when following parents from `from` arrives at `target`: nesting there would close a loop. */
function reaches<M extends Linked>(nodes: Map<string, NestedMission<M>>, from: M, target: string): boolean {
  const seen = new Set<string>();
  for (let current: M | undefined = from; current && !seen.has(current.id); current = missionParent(current) ? nodes.get(missionParent(current)!)?.mission : undefined) {
    if (current.id === target) return true;
    seen.add(current.id);
  }
  return false;
}

/** Launched work inside a mission, at any depth. Earlier versions are not launched work. */
export function countNested<M>(node: NestedMission<M>, matches: (mission: M) => boolean = () => true): number {
  return node.children.reduce((sum, child) => child.version ? sum : sum + Number(matches(child.mission)) + countNested(child, matches), 0);
}

export const countVersions = <M,>(node: NestedMission<M>): number => node.children.filter(child => child.version).length;

export function holds<M extends Linked>(node: NestedMission<M>, id: string): boolean {
  return node.children.some(child => child.mission.id === id || holds(child, id));
}

/** Return the selected missions and every mission they launched, at any depth. */
export function missionSubtree<M extends Linked>(missions: readonly M[], rootIds: readonly string[]): M[] {
  const included = new Set(rootIds);
  let added = true;
  while (added) {
    added = false;
    for (const mission of missions) {
      if (included.has(mission.id)) continue;
      const parent = missionParent(mission);
      if (parent && included.has(parent)) {
        included.add(mission.id);
        added = true;
      }
    }
  }
  return missions.filter(mission => included.has(mission.id));
}

/** Keep archived parents as context for visible workers, without restoring them. */
export function missionTreeRows<M extends Linked>(missions:M[],visible:(mission:M)=>boolean):M[]{
 const byId=new Map(missions.map(m=>[m.id,m]));
 const retained=new Set(missions.filter(visible).map(m=>m.id));
 for(const mission of missions.filter(visible)){
  const seen=new Set([mission.id]);
  let parent=missionParent(mission);
  while(parent&&!seen.has(parent)){
   seen.add(parent);const row=byId.get(parent);if(!row)break;
   retained.add(parent);parent=missionParent(row);
  }
 }
 return missions.filter(m=>retained.has(m.id));
}

/** A retained archived ancestor has one presentation row, in the main tree. */
export function archiveOnlyRows<M extends {id:string;status:string}>(archived:M[],main:readonly {id:string}[]):M[]{
 const visible=new Set(main.map(m=>m.id));
 return archived.filter(m=>m.status==="acknowledged"&&!visible.has(m.id));
}


/** True when a mission was explicitly superseded by a replacement attempt and is no longer running. */
export function isSupersededMission(mission: {
  status?: string | null;
  superseded_by_mission_id?: string | null;
  tags?: readonly string[] | null;
}): boolean {
  if (isWorking(mission.status)) return false;
  return hasTypedSuperseded(mission);
}

/** True when a mission or any of its ancestors is superseded and this mission is not actively running. */
export function isSupersededInTree<M extends Linked & { status?: string | null; superseded_by_mission_id?: string | null; tags?: readonly string[] | null }>(
  mission: M,
  byId: ReadonlyMap<string, M>,
): boolean {
  if (isWorking(mission.status)) return false;
  if (isSupersededMission(mission)) return true;
  const seen = new Set<string>([mission.id]);
  let parent = missionParent(mission);
  while (parent && !seen.has(parent)) {
    seen.add(parent);
    const row = byId.get(parent);
    if (!row) break;
    if (isSupersededMission(row)) return true;
    parent = missionParent(row);
  }
  return false;
}

export const ARCHIVE_DAY_MS = 24 * 60 * 60 * 1000;
export const ARCHIVE_WEEK_MS = 7 * ARCHIVE_DAY_MS;

/** Filter archived missions by minimum age (`updated_at` falling back to `created_at`). */
export function filterArchivedMissionsByAge<M extends { updated_at?: string | null; created_at?: string | null }>(
  rows: readonly M[],
  maxAgeMs?: number,
  now = Date.now(),
): M[] {
  if (!maxAgeMs) return [...rows];
  const cutoff = now - maxAgeMs;
  return rows.filter(mission => {
    const raw = mission.updated_at || mission.created_at || "";
    const timestamp = Date.parse(raw);
    return Number.isFinite(timestamp) && timestamp <= cutoff;
  });
}

/** Expand target mission IDs with any known descendants from loaded rows. */
export function expandMissionDescendants<M extends Linked>(
  ids: readonly string[],
  rows: readonly M[],
): string[] {
  const out = new Set(ids);
  if (!out.size || !rows.length) return [...out];
  let added = true;
  while (added) {
    added = false;
    for (const row of rows) {
      if (out.has(row.id)) continue;
      const parent = missionParent(row);
      if (parent && out.has(parent)) {
        out.add(row.id);
        added = true;
      }
    }
  }
  return [...out];
}

/** Parents referenced by loaded rows that the rows do not contain. */
export function missingParentIds<M extends Linked>(rows: readonly M[]): string[] {
  const ids = new Set(rows.map(m => m.id));
  const missing = new Set<string>();
  for (const row of rows) { const parent = missionParent(row); if (parent && !ids.has(parent)) missing.add(parent); }
  return [...missing];
}

/**
 * A page of missions ordered by recent activity can hold many workers while
 * their older parent falls off the page; the workers would then be listed as
 * roots. Fetch every missing ancestor by id (a parent that no longer exists
 * resolves to null) and list each one just before its first descendant, so
 * the parent takes the place its newest worker had.
 */
export async function withAncestors<M extends Linked>(rows: readonly M[], fetchById: (id: string) => Promise<M | null>, maxDepth = 8): Promise<M[]> {
  const known = new Map(rows.map(m => [m.id, m]));
  const fetched = new Map<string, M>();
  const tried = new Set<string>();
  for (let depth = 0; depth < maxDepth; depth++) {
    const wanted = missingParentIds([...known.values()]).filter(id => !tried.has(id));
    if (!wanted.length) break;
    wanted.forEach(id => tried.add(id));
    const results = await Promise.all(wanted.map(id => fetchById(id).catch(() => null)));
    for (const row of results) if (row && !known.has(row.id)) { known.set(row.id, row); fetched.set(row.id, row); }
  }
  if (!fetched.size) return [...rows];
  const out: M[] = [], placed = new Set<string>();
  const place = (row: M, seen: Set<string>) => {
    const parent = missionParent(row);
    if (parent && fetched.has(parent) && !placed.has(parent) && !seen.has(parent)) { seen.add(parent); place(fetched.get(parent)!, seen); }
    if (!placed.has(row.id)) { placed.add(row.id); out.push(row); }
  };
  for (const row of rows) place(row, new Set([row.id]));
  return out;
}
