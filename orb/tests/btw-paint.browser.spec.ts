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
