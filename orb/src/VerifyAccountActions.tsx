import { Show, createResource, createSignal, type JSX } from "solid-js";
import { getProviderUsage, isAdminUser, listProviders, openExternalUrl, peekCachedProviders } from "./api";
import { verifiableAccount, type AccountAction } from "./accountAction";

/** "Verify with Google" and "Retry" on a failed turn whose Antigravity account Google wants
 *  verified. Shown only to the account's owner or an admin (Core's provider list decides);
 *  anyone else gets `fallback`, the error's usual actions. */
export function VerifyAccountActions(p: { action: AccountAction; onRetry?: () => void; fallback?: JSX.Element }) {
  const [providers] = createResource(() => p.action.provider_id, async () => peekCachedProviders() ?? await listProviders().catch(() => null));
  const account = () => verifiableAccount(p.action, providers(), isAdminUser());
  const [error, setError] = createSignal("");
  const verify = async () => {
    setError("");
    // The usage entry may carry Google's own validation page; without it Inference's sign-in fallback.
    const usage = await getProviderUsage(p.action.provider_id).catch(() => undefined);
    const { accountVerificationUrl } = await import("./accountVerification");
    const url = accountVerificationUrl(p.action, providers(), usage, isAdminUser());
    if (url) await openExternalUrl(url).catch(e => setError(e instanceof Error ? e.message : String(e)));
  };
  return <Show when={account()} fallback={p.fallback}>
    <button type="button" class="error-notice-link primary" title="Open Google's verification for this account in your browser" onClick={() => void verify()}>Verify with Google</button>
    <Show when={p.onRetry}><button type="button" class="error-notice-link" title="Run the turn again once the account is verified" onClick={() => p.onRetry?.()}>Retry</button></Show>
    <Show when={error()}><span class="error-copy-status" role="status">{error()}</span></Show>
  </Show>;
}
