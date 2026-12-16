import {eventPage} from "./eventPageFixture";
import { test, expect, type Page } from "@playwright/test";

const MISSION = "9f2a91c4-8b7d-4e21-9a0c-5d6e7f801235";
const answer = Array.from({length:10},(_,i)=>`${i+1}. **Question ${i+1}:** ${"Should we keep the current proof or change its scope before delivery? ".repeat(3)}`).join("\n");

async function setup(page: Page) {
  const mission = { id: MISSION, title: "Pareto audit", status: "awaiting_user", history: [], backend: "codex", created_at: "", updated_at: "" };
  const events = Array.from({length:6},(_,i)=>[
    { id:`u${i}`, event_id:`u${i}`, sequence:i*2+1, event_type:"user_message", content:`Request ${i}`, timestamp:"" },
    { id:`a${i}`, event_id:`a${i}`, sequence:i*2+2, event_type:"assistant_message", content:answer, timestamp:"" },
  ]).flat();
  await page.addInitScript(() => {
    localStorage.setItem("orb.apiUrl", location.origin);
    localStorage.setItem("orb.jwt", "test");
    localStorage.setItem("orb-theme", "dark");
  });
  await page.route("**/api/**", async (route) => {
    const path = new URL(route.request().url()).pathname;
    if (path === "/api/model-routing/chains") return route.fulfill({json:[]});
    if (path.endsWith("/events")) return route.fulfill(eventPage(route, events));
    if (path === "/api/control/stream") return route.fulfill({ contentType: "text/event-stream", body: "" });
    if (path.endsWith("/queue")) return route.fulfill({ json: [] });
    if (path.startsWith("/api/control/missions/")) return route.fulfill({ json: mission });
    const json = path === "/api/projects" ? { projects: [{ slug: "test", title: "Test" }] }
      : path === "/api/control/missions" ? [mission]
      : path === "/api/backends" ? [{ id: "codex", name: "Codex" }]
      : path === "/api/providers/backend-models" ? { backends: { codex: [{ value: "gpt-6-astra", label: "GPT-6 Astra" }] } }
      : path === "/api/remote-nodes" ? { enabled: true, nodes: [] }
      : path.endsWith("/files") ? { entries: [] }
      : path.endsWith("/crons") ? { jobs: [] } : { job: null, runs: [] };
    await route.fulfill({ json });
  });
  await page.goto(`/#`);
  await page.getByRole("button", { name: "Test", exact: true }).click();
  await page.getByRole("button", { name: /Pareto audit/ }).click();
  await expect(page.locator(".st-text").last()).toContainText("Question 10");
}

test("typing a long reply keeps the transcript and the caret line where they are", async ({ page }) => {
  await setup(page);
  const scroll = page.locator(".scroll");
  // Reading the questions a little above the bottom, as when answering them.
  await scroll.evaluate(el => { el.scrollTop = el.scrollHeight - el.clientHeight - 200; el.dispatchEvent(new Event("scroll")); });
  const before = await scroll.evaluate(el => el.scrollTop);
  const input = page.locator(".composer textarea");
  await input.click();
  const hidden: string[] = [];
  const check = async (step: string) => {
    const [top, below] = await page.evaluate(() => {
      const t = document.querySelector(".composer textarea") as HTMLTextAreaElement;
      return [document.querySelector(".scroll")!.scrollTop, t.scrollHeight - t.scrollTop - t.clientHeight];
    });
    if (top !== before || below > 1) hidden.push(`${step}: transcript ${top}, ${below}px below caret`);
  };
  for (let i = 1; i <= 9; i++) {
    await input.pressSequentially(`${i}) answer ${i}`); await check(`${i}`);
    // A blank line between answers used to leave the new caret line out of view.
    await input.press("Shift+Enter"); await check(`${i}+`);
    await input.press("Shift+Enter"); await check(`${i}++`);
  }
  expect(await input.evaluate((el: HTMLTextAreaElement) => el.scrollHeight > el.clientHeight)).toBe(true);
  expect(hidden).toEqual([]);
  const thumb = page.locator(".composer .composer-scroll-thumb");
  await expect(thumb).toBeVisible();
  const composerBox = (await page.locator(".composer").boundingBox())!;
  const thumbBox = (await thumb.boundingBox())!;
  expect(Math.round(thumbBox.width)).toBe(5);
  // Flush near the outer right border of the composer card (~5px inset + 1px border = 6px).
  expect(Math.round(composerBox.x + composerBox.width - (thumbBox.x + thumbBox.width))).toBeLessThanOrEqual(7);
});

test("wheel bursts at both composer boundaries leave a scrolled transcript in place", async ({ page }) => {
  await setup(page);
  const transcript = page.locator(".scroll");
  const input = page.locator(".composer textarea");
  await input.fill("a line of draft text\n".repeat(90));
  const top = () => transcript.evaluate(el => el.scrollTop);
  const initial = await top();
  await transcript.hover();
  await page.mouse.wheel(0, -900);
  await expect.poll(top).toBeLessThan(initial);
  await input.hover();
  const before = await top();
  const position = () => input.evaluate(el => el.scrollTop);
  for (const delta of [-3000, 3000, -3000]) {
    const edge = delta < 0 ? 0 : await input.evaluate(el => el.scrollHeight - el.clientHeight);
    await page.mouse.wheel(0, delta);
    await expect.poll(position).toBe(edge);
    await page.mouse.wheel(0, delta);
    await page.evaluate(() => new Promise<void>(resolve =>
      requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
    expect(await top()).toBe(before);
  }
});

test("composer right scrollbar expands on gutter hover, supports track jump and drag, and routes toolbar wheel upward", async ({ page }) => {
  await setup(page);
  const transcript = page.locator(".scroll");
  const composer = page.locator(".composer");
  const input = page.locator(".composer textarea");
  const track = page.locator(".composer .composer-scroll-track");
  const thumb = page.locator(".composer .composer-scroll-thumb");

  await input.fill(Array.from({ length: 60 }, (_, i) => `Line ${i + 1}: composer scroll check`).join("\n"));
  // Caret at EOF, scrolled to bottom initially.
  await input.evaluate((el: HTMLTextAreaElement) => {
    el.focus();
    el.setSelectionRange(el.value.length, el.value.length);
    el.scrollTop = el.scrollHeight;
    el.dispatchEvent(new Event("scroll"));
  });

  const maxTop = await input.evaluate((el: HTMLTextAreaElement) => el.scrollHeight - el.clientHeight);
  expect(maxTop).toBeGreaterThan(200);
  const txBefore = await transcript.evaluate(el => el.scrollTop);

  // Move pointer away from right gutter -> slim 5px during scroll hold, then auto-hides when idle.
  const cBox = (await composer.boundingBox())!;
  await page.mouse.move(cBox.x + 40, cBox.y + 24);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(5);
  await expect.poll(() => thumb.evaluate(el => getComputedStyle(el).opacity), { timeout: 2500 }).toBe("0");

  // Approach within 48px of right edge -> reveals slim 5px bar; hover right scrollbar gutter -> expands to 8px.
  await page.mouse.move(cBox.x + cBox.width - 34, cBox.y + 24);
  await expect(thumb).toHaveClass(/visible/);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(5);

  const tBox = (await track.boundingBox())!;
  await page.mouse.move(tBox.x + tBox.width / 2, tBox.y + 12);
  await expect(thumb).toHaveClass(/hovered/);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(8);
  await expect.poll(() => thumb.evaluate(el => getComputedStyle(el).opacity)).toBe("1");

  // Click near the top of the scrollbar track -> jumps upward without `.composer` click snapping back to EOF caret.
  await page.mouse.click(tBox.x + tBox.width / 2, tBox.y + 10);
  await expect.poll(() => input.evaluate(el => el.scrollTop)).toBeLessThan(maxTop * 0.25);

  // Drag the thumb back down and then up to the very top.
  const thumbNow = (await thumb.boundingBox())!;
  await page.mouse.move(thumbNow.x + thumbNow.width / 2, thumbNow.y + thumbNow.height / 2);
  await page.mouse.down();
  await page.mouse.move(tBox.x + tBox.width / 2, tBox.y + tBox.height - 4, { steps: 6 });
  await expect.poll(() => input.evaluate(el => el.scrollTop)).toBeGreaterThan(maxTop - 2);
  await page.mouse.move(tBox.x + tBox.width / 2, tBox.y + 2, { steps: 6 });
  await page.mouse.up();
  await expect.poll(() => input.evaluate(el => el.scrollTop)).toBe(0);

  // Scroll back to bottom, then wheel UP while hovering `.composer`'s bottom toolbar / right gutter (outside `<textarea>`).
  await input.evaluate((el: HTMLTextAreaElement) => { el.scrollTop = el.scrollHeight; el.dispatchEvent(new Event("scroll")); });
  await page.mouse.move(cBox.x + cBox.width - 6, cBox.y + cBox.height - 10);
  await page.mouse.wheel(0, -240);
  await expect.poll(() => input.evaluate(el => el.scrollTop)).toBeLessThan(maxTop - 100);
  expect(await transcript.evaluate(el => el.scrollTop)).toBe(txBefore);
});

test("New Agent big input auto-hides scrollbar when unhovered, expands to 8px on hover, and scrolls on WPE touchpad gestures", async ({ page }) => {
  await page.addInitScript(() => {
    localStorage.setItem("orb.apiUrl", location.origin);
    localStorage.setItem("orb.jwt", "test");
    localStorage.setItem("orb-theme", "dark");
    // Simulate orb-webview-host host_view.c document-start __orbZoomSafe guard + host_input.c __orbWpeScroll:
    const sb = Element.prototype.scrollBy;
    if (sb && !(sb as { __orbZoomSafe?: boolean }).__orbZoomSafe) {
      const p = function (this: Element, a?: ScrollToOptions | number, b?: number) {
        if (typeof a === "number") {
          if (a) this.scrollLeft += a;
          if (b) this.scrollTop += b;
          return;
        }
        if (a && typeof a === "object" && a.behavior !== "smooth") {
          if (a.left) this.scrollLeft += a.left;
          if (a.top) this.scrollTop += a.top;
          return;
        }
        if (a !== undefined) (sb as (this: Element, opts?: ScrollToOptions) => void).call(this, a);
      } as typeof Element.prototype.scrollBy & { __orbZoomSafe?: boolean };
      p.__orbZoomSafe = true;
      Element.prototype.scrollBy = p;
    }
    const w = window as unknown as {
      __orbWpeScroll?: (x: number, y: number, dx: number, dy: number, m: number) => void;
      __orbWpeScrollCache?: Record<string, unknown>;
    };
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
  });
  await page.route("**/api/**", async (route) => {
    const path = new URL(route.request().url()).pathname;
    if (path === "/api/model-routing/chains") return route.fulfill({ json: [] });
    if (path === "/api/control/stream") return route.fulfill({ contentType: "text/event-stream", body: "" });
    const json = path === "/api/projects" ? { projects: [{ slug: "test", title: "Test" }] }
      : path === "/api/control/missions" ? []
      : path === "/api/backends" ? [{ id: "codex", name: "Codex" }]
      : path === "/api/providers/backend-models" ? { backends: { codex: [{ value: "gpt-6-astra", label: "GPT-6 Astra" }] } }
      : path === "/api/remote-nodes" ? { enabled: true, nodes: [] }
      : { job: null, runs: [] };
    await route.fulfill({ json });
  });

  await page.goto("/#");
  const composer = page.locator(".new-agent .composer.tall");
  const input = composer.locator("textarea");
  const track = composer.locator(".composer-scroll-track");
  const thumb = composer.locator(".composer-scroll-thumb");
  await expect(input).toBeVisible();

  // Move pointer away from right gutter and populate a long 55-line prompt (autofocus follows caret to bottom).
  await page.mouse.move(40, 40);
  await input.fill(Array.from({ length: 55 }, (_, i) => `New Agent prompt line ${i + 1}: verify scrollbar consistency`).join("\n"));
  const maxTop = await input.evaluate((el: HTMLTextAreaElement) => el.scrollHeight - el.clientHeight);
  expect(maxTop).toBeGreaterThan(200);

  // 1) Bar does NOT stay there when not hovered once idle.
  await expect.poll(() => thumb.evaluate(el => getComputedStyle(el).opacity), { timeout: 2500 }).toBe("0");

  // 2) Two-finger WPE touchpad gesture + kinetic coasting UPWARD directly over <textarea> scrolls smoothly,
  //    reveals the slim 5px bar while scrolling, and auto-hides once scrolling stops.
  const taBox = (await input.boundingBox())!;
  const cx = taBox.x + taBox.width / 2;
  const cy = taBox.y + taBox.height / 2;
  const startTop = await input.evaluate(el => el.scrollTop);
  expect(startTop).toBeGreaterThan(200);
  await page.evaluate(({ x, y }) => {
    const fn = (window as unknown as { __orbWpeScroll: (x: number, y: number, dx: number, dy: number, m: number) => void }).__orbWpeScroll;
    fn(x, y, 0, -140, 0);
    for (let i = 0; i < 10; i++) fn(x, y, 0, -0.45, 16);
  }, { x: cx, y: cy });
  await expect.poll(() => input.evaluate(el => el.scrollTop)).toBeLessThan(startTop - 142);
  await expect(thumb).toHaveClass(/visible/);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(5);
  await expect.poll(() => thumb.evaluate(el => getComputedStyle(el).opacity), { timeout: 2500 }).toBe("0");

  // 3) Hovering the right scrollbar gutter reveals AND expands the bar bigger to 8px, then hides on leave.
  const tBox = (await track.boundingBox())!;
  await page.mouse.move(tBox.x + tBox.width / 2, tBox.y + 24);
  await expect(thumb).toHaveClass(/hovered/);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(8);
  await expect.poll(() => thumb.evaluate(el => getComputedStyle(el).opacity)).toBe("1");

  await page.mouse.move(taBox.x + 30, taBox.y + 30);
  await expect.poll(() => thumb.evaluate(el => getComputedStyle(el).opacity)).toBe("0");
});
