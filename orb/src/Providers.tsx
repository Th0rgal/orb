import { AlternativeRouterSettings } from "./AlternativeRouterSettings";
import { AccountCyberAccessSetting } from "./AccountCyberAccessSetting";
import { accountCyberAccessRule, accountCyberAccessView } from "./accountCyberAccess";
import { NativeOwnerEnrollment } from "./NativeOwnerEnrollment";
import { AccountVpnSettings } from "./AccountVpnSettings";
import { pollWhileVisible } from "./poll";
import { cacheLoad, cachePeek, cachePeekArray, cachePut } from "./pageCache";
import { swallow } from "./log";
import { AntigravityProvider } from "./AntigravityProvider";
import { ErrorToast } from "./toast";
import {CloudProviders} from './CloudProviders';
import { GOOGLE_PLAN_HARNESSES, GOOGLE_PLAN_NAMES, googlePlanPool, refreshGooglePlan } from './googleAiPlan';
import { GooglePlanChip, GooglePlanMonthlyUsage, GooglePlanSection, GooglePlanReconnect } from './GooglePlanAccount';
import { cloudAccounts } from "./cloudAgentApi";
import { ProvidersLoadingCard } from "./ProvidersSkeleton";
import {ProviderUsageChip, ProviderUsageMeter} from './ProviderUsageMeter';
import { quotaStatus, usageChips, codingPlanWindows, kimiWindows, codexWindowLabel, effectiveProviderStatus, hasProviderUsageDetails, sharedAnthropicOrganizations, subscriptionResetSummary, supportsSubscriptionReset, usageLimitStatus, usageWindows, verificationUrl } from "./providerUsage";
import { type MenuEntry } from "./Menu";
import { AccountRowFrame, EmailLabel, OAuthLoginDialog, RankBadge, RankControls, rankMenuItems, type AccountRank, type OAuthLoginDriver } from "./AccountRows";
import { ProviderLogo } from "./ProviderLogo";
import { ErrorNotice } from "./ErrorNotice";
import { SubscriptionResetDialog } from "./SubscriptionResetDialog";
import { SettingsCard, SettingsRow } from "./SettingsCard";
import { Toggle } from "./Toggle";
import { For, Show, Suspense, type JSX, createEffect, createMemo, createSignal, on, onCleanup, onMount } from "solid-js";
import * as Ic from "./icons";
import { ConfirmDialog, Dialog, DialogButton, Field } from "./Dialog";
import { canManageProvider, isCustomBaseUrlAllowed, providerWriteError, unlinkedSubscriptionMessage } from "./providerPermissions";
import {
  api,
  getApiUrl,
  connectionVersion,
  currentUser,
  getAllProviderUsage,
  getProviderUsage,
  setMistralUsageSession,
  recheckAntigravity,
  clearMistralUsageSession,
  getSubscriptionLogin,
  startProviderOAuth,
  completeProviderOAuth,
  isAdminUser,
  isConnected,
  listProviders,
  peekCachedProviders,
  setProviderEnabled,
  setProviderReserveOnly,
  setProviderUserPreference,
  setProviderAutoResetOnLimit,
  reorderProviders,
  openExternalUrl,
  startSubscriptionLogin,
  cancelSubscriptionLogin,
  submitCliProxyLoginCallback,
  type AIProvider,
  type ProviderUsage,
} from "./api";
import { formatUsdFromCents } from "./missionSharesApi";
import { nativeInvoke } from "./clientRuns";
import { clearCooldown, listHealth, type AccountHealthSnapshot } from "./routingApi";
import { applyOrder, moveAccount, orderAccounts } from "./accountOrder";
import { antigravityRowName, groupProviderAccounts, isGroupOpen, loadGroupPrefs, saveGroupPrefs, summarizeProviderGroup, toggleGroupPref, type GroupPrefs } from "./providerGroups";
import { MOZHENZHEN_PROVIDER_COPY, MOZHENZHEN_PROVIDER_URL, showProviderDirectoryHints } from "./providerDirectoryHint";

function MozhenzhenDirectoryLink() {
  return (
    <a
      href={MOZHENZHEN_PROVIDER_URL}
      target="_blank"
      rel="noopener noreferrer"
      class="p-directory-link"
      onClick={(e) => {
        e.preventDefault();
        void openExternalUrl(MOZHENZHEN_PROVIDER_URL);
      }}
    >
      {MOZHENZHEN_PROVIDER_COPY} <span class="p-directory-ext" aria-hidden="true">↗</span>
    </a>
  );
}

type AuthKind = "oauth" | "api";

type Method = { label: string; kind: AuthKind; desc: string };

type Kind = {
  id: string;
  name: string;
  methods: Method[];
};

const KINDS: Kind[] = [
  {
    id: "muse-code",
    name: "Muse Code",
    methods: [{ label: "Muse Code subscription", kind: "oauth", desc: "Meta subscription via CLIProxyAPI. Separate from Meta API billing." }],
  },
  {
    id: "anthropic",
    name: "Anthropic",
    methods: [
      { label: "Claude Pro/Max", kind: "oauth", desc: "Subscription via CLIProxyAPI. Core does not refresh this token." },
      { label: "API key", kind: "api", desc: "Direct Anthropic API key, stored by Core." },
    ],
  },
  {
    id: "openai",
    name: "OpenAI",
    methods: [
      { label: "ChatGPT Plus/Pro", kind: "oauth", desc: "Codex / ChatGPT plan via CLIProxyAPI." },
      { label: "API key", kind: "api", desc: "api.openai.com key. Separate from the ChatGPT plan." },
    ],
  },
  {
    id: "xai",
    name: "xAI",
    methods: [
      { label: "SuperGrok OAuth", kind: "oauth", desc: "grok.com login via CLIProxyAPI. Grok Build shares this account." },
      { label: "API key", kind: "api", desc: "Direct xAI API key." },
    ],
  },
  {
    id: "google",
    name: "Google",
    methods: [
      { label: "Google OAuth", kind: "oauth", desc: "Google OAuth for OpenCode, managed by Core." },
      { label: "API key", kind: "api", desc: "Google AI Studio key." },
    ],
  },
  {
    id: "kimi",
    name: "Kimi",
    methods: [{ label: "Kimi Code", kind: "oauth", desc: "Device sign-in managed by CLIProxyAPI." }],
  },
  {
    id: "github-copilot",
    name: "GitHub Copilot",
    methods: [{ label: "GitHub Copilot", kind: "oauth", desc: "OAuth subscription." }],
  },
  { id: "muse", name: "Meta Muse", methods: [{ label: "API key", kind: "api", desc: "META_API_KEY" }] },
  { id: "open-router", name: "OpenRouter", methods: [{ label: "API key", kind: "api", desc: "OPENROUTER_API_KEY" }] },
  { id: "infistar", name: "Infistar", methods: [{ label: "API key", kind: "api", desc: "INFISTAR_API_KEY" }] },
  { id: "groq", name: "Groq", methods: [{ label: "API key", kind: "api", desc: "GROQ_API_KEY" }] },
  {
    id: "mistral",
    name: "Mistral",
    methods: [
      { label: "Mistral Vibe", kind: "oauth", desc: "Mistral Vibe subscription sign-in managed by Core." },
      { label: "API key", kind: "api", desc: "MISTRAL_API_KEY" },
    ],
  },
  { id: "minimax", name: "MiniMax", methods: [{ label: "API key", kind: "api", desc: "MINIMAX_API_KEY" }] },
  { id: "zai", name: "Z.AI", methods: [{ label: "API key", kind: "api", desc: "ZHIPU_API_KEY" }] },
  { id: "custom", name: "Custom", methods: [{ label: "OpenAI-compatible", kind: "api", desc: "Base URL + key." }] },
];

type LoginOptionsSnapshot = { available: boolean; providers: { id: string; name: string }[]; reason?: string };

function fetchLoginOptions(): Promise<LoginOptionsSnapshot> {
  return api<LoginOptionsSnapshot>("/api/ai/providers/cli-proxy-login").then((res) => {
    const providers = Array.isArray(res.providers) ? [...res.providers] : [];
    if (!providers.some((p) => p.id === "mistral")) {
      providers.push({ id: "mistral", name: "Mistral Vibe" });
    }
    return { ...res, available: true, providers };
  });
}

export function Providers() {
  const initialCached = () =>
    isConnected() ? (cachePeekArray<AIProvider>("providers:list") ?? peekCachedProviders() ?? null) : null;
  const [remote, setRemote] = createSignal<AIProvider[] | null>(initialCached());
  // Router circuit-breaker state per account ("Out of credit", "Auth failed").
  const [health, setHealth] = createSignal<Record<string, AccountHealthSnapshot>>(
    isConnected() ? (cachePeek<Record<string, AccountHealthSnapshot>>("providers:health") ?? {}) : {},
  );

  const [loading, setLoading] = createSignal(false);
  const [loadError, setLoadError] = createSignal<string | null>(null);
  let request: AbortController | undefined;
  let generation = 0;
  const reloadRemote = async () => {
    request?.abort();
    const current = ++generation;
    if (!isConnected()) return;
    const version = connectionVersion();
    const controller = new AbortController();
    request = controller;
    setLoading(true);
    setLoadError(null);
    // Aborting also releases the request; a late response must never populate
    // a different backend's page or overwrite a newer refresh.
    const timer = setTimeout(() => controller.abort(), 15_000);
    const active = () => current === generation && version === connectionVersion() && isConnected();
    // Kick off health, bulk usage, login options, and cloud accounts in parallel
    // with `listProviders` so cold opens avoid a two-stage network waterfall.
    void listHealth()
      .then((list) => {
        if (active() && Array.isArray(list)) {
          const nextHealth = Object.fromEntries(list.map((h) => [h.account_id, h]));
          cachePut("providers:health", nextHealth);
          setHealth(nextHealth);
        }
      })
      .catch(() => {});
    if (cachePeek<Record<string, ProviderUsage>>("providers:usage") === undefined) {
      void cacheLoad("providers:usage", () => getAllProviderUsage("p1")).catch(() => {});
    }
    if (cachePeek<LoginOptionsSnapshot>("providers:login-options") === undefined) {
      void cacheLoad("providers:login-options", fetchLoginOptions).catch(() => {});
    }
    if (isAdminUser() && cachePeekArray("settings:cloud-accounts") === undefined) {
      void cacheLoad("settings:cloud-accounts", () => cloudAccounts()).catch(() => {});
    }
    try {
      const providers = await listProviders(controller.signal, "p0");
      if (active()) {
        cachePut("providers:list", providers);
        setRemote(providers);
      }
    } catch (error) {
      if (active()) setLoadError(controller.signal.aborted
        ? "Loading providers timed out. Check your connection and try again."
        : String(error));
    } finally {
      clearTimeout(timer);
      if (active()) setLoading(false);
    }
  };
  createEffect(() => {
    connectionVersion();
    const connected = isConnected();
    request?.abort();
    ++generation;
    setRemote(connected ? (cachePeekArray<AIProvider>("providers:list") ?? peekCachedProviders() ?? null) : null);
    setHealth(connected ? (cachePeek<Record<string, AccountHealthSnapshot>>("providers:health") ?? {}) : {});
    setLoadError(null);
    if (connected) void reloadRemote();
  });
  onCleanup(() => { ++generation; request?.abort(); });

  const live = () => (isConnected() ? remote() : null);
  return (
    <Show
      when={isConnected()}
      fallback={
        <div class="page">
          <div class="page-head"><h2>Inference</h2></div>
          <p class="s-lead">Inference accounts and API keys are configured in Core — connect in Settings → Account to see them.</p>
        </div>
      }
    >
      <Show when={live()} fallback={<div class="page">
        <div class="page-head"><h2>Inference</h2></div>
        <Show when={loading()}>
          <ProvidersLoadingCard />
        </Show>
        <Show when={!loading() && loadError()}>
          <SettingsCard>
            <SettingsRow title="Could not load providers" desc={loadError()}>
              <button type="button" class="s-btn" onClick={() => void reloadRemote()}>Retry</button>
            </SettingsRow>
          </SettingsCard>
        </Show>
        <ErrorToast title="Could not load providers" error={loadError()} background action={{ label: "Try again", run: () => reloadRemote() }} />
      </div>}>
        <LiveProviders list={live() ?? []} health={health()} onRefresh={() => { const p = reloadRemote(); window.dispatchEvent(new Event("orb:providers-refresh")); return p; }} loading={loading()} loadError={loadError()} />
      </Show>
    </Show>
  );
}


const SUBSCRIPTION_META: Record<string, { vendor: string; desc: string }> = {
  anthropic: { vendor: "Anthropic", desc: "Claude Code & OpenCode · OAuth via CLIProxyAPI" },
  openai: { vendor: "OpenAI", desc: "Codex & OpenCode · OAuth via CLIProxyAPI" },
  xai: { vendor: "xAI", desc: "Grok & OpenCode · OAuth via CLIProxyAPI" },
  kimi: { vendor: "Moonshot AI", desc: "OpenCode · Device sign-in via CLIProxyAPI" },
  antigravity: { vendor: "Google", desc: "Antigravity & Gemini models · OAuth via CLIProxyAPI" },
  mistral: { vendor: "Mistral AI", desc: "Le Chat Pro / Team · Browser sign-in" },
  "muse-code": { vendor: "Meta", desc: "Muse Code subscription · No paid API fallback" },
};

const sameList = (a: string[], b: string[]) => a.length === b.length && a.every((t, i) => t === b[i]);

/** Plan or access kind shown for an account ("Google AI Ultra", "pro", "API key"). */
function accountPlan(a: AIProvider, usage?: ProviderUsage): string | undefined {
  if (a.provider_type === "antigravity") return usage?.antigravity_plan || "Subscription account";
  if (a.provider_type === "google") return a.has_api_key && !a.has_oauth ? "API key" : "Model routing";
  const sub = usage?.codex_plan_type || usage?.xai_plan || usage?.kimi_plan || usage?.zai_plan;
  return sub ? `${sub}` : usage?.muse_plan || usage?.mistral_plan || undefined;
}

/**
 * Subscription account rows by provider type: a provider with one account
 * is its plain row, several collapse under an expandable header that counts
 * statuses and quota (`summarizeProviderGroup`). Keyed by type, so a usage
 * refresh updates the header text and leaves the rows mounted.
 */
function AccountGroups(p: { accounts: AIProvider[]; usage: Record<string, ProviderUsage>; health?: Record<string, AccountHealthSnapshot>; isOpen: (type: string, attention: boolean) => boolean; onToggle: (type: string, attention: boolean) => void; row: (a: AIProvider, group?: { plan?: string }) => JSX.Element }) {
  const groups = createMemo(() => groupProviderAccounts(p.accounts));
  const types = createMemo(() => groups().map(g => g.type), undefined, { equals: sameList });
  return (
    <For each={types()}>
      {(type) => {
        const group = () => groups().find(g => g.type === type);
        const accounts = () => group()?.accounts ?? [];
        const summary = createMemo(() => summarizeProviderGroup(accounts(), p.usage, p.health));
        // A plan every account shares ("Google AI Ultra") says nothing per row.
        const sharedPlan = createMemo(() => {
          const plans = accounts().map(a => accountPlan(a, p.usage[a.id]));
          return plans[0] && plans.every(x => x === plans[0]) ? plans[0] : undefined;
        });
        const bodyId = `p-group-${type.replace(/[^a-z0-9_-]/gi, "-")}`;
        const plans = createMemo(() => type === "antigravity" ? GOOGLE_PLAN_HARNESSES.map(h => ({
          label: GOOGLE_PLAN_NAMES[h], ...googlePlanPool(accounts(), h),
        })).filter(pool => pool.total > 0) : []);
        const attention = () => summary().attention || plans().some(pool => pool.reconnect.length > 0);
        const open = () => p.isOpen(type, attention());
        const toggle = () => p.onToggle(type, attention());
        return (
          <Show when={accounts().length > 1} fallback={<For each={accounts()}>{a => p.row(a)}</For>}>
            <div class="p-group">
              <div class="p-account-header p-group-header">
                <button type="button" class="s-row p-acc p-acc-btn p-group-head" aria-expanded={open()} aria-controls={open() ? bodyId : undefined} onClick={toggle}
                  onKeyDown={e => { if ((e.key === "ArrowRight" && !open()) || (e.key === "ArrowLeft" && open())) { e.preventDefault(); toggle(); } }}>
                  <ProviderLogo type={type} name={group()?.name} />
                  <div class="s-row-text">
                    <div class="s-row-title"><span class="p-account-name">{group()?.name}</span></div>
                    <div class="s-row-desc">
                      <span class="p-group-count">{summary().count} accounts</span>
                      <For each={summary().parts}>{part => <><span class="p-dot" aria-hidden="true">·</span><span class={`p-st p-group-st ${part.tone}`}>{part.text}</span></>}</For>
                    </div>
                  </div>
                  <Show when={summary().chips.length > 0 || plans().length > 0}>
                    <div class="p-usage compact">
                      <For each={summary().chips}>
                        {c => (
                          <span class={`p-usage-chip ${c.level}`} title={c.detail}>
                            <span class="p-usage-label">{c.label}</span>
                            <span class="p-usage-pct">{c.available} of {c.total}<span class="p-group-left"> left</span></span>
                          </span>
                        )}
                      </For>
                      <For each={plans()}>{pool =>
                        <span class={`p-usage-chip p-gplan-chip ${!pool.available ? "exhausted" : pool.reconnect.length ? "warning" : ""}`}
                          title={`${pool.available} available AI Ultra sign-ins for ${pool.label}. ${pool.reconnect.length} need to reconnect.`}>
                          <span class="p-usage-label">AI Ultra · {pool.label}</span>
                          <span class="p-usage-pct">{pool.available} of {pool.total} available</span>
                        </span>
                      }</For>
                    </div>
                  </Show>
                  <span class={`chev p-acc-chev ${open() ? "open" : ""}`} aria-hidden="true"><Ic.ChevronRight size={14} /></span>
                </button>
              </div>
              <Show when={open()}><div class="p-group-body" id={bodyId} role="group" aria-label={`${group()?.name} accounts`}><For each={accounts()}>{a => p.row(a, { get plan() { return sharedPlan(); } })}</For></div></Show>
            </div>
          </Show>
        );
      }}
    </For>
  );
}

function LiveProviders(p: { list: AIProvider[]; health?: Record<string, AccountHealthSnapshot>; onRefresh: () => void; loading?: boolean; loadError?: string | null }) {
  createEffect(on(() => p.list.some(a => a.provider_type === "antigravity") && connectionVersion(), version => {
    if (version !== false) void refreshGooglePlan();
  }));
  const [usage, setUsage] = createSignal<Record<string, ProviderUsage>>(
    cachePeek<Record<string, ProviderUsage>>("providers:usage") ?? {},
  );
  const sharedOrgs = createMemo(() => sharedAnthropicOrganizations(usage()));
  const [keyEditor, setKeyEditor] = createSignal<AIProvider | "new" | null>(null);
  const [reauth, setReauth] = createSignal<{ provider: AIProvider; hardwareKey?: boolean; markDaybreak?: boolean } | null>(null);
  const [adding, setAdding] = createSignal(false);
  const [addHardwareKey, setAddHardwareKey] = createSignal(false);
  const [loginOptions, setLoginOptions] = createSignal<{available: boolean; providers: {id: string; name: string}[]; reason?: string} | undefined>(
    cachePeek<{available: boolean; providers: {id: string; name: string}[]; reason?: string}>("providers:login-options"),
  );
  const [addType, setAddType] = createSignal("");
  const [removing, setRemoving] = createSignal<AIProvider | null>(null);
  const [removeBusy, setRemoveBusy] = createSignal(false);
  const [removeError, setRemoveError] = createSignal<string | null>(null);
  const [resetting, setResetting] = createSignal<AIProvider | null>(null);
  const [openIds, setOpenIds] = createSignal<Set<string>>(new Set());
  const setRowOpen = (id: string, nextOpen: boolean) => setOpenIds(prev => {
    const next = new Set(prev);
    if (nextOpen) next.add(id); else next.delete(id);
    return next;
  });
  const remove = async () => {
    const account = removing(); if (!account || removeBusy()) return;
    setRemoveBusy(true);
    try { await api(`/api/ai/providers/${encodeURIComponent(account.id)}`, {method: "DELETE"}); setRowOpen(account.id, false); setRemoving(null); p.onRefresh(); }
    catch (error) { setRemoveError(providerWriteError(error, "Couldn’t remove the account. Check the connection and try again.")); }
    finally { setRemoveBusy(false); }
  };
  onMount(() => {
    const version = connectionVersion();
    const cached = cachePeek<LoginOptionsSnapshot>("providers:login-options");
    if (cached !== undefined) {
      setLoginOptions(cached);
      return;
    }
    void cacheLoad("providers:login-options", fetchLoginOptions)
      .then((next) => {
        if (version === connectionVersion()) setLoginOptions(next);
      })
      .catch(() => {
        if (!loginOptions()) setLoginOptions({available: false, providers: [], reason: "Update the backend to add subscription accounts here."});
      });
  });
  // uses_oauth describes what a provider supports, not the credential in use.
  // Vibe browser sign-in provisions an API key. For Mistral, uses_oauth is
  // set by the backend's subscription marker, not by the stored secret type.
  const isKey = (a: AIProvider) => !(a.provider_type === "mistral" && a.uses_oauth)
    && ((a.has_api_key === true && a.has_oauth === false) || !a.uses_oauth);
  // A reorder shows at once; the next server list replaces it.
  const [ordered, setOrdered] = createSignal<AIProvider[] | null>(null);
  createEffect(on(() => p.list, () => setOrdered(null), { defer: true }));
  const list = () => ordered() ?? p.list;
  const oauth = () => orderAccounts(list().filter(a => !isKey(a) && a.provider_type !== "google"));
  const [groupPrefs, setGroupPrefs] = createSignal<GroupPrefs>(loadGroupPrefs(getApiUrl()));
  createEffect(on(connectionVersion, () => setGroupPrefs(loadGroupPrefs(getApiUrl())), { defer: true }));
  const groupOpen = (key: string, attention: boolean) => isGroupOpen(groupPrefs(), key, attention);
  const toggleGroup = (key: string, attention: boolean) => {
    const next = toggleGroupPref(groupPrefs(), key, attention);
    setGroupPrefs(next);
    saveGroupPrefs(getApiUrl(), next);
  };
  const modelConnections = () => list().filter(a => !isKey(a) && a.provider_type === "google");
  const keys = () => orderAccounts(list().filter(isKey));
  const [toggleError, setToggleError] = createSignal<string | null>(null);
  const reorder = (group: AIProvider[], a: AIProvider, to: number) => {
    const ids = moveAccount(group, a.id, to);
    if (!ids) return;
    const previous = ordered();
    setToggleError(null);
    setOrdered(applyOrder(list(), ids));
    void reorderProviders(ids).then(p.onRefresh, (e) => {
      setOrdered(previous);
      setToggleError(providerWriteError(e, `Could not change the order of ${a.provider_type_name || a.provider_type} accounts. The previous order is kept.`));
    });
  };
  /** Position of `a` among its provider's accounts in `group`, when there are several. */
  const rankIn = (group: () => AIProvider[], a: AIProvider): AccountRank | undefined => {
    const peers = group().filter(x => x.provider_type === a.provider_type);
    if (peers.length < 2) return undefined;
    return {
      index: peers.findIndex(x => x.id === a.id),
      count: peers.length,
      move: to => reorder(group(), a, to),
      moveFrom: (fromId, to) => {
        const source = peers.find(x => x.id === fromId);
        if (source) reorder(group(), source, to);
      },
    };
  };
  const toggle = (a: AIProvider, enabled: boolean) => {
    setToggleError(null);
    void setProviderEnabled(a.id, enabled).then(
      () => {
        p.onRefresh();
        // A disabled account has no usage in the bulk snapshot; read it as soon as it is on.
        if (enabled) void getProviderUsage(a.id, true).then(value => {
          if (!disposed) setUsage(previous => ({ ...previous, [a.id]: value }));
        }).catch(swallow("providers.usage", { provider: a.id }));
      },
      (e) => setToggleError(providerWriteError(e, `Could not ${enabled ? "enable" : "disable"} ${a.name}. Nothing changed.`)),
    );
  };
  const toggleUserPref = (a: AIProvider, enabled: boolean) => {
    setToggleError(null);
    void setProviderUserPreference(a.id, enabled).then(
      p.onRefresh,
      (e) => setToggleError(providerWriteError(e, `Could not update your preference for ${a.name}. Nothing changed.`)),
    );
  };
  const toggleAutoReset = async (a: AIProvider, autoReset: boolean) => {
    setToggleError(null);
    try {
      await setProviderAutoResetOnLimit(a.id, autoReset);
      p.onRefresh();
      return true;
    } catch (e) {
      setToggleError(providerWriteError(e, `Could not update auto-reset on ${a.name}. Nothing changed.`));
      return false;
    }
  };

  let disposed = false;
  let fetching = false;
  const refreshUsage = async (foreground = false, forceBulk = false) => {
    if (fetching) return;
    fetching = true;
    const prio = foreground ? "p1" : "p2";
    const version = connectionVersion();
    try {
      const bulk =
        (await (forceBulk || foreground
          ? getAllProviderUsage(prio)
          : cacheLoad("providers:usage", () => getAllProviderUsage(prio)))) ??
        {};
      const snapshot = { ...(cachePeek<Record<string, ProviderUsage>>("providers:usage") ?? {}), ...bulk };
      if (!disposed) {
        setUsage(prev => {
          const merged = { ...prev, ...snapshot };
          if (version === connectionVersion()) cachePut("providers:usage", merged);
          return merged;
        });
      }
      // The bulk endpoint returns its cache before starting background probes.
      // Probe only missing/stale enabled subscription accounts with bounded concurrency (4)
      // at P2 so slow upstream OAuth quota probes never occupy P1 foreground slots.
      const candidates = p.list.filter(a => {
        if (a.enabled === false) return false;
        const cached = snapshot[a.id];
        if (cached && cached.stale === false && !foreground) return false;
        const anthropicMissingQuota =
          !cached ||
          cached.stale !== false ||
          (cached.unified_5h_utilization == null &&
            cached.unified_7d_utilization == null &&
            cached.status !== "needs_reauth");
        return (
          ["kimi", "minimax", "zai", "muse-code", "mistral"].includes(a.provider_type) ||
          // Core starts an Antigravity probe in the background when the bulk snapshot lacks one.
          (a.provider_type === "antigravity" && !cached) ||
          (a.uses_oauth && (a.provider_type === "openai" || a.provider_type === "xai" || (a.provider_type === "anthropic" && anthropicMissingQuota)))
        );
      });
      let idx = 0;
      const workerCount = Math.min(4, candidates.length);
      await Promise.allSettled(
        Array.from({ length: workerCount }, async () => {
          while (!disposed && idx < candidates.length) {
            const a = candidates[idx++]!;
            try {
              const value = await getProviderUsage(a.id, false, "p2");
              if (!disposed && value && !Array.isArray(value) && typeof value.provider_type === "string") {
                setUsage(previous => {
                  const merged = { ...previous, [a.id]: value };
                  if (version === connectionVersion()) cachePut("providers:usage", merged);
                  return merged;
                });
              }
            } catch {
              // Keep existing snapshot entry if an individual account probe fails.
            }
          }
        }),
      );
    } finally { fetching = false; }
  };
  onMount(() => {
    void refreshUsage(true, false).catch(swallow("providers.usage"));
    const stop = pollWhileVisible(() => {
      if (p.list.some(a => a.provider_type === "antigravity")) void refreshGooglePlan();
      return refreshUsage(false, true);
    }, 30_000, "providers.usage");
    onCleanup(() => { disposed = true; stop(); });
  });
  createEffect(on(
    () => p.list.filter(a => a.enabled !== false).map(a => a.id).join(","),
    () => {
      const cur = usage();
      const missing = p.list.some(a => a.enabled !== false && a.uses_oauth && !cur[a.id]);
      if (missing) void refreshUsage(false, false).catch(swallow("providers.usage"));
    },
    { defer: true },
  ));

  const availableLoginProviders = () =>
    (loginOptions()?.providers ?? []).filter(x => isAdminUser() || x.id !== "mistral");
  const confirmAddSubscription = () => {
    const kind = availableLoginProviders().find(x => x.id === addType());
    if (!kind) return;
    const useHardwareKey = kind.id === "openai" && addHardwareKey();
    setAdding(false);
    setAddHardwareKey(false);
    setReauth({
      provider: {
        id: "",
        provider_type: kind.id,
        provider_type_name: kind.name,
        name: kind.name,
        enabled: true,
        uses_oauth: true,
        credential_owner: kind.id === "mistral" ? "sandboxed_sh" : "cli_proxy",
        status: { type: "needs_auth" },
      },
      hardwareKey: useHardwareKey,
      markDaybreak: useHardwareKey && isAdminUser(),
    });
  };

  return (
    <div class="page">
      <div class="page-head">
        <h2>Inference</h2>
        <button class="s-btn quiet" onClick={() => window.dispatchEvent(new CustomEvent("orb:open-page", { detail: "usage-settings" }))}>
          <Ic.UsageIcon size={13} /> Usage history
        </button>
        <button class="s-btn" disabled={p.loading} onClick={() => { void refreshUsage(true, true).catch(swallow("providers.usage")); p.onRefresh(); }}>
          <Ic.RefreshIcon size={13} /> Refresh
        </button>
      </div>
      <p class="s-lead">
        {isAdminUser()
          ? "Subscriptions, cloud connectors, and API keys on the connected Core backend."
          : "Shared inference accounts on Core. Add accounts to the shared pool and choose which ones your missions may use."}
        <Show when={currentUser()?.daily_spend_cap_cents ?? undefined}>
          {(cap) => ` · Daily cap ${formatUsdFromCents(currentUser()?.spent_today_cents ?? 0)} / ${formatUsdFromCents(cap())}`}
        </Show>
      </p>
      <ErrorToast title="Could not refresh providers" error={p.loadError} background action={{ label: "Try again", run: p.onRefresh }} />
      <ErrorToast error={toggleError()} title="Couldn’t update the provider" onDismiss={() => setToggleError(null)} />

      <section class="s-sec">
        <div class="section-row">
          <h3>Subscriptions</h3>
          <button class="s-btn sm quiet" disabled={!loginOptions()?.available || availableLoginProviders().length === 0} onClick={() => { setAddType(availableLoginProviders()[0]?.id ?? ""); setAddHardwareKey(false); setAdding(true); }}><Ic.PlusIcon size={12}/> Add subscription account</button>
        </div>
        <Show when={loginOptions()?.reason}><p class="s-row-desc">{loginOptions()?.reason}</p></Show>
        <div class="s-card">
          <AccountGroups accounts={oauth()} usage={usage()} health={p.health} isOpen={groupOpen} onToggle={toggleGroup} row={(a: AIProvider, group?: { plan?: string }) => <LiveRow a={a} group={group} open={openIds().has(a.id)} onOpenChange={v => setRowOpen(a.id, v)} rank={rankIn(oauth, a)} usage={usage()[a.id]} sharedOrgs={sharedOrgs()} health={p.health?.[a.id]} onUsage={value => setUsage(previous => ({ ...previous, [a.id]: value }))} onReconnect={canManageProvider(a) ? () => setReauth({ provider: a }) : undefined} onHardwareKeySignIn={canManageProvider(a) && a.provider_type === "openai" ? () => setReauth({ provider: a, hardwareKey: true }) : undefined} onEditKey={() => setKeyEditor(a)} onRemove={canManageProvider(a) ? () => { setRemoveError(null); setRemoving(a); } : undefined} onToggle={enabled => toggle(a, enabled)} onToggleUserPref={enabled => toggleUserPref(a, enabled)} onUseReset={isAdminUser() ? () => setResetting(a) : undefined} onToggleAutoReset={autoReset => toggleAutoReset(a, autoReset)} onCyberAccessChanged={p.onRefresh} onClearCooldown={isAdminUser() ? async () => { await clearCooldown(a.id); p.onRefresh(); } : undefined} />} />
          <Show when={oauth().length === 0}>
            <div class="s-row"><div class="s-row-desc">No subscription accounts connected.</div></div>
          </Show>
        </div>
      </section>

      <Show when={modelConnections().length}>
        <section class="s-sec" aria-label="Model connections">
          <h3>Model connections</h3>
          <p class="s-row-desc p-section-description">Model access through connected credentials, separate from subscription accounts.</p>
          <div class="s-card">
            <For each={modelConnections()}>{a => <LiveRow a={a} open={openIds().has(a.id)} onOpenChange={v => setRowOpen(a.id, v)} usage={usage()[a.id]} health={p.health?.[a.id]} onReconnect={canManageProvider(a) ? () => setReauth({ provider: a }) : undefined} onEditKey={() => setKeyEditor(a)} onToggle={enabled => toggle(a, enabled)} onToggleUserPref={enabled => toggleUserPref(a, enabled)} onClearCooldown={isAdminUser() ? async () => { await clearCooldown(a.id); p.onRefresh(); } : undefined} />}</For>
          </div>
        </section>
      </Show>

      <Show when={isAdminUser()}>
        <CloudProviders />
      </Show>

      <section class="s-sec">
        <div class="section-row">
          <h3>API keys</h3>
          <button class="s-btn sm quiet" onClick={() => setKeyEditor("new")}><Ic.PlusIcon size={12}/> Add API key</button>
        </div>
        <div class="s-card">
          <For each={keys()}>
            {(a) => <LiveRow a={a} open={openIds().has(a.id)} onOpenChange={v => setRowOpen(a.id, v)} rank={rankIn(keys, a)} usage={usage()[a.id]} health={p.health?.[a.id]} onUsage={value => setUsage(previous => ({ ...previous, [a.id]: value }))} onReconnect={canManageProvider(a) ? () => setReauth({ provider: a }) : undefined} onEditKey={() => setKeyEditor(a)} onRemove={canManageProvider(a) ? () => { setRemoveError(null); setRemoving(a); } : undefined} onToggle={enabled => toggle(a, enabled)} onToggleUserPref={enabled => toggleUserPref(a, enabled)} onClearCooldown={isAdminUser() ? async () => { await clearCooldown(a.id); p.onRefresh(); } : undefined} />}
          </For>
          <Show when={keys().length === 0}>
            <div class="s-row"><div class="s-row-desc">No API keys configured.</div></div>
          </Show>
        </div>
        <Show when={showProviderDirectoryHints()}>
          <p class="p-directory-hint"><MozhenzhenDirectoryLink /></p>
        </Show>
      </section>

      <Show when={adding()}>
        <Dialog
          title="Add subscription account"
          description="Choose a subscription plan to connect in your browser. You can connect multiple accounts."
          onClose={() => setAdding(false)}
          footer={
            <>
              <DialogButton onClick={() => setAdding(false)}>Cancel</DialogButton>
              <DialogButton variant="primary" disabled={!addType()} onClick={confirmAddSubscription}>
                Continue in browser
              </DialogButton>
            </>
          }
        >
          <div class="p-sub-picker" role="radiogroup" aria-label="Subscription">
            <For each={availableLoginProviders()}>
              {(kind, idx) => {
                const selected = () => addType() === kind.id;
                const meta = () => SUBSCRIPTION_META[kind.id];
                return (
                  <button
                    type="button"
                    role="radio"
                    aria-checked={selected()}
                    autofocus={idx() === 0}
                    class={`p-sub-option ${selected() ? "selected" : ""}`}
                    onClick={() => setAddType(kind.id)}
                    onDblClick={() => {
                      setAddType(kind.id);
                      confirmAddSubscription();
                    }}
                    onKeyDown={(e) => {
                      const list = availableLoginProviders();
                      if (!list.length) return;
                      if (e.key === "ArrowDown" || e.key === "ArrowRight") {
                        e.preventDefault();
                        const next = list[(idx() + 1) % list.length];
                        if (next) setAddType(next.id);
                        (e.currentTarget.nextElementSibling as HTMLElement | null)?.focus();
                      } else if (e.key === "ArrowUp" || e.key === "ArrowLeft") {
                        e.preventDefault();
                        const prev = list[(idx() - 1 + list.length) % list.length];
                        if (prev) setAddType(prev.id);
                        (e.currentTarget.previousElementSibling as HTMLElement | null)?.focus();
                      } else if (e.key === "Enter") {
                        e.preventDefault();
                        confirmAddSubscription();
                      }
                    }}
                  >
                    <div class="p-sub-option-logo">
                      <ProviderLogo type={kind.id} name={kind.name} />
                    </div>
                    <div class="p-sub-option-text">
                      <div class="p-sub-option-title">
                        <span>{kind.name}</span>
                        <Show when={meta()?.vendor}>
                          <span class="p-sub-option-vendor">{meta()!.vendor}</span>
                        </Show>
                      </div>
                      <div class="p-sub-option-desc">
                        {meta()?.desc ?? "Browser OAuth sign-in"}
                      </div>
                    </div>
                    <span class="p-sub-option-radio" aria-hidden="true">
                      <Show when={selected()}>
                        <span class="p-sub-option-dot" />
                      </Show>
                    </span>
                  </button>
                );
              }}
            </For>
          </div>
          <Show when={addType() === "openai"}>
            <div class="p-acc-settings">
              <SettingsRow
                title="Use hardware key (YubiKey) for Daybreak"
                desc="Starts a fresh OpenAI login so your authorized hardware key authenticates the session for Daybreak."
              >
                <Toggle
                  label="Use hardware key (YubiKey) for Daybreak"
                  on={addHardwareKey()}
                  onClick={() => setAddHardwareKey(v => !v)}
                />
              </SettingsRow>
            </div>
          </Show>
        </Dialog>
      </Show>
      <Show when={removing()}>{account => <ConfirmDialog title={`Remove ${account().name}?`} description={!isKey(account()) ? "This deletes the subscription login and any independent API key saved on this provider. Running work may need another account." : "This deletes the provider and its saved API key. Running work may need another account."} action="Remove provider and credentials" destructive busy={removeBusy()} error={removeError()} onConfirm={() => void remove()} onClose={() => setRemoving(null)}/>}</Show>
      <Show when={resetting()}>{account => (
        <SubscriptionResetDialog
          provider={account()}
          usage={usage()[account().id]}
          onClose={() => setResetting(null)}
          onDone={updated => {
            setUsage(previous => ({ ...previous, [account().id]: updated }));
            setResetting(null);
            p.onRefresh();
          }}
        />
      )}</Show>
      <Show when={keyEditor()} keyed>{target => <ApiKeyDialog provider={target === "new" ? undefined : target} onClose={() => setKeyEditor(null)} onDone={() => { setKeyEditor(null); p.onRefresh(); }}/>}</Show>
      <Show when={reauth()}>
        {(target) => (
          <ReAuthDialog
            provider={target().provider}
            hardwareKey={target().hardwareKey}
            markDaybreak={target().markDaybreak}
            onClose={() => setReauth(null)}
            onDone={() => {
              const id = target().provider.id;
              setReauth(null);
              setUsage(previous => { const next = { ...previous }; delete next[id]; return next; });
              p.onRefresh();
              if (id) void getProviderUsage(id, true).then(value => {
                if (!disposed) setUsage(previous => ({ ...previous, [id]: value }));
              }).catch(swallow("providers.usage", { provider: id }));
            }}
          />
        )}
      </Show>
    </div>
  );
}

const API_KEY_HINTS: Record<string, { env: string; placeholder: string; baseUrl?: string; docsUrl?: string }> = {
  openai: { env: "OPENAI_API_KEY", placeholder: "sk-proj-…" },
  anthropic: { env: "ANTHROPIC_API_KEY", placeholder: "sk-ant-…" },
  xai: { env: "XAI_API_KEY", placeholder: "xai-…" },
  google: { env: "GEMINI_API_KEY", placeholder: "AIza…" },
  muse: { env: "META_API_KEY", placeholder: "Meta API key" },
  "open-router": { env: "OPENROUTER_API_KEY", placeholder: "sk-or-v1-…" },
  infistar: { env: "INFISTAR_API_KEY", placeholder: "sk-…", baseUrl: "https://infistar.ai/v1", docsUrl: "https://doc.infistar.ai/en" },
  groq: { env: "GROQ_API_KEY", placeholder: "gsk_…" },
  mistral: { env: "MISTRAL_API_KEY", placeholder: "Mistral API key" },
  minimax: { env: "MINIMAX_API_KEY", placeholder: "eyJ…" },
  zai: { env: "ZHIPU_API_KEY", placeholder: "Z.AI API key" },
  custom: { env: "OPENAI_API_KEY", placeholder: "sk-…" },
};

function parseOptionalCap(raw: string, min: number, max: number): number | null | "invalid" {
  const t = raw.trim();
  if (!t) return null;
  if (!/^\d+$/.test(t)) return "invalid";
  const n = Number(t);
  if (!Number.isSafeInteger(n) || n < min || n > max) return "invalid";
  return n;
}

function ApiKeyDialog(p: {provider?: AIProvider; onClose: () => void; onDone: () => void}) {
  const apiKinds = KINDS.filter(k => k.methods.some(m => m.kind === "api"));
  const canEditCredentials = () => !p.provider || (canManageProvider(p.provider) && (!p.provider.uses_oauth || p.provider.has_api_key === true));
  const canEditBaseUrl = () => type() === "custom" && (!p.provider || canManageProvider(p.provider));
  const [type, setType] = createSignal(p.provider?.provider_type ?? "openai");
  const [name, setName] = createSignal(p.provider?.name ?? "");
  const [secret, setSecret] = createSignal("");
  const [url, setUrl] = createSignal(p.provider?.base_url ?? "");
  const [rpmLimit, setRpmLimit] = createSignal(p.provider?.rpm_limit != null ? String(p.provider.rpm_limit) : "");
  const [maxConcurrency, setMaxConcurrency] = createSignal(p.provider?.max_concurrency != null ? String(p.provider.max_concurrency) : "");
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal("");
  const version = connectionVersion();
  const selectedKind = createMemo(() => apiKinds.find(k => k.id === type()) ?? apiKinds[0]);
  const defaultName = createMemo(() => p.provider?.name || `${selectedKind()?.name ?? type()} key`);
  const effectiveName = createMemo(() => name().trim() || defaultName());
  const hint = createMemo(() => API_KEY_HINTS[type()]);
  const parsedRpm = createMemo(() => parseOptionalCap(rpmLimit(), 1, 100000));
  const parsedConcurrency = createMemo(() => parseOptionalCap(maxConcurrency(), 1, 1024));
  const capsValid = createMemo(() => parsedRpm() !== "invalid" && parsedConcurrency() !== "invalid");
  const urlValid = createMemo(() => !canEditBaseUrl() || isCustomBaseUrlAllowed(url().trim(), isAdminUser()));
  const dirty = createMemo(() =>
    (canEditCredentials() && !!secret())
    || name() !== (p.provider?.name ?? "")
    || (canEditBaseUrl() && url().trim() !== (p.provider?.base_url ?? ""))
    || rpmLimit().trim() !== (p.provider?.rpm_limit != null ? String(p.provider.rpm_limit) : "")
    || maxConcurrency().trim() !== (p.provider?.max_concurrency != null ? String(p.provider.max_concurrency) : "")
  );
  const canSave = createMemo(() =>
    !busy()
    && !!effectiveName()
    && capsValid()
    && (p.provider ? dirty() : !!secret().trim())
    && urlValid()
  );
  onCleanup(() => setSecret(""));
  const save = async () => {
    if (!canSave()) return;
    if (version !== connectionVersion()) { setError("Connection changed. Close and reopen this dialog."); return; }
    const rpm = parsedRpm();
    const conc = parsedConcurrency();
    if (rpm === "invalid" || conc === "invalid") return;
    setBusy(true); setError("");
    try {
      const payload = p.provider
        ? {
            name: effectiveName(),
            ...(canEditCredentials() && secret().trim() ? { api_key: secret().trim() } : {}),
            ...(canEditBaseUrl() ? { base_url: url().trim() || null } : {}),
            ...(rpm != null || p.provider.rpm_limit != null ? { rpm_limit: rpm } : {}),
            ...(conc != null || p.provider.max_concurrency != null ? { max_concurrency: conc } : {}),
          }
        : {
            provider_type: type(),
            name: effectiveName(),
            api_key: secret().trim(),
            ...(type() === "custom" ? { base_url: url().trim() } : {}),
            ...(rpm != null ? { rpm_limit: rpm } : {}),
            ...(conc != null ? { max_concurrency: conc } : {}),
          };
      await api(`/api/ai/providers${p.provider ? `/${encodeURIComponent(p.provider.id)}` : ""}`, {
        method: p.provider ? "PUT" : "POST", headers: {"Content-Type":"application/json"},
        body: JSON.stringify(payload),
      });
      setSecret(""); if (version === connectionVersion()) p.onDone();
    } catch (e) { setError(providerWriteError(e, "Couldn’t save the provider settings. Check the connection and try again.")); }
    finally { setBusy(false); }
  };
  return <Dialog title={p.provider ? (canEditCredentials() ? "Edit API key" : "Edit provider settings") : "Add API key"} dirty={dirty()} description={p.provider ? (canEditCredentials() ? `Update the key or router pacing limits stored for ${p.provider.name}.` : `Update the label or router pacing limits stored for ${p.provider.name}.`) : "Choose a provider and enter an API key to store on the connected backend."} busy={busy()} onClose={p.onClose}
    footer={requestClose => <><DialogButton disabled={busy()} onClick={requestClose}>Cancel</DialogButton><DialogButton variant="primary" disabled={!canSave()} onClick={() => void save()}>{busy() ? "Saving…" : "Save"}</DialogButton></>}>
    <Show when={!p.provider}>
      <div class="field">
        <span>Provider</span>
        <div class="p-key-picker" role="radiogroup" aria-label="Provider">
          <For each={apiKinds}>
            {(k) => {
              const selected = () => type() === k.id;
              return (
                <button
                  type="button"
                  role="radio"
                  aria-checked={selected()}
                  class={`p-key-option ${selected() ? "selected" : ""}`}
                  onClick={() => setType(k.id)}
                >
                  <span class="p-key-option-logo">
                    <ProviderLogo type={k.id} name={k.name} />
                  </span>
                  <span class="p-key-option-name">{k.name}</span>
                </button>
              );
            }}
          </For>
        </div>
        <select class="s-input sr-only" aria-label="Provider select" tabindex={-1} value={type()} onChange={e=>setType(e.currentTarget.value)}>
          <For each={apiKinds}>{k=><option value={k.id}>{k.name}</option>}</For>
        </select>
      </div>
    </Show>
    <div class="p-key-fields">
      <Field label="Account label">
        <input class="s-input" value={name()} onInput={e=>setName(e.currentTarget.value)} placeholder={defaultName()} />
      </Field>
      <Show when={canEditBaseUrl()}>
        <Field label="Base URL">
          <input class="s-input" type="url" value={url()} onInput={e=>setUrl(e.currentTarget.value)} placeholder="https://api.example.com/v1" />
        </Field>
      </Show>
      <Show when={!canEditBaseUrl() && hint()?.baseUrl}>
        <p class="s-row-desc" data-testid="preset-endpoint-hint">
          Endpoint: <code>{p.provider?.base_url?.trim() || hint()!.baseUrl}</code>
          <Show when={hint()?.docsUrl}>
            {" · "}
            <a
              href={hint()!.docsUrl}
              target="_blank"
              rel="noopener noreferrer"
              class="p-directory-link"
              onClick={(e) => {
                e.preventDefault();
                void openExternalUrl(hint()!.docsUrl!);
              }}
            >
              Docs <span class="p-directory-ext" aria-hidden="true">↗</span>
            </a>
          </Show>
        </p>
      </Show>
      <Show when={canEditCredentials()}>
        <div class="field">
          <div class="p-key-field-head">
            <span>{p.provider ? "New API key (optional)" : "API key"}</span>
            <Show when={hint()?.env}><code class="p-key-env">{hint()!.env}</code></Show>
          </div>
          <input class="s-input p-key-secret" type="password" autocomplete="new-password" autocapitalize="off" autocorrect="off" spellcheck={false} placeholder={p.provider ? "Leave blank to keep existing key" : (hint()?.placeholder ?? "Enter API key…")} value={secret()} onInput={e=>setSecret(e.currentTarget.value)} onKeyDown={e => { if (e.key === "Enter" && !e.isComposing) { e.preventDefault(); void save(); } }} />
        </div>
      </Show>
      <Field label="Requests / min limit (optional)">
        <input class="s-input" inputMode="numeric" value={rpmLimit()} onInput={e=>setRpmLimit(e.currentTarget.value)} placeholder="e.g. 300" />
      </Field>
      <Field label="Max concurrent requests (optional)">
        <input class="s-input" inputMode="numeric" value={maxConcurrency()} onInput={e=>setMaxConcurrency(e.currentTarget.value)} placeholder="e.g. 10" />
      </Field>
    </div>
    <p class="s-row-desc p-key-foot-note">
      {p.provider ? (canEditCredentials() ? "Leave the key blank to update limits or label without rotating credentials. Saved keys are never displayed." : "Update the label or router pacing limits for this shared account.") : "Encrypted at rest on the connected backend and never shown again."}
      <Show when={!p.provider && showProviderDirectoryHints()}>
        {" · "}
        <MozhenzhenDirectoryLink />
      </Show>
    </p>
    <Show when={canEditBaseUrl() && url().trim() && !urlValid()}><p role="alert" class="inline-error">{isAdminUser() ? "Base URL must start with http:// or https://." : "Members can set a base URL only to a public https:// address."}</p></Show>
    <Show when={!capsValid()}><p role="alert" class="inline-error">RPM limit (1–100000) and max concurrency (1–1024) must be whole numbers when set.</p></Show>
    <Show when={error()}><p role="alert" class="inline-error">{error()}</p></Show>
  </Dialog>;
}

const LEGACY_OAUTH_TYPES = new Set(["anthropic", "openai", "google"]);
const reconnectable = (a: AIProvider) => cliProxyReconnectable(a) || (isAdminUser() && ((a.provider_type === "mistral" && a.uses_oauth) || (a.uses_oauth && a.credential_owner === "sandboxed_sh" && LEGACY_OAUTH_TYPES.has(a.provider_type))));

const CLIPROXY_LOGIN_TYPES = new Set(["anthropic", "openai", "xai", "kimi", "antigravity", "muse-code"]);

/** Reconnect via CLIProxyAPI when the backend says so; fall back to the
 * type allowlist for backends that predate the credential_owner field. */
function cliProxyReconnectable(a: AIProvider): boolean {
  if (!a.uses_oauth) return false;
  if (a.credential_owner) return a.credential_owner === "cli_proxy";
  return CLIPROXY_LOGIN_TYPES.has(a.provider_type);
}

function UsageSummary(p: { usage?: ProviderUsage; extra?: JSX.Element }) {
  // Keep the account summary compact; detailed meters live in the expansion.
  // Grouped windows ("Gemini · 5h", "Gemini · Weekly") collapse to one chip
  // per group showing the tighter limit.
  const windows = createMemo(() => (p.usage && !p.usage.error ? usageChips(p.usage) : []));
  // At narrow widths only the most-used chip stays, followed by "+N".
  const top = createMemo(() => windows().reduce((best, w, i, all) => w.used > all[best].used ? i : best, 0));
  return (
    <Show when={windows().length > 0 || p.extra}>
      <div class="p-usage compact">
        <For each={windows()}>
          {(w, i) => (
            <span class={`p-usage-chip ${w.level}${i() === top() ? " top" : ""}`} title={w.detail ?? `${w.label} window: ${Math.round(w.used * 100)}% used`}>
              <span class="p-usage-label">{w.label === "7d" ? "Weekly" : w.label}</span>
              <span class="p-usage-pct">{Math.round(w.used * 100)}%</span>
            </span>
          )}
        </For>
        {p.extra}
        <Show when={windows().length > 1}><span class="p-usage-more" title={windows().map(w => `${w.label} ${Math.round(w.used * 100)}%`).join(" · ")}>+{windows().length - 1}</span></Show>
      </div>
    </Show>
  );
}

export const DAYBREAK_HARDWARE_KEY_NOTICE =
  "Insert and touch your authorized YubiKey when OpenAI prompts for MFA. If your browser skips the hardware key prompt, open the link in a private window or sign out of ChatGPT first.";

export function ReAuthDialog(p: {
  provider: AIProvider;
  hardwareKey?: boolean;
  markDaybreak?: boolean;
  onClose: () => void;
  onDone: () => void;
}) {
  // CLIProxy (and Mistral) sign-ins complete on the server, which the dialog
  // polls; the others finish only when the pasted redirect is submitted.
  const polledLogin = cliProxyReconnectable(p.provider) || p.provider.provider_type === "mistral";
  const hardwareKey = () => Boolean(p.hardwareKey && p.provider.provider_type === "openai");
  const driver: OAuthLoginDriver = polledLogin
    ? {
        start: () => startSubscriptionLogin(
          p.provider.provider_type,
          p.provider.id || undefined,
          hardwareKey() ? { hardwareKey: true, markDaybreak: p.markDaybreak } : undefined,
        ).then(s => ({ id: s.session_id, url: s.auth_url, flow: s.flow, instructions: s.instructions })),
        submit: (s, url) => submitCliProxyLoginCallback(s.id, url),
        poll: s => getSubscriptionLogin(s.id),
        cancel: s => cancelSubscriptionLogin(s.id).then(() => undefined),
        describeError: (e, step) => {
          const guidance = step === "start" ? unlinkedSubscriptionMessage(e) : undefined;
          return guidance ? { message: guidance, final: true } : { message: providerWriteError(e, e instanceof Error ? e.message : String(e)) };
        },
      }
    : {
        start: () => startProviderOAuth(p.provider.id).then(s => ({ id: p.provider.id, url: s.url, flow: s.method, instructions: s.instructions })),
        submit: (_s, url) => completeProviderOAuth(p.provider.id, url).then(() => ({ status: "completed" as const })),
        describeError: (e, step) => {
          const guidance = step === "start" ? unlinkedSubscriptionMessage(e) : undefined;
          return guidance ? { message: guidance, final: true } : { message: providerWriteError(e, e instanceof Error ? e.message : String(e)) };
        },
      };
  const title = () => {
    if (hardwareKey()) {
      return p.provider.id
        ? `Sign in with hardware key · ${p.provider.account_email || p.provider.name}`
        : `Connect ${p.provider.name} with hardware key`;
    }
    return `${p.provider.id ? "Reconnect" : "Connect"} ${p.provider.name}`;
  };
  return (
    <OAuthLoginDialog
      title={title()}
      driver={driver}
      accountEmail={p.provider.account_email ?? undefined}
      notice={hardwareKey() ? DAYBREAK_HARDWARE_KEY_NOTICE : undefined}
      pasteLabel={s => polledLogin && s.flow !== "code" ? "Redirect URL (http://localhost:…)" : "Authorization code or redirect URL"}
      pastePlaceholder={s => polledLogin && s.flow !== "code"
        ? (hardwareKey() ? "http://localhost:1455/auth/callback?code=…&state=…" : "http://localhost:54545/callback?code=…&state=…")
        : "Paste the code or full redirect URL"}
      onClose={p.onClose}
      onDone={p.onDone}
    />
  );
}

const DetailBar = ProviderUsageMeter;
const Chip = ProviderUsageChip;

/** "Gemini · 5h" windows share one heading per model group; plain labels stay ungrouped. */
function windowGroups<W extends { label: string }>(windows: W[]) {
  const groups: { name?: string; windows: W[] }[] = [];
  for (const w of windows) {
    const [name, window] = w.label.includes(" · ") ? w.label.split(" · ", 2) : [undefined, w.label];
    const last = groups[groups.length - 1];
    const item = { ...w, label: window };
    if (last && last.name === name) last.windows.push(item);
    else groups.push({ name, windows: [item] });
  }
  return groups;
}

function UsageDetail(p: { usage: ProviderUsage; disabled?: boolean; headerEmail?: string; planInHeader?: boolean; sharedOrg?: boolean }) {
  const u = () => p.usage;
  const type = () => u().provider_type;
  return (
    <div class="p-detail">
      <Show when={!p.disabled && u().status === "needs_reauth"}><p class="s-row-desc inline-error">Reconnect this account to check its quota and use it for new requests.</p></Show>
      <div class="p-detail-meta">
        <Show when={u().account_email && u().account_email !== p.headerEmail}><span>{u().account_email}</span></Show>
        <Show when={u().account_name}><span>{u().account_name}</span></Show>
        <Show when={u().organization}><span>{u().organization}</span></Show>
        <Show when={p.sharedOrg}><span data-testid="shared-org-limit">Shared organization limit</span></Show>
        <Show when={usageLimitStatus(u())}>
          {(s) => <span class={s().tone === "error" ? "c-red" : "c-amber"} data-testid="usage-limit-status">{s().label}</span>}
        </Show>
      </div>

      <Show when={type() === "anthropic" && (u().unified_5h_utilization != null || u().unified_7d_utilization != null)}>
        <div class="provider-usage-row">
          <Show when={u().unified_5h_utilization != null}><Chip label="5h" usedPct={(u().unified_5h_utilization ?? 0) * 100} reset={u().unified_5h_reset} /></Show>
          <Show when={u().unified_7d_utilization != null}><Chip label="Weekly" usedPct={(u().unified_7d_utilization ?? 0) * 100} reset={u().unified_7d_reset} /></Show>
        </div>
      </Show>

      <Show when={type() === "openai" && u().codex_primary_used_percent != null && u().codex_primary_window_minutes !== 0}>
        <Show when={u().codex_plan_type && !p.planInHeader}>
          <div class="p-detail-meta"><span>plan: {u().codex_plan_type}</span></div>
        </Show>
        <div class="provider-usage-row">
          <Chip label={codexWindowLabel(u().codex_primary_window_minutes, "Primary window", undefined, u().codex_primary_window_label)} usedPct={u().codex_primary_used_percent ?? 0} reset={u().codex_primary_reset_at} />
          <Show when={u().codex_secondary_used_percent != null && u().codex_secondary_window_minutes !== 0}>
            <Chip label={codexWindowLabel(u().codex_secondary_window_minutes, "Secondary window", u().codex_primary_window_minutes, u().codex_secondary_window_label)} usedPct={u().codex_secondary_used_percent ?? 0} reset={u().codex_secondary_reset_at} />
          </Show>
        </div>
      </Show>
      <Show when={type() === "openai" && u().requests_limit != null}>
        <DetailBar label="Requests" usedPct={100 - ((u().requests_remaining ?? 0) / (u().requests_limit ?? 1)) * 100} reset={u().requests_reset} />
      </Show>

      <Show when={type() === "kimi"}>
        <div class="provider-usage-row"><For each={kimiWindows(u())}>{window =>
          <Chip label={window.label} usedPct={window.used_percent ?? 0} reset={window.reset_at} />
        }</For></div>
      </Show>

      <Show when={type() === "xai"}>
        <Show when={u().xai_credit_used_percent != null}>
          <DetailBar label={u().xai_credit_label || "Credits"} usedPct={u().xai_credit_used_percent ?? 0} reset={u().xai_credit_reset} />
        </Show>
        <Show when={Number.isFinite(u().xai_prepaid_usd) && u().xai_prepaid_usd! > 0}><div class="p-detail-meta"><span>Prepaid balance: ${u().xai_prepaid_usd?.toFixed(2)}</span></div></Show>
        <Show when={Number.isFinite(u().xai_on_demand_cap) && u().xai_on_demand_cap! > 0}
          fallback={<Show when={Number.isFinite(u().xai_on_demand_used) && u().xai_on_demand_used! > 0}><div class="p-detail-meta"><span>On-demand credits: {u().xai_on_demand_used} used</span></div></Show>}>
          <Show when={Number.isFinite(u().xai_on_demand_used) && u().xai_on_demand_used! >= 0}
            fallback={<div class="p-detail-meta"><span>On-demand credits: {u().xai_on_demand_cap} total · usage unavailable</span></div>}>
            <DetailBar label="On-demand credits" usedPct={u().xai_on_demand_used! / u().xai_on_demand_cap! * 100} valueText={`${u().xai_on_demand_used} / ${u().xai_on_demand_cap} used`} />
          </Show>
        </Show>
      </Show>

      <Show when={type() === "minimax" && !codingPlanWindows(u()).length && u().model_usage && (u().model_usage?.length ?? 0) > 0}>
        <For each={u().model_usage}>
          {(m) => (
            <div class="p-model">
              <div class="p-model-name">{m.model}</div>
              <DetailBar label="5h" usedPct={100 - m.interval_remaining_percent} reset={m.interval_reset} />
              <DetailBar label="Weekly" usedPct={100 - m.weekly_remaining_percent} reset={m.weekly_reset} />
            </div>
          )}
        </For>
      </Show>

      <Show when={codingPlanWindows(u()).length > 0}>
        <Show when={u().zai_plan && !p.planInHeader}>
          <div class="p-detail-meta"><span>plan: {u().zai_plan}</span></div>
        </Show>
        {/* One row per pool with every window the API returns for it. */}
        <For each={windowGroups(codingPlanWindows(u()))}>{g =>
          <div class="provider-usage-row" classList={{ "provider-usage-group": !!g.name }}>
            <Show when={g.name}><span class="provider-usage-group-title">{g.name}</span></Show>
            <For each={g.windows}>{w => <Chip label={w.label} usedPct={w.used * 100} reset={w.reset} />}</For>
            <Show when={type() === "antigravity" && g.name === "Gemini"}>
              <For each={["5h", "Weekly"].filter(label => !g.windows.some(w => w.label === label || w.label.startsWith(`${label} (`)))}>{label =>
                <span class="provider-usage-chip provider-usage-unavailable" title="This quota window is not included in the current Core usage response. It is not necessarily unused or unlimited.">
                  <span class="provider-usage-chip-label">{label}</span><span>Not reported</span>
                </span>
              }</For>
            </Show>
          </div>}</For>
        <Show when={u().zai_mcp_percentage != null}>
          <DetailBar label="MCP" usedPct={u().zai_mcp_percentage ?? 0} reset={u().zai_mcp_reset} />
        </Show>
      </Show>

      <Show when={u().usage_note}><p class="s-row-desc">{u().usage_note}</p></Show>
      <Show when={!p.disabled && u().error}>
        <p class="s-row-desc inline-error">{u().error?.replace(/\s*—\s*/g, ". ")}</p>
      </Show>
    </div>
  );
}

/** Mistral exposes the Vibe plan's monthly counter only to a signed-in
 * console session. Orb captures that session once, in its own sign-in
 * window, and hands it to Core, which then reads the counter for every client. */
function MistralUsageConnect(p: { a: AIProvider; usage?: ProviderUsage; onUsage?: (usage: ProviderUsage) => void }) {
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal<string | null>(null);
  const state = () => p.usage?.mistral_usage_session;
  // Only the AppKit shell has a console sign-in window. Linux locald returns null.
  const canSignIn = !!nativeInvoke() && /^Mac/i.test(navigator.platform);
  const connect = async () => {
    const invoke = nativeInvoke();
    if (!invoke) { void openExternalUrl("https://admin.mistral.ai/subscription"); return; }
    setBusy(true); setError(null);
    try {
      const cookie = await invoke("mistral_usage_sign_in") as string | null;
      if (!cookie) return;
      p.onUsage?.(await setMistralUsageSession(p.a.id, cookie));
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally { setBusy(false); }
  };
  const disconnect = async () => {
    setBusy(true); setError(null);
    try { p.onUsage?.(await clearMistralUsageSession(p.a.id)); }
    catch (e) { setError(e instanceof Error ? e.message : String(e)); }
    finally { setBusy(false); }
  };
  return <div class="p-detail">
    <Show when={state() !== "connected"}>
      <p class="s-row-desc">{!canSignIn
        ? "View your monthly Vibe allowance in the Mistral console."
        : state() === "expired"
        ? "The Mistral console session expired. Sign in again to keep the monthly usage up to date."
        : "Mistral shows the monthly Vibe allowance only in its console. Sign in once with the same account to show it here, on every device."}</p>
    </Show>
    <Show when={error()}><p role="alert" class="inline-error">{error()}</p></Show>
    <div class="p-acc-actions">
      <Show when={state() !== "connected"} fallback={<button class="s-btn quiet" disabled={busy()} onClick={() => void disconnect()}>Disconnect usage</button>}>
        <Show when={canSignIn}>
          <button class="s-btn" disabled={busy()} onClick={() => void connect()}>{busy() ? "Waiting for sign-in…" : state() === "expired" ? "Sign in again" : "Show monthly usage"}</button>
        </Show>
        <button class="s-btn quiet" onClick={() => void openExternalUrl("https://admin.mistral.ai/subscription")}>Open console ↗</button>
      </Show>
    </div>
  </div>;
}

function ReserveOnlySetting(p: { account: string; value: boolean; onChanged: () => void }) {
  const [override, setOverride] = createSignal<boolean | null>(null);
  const [saving, setSaving] = createSignal(false);
  const [error, setError] = createSignal("");
  createEffect(on(() => [p.account, p.value] as const, () => { setOverride(null); setError(""); }, { defer: true }));
  const checked = () => override() ?? p.value;
  const toggle = async () => {
    if (saving()) return;
    const next = !checked();
    setOverride(next);
    setSaving(true);
    setError("");
    try {
      await setProviderReserveOnly(p.account, next);
      p.onChanged();
    } catch (e) {
      setOverride(null);
      setError(providerWriteError(e, "Could not update reserve-only setting."));
    } finally {
      setSaving(false);
    }
  };
  return (
    <SettingsRow title="Reserve only" desc="Exclude from concurrency spreading; use only when all non-reserve accounts are unavailable.">
      <Toggle label="Reserve only" on={checked()} disabled={saving()} onClick={() => void toggle()} />
      <Show when={error()}><span class="s-row-desc inline-error" role="alert">{error()}</span></Show>
    </SettingsRow>
  );
}

function formatCooldownSecs(secs: number): string {
  const s = Math.max(0, Math.ceil(secs));
  if (s < 60) return `${s}s`;
  if (s < 3600) {
    const mins = Math.floor(s / 60);
    const rem = s % 60;
    return s < 600 && rem > 0 ? `${mins}m ${rem}s` : `${mins}m`;
  }
  if (s < 86400) {
    const hrs = Math.floor(s / 3600);
    const mins = Math.floor((s % 3600) / 60);
    return mins > 0 ? `${hrs}h ${mins}m` : `${hrs}h`;
  }
  const days = Math.floor(s / 86400);
  const hrs = Math.floor((s % 86400) / 3600);
  return hrs > 0 ? `${days}d ${hrs}h` : `${days}d`;
}

/** Email that truncates in the middle of the local part, keeping "@domain" readable. */
function LiveRow(p: { a: AIProvider; group?: { plan?: string }; open?: boolean; onOpenChange?: (open: boolean) => void; rank?: AccountRank; usage?: ProviderUsage; sharedOrgs?: Set<string>; health?: AccountHealthSnapshot; onUsage?: (usage: ProviderUsage) => void; onReconnect?: () => void; onHardwareKeySignIn?: () => void; onEditKey?: () => void; onRemove?: () => void; onToggle: (enabled: boolean) => void; onToggleUserPref?: (enabled: boolean) => void; onUseReset?: () => void; onToggleAutoReset?: (autoReset: boolean) => Promise<boolean>; onCyberAccessChanged?: () => void; onClearCooldown?: () => Promise<void> }) {
  const a = p.a;
  const cyberAccess = () => accountCyberAccessView(p.a.cyber_access);
  const globallyDisabled = () => a.globally_enabled === false || (a.globally_enabled === undefined && a.enabled === false);
  const userSkipped = () => a.user_enabled === false;
  const manages = () => canManageProvider(a);
  const rowDisabled = () => globallyDisabled() || (!isAdminUser() && userSkipped());
  const status = () => effectiveProviderStatus(a, p.usage, p.health);
  const liveWindows = () => p.usage ? usageWindows(p.usage) : [];
  const quota = () => p.usage ? quotaStatus(liveWindows()) : null;
  const cooldownSecs = () => Math.max(0, p.health?.cooldown_remaining_secs ?? p.health?.cooldown_secs_remaining ?? 0);
  const hasCooldown = () => cooldownSecs() > 0;
  // A cached 429 cooldown can outlive an early quota reset (e.g. live usage reports 2% used
  // while the sidecar still holds an older cooldown). Surface that as "Cooling down" instead of
  // contradicting the usage bar with "Quota exhausted".
  const quotaCooldownMismatch = () =>
    status() === "quota_exhausted" && hasCooldown() && liveWindows().length > 0 && quota()?.level !== "exhausted";
  const [clearingCooldown, setClearingCooldown] = createSignal(false);
  const [clearCooldownError, setClearCooldownError] = createSignal<string | null>(null);
  const doClearCooldown = async () => {
    if (!p.onClearCooldown || clearingCooldown()) return;
    setClearingCooldown(true);
    setClearCooldownError(null);
    try { await p.onClearCooldown(); }
    catch (e) { setClearCooldownError(providerWriteError(e, "Could not clear cooldown.")); }
    finally { setClearingCooldown(false); }
  };
  const resetSupported = () => supportsSubscriptionReset(a) && !!p.onToggleAutoReset;
  const resetInfo = createMemo(() => subscriptionResetSummary(p.usage));
  const [autoResetOverride, setAutoResetOverride] = createSignal<boolean | null>(null);
  const [autoResetSaving, setAutoResetSaving] = createSignal(false);
  createEffect(on(() => p.a.auto_reset_on_limit, () => setAutoResetOverride(null), { defer: true }));
  const autoResetOn = () => autoResetOverride() ?? !!a.auto_reset_on_limit;
  const flipAutoReset = async () => {
    if (!p.onToggleAutoReset || autoResetSaving()) return;
    const next = !autoResetOn();
    setAutoResetSaving(true);
    setAutoResetOverride(next);
    try {
      const ok = await p.onToggleAutoReset(next);
      if (!ok) setAutoResetOverride(null);
    } finally {
      setAutoResetSaving(false);
    }
  };
  // Quota severity uses the shared level colors (warning 80-99%, danger exhausted).
  const stClass = () => status() === "connected" ? "connected" : quotaCooldownMismatch() ? "warning" : ["quota_exhausted", "pool_exhausted", "out_of_credit"].includes(status()) ? "exhausted" : status() === "quota_warning" ? "warning" : ["needs_reauth", "needs_verification", "error", "auth_failed", "disabled_by_provider", "disabled", "no_plan"].includes(status()) ? "needs_reauth" : "not_configured";
  // Core's `ready` means credentials are saved, not that a live authentication probe succeeded.
  const stLabel = () => (!isAdminUser() && globallyDisabled() ? "Disabled by admin" : !isAdminUser() && userSkipped() ? "Skipped for your missions" : quotaCooldownMismatch() ? "Cooling down" : ({ connected: a.provider_type === "mistral" ? "Account verified" : "Connected", ready: "Configured", disabled: "Disabled", disabled_by_provider: "Disabled by provider", no_plan: "No active plan", needs_reauth: "Sign in again", needs_verification: "Verification required", quota_exhausted: quota()?.level === "exhausted" ? quota()!.label : "Quota exhausted", pool_exhausted: quota()?.label || "Quota exhausted", quota_warning: quota()?.label || "Connected", out_of_credit: "Out of credit", auth_failed: "Auth failed", needs_auth: "Needs auth", error: "Error" }[status()] ?? "Unknown"));
  // Pool names and percentages already live in the quota summary.
  const statusText = () => a.provider_type === "antigravity" && quota()
    ? ["quota_exhausted", "pool_exhausted"].includes(status()) ? "Limit reached"
      : status() === "quota_warning" ? "Near limit" : stLabel()
    : stLabel();
  const canReconnect = () => !!p.onReconnect && reconnectable(a);
  const mistralSubscription = () => isAdminUser() && a.provider_type === "mistral" && a.uses_oauth;
  const problem = () => {
    if (quotaCooldownMismatch()) {
      return `Cooling down from an earlier rate limit (${formatCooldownSecs(cooldownSecs())} remaining); live usage shows quota available.`;
    }
    const source = a.status.type;
    if (source !== status() || ["connected", "ready", "disabled", "disabled_by_provider"].includes(source)) return undefined;
    return a.status.reason || a.status.message;
  };
  const isKeyRow = () => !(a.provider_type === "mistral" && a.uses_oauth) && ((a.has_api_key === true && a.has_oauth === false) || !a.uses_oauth);
  const editLabel = () => manages() && isKeyRow() ? "Edit API key" : "Edit settings";
  const [localOpen, setLocalOpen] = createSignal(false);
  const open = () => p.open ?? localOpen();
  const setOpen = (nextOpen: boolean) => p.onOpenChange ? p.onOpenChange(nextOpen) : setLocalOpen(nextOpen);
  const needsAuth = () => ["needs_reauth", "needs_auth"].includes(status());
  const [checking, setChecking] = createSignal(false);
  const [checkError, setCheckError] = createSignal<string | null>(null);
  const verify = () => void openExternalUrl(verificationUrl(p.usage, email())).catch(e => setCheckError(String(e)));
  const checkAgain = async () => {
    setChecking(true); setCheckError(null);
    try { p.onUsage?.(await recheckAntigravity(a.id)); }
    catch (e) { setCheckError(e instanceof Error ? e.message : String(e)); }
    finally { setChecking(false); }
  };
  // A plan manager can receive Core's account_email without general provider ownership.
  // Never recover a redacted identity from an old usage snapshot or a provider name.
  const email = () => a.account_email || (a.provider_type === "antigravity" && !manages()
    ? undefined : p.usage?.account_email || a.name.match(/\(([^()]+@[^()]+)\)/)?.[1]);
  const hasUsageDetails = () => hasProviderUsageDetails(p.usage, email());
  const fullPlan = () => accountPlan(a, p.usage);
  // Inside a group the provider name is the header's and a shared plan is said once.
  const grouped = () => !!p.group;
  const plan = () => grouped() && fullPlan() === p.group?.plan ? undefined : fullPlan();
  const addedBy = () => a.created_by_username && (isAdminUser() || a.added_by_me) ? (a.added_by_me ? "Added by you" : `Added by ${a.created_by_username}`) : undefined;
  // A healthy grouped row is just its email and quota: "Connected" adds nothing there.
  const showStatus = () => a.provider_type === "mistral" || status() !== "connected" || (!plan() && !grouped());
  const hasLimits = () => a.rpm_limit != null || a.max_concurrency != null;
  const bodyMeta = () => [plan() ? undefined : fullPlan(), addedBy()].filter(Boolean).join(" · ");
  const planRowName = () => a.provider_type === "antigravity" && !email()
    ? antigravityRowName(a.name, p.rank?.index) : undefined;
  const title = () => a.provider_type === "antigravity" ? planRowName() ?? "Google Antigravity" : a.provider_type === "google" ? (a.has_api_key && !a.has_oauth ? "Gemini API" : "Gemini model access") : email() ? a.name.replace(`(${email()})`, "").trim() : a.name;
  const menuItems = (): MenuEntry[] => {
    const authItems: MenuEntry[] = [
      ...(manages() && status() === "needs_verification"
        ? [
            { kind: "item" as const, label: "Verify account", icon: Ic.ExternalIcon, onClick: verify },
            ...(isAdminUser() ? [{ kind: "item" as const, label: "Check again", icon: Ic.RefreshIcon, onClick: () => void checkAgain() }] : []),
          ]
        : []),
      ...(manages() && status() !== "needs_verification" && canReconnect()
        ? [
            { kind: "item" as const, label: needsAuth() ? "Reconnect" : "Re-authenticate", icon: Ic.RefreshIcon, onClick: p.onReconnect! },
            ...(p.onHardwareKeySignIn && a.provider_type === "openai"
              ? [{ kind: "item" as const, label: "Sign in with hardware key", icon: Ic.KeyIcon, onClick: p.onHardwareKeySignIn }]
              : []),
          ]
        : []),
      ...(p.onClearCooldown && hasCooldown()
        ? [{ kind: "item" as const, label: "Clear cooldown", icon: Ic.CheckIcon, onClick: () => void doClearCooldown() }]
        : []),
      ...(p.onEditKey
        ? [{ kind: "item" as const, label: editLabel(), icon: Ic.PencilIcon, onClick: p.onEditKey }]
        : []),
    ];
    const rankItems = rankMenuItems(p.rank);
    return [
      ...authItems,
      ...(authItems.length > 0 ? [{ kind: "sep" as const }] : []),
      ...rankItems,
      ...(rankItems.length > 0 ? [{ kind: "sep" as const }] : []),
      ...(isAdminUser() ? [{ kind: "item" as const, label: globallyDisabled() ? "Enable" : "Disable", icon: globallyDisabled() ? Ic.CheckIcon : Ic.BanIcon, onClick: () => p.onToggle(globallyDisabled()) }] : []),
      ...(p.onToggleUserPref && currentUser()
        ? [{
            kind: "item" as const,
            label: userSkipped() ? "Use for my missions" : "Skip for my missions",
            icon: userSkipped() ? Ic.CheckIcon : Ic.BanIcon,
            disabled: globallyDisabled(),
            onClick: () => p.onToggleUserPref!(userSkipped()),
          }]
        : []),
      ...(p.onRemove ? [{ kind: "sep" as const }, { kind: "item" as const, label: "Remove provider…", icon: Ic.TrashIcon, danger: true, onClick: p.onRemove }] : []),
    ];
  };
  return (
    <AccountRowFrame id={a.id} dataAttr={{ "data-provider-id": a.id }} rank={p.rank} disabled={rowDisabled()}
      open={open()} onOpenChange={setOpen} menuLabel={`Actions for ${grouped() ? planRowName() ?? a.name : a.name}`} menuItems={menuItems}
      headerExtras={<>
        <Show when={a.provider_type === "antigravity" && !open() && !rowDisabled()}>
          <GooglePlanReconnect account={a.id} email={email()} />
        </Show>
        <Show when={mistralSubscription() && !open() && p.usage?.mistral_usage_session !== "connected"}>
          <button class="s-btn quiet" aria-label="View Mistral monthly usage" onClick={() => void openExternalUrl("https://admin.mistral.ai/subscription")}>Monthly usage ↗</button>
        </Show>
      </>}
      header={<>
        <ProviderLogo type={a.provider_type} name={a.name} />
        <div class="s-row-text">
          <div class="s-row-title">
            <Show when={!grouped() || !email()}><span class="p-account-name">{title()}</span></Show>
            <Show when={email()}>{e => <EmailLabel email={e()} />}</Show>
            <Show when={p.rank}>{r => <RankBadge rank={r()} title={title()} />}</Show>
            <Show when={p.a.reserve_only}><span class="p-rank" data-testid="account-reserve-only" title="Reserve only: excluded from concurrency spreading; used only when all non-reserve accounts are unavailable.">Reserve</span></Show>
            <Show when={cyberAccess().badge}><span class="p-rank" data-testid="account-cyber-access" title={`${cyberAccess().badge} access. ${accountCyberAccessRule}`}>{cyberAccess().badge}</span></Show>
          </div>
          <Show when={showStatus() || plan() || hasLimits()}>
          <div class="s-row-desc">
            <Show when={showStatus()}><span class={`p-st ${stClass()}`} title={stLabel()}>{statusText()}</span></Show>
            <Show when={plan()}><span class="p-plan" title={plan()}><Show when={showStatus()}><span class="p-dot">·</span></Show>{plan()}</span></Show>
            <Show when={hasLimits()}>
              <span class="p-plan">
                <Show when={showStatus() || !!plan()}><span class="p-dot">·</span></Show>
                {[a.rpm_limit != null ? `${a.rpm_limit} RPM` : null, a.max_concurrency != null ? `${a.max_concurrency} concurrent` : null].filter(Boolean).join(" · ")}
              </span>
            </Show>
            <Show when={["quota_exhausted", "pool_exhausted", "quota_warning"].includes(status()) && resetInfo()}>
              {r => <span class="p-plan" data-testid="subscription-reset-hint"><span class="p-dot">·</span>{r().badge}</span>}
            </Show>
          </div>
          </Show>
        </div>
        <Show when={!open() && ((p.usage && !p.usage!.error) || a.provider_type === "antigravity")}>
          <UsageSummary
            usage={p.usage}
            extra={a.provider_type === "antigravity" ? <GooglePlanChip account={a.id} reconnectActions={!rowDisabled()} /> : undefined}
          />
        </Show>
      </>}>
          <Show when={bodyMeta()}>{m => <p class="s-row-desc p-acc-meta" data-testid="provider-added-by">{m()}</p>}</Show>
          <Show when={hasUsageDetails()}>
            <UsageDetail disabled={status() === "disabled"} usage={p.usage!} sharedOrg={!!p.usage?.organization_id && !!p.sharedOrgs?.has(p.usage.organization_id)} headerEmail={email()} planInHeader={!!plan()} />
          </Show>
          <Show when={a.provider_type === "antigravity"}>
            <GooglePlanMonthlyUsage account={a.id} />
          </Show>
          <Show when={status() === "needs_verification"}>
            <p class="s-row-desc inline-error">Google requires you to verify this account.</p>
            <div class="p-acc-actions">
              <button class="s-btn" onClick={verify}>Verify account ↗</button>
              <Show when={isAdminUser()}>
                <button class="s-btn quiet" disabled={checking()} onClick={() => void checkAgain()}>{checking() ? "Checking…" : "Check again"}</button>
              </Show>
            </div>
            <Show when={checkError()}><p class="s-row-desc inline-error">{checkError()}</p></Show>
          </Show>
          <Show when={status() === "disabled_by_provider"}>
            <p class="s-row-desc inline-error">{p.health?.disabled_by_provider_message || "The provider disabled this account. Ask the provider to restore it, then clear the account here."}</p>
          </Show>
          <Show when={status() === "out_of_credit" || status() === "auth_failed"}>
            <p class="s-row-desc inline-error">{status() === "out_of_credit"
              ? "The router got 402 / out of credit from this account and skips it."
              : "The router got 401 / 403 from this account and skips it."}{p.health?.next_probe_at ? ` Next probe ${new Date(p.health.next_probe_at).toLocaleTimeString()}.` : ""}</p>
          </Show>
          <Show when={!p.usage?.error && problem()}><p class="s-row-desc inline-error">{problem()?.replace(/\s*—\s*/g, ". ")}</p></Show>
          <Show when={p.onClearCooldown && hasCooldown()}>
            <div class="p-acc-actions">
              <button class="s-btn" disabled={clearingCooldown()} onClick={() => void doClearCooldown()}>
                {clearingCooldown() ? "Clearing…" : "Clear cooldown"}
              </button>
            </div>
            <Show when={clearCooldownError()}><p class="s-row-desc inline-error">{clearCooldownError()}</p></Show>
          </Show>
          <Show when={p.onEditKey && isKeyRow()}><div class="p-acc-actions"><button class="s-btn" onClick={p.onEditKey}>{editLabel()}</button></div></Show>
          <Show when={canReconnect() && needsAuth()}>
            <div class="p-acc-actions">
              <button class="s-btn" onClick={p.onReconnect}>
                Reconnect
              </button>
            </div>
          </Show>
          <Show when={mistralSubscription()}>
            <MistralUsageConnect a={a} usage={p.usage} onUsage={p.onUsage} />
          </Show>
          <Show when={a.provider_type === "antigravity"}>
            <GooglePlanSection account={a.id} email={email()} />
          </Show>
          <Suspense>
            <div class="p-acc-settings">
              <AccountVpnSettings account={a.id} nativeAccount={a.provider_type === "antigravity"} />
              <Show when={a.added_by_me && a.provider_type === "antigravity"}>
                <NativeOwnerEnrollment account={a.id} />
              </Show>
              <Show when={manages() && a.provider_type === "antigravity"}>
                <AlternativeRouterSettings account={a.id} />
                <ReserveOnlySetting account={a.id} value={!!p.a.reserve_only} onChanged={() => p.onCyberAccessChanged?.()} />
              </Show>
              <Show when={p.a.cyber_access}>{value =>
                <AccountCyberAccessSetting
                  account={a.id}
                  value={value()}
                  canManage={isAdminUser()}
                  onChanged={() => p.onCyberAccessChanged?.()}
                  onHardwareKeySignIn={manages() && canReconnect() && a.provider_type === "openai" ? p.onHardwareKeySignIn : undefined}
                />
              }</Show>
            </div>
          </Suspense>
          <Show when={p.rank}>{r => <RankControls rank={r()} id={a.id} name={email() ?? planRowName() ?? a.name} title={title()} />}</Show>
          <Show when={resetSupported() || resetInfo()}>
            <section class="p-native" aria-label="Subscription reset">
              <Show when={resetInfo()}>
                {r => (
                  <div class="p-native-controls">
                    <span class="s-row-desc">
                      <span class="p-reset-badge">{r().badge}</span>
                      <Show when={r().detail}>{d => <span> · {d()}</span>}</Show>
                    </span>
                    <Show when={p.onUseReset}>
                      <button
                        type="button"
                        class="s-btn"
                        disabled={!r().usableNow}
                        title={!r().usableNow ? (r().detail || "Not currently eligible for reset") : undefined}
                        onClick={() => p.onUseReset?.()}
                      >
                        Use reset…
                      </button>
                    </Show>
                  </div>
                )}
              </Show>
              <Show when={resetSupported()}>
                <div class="p-native-row">
                  <label class="p-native-managed" title="Automatically redeem a banked subscription reset when every enabled account reaches a usage limit.">
                    <span>Auto-use reset on limit</span>
                    <Toggle
                      on={autoResetOn()}
                      label={`Auto-use reset on limit for ${email() ?? a.name}`}
                      disabled={autoResetSaving()}
                      onClick={() => void flipAutoReset()}
                    />
                  </label>
                </div>
              </Show>
            </section>
          </Show>
          <Show when={a.provider_type === "antigravity"}><AntigravityProvider /></Show>
    </AccountRowFrame>
  );
}
