import { swallow } from "./log";
import {createSignal,onCleanup} from 'solid-js';
import {holdQueuedMessage,type LocalQueueEdit} from './localMessageQueue';
import {extractDraftImages,type DraftImage} from './imageAttachments';
type Revision={text:string;append:boolean;images?:DraftImage[]};
/** Editing a queued follow-up keeps its place: the queue is held, the composer
 * shows its text and images, and the draft typed before is restored afterwards. */
export function createQueuedEdit(o:{setRevision:(revision:Revision)=>void;onError:(message:string)=>void}){
 const [editing,setEditing]=createSignal<string>();
 const [editingRemote,setEditingRemote]=createSignal(false);
 const [sendBusy,setSendBusy]=createSignal(false);
 const [acquiring,setAcquiring]=createSignal<number>();
 let draft='',before='',revision=0;
 let draftImages:DraftImage[]=[],beforeImages:DraftImage[]=[];
 type Hold=Awaited<ReturnType<typeof holdQueuedMessage>>;
 let active:Hold|undefined;
 const drop=(hold:Hold)=>hold.release().catch(swallow("queuedEdit.release",{message:hold.id}));
 const start=async(row:{id:string;text:string;remote?:boolean})=>{
  if(sendBusy())return;
  const owner=++revision;
  if(editing()===row.id&&editingRemote()===!!row.remote){setAcquiring(undefined);return;}
  setAcquiring(row.remote?undefined:owner);
  let hold:Hold|undefined;
  if(!row.remote){
   try{hold=await holdQueuedMessage(row.id);}
   catch(e){if(owner===revision)o.onError(e instanceof Error?e.message:String(e));return;}
   finally{if(acquiring()===owner)setAcquiring(undefined);}
   if(owner!==revision||!hold.current()){await drop(hold);return;}
  }
  if(active)void drop(active);
  active=hold;
  if(!editing()){before=draft;beforeImages=draftImages;}
  const parsed=extractDraftImages(hold?.text??row.text);
  setEditingRemote(!!row.remote);
  setEditing(row.id);o.setRevision({text:parsed.text,append:false,images:parsed.images});
 };
 /** `release` resumes the queue without changes (cancel); a saved edit already released it. */
 const finish=(release:boolean)=>{
  setAcquiring(undefined);
  const id=editing(),wasRemote=editingRemote(),savedBefore=before,savedBeforeImages=beforeImages;setEditing(undefined);setEditingRemote(false);
  if(release&&active)void drop(active);
  active=undefined;
  if(id)o.setRevision({text:savedBefore,append:false,images:savedBeforeImages});
  before='';beforeImages=[];
  // Restoring the previous draft transfers ownership away from the submitted
  // edit. Only roll it back if no new input or edit has taken its place.
  const owner=++revision;
  return (submitted:string,submittedImages?:DraftImage[])=>{
   if(owner!==revision||!wasRemote||!id)return;
   before=savedBefore;
   beforeImages=savedBeforeImages;
   setEditingRemote(true);
   setEditing(id);
   o.setRevision({text:submitted,append:false,images:submittedImages??[]});
  };
 };
 const saveLocal=async(commit:(edit:LocalQueueEdit)=>Promise<boolean>)=>{
  const hold=active,owner=revision;
  if(!hold||!hold.current())return false;
  const current=()=>active===hold&&revision===owner&&hold.current();
  const saved=await commit({id:hold.id,holdId:hold.holdId,current});
  if(saved&&current())finish(false);
  return saved;
 };
 onCleanup(()=>{revision++;if(active)void drop(active);});
 // A keystroke during asynchronous acquisition must not become a fresh send.
 const composerEdit=()=>{
  const pending=acquiring(),id=editing();
  if(pending!==undefined)return {key:`pending:${pending}`,pending:true,onCancel:()=>finish(true)};
  return id?{key:active?.holdId??id,onCancel:()=>finish(true)}:undefined;
 };
 return {editing,editingRemote,sendBusy,setSendBusy,start,finish,saveLocal,composerEdit,trackDraft:(text:string,images?:DraftImage[])=>{revision++;draft=text;if(images)draftImages=images;}};
}
