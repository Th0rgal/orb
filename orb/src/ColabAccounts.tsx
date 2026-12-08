/**
 * Configure → Machine providers → Google Colab: the Google accounts Core
 * rents runtimes with. Same rows, order control and sign-in dialog as the
 * inference accounts (AccountRows.tsx); the pool itself lives in colab-api.
 */
import { For, Show, createMemo, createSignal, onMount } from "solid-js";
import { AccountRowFrame, EmailLabel, OAuthLoginDialog, RankBadge, RankControls, rankMenuItems, type AccountRank, type OAuthLoginDriver } from "./AccountRows";
import { ConfirmDialog } from "./Dialog";
import { ErrorToast } from "./toast";
import { getApiUrl } from "./api";
import { cachePeek, cachePut } from "./pageCache";
import { ProviderLogo } from "./ProviderLogo";
import { ProviderUsageChip, ProviderUsageMeter } from "./ProviderUsageMeter";
import { managedError } from "./managedMachineModel";
import { type MenuEntry } from "./Menu";
import * as Ic from "./icons";
import {
  applyColabOrder,
  colabAccountStatus,
  colabAccountStatusLabel,
  colabEligibleHardwareLine,
  colabQuotaSummary,
  colabQuotaUsedPct,
  colabTierLabel,
  colabTpuHours,
  colabUsageLine,
  finishColabLogin,
  formatColabCcu,
  listColabAccounts,
  orderColabAccounts,
  removeColabAccount,
  resetColabAccount,
  setColabAccountDisabled,
  startColabLogin,
  type ColabAccount,
  type ColabAccountsResponse,
} from "./colabAccountsModel";

const STATUS_CLASS: Record<string, string> = {
  ready: "connected",
  exhausted: "exhausted",
  cooldown: "warning",
  needs_login: "needs_reauth",
  disabled: "not_configured",
  unavailable: "exhausted",
};

export function ColabAccounts() {
  const cacheKey = () => `machines:colab-accounts:${getApiUrl()}`;
  const [data, setData] = createSignal<ColabAccountsResponse | null>(cachePeek<ColabAccountsResponse>(cacheKey()) ?? null);
  const [loadError, setLoadError] = createSignal<string | null>(null);
  const [actionError, setActionError] = createSignal<{ message: string; retry?: () => void } | null>(null);
  const [login, setLogin] = createSignal<{ email?: string } | null>(null);
  const [removing, setRemoving] = createSignal<ColabAccount | null>(null);
  const [removeBusy, setRemoveBusy] = createSignal(false);
  const [open, setOpen] = createSignal<ReadonlySet<string>>(new Set());

  const store = (r: ColabAccountsResponse) => { setData(cachePut(cacheKey(), r)); return r; };
  const load = () => listColabAccounts().then(r => { store(r); setLoadError(null); }, e => setLoadError(managedError(e)));
  onMount(() => void load());

  const accounts = () => data()?.accounts ?? [];
  const readyCount = createMemo(() => accounts().filter(a => colabAccountStatus(a) === "ready").length);
  const poolQuotaHint = createMemo(() => {
    const active = accounts().filter(a => !a.disabled && !a.needs_login && a.quota);
    if (!active.length) return null;
    const totalMilli = active.reduce((sum, a) => sum + (a.quota?.ccu_milli ?? 0), 0);
    const totalTpuH = active.reduce((sum, a) => sum + colabTpuHours(a.quota), 0);
    return totalTpuH > 0 ? `${formatColabCcu(totalMilli)} CCU (≈${totalTpuH} h TPU)` : `${formatColabCcu(totalMilli)} CCU`;
  });

  /** Show `next` at once, keep it when Core agrees, put `previous` back otherwise. */
  const optimistic = (next: ColabAccountsResponse, save: () => Promise<ColabAccountsResponse>, failure: string, retry: () => void) => {
    const previous = data();
    setActionError(null);
    store(next);
    save().then(store, e => {
      if (previous) store(previous); else setData(null);
      setActionError({ message: `${failure}: ${managedError(e)}`, retry });
    });
  };

  const move = (a: ColabAccount, to: number) => {
    const cur = data(); if (!cur) return;
    const emails = accounts().map(x => x.email);
    const from = emails.indexOf(a.email);
    if (from < 0 || to < 0 || to >= emails.length || to === from) return;
    emails.splice(to, 0, ...emails.splice(from, 1));
    optimistic({ ...cur, accounts: applyColabOrder(cur.accounts, emails) }, () => orderColabAccounts(emails),
      "Could not change the order of Colab accounts. The previous order is kept", () => move(a, to));
  };
  const setDisabled = (a: ColabAccount, disabled: boolean) => {
    const cur = data(); if (!cur) return;
    optimistic({ ...cur, accounts: cur.accounts.map(x => x.email === a.email ? { ...x, disabled, usable: !disabled && x.usable } : x) },
      () => setColabAccountDisabled(a.email, disabled), `Could not ${disabled ? "disable" : "enable"} ${a.email}`, () => setDisabled(a, disabled));
  };
  const reset = (a: ColabAccount) => {
    const cur = data(); if (!cur) return;
    optimistic({ ...cur, accounts: cur.accounts.map(x => x.email === a.email ? { ...x, cooldown_secs: 0, last_error: "", usable: !x.needs_login && !x.disabled } : x) },
      () => resetColabAccount(a.email), `Could not clear the cooldown of ${a.email}`, () => reset(a));
  };
  // Removal drops the refresh token in colab-api: not optimistic.
  const remove = async () => {
    const a = removing(); if (!a) return;
    setRemoveBusy(true);
    try { store(await removeColabAccount(a.email)); setRemoving(null); }
    catch (e) { setActionError({ message: `Could not remove ${a.email}: ${managedError(e)}` }); setRemoving(null); }
    finally { setRemoveBusy(false); }
  };

  const rankOf = (a: ColabAccount): AccountRank | undefined => {
    if (!data()?.supports_order || accounts().length < 2) return undefined;
    const index = accounts().findIndex(x => x.email === a.email);
    return {
      index, count: accounts().length,
      move: to => move(a, to),
      moveFrom: (fromEmail, to) => { const src = accounts().find(x => x.email === fromEmail); if (src) move(src, to); },
    };
  };

  const driver = (email?: string): OAuthLoginDriver => ({
    start: () => startColabLogin(email).then(r => ({ id: email ?? "new", url: r.url, instructions: r.instructions })),
    submit: (_s, url) => finishColabLogin(url).then(r => { store(r); return { status: "completed" }; }),
    describeError: e => ({ message: managedError(e) }),
  });

  const menuItems = (a: ColabAccount): MenuEntry[] => {
    const status = colabAccountStatus(a);
    const rank = rankMenuItems(rankOf(a));
    return [
      { kind: "item", label: status === "needs_login" ? "Reconnect" : "Re-authenticate", icon: Ic.RefreshIcon, onClick: () => setLogin({ email: a.email }) },
      ...(status === "cooldown" ? [{ kind: "item" as const, label: "Clear cooldown", icon: Ic.CheckIcon, onClick: () => reset(a) }] : []),
      ...(rank.length ? [{ kind: "sep" as const }, ...rank] : []),
      ...(data()?.supports_disable ? [{ kind: "sep" as const }, { kind: "item" as const, label: a.disabled ? "Enable" : "Disable", icon: a.disabled ? Ic.CheckIcon : Ic.BanIcon, onClick: () => setDisabled(a, !a.disabled) }] : []),
      { kind: "sep" },
      { kind: "item", label: "Remove account…", icon: Ic.TrashIcon, danger: true, onClick: () => setRemoving(a) },
    ];
  };

  return (
    <section class="colab-accounts" aria-label="Google Colab accounts">
      <div class="colab-accounts-head">
        <div class="s-row-text">
          <div class="s-row-title">Google accounts</div>
          <div class="s-row-desc">
            <Show when={data()} fallback={loadError() ? "Could not read the account pool" : "Loading…"}>
              {accounts().length === 0
                ? "No account yet"
                : [
                    `${readyCount()} of ${accounts().length} ready`,
                    poolQuotaHint(),
                    "tried in this order",
                  ].filter(Boolean).join(" · ")}
            </Show>
          </div>
        </div>
        <button type="button" class="s-btn sm" onClick={() => setLogin({})}>Add account</button>
      </div>
      <ErrorToast error={actionError()?.message} title="Couldn’t update Colab account" onDismiss={() => setActionError(null)}
        action={actionError()?.retry ? { label: "Retry", run: () => actionError()?.retry?.() } : undefined} />
      <Show when={loadError() && !data()}>
        <p class="s-row-desc inline-error">{loadError()} <button type="button" class="s-btn sm quiet" onClick={() => void load()}>Retry</button></p>
      </Show>
      <Show when={data()} fallback={<Show when={!loadError()}><div class="colab-accounts-skeleton" aria-hidden="true"><span class="shimmer" /><span class="shimmer" /></div></Show>}>
        <div class="m-list colab-accounts-list">
          {/* Keyed by email so an update re-renders the fields of one row, not the list. */}
          <For each={accounts().map(x => x.email)}>{email => {
            const acct = () => accounts().find(x => x.email === email);
            return <Show when={acct()}>{acc => {
            const status = () => colabAccountStatus(acc());
            const showStatus = () => status() !== "ready";
            const tier = () => colabTierLabel(acc().tier, acc().quota, acc().usable && !acc().needs_login && !acc().disabled);
            const usedPct = () => colabQuotaUsedPct(acc().quota);
            const quotaText = () => colabQuotaSummary(acc().quota);
            const hwLine = () => colabEligibleHardwareLine(acc().quota);
            const tpuHint = () => {
              const h = colabTpuHours(acc().quota);
              return h > 0 ? `≈${h}h TPU` : undefined;
            };
            const rank = () => rankOf(acc());
            const isOpen = () => open().has(acc().email);
            const setRowOpen = (v: boolean) => setOpen(s => { const n = new Set(s); if (v) n.add(acc().email); else n.delete(acc().email); return n; });
            return (
              <AccountRowFrame id={acc().email} dataAttr={{ "data-colab-account": acc().email }} rank={rank()} disabled={acc().disabled}
                open={isOpen()} onOpenChange={setRowOpen} menuLabel={`Actions for ${acc().email}`} menuItems={() => menuItems(acc())}
                header={<>
                  <ProviderLogo type="google" name="Google" />
                  <div class="s-row-text">
                    <div class="s-row-title">
                      <EmailLabel email={acc().email} />
                      <Show when={rank()}>{r => <RankBadge rank={r()} title="Colab" />}</Show>
                    </div>
                    <div class="s-row-desc">
                      <Show when={showStatus()}>
                        <span class={`p-st ${STATUS_CLASS[status()]}`}>{colabAccountStatusLabel(acc())}</span>
                      </Show>
                      <span class="p-plan">
                        <Show when={showStatus()}><span class="p-dot">·</span></Show>
                        {[tier(), colabUsageLine(acc().usage)].filter(Boolean).join(" · ")}
                      </span>
                    </div>
                  </div>
                  <Show when={!isOpen() && acc().quota && usedPct() !== null}>
                    <div class="p-usage compact" data-testid="colab-quota-chip">
                      <ProviderUsageChip
                        label={`${formatColabCcu(acc().quota!.ccu_milli)} CCU`}
                        usedPct={usedPct()!}
                        reset={tpuHint()}
                      />
                    </div>
                  </Show>
                </>}>
                <Show when={acc().quota && usedPct() !== null && quotaText()}>
                  <div class="p-usage-detail" data-testid="colab-quota-detail">
                    <ProviderUsageMeter label="Compute units" usedPct={usedPct()!} valueText={quotaText()!} />
                    <Show when={hwLine()}>{hw => <p class="s-row-desc">{hw()}</p>}</Show>
                  </div>
                </Show>
                <Show when={status() !== "ready" && acc().last_error}>
                  <p class="s-row-desc inline-error">{acc().last_error}</p>
                </Show>
                <Show when={status() === "needs_login"}>
                  <div class="p-acc-actions"><button class="s-btn" onClick={() => setLogin({ email: acc().email })}>Reconnect</button></div>
                </Show>
                <Show when={status() === "cooldown"}>
                  <div class="p-acc-actions"><button class="s-btn" onClick={() => reset(acc())}>Clear cooldown</button></div>
                </Show>
                <Show when={rank()}>{r => <RankControls rank={r()} id={acc().email} name={acc().email} title="Colab" />}</Show>
              </AccountRowFrame>
            );
            }}</Show>;
          }}</For>
        </div>
        <Show when={!data()!.supports_order}>
          <p class="s-row-desc colab-accounts-note">Order and disable need a newer colab-api on Core’s host; accounts are tried in the order they were added.</p>
        </Show>
      </Show>
      <Show when={login()}>{l =>
        <OAuthLoginDialog
          title={l().email ? `Reconnect ${l().email}` : "Add a Google account to Colab"}
          driver={driver(l().email)}
          accountEmail={l().email}
          pasteLabel={() => "Address after sign-in (http://127.0.0.1:8790/auth/callback?…)"}
          pastePlaceholder={() => "http://127.0.0.1:8790/auth/callback?state=…&code=…"}
          onClose={() => setLogin(null)}
          onDone={() => setLogin(null)}
        />
      }</Show>
      <Show when={removing()}>{a =>
        <ConfirmDialog title={`Remove ${a().email}?`}
          description="Core stops renting Colab runtimes with this account and colab-api forgets its sign-in. Add it again to use it."
          action="Remove" destructive busy={removeBusy()} onConfirm={() => void remove()} onClose={() => setRemoving(null)} />
      }</Show>
    </section>
  );
}
