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
    expect(o.accounts[0].logins.map(l => [l.harness, l.status])).toEqual([["pi", "monthly_used"], ["opencode", "ok"]]);
    expect(parseGooglePlanOverview(null).accounts).toEqual([]);
  });

  it("labels each status", () => {
    expect(googlePlanStatusLabel(login({ status: "monthly_used", detail: "12 days" }))).toBe("Monthly allowance used · resets in 12 days");
    expect(googlePlanStatusLabel(login({ status: "monthly_used", parked_until: 1000 + 2 * 86400 }), 1000)).toBe("Monthly allowance used · resets in 2 days");
    expect(googlePlanStatusLabel(login({ status: "reconnect" }))).toBe("Sign in again");
    expect(googlePlanStatusLabel(login({ status: "not_eligible" }))).toBe("Account not eligible");
    expect(googlePlanStatusLabel(login({ in_use: true }))).toBe("Available · in use");
  });

  it("shows one chip with the connected harnesses and what needs attention", () => {
    expect(googlePlanChip(undefined)).toBeUndefined();
    expect(googlePlanChip({ account_id: "a", manage: true, logins: [] })).toBeUndefined();
    const both = (pi: GooglePlanLogin["status"], oc: GooglePlanLogin["status"]) => googlePlanChip({ account_id: "a", manage: true,
      logins: [login({ harness: "opencode", status: oc }), login({ harness: "pi", status: pi })] });
    expect(both("ok", "ok")).toEqual({ text: "OpenCode + Pi", level: "ok" });
    expect(both("reconnect", "ok")).toEqual({ text: "OpenCode + Pi · Pi sign in again", level: "warn" });
    expect(both("monthly_used", "monthly_used")).toEqual({ text: "OpenCode + Pi · monthly used", level: "warn" });
    expect(both("reconnect", "reconnect")).toEqual({ text: "OpenCode + Pi · sign in again", level: "crit" });
  });

  it("recognises plan models in either harness's namespace", () => {
    expect(isGooglePlanModel("google-ai-plan/gemini-4-carbon")).toBe(true);
    expect(isGooglePlanModel("google-ai-ultra/gemini-4-neon")).toBe(true);
    expect(isGooglePlanModel("google/gemini-4-neon")).toBe(false);
  });
});
