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
  flushPendingPersistedTranscripts,
  forgetPrefetchPauses,
  hydrateTranscriptFromDisk,
  isMissionDirtyWhileUnfocused,
  isMissionWarmLive,
  loadOlderTranscript,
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
import {
  clearPersistentCache,
  loadPersistedTranscriptTail,
  resetPersistentCacheMemoryForTest,
} from "../src/persistentCache";
import { historyScope } from "../src/resourceCache";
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

  it("never persists truncated 4-turn settledItems on early pagehide flush, persists full 10 turns after idle hydration, and cancels staged hydration on putTranscript", async () => {
    setConnection("http://cold-persist.test", "jwt-cold-persist");

    const events: StoredEvent[] = [];
    let seq = 1;
    for (let turn = 1; turn <= 10; turn++) {
      events.push({
        id: seq,
        mission_id: "m-cold-persist",
        sequence: seq++,
        event_type: "user_message",
        event_id: `u-${turn}`,
        timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:00Z`,
        content: `Persist turn ${turn}`,
        metadata: {},
      });
      for (let t = 1; t <= 4; t++) {
        const callId = `tc-${turn}-${t}`;
        events.push({
          id: seq,
          mission_id: "m-cold-persist",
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
          mission_id: "m-cold-persist",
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
        mission_id: "m-cold-persist",
        sequence: seq++,
        event_type: "assistant_message",
        event_id: `a-${turn}`,
        timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:05Z`,
        content: `Persist answer ${turn}`,
        metadata: {},
      });
    }

    vi.stubGlobal(
      "fetch",
      vi.fn(async () => makeOpenBundleResponse("m-cold-persist", events)),
    );

    const idleQueue: Array<{ id: number; cb: () => void; cancelled: boolean }> = [];
    let nextIdleId = 1;
    vi.stubGlobal("requestIdleCallback", (cb: () => void) => {
      const entry = { id: nextIdleId++, cb, cancelled: false };
      idleQueue.push(entry);
      return entry.id;
    });
    vi.stubGlobal("cancelIdleCallback", (id: number) => {
      const entry = idleQueue.find((e) => e.id === id);
      if (entry) entry.cancelled = true;
    });

    let fakeNow = 1000;
    const perfSpy = vi.spyOn(performance, "now").mockImplementation(() => {
      fakeNow += 7;
      return fakeNow;
    });

    const frame0 = await loadTranscript("m-cold-persist");
    expect(frame0.stagedPending).toBe(true);
    expect(frame0.items.filter((i) => i.kind === "user")).toHaveLength(4);
    expect(idleQueue).toHaveLength(1);

    // 1. Early pagehide flush BEFORE idle hydration completes must NOT persist truncated 4-turn settledItems!
    window.dispatchEvent(new Event("pagehide"));
    await Promise.resolve();
    const earlyPersisted = await loadPersistedTranscriptTail<ReturnType<typeof peekReadyTranscript>>(
      historyScope(),
      "m-cold-persist",
      200,
    );
    expect(earlyPersisted?.snapshot?.settledItems).toEqual([]);
    expect(earlyPersisted?.snapshot?.settledSeq).toBe(0);
    expect(earlyPersisted?.snapshot?.stream).toHaveLength(100);

    // Cold boot from early flush rebuilds ALL 10 turns from stream (restore normal performance.now)
    perfSpy.mockRestore();
    cacheReset();
    forgetPrefetchPauses();
    const rebootedEarly = await hydrateTranscriptFromDisk("m-cold-persist");
    expect(rebootedEarly?.items.filter((i) => i.kind === "user")).toHaveLength(10);
    expect(rebootedEarly?.items.some((i) => i.kind === "user" && i.text === "Persist turn 1")).toBe(true);
    expect(rebootedEarly?.items.some((i) => i.kind === "user" && i.text === "Persist turn 10")).toBe(true);

    // 2. Now test full idle hydration -> persistence -> restart round-trip
    cacheReset();
    forgetPrefetchPauses();
    await clearPersistentCache();
    resetPersistentCacheMemoryForTest();
    idleQueue.length = 0;

    fakeNow = 2000;
    const perfSpy2 = vi.spyOn(performance, "now").mockImplementation(() => {
      fakeNow += 7;
      return fakeNow;
    });

    const staged2 = await loadTranscript("m-cold-persist");
    expect(staged2.stagedPending).toBe(true);
    // MissionView writes the merged tail back before idle rendering.
    putTranscript("m-cold-persist", { ...staged2, items: [...staged2.items] });
    expect(idleQueue).toHaveLength(1);

    // Run idle hydration
    perfSpy2.mockRestore();
    const pendingIdle = idleQueue.shift()!;
    expect(pendingIdle.cancelled).toBe(false);
    pendingIdle.cb();

    // A late preview must not undo the completed render.
    putTranscript("m-cold-persist", { ...staged2 });
    const hydrated = peekReadyTranscript("m-cold-persist")!;
    expect(hydrated.stagedPending).toBeUndefined();
    expect(hydrated.items.filter((i) => i.kind === "user")).toHaveLength(10);

    // Flush persisted snapshot after hydration -> settledItems must hold all 10 turns!
    flushPendingPersistedTranscripts();
    await Promise.resolve();
    const persistedFull = await loadPersistedTranscriptTail<ReturnType<typeof peekReadyTranscript>>(
      historyScope(),
      "m-cold-persist",
      200,
    );
    expect(persistedFull?.snapshot?.settledSeq).toBe(100);
    expect(
      persistedFull?.snapshot?.settledItems?.filter((i) => i.kind === "user"),
    ).toHaveLength(10);

    // Simulate cold restart from SQLite/IDB: all 10 turns restore immediately
    cacheReset();
    forgetPrefetchPauses();
    const rebootedFull = await hydrateTranscriptFromDisk("m-cold-persist");
    expect(rebootedFull?.items.filter((i) => i.kind === "user")).toHaveLength(10);
    expect(rebootedFull?.items.some((i) => i.kind === "user" && i.text === "Persist turn 1")).toBe(true);
    expect(rebootedFull?.items.some((i) => i.kind === "text" && i.text.includes("Persist answer 10"))).toBe(true);

    // 3. Overwriting via putTranscript cancels pending staged hydration
    cacheReset();
    forgetPrefetchPauses();
    await clearPersistentCache();
    resetPersistentCacheMemoryForTest();
    idleQueue.length = 0;
    fakeNow = 3000;
    const perfSpy3 = vi.spyOn(performance, "now").mockImplementation(() => {
      fakeNow += 7;
      return fakeNow;
    });
    await loadTranscript("m-cold-persist");
    perfSpy3.mockRestore();
    expect(idleQueue).toHaveLength(1);
    const replacementStream = [
      { type: "user_message", sequence: 1, eventId: "u-rep", data: { id: "u-rep", content: "Replaced" } },
    ];
    putTranscript("m-cold-persist", {
      fromLog: true,
      cursor: 1,
      items: buildTranscript(replacementStream),
      stream: replacementStream,
    });
    expect(idleQueue[0].cancelled).toBe(true);
    idleQueue[0].cb();
    expect(peekReadyTranscript("m-cold-persist")?.items.filter((i) => i.kind === "user").map((i) => i.text)).toEqual([
      "Replaced",
    ]);
  });

  it("preserves scheduled idle hydration across loadTranscript(id) disk reload (>6 ms) and early-return loadOlderTranscript", async () => {
    setConnection("http://disk-staged.test", "jwt-disk-staged");

    const events: StoredEvent[] = [];
    let seq = 1;
    for (let turn = 1; turn <= 10; turn++) {
      events.push({
        id: seq,
        mission_id: "m-disk-staged",
        sequence: seq++,
        event_type: "user_message",
        event_id: `u-${turn}`,
        timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:00Z`,
        content: `Disk turn ${turn}`,
        metadata: {},
      });
      for (let t = 1; t <= 4; t++) {
        const callId = `tc-d-${turn}-${t}`;
        events.push({
          id: seq,
          mission_id: "m-disk-staged",
          sequence: seq++,
          event_type: "tool_call",
          tool_call_id: callId,
          tool_name: "Bash",
          timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:01Z`,
          content: JSON.stringify({ command: `echo d-${turn}-${t}` }),
          metadata: {},
        });
        events.push({
          id: seq,
          mission_id: "m-disk-staged",
          sequence: seq++,
          event_type: "tool_result",
          tool_call_id: callId,
          tool_name: "Bash",
          timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:02Z`,
          content: JSON.stringify(`out d-${turn}-${t}`),
          metadata: {},
        });
      }
      events.push({
        id: seq,
        mission_id: "m-disk-staged",
        sequence: seq++,
        event_type: "assistant_message",
        event_id: `a-${turn}`,
        timestamp: `2026-12-17T10:${String(turn).padStart(2, "0")}:05Z`,
        content: `Disk answer ${turn}`,
        metadata: {},
      });
    }

    const fetchMock = vi.fn(async () => makeOpenBundleResponse("m-disk-staged", events));
    vi.stubGlobal("fetch", fetchMock);

    const idleQueue: Array<{ id: number; cb: () => void; cancelled: boolean }> = [];
    let nextIdleId = 1;
    vi.stubGlobal("requestIdleCallback", (cb: () => void) => {
      const entry = { id: nextIdleId++, cb, cancelled: false };
      idleQueue.push(entry);
      return entry.id;
    });
    vi.stubGlobal("cancelIdleCallback", (id: number) => {
      const entry = idleQueue.find((e) => e.id === id);
      if (entry) entry.cancelled = true;
    });

    // Seed disk cache with raw 100-event stream (no prebuilt settledItems) via early pagehide flush
    let fakeNow = 1000;
    const perfSpy1 = vi.spyOn(performance, "now").mockImplementation(() => {
      fakeNow += 7;
      return fakeNow;
    });
    await loadTranscript("m-disk-staged");
    window.dispatchEvent(new Event("pagehide"));
    await Promise.resolve();
    perfSpy1.mockRestore();

    // Simulate cold restart: clear memory cache, keep disk cache, and ensure loadTranscript hits disk
    cacheReset();
    forgetPrefetchPauses();
    idleQueue.length = 0;
    fetchMock.mockClear();

    fakeNow = 2000;
    const perfSpy2 = vi.spyOn(performance, "now").mockImplementation(() => {
      fakeNow += 7;
      return fakeNow;
    });

    const stagedDisk = await loadTranscript("m-disk-staged");
    expect(fetchMock).not.toHaveBeenCalled();
    expect(stagedDisk.stagedPending).toBe(true);
    expect(stagedDisk.items.filter((i) => i.kind === "user").map((i) => i.text)).toEqual([
      "Disk turn 7",
      "Disk turn 8",
      "Disk turn 9",
      "Disk turn 10",
    ]);
    // Scheduled idle callback must remain active (not cancelled by transcriptJob's fromDisk saveSnapshot)
    // and not double-scheduled.
    expect(idleQueue).toHaveLength(1);
    expect(idleQueue[0].cancelled).toBe(false);

    // An early-return loadOlderTranscript (hasOlder === false) during pending stage hydration must NOT cancel it
    const olderNoop = await loadOlderTranscript("m-disk-staged");
    expect(olderNoop.stagedPending).toBe(true);
    expect(idleQueue).toHaveLength(1);
    expect(idleQueue[0].cancelled).toBe(false);

    // Fire the idle hydration callback -> hydrates all 10 turns and clears stagedPending
    perfSpy2.mockRestore();
    idleQueue[0].cb();

    const hydrated = peekReadyTranscript("m-disk-staged")!;
    expect(hydrated.stagedPending).toBeUndefined();
    expect(hydrated.items.filter((i) => i.kind === "user")).toHaveLength(10);
    expect(hydrated.items.some((i) => i.kind === "user" && i.text === "Disk turn 1")).toBe(true);
    expect(hydrated.items.some((i) => i.kind === "user" && i.text === "Disk turn 10")).toBe(true);
  });
});

describe("pre-buffered detailsPending WS frames, OrbCore incremental delta wire contract, and visibilitychange", () => {
  it("preserves pre-buffered WS frames arriving before fetchTranscript starts on a detailsPending mission", async () => {
    setConnection("http://prebuf-ws.test", "jwt-prebuf");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let resolveBlocker!: () => void;
    const blockerGate = new Promise<void>((r) => {
      resolveBlocker = r;
    });
    let prebufFetchStarted = false;

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/missions/m-blocker/open")) {
          await blockerGate;
          return makeOpenBundleResponse("m-blocker", []);
        }
        if (url.includes("/missions/m-prebuf/open")) {
          prebufFetchStarted = true;
          // Server DB watermark is only seq 1 (earlier than pre-buffered WS frames 2..3!)
          return makeOpenBundleResponse("m-prebuf", [
            {
              id: 1,
              mission_id: "m-prebuf",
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

    // Cap prefetch concurrency to 1 and occupy the slot with m-blocker so m-prebuf waits in queue
    document.documentElement.dataset.windowFocused = "false";
    prefetchTranscript("m-blocker");
    await new Promise((r) => setTimeout(r, 10));

    // Discover unopened live mission -> seeds detailsPending: true + starts WS sub, queues prefetch
    noteLiveMissionIds(["m-prebuf"]);
    expect(peekTranscript("m-prebuf")?.detailsPending).toBe(true);
    expect(prebufFetchStarted).toBe(false);

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() =>
      expect(sock.sent).toContainEqual(
        expect.objectContaining({ op: "subscribe", mission_id: "m-prebuf" }),
      ),
    );

    // Pre-buffer live WS frames seq 2..3 BEFORE fetchTranscript("m-prebuf") even starts
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: "m-prebuf",
        sequence: 2,
        mode: "delta",
        delta: "Pre-buffered ",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: "m-prebuf",
        sequence: 3,
        mode: "delta",
        delta: "live text!",
      }),
    });
    await vi.waitFor(() =>
      expect(
        peekTranscript("m-prebuf")?.items.some(
          (i) => i.kind === "text" && i.text === "Pre-buffered live text!",
        ),
      ).toBe(true),
    );
    expect(prebufFetchStarted).toBe(false);

    // Release blocker -> fetchTranscript("m-prebuf") runs with NO extra WS frames arriving during /open
    resolveBlocker();
    await vi.waitFor(() => expect(peekReadyTranscript("m-prebuf")).toBeDefined());

    const ready = peekReadyTranscript("m-prebuf")!;
    expect(ready.cursor).toBe(3);
    expect(ready.items.some((i) => i.kind === "user" && i.text === "Initial prompt")).toBe(true);
    expect(
      ready.items.some((i) => i.kind === "text" && i.text === "Pre-buffered live text!"),
    ).toBe(true);
  });

  it("handles OrbCore incremental {delta, mode: 'delta'} frames without content across 300 chunks (>256 liveTail cap) without prefix loss", async () => {
    setConnection("http://delta-wire.test", "jwt-delta");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        const match = /\/missions\/([^/]+)\/open/.exec(url);
        const mid = match?.[1] ?? "m-delta-unseq";
        return makeOpenBundleResponse(mid, [
          {
            id: 1,
            mission_id: mid,
            sequence: 1,
            event_type: "user_message",
            event_id: `u-${mid}`,
            timestamp: "2026-12-17T10:00:00Z",
            content: "Stream 300 chunks",
            metadata: {},
          },
        ]);
      }),
    );

    // 1. Unsequenced 300 chunks -> must coalesce in liveTail (never hitting 256 cap!)
    const rel1 = retainTranscript("m-delta-unseq");
    await loadTranscript("m-delta-unseq");
    const detach1 = attachMissionStream("m-delta-unseq", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(isMissionWarmLive("m-delta-unseq")).toBe(true));
    detach1();
    rel1();

    const sock = FakeSyncSocket.instances[0];
    const expectedParts: string[] = [];
    for (let i = 0; i < 300; i++) {
      const piece = `c${i};`;
      expectedParts.push(piece);
      sock.onmessage?.({
        data: JSON.stringify({
          type: "text_delta",
          mission_id: "m-delta-unseq",
          mode: "delta",
          delta: piece,
          // Intentionally NO "content" field — matches OrbCore #2895 incremental wire format
        }),
      });
    }
    const expectedFull = expectedParts.join("");

    await vi.waitFor(() => {
      const snap = peekReadyTranscript("m-delta-unseq");
      expect(snap?.items.some((i) => i.kind === "text" && i.text === expectedFull)).toBe(true);
    });
    const unseqSnap = peekReadyTranscript("m-delta-unseq")!;
    expect(unseqSnap.liveTail?.length).toBe(1);
    expect(unseqSnap.liveTail?.[0].data.mode).toBeUndefined();
    expect(unseqSnap.liveTail?.[0].data.content).toBe(expectedFull);
    // Rebuilding from stored stream + liveTail preserves every chunk from c0 through c299
    const rebuiltUnseq = buildTranscript([...unseqSnap.stream, ...(unseqSnap.liveTail ?? [])]);
    expect(rebuiltUnseq.some((i) => i.kind === "text" && i.text === expectedFull)).toBe(true);

    // 2. Sequenced 300 chunks -> must coalesce in stream (never overflowing 120-event SQLite tail!)
    const rel2 = retainTranscript("m-delta-seq");
    await loadTranscript("m-delta-seq");
    const detach2 = attachMissionStream("m-delta-seq", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(isMissionWarmLive("m-delta-seq")).toBe(true));
    detach2();
    rel2();

    for (let i = 0; i < 300; i++) {
      sock.onmessage?.({
        data: JSON.stringify({
          type: "text_delta",
          mission_id: "m-delta-seq",
          sequence: 2 + i,
          mode: "delta",
          delta: expectedParts[i],
        }),
      });
    }

    await vi.waitFor(() => {
      const snap = peekReadyTranscript("m-delta-seq");
      expect(snap?.cursor).toBe(301);
      expect(snap?.items.some((i) => i.kind === "text" && i.text === expectedFull)).toBe(true);
    });
    const seqSnap = peekReadyTranscript("m-delta-seq")!;
    expect(seqSnap.stream).toHaveLength(2);
    expect(seqSnap.stream[1].data.mode).toBeUndefined();
    expect(seqSnap.stream[1].data.content).toBe(expectedFull);
  });

  it("handles real document.visibilityState = 'hidden' + visibilitychange by tearing down unfocused warm subs, flushing persistence, and resuming prefetch on visible", async () => {
    setConnection("http://vis-change.test", "jwt-vis");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    const fetchedIds: string[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        const match = /\/missions\/([^/]+)\/open/.exec(url);
        const mid = match?.[1] ?? "unknown";
        fetchedIds.push(mid);
        return makeOpenBundleResponse(mid, [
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
          {
            id: 2,
            mission_id: mid,
            sequence: 2,
            event_type: "assistant_message",
            event_id: `a-${mid}`,
            timestamp: "2026-12-17T10:00:01Z",
            content: `Answer ${mid}`,
            metadata: {},
          },
        ]);
      }),
    );

    const rel = retainTranscript("m-vis");
    await loadTranscript("m-vis");
    const detach = attachMissionStream("m-vis", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(isMissionWarmLive("m-vis")).toBe(true));
    detach();
    rel();

    const sock = FakeSyncSocket.instances[0];
    expect(sock.sent).toContainEqual(expect.objectContaining({ op: "subscribe", mission_id: "m-vis" }));

    // Transition document to real hidden state + fire visibilitychange
    Object.defineProperty(document, "hidden", { configurable: true, get: () => true });
    Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" });
    document.dispatchEvent(new Event("visibilitychange"));

    // 1. Unfocused warm subscription is torn down while hidden
    expect(sock.sent).toContainEqual(expect.objectContaining({ op: "unsubscribe", mission_id: "m-vis" }));
    expect(isMissionWarmLive("m-vis")).toBe(false);

    // 2. Pending persistence was flushed on visibilitychange -> hidden
    const persisted = await loadPersistedTranscriptTail<ReturnType<typeof peekReadyTranscript>>(
      historyScope(),
      "m-vis",
      200,
    );
    expect(persisted?.snapshot?.cursor).toBe(2);

    // 3. Prefetch queued while hidden pauses until visibilityState returns to visible
    prefetchTranscript("m-vis-pf");
    await new Promise((r) => setTimeout(r, 20));
    expect(fetchedIds).not.toContain("m-vis-pf");

    // Return to visible + fire visibilitychange -> re-subscribes m-vis AND resumes m-vis-pf prefetch
    Object.defineProperty(document, "hidden", { configurable: true, get: () => false });
    Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" });
    document.dispatchEvent(new Event("visibilitychange"));

    await vi.waitFor(() => expect(fetchedIds).toContain("m-vis-pf"));
    await vi.waitFor(() => expect(isMissionWarmLive("m-vis")).toBe(true));
  });
});
