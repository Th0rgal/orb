import { createRoot } from "solid-js";
import { expect, it, vi } from "vitest";
import { floatingDock } from "../src/composer/Composer";

it.each([
  ["dock", "--dock-height"],
  ["btw-composer-dock", "--btw-dock-height"],
])("keeps %s layout writes outside resize delivery and cancels pending frames", async (name, property) => {
  const panel = document.createElement("section");
  const dock = panel.appendChild(document.createElement("div"));
  dock.className = name;
  document.body.append(panel);
  const height = () => panel.style.getPropertyValue(property);
  let size = 70;
  dock.getBoundingClientRect = () => new DOMRect(0, 0, 600, size);
  let notify!: () => void;
  vi.stubGlobal("ResizeObserver", class {
    constructor(cb: () => void) { notify = cb; }
    observe() {}
    disconnect() {}
  });
  const frames = new Map<number, FrameRequestCallback>();
  let seq = 0;
  vi.stubGlobal("requestAnimationFrame", (fn: FrameRequestCallback) => { frames.set(++seq, fn); return seq; });
  vi.stubGlobal("cancelAnimationFrame", (id: number) => frames.delete(id));
  const dispose = createRoot(end => { floatingDock(dock); return end; });
  try {
    await Promise.resolve();
    expect(height()).toBe("70px");
    size = 84;
    notify();
    size = 103;
    notify();
    expect(height()).toBe("70px");
    expect(frames.size).toBe(1);
    const frame = frames.get(seq)!;
    frames.clear();
    frame(0);
    expect(height()).toBe("103px");
    size = 65;
    notify();
    const cancelled = frames.get(seq)!;
    dispose();
    expect(frames.size).toBe(0);
    cancelled(0);
    expect(height()).toBe("");
  } finally {
    dispose();
    vi.unstubAllGlobals();
    panel.remove();
  }
});

it("preserves main composer spacing when the side dock closes before initialization", async () => {
  const app = document.createElement("div");
  app.className = "app";
  app.style.setProperty("--composer-bottom-space", "12px");
  const dock = app.appendChild(document.createElement("div"));
  dock.className = "btw-composer-dock";
  createRoot(dispose => { floatingDock(dock); dispose(); });
  await Promise.resolve();
  expect(app.style.getPropertyValue("--composer-bottom-space")).toBe("12px");
});
