import { afterEach, expect, it, vi } from "vitest";
import { render, cleanup, waitFor } from "@solidjs/testing-library";
import { clearConnection, setConnection, type Mission } from "../src/api";
import { reminderFor } from "../src/AutomaticReminder";
import { NativeMissionView } from "../src/mission/MissionView";
import { applyLiveEventsToTranscriptCache, loadOlderTranscript, peekReadyTranscript, peekTranscript, putTranscript, refreshTranscript } from "../src/missionCache";
import { cacheReset } from "../src/pageCache";
import * as transport from "../src/stream";
import { buildTranscript, applyStreamEvent } from "../src/transcriptModel";
import { IntervalSet, join, spineRows } from "../src/transcriptLattice";

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  cacheReset();
  clearConnection();
});

const metric = (revision: number) => ({ epoch: 1, revision, used_tokens: revision, limit_tokens: 100 });
const id = "c1797eda";
const mission: Mission = { id, title: id, status: "completed", created_at: "", updated_at: "", history: [] };

function fixture() {
  const rows: transport.StreamEvent[] = [];
  const add = (type: string, data: Record<string, unknown>) => rows.push({ type, sequence: rows.length + 1, data });
  for (let turn = 0; turn < 50; turn++) {
    add("user_message", { id: "u" + turn, content: "Check workers", presentation: "user" });
    for (let i = 0; i < 12; i++) {
      add("tool_call", { tool_call_id: "call" + rows.length, name: "schedule_wakeup", done: true, args: { prompt: "Check workers" } });
    }
    add("assistant_message", { content: "Answer " + turn });
  }
  for (let i = 0; i < 6; i++)
    add("user_message", { id: "wake" + i, content: "Check workers", presentation: "automatic_reminder" });
  return rows;
}

it("converges after shuffled disk, open, gap spine, older and live arrivals", () => {
  let seed = 0xc1797eda;
  const rows = fixture();
  const sources = [
    { name: "disk", rows: rows.slice(0, 210), revision: 31 },
    { name: "open", rows: rows.slice(588), revision: 43 },
    { name: "gap_spine", rows: spineRows(rows.filter(r => r.type !== "tool_call")), revision: 39 },
    { name: "loadOlder", rows: rows.slice(196, 602), revision: 34 },
    { name: "WS", rows: rows.slice(686), revision: 49 },
  ];
  const expected = buildTranscript(rows);
  for (let trial = 0; trial < 24; trial++) {
    const key = id + "-" + trial;
    const pending = sources.slice();
    const seen = new Map<string, boolean>();
    let finalized = 0, used = 0;
    while (pending.length) {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      const [source] = pending.splice(seed % pending.length, 1);
      const stream = source.rows;
      if (source.name === "WS") {
        applyLiveEventsToTranscriptCache(key, stream.map(e => ({ ...e, data: { ...e.data, context: metric(source.revision) } })));
      } else {
        putTranscript(key, { stream, items: buildTranscript(stream), context: metric(source.revision) });
      }
      const snap = peekTranscript(key)!;
      const count = snap.items.filter(i => i.kind === "text" && !i.live).length;
      expect(count).toBeGreaterThanOrEqual(finalized);
      finalized = count;
      for (const item of snap.items) if (item.kind === "user") {
        const automatic = !!reminderFor(item);
        if (seen.has(item.key) && seen.get(item.key) !== automatic) throw Error("presentation flipped for " + item.key);
        seen.set(item.key, automatic);
      }
      expect(snap.context!.used_tokens).toBeGreaterThanOrEqual(used);
      used = snap.context!.used_tokens;
    }
    const final = peekReadyTranscript(key)!;
    expect(final.items).toEqual(expected);
    expect(final.rawIntervals).toEqual([[1, 706]]);
    expect(finalized).toBe(50);
    expect(used).toBe(49);
    expect([...seen.values()].filter(Boolean)).toHaveLength(6);
  }
});

it("joins only covered intervals, retains full detail and seals finalized bubbles", () => {
  const intervals = new IntervalSet<number>([[1, 3], [6, 8]]);
  expect(intervals.through(3)).toBe(3);
  intervals.add(4, 5);
  expect(intervals.ranges).toEqual([[1, 8]]);
  const full = fixture()[1];
  const short = { ...full, data: { ...full.data, truncated: true, args: "..." } };
  const summary = spineRows([short]);
  expect(join(join(summary, [short]), [full])).toEqual(join([full], join([short], summary)));
  expect(join([full], [short, full])).toEqual([full]);
  const final = buildTranscript(fixture().slice(0, 14));
  expect(applyStreamEvent(final, { type: "text_delta", sequence: 13, data: { content: "late" } })).toEqual(final);
});

it("bridges lag in one read, fills raw gaps, validates unchanged, and skips GETs on a live socket", async () => {
  setConnection("https://monotonic.test", "test");
  const row = (sequence: number, event_type: string) => ({ id: sequence, sequence, timestamp: "", event_type, content: String(sequence) });
  const fetch = vi.fn()
    .mockResolvedValueOnce(Response.json({ protocol: 1, mission, events: [row(1,"user_message"),row(2,"assistant_message")],
      max_seq: 2, page_max_seq: 2, state_revision: 3, context: metric(49) }))
    .mockResolvedValueOnce(Response.json({ protocol: 1, mission, events: [row(6,"assistant_message")],
      gap: { from_seq: 3, to_seq: 5 }, gap_spine: [row(3,"user_message")], has_more: true,
      page_max_seq: 6, max_seq: 6, state_revision: 4, context: metric(31), active_btw: { mission_id: "child" } }))
    .mockResolvedValueOnce(Response.json({ protocol: 1, unchanged: true, max_seq: 6, state_revision: 4 }));
  vi.stubGlobal("fetch", fetch);
  await refreshTranscript(id);
  expect(String(fetch.mock.calls[0][0])).toContain("include_history=false");
  expect(String(fetch.mock.calls[0][0])).toContain("tail_on_lag=1");
  expect(String(fetch.mock.calls[0][0])).toContain("max_payload=256");
  const snap = await refreshTranscript(id);
  expect(snap.rawIntervals).toEqual([[1, 2], [6, 6]]);
  expect(snap.cursor).toBe(6);
  expect(snap.context).toEqual(metric(49));
  expect(snap.activeBtw?.mission_id).toBe("child");
  expect((await refreshTranscript(id)).items).toEqual(snap.items);
  expect(String(fetch.mock.calls[2][0])).toContain("known_revision=4");
  const page = vi.spyOn(transport, "getMissionEventPage").mockResolvedValue({
    events: [row(3,"user_message"),row(4,"tool_call"),row(5,"tool_result")], hasMore: false,
  });
  expect((await loadOlderTranscript(id)).rawIntervals).toEqual([[1, 6]]);
  expect(page).toHaveBeenCalledWith(id, { before: 6 });
  vi.spyOn(transport, "livePresentationSocket").mockReturnValue(true);
  fetch.mockClear();
  await refreshTranscript(id);
  expect(fetch).not.toHaveBeenCalled();
});

it("never mounts an activity skeleton during a reconnect with a trailing reminder", async () => {
  const stream = fixture().slice(-8);
  putTranscript(id, { stream, items: buildTranscript(stream), cursor: 706, context: metric(49) });
  vi.spyOn(transport, "streamMission").mockReturnValue(() => {});
  let finish!: (bundle: transport.MissionOpenBundle) => void;
  const gate = new Promise<transport.MissionOpenBundle>(resolve => { finish = resolve; });
  const open = vi.spyOn(transport, "getMissionOpenBundle").mockReturnValue(gate);
  vi.stubGlobal("fetch", vi.fn(async () => Response.json(mission)));
  const view = render(() => <NativeMissionView id={id} initial={mission} />);
  window.dispatchEvent(new CustomEvent("orb:refresh"));
  await waitFor(() => expect(open).toHaveBeenCalled());
  expect(view.container.querySelectorAll(".automatic-reminder")).toHaveLength(6);
  expect(view.queryByLabelText("Loading conversation activity")).toBeNull();
  finish({ protocol: 1, mission, events: [], max_seq: 706 });
  await refreshTranscript(id);
  expect(view.queryByLabelText("Loading conversation activity")).toBeNull();
});

it("continues legacy partial pages from the consumed cursor and retains expanded tools", async () => {
  const id = "legacy-page";
  const { loadFullToolCall } = await import("../src/missionCache");
  const tool = { type: "tool_call", sequence: 2, data: { tool_call_id: "t", name: "test", truncated: true, args: "..." } };
  const stream = [fixture()[0], tool];
  putTranscript(id, { stream, cursor: 2, items: buildTranscript(stream) });
  const args = { text: "full detail" };
  vi.spyOn(transport, "fullToolCall").mockResolvedValueOnce({ args });
  await loadFullToolCall(id, "t");
  vi.spyOn(transport, "getMissionOpenBundle").mockResolvedValueOnce({
    protocol: 1, mission: { ...mission, id }, has_more: true, next_cursor: 3, max_seq: 4, page_max_seq: 3,
    events: [{ sequence: 3, id: 3, event_type: "tool_result", tool_call_id: "t", content: "done", timestamp: "" }],
  });
  const page = vi.spyOn(transport, "getMissionEventPage").mockResolvedValueOnce({
    events: [{ sequence: 4, id: 4, event_type: "assistant_message", content: "Done", timestamp: "" }],
    nextCursor: 4, pageMax: 4, hasMore: false,
  });
  const snap = await refreshTranscript(id);
  expect(page).toHaveBeenCalledWith(id, { since: 3 });
  expect(snap.cursor).toBe(4);
  putTranscript(id, { stream, cursor: 2, items: buildTranscript(stream) });
  expect(peekReadyTranscript(id)?.items).toMatchObject([
    { kind: "user" }, { kind: "tool", args, result: "done" }, { kind: "text", text: "Done" },
  ]);
  expect(peekReadyTranscript(id)?.cursor).toBe(4);
});

it("rejects uncovered cursors and retains the prior tail and revision across a stale read", () => {
  expect(new IntervalSet([[1, 2], [6, 8]]).through(4)).toBeUndefined();
  const stream = fixture().slice(0, 2);
  const liveTail = [{ type: "text_delta", data: { content: "Still working" } }];
  putTranscript(id, { stream, cursor: 2, liveTail, stateRevision: 7, items: buildTranscript([...stream, ...liveTail]) });
  const late = fixture().slice(5, 6);
  const snap = putTranscript(id, { stream: late, cursor: 6, stateRevision: 4, items: buildTranscript(late) });
  expect(snap.cursor).toBe(2);
  expect(snap.stateRevision).toBe(7);
  expect(snap.liveTail).toEqual(liveTail);
  expect(snap.items.at(-1)).toMatchObject({ text: "Still working" });
  const delivered = [...fixture().slice(0, 6), { ...liveTail[0], sequence: 7 }];
  const caught = putTranscript(id, { stream: delivered, cursor: 7, items: buildTranscript(delivered) });
  expect(caught.cursor).toBe(7);
  expect(caught.liveTail).toBeUndefined();
});

it("orders anonymous rows by value after history and removes delivered client receipts", () => {
  const anon = { type: "notice", data: { meta: { a: 1, b: 2 } } };
  const duplicate = { type: "notice", data: { meta: { b: 2, a: 1 } } };
  const receipt = { type: "user_message", data: { id: "client", receipt: true } };
  const delivered = { ...receipt, sequence: 1, data: { client_message_id: "client", id: "server" } };
  expect(join([anon, receipt], [duplicate, delivered])).toEqual([delivered, anon]);
  const a = { ...anon, sequence: 2, data: { a: 1, b: 4 } };
  const b = { ...anon, sequence: 2, data: { b: 3, a: 1 } };
  expect(join([a], [b])).toEqual(join([{ ...b, data: { a: 1, b: 3 } }], [a]));
});

it("keeps live and stored call keys aligned and seals text ops until the next turn", () => {
  const call = fixture()[1];
  const reuse = { ...call, sequence: 3, data: { ...call.data, args: { prompt: "Again" } } };
  const keys = (rows: transport.StreamEvent[]) => buildTranscript(rows).map(item => item.key);
  const stored = keys([call, reuse]);
  expect(stored[0]).toBe("tool:call1");
  expect(stored[1]).not.toBe(stored[0]);
  expect(keys([call, reuse].map(e => ({ ...e, sequence: undefined })))).toEqual(stored);
  const user = { type: "user_message", data: { client_message_id: "", id: "fallback", content: "New" } };
  expect(keys([user])).toEqual(["user:client:fallback"]);
  const final = buildTranscript(fixture().slice(0, 14));
  const op = { type: "text_op", data: { ops: [{ type: "snapshot", text: "Late", revision: 3 }] } };
  expect(applyStreamEvent(final, op)).toEqual(final);
  expect(applyStreamEvent(applyStreamEvent(final, user), op).at(-1)).toMatchObject({ text: "Late" });
});

it("validates an unchanged read without /events even when the server watermark differs", async () => {
  const { hasFreshNetworkTranscript, noteMissionPresentationHint } = await import("../src/missionCache");
  const stream = fixture().slice(0, 2);
  putTranscript(id, { stream, cursor: 2, items: buildTranscript(stream), stateRevision: 1, serverMaxSeq: 2 });
  for (const max_seq of [Infinity, NaN, -1, 3.5, Number.MAX_SAFE_INTEGER + 1])
    noteMissionPresentationHint(id, "mission_activity", { max_seq });
  expect(peekTranscript(id)?.serverMaxSeq).toBe(2);
  const page = vi.spyOn(transport, "getMissionEventPage");
  vi.spyOn(transport, "getMissionOpenBundle").mockResolvedValue({ protocol: 1, unchanged: true, events: [], max_seq: 4, state_revision: 3 });
  expect(await refreshTranscript(id)).toMatchObject({ cursor: 2, serverMaxSeq: 4, stateRevision: 3 });
  expect(hasFreshNetworkTranscript(id)).toBe(true);
  expect(page).not.toHaveBeenCalled();
});

it.each(["search", "passage"])("keeps %s spine summaries out of raw coverage and retains live text", async mode => {
  const { prepareTranscriptSearch, hydratePassageEvents } = await import("../src/missionCache");
  const stream = [{ ...fixture()[0], sequence: 6 }];
  const liveTail = [{ type: "text_delta", data: { content: "Live" } }];
  putTranscript(id, { stream, cursor: 6, items: buildTranscript([...stream, ...liveTail]), liveTail, hasOlder: true, before: 6 });
  const row = { id: 1, sequence: 1, timestamp: "", event_type: "user_message", content: "Earlier" };
  vi.spyOn(transport, "getMissionEventPage").mockResolvedValue({ events: [row], hasMore: false });
  const snap = mode === "search" ? await prepareTranscriptSearch(id) :
    await hydratePassageEvents(id, [{ ...row, id: 2, sequence: 2, event_type: "assistant_message", content: "Done" }]);
  expect(snap.stream[0]).toMatchObject({ sequence: 1, spine: true });
  expect(snap.rawIntervals?.[0][0]).toBeGreaterThan(1);
  expect(snap.items.at(-1)).toMatchObject({ text: "Live" });
});
