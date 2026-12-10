import { For, Show, createSignal, onMount } from "solid-js";
import { OAuthLoginDialog, type OAuthLoginDriver } from "./AccountRows";
import { providerWriteError } from "./providerPermissions";
import {
  GOOGLE_PLAN_HARNESSES, GOOGLE_PLAN_NAMES, GOOGLE_PLAN_NOTICE, cancelGooglePlanSignIn, changeGooglePlanLogin,
  googlePlanAccount, googlePlanChip, googlePlanOverview, googlePlanStatusLabel, refreshGooglePlan,
  startGooglePlanSignIn, submitGooglePlanSignIn, type GooglePlanHarness,
} from "./googleAiPlan";

/** The account row's third quota chip: the Google AI Ultra plan's sign-ins and their state. */
export function GooglePlanChip(p: { account: string }) {
  onMount(() => { void refreshGooglePlan(); });
  const chip = () => googlePlanChip(googlePlanAccount(p.account));
  return (
    <Show when={chip()}>{c => (
      <span class={`p-usage-chip ${c().level}`} data-testid="google-plan-chip" title={`Google AI Ultra plan: ${c().text}`}>
        <span class="p-usage-label">AI Ultra plan</span>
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
  onMount(() => { void refreshGooglePlan(); });
  const [connecting, setConnecting] = createSignal<GooglePlanHarness | null>(null);
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal<string | null>(null);
  const account = () => googlePlanAccount(p.account);
  const login = (h: GooglePlanHarness) => account()?.logins.find(l => l.harness === h);
  const change = async (h: GooglePlanHarness, action: "disconnect" | "clear") => {
    setBusy(true); setError(null);
    try { await changeGooglePlanLogin(p.account, h, action); await refreshGooglePlan(); }
    catch (e) { setError(providerWriteError(e, e instanceof Error ? e.message : String(e))); }
    finally { setBusy(false); }
  };
  const driver = (h: GooglePlanHarness): OAuthLoginDriver => ({
    start: () => startGooglePlanSignIn(p.account, h)
      .then(s => ({ id: s.session_id, url: s.auth_url, flow: s.flow ?? "code", instructions: s.instructions })),
    submit: (s, url) => submitGooglePlanSignIn(s.id, url).then(r => ({ status: r.status, message: r.message })),
    cancel: s => cancelGooglePlanSignIn(s.id),
    describeError: (e) => ({ message: providerWriteError(e, e instanceof Error ? e.message : String(e)) }),
  });
  return (
    <Show when={account()?.manage && !googlePlanOverview().ended}>
      <section class="p-plan" aria-label="Google AI Ultra plan" data-testid="google-plan-section">
        <span class="p-plan-label" title="A monthly allowance for OpenCode and Pi, separate from Gemini and Claude & GPT, until 9 January 2027. Sign in with this account's Google account.">AI Ultra plan</span>
        <For each={GOOGLE_PLAN_HARNESSES}>{h => (
          <span class="p-plan-item">
            <span class="p-plan-name">{GOOGLE_PLAN_NAMES[h]}</span>
            <span class={`p-plan-status ${login(h)?.status ?? "none"}`}>{login(h) ? googlePlanStatusLabel(login(h)!) : "Not connected"}</span>
            <Show when={login(h) && login(h)!.status !== "ok" && login(h)!.status !== "reconnect"}>
              <button type="button" class="p-plan-act" disabled={busy()} onClick={() => void change(h, "clear")}>Clear</button>
            </Show>
            <button type="button" class="p-plan-act" disabled={busy()} onClick={() => setConnecting(h)}>{login(h) ? "Reconnect" : "Connect"}</button>
            <Show when={login(h)}>
              <button type="button" class="p-plan-act" disabled={busy()} onClick={() => void change(h, "disconnect")}>Disconnect</button>
            </Show>
          </span>
        )}</For>
        <Show when={error()}><p role="alert" class="inline-error p-plan-error">{error()}</p></Show>
      </section>
      <Show when={connecting()}>{h => (
        <OAuthLoginDialog
          title={`Connect the AI Ultra plan for ${GOOGLE_PLAN_NAMES[h()]}`}
          driver={driver(h())}
          accountEmail={p.email}
          pasteLabel={() => "Address your browser ended on"}
          pastePlaceholder={() => "http://127.0.0.1:…/oauth2callback?code=…&state=…"}
          notice={GOOGLE_PLAN_NOTICE}
          onClose={() => setConnecting(null)}
          onDone={() => { setConnecting(null); void refreshGooglePlan(); }}
        />
      )}</Show>
    </Show>
  );
}
