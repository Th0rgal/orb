import { IntervalSet, queuedUserEvents, joinSnapshot, withOptimisticUsers, coverage, join as mergeStreamBySequence, joinContext, spineRows, type ActiveBtw, type ContextUsage, type Gap } from "./transcriptLattice";
import { statusAdmission, statusVersion } from "./missionSnapshot";
import { statusSummary } from "./missionStatus";
import { canaryEnabled, type AnswerCheckpoint } from "./answerCanary";
import type { AnswerObservation } from "./answerRecovery";
import { createEffect, createRoot, createSignal, untrack } from "solid-js";
import { listQueuedMessages, type Mission } from "./api";
import * as apiModule from "./api";

function connectionVersionSafe(): number {
  return "connectionVersion" in apiModule && typeof apiModule.connectionVersion === "function"
    ? apiModule.connectionVersion()
    : 0;
}
import { historyScope } from "./resourceCache";
import { invalidateReads } from "./sharedReads";
import { isOptimisticMissionId } from "./missionHierarchy";
import { statusEventPatch } from "./missionStatus";
import { isAutomaticUserEvent } from "./messagePresentation";
import {
  MAX_WARM_MISSIONS,
  isBackgroundSyncActive,
  onBackgroundSyncActiveChange,
  selectWarmMissionIds,
} from "./backgroundSync";
import { applyStreamEvent, applyStreamEvents, buildTranscript, clearTranscriptSessions, dropTranscriptSession, dropTranscriptSessionsByPrefixIfNot, rehydrateTranscript, transcriptSessionKey, type StreamItem } from "./transcriptModel";
import * as streamModule from "./stream";
import {
  getMissionEventPage,
  heldAfterHistory,
  storedToStream,
  type StoredEvent,
  type StreamEvent,
} from "./stream";
import { cacheDelete, cachePeek, cachePut, cacheRecents, estimateCacheBytes, onCacheEvict } from "./pageCache";
import { currentLinkBudget, onLinkBudgetChange } from "./networkHealth";
import {
  DEFAULT_TRANSCRIPT_TAIL_EVENTS,
  loadPersistedTranscriptSlice,
  loadPersistedTranscriptTail,
  savePersistedTranscript,
} from "./persistentCache";
import { promoteScheduledRequests, type RequestPriority } from "./transportScheduler";

function transcriptPersistScope(): string {
  return "getJwt" in apiModule &&
    "getApiUrl" in apiModule &&
    typeof apiModule.getJwt === "function" &&
    typeof apiModule.getApiUrl === "function"
    ? historyScope()
    : `c:${connectionVersionSafe()}`;
}

export type TranscriptSnap = {
  answerObservation?: AnswerObservation;
  answerCheckpoint?: AnswerCheckpoint;
  answerIncomplete?: boolean;
  activity?: string;
  items: StreamItem[];
  stream: StreamEvent[];
  liveTail?: StreamEvent[];
  settledItems?: StreamItem[];
  settledSeq?: number;
  openTailEvents?: StreamEvent[];
  /** Set when warm-tier compaction stripped raw tool/thinking events from `stream`;
   * frame-0 renders `settledItems` immediately while `fetchTranscript` backfills the full tail. */
  activityCompacted?: boolean;
  estimatedBytes?: number;
  fromLog?: boolean;
  detailsPending?: boolean;
  spineComplete?: boolean;
  spineBefore?: number;
  queueError?: string;
  cursor?: number;
  before?: number;
  hasOlder?: boolean;
  /** Non-zero when cold-hydrated from a SQLite tail slice (`ui_cache_get_tail`),
   *  marking how many earlier cached events remain in `orb-locald` SQLite (`0..diskStartIdx-1`). */
  diskStartIdx?: number;
  /** Original server `hasOlder` flag before `diskStartIdx > 0` forced `hasOlder: true`. */
  serverHasOlder?: boolean;
  /** True when `ui_cache_get_tail` supplied `spine_raw` covering `0..diskStartIdx-1`. */
  diskSpineHydrated?: boolean;
  /** First sequence of the `ui_cache_get_tail` slice (`idx = diskStartIdx`) so `prefixSpine` is never duplicated on re-save. */
  diskTailMinSeq?: number;
  /** Authoritative `mission.updated_at` observed when this snapshot was last reconciled over the network. */
  missionUpdatedAt?: string;
  context?: ContextUsage;
  activeBtw?: ActiveBtw | null;
  stateRevision?: number;
  serverMaxSeq?: number;
  rawIntervals?: [number, number][];
  verifiedSpine?: [number, number][];
  gaps?: Gap[];
};

const key = (id: string) => {
  syncConnectionChange();
  return `c:${connectionVersionSafe()}:m:${id}:tx`;
};
const heightKey = (id: string) => `c:${connectionVersionSafe()}:m:${id}:h`;
const sessionFor = (id: string) => transcriptSessionKey(id, connectionVersionSafe());
const previewSessionFor = (id: string) => `${sessionFor(id)}:preview`;
const toStream = (evs: StoredEvent[]) => evs.map(storedToStream).filter((e): e is StreamEvent => e !== null);
const [transcriptVersion, setTranscriptVersion] = createSignal(0);
export { transcriptVersion };


export type MissionStreamViewHandlers = {
  onEvent: (ev: StreamEvent) => void;
  onBatch: (evs: StreamEvent[]) => void;
  onLagged: () => void;
  onReady: () => void;
  onDisconnected: () => void;
  onCaughtUp?: (cursor: number | null, replayed: number) => void;
};

export type WarmMissionSettingsPatch = Partial<
  Pick<
    Mission,
    | "backend"
    | "agent"
    | "model_override"
    | "model_effort"
    | "fast_mode"
    | "service_tier"
    | "config_profile"
    | "session_id"
    | "updated_at"
  >
>;

export type WarmMissionPatch = WarmMissionSettingsPatch & {
  status?: string;
  status_message?: string;
  terminal_reason?: string | null;
};

export type WarmBtwTargets = {
  btwByParent: Readonly<Record<string, string | undefined>>;
  openBtwParentIds: readonly string[];
};

type WarmMissionSub = {
  scope: string;
  connVer: number;
  id: string;
  stop: () => void;
  healthy: boolean;
  caughtUp: boolean;
  unfocusedDirty?: boolean;
  cursor?: number;
  lastStatus?: string;
  lastStatusReason?: string | null;
  lastStatusSummary?: string;
  lastStatusVersion?: ReturnType<typeof statusVersion>;
  lastStatusSequence?: number;
  lastSettingsPatch?: WarmMissionSettingsPatch;
  lastSettingsAtMs?: number;
  views: Set<MissionStreamViewHandlers>;
};

const recentlyOpened = new Map<string, string>();
const liveMissionIds = new Map<string, string>();
const cachedScopes = new Set<string>();
const active = new Map<string, {
  refs: number;
  snapshot?: TranscriptSnap;
  activity: ReturnType<typeof createSignal<string>>;
}>();
const warmSubs = new Map<string, WarmMissionSub>();
const detailGaps = new Map<string, number>();
let detailGapGeneration = 0;
const dirtyMissions = new Set<string>();
let warmBtwProvider: (() => WarmBtwTargets) | undefined;
let warmReconcileListeners = new Set<() => void>();

function rememberWarmRecent(scope: string, id: string) {
  recentlyOpened.delete(scope);
  recentlyOpened.set(scope, id);
  while (recentlyOpened.size > MAX_WARM_MISSIONS) {
    recentlyOpened.delete(recentlyOpened.keys().next().value!);
  }
}

export function noteLiveMissionIds(ids: readonly string[]): void {
  const ver = connectionVersionSafe();
  const prefix = `c:${ver}:`;
  const next = new Map<string, string>();
  for (const id of ids) {
    if (!id) continue;
    const scope = key(id);
    next.set(scope, id);
    if (peekReadyTranscript(id)) rememberWarmRecent(scope, id);
  }
  for (const [scope, id] of liveMissionIds) {
    if (!next.has(scope) && scope.startsWith(prefix) && peekReadyTranscript(id)) {
      rememberWarmRecent(scope, id);
    }
  }
  liveMissionIds.clear();
  for (const [scope, id] of next) liveMissionIds.set(scope, id);
  reconcileWarmSubscriptions();
}

export function registerWarmBtwTargets(
  provider: () => WarmBtwTargets,
  onReconcile?: () => void,
): () => void {
  warmBtwProvider = provider;
  if (onReconcile) warmReconcileListeners.add(onReconcile);
  return () => {
    if (warmBtwProvider === provider) warmBtwProvider = undefined;
    if (onReconcile) warmReconcileListeners.delete(onReconcile);
  };
}

export function extractMissionSettingsPatch(
  data: Record<string, unknown> | undefined,
): WarmMissionSettingsPatch {
  const d = data ?? {};
  return {
    ...(typeof d.backend === "string" ? { backend: d.backend } : {}),
    ...("agent" in d ? { agent: typeof d.agent === "string" ? d.agent : null } : {}),
    ...("model_override" in d ? { model_override: typeof d.model_override === "string" ? d.model_override : null } : {}),
    ...("model_effort" in d ? { model_effort: typeof d.model_effort === "string" ? d.model_effort : null } : {}),
    ...(typeof d.fast_mode === "boolean" ? { fast_mode: d.fast_mode } : {}),
    ...("service_tier" in d
      ? { service_tier: typeof d.service_tier === "string" ? (d.service_tier as Mission["service_tier"]) : undefined }
      : {}),
    ...("config_profile" in d ? { config_profile: typeof d.config_profile === "string" ? d.config_profile : null } : {}),
    ...("session_id" in d ? { session_id: typeof d.session_id === "string" ? d.session_id : null } : {}),
    ...(typeof d.updated_at === "string" ? { updated_at: d.updated_at } : {}),
  };
}

const PERSIST_TRANSCRIPT_DEBOUNCE_MS = 1_500;
const PERSIST_TERMINAL_SETTLE_MS = 1_000;
const persistTimers = new Map<string, ReturnType<typeof setTimeout>>();
const pendingPersistSnapshots = new Map<
  string,
  { persistScope: string; missionId: string; ver: number; snapshot: TranscriptSnap }
>();


function hasTerminalAssistantTail(snapshot: TranscriptSnap): boolean {
  if (snapshot.liveTail && snapshot.liveTail.length > 0) return false;
  const stream = snapshot.stream;
  if (!stream?.length) return false;
  for (let i = stream.length - 1; i >= 0; i--) {
    const ev = stream[i];
    if (isNonTranscriptMetaEvent(ev)) continue;
    return ev.type === "assistant_message" && ev.data?.partial !== true;
  }
  return false;
}

function missionIdFromScope(scope: string): string | null {
  const m = /^c:\d+:m:(.+):tx$/.exec(scope);
  return m ? m[1] : null;
}

function estimateStreamEventsBytes(evs: readonly StreamEvent[]): number {
  let acc = 0;
  for (const ev of evs) {
    acc += 64 + ev.type.length * 2;
    const d = ev.data;
    if (d) {
      for (const k in d) {
        const v = d[k];
        acc += k.length * 2 + (typeof v === "string" ? v.length * 2 : 24);
      }
    }
  }
  return acc;
}

function isNonTranscriptMetaEvent(ev: StreamEvent): boolean {
  if (ev.type === "mission_settings_updated") return true;
  if (ev.type === "mission_status_changed" || ev.type === "status") {
    const st = typeof ev.data?.status === "string" ? ev.data.status : "";
    return st !== "active" && st !== "running" && st !== "pending" && st !== "provisioning";
  }
  return false;
}

function buildSettledDigestSnapshot(snapshot: TranscriptSnap): TranscriptSnap {
  const cleared: TranscriptSnap = {
    ...snapshot,
    settledItems: undefined,
    settledSeq: undefined,
    openTailEvents: undefined,
  };
  const stream = snapshot.stream ?? [];
  if (!stream.length || !snapshot.items.length) return cleared;
  // Find the highest sequence of a finalized assistant reply or terminal error so settled turns
  // hydrate in O(1) on cold restart without re-running `buildTranscript` across raw tool events.
  let settledSeq = 0;
  let settledIdx = -1;
  for (let i = stream.length - 1; i >= 0; i--) {
    const ev = stream[i];
    if (
      typeof ev.sequence === "number" &&
      ((ev.type === "assistant_message" && ev.data?.partial !== true && ev.data?.success !== false) ||
        ev.type === "error")
    ) {
      settledSeq = ev.sequence;
      settledIdx = i;
      break;
    }
  }
  if (settledSeq <= 0 || settledIdx < 0) return cleared;
  let maxTrailingMetaSeq = settledSeq;
  for (let i = settledIdx + 1; i < stream.length; i++) {
    const trailing = stream[i];
    if (!isNonTranscriptMetaEvent(trailing)) return cleared;
    if (typeof trailing.sequence === "number" && trailing.sequence > maxTrailingMetaSeq) {
      maxTrailingMetaSeq = trailing.sequence;
    }
  }
  if (!snapshot.liveTail || snapshot.liveTail.length === 0) {
    return {
      ...snapshot,
      settledItems: snapshot.items,
      settledSeq: maxTrailingMetaSeq,
      openTailEvents: [],
    };
  }
  return cleared;
}

function flushPersistScope(scope: string) {
  const timer = persistTimers.get(scope);
  if (timer !== undefined) {
    clearTimeout(timer);
    persistTimers.delete(scope);
  }
  const pending = pendingPersistSnapshots.get(scope);
  if (!pending) return;
  pendingPersistSnapshots.delete(scope);
  if (pending.ver !== connectionVersionSafe()) return;
  const {
    diskStartIdx,
    serverHasOlder,
    diskTailMinSeq,
    answerObservation: _shadowOnly,
    answerIncomplete: _volatile,
    ...restSnap
  } = pending.snapshot;
  let startIdx = typeof diskStartIdx === "number" && diskStartIdx > 0 ? diskStartIdx : 0;
  let streamToSave = restSnap.stream;
  if (startIdx > 0 && Array.isArray(streamToSave)) {
    if (typeof diskTailMinSeq === "number") {
      const tailPos = streamToSave.findIndex(
        (e) => typeof e.sequence === "number" && e.sequence >= diskTailMinSeq,
      );
      if (tailPos > 0) streamToSave = streamToSave.slice(tailPos);
      else if (tailPos < 0) startIdx = 0;
    } else if (restSnap.diskSpineHydrated) {
      startIdx = 0;
    }
  }
  const persistedHasOlder = startIdx > 0 ? serverHasOlder : restSnap.hasOlder;
  const prunedLiveTail =
    restSnap.liveTail?.length && restSnap.stream?.length
      ? heldAfterHistory(restSnap.stream, restSnap.liveTail)
      : restSnap.liveTail;
  const digested = buildSettledDigestSnapshot({
    ...restSnap,
    stream: streamToSave,
    liveTail: prunedLiveTail?.length ? prunedLiveTail : undefined,
    hasOlder: persistedHasOlder,
  });
  const hasSettled = Array.isArray(digested.settledItems) && digested.settledItems.length > 0;
  void savePersistedTranscript(
    pending.persistScope,
    pending.missionId,
    {
      ...digested,
      // When tail-sliced (`startIdx > 0`), `settledItems` is cleared below on tail-slice
      // load so rebuilding from the SQLite tail window never duplicates full-history items.
      settledItems: startIdx > 0 ? undefined : digested.settledItems,
      settledSeq: startIdx > 0 ? undefined : digested.settledSeq,
      openTailEvents: startIdx > 0 ? undefined : digested.openTailEvents,
      items: hasSettled ? [] : digested.items,
    },
    startIdx > 0 ? { startIdx } : undefined,
  );
}

export function flushPendingPersistedTranscripts(): void {
  for (const scope of [...pendingPersistSnapshots.keys()]) {
    flushPersistScope(scope);
  }
}

if (typeof window !== "undefined") {
  window.addEventListener("pagehide", flushPendingPersistedTranscripts);
}
if (typeof document !== "undefined") {
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") flushPendingPersistedTranscripts();
  });
}

function schedulePersistReadySnapshot(scope: string, snapshot: TranscriptSnap) {
  if (!snapshot.fromLog || snapshot.detailsPending) return;
  const missionId = missionIdFromScope(scope);
  if (!missionId) return;
  const existing = persistTimers.get(scope);
  if (existing !== undefined) clearTimeout(existing);
  pendingPersistSnapshots.set(scope, {
    persistScope: transcriptPersistScope(),
    missionId,
    ver: connectionVersionSafe(),
    snapshot,
  });
  const delayMs = hasTerminalAssistantTail(snapshot)
    ? PERSIST_TERMINAL_SETTLE_MS
    : PERSIST_TRANSCRIPT_DEBOUNCE_MS;
  const timer = setTimeout(() => {
    flushPersistScope(scope);
  }, delayMs);
  persistTimers.set(scope, timer);
}

let transcriptWarmer: ((items: StreamItem[]) => void) | null = null;
export function registerTranscriptWarmer(fn: ((items: StreamItem[]) => void) | null): void {
  transcriptWarmer = fn;
}

const resetsHistory = new WeakSet<TranscriptSnap>();

function saveSnapshot(
  scope: string,
  snapshot: TranscriptSnap,
  persist = true,
  live = false,
) {
  const id = missionIdFromScope(scope);
  const prior = active.get(scope)?.snapshot ?? cachePeek<TranscriptSnap>(scope);
  if (id) snapshot = joinSnapshot(sessionFor(id), resetsHistory.has(snapshot) ? undefined : prior, snapshot, live);
  cachedScopes.add(scope);
  const estBytes =
    typeof snapshot.estimatedBytes === "number" && snapshot.estimatedBytes > 0
      ? snapshot.estimatedBytes
      : estimateCacheBytes(snapshot);
  const stamped: TranscriptSnap =
    snapshot.estimatedBytes === estBytes ? snapshot : { ...snapshot, estimatedBytes: estBytes };
  const entry = active.get(scope);
  if (entry) {
    if (entry.snapshot?.cursor !== stamped.cursor) entry.activity[1]("");
    entry.snapshot = stamped;
  }
  else cachePut(scope, stamped, estBytes);
  const liveId = liveMissionIds.get(scope);
  if (liveId && stamped.fromLog && !stamped.detailsPending) {
    rememberWarmRecent(scope, liveId);
  }
  if (stamped.fromLog && !stamped.detailsPending && stamped.items.length > 0) {
    transcriptWarmer?.(stamped.items);
  }
  if (persist) schedulePersistReadySnapshot(scope, stamped);
  setTranscriptVersion(v => v + 1);
  return stamped;
}

const lastNetworkFetchAt = new Map<string, number>();

export function hasFreshNetworkTranscript(id: string, maxAgeMs = 1500): boolean {
  const scope = key(id);
  if (dirtyMissions.has(scope)) return false;
  const at = lastNetworkFetchAt.get(scope);
  return at !== undefined && Date.now() - at <= maxAgeMs && Boolean(peekReadyTranscript(id));
}

const hydratingFromDisk = new Map<string, Promise<TranscriptSnap | undefined>>();

let observedConnectionVersion = untrack(connectionVersionSafe);
function cleanupStaleConnectionState(nextVer: number) {
  const prefix = `c:${nextVer}:`;
  for (const [scope, timer] of [...persistTimers]) {
    if (!scope.startsWith(prefix)) {
      clearTimeout(timer);
      persistTimers.delete(scope);
    }
  }
  for (const [scope, sub] of [...warmSubs]) {
    if (sub.connVer !== nextVer) {
      sub.stop();
      warmSubs.delete(scope);
    }
  }
  for (const col of [
    pendingPersistSnapshots,
    hydratingFromDisk,
    lastNetworkFetchAt,
    detailGaps,
    dirtyMissions,
    recentlyOpened,
    liveMissionIds,
    cachedScopes,
    prefetchPaused,
    prefetchQueue,
  ] as { keys(): Iterable<string>; delete(k: string): boolean }[]) {
    for (const scope of [...col.keys()]) {
      if (!scope.startsWith(prefix)) col.delete(scope);
    }
  }
  for (const [mid, q] of [...seededOpenQueues]) {
    if (q.connVer !== nextVer) seededOpenQueues.delete(mid);
  }
  const sessionPrefix = `c:${nextVer}:m:`;
  dropTranscriptSessionsByPrefixIfNot(sessionPrefix);
  observedConnectionVersion = nextVer;
}

function syncConnectionChange() {
  const current = untrack(connectionVersionSafe);
  if (current !== observedConnectionVersion) {
    cleanupStaleConnectionState(current);
  }
}

createRoot(() => {
  createEffect(() => {
    const current = connectionVersionSafe();
    if (current !== observedConnectionVersion) {
      cleanupStaleConnectionState(current);
    }
  });
});

export function hydrateTranscriptFromDisk(
  id: string,
): Promise<TranscriptSnap | undefined> {
  syncConnectionChange();
  const existingReady = peekReadyTranscript(id);
  if (existingReady) return Promise.resolve(existingReady);
  const scope = key(id);
  const inflightHydrate = hydratingFromDisk.get(scope);
  if (inflightHydrate) return inflightHydrate;
  const ver = connectionVersionSafe();
  const persistScope = transcriptPersistScope();
  const p = loadPersistedTranscriptTail<TranscriptSnap>(
    persistScope,
    id,
    DEFAULT_TRANSCRIPT_TAIL_EVENTS,
  )
    .then(async (sliced) => {
      const persisted = sliced?.snapshot;
      const adapter = persisted?.answerCheckpoint ? await import("./answerRecovery").catch(() => undefined) : undefined;
      if (ver !== connectionVersionSafe() || !persisted?.fromLog || persisted.detailsPending) {
        return undefined;
      }
      if (sliced) {
        const session = sessionFor(id);
        const startIdx = Math.max(0, sliced.startIdx);
        // On a tail-sliced disk read (`startIdx > 0`), `persisted.stream` omits events `0..startIdx-1`,
        // so any persisted `liveTail` receipts from earlier turns cannot be deduplicated against them
        // and would re-append stale user messages below the final assistant reply. Drop `liveTail`
        // when tail-sliced (any genuinely pending turns arrive via `/open` queue + `since_seq`), and
        // prune against the full stream when `startIdx === 0`.
        const hydratedLiveTail =
          startIdx > 0
            ? undefined
            : persisted.liveTail?.length
              ? (() => {
                  const kept = heldAfterHistory(persisted.stream ?? [], persisted.liveTail);
                  return kept.length ? kept : undefined;
                })()
              : undefined;
        const tailStream = persisted.stream ?? [];
        const firstTailConv = tailStream.find(
          (e) => e.type === "user_message" || (e.type === "assistant_message" && e.data?.success !== false),
        );
        const prefixSpine =
          startIdx > 0 && Array.isArray(sliced?.spineEvents) && sliced.spineEvents.length > 0
            ? spineAnswers(
                sliced.spineEvents as StreamEvent[],
                firstTailConv?.type === "assistant_message",
              )
            : [];
        const hydratedStream =
          prefixSpine.length > 0 ? mergeStreamBySequence(spineRows(prefixSpine), tailStream) : tailStream;
        let rebuiltItems: StreamItem[];
        const prebuiltBase =
          startIdx === 0 && Array.isArray(persisted.settledItems) && persisted.settledItems.length > 0
            ? persisted.settledItems
            : startIdx === 0 &&
                typeof persisted.settledSeq === "number" &&
                persisted.settledSeq > 0 &&
                Array.isArray(persisted.items) &&
                persisted.items.length > 0
              ? persisted.items
              : undefined;
        // Upgrade persisted ordinal keys once from the original event identities.
        if (prebuiltBase && !prebuiltBase.some(i =>
          (i.kind === "user" && i.messageId && i.key !== "user:client:" + i.messageId) ||
          (i.kind === "tool" && i.callId && i.key.startsWith("tool:seq:") && i.key !== "tool:" + i.callId) ||
          /^(user|think|text|error)-[0-9]+$/.test(i.key))) {
          const boundBase = rehydrateTranscript(prebuiltBase, session);
          const tail = [...(persisted.openTailEvents ?? []), ...(hydratedLiveTail ?? [])];
          rebuiltItems = tail.length > 0
            ? applyStreamEvents(boundBase, tail, session)
            : boundBase;
        } else {
          rebuiltItems = buildTranscript([...hydratedStream, ...(hydratedLiveTail ?? [])], session);
        }
        const origHasOlder = persisted.serverHasOlder ?? persisted.hasOlder;
        const tailMinSeq = tailStream.find((e) => typeof e.sequence === "number")?.sequence;
        const hydrated: TranscriptSnap = {
          ...persisted,
          stream: hydratedStream,
          rawIntervals: startIdx > 0 ? undefined : persisted.rawIntervals,
          liveTail: hydratedLiveTail,
          items: rebuiltItems,
          ...(startIdx > 0
            ? {
                settledItems: undefined,
                openTailEvents: undefined,
                settledSeq: undefined,
                diskStartIdx: startIdx,
                diskSpineHydrated: prefixSpine.length > 0,
                ...(tailMinSeq !== undefined ? { diskTailMinSeq: tailMinSeq } : {}),
                serverHasOlder: origHasOlder,
                hasOlder: true,
              }
            : {
                diskStartIdx: undefined,
                diskSpineHydrated: undefined,
                diskTailMinSeq: undefined,
                serverHasOlder: undefined,
              }),
        };
        if (persisted.answerCheckpoint) {
          const selected = canaryEnabled(id);
          const observation = selected ? adapter?.restoreAnswer(
            persistScope, id, persisted.answerCheckpoint, hydrated.cursor, hydratedStream,
          ) : undefined;
          hydrated.answerObservation = observation;
          hydrated.answerIncomplete = selected && (!observation || observation.action === "retry" ||
            persisted.answerCheckpoint.reanchor === true);
          if (!observation) {
            hydrated.answerCheckpoint = undefined;
            hydrated.cursor = undefined;
          }
        }
        // A network read may finish while the native disk bridge is pending.
        // Keep its telemetry and cursors while admitting any older disk rows.
        const current = peekReadyTranscript(id);
        if (current) {
          const merged = joinSnapshot(sessionFor(id), hydrated, current, false);
          saveSnapshot(scope, merged);
        } else {
          saveSnapshot(scope, hydrated, false);
          dirtyMissions.add(scope);
        }
      }
      return peekReadyTranscript(id);
    })
    .catch(() => undefined)
    .finally(() => {
      if (hydratingFromDisk.get(scope) === p) hydratingFromDisk.delete(scope);
    });
  hydratingFromDisk.set(scope, p);
  return p;
}

export function retainTranscript(id: string): () => void {
  const scope = key(id);
  rememberWarmRecent(scope, id);
  let entry = active.get(scope);
  if (entry) entry.refs++;
  else {
    entry = { refs: 1, snapshot: cachePeek<TranscriptSnap>(scope), activity: createSignal("") };
    cacheDelete(scope);
    active.set(scope, entry);
    if (!entry.snapshot) {
      void hydrateTranscriptFromDisk(id);
    }
  }
  reconcileWarmSubscriptions();
  return () => {
    const cur = active.get(scope);
    if (cur && --cur.refs === 0) {
      active.delete(scope);
      if (cur.snapshot) cachePut(scope, cur.snapshot, cur.snapshot.estimatedBytes);
      reconcileWarmSubscriptions();
    }
  };
}

export function peekTranscript(id: string): TranscriptSnap | undefined {
  return active.get(key(id))?.snapshot ?? cachePeek<TranscriptSnap>(key(id));
}

/** Full event-log snapshot, safe to paint on first open. */
export function peekReadyTranscript(id: string): TranscriptSnap | undefined {
  const snap = peekTranscript(id);
  return snap?.fromLog && !snap.detailsPending ? snap : undefined;
}

export function peekTranscriptHeight(id: string): number | undefined {
  return cachePeek<number>(heightKey(id));
}

export function putTranscript(id: string, snap: TranscriptSnap) {
  const scope = key(id);
  const joined = saveSnapshot(scope, { ...snap, fromLog: snap.fromLog !== false });
  reconcileWarmSubscriptions();
  return joined;
}

/** Cache an expanded tool in the same ranked log as /open and pagination. */
export async function loadFullToolCall(id: string, callId: string) {
  const scope = key(id);
  const full = await streamModule.fullToolCall(id, callId);
  if (scope !== key(id)) return full;
  const snap = peekReadyTranscript(id);
  if (!snap) return full;
  const stream = snap.stream.map(e => {
    if (!e.data.truncated || e.data.tool_call_id !== callId) return e;
    const field = e.type === "tool_call" ? "args" : "result";
    if (!(field in full)) return e;
    return { ...e, data: { ...e.data, [field]: full[field], truncated: false } };
  });
  if (stream.some((e,i) => e !== snap.stream[i])) {
    const items = snap.items.map(item => item.kind === "tool" && item.callId === callId ?
      { ...item, ...full, truncated: stream.some(e => e.data.tool_call_id === callId && !!e.data.truncated) } : item);
    saveSnapshot(scope, { ...snap, stream, items: rehydrateTranscript(items, sessionFor(id)),
      estimatedBytes: undefined, settledItems: undefined, settledSeq: undefined, openTailEvents: undefined });
  }
  return full;
}

export function putTranscriptItems(id: string, items: StreamItem[]) {
  const prev = peekTranscript(id);
  if (prev?.fromLog) return;
  saveSnapshot(key(id), { items, stream: [], fromLog: false });
}

// A live notification can overtake history. Only a page can certify a
// filtered range. Keep later observations visible while replay fills the gap.
function extendLiveCoverage(
  covered: number | undefined,
  sequence: number,
  coalescedStartSeq?: number,
): number | undefined {
  if (covered === undefined) return covered;
  if (sequence === covered + 1) return sequence;
  if (coalescedStartSeq !== undefined && coalescedStartSeq <= covered + 1 && sequence > covered) {
    return sequence;
  }
  return covered;
}

const coalescedTextStartSeq = new WeakMap<StreamEvent, number>();

function normalizeLiveEvent(ev: StreamEvent): StreamEvent {
  if (
    ev.type === "text_delta" &&
    ev.data?.mode === "delta" &&
    typeof ev.data.delta === "string" &&
    ev.data.content === undefined
  ) {
    return { ...ev, data: { ...ev.data, content: ev.data.delta } };
  }
  return ev;
}

function textDeltaBubbleKey(ev: StreamEvent): string {
  const codexId = typeof ev.data?.codex_item_id === "string" ? ev.data.codex_item_id : "";
  const bubbleId = typeof ev.data?.bubble_id === "string" ? ev.data.bubble_id : "";
  return `${codexId}\0${bubbleId}`;
}

function stripDeltaMode(data: Record<string, unknown>, content: string): Record<string, unknown> {
  const next: Record<string, unknown> = { ...data, content };
  delete next.mode;
  delete next.delta;
  return next;
}

function openTextBubblesOf(events: readonly StreamEvent[]): Set<string> {
  const open = new Set<string>();
  for (const ev of events) {
    if (
      (ev.type === "user_message" && ev.data?.queued !== true) ||
      (ev.type === "assistant_message" && ev.data?.partial !== true) ||
      ev.type === "error"
    ) {
      open.clear();
    } else if (ev.type === "text_delta") {
      open.add(textDeltaBubbleKey(ev));
    }
  }
  return open;
}

function coalesceConsecutiveTextDeltas(
  events: readonly StreamEvent[],
  priorOpenBubbles?: ReadonlySet<string>,
): StreamEvent[] {
  if (!events.length) return [];
  const openBubbles = new Set<string>(priorOpenBubbles);
  const out: StreamEvent[] = [];
  for (const rawEv of events) {
    const ev = normalizeLiveEvent(rawEv);
    if (ev.type !== "text_delta") {
      const last = out.at(-1);
      if (ev.type === "thinking" && ev.data?.thought_id && last?.type === "thinking" && last.data?.thought_id === ev.data.thought_id) {
        // Revisions of one thought: keep the newest.
        const start = coalescedTextStartSeq.get(last) ?? last.sequence;
        if (start !== undefined && last.sequence !== undefined && (ev.sequence === last.sequence + 1 || ev.sequence === last.sequence)) coalescedTextStartSeq.set(ev, start);
        out[out.length - 1] = ev;
        continue;
      }
      if (
        (ev.type === "user_message" && ev.data?.queued !== true) ||
        (ev.type === "assistant_message" && ev.data?.partial !== true) ||
        ev.type === "error"
      ) {
        openBubbles.clear();
      }
      out.push(ev);
      continue;
    }
    const bkey = textDeltaBubbleKey(ev);
    const piece = typeof ev.data?.content === "string" ? ev.data.content : "";
    const isDelta = ev.data?.mode === "delta";
    const prev = out.length > 0 ? out[out.length - 1] : undefined;
    if (prev && prev.type === "text_delta" && textDeltaBubbleKey(prev) === bkey) {
      const prevContent = typeof prev.data?.content === "string" ? prev.data.content : "";
      const nextContent = isDelta ? prevContent + piece : piece;
      const keepDeltaMode = isDelta && prev.data?.mode === "delta";
      const mergedData = stripDeltaMode({ ...prev.data, ...ev.data }, nextContent);
      if (keepDeltaMode) mergedData.mode = "delta";
      const mergedEv: StreamEvent = {
        ...prev,
        ...ev,
        sequence: ev.sequence ?? prev.sequence,
        eventId: ev.eventId ?? prev.eventId,
        data: mergedData,
      };
      const prevStart = coalescedTextStartSeq.get(prev) ?? prev.sequence;
      if (
        prevStart !== undefined &&
        prev.sequence !== undefined &&
        ev.sequence !== undefined &&
        (ev.sequence === prev.sequence + 1 || ev.sequence === prev.sequence)
      ) {
        coalescedTextStartSeq.set(mergedEv, prevStart);
      }
      out[out.length - 1] = mergedEv;
    } else if (isDelta) {
      const keepDeltaMode = openBubbles.has(bkey);
      const nextData = stripDeltaMode(ev.data, piece);
      if (keepDeltaMode) nextData.mode = "delta";
      const normalizedEv: StreamEvent = { ...ev, data: nextData };
      if (ev.sequence !== undefined) {
        coalescedTextStartSeq.set(normalizedEv, ev.sequence);
      }
      out.push(normalizedEv);
    } else {
      out.push(ev);
    }
    openBubbles.add(bkey);
  }
  return out;
}

export function applyLiveEventsToTranscriptCache(
  id: string,
  evs: StreamEvent[],
  precomputedItems?: StreamItem[],
): TranscriptSnap | undefined {
  if (!evs.length) return;
  const scope = key(id);
  const prev = peekTranscript(id);
  const session = sessionFor(id);
  const normalizedEvs = evs.map(normalizeLiveEvent);
  let items = precomputedItems ?? applyStreamEvents(prev?.items ?? [], normalizedEvs, session);
  let cursor = prev?.cursor;
  const sequenced: StreamEvent[] = [];
  const unsequenced: StreamEvent[] = [];
  const keepCursorUnset = prev?.activityCompacted === true && prev.cursor === undefined;
  for (const ev of normalizedEvs) {
    if (!keepCursorUnset && typeof ev.sequence === "number" && Number.isSafeInteger(ev.sequence)) {
      cursor = extendLiveCoverage(cursor, ev.sequence);
      sequenced.push(ev);
    } else {
      unsequenced.push(ev);
    }
  }
  const stream = sequenced.length
    ? coalesceConsecutiveTextDeltas(mergeStreamBySequence(prev?.stream ?? [], sequenced))
    : (prev?.stream ?? []);
  const raw = coverage(sequenced, prev?.rawIntervals);
  if (cursor != null) cursor = raw.through(cursor);
  const priorTail = prev?.liveTail ?? [];
  const rawTail = unsequenced.length
    ? coalesceConsecutiveTextDeltas([...priorTail, ...unsequenced], openTextBubblesOf(stream))
    : priorTail;
  const combinedTail =
    (sequenced.length > 0 || unsequenced.length > 0) && rawTail.length > 0 && stream.length > 0
      ? heldAfterHistory(stream, rawTail)
      : rawTail;
  const liveTail = combinedTail.length > 256 ? combinedTail.slice(-256) : combinedTail;
  const last = prev?.stream.at(-1)?.sequence ?? -1;
  if (sequenced.some((e,i) => e.sequence! <= (sequenced[i-1]?.sequence ?? last) &&
      !prev?.stream.some(old => old.sequence === e.sequence && old.type === e.type && !old.spine && !old.data.truncated && !old.data.partial))) {
    items = withOptimisticUsers(buildTranscript([...stream, ...liveTail], session), items, session);
  }
  const prevEst = prev?.estimatedBytes ?? 0;
  const deltaBytes = estimateStreamEventsBytes(normalizedEvs) * 2;
  const hadUnsequencedStatusClose = unsequenced.some(
    (ev) => ev.type === "mission_status_changed" || ev.type === "status",
  );
  return saveSnapshot(
    scope,
    {
      ...(prev ?? {}),
      rawIntervals: raw.ranges,
      serverMaxSeq: sequenced.length ? Math.max(prev?.serverMaxSeq ?? 0, ...sequenced.map(e => e.sequence!)) : prev?.serverMaxSeq,
      context: normalizedEvs.reduce((metric, e) => joinContext(metric, e.data.context as ContextUsage), prev?.context),
      items,
      stream,
      liveTail: liveTail.length ? liveTail : undefined,
      settledItems: undefined,
      settledSeq: undefined,
      openTailEvents: undefined,
      ...(hadUnsequencedStatusClose ? { missionUpdatedAt: undefined } : {}),
      ...(cursor !== undefined ? { cursor } : {}),
      ...(prevEst > 0 ? { estimatedBytes: prevEst + deltaBytes } : {}),
      fromLog: prev?.fromLog === true,
    },
    true,
    true,
  );
}

export function latestTranscriptWatermarkMs(snap: TranscriptSnap | undefined): number {
  if (!snap) return 0;
  let best = 0;
  if (typeof snap.missionUpdatedAt === "string" && snap.missionUpdatedAt) {
    const parsed = Date.parse(snap.missionUpdatedAt);
    if (Number.isFinite(parsed) && parsed > best) best = parsed;
  }
  const scanEvents = (evs: readonly StreamEvent[] | undefined) => {
    if (!evs?.length) return;
    for (let i = evs.length - 1; i >= 0; i--) {
      const ev = evs[i];
      if (!ev || ev.type === "mission_status_changed" || ev.type === "status") continue;
      const rawAt = ev.data?.at;
      if (typeof rawAt === "string" && rawAt) {
        const parsed = Date.parse(rawAt);
        if (Number.isFinite(parsed) && parsed > best) {
          best = parsed;
          break;
        }
      }
    }
  };
  scanEvents(snap.stream);
  scanEvents(snap.liveTail);
  for (let i = snap.items.length - 1; i >= 0; i--) {
    const it = snap.items[i];
    const rawAt = "at" in it && typeof it.at === "string" ? it.at : undefined;
    if (rawAt) {
      const parsed = Date.parse(rawAt);
      if (Number.isFinite(parsed) && parsed > best) {
        best = parsed;
        break;
      }
    }
  }
  return best;
}

export function isTranscriptBehindMission(
  snap: TranscriptSnap | undefined,
  mission: Pick<Mission, "updated_at"> | null | undefined,
  toleranceMs = 1000,
): boolean {
  if (!snap || !mission?.updated_at) return false;
  const missionMs = Date.parse(mission.updated_at);
  if (!Number.isFinite(missionMs) || missionMs <= 0) return false;
  const snapMs = latestTranscriptWatermarkMs(snap);
  if (snapMs <= 0) return false;
  return missionMs > snapMs + toleranceMs;
}

export function pendingMissionDetailRefresh(id: string): (() => void) | undefined {
  const scope = key(id);
  const gap = detailGaps.get(scope);
  if (gap === undefined) return;
  return () => { if (detailGaps.get(scope) === gap) detailGaps.delete(scope); };
}

export function isMissionWarmLive(id: string): boolean {
  const scope = key(id);
  const sub = warmSubs.get(scope);
  return Boolean(
    peekReadyTranscript(id) &&
      sub &&
      sub.connVer === connectionVersionSafe() &&
      sub.healthy &&
      sub.caughtUp &&
      !dirtyMissions.has(scope),
  );
}

export function isMissionDirtyWhileUnfocused(id: string): boolean {
  return dirtyMissions.has(key(id));
}

export function peekWarmMissionStatus(
  id: string,
): { status: string; reason?: string | null; summary?: string } | undefined {
  const sub = warmSubs.get(key(id));
  if (!sub || sub.connVer !== connectionVersionSafe() || !sub.healthy || !sub.caughtUp || !sub.lastStatus) {
    return undefined;
  }
  return { status: sub.lastStatus, reason: sub.lastStatusReason, summary: sub.lastStatusSummary };
}

export function peekWarmMissionPatch(id: string): WarmMissionPatch | undefined {
  const sub = warmSubs.get(key(id));
  if (!sub || sub.connVer !== connectionVersionSafe() || !sub.healthy || !sub.caughtUp) return undefined;
  if (!sub.lastStatus && !sub.lastSettingsPatch) return undefined;
  return {
    ...(sub.lastSettingsPatch ?? {}),
    ...(sub.lastStatus ? { status: sub.lastStatus, terminal_reason: sub.lastStatusReason ?? null } : {}),
    ...(!sub.lastStatus && sub.lastStatusReason !== undefined ? { terminal_reason: sub.lastStatusReason } : {}),
    ...(sub.lastStatusSummary !== undefined ? { status_message: sub.lastStatusSummary } : {}),
  };
}

export function clearWarmMissionSettingsPatch(id: string): void {
  const sub = warmSubs.get(key(id));
  if (!sub || sub.connVer !== connectionVersionSafe()) return;
  sub.lastSettingsPatch = undefined;
  sub.lastSettingsAtMs = undefined;
}

export function applyWarmMissionPatch(
  mission: Mission | null | undefined,
  options?: { preserveSettings?: boolean },
): Mission | null {
  if (!mission) return null;
  const sub = warmSubs.get(key(mission.id));
  if (!sub || sub.connVer !== connectionVersionSafe() || !sub.healthy || !sub.caughtUp) return mission;
  if (!sub.lastStatus && !sub.lastSettingsPatch) return mission;

  const missionTs = Date.parse(mission.updated_at || "");
  const applyStatus =
    Boolean(sub.lastStatus) &&
    statusAdmission(mission, sub.lastStatusVersion ?? {}) === "apply";
  const applySettings =
    !options?.preserveSettings &&
    Boolean(sub.lastSettingsPatch) &&
    (Number.isNaN(missionTs) ||
      sub.lastSettingsAtMs === undefined ||
      sub.lastSettingsAtMs >= missionTs);

  if (!applyStatus && !applySettings) return mission;
  return {
    ...mission,
    ...(applySettings ? sub.lastSettingsPatch : {}),
    ...(applyStatus ? sub.lastStatusVersion : {}),
    ...(applyStatus && sub.lastStatus ? statusEventPatch(sub.lastStatus, sub.lastStatusReason, mission.remote_job, mission.execution) : {}),
    ...(applyStatus && sub.lastStatusSummary !== undefined
      ? { status_message: sub.lastStatusSummary }
      : {}),
  };
}

export function isMissionStreamCaughtUp(id: string): boolean {
  const sub = warmSubs.get(key(id));
  return Boolean(sub && sub.connVer === connectionVersionSafe() && sub.healthy && sub.caughtUp);
}

export function noteMissionPresentationHint(id: string, kind: unknown, data?: Record<string, unknown>): void {
  const scope = key(id);
  const snap = peekReadyTranscript(id);
  if (snap && data) {
    const context = joinContext(snap.context, data.context as ContextUsage);
    const max = typeof data.max_seq === "number" && Number.isSafeInteger(data.max_seq) && data.max_seq >= 0 ? data.max_seq : undefined;
    if (context !== snap.context || (max != null && max !== snap.serverMaxSeq))
      saveSnapshot(scope, { ...snap, context, serverMaxSeq: max }, false);
    if (max != null && max > (snap.cursor ?? -1)) dirtyMissions.add(scope);
    else if (max != null && max === snap.cursor && snap.stream.length && !dirtyMissions.has(scope)) return;
  }
  if (kind !== "mission_activity") active.get(scope)?.activity[1]("");
  const sub = warmSubs.get(scope);
  if (sub && sub.healthy && sub.caughtUp) return;
  dirtyMissions.add(scope);
}

export function markUnfocusedMissionsDirty(): void {
  const ver = connectionVersionSafe();
  const prefix = `c:${ver}:`;
  const scopes = new Set<string>(recentlyOpened.keys());
  for (const scope of cachedScopes) {
    if (scope.startsWith(prefix)) scopes.add(scope);
  }
  for (const scope of scopes) {
    const sub = warmSubs.get(scope);
    if (!sub || !sub.healthy || !sub.caughtUp) {
      dirtyMissions.add(scope);
    }
  }
}

function caughtUpAfterRead(snapshot: TranscriptSnap) {
  return !!snapshot.stream.length && snapshot.cursor != null && !snapshot.answerIncomplete &&
    (snapshot.serverMaxSeq == null || snapshot.cursor >= snapshot.serverMaxSeq);
}

function ensureWarmSub(id: string, initialSinceSeq?: number): WarmMissionSub {
  const scope = key(id);
  const ver = connectionVersionSafe();
  const existing = warmSubs.get(scope);
  if (existing && existing.connVer === ver) return existing;
  existing?.stop();

  const startCursor = peekReadyTranscript(id)?.cursor ?? initialSinceSeq;
  const sub: WarmMissionSub = {
    scope,
    connVer: ver,
    id,
    stop: () => {},
    healthy: false,
    caughtUp: false,
    cursor: startCursor,
    views: new Set(),
  };
  warmSubs.set(scope, sub);

  const noteSeq = (ev: StreamEvent) => {
    if (typeof ev.sequence === "number" && Number.isSafeInteger(ev.sequence)) {
      sub.cursor = extendLiveCoverage(sub.cursor, ev.sequence);
    }
  };

  const isDocumentHidden = () =>
    typeof document !== "undefined" &&
    (document.hidden === true || document.visibilityState === "hidden");

  const handleBatch = (evs: StreamEvent[]) => {
    if (!evs.length) return;
    if (sub.views.size > 0) {
      for (const ev of evs) noteSeq(ev);
      for (const v of sub.views) v.onBatch(evs);
    } else if (peekTranscript(id) && !sub.unfocusedDirty && !dirtyMissions.has(scope)) {
      // Fold already-received WS frames in-memory even when the window is unfocused
      // (Hyprland tiled blur) or hidden so `sub.caughtUp` & `isMissionWarmLive` stay
      // true and refocusing requires 0 network round-trips and 0 replayed frames.
      for (const ev of evs) noteSeq(ev);
      applyLiveEventsToTranscriptCache(id, evs);
    } else {
      sub.unfocusedDirty = true;
      sub.caughtUp = false;
      dirtyMissions.add(scope);
      // Subscribed missions do not get a separate inbox_answer_push. Keep
      // their final answer even when we skip the background activity stream.
      for (const ev of evs) {
        if (ev.type === "assistant_message" && !ev.data.partial) cacheInboxAnswer(id, ev);
      }
    }
  };

  const handleEvent = (ev: StreamEvent) => {
    if (!sub.unfocusedDirty && !dirtyMissions.has(scope)) noteSeq(ev);
    if (ev.type === "mission_settings_updated") {
      const extracted = extractMissionSettingsPatch(ev.data);
      const parsedUpdated = Date.parse(extracted.updated_at || "");
      const parsedAt = typeof ev.data?.at === "string" ? Date.parse(ev.data.at) : Number.NaN;
      sub.lastSettingsAtMs = !Number.isNaN(parsedUpdated)
        ? parsedUpdated
        : !Number.isNaN(parsedAt)
          ? parsedAt
          : Date.now();
      sub.lastSettingsPatch = {
        ...(sub.lastSettingsPatch ?? {}),
        ...extracted,
      };
      if (sub.views.size > 0) {
        for (const v of sub.views) v.onEvent(ev);
      }
      return;
    }
    if (ev.type === "mission_status_changed" || ev.type === "status") {
      if (ev.type === "mission_status_changed" && typeof ev.data?.status === "string") {
        const version = statusVersion(ev.data);
        if (ev.sequence !== undefined && sub.lastStatusSequence !== undefined &&
            ev.sequence <= sub.lastStatusSequence) return;
        const admission = statusAdmission(sub.lastStatusVersion ?? {}, version);
        if (admission === "ignore") return;
        if (admission === "refresh") {
          for (const view of sub.views) view.onLagged();
          clearStatus();
          return;
        }
        if (ev.sequence !== undefined) sub.lastStatusSequence = ev.sequence;
        sub.lastStatusVersion = version;
        sub.lastStatus = ev.data.status;
        sub.lastStatusReason =
          typeof ev.data?.reason === "string" ? ev.data.reason : null;
        sub.lastStatusSummary = statusSummary(ev.data);
      }
      if (sub.views.size > 0) {
        for (const v of sub.views) v.onEvent(ev);
      } else if (ev.type === "mission_status_changed" && peekTranscript(id)) {
        // Close open live bubbles and record terminal error notices in the unfocused cache
        // without advancing `snap.cursor` past skipped dirty transcript events.
        const safeEv =
          sub.unfocusedDirty || dirtyMissions.has(scope)
            ? { ...ev, sequence: undefined }
            : ev;
        applyLiveEventsToTranscriptCache(id, [safeEv]);
      }
      return;
    }
    handleBatch([ev]);
  };

  const clearStatus = () => {
    detailGaps.set(scope, ++detailGapGeneration);
    sub.lastStatus = undefined;
    sub.lastStatusReason = undefined;
    sub.lastStatusSummary = undefined;
    sub.lastStatusVersion = undefined;
    sub.lastStatusSequence = undefined;
  };
  sub.stop = streamModule.streamMission(
    id,
    handleEvent,
    () => {
      clearStatus();
      sub.unfocusedDirty = true;
      sub.caughtUp = false;
      dirtyMissions.add(scope);
      if (sub.views.size > 0) {
        for (const v of sub.views) v.onLagged();
      } else if (!isDocumentHidden() && peekReadyTranscript(id)) {
        void refreshTranscript(id)
          .then((refreshed) => {
            if (warmSubs.get(scope) === sub && sub.healthy) {
              if (typeof refreshed.cursor === "number" && Number.isSafeInteger(refreshed.cursor)) {
                sub.cursor = sub.cursor === undefined ? refreshed.cursor : Math.max(sub.cursor, refreshed.cursor);
              }
              sub.unfocusedDirty = false;
              sub.caughtUp = caughtUpAfterRead(refreshed);
              dirtyMissions.delete(scope);
            }
          })
          .catch(() => {});
      }
    },
    () => {
      sub.healthy = true;
      for (const v of sub.views) v.onReady();
    },
    undefined,
    handleBatch,
    () => {
      sub.healthy = false;
      sub.caughtUp = false;
      clearStatus();
      sub.lastSettingsPatch = undefined;
      sub.lastSettingsAtMs = undefined;
      dirtyMissions.add(scope);
      for (const v of sub.views) v.onDisconnected();
    },
    startCursor,
    (cursor, replayed) => {
      sub.healthy = true;
      if (!sub.unfocusedDirty && !dirtyMissions.has(scope)) {
        const snap = peekReadyTranscript(id);
        sub.caughtUp = !!snap?.stream.length && snap.cursor != null && snap.cursor === cursor;
        if (sub.caughtUp && snap) {
          sub.cursor = snap.cursor;
          if (cursor != null && snap.serverMaxSeq !== cursor)
            saveSnapshot(scope, { ...snap, serverMaxSeq: cursor }, false);
        }
      }
      for (const v of sub.views) v.onCaughtUp?.(cursor, replayed);
    },
  );
  return sub;
}

export function attachMissionStream(
  id: string,
  handlers: MissionStreamViewHandlers,
  options?: { initialSinceSeq?: number; keepWarmOnDetach?: boolean },
): () => void {
  const sub = ensureWarmSub(id, options?.initialSinceSeq);
  sub.views.add(handlers);
  if (sub.healthy) {
    queueMicrotask(() => {
      if (sub.views.has(handlers) && sub.healthy) {
        handlers.onReady();
        if (sub.caughtUp) {
          handlers.onCaughtUp?.(sub.cursor ?? peekReadyTranscript(id)?.cursor ?? null, 0);
        }
      }
    });
  }
  return () => {
    sub.views.delete(handlers);
    reconcileWarmSubscriptions();
  };
}

export function warmRecentMissionIds(includeBtw = false): string[] {
  const ver = connectionVersionSafe();
  const prefix = `c:${ver}:`;
  const focusedIds: string[] = [];
  for (const [scope, entry] of active) {
    if (entry.refs > 0 && scope.startsWith(prefix)) {
      const mid = recentlyOpened.get(scope) ?? liveMissionIds.get(scope) ?? scope.slice(prefix.length + 2, -3);
      if (mid) focusedIds.push(mid);
    }
  }
  const liveIds: string[] = [];
  for (const [scope, mid] of liveMissionIds) {
    if (scope.startsWith(prefix)) {
      liveIds.push(mid);
    }
  }
  const recentIds: string[] = [];
  const seenRecent = new Set<string>();
  const storedRecents = cacheRecents();
  for (let i = storedRecents.length - 1; i >= 0; i--) {
    const entry = storedRecents[i];
    if (!entry.startsWith("m:")) continue;
    const mid = entry.slice(2);
    if (mid && !seenRecent.has(mid) && peekReadyTranscript(mid)) {
      seenRecent.add(mid);
      recentIds.push(mid);
    }
  }
  for (const [scope, mid] of recentlyOpened) {
    if (scope.startsWith(prefix) && peekReadyTranscript(mid)) {
      const idx = recentIds.indexOf(mid);
      if (idx >= 0) recentIds.splice(idx, 1);
      recentIds.push(mid);
    }
  }
  const bgActive =
    Boolean("isMultiplexSyncActive" in streamModule && streamModule.isMultiplexSyncActive?.()) &&
    isBackgroundSyncActive() &&
    (typeof document === "undefined" || document.visibilityState !== "hidden");
  const btwTargets = includeBtw ? warmBtwProvider?.() : undefined;
  return selectWarmMissionIds({
    backgroundActive: bgActive,
    maxWarm: MAX_WARM_MISSIONS,
    focusedIds,
    liveIds,
    recentIds,
    ...(btwTargets
      ? {
          btwByParent: btwTargets.btwByParent,
          openBtwParentIds: btwTargets.openBtwParentIds,
        }
      : {}),
  });
}

let reconcilingWarmSubs = false;
export function reconcileWarmSubscriptions(): void {
  if (reconcilingWarmSubs) return;
  reconcilingWarmSubs = true;
  try {
    for (const cb of warmReconcileListeners) cb();
    const ver = connectionVersionSafe();
    for (const [scope, sub] of [...warmSubs]) {
      if (sub.connVer !== ver) {
        sub.stop();
        warmSubs.delete(scope);
      }
    }
    const wanted = new Set(warmRecentMissionIds(true));
    for (const [scope, sub] of [...warmSubs]) {
      if (sub.views.size === 0 && !wanted.has(sub.id)) {
        if (!sub.caughtUp || liveMissionIds.has(scope)) dirtyMissions.add(scope);
        sub.stop();
        warmSubs.delete(scope);
      }
    }
    if (Boolean(streamModule.isMultiplexSyncActive?.()) && isBackgroundSyncActive()) {
      for (const mid of wanted) {
        const scope = key(mid);
        if (!warmSubs.has(scope)) {
          if (peekReadyTranscript(mid)) {
            ensureWarmSub(mid);
          } else if (liveMissionIds.has(scope)) {
            // Unopened live mission: seed a tail-ready preview entry so live
            // text_delta / assistant_message frames accumulate in RAM before
            // the user clicks the mission, while scheduling background prefetch.
            if (!peekTranscript(mid)) {
              saveSnapshot(
                scope,
                {
                  items: [],
                  stream: [],
                  fromLog: true,
                  detailsPending: true,
                  hasOlder: true,
                  spineComplete: false,
                },
                false,
              );
            }
            ensureWarmSub(mid);
            prefetchTranscript(mid);
          }
        }
      }
    }
  } finally {
    reconcilingWarmSubs = false;
  }
}

onBackgroundSyncActiveChange(() => reconcileWarmSubscriptions());
if (typeof document !== "undefined") {
  document.addEventListener("visibilitychange", () => reconcileWarmSubscriptions());
}

const seededOpenQueues = new Map<
  string,
  { connVer: number; savedAt: number; rows: import("./api").QueuedMessage[] }
>();

function seedMissionOpenQueue(
  id: string,
  rows: import("./api").QueuedMessage[] | undefined,
  startedAt: number = Date.now(),
): void {
  if (!Array.isArray(rows)) return;
  const existing = seededOpenQueues.get(id);
  if (existing && existing.connVer === connectionVersionSafe() && startedAt < existing.savedAt) {
    return;
  }
  seededOpenQueues.set(id, {
    connVer: connectionVersionSafe(),
    savedAt: startedAt,
    rows,
  });
  while (seededOpenQueues.size > 64) {
    seededOpenQueues.delete(seededOpenQueues.keys().next().value!);
  }
}

export function consumeMissionOpenQueue(id: string): import("./api").QueuedMessage[] | undefined {
  const hit = seededOpenQueues.get(id);
  if (!hit) return undefined;
  seededOpenQueues.delete(id);
  if (hit.connVer !== connectionVersionSafe() || Date.now() - hit.savedAt > 3500) {
    return undefined;
  }
  return hit.rows;
}

function cacheInboxAnswer(missionId: string, ev: StreamEvent) {
  const scope = key(missionId);
  if (active.has(scope)) return;
  const prior = peekTranscript(missionId);
  if (prior?.fromLog && !prior.detailsPending) {
    const prevCursor = prior.cursor ?? 0;
    const evSeq = typeof ev.sequence === "number" && Number.isSafeInteger(ev.sequence) ? ev.sequence : undefined;
    if (prevCursor > 0 && evSeq !== undefined && evSeq <= prevCursor) return;
    if (prevCursor > 0 && evSeq === prevCursor + 1) {
      applyLiveEventsToTranscriptCache(missionId, [ev]);
      return;
    }
    // Gapped push (`evSeq > prevCursor + 1` or unknown cursor): render the pushed answer
    // immediately via `liveTail` while keeping `prior.cursor` at the contiguous watermark
    // so reopening calls `/open?since_seq=<prevCursor>` and backfills skipped user/tool turns.
    const session = sessionFor(missionId);
    const nextItems = applyStreamEvents(prior.items, [ev], session);
    const combinedTail = [...(prior.liveTail ?? []), ev];
    const liveTail = combinedTail.length > 256 ? combinedTail.slice(-256) : combinedTail;
    saveSnapshot(
      scope,
      {
        ...prior,
        items: nextItems,
        liveTail,
        settledItems: undefined,
        settledSeq: undefined,
        openTailEvents: undefined,
      },
      false,
      false,
    );
    dirtyMissions.add(scope);
    return;
  }
  const merged = mergeStreamBySequence(prior?.stream ?? [], [ev]);
  const promptText =
    typeof ev.data?.prompt === "string" && ev.data.prompt.trim()
      ? ev.data.prompt
      : typeof ev.data?.user_prompt === "string" && ev.data.user_prompt.trim()
        ? ev.data.user_prompt
        : undefined;
  const hasPromptInStream = merged.some((e) => e.type === "user_message");
  const renderEvents =
    promptText && !hasPromptInStream
      ? [{ type: "user_message", data: { content: promptText } } as StreamEvent, ...merged]
      : merged;
  saveSnapshot(scope, {
    ...(prior ?? {}),
    items: buildTranscript(renderEvents, previewSessionFor(missionId)),
    stream: merged,
    settledItems: undefined,
    settledSeq: undefined,
    openTailEvents: undefined,
    fromLog: true,
    detailsPending: true,
    hasOlder: prior?.hasOlder ?? true,
    spineComplete: prior?.spineComplete ?? false,
    ...(prior?.cursor !== undefined ? { cursor: prior.cursor } : {}),
  }, false);
  if (!ev.data?.partial && isBackgroundSyncActive() && Boolean(streamModule.isMultiplexSyncActive?.())) {
    prefetchTranscript(missionId);
  }
}

if ("onInboxAnswerPush" in streamModule && typeof streamModule.onInboxAnswerPush === "function") {
  streamModule.onInboxAnswerPush(cacheInboxAnswer);
}

export function putTranscriptHeight(id: string, height: number) {
  if (height > 0) cachePut(heightKey(id), Math.round(height));
}


// A completion notification can arrive ahead of the assistant receipt.
// Closing the live bubble is a display change, not proof of delivery.
export function missingReplyCursor(stream: readonly StreamEvent[]): number | undefined {
  let completedAt: number | undefined;
  for (let i = stream.length - 1; i >= 0; i--) {
    const event = stream[i];
    if (event.type === "mission_status_changed") {
      if (!["completed", "done", "awaiting_user", "waiting_user"].includes(String(event.data.status))) return;
      completedAt = event.sequence;
      continue;
    }
    if ((event.type === "assistant_message" && !event.data.partial) || event.type === "error") return;
    if (event.type === "user_message" && !event.data.queued) return;
    if (event.type === "text_delta" || event.type === "text_op") {
      return completedAt !== undefined && event.sequence !== undefined && completedAt > event.sequence + 1
        ? event.sequence : undefined;
    }
  }
}

// Retain the immutable evidence to check a fresh request, but do not
// repeatedly replay a cursor that just produced conflicting rows.
function rejectedRecovery(previous?: TranscriptSnap): TranscriptSnap {
  return {
    ...(previous ?? { stream: [], items: [] }),
    ...(previous?.answerCheckpoint ? { answerCheckpoint: { ...previous.answerCheckpoint, reanchor: true } } : {}),
    answerIncomplete: true,
  };
}

const STREAMED_THOUGHT_BACKENDS = new Set(["claudecode", "claude", "pi"]);

/** Core marks stored pieces of a thought, but rows cached before it did carry no mark. */
export function markThoughtPieces(stream: StreamEvent[], backend: unknown): StreamEvent[] {
  if (!STREAMED_THOUGHT_BACKENDS.has(String(backend ?? "").toLowerCase())) return stream;
  if (!stream.some(e => e.type === "thinking" && !e.data.thought_id && !e.data.fragment)) return stream;
  return stream.map(e => e.type === "thinking" && !e.data.thought_id && !e.data.fragment
    ? { ...e, data: { ...e.data, fragment: true } } : e);
}

/** The same for a whole cached transcript, with its rows rebuilt when anything was marked. */
export function withThoughtPieces(id: string, snap: TranscriptSnap, backend: unknown): TranscriptSnap {
  const stream = markThoughtPieces(snap.stream, backend);
  return stream === snap.stream ? snap : { ...snap, stream, settledItems: undefined, settledSeq: undefined, openTailEvents: undefined,
    items: withOptimisticUsers(buildTranscript([...stream, ...(snap.liveTail ?? [])], sessionFor(id)), snap.items, sessionFor(id)) };
}

async function fetchTranscript(
  id: string,
  opts?: {
    priority?: RequestPriority | (() => RequestPriority);
    signal?: AbortSignal;
    forceFull?: boolean;
    historyReset?: boolean;
  },
): Promise<TranscriptSnap> {
  const version=connectionVersionSafe();const check=()=>{if(opts?.signal?.aborted)throw new DOMException("Aborted","AbortError");if(version!==connectionVersionSafe())throw Error("Connection changed during transcript load.");};
  const currentPriority = (): RequestPriority | undefined =>
    typeof opts?.priority === "function" ? opts.priority() : opts?.priority;
  const requestOpts = () => {
    const prio = currentPriority();
    return prio || opts?.signal
      ? { ...(prio ? { priority: prio } : {}), ...(opts?.signal ? { signal: opts.signal } : {}) }
      : undefined;
  };
  const selected = canaryEnabled(id);
  const rawPrevious = opts?.forceFull ? undefined : (peekReadyTranscript(id) ?? (await hydrateTranscriptFromDisk(id)));
  let maxPrevSeq = 0, tailTurnUnsettled = false;
  const prevStream = rawPrevious?.stream;
  if (prevStream?.length) {
    for (const e of prevStream) if (typeof e.sequence === "number" && e.sequence > maxPrevSeq) maxPrevSeq = e.sequence;
    for (let i = prevStream.length - 1; i >= 0; i--) {
      const e = prevStream[i], t = e.type, d = e.data;
      if (t === "mission_status_changed") { tailTurnUnsettled = /^(?:active|running|pending)$/.test(String(d?.status ?? "")); break; }
      if (t === "error" || (t === "assistant_message" && !d?.canonical && !d?.partial)) break;
      if (t === "user_message" && !d?.queued) break;
      if (/^(?:tool_call|tool_result|text_delta|thinking)$/.test(t)) { tailTurnUnsettled = true; break; }
    }
  }
  const missingAfter = prevStream && missingReplyCursor(prevStream);
  // Legacy reply heuristics cannot infer coverage from a sparse projection.
  const resume = selected && rawPrevious?.answerCheckpoint && rawPrevious.cursor === rawPrevious.answerCheckpoint.through;
  const cachedPrevious = resume ? rawPrevious :
    rawPrevious?.cursor !== undefined && missingAfter !== undefined && rawPrevious.cursor > missingAfter
      ? { ...rawPrevious, cursor: missingAfter } :
    rawPrevious?.cursor !== undefined && maxPrevSeq > 0 && rawPrevious.cursor > maxPrevSeq && tailTurnUnsettled
      ? { ...rawPrevious, cursor: maxPrevSeq }
      : rawPrevious;
  const hasCursorGap = Boolean(
    cachedPrevious &&
    cachedPrevious.cursor !== undefined &&
    cachedPrevious.cursor > 1 &&
    !cachedPrevious.stream.length,
  );
  const reanchor = rawPrevious?.answerCheckpoint && (!selected || rawPrevious.answerCheckpoint.reanchor);
  const previous = reanchor || (!resume && hasCursorGap) ? undefined : cachedPrevious;
  const baselineSnap = peekTranscript(id);
  const baselineSeqs = new Set<number>();
  for (const ev of baselineSnap?.stream ?? []) {
    if (ev.sequence !== undefined) baselineSeqs.add(ev.sequence);
  }
  const mergeConcurrentLive = (
    baseStream: StreamEvent[],
    baseCursor: number | undefined,
    hadReset: boolean,
    preserveAhead = false,
  ): { stream: StreamEvent[]; cursor: number | undefined; retainedLive: StreamEvent[] } => {
    const current = peekTranscript(id);
    const hasConcurrent = Boolean(current && current !== baselineSnap);
    const hasPendingBaseline = Boolean(
      !rawPrevious &&
        !hadReset &&
        !opts?.forceFull &&
        baselineSnap?.detailsPending === true &&
        baselineSnap.stream.length > 0,
    );
    // Inbox or unopened live warm-subs can seed a view before any history is available.
    // Preserve the latest observations beyond the returned page, including corrections.
    const source = hasConcurrent
      ? current
      : (previous ?? (preserveAhead || hasPendingBaseline ? baselineSnap : undefined));
    const retainBaseline = !hadReset && (preserveAhead || hasPendingBaseline || (!opts?.forceFull &&
      (previous?.cursor === undefined || maxPrevSeq > (baseCursor ?? 0))));
    let nextStream = baseStream;
    let nextCursor = baseCursor;
    if (source && (hasConcurrent || retainBaseline)) {
      const partial = new Set(baseStream.filter(e => e.type === "assistant_message" && e.data.partial)
        .map(e => e.sequence));
      const live = source.stream.filter(e => {
        if (e.sequence === undefined) return !hadReset && !opts?.forceFull &&
          e.type === "user_message" && e.data.receipt === true;
        if (!hadReset && !opts?.forceFull && e.type === "assistant_message" &&
            !e.data.partial && partial.has(e.sequence)) return true;
        return (retainBaseline || !baselineSeqs.has(e.sequence)) && e.sequence > (baseCursor ?? 0);
      });
      if (live.length) {
        nextStream = mergeStreamBySequence(baseStream, live);
        const orderedLive = [...live].sort((a, b) => (a.sequence ?? 0) - (b.sequence ?? 0));
        for (const ev of orderedLive) {
          if (ev.sequence !== undefined && (hasPendingBaseline || !baselineSeqs.has(ev.sequence))) {
            nextCursor = extendLiveCoverage(nextCursor, ev.sequence, coalescedTextStartSeq.get(ev));
          }
        }
      }
    }
    const liveSource = hasConcurrent
      ? current?.liveTail
      : hadReset
        ? undefined
        : (previous?.liveTail ?? baselineSnap?.liveTail);
    const retainedLive = liveSource?.length ? heldAfterHistory(nextStream, liveSource) : [];
    return { stream: nextStream, cursor: nextCursor, retainedLive };
  };
  check();
  // Fast single-roundtrip path (`GET /api/control/missions/:id/open`) returning
  // `{ protocol: 1, mission, events, spine, queue, max_seq, has_more, next_cursor, page_max_seq, reset }`.
  // Falls back cleanly to `/events` + `/queue` when `getMissionOpenBundle` returns `null`.
  if (
    "getApiUrl" in apiModule &&
    typeof apiModule.getApiUrl === "function" &&
    "getMissionOpenBundle" in streamModule &&
    typeof streamModule.getMissionOpenBundle === "function"
  ) {
    const openStartedAt = Date.now();
    const openScope = transcriptPersistScope();
    const checkOpen = () => {
      check();
      if (openScope !== transcriptPersistScope()) throw new DOMException("Account changed", "AbortError");
      if (selected !== canaryEnabled(id)) throw new DOMException("Recovery cancelled", "AbortError");
    };
    const openReqOpts = requestOpts();
    const bundle = await streamModule.getMissionOpenBundle(id, {
      ...(previous?.cursor !== undefined ? { since: previous.cursor, knownRevision: previous.stateRevision } : {}),
      ...(openReqOpts ?? {}),
    });
    checkOpen();
    if (bundle?.unchanged === true && previous) {
      lastNetworkFetchAt.set(key(id), Date.now());
      return { ...previous, serverMaxSeq: bundle.max_seq ?? previous.serverMaxSeq,
        stateRevision: bundle.state_revision ?? previous.stateRevision };
    }
    const needsValidation = bundle?.recovery != null || !!bundle?.reset;
    const adapter = needsValidation ? await import("./answerRecovery").catch(() => undefined) : undefined;
    checkOpen();
    // A missing chunk cannot turn an opted-in page into an unchecked legacy merge.
    if (selected && needsValidation && !adapter) return rejectedRecovery(peekReadyTranscript(id) ?? baselineSnap);
    const canary = selected && !!adapter;
    if (bundle?.reset && previous?.cursor !== undefined && !opts?.forceFull) {
      return fetchTranscript(id, { ...opts, forceFull: true, historyReset: true });
    }
    if (bundle?.protocol === 1 && !bundle.reset && !bundle.unchanged) {
      if (bundle.mission?.id !== id) throw new Error("Unexpected mission in conversation history.");
      let historyReset = !!opts?.historyReset;
      const baseline = peekReadyTranscript(id) ?? baselineSnap;
      if (adapter && canary) {
        const verdict = adapter.checkInitialPage(openScope, id, bundle, previous, historyReset ? undefined : baseline);
        if (verdict === "reanchor") return fetchTranscript(id, { ...opts, forceFull: true });
        if (verdict === "conflict") return rejectedRecovery(baseline);
        historyReset ||= verdict === "reset";
      }
      if ("seedCachedMission" in apiModule && typeof apiModule.seedCachedMission === "function") {
        apiModule.seedCachedMission(bundle.mission, openStartedAt, !Array.isArray(bundle.mission.history));
      }
      const queuedRows = Array.isArray(bundle.queue) ? bundle.queue : [];
      seedMissionOpenQueue(id, queuedRows, openStartedAt);
      const tailEvents = markThoughtPieces(toStream(bundle.events), bundle.mission.backend);
      const gap = bundle.gap;
      const bridged = gap && Number.isSafeInteger(gap.from_seq) && Number.isSafeInteger(gap.to_seq) && Array.isArray(bundle.gap_spine) && previous?.cursor !== undefined &&
        bundle.gap_spine.every(row => (!row.mission_id || row.mission_id === id) &&
          Number.isSafeInteger(row.sequence) && row.sequence >= gap.from_seq && row.sequence <= gap.to_seq) &&
        gap.from_seq === previous.cursor + 1 && gap.to_seq >= gap.from_seq &&
        bundle.events[0]?.sequence === gap.to_seq + 1;
      let stream =
        previous?.cursor === undefined
          ? tailEvents
          : mergeStreamBySequence(markThoughtPieces(previous.stream ?? [], bundle.mission.backend), tailEvents);
      if (bridged) stream = mergeStreamBySequence(stream, spineRows(toStream(bundle.gap_spine!)));
      let cursor = previous?.cursor;
      let before = previous?.before;
      let diskStartIdx = previous?.cursor === undefined ? undefined : previous?.diskStartIdx;
      let serverHasOlder = previous?.cursor === undefined ? undefined : previous?.serverHasOlder;
      let hasOlder = diskStartIdx && diskStartIdx > 0 ? true : previous?.hasOlder;
      let spineComplete = previous?.spineComplete;
      let spineBefore = previous?.spineBefore;
      if (previous?.cursor === undefined) {
        before = bundle.next_cursor;
        hasOlder = Boolean(bundle.has_more);
        // max_seq is a server watermark, not proof this page covered it.
        cursor = bundle.page_max_seq ?? bundle.events.at(-1)?.sequence ?? 0;
        const firstTailConv = tailEvents.find(
          (e) => e.type === "user_message" || (e.type === "assistant_message" && e.data.success !== false),
        );
        if (!hasOlder) {
          spineComplete = true;
          spineBefore = undefined;
        } else {
          const priorOlderSpine =
            before !== undefined && previous?.stream?.length
              ? previous.stream.filter((e) => e.sequence !== undefined && e.sequence < before!)
              : [];
          const serverSpine = Array.isArray(bundle.spine)
            ? bundle.spine
                .map(storedToStream)
                .filter(
                  (e): e is StreamEvent =>
                    e !== null && (before === undefined || (e.sequence !== undefined && e.sequence < before)),
                )
            : [];
          if (typeof bundle.spine_has_more === "boolean") {
            spineComplete = !bundle.spine_has_more;
            spineBefore =
              bundle.spine_has_more && typeof bundle.spine_next_cursor === "number"
                ? bundle.spine_next_cursor
                : undefined;
          } else {
            spineComplete = false;
            spineBefore = serverSpine[0]?.sequence ?? before;
          }
          const combinedSpineSrc = mergeStreamBySequence(priorOlderSpine, serverSpine);
          if (combinedSpineSrc.length > 0) {
            const spine = spineAnswers(combinedSpineSrc, firstTailConv?.type === "assistant_message");
            stream = mergeStreamBySequence(spineRows(spine), stream);
          }
        }
      } else if (bridged) {
        cursor = bundle.page_max_seq ?? bundle.events.at(-1)?.sequence;
        hasOlder = true;
      } else if (!gap) {
        const through = bundle.next_cursor ?? bundle.page_max_seq;
        if (through != null && through > cursor!) cursor = through;
      }
      if (
        previous?.cursor !== undefined &&
        ((diskStartIdx && diskStartIdx > 0 && !previous.diskSpineHydrated) ||
          (((diskStartIdx && diskStartIdx > 0) || (hasOlder && spineComplete === false)) &&
            !stream.some(
              (e) =>
                e.type === "user_message" &&
                e.data?.queued !== true &&
                !isAutomaticUserEvent(String(e.data?.content ?? ""), e.data),
            )))
      ) {
        const earliestSeq = stream.find((e) => e.sequence !== undefined && e.sequence > 0)?.sequence ?? before;
        if (earliestSeq !== undefined && earliestSeq > 1) {
          const spineExtra = requestOpts() ?? {};
          const spinePage = await getMissionEventPage(id, {
            before: earliestSeq,
            view: "transcript",
            limit: 400,
            ...spineExtra,
          }).catch(() => null);
          check();
          if (spinePage) {
            spineBefore = spinePage.nextCursor;
            spineComplete = !spinePage.hasMore;
            if (spinePage.events?.length) {
              const firstConv = stream.find(
                (e) => e.type === "user_message" || (e.type === "assistant_message" && e.data?.success !== false),
              );
              const spine = spineAnswers(
                toStream(spinePage.events),
                firstConv?.type === "assistant_message",
              );
              stream = mergeStreamBySequence(spineRows(spine), stream);
            }
          }
        }
      }
      const queueEvents: StreamEvent[] = queuedRows.map((row) => ({
        type: "user_message",
        eventId: row.id,
        data: { id: row.id, content: row.content, queued: row.inflight !== true },
      }));
      const recovery = await adapter?.reconcileOpen(transcriptPersistScope, checkOpen, id, bundle, stream, previous, requestOpts);
      checkOpen();
      if (recovery?.active && !recovery.compatible) {
        return rejectedRecovery(peekReadyTranscript(id) ?? baseline);
      }
      if (recovery?.active && !historyReset) {
        const latest = peekReadyTranscript(id);
        const retained = latest ?? baseline;
        if (retained && (!recovery.compatible?.(retained.stream) ||
            (baseline && baseline !== retained && !recovery.compatible(baseline.stream)))) {
          return rejectedRecovery(retained);
        }
      }
      let answerObservation = recovery?.observation;
      let answerIncomplete = !!recovery?.incomplete;
      if (recovery?.rows && answerObservation) {
        stream = recovery.rows;
        cursor = answerObservation.through;
      }
      checkOpen();
      const mergedLive = mergeConcurrentLive(stream, cursor, historyReset, recovery?.active && !historyReset);
      stream = mergedLive.stream;
      cursor = mergedLive.cursor;
      if (answerObservation?.body && !stream.includes(answerObservation.body)) {
        answerObservation = undefined;
        answerIncomplete = !!recovery?.active;
      }
      const retainedLive = mergedLive.retainedLive;
      const openScopeKey = key(id);
      lastNetworkFetchAt.set(openScopeKey, Date.now());
      const consumed = new IntervalSet();
      const verified = new IntervalSet();
      if (bridged) verified.add(gap.from_seq, gap.to_seq);
      // The forward cursor covers condensed log entries, unlike max_seq.
      const firstRaw = previous?.cursor == null || gap ? bundle.events[0]?.sequence : previous.cursor + 1;
      const pageEnd = previous?.cursor == null || gap ? bundle.page_max_seq : bundle.next_cursor ?? bundle.page_max_seq;
      if (firstRaw != null && pageEnd != null && (!gap || bridged) && bundle.events.length)
        consumed.add(firstRaw, pageEnd);
      const openSnap: TranscriptSnap = {
        rawIntervals: consumed.ranges,
        verifiedSpine: verified.ranges,
        ...(answerObservation ? { answerObservation } : {}),
        ...(answerObservation && recovery?.checkpoint ? { answerCheckpoint: recovery.checkpoint } : {}),
        ...(answerIncomplete ? { answerIncomplete } : {}),
        ...(typeof bundle.mission?.updated_at === "string" && bundle.mission.updated_at
          ? { missionUpdatedAt: bundle.mission.updated_at }
          : {}),
        context: bundle.context,
        activeBtw: bundle.active_btw,
        stateRevision: bundle.state_revision,
        serverMaxSeq: bundle.max_seq,
        gaps: bridged ? [...(previous?.gaps ?? []), gap] : previous?.gaps,
        items: buildTranscript([...stream, ...retainedLive, ...queueEvents], sessionFor(id)),
        stream,
        ...(retainedLive.length ? { liveTail: retainedLive } : {}),
        fromLog: true,
        spineComplete,
        ...(spineBefore !== undefined ? { spineBefore } : {}),
        cursor,
        before,
        hasOlder: diskStartIdx && diskStartIdx > 0 ? true : hasOlder,
        ...(diskStartIdx && diskStartIdx > 0
          ? {
              diskStartIdx,
              diskSpineHydrated: true,
              ...(previous?.diskTailMinSeq !== undefined ? { diskTailMinSeq: previous.diskTailMinSeq } : {}),
              serverHasOlder,
            }
          : {}),
      };
      // Legacy Core pages forward without a gap spine. Resume from the
      // consumed page cursor, never treating max_seq as page coverage.
      if (!gap && previous?.cursor != null && bundle.has_more && !recovery?.active && !historyReset) {
        if (cursor == null || cursor <= previous.cursor) throw Error("Event cursor did not advance.");
        const page = await getMissionEventPage(id, { since: cursor, ...requestOpts() });
        checkOpen();
        if (page.reset) return fetchTranscript(id, { ...opts, forceFull: true, historyReset: true });
        openSnap.stream = mergeStreamBySequence(stream, toStream(page.events));
        openSnap.cursor = page.nextCursor ?? page.pageMax ?? cursor;
        consumed.add(cursor + 1, openSnap.cursor);
        openSnap.items = buildTranscript([...openSnap.stream, ...retainedLive, ...queueEvents], sessionFor(id));
        if (page.hasMore) {
          const tail = await getMissionEventPage(id, requestOpts());
          checkOpen();
          const start = tail.nextCursor;
          let fresh = toStream(tail.events);
          if (start != null && tail.pageMax != null) consumed.add(start, tail.pageMax);
          if (start != null && start > openSnap.cursor + 1) {
            const spine = await getMissionEventPage(id, { before: start, view: "transcript", ...requestOpts() });
            checkOpen();
            fresh = mergeStreamBySequence(spineRows(toStream(spine.events)), fresh);
            openSnap.gaps = [...(previous.gaps ?? []), { from_seq: openSnap.cursor + 1, to_seq: start - 1 }];
            openSnap.hasOlder = true;
            if (!spine.hasMore || (spine.nextCursor != null && spine.nextCursor <= openSnap.cursor + 1)) {
              verified.add(openSnap.cursor + 1, start - 1);
              openSnap.cursor = tail.pageMax ?? openSnap.cursor;
            }
          } else if (start != null) openSnap.cursor = tail.pageMax ?? openSnap.cursor;
          openSnap.stream = mergeStreamBySequence(openSnap.stream, fresh);
          openSnap.items = buildTranscript([...openSnap.stream, ...retainedLive, ...queueEvents], sessionFor(id));
        }
      }
      if (historyReset) resetsHistory.add(openSnap);
      return openSnap;
    }
  }
  // Start pending queue read in parallel with the event page read rather than
  // blocking the event log round-trip on /queue. Any delivery racing this read
  // wins by message identity in the reducer; held SSE fills the live boundary.
  let queueError: string | undefined;
  const initOpts = requestOpts();
  const queuedPromise = (initOpts ? listQueuedMessages(id, initOpts) : listQueuedMessages(id)).catch(error => {
    if (opts?.signal?.aborted) return [];
    queueError = `Queued messages could not refresh: ${error instanceof Error ? error.message : String(error)}`;
    return [];
  });
  let stream:StreamEvent[]=previous?.cursor===undefined?[]:[...(previous?.stream??[])];
  let retainedSpine:StreamEvent[]=previous?.cursor===undefined&&previous?.stream?.length?spineAnswers(previous.stream):[];
  let cursor=previous?.cursor, before=previous?.before;
  let diskStartIdx=previous?.diskStartIdx, serverHasOlder=previous?.serverHasOlder;
  let hasOlder=diskStartIdx&&diskStartIdx>0?true:previous?.hasOlder;
  let spineComplete=previous?.spineComplete, spineBefore=previous?.spineBefore;
  let consumed = new IntervalSet();
  let verified = new IntervalSet();
  let jumpFrom: number | undefined;
  let resets=0, forwardPages=0, jumpedForwardGap=false;
  for(;;){
   check();
   const pageExtra = requestOpts() ?? {};
   const page=await getMissionEventPage(id,cursor===undefined?{...pageExtra}:{since:cursor,...pageExtra});
   check();
   if (page.reset) {
    if (resets++) throw Error("Event history changed repeatedly during recovery.");
    consumed = new IntervalSet();
    verified = new IntervalSet();
    jumpFrom = undefined;
    stream = [];
    retainedSpine = [];
    cursor = before = diskStartIdx = spineBefore = undefined;
    hasOlder = serverHasOlder = spineComplete = undefined;
    forwardPages = 0;
    jumpedForwardGap = false;
    continue;
   }
   const start = cursor == null ? page.nextCursor ?? page.events[0]?.sequence : cursor + 1;
   const end = cursor == null ? page.pageMax : page.nextCursor;
   if (start != null && end != null) consumed.add(start, end);
   const tailEvents:StreamEvent[]=[];
   for(const row of page.events){const event=storedToStream(row);if(event)tailEvents.push(event);}
   stream = mergeStreamBySequence(stream, tailEvents);
   if(cursor===undefined){
    before=page.nextCursor;hasOlder=page.hasMore;cursor=page.pageMax??0;diskStartIdx=undefined;serverHasOlder=undefined;
    if(!hasOlder){spineComplete=true;spineBefore=undefined;}
    // When a tool-heavy turn exceeds the 200-event tail window (e.g. hundreds
    // or thousands of consecutive tool_call/tool_result events since the last
    // user_message, even if the turn's final assistant_message landed at the
    // very end of the 200-event tail) or we jumped a >400-event forward gap,
    // fetch the lightweight conversational spine (view=transcript) before
    // nextCursor so the user prompt and prior turns stay anchored above the
    // active work fold on first paint.
    const hasDeliveredUser = tailEvents.some(e => e.type === "user_message" && e.data.queued !== true);
    const hasNonCanonicalReply = tailEvents.some(e => e.type === "assistant_message" && e.data.canonical !== true);
    const hasWorkActivity = tailEvents.some(e => e.type === "tool_call" || e.type === "tool_result" || e.type === "thinking");
    if(hasOlder && before !== undefined && (jumpedForwardGap || (!hasDeliveredUser && (!hasNonCanonicalReply || hasWorkActivity)))){
     const spineExtra = requestOpts() ?? {};
     const spinePage = await getMissionEventPage(id, { before, view: "transcript", ...spineExtra }).catch(() => null);
     check();
     if(spinePage){
      if (jumpFrom != null && (!spinePage.hasMore || (spinePage.nextCursor != null && spinePage.nextCursor <= jumpFrom)))
       verified.add(jumpFrom, before - 1);
      spineBefore = spinePage.nextCursor;
      spineComplete = !spinePage.hasMore;
      if(spinePage.events?.length){
       const firstTailConv = tailEvents.find(e => e.type === "user_message" || (e.type === "assistant_message" && e.data.success !== false));
       const spine = spineAnswers(toStream(spinePage.events), firstTailConv?.type === "assistant_message");
       stream = mergeStreamBySequence(spineRows(spine), stream);
      }
     } else {
      spineComplete = false;
     }
    }
    if(retainedSpine.length && hasOlder && before !== undefined){
     const olderRetained = retainedSpine.filter(e => e.sequence !== undefined && e.sequence < before!);
     if(olderRetained.length) stream = mergeStreamBySequence(olderRetained, stream);
    }
    break;
   }
   if(page.nextCursor!==undefined){if(page.nextCursor<=cursor)throw Error('Event cursor did not advance.');cursor=page.nextCursor;}
   if(!page.hasMore)break;
   if(++forwardPages>=2){
    // More than 400 raw events streamed since our cached cursor (e.g. a long
    // offscreen tool storm). Preserve any already-cached conversational spine
    // turns, jump straight to the newest 200-event tail, and hydrate the
    // intervening conversational spine above instead of wiping scrollback.
    // Retain every loaded raw row while jumping to the newest legacy tail.
    retainedSpine = stream;
    jumpFrom=cursor+1;
    cursor=undefined;
    before=undefined;
    hasOlder=undefined;
    diskStartIdx=undefined;
    serverHasOlder=undefined;
    spineComplete=false;
    spineBefore=undefined;
    jumpedForwardGap=true;
   }
  }
  const queued = await queuedPromise;
  check();
  const queueEvents: StreamEvent[] = queued.map(row => ({ type: "user_message", eventId: row.id, data: { id: row.id, content: row.content, queued: row.inflight !== true } }));
  const mergedLive = mergeConcurrentLive(stream, cursor, resets > 0);
  stream = mergedLive.stream;
  cursor = mergedLive.cursor;
  const retainedLive = mergedLive.retainedLive;
  const fallbackScopeKey = key(id);
  // History first puts accepted user turns at their actual transcript positions.
  lastNetworkFetchAt.set(fallbackScopeKey, Date.now());
  const fallbackSnap: TranscriptSnap = {
    rawIntervals: consumed.ranges, verifiedSpine: verified.ranges,
    items: buildTranscript([...stream, ...retainedLive, ...queueEvents], sessionFor(id)),
    stream,
    ...(retainedLive.length ? { liveTail: retainedLive } : {}),
    fromLog: true,
    spineComplete,
    ...(spineBefore !== undefined ? { spineBefore } : {}),
    queueError,
    cursor,
    before,
    hasOlder: diskStartIdx && diskStartIdx > 0 ? true : hasOlder,
    ...(diskStartIdx && diskStartIdx > 0
      ? {
          diskStartIdx,
          ...(previous?.diskSpineHydrated ? { diskSpineHydrated: true } : {}),
          ...(previous?.diskTailMinSeq !== undefined ? { diskTailMinSeq: previous.diskTailMinSeq } : {}),
          serverHasOlder,
        }
      : {}),
  };
  if (resets || opts?.historyReset) resetsHistory.add(fallbackSnap);
  return fallbackSnap;
}

type JobKind='initial'|'refresh'|'older';
type TranscriptJobResult={snapshot:TranscriptSnap;fromDisk?:boolean};
const jobs=new Map<string,{tail:Promise<unknown>;abandoned?:true;pending:Map<JobKind,Promise<TranscriptSnap>>}>();
function transcriptJob(id:string,kind:JobKind,load:()=>Promise<TranscriptSnap|TranscriptJobResult>):Promise<TranscriptSnap>{
 const scope=key(id),version=connectionVersionSafe();
 let job=jobs.get(scope);if(!job){job={tail:Promise.resolve(),pending:new Map()};jobs.set(scope,job);}
 const pending=job.pending.get(kind);if(pending)return pending;
 const owner=job;
 const result=owner.tail.catch(()=>{}).then(()=>{if(version!==connectionVersionSafe())throw Error('Connection changed during transcript load.');return load();}).then(loaded=>{
  // An abandoned read must not write over what its replacement stored.
  if(owner.abandoned)throw new DOMException("Aborted","AbortError");
  if(version!==connectionVersionSafe())throw Error('Connection changed during transcript load.');
  const wrapped='snapshot' in loaded && loaded.snapshot && typeof loaded.snapshot==='object' && Array.isArray((loaded as TranscriptJobResult).snapshot.items);
  let snapshot=wrapped?(loaded as TranscriptJobResult).snapshot:(loaded as TranscriptSnap);
  const fromDisk=wrapped&&Boolean((loaded as TranscriptJobResult).fromDisk);
  if (kind === "older") {
   const prior = peekReadyTranscript(id);
   const queued = prior && queuedUserEvents(prior.items);
   if (queued?.length) snapshot = {...snapshot, items: applyStreamEvents(snapshot.items, queued, sessionFor(id))};
   // Older pages say nothing about the health of the current tail.
   return saveSnapshot(scope, snapshot);
  }
  if(fromDisk){
   snapshot=saveSnapshot(scope,snapshot,false);
   dirtyMissions.add(scope);
  }else{
   snapshot=saveSnapshot(scope,snapshot);
   dirtyMissions.delete(scope);
   const sub=warmSubs.get(scope);
   if(sub){
    sub.unfocusedDirty=false;
    if(typeof snapshot.cursor==='number')sub.cursor=sub.cursor===undefined?snapshot.cursor:Math.max(sub.cursor,snapshot.cursor);
    if(sub.healthy)sub.caughtUp=caughtUpAfterRead(snapshot);
   }
  }
  reconcileWarmSubscriptions();
  return snapshot;
 }).finally(()=>{owner.pending.delete(kind);if(!owner.pending.size&&jobs.get(scope)===owner)jobs.delete(scope);});
 owner.tail=result;owner.pending.set(kind,result);return result;
}
/** Drop a stalled read, so the next one starts its own request. */
export function abandonTranscriptRead(id:string){
 const scope=key(id);
 const job=jobs.get(scope);if(job)job.abandoned=true;
 // Identical GETs share one request, so the stalled one must also leave that map.
 invalidateReads();
 jobs.delete(scope);
 dirtyMissions.add(scope);
 cancelPrefetch(scope);
}
type PrefetchTask = {
  ctl: AbortController;
  priority: RequestPriority;
  adopted: boolean;
  fetchingNetwork?: boolean;
  countedInPrefetch: boolean;
  promise: Promise<TranscriptJobResult | null>;
};
const prefetchQueue=new Map<string,string>();
const prefetchTasks=new Map<string,PrefetchTask>();
let prefetchActive=0;
function cancelPrefetch(scope:string){
 prefetchQueue.delete(scope);
 const task=prefetchTasks.get(scope);
 if(task){
  prefetchTasks.delete(scope);
  if(task.countedInPrefetch){task.countedInPrefetch=false;prefetchActive=Math.max(0,prefetchActive-1);}
  task.ctl.abort();
 }
}
function adoptPrefetch(scope:string):Promise<TranscriptJobResult|null>|undefined{
 prefetchQueue.delete(scope);
 const task=prefetchTasks.get(scope);
 if(!task)return undefined;
 if(!task.adopted){
  task.adopted=true;
  task.priority="p1";
  if(task.countedInPrefetch){
   task.countedInPrefetch=false;
   prefetchActive=Math.max(0,prefetchActive-1);
  }
  promoteScheduledRequests(task.ctl.signal);
  pumpPrefetch();
 }
 return task.promise;
}
/** Reuse the parent open already in flight before falling back to tag discovery. */
export function activeBtwForOpen(id: string) {
  const ready = peekReadyTranscript(id);
  if (ready?.activeBtw !== undefined) return ready.activeBtw;
  const pending = jobs.get(key(id))?.pending;
  const open = pending?.get("refresh") ?? pending?.get("initial");
  return open?.then(snap => snap.activeBtw, () => undefined);
}

export function prewarmTranscript(id: string) {
  if (isOptimisticMissionId(id) || hasFreshNetworkTranscript(id)) return;
  void refreshTranscript(id, false, "p1").catch(() => {});
}

export function refreshTranscript(id:string,forceFull=false,priority?:RequestPriority):Promise<TranscriptSnap>{
 const ready = peekReadyTranscript(id);
 if (!forceFull && ready?.stream.length && !ready.answerIncomplete && ready.cursor != null &&
     ready.cursor === ready.serverMaxSeq && !isMissionDirtyWhileUnfocused(id) &&
     (isMissionWarmLive(id) || streamModule.livePresentationSocket?.()) && !pendingMissionDetailRefresh(id)) return Promise.resolve(ready);
 const scope=key(id),initial=jobs.get(scope)?.pending.get('initial');
 if(!forceFull&&initial&&!peekReadyTranscript(id))return initial;
 if(!forceFull && prefetchTasks.get(scope)?.fetchingNetwork){
  const adopted=adoptPrefetch(scope)!;
  return transcriptJob(id,"refresh",async()=> (await adopted) ?? fetchTranscript(id,{priority}));
 }
 if(!forceFull&&!peekReadyTranscript(id)&&prefetchTasks.has(scope))return loadTranscript(id);
 cancelPrefetch(scope);
 return transcriptJob(id,'refresh',()=>fetchTranscript(id,forceFull?{forceFull:true}:priority?{priority}:undefined));
}
export function loadTranscript(id:string):Promise<TranscriptSnap>{
 const cached=peekReadyTranscript(id);
 if(cached)return Promise.resolve(cached);
 const scope=key(id);
 const refresh=jobs.get(scope)?.pending.get("refresh");
 if(refresh)return refresh;
 const adopted=adoptPrefetch(scope);
 return transcriptJob(id,'initial',async()=>{
  if(adopted){
   const prefetched=await adopted;
   if(prefetched)return prefetched;
  }
  const hydrated=await hydrateTranscriptFromDisk(id);
  if(hydrated)return {snapshot:hydrated,fromDisk:true};
  return {snapshot:await fetchTranscript(id),fromDisk:false};
 });
}
// A transcript the cache cannot hold (too large), evicted under LRU pressure,
// or that could not load is not speculatively fetched again at every list
// refresh: that re-read whole event logs of large live fleets every 5 s.
const prefetchPaused=new Map<string,number>();
const PREFETCH_PAUSE_MS=10*60_000,PREFETCH_RETRY_MS=60_000;
export const MAX_LIVE_PREFETCH=8;
onCacheEvict((evictedKey)=>{
 if(evictedKey.endsWith(':tx')&&!active.has(evictedKey)){
  cachedScopes.delete(evictedKey);
  dropTranscriptSession(evictedKey.slice(0, -3));
  prefetchPaused.set(evictedKey,Date.now()+PREFETCH_PAUSE_MS);
 }
});
/** Pick at most `max` live missions ordered by most recent `updated_at` so a
 * 50-mission fleet never overflows `pageCache` (`MAX = 64`) in an infinite loop. */
export function selectLivePrefetchIds(missions: ReadonlyArray<{ id: string; status: string; updated_at?: string; created_at?: string }>, isLiveFn: (status: string) => boolean, max = MAX_LIVE_PREFETCH): string[] {
 return missions
  .filter(m => isLiveFn(m.status))
  .slice()
  .sort((a, b) => (Date.parse(b.updated_at || b.created_at || "") || 0) - (Date.parse(a.updated_at || a.created_at || "") || 0))
  .slice(0, max)
  .map(m => m.id);
}
// Keep speculative reads in the `P2` priority lane so foreground `P1` loads never queue behind them.
function needsPrefetch(scope:string,id:string){
 const ready=peekReadyTranscript(id);
 return !ready || (liveMissionIds.has(scope) && dirtyMissions.has(scope) && !active.has(scope));
}
function pumpPrefetch(){
 if(!untrack(isBackgroundSyncActive))return;
 if(typeof document!=="undefined"&&(document.hidden||document.visibilityState==="hidden"))return;
 const p2Cap=currentLinkBudget().p2Cap;
 if(p2Cap<=0)return;
 const windowUnfocused=typeof document!=="undefined"&&document.documentElement?.dataset?.windowFocused==="false";
 const maxConc=windowUnfocused?1:Math.min(2,p2Cap);
 while(prefetchActive<maxConc&&prefetchQueue.size){
  const [scope,id]=prefetchQueue.entries().next().value!;
  prefetchQueue.delete(scope);
  if(scope!==key(id)||!needsPrefetch(scope,id)||jobs.has(scope)||prefetchTasks.has(scope))continue;
  const ctl=new AbortController();
  const version=connectionVersionSafe();
  prefetchActive++;
  const task:PrefetchTask={ctl,priority:"p2",adopted:false,countedInPrefetch:true,promise:Promise.resolve(null)};
  prefetchTasks.set(scope,task);
  task.promise=(async():Promise<TranscriptJobResult|null>=>{
   const hydrated=await hydrateTranscriptFromDisk(id);
   if(ctl.signal.aborted||version!==connectionVersionSafe())return null;
   // A restored tail can supply since_seq, but cannot prove a live mission is current.
   const fromDisk=!!hydrated && !liveMissionIds.has(scope);
   task.fetchingNetwork=!fromDisk;
   const snap=fromDisk ? hydrated : await fetchTranscript(id,{
    priority:()=>task.priority,
    signal:ctl.signal,
   });
   if(ctl.signal.aborted||version!==connectionVersionSafe())return null;
   const current=peekReadyTranscript(id);
   if(!jobs.has(scope)&&(!current||hydrated===current)){
    if(fromDisk){
     dirtyMissions.add(scope);
    }else{
     const saved = saveSnapshot(scope,snap);
     const sub = warmSubs.get(scope);
     if (sub?.healthy && caughtUpAfterRead(saved)) {
       sub.caughtUp = true;
       sub.cursor = saved.cursor;
     }
     dirtyMissions.delete(scope);
    }
    reconcileWarmSubscriptions();
    if(!active.has(scope)&&cachePeek(scope)===undefined)prefetchPaused.set(scope,Date.now()+PREFETCH_PAUSE_MS);
   }
   return {snapshot:snap,fromDisk};
  })()
   .catch(err=>{
    if(!ctl.signal.aborted)prefetchPaused.set(scope,Date.now()+PREFETCH_RETRY_MS);
    if(task.adopted&&!ctl.signal.aborted)throw err;
    return null;
   })
   .finally(()=>{
    if(prefetchTasks.get(scope)===task)prefetchTasks.delete(scope);
    if(task.countedInPrefetch){task.countedInPrefetch=false;prefetchActive=Math.max(0,prefetchActive-1);}
    pumpPrefetch();
   });
 }
}
onBackgroundSyncActiveChange(()=>pumpPrefetch());
onLinkBudgetChange(()=>pumpPrefetch());
if(typeof window!=="undefined"){
 window.addEventListener("focus",()=>pumpPrefetch());
 window.addEventListener("orb:window-focus",(ev)=>{if((ev as CustomEvent).detail)pumpPrefetch();});
}
if(typeof document!=="undefined"){
 document.addEventListener("visibilitychange",()=>{if(!document.hidden&&document.visibilityState!=="hidden")pumpPrefetch();});
}
export function prefetchTranscript(id:string){
 if(isOptimisticMissionId(id))return;
 const scope=key(id);
 if(!needsPrefetch(scope,id)||jobs.has(scope)||prefetchTasks.has(scope))return;
 const until=prefetchPaused.get(scope);if(until!==undefined&&until>Date.now())return;
 prefetchQueue.set(scope,id);
 pumpPrefetch();
}
export function forgetPrefetchPauses(){
  prefetchPaused.clear();
  prefetchQueue.clear();
  for (const [, task] of prefetchTasks) task.ctl.abort();
  prefetchTasks.clear();
  prefetchActive = 0;
  for (const [, timer] of persistTimers) clearTimeout(timer);
  persistTimers.clear();
  pendingPersistSnapshots.clear();
  hydratingFromDisk.clear();
  lastNetworkFetchAt.clear();
  for (const [, sub] of warmSubs) sub.stop();
  warmSubs.clear();
  detailGaps.clear();
  dirtyMissions.clear();
  recentlyOpened.clear();
  liveMissionIds.clear();
  cachedScopes.clear();
  seededOpenQueues.clear();
  clearTranscriptSessions();
}
export function loadOlderTranscript(id:string):Promise<TranscriptSnap>{
 return transcriptJob(id,'older',async()=>{
  let previous=peekReadyTranscript(id);if(!previous)return fetchTranscript(id);
  if(previous.diskStartIdx&&previous.diskStartIdx>0){
   const sliced=await loadPersistedTranscriptSlice<StreamEvent>(
    transcriptPersistScope(),
    id,
    previous.diskStartIdx,
    DEFAULT_TRANSCRIPT_TAIL_EVENTS,
   );
   if(sliced&&sliced.events.length>0){
    const stream=mergeStreamBySequence(sliced.events,previous.stream);
    const session=sessionFor(id);
    let items=buildTranscript([...stream,...(previous.liveTail??[])],session);
    items=withOptimisticUsers(items, previous.items, session);
    const nextStart=sliced.startIdx>0?sliced.startIdx:undefined;
    const nextHasOlder=nextStart?true:Boolean(previous.serverHasOlder);
    return {
     ...previous,
     stream,
     items,
     diskStartIdx:nextStart,
     serverHasOlder:nextStart?previous.serverHasOlder:undefined,
     hasOlder:nextHasOlder,
    };
   }
   // SQLite prefix was evicted or unavailable: recover missing history from the server
   // starting at the earliest visible event's sequence (`firstVisibleSeq`)!
   const firstVisibleSeq=previous.stream.find((e):e is StreamEvent&{sequence:number}=>typeof e.sequence==='number'&&e.sequence>0)?.sequence;
   const recoveryBefore=firstVisibleSeq??previous.before;
   if(recoveryBefore===undefined||recoveryBefore<=1){
    return {...previous,diskStartIdx:undefined,serverHasOlder:undefined,hasOlder:false};
   }
   previous={
    ...previous,
    diskStartIdx:undefined,
    serverHasOlder:undefined,
    before:recoveryBefore,
    hasOlder:true,
    spineComplete:false,
   };
  }
  const gap = previous.gaps?.at(-1);
  if (gap) {
    const page = await getMissionEventPage(id, { before: gap.to_seq + 1 });
    const first = page.nextCursor ?? page.events[0]?.sequence;
    if (page.hasMore && (first == null || first > gap.to_seq)) throw Error("Gap cursor did not advance.");
    const gaps = previous.gaps!.slice(0, -1);
    if (page.hasMore && first != null && first > gap.from_seq) gaps.push({ ...gap, to_seq: first - 1 });
    const stream = mergeStreamBySequence(previous.stream, toStream(page.events));
    return { ...previous, gaps, stream, hasOlder: !!gaps.length || (previous.before ?? 0) > 1,
      items: buildTranscript([...stream, ...(previous.liveTail ?? [])], sessionFor(id)) };
  }
  if(!previous.hasOlder||previous.before===undefined)return previous;
  const page=await getMissionEventPage(id,{before:previous.before});
  if(page.hasMore&&(page.nextCursor===undefined||page.nextCursor>=previous.before))throw Error('Older event cursor did not advance.');
  const older=toStream(page.events);
  let stream=mergeStreamBySequence(older,previous.stream);
  let spineComplete = !page.hasMore ? true : previous.spineComplete;
  let spineBefore = !page.hasMore ? undefined : previous.spineBefore;
  const olderHasConv = older.some(e => (e.type === "user_message" && e.data.queued !== true) || (e.type === "assistant_message" && e.data.canonical !== true));
  if(page.hasMore && page.nextCursor !== undefined && !spineComplete && (!olderHasConv || (spineBefore !== undefined && page.nextCursor <= spineBefore))){
   const targetSpineBefore = spineBefore ?? page.nextCursor;
   const spinePage = await getMissionEventPage(id, { before: targetSpineBefore, view: "transcript" }).catch(() => null);
   if(spinePage){
    spineBefore = spinePage.nextCursor;
    spineComplete = !spinePage.hasMore;
    if(spinePage.events?.length){
     const firstConv = stream.find(e => e.type === "user_message" || (e.type === "assistant_message" && e.data.success !== false));
     const spine = spineAnswers(toStream(spinePage.events), firstConv?.type === "assistant_message");
     stream = mergeStreamBySequence(spineRows(spine), stream);
    }
   }
  }
  const session = sessionFor(id);
  const items = withOptimisticUsers(buildTranscript([...stream, ...(previous.liveTail ?? [])], session), previous.items, session);
  return {...previous,stream,items,before:page.nextCursor??previous.before,hasOlder:page.hasMore,spineComplete,spineBefore};
 });
}

/** The conversational spine has user and assistant rows but none of the tool
 * calls between them. Its narration (text written between tool calls) would
 * read as one wall of "WAIT! Look at…" paragraphs, with nothing to fold it
 * into, until older raw pages arrive. Keep each turn's last assistant row (its
 * answer, or the newest narration of the running turn); the rest comes back,
 * with its tools, when the reader pages up. */
export function spineAnswers(spine: StreamEvent[], tailAnswered = false): StreamEvent[] {
  const keep: StreamEvent[] = [];
  let answered = tailAnswered; // a later assistant row of the same turn is kept
  for (let i = spine.length - 1; i >= 0; i--) {
    const event = spine[i];
    if (event.type === "user_message") answered = false;
    else if (event.type === "assistant_message" && event.data.success !== false) {
      if (answered) continue;
      answered = true;
    }
    keep.push(event);
  }
  return keep.reverse();
}

/** Hydrate the full user/final-assistant conversational spine (`view=transcript`)
 * for Cmd+F search without paging through thousands of intermediate tool events,
 * while preserving `before`/`hasOlder` for on-demand raw-event scrollback. */
export function prepareTranscriptSearch(id: string, signal?: AbortSignal): Promise<TranscriptSnap> {
  const ready = peekReadyTranscript(id);
  if (
    ready &&
    !(ready.diskStartIdx && ready.diskStartIdx > 0) &&
    (!ready.hasOlder || ready.before === undefined || ready.spineComplete)
  ) {
    return Promise.resolve(ready);
  }
  return transcriptJob(id, "older", async () => {
    let current = peekReadyTranscript(id) ?? (await fetchTranscript(id));
    if (current.diskStartIdx && current.diskStartIdx > 0) {
      let remBefore = current.diskStartIdx;
      const localSlices: StreamEvent[][] = [];
      let reachedStart = false;
      while (remBefore > 0 && !signal?.aborted) {
        const page = await loadPersistedTranscriptSlice<StreamEvent>(
          transcriptPersistScope(),
          id,
          remBefore,
          Math.min(remBefore, 2000),
        );
        if (!page || page.events.length === 0 || page.startIdx >= remBefore) break;
        localSlices.unshift(page.events);
        remBefore = page.startIdx;
        if (remBefore === 0) reachedStart = true;
      }
      if (localSlices.length > 0 && !signal?.aborted) {
        let mergedLocal = current.stream;
        for (let s = localSlices.length - 1; s >= 0; s--) {
          mergedLocal = mergeStreamBySequence(localSlices[s], mergedLocal);
        }
        const session = sessionFor(id);
        const items = withOptimisticUsers(buildTranscript([...mergedLocal, ...(current.liveTail ?? [])], session), current.items, session);
        current = {
          ...current,
          stream: mergedLocal,
          items,
          ...(reachedStart
            ? {
                diskStartIdx: undefined,
                hasOlder: Boolean(current.serverHasOlder),
                serverHasOlder: undefined,
              }
            : (() => {
                const firstSeq = mergedLocal.find(
                  (e): e is StreamEvent & { sequence: number } => typeof e.sequence === "number" && e.sequence > 0,
                )?.sequence;
                return {
                  diskStartIdx: undefined,
                  serverHasOlder: undefined,
                  before: firstSeq ?? current.before,
                  hasOlder: (firstSeq ?? current.before ?? 0) > 1 || Boolean(current.serverHasOlder),
                  spineComplete: false,
                };
              })()),
        };
      } else if (!signal?.aborted) {
        const firstSeq = current.stream.find(
          (e): e is StreamEvent & { sequence: number } => typeof e.sequence === "number" && e.sequence > 0,
        )?.sequence;
        current = {
          ...current,
          diskStartIdx: undefined,
          serverHasOlder: undefined,
          before: firstSeq ?? current.before,
          hasOlder: (firstSeq ?? current.before ?? 0) > 1 || Boolean(current.serverHasOlder),
          spineComplete: false,
        };
      }
    }
    if (!current.hasOlder || current.before === undefined || current.spineComplete) {
      return { ...current, spineComplete: true };
    }
    let spineBefore: number | undefined = current.before;
    const olderRaw: StreamEvent[] = [];
    for (;;) {
      if (signal?.aborted || spineBefore === undefined) break;
      const page = await getMissionEventPage(id, { before: spineBefore, view: "transcript" });
      if (page.hasMore && (page.nextCursor === undefined || page.nextCursor >= spineBefore)) {
        throw Error("Older transcript spine cursor did not advance.");
      }
      const batch = toStream(page.events);
      olderRaw.unshift(...batch);
      if (!page.hasMore || page.nextCursor === undefined) {
        spineBefore = undefined;
        break;
      }
      spineBefore = page.nextCursor;
    }
    if (signal?.aborted) return current;
    const firstConv = current.stream.find(
      (e) => e.type === "user_message" || (e.type === "assistant_message" && e.data.success !== false),
    );
    const spine = spineAnswers(olderRaw, firstConv?.type === "assistant_message");
    const stream = mergeStreamBySequence(spineRows(spine), current.stream);
    const session = sessionFor(id);
    const items = withOptimisticUsers(buildTranscript([...stream, ...(current.liveTail ?? [])], session), current.items, session);
    return {
      ...current,
      stream,
      items,
      spineComplete: true,
    };
  });
}

/** A live label belongs to the retained view, never to its durable transcript. */
export function livePresentationActivity(id: string): string {
  return active.get(key(id))?.activity[0]() ?? "";
}

export function recordPresentationActivity(id: string, label: unknown, live = false) {
 if(typeof label!=="string" || !label) return;
 const scope=key(id), prior=peekTranscript(id);
 const retained=active.get(scope);
 if(retained){
  if(live)retained.activity[1](label.slice(0,160));
  return;
 }
 if((!recentlyOpened.has(scope) && !cachedScopes.has(scope)) || !prior) return;
 saveSnapshot(scope,{...prior,activity:label.slice(0,160)},true);
}

/** Merge bounded passage-context events (and optional conversational spine)
 * into the cached transcript so deep search hits (>200 events back) render and
 * scroll without paging backward 200 rows at a time. */
export function hydratePassageEvents(id: string, rawEvents: StoredEvent[]): Promise<TranscriptSnap> {
  return transcriptJob(id, "older", async () => {
    const current = peekReadyTranscript(id) ?? (await fetchTranscript(id));
    const passageStream = toStream(rawEvents);
    let spineStream: StreamEvent[] = [];
    let before = current.before;
    let hasOlder = current.hasOlder;
    if (current.hasOlder && current.before !== undefined) {
      const minPassageSeq = rawEvents.reduce((m, e) => Math.min(m, e.sequence), Infinity);
      if (minPassageSeq < current.before) {
        const spinePage = await getMissionEventPage(id, { before: current.before, view: "transcript" }).catch(() => null);
        if (spinePage) {
          if (spinePage.events.length) {
            spineStream = spineRows(spineAnswers(toStream(spinePage.events)));
          }
          before = spinePage.nextCursor;
          hasOlder = spinePage.hasMore;
        }
      }
    }
    const mergedOlder = mergeStreamBySequence(spineStream, passageStream);
    const stream = mergeStreamBySequence(mergedOlder, current.stream);
    const session = sessionFor(id);
    const items = withOptimisticUsers(buildTranscript([...stream, ...(current.liveTail ?? [])], session), current.items, session);
    return { ...current, stream, items, before, hasOlder };
  });
}
