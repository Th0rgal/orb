import { For, Show, createSignal, onMount } from "solid-js";
import { ProviderUsageChip } from "./ProviderUsageMeter";
import { formatQuotaReset } from "./providerUsage";
import { OAuthLoginDialog } from "./AccountRows";
import { providerWriteError } from "./providerPermissions";
import {
  GOOGLE_PLAN_HARNESSES, GOOGLE_PLAN_NAMES, GOOGLE_PLAN_NOTICE, changeGooglePlanLogin,
  googlePlanAccount, googlePlanChip, googlePlanOverview, googlePlanStatusLabel, refreshGooglePlan,
  googlePlanSignInDriver, prepareGooglePlanSignIn, type GooglePlanHarness,
} from "./googleAiPlan";

/** One monthly pool shared by the two independent harness sign-ins. */
export function GooglePlanMonthlyUsage(p: { account: string }) {
  const account = () => googlePlanAccount(p.account);
  return <Show when={!googlePlanOverview().ended && !!account()?.logins.length && account()}>{plan => {
    const hint = () => formatQuotaReset(plan().monthly_until, plan().monthly_reset_known ? "Resets" : "Retry");
    return <div class="provider-usage-row provider-usage-group" data-testid="google-plan-monthly">
      <span class="provider-usage-group-title">OpenCode + Pi</span>
      <Show when={plan().monthly_used_percent != null} fallback={
        <span class="provider-usage-chip provider-usage-unavailable" style={{"flex-wrap":"wrap"}}>
          <span class="provider-usage-chip-label">Monthly</span>
          <span>{plan().monthly_exhausted ? "Limit reached" : "Not reported"}</span>
          <Show when={hint()}>{text => <span class="provider-usage-chip-reset">{text()}</span>}</Show>
        </span>
      }>
        <ProviderUsageChip label="Monthly" usedPct={plan().monthly_used_percent!} hint={hint()} />
      </Show>
    </div>;
  }}</Show>;
}

/** The account row's third quota chip: the Google AI Ultra plan's sign-ins and their state. */
export function GooglePlanChip(p: { account: string; reconnectActions?: boolean }) {
  // A dedicated reconnect button already names each expired sign-in.
  const chip = () => {
    const account = googlePlanAccount(p.account);
    if (p.reconnectActions && account?.manage && !googlePlanOverview().ended) {
      return googlePlanChip({ ...account, logins: account.logins.filter(l => l.status !== "reconnect") });
    }
    return googlePlanChip(account);
  };
  return (
    <Show when={chip()}>{c => (
      <span class={`p-usage-chip p-gplan-chip ${c().level === "crit" ? "exhausted" : c().level === "warn" ? "warning" : "normal"}`} data-testid="google-plan-chip" title={`Google AI Ultra plan: ${c().text}`}>
        <span class="p-usage-label">AI Ultra</span>
        <span class="p-usage-pct">{c().text}</span>
      </span>
    )}</Show>
  );
}

/**
 * The account's Google AI Ultra plan (Google's third-party pilot until 9 January 2027): one row per
 * harness with its sign-in's state and one action (Connect, Reconnect, Clear), and the sign-in
 * dialog. The sign-in is the harness's own, run on Core; the user pastes the address the browser
 * ends on. Shown only to whoever manages the account, and before the pilot ends.
 */
export function GooglePlanSection(p: { account: string; email?: string }) {
  const [connecting, setConnecting] = createSignal<GooglePlanHarness | null>(null);
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal<string | null>(null);
  const account = () => googlePlanAccount(p.account);
  const login = (h: GooglePlanHarness) => account()?.logins.find(l => l.harness === h);
  const change = async (h: GooglePlanHarness, action: "disconnect" | "clear") => {
    setBusy(true); setError(null);
    try { await changeGooglePlanLogin(p.account, h, action); await refreshGooglePlan(true); }
    catch (e) { setError(providerWriteError(e, e instanceof Error ? e.message : String(e))); }
    finally { setBusy(false); }
  };
  // Bring the account's VPN exit up while the row is open, so a Connect finds it warm.
  onMount(() => { if (account()?.manage) void prepareGooglePlanSignIn(p.account).catch(() => undefined); });
  return (
    <Show when={account()?.manage && !googlePlanOverview().ended} fallback={
      <Show when={!googlePlanOverview().ended && account()?.logins.some(l => l.status === "reconnect")}>
        <p class="s-row-desc">Ask the account owner, an admin, or a plan manager to reconnect this sign-in.</p>
      </Show>
    }>
      <section class="p-gplan" aria-label="Google AI Ultra plan" data-testid="google-plan-section">
        <span class="p-gplan-label" title="A monthly allowance for OpenCode and Pi, separate from Gemini and Claude & GPT, until 9 January 2027. Sign in with this account's Google account.">AI Ultra plan</span>
        <For each={GOOGLE_PLAN_HARNESSES}>{h => (
          <span class="p-gplan-item">
            <span class="p-gplan-name">{GOOGLE_PLAN_NAMES[h]}</span>
            <span class={`p-gplan-status ${login(h)?.status ?? "none"}`}>{login(h) ? googlePlanStatusLabel(login(h)!) : "Not connected"}</span>
            <Show when={login(h) && login(h)!.status !== "ok" && login(h)!.status !== "reconnect"}>
              <button type="button" class="p-gplan-act" disabled={busy()} onClick={() => void change(h, "clear")}>Clear</button>
            </Show>
            <button type="button" class="p-gplan-act" disabled={busy()} onClick={() => setConnecting(h)}>{login(h) ? "Reconnect" : "Connect"}</button>
            <Show when={login(h)}>
              <button type="button" class="p-gplan-act" disabled={busy()} onClick={() => void change(h, "disconnect")}>Disconnect</button>
            </Show>
          </span>
        )}</For>
        <Show when={error()}><p role="alert" class="inline-error p-gplan-error">{error()}</p></Show>
      </section>
      <Show when={connecting()}>{h => (
        <PlanSignIn account={p.account} email={p.email} harness={h()} close={() => setConnecting(null)} />
      )}</Show>
    </Show>
  );
}

function PlanSignIn(p: {account: string; email?: string; harness: GooglePlanHarness; close: () => void}) {
  return (
    <OAuthLoginDialog
      title={`Connect the AI Ultra plan for ${GOOGLE_PLAN_NAMES[p.harness]}`}
      driver={googlePlanSignInDriver(p.account, p.harness)}
      accountEmail={p.email}
      pasteLabel={() => "Address your browser ended on"}
      pastePlaceholder={() => "http://127.0.0.1:…/oauth2callback?code=…&state=…"}
      notice={GOOGLE_PLAN_NOTICE}
      onClose={p.close}
      onDone={() => { p.close(); void refreshGooglePlan(true); }}
    />
  );
}

export function GooglePlanReconnect(p: {account: string; email?: string; harness?: GooglePlanHarness; label?: string}) {
  const [connecting, setConnecting] = createSignal<GooglePlanHarness>();
  const account = () => googlePlanAccount(p.account);
  return <Show when={account()?.manage && !googlePlanOverview().ended}>
    <div class="p-gplan-reconnect">
      <For each={GOOGLE_PLAN_HARNESSES}>{h =>
        <Show when={(!p.harness || p.harness === h) && account()?.logins.some(l => l.harness === h && l.status === "reconnect")}>
          <button type="button" class="p-gplan-act" title={p.email}
            onClick={() => setConnecting(h)}>{p.label || GOOGLE_PLAN_NAMES[h]} · Reconnect</button>
        </Show>
      }</For>
    </div>
    <Show when={connecting()}>{h =>
      <PlanSignIn account={p.account} email={p.email} harness={h()} close={() => setConnecting(undefined)} />
    }</Show>
  </Show>;
}
