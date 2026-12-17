import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { clearConnection, setConnection } from "../src/api";
import {
  MAX_WARM_MISSIONS,
  resetBackgroundSyncMonitorForTest,
  setBackgroundSyncMode,
} from "../src/backgroundSync";
import {
  applyLiveEventsToTranscriptCache,
  attachMissionStream,
  forgetPrefetchPauses,
  isMissionDirtyWhileUnfocused,
  isMissionWarmLive,
  loadTranscript,
  noteLiveMissionIds,
  peekReadyTranscript,
  peekTranscript,
  prefetchTranscript,
  putTranscript,
  retainTranscript,
  warmRecentMissionIds,
} from "../src/missionCache";
import { cacheReset } from "../src/pageCache";
import { buildTranscript } from "../src/transcriptModel";
import { clearPersistentCache, resetPersistentCacheMemoryForTest } from "../src/persistentCache";
import {
  resetMissionOpenCapabilityForTest,
  setMultiplexSyncEnabledForTest,
  type StoredEvent,
} from "../src/stream";

class FakeSyncSocket {
  static instances: FakeSyncSocket[] = [];
  static OPEN = 1;
  readyState = 0;
  sent: Record<string, unknown>[] = [];
  onopen: (() => void) | null = null;
  onmessage: ((ev: { data: string }) => void) | null = null;
  onerror: (() => void) | null = null;
  onclose: (() => void) | null = null;

  constructor(public url: string, public protocols?: string | string[]) {
    FakeSyncSocket.instances.push(this);
    queueMicrotask(() => {
      this.readyState = FakeSyncSocket.OPEN;
      this.onopen?.();
    });
  }

  send(payload: string) {
    const parsed = JSON.parse(payload) as Record<string, unknown>;
    this.sent.push(parsed);
    if (parsed.op === "subscribe" && typeof parsed.mission_id === "string") {
      const mid = parsed.mission_id;
      const sinceSeq = typeof parsed.since_seq === "number" ? parsed.since_seq : null;
      queueMicrotask(() => {
        this.onmessage?.({ data: JSON.stringify({ type: "subscribed", mission_id: mid }) });
        this.onmessage?.({
          data: JSON.stringify({
            type: "sync_caught_up",
            mission_id: mid,
            replayed: 0,
            cursor: sinceSeq,
          }),
        });
      });
    }
  }

  close() {
    this.readyState = 3;
    this.onclose?.();
  }
}

function makeOpenBundleResponse(missionId: string, events: StoredEvent[]) {
  const maxSeq = events.reduce((m, e) => Math.max(m, e.sequence), 0);
  return new Response(
    JSON.stringify({
      protocol: 1,
      mission: {
        id: missionId,
        title: `Mission ${missionId}`,
        status: "awaiting_user",
        backend: "claudecode",
        history: [],
        created_at: "2026-12-17T10:00:00Z",
        updated_at: "2026-12-17T10:05:00Z",
      },
      events,
      queue: [],
      max_seq: maxSeq,
      page_max_seq: maxSeq,
      next_cursor: maxSeq,
      has_more: false,
    }),
    { status: 200, headers: { "Content-Type": "application/json" } },
  );
}

beforeEach(async () => {
  localStorage.clear();
  cacheReset();
  forgetPrefetchPauses();
  resetMissionOpenCapabilityForTest();
  await clearPersistentCache();
  resetPersistentCacheMemoryForTest();
  setBackgroundSyncMode("auto");
  resetBackgroundSyncMonitorForTest();
  FakeSyncSocket.instances = [];
  delete document.documentElement.dataset.windowFocused;
  Object.defineProperty(document, "hidden", { configurable: true, get: () => false });
  Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" });
});

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
  forgetPrefetchPauses();
  setMultiplexSyncEnabledForTest(false);
  clearConnection();
  setBackgroundSyncMode("auto");
  resetBackgroundSyncMonitorForTest();
  delete document.documentElement.dataset.windowFocused;
  Object.defineProperty(document, "hidden", { configurable: true, get: () => false });
  Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" });
  delete (window as unknown as Record<string, unknown>).__ORB_DESKTOP__;
  vi.unstubAllGlobals();
});

describe("lossless Hyprland window-unfocus buffering & tiled prefetch", () => {
  it("folds live WS batches in-memory when windowFocused === 'false' and document.hidden === true with 0 refocus fetches", async () => {
    setConnection("http://hyprland-focus.test", "jwt-hypr");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let openFetches = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/open?")) {
          openFetches++;
          return makeOpenBundleResponse("m-hypr", [
            {
              id: 1,
              mission_id: "m-hypr",
              sequence: 1,
              event_type: "user_message",
              event_id: "u-1",
              timestamp: "2026-12-17T10:00:00Z",
              content: "Run benchmark",
              metadata: {},
            },
          ]);
        }
        return Response.json([]);
      }),
    );

    const release = retainTranscript("m-hypr");
    await loadTranscript("m-hypr");
    const detach = attachMissionStream("m-hypr", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(isMissionWarmLive("m-hypr")).toBe(true));
    expect(openFetches).toBe(1);

    // Switch away to Ghostty (Hyprland tiled blur) and detach active view
    detach();
    release();
    document.documentElement.dataset.windowFocused = "false";

    const sock = FakeSyncSocket.instances[0];
    expect(sock.sent).toContainEqual(
      expect.objectContaining({
        op: "subscribe",
        mission_id: "m-hypr",
        delta_mode: "incremental",
      }),
    );

    // Stream incremental text_delta + tool_call + tool_result + assistant_message while blurred
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: "m-hypr",
        sequence: 2,
        mode: "delta",
        content: "Step 1: ",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: "m-hypr",
        sequence: 3,
        mode: "delta",
        content: "measuring.",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: "m-hypr",
        id: "a-4",
        sequence: 4,
        content: "Step 1: measuring. All green!",
        success: true,
      }),
    });

    // Must remain WarmLive and clean (0 dirty flags, monotonic cursor = 4)
    expect(isMissionWarmLive("m-hypr")).toBe(true);
    expect(isMissionDirtyWhileUnfocused("m-hypr")).toBe(false);
    expect(peekReadyTranscript("m-hypr")?.cursor).toBe(4);
    expect(
      peekReadyTranscript("m-hypr")?.items.some(
        (i) => i.kind === "text" && i.text.includes("All green!"),
      ),
    ).toBe(true);

    // Even if document.hidden === true (workspace switch), incoming frames still fold losslessly
    Object.defineProperty(document, "hidden", { configurable: true, get: () => true });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "user_message",
        mission_id: "m-hypr",
        id: "u-5",
        sequence: 5,
        content: "Follow-up",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: "m-hypr",
        id: "a-6",
        sequence: 6,
        content: "Follow-up answered while hidden!",
        success: true,
      }),
    });

    expect(isMissionWarmLive("m-hypr")).toBe(true);
    expect(isMissionDirtyWhileUnfocused("m-hypr")).toBe(false);
    expect(peekReadyTranscript("m-hypr")?.cursor).toBe(6);

    // Refocus Orb (Option+O): loadTranscript resolves immediately with 0 extra network fetches!
    Object.defineProperty(document, "hidden", { configurable: true, get: () => false });
    document.documentElement.dataset.windowFocused = "true";
    const reopened = await loadTranscript("m-hypr");
    expect(openFetches).toBe(1);
    expect(reopened.cursor).toBe(6);
    expect(
      reopened.items.some(
        (i) => i.kind === "text" && i.text.includes("Follow-up answered while hidden!"),
      ),
    ).toBe(true);
  });

  it("caps pumpPrefetch to maxConcurrent = 1 when windowFocused === 'false' and pauses only when document.hidden === true", async () => {
    setConnection("http://tiled-prefetch.test", "jwt-pf");

    let inflight = 0;
    let peakInflight = 0;
    const resolvers: Array<() => void> = [];
    const requestedIds: string[] = [];

    vi.stubGlobal(
      "fetch",
      vi.fn((input: RequestInfo | URL) => {
        const url = String(input);
        const match = /\/missions\/([^/]+)\/open/.exec(url);
        const mid = match?.[1] ?? "unknown";
        requestedIds.push(mid);
        inflight++;
        peakInflight = Math.max(peakInflight, inflight);
        return new Promise<Response>((resolve) => {
          resolvers.push(() => {
            inflight--;
            resolve(
              makeOpenBundleResponse(mid, [
                {
                  id: 1,
                  mission_id: mid,
                  sequence: 1,
                  event_type: "user_message",
                  event_id: `u-${mid}`,
                  timestamp: "2026-12-17T10:00:00Z",
                  content: `Prompt ${mid}`,
                  metadata: {},
                },
              ]),
            );
          });
        });
      }),
    );

    // 1. When document.hidden === true, prefetch must pause completely.
    Object.defineProperty(document, "hidden", { configurable: true, get: () => true });
    prefetchTranscript("m-pf-1");
    prefetchTranscript("m-pf-2");
    await new Promise((r) => setTimeout(r, 20));
    expect(requestedIds).toHaveLength(0);

    // 2. When visible but tiled unfocused (windowFocused === "false"), prefetch runs at maxConcurrent = 1.
    Object.defineProperty(document, "hidden", { configurable: true, get: () => false });
    document.documentElement.dataset.windowFocused = "false";
    prefetchTranscript("m-pf-1");
    prefetchTranscript("m-pf-2");
    prefetchTranscript("m-pf-3");

    await vi.waitFor(() => expect(requestedIds).toHaveLength(1));
    expect(peakInflight).toBe(1);

    // Complete first -> second starts, still capped at 1 concurrent
    resolvers.shift()?.();
    await vi.waitFor(() => expect(requestedIds).toHaveLength(2));
    expect(peakInflight).toBe(1);

    // Complete remaining
    resolvers.shift()?.();
    await vi.waitFor(() => expect(requestedIds).toHaveLength(3));
    resolvers.shift()?.();
    await vi.waitFor(() => expect(peekReadyTranscript("m-pf-3")).toBeDefined());
    expect(peakInflight).toBe(1);
  });
});

describe("unopened live mission background sync & instant inbox_answer_push", () => {
  it("immediately subscribes unopened live missions, buffers live deltas in RAM, and bounds to MAX_WARM_MISSIONS", async () => {
    setConnection("http://unopened-live.test", "jwt-live");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let resolveOpen!: () => void;
    const openGate = new Promise<void>((r) => {
      resolveOpen = r;
    });
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/missions/m-brand-new/open")) {
          await openGate;
          return makeOpenBundleResponse("m-brand-new", [
            {
              id: 1,
              mission_id: "m-brand-new",
              sequence: 1,
              event_type: "user_message",
              event_id: "u-1",
              timestamp: "2026-12-17T10:00:00Z",
              content: "Initial prompt",
              metadata: {},
            },
          ]);
        }
        return makeOpenBundleResponse("m-other", []);
      }),
    );

    // Brand-new unopened mission discovered via noteLiveMissionIds
    noteLiveMissionIds(["m-brand-new"]);

    // Included in warmRecentMissionIds immediately without needing prior peekReadyTranscript
    expect(warmRecentMissionIds()).toContain("m-brand-new");
    const seeded = peekTranscript("m-brand-new");
    expect(seeded).toMatchObject({
      fromLog: true,
      detailsPending: true,
      hasOlder: true,
      spineComplete: false,
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() =>
      expect(sock.sent).toContainEqual(
        expect.objectContaining({
          op: "subscribe",
          mission_id: "m-brand-new",
          delta_mode: "incremental",
        }),
      ),
    );

    // Live incremental text_delta + assistant_message arrive BEFORE user ever clicks the mission!
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: "m-brand-new",
        sequence: 2,
        mode: "delta",
        content: "Streaming live ",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: "m-brand-new",
        sequence: 3,
        mode: "delta",
        content: "before click!",
      }),
    });

    await vi.waitFor(() =>
      expect(
        peekTranscript("m-brand-new")?.items.some(
          (i) => i.kind === "text" && i.text === "Streaming live before click!",
        ),
      ).toBe(true),
    );

    // Once background prefetch resolves, the mission upgrades to WarmLive with both prompt and live text!
    resolveOpen();
    await vi.waitFor(() => expect(isMissionWarmLive("m-brand-new")).toBe(true));
    const ready = peekReadyTranscript("m-brand-new");
    expect(ready?.items.some((i) => i.kind === "user" && i.text === "Initial prompt")).toBe(true);
    expect(
      ready?.items.some((i) => i.kind === "text" && i.text.includes("Streaming live before click!")),
    ).toBe(true);

    // Respects MAX_WARM_MISSIONS cap when many unopened live missions exist
    const manyIds = Array.from({ length: MAX_WARM_MISSIONS + 5 }, (_, i) => `m-cap-${i}`);
    noteLiveMissionIds(manyIds);
    expect(warmRecentMissionIds().length).toBeLessThanOrEqual(MAX_WARM_MISSIONS);
  });

  it("produces a click-renderable prompt+answer tail on inbox_answer_push while scheduling background enrichment without regressing detailsPending", async () => {
    setConnection("http://inbox-push.test", "jwt-inbox");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let resolveEnrich!: () => void;
    const enrichGate = new Promise<void>((r) => {
      resolveEnrich = r;
    });
    let enrichCalls = 0;

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/missions/m-inbox-fast/open")) {
          enrichCalls++;
          await enrichGate;
          return makeOpenBundleResponse("m-inbox-fast", [
            {
              id: 1,
              mission_id: "m-inbox-fast",
              sequence: 1,
              event_type: "user_message",
              event_id: "u-1",
              timestamp: "2026-12-17T10:00:00Z",
              content: "Summarize PR #42",
              metadata: {},
            },
            {
              id: 2,
              mission_id: "m-inbox-fast",
              sequence: 2,
              event_type: "tool_call",
              tool_call_id: "tc-1",
              tool_name: "Bash",
              timestamp: "2026-12-17T10:00:01Z",
              content: JSON.stringify({ command: "git diff --stat" }),
              metadata: {},
            },
            {
              id: 3,
              mission_id: "m-inbox-fast",
              sequence: 3,
              event_type: "tool_result",
              tool_call_id: "tc-1",
              tool_name: "Bash",
              timestamp: "2026-12-17T10:00:02Z",
              content: JSON.stringify("3 files changed"),
              metadata: {},
            },
            {
              id: 4,
              mission_id: "m-inbox-fast",
              sequence: 4,
              event_type: "assistant_message",
              event_id: "a-4",
              timestamp: "2026-12-17T10:00:03Z",
              content: "PR #42 updates 3 files cleanly.",
              metadata: {},
            },
          ]);
        }
        return Response.json([]);
      }),
    );

    // Keep sync WS alive via a focused mission
    const detach = attachMissionStream("m-keepalive", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];

    // Receive inbox_answer_push with prompt + answer
    sock.onmessage?.({
      data: JSON.stringify({
        type: "inbox_answer_push",
        event_type: "assistant_message",
        mission_id: "m-inbox-fast",
        sequence: 4,
        id: "a-4",
        prompt: "Summarize PR #42",
        content: "PR #42 updates 3 files cleanly.",
      }),
    });

    // Immediately click-renderable with BOTH prompt and answer, while detailsPending protects tool-fold recovery
    const preview = peekTranscript("m-inbox-fast");
    expect(preview?.detailsPending).toBe(true);
    expect(peekReadyTranscript("m-inbox-fast")).toBeUndefined();
    expect(preview?.items.some((i) => i.kind === "user" && i.text === "Summarize PR #42")).toBe(true);
    expect(
      preview?.items.some((i) => i.kind === "text" && i.text.includes("PR #42 updates 3 files cleanly.")),
    ).toBe(true);

    // Background enrichment was scheduled automatically
    await vi.waitFor(() => expect(enrichCalls).toBe(1));
    resolveEnrich();
    await vi.waitFor(() => expect(peekReadyTranscript("m-inbox-fast")).toBeDefined());
    const full = peekReadyTranscript("m-inbox-fast")!;
    expect(full.detailsPending).toBeUndefined();
    expect(full.items.some((i) => i.kind === "tool" || i.kind === "work")).toBe(true);

    detach();
  });
});

describe("two-stage viewport-tail-first cold reduction & terminal persistence coalescing", () => {
  it("publishes newest 4 turns immediately on frame 0 when cold reduction exceeds 6 ms and hydrates older turns without losing live events", async () => {
    setConnection("http://cold-stage.test", "jwt-cold");

    // Build a 10-turn, 100-event cold transcript (10 events per turn: user + 4 tool_call/tool_result + assistant)
    const events: StoredEvent[] = [];
    let seq = 1;
    for (let turn = 1; turn <= 10; turn++) {
      events.push({
        id: seq,
        mission_id: "m-cold-large",
        sequence: seq++,
        event_type: "user_message",
        event_id: `u-${turn}`,
        timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:00Z`,
        content: `User turn ${turn}`,
        metadata: {},
      });
      for (let t = 1; t <= 4; t++) {
        const callId = `tc-${turn}-${t}`;
        events.push({
          id: seq,
          mission_id: "m-cold-large",
          sequence: seq++,
          event_type: "tool_call",
          tool_call_id: callId,
          tool_name: "Bash",
          timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:01Z`,
          content: JSON.stringify({ command: `echo ${turn}-${t}` }),
          metadata: {},
        });
        events.push({
          id: seq,
          mission_id: "m-cold-large",
          sequence: seq++,
          event_type: "tool_result",
          tool_call_id: callId,
          tool_name: "Bash",
          timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:02Z`,
          content: JSON.stringify(`out ${turn}-${t}`),
          metadata: {},
        });
      }
      events.push({
        id: seq,
        mission_id: "m-cold-large",
        sequence: seq++,
        event_type: "assistant_message",
        event_id: `a-${turn}`,
        timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:05Z`,
        content: `Assistant answer ${turn}`,
        metadata: {},
      });
    }
    expect(events.length).toBe(100);

    vi.stubGlobal(
      "fetch",
      vi.fn(async () => makeOpenBundleResponse("m-cold-large", events)),
    );

    // Simulate > 6 ms elapsed on synchronous cold reduction
    let fakeNow = 1000;
    vi.spyOn(performance, "now").mockImplementation(() => {
      fakeNow += 7;
      return fakeNow;
    });

    const frame0 = await loadTranscript("m-cold-large");
    // Frame 0 immediately has newest 4 turns (turns 7..10) and did NOT block on older turns 1..6
    const frame0Users = frame0.items.filter((i) => i.kind === "user").map((i) => i.text);
    expect(frame0Users).toEqual(["User turn 7", "User turn 8", "User turn 9", "User turn 10"]);
    expect(
      frame0.items.some((i) => i.kind === "text" && i.text.includes("Assistant answer 10")),
    ).toBe(true);

    // Live event arriving before idle hydration pass must NOT be lost!
    applyLiveEventsToTranscriptCache("m-cold-large", [
      {
        type: "assistant_message",
        sequence: seq,
        eventId: "a-live-after-stage",
        data: { id: "a-live-after-stage", content: "Live post-stage reply", success: true },
      },
    ]);

    // Wait for scheduled idle hydration pass to hydrate all 10 turns + live reply
    await vi.waitFor(() => {
      const hydrated = peekReadyTranscript("m-cold-large");
      const users = hydrated?.items.filter((i) => i.kind === "user") ?? [];
      expect(users).toHaveLength(10);
    });

    const finalSnap = peekReadyTranscript("m-cold-large")!;
    expect(finalSnap.items.some((i) => i.kind === "user" && i.text === "User turn 1")).toBe(true);
    expect(finalSnap.items.some((i) => i.kind === "user" && i.text === "User turn 10")).toBe(true);
    expect(
      finalSnap.items.some((i) => i.kind === "text" && i.text.includes("Live post-stage reply")),
    ).toBe(true);
  });

  it("coalesces terminal assistant_message persistence at 1,000 ms instead of 3,500 ms", async () => {
    vi.useFakeTimers();
    setConnection("http://persist-settle.test", "jwt-persist");

    const nativeCalls: Array<{ cmd: string; missionId?: string }> = [];
    (window as unknown as Record<string, unknown>).__ORB_DESKTOP__ = {
      core: {
        invoke: vi.fn(async (cmd: string, args?: Record<string, unknown>) => {
          nativeCalls.push({ cmd, missionId: args?.mission_id as string | undefined });
          return null;
        }),
      },
    };

    // 1. Mid-turn non-terminal streaming update uses the 3,500 ms debounce
    const initialStream = [
      { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Hello" } },
    ];
    putTranscript("m-mid", {
      fromLog: true,
      cursor: 1,
      items: buildTranscript(initialStream),
      stream: initialStream,
    });
    await vi.advanceTimersByTimeAsync(1_100);
    expect(nativeCalls.some((c) => c.cmd === "ui_cache_put_transcript" && c.missionId === "m-mid")).toBe(false);
    await vi.advanceTimersByTimeAsync(2_500);
    expect(nativeCalls.some((c) => c.cmd === "ui_cache_put_transcript" && c.missionId === "m-mid")).toBe(true);

    // 2. Terminal assistant_message settles to orb-locald SQLite at 1,000 ms!
    nativeCalls.length = 0;
    applyLiveEventsToTranscriptCache("m-mid", [
      {
        type: "assistant_message",
        sequence: 2,
        eventId: "a2",
        data: { id: "a2", content: "Completed answer!", success: true },
      },
    ]);
    await vi.advanceTimersByTimeAsync(900);
    expect(nativeCalls.some((c) => c.cmd === "ui_cache_put_transcript" && c.missionId === "m-mid")).toBe(false);
    await vi.advanceTimersByTimeAsync(150);
    expect(nativeCalls.some((c) => c.cmd === "ui_cache_put_transcript" && c.missionId === "m-mid")).toBe(true);
  });
});
