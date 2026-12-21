import { expect, test } from "@playwright/test";

const SENTINEL_URL = "https://sentinel.real-core.invalid";
const SENTINEL_JWT = "sentinel-jwt-token-do-not-mutate";

test.describe("Orb Demo Mode E2E", () => {
  test("exercises showcase & stress presets with zero external requests, zero WebSockets, and untouched localStorage", async ({ page }) => {
    const externalRequests: string[] = [];
    const openedWebSockets: string[] = [];

    page.on("request", (req) => {
      const url = req.url();
      if (
        !url.startsWith("http://127.0.0.1:") &&
        !url.startsWith("http://localhost:") &&
        !url.startsWith("data:") &&
        !url.startsWith("blob:")
      ) {
        externalRequests.push(url);
      }
    });

    page.on("websocket", (ws) => {
      const url = ws.url();
      // Ignore Vite dev-server HMR websocket (`ws://127.0.0.1:<port>/?token=...`)
      if (/^wss?:\/\/(127\.0\.0\.1|localhost):\d+\/\?token=/.test(url)) return;
      openedWebSockets.push(url);
    });

    // Prepopulate sentinel localStorage credentials before app boot
    await page.addInitScript(
      ({ apiUrl, jwt }) => {
        window.localStorage.setItem("orb.apiUrl", apiUrl);
        window.localStorage.setItem("orb.jwt", jwt);
      },
      { apiUrl: SENTINEL_URL, jwt: SENTINEL_JWT },
    );

    // 1. Open showcase preset with docked /btw
    await page.goto("/?demo=1&preset=showcase&btw=1&freeze=1");

    // Demo pill is visible
    await expect(page.getByTestId("demo-pill")).toBeVisible();
    await expect(page.getByTestId("demo-preset-showcase")).toHaveAttribute("aria-pressed", "true");

    // Projects rendered in sidebar
    await expect(page.getByText("Verity").first()).toBeVisible();
    await expect(page.getByText("LeanUI").first()).toBeVisible();
    await expect(page.getByText("Core").first()).toBeVisible();
    await expect(page.getByText("Paloma").first()).toBeVisible();

    // Active Verity mission content (Lean 4 proof & TS diff)
    await expect(page.getByText("transfer_preserves_total_supply").first()).toBeVisible();

    // 2. Providers / Inference tab
    await page.getByRole("button", { name: /Inference/i }).click();
    await expect(page.getByText(/Claude Opus 5\.5|Anthropic/i).first()).toBeVisible();
    await expect(page.getByText(/Spark local GPU/i).first()).toBeVisible();

    // 3. Inbox tab
    await page.getByRole("button", { name: /Inbox/i }).click();
    await expect(page.getByRole("heading", { name: "Inbox" })).toBeVisible();
    await expect(page.getByText(/HiDPI fractional zoom scroll sync|Weekly fleet & quota digest/i).first()).toBeVisible();

    // 4. Switch to Stress preset via Demo pill
    await page.getByTestId("demo-preset-stress").click();
    await expect(page.getByTestId("demo-preset-stress")).toHaveAttribute("aria-pressed", "true");
    await expect(page.getByText(/Scroll-lock/i).first()).toBeVisible();

    // 5. Assert ZERO external requests & ZERO WebSockets
    expect(externalRequests).toEqual([]);
    expect(openedWebSockets).toEqual([]);

    // 6. Assert sentinel localStorage is completely unchanged
    const stored = await page.evaluate(() => ({
      apiUrl: window.localStorage.getItem("orb.apiUrl"),
      jwt: window.localStorage.getItem("orb.jwt"),
    }));
    expect(stored).toEqual({
      apiUrl: SENTINEL_URL,
      jwt: SENTINEL_JWT,
    });
  });
});
