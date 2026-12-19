import { For, Show, createMemo, createResource, createSignal } from "solid-js";
import {
  cancelSubscriptionLogin,
  connectionVersion,
  getSubscriptionLogin,
  listProviders,
  startSubscriptionLogin,
  submitCliProxyLoginCallback,
  type AIProvider,
} from "./api";
import { OAuthLoginDialog, type OAuthLoginDriver } from "./AccountRows";
import { canManageProvider, providerWriteError } from "./providerPermissions";

const DAYBREAK_HARDWARE_KEY_NOTICE =
  "Insert and touch your authorized YubiKey when OpenAI prompts for MFA. If your browser skips the hardware key prompt, open the link in a private window or sign out of ChatGPT first.";

function daybreakAccounts(list: readonly AIProvider[]): AIProvider[] {
  const openaiSubs = list.filter(a => a.provider_type === "openai" && a.uses_oauth && a.enabled !== false);
  const marked = openaiSubs.filter(a => a.cyber_access?.access === "daybreak");
  return marked.length > 0 ? marked : openaiSubs;
}

function DaybreakHardwareKeyDialog(p: { account: AIProvider; onClose: () => void; onDone: () => void }) {
  const driver: OAuthLoginDriver = {
    start: () =>
      startSubscriptionLogin("openai", p.account.id || undefined, { hardwareKey: true })
        .then(s => ({ id: s.session_id, url: s.auth_url, flow: s.flow, instructions: s.instructions })),
    submit: (s, url) => submitCliProxyLoginCallback(s.id, url),
    poll: s => getSubscriptionLogin(s.id),
    cancel: s => cancelSubscriptionLogin(s.id).then(() => undefined),
    describeError: (e) => ({ message: providerWriteError(e, e instanceof Error ? e.message : String(e)) }),
  };
  return (
    <OAuthLoginDialog
      title={`Sign in with hardware key · ${p.account.account_email || p.account.name}`}
      driver={driver}
      accountEmail={p.account.account_email ?? undefined}
      notice={DAYBREAK_HARDWARE_KEY_NOTICE}
      pasteLabel={s => s.flow !== "code" ? "Redirect URL (http://localhost:…)" : "Authorization code or redirect URL"}
      pastePlaceholder={s => s.flow !== "code" ? "http://localhost:1455/auth/callback?code=…&state=…" : "Paste the code or full redirect URL"}
      onClose={p.onClose}
      onDone={p.onDone}
    />
  );
}

/** Inline recovery inside a Daybreak hardware-key refusal notice: lets the owner or an admin
 * re-authenticate the affected OpenAI subscription with their YubiKey without leaving the mission. */
export function DaybreakHardwareKeyRecovery() {
  const [accounts, { refetch }] = createResource(connectionVersion, async version => {
    const providers = await listProviders().catch(() => []);
    return version === connectionVersion() ? providers : [];
  });
  const [active, setActive] = createSignal<AIProvider | null>(null);
  const [reauthed, setReauthed] = createSignal<string | null>(null);
  const candidates = createMemo(() => daybreakAccounts(accounts() ?? []));
  const manageable = createMemo(() => candidates().filter(canManageProvider));
  return <>
    <Show when={reauthed()}>{label =>
      <div class="error-notice-meta" role="status">Signed in {label()} with hardware key. Resume to continue.</div>
    }</Show>
    <For each={manageable()}>{a => {
      const label = a.account_email || a.name;
      return (
        <button type="button" class="error-notice-link primary" onClick={() => setActive(a)}>
          {manageable().length > 1 ? `Sign in with hardware key · ${label}` : "Sign in with hardware key"}
        </button>
      );
    }}</For>
    <Show when={!accounts.loading && candidates().length > manageable().length && manageable().length === 0}>
      <span class="error-notice-meta">Ask an admin or the account owner to re-authenticate the Daybreak OpenAI account with their hardware key in Inference.</span>
    </Show>
    <button type="button" class="error-notice-link" onClick={() => window.dispatchEvent(new CustomEvent("orb:open-page", { detail: "providers" }))}>
      Open Inference
    </button>
    <Show when={active()}>{target =>
      <DaybreakHardwareKeyDialog
        account={target()}
        onClose={() => setActive(null)}
        onDone={() => {
          const label = target().account_email || target().name;
          setActive(null);
          setReauthed(label);
          void refetch();
        }}
      />
    }</Show>
  </>;
}
