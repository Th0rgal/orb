import { describe, expect, it, vi } from "vitest";
import { GOAL_HARNESSES, HARNESSES, REMOTE_PROXY_HARNESSES, SIDE_QUESTION_HARNESSES, harnessName, isHarness } from "../src/harnesses";
import { normalizeEffort, supportedEfforts } from "../src/effort";
import { CWD_SCOPED_SESSIONS } from "../src/localFolder";

describe("Pi harness desktop wiring (#2258)", () => {
  it("registers Pi with goal, proxy, side-question, and cwd-scoped session support", () => {
    expect(isHarness("pi")).toBe(true);
    expect(harnessName("pi")).toBe("Pi");
    const entry = HARNESSES.find((h) => h.id === "pi");
    expect(entry).toEqual({ id: "pi", name: "Pi", goal: true, remoteNeedsProxy: true });
    expect(GOAL_HARNESSES.has("pi")).toBe(true);
    expect(REMOTE_PROXY_HARNESSES.has("pi")).toBe(true);
    expect(SIDE_QUESTION_HARNESSES).toContain("pi");
    expect(CWD_SCOPED_SESSIONS.has("pi")).toBe(true);
  });

  it("supports Pi thinking levels matching Core MissionSettings", () => {
    expect(supportedEfforts("pi")).toEqual(["low", "medium", "high", "xhigh"]);
    expect(normalizeEffort("high", "pi")).toBe("high");
    expect(normalizeEffort("xhigh", "pi")).toBe("xhigh");
    expect(normalizeEffort("max", "pi")).toBeNull();
  });
});

describe("Pi read-only MCP allowlist", () => {
  it("keeps the reads a /btw needs and drops every mutating tool", async () => {
    const { isReadOnlyMcpTool } = await import("../../lean/OrbCore/pi/orb-extension/index");
    for (const tool of ["get_capabilities", "memory_recall", "memory_search_knowledge", "memory_get_knowledge_page",
      "memory_get_knowledge_tree", "read_mission_board", "read_project_board", "get_mission", "get_mission_events",
      "list_missions", "list_managed_machines", "get_budget", "get_consult_result"]) {
      expect(isReadOnlyMcpTool(`sandboxed__${tool}`)).toBe(true);
    }
    expect(isReadOnlyMcpTool("turbo_lean__turbo_check_decl")).toBe(true);
    for (const tool of ["write_mission_board", "write_project_board", "send_message_to_mission", "start_mission",
      "spawn_managed_machine", "consult_model", "ask_mission", "secret_get", "secret_list", "cancel_mission",
      "harvest_managed_file", "thread_reader_mutation"]) {
      expect(isReadOnlyMcpTool(`sandboxed__${tool}`)).toBe(false);
    }
  });
});

describe("Pi MCP result budget", () => {
  it("bounds both the next model input and the persisted tool details", async () => {
    const { formatMcpContent } = await import("../../lean/OrbCore/pi/orb-extension/index");
    const result = { content: [{ type: "text", text: "🍊".repeat(165000) }] };
    const bounded = formatMcpContent(result);
    expect(Buffer.byteLength(bounded.content[0].text)).toBeLessThanOrEqual(16384);
    expect(bounded.content[0].text).toContain("Orb truncated");
    expect(bounded.content[0].text).not.toContain("�");
    expect(bounded.details).toEqual({ truncated: true, originalBytes: 660000 });
    const small = { content: [{ type: "text", text: "ok" }] };
    expect(formatMcpContent(small)).toEqual({ ...small, details: small });
    expect(formatMcpContent({ ...small, structuredContent: result }).details).toMatchObject({ truncated: true });
  });
  it("bounds a legacy saved result on resume without modifying the original session", async () => {
    const { default: install } = await import("../../lean/OrbCore/pi/orb-extension/index");
    vi.stubEnv("ORB_PI_DISABLE_TURBO_LEAN_MCP", "1");
    vi.stubEnv("SANDBOXED_MCP_URL", "");
    vi.stubEnv("SANDBOXED_MCP_API_URL", "");
    const on = vi.fn();
    try {
      await install({ registerFlag: vi.fn(), on } as never);
      const hook = on.mock.calls.find(([name]) => name === "context")![1];
      const original = { role: "toolResult", toolName: "sandboxed__list_privileged_access", toolCallId: "t",
        content: [{ type: "text", text: "x".repeat(650576) }] };
      const user = { role: "user", content: "follow up" };
      const { messages } = hook({ messages: [original, user] });
      expect(messages[0].toolCallId).toBe("t");
      expect(messages[0].content[0].text).toContain("Orb truncated");
      expect(messages[1]).toBe(user);
      expect(original.content[0].text.length).toBe(650576);
      expect(hook({ messages })).toBeUndefined();
    } finally {
      vi.unstubAllEnvs();
    }
  });

});
