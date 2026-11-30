import { render, screen, fireEvent, waitFor } from "@solidjs/testing-library";
import { beforeEach, afterEach, describe, it, expect, vi } from "vitest";
import { RoutingSettings, confirmLeaveRouting } from "../src/RoutingSettings";
import { setConnection, clearConnection } from "../src/api";
import { cachePut, cacheReset } from "../src/pageCache";
import { listChains, routingCatalog } from "../src/routingApi";
import type { ModelChain } from "../src/routingApi";
let chains: ModelChain[];
let writes: { path: string; method: string; body: any }[];
let failSave = false;
let responseModel: string | undefined = "actual-fallback-model";
const chain = (): ModelChain => ({
  id: "test/chain",
  name: "Test chain",
  entries: [
    { provider_id: "anthropic", model_id: "legacy-model" },
    { provider_id: "openai", model_id: "gpt-test" },
  ],
  is_default: false,
  strip_thinking: false,
  created_at: "",
  updated_at: "",
});
const health = (id: string) => ({
  account_id: id,
  provider_id: "anthropic",
  is_healthy: false,
  cooldown_remaining_secs: 30,
  consecutive_failures: 1,
  last_failure_reason: "rate_limit",
  last_failure_at: null,
  total_requests: 10,
  total_successes: 9,
  total_rate_limits: 1,
  total_errors: 0,
  avg_latency_ms: 120,
  total_input_tokens: 100,
  total_output_tokens: 20,
  is_degraded: false,
  rate_limit_snapshot: null,
});
beforeEach(() => {
  chains = [chain()];
  writes = [];
  failSave = false;
  responseModel = "actual-fallback-model";
  setConnection("https://routing.test", "test");
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: string, init?: RequestInit) => {
      const path = new URL(input).pathname;
      const method = init?.method || "GET";
      const body = init?.body ? JSON.parse(init.body as string) : undefined;
      if (method !== "GET") writes.push({ path, method, body });
      const response = (value: unknown, status = 200) =>
        new Response(JSON.stringify(value), { status });
      if (path === "/api/model-routing/chains" && method === "POST") {
        if (failSave) return response("Save failed", 503);
        chains.push({ ...body, is_default: false });
        return response(chains.at(-1));
      }
      if (path.startsWith("/api/model-routing/chains/") && method === "PUT") {
        if (failSave) return response("Save failed", 503);
        const id = decodeURIComponent(path.split("/").at(-1)!);
        chains = chains.map((c) => (c.id === id ? { ...c, ...body } : c));
        return response(chains.find((c) => c.id === id));
      }
      if (method === "DELETE") {
        chains = [];
        return response({ deleted: true });
      }
      if (path.endsWith("/resolve")) return response([]);
      if (path.endsWith("/test"))
        return response({
          ok: true,
          status: 200,
          response: { model: responseModel, choices: [{ message: { content: "pong" } }] },
        });
      if (path.endsWith("/clear")) return response({ cleared: true });
      if (path.endsWith("/chains")) return response(chains);
      if (path.endsWith("/health"))
        return response([health("account-one"), health("account-two")]);
      if (path.endsWith("/events"))
        return response([
          {
            timestamp: "2026-09-23T10:00:00Z",
            chain_id: "test/chain",
            from_provider: "anthropic",
            from_model: "legacy-model",
            from_account_id: "account-one",
            reason: "rate_limit",
            cooldown_secs: 30,
            to_provider: null,
            latency_ms: 120,
            attempt_number: 2,
            chain_length: 2,
          },
        ]);
      if (path === "/api/ai/providers")
        return response([
          { id: "account-one", name: "First account" },
          { id: "account-two", name: "Second account" },
        ]);
      if (path === "/api/settings") {
        if (method === "PUT") {
          if (failSave) return response("Save failed", 503);
          return response({ google_max_concurrency: body?.google_max_concurrency ?? 10 });
        }
        return response({ google_max_concurrency: 10 });
      }
      if (path === "/api/providers")
        return response({
          providers: [
            { id: "custom:prov-1794582338-1", name: "Surplus Intelligence", models: [
              { id: "gemini-4-argon", name: "Argon" }, { id: "gpt-6-astra", name: "gpt-6-astra" },
            ] },
            {
              id: "anthropic",
              name: "Anthropic",
              models: [{ id: "new-model", name: "New model" }],
            },
          ],
          configured_ids: ["anthropic"],
        });
      throw Error(path);
    }),
  );
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});
async function mount() {
  render(() => <RoutingSettings onOpenClient={() => {}} />);
  await screen.findByRole("button", { name: /Test chain/ });
  await screen.findByRole("button", { name: "Refresh", exact: true });
}
describe("Routing settings", () => {
  it.each(["custom:prov-1794582338-1", "prov-1794582338-1", "surplusintelligence"])("labels and resolves custom alias %s", async alias => {
    chains[0].entries = [{ provider_id: alias, model_id: "gemini-4-argon" }];
    await mount();
    fireEvent.click(screen.getByRole("button", { name: /Test chain/ }));
    await waitFor(() => expect(screen.getByLabelText("Provider 1")).toHaveProperty("value", "Surplus Intelligence"));
    fireEvent.focus(screen.getByLabelText("Model 1"));
    expect(screen.getByRole("option", { name: /gpt-6-astra/ })).toBeTruthy();
    fireEvent.pointerDown(screen.getByRole("option", { name: /gpt-6-astra/ }));
    expect(screen.getByLabelText("Model 1")).toHaveProperty("value", "gpt-6-astra");
  });
  it("keeps unknown IDs, input focus and edited order on save", async () => {
    await mount();
    fireEvent.click(
      screen.getByRole("button", { name: /Test chain/ }),
    );
    const input = screen.getByLabelText("Model 1") as HTMLInputElement;
    input.focus();
    fireEvent.input(input, { target: { value: "custom-model" } });
    expect(document.activeElement).toBe(input);
    expect(screen.getByLabelText("Model 1")).toBe(input);
    fireEvent.click(screen.getByRole("button", { name: "Move entry 1 down" }));
    expect(screen.getByLabelText("Model 2")).toHaveProperty(
      "value",
      "custom-model",
    );
    fireEvent.click(screen.getByRole("button", { name: "Save", exact: true }));
    await waitFor(() =>
      expect(writes[0]).toMatchObject({
        path: "/api/model-routing/chains/test%2Fchain",
        method: "PUT",
        body: {
          entries: [
            { provider_id: "openai", model_id: "gpt-test" },
            { provider_id: "anthropic", model_id: "custom-model" },
          ],
        },
      }),
    );
    await waitFor(() =>
      expect(screen.queryByText("Unsaved changes")).toBeNull(),
    );
  });
  it("preserves a draft across refresh and save failure and guards leaving", async () => {
    await mount();
    fireEvent.click(
      screen.getByRole("button", { name: /Test chain/ }),
    );
    fireEvent.click(screen.getByRole("button", { name: "Rename" }));
    fireEvent.input(screen.getByLabelText("Name"), {
      target: { value: "Draft name" },
    });
    fireEvent.click(
      screen.getByRole("button", { name: "Refresh", exact: true }),
    );
    await waitFor(() =>
      expect(
        screen.getByRole("button", { name: "Refresh", exact: true }),
      ).toHaveProperty("disabled", false),
    );
    expect(screen.getByLabelText("Name")).toHaveProperty("value", "Draft name");
    failSave = true;
    fireEvent.click(screen.getByRole("button", { name: "Save", exact: true }));
    await screen.findByText(/503.*Save failed/);
    expect(screen.getByLabelText("Name")).toHaveProperty("value", "Draft name");
    expect(confirmLeaveRouting()).toBe(false);
  });
  it("creates a chain and changes the default", async () => {
    await mount();
    fireEvent.click(
      screen.getByRole("button", { name: "New chain", exact: true }),
    );
    for (const [label, value] of [
      ["Name", "New fallback"],
      ["Chain ID", "new"],
      ["Provider 1", "anthropic"],
      ["Model 1", "new-model"],
    ])
      fireEvent.input(screen.getByLabelText(label), { target: { value } });
    fireEvent.click(screen.getByRole("button", { name: "Save", exact: true }));
    await screen.findByRole("button", { name: /New fallback/ });
    await waitFor(() => expect(screen.getByRole("button", { name: "New chain", exact: true })).toHaveProperty("disabled", false));
    fireEvent.click(screen.getByRole("button", { name: /New fallback/ }));
    await waitFor(() =>
      expect(
        screen.getByRole("button", { name: "Set as default" }),
      ).toHaveProperty("disabled", false),
    );
    fireEvent.click(
      screen.getByRole("button", { name: "Set as default" }),
    );
    await waitFor(() =>
      expect(writes.some((w) => w.body?.is_default)).toBe(true),
    );
  });
  it("shows separate accounts, exhaustion, resolution and explicit inference", async () => {
    await mount();
    fireEvent.click(screen.getByRole("button", { name: "Provider Health", exact: true }));
    await screen.findByText("First account");
    expect(screen.getByText("First account")).toBeTruthy();
    expect(screen.getByText("Second account")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Fallback Chains", exact: true }));
    fireEvent.click(screen.getByRole("button", { name: /Test chain/ }));
    expect(writes).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Resolve" }));
    fireEvent.click(await screen.findByText("0 eligible accounts"));
    await screen.findByText("No eligible accounts.");
    await waitFor(() =>
      expect(
        screen.getByRole("button", { name: "Test chain" }),
      ).toHaveProperty("disabled", false),
    );
    fireEvent.click(screen.getByRole("button", { name: "Test chain" }));
    await screen.findByText("pong");
    expect(screen.getByText("actual-fallback-model")).toBeTruthy();
  });
  it("does not guess the model when the provider omits it", async () => {
    responseModel = undefined;
    await mount();
    fireEvent.click(screen.getByRole("button", { name: /Test chain/ }));
    fireEvent.click(screen.getByRole("button", { name: "Test chain" }));
    await screen.findByText("Not reported by provider");
  });
  it("requires an integrated confirmation before deletion", async () => {
    await mount();
    fireEvent.click(screen.getByRole("button", { name: /Test chain/ }));
    fireEvent.click(screen.getByRole("button", { name: "Delete", exact: true }));
    expect(screen.getByRole("dialog", { name: "Delete chain?" })).toBeTruthy();
    expect(writes).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Cancel deletion" }));
    expect(writes).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Delete", exact: true }));
    fireEvent.click(
      screen.getByRole("button", { name: "Delete chain", exact: true }),
    );
    await waitFor(() =>
      expect(writes).toContainEqual({
        path: "/api/model-routing/chains/test%2Fchain",
        method: "DELETE",
        body: undefined,
      }),
    );
    await screen.findByText(/No chains configured/);
  });
  it("keeps a draft or runs the requested navigation after explicit discard", async () => {
    await mount();
    fireEvent.click(
      screen.getByRole("button", { name: /Test chain/ }),
    );
    fireEvent.click(screen.getByRole("button", { name: "Rename" }));
    fireEvent.input(screen.getByLabelText("Name"), {
      target: { value: "Draft" },
    });
    const leave = vi.fn();
    expect(confirmLeaveRouting(leave)).toBe(false);
    fireEvent.click(screen.getByRole("button", { name: "Keep editing" }));
    expect(leave).not.toHaveBeenCalled();
    expect(screen.getByLabelText("Name")).toHaveProperty("value", "Draft");
    confirmLeaveRouting(leave);
    fireEvent.click(screen.getByRole("button", { name: "Discard changes" }));
    expect(leave).toHaveBeenCalledTimes(1);
    expect(confirmLeaveRouting()).toBe(true);
  });
  it("clears one account cooldown", async () => {
    await mount();
    fireEvent.click(screen.getByRole("button", { name: "Provider Health", exact: true }));
    await screen.findByText("First account");
    fireEvent.click(
      screen.getAllByRole("button", {
        name: "Clear cooldown",
        hidden: true,
      })[0],
    );
    await waitFor(() =>
      expect(
        writes.some(
          (w) => w.path === "/api/model-routing/health/account-one/clear",
        ),
      ).toBe(true),
    );
  });
  it("loads and updates the live Google and Antigravity per-account limit", async () => {
    await mount();
    fireEvent.click(screen.getByRole("button", { name: "Provider Health", exact: true }));
    const input = (await screen.findByLabelText(
      "Google and Antigravity per-account limit",
    )) as HTMLInputElement;
    await waitFor(() => expect(input.value).toBe("10"));
    fireEvent.input(input, { target: { value: "15" } });
    fireEvent.click(screen.getByRole("button", { name: "Save limit", exact: true }));
    await waitFor(() =>
      expect(writes).toContainEqual({
        path: "/api/settings",
        method: "PUT",
        body: { google_max_concurrency: 15 },
      }),
    );
    await screen.findByText("Saved. Live per-account concurrency updated.");
  });
  it("keeps infra details out of the page (the server URL lives in Account)", async () => {
    await mount();
    expect(screen.queryByText(/https:\/\/routing.test/)).toBeNull();
  });
  it("clears server data and drafts on disconnect", async () => {
    await mount();
    fireEvent.click(
      screen.getByRole("button", { name: /Test chain/ }),
    );
    fireEvent.click(screen.getByRole("button", { name: "Rename" }));
    fireEvent.input(screen.getByLabelText("Name"), {
      target: { value: "Old server draft" },
    });
    clearConnection();
    await screen.findByText("Connect to a backend to configure routing.");
    expect(screen.queryByText("First account")).toBeNull();
    expect(confirmLeaveRouting()).toBe(true);
  });
  it("renders Core's present routing health shape with dashes, cooldown_secs_remaining and survives a cached reply at mount", async () => {
    const coreRows = [
      {
        account_id: "account-one",
        ewma_ttft_ms: null,
        ewma_tps: null,
        remaining_quota_pct: 100.0,
        consecutive_failures: 1,
        cooldown_secs_remaining: 45,
        parked_until: "2026-10-20T12:00:45Z",
        parked_reason: "rate_limit",
        parked_source: "core",
        sample_count: 0,
        antigravity_refusal: null,
      },
      {
        account_id: "account-two",
        ewma_ttft_ms: null,
        ewma_tps: null,
        remaining_quota_pct: 100.0,
        consecutive_failures: 0,
        cooldown_secs_remaining: 0,
        parked_until: null,
        parked_reason: null,
        parked_source: null,
        sample_count: 0,
        antigravity_refusal: null,
      },
    ];
    cacheReset();
    cachePut("routing:health", coreRows);
    const orig = vi.mocked(fetch).getMockImplementation()!;
    vi.mocked(fetch).mockImplementation(async (input, init) => {
      const path = new URL(String(input)).pathname;
      if (path.endsWith("/health")) return new Response(JSON.stringify(coreRows), { status: 200 });
      return orig(input, init);
    });
    const view = render(() => <RoutingSettings onOpenClient={() => {}} tab="health" />);
    await screen.findByText("First account");
    const cards = Array.from(view.container.querySelectorAll(".routing-health"));
    expect(cards).toHaveLength(2);
    expect(cards[0].querySelector(".routing-status")?.textContent).toBe("Cooldown · 45s");
    expect(cards[0].querySelector(".routing-order")?.textContent).toBe("— requests · — · — errors · — rate limits · —");
    expect(cards[0].textContent).toContain("1 consecutive failures · — input tokens · — output tokens");
    expect(cards[0].textContent).not.toContain("0 input tokens");
    expect(cards[1].querySelector(".routing-status")?.textContent).toBe("No data");
    fireEvent.click(
      screen.getAllByRole("button", {
        name: "Clear cooldown",
        hidden: true,
      })[0],
    );
    await waitFor(() =>
      expect(
        writes.some((w) => w.path === "/api/model-routing/health/account-one/clear"),
      ).toBe(true),
    );
  });
  it("renders a full routing health reply in the client's shape unchanged", async () => {
    cacheReset();
    const view = render(() => <RoutingSettings onOpenClient={() => {}} tab="health" />);
    await screen.findByText("First account");
    const cards = Array.from(view.container.querySelectorAll(".routing-health"));
    expect(cards).toHaveLength(2);
    expect(cards[0].querySelector(".routing-status")?.textContent).toBe("Cooldown · 30s");
    expect(cards[0].querySelector(".routing-order")?.textContent).toBe(
      "10 requests · 90% success · 0 errors · 1 rate limits · 120 ms",
    );
    expect(cards[0].textContent).toContain("1 consecutive failures · 100 input tokens · 20 output tokens");
  });
  it("surfaces Core parked_reason/parked_until, encodes colon account IDs on clear, and separates disabled_by_provider from sidecar disabled", async () => {
    const coreRows = [
      {
        account_id: "cliproxyapi:openai:abcd1234",
        provider_id: "openai",
        account_state: "degraded",
        consecutive_failures: 2,
        cooldown_secs_remaining: 90,
        cooldown_remaining_secs: 90,
        parked_until: "2026-11-24T12:00:00Z",
        parked_reason: "usage_limit",
        parked_source: "core",
      },
      {
        account_id: "account-banned",
        provider_id: "antigravity",
        account_state: "disabled_by_provider",
        disabled: true,
        disabled_by_provider: true,
        disabled_by_provider_message: "TOS_VIOLATION",
        consecutive_failures: 1,
        cooldown_secs_remaining: 0,
      },
      {
        account_id: "account-sidecar-disabled",
        provider_id: "xai",
        account_state: "disabled",
        disabled: true,
        disabled_by_provider: false,
        consecutive_failures: 0,
        cooldown_secs_remaining: 0,
      },
    ];
    cacheReset();
    const orig = vi.mocked(fetch).getMockImplementation()!;
    vi.mocked(fetch).mockImplementation(async (input, init) => {
      const path = new URL(String(input)).pathname;
      if (path.endsWith("/health")) return new Response(JSON.stringify(coreRows), { status: 200 });
      return orig(input, init);
    });
    const view = render(() => <RoutingSettings onOpenClient={() => {}} tab="health" />);
    await waitFor(() => expect(view.container.querySelectorAll(".routing-health")).toHaveLength(3));
    const cards = Array.from(view.container.querySelectorAll(".routing-health"));
    expect(cards[0].textContent).toContain("Last failure: usage_limit");
    expect(cards[0].textContent).toContain("Cooldown until:");
    expect(cards[0].textContent).toContain("core");
    expect(cards[1].querySelector(".routing-status")?.textContent).toBe("Disabled by provider");
    expect(cards[1].textContent).toContain("TOS_VIOLATION");
    expect(cards[1].querySelector("button")?.textContent).toBe("Clear disabled state");
    expect(cards[2].querySelector(".routing-status")?.textContent).toBe("Disabled");
    expect(cards[2].textContent).toContain("Re-enable or reconnect it in Inference settings.");
    expect(cards[2].querySelector("button")).toBeNull();
    fireEvent.click(cards[0].querySelector("button")!);
    await waitFor(() =>
      expect(
        writes.some((w) => w.path === "/api/model-routing/health/cliproxyapi%3Aopenai%3Aabcd1234/clear"),
      ).toBe(true),
    );
  });
  it("renders Healthy for Core health rows with is_healthy=true and sample_count>0 even without total_requests", async () => {
    const coreRows = [
      {
        account_id: "account-one",
        provider_id: "anthropic",
        account_state: "healthy",
        is_healthy: true,
        is_degraded: false,
        sample_count: 1,
        consecutive_failures: 0,
        cooldown_secs_remaining: 0,
        cooldown_remaining_secs: 0,
      },
      {
        account_id: "account-two",
        provider_id: "openai",
        account_state: "healthy",
        is_healthy: null,
        is_degraded: false,
        sample_count: null,
        consecutive_failures: 0,
        cooldown_secs_remaining: 0,
        cooldown_remaining_secs: 0,
      },
    ];
    cacheReset();
    const orig = vi.mocked(fetch).getMockImplementation()!;
    vi.mocked(fetch).mockImplementation(async (input, init) => {
      const path = new URL(String(input)).pathname;
      if (path.endsWith("/health")) return new Response(JSON.stringify(coreRows), { status: 200 });
      return orig(input, init);
    });
    const view = render(() => <RoutingSettings onOpenClient={() => {}} tab="health" />);
    await waitFor(() => expect(view.container.querySelectorAll(".routing-health")).toHaveLength(2));
    const cards = Array.from(view.container.querySelectorAll(".routing-health"));
    expect(cards[0].querySelector(".routing-status")?.textContent).toBe("Healthy");
    expect(cards[0].querySelector(".routing-status")?.className).toContain("good");
    expect(cards[1].querySelector(".routing-status")?.textContent).toBe("No data");
  });
  it("matches normalized CLIProxyAPI model IDs in Resolve without false no-eligible-account warnings", async () => {
    chains[0].entries = [
      { provider_id: "antigravity", model_id: "gemini-4-neon-eap" },
      { provider_id: "antigravity", model_id: "antigravity/agy-demo-medium" },
      { provider_id: "kimi", model_id: "kimi-for-coding" },
    ];
    const orig = vi.mocked(fetch).getMockImplementation()!;
    vi.mocked(fetch).mockImplementation(async (input, init) => {
      const path = new URL(String(input)).pathname;
      if (path.endsWith("/resolve")) {
        return new Response(
          JSON.stringify([
            { provider_id: "antigravity", model_id: "orb-ag-1/gemini-4-neon-medium", account_id: "account-one", has_credentials: true, auth_kind: "oauth", has_base_url: true },
            { provider_id: "antigravity", model_id: "gemini-4-argon-medium", account_id: "account-one", has_credentials: true, auth_kind: "oauth", has_base_url: true },
            { provider_id: "kimi", model_id: "kimi-k3", account_id: "account-two", has_credentials: true, auth_kind: "oauth", has_base_url: true },
          ]),
          { status: 200 },
        );
      }
      return orig(input, init);
    });
    await mount();
    fireEvent.click(screen.getByRole("button", { name: /Test chain/ }));
    fireEvent.click(screen.getByRole("button", { name: "Resolve" }));
    await screen.findByText("3 eligible accounts");
    expect(screen.queryByText(/No eligible account\. The server did not provide/)).toBeNull();
  });
});


describe("Routing loading", () => {
  it("loads only chains on entry and fetches suggestions when editing", async () => {
    await mount();
    const paths = () => vi.mocked(fetch).mock.calls.map(([url]) => new URL(String(url)).pathname);
    expect(paths()).toEqual(["/api/model-routing/chains"]);
    fireEvent.click(screen.getByRole("button", { name: /Test chain/ }));
    expect(screen.getByLabelText("Model 1")).toBeTruthy();
    await waitFor(() => expect(paths()).toContain("/api/providers"));
    expect(paths()).not.toContain("/api/model-routing/events");
    expect(paths()).not.toContain("/api/model-routing/health");
  });
  it("caches reads, supports explicit refresh and scopes results to the connection", async () => {
    await listChains();
    await listChains();
    expect(fetch).toHaveBeenCalledTimes(1);
    await listChains(true);
    expect(fetch).toHaveBeenCalledTimes(2);
    setConnection("https://other.test", "other");
    await listChains();
    expect(fetch).toHaveBeenCalledTimes(3);
    expect(String(vi.mocked(fetch).mock.calls[2][0])).toContain("https://other.test/");
  });
  it("deduplicates concurrent catalog reads and retries failed requests", async () => {
    vi.mocked(fetch).mockRejectedValueOnce(new Error("offline"));
    await expect(routingCatalog()).rejects.toThrow("offline");
    await Promise.all([routingCatalog(), routingCatalog()]);
    expect(fetch).toHaveBeenCalledTimes(2);
  });
  it("expires cached chains after 30 seconds", async () => {
    const now = vi.spyOn(Date, "now").mockReturnValue(1000);
    await listChains();
    now.mockReturnValue(32000);
    await listChains();
    expect(fetch).toHaveBeenCalledTimes(2);
  });
});
