import { fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { DaybreakHardwareKeyRecovery } from "../src/DaybreakHardwareKeyRecovery";
import * as api from "../src/api";

vi.mock("../src/api", () => ({
  connectionVersion: () => 1,
  listProviders: vi.fn(),
  startSubscriptionLogin: vi.fn(),
  submitCliProxyLoginCallback: vi.fn(),
  getSubscriptionLogin: vi.fn(),
  cancelSubscriptionLogin: vi.fn().mockResolvedValue(undefined),
  openExternalUrl: vi.fn().mockResolvedValue(undefined),
  isAdminUser: () => true,
  ApiError: class ApiError extends Error {
    constructor(public status: number, public detail: string) {
      super(`${status}: ${detail}`);
    }
  },
}));

beforeEach(() => {
  vi.mocked(api.listProviders).mockReset();
  vi.mocked(api.startSubscriptionLogin).mockReset();
  vi.mocked(api.getSubscriptionLogin).mockReset();
  vi.mocked(api.openExternalUrl).mockReset();
  vi.mocked(api.openExternalUrl).mockResolvedValue(undefined);
});

describe("DaybreakHardwareKeyRecovery", () => {
  it("prioritizes Daybreak-marked OpenAI accounts and starts hardware-key OAuth login", async () => {
    vi.mocked(api.listProviders).mockResolvedValue([
      {
        id: "openai-ordinary",
        name: "OpenAI (ordinary@example.com)",
        provider_type: "openai",
        enabled: true,
        uses_oauth: true,
        account_email: "ordinary@example.com",
        cyber_access: { access: "none", available: "daybreak", source: null, updated_at: null },
        status: { type: "connected" },
      },
      {
        id: "openai-daybreak",
        name: "OpenAI (daybreak@example.com)",
        provider_type: "openai",
        enabled: true,
        uses_oauth: true,
        account_email: "daybreak@example.com",
        cyber_access: { access: "daybreak", available: "daybreak", source: "operator", updated_at: "2026-12-01T00:00:00Z" },
        status: { type: "connected" },
      },
    ]);
    vi.mocked(api.startSubscriptionLogin).mockResolvedValue({
      session_id: "sess-1",
      auth_url: "https://auth.openai.com/oauth/authorize?client_id=app_test&prompt=login&state=s1",
      flow: "redirect",
      instructions: "Sign in with your authorized hardware key (YubiKey) in the browser window that opens.",
    });
    vi.mocked(api.getSubscriptionLogin).mockResolvedValue({ status: "pending" });

    render(() => <DaybreakHardwareKeyRecovery />);

    const btn = await screen.findByRole("button", { name: "Sign in with hardware key" });
    fireEvent.click(btn);

    await waitFor(() => {
      expect(api.startSubscriptionLogin).toHaveBeenCalledWith("openai", "openai-daybreak", { hardwareKey: true });
    });
    expect(await screen.findByText(/Insert and touch your authorized YubiKey/)).toBeTruthy();
  });
});
