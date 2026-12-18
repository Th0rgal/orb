/**
 * Google AI Ultra plan in OpenCode and Pi (Google's third-party pilot through 9 January 2027),
 * per Antigravity account on Core. Each account keeps up to two sign-ins, OpenCode's and Pi's,
 * made with the harness's own login on Core; a turn borrows one on whatever machine runs it and
 * the harness talks to Google itself. Core owns the state (`GET /api/google-ai-plan`); this module
 * only reads it. The plan's models reach the OpenCode and Pi pickers through Core's model catalog
 * (`/api/providers/backend-models`). Mirrors `lean/OrbCore/OrbCore/GoogleAiPlanAccounts.lean`.
 */
import { createSignal } from "solid-js";
import { api, connectionVersion, type AIProvider } from "./api";
import type { OAuthLoginDriver } from "./AccountRows";
import { providerWriteError } from "./providerPermissions";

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
  available?: boolean;
}

export interface GooglePlanAccount {
  account_id: string;
  manage: boolean;
  monthly_exhausted?: boolean;
  monthly_until?: number;
  monthly_reset_known?: boolean;
  monthly_used_percent?: number;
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
        if (!STATUSES.has(row.status as GooglePlanStatus)) return [];
        const status = row.status as GooglePlanStatus;
        return [{ harness: row.harness, status, detail: typeof row.detail === "string" ? row.detail : "",
          status_at: num(row.status_at), connected_at: num(row.connected_at), parked_until: num(row.parked_until),
          available: typeof row.available === "boolean" ? row.available : undefined, in_use: row.in_use === true }];
      });
      const pct = acc.monthly_used_percent;
      return [{ account_id: acc.account_id, manage: acc.manage === true, logins,
        monthly_exhausted: acc.monthly_exhausted === true,
        monthly_until: num(acc.monthly_until),
        monthly_reset_known: acc.monthly_reset_known === true,
        monthly_used_percent: typeof pct === "number" && pct >= 0 && pct <= 100 ? pct : undefined,
      }];
    }),
  };
}

const EMPTY: GooglePlanOverview = { pilot_end: 0, ended: false, accounts: [] };
const [overview, setOverview] = createSignal<GooglePlanOverview>(EMPTY);
const [scope, setScope] = createSignal<number>();
export const googlePlanOverview = () => scope() === connectionVersion() ? overview() : EMPTY;
/** Replace the state with Core's answer (after a sign-in or a change). */
export function setGooglePlanOverview(next: GooglePlanOverview) {
  setOverview(next);
  setScope(connectionVersion());
}

let inFlight: Promise<GooglePlanOverview> | undefined;
let requestScope: number;
/** Re-reads the plan sign-ins from Core (one request at a time; a failure keeps what was known). */
export function refreshGooglePlan(fresh = false): Promise<GooglePlanOverview> {
  const version = connectionVersion();
  if (!fresh && inFlight && version === requestScope) return inFlight;
  requestScope = version;
  const request: Promise<GooglePlanOverview> = api<unknown>("/api/google-ai-plan", { method: "GET" })
    .then(raw => {
      if (inFlight === request && version === connectionVersion() && Array.isArray((raw as GooglePlanOverview)?.accounts)) {
        setGooglePlanOverview(parseGooglePlanOverview(raw));
      }
      return googlePlanOverview();
    })
    .catch(() => googlePlanOverview())
    .finally(() => { if (inFlight === request) inFlight = undefined; });
  inFlight = request;
  return request;
}

export const googlePlanAccount = (accountId: string): GooglePlanAccount | undefined =>
  googlePlanOverview().accounts.find(a => a.account_id === accountId);

/** Count configured plan logins, independently of native Antigravity quota. */
export function googlePlanPool(providers: AIProvider[], harness: GooglePlanHarness, state = googlePlanOverview()) {
  const configured = providers.flatMap(provider => {
    if (provider.provider_type !== "antigravity" || provider.enabled === false ||
        provider.effective_enabled === false || provider.user_enabled === false || state.ended) return [];
    const account = state.accounts.find(a => a.account_id === provider.id);
    const login = account?.logins.find(l => l.harness === harness);
    return login && account ? [{ provider, account, login }] : [];
  });
  const available = configured.filter(({ account, login }) => !account.monthly_exhausted && (login.available ?? (login.status === "ok" && !login.in_use)));
  const reconnect = configured.filter(({ login }) => login.status === "reconnect");
  return { total: configured.length, available: available.length, reconnect };
}

export function googlePlanStatusLabel(login: GooglePlanLogin): string {
  switch (login.status) {
    // The shared allowance row owns the reset or retry time. A login's
    // parked_until may be a fallback delay rather than a reported reset.
    case "monthly_used": return "Monthly allowance used";
    case "reconnect": return "Sign in again";
    case "not_eligible": return "Account not eligible";
    case "ended": return "Pilot ended";
    default: return login.in_use ? "In use" : login.available === false ? "Unavailable" : "Available";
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
  const off = logins.filter(l => l.status !== "ok" || l.available === false);
  const reason = (l: GooglePlanLogin) => l.status === "ok" ? (l.in_use ? "in use" : "unavailable") : SHORT[l.status];
  if (!off.length) return { text: names, level: "ok" };
  if (off.length < logins.length || off.some(l => reason(l) !== reason(off[0]))) {
    return { text: logins.map(l => GOOGLE_PLAN_NAMES[l.harness] + (off.includes(l) ? ` ${reason(l)}` : "")).join(" · "), level: "warn" };
  }
  return { text: `${names} · ${reason(off[0])}`, level: off[0].status === "monthly_used" || off[0].status === "ok" ? "warn" : "crit" };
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

/** Where a sign-in stands after the paste: `pending` (waiting for it), `completing`, `completed`, `failed`. */
export function getGooglePlanSignIn(sessionId: string) {
  // An explicit init: every poll reads Core, never a shared cached read.
  return api<{ status: string; message?: string }>(`/api/google-ai-plan/sign-in/${encodeURIComponent(sessionId)}`, { method: "GET" });
}

/** Ask Core to bring the account's VPN exit up before a Connect (idempotent, answers at once). */
export async function prepareGooglePlanSignIn(providerId: string): Promise<void> {
  await api("/api/google-ai-plan/prepare", {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ provider_id: providerId }),
  });
}

/**
 * The sign-in dialog's steps for one harness on one account. Core answers the paste at once
 * (`completing`) and finishes in the background; the dialog polls `GET sign-in/:id` until
 * `completed` or `failed`, as it does for the other providers' server-side sign-ins.
 */
export function googlePlanSignInDriver(providerId: string, harness: GooglePlanHarness): OAuthLoginDriver {
  return {
    start: () => startGooglePlanSignIn(providerId, harness)
      .then(s => ({ id: s.session_id, url: s.auth_url, flow: s.flow ?? "code", instructions: s.instructions })),
    submit: (s, url) => submitGooglePlanSignIn(s.id, url).then(r => ({ status: r.status, message: r.message || undefined })),
    poll: s => getGooglePlanSignIn(s.id).then(r => ({ status: r.status, message: r.message || undefined })),
    cancel: s => cancelGooglePlanSignIn(s.id),
    describeError: (e) => ({ message: providerWriteError(e, e instanceof Error ? e.message : String(e)) }),
  };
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
