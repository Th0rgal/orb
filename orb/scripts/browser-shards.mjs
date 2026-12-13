import { relative } from "node:path";

// Allocate whole files to keep Playwright's serial suites and hooks together.
// Timings are costs only. Every file discovered by Playwright must run.
export function balance(suites, { overheadMs, fileMs, defaultCaseMs }) {
  const count = suite => suite.specs.reduce((n, spec) => n + spec.tests.length, 0)
    + (suite.suites ?? []).reduce((n, child) => n + count(child), 0);
  const files = suites.map(suite => ({
    file: suite.file,
    ms: fileMs[suite.file] ?? defaultCaseMs * count(suite),
  }));
  files.sort((a, b) => b.ms - a.ms || (a.file < b.file ? -1 : 1));
  const shards = overheadMs.map(ms => ({ ms, files: [] }));
  for (const [index, { file, ms }] of files.entries()) {
    const empty = shards.filter(shard => !shard.files.length);
    const candidates = files.length - index === empty.length ? empty : shards;
    const next = candidates.reduce((a, b) => a.ms <= b.ms ? a : b);
    next.files.push(file);
    next.ms += ms;
  }
  return shards;
}

// Log compact timing evidence before the kernel suites reset test-results/.
// Only successful runs contribute. Include all attempts in the elapsed cost.
export default class FileTimings {
  files = new Map();
  seen = new Set();
  onBegin(config) {
    this.root = config.rootDir;
  }
  onTestEnd(test, result) {
    this.seen.add(test.id);
    // Shared helper declarations can live outside the owning spec file.
    let suite = test.parent;
    while (suite.type !== "file") suite = suite.parent;
    const file = relative(this.root, suite.location.file);
    this.files.set(file, (this.files.get(file) ?? 0) + result.duration);
  }
  onEnd(result) {
    if (result.status !== "passed") return;
    const expected = JSON.parse(process.env.ORB_BROWSER_EXPECTED);
    if (expected.length !== this.seen.size || expected.some(id => !this.seen.has(id))) {
      console.error("Playwright ran different tests than the shard plan");
      return { status: "failed" };
    }
    console.log("ORB_BROWSER_FILE_MS", JSON.stringify(Object.fromEntries(this.files)));
  }
}

export function refresh(weights, logs) {
  const samples = new Map();
  for (const log of logs) {
    const lines = [...log.matchAll(/ORB_BROWSER_FILE_MS (\{.*\})/g)];
    if (lines.length !== weights.overheadMs.length) throw new Error("Expected one complete matrix per log");
    const seen = new Set();
    for (const [, json] of lines) {
      for (const [file, ms] of Object.entries(JSON.parse(json))) {
        if (seen.has(file) || !Number.isFinite(ms) || ms < 0) throw new Error(`Invalid timing for ${file}`);
        seen.add(file);
        if (!samples.has(file)) samples.set(file, []);
        samples.get(file).push(ms);
      }
    }
  }
  const fileMs = { ...weights.fileMs };
  for (const [file, values] of samples) {
    if (values.length < 3) continue;
    values.sort((a, b) => a - b);
    const mid = Math.floor(values.length / 2);
    fileMs[file] = values.length % 2 ? values[mid] : Math.round((values[mid - 1] + values[mid]) / 2);
  }
  return { ...weights, fileMs };
}
