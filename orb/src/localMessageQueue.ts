import { isRunning } from "./missionStatus";
import { swallow } from "./log";
import {createSignal,batch} from 'solid-js';
import {mergeById} from './poll';
import {deliverAssistantText,flushClientLink,hasTranscriptActivities} from './clientLink';
import {connectionVersion,getMission,isClientPlacement,reopenMission,appendClientTranscript,setClientMissionStatus} from './api';
import {classifyConflictError} from './conflictClassification';
import {nativeInvoke,type ClientRunReceipt} from './clientRuns';
import {localOrigins} from './localOrigins';
import {readSideThread,saveSideThread} from './composerDrafts';
import {sideQuestionKey} from './sideQuestionStorage';
import {harnessSupportsEffort,normalizeEffort} from './effort';
import {providerLimit} from './usageLimit';
import {recoverLocalLaunch,recordLocalFailure,restoreLocalBindings,localBinding,pollLocal,reconcileLocalRun,startLocal,followLocal,stopLocal,type StartLocal,type PollLocal} from './localAgents';
import {usageTelemetry} from './usageTelemetry';

export type LocalQueueEntryBase={
 id:ReturnType<typeof crypto.randomUUID>;
 mission:string;
 text:string;
 request:StartLocal;
 waiting?:boolean;
 delegated?:boolean;
 scheduled?:boolean;
 resumes?:number;
 userSynced?:boolean;
 lastSyncedText?:string;
};
export type LocalQueueQueuedEntry=LocalQueueEntryBase&{
 kind:'queued';
 heldAt?:number;
 retryAfter?:number;
 autoResumed?:boolean;
 cut?:'restart'|'connection'|'background';
 error?:string;
};
export type LocalQueueDispatchingEntry=LocalQueueEntryBase&{
 kind:'dispatching';
 claimedAt?:number;
 autoResumed?:boolean;
 cut?:'restart'|'connection'|'background';
 error?:string;
};
export type LocalQueueAcceptedEntry=LocalQueueEntryBase&{
 kind:'accepted';
 receipt?:ClientRunReceipt;
 result?:PollLocal;
 resultStatus?:'interrupted'|'failed'|'awaiting_user';
 resultId?:ReturnType<typeof crypto.randomUUID>;
 interrupted?:boolean;
 autoResumed?:boolean;
 cut?:'restart'|'connection'|'background';
 error?:string;
};
export type LocalQueueErrorEntry=LocalQueueEntryBase&{
 kind:'error';
 error:string;
 interrupted?:boolean;
 autoResumed?:boolean;
 cut?:'restart'|'connection'|'background';
 receipt?:ClientRunReceipt;
 result?:PollLocal;
 resultStatus?:'interrupted'|'failed'|'awaiting_user';
 resultId?:ReturnType<typeof crypto.randomUUID>;
};
/** Persisted discriminated-union IndexedDB queue entry (`SM-23`). */
export type LocalQueueEntry=
 |LocalQueueQueuedEntry
 |LocalQueueDispatchingEntry
 |LocalQueueAcceptedEntry
 |LocalQueueErrorEntry;

export type QueuedLocalMessage={id:ReturnType<typeof crypto.randomUUID>;mission:string;text:string;request:StartLocal;state:'queued'|'dispatching'|'accepted'|'error';error?:string;interrupted?:boolean;autoResumed?:boolean;resumes?:number;lastSyncedText?:string;cut?:'restart'|'connection'|'background';retryAfter?:number;waiting?:boolean;delegated?:boolean;scheduled?:boolean;receipt?:ClientRunReceipt;claimedAt?:number;userSynced?:boolean;result?:PollLocal;resultStatus?:'interrupted'|'failed'|'awaiting_user';resultId?:ReturnType<typeof crypto.randomUUID>;heldAt?:number};

export function toLocalQueueEntry(raw:LocalQueueEntry|QueuedLocalMessage):LocalQueueEntry{
 const legacy=raw as Partial<QueuedLocalMessage>&Partial<LocalQueueEntry>;
 const state=(typeof legacy.state==='string'?legacy.state:legacy.kind)??'queued';
 const base:LocalQueueEntryBase={
  id:raw.id,
  mission:raw.mission,
  text:raw.text,
  request:raw.request,
  ...(raw.waiting!==undefined?{waiting:raw.waiting}:{}),
  ...(raw.delegated!==undefined?{delegated:raw.delegated}:{}),
  ...(raw.scheduled!==undefined?{scheduled:raw.scheduled}:{}),
  ...(raw.resumes!==undefined?{resumes:raw.resumes}:{}),
  ...(legacy.userSynced!==undefined?{userSynced:legacy.userSynced}:{}),
  ...(raw.lastSyncedText!==undefined?{lastSyncedText:raw.lastSyncedText}:{}),
 };
 if(state==='dispatching'){
  return {
   ...base,
   kind:'dispatching',
   ...(legacy.claimedAt!==undefined?{claimedAt:legacy.claimedAt}:{}),
   ...(legacy.autoResumed!==undefined?{autoResumed:legacy.autoResumed}:{}),
   ...(legacy.cut!==undefined?{cut:legacy.cut}:{}),
   ...(legacy.error!==undefined?{error:legacy.error}:{}),
  };
 }
 if(state==='accepted'){
  return {
   ...base,
   kind:'accepted',
   ...(legacy.receipt!==undefined?{receipt:legacy.receipt}:{}),
   ...(legacy.result!==undefined?{result:legacy.result}:{}),
   ...(legacy.resultStatus!==undefined?{resultStatus:legacy.resultStatus}:{}),
   ...(legacy.resultId!==undefined?{resultId:legacy.resultId}:{}),
   ...(legacy.interrupted!==undefined?{interrupted:legacy.interrupted}:{}),
   ...(legacy.autoResumed!==undefined?{autoResumed:legacy.autoResumed}:{}),
   ...(legacy.cut!==undefined?{cut:legacy.cut}:{}),
   ...(legacy.error!==undefined?{error:legacy.error}:{}),
  };
 }
 if(state==='error'){
  return {
   ...base,
   kind:'error',
   error:legacy.error??'Unknown local queue error',
   ...(legacy.interrupted!==undefined?{interrupted:legacy.interrupted}:{}),
   ...(legacy.autoResumed!==undefined?{autoResumed:legacy.autoResumed}:{}),
   ...(legacy.cut!==undefined?{cut:legacy.cut}:{}),
   ...(legacy.receipt!==undefined?{receipt:legacy.receipt}:{}),
   ...(legacy.result!==undefined?{result:legacy.result}:{}),
   ...(legacy.resultStatus!==undefined?{resultStatus:legacy.resultStatus}:{}),
   ...(legacy.resultId!==undefined?{resultId:legacy.resultId}:{}),
  };
 }
 return {
  ...base,
  kind:'queued',
  ...(legacy.heldAt!==undefined?{heldAt:legacy.heldAt}:{}),
  ...(legacy.retryAfter!==undefined?{retryAfter:legacy.retryAfter}:{}),
  ...(legacy.autoResumed!==undefined?{autoResumed:legacy.autoResumed}:{}),
  ...(legacy.cut!==undefined?{cut:legacy.cut}:{}),
  ...(legacy.error!==undefined?{error:legacy.error}:{}),
 };
}

export function fromLocalQueueEntry(raw:LocalQueueEntry|QueuedLocalMessage):QueuedLocalMessage{
 const entry=toLocalQueueEntry(raw);
 const {kind,...rest}=entry;
 return {...rest,state:kind};
}
const [entries,publishEntries]=createSignal<QueuedLocalMessage[]>([]);
// IndexedDB clones every read. Keep unchanged rows stable so the 1s worker
// heartbeat does not invalidate every mounted conversation and its markdown.
const asRows=(rows:QueuedLocalMessage[]|undefined|null)=>Array.isArray(rows)?rows:[];
// Optimistic rows published by `enqueueLocalMessage` before its storage write
// lands must not be erased by a concurrent `tick()` reading the pre-write rows.
const inFlightEnqueues=new Map<string,{key:string;row:QueuedLocalMessage}>();
const withInFlight=(rows:QueuedLocalMessage[],key=storageKey())=>{
 if(!inFlightEnqueues.size)return rows;
 const seen=new Set(rows.map(r=>r.id));
 const extra:QueuedLocalMessage[]=[];
 for(const item of inFlightEnqueues.values()){
  if(item.key===key&&!seen.has(item.row.id))extra.push(item.row);
 }
 return extra.length?[...rows,...extra]:rows;
};
const setEntries=(rows:QueuedLocalMessage[])=>publishEntries(previous=>mergeById(asRows(previous),withInFlight(asRows(rows))));
const [accepted,setAccepted]=createSignal<QueuedLocalMessage[]>([]);
export const queuedLocalMessages=(mission:string)=>asRows(entries()).filter(row=>row.mission===mission);
export const acceptedLocalMessages=(mission:string)=>asRows(accepted()).filter(row=>row.mission===mission);
export function forgetAcceptedLocalMessages(ids:Set<string>){setAccepted(rows=>rows.some(row=>ids.has(row.id))?rows.filter(row=>!ids.has(row.id)):rows);}
const storageKey=()=>`followups:${sideQuestionKey('queue')}`;
const wakeEvent='orb:queue-wake';
const lostRun='Orb lost the local run. Your message is saved. Retry to resume it.';
// The mission moved to another machine: there is no local run left to recover.
const NOT_LOCAL='This conversation no longer runs on this computer';
const movedAway=(error:unknown)=>classifyConflictError(error)?.tag==='moved'||String(error).includes(NOT_LOCAL);
/** Archive a row whose mission now runs elsewhere and take it off the queue. */
async function forgetMoved(key:string,id:string){
 await locked(key,async()=>{
  const rows=await read(key),row=rows.find(row=>row.id===id);
  if(!row)return;
  await saveSideThread(`${key}:recovered:${row.id}:${row.receipt?.run_id??'moved'}`,row);
  await write(key,rows.filter(row=>row.id!==id));
 });
 publishEntries(rows=>asRows(rows).filter(r=>r.id!==id));
}
/** The agent keeps its session: it is told what happened instead of being handed the request as new work. */
export const resumedPrompt=(prompt:string,cut:'restart'|'connection'|'background'='restart')=>{
 const note=cut==='background'
  ?'Your previous headless turn ended while a background task was still running, before its completion could wake the CLI. Check what is already done (and inspect any task logs or re-run foreground commands if needed), then continue from there. Do not redo finished work.'
  :`${cut==='connection'?'The connection was lost':'Orb restarted'} while you were working on the request below, so your previous turn was cut short. Check what is already done, then continue from there. Do not redo finished work.`;
 const trimmed=prompt.trimStart();
 if(/^\/(?:goal|plan)(?:\s|$)/.test(trimmed))return `${trimmed}\n\n${note}`;
 return `${note}\n\n${prompt}`;
};
/** What Resume sends when no message is waiting: the agent keeps its session and picks its work up. */
export {resumePrompt} from './messagePresentation';
const closedRun='The previous run ended before syncing finished. Your message and any response are saved on this computer. Retry to continue the conversation.';
/** A turn that ended because the model API could not be reached or because a background task outlived the headless CLI turn did not fail at its task. */
const CONNECTION=/ENOTFOUND|EAI_AGAIN|ECONNRESET|ECONNREFUSED|ETIMEDOUT|ENETUNREACH|ENETDOWN|EHOSTUNREACH|socket hang up|Can't reach the API server|Connection error|network connection was lost|fetch failed|network issue connecting to the server|servers are experiencing high traffic right now|no route to host|network is unreachable|no such host|connection reset by peer|i\/o timeout|TLS handshake timeout|unexpected EOF|UNAVAILABLE \(code 503\)|The service is currently unavailable|ended its headless turn while background task\(s\)/i;
const BACKGROUND_HANDOFF=/ended its headless turn while background task\(s\)/i;
export function cutByConnection(result:Pick<PollLocal,'text'|'error'|'retryable'>|undefined){
 if(!result)return false;
 if(result.error&&providerLimit(result.error)?.kind==='quota')return false;
 if(result.retryable)return true;
 if(result.error&&CONNECTION.test(result.error))return true;
 const last=result.text.trim().split('\n').pop()??'';
 return /^API Error\b/i.test(last)&&CONNECTION.test(last);
}
/** Orb continues a cut turn by itself this many times; after that it waits for the user. */
const RESUME_LIMIT=3;
const CONNECTION_BACKOFF_MS=[1_000,5_000,15_000,30_000];
export function connectionRetryDelayMs(resumes:number){
 return CONNECTION_BACKOFF_MS[Math.min(Math.max(resumes-1,0),CONNECTION_BACKOFF_MS.length-1)];
}
/** A turn that only waits for its background tasks yields to a waiting message after this long. */
const BACKGROUND_WAIT_MS=10*60_000;
const offline=(error:unknown)=>/Load failed|Failed to fetch|NetworkError|network connection was lost|timed out|error sending request/i.test(String(error));
/** Core was restarting or unreachable: the answer to the launch was lost, not refused. */
const unreachable=(error:unknown)=>offline(error)||/\b(?:50[234]|52[0-6])\b|Bad Gateway|Service Unavailable|Gateway Time-?out/i.test(String(error));
const retryable=(row:QueuedLocalMessage)=>row.state==='error'||(row.state==='dispatching'&&!!row.error)||(row.state==='accepted'&&!!row.interrupted);
function requeue(stored:QueuedLocalMessage,cut:'restart'|'connection'|'background'){
 stored.state='queued';stored.autoResumed=true;stored.cut=cut;stored.resumes=(stored.resumes??0)+1;
 if(cut==='connection'||cut==='background')stored.retryAfter=Date.now()+connectionRetryDelayMs(stored.resumes);else delete stored.retryAfter;
 delete stored.error;delete stored.interrupted;
 delete stored.receipt;delete stored.result;delete stored.resultId;delete stored.resultStatus;delete stored.claimedAt;
}
const wake=()=>window.dispatchEvent(new Event(wakeEvent));
const queueChannel=()=>{
 try{
  if(typeof BroadcastChannel==='undefined')return undefined;
  const ch=new BroadcastChannel('orb:local-queue');
  (ch as unknown as {unref?:()=>void}).unref?.();
  return ch;
 }
 catch{return undefined;}
};
const tabId=crypto.randomUUID();
const announce=(key:string,id?:string)=>{
 const channel=queueChannel();
 channel?.postMessage({key,id,tabId,at:Date.now()});
 channel?.close();
};
async function locked<T>(key:string,action:()=>Promise<T>):Promise<T>{
 if(!navigator.locks?.request){
  const locks=(globalThis as {__orbQueueLocks?:Map<string,Promise<unknown>>}).__orbQueueLocks??new Map<string,Promise<unknown>>();
  (globalThis as {__orbQueueLocks?:Map<string,Promise<unknown>>}).__orbQueueLocks=locks;
  const previous=locks.get(key)??Promise.resolve();
  let release!:()=>void;
  const gate=new Promise<void>(resolve=>{release=resolve;});
  locks.set(key,previous.then(()=>gate,()=>gate));
  await previous.catch(()=>undefined);
  try{return await action();}
  finally{release();if(locks.get(key)===gate)locks.delete(key);}
 }
 return navigator.locks.request(key,action);
}
async function tryLocked(key:string,action:(lock:unknown)=>Promise<void>):Promise<void>{
 if(navigator.locks?.request){
  await navigator.locks.request(key,{ifAvailable:true},action);
  return;
 }
 const locks=(globalThis as {__orbTryLocks?:Set<string>}).__orbTryLocks??new Set<string>();
 (globalThis as {__orbTryLocks?:Set<string>}).__orbTryLocks=locks;
 if(locks.has(key)){await action(null);return;}
 locks.add(key);
 try{await action({name:key});}
 finally{locks.delete(key);}
}
const tombKey=(key:string)=>`${key}:tombstones`;
async function read(key:string){
 const [rows,tombs]=await Promise.all([readSideThread<(LocalQueueEntry|QueuedLocalMessage)[]>(key),readSideThread<string[]>(tombKey(key))]);
 const dropped=new Set(tombs??[]);
 return (rows??[]).map(fromLocalQueueEntry).filter(row=>!dropped.has(row.id));
}
async function write(key:string,rows:QueuedLocalMessage[]){
 const normalized=rows.map(toLocalQueueEntry);
 await saveSideThread(key,normalized);
 announce(key);
 if(key===storageKey())setEntries(normalized.map(fromLocalQueueEntry));
}
async function update(key:string,id:string,change:(row:QueuedLocalMessage)=>void){await locked(key,async()=>{const rows=await read(key);const row=rows.find(r=>r.id===id);if(row){change(row);await write(key,rows);}});}
export type WakeupFence={token:string;blocked:boolean};
export async function captureWakeupFences(){const key=storageKey();return locked(key,async()=>await readSideThread<Record<string,WakeupFence>>(`${key}:wake-stops`)??{});}
export async function replayWakeupStops(replay:(mission:string,token:string)=>Promise<unknown>,valid:()=>boolean){
 const key=storageKey();
 const blocked=await locked(key,async()=>{
  const fences=await readSideThread<Record<string,WakeupFence>>(`${key}:wake-stops`)??{};
  return Object.entries(fences).filter(([,fence])=>fence.blocked).map(([mission,fence])=>({mission,token:fence.token}));
 });
 const confirmed:{mission:string;token:string}[]=[];
 try{
  for(const {mission,token} of blocked){
   if(!valid()||key!==storageKey())break;
   try{
    const res=await replay(mission,token) as {cancelled?:{mission:string;token:string}[]}|undefined;
    if(Array.isArray(res?.cancelled))confirmed.push(...res.cancelled);
   }catch(error){
    // A deleted mission (404) has no continuations left to cancel; retire its stale fence.
    if(/\b404\b|not found/i.test(String(error))&&!/unknown command|command .*not found/i.test(String(error))){
     confirmed.push({mission,token});
     continue;
    }
    throw error;
   }
  }
 }finally{
  if(confirmed.length&&key===storageKey())await confirmWakeupStops(confirmed);
 }
}
export async function confirmWakeupStops(confirmations:{mission:string;token:string}[]){
 const key=storageKey();
 await locked(key,async()=>{
  const fences=await readSideThread<Record<string,WakeupFence>>(`${key}:wake-stops`)??{};let changed=false;
  for(const {mission,token} of confirmations)if(fences[mission]?.token===token&&fences[mission].blocked){fences[mission].blocked=false;changed=true;}
  if(changed)await saveSideThread(`${key}:wake-stops`,fences);
 });
}
export async function enqueueLocalMessage(request:StartLocal,text:string,options:{wakeupFence?:WakeupFence;id?:ReturnType<typeof crypto.randomUUID>;waiting?:boolean;delegated?:boolean;scheduled?:boolean;replace?:boolean}={}){
 const key=storageKey(),id=options.id??crypto.randomUUID();
 const optimisticRow:QueuedLocalMessage|undefined=(!options.delegated&&!options.scheduled&&!options.replace)
  ? {id,mission:request.id,text,request,state:'queued',waiting:options.waiting??true,delegated:options.delegated,scheduled:options.scheduled}
  : undefined;
 if(!options.delegated&&!options.scheduled){
  if(options.replace){
   publishEntries(rows=>asRows(rows).map(row=>row.id===id&&row.state==='queued'?{...row,text,request:{...request,imagePaths:[...new Set([...(request.imagePaths??[]),...(row.request.imagePaths??[]).filter(path=>text.includes(path))])]},heldAt:undefined}:row));
  }else if(optimisticRow){
   inFlightEnqueues.set(id,{key,row:optimisticRow});
   publishEntries(rows=>{const list=asRows(rows);return list.some(row=>row.id===id)?list:[...list.filter(r=>!(r.mission===request.id&&r.state==='error'&&r.interrupted)),optimisticRow];});
  }
 }
 let persisted=false;
 try {
  await locked(key,async()=>{
   const tombs=await readSideThread<string[]>(tombKey(key))??[];
   if(tombs.includes(id))return;
   const seenKey=`${key}:received`,seen=options.delegated?(await readSideThread<string[]>(seenKey)??[]):[];
   if(seen.includes(id))return;
   if(options.scheduled){
    const current=(await readSideThread<Record<string,WakeupFence>>(`${key}:wake-stops`))?.[request.id];
    if(current?.blocked||options.wakeupFence?.blocked||current?.token!==options.wakeupFence?.token){
     if(options.delegated)await saveSideThread(seenKey,[...seen,id]);
     return; // Stop invalidated this inbox snapshot, even if it arrived late.
    }
   }
   let rows=await read(key);const existing=rows.find(row=>row.id===id);
   if(options.replace){
    // An edit keeps the message's place in the queue and releases its hold.
    if(!existing||existing.state!=='queued')throw Error('This message was already sent. Your edit is still in the composer.');
    // Images stay attached while their marker is still in the edited text.
    const kept=(existing.request.imagePaths??[]).filter(path=>text.includes(path));
    existing.text=text;existing.request={...request,imagePaths:[...new Set([...(request.imagePaths??[]),...kept])]};delete existing.heldAt;
   }else if(!existing){
    if(!options.delegated&&!options.scheduled){
     // A deliberate new message or Resume supersedes an earlier interrupted/errored turn that already exhausted auto-resume.
     const stale=rows.filter(r=>r.mission===request.id&&r.state==='error'&&r.interrupted);
     for(const old of stale){
      if(old.receipt||old.result)await saveSideThread(`${key}:recovered:${old.id}:${old.receipt?.run_id??'unknown'}`,old);
     }
     if(stale.length)rows=rows.filter(r=>!(r.mission===request.id&&r.state==='error'&&r.interrupted));
    }
    rows.push({id,mission:request.id,text,request,state:'queued',waiting:options.waiting??true,delegated:options.delegated,scheduled:options.scheduled});
   }
   await write(key,rows);
   persisted=true;
   if(options.delegated)await saveSideThread(seenKey,[...seen,id]);
  });
 } finally {
  if(optimisticRow){
   inFlightEnqueues.delete(id);
   if(!persisted)publishEntries(rows=>asRows(rows).filter(r=>r.id!==id));
  }
 }
 wake();return id;
}
/** A held message pauses its conversation's queue while it is being edited. Holds
 * expire so a closed window can never block the queue for good. */
const HOLD_MS=15*60_000;
const held=(row:QueuedLocalMessage)=>!!row.heldAt&&Date.now()-row.heldAt<HOLD_MS;
export async function holdQueuedMessage(id:string){
 const key=storageKey();let text:string|undefined;
 await locked(key,async()=>{const rows=await read(key),row=rows.find(r=>r.id===id);if(!row||row.state!=='queued')return;row.heldAt=Date.now();text=row.text;await write(key,rows);});
 if(text===undefined)throw Error('This message was already sent.');
 return text;
}
export async function releaseQueuedMessage(id:string){await update(storageKey(),id,row=>{delete row.heldAt;});wake();}
/** Move a waiting message ahead of the other waiting messages of its conversation. */
export async function prioritizeQueuedMessage(id:string){
 const key=storageKey();
 await locked(key,async()=>{
  const rows=await read(key),index=rows.findIndex(r=>r.id===id),row=rows[index];
  if(!row||row.state!=='queued')return;
  rows.splice(index,1);
  const first=rows.findIndex(r=>r.mission===row.mission&&r.state==='queued');
  rows.splice(first<0?rows.length:first,0,row);
  await write(key,rows);
 });
 wake();
}
export const canDiscardQueuedMessage=(row:QueuedLocalMessage)=>!['dispatching','accepted'].includes(row.state)||!!row.interrupted||(row.state==='dispatching'&&!!row.error);
/** An interrupted send is removable only after native recovery confirms it stopped.
 * Keep its receipt/output in the recovery archive; never discard a newer attempt. */
async function discardQueuedMessage(id:string):Promise<string|undefined>{
 const key=storageKey(),snapshot=(await read(key)).find(row=>row.id===id);
 if(snapshot&&!canDiscardQueuedMessage(snapshot))throw Error('This message has already been sent.');
 if(snapshot&&(snapshot.interrupted||snapshot.state==='dispatching'))await recoverLocalLaunch(snapshot.mission);
  const text=await locked(key,async()=>{
   if(key!==storageKey())throw Error('Connection changed. The message is still saved.');
   const rows=await read(key),row=rows.find(row=>row.id===id);
   if(!row)return;
   if(snapshot&&JSON.stringify(row)!==JSON.stringify(snapshot))throw Error('This message changed while checking the previous run. Try again.');
   if(!canDiscardQueuedMessage(row))throw Error('This message has already been sent.');
   if(row.receipt||row.result)await saveSideThread(`${key}:recovered:${row.id}:${row.receipt?.run_id??'unknown'}`,row);
   const tombs=await readSideThread<string[]>(tombKey(key))??[];
   await saveSideThread(tombKey(key),[...tombs.filter(item=>item!==id),id].slice(-256));
   await write(key,rows.filter(row=>row.id!==id));
   return row.text;
  });
 wake();return text;
}
export async function removeQueuedMessage(id:string){
  const prev=entries();
  const row=prev.find(r=>r.id===id);
  if(row&&row.state==='queued'&&!row.interrupted)publishEntries(rows=>asRows(rows).filter(r=>r.id!==id));
  try{await discardQueuedMessage(id);}
  catch(e){if(row)publishEntries(rows=>{const list=asRows(rows);return list.some(r=>r.id===id)?list:mergeById(list,prev);});throw e;}
 }
export async function takeQueuedMessage(id:string){
 const text=await discardQueuedMessage(id);
 if(text===undefined)throw Error('This message is no longer queued.');
 return text;
}
export async function retryQueuedMessage(id:string){
 usageTelemetry.action('message_resend','queue');
 const key=storageKey(),row=(await read(key)).find(row=>row.id===id);
 if(!row)return;
 if(row.state==='accepted'&&row.interrupted){
  try{
   const native=await pollLocal(row.mission);
   if(!native.done){
    recordLocalFailure(row.mission,null);
    if(key===storageKey())await update(key,id,stored=>{if(stored.state==='accepted'&&stored.interrupted){delete stored.interrupted;delete stored.error;}});
    wake();
    return;
   }
  }catch(error){swallow('localQueue.sendNow.resume',{mission:id})(error);/* fall through to recovery */}
 }
 if(row.interrupted||(row.state==='dispatching'&&row.error)){
  try{await recoverLocalLaunch(row.mission);}
  catch(recovery){
   if(movedAway(recovery)){await forgetMoved(key,id);wake();return;}
   const detail=`Orb lost the local run. Retry will check that the previous agent stopped. ${String(recovery)}`;
   if(key===storageKey())await update(key,id,stored=>{stored.error=detail;});
   throw recovery;
  }
 }
 // Keep the previous attempt, including unsynced output, before a deliberate retry.
 if(row.receipt||row.result)await saveSideThread(`${key}:recovered:${row.id}:${row.receipt?.run_id??'unknown'}`,row);
 if(key!==storageKey())return;
 await update(key,id,stored=>{
  if(stored.state==='error'||(stored.state==='dispatching'&&stored.error)||(stored.state==='accepted'&&stored.interrupted)){
   stored.state='queued';delete stored.error;delete stored.interrupted;delete stored.retryAfter;
   delete stored.receipt;delete stored.result;delete stored.resultId;delete stored.resultStatus;delete stored.claimedAt;
  }
 });
 wake();
}
const settling=new Map<string,Promise<void>>();
const stopping=new Set<string>();
export async function sendQueuedNow(mission:string,id?:string){
 const key=storageKey(),runKey=`${key}:${mission}`;
 if(stopping.has(runKey))return;
 stopping.add(runKey);
 try {
  if(id)await prioritizeQueuedMessage(id);
  // The queue waits behind its first message: one that needs attention is retried first.
  const first=(await read(key)).find(row=>row.mission===mission);
  if(first&&retryable(first))await retryQueuedMessage(first.id);
  else if(first?.state==='queued'&&first.retryAfter)await update(key,first.id,stored=>{delete stored.retryAfter;});
  if(!(await read(key)).some(row=>row.mission===mission&&row.state==='queued'))return;
  // An idle/recovered conversation has nothing to stop. Only an explicit
  // missing-run response grants recovery; transport failures remain failures.
  let running = false;
  try { running = !(await pollLocal(mission)).done; }
  catch (error) { if (!/no local run/i.test(String(error))) throw error; }
  if (running) await stopLocal(mission, { cancelWakeups: false });
  // The follower saves the partial answer before closing its run receipt.
  const follower=settling.get(runKey);
  if(follower)await follower;else await recoverLocalLaunch(mission);
 }finally{stopping.delete(runKey);wake();}
}
export function startLocalQueueWorker(){
 const key=storageKey(),version=connectionVersion();let stopped=false,busy=false,again=false;
 let retryTimer:ReturnType<typeof setTimeout>|undefined,retryWakeAt=Infinity;
 const clearRetryTimer=()=>{if(retryTimer!==undefined){clearTimeout(retryTimer);retryTimer=undefined;retryWakeAt=Infinity;}};
 batch(()=>{setEntries([]);setAccepted([]);});
 const valid=()=>!stopped&&connectionVersion()===version&&storageKey()===key;
 const scheduleRetryWake=(at:number)=>{
  if(at>=retryWakeAt)return;
  clearRetryTimer();retryWakeAt=at;
  retryTimer=setTimeout(()=>{retryTimer=undefined;retryWakeAt=Infinity;if(valid())void tick();},Math.max(0,at-Date.now()));
 };
 const isMissingOnCore=(error:unknown)=>{
  const st=(error as {status?:number}|undefined)?.status;
  return st===404||st===405||st===501||/\b(?:404|405|501)\b|Mission .*not found|Mission not found/i.test(String(error));
 };
 async function localOriginSyncFlags(missionId:string){
  if(!nativeInvoke())return {localOnly:false,pending:false};
  const rows=await localOrigins(missionId).catch(()=>[]);
  const found=rows.find(r=>r.id===missionId);
  return {localOnly:!!found?.local_sync_local_only,pending:!!found?.local_sync_pending};
 }
 async function syncCoreOrSettleLocalOrigin(missionId:string,op:()=>Promise<void>):Promise<boolean>{
  if(!nativeInvoke()){await op();return false;}
  const pre=await localOriginSyncFlags(missionId);
  if(pre.localOnly)return true;
  try{await op();return false;}
  catch(error){
   if(isMissingOnCore(error)&&(pre.pending||(await localOriginSyncFlags(missionId)).pending))return true;
   throw error;
  }
 }
 async function persistResult(row:QueuedLocalMessage){
  if(!row.receipt)return;
  if(!row.userSynced){
   await syncCoreOrSettleLocalOrigin(row.mission,()=>appendClientTranscript(row.mission,'user',row.text,row.id,row.receipt));
   row.userSynced=true;
   await update(key,row.id,stored=>{stored.userSynced=true;});
  }
  if(row.result){
   const trimmed=row.result.text.trim();
   const pre=await localOriginSyncFlags(row.mission);
   // An empty answer can still have journaled tool calls or an error.
   if(!trimmed&&!pre.localOnly)await flushClientLink(row.mission);
   if((trimmed||hasTranscriptActivities(row.result.activities))&&trimmed!==row.lastSyncedText){
    await syncCoreOrSettleLocalOrigin(row.mission,()=>deliverAssistantText(row.mission,row.result!.text,row.receipt,row.resultId,row.result!.activities));
    row.lastSyncedText=trimmed;
    await update(key,row.id,stored=>{stored.lastSyncedText=trimmed;});
   }
   const failed=(row.result.exit_code!=null&&row.result.exit_code!==0)||!!row.result.error;
   // A turn cut by the connection is continued once the connection is back.
   const resume=!row.resultStatus&&cutByConnection(row.result)&&(row.resumes??0)<RESUME_LIMIT;
   recordLocalFailure(row.mission,failed&&!resume?(row.result.error||`Local process exited with code ${row.result.exit_code}`):null);
   const status=row.resultStatus??(resume?'interrupted':failed?'failed':'awaiting_user');
   try{
    if(row.scheduled&&!resume)await syncCoreOrSettleLocalOrigin(row.mission,()=>setClientMissionStatus(row.mission,status,row.receipt,row.id));
    else await syncCoreOrSettleLocalOrigin(row.mission,()=>setClientMissionStatus(row.mission,status,row.receipt));
   }catch(statusErr){
    const tag=classifyConflictError(statusErr)?.tag;
    if(!trimmed&&!resume&&(tag==='already_ended'||tag==='stale_receipt')){
     await saveSideThread(`${key}:recovered:${row.id}:${row.receipt.run_id??'unknown'}`,row);
    }else throw statusErr;
   }
   if(!valid())return;
   if(resume){
    const cut=BACKGROUND_HANDOFF.test(row.result.error??'')?'background':'connection';
    await saveSideThread(`${key}:recovered:${row.id}:${row.receipt.run_id??'unknown'}`,row);
    await update(key,row.id,stored=>requeue(stored,cut));
    window.dispatchEvent(new Event('orb:refresh'));
    return;
   }
   await locked(key,async()=>{const rows=await read(key);const next=rows.filter(r=>r.id!==row.id);await saveSideThread(key,next);if(valid())batch(()=>{setAccepted(prev=>[...prev.filter(r=>r.id!==row.id),row]);setEntries(next);});});
   window.dispatchEvent(new Event('orb:refresh'));
  }
 }
 async function syncFailed(row:QueuedLocalMessage,error:unknown){
  if(!valid())return;
  // A closed receipt cannot become writable again. Keep its output and draft,
  // but require an explicit retry instead of looping or silently replaying work.
   const conflictTag=classifyConflictError(error)?.tag;
   const closed=conflictTag==='already_ended'||conflictTag==='moved'||conflictTag==='stale_receipt';
  await update(key,row.id,stored=>{
   if(closed){stored.state='error';stored.interrupted=true;stored.error=closedRun;}
   else stored.error=`Saved locally; could not finish syncing: ${String(error)}`;
  });
  if(closed)wake();
 }
 function follow(row:QueuedLocalMessage){
  const runKey=`${key}:${row.mission}`;if(settling.has(runKey))return;
  // Set once the run is settled or confirmed stopped: the queue may then look at this mission again.
  let finished=false;
   const promise=tryLocked(`${runKey}:follow`,async lock=>{
   if(!lock)return;
   try {
    // Begin observing output immediately. A slow transcript write must not hide it.
    const output=followLocal(row.mission,()=>{});
    const attemptRunId=row.receipt?.run_id;
    const userSync=row.userSynced
      ? Promise.resolve()
      : (nativeInvoke()?syncCoreOrSettleLocalOrigin(row.mission,()=>appendClientTranscript(row.mission,'user',row.text,row.id,row.receipt)):Promise.resolve(appendClientTranscript(row.mission,'user',row.text,row.id,row.receipt))).then(async()=>{
          row.userSynced=true;
          await update(key,row.id,stored=>{if(stored.receipt?.run_id===attemptRunId)stored.userSynced=true;});
        }).catch(swallow("localQueue.syncUser", { mission: row.mission, message: row.id }));
    const result=await output;await userSync;if(!valid())return;
    const runId = row.receipt?.run_id;
    const stableResultId = (runId && !row.receipt?.legacy && runId !== '00000000-0000-0000-0000-000000000000' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(runId)
      ? runId
      : crypto.randomUUID()) as ReturnType<typeof crypto.randomUUID>;
    row={...row,result,resultId:stableResultId,resultStatus:stopping.has(runKey)?'interrupted':undefined};
    await update(key,row.id,stored=>{stored.result=result;stored.resultId=row.resultId;stored.resultStatus=row.resultStatus;});
    await persistResult(row);finished=true;
   }catch(error){
    if(!valid())return;
    if(/no local run/i.test(String(error))){
     let recovered=false;
     let detail=lostRun;
     try{await recoverLocalLaunch(row.mission);recovered=true;}
     catch(recovery){
      if(movedAway(recovery)){if(valid())await forgetMoved(key,row.id);return;}
      detail=`Orb lost the local run. Retry will check that the previous agent stopped. ${String(recovery)}`;
     }
     if(!valid())return;
     // A missing attachment or a held recovery lock is not evidence of mission failure.
     recordLocalFailure(row.mission,null);
     await update(key,row.id,stored=>{stored.interrupted=true;stored.error=detail;if(recovered)stored.state='error';});
     window.dispatchEvent(new Event('orb:refresh'));
     finished=recovered;
    }else await syncFailed(row,error);
   }
  }).then(()=>{}).finally(()=>{settling.delete(runKey);if(finished)wake();});settling.set(runKey,promise);
 }
 const tick=async()=>{
  if(!valid())return;if(busy){again=true;return;}busy=true;
  try {
   const rows=await read(key);if(!valid())return;setEntries(rows);if(!rows.length)return;
   await restoreLocalBindings();const seen=new Set<string>();
   for(const row of rows){
    if(!valid())return;if(seen.has(row.mission))continue;seen.add(row.mission);
    const runKey=`${key}:${row.mission}`;
    if(stopping.has(runKey))continue;
    if(settling.has(runKey)){
     // This queue started the turn and follows it. It has answered and only waits for a
     // background task: a message waiting behind it goes next after the same delay.
     if(rows.some(r=>r.mission===row.mission&&r.state==='queued'&&!held(r))){
      const native=await pollLocal(row.mission).catch(()=>undefined);
      if(native&&!native.done&&native.waiting_since&&Date.now()-native.waiting_since>BACKGROUND_WAIT_MS)void sendQueuedNow(row.mission).catch(swallow("localQueue.backgroundSendNow", { mission: row.mission }));
     }
     continue;
    }
    // A message that failed only because nothing could be reached was never sent: it waits again.
    if(row.state==='error'&&!row.interrupted&&!row.receipt&&unreachable(row.error)&&(row.resumes??0)<RESUME_LIMIT){
     await update(key,row.id,stored=>{if(stored.state==='error'&&!stored.receipt){stored.state='queued';stored.resumes=(stored.resumes??0)+1;stored.error='Waiting for the connection to come back.';}});
     again=true;continue;
    }
    if(row.interrupted&&row.state==='accepted'){
     // If another Orb window had transiently marked this row interrupted while this
     // window is actually running the turn, re-attach the follower and clear the error.
     try{
      const native=await pollLocal(row.mission);
      if(!valid())return;
      if(!native.done){
       recordLocalFailure(row.mission,null);
       await update(key,row.id,stored=>{if(stored.state==='accepted'&&stored.interrupted){delete stored.interrupted;delete stored.error;}});
       follow({...row,interrupted:undefined,error:undefined});
       continue;
      }
     }catch(error){swallow('localQueue.reconcile',{mission:row.mission})(error);/* no local run or poll error falls through to recovery */}
     // The previous agent was still finishing when recovery was first tried. Look again.
     try{
      await recoverLocalLaunch(row.mission);if(!valid())return;
      recordLocalFailure(row.mission,null);
      await update(key,row.id,stored=>{if(stored.state==='accepted'&&stored.interrupted){stored.state='error';stored.error=lostRun;}});
      again=true;
     }catch(recovery){
      if(movedAway(recovery)){if(valid())await forgetMoved(key,row.id);continue;}
      const detail=`Orb lost the local run. Retry will check that the previous agent stopped. ${String(recovery)}`;
      if(valid()&&row.error!==detail)await update(key,row.id,stored=>{if(stored.state==='accepted'&&stored.interrupted)stored.error=detail;});
     }
     continue;
    }
    if(row.interrupted){
     // The app restarted under a running turn and recovery confirmed that agent stopped.
     // Continue its session once without asking; a second loss waits for the user.
     const lost=row.error===lostRun&&!row.autoResumed;
     // Core closed the run while this computer was away (asleep or offline) and the turn
     // itself was cut by the connection: nothing the user has to decide.
     const away=row.error===closedRun&&cutByConnection(row.result)&&(row.resumes??0)<RESUME_LIMIT;
     if(row.state==='error'&&(lost||away)){
      const cut=lost?'restart':BACKGROUND_HANDOFF.test(row.result?.error??'')?'background':'connection';
      if(row.receipt||row.result)await saveSideThread(`${key}:recovered:${row.id}:${row.receipt?.run_id??'unknown'}`,row);
      await update(key,row.id,stored=>{
       if(stored.state!=='error'||stored.error!==row.error||(lost&&stored.autoResumed))return;
       requeue(stored,cut);
      });
      again=true;
      continue;
     }
     // If a newer run generation already executed (or an already-synced turn has a follow-up queued behind it),
     // retire the superseded interrupted row to the recovery archive so it never head-of-line blocks.
     const queuedBehind=rows.filter(r=>r.mission===row.mission&&r.id!==row.id&&r.state==='queued');
     if(row.state==='error'&&queuedBehind.length>0){
      let superseded=!!row.userSynced&&queuedBehind.some(r=>!r.delegated&&!r.scheduled);
      if(!superseded&&row.receipt?.generation!=null){
       const currentMission=await getMission(row.mission,{includeHistory:false}).catch(()=>undefined);
       superseded=currentMission?.execution?.generation!=null&&currentMission.execution.generation>row.receipt.generation;
      }
      if(superseded){
       if(row.receipt||row.result)await saveSideThread(`${key}:recovered:${row.id}:${row.receipt?.run_id??'unknown'}`,row);
       await locked(key,async()=>{
        const current=await read(key);
        const remainingMissionQueued=current.filter(r=>r.mission===row.mission&&r.id!==row.id&&r.state==='queued');
        const isGenericResume=(t:string)=>t.trim()===row.text.trim()||/^resume$/i.test(t.trim());
        const hasSpecificPrompt=remainingMissionQueued.some(r=>!isGenericResume(r.text));
        await write(key,current.filter(r=>{
         if(r.id===row.id)return false;
         if(r.mission===row.mission&&r.state==='queued'&&hasSpecificPrompt&&isGenericResume(r.text))return false;
         return true;
        }));
       });
       again=true;
      }
     }
     continue;
    }
    if(row.state==='error'&&!row.receipt&&!row.result&&/^Error:\s*This conversation changed machines or folders\./.test(row.error??'')){
     const binding=localBinding(row.mission);
     if(binding&&binding.cwd===row.request.cwd){
      const mission=await getMission(row.mission,{includeHistory:false}).catch(()=>undefined);
      if(!valid())return;
      if(mission&&isClientPlacement(mission)){
       await update(key,row.id,stored=>{
        if(stored.state==='error'&&!stored.receipt&&!stored.result&&stored.error===row.error){
         stored.state='queued';
         delete stored.error;
        }
       });
       again=true;
       continue;
      }
     }
    }
    if(row.state==='accepted'){
     if(row.result){let settled=true;await persistResult(row).catch(error=>{settled=false;return syncFailed(row,error);});if(settled)again=true;}else follow(row);
     continue;
    }
    if(row.state==='dispatching'&&row.error&&unreachable(row.error)&&(row.resumes??0)<RESUME_LIMIT){
     // The launch met a restarting or unreachable Core. Recovery confirms that no agent runs
     // for it (or stops the one that does) before the message is sent again.
     try{
      await recoverLocalLaunch(row.mission);if(!valid())return;
      recordLocalFailure(row.mission,null);
      if(row.receipt||row.result)await saveSideThread(`${key}:recovered:${row.id}:${row.receipt?.run_id??'unknown'}`,row);
      await update(key,row.id,stored=>{if(stored.state!=='dispatching'||stored.error!==row.error)return;stored.state='queued';stored.resumes=(stored.resumes??0)+1;delete stored.error;delete stored.receipt;delete stored.claimedAt;});
      again=true;
     }catch(error){swallow('localQueue.recover',{mission:row.mission})(error);/* Still unreachable, or the previous agent is still stopping: the next check tries again. */}
     continue;
    }
    if(row.state==='dispatching'&&!row.error&&Date.now()-(row.claimedAt??0)>30_000){
     await update(key,row.id,stored=>{
      if(stored.state==='dispatching'&&!stored.error)stored.error='Launch confirmation was lost. Check the previous run before retrying; this message will not be sent again automatically.';
     });
     continue;
    }
    if(row.state!=='queued')continue;
    if(rows.some(r=>r.mission===row.mission&&held(r)))continue;
    if(row.retryAfter&&row.retryAfter>Date.now()){scheduleRetryWake(row.retryAfter);continue;}
    const binding=localBinding(row.mission);if(!binding)continue;
    try {
     try{const native=await pollLocal(row.mission);if(!native.done){
      // The turn has answered; a background task that never ends must not hold the queue.
      if(native.waiting_since&&Date.now()-native.waiting_since>BACKGROUND_WAIT_MS)void sendQueuedNow(row.mission).catch(swallow("localQueue.backgroundSendNow", { mission: row.mission }));
      else await reconcileLocalRun(row.mission);
      continue;}}catch(error){if(!/no local run/i.test(String(error)))throw error;}
     await reconcileLocalRun(row.mission);if(!valid())return;
     const localOnlyOrigin=nativeInvoke()?(await localOrigins(row.mission).catch(()=>[])).find(r=>r.id===row.mission&&r.local_sync_local_only):undefined;
     const mission=localOnlyOrigin??await getMission(row.mission,{includeHistory:false});
     if(!isClientPlacement(mission)||binding.cwd!==row.request.cwd)throw Error('This conversation changed machines or folders. Remove this message and send it again.');
     if(isRunning(mission.status)||mission.status==='pending'&&!row.delegated){
      if(isRunning(mission.status)&&!localOnlyOrigin&&nativeInvoke()){
       await recoverLocalLaunch(row.mission).catch(swallow('localQueue.reconcileOrphan',{mission:row.mission}));
      }
      continue;
     }
     if(!valid())return;
     // Only the durable claim is locked: enqueue/cancel never waits for the network.
     const claimed=await locked(key,async()=>{const current=await read(key);const first=current.find(r=>r.mission===row.mission);if(first?.id!==row.id||first.state!=='queued'||current.some(r=>r.mission===row.mission&&held(r))||!valid()||stopping.has(runKey))return false;first.state='dispatching';first.claimedAt=Date.now();delete first.retryAfter;await write(key,current);return true;});
     if(!claimed)continue;
     row.state='dispatching';
     // Sending a saved follow-up explicitly reopens an archived conversation.
     // Do this after claiming it so another window cannot dispatch the same draft.
     if(mission.status==='acknowledged'&&!mission.local_sync_local_only){
      try{await reopenMission(row.mission);}catch(error){
       await update(key,row.id,stored=>{stored.state='error';stored.error=String(error);});
       continue;
      }
      if(!valid())return;
     }
     // Stop may remove the claim while reopening the mission. Start the IPC
     // invocation under the queue lock, but never hold that lock for its network work.
     const launch=await locked(key,async()=>{
      const stored=(await read(key)).find(r=>r.id===row.id);
      if(!stored||stored.state!=='dispatching'||!valid()||stopping.has(runKey))return;
      // Read model & effort at dispatch, not enqueue: changes made while a turn is
      // running apply to its next follow-up, including a cleared override.
      const model = mission.model_override ?? row.request.model;
      const effort = harnessSupportsEffort(row.request.harness)
       ? (mission.model_effort !== undefined
          ? normalizeEffort(mission.model_effort, row.request.harness) ?? undefined
          : normalizeEffort(row.request.effort, row.request.harness) ?? undefined)
       : row.request.effort;
      return {pending:startLocal({...row.request,model,effort,service_tier:row.request.harness==='codex' ? mission.service_tier ?? (mission.fast_mode ? 'fast' : 'standard') : undefined,prompt:row.autoResumed?resumedPrompt(row.request.prompt,row.cut):row.request.prompt,displayPrompt:row.text,messageId:row.id,sessionId:localBinding(row.mission)?.sessionId,permissionMode:localBinding(row.mission)?.permissionMode ?? row.request.permissionMode})};
     });
     if(!launch)continue;
     const receipt=await launch.pending;
     row.state='accepted';row.receipt=receipt;
     await update(key,row.id,stored=>{stored.state='accepted';stored.receipt=receipt;delete stored.error;});
     follow(row);
    }catch(error){
     let scheduleRetry:number|undefined;
     if(valid())await update(key,row.id,stored=>{
      // Without a connection nothing was sent: the message keeps its place and goes out when the connection returns.
      if(stored.state==='queued'&&offline(error)){stored.error='Waiting for the connection to come back.';return;}
      const msg=error instanceof Error?error.message:String(error);
      if(/^Local launch deferred: directory busy/.test(msg)){stored.state='queued';stored.error='Waiting for another local mission to release this directory.';delete stored.claimedAt;return;}
      const launchConflict=classifyConflictError(error);
      if(launchConflict?.retryable||/^Local launch rejected: 409:.*already has non-terminal run/i.test(msg)){stored.state='queued';stored.retryAfter=Date.now()+400;scheduleRetry=stored.retryAfter;delete stored.error;delete stored.claimedAt;return;}
      if((stored.state==='queued'||/^Local launch rejected:/.test(msg))&&unreachable(error)&&!stored.receipt&&(stored.resumes??0)<RESUME_LIMIT){
       stored.state='queued';stored.resumes=(stored.resumes??0)+1;stored.retryAfter=Date.now()+connectionRetryDelayMs(stored.resumes);scheduleRetry=stored.retryAfter;stored.error='Waiting for the connection to come back.';delete stored.claimedAt;return;
      }
      if(stored.state==='queued'||/^Local launch rejected:/.test(msg))stored.state='error';stored.error=stored.state==='dispatching'?`Launch outcome uncertain. Retry will check that the previous run stopped. ${String(error)}`:String(error);
     });
     if(scheduleRetry)scheduleRetryWake(scheduleRetry);
    }
   }
  }catch(error){swallow('localQueue.tick')(error);/* Durable entries stay available for the next attempt. */}
  finally{busy=false;if(again&&valid()){again=false;queueMicrotask(()=>void tick());}}
 };
  const onWake=()=>void tick();window.addEventListener(wakeEvent,onWake);const channel=queueChannel();channel?.addEventListener('message',(event:MessageEvent)=>{if(event.data?.tabId!==tabId&&valid())onWake();});void tick();// A queued row waits on a turn this window may not be following: look again on its own.
 const timer=setInterval(()=>{if(entries().some(row=>row.state==='queued'||row.state==='dispatching'||!!row.error||!!row.interrupted))onWake();},3000);window.addEventListener('online',onWake);
  return ()=>{stopped=true;clearRetryTimer();clearInterval(timer);window.removeEventListener(wakeEvent,onWake);window.removeEventListener('online',onWake);channel?.close();};
}

/** Stop removes automatic continuations still waiting on this computer. */
export async function cancelQueuedWakeups(mission:string) {
 const key=storageKey(),token=crypto.randomUUID();
 await locked(key,async()=>{
  const fences=await readSideThread<Record<string,WakeupFence>>(`${key}:wake-stops`)??{};
  fences[mission]={token,blocked:true};await saveSideThread(`${key}:wake-stops`,fences);
  const rows=await read(key);await write(key,rows.filter(r=>r.mission!==mission||!r.scheduled||r.state==='accepted'));
 });
 wake();return token;
}
