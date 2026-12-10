/**
 * Google AI Ultra plan in OpenCode and Pi (Google's third-party pilot through 9 January 2027),
 * per Antigravity account on Core. Each account keeps up to two sign-ins, OpenCode's and Pi's,
 * made with the harness's own login on Core; a turn borrows one on whatever machine runs it and
 * the harness talks to Google itself. Core owns the state (`GET /api/google-ai-plan`); this module
 * only reads it. The plan's models reach the OpenCode and Pi pickers through Core's model catalog
 * (`/api/providers/backend-models`). Mirrors `lean/OrbCore/OrbCore/GoogleAiPlanAccounts.lean`.
 */
import { createSignal } from "solid-js";
import { api } from "./api";

export type GooglePlanHarness = "opencode" | "pi";
export type GooglePlanStatus = "ok" | "monthly_used" | "reconnect" | "not_eligible" | "ended";

export interface GooglePlanLogin {
  harness: GooglePlanHarness;
  status: GooglePlanStatus;
  detail: string;
  status_at: number;
  connected_at: number;
  parked_until: number;
  in_use: boolean;
}

export interface GooglePlanAccount {
  account_id: string;
  manage: boolean;
  logins: GooglePlanLogin[];
}

export interface GooglePlanOverview {
  pilot_end: number;
  ended: boolean;
  accounts: GooglePlanAccount[];
}

export const GOOGLE_PLAN_HARNESSES: readonly GooglePlanHarness[] = ["opencode", "pi"];
export const GOOGLE_PLAN_NAMES: Record<GooglePlanHarness, string> = { opencode: "OpenCode", pi: "Pi" };

export const GOOGLE_PLAN_NOTICE =
  "Google's Unpaid Services terms apply: Google may log, review and use these prompts and code to improve its products.";

/** A model of the plan, in either harness's namespace. */
export const isGooglePlanModel = (model?: string | null): boolean =>
  !!model && /^google-ai-(?:plan|ultra)\//.test(model.trim());

const isHarness = (v: unknown): v is GooglePlanHarness => v === "opencode" || v === "pi";
const STATUSES = new Set<GooglePlanStatus>(["ok", "monthly_used", "reconnect", "not_eligible", "ended"]);

/** Core's answer, keeping only well-formed rows. */
export function parseGooglePlanOverview(raw: unknown): GooglePlanOverview {
  const v = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const num = (x: unknown) => (typeof x === "number" && Number.isFinite(x) ? x : 0);
  const accounts = Array.isArray(v.accounts) ? v.accounts : [];
  return {
    pilot_end: num(v.pilot_end),
    ended: v.ended === true,
    accounts: accounts.flatMap(a => {
      const acc = (a && typeof a === "object" ? a : {}) as Record<string, unknown>;
      if (typeof acc.account_id !== "string") return [];
      const logins = (Array.isArray(acc.logins) ? acc.logins : []).flatMap(l => {
        const row = (l && typeof l === "object" ? l : {}) as Record<string, unknown>;
        if (!isHarness(row.harness)) return [];
        const status = STATUSES.has(row.status as GooglePlanStatus) ? row.status as GooglePlanStatus : "ok";
        return [{ harness: row.harness, status, detail: typeof row.detail === "string" ? row.detail : "",
          status_at: num(row.status_at), connected_at: num(row.connected_at), parked_until: num(row.parked_until),
          in_use: row.in_use === true }];
      });
      return [{ account_id: acc.account_id, manage: acc.manage === true, logins }];
    }),
  };
}

const EMPTY: GooglePlanOverview = { pilot_end: 0, ended: false, accounts: [] };
const [overview, setOverview] = createSignal<GooglePlanOverview>(EMPTY);
export const googlePlanOverview = overview;
/** Replace the state with Core's answer (after a sign-in or a change). */
export const setGooglePlanOverview = (next: GooglePlanOverview) => setOverview(next);

let inFlight: Promise<GooglePlanOverview> | undefined;
/** Re-reads the plan sign-ins from Core (one request at a time; a failure keeps what was known). */
export function refreshGooglePlan(): Promise<GooglePlanOverview> {
  if (inFlight) return inFlight;
  inFlight = api<unknown>("/api/google-ai-plan")
    .then(raw => {
      const next = parseGooglePlanOverview(raw);
      setOverview(next);
      return next;
    })
    .catch(() => overview())
    .finally(() => { inFlight = undefined; });
  return inFlight;
}

export const googlePlanAccount = (accountId: string): GooglePlanAccount | undefined =>
  overview().accounts.find(a => a.account_id === accountId);

/** Readable "resets in …" for a parked sign-in. */
function resetsIn(login: GooglePlanLogin, nowSec: number): string {
  if (login.detail) return login.detail;
  const secs = login.parked_until - nowSec;
  if (secs <= 0) return "";
  const days = Math.floor(secs / 86400);
  return days >= 1 ? `${days} day${days === 1 ? "" : "s"}` : `${Math.max(1, Math.ceil(secs / 3600))} h`;
}

export function googlePlanStatusLabel(login: GooglePlanLogin, nowSec = Date.now() / 1000): string {
  switch (login.status) {
    case "monthly_used": {
      const when = resetsIn(login, nowSec);
      return when ? `Monthly allowance used · resets in ${when}` : "Monthly allowance used";
    }
    case "reconnect": return "Sign in again";
    case "not_eligible": return "Account not eligible";
    case "ended": return "Pilot ended";
    default: return login.in_use ? "Available · in use" : "Available";
  }
}

const SHORT: Record<GooglePlanStatus, string> = {
  ok: "available", monthly_used: "monthly used", reconnect: "sign in again", not_eligible: "not eligible", ended: "ended",
};

/** How the account row's chip reads: which harnesses are connected and what needs attention. */
export function googlePlanChip(account: GooglePlanAccount | undefined): { text: string; level: "ok" | "warn" | "crit" } | undefined {
  const logins = account?.logins ?? [];
  if (!logins.length) return undefined;
  const names = logins.map(l => GOOGLE_PLAN_NAMES[l.harness]).join(" + ");
  const off = logins.filter(l => l.status !== "ok");
  if (!off.length) return { text: names, level: "ok" };
  if (off.length < logins.length) return { text: `${names} · ${GOOGLE_PLAN_NAMES[off[0].harness]} ${SHORT[off[0].status]}`, level: "warn" };
  return { text: `${names} · ${SHORT[off[0].status]}`, level: off[0].status === "monthly_used" ? "warn" : "crit" };
}

/** A login needs the user: sign in again (or a first sign-in). */
export const googlePlanNeedsSignIn = (login?: GooglePlanLogin): boolean => !login || login.status === "reconnect";

export function startGooglePlanSignIn(providerId: string, harness: GooglePlanHarness) {
  return api<{ session_id: string; auth_url: string; flow?: string; instructions?: string }>("/api/google-ai-plan/sign-in", {
    method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ provider_id: providerId, harness }),
  });
}

export function submitGooglePlanSignIn(sessionId: string, url: string) {
  return api<{ status: string; message?: string }>(`/api/google-ai-plan/sign-in/${encodeURIComponent(sessionId)}`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ url }),
  });
}

export async function cancelGooglePlanSignIn(sessionId: string): Promise<void> {
  await api(`/api/google-ai-plan/sign-in/${encodeURIComponent(sessionId)}`, { method: "DELETE" });
}

/** `disconnect` forgets a sign-in; `clear` forgets what turns said about it. */
export async function changeGooglePlanLogin(providerId: string, harness: GooglePlanHarness, action: "disconnect" | "clear"): Promise<void> {
  await api(`/api/google-ai-plan/logins/${action}`, {
    method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ provider_id: providerId, harness }),
  });
}
