import { encoded, type UploadedFile } from "./uploads";
import type { DraftImage } from "./imageAttachments";
import { connectionVersion, getJwt, transportFetch } from "./api";
import type { StreamItem } from "./transcriptModel";
export type SideAttachment = { name:string; data_base64:string; media_type:string };
export type SideExchange = { id?: string; question: string; answer: string; narration?: string[]; attachments?:SideAttachment[]; at?: string; answeredAt?: string; userEventId?: string };

/** Disambiguates whether `reconciledHistory` contains Core's answer to `pending`,
 * avoiding false matches against an earlier identical prompt (e.g. `"and now?"`). */
export function doesTurnAnswerPending(
 pending: { question: string; turnId?: string; startedAt?: string },
 reconciledHistory: readonly SideExchange[],
 priorHistory: readonly SideExchange[] = [],
 historyLimit = 200,
): boolean {
 const q = pending.question.trim();
 if (!q) return false;
 if (pending.turnId && reconciledHistory.some(h => h.userEventId && h.userEventId === pending.turnId)) {
  return true;
 }
 const matches = reconciledHistory.filter(h => h.question.trim() === q);
 if (!matches.length) return false;
 const priorMatches = priorHistory.filter(h => h.question.trim() === q).length;
 if (reconciledHistory.length < historyLimit && matches.length <= priorMatches) {
  return false;
 }
 const startedMs = pending.startedAt ? Date.parse(pending.startedAt) : NaN;
 if (Number.isFinite(startedMs)) {
  const latest = matches.at(-1)!;
  const turnMs = latest.at ? Date.parse(latest.at) : NaN;
  if (Number.isFinite(turnMs) && turnMs < startedMs - 5_000) {
   return false;
  }
 }
 return true;
}
export async function sideAttachments(images:DraftImage[], files:UploadedFile[]):Promise<SideAttachment[]> {
 const newImages=images.filter(image=>!image.uploadedPath&&image.dataUrl.includes(','));
 if(newImages.length+files.length>8)throw new Error('Attach up to 8 files or images to a side question.');
 const encodedFiles=await Promise.all(files.map(async file=>({name:file.source.name,data_base64:file.dataBase64??await encoded(file.source),media_type:file.source.file?.type||'application/octet-stream'})));
 const result:SideAttachment[]=[
  ...newImages.map(image=>({name:image.name,data_base64:image.dataUrl.split(',')[1],media_type:image.type})),
  ...encodedFiles,
 ];
 if(result.reduce((n,f)=>n+f.data_base64.length,0)>24*1024*1024)throw new Error('Side question attachments must total at most 18 MiB.');
 return result;
}
export type SideEvent = {type:"status";text:string}|{type:"snapshot";text:string;narration?:string[]}| {type:"start";model:string;startedAt?:string}|{type:"delta";text:string}|{type:"turn";question:string;messageId?:string;startedAt?:string;completed?:SideExchange}|{type:"done";answer:string;answeredAt?:string;narration?:string[]}|{type:"error";message:string};
function byteTail(text:string,limit:number):string {
  const bytes=new TextEncoder().encode(text);
  if(bytes.length<=limit)return text;
  let start=bytes.length-limit;
  while(start<bytes.length&&(bytes[start]&0xc0)===0x80)start++;
  return new TextDecoder().decode(bytes.slice(start));
}
export function boundedHistory(history:SideExchange[],attachmentBudget=24*1024*1024):SideExchange[] {
  let budget=65000;const result:SideExchange[]=[];
  for(const exchange of history.slice(-20).reverse()){
    const bytes=new TextEncoder().encode(exchange.question+exchange.answer).length;
    const attached=(exchange.attachments??[]).reduce((n,file)=>n+file.data_base64.length,0);
    if(bytes>budget||attached>attachmentBudget)break;budget-=bytes;attachmentBudget-=attached;result.unshift(exchange);
  }
  return result;
}
// Exclude thinking and queued drafts. Side agents can request a labelled live snapshot.
export function sideContext(items: StreamItem[], includeLive = false): string {
  return byteTail(items.flatMap(item => {
    if(item.kind==='user') return item.queued ? [] : [`User: ${item.text}`];
    if(item.kind==='text') return item.live ? (includeLive ? [`Agent (in progress at send time): ${item.text}`] : []) : [`Agent: ${item.text}`];
    if(item.kind==='tool' && item.done) return [`Tool ${item.name}: ${JSON.stringify({args:item.args,result:item.result}).slice(0,12000)}`];
    if(item.kind==='error') return [`Recorded error: ${item.text}`];
    return [];
  }).join('\n\n'),80000);
}
export async function askSide(mission:string, question:string, context:string, history:SideExchange[], signal:AbortSignal, receive:(event:SideEvent)=>void, attachments:SideAttachment[] = []) {
  const version=connectionVersion();
  const response=await transportFetch(`/api/control/missions/${encodeURIComponent(mission)}/btw`,{
    method:'POST', headers:{'Content-Type':'application/json',Authorization:`Bearer ${getJwt()??''}`},
    body:JSON.stringify({question,context,history:boundedHistory(history,24*1024*1024-attachments.reduce((n,file)=>n+file.data_base64.length,0)).map(({narration:_narration,at:_at,userEventId:_userEventId,...exchange})=>({...exchange,attachments:exchange.attachments?.length?exchange.attachments:undefined})),...(attachments.length?{attachments}:{})}),signal,
  });
  if(!response.ok) { const detail=await response.text().catch(()=>''); throw new Error(response.status===400||response.status===413?detail.slice(0,500):response.status===422?'Core needs an update to accept these attachments. Your working agent is unaffected.':response.status===404?'Side questions are unavailable on this Core, or this conversation has not synced yet.':`Could not ask the side question (${response.status}). Check the connection and Ask model configuration.`); }
  if(!response.body) throw new Error('No answer stream received.');
  const reader=response.body.getReader(),decoder=new TextDecoder();let buffer='',complete=false;
  try {
    while(true) {
      const {done,value}=await reader.read();
      if(connectionVersion()!==version) throw new Error('Connection changed. Ask again in the current conversation.');
      buffer+=decoder.decode(value,{stream:!done});
      buffer=buffer.replace(/\r\n/g,'\n');
      let end:number;
      while((end=buffer.indexOf('\n\n'))>=0) {
        const frame=buffer.slice(0,end);buffer=buffer.slice(end+2);
        const data=frame.split('\n').filter(line=>line.startsWith('data:')).map(line=>line.slice(5).trimStart()).join('\n');
        if(!data)continue;
        const event=JSON.parse(data) as SideEvent;
        if(event.type==='error')throw new Error(event.message);
        if(event.type==='done')complete=true;
        receive(event);
      }
      if(done)break;
    }
    if(!complete)throw new Error('The answer was interrupted. Try again; the working agent is unaffected.');
  } finally {await reader.cancel().catch(()=>{});reader.releaseLock();}
}
