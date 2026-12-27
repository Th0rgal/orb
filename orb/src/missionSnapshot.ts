/**
 * Full mission snapshots (reads and list rows): which one wins, which
 * execution facts it owns, and what happens to an unacknowledged follow-up
 * when the mission ends. Spec: docs/ui/mission-status.md, fixture:
 * shared/orb-spec/fixtures/mission-terminal-reconcile.json.
 */
import { orbSnapshotAdmitted } from "./orbKernel";
import { normalizeFollowupPrompt } from "./followupQueueState";

type Fenced = { updated_at?: string | null; run_generation?: number | null; state_revision?: number | null };

/** Execution facts a full snapshot owns: absent means cleared. */
export const SNAPSHOT_EXECUTION_FIELDS = ["remote_job", "queue_wait", "execution", "terminal_reason", "recovery"] as const;

// Encode each comparison independently. Equal and unavailable both carry no order.
export function fence(value: number | null | undefined) {
  return value != null && Number.isSafeInteger(value) && value >= 0 ? value : undefined;
}

function relation(prev: number | null | undefined, next: number | null | undefined): number {
  if (prev == null || next == null || !Number.isFinite(prev) || !Number.isFinite(next)) return 0;
  return next < prev ? 1 : next > prev ? 2 : 0;
}

/** Pairwise admission only. Missing fences make this unsuitable as a sort comparator. */
export function snapshotAdmitted(prev: Fenced, next: Fenced): boolean {
  const before = prev.updated_at, after = next.updated_at;
  return orbSnapshotAdmitted(
    relation(fence(prev.run_generation), fence(next.run_generation)),
    relation(fence(prev.state_revision), fence(next.state_revision)),
    !before || !after || before === after ? 0 : relation(Date.parse(before), Date.parse(after)),
  );
}

/** `next` with every execution fact it omits explicitly cleared. */
export function withOwnedExecution<M extends object>(next: M): M {
  const out = { ...next } as Record<string, unknown>;
  for (const key of SNAPSHOT_EXECUTION_FIELDS) if (out[key] === undefined) out[key] = null;
  return out as M;
}

export type FollowupFate = "keep" | "not_sent" | "discard";

/**
 * A follow-up Core has not acknowledged, seen against a terminal snapshot:
 * match the exact ID for keyed sends. Only legacy unkeyed projections
 * use the after-posting display heuristic. Otherwise a
 * terminal snapshot newer than the send makes it "not sent". An acknowledged
 * one belongs to the queue.
 */
export function followupAfterTerminal(
  draft: { id?: string; content: string; postedAt: number; acknowledged: boolean },
  terminalAt: number,
  delivered: readonly { id?: string; content: string; at: number }[],
): FollowupFate {
  if (draft.acknowledged) return "keep";
  if (draft.id !== undefined) {
    if (draft.id && delivered.some(entry => entry.id === draft.id)) return "discard";
  } else {
    const text = normalizeFollowupPrompt(draft.content);
    if (delivered.some(entry => entry.at >= draft.postedAt && normalizeFollowupPrompt(entry.content) === text)) return "discard";
  }
  return Number.isFinite(terminalAt) && terminalAt > draft.postedAt ? "not_sent" : "keep";
}

/** Only server evidence orders a status notice. A local receive time would
 * make every replay appear newer than the detail we just downloaded. */
export function statusVersion(data: Record<string, unknown>) {
  const run_generation = fence(data.run_generation as number);
  const state_revision = fence(data.state_revision as number);
  const at = data.at ?? data.updated_at;
  return {
    ...(run_generation !== undefined ? { run_generation } : {}),
    ...(state_revision !== undefined ? { state_revision } : {}),
    ...(typeof at === "string" && Number.isFinite(Date.parse(at)) ? { updated_at: at } : {}),
  };
}

export function statusAdmission(current: Fenced, next: Fenced): "apply" | "ignore" | "refresh" {
  if (!snapshotAdmitted(current, next)) return "ignore";
  const generation = relation(fence(current.run_generation), fence(next.run_generation));
  if (generation === 2) return "apply";
  if (fence(current.state_revision) !== undefined) {
    if (fence(next.state_revision) === undefined) return "refresh";
    if (current.state_revision === next.state_revision) return "ignore";
  }
  return "apply";
}
