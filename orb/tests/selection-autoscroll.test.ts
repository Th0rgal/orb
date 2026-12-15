import { describe, expect, it, vi } from "vitest";
import { installWebKitZoomScrollByFix } from "../src/appEntry";
import {
  clampSelectionPoint,
  computeAutoscrollDelta,
  computeVisibleSelectionBounds,
} from "../src/selectionAutoscroll";

describe("selectionAutoscroll geometry and WebKit zoom scroll guards", () => {
  it("clips visible selection bottom at floating .btw-composer-dock / .dock top", () => {
    const bounds = computeVisibleSelectionBounds(
      { left: 900, right: 1420, top: 0, bottom: 983 },
      873,
    );
    expect(bounds).toEqual({ left: 900, right: 1420, top: 0, bottom: 873 });

    // A pointer dragged into the floating composer dock (y = 940) clamps strictly above dockTop (867)
    // and produces positive downward autoscroll velocity.
    const clamped = clampSelectionPoint(1100, 940, bounds);
    expect(clamped.y).toBe(867);
    expect(clamped.y).toBeLessThan(873);
    expect(computeAutoscrollDelta(940, bounds)).toBeGreaterThan(0);

    // Mid-pane pointer produces 0 autoscroll; top-band pointer (y = 14) produces upward (< 0) autoscroll.
    expect(computeAutoscrollDelta(450, bounds)).toBe(0);
    expect(computeAutoscrollDelta(14, bounds)).toBeLessThan(0);
  });

  it("routes instant scrollBy and scrollTo through scrollLeft/scrollTop while keeping smooth behavior", () => {
    const rawBy = vi.fn();
    const rawTo = vi.fn();
    const proto = {
      scrollBy: rawBy as unknown as typeof Element.prototype.scrollBy,
      scrollTo: rawTo as unknown as typeof Element.prototype.scrollTo,
    };
    installWebKitZoomScrollByFix(proto, true);

    const fakeEl = { scrollLeft: 10, scrollTop: 500 };
    (proto.scrollBy as unknown as (this: typeof fakeEl, opts: ScrollToOptions) => void).call(fakeEl, {
      left: 5,
      top: -120,
      behavior: "instant",
    });
    expect(fakeEl.scrollLeft).toBe(15);
    expect(fakeEl.scrollTop).toBe(380);
    expect(rawBy).not.toHaveBeenCalled();

    (proto.scrollTo as unknown as (this: typeof fakeEl, opts: ScrollToOptions) => void).call(fakeEl, {
      top: 2400,
    });
    expect(fakeEl.scrollTop).toBe(2400);
    expect(rawTo).not.toHaveBeenCalled();

    (proto.scrollTo as unknown as (this: typeof fakeEl, opts: ScrollToOptions) => void).call(fakeEl, {
      top: 100,
      behavior: "smooth",
    });
    expect(rawTo).toHaveBeenCalledTimes(1);
  });

  it("allows upward selection autoscroll from a pinned bottom to unpin without snapping back", async () => {
    const { createRoot } = await import("solid-js");
    const { createPinnedScroll } = await import("../src/mission/pinnedScroll");
    await createRoot(async (dispose) => {
      const scroller = document.createElement("div");
      const col = document.createElement("div");
      col.className = "col";
      const p = document.createElement("p");
      p.textContent = "Long /btw answer line for upward drag selection";
      col.appendChild(p);
      scroller.appendChild(col);
      document.body.appendChild(scroller);

      Object.defineProperty(scroller, "clientHeight", { configurable: true, get: () => 400 });
      Object.defineProperty(scroller, "clientWidth", { configurable: true, get: () => 520 });
      Object.defineProperty(scroller, "scrollHeight", { configurable: true, get: () => 1000 });
      scroller.scrollTop = 600;

      const ps = createPinnedScroll({ key: () => "btw-1" });
      ps.ref(scroller);
      expect(ps.pinned()).toBe(true);

      // Begin primary text selection at bottom and autoscroll upward by 10 px (within NEAR = 24 px):
      // onScroll must unpin to false and keep scrollTop = 590 instead of snapping back to 600.
      p.dispatchEvent(new MouseEvent("pointerdown", { bubbles: true, button: 0, clientX: 120, clientY: 360 }));
      scroller.scrollTop = 590;
      ps.onScroll();
      expect(ps.pinned()).toBe(false);
      expect(scroller.scrollTop).toBe(590);

      // Layout settle during active selection must also leave scrollTop untouched at 590.
      ps.settle();
      expect(scroller.scrollTop).toBe(590);

      window.dispatchEvent(new MouseEvent("pointerup", { bubbles: true, button: 0 }));
      scroller.remove();
      dispose();
    });
  });
});
