import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { afterEach, describe, expect, it, vi } from "vitest";
import { clearConnection, setConnection } from "../src/api";
import { ColabAccounts } from "../src/ColabAccounts";
import {
  applyColabOrder, colabAccountStatus, colabAccountStatusLabel, colabQuotaSummary, colabQuotaUsedPct, colabTierLabel, colabUsageLine,
  type ColabAccountsResponse,
} from "../src/colabAccountsModel";

const fixture = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), "..", "..", "shared", "orb-spec", "fixtures", "colab-accounts.json"), "utf8")) as {
  response: ColabAccountsResponse;
  expected: { email: string; status: string; status_label: string; tier_label: string | null; usage_line: string; used_pct: number | null; quota_summary: string | null }[];
};

afterEach(() => { clearConnection(); vi.unstubAllGlobals(); vi.restoreAllMocks(); });

describe("Colab account labels (shared fixture)", () => {
  for (const want of fixture.expected) {
    it(want.email, () => {
      const a = fixture.response.accounts.find(x => x.email === want.email)!;
      expect(colabAccountStatus(a)).toBe(want.status);
      expect(colabAccountStatusLabel(a)).toBe(want.status_label);
      expect(colabTierLabel(a.tier, a.quota, a.usable && !a.needs_login && !a.disabled)).toBe(want.tier_label);
      expect(colabUsageLine(a.usage)).toBe(want.usage_line);
      expect(colabQuotaUsedPct(a.quota)).toBe(want.used_pct);
      expect(colabQuotaSummary(a.quota)).toBe(want.quota_summary);
    });
  }
  it("a new order renumbers priorities from 1", () => {
    const next = applyColabOrder(fixture.response.accounts, ["busy@example.com", "pro@example.com", "payg@example.com", "empty@example.com", "free@example.com", "off@example.com", "short@example.com"]);
    expect(next.map(a => [a.email, a.priority])).toEqual([
      ["busy@example.com", 1], ["pro@example.com", 2], ["payg@example.com", 3], ["empty@example.com", 4], ["free@example.com", 5], ["off@example.com", 6], ["short@example.com", 7],
    ]);
  });
});

function mockCore(opts: { orderFails?: boolean; supports?: boolean } = {}) {
  const calls: string[] = [];
  const base = { ...fixture.response, supports_order: opts.supports ?? true, supports_disable: opts.supports ?? true };
  vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
    const path = new URL(url).pathname;
    calls.push(`${init?.method ?? "GET"} ${path}${init?.body ? ` ${init.body as string}` : ""}`);
    if (path.endsWith("/colab/accounts")) return new Response(JSON.stringify(base));
    if (path.endsWith("/order")) {
      if (opts.orderFails) return new Response(JSON.stringify({ error: "colab_api_update_required" }), { status: 501 });
      const emails = JSON.parse(init!.body as string).emails as string[];
      return new Response(JSON.stringify({ ...base, accounts: applyColabOrder(base.accounts, emails) }));
    }
    if (path.endsWith("/login")) return new Response(JSON.stringify({ url: "https://accounts.google.com/o/oauth2/v2/auth?state=s", instructions: "Paste the address." }));
    if (path.endsWith("/callback")) return new Response(JSON.stringify(base));
    return new Response(JSON.stringify(base));
  }));
  return calls;
}

describe("ColabAccounts", () => {
  it("lists accounts in priority order with quota chips instead of green Ready badges", async () => {
    setConnection("http://core.test", "test-token");
    mockCore();
    render(() => <ColabAccounts />);
    expect(await screen.findByText(/2 of 7 ready · 2,567 CCU \(≈477 h TPU\) · tried in this order/)).toBeTruthy();
    const rows = document.querySelectorAll("[data-colab-account]");
    expect([...rows].map(r => r.getAttribute("data-colab-account"))).toEqual(fixture.response.accounts.map(a => a.email));
    expect(rows[0]!.textContent).toContain("Colab Pro+");
    expect(rows[0]!.textContent).not.toContain("Ready");
    expect(rows[0]!.textContent).toContain("2,500 CCU");
    expect(rows[0]!.textContent).toContain("3 runtimes · 1 live · ≈$0.40 in 30 days");
    expect(rows[1]!.textContent).toContain("Paid");
    expect(rows[1]!.textContent).toContain("66.8 CCU");
    expect(rows[1]!.textContent).toContain("33% used");
    expect(rows[2]!.textContent).toContain("Out of compute units");
    expect(rows[4]!.textContent).toContain("Sign in again");
  });

  it("moves an account at once and puts it back with Retry when Core refuses", async () => {
    setConnection("http://core.test", "test-token");
    const calls = mockCore({ orderFails: true });
    render(() => <ColabAccounts />);
    await screen.findByText(/2 of 7 ready/);
    fireEvent.click(screen.getByRole("button", { name: "Actions for payg@example.com" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Try earlier" }));
    // Optimistic: payg is first before Core answers…
    expect(document.querySelector("[data-colab-account]")!.getAttribute("data-colab-account")).toBe("payg@example.com");
    // …and back in second place once Core refuses.
    await waitFor(() => expect(document.querySelector("[data-colab-account]")!.getAttribute("data-colab-account")).toBe("pro@example.com"));
    expect(calls.some(c => c.startsWith("POST /api/managed-machines/providers/colab/accounts/order"))).toBe(true);
  });

  it("hides order and disable until colab-api supports them", async () => {
    setConnection("http://core.test", "test-token");
    mockCore({ supports: false });
    render(() => <ColabAccounts />);
    expect(await screen.findByText(/Order and disable need a newer colab-api/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Actions for busy@example.com" }));
    expect(screen.queryByRole("menuitem", { name: "Try earlier" })).toBeNull();
    expect(screen.queryByRole("menuitem", { name: "Disable" })).toBeNull();
    expect(screen.getByRole("menuitem", { name: "Clear cooldown" })).toBeTruthy();
  });

  it("adds an account by pasting the address Google redirected to", async () => {
    setConnection("http://core.test", "test-token");
    vi.spyOn(window, "open").mockReturnValue(null);
    const calls = mockCore();
    render(() => <ColabAccounts />);
    await screen.findByText(/2 of 7 ready/);
    fireEvent.click(screen.getByRole("button", { name: "Add account" }));
    const input = await screen.findByLabelText(/Address after sign-in/);
    fireEvent.input(input, { target: { value: "http://127.0.0.1:8790/auth/callback?state=s&code=4%2F0A" } });
    fireEvent.click(screen.getByRole("button", { name: "Submit callback" }));
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(calls).toContain('POST /api/managed-machines/providers/colab/accounts/callback {"url":"http://127.0.0.1:8790/auth/callback?state=s&code=4%2F0A"}');
  });
});
