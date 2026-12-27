import { expect, test } from "@playwright/test";
import path from "node:path";
import { mermaidSamples } from "./mermaidSamples";

const shots = process.env.MERMAID_REPORT_DIR || "test-results/mermaid";
const types = Object.keys(mermaidSamples);

test("diagram is the default view and the toggle switches to the source", async ({ page }) => {
  await page.addInitScript(() => Object.defineProperty(navigator, "clipboard", { value: { writeText: async (t: string) => { (window as any).copied = t; } } }));
  await page.goto("/tests/mermaid.html?only=flowchart");
  const block = page.locator(".mermaid-block");
  await expect(block).toHaveAttribute("data-state", "ready");
  await expect(block.locator(".mermaid-svg")).toBeVisible();
  await expect(block.getByRole("button", { name: "Diagram", exact: true })).toHaveAttribute("aria-pressed", "true");
  await block.getByRole("button", { name: "Code", exact: true }).click();
  await expect(block.locator("pre code")).toContainText("flowchart LR");
  await expect(block.locator(".mermaid-svg")).toHaveCount(0);
  await block.getByRole("button", { name: "Diagram", exact: true }).click();
  await expect(block.locator(".mermaid-svg")).toBeVisible();
  await block.getByRole("button", { name: "Copy diagram source" }).click();
  expect(await page.evaluate(() => (window as any).copied)).toBe(mermaidSamples.flowchart);
  // No script or handler survives sanitising.
  // The diagram is an <img> data URL: it cannot run script or fetch anything.
  const src = await block.locator("img.mermaid-svg").getAttribute("src");
  expect(src).toMatch(/^data:image\/svg\+xml/);
  expect(decodeURIComponent(src!)).not.toMatch(/<script|onclick|onload/i);
});

test("invalid syntax falls back to the source with the parser message", async ({ page }) => {
  await page.goto("/tests/mermaid.html?only=pie&invalid");
  const bad = page.locator(".mermaid-block").last();
  await expect(bad).toHaveAttribute("data-state", "error");
  await expect(bad.getByRole("note")).toContainText("Couldn't render diagram");
  await expect(bad.locator("pre code")).toContainText("((( broken");
  await expect(bad.getByRole("button", { name: "Diagram", exact: true })).toBeDisabled();
  await expect(page.getByText("After the broken diagram.")).toBeVisible();
  await bad.screenshot({ path: path.join(shots, "invalid-dark.png") });
  await expect(page.locator(".mermaid-block").first()).toHaveAttribute("data-state", "ready");
  // Mermaid's own error graphic never leaks into the page.
  expect(await page.locator("body > [id^='dorb-mermaid'], body > svg[aria-roledescription='error']").count()).toBe(0);
});

test("streaming shows the source and renders once when the fence closes", async ({ page }) => {
  await page.goto("/tests/mermaid.html?stream");
  await page.evaluate(() => { (window as any).renders = 0; });
  const src = "```mermaid\n" + mermaidSamples.sequence;
  for (let i = 12; i <= src.length; i += 12) await page.evaluate((t) => (window as any).setText(t), src.slice(0, i));
  await page.evaluate((t) => (window as any).setText(t), src);
  const block = page.locator(".mermaid-block");
  await expect(block).toHaveAttribute("data-state", "streaming");
  await expect(block.locator("pre code")).toContainText("sequenceDiagram");
  await expect(block.getByRole("button", { name: "Diagram", exact: true })).toBeDisabled();
  expect(await page.evaluate(() => document.querySelectorAll("[id^='orb-mermaid']").length)).toBe(0);
  await block.screenshot({ path: path.join(shots, "streaming-dark.png") });
  await page.evaluate((t) => (window as any).setText(t), src + "\n```\n\nDone.");
  await expect(block).toHaveAttribute("data-state", "ready");
  await expect(block.locator(".mermaid-svg")).toBeVisible();
  await block.locator(".mermaid-svg").evaluate((el) => { (el as any).__orbMark = 1; });
  // More text after the diagram does not render it again.
  await page.evaluate((t) => (window as any).setText(t), src + "\n```\n\nDone. And some more words after it.");
  await page.waitForTimeout(400);
  expect(await page.locator(".mermaid-block .mermaid-svg").evaluate((el) => (el as any).__orbMark)).toBe(1);
});

test("wide diagrams fit the block and expand supports zoom", async ({ page }) => {
  await page.goto("/tests/mermaid.html?only=wide");
  const block = page.locator(".mermaid-block");
  await expect(block).toHaveAttribute("data-state", "ready");
  const canvas = block.locator(".mermaid-canvas");
  expect(await canvas.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
  await block.getByRole("button", { name: "Expand diagram" }).click();
  const dialog = page.getByRole("dialog", { name: "Diagram", exact: true });
  await expect(dialog.locator(".mermaid-zoom")).toBeVisible();
  const before = await dialog.locator(".mermaid-zoom-level").textContent();
  await dialog.getByRole("button", { name: "Zoom in" }).click();
  await expect(dialog.locator(".mermaid-zoom-level")).not.toHaveText(before!);
  await page.screenshot({ path: path.join(shots, "expanded-dark.png") });
  await page.keyboard.press("Escape");
  await expect(dialog).toHaveCount(0);
});

test("zoomed diagram drag-panning coalesces frame updates on a static bitmap without re-rasterizing", async ({ page }) => {
  await page.goto("/tests/mermaid.html?only=flowchart");
  const block = page.locator(".mermaid-block");
  await expect(block).toHaveAttribute("data-state", "ready");
  await block.getByRole("button", { name: "Expand diagram" }).click();
  const dialog = page.getByRole("dialog", { name: "Diagram", exact: true });
  await expect(dialog.locator("canvas.mermaid-zoom")).toBeVisible();
  // Small diagrams open at <= 100% (never blown up to 200% on open).
  expect(Number.parseInt((await dialog.locator(".mermaid-zoom-level").textContent()) ?? "999", 10)).toBeLessThanOrEqual(100);
  // Residual scroll inertia right after opening never nudges or zooms the fitted diagram.
  const initialTransform = await dialog.locator("canvas.mermaid-zoom").evaluate((el: HTMLElement) => el.style.transform);
  await dialog.locator(".mermaid-stage").dispatchEvent("wheel", { deltaY: 90, deltaX: 30, bubbles: true, cancelable: true });
  expect(await dialog.locator("canvas.mermaid-zoom").evaluate((el: HTMLElement) => el.style.transform)).toBe(initialTransform);

  // Zoom past 200% and let the debounced rasterization settle.
  for (let i = 0; i < 4; i++) await dialog.getByRole("button", { name: "Zoom in" }).click();
  await expect.poll(async () => Number.parseInt((await dialog.locator(".mermaid-zoom-level").textContent()) ?? "0", 10)).toBeGreaterThan(200);
  await page.waitForTimeout(220);

  const panMetrics = await page.evaluate(async () => {
    const stage = document.querySelector(".mermaid-stage") as HTMLElement;
    const canvasEl = document.querySelector("canvas.mermaid-zoom") as HTMLCanvasElement;
    const beforeW = canvasEl.width, beforeH = canvasEl.height, beforeTransform = canvasEl.style.transform;
    let styleMutations = 0;
    const obs = new MutationObserver(() => { styleMutations++; });
    obs.observe(canvasEl, { attributes: true, attributeFilter: ["style"] });
    const rect = stage.getBoundingClientRect();
    const sx = rect.left + rect.width / 2, sy = rect.top + rect.height / 2;
    const t0 = performance.now();
    stage.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, button: 0, pointerId: 1, clientX: sx, clientY: sy }));
    // Burst of 20 high-rate pointermove events within a single frame.
    for (let i = 1; i <= 20; i++) {
      stage.dispatchEvent(new PointerEvent("pointermove", { bubbles: true, pointerId: 1, clientX: sx + i * 8, clientY: sy + i * 5 }));
    }
    const handlerMs = performance.now() - t0;
    const writesSync = obs.takeRecords().length + styleMutations;
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(null))));
    const writesAfterFrame = obs.takeRecords().length + styleMutations;
    obs.disconnect();
    const afterTransform = canvasEl.style.transform;
    stage.dispatchEvent(new PointerEvent("pointerup", { bubbles: true, button: 0, pointerId: 1, clientX: sx + 160, clientY: sy + 100 }));
    return {
      beforeW, beforeH, afterW: canvasEl.width, afterH: canvasEl.height,
      beforeTransform, afterTransform,
      writesSync, writesAfterFrame, handlerMs,
    };
  });
  expect(panMetrics.beforeW).toBeGreaterThan(400);
  expect(panMetrics.afterW).toBe(panMetrics.beforeW);
  expect(panMetrics.afterH).toBe(panMetrics.beforeH);
  expect(panMetrics.writesSync).toBe(0);
  expect(panMetrics.writesAfterFrame).toBe(1);
  expect(panMetrics.handlerMs).toBeLessThan(8);
  expect(panMetrics.afterTransform).toContain("translate3d(");
  expect(panMetrics.afterTransform).not.toBe(panMetrics.beforeTransform);

  // Trackpad pinch (ctrl+wheel), 2D wheel pan, Ctrl shortcuts, double-click and bounds clamping stay reliable.
  const stage = dialog.locator(".mermaid-stage");
  const bounds = (await stage.boundingBox())!;
  await page.keyboard.press("Control+0");
  await expect(dialog.locator(".mermaid-zoom-level")).toHaveText("100%");
  await stage.dispatchEvent("wheel", { deltaY: -40, ctrlKey: true, clientX: bounds.x + bounds.width / 2, clientY: bounds.y + bounds.height / 2, bubbles: true, cancelable: true });
  await expect.poll(async () => Number.parseInt((await dialog.locator(".mermaid-zoom-level").textContent()) ?? "0", 10)).toBeGreaterThan(120);
  // Extreme wheel pan never loses the diagram completely outside the viewport.
  await stage.dispatchEvent("wheel", { deltaX: 50000, deltaY: 50000, bubbles: true, cancelable: true });
  const clamped = (await dialog.locator("canvas.mermaid-zoom").boundingBox())!;
  expect(clamped.x + clamped.width).toBeGreaterThan(bounds.x + 16);
  expect(clamped.y + clamped.height).toBeGreaterThan(bounds.y + 16);
  // Double-click returns a zoomed diagram to Fit, and double-click again zooms in.
  await stage.dblclick({ position: { x: bounds.width / 2, y: bounds.height / 2 } });
  await expect(dialog.locator(".mermaid-zoom-level")).toHaveText("100%");
  await stage.dblclick({ position: { x: bounds.width / 2, y: bounds.height / 2 } });
  await expect(dialog.locator(".mermaid-zoom-level")).toHaveText("200%");
  await dialog.getByRole("button", { name: "Actual size" }).click();
  await expect(dialog.locator(".mermaid-zoom-level")).toHaveText("100%");
});

test("a single click on the diagram opens the zoom view", async ({ page }) => {
  await page.goto("/tests/mermaid.html?only=wide");
  const block = page.locator(".mermaid-block");
  await expect(block).toHaveAttribute("data-state", "ready");
  await block.locator(".mermaid-canvas").click();
  const dialog = page.getByRole("dialog", { name: "Diagram", exact: true });
  await expect(dialog.locator(".mermaid-zoom")).toBeVisible();
  await page.keyboard.press("Escape");
  await block.locator(".mermaid-canvas").press("Enter");
  await expect(dialog.locator(".mermaid-zoom")).toBeVisible();
});

for (const theme of ["dark", "light"] as const) {
  test(`every diagram type renders in the ${theme} theme`, async ({ page }) => {
    await page.goto(`/tests/mermaid.html?theme=${theme}`);
    const blocks = page.locator(".mermaid-block");
    await expect(blocks).toHaveCount(types.length);
    for (let i = 0; i < types.length; i++) {
      const block = blocks.nth(i);
      await expect(block, types[i]).toHaveAttribute("data-state", "ready", { timeout: 15_000 });
      await block.scrollIntoViewIfNeeded();
      await block.screenshot({ path: path.join(shots, `${types[i]}-${theme}.png`) });
    }
    await page.screenshot({ path: path.join(shots, `transcript-${theme}.png`), fullPage: true });
  });
}

test("a hostile diagram renders neutralised", async ({ page }) => {
  const requests: string[] = [];
  page.on("request", (r) => { if (!r.url().startsWith("http://127.0.0.1")) requests.push(r.url()); });
  await page.goto("/tests/mermaid.html?stream");
  const src = '%%{init: {"theme":"forest","themeCSS":".node rect{fill:url(https://evil.example/x.png)} @import url(https://evil.example/a.css);","themeVariables":{"primaryColor":"#ff0000"}}}%%\nflowchart LR\n  A["<a href=javascript:alert(1)>x</a> <img src=https://evil.example/i.png onerror=alert(1)>"] --> B\n  click A "https://evil.example" _blank';
  await page.evaluate((t) => (window as any).setText(t), "```mermaid\n" + src + "\n```");
  const block = page.locator(".mermaid-block");
  await expect(block).toHaveAttribute("data-state", "ready");
  const html = decodeURIComponent((await block.locator(".mermaid-svg").getAttribute("src"))!);
  expect(html).not.toMatch(/evil\.example|javascript:|onerror|@import|<a[\s>]|href=/i);
  expect(html).not.toContain("#ff0000");
  await page.waitForTimeout(300);
  expect(requests).toEqual([]);
});

test("the diagrams of a real message all render as loaded images", async ({ page }) => {
  await page.goto("/tests/mermaid.html?mission");
  const blocks = page.locator(".mermaid-block");
  await expect(blocks).toHaveCount(16);
  for (let i = 0; i < 16; i++) {
    const block = blocks.nth(i);
    // Diagram 1 has an unquoted `(…)` edge label that mermaid rejects; Orb quotes it and renders.
    await expect(block, `diagram ${i + 1}`).toHaveAttribute("data-state", "ready", { timeout: 15_000 });
    const img = block.locator("img.mermaid-svg");
    await img.scrollIntoViewIfNeeded();
    const decoded = await img.evaluate(async (el: HTMLImageElement) => {
      await el.decode();
      return el.complete && el.naturalWidth > 0;
    });
    expect(decoded, `diagram ${i + 1} decodes`).toBe(true);
    if (i === 0) expect(decodeURIComponent((await img.getAttribute("src"))!)).toContain("SOLVED");
    const box = (await img.boundingBox())!;
    expect(box.height, `diagram ${i + 1} height`).toBeGreaterThan(40);
    await block.screenshot({ path: path.join(shots, `mission-${i + 1}.png`) });
  }
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
});

for (const width of [1100, 390]) {
  test(`diagrams fit the card at ${width}px: wide scales down, tall is capped, small is not upscaled`, async ({ page }) => {
    await page.setViewportSize({ width, height: 844 });
    await page.goto("/tests/mermaid.html?only=wide,tall,flowchart");
    const blocks = page.locator(".mermaid-block");
    await expect(blocks).toHaveCount(3);
    const vh = 844;
    for (let i = 0; i < 3; i++) {
      const block = blocks.nth(i);
      await expect(block).toHaveAttribute("data-state", "ready", { timeout: 15_000 });
      const img = block.locator("img.mermaid-svg");
      await expect.poll(() => img.evaluate((el: HTMLImageElement) => el.complete && el.naturalWidth > 0)).toBe(true);
      const m = await img.evaluate((el: HTMLImageElement) => {
        const r = el.getBoundingClientRect(), c = el.parentElement!.getBoundingClientRect();
        return { w: r.width, h: r.height, natW: el.width ? Number(el.getAttribute("width")) : 0, natH: Number(el.getAttribute("height")), canvasW: c.width, scroll: el.parentElement!.scrollWidth - el.parentElement!.clientWidth };
      });
      expect(m.scroll).toBeLessThanOrEqual(0);
      expect(m.w).toBeLessThanOrEqual(m.canvasW);
      expect(m.w).toBeLessThanOrEqual(m.natW + 1);
      expect(m.h).toBeLessThanOrEqual(vh * 0.6 + 1);
      expect(Math.abs(m.w / m.h - m.natW / m.natH)).toBeLessThan(0.02 * (m.natW / m.natH) + 0.01);
      await block.screenshot({ path: path.join(shots, `fit-${width}-${i}.png`) });
    }
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
    // Expanded view opens fitted to the screen.
    await blocks.nth(0).getByRole("button", { name: "Expand diagram" }).click();
    const zoom = page.getByRole("dialog", { name: "Diagram", exact: true }).locator(".mermaid-zoom");
    await expect(zoom).toBeVisible();
    await expect.poll(async () => (await zoom.boundingBox())!.width).toBeLessThanOrEqual(width);
    await page.keyboard.press("Escape");
  });
}

test("Pele reflows the same flowchart in a narrow pane and follows Orb's palette", async ({ page }) => {
  await page.goto("/tests/mermaid.html?only=flowchart");
  const image = page.locator("img.mermaid-svg");
  await expect(image).toBeVisible();
  const read = () => image.evaluate((img: HTMLImageElement) => {
    const svg = new DOMParser().parseFromString(decodeURIComponent(img.src.split(",").slice(1).join(",")), "image/svg+xml").documentElement;
    return {
      pele: svg.classList.contains("pele-flowchart"),
      foreground: (svg as SVGElement).style.getPropertyValue("--pele-fg"),
      portrait: img.naturalHeight > img.naturalWidth,
      labels: Array.from(svg.querySelectorAll("text"), t => t.textContent),
    };
  });
  const wide = await read();
  expect(wide.pele).toBe(true);
  expect(wide.foreground).toMatch(/^#[a-f0-9]{6}$/i);
  expect(wide.portrait).toBe(false);
  await page.locator("main").evaluate(el => el.style.width = "390px");
  await expect.poll(async () => (await read()).portrait).toBe(true);
  expect((await read()).labels).toEqual(expect.arrayContaining(["Prompt", "Run tool", "Answer"]));
  await page.evaluate(() => document.documentElement.dataset.theme = "light");
  await expect.poll(async () => (await read()).foreground).not.toBe(wide.foreground);
  await page.locator("main").evaluate(el => el.style.width = "");
  await expect.poll(async () => (await read()).portrait).toBe(false);
});
