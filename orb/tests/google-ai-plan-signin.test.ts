import { afterEach, describe, expect, it, vi } from "vitest";
import * as api from "../src/api";
import { googlePlanSignInDriver } from "../src/googleAiPlan";

afterEach(() => { vi.restoreAllMocks(); });

describe("Google AI Ultra plan sign-in driver", () => {
  it("answers the paste with completing and polls Core until the sign-in ends", async () => {
    const calls: { path: string; method?: string }[] = [];
    const answers = [{ status: "completing", message: "" }, { status: "completing", message: "" }, { status: "completed", message: "Connected" }];
    vi.spyOn(api, "api").mockImplementation(((path: string, init?: RequestInit) => {
      calls.push({ path, method: init?.method });
      if (path === "/api/google-ai-plan/sign-in") {
        return Promise.resolve({ session_id: "s1", auth_url: "https://accounts.google.com/x?state=S", flow: "code", instructions: "Sign in" });
      }
      if (init?.method === "POST") return Promise.resolve({ status: "completing", message: "" });
      return Promise.resolve(answers.shift());
    }) as typeof api.api);
    const driver = googlePlanSignInDriver("acct-1", "opencode");
    const session = await driver.start();
    expect(session).toMatchObject({ id: "s1", flow: "code" });
    expect(await driver.submit(session, "http://127.0.0.1:1/cb?code=c&state=S")).toEqual({ status: "completing", message: undefined });
    expect(driver.poll).toBeDefined();
    const seen = [];
    for (let i = 0; i < 3; i++) seen.push(await driver.poll!(session));
    expect(seen.map(s => s.status)).toEqual(["completing", "completing", "completed"]);
    expect(seen[2].message).toBe("Connected");
    // Every poll reads Core (an explicit GET, never a shared cached read).
    expect(calls.filter(c => c.path === "/api/google-ai-plan/sign-in/s1" && c.method === "GET")).toHaveLength(3);
  });

  it("reports how a sign-in failed", async () => {
    vi.spyOn(api, "api").mockResolvedValue({ status: "failed", message: "Failed to log in: Sign-in state mismatch" });
    const result = await googlePlanSignInDriver("acct-1", "pi").poll!({ id: "s2", url: "" });
    expect(result).toEqual({ status: "failed", message: "Failed to log in: Sign-in state mismatch" });
  });
});
