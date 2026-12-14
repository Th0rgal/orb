import { authModeState, connectionVersion, currentUser, getApiUrl } from "../api";
import type { AttachChip } from "../attach";
import { readSideThread, updateSideThread } from "../composerDrafts";
import { confirmsSend } from "../sendReconciliation";

export type RemoteSend = {
  id: ReturnType<typeof crypto.randomUUID>;
  text: string;
  staged: string;
  chips: AttachChip[];
  sourceId?: string;
  awaitingRemoval?: boolean;
};

/** Never put credentials or a shared "authenticated" placeholder in a key. */
export function remoteSendScope(mission: string): string | undefined {
  connectionVersion();
  const mode = authModeState();
  const account = currentUser()?.id;
  if (!mission || (!account && mode !== "disabled" && mode !== "single_tenant")) return;
  return "remote-sends:v1:" + JSON.stringify([getApiUrl().replace(/\/+$/, ""), mode, account ?? null, mission]);
}

// Keep the durable journal authoritative. A panel can remount between
// reserving the source and finishing its DELETE, even in one webview.
const settlements = new EventTarget();
export function observeQueueSettlement(scope: string, refresh: () => void) {
  settlements.addEventListener(scope, refresh);
  return () => settlements.removeEventListener(scope, refresh);
}
export function queueSettlementNotifier(scope?: string) {
  return scope ? () => settlements.dispatchEvent(new Event(scope)) : undefined;
}

// IndexedDB updates are atomic. The locald fallback serializes this webview's
// writes, so take a Web Lock too when other same-origin windows are possible.
async function update(scope: string, change: (rows: RemoteSend[]) => RemoteSend[] | undefined) {
  const write = () => updateSideThread<RemoteSend[]>(scope, rows => change(rows ?? []));
  return navigator.locks?.request ? navigator.locks.request(scope, write) : write();
}

export async function recoverRemoteSends(scope: string) {
  return await readSideThread<RemoteSend[]>(scope) ?? [];
}

/** Reserve before network I/O. A retry may never recreate a retired entry. */
export async function reserveRemoteSend(scope: string, row: RemoteSend, retry: boolean) {
  let existing: RemoteSend | undefined;
  await update(scope, rows => {
    existing = rows.find(item => item.id === row.id);
    if (existing) {
      if (existing.awaitingRemoval) throw new Error("The queue still owns this message.");
      if (existing.staged !== row.staged || existing.text !== row.text ||
          JSON.stringify(existing.chips) !== JSON.stringify(row.chips)) {
        throw new Error("Cannot reuse a send ID for a different message.");
      }
      return;
    }
    if (retry) return;
    existing = row;
    return [...rows, row];
  });
  return existing;
}

export async function retireRemoteSend(scope: string, id: string, evidence: string | null) {
  // null is an explicit user discard, never evidence of acceptance.
  if (evidence !== null && !confirmsSend(scope, id, evidence)) return;
  await update(scope, rows => rows.some(row => row.id === id) ? rows.filter(row => row.id !== id) : undefined);
}


/** A delivery or cancellation of the original cannot settle a released replacement. */
export async function retireQueueTransferBySource(scope: string, sourceId: string) {
  let retired = false;
  await update(scope, rows => {
    const next = rows.filter(row => !row.awaitingRemoval || row.sourceId !== sourceId);
    retired = next.length !== rows.length;
    return retired ? next : undefined;
  });
  if (retired) queueSettlementNotifier(scope)?.();
}

/** An edited queue row needs a new dispatch ID. Keep that ID stable across
 * retries and crashes. A prepared copy is never sendable until DELETE returns. */
export async function prepareQueueTransfer(scope: string, sourceId: string, text: string, chips: AttachChip[]) {
  let item: RemoteSend = { id: crypto.randomUUID(), text, staged: text, chips, sourceId, awaitingRemoval: true };
  await update(scope, rows => {
    const prior = rows.find(row => row.sourceId === sourceId);
    if (!prior) return [...rows, item];
    if (!prior.awaitingRemoval) throw new Error("This message was already removed. Retry the pending send instead.");
    if (prior.staged !== text || JSON.stringify(prior.chips) !== JSON.stringify(chips)) {
      // Only a never-released reservation may be replaced after an edit.
      return rows.map(row => row === prior ? item : row);
    }
    item = prior;
    return;
  });
  return async () => {
    const released = { ...item, awaitingRemoval: false };
    await update(scope, rows => {
      if (!rows.some(row => row.id === item.id && row.awaitingRemoval)) {
        throw new Error("The queue transfer changed before dispatch.");
      }
      return rows.map(row => row.id === item.id ? released : row);
    });
    return released;
  };
}
