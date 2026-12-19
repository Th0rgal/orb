import { Show, createEffect, createSignal, on } from "solid-js";
import { setProviderCyberAccess } from "./api";
import { accountCyberAccessView, type AccountCyberAccess } from "./accountCyberAccess";
import { providerWriteError } from "./providerPermissions";
import { SettingsRow } from "./SettingsCard";
import { Toggle } from "./Toggle";

type Pending = { access: AccountCyberAccess["access"]; reserved?: boolean };

/** The Daybreak/CVP mark of one subscription account, and whether it is kept for
 *  missions that ask for it. The provider list owns the value; a switch shows the
 *  new state at once and returns to the listed one, with the reason and Retry,
 *  when Core refuses the change. */
export function AccountCyberAccessSetting(p: {
  account: string;
  value: AccountCyberAccess;
  canManage: boolean;
  onChanged: () => void;
  onHardwareKeySignIn?: () => void;
}) {
  const [override, setOverride] = createSignal<Pending | null>(null);
  const [saving, setSaving] = createSignal(false);
  const [failed, setFailed] = createSignal<{ message: string; next: Pending } | null>(null);
  createEffect(on(() => [p.account, p.value.access, p.value.reserved], () => { setOverride(null); setFailed(null); }, { defer: true }));
  const listed = () => accountCyberAccessView(p.value);
  const view = () => {
    const o = override();
    if (!o) return listed();
    return accountCyberAccessView({
      ...p.value, access: o.access, source: "operator",
      updated_at: o.access === p.value.access ? p.value.updated_at : null,
      reserved: o.access === "none" ? false : o.reserved ?? p.value.reserved,
    });
  };
  const hardwareKeyDay = () => /^\d{4}-\d{2}-\d{2}/.exec(p.value.hardware_key_authenticated_at ?? "")?.[0];
  const hardwareKeyDesc = () => {
    const base = "Daybreak requires an OpenAI session authenticated with an authorized hardware key (YubiKey).";
    const day = hardwareKeyDay();
    return day ? `${base} Last completed the Daybreak sign-in flow on ${day}.` : base;
  };
  const save = async (next: Pending) => {
    if (saving()) return;
    const account = p.account;
    setSaving(true);
    setFailed(null);
    setOverride(next);
    try {
      await (next.reserved === undefined
        ? setProviderCyberAccess(account, next.access)
        : setProviderCyberAccess(account, next.access, next.reserved));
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
  const mark = (on: boolean): Pending => ({ access: on ? p.value.available : "none" });
  return (
    <Show when={listed().offered && (p.canManage || listed().on)}>
      <SettingsRow title={view().title} desc={view().detail}>
        <Show when={p.canManage}>
          <Toggle label={view().title} on={view().on} disabled={saving()} onClick={() => void save(mark(!view().on))} />
        </Show>
        <Show when={failed()}>{f =>
          <span role="alert">{f().message} <button type="button" class="s-btn sm quiet" onClick={() => void save(f().next)}>Retry</button></span>
        }</Show>
      </SettingsRow>
      <Show when={p.canManage && view().on}>
        <SettingsRow title={view().reserveTitle}
          desc="Ordinary missions never use this account, even when every other account is out of quota.">
          <Toggle label={view().reserveTitle} on={view().reserved} disabled={saving()}
            onClick={() => void save({ access: p.value.available, reserved: !view().reserved })} />
        </SettingsRow>
      </Show>
      <Show when={p.value.available === "daybreak" && view().on && p.onHardwareKeySignIn}>
        <SettingsRow title="Hardware key sign-in" desc={hardwareKeyDesc()}>
          <button type="button" class="s-btn" onClick={() => p.onHardwareKeySignIn?.()}>
            Sign in with hardware key
          </button>
        </SettingsRow>
      </Show>
    </Show>
  );
}
