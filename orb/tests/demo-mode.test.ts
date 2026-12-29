import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  clearConnection,
  getApiUrl,
  getJwt,
  isConnected,
  setApiUrl,
  setConnection,
  transportFetch,
} from "../src/api";
import {
  DEMO_API_URL,
  DEMO_JWT,
  getDemoConfig,
  initDemoMode,
  isDemoMode,
  resetDemoState,
  setDemoPreset,
} from "../src/demo/demoMode";
import { getActiveDemoTimerCount, handleDemoRequest } from "../src/demo/demoTransport";
import { loadPersistedSidebar, savePersistedSidebar } from "../src/persistentCache";
import { askSide, type SideEvent } from "../src/sideQuestionClient";
import { writeJson, writeString } from "../src/storage";
import { isMultiplexSyncActive } from "../src/stream";

const SENTINEL_URL = "https://sentinel.real-backend.example";
const SENTINEL_JWT = "sentinel-real-jwt-must-never-change";

async function readAllSseText(res: Response): Promise<string> {
  const reader = res.body!.getReader();
  const decoder = new TextDecoder();
  let out = "";
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    out += decoder.decode(value, { stream: true });
  }
  out += decoder.decode();
  return out;
}

describe("Orb Demo Mode", () => {
  beforeEach(() => {
    localStorage.clear();
    localStorage.setItem("orb.apiUrl", SENTINEL_URL);
    localStorage.setItem("orb.jwt", SENTINEL_JWT);
    resetDemoState({ disable: true });
  });

  afterEach(() => {
    resetDemoState({ disable: true });
    vi.restoreAllMocks();
  });

  it("parses demo query parameters accurately", () => {
    const cfg1 = initDemoMode("?demo=1");
    expect(cfg1.enabled).toBe(true);
    expect(cfg1.preset).toBe("showcase");
    expect(cfg1.btw).toBe(false);
    expect(cfg1.freeze).toBe(false);

    const cfg2 = initDemoMode("?demo=stress&theme=light&tab=providers&btw=1&freeze=1");
    expect(cfg2).toEqual({
      enabled: true,
      preset: "stress",
      theme: "light",
      tab: "providers",
      btw: true,
      freeze: true,
    });

    const cfg3 = initDemoMode("?demo=1&preset=stress&tab=inbox&theme=dark");
    expect(cfg3.enabled).toBe(true);
    expect(cfg3.preset).toBe("stress");
    expect(cfg3.tab).toBe("inbox");
    expect(cfg3.theme).toBe("dark");
    expect(getDemoConfig()).toEqual(cfg3);
  });

  it("isolates credentials, storage, persistentCache, and WebSocket sync with zero localStorage mutation", async () => {
    initDemoMode("?demo=1&preset=showcase");
    expect(isDemoMode()).toBe(true);
    expect(getApiUrl()).toBe(DEMO_API_URL);
    expect(getJwt()).toBe(DEMO_JWT);
    expect(isConnected()).toBe(true);
    expect(isMultiplexSyncActive()).toBe(false);

    // Attempt mutating operations that must NOT touch real localStorage
    setApiUrl("https://evil.example");
    await setConnection("https://evil.example", "evil-token");
    await clearConnection();
    writeString("orb.apiUrl", "mutated");
    writeJson("orb.demo.test", { a: 1 });
    await savePersistedSidebar("demo-scope", { missions: [], projects: [] });
    const sidebar = await loadPersistedSidebar("demo-scope");
    expect(sidebar).not.toBeNull();

    // Still connected in demo mode with synthetic credentials
    expect(getApiUrl()).toBe(DEMO_API_URL);
    expect(getJwt()).toBe(DEMO_JWT);
    expect(isConnected()).toBe(true);

    // Real localStorage sentinel is completely untouched and no extra keys leaked
    expect(localStorage.getItem("orb.apiUrl")).toBe(SENTINEL_URL);
    expect(localStorage.getItem("orb.jwt")).toBe(SENTINEL_JWT);
    expect(localStorage.length).toBe(2);
  });

  it("serves showcase preset fixtures: 4 colored projects, Verity mission with 4 tools, providers, inbox, and fleet nodes", async () => {
    initDemoMode("?demo=showcase&freeze=1");
    const fetchSpy = vi.spyOn(globalThis, "fetch");

    const healthRes = await transportFetch("/api/health");
    expect(healthRes.status).toBe(200);
    expect((await healthRes.json()).demo).toBe(true);

    const meRes = await transportFetch("/api/auth/me");
    expect((await meRes.json()).user.username).toBe("thomas");

    const projRes = await transportFetch("/api/projects");
    const { projects } = await projRes.json();
    expect(projects.map((p: { title: string }) => p.title)).toEqual(["Verity", "LeanUI", "Core", "Paloma"]);
    expect(projects.every((p: { color?: string }) => Boolean(p.color))).toBe(true);

    const verityMissionsRes = await transportFetch("/api/projects/verity/missions");
    const verityMissions = await verityMissionsRes.json();
    expect(verityMissions.some((m: { id: string }) => m.id === "demo-verity-001")).toBe(true);
    expect(verityMissions.some((m: { parent_mission_id?: string }) => m.parent_mission_id === "demo-verity-001")).toBe(true);

    // Events protocol headers + pagination
    const eventsRes = await transportFetch("/api/control/missions/demo-verity-001/events?limit=5");
    expect(eventsRes.headers.get("X-Orb-Events-Protocol")).toBe("1");
    expect(eventsRes.headers.get("X-Has-More")).toBe("true");
    expect(Number(eventsRes.headers.get("X-Max-Sequence"))).toBeGreaterThanOrEqual(10);
    const pageEvents = await eventsRes.json();
    expect(pageEvents.length).toBe(5);

    const fullEventsRes = await transportFetch("/api/control/missions/demo-verity-001/events?limit=100");
    expect(fullEventsRes.headers.get("X-Has-More")).toBe("false");
    const allEvents = await fullEventsRes.json();
    const toolCalls = allEvents.filter((e: { event_type: string }) => e.event_type === "tool_call");
    expect(toolCalls.length).toBe(4);
    const assistant = allEvents.find((e: { event_type: string }) => e.event_type === "assistant_message");
    expect(assistant.content).toContain("```lean");
    expect(assistant.content).toContain("```diff");

    // Tool call, files, crons, controller, fs/download
    const tcRes = await transportFetch("/api/control/missions/demo-verity-001/tool-calls/tc-verity-1");
    expect((await tcRes.json()).length).toBe(2);
    const filesRes = await transportFetch("/api/control/missions/demo-verity-001/files");
    expect((await filesRes.json()).entries.length).toBeGreaterThan(0);
    const cronsRes = await transportFetch("/api/control/missions/demo-verity-001/crons");
    expect((await cronsRes.json()).length).toBe(1);
    const ctrlRes = await transportFetch("/api/control/missions/demo-verity-001/controller");
    expect((await ctrlRes.json()).active).toBe(true);
    const dlRes = await transportFetch("/api/fs/download?path=lakefile.lean");
    expect(await dlRes.text()).toContain("package verity");

    // Providers, usage, cli-proxy-login, backend-models, discovery, model-routing
    const provRes = await transportFetch("/api/ai/providers");
    const providers = await provRes.json();
    const names = providers.map((p: { name: string }) => p.name);
    expect(names).toEqual(
      expect.arrayContaining([
        "Claude Opus 5.5",
        "OpenAI GPT-6.3 Astra",
        "Gemini 4 Neon",
        "xAI Grok 4.7",
        "Spark local GPU",
      ]),
    );
    const usageAllRes = await transportFetch("/api/ai/providers/usage");
    expect(Object.keys((await usageAllRes.json()).entries).length).toBe(5);
    const usageOneRes = await transportFetch("/api/ai/providers/prov-anthropic-opus/usage");
    expect((await usageOneRes.json()).unified_5h_utilization).toBe(0.34);
    const loginRes = await transportFetch("/api/ai/providers/cli-proxy-login");
    expect((await loginRes.json()).available).toBe(true);
    const modelsRes = await transportFetch("/api/providers/backend-models");
    expect(Object.keys((await modelsRes.json()).backends)).toContain("claudecode");
    const discRes = await transportFetch("/api/providers/discovery");
    expect((await discRes.json()).providers.length).toBe(5);
    const routingRes = await transportFetch("/api/model-routing");
    expect((await routingRes.json()).chains.length).toBe(2);

    // Inbox state, inbox-digest, tool_result approval
    const inboxStateRes = await transportFetch("/api/control/inbox-state");
    expect((await inboxStateRes.json()).preferences.inboxEnabled).toBe(true);
    const digestRes = await transportFetch("/api/control/missions/demo-core-approval/inbox-digest");
    expect((await digestRes.json()).headline).toContain("babylon");
    const approvalRes = await transportFetch("/api/control/tool_result", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ tool_call_id: "tc-approval-babylon-1", result: { action: "accept" } }),
    });
    expect((await approvalRes.json()).delivered).toBe(true);

    // Fleet nodes & resources
    const nodesRes = await transportFetch("/api/remote-nodes");
    const nodes = (await nodesRes.json()).nodes;
    expect(nodes.map((n: { id: string }) => n.id)).toEqual(["spark", "ashur", "babylon"]);
    const resOverview = await transportFetch("/api/resources/overview");
    expect((await resOverview.json()).nodes_online).toBe(3);

    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("supports stress preset with long transcript, queued image, error dedup, and preset switching", async () => {
    initDemoMode("?demo=1&preset=showcase&freeze=1");
    setDemoPreset("stress");
    expect(getDemoConfig().preset).toBe("stress");

    const eventsRes = await transportFetch("/api/control/missions/demo-stress-scroll/events?limit=200");
    const events = await eventsRes.json();
    expect(events.length).toBeGreaterThanOrEqual(80);
    const errors = events.filter((e: { event_type: string }) => e.event_type === "error");
    expect(errors.length).toBe(2);
    expect(errors[0].content).toBe(errors[1].content);

    const queueRes = await transportFetch("/api/control/queue?mission_id=demo-stress-scroll");
    const { items } = await queueRes.json();
    expect(items.length).toBe(1);
    expect(items[0].content).toContain("data:image/png;base64,");
  });

  it("streams SSE responses for POST .../messages, /btw via askSide, and mutations (rename/cancel/archive)", async () => {
    initDemoMode("?demo=showcase&freeze=1");

    // POST .../messages SSE stream
    const msgRes = await transportFetch("/api/control/missions/demo-verity-001/messages", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ content: "Check mint conservation" }),
    });
    expect(msgRes.headers.get("Content-Type")).toContain("text/event-stream");
    const sseText = await readAllSseText(msgRes);
    expect(sseText).toContain("event: text_delta");
    expect(sseText).toContain("event: assistant_message");

    // /btw via askSide (routed through transportFetch)
    const received: SideEvent[] = [];
    const ac = new AbortController();
    await askSide("demo-verity-001", "Is Nat.sub total?", "context", [], ac.signal, (ev) => received.push(ev));
    expect(received.some((e) => e.type === "start")).toBe(true);
    expect(received.some((e) => e.type === "delta")).toBe(true);
    expect(received.some((e) => e.type === "done")).toBe(true);

    // Rename, cancel, archive
    await transportFetch("/api/control/missions/demo-verity-001/rename", {
      method: "POST",
      body: JSON.stringify({ title: "Renamed Verity Proof" }),
    });
    await transportFetch("/api/control/missions/demo-verity-001/cancel", { method: "POST" });
    await transportFetch("/api/control/missions/demo-verity-001/archive", {
      method: "POST",
      body: JSON.stringify({ archived: true }),
    });
    const mRes = await transportFetch("/api/control/missions/demo-verity-001");
    const updated = await mRes.json();
    expect(updated.title).toBe("Renamed Verity Proof");
    expect(updated.status).toBe("acknowledged");
  });

  it("fails closed with synthetic 404 JSON for unknown routes and never invokes real fetch()", async () => {
    initDemoMode("?demo=1");
    const fetchSpy = vi.spyOn(globalThis, "fetch");

    const res = await transportFetch("/api/does-not-exist/secret-endpoint");
    expect(res.status).toBe(404);
    const body = await res.json();
    expect(body).toMatchObject({ error: "not_found", demo: true });
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("cleans up all SSE timers immediately when AbortSignal aborts", async () => {
    initDemoMode("?demo=stress");
    const streamAc = new AbortController();
    const streamRes = await handleDemoRequest("/api/control/stream?mission_id=demo-stress-scroll", {
      signal: streamAc.signal,
    });
    expect(streamRes.status).toBe(200);
    expect(getActiveDemoTimerCount()).toBeGreaterThan(0);

    streamAc.abort();
    expect(getActiveDemoTimerCount()).toBe(0);

    const btwAc = new AbortController();
    await handleDemoRequest("/api/control/missions/demo-stress-scroll/btw", {
      method: "POST",
      body: JSON.stringify({ question: "Will abort clean up timers?" }),
      signal: btwAc.signal,
    });
    expect(getActiveDemoTimerCount()).toBeGreaterThan(0);

    btwAc.abort();
    expect(getActiveDemoTimerCount()).toBe(0);
  });
});
