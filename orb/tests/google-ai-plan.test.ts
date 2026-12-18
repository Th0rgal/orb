import { describe, expect, it } from "vitest";
import { googlePlanChip, googlePlanStatusLabel, isGooglePlanModel, parseGooglePlanOverview, type GooglePlanLogin } from "../src/googleAiPlan";

const login = (over: Partial<GooglePlanLogin>): GooglePlanLogin => ({
  harness: "pi", status: "ok", detail: "", status_at: 0, connected_at: 0, parked_until: 0, in_use: false, ...over,
});

describe("Google AI Ultra plan per account", () => {
  it("reads Core's overview and drops malformed rows", () => {
    const o = parseGooglePlanOverview({
      pilot_end: 1799539200, ended: false,
      accounts: [
        { account_id: "a1", manage: true, logins: [
          { harness: "pi", status: "monthly_used", detail: "3 days", parked_until: 5 },
          { harness: "codex", status: "ok" },
          { harness: "opencode", status: "weird" },
        ] },
        { manage: true },
      ],
    });
    expect(o.accounts).toHaveLength(1);
    expect(o.accounts[0].logins.map(l => [l.harness, l.status])).toEqual([["pi", "monthly_used"]]);
    expect(parseGooglePlanOverview(null).accounts).toEqual([]);
  });

  it("preserves reported zero and drops invalid monthly percentages", () => {
    const accounts = [undefined, null, "0", -1, 101, NaN, 0, 37, 100].map((monthly_used_percent, i) =>
      ({ account_id: String(i), monthly_used_percent }));
    expect(parseGooglePlanOverview({ accounts }).accounts.map(a => a.monthly_used_percent))
      .toEqual([undefined, undefined, undefined, undefined, undefined, undefined, 0, 37, 100]);
  });

  it("labels each status", () => {
    expect(googlePlanStatusLabel(login({ status: "monthly_used", parked_until: 12345 }))).toBe("Monthly allowance used");
    expect(googlePlanStatusLabel(login({ available: false }))).toBe("Unavailable");
    expect(googlePlanStatusLabel(login({ status: "reconnect" }))).toBe("Sign in again");
    expect(googlePlanStatusLabel(login({ status: "not_eligible" }))).toBe("Account not eligible");
    expect(googlePlanStatusLabel(login({ in_use: true }))).toBe("In use");
  });

  it("shows one chip with the connected harnesses and what needs attention", () => {
    expect(googlePlanChip(undefined)).toBeUndefined();
    expect(googlePlanChip({ account_id: "a", manage: true, logins: [] })).toBeUndefined();
    const both = (pi: GooglePlanLogin["status"], oc: GooglePlanLogin["status"]) => googlePlanChip({ account_id: "a", manage: true,
      logins: [login({ harness: "opencode", status: oc }), login({ harness: "pi", status: pi })] });
    expect(both("ok", "ok")).toEqual({ text: "OpenCode + Pi", level: "ok" });
    expect(both("reconnect", "ok")).toEqual({ text: "OpenCode · Pi sign in again", level: "warn" });
    expect(both("monthly_used", "monthly_used")).toEqual({ text: "OpenCode + Pi · monthly used", level: "warn" });
    expect(both("reconnect", "reconnect")).toEqual({ text: "OpenCode + Pi · sign in again", level: "crit" });
  });

  it("recognises plan models in either harness's namespace", () => {
    expect(isGooglePlanModel("google-ai-plan/gemini-4-carbon")).toBe(true);
    expect(isGooglePlanModel("google-ai-ultra/gemini-4-neon")).toBe(true);
    expect(isGooglePlanModel("google/gemini-4-neon")).toBe(false);
  });
});
