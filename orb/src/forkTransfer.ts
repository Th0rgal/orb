import { cancelTransferSource, isForkOf, type forkMission } from "./forkApi";
import { registerTransferAccess } from "./transferAccess";
import { DONE_STATUSES, isArchivable, isArchived, isFailedStatus, isReady, remoteJobEnded, remoteJobFailed } from "./missionStatus";
import { ArchivePending, uncertainArchiveResponse, ApiError, authModeState, connectionVersion, currentUser, getApiUrl, transferArchiveConflict, transferFence, type TransferFence, archiveMission, getMission, type CodexServiceTier, type Mission } from "./api";
import { flushClientLink } from "./clientLink";
import { localBinding, localRunActive, stopLocal } from "./localAgents";
import { createSignal } from "solid-js";
import { peekTranscript } from "./missionCache";
import { getMissionEventPage, storedToStream } from "./stream";
import { dismissToast, notify } from "./toast";
import { buildTranscript, type StreamItem } from "./transcriptModel";
import { quotaSafeStorage } from "./storage";

export type TransferStage = "preparing" | "source_stopped" | "destination_starting" | "running" | "failed";
export type TransferArchiveState = "idle" | "archiving" | "archived" | "failed";

export type HarnessTransfer = {
  sourceId: string;
  targetSignature: string;
  payload: Parameters<typeof forkMission>[1];
  stage: TransferStage;
  archiveState: TransferArchiveState;
  conflict?: boolean;
  // Retain exactly what this window read, including legacy JSON key order.
  restoredReceipt?: string;
  destination?: Mission;
  fence?: TransferFence;
  destinationId?: string;
  error?: string;
};

const [transfers, setTransfers] = createSignal<Readonly<Record<string, HarnessTransfer>>>({});
const watchTimers = new Map<string, ReturnType<typeof setTimeout>>();

// Persist only the fork request, its destination identity and the stopped
// snapshot. Never serialize a mission, transcript or authentication token.
export function transferScope(sourceId: string): string {
  const account = currentUser()?.id;
  const mode = authModeState();
  if (!account && mode !== "disabled" && mode !== "single_tenant") return "";
  return "orb.handoff.v1:" + JSON.stringify([getApiUrl(), mode, account ?? null, sourceId]);
}

const transferBusy = () => new Error("Transfer already in progress. Reopen this menu to check the saved transfer.");

// Use the same primitive even if only one window has Web Locks. A version
// upgrade waits for all older connections to close, and exactly one opener
// of the new version receives upgradeneeded. The winner holds its connection
// until the operation finishes. The database contains no account or job data.
export async function withTransferLock(run: () => Promise<void>) {
  if (typeof indexedDB === "undefined") throw new Error("Transfer unavailable. This browser cannot coordinate multiple windows.");
  const name = "orb-transfer-mutex";
  // A blocked upgrade stays queued even after its caller gives up. Bound
  // both opens, discarding late connections without running their actions.
  const open = (version?: number) => new Promise<IDBDatabase>((resolve, reject) => {
    const next = indexedDB.open(name, version);
    let upgraded = false, expired = false;
    const busy = () => { expired = true; clearTimeout(timer); reject(transferBusy()); };
    const timer = setTimeout(busy, 2000);
    next.onblocked = busy;
    next.onupgradeneeded = () => {
      if (expired) next.transaction!.abort();
      else upgraded = true;
    };
    next.onerror = () => {
      clearTimeout(timer);
      reject(next.error?.name === "VersionError" ? transferBusy() : next.error);
    };
    next.onsuccess = () => {
      clearTimeout(timer);
      if (!expired && (version === undefined || upgraded)) resolve(next.result);
      else { next.result.close(); reject(transferBusy()); }
    };
  });
  const probe = await open();
  const version = probe.version;
  probe.close();
  const db = await open(version + 1);
  try { await run(); } finally { db.close(); }
}

// A reconnect may rehydrate durable requests, but never an in-flight promise.
function liveKey(id: string) {
  return connectionVersion() + ":" + transferScope(id);
}

function savePending(t: HarnessTransfer) {
  const key = transferScope(t.sourceId);
  if (!key || !t.fence) throw new Error("Wait for a confirmed account and source version before transferring.");
  quotaSafeStorage.setItem(key, pendingReceipt(t));
  delete t.restoredReceipt;
}

function pendingReceipt(t: HarnessTransfer) {
  const { sourceId, targetSignature, payload, fence } = t;
  return JSON.stringify({ sourceId, targetSignature, payload, fence, started: t.stage === "running", destinationId: t.destination?.id ?? t.destinationId });
}

export function restoreTransfer(sourceId: string) {
  const key = transferScope(sourceId);
  if (!key || transferForSource(sourceId)) return;
  const raw = localStorage.getItem(key);
  if (!raw) return;
  let restored: HarnessTransfer;
  try { restored = parsePending(sourceId, raw); }
  catch {
    localStorage.removeItem(key);
    throw new Error("Invalid saved transfer. Check the original conversation before starting another transfer.");
  }
  setTransfers(all => ({ ...all, [liveKey(sourceId)]: restored }));
}

function parsePending(sourceId: string, raw: string): HarnessTransfer {
  const t = JSON.parse(raw);
  if (t?.sourceId !== sourceId || typeof t.targetSignature !== "string" ||
      !["backend","model_override","model_effort","idempotency_key"].every(k => typeof t.payload?.[k] === "string") ||
      !t.payload.idempotency_key.trim() || t.payload.id === sourceId || t.payload.id !== t.payload.idempotency_key || !t.payload.backend ||
      (t.payload.remote_node_id !== undefined && typeof t.payload.remote_node_id !== "string") ||
      (t.payload.service_tier !== undefined && !["standard", "fast", "ultrafast"].includes(t.payload.service_tier)) ||
      Object.keys(t.payload).some(k => !["id","backend","model_override","model_effort","idempotency_key","remote_node_id","service_tier","archive_after_fork"].includes(k)) ||
      !t.fence || typeof t.started !== "boolean" || (t.started && !t.destinationId) ||
      (t.destinationId !== undefined && (typeof t.destinationId !== "string" || t.destinationId !== t.payload.id || t.destinationId === sourceId))) {
    throw new Error("Invalid saved transfer. Refresh the original conversation.");
  }
  const fence = transferFence({ state_revision: t.fence.expected_state_revision, run_generation: t.fence.expected_run_generation });
  if (t.payload.archive_after_fork !== undefined) {
    // Reconstruct from the journal's verified fence. Never replay arbitrary nested data.
    t.payload.archive_after_fork = fence;
  }
  return { sourceId, restoredReceipt: raw, targetSignature: t.targetSignature, payload: t.payload, fence, destinationId: t.destinationId,
    stage: t.started ? "running" : "source_stopped", archiveState: t.started ? "failed" : "idle" };
}

export function putTransfer(next: HarnessTransfer) {
  const scope = liveKey(next.sourceId);
  if ((next.stage === "source_stopped" && !next.error) || next.stage === "destination_starting" ||
      (next.stage === "running" && next.archiveState === "idle")) savePending(next);
  if (next.stage === "failed" || next.archiveState === "archived") forgetTransfer(next);
  setTransfers(all => ({ ...all, [scope]: next }));
  return next;
}

function forgetTransfer(current: HarnessTransfer) {
  // A different window may already have reserved a later intent.
  const key = transferScope(current.sourceId);
  const raw = localStorage.getItem(key);
  if (raw && JSON.parse(raw)?.payload?.idempotency_key === current.payload.idempotency_key) localStorage.removeItem(key);
}

export function updateTransfer(sourceId: string, fn: (current: HarnessTransfer) => HarnessTransfer | undefined) {
  const scope = liveKey(sourceId);
  const current = transferForSource(sourceId);
  if (!current) return;
  const updated = fn(current);
  if (updated) return putTransfer(updated);
  if (current.stage !== "preparing") forgetTransfer(current);
  setTransfers(all => {
    const copy = { ...all };
    delete copy[scope];
    return copy;
  });
}

function stopWatcher(sourceId: string) {
  const timer = watchTimers.get(sourceId);
  if (timer !== undefined) {
    clearTimeout(timer);
    watchTimers.delete(sourceId);
  }
}

export function resetTransfersForTest(): void {
  for (const sourceId of [...watchTimers.keys()]) stopWatcher(sourceId);
  setTransfers({});
}

export const transferForSource = (sourceId: string | null | undefined): HarnessTransfer | undefined =>
  sourceId ? transfers()[liveKey(sourceId)] : undefined;

export const transferForDestination = (destinationId: string | null | undefined): HarnessTransfer | undefined => {
  if (!destinationId) return undefined;
  return Object.values(transfers()).find(t => t.destination?.id === destinationId && transferForSource(t.sourceId) === t);
};

export const targetKey = (backend: string, model: string, effort: string, speed?: CodexServiceTier, remoteNodeId?: string | null) =>
  JSON.stringify([backend, model, effort, backend === "codex" ? (speed ?? "standard") : "", remoteNodeId ?? ""]);

export function destinationStartupOutcome(
  mission: Mission | null | undefined,
  items: readonly StreamItem[] = [],
  liveActivity = false,
): "pending" | "running" | "failed" {
  let lastUser = -1;
  for (let i = items.length - 1; i >= 0; i--) {
    const it = items[i];
    if (it.kind === "user" && !it.queued) { lastUser = i; break; }
  }
  const afterUser = items.slice(lastUser + 1);
  const status = (mission?.status ?? "").toLowerCase();
  const hasError = afterUser.some(item => item.kind === "error");
  const job = mission?.remote_job;
  const jobFailed = !!job && remoteJobEnded(job) && remoteJobFailed(job);
  // A fork can contain the source's entire transcript before its first run.
  if (hasError || jobFailed || isArchived(status) || mission?.superseded_by_mission_id || isFailedStatus(status) || status === "interrupted" || status === "cancelled" || status === "canceled") {
    return "failed";
  }
  const hasOutput = liveActivity || afterUser.some(item =>
    item.kind === "tool" || ((item.kind === "think" || (item.kind === "text" && item.live)) && !!item.text.trim()),
  );
  if (hasOutput || DONE_STATUSES.has(status) || isReady(status)) return "running";
  return "pending";
}

/** What Core says is still running when it refuses to archive a conversation
 * (`409 mission_running`), or `undefined` for any other answer. Mirrored on iOS and
 * Android; cases in shared/orb-spec/fixtures/transfer-archive-refusal.json. */
export function transferArchiveRefusal(status: number, detail: string): string | undefined {
  if (status !== 409) return undefined;
  let body: { error?: unknown; blocking_count?: unknown; source_blocking?: unknown } | null;
  try { body = JSON.parse(detail); } catch { return undefined; }
  if (!body || typeof body !== "object" || body.error !== "mission_running") return undefined;
  const source = body.source_blocking === true;
  const children = (typeof body.blocking_count === "number" ? body.blocking_count : 0) - (source ? 1 : 0);
  const childText = children === 1 ? "1 child mission" : `${children} child missions`;
  if (source && children > 0) return `The original conversation and ${childText} are still running.`;
  if (source) return "The original conversation is still running.";
  if (children > 0) return `${childText} of the original conversation ${children === 1 ? "is" : "are"} still running.`;
  return "The original conversation or one of its child missions is still running.";
}

const archiveRefusal = (e: unknown) => e instanceof ApiError ? transferArchiveRefusal(e.status, e.detail) : undefined;

class SourceChanged extends Error {}

export function checkPending(expected: HarnessTransfer) {
  // Another window may have recorded a newer stop for the very same fork.
  if (localStorage.getItem(transferScope(expected.sourceId)) !== (expected.restoredReceipt ?? pendingReceipt(expected))) {
    throw new Error("Saved transfer changed. Reload before continuing.");
  }
}

export function recordForkConflict(expected: HarnessTransfer, message: string) {
  // A duplicate confirms the ID exists. Future retries must read it, never POST again.
  const next = { ...expected, destinationId: expected.destinationId ?? expected.payload.id, conflict: true, error: message };
  if (!expected.destinationId) savePending(next);
  putTransfer(next);
}

export async function dismissChangedTransfer(expected: HarnessTransfer, current: () => boolean = () => true) {
  const { sourceId } = expected;
  const active = () => current() && transferForSource(sourceId) === expected;
  if (!expected.conflict || (expected.archiveState !== "failed" && expected.stage !== "source_stopped") || !active()) return false;
  const source = await getMission(sourceId, { fresh: true, coreOnly: true, includeHistory: false });
  transferFence(source);
  if (!active() || source.id !== sourceId) return false;
  checkPending(expected);
  updateTransfer(sourceId, () => undefined);
  dismissToast(`transfer-archive:${sourceId}`);
  return true;
}

/** Forget a fork request whose original conversation has since run again. Its reply was lost, and Core
 * only accepts the exact version it was saved for, so it can never finish. Nothing changes on Core.
 * Returns the conversation it did create, if any, or `undefined` when the request may still be live. */
export async function releaseAbandonedTransfer(expected: HarnessTransfer, current: () => boolean): Promise<{ destination?: Mission } | undefined> {
  const { sourceId, fence, payload } = expected;
  const active = () => current() && transferForSource(sourceId) === expected;
  if (expected.stage !== "source_stopped" || !fence || !active()) return;
  const read = (id: string) => getMission(id, { fresh: true, coreOnly: true, includeHistory: false });
  const source = await read(sourceId);
  if (!active() || source.id !== sourceId || source.superseded_by_mission_id || isArchived(source.status) ||
      transferFence(source).expected_run_generation <= fence.expected_run_generation) return;
  const child = await read(payload.id!).catch(e => {
    if (e instanceof ApiError && e.status === 404) return undefined;
    throw e;
  });
  if (!active()) return;
  checkPending(expected);
  updateTransfer(sourceId, () => undefined);
  return { destination: child && isForkOf(child, sourceId) && !isArchived(child.status) ? child : undefined };
}

/** Never stop a different execution in response to a delayed refusal. */
async function archiveReplacedSource(t: HarnessTransfer, requireCurrent: () => void,
    beforeDispatch: () => void, persistStop: (next: TransferFence) => void) {
  const { sourceId } = t;
  if (!t.fence) throw new Error("Missing transfer receipt.");
  let fence = t.fence;
  const destinationId = t.destination?.id ?? t.destinationId;
  if (!destinationId) throw new Error("Missing transfer receipt.");
  const snapshot = () => getMission(sourceId, { fresh: true, coreOnly: true, includeHistory: false });
  const guardedStop = async (source: Mission) => {
    requireCurrent();
    if (source.id !== sourceId) throw new Error("Connection changed.");
    const observed = transferFence(source);
    if (source.superseded_by_mission_id || observed.expected_state_revision !== fence.expected_state_revision ||
        observed.expected_run_generation !== fence.expected_run_generation) {
      throw new SourceChanged("The original conversation changed. Refresh before continuing.");
    }
    if (!sourceStopped(source)) {
      if (localBinding(sourceId) || source.backend?.startsWith("cloud_")) {
        throw new Error("Stop the agent before retrying the transfer.");
      }
      // Only a matching hosted stop receipt plus fresh detail can advance
      // the saved version. Never adopt the version from a conflict read.
      const stopped = await stopSource(sourceId, source, beforeDispatch);
      requireCurrent();
      fence = transferFence(stopped);
      persistStop(fence);
    }
  };
  const submit = async () => {
    const { backend, model_override, model_effort } = t.payload;
    for (let poll = 0; ; poll++) {
      beforeDispatch();
      try {
        return await archiveMission(sourceId, destinationId, fence, { backend, model_override,
          ...(poll > 0 ? { poll_only: true } : {}),
          ...(model_effort.trim() ? { model_effort } : {}) });
      } catch (e) {
        if (!(e instanceof ArchivePending) || poll >= 20) throw e;
        await new Promise(resolve => setTimeout(resolve, Math.min(5000, e.delayMs * 2 ** Math.min(poll, 3)) + Math.random() * 200));
      }
    }
  };
  const source = await snapshot();
  if (!sourceStopped(source)) await guardedStop(source);
  try {
    await submit();
  } catch (e) {
    if (!archiveRefusal(e)) throw e;
    requireCurrent();
    await guardedStop(await snapshot());
    await submit();
  }
}

export async function retryTransferArchive(sourceId: string, canDispatch: () => boolean = () => true): Promise<boolean> {
  const current = transferForSource(sourceId);
  if (!current || current.stage !== "running" || current.archiveState === "archiving" || current.archiveState === "archived") {
    return current?.archiveState === "archived";
  }
  const version = connectionVersion();
  let attempt = { ...current, archiveState: "archiving" as const, error: undefined, conflict: false };
  putTransfer(attempt);
  const active = () => version === connectionVersion() && transferForSource(sourceId) === attempt;
  const requireCurrent = () => {
    if (!active()) throw new Error("Connection changed.");
    checkPending(attempt);
  };
  // Only an explicit picker retry has a UI owner. A stop already sent may
  // advance the durable fence after dismissal, but cannot trigger an archive.
  const closed = new Error("Transfer menu closed.");
  const progress = setTimeout(() => {
    if (active()) notify({ key: `transfer-archive:${sourceId}`, kind: "info", timeout: 10000,
      title: "New agent running", message: "Confirming archive of the original conversation…" });
  }, 1200);
  const beforeDispatch = () => {
    requireCurrent();
    if (!canDispatch()) throw closed;
  };
  try {
    beforeDispatch();
    await archiveReplacedSource(attempt, requireCurrent, beforeDispatch, fence => {
      const updated = { ...attempt, fence };
      savePending(updated);
      attempt = updated;
      putTransfer(attempt);
    });
    requireCurrent();
    updateTransfer(sourceId, t => ({ ...t, stage: "running", archiveState: "archived", error: undefined }));
    dismissToast(`transfer-archive:${sourceId}`);
    window.dispatchEvent(new CustomEvent("orb:mission-archived", { detail: { id: sourceId } }));
    return true;
  } catch (e) {
    if (!active()) return false;
    if (e === closed) {
      dismissToast(`transfer-archive:${sourceId}`);
      putTransfer({ ...attempt, archiveState: "failed", error: current.error, conflict: current.conflict });
      return false;
    }
    const conflict = e instanceof SourceChanged || transferArchiveConflict(e);
    if (e instanceof ApiError && (conflict || e.status === 409)) {
      await getMission(sourceId, { fresh: true, coreOnly: true, includeHistory: false }).catch(() => undefined);
      if (!active()) return false;
    }
    const uncertain = uncertainArchiveResponse(e) || e instanceof ArchivePending;
    const message = uncertain ? "The new agent is running. Check the original conversation’s archive status."
      : conflict ? "The original or destination conversation changed. Review both before continuing."
      : archiveRefusal(e) ?? (e instanceof Error ? e.message : String(e));
    updateTransfer(sourceId, t => ({ ...t, stage: "running", archiveState: "failed", conflict, error: message }));

    notify({
      kind: "error",
      key: `transfer-archive:${sourceId}`,
      title: uncertain ? "Waiting for archive confirmation" : "The new agent is running, but the original conversation could not be archived",
      message,
      actions: [{ label: uncertain ? "Check status" : "Retry archiving", primary: true, run: () => { if (transferForSource(sourceId)?.payload === current.payload) void retryTransferArchive(sourceId); } }],
    });
    return false;
  } finally {
    clearTimeout(progress);
  }
}

export function observeTransferDestination(
  mission: Mission | null | undefined,
  items: readonly StreamItem[] = [],
  liveActivity = false,
): void {
  const destinationId = mission?.id;
  if (!destinationId) return;
  const current = transferForDestination(destinationId);
  if (!current || current.stage !== "destination_starting") return;
  const outcome = destinationStartupOutcome(mission, items, liveActivity);
  if (outcome !== "pending") {
    stopWatcher(current.sourceId);
    try {
      checkPending(current);
      putTransfer({ ...current, destination: mission ?? current.destination, stage: outcome, archiveState: "idle", error: undefined });
    } catch (e) {
      pauseStartup(current, String(e));
      return;
    }
    if (outcome === "running") void retryTransferArchive(current.sourceId);
    return;
  }
  if (mission && mission !== current.destination) {
    setTransfers(all => ({ ...all, [liveKey(current.sourceId)]: { ...current, destination: mission } }));
  }
}

// Keep the already-created ID even when storage is unavailable. A retry
// must re-read the destination and never submit a second fork.
function pauseStartup(current: HarnessTransfer, error: string, conflict = false) {
  putTransfer({ ...current, stage: "source_stopped", destinationId: current.destination!.id,
    destination: undefined, error, conflict });
}

export function watchTransferDestination(sourceId: string, destinationId: string) {
  stopWatcher(sourceId);
  const pending = transferForSource(sourceId);
  if (!pending || pending.stage !== "destination_starting" || pending.destination?.id !== destinationId) return;
  const key = liveKey(sourceId);
  const mark = (error?: string) => {
    const current = transferForSource(sourceId);
    if (current?.payload === pending.payload && current.stage === "destination_starting")
      setTransfers(all => ({ ...all, [key]: { ...current, error } }));
  };
  if (pending.error) mark();
  const version = connectionVersion();
  const delays = [60, 200, 500, 1000, 2000, 3500, 5000, 5000, 5000, 5000];
  let step = 0;
  const tick = () => {
    const current = transferForSource(sourceId);
    if (!current || current.stage !== "destination_starting" || current.destination?.id !== destinationId) {
      stopWatcher(sourceId);
      return;
    }
    const timer = setTimeout(async () => {
      watchTimers.delete(sourceId);
      const active = transferForSource(sourceId);
      if (!active || active.stage !== "destination_starting" || active.destination?.id !== destinationId) return;
      try {
        const cached = peekTranscript(destinationId)?.items;
        const [freshMission, page] = await Promise.all([
          getMission(destinationId, { fresh: true, coreOnly: true, includeHistory: false }),
          cached?.length ? Promise.resolve(null) : getMissionEventPage(destinationId, { limit: 20 }).catch(() => null),
        ]);
        if (version !== connectionVersion() || transferForSource(sourceId)?.payload !== active.payload) return;
        const items = cached?.length
          ? cached
          : page?.events?.length
            ? buildTranscript(page.events.map(storedToStream).filter((ev): ev is NonNullable<typeof ev> => ev !== null))
            : [];
        if (freshMission?.id === destinationId) observeTransferDestination(freshMission, items);
      } catch (e) {
        const latest = transferForSource(sourceId);
        if (version !== connectionVersion() || latest?.payload !== active.payload || latest.stage !== "destination_starting") return;
        if (e instanceof ApiError && e.status === 404) {
          try {
            checkPending(latest);
            pauseStartup(latest, "The destination no longer exists.", true);
          } catch (error) {
            pauseStartup(latest, String(error));
          }
        }
      } finally {
        const latest = transferForSource(sourceId);
        if (version === connectionVersion() && latest?.payload === active.payload && latest.stage === "destination_starting") {
          if (++step < delays.length) tick();
          else mark("Waiting for the new agent to start.");
        }
      }
    }, delays[step]);
    (timer as unknown as { unref?: () => void }).unref?.();
    watchTimers.set(sourceId, timer);
  };
  tick();
}

export function isDefinitiveRefusal(error: unknown): boolean {
  return error instanceof ApiError && error.status >= 400 && error.status < 500 && error.status !== 408 && error.status !== 429;
}

/** Stops a conversation that another version replaces, if it is still running. */
export async function stopSource(id: string, snapshot?: Mission, check?: () => void): Promise<Mission> {
  const read = () => getMission(id, { fresh: true, includeHistory: false, coreOnly: true });
  const version = connectionVersion();
  let current = snapshot ?? await read();
  if (version !== connectionVersion()) throw new Error("Connection changed.");
  if (current.id !== id || current.superseded_by_mission_id) throw new Error("The original conversation changed. Refresh before continuing.");
  if (localBinding(id)) {
    const before = transferFence(current);
    check?.();
    await stopLocal(id);
    if (version !== connectionVersion()) throw new Error("Connection changed.");
    await flushClientLink(id).catch(() => {});
    if (version !== connectionVersion()) throw new Error("Connection changed.");
    const after = await read();
    if (version !== connectionVersion() || after.id !== id || after.superseded_by_mission_id ||
        localRunActive(id) || after.run_generation !== before.expected_run_generation) {
      throw new Error("The original local agent changed. Refresh before continuing.");
    }
    const observed = transferFence(after);
    if (sourceStopped(after) && observed.expected_state_revision >= before.expected_state_revision) return after;
    // Flushing the stopped process can advance its revision. Cancel only
    // that same generation, using the fresh revision as Core's precondition.
    if (sourceStopped(current) || observed.expected_state_revision < before.expected_state_revision) {
      throw new Error("The original local agent changed. Refresh before continuing.");
    }
    current = after;
  }
  if (sourceStopped(current)) return current;
  check?.();
  const receipt = await cancelTransferSource(current);
  for (let i = 0; i < 20; i++) {
    if (version !== connectionVersion()) throw new Error("Connection changed.");
    const m = await read();
    if (version !== connectionVersion() || m.id !== id || m.superseded_by_mission_id) {
      throw new Error("The original conversation changed. Refresh before continuing.");
    }
    if (sourceStopped(m)) {
      const observed = transferFence(m);
      // Cloud only acknowledges the cancellation request, then the provider
      // settles it asynchronously within the original run generation.
      if (receipt
        ? observed.expected_state_revision !== receipt.expected_state_revision ||
          observed.expected_run_generation !== receipt.expected_run_generation
        : m.run_generation !== current.run_generation || observed.expected_state_revision <= current.state_revision!) {
        throw new Error("The original conversation changed. Refresh before continuing.");
      }
      return m;
    }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("The original agent has not stopped yet. Wait and retry the transfer.");
}

export function sourceStopped(m: Mission): boolean {
  return (isArchivable(m.status) || m.status === "acknowledged") && m.execution?.state !== "running"
    && !["queued", "running"].includes(m.remote_job?.node_state ?? "");
}

registerTransferAccess({ transferForSource, transferForDestination, observeTransferDestination });
