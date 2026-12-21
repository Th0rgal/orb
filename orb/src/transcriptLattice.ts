import type { TranscriptSnap } from "./missionCache";
import { applyStreamEvents, buildTranscript, type StreamItem } from "./transcriptModel";
import type { StreamEvent } from "./stream";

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
    return this.ranges.find(([lo, hi]) => lo <= cursor + 1 && hi > cursor)?.[1] ?? cursor;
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

function richer(a: StreamEvent, b: StreamEvent) {
  if (a === b) return a;
  // Equal-detail duplicates can arrive from both the log and live stream.
  // Prefer the stored identity for recovery evidence, with a stable tie break.
  const rank = detail(a) - detail(b) || Number(a.storedId != null) - Number(b.storedId != null);
  const winner = rank ? (rank > 0 ? a : b) :
    JSON.stringify(a) >= JSON.stringify(b) ? a : b;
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
  const anonymous: StreamEvent[] = [];
  const delivered = new Set<unknown>();
  for (const e of [...older, ...newer]) {
    const id = e.sequence != null ? "seq:" + e.sequence : e.storedId != null ? "stored:" + e.storedId :
      e.eventId ? "event:" + e.eventId : undefined;
    if (e.type === "user_message" && e.sequence != null && !e.data.queued)
      delivered.add(e.data.id ?? e.eventId);
    if (!id) { anonymous.push(e); continue; }
    const key = e.type + ":" + id;
    const prev = rows.get(key);
    rows.set(key, prev ? richer(prev, e) : e);
  }
  return [...rows.values(), ...new Set(anonymous)]
    .filter(e => !(e.type === "user_message" && e.sequence == null && e.data.receipt && delivered.has(e.data.id ?? e.eventId)))
    .sort((a,b) => (a.sequence ?? 0) - (b.sequence ?? 0) || a.type.localeCompare(b.type));
}

export function coverage(events: StreamEvent[], ranges?: [Seq, Seq][]) {
  const raw = new IntervalSet(ranges);
  for (const e of events) if (!e.spine && e.sequence != null) raw.add(e.sequence);
  return raw;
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
  // Only a validated page or contiguous received events certify progress.
  // Recovery checkpoints have their own validated boundary.
  const baseline = incoming.answerCheckpoint || incoming.answerIncomplete || incoming.activityCompacted
    ? incoming.cursor : incoming.cursor == null ? prior?.cursor :
      Math.max(prior?.cursor ?? 0, incoming.cursor);
  const cursor = baseline == null ? undefined : raw.through(baseline);
  const context = joinContext(prior?.context, incoming.context);
  let items = incoming.items;
  if (changed) {
    items = buildTranscript([...stream, ...(incoming.liveTail ?? [])], session);
    const queued = incoming.items.flatMap(u => u.kind === "user" && u.queued && u.messageId ?
      [{ type: "user_message", data: { id: u.messageId, content: u.text, queued: true, source: u.source, presentation: u.presentation } }] : []);
    if (queued.length) items = applyStreamEvents(items, queued, session);
  }
  if (prior && !live && prior.items !== items && stream.length)
    items = withOptimisticUsers(items, prior.items, session);
  return {
    ...incoming, items, stream, context, cursor, rawIntervals: raw.ranges,
    serverMaxSeq: prior?.serverMaxSeq == null ? incoming.serverMaxSeq :
      Math.max(prior.serverMaxSeq, incoming.serverMaxSeq ?? 0),
    gaps: incoming.gaps ?? prior?.gaps,
    activeBtw: incoming.activeBtw === undefined ? prior?.activeBtw : incoming.activeBtw,
    ...(changed ? { settledItems: undefined, settledSeq: undefined, openTailEvents: undefined } : {}),
  };
}
