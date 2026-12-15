import { describe, expect, it, vi } from "vitest";
import { render } from "@solidjs/testing-library";
import { Composer } from "../src/composer/Composer";

describe("Composer textarea wheel scroll containment", () => {
  it("prevents wheel scroll from chaining to the page when non-overflowing or at scroll boundaries, while allowing inner scrolling", () => {
    const parentWheel = vi.fn();
    const { container, unmount } = render(() => (
      <div onWheel={parentWheel}>
        <Composer placeholder="Send follow-up" onSend={async () => true} />
      </div>
    ));
    const ta = container.querySelector("textarea") as HTMLTextAreaElement;
    expect(ta).toBeTruthy();

    // Case 1: non-overflowing textarea — wheel must be prevented and not bubble to page.
    Object.defineProperty(ta, "clientHeight", { configurable: true, value: 44 });
    Object.defineProperty(ta, "scrollHeight", { configurable: true, value: 44 });
    Object.defineProperty(ta, "scrollTop", { configurable: true, writable: true, value: 0 });
    const evShort = new WheelEvent("wheel", { deltaY: 60, bubbles: true, cancelable: true });
    ta.dispatchEvent(evShort);
    expect(evShort.defaultPrevented).toBe(true);
    expect(parentWheel).not.toHaveBeenCalled();

    // Case 2: overflowing textarea in the middle — allow native inner scrolling, still stop bubbling.
    Object.defineProperty(ta, "clientHeight", { configurable: true, value: 220 });
    Object.defineProperty(ta, "scrollHeight", { configurable: true, value: 600 });
    ta.scrollTop = 100;
    const evMid = new WheelEvent("wheel", { deltaY: 40, bubbles: true, cancelable: true });
    ta.dispatchEvent(evMid);
    expect(evMid.defaultPrevented).toBe(false);
    expect(parentWheel).not.toHaveBeenCalled();

    // Case 3: overflowing textarea at top scrolling up — prevent scroll chaining to page.
    ta.scrollTop = 0;
    const evTop = new WheelEvent("wheel", { deltaY: -40, bubbles: true, cancelable: true });
    ta.dispatchEvent(evTop);
    expect(evTop.defaultPrevented).toBe(true);
    expect(parentWheel).not.toHaveBeenCalled();

    // Case 4: overflowing textarea at bottom scrolling down — prevent scroll chaining to page.
    ta.scrollTop = 380;
    const evBot = new WheelEvent("wheel", { deltaY: 40, bubbles: true, cancelable: true });
    ta.dispatchEvent(evBot);
    expect(evBot.defaultPrevented).toBe(true);
    expect(parentWheel).not.toHaveBeenCalled();

    // Case 5: Ctrl+wheel (zoom) — leave untouched.
    const evZoom = new WheelEvent("wheel", { deltaY: -40, ctrlKey: true, bubbles: true, cancelable: true });
    ta.dispatchEvent(evZoom);
    expect(evZoom.defaultPrevented).toBe(false);

    // Case 6: Wheel upward on composer chrome / right scrollbar gutter (outside `<textarea>`) scrolls `<textarea>` upward
    // and locks WPE kinetic coasting cache onto `<textarea>` instead of `.scroll`.
    parentWheel.mockClear();
    const composer = container.querySelector(".composer") as HTMLElement;
    const wpeCache = { x: 0, y: 0, t: 0, el: document.body as Element | null, sc: document.body as Element | null, ct: false, ax: 0 };
    (window as unknown as { __orbWpeScrollCache?: typeof wpeCache }).__orbWpeScrollCache = wpeCache;
    ta.scrollTop = 300;
    const evGutterUp = new WheelEvent("wheel", { deltaY: -80, bubbles: true, cancelable: true });
    composer.dispatchEvent(evGutterUp);
    expect(evGutterUp.defaultPrevented).toBe(true);
    expect(ta.scrollTop).toBe(220);
    expect(wpeCache.el).toBe(ta);
    expect(wpeCache.sc).toBe(ta);
    expect(parentWheel).not.toHaveBeenCalled();
    delete (window as unknown as { __orbWpeScrollCache?: typeof wpeCache }).__orbWpeScrollCache;

    unmount();
  });
});
