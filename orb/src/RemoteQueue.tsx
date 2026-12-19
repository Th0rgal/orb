import { captureQueueRetirement, queueSettlementNotifier } from "./mission/remoteSendJournal";
import { pollWhileVisible } from "./poll";
import { log, swallow } from "./log";
import { For, Show, batch, createEffect, createMemo, createSignal, onCleanup, untrack } from "solid-js";
import { ErrorToast } from "./toast";
import { isBtwWrappedPrompt, messagePresentation, replaceMessageUserText } from "./messagePresentation";
import { messageImages } from "./messageImages";
import { api, ApiError, connectionVersion, editQueuedMessage, listQueuedMessages, type QueuedMessage } from "./api";
import { consumeMissionOpenQueue, isMissionWarmLive } from "./missionCache";
import {
  clearObservedMissionQueueRevision,
  noteObservedMissionQueueRevision,
  peekObservedMissionQueueRevision,
  stepFollowupEditCas,
  stepFollowupEnqueueOptimistic,
  stepFollowupPollReconcile,
} from "./followupQueueState";
import * as Ic from "./icons";

export interface RemoteQueueHandle {
  sendNow: (id?: string) => Promise<void>;
  replaceEdited: (id: string, sendReplaced: () => Promise<boolean>, replayAfter?: (after: { content: string; attached?: boolean }[]) => Promise<void>) => Promise<boolean>;
  /** Edit a queued message in place (same id, same position). Resolves
   * "unsupported" when this Core (or this kind of row) cannot, so the caller
   * falls back to `replaceEdited`. */
  editInPlace: (id: string, content: string) => Promise<"edited" | "failed" | "unsupported">;
  editFirst: () => void;
  hasQueued: () => boolean;
}

/** How long a sent row takes to collapse out of the queue. */

export type PendingRemoteQueueItem = { id: string; content: string; attached?: boolean };

/** Core's durable follow-up queue (`remote_message_queue`) tags rows with its enqueue origin
 *  (`"control"`, `"control_resume"`, `"user:<name>"`, `"mcp"`, `"remote-queue"`, `"host-queue:api:..."`, etc.).
 *  Exclude only legacy in-process local-host rows (`source === "api"`). */
export function isDurableRemoteQueueSource(source: string | null | undefined): boolean {
  if (!source) return true;
  return (
    source === "remote-queue" ||
    source.startsWith("host-queue:api:") ||
    source === "control" ||
    source === "control_resume" ||
    source === "mcp" ||
    source === "mcp_resume" ||
    source === "restart_recovery" ||
    source === "desktop" ||
    source === "rest" ||
    source.startsWith("user:")
  );
}

/** The server inbox remains authoritative across a stop, reconnect or restart. */
export function RemoteQueue(p: {
  mission: string;
  active?: boolean;
  terminal?: boolean;
  confirmed?: (QueuedMessage & {attached?:boolean})[];
  /** Ids already shown as sent in the transcript. Core keeps a remote follow-up in
   * its inbox until the node accepts the job, which can be long when the node is
   * full; a delivered message must not also be listed as queued. */
  delivered?: string[];
  pending?: PendingRemoteQueueItem | PendingRemoteQueueItem[];
  editing?: string;
  editDisabled?: boolean;
  onEdit?: (row: {id: string; text: string; remote: true}) => void;
  /** A replacement dispatch is distinct from the original queue identity.
   * Reserve it before DELETE. Release only removed rows for retry. */
  transferScope?: string;
  prepareImmediate?: (row: PendingRemoteQueueItem) => Promise<{
    release: () => Promise<PendingRemoteQueueItem>;
    retire: () => Promise<void>;
  }>;
  onSendImmediate?: (ordered: {id: string; content: string; attached?: boolean}[], liveInjected?: {id: string; content: string; attached?: boolean}[]) => Promise<void>;
  onPoll?: (claimed: string[] | undefined) => void;
  onRows: (ids: string[]) => void;
  onCancel: (id: string) => void;
  /** Called only when a queued message is explicitly removed (`DELETE`), not when promoted via `Send now`. */
  onRemove?: (id: string) => void;
  /** Withdraw a message shown optimistically as sent, when it was not delivered live. */
  onRetract?: (id: string) => void;
  /** Core took a Send now: injected into the running turn (`live`), or
   * promoted to start the next turn once the current one stops. */
  onSendNowAccepted?: (id: string, live: boolean) => void;
  /** A queued message's content changed in place (same id). */
  onEdited?: (id: string, content: string) => void;
  /** Another client edited this queued row. The inbox poll may still hold
   * the previous text until the next read. */
  liveEdit?: { id: string; content: string; at: number } | { id: string; content: string; at: number }[];
  ref?: (handle: RemoteQueueHandle) => void;
}) {
  let revision = 0, destroyed = false, inboxClock = 0, serverQueueRev = 1;
  let hasExplicitServerRev = false;
  const deletedIds = new Set<string>();
  /** Inbox poll clock when each transcript receipt was first seen. */
  const confirmedSeenAt = new Map<string, number>();
  const [liveEdits, setLiveEdits] = createSignal<ReadonlyMap<string, { content: string; at: number; epoch: number }>>(new Map());
  const [settledPollEpoch, setSettledPollEpoch] = createSignal(0);
  onCleanup(() => { destroyed = true; });
  const [rows, setRows] = createSignal<QueuedMessage[]>([]);
  /** Optimistic in-place edits, by id, until Core confirms or refuses them. */
  const [edits, setEdits] = createSignal<Readonly<Record<string, string>>>({});
  const pendingList = () => {
    if (!p.pending) return [];
    return Array.isArray(p.pending) ? p.pending : [p.pending];
  };
  const delivered = () => new Set(p.delivered ?? []);
  const visibleRows = () => {
    const sent = delivered();
    const known = new Map<string,QueuedMessage & {attached?:boolean}>();
    for (const row of rows()) if (!deletedIds.has(row.id) && !sent.has(row.id)) known.set(row.id, row);
    // A live edit newer than the last inbox poll wins until the next poll.
    // An older confirmed copy must not hide an edit another client already
    // wrote into the inbox.
    for (const [id, edit] of liveEdits()) {
      if (deletedIds.has(id) || sent.has(id) || edit.epoch <= settledPollEpoch()) continue;
      const current = known.get(id);
      if (current) known.set(id, { ...current, content: edit.content });
      else known.set(id, { id, mission_id: p.mission, content: edit.content, source: "remote-queue" });
    }
    // A transcript receipt (`confirmed`) bridges only the gap until Core's
    // live queue answers. Once a poll that started after the receipt was seen
    // has settled without the row, Core no longer queues it (delivered,
    // consumed or cancelled): a stale receipt never resurrects a card.
    const settled = settledPollEpoch();
    for (const row of p.confirmed ?? []) {
      if (deletedIds.has(row.id) || sent.has(row.id) || known.has(row.id)) continue;
      let seenAt = confirmedSeenAt.get(row.id);
      if (seenAt === undefined) { seenAt = inboxClock; confirmedSeenAt.set(row.id, seenAt); }
      if (settled > seenAt) continue;
      known.set(row.id, row);
    }
    return [...known.values()];
  };
  const edited = <T extends { id: string; content: string }>(row: T): T => {
    const content = edits()[row.id];
    return content == null ? row : { ...row, content };
  };
  const displayRows = () => {
    const confirmedMap = new Map<string, QueuedMessage & { attached?: boolean }>();
    for (const row of visibleRows()) confirmedMap.set(row.id, row);
    const out: (QueuedMessage & { attached?: boolean; sending?: boolean })[] = [];
    const seen = new Set<string>();
    const sent = delivered();
    for (const row of visibleRows()) {
      seen.add(row.id);
      out.push({ ...edited(row), sending: false });
    }
    for (const item of pendingList()) {
      if (deletedIds.has(item.id) || seen.has(item.id)) continue;
      const enqueueStep = stepFollowupEnqueueOptimistic({
        serverRev: serverQueueRev,
        clientMsgId: item.id,
        alreadyDelivered: sent.has(item.id),
      });
      if (!enqueueStep.admitted || !enqueueStep.optimisticLiveNext) continue;
      seen.add(item.id);
      const confirmed = confirmedMap.get(item.id);
      if (confirmed) out.push({ ...edited(confirmed), sending: false });
      else out.push({ id: item.id, content: item.content, attached: item.attached, sending: true });
    }
    return out;
  };
  const [error, setError] = createSignal("");
  let errorForId: string | undefined;
  const setQueueError = (msg: string, forId?: string) => {
    errorForId = msg ? forId : undefined;
    setError(msg);
  };
  createEffect(() => {
    const sent = delivered();
    if (errorForId && sent.has(errorForId)) setQueueError("");
  });
  const [cancelling, setCancelling] = createSignal<string>();
  const [working, setWorking] = createSignal(false);
  const [collapsed, setCollapsed] = createSignal(false);
  let refreshInbox: (() => Promise<void>) | undefined;
  const isSlotActive = createMemo(() => p.active !== false);
  createEffect(() => {
    const mission = p.mission, version = connectionVersion();
    const scopeKey = `${version}:${mission}`;
    deletedIds.clear();
    confirmedSeenAt.clear();
    inboxClock = 0;
    serverQueueRev = 1;
    hasExplicitServerRev = false;
    clearObservedMissionQueueRevision(scopeKey);
    untrack(() => { setSettledPollEpoch(0); setRows([]); setLiveEdits(new Map()); setQueueError(""); p.onPoll?.(undefined); p.onRows([]); });
    let disposed = false, loading = false;
    const applyFetchedRows = (fetched: QueuedMessage[], pollEpoch: number, started: number) => {
      const pending = fetched.filter(row => !row.inflight && !deletedIds.has(row.id) && isDurableRemoteQueueSource(row.source));
      if (disposed || started !== revision || version !== connectionVersion()) return;
      let explicitMaxRev = peekObservedMissionQueueRevision(scopeKey);
      for (const row of fetched) {
        if (typeof row.revision === "number" && Number.isFinite(row.revision) && row.revision > 0) {
          const revInt = Math.trunc(row.revision) >>> 0;
          if (explicitMaxRev === undefined || revInt > explicitMaxRev) explicitMaxRev = revInt;
        }
      }
      if (explicitMaxRev !== undefined && explicitMaxRev > 0) {
        const pollStep = stepFollowupPollReconcile({
          serverRev: serverQueueRev,
          incomingServerRev: explicitMaxRev,
        });
        if (!pollStep.admitted) return;
        serverQueueRev = pollStep.nextServerRev;
        hasExplicitServerRev = true;
        noteObservedMissionQueueRevision(scopeKey, serverQueueRev);
      }
      const sent = untrack(delivered);
      batch(() => {
        setSettledPollEpoch(pollEpoch);
        setRows(pending);
      });
      p.onRows(pending.filter(row => !sent.has(row.id)).map(row => row.id));
      if (!untrack(working)) p.onPoll?.(fetched.filter(row => row.inflight === true && row.mission_id === mission).map(row => row.id));
    };
    const refresh = async () => {
      if (loading || !mission) return;
      loading = true;
      const pollEpoch = ++inboxClock;
      const started = revision;
      try {
        const fetched = await listQueuedMessages(mission);
        applyFetchedRows(fetched, pollEpoch, started);
      } catch { /* Keep the last confirmed inbox during a network interruption. */ }
      finally { loading = false; }
    };
    refreshInbox = refresh;
    createEffect(() => {
      if (!isSlotActive()) return;
      const seeded = mission ? consumeMissionOpenQueue(mission) : undefined;
      if (seeded) {
        applyFetchedRows(seeded, ++inboxClock, revision);
      } else {
        void refresh();
      }
      let idleSyncTicks = 0;
      const stop = pollWhileVisible(
        () => {
          // When multiplex WebSocket sync is healthy & caught up for this mission and no items sit
          // in the local queue, step down from 3 s to a 15 s (every 5th tick) reconciliation poll
          // so cross-client queue additions still surface while cutting idle queue traffic by 80%.
          if (mission && isMissionWarmLive(mission) && untrack(rows).length === 0) {
            if (++idleSyncTicks < 5) return;
          }
          idleSyncTicks = 0;
          return refresh();
        },
        3000,
        "remoteQueue.refresh",
      );
      onCleanup(stop);
    });
    onCleanup(() => { disposed = true; if (refreshInbox === refresh) refreshInbox = undefined; });
  });
  // A diagnostic that merely mentions a queue code is not a receipt.
  const sourceOutcome = (error: unknown, id: string, mission: string) => {
    const plain = error instanceof Error && error.message.match(/^(404|409) (.+)$/);
    const status = error instanceof ApiError ? error.status : plain ? Number(plain[1]) : 0;
    let code = error instanceof ApiError ? error.detail : plain ? plain[2] : "";
    if (code.trimStart().startsWith("{")) {
      try {
        const receipt = JSON.parse(code);
        if ((receipt.id !== undefined && receipt.id !== id) ||
            (receipt.mission_id !== undefined && receipt.mission_id !== mission) ||
            typeof receipt.error !== "string") return;
        code = receipt.error;
      } catch { return; }
    }
    if (status === 404 && code === "message not in queue") return "gone";
    // Older Core sends the exact queue_admit phase/operation instead.
    if (status === 409 && /^(already_delivered|already_claimed(_or_delivered)?|queue_admit:[123]:5)$/.test(code)) return "consumed";
  };
  const remove = async (id: string, mission: string) => {
    const receipt = await api<{ ok?: boolean; id?: string; mission_id?: string }>(
      `/api/control/queue/${encodeURIComponent(id)}`, { method: "DELETE" });
    if (receipt?.ok !== true || (receipt.id !== undefined && receipt.id !== id) ||
        (receipt.mission_id !== undefined && receipt.mission_id !== mission)) {
      throw new Error("Queue removal was not confirmed.");
    }
  };
  const retireSource = (retire?: () => Promise<void>) =>
    retire?.().catch(swallow("remoteQueue.retireSource"));
  const cancel = async (id: string) => {
    setError("");
    const version = connectionVersion(), mission = p.mission, scope = p.transferScope;
    const stale = () => destroyed || version !== connectionVersion() || mission !== p.mission || scope !== p.transferScope;
    const snapshot = rows();
    // Optimistically remove immediately so the queue updates in < 16ms
    revision++;
    deletedIds.add(id);
    const remaining = snapshot.filter(row => row.id !== id);
    setRows(remaining);
    setCancelling(id);
    let retire: (() => Promise<void>) | undefined;
    try {
      if (scope) retire = await captureQueueRetirement(scope, id).catch(swallow("remoteQueue.capture"));
      if (stale()) return;
      await remove(id, mission);
      await retireSource(retire);
      if (stale()) return;
      p.onRows(rows().map(row => row.id));
      p.onRemove?.(id);
      p.onCancel(id);
    } catch (e) {
      const outcome = sourceOutcome(e, id, mission);
      if (outcome) {
        await retireSource(retire);
        if (!stale()) {
          p.onRows(rows().map(row => row.id));
          if (outcome === "gone") p.onRemove?.(id);
          p.onCancel(id);
        }
        return;
      }
      const msg = "Couldn't remove the queued message. Try again.";
      log.warn("remoteQueue.cancel", e instanceof Error ? e.message : String(e), { mission });
      // Roll back optimistic delete if the network request failed
      deletedIds.delete(id);
      if (!stale()) {
        revision++;
        setRows(snapshot);
        p.onRows(snapshot.map(row => row.id));
        setError(msg);
      }
    } finally {
      setCancelling(undefined);
    }
  };
  const sendNow = async (targetId?: string) => {
    if (working() || p.editing) return;
    const list = visibleRows();
    const target = targetId ? list.find(r => r.id === targetId) : list[0];
    if (!target) return;
    setWorking(true); setError("");
    const version = connectionVersion(), mission = p.mission;
    // Optimistic: the message leaves the queue and shows in the thread right away (same id, so
    // the later receipt dedupes); it returns to the queue only if Core refuses.
    const injected = { id: target.id, content: messagePresentation(target.content).text, attached: target.attached || messagePresentation(target.content).attached || undefined };
    const before = rows();
    // The optimistic injection itself can flip a completed mission to active.
    const terminal = !!p.terminal;
    const removed = new Set<string>();
    let removing = target.id;
    // Capture the original journal scope. A replacement component may
    // have read the still-blocked reservation while DELETE was in flight.
    const scope = p.transferScope;
    const notifySettled = queueSettlementNotifier(scope);
    let retire: (() => Promise<void>) | undefined;
    let transferring = false;
    const ready: PendingRemoteQueueItem[] = [];
    const stale = () => destroyed || version !== connectionVersion() || mission !== p.mission || scope !== p.transferScope;
    // One reactive batch: the row leaves the queue and the message enters the
    // transcript together, so no frame shows it in neither place.
    batch(() => {
      deletedIds.add(target.id);
      setRows(previous => previous.filter(row => row.id !== target.id));
      void p.onSendImmediate?.([], [injected]);
    });
    try {
      if (!terminal) {
        // A network error or timeout does not prove the message was not delivered:
        // it must never fall through to delete-and-resend. Only an explicit
        // `delivered: false` from Core means "no live injection, stop then send".
        // `interrupt=true`: when there is no live injection, Core stops the turn and
        // delivers THIS queued message next under its same id (`promoted`).
        if (scope) retire = await captureQueueRetirement(scope, target.id).catch(swallow("remoteQueue.capture"));
        if (stale()) return;
        const live = await api<{ id?: string; mission_id?: string; ok?: boolean; delivered?: boolean; promoted?: boolean }>(`/api/control/queue/${encodeURIComponent(target.id)}/send-now?interrupt=true`, { method: "POST" });
        if (!live || (live.id !== undefined && live.id !== target.id) || (live.mission_id !== undefined && live.mission_id !== mission) ||
            (live.ok !== undefined && live.ok !== true) ||
            (live.promoted !== undefined && typeof live.promoted !== "boolean") ||
            typeof live.delivered !== "boolean") {
          throw new Error("Send now was not confirmed. The queue will refresh.");
        }
        if (live.delivered || live.promoted) {
          await retireSource(retire);
          if (stale()) return;
          p.onSendNowAccepted?.(target.id, !!live.delivered);
          revision++;
          p.onRows(rows().map(row => row.id));
          p.onCancel(target.id);
          return;
        }
      }
      // Terminal mission (where send-now only moves the row to head without
      // waking the ended mission) or older Core without promote: delete from
      // the queue first, and send only after each delete answers 200 or
      // 404 "message not in queue", so a message is never delivered twice.
      if (stale()) return;
      p.onRetract?.(target.id);
      const ordered = [target, ...list.filter(r => r.id !== target.id)];
      const payload = ordered.map(r => {
        const presented = messagePresentation(r.content);
        return { id: r.id, content: isBtwWrappedPrompt(r.content) ? r.content : presented.text, attached: r.attached || presented.attached || undefined };
      });
      if (!p.onSendImmediate) throw new Error("Cannot dispatch a queued message here.");
      for (const row of payload) {
        if (stale()) return;
        removing = row.id;
        retire = undefined;
        const prepared = await p.prepareImmediate?.(row);
        retire = prepared?.retire;
        transferring ||= !!prepared;
        if (stale()) return;
        try {
          await remove(row.id, mission);
        } catch (err) {
          if (sourceOutcome(err, row.id, mission) !== "gone") throw err;
        }
        removed.add(row.id);
        retire = undefined;
        ready.push(prepared ? await prepared.release() : row);
        if (stale()) return;
        revision++;
        deletedIds.add(row.id);
        setRows(rows => rows.filter(item => item.id !== row.id));
        p.onRows(rows().map(item => item.id));
        p.onCancel(row.id);
      }
    } catch (e) {
      const outcome = sourceOutcome(e, removing, mission);
      if (outcome === "consumed") await retireSource(retire);
      if (!stale()) {
        if (outcome) {
          // Already claimed or delivered while Send now was in flight: the transcript owns it now.
          revision++;
          deletedIds.add(removing);
          setRows(rows => rows.filter(row => row.id !== removing));
          p.onRows(rows().map(row => row.id));
          p.onCancel(removing);
          return;
        }
        const detail = e instanceof ApiError ? e.detail : (e instanceof Error ? e.message : String(e));
        const interruptUnsupported = (e instanceof ApiError ? e.status === 409 : /\b409\b/.test(detail)) && /interrupt_not_supported/i.test(detail);
        // Refused or unconfirmed: put the queue back as it was, same id, so nothing
        // looks sent that was not. The next queue read reconciles a late delivery.
        batch(() => {
          p.onRetract?.(target.id);
          if (!removed.has(target.id)) deletedIds.delete(target.id);
          setRows(before.filter(row => !removed.has(row.id)));
          p.onRows(rows().map(item => item.id));
          setQueueError(
            interruptUnsupported
              ? "Couldn’t interrupt the current turn; your message stays queued for the next turn."
              : (e instanceof Error ? e.message : String(e)),
            target.id,
          );
        });
      }
    } finally {
      // Each confirmed removal transfers ownership independently. A later
      // failure must not strand the released prefix or repost the failed row.
      if (ready.length && !stale()) {
        try { await p.onSendImmediate!(ready); }
        catch (e) {
          if (!stale()) setQueueError(e instanceof Error ? e.message : String(e), target.id);
        }
      }
      if (transferring) notifySettled?.();
      setWorking(false);
    }
  };
  const replaceEdited: RemoteQueueHandle["replaceEdited"] = async () => {
    setError("This edit cannot be saved atomically. The queued messages have not been changed.");
    return false;
  };
  const editInPlace: RemoteQueueHandle["editInPlace"] = async (id, content) => {
    const target = visibleRows().find(r => r.id === id);
    if (!target) {
      setError("This message was already sent. Your edit was not applied.");
      return "failed";
    }
    const nextContent = replaceMessageUserText(target.content, content);
    if (!isBtwWrappedPrompt(target.content) && target.attached && !messagePresentation(target.content).attached) {
      setError("Attached context cannot be changed on a queued message. Remove it and send a new follow-up instead.");
      return "failed";
    }
    const version = connectionVersion(), mission = p.mission;
    const scopeKey = `${version}:${mission}`;
    const expectedRev = hasExplicitServerRev
      ? serverQueueRev
      : typeof target.revision === "number" && Number.isFinite(target.revision) && target.revision > 0
        ? (Math.trunc(target.revision) >>> 0)
        : peekObservedMissionQueueRevision(scopeKey);
    const casStep = stepFollowupEditCas({
      serverRev: expectedRev ?? serverQueueRev,
      expectedServerRev: expectedRev ?? serverQueueRev,
      clientMsgId: id,
      serverListed: true,
      alreadyDelivered: delivered().has(id),
    });
    if (!casStep.admitted) {
      setError("This message was already sent, so the edit was not applied.");
      return "failed";
    }
    const previous = edits()[id];
    setError("");
    setEdits(all => ({ ...all, [id]: nextContent }));
    const revert = () => setEdits(all => {
      const next = { ...all };
      if (previous == null) delete next[id]; else next[id] = previous;
      return next;
    });
    try {
      if (expectedRev !== undefined && expectedRev > 0) {
        await editQueuedMessage(id, nextContent, expectedRev);
      } else {
        await editQueuedMessage(id, nextContent);
      }
      if (destroyed || version !== connectionVersion() || mission !== p.mission) return "edited";
      batch(() => {
        revision++;
        if (expectedRev !== undefined && expectedRev > 0) {
          serverQueueRev = casStep.nextServerRev;
          hasExplicitServerRev = true;
          noteObservedMissionQueueRevision(scopeKey, serverQueueRev);
        }
        setRows(list => list.map(row => row.id === id ? { ...row, content: nextContent, ...(expectedRev !== undefined && expectedRev > 0 ? { revision: casStep.nextServerRev } : {}) } : row));
        p.onEdited?.(id, nextContent);
        setEdits(all => { const next = { ...all }; delete next[id]; return next; });
      });
      return "edited";
    } catch (e) {
      revert();
      if (!destroyed && version === connectionVersion() && mission === p.mission) {
        const isConflictOrGone = e instanceof ApiError && (e.status === 409 || e.status === 404);
        const detail = e instanceof ApiError ? e.detail : "";
        const isRevisionConflict = e instanceof ApiError && e.status === 409 && /revision|stale/i.test(detail);
        if (isRevisionConflict) void refreshInbox?.();
        setError(
          isRevisionConflict
            ? "Queue changed on another client; refreshed queue before editing."
            : isConflictOrGone
              ? "This message was already sent, so the edit was not applied."
              : `Couldn’t save the edit: ${e instanceof Error ? e.message : String(e)}`,
        );
      }
      return "failed";
    }
  };
  p.ref?.({
    sendNow,
    replaceEdited,
    editInPlace,
    editFirst: () => {
      const first = visibleRows()[0];
      if (first && p.onEdit && !p.editDisabled && !p.editing && !working()) {
        p.onEdit({ id: first.id, text: messagePresentation(edits()[first.id] ?? first.content).text, remote: true });
      }
    },
    hasQueued: () => visibleRows().length > 0,
  });
  createEffect(() => {
    const incoming = p.liveEdit ? (Array.isArray(p.liveEdit) ? p.liveEdit : [p.liveEdit]) : [];
    if (!incoming.length) return;
    setLiveEdits(previous => {
      let next = previous;
      for (const edit of incoming) {
        const seen = next.get(edit.id);
        if (seen && edit.at <= seen.at) continue;
        if (next === previous) next = new Map(previous);
        const epoch = ++inboxClock;
        (next as Map<string, { content: string; at: number; epoch: number }>).set(edit.id, { content: edit.content, at: edit.at, epoch });
      }
      return next;
    });
  });
  type Row = QueuedMessage & { attached?: boolean; sending?: boolean };
  // A row moving to the transcript leaves in the same frame its bubble lands:
  // the dock shrinks by the row exactly when the transcript grows by the
  // bubble, so a pinned transcript moves once and never bounces back.
  const rowsById = createMemo(() => new Map(displayRows().map(row => [row.id, row as Row])));
  const rowIds = createMemo(() => displayRows().map(row => row.id), [], { equals: (a, b) => a.length === b.length && a.every((id, i) => id === b[i]) });
  return <Show when={rowIds().length || error()}>
    <section class="followup-queue" classList={{collapsed:collapsed()}} aria-label="Queued messages" aria-live="polite">
      {/* The header and every row keep one geometry from send to delivery: the
          hint reserves its space and each row reserves its action area, so the
          dock height changes only when a row is added or removed. */}
      <Show when={rowIds().length}><header>
        <span class="queue-count">{p.terminal ? `${displayRows().length} Not delivered` : `${displayRows().length} Queued`}</span>
        <span class="queue-hint" classList={{"queue-hint-hidden": !(visibleRows().length > 0 && !p.editing)}} aria-hidden={!(visibleRows().length > 0 && !p.editing)}><Ic.ReturnIcon size={13}/> to Send</span>
        <div class="queue-options">
          <button type="button" class="queue-collapse" aria-label={collapsed()?"Show queued messages":"Hide queued messages"} aria-expanded={!collapsed()} onClick={()=>setCollapsed(!collapsed())}><Ic.ChevronDown size={14}/></button>
        </div>
      </header></Show>
      <Show when={!collapsed()}><ol classList={{scrollable:rowIds().length>6}}><For each={rowIds()}>{id => {
        // Keyed by id (a string), so the same <li> lives from "sending" to
        // "confirmed": its spinner fades instead of the row being rebuilt.
        let last: Row | undefined;
        const r = () => (last = rowsById().get(id) ?? last)!;
        const rawText = () => messagePresentation(edits()[r().id] ?? r().content).text;
        const text = () => messageImages(rawText()).text;
        const attached = () => r().attached || messagePresentation(r().content).attached;
        const inert = () => !!r().sending;
        return <li class="queue-row" classList={{editing:p.editing===r().id,sending:!!r().sending,failed:!!r().queue_error||!!p.terminal}}>
          <div class="queue-line" onDblClick={()=>{if(p.onEdit&&!p.editDisabled&&!inert()&&!working()&&!p.editing&&cancelling()!==r().id)p.onEdit({id:r().id,text:rawText(),remote:true});}}>
            <div class="queue-text" title={text()}><span>{text()}</span><Show when={attached()}><small class="user-context">Attached context</small></Show></div>
            <span class="queue-trailing">
              <span class="queue-sending" classList={{visible:!!r().sending}} role={r().sending ? "status" : undefined}><Show when={r().sending}><span class="sr-only">Sending…</span></Show></span>
              <Show when={p.editing===r().id} fallback={<span class="queue-row-actions" classList={{pending:inert()}}>
                <button type="button" class="queue-action-btn" aria-label={`Edit queued message: ${text()}`} disabled={p.editDisabled||inert()||working()||!!p.editing||cancelling()===r().id} onClick={()=>p.onEdit?.({id:r().id,text:rawText(),remote:true})}><Ic.PencilIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Edit</span><kbd>→</kbd></span></button>
                <button type="button" class="queue-action-btn" aria-label={`Send now: ${text()}`} disabled={inert()||working()||!!p.editing||cancelling()===r().id} onClick={()=>void sendNow(r().id)}><Ic.ArrowUpIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Send now</span><kbd>↵</kbd></span></button>
                <button type="button" class="queue-action-btn" aria-label={`Remove queued message: ${text()}`} disabled={inert()||working()||cancelling()===r().id||p.editing===r().id} onClick={()=>void cancel(r().id)}><Ic.TrashIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Delete</span></span></button>
              </span>}><span class="queue-editing">Editing</span></Show>
            </span>
          </div>
          <Show when={r().queue_error || (p.terminal && !r().sending)}><small title={r().queue_error ?? undefined}>{r().queue_error ? `Delivery paused · ${r().queue_error}` : "Not delivered · mission ended before delivery"}</small></Show>
        </li>;
      }}</For></ol></Show>
      <ErrorToast error={error()} onDismiss={() => setQueueError("")} />
    </section>
  </Show>;
}
