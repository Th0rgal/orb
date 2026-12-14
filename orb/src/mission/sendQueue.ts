/**
 * Delivering queued follow-ups in order ("Send now"). Each message keeps one
 * id for every retry: Core ignores a repeated id, so a retry after a lost
 * response can never deliver it twice.
 */
import type { Mission, MissionAttachment, MessageReceipt } from "../api";
import { classifyConflictError } from "../conflictClassification";
import { messagePresentation } from "../messagePresentation";

const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms));

/**
 * Run `attempt` up to `attempts` times, waiting `delayMs` between tries, as
 * long as `retryable` accepts the error. `stopped` ends the loop early
 * (resolving to `undefined`), e.g. when the conversation changed.
 */
export async function retry<T>(attempt: (index: number) => Promise<T>, o: { attempts: number; delayMs: number; retryable: (error: unknown) => boolean; stopped?: () => boolean }): Promise<T | undefined> {
  for (let index = 0; ; index++) {
    if (o.stopped?.()) return undefined;
    try { return await attempt(index); }
    catch (error) {
      if (index >= o.attempts - 1 || !o.retryable(error)) throw error;
      await sleep(o.delayMs);
    }
  }
}

/** Core answers this while the previous turn is still stopping (`stopping` / `non_terminal_run`); terminal `409`s (`already_ended` / `moved` / `stale_receipt`) fail fast. */
export const stillStopping = (error: unknown) => {
  const classified = classifyConflictError(error);
  if (classified) return classified.retryable;
  const msg = error instanceof Error ? error.message : String(error);
  return /still has a remote job|stopping/i.test(msg);
};

export type QueuedRow = { id: string; dispatchId?: string; content: string; attached?: boolean };
type Send = (mission: string, text: string, attachments: MissionAttachment[], id: string) => Promise<MessageReceipt>;

export type DeliveryResult =
  | { kind: "delivered" }
  | { kind: "stale" }
  | { kind: "replaced"; replacement: Mission; forwardError?: unknown; undelivered: QueuedRow[] };

/**
 * Send `rows` to `mission` one after another. When Core answers with a
 * replacement mission, the remaining rows are forwarded to it in order; the
 * first forwarding failure stops forwarding and is reported with the rows
 * that did not arrive, instead of being dropped silently.
 */
export async function deliverInOrder(o: {
  mission: string;
  rows: QueuedRow[];
  attempts: number;
  delayMs?: number;
  send: Send;
  attachments: (text: string) => MissionAttachment[];
  stale: () => boolean;
  newId?: () => string;
  onDelivered: (row: QueuedRow, receipt: MessageReceipt, text: string, attachments: MissionAttachment[]) => void;
  onReplacement?: (replacement: Mission, text: string) => void;
}): Promise<DeliveryResult> {
  const newId = o.newId ?? (() => crypto.randomUUID());
  let replacement: Mission | undefined;
  for (let i = 0; i < o.rows.length; i++) {
    if (o.stale()) return { kind: "stale" };
    const row = o.rows[i];
    const text = messagePresentation(row.content).text;
    const attachments = o.attachments(text);
    const id = row.dispatchId ?? newId();
    let receipt: MessageReceipt | undefined;
    try {
      receipt = replacement
        ? await o.send(replacement.id, text, attachments, id)
        : await retry(() => o.send(o.mission, text, attachments, id), {
          attempts: o.attempts, delayMs: o.delayMs ?? 250, retryable: stillStopping, stopped: o.stale,
        });
    } catch (forwardError) {
      if (!replacement) throw forwardError;
      return { kind: "replaced", replacement, forwardError, undelivered: o.rows.slice(i) };
    }
    if (!receipt || o.stale()) return { kind: "stale" };
    if (receipt.replacement) {
      replacement = receipt.replacement;
      o.onReplacement?.(replacement, text);
    } else if (!replacement) {
      o.onDelivered(row, receipt, text, attachments);
    }
  }
  return replacement ? { kind: "replaced", replacement, undelivered: [] } : { kind: "delivered" };
}
