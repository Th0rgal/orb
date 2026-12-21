import { defineConfig } from "@playwright/test";

const port = process.env.ORB_DEMO_PORT || "1439";

export default defineConfig({
  testDir: "./tests",
  testMatch: "demo-e2e.browser.spec.ts",
  workers: 1,
  retries: process.env.CI ? 1 : 0,
  use: {
    baseURL: `http://127.0.0.1:${port}`,
    viewport: { width: 1280, height: 860 },
  },
  webServer: {
    command: `pnpm dev --host 127.0.0.1 --port ${port}`,
    url: `http://127.0.0.1:${port}`,
    reuseExistingServer: false,
  },
});
