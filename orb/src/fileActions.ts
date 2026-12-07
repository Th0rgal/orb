import {
  api,
  ApiError,
  archiveMission,
  connectionVersion,
  getApiUrl,
  getJwt,
  normalizeMissionFolder,
  type Mission,
  type MissionPlacementItem,
} from "./api";
import { writeClipboardReference } from "./clipboard";
import { localContextFile } from "./projectContext";
import { applyServerPlacementEvent, moveMission, moveMissions, planMissionMoves } from "./missionMove";
import { isArchivable, isArchived, isArchivedMission } from "./missionStatus";
import { isSupersededMission } from "./missionTree";

export interface FileClipboard { slug: string; path: string; copy: boolean; directory?: boolean; backend: string; account: string; nonce: string }
export type ClipboardItem =
  | { kind: "file"; slug: string; path: string; directory?: boolean }
  | { kind: "mission"; id: string };
export interface ItemsClipboard { items: ClipboardItem[]; copy: boolean; backend: string; account: string; nonce: string }
const prefix = "orb:file:";
const itemsPrefix = "orb:items:";
function clipboardAccount(): string {
  try {
    const payload = getJwt()?.split(".")[1];
    const sub = payload && JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/"))).sub;
    return typeof sub === "string" ? sub : "";
  } catch { return ""; }
}
export const fileParent = (path: string) => path.includes("/") ? path.slice(0, path.lastIndexOf("/")) : "";
export const fileName = (path: string) => path.split("/").at(-1)!;
export function fileDestination(path: string, value: string, rename: boolean): string {
  const input = value.trim();
  if (rename && (!input || input.includes("/") || input.includes("\\"))) throw new Error("Enter a name without slashes.");
  const destination = rename ? [fileParent(path), input].filter(Boolean).join("/") : [input, fileName(path)].filter(Boolean).join("/");
  if (destination.includes("\\") || /[\x00-\x1f\x7f]/.test(destination) || destination.split("/").some(p => !p || p === "." || p === ".."))
    throw new Error("Use a relative project path without '.' or '..'.");
  if (destination === path) throw new Error("Choose a different name or folder.");
  return destination;
}

export interface TransferFileResponse {
  path?: string;
  moved_missions?: MissionPlacementItem[];
  moved_crons?: number;
  local?: boolean;
}

export function didServerCascadeFolderTransfer(res: TransferFileResponse | void | undefined): boolean {
  return Boolean(res && typeof res === "object" && !res.local && Array.isArray(res.moved_missions) && typeof res.moved_crons === "number");
}

/** Files and folders share one transfer; another project receives a copy before the source is removed. */
export async function transferProjectFile(slug: string, path: string, destination: string, copy = false, project = slug): Promise<TransferFileResponse | void> {
  const version = connectionVersion();
  if (project !== slug) {
    // This computer's copy would happily create a project Core no longer has.
    const known = await api<{ projects?: Array<{ slug?: string; status?: string }> }>("/api/projects");
    if (version !== connectionVersion()) throw new Error("Connection changed. Try again.");
    if (!known.projects?.some(row => row.slug === project && row.status !== "archived" && row.status !== "deleted")) throw new Error("The destination project no longer exists. Refresh the project list.");
  }
  const local = await localContextFile(slug, copy ? "copy" : "move", path, destination, undefined, project === slug ? undefined : project);
  if (local) return { local: true };
  if (version !== connectionVersion()) throw new Error("Connection changed. Try again.");
  try {
    // A separate route: an older backend must refuse, not move within the source project.
    const res = await api<TransferFileResponse | void>(`/api/projects/${encodeURIComponent(slug)}/file/transfer${project === slug ? "" : `/${encodeURIComponent(project)}`}`, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ path, destination, copy }),
    });
    if (res && typeof res === "object" && Array.isArray(res.moved_missions) && res.moved_missions.length) {
      applyServerPlacementEvent(res.moved_missions);
    }
    return res;
  } catch (error) {
    if (error instanceof ApiError && error.status === 404) throw new Error(project === slug ? "Update the backend to enable file rename, move and copy." : "Update the backend to move files between projects.");
    throw error;
  }
}
export function makeFileReference(slug: string, path: string, copy: boolean, directory = false): string {
  return prefix + JSON.stringify({ slug, path, copy, ...(directory ? { directory } : {}), backend: getApiUrl(), account: clipboardAccount(), nonce: crypto.randomUUID() });
}
export async function copyFileReference(slug: string, path: string, copy: boolean, directory = false, clipboardData?: DataTransfer | null): Promise<string> {
  return writeClipboardReference(makeFileReference(slug, path, copy, directory), clipboardData);
}
export function readFileReference(text: string): FileClipboard | null {
  if (!text.startsWith(prefix)) return null;
  try {
    const value = JSON.parse(text.slice(prefix.length));
    return value.backend === getApiUrl() && value.account === clipboardAccount() && typeof value.slug === "string" && typeof value.path === "string" && typeof value.copy === "boolean" && ["undefined", "boolean"].includes(typeof value.directory) && typeof value.nonce === "string" ? value : null;
  } catch { return null; }
}
export function makeItemsReference(items: ClipboardItem[], copy: boolean): string {
  return itemsPrefix + JSON.stringify({ items, copy, backend: getApiUrl(), account: clipboardAccount(), nonce: crypto.randomUUID() });
}
export async function copyItemsReference(items: ClipboardItem[], copy: boolean, clipboardData?: DataTransfer | null): Promise<string> {
  return writeClipboardReference(makeItemsReference(items, copy), clipboardData);
}
export function readItemsReference(text: string): ItemsClipboard | null {
  if (!text.startsWith(itemsPrefix)) return null;
  try {
    const value = JSON.parse(text.slice(itemsPrefix.length));
    return value.backend === getApiUrl() && value.account === clipboardAccount() && Array.isArray(value.items) && typeof value.copy === "boolean" && typeof value.nonce === "string" ? value : null;
  } catch { return null; }
}

const containsFolder = (path: string, folder: string) => {
  const normPrefix = normalizeMissionFolder(path);
  const norm = normalizeMissionFolder(folder);
  return norm === normPrefix || (!!normPrefix && norm.startsWith(`${normPrefix}/`));
};
const missionFolderIn = (slug: string, path: string, mission: Mission) => {
  if (mission.project !== slug) return undefined;
  const norm = normalizeMissionFolder(mission.folder);
  return norm && containsFolder(path, norm) ? norm : undefined;
};

const isBlockingFolderMission = (m: Mission) => !isArchivedMission(m) && !isSupersededMission(m);
const folderWorkMsg = (action: string) => `Move or archive the agents in this folder before ${action} it.`;

/** Synchronous check against active (non-archived, non-superseded) missions already loaded in memory. */
export function folderWorkError(
  slug: string,
  path: string,
  knownMissions: readonly Mission[],
  action = "deleting",
): string | null {
  return knownMissions.some(m => isBlockingFolderMission(m) && missionFolderIn(slug, path, m) !== undefined)
    ? folderWorkMsg(action) : null;
}

/** Agents filed in a folder or below it. */
async function folderWork(slug: string, path: string, first = false) {
  const normPrefix = normalizeMissionFolder(path);
  const version = connectionVersion();
  const check = () => { if (version !== connectionVersion()) throw new Error("Connection changed. Try again."); };
  const missions = new Map<string, string>();
  const allById = new Map<string, Mission>();
  const collect = (list: Mission[]) => {
    for (const m of list) {
      allById.set(m.id, m);
      if (first && !isBlockingFolderMission(m)) continue;
      const at = missionFolderIn(slug, path, m);
      if (at !== undefined) missions.set(m.id, at);
    }
  };
  const scanPages = async (extra: string) => {
    for (let offset = 0; ; offset += 200) {
      const page = await api<Mission[]>(`/api/control/missions?project=${encodeURIComponent(slug)}&limit=200&offset=${offset}${extra}`);
      check();
      collect(page);
      if ((first && missions.size) || page.length < 200) break;
    }
  };
  if (!first) {
    await Promise.all([
      import("./localOrigins").then(m => m.localOrigins()).then(local => { check(); collect(local); }),
      scanPages("&all=true"),
    ]);
    check();
    return { missions, allMissions: [...allById.values()] };
  }
  collect(await import("./localOrigins").then(m => m.localOrigins()));
  check();
  if (!missions.size) await scanPages(`&folder_prefix=${encodeURIComponent(normPrefix)}`);
  return { missions, allMissions: [...allById.values()] };
}

/** Keep executable work visible: removing documents must not orphan active agents in its folder.
 *  Legacy tag-archived missions (`tags: ["archived"]`, non-acknowledged status) in the deleted
 *  subtree are also normalized to `status: "acknowledged"` so older Core servers do not resurrect
 *  the deleted folder virtually from `missions.folder`. */
export async function assertFolderHasNoWork(slug: string, path: string, action = "deleting"): Promise<void> {
  const work = await folderWork(slug, path, true);
  if (work.missions.size) throw new Error(folderWorkMsg(action));
  if (action === "deleting") {
    await Promise.all(work.allMissions
      .filter(m => missionFolderIn(slug, path, m) !== undefined && isArchivedMission(m) && !isArchived(m.status) && isArchivable(m.status))
      .map(m => archiveMission(m.id).catch(() => {})));
  }
}

/** Fallback helper for local-context or cross-project folder moves; server-side `transfer_file` cascades same-project moves automatically. */
export async function moveFolderWork(slug: string, path: string, destination: string, targetSlug = slug): Promise<void> {
  const normPath = normalizeMissionFolder(path);
  const normDest = normalizeMissionFolder(destination);
  const work = await folderWork(slug, normPath);
  const failed: string[] = [];
  const target = (folder: string) => normalizeMissionFolder(normDest + folder.slice(normPath.length));
  const byDest = new Map<string, string[]>();
  for (const [id, folder] of work.missions.entries()) {
    const dest = target(folder);
    byDest.set(dest, [...(byDest.get(dest) ?? []), id]);
  }
  const missionPlan = [...byDest.entries()].flatMap(([dest, ids]) =>
    planMissionMoves(ids, targetSlug, dest, work.allMissions));
  if (missionPlan.length) {
    let missionFailures = await moveMissions(missionPlan, targetSlug);
    const roots = missionPlan.filter(s => !s.viaRootId);
    if (missionFailures.length && roots.length > 1) {
      missionFailures = [];
      for (const step of roots) {
        await moveMission(step.id, targetSlug, step.folder, slug, !!step.includeDescendants)
          .catch(error => missionFailures.push({ id: step.id, error }));
      }
    }
    for (const f of missionFailures) failed.push(f.id.slice(0, 8));
  }
  if (failed.length) throw new Error(`The folder moved, but ${failed.join(", ")} could not follow. They remain visible under the previous path; move them to ${normDest}.`);
}
