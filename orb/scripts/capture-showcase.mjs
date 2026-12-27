#!/usr/bin/env node
/**
 * Deterministic Showcase Media Capture Script for Orb.
 *
 * Drives `orb` (`?demo=1&preset=showcase&freeze=1`) via Playwright against a
 * local Vite preview/dev server at 1440x900 (deviceScaleFactor: 2), asserting
 * zero external network requests.
 *
 * Captures crisp WebP screenshots into `screenshots/` (or `--out-dir`) and
 * syncs copies into `docs-site/public/images/`:
 *   - orb-desktop.webp   (main Verity showcase mission, Worked fold, Lean 4 diff)
 *   - orb-providers.webp (Providers / Inference tab with mock accounts & quota bars)
 *   - orb-setup.webp     (New Agent / Setup or Inbox view)
 *
 * Optionally records a scripted ~15-second showcase tour video and converts
 * WebM -> compact MP4 (`orb-showcase.mp4`) via ffmpeg if installed.
 */

import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ORB_DIR = path.resolve(__dirname, "..");
const REPO_ROOT = path.resolve(ORB_DIR, "..");

const DEMO_QUERY = "?demo=1&preset=showcase&freeze=1";
const VIEWPORT = { width: 1440, height: 900 };
const DEVICE_SCALE_FACTOR = 2;

function parseArgs(argv) {
  const opts = {
    outDir: path.join(REPO_ROOT, "screenshots"),
    docsImagesDir: path.join(REPO_ROOT, "docs-site", "public", "images"),
    videoOut: null,
    skipVideo: false,
    syncDocs: true,
    port: 4173,
    serverMode: "auto", // "auto" | "preview" | "dev"
    help: false,
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--help" || arg === "-h") {
      opts.help = true;
    } else if (arg === "--skip-video") {
      opts.skipVideo = true;
    } else if (arg === "--no-sync-docs") {
      opts.syncDocs = false;
    } else if (arg === "--out-dir") {
      const next = argv[++i];
      if (!next) throw new Error("--out-dir requires a path argument");
      opts.outDir = path.resolve(next);
    } else if (arg.startsWith("--out-dir=")) {
      opts.outDir = path.resolve(arg.slice("--out-dir=".length));
    } else if (arg === "--docs-images-dir") {
      const next = argv[++i];
      if (!next) throw new Error("--docs-images-dir requires a path argument");
      opts.docsImagesDir = path.resolve(next);
    } else if (arg.startsWith("--docs-images-dir=")) {
      opts.docsImagesDir = path.resolve(arg.slice("--docs-images-dir=".length));
    } else if (arg === "--video-out") {
      const next = argv[++i];
      if (!next) throw new Error("--video-out requires a path argument");
      opts.videoOut = path.resolve(next);
    } else if (arg.startsWith("--video-out=")) {
      opts.videoOut = path.resolve(arg.slice("--video-out=".length));
    } else if (arg === "--port") {
      const next = argv[++i];
      if (!next || !/^\d+$/.test(next)) throw new Error("--port requires an integer");
      opts.port = Number(next);
    } else if (arg.startsWith("--port=")) {
      const val = arg.slice("--port=".length);
      if (!/^\d+$/.test(val)) throw new Error("--port requires an integer");
      opts.port = Number(val);
    } else if (arg === "--server-mode") {
      const next = argv[++i];
      if (!["auto", "preview", "dev"].includes(next)) {
        throw new Error("--server-mode must be one of: auto, preview, dev");
      }
      opts.serverMode = next;
    } else if (arg.startsWith("--server-mode=")) {
      const val = arg.slice("--server-mode=".length);
      if (!["auto", "preview", "dev"].includes(val)) {
        throw new Error("--server-mode must be one of: auto, preview, dev");
      }
      opts.serverMode = val;
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }

  if (!opts.videoOut) {
    opts.videoOut = path.join(opts.outDir, "orb-showcase.mp4");
  }
  return opts;
}

function printHelp() {
  console.log(`Usage: node orb/scripts/capture-showcase.mjs [options]

Options:
  --out-dir <path>          Directory for captured WebP screenshots (default: screenshots/)
  --docs-images-dir <path>  Directory to sync WebP copies (default: docs-site/public/images/)
  --no-sync-docs            Do not sync WebP copies into docs-site/public/images/
  --video-out <path>        Output path for orb-showcase.mp4 (default: <out-dir>/orb-showcase.mp4)
  --skip-video              Skip recording the ~15-second showcase tour video
  --port <number>           Local Vite server port (default: 4173)
  --server-mode <mode>      Server mode: auto | preview | dev (default: auto)
  -h, --help                Show this help message
`);
}

function hasCommand(cmd) {
  const res = spawnSync(cmd, ["-version"], { stdio: "ignore" });
  if (res.error && res.error.code === "ENOENT") return false;
  return true;
}

function isAllowedUrl(rawUrl, port) {
  if (
    rawUrl.startsWith("data:") ||
    rawUrl.startsWith("blob:") ||
    rawUrl.startsWith("about:")
  ) {
    return true;
  }
  try {
    const parsed = new URL(rawUrl);
    const allowedHosts = new Set(["127.0.0.1", "localhost", "[::1]"]);
    if (!["http:", "https:", "ws:", "wss:"].includes(parsed.protocol)) {
      return false;
    }
    if (!allowedHosts.has(parsed.hostname)) {
      return false;
    }
    if (parsed.port && Number(parsed.port) !== port) {
      return false;
    }
    return true;
  } catch {
    return false;
  }
}

function waitForServer(url, timeoutMs = 30_000) {
  const deadline = Date.now() + timeoutMs;
  return new Promise((resolve, reject) => {
    const poll = () => {
      const req = http.get(url, (res) => {
        res.resume();
        if (res.statusCode && res.statusCode < 500) {
          resolve();
        } else if (Date.now() < deadline) {
          setTimeout(poll, 250);
        } else {
          reject(new Error(`Server at ${url} returned status ${res.statusCode}`));
        }
      });
      req.on("error", () => {
        if (Date.now() < deadline) {
          setTimeout(poll, 250);
        } else {
          reject(new Error(`Timed out waiting for local Vite server at ${url}`));
        }
      });
      req.end();
    };
    poll();
  });
}

function startViteServer(port, serverMode) {
  const hasDist = fs.existsSync(path.join(ORB_DIR, "dist", "index.html"));
  const mode = serverMode === "auto" ? (hasDist ? "preview" : "dev") : serverMode;
  const viteBin = path.join(ORB_DIR, "node_modules", ".bin", "vite");

  const cmd = fs.existsSync(viteBin) ? viteBin : "pnpm";
  const args = fs.existsSync(viteBin)
    ? mode === "preview"
      ? ["preview", "--host", "127.0.0.1", "--port", String(port), "--strictPort"]
      : ["--host", "127.0.0.1", "--port", String(port), "--strictPort"]
    : mode === "preview"
      ? ["exec", "vite", "preview", "--host", "127.0.0.1", "--port", String(port), "--strictPort"]
      : ["exec", "vite", "--host", "127.0.0.1", "--port", String(port), "--strictPort"];

  console.log(`[showcase] Starting Vite (${mode}) on http://127.0.0.1:${port}`);
  const child = spawn(cmd, args, {
    cwd: ORB_DIR,
    stdio: ["ignore", "pipe", "pipe"],
    env: { ...process.env, FORCE_COLOR: "0" },
  });

  let stderrBuf = "";
  child.stderr.on("data", (chunk) => {
    stderrBuf += chunk.toString();
    if (stderrBuf.length > 8192) stderrBuf = stderrBuf.slice(-8192);
  });

  return {
    child,
    mode,
    getStderr: () => stderrBuf,
    stop: async () => {
      if (child.exitCode !== null || child.killed) return;
      child.kill("SIGTERM");
      await new Promise((resolve) => {
        const timer = setTimeout(() => {
          if (child.exitCode === null) child.kill("SIGKILL");
          resolve();
        }, 5000);
        child.once("exit", () => {
          clearTimeout(timer);
          resolve();
        });
      });
    },
  };
}

function encodePngToWebp(pngPath, webpPath) {
  fs.mkdirSync(path.dirname(webpPath), { recursive: true });
  const tmpWebp = `${webpPath}.tmp.${process.pid}.webp`;

  let encoded = false;
  if (hasCommand("cwebp")) {
    const res = spawnSync("cwebp", ["-q", "90", "-m", "6", "-quiet", pngPath, "-o", tmpWebp], {
      encoding: "utf8",
    });
    if (res.status === 0) {
      encoded = true;
    } else {
      console.warn(`[showcase] cwebp failed: ${res.stderr?.trim() || res.status}`);
    }
  }

  if (!encoded && hasCommand("ffmpeg")) {
    const res = spawnSync(
      "ffmpeg",
      ["-y", "-loglevel", "error", "-i", pngPath, "-c:v", "libwebp", "-quality", "90", "-compression_level", "6", tmpWebp],
      { encoding: "utf8" },
    );
    if (res.status === 0) {
      encoded = true;
    } else {
      throw new Error(`ffmpeg WebP conversion failed: ${res.stderr?.trim() || res.status}`);
    }
  }

  if (!encoded) {
    throw new Error(
      `Neither 'cwebp' nor 'ffmpeg' is available to encode ${path.basename(webpPath)}`,
    );
  }

  const stat = fs.statSync(tmpWebp);
  if (stat.size <= 0) {
    fs.rmSync(tmpWebp, { force: true });
    throw new Error(`Encoded WebP file is empty: ${webpPath}`);
  }
  fs.renameSync(tmpWebp, webpPath);
  return stat.size;
}

function probeVideoDimensions(videoPath) {
  if (!hasCommand("ffprobe")) return null;
  const res = spawnSync(
    "ffprobe",
    [
      "-v", "error",
      "-select_streams", "v:0",
      "-show_entries", "stream=width,height",
      "-of", "csv=p=0:s=x",
      videoPath,
    ],
    { encoding: "utf8" },
  );
  if (res.status !== 0) {
    throw new Error(`ffprobe failed on ${videoPath}: ${res.stderr?.trim() || res.status}`);
  }
  const match = /^(\d+)x(\d+)$/.exec((res.stdout || "").trim());
  if (!match) {
    throw new Error(`Unexpected ffprobe output for ${videoPath}: ${res.stdout}`);
  }
  const width = Number(match[1]);
  const height = Number(match[2]);
  if (width <= 0 || height <= 0) {
    throw new Error(`Invalid video dimensions ${width}x${height} for ${videoPath}`);
  }
  return { width, height };
}

function convertWebmToMp4(webmPath, mp4OutPath) {
  if (!hasCommand("ffmpeg")) {
    console.warn(
      `[showcase] ffmpeg is not installed; skipping MP4 conversion (raw WebM at ${webmPath})`,
    );
    return { converted: false, path: webmPath, size: fs.statSync(webmPath).size };
  }

  fs.mkdirSync(path.dirname(mp4OutPath), { recursive: true });
  const tmpMp4 = `${mp4OutPath}.tmp.${process.pid}.mp4`;

  const res = spawnSync(
    "ffmpeg",
    [
      "-y",
      "-loglevel", "error",
      "-i", webmPath,
      "-c:v", "libx264",
      "-pix_fmt", "yuv420p",
      "-crf", "24",
      "-preset", "slow",
      "-movflags", "+faststart",
      "-an",
      tmpMp4,
    ],
    { encoding: "utf8" },
  );

  if (res.status !== 0) {
    fs.rmSync(tmpMp4, { force: true });
    throw new Error(`ffmpeg MP4 conversion failed: ${res.stderr?.trim() || res.status}`);
  }

  const stat = fs.statSync(tmpMp4);
  if (stat.size <= 0) {
    fs.rmSync(tmpMp4, { force: true });
    throw new Error(`Converted MP4 is empty: ${tmpMp4}`);
  }

  const dims = probeVideoDimensions(tmpMp4);
  fs.renameSync(tmpMp4, mp4OutPath);
  return { converted: true, path: mp4OutPath, size: stat.size, dims };
}

async function waitForUiReady(page) {
  await page.waitForSelector("#orb-sidebar, .sb-main-nav, main, [data-testid='orb-app']", {
    timeout: 20_000,
  });
  await page.evaluate(async () => {
    if (document.fonts && document.fonts.ready) {
      await document.fonts.ready;
    }
  });
  await page.waitForTimeout(500);
}

/** Loaded content has painted, and nothing on the page reports a failure. */
async function settle(page) {
  await page.waitForLoadState("networkidle");
  await page.waitForTimeout(500);
  // The preset switch is for people trying the demo, not part of the product. The header is redrawn
  // as pages load, so hide it last.
  await page.evaluate(() => document.querySelectorAll(".demo-pill").forEach((pill) => pill.style.setProperty("display", "none", "important")));
  if (await page.locator(".demo-pill").first().isVisible()) throw new Error("The demo preset switch is in the picture");
  const alerts = await page.locator("[role=alert]:visible").allInnerTexts();
  if (alerts.length) throw new Error(`The page shows an error: ${alerts.join(" | ")}`);
}

async function clickFirstVisible(page, selectors) {
  for (const selector of selectors) {
    const locator = page.locator(selector).first();
    if ((await locator.count()) > 0 && (await locator.isVisible())) {
      await locator.click();
      return true;
    }
  }
  return false;
}

async function attachZeroExternalNetworkGuard(context, port, violations) {
  await context.route("**/*", async (route) => {
    const url = route.request().url();
    if (!isAllowedUrl(url, port)) {
      violations.push(url);
      await route.abort("blockedbyclient");
      return;
    }
    await route.continue();
  });
}

async function captureScreenshots(browser, baseUrl, port, opts, tmpDir, externalViolations) {
  const context = await browser.newContext({
    viewport: VIEWPORT,
    deviceScaleFactor: DEVICE_SCALE_FACTOR,
    reducedMotion: "reduce",
  });
  await attachZeroExternalNetworkGuard(context, port, externalViolations);

  const page = await context.newPage();
  const captured = [];

  try {
    await page.goto(`${baseUrl}/${DEMO_QUERY}`, { waitUntil: "networkidle", timeout: 30_000 });
    await waitForUiReady(page);

    // 1. Main Verity showcase mission with Worked fold, Lean 4 diff, colored sidebar
    await clickFirstVisible(page, [
      "[data-project-navigation] button.row.agent:has-text('Verity')",
      "#orb-sidebar button:has-text('Verity')",
    ]);
    // The project tree and the highlighted proof both load after the first paint.
    await page.locator("#orb-sidebar").getByText("lakefile.lean").waitFor({ timeout: 15_000 });
    await page.waitForFunction(() => document.querySelectorAll(".scroll pre span[class], .scroll pre span[style]").length > 0, null, { timeout: 15_000 });
    await settle(page);

    const desktopPng = path.join(tmpDir, "orb-desktop.png");
    await page.screenshot({ path: desktopPng, type: "png" });
    const desktopWebp = path.join(opts.outDir, "orb-desktop.webp");
    const desktopSize = encodePngToWebp(desktopPng, desktopWebp);
    captured.push({ name: "orb-desktop.webp", path: desktopWebp, size: desktopSize });

    // 2. Providers / Inference tab with mock accounts & quota bars
    const openedProviders = await clickFirstVisible(page, [
      "#orb-sidebar button.row:has-text('Inference')",
      "#orb-sidebar button.row:has-text('Providers')",
      "button:has-text('Inference')",
      "button:has-text('Providers')",
    ]);
    if (!openedProviders) {
      throw new Error("Could not find Inference / Providers navigation button in sidebar");
    }
    await page.getByText("Spark local GPU").first().waitFor({ timeout: 15_000 });
    await settle(page);

    const providersPng = path.join(tmpDir, "orb-providers.png");
    await page.screenshot({ path: providersPng, type: "png" });
    const providersWebp = path.join(opts.outDir, "orb-providers.webp");
    const providersSize = encodePngToWebp(providersPng, providersWebp);
    captured.push({ name: "orb-providers.webp", path: providersWebp, size: providersSize });

    // 3. New Agent / Setup (or Inbox fallback) view
    const openedSetup = await clickFirstVisible(page, [
      "#orb-sidebar button.row:has-text('New Agent')",
      "#orb-sidebar button.row:has-text('Inbox')",
      "button:has-text('New Agent')",
    ]);
    if (!openedSetup) {
      throw new Error("Could not find New Agent or Inbox navigation button in sidebar");
    }
    await page.locator(".new-agent").getByText("Opus 5.5").first().waitFor({ timeout: 15_000 });
    await settle(page);

    const setupPng = path.join(tmpDir, "orb-setup.png");
    await page.screenshot({ path: setupPng, type: "png" });
    const setupWebp = path.join(opts.outDir, "orb-setup.webp");
    const setupSize = encodePngToWebp(setupPng, setupWebp);
    captured.push({ name: "orb-setup.webp", path: setupWebp, size: setupSize });
  } finally {
    await context.close();
  }

  if (opts.syncDocs && opts.docsImagesDir) {
    fs.mkdirSync(opts.docsImagesDir, { recursive: true });
    for (const item of captured) {
      const dest = path.join(opts.docsImagesDir, item.name);
      if (path.resolve(item.path) !== path.resolve(dest)) {
        fs.copyFileSync(item.path, dest);
      }
    }
  }

  return captured;
}

async function captureTourVideo(browser, baseUrl, port, opts, tmpDir, externalViolations) {
  const videoDir = path.join(tmpDir, "video");
  fs.mkdirSync(videoDir, { recursive: true });

  const context = await browser.newContext({
    viewport: VIEWPORT,
    deviceScaleFactor: DEVICE_SCALE_FACTOR,
    recordVideo: { dir: videoDir, size: VIEWPORT },
  });
  await attachZeroExternalNetworkGuard(context, port, externalViolations);

  const page = await context.newPage();
  const video = page.video();

  try {
    // Scene 1 (~3s): Main Verity showcase mission
    await page.goto(`${baseUrl}/${DEMO_QUERY}`, { waitUntil: "networkidle", timeout: 30_000 });
    await waitForUiReady(page);
    await clickFirstVisible(page, [
      "[data-project-navigation] button.row.agent:has-text('Verity')",
      "#orb-sidebar button:has-text('Verity')",
    ]);
    await page.waitForTimeout(2800);

    // Scene 2 (~3s): Inspect transcript & Worked fold / Lean 4 diff
    await page.evaluate(() => {
      const scroller = document.querySelector(".scroll");
      if (scroller) scroller.scrollBy({ top: 320, behavior: "smooth" });
    });
    await page.waitForTimeout(1500);
    await page.evaluate(() => {
      const scroller = document.querySelector(".scroll");
      if (scroller) scroller.scrollBy({ top: -320, behavior: "smooth" });
    });
    await page.waitForTimeout(1500);

    // Scene 3 (~2.5s): Docked /btw side-agent tab
    const btwToggle = page.locator("button[aria-label='Side question']").first();
    if ((await btwToggle.count()) > 0 && (await btwToggle.isVisible())) {
      const expanded = await btwToggle.getAttribute("aria-expanded");
      if (expanded !== "true") {
        await btwToggle.click();
      }
    }
    await page.waitForTimeout(2500);

    // Scene 4 (~2.5s): Providers / Inference tab
    await clickFirstVisible(page, [
      "#orb-sidebar button.row:has-text('Inference')",
      "#orb-sidebar button.row:has-text('Providers')",
    ]);
    await page.waitForTimeout(2500);

    // Scene 5 (~2s): Inbox view (if present)
    const openedInbox = await clickFirstVisible(page, [
      "#orb-sidebar button.row:has-text('Inbox')",
    ]);
    await page.waitForTimeout(openedInbox ? 2000 : 1000);

    // Scene 6 (~2s): New Agent setup composer
    await clickFirstVisible(page, [
      "#orb-sidebar button.row:has-text('New Agent')",
    ]);
    await page.waitForTimeout(2000);
  } finally {
    await context.close();
  }

  const rawWebmPath = await video.path();
  if (!rawWebmPath || !fs.existsSync(rawWebmPath) || fs.statSync(rawWebmPath).size <= 0) {
    throw new Error("Playwright did not produce a non-empty showcase tour WebM recording");
  }

  return convertWebmToMp4(rawWebmPath, opts.videoOut);
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) {
    printHelp();
    return;
  }

  fs.mkdirSync(opts.outDir, { recursive: true });
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "orb-showcase-"));
  const baseUrl = `http://127.0.0.1:${opts.port}`;
  const externalViolations = [];

  const server = startViteServer(opts.port, opts.serverMode);
  let browser;

  try {
    await waitForServer(baseUrl, 30_000);

    const { chromium } = await import("@playwright/test");
    browser = await chromium.launch({ headless: true, executablePath: process.env.CHROME_PATH || undefined });

    const screenshots = await captureScreenshots(
      browser,
      baseUrl,
      opts.port,
      opts,
      tmpDir,
      externalViolations,
    );
    for (const item of screenshots) {
      console.log(`[showcase] Captured ${item.name} (${item.size} bytes) -> ${item.path}`);
    }

    if (!opts.skipVideo) {
      const videoResult = await captureTourVideo(
        browser,
        baseUrl,
        opts.port,
        opts,
        tmpDir,
        externalViolations,
      );
      if (videoResult.converted) {
        const dimsStr = videoResult.dims
          ? ` ${videoResult.dims.width}x${videoResult.dims.height}`
          : "";
        console.log(
          `[showcase] Recorded tour video (${videoResult.size} bytes${dimsStr}) -> ${videoResult.path}`,
        );
      } else {
        console.log(`[showcase] Recorded tour WebM (${videoResult.size} bytes) -> ${videoResult.path}`);
      }
    }

    if (externalViolations.length > 0) {
      const unique = [...new Set(externalViolations)];
      throw new Error(
        `Detected ${unique.length} external network request(s) during offline demo capture:\n` +
          unique.map((u) => `  - ${u}`).join("\n"),
      );
    }

    console.log("[showcase] Zero external network requests verified.");
  } catch (err) {
    const stderr = server.getStderr();
    if (stderr.trim()) {
      console.error(`[showcase] Vite server stderr:\n${stderr.trim()}`);
    }
    throw err;
  } finally {
    if (browser) {
      await browser.close().catch(() => {});
    }
    await server.stop();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error(`[showcase] ERROR: ${err instanceof Error ? err.message : String(err)}`);
  process.exit(1);
});
