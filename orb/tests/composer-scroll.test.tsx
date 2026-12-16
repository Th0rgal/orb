import { describe, expect, it, vi } from "vitest";
import { render } from "@solidjs/testing-library";
import { Composer } from "../src/composer/Composer";
import { installWebKitZoomScrollByFix } from "../src/appEntry";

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

  it("scrolls New Agent tall textarea on WPE __orbWpeScroll touchpad gestures and kinetic coasting", () => {
    installWebKitZoomScrollByFix(Element.prototype, true);
    const { container, unmount } = render(() => (
      <div class="new-agent">
        <div class="new-inner">
          <Composer placeholder="Describe a task" busy={false} tall scope="new-agent" onSend={async () => true} />
        </div>
      </div>
    ));
    const ta = container.querySelector("textarea") as HTMLTextAreaElement;
    const thumb = container.querySelector(".composer-scroll-thumb") as HTMLElement;
    expect(ta).toBeTruthy();
    expect(thumb).toBeTruthy();

    let quantizedTop = 240;
    Object.defineProperty(ta, "clientHeight", { configurable: true, value: 220 });
    Object.defineProperty(ta, "scrollHeight", { configurable: true, value: 620 });
    Object.defineProperty(ta, "scrollTop", {
      configurable: true,
      get: () => quantizedTop,
      set: (v: number) => {
        quantizedTop = Math.max(0, Math.min(400, Math.round(v)));
      },
    });

    const origElementFromPoint = document.elementFromPoint;
    document.elementFromPoint = () => ta;
    const w = window as unknown as {
      __orbWpeScroll?: (x: number, y: number, dx: number, dy: number, m: number) => void;
      __orbWpeScrollCache?: Record<string, unknown>;
    };
    // Exact host_input.c editor branch from orb-webview-host:
    w.__orbWpeScroll = (x, y, dx, dy, m) => {
      const c = (w.__orbWpeScrollCache ||= {
        x: -1, y: -1, t: 0, el: null, sc: null, ct: false, ax: 0, tx: null, ty: null, rx: 0, ry: 0,
      }) as { x: number; y: number; t: number; el: Element | null; sc: Element | null };
      const lk = Boolean(m & 16);
      const el = lk && c.el?.isConnected ? c.el : (document.elementFromPoint(x, y) || document.documentElement);
      const ev = new WheelEvent("wheel", {
        bubbles: true, cancelable: true, clientX: x, clientY: y, deltaX: dx, deltaY: dy, deltaMode: 0,
      });
      const editor = el.closest('textarea,input,[contenteditable]:not([contenteditable="false"])');
      if (editor) {
        let handled = true;
        const cancel = (e: WheelEvent) => { handled = e.defaultPrevented; e.preventDefault(); };
        window.addEventListener("wheel", cancel, { once: true, passive: false });
        try { el.dispatchEvent(ev); } finally { window.removeEventListener("wheel", cancel); }
        c.el = el; c.sc = null; c.x = x; c.y = y; c.t = performance.now();
        if (handled) return;
        if (editor.matches("textarea,input")) (editor as HTMLElement).scrollTop += dy;
      }
    };

    try {
      // Direct two-finger swipe upward over <textarea>:
      w.__orbWpeScroll(300, 120, 0, -45, 0);
      expect(ta.scrollTop).toBe(195);
      expect(thumb.classList.contains("visible")).toBe(true);

      // Subpixel 125 Hz kinetic coasting frames (m = 16) directly locked on <textarea>:
      for (let i = 0; i < 10; i++) w.__orbWpeScroll(300, 120, 0, -0.4, 16);
      expect(ta.scrollTop).toBe(191);

      // Swipe back downward:
      w.__orbWpeScroll(300, 120, 0, 30, 0);
      expect(ta.scrollTop).toBe(221);
    } finally {
      document.elementFromPoint = origElementFromPoint;
      delete w.__orbWpeScroll;
      delete w.__orbWpeScrollCache;
      unmount();
    }
  });

  it("auto-hides New Agent tall composer scrollbar when idle/unhovered and expands on right-gutter hover", () => {
    vi.useFakeTimers();
    const { container, unmount } = render(() => (
      <div class="new-agent">
        <div class="new-inner">
          <Composer placeholder="Describe a task" busy={false} tall scope="new-agent" onSend={async () => true} />
        </div>
      </div>
    ));
    try {
      const composer = container.querySelector(".composer") as HTMLElement;
      const ta = container.querySelector("textarea") as HTMLTextAreaElement;
      const track = container.querySelector(".composer-scroll-track") as HTMLElement;
      const thumb = container.querySelector(".composer-scroll-thumb") as HTMLElement;
      composer.getBoundingClientRect = () => new DOMRect(100, 100, 600, 270);
      ta.getBoundingClientRect = () => new DOMRect(112, 110, 576, 220);
      Object.defineProperty(ta, "clientHeight", { configurable: true, value: 220 });
      Object.defineProperty(ta, "scrollHeight", { configurable: true, value: 660 });
      Object.defineProperty(ta, "scrollTop", { configurable: true, writable: true, value: 0 });

      // Trigger layout sync without scrolling (e.g. draft loaded at rest): thumb must NOT stay visible.
      ta.dispatchEvent(new Event("scroll"));
      expect(track.hidden).toBe(false);
      expect(thumb.hidden).toBe(false);
      expect(thumb.classList.contains("visible")).toBe(false);
      expect(thumb.classList.contains("hovered")).toBe(false);

      // Wheel against top boundary at scrollTop = 0 does not reveal or hold the thumb open.
      composer.dispatchEvent(new WheelEvent("wheel", { deltaY: -40, bubbles: true, cancelable: true }));
      expect(thumb.classList.contains("visible")).toBe(false);

      // Scrolling reveals the slim thumb, then auto-hides after 900ms when pointer is away.
      ta.scrollTop = 120;
      ta.dispatchEvent(new Event("scroll"));
      expect(thumb.classList.contains("visible")).toBe(true);
      expect(thumb.classList.contains("hovered")).toBe(false);
      vi.advanceTimersByTime(950);
      expect(thumb.classList.contains("visible")).toBe(false);

      // Approaching within 48px of right edge (x = 700 - 34 = 666) reveals slim thumb without hovered expansion.
      const move = (x: number, y: number, pointerType = "mouse") => {
        const ev = new MouseEvent("pointermove", { clientX: x, clientY: y, bubbles: true });
        Object.defineProperty(ev, "pointerType", { value: pointerType });
        document.dispatchEvent(ev);
      };
      move(666, 180);
      expect(thumb.classList.contains("visible")).toBe(true);
      expect(thumb.classList.contains("hovered")).toBe(false);

      // Hovering the right scrollbar gutter (x = 700 - 8 = 692) expands the thumb (.hovered).
      move(692, 180);
      expect(thumb.classList.contains("visible")).toBe(true);
      expect(thumb.classList.contains("hovered")).toBe(true);

      // Compatibility mousemove after a touch tap in the right gutter must NOT stick the thumb visible.
      move(692, 180, "touch");
      document.dispatchEvent(new MouseEvent("mousemove", { clientX: 692, clientY: 180, bubbles: true }));
      expect(thumb.classList.contains("visible")).toBe(false);
      expect(thumb.classList.contains("hovered")).toBe(false);

      // Moving away into the middle of textarea hides it again.
      move(692, 180);
      expect(thumb.classList.contains("hovered")).toBe(true);
      move(320, 180);
      expect(thumb.classList.contains("visible")).toBe(false);
      expect(thumb.classList.contains("hovered")).toBe(false);

      // Window blur mid-drag cancels drag and hides cleanly without wedging future drags.
      track.getBoundingClientRect = () => new DOMRect(684, 110, 16, 220);
      const down = new MouseEvent("pointerdown", { clientX: 692, clientY: 120, button: 0, buttons: 1, bubbles: true });
      Object.defineProperty(down, "pointerId", { value: 7 });
      track.dispatchEvent(down);
      expect(thumb.classList.contains("dragging")).toBe(true);
      window.dispatchEvent(new Event("blur"));
      expect(thumb.classList.contains("dragging")).toBe(false);
      expect(thumb.classList.contains("visible")).toBe(false);
      expect(thumb.classList.contains("hovered")).toBe(false);
    } finally {
      unmount();
      vi.useRealTimers();
    }
  });
});
