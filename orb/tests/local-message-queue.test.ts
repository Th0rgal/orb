import {createRoot,createComputed} from 'solid-js';
import {afterEach,beforeEach,expect,it,vi} from 'vitest';
const mocks=vi.hoisted(()=>({store:new Map<string,unknown>(),active:true,effort:undefined as string|null|undefined,acknowledged:false,reopen:vi.fn(),launch:vi.fn(),follow:vi.fn(),save:vi.fn(),status:vi.fn(),append:vi.fn(),version:1,recover:vi.fn(),failure:vi.fn(),poll:vi.fn(),stopNative:vi.fn()}));
vi.mock('../src/api',()=>({connectionVersion:()=>mocks.version,getApiUrl:()=>'http://core.test',getJwt:()=>'token',currentCapabilityEpochKey:()=>`epoch:${mocks.version}`,reopenMission:mocks.reopen,isClientPlacement:(m:any)=>m?.placement_kind==='client'||Boolean(m?.placement_kind?.startsWith('client:')),getMission:async()=>({status:mocks.acknowledged?'acknowledged':mocks.active?'active':'awaiting_user',placement_kind:'client',tags:['placement:client'],model_effort:mocks.effort}),appendClientTranscript:mocks.append,setClientMissionStatus:mocks.status}));
vi.mock('../src/sideQuestionStorage',()=>({sideQuestionKey:()=>`account:${mocks.version}`}));
vi.mock('../src/composerDrafts',()=>({readSideThread:async(k:string)=>structuredClone(mocks.store.get(k)),saveSideThread:async(k:string,v:unknown)=>{mocks.save();mocks.store.set(k,structuredClone(v));}}));
vi.mock('../src/localAgents',()=>({recoverLocalLaunch:mocks.recover,recordLocalFailure:mocks.failure,restoreLocalBindings:async()=>{},localBinding:()=>({cwd:'/work',sessionId:'latest',planMode:false}),pollLocal:mocks.poll,reconcileLocalRun:async()=>{},startLocal:mocks.launch,followLocal:mocks.follow,stopLocal:mocks.stopNative}));
import {enqueueLocalMessage,queuedLocalMessages,startLocalQueueWorker,removeQueuedMessage,takeQueuedMessage,sendQueuedNow,retryQueuedMessage,resumedPrompt,holdQueuedMessage,prioritizeQueuedMessage,cancelQueuedWakeups,captureWakeupFences,confirmWakeupStops,replayWakeupStops,cutByConnection} from '../src/localMessageQueue';
import {createQueuedEdit} from '../src/queuedEdit';
const request={id:'mission',harness:'claudecode',bin:'claude',cwd:'/work',prompt:'first'};
let stop:(()=>void)|undefined;
beforeEach(()=>{mocks.effort=undefined;vi.useFakeTimers();mocks.poll.mockReset().mockImplementation(async()=>({done:!mocks.active}));mocks.stopNative.mockReset().mockImplementation(async()=>{mocks.active=false;});mocks.acknowledged=false;mocks.reopen.mockReset().mockResolvedValue(undefined);mocks.store.clear();mocks.recover.mockReset().mockResolvedValue(undefined);mocks.failure.mockReset();mocks.version=1;mocks.active=true;mocks.launch.mockReset().mockResolvedValue({run_id:'r',generation:1});mocks.follow.mockReset().mockResolvedValue({done:true,text:'Done',exit_code:0});mocks.save.mockReset();mocks.status.mockReset();mocks.append.mockReset().mockResolvedValue(undefined);Object.defineProperty(navigator,'locks',{configurable:true,value:{request:async(_key:string,options:unknown,fn?: (lock:unknown)=>unknown)=>fn?fn({name:_key}):(options as ()=>unknown)()}});});
afterEach(()=>{stop?.();vi.useRealTimers();});
it('retains a Vibe plan command when a build-mode mission automatically resumes its interrupted followup',async()=>{
 mocks.active=false;
 mocks.follow.mockResolvedValueOnce({done:true,text:'Partial plan',exit_code:1,error:'ECONNRESET',retryable:true,resumed:true});
 const prompt='/plan Inspect the repository';
 stop=startLocalQueueWorker();
 await enqueueLocalMessage({...request,harness:'vibe',bin:'vibe-acp',prompt},prompt);
 await vi.advanceTimersByTimeAsync(100);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'queued',autoResumed:true,cut:'connection'});
 await vi.advanceTimersByTimeAsync(1000);
 const launches=mocks.launch.mock.calls.map(call=>call[0]);
 expect(launches).toHaveLength(2);
 expect(launches[0].prompt).toBe(prompt);
 expect(launches[1]).toMatchObject({harness:'vibe',sessionId:'latest'});
 // Native Vibe reads the command only at the start of the current prompt;
 // this mission's persisted binding is still in build mode.
 expect((await import('../src/localAgents')).localBinding('mission')?.planMode).toBe(false);
 expect(launches[1].prompt).toMatch(/^\/plan Inspect the repository\n\nThe connection was lost/);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('preserves goal commands during recovery without treating /planet as a mode',()=>{
 expect(resumedPrompt('  /goal Finish the audit')).toMatch(/^\/goal Finish the audit\n\nOrb restarted/);
 expect(resumedPrompt('/planet Inspect the repository')).toMatch(/^Orb restarted/);
 expect(resumedPrompt('/planet Inspect the repository')).toMatch(/\n\n\/planet Inspect the repository$/);
});
it('persists active-run followups and drains them in order using the latest session',async()=>{
 await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1000);expect(mocks.launch).not.toHaveBeenCalled();
 mocks.active=false;window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch.mock.calls.map(c=>c[0].prompt)).toEqual(['first','second']);expect(mocks.launch.mock.calls[0][0].sessionId).toBe('latest');expect(queuedLocalMessages('mission')).toEqual([]);
});
it('restores the queue after remount, permits removal, and Send now stops before sending',async()=>{
 await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);stop();
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);expect(queuedLocalMessages('mission')).toHaveLength(2);
 await removeQueuedMessage(queuedLocalMessages('mission')[1].id);await sendQueuedNow('mission');await vi.advanceTimersByTimeAsync(1100);
 expect(mocks.recover).toHaveBeenCalledWith('mission');expect(mocks.launch).toHaveBeenCalledTimes(1);
});
it('does not silently replay an uncertain launch or let later messages overtake it',async()=>{
 mocks.active=false;mocks.launch.mockRejectedValue(new Error('connection lost'));
 await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(4000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);expect(queuedLocalMessages('mission')[0].state).toBe('dispatching');expect(queuedLocalMessages('mission')[0].error).toMatch(/uncertain/);
});
it('keeps a draft unaccepted when durable storage fails',async()=>{
 mocks.save.mockImplementation(()=>{throw Error('disk full');});await expect(enqueueLocalMessage(request,'first')).rejects.toThrow('disk full');expect(mocks.launch).not.toHaveBeenCalled();
});
it('stops dispatching when the connection changes',async()=>{
 await enqueueLocalMessage(request,'first');stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);mocks.version=2;mocks.active=false;await vi.advanceTimersByTimeAsync(2000);expect(mocks.launch).not.toHaveBeenCalled();
});

it('wakes immediately for an idle mission without waiting for the polling interval',async()=>{
 mocks.active=false;stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1);
 await enqueueLocalMessage(request,'immediate',{waiting:false});await vi.advanceTimersByTimeAsync(1);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
});
it('does not hold the queue lock while a launch is slow, and cannot cancel a claimed message',async()=>{
 mocks.active=false;let launch!:(value:unknown)=>void;
 mocks.launch.mockImplementation(()=>new Promise(resolve=>launch=resolve));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(1);
 await enqueueLocalMessage({...request,prompt:'second'},'second');
 const rows=queuedLocalMessages('mission');expect(rows).toHaveLength(2);
 await expect(removeQueuedMessage(rows[0].id)).rejects.toThrow('already been sent');
 await removeQueuedMessage(rows[1].id);expect(queuedLocalMessages('mission')).toHaveLength(1);
 launch({run_id:'r',generation:1});await vi.advanceTimersByTimeAsync(1);
});
it('keeps accepted messages durable across sync failure and never launches them twice',async()=>{
 mocks.active=false;mocks.append.mockRejectedValue(new Error('offline'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(50);
 expect(queuedLocalMessages('mission')[0].state).toBe('accepted');
 expect(queuedLocalMessages('mission')[0].result?.text).toBe('Done');
 mocks.append.mockResolvedValue(undefined);window.dispatchEvent(new Event('online'));await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('saves a stopped partial answer before closing the run receipt and releasing the next message',async()=>{
 mocks.active=false;let finish!:(value:unknown)=>void;
 mocks.follow.mockImplementationOnce(()=>new Promise(resolve=>finish=resolve));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(1);
 await enqueueLocalMessage({...request,prompt:'second'},'second');
 const stopping=sendQueuedNow('mission');await vi.advanceTimersByTimeAsync(1);
 finish({done:true,text:'Partial answer worth keeping',exit_code:143});await stopping;await vi.advanceTimersByTimeAsync(1);
 const partial=mocks.append.mock.calls.findIndex(c=>c[1]==='assistant'&&c[2]==='Partial answer worth keeping');
 expect(partial).toBeGreaterThanOrEqual(0);
 expect(mocks.append.mock.invocationCallOrder[partial]).toBeLessThan(mocks.status.mock.invocationCallOrder[0]);
 expect(mocks.status.mock.calls[0][1]).toBe('interrupted');
 expect(mocks.launch).toHaveBeenCalledTimes(2);
});

it('requires confirmed recovery before retrying an uncertain native launch',async()=>{
 mocks.active=false;mocks.launch.mockRejectedValueOnce(new Error('another Orb window'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(10);
 const id=queuedLocalMessages('mission')[0].id;
 mocks.recover.mockRejectedValueOnce(new Error('still running'));
 await expect(retryQueuedMessage(id)).rejects.toThrow('still running');
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 await retryQueuedMessage(id);await vi.advanceTimersByTimeAsync(10);
 expect(mocks.recover).toHaveBeenCalledWith('mission');expect(mocks.launch).toHaveBeenCalledTimes(2);
});
it('retains the real native failure even when the agent produced partial output',async()=>{
 mocks.active=false;mocks.follow.mockResolvedValue({done:true,text:'Partial',exit_code:0,error:'goal objective must be at most 4000 characters'});
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(10);
 expect(mocks.failure).toHaveBeenCalledWith('mission','goal objective must be at most 4000 characters');
 expect(mocks.status).toHaveBeenCalledWith('mission','failed',expect.anything());
});

it('editing removes only a still-unsent message and rejects stale edits',async()=>{
 const id=await enqueueLocalMessage(request,'editable');
 expect(await takeQueuedMessage(id)).toBe('editable');
 expect(queuedLocalMessages('mission')).toHaveLength(0);
 await expect(takeQueuedMessage(id)).rejects.toThrow('no longer queued');
 const pending=await enqueueLocalMessage(request,'sending');
 for(const rows of mocks.store.values())if(Array.isArray(rows))for(const row of rows)if(row.id===pending)row.state='dispatching';
 await expect(takeQueuedMessage(pending)).rejects.toThrow('already been sent');
});

it('continues the session once after the app restarted under a running turn, then waits for the user',async()=>{
 mocks.active=false;
 const id=await enqueueLocalMessage(request,'resume');await enqueueLocalMessage({...request,prompt:'second'},'second');
 for(const rows of mocks.store.values())if(Array.isArray(rows))for(const row of rows)if(row.id===id){row.state='accepted';row.receipt={run_id:'previous',generation:1};}
 // The first follow finds no run (the app restarted); the resumed run is lost again.
 mocks.follow.mockRejectedValueOnce(new Error('no local run')).mockRejectedValueOnce(new Error('no local run'));
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(2000);
 expect(mocks.recover).toHaveBeenCalledWith('mission');
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0]).toMatchObject({prompt:resumedPrompt('first'),sessionId:'latest'});
 expect([...mocks.store.keys()].some(key=>key.includes(':recovered:')&&key.includes('previous'))).toBe(true);
 // Lost a second time: no loop, and the next message does not overtake it.
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'error',interrupted:true,autoResumed:true,error:expect.stringContaining('Your message is saved')});
 await vi.advanceTimersByTimeAsync(65000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 await retryQueuedMessage(id);await vi.advanceTimersByTimeAsync(100);
 expect(mocks.launch.mock.calls.map(call=>call[0].prompt)).toEqual([resumedPrompt('first'),resumedPrompt('first'),'second']);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('looks again for a queued message when the running turn belongs to another window',async()=>{
 await enqueueLocalMessage(request,'first');
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1000);expect(mocks.launch).not.toHaveBeenCalled();
 mocks.active=false;await vi.advanceTimersByTimeAsync(31000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
});
it('keeps a missing accepted run fenced until recovery confirms it stopped, then continues it',async()=>{
 mocks.active=false;
 const id=await enqueueLocalMessage(request,'resume');
 for(const rows of mocks.store.values())if(Array.isArray(rows))for(const row of rows)if(row.id===id){row.state='accepted';row.receipt={run_id:'previous',generation:1};}
 mocks.follow.mockRejectedValueOnce(new Error('no local run'));
 mocks.recover.mockRejectedValue(new Error('agent still running'));
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(2000);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'accepted',interrupted:true});
 await expect(retryQueuedMessage(id)).rejects.toThrow('agent still running');
 await vi.advanceTimersByTimeAsync(65000);
 expect(mocks.launch).not.toHaveBeenCalled();
 // The previous agent has now stopped: the next periodic check continues the session.
 mocks.recover.mockResolvedValue(undefined);
 await vi.advanceTimersByTimeAsync(31000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0].prompt).toBe(resumedPrompt('first'));
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('makes a closed receipt recoverable without replaying it in the background',async()=>{
 mocks.active=false;mocks.append.mockRejectedValue(new Error('409 Local execution already ended or moved'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(2500);
 const row=queuedLocalMessages('mission')[0];
 expect(row).toMatchObject({state:'error',interrupted:true,result:{text:'Done'}});
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 mocks.append.mockResolvedValue(undefined);
 await retryQueuedMessage(row.id);await vi.advanceTimersByTimeAsync(100);
 expect(mocks.recover).toHaveBeenCalledWith('mission');
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
// How Send now reacts to what it finds before stopping the current run.
it.each([
 {name:'recovers an already-ended run without trying to close a missing receipt',setup:()=>{mocks.active=false;mocks.status.mockRejectedValue(new Error('409 No active run on this computer'));},rejects:undefined,recover:true,status:false,stopNative:undefined,launch:undefined},
 {name:'recovers an absent native runner without calling stop',setup:()=>{mocks.poll.mockRejectedValue(new Error('no local run'));},rejects:undefined,recover:true,status:undefined,stopNative:false,launch:false},
 {name:'does not treat a transport failure as proof that the runner stopped',setup:()=>{mocks.poll.mockRejectedValue(new Error('IPC disconnected'));},rejects:'IPC disconnected',recover:false,status:undefined,stopNative:false,launch:undefined},
])('Send now $name',async row=>{
 row.setup();
 await enqueueLocalMessage(request,'saved');
 if(row.rejects)await expect(sendQueuedNow('mission')).rejects.toThrow(row.rejects);
 else await expect(sendQueuedNow('mission')).resolves.toBeUndefined();
 const called=(mock:{mock:{calls:unknown[]}},want:boolean|undefined)=>{if(want!==undefined)expect(mock.mock.calls.length>0).toBe(want);};
 if(row.recover)expect(mocks.recover).toHaveBeenCalledWith('mission');else called(mocks.recover,false);
 called(mocks.status,row.status);called(mocks.stopNative,row.stopNative);called(mocks.launch,row.launch);
});

it('removes an interrupted accepted send only after recovery and archives unsynced output',async()=>{
 const id=await enqueueLocalMessage(request,'saved');
 const rows=mocks.store.get('followups:account:1') as any[];
 Object.assign(rows[0],{state:'accepted',interrupted:true,error:'no local run',receipt:{run_id:'old',generation:1},result:{done:true,text:'Unsynced answer'}});
 mocks.recover.mockRejectedValueOnce(new Error('still running'));
 await expect(removeQueuedMessage(id)).rejects.toThrow('still running');
 expect(rows).toHaveLength(1);
 await removeQueuedMessage(id);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
 expect(mocks.store.get(`followups:account:1:recovered:${id}:old`)).toMatchObject({text:'saved',result:{text:'Unsynced answer'}});
 expect(mocks.launch).not.toHaveBeenCalled();
});
it('does not delete a newer attempt while recovery is pending',async()=>{
 const id=await enqueueLocalMessage(request,'saved');
 const rows=mocks.store.get('followups:account:1') as any[];
 Object.assign(rows[0],{state:'dispatching',error:'uncertain'});
 mocks.recover.mockImplementationOnce(async()=>{rows[0].state='accepted';delete rows[0].error;});
 await expect(removeQueuedMessage(id)).rejects.toThrow('changed while checking');
 expect((mocks.store.get('followups:account:1') as any[])[0]).toMatchObject({id,state:'accepted'});
});
it('does not report an unattached run as a mission failure',async()=>{
 const id=await enqueueLocalMessage(request,'saved');
 const rows=mocks.store.get('followups:account:1') as any[];
 Object.assign(rows[0],{state:'accepted',receipt:{run_id:'old',generation:1}});
 mocks.follow.mockRejectedValueOnce(new Error('no local run'));
 mocks.recover.mockRejectedValueOnce(new Error('another Orb window'));
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1);
 expect(mocks.failure).toHaveBeenCalledWith('mission',null);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({interrupted:true,error:expect.stringContaining('another Orb window')});
});
it('archives and drops an interrupted send once its mission runs on another machine',async()=>{
 const id=await enqueueLocalMessage(request,'saved');
 const rows=mocks.store.get('followups:account:1') as any[];
 Object.assign(rows[0],{state:'accepted',interrupted:true,error:'no local run',receipt:{run_id:'old',generation:1}});
 mocks.poll.mockRejectedValue(new Error('no local run'));
 mocks.recover.mockRejectedValue(new Error('Could not inspect previous run (409 Conflict): This conversation no longer runs on this computer'));
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1500);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
 expect(mocks.store.get(`followups:account:1:recovered:${id}:old`)).toMatchObject({text:'saved'});
 expect(mocks.launch).not.toHaveBeenCalled();
});
// IndexedDB returns fresh object identities on every read. An unchanged poll
// must not rebuild the transcript, markdown, plan and token estimates.
it('does not invalidate conversation subscribers when idle polls are unchanged',async()=>{
 let renders=0,dispose!:()=>void;
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1);
 createRoot(d=>{dispose=d;createComputed(()=>{queuedLocalMessages('mission');renders++;});});
 try {
  const initial=renders;await vi.advanceTimersByTimeAsync(5000);
  expect(renders).toBe(initial);
  await enqueueLocalMessage(request,'waiting');await vi.advanceTimersByTimeAsync(1);
  const changed=renders;expect(changed).toBeGreaterThan(initial);
  await vi.advanceTimersByTimeAsync(5000);expect(renders).toBe(changed);
  await removeQueuedMessage(queuedLocalMessages('mission')[0].id);
  expect(renders).toBeGreaterThan(changed);
 } finally {dispose();}
});

it('surfaces a persisted unconfirmed claim after restart without launching it again',async()=>{
 const id=await enqueueLocalMessage(request,'saved');
 for(const rows of mocks.store.values())if(Array.isArray(rows))for(const row of rows)if(row.id===id){row.state='dispatching';row.claimedAt=Date.now()-31000;}
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);
 expect(queuedLocalMessages('mission')[0].error).toMatch(/confirmation was lost/);
 expect(mocks.launch).not.toHaveBeenCalled();
});

function makeEditor() {
 return createRoot(dispose=>{
  const revisions:string[]=[];
  const edit=createQueuedEdit({
   setRevision:({text})=>{revisions.push(text);edit.trackDraft(text);},
   onError:message=>{throw Error(message);},
  });
  edit.trackDraft('prior draft');
  return {edit,dispose,revisions};
 });
}
it('only holds the latest requested local edit and restores the original draft',async()=>{
 Object.defineProperty(navigator,'locks',{configurable:true,value:undefined});
 const first=await enqueueLocalMessage(request,'first');
 const second=await enqueueLocalMessage(request,'second');
 const {edit,dispose,revisions}=makeEditor();
 try{
  await Promise.all([edit.start({id:first,text:'first'}),edit.start({id:second,text:'second'})]);
  await vi.advanceTimersByTimeAsync(0);
  expect(queuedLocalMessages('mission').filter(row=>row.heldAt).map(row=>row.id)).toEqual([second]);
  expect(edit.editing()).toBe(second);
  edit.finish(true);
  await vi.advanceTimersByTimeAsync(0);
  expect(revisions).toEqual(['second','prior draft']);
  expect(queuedLocalMessages('mission').some(row=>row.heldAt)).toBe(false);
 }finally{dispose();}
});
it.each(['dispose','cancel','replacement','typing'] as const)('abandons a pending local hold on %s',async change=>{
 const id=await enqueueLocalMessage(request,'first');
 const {edit,dispose,revisions}=makeEditor();
 const pending=edit.start({id,text:'first'});
 expect(edit.composerEdit()?.pending).toBe(true);
 if(change==='dispose')dispose();
 if(change==='cancel')edit.finish(true);
 if(change==='replacement')await edit.start({id:'remote',text:'remote text',remote:true});
 if(change==='typing')edit.trackDraft('new draft');
 await pending;
 await vi.advanceTimersByTimeAsync(0);
 expect(edit.composerEdit()?.pending).toBeUndefined();
 expect(revisions).toEqual(change==='replacement'?['remote text']:[]);
 expect(edit.editing()).toBe(change==='replacement'?'remote':undefined);
 expect(queuedLocalMessages('mission')[0].heldAt).toBeUndefined();
 if(change!=='dispose')dispose();
});
it('releases only the owning hold in its original account even at equal timestamps',async()=>{
 const id=await enqueueLocalMessage(request,'first');
 const old=await holdQueuedMessage(id);
 const newer=await holdQueuedMessage(id);
 await old.release();
 expect(queuedLocalMessages('mission')[0].heldAt).toBe(Date.now());
 mocks.version=2;
 await enqueueLocalMessage(request,'other',{id});
 const other=await holdQueuedMessage(id);
 expect(newer.current()).toBe(false);
 await newer.release();
 expect(queuedLocalMessages('mission')[0].heldAt).toBe(Date.now());
 expect(mocks.store.get('followups:account:1')).toEqual([expect.not.objectContaining({heldAt:expect.any(Number)})]);
 await other.release();
 expect(queuedLocalMessages('mission')[0].heldAt).toBeUndefined();
});
it('never publishes or commits a stale save over a newer hold on the same row',async()=>{
 const id=await enqueueLocalMessage(request,'first');
 const stale=await holdQueuedMessage(id);
 const newer=await holdQueuedMessage(id);
 const saved=queuedLocalMessages('mission')[0];
 const attempt=enqueueLocalMessage({...request,prompt:'stale'},'stale',{id,replace:stale});
 const immediate=queuedLocalMessages('mission')[0];
 await expect(attempt).rejects.toThrow('edit changed');
 expect(immediate).toEqual(saved);
 expect(queuedLocalMessages('mission')[0]).toEqual(saved);
 await enqueueLocalMessage({...request,prompt:'correct'},'correct',{id,replace:newer});
 expect(queuedLocalMessages('mission')[0].text).toBe('correct');
 expect(queuedLocalMessages('mission')[0].heldAt).toBeUndefined();
 await expect(enqueueLocalMessage(request,'again',{id,replace:newer})).rejects.toThrow('edit changed');
});
it('does not close the new editor when the previous save completes',async()=>{
 const a=await enqueueLocalMessage(request,'first'),b=await enqueueLocalMessage(request,'second');
 const {edit,dispose,revisions}=makeEditor();
 try{
  await edit.start({id:a,text:'first'});
  const saved=Promise.withResolvers<boolean>();
  const pending=edit.saveLocal(async replace=>{
   await enqueueLocalMessage({...request,prompt:'edited'},'edited',{id:a,replace});
   return saved.promise;
  });
  await vi.advanceTimersByTimeAsync(0);
  expect(queuedLocalMessages('mission')[0].text).toBe('edited');
  await edit.start({id:b,text:'second'});
  saved.resolve(true);
  await pending;
  expect(edit.editing()).toBe(b);
  expect(revisions).toEqual(['first','second']);
  expect(queuedLocalMessages('mission')[1].heldAt).toBeDefined();
  edit.finish(true);
  await vi.advanceTimersByTimeAsync(0);
  expect(revisions.at(-1)).toBe('prior draft');
  expect(queuedLocalMessages('mission')[1].heldAt).toBeUndefined();
 }finally{dispose();}
});
it('checks editor ownership inside the queue lock after a later input',async()=>{
 const id=await enqueueLocalMessage(request,'first');
 const {edit,dispose}=makeEditor();
 try{
  await edit.start({id,text:'first'});
  const pending=edit.saveLocal(async replace=>{
   await enqueueLocalMessage({...request,prompt:'stale'},'stale',{id,replace});
   return true;
  });
  edit.trackDraft('new input');
  await expect(pending).rejects.toThrow('edit changed');
  expect(queuedLocalMessages('mission')[0].text).toBe('first');
  expect(edit.editing()).toBe(id);
 }finally{dispose();}
});
it('edits a queued message in place while holding the queue, then sends in the new order',async()=>{
 await enqueueLocalMessage(request,'message 1');await enqueueLocalMessage({...request,prompt:'message 2'},'message 2');await enqueueLocalMessage({...request,prompt:'message 3'},'message 3');
 const [first,second,third]=queuedLocalMessages('mission');
 const edit=await holdQueuedMessage(second.id);
 expect(edit.text).toBe('message 2');
 stop=startLocalQueueWorker();mocks.active=false;window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch).not.toHaveBeenCalled(); // the queue waits while a message is edited
 await enqueueLocalMessage({...request,prompt:'message 2 (edited)'},'message 2 (edited)',{id:second.id,replace:edit});
 await prioritizeQueuedMessage(third.id);
 expect(queuedLocalMessages('mission').map(r=>r.text)).toEqual(['message 3','message 1','message 2 (edited)']);
 await vi.advanceTimersByTimeAsync(4000);
 expect(mocks.launch.mock.calls.map(c=>c[0].prompt)).toEqual(['message 3','first','message 2 (edited)']);
 expect(first.id).toBeTruthy();
});
it('refuses an edit once the message was sent, and a released hold no longer blocks the queue',async()=>{
 await enqueueLocalMessage(request,'only');const [row]=queuedLocalMessages('mission');
 const hold=await holdQueuedMessage(row.id);await hold.release();
 stop=startLocalQueueWorker();mocks.active=false;window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 await expect(enqueueLocalMessage(request,'too late',{id:row.id,replace:hold})).rejects.toThrow('already sent');
});
it('an abandoned hold expires instead of blocking the queue forever',async()=>{
 await enqueueLocalMessage(request,'first');const [row]=queuedLocalMessages('mission');
 await holdQueuedMessage(row.id);
 stop=startLocalQueueWorker();mocks.active=false;
 window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch).not.toHaveBeenCalled();
 vi.setSystemTime(Date.now()+16*60_000);
 window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
});
it('an in-place edit keeps images whose marker is still in the text',async()=>{
 const text='look [Image #1] [Uploaded: /work/.paloma/images/a.png]';
 await enqueueLocalMessage({...request,prompt:text,imagePaths:['/work/.paloma/images/a.png']},text);
 const [row]=queuedLocalMessages('mission');
 const edited='look closer [Image #1] [Uploaded: /work/.paloma/images/a.png]';
 await enqueueLocalMessage({...request,prompt:edited,imagePaths:[]},edited,{id:row.id,replace:await holdQueuedMessage(row.id)});
 expect(queuedLocalMessages('mission')[0].request.imagePaths).toEqual(['/work/.paloma/images/a.png']);
 await enqueueLocalMessage({...request,prompt:'no image',imagePaths:[]},'no image',{id:row.id,replace:await holdQueuedMessage(row.id)});
 expect(queuedLocalMessages('mission')[0].request.imagePaths).toEqual([]);
});
it('continues a turn cut by the connection once Core accepts its result, without asking',async()=>{
 mocks.active=false;
 mocks.follow.mockResolvedValueOnce({text:'Working on it.\n\nAPI Error: Can\'t reach the API server — check your internet or DNS (ENOTFOUND)',done:true,exit_code:0,resumed:true});
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');await vi.advanceTimersByTimeAsync(3000);
 expect(mocks.status.mock.calls[0][1]).toBe('interrupted');
 expect(mocks.launch.mock.calls.map(call=>call[0].prompt)).toEqual(['first',resumedPrompt('first','connection'),'second']);
 expect(mocks.failure).not.toHaveBeenCalledWith('mission',expect.stringContaining('API Error'));
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('continues a cut turn after the computer was away and Core had closed its run',async()=>{
 mocks.active=false;
 mocks.follow.mockResolvedValueOnce({text:'API Error: Can\'t reach the API server — check your internet or DNS (ENOTFOUND)',done:true,exit_code:0,resumed:true});
 mocks.append.mockRejectedValueOnce(new Error('409 Local execution already ended or moved'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');await vi.advanceTimersByTimeAsync(3000);
 expect(mocks.launch.mock.calls.map(call=>call[0].prompt)).toEqual(['first',resumedPrompt('first','connection'),'second']);
 expect([...mocks.store.keys()].some(key=>key.includes(':recovered:'))).toBe(true);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('stops continuing by itself when the connection keeps cutting the turn',async()=>{
 mocks.active=false;
 mocks.follow.mockResolvedValue({text:'API Error: Connection error. (ECONNRESET)',done:true,exit_code:0,resumed:true});
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(65000);
 expect(mocks.launch).toHaveBeenCalledTimes(4);
 expect(mocks.status.mock.calls.at(-1)?.[1]).toBe('awaiting_user');
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('keeps a message queued while offline and sends it when the connection returns',async()=>{
 mocks.active=false;mocks.poll.mockRejectedValueOnce(new TypeError('Load failed'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(100);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'queued',error:expect.stringContaining('connection')});
 expect(mocks.launch).not.toHaveBeenCalled();
 window.dispatchEvent(new Event('online'));await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('Send now retries the message that needs attention before the ones behind it',async()=>{
 mocks.active=false;mocks.append.mockRejectedValue(new Error('409 Local execution already ended or moved'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');await vi.advanceTimersByTimeAsync(2500);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'error',interrupted:true});
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 mocks.append.mockResolvedValue(undefined);
 await sendQueuedNow('mission');await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch.mock.calls.map(call=>call[0].prompt)).toEqual(['first','first','second']);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('a turn that only waits for a background task yields to a waiting message after ten minutes',async()=>{
 mocks.poll.mockImplementation(async()=>({done:!mocks.active,waiting_since:mocks.active?Date.now()-5*60_000:null}));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(31000);
 expect(mocks.stopNative).not.toHaveBeenCalled();
 mocks.poll.mockImplementation(async()=>({done:!mocks.active,waiting_since:mocks.active?Date.now()-11*60_000:null}));
 await vi.advanceTimersByTimeAsync(31000);
 expect(mocks.stopNative).toHaveBeenCalledWith('mission',{cancelWakeups:false});
 expect(mocks.launch).toHaveBeenCalledTimes(1);
});
it('a followed turn that only waits for a background task yields to the message behind it',async()=>{
 mocks.active=false;let finish!:(value:unknown)=>void;
 mocks.follow.mockImplementationOnce(()=>new Promise(resolve=>finish=resolve));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(50);
 mocks.active=true;mocks.stopNative.mockImplementation(async()=>{mocks.active=false;finish({text:'Partial',done:true,exit_code:0,resumed:true});});
 mocks.poll.mockImplementation(async()=>({done:!mocks.active,waiting_since:mocks.active?Date.now()-11*60_000:null}));
 await enqueueLocalMessage({...request,prompt:'second'},'second');await vi.advanceTimersByTimeAsync(31000);
 expect(mocks.stopNative).toHaveBeenCalledWith('mission',{cancelWakeups:false});
 expect(mocks.launch.mock.calls.map(call=>call[0].prompt)).toEqual(['first','second']);
});
it('sends again a message that failed only because nothing could be reached',async()=>{
 mocks.active=false;
 const id=await enqueueLocalMessage(request,'first');
 for(const rows of mocks.store.values())if(Array.isArray(rows))for(const row of rows)if(row.id===id){row.state='error';row.error='error sending request for url (https://core/api/control/missions/mission/client-run)';}
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('sends again, after checking the previous run, a launch that met a restarting Core',async()=>{
 mocks.active=false;mocks.launch.mockRejectedValueOnce(new Error('Could not inspect previous run (502 Bad Gateway): error code: 502'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await enqueueLocalMessage({...request,prompt:'second'},'second');await vi.advanceTimersByTimeAsync(3000);
 expect(mocks.recover).toHaveBeenCalledWith('mission');
 expect(mocks.launch.mock.calls.map(call=>call[0].prompt)).toEqual(['first','first','second']);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('keeps an uncertain launch fenced while the previous agent cannot be confirmed stopped',async()=>{
 mocks.active=false;mocks.launch.mockRejectedValueOnce(new Error('503 Service Unavailable'));mocks.recover.mockRejectedValue(new Error('agent still running'));
 stop=startLocalQueueWorker();await enqueueLocalMessage(request,'first');await vi.advanceTimersByTimeAsync(65000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'dispatching',error:expect.stringContaining('uncertain')});
});

it('does not replay a delegated message after completion when its server acknowledgement was lost',async()=>{
 mocks.active=false;
 const id=crypto.randomUUID();
 stop=startLocalQueueWorker();
 await enqueueLocalMessage(request,'delegated',{id,delegated:true,waiting:false});
 await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
 await enqueueLocalMessage(request,'delegated',{id,delegated:true,waiting:false});
 await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('keeps a busy-directory child queued and retries after the directory is released',async()=>{
 mocks.active=false;mocks.launch.mockRejectedValueOnce(new Error('Local launch deferred: directory busy'));
 await enqueueLocalMessage(request,'first',{delegated:true});
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'queued',error:expect.stringContaining('release this directory')});
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 await vi.advanceTimersByTimeAsync(31000);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('Send now preserves a scheduled continuation while stopping the preceding process',async()=>{
 await enqueueLocalMessage({...request,prompt:'scheduled continuation'},'scheduled continuation',{scheduled:true,delegated:true});
 mocks.stopNative.mockImplementation(async(mission,options)=>{
  mocks.active=false;
  if(options?.cancelWakeups!==false)await import('../src/localMessageQueue').then(m=>m.cancelQueuedWakeups(mission));
 });
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);
 await sendQueuedNow('mission');await vi.advanceTimersByTimeAsync(1500);
 expect(mocks.stopNative).toHaveBeenCalledWith('mission',{cancelWakeups:false});
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0].prompt).toBe('scheduled continuation');
});

it('fences a fetched wake-up across Stop, Core acknowledgement and replay',async()=>{
 const before=await captureWakeupFences();
 const token=await cancelQueuedWakeups('mission');
 const during=await captureWakeupFences();
 const stale=crypto.randomUUID();
 await enqueueLocalMessage(request,'old wake',{id:stale,delegated:true,scheduled:true,wakeupFence:before.mission});
 expect(queuedLocalMessages('mission')).toEqual([]);
 await confirmWakeupStops([{mission:'mission',token}]);
 await enqueueLocalMessage(request,'in-flight wake',{delegated:true,scheduled:true,wakeupFence:during.mission});
 expect(queuedLocalMessages('mission')).toEqual([]);
 const after=await captureWakeupFences();
 await enqueueLocalMessage(request,'replayed old wake',{id:stale,delegated:true,scheduled:true,wakeupFence:after.mission});
 expect(queuedLocalMessages('mission')).toEqual([]);
 await enqueueLocalMessage(request,'new wake',{delegated:true,scheduled:true,wakeupFence:after.mission});
 expect(queuedLocalMessages('mission').map(r=>r.text)).toEqual(['new wake']);
});
it('keeps a newer Stop fenced when an older cancellation acknowledgement arrives',async()=>{
 const older=await cancelQueuedWakeups('mission');
 await cancelQueuedWakeups('mission');
 await confirmWakeupStops([{mission:'mission',token:older}]);
 const fences=await captureWakeupFences();
 expect(fences.mission.blocked).toBe(true);
 await enqueueLocalMessage(request,'late',{delegated:true,scheduled:true,wakeupFence:fences.mission});
 expect(queuedLocalMessages('mission')).toEqual([]);
});
it('settles a scheduled local result using its occurrence identity',async()=>{
 mocks.active=false;
 const id=await enqueueLocalMessage(request,'wake',{scheduled:true});
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.status).toHaveBeenCalledWith('mission','awaiting_user',expect.anything(),id);
});
it('keeps a scheduled occurrence running across connection recovery and settles the final result',async()=>{
 mocks.active=false;
 mocks.follow.mockResolvedValueOnce({text:'API Error: Connection error. (ECONNRESET)',done:true,exit_code:1,resumed:true});
 const id=await enqueueLocalMessage(request,'wake',{scheduled:true});
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(3000);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(mocks.status.mock.calls[0]).toEqual(['mission','interrupted',expect.anything()]);
 expect(mocks.status.mock.calls[1]).toEqual(['mission','awaiting_user',expect.anything(),id]);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});
it('settles a scheduled occurrence when connection retries are exhausted',async()=>{
 mocks.active=false;
 mocks.follow.mockResolvedValue({text:'API Error: Connection error. (ECONNRESET)',done:true,exit_code:1,resumed:true});
 const id=await enqueueLocalMessage(request,'wake',{scheduled:true});
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(65000);
 expect(mocks.launch).toHaveBeenCalledTimes(4);
 expect(mocks.status.mock.calls.slice(0,3).every(call=>call.length===3)).toBe(true);
 expect(mocks.status.mock.calls.at(-1)).toEqual(['mission','failed',expect.anything(),id]);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('Stop removes a dispatch claim while reopening and prevents a late native launch',async()=>{
 mocks.active=false;mocks.acknowledged=true;
 let release!:()=>void;mocks.reopen.mockImplementation(()=>new Promise<void>(resolve=>release=resolve));
 await enqueueLocalMessage(request,'wake',{scheduled:true,delegated:true});
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(100);
 expect(queuedLocalMessages('mission')[0].state).toBe('dispatching');
 await cancelQueuedWakeups('mission');release();await vi.advanceTimersByTimeAsync(100);
 expect(mocks.launch).not.toHaveBeenCalled();expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('recognizes Antigravity network and transient high-traffic errors and backs off before resuming',async()=>{
 expect(cutByConnection({text:'Partial',error:'There was a network issue connecting to the server, please try again. (response may be truncated)'})).toBe(true);
 expect(cutByConnection({text:'Partial',error:'Our servers are experiencing high traffic right now, please try again in a minute.'})).toBe(true);
 expect(cutByConnection({text:'Partial',error:'agent executor error: read tcp: read: no route to host'})).toBe(true);
 expect(cutByConnection({text:'Partial',error:'API error (attempt 1): UNAVAILABLE (code 503): The service is currently unavailable.'})).toBe(true);
 expect(cutByConnection({text:'Partial',error:'Unrecognized transient failure',retryable:true})).toBe(true);
 expect(cutByConnection({text:'Partial',error:'You have hit your usage limit · resets 9pm',retryable:true})).toBe(false);

 mocks.active=false;
 mocks.follow.mockResolvedValueOnce({
  text:'Step 1080 partial output',
  done:true,
  exit_code:1,
  error:'There was a network issue connecting to the server, please try again. (response may be truncated) (agent executor error: read: no route to host)',
  retryable:true,
  resumed:true,
 });
 stop=startLocalQueueWorker();
 await enqueueLocalMessage({...request,harness:'antigravity',bin:'agy'},'first');
 await vi.advanceTimersByTimeAsync(100);
 // First launch ran and was requeued with a 1s connection backoff; it does not relaunch at 100ms.
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.status).toHaveBeenCalledWith('mission','interrupted',expect.anything());
 expect(mocks.failure).toHaveBeenCalledWith('mission',null);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'queued',autoResumed:true,cut:'connection',resumes:1});
 await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(mocks.launch.mock.calls[1][0].prompt).toBe(resumedPrompt('first','connection'));
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('does not append duplicate identical assistant bubbles when an auto-resumed turn repeats its summary',async()=>{
 mocks.active=false;
 mocks.follow
  .mockResolvedValueOnce({
   text:'Tout est déjà terminé, signé et poussé.',
   done:true,
   exit_code:1,
   error:'There was a network issue connecting to the server, please try again.',
   retryable:true,
   resumed:true,
  })
  .mockResolvedValueOnce({
   text:'Tout est déjà terminé, signé et poussé.',
   done:true,
   exit_code:0,
   resumed:true,
  });
 stop=startLocalQueueWorker();
 await enqueueLocalMessage({...request,harness:'antigravity',bin:'agy'},'first');
 await vi.advanceTimersByTimeAsync(2500);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 const assistantAppends=mocks.append.mock.calls.filter(c=>c[1]==='assistant');
 expect(assistantAppends).toHaveLength(1);
 expect(assistantAppends[0][2]).toBe('Tout est déjà terminé, signé et poussé.');
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('auto-resumes an Antigravity turn that ended while a background task was still running',async()=>{
 expect(cutByConnection({
  text:'I am verifying the Lean 4.31.0 reference proof for succinct-safe and will continue creating the three new task families once the check completes.',
  error:'Antigravity ended its headless turn while background task(s) ddd67091-4a2f-4fba-b905-7a8144dee4eb/task-2964 were still running; resume this conversation to inspect task logs or re-run foreground commands',
 })).toBe(true);

 mocks.active=false;
 mocks.follow.mockResolvedValueOnce({
  text:'I am verifying the Lean 4.31.0 reference proof for succinct-safe and will continue creating the three new task families once the check completes.',
  done:true,
  exit_code:1,
  error:'Antigravity ended its headless turn while background task(s) ddd67091-4a2f-4fba-b905-7a8144dee4eb/task-2964 were still running; resume this conversation to inspect task logs or re-run foreground commands',
  retryable:true,
  resumed:true,
 });
 stop=startLocalQueueWorker();
 await enqueueLocalMessage({...request,harness:'antigravity',bin:'agy'},'first');
 await vi.advanceTimersByTimeAsync(100);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.status).toHaveBeenCalledWith('mission','interrupted',expect.anything());
 expect(queuedLocalMessages('mission')[0]).toMatchObject({state:'queued',autoResumed:true,cut:'background',resumes:1});
 await vi.advanceTimersByTimeAsync(1000);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(mocks.launch.mock.calls[1][0].prompt).toBe(resumedPrompt('first','background'));
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('requeues without flashing an error when a Send now launch briefly races an active non-terminal run on Core',async()=>{
 mocks.active=false;
 mocks.launch.mockRejectedValueOnce(new Error('Local launch rejected: 409: mission 123 already has non-terminal run abc generation 1'));
 stop=startLocalQueueWorker();
 await enqueueLocalMessage(request,'send-now-msg');
 await vi.advanceTimersByTimeAsync(50);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')[0].state).toBe('queued');
 expect(queuedLocalMessages('mission')[0].error).toBeUndefined();
 await vi.advanceTimersByTimeAsync(500);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});



it.each(['high', null])('uses the current Antigravity effort at dispatch, including default (%s)',async(effort)=>{
 await enqueueLocalMessage({...request,harness:'antigravity',bin:'agy',model:'agy-demo',effort:'low'},'queued before settings change');
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(10);
 expect(mocks.launch).not.toHaveBeenCalled();
 mocks.effort=effort;mocks.active=false;
 window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(10);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0]).toMatchObject({harness:'antigravity',model:'agy-demo',effort:effort??undefined,sessionId:'latest'});
});

it.each(['xhigh', 'max', null])('uses the current Claude Code effort at dispatch for Fable 5.2 / Mythos 5.2 (%s)',async(effort)=>{
 await enqueueLocalMessage({...request,harness:'claudecode',bin:'claude',model:'claude-fable-5-2',effort:'low'},'queued before settings change');
 stop=startLocalQueueWorker();await vi.advanceTimersByTimeAsync(10);
 expect(mocks.launch).not.toHaveBeenCalled();
 mocks.effort=effort;mocks.active=false;
 window.dispatchEvent(new Event('orb:queue-wake'));await vi.advanceTimersByTimeAsync(10);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0]).toMatchObject({harness:'claudecode',model:'claude-fable-5-2',effort:effort??undefined,sessionId:'latest'});
});

it('syncs durable cross-tab tombstones via BroadcastChannel and normalizes discriminated LocalQueueEntry variants (SM-23)', async () => {
 const listeners = new Map<string, Set<(ev: { data: unknown }) => void>>();
 class FakeBroadcastChannel {
  constructor(public name: string) {
   if (!listeners.has(name)) listeners.set(name, new Set());
  }
  addEventListener(_type: string, fn: (ev: { data: unknown }) => void) {
   listeners.get(this.name)!.add(fn);
  }
  postMessage(data: unknown) {
   for (const fn of listeners.get(this.name) ?? []) fn({ data });
  }
  close() {}
 }
 vi.stubGlobal('BroadcastChannel', FakeBroadcastChannel);

 await enqueueLocalMessage(request, 'tab-a-first');
 await enqueueLocalMessage({ ...request, prompt: 'tab-a-second' }, 'tab-a-second');
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(20);
 const initial = queuedLocalMessages('mission');
 expect(initial).toHaveLength(2);

 // Simulate Tab B writing a durable tombstone for `tab-a-first` in IndexedDB and broadcasting `orb:local-queue`.
 const key = `followups:account:${mocks.version}`;
 const saved = mocks.store.get(key) as { id: string; kind: string }[];
 expect(saved).toHaveLength(2);
 expect(saved[0].kind).toBe('queued');
 mocks.store.set(`${key}:tombstones`, [initial[0].id]);
 new FakeBroadcastChannel('orb:local-queue').postMessage({ key, tabId: 'tab-b' });
 await vi.advanceTimersByTimeAsync(20);

 expect(queuedLocalMessages('mission').map(r => r.text)).toEqual(['tab-a-second']);
 vi.unstubAllGlobals();
});

it('classifies typed 409 conflict codes deterministically without misclassifying terminal_conflict as retryable race (SM-23 / SM-26)', async () => {
 mocks.active = false;
 const terminalErr = Object.assign(new Error('409 terminal'), {
  status: 409,
  detail: JSON.stringify({ code: 'terminal_conflict', message: 'Mission already completed' }),
 });
 mocks.launch.mockRejectedValueOnce(terminalErr);
 stop = startLocalQueueWorker();
 await enqueueLocalMessage(request, 'after-terminal');
 await vi.advanceTimersByTimeAsync(200);
 // `terminal_conflict` must NOT loop as an `active_run_conflict` 400ms race retry; it surfaces an operator-visible dispatch failure.
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')[0].state).toBe('dispatching');
 expect(queuedLocalMessages('mission')[0].error).toBeTruthy();
});

it('automatically heals a pre-launch placement-mismatch error once client placement matches the bound cwd', async () => {
 mocks.active = false;
 const key = `followups:account:${mocks.version}`;
 mocks.store.set(key, [
  {
   id: 'e929-queued',
   mission: 'mission',
   text: 'fix layout',
   state: 'error',
   error: 'Error: This conversation changed machines or folders. Remove this message and send it again.',
   createdAt: 1,
   request: { ...request, prompt: 'fix layout' },
  },
 ]);
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(100);
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0].prompt).toBe('fix layout');
 expect(queuedLocalMessages('mission')).toEqual([]);
});

it('settles local-only and unsynced local-origin follow-ups cleanly when Core lacks local-origin endpoints', async () => {
 mocks.active = false;
 const missingErr = Object.assign(new Error('404 Mission not found'), { status: 404 });
 mocks.append.mockRejectedValue(missingErr);
 mocks.status.mockRejectedValue(missingErr);
 let localOnly = true;
 (window as any).__TAURI_INTERNALS__ = {
  invoke: vi.fn(async (command: string) => {
   if (command === 'local_origin_list') {
    return [{
     id: 'mission',
     status: 'failed',
     placement_kind: 'client',
     tags: ['placement:client'],
     local_sync_pending: true,
     local_sync_local_only: localOnly,
    }];
   }
   return null;
  }),
 };
 try {
  stop = startLocalQueueWorker();
  await enqueueLocalMessage({ ...request, harness: 'opencode', bin: 'opencode', prompt: 'Continue in ~/work/folio' }, 'Resume');
  await vi.advanceTimersByTimeAsync(100);
  expect(mocks.launch).toHaveBeenCalledTimes(1);
  expect(mocks.launch.mock.calls[0][0]).toMatchObject({
   harness: 'opencode',
   prompt: 'Continue in ~/work/folio',
   displayPrompt: 'Resume',
  });
  expect(mocks.append).not.toHaveBeenCalled();
  expect(mocks.status).not.toHaveBeenCalled();
  expect(queuedLocalMessages('mission')).toHaveLength(0);

  localOnly = false;
  await enqueueLocalMessage({ ...request, harness: 'opencode', bin: 'opencode', prompt: 'Follow-up turn' }, 'Follow-up turn');
  await vi.advanceTimersByTimeAsync(100);
  expect(mocks.launch).toHaveBeenCalledTimes(2);
  expect(queuedLocalMessages('mission')).toHaveLength(0);
 } finally {
  delete (window as any).__TAURI_INTERNALS__;
 }
});

it('does not re-append user_message when re-attaching a persisted userSynced accepted row and recovers on no local run', async () => {
 mocks.active = false;
 const key = 'followups:account:1';
 mocks.store.set(key, [{
  id: '00000000-0000-4000-8000-000000000080',
  mission: 'mission',
  text: 'already synced prompt',
  request: { ...request, prompt: 'already synced prompt' },
  kind: 'accepted',
  userSynced: true,
  receipt: { run_id: 'run-1', generation: 1 },
 }]);
 mocks.follow.mockRejectedValueOnce(new Error('no local run'));
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(100);
 expect(mocks.recover).toHaveBeenCalledWith('mission');
 // Must not re-append user_message for the already-synced message on re-attach or auto-resume.
 const userAppends = mocks.append.mock.calls.filter(
  (call: unknown[]) => call[1] === 'user' && call[3] === '00000000-0000-4000-8000-000000000080',
 );
 expect(userAppends).toHaveLength(0);
 // Recovery auto-resumes the lost turn once and settles cleanly.
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('recovers orphaned Core active status when pollLocal reports done so queued follow-ups do not deadlock', async () => {
 mocks.active = true;
 mocks.poll.mockResolvedValue({ done: true, exit_code: 0, text: 'Done' });
 mocks.recover.mockImplementationOnce(async () => { mocks.active = false; });
 (window as any).__TAURI_INTERNALS__ = {
  invoke: vi.fn(async (cmd: string) => cmd === 'local_origins_list' ? [] : undefined),
 };
 try {
  stop = startLocalQueueWorker();
  await enqueueLocalMessage({ ...request, prompt: 'Check after reboot' }, 'Check after reboot');
  await vi.advanceTimersByTimeAsync(100);
  expect(mocks.recover).toHaveBeenCalledWith('mission');
  await vi.advanceTimersByTimeAsync(3100);
  expect(mocks.launch).toHaveBeenCalledTimes(1);
  expect(queuedLocalMessages('mission')).toHaveLength(0);
 } finally {
  delete (window as any).__TAURI_INTERNALS__;
 }
});

it('uses receipt run_id as deterministic assistant transcript event id for deduplication', async () => {
 mocks.active = false;
 mocks.launch.mockResolvedValueOnce({ run_id: '11111111-2222-4333-8444-555555555555', generation: 2 });
 mocks.follow.mockResolvedValueOnce({ done: true, text: 'Final answer', exit_code: 0 });
 stop = startLocalQueueWorker();
 await enqueueLocalMessage({ ...request, prompt: 'Go' }, 'Go');
 await vi.advanceTimersByTimeAsync(100);
 const assistantCall = mocks.append.mock.calls.find((call: unknown[]) => call[1] === 'assistant');
 expect(assistantCall?.[3]).toBe('11111111-2222-4333-8444-555555555555');
});

it('does not erase an optimistically enqueued message when a concurrent tick reads pre-write storage', async () => {
 mocks.active = true;
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(0);
 // Hold the queue lock so enqueueLocalMessage publishes its optimistic entry
 // before persisting, while a concurrent tick reads pre-write storage.
 let releaseLock!: () => void;
 const origRequest = navigator.locks.request;
 let held = false;
 Object.defineProperty(navigator, 'locks', {
  configurable: true,
  value: {
   request: async (key: string, options: unknown, fn?: (lock: unknown) => unknown) => {
    if (!held && typeof options === 'function') {
     held = true;
     await new Promise<void>(resolve => { releaseLock = resolve; });
    }
    return origRequest(key, options as any, fn as any);
   },
  },
 });
 const pending = enqueueLocalMessage({ ...request, prompt: 'Keep visible' }, 'Keep visible', { waiting: true });
 expect(queuedLocalMessages('mission').map(r => r.text)).toEqual(['Keep visible']);
 // Trigger a concurrent tick while enqueueLocalMessage is waiting on the lock.
 window.dispatchEvent(new Event('orb:queue-wake'));
 await vi.advanceTimersByTimeAsync(20);
 // The optimistic row must remain visible until storage persistence finishes.
 expect(queuedLocalMessages('mission').map(r => r.text)).toEqual(['Keep visible']);
 releaseLock();
 await pending;
 expect(queuedLocalMessages('mission').map(r => r.text)).toEqual(['Keep visible']);
});

it('automatically retries Cloudflare 521 pre-launch rejection and recovers stuck 521 dispatching rows', async () => {
 mocks.active = false;
 mocks.launch.mockRejectedValueOnce(new Error('Local launch rejected: local_wakeups_cancel failed with status 521'));
 stop = startLocalQueueWorker();
 await enqueueLocalMessage({ ...request, prompt: 'Relay improvements' }, 'Relay improvements');
 await vi.advanceTimersByTimeAsync(100);
 // Must stay queued (waiting for connection), never stuck in "Launch outcome uncertain".
 expect(queuedLocalMessages('mission')[0]).toMatchObject({ state: 'queued', error: 'Waiting for the connection to come back.' });
 await vi.advanceTimersByTimeAsync(3500);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('recovers a previously-persisted dispatching row stuck on HTTP 521', async () => {
 mocks.active = false;
 const key = `followups:account:${mocks.version}`;
 mocks.store.set(key, [{
  id: '00000000-0000-4000-8000-000000000521',
  mission: 'mission',
  text: 'Stuck on 521',
  request: { ...request, prompt: 'Stuck on 521' },
  kind: 'dispatching',
  error: 'Launch outcome uncertain. Retry will check that the previous run stopped. Error: local_wakeups_cancel failed with status 521',
 }]);
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(200);
 expect(mocks.recover).toHaveBeenCalledWith('mission');
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('replayWakeupStops confirms cancelled fences immediately and retires 404 deleted-mission fences', async () => {
 const tokenOk = await cancelQueuedWakeups('mission-ok');
 const tokenGone = await cancelQueuedWakeups('mission-gone');
 const tokenRetry = await cancelQueuedWakeups('mission-521');
 const replay = vi.fn(async (mission: string, token: string) => {
  if (mission === 'mission-ok') return { cancelled: [{ mission, token }] };
  if (mission === 'mission-gone') throw new Error('local_wakeups_cancel failed with status 404');
  throw new Error('local_wakeups_cancel failed with status 521');
 });
 await expect(replayWakeupStops(replay, () => true)).rejects.toThrow('status 521');
 const fences = await captureWakeupFences();
 expect(fences['mission-ok']).toEqual({ token: tokenOk, blocked: false });
 expect(fences['mission-gone']).toEqual({ token: tokenGone, blocked: false });
 expect(fences['mission-521']).toEqual({ token: tokenRetry, blocked: true });
});

it('settles an empty-text failed turn with tool activities when Core rejects empty assistant content, unblocking queued follow-ups', async () => {
 mocks.active = false;
 mocks.append.mockImplementation(async (_id: string, role: string, content: string) => {
  if (role === 'assistant' && !content.trim()) {
   throw new Error('400 {"error":"Valid role and non-empty content required","message":"Valid role and non-empty content required"}');
  }
 });
 const key = `followups:account:${mocks.version}`;
 mocks.store.set(key, [
  {
   id: 'eefb549d-7a17-48e4-b173-7fda80bd3090',
   mission: 'mission',
   text: 'Your previous turn was interrupted before it finished.',
   request: { ...request, harness: 'antigravity', bin: 'agy', prompt: 'Your previous turn was interrupted before it finished.' },
   kind: 'accepted',
   userSynced: true,
   error: 'Saved locally; could not finish syncing: Error: 400 {"error":"Valid role and non-empty content required"}',
   receipt: { run_id: '8ec18730-81f2-41a3-be68-427afb0fdcc2', generation: 15 },
   resultId: '8ec18730-81f2-41a3-be68-427afb0fdcc2',
   result: {
    done: true,
    text: '',
    exit_code: 3,
    error: 'Antigravity turn failed',
    activities: [
     { id: 'antigravity:status', kind: 'status', label: 'Working' },
     { id: 'agy-1', kind: 'tool', tool_name: 'read_file', done: true },
    ],
   },
  },
  {
   id: '770afb58-6c60-4bd5-813a-d52332ed3da0',
   mission: 'mission',
   text: 'Follow-up after failed turn',
   request: { ...request, harness: 'antigravity', bin: 'agy', prompt: 'Follow-up after failed turn' },
   kind: 'queued',
  },
 ]);
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(200);
 expect(mocks.status).toHaveBeenCalledWith('mission', 'failed', expect.objectContaining({ run_id: '8ec18730-81f2-41a3-be68-427afb0fdcc2' }));
 expect(mocks.launch).toHaveBeenCalledTimes(1);
 expect(mocks.launch.mock.calls[0][0].prompt).toBe('Follow-up after failed turn');
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('skips assistant client-transcript call completely when empty-text turn only has status placeholders', async () => {
 mocks.active = false;
 mocks.follow.mockResolvedValueOnce({
  done: true,
  text: '   ',
  exit_code: 1,
  error: 'Antigravity turn failed',
  activities: [{ id: 'antigravity:status', kind: 'status', label: 'Thinking' }],
 });
 stop = startLocalQueueWorker();
 await enqueueLocalMessage({ ...request, harness: 'antigravity', bin: 'agy', prompt: 'Run' }, 'Run');
 await vi.advanceTimersByTimeAsync(100);
 const assistantAppends = mocks.append.mock.calls.filter((call: unknown[]) => call[1] === 'assistant');
 expect(assistantAppends).toHaveLength(0);
 expect(mocks.status).toHaveBeenCalledWith('mission', 'failed', expect.anything());
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('surfaces deterministic Core accounts pre-launch refusals cleanly without Launch outcome uncertain', async () => {
 mocks.active = false;
 const refusal = 'Core accounts: Every Antigravity account Orb Core can lend is out of quota, waiting for Google verification, or signed out. Try again after a quota resets, or use Local login.';
 mocks.launch.mockRejectedValueOnce(new Error(refusal));
 stop = startLocalQueueWorker();
 await enqueueLocalMessage({ ...request, harness: 'antigravity', bin: 'agy', prompt: 'so did we lose accuracy?' }, 'so did we lose accuracy?');
 await vi.advanceTimersByTimeAsync(100);
 const row = queuedLocalMessages('mission')[0];
 expect(row).toMatchObject({ state: 'error', error: refusal });
 expect(row?.error).not.toContain('Launch outcome uncertain');
});

it('keeps Core accounts transport errors queued and retries automatically when Core becomes reachable', async () => {
 mocks.active = false;
 mocks.launch.mockRejectedValueOnce(new Error('Core accounts: could not reach Core for an Antigravity account (connection reset).'));
 stop = startLocalQueueWorker();
 await enqueueLocalMessage({ ...request, harness: 'antigravity', bin: 'agy', prompt: 'retry me' }, 'retry me');
 await vi.advanceTimersByTimeAsync(100);
 expect(queuedLocalMessages('mission')[0]).toMatchObject({ state: 'queued', error: 'Waiting for the connection to come back.' });
 await vi.advanceTimersByTimeAsync(3500);
 expect(mocks.launch).toHaveBeenCalledTimes(2);
 expect(queuedLocalMessages('mission')).toHaveLength(0);
});

it('normalizes legacy persisted dispatching pre-spawn refusal rows into clean error state on read()', async () => {
 mocks.active = false;
 const refusal = 'Core accounts: Every Antigravity account Orb Core can lend is out of quota, waiting for Google verification, or signed out.';
 const legacyId = await enqueueLocalMessage({ ...request, harness: 'antigravity', bin: 'agy', prompt: 'legacy stuck' }, 'legacy stuck');
 const uncertainId = await enqueueLocalMessage({ ...request, harness: 'antigravity', bin: 'agy', prompt: 'real uncertain' }, 'real uncertain');
 const storedRows = mocks.store.get('followups:account:1') as Array<Record<string, unknown>>;
 Object.assign(storedRows[0]!, {
  kind: 'dispatching',
  claimedAt: Date.now() - 60_000,
  error: `Launch outcome uncertain. Retry will check that the previous run stopped. Error: ${refusal}`,
 });
 Object.assign(storedRows[1]!, {
  kind: 'dispatching',
  claimedAt: Date.now() - 60_000,
  error: 'Launch outcome uncertain. Retry will check that the previous run stopped. Error: connection lost',
 });
 stop = startLocalQueueWorker();
 await vi.advanceTimersByTimeAsync(100);
 const [first, second] = queuedLocalMessages('mission');
 expect(first).toMatchObject({ id: legacyId, state: 'error', error: refusal });
 expect(first?.claimedAt).toBeUndefined();
 expect(second).toMatchObject({
  id: uncertainId,
  state: 'dispatching',
  error: 'Launch outcome uncertain. Retry will check that the previous run stopped. Error: connection lost',
 });
 mocks.recover.mockClear();
 await removeQueuedMessage(legacyId);
 expect(mocks.recover).not.toHaveBeenCalled();
 expect(queuedLocalMessages('mission').map(r => r.id)).toEqual([uncertainId]);
});
