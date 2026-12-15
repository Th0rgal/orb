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

  // Move pointer away from right gutter -> 5px resting width.
  const cBox = (await composer.boundingBox())!;
  await page.mouse.move(cBox.x + 40, cBox.y + 24);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(5);

  // Hover the right scrollbar gutter -> expands to 8px (matching /btw & normal chat).
  const tBox = (await track.boundingBox())!;
  await page.mouse.move(tBox.x + tBox.width / 2, tBox.y + 12);
  await expect(thumb).toHaveClass(/hovered/);
  await expect.poll(async () => Math.round((await thumb.boundingBox())!.width)).toBe(8);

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
