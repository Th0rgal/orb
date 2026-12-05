import { initializeKernel } from "./orbKernelAbi";
import { startApp } from "./startup";
import { initTheme } from "./theme";

initTheme();
startApp(document.getElementById("root")!, initializeKernel, async () => {
  if (typeof location !== "undefined" && location.search.includes("migrate_1431=")) {
    const { migrateLinux1431Drafts } = await import("./linuxDraftMigration");
    await migrateLinux1431Drafts();
  }
  const { mountApp } = await import("./appEntry");
  await mountApp(document.getElementById("root")!);
});
