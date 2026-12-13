import { describe, expect, it, vi } from "vitest";
import FileTimings, { balance, refresh } from "../scripts/browser-shards.mjs";

const suite = (file: string, n = 1) => ({ file, specs: [{ tests: Array(n) }] });
const weights = { overheadMs: [5, 0], defaultCaseMs: 1, fileMs: { stale: 999, slow: 9 } };

describe("browser shard selection", () => {
  it("uses measured costs, reserved kernel time and nested counts for new files", () => {
    const suites = [suite("slow"), suite("other"), { ...suite("new"), suites: [suite("child", 3)] }];
    const plan = balance(suites, weights);
    expect(plan).toEqual([{ ms: 10, files: ["new", "other"] }, { ms: 9, files: ["slow"] }]);
    expect(balance(suites.reverse(), weights)).toEqual(plan);
  });

  it("partitions every discovered file once, including fresh files and tied costs", () => {
    const suites = Array.from({ length: 60 }, (_, i) => suite(`file-${i}`));
    const plan = balance(suites, { ...weights, overheadMs: [500, 7, 0, 0, 0, 0] });
    expect(plan.every(shard => shard.files.length)).toBe(true);
    expect(plan.flatMap(shard => shard.files).sort()).toEqual(suites.map(s => s.file).sort());
    expect(balance(suites.reverse(), { ...weights, overheadMs: [500, 7, 0, 0, 0, 0] })).toEqual(plan);
  });

  it("gathers retry times under the spec owning a shared helper", () => {
    const reporter = new FileTimings();
    reporter.onBegin({ rootDir: "/tests" });
    const spec = { type: "file", location: { file: "/tests/dialog.spec.ts" } };
    const test = { location: { file: "/tests/helper.ts" }, parent: { type: "describe", parent: spec } };
    reporter.onTestEnd(test, { duration: 7 });
    reporter.onTestEnd(test, { duration: 9 });
    expect([...reporter.files]).toEqual([["dialog.spec.ts", 16]]);
  });

  it("fails closed if a nominally green run omitted or replaced a test", () => {
    const reporter = new FileTimings();
    vi.stubEnv("ORB_BROWSER_EXPECTED", JSON.stringify(["test1", "test2"]));
    const error = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      reporter.seen.add("test1");
      expect(reporter.onEnd({ status: "passed" })).toEqual({ status: "failed" });
      reporter.seen.add("other");
      expect(reporter.onEnd({ status: "passed" })).toEqual({ status: "failed" });
      expect(reporter.onEnd({ status: "failed" })).toBeUndefined();
    } finally {
      error.mockRestore();
      vi.unstubAllEnvs();
    }
  });

  it("uses medians and refuses partial or overlapping timing inputs", () => {
    const log = (ms: number) => `prefix ORB_BROWSER_FILE_MS {"slow":${ms}}\nORB_BROWSER_FILE_MS {"other":2}`;
    expect(refresh(weights, [log(40), log(50), log(1)]).fileMs).toEqual({ stale: 999, slow: 40, other: 2 });
    expect(() => refresh(weights, ["ORB_BROWSER_FILE_MS {}"])).toThrow(/complete matrix/);
    expect(() => refresh(weights, [log(1).replace("other", "slow")])).toThrow(/Invalid timing/);
  });
});
