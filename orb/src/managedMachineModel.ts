/** Managed (boat.dev) machines: API client and presentation logic. */
import { createSignal } from "solid-js";
import { api, ApiError, connectionVersion, MANAGED_PROVISION_TIMEOUT_MS } from "./api";
import {
  formatAutoManagedTarget,
  rememberManagedMachines,
  resolveDefaultComposerMachine as resolveDefaultComposerMachineBase,
  setDefaultAutoManagedTarget,
} from "./machines/nodes";

export type ManagedState = "provisioning" | "enrolling" | "online" | "destroying" | "destroyed" | "failed" | "stopped";

export interface ManagedMachine {
  id: string;
  /** "small-a": unique among live machines. Absent on older backends. */
  name?: string | null;
  provider: string;
  provider_id: string;
  node_id: string;
  image: string;
  size: string;
  cpu: number;
  ram_gb: number;
  state: ManagedState | string;
  created_at: string;
  expires_at: string;
  destroyed_at?: string | null;
  cost_usd: number;
  usd_per_hour: number;
  owner_mission_id?: string | null;
  root_mission_id?: string | null;
  project?: string | null;
  active_mission_ids?: string[];
  /** Mission that rented it for the owner (e.g. a start_mission caller). */
  requested_by_mission_id?: string | null;
  /** "mission" | "user"; absent on legacy rows (shown as "No owner"). */
  owner_kind?: string | null;
  reason?: string | null;
  /** Earliest timestamp when the provider allows deletion (e.g. Scaleway Apple Silicon 24h lease). */
  deletable_at?: string | null;
  has_executed_job?: boolean;
  /** When the lifecycle reaper will destroy it, and the reason it will record. */
  reap_at?: string | null;
  reap_reason?: string | null;
  error?: string | null;
  ledger_closed: boolean;
  /** Set when the instance default could not take the rental and this provider did. */
  provider_fallback?: ProviderFallback | null;
  /** Seconds from the reservation to the node's first relay poll; null until ready. */
  spawn_to_ready_sec?: number | null;
  /** Present while the provider (lean.ci) holds the machine in its queue for capacity. */
  queue?: ManagedQueueWait | null;
}

export interface ProviderFallback { from: string; to: string; reason: string }

/** A spawn waiting in its provider's queue: lean.ci boots it when an engine has room.
 *  `position` and `eta_secs` are null when the provider does not report them; a
 *  `position` with a null `eta_secs` means no engine can ever fit it. */
export interface ManagedQueueWait {
  state: "waiting_for_capacity" | string;
  queued_at: string;
  waited_secs: number;
  max_wait_secs: number;
  /** Set when the request moves to Boat after this long in the queue. */
  fallback_after_secs?: number | null;
  position?: number | null;
  eta_secs?: number | null;
}

export interface ManagedSize {
  size: string;
  cpu: number;
  ram_gb: number;
  disk_gb: number;
  usd_per_hour: number;
  gpu?: string | null;
  arch?: string | null;
  min_billing_hours?: number | null;
  /** lean.ci only, from its live capabilities: `available_now`, or `waits_for_capacity`
   *  when the pool can boot this size but no engine has room now. Absent: unknown. */
  capacity?: "available_now" | "waits_for_capacity" | string | null;
}

export interface ManagedProviderAvailability {
  status: "available" | "degraded" | "saturated" | string;
  reason?: string | null;
  schedulable_vcpus?: number | null;
  schedulable_memory_mib?: number | null;
  largest_bootable_vcpus?: number | null;
  largest_bootable_memory_mib?: number | null;
  online_engines?: number | null;
  active_vms?: number | null;
  queued_spawns?: number | null;
  checked_at?: string | null;
}

export interface ManagedProviderInfo {
  provider: string;
  display_name: string;
  configured: boolean;
  enabled?: boolean;
  globally_enabled?: boolean;
  user_enabled?: boolean;
  effective_enabled?: boolean;
  credential_source?: string | null;
  key_hint?: string | null;
  availability?: ManagedProviderAvailability | null;
  supports_snapshots: boolean;
  supports_free_stop: boolean;
  supports_extend?: boolean;
  /** The instance default: used by Core when a request names no provider. */
  is_default?: boolean;
  sizes: ManagedSize[];
}

/** What `PUT /api/managed-machines/providers/:provider` stores: the switch and the sealed key. */
export interface ManagedProviderPatch {
  enabled?: boolean;
  api_key?: string;
}

export interface ManagedBudget {
  spent_today_usd: number;
  /** null: unlimited. */
  daily_cap_usd: number | null;
  active: number;
  /** null: unlimited. */
  max_concurrent: number | null;
  default_ttl_minutes: number;
  max_ttl_minutes: number;
  default_size: string;
  max_size: string;
}

/** One UTC day of spend from Core, oldest first; missions/sizes highest first. */
export interface DailySpend { day: string; usd: number; missions: { mission_id: string | null; usd: number }[]; sizes: { size: string; usd: number }[] }

/** `daily_spend` is absent on Cores that predate the spend chart. */
export interface ManagedMachinesResponse {
  machines: ManagedMachine[];
  budget: ManagedBudget;
  sizes: ManagedSize[];
  providers?: ManagedProviderInfo[];
  enabled: boolean;
  daily_spend?: DailySpend[];
}

export interface CreateManagedMachine {
  wait?: boolean;
  provider?: string;
  size?: string;
  cpu?: number;
  ram_gb?: number;
  gpu?: string;
  arch?: string;
  allow_24h_commitment?: boolean;
  ttl_minutes?: number;
  image?: string;
  reason?: string;
  owner_mission_id?: string;
}

/** `null` when the backend predates managed machines (404). */
export async function listManagedMachines(): Promise<ManagedMachinesResponse | null> {
  try {
    return await api<ManagedMachinesResponse>("/api/managed-machines");
  } catch (error) {
    if (error instanceof ApiError && (error.status === 404 || error.status === 405)) return null;
    throw error;
  }
}
const json = (body: unknown, timeoutMs?: number): RequestInit => ({
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify(body),
  ...(timeoutMs ? { signal: AbortSignal.timeout(timeoutMs) } : {}),
});
export const createManagedMachine = (body: CreateManagedMachine) => api<ManagedMachine>("/api/managed-machines", json(body, MANAGED_PROVISION_TIMEOUT_MS));
export const claimManagedMachineOwner = (id: string, owner_mission_id: string) =>
  api<ManagedMachine>(`/api/managed-machines/${encodeURIComponent(id)}/owner`, json({ owner_mission_id }));
export const destroyManagedMachine = (id: string) => api<ManagedMachine>(`/api/managed-machines/${encodeURIComponent(id)}`, { method: "DELETE" });
export const stopManagedMachine = (id: string) => api<ManagedMachine>(`/api/managed-machines/${encodeURIComponent(id)}/stop`, json({}));
export const resumeManagedMachine = (id: string) => api<ManagedMachine>(`/api/managed-machines/${encodeURIComponent(id)}/resume`, json({}, MANAGED_PROVISION_TIMEOUT_MS));

/** A named snapshot (`GET /api/managed-machines/snapshots?all=true`). */
export type ManagedSnapshot = {
  name: string; label: string; project?: string | null; source_machine_id: string; source_size: string;
  created_at: string; last_used_at?: string | null; status: "saving" | "ready" | "failed" | string;
  size_bytes?: number | null; error?: string | null; monthly_usd: number;
};
export const listManagedSnapshots = () => api<{ snapshots: ManagedSnapshot[] }>(`/api/managed-machines/snapshots?all=true`, { method: "GET" });
export const deleteManagedSnapshot = (s: Pick<ManagedSnapshot, "name" | "project">) =>
  api<{ deleted: string }>(`/api/managed-machines/snapshots/${encodeURIComponent(s.name)}${s.project ? `?project=${encodeURIComponent(s.project)}` : ""}`, { method: "DELETE" });
/** "lean-warm · lean · 3.2 GB · used 2 h ago · free" */
export function snapshotLine(s: ManagedSnapshot, now = Date.now()): string {
  const gb = s.size_bytes ? `${(s.size_bytes / 1e9).toFixed(1)} GB` : "";
  const used = s.last_used_at ? `used ${ago(Date.parse(s.last_used_at), now)}` : `saved ${ago(Date.parse(s.created_at), now)}`;
  const cost = s.monthly_usd > 0 ? `${usd(s.monthly_usd)}/month` : "included";
  return [s.project ?? "no project", gb, used, cost].filter(Boolean).join(" · ");
}
const ago = (t: number, now: number) => {
  if (!Number.isFinite(t)) return "";
  const m = Math.max(0, Math.round((now - t) / 60000));
  return m < 60 ? `${m} min ago` : m < 2880 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago`;
};
export const extendManagedMachine = (id: string, ttl_minutes: number) => api<ManagedMachine>(`/api/managed-machines/${encodeURIComponent(id)}/extend`, json({ ttl_minutes }));

export { isManagedNode } from "./machines/nodes";

/** Remote-node ids a managed machine may appear under in /api/remote-nodes. */
export const managedNodeIds = (m: Pick<ManagedMachine, "id" | "node_id">) => [...new Set([m.node_id, `managed-${m.id}`].filter(Boolean))];

export const machineName = (m: Pick<ManagedMachine, "name" | "id">) => m.name || m.id;
export const isStarting = (m: Pick<ManagedMachine, "state">) => m.state === "provisioning" || m.state === "enrolling";

/** `null` when the backend predates per-provider configuration (404). */
export async function listManagedProviders(): Promise<ManagedProviderInfo[] | null> {
  try {
    const result = await api<ManagedProviderInfo[] | { providers: ManagedProviderInfo[] }>("/api/managed-machines/providers", { method: "GET" });
    return Array.isArray(result) ? result : result.providers ?? [];
  } catch (error) {
    if (error instanceof ApiError && (error.status === 404 || error.status === 405)) return null;
    throw error;
  }
}

export const updateManagedProvider = (provider: string, body: ManagedProviderPatch) =>
  api<ManagedProviderInfo>(`/api/managed-machines/providers/${encodeURIComponent(provider)}`, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });

export const setManagedProviderPreference = (provider: string, enabled: boolean) =>
  api<{ ok: boolean; provider: string; enabled: boolean }>(
    `/api/managed-machines/providers/${encodeURIComponent(provider)}/preference`,
    {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ enabled }),
    },
  );

export const isProviderPersonallyEnabled = (
  p: Pick<ManagedProviderInfo, "provider" | "user_enabled">,
): boolean => p.user_enabled ?? p.provider === "boat";

export const isProviderGloballyEnabled = (
  p: Pick<ManagedProviderInfo, "enabled" | "globally_enabled">,
): boolean => p.globally_enabled ?? p.enabled !== false;

export const isProviderEnabled = (
  p: Pick<ManagedProviderInfo, "provider" | "enabled" | "globally_enabled" | "user_enabled" | "effective_enabled">,
): boolean => isProviderGloballyEnabled(p) && isProviderPersonallyEnabled(p) && p.effective_enabled !== false;
export const isProviderUsable = (
  p: Pick<ManagedProviderInfo, "provider" | "configured" | "enabled" | "globally_enabled" | "user_enabled" | "effective_enabled">,
): boolean => p.configured && isProviderEnabled(p);

export const credentialSourceLabel = (source?: string | null): string =>
  source === "settings" ? "Settings" : source === "bitwarden" ? "Bitwarden" : source === "environment" ? "Environment" : source || "";

export function providerStatusLine(
  p: Pick<
    ManagedProviderInfo,
    | "provider"
    | "configured"
    | "enabled"
    | "globally_enabled"
    | "user_enabled"
    | "effective_enabled"
    | "credential_source"
    | "key_hint"
    | "availability"
  >,
): string {
  if (!isProviderGloballyEnabled(p)) return p.configured ? "Disabled by admin" : "Disabled · Not configured";
  if (!isProviderPersonallyEnabled(p)) return p.configured ? "Skipped for your missions" : "Not configured";
  const enabled = isProviderEnabled(p);
  if (!p.configured) return enabled ? "Not configured" : "Disabled · Not configured";
  const cred = [credentialSourceLabel(p.credential_source), p.key_hint ?? ""].filter(Boolean).join(" ");
  const cap = enabled
    ? (p.availability?.status === "saturated" ? "At capacity" : p.availability?.status === "degraded" ? "Limited capacity" : "")
    : "";
  return [
    enabled ? "Configured" : "Disabled",
    cap,
    cred,
  ].filter(Boolean).join(" · ");
}

export const isLive = (m: Pick<ManagedMachine, "state">) => m.state !== "destroyed" && m.state !== "failed" && m.state !== "stopped";
/** Stopped: disk kept, nothing billed, resumable within the retention. */
export const isStopped = (m: Pick<ManagedMachine, "state">) => m.state === "stopped";

/** "$0.42", "$12.30", "<$0.01" for tiny non-zero amounts. */
export function usd(amount: number | null | undefined): string {
  if (amount == null || !Number.isFinite(amount)) return "—";
  if (amount > 0 && amount < 0.01) return "<$0.01";
  return `$${amount.toFixed(2)}`;
}
/** "$0.12/h"; three decimals under ten cents so cheap sizes stay distinct. */
export function usdPerHour(rate: number | null | undefined): string {
  if (rate == null || !Number.isFinite(rate)) return "—";
  return `$${rate < 0.1 && rate > 0 ? rate.toFixed(3) : rate.toFixed(2)}/h`;
}

/** Time left until `expiresAt`: "1h 05m", "4m 09s", "Expired". */
export function ttlLeft(expiresAt: string, now = Date.now()): string {
  const end = Date.parse(expiresAt);
  if (!Number.isFinite(end)) return "—";
  const s = Math.floor((end - now) / 1000);
  if (s <= 0) return "Expired";
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
  if (h > 0) return `${h}h ${String(m).padStart(2, "0")}m`;
  return `${m}m ${String(sec).padStart(2, "0")}s`;
}
/** Under ten minutes left: the countdown is highlighted. */
export const ttlUrgent = (expiresAt: string, now = Date.now()) => {
  const left = Date.parse(expiresAt) - now;
  return Number.isFinite(left) && left < 10 * 60_000;
};

/** "30 min", "1 h", "1 h 30 min". */
export function minutesLabel(minutes: number): string {
  const h = Math.floor(minutes / 60), m = minutes % 60;
  return h && m ? `${h} h ${m} min` : h ? `${h} h` : `${m} min`;
}

/** Cost so far, extrapolated between polls so it ticks with the countdown. */
export function liveCost(m: Pick<ManagedMachine, "cost_usd" | "usd_per_hour" | "state" | "expires_at">, fetchedAt: number, now = Date.now()): number {
  if (m.state !== "online" && m.state !== "ready" && m.state !== "enrolling" && m.state !== "provisioning") return m.cost_usd;
  const expires = Date.parse(m.expires_at);
  if (!Number.isFinite(expires)) return m.cost_usd;
  const until = Math.min(now, expires);
  return m.cost_usd + Math.max(0, until - fetchedAt) / 3_600_000 * m.usd_per_hour;
}

export const estimateCost = (usdPerHourRate: number, ttlMinutes: number) => usdPerHourRate * ttlMinutes / 60;

export const stateLabel = (s: string) =>
  s === "provisioning" || s === "enrolling" ? "Starting…" : s === "online" || s === "ready" ? "Online"
  : s === "destroying" ? "Destroying…" : s === "destroyed" ? "Destroyed" : s === "failed" ? "Failed" : s === "stopped" ? "Stopped" : s;

export const sizeSpec = (s: Pick<ManagedSize, "cpu" | "ram_gb"> & { disk_gb?: number; gpu?: string | null; arch?: string | null }) =>
  [
    `${s.cpu} vCPU · ${s.ram_gb} GB`,
    s.gpu ? s.gpu : "",
    s.arch && s.arch !== "x86_64" ? s.arch : "",
    s.disk_gb != null && s.disk_gb > 0 ? `${s.disk_gb} GB disk` : "",
  ].filter(Boolean).join(" · ");

export const providerLabel = (provider?: string | null): string => {
  const key = (provider ?? "boat").toLowerCase();
  if (key === "boat") return "boat.dev";
  if (key === "leanci") return "lean.ci";
  if (key === "hetzner") return "Hetzner";
  if (key === "vastai") return "Vast.ai";
  if (key === "scaleway") return "Scaleway";
  if (key === "colab" || key === "google-colab") return "Google Colab";
  return provider || "boat.dev";
};

export const MANAGED_GROUP_PREVIEW_LIMIT = 5;

export interface ManagedProviderGroup<M = ManagedMachine> {
  provider: string;
  label: string;
  machines: M[];
}

export const machineProviderKey = (provider?: string | null): string => {
  const key = (provider ?? "").trim().toLowerCase();
  return key || "boat";
};

export function providerDisplayLabel(
  provider?: string | null,
  providers?: readonly Pick<ManagedProviderInfo, "provider" | "display_name">[],
): string {
  const key = machineProviderKey(provider);
  const found = providers?.find(p => machineProviderKey(p.provider) === key)?.display_name?.trim();
  return found || providerLabel(key);
}

/** Group machines by cloud provider in canonical provider order, omitting empty providers. */
export function groupMachinesByProvider<M extends Pick<ManagedMachine, "provider">>(
  machines: readonly M[],
  providers?: readonly Pick<ManagedProviderInfo, "provider" | "display_name">[],
): ManagedProviderGroup<M>[] {
  const buckets = new Map<string, M[]>();
  for (const m of machines) {
    const key = machineProviderKey(m.provider);
    const list = buckets.get(key);
    if (list) list.push(m);
    else buckets.set(key, [m]);
  }
  const order: string[] = [];
  const push = (raw?: string | null) => {
    const key = machineProviderKey(raw);
    if (!order.includes(key)) order.push(key);
  };
  for (const p of providers ?? []) push(p.provider);
  for (const p of ["boat", "leanci", "hetzner", "vastai", "scaleway", "colab"]) push(p);
  for (const key of buckets.keys()) push(key);
  return order
    .filter(key => (buckets.get(key)?.length ?? 0) > 0)
    .map(key => ({
      provider: key,
      label: providerDisplayLabel(key, providers),
      machines: buckets.get(key)!,
    }));
}

/** Compact header summary for a provider's machines: "16 running · $3.12/h", "2 stopped", "1 machine". */
export function providerGroupSummary(machines: readonly Pick<ManagedMachine, "state" | "usd_per_hour">[]): string {
  const running = machines.filter(isLive);
  const rate = machines
    .filter(m => m.state === "online" || m.state === "ready" || m.state === "provisioning" || m.state === "enrolling")
    .reduce((sum, m) => sum + m.usd_per_hour, 0);
  if (running.length > 0) {
    return `${running.length} running${rate > 0 ? ` · ${usdPerHour(rate)}` : ""}`;
  }
  const stoppedCount = machines.filter(isStopped).length;
  if (stoppedCount > 0 && stoppedCount === machines.length) {
    return `${stoppedCount} stopped`;
  }
  return `${machines.length} ${machines.length === 1 ? "machine" : "machines"}`;
}

/** Active machines, stopped (resumable) machines, and the missions using either. */
export interface MachineCounts { active: number; stopped: number; missions: number }
export function machineCounts(machines: readonly Pick<ManagedMachine, "state" | "owner_mission_id" | "active_mission_ids">[]): MachineCounts {
  const missions = new Set<string>();
  let active = 0, stopped = 0;
  for (const m of machines) {
    if (isLive(m)) active++;
    else if (isStopped(m)) stopped++;
    else continue;
    if (m.owner_mission_id) missions.add(m.owner_mission_id);
    for (const id of m.active_mission_ids ?? []) if (id) missions.add(id);
  }
  return { active, stopped, missions: missions.size };
}

/** "3 active · 1 stopped · 2 missions". */
export const machineCountsLine = (c: MachineCounts) =>
  `${c.active} active · ${c.stopped} stopped · ${c.missions} ${c.missions === 1 ? "mission" : "missions"}`;

/** Why a provider was skipped: "provider_at_capacity" -> "at capacity". */
export const fallbackReasonLabel = (reason: string) => ({
  provider_at_capacity: "at capacity", default_provider_at_capacity: "at capacity",
  provider_disabled: "disabled", provider_disabled_for_user: "off for you",
  managed_provider_unavailable: "not configured", managed_spawn_rejected: "over its limit",
}[reason] ?? reason.replace(/_/g, " "));

/** "45 s", "1 min 34 s", "1 h 05 min". */
export function secondsLabel(sec: number): string {
  const s = Math.max(0, Math.round(sec));
  if (s < 60) return `${s} s`;
  if (s < 3600) return `${Math.floor(s / 60)} min${s % 60 ? ` ${s % 60} s` : ""}`;
  return `${Math.floor(s / 3600)} h ${String(Math.floor(s % 3600 / 60)).padStart(2, "0")} min`;
}

/** "Fell back from lean.ci (at capacity) · Ready in 1 min 34 s"; null when there is neither. */
export function provenanceLine(m: Pick<ManagedMachine, "provider_fallback" | "spawn_to_ready_sec">): string | null {
  const parts: string[] = [];
  if (m.provider_fallback?.from) parts.push(`Fell back from ${providerLabel(m.provider_fallback.from)} (${fallbackReasonLabel(m.provider_fallback.reason)})`);
  if (m.spawn_to_ready_sec != null) parts.push(`Ready in ${secondsLabel(m.spawn_to_ready_sec)}`);
  return parts.length ? parts.join(" · ") : null;
}

export function managedSectionTitle(providers?: readonly ManagedProviderInfo[], machines?: readonly Pick<ManagedMachine, "provider">[]): string {
  const multiConfigured = (providers ?? []).some(p => isProviderUsable(p) && p.provider !== "boat");
  const multiActive = (machines ?? []).some(m => m.provider && m.provider !== "boat");
  return multiConfigured || multiActive ? "Managed cloud" : "Managed (boat.dev)";
}

export function canStopMachine(m: Pick<ManagedMachine, "state" | "provider">, providers?: readonly ManagedProviderInfo[]): boolean {
  if (m.state !== "online" && m.state !== "ready") return false;
  const p = m.provider || "boat";
  const info = providers?.find(x => x.provider === p);
  return info ? info.supports_free_stop : p === "boat";
}

export function canExtendMachine(m: Pick<ManagedMachine, "state" | "provider">, providers?: readonly ManagedProviderInfo[]): boolean {
  if (m.state !== "online" && m.state !== "ready") return false;
  const p = m.provider || "boat";
  return providers?.find(x => x.provider === p)?.supports_extend ?? (p === "boat" || p === "colab");
}

/** "$1.20 spent today of $20.00 · 1 of 3 running"; unlimited caps drop their "of …". */
export const budgetLine = (b: ManagedBudget) =>
  `${usd(b.spent_today_usd)} spent today${b.daily_cap_usd != null ? ` of ${usd(b.daily_cap_usd)}` : ""} · ${b.active}${b.max_concurrent != null ? ` of ${b.max_concurrent}` : ""} running`;

/** Budget still available today; null when there is no daily cap. */
export const budgetLeft = (b: ManagedBudget) => b.daily_cap_usd == null ? null : b.daily_cap_usd - b.spent_today_usd;
/** A usable provider with a size that costs nothing (lean.ci): the daily spend cap never stops it. */
export const hasFreeMachines = (providers?: readonly ManagedProviderInfo[] | null) =>
  (providers ?? []).some(p => isProviderUsable(p) && p.sizes.some(s => s.usd_per_hour === 0));
/** True when a set cap stops new machines. Null caps never block, and a spent
 *  daily budget does not block while a free machine can still be created. */
export const budgetFull = (b: ManagedBudget, providers?: readonly ManagedProviderInfo[] | null) =>
  (b.max_concurrent != null && b.active >= b.max_concurrent) ||
  (b.daily_cap_usd != null && b.spent_today_usd >= b.daily_cap_usd && !hasFreeMachines(providers));
/** True when a machine's estimate does not fit what is left today. A free machine always fits. */
export const exceedsBudget = (estimate: number, remaining: number | null) =>
  remaining != null && estimate > Math.max(0, remaining);
/** Provider preselected for a new machine: the instance default when it has
 *  capacity, then boat, then any provider with capacity. */
export function initialManagedProvider(providers: readonly ManagedProviderInfo[]): string {
  const free = (p: ManagedProviderInfo) => p.availability?.status !== "saturated";
  return providers.find(p => p.is_default && free(p))?.provider
    ?? providers.find(p => p.provider === "boat" && free(p))?.provider
    ?? providers.find(free)?.provider
    ?? providers[0]?.provider
    ?? "boat";
}

/** Display name of a size: the provider's "default" size is medium. */
export const sizeLabel = (size: string) => size === "default" ? "medium" : size;
/** "4 vCPU · 8 GB RAM · 50 GB": proportional, for row secondary lines. */
export const specLine = (s: { cpu: number; ram_gb: number; disk_gb?: number | null }) =>
  [s.cpu ? `${s.cpu} vCPU` : "", s.ram_gb ? `${s.ram_gb} GB RAM` : "", s.disk_gb ? `${s.disk_gb} GB` : ""].filter(Boolean).join(" · ");
/** "21 min left", "1 h 05 min left", "Expired". */
export function ttlShort(expiresAt: string, now = Date.now()): string {
  const end = Date.parse(expiresAt);
  if (!Number.isFinite(end)) return "";
  const min = Math.ceil((end - now) / 60_000);
  if (min <= 0) return "Expired";
  if (min < 60) return `${min} min left`;
  return `${Math.floor(min / 60)} h ${String(min % 60).padStart(2, "0")} min left`;
}
/** Remaining share of the TTL window, 0..1. */
export function ttlFraction(createdAt: string, expiresAt: string, now = Date.now()): number {
  const start = Date.parse(createdAt), end = Date.parse(expiresAt);
  if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) return 0;
  return Math.min(1, Math.max(0, (end - now) / (end - start)));
}
/** "<$0.01 so far · $0.036/h". */
export const costLine = (cost: number, rate: number) => `${usd(cost)} so far · ${usdPerHour(rate)}`;

/** Machines destroyed or failed during the last 24 hours, newest first. */
export function recentMachines(machines: ManagedMachine[], now = Date.now()): ManagedMachine[] {
  return machines.filter(m => !isLive(m) && !isStopped(m)).filter(m => {
    const t = Date.parse(m.destroyed_at ?? m.created_at);
    return Number.isFinite(t) && now - t <= 86_400_000;
  }).sort((a, b) => Date.parse(b.destroyed_at ?? b.created_at) - Date.parse(a.destroyed_at ?? a.created_at));
}

/** Sizes the budget allows: up to `max_size` in the server's order. */
export function allowedSizes(sizes: ManagedSize[], maxSize?: string): ManagedSize[] {
  const cut = maxSize ? sizes.findIndex(s => s.size === maxSize) : -1;
  return cut >= 0 ? sizes.slice(0, cut + 1) : sizes;
}

/** Human message for a failed managed-machine request. */
export function managedError(error: unknown): string {
  if (!(error instanceof ApiError)) return error instanceof Error ? error.message : String(error);
  let code = "", message = "";
  try { const body = JSON.parse(error.detail); code = body?.error ?? ""; message = body?.message ?? ""; } catch { message = error.detail; }
  const prefix = code === "budget_exceeded" ? "Daily budget reached"
    : code === "quota_exceeded" ? "Machine limit reached"
    : code === "provider_at_capacity" ? "Provider at capacity"
    : code === "provider_disabled" ? "Provider disabled" : "";
  if (prefix) return message ? `${prefix}: ${message}` : `${prefix}.`;
  return message || `Request failed (${error.status})`;
}

/** Totals for the spend chart header: the window's sum, today (the last day) and the tallest bar. */
export function spendSummary(days: readonly DailySpend[]) {
  const total = days.reduce((sum, d) => sum + d.usd, 0);
  return { total, today: days.at(-1)?.usd ?? 0, max: days.reduce((m, d) => Math.max(m, d.usd), 0) };
}

/** Bar height as a 0…1 fraction of the tallest day; zero days stay at 0 (drawn as a baseline). */
export const spendFraction = (usd: number, max: number) => max > 0 && usd > 0 ? Math.max(usd / max, 0.04) : 0;

/** "Mon" for an ISO `YYYY-MM-DD` UTC day. */
export const spendWeekday = (day: string) => new Date(`${day}T00:00:00Z`).toLocaleDateString(undefined, { weekday: "short", timeZone: "UTC" });
/** "Mon 20 Oct" for an ISO `YYYY-MM-DD` UTC day. */
export const spendDayLabel = (day: string) => new Date(`${day}T00:00:00Z`).toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" });

/** The first `top` mission ids of a day (null = no mission) and how many more there are. */
export const topMissions = (d: DailySpend, top = 2) => ({ ids: d.missions.slice(0, top).map(m => m.mission_id), more: Math.max(0, d.missions.length - top) });

/** "Mon 20 Oct · $0.53 · Fix login $0.50, Mission 1a2b3c4d $0.03 +1 more". */
export function spendDayDetail(d: DailySpend, title: (missionId: string) => string | undefined, top = 2): string {
  if (d.usd <= 0) return `${spendDayLabel(d.day)} · no spend`;
  const name = (id: string | null) => id ? title(id) ?? `Mission ${id.slice(0, 8)}` : "No mission";
  const parts = d.missions.slice(0, top).map(m => `${name(m.mission_id)} ${usd(m.usd)}`);
  const { more } = topMissions(d, top);
  return `${spendDayLabel(d.day)} · ${usd(d.usd)}${parts.length ? ` · ${parts.join(", ")}` : ""}${more > 0 ? ` +${more} more` : ""}`;
}

/** Who owns a machine, for the owner chip (spec: docs/specs/managed-vm-lifecycle.md). */
export type MachineOwner = { kind: "mission"; missionId: string } | { kind: "user" } | { kind: "none" };
export function machineOwner(m: Pick<ManagedMachine, "owner_mission_id" | "owner_kind">): MachineOwner {
  if (m.owner_mission_id) return { kind: "mission", missionId: m.owner_mission_id };
  return m.owner_kind === "user" ? { kind: "user" } : { kind: "none" };
}

/** Human text for a reap reason: "owner_completed" -> "owner completed". */
export const reapReasonLabel = (reason: string) => ({
  ttl_expired: "TTL", idle_no_owner: "idle, no owner", idle_user_owned: "idle",
  working_owner_idle: "idle", owner_missing: "owner deleted",
}[reason] ?? reason.replace(/^owner_/, "owner ").replace(/_idle$/, ", idle").replace(/_/g, " "));

/** "Reaps in 4 min (owner completed)", "Reap due (owner failed)"; null when nothing is scheduled. */
export function reapLine(m: Pick<ManagedMachine, "reap_at" | "reap_reason" | "deletable_at" | "state">, now = Date.now()): string | null {
  if (!isLive(m)) return null;
  if (m.reap_reason?.startsWith("awaiting_deletable_at:")) {
    const raw = m.deletable_at ?? m.reap_at;
    const at = raw ? Date.parse(raw) : NaN;
    if (!Number.isFinite(at)) return null;
    const min = Math.ceil((at - now) / 60_000);
    if (min <= 0) return "24h lease ended · deleting";
    return min < 60 ? `Deletes when 24h lease ends in ${min} min` : `Deletes when 24h lease ends in ${Math.floor(min / 60)} h ${String(min % 60).padStart(2, "0")} min`;
  }
  if (!m.reap_at) return null;
  const at = Date.parse(m.reap_at);
  if (!Number.isFinite(at)) return null;
  const why = m.reap_reason ? ` (${reapReasonLabel(m.reap_reason)})` : "";
  const min = Math.ceil((at - now) / 60_000);
  if (min <= 0) return `Reap due${why}`;
  return min < 60 ? `Reaps in ${min} min${why}` : `Reaps in ${Math.floor(min / 60)} h ${String(min % 60).padStart(2, "0")} min${why}`;
}

export interface ManagedCatalogState {
  loaded: boolean;
  enabled: boolean;
  providers: ManagedProviderInfo[];
  budget: ManagedBudget | null;
}

const EMPTY_CATALOG: ManagedCatalogState = {
  loaded: false,
  enabled: false,
  providers: [],
  budget: null,
};

const [managedCatalog, setManagedCatalog] = createSignal<ManagedCatalogState>(EMPTY_CATALOG);
export { managedCatalog };

let catalogInFlight: Promise<void> | null = null;
let catalogVersion = -1;

export function resetManagedCatalog(): void {
  catalogInFlight = null;
  catalogVersion = -1;
  setManagedCatalog(EMPTY_CATALOG);
  setDefaultAutoManagedTarget(null);
}

export async function refreshManagedCatalog(force = false): Promise<void> {
  const version = connectionVersion();
  if (!force && catalogInFlight && catalogVersion === version) return catalogInFlight;
  catalogVersion = version;
  let run: Promise<void> | null = null;
  run = (async () => {
    try {
      const res = await listManagedMachines().catch(() => null);
      if (version !== connectionVersion()) return;
      if (!res) {
        setManagedCatalog({ loaded: true, enabled: false, providers: [], budget: null });
        setDefaultAutoManagedTarget(null);
        return;
      }
      rememberManagedMachines(res.machines ?? []);
      let providers = res.providers ?? [];
      if (!providers.length && res.enabled) {
        const fetched = await listManagedProviders().catch(() => null);
        if (version !== connectionVersion()) return;
        if (fetched?.length) {
          providers = fetched;
        } else if (res.sizes?.length) {
          providers = [{
            provider: "boat",
            display_name: "boat.dev",
            configured: true,
            enabled: true,
            supports_snapshots: true,
            supports_free_stop: true,
            sizes: res.sizes,
          }];
        }
      }
      const nextCat: ManagedCatalogState = {
        loaded: true,
        enabled: Boolean(res.enabled) || providers.some(isProviderUsable),
        providers,
        budget: res.budget ?? null,
      };
      setManagedCatalog(nextCat);
      setDefaultAutoManagedTarget(firstUsableAutoManagedTarget(nextCat));
    } finally {
      if (catalogInFlight === run) catalogInFlight = null;
    }
  })();
  catalogInFlight = run;
  return run;
}

if (typeof window !== "undefined") {
  window.addEventListener("orb:managed-providers-changed", () => { void refreshManagedCatalog(true); });
}

/** Configured + enabled cloud providers that expose at least one budget-allowed VM size. */
export function usableManagedProviders(cat: ManagedCatalogState = managedCatalog()): ManagedProviderInfo[] {
  if (!cat.enabled && !cat.providers.some(isProviderUsable)) return [];
  return cat.providers.filter(p => isProviderUsable(p) && allowedSizes(p.sizes, cat.budget?.max_size).length > 0);
}

/** Allowed sizes for a given provider in the shared catalog. */
export function providerAllowedSizes(
  provider: Pick<ManagedProviderInfo, "provider" | "sizes">,
  cat: ManagedCatalogState = managedCatalog(),
): ManagedSize[] {
  return allowedSizes(provider.sizes ?? [], cat.budget?.max_size);
}

/** First usable `auto-managed:<provider>:<size>` target in the catalog, if any. */
export function firstUsableAutoManagedTarget(
  cat: ManagedCatalogState = managedCatalog(),
): string | null {
  for (const prov of usableManagedProviders(cat)) {
    const firstSize = providerAllowedSizes(prov, cat)[0];
    if (firstSize) return formatAutoManagedTarget(prov.provider, firstSize.size);
  }
  return null;
}

/** Select the default composer machine across admin/member roles, fleet availability, and usable cloud VMs. */
export function resolveDefaultComposerMachine(opts: {
  isAdmin: boolean;
  current: string;
  explicit: boolean;
  firstNodeId: string | null | undefined;
  remoteReady: boolean;
  fleetNodes?: readonly { id: string; admin_only?: boolean | null; core_colocated?: boolean | null; labels?: readonly string[] | null }[];
  catalog?: ManagedCatalogState;
  autoManagedTarget?: string | null;
}): string {
  const autoTarget = opts.autoManagedTarget !== undefined
    ? opts.autoManagedTarget
    : firstUsableAutoManagedTarget(opts.catalog ?? managedCatalog());
  return resolveDefaultComposerMachineBase({ ...opts, autoManagedTarget: autoTarget });
}

export function findManagedSize(
  provider?: string | null,
  size?: string | null,
  cat: ManagedCatalogState = managedCatalog(),
): ManagedSize | undefined {
  if (!size) return undefined;
  const key = machineProviderKey(provider);
  const info = cat.providers.find(p => machineProviderKey(p.provider) === key);
  return info?.sizes.find(s => s.size === size);
}

export const is24hCommitmentSize = (size?: Pick<ManagedSize, "min_billing_hours"> | null): boolean =>
  (size?.min_billing_hours ?? 0) >= 24;

const waitSpan = (secs: number): string => secs < 60 ? `${Math.max(0, Math.round(secs))} s` : `${Math.round(secs / 60)} min`;

/** "Waiting for capacity · 4 min of 30 min · ETA 6 min · #2 in queue" for a queued
 *  machine; "" otherwise. The waited time counts from `queued_at`. */
export function queueLine(m: Pick<ManagedMachine, "queue">, now = Date.now()): string {
  const q = m.queue;
  if (!q) return "";
  const since = Date.parse(q.queued_at);
  const waited = Number.isFinite(since) ? Math.max(q.waited_secs, (now - since) / 1000) : q.waited_secs;
  return [
    "Waiting for capacity",
    `${waitSpan(waited)} of ${waitSpan(q.max_wait_secs)}`,
    q.eta_secs != null ? `ETA ${waitSpan(q.eta_secs)}` : q.position != null ? "can't fit on any engine" : "",
    q.position != null ? `#${q.position} in queue` : "",
    q.fallback_after_secs != null ? `Boat after ${waitSpan(q.fallback_after_secs)}` : "",
  ].filter(Boolean).join(" · ");
}

/** True when the provider lists this size but has no room for it now. Starting it
 *  waits in the provider's queue (`queue` on the machine) until an engine has room. */
export const waitsForCapacity = (s?: Pick<ManagedSize, "capacity"> | null): boolean =>
  s?.capacity === "waits_for_capacity";

export const WAITS_FOR_CAPACITY_LABEL = "Waits for capacity";
export const WAITS_FOR_CAPACITY_TITLE =
  "No engine has room for this size now. It waits in lean.ci's queue and boots when one does, up to 30 minutes by default; sizes Boat can match move to Boat after about 3 minutes when no provider was named.";

/** Compact size spec for menu submenus: "8 vCPU · 16 GB" (+ GPU/arch when present). */
export const compactSizeSpec = (s: Pick<ManagedSize, "cpu" | "ram_gb" | "gpu" | "arch">): string =>
  [
    `${s.cpu} vCPU · ${s.ram_gb} GB`,
    s.gpu ? s.gpu : "",
    s.arch && s.arch !== "x86_64" ? s.arch : "",
  ].filter(Boolean).join(" · ");
