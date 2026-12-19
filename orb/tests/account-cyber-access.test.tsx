import { fireEvent, render, screen } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { beforeEach, expect, it, vi } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/account-cyber-access.json";
import { accountCyberAccessReservedRule, accountCyberAccessRule, accountCyberAccessView, type AccountCyberAccess } from "../src/accountCyberAccess";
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
  expect(accountCyberAccessReservedRule).toBe(fixture.reserved_rule);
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

it("keeps a marked account for its missions, and an admin can release it", async () => {
  const kept: AccountCyberAccess = { ...on, reserved: true };
  vi.mocked(setProviderCyberAccess).mockResolvedValueOnce(kept).mockRejectedValueOnce(new Error("offline"));
  const [value, setValue] = createSignal(on);
  const changed = vi.fn(() => setValue(kept));
  render(() => <AccountCyberAccessSetting account="a" value={value()} canManage onChanged={changed} />);
  const keep = screen.getByRole("switch", { name: "Keep for Daybreak missions" });
  expect(keep.getAttribute("aria-checked")).toBe("false");
  fireEvent.click(keep);
  expect(keep.getAttribute("aria-checked")).toBe("true");
  await vi.waitFor(() => expect(changed).toHaveBeenCalledOnce());
  expect(setProviderCyberAccess).toHaveBeenCalledWith("a", "daybreak", true);
  await screen.findByText(/never fall back to it\.$/);
  // A refused release returns to the listed state with the reason.
  fireEvent.click(keep);
  await screen.findByRole("alert");
  expect(keep.getAttribute("aria-checked")).toBe("true");
  expect(setProviderCyberAccess).toHaveBeenLastCalledWith("a", "daybreak", false);
});

it("offers no reserve on an unmarked account, nor to a member", () => {
  const first = render(() => <AccountCyberAccessSetting account="a" value={off} canManage onChanged={() => {}} />);
  expect(screen.queryByRole("switch", { name: /^Keep for/ })).toBeNull();
  first.unmount();
  render(() => <AccountCyberAccessSetting account="a" value={{ ...on, reserved: true }} canManage={false} onChanged={() => {}} />);
  expect(screen.queryByRole("switch")).toBeNull();
  expect(screen.getByText(/never fall back to it\.$/)).toBeTruthy();
});

it("offers hardware key sign-in for Daybreak accounts and shows last sign-in date", () => {
  const onSignIn = vi.fn();
  const hwOn: AccountCyberAccess = { ...on, hardware_key_authenticated_at: "2026-12-19T10:00:00Z" };
  const view = render(() => (
    <AccountCyberAccessSetting account="a" value={hwOn} canManage onChanged={() => {}} onHardwareKeySignIn={onSignIn} />
  ));
  expect(screen.getByText("Hardware key sign-in")).toBeTruthy();
  expect(screen.getByText(/Last completed the Daybreak sign-in flow on 2026-12-19\./)).toBeTruthy();
  fireEvent.click(screen.getByRole("button", { name: "Sign in with hardware key" }));
  expect(onSignIn).toHaveBeenCalledOnce();
  view.unmount();

  const cvpOn: AccountCyberAccess = { access: "cvp", available: "cvp", source: "operator", updated_at: "2026-12-01T00:00:00Z" };
  render(() => (
    <AccountCyberAccessSetting account="c" value={cvpOn} canManage onChanged={() => {}} onHardwareKeySignIn={onSignIn} />
  ));
  expect(screen.queryByRole("button", { name: "Sign in with hardware key" })).toBeNull();
});
