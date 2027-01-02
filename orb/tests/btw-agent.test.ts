const sideThreadStore=vi.hoisted(()=>new Map<string,unknown>());
vi.mock('../src/composerDrafts',()=>({
 readComposerDraft:async()=>undefined,
 saveComposerDraft:async()=>{},
 readSideThread:async(key:string)=>sideThreadStore.get(key),
 saveSideThread:async(key:string,value:unknown)=>{sideThreadStore.set(key,structuredClone(value));},
 updateSideThread:async(key:string,updater:(current:any)=>any)=>{
  const next=updater(structuredClone(sideThreadStore.get(key)));
  if(next!==undefined)sideThreadStore.set(key,structuredClone(next));
  return {updated:next!==undefined,value:next};
 },
}));
vi.mock('../src/btwContext',()=>({prepareBtwContext:vi.fn(async(_s:any,context:string)=>({context,cursor:{sequence:10,visibleHash:'hash'}}))}));
import {it,expect,vi,afterEach,beforeEach} from 'vitest';
import {askBtwAgent,btwSession,resetBtwThreadCache,stopBtw,btwTurnEvents} from '../src/btwAgent';
import {startLocal,localBinding,resolveLocalHarnessModel,rememberBinding} from '../src/localAgents';
import {sideQuestionKey} from '../src/sideQuestionStorage';
vi.mock('../src/localAgents',()=>({localBinding:vi.fn(()=>undefined),restoreLocalBindings:async()=>{},localAgentForLaunch:async()=>({id:'opencode',installed:true,path:'/bin/opencode'}),resolveLocalHarnessModel:vi.fn(async(_h:string,_b:string,m?:string)=>m),refreshLocalAgents:async()=>[{id:'opencode',installed:true,path:'/bin/opencode'}],rememberBinding:vi.fn(),startLocal:vi.fn(async()=>({run_id:'run',generation:1})),followLocal:vi.fn(async()=>({text:'Read fixture',done:true,exit_code:0})),stopLocal:vi.fn(),localActivities:()=>[],reconcileLocalRun:vi.fn(async()=>{}),recoverLocalLaunch:vi.fn(async()=>{}),localLiveText:()=> 'Read fixture'}));
import {ApiError,api,getMission,sendMissionMessage,cancelMission} from '../src/api';
vi.mock('../src/api',async original=>({...await original<typeof import('../src/api')>(),api:vi.fn(),getMission:vi.fn(),sendMissionMessage:vi.fn(),cancelMission:vi.fn(),appendClientTranscript:vi.fn(),setClientMissionStatus:vi.fn()}));
vi.mock('../src/stream',async original=>({...await original<typeof import('../src/stream')>(),streamMission:vi.fn(()=>vi.fn()),getMissionEvents:vi.fn(async()=>[{event_type:'assistant_message',content:'Actual response',sequence:1,id:1,timestamp:''}])}));
// These fixtures were written for an OpenCode /btw; the Pi default has its own tests below.
beforeEach(()=>{localStorage.setItem(sideQuestionKey('settings:btw'),JSON.stringify({harness:'opencode',model:'builtin/smart'}));});
afterEach(async()=>{resetBtwThreadCache();sideThreadStore.clear();localStorage.clear();vi.clearAllMocks();const {getMissionEvents,streamMission}=await import('../src/stream');vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Actual response',sequence:1,id:1,timestamp:''}]);vi.mocked(streamMission).mockImplementation(()=>vi.fn());});
it('creates a distinct side agent and never sends to the parent',async()=>{
 vi.mocked(getMission).mockImplementation(async(id)=>({id,status:id==='parent'?'active':'awaiting_user',history:[],tags:[],title:'Main',created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'child'});
 const events:any[]=[];
 await askBtwAgent('parent','Inspect the repo','Main context',[],new AbortController().signal,e=>events.push(e));
 expect(api).toHaveBeenCalledWith('/api/control/missions/parent/btw/agent',expect.objectContaining({body:expect.stringContaining('builtin/smart')}));
 // Placement must come from Core, never a pre-transfer local-origin row.
 expect(getMission).toHaveBeenCalledWith('parent',{coreOnly:true,includeHistory:false});
 expect(btwSession('parent')?.id).toBe('child');expect(events.at(-1).type).toBe('done');expect(sendMissionMessage).not.toHaveBeenCalled();
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValueOnce([]);
 await askBtwAgent('parent','Follow up','New context',[],new AbortController().signal,()=>{});
 expect(sendMissionMessage).toHaveBeenCalledWith('child',expect.stringContaining('New context'),undefined,expect.any(String));
 await stopBtw('parent');expect(cancelMission).toHaveBeenCalledWith('child');
});

it('follows multiple recovered side missions with a fresh sequence boundary',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {getMissionEvents,streamMission}=await import('../src/stream');
 const {watchBtw}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey('recovered-parent'),JSON.stringify({id:'old-side',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:999,afterSequence:9000}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'awaiting_user',history:[],superseded_by_mission_id:id==='old-side'?'middle-side':id==='middle-side'?'new-side':undefined,tags:id==='old-side'?['superseded_by:middle-side']:id==='middle-side'?['superseded_by:new-side']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'user_message',content:'Q',sequence:1,id:1,timestamp:''},{event_type:'assistant_message',content:'Recovered answer',sequence:2,id:2,timestamp:''}]);
 const events:any[]=[];
 await watchBtw('recovered-parent',new AbortController().signal,event=>events.push(event));
 expect(btwSession('recovered-parent')).toMatchObject({id:'new-side',baseline:0,active:false});
 expect(btwSession('recovered-parent')?.afterSequence).toBeUndefined();
 expect(getMissionEvents).toHaveBeenCalledWith('new-side',expect.objectContaining({enough:expect.any(Function)}));
 expect(streamMission).toHaveBeenCalledWith(
  'new-side',
  expect.any(Function),
  expect.any(Function),
  expect.any(Function),
  undefined,
  expect.any(Function),
  expect.any(Function),
  undefined,
  expect.any(Function),
 );
 expect(events.at(-1)).toEqual({type:'done',answer:'Recovered answer'});
});

it('reconnects to a replacement and rejects late events from the old stream',async()=>{
 vi.useFakeTimers();
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {getMissionEvents,streamMission}=await import('../src/stream');
 const {watchBtw,btwThoughts}=await import('../src/btwAgent');
 const callbacks=new Map<string,(event:any)=>void>(),disposes=new Map<string,ReturnType<typeof vi.fn>>();
 let replaced=false,finished=false;
 const receive=vi.fn();
 localStorage.setItem('agent:'+sideQuestionKey('stream-parent'),JSON.stringify({id:'old-stream',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0,afterSequence:500}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:finished?'awaiting_user':'active',history:[],superseded_by_mission_id:id==='old-stream'&&replaced?'new-stream':undefined,tags:id==='old-stream'&&replaced?['superseded_by:new-stream']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockImplementation(async()=>finished?[{event_type:'assistant_message',content:'Final new answer',sequence:1,id:1,timestamp:''}]:[]);
 vi.mocked(streamMission).mockImplementation((id,callback)=>{callbacks.set(id,callback);const dispose=vi.fn();disposes.set(id,dispose);return dispose;});
 const abort=new AbortController();
 const watching=watchBtw('stream-parent',abort.signal,receive);
 try{
  await vi.advanceTimersByTimeAsync(0);
  callbacks.get('old-stream')!({type:'text_delta',data:{content:'Old draft'}});
  callbacks.get('old-stream')!({type:'thinking',data:{content:'Old thought',done:false}});
  replaced=true;
  await vi.advanceTimersByTimeAsync(5000);
  expect(disposes.get('old-stream')).toHaveBeenCalledOnce();
  expect(callbacks.has('new-stream')).toBe(true);
  expect(btwThoughts('stream-parent')).toEqual([]);
  const boundary=receive.mock.calls.length;
  callbacks.get('old-stream')!({type:'text_delta',data:{content:'Late old answer'}});
  expect(receive.mock.calls).toHaveLength(boundary);
  callbacks.get('new-stream')!({type:'text_delta',data:{content:'New draft'}});
  expect(receive).toHaveBeenLastCalledWith({type:'snapshot',text:'New draft',narration:[]});
  finished=true;
  callbacks.get('new-stream')!({type:'mission_status_changed',data:{status:'awaiting_user'}});
  await watching;
  expect(receive).toHaveBeenLastCalledWith({type:'done',answer:'Final new answer'});
  expect(disposes.get('new-stream')).toHaveBeenCalledOnce();
 }finally{abort.abort();await watching.catch(()=>{});vi.useRealTimers();vi.mocked(streamMission).mockImplementation(()=>vi.fn());}
});

it('does not accept the old streamed answer when a replacement completes empty',async()=>{
 vi.useFakeTimers();
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {getMissionEvents,streamMission}=await import('../src/stream');
 const {watchBtw}=await import('../src/btwAgent');
 let replaced=false;
 localStorage.setItem('agent:'+sideQuestionKey('empty-replacement-parent'),JSON.stringify({id:'empty-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:replaced?'awaiting_user':'active',history:[],superseded_by_mission_id:id==='empty-old'&&replaced?'empty-new':undefined,tags:id==='empty-old'&&replaced?['superseded_by:empty-new']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockResolvedValue([]);
 vi.mocked(streamMission).mockImplementation((id,callback)=>{if(id==='empty-old')callback({type:'text_delta',data:{content:'Old answer'}});return vi.fn();});
 const abort=new AbortController();
 const watching=watchBtw('empty-replacement-parent',abort.signal,()=>{});
 const result=expect(watching).rejects.toThrow('No response was captured from the side agent (awaiting_user)');
 try{await vi.advanceTimersByTimeAsync(0);replaced=true;await vi.advanceTimersByTimeAsync(5000);await result;}
 finally{abort.abort();await watching.catch(()=>{});vi.useRealTimers();vi.mocked(streamMission).mockImplementation(()=>vi.fn());}
});

it('refuses cyclic replacement chains without changing the saved session',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {watchBtw}=await import('../src/btwAgent');
 const saved={id:'cycle-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0,afterSequence:88};
 localStorage.setItem('agent:'+sideQuestionKey('cycle-parent'),JSON.stringify(saved));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'completed',history:[],superseded_by_mission_id:id==='cycle-old'?'cycle-new':'cycle-old',tags:[`superseded_by:${id==='cycle-old'?'cycle-new':'cycle-old'}`],title:null,created_at:'',updated_at:''}));
 await expect(watchBtw('cycle-parent',new AbortController().signal,()=>{})).rejects.toThrow('cycle');
 expect(btwSession('cycle-parent')).toEqual(saved);
});

it('preserves a pending replacement after a lookup failure instead of starting another side agent',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const saved={id:'missing-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0,afterSequence:88};
 localStorage.setItem('agent:'+sideQuestionKey('missing-parent'),JSON.stringify(saved));
 vi.mocked(getMission).mockImplementation(async id=>{if(id==='missing-new')throw new ApiError(404,'Not found');return {id,status:'completed',history:[],superseded_by_mission_id:'missing-new',tags:['superseded_by:missing-new'],title:null,created_at:'',updated_at:''};});
 await expect(askBtwAgent('missing-parent','Next','context',[],new AbortController().signal,()=>{})).rejects.toThrow('Recovered side session is unavailable');
 expect(btwSession('missing-parent')).toEqual(saved);
 expect(api).not.toHaveBeenCalled();
 expect(sendMissionMessage).not.toHaveBeenCalled();
});

it('does not save replacement identities after cancellation',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {watchBtw}=await import('../src/btwAgent');
 const abort=new AbortController();
 const saved={id:'cancel-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0};
 localStorage.setItem('agent:'+sideQuestionKey('cancel-parent'),JSON.stringify(saved));
 vi.mocked(getMission).mockImplementation(async id=>{if(id==='cancel-new')abort.abort();return {id,status:'completed',history:[],superseded_by_mission_id:id==='cancel-old'?'cancel-new':undefined,tags:id==='cancel-old'?['superseded_by:cancel-new']:[],title:null,created_at:'',updated_at:''};});
 await expect(watchBtw('cancel-parent',abort.signal,()=>{})).rejects.toThrow('cancelled');
 expect(btwSession('cancel-parent')).toEqual(saved);
});

it('does not save replacement identities after the backend connection changes',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {bumpConnectionVersion}=await import('../src/api');
 const {watchBtw}=await import('../src/btwAgent');
 const saved={id:'connection-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0};
 localStorage.setItem('agent:'+sideQuestionKey('connection-parent'),JSON.stringify(saved));
 vi.mocked(getMission).mockImplementation(async id=>{if(id==='connection-new')bumpConnectionVersion(version=>version+1);return {id,status:'completed',history:[],superseded_by_mission_id:id==='connection-old'?'connection-new':undefined,tags:id==='connection-old'?['superseded_by:connection-new']:[],title:null,created_at:'',updated_at:''};});
 await expect(watchBtw('connection-parent',new AbortController().signal,()=>{})).rejects.toThrow('Connection changed');
 expect(btwSession('connection-parent')).toEqual(saved);
});

it('stops the recovered side agent instead of its superseded predecessor',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 localStorage.setItem('agent:'+sideQuestionKey('stop-parent'),JSON.stringify({id:'stop-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],superseded_by_mission_id:id==='stop-old'?'stop-new':undefined,tags:id==='stop-old'?['superseded_by:stop-new']:[],title:null,created_at:'',updated_at:''}));
 await stopBtw('stop-parent');
 expect(cancelMission).toHaveBeenCalledWith('stop-new');
});

it('sends a follow-up to the recovered session using its own sequence boundary',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {getMissionEvents}=await import('../src/stream');
 localStorage.setItem('agent:'+sideQuestionKey('follow-parent'),JSON.stringify({id:'follow-old',question:'First',harness:'opencode',model:'builtin/smart',local:false,active:false,baseline:0,afterSequence:9000,contextVersion:2,conversationCursor:{sequence:10,visibleHash:'hash'},placement:JSON.stringify([false,undefined,undefined,undefined])}));
 let sent=false;
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='follow-parent'?'active':'awaiting_user',history:[],superseded_by_mission_id:id==='follow-old'?'follow-new':undefined,tags:id==='follow-old'?['superseded_by:follow-new']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockImplementation(async()=>sent?[{event_type:'user_message',content:'Next',sequence:2,id:2,timestamp:''},{event_type:'assistant_message',content:'Follow-up answer',sequence:3,id:3,timestamp:''}]:[{event_type:'assistant_message',content:'Earlier recovered answer',sequence:1,id:1,timestamp:''}]);
 vi.mocked(sendMissionMessage).mockImplementationOnce(async()=>{sent=true;return {} as any;});
 const receive=vi.fn();
 await askBtwAgent('follow-parent','Next','context',[],new AbortController().signal,receive);
 expect(sendMissionMessage).toHaveBeenCalledWith('follow-new',expect.stringContaining('Next'),undefined,expect.any(String));
 expect(api).not.toHaveBeenCalled();
 expect(btwSession('follow-parent')?.afterSequence).toBe(1);
 expect(receive).toHaveBeenLastCalledWith({type:'done',answer:'Follow-up answer'});
});

it('includes the terminal mission reason when a recovered session has no response',async()=>{
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {getMissionEvents}=await import('../src/stream');
 const {watchBtw}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey('reason-parent'),JSON.stringify({id:'reason-old',question:'Q',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'completed',history:[],superseded_by_mission_id:id==='reason-old'?'reason-new':undefined,tags:id==='reason-old'?['superseded_by:reason-new']:[],status_message:'No assistant output recorded',title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockResolvedValue([]);
 await expect(watchBtw('reason-parent',new AbortController().signal,()=>{})).rejects.toThrow('completed: No assistant output recorded');
});
it('a missing agent endpoint fails without falling back to a normal fork',async()=>{
 vi.mocked(getMission).mockResolvedValue({id:'parent',status:'active',history:[],tags:[],title:null,created_at:'',updated_at:''});
 vi.mocked(api).mockRejectedValue(new Error('404'));
 await expect(askBtwAgent('parent','Q','',[],new AbortController().signal,()=>{})).rejects.toThrow('404');
 expect(api).toHaveBeenCalledTimes(1);expect(btwSession('parent')).toBeUndefined();
});

it('launches locally in the parent folder with a fresh session identity',async()=>{
 vi.mocked(localBinding).mockImplementation(id=>id==='local-parent'?{cwd:'/work/shared',harness:'claudecode',bin:'/bin/claude',sessionId:'never-reuse-parent'}:undefined);
 vi.mocked(getMission).mockImplementation(async(id)=>({id,status:id==='local-parent'?'active':'awaiting_user',history:[],placement_kind:id==='local-parent'?'client':undefined,tags:id==='local-parent'?['placement:client']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'local-child',placement_kind:'client',tags:['placement:client']});
 await askBtwAgent('local-parent','Read this folder','context',[],new AbortController().signal,()=>{});
 expect(startLocal).toHaveBeenCalledWith(expect.objectContaining({id:'local-child',cwd:'/work/shared',harness:'opencode',model:'builtin/smart',sessionId:undefined,sharedCwdWith:'local-parent'}));
});

it('does not turn an empty successful exit into a fabricated answer',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValue([]);
 vi.mocked(getMission).mockImplementation(async(id)=>({id,status:id==='empty-parent'?'active':'awaiting_user',history:[],tags:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'empty-child'});
 const receive=vi.fn();
 await expect(askBtwAgent('empty-parent','Q','',[],new AbortController().signal,receive)).rejects.toThrow('No response was captured');
 expect(receive.mock.calls.some(([e])=>e.type==='done')).toBe(false);
});

it('never replays the previous answer underneath a new user question',()=>{
 const event=(sequence:number,event_type:string,content:string)=>({id:sequence,sequence,event_type,content,timestamp:''});
 const previous=event(4,'assistant_message','Previous CI answer');
 const next=event(7,'user_message','Explain Proof.lean');
 expect(btwTurnEvents([next,previous],{baseline:0})).toEqual([]);
 const answer=event(8,'assistant_message','Proof.lean is the entry point');
 expect(btwTurnEvents([answer,next,previous],{baseline:0})).toEqual([answer]);
 expect(btwTurnEvents([previous],{baseline:0,afterSequence:6})).toEqual([]);
});
it('advances the parent cursor only after an accepted send and resets it for a new model',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Actual response',sequence:1,id:1,timestamp:''}]);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='cursor-parent'?'active':'awaiting_user',history:[],tags:[],title:'Main',created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'cursor-child'});
 await askBtwAgent('cursor-parent','Initial','first',[],new AbortController().signal,()=>{});
 expect(btwSession('cursor-parent')?.conversationCursor?.sequence).toBe(10);
 vi.mocked(prepareBtwContext).mockResolvedValueOnce({context:'delta',cursor:{sequence:20,visibleHash:'next'}});
 vi.mocked(sendMissionMessage).mockRejectedValueOnce(new Error('offline'));
 await expect(askBtwAgent('cursor-parent','Next','second',[],new AbortController().signal,()=>{})).rejects.toThrow('offline');
 expect(btwSession('cursor-parent')?.conversationCursor?.sequence).toBe(10);
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toEqual({sequence:10,visibleHash:'hash'});
 localStorage.setItem(sideQuestionKey('settings:btw'),JSON.stringify({harness:'opencode',model:'different'}));
 vi.mocked(api).mockResolvedValue({id:'new-child'});
 await askBtwAgent('cursor-parent','New model','third',[],new AbortController().signal,()=>{});
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toBeUndefined();
});

it('stages context on the committed transfer destination rather than a stale remote job',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Actual response',sequence:1,id:1,timestamp:''}]);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='moved-parent'?'active':'awaiting_user',history:[],tags:[],title:'Main',created_at:'',updated_at:'',remote_job:{node_id:'old-node'},machine_transfer:{destination:{kind:'node',id:'new-node'}}} as any));
 vi.mocked(api).mockResolvedValue({id:'moved-child'});
 await askBtwAgent('moved-parent','Q','latest',[],new AbortController().signal,()=>{});
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[2]).toBe('new-node');
});

it('rejects generated empty-output or remote cancellation status notes instead of claiming an answer',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValue([
  {event_type:'assistant_message',content:"Remote opencode job 00000000-0000-0000-0000-000000000000 on node 'old-agent' finished without assistant text (stop reason: unknown).",sequence:1,id:1,timestamp:''},
  {event_type:'assistant_message',content:"Remote node 'old-agent' job e7c48aba-3101-4c3b-b7ad-1e17dab704dd reached state 'cancelled' (exit None) after the mission left Active (paused); the mission status is preserved. error: cancelled",sequence:2,id:2,timestamp:''},
 ]);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='empty-status-parent'?'active':'completed',history:[],tags:[],title:'Main',created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'empty-status-child'});
 await expect(askBtwAgent('empty-status-parent','Q','latest',[],new AbortController().signal,()=>{})).rejects.toThrow('No response was captured');
});

it('creates a replacement side mission instead of messaging a failed or superseded-track side mission',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Fresh answer',sequence:1,id:1,timestamp:''}]);
 localStorage.setItem('agent:'+sideQuestionKey('dead-parent'),JSON.stringify({id:'dead-side',question:'First',harness:'opencode',model:'builtin/smart',local:false,active:false,baseline:0,contextVersion:2,conversationCursor:{sequence:10,visibleHash:'hash'},placement:JSON.stringify([false,'old-agent','/work','ws-1'])}));
 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='dead-parent'?'active':id==='dead-side'?'failed':'awaiting_user',
  track:id==='dead-side'?'mission-old-side':undefined,
  remote_node_id:'old-agent',
  working_directory:'/work',
  workspace_id:'ws-1',
  history:[],
  tags:[],
  title:'Main',
  created_at:'',
  updated_at:'',
 } as any));
 vi.mocked(api).mockResolvedValueOnce({id:'fresh-side'});
 const history=[{question:'First',answer:'Earlier answer'}];
 const receive=vi.fn();
 await askBtwAgent('dead-parent','Follow up','delta',history as any,new AbortController().signal,receive);
 expect(sendMissionMessage).not.toHaveBeenCalled();
 expect(api).toHaveBeenCalledWith('/api/control/missions/dead-parent/btw/agent',expect.anything());
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toBeUndefined();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[4]).toEqual(history);
 expect(btwSession('dead-parent')?.id).toBe('fresh-side');
});

it('replaces an explicitly refused side session only through the btw route and rearchives side history',async()=>{
 const {ApiError}=await import('../src/api');
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Status answer',sequence:1,id:1,timestamp:''}]);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='replace-parent'?'active':'completed',history:[],tags:id==='replace-parent'?[]:['btw-parent:replace-parent'],title:'Main',created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValueOnce({id:'old-side'}).mockResolvedValueOnce({id:'new-side'});
 await askBtwAgent('replace-parent','Initial','first',[],new AbortController().signal,()=>{});
 vi.mocked(sendMissionMessage).mockRejectedValueOnce(new ApiError(409,'REMOTE_RESUME_REQUIRES_REPLACEMENT: no session'));
 const history=[{question:'Initial',answer:'Prior answer'}];
 await askBtwAgent('replace-parent','Status now?','delta',history as any,new AbortController().signal,()=>{});
 expect(btwSession('replace-parent')?.id).toBe('new-side');
 expect(vi.mocked(api).mock.calls.every(([path])=>path==='/api/control/missions/replace-parent/btw/agent')).toBe(true);
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toBeUndefined();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[4]).toEqual(history);
 expect(JSON.parse(vi.mocked(api).mock.calls.at(-1)![1]!.body as string).side_context_mode).toBe('incremental');
});

it('finishes a local side response without waiting for Core to persist terminal status',async()=>{
 vi.mocked(localBinding).mockImplementation(id=>id==='native-parent'?{cwd:'/work/shared',harness:'opencode',bin:'/bin/opencode'}:undefined);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],placement_kind:id==='native-parent'?'client':undefined,tags:id==='native-parent'?['placement:client']:[],created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'native-child',placement_kind:'client',tags:['placement:client']});
 const receive=vi.fn();
 await askBtwAgent('native-parent','Q','context',[],new AbortController().signal,receive);
 expect(receive).toHaveBeenCalledWith({type:'done',answer:'Read fixture'});
 expect(btwSession('native-parent')?.active).toBe(false);
});


it('reconciles a restored local side run before subscribing',async()=>{
 const {reconcileLocalRun,followLocal}=await import('../src/localAgents');
 vi.mocked(localBinding).mockImplementation(id=>id==='recovery-parent'?{cwd:'/work/shared',harness:'claudecode',bin:'/bin/claude'}:undefined);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='recovery-parent'?'active':'awaiting_user',history:[],placement_kind:id==='recovery-parent'?'client':undefined,tags:id==='recovery-parent'?['placement:client']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'recovery-child',placement_kind:'client',tags:['placement:client']});
 await askBtwAgent('recovery-parent','Check progress','context',[],new AbortController().signal,()=>{});
 expect(reconcileLocalRun).toHaveBeenCalledWith('recovery-child');
 expect(vi.mocked(reconcileLocalRun).mock.invocationCallOrder.at(-1)).toBeLessThan(vi.mocked(followLocal).mock.invocationCallOrder.at(-1)!);
});

it('reports remote capacity waits instead of pretending the side agent is answering', async()=>{
 const {btwQueueStatus}=await import('../src/btwAgent');
 expect(btwQueueStatus({status:'active',remote_job:{node_id:'old-agent',node_state:'queued'}} as any)).toBe('Waiting for capacity on old-agent…');
 expect(btwQueueStatus({status:'active',remote_job:{node_id:'old-agent',node_state:'running'}} as any)).toBe('');
 expect(btwQueueStatus({status:'pending'} as any)).toBe('Waiting to start…');
 expect(btwQueueStatus({status:'paused'} as any)).toBe('Side agent paused');
});

it.each(['active','pending','waiting_background','paused'])('does not create another side agent when a stale local flag hides a %s session',async(status)=>{
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='stale-parent'?'active':'awaiting_user',history:[],tags:[],created_at:'',updated_at:''}));
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'First answer',sequence:1,id:1,timestamp:''}]);
 vi.mocked(api).mockResolvedValue({id:'stale-child'});
 await askBtwAgent('stale-parent','First','',[],new AbortController().signal,()=>{});
 expect(btwSession('stale-parent')?.active).toBe(false);
 vi.mocked(getMission).mockImplementation(async id=>({id,status,history:[],tags:[],created_at:'',updated_at:''}));
 vi.mocked(api).mockClear();
 const id=crypto.randomUUID();
 vi.mocked(sendMissionMessage).mockResolvedValueOnce({id,queued:true} as any);
 const controller=new AbortController();
 const result=await askBtwAgent('stale-parent','Second','',[],controller.signal,()=>{},[],controller.signal,id);
 expect(result).toMatchObject({running:{id:'stale-child',active:true,question:'First'},receipt:{id,queued:true}});
 expect(sendMissionMessage).toHaveBeenCalledTimes(1);
 expect(sendMissionMessage).toHaveBeenCalledWith('stale-child',expect.stringContaining('Second'),undefined,id);
 expect(api).not.toHaveBeenCalled();
});

it('keeps the same child and message ID after a queue refusal and Retry',async()=>{
 const {ApiError}=await import('../src/api');
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'awaiting_user',history:[],tags:[],created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'busy-child'});
 const signal=new AbortController().signal;
 await askBtwAgent('busy-parent','First','',[],signal,()=>{});
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],tags:[],created_at:'',updated_at:''}));
 const id=crypto.randomUUID();
 vi.mocked(sendMissionMessage).mockRejectedValueOnce(new ApiError(404,'Queue unavailable')).mockResolvedValueOnce({id,queued:false} as any);
 const submit=()=>askBtwAgent('busy-parent','Second','',[],signal,()=>{},[],signal,id);
 await expect(submit()).rejects.toMatchObject({notSent:true});
 expect(btwSession('busy-parent')?.id).toBe('busy-child');
 await expect(submit()).resolves.toMatchObject({receipt:{id,queued:false}});
 expect(vi.mocked(sendMissionMessage).mock.calls.map(call=>[call[0],call[3]])).toEqual([['busy-child',id],['busy-child',id]]);
});

it('replaces a deleted saved side mission without hiding other lookup errors',async()=>{
 const {ApiError}=await import('../src/api');
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Answer',sequence:1,id:1,timestamp:''}]);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='deleted-parent'?'active':'awaiting_user',history:[],tags:[],created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'deleted-child'});
 await askBtwAgent('deleted-parent','First','',[],new AbortController().signal,()=>{});
 vi.mocked(getMission).mockRejectedValueOnce(new ApiError(500,'Unavailable'));
 await expect(askBtwAgent('deleted-parent','Next','',[],new AbortController().signal,()=>{})).rejects.toThrow('500');
 expect(btwSession('deleted-parent')?.id).toBe('deleted-child');
 vi.mocked(getMission).mockRejectedValueOnce(new ApiError(404,'Not found'));
 vi.mocked(api).mockResolvedValue({id:'replacement-child'});
 await askBtwAgent('deleted-parent','Next','',[],new AbortController().signal,()=>{});
 expect(btwSession('deleted-parent')?.id).toBe('replacement-child');
 expect(sendMissionMessage).not.toHaveBeenCalled();
});

it('rotates rejected content keys but retains uncertain launch keys',async()=>{
 const {ApiError}=await import('../src/api');
 vi.mocked(getMission).mockResolvedValue({id:'conflict-parent',status:'active',history:[],tags:[],title:null,created_at:'',updated_at:''});
 const ask=()=>askBtwAgent('conflict-parent','Q','context',[],new AbortController().signal,()=>{});
 const attempt=()=>JSON.parse(vi.mocked(api).mock.calls.at(-1)![1]!.body as string).idempotency_key;
 vi.mocked(api).mockRejectedValueOnce(new Error('network lost'));
 await expect(ask()).rejects.toThrow('network lost');
 const original=attempt();
 vi.mocked(api).mockRejectedValueOnce(new ApiError(409,'This side request key was already used for different launch content; the new question was not sent.'));
 await expect(ask()).rejects.toThrow('different launch content');
 expect(attempt()).toBe(original);
 vi.mocked(api).mockRejectedValueOnce(new Error('network lost again'));
 await expect(ask()).rejects.toThrow('network lost again');
 const fresh=attempt();expect(fresh).not.toBe(original);
 vi.mocked(api).mockRejectedValueOnce(new ApiError(500,'Unavailable'));
 await expect(ask()).rejects.toThrow('Unavailable');
 expect(attempt()).toBe(fresh);
});

it('replays the exact payload after a lost response despite fresh context paths',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='retry-parent'?'active':'awaiting_user',history:[],tags:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'Recovered answer',sequence:1,id:1,timestamp:''}]);
 vi.mocked(prepareBtwContext).mockResolvedValueOnce({context:'manifest /first',cursor:{sequence:1,visibleHash:'first'}});
 vi.mocked(api).mockRejectedValueOnce(new Error('lost response'));
 await expect(askBtwAgent('retry-parent','Q','context',[],new AbortController().signal,()=>{})).rejects.toThrow('lost response');
 const original=vi.mocked(api).mock.calls.at(-1)![1]!.body;
 vi.mocked(prepareBtwContext).mockResolvedValueOnce({context:'manifest /second',cursor:{sequence:2,visibleHash:'second'}});
 vi.mocked(api).mockResolvedValueOnce({id:'recovered-child'});
 await askBtwAgent('retry-parent','Q','new context',[],new AbortController().signal,()=>{});
 expect(vi.mocked(api).mock.calls.at(-1)![1]!.body).toBe(original);
 expect(btwSession('retry-parent')?.conversationCursor).toEqual({sequence:1,visibleHash:'first'});
});

it('waits for local completion synchronization before admitting a queued follow-up',async()=>{
 const {setClientMissionStatus}=await import('../src/api');
 const {getMissionEvents}=await import('../src/stream');
 let synced=false;let release!:()=>void;
 const pending=new Promise<void>(resolve=>{release=()=>{synced=true;resolve();};});
 vi.mocked(setClientMissionStatus).mockImplementationOnce(()=>pending);
 vi.mocked(localBinding).mockImplementation(()=>({cwd:'/work/shared',harness:'opencode',bin:'/bin/opencode'}));
 vi.mocked(getMissionEvents).mockResolvedValue([]);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='sync-parent'?'active':synced?'awaiting_user':'pending',history:[],placement_kind:id==='sync-parent'?'client':undefined,tags:id==='sync-parent'?['placement:client']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'sync-child',placement_kind:'client',tags:['placement:client']});
 await askBtwAgent('sync-parent','First','context',[],new AbortController().signal,()=>{});
 const starts=vi.mocked(startLocal).mock.calls.length;
 const next=askBtwAgent('sync-parent','Next','context',[],new AbortController().signal,()=>{});
 await new Promise(resolve=>setTimeout(resolve,0));
 expect(startLocal).toHaveBeenCalledTimes(starts);
 release();await next;
 expect(startLocal).toHaveBeenCalledTimes(starts+1);
});

it('installs completion synchronization before announcing a restored local run as done',async()=>{
 const {watchBtw}=await import('../src/btwAgent');
 const {sideQuestionKey}=await import('../src/sideQuestionStorage');
 const {setClientMissionStatus}=await import('../src/api');
 localStorage.setItem('agent:'+sideQuestionKey('restored-parent'),JSON.stringify({id:'restored-child',question:'First',harness:'opencode',model:'builtin/smart',local:true,active:true,baseline:0}));
 let release!:()=>void;
 vi.mocked(getMission).mockImplementationOnce(()=>new Promise(resolve=>{release=()=>resolve({id:'restored-child',status:'pending',history:[],placement_kind:'client',tags:['placement:client'],title:null,created_at:'',updated_at:''});}));
 const events:any[]=[];
 const watching=watchBtw('restored-parent',new AbortController().signal,event=>events.push(event));
 await new Promise(resolve=>setTimeout(resolve,0));
 expect(events.some(event=>event.type==='done')).toBe(false);
 release();await watching;
 expect(setClientMissionStatus).toHaveBeenCalledWith('restored-child','awaiting_user',undefined);
 expect(events.at(-1).type).toBe('done');
});

it('recovers a failed native launch before retrying its pending Core mission',async()=>{
 const {recoverLocalLaunch}=await import('../src/localAgents');
 const {setClientMissionStatus}=await import('../src/api');
 let settled=false;
 vi.mocked(localBinding).mockImplementation(()=>({cwd:'/work/shared',harness:'opencode',bin:'/bin/opencode'}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='failed-launch-parent'?'active':settled?'interrupted':'pending',history:[],placement_kind:id==='failed-launch-parent'?'client':undefined,tags:id==='failed-launch-parent'?['placement:client']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValueOnce({id:'failed-launch-child',placement_kind:'client',tags:['placement:client']}).mockResolvedValueOnce({id:'retry-launch-child',placement_kind:'client',tags:['placement:client']});
 vi.mocked(startLocal).mockRejectedValueOnce(new Error('native launch failed'));
 const ask=()=>askBtwAgent('failed-launch-parent','Q','context',[],new AbortController().signal,()=>{});
 await expect(ask()).rejects.toThrow('native launch failed');
 expect(btwSession('failed-launch-parent')?.launchPending).toBe(true);
 vi.mocked(recoverLocalLaunch).mockRejectedValueOnce(new Error('process still running'));
 await expect(ask()).rejects.toThrow('process still running');
 expect(setClientMissionStatus).not.toHaveBeenCalled();
 vi.mocked(setClientMissionStatus).mockImplementationOnce(async()=>{settled=true;});
 await ask();
 expect(recoverLocalLaunch).toHaveBeenCalledWith('failed-launch-child','failed-launch-parent');
 expect(setClientMissionStatus).toHaveBeenCalledWith('failed-launch-child','interrupted');
 expect(btwSession('failed-launch-parent')?.id).toBe('retry-launch-child');
});

it('reuses a completed side session whose generated track uses the 8-char mission prefix',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 const childId='eee849c1-e696-4ea2-b1af-041f8d239739';
 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='verity-parent'?'active':'completed',
  track:id===childId?'mission-eee849c1':'mission-668f26f8',
  tags:id===childId?['btw-parent:verity-parent']:[],
  history:[],
  title:'Verity',
  created_at:'',
  updated_at:'',
 }));
 vi.mocked(api).mockResolvedValueOnce({id:childId});
 vi.mocked(getMissionEvents).mockResolvedValue([{event_type:'assistant_message',content:'First answer',sequence:1,id:1,timestamp:''}]);
 await askBtwAgent('verity-parent','First question','ctx1',[],new AbortController().signal,()=>{});
 expect(btwSession('verity-parent')?.id).toBe(childId);
 vi.mocked(api).mockClear();
 vi.mocked(getMissionEvents)
  .mockResolvedValueOnce([{event_type:'assistant_message',content:'First answer',sequence:1,id:1,timestamp:''}])
  .mockResolvedValueOnce([{event_type:'user_message',content:'Second question',sequence:2,id:2,timestamp:''},{event_type:'assistant_message',content:'Second answer',sequence:3,id:3,timestamp:''}]);
 vi.mocked(sendMissionMessage).mockResolvedValueOnce({id:'m2',queued:false});
 const events:any[]=[];
 await askBtwAgent('verity-parent','Second question','ctx2',[{question:'First question',answer:'First answer'}],new AbortController().signal,e=>events.push(e));
 expect(sendMissionMessage).toHaveBeenCalledWith(childId,expect.stringContaining('Second question'),undefined,expect.any(String));
 expect(api).not.toHaveBeenCalled();
 expect(events.at(-1)).toEqual({type:'done',answer:'Second answer'});
});

it('reconciles missing completed and active /btw turns from server btw-parent missions',async()=>{
 const {reconcileBtwServerHistory,extractBtwUserQuestion}=await import('../src/btwAgent');
 const {getMissionEvents}=await import('../src/stream');
 expect(extractBtwUserQuestion('<main_conversation_update>\nctx\n</main_conversation_update>\n\nCurrent request:\nwhat’s the status?\nAttachment: /tmp/a.png\n')).toBe('what’s the status?');
 vi.mocked(api).mockImplementation(async(path:string)=>{
  if(path.startsWith('/api/control/missions?tag=')){
   return [
    {id:'m1',status:'completed',created_at:'2026-10-07T12:22:00Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:p1'],history:[],title:null,updated_at:''},
    {id:'m2',status:'completed',created_at:'2026-10-07T14:11:14Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:p1'],history:[],title:null,updated_at:''},
    {id:'m3',status:'completed',created_at:'2026-10-07T14:13:46Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:p1'],history:[],title:null,updated_at:''},
   ] as any;
  }
  return [] as any;
 });
 vi.mocked(getMissionEvents).mockImplementation(async(id:string)=>{
  if(id==='m1')return [{id:1,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nOù en es-tu ?',timestamp:''},{id:2,sequence:2,event_type:'assistant_message',content:'Slice 1 en cours.',timestamp:''}];
  if(id==='m2')return [{id:3,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nwhat’s the status? What’s left to do?',timestamp:''},{id:4,sequence:2,event_type:'assistant_message',content:'Slices 1-3 done, Slice 4 validating.',timestamp:''}];
  if(id==='m3')return [{id:5,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nand it reused what was already started for morpho midnight, right?',timestamp:''},{id:6,sequence:2,event_type:'assistant_message',content:'Yes — branched directly on top of Midnight.',timestamp:''}];
  return [];
 });
 const result=await reconcileBtwServerHistory('p1',[{id:'local-1',question:'Où en es-tu ?',answer:'Slice 1 en cours.'}]);
 expect(result.history.map(h=>h.question)).toEqual([
  'Où en es-tu ?',
  'what’s the status? What’s left to do?',
  'and it reused what was already started for morpho midnight, right?',
 ]);
 expect(btwSession('p1')?.id).toBe('m3');
});

it('completes launching the side session in the background if the UI watch signal aborts during context preparation',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {btwLaunchPending}=await import('../src/btwAgent');
 const watchAbort=new AbortController();
 const launchAbort=new AbortController();
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],tags:[],title:'Main',created_at:'',updated_at:''}));
 vi.mocked(prepareBtwContext).mockImplementationOnce(async()=>{
  watchAbort.abort();
  return {context:'ctx',cursor:{sequence:5,visibleHash:'h5',archive:'.paloma/conversation/1/conversation.json'}};
 });
 vi.mocked(api).mockResolvedValueOnce({id:'bg-child'});
 const p=askBtwAgent('bg-parent','Status?','ctx',[],watchAbort.signal,()=>{},[],launchAbort.signal);
 expect(btwLaunchPending('bg-parent')).toBeTruthy();
 await p;
 expect(btwLaunchPending('bg-parent')).toBeUndefined();
 expect(api).toHaveBeenCalledWith('/api/control/missions/bg-parent/btw/agent',expect.anything());
 expect(btwSession('bg-parent')).toMatchObject({id:'bg-child',question:'Status?',active:true});
});

it('automatically starts a clean side session with preserved history when a reused turn returns an empty completion without running any tools',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='empty-turn-parent'?'active':'completed',
  tags:id==='empty-turn-parent'?[]:['btw-parent:empty-turn-parent'],
  history:[],
  title:'EV Bench',
  created_at:'',
  updated_at:'',
 }));
 vi.mocked(api).mockResolvedValueOnce({id:'side-1'}).mockResolvedValueOnce({id:'side-2'});
 vi.mocked(getMissionEvents).mockResolvedValueOnce([{event_type:'assistant_message',content:'First turn answer',sequence:1,id:1,timestamp:''}]);
 await askBtwAgent('empty-turn-parent','Turn 1','ctx-1',[],new AbortController().signal,()=>{});
 expect(btwSession('empty-turn-parent')?.conversationCursor).toEqual({sequence:10,visibleHash:'hash'});

 // Turn 2 reuses side-1, finishes with a synthetic empty-response note and 0 tools,
 // and automatically recovers by launching clean side-2 with preserved history.
 vi.mocked(prepareBtwContext)
  .mockResolvedValueOnce({context:'delta-ctx',cursor:{sequence:25,visibleHash:'hash-25'}})
  .mockResolvedValueOnce({context:'fresh-ctx',cursor:{sequence:25,visibleHash:'hash-25'}});
 vi.mocked(getMissionEvents)
  .mockResolvedValueOnce([{event_type:'assistant_message',content:'First turn answer',sequence:1,id:1,timestamp:''}])
  .mockResolvedValueOnce([
   {event_type:'user_message',content:'Turn 2',sequence:2,id:2,timestamp:''},
   {event_type:'assistant_message',content:"Remote opencode job 5c8a6bb1-1f74-4515-8c9e-12a868cfd315 on node 'nippur' finished without assistant text (stop reason: end_turn).",sequence:3,id:3,timestamp:''},
  ])
  .mockResolvedValueOnce([{event_type:'assistant_message',content:'Recovered turn 2 answer',sequence:1,id:1,timestamp:''}]);
 vi.mocked(sendMissionMessage).mockResolvedValueOnce({id:'m2',queued:false});
 const history=[{question:'Turn 1',answer:'First turn answer'}];
 const events:any[]=[];
 await askBtwAgent('empty-turn-parent','Turn 2','ctx-2',history as any,new AbortController().signal,e=>events.push(e));
 expect(sendMissionMessage).toHaveBeenCalledTimes(1);
 expect(btwSession('empty-turn-parent')?.id).toBe('side-2');
 expect(btwSession('empty-turn-parent')?.brokenSession).toBeUndefined();
 expect(btwSession('empty-turn-parent')?.conversationCursor).toEqual({sequence:25,visibleHash:'hash-25'});
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toBeUndefined();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[4]).toEqual(history);
 expect(events).toContainEqual({type:'status',text:'Starting clean side session…'});
 expect(events.at(-1)).toEqual({type:'done',answer:'Recovered turn 2 answer'});
});

it('marks the session broken if a fresh side session also returns an empty completion',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='empty-fresh-parent'?'active':'completed',
  tags:id==='empty-fresh-parent'?[]:['btw-parent:empty-fresh-parent'],
  history:[],
  title:'EV Bench',
  created_at:'',
  updated_at:'',
 }));
 vi.mocked(api).mockResolvedValueOnce({id:'side-fresh-1'});
 vi.mocked(getMissionEvents).mockResolvedValueOnce([
  {event_type:'user_message',content:'Turn 1',sequence:1,id:1,timestamp:''},
  {event_type:'assistant_message',content:"Remote opencode job 5c8a6bb1-1f74-4515-8c9e-12a868cfd315 on node 'nippur' finished without assistant text (stop reason: end_turn).",sequence:2,id:2,timestamp:''},
 ]);
 await expect(askBtwAgent('empty-fresh-parent','Turn 1','ctx-1',[],new AbortController().signal,()=>{})).rejects.toThrow('The model returned an empty completion without running any tools; retry to start a clean side session.');
 expect(btwSession('empty-fresh-parent')?.brokenSession).toBe(true);
});




it('follows Core placement when a stale local view of a moved parent claims this computer',async()=>{
 const {rememberBinding}=await import('../src/localAgents');
 vi.mocked(localBinding).mockImplementation(()=>({cwd:'/work/shared',harness:'codex',bin:'/bin/codex'}));
 // Offline fallback: the local-origin journal always reports `placement:client`.
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='moved-parent'?'active':'awaiting_user',history:[],placement_kind:id==='moved-parent'?'client':undefined,tags:id==='moved-parent'?['placement:client']:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValueOnce({id:'node-side',tags:['btw-parent:moved-parent']});
 await askBtwAgent('moved-parent','Q','context',[],new AbortController().signal,()=>{});
 expect(startLocal).not.toHaveBeenCalled();
 expect(rememberBinding).not.toHaveBeenCalled();
 expect(btwSession('moved-parent')).toMatchObject({id:'node-side',local:false});
});

it('clears a pending native launch for a side session Core never placed on this computer',async()=>{
 const {recoverLocalLaunch}=await import('../src/localAgents');
 const {setClientMissionStatus}=await import('../src/api');
 localStorage.setItem('agent:'+sideQuestionKey('stuck-parent'),JSON.stringify({id:'stuck-side',question:'old',harness:'opencode',model:'builtin/smart',local:true,active:false,baseline:0,launchPending:true}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='stuck-parent'?'active':id==='stuck-side'?'failed':'awaiting_user',history:[],tags:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(recoverLocalLaunch).mockRejectedValueOnce('Could not inspect previous run (409 Conflict): This conversation no longer runs on this computer');
 vi.mocked(api).mockResolvedValueOnce({id:'fresh-side',tags:['btw-parent:stuck-parent']});
 await askBtwAgent('stuck-parent','Q','context',[],new AbortController().signal,()=>{});
 expect(setClientMissionStatus).not.toHaveBeenCalled();
 expect(btwSession('stuck-parent')).toMatchObject({id:'fresh-side',local:false});
 expect(btwSession('stuck-parent')?.launchPending).toBeFalsy();
});

// Side-context archives (btwContext is mocked above; these use the real module).

it("a long conversation is archived in bounded parts without freezing the page", async () => {
  const { archiveParts } = await vi.importActual<typeof import("../src/btwArchive")>("../src/btwArchive");
  const rows = Array.from({ length: 4000 }, (_, i) => `[${i}] tool_result: ${"é".repeat(1500)}`);
  const written: Record<string, string> = {};
  const started = performance.now();
  const paths = await archiveParts("events.jsonl", rows, async (name, text) => { written[name] = text; return name; });
  expect(performance.now() - started).toBeLessThan(2000);
  expect(paths).toEqual(["events.jsonl.0", "events.jsonl.1"]);
  const encoder = new TextEncoder();
  for (const path of paths) expect(encoder.encode(written[path]).length).toBeLessThanOrEqual(8 * 1024 * 1024);
  expect(paths.map(p => written[p]).join("")).toBe(rows.map(r => r + "\n").join(""));
});

it("one oversized row is split on character boundaries", async () => {
  const { archiveParts } = await vi.importActual<typeof import("../src/btwArchive")>("../src/btwArchive");
  const written: Record<string, string> = {};
  const paths = await archiveParts("t", ["é".repeat(5 * 1024 * 1024)], async (name, text) => { written[name] = text; return name; });
  expect(paths).toEqual(["t.0", "t.1"]);
  expect(paths.map(p => written[p]).join("")).toBe("é".repeat(5 * 1024 * 1024) + "\n");
  expect(written["t.0"].endsWith("é")).toBe(true);
});

// Side agents stay out of the navigation lists.
it('hides side agents in both navigation lists without hiding their transcript endpoint',async()=>{
 const {listMissions,listProjectMissions,getMission,isBtwMission,setConnection,clearConnection}=await vi.importActual<typeof import('../src/api')>('../src/api');
 setConnection('https://btw.test','test');
 try {
 const parent={id:'parent',title:'Main',project:'verity',tags:[]};
 const side={id:'side',title:'Generated title',project:'verity',tags:['fork-workspace:parent','btw-parent:parent']};
 const fork={id:'fork',project:'verity',tags:['fork-workspace:parent']};
 vi.stubGlobal('fetch',vi.fn(async(url:string)=>Response.json(url.endsWith('/side')?side:[parent,side,fork])));
 expect((await listMissions()).map(m=>m.id)).toEqual(['parent','fork']);
 expect((await listProjectMissions('verity')).map(m=>m.id)).toEqual(['parent','fork']);
 expect(await getMission('side')).toEqual(side);
 expect(isBtwMission({tags:['btw-parent:parent']})).toBe(true);
 expect(isBtwMission({})).toBe(false);
 } finally {clearConnection();vi.unstubAllGlobals();}
});

// Real shapes: d9f08eac seq 181 (opencode, compaction summary recorded before
// the answer) and c83baa5b (Antigravity: canonical narration bubbles, then the
// final assistant_message repeating the last bubble).
const COMPACTED='## Objective\n- Act as the `/btw` side-agent for main mission `3fe5c5a3`.\n\n## Next Move\n1. Check `git status`.\n\n## Relevant Files\n- `evm.fast-dev`: Main repository.\n\nContinue if you have next steps, or stop and ask for clarification if you are unsure how to proceed.\n\nC\'est fait : l\'agent principal a été arrêté proprement.\n\nhttps://github.com/Th0rgal/evm.fast-dev/pull/1';
it('strips a recorded opencode compaction summary from the side answer',async()=>{
 const {sideAnswer,stripCompactionSummary}=await import('../src/btwAgent');
 expect(stripCompactionSummary(COMPACTED)).toBe("C'est fait : l'agent principal a été arrêté proprement.\n\nhttps://github.com/Th0rgal/evm.fast-dev/pull/1");
 expect(sideAnswer([COMPACTED],COMPACTED).answer.startsWith("C'est fait")).toBe(true);
 expect(stripCompactionSummary('## Objective\nA real heading the model wrote.')).toBe('## Objective\nA real heading the model wrote.');
});

it('shows the final message as the answer and folds earlier narration',async()=>{
 const {sideAnswer}=await import('../src/btwAgent');
 const narration=["J'ai créé `BoundedCertificate.lean` et lancé sa vérification. J'attends la fin de la tâche.","J'ai retiré l'import et relancé la vérification."];
 const final='La mission **W1+W3** est terminée (`DONE`).';
 expect(sideAnswer([...narration,final+'\n'],final)).toEqual({answer:final,narration});
 // Without a final message (still streaming), the latest text is the answer.
 expect(sideAnswer(narration)).toEqual({answer:narration[1],narration:[narration[0]]});
});

it('watchBtw separates Antigravity narration bubbles from the final answer',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 const {watchBtw}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey('ag-parent'),JSON.stringify({id:'ag-side',question:'Q',harness:'antigravity',model:'gemini',local:false,active:true,baseline:0}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'awaiting_user',history:[],tags:[],title:null,created_at:'',updated_at:''}));
 vi.mocked(getMissionEvents).mockResolvedValue([
  {event_type:'user_message',content:'Q',sequence:1,id:1,timestamp:''},
  {event_type:'assistant_message_canonical',content:"J'attends la fin de la tâche.\n",sequence:118,id:2,timestamp:'',metadata:{bubble_id:'antigravity:c:j:85',canonical_from:'text_op',revision:1}},
  {event_type:'assistant_message_canonical',content:'La mission est terminée.\n',sequence:140,id:3,timestamp:'',metadata:{bubble_id:'antigravity:c:j:107',canonical_from:'text_op',revision:26}},
  {event_type:'assistant_message',content:'La mission est terminée.',sequence:141,id:4,timestamp:'',metadata:{success:true}},
 ] as any);
 const events:any[]=[];
 await watchBtw('ag-parent',new AbortController().signal,e=>events.push(e));
 const done=events.at(-1);
 expect(done.type).toBe('done');
 expect(done.answer).toBe('La mission est terminée.');
 expect(done.answer).not.toContain("J'attends");
});

it('reconciled history keeps only the final message as the answer',async()=>{
 const {reconcileBtwServerHistory}=await import('../src/btwAgent');
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(api).mockImplementation(async(path:string)=>path.startsWith('/api/control/missions?tag=')?[{id:'oc',status:'completed',created_at:'2026-10-20T17:53:54Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:p-oc'],history:[],title:null,updated_at:''}] as any:[] as any);
 vi.mocked(getMissionEvents).mockImplementation(async()=>[
  {id:1,sequence:132,event_type:'user_message',content:'Header\n\nCurrent request:\ndis lui de s’arrêter',timestamp:''},
  {id:2,sequence:181,event_type:'assistant_message',content:COMPACTED,timestamp:''},
 ] as any);
 const result=await reconcileBtwServerHistory('p-oc',[]);
 expect(result.history[0].answer.startsWith("C'est fait")).toBe(true);
 expect(result.history[0].answer).not.toContain('Continue if you have next steps');
});

// 2026-10-24, /btw b6cf85d2: the network stalled for ~60 s, the send's first
// read hit the 30 s default deadline and WebKit reported "Fetch is aborted".
const aborted=()=>new DOMException('Fetch is aborted','AbortError');
function completedSide(parent:string){
 localStorage.setItem('agent:'+sideQuestionKey(parent),JSON.stringify({id:'side-done',question:'Q1',harness:'opencode',model:'builtin/smart',local:false,active:false,baseline:0,contextVersion:2,conversationCursor:{sequence:1,visibleHash:'h'},placement:JSON.stringify([false,undefined,undefined,undefined])}));
}
it('resends a side question after an aborted request with the same client message id',async()=>{
 vi.useFakeTimers();
 try{
  completedSide('abort-parent');
  let calls=0;
  vi.mocked(getMission).mockImplementation(async id=>{if(id==='side-done'&&calls++<2)throw aborted();return {id,status:id==='abort-parent'?'active':'completed',history:[],tags:id==='side-done'?['btw-parent:abort-parent']:[],title:null,created_at:'',updated_at:''} as any;});
 vi.mocked(sendMissionMessage).mockRejectedValueOnce(aborted()).mockResolvedValue({id:'m',queued:false} as any);
  const events:any[]=[];
  const run=askBtwAgent('abort-parent','Follow up','ctx',[],new AbortController().signal,e=>events.push(e),[],new AbortController().signal,'turn-1');
  await vi.advanceTimersByTimeAsync(20000);
  await run;
  expect(events).toContainEqual({type:'status',text:'Connection interrupted — retrying…'});
  expect(sendMissionMessage).toHaveBeenCalledTimes(2);
  for(const call of vi.mocked(sendMissionMessage).mock.calls)expect(call[3]).toBe('turn-1');
  expect(events.at(-1).type).toBe('done');
 }finally{vi.useRealTimers();}
});
it('keeps a disk refusal for manual retry without resending the question',async()=>{
 vi.mocked(getMission).mockResolvedValue({id:'disk-parent',status:'active',history:[],tags:[],title:null,created_at:'',updated_at:''});
 const message='The machine needs more free disk space to start this job. Free up space and retry.';
 vi.mocked(api).mockRejectedValueOnce(new ApiError(422,JSON.stringify({code:'remote_disk_floor',error:message})));
 const receive=vi.fn();
 await expect(askBtwAgent('disk-parent','Q','context',[],new AbortController().signal,receive))
  .rejects.toMatchObject({notSent:true,message});
 expect(api).toHaveBeenCalledTimes(1);
 expect(receive).not.toHaveBeenCalledWith({type:'status',text:'Connection interrupted — retrying…'});
});
it('reports a question that never reached Core as not sent once retries are exhausted',async()=>{
 vi.useFakeTimers();
 try{
  completedSide('down-parent');
  vi.mocked(getMission).mockRejectedValue(aborted());
  const run=askBtwAgent('down-parent','Follow up','ctx',[],new AbortController().signal,()=>{},[],new AbortController().signal,'turn-2');
  const outcome=run.catch(e=>e);
  await vi.advanceTimersByTimeAsync(60000);
  const error=await outcome;
  expect(error).toMatchObject({notSent:true,message:'Connection interrupted — your question was not sent. Retry to send it.'});
  expect(getMission).toHaveBeenCalledTimes(6);
  expect(sendMissionMessage).not.toHaveBeenCalled();
 }finally{vi.useRealTimers();vi.mocked(getMission).mockReset();}
});
it('does not resend once Core accepted the question',async()=>{
 completedSide('sent-parent');
 vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='sent-parent'?'active':'completed',history:[],tags:['btw-parent:sent-parent'],title:null,created_at:'',updated_at:''} as any));
 vi.mocked(sendMissionMessage).mockResolvedValue({id:'m',queued:false} as any);
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMissionEvents).mockResolvedValueOnce([]).mockRejectedValue(new Error('agent exploded'));
 const error=await askBtwAgent('sent-parent','Q','ctx',[],new AbortController().signal,()=>{},[],new AbortController().signal,'turn-3').catch(e=>e);
 expect(error.message).toBe('agent exploded');expect(error.notSent).toBeUndefined();
 expect(sendMissionMessage).toHaveBeenCalledTimes(1);
});

it('retries transient poll timeouts inside watchBtw instead of failing an active side question',async()=>{
 vi.useFakeTimers();
 const {RequestTimeoutError}=await import('../src/api');
 const {getMissionEvents}=await import('../src/stream');
 const {watchBtw}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey('timeout-parent'),JSON.stringify({id:'timeout-side',question:'Analyze editablePaths',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0}));
 let polls=0;
 vi.mocked(getMission).mockImplementation(async id=>{
  polls++;
  if(polls===1)throw new RequestTimeoutError();
  return {id,status:polls<3?'active':'awaiting_user',history:[],tags:['btw-parent:timeout-parent'],title:null,created_at:'',updated_at:''} as any;
 });
 vi.mocked(getMissionEvents).mockImplementation(async()=>polls<3
  ?[{id:1,sequence:1,event_type:'user_message',content:'Analyze editablePaths',timestamp:''}]
  :[{id:1,sequence:1,event_type:'user_message',content:'Analyze editablePaths',timestamp:''},{id:2,sequence:2,event_type:'assistant_message',content:'Consensus answer ready.',timestamp:''}]);
 const events:any[]=[];
 const abort=new AbortController();
 const watching=watchBtw('timeout-parent',abort.signal,e=>events.push(e));
 try{
  await vi.advanceTimersByTimeAsync(11000);
  await watching;
  expect(events).toContainEqual({type:'status',text:'Connection interrupted — reconnecting…'});
  expect(events.at(-1)).toEqual({type:'done',answer:'Consensus answer ready.'});
  expect(btwSession('timeout-parent')?.active).toBe(false);
 }finally{abort.abort();await watching.catch(()=>{});vi.useRealTimers();}
});

// REG-037: on the sync socket Core sends only the new piece of a streamed answer (`delta_mode: incremental`).
async function reopenRunningAnswer(parent:string,answerFetch?:Promise<void>,subscribed=true){
 const {getMissionEvents,streamMission}=await import('../src/stream');
 const {watchBtw}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey(parent),JSON.stringify({id:parent+'-side',question:'Q',harness:'pi',model:'builtin/smart',local:false,active:true,baseline:0}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],tags:['btw-parent:'+parent],title:null,created_at:'',updated_at:''} as any));
 const stored=[{id:1,sequence:1,event_type:'user_message',content:'Q',timestamp:''},{id:2,sequence:6,event_type:'text_delta',content:'The start. The ',timestamp:''}] as any[];
 vi.mocked(getMissionEvents).mockImplementation(async(_id:string,options?:any)=>{await answerFetch;const rows=stored.filter(row=>row.sequence>(options?.since??0));view.onRead?.();return rows;});
 let live!:(event:any)=>void,disconnect!:()=>void,caughtUp!:()=>void;
 const view={} as {onRead?:()=>void};
 await import('../src/btwLiveText');
 vi.mocked(streamMission).mockImplementation((...args:any[])=>{live=args[1];disconnect=args[6];caughtUp=args[8];if(subscribed)queueMicrotask(()=>caughtUp());return vi.fn();});
 const shown:string[]=[],log:string[]=[],abort=new AbortController();let last:any;
 const watching=watchBtw(parent,abort.signal,event=>{if(event.type==='turn')log.push('(next turn)');if(event.type==='snapshot'){last=event;shown.push(event.text);log.push(event.text);}});
 await vi.advanceTimersByTimeAsync(0);
 const piece=(sequence:number,text:string)=>live({type:'text_delta',sequence,data:{mode:'delta',delta:text,content:text}});
 const close=async()=>{abort.abort();await watching.catch(()=>{});vi.useRealTimers();vi.mocked(streamMission).mockImplementation(()=>vi.fn());};
 return Object.assign(view,{last:()=>last,stored,shown,log,piece,live:(event:any)=>live(event),disconnect:()=>disconnect(),caughtUp:()=>caughtUp(),close});
}
it('keeps the start of a running answer when /btw is opened again',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('reopen-parent');
 try{
  expect(view.shown).toEqual(['The start. The']);
  view.piece(7,'calculation is:');
  expect(view.shown.at(-1)).toBe('The start. The calculation is:');
  // A later read of the stored text neither drops nor repeats a piece.
  view.stored[1]={...view.stored[1],sequence:7,content:'The start. The calculation is:'};
  await vi.advanceTimersByTimeAsync(5000);
  view.piece(8,' 2.53');
  expect(view.shown.at(-1)).toBe('The start. The calculation is: 2.53');
  expect(view.shown.every(text=>text.startsWith('The start.'))).toBe(true);
 }finally{await view.close();}
});
it('waits for the stored start instead of showing the middle of an answer',async()=>{
 vi.useFakeTimers();
 let loaded!:()=>void;
 const view=await reopenRunningAnswer('slow-reopen-parent',new Promise<void>(resolve=>{loaded=resolve;}));
 try{
  view.piece(6,'already stored');
  view.piece(7,'calculation is:');
  expect(view.shown).toEqual([]);
  loaded();
  await vi.advanceTimersByTimeAsync(0);
  expect(view.shown.at(-1)).toBe('The start. The calculation is:');
  expect(view.shown.every(text=>text.startsWith('The start.'))).toBe(true);
 }finally{loaded();await view.close();}
});
it('does not join pieces across a gap that opened while the stored answer was being read',async()=>{
 vi.useFakeTimers();
 let loaded!:()=>void;
 const view=await reopenRunningAnswer('gap-parent',new Promise<void>(resolve=>{loaded=resolve;}));
 try{
  view.disconnect();
  view.caughtUp();
  view.piece(8,' third');
  view.onRead=()=>{view.stored[1]={...view.stored[1],sequence:8,content:'The start. The second third'};view.onRead=undefined;};
  loaded();
  await vi.advanceTimersByTimeAsync(0);
  expect(view.shown).toEqual(['The start. The','The start. The second third']);
  view.piece(9,' fourth');
  expect(view.shown.at(-1)).toBe('The start. The second third fourth');
 }finally{loaded();await view.close();}
});
it('keeps the text of a turn whose user message arrives late on the stream',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('late-turn-parent');
 try{
  view.stored.push({id:3,sequence:8,event_type:'user_message',content:'Next question',timestamp:''},{id:4,sequence:9,event_type:'text_delta',content:'Second ',timestamp:''});
  await vi.advanceTimersByTimeAsync(5000);
  view.live({type:'user_message',sequence:8,data:{content:'Next question'}});
  view.piece(10,'answer');
  expect(view.shown.at(-1)).toBe('Second answer');
 }finally{await view.close();}
});
it('reads again once subscribed: pieces stored before that are never sent',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('subscribe-parent',undefined,false);
 try{
  view.stored[1]={...view.stored[1],sequence:7,content:'The start. The calculation '};
  // Core sends what it queued meanwhile before it reports that the subscription caught up.
  view.piece(8,'is:');
  expect(view.shown).toEqual(['The start. The']);
  view.caughtUp();
  await vi.advanceTimersByTimeAsync(0);
  expect(view.shown).toEqual(['The start. The','The start. The calculation is:']);
 }finally{await view.close();}
});
it('never takes back text already shown while it reconnects',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('reconnect-parent');
 try{
  view.piece(7,'calculation ');
  view.piece(8,'is:');
  view.disconnect();
  await vi.advanceTimersByTimeAsync(5000);
  expect(view.shown.at(-1)).toBe('The start. The calculation is:');
  // The stream sends a piece again after it reconnected, and one that is new.
  view.piece(8,'is:');
  view.piece(9,' 2.53');
  view.caughtUp();
  await vi.advanceTimersByTimeAsync(0);
  expect(view.shown.at(-1)).toBe('The start. The calculation is: 2.53');
 }finally{await view.close();}
});
it('does not trust a turn replayed before the subscription caught up, nor split it at a queued question',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('replayed-turn-parent',undefined,false);
 try{
  view.live({type:'user_message',sequence:10,data:{content:'Next question'}});
  view.piece(13,'is 42');
  expect(view.shown.at(-1)).not.toContain('is 42');
  view.stored.push({id:3,sequence:10,event_type:'user_message',content:'Next question',timestamp:''},{id:4,sequence:12,event_type:'text_delta',content:'The result ',timestamp:''});
  view.caughtUp();
  await vi.advanceTimersByTimeAsync(0);
  expect(view.shown.at(-1)).toBe('The result is 42');
  view.live({type:'user_message',sequence:14,data:{content:'Later',queued:true}});
  view.piece(15,'.');
  expect(view.shown.at(-1)).toBe('The result is 42.');
 }finally{await view.close();}
});
it('does not split an answer at an automatic message',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('automatic-parent');
 try{
  view.stored.push({id:3,sequence:7,event_type:'user_message',content:'Reminder',timestamp:'',metadata:{presentation:'automatic_reminder'}});
  await vi.advanceTimersByTimeAsync(5000);
  view.piece(8,'result is 42');
  expect(view.shown.at(-1)).toBe('The start. The result is 42');
  // The same after the next read, which finds the whole text stored again behind the reminder.
  view.stored.push({id:4,sequence:9,event_type:'text_delta',content:'The start. The result is 42.',timestamp:''});
  await vi.advanceTimersByTimeAsync(5000);
  expect(view.last()).toEqual({type:'snapshot',text:'The start. The result is 42.',narration:[]});
 }finally{await view.close();}
});
it('keeps the answer on screen until the next turn is announced, and announces it at once',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('turn-during-read-parent');
 try{
  // The next turn starts while a read that does not contain it yet is under way.
  view.onRead=()=>{
   view.onRead=undefined;
   view.stored.push({id:3,sequence:8,event_type:'user_message',content:'Next question',timestamp:''});
   view.live({type:'user_message',sequence:8,data:{content:'Next question'}});
  };
  await vi.advanceTimersByTimeAsync(5000);
  expect(view.log).toEqual(['The start. The','(next turn)','']);
  view.piece(9,'Second answer');
  expect(view.shown.at(-1)).toBe('Second answer');
 }finally{await view.close();}
});
it('streams the pieces of the next turn from its first one',async()=>{
 vi.useFakeTimers();
 const view=await reopenRunningAnswer('next-turn-parent');
 try{
  view.live({type:'user_message',sequence:8,data:{content:'Next question'}});
  view.piece(9,'Second ');
  view.piece(10,'answer');
  expect(view.shown.at(-1)).toBe('Second answer');
 }finally{await view.close();}
});

it('reattaches watchBtw when Retry is clicked for the exact question already running on Core',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 localStorage.setItem('agent:'+sideQuestionKey('retry-live-parent'),JSON.stringify({id:'live-side',question:'Analyze editablePaths',harness:'opencode',model:'builtin/smart',local:false,active:false,baseline:0}));
 let calls=0;
 vi.mocked(getMission).mockImplementation(async id=>({id,status:calls++===0?'active':'awaiting_user',history:[],tags:['btw-parent:retry-live-parent'],title:null,created_at:'',updated_at:''} as any));
 vi.mocked(getMissionEvents).mockResolvedValue([{id:1,sequence:1,event_type:'user_message',content:'Analyze editablePaths',timestamp:''},{id:2,sequence:2,event_type:'assistant_message',content:'Finished live answer.',timestamp:''}]);
 const events:any[]=[];
 await askBtwAgent('retry-live-parent','Analyze editablePaths','ctx',[],new AbortController().signal,e=>events.push(e));
 expect(api).not.toHaveBeenCalled();
 expect(sendMissionMessage).not.toHaveBeenCalled();
 expect(events.at(-1)).toEqual({type:'done',answer:'Finished live answer.'});
});

it('memoizes completed /btw threads across polls and discovers newest active threads first',async()=>{
 const {reconcileBtwServerHistory}=await import('../src/btwAgent');
 const {getMissionEvents}=await import('../src/stream');
 const order:string[]=[];
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',tags:id==='fork-head'?['fork-of:fork-prev']:[],history:[],title:null,created_at:'',updated_at:''} as any));
 vi.mocked(api).mockImplementation(async(path:string)=>{
  if(path.includes(encodeURIComponent('btw-parent:fork-prev'))){
   return Array.from({length:6},(_,i)=>({id:`old-${i}`,status:'completed',created_at:`2026-10-29T0${i}:00:00Z`,updated_at:`2026-10-29T0${i}:10:00Z`,backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:fork-prev'],history:[],title:null})) as any;
  }
  if(path.includes(encodeURIComponent('btw-parent:fork-head'))){
   return [{id:'live-634505a6',status:'active',created_at:'2026-10-30T05:44:41Z',updated_at:'2026-10-30T05:46:09Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:fork-head'],history:[],title:null}] as any;
  }
  return [] as any;
 });
 vi.mocked(getMissionEvents).mockImplementation(async(id:string)=>{
  order.push(id);
  if(id==='live-634505a6')return [{id:1,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nAnalyze editablePaths',timestamp:'2026-10-30T05:44:43Z'}];
  const idx=Number(id.split('-')[1]);
  return [
   {id:1,sequence:1,event_type:'user_message',content:`Header\n\nCurrent request:\nQ${idx}`,timestamp:`2026-10-29T0${idx}:00:01Z`},
   {id:2,sequence:2,event_type:'assistant_message',content:`A${idx}`,timestamp:`2026-10-29T0${idx}:05:00Z`},
  ];
 });
 const first=await reconcileBtwServerHistory('fork-head',[]);
 expect(order[0]).toBe('live-634505a6');
 expect(first.activeSession).toMatchObject({id:'live-634505a6',question:'Analyze editablePaths',active:true});
 expect(first.history.map(h=>h.question)).toEqual(['Q0','Q1','Q2','Q3','Q4','Q5']);
 order.length=0;
 const second=await reconcileBtwServerHistory('fork-head',first.history);
 // Terminal threads old-0..old-5 stay cached; only active live-634505a6 is re-fetched.
 expect(order).toEqual(['live-634505a6']);
 expect(second.history.map(h=>h.question)).toEqual(['Q0','Q1','Q2','Q3','Q4','Q5']);
 expect(second.activeSession).toMatchObject({id:'live-634505a6',active:true});
});

it('strips newer OpenCode compaction checkpoints without a compaction_continue footer',async()=>{
 const {sideAnswer,stripCompactionSummary}=await import('../src/btwAgent');
 const checkpoint='## Objective\nAnswer the side question.\n\n## Important Details\n- Node babylon.\n\n## Work State\n### Completed\n- Checked logs.\n### Active\n- Verifying.\n### Blocked\n- None.\n\n## Next Move\nSummarize findings.\n\n## Relevant Files\n- `src/main.rs`';
 expect(stripCompactionSummary(checkpoint)).toBe('');
 expect(sideAnswer([checkpoint,'Final verified answer.'],'Final verified answer.')).toEqual({answer:'Final verified answer.',narration:[]});
});

it('ignores metadata.queued user_message events in btwTurnEvents and parseBtwThread',async()=>{
 const {reconcileBtwServerHistory}=await import('../src/btwAgent');
 const {getMissionEvents}=await import('../src/stream');
 const rows=[
  {id:1,sequence:10,event_type:'user_message',content:'Header\n\nCurrent request:\nActive turn question',timestamp:'2026-11-01T00:00:01Z'},
  {id:2,sequence:11,event_type:'assistant_message_canonical',content:'Working through step 1.',timestamp:'2026-11-01T00:00:02Z'},
  {id:3,sequence:12,event_type:'user_message',content:'Header\n\nCurrent request:\nPre-submitted follow-up',timestamp:'2026-11-01T00:00:03Z',metadata:{queued:true}},
  {id:4,sequence:13,event_type:'assistant_message',content:'Active turn final answer.',timestamp:'2026-11-01T00:00:04Z'},
 ] as any;
 expect(btwTurnEvents(rows,{baseline:0}).map(e=>e.sequence)).toEqual([11,12,13]);
 vi.mocked(api).mockImplementation(async(path:string)=>path.startsWith('/api/control/missions?tag=')?[{id:'q-side',status:'active',created_at:'2026-11-01T00:00:00Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:q-parent'],history:[],title:null,updated_at:''}] as any:[] as any);
 vi.mocked(getMissionEvents).mockResolvedValue(rows);
 const reconciled=await reconcileBtwServerHistory('q-parent',[]);
 expect(reconciled.activeSession?.question).toBe('Active turn question');
 expect(reconciled.history).toEqual([]);
});

it('bases every queued follow-up on delivered context so deleting or promoting a predecessor keeps remaining prompts complete',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {queueBtwFollowUp,dropBtwQueuedCursor,replaceBtwUserQuestion}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey('q-parent'),JSON.stringify({id:'q-side',question:'First?',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0,conversationCursor:{sequence:5,visibleHash:'h5'}}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],tags:id==='q-side'?['btw-parent:q-parent']:[],title:null,created_at:'',updated_at:''} as any));
 vi.mocked(prepareBtwContext)
  .mockResolvedValueOnce({context:'delta 5->8',cursor:{sequence:8,visibleHash:'h8'}})
  .mockResolvedValueOnce({context:'delta 5->12',cursor:{sequence:12,visibleHash:'h12'}});
 vi.mocked(sendMissionMessage)
  .mockResolvedValueOnce({id:'msg-1',queued:true} as any)
  .mockResolvedValueOnce({id:'msg-2',queued:true} as any);
 const first=await queueBtwFollowUp('q-parent','Follow-up one','ctx',[], [],'msg-1');
 expect(first).toMatchObject({id:'msg-1',missionId:'q-side',queued:true,local:false});
 expect(prepareBtwContext).toHaveBeenNthCalledWith(1,expect.anything(),'ctx','core',{sequence:5,visibleHash:'h5'},[],undefined);
 expect(sendMissionMessage).toHaveBeenCalledWith('q-side',expect.stringContaining('Current request:\nFollow-up one'),undefined,'msg-1');
 // Second follow-up also starts from delivered cursor {sequence:5}, so removing msg-1
 // or promoting msg-2 via Send now delivers msg-2 with full 5->12 parent context intact.
 const second=await queueBtwFollowUp('q-parent','Follow-up two','ctx',[], [],'msg-2');
 expect(prepareBtwContext).toHaveBeenNthCalledWith(2,expect.anything(),'ctx','core',{sequence:5,visibleHash:'h5'},[],undefined);
 expect(second.prompt).toContain('<main_conversation_update>\ndelta 5->12\n</main_conversation_update>');
 dropBtwQueuedCursor('q-parent','msg-1');
 expect(btwSession('q-parent')?.queuedCursors?.map(c=>c.id)).toEqual(['msg-2']);
 const edited=replaceBtwUserQuestion(first.prompt,'Edited follow-up one');
 expect(edited).toContain('<main_conversation_update>\ndelta 5->8\n</main_conversation_update>');
 expect(edited).toContain('Current request:\nEdited follow-up one');
 expect(edited).not.toContain('Follow-up one');
 const prior=btwSession('q-parent')!.queuedCursors![0];
 const {rekeyBtwQueuedCursor}=await import('../src/btwAgent');
 rekeyBtwQueuedCursor('q-parent','q-side','msg-2','replacement');
 await stopBtw('q-parent','q-side');
 expect(btwSession('q-parent')?.queuedCursors).toEqual([{...prior,id:'replacement'}]);
 expect(btwSession('q-parent')?.conversationCursor?.sequence).toBe(5);
 await stopBtw('q-parent');
 expect(btwSession('q-parent')?.queuedCursors).toBeUndefined();
});

it('transitions watchBtw from Turn 1 to dequeued Turn 2, merges concurrent queuedCursors, and polls incrementally with since',async()=>{
 vi.useFakeTimers();
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 const {watchBtw,queueBtwFollowUp}=await import('../src/btwAgent');
 localStorage.setItem('agent:'+sideQuestionKey('handoff-parent'),JSON.stringify({id:'handoff-side',question:'First question',harness:'opencode',model:'builtin/smart',local:false,active:true,baseline:0,conversationCursor:{sequence:5,visibleHash:'h5'}}));
 let poll=0;
 vi.mocked(getMission).mockImplementation(async id=>({id,status:poll<2?'active':'completed',history:[],tags:id==='handoff-side'?['btw-parent:handoff-parent']:[],title:null,created_at:'',updated_at:''} as any));
 vi.mocked(prepareBtwContext).mockResolvedValueOnce({context:'delta 5->9',cursor:{sequence:9,visibleHash:'h9'}});
 vi.mocked(sendMissionMessage).mockResolvedValueOnce({id:'msg-2',queued:true} as any);
 const sinceArgs:(number|undefined)[]=[];
 vi.mocked(getMissionEvents).mockImplementation(async(_id,opts)=>{
  sinceArgs.push(opts?.since);
  const step=poll++;
  if(step===0)return [{id:1,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nFirst question',timestamp:'2026-11-01T00:00:01Z'}];
  if(step===1)return [
   {id:2,sequence:2,event_type:'assistant_message',content:'First answer.',timestamp:'2026-11-01T00:00:02Z'},
   {id:3,sequence:3,event_type:'user_message',event_id:'msg-2',content:'Header\n\nCurrent request:\nSecond question',timestamp:'2026-11-01T00:00:03Z'},
  ];
  return [{id:4,sequence:4,event_type:'assistant_message',content:'Second answer.',timestamp:'2026-11-01T00:00:04Z'}];
 });
 const received:any[]=[];
 const abort=new AbortController();
 const watching=watchBtw('handoff-parent',abort.signal,e=>received.push(e));
 try{
  await vi.advanceTimersByTimeAsync(100);
  // Queue msg-2 while watchBtw is already running with its initial session object.
  await queueBtwFollowUp('handoff-parent','Second question','ctx',[],[],'msg-2');
  await vi.advanceTimersByTimeAsync(11000);
  await watching;
  expect(sinceArgs).toEqual([undefined,1,3]);
  expect(received).toContainEqual({type:'turn',question:'Second question',messageId:'msg-2',startedAt:'2026-11-01T00:00:03Z',completed:expect.objectContaining({question:'First question',answer:'First answer.',at:'2026-11-01T00:00:01Z',answeredAt:'2026-11-01T00:00:02Z'})});
  expect(received.at(-1)).toEqual({type:'done',answer:'Second answer.',answeredAt:'2026-11-01T00:00:04Z'});
  expect(btwSession('handoff-parent')?.conversationCursor).toEqual({sequence:9,visibleHash:'h9'});
  expect(btwSession('handoff-parent')?.queuedCursors).toBeUndefined();
 }finally{abort.abort();await watching.catch(()=>{});vi.useRealTimers();}
});

it('preserves existing Attachment trailer and imagePaths when editing a local queued /btw question in place',async()=>{
 const draftsStore=new Map<string,unknown>();
 const draftsMod=await import('../src/composerDrafts');
 const readSpy=vi.spyOn(draftsMod,'readSideThread').mockImplementation(async(k:string)=>structuredClone(draftsStore.get(k)) as any);
 const saveSpy=vi.spyOn(draftsMod,'saveSideThread').mockImplementation(async(k:string,v:unknown)=>{draftsStore.set(k,structuredClone(v));});
 const {queuedLocalMessages,holdQueuedMessage}=await import('../src/localMessageQueue');
 const {queueBtwFollowUp}=await import('../src/btwAgent');
 const uploadsMod=await import('../src/uploads');
 const uploadSpy=vi.spyOn(uploadsMod,'transferFile').mockResolvedValue({path:'/tmp/staged/diagram.png',name:'diagram.png'} as any);
 Object.defineProperty(navigator,'locks',{configurable:true,value:{request:async(_name:string,fn:()=>Promise<unknown>)=>fn()}});
 vi.mocked(localBinding).mockImplementation(id=>id==='local-parent'||id==='local-side'?{cwd:'/work/local',harness:'opencode',bin:'/bin/opencode',sessionId:'sess-1'}:undefined);
 localStorage.setItem('agent:'+sideQuestionKey('local-parent'),JSON.stringify({id:'local-side',question:'Initial?',harness:'opencode',model:'builtin/smart',local:true,active:true,baseline:0,conversationCursor:{sequence:3,visibleHash:'h3'}}));
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'active',history:[],placement_kind:'client',tags:['placement:client','btw-parent:local-parent'],title:null,created_at:'',updated_at:''} as any));
 try{
  const msgId='22222222-3333-4444-8555-666666666666' as ReturnType<typeof crypto.randomUUID>;
  await queueBtwFollowUp('local-parent','Inspect this screenshot','ctx',[], [{name:'diagram.png',media_type:'image/png',data_base64:btoa('png')}],msgId,false);
  expect(queuedLocalMessages('local-side')[0]?.request.imagePaths).toEqual(['/tmp/staged/diagram.png']);
  expect(queuedLocalMessages('local-side')[0]?.request.prompt).toContain('Attachment: /tmp/staged/diagram.png');
  // Edit only the question text without re-uploading attachments:
  const edited=await queueBtwFollowUp('local-parent','Inspect the updated screenshot caption','ctx',[], [],msgId,await holdQueuedMessage(msgId));
  expect(edited.prompt).toContain('Current request:\nInspect the updated screenshot caption\nAttachment: /tmp/staged/diagram.png');
  expect(queuedLocalMessages('local-side')[0]?.request.imagePaths).toEqual(['/tmp/staged/diagram.png']);
 }finally{uploadSpy.mockRestore();readSpy.mockRestore();saveSpy.mockRestore();}
});

it('uses a single-row tail preflight on reuse and auto-rotates bloated side sessions (>=400 events or >=8 turns)',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 const {BTW_MAX_SESSION_EVENTS,shouldRotateBtwSession}=await import('../src/btwAgent');
 expect(shouldRotateBtwSession(7,399)).toBe(false);
 expect(shouldRotateBtwSession(8,10)).toBe(true);
 expect(shouldRotateBtwSession(2,BTW_MAX_SESSION_EVENTS)).toBe(true);
 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='bloat-parent'?'active':'completed',
  tags:id==='bloat-parent'?[]:['btw-parent:bloat-parent'],
  history:[],
  title:'evm.fast',
  created_at:'',
  updated_at:'',
 } as any));
 vi.mocked(api).mockResolvedValueOnce({id:'bloated-side'}).mockResolvedValueOnce({id:'rotated-side'});
 vi.mocked(getMissionEvents).mockResolvedValueOnce([{id:1,sequence:12,event_type:'assistant_message',content:'Initial answer',timestamp:''}]);
 await askBtwAgent('bloat-parent','Q1','ctx1',[],new AbortController().signal,()=>{});
 expect(btwSession('bloat-parent')?.id).toBe('bloated-side');

 // Simulate bloated-side reaching sequence 1022 (> 400). Continuation preflight fetches 1 tail row and rotates cleanly.
 vi.mocked(getMissionEvents)
  .mockResolvedValueOnce([{id:1022,sequence:1022,event_type:'assistant_message',content:'Turn 12 answer',timestamp:''}])
  .mockResolvedValueOnce([{id:1,sequence:2,event_type:'assistant_message',content:'Fast clean answer',timestamp:''}]);
 const prior=[{question:'Q1',answer:'Initial answer'}];
 const received:any[]=[];
 await askBtwAgent('bloat-parent','Q13','ctx13',prior as any,new AbortController().signal,e=>received.push(e));
 expect(getMissionEvents).toHaveBeenCalledWith('bloated-side',expect.objectContaining({limit:1,enough:expect.any(Function)}));
 expect(sendMissionMessage).not.toHaveBeenCalled();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toBeUndefined();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[4]).toEqual(prior);
 expect(btwSession('bloat-parent')?.id).toBe('rotated-side');
 expect(btwSession('bloat-parent')?.turnCount).toBe(1);
 expect(received.at(-1)).toEqual({type:'done',answer:'Fast clean answer'});
});

it('arms startFreshBtwSession across server reconciles and polls live /btw threads incrementally',async()=>{
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 const {reconcileBtwServerHistory,startFreshBtwSession}=await import('../src/btwAgent');
 let liveStatus='active';
 vi.mocked(api).mockImplementation(async(path:string)=>{
  if(path.startsWith('/api/control/missions?tag=')){
   return [{id:'live-side',status:liveStatus,created_at:'2026-11-02T05:00:00Z',updated_at:'2026-11-02T05:10:00Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:fresh-parent'],history:[],title:null}] as any;
  }
  return {id:'brand-new-side',tags:['btw-parent:fresh-parent']} as any;
 });
 const eventCalls:Array<{id:string;opts:any}>=[];
 vi.mocked(getMissionEvents).mockImplementation(async(id:string,opts?:any)=>{
  eventCalls.push({id,opts});
  if(id==='brand-new-side')return [{id:2,sequence:2,event_type:'assistant_message',content:'Brand new session answer.',timestamp:'2026-11-02T05:12:00Z'}];
  if(opts?.since===1)return liveStatus==='completed'
   ?[{id:2,sequence:2,event_type:'assistant_message',content:'Completed turn 1.',timestamp:'2026-11-02T05:10:00Z'}]
   :[];
  return [{id:1,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nCheck status',timestamp:'2026-11-02T05:00:01Z'}];
 });
 await reconcileBtwServerHistory('fresh-parent',[]);
 await reconcileBtwServerHistory('fresh-parent',[]);
 expect(eventCalls.slice(0,2)).toEqual([
  {id:'live-side',opts:{view:'history',types:'user_message,assistant_message,assistant_message_canonical,text_delta'}},
  {id:'live-side',opts:{view:'history',types:'user_message,assistant_message,assistant_message_canonical,text_delta',since:1}},
 ]);
 liveStatus='completed';
 const settled=await reconcileBtwServerHistory('fresh-parent',[]);
 expect(settled.history.map(h=>h.answer)).toEqual(['Completed turn 1.']);
 expect(btwSession('fresh-parent')).toMatchObject({id:'live-side',active:false,turnCount:1,lastSequence:2});

 // User clicks "New side session"; a subsequent 15s reconcile must preserve freshSession: true.
 startFreshBtwSession('fresh-parent');
 expect(btwSession('fresh-parent')?.freshSession).toBe(true);
 await reconcileBtwServerHistory('fresh-parent',settled.history);
 expect(btwSession('fresh-parent')?.freshSession).toBe(true);

 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='fresh-parent'?'active':'completed',
  tags:id==='fresh-parent'?[]:['btw-parent:fresh-parent'],
  history:[],
  title:'Main',
  created_at:'',
  updated_at:'',
 } as any));
 await askBtwAgent('fresh-parent','Next in clean session','ctx',settled.history,new AbortController().signal,()=>{});
 expect(sendMissionMessage).not.toHaveBeenCalled();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[3]).toBeUndefined();
 expect(vi.mocked(prepareBtwContext).mock.calls.at(-1)?.[4]).toEqual(settled.history);
 expect(btwSession('fresh-parent')).toMatchObject({id:'brand-new-side',turnCount:1});
 expect(btwSession('fresh-parent')?.freshSession).toBeUndefined();
});

it('propagates server user_message timestamps into activeSession.startedAt and watchBtw events',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 const {reconcileBtwServerHistory,watchBtw}=await import('../src/btwAgent');
 vi.mocked(api).mockImplementation(async(path:string)=>{
  if(path.startsWith('/api/control/missions?tag=')){
   return [{id:'ts-side',status:'active',created_at:'2026-11-03T01:00:00Z',updated_at:'2026-11-03T01:05:00Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:ts-parent'],history:[],title:null}] as any;
  }
  return [] as any;
 });
 vi.mocked(getMissionEvents).mockResolvedValue([
  {id:1,sequence:1,event_type:'user_message',content:'Header\n\nCurrent request:\nFirst turn',timestamp:'2026-11-03T01:00:01Z'},
  {id:2,sequence:2,event_type:'assistant_message',content:'First answer.',timestamp:'2026-11-03T01:01:00Z'},
  {id:3,sequence:3,event_type:'user_message',content:'Header\n\nCurrent request:\nActive second turn',timestamp:'2026-11-03T01:04:30Z'},
 ]);
 const reconciled=await reconcileBtwServerHistory('ts-parent',[]);
 expect(reconciled.activeSession).toMatchObject({
  id:'ts-side',
  question:'Active second turn',
  active:true,
  startedAt:'2026-11-03T01:04:30Z',
 });

 vi.useFakeTimers();
 try{
  let step=0;
  vi.mocked(getMission).mockImplementation(async()=>({id:'ts-side',status:step<1?'active':'completed',history:[],tags:['btw-parent:ts-parent'],title:null,created_at:'2026-11-03T01:00:00Z',updated_at:'2026-11-03T01:06:00Z'} as any));
  vi.mocked(getMissionEvents).mockImplementation(async()=>{
   const cur=step++;
   if(cur===0)return [{id:3,sequence:3,event_type:'user_message',content:'Header\n\nCurrent request:\nActive second turn',timestamp:'2026-11-03T01:04:30Z'}];
   return [
    {id:4,sequence:4,event_type:'assistant_message',content:'Second answer.',timestamp:'2026-11-03T01:05:10Z'},
    {id:5,sequence:5,event_type:'user_message',content:'Header\n\nCurrent request:\nThird turn',timestamp:'2026-11-03T01:05:45Z'},
    {id:6,sequence:6,event_type:'assistant_message',content:'Third answer.',timestamp:'2026-11-03T01:06:00Z'},
   ];
  });
  const events:any[]=[];
  const watching=watchBtw('ts-parent',new AbortController().signal,e=>events.push(e));
  await vi.advanceTimersByTimeAsync(5000);
  await watching;
  expect(events[0]).toEqual({type:'start',model:'opencode · builtin/smart',startedAt:'2026-11-03T01:04:30Z'});
  expect(events.find(e=>e.type==='turn')).toMatchObject({
   type:'turn',
   question:'Third turn',
   startedAt:'2026-11-03T01:05:45Z',
  });
 }finally{vi.useRealTimers();}
});

it('never marks warm /btw state clean when reconcileBtwServerHistory hits a partial event-read failure',async()=>{
 const streamMod=await import('../src/stream');
 const muxSpy=vi.spyOn(streamMod,'isMultiplexSyncActive').mockReturnValue(true);
 const {peekWarmBtwState,reconcileBtwServerHistory}=await import('../src/btwAgent');
 try{
  vi.mocked(api).mockImplementation(async(path:string)=>{
   if(path.startsWith('/api/control/missions?tag=')){
    return [
     {id:'side-old',status:'completed',created_at:'2026-11-04T22:00:00Z',updated_at:'2026-11-04T22:01:00Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:partial-parent'],history:[],title:null},
     {id:'side-new',status:'completed',created_at:'2026-11-04T23:04:25Z',updated_at:'2026-11-04T23:05:54Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:partial-parent'],history:[],title:null},
    ] as any;
   }
   return [] as any;
  });
  let failNewest=true;
  vi.mocked(streamMod.getMissionEvents).mockImplementation(async(id:string)=>{
   if(id==='side-old'){
    return [
     {id:1,sequence:1,event_type:'user_message',content:'Earlier question',timestamp:'2026-11-04T22:00:01Z'},
     {id:2,sequence:2,event_type:'assistant_message',content:'Earlier answer.',timestamp:'2026-11-04T22:00:30Z'},
    ];
   }
   if(failNewest)throw new TypeError('Load failed');
   return [
    {id:3,sequence:1,event_type:'user_message',event_id:'aae35757-783a-4754-b132-451ada03f287',content:'nothing has been merged on main for 8h, why?',timestamp:'2026-11-04T23:04:25Z'},
    {id:4,sequence:2,event_type:'assistant_message',content:'PR #1543 is waiting on CI.',timestamp:'2026-11-04T23:05:54Z'},
   ];
  });
  const partial=await reconcileBtwServerHistory('partial-parent',[]);
  expect(partial.authoritative).toBe(false);
  expect(partial.history.map(h=>h.answer)).toEqual(['Earlier answer.']);
  expect(peekWarmBtwState('partial-parent')?.clean).not.toBe(true);

  // Because the partial crawl was not marked clean, an unforced reconcile re-queries Core instead of returning stale cache:
  failNewest=false;
  const full=await reconcileBtwServerHistory('partial-parent',partial.history);
  expect(full.authoritative).toBe(true);
  expect(full.history.map(h=>h.answer)).toEqual(['Earlier answer.','PR #1543 is waiting on CI.']);
  expect(full.history[1]?.userEventId).toBe('aae35757-783a-4754-b132-451ada03f287');
  expect(peekWarmBtwState('partial-parent')?.clean).toBe(true);
 }finally{
  muxSpy.mockRestore();
 }
});

it('recovers known btwSession by direct getMission lookup when omitted from the tag page and disambiguates duplicate questions',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 const {doesTurnAnswerPending,reconcileBtwServerHistory}=await import('../src/btwAgent');
 localStorage.setItem(
  'agent:'+sideQuestionKey('06203bdc-3543-483e-a8c5-3bf20eb5c34a'),
  JSON.stringify({
   id:'1013a4da-ba7a-4628-91a7-0c859b78438c',
   question:'nothing has been merged on main for 8h, why?',
   harness:'opencode',
   model:'builtin/smart',
   local:false,
   active:true,
   baseline:0,
  }),
 );
 vi.mocked(api).mockImplementation(async()=>[
  {id:'3d7b16e7-older',status:'completed',created_at:'2026-11-04T19:20:00Z',updated_at:'2026-11-04T19:21:00Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:06203bdc-3543-483e-a8c5-3bf20eb5c34a'],history:[],title:null},
 ] as any);
 vi.mocked(getMission).mockImplementation(async(id:string)=>{
  if(id==='1013a4da-ba7a-4628-91a7-0c859b78438c'){
   return {
    id,
    status:'completed',
    created_at:'2026-11-04T23:04:25Z',
    updated_at:'2026-11-04T23:05:54Z',
    backend:'opencode',
    model_override:'builtin/smart',
    tags:['btw-parent:06203bdc-3543-483e-a8c5-3bf20eb5c34a'],
    history:[],
    title:null,
   } as any;
  }
  return {id,status:'active',tags:[],history:[],title:'Main',created_at:'',updated_at:''} as any;
 });
 vi.mocked(getMissionEvents).mockImplementation(async(id:string)=>{
  if(id==='3d7b16e7-older'){
   return [
    {id:1,sequence:1,event_type:'user_message',content:'and now?',timestamp:'2026-11-04T19:20:01Z'},
    {id:2,sequence:2,event_type:'assistant_message',content:'First status.',timestamp:'2026-11-04T19:21:00Z'},
   ];
  }
  return [
   {id:3,sequence:1,event_type:'user_message',event_id:'aae35757-783a-4754-b132-451ada03f287',content:'nothing has been merged on main for 8h, why?',timestamp:'2026-11-04T23:04:25Z'},
   {id:4,sequence:2,event_type:'assistant_message',content:'Merge queue explanation.',timestamp:'2026-11-04T23:05:54Z'},
  ];
 });
 const res=await reconcileBtwServerHistory('06203bdc-3543-483e-a8c5-3bf20eb5c34a',[]);
 expect(getMission).toHaveBeenCalledWith('1013a4da-ba7a-4628-91a7-0c859b78438c',{coreOnly:true,includeHistory:false});
 expect(res.history.map(h=>h.answer)).toEqual(['First status.','Merge queue explanation.']);

 // Duplicate question disambiguation ("and now?" asked a second time):
 const firstOnly=[res.history[0]];
 expect(doesTurnAnswerPending({question:'and now?',startedAt:'2026-11-04T20:07:00Z'},firstOnly,firstOnly)).toBe(false);
 expect(doesTurnAnswerPending({question:'and now?',startedAt:'2026-11-04T20:07:00Z'},firstOnly,[])).toBe(false);
 const both=[...firstOnly,{id:'3d7b16e7-older:4',question:'and now?',answer:'Second status.',at:'2026-11-04T20:07:02Z'}];
 expect(doesTurnAnswerPending({question:'and now?',startedAt:'2026-11-04T20:07:00Z'},both,firstOnly)).toBe(true);
});

it('heals persisted sideQuestionStorage pending turn during background reconcile, avoids caching transient btwThreadChain failures, and walks superseded_by on direct session lookup',async()=>{
 const streamMod=await import('../src/stream');
 const muxSpy=vi.spyOn(streamMod,'isMultiplexSyncActive').mockReturnValue(true);
 const {readSideQuestion,writeSideQuestion}=await import('../src/sideQuestionStorage');
 const {btwThreadChain,reconcileBtwServerHistory}=await import('../src/btwAgent');
 const parentId='06203bdc-bg-heal';
 try{
  await writeSideQuestion(sideQuestionKey(parentId),{
   history:[{id:'t1',question:'Turn 1',answer:'Answer 1',attachments:[{name:'note.txt',media_type:'text/plain',data_base64:'YWJj'}]}],
   draft:'keep draft',
   model:'opencode · builtin/smart',
   open:false,
   docked:true,
   pending:{
    question:'where are we now? Are we ready to commit and push and merge to master?',
    answer:'',
    error:'',
    turnId:'f504e8ab-dcaf-4bef-9e61-f06226bb02b0',
    startedAt:'2026-11-05T11:20:02Z',
   },
  });
  localStorage.setItem(
   'agent:'+sideQuestionKey(parentId),
   JSON.stringify({
    id:'old-superseded-side',
    question:'where are we now? Are we ready to commit and push and merge to master?',
    harness:'opencode',
    model:'builtin/smart',
    local:false,
    active:true,
    baseline:0,
   }),
  );

  // 1) Transient failure in btwThreadChain must NOT be cached as a clean 1-element chain:
  let failParentLookup=true;
  vi.mocked(getMission).mockImplementation(async(id:string)=>{
   if(id===parentId){
    if(failParentLookup)throw new TypeError('Load failed');
    return {id:parentId,status:'active',tags:['fork-of:earlier-parent'],history:[],title:'Main',created_at:'',updated_at:''} as any;
   }
   if(id==='earlier-parent'){
    return {id:'earlier-parent',status:'completed',tags:[],history:[],title:'Earlier',created_at:'',updated_at:''} as any;
   }
   if(id==='old-superseded-side'){
    return {id,status:'interrupted',superseded_by_mission_id:'1013a4da-replacement',tags:[`btw-parent:${parentId}`,'superseded','superseded_by:1013a4da-replacement'],history:[],title:null,created_at:'2026-11-05T11:19:00Z',updated_at:'2026-11-05T11:19:30Z'} as any;
   }
   if(id==='1013a4da-replacement'){
    return {id,status:'completed',backend:'opencode',model_override:'builtin/smart',tags:[`btw-parent:${parentId}`],history:[],title:null,created_at:'2026-11-05T11:20:00Z',updated_at:'2026-11-05T11:20:54Z'} as any;
   }
   throw new ApiError(404,'Not found');
  });
  vi.mocked(api).mockImplementation(async()=>[] as any);
  vi.mocked(streamMod.getMissionEvents).mockImplementation(async(id:string)=>{
   if(id==='1013a4da-replacement'){
    return [
     {id:1,sequence:1,event_type:'user_message',content:'Turn 1',timestamp:'2026-11-05T11:10:00Z'},
     {id:2,sequence:2,event_type:'assistant_message',content:'Answer 1',timestamp:'2026-11-05T11:10:20Z'},
     {id:34,sequence:34,event_type:'user_message',event_id:'f504e8ab-dcaf-4bef-9e61-f06226bb02b0',content:'<main_conversation_update>\nctx\n</main_conversation_update>\n\nCurrent request:\nwhere are we now? Are we ready to commit and push and merge to master?',timestamp:'2026-11-05T11:20:02Z'},
     {id:46,sequence:46,event_type:'assistant_message',content:'Yes — ready to commit, push, and merge once CI is green.',timestamp:'2026-11-05T11:20:54Z'},
    ];
   }
   return [];
  });

  const degraded=await reconcileBtwServerHistory(parentId,[],undefined,{force:true});
  expect(degraded.authoritative).toBe(false);

  // Once connectivity recovers, btwThreadChain retries and discovers earlier-parent,
  // direct lookup resolves old-superseded-side -> 1013a4da-replacement, and sideQuestionStorage is healed:
  failParentLookup=false;
  const chain=await btwThreadChain(parentId);
  expect(chain).toEqual([parentId,'earlier-parent']);

  const healedRes=await reconcileBtwServerHistory(parentId,[],undefined,{force:true});
  expect(healedRes.authoritative).toBe(true);
  expect(healedRes.history).toHaveLength(2);
  expect(healedRes.history[1]?.answer).toBe('Yes — ready to commit, push, and merge once CI is green.');

  await vi.waitFor(async()=>{
   const stored=await readSideQuestion(sideQuestionKey(parentId));
   expect(stored?.pending).toBeUndefined();
   expect(stored?.draft).toBe('keep draft');
   expect(stored?.history).toHaveLength(2);
   expect(stored?.history[0]?.attachments).toHaveLength(1);
   expect(stored?.history[1]?.answer).toBe('Yes — ready to commit, push, and merge once CI is green.');
  });
 }finally{
  muxSpy.mockRestore();
 }
});

it('serializes reconcileSavedSideQuestion with concurrent panel writes so newer drafts and newer pending turns are never clobbered',async()=>{
 const draftsMod=await import('../src/composerDrafts');
 const {readSideQuestion,writeSideQuestion,reconcileSavedSideQuestion}=await import('../src/sideQuestionStorage');
 const key=sideQuestionKey('concurrent-panel-race');
 const serverHistory=[
  {id:'t1',question:'Turn 1',answer:'Answer 1',at:'2026-11-05T11:10:00Z'},
  {id:'t2',question:'Turn 2',answer:'Answer 2',at:'2026-11-05T11:20:54Z',userEventId:'turn-2'},
 ];

 // Case 1: panel saves a newer draft while Turn 2 is still pending; reconcile heals Turn 2 without losing the new draft.
 await writeSideQuestion(key,{
  history:[{id:'t1',question:'Turn 1',answer:'Answer 1'}],
  draft:'old draft',
  model:'opencode · builtin/smart',
  open:true,
  docked:true,
  pending:{question:'Turn 2',answer:'',turnId:'turn-2',startedAt:'2026-11-05T11:20:02Z'},
 });
 let releaseWrite!:()=>void;
 const gate=new Promise<void>(resolve=>{releaseWrite=resolve;});
 const origSave=draftsMod.saveSideThread;
 const saveSpy=vi.spyOn(draftsMod,'saveSideThread').mockImplementationOnce(async(k:string,v:unknown)=>{
  await gate;
  return origSave(k,v);
 });
 const panelDraftWrite=writeSideQuestion(key,{
  history:[{id:'t1',question:'Turn 1',answer:'Answer 1'}],
  draft:'newer draft typed while in flight',
  model:'opencode · builtin/smart',
  open:true,
  docked:true,
  pending:{question:'Turn 2',answer:'',turnId:'turn-2',startedAt:'2026-11-05T11:20:02Z'},
 });
 const healTurn2=reconcileSavedSideQuestion(key,serverHistory);
 releaseWrite();
 const [,healed]=await Promise.all([panelDraftWrite,healTurn2]);
 expect(healed).toBe(true);
 const afterDraftRace=await readSideQuestion(key);
 expect(afterDraftRace?.pending).toBeUndefined();
 expect(afterDraftRace?.draft).toBe('newer draft typed while in flight');
 expect(afterDraftRace?.history).toHaveLength(2);

 // Case 2: panel submits a new pending Turn 3 before Turn 2 reconciliation commits; Turn 3 and its draft stay intact.
 const panelNewTurnWrite=writeSideQuestion(key,{
  history:serverHistory,
  draft:'draft for turn 4',
  model:'opencode · builtin/smart',
  open:true,
  docked:true,
  pending:{question:'Turn 3?',answer:'',turnId:'turn-3',startedAt:'2026-11-05T11:25:00Z'},
 });
 const staleHeal=reconcileSavedSideQuestion(key,serverHistory);
 const [,didOverwriteNewTurn]=await Promise.all([panelNewTurnWrite,staleHeal]);
 expect(didOverwriteNewTurn).toBe(false);
 const afterNewTurnRace=await readSideQuestion(key);
 expect(afterNewTurnRace?.pending?.turnId).toBe('turn-3');
 expect(afterNewTurnRace?.pending?.question).toBe('Turn 3?');
 expect(afterNewTurnRace?.draft).toBe('draft for turn 4');
 saveSpy.mockRestore();
});

// Replays 23bad383-5b27-4b83-9a84-d86d34223509 / fc153ce6-2a61-43a6-8e2f-e01cbc263661:
// 1. User question accepted at seq 274 -> remote job failed with synthetic note at seq 286
//    -> Core auto-recovered at seq 289 (`[Automatic recovery]`, `api:usage-limit-replay`)
//    -> final answer at seq 301 must stay paired with seq 274's question, never `[Automatic recovery]`.
it('pairs an auto-recovered /btw answer with the user question instead of [Automatic recovery]',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 const {reconcileBtwServerHistory,reconnectBtwSession}=await import('../src/btwAgent');
 const rows=[
  {id:1,sequence:274,event_id:'8652b679-ee6e-4b49-9429-b09ec99e08a9',event_type:'user_message',content:"You are the independent /btw agent sharing the main agent's working folder.\n\n<main_conversation_update>\nctx\n</main_conversation_update>\n\nCurrent request:\noù en est le run sur babylon ?\n",timestamp:'2026-11-07T04:47:37Z',metadata:{queued:false,source:'api:prod'}},
  {id:2,sequence:286,event_type:'assistant_message',content:"Remote opencode job 155911be-15b0-4184-a58b-acb8875ac36c on node 'babylon' finished with state 'failed' (exit Some(1)); error: command exited with Some(1).\nThe inference connection failed temporarily.",timestamp:'2026-11-07T04:49:34Z'},
  {id:3,sequence:289,event_id:'e2abbfa2-fbba-40e3-a3b1-285e68691620',event_type:'user_message',content:'[Automatic recovery] Inference connection interrupted stopped your previous turn. Resume your work where it stopped, and check the state of anything you had started before continuing. Do not redo finished work.',timestamp:'2026-11-07T04:51:10Z',metadata:{queued:false,source:'api:usage-limit-replay'}},
  {id:4,sequence:301,event_type:'assistant_message',content:'Oui, ça a nettement progressé ces deux dernières heures sur `babylon`.',timestamp:'2026-11-07T04:55:02Z'},
 ] as any;
 expect(btwTurnEvents(rows,{baseline:0}).map(e=>e.sequence)).toEqual([286,289,301]);
 vi.mocked(api).mockImplementation(async(path:string)=>path.startsWith('/api/control/missions?tag=')?[{id:'fc153ce6-2a61-43a6-8e2f-e01cbc263661',status:'completed',created_at:'2026-11-06T20:39:59Z',updated_at:'2026-11-07T04:55:02Z',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:23bad383-5b27-4b83-9a84-d86d34223509'],history:[],title:'leanvm faster · btw'}] as any:[] as any);
 vi.mocked(getMission).mockImplementation(async id=>({id,status:'completed',backend:'opencode',model_override:'builtin/smart',tags:['btw-parent:23bad383-5b27-4b83-9a84-d86d34223509'],history:[],title:'leanvm faster · btw',created_at:'2026-11-06T20:39:59Z',updated_at:'2026-11-07T04:55:02Z'} as any));
 vi.mocked(getMissionEvents).mockResolvedValue(rows);
 const reconciled=await reconcileBtwServerHistory('23bad383-5b27-4b83-9a84-d86d34223509',[],undefined,{force:true});
 expect(reconciled.history).toEqual([{
  id:'btw:fc153ce6-2a61-43a6-8e2f-e01cbc263661:274',
  question:'où en est le run sur babylon ?',
  answer:'Oui, ça a nettement progressé ces deux dernières heures sur `babylon`.',
  at:'2026-11-07T04:47:37Z',answeredAt:'2026-11-07T04:55:02Z',
  userEventId:'8652b679-ee6e-4b49-9429-b09ec99e08a9',
 }]);
 const reconnected=await reconnectBtwSession('23bad383-5b27-4b83-9a84-d86d34223509','fc153ce6-2a61-43a6-8e2f-e01cbc263661');
 expect(reconnected.question).toBe('où en est le run sur babylon ?');
});

it('freezes the continuation prompt per clientMessageId across retries while rotating on idempotency_conflict',async()=>{
 vi.useFakeTimers();
 const {prepareBtwContext}=await import('../src/btwContext');
 const {getMissionEvents}=await import('../src/stream');
 try{
  completedSide('idem-parent');
  let sideSeq=1;
  vi.mocked(getMission).mockImplementation(async id=>({id,status:id==='idem-parent'?'active':'completed',history:[],tags:id==='side-done'?['btw-parent:idem-parent']:[],title:null,created_at:'',updated_at:''} as any));
  vi.mocked(getMissionEvents).mockImplementation(async()=>[{event_type:'assistant_message',content:'Done.',sequence:sideSeq,id:sideSeq,timestamp:''}] as any);
  vi.mocked(prepareBtwContext)
   .mockResolvedValueOnce({context:'parent seq 100',cursor:{sequence:100,visibleHash:'h100'}})
   .mockResolvedValueOnce({context:'parent seq 105 (advanced while retrying)',cursor:{sequence:105,visibleHash:'h105'}});
  vi.mocked(sendMissionMessage)
   .mockRejectedValueOnce(aborted())
   .mockImplementationOnce(async()=>{sideSeq=3;return {id:'turn-frozen',queued:false} as any;});
  const run=askBtwAgent('idem-parent','Status?','live ctx',[],new AbortController().signal,()=>{},[],new AbortController().signal,'turn-frozen');
  await vi.advanceTimersByTimeAsync(2000);
  await run;
  expect(sendMissionMessage).toHaveBeenCalledTimes(2);
  const [firstCall,secondCall]=vi.mocked(sendMissionMessage).mock.calls;
  expect(firstCall[3]).toBe('turn-frozen');
  expect(secondCall[3]).toBe('turn-frozen');
  expect(secondCall[1]).toBe(firstCall[1]);
  expect(secondCall[1]).toContain('parent seq 100');
  expect(btwSession('idem-parent')?.conversationCursor).toEqual({sequence:100,visibleHash:'h100'});

  vi.mocked(prepareBtwContext)
   .mockReset()
   .mockResolvedValueOnce({context:'fresh seq 110',cursor:{sequence:110,visibleHash:'h110'}})
   .mockResolvedValueOnce({context:'fresh seq 110',cursor:{sequence:110,visibleHash:'h110'}});
  vi.mocked(sendMissionMessage)
   .mockReset()
   .mockRejectedValueOnce(new ApiError(409,'{"error":"idempotency_conflict","message":"Idempotency-Key was already used with a different request payload"}'))
   .mockImplementationOnce(async()=>{sideSeq=5;return {id:'rotated',queued:false} as any;});
  await askBtwAgent('idem-parent','Retry question','live ctx',[],new AbortController().signal,()=>{},[],new AbortController().signal,'8652b679-ee6e-4b49-9429-b09ec99e08a9');
  expect(sendMissionMessage).toHaveBeenCalledTimes(2);
  expect(vi.mocked(sendMissionMessage).mock.calls[0][3]).toBe('8652b679-ee6e-4b49-9429-b09ec99e08a9');
  expect(vi.mocked(sendMissionMessage).mock.calls[1][3]).not.toBe('8652b679-ee6e-4b49-9429-b09ec99e08a9');
  expect(btwSession('idem-parent')?.conversationCursor).toEqual({sequence:110,visibleHash:'h110'});
 }finally{vi.useRealTimers();}
});

it('normalizes local OpenCode routing-chain models for client-placed /btw side threads',async()=>{
 vi.mocked(resolveLocalHarnessModel).mockImplementationOnce(async(_h,_b,m)=>m==='builtin/smart'?'orbrouter/builtin/smart':m);
 vi.mocked(localBinding).mockImplementation((id:string)=>id==='local-parent'?{cwd:'/work/folio',harness:'opencode'}:undefined);
 vi.mocked(getMission).mockImplementation(async(id)=>({id,status:id==='local-parent'?'active':'awaiting_user',placement_kind:'client',tags:['placement:client'],history:[],title:'Folio',created_at:'',updated_at:''} as any));
 vi.mocked(api).mockResolvedValue({id:'local-side',placement_kind:'client',tags:['placement:client']});
 const events:any[]=[];
 await askBtwAgent('local-parent','Inspect folio','Main context',[],new AbortController().signal,e=>events.push(e));
 expect(resolveLocalHarnessModel).toHaveBeenCalledWith('opencode','/bin/opencode','builtin/smart');
 expect(api).toHaveBeenCalledWith('/api/control/missions/local-parent/btw/agent',expect.objectContaining({body:expect.stringContaining('orbrouter/builtin/smart')}));
 expect(btwSession('local-parent')).toMatchObject({id:'local-side',local:true,model:'orbrouter/builtin/smart'});
 expect(rememberBinding).toHaveBeenCalledWith('local-side',expect.objectContaining({cwd:'/work/folio',harness:'opencode',model:'orbrouter/builtin/smart'}));
 expect(startLocal).toHaveBeenCalledWith(expect.objectContaining({id:'local-side',harness:'opencode',model:'orbrouter/builtin/smart'}));
 expect(events.at(-1)).toEqual({type:'done',answer:'Read fixture'});
});

it('tracks connectionVersion in btwSession and clears unsaved fallback sessions on 404 removal',async()=>{
 const {createMemo,createRoot}=await import('solid-js');
 const {setConnection}=await import('../src/api');
 const {resetStorageCache}=await import('../src/storage');
 setConnection('https://server-a.example.test',null);
 localStorage.setItem('agent:'+sideQuestionKey('conn-parent'),JSON.stringify({
  id:'side-on-a',
  question:'Q',
  harness:'opencode',
  model:'builtin/smart',
  local:false,
  active:true,
  baseline:0,
 }));
 let observedId:(()=>string|undefined)|undefined;
 const dispose=createRoot(d=>{
  observedId=createMemo(()=>btwSession('conn-parent')?.id);
  expect(observedId()).toBe('side-on-a');
  return d;
 });
 try{
  setConnection('https://server-b.example.test',null);
  expect(observedId?.()).toBeUndefined();
 }finally{
  dispose();
  setConnection('',null);
 }

 const setItemSpy=vi.spyOn(Storage.prototype,'setItem').mockImplementation(()=>{
  throw new DOMException('QuotaExceededError','QuotaExceededError');
 });
 try{
  let deletedFirst=false;
  vi.mocked(getMission).mockImplementation(async id=>{
   if(id==='quota-child-1'&&deletedFirst)throw new ApiError(404,'Not found');
   return {id,status:id==='quota-parent'?'active':'awaiting_user',history:[],tags:[],title:'Main',created_at:'',updated_at:''};
  });
  vi.mocked(api).mockResolvedValueOnce({id:'quota-child-1'}).mockResolvedValueOnce({id:'quota-child-2'});
  await askBtwAgent('quota-parent','Check quota','ctx',[],new AbortController().signal,()=>{});
  expect(btwSession('quota-parent')?.id).toBe('quota-child-1');
  deletedFirst=true;
  // 404 on the deleted session calls removeSession('quota-parent'), evicting the unsaved memory fallback before creating quota-child-2.
  await askBtwAgent('quota-parent','Follow up after deletion','ctx',[],new AbortController().signal,()=>{});
  expect(btwSession('quota-parent')?.id).toBe('quota-child-2');
 }finally{
  setItemSpy.mockRestore();
  resetStorageCache();
 }
});

it('reports an unstarted Core turn instead of an empty model completion when a side session is stuck in awaiting_user',async()=>{
 const {getMissionEvents}=await import('../src/stream');
 vi.mocked(getMission).mockImplementation(async id=>({
  id,
  status:id==='unborn-parent'?'active':'awaiting_user',
  tags:id==='unborn-parent'?[]:['btw-parent:unborn-parent','side-question'],
  history:[],
  title:'leanvm faster · btw',
  created_at:'2026-11-12T05:37:56Z',
  updated_at:'2026-11-12T05:37:56Z',
 }));
 vi.mocked(api).mockResolvedValueOnce({id:'side-unborn-1',status:'awaiting_user'});
 vi.mocked(getMissionEvents).mockResolvedValueOnce([
  {event_type:'user_message',content:'où en est le run ?',sequence:1,id:1,timestamp:'2026-11-12T05:37:56Z'},
 ]);
 await expect(askBtwAgent('unborn-parent','où en est le run ?','ctx',[],new AbortController().signal,()=>{})).rejects.toThrow(
  'No response was captured from the side agent (awaiting_user). The side agent turn did not start on Core; retry to start a clean side session.'
 );
 expect(btwSession('unborn-parent')?.brokenSession).toBe(true);
});

it('defaults /btw to Pi on Orb routing and asks for get_capabilities on configuration facts',async()=>{
 localStorage.removeItem(sideQuestionKey('settings:btw'));
 // The default model reads the pickers' loaded catalog; a send never fetches it (CI hung on a real fetch).
 const fetchSpy=vi.spyOn(globalThis,'fetch').mockImplementation(()=>new Promise(()=>{}));
 vi.mocked(getMission).mockImplementation(async(id)=>({id,status:id==='pi-parent'?'active':'awaiting_user',history:[],tags:[],title:'Main',created_at:'',updated_at:''}));
 vi.mocked(api).mockResolvedValue({id:'pi-child'});
 await askBtwAgent('pi-parent','Which models can I use?','Main context',[],new AbortController().signal,()=>{});
 const body=JSON.parse(String((vi.mocked(api).mock.calls.find(c=>c[0]==='/api/control/missions/pi-parent/btw/agent')![1] as RequestInit).body));
 expect(body).toMatchObject({backend:'pi',model_override:'builtin/smart'});
 expect(body.side_question).toContain('call get_capabilities first');
 expect(body.side_question).toContain('call request_full_access instead of saying you cannot');
 expect(btwSession('pi-parent')).toMatchObject({id:'pi-child',harness:'pi',model:'builtin/smart'});
 expect(fetchSpy).not.toHaveBeenCalled();
 fetchSpy.mockRestore();
});

it('defaults /btw to builtin/smart (which Core promotes to Neon on the Google AI Ultra plan when available) unless the user chose a model',async()=>{
 const {btwConfig,btwDefaultModel,BTW_PLAN_MODEL}=await import('../src/sideQuestionStorage');
 const withPlan={pi:[{value:'builtin/smart'},{value:BTW_PLAN_MODEL}],opencode:[{value:'google-ai-plan/gemini-4-neon'}]};
 const withoutPlan={pi:[{value:'builtin/smart'}]};
 expect(btwDefaultModel('pi',withPlan)).toBe('builtin/smart');
 expect(btwDefaultModel('pi',withoutPlan)).toBe('builtin/smart');
 expect(btwDefaultModel('pi',undefined)).toBe('builtin/smart');
 expect(btwDefaultModel('opencode',withPlan)).toBe('builtin/smart');
 localStorage.removeItem(sideQuestionKey('settings:btw'));
 expect(btwConfig(withPlan)).toEqual({harness:'pi',model:'builtin/smart'});
 expect(btwConfig(withoutPlan)).toEqual({harness:'pi',model:'builtin/smart'});
 localStorage.setItem(sideQuestionKey('settings:btw'),JSON.stringify({harness:'pi',model:'anthropic/claude-opus-5-5'}));
 expect(btwConfig(withPlan)).toEqual({harness:'pi',model:'anthropic/claude-opus-5-5'});
});

it("reads the indexed active /btw thread without discovering tags or ancestors", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValueOnce({ protocol: 1,
    mission: { id: "pointer-child", backend: "pi", model_override: "model-a", status: "completed",
      title: null, history: [], created_at: "", updated_at: "" }, has_more: true, events: [
    { event_type: "user_message", content: "Question", sequence: 1, id: 1, timestamp: "" },
    { event_type: "assistant_message", content: "Reply", sequence: 2, id: 2, timestamp: "" },
  ] });
  const pointer = { mission_id: "pointer-child", max_seq: 2, unread_count: 1, preview: "Reply", status: "completed", updated_at: "" };
  const local = [{ question: "Earlier", answer: "Old" }, { question: " Question", answer: "Reply " }];
  const result = await reconcileBtwServerHistory("pointer-parent", local, undefined, { pointer });
  expect(result.latest).toBe("pointer-child");
  expect(result.authoritative).toBe(false);
  expect(result.history).toMatchObject([local[0], { question: "Question", answer: "Reply" }]);
  expect(btwSession("pointer-parent")).toMatchObject({ harness: "pi", model: "model-a" });
  expect(await reconcileBtwServerHistory("pointer-parent", local, undefined, { pointer })).toEqual(result);
  expect(stream.getMissionEvents).not.toHaveBeenCalled();
  expect(open).toHaveBeenCalledExactlyOnceWith("pointer-child", expect.objectContaining({ maxPayload: 256 }));
  open.mockRestore();
  expect(api).not.toHaveBeenCalled();
  expect(getMission).not.toHaveBeenCalled();
});

// Mission 91c9dfe8: the parent's cached pointer still names the previous thread.
it("never ends a newer running side question because the cached pointer names an older thread", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "stale-pointer-parent", tags = [`btw-parent:${parent}`];
  localStorage.setItem("agent:" + sideQuestionKey(parent), JSON.stringify({ id: "new-child", question: "Newer question",
    harness: "pi", model: "builtin/smart", local: false, active: true, baseline: 0, turnCount: 1 }));
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValue({ protocol: 1,
    mission: { id: "old-child", backend: "pi", status: "completed", title: null, history: [], created_at: "", updated_at: "" },
    events: [{ event_type: "user_message", content: "Old question", sequence: 1, id: 1, timestamp: "" },
      { event_type: "assistant_message", content: "Old answer", sequence: 2, id: 2, timestamp: "" }] });
  vi.mocked(api).mockResolvedValue([{ id: "new-child", backend: "pi", model_override: "builtin/smart", status: "active", tags,
    title: null, history: [], created_at: "2026-01-01T00:01:00Z", updated_at: "2026-01-01T00:01:00Z" }] as never);
  vi.mocked(stream.getMissionEvents).mockResolvedValue([
    { event_type: "user_message", content: "Newer question", sequence: 1, id: 3, timestamp: "2026-01-01T00:01:00Z" }] as never);
  const pointer = { mission_id: "old-child", max_seq: 2, unread_count: 0, preview: "Old answer", status: "completed", updated_at: "" };
  try {
    const result = await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer });
    expect(result.activeSession).toMatchObject({ id: "new-child", question: "Newer question", active: true });
    expect(btwSession(parent)).toMatchObject({ id: "new-child", active: true });
  } finally {
    open.mockRestore();
  }
});

it("does not end a side question launched while an older thread was being read", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "launch-during-read", key = "agent:" + sideQuestionKey(parent);
  const session = (id: string, active: boolean) => localStorage.setItem(key, JSON.stringify({ id, question: id,
    harness: "pi", model: "builtin/smart", local: false, active, baseline: 0, ...(active ? { startedAt: "2026-01-01T00:01:00Z" } : {}) }));
  session("read-child", false);
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockImplementation(async () => {
    session("launched-child", true);
    return { protocol: 1, mission: { id: "read-child", status: "completed", title: null, history: [], created_at: "", updated_at: "" },
      events: [{ event_type: "user_message", content: "Old", sequence: 1, id: 1, timestamp: "" },
        { event_type: "assistant_message", content: "Done", sequence: 2, id: 2, timestamp: "" }] };
  });
  const pointer = { mission_id: "read-child", max_seq: 2, unread_count: 0, preview: "", status: "completed", updated_at: "" };
  try {
    expect((await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer })).authoritative).toBe(false);
    expect(btwSession(parent)).toMatchObject({ id: "launched-child", active: true });
  } finally {
    open.mockRestore();
  }
});

it("accepts a finished answer when only the start time was corrected during the read", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "corrected-start", key = "agent:" + sideQuestionKey(parent), at = "2026-01-01T00:01:00Z";
  const session = (startedAt: string) => localStorage.setItem(key, JSON.stringify({ id: "same-child", question: "Q",
    harness: "pi", model: "builtin/smart", local: false, active: true, baseline: 0, startedAt }));
  session("2026-01-01T00:00:58Z");
  vi.mocked(api).mockImplementation(async () => {
    session(at);
    return [{ id: "same-child", status: "completed", tags: [`btw-parent:${parent}`], title: null, history: [], created_at: at, updated_at: at }] as never;
  });
  vi.mocked(stream.getMissionEvents).mockResolvedValue([
    { event_type: "user_message", content: "Q", sequence: 1, id: 1, timestamp: at },
    { event_type: "assistant_message", content: "A", sequence: 2, id: 2, timestamp: at }] as never);
  const result = await reconcileBtwServerHistory(parent, [], undefined, { force: true });
  expect(result).toMatchObject({ authoritative: true, history: [{ question: "Q", answer: "A" }] });
  expect(btwSession(parent)?.active).toBe(false);
});

it("does not end a second turn on the same thread with a read that began during the first", async () => {
  const stream = await import("../src/stream");
  const { askBtwAgent, reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "same-thread-parent", at = "2026-01-01T00:00:00Z", tags = [`btw-parent:${parent}`];
  const child = { id: "same-thread-child", backend: "pi", model_override: "builtin/smart", status: "awaiting_user", tags, title: null, history: [], created_at: at, updated_at: at };
  vi.mocked(getMission).mockImplementation(async id => (id === parent ? { ...child, id: parent, status: "active", tags: [] } : child) as never);
  vi.mocked(sendMissionMessage).mockResolvedValue({ id: "msg", queued: false } as never);
  vi.mocked(api).mockImplementation(async path => (String(path).endsWith("/btw/agent") ? child : [{ ...child, status: "completed" }]) as never);
  const stop = new AbortController();
  stop.abort();
  const launchSignal = new AbortController().signal;
  await askBtwAgent(parent, "A", "", [], stop.signal, () => {}, [], launchSignal);
  expect(btwSession(parent)).toMatchObject({ id: child.id, active: true });
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  vi.mocked(stream.getMissionEvents).mockImplementation(async (_id, options) => {
    if (!(options as { limit?: number })?.limit) await held;
    return [{ event_type: "user_message", content: "A", sequence: 1, id: 1, timestamp: at }, { event_type: "assistant_message", content: "Answer A", sequence: 2, id: 2, timestamp: at }] as never;
  });
  const read = reconcileBtwServerHistory(parent, [], undefined, { force: true });
  await vi.waitFor(() => expect(stream.getMissionEvents).toHaveBeenCalled());
  await askBtwAgent(parent, "B", "", [], stop.signal, () => {}, [], launchSignal);
  expect(sendMissionMessage).toHaveBeenCalled();
  expect(btwSession(parent)).toMatchObject({ id: child.id, question: "B", active: true });
  release();
  expect((await read).authoritative).toBe(false);
  expect(btwSession(parent)).toMatchObject({ id: child.id, question: "B", active: true });
});

it("a slower full read cannot call a thread complete after a partial read of newer turns", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "partial-during-full", at = "2026-01-01T00:00:00Z";
  const mission = { id: "racing-child", backend: "pi", status: "completed", title: null, history: [], tags: [`btw-parent:${parent}`], created_at: at, updated_at: at };
  const all = ["First", "Second", "Third"].flatMap((question, i) => [["user_message", question], ["assistant_message", `${question} answer`]]
    .map(([event_type, content], j) => ({ event_type, content, sequence: i * 2 + j + 1, id: i * 2 + j + 1, timestamp: at })));
  let stored = all.slice(0, 2), held: Promise<void> | undefined;
  vi.mocked(api).mockImplementation(async () => [{ ...mission }] as never);
  vi.mocked(stream.getMissionEvents).mockImplementation(async (_id, options) => {
    const page = stored.filter(event => event.sequence > ((options as { since?: number })?.since ?? 0));
    await held;
    return page as never;
  });
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValue({ protocol: 1, mission, has_more: true, events: all.slice(4) } as never);
  const pointer = { mission_id: mission.id, max_seq: 6, unread_count: 0, preview: "", status: "completed", updated_at: at };
  try {
    expect((await reconcileBtwServerHistory(parent, [], undefined, { force: true })).authoritative).toBe(true);
    let release!: () => void;
    held = new Promise<void>(resolve => { release = resolve; });
    mission.updated_at = "2026-01-01T00:01:00Z";
    const calls = vi.mocked(stream.getMissionEvents).mock.calls.length;
    const slow = reconcileBtwServerHistory(parent, [], undefined, { force: true });
    await vi.waitFor(() => expect(vi.mocked(stream.getMissionEvents).mock.calls.length).toBeGreaterThan(calls));
    stored = all;
    expect((await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer })).authoritative).toBe(false);
    release(); held = undefined;
    expect((await slow).authoritative).toBe(false);
    // Same activity stamp: the rejected read must not be served from the finished-thread cache.
    const full = await reconcileBtwServerHistory(parent, [], undefined, { force: true });
    expect(full.authoritative).toBe(true);
    expect(full.history.map(turn => turn.question)).toEqual(["First", "Second", "Third"]);
  } finally {
    open.mockRestore();
  }
});

it("an older complete reply cannot hide the gap below newer partial turns", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "old-reply", at = "2026-01-01T00:00:00Z";
  const mission = { id: "gap-child", backend: "pi", status: "completed", title: null, history: [], tags: [`btw-parent:${parent}`], created_at: at, updated_at: at };
  const all = ["First", "Second", "Third"].flatMap((question, i) => [["user_message", question], ["assistant_message", `${question} answer`]]
    .map(([event_type, content], j) => ({ event_type, content, sequence: i * 2 + j + 1, id: i * 2 + j + 1, timestamp: at })));
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  const open = vi.spyOn(stream, "getMissionOpenBundle")
    .mockImplementationOnce(async () => { await held; return { protocol: 1, mission, events: all.slice(0, 2) } as never; })
    .mockResolvedValueOnce({ protocol: 1, mission, has_more: true, events: all.slice(4) } as never);
  vi.mocked(api).mockResolvedValue([mission] as never);
  vi.mocked(stream.getMissionEvents).mockImplementation(async (_id, options) =>
    all.filter(event => event.sequence > ((options as { since?: number })?.since ?? 0)) as never);
  const pointer = { mission_id: mission.id, max_seq: 2, unread_count: 0, preview: "", status: "completed", updated_at: at };
  try {
    const older = reconcileBtwServerHistory(parent, [], undefined, { force: true, priority: "p2", pointer });
    expect((await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer: { ...pointer, max_seq: 6 } })).authoritative).toBe(false);
    release();
    expect((await older).authoritative).toBe(false);
    const full = await reconcileBtwServerHistory(parent, [], undefined, { force: true });
    expect(full.authoritative).toBe(true);
    expect(full.history.map(turn => turn.question)).toEqual(["First", "Second", "Third"]);
  } finally {
    open.mockRestore();
  }
});

it.each([false, true])("a full read keeps the streamed text that completes a stored answer (newer thread exists: %s)", async newer => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = `delta-then-full-${newer}`, at = "2026-01-01T00:00:00Z", whole = "Step. ".repeat(60) + "All done.";
  const mission = { id: "delta-child", backend: "pi", status: "completed", title: null, history: [], tags: [`btw-parent:${parent}`], created_at: at, updated_at: at };
  const row = (sequence: number, event_type: string, content: string) => ({ event_type, content, sequence, id: sequence, timestamp: at });
  const rows = [row(1, "user_message", "First"), row(2, "assistant_message", "First answer"),
    row(3, "user_message", "Second"), row(4, "text_delta", whole), row(5, "assistant_message", "All done.")];
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValue({ protocol: 1, mission, has_more: true, events: rows.slice(2) } as never);
  const later = "2026-01-01T01:00:00Z", sibling = { ...mission, id: "newer-child", created_at: later, updated_at: later };
  vi.mocked(api).mockResolvedValue((newer ? [mission, sibling] : [mission]) as never);
  vi.mocked(stream.getMissionEvents).mockImplementation(async (id, options) => {
    if (id === sibling.id) return [] as never;
    const { since = 0, types = "" } = (options ?? {}) as { since?: number; types?: string };
    return rows.filter(ev => ev.sequence > since && types.split(",").includes(ev.event_type)) as never;
  });
  const pointer = { mission_id: mission.id, max_seq: 5, unread_count: 0, preview: "", status: "completed", updated_at: at };
  try {
    expect((await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer })).history.at(-1)?.answer).toBe(whole);
    // The second read is served from the finished-thread cache.
    for (let read = 0; read < 2; read++) {
      const full = await reconcileBtwServerHistory(parent, [], undefined, { force: true });
      expect(full.authoritative).toBe(true);
      expect(full.history.map(turn => turn.answer)).toEqual(["First answer", whole]);
    }
  } finally {
    open.mockRestore();
  }
});

it.each([["readonly", false], ["writer", true]] as const)("a long %s side session is reused: %s", async (authority_mode, reused) => {
  const { askBtwAgent, BTW_MAX_SESSION_TURNS } = await import("../src/btwAgent");
  const { getMissionEvents } = await import("../src/stream");
  const parent = `rotate-${authority_mode}`, at = "2026-01-01T00:00:00Z";
  const child = { id: `side-${authority_mode}`, backend: "pi", model_override: "builtin/smart", status: "awaiting_user", authority_mode,
    tags: [`btw-parent:${parent}`], title: null, history: [], created_at: at, updated_at: at };
  vi.mocked(getMission).mockImplementation(async id => (id === parent ? { ...child, id: parent, status: "active", tags: [], authority_mode: "writer" } : child) as never);
  vi.mocked(sendMissionMessage).mockResolvedValue({ id: "msg", queued: false } as never);
  vi.mocked(api).mockImplementation(async () => child as never);
  vi.mocked(getMissionEvents).mockResolvedValue([{ event_type: "assistant_message", content: "Done", sequence: 2, id: 2, timestamp: at }] as never);
  const stop = new AbortController(); stop.abort();
  const ask = (question: string) => askBtwAgent(parent, question, "", [], stop.signal, () => {}, [], new AbortController().signal);
  await ask("First");
  const key = "agent:" + sideQuestionKey(parent), saved = JSON.parse(localStorage.getItem(key)!);
  localStorage.setItem(key, JSON.stringify({ ...saved, active: false, turnCount: BTW_MAX_SESSION_TURNS }));
  vi.mocked(sendMissionMessage).mockClear();
  await ask("Next");
  expect(vi.mocked(sendMissionMessage).mock.calls.length > 0).toBe(reused);
});

it("reads the whole thread again after a partial pointer read", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const parent = "partial-then-full", at = "2026-01-01T00:00:00Z";
  const mission = { id: "partial-child", backend: "pi", status: "completed", title: null, history: [], tags: [`btw-parent:${parent}`], created_at: at, updated_at: at };
  const events = [["user_message", "First"], ["assistant_message", "First answer"], ["user_message", "Second"], ["assistant_message", "Second answer"]]
    .map(([event_type, content], i) => ({ event_type, content, sequence: i + 1, id: i + 1, timestamp: at }));
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValue({ protocol: 1, mission, has_more: true, events: events.slice(2) } as never);
  vi.mocked(api).mockResolvedValue([mission] as never);
  vi.mocked(stream.getMissionEvents).mockImplementation(async (_id, options) =>
    events.filter(event => event.sequence > ((options as { since?: number })?.since ?? 0)) as never);
  const pointer = { mission_id: "partial-child", max_seq: 4, unread_count: 0, preview: "", status: "completed", updated_at: at };
  try {
    expect((await reconcileBtwServerHistory(parent, [], undefined, { force: true, pointer })).authoritative).toBe(false);
    const full = await reconcileBtwServerHistory(parent, [], undefined, { force: true });
    expect(full.authoritative).toBe(true);
    expect(full.history.map(turn => turn.question)).toEqual(["First", "Second"]);
  } finally {
    open.mockRestore();
  }
});

it("rejects a child open for another mission without replacing local side history", async () => {
  const stream = await import("../src/stream");
  const { reconcileBtwServerHistory } = await import("../src/btwAgent");
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockResolvedValueOnce({
    protocol: 1, mission: { id: "wrong-child", status: "completed", title: null, history: [], created_at: "", updated_at: "" },
    events: [],
  });
  const pointer = { mission_id: "right-child", max_seq: 2, unread_count: 1, preview: "Reply", status: "completed", updated_at: "" };
  const history = [{ question: "Earlier", answer: "Old" }];
  try {
    expect(await reconcileBtwServerHistory("other-parent", history, undefined, { pointer }))
      .toEqual({ history, authoritative: false });
    expect(stream.getMissionEvents).not.toHaveBeenCalled();
  } finally {
    open.mockRestore();
  }
});

it('leaves a finished side turn to its watcher and keeps transfer stops strict',async()=>{
 localStorage.setItem('agent:'+sideQuestionKey('race'),JSON.stringify({id:'side',question:'Q',harness:'pi',model:'builtin/smart',local:false,active:true,baseline:0}));
 vi.mocked(getMission).mockResolvedValue({id:'side',status:'active',history:[],tags:[],title:'Side',created_at:'',updated_at:''});
 const terminal=new ApiError(409,'{"error":"mission_terminal"}');
 vi.mocked(cancelMission).mockRejectedValueOnce(terminal).mockRejectedValueOnce(terminal).mockRejectedValueOnce(new ApiError(409,'{"error":"transfer_source_changed"}'));
 await expect(stopBtw('race')).resolves.toBe('terminal');
 await expect(stopBtw('race','side')).rejects.toBe(terminal);
 await expect(stopBtw('race')).rejects.toThrow('transfer_source_changed');
});
