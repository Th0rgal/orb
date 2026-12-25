import { expect, test } from "@playwright/test";
import { longConversation, openConversation, sideMissionId } from "./btwSideFixture";

test.use({ viewport: { width: 1578, height: 983 }, deviceScaleFactor: 1.6 });

test("a long side answer paints below the introduction without another scroll", async ({ page }) => {
  await page.addInitScript((id) => {
    const key = "orb.btw:v1:" + JSON.stringify([location.origin, "authenticated", id]);
    const history = [{
      id: "long", question: "Summarize the results",
      answer: Array.from({ length: 180 }, (_, i) =>
        "### Section " + i + "\n\nA paragraph followed by a table.\n\n| Result | Status |\n|---|---|\n| Example | Verified |"
      ).join("\n\n"),
    }];
    localStorage.setItem(key, JSON.stringify({ history, open: true, docked: true, draft: "", queue: [] }));
  }, sideMissionId);
  await openConversation(page, "dark", longConversation);
  const thread = page.locator(".btw-sidebar .btw-thread");
  const heading = thread.getByText("Section 80", { exact: true });
  await expect(heading).toBeAttached({ timeout: 20000 });
  await heading.evaluate(el => el.scrollIntoView({ block: "center" }));
  await expect(heading).toBeInViewport();
  await expect(thread).toHaveCSS("contain", /layout.*paint/);
  const table = thread.locator("table").nth(81);
  await expect(table).toBeInViewport();
  const bounds = (await table.boundingBox())!;
  const image = await page.screenshot({ clip: bounds, scale: "css" });
  const ink = await page.evaluate(async base64 => {
    const img = new Image();
    img.src = "data:image/png;base64," + base64;
    await img.decode();
    const canvas = document.createElement("canvas");
    canvas.width = img.width;
    canvas.height = img.height;
    const ctx = canvas.getContext("2d")!;
    ctx.drawImage(img, 0, 0);
    return ctx.getImageData(0, 0, img.width, img.height).data.filter((v, i) => i % 4 === 0 && v > 120).length;
  }, image.toString("base64"));
  expect(ink).toBeGreaterThan(50);
});

test("multi-Mermaid and tall code blocks in /btw scroll up via instant scrollBy and receive Copy hover in the top band", async ({ page }) => {
  await page.addInitScript((id) => {
    // Simulate WebKit's zoom-desynced native Element.prototype.scrollBy by counting any direct
    // instant scrollBy invocations once Orb's WebKit zoom guard is active.
    Object.defineProperty(window, "webkit", { value: { messageHandlers: {} }, configurable: true });
    const rawScrollBy = Element.prototype.scrollBy;
    let nativeInstantCalls = 0;
    Element.prototype.scrollBy = function (this: Element, a?: ScrollToOptions | number, b?: number) {
      if (typeof a === "number" || !a || a.behavior !== "smooth") nativeInstantCalls++;
      return rawScrollBy.apply(this, arguments as unknown as [ScrollToOptions]);
    };
    (window as Window & { __nativeInstantScrollByCalls?: () => number }).__nativeInstantScrollByCalls = () => nativeInstantCalls;

    const tallGoal = Array.from({ length: 420 }, (_, i) => `Step ${i + 1}: verify end-to-end semantic preservation across LNIR lowering`).join("\n");
    const key = "orb.btw:v1:" + JSON.stringify([location.origin, "authenticated", id]);
    const history = [
      {
        id: "btw-turn-1",
        question: "Summarize the verification layers",
        answer: [
          "### Verification pipeline",
          "```mermaid\nflowchart TD\n  A[\"Lean 4 Program\"] --> B[\"LCNF Lowering\"]\n  B --> C[\"Verified LNIR\"]\n```",
          "```lean\ntheorem pipeline_lower_sim : True := trivial\n```",
          "```mermaid\nflowchart LR\n  X[\"LNIR0\"] --> Y[\"Instruction Selection\"]\n```",
        ].join("\n\n"),
      },
      {
        id: "btw-turn-2",
        question: "Draft the consolidated /goal prompt",
        answer: [
          "Here is the full objective and target architecture:",
          "```text\n" + tallGoal + "\n```",
          "```mermaid\nflowchart TD\n  P[\"Source\"] --> Q[\"Verified Binary\"]\n```",
          "```mermaid\nflowchart BT\n  H[\"Hardware\"] --> K[\"Kernel Proof\"]\n```",
        ].join("\n\n"),
      },
    ];
    localStorage.setItem(key, JSON.stringify({ history, open: true, docked: true, draft: "", queue: [] }));
  }, sideMissionId);

  await openConversation(page, "dark", longConversation);
  await page.locator(".app").evaluate((el) => el.setAttribute("data-native-chrome", "true"));
  const thread = page.locator(".btw-sidebar .btw-thread");
  await expect(thread.locator(".mermaid-block[data-state='ready']")).toHaveCount(4, { timeout: 25000 });

  // Verify every Mermaid diagram computed real positive dimensions.
  const dims = await thread.locator(".mermaid-svg").evaluateAll((imgs) =>
    imgs.map((el) => {
      const r = el.getBoundingClientRect();
      return { w: r.width, h: r.height };
    }),
  );
  expect(dims).toHaveLength(4);
  for (const d of dims) {
    expect(d.w).toBeGreaterThan(60);
    expect(d.h).toBeGreaterThan(30);
  }

  // Start at the bottom of the long /btw thread, then scroll all the way up to Turn 1 using
  // instant `scrollBy` (as WPE `__orbWpeScroll` does) without invoking WebKit's zoom-desynced native path.
  const scrollCheck = await thread.evaluate((el) => {
    el.scrollTop = el.scrollHeight;
    const start = el.scrollTop;
    for (let i = 0; i < 12; i++) el.scrollBy({ left: 0, top: -1800, behavior: "instant" });
    return {
      start,
      end: el.scrollTop,
      nativeCalls: (window as Window & { __nativeInstantScrollByCalls?: () => number }).__nativeInstantScrollByCalls?.() ?? -1,
    };
  });
  expect(scrollCheck.start).toBeGreaterThan(3000);
  expect(scrollCheck.end).toBe(0);
  expect(scrollCheck.nativeCalls).toBe(0);

  // Verify `.btw-drag-strip` is suppressed in native-chrome mode and that `:hover` lands cleanly
  // on Turn 1's Mermaid Copy button near the top edge of `.btw-thread`.
  await expect(page.locator(".btw-drag-strip")).toBeHidden();
  const firstMermaidCopy = thread.locator(".mermaid-action[aria-label='Copy diagram source']").first();
  await firstMermaidCopy.evaluate((btn) => {
    const scroller = btn.closest<HTMLElement>(".btw-thread")!;
    const sr = scroller.getBoundingClientRect();
    const r = btn.getBoundingClientRect();
    scroller.scrollTop += r.top - (sr.top + 8);
  });
  const box = (await firstMermaidCopy.boundingBox())!;
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  const hovered = await firstMermaidCopy.evaluate((btn) => btn.matches(":hover"));
  expect(hovered).toBe(true);

  // Drag-selecting downward from Turn 2's tall code block into the floating `.btw-composer-dock`
  // must autoscroll `.btw-thread` smoothly and extend the selection incrementally instead of
  // hit-testing `.btw-composer-dock` and snapping selection to the very end of the thread.
  const tallCode = thread.locator("pre code", { hasText: "Step 1: verify end-to-end semantic preservation" }).first();
  await tallCode.evaluate((el) => {
    const scroller = el.closest<HTMLElement>(".btw-thread")!;
    const sr = scroller.getBoundingClientRect();
    const r = el.getBoundingClientRect();
    scroller.scrollTop += r.top - (sr.top + 72);
  });
  const beforeDragTop = await thread.evaluate((el) => el.scrollTop);
  const startBox = (await tallCode.boundingBox())!;
  const dockBox = (await page.locator(".btw-sidebar .btw-composer-dock").boundingBox())!;

  await page.mouse.move(startBox.x + 2, startBox.y + 10);
  await page.mouse.down();
  await page.mouse.move(startBox.x + 80, dockBox.y + 24, { steps: 10 });
  await expect
    .poll(() => thread.evaluate((el) => el.scrollTop), { timeout: 4000 })
    .toBeGreaterThan(beforeDragTop + 40);
  const dragResult = await thread.evaluate((el) => ({
    scrollTop: el.scrollTop,
    selected: window.getSelection()?.toString() ?? "",
  }));
  await page.mouse.up();

  expect(dragResult.scrollTop).toBeGreaterThan(beforeDragTop + 40);
  expect(dragResult.selected).toContain("1: verify end-to-end semantic preservation");
  expect(dragResult.selected).toContain("Step 2:");
  expect(dragResult.selected).not.toContain("Step 420:");
});

for (const theme of ["dark", "light"] as const) test(`/btw shows question and response times on hover (${theme})`, async ({page}) => {
  await page.addInitScript(id => {
    const key = "orb.btw:v1:" + JSON.stringify([location.origin, "authenticated", id]);
    const history = [{
      id: "timed", question: "When?", answer: "Ready.",
      at: new Date(Date.now() - 3900000).toISOString(),
      answeredAt: new Date(Date.now() - 3600000).toISOString(),
    }];
    localStorage.setItem(key, JSON.stringify({ history, open: true, docked: true, draft: "", queue: [] }));
  }, sideMissionId);
  await openConversation(page, theme, longConversation);
  const thread = page.locator(".btw-sidebar .btw-thread");
  // The message draws its own bubble: its wrapper must not draw a second box around it.
  for (const selector of [".btw-question", ".btw-answer"]) {
    await expect(thread.locator(selector).last()).toHaveCSS("background-color", "rgba(0, 0, 0, 0)");
    await expect(thread.locator(selector).last()).toHaveCSS("border-top-width", "0px");
    await expect(thread.locator(selector).last()).toHaveCSS("padding", "0px");
  }
  for (const selector of [".btw-question", ".btw-answer"]) {
    const row = thread.locator(selector).last();
    const label = row.locator(".response-time");
    await expect(label).toHaveText("1h ago");
    await expect(row.locator(".response-actions")).toHaveCSS("opacity", "0");
    await row.hover();
    await expect(row.locator(".response-actions")).toHaveCSS("opacity", "1");
    await label.hover();
    const tip = page.locator("#btw-turn-time-tip");
    await expect(tip).toBeVisible();
    if (selector === ".btw-answer") await expect(tip).toContainText("Worked for 5m");
    else await expect(tip).not.toContainText("Worked for");
    await page.mouse.move(0, 0);
    await expect(tip).toBeHidden();
  }
});
