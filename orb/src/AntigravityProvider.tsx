import { For, Show, createEffect, createSignal, createUniqueId, on, onCleanup, onMount } from "solid-js";
import { ChevronRight } from "./icons";
import { connectionVersion, getRemoteNodes, listNodeAntigravityModels } from "./api";
import { isManagedNode } from "./machines/nodes";

export function availabilityLine(ready: string[], checking: boolean): string {
  if (ready.length) return `Available on ${ready.join(", ")}`;
  if (checking) return "Checking machines…";
  return "Not available on any machine";
}

/** Short form for the header row; the full list is its tooltip. */
export function availabilitySummary(ready: string[], checking: boolean): string {
  if (!ready.length) return availabilityLine(ready, checking);
  const extra = ready.length - 1;
  return `Available on ${ready[0]}${extra ? ` +${extra}` : ""}`;
}

type Machine = { id: string; label: string; phase: "loading" | "ready" | "error" };

/** Show the Antigravity models Core advertises for each static destination. */
export function AntigravityProvider() {
  const [machines, setMachines] = createSignal<Machine[]>([{ id: "core", label: "Core", phase: "loading" }]);
  const [models, setModels] = createSignal<[string, string][]>([]);
  const [showModels, setShowModels] = createSignal(false);
  const modelsId = createUniqueId();
  let generation = 0, disposed = false;
  const set = (id: string, phase: Machine["phase"]) => setMachines(list => list.map(m => m.id === id ? { ...m, phase } : m));
  const check = async (request: number, version: number, id: string) => {
    try {
      const result = await listNodeAntigravityModels(id);
      if (disposed || request !== generation || version !== connectionVersion()) return;
      set(id, result.length ? "ready" : "error");
      if (result.length && (id === "core" || !models().length)) setModels(result);
    } catch {
      if (!disposed && request === generation && version === connectionVersion()) set(id, "error");
    }
  };
  const refresh = async (only?: string) => {
    if (only) { set(only, "loading"); return check(generation, connectionVersion(), only); }
    const request = ++generation, version = connectionVersion();
    setModels([]);
    setMachines([{ id: "core", label: "Core", phase: "loading" }]);
    void check(request, version, "core");
    try {
      const result = await getRemoteNodes();
      if (disposed || request !== generation || version !== connectionVersion()) return;
      const nodes = (result.nodes ?? []).filter(node => !node.cordoned && node.status !== "offline" && !isManagedNode(node) && !node.quarantined_harnesses?.includes("antigravity"));
      setMachines(list => [...list, ...nodes.map(node => ({ id: node.id, label: node.display_name || node.id, phase: "loading" as const }))]);
      nodes.forEach(node => void check(request, version, node.id));
    } catch { /* Core alone still answers; Refresh retries the inventory. */ }
  };
  createEffect(on(connectionVersion, () => void refresh()));
  onMount(() => {
    const reload = () => void refresh();
    window.addEventListener("orb:providers-refresh", reload);
    onCleanup(() => window.removeEventListener("orb:providers-refresh", reload));
  });
  onCleanup(() => { disposed = true; generation++; });
  const ready = () => machines().filter(m => m.phase === "ready");
  const failed = () => machines().filter(m => m.phase === "error");
  const checking = () => machines().some(m => m.phase === "loading");
  return <section class="p-native" aria-label="Antigravity execution">
      <div class="p-native-footer">
        <span class="s-row-desc p-native-where" role="status" tabIndex={0}
          title={`${availabilityLine(ready().map(m => m.label), checking())}.`}>
          {availabilitySummary(ready().map(m => m.label), checking())}
        </span>
        <Show when={checking() && ready().length}><span class="s-row-desc">Checking…</span></Show>
        <Show when={models().length}>
          <span class="p-native-sep" aria-hidden="true">·</span>
          <button class="p-native-models-toggle" aria-expanded={showModels()} aria-controls={modelsId} onClick={() => setShowModels(!showModels())}>
            {showModels() ? "Hide models" : `${models().length} ${models().length === 1 ? "model" : "models"} available`}<span class={`chev p-acc-chev ${showModels() ? "open" : ""}`} aria-hidden="true"><ChevronRight size={13} /></span>
          </button>
        </Show>
        <button class="s-btn quiet p-native-refresh" disabled={checking()} onClick={() => void refresh()}>Refresh</button>
      </div>
      <Show when={failed().length}>
        <ul class="p-native-failed" aria-label="Unavailable machines">
          <For each={failed()}>{m => <li><span>{m.label} unavailable</span> <button class="p-native-retry" onClick={() => void refresh(m.id)}>Retry</button></li>}</For>
        </ul>
      </Show>
      <Show when={showModels() && models().length}><ul id={modelsId} class="p-native-models" aria-label="Antigravity models"><For each={models()}>{model => <li>{model[1]}</li>}</For></ul></Show>
  </section>;
}
