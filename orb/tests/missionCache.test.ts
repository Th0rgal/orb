import { beforeEach, describe, expect, it } from "vitest";
import { applyLiveEventsToTranscriptCache, flushPendingPersistedTranscripts, isMissionDirtyWhileUnfocused, isTranscriptBehindMission, missingReplyCursor, peekReadyTranscript, peekTranscript, putTranscript, putTranscriptItems, noteMissionPresentationHint, retainTranscript } from "../src/missionCache";
import { cacheReset, prefetchProjectLimit } from "../src/pageCache";
import { buildTranscript, hasSettledTurnReply, type StreamItem } from "../src/transcriptModel";
import { clearConnection, setConnection } from "../src/api";
import { clearPersistentCache } from "../src/persistentCache";

const user = (text: string): StreamItem => ({ kind: "user", key: "u", text });

beforeEach(() => cacheReset());

describe("project warmup budget", () => {
  it("stays within 0..25", () => {
    const n = prefetchProjectLimit();
    expect(n).toBeGreaterThanOrEqual(0);
    expect(n).toBeLessThanOrEqual(25);
  });
});

describe("transcript first-paint cache", () => {
  it("does not treat live SSE patches as ready", () => {
    putTranscriptItems("m1", [user("hi")]);
    expect(peekReadyTranscript("m1")).toBeUndefined();
  });
  it("treats an event-log snapshot as ready", () => {
    putTranscript("m1", { items: [user("hi")], stream: [], fromLog: true });
    expect(peekReadyTranscript("m1")?.items).toEqual([user("hi")]);
  });
  it("keeps the log snapshot when live items arrive", () => {
    putTranscript("m1", { items: [user("hi")], stream: [], fromLog: true });
    putTranscriptItems("m1", [user("hi"), { kind: "text", key: "t", text: "mashed", live: false }]);
    expect(peekReadyTranscript("m1")?.items).toEqual([user("hi")]);
  });
  it("keeps full items through an unfocused presentation hint", async () => {
    const fullEvents = [
      { type: "user_message" as const, eventId: "u1", sequence: 1, data: { id: "u1", content: "hi" } },
      { type: "tool_call" as const, eventId: "tc1", sequence: 2, data: { tool_call_id: "c1", name: "bash", args: { command: "ls" } } },
    ];
    putTranscript("m-spine", { items: buildTranscript(fullEvents), stream: [fullEvents[0]], fromLog: true, cursor: 2 });
    const release = retainTranscript("m-spine");
    release();
    expect(peekReadyTranscript("m-spine")?.items.some(i => i.kind === "tool")).toBe(true);
    noteMissionPresentationHint("m-spine", "mission_activity", { max_seq: 5 });
    expect(isMissionDirtyWhileUnfocused("m-spine")).toBe(true);
    expect(peekReadyTranscript("m-spine")?.items.some(i => i.kind === "tool")).toBe(true);
  });
});

import { vi, afterEach } from "vitest";
import { loadTranscript } from "../src/missionCache";
afterEach(()=>vi.unstubAllGlobals());
it("reload joins durable pending IDs with delivered history and preserves order",async()=>{
  vi.stubGlobal("fetch",vi.fn(async (url:string)=>new Response(JSON.stringify(url.includes('/queue') ? [
    {id:"one",content:"same",mission_id:"m"},{id:"two",content:"same",mission_id:"m"},{id:"other",content:"private",mission_id:"other"},
  ] : [{id:1,event_id:"one",event_type:"user_message",content:"same",sequence:1,metadata:{queued:false},timestamp:""}]),{headers:{"X-Orb-Events-Protocol":"1","X-Has-More":"false","X-Next-Cursor":"1","X-Page-Max-Sequence":"1"}})));
  const snap=await loadTranscript("m");
  expect(snap.items).toMatchObject([{messageId:"one",queued:false},{messageId:"two",queued:true}]);
  expect(snap.queueError).toBeUndefined();
});
it("queue read failure preserves readable history and reports the missing queue evidence",async()=>{
  vi.stubGlobal("fetch",vi.fn(async (url:string)=>url.includes('/queue') ? new Response("Unavailable",{status:503}) : new Response(JSON.stringify([{id:1,event_id:"one",event_type:"user_message",content:"Known history",sequence:1,timestamp:""}]),{headers:{"X-Orb-Events-Protocol":"1","X-Has-More":"false","X-Next-Cursor":"1","X-Page-Max-Sequence":"1"}})));
  const snap=await loadTranscript("m");
  expect(snap.items).toMatchObject([{text:"Known history",queued:false}]);
  expect(snap.queueError).toContain("Queued messages could not refresh");
});
it("durable inflight evidence confirms the ID while the transcript logger is behind",async()=>{
  vi.stubGlobal("fetch",vi.fn(async (url:string)=>new Response(JSON.stringify(url.includes('/queue') ? [
    {id:"dispatched",content:"same",mission_id:"m",inflight:true},{id:"waiting",content:"same",mission_id:"m",inflight:false},
  ] : []),{headers:{"X-Orb-Events-Protocol":"1","X-Has-More":"false"}})));
  const snap=await loadTranscript("m");
  expect(snap.items).toMatchObject([{messageId:"dispatched",queued:false},{messageId:"waiting",queued:true}]);
});

import { forgetPrefetchPauses, prefetchTranscript } from "../src/missionCache";
it("a transcript the cache cannot hold is prefetched once, not at every refresh", async () => {
  cacheReset(); forgetPrefetchPauses();
  const big = "x".repeat(20 * 1024 * 1024);
  const fetchMock = vi.fn(async (url: string) => new Response(JSON.stringify(url.includes("/queue") ? [] :
    [{ id: 1, event_id: "one", event_type: "assistant_message", content: big, sequence: 1, metadata: {}, timestamp: "" }]),
    { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Next-Cursor": "1", "X-Page-Max": "1", "Content-Type": "application/json" } }));
  vi.stubGlobal("fetch", fetchMock);
  prefetchTranscript("huge");
  await vi.waitFor(() => expect(fetchMock.mock.calls.length).toBeGreaterThanOrEqual(2));
  const after = fetchMock.mock.calls.length;
  expect(peekReadyTranscript("huge")).toBeUndefined();
  for (let i = 0; i < 5; i++) prefetchTranscript("huge");
  await new Promise(resolve => setTimeout(resolve, 20));
  expect(fetchMock.mock.calls.length).toBe(after);
});

it("sequence-merges raw backfill after a newer offscreen preview", async () => {
  const {refreshTranscript}=await import("../src/missionCache");
  const event=(sequence:number)=>({type:"assistant_message" as const,sequence,eventId:`e${sequence}`,data:{content:`Answer ${sequence}`}});
  putTranscript("preview-replay",{items:[],stream:[event(10),event(30),event(40)],fromLog:true,cursor:10});
  vi.stubGlobal("fetch",vi.fn(async (url:string)=>new Response(JSON.stringify(url.includes('/queue')?[]:[20,30,40].map(sequence=>({id:sequence,event_id:`e${sequence}`,sequence,event_type:"assistant_message",content:`Answer ${sequence}`,timestamp:""}))),{headers:{"X-Orb-Events-Protocol":"1","X-Has-More":"false","X-Next-Cursor":"40","X-Page-Max-Sequence":"40"}})));
  const snap=await refreshTranscript("preview-replay");
  expect(snap.stream.map(event=>event.sequence)).toEqual([10,20,30,40]);
  expect(snap.items.some(item=>"text" in item && item.text.includes("Answer 20"))).toBe(true);
});

it("adopts an in-flight prefetch on loadTranscript instead of aborting and fetching twice, without a parallel snapshot", async () => {
  const { peekTranscript } = await import("../src/missionCache");
  cacheReset(); forgetPrefetchPauses();
  let releaseEvents!: () => void;
  const gate = new Promise<void>(resolve => { releaseEvents = resolve; });
  let eventFetches = 0;
  let snapshotFetches = 0;
  vi.stubGlobal("fetch", vi.fn(async (url: string) => {
    if (url.includes("/queue")) return new Response("[]", { headers: { "Content-Type": "application/json" } });
    if (url.includes("/snapshot")) {
      snapshotFetches++;
      return new Response(
        JSON.stringify({
          profile: "presentation",
          events: [{ id: 1, event_id: "e1", sequence: 1, event_type: "assistant_message", content: "Adopted!", timestamp: "" }],
          revision: 1,
        }),
        { headers: { "Content-Type": "application/json" } },
      );
    }
    eventFetches++;
    await gate;
    return new Response(
      JSON.stringify([{ id: 1, event_id: "e1", sequence: 1, event_type: "assistant_message", content: "Adopted!", timestamp: "" }]),
      { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Next-Cursor": "1", "X-Page-Max-Sequence": "1", "Content-Type": "application/json" } },
    );
  }));
  prefetchTranscript("m-adopt");
  await vi.waitFor(() => expect(eventFetches).toBe(1));
  expect(snapshotFetches).toBe(0);
  const pendingLoad = loadTranscript("m-adopt");
  expect(snapshotFetches).toBe(0);
  releaseEvents();
  const snap = await pendingLoad;
  expect(eventFetches).toBe(1);
  expect(snap.detailsPending).toBeUndefined();
  expect(snap.items.some(item => "text" in item && item.text.includes("Adopted!"))).toBe(true);
});

it("prunes optimistic liveTail user_message receipts once sequenced events confirm delivery", async () => {
  const { applyLiveEventsToTranscriptCache } = await import("../src/missionCache");
  putTranscript("m-livetail-prune", {
    items: [],
    stream: [
      { type: "user_message", eventId: "u0", sequence: 1, data: { id: "u0", content: "initial" } },
      { type: "assistant_message", eventId: "a0", sequence: 2, data: { content: "reply 0" } },
    ],
    fromLog: true,
    cursor: 2,
  });
  // Optimistic unsequenced receipt added to liveTail
  applyLiveEventsToTranscriptCache("m-livetail-prune", [
    { type: "user_message", eventId: "u1", data: { id: "u1", content: "donne moi le pdf", queued: false, receipt: true } },
  ]);
  expect(peekReadyTranscript("m-livetail-prune")?.liveTail?.length).toBe(1);
  // Server delivers sequenced user_message + assistant_message
  applyLiveEventsToTranscriptCache("m-livetail-prune", [
    { type: "user_message", eventId: "u1", sequence: 3, data: { id: "u1", content: "donne moi le pdf" } },
    { type: "assistant_message", eventId: "a1", sequence: 4, data: { content: "Voici le PDF v1.1" } },
  ]);
  const snap = peekReadyTranscript("m-livetail-prune");
  expect(snap?.liveTail).toBeUndefined();
  expect(snap?.cursor).toBe(4);
  const lastItem = snap?.items[snap.items.length - 1];
  expect(lastItem?.kind).toBe("text");
  expect("text" in lastItem! && lastItem.text).toContain("Voici le PDF v1.1");
});

it("replays a gap before completion even when the status closed live text", () => {
  const opening = { type: "text_delta", sequence: 84, data: { content: "Checking." } };
  const done = { type: "mission_status_changed", sequence: 94, data: { status: "completed" } };
  const gap = [opening, done];
  expect(buildTranscript(gap).at(-1)).toMatchObject({ live: false, text: "Checking." });
  expect(missingReplyCursor(gap)).toBe(84);
  const receipt = { type: "assistant_message", sequence: 93, data: { content: "Checking. Results." } };
  expect(missingReplyCursor([opening, receipt, done])).toBeUndefined();
  expect(missingReplyCursor([opening, { ...done, sequence: 85 }])).toBeUndefined();
  expect(missingReplyCursor([opening, { type: "user_message", sequence: 87, data: {} }, done])).toBeUndefined();
});

it("rewinds past tool activity when completion skips the receipt", () => {
  expect(missingReplyCursor([
    {type:"text_delta",sequence:127,data:{content:"Checking."}},
    {type:"tool_result",sequence:162,data:{}},
    {type:"mission_status_changed",sequence:165,data:{status:"completed"}},
  ])).toBe(127);
});

it("requires settled text after trailing tools and preserves dirty state across disk-only loadTranscript", async () => {
  await clearPersistentCache();
  setConnection("http://persist-dirty.test", "jwt-dirty");
  try {
    const midTurnAt26559 = [
      { type: "user_message" as const, sequence: 26479, eventId: "u-26479", data: { id: "u-26479", content: "Review and merge turbo-lean PRs", at: "2026-12-16T10:17:33Z" } },
      { type: "tool_call" as const, sequence: 26487, eventId: "tc-1", data: { tool_call_id: "c-1", name: "read_file", args: { Path: "/repo/SKILL.md" } } },
      { type: "tool_result" as const, sequence: 26488, eventId: "tr-1", data: { tool_call_id: "c-1", name: "read_file", result: "ok" } },
      { type: "text_delta" as const, sequence: 26491, data: { content: "Mirroring Th0rgal/turbo-lean into /tmp/main-ref.git before launching reviewers.", at: "2026-12-16T10:20:52Z" } },
      { type: "tool_call" as const, sequence: 26558, eventId: "tc-28", data: { tool_call_id: "c-28", name: "call_mcp_tool", args: { ToolName: "list_managed_machines" } } },
      { type: "tool_result" as const, sequence: 26559, eventId: "tr-28", data: { tool_call_id: "c-28", name: "call_mcp_tool", result: "{}" } },
    ];
    putTranscript("m-5a837bf3", {
      items: buildTranscript(midTurnAt26559),
      stream: midTurnAt26559,
      fromLog: true,
      cursor: 26559,
      rawIntervals: [[26479, 26559]],
      missionUpdatedAt: "2026-12-16T10:30:14Z",
    });
    // Unfocused terminal status closes the live preamble bubble (`live: false`) without advancing `cursor`.
    applyLiveEventsToTranscriptCache("m-5a837bf3", [
      { type: "mission_status_changed", data: { status: "completed", at: "2026-12-16T10:38:51Z", content: "PR #754 merged into main." } },
    ]);
    const closedMidTurn = peekReadyTranscript("m-5a837bf3")!;
    expect(closedMidTurn.cursor).toBe(26559);
    expect(hasSettledTurnReply(closedMidTurn.items)).toBe(false);
    expect(isTranscriptBehindMission(closedMidTurn, { updated_at: "2026-12-16T10:38:51Z" })).toBe(true);

    // Persist to disk, evict RAM, and call `loadTranscript`: disk hydration must stay marked dirty!
    flushPendingPersistedTranscripts();
    await new Promise((r) => setTimeout(r, 25));
    forgetPrefetchPauses();
    cacheReset();
    const diskLoaded = await loadTranscript("m-5a837bf3");
    expect(diskLoaded.cursor).toBe(26559);
    expect(isMissionDirtyWhileUnfocused("m-5a837bf3")).toBe(true);

    // Once the final post-tool assistant reply lands and `missionUpdatedAt` catches up, both checks settle.
    const completedStream = [
      ...midTurnAt26559,
      { type: "assistant_message" as const, sequence: 26952, eventId: "a-26952", data: { id: "a-26952", content: "PR #754 merged into main.", success: true, at: "2026-12-16T10:38:51Z" } },
    ];
    const settledSnap = {
      items: buildTranscript(completedStream),
      stream: completedStream,
      fromLog: true,
      cursor: 26952,
      missionUpdatedAt: "2026-12-16T10:38:51Z",
    };
    expect(hasSettledTurnReply(settledSnap.items)).toBe(true);
    expect(isTranscriptBehindMission(settledSnap, { updated_at: "2026-12-16T10:38:51Z" })).toBe(false);
  } finally {
    clearConnection();
    await clearPersistentCache();
    forgetPrefetchPauses();
    cacheReset();
  }
});

it.each([false, true])("catches up a live sidebar mission from disk (opened during prefetch: %s)", async opened => {
  const { noteLiveMissionIds, refreshTranscript } = await import("../src/missionCache");
  const id = "live-disk-replay";
  await clearPersistentCache();
  setConnection("http://live-disk.test", "jwt-test");
  try {
    const stream = [{ type: "assistant_message" as const, sequence: 1, eventId: "a1", data: { content: "Old" } }];
    putTranscript(id, { stream, items: buildTranscript(stream), fromLog: true, cursor: 1, rawIntervals: [[1,1]] });
    flushPendingPersistedTranscripts();
    await new Promise(resolve => setTimeout(resolve, 25));
    forgetPrefetchPauses();
    cacheReset();
    let reads = 0;
    let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    vi.stubGlobal("fetch", vi.fn(async (url: string) => {
      if (url.includes("/queue")) return new Response("[]");
      reads++;
      await gate;
      expect(url).toContain("since_seq=1");
      return new Response(JSON.stringify({protocol:1, mission:{id}, max_seq:2, next_cursor:2, page_max_seq:2, events:[{ id: 2, sequence: 2, event_id: "a2", event_type: "assistant_message", content: "Latest", timestamp: "" }]}),
        { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Next-Cursor": "2", "X-Page-Max-Sequence": "2" } });
    }));
    noteLiveMissionIds([id]);
    prefetchTranscript(id);
    await vi.waitFor(() => expect(reads).toBe(1));
    expect(peekReadyTranscript(id)?.cursor).toBe(1);
    const foreground = opened ? refreshTranscript(id) : undefined;
    release();
    if (foreground) expect((await foreground).cursor).toBe(2);
    await vi.waitFor(() => expect(peekReadyTranscript(id)?.cursor).toBe(2));
    expect(isMissionDirtyWhileUnfocused(id)).toBe(false);
    expect((await loadTranscript(id)).stream.map(e => e.sequence)).toEqual([1, 2]);
    prefetchTranscript(id);
    await new Promise(resolve => setTimeout(resolve, 10));
    expect(reads).toBe(1);
  } finally {
    noteLiveMissionIds([]);
    vi.unstubAllGlobals();
    clearConnection();
    await clearPersistentCache();
    forgetPrefetchPauses();
    cacheReset();
  }
});
