import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { balance, refresh } from "./browser-shards.mjs";

const cli = fileURLToPath(import.meta.resolve("@playwright/test/cli"));
const args = process.argv.slice(2);
const shard = /^--shard=(\d+)\/(\d+)$/.exec(args[0]);
const weights = JSON.parse(readFileSync(new URL("../benchmarks/browser-shards.json", import.meta.url), "utf8"));

if (args[0] === "--refresh-timings") {
  if (args.length < 4) throw new Error("Pass at least three recent complete CI logs");
  const logs = args.slice(1).map(path => readFileSync(path, "utf8"));
  console.log(JSON.stringify(refresh(weights, logs), null, 2));
  process.exit(0);
}

// Change only the CI invocation and its dry run. Filters, alternate configs
// and other matrix widths keep Playwright's own selection semantics.
if (shard && Number(shard[2]) === weights.overheadMs.length
    && args.slice(1).every(arg => arg === "--list" || arg === "--reporter=json")) {
  const env = { ...process.env };
  for (const key of Object.keys(env)) if (key.startsWith("PLAYWRIGHT_JSON_")) delete env[key];
  const listing = JSON.parse(execFileSync(process.execPath, [cli, "test", "--list", "--reporter=json"], {
    env, maxBuffer: 16 * 1024 * 1024,
  }));
  const bin = balance(listing.suites, weights)[Number(shard[1]) - 1];
  if (!bin?.files.length) throw new Error(`Invalid or empty browser shard ${shard[0]}`);
  // Playwright interprets positional arguments as regular expressions.
  // Slash delimiters opt out of its default case-insensitive matching.
  args[0] = "/^(" + bin.files.map(file =>
    resolve(listing.config.rootDir, file).replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  ).join("|") + ")$/";
  if (process.env.CI && args.length === 1) {
    const ids = suite => [
      ...suite.specs.map(spec => spec.id),
      ...(suite.suites ?? []).flatMap(ids),
    ];
    const expected = listing.suites.filter(suite => bin.files.includes(suite.file)).flatMap(ids);
    process.env.ORB_BROWSER_EXPECTED = JSON.stringify(expected);
    args.push("--reporter=dot,./scripts/browser-shards.mjs");
  }
}

process.argv = [process.execPath, cli, "test", ...args];
await import("@playwright/test/cli");
