import { missionPresentation } from "./missionStatus";
import { discardLocalWakeup, localContinuation } from "./localWakeups";
import { Dynamic } from "solid-js/web";
import { Show, For, createSignal, type JSX } from "solid-js";
import { Dialog } from "./Dialog";
import { isQuotaWait, continuationLabel, actOnContinuation, type ContinuationSummary } from "./continuations";
import * as Icon from "./sidebarIcons";
import "./sidebar-status.css";
import { pendingMissionInteraction, type PendingInteraction } from "./missionAttention";

/** Preserve the backend status: idle is not success, and blocked is not failure. */
export function missionStatusPresentation(status: string, request?: PendingInteraction, continuation?: ContinuationSummary | null) {
  const shown = missionPresentation({ status, continuation }, request);
  return { label: shown.label, tone: shown.tone, icon: shown.icon ? ICONS[shown.icon] : null };
}
const ICONS = { loader: Icon.LoaderCircle, clock: Icon.Clock, alert: Icon.CircleAlert, pause: Icon.Pause, check: Icon.CircleCheck, wake: Icon.WakeClock, reply: Icon.MessageCircle };

export function MissionGlyph(p: { status: string; missionId?: string; unread?: boolean; identity?: JSX.Element; continuation?: ContinuationSummary | null }) {
  const continuation = () => {
    const local = localContinuation(p.missionId);
    const items = [...(local?.items ?? []), ...(p.continuation?.items ?? [])];
    return items.length ? { count: items.length, items } : undefined;
  };
  const [open, setOpen] = createSignal(false);
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal("");
  const [removed, setRemoved] = createSignal<string[]>([]);
  const [resumed, setResumed] = createSignal<string[]>([]);
  const items = () => continuation()?.items.filter(item => !removed().includes(item.id)).map(item => resumed().includes(item.id) ? { ...item, state: "queued" as const } : item) ?? [];
  const state = () => missionStatusPresentation(p.status, pendingMissionInteraction(p.missionId), { count: items().length, items: items() });
  const act = async (id: string, action: "resume" | "cancel") => {
    setBusy(true); setError("");
    try {
      const localRejected = items().some(item => item.id === id && item.source === "orb-local-rejected");
      if (localRejected) {
        if (!p.missionId) throw new Error("Missing originating mission");
        await discardLocalWakeup(p.missionId, id);
      } else await actOnContinuation(id, action); if (action === "cancel") setRemoved(ids => [...ids, id]); else setResumed(ids => [...ids, id]); window.dispatchEvent(new Event("orb:refresh")); }
    catch (e) { setError(String(e)); }
    finally { setBusy(false); }
  };
  const show = (event: MouseEvent | KeyboardEvent) => {
    event.stopPropagation(); event.preventDefault(); setOpen(true);
  };
  return <><span class={`mission-glyph ${state().tone}`} data-mission-status={p.status} title={state().label}
    role={items().length ? "button" : undefined}
    tabIndex={items().length ? 0 : undefined}
    aria-label={items().length ? `${state().label}. View wake-ups` : undefined}
    onClick={e => { if (items().length) show(e); }}
    onKeyDown={e => { if (items().length && (e.key === "Enter" || e.key === " ")) show(e); }}>
    <Show when={p.identity} fallback={
      <Show when={state().icon} fallback={<Show when={p.unread} fallback={<Icon.Bot />}><span class="mission-unread-dot" aria-hidden="true" /></Show>}>
        {Glyph => <Dynamic component={Glyph()} size={15} class={state().icon === Icon.LoaderCircle ? "mission-status-spin" : undefined} />}
      </Show>
    }>
      {p.identity}
      <Show when={state().icon} fallback={<Show when={p.unread}><span class="mission-unread-dot" aria-hidden="true" /></Show>}>{Glyph => <span class="mission-status-mark" aria-hidden="true"><Dynamic component={Glyph()} size={10} class={state().icon === Icon.LoaderCircle ? "mission-status-spin" : undefined} /></span>}</Show>
    </Show>
  </span><Show when={open()}><Dialog title="Scheduled wake-ups" busy={busy()} onClose={() => setOpen(false)}>
    <Show when={error()}><p class="inline-error" role="alert">{error()}</p></Show>
    <For each={items()} fallback={<p>No pending wake-ups.</p>}>{item => <div class="wake-up-item">
      <p>{continuationLabel({ count: 1, items: [item] })}</p>
      <Show when={item.reason && !isQuotaWait(item)}><p>{item.reason}</p></Show>
      <Show when={item.error}><p class="inline-error" role="alert">{item.error}</p></Show>
      <Show when={item.state === "scheduled" || item.state === "queued" || item.state === "error"}>
        <div class="wake-up-actions"><Show when={item.state === "scheduled" || item.state === "queued"}><button type="button" disabled={busy()} onClick={() => void act(item.id, "resume")}>Resume now</button></Show>
        <button type="button" disabled={busy()} onClick={() => void act(item.id, "cancel")}>{item.source === "orb-local-rejected" ? "Dismiss rejected request" : item.recurrence ? "Cancel schedule" : "Cancel wake-up"}</button></div>
      </Show>
    </div>}</For>
  </Dialog></Show></>;
}
