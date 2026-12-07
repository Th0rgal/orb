import { api, ApiError, getMission, type Mission } from "./api";
import { machineIdentity, nativeInvoke } from "./clientRuns";
import type { LocalAccountSource } from "./localAccounts";
import { forgetBinding, localBinding, localInstalled, refreshLocalAgents, rememberBinding, thisComputerLabel } from "./localAgents";
import { nodeLabel } from "./machines/nodes";
import type { RequestPriority } from "./transportScheduler";
export type Machine = { kind: "core" } | { kind: "node" | "client"; id: string };
export interface TransferFile { path: string; bytes: number; sha256: string; executable: boolean }
export interface TransferLink { path: string; target: string }
export interface SkippedPath { path: string; reason: string }
export interface Manifest { files: TransferFile[]; excluded: string[]; bytes: number; links?: TransferLink[]; skipped?: SkippedPath[]; /** Left-behind paths `excluded` does not name. */ unlisted?: number }
export interface InventoryRow { path: string; folder: boolean; state: "moved" | "omitted" | "ignored" | "rebuildable" | "protected"; bytes: number; files: number }
/** `bytes` and `files` total everything moved by default, including rows a long listing left out. */
export interface WorkspaceInventory { rows: InventoryRow[]; bytes: number; files: number; /** Git history and the archived conversation, which always travel. */ reserved?: { bytes: number; files: number }; truncated: boolean; protected: number; limits: { bytes: number; files: number } }
export interface TransferAction {
  id: string; mission_id: string; phase: string; light?: boolean; source: Machine; destination: Machine;
  backend: string; model?: string | null; effort?: string | null;
  source_root?: string | null; destination_root?: string | null;
  manifest?: Manifest | null; receipt?: { root: string; bytes: number; files: number; digest: string } | null;
  created_at: string;
}
export interface Destination { machine: Machine; label: string; available: boolean; reason?: string; harnesses?: string[]; owner_kind?: string | null }
/** `features` and `source` are absent from a backend that predates them. */
export interface TransferView { version: number; source?: Machine; features?: string[]; actions: TransferAction[]; destinations: Destination[] }
export const machineLabel = (m: Machine) => m.kind === "core" ? "Core" : m.kind === "client" ? "This computer" : nodeLabel(m.id);
export const sameMachine = (a: Machine, b: Machine) => a.kind === b.kind && (a.kind === "core" || (b.kind !== "core" && a.id === b.id));
export const activeTransfer = (a: TransferAction) => !["activated", "cancelled"].includes(a.phase);
export async function inspectTransfer(id: string, priority?: RequestPriority): Promise<TransferView> {
  try { return await api<TransferView>(`/api/control/missions/${id}/machine-transfer`, undefined, undefined, priority); }
  catch (e) { if (e instanceof ApiError && [404, 405].includes(e.status)) throw new Error("Update the connected backend to enable machine transfer. The conversation has not moved."); throw e; }
}
export const transferRequest = <T = TransferAction>(id: string, body: Record<string, unknown>, signal?: AbortSignal) => api<T>(`/api/control/missions/${id}/machine-transfer`, {
  method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body), signal,
});
async function remoteTransferFiles<T>(action: TransferAction, side: "source" | "destination", operation: Record<string, unknown>): Promise<T> {
  // Checkpoint operations are idempotent. Bound a stalled fetch and retry its
  // same block; prepare/activate are deliberately outside this retry loop.
  for (let attempt = 0; ; attempt++) {
    try {
      const controller = new AbortController();
      const timeout = setTimeout(() => controller.abort(), 120_000);
      try {
        return await transferRequest<T>(action.mission_id, { op: "files", transfer_id: action.id, side, operation }, controller.signal);
      } finally {
        clearTimeout(timeout);
      }
    } catch (error) {
      const transient = error instanceof TypeError
        || (error instanceof DOMException && ["TimeoutError", "AbortError"].includes(error.name))
        || (error instanceof ApiError && (error.status >= 500 || [408, 429].includes(error.status)));
      if (!transient || attempt >= 2) throw error;
      await new Promise(resolve => setTimeout(resolve, 500 * (attempt + 1)));
    }
  }
}
export async function transferFiles<T>(action: TransferAction, side: "source" | "destination", operation: Record<string, unknown>): Promise<T> {
  // Core owns the archived conversation, even when Orb owns workspace files.
  if (side === "source" && operation.op === "read" && operation.path === `.paloma/transfers/${action.id}/conversation.txt`) {
    return remoteTransferFiles<T>(action, side, operation);
  }
  if (action[side].kind === "client") {
    if ((action[side] as { id: string }).id !== await machineIdentity()) throw new Error("Open Orb on the computer participating in this transfer.");
    const invoke = nativeInvoke();
    if (!invoke) throw new Error("The native transfer adapter is unavailable. Update Orb desktop.");
    return await invoke("local_machine_transfer", { id: action.mission_id, transferId: action.id, side, operation }) as T;
  }
  return remoteTransferFiles<T>(action, side, operation);
}
/** Resolves to nothing when the source predates the inventory; any other failure is thrown. */
export async function inventoryTransfer(action: TransferAction): Promise<WorkspaceInventory | undefined> {
  try { return await transferFiles<WorkspaceInventory>(action, "source", { op: "inventory" }); }
  catch (error) {
    // An older backend cannot parse the operation (422); an older node is reported by Core.
    if (error instanceof ApiError && (error.status === 422 || error.detail.includes("does not support this transfer operation"))) return undefined;
    throw error;
  }
}
export const selectTransfer = (action: TransferAction, selection: { omit: string[]; include: string[] }) => transferFiles(action, "source", { op: "select", ...selection });
export async function snapshotTransfer(action: TransferAction): Promise<TransferAction> {
  if (action.manifest) return action;
  if (action.source.kind !== "client") return transferFiles(action, "source", { op: "snapshot" });
  const binding = localBinding(action.mission_id);
  if (!binding) throw new Error("The source workspace is unavailable on this computer.");
  const [manifest, clientId] = await Promise.all([
    transferFiles<Manifest>(action, "source", { op: "snapshot" }),
    machineIdentity(),
  ]);
  // A backend that predates links would record the files and silently drop the links.
  if (manifest.links?.length && !(await inspectTransfer(action.mission_id)).features?.includes("links")) throw new Error("Update the connected backend to move a workspace containing links. The conversation has not moved.");
  return transferRequest(action.mission_id, { op: "client_snapshot", transfer_id: action.id, client_id: clientId, root: binding.cwd, manifest });
}
const TRANSFER_BLOCK = 1024 * 1024;
const TRANSFER_WORKERS = 8;
export const BULK_COPY_FEATURE = "bulk_copy";
export interface BulkCopyStatus { state: "running" | "done" | "failed"; bytes: number; total: number; error?: string }
/**
 * Core streams one archive from the source (Core or a node) straight into a node destination,
 * never through this client. Resolves false when the backend cannot, or the copy failed and
 * ended, so the caller falls back to the per-file path (which resumes from what was written;
 * the destination verify stays authoritative either way).
 */
export async function bulkCopyTransfer(action: TransferAction, progress: (done: number, total: number) => void, cancelled: () => boolean = () => false, pollMs = 1000): Promise<boolean> {
  if (action.light || action.source.kind === "client" || action.destination.kind !== "node") return false;
  let failures = 0;
  for (let first = true; ; first = false) {
    if (cancelled()) throw new Error("Transfer cancelled before activation.");
    let status: BulkCopyStatus;
    try {
      status = await transferRequest<BulkCopyStatus>(action.mission_id, { op: "bulk_copy", transfer_id: action.id });
      failures = 0;
    } catch (error) {
      // Refused before starting: nothing was written by Core, use the per-file path.
      if (first) return false;
      // A copy may still be running in Core; do not race it with per-file writes.
      if (++failures >= 3) throw error;
      await new Promise(resolve => setTimeout(resolve, pollMs));
      continue;
    }
    progress(status.bytes, status.total);
    if (status.state === "done") return true;
    if (status.state === "failed") return false;
    await new Promise(resolve => setTimeout(resolve, pollMs));
  }
}
export async function copyTransfer(action: TransferAction, progress: (done: number, total: number) => void, cancelled: () => boolean = () => false, features?: string[], pollMs?: number): Promise<TransferAction> {
  if (action.phase === "verified" || action.phase === "activated") return action;
  const manifest = action.manifest;
  if (!manifest) throw new Error("Prepare a workspace snapshot first.");
  if (features?.includes(BULK_COPY_FEATURE) && await bulkCopyTransfer(action, progress, cancelled, pollMs)) return action;
  const staged = await transferFiles<{ sealed: boolean; received: Record<string, number> }>(action, "destination", { op: "stage", manifest });
  if (staged.sealed) return action;
  let done = 0;
  // Each block is a source read plus a destination write, relayed through Core.
  // Copy files concurrently so many small files don't serialize on latency;
  // blocks inside one file stay ordered.
  const copyFile = async (file: TransferFile) => {
    const received = staged.received?.[file.path] ?? 0;
    done += received; progress(done, manifest.bytes);
    for (let offset = received; offset < file.bytes || (file.bytes === 0 && offset === 0); offset += TRANSFER_BLOCK) {
      if (cancelled()) throw new Error("Transfer cancelled before activation.");
      const { data } = file.bytes === 0 ? { data: "" } : await transferFiles<{ data: string }>(action, "source", { op: "read", path: file.path, offset });
      await transferFiles(action, "destination", { op: "write", path: file.path, offset, data });
      done += Math.min(TRANSFER_BLOCK, file.bytes - offset); progress(done, manifest.bytes);
      if (file.bytes === 0) break;
    }
  };
  const queue = manifest.files.filter(file => file.bytes === 0 || (staged.received?.[file.path] ?? 0) < file.bytes);
  for (const file of manifest.files) if (!queue.includes(file)) { done += file.bytes; }
  progress(done, manifest.bytes);
  let next = 0;
  const worker = async () => { while (next < queue.length) await copyFile(queue[next++]); };
  await Promise.all(Array.from({ length: Math.min(TRANSFER_WORKERS, queue.length) }, worker));
  return action;
}
export async function verifyTransfer(action: TransferAction): Promise<TransferAction> {
  if (action.phase === "verified" || action.phase === "activated") return action;
  if (action.destination.kind !== "client") return transferFiles(action, "destination", { op: "verify" });
  const [receipt, clientId] = await Promise.all([
    transferFiles(action, "destination", { op: "verify" }),
    machineIdentity(),
  ]);
  return transferRequest(action.mission_id, { op: "client_verified", transfer_id: action.id, client_id: clientId, receipt });
}
export async function adoptTransferredWorkspace(action: TransferAction, accountSource?: LocalAccountSource) {
  if (action.phase !== "activated" || action.destination.kind !== "client") return;
  if (action.destination.id !== await machineIdentity()) return;
  if (!action.destination_root) throw new Error("Destination receipt has no workspace.");
  const old = localBinding(action.mission_id);
  if (old?.cwd === action.destination_root && (!["antigravity", "vibe"].includes(action.backend) || old.transferId === action.id)) return; // retain the new native session on subsequent reads
  const missionPromise = action.backend === "vibe" ? getMission(action.mission_id, { includeHistory: false }) : undefined;
  missionPromise?.catch(() => {});
  const cachedCli = localInstalled().find(r => r.id === action.backend && r.installed && r.path);
  if (cachedCli) void refreshLocalAgents(false);
  const cli = cachedCli ?? (await refreshLocalAgents()).find(r => r.id === action.backend && r.installed && r.path);
  if (!cli?.path) throw new Error("Install the selected harness on this computer before continuing.");
  const planMode = missionPromise ? (await missionPromise).agent === "plan" : false;
  await rememberBinding(action.mission_id, { harness: action.backend, bin: cli.path, cwd: action.destination_root, model: action.model ?? undefined, transferId: action.id, planMode, ...(accountSource ? { accountSource } : {}) });
}
/** A conversation that left this computer keeps no local binding here: the binding would still
 * call it "This computer" and make a later agent transfer bind its fork here (1 Dec 2026, e2e). */
export async function releaseMovedAwayBinding(action: TransferAction) {
  if (action.phase !== "activated" || action.source.kind !== "client" || !nativeInvoke()) return;
  const here = await machineIdentity();
  if (action.source.id !== here || (action.destination.kind === "client" && action.destination.id === here)) return;
  await forgetBinding(action.mission_id);
}
export async function activateTransfer(action: TransferAction, options?: { accountSource?: LocalAccountSource }): Promise<Mission> {
  let clientSourceVerified: string | undefined;
  if (action.source.kind === "client" && !action.light) {
    [, clientSourceVerified] = await Promise.all([
      transferFiles(action, "source", { op: "check_source" }),
      machineIdentity(),
    ]);
  }
  const toHere = action.destination.kind === "client" && !!nativeInvoke();
  const receipt = await transferRequest(action.mission_id, { op: "activate", transfer_id: action.id, client_source_verified: clientSourceVerified, ...(toHere ? { client_label: thisComputerLabel() } : {}) });
  await releaseMovedAwayBinding(receipt);
  await adoptTransferredWorkspace(receipt, options?.accountSource);
  return getMission(action.mission_id, { includeHistory: false, priority: "p0" });
}
