import { isLive } from "./missionStatus";
import { fence } from "./missionSnapshot";
import {getApiUrl,getJwt,connectionVersion,currentCapabilityEpochKey,type Mission} from './api';
import { mergeConfirmedTitle, parseMetadataUpdatedAt } from "./clientProjectionMerge";
import {nativeInvoke} from './clientRuns';
import {note} from './diagnostics';
// Concurrent list, queue and transcript reads share one native journal scan.
// Never cache settled rows: launches and synchronization can change them immediately.
const reads=new Map<string,Promise<Mission[]>>();
let unsupportedLocalOriginsEpoch:string|null=null;
let subscribedOriginEvents=false;
function ensureOriginSyncSubscription():void{
 if(subscribedOriginEvents||typeof window==="undefined")return;
 const listen=(window as {__ORB_DESKTOP__?:{event?:{listen?:(name:string,handler:()=>void)=>Promise<()=>void>}}}).__ORB_DESKTOP__?.event?.listen;
 if(!listen)return;
 subscribedOriginEvents=true;
 void listen("orb-local-origins-changed",()=>{
  window.dispatchEvent(new Event("orb:refresh"));
 }).catch(()=>{subscribedOriginEvents=false;});
}
export async function localOrigins(missionId?:string):Promise<Mission[]>{
 const invoke=nativeInvoke();if(!invoke||!getJwt())return [];
 ensureOriginSyncSubscription();
 const epoch=currentCapabilityEpochKey();
 if(unsupportedLocalOriginsEpoch===epoch)return [];
 const version=connectionVersion();
 let read=reads.get(epoch);
 if(!read){
  read=(async()=>{
   try{const rows=await invoke('local_origin_list',{connection:{api_url:getApiUrl(),token:getJwt()}});if(version!==connectionVersion())throw new Error("Connection changed while reading local missions");return Array.isArray(rows)?rows as Mission[]:[];}
   catch(error){
    const msg=String(error);
    if(/unknown command|unknown desktop command|not found/i.test(msg)){unsupportedLocalOriginsEpoch=epoch;return [];}
    if(msg.includes("Connection changed while reading local missions"))throw error;
    note("local-origins-error",{error:msg.slice(0,120)});
    return [];
   }
  })().finally(()=>reads.delete(epoch));
  reads.set(epoch,read);
 }
 const rows=await read;
 return missionId?rows.filter(row=>row.id===missionId):rows;
}
/** Local work that Core has not accepted yet. It overrides what Core lists.
 * The shown status may be one Core confirmed, so only the journal's own run state counts;
 * a desktop build without that field never shows confirmed statuses. */
export const localPending=(mission:Mission)=>!!mission.local_sync_pending||(mission.local_run_active??mission.status==="active");
/** Local output wins while syncing; Core still owns mutable next-turn settings.
 * Otherwise a running journal's launch-time model or effort undoes a successful settings patch. */
export function withCoreEffort(local:Mission,core?:Mission):Mission {
 if(!core)return local;
 const corePlacementNewer=(fence(core.placement_revision)??0)>(fence(local.placement_revision)??0);
 return {
  ...local,
  model_override:core.model_override,
  model_effort:core.model_effort,
  service_tier:core.service_tier,
  fast_mode:core.fast_mode,
  ...(corePlacementNewer?{project:core.project,folder:core.folder,placement_revision:core.placement_revision}:{}),
 };
}
let lastObservation=0;
/** Orders requests and accepted changes made by this window, even within one millisecond. */
export const observe=()=>lastObservation=Math.max(Date.now(),lastObservation+1);
export interface Confirmation {id:string;status?:string;title?:string;deleted?:boolean;observed_at:number}
/** Persist what Core confirmed. The journal keeps the newest observation and ignores unsynchronized work. */
export async function confirmLocalOrigins(confirmations:Confirmation[]):Promise<void>{
 const invoke=nativeInvoke();if(!invoke||!getJwt()||!confirmations.length)return;
 try{await invoke('local_origin_confirm',{connection:{api_url:getApiUrl(),token:getJwt()},confirmations});}
 catch{/* The list on screen already comes from Core; an older desktop build only loses the offline copy. */}
}
/** Retire local-origin journals and bindings once Core confirms deletion. */
export function confirmDeletedLocalOrigins(ids:string[],observedAt=observe()):Promise<void>{
 const unique=[...new Set(ids.filter(Boolean))];
 for(const id of unique)unlistedReads.delete(id);
 return confirmLocalOrigins(unique.map(id=>({id,deleted:true,observed_at:observedAt})));
}
/** Compare Core's answer with the journal and remember archive, restore and title changes. */
export function rememberCoreState(local:Mission[],remote:Mission[],observedAt:number):Promise<void>{
 const known=new Map(remote.map(mission=>[mission.id,mission]));
 return confirmLocalOrigins(local.flatMap(mission=>{
  const core=known.get(mission.id);
  if(!core||localPending(mission))return [];
  const mergedTitle=typeof core.title==="string"
   ? mergeConfirmedTitle(
       mission.title??"",
       parseMetadataUpdatedAt(mission.metadata_updated_at),
       core.title,
       parseMetadataUpdatedAt(core.metadata_updated_at),
     ).title
   : undefined;
  const titleChanged=mergedTitle!==undefined&&mergedTitle!==(mission.title??"");
  if(core.status===mission.status&&!titleChanged)return [];
  // An emptied title is a title: dropping it would bring the old name back offline.
  return [{id:mission.id,status:core.status,...(mergedTitle!==undefined?{title:mergedTitle}:{}),observed_at:observedAt}];
 }));
}
/** Lists leave out archived rows. Ask Core about synchronized journal missions it did not list. */
export async function unlistedCoreState(local:Mission[],listed:Mission[],read:(id:string)=>Promise<Mission>):Promise<Mission[]>{
 const version=connectionVersion();
 if(unlistedVersion!==version){unlistedReads=new Map();unlistedVersion=version;}
 const reads=unlistedReads;
 const seen=new Set(listed.map(mission=>mission.id));
 const missing=local.filter(mission=>!seen.has(mission.id)&&!localPending(mission)).slice(0,20);
 // The list refreshes every few seconds; a conversation outside it is read far less often.
 const now=Date.now(),due=missing.filter(mission=>{const last=reads.get(mission.id);return !last||now-last.at>=(last.mission&&isLive(last.mission.status)?UNLISTED_LIVE_MS:UNLISTED_SETTLED_MS);});
 const deletedIds:string[]=[];
 await Promise.allSettled(due.map(async mission=>{
  try{const value=await read(mission.id);reads.set(mission.id,{at:Date.now(),mission:value?.id?value:undefined});}
  catch(error){
   reads.set(mission.id,{at:Date.now(),mission:undefined});
   if((error as {status?:number})?.status===404||/\b404\b|not found/i.test(String(error)))deletedIds.push(mission.id);
  }
 }));
 if(version!==connectionVersion())return [];
 if(deletedIds.length){
  await confirmDeletedLocalOrigins(deletedIds);
  if(version!==connectionVersion())return [];
  // Retirement invalidates cached rows; retain the 404 backoff for journals
  // still present in this refresh's local snapshot.
  for(const id of deletedIds)reads.set(id,{at:Date.now(),mission:undefined});
 }
 return missing.flatMap(mission=>{const value=reads.get(mission.id)?.mission;return value?[value]:[];});
}
const UNLISTED_LIVE_MS=30_000,UNLISTED_SETTLED_MS=10*60_000;
let unlistedVersion:number|undefined;
let unlistedReads=new Map<string,{at:number;mission?:Mission}>();
export function forgetUnlistedReads(){unlistedReads.clear();}
