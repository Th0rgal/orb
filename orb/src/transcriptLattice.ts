import type { TranscriptSnap } from "./missionCache";
import { applyStreamEvents, buildTranscript, type StreamItem } from "./transcriptModel";
import { heldAfterHistory, type StreamEvent } from "./stream";

export type Seq = number;
export type ContextUsage = { epoch: number; revision: number; used_tokens: number; limit_tokens: number };
export type ActiveBtw = { mission_id: string; status: string; max_seq: number; unread_count: number; updated_at: string; preview: string };
export type Gap = { from_seq: Seq; to_seq: Seq };

export class IntervalSet<T extends number = Seq> {
  readonly ranges: [T, T][] = [];
  constructor(ranges: readonly [T, T][] = []) {
    for (const [lo, hi] of ranges) this.add(lo, hi);
  }
  add(lo: T, hi: T = lo) {
    if (!Number.isSafeInteger(lo) || !Number.isSafeInteger(hi) || hi < lo) return;
    let i = this.ranges.length;
    while (i && this.ranges[i - 1][0] > hi + 1) i--;
    const end = i;
    while (i && this.ranges[i - 1][1] >= lo - 1) {
      const range = this.ranges[--i];
      if (range[0] < lo) lo = range[0];
      if (range[1] > hi) hi = range[1];
    }
    this.ranges.splice(i, end - i, [lo, hi]);
  }
  through(cursor: number) {
    return this.ranges.find(([lo, hi]) => lo <= cursor + 1 && hi >= cursor)?.[1];
  }
}

export function joinContext(a?: ContextUsage, b?: ContextUsage) {
  if (!b || !Number.isFinite(b.used_tokens) || !Number.isFinite(b.limit_tokens) || !Number.isSafeInteger(b.epoch) || !Number.isSafeInteger(b.revision) ||
      !(b.limit_tokens > 0) || !(b.used_tokens >= 0)) return a;
  return !a || b.epoch > a.epoch || (b.epoch === a.epoch && b.revision > a.revision) ? b : a;
}

export function spineRows(events: StreamEvent[]) {
  return events.map(e => ({ ...e, spine: true }));
}

function detail(e: StreamEvent) {
  return e.data.partial || e.data.inbox_preview ? 0 : e.spine ? 1 : e.data.truncated ? 2 : 3;
}

// Wire payloads are JSON values. Sort object fields recursively so neither
// insertion order nor the runtime locale can decide which replay wins.
function valueKey(value: unknown): string {
  if (Array.isArray(value)) return "[" + value.map(valueKey).join(",") + "]";
  if (value && typeof value === "object") {
    const fields = value as Record<string, unknown>;
    return "{" + Object.keys(fields).sort().map(k => JSON.stringify(k) + ":" + valueKey(fields[k])).join(",") + "}";
  }
  return JSON.stringify(value) ?? "undefined";
}

function compare(a: string, b: string) {
  return a === b ? 0 : a < b ? -1 : 1;
}

function clientId(e: StreamEvent) {
  const client = e.data.client_message_id;
  return typeof client === "string" && client.length ? client : e.data.id || e.eventId;
}

function richer(a: StreamEvent, b: StreamEvent) {
  if (a === b) return a;
  // Equal-detail duplicates can arrive from both the log and live stream.
  // Prefer the stored identity for recovery evidence, with a stable tie break.
  const pieces = (e: StreamEvent) => Number(!!e.data.fragment) + Number(e.data.from_sequence != null);
  const rank = detail(a) - detail(b) || pieces(a) - pieces(b) || Number(a.storedId != null) - Number(b.storedId != null);
  const winner = rank ? (rank > 0 ? a : b) :
    compare(valueKey(a), valueKey(b)) >= 0 ? a : b;
  if (a.type !== "user_message") return winner;
  const other = winner === a ? b : a;
  if (!["presentation", "source", "origin", "delay_seconds"].some(k => winner.data[k] == null && other.data[k] != null)) return winner;
  const data = { ...winner.data };
  for (const k of ["presentation", "source", "origin", "delay_seconds"]) {
    if (data[k] == null && other.data[k] != null) data[k] = other.data[k];
  }
  return { ...winner, data };
}

/** Immutable log rows join by sequence. Receipts without log identities
 * live separately until the delivered client ID appears in the log. */
export function join(older: StreamEvent[], newer: StreamEvent[]): StreamEvent[] {
  const rows = new Map<string, StreamEvent>();
  const delivered = new Set<unknown>();
  for (const e of [...older, ...newer]) {
    const client = e.type === "user_message" ? clientId(e) : undefined;
    const id = e.sequence != null ? "seq:" + e.sequence : e.storedId != null ? "stored:" + e.storedId :
      client ? "client:" + client : e.eventId ? "event:" + e.eventId : "value:" + valueKey(e);
    if (client && e.sequence != null && !e.data.queued) delivered.add(client);
    const key = e.type + ":" + id;
    const prev = rows.get(key);
    rows.set(key, prev ? richer(prev, e) : e);
  }
  return [...rows.values()]
    .filter(e => !(e.type === "user_message" && e.sequence == null && e.data.receipt && delivered.has(clientId(e))))
    .sort((a,b) => (a.sequence ?? Infinity) - (b.sequence ?? Infinity) ||
      compare(a.type, b.type) || compare(valueKey(a), valueKey(b)));
}

export function coverage(events: StreamEvent[], ranges?: [Seq, Seq][]) {
  const raw = new IntervalSet(ranges);
  for (const e of events) if (!e.spine && e.sequence != null) raw.add(e.sequence);
  return raw;
}

export function queuedUserEvents(items: StreamItem[]): StreamEvent[] {
  return items.flatMap(u => u.kind === "user" && u.queued && u.messageId ? [{
    type: "user_message",
    data: { id: u.messageId, content: u.text, queued: true, source: u.source,
      presentation: u.presentation, receipt: u.receipt, attached: u.attached },
  }] : []);
}

export function withOptimisticUsers(items: StreamItem[], prior: StreamItem[], session: string): StreamItem[] {
  const evs: StreamEvent[] = [];
  for (const u of prior) {
    if (u.kind === "user" && u.messageId && u.receipt === true) {
      evs.push({ type: "user_message", data: { id: u.messageId, content: u.text, at: u.at, source: u.source, presentation: u.presentation, queued: u.queued, receipt: u.receipt, attached: u.attached } });
    }
  }
  return evs.length ? applyStreamEvents(items, evs, session) : items;
}

export function joinSnapshot(session: string, prior: TranscriptSnap | undefined, incoming: TranscriptSnap, live: boolean): TranscriptSnap {
  // Live batches already joined the raw log before coalescing text revisions.
  // Never union the individual revisions back into their cumulative snapshot.
  const combined = prior && prior.stream !== incoming.stream && !live
    ? join(prior.stream, incoming.stream) : incoming.stream;
  const changed = combined.length !== incoming.stream.length || combined.some((e,i) => e !== incoming.stream[i]);
  const stream = changed ? combined : incoming.stream;
  const raw = coverage(live || prior?.stream === stream ? [] : stream, prior?.rawIntervals);
  for (const [lo, hi] of incoming.rawIntervals ?? []) raw.add(lo, hi);
  // A page may condense rows. Only its consumed range and explicitly
  // validated gap summaries can bridge two otherwise disjoint raw ranges.
  const covered = new IntervalSet(raw.ranges);
  const verified = new IntervalSet(prior?.verifiedSpine);
  for (const [lo, hi] of incoming.verifiedSpine ?? []) verified.add(lo, hi);
  for (const [lo, hi] of verified.ranges) covered.add(lo, hi);
  // A cold page starts a new tail window, independent of older disk rows.
  const start = incoming.rawIntervals?.[0]?.[0] ?? covered.ranges[0]?.[0];
  const baseline = prior?.cursor ?? (incoming.cursor == null || start == null ? undefined :
    Math.min(incoming.cursor, start));
  const checkpoint = incoming.answerCheckpoint || incoming.answerIncomplete || incoming.activityCompacted;
  const cursor = checkpoint ? incoming.cursor : baseline == null ? undefined : covered.through(baseline);
  const stateRevision = prior?.stateRevision == null ? incoming.stateRevision :
    Math.max(prior.stateRevision, incoming.stateRevision ?? 0);
  // A live batch already coalesced the prior tail. HTTP and disk snapshots
  // can race it, so reconcile their tails against the joined history.
  let liveTail = incoming.liveTail;
  if (!live && (prior?.liveTail?.length || liveTail?.length)) {
    const pending = prior?.liveTail ?? [];
    // Keep causal order here: unsequenced inserts must never be sorted.
    // Two pending revisions are not evidence of delivery for one another.
    let tail = pending;
    if (liveTail?.length && pending !== liveTail) {
      const known = new Set(pending.map(valueKey));
      tail = [...pending, ...liveTail.filter(e => !known.has(valueKey(e)))];
    }
    const retained = heldAfterHistory(stream, tail);
    liveTail = retained.length ? retained : undefined;
  }
  const tailChanged = (liveTail?.length ?? 0) !== (incoming.liveTail?.length ?? 0) ||
    liveTail?.some((e, i) => e !== incoming.liveTail?.[i]);
  const context = joinContext(prior?.context, incoming.context);
  let items = incoming.items;
  if (changed || tailChanged) {
    items = buildTranscript([...stream, ...(liveTail ?? [])], session);
    const queued = queuedUserEvents(incoming.items);
    if (queued.length) items = applyStreamEvents(items, queued, session);
  }
  if (prior && !live && prior.items !== items && stream.length)
    items = withOptimisticUsers(items, prior.items, session);
  return {
    ...incoming, items, stream, liveTail, context, cursor, stateRevision, rawIntervals: raw.ranges, verifiedSpine: verified.ranges,
    serverMaxSeq: prior?.serverMaxSeq == null ? incoming.serverMaxSeq :
      Math.max(prior.serverMaxSeq, incoming.serverMaxSeq ?? 0),
    gaps: incoming.gaps ?? prior?.gaps,
    activeBtw: incoming.activeBtw === undefined ? prior?.activeBtw : incoming.activeBtw,
    ...(changed || tailChanged ? { settledItems: undefined, settledSeq: undefined, openTailEvents: undefined } : {}),
  };
}
