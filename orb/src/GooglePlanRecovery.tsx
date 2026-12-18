import { For, Show, createMemo, createResource, onCleanup, onMount } from "solid-js";
import { connectionVersion, listProviders } from "./api";
import { GooglePlanReconnect } from "./GooglePlanAccount";
import { GOOGLE_PLAN_NAMES, googlePlanPool, refreshGooglePlan, type GooglePlanHarness } from "./googleAiPlan";
import { pollWhileVisible } from "./poll";

/** The status event contains no email. Resolve sign-ins through the current viewer's
 * provider list and Core's management permissions, never from harness output. */
export function GooglePlanRecovery(p: {
  harness: GooglePlanHarness;
  onSwitch?: () => void;
  onChangeModel?: () => void;
}) {
  const [accounts] = createResource(connectionVersion, async version => {
    const [providers] = await Promise.all([listProviders().catch(() => []), refreshGooglePlan(true)]);
    return version === connectionVersion() ? providers : [];
  });
  const pool = createMemo(() => googlePlanPool(accounts() ?? [], p.harness));
  const other = () => p.harness === "opencode" ? "pi" : "opencode";
  const manageable = createMemo(() => pool().reconnect.filter(r => r.account.manage).map(r => r.provider));
  onMount(() => onCleanup(pollWhileVisible(() => refreshGooglePlan(), null, "mission.plan")));
  return <>
    <Show when={pool().total}>
      <div class="error-notice-meta" role="status">
        {GOOGLE_PLAN_NAMES[p.harness]} · {pool().available} of {pool().total} sign-ins available
        <Show when={pool().reconnect.length}> · {pool().reconnect.length} need to reconnect</Show>
      </div>
    </Show>
    <For each={manageable()}>{a =>
      <GooglePlanReconnect account={a.id} harness={p.harness} email={a.account_email ?? undefined}
        label={a.account_email || a.name} />
    }</For>
    <Show when={pool().reconnect.length > manageable().length}>
      <span class="error-notice-meta">Ask the account owner, an admin, or a plan manager to reconnect any sign-ins you can’t manage.</span>
    </Show>
    <Show when={!accounts.loading && !pool().total}>
      <button type="button" class="error-notice-link" onClick={() => window.dispatchEvent(new CustomEvent("orb:open-page", { detail: "providers" }))}>Open Inference</button>
    </Show>
    <Show when={p.onSwitch && googlePlanPool(accounts() ?? [], other()).available > 0}>
      <button type="button" class="error-notice-link" onClick={() => p.onSwitch?.()}>Switch to {GOOGLE_PLAN_NAMES[other()]}…</button>
    </Show>
    <Show when={p.onChangeModel}>
      <button type="button" class="error-notice-link" onClick={() => p.onChangeModel?.()}>Change model…</button>
    </Show>
  </>;
}
