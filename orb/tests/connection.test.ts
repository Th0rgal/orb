import { afterEach, expect, it, vi } from "vitest";
import { sendMissionMessage, createMission, listProjects, api, clearConnection, connectionVersion, getJwt, isConnected, setConnection } from "../src/api";

afterEach(() => { clearConnection(); vi.unstubAllGlobals(); });

it("concurrent unauthorized responses disconnect once", async () => {
  setConnection("http://old.test", "old-token");
  const version = connectionVersion();
  vi.stubGlobal("fetch", vi.fn(async () => new Response(null, { status: 401 })));
  await Promise.allSettled([api("/first"), api("/second")]);
  expect(isConnected()).toBe(false);
  expect(connectionVersion()).toBe(version + 1);
  clearConnection();
  expect(connectionVersion()).toBe(version + 1);
});

it.each([200, 503])("keeps the Core session after a provider 401 and identity status %s", async status => {
  setConnection("http://core.test", "member-token");
  const fetcher = vi.fn(async (url: string) => url.endsWith("/api/auth/me")
    ? Response.json({}, { status })
    : new Response("Provider sign-in required", { status: 401 }));
  vi.stubGlobal("fetch", fetcher);
  await expect(api("/api/providers/antigravity-models")).rejects.toThrow("Provider sign-in required");
  expect(fetcher.mock.calls.map(([url]) => new URL(url).pathname)).toEqual([
    "/api/providers/antigravity-models", "/api/auth/me",
  ]);
  expect(getJwt()).toBe("member-token");
  expect(isConnected()).toBe(true);
});

it("a previous connection's delayed 401 cannot log out the new connection", async () => {
  setConnection("http://old.test", "old-token");
  let respond!: (response: Response) => void;
  vi.stubGlobal("fetch", vi.fn(() => new Promise<Response>(resolve => { respond = resolve; })));
  const pending = api("/crons");
  setConnection("http://new.test", "new-token");
  const version = connectionVersion();
  respond(new Response(null, { status: 401 }));
  await expect(pending).rejects.toThrow("401");
  expect(isConnected()).toBe(true);
  expect(getJwt()).toBe("new-token");
  expect(connectionVersion()).toBe(version);
});


it.each(["grok", "codex", "gemini", "unknown", undefined])("sends remote %s exactly as selected: harness support is server-advertised, not hardcoded here", async backend => {
  // The pre-POST refusal lives in remoteLaunchPreflight (launch.test.ts) and
  // reads GET /api/remote-nodes; createMission itself must never carry a
  // client-side harness list that would reject grok once the server allows it.
  const fetcher = vi.fn(async () => new Response(`REMOTE_HARNESS_UNSUPPORTED: backend '${backend}' cannot run on remote nodes`, {status:400}));
  vi.stubGlobal("fetch", fetcher);
  const body = {remote_node_id:"dgx-spark",backend,model_override:"chosen-model",prompt:"Keep my draft"};
  const original = {...body};
  await expect(createMission(body)).rejects.toThrow("REMOTE_HARNESS_UNSUPPORTED");
  expect(fetcher).toHaveBeenCalledTimes(1);
  expect(JSON.parse((fetcher.mock.calls[0] as unknown as [string, RequestInit])[1].body as string)).toEqual(original);
  expect(body).toEqual(original);
});

it.each(["claudecode", "opencode"])("lets the server validate remote %s without changing selection or retrying", async backend => {
  const fetcher = vi.fn(async (_url: string, _init?: RequestInit) => new Response(`Selected ${backend} is unavailable on the node`, {status:400}));
  vi.stubGlobal("fetch", fetcher);
  const body = {remote_node_id:"dgx-spark",backend,model_override:"chosen-model",prompt:"Keep my draft"};
  await expect(createMission(body)).rejects.toThrow(`Selected ${backend} is unavailable`);
  expect(fetcher).toHaveBeenCalledTimes(1);
  expect(JSON.parse(fetcher.mock.calls[0][1]!.body as string)).toEqual(body);
});

it.each(["claudecode", "opencode"])("accepts server-provisioned remote %s without shell or credential requests", async backend => {
  const mission = {id:"accepted",status:"active",remote_job:{node_id:"dgx-spark",job_id:"job",phase:"observed"},execution:{state:"waiting_remote_job"}};
  const fetcher = vi.fn(async (_url: string, _init?: RequestInit) => new Response(JSON.stringify(mission)));
  vi.stubGlobal("fetch", fetcher);
  const body = {remote_node_id:"dgx-spark",backend,model_override:backend === "claudecode" ? "claude-sonnet-4-6" : "xai/grok-4.6",prompt:"Build it",idempotency_key:"attempt"};
  await expect(createMission(body)).resolves.toEqual(mission);
  expect(fetcher).toHaveBeenCalledTimes(1);
  expect(fetcher.mock.calls[0][0]).toContain("/api/control/missions");
  expect(JSON.parse(fetcher.mock.calls[0][1]!.body as string)).toEqual(body);
});

it("preserves the selected local harness and model in the supported create contract", async () => {
  const fetcher = vi.fn(async () => new Response(JSON.stringify({id:"accepted"})));
  vi.stubGlobal("fetch", fetcher);
  const body = {backend:"grok",model_override:"grok-4.6",prompt:"Keep my draft"};
  await createMission(body);
  expect(JSON.parse((fetcher.mock.calls[0] as unknown as [string, RequestInit])[1].body as string)).toEqual(body);
});


it("a rejected receipt preserves the follow-up draft and attachments", async () => {
  const fetcher = vi.fn(async (_url: string, init?: RequestInit) => Response.json(init?.method === "POST"
    ? { id: "m1", queued: false, message_accepted: false } : { id: "mission" }));
  vi.stubGlobal("fetch", fetcher);
  const attachments = [{kind: "file" as const, path: "notes/test.md"}];
  await expect(sendMissionMessage("mission", "same text", attachments)).rejects.toThrow("not accepted");
  expect(JSON.parse(fetcher.mock.calls[1][1]!.body as string)).toEqual({mission_id: "mission", content: "same text", queue_followup: true, attachments, client_message_id: expect.any(String)});
  expect(attachments).toHaveLength(1);
});

it("recovers a failed mission response read before sending exactly once", async () => {
  let reads = 0;
  const fetcher = vi.fn(async (_url: string, init?: RequestInit) => {
    if (init?.method === "POST") return Response.json({ id: "retry-read", queued: false });
    if (++reads === 1) return new Response("{\"id\":");
    return Response.json({ id: "mission", track: "mission-track" });
  });
  vi.stubGlobal("fetch", fetcher);
  await expect(sendMissionMessage("mission", "Keep this exact message", undefined, "retry-read"))
    .resolves.toMatchObject({ id: "retry-read" });
  expect(reads).toBe(2);
  expect(fetcher.mock.calls.filter(([, init]) => init?.method === "POST")).toHaveLength(1);
});

it.each(["", "null", "{}", '{"id":"another-mission"}'])
  ("rejects an unusable mission response %s without posting the draft", async body => {
    const fetcher = vi.fn(async (_url: string, _init?: RequestInit) => new Response(body));
    vi.stubGlobal("fetch", fetcher);
    await expect(sendMissionMessage("mission", "Keep my draft", undefined, "not-sent"))
      .rejects.toThrow(/server response.*draft is kept/i);
    expect(fetcher).toHaveBeenCalledTimes(2);
    expect(fetcher.mock.calls.every(([, init]) => (init?.method ?? "GET") === "GET")).toBe(true);
  });

it("does not hide a body read failure behind an undefined mission", async () => {
  const fetcher = vi.fn(async () => ({
    ok: true, status: 200, text: async () => { throw new TypeError("Load failed"); },
  }));
  vi.stubGlobal("fetch", fetcher);
  await expect(sendMissionMessage("mission", "Keep my draft"))
    .rejects.toThrow(/server response.*draft is kept/i);
  expect(fetcher).toHaveBeenCalledTimes(2);
});

it("does not retry a failed response against a newly selected backend", async () => {
  setConnection("http://old.test", "old-token");
  const fetcher = vi.fn(async () => ({ ok: true, status: 200, text: async () => {
    setConnection("http://new.test", "new-token");
    throw new TypeError("Load failed");
  } }));
  vi.stubGlobal("fetch", fetcher);
  await expect(sendMissionMessage("mission", "Keep my draft")).rejects.toThrow("The backend changed");
  expect(fetcher).toHaveBeenCalledTimes(1);
});

it("keeps empty successful mutation responses valid", async () => {
  vi.stubGlobal("fetch", vi.fn(async () => new Response(null, { status: 204 })));
  await expect(api("/delete", { method: "DELETE" })).resolves.toBeUndefined();
});

it("rejects a missing message receipt without automatically resending", async () => {
  const fetcher = vi.fn(async (_url: string, init?: RequestInit) => init?.method === "POST"
    ? new Response(null, { status: 204 }) : Response.json({ id: "mission" }));
  vi.stubGlobal("fetch", fetcher);
  await expect(sendMissionMessage("mission", "Keep my draft", undefined, "uncertain-receipt"))
    .rejects.toThrow("Invalid message receipt. Your draft is kept.");
  expect(fetcher.mock.calls.filter(([, init]) => init?.method === "POST")).toHaveLength(1);
});


it("replies with the current writer identity without retagging PR references", async () => {
  const identity = { project: "verity-pareto", track: "mission-47d203db", github_pr: null };
  const fetcher = vi.fn(async (_url: string, init?: RequestInit) => new Response(JSON.stringify(
    init?.method === "POST" ? { id: "reply", queued: true } : { id: "mission", ...identity }
  )));
  vi.stubGlobal("fetch", fetcher);
  await sendMissionMessage("mission", "Et la PR #2441 ?", undefined, "reply");
  expect(JSON.parse(fetcher.mock.calls[1][1]!.body as string)).toEqual({
    mission_id: "mission", content: "Et la PR #2441 ?", queue_followup: true, client_message_id: "reply", continue_identity: identity,
  });
});

it("keeps remote-node replies on the content-only continuation contract", async () => {
  const fetcher = vi.fn(async (_url: string, init?: RequestInit) => new Response(JSON.stringify(
    init?.method === "POST" ? { id: "reply", queued: true } : { id: "mission", track: "track", remote_node_id: "ashur" }
  )));
  vi.stubGlobal("fetch", fetcher);
  await sendMissionMessage("mission", "Continue", undefined, "reply");
  expect(JSON.parse(fetcher.mock.calls[1][1]!.body as string)).not.toHaveProperty("continue_identity");
});

it("keeps the project/model catalog available offline, without crossing accounts",async()=>{
 const {listProjects,listBackendModels}=await import('../src/api');
 setConnection('http://offline.test','account-a');
 vi.stubGlobal('fetch',vi.fn(async(input:string)=>new Response(JSON.stringify(input.includes('/model-routing/chains')?[]:input.includes('backend-models')?{backends:{codex:[{value:'model',label:'Model'}]}}:{projects:[{slug:'notes',title:'Notes'}]}))));
 expect((await listProjects())[0].slug).toBe('notes');await listBackendModels();
 vi.stubGlobal('fetch',vi.fn(async()=>{throw new TypeError('offline');}));
 expect((await listProjects())[0].slug).toBe('notes');expect((await listBackendModels()).codex[0].value).toBe('model');
 setConnection('http://offline.test','account-b');await expect(listProjects()).rejects.toThrow('offline');
});

it("replaces a remote explicit-track refusal through create admission with context and identity", async () => {
  setConnection('http://replacement.test','token');
  const source = {id:'source',workspace_id:'00000000-0000-0000-0000-000000000000',remote_job:{node_id:'dgx-spark'},project:'default',track:'mission-original',github_pr:'org/repo#12',authority_mode:'writer',tags:['pr-writer'],backend:'claudecode',model_override:'opus',model_effort:'high',history:[{role:'user',content:'Find an address'},{role:'assistant',content:'Result found'}]};
  const fetcher = vi.fn(async (url:string, init?:RequestInit) => {
    if (url.endsWith('/source')) return Response.json(source);
    if (url.endsWith('/message')) return new Response('REMOTE_RESUME_REQUIRES_REPLACEMENT: PR or explicit-track missions need create admission',{status:409});
    return Response.json({id:'replacement',remote_node_id:'dgx-spark',status:'active'});
  });
  vi.stubGlobal('fetch',fetcher);
  const receipt = await sendMissionMessage('source','Read the new public file',[{kind:'file',path:'notes.md'}],'attempt');
  expect(receipt.replacement?.id).toBe('replacement');
  const body=JSON.parse(fetcher.mock.calls[2][1]!.body as string);
  expect(body).toMatchObject({supersedes_mission_id:'source',remote_node_id:'dgx-spark',project:'default',track:'mission-original',github_pr:'org/repo#12',writer:true,backend:'claudecode',model_override:'opus',model_effort:'high',idempotency_key:'orb-followup:source:attempt',attachments:[{kind:'file',path:'notes.md'}]});
  expect(body).not.toHaveProperty('workspace_id');
  expect(body.prompt).toContain('Result found'); expect(body.prompt).toContain('Current user request:\nRead the new public file');
});

it("replays the same replacement create after a lost response without sending the old mission again", async () => {
  setConnection('http://replacement-retry.test','token');
  let creates=0;
  const fetcher=vi.fn(async(url:string,init?:RequestInit)=>{
    if(url.endsWith('/source'))return Response.json({id:'source',remote_node_id:'dgx-spark',history:[]});
    if(url.endsWith('/message'))return new Response('REMOTE_RESUME_REQUIRES_REPLACEMENT: no session',{status:409});
    if(++creates===1)throw new TypeError('network disconnected');
    return Response.json({id:'replacement'});
  });vi.stubGlobal('fetch',fetcher);
  await expect(sendMissionMessage('source','Follow up',undefined,'retry')).rejects.toThrow('network disconnected');
  await expect(sendMissionMessage('source','Follow up',undefined,'retry')).resolves.toMatchObject({replacement:{id:'replacement'}});
  expect(fetcher.mock.calls.filter(([url])=>url.endsWith('/message'))).toHaveLength(1);
  const bodies=fetcher.mock.calls.filter(([url])=>url.endsWith('/missions')).map(([,init])=>init!.body);
  expect(bodies[0]).toEqual(bodies[1]);
});

it('does not replace for REMOTE_JOB_STILL_RUNNING: re-posts the same message until Core queues it',async()=>{
  setConnection('http://no-replacement.test','token');
  let refusals=1;
  const fetcher=vi.fn(async(url:string)=>url.endsWith('/source')?Response.json({id:'source',remote_node_id:'dgx-spark'}):refusals-->0?new Response('REMOTE_JOB_STILL_RUNNING: wait',{status:409}):Response.json({id:'m1',queued:true,message_accepted:true}));vi.stubGlobal('fetch',fetcher);
  await expect(sendMissionMessage('source','Follow up',undefined,'m1')).resolves.toMatchObject({id:'m1',queued:true});
  const posts=fetcher.mock.calls.filter(([url])=>url.endsWith('/message'));
  expect(posts).toHaveLength(2);
  expect(fetcher.mock.calls.some(([url])=>url.endsWith('/missions'))).toBe(false);
});
it.each([['REMOTE_RESUME_REQUIRES_REPLACEMENT: unknown outcome',503]])('does not replace for %s',async(detail,status)=>{
  setConnection('http://no-replacement.test','token');
  const fetcher=vi.fn(async(url:string)=>url.endsWith('/source')?Response.json({id:'source',remote_node_id:'dgx-spark'}):new Response(detail as string,{status:status as number}));vi.stubGlobal('fetch',fetcher);
  await expect(sendMissionMessage('source','Follow up')).rejects.toThrow(detail as string);
  expect(fetcher).toHaveBeenCalledTimes(2);
});


it("preserves a dedicated remote worktree so real occupancy protection still applies",async()=>{
  setConnection('http://dedicated.test','token');
  const fetcher=vi.fn(async(url:string,init?:RequestInit)=>{
    if(url.endsWith('/source'))return Response.json({id:'source',remote_node_id:'dgx-spark',workspace_id:'dedicated-workspace'});
    if(url.endsWith('/message'))return new Response('REMOTE_RESUME_REQUIRES_REPLACEMENT: explicit track',{status:409});
    return new Response(JSON.stringify({error:'workspace_occupied',mission_id:'actual-occupant'}),{status:409});
  });vi.stubGlobal('fetch',fetcher);
  await expect(sendMissionMessage('source','Continue',undefined,'dedicated')).rejects.toThrow('workspace_occupied');
  expect(JSON.parse(fetcher.mock.calls[2][1]!.body as string).workspace_id).toBe('dedicated-workspace');
});


it("keeps the last valid project catalog when a successful response is empty or malformed", async () => {
  setConnection("http://projects-cache.test", "test");
  const projects = [{slug:"verity", title:"Verity"}];
  const fetcher = vi.fn().mockResolvedValueOnce(new Response(JSON.stringify({projects})))
    .mockResolvedValueOnce(new Response(""))
    .mockResolvedValueOnce(new Response(JSON.stringify({projects:null})));
  vi.stubGlobal("fetch", fetcher);
  await expect(listProjects()).resolves.toEqual(projects);
  await expect(listProjects()).resolves.toEqual(projects);
  await expect(listProjects()).resolves.toEqual(projects);
});

it("rejects an invalid project catalog without caching it and recovers on retry", async () => {
  setConnection("http://projects-retry.test", "test");
  const fetcher = vi.fn().mockResolvedValueOnce(new Response("<html>unavailable</html>"))
    .mockResolvedValueOnce(new Response(JSON.stringify({projects:[{slug:"verity",title:"Verity"}]})));
  vi.stubGlobal("fetch", fetcher);
  await expect(listProjects()).rejects.toThrow("Couldn’t read the server response for GET /api/projects");
  await expect(listProjects()).resolves.toEqual([{slug:"verity",title:"Verity"}]);
});
it('never creates an ordinary replacement for a refused btw continuation',async()=>{
 setConnection('http://btw-refusal.test','token');
 const fetcher=vi.fn(async(url:string)=>{
  if(url.endsWith('/side'))return Response.json({id:'side',remote_node_id:'old-agent',tags:['btw-parent:main'],history:[{role:'user',content:'x'.repeat(250000)}]});
  if(url.endsWith('/message'))return new Response('REMOTE_RESUME_REQUIRES_REPLACEMENT: no session',{status:409});
  throw new Error('Unexpected create');
 });vi.stubGlobal('fetch',fetcher);
 await expect(sendMissionMessage('side','Status?',undefined,'btw-attempt')).rejects.toThrow('REMOTE_RESUME_REQUIRES_REPLACEMENT');
 expect(fetcher).toHaveBeenCalledTimes(2);
});

it.each(['active', 'pending', 'waiting_background'])('never replaces a %s mission on a stale replacement hint', async status => {
 const fetcher=vi.fn(async (_url:string,init?:RequestInit)=>init?.method==='POST'
  ?new Response('REMOTE_RESUME_REQUIRES_REPLACEMENT: explicit track',{status:409})
  :new Response(JSON.stringify({id:'live',status,remote_job:{node_id:'dgx-spark',node_state:'running'}})));
 vi.stubGlobal('fetch',fetcher);
 await expect(sendMissionMessage('live','Keep this follow-up')).rejects.toThrow('Your draft is kept');
 expect(fetcher).toHaveBeenCalledTimes(2);
 expect(fetcher.mock.calls.some(([url])=>url.endsWith('/missions'))).toBe(false);
});

it.each(['paused', 'acknowledged'])('transitions a %s mission to awaiting_user before sending a follow-up message', async status => {
 setConnection('http://unpause-before-send.test', 'token');
 const calls: Array<{ url: string; method: string; body: any }> = [];
 const fetcher = vi.fn(async (url: string, init?: RequestInit) => {
  const method = init?.method ?? 'GET';
  const body = init?.body ? JSON.parse(init.body as string) : undefined;
  calls.push({ url, method, body });
  if (url.endsWith('/missions/restored-mission')) {
   return Response.json({ id: 'restored-mission', status, remote_node_id: 'sepolia' });
  }
  if (url.endsWith('/missions/restored-mission/status')) {
   return Response.json({ ok: true });
  }
  if (url.endsWith('/api/control/message')) {
   return Response.json({ id: 'msg-1', queued: false, message_accepted: true });
  }
  return Response.json({});
 });
 vi.stubGlobal('fetch', fetcher);
 const receipt = await sendMissionMessage('restored-mission', 'Resume benchmark work', undefined, 'msg-1');
 expect(receipt).toEqual({ id: 'msg-1', queued: false, message_accepted: true });
 expect(calls.map(c => [c.method, new URL(c.url).pathname, c.body])).toEqual([
  ['GET', '/api/control/missions/restored-mission', undefined],
  ['POST', '/api/control/missions/restored-mission/status', { status: 'awaiting_user' }],
  ['POST', '/api/control/message', {
   content: 'Resume benchmark work',
   mission_id: 'restored-mission',
   queue_followup: true,
   client_message_id: 'msg-1',
  }],
 ]);
});


it.each([{ id: "other" }, { id: "sent", mission_id: "other" }, { id: "sent", message_accepted: "false" }, { id: "sent", message_accepted: null }])("refuses a foreign message receipt %j", async fields => {
  vi.stubGlobal("fetch", vi.fn(async (_url: string, init?: RequestInit) =>
    Response.json(init?.method === "POST" ? { queued: false, message_accepted: true, ...fields } : { id: "mission" })));
  await expect(sendMissionMessage("mission", "same", undefined, "sent")).rejects.toThrow("Invalid message receipt");
});
