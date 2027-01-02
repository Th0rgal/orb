import { api, type Mission } from './api';
import type { StoredEvent } from './stream';
import type { SideExchange } from './sideQuestionClient';

export type ConversationCursor = { sequence:number; visibleHash:string; archive?:string };
const encoder = new TextEncoder();
export function byteTail(text:string, max:number):string {
 const bytes=encoder.encode(text);if(bytes.length<=max)return text;
 let start=bytes.length-max;while((bytes[start]&0xc0)===0x80)start++;
 return '[Earlier content omitted; read the archive.]\n'+new TextDecoder().decode(bytes.slice(start));
}
// Explicit public transcript types: never export private thinking or arbitrary metadata.
export function publicEvents(events:StoredEvent[]):StoredEvent[] {
 const allowed=new Set(['user_message','assistant_message','assistant_message_canonical','text_delta','text_op','tool_call','tool_result','error']);
 return events.filter(e=>allowed.has(e.event_type)&&e.metadata?.queued!==true).map(e=>({id:e.id,sequence:e.sequence,event_type:e.event_type,timestamp:e.timestamp,tool_call_id:e.tool_call_id,tool_name:e.tool_name,content:e.content}));
}
export async function conversationEvents(
 parent:string,
 sinceSequence?:number,
 maxPages?:number,
 options?:{limit?:number;maxPayload?:number},
):Promise<StoredEvent[]> {
 const result:StoredEvent[]=[];let before:number|undefined,pages=0;
 const limit=options?.limit??1000;
 const maxPayload=options?.maxPayload?`&max_payload=${options.maxPayload}`:'';
 // Backwards pagination freezes the upper boundary even while the mission runs.
 while(true){
  const page=await api<StoredEvent[]|{events?:StoredEvent[]}>(`/api/control/missions/${encodeURIComponent(parent)}/events?view=all&limit=${limit}&include_counts=false${maxPayload}${before===undefined?'':`&before_seq=${before}`}`);
  const rows=Array.isArray(page)?page:page.events??[];
  if(!rows.length)break;
  const next=Math.min(...rows.map(e=>e.sequence));
  if(before!==undefined&&next>=before)throw new Error('Conversation pagination did not advance.');
  result.push(...rows);
  pages++;
  if((sinceSequence!==undefined&&next<=sinceSequence)||(maxPages!==undefined&&pages>=maxPages))break;
  before=next;
 }
 return [...new Map(result.map(e=>[e.sequence,e])).values()].sort((a,b)=>a.sequence-b.sequence);
}
async function digest(text:string){return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',encoder.encode(text))),b=>b.toString(16).padStart(2,'0')).join('');}
export async function contextSnapshot(source:Mission,events:StoredEvent[],visible:string,previous?:ConversationCursor){
 const sequence=events.reduce((n,e)=>Math.max(n,e.sequence),0),visibleHash=await digest(visible);
 // A reset event log cannot inherit the old cursor.
 const cursor=previous&&previous.sequence<=sequence?previous:undefined;
 const safe=publicEvents(events),fresh=safe.filter(e=>e.sequence>(cursor?.sequence??0));
 const overview=fresh.map(e=>`[${e.sequence}] ${e.event_type}${e.tool_name?` ${e.tool_name}`:''}: ${byteTail(e.content,500)}`).join('\n');
 const initial=!cursor;
 const latestAssistant=!initial?[...fresh].reverse().find(e=>(e.event_type==='assistant_message'||e.event_type==='assistant_message_canonical')&&e.content.trim()):undefined;
 const tail=byteTail(overview,latestAssistant?3000:4500);
 const pinnedAssistant=latestAssistant&&!tail.includes(`[${latestAssistant.sequence}]`)?`Latest assistant message [${latestAssistant.sequence}]:\n${byteTail(latestAssistant.content,1500)}\nRecent public events:\n`:'';
 const recent=initial?`${byteTail(visible||source.history.filter(h=>h.role==='user'||h.role==='assistant').map(h=>`${h.role}: ${h.content}`).join('\n'),1500)}\nRecent public events:\n${byteTail(overview,3000)}`:`${pinnedAssistant}${tail}`;
 const live=!initial&&!fresh.length&&visibleHash!==cursor.visibleHash?`\nLatest visible snapshot (may be unfinished):\n${byteTail(visible,1500)}`:'';
 return {cursor:{sequence,visibleHash},safe,fresh,summary:`${initial?'Initial recent context':`New events after ${cursor.sequence} through ${sequence}`}\n${recent||'No new public events.'}${live}`};
}
/** Core and nodes give side agents the sandboxed MCP, whose get_mission_events reads the parent
 * conversation on demand. Send only the delta since the last side question instead of
 * downloading every event and re-uploading it as an archive on each new session. */
export async function lazyBtwContext(source:Mission,visible:string,previous?:ConversationCursor,sideHistory:SideExchange[]=[]){
 // Bound both row count and per-row payload size: contextSnapshot keeps at most 500 bytes per event
 // and <=4,500 bytes overall, while still needing the newest sequence so idle parent logs never reset previous.sequence.
 const events=await conversationEvents(source.id,previous?.sequence,1,{limit:150,maxPayload:2048});
 const snapshot=await contextSnapshot(source,events,visible,previous?.archive?undefined:previous);
 const sides=sideHistory.length?`\nEarlier side questions in this conversation (most recent last):\n${byteTail(sideHistory.map(e=>`Q: ${e.question}\nA: ${e.answer}`).join('\n\n'),4000)}\n`:'';
 return {cursor:{...snapshot.cursor},context:`Mission: ${source.id}\nTitle: ${source.title??''}\nStatus: ${source.status}\nParent conversation: not attached. Call the get_mission_events tool with mission_id="${source.id}" (view "transcript" for messages, "trace" for tool calls; before_seq pages back, since_seq reads newer events; latest sequence ${snapshot.cursor.sequence}). Read only what the question needs.${sides}\n${snapshot.summary}`};
}
export function prepareBtwContext(source:Mission,visible:string,destination:string,previous?:ConversationCursor,sideHistory:SideExchange[]=[],localRoot?:string){
 if (destination !== 'local') return lazyBtwContext(source,visible,previous,sideHistory);
 return import('./btwArchive').then(({archiveBtwContext}) =>
  archiveBtwContext(source,visible,destination,previous,sideHistory,localRoot));
}
