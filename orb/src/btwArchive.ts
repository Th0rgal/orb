import { api, type Mission } from './api';
import { contextSnapshot, conversationEvents, type ConversationCursor } from './btwContext';
import type { SideExchange } from './sideQuestionClient';
import { transferFile, encoded } from './uploads';

const encoder = new TextEncoder();
async function archiveFile(name:string,text:string,destination:string){return (await transferFile({name,file:new File([text],name,{type:'text/plain'})},destination)).path;}
export async function archiveParts(name:string,rows:string[],write:(name:string,text:string)=>Promise<string>){
 const paths:string[]=[];let chunk:string[]=[],chunkBytes=0;
 const flush=async()=>{paths.push(await write(`${name}.${paths.length}`,chunk.join('')));chunk=[];chunkBytes=0;};
 // Bound each upload, including a single unusually large tool result. The
 // size of the chunk is kept as a count: re-encoding it for every row froze
 // the page for a minute on a long conversation.
 for(const row of rows){let bytes=encoder.encode(row+'\n');while(bytes.length){
  let end=Math.min(bytes.length,4*1024*1024);while(end>0&&end<bytes.length&&(bytes[end]&0xc0)===0x80)end--;
  const part=bytes.slice(0,end);bytes=bytes.slice(end);
  if(chunkBytes+part.length>8*1024*1024)await flush();
  chunk.push(new TextDecoder().decode(part));chunkBytes+=part.length;
 }}
 if(chunk.length||!paths.length)await flush();return paths;
}
/** Full archive snapshot, for side agents on this computer that have no Core MCP. */
export async function archiveBtwContext(source:Mission,visible:string,destination:string,previous?:ConversationCursor,sideHistory:SideExchange[]=[],localRoot?:string){
 const hasStagedArchive=!!previous?.archive?.startsWith('.paloma/conversation/')&&!sideHistory.length;
 let events=await conversationEvents(source.id,hasStagedArchive?previous!.sequence:undefined,hasStagedArchive?1:undefined);
 let snapshot=await contextSnapshot(source,events,visible,previous);
 if(hasStagedArchive&&events.length>0&&snapshot.cursor.sequence<previous!.sequence){
  events=await conversationEvents(source.id);
  snapshot=await contextSnapshot(source,events,visible,undefined);
 }
 let manifest=hasStagedArchive&&(events.length===0||snapshot.cursor.sequence>=previous!.sequence)?previous!.archive:undefined;
 if(!manifest){
 const localId=crypto.randomUUID();
 const write=async(name:string,text:string)=>{
  if(destination!=='local')return archiveFile(name,text,destination);
  if(!localRoot)throw new Error('The owning computer workspace is unavailable.');
  const rel=`.paloma/conversation/${localId}/${name}`;
  const {writeLocalFiles}=await import('./localAgents');
  await writeLocalFiles(localRoot,[{rel,encoding:'base64',content:await encoded({name,file:new File([text],name)})}]);
  return rel;
 };
 const transcript=source.history.filter(h=>h.role==='user'||h.role==='assistant').map(h=>`## ${h.role}\n\n${h.content}\n`);
 transcript.push('## Latest visible transcript (snapshot; may be unfinished)\n'+visible);
 const transcripts=await archiveParts('transcript.md',transcript,write);
 const traces=await archiveParts('events.jsonl',snapshot.safe.map(e=>JSON.stringify(e)),write);
 const sides=sideHistory.length?await archiveParts('side-history.md',sideHistory.map(e=>`## Question\n${e.question}\n## Answer\n${e.answer}`),write):[];
 manifest=await write('conversation.json',JSON.stringify({mission:source.id,captured_at:new Date().toISOString(),through_sequence:snapshot.cursor.sequence,transcript_parts:transcripts,event_parts:traces,previous_side_history_parts:sides,instructions:'Read parts in order. Parts may split a long line. Events contain public messages and tool details, without private reasoning. This is a snapshot refreshed on each /btw send.'},null,2));
 if(destination!=='local'){
  const id=manifest.match(/\/uploads\/([0-9a-f-]{36})\/conversation\.json$/)?.[1];
  if(!id)throw new Error('Invalid conversation upload receipt.');
  manifest=`.paloma/conversation/${id}/conversation.json`;
  if(destination==='core')await api(`/api/control/missions/${source.id}/btw/context`,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({manifest_id:id})});
 }
 }
 return {cursor:{...snapshot.cursor,archive:manifest},context:`Mission: ${source.id}\nTitle: ${source.title??''}\nStatus: ${source.status}\n@conversation: ${manifest}\nThis manifest points to the full available conversation and tool-event archive on this machine. Search/read only relevant passages; do not load the whole archive by default.\n${snapshot.summary}`};
}
