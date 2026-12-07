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
});
