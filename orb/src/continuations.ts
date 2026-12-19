export interface Continuation {
  id: string;
  state: "scheduled" | "queued" | "error" | "waiting_for_client" | "pending_sync";
  next_at?: string | null;
  trigger: "time" | "job" | "delivery";
  reason?: string | null;
  source?: string | null;
  error?: string | null;
  /** Recurring schedules only, e.g. "every 30 min". */
  recurrence?: string | null;
}
export interface ContinuationSummary { count: number; items: Continuation[] }

export function isQuotaWait(item: Continuation): boolean {
  return item.state === "scheduled" && item.trigger === "time" && (item.reason === "Waiting for Antigravity quota" || item.source === "antigravity-quota-wait");
}

export function continuationLabel(summary: ContinuationSummary): string {
  const item = summary.items.find(item => item.state === "error") ?? summary.items.find(isQuotaWait) ?? summary.items[0];
  if (!item) return "Scheduled wake-up";
  if (item.state === "error") return "Wake-up delivery needs attention";
  if (item.state === "pending_sync") return "Wake-up waiting to sync";
  if (item.state === "waiting_for_client") return "Wake-up waiting for this computer";
  if (item.state === "queued") return "Wake-up queued";
  if (item.trigger === "job") return "Will resume when the job finishes";
  const date = item.next_at ? new Date(item.next_at) : null;
  const valid = date && Number.isFinite(date.getTime()) ? date : null;
  if (item.recurrence) {
    const next = valid?.toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
    return next ? `Scheduled: ${item.recurrence} — next at ${next}` : `Scheduled: ${item.recurrence}`;
  }
  const time = valid?.toLocaleString(undefined, { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" });
  if (isQuotaWait(item)) return time ? `Waiting for Antigravity quota · retry scheduled for ${time}` : "Waiting for Antigravity quota · retry scheduled";
  return time ? `Wake-up scheduled for ${time}` : "Scheduled wake-up";
}

export async function actOnContinuation(id: string, action: "resume" | "cancel") {
  // Keep the presentation model usable by api.ts without an initialization cycle.
  const { api } = await import("./api");
  return api(`/api/control/automations/${encodeURIComponent(id)}/action`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ action }),
  });
}
