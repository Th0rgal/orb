import { api } from "./api";

export type UsageSource = "harness" | "router";
export type CostStatus = "known" | "partial" | "unknown";

export interface UsageTotals {
  requests?: number;
  input_tokens: number;
  output_tokens: number;
  cache_creation_tokens: number;
  cache_read_tokens: number;
  reasoning_tokens?: number;
  cost_cents?: number;
  unknown_cost_requests?: number;
}

export interface ModelUsage extends UsageTotals {
  model?: string;
  key?: string | null;
  label?: string | null;
  provider?: string | null;
  source?: UsageSource;
  cost_status?: CostStatus;
}

export interface UsageGroup extends UsageTotals {
  key: string | null;
  label: string | null;
  requests: number;
  cost_status?: CostStatus;
}

export interface DayUsage extends Partial<UsageTotals> { day: string; router_requests?: number; by_caller_kind?: Record<string, number>; totals?: UsageTotals }
export interface HourUsage extends Partial<UsageTotals> { hour: string; router_requests?: number; by_caller_kind?: Record<string, number>; totals?: UsageTotals }

/** Closed caller-kind enum from Core (`docs/specs/usage-attribution.md`). */
export const CALLER_KINDS = ["mission", "subagent", "hermes", "orb_ui", "core", "script", "unknown"] as const;
export const CALLER_KIND_LABEL: Record<string, string> = {
  mission: "Mission", subagent: "Subagent", hermes: "Hermes", orb_ui: "Orb UI", core: "Core", script: "Script / API key", unknown: "Unknown",
};

export interface UsageSummary {
  window: string;
  since?: string | null;
  generated_at?: string;
  cost_status?: CostStatus;
  totals: UsageTotals;
  by_model?: ModelUsage[];
  by_provider: UsageGroup[];
  by_source?: UsageGroup[];
  by_route?: UsageGroup[];
  by_caller_kind?: UsageGroup[];
  by_purpose?: UsageGroup[];
  by_backend?: UsageGroup[];
  by_mission?: UsageGroup[];
  by_root_mission?: UsageGroup[];
  by_api_key?: UsageGroup[];
  by_account?: UsageGroup[];
  by_day?: DayUsage[];
  by_hour?: HourUsage[];
}

export interface UsageFilters {
  source?: string;
  provider?: string;
  backend?: string;
  mission?: string;
  api_key?: string;
  model?: string;
  caller_kind?: string;
}

export const USAGE_WINDOWS = [
  { value: "1h", label: "1 hour" },
  { value: "5h", label: "5 hours" },
  { value: "24h", label: "24 hours" },
  { value: "7d", label: "7 days" },
  { value: "30d", label: "30 days" },
  { value: "90d", label: "90 days" },
  { value: "all", label: "All time" },
] as const;

export function usageQuery(window: string, filters: UsageFilters = {}) {
  const params = new URLSearchParams({ window });
  for (const [key, value] of Object.entries(filters)) if (value) params.set(key, value);
  return `/api/ai/usage/summary?${params}`;
}

export const getUsageSummary = (window: string, filters: UsageFilters = {}) =>
  api<UsageSummary>(usageQuery(window, filters));

export const totalTokens = (t: Partial<UsageTotals> | undefined) =>
  (t?.input_tokens ?? 0) + (t?.output_tokens ?? 0) + (t?.cache_creation_tokens ?? 0) + (t?.cache_read_tokens ?? 0);

export function formatTokens(n: number) {
  if (n >= 1e9) return `${(n / 1e9).toFixed(n >= 1e10 ? 0 : 1)}B`;
  if (n >= 1e6) return `${(n / 1e6).toFixed(n >= 1e7 ? 0 : 1)}M`;
  if (n >= 1e3) return `${(n / 1e3).toFixed(n >= 1e4 ? 0 : 1)}K`;
  return String(n);
}

/** Cost is never shown as $0 when part of it is unpriced. */
export function formatCost(t: Pick<UsageTotals, "cost_cents" | "unknown_cost_requests" | "requests">) {
  const requests = t.requests ?? 0;
  const unknown = t.unknown_cost_requests ?? 0;
  if (requests > 0 && unknown === requests) return "Unknown";
  if (t.cost_cents == null) return "—";
  const dollars = t.cost_cents / 100;
  const text = dollars >= 100 ? `$${Math.round(dollars).toLocaleString()}` : `$${dollars.toFixed(2)}`;
  return unknown > 0 ? `${text}+` : text;
}

export function costTitle(t: UsageTotals) {
  if (!t.unknown_cost_requests) return undefined;
  return `${t.unknown_cost_requests.toLocaleString()} of ${(t.requests ?? t.unknown_cost_requests).toLocaleString()} requests use a model without a list price; their cost is not included.`;
}

export interface ChartBucket { key: string; label: string; tokens: number; cost_cents: number; requests: number; router_requests: number }

const WINDOW_HOURS: Record<string, number> = { "1h": 1, "5h": 5, "24h": 24, "7d": 168, "30d": 720, "90d": 2160 };

export function windowHours(window: string): number | null {
  if (window in WINDOW_HOURS) return WINDOW_HOURS[window];
  const m = /^(\d+)([hdw])$/.exec(window);
  if (!m) return null;
  return Number(m[1]) * (m[2] === "h" ? 1 : m[2] === "d" ? 24 : 168);
}

const pad = (n: number) => String(n).padStart(2, "0");
const hourKey = (d: Date) => `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}T${pad(d.getUTCHours())}`;
const dayKey = (d: Date) => hourKey(d).slice(0, 10);

/** Hourly buckets are available for windows up to 7 days. */
export function hourlyAvailable(window: string) {
  const hours = windowHours(window);
  return hours !== null && hours <= 168;
}

export function chartBuckets(s: UsageSummary, now = new Date(), prefer: "hour" | "day" = "hour", axis?: readonly ChartBucket[]): { granularity: "hour" | "day"; buckets: ChartBucket[] } {
  const hours = windowHours(s.window);
  const hourly = prefer === "hour" && hourlyAvailable(s.window);
  const byHour = Array.isArray(s.by_hour) ? s.by_hour : [];
  const byDay = Array.isArray(s.by_day) ? s.by_day : [];
  const rows = new Map<string, Partial<UsageTotals> & { router_requests?: number; totals?: UsageTotals }>();
  for (const r of hourly ? byHour : byDay) rows.set("hour" in r ? r.hour : r.day, r);
  // Filtered queries can start on different dates, or finish across a UTC
  // boundary. Always project them onto the aggregate response's exact keys.
  const keys = axis?.map(b => b.key) ?? [];
  if (!axis && hours === null) {
    // All-time totals have only the most recent 14 active days, newest first.
    keys.push(...Array.from(rows.keys()).sort());
  } else if (!axis && hours !== null) {
    const generated = Date.parse(s.generated_at ?? "");
    const end = Number.isFinite(generated) ? generated : now.getTime();
    const step = hourly ? 3_600_000 : 86_400_000;
    const count = hourly ? hours : Math.max(1, Math.ceil(hours / 24));
    const key = hourly ? hourKey : dayKey;
    // A rolling interval can include a partial first hour or day.
    const first = key(new Date(end - count * step));
    if (rows.has(first)) keys.push(first);
    for (let i = count - 1; i >= 0; i--) keys.push(key(new Date(end - i * step)));
  }
  const buckets = keys.map(key => {
    const r = rows.get(key);
    const t = r?.totals ?? r;
    const label = hourly ? `${key.slice(11)}:00` : key.slice(5);
    return { key, label, tokens: t ? totalTokens(t) : 0, cost_cents: t?.cost_cents ?? 0, requests: t?.requests ?? 0, router_requests: r?.router_requests ?? 0 };
  });
  return { granularity: hourly ? "hour" : "day", buckets };
}
