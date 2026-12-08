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

export interface ColabAccountQuota {
  ccu_milli: number;
  plan_ccu_milli: number;
  burn_milli_per_hour: number;
  eligible_gpus: string[];
  eligible_tpus: string[];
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
  quota?: ColabAccountQuota | null;
  usage: ColabAccountUsage;
}

export interface ColabAccountsResponse {
  accounts: ColabAccount[];
  /** False until colab-api can order and disable accounts. */
  supports_order: boolean;
  supports_disable: boolean;
}

export type ColabAccountStatus = "ready" | "exhausted" | "cooldown" | "needs_login" | "disabled" | "unavailable";

type StatusFields = Pick<ColabAccount, "usable" | "needs_login" | "disabled" | "cooldown_secs"> & {
  quota?: ColabAccountQuota | null;
};

/** Approximate TPU v5e-1 / v6e-1 burn rate in Google Colab (5.37 CCU / hour). */
const TPU_BURN_MILLI_PER_HOUR = 5370;

export function colabAccountStatus(a: StatusFields): ColabAccountStatus {
  if (a.disabled) return "disabled";
  if (a.needs_login) return "needs_login";
  if (a.cooldown_secs > 0) return "cooldown";
  if (!a.usable) return "unavailable";
  if (a.quota && a.quota.ccu_milli <= 0) return "exhausted";
  return "ready";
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
    case "exhausted": return "Out of compute units";
    case "ready": return "Ready";
    default: return "Unavailable";
  }
}

const TIERS: Record<string, string> = {
  SUBSCRIPTION_TIER_PRO_PLUS: "Colab Pro+",
  SUBSCRIPTION_TIER_PRO: "Colab Pro",
  SUBSCRIPTION_TIER_NONE: "Free",
  // What Google returns for unpaid or Pay-As-You-Go accounts (colab-api /v1/accelerators).
  SUBSCRIPTION_TIER_FREE: "Free",
};

export function hasPaidColabAccess(quota?: ColabAccountQuota | null): boolean {
  if (!quota) return false;
  if (quota.ccu_milli > 0 || quota.eligible_tpus.length > 0) return true;
  return quota.eligible_gpus.some(g => {
    const up = g.toUpperCase();
    return up !== "T4" && up !== "NONE";
  });
}

export function colabTierLabel(tier: string | null | undefined, quota?: ColabAccountQuota | null, usable = false): string | null {
  if (!tier) return null;
  if (tier === "SUBSCRIPTION_TIER_FREE" || tier === "SUBSCRIPTION_TIER_NONE") {
    if (hasPaidColabAccess(quota)) return "Paid";
    if (!quota && usable) return null;
    return "Free";
  }
  return TIERS[tier] ?? null;
}

export function formatColabCcu(milli: number): string {
  if (milli <= 0) return "0";
  if (milli >= 100_000) return Math.round(milli / 1000).toLocaleString("en-US");
  const tenths = Math.round(milli / 100) / 10;
  return tenths.toFixed(1).replace(/\.0$/, "");
}

export function colabTpuHours(quota: ColabAccountQuota | null | undefined): number {
  if (!quota || quota.ccu_milli <= 0 || quota.eligible_tpus.length === 0) return 0;
  return Math.floor(quota.ccu_milli / TPU_BURN_MILLI_PER_HOUR);
}

export function colabQuotaUsedPct(quota: ColabAccountQuota | null | undefined): number | null {
  if (!quota) return null;
  if (quota.ccu_milli <= 0 || quota.plan_ccu_milli <= 0) return 100;
  const used = Math.max(0, quota.plan_ccu_milli - quota.ccu_milli);
  return Math.max(0, Math.min(100, Math.round((used * 100) / quota.plan_ccu_milli)));
}

export function colabQuotaSummary(quota: ColabAccountQuota | null | undefined): string | null {
  if (!quota) return null;
  if (quota.ccu_milli <= 0) return "0 CCU left · Free T4/CPU only";
  const left = formatColabCcu(quota.ccu_milli);
  const base = quota.plan_ccu_milli > 0 && quota.ccu_milli < quota.plan_ccu_milli
    ? `${left} / ${formatColabCcu(quota.plan_ccu_milli)} CCU left`
    : `${left} CCU left`;
  const tpuH = colabTpuHours(quota);
  const parts = [base];
  if (tpuH > 0) parts.push(`≈${tpuH} h TPU`);
  if (quota.burn_milli_per_hour > 0) parts.push(`${formatColabCcu(quota.burn_milli_per_hour)} CCU/h active`);
  return parts.join(" · ");
}

export function colabEligibleHardwareLine(quota: ColabAccountQuota | null | undefined): string | null {
  if (!quota) return null;
  const tpus = quota.eligible_tpus.map(t => `TPU ${t.toLowerCase().replace(/^v(\d+e?)(\d+)$/, "v$1-$2")}`);
  const all = [...quota.eligible_gpus, ...tpus];
  return all.length > 0 ? `Eligible: ${all.join(" · ")}` : null;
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
