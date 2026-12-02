/**
 * Version-skew notice rule (docs/specs/version-skew.md), checked against the
 * fixture iOS and Android load too.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { buildSkew, buildSkewMessage, SKEW_AGE_SECONDS, SKEW_COMMITS, stampNumber, type BuildStamp } from "../src/buildSkew";

type Case = {
  name: string;
  client: BuildStamp;
  core: BuildStamp & { client_commits_behind?: number };
  skew: { reason: "commits" | "age"; commits_behind: number | null; hours_behind: number | null } | null;
  message?: string;
};
const fixture = JSON.parse(readFileSync(
  join(dirname(fileURLToPath(import.meta.url)), "..", "..", "shared", "orb-spec", "fixtures", "version-skew.json"),
  "utf8",
)) as { commits_threshold: number; age_threshold_seconds: number; cases: Case[] };

describe("shared/orb-spec/fixtures/version-skew.json", () => {
  it("uses the same thresholds", () => {
    expect(SKEW_COMMITS).toBe(fixture.commits_threshold);
    expect(SKEW_AGE_SECONDS).toBe(fixture.age_threshold_seconds);
  });
  for (const c of fixture.cases) {
    it(c.name, () => {
      const skew = buildSkew(c.client, { ...c.core, clientCommitsBehind: c.core.client_commits_behind ?? null });
      expect(skew).toEqual(c.skew && { reason: c.skew.reason, commitsBehind: c.skew.commits_behind, hoursBehind: c.skew.hours_behind });
      if (skew) expect(buildSkewMessage(skew)).toBe(c.message);
    });
  }
});

it("reads build stamps from defines and health fields", () => {
  expect(stampNumber("1764500000")).toBe(1764500000);
  expect(stampNumber(2359)).toBe(2359);
  for (const unknown of ["", " ", "0", "abc", null, undefined, -3, 1.5]) expect(stampNumber(unknown)).toBeNull();
});
