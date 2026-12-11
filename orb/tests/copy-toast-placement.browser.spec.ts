import { expect, test, type Page } from "@playwright/test";
import { longConversation, openConversation } from "./btwSideFixture";

// The sidebar's "Copy mission ID" confirmation is an ordinary Toaster notification. It used to
// shrink to its text while the Toaster centred its box across the conversation and the /btw
// panel, so "Mission ID copied" floated on the seam between the two panels instead of where
// approvals and errors appear. Every notification now fills the same measured box.

type Box = { x: number; y: number; width: number; height: number };
const box = async (page: Page, selector: string): Promise<Box> => (await page.locator(selector).first().boundingBox())!;

for (const theme of ["dark", "light"] as const) {
  for (const side of [false, true]) {
    test(`Copy mission ID confirms in the shared notification box (${side ? "with /btw" : "one panel"}, ${theme})`, async ({ page }) => {
      await page.addInitScript(() => {
        (window as any).__copied = [];
        Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText: async (t: string) => { (window as any).__copied.push(t); } } });
      });
      await page.setViewportSize({ width: 1400, height: 860 });
      await openConversation(page, theme, longConversation);
      await expect(page.getByText("Verified stage 10.")).toBeVisible({ timeout: 20_000 });
      if (side) {
        await page.getByRole("button", { name: "Side question", exact: true }).click();
        await expect(page.getByPlaceholder(/Ask a side question/)).toBeVisible();
      }
      await page.locator(".sidebar").getByRole("button", { name: "Ledger hub build", exact: true }).click({ button: "right" });
      await page.getByRole("menuitem", { name: "Copy mission ID" }).click();

      const toast = page.locator(".toaster .toast", { hasText: "Mission ID copied" });
      await expect(toast).toBeVisible();
      await expect(page.locator(".toaster .toast")).toHaveCount(1);

      const toaster = await box(page, ".toaster");
      const card = await box(page, ".toaster .toast");
      // Same footprint as every other notification: the Toaster's measured box, not the text width.
      expect(Math.abs(card.x - toaster.x)).toBeLessThanOrEqual(1);
      expect(Math.abs(card.width - toaster.width)).toBeLessThanOrEqual(1);

      const center = card.x + card.width / 2;
      if (side) {
        // Centred across the conversation and the side panel together, spanning both.
        const main = await box(page, ".main");
        const btw = await box(page, ".btw-sidebar");
        expect(Math.abs(center - (main.x + btw.x + btw.width) / 2)).toBeLessThanOrEqual(2);
        expect(card.x).toBeLessThan(btw.x);
        expect(card.x + card.width).toBeGreaterThan(btw.x);
      } else {
        // Flush with the conversation column, directly above the composer.
        const composer = await box(page, ".dock .composer");
        expect(Math.abs(card.x - composer.x)).toBeLessThanOrEqual(1);
        expect(Math.abs(card.width - composer.width)).toBeLessThanOrEqual(1);
        expect(card.y + card.height).toBeLessThanOrEqual(composer.y);
      }
    });
  }
}
