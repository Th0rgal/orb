import {For,Show,createMemo,createSignal} from 'solid-js';
import { ErrorToast } from "./toast";
import { filterQueuedAgainstTranscript } from "./clientProjectionMerge";
import {canDiscardQueuedMessage,queuedLocalMessages,acceptedLocalMessages,removeQueuedMessage,retryQueuedMessage,sendQueuedNow} from './localMessageQueue';
import { normalizeFollowupPrompt } from './followupQueueState';
import * as Ic from './icons';
import { skillPreview } from './skillSlash';
import { messageImages } from './messageImages';
/** Follow-ups waiting for the current turn, shown like Cursor's queue: one line per
 * message, hover actions, and the row being edited marked in place. */
export function QueuedMessages(p:{mission:string;editing?:string;editDisabled?:boolean;pending?:{id:string;text:string}[];delivered?:readonly string[];deliveredTexts?:readonly string[];onEdit?:(row:{id:string;text:string})=>void;onCancel?:(id:string)=>void;onCancelPending?:(id:string)=>void}){
 const allLocal=()=>queuedLocalMessages(p.mission);
 const storedRows=()=>{
  const local=allLocal();
  const candidates=local.filter(row=>!row.error&&row.waiting&&row.state!=='accepted'&&row.state!=='dispatching');
  const keepIds=new Set(filterQueuedAgainstTranscript(candidates.map(row=>row.id),p.delivered??[]));
  return local.filter(row=>!!row.error||keepIds.has(row.id));
 };
 const pendingRows=()=> {
  const local=allLocal();
  const accepted=acceptedLocalMessages(p.mission);
  const pending=p.pending??[];
  const knownIds=[
   ...local.map(r=>r.id),
   ...accepted.map(r=>r.id),
   ...(p.delivered??[]),
  ];
  const allowedIds=new Set(filterQueuedAgainstTranscript(pending.map(item=>item.id),knownIds));
  const knownTexts=new Set<string>([
   ...local.map(r=>normalizeFollowupPrompt(r.text)),
   ...accepted.map(r=>normalizeFollowupPrompt(r.text)),
   ...(p.deliveredTexts??[]).map(normalizeFollowupPrompt),
  ].filter(Boolean));
  const seenPendingTexts=new Set<string>();
  return pending.filter(item=>{
   if(!allowedIds.has(item.id))return false;
   const norm=normalizeFollowupPrompt(item.text);
   if(norm&&(knownTexts.has(norm)||seenPendingTexts.has(norm)))return false;
   if(norm)seenPendingTexts.add(norm);
   return true;
  });
 };
 const totalCount=()=>storedRows().length+pendingRows().length;
 const rows=storedRows;
 const firstQueued=createMemo(()=>rows().findIndex(row=>row.state==='queued'));
 const canSendNow=()=>firstQueued()>=0;
 const attention=()=>rows().some(row=>!!row.error);
 const [working,setWorking]=createSignal(false),[busyIds,setBusyIds]=createSignal<Set<string>>(new Set()),[collapsed,setCollapsed]=createSignal(false),[error,setError]=createSignal('');
 const act=async(fn:()=>Promise<unknown>)=>{if(working())return;try{setWorking(true);setError('');await fn();}catch(e){setError(e instanceof Error?e.message:String(e));}finally{setWorking(false);}};
 const actRow=async(id:string,fn:()=>Promise<unknown>)=>{if(busyIds().has(id))return;setBusyIds(prev=>new Set(prev).add(id));setError('');try{await fn();}catch(e){setError(e instanceof Error?e.message:String(e));}finally{setBusyIds(prev=>{const next=new Set(prev);next.delete(id);return next;});}};
 return <Show when={totalCount()}><section class="followup-queue" classList={{collapsed:collapsed()}} aria-label="Queued messages" aria-live="polite">
  <header>
   <span class="queue-count">{totalCount()} {attention() ? "Needs attention" : rows().length ? "Queued" : "Sending…"}</span>
   <Show when={canSendNow()&&!attention()&&!p.editing}><span class="queue-hint"><Ic.ReturnIcon size={13}/> to Send</span></Show>
   <div class="queue-options">
    <button type="button" class="queue-collapse" aria-label={collapsed()?"Show queued messages":"Hide queued messages"} aria-expanded={!collapsed()} onClick={()=>setCollapsed(!collapsed())}><Ic.ChevronDown size={14}/></button>
   </div>
  </header>
  <Show when={!collapsed()}><ol classList={{scrollable:totalCount()>6}}>
   <For each={rows()}>{row=>{const display=()=>skillPreview(messageImages(row.text).text);return <li class="queue-row" classList={{editing:p.editing===row.id,failed:!!row.error}}>
    <div class="queue-line" onDblClick={()=>{if(p.onEdit&&!p.editDisabled&&row.state==='queued'&&!working()&&!busyIds().has(row.id)&&!p.editing)p.onEdit({id:row.id,text:row.text});}}>
      <span class="queue-text" title={display()}>{display()}</span>
     <Show when={p.editing===row.id} fallback={<span class="queue-row-actions">
      <Show when={p.onEdit&&row.state==='queued'}><button type="button" class="queue-action-btn" aria-label={`Edit queued message: ${display()}`} disabled={p.editDisabled||working()||busyIds().has(row.id)||!!p.editing} onClick={()=>p.onEdit!({id:row.id,text:row.text})}><Ic.PencilIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Edit</span><kbd>→</kbd></span></button></Show>
      <Show when={row.state==='queued'}><button type="button" class="queue-action-btn" aria-label={`Send now: ${display()}`} disabled={working()||busyIds().has(row.id)||!!p.editing} onClick={()=>void act(()=>sendQueuedNow(p.mission,row.id))}><Ic.ArrowUpIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Send now</span><kbd>↵</kbd></span></button></Show>
      <button type="button" class="queue-action-btn" aria-label={`Remove queued message: ${display()}`} disabled={working()||busyIds().has(row.id)||!canDiscardQueuedMessage(row)||p.editing===row.id} onClick={()=>void actRow(row.id,()=>{const res=removeQueuedMessage(row.id);return p.onCancel?res.then(()=>p.onCancel!(row.id)):res;})}><Ic.TrashIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Delete</span></span></button>
     </span>}><span class="queue-editing">Editing</span></Show>
    </div>
    <Show when={row.state==='dispatching'}><small>{row.error?'Needs review':'Sending…'}</small></Show>
    <Show when={row.error}><small class="inline-error" role="alert">{row.error}</small><Show when={row.state==='error'||row.state==='dispatching'||row.interrupted}><button type="button" class="queue-send-now" disabled={working()||busyIds().has(row.id)} onClick={()=>void actRow(row.id,()=>retryQueuedMessage(row.id))}>Retry</button></Show></Show>
   </li>;}}</For>
   <For each={pendingRows()}>{row=>{const display=()=>skillPreview(messageImages(row.text).text);return <li class="queue-row">
    <div class="queue-line">
      <span class="queue-text" title={display()}>{display()}</span>
     <Show when={p.onCancelPending} fallback={<span class="queue-editing">Sending…</span>}>
      <span class="queue-row-actions">
       <button type="button" class="queue-action-btn" aria-label={`Remove queued message: ${display()}`} onClick={()=>p.onCancelPending!(row.id)}><Ic.TrashIcon size={14}/><span class="queue-tooltip" aria-hidden="true"><span>Delete</span></span></button>
      </span>
     </Show>
    </div>
   </li>;}}</For>
  </ol></Show>
  <ErrorToast error={error()&&!rows().some(row=>row.error?.includes(error()!))?error():null} onDismiss={() => setError('')} />
 </section></Show>;
}
