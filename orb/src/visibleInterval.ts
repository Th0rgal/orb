/** A UI-only interval. Disarm it on document hide, preserving focus-independent
 * work in visible tiles. A null period only refreshes on visibility changes. */
export function visibleInterval(ms: number | null, tick: () => void, onVisible = tick) {
  let timer: ReturnType<typeof setInterval> | undefined;
  const disarm = () => {
    if (timer !== undefined) clearInterval(timer);
    timer = undefined;
  };
  const sync = () => {
    if (typeof document !== "undefined" && document.visibilityState === "hidden") {
      disarm();
      return false;
    }
    if (ms !== null && timer === undefined) timer = setInterval(tick, ms);
    return true;
  };
  const changed = () => { if (sync()) onVisible(); };
  sync();
  if (typeof document !== "undefined") document.addEventListener("visibilitychange", changed);
  return () => {
    disarm();
    if (typeof document !== "undefined") document.removeEventListener("visibilitychange", changed);
  };
}
