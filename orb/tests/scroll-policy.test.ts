import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { correct, gap, jump, layout, maxTop, clampTop, scrollEvent, userScroll, type ScrollState } from "../src/mission/scrollPolicy";

type Case = { op: string; state?: ScrollState; intent?: boolean; resized?: boolean; height: number; client: number; shift?: number; to?: number; top?: number; anchorDoc?: number; y0?: number; expected: unknown };
const fixture = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), "..", "..", "shared", "orb-spec", "fixtures", "scroll-policy.json"), "utf8")) as { cases: Case[] };

describe("shared/orb-spec/fixtures/scroll-policy.json (lean/Orb/Scroll.lean)", () => {
  it("has cases", () => expect(fixture.cases.length).toBeGreaterThan(1000));
  it("matches the Lean definitions", () => {
    for (const c of fixture.cases) {
      const got = c.op === "layout" ? layout(c.state!, c.height, c.client, c.shift!)
        : c.op === "userScroll" ? userScroll(c.state!, c.height, c.client, c.to!)
        : c.op === "scrollEvent" ? scrollEvent(c.state!, c.intent!, c.resized!, c.height, c.client, c.to!)
        : c.op === "jump" ? jump(c.state!, c.height, c.client)
        : correct(c.height, c.client, c.top!, c.anchorDoc!, c.y0!);
      expect(got, JSON.stringify(c)).toEqual(c.expected);
    }
  });
  it("preserves exact JS math when coordinates or scaled subpixels exceed kernel domain", () => {
    const huge = 2_000_000_000;
    expect(maxTop(huge, 500)).toBe(huge - 500);
    expect(clampTop(huge, 500, huge - 100)).toBe(huge - 500);
    expect(gap(huge, 500, huge - 520)).toBe(20);
    expect(correct(huge, 500, 1000, 1400, 120)).toBe(1280);
    expect(layout({ pinned: true, top: 0 }, huge, 500, 0)).toEqual({ pinned: true, top: huge - 500 });
    expect(maxTop(2_000_000.3, 400.1)).toBeCloseTo(2_000_000.3 - 400.1, 6);
  });

  it("pauses pinned bottom-follow while primary pointer is held down selecting prose", async () => {
    const { createRoot } = await import("solid-js");
    const { createPinnedScroll } = await import("../src/mission/pinnedScroll");
    await createRoot(async (dispose) => {
      const scroller = document.createElement("div");
      const col = document.createElement("div");
      col.className = "col";
      const p = document.createElement("p");
      p.textContent = "Une dalle E Ink 24 broches nue ne fonctionne pas simplement";
      col.appendChild(p);
      scroller.appendChild(col);
      document.body.appendChild(scroller);
      let sh = 1000;
      Object.defineProperty(scroller, "clientHeight", { configurable: true, get: () => 400 });
      Object.defineProperty(scroller, "clientWidth", { configurable: true, get: () => 800 });
      Object.defineProperty(scroller, "scrollHeight", { configurable: true, get: () => sh });
      scroller.scrollTop = 600;

      const ps = createPinnedScroll({ key: () => "m1" });
      ps.ref(scroller);
      expect(ps.pinned()).toBe(true);

      // Start pointer drag-selection inside prose: live streaming grows scrollHeight by +200 px,
      // yet scrollTop must stay frozen at 600 so text never shifts out from under the cursor.
      p.dispatchEvent(new MouseEvent("pointerdown", { bubbles: true, button: 0, clientX: 250, clientY: 120 }));
      sh = 1200;
      const extra = document.createElement("div");
      col.appendChild(extra);
      await Promise.resolve();
      expect(scroller.scrollTop).toBe(600);

      // Once pointerup fires with a collapsed selection, pinned bottom-follow resumes cleanly.
      window.getSelection()?.removeAllRanges();
      window.dispatchEvent(new MouseEvent("pointerup", { bubbles: true, button: 0 }));
      expect(scroller.scrollTop).toBe(1200);

      scroller.remove();
      dispose();
    });
  });

  it.each(["mission", "btw"])("%s preserves wheel movement when the dock settles before scroll delivery", async kind => {
    const { createRoot } = await import("solid-js");
    const { createPinnedScroll } = await import("../src/mission/pinnedScroll");
    await createRoot(async dispose => {
      const el = document.createElement("div");
      el.className = kind === "btw" ? "btw-thread" : "scroll";
      if (kind === "mission") el.innerHTML = '<div class="col"><div data-virtual-transcript></div></div>';
      const row = document.createElement("article");
      row.setAttribute(kind === "btw" ? "data-side-turn" : "data-turn-key", "first");
      (el.querySelector("[data-virtual-transcript]") ?? el).appendChild(row);
      document.body.appendChild(el);
      let height = 2400, writes = 0, offset = 0;
      Object.defineProperties(el, {
        scrollHeight: { get: () => height },
        clientHeight: { value: 400 },
        clientWidth: { value: 500 },
      });
      el.scrollTop = 2000;
      el.scrollTo = () => { writes++; el.scrollTop = height - 400; };
      row.getBoundingClientRect = () => new DOMRect(0, offset - el.scrollTop, 500, height);
      try {
        const pin = createPinnedScroll({ key: () => kind });
        pin.ref(el);
        await Promise.resolve();
        // Multiple independent notifications for an already pinned frame.
        for (let i = 0; i < 20; i++) pin.settle();
        const unchangedWrites = writes;
        height += 50;
        pin.settle();
        expect(el.scrollTop).toBe(2050);
        el.dispatchEvent(new WheelEvent("wheel", { deltaY: -120 }));
        el.scrollTop = 400;
        pin.onScroll();
        pin.captureAnchor();
        for (const delta of [80, -60, 120]) {
          el.dispatchEvent(new WheelEvent("wheel", { deltaY: delta }));
          const expected = el.scrollTop + delta;
          el.scrollTop = expected;
          height += 30; // a reply grows below the viewport before scroll is delivered
          pin.settle();
          expect(el.scrollTop).toBe(expected);
          pin.onScroll();
          pin.captureAnchor();
        }
        // A genuine prepend correction still belongs to the layout owner.
        offset += 70;
        height += 70;
        const before = el.scrollTop;
        pin.settle();
        expect(el.scrollTop).toBe(before + 70);
        expect(unchangedWrites).toBe(0);
      } finally {
        dispose();
        el.remove();
      }
    });
  });

  it("keeps downward scrolling in /btw when mutations or settle fire before deferred anchor rAF", async () => {
    const { createRoot } = await import("solid-js");
    const { createPinnedScroll } = await import("../src/mission/pinnedScroll");
    await createRoot(async (dispose) => {
      const scroller = document.createElement("div");
      scroller.className = "btw-thread";
      const turn = document.createElement("article");
      turn.setAttribute("data-side-turn", "t1");
      scroller.appendChild(turn);
      document.body.appendChild(scroller);

      let sh = 2400;
      Object.defineProperty(scroller, "clientHeight", { configurable: true, get: () => 400 });
      Object.defineProperty(scroller, "clientWidth", { configurable: true, get: () => 500 });
      Object.defineProperty(scroller, "scrollHeight", { configurable: true, get: () => sh });
      scroller.getBoundingClientRect = () => ({ top: 0, left: 0, right: 500, bottom: 400, width: 500, height: 400, x: 0, y: 0, toJSON() {} });
      turn.getBoundingClientRect = () => ({ top: -scroller.scrollTop, left: 0, right: 500, bottom: sh - scroller.scrollTop, width: 500, height: sh, x: 0, y: -scroller.scrollTop, toJSON() {} });

      // Queue rAF callbacks manually so we can test the exact window between onScroll and anchorRaf.
      const rafs: FrameRequestCallback[] = [];
      const origRaf = globalThis.requestAnimationFrame;
      const origCaf = globalThis.cancelAnimationFrame;
      globalThis.requestAnimationFrame = ((cb: FrameRequestCallback) => { rafs.push(cb); return rafs.length; }) as typeof requestAnimationFrame;
      globalThis.cancelAnimationFrame = (() => {}) as typeof cancelAnimationFrame;
      try {
        scroller.scrollTop = 2000;
        const ps = createPinnedScroll({ key: () => "btw:m1" });
        ps.ref(scroller);
        await Promise.resolve();

        // Scroll up to unpin and capture the initial anchor at scrollTop = 400.
        scroller.dispatchEvent(new WheelEvent("wheel", { deltaY: -120 }));
        scroller.scrollTop = 400;
        ps.onScroll();
        expect(ps.pinned()).toBe(false);
        while (rafs.length) rafs.shift()!(performance.now());

        // Now scroll DOWN continuously while mutations/settles happen BEFORE anchorRaf runs.
        for (const nextTop of [480, 560, 640]) {
          scroller.dispatchEvent(new WheelEvent("wheel", { deltaY: 80 }));
          scroller.scrollTop = nextTop;
          ps.onScroll();
          // MutationObserver + settle fire before anchorRaf (e.g., streaming text or elapsed clock).
          sh += 20;
          const chunk = document.createElement("p");
          chunk.textContent = `streamed ${nextTop}`;
          scroller.appendChild(chunk);
          await Promise.resolve();
          ps.settle();
          expect(scroller.scrollTop).toBe(nextTop);
        }
      } finally {
        globalThis.requestAnimationFrame = origRaf;
        globalThis.cancelAnimationFrame = origCaf;
        scroller.remove();
        dispose();
      }
    });
  });

  it("does not re-pin on resize right after an upward wheel unpins near the bottom", async () => {
    const { createRoot } = await import("solid-js");
    const { createPinnedScroll } = await import("../src/mission/pinnedScroll");
    await createRoot(async (dispose) => {
      const scroller = document.createElement("div");
      scroller.className = "btw-thread";
      const turn = document.createElement("article");
      turn.setAttribute("data-side-turn", "t1");
      scroller.appendChild(turn);
      document.body.appendChild(scroller);

      let sh = 1400;
      Object.defineProperty(scroller, "clientHeight", { configurable: true, get: () => 400 });
      Object.defineProperty(scroller, "clientWidth", { configurable: true, get: () => 500 });
      Object.defineProperty(scroller, "scrollHeight", { configurable: true, get: () => sh });
      scroller.getBoundingClientRect = () => ({ top: 0, left: 0, right: 500, bottom: 400, width: 500, height: 400, x: 0, y: 0, toJSON() {} });
      turn.getBoundingClientRect = () => ({ top: -scroller.scrollTop, left: 0, right: 500, bottom: sh - scroller.scrollTop, width: 500, height: sh, x: 0, y: -scroller.scrollTop, toJSON() {} });

      const rafs: FrameRequestCallback[] = [];
      const origRaf = globalThis.requestAnimationFrame;
      const origCaf = globalThis.cancelAnimationFrame;
      globalThis.requestAnimationFrame = ((cb: FrameRequestCallback) => { rafs.push(cb); return rafs.length; }) as typeof requestAnimationFrame;
      globalThis.cancelAnimationFrame = (() => {}) as typeof cancelAnimationFrame;
      try {
        scroller.scrollTop = 1000;
        const ps = createPinnedScroll({ key: () => "btw:m2" });
        ps.ref(scroller);
        await Promise.resolve();
        expect(ps.pinned()).toBe(true);

        // Small upward wheel stays within NEAR (24px) of bottom, before anchorRaf captures an anchor.
        scroller.dispatchEvent(new WheelEvent("wheel", { deltaY: -10 }));
        scroller.scrollTop = 990;
        ps.onScroll();
        expect(ps.pinned()).toBe(false);

        sh = 1420;
        scroller.appendChild(document.createElement("p"));
        await Promise.resolve();
        expect(ps.pinned()).toBe(false);
        expect(scroller.scrollTop).toBe(990);
      } finally {
        globalThis.requestAnimationFrame = origRaf;
        globalThis.cancelAnimationFrame = origCaf;
        scroller.remove();
        dispose();
      }
    });
  });

  it("prevents horizontal-only markdown blocks from auto-promoting overflow-y to auto", () => {
    const css = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "..", "src", "styles.css"), "utf8");
    for (const selector of [".codeblock pre", ".md-table-wrap", ".md pre", ".md-math-block"]) {
      const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      const rule = css.match(new RegExp(`${escaped}\\s*\\{[^}]*\\}`));
      expect(rule?.[0], selector).toMatch(/overflow-y:\s*hidden/);
    }
  });
});
