import { beforeAll, afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, waitFor } from "@solidjs/testing-library";
import type { Mission } from "../src/api";
import { NativeMissionView } from "../src/mission/MissionView";
import { putTranscript } from "../src/missionCache";
import { joinCachedThoughts, markThoughtPieces } from "../src/thoughtPieces";
import { storedToStream, type StoredEvent, type StreamEvent } from "../src/stream";
import { buildTranscript, applyStreamEvents, rehydrateTranscript } from "../src/transcriptModel";
import { join } from "../src/transcriptLattice";

// The view loads this dialog lazily: finish loading it before the test environment goes away.
beforeAll(async () => { await import("../src/ChangeMachine"); });

const streamMock = vi.hoisted(() => ({
  onEvent: undefined as undefined | ((ev: any) => void),
}));
const cacheMock = vi.hoisted(() => ({ refreshTranscript: vi.fn(), abandon: vi.fn() }));
const apiMock = vi.hoisted(() => ({ getMission: vi.fn() }));

vi.mock("../src/api", async () => ({
  ...await vi.importActual<typeof import("../src/api")>("../src/api"),
  getMission: apiMock.getMission,
  listQueuedMessages: vi.fn(async () => []),
}));
vi.mock("../src/missionCache", async () => ({
  ...await vi.importActual<typeof import("../src/missionCache")>("../src/missionCache"),
  isMissionWarmLive: vi.fn(() => false),
  isTranscriptBehindMission: vi.fn(() => false),
  attachMissionStream: (_id: string, handlers: { onEvent: (ev: any) => void }) => {
    streamMock.onEvent = handlers.onEvent;
    return () => {};
  },
  refreshTranscript: (...args: unknown[]) => cacheMock.refreshTranscript(...args),
  abandonTranscriptRead: (...args: unknown[]) => cacheMock.abandon(...args),
}));

const stored = (sequence: number, event_type: string, content: string, metadata: Record<string, unknown> = {}, extra: Partial<StoredEvent> = {}): StreamEvent =>
  storedToStream({ id: sequence, mission_id: "m", sequence, event_type, timestamp: "2026-12-22T12:00:00Z", content, metadata, event_id: null, tool_call_id: null, tool_name: null, ...extra } as unknown as StoredEvent)!;
const user = stored(1, "user_message", "Build it");
const thoughts = (events: StreamEvent[]) => buildTranscript(events).flatMap(item => item.kind === "think" ? [item.text] : []);

describe("one thought is one row", () => {
  it("grows a thought in place across revisions and tool calls", () => {
    const first = stored(2, "thinking", "Read", { thought_id: "t1", done: false });
    let items = buildTranscript([user, first]);
    const key = items[1].key;
    items = applyStreamEvents(items, [stored(5, "thinking", "Read the log", { thought_id: "t1", done: true })]);
    expect(items).toHaveLength(2);
    expect(items[1]).toMatchObject({ kind: "think", key, text: "Read the log", done: true });
    items = applyStreamEvents(items, [stored(6, "tool_call", "{}", {}, { tool_call_id: "c1", tool_name: "Bash" }),
      stored(7, "thinking", "Read the log", { thought_id: "t2", done: true })]);
    expect(items.map(item => item.kind)).toEqual(["user", "think", "tool", "think"]);
  });

  it("never shortens a thought when a page returns its shortened copy", () => {
    expect(thoughts([user, stored(2, "thinking", "Read the whole log", { thought_id: "t1" }),
      stored(3, "thinking", "Read", { thought_id: "t1", truncated: true })])).toEqual(["Read the whole log"]);
  });

  it("joins stored pieces, and a merged row replaces the pieces it covers", () => {
    const piece = (seq: number, text: string) => stored(seq, "thinking", text, { fragment: true });
    const merged = stored(5, "thinking", "the whole log", { fragment: true, from_sequence: 3 });
    expect(thoughts([user, piece(2, "Read "), piece(3, "the "), piece(4, "whole "), piece(5, "log")])).toEqual(["Read the whole log"]);
    expect(thoughts([user, piece(2, "Read "), piece(3, "the "), merged])).toEqual(["Read the whole log"]);
    for (const events of [join([user, piece(5, "log")], [merged]), join([user, merged], [piece(5, "log")])])
      expect(thoughts(events)).toEqual(["the whole log"]);
  });

  it("keeps whole thoughts of other harnesses apart", () => {
    const rows = [user, stored(2, "thinking", "First plan"), stored(3, "thinking", "Second plan")];
    expect(thoughts(rows)).toEqual(["First plan", "Second plan"]);
    expect(markThoughtPieces(rows, "codex")).toBe(rows);
  });

  it("joins pieces cached before Core marked them", () => {
    const rows = [user, stored(2, "thinking", "Read "), stored(3, "thinking", "the log")];
    putTranscript("m-pieces", { stream: rows, items: buildTranscript(rows) });
    const items = joinCachedThoughts("m-pieces", "claudecode", buildTranscript(rows));
    expect(items.flatMap(item => item.kind === "think" ? [item.text] : [])).toEqual(["Read the log"]);
    expect(joinCachedThoughts("m-pieces", "claudecode", items)).toBe(items);
  });

  it("keeps the longer text when a page returns a shortened joined thought", () => {
    const piece = (seq: number, text: string) => stored(seq, "thinking", text, { fragment: true });
    expect(thoughts([user, piece(2, "Read "), piece(3, "the log"), stored(4, "thinking", "Rea", { fragment: true, from_sequence: 2, truncated: true })]))
      .toEqual(["Read the log"]);
  });

  it("does not repeat a joined thought restored from disk", () => {
    const joined = stored(4, "thinking", "Read the log", { fragment: true, from_sequence: 2 });
    const restored = rehydrateTranscript(structuredClone(buildTranscript([user, joined])));
    const items = applyStreamEvents(restored, [joined, stored(4, "thinking", "log", { fragment: true })]);
    expect(applyStreamEvents(rehydrateTranscript(structuredClone(items)), [stored(3, "thinking", "the ", { fragment: true })])).toHaveLength(2);
    expect(items.flatMap(item => item.kind === "think" ? [item.text] : [])).toEqual(["Read the log"]);
  });
});

describe("the cached thought", () => {
  it("keeps the full text after a shortened copy and another live event", async () => {
    const actual = await vi.importActual<typeof import("../src/missionCache")>("../src/missionCache");
    const rows = [user, stored(2, "thinking", "Read the whole log", { thought_id: "t1" }), stored(3, "thinking", "Read", { thought_id: "t1", done: true, truncated: true })];
    actual.putTranscript("m-short", { stream: rows, items: buildTranscript(rows), cursor: 3 });
    actual.applyLiveEventsToTranscriptCache("m-short", [stored(4, "tool_call", "{}", {}, { tool_call_id: "c1", tool_name: "Bash" })]);
    const stream = actual.peekReadyTranscript("m-short")!.stream;
    expect(stream.filter(event => event.type === "thinking")).toHaveLength(1);
    expect(thoughts(stream)).toEqual(["Read the whole log"]);
  });
});

describe("a retried read", () => {
  it("starts its own request, and the abandoned one writes nothing", async () => {
    const actual = await vi.importActual<typeof import("../src/missionCache")>("../src/missionCache");
    const id = "m-abandoned";
    const bundle = (seq: number, content: string) => ({ protocol: 1, mission: { id, backend: "claudecode", history: [] }, queue: [], max_seq: seq, page_max_seq: seq, next_cursor: 1, has_more: false, reset: false, spine: [],
      events: [{ id: seq, mission_id: id, sequence: seq, event_type: "user_message", timestamp: "2026-12-22T12:00:00Z", content, metadata: {} }] });
    const answers: ((value: Response) => void)[] = [];
    vi.stubGlobal("fetch", vi.fn((input: RequestInfo | URL) => String(input instanceof Request ? input.url : input).includes("/open")
      ? new Promise<Response>(resolve => answers.push(resolve)) : Promise.resolve(new Response("[]", { status: 200 }))));
    const reply = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
    const first = actual.refreshTranscript(id).catch(error => error);
    await vi.waitFor(() => expect(answers).toHaveLength(1));
    actual.abandonTranscriptRead(id);
    const second = actual.refreshTranscript(id);
    await vi.waitFor(() => expect(answers).toHaveLength(2));
    answers[1](reply(bundle(2, "new")));
    expect((await second).cursor).toBe(2);
    answers[0](reply(bundle(1, "stale")));
    expect((await first).name).toBe("AbortError");
    expect(actual.peekReadyTranscript(id)?.stream.map(event => event.sequence)).toEqual([2]);
    vi.unstubAllGlobals();
  });
});

describe("tool names", () => {
  it("keeps the name when a result has none or only the placeholder", () => {
    for (const tool_name of [null, "tool"]) {
      const items = buildTranscript([user, stored(2, "tool_call", "{}", {}, { tool_call_id: "c1", tool_name: "Bash" }),
        stored(3, "tool_result", "ok", {}, { tool_call_id: "c1", tool_name })]);
      expect(items[1]).toMatchObject({ kind: "tool", name: "Bash", done: true });
    }
  });
});

describe("a running turn without loaded activity", () => {
  const id = "m-remote";
  const mission: Mission = { id, title: "Remote", status: "active", history: [], created_at: "2026-12-22T11:00:00Z", updated_at: "2026-12-22T12:00:00Z" };
  const page = (stream: StreamEvent[]) => ({ stream, items: buildTranscript(stream), cursor: stream.at(-1)!.sequence, fromLog: true, hasOlder: false, spineComplete: true });
  const tool = stored(2, "tool_call", '{"command":"make bench"}', {}, { tool_call_id: "c1", tool_name: "Bash" });

  beforeEach(() => {
    vi.stubGlobal("Worker", class { postMessage() {} terminate() {} addEventListener() {} removeEventListener() {} });
    Object.defineProperty(HTMLElement.prototype, "scrollTo", { configurable: true, value: vi.fn() });
    cacheMock.refreshTranscript.mockReset();
    cacheMock.abandon.mockReset();
    streamMock.onEvent = undefined;
    apiMock.getMission.mockReset().mockResolvedValue(mission);
    vi.useFakeTimers({ shouldAdvanceTime: true });
  });
  afterEach(() => { cleanup(); vi.useRealTimers(); vi.unstubAllGlobals(); });

  it("says it is loading, shows live events once the read stalls, and Retry starts a new read", async () => {
    putTranscript(id, page([user]) as any);
    cacheMock.refreshTranscript.mockImplementation(() => new Promise(() => {}));
    const view = render(() => <NativeMissionView id={id} initial={mission} />);
    await view.findByText("Loading activity…");
    expect(view.getByText("Build it")).toBeTruthy();
    await waitFor(() => expect(streamMock.onEvent).toBeTypeOf("function"));

    await vi.advanceTimersByTimeAsync(8100);
    const retry = await view.findByRole("button", { name: "Retry" });
    expect(view.getByText("Build it")).toBeTruthy();

    cacheMock.refreshTranscript.mockResolvedValue(page([user, tool]));
    fireEvent.click(retry);
    await waitFor(() => expect(view.queryByRole("button", { name: "Retry" })).toBeNull());
    expect(cacheMock.abandon).toHaveBeenCalledWith(id);
    await waitFor(() => expect(view.container.textContent).toContain("make bench"));
  });

  it("does not hide live tool calls behind a stalled read", async () => {
    putTranscript(id + "-live", page([user]) as any);
    cacheMock.refreshTranscript.mockImplementation(() => new Promise(() => {}));
    const view = render(() => <NativeMissionView id={id + "-live"} initial={{ ...mission, id: id + "-live" }} />);
    await waitFor(() => expect(streamMock.onEvent).toBeTypeOf("function"));
    streamMock.onEvent!(tool);
    await vi.advanceTimersByTimeAsync(8100);
    await waitFor(() => expect(view.container.textContent).toContain("make bench"));
    expect(view.queryByText("Loading activity…")).toBeNull();
    expect(view.queryByRole("button", { name: "Retry" })).toBeNull();
  });
});
