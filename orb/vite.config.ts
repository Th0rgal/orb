import { execSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { defineConfig, type Plugin } from "vite";
import solid from "vite-plugin-solid";

function palomaPub(): Plugin {
  return {
    name: "paloma-pub",
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        if (req.url !== "/__paloma_pub") return next();
        try {
          res.setHeader("Content-Type", "text/plain");
          res.end(fs.readFileSync(path.join(os.homedir(), ".ssh/paloma.pub"), "utf8"));
        } catch {
          res.statusCode = 404;
          res.end("");
        }
      });
    },
  };
}

function testFixtureKernelBootstrap(): Plugin {
  return {
    name: "test-fixture-kernel-bootstrap",
    apply: "serve",
    transformIndexHtml(html, ctx) {
      if (!ctx.path.startsWith("/tests/")) return html;
      return html.replace(
        /<script\s+type="module"\s+src="([^"]+)"><\/script>/i,
        (_m, src: string) => {
          const target = src.startsWith("./") ? `/tests/${src.slice(2)}` : src;
          return `<script type="module">import { initializeKernel } from "/src/orbKernelAbi.ts"; await initializeKernel(); await import(${JSON.stringify(target)});</script>`;
        },
      );
    },
  };
}

/** Reproducible CI input identity, otherwise the short checkout commit or "dev". */
function buildId(): string {
  if (process.env.ORB_BUILD_ID) return process.env.ORB_BUILD_ID;
  try { return execSync("git rev-parse --short HEAD", { stdio: ["ignore", "pipe", "ignore"] }).toString().trim() || "dev"; } catch { return "dev"; }
}
const git = (args: string): string => {
  try { return execSync(`git ${args}`, { stdio: ["ignore", "pipe", "ignore"] }).toString().trim(); } catch { return ""; }
};
/** Commit time (epoch seconds) of this build, for the version-skew notice
 * (docs/specs/version-skew.md); "" when unknown. A build with a pinned
 * ORB_BUILD_ID (CI input hash, Nix) stays reproducible: it reads only the env. */
function buildTime(): string {
  if (process.env.ORB_BUILD_TIME !== undefined || process.env.ORB_BUILD_ID) return process.env.ORB_BUILD_TIME?.trim() ?? "";
  return git("show -s --format=%ct HEAD");
}
/** Commits on this build's history; "" when unknown or the clone is shallow (a shallow count lies). */
function buildCommits(): string {
  if (process.env.ORB_BUILD_COMMITS !== undefined || process.env.ORB_BUILD_ID) return process.env.ORB_BUILD_COMMITS?.trim() ?? "";
  return git("rev-parse --is-shallow-repository") === "false" ? git("rev-list --count HEAD") : "";
}
const pkg = JSON.parse(fs.readFileSync(new URL("./package.json", import.meta.url), "utf8")) as { version: string };

export default defineConfig({
  define: {
    "import.meta.env.VITE_ORB_VERSION": JSON.stringify(pkg.version),
    "import.meta.env.VITE_ORB_BUILD": JSON.stringify(buildId()),
    "import.meta.env.VITE_ORB_BUILD_TIME": JSON.stringify(buildTime()),
    "import.meta.env.VITE_ORB_BUILD_COMMITS": JSON.stringify(buildCommits()),
  },
  plugins: [solid(), palomaPub(), testFixtureKernelBootstrap()],
  clearScreen: false,
  // Code highlighting is loaded lazily, so the dev server would discover Prism
  // only once a transcript shows code and then reload the page mid-test.
  // Pre-bundle it up front (dev only; builds are unaffected).
  optimizeDeps: { include: [
    "prismjs",
    "prismjs/components/prism-python",
    "prismjs/components/prism-typescript",
    "prismjs/components/prism-rust",
    "prismjs/components/prism-bash",
    "prismjs/components/prism-json",
    "prismjs/components/prism-yaml",
    "prismjs/components/prism-sql",
    "prismjs/components/prism-go",
    "prismjs/components/prism-c",
    "prismjs/components/prism-cpp",
    "prismjs/components/prism-solidity",
    "prismjs/components/prism-toml",
    "prismjs/components/prism-diff",
  ] },
  // Polling also detects edits made by agent processes without macOS file events.
  server: { port: 1430, strictPort: true, watch: { usePolling: true, interval: 500, ignored: ["**/target/**", "**/dist/**"] } },
  worker: { format: "es" },
  build: { target: "safari15", manifest: true },
});
