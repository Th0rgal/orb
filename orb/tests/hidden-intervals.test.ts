import { createRoot } from "solid-js";
import { afterEach, expect, it, vi } from "vitest";
import { pollWhileVisible } from "../src/poll";
import { useNow } from "../src/time";

function simulateVisibility(initial: DocumentVisibilityState) {
  let state = initial;
  vi.spyOn(document, "visibilityState", "get").mockImplementation(() => state);
  vi.spyOn(document, "hidden", "get").mockImplementation(() => state === "hidden");
  return (next: DocumentVisibilityState) => {
    state = next;
    document.dispatchEvent(new Event("visibilitychange"));
  };
}
afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

it("disarms polling while hidden, refreshes on return and stops permanently", async () => {
  vi.useFakeTimers();
  const visibility = simulateVisibility("visible");
  const baseline = vi.getTimerCount();
  const run = vi.fn();
  const stop = pollWhileVisible(run, 750);
  try {
    expect(vi.getTimerCount()).toBe(baseline + 1);
    visibility("hidden");
    expect(vi.getTimerCount()).toBe(baseline);
    await vi.advanceTimersByTimeAsync(5000);
    expect(run).not.toHaveBeenCalled();
    visibility("visible");
    await vi.advanceTimersByTimeAsync(0);
    expect(run).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(750);
    expect(run).toHaveBeenCalledTimes(2);
    visibility("hidden");
  } finally { stop(); }
  visibility("visible");
  await vi.advanceTimersByTimeAsync(750);
  expect(run).toHaveBeenCalledTimes(2);
  expect(vi.getTimerCount()).toBe(baseline);
});

it("shares one clock per resolution, including across hidden mounts and disposal", () => {
  vi.useFakeTimers();
  const visibility = simulateVisibility("hidden");
  const baseline = vi.getTimerCount();
  const { clock, dispose } = createRoot(dispose => {
    const clock = useNow(1000);
    expect(useNow(1000)).toBe(clock);
    return { clock, dispose };
  });
  try {
    expect(vi.getTimerCount()).toBe(baseline);
    vi.advanceTimersByTime(1500);
    visibility("visible");
    expect(clock()).toBe(Date.now());
    visibility("visible");
    expect(vi.getTimerCount()).toBe(baseline + 1);
    vi.advanceTimersByTime(1000);
    expect(clock()).toBe(Date.now());
    visibility("hidden");
    expect(vi.getTimerCount()).toBe(baseline);
  } finally { dispose(); }
  visibility("visible");
  expect(vi.getTimerCount()).toBe(baseline);
});

it.each(["visible", "hidden", "stopped"])("coalesces returns during an older request and respects %s state", async (end) => {
  vi.useFakeTimers();
  const visibility = simulateVisibility("visible");
  let release!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const run = vi.fn().mockReturnValueOnce(gate);
  const stop = pollWhileVisible(run, null, "resume", { immediate: true });
  try {
    await vi.advanceTimersByTimeAsync(0);
    for (let i = 0; i < 2; i++) {
      visibility("hidden");
      visibility("visible");
    }
    expect(run).toHaveBeenCalledTimes(1);
    if (end === "hidden") visibility("hidden");
    if (end === "stopped") stop();
    release();
    await vi.advanceTimersByTimeAsync(0);
    expect(run).toHaveBeenCalledTimes(end === "visible" ? 2 : 1);
  } finally { stop(); }
});
