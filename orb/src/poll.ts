import { visibleInterval } from "./visibleInterval";
import { swallow } from "./log";
/** Interval polling that respects the window: skipped while the document is
 * hidden, never overlaps an in-flight run, and fires once as soon as the
 * window becomes visible again. With a null interval, refresh only on window
 * focus or visibility. Returns a stop function. */
export function pollWhileVisible(run: () => void | Promise<unknown>, ms: number | null, name = "poll",
  { immediate = false, unfocusedEvery = 8 } = {}): () => void {
  let busy = false, resumePending = false, stopped = false, unfocusedSkips = 0;
  const isUnfocused = () => document.documentElement?.dataset?.windowFocused === "false";
  const tick = (force = false) => {
    if (stopped || busy || document.visibilityState === "hidden") return;
    if (!force && ms !== null && isUnfocused()) {
      if (++unfocusedSkips % unfocusedEvery !== 0) return;
    } else {
      unfocusedSkips = 0;
    }
    busy = true;
    // A failed refresh must neither overlap nor create an unhandled rejection.
    void Promise.resolve().then(run).catch(swallow(`${name}.run`, { ms: ms ?? 0 })).finally(() => {
      busy = false;
      if (resumePending) {
        resumePending = false;
        tick(true);
      }
    });
  };
  const onFocus = () => { unfocusedSkips = 0; tick(true); };
  const onNativeFocus = (ev: Event) => { if ((ev as CustomEvent).detail) onFocus(); };
  if (immediate) tick(true);
  const stopTimer = visibleInterval(ms, () => tick(false), () => {
    // An older request may predate a long suspension. Coalesce returns without overlap.
    if (busy) resumePending = true;
    else tick(true);
  });
  window.addEventListener("focus", onFocus);
  window.addEventListener("orb:window-focus", onNativeFocus);
  return () => {
    stopped = true;
    stopTimer();
    window.removeEventListener("focus", onFocus);
    window.removeEventListener("orb:window-focus", onNativeFocus);
  };
}

/** Approvals block a running mission even when another window has focus. */
export function pollApprovals(run: () => void | Promise<unknown>) {
  return pollWhileVisible(run, 2000, "app.approvalQueue", { immediate: true, unfocusedEvery: 2 });
}

/** Merge a fresh list into the previous one keeping object identity for
 * entries that did not change, so keyed `<For>` rows are not re-rendered on
 * every poll. Order and membership follow `next`. */
export function mergeById<T extends { id: string }>(prev: T[], next: T[]): T[] {
  if (prev.length === 0) return next.length === 0 ? prev : next;
  const byId = new Map(prev.map((p) => [p.id, p]));
  let changed = prev.length !== next.length;
  const out = next.map((n, i) => {
    const old = byId.get(n.id);
    if (old && shallowEqual(old, n)) {
      if (prev[i] !== old) changed = true;
      return old;
    }
    changed = true;
    return n;
  });
  return changed ? out : prev;
}

export function shallowEqual(a: object, b: object): boolean {
  const ka = Object.keys(a);
  const kb = Object.keys(b);
  if (ka.length !== kb.length) return false;
  // A record whose version or update stamp moved has changed: skip the
  // structural comparison of its nested fields.
  const ra = a as Record<string, unknown>, rb = b as Record<string, unknown>;
  for (const stamp of ["version", "updated_at"]) if (ra[stamp] !== undefined && rb[stamp] !== undefined && ra[stamp] !== rb[stamp]) return false;
  for (const k of ka) {
    const va = (a as Record<string, unknown>)[k];
    const vb = (b as Record<string, unknown>)[k];
    if (va === vb) continue;
    // Nested objects/arrays: compare by JSON as a cheap structural check.
    if (Array.isArray(va) && Array.isArray(vb) && va.length !== vb.length) return false;
    if (typeof va === "object" && typeof vb === "object" && va && vb && JSON.stringify(va) === JSON.stringify(vb)) continue;
    return false;
  }
  return true;
}
