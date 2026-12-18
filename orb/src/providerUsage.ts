import type { AIProvider, ProviderUsage, SubscriptionResetGrant } from "./api";
import type { AccountHealthSnapshot } from "./routingApi";

const resetDateTime = new Intl.DateTimeFormat(undefined, {
  month: "short", day: "numeric", hour: "numeric", minute: "2-digit",
});

/** Core reports Unix seconds, milliseconds, ISO timestamps, or a remaining duration. */
export function formatQuotaReset(value?: number | string | null, label: "Resets" | "Retry" = "Resets"): string | undefined {
  if (value == null || value === "") return undefined;
  if (typeof value === "string" && /^(?:\d+(?:\.\d+)?(?:ms|s|m|h|d)\s*)+$/i.test(value)) {
    return `${label} in ${value.trim()}`;
  }
  const timestamp = typeof value === "number" || /^\d+$/.test(value)
    ? Number(value) * (Number(value) < 1e12 ? 1000 : 1)
    : Date.parse(value);
  const date = new Date(timestamp);
  if (!Number.isFinite(date.getTime()) || timestamp <= 0) return undefined;
  return `${label} ${resetDateTime.format(date)}`;
}

export function codexWindowLabel(
  minutes: number | undefined,
  fallback: string,
  otherMinutes?: number,
  explicitLabel?: string,
) {
  const trimmed = explicitLabel?.trim();
  if (trimmed) return trimmed;
  if (minutes == null) return fallback;
  const base =
    minutes === 10080
      ? "Weekly"
      : minutes >= 1440 && minutes % 1440 === 0
        ? `${minutes / 1440}d`
        : minutes >= 60 && minutes % 60 === 0
          ? `${minutes / 60}h`
          : `${minutes}m`;
  return otherMinutes != null && otherMinutes > 0 && otherMinutes === minutes
    ? `${base} (secondary)`
    : base;
}

/** The array preserves provider-defined windows; scalar fields support older responses. */
export function kimiWindows(u: ProviderUsage) {
  const reported = (u.kimi_windows ?? []).filter(w => w.used_percent != null && Number.isFinite(w.used_percent));
  if (reported.length) return reported;
  const windows: {label: string; used_percent: number; reset_at?: number}[] = [];
  if (u.kimi_5h_used_percent != null) windows.push({label: "5h", used_percent: u.kimi_5h_used_percent, reset_at: u.kimi_5h_reset});
  if (u.kimi_weekly_used_percent != null) windows.push({label: "Weekly", used_percent: u.kimi_weekly_used_percent, reset_at: u.kimi_weekly_reset});
  return windows;
}

export function codingPlanWindows(u: ProviderUsage) {
  const windows: {label: string; used: number; reset?: number}[] = [];
  const add = (label: string, percent: number | undefined, reset?: number, remaining = false) => {
    if (percent != null && Number.isFinite(percent)) windows.push({label, used: Math.min(100, Math.max(0, remaining ? 100 - percent : percent)) / 100, reset});
  };
  if (u.provider_type === "minimax") {
    add("5h", u.minimax_interval_remaining_percent, u.minimax_interval_reset, true);
    add("Weekly", u.minimax_weekly_remaining_percent, u.minimax_weekly_reset, true);
  }
  if (u.provider_type === "muse-code") {
    add("5h", u.muse_5h_used_percent, u.muse_5h_reset);
    add("Weekly", u.muse_weekly_used_percent, u.muse_weekly_reset);
  }
  // Google omits a zero remaining fraction; a window with a reset but no figure is spent.
  if (u.provider_type === "antigravity") for (const w of u.antigravity_windows ?? []) add(w.label, w.used_percent ?? (w.reset_at != null ? 100 : undefined), w.reset_at);
  // Per-model weekly limits (e.g. "Fable · Weekly"), metered apart from the overall weekly limit.
  if (u.provider_type === "anthropic") for (const w of u.anthropic_model_windows ?? []) add(w.label, w.used_percent, w.reset_at);
  if (u.provider_type === "mistral") add("Monthly", u.mistral_monthly_used_percent, u.mistral_monthly_reset);
  if (u.provider_type === "zai") {
    add("5h", u.zai_5h_used_percent, u.zai_5h_reset);
    add("Weekly", u.zai_weekly_used_percent, u.zai_weekly_reset);
    if (!windows.length) add("Tokens", u.zai_tokens_percentage, u.zai_tokens_reset);
  }
  return windows;
}

export function usageWindows(u: ProviderUsage) {
  const windows: { label: string; used: number }[] = [];
  if (u.unified_5h_utilization != null) windows.push({ label: "5h", used: u.unified_5h_utilization });
  if (u.unified_7d_utilization != null) windows.push({ label: "7d", used: u.unified_7d_utilization });
  if (u.codex_primary_used_percent != null && u.codex_primary_window_minutes !== 0)
    windows.push({ label: codexWindowLabel(u.codex_primary_window_minutes, "Primary", undefined, u.codex_primary_window_label), used: u.codex_primary_used_percent / 100 });
  if (u.codex_secondary_used_percent != null && u.codex_secondary_window_minutes !== 0)
    windows.push({
      label: codexWindowLabel(
        u.codex_secondary_window_minutes,
        "Secondary",
        u.codex_primary_used_percent != null ? u.codex_primary_window_minutes : undefined,
        u.codex_secondary_window_label,
      ),
      used: u.codex_secondary_used_percent / 100,
    });
  if (u.provider_type === "xai" && u.xai_credit_used_percent != null)
    windows.push({ label: u.xai_credit_label || "Credits", used: u.xai_credit_used_percent / 100 });
  if (u.provider_type === "kimi") windows.push(...kimiWindows(u).map(w => ({label: w.label, used: w.used_percent! / 100})));
  windows.push(...codingPlanWindows(u).map(({label, used}) => ({label, used})));
  return windows;
}

/** Where the owner verifies an Antigravity account Google refuses to serve:
 *  Google's own validation page when the refusal carried one, else signing
 *  in to Antigravity with that account. */
export function verificationUrl(usage: ProviderUsage | undefined, email: string | undefined) {
  if (usage?.verification_url?.startsWith("https://")) return usage.verification_url;
  const query = new URLSearchParams({ continue: "https://antigravity.google/" });
  if (email) query.set("Email", email);
  return `https://accounts.google.com/AccountChooser?${query}`;
}

export function effectiveProviderStatus(a: AIProvider, usage?: ProviderUsage, health?: AccountHealthSnapshot) {
  // Checked first: the backend skips a disabled account whatever its quota.
  if (a.enabled === false) return "disabled";
  // The router's circuit breaker saw the account fail as a whole (402 / no
  // credit, 401 / 403): it is skipped until its next probe, whatever the
  // saved credential says.
  // Google refuses to serve the account until its owner verifies it. Its
  // 403 also trips the breaker, but the login itself is fine: verifying,
  // not re-authenticating, is the fix.
  // The provider itself banned or disabled this login. Terminal: never shown as
  // a payment/credit problem, a verification prompt or a countdown.
  if (health?.account_state === "disabled_by_provider") return "disabled_by_provider";
  if (health?.account_state === "disabled") return "disabled";
  if (usage?.status === "needs_verification") return "needs_verification";
  if (health?.account_state === "out_of_credit") return "out_of_credit";
  if (health?.account_state === "auth_failed") return "auth_failed";
  if (a.status.type === "needs_reauth" || usage?.status === "needs_reauth") return "needs_reauth";
  // The usage endpoint reports no plan at all (Kimi `{}`): the login works but its
  // subscription does not cover the product, so requests are refused.
  if (usage?.status === "no_plan") return "no_plan";
  if (usage?.error) return "error";
  const quota = usage ? quotaStatus(usageWindows(usage)) : null;
  if (quota?.level === "exhausted") return quota.accountWide ? "quota_exhausted" : "pool_exhausted";
  // The provider or the router says the quota is spent even without a window figure.
  if (health?.account_state === "quota_exhausted" || usage?.unified_status?.trim().toLowerCase() === "rejected") return "quota_exhausted";
  if (quota?.level === "warning" && a.status.type === "connected") return "quota_warning";
  if (a.provider_type === "mistral" && a.status.type === "connected" && !usage?.mistral_verified) return "ready";
  return a.status.type;
}

/** "Gemini · 5h" belongs to the Gemini pool; a plain "5h" to the whole account (""). */
export function quotaPool(label: string): string {
  const i = label.indexOf(" · ");
  return i < 0 ? "" : label.slice(0, i);
}

export type QuotaLevel = "normal" | "warning" | "exhausted";
export const QUOTA_WARNING_PERCENT = 80;

/**
 * The one quota severity rule for chips, status text and bars. `used` is a
 * 0..1 ratio. Judged on the whole percent the UI shows, so "100%" is never
 * neutral: < 80% normal, 80-99% warning, 100% exhausted. A window with no
 * figure but a reset is spent (Google omits a zero remaining fraction).
 * Spec: shared/orb-spec/fixtures/quota-level.json (iOS/Android mirror it).
 */
export function quotaLevel(used: number | null | undefined, hasReset = false): QuotaLevel {
  if (used == null || !Number.isFinite(used)) return hasReset ? "exhausted" : "normal";
  const pct = Math.round(used * 100);
  return pct >= 100 ? "exhausted" : pct >= QUOTA_WARNING_PERCENT ? "warning" : "normal";
}

/** "Gemini", "Claude & GPT and Gemini", "A, B and C". */
function joinNames(names: string[]) {
  return names.length < 2 ? names.join("") : `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`;
}

export type QuotaStatus = { level: Exclude<QuotaLevel, "normal">; label: string; accountWide: boolean };

/**
 * Status line for a set of windows; null when every window is below 80%.
 * Exhausted wins over warning. Pools ("Gemini · 5h" -> Gemini) are named,
 * all of them; an account-wide window ("5h") reads "Quota ...".
 * `accountWide` = the account can serve nothing (an account window or every
 * pool is spent). Spec: shared/orb-spec/fixtures/quota-exhausted.json.
 */
export function quotaStatus(windows: { label: string; used: number }[]): QuotaStatus | null {
  const pools = new Map<string, { level: QuotaLevel; pct: number }>();
  const rank = { normal: 0, warning: 1, exhausted: 2 };
  for (const w of windows) {
    const pool = quotaPool(w.label);
    const level = quotaLevel(w.used);
    const pct = Math.round(Math.min(1, Math.max(0, w.used)) * 100);
    const prev = pools.get(pool);
    pools.set(pool, { level: !prev || rank[level] > rank[prev.level] ? level : prev.level, pct: Math.max(prev?.pct ?? 0, pct) });
  }
  for (const level of ["exhausted", "warning"] as const) {
    const hit = [...pools].filter(([, p]) => p.level === level);
    if (!hit.length) continue;
    const accountWindow = hit.some(([pool]) => pool === "");
    const names = joinNames(hit.map(([pool]) => pool).filter(Boolean));
    const subject = accountWindow || !names ? "Quota" : `${names} quota`;
    const pct = Math.max(...hit.map(([, p]) => p.pct));
    return level === "exhausted"
      ? { level, label: `${subject} exhausted`, accountWide: accountWindow || hit.length === pools.size }
      : { level, label: `${subject} at ${pct}%`, accountWide: accountWindow };
  }
  return null;
}

/** Exhausted wording only (null otherwise); kept for callers that only flag spent quota. */
export function quotaExhaustedLabel(windows: { label: string; used: number }[]): string | null {
  const s = quotaStatus(windows);
  return s?.level === "exhausted" ? s.label : null;
}

export type UsageChip = { label: string; used: number; detail?: string; level: QuotaLevel };

/** One compact chip per pool (the tighter of its windows) or per ungrouped window. */
export function usageChips(u: ProviderUsage): UsageChip[] {
  const out: UsageChip[] = [];
  for (const w of usageWindows(u)) {
    const group = quotaPool(w.label) || undefined;
    const window = group ? w.label.slice(group.length + 3) : w.label;
    const pct = `${window} ${Math.round(w.used * 100)}%`;
    const existing = group ? out.find(o => o.label === group) : undefined;
    if (existing) {
      existing.used = Math.max(existing.used, w.used);
      existing.detail = `${existing.detail} · ${pct}`;
    } else out.push({ label: group ?? w.label, used: w.used, detail: group ? `${group}: ${pct}` : undefined, level: "normal" });
  }
  for (const c of out) c.level = quotaLevel(c.used);
  return out;
}

/** Match the data actually rendered in UsageDetail, not an empty cache object. */
export function hasProviderUsageDetails(u?: ProviderUsage, headerEmail?: string): boolean {
  if (!u) return false;
  const codingWindows = codingPlanWindows(u);
  const hasDetailEmail = Boolean(u.account_email && u.account_email !== headerEmail);
  return !!(codingWindows.length || u.usage_note || u.error || u.status === "needs_reauth" || hasDetailEmail || u.account_name || u.organization || usageLimitStatus(u)
    || (u.provider_type === "anthropic" && (u.unified_5h_utilization != null || u.unified_7d_utilization != null))
    || (u.provider_type === "openai" && ((u.codex_primary_used_percent != null && u.codex_primary_window_minutes !== 0) || u.requests_limit != null))
    || (u.provider_type === "minimax" && !codingWindows.length && (u.model_usage?.length ?? 0) > 0)
    || (u.provider_type === "xai" && (u.xai_credit_used_percent != null || (Number.isFinite(u.xai_prepaid_usd) && u.xai_prepaid_usd! > 0) || (Number.isFinite(u.xai_on_demand_cap) && u.xai_on_demand_cap! > 0) || (Number.isFinite(u.xai_on_demand_used) && u.xai_on_demand_used! > 0)))
    || (u.provider_type === "kimi" && kimiWindows(u).length > 0));
}

export type SubscriptionResetSummary = {
  availableCount: number;
  usableNow: boolean;
  badge: string;
  detail: string;
  grants: SubscriptionResetGrant[];
};

/**
 * True for OAuth subscription accounts that support banked usage-limit resets
 * (Anthropic Claude Pro/Max/Team and OpenAI Codex/ChatGPT).
 * Spec: shared/orb-spec/fixtures/subscription-resets.json.
 */
export function supportsSubscriptionReset(a: Pick<AIProvider, "provider_type" | "uses_oauth" | "has_api_key" | "has_oauth">): boolean {
  if (!a.uses_oauth) return false;
  if (a.has_api_key === true && a.has_oauth === false) return false;
  return a.provider_type === "anthropic" || a.provider_type === "openai";
}

function formatExpirySpan(expiresAt: number, nowSec: number): string | null {
  const delta = expiresAt - nowSec;
  if (!Number.isFinite(delta) || delta <= 0) return null;
  const mins = Math.round(delta / 60);
  if (mins < 60) return `expires in ${Math.max(1, mins)}m`;
  const hours = Math.round(mins / 60);
  if (hours < 48) return `expires in ${hours}h`;
  return `expires in ${Math.round(hours / 24)}d`;
}

/**
 * Normalized summary of banked subscription resets on a usage payload; null when
 * none are available. Spec: shared/orb-spec/fixtures/subscription-resets.json.
 */
export function subscriptionResetSummary(u?: Pick<ProviderUsage, "subscription_resets">, nowSec = Date.now() / 1000): SubscriptionResetSummary | null {
  const resets = u?.subscription_resets;
  const count = resets?.available_count ?? 0;
  if (!resets || !Number.isFinite(count) || count <= 0) return null;
  const availableCount = Math.floor(count);
  const usableNow = Boolean(resets.usable_now);
  const grants = Array.isArray(resets.grants) ? resets.grants : [];
  const primary = grants.find(g => g.usable_now) ?? grants[0];
  const parts: string[] = [];
  if (primary?.clears?.length) parts.push(`Clears ${joinNames(primary.clears)}`);
  const expiry = primary?.expires_at ?? grants.map(g => g.expires_at).find((t): t is number => typeof t === "number" && t > nowSec);
  if (expiry != null) {
    const expText = formatExpirySpan(expiry, nowSec);
    if (expText) parts.push(expText);
  }
  if (!usableNow) {
    const reason = (resets.unavailable_reason || primary?.unavailable_reason || "").trim();
    if (reason) parts.push(reason);
  }
  return {
    availableCount,
    usableNow,
    badge: availableCount === 1 ? "1 reset available" : `${availableCount} resets available`,
    detail: parts.join(" · "),
    grants,
  };
}

export function usableSubscriptionReset(u?: Pick<ProviderUsage, "subscription_resets">, nowSec = Date.now() / 1000): SubscriptionResetSummary | null {
  const s = subscriptionResetSummary(u, nowSec);
  return s?.usableNow ? s : null;
}

export function formatResetGrantOption(g: SubscriptionResetGrant, nowSec = Date.now() / 1000): string {
  const parts = [g.label || "Usage limit reset"];
  if (g.clears?.length) parts.push(`clears ${joinNames(g.clears)}`);
  if (g.resets_left > 1) parts.push(`${g.resets_left} left`);
  if (g.expires_at != null) {
    const exp = formatExpirySpan(g.expires_at, nowSec);
    if (exp) parts.push(exp);
  }
  return parts.join(" · ");
}

import { orbUsageLimitBadge } from "./orbKernel";

export type UsageLimitStatus = { tone: "warning" | "error"; label: string };

const CLAIM_WINDOWS: Record<string, { label: string; key?: "unified_5h_utilization" | "unified_7d_utilization" }> = {
  five_hour: { label: "5h", key: "unified_5h_utilization" },
  seven_day: { label: "weekly", key: "unified_7d_utilization" },
  seven_day_opus: { label: "weekly Opus" },
  seven_day_sonnet: { label: "weekly Sonnet" },
};

/**
 * Anthropic unified rate-limit status as a friendly badge; null means show
 * nothing. Spec: shared/orb-spec/fixtures/usage-limit-status.json (same
 * function on iOS and Android). Never returns a raw snake_case status.
 */
export function usageLimitStatus(u: Pick<ProviderUsage, "unified_status" | "unified_reset" | "unified_representative_claim" | "unified_5h_utilization" | "unified_7d_utilization">, nowSec = Date.now() / 1000): UsageLimitStatus | null {
  const status = (u.unified_status ?? "").trim().toLowerCase();
  const claimKey = (u.unified_representative_claim ?? "").trim().toLowerCase();
  const claim = CLAIM_WINDOWS[claimKey];
  const used = claim?.key ? u[claim.key] : undefined;
  const hasUsed = typeof used === "number" && Number.isFinite(used);
  const reset = Number(u.unified_reset);
  const left = Number.isFinite(reset) && u.unified_reset != null ? reset - nowSec : NaN;
  const hasReset = Number.isFinite(left) && left > 0;
  return orbUsageLimitBadge(status, claimKey, hasUsed, hasUsed ? Math.round(used * 100) : 0, hasReset, hasReset ? left : 0);
}

/**
 * Organization ids that more than one Anthropic account reports. Accounts in
 * the same organization share one unified limit, so their identical numbers
 * are labelled "Shared organization limit" rather than looking duplicated.
 */
export function sharedAnthropicOrganizations(usages: Record<string, ProviderUsage | undefined>): Set<string> {
  const seen = new Map<string, number>();
  for (const u of Object.values(usages)) {
    const org = u?.provider_type === "anthropic" ? u.organization_id?.trim() : undefined;
    if (org) seen.set(org, (seen.get(org) ?? 0) + 1);
  }
  return new Set([...seen].filter(([, n]) => n > 1).map(([org]) => org));
}
