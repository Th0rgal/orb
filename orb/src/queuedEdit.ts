import { swallow } from "./log";
import {createSignal,onCleanup} from 'solid-js';
import {holdQueuedMessage} from './localMessageQueue';
type Revision={text:string;append:boolean};
/** Editing a queued follow-up keeps its place: the queue is held, the composer
 * shows its text, and the draft typed before is restored afterwards. */
export function createQueuedEdit(o:{setRevision:(revision:Revision)=>void;onError:(message:string)=>void}){
 const [editing,setEditing]=createSignal<string>();
 const [editingRemote,setEditingRemote]=createSignal(false);
 let draft='',before='',revision=0;
 type Hold=Awaited<ReturnType<typeof holdQueuedMessage>>;
 let active:Hold|undefined;
 const drop=(hold:Hold)=>hold.release().catch(swallow("queuedEdit.release",{message:hold.id}));
 const start=async(row:{id:string;text:string;remote?:boolean})=>{
  const owner=++revision;
  if(editing()===row.id&&editingRemote()===!!row.remote)return;
  let hold:Hold|undefined;
  if(!row.remote){
   try{hold=await holdQueuedMessage(row.id);}
   catch(e){if(owner===revision)o.onError(e instanceof Error?e.message:String(e));return;}
   if(owner!==revision||!hold.current()){await drop(hold);return;}
  }
  if(active)void drop(active);
  active=hold;
  if(!editing())before=draft;
  setEditingRemote(!!row.remote);
  setEditing(row.id);o.setRevision({text:hold?.text??row.text,append:false});
 };
 /** `release` resumes the queue without changes (cancel); a saved edit already released it. */
 const finish=(release:boolean)=>{
  const id=editing(),wasRemote=editingRemote(),savedBefore=before;setEditing(undefined);setEditingRemote(false);
  if(release&&active)void drop(active);
  active=undefined;
  if(id)o.setRevision({text:before,append:false});
  before='';
  // Restoring the previous draft transfers ownership away from the submitted
  // edit. Only roll it back if no new input or edit has taken its place.
  const owner=++revision;
  return (submitted:string)=>{
   if(owner!==revision||!wasRemote||!id)return;
   before=savedBefore;
   setEditingRemote(true);
   setEditing(id);
   o.setRevision({text:submitted,append:false});
  };
 };
 onCleanup(()=>{revision++;if(active)void drop(active);});
 return {editing,editingRemote,start,finish,trackDraft:(text:string)=>{revision++;draft=text;}};
}
