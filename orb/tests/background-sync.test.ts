import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { clearConnection, setConnection } from "../src/api";
import { remoteGoalPhase } from "../src/remoteGoal";
import {
  createBackgroundSyncMonitorState,
  evaluateBackgroundSync,
  getBackgroundSyncVerdict,
  normalizeBackgroundSyncMode,
  resetBackgroundSyncMonitorForTest,
  selectWarmMissionIds,
  setBackgroundSyncMode,
  stepBackgroundSyncMonitor,
  type BackgroundSyncEvent,
  type BackgroundSyncMode,
} from "../src/backgroundSync";
import {
  btwSession,
  noteBtwPresentationHint,
  peekWarmBtwState,
  reconcileBtwServerHistory,
  resetWarmBtwForTest,
  watchBtw,
} from "../src/btwAgent";
import { sideQuestionKey } from "../src/sideQuestionStorage";
import {
  applyLiveEventsToTranscriptCache,
  applyWarmMissionPatch,
  attachMissionStream,
  clearWarmMissionSettingsPatch,
  forgetPrefetchPauses,
  isMissionDirtyWhileUnfocused,
  isMissionWarmLive,
  loadTranscript,
  noteLiveMissionIds,
  noteMissionPresentationHint,
  livePresentationActivity,
  recordPresentationActivity,
  peekReadyTranscript,
  peekWarmMissionPatch,
  peekWarmMissionStatus,
  prefetchTranscript,
  putTranscript,
  retainTranscript,
} from "../src/missionCache";
import { cacheReset } from "../src/pageCache";
import { setMultiplexSyncEnabledForTest } from "../src/stream";

type PolicyFixture = {
  normalization: Array<{ input: unknown; expected: BackgroundSyncMode }>;
  stateTransitions: Array<{
    name: string;
    mode: BackgroundSyncMode;
    events: BackgroundSyncEvent[];
    expected: { active: boolean; reason: string };
  }>;
  warmSelection: Array<{
    name: string;
    backgroundActive: boolean;
    maxWarm: number;
    focusedIds: string[];
    liveIds?: string[];
    recentIds: string[];
    btwByParent?: Record<string, string>;
    openBtwParentIds?: string[];
    expectedMissionIds: string[];
  }>;
};

const fixturePath = resolve(__dirname, "../../shared/orb-spec/fixtures/background-sync-policy.json");
const policyFixture = JSON.parse(readFileSync(fixturePath, "utf8")) as PolicyFixture;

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

beforeEach(() => {
  localStorage.clear();
  cacheReset();
  forgetPrefetchPauses();
  resetWarmBtwForTest();
  setBackgroundSyncMode("auto");
  resetBackgroundSyncMonitorForTest();
  FakeSyncSocket.instances = [];
});

afterEach(() => {
  forgetPrefetchPauses();
  resetWarmBtwForTest();
  setMultiplexSyncEnabledForTest(false);
  clearConnection();
  setBackgroundSyncMode("auto");
  resetBackgroundSyncMonitorForTest();
  vi.unstubAllGlobals();
});

describe("shared background-sync-policy.json conformance", () => {
  it("normalizes modes identically to shared fixture", () => {
    for (const c of policyFixture.normalization) {
      expect(normalizeBackgroundSyncMode(c.input)).toBe(c.expected);
    }
  });

  for (const tc of policyFixture.stateTransitions) {
    it(`state transition: ${tc.name}`, () => {
      let state = createBackgroundSyncMonitorState(tc.mode);
      for (const ev of tc.events) {
        state = stepBackgroundSyncMonitor(state, ev);
      }
      const verdict = evaluateBackgroundSync(state);
      expect({ active: verdict.active, reason: verdict.reason }).toEqual(tc.expected);
    });
  }

  for (const wc of policyFixture.warmSelection) {
    it(`warm selection: ${wc.name}`, () => {
      expect(
        selectWarmMissionIds({
          backgroundActive: wc.backgroundActive,
          maxWarm: wc.maxWarm,
          focusedIds: wc.focusedIds,
          liveIds: wc.liveIds,
          recentIds: wc.recentIds,
          btwByParent: wc.btwByParent,
          openBtwParentIds: wc.openBtwParentIds,
        }),
      ).toEqual(wc.expectedMissionIds);
    });
  }
});

describe("warm background sync & off-mode quickness", () => {
  it.each([
    ["awaiting_wakeup", "remote_goal_blocked", "blocked"],
    ["remote_goal_blocked", "awaiting_wakeup", "active"],
  ])("replaces %s with %s while unfocused", async (before, reason, phase) => {
    setConnection("http://warm-goal.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket);
    const id = "warm-goal";
    putTranscript(id, { items: [], stream: [{type:"user_message",sequence:1,data:{content:"Goal"}}], cursor: 1 });
    const detach = attachMissionStream(id, {
      onEvent: vi.fn(), onBatch: vi.fn(), onReady: vi.fn(), onDisconnected: vi.fn(), onLagged: vi.fn(),
    }, { initialSinceSeq: 1 });
    await vi.waitFor(() => expect(isMissionWarmLive(id)).toBe(true));
    const socket = FakeSyncSocket.instances[0];
    const send = (reason?: string) => socket.onmessage?.({ data: JSON.stringify({
      type: "mission_status_changed", mission_id: id, status: "awaiting_user", reason,
    }) });
    send(before);
    noteLiveMissionIds([id]);
    detach();
    expect(isMissionWarmLive(id)).toBe(true);
    send(reason);
    const stale = { id, status: "awaiting_user", title: null, history: [], created_at: "", updated_at: "",
      terminal_reason: before, execution: { terminal_reason: before, generation: 1 } };
    expect(peekWarmMissionStatus(id)?.reason).toBe(reason);
    expect(peekWarmMissionPatch(id)?.terminal_reason).toBe(reason);
    const warm = applyWarmMissionPatch(stale)!;
    expect(warm.terminal_reason).toBe(reason);
    expect(remoteGoalPhase(warm.status, warm.terminal_reason)).toBe(phase);
    send();
    expect(applyWarmMissionPatch(stale)).toMatchObject({ terminal_reason: null, execution: { terminal_reason: null, generation: 1 } });
    socket.close();
    expect(peekWarmMissionStatus(id)).toBeUndefined();
  });

  it("keeps unfocused missions WarmLive in Auto mode and sheds them automatically on high RTT", async () => {
    setConnection("http://warm.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let eventHttpFetches = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("/events?")) {
          eventHttpFetches++;
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: "m-warm",
                sequence: 10,
                event_type: "user_message",
                event_id: "u-1",
                timestamp: "2026-11-04T00:00:00Z",
                content: "First question",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "10",
                "X-Page-Max-Sequence": "10",
                "X-Max-Sequence": "10",
              },
            },
          );
        }
        return Response.json({});
      }),
    );

    const releaseMount1 = retainTranscript("m-warm");
    await loadTranscript("m-warm");
    const detachView1 = attachMissionStream("m-warm", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() => expect(isMissionWarmLive("m-warm")).toBe(true));
    const fetchesAfterInitialOpen = eventHttpFetches;
    expect(fetchesAfterInitialOpen).toBeGreaterThan(0);

    // Unmount view (user switches to another mission): subscription stays alive in Auto mode!
    detachView1();
    releaseMount1();
    expect(sock.sent.some((m) => m.op === "unsubscribe" && m.mission_id === "m-warm")).toBe(false);
    expect(isMissionWarmLive("m-warm")).toBe(true);

    // Emit a live assistant reply while the mission is unfocused.
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: "m-warm",
        id: "a-11",
        sequence: 11,
        content: "Instant background reply!",
        success: true,
      }),
    });

    // Reopen mission: already up-to-date in memory with zero additional HTTP event fetches!
    const snapOnReopen = peekReadyTranscript("m-warm");
    expect(snapOnReopen?.cursor).toBe(11);
    expect(snapOnReopen?.items.some((i) => i.kind === "text" && i.text.includes("Instant background reply!"))).toBe(
      true,
    );
    expect(eventHttpFetches).toBe(fetchesAfterInitialOpen);

    // A window blur keeps folding incoming WS frames losslessly in-memory so
    // refocusing requires 0 network round-trips and 0 replayed frames.
    document.documentElement.dataset.windowFocused = "false";
    try {
      for (const [type, sequence, content] of [
        ["text_delta", 12, "Checking"],
        ["assistant_message", 13, "Final answer while blurred"],
      ]) {
        sock.onmessage?.({ data: JSON.stringify({ type, mission_id: "m-warm", sequence, content }) });
      }
      const preview = peekReadyTranscript("m-warm");
      expect(preview?.cursor).toBe(13);
      expect(isMissionWarmLive("m-warm")).toBe(true);
      expect(isMissionDirtyWhileUnfocused("m-warm")).toBe(false);
      expect(preview?.items.some(i => i.kind === "text" && i.text === "Final answer while blurred")).toBe(true);
    } finally {
      delete document.documentElement.dataset.windowFocused;
    }

    // Simulate 2 consecutive slow pongs (>750ms): Auto pauses and immediately unsubscribes unfocused mission!
    const now = Date.now();
    sock.onmessage?.({ data: JSON.stringify({ type: "pong", ts: now - 900 }) });
    sock.onmessage?.({ data: JSON.stringify({ type: "pong", ts: now - 950 }) });
    expect(sock.sent).toContainEqual({ op: "unsubscribe", mission_id: "m-warm" });
    expect(isMissionWarmLive("m-warm")).toBe(false);
  });

  it("retains live events in cache and avoids redundant /btw HTTP crawls in Off mode", async () => {
    setConnection("http://off-mode.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    setBackgroundSyncMode("off");
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let btwTagQueries = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("tag=btw-parent")) {
          btwTagQueries++;
          return Response.json([]);
        }
        if (url.includes("/events?")) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: "m-off",
                sequence: 5,
                event_type: "user_message",
                event_id: "u-5",
                timestamp: "2026-11-04T00:00:00Z",
                content: "Initial prompt",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "5",
                "X-Page-Max-Sequence": "5",
                "X-Max-Sequence": "5",
              },
            },
          );
        }
        return Response.json({ id: "m-off", tags: [] });
      }),
    );

    const release = retainTranscript("m-off");
    await loadTranscript("m-off");
    const detach = attachMissionStream("m-off", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() => expect(isMissionWarmLive("m-off")).toBe(true));

    // Live reply arrives while open in Off mode — must stay in peekReadyTranscript!
    applyLiveEventsToTranscriptCache("m-off", [
      {
        type: "assistant_message",
        eventId: "a-live",
        data: { id: "a-live", content: "Watched while open", success: true, at: "2026-11-04T00:00:02Z" },
      },
    ]);

    // First /btw reconcile checks server once.
    await reconcileBtwServerHistory("m-off", []);
    expect(btwTagQueries).toBe(1);

    // User switches away in Off mode: immediately unsubscribes on WS, keeps live reply & clean flag!
    detach();
    release();
    expect(sock.sent).toContainEqual({ op: "unsubscribe", mission_id: "m-off" });
    expect(isMissionDirtyWhileUnfocused("m-off")).toBe(false);
    expect(peekReadyTranscript("m-off")?.items.some((i) => i.kind === "text" && i.text.includes("Watched while open"))).toBe(
      true,
    );

    // Returning in Off mode while clean skips /btw HTTP crawl completely!
    await reconcileBtwServerHistory("m-off", []);
    expect(btwTagQueries).toBe(1);

    // When a presentation hint marks /btw dirty (e.g. another device started a /btw), next open reconciles!
    noteBtwPresentationHint("m-off", "btw-child-1");
    noteMissionPresentationHint("m-off", "assistant_message");
    expect(isMissionDirtyWhileUnfocused("m-off")).toBe(true);
    await reconcileBtwServerHistory("m-off", []);
    expect(btwTagQueries).toBe(2);
  });

  it("reduces live /btw events in memory, clears stale localStorage active on completion, and skips tool pages on cold /btw crawl", async () => {
    setConnection("http://unified.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    const parentId = "9409f9a9-d3eb-416a-b5a8-978508bed734";
    const childId = "btw-child-9409";
    const fetchedUrls: string[] = [];

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        fetchedUrls.push(url);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("tag=btw-parent")) {
          return Response.json([
            {
              id: childId,
              status: "active",
              backend: "opencode",
              model_override: "builtin/smart",
              tags: [`btw-parent:${parentId}`],
              created_at: "2026-11-06T05:00:00Z",
              updated_at: "2026-11-06T05:00:01Z",
            },
          ]);
        }
        if (url.includes(`/missions/${childId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: childId,
                sequence: 4,
                event_type: "user_message",
                event_id: "u-btw-1",
                timestamp: "2026-11-06T05:00:01Z",
                content:
                  "You are the independent /btw agent sharing the main agent's working folder.\n\nCurrent request:\npropose a clean plan to update files\n",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "4",
                "X-Page-Max-Sequence": "4",
                "X-Max-Sequence": "4",
              },
            },
          );
        }
        if (url.includes(`/missions/${parentId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: parentId,
                sequence: 10,
                event_type: "user_message",
                event_id: "u-main-1",
                timestamp: "2026-11-06T04:55:00Z",
                content: "Main goal prompt",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "10",
                "X-Page-Max-Sequence": "10",
                "X-Max-Sequence": "10",
              },
            },
          );
        }
        return Response.json({ id: parentId, tags: [] });
      }),
    );

    const releaseParent = retainTranscript(parentId);
    await loadTranscript(parentId);
    const detachParent = attachMissionStream(parentId, {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];

    // Initial cold /btw reconciliation uses include_history=false on fork lookup and types=... on /events:
    const initialBtw = await reconcileBtwServerHistory(parentId, []);
    expect(initialBtw.activeSession?.active).toBe(true);
    expect(btwSession(parentId)?.active).toBe(true);
    expect(fetchedUrls.some((u) => u.includes(`/missions/${parentId}?include_history=false`))).toBe(true);
    expect(
      fetchedUrls.some(
        (u) =>
          u.includes(`/missions/${childId}/events?`) &&
          u.includes("types=user_message%2Cassistant_message%2Cassistant_message_canonical%2Ctext_delta"),
      ),
    ).toBe(true);

    // Wait for the unified WarmMissionSub on childId to subscribe & catch up over /api/control/sync:
    await vi.waitFor(() =>
      expect(sock.sent).toContainEqual(
        expect.objectContaining({ op: "subscribe", mission_id: childId, since_seq: 4 }),
      ),
    );

    // User switches away from parentId while /btw childId is still running:
    detachParent();
    releaseParent();
    const urlCountBeforeUnfocusedCompletion = fetchedUrls.length;

    // Unfocused main mission receives streaming delta, settings update, and terminal status:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: parentId,
        sequence: 11,
        content: "Streaming main text...",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_settings_updated",
        mission_id: parentId,
        model_override: "openai/gpt-5.4",
        model_effort: "high",
        updated_at: "2026-11-06T05:02:00Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_status_changed",
        mission_id: parentId,
        status: "completed",
      }),
    });

    // Unfocused /btw child mission finishes on WS:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: childId,
        id: "a-btw-5",
        sequence: 5,
        content: "Here is the clean 5-step plan for ethlib.",
        success: true,
        at: "2026-11-06T05:01:30Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_status_changed",
        mission_id: childId,
        status: "completed",
      }),
    });

    await new Promise((r) => setTimeout(r, 30));

    // 1) Zero debounced HTTP /events or ?tag=btw-parent crawls occurred!
    expect(fetchedUrls.length).toBe(urlCountBeforeUnfocusedCompletion);

    // 2) Warm /btw state is clean, has the completed turn, and localStorage `btwSession(parent).active` is false!
    const warmAfter = peekWarmBtwState(parentId);
    expect(warmAfter?.clean).toBe(true);
    expect(warmAfter?.activeSession).toBeUndefined();
    expect(warmAfter?.history).toHaveLength(1);
    expect(warmAfter?.history[0]?.answer).toBe("Here is the clean 5-step plan for ethlib.");
    expect(btwSession(parentId)?.active).toBe(false);
    expect(btwSession(parentId)?.startedAt).toBeUndefined();

    // 3) Reopening /btw reconcile returns immediately from warm memory with zero HTTP requests:
    const reopenBtw = await reconcileBtwServerHistory(parentId, []);
    expect(reopenBtw.history[0]?.answer).toBe("Here is the clean 5-step plan for ethlib.");
    expect(fetchedUrls.length).toBe(urlCountBeforeUnfocusedCompletion);

    // 4) Unfocused main mission closed its streaming bubble and cached its settings + status patch:
    const mainSnap = peekReadyTranscript(parentId);
    const mainTextItem = mainSnap?.items.find((i) => i.kind === "text");
    expect(mainTextItem && mainTextItem.kind === "text" ? mainTextItem.live : undefined).toBe(false);
    expect(peekWarmMissionPatch(parentId)).toMatchObject({
      status: "completed",
      model_override: "openai/gpt-5.4",
      model_effort: "high",
    });
  });

  it("does not end a turn that live events started while an older read was in flight", async () => {
    setConnection("http://unified.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);
    const parent = "live-turn-parent", child = "live-turn-child", at = "2026-01-01T00:00:00Z";
    const mission = { id: child, status: "active", backend: "pi", tags: [`btw-parent:${parent}`], title: null, history: [], created_at: at, updated_at: at };
    let held: Promise<void> | undefined, waiting = false, listHeld: Promise<void> | undefined, lists = 0;
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("/queue?")) return Response.json([]);
      if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
      if (url.includes("tag=btw-parent")) {
        const body = [{ ...mission }];
        lists++;
        await listHeld;
        return Response.json(body);
      }
      if (url.includes("/events?")) {
        if (held && url.includes(child)) { waiting = true; await held; }
        return new Response(JSON.stringify([{ id: 4, mission_id: child, sequence: 4, event_type: "user_message", timestamp: at, content: "A", metadata: {} }]), { headers: {
          "Content-Type": "application/json", "X-Orb-Events-Protocol": "1", "X-Has-More": "false",
          "X-Next-Cursor": "4", "X-Page-Max-Sequence": "4", "X-Max-Sequence": "4" } });
      }
      return Response.json({ id: parent, tags: [] });
    }));
    const release = retainTranscript(parent);
    await loadTranscript(parent);
    const detach = attachMissionStream(parent, { onEvent: () => {}, onBatch: () => {}, onLagged: () => {}, onReady: () => {}, onDisconnected: () => {} });
    try {
      await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
      const sock = FakeSyncSocket.instances[0];
      await reconcileBtwServerHistory(parent, []);
      await vi.waitFor(() => expect(sock.sent).toContainEqual(expect.objectContaining({ op: "subscribe", mission_id: child })));
      await new Promise(r => setTimeout(r, 10));
      let finish!: () => void;
      held = new Promise<void>(resolve => { finish = resolve; });
      mission.status = "completed";
      const older = reconcileBtwServerHistory(parent, [], undefined, { force: true });
      await vi.waitFor(() => expect(waiting).toBe(true));
      const send = (data: object) => sock.onmessage?.({ data: JSON.stringify({ mission_id: child, ...data }) });
      send({ type: "assistant_message", id: "a", sequence: 5, content: "Answer A", success: true, at });
      send({ type: "user_message", id: "b", sequence: 6, content: "B", at: "2026-01-01T00:01:00Z" });
      send({ type: "mission_status_changed", status: "active" });
      await vi.waitFor(() => expect(btwSession(parent)).toMatchObject({ question: "B", active: true }));
      finish();
      expect((await older).authoritative).toBe(false);
      expect(btwSession(parent)).toMatchObject({ question: "B", active: true });

      // A later read must not join a list request sent before turn C.
      held = undefined;
      mission.status = "completed";
      let answer!: () => void;
      listHeld = new Promise<void>(resolve => { answer = resolve; });
      const sent = lists;
      const before = reconcileBtwServerHistory(parent, [], undefined, { force: true });
      await vi.waitFor(() => expect(lists).toBe(sent + 1));
      send({ type: "assistant_message", id: "b2", sequence: 7, content: "Answer B", success: true, at });
      send({ type: "user_message", id: "c", sequence: 8, content: "C", at: "2026-01-01T00:02:00Z" });
      await vi.waitFor(() => expect(btwSession(parent)).toMatchObject({ question: "C", active: true }));
      mission.status = "active";
      const after = reconcileBtwServerHistory(parent, [], undefined, { force: true });
      await new Promise(r => setTimeout(r, 10));
      answer();
      await Promise.all([before, after]);
      expect(lists).toBe(sent + 2);
      expect(btwSession(parent)?.active).toBe(true);

      // The read above left question A (all this server has). Core's own message after an approval
      // continues it; it is not a new question.
      send({ type: "assistant_message", id: "c2", sequence: 9, content: "Waiting for approval", success: true, at });
      send({ type: "user_message", id: "auto", sequence: 10, content: "The user approved full access. Continue.", source: "wakeup", at: "2026-01-01T00:03:00Z",
        metadata: { presentation: "automatic_reminder", origin: "time", delay_seconds: 0 } });
      send({ type: "assistant_message", id: "c3", sequence: 11, content: "Final answer", success: true, at });
      send({ type: "mission_status_changed", status: "completed" });
      await vi.waitFor(() => expect(JSON.stringify(peekWarmBtwState(parent))).toContain("Final answer"));
      expect(peekWarmBtwState(parent)?.history).toMatchObject([{ question: "A", answer: "Final answer" }]);
    } finally {
      detach();
      release();
    }
  });

  it.each([["live events", false], ["the watcher", false], ["live events", true], ["live events", "repaired"]] as const)(
    "does not call a partial /btw read complete because %s saw the turn finish (next question before the repair: %s)", async (via, early) => {
    setConnection("http://unified.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);
    const parent = "partial-live-parent", child = "partial-live-child", at = "2026-01-01T00:00:00Z";
    const mission = { id: child, status: "active", backend: "pi", tags: [`btw-parent:${parent}`], title: null, history: [], created_at: at, updated_at: at };
    const user = (sequence: number, content: string) =>
      ({ id: sequence, mission_id: child, sequence, event_type: "user_message", timestamp: at, content, metadata: {} });
    let held: Promise<void> | undefined, waiting = false, stored: object[] | undefined;
    const whole = "Step. ".repeat(60) + "Latest answer";
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("/queue?")) return Response.json([]);
      if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
      if (url.includes("tag=btw-parent")) return Response.json([mission]);
      if (held && url.includes(`/missions/${child}/events?`)) { waiting = true; await held; }
      const rows = stored ?? (mission.status === "active" ? [user(4, "First")]
        : [user(80, "Latest"), { ...user(81, "Latest answer"), event_type: "assistant_message" }]);
      if (url.includes(`/missions/${child}`) && !url.includes("/events?")) return Response.json(mission);
      if (url.includes("/events?")) return new Response(JSON.stringify(rows), { headers: {
        "Content-Type": "application/json", "X-Orb-Events-Protocol": "1", "X-Has-More": "false",
        "X-Next-Cursor": "4", "X-Page-Max-Sequence": "4", "X-Max-Sequence": "4" } });
      return Response.json({ id: parent, tags: [] });
    }));
    const release = retainTranscript(parent);
    await loadTranscript(parent);
    const detach = attachMissionStream(parent, { onEvent: () => {}, onBatch: () => {}, onLagged: () => {}, onReady: () => {}, onDisconnected: () => {} });
    const stream = await import("../src/stream");
    const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValue(
      { protocol: 1, mission, has_more: true, events: [user(80, "Latest")] } as never);
    try {
      await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
      const sock = FakeSyncSocket.instances[0];
      await reconcileBtwServerHistory(parent, []);
      await vi.waitFor(() => expect(sock.sent).toContainEqual(expect.objectContaining({ op: "subscribe", mission_id: child })));
      await new Promise(r => setTimeout(r, 10));
      expect(peekWarmBtwState(parent)?.clean).toBe(true);
      const pointer = { mission_id: child, max_seq: 80, unread_count: 0, preview: "", status: "active", updated_at: at };
      // A live answer that lands while the partial read is in flight is kept.
      open.mockImplementationOnce(async () => {
        sock.onmessage?.({ data: JSON.stringify({ type: "assistant_message", mission_id: child, id: "early", sequence: 5, content: "First answer", success: true, at }) });
        await new Promise(r => setTimeout(r, 30));
        return { protocol: 1, mission, has_more: true, events: [user(80, "Latest")] } as never;
      });
      const partialRead = await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer });
      expect(partialRead.authoritative).toBe(false);
      expect(partialRead.history).toMatchObject([{ question: "First", answer: "First answer" }]);
      if (via === "the watcher") {
        mission.status = "completed";
        const seen: string[] = [];
        await watchBtw(parent, new AbortController().signal, event => seen.push(event.type));
        expect(seen).toContain("done");
      } else {
        if (early === "repaired") sock.onmessage?.({ data: JSON.stringify({ type: "text_delta", mission_id: child, content: whole }) });
        sock.onmessage?.({ data: JSON.stringify({ type: "assistant_message", mission_id: child, id: "a", sequence: 81, content: "Latest answer", success: true, at }) });
        sock.onmessage?.({ data: JSON.stringify({ type: "mission_status_changed", mission_id: child, status: "completed" }) });
        await new Promise(r => setTimeout(r, 30));
      }
      expect(peekWarmBtwState(parent)?.clean).toBe(false);

      if (early === "repaired") {
        // Core stored only the end of the answer; the streamed whole must survive the full read.
        mission.status = "completed";
        stored = [user(80, "Latest"), { ...user(81, "Latest answer"), event_type: "assistant_message" }];
        const full = await reconcileBtwServerHistory(parent, [], undefined, { force: true });
        expect(full.authoritative).toBe(true);
        expect(full.history.at(-1)?.answer).toBe(whole);
        return;
      }

      // The full read that repairs it keeps what live events add while it loads.
      mission.status = "active";
      stored = [user(80, "Latest"), { ...user(81, "Latest answer"), event_type: "assistant_message" },
        user(82, "Middle"), { ...user(83, "Middle answer"), event_type: "assistant_message" }];
      let finish!: () => void;
      held = new Promise<void>(resolve => { finish = resolve; });
      const send = (data: object) => sock.onmessage?.({ data: JSON.stringify({ mission_id: child, ...data }) });
      // Unnumbered at first, so its guessed number (82) collides with a stored row.
      const next = () => {
        send({ type: "user_message", id: "next", content: "Next", at: "2026-01-01T00:03:00Z" });
        send({ type: "mission_status_changed", status: "active" });
      };
      if (early) {
        next();
        await vi.waitFor(() => expect(btwSession(parent)).toMatchObject({ question: "Next", active: true }));
      }
      const repair = reconcileBtwServerHistory(parent, [], undefined, { force: true });
      await vi.waitFor(() => expect(waiting).toBe(true));
      if (!early) next();
      await vi.waitFor(() => expect(btwSession(parent)).toMatchObject({ question: "Next", active: true }));
      finish();
      await repair;
      send({ type: "assistant_message", id: "next-a", sequence: 91, content: "Next answer", success: true, at });
      send({ type: "mission_status_changed", status: "completed" });
      await vi.waitFor(() => expect(peekWarmBtwState(parent)?.history.at(-1)).toMatchObject({ question: "Next", answer: "Next answer" }));
      expect(peekWarmBtwState(parent)?.history.at(-2)).toMatchObject({ question: "Middle", answer: "Middle answer" });
    } finally {
      open.mockRestore();
      detach();
      release();
    }
  });

  it("preserves repairedFinal answers on prior turns when a subsequent /btw turn streams live", async () => {
    setConnection("http://repaired.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    const parentId = "repaired-parent-01";
    const childId = "repaired-side-01";
    const closingLine = "Everything has been explained.";
    const fullTurn1Answer =
      "Detailed explanation covering root cause, reproduction steps, invariant proof, and rollout checklist across every client platform in full detail.\n\n" +
      "Additional verification details ensuring the delta exceeds the 200-char and 3x threshold required by repairedFinal.\n\n" +
      closingLine;

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("tag=btw-parent")) {
          return Response.json([
            {
              id: childId,
              status: "awaiting_user",
              created_at: "2026-11-06T11:00:00Z",
              updated_at: "2026-11-06T11:05:00Z",
              backend: "opencode",
              model_override: "builtin/smart",
              tags: [`btw-parent:${parentId}`],
              history: [],
              title: null,
            },
          ]);
        }
        if (url.includes(`/missions/${childId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: childId,
                sequence: 1,
                event_type: "user_message",
                event_id: "u1",
                content: "Explain the bug",
                timestamp: "2026-11-06T11:00:01Z",
                metadata: {},
              },
              {
                id: 2,
                mission_id: childId,
                sequence: 2,
                event_type: "text_delta",
                event_id: "server-delta-turn-1",
                content: fullTurn1Answer,
                timestamp: "2026-11-06T11:00:10Z",
                metadata: {},
              },
              {
                id: 3,
                mission_id: childId,
                sequence: 3,
                event_type: "assistant_message",
                event_id: "a1",
                content: closingLine,
                timestamp: "2026-11-06T11:00:11Z",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "3",
                "X-Page-Max-Sequence": "3",
                "X-Max-Sequence": "3",
              },
            },
          );
        }
        if (url.includes(`/missions/${parentId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: parentId,
                sequence: 1,
                event_type: "user_message",
                event_id: "u-main-1",
                content: "Parent turn",
                timestamp: "2026-11-06T10:55:00Z",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "1",
                "X-Page-Max-Sequence": "1",
                "X-Max-Sequence": "1",
              },
            },
          );
        }
        return Response.json({ id: parentId, tags: [] });
      }),
    );

    const releaseParent = retainTranscript(parentId);
    await loadTranscript(parentId);
    const detachParent = attachMissionStream(parentId, {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];

    const initial = await reconcileBtwServerHistory(parentId, []);
    expect(initial.history).toHaveLength(1);
    expect(initial.history[0]?.answer).toBe(fullTurn1Answer);

    await vi.waitFor(() =>
      expect(sock.sent).toContainEqual(
        expect.objectContaining({ op: "subscribe", mission_id: childId, since_seq: 3 }),
      ),
    );

    detachParent();
    releaseParent();

    // Now Turn 2 streams live on the same side mission (user_message -> text_delta -> assistant_message):
    sock.onmessage?.({
      data: JSON.stringify({
        type: "user_message",
        mission_id: childId,
        id: "u2",
        sequence: 4,
        content: "Any follow-up?",
        at: "2026-11-06T11:06:00Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_delta",
        mission_id: childId,
        sequence: 5,
        content: "Short follow-up answer.",
        at: "2026-11-06T11:06:02Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: childId,
        id: "a2",
        sequence: 6,
        content: "Short follow-up answer.",
        success: true,
        at: "2026-11-06T11:06:03Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_status_changed",
        mission_id: childId,
        status: "awaiting_user",
      }),
    });

    await new Promise((r) => setTimeout(r, 20));

    const warmAfterTurn2 = peekWarmBtwState(parentId);
    expect(warmAfterTurn2?.clean).toBe(true);
    expect(warmAfterTurn2?.history).toHaveLength(2);
    // Turn 1's repairedFinal answer MUST remain intact (never shrunk back to `closingLine`):
    expect(warmAfterTurn2?.history[0]?.answer).toBe(fullTurn1Answer);
    expect(warmAfterTurn2?.history[1]?.answer).toBe("Short follow-up answer.");
  });

  it("does not duplicate turns when watchBtw completes over HTTP before the warm stream delivers terminal events", async () => {
    setConnection("http://dedup.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);
    setBackgroundSyncMode("auto");
    const parentId = "m-parent-dedup";
    const childId = "m-btw-dedup";
    let childStatus = "active";

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("/api/control/missions?tag=")) {
          return Response.json([
            {
              id: childId,
              status: childStatus,
              backend: "opencode",
              model_override: "builtin/smart",
              tags: [`btw-parent:${parentId}`],
              created_at: "2026-11-06T12:00:00Z",
              updated_at: "2026-11-06T12:00:10Z",
              history: [],
              title: null,
            },
          ]);
        }
        if (url.includes(`/missions/${childId}/events?`)) {
          const rows =
            childStatus === "awaiting_user"
              ? [
                  {
                    id: 10,
                    mission_id: childId,
                    sequence: 10,
                    event_type: "user_message",
                    event_id: "u-dedup-1",
                    content: "Check status",
                    timestamp: "2026-11-06T12:00:01Z",
                    metadata: {},
                  },
                  {
                    id: 15,
                    mission_id: childId,
                    sequence: 15,
                    event_type: "assistant_message",
                    event_id: "a-dedup-1",
                    content: "Status is healthy.",
                    timestamp: "2026-11-06T12:00:05Z",
                    metadata: {},
                  },
                ]
              : [
                  {
                    id: 10,
                    mission_id: childId,
                    sequence: 10,
                    event_type: "user_message",
                    event_id: "u-dedup-1",
                    content: "Check status",
                    timestamp: "2026-11-06T12:00:01Z",
                    metadata: {},
                  },
                ];
          const maxSeq = String(rows.at(-1)?.sequence ?? 10);
          return new Response(JSON.stringify(rows), {
            status: 200,
            headers: {
              "Content-Type": "application/json",
              "X-Orb-Events-Protocol": "1",
              "X-Has-More": "false",
              "X-Next-Cursor": maxSeq,
              "X-Page-Max-Sequence": maxSeq,
              "X-Max-Sequence": maxSeq,
            },
          });
        }
        if (url.includes(`/missions/${childId}`)) {
          return Response.json({
            id: childId,
            status: childStatus,
            backend: "opencode",
            model_override: "builtin/smart",
            tags: [`btw-parent:${parentId}`],
            created_at: "2026-11-06T12:00:00Z",
            updated_at: "2026-11-06T12:00:10Z",
            history: [],
            title: null,
          });
        }
        if (url.includes(`/missions/${parentId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: parentId,
                sequence: 1,
                event_type: "user_message",
                event_id: "u-parent-1",
                content: "Main work",
                timestamp: "2026-11-06T11:59:00Z",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "1",
                "X-Page-Max-Sequence": "1",
                "X-Max-Sequence": "1",
              },
            },
          );
        }
        return Response.json({ id: parentId, tags: [] });
      }),
    );

    const releaseParent = retainTranscript(parentId);
    await loadTranscript(parentId);
    const detachParent = attachMissionStream(parentId, {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];

    // Seed warm entry while the side turn is still active:
    await reconcileBtwServerHistory(parentId, []);
    await vi.waitFor(() =>
      expect(sock.sent).toContainEqual(
        expect.objectContaining({ op: "subscribe", mission_id: childId }),
      ),
    );

    // Simulate watchBtw observing terminal HTTP state before the warm stream delivers it:
    childStatus = "awaiting_user";
    localStorage.setItem(
      "agent:" + sideQuestionKey(parentId),
      JSON.stringify({
        id: childId,
        question: "Check status",
        harness: "opencode",
        model: "builtin/smart",
        local: false,
        active: true,
        baseline: 0,
      }),
    );
    const watchEvents: Array<{ type: string; answer?: string }> = [];
    await watchBtw(parentId, new AbortController().signal, (ev) => watchEvents.push(ev));
    expect(watchEvents.at(-1)).toEqual({ type: "done", answer: "Status is healthy.", answeredAt: "2026-11-06T12:00:05Z" });
    expect(peekWarmBtwState(parentId)?.history).toHaveLength(1);
    expect(peekWarmBtwState(parentId)?.history[0]?.id).toBe(`btw:${childId}:10`);

    detachParent();
    releaseParent();

    // Now the warm WebSocket stream delivers the same turn's events & terminal status:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "user_message",
        mission_id: childId,
        id: "u-dedup-1",
        sequence: 10,
        content: "Check status",
        at: "2026-11-06T12:00:01Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: childId,
        id: "a-dedup-1",
        sequence: 15,
        content: "Status is healthy.",
        success: true,
        at: "2026-11-06T12:00:05Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_status_changed",
        mission_id: childId,
        status: "awaiting_user",
      }),
    });

    await new Promise((r) => setTimeout(r, 20));

    const finalWarm = peekWarmBtwState(parentId);
    expect(finalWarm?.clean).toBe(true);
    expect(finalWarm?.history).toHaveLength(1);
    expect(finalWarm?.history[0]).toMatchObject({
      id: `btw:${childId}:10`,
      question: "Check status",
      answer: "Status is healthy.",
    });
  });

  it("never overwrites newer mission settings or disconnected subscriptions when applying warm patches", async () => {
    setConnection("http://patch-fresh.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);
    setBackgroundSyncMode("auto");

    const mid = "m-patch-freshness";
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes(`/missions/${mid}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: mid,
                sequence: 1,
                event_type: "user_message",
                event_id: "u1",
                content: "Hello",
                timestamp: "2026-11-06T12:00:00Z",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "1",
                "X-Page-Max-Sequence": "1",
                "X-Max-Sequence": "1",
              },
            },
          );
        }
        return Response.json({ id: mid, tags: [] });
      }),
    );

    const release = retainTranscript(mid);
    await loadTranscript(mid);
    const detach = attachMissionStream(mid, {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() => expect(isMissionWarmLive(mid)).toBe(true));

    // Stream delivers a settings update at T1:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_settings_updated",
        mission_id: mid,
        sequence: 2,
        model_override: "openai/gpt-5.2",
        model_effort: "medium",
        updated_at: "2026-11-06T12:05:00Z",
      }),
    });

    const staleMission = {
      id: mid,
      status: "awaiting_user",
      title: null,
      history: [],
      backend: "opencode",
      model_override: "openai/gpt-5.0",
      model_effort: "low",
      created_at: "2026-11-06T12:00:00Z",
      updated_at: "2026-11-06T12:01:00Z",
    };
    // Older mission row IS upgraded to the T1 stream patch:
    expect(applyWarmMissionPatch(staleMission)?.model_override).toBe("openai/gpt-5.2");

    // Newer optimistic/HTTP mission row (T2 > T1) is NOT overwritten by the T1 stream patch:
    const newerMission = {
      ...staleMission,
      model_override: "anthropic/claude-opus-4-6",
      model_effort: "high",
      updated_at: "2026-11-06T12:06:00Z",
    };
    expect(applyWarmMissionPatch(newerMission)?.model_override).toBe("anthropic/claude-opus-4-6");
    expect(applyWarmMissionPatch(newerMission)?.model_effort).toBe("high");

    // In-flight settings guard (`preserveSettings: true`) also keeps existing settings:
    expect(
      applyWarmMissionPatch(staleMission, { preserveSettings: true })?.model_override,
    ).toBe("openai/gpt-5.0");

    // Disconnecting clears unhealthy warm patches so stale stream state never lingers:
    sock.onclose?.();
    expect(peekWarmMissionPatch(mid)).toBeUndefined();
    expect(applyWarmMissionPatch(staleMission)?.model_override).toBe("openai/gpt-5.0");

    clearWarmMissionSettingsPatch(mid);
    detach();
    release();
  });

  it("handles unsequenced live text_op + message frames and reconciles them cleanly with sequenced replay without duplicates", async () => {
    setConnection("http://textop-replay.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);
    setBackgroundSyncMode("auto");

    const parentId = "m-parent-textop";
    const childId = "m-btw-textop";
    const closingLine = "Done.";
    const fullTextOpAnswer =
      "Complete architectural diagnosis produced via text_op insert frames on /api/control/sync before the harness emitted its short closing summary.\n\n" +
      "Includes concrete verification steps exceeding the 200-char and 3x repairedFinal threshold.\n\n" +
      closingLine;

    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("/api/control/missions?tag=")) {
          return Response.json([
            {
              id: childId,
              status: "awaiting_user",
              backend: "opencode",
              model_override: "builtin/smart",
              tags: [`btw-parent:${parentId}`],
              created_at: "2026-11-06T12:10:00Z",
              updated_at: "2026-11-06T12:10:05Z",
              history: [],
              title: null,
            },
          ]);
        }
        if (url.includes(`/missions/${childId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: childId,
                sequence: 1,
                event_type: "user_message",
                event_id: "u-seed-1",
                content: "Seed question",
                timestamp: "2026-11-06T12:10:01Z",
                metadata: {},
              },
              {
                id: 2,
                mission_id: childId,
                sequence: 2,
                event_type: "assistant_message",
                event_id: "a-seed-1",
                content: "Seed answer.",
                timestamp: "2026-11-06T12:10:02Z",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "2",
                "X-Page-Max-Sequence": "2",
                "X-Max-Sequence": "2",
              },
            },
          );
        }
        if (url.includes(`/missions/${parentId}/events?`)) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: parentId,
                sequence: 1,
                event_type: "user_message",
                event_id: "u-main",
                content: "Main prompt",
                timestamp: "2026-11-06T12:09:00Z",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "1",
                "X-Page-Max-Sequence": "1",
                "X-Max-Sequence": "1",
              },
            },
          );
        }
        return Response.json({ id: parentId, tags: [] });
      }),
    );

    const releaseParent = retainTranscript(parentId);
    await loadTranscript(parentId);
    const detachParent = attachMissionStream(parentId, {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];

    await reconcileBtwServerHistory(parentId, []);
    await vi.waitFor(() =>
      expect(sock.sent).toContainEqual(
        expect.objectContaining({ op: "subscribe", mission_id: childId, since_seq: 2 }),
      ),
    );

    detachParent();
    releaseParent();

    // 1) Live broadcast delivers UNSEQUENCED `user_message`, `text_op` insert, and truncated `assistant_message`:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "user_message",
        mission_id: childId,
        id: "u-live-2",
        content: "Summarize findings",
        at: "2026-11-06T12:12:00Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_op",
        mission_id: childId,
        bubble_id: "text_delta_latest",
        ops: [{ type: "insert", pos: 0, text: fullTextOpAnswer }],
        at: "2026-11-06T12:12:03Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: childId,
        id: "a-live-2",
        content: closingLine,
        success: true,
        at: "2026-11-06T12:12:04Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_status_changed",
        mission_id: childId,
        status: "awaiting_user",
      }),
    });

    await new Promise((r) => setTimeout(r, 30));

    const afterLive = peekWarmBtwState(parentId);
    expect(afterLive?.clean).toBe(true);
    expect(afterLive?.history).toHaveLength(2);
    // `text_op` recovery text repaired the short closing line in memory!
    expect(afterLive?.history[1]?.answer).toBe(fullTextOpAnswer);

    // 2) Now simulate replay delivering the DURABLE SEQUENCED copies (e.g. after a reconnect from `since_seq: 2`):
    sock.onmessage?.({
      data: JSON.stringify({
        type: "user_message",
        mission_id: childId,
        id: "u-live-2",
        sequence: 20,
        content: "Summarize findings",
        at: "2026-11-06T12:12:00Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "text_op",
        mission_id: childId,
        sequence: 21,
        bubble_id: "text_delta_latest",
        ops: [{ type: "insert", pos: 0, text: fullTextOpAnswer }],
        at: "2026-11-06T12:12:03Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: childId,
        id: "a-live-2",
        sequence: 22,
        content: closingLine,
        success: true,
        at: "2026-11-06T12:12:04Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "sync_caught_up",
        mission_id: childId,
        replayed: 3,
        cursor: 22,
      }),
    });

    await new Promise((r) => setTimeout(r, 30));

    const afterReplay = peekWarmBtwState(parentId);
    expect(afterReplay?.clean).toBe(true);
    // Reconciled in place to durable sequence 20 with ZERO duplicate rows and repairedFinal preserved:
    expect(afterReplay?.history).toHaveLength(2);
    expect(afterReplay?.history[1]).toMatchObject({
      id: `btw:${childId}:20`,
      question: "Summarize findings",
      answer: fullTextOpAnswer,
    });
  });

  it("subscribes unfocused live missions over /api/control/sync and keeps them WarmLive through completion", async () => {
    setConnection("http://live-warm.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let eventFetchesForLive = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("/missions/m-focused/events?")) {
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: "m-focused",
                sequence: 1,
                event_type: "user_message",
                event_id: "u-foc",
                timestamp: "2026-11-07T00:00:00Z",
                content: "Focused prompt",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "1",
                "X-Page-Max-Sequence": "1",
                "X-Max-Sequence": "1",
              },
            },
          );
        }
        if (url.includes("/missions/m-unfocused-live/events?")) {
          eventFetchesForLive++;
          return new Response(
            JSON.stringify([
              {
                id: 1,
                mission_id: "m-unfocused-live",
                sequence: 20,
                event_type: "user_message",
                event_id: "u-live",
                timestamp: "2026-11-07T00:01:00Z",
                content: "Run turbo benchmark",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "20",
                "X-Page-Max-Sequence": "20",
                "X-Max-Sequence": "20",
              },
            },
          );
        }
        return Response.json({});
      }),
    );

    // User opens m-focused (establishing the multiplex sync WS), while m-unfocused-live runs in the background:
    const releaseFocused = retainTranscript("m-focused");
    await loadTranscript("m-focused");
    const detachFocused = attachMissionStream("m-focused", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() => expect(isMissionWarmLive("m-focused")).toBe(true));

    // Mission list poll discovers m-unfocused-live and prefetches it without user ever opening it:
    noteLiveMissionIds(["m-unfocused-live"]);
    prefetchTranscript("m-unfocused-live");

    await vi.waitFor(() => expect(isMissionWarmLive("m-unfocused-live")).toBe(true));
    expect(sock.sent).toContainEqual(
      expect.objectContaining({ op: "subscribe", mission_id: "m-unfocused-live", delta_mode: "incremental" }),
    );
    const initialFetches = eventFetchesForLive;
    expect(initialFetches).toBeGreaterThan(0);

    // Unfocused live mission streams its final reply and completes while user is still on m-focused:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: "m-unfocused-live",
        id: "a-21",
        sequence: 21,
        content: "Replaced PR #32 with passing turbo benchmark.",
        success: true,
        at: "2026-11-07T00:05:00Z",
      }),
    });
    sock.onmessage?.({
      data: JSON.stringify({
        type: "mission_status_changed",
        mission_id: "m-unfocused-live",
        status: "completed",
      }),
    });

    // Next mission list poll no longer lists m-unfocused-live as live, but it stays in warm recents!
    noteLiveMissionIds([]);
    expect(sock.sent.some((m) => m.op === "unsubscribe" && m.mission_id === "m-unfocused-live")).toBe(false);
    expect(isMissionWarmLive("m-unfocused-live")).toBe(true);

    // User finally opens m-unfocused-live: instant up-to-date conversation with 0 extra HTTP fetches!
    const snap = peekReadyTranscript("m-unfocused-live");
    expect(snap?.cursor).toBe(21);
    expect(snap?.items.some((i) => i.kind === "text" && i.text.includes("Replaced PR #32"))).toBe(true);
    expect(eventFetchesForLive).toBe(initialFetches);

    detachFocused();
    releaseFocused();
  });

  it("isolates per-mission stream_lagged from pausing global Background Sync", async () => {
    setConnection("http://lag-isolation.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    let mLagCursor = 100;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/queue?")) return Response.json([]);
        if (url.includes("/snapshot?")) return new Response("none", { status: 404 });
        if (url.includes("/missions/m-lagged/events?")) {
          const seq = mLagCursor;
          return new Response(
            JSON.stringify([
              {
                id: seq,
                mission_id: "m-lagged",
                sequence: seq,
                event_type: "assistant_message",
                event_id: `a-${seq}`,
                timestamp: "2026-11-07T00:00:00Z",
                content: `Reply at ${seq}`,
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": String(seq),
                "X-Page-Max-Sequence": String(seq),
                "X-Max-Sequence": String(seq),
              },
            },
          );
        }
        if (url.includes("/missions/m-healthy/events?")) {
          return new Response(
            JSON.stringify([
              {
                id: 5,
                mission_id: "m-healthy",
                sequence: 5,
                event_type: "user_message",
                event_id: "u-5",
                timestamp: "2026-11-07T00:00:00Z",
                content: "Healthy warm mission",
                metadata: {},
              },
            ]),
            {
              status: 200,
              headers: {
                "Content-Type": "application/json",
                "X-Orb-Events-Protocol": "1",
                "X-Has-More": "false",
                "X-Next-Cursor": "5",
                "X-Page-Max-Sequence": "5",
                "X-Max-Sequence": "5",
              },
            },
          );
        }
        return Response.json({});
      }),
    );

    const relHealthy = retainTranscript("m-healthy");
    await loadTranscript("m-healthy");
    relHealthy();

    const relLagged = retainTranscript("m-lagged");
    await loadTranscript("m-lagged");
    const detachLagged = attachMissionStream("m-lagged", {
      onEvent: () => {},
      onBatch: () => {},
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    await vi.waitFor(() => expect(isMissionWarmLive("m-healthy")).toBe(true));
    await vi.waitFor(() => expect(isMissionWarmLive("m-lagged")).toBe(true));

    detachLagged();
    relLagged();

    // Per-mission replay-window overflow (`mission_id: "m-lagged"`) catches up m-lagged WITHOUT pausing global Auto mode!
    mLagCursor = 800;
    sock.onmessage?.({
      data: JSON.stringify({
        type: "stream_lagged",
        mission_id: "m-lagged",
        reason: "replay_window_exceeded",
      }),
    });

    expect(getBackgroundSyncVerdict()).toMatchObject({ active: true, reason: "healthy" });
    expect(isMissionWarmLive("m-healthy")).toBe(true);
    expect(sock.sent.some((m) => m.op === "unsubscribe" && m.mission_id === "m-healthy")).toBe(false);
    await vi.waitFor(() => expect(peekReadyTranscript("m-lagged")?.cursor).toBe(800));
    await vi.waitFor(() => expect(isMissionWarmLive("m-lagged")).toBe(true));

    // Socket-wide backpressure (`stream_lagged` WITHOUT `mission_id`) DOES pause global Auto mode and shed unfocused subs:
    sock.onmessage?.({
      data: JSON.stringify({
        type: "stream_lagged",
      }),
    });
    expect(getBackgroundSyncVerdict()).toMatchObject({ active: false, reason: "lagged" });
    expect(sock.sent).toContainEqual({ op: "unsubscribe", mission_id: "m-healthy" });
  });

  it("shares a single multiplexed stream subscription across multiple attachMissionStream views (MissionView + Inbox Peek / SideQuestionPanel)", async () => {
    setConnection("http://warm.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    const view1Events: string[] = [];
    const view2Events: string[] = [];
    const detach1 = attachMissionStream("m-shared-peek", {
      onEvent: (ev) => view1Events.push(ev.type),
      onBatch: (evs) => view1Events.push(...evs.map((e) => e.type)),
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });
    const detach2 = attachMissionStream("m-shared-peek", {
      onEvent: (ev) => view2Events.push(ev.type),
      onBatch: (evs) => view2Events.push(...evs.map((e) => e.type)),
      onLagged: () => {},
      onReady: () => {},
      onDisconnected: () => {},
    });

    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    const sock = FakeSyncSocket.instances[0];
    const subscribes = sock.sent.filter(
      (op) => op.op === "subscribe" && op.mission_id === "m-shared-peek",
    );
    expect(subscribes).toHaveLength(1);

    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: "m-shared-peek",
        id: "a-1",
        sequence: 5,
        content: "Live reply",
        success: true,
      }),
    });
    await vi.waitFor(() => expect(view1Events).toContain("assistant_message"));
    expect(view2Events).toContain("assistant_message");

    detach1();
    detach2();
  });

  it("updates quiet live work without replacing the transcript or persisting a preview", () => {
    const id = "m-worker-progress";
    putTranscript(id, { items: [], stream: [], fromLog: true, rawIntervals: [[1, 9]], cursor: 9 });
    const release = retainTranscript(id);
    const snapshot = peekReadyTranscript(id);
    try {
      recordPresentationActivity(id, "Background agent active", true);
      recordPresentationActivity(id, "Older preview");
      expect(livePresentationActivity(id)).toBe("Background agent active");
      expect(peekReadyTranscript(id)).toBe(snapshot);
      putTranscript(id, { items: [], stream: [], fromLog: true, rawIntervals: [[1, 10]], cursor: 10 });
      expect(livePresentationActivity(id)).toBe("");
      recordPresentationActivity(id, "Background job using CPU", true);
      noteMissionPresentationHint(id, "mission_status_changed");
      expect(livePresentationActivity(id)).toBe("");
    } finally { release(); }
    expect(livePresentationActivity(id)).toBe("");
  });

  it("marks unfocused missions dirty on mission_activity hints, live warm-sub eviction, and pageCache snapshot eviction", async () => {
    setConnection("http://warm.test", "jwt-tok");
    setMultiplexSyncEnabledForTest(true);
    vi.stubGlobal("WebSocket", FakeSyncSocket as unknown as typeof WebSocket);

    // 1. Unsubscribed mission receiving mission_activity presentation hints becomes dirty.
    putTranscript("m-activity", {
      items: [{ kind: "user", key: "u1", text: "hi" }],
      stream: [],
      fromLog: true,
      cursor: 1,
    });
    expect(isMissionDirtyWhileUnfocused("m-activity")).toBe(false);
    noteMissionPresentationHint("m-activity", "mission_activity");
    expect(isMissionDirtyWhileUnfocused("m-activity")).toBe(true);

    // 2. Live mission whose warm subscription is torn down (e.g. background mode paused / hidden) becomes dirty.
    setBackgroundSyncMode("on");
    putTranscript("m-live-recover", {
      items: [{ kind: "user", key: "u2", text: "[Automatic recovery] Resume your work" }],
      stream: [{type:"user_message",sequence:82,data:{content:"Resume"}}],
      fromLog: true,
      cursor: 82,
    });
    noteLiveMissionIds(["m-live-recover"]);
    await vi.waitFor(() => expect(FakeSyncSocket.instances).toHaveLength(1));
    await vi.waitFor(() => expect(isMissionWarmLive("m-live-recover")).toBe(true));

    setBackgroundSyncMode("off");
    expect(isMissionDirtyWhileUnfocused("m-live-recover")).toBe(true);

    // 3. Warm subscription whose in-memory transcript snapshot was evicted marks dirty if events arrive.
    setBackgroundSyncMode("on");
    putTranscript("m-evicted-tx", {
      items: [{ kind: "user", key: "u3", text: "run report" }],
      stream: [{type:"user_message",sequence:10,data:{content:"run report"}}],
      fromLog: true,
      cursor: 10,
    });
    noteLiveMissionIds(["m-evicted-tx"]);
    await vi.waitFor(() => expect(isMissionWarmLive("m-evicted-tx")).toBe(true));

    cacheReset();
    const sock = FakeSyncSocket.instances[0];
    sock.onmessage?.({
      data: JSON.stringify({
        type: "assistant_message",
        mission_id: "m-evicted-tx",
        id: "a-134",
        sequence: 134,
        content: "Final report",
        success: true,
      }),
    });
    expect(isMissionWarmLive("m-evicted-tx")).toBe(false);
    expect(isMissionDirtyWhileUnfocused("m-evicted-tx")).toBe(true);
  });
});
