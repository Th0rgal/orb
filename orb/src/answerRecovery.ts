import { kernelAbi } from "./orbKernelAbi";
import type { MissionOpenBundle, StreamEvent } from "./stream";

const actions = ["refused", "pending", "fetchPage", "fetchBody", "complete", "noOutput", "failed", "cancelled", "retry"] as const;

export interface AnswerObservation {
  scope: string;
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
function unabridged(row: { partial?: unknown; truncated?: unknown; inbox_preview?: unknown }) {
  return (row.partial ?? false) === false && (row.truncated ?? false) === false &&
    (row.inbox_preview ?? false) === false;
}

// Shadow-only. Check wire identity and materialization, then ask the shipping
// WASM for a decision. Never write a cursor or start a fetch.
export function observeAnswer(
  account: string, id: string, page: MissionOpenBundle, stream: readonly StreamEvent[],
  previous?: { cursor?: number; answerObservation?: AnswerObservation },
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

  // Merged stream events lose projection markers. Check the original /open
  // rows too, before accepting a matching body. Never treat a preview from
  // /snapshot, a canonical text_op bubble or a tool as the named final answer.
  let body: StreamEvent | undefined;
  if (kind === 1) {
    if (!Array.isArray(page.events) || (page.spine != null && !Array.isArray(page.spine))) return refused;
    const rows = page.spine?.length ? [...page.spine, ...page.events] : page.events;
    if (rows.some(e => !safe(e?.sequence))) return refused;
    const target = Number(message);
    const matches = rows.filter(e => e.sequence === target);
    const visible = stream.filter(e => e.sequence === target);
    if (visible.length && !safe(target)) return refused;
    if (matches.length > 1 || visible.length > 1) return refused;
    const raw = matches[0], row = visible[0], meta = raw?.metadata;
    if (row?.type === "assistant_message" && row.data?.canonical === false && row.data.success === true &&
        unabridged(row.data) &&
        typeof row.data.content === "string" && row.data.content.length > 0) {
      if (!raw ? prior?.body === row :
          raw.event_type === "assistant_message" && raw.mission_id === id && unabridged(raw) &&
          raw.content === row.data.content && safe(raw.id) && raw.id === row.storedId &&
          meta?.answer_generation === r.generation && meta?.answer_job === r.job &&
          unabridged(meta) && (meta?.success ?? true) === true) {
        body = row;
      }
    }
  }
  // Corrections have their own sequence, which doubles as revision in v1.
  const seq = body ? message : 0n;
  try {
    const code = kernelAbi.orb_recover_answer_step(1, 1, kind, 0, after, after, through,
      terminal, message, message, seq, seq);
    const action = actions[code & 15];
    if (!safe(code) || !action || action === "refused" || code > 31) return refused;
    return { scope, through: end, action, commit: (code & 16) !== 0, body };
  } catch {
    // A missing or mismatched shadow kernel must not break legacy opens.
    return refused;
  }
}
