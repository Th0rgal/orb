import { expect, test } from "@playwright/test";
import { longConversation, openConversation, sideMissionId } from "./btwSideFixture";

test.use({ viewport: { width: 1578, height: 983 }, deviceScaleFactor: 1.6 });

test("side pane table links, commit links and pasted URLs use a single native handoff", async ({ page }) => {
  await page.addInitScript(id => {
    const key = "orb.btw:v1:" + JSON.stringify([location.origin, "authenticated", id]);
    const history = [{
      id: "links", question: "Check https://example.org/demo.",
      answer: "| Repository | Commit |\n|---|---|\n| [Owner/repo](https://example.org/repo) | [`abc123`](https://example.org/commit) |",
    }];
    localStorage.setItem(key, JSON.stringify({ history, open: true, docked: true, draft: "", queue: [] }));
  }, sideMissionId);
  await openConversation(page, "dark", longConversation);
  const thread = page.locator(".btw-sidebar .btw-thread");
  const link = thread.getByRole("link", { name: "Owner/repo" });
  await expect(link).toBeVisible();
  const calls: string[] = [];
  await page.exposeFunction("recordLink", (url: string) => calls.push(url));
  await page.evaluate(() => {
    const host = window as any;
    host.__ORB_DESKTOP__ = { core: { invoke: async (cmd: string, args: {url: string}) => {
      if (cmd === "open_url" && await host.recordLink(args.url) === 1) throw Error("offline");
    } } };
  });
  await expect(link).toHaveJSProperty("draggable", false);
  await link.hover();
  await expect(link).toHaveCSS("cursor", "pointer");
  // Use raw coordinates so Playwright cannot scroll or reposition the target.
  for (const width of [1410, 1540, 1370, 1500]) {
    await page.setViewportSize({ width, height: 880 });
    await expect(link).toBeInViewport();
    const box = (await link.boundingBox())!;
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await expect.poll(() => link.evaluate(el => el.matches(":hover") &&
      getComputedStyle(el).cursor === "pointer")).toBe(true);
  }
  await page.mouse.down();
  await page.mouse.up();
  await page.getByRole("button", { name: "Retry", exact: true }).click();
  await expect(page.getByText("Sent link to browser")).toBeVisible();
  await thread.locator("a code").click();
  await thread.getByRole("link", { name: "https://example.org/demo" }).press("Enter");
  await expect.poll(() => calls).toEqual(["repo", "repo", "commit", "demo"].map(p => "https://example.org/" + p));
});
