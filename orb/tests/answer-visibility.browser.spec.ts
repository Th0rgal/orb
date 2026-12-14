import { expect, test } from "@playwright/test";

test("only the exact verified row in a visible frame counts", async ({ page }) => {
  await page.goto("/tests/answer-visibility.html");
  const answer = page.locator(".st-text");
  await expect(answer).toHaveText("Saved");
  const sample = () => page.evaluate(() => (window as any).sample());
  await expect.poll(sample).toEqual({
    exact: true, switched: false, restored: false, reused: false,
    replaced: false, duplicate: false, inactive: false, preview: false,
  });
  for (const style of ["visibility:hidden", "opacity:0", "transform:translateY(200vh)"]) {
    await answer.evaluate((el, css) => el.setAttribute("style", css), style);
    expect((await sample()).exact).toBe(false);
  }
  await answer.evaluate(el => {
    el.removeAttribute("style");
    const cover = document.createElement("div");
    // Cover only the text, leaving the center of the much wider bubble visible.
    const range = document.createRange();
    range.selectNodeContents(el.querySelector(".md p")!);
    const rect = range.getBoundingClientRect();
    cover.style.cssText = `position:fixed;left:${rect.left}px;top:${rect.top}px;width:${rect.width}px;height:${rect.height}px;z-index:9999;background:white`;
    document.body.append(cover);
  });
  expect((await sample()).exact).toBe(false);
});

test("clipping a line inside a scrolled pane invalidates the witness until unscrolled", async ({ page }) => {
  await page.goto("/tests/answer-visibility.html");
  await expect(page.locator(".st-text")).toHaveText("Saved");
  const sample = () => page.evaluate(() => (window as any).sample().exact);
  const pane = page.locator("#root");
  await pane.evaluate(root => {
    root.style.cssText = "position:fixed;top:80px;height:120px;width:500px;overflow:auto";
    const spacer = document.createElement("div");
    spacer.style.height = "250px";
    root.append(spacer);
  });
  await expect.poll(sample).toBe(true);
  await pane.evaluate(root => {
    const range = document.createRange();
    range.selectNodeContents(root.querySelector(".md p")!);
    const line = range.getBoundingClientRect();
    root.scrollTop = line.top - root.getBoundingClientRect().top + line.height / 4;
  });
  expect(await sample()).toBe(false);
  await pane.evaluate(root => { root.scrollTop = 0; });
  await expect.poll(sample).toBe(true);
});

test("a partial overlay over the leading edge is enough to withhold visibility", async ({ page }) => {
  await page.goto("/tests/answer-visibility.html");
  await expect(page.locator(".st-text")).toHaveText("Saved");
  const sample = () => page.evaluate(() => (window as any).sample().exact);
  await expect.poll(sample).toBe(true);
  await page.locator(".st-text .md p").evaluate(p => {
    const range = document.createRange();
    range.selectNodeContents(p);
    const rect = range.getBoundingClientRect();
    const cover = document.createElement("div");
    cover.style.cssText = `position:fixed;left:${rect.left}px;top:${rect.top}px;width:${rect.width / 4}px;height:${rect.height}px;z-index:9999;background:white`;
    document.body.append(cover);
  });
  expect(await sample()).toBe(false);
});

test("a live turn becomes visible only as the verified final and loses it on preview replacement", async ({ page }) => {
  await page.goto("/tests/answer-visibility.html?live");
  const answer = page.locator(".st-text");
  const sample = () => page.evaluate(() => (window as any).sample().exact);
  await expect(answer).toHaveText("Saving");
  expect(await sample()).toBe(false);
  await page.evaluate(() => { (window as any).publish("final"); });
  await expect(answer).toHaveText("Saved");
  await expect.poll(sample).toBe(true);
  const key = await answer.getAttribute("data-message-key");
  await page.evaluate(() => { (window as any).publish("preview"); });
  await expect(answer).toHaveText("Saved");
  expect(await answer.getAttribute("data-message-key")).toBe(key);
  expect(await sample()).toBe(false);
});

for (const mode of ["preview", "late", "matched"]) test(`bind a verified answer after ${mode} without remounting`, async ({ page }) => {
  await page.goto("/tests/answer-visibility.html?" + mode);
  const answer = page.locator(".st-text");
  const sample = () => page.evaluate(() => (window as any).sample().exact);
  await expect(answer).toHaveText(mode === "matched" ? "Saving" : "Saved");
  const original = await answer.elementHandle();
  expect(await sample()).toBe(false);
  await page.evaluate(m => {
    if (m === "late") (window as any).attach(true);
    else (window as any).publish("final");
  }, mode);
  await expect.poll(sample).toBe(true);
  expect(await answer.evaluate((el, before) => el === before, original)).toBe(true);
  await page.evaluate(() => { (window as any).attach(false); });
  expect(await sample()).toBe(false);
});

test("reconciling replacement text cannot mutate the verified projection", async ({ page }) => {
  await page.goto("/tests/answer-visibility.html");
  const answer = page.locator(".st-text");
  await expect(answer).toHaveText("Saved");
  await page.evaluate(() => { (window as any).publish("changed"); });
  await expect(answer).toHaveText("Short");
  expect(await page.evaluate(() => (window as any).original())).toBe("Saved");
  await page.evaluate(() => { (window as any).publish("final"); });
  await expect(answer).toHaveText("Saved");
  await expect.poll(() => page.evaluate(() => (window as any).sample().exact)).toBe(true);
});
