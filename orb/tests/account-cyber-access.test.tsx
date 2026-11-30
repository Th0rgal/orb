import { fireEvent, render, screen } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { beforeEach, expect, it, vi } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/account-cyber-access.json";
import { accountCyberAccessRule, accountCyberAccessView, type AccountCyberAccess } from "../src/accountCyberAccess";
import { AccountCyberAccessSetting } from "../src/AccountCyberAccessSetting";
import { setProviderCyberAccess } from "../src/api";

vi.mock("../src/api", () => {
  class ApiError extends Error {
    constructor(public status: number, public detail: string) { super(`${status}: ${detail}`); }
  }
  return { setProviderCyberAccess: vi.fn(), ApiError, isAdminUser: () => true };
});

beforeEach(() => vi.mocked(setProviderCyberAccess).mockReset());

it("matches the shared account cyber access fixture", () => {
  expect(accountCyberAccessRule).toBe(fixture.rule);
  for (const c of fixture.views) {
    expect(accountCyberAccessView(c.payload as AccountCyberAccess | null), c.name).toEqual(c.view);
  }
});

const off: AccountCyberAccess = { access: "none", available: "daybreak", source: null, updated_at: null };
const on: AccountCyberAccess = { access: "daybreak", available: "daybreak", source: "operator", updated_at: "2026-11-30T09:15:00Z" };

it("marks the account at once and lets the provider list confirm it", async () => {
  vi.mocked(setProviderCyberAccess).mockResolvedValueOnce(on);
  const [value, setValue] = createSignal(off);
  const changed = vi.fn(() => setValue(on));
  render(() => <AccountCyberAccessSetting account="chat/a" value={value()} canManage onChanged={changed} />);
  const toggle = screen.getByRole("switch", { name: "Daybreak access" });
  expect(toggle.getAttribute("aria-checked")).toBe("false");
  fireEvent.click(toggle);
  expect(toggle.getAttribute("aria-checked")).toBe("true");
  await vi.waitFor(() => expect(changed).toHaveBeenCalledOnce());
  expect(setProviderCyberAccess).toHaveBeenCalledWith("chat/a", "daybreak");
  await screen.findByText(/^Set manually on 2026-11-30\./);
});

it("returns to the listed state with the reason and Retry when Core refuses", async () => {
  vi.mocked(setProviderCyberAccess).mockRejectedValueOnce(new Error("offline")).mockResolvedValueOnce(off);
  const changed = vi.fn();
  render(() => <AccountCyberAccessSetting account="a" value={on} canManage onChanged={changed} />);
  const toggle = screen.getByRole("switch", { name: "Daybreak access" });
  fireEvent.click(toggle);
  const alert = await screen.findByRole("alert");
  expect(alert.textContent).toContain("Nothing changed.");
  expect(toggle.getAttribute("aria-checked")).toBe("true");
  expect(changed).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  await vi.waitFor(() => expect(changed).toHaveBeenCalledOnce());
  expect(setProviderCyberAccess).toHaveBeenLastCalledWith("a", "none");
  expect(screen.queryByRole("alert")).toBeNull();
});

it("shows a member the mark without a switch, and nothing for an unmarked account", () => {
  const first = render(() => <AccountCyberAccessSetting account="a" value={on} canManage={false} onChanged={() => {}} />);
  expect(screen.getByText("Daybreak access")).toBeTruthy();
  expect(screen.queryByRole("switch")).toBeNull();
  first.unmount();
  render(() => <AccountCyberAccessSetting account="a" value={off} canManage={false} onChanged={() => {}} />);
  expect(screen.queryByText("Daybreak access")).toBeNull();
});
