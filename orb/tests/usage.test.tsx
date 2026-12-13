import { ProviderStackedChart } from "../src/UsageCharts";
import { render, screen, fireEvent, waitFor, within } from "@solidjs/testing-library";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { UsageSettings } from "../src/UsageSettings";
import { ReliabilityView } from "../src/ReliabilityView";
import { BreakdownTable } from "../src/components/stats";
import { setConnection } from "../src/api";
import { cachePut, cacheReset } from "../src/pageCache";
import { chartBuckets, formatCost, usageQuery, windowHours, type UsageSummary, type UsageTotals } from "../src/usageApi";
import { formatMs, formatRate, type ProxyHealth, type ReliabilityStats } from "../src/proxyHealthApi";

const stats = (over: Partial<ReliabilityStats> = {}): ReliabilityStats => ({
  requests: 0, ok: 0, success_rate: null, ttft_p50_ms: null, ttft_p95_ms: null, latency_p50_ms: null, latency_p95_ms: null, retried: 0, fell_back: 0, errors: {}, ...over,
});

export function proxyHealth(window = "24h"): ProxyHealth {
  return {
    window, since: "2026-10-19T12:00:00+00:00",
    totals: stats({ requests: 400, ok: 380, success_rate: 0.95, ttft_p50_ms: 1200, ttft_p95_ms: 8400, retried: 12, fell_back: 30 }),
    groups: [
      { provider: "minimax", model: "MiniMax-M3", account_id: "15d3c9ef-573e-447d-bebe-cfcd8097343d", flags: ["low_success_rate", "out_of_credit"], ...stats({ requests: 483, ok: 0, success_rate: 0, errors: { "client_error:402": 483 } }) },
      { provider: "google", model: "gemini-4-argon-eap", account_id: null, flags: [], ...stats({ requests: 330, ok: 320, success_rate: 320 / 330, ttft_p50_ms: 900, ttft_p95_ms: 4000, errors: { empty_before_first_chunk: 10 } }) },
    ],
    chains: [{ chain_id: "builtin/smart", ...stats({ requests: 400, ok: 380, success_rate: 0.95 }) }],
  };
}

const totals = (over: Partial<UsageTotals> = {}): UsageTotals => ({
  requests: 0, input_tokens: 0, output_tokens: 0, cache_creation_tokens: 0, cache_read_tokens: 0, cost_cents: 0, unknown_cost_requests: 0, ...over,
});

export function summary(window = "24h"): UsageSummary {
  const argon = totals({ requests: 250, input_tokens: 2_000_000, output_tokens: 100_000, cost_cents: 520 });
  const mystery = totals({ requests: 4, input_tokens: 400, unknown_cost_requests: 4 });
  const harness = totals({ requests: 10, input_tokens: 50_000, output_tokens: 5_000, cache_read_tokens: 200_000, cost_cents: 90 });
  const all = totals({ requests: 264, input_tokens: 2_050_400, output_tokens: 105_000, cache_read_tokens: 200_000, cost_cents: 610, unknown_cost_requests: 4 });
  return {
    window, since: "2026-10-19T12:00:00+00:00", cost_status: "partial", totals: all,
    by_model: [
      { model: "gemini-4-argon", provider: "google", source: "router", cost_status: "known", ...argon },
      { model: "claude-opus-5-5", provider: "anthropic", source: "harness", cost_status: "known", ...harness },
      { model: "mystery-model", provider: null, source: "router", cost_status: "unknown", ...mystery },
    ],
    by_provider: [{ key: "google", label: null, cost_status: "known", ...argon }, { key: "anthropic", label: null, cost_status: "known", ...harness }],
    by_source: [{ key: "router", label: null, cost_status: "partial", ...totals({ requests: 254, cost_cents: 520, unknown_cost_requests: 4 }) }, { key: "harness", label: null, cost_status: "known", ...harness }],
    by_backend: [{ key: "claudecode", label: null, cost_status: "known", ...harness }],
    by_mission: [{ key: "m-1", label: "Fix login", cost_status: "known", ...harness }],
    by_api_key: [{ key: "key-argon", label: "Nightly bot", cost_status: "known", ...argon }],
    by_account: [],
    by_caller_kind: [
      { key: "script", label: null, cost_status: "partial", ...totals({ requests: 254, input_tokens: 2_000_400, output_tokens: 100_000, cost_cents: 520, unknown_cost_requests: 4 }) },
      { key: "subagent", label: null, cost_status: "known", ...harness },
    ],
    by_purpose: [],
    by_day: [{ day: "2026-10-20", router_requests: 254, ...all }],
    by_hour: [{ hour: "2026-10-20T09", router_requests: 250, ...argon }, { hour: "2026-10-20T11", router_requests: 4, ...harness }],
  };
}

/** The page opens on top missions; these cases read the per-model breakdown. */
async function showByModel() {
  fireEvent.change(await screen.findByLabelText("Group by"), { target: { value: "model" } });
  await screen.findByText("gemini-4-argon");
}

describe("usage helpers", () => {
  it("builds queries with only set filters", () => {
    expect(usageQuery("5h", { provider: "google", backend: "" })).toBe("/api/ai/usage/summary?window=5h&provider=google");
  });
  it("never shows unpriced usage as $0", () => {
    expect(formatCost(totals({ requests: 3, unknown_cost_requests: 3 }))).toBe("Unknown");
    expect(formatCost(totals({ requests: 3, unknown_cost_requests: 1, cost_cents: 250 }))).toBe("$2.50+");
    expect(formatCost(totals({ requests: 3, cost_cents: 12_345 }))).toBe("$123");
  });
  it("keeps the leading partial UTC bucket using the server snapshot time", () => {
    const s = {
      ...summary("7d"), generated_at: "2026-10-20T11:40:00Z",
      by_hour: [{ hour: "2026-10-13T11", input_tokens: 7 }, { hour: "2026-10-20T11", input_tokens: 2 }],
      by_day: [{ day: "2026-10-20", input_tokens: 2 }, { day: "2026-10-13", input_tokens: 7 }],
    };
    const later = new Date("2026-10-21T00:00:00Z");
    for (const [unit, count] of [["hour", 169], ["day", 8]] as const) {
      const { buckets } = chartBuckets(s, later, unit);
      expect(buckets).toHaveLength(count);
      expect(buckets[0].tokens).toBe(7);
      expect(buckets.at(-1)?.tokens).toBe(2);
      expect(buckets.reduce((sum, b) => sum + b.tokens, 0)).toBe(9);
    }
  });

  it("parses windows and fills empty chart buckets", () => {
    expect(windowHours("5h")).toBe(5);
    expect(windowHours("2w")).toBe(336);
    expect(windowHours("all")).toBeNull();
    const now = new Date("2026-10-20T11:40:00Z");
    const hourly = chartBuckets(summary("5h"), now);
    expect(hourly.granularity).toBe("hour");
    expect(hourly.buckets.map(b => b.key)).toEqual(["2026-10-20T07", "2026-10-20T08", "2026-10-20T09", "2026-10-20T10", "2026-10-20T11"]);
    expect(hourly.buckets[2].requests).toBe(250);
    expect(hourly.buckets[3].tokens).toBe(0);
    const daily = chartBuckets(summary("30d"), now);
    expect(daily.granularity).toBe("day");
    expect(daily.buckets).toHaveLength(30);
    expect(daily.buckets.at(-1)!.key).toBe("2026-10-20");
    const forcedDaily = chartBuckets(summary("24h"), now, "day");
    expect(forcedDaily.granularity).toBe("day");
    expect(forcedDaily.buckets.map(b => b.key)).toEqual(["2026-10-20"]);
  });
});

describe("Usage page", () => {
  let requests: string[];
  beforeEach(() => {
    requests = [];
    setConnection("https://usage.test", "fixture");
    vi.stubGlobal("fetch", vi.fn(async (input: string) => {
      const url = new URL(input);
      requests.push(url.pathname + url.search);
      if (url.pathname === "/api/ai/usage/summary") return new Response(JSON.stringify(summary(url.searchParams.get("window") ?? "all")));
      if (url.pathname === "/api/ai/proxy/health") return new Response(JSON.stringify(proxyHealth(url.searchParams.get("window") ?? "24h")));
      throw Error(url.pathname);
    }));
  });
  afterEach(() => { vi.restoreAllMocks(); vi.unstubAllGlobals(); });

  it("uses the same UTC days for providers with different all-time histories", async () => {
    const day = (day: string, input_tokens: number) => ({ day, ...totals({ input_tokens }) });
    const dates = [day("2026-10-20", 30), day("2026-10-18", 10)];
    vi.stubGlobal("fetch", vi.fn(async (input: string) => {
      const provider = new URL(input).searchParams.get("provider");
      const by_day = provider === "google" ? [dates[0]] : [dates[1]];
      return new Response(JSON.stringify({ ...summary("all"), by_day }));
    }));
    render(() => <ProviderStackedChart summary={{ ...summary("all"), by_day: dates }}
      filters={{}} metric="tokens" granularity="day" />);
    const chart = screen.getByLabelText("tokens per day by provider");
    await waitFor(() => expect(Array.from(chart.querySelectorAll("rect title"), t => t.textContent))
      .toEqual(["2026-10-18 UTC · anthropic: 10", "2026-10-20 UTC · google: 30"]));
  });

  it("does not relabel unfiltered totals when a provider request fails", async () => {
    cacheReset();
    render(() => <UsageSettings />);
    await showByModel();
    vi.stubGlobal("fetch", vi.fn(async () => new Response("unavailable", { status: 503 })));
    fireEvent.change(screen.getByLabelText("Provider"), { target: { value: "google" } });
    await screen.findByText("Could not load usage");
    expect(screen.queryByRole("table", { name: "Usage by model" })).toBeNull();
    expect(screen.queryByText("$6.10+")).toBeNull();
  });

  it("does not attribute a mixed-provider model to a specific provider", async () => {
    render(() => <UsageSettings />);
    await showByModel();
    const model = screen.getByRole("button", { name: "mystery-model" });
    expect(model.closest('[role="row"]')?.querySelector(".usage-name span")?.textContent).toBe("Router");
    fireEvent.click(model);
    await waitFor(() => expect(requests).toContain("/api/ai/usage/summary?window=24h&model=mystery-model&source=router"));
  });

  it("shows totals, router attribution and unknown costs, and filters by key", async () => {
    render(() => <UsageSettings />);
    await showByModel();
    expect(screen.getByText("$6.10+")).toBeTruthy();
    expect(screen.getByText("96%")).toBeTruthy();
    expect(within(screen.getByRole("table", { name: "Usage by model" })).getByText("Unknown")).toBeTruthy();
    expect(screen.getByText("Router · google")).toBeTruthy();
    expect(requests.find(r => r.startsWith("/api/ai/usage/"))).toBe("/api/ai/usage/summary?window=24h");

    const groupBy = screen.getByLabelText("Group by") as HTMLSelectElement;
    groupBy.value = "api_key";
    fireEvent.change(groupBy);
    fireEvent.click(await screen.findByRole("button", { name: "Nightly bot" }));
    await waitFor(() => expect(requests).toContain("/api/ai/usage/summary?window=24h&api_key=key-argon"));
    expect(await screen.findByRole("button", { name: "Clear api_key filter" })).toBeTruthy();

    const window = screen.getByLabelText("Time window") as HTMLSelectElement;
    window.value = "5h";
    fireEvent.change(window);
    await waitFor(() => expect(requests).toContain("/api/ai/usage/summary?window=5h&api_key=key-argon"));
  });

  it("breaks usage down by caller kind, filters by caller and toggles day/hour", async () => {
    render(() => <UsageSettings />);
    await showByModel();
    const groupBy = screen.getByLabelText("Group by") as HTMLSelectElement;
    groupBy.value = "caller_kind";
    fireEvent.change(groupBy);
    expect(await screen.findByRole("button", { name: "Script / API key" })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Subagent" }));
    await waitFor(() => expect(requests).toContain("/api/ai/usage/summary?window=24h&caller_kind=subagent"));
    await waitFor(() => expect((screen.getByLabelText("Caller") as HTMLSelectElement).value).toBe("subagent"));

    await screen.findByRole("figure", { name: "cost per hour by provider" });
    const chart = () => screen.getAllByRole("figure")[0];
    expect(chart().getAttribute("aria-label")).toBe("cost per hour by provider");
    fireEvent.click(screen.getByRole("radio", { name: "Day" }));
    await waitFor(() => expect(chart().getAttribute("aria-label")).toBe("cost per day by provider"));
    await waitFor(() => expect(chart().querySelector("svg")).toBeTruthy());
    fireEvent.click(screen.getByRole("radio", { name: "Hour" }));
    await waitFor(() => expect(chart().getAttribute("aria-label")).toBe("cost per hour by provider"));
    await waitFor(() => expect(chart().querySelector("svg")).toBeTruthy());
    const window = screen.getByLabelText("Time window") as HTMLSelectElement;
    window.value = "30d";
    fireEvent.change(window);
    await waitFor(() => expect((screen.getByRole("radio", { name: "Hour" }) as HTMLButtonElement).disabled).toBe(true));
  });

  it("shows router reliability ranked by impact and switches the window", async () => {
    render(() => <UsageSettings />);
    const section = await screen.findByRole("region", { name: "Reliability" });
    await waitFor(() => expect(section.textContent).toContain("95.0%"));
    expect(section.textContent).toContain("1.2 s");
    expect(section.textContent).toContain("8.4 s");
    expect(section.textContent).toContain("12 · 30");
    const rows = screen.getByRole("table", { name: "Reliability by provider" });
    expect(within(rows).getAllByTitle("minimax · MiniMax-M3")[0].textContent).toBe("MiniMax-M3");
    expect(rows.textContent).toContain("Down");
    // Healthy rows fold behind a toggle.
    expect(rows.textContent).not.toContain("gemini");
    fireEvent.click(within(rows).getByRole("button", { name: "1 healthy · show" }));
    expect(rows.textContent).toContain("97.0%");
    fireEvent.click(within(rows).getByText("MiniMax-M3"));
    expect(rows.textContent).toContain("402 out of credit");
    expect(requests).toContain("/api/ai/proxy/health?window=24h");
    fireEvent.click(screen.getByRole("radio", { name: "1h" }));
    await waitFor(() => expect(requests).toContain("/api/ai/proxy/health?window=1h"));
  });

  it("caps ranked tables at the limit behind Show all", () => {
    const rows = Array.from({ length: 12 }, (_, i) => `row-${i}`);
    render(() => <BreakdownTable label="Capped" rows={rows} rowKey={r => r} limit={10}
      columns={[{ header: "Name", width: "1fr", cell: r => r }]} />);
    const table = screen.getByRole("table", { name: "Capped" });
    expect(within(table).queryByText("row-10")).toBeNull();
    fireEvent.click(within(table).getByRole("button", { name: "Show all 12" }));
    expect(within(table).getByText("row-11")).toBeTruthy();
    fireEvent.click(within(table).getByRole("button", { name: "Show top 10" }));
    expect(within(table).queryByText("row-11")).toBeNull();
  });

  it("keeps usage visible when an older core has no reliability endpoint", async () => {
    vi.stubGlobal("fetch", vi.fn(async (input: string) => {
      const url = new URL(input);
      if (url.pathname === "/api/ai/usage/summary") return new Response(JSON.stringify(summary()));
      return new Response("not found", { status: 404 });
    }));
    render(() => <UsageSettings />);
    await showByModel();
    await waitFor(() => expect(screen.getByRole("region", { name: "Reliability" }).textContent).toContain("unavailable"));
  });

  it("renders Core's present usage summary shape with dashes for absent numbers, no data for absent arrays, and survives a cached reply at mount", async () => {
    const coreBucket = {
      events: 5, input_tokens: 1200, output_tokens: 300, cache_read_tokens: 100, cache_creation_tokens: 50,
      reasoning_tokens: 25, total_tokens: 1675, billable_tokens: 1575, recorded_cost_cents: 42, estimated_cost_cents: 42,
    };
    const coreSummary = {
      window: "24h", window_start: "2026-10-19T12:00:00Z", generated_at: "2026-10-20T12:00:00Z",
      totals: coreBucket, today: coreBucket, this_week: coreBucket,
      by_source: [{ key: "proxy", label: "Proxy", ...coreBucket }],
      by_backend: [],
      by_provider: [{ key: "anthropic", label: "anthropic", ...coreBucket }],
      by_account: [{ key: "acc-1", label: "acc-1", ...coreBucket }],
      by_model: [{ key: "claude-opus-5-5", label: "claude-opus-5-5", ...coreBucket }],
      by_api_key: [],
      by_caller_kind: [{ key: "mission", label: "mission", ...coreBucket }],
      by_purpose: [{ key: "turn", label: "turn", ...coreBucket }],
      by_mission: [{ key: "m-core", label: "Core mission", ...coreBucket }],
      by_day: [{ day: "2026-10-20", totals: coreBucket }],
      recent: [],
      filters_available: { backends: ["claudecode"], providers: ["anthropic"], models: ["claude-opus-5-5"], caller_kinds: ["mission"], api_keys: [] },
    };
    cacheReset();
    cachePut("usage:summary:24h:{}", coreSummary);
    vi.stubGlobal("fetch", vi.fn(async (input: string) => {
      const url = new URL(input);
      if (url.pathname === "/api/ai/usage/summary") return new Response(JSON.stringify(coreSummary));
      if (url.pathname === "/api/ai/proxy/health") return new Response(JSON.stringify(proxyHealth()));
      return new Response("[]");
    }));
    const view = render(() => <UsageSettings />);
    await screen.findByText("Core mission");
    const tiles = Array.from(view.container.querySelectorAll(".usage-tile")).map(el => [
      el.querySelector("span")?.textContent,
      el.querySelector("strong")?.textContent,
    ]);
    expect(tiles).toEqual([
      ["Requests", "—"],
      ["Tokens", "1.6K"],
      ["Cost", "—"],
      ["Via router", "—"],
    ]);
    const spenders = screen.getByRole("table", { name: "Usage by mission" });
    const cells = Array.from(spenders.querySelectorAll(".usage-tr:not(.usage-th) [role='cell']")).map(c => c.textContent?.trim());
    expect(cells).toEqual(["Core missionm-core", "—", "1.6K", "—"]);
    expect(spenders.textContent).not.toContain("$0.00");
    await waitFor(() => expect(view.container.querySelector(".usage-chart")).toBeTruthy());
  });

  it("renders a full usage summary in the client's shape unchanged", async () => {
    cacheReset();
    const view = render(() => <UsageSettings />);
    await screen.findByText("Fix login");
    const tiles = Array.from(view.container.querySelectorAll(".usage-tile")).map(el => [
      el.querySelector("span")?.textContent,
      el.querySelector("strong")?.textContent,
    ]);
    expect(tiles).toEqual([
      ["Requests", "264"],
      ["Tokens", "2.4M"],
      ["Cost", "$6.10+"],
      ["Via router", "96%"],
    ]);
    const spenders = screen.getByRole("table", { name: "Usage by mission" });
    const cells = Array.from(spenders.querySelectorAll(".usage-tr:not(.usage-th) [role='cell']")).map(c => c.textContent?.trim());
    expect(cells).toEqual(["Fix loginm-1", "10", "255K", "$0.90"]);
  });

  it("renders Core's present proxy health shape with dashes and no-data state, and survives a cached reply at mount", async () => {
    const emptyPct = { samples: 0, p50: null, p95: null, max: null };
    const coreHealth = {
      window: "24h", window_start: "2026-10-19T12:00:00Z", generated_at: "2026-10-20T12:00:00Z",
      totals: {
        requests: 12, succeeded: 11, failed: 1, superseded: 0,
        retried_requests: 0, total_retries: 0, fallback_requests: 0,
        success_rate: 0.99, by_status: { ok: 11 }, ttft_ms: emptyPct, total_ms: emptyPct,
      },
      by_chain: [],
      by_provider: [],
      recent_failures: [{
        timestamp: "2026-10-20T11:59:00Z", chain_id: "builtin/smart", provider: "anthropic",
        account_id: "acc-1", model: "claude-opus-5-5", status: "error", http_status: 502,
        retries: 0, total_ms: 420, fallback_depth: 0,
      }],
    };
    cacheReset();
    cachePut("usage:proxy-health:24h", coreHealth);
    vi.stubGlobal("fetch", vi.fn(async (input: string) => {
      const url = new URL(input);
      if (url.pathname === "/api/ai/usage/summary") return new Response(JSON.stringify(summary()));
      if (url.pathname === "/api/ai/proxy/health") return new Response(JSON.stringify(coreHealth));
      return new Response("[]");
    }));
    render(() => <UsageSettings />);
    const section = await screen.findByRole("region", { name: "Reliability" });
    await waitFor(() => expect(within(section).getByText("No router traffic in this window.")).toBeTruthy());
    const tileValues = Array.from(section.querySelectorAll(".st-tile")).map(el => [
      el.querySelector(".st-tile-label")?.textContent,
      el.querySelector(".st-tile-value")?.textContent,
    ]);
    expect(tileValues).toEqual([
      ["Router success", "99.0%"],
      ["First token p50", "—"],
      ["First token p95", "—"],
      ["Retried · fell back", "—"],
    ]);
    expect(section.textContent).not.toContain("0 · 0");
  });

  it("renders a full proxy health reply in the client's shape unchanged", () => {
    const view = render(() => <ReliabilityView health={proxyHealth()} />);
    const tileValues = Array.from(view.container.querySelectorAll(".st-tile")).map(el => [
      el.querySelector(".st-tile-label")?.textContent,
      el.querySelector(".st-tile-value")?.textContent,
    ]);
    expect(tileValues).toEqual([
      ["Router success", "95.0%"],
      ["First token p50", "1.2 s"],
      ["First token p95", "8.4 s"],
      ["Retried · fell back", "12 · 30"],
    ]);
    const table = screen.getByRole("table", { name: "Reliability by provider" });
    expect(table.textContent).toContain("MiniMax-M3");
    expect(table.textContent).toContain("Down");
  });
});

describe("reliability helpers", () => {
  it("formats rates and latencies", () => {
    expect(formatRate(null)).toBe("—");
    expect(formatRate(1)).toBe("100%");
    expect(formatRate(0.8467)).toBe("84.7%");
    expect(formatMs(450)).toBe("450 ms");
    expect(formatMs(45_000)).toBe("45 s");
  });
});
