import { beforeEach, describe, expect, it } from "vitest";
import { missingReplyCursor, peekReadyTranscript, peekTranscript, putTranscript, putTranscriptItems, refreshPresentationPreview, retainTranscript } from "../src/missionCache";
import { cacheReset, prefetchProjectLimit } from "../src/pageCache";
import { buildTranscript, type StreamItem } from "../src/transcriptModel";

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
  it("marks spine-preview refresh detailsPending so peekReadyTranscript never returns tool-stripped items", async () => {
    const fullEvents = [
      { type: "user_message" as const, eventId: "u1", sequence: 1, data: { id: "u1", content: "hi" } },
      { type: "tool_call" as const, eventId: "tc1", sequence: 2, data: { tool_call_id: "c1", name: "bash", args: { command: "ls" } } },
    ];
    putTranscript("m-spine", { items: buildTranscript(fullEvents), stream: [fullEvents[0]], fromLog: true, cursor: 2 });
    const release = retainTranscript("m-spine");
    release();
    expect(peekReadyTranscript("m-spine")?.items.some(i => i.kind === "tool")).toBe(true);
    vi.stubGlobal(
      "fetch",
      vi.fn(async () =>
        new Response(
          JSON.stringify({
            profile: "presentation",
            activity: "Working…",
            events: [
              { id: 1, event_id: "u1", sequence: 1, event_type: "user_message", content: "hi", timestamp: "" },
              { id: 5, event_id: "a5", sequence: 5, event_type: "assistant_message", content: "done", timestamp: "" },
            ],
          }),
          { headers: { "Content-Type": "application/json" } },
        ),
      ),
    );
    await refreshPresentationPreview("m-spine");
    expect(peekReadyTranscript("m-spine")).toBeUndefined();
    expect(peekTranscript("m-spine")).toMatchObject({ activity: "Working…", fromLog: true, detailsPending: true });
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

it("adopts an in-flight prefetch on loadTranscript instead of aborting and fetching twice, while immediately firing foreground preview", async () => {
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
  await vi.waitFor(() => expect(peekTranscript("m-adopt")?.detailsPending).toBe(true));
  expect(snapshotFetches).toBe(1);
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
