import { describe,it,expect } from "vitest";
import { initialPrompt,withInitialPrompt,missionDestination,missionPhase,launchError,launchRefusal,dockModelLabel } from "../src/missionLaunch";
import { isSettingsIdle as missionSettingsIdle } from "../src/missionStatus";
import { missionAssignedNode, missionNode } from "../src/machines/nodes";
import { ApiError,type Mission } from "../src/api";
import { buildTranscript } from "../src/Transcript";
const mission=(extra:Partial<Mission>={}):Mission=>({id:"m",title:null,status:"interrupted",history:[],created_at:"",updated_at:"",...extra});
describe("mission launch projection",()=>{
 it("restores an explicitly placed mission on a fresh client after its job ends", () => {
   const closed = mission({ id: "ben-closed", placement_kind: "managed", tags: ["pr-writer", "remote-node:ashur"] });
   expect(missionDestination(closed)).toBe("ashur");
   expect(missionAssignedNode(closed)).toBe("ashur");
   expect(missionNode({ tags: ["remote_node:uruk"] })).toBe("uruk");
   expect(missionNode({ ...closed, remote_node_id: "nippur" })).toBe("nippur");
   expect(missionNode({ ...closed, remote_job: { node_id: "babylon" } })).toBe("babylon");
   expect(missionNode({ ...closed, machine_transfer: {destination: {kind: "core"}} })).toBeUndefined();
   expect(missionNode({ ...closed, placement_kind: "client" })).toBeUndefined();
   for (const target of ["auto", "auto:pool", "auto-managed:boat:small", "local", "client", "core"]) {
     expect(missionAssignedNode({ tags: [`remote-node:${target}`] })).toBeUndefined();
   }
 });
 it("recovers persisted goal when empty history never recorded the initial user event",()=>{
  const m=mission({goal_mode:true,goal_objective:"Check the guard",terminal_reason:"orphan_no_runner"});
  expect(initialPrompt(m)).toBe("/goal Check the guard");expect(withInitialPrompt([],m)).toMatchObject([{kind:"user",text:"/goal Check the guard"}]);
  expect(missionPhase(m,false)).toMatchObject({label:"Interrupted",moving:false,failed:true});
 });
 it("replaces only the optimistic initial turn, preserving real repeated messages",()=>{
  const receipt={prompt:"Hello",nodeId:"dgx-spark",destination:"DGX Spark"};
  expect(withInitialPrompt([],mission(),receipt)).toHaveLength(1);
  const events=buildTranscript([{type:"user_message",data:{id:"a",content:"Hello"}},{type:"user_message",data:{id:"b",content:"Hello"}}]);
  const reconciled=withInitialPrompt(events,mission(),receipt);
  expect(reconciled).toHaveLength(2);
  expect(reconciled[0].key).toBe(withInitialPrompt([],mission(),receipt)[0].key);
  expect(reconciled[1]).toBe(events[1]);
  expect(missionDestination(mission({workspace_name:"host"}),receipt)).toBe("DGX Spark");
 });
 it.each(["pending","resuming","interrupted","failed","completed"])("renders honest %s status without text",status=>{
  const phase=missionPhase(mission({status}),false);expect(phase.label).toBeTruthy();expect(phase.detail).toBeTruthy();expect(phase.moving).toBe(["pending","resuming"].includes(status));
 });
 it.each(["completed","awaiting_user"])("presents pending wake-up instead of %s completion",status=>{
  const m=mission({status,continuation:{count:1,items:[{id:"wake",state:"scheduled",trigger:"time",next_at:"2026-11-13T08:00:00Z"}]}});
  const phase=missionPhase(m,true);
  expect(phase.label).toContain("Wake-up scheduled for");
  expect(phase).toMatchObject({moving:false});
  expect(phase.detail).toContain("will resume");
 });
 it.each(["completed","awaiting_user","active"])("presents background work without startup animation after %s turn ends",status=>{
  const m=mission({status,live_children_count:2,remote_job:{phase:"finished",node_state:"succeeded",exit_code:0}});
  expect(missionPhase(m,true)).toMatchObject({label:"2 child agents running",moving:false});
 });
 it("presents generic background work label when status is waiting_background without child count",()=>{
  const m=mission({status:"waiting_background",remote_job:{phase:"finished",node_state:"succeeded",exit_code:0}});
  expect(missionPhase(m,true)).toMatchObject({label:"Background work running",moving:false});
 });
 it("explains an older server that requires a remote command",()=>{
  expect(launchError(new ApiError(400,"remote_command is required when remote_node_id is set"))).toContain("does not support structured remote launches");
 });
 it("treats parked statuses as settings-idle and live turns as not",()=>{
  expect(missionSettingsIdle("awaiting_user")).toBe(true);
  expect(missionSettingsIdle("interrupted")).toBe(true);
  expect(missionSettingsIdle("active")).toBe(false);
  expect(missionSettingsIdle("pending")).toBe(false);
 });
 it("drops a repeated harness prefix from the dock model label",()=>{
  expect(dockModelLabel("Grok","Grok 4.6")).toBe("4.6");
  expect(dockModelLabel("Claude Code","Fable 5.1")).toBe("Fable 5.1");
 });
});


it.each(["observed", "unobserved", "lease_only", "submit_ambiguous"])("remote %s never infers running from Active or old transcript output", phase => {
 const m=mission({status:"active",remote_job:{job_id:"job",node_id:"dgx-spark",phase},execution:{state:"waiting_remote_job"}});
 expect(missionPhase(m,true).label).not.toBe("Running");
 expect(missionDestination(m)).toBe("DGX Spark");
});
it("uses node evidence for queued/running and preserves terminal failures",()=>{
 const m=mission({status:"active",remote_job:{job_id:"job",node_id:"dgx-spark",phase:"observed",node_state:"queued"}});
 expect(missionPhase(m,true).label).toBe("Queued");
 m.remote_job!.node_state="running";
 expect(missionPhase(m,false).label).toBe("Running");
 m.remote_job!.exit_code=1;
 expect(missionPhase(m,true)).toMatchObject({label:"Remote job stopped",failed:true,moving:false});
 m.status="failed";m.remote_job!.terminal_reason="orphan_no_runner";
 expect(missionPhase(m,true)).toMatchObject({label:"Failed",detail:"The backend could not find an active runner."});
 m.status="interrupted";m.remote_job!.terminal_reason="operator_cancelled_detached_run";
 expect(missionPhase(m,true)).toMatchObject({label:"Interrupted",detail:"The run was stopped. Send a follow-up or click Resume to continue."});
});

import { remoteGoalPreflight, remoteLaunchPreflight, remoteHarnessSupport, remoteHarnessNeedsProxy, remoteLaunchUnconfirmed, TYPED_LAUNCH_UNSUPPORTED } from "../src/missionLaunch";
import type { RemoteNodesResponse, RemoteLaunchCapability } from "../src/api";
const node={id:"dgx-spark",base_url:"",token_env:"",status:"online",labels:[],version:null,capacity_total:null,capacity_available:null,active_jobs:null,queued_jobs:null,last_seen:null,error:null,cordoned:false};
const fleet=(remote_launch?:RemoteLaunchCapability|null,extra:Partial<RemoteNodesResponse>={}):RemoteNodesResponse=>({enabled:true,nodes:[node],...(remote_launch===undefined?{}:{remote_launch}),...extra});
const typed:RemoteLaunchCapability={typed:true,harnesses:["claudecode","opencode"],raw_command:true,proxy_url_configured:true};
const names=(id:string)=>({claudecode:"Claude Code",opencode:"OpenCode",grok:"Grok"} as Record<string,string>)[id]??id;
describe("remote launch preflight follows the server-advertised capability",()=>{
 it("uses the advertised Goal harnesses when submitting a typed command",()=>{
  const remote = fleet({...typed,goal_harnesses:["antigravity","codex"]});
  expect(remoteGoalPreflight(remote,node.id,"antigravity")).toBeNull();
  expect(remoteGoalPreflight(remote,node.id,"codex")).toBeNull();
  expect(remoteGoalPreflight(remote,node.id,"opencode")).toContain("remove /goal");
  expect(remoteGoalPreflight(remote,node.id,"opencode")).not.toContain("Choose OpenCode");
 });
 it("requires the model proxy for advertised remote Codex",()=>{
  const codex={...typed,harnesses:["codex"],proxy_url_configured:false};
  expect(remoteLaunchPreflight(fleet(codex),"dgx-spark",{backend:"codex",model:"gpt-6-astra"})).toContain("model proxy");
  expect(remoteLaunchPreflight(fleet({...codex,proxy_url_configured:true}),"dgx-spark",{backend:"codex",model:"gpt-6-astra"})).toBeNull();
 });
 it("refuses a harness the server has not confirmed and names what it does run",()=>{
  const refusal=remoteLaunchPreflight(fleet(typed),"dgx-spark",{backend:"grok",model:"grok-4.6"},names);
  expect(refusal).toContain("Remote launch for grok (grok-4.6) is not supported on dgx-spark");
  expect(refusal).toContain("Claude Code, OpenCode");expect(refusal).toContain("no mission was submitted");
  expect(remoteLaunchPreflight(fleet(typed),"dgx-spark",{backend:"claudecode",model:"claude-sonnet-4-6"},names)).toBeNull();
 });
 it("accepts grok only once the server advertises it, with nothing hardcoded",()=>{
  const withGrok={...typed,harnesses:[...typed.harnesses!,"grok"]};
  expect(remoteLaunchPreflight(fleet(withGrok),"dgx-spark",{backend:"grok",model:"grok-4.6"},names)).toBeNull();
  expect(remoteHarnessSupport(withGrok,"grok")).toBe("supported");expect(remoteHarnessSupport(typed,"grok")).toBe("unsupported");
  expect(remoteLaunchPreflight(fleet({...typed,harnesses:[]}),"dgx-spark",{backend:"claudecode",model:"m"},names)).toContain("has not enabled any harness");
 });
 it("treats a missing or untyped capability as an older backend and refuses before POST",()=>{
  expect(remoteLaunchPreflight(fleet(),"dgx-spark",{backend:"claudecode",model:"m"})).toBe(TYPED_LAUNCH_UNSUPPORTED);
  expect(remoteLaunchPreflight(fleet(null),"dgx-spark",{backend:"claudecode",model:"m"})).toBe(TYPED_LAUNCH_UNSUPPORTED);
  expect(remoteLaunchPreflight(fleet({typed:false,harnesses:["claudecode"]}),"dgx-spark",{backend:"claudecode",model:"m"})).toBe(TYPED_LAUNCH_UNSUPPORTED);
  expect(remoteHarnessSupport(undefined,"claudecode")).toBe("unknown");expect(remoteHarnessSupport({typed:true},"claudecode")).toBe("unknown");
 });
 it("proxy_url_configured=false blocks only Claude Code/OpenCode, never native Grok OAuth",()=>{
   const noProxy={...typed,harnesses:["claudecode","opencode","grok"],proxy_url_configured:false};
   const claude=remoteLaunchPreflight(fleet(noProxy),"dgx-spark",{backend:"claudecode",model:"m"});
   expect(claude).toContain("cannot reach this backend's model proxy");
   expect(claude).not.toContain("SANDBOXED_PUBLIC_URL");
   expect(remoteLaunchPreflight(fleet(noProxy),"dgx-spark",{backend:"opencode",model:"m"})).toContain("model proxy");
   expect(remoteLaunchPreflight(fleet(noProxy),"dgx-spark",{backend:"grok",model:"grok-4.6"})).toBeNull();
   expect(remoteHarnessNeedsProxy(noProxy,"grok")).toBe(false);
   expect(remoteHarnessNeedsProxy(noProxy,"claudecode")).toBe(true);
   const listed={...noProxy,requires_proxy_harnesses:["grok"]};
   expect(remoteLaunchPreflight(fleet(listed),"dgx-spark",{backend:"grok",model:"grok-4.6"})).toContain("model proxy");
   expect(remoteLaunchPreflight(fleet(listed),"dgx-spark",{backend:"claudecode",model:"m"})).toBeNull();
  });
  it("refuses when the node is unavailable",()=>{
   expect(remoteLaunchPreflight(fleet(typed,{enabled:false}),"dgx-spark",{backend:"claudecode",model:"m"})).toContain("DGX Spark is unavailable");
  expect(remoteLaunchPreflight(fleet(typed,{nodes:[{...node,status:"offline"}]}),"dgx-spark",{backend:"claudecode",model:"m"})).toContain("unavailable");
  expect(remoteLaunchPreflight(fleet(typed,{nodes:[{...node,cordoned:true}]}),"dgx-spark",{backend:"claudecode",model:"m"})).toContain("unavailable");
  expect(remoteLaunchPreflight(fleet(typed),"other",{backend:"claudecode",model:"m"})).toContain("other is unavailable");
 });
 it("explains a failed capability read instead of guessing",()=>{
  expect(remoteLaunchUnconfirmed("dgx-spark",new Error("503 fleet unavailable"))).toBe("Could not confirm remote launch support on DGX Spark: 503 fleet unavailable. Your draft and selection are kept; no mission was submitted.");
 });
 it("keeps the persisted goal fallback for empty-history missions",()=>{
  const m=mission({goal_mode:true,goal_objective:"Original saved objective",history:[]});
  expect(initialPrompt(m)).toBe("/goal Original saved objective");
 });
});

 it("allows the explicitly selected administration profile while ordinary cordons stay unavailable",()=>{
 const admin={...node,id:"dgx-spark-admin",cordoned:true,labels:["administration","manual-only"]};
 const pick={backend:"claudecode",model:"claude-opus-5-5"};
 expect(remoteLaunchPreflight(fleet(typed,{nodes:[admin]}),admin.id,pick)).toBeNull();
 for(const unavailable of [{...admin,labels:[]},{...admin,status:"offline"},{...node,cordoned:true}]) {
 expect(remoteLaunchPreflight(fleet(typed,{nodes:[unavailable]}),unavailable.id,pick)).toContain("unavailable");
 }
 });
it('preserves the draft turn identity when the server allocates the mission id',()=>{
 const receipt={prompt:'Launch',messageKey:'draft:stable',nodeId:'local',destination:'This computer'};
 const draft=withInitialPrompt([],null,receipt);
 const accepted=withInitialPrompt(buildTranscript([{type:'user_message',data:{id:'server-message',content:'Launch'}}]),mission({id:'server-mission'}),receipt);
 expect(accepted[0].key).toBe(draft[0].key);
 expect(accepted).toHaveLength(1);
});
it('optimistically seeds multi-turn mission.history while awaiting the event log snapshot',()=>{
 const m=mission({
  id:'yukon',
  history:[
   {role:'user',content:'First prompt'},
   {role:'assistant',content:'First reply'},
   {role:'user',content:'Latest prompt'},
   {role:'assistant',content:'Latest reply'},
  ],
 });
 const seeded=withInitialPrompt([],m,undefined,true);
 expect(seeded.map(i=>`${i.kind}:${'text' in i?i.text:''}`)).toEqual([
  'user:First prompt',
  'text:First reply',
  'user:Latest prompt',
  'text:Latest reply',
 ]);
 // Once awaiting is false and canonical events have arrived, only canonical items are returned
 const canonical=withInitialPrompt(buildTranscript([
  {type:'user_message',data:{id:'u1',content:'First prompt'}},
  {type:'assistant_message',data:{id:'a1',content:'First reply'}},
  {type:'user_message',data:{id:'u2',content:'Latest prompt'}},
  {type:'assistant_message',data:{id:'a2',content:'Latest reply'}},
 ]),m,undefined,false);
 expect(canonical.map(i=>`${i.kind}:${'text' in i?i.text:''}`)).toEqual([
  'user:First prompt',
  'text:First reply',
  'user:Latest prompt',
  'text:Latest reply',
 ]);
});


it("preserves the remote job while reconnecting and exposes actionable failures", () => {
 const reconnecting = mission({status:"active",remote_job:{job_id:"same-job",node_id:"ashur",phase:"reconnecting",node_state:"running"}});
 expect(missionPhase(reconnecting,true)).toMatchObject({label:"Reconnecting",moving:true});
 for(const [terminal_reason,label] of [["remote_auth_required","Reconnect required"],["remote_grok_auth_required","Reconnect required"],["remote_provider_policy","Blocked by provider"],["remote_configuration","Setup required"]]) {
  expect(missionPhase(mission({status:"failed",terminal_reason}),false)).toMatchObject({label,failed:true,moving:false});
 }
 const retry = mission({status:"interrupted",terminal_reason:"usage_limit_wait",recovery:{kind:"transient",reason:"Inference connection interrupted",resume_at:"2026-10-10T12:01:00Z",attempt:1,max_attempts:12}});
 expect(missionPhase(retry,false).detail).toContain("attempt 1/12");
});
it("keeps the last remote node between two jobs instead of showing the host workspace", () => {
  const job = {node_id:"dgx-spark-admin",node_state:"running"} as Mission["remote_job"];
  const running = missionDestination(mission({id:"between-jobs",status:"active",workspace_name:"host",remote_job:job}));
  expect(running).not.toBe("host");
  expect(missionDestination(mission({id:"between-jobs",status:"active",workspace_name:"host",remote_job:null}))).toBe(running);
  expect(missionDestination(mission({id:"never-remote",workspace_name:"host"}))).toBe("host");
  expect(missionDestination(mission({id:"core-monitor",workspace_name:null}))).toBe("Core");
});
it("refuses launches onto a node quarantined for the selected harness while allowing unaffected harnesses", () => {
  const cap: RemoteLaunchCapability = { typed: true, harnesses: ["antigravity", "codex"], raw_command: true, proxy_url_configured: true };
  const f = fleet(cap, { nodes: [{ ...node, id: "nimrud", quarantined_harnesses: ["antigravity"] }] });
  const msg = remoteLaunchPreflight(f, "nimrud", { backend: "antigravity", model: "agy-model" }, id => id === "antigravity" ? "Antigravity" : id);
  expect(msg).toContain("Antigravity is temporarily unavailable");
  expect(msg).toContain("draft is kept");
  expect(remoteLaunchPreflight(f, "nimrud", { backend: "codex", model: "gpt-6" })).toBeNull();
});

import { missionActivity, presentedStatus, remoteJobFailed } from "../src/missionStatus";
import { destinationStartupOutcome } from "../src/ForkMission";
import { localHistoryToStreamEvents, mergeIncomingMission } from "../src/mission/MissionView";

describe("neutral remote_job completion tags and stale poll reconciliation", () => {
  it.each(["remote_node_job", "remote_job_succeeded", "remote_goal_complete", "remote_goal_continuation", "superseded", "idle_wait_exhausted"])(
    "treats neutral terminal_reason %s on a succeeded remote job as finished, never failed",
    (terminal_reason) => {
      const m = mission({
        status: "active",
        remote_job: {
          job_id: "job-1",
          node_id: "ashur",
          phase: "finished",
          node_state: "succeeded",
          exit_code: 0,
          terminal_reason,
        },
      });
      expect(remoteJobFailed(m.remote_job)).toBe(false);
      const phase = missionPhase(m, true);
      expect(phase).toMatchObject({ label: "Remote job finished", moving: false });
      expect(Boolean(phase.failed)).toBe(false);
      expect(missionActivity(m)).toEqual({ working: false, reason: "idle" });
      expect(presentedStatus(m)).toBe("completed");
      expect(destinationStartupOutcome(m)).toBe("pending");
      expect(destinationStartupOutcome({ ...m, status: "completed" })).toBe("running");
    },
  );

  it("keeps a completed remote goal green even when remote_job carries remote_goal_complete", () => {
    const m = mission({
      status: "completed",
      terminal_reason: "remote_goal_complete",
      remote_job: {
        job_id: "job-goal",
        node_id: "nippur",
        phase: "finished",
        node_state: "succeeded",
        exit_code: 0,
        terminal_reason: "remote_goal_complete",
      },
    });
    expect(remoteJobFailed(m.remote_job)).toBe(false);
    expect(missionActivity(m)).toEqual({ working: false, reason: "idle" });
    expect(presentedStatus(m)).toBe("completed");
  });

  it("prevents a lagging active poll from reverting a settled mission back to active", () => {
    const settled = mission({
      id: "6b4ff957-2d94-4fcf-bc89-59e07557a186",
      status: "completed",
      updated_at: "2026-11-06T08:47:10.000Z",
      remote_job: {
        job_id: "job-1",
        node_id: "ashur",
        phase: "finished",
        node_state: "succeeded",
        exit_code: 0,
        terminal_reason: "remote_node_job",
      },
    });
    // Case 1: older updated_at snapshot from listMissions
    const olderActive = mission({
      ...settled,
      status: "active",
      updated_at: "2026-11-06T08:47:05.000Z",
    });
    expect(mergeIncomingMission(settled, olderActive).status).toBe("completed");

    // Case 2: equal updated_at (e.g. SSE mission_status_changed settled status before updated_at advanced)
    // while incoming poll still carries status="active" with an already-ended remote_job.
    const sameTsLaggingActive = mission({
      ...settled,
      status: "active",
      updated_at: "2026-11-06T08:47:10.000Z",
    });
    expect(mergeIncomingMission(settled, sameTsLaggingActive).status).toBe("completed");

    // Case 3: a genuinely new turn with a live remote_job DOES transition back to active.
    const nextTurnActive = mission({
      ...settled,
      status: "active",
      updated_at: "2026-11-06T08:48:00.000Z",
      remote_job: {
        job_id: "job-2",
        node_id: "ashur",
        phase: "observed",
        node_state: "running",
      },
    });
    expect(mergeIncomingMission(settled, nextTurnActive).status).toBe("active");
  });

  it("clears stale local_sync_pending and local_sync_error flags when Core returns the synchronized mission", () => {
    const pendingLocal = mission({
      id: "6b4ff957-2d94-4fcf-bc89-59e07557a186",
      status: "active",
      updated_at: "2026-11-11T20:00:00.000Z",
      local_sync_pending: true,
      local_sync_error: "Core synchronization returned HTTP 503",
    });
    const syncedRemote = mission({
      id: pendingLocal.id,
      status: "awaiting_user",
      updated_at: "2026-11-11T20:00:05.000Z",
    });
    const merged = mergeIncomingMission(pendingLocal, syncedRemote);
    expect(merged.local_sync_pending).toBe(false);
    expect(merged.local_sync_local_only).toBe(false);
    expect(merged.local_sync_error).toBeNull();
  });

  it("preserves queued message identities in local history replay to prevent duplicate user bubbles", () => {
    const events = localHistoryToStreamEvents(
      "m-local",
      [
        { role: "user", content: "Initial prompt" },
        { role: "assistant", content: "First answer" },
        { id: "msg-2", role: "user", content: "Follow-up with stored id" },
        { role: "user", content: "Legacy journal entry without id" },
      ],
      [
        { id: "msg-2", text: "Follow-up with stored id" },
        { id: "msg-3", text: "Legacy journal entry without id" },
      ],
    );
    expect(events).toEqual([
      { type: "user_message", data: { id: "local:m-local:0", content: "Initial prompt" } },
      { type: "assistant_message", data: { id: "local:m-local:1", content: "First answer" } },
      { type: "user_message", data: { id: "msg-2", content: "Follow-up with stored id" } },
      { type: "user_message", data: { id: "msg-3", content: "Legacy journal entry without id" } },
    ]);
  });
});

describe("a launch Core refuses for a cause that clears by itself", () => {
  const explained = "AirVPN still lists an earlier connection of this account's VPN device, and no other Antigravity account can take this request. Nothing was started. Try again in about 3 minutes.";
  it("shows Core's own explanation instead of the raw error body", () => {
    const body = JSON.stringify({ error: "antigravity_vpn_unavailable:airvpn_device_in_use", message: explained, retry_after_secs: 180 });
    const refusal = launchRefusal(new ApiError(409, body));
    expect(refusal.kind).toBe("other");
    expect(refusal.message).toBe(`${explained} Your draft is kept.`);
    // A refusal that names a wait is not one of the typed 409 conflicts.
    expect(new ApiError(409, body).conflictCode).toBeUndefined();
  });
  it("keeps the plain body of any other refusal", () => {
    const body = JSON.stringify({ error: "antigravity_vpn_unavailable:vpn_profile_unavailable" });
    expect(launchRefusal(new ApiError(409, body)).message).toBe(body);
    expect(launchRefusal(new ApiError(502, JSON.stringify({ error: "x", message: "m" }))).message).toContain('"error":"x"');
  });
});

it("shows a timed Antigravity retry without offering manual recovery", () => {
  const wait = mission({status:"awaiting_user",terminal_reason:"antigravity_quota_wait",
    continuation:{count:1,items:[{id:"wake",state:"scheduled",trigger:"time",reason:"Waiting for Antigravity quota",next_at:"2030-10-30T13:30:00Z"}]}});
  expect(missionPhase(wait,true)).toMatchObject({label:"Retry scheduled",moving:false,detail:expect.stringContaining("Waiting for Antigravity quota · retry scheduled for")});
  expect(missionPhase({...wait,status:"active"},true).label).not.toBe("Retry scheduled");
});

it("asks for manual review only for a typed Codex process interruption", () => {
  const crash = mission({status:"blocked",terminal_reason:"codex_exit_101",status_message:"raw output"});
  expect(missionPhase(crash,true).detail).toContain("Review the last actions before resuming");
  expect(missionPhase(mission({status_message:"subprocess exit 101"}),true).detail).toBe("subprocess exit 101");
});
