/**
 * Google AI Ultra plan in third-party coding apps (Google's pilot through 9 January 2027), used
 * only through this computer's own OpenCode (`google-ai-plan/…`) and Pi (`google-ai-ultra/…`)
 * sign-in. Google forbids proxies, so these models never run on Core's accounts, router or
 * machines: orb-locald reports what the harnesses say (signed in, the last plan status a turn
 * ended with) and never touches the token. Mirrors `lean/OrbBin/OrbBin/GoogleAiPlan.lean`.
 */
import { createSignal } from "solid-js";
import { nativeInvoke } from "./native";

export type GooglePlanHarness = "opencode" | "pi";
export type GooglePlanStatus = "ok" | "monthly_used" | "reconnect" | "not_eligible" | "ended";

export interface GooglePlanRow {
  harness: GooglePlanHarness;
  provider: string;
  installed: boolean;
  signed_in: boolean;
  status: GooglePlanStatus;
  detail: string;
  status_at: number;
  login_command: string;
  pilot_end: number;
  models: [string, string][];
}

export const GOOGLE_PLAN_NOTICE =
  "Google's Unpaid Services terms apply: Google may log, review and use these prompts and code to improve its products.";

/** A model of the plan, in either harness's namespace. */
export const isGooglePlanModel = (model?: string | null): boolean =>
  !!model && /^google-ai-(?:plan|ultra)\//.test(model.trim());

const isRow = (v: unknown): v is GooglePlanRow =>
  !!v && typeof v === "object" && ((v as GooglePlanRow).harness === "opencode" || (v as GooglePlanRow).harness === "pi");

const [rows, setRows] = createSignal<GooglePlanRow[]>([]);
export const googlePlanRows = rows;

let inFlight: Promise<GooglePlanRow[]> | undefined;
/** Re-reads this computer's plan sign-ins and statuses (one request at a time). */
export function refreshGooglePlan(overrides: Record<string, string> = {}): Promise<GooglePlanRow[]> {
  if (inFlight) return inFlight;
  const invoke = nativeInvoke();
  if (!invoke) return Promise.resolve(rows());
  inFlight = invoke("local_google_ai_plan", { request: { overrides } })
    .then(result => {
      const next = Array.isArray(result) ? result.filter(isRow) : [];
      setRows(next);
      return next;
    })
    .catch(() => rows())
    .finally(() => { inFlight = undefined; });
  return inFlight;
}

/** The plan models a harness offers on this computer (empty unless signed in, before the end). */
export const googlePlanModels = (harness: string): [string, string][] =>
  rows().find(row => row.harness === harness)?.models ?? [];

export function googlePlanStatusLabel(row: GooglePlanRow): string {
  if (!row.installed) return "Not installed";
  if (row.status === "ended") return "Pilot ended";
  if (!row.signed_in) return "Not signed in";
  switch (row.status) {
    case "monthly_used": return row.detail ? `Monthly allowance used · resets in ${row.detail}` : "Monthly allowance used";
    case "reconnect": return "Sign in again";
    case "not_eligible": return "Account not eligible";
    default: return "Available";
  }
}
