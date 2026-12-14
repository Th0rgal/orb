// Copied next to the pinned Playwright config. Only the server command differs.
import pinned from "./playwright.leanui-reference.config";

export default {
  ...pinned,
  webServer: { ...pinned.webServer, command: "node leanui_reference_server.mjs" },
};
