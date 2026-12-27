import { useNow } from "./time";
import {createEffect, createMemo, createSignal, on, onCleanup, Show} from 'solid-js';
import {api, connectionVersion, isConnected} from './api';
import {copyText} from './clipboard';
import {ChevronRight} from './icons';
import type {StreamItem} from './transcriptModel';
import {isSchedulerSource} from './messagePresentation';

export type Reminder = {origin: string; seconds?: number};
/** Classify a row identically whether or not its surrounding tools are loaded. */
export function reminderFor(item: StreamItem): Reminder | undefined {
  if (item.kind !== "user") return;
  const automatic = item.presentation
    ? ["automatic_reminder", "background_wake", "child_settled"].includes(item.presentation)
    : isSchedulerSource(item.source) || item.source === "child_settled" || item.source === "background_wake";
  if (automatic) return { origin: item.origin || "Mission scheduler", seconds: item.delaySeconds };
}

export function AutomaticReminder(p: {text: string; reminder: Reminder}) {
  const [copied, setCopied] = createSignal('');
  return <details class="automatic-reminder">
    <summary><ChevronRight size={12} class="chev" /><span class="reminder-icon" aria-hidden="true">◷</span><span class="reminder-label">Automatic reminder</span><span class="reminder-origin">· {p.reminder.origin}<Show when={p.reminder.seconds}> · after {Math.round(p.reminder.seconds! / 60)} min</Show></span></summary>
    <div class="reminder-details"><pre>{p.text}</pre><button class="s-btn sm" onClick={() => void copyText(p.text).then(() => setCopied('Copied'), () => setCopied('Copy failed'))}>Copy instructions</button><span role="status">{copied()}</span></div>
  </details>;
}

type Wakeup = {active: boolean; driver?: string; trigger: {type: string; seconds?: number}; stop_policy: {type: string}; created_at: string; last_triggered_at?: string | null; variables?: Record<string,string>};
export function nextReminder(rows: Wakeup[]): number | undefined {
  const dates = rows.filter(row => row.active && row.driver !== 'harness' && row.stop_policy.type === 'after_first_fire' && row.trigger.type === 'interval')
    .map(row => Date.parse(row.last_triggered_at ?? row.created_at) + (row.trigger.seconds ?? NaN) * 1000).filter(Number.isFinite);
  return dates.length ? Math.min(...dates) : undefined;
}
/** Archiving cancels a mission's reminders in Core, so an archived mission shows none. */
export function NextReminder(p: {mission: string; active?: boolean; busy: boolean; archived?: boolean}) {
  const [due, setDue] = createSignal<number>(); const now = useNow(10000);
  // Refetch only when the mission or the connection changes: the mission
  // object refreshes often, and clearing on each refresh made the line blink.
  const archived = createMemo(() => !!p.archived);
  const isSlotActive = createMemo(() => p.active !== false);
  createEffect(on([() => p.mission, connectionVersion, archived], () => {
    setDue(undefined);
  }));
  createEffect(on([() => p.mission, connectionVersion, archived, isSlotActive], ([mission, , isArch, slotActive]) => {
    if (!mission || isArch || !slotActive || !isConnected()) return;
    let alive = true, timer: ReturnType<typeof setTimeout>;
    const refresh = async () => {
      // A failed poll keeps the last known reminder instead of hiding it.
      try { const rows = await api<Wakeup[]>(`/api/control/missions/${encodeURIComponent(mission)}/automations`); if (alive) setDue(nextReminder(rows)); }
      catch { /* keep the previous value */ }
      if (alive) timer = setTimeout(refresh, 30000);
    };
    void refresh();
    onCleanup(() => {alive = false; clearTimeout(timer);});
  }));
  const remaining = createMemo(() => due() === undefined ? 0 : Math.max(0, Math.ceil((due()! - now()) / 60000)));
  return <Show when={due() !== undefined && !p.busy && !p.archived}><div class="next-reminder"><span aria-hidden="true">◷</span> Next reminder at {new Date(due()!).toLocaleTimeString([], {hour:'2-digit', minute:'2-digit'})} · {remaining() ? `in ${remaining()} min` : 'waiting to run'}</div></Show>;
}
