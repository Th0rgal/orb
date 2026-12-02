/**
 * The Google accounts behind the Colab machine provider, as Core reports them
 * (`/api/managed-machines/providers/colab/accounts`, admin only) and how they
 * read in Configure. Android mirrors these names in OrbColabAccounts.kt;
 * shared cases: shared/orb-spec/fixtures/colab-accounts.json.
 */
import { api } from "./api";

export interface ColabAccountUsage {
  runtimes_30d: number;
  live: number;
  /** Core's shadow price for the runtimes, in cents. */
  estimated_cents_30d: number;
}

export interface ColabAccount {
  email: string;
  /** 1 = tried first. */
  priority: number;
  usable: boolean;
  needs_login: boolean;
  disabled: boolean;
  cooldown_secs: number;
  last_error: string;
  tier: string | null;
  usage: ColabAccountUsage;
}

export interface ColabAccountsResponse {
  accounts: ColabAccount[];
  /** False until colab-api can order and disable accounts. */
  supports_order: boolean;
  supports_disable: boolean;
}

export type ColabAccountStatus = "ready" | "cooldown" | "needs_login" | "disabled" | "unavailable";

type StatusFields = Pick<ColabAccount, "usable" | "needs_login" | "disabled" | "cooldown_secs">;

export function colabAccountStatus(a: StatusFields): ColabAccountStatus {
  if (a.disabled) return "disabled";
  if (a.needs_login) return "needs_login";
  if (a.cooldown_secs > 0) return "cooldown";
  return a.usable ? "ready" : "unavailable";
}

/** "2 h 5 min", "14 min", "<1 min". */
export function cooldownLabel(secs: number): string {
  const minutes = Math.floor(secs / 60);
  if (minutes < 1) return "<1 min";
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return h > 0 ? (m > 0 ? `${h} h ${m} min` : `${h} h`) : `${m} min`;
}

export function colabAccountStatusLabel(a: StatusFields): string {
  switch (colabAccountStatus(a)) {
    case "disabled": return "Disabled";
    case "needs_login": return "Sign in again";
    case "cooldown": return `Cooling down · ${cooldownLabel(a.cooldown_secs)}`;
    case "ready": return "Ready";
    default: return "Unavailable";
  }
}

const TIERS: Record<string, string> = {
  SUBSCRIPTION_TIER_PRO_PLUS: "Colab Pro+",
  SUBSCRIPTION_TIER_PRO: "Colab Pro",
  SUBSCRIPTION_TIER_NONE: "Free",
  // What Google returns for unpaid accounts (colab-api /v1/accelerators, 2 Dec 2026).
  SUBSCRIPTION_TIER_FREE: "Free",
};

export function colabTierLabel(tier: string | null | undefined): string | null {
  return tier ? TIERS[tier] ?? null : null;
}

export function colabUsageLine(u: ColabAccountUsage): string {
  if (u.runtimes_30d === 0) return "No runtimes in 30 days";
  const parts = [`${u.runtimes_30d} runtime${u.runtimes_30d === 1 ? "" : "s"}`];
  if (u.live > 0) parts.push(`${u.live} live`);
  if (u.estimated_cents_30d > 0) parts.push(`≈$${(u.estimated_cents_30d / 100).toFixed(2)}`);
  return `${parts.join(" · ")} in 30 days`;
}

/** `list` in the order `emails` gives, priorities renumbered from 1. */
export function applyColabOrder(list: readonly ColabAccount[], emails: readonly string[]): ColabAccount[] {
  const rank = new Map(emails.map((e, i) => [e, i]));
  return [...list]
    .sort((a, b) => (rank.get(a.email) ?? a.priority) - (rank.get(b.email) ?? b.priority))
    .map((a, i) => ({ ...a, priority: i + 1 }));
}

const BASE = "/api/managed-machines/providers/colab/accounts";
const post = <T,>(path: string, body: unknown) =>
  api<T>(`${BASE}${path}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });

export const listColabAccounts = () => api<ColabAccountsResponse>(BASE, { method: "GET" });
export const startColabLogin = (email?: string) => post<{ url: string; instructions?: string }>("/login", { email: email ?? "" });
export const finishColabLogin = (url: string) => post<ColabAccountsResponse>("/callback", { url });
export const resetColabAccount = (email: string) => post<ColabAccountsResponse>("/reset", { email });
export const removeColabAccount = (email: string) => post<ColabAccountsResponse>("/remove", { email });
export const setColabAccountDisabled = (email: string, disabled: boolean) => post<ColabAccountsResponse>("/disable", { email, disabled });
export const orderColabAccounts = (emails: string[]) => post<ColabAccountsResponse>("/order", { emails });
