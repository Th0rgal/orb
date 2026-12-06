import conversationHistoryFixtures from "../../shared/orb-spec/fixtures/conversation-history.json";
import { describe,it,expect } from "vitest";
import { buildTranscript,applyStreamEvent } from "../src/Transcript";
import { hasOpenTranscriptItems, settleTranscriptForStoppedMission, stripGoalCompletionMarkers } from "../src/transcriptModel";
import { storedToStream,heldAfterHistory,type StreamEvent } from "../src/stream";
const ev=(type:string,data:Record<string,unknown>):StreamEvent=>({type,data});
const snap=(content:string)=>ev("text_delta",{content});
const tool=ev("tool_call",{tool_call_id:"a",name:"read"});
const result=ev("tool_result",{tool_call_id:"a",result:"done"});
const final=(content:string,id="final")=>ev("assistant_message",{content,id});
const texts=(items:ReturnType<typeof buildTranscript>)=>items.filter(x=>x.kind==="text");
describe("producer transcript contract",()=>{
 it("updates one cumulative response across tools in replay and live",()=>{
  const events=[snap("Inspect file."),tool,result,snap("Inspect file. Fix guard.")];
  const replay=buildTranscript(events);
  let live=buildTranscript([]);for(const e of events)live=applyStreamEvent(live,e);
  expect(live).toEqual(replay);expect(texts(live)).toHaveLength(1);expect(texts(live)[0].text).toBe("Inspect file. Fix guard.");
  live=applyStreamEvent(live,final("Done."));expect(texts(live)).toMatchObject([{text:"Done.",live:false}]);
 });
 it("keys independent bubbles and uses Unicode scalar offsets for true operations",()=>{
  let items=buildTranscript([ev("text_op",{bubble_id:"one",ops:[{type:"insert",pos:0,text:"A😀B"}]}),tool,ev("text_op",{bubble_id:"two",ops:[{type:"insert",pos:0,text:"Other"}]})]);
  items=applyStreamEvent(items,ev("text_op",{bubble_id:"one",ops:[{type:"replace",range:[1,2],text:"🌙"},{type:"insert",pos:3,text:"!"},{type:"finalize"}]}));
  expect(texts(items)).toMatchObject([{text:"A🌙B!",live:false},{text:"Other",live:true}]);
 });
 it("handles finalization followed by final history without losing genuine repeats",()=>{
  const items=buildTranscript([snap("Same"),tool,ev("text_op",{ops:[{type:"finalize"}]}),final("Same","first"),final("Same","first"),final("Same","second")]);
  expect(texts(items)).toHaveLength(2);expect(texts(items).every(x=>!x.live)).toBe(true);
 });
 it("keeps true deltas, and reconnect snapshot insert replaces the same bubble",()=>{
  const items=buildTranscript([snap("A"),ev("text_delta",{content:"B",mode:"delta"}),tool,ev("text_op",{bubble_id:"text_delta_latest",ops:[{type:"insert",pos:0,text:"AB updated"}]})]);
  expect(texts(items)).toMatchObject([{text:"AB updated"}]);
 });
  it("hides generated remote-job status rows and keeps ordinary Remote job prose",()=>{
    const row=(content:string,metadata?:Record<string,unknown>)=>({id:1,sequence:1,event_type:"assistant_message",content,timestamp:"",metadata});
    expect(storedToStream(row("Remote job e14b14a3-bce7-4d80-8d81-ad7ad239fd82 on node 'dgx-spark' is now running"))).toBeNull();
    expect(storedToStream(row("Dispatched job e14b14a3-bce7-4d80-8d81-ad7ad239fd82 to remote node 'dgx-spark' (grok/grok-4.6; node state: queued)"))).toBeNull();
    expect(storedToStream(row("Remote job scheduling is now fixed on the node."))).toMatchObject({type:"assistant_message",data:{content:"Remote job scheduling is now fixed on the node."}});
    expect(storedToStream(row("Remote job e14b14a3-bce7-4d80-8d81-ad7ad239fd82 on node 'dgx-spark' is now running\nAlso explain the queue."))).toMatchObject({type:"assistant_message"});
    expect(storedToStream(row("Dispatched job scheduling is now documented."))).toMatchObject({type:"assistant_message"});
    expect(storedToStream(row("Remote job scheduling is now fixed.",{kind:"remote_job_status"}))).toBeNull();
  });
  it("hides legacy parallel cancellation requested notices while preserving genuine error events",()=>{
    expect(storedToStream({id:1,sequence:1,event_type:"error",content:"Parallel mission 0f48caee-6c61-4fa7-979f-64277e2889e1 cancellation requested",timestamp:""})).toBeNull();
    expect(storedToStream({id:2,sequence:2,event_type:"error",content:"OpenCode CLI exited with status 1",timestamp:""})).toMatchObject({type:"error",data:{message:"OpenCode CLI exited with status 1"}});
    const items=buildTranscript([
      ev("user_message",{id:"u1",content:"Stop and promote"}),
      ev("error",{message:"Parallel mission 0f48caee-6c61-4fa7-979f-64277e2889e1 cancellation requested",resumable:true}),
      ev("assistant_message",{id:"a1",content:"Mission cancelled",success:false,completion_evidence:{terminal_reason:"cancelled"}}),
    ]);
    expect(items.filter(x=>x.kind==="error"&&x.text.includes("cancellation requested"))).toHaveLength(0);
  });
  it("preserves stored identities and rejects stale sequenced snapshots",()=>{
  const stored=storedToStream({id:7,event_id:"uuid",sequence:12,event_type:"text_delta",content:"Latest",timestamp:""})!;
  expect(stored).toMatchObject({storedId:7,eventId:"uuid",sequence:12});
  const items=buildTranscript([stored,{...snap("Stale"),sequence:11}]);expect(texts(items)[0].text).toBe("Latest");
 });
 it("reconciles held overlap through the final event identity, not text",()=>{
  const history=[snap("Done"),tool,result,final("Done")];
  const held=[snap("Earlier"),result,final("Done"),ev("user_message",{id:"new",content:"Again"}),final("Done","new-final")];
  expect(heldAfterHistory(history,held)).toEqual(held.slice(3));
  let items=buildTranscript(history);for(const e of heldAfterHistory(history,held))items=applyStreamEvent(items,e);
  expect(texts(items)).toHaveLength(2);
 });
 it("coalesces explicitly canonical rows only within the current response",()=>{
  expect(texts(buildTranscript([final("First"),ev("assistant_message",{content:"Canonical",canonical:true})]))).toMatchObject([{text:"Canonical"}]);
  expect(texts(buildTranscript([final("Same","a"),ev("user_message",{content:"Again"}),final("Same","b")]))).toHaveLength(2);
 });
});

import importer from "./fixtures/importer-events.json";
it("replays the supplied 328-event redacted production fixture and updates its live response",()=>{
 const stream=importer.map(row=>storedToStream(row)).filter((x):x is StreamEvent=>!!x);
 let items=buildTranscript(stream);
 const before=items.filter(x=>x.kind==="text").length;
 items=applyStreamEvent(items,ev("tool_call",{tool_call_id:"next",name:"read"}));
 items=applyStreamEvent(items,ev("text_op",{bubble_id:"text_delta_latest",ops:[{type:"replace",range:[0,9999],text:"Updated response after next tool"}]}));
 expect(items.filter(x=>x.kind==="tool")).toHaveLength(163);
 expect(items.filter(x=>x.kind==="text")).toHaveLength(before);
 expect(items.filter(x=>x.kind==="text"&&x.live)).toHaveLength(1);
});

it("keeps distinct canonical bubble IDs and bridges canonical-before-final ordering",()=>{
  const canonical=(bubble_id:string,content:string)=>ev("assistant_message",{canonical:true,bubble_id,content});
  const items=buildTranscript([canonical("one","First"),canonical("two","Second")]);
  expect(texts(items)).toMatchObject([{text:"First"},{text:"Second"}]);
  expect(texts(buildTranscript([canonical("text_delta_latest","Draft"),final("Final")]))).toMatchObject([{text:"Final"}]);
});

import canary from "./fixtures/native-canary-events.json";
it("replays native Grok canary without duplicating final assistant_message + text_delta",()=>{
  const stream=canary.map(row=>storedToStream(row as Parameters<typeof storedToStream>[0])).filter((x):x is StreamEvent=>!!x);
  const replay=buildTranscript(stream);
  let live=buildTranscript([]);for(const e of stream)live=applyStreamEvent(live,e);
  const converse=[...stream].sort((a,b)=>(a.sequence??0)-(b.sequence??0));
  const ordered=buildTranscript(converse);
  const finalText="I'll run `hostname` once and report the result with `ORB_PROD_NATIVE_GROK_OK`.ORB_PROD_NATIVE_GROK_OK\n\n`spark-de79`";
  for(const items of [replay,live,ordered]){
    expect(items.filter(x=>x.kind==="user")).toHaveLength(1);
    expect(items.filter(x=>x.kind==="tool")).toHaveLength(1);
    expect(texts(items).filter(x=>x.text===finalText)).toHaveLength(1);
    expect(texts(items).at(-1)).toMatchObject({text:finalText,live:false});
  }
  expect(texts(buildTranscript([final("Same","a"),ev("user_message",{content:"Again"}),final("Same","b")]))).toHaveLength(2);
});

it("does not reattach a distinct later snapshot to lastFinal in the same user turn",()=>{
  expect(texts(buildTranscript([final("First"),tool,result,snap("Second")]))).toMatchObject([{text:"First",live:false},{text:"Second"}]);
  expect(texts(buildTranscript([final("First"),snap("Second")]))).toMatchObject([{text:"First",live:false},{text:"Second"}]);
  expect(texts(buildTranscript([final("First"),ev("text_delta",{content:" more",mode:"delta"})]))).toMatchObject([{text:"First",live:false},{text:" more"}]);
  expect(texts(buildTranscript([final("Same"),snap("Same")]))).toMatchObject([{text:"Same",live:false}]);
});

it('settles missing tool results at turn end without claiming success',()=>{
 const items=buildTranscript([
  {type:'tool_call',data:{tool_call_id:'fetch',name:'webfetch',args:{url:'https://example.test'}}},
  {type:'assistant_message',data:{content:'Done',success:true}},
 ]);
 const tool=items.find(item=>item.kind==='tool');
 expect(tool).toMatchObject({done:true,unresolved:true});
 const updated=applyStreamEvent(items,{type:'tool_result',data:{tool_call_id:'fetch',result:{error:'403'}}});
 expect(updated.find(item=>item.kind==='tool')).toMatchObject({done:true,unresolved:false,result:{error:'403'}});
});

it("ignores live remote status without finalizing the agent response",()=>{
 const status="Remote job 5f05b38e-b117-41f5-98ea-f94d1700ab62 on node 'dgx-spark' is now running";
 let items=buildTranscript([snap("Je vérifie."),tool]);
 items=applyStreamEvent(items,final(status,"status"));
 expect(texts(items)).toMatchObject([{text:"Je vérifie.",live:true}]);
 expect(items.find(x=>x.kind==="tool")).toMatchObject({done:false});
 items=applyStreamEvent(items,final("Voici le résultat.","answer"));
 expect(texts(items)).toMatchObject([{text:"Voici le résultat.",live:false}]);
 expect(buildTranscript([ev("assistant_message",{content:status,success:false})])[0].kind).toBe("error");
});

it("replays newer revisions of the same stored text snapshot after live progress",()=>{
  const revision=(sequence:number,content:string)=>storedToStream({id:700,event_id:"text_delta_latest",sequence,event_type:"text_delta",content,timestamp:""})!;
  const first=revision(100,"Checking proofs.");
  const latest=revision(104,"Checking proofs. Compilation finished.");
  const history=[first,tool,result,latest];
  expect(texts(buildTranscript(history))).toMatchObject([{text:"Checking proofs. Compilation finished."}]);
  let live=buildTranscript([first,tool,result]);
  live=applyStreamEvent(live,snap("Checking proofs. Compilation finished."));
  expect(texts(buildTranscript(history))).toEqual(texts(live));
  // Retries and older pages cannot roll the text back.
  expect(texts(buildTranscript([...history,latest,first]))).toMatchObject([{text:"Checking proofs. Compilation finished."}]);
});

it("accepts the stored snapshot row reused in the next user turn",()=>{
  const revision=(sequence:number,content:string)=>storedToStream({id:700,event_id:"text_delta_latest",sequence,event_type:"text_delta",content,timestamp:""})!;
  const items=buildTranscript([revision(100,"First"),final("First"),ev("user_message",{id:"follow-up",content:"Continue"}),revision(104,"Second")]);
  expect(texts(items)).toMatchObject([{text:"First",live:false},{text:"Second",live:true}]);
  expect(new Set(texts(items).map(item=>item.key)).size).toBe(2);
});

it('a persisted tool cannot discard an unpersisted native response',()=>{
 const live:StreamEvent={type:'text_op',data:{bubble_id:'antigravity:conversation:turn:1',ops:[{type:'snapshot',revision:1,text:'First update'}]}};
 expect(heldAfterHistory([tool],[live,tool])).toEqual([live]);
 const items=buildTranscript([tool,...heldAfterHistory([tool],[live,tool])]);
 expect(texts(items).map(i=>i.text)).toEqual(['First update']);
});
it('native revisions survive stale replay, tools, canonicalization and the terminal receipt',()=>{
 const bubble='antigravity:conversation:turn:1';
 const snapshot=(revision:number,text:string):StreamEvent=>({type:'text_op',data:{bubble_id:bubble,ops:[{type:'snapshot',revision,text}]}});
 const live=snapshot(2,'First update complete');
 const history=[snapshot(1,'First update'),tool];
 expect(heldAfterHistory(history,[live,tool])).toEqual([live]);
 let items=buildTranscript([...history,...heldAfterHistory(history,[live,tool])]);
 items=applyStreamEvent(items,snapshot(1,'First update'));
 expect(texts(items)[0].text).toBe('First update complete');
 items=applyStreamEvent(items,{type:'assistant_message',data:{canonical:true,bubble_id:bubble,revision:2,content:'First update complete'}});
 items=applyStreamEvent(items,{type:'text_op',data:{bubble_id:'antigravity:conversation:turn:3',ops:[{type:'snapshot',revision:1,text:'Second update'},{type:'finalize'}]}});
 items=applyStreamEvent(items,final('First update completeSecond update'));
 expect(texts(items).map(i=>i.text)).toEqual(['First update complete','Second update']);
 const canonical:StreamEvent={type:'assistant_message',data:{canonical:true,bubble_id:bubble,revision:2,content:'First update complete'}};
 expect(heldAfterHistory([canonical],[live])).toEqual([]);
});
it('a persisted terminal identity confirms unsequenced legacy text but a mutable row ID does not',()=>{
 const terminal={...final('Done','done'),eventId:'done',sequence:20};
 expect(heldAfterHistory([terminal],[snap('Working'),final('Done','done')])).toEqual([]);
 expect(heldAfterHistory([{...snap('Old'),eventId:'text_delta_latest',sequence:1}],[{...snap('New'),eventId:'text_delta_latest',sequence:2}])).toHaveLength(1);
});
it('restores a native bubble before its tool and keeps its DOM identity across replay',()=>{
 const bubble='antigravity:session:turn:1';
 const tool=ev('tool_call',{tool_call_id:'session:2',name:'bash'});
 const text=ev('text_op',{bubble_id:bubble,ops:[{type:'snapshot',revision:1,text:'First'}]});
 const live=buildTranscript([tool,text]);
 const replay=buildTranscript([text,tool]);
 expect(live.map(i=>i.kind)).toEqual(['text','tool']);
 expect(texts(live)[0].key).toEqual(texts(replay)[0].key);
});
it('deduplicates trimmed terminal assistant_message receipt against native antigravity bubble with trailing newlines',()=>{
 const bubble='antigravity:869fd922-78ac-4a06-8994-2bda1baed391:2072';
 const msg='I will wait for the background build task to notify me when it finishes.';
 const items=buildTranscript([
  ev('text_op',{bubble_id:bubble,ops:[{type:'snapshot',revision:1,text:`${msg}\n\n`},{type:'finalize'}]}),
  ev('assistant_message',{canonical:true,bubble_id:bubble,revision:1,content:`${msg}\n\n`}),
  final(msg,'terminal-receipt'),
 ]);
 expect(texts(items)).toHaveLength(1);
 expect(texts(items)[0].text).toBe(`${msg}\n\n`);
});



it("matches mobile canonical conversation fixtures", () => {
 for (const fixture of conversationHistoryFixtures.filter(f => f.history.length === 0)) {
  const events: StreamEvent[] = fixture.events.map(event => ({
   type: event.event_type === "assistant_message_canonical" ? "assistant_message" : event.event_type,
   sequence: event.sequence,
   data: { content: event.content, canonical: event.event_type === "assistant_message_canonical", ...("metadata" in event ? event.metadata : {}) },
  }));
  const displayed = buildTranscript(events).flatMap(item => item.kind === "text" || (item.kind === "user" && !item.queued) ? [item.text] : []);
  expect(displayed, fixture.name).toEqual(fixture.expected);
 }
});

it("strips standalone GOAL_COMPLETE markers from finalized goal answers after follow-ups and paged windows", () => {
 const events: StreamEvent[] = [
  ev("user_message", { content: "Propose a plan and give me a /goal mentioning PLAN.md" }),
  final("Committed PLAN.md.\n```text\n/goal Execute PLAN.md\n```\n\n<!-- GOAL_COMPLETE -->", "a0"),
  ev("user_message", { content: "/goal Test preflight only" }),
  final("Preflight check passed.\n\n<!-- GOAL_COMPLETE -->\n", "a1"),
  ev("user_message", { content: "What is the status?" }),
  final("Already complete.\n```html\n<!-- GOAL_COMPLETE -->\n```", "a2"),
  snap("Streaming...\n<!-- GOAL_COMPLETE -->"),
 ];
 const projected = stripGoalCompletionMarkers(buildTranscript(events));
 const assistantTexts = texts(projected);
 expect(assistantTexts).toHaveLength(4);
 expect(assistantTexts[0].text).toBe("Committed PLAN.md.\n```text\n/goal Execute PLAN.md\n```\n");
 expect(assistantTexts[0].goalMarkedText).toContain("<!-- GOAL_COMPLETE -->");
 expect(assistantTexts[1].text).toBe("Preflight check passed.\n");
 expect(assistantTexts[2].text).toContain("```html\n<!-- GOAL_COMPLETE -->\n```");
 expect(assistantTexts[3].text).toContain("<!-- GOAL_COMPLETE -->");
});

it("closes orphaned running tool calls when mission_status_changed transitions to acknowledged or paused", () => {
 const events: StreamEvent[] = [
  ev("user_message", { content: "Watch PR checks" }),
  ev("tool_call", { tool_call_id: "call-783", name: "run_command", args: { CommandLine: "gh pr checks 2256 --watch" } }),
  ev("mission_status_changed", { status: "acknowledged", mission_id: "099f35d7-d369-4444-a96c-394fd64a5ed0" }),
 ];
 const items = buildTranscript(events);
 const toolRow = items.find(i => i.kind === "tool");
 expect(toolRow).toMatchObject({ kind: "tool", callId: "call-783", done: true, unresolved: true });
 expect(hasOpenTranscriptItems(items)).toBe(false);
});

it("detects open transcript items and settles them for stopped missions without mutating settled lists", () => {
 const open = buildTranscript([
  ev("user_message", { content: "Build core" }),
  final("Opened PR #2252", "a1"),
  ev("tool_call", { tool_call_id: "call-738", name: "run_command", args: { CommandLine: "lake build orb-core" } }),
 ]);
 expect(hasOpenTranscriptItems(open)).toBe(true);
 const settled = settleTranscriptForStoppedMission(open);
 expect(hasOpenTranscriptItems(settled)).toBe(false);
 expect(settled.find(i => i.kind === "tool")).toMatchObject({ done: true, unresolved: true });
 // Calling settle on an already-settled list preserves array identity.
 expect(settleTranscriptForStoppedMission(settled)).toBe(settled);
});

it("deduplicates back-to-back identical final assistant_message events in the same turn while keeping separate turns independent", () => {
 const events: StreamEvent[] = [
  ev("user_message", { content: "did you commit push and merge?" }),
  final("Yes — everything was committed and pushed.", "d4be3d05-67e4-4b2d-98eb-3a490af0523d", 25849),
  final("Yes — everything was committed and pushed.", "93686622-8594-4d5d-8c21-da1677d4c09e", 25850),
  ev("user_message", { content: "confirm again" }),
  final("Yes — everything was committed and pushed.", "b1111111-2222-3333-4444-555555555555", 25852),
 ];
 const assistantTexts = texts(buildTranscript(events));
 expect(assistantTexts).toHaveLength(2);
 expect(assistantTexts[0].eventId).toBe("93686622-8594-4d5d-8c21-da1677d4c09e");
 expect(assistantTexts[1].eventId).toBe("b1111111-2222-3333-4444-555555555555");
});

it("updates a pending managed_machine_expired notice in place when managed_machine_expiry_cleaned settles", () => {
 const events: StreamEvent[] = [
  ev("user_message", { content: "Update nixos" }),
  final("Provisioned Boat VM and waiting on worker.", "a1", 846),
  ev("error", {
   id: "managed-ttl:eee8ca84:1:1796502269:managed_machine_expired",
   code: "managed_machine_expired",
   machine_id: "eee8ca84",
   expires_at_sec: 1796502269,
   message: "Managed VM orb-managed-d49e6bf9-1a5 reached its TTL. Running work can no longer continue on this lease; provider cleanup is being verified.",
  }, 850),
  ev("system", {
   id: "managed-ttl:eee8ca84:1:1796502269:managed_machine_expiry_cleaned",
   code: "managed_machine_expiry_cleaned",
   machine_id: "eee8ca84",
   expires_at_sec: 1796502269,
   message: "Expired VM orb-managed-d49e6bf9-1a5 was already stopped at the provider. Its nonbilling archived disk was retained for recovery.",
  }, 851),
 ];
 const errs = buildTranscript(events).filter((i): i is Extract<StreamItem, { kind: "error" }> => i.kind === "error");
 expect(errs).toHaveLength(1);
 expect(errs[0].title).toBe("Managed VM lease closed");
 expect(errs[0].text).toContain("Its nonbilling archived disk was retained for recovery.");
 expect(errs[0].text).not.toContain("provider cleanup is being verified");
});


