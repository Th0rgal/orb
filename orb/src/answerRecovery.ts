import { canaryEnabled, type AnswerCheckpoint } from "./answerCanary";
import { kernelAbi } from "./orbKernelAbi";
import { getMissionOpenBundle, isPartialTurn, storedToStream, type StoredEvent, type MissionOpenBundle, type StreamEvent } from "./stream";

const actions = ["refused", "pending", "fetchPage", "fetchBody", "complete", "noOutput", "failed", "cancelled", "retry"] as const;

export interface AnswerObservation {
  scope: string;
  epoch?: string;
  through: number;
  action: typeof actions[number];
  commit: boolean;
  // This is the exact event checked against a stored row. A replacement or
  // a disk restore loses the witness, even if it has the same sequence.
  body?: StreamEvent;
}

function u64(raw: unknown) {
  if (typeof raw !== "string" || raw.length > 20 || !/^(0|[1-9][0-9]*)$/.test(raw)) return;
  const n = BigInt(raw);
  return n <= 0xffffffffffffffffn ? n : undefined;
}

const safe = (n: unknown): n is number => typeof n === "number" && Number.isSafeInteger(n) && n >= 0;

// Wire flags can be malformed even when the static event type is boolean.
type PreviewFlags = { partial?: unknown; truncated?: unknown; inbox_preview?: unknown };

type AnswerFields = PreviewFlags & {
  bubble_id?: unknown; revision?: unknown; success?: unknown; completion_evidence?: unknown;
};

function validFields(row: AnswerFields) {
  const evidence = row.completion_evidence;
  if (evidence != null && (typeof evidence !== "object" || Array.isArray(evidence) ||
      ("classification_source" in evidence && evidence.classification_source != null &&
       typeof evidence.classification_source !== "string"))) return false;
  if (row.success != null && typeof row.success !== "boolean") return false;
  if (row.bubble_id != null && typeof row.bubble_id !== "string") return false;
  if (row.revision != null && !safe(row.revision)) return false;
  return [row.partial, row.truncated, row.inbox_preview].every(flag => flag == null || typeof flag === "boolean");
}

function consistentFields(row: AnswerFields, metadata: unknown) {
  if (!validFields(row)) return false;
  if (metadata == null) return true;
  if (typeof metadata !== "object" || Array.isArray(metadata) || !validFields(metadata)) return false;
  const meta = metadata as AnswerFields;
  return (["bubble_id", "revision", "success"] as const).every(key =>
    row[key] == null || meta[key] == null || row[key] === meta[key]);
}

// Conversion keeps only true markers. Reject malformed answers before they
// can become ordinary immutable rows that block a later verified retry.
function validAnswerFields(event: StoredEvent) {
  if (event.event_type !== "assistant_message" && event.event_type !== "assistant_message_canonical") return true;
  return consistentFields(event, event.metadata);
}

function unabridged(row: AnswerFields) {
  return !isPartialTurn(row) && (row.partial ?? false) === false && (row.truncated ?? false) === false &&
    (row.inbox_preview ?? false) === false;
}

// Shadow-only. Check wire identity and materialization, then ask the shipping
// WASM for a decision. Never write a cursor or start a fetch.
export function observeAnswer(
  account: string, id: string, page: MissionOpenBundle, stream: readonly StreamEvent[],
  previous?: { cursor?: number; answerObservation?: AnswerObservation },
  fetched?: StoredEvent, exhausted = false,
): AnswerObservation | undefined {
  if (page.recovery == null) return;
  const refused: AnswerObservation = { scope: "", through: 0, action: "refused", commit: false };
  const r = page.recovery;
  if (!account.trim() || !id.trim() || page.protocol !== 1 || typeof r !== "object" ||
      r.version !== 1 || r.mission !== id || r.projection !== "events" ||
      page.mission?.id !== id || page.reset || typeof r.job !== "string" || !r.job.trim()) return refused;
  const epoch = u64(r.epoch), generation = u64(r.generation), terminal = u64(r.terminal);
  const after = u64(r.after), through = u64(r.through);
  if (!epoch || !generation || !terminal || after === undefined || through === undefined ||
      !safe(page.mission.run_generation) || BigInt(page.mission.run_generation) !== generation ||
      (page.next_cursor != null && !safe(page.next_cursor)) ||
      (page.max_seq != null && !safe(page.max_seq))) return refused;

  const scope = JSON.stringify([account, id, r.epoch, r.generation, r.job, r.projection]);
  const prior = previous?.cursor !== undefined ? previous.answerObservation : undefined;
  if (previous?.cursor !== undefined && (prior?.scope !== scope || prior.through !== previous.cursor))
    return refused;
  const start = previous?.cursor ?? (page.has_more ? (page.next_cursor ?? 0) - 1 : 0);
  const end = page.page_max_seq ?? start;
  if (!safe(start) || !safe(end) || after !== BigInt(start) || through !== BigInt(end) || end < start)
    return refused;
  const kind = r.outcome === "text" ? 1 : r.outcome === "no_output" ? 2 :
    r.outcome === "failed" ? 3 : r.outcome === "cancelled" ? 4 : 0;
  if (!kind || (kind !== 1 && r.message != null)) return refused;
  const message = kind === 1 ? u64(r.message) : 0n;
  if (message === undefined) return refused;

  // Stream conversion normalizes wire flags. Check the original /open
  // rows too, before accepting a matching body. Never treat a preview from
  // /snapshot, a canonical text_op bubble or a tool as the named final answer.
  let body: StreamEvent | undefined;
  if (kind === 1) {
    if (!Array.isArray(page.events) || (page.spine != null && !Array.isArray(page.spine))) return refused;
    const rows = page.spine?.length ? [...page.spine, ...page.events] : page.events;
    if (rows.some(e => !safe(e?.sequence))) return refused;
    const target = Number(message);
    const matches = fetched ? [fetched] : rows.filter(e => e.sequence === target);
    const visible = stream.filter(e => e.sequence === target);
    if (visible.length && !safe(target)) return refused;
    if (matches.length > 1 || visible.length > 1) return refused;
    const raw = matches[0], row = visible[0], meta = raw?.metadata;
    if (row?.type === "assistant_message" && row.data?.canonical === false && row.data.success === true &&
        unabridged(row.data) &&
        typeof row.data.content === "string" && row.data.content.trim().length > 0) {
      if (!raw ? prior?.body === row :
          validAnswerFields(raw) && raw.sequence === target && raw.event_type === "assistant_message" && raw.mission_id === id && unabridged(raw) &&
          raw.content === row.data.content && safe(raw.id) && raw.id === row.storedId &&
          (raw.event_id == null || typeof raw.event_id === "string") &&
          (row.eventId === undefined || row.eventId === raw.event_id) &&
          row.data.bubble_id === (raw.bubble_id ?? meta?.bubble_id) && row.data.revision === (raw.revision ?? meta?.revision) &&
          meta?.answer_generation === r.generation && meta?.answer_job === r.job &&
          unabridged(meta) && (raw.success ?? meta?.success ?? true) === true) {
        body = row;
      }
    }
  }
  // Corrections have their own sequence, which doubles as revision in v1.
  const seq = body ? message : 0n;
  try {
    const code = kernelAbi.orb_recover_answer_step(1, 1, kind, exhausted ? 1 : 0, after, after, through,
      terminal, message, message, seq, seq);
    const action = actions[code & 15];
    if (!safe(code) || !action || action === "refused" || code > 31) return refused;
    return { scope, epoch: epoch.toString(), through: end, action, commit: (code & 16) !== 0, body };
  } catch {
    // A missing or mismatched shadow kernel must not break legacy opens.
    return refused;
  }
}

// A cursor can lag live rows. Validate overlap before a normal cache merge
// drops one side, including when a retry deliberately ignores the cursor.
function compatibleAnswers(known: StreamEvent[], events: StoredEvent[]) {
  if (!known.length) return true;
  const incoming = new Map<number, StoredEvent>();
  for (const event of events) {
    if (!safe(event?.sequence) || incoming.has(event.sequence)) return false;
    incoming.set(event.sequence, event);
  }
  for (const row of known) {
    if (row.sequence === undefined) continue;
    const event = incoming.get(row.sequence);
    if (!event) continue;
    if ((row.type === "assistant_message" || event.event_type === "assistant_message" ||
        event.event_type === "assistant_message_canonical") && !canReplace(row, event)) return false;
  }
  return true;
}

function checkedInitialRows(id: string, page: MissionOpenBundle) {
  if (!Array.isArray(page.events) || (page.spine != null && !Array.isArray(page.spine))) return;
  const rows = [...(page.spine ?? []), ...page.events];
  const seen = new Set<number>();
  for (const row of rows) {
    if (row?.mission_id !== id || !safe(row.sequence) || seen.has(row.sequence) || !validAnswerFields(row)) return;
    seen.add(row.sequence);
  }
  return rows;
}

// A new run changes the attempt, not the identity of already saved rows.
// Only an authoritative reset or a validated new history epoch replaces it.
export function checkInitialPage(
  account: string, id: string, page: MissionOpenBundle,
  prior: Parameters<typeof observeAnswer>[4],
  baseline?: { stream: StreamEvent[]; answerObservation?: AnswerObservation; answerCheckpoint?: AnswerCheckpoint },
) {
  const rows = checkedInitialRows(id, page);
  if (!rows) return "conflict";
  const observed = observeAnswer(account, id, page, [], prior);
  if (prior?.cursor !== undefined && observed?.action === "refused") return "reanchor";
  const epoch = baseline?.answerObservation?.epoch;
  if (epoch && observed?.epoch && epoch !== observed.epoch) return "reset";
  const checkpoint = baseline?.answerCheckpoint;
  if (checkpoint && observed?.scope === checkpoint.scope) {
    const next = u64(page.recovery?.terminal), last = u64(checkpoint.terminal);
    if (!next || !last || next < last || (next === last &&
        (page.recovery?.outcome !== checkpoint.outcome || (page.recovery?.message ?? undefined) !== checkpoint.message)))
      return "conflict";
  }
  if (baseline && !compatibleAnswers(baseline.stream, rows)) return "conflict";
  return "accept";
}

function canReplace(row: StreamEvent, event: StoredEvent) {
  const delivered = storedToStream(event);
  if (!delivered || delivered.type !== row.type) return false;
  if (row.storedId !== undefined && row.storedId !== delivered.storedId) return false;
  if (row.eventId !== undefined && row.eventId !== delivered.eventId) return false;
  if (row.type !== "assistant_message") return true;
  if (!consistentFields(row.data, row.data.metadata) || !!row.data.canonical !== !!delivered.data.canonical || !safe(event.id) ||
      (event.event_id != null && typeof event.event_id !== "string")) return false;
  // Live events carry no storage ID. Only an authenticated delivery
  // with matching known evidence can supply it. observeAnswer still
  // requires the materialized row and numeric ID to authorize completion.
  const preview = row.data.partial === true || row.data.truncated === true || row.data.inbox_preview === true;
  return preview || (unabridged(row.data) && unabridged(delivered.data) && unabridged(event) &&
    unabridged(event.metadata ?? {}) && row.data.content === event.content &&
    (row.data.success ?? true) === delivered.data.success && row.data.bubble_id === delivered.data.bubble_id &&
    row.data.revision === delivered.data.revision);
}

// A saved event may replace its preview. Two different saved answers at one
// immutable position require resynchronization, regardless of delivery path.
function mergeDelivery(rows: StreamEvent[], events: StoredEvent[]) {
  if (!events.every(validAnswerFields)) return;
  const incoming = new Map(events.map(event => [event.sequence, event]));
  const retained: StreamEvent[] = [];
  const replaced = new Set<number>();
  for (const row of rows) {
    const event = row.sequence === undefined ? undefined : incoming.get(row.sequence);
    if (!event) { retained.push(row); continue; }
    if (replaced.has(event.sequence)) return;
    replaced.add(event.sequence);
    if (!canReplace(row, event)) return;
  }
  for (const event of events) {
    const row = storedToStream(event);
    if (row) retained.push(row);
  }
  return retained.sort((a, b) => (a.sequence ?? 0) - (b.sequence ?? 0));
}

/** One bounded recovery for an already admitted page. The caller publishes
 * rows and coverage together, only after it rechecks the connection. The
 * ordinary shadow path never calls this function. */
export async function recoverAnswer(
  account: string, id: string, initial: MissionOpenBundle, stream: StreamEvent[],
  previous: { cursor?: number; answerObservation?: AnswerObservation } | undefined,
  read: {
    page: (since: number) => Promise<MissionOpenBundle | null>;
    body: (sequence: number) => Promise<MissionOpenBundle | null>;
    current: () => boolean;
  },
) {
  const initialRows = checkedInitialRows(id, initial);
  if (!initialRows) return;
  // A later read can race a live correction to any earlier page. Keep
  // all accepted deliveries until the caller can recheck just before publish.
  const deliveries = [initialRows];
  let page = initial;
  let rows = stream;
  let observation = observeAnswer(account, id, page, rows, previous);
  if (!observation || !read.current()) return;
  for (let attempt = 0; attempt < 3; attempt++) {
    if (!read.current()) return;
    if (observation.action !== "fetchPage" && observation.action !== "fetchBody") break;
    const prior = { cursor: observation.through, answerObservation: observation };
    if (observation.action === "fetchPage") {
      // A resumed open already requested this range. If Lean found no
      // advance, exhaust this attempt without immediately repeating it.
      if (previous?.cursor !== undefined && !observation.commit) break;
      const next = await read.page(observation.through);
      if (!read.current()) return;
      if (!next) break;
      if (!Array.isArray(next.events)) return;
      if (next.recovery?.terminal !== page.recovery?.terminal ||
          next.recovery?.message !== page.recovery?.message ||
          next.recovery?.outcome !== page.recovery?.outcome) return;
      const end = next.page_max_seq;
      if (!safe(end) || end <= observation.through) break;
      const seen = new Set<number>();
      for (const event of next.events) {
        if (!safe(event?.sequence) || event.sequence <= prior.cursor || event.sequence > end ||
            event.mission_id !== id || seen.has(event.sequence)) return;
        seen.add(event.sequence);
      }
      const merged = mergeDelivery(rows, next.events);
      if (!merged) return;
      const decision = observeAnswer(account, id, next, merged, prior);
      if (!decision?.commit || decision.scope !== observation.scope) return;
      rows = merged;
      observation = decision;
      deliveries.push(next.events);
      page = next;
    } else {
      const sequence = Number(page.recovery?.message);
      if (!safe(sequence) || !sequence) return;
      const exact = await read.body(sequence);
      if (!read.current()) return;
      if (!exact || exact.protocol !== 1 || exact.reset || exact.mission?.id !== id ||
          exact.mission.run_generation !== page.mission?.run_generation ||
          exact.page_max_seq !== sequence || exact.recovery?.after !== String(sequence - 1) ||
          exact.recovery?.through !== String(sequence) || !Array.isArray(exact.events) ||
          exact.events.length !== 1) break;
      if (["mission", "projection", "epoch", "generation", "job", "version", "terminal", "message", "outcome"]
          .some(k => exact.recovery?.[k] !== page.recovery?.[k])) return;
      const raw = exact.events[0];
      if (!raw || raw.sequence !== sequence || raw.mission_id !== id) break;
      const merged = mergeDelivery(rows, [raw]);
      if (!merged) return;
      const decision = observeAnswer(account, id, page, merged, previous, raw);
      if (decision?.action !== "complete" || decision.scope !== observation.scope) break;
      deliveries.push([raw]);
      rows = merged;
      observation = decision;
      break;
    }
    previous = prior;
  }
  if (!read.current()) return;
  if (observation.action === "fetchPage" || observation.action === "fetchBody") {
    observation = observeAnswer(account, id, page, rows, previous, undefined, true);
    if (!observation) return;
  }
  return { rows, observation, compatible: (known: StreamEvent[]) => deliveries.every(batch => compatibleAnswers(known, batch)) };
}

export function restoreAnswer(
  account: string, id: string, anchor: AnswerCheckpoint, cursor: number | undefined, stream: StreamEvent[],
): AnswerObservation | undefined {
  if (!safe(cursor) || cursor !== anchor.through || typeof anchor.retry !== "boolean") return;
  let scope;
  try { scope = JSON.parse(anchor.scope); } catch { return; }
  if (!Array.isArray(scope) || scope.length !== 6) return;
  const [owner, mission, epoch, generation, job, projection] = scope;
  if (owner !== account || mission !== id || !u64(epoch) || !u64(generation) ||
      typeof job !== "string" || !job.trim() || projection !== "events" || !u64(anchor.terminal)) return;
  if (anchor.outcome === "text") {
    if (!u64(anchor.message)) return;
    if (anchor.storedId !== undefined) {
      const rows = stream.filter(row => String(row.sequence) === anchor.message);
      const row = rows[0];
      if (rows.length !== 1 || row.type !== "assistant_message" || row.data.canonical !== false ||
          !safe(anchor.storedId) || row.storedId !== anchor.storedId || row.eventId !== anchor.eventId ||
          !unabridged(row.data) || row.data.success !== true ||
          typeof row.data.content !== "string" || !row.data.content.trim()) return;
    } else if (!anchor.retry) return;
  } else if (!["failed", "cancelled", "no_output"].includes(anchor.outcome) ||
             anchor.message != null || anchor.storedId != null) return;
  return { scope: anchor.scope, epoch, through: cursor, action: anchor.retry ? "retry" : "pending", commit: false };
}

export async function reconcileOpen(
  account: () => string, check: () => void, id: string, page: MissionOpenBundle,
  rows: StreamEvent[], previous: Parameters<typeof recoverAnswer>[4],
  options: () => Parameters<typeof getMissionOpenBundle>[1],
): Promise<{ active: boolean; rows?: StreamEvent[]; checkpoint?: AnswerCheckpoint; observation?: AnswerObservation; incomplete?: boolean; compatible?: (known: StreamEvent[]) => boolean }> {
  check();
  const scope = account();
  if (!canaryEnabled(id)) {
    return { active: false, observation: observeAnswer(scope, id, page, rows, previous) };
  }
  const current = () => {
    check();
    return scope === account() && canaryEnabled(id);
  };
  const result = await recoverAnswer(scope, id, page, rows, previous, {
    current,
    page: since => getMissionOpenBundle(id, { ...options(), since, spineLimit: 0 }),
    body: sequence => getMissionOpenBundle(id, {
      ...options(), since: sequence - 1, limit: 1, spineLimit: 0,
    }),
  }).catch(() => undefined);
  if (!current()) throw new DOMException("Recovery cancelled", "AbortError");
  if (!result || result.observation.action === "refused") {
    return { active: true, incomplete: true };
  }
  const { scope: key, through, body, action } = result.observation;
  const ref = page.recovery!;
  const checkpoint: AnswerCheckpoint = {
    scope: key, through, terminal: String(ref.terminal), outcome: String(ref.outcome),
    ...(ref.message != null ? { message: String(ref.message) } : {}),
    ...(body ? { storedId: body.storedId, eventId: body.eventId } : {}),
    retry: action === "retry",
  };
  return { active: true, incomplete: checkpoint.retry, checkpoint, ...result };
}
