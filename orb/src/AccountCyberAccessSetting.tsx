import { Show, createEffect, createSignal, on } from "solid-js";
import { setProviderCyberAccess } from "./api";
import { accountCyberAccessView, type AccountCyberAccess } from "./accountCyberAccess";
import { providerWriteError } from "./providerPermissions";
import { SettingsRow } from "./SettingsCard";
import { Toggle } from "./Toggle";

/** The Daybreak/CVP mark of one subscription account. The provider list owns the
 *  value; the switch shows the new state at once and returns to the listed one,
 *  with the reason and Retry, when Core refuses the change. */
export function AccountCyberAccessSetting(p: { account: string; value: AccountCyberAccess; canManage: boolean; onChanged: () => void }) {
  const [override, setOverride] = createSignal<boolean | null>(null);
  const [saving, setSaving] = createSignal(false);
  const [failed, setFailed] = createSignal<{ message: string; next: boolean } | null>(null);
  createEffect(on(() => [p.account, p.value.access], () => { setOverride(null); setFailed(null); }, { defer: true }));
  const listed = () => accountCyberAccessView(p.value);
  const isOn = () => override() ?? listed().on;
  const view = () => override() === null || override() === listed().on
    ? listed()
    : accountCyberAccessView({ ...p.value, access: override() ? p.value.available : "none", source: "operator", updated_at: null });
  const save = async (next: boolean) => {
    if (saving()) return;
    const account = p.account;
    setSaving(true);
    setFailed(null);
    setOverride(next);
    try {
      await setProviderCyberAccess(account, next ? p.value.available : "none");
      if (account === p.account) p.onChanged();
    } catch (e) {
      if (account === p.account) {
        setOverride(null);
        setFailed({ next, message: providerWriteError(e, `Could not update ${listed().title}. Nothing changed.`) });
      }
    } finally {
      setSaving(false);
    }
  };
  return (
    <Show when={listed().offered && (p.canManage || listed().on)}>
      <SettingsRow title={view().title} desc={view().detail}>
        <Show when={p.canManage}>
          <Toggle label={view().title} on={isOn()} disabled={saving()} onClick={() => void save(!isOn())} />
        </Show>
        <Show when={failed()}>{f =>
          <span role="alert">{f().message} <button type="button" class="s-btn sm quiet" onClick={() => void save(f().next)}>Retry</button></span>
        }</Show>
      </SettingsRow>
    </Show>
  );
}
