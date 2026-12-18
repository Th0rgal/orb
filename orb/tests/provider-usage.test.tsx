import { render, screen, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import { Providers } from "../src/Providers";
import { clearConnection, resetCurrentUserState, setConnection, type AIProvider, type ProviderUsage } from "../src/api";
import { cachePut, cacheReset } from "../src/pageCache";
import { effectiveProviderStatus, hasProviderUsageDetails, usageWindows, verificationUrl } from "../src/providerUsage";
const account = (id: string) => ({ id, provider_type: "openai", name: id, enabled: true, uses_oauth: true, credential_owner: "sandboxed_sh", status: { type: "connected" } }) as AIProvider;
const usage = (used: number) => ({ provider_type: "openai", codex_primary_used_percent: used, codex_primary_window_minutes: 10080, codex_secondary_used_percent: 0, codex_secondary_window_minutes: 0 }) as ProviderUsage;
afterEach(() => { clearConnection(); cacheReset(); vi.unstubAllGlobals(); });
it("shows both account quotas on the first visit even when the bulk cache is empty", async () => {
  setConnection("http://core.test", "test-token");
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(url.endsWith("/providers") ? [account("ben"), account("thomas")] : url.includes("/ben/usage") ? usage(45) : url.includes("/thomas/usage") ? usage(100) : {}))));
  const { container } = render(() => <Providers />);
  // Several accounts of one provider start collapsed under one row.
  await waitFor(() => expect(container.querySelector(".p-group-head")).not.toBeNull());
  (container.querySelector(".p-group-head") as HTMLButtonElement).click();
  await waitFor(() => expect(container.textContent).toContain("45%"));
  expect(container.textContent).toContain("100%");
  expect(container.textContent).toContain("Quota exhausted");
  expect(container.textContent).toContain("Weekly");
  expect(container.textContent).not.toContain("5h");
});
it("renders Core's ready subscription status as configured, not unknown or verified connected", async () => {
  setConnection("http://core.test", "test-token");
  // renderHydratedProviderJv reports saved credentials as ready, not connected.
  const ready = { ...account("saved-subscription"), status: { type: "ready", message: "Connected via OAuth" } };
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(url.endsWith("/providers") ? [ready] : {}))));
  const { container } = render(() => <Providers />);
  await waitFor(() => expect(container.querySelector(".p-st")?.textContent).toBe("Configured"));
  expect(container.querySelector(".p-st")?.getAttribute("title")).toBe("Configured");
  expect(container.textContent).not.toContain("Unknown");
  expect(effectiveProviderStatus(ready)).toBe("ready");
  expect(effectiveProviderStatus(ready, { ...usage(10), status: "needs_reauth" })).toBe("needs_reauth");
  expect(effectiveProviderStatus(ready, usage(100))).toBe("quota_exhausted");
});

it("uses actual window lengths and excludes absent zero-duration windows", () => {
  expect(usageWindows(usage(45))).toEqual([{ label: "Weekly", used: .45 }]);
  expect(usageWindows({ ...usage(45), codex_primary_window_minutes: 300 })).toEqual([{ label: "5h", used: .45 }]);
  expect(usageWindows({
    provider_type: "openai",
    codex_plan_type: "promax",
    codex_primary_used_percent: 12,
    codex_primary_window_minutes: 10080,
    codex_secondary_used_percent: 68,
    codex_secondary_window_minutes: 10080,
  })).toEqual([
    { label: "Weekly", used: .12 },
    { label: "Weekly (secondary)", used: .68 },
  ]);
  expect(usageWindows({
    provider_type: "openai",
    codex_plan_type: "promax",
    codex_primary_used_percent: 12,
    codex_primary_window_minutes: 10080,
    codex_primary_window_label: "General",
    codex_secondary_used_percent: 68,
    codex_secondary_window_minutes: 10080,
    codex_secondary_window_label: "Codex",
  })).toEqual([
    { label: "General", used: .12 },
    { label: "Codex", used: .68 },
  ]);
});
it("does not equate saved credentials with usable quota or a working login", () => {
  expect(effectiveProviderStatus(account("ben"), usage(45))).toBe("connected");
  expect(effectiveProviderStatus(account("thomas"), usage(100))).toBe("quota_exhausted");
  expect(effectiveProviderStatus(account("ben"), { ...usage(45), status: "needs_reauth" })).toBe("needs_reauth");
});
it("shows a Kimi login without an active plan as a problem, not Connected", async () => {
  setConnection("http://core.test", "test-token");
  const kimi = { ...account("kimi"), provider_type: "kimi" };
  // Core's projection of Kimi's `GET /coding/v1/usages` answering `{}`.
  const noPlan: ProviderUsage = { provider_type: "kimi", status: "no_plan", kimi_subscription_active: false, error: "Kimi Code subscription inactive" };
  expect(effectiveProviderStatus(kimi, noPlan)).toBe("no_plan");
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(url.endsWith("/providers") ? [kimi] : url.includes("/kimi/usage") ? noPlan : {}))));
  const { container } = render(() => <Providers />);
  await waitFor(() => expect(container.textContent).toContain("No active plan"));
  expect(container.textContent).not.toContain("Connected");
  expect(container.querySelector(".needs_reauth")).not.toBeNull();
});
it("shows the xAI subscription quota and plan and detects exhaustion", async () => {
  setConnection("http://core.test", "test-token");
  const xai = {...account("grok"), provider_type:"xai"};
  const quota:ProviderUsage = {provider_type:"xai",xai_plan:"SuperGrok",xai_credit_label:"Weekly",xai_credit_used_percent:42,xai_credit_reset:1900000000};
  vi.stubGlobal("fetch", vi.fn(async (url:string)=>new Response(JSON.stringify(url.endsWith("/providers")?[xai]:url.includes("/grok/usage")?quota:{}))));
  const {container}=render(()=><Providers/>);
  await waitFor(()=>expect(container.textContent).toContain("42%"));
  expect(container.textContent).toContain("SuperGrok");
  expect(usageWindows(quota)).toEqual([{label:"Weekly",used:.42}]);
  expect(effectiveProviderStatus(xai,{...quota,xai_credit_used_percent:100})).toBe("quota_exhausted");
  expect(usageWindows({provider_type:"xai"})).toEqual([]);
});
it("loads Kimi subscription-key quota on first visit and avoids duplicate windows", async () => {
  setConnection("http://core.test", "test-token");
  const kimi = {...account("kimi-account"),provider_type:"kimi",uses_oauth:false};
  const quota:ProviderUsage = {provider_type:"kimi",kimi_plan:"Moderato",kimi_5h_used_percent:0,kimi_weekly_used_percent:75,kimi_windows:[{label:"5h",used_percent:0,reset_at:1900000000},{label:"Weekly",used_percent:75}]};
  vi.stubGlobal("fetch",vi.fn(async(url:string)=>new Response(JSON.stringify(url.endsWith("/providers")?[kimi]:url.includes("/kimi-account/usage")?quota:{}))));
  const {container}=render(()=><Providers/>);
  await waitFor(()=>expect(container.textContent).toContain("75%"));
  expect(container.textContent).toContain("Moderato");
  expect(usageWindows(quota)).toEqual([{label:"5h",used:0},{label:"Weekly",used:.75}]);
  expect(usageWindows({...quota,kimi_windows:undefined})).toEqual(usageWindows(quota));
  expect(effectiveProviderStatus(kimi,{provider_type:"kimi",kimi_weekly_used_percent:100})).toBe("quota_exhausted");
  expect(usageWindows({provider_type:"kimi"})).toEqual([]);
});

it("loads API-key coding plans on the first visit with provider-specific quota semantics", async () => {
  setConnection("http://core.test", "test-token");
  const accounts = ["minimax", "zai"].map(type => ({...account(type),provider_type:type,uses_oauth:false}));
  const mini: ProviderUsage = {provider_type:"minimax",minimax_interval_remaining_percent:80,minimax_weekly_remaining_percent:0};
  const zai: ProviderUsage = {provider_type:"zai",zai_5h_used_percent:1,zai_weekly_used_percent:75};
  vi.stubGlobal("fetch",vi.fn(async(url:string)=>new Response(JSON.stringify(url.endsWith("/providers")?accounts:url.includes("/minimax/usage")?mini:url.includes("/zai/usage")?zai:{}))));
  const {container}=render(()=><Providers/>);
  await waitFor(()=>expect(container.textContent).toContain("75%"));
  expect(container.textContent).toContain("20%");
  expect(container.textContent).toContain("Quota exhausted");
  expect(usageWindows(mini)).toEqual([{label:"5h",used:.2},{label:"Weekly",used:1}]);
  expect(usageWindows(zai)).toEqual([{label:"5h",used:.01},{label:"Weekly",used:.75}]);
  expect(usageWindows({provider_type:"minimax"})).toEqual([]);
});
it("does not mistake absent subscription data for an exhausted account", () => {
  const u:ProviderUsage={provider_type:"minimax",usage_note:"No active Token Plan subscription for this API key."};
  expect(usageWindows(u)).toEqual([]);
  expect(effectiveProviderStatus({...account("mini"),provider_type:"minimax"},u)).toBe("connected");
});

it("shows a disabled account as disabled whatever its quota", () => {
  expect(effectiveProviderStatus({ ...account("ben"), enabled: false }, usage(100))).toBe("disabled");
  expect(effectiveProviderStatus({ ...account("ben"), enabled: false }, { ...usage(10), status: "needs_reauth" })).toBe("disabled");
});

it("identifies the Mistral monthly allowance without fabricating an API percentage", async () => {
  setConnection('http://core.test', 'test-token');
  const mistral = {...account('Mistral Vibe'),provider_type:'mistral',has_api_key:true,has_oauth:false};
  vi.stubGlobal('fetch', vi.fn(async (url:string) => new Response(JSON.stringify(url.endsWith('/providers') ? [mistral] : {}))));
  const ui = render(() => <Providers />);
  await waitFor(() => expect(ui.getByRole('button', {name:'View Mistral monthly usage'})).toBeTruthy());
  expect(ui.getByText('Mistral Vibe').closest('section')?.querySelector('h3')?.textContent).toBe('Subscriptions');
  expect(ui.queryByRole('progressbar')).toBeNull();
  expect(usageWindows({provider_type:'mistral'})).toEqual([]);
  expect(effectiveProviderStatus(mistral, {provider_type:'mistral'})).toBe('ready');
  expect(effectiveProviderStatus(mistral, {provider_type:'mistral',mistral_verified:true})).toBe('connected');
  expect(effectiveProviderStatus(mistral, {provider_type:'mistral',status:'needs_reauth'})).toBe('needs_reauth');
});
it("shows router circuit-breaker state instead of Connected", async () => {
  expect(effectiveProviderStatus(account("ben"), usage(10), { account_state: "disabled_by_provider", disabled_by_provider: true } as never)).toBe("disabled_by_provider");
  expect(effectiveProviderStatus(account("ben"), { ...usage(10), status: "needs_verification" }, { account_state: "disabled_by_provider" } as never)).toBe("disabled_by_provider");
  expect(effectiveProviderStatus(account("ben"), usage(10), { account_state: "disabled" } as never)).toBe("disabled");
  expect(effectiveProviderStatus(account("ben"), usage(10), { account_state: "out_of_credit" } as never)).toBe("out_of_credit");
  expect(effectiveProviderStatus(account("ben"), usage(10), { account_state: "auth_failed" } as never)).toBe("auth_failed");
  expect(effectiveProviderStatus(account("ben"), usage(10), { account_state: "available" } as never)).toBe("connected");
  setConnection("http://core.test", "test-token");
  const health = [{ account_id: "ben", account_state: "out_of_credit", next_probe_at: "2026-10-20T12:00:00Z" }];
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(url.endsWith("/providers") ? [account("ben")] : url.endsWith("/model-routing/health") ? health : url.includes("/ben/usage") ? usage(10) : {}))));
  const { container } = render(() => <Providers />);
  await waitFor(() => expect(container.textContent).toContain("Out of credit"));
  expect(container.textContent).not.toContain("Connected");
});
it("an account Google wants verified asks for verification, not re-authentication", async () => {
  const google = { ...account("new"), provider_type: "antigravity", account_email: "new@gmail.com" } as AIProvider;
  const refused = { provider_type: "antigravity", status: "needs_verification", verification_url: "https://accounts.google.com/signin/continue?sarp=1" } as ProviderUsage;
  // Google's 403 also trips the router breaker; verifying is still the fix.
  expect(effectiveProviderStatus(google, refused, { account_state: "auth_failed" } as never)).toBe("needs_verification");
  expect(verificationUrl(refused, "new@gmail.com")).toBe("https://accounts.google.com/signin/continue?sarp=1");
  expect(verificationUrl({ provider_type: "antigravity" }, "new@gmail.com")).toBe("https://accounts.google.com/AccountChooser?continue=https%3A%2F%2Fantigravity.google%2F&Email=new%40gmail.com");
  setConnection("http://core.test", "test-token");
  const fetch = vi.fn(async (url: string, init?: RequestInit) => new Response(JSON.stringify(
    url.endsWith("/providers") ? [google]
    : url.endsWith("/model-routing/health") ? [{ account_id: "new", account_state: "auth_failed" }]
    : url.endsWith("/new/antigravity/recheck") && init?.method === "POST" ? { provider_type: "antigravity", status: "connected" }
    : url.endsWith("/providers/usage") ? { entries: { new: refused } } : {})));
  vi.stubGlobal("fetch", fetch);
  const ui = render(() => <Providers />);
  await waitFor(() => expect(ui.container.textContent).toContain("Verification required"));
  expect(ui.container.textContent).not.toContain("Auth failed");
  (ui.container.querySelector(".p-acc-btn") as HTMLButtonElement).click();
  await waitFor(() => expect(ui.container.textContent).toContain("Google requires you to verify this account."));
  expect(ui.getByRole("button", { name: "Verify account ↗" })).toBeTruthy();
  ui.getByRole("button", { name: "Check again" }).click();
  await waitFor(() => expect(ui.container.textContent).not.toContain("Google requires you to verify this account."));
  expect(fetch.mock.calls.some(([url]) => String(url).endsWith("/new/antigravity/recheck"))).toBe(true);
});

it.each([
  [0, 0, null], [35, 100, 35], [100, 100, 100], [0, 100, 0],
  [35, undefined, null], [undefined, 100, null],
])("renders credit allowance honestly (used=%s, cap=%s)", async (used, cap, percent) => {
  setConnection("http://core.test", "test-token");
  const xai = {...account("grok"), provider_type:"xai"};
  const quota: ProviderUsage = {provider_type:"xai", xai_plan:"SuperGrok Heavy", xai_credit_used_percent:38, xai_credit_label:"Weekly", xai_on_demand_used:used, xai_on_demand_cap:cap, xai_prepaid_usd:0};
  vi.stubGlobal("fetch", vi.fn(async (url:string) => new Response(JSON.stringify(url.endsWith("/providers") ? [xai] : url.includes("/grok/usage") ? quota : {}))));
  const ui = render(() => <Providers />);
  await waitFor(() => expect(ui.container.textContent).toContain("SuperGrok Heavy"));
  (ui.container.querySelector('.p-acc-btn') as HTMLButtonElement).click();
  const bar = ui.queryByRole('progressbar', {name:'On-demand credits usage'});
  if (percent === null) expect(bar).toBeNull();
  else {
    expect(bar?.getAttribute('aria-valuenow')).toBe(String(percent));
    expect(bar?.getAttribute('aria-valuetext')).toContain(`${used} / ${cap} used`);
  }
  if (used === 0 && cap === 0) expect(ui.container.textContent).not.toContain('On-demand credits');
  if (cap === undefined) expect(ui.container.textContent).toContain('35 used');
  if (used === undefined) expect(ui.container.textContent).toContain('usage unavailable');
  expect(ui.container.textContent).not.toContain('Prepaid balance');
  expect(ui.container.textContent).not.toContain('Connected');
});

it("renders banked subscription resets, confirms manual redemption, and toggles auto-reset on limit", async () => {
  setConnection("http://core.test", "test-token");
  let autoReset = false;
  let redeemed = false;
  const claude = (): AIProvider => ({
    ...account("claude-pro"),
    provider_type: "anthropic",
    name: "Anthropic (alice@example.com)",
    account_email: "alice@example.com",
    auto_reset_on_limit: autoReset,
  });
  const currentUsage = (): ProviderUsage => redeemed
    ? {
        provider_type: "anthropic",
        unified_status: "allowed",
        unified_5h_utilization: 0,
        unified_7d_utilization: 0,
        reset_redeemed: true,
        woken_missions: 1,
        subscription_resets: { available_count: 0, usable_now: false, grants: [] },
      }
    : {
        provider_type: "anthropic",
        unified_status: "rejected",
        unified_5h_utilization: 0.4,
        unified_7d_utilization: 1,
        subscription_resets: {
          available_count: 1,
          usable_now: true,
          grants: [{
            id: "grant-weekly",
            label: "Promotional reset",
            clears: ["5h", "Weekly"],
            resets_left: 1,
            usable_now: true,
            requires_limit: true,
          }],
        },
      };

  const calls: Array<{ url: string; method: string; body?: Record<string, unknown> }> = [];
  vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
    const method = init?.method ?? "GET";
    const body = typeof init?.body === "string" ? JSON.parse(init.body) as Record<string, unknown> : undefined;
    calls.push({ url, method, body });
    if (url.endsWith("/providers")) return new Response(JSON.stringify([claude()]));
    if (url.endsWith("/providers/usage")) return new Response(JSON.stringify({ entries: { "claude-pro": currentUsage() } }));
    if (url.endsWith("/claude-pro/usage")) return new Response(JSON.stringify(currentUsage()));
    if (url.endsWith("/providers/claude-pro") && method === "PUT") {
      autoReset = Boolean(body?.auto_reset_on_limit);
      return new Response(JSON.stringify(claude()));
    }
    if (url.endsWith("/providers/claude-pro/reset-usage") && method === "POST") {
      redeemed = true;
      return new Response(JSON.stringify(currentUsage()));
    }
    return new Response(JSON.stringify({}));
  }));

  const ui = render(() => <Providers />);
  await waitFor(() => expect(ui.getByTestId("subscription-reset-hint").textContent).toContain("1 reset available"));

  (ui.container.querySelector(".p-acc-btn") as HTMLButtonElement).click();
  await waitFor(() => expect(ui.getByRole("button", { name: "Use reset…" })).toBeTruthy());

  const autoSwitch = ui.getByRole("switch", { name: /Auto-use reset on limit/i });
  expect(autoSwitch.getAttribute("aria-checked")).toBe("false");
  autoSwitch.click();
  await waitFor(() => expect(autoSwitch.getAttribute("aria-checked")).toBe("true"));
  expect(calls.some(c => c.url.endsWith("/providers/claude-pro") && c.method === "PUT" && c.body?.auto_reset_on_limit === true)).toBe(true);

  ui.getByRole("button", { name: "Use reset…" }).click();
  await waitFor(() => expect(screen.getByRole("dialog", { name: "Use subscription reset" })).toBeTruthy());
  screen.getByRole("button", { name: "Use reset" }).click();

  await waitFor(() => expect(redeemed).toBe(true));
  const resetCall = calls.find(c => c.url.endsWith("/providers/claude-pro/reset-usage") && c.method === "POST");
  expect(typeof resetCall?.body?.idempotency_key).toBe("string");
  await waitFor(() => expect(ui.queryByTestId("subscription-reset-hint")).toBeNull());
});

it("opens shared account connections for members even without usage details", async () => {
  expect(hasProviderUsageDetails({ provider_type: "xai", xai_plan: "SuperGrok", xai_prepaid_usd: 0, xai_on_demand_used: 0, xai_on_demand_cap: 0 })).toBe(false);
  expect(hasProviderUsageDetails({ provider_type: "kimi", kimi_plan: "Moderato", account_email: "user@example.com" }, "user@example.com")).toBe(false);
  expect(hasProviderUsageDetails({ provider_type: "kimi", account_email: "user@example.com" })).toBe(true);
  expect(hasProviderUsageDetails({ provider_type: "anthropic", unified_status: "allowed" })).toBe(false);
  expect(hasProviderUsageDetails({ provider_type: "anthropic", unified_status: "rejected" })).toBe(true);

  setConnection("http://core.test", "test-token");
  resetCurrentUserState("multi_user");
  const rows: AIProvider[] = [
    { ...account("kimi-oauth"), provider_type: "kimi", name: "Kimi Code", account_email: "user@example.com" },
    { ...account("google-model"), provider_type: "google", name: "Gemini model access" },
  ];
  const usages: Record<string, ProviderUsage> = {
    "kimi-oauth": { provider_type: "kimi", kimi_plan: "Moderato", account_email: "user@example.com" },
  };
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(
    url.endsWith("/providers") ? rows
    : url.endsWith("/providers/usage") ? { entries: usages }
    : url.endsWith("/kimi-oauth/vpn") ? { mode: "direct", countries: ["NL"], can_configure: true }
    : url.endsWith("/kimi-oauth/usage") ? usages["kimi-oauth"]
    : {}
  ))));
  const { container } = render(() => <Providers />);
  await waitFor(() => expect(container.textContent).toContain("Moderato"));
  expect(container.textContent).toContain("Gemini model access");
  const buttons = Array.from(container.querySelectorAll<HTMLButtonElement>(".p-acc-btn"));
  expect(buttons).toHaveLength(2);
  const kimi = buttons.find(button => button.textContent?.includes("Kimi"));
  expect(kimi).toBeDefined();
  kimi!.click();
  await waitFor(() => expect(container.querySelector<HTMLSelectElement>('select[aria-label="Account connection"]')?.value).toBe(""));
});


it("keeps a disabled account's quota visible without showing cached login errors", async () => {
  setConnection("http://core.test", "test-token");
  const message = "Sign in again: the provider rejected this login";
  const disabled = { ...account("disabled"), enabled: false, status: { type: "needs_reauth", message } };
  const staleUsage = { ...usage(40), status: "needs_reauth", error: message };
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(
    url.endsWith("/providers") ? [disabled] : url.endsWith("/providers/usage") ? { entries: { disabled: staleUsage } } : {},
  ))));
  const { container } = render(() => <Providers />);
  await waitFor(() => expect(container.querySelector("button.p-acc-btn")).not.toBeNull());
  (container.querySelector("button.p-acc-btn") as HTMLButtonElement).click();
  await waitFor(() => expect(container.querySelector(".p-acc-body")).not.toBeNull());
  await waitFor(() => expect(container.textContent).toContain("40%"));
  expect(container.textContent).not.toContain("provider rejected");
  expect(container.textContent).not.toContain("Reconnect this account");
});

it("refreshes Anthropic usage on mount even when a pre-warmed cache lacks Anthropic windows", async () => {
  setConnection("http://core.test", "test-token");
  // Simulate a pre-warmed bulk cache from earlier in the session that has xAI
  // and an incomplete Anthropic entry without utilization windows.
  cachePut("providers:usage", {
    "xai-1": { provider_type: "xai", xai_credit_label: "Weekly", xai_credit_used_percent: 4 } as ProviderUsage,
    "anth-1": { provider_type: "anthropic", status: "connected" } as ProviderUsage,
  });
  const anthDisabled = { ...account("anth-disabled"), provider_type: "anthropic", name: "Anthropic (disabled@test.io)", enabled: false };
  const anth1 = { ...account("anth-1"), provider_type: "anthropic", name: "Anthropic (a@test.io)", enabled: true };
  const anth2 = { ...account("anth-2"), provider_type: "anthropic", name: "Anthropic (b@test.io)", enabled: true };
  const probed: string[] = [];
  vi.stubGlobal("fetch", vi.fn(async (url: string) => {
    if (url.endsWith("/providers")) return new Response(JSON.stringify([anthDisabled, anth1, anth2]));
    if (url.endsWith("/providers/usage")) {
      return new Response(JSON.stringify({
        entries: {
          "anth-1": { provider_type: "anthropic", status: "connected" },
        },
      }));
    }
    if (url.includes("/anth-1/usage")) {
      probed.push("anth-1");
      return new Response(JSON.stringify({ provider_type: "anthropic", status: "connected", unified_7d_utilization: 0.14 }));
    }
    if (url.includes("/anth-2/usage")) {
      probed.push("anth-2");
      return new Response(JSON.stringify({ provider_type: "anthropic", status: "connected", unified_5h_utilization: 0.38, unified_7d_utilization: 0.53 }));
    }
    if (url.includes("/anth-disabled/usage")) {
      probed.push("anth-disabled");
      return new Response(JSON.stringify({}));
    }
    return new Response(JSON.stringify({}));
  }));
  const { container } = render(() => <Providers />);
  await waitFor(() => expect(container.querySelector(".p-group-head")).not.toBeNull());
  (container.querySelector(".p-group-head") as HTMLButtonElement).click();
  await waitFor(() => expect(container.textContent).toContain("14%"));
  await waitFor(() => expect(container.textContent).toContain("38%"));
  expect(container.textContent).toContain("53%");
  expect(probed).toContain("anth-1");
  expect(probed).toContain("anth-2");
  expect(probed).not.toContain("anth-disabled");
});
