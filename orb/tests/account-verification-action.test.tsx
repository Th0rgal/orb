import { fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { beforeEach, expect, it, vi } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/account-verification-action.json";
import { parseAccountAction } from "../src/accountAction";
import { accountVerificationUrl } from "../src/accountVerification";
import type { AIProvider, ProviderUsage } from "../src/api";
import { getProviderUsage, isAdminUser, openExternalUrl, peekCachedProviders } from "../src/api";
import { resumePrompt } from "../src/messagePresentation";
import { storedToStream, type StoredEvent } from "../src/stream";
import { buildTranscript } from "../src/transcriptModel";
import { VerifyAccountActions, accountDisplayLabel } from "../src/VerifyAccountActions";

vi.mock("../src/api", () => ({
  getProviderUsage: vi.fn(),
  isAdminUser: vi.fn(() => false),
  listProviders: vi.fn(async () => []),
  openExternalUrl: vi.fn(async () => {}),
  peekCachedProviders: vi.fn(() => null),
}));

const providers = fixture.resolution.providers as unknown as AIProvider[];
const usage = fixture.resolution.usage as unknown as Record<string, ProviderUsage>;

beforeEach(() => {
  vi.mocked(getProviderUsage).mockReset();
  vi.mocked(openExternalUrl).mockClear();
  vi.mocked(isAdminUser).mockReturnValue(false);
  vi.mocked(peekCachedProviders).mockReturnValue(providers);
});

it("resolves the shared fixture's verification actions", () => {
  for (const c of fixture.resolution.cases) {
    const action = parseAccountAction((c.event as { account_action?: unknown }).account_action);
    const url = accountVerificationUrl(action, providers, action ? usage[action.provider_id] : undefined, c.is_admin);
    expect(url, c.name).toBe(c.url);
  }
});

it("retries with the same prompt as Resume and Android", () => {
  expect(fixture.retry_prompt).toBe(resumePrompt);
});

it("keeps Core's account action on the error row, including when the turn's failure replaces it", () => {
  const event = fixture.core_events[0].payload;
  const items = buildTranscript([
    { type: "user_message", data: { content: "Fix the build", id: "u1" } },
    { type: "error", data: event },
    { type: "assistant_message", data: { content: event.message, success: false } },
  ]);
  const errors = items.filter(i => i.kind === "error");
  expect(errors).toHaveLength(1);
  expect(errors[0]).toMatchObject({ kind: "error", accountAction: event.account_action });
  // An error event without the action stays a plain error.
  const plain = buildTranscript([{ type: "error", data: { message: event.message } }]);
  expect(plain[0]).not.toHaveProperty("accountAction");
});

it("reads the action from a stored error event (Core keeps it in metadata)", () => {
  const event = fixture.core_events[0].payload;
  const stored = { id: 7, event_id: null, mission_id: "m1", sequence: 7, event_type: "error", timestamp: "2026-12-01T10:00:00Z", tool_call_id: null, tool_name: null, content: event.message, metadata: { code: event.code, account_action: event.account_action } } as unknown as StoredEvent;
  const items = buildTranscript([storedToStream(stored)!]);
  expect(items[0]).toMatchObject({ kind: "error", text: event.message, accountAction: event.account_action });
});

it("offers Verify with Google, account name, and Retry to the account's owner", async () => {
  vi.mocked(getProviderUsage).mockResolvedValue(usage["ag-ben"]);
  const onRetry = vi.fn();
  const action = parseAccountAction(fixture.core_events[0].payload.account_action)!;
  render(() => <VerifyAccountActions action={action} onRetry={onRetry} fallback={<span>Resume</span>} />);
  fireEvent.click(await screen.findByRole("button", { name: "Verify with Google" }));
  expect(screen.getByText("ben@example.test")).toBeTruthy();
  await waitFor(() => expect(openExternalUrl).toHaveBeenCalledWith(fixture.resolution.cases[0].url));
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  expect(onRetry).toHaveBeenCalledOnce();
  expect(screen.queryByText("Resume")).toBeNull();
});

it("formats account labels with optional label and owner for admins", () => {
  expect(accountDisplayLabel({ id: "ag-1", provider_type: "antigravity", provider_type_name: "Antigravity", name: "Antigravity", label: "Personal", account_email: "ben@example.test", enabled: true, uses_oauth: true, added_by_me: true, status: { type: "ok" } }, false)).toBe("Personal · ben@example.test");
  expect(accountDisplayLabel({ id: "ag-2", provider_type: "antigravity", provider_type_name: "Antigravity", name: "Antigravity", account_email: "pool@example.test", enabled: true, uses_oauth: true, added_by_me: false, created_by_username: "alice", status: { type: "ok" } }, true)).toBe("pool@example.test (alice)");
});

it("shows only the usual actions to a member who did not add the account", async () => {
  const action = parseAccountAction({ kind: "verify_account", provider_type: "antigravity", provider_id: "ag-pool" })!;
  render(() => <VerifyAccountActions action={action} onRetry={() => {}} fallback={<span>Resume</span>} />);
  expect(await screen.findByText("Resume")).toBeTruthy();
  expect(screen.queryByRole("button", { name: "Verify with Google" })).toBeNull();
  expect(screen.queryByText(/pool@example\.test/)).toBeNull();
});
