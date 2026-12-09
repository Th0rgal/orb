import { test } from "node:test";
import assert from "node:assert/strict";
import { compactionAction, contextTokens, COMPACTION_PAUSE } from "./guard.mjs";
import openCodeV1, {boundRetainedTail} from "./opencode-v1.mjs";
import pi from "./pi.mjs";

const summary = {kind: "summary"};
const rebuilt = {kind: "rebuild"};
const usage = tokens => ({kind: "ordinary", tokens});
test("Carbon incident: a cheap summary/request with missing usage never rearms another summary", () => {
  const action = records => compactionAction(records, 200_000, 32_000);
  assert.equal(action([usage(226489)]), "summarize");
  assert.equal(action([usage(226489), summary, usage(229194)]), "rebuild");
  assert.equal(action([summary, rebuilt, usage(0), usage(231542)]), "pause");
  assert.equal(action([rebuilt, usage(42000), usage(231542)]), "summarize");
  assert.equal(contextTokens(226489,25400,618,199575,0), 226489);
  assert.equal(contextTokens(0,25400,618,199575,0), 225593);
});

test("v1 retains the saved summary, pending and latest tools, and new work without deleting history", () => {
  const msg = (id, parts, extra={}) => ({info:{id,...extra}, parts});
  const old = msg("a", [{type:"text",text:"x".repeat(20000)}]);
  const pending = msg("b", [{type:"tool",state:{status:"running"}}]);
  const completed = msg("c", [{type:"tool",state:{status:"completed",output:"test result"}}]);
  const saved = msg("z", [], {role:"assistant", summary:true, finish:"stop", parentID:"m"});
  const newer = msg("zz", [{type:"text",text:"continue"}]);
  const rows = [saved, old, pending, completed, newer];
  boundRetainedTail(rows);
  assert.deepEqual(rows,[saved,pending,completed,newer]);
});

test("v1 durable receipts block another automatic summary; manual compaction remains available", async () => {
  const model = {providerID:"builtin",modelID:"infistar/gemini-4-carbon"};
  const cfg = process.env.OPENCODE_CONFIG_CONTENT;
  process.env.OPENCODE_CONFIG_CONTENT = JSON.stringify({provider:{builtin:{models:{[model.modelID]:{limit:{context:200000,output:32000}}}}}});
  try {
    const rows = [
      {info:{role:"assistant",summary:true,finish:"stop",...model},parts:[]},
      {info:{role:"assistant",finish:"tool-calls",tokens:{total:226489},...model},parts:[]},
      {info:{role:"user",model},parts:[{type:"compaction",auto:true}]},
    ];
    const hooks = await openCodeV1({client:{session:{messages: async () => ({data:rows})}}});
    const invoke = () => hooks["experimental.session.compacting"]({sessionID:"test"});
    await assert.rejects(invoke, {message:COMPACTION_PAUSE});
    rows.push({ info: { role: "user", model }, parts: [{ type: "text", text: "Continue" }] });
    await assert.rejects(invoke, {message:COMPACTION_PAUSE});
    const cursors = [];
    const paged = await openCodeV1({client:{session:{messages: async ({query}) => {
      cursors.push(query.before);
      if (query.before === "older") return {data:rows.slice(0,3)};
      return {data:rows.slice(3),response:{headers:new Headers({"X-Next-Cursor":"older"})}};
    }}}});
    await assert.rejects(() => paged["experimental.session.compacting"]({sessionID:"test"}), {message:COMPACTION_PAUSE});
    assert.deepEqual(cursors,[undefined,"older"]);
    rows[2].parts[0].auto = false;
    await invoke();
  } finally { if (cfg===undefined) delete process.env.OPENCODE_CONFIG_CONTENT; else process.env.OPENCODE_CONFIG_CONTENT=cfg; }
});

test("Pi reuses the saved summary and preserves a tool result across the compact boundary", async () => {
  let hook;
  pi({on(_event,handler){hook=handler;}});
  const message = (id, m) => ({id,type:"message",message:m});
  const toolCall = message("a",{role:"assistant",provider:"orb",model:"carbon",content:[{type:"toolCall",id:"tool1"}]});
  const checkpoint = {type:"compaction",id:"b",summary:"Existing summary"};
  const result = message("c",{role:"toolResult",toolCallId:"tool1"});
  const request = message("d",{role:"assistant",model:"carbon",provider:"orb",stopReason:"toolUse",usage:{totalTokens:226489}});
  const events=[];
  const ctx={model:{provider:"orb",id:"carbon",contextWindow:200000},ui:{notify:t=>events.push(t)},abort:()=>events.push("aborted")};
  const e={reason:"threshold",branchEntries:[toolCall,checkpoint,result,request],preparation:{tokensBefore:226489,settings:{reserveTokens:32000}}};
  const recovery=await hook(e,ctx);
  assert.equal(recovery.compaction.firstKeptEntryId,"a");
  assert.equal(recovery.compaction.summary,checkpoint.summary);
  e.branchEntries.push({...recovery.compaction,type:"compaction",id:"e"},request);
  assert.deepEqual(await hook(e,ctx),{cancel:true});
  assert.deepEqual(events,[COMPACTION_PAUSE,"aborted"]);
  assert.equal(await hook({...e,reason:"manual"},ctx),undefined);
});
