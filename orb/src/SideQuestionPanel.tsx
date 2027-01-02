import {visibleInterval} from "./visibleInterval";
import { swallow } from "./log";
import { copyText } from "./clipboard";
import { observeQueueSettlement, prepareQueueTransfer, retireQueueTransferBySource, recoverRemoteSends, remoteSendScope, reserveRemoteSend, retireRemoteSend, type RemoteSend } from "./mission/remoteSendJournal";
import {createStore, reconcile} from "solid-js/store";
const NativeInteraction = lazy(() => import("./NativeInteraction").then(m => ({ default: m.NativeInteraction })));
import * as btwMod from "./btwAgent";
import {askBtwAgent,watchBtw,stopBtw,btwSession,btwActivities,btwItems,btwThoughts,isSyntheticRemoteAssistantNote,dropBtwQueuedCursor} from "./btwAgent";
import {isMultiplexSyncActive, type StreamEvent} from "./stream";
import {activeBtwForOpen,attachMissionStream} from "./missionCache";
import {btwConfig} from "./sideQuestionStorage";
import {AgentActivity} from "./AgentActivity";
import { Composer, floatingDock } from "./composer/Composer";
import { imagePrompt, stageRemoteImages, type DraftImage } from "./imageAttachments";
import { uploadToken, type UploadedFile } from "./uploads";
import { Portal } from 'solid-js/web';
import { useSidePanel } from './FilePanel';
import { createPinnedScroll } from './mission/pinnedScroll';
import { createEffect, createMemo, createSignal, For, getOwner, lazy, on, onCleanup, onMount, runWithOwner, Show, Suspense, untrack } from 'solid-js';
import { connectionVersion, isTransientNetworkError, sendMissionMessage, type QueuedMessage } from './api';
import { consumeSideQuestionOpenHint, peekSavedSideQuestion, readSideQuestion, peekSideQuestionOpen, rememberSideQuestionOpen, writeSideQuestion, sideQuestionKey, BTW_HISTORY_LIMIT, type QueuedSideQuestion, type SavedSideQuestion } from './sideQuestionStorage';
import { RemoteQueue, type PendingRemoteQueueItem, type RemoteQueueHandle } from './RemoteQueue';
import { stepFollowupEnqueueOptimistic } from './followupQueueState';
import { QueuedMessages } from './QueuedMessages';
import { createQueuedEdit } from './queuedEdit';
import { type LocalQueueEdit, queuedLocalMessages, sendQueuedNow } from './localMessageQueue';
import { messagePresentation } from './messagePresentation';
import { ErrorToast } from './toast';
import { usageTelemetry } from './usageTelemetry';
import { turnTiming } from "./turnTiming";
import { UserTurn, ThoughtSequence, TurnTime, TurnTimes } from "./Transcript";
import { MdView } from './Markdown';
import { SideQuestionSkeleton } from './Skeleton';
import { ErrorNotice } from './ErrorNotice';
import { remoteLog } from './remoteLog';
import { doesTurnAnswerPending, sideContext, sideAttachments, type SideAttachment, type SideExchange } from './sideQuestionClient';
import { ensureUniqueIds, hiddenTurnCount, visibleTurnCount } from './transcriptGates';
import { formatElapsed, useNow } from './time';
import type { StreamItem } from './transcriptModel';
import * as Ic from './icons';
export const BTW_INITIAL_VISIBLE_TURNS = 20;
export const BTW_VISIBLE_TURNS_STEP = 20;
// A finished answer may already be in Core's history (a reconcile ran first).
function appendTurn(rows:SideExchange[],turn:SideExchange):SideExchange[]{
 const last=rows.at(-1);
 if(last&&last.question.trim()===turn.question.trim()&&last.answer.trim()===turn.answer.trim())return rows;
 return [...rows,turn].slice(-BTW_HISTORY_LIMIT);
}
function mergeLocalAttachments(serverRows:SideExchange[],localRows:SideExchange[]):SideExchange[]{
 if(!localRows.length)return serverRows.map(row=>({...row,id:row.id??crypto.randomUUID()}));
 const byPair=new Map<string,SideAttachment[]>();
 for(const row of localRows){
  if(row.attachments?.length)byPair.set(`${row.question.trim()}\u0000${row.answer.trim()}`,row.attachments);
 }
 return serverRows.map(row=>{
  const attached=row.attachments?.length?row.attachments:byPair.get(`${row.question.trim()}\u0000${row.answer.trim()}`);
  return {...row,id:row.id??crypto.randomUUID(),...(attached?.length?{attachments:attached}:{})};
 });
}
export type SideQuestionsHandle={ask:(question:string,images?:DraftImage[],files?:UploadedFile[])=>Promise<boolean>;open:()=>void};
// Local side history stays separate from mission events and the main draft.
/** A conversation moved to another harness keeps its /btw tab: a new version
 * with no tab of its own starts from the nearest earlier version's. */
async function inheritSideQuestion(mission:string){
 let chain=[mission];
 try{if('btwThreadChain' in btwMod&&typeof btwMod.btwThreadChain==='function')chain=await btwMod.btwThreadChain(mission);}catch{}
 for(const id of chain.slice(1)){
  const saved=await readSideQuestion(sideQuestionKey(id));
  // Its pending turn belongs to that version's side agent.
  if(saved)return {...saved,pending:undefined};
 }
 return undefined;
}
export function SideQuestions(p:{mission:string;onPanelMount?:()=>void;active?:boolean;items:StreamItem[];ref:(handle:SideQuestionsHandle)=>void;onTransfer:(text:string)=>void;onOpenSession?:(id:string)=>void|Promise<void>}) {
 const side=useSidePanel();
 const isActive=createMemo(()=>p.active!==false);
 const showSide=(opts?:{focus?:boolean;restore?:boolean})=>{if(isActive())side?.show(opts);};
 const hideSide=(opts?:{restore?:boolean})=>{if(isActive())side?.hide(opts);};
 const key=()=>{connectionVersion();return sideQuestionKey(p.mission);};
 const [history,setHistory]=createSignal<SideExchange[]>([]),[open,setOpen]=createSignal(false),[busy,setBusy]=createSignal(false);
 const [turnId,setTurnId]=createSignal(crypto.randomUUID());
 const [preparing,setPreparing]=createSignal(false);
 const [runStatus,setRunStatus]=createSignal('');
 const [notSent,setNotSent]=createSignal(false);
 const [draftRevision,setDraftRevision]=createSignal<{text:string;append?:boolean;images?:DraftImage[]}|undefined>();
 const [question,setQuestion]=createSignal(''),[answer,setAnswer]=createSignal(''),[narration,setNarration]=createSignal<string[]>([]),[draft,setDraft]=createSignal(''),[error,setError]=createSignal(''),[model,setModel]=createSignal('');
 const [startedAt,setStartedAt]=createSignal<string|undefined>();
 let abort:AbortController|undefined;
 // Set while this panel itself is launching/answering a question.
 let asking=false;
 let pendingBaselineHistory:SideExchange[]=[];
 let launchAbort:AbortController|undefined;
 const [expandedSteps,setExpandedSteps]=createSignal(0);
 const [pinnedExtraTurns,setPinnedExtraTurns]=createSignal(0);
 const [initialSyncPending,setInitialSyncPending]=createSignal(false);
 const baseTurnLimit=()=>BTW_INITIAL_VISIBLE_TURNS+pinnedExtraTurns();
 const visibleLimit=()=>visibleTurnCount(history().length,baseTurnLimit(),expandedSteps(),BTW_VISIBLE_TURNS_STEP);
 const hiddenCount=()=>hiddenTurnCount(history().length,baseTurnLimit(),expandedSteps(),BTW_VISIBLE_TURNS_STEP);
 const loadEarlierTurns=()=>{
  if(hiddenCount()<=0)return;
  setExpandedSteps(n=>n+1);
 };
 const pin=createPinnedScroll({
  key:()=>(open()&&isActive()?loadedKey():''),
  onUpwardAtTop:()=>{if(hiddenCount()>0)loadEarlierTurns();},
 });
 // Sending explicitly returns to the latest turn, even after reading older replies.
 const revealSentQuestion=()=>{setPinnedExtraTurns(0);pin.pin();};
 // The thread opens at its end, like the main conversation, and follows
 // streaming and resizes through the shared pinned-scroll owner.
 let shown='',prevHistoryLen=0;
 createEffect(()=>{
  const curLen=history().length;
  answer();busy();btwActivities(p.mission).length;
  const now=open()&&isActive()?loadedKey():'';
  const opened=now!==shown;
  shown=now;
  if(!now){prevHistoryLen=curLen;return;}
  if(opened){
   prevHistoryLen=curLen;
   pin.pin();
  }else{
   const grew=curLen-prevHistoryLen;
   if(grew>0&&!pin.pinned()&&prevHistoryLen>=visibleLimit()){
    setPinnedExtraTurns(extra=>extra+grew);
   }
   prevHistoryLen=curLen;
   queueMicrotask(pin.scrollIfPinned);
  }
 });
 const [storageError,setStorageError]=createSignal(false);
 const [queueToast,setQueueToast]=createSignal('');
 const [pendingAttachments,setPendingAttachments]=createSignal<SideAttachment[]>([]);
 // Fallback browser queue when `queueBtwFollowUp` is unavailable (legacy `/btw` SSE)
 // or when legacy entries from older builds are awaiting initial server reconciliation.
 const [queue,setQueue]=createSignal<QueuedSideQuestion[]>([]);
 const [sideSessionId,setSideSessionId]=createSignal('');
 const [sideSessionLocal,setSideSessionLocal]=createSignal(false);
 const [pendingQueued,setPendingQueued]=createSignal<PendingRemoteQueueItem[]>([]);
  const [confirmedQueued,setConfirmedQueued]=createSignal<(QueuedMessage&{attached?:boolean})[]>([]);
  const [sideLiveEdits,setSideLiveEdits]=createSignal<{id:string;content:string;at:number}[]>([]);
  let sideLiveClock=0;
 const [deliveredQueuedIds,setDeliveredQueuedIds]=createSignal<string[]>([]);
 const [remoteQueuedIds,setRemoteQueuedIds]=createSignal<string[]>([]);
 const [handoffId,setHandoffId]=createSignal<string>();
 let remoteQueue:RemoteQueueHandle|undefined;
 const refreshSideSession=(missionId=p.mission,fallback?:ReturnType<typeof btwSession>)=>{
  const s=btwSession(missionId)??fallback;
  setSideSessionId(s?.id??'');
  setSideSessionLocal(Boolean(s?.local));
  return s;
 };
 const queuedEdit=createQueuedEdit({
  setRevision:rev=>setDraftRevision(rev),
  onError:msg=>setQueueToast(msg),
 });
 const editingQueued=()=>queuedEdit.editing();
 const hasQueueFollowUp=()=>{
  try{return 'queueBtwFollowUp' in btwMod&&typeof btwMod.queueBtwFollowUp==='function';}catch{return false;}
 };
 const freshSession=()=>Boolean(btwSession(p.mission)?.freshSession);
 const canStartFreshSession=()=>{
  try{return 'startFreshBtwSession' in btwMod&&typeof btwMod.startFreshBtwSession==='function';}catch{return false;}
 };
 const startFreshSession=()=>{
  try{if('startFreshBtwSession' in btwMod&&typeof btwMod.startFreshBtwSession==='function')btwMod.startFreshBtwSession(p.mission);}catch{}
 };
 const sendNext=()=>{
  if(hasQueueFollowUp()||busy()||error())return;
  const next=queue()[0];if(!next)return;
  setQueue(rows=>rows.slice(1));
  void ask(next.question,[],[],next.attachments??[]);
 };
 const [loadedKey,setLoadedKey]=createSignal('');
 const markOpen=()=>{rememberSideQuestionOpen(key(),true);setOpen(true);};
 const markClosed=()=>{rememberSideQuestionOpen(key(),false);setOpen(false);};
 let wasInactive=false;
 createEffect(()=>{
  if(!isActive()){
   wasInactive=true;
   return;
  }
  const unregister=side?.register({open:markOpen,close:markClosed});
  if(wasInactive){
   wasInactive=false;
   const current=untrack(key);
   const hinted=consumeSideQuestionOpenHint(current);
   const shouldOpen=hinted||(peekSideQuestionOpen(current)??untrack(open));
   if(shouldOpen){
    if(hinted)rememberSideQuestionOpen(current,true);
    setOpen(true);
    if(hinted)side?.show();
    else side?.show({restore:true});
   }else{
    setOpen(false);
    side?.hide({restore:true});
   }
  }
  onCleanup(()=>unregister?.());
 });
 let disposed=false;
 onCleanup(()=>{disposed=true;abort?.abort();});
 let ready:Promise<void>=Promise.resolve();
 let reconnectSession:(sideId:string)=>Promise<void>=async sideId=>{await p.onOpenSession?.(sideId);};
 let watchActiveSession:((agent:NonNullable<ReturnType<typeof btwSession>>,initialAttachments?:SideAttachment[])=>void)|undefined;
 createEffect(on(key,current=>{
  const effectOwner=getOwner();
  const registerCleanup=(fn:()=>void)=>{if(effectOwner)runWithOwner(effectOwner,()=>onCleanup(fn));};
  const registerEffect=(fn:()=>void)=>{if(effectOwner)runWithOwner(effectOwner,()=>createEffect(fn));else fn();};
  asking=false;abort?.abort();abort=undefined;queuedEdit.finish(true);
  pendingBaselineHistory=[];
  setExpandedSteps(0);setPinnedExtraTurns(0);setInitialSyncPending(false);
  setLoadedKey('');setBusy(false);setHistory([]);setError('');setQueue([]);setQueueToast('');setStartedAt(undefined);
  setSideSessionId('');setSideSessionLocal(false);
  setPendingQueued([]);setConfirmedQueued([]);setSideLiveEdits([]);setDeliveredQueuedIds([]);setRemoteQueuedIds([]);setHandoffId(undefined);
  const knownOpen=peekSideQuestionOpen(current);
  if(knownOpen){setOpen(true);showSide({restore:true});}
  else{setOpen(false);hideSide({restore:true});}
  let stale=false;onCleanup(()=>{stale=true;});
  const missionId=p.mission;
  const warmInitial='peekWarmBtwState' in btwMod && typeof btwMod.peekWarmBtwState==='function'?btwMod.peekWarmBtwState(missionId):undefined;
  const cachedSaved=peekSavedSideQuestion(current);
  const cachedCleanHistory=(cachedSaved?.history??[]).filter(row=>!isSyntheticRemoteAssistantNote(row.answer)).map(row=>({...row,id:row.id??crypto.randomUUID()}));
  const frameZeroHistory=warmInitial&&(warmInitial.clean||warmInitial.history.length>cachedCleanHistory.length)
   ? mergeLocalAttachments(warmInitial.history,cachedCleanHistory)
   : cachedCleanHistory;
  if(frameZeroHistory.length)setHistory(frameZeroHistory);
  if(warmInitial?.latest)setSideSessionId(warmInitial.latest);
  if(cachedSaved){
   setDraft(cachedSaved.draft??'');
   setModel(cachedSaved.model??'');
  }
  let resync:(()=>void)|undefined;
  let migratingLegacyQueue=false;
  let unmigratedLegacyQueue:QueuedSideQuestion[]=[];
  const markDelivered=(id?:string)=>{
   if(!id)return;
   setDeliveredQueuedIds(prev=>{
    if(prev.includes(id))return prev;
    return [...prev,id];
   });
   setPendingQueued(prev=>prev.filter(item=>item.id!==id));
   if(handoffId()===id)setHandoffId(undefined);
  };
  const watchActive=(agent:NonNullable<ReturnType<typeof btwSession>>,initialAttachments?:SideAttachment[])=>{
   refreshSideSession(missionId,agent);
   if(!question().trim()||question().trim()!==agent.question.trim())pendingBaselineHistory=history();
   if(agent.startedAt)setStartedAt(agent.startedAt);
   abort?.abort();
   const controller=new AbortController();abort=controller;setBusy(true);setQuestion(agent.question);setAnswer('');setNarration([]);setError('');setNotSent(false);
   if(initialAttachments)setPendingAttachments(initialAttachments);
   let currentQuestion=agent.question;
   let currentAttachments=initialAttachments;
   void watchBtw(missionId,controller.signal,event=>{
    if(stale||controller.signal.aborted)return;
    if(event.type==='start'){setModel(event.model);if(event.startedAt)setStartedAt(event.startedAt);setRunStatus('Starting side agent…');}
    if(event.type==='status')setRunStatus(event.text);
    if(event.type==='snapshot'){setAnswer(event.text);setNarration(event.narration??[]);}
    if(event.type==='turn'){
     if(event.completed){
      const doneTurn=event.completed;
      setHistory(rows=>rows.some(row=>row.answer.trim()===doneTurn.answer.trim()&&row.question.trim()===doneTurn.question.trim())?rows:appendTurn(rows,{id:turnId(),at:doneTurn.at??startedAt(),answeredAt:doneTurn.answeredAt,question:doneTurn.question,answer:doneTurn.answer,...(doneTurn.narration?.length?{narration:doneTurn.narration}:{}),...(currentAttachments?.length?{attachments:currentAttachments}:{})}));
     }
     pendingBaselineHistory=history();
     currentQuestion=event.question;
     currentAttachments=undefined;
     markDelivered(event.messageId);
     setTurnId((event.messageId as ReturnType<typeof crypto.randomUUID>)??crypto.randomUUID());
     setStartedAt(event.startedAt??new Date().toISOString());
     setQuestion(event.question);setAnswer('');setNarration([]);setError('');setNotSent(false);setPendingAttachments([]);
     setRunStatus('Starting side agent…');
     refreshSideSession(missionId);
    }
    if(event.type==='done'){
     // A restored session can name an older question than the answer Core
     // finished; never pair them, and let Core's history settle the turn.
     const narrated=event.narration?.length?{narration:event.narration}:{};
     const attached=currentAttachments?.length?{attachments:currentAttachments}:{};
     setHistory(rows=>rows.some(row=>row.answer.trim()===event.answer.trim()&&row.question.trim()===currentQuestion.trim())?rows:appendTurn(rows,{id:turnId(),at:startedAt(),answeredAt:event.answeredAt??new Date().toISOString(),question:currentQuestion,answer:event.answer,...narrated,...attached}));
     pendingBaselineHistory=[];
     setBusy(false);setStartedAt(undefined);setRunStatus('');setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);setTurnId(crypto.randomUUID());resync?.();
     if(remoteQueuedIds().length){setTimeout(()=>{if(!stale)resync?.();},350);}
     queueMicrotask(sendNext);}
   }).catch(e=>{
    if(stale||controller.signal.aborted)return;
    if(handoffId()){
     // Send-now interrupted the active turn to promote a queued follow-up;
     // re-sync immediately instead of surfacing a transient interruption banner.
     setBusy(true);setRunStatus('Starting side agent…');setError('');
     setTimeout(()=>{if(!stale)resync?.();},250);
     return;
    }
    setError(e instanceof Error?e.message:String(e));setBusy(false);setStartedAt(undefined);
   });
  };
  watchActiveSession=watchActive;
  reconnectSession=async(sideId:string)=>{
   if(p.onOpenSession){await p.onOpenSession(sideId);return;}
   const unsent=question().trim();
   let reconnectFn:typeof btwMod.reconnectBtwSession|undefined;
   try{if('reconnectBtwSession' in btwMod)reconnectFn=btwMod.reconnectBtwSession;}catch{}
   const session=typeof reconnectFn==='function'?await reconnectFn(missionId,sideId):undefined;
   if(stale||key()!==current)return;
   pendingBaselineHistory=[];
   setError('');setNotSent(false);setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);
   if(unsent&&!draft().trim())setDraftRevision({text:unsent});
   if(session?.active)watchActive(session);
   resync?.();
  };
  // Restore per-mission `/btw` open state when switching back to a conversation
  // where `/btw` was left open, while hiding the shared right column on conversations
  // where `/btw` is closed.
  const hydrateSaved=(saved:SavedSideQuestion|undefined)=>{
  if(stale)return;
  const hinted=consumeSideQuestionOpenHint(current);
  const savedOpen=peekSideQuestionOpen(current)??Boolean(saved?.open);
  const shouldOpen=hinted||savedOpen;
  const cleanHistory=(saved?.history??[]).filter(row=>!isSyntheticRemoteAssistantNote(row.answer)).map(row=>({...row,id:row.id??crypto.randomUUID()}));
  const warmNow='peekWarmBtwState' in btwMod && typeof btwMod.peekWarmBtwState==='function'?btwMod.peekWarmBtwState(missionId):undefined;
  const initialHistory=warmNow&&(warmNow.clean||warmNow.history.length>cleanHistory.length)?mergeLocalAttachments(warmNow.history,cleanHistory):cleanHistory;
  if(warmNow?.latest)setSideSessionId(warmNow.latest);
  let launching:Promise<void>|undefined;
  try{launching=btwMod.btwLaunchPending?.(missionId);}catch{}
  let reconcileServer:typeof btwMod.reconcileBtwServerHistory|undefined;
  try{if('reconcileBtwServerHistory' in btwMod)reconcileServer=btwMod.reconcileBtwServerHistory;}catch{}
  const hasReconcile=typeof reconcileServer==='function';
  let agent=refreshSideSession(missionId,warmNow?.activeSession);
  const clearStaleActive=()=>{
   try{if('clearStaleBtwSessionActive' in btwMod&&typeof btwMod.clearStaleBtwSessionActive==='function')btwMod.clearStaleBtwSessionActive(missionId);}catch{}
   if(agent)agent={...agent,active:false,startedAt:undefined};
  };
  if(agent?.active&&warmNow&&warmNow.clean&&!warmNow.activeSession&&(!warmNow.latest||warmNow.latest===agent.id))clearStaleActive();
  const warmAnsweredPending=Boolean(
   saved?.pending&&
   !saved.pending.notSent&&
   !launching&&
   (!agent?.active||(warmNow&&!warmNow.activeSession&&warmNow.clean))&&
   warmNow&&
   doesTurnAnswerPending(saved.pending,warmNow.history,cleanHistory,BTW_HISTORY_LIMIT),
  );
  if(warmAnsweredPending&&agent?.active)clearStaleActive();
  setHistory(initialHistory);setBusy(false);setOpen(shouldOpen);
  if(shouldOpen){
   if(hinted)showSide();
   else showSide({restore:true});
  }else{
   hideSide({restore:true});
  }
  const interruptedError='Side question interrupted. Retry to request a complete answer.';
  const rawSavedError=saved?.pending?.error||'';
  const normalizedSavedError=rawSavedError.includes('Check its activity for tool errors')&&btwActivities(missionId).length===0
   ? rawSavedError.replace('Check its activity for tool errors, then retry.','The model returned an empty completion without running any tools; retry to start a clean side session.')
   : rawSavedError;
  const recoverableInterrupted=hasReconcile&&Boolean(saved?.pending&&!saved.pending.notSent&&normalizedSavedError===interruptedError);
  if(warmAnsweredPending){
   pendingBaselineHistory=[];
   setQuestion('');setAnswer('');setNarration([]);setError('');setNotSent(false);
   setPendingAttachments([]);setStartedAt(undefined);setTurnId(crypto.randomUUID());
  }else{
   pendingBaselineHistory=saved?.pending?cleanHistory:[];
   setQuestion(saved?.pending?.question??'');
   setAnswer(saved?.pending?.answer&&!isSyntheticRemoteAssistantNote(saved.pending.answer)?saved.pending.answer:'');
   setError(saved?.pending&&!launching?(recoverableInterrupted?'':(normalizedSavedError||(hasReconcile?'':interruptedError))):'');
   setNotSent(!!saved?.pending?.notSent&&!launching);
   // Retry after a restart resends under the same id, so Core can drop a copy.
   if(saved?.pending?.turnId)setTurnId(saved.pending.turnId as ReturnType<typeof crypto.randomUUID>);
   setPendingAttachments(saved?.pending?.attachments??[]);
   setStartedAt(agent?.startedAt??saved?.pending?.startedAt);
  }
  setDraft(saved?.draft??'');setModel(saved?.model??'');setStorageError(false);
  const legacySavedQueue=saved?.queue??[];
  unmigratedLegacyQueue=hasReconcile&&hasQueueFollowUp()?[...legacySavedQueue]:[];
  setQueue(legacySavedQueue);
  const lastSaved=initialHistory.at(-1)??saved?.history.at(-1);
  const lastAnswer=lastSaved?.answer;
  const emptyReply=!warmAnsweredPending&&lastAnswer!==undefined&&(lastAnswer==='The side agent finished without a text response.'||!lastAnswer.replace(/[.\s…]/g,''));
  const rawLastSaved=saved?.history.at(-1);
  const syntheticReply=!warmAnsweredPending&&rawLastSaved?.answer!==undefined&&isSyntheticRemoteAssistantNote(rawLastSaved.answer)&&!saved?.pending&&initialHistory.length===cleanHistory.length;
  if(emptyReply){pendingBaselineHistory=initialHistory.slice(0,-1);setHistory(rows=>rows.slice(0,-1));setQuestion(lastSaved!.question);setAnswer('');setNarration([]);}
  if(syntheticReply){pendingBaselineHistory=initialHistory;setQuestion(rawLastSaved!.question);setAnswer('');setNarration([]);if(!agent?.active)setError('Side question was interrupted before the agent answered. Retry to request a complete answer.');}
  let awaitingServerPending=false;
  if(launching){
   setBusy(true);setRunStatus('Starting side agent…');
   void launching.then(()=>{
    if(stale||key()!==current)return;
    const launched=btwSession(missionId);
    if(launched?.active){
     watchActive(launched);
     return;
    }
    let launchErr:{error:string;notSent:boolean}|undefined;
    try{launchErr=btwMod.btwLastLaunchError?.(missionId);}catch{}
    if(launchErr?.notSent){
     setBusy(false);setStartedAt(undefined);setRunStatus('');setNotSent(true);setError(launchErr.error);
    }else if(hasReconcile){
     awaitingServerPending=true;
     setBusy(true);setRunStatus('Reconnecting…');
     resync?.();
    }else{
     setBusy(false);setStartedAt(undefined);setRunStatus('');setError(launchErr?.error||interruptedError);
    }
   });
  }else if(agent&&(agent.active||emptyReply)){
   if(untrack(isActive)){
    watchActive(agent);
   }else if(hasReconcile){
    awaitingServerPending=true;
    setBusy(true);setRunStatus('Reconnecting…');
   }
  }else if(!warmAnsweredPending&&saved?.pending&&(!normalizedSavedError||recoverableInterrupted)&&hasReconcile){
   // An in-flight side turn runs on Core across panel unmounts and mission switches;
   // reconcile with Core before claiming the answer was interrupted.
   awaitingServerPending=true;
   setBusy(true);setRunStatus('Reconnecting…');
  }
  setLoadedKey(current);
  // Never delay the tab for it: a fork's earlier history fills an empty tab when it arrives.
  if(!saved)void Promise.resolve(activeBtwForOpen(missionId)).then(pointer=>pointer || stale ? undefined : inheritSideQuestion(missionId)).then(earlier=>{if(!stale&&key()===current&&earlier&&!history().length&&!busy())setHistory(earlier.history.filter(row=>!isSyntheticRemoteAssistantNote(row.answer)).map(row=>({...row,id:row.id??crypto.randomUUID()})));});
  // Restoring saved.open used to bring back an empty right column. The
  // side-question button still opens it.
  if(!hasReconcile){
   registerEffect(()=>{
    if(!isActive()&&abort){asking=false;abort.abort();abort=undefined;}
   });
  }
  if(hasReconcile){
   const reconcile=reconcileServer!;
   // The newest thread stays live while the tab is open: a question asked on
   // a completed thread (another device, a restart) re-dispatches a job on
   // that same mission, and its answer must show without reopening the tab.
   let latestId:string|undefined=warmNow?.latest;
   let following='',stopFollow:(()=>void)|undefined,again:ReturnType<typeof setTimeout>|undefined;
   let stopPoll:(()=>void)|undefined;
   let resumePending=false;
   let inFlight=0;
   const stopForeground=()=>{
    stopFollow?.();stopFollow=undefined;following='';
    clearTimeout(again);again=undefined;
    stopPoll?.();stopPoll=undefined;resumePending=false;
    if(abort){
     if(untrack(busy))awaitingServerPending=true;
     asking=false;
     abort.abort();abort=undefined;
    }
   };
   registerCleanup(stopForeground);
   const applyReconciled=(reconciled:Awaited<ReturnType<typeof reconcile>>)=>{
    if(reconciled.latest){latestId=reconciled.latest;setSideSessionId(prev=>prev||reconciled.latest!);}
    refreshSideSession(missionId,reconciled.activeSession);
    if(reconciled.activeSession?.startedAt)setStartedAt(reconciled.activeSession.startedAt);
    if(untrack(isActive))follow(reconciled.latest);
    const changed=reconciled.history.length!==history().length||reconciled.history.some((row,i)=>row.question!==history()[i]?.question||row.answer!==history()[i]?.answer);
    if(changed)setHistory(reconciled.history);
    if(!migratingLegacyQueue&&unmigratedLegacyQueue.length&&hasQueueFollowUp()){
     const answered=new Set(reconciled.history.map(h=>h.question.trim()));
     if(reconciled.activeSession?.question)answered.add(reconciled.activeSession.question.trim());
     unmigratedLegacyQueue=unmigratedLegacyQueue.filter(item=>item.question.trim()&&!answered.has(item.question.trim()));
     const remainingIds=new Set(unmigratedLegacyQueue.map(item=>item.id));
     setQueue(rows=>rows.filter(r=>remainingIds.has(r.id)));
     if(unmigratedLegacyQueue.length){
      migratingLegacyQueue=true;
      const batch=[...unmigratedLegacyQueue];
      void (async()=>{
       try{
        for(const item of batch){
         if(stale||key()!==current)break;
         const ok=await ask(item.question,[],[],item.attachments??[],false,item.id as ReturnType<typeof crypto.randomUUID>).catch(()=>false);
         if(ok){
          unmigratedLegacyQueue=unmigratedLegacyQueue.filter(r=>r.id!==item.id);
          setQueue(rows=>rows.filter(r=>r.id!==item.id));
         }
        }
       }finally{
        migratingLegacyQueue=false;
       }
      })();
     }
    }
    const pendingQ=question().trim();
    const answeredPending=pendingQ?doesTurnAnswerPending({question:pendingQ,turnId:turnId(),startedAt:startedAt()},reconciled.history,pendingBaselineHistory,BTW_HISTORY_LIMIT):false;
    if(answeredPending&&error()){
     pendingBaselineHistory=[];
     setError('');setNotSent(false);setStartedAt(undefined);setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);setTurnId(crypto.randomUUID());
    }
    // A restored pending turn ("Starting side agent…" or "Reconnecting…") that
    // Core has since answered is finished: show Core's answer instead of a stale spinner.
    if(answeredPending&&busy()&&!asking&&!reconciled.activeSession){
     awaitingServerPending=false;
     pendingBaselineHistory=[];
     abort?.abort();setBusy(false);setStartedAt(undefined);setRunStatus('');setError('');setNotSent(false);setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);setTurnId(crypto.randomUUID());
     queueMicrotask(sendNext);
    }
    if(reconciled.activeSession&&(!busy()||(awaitingServerPending&&!asking)||handoffId())){
     if(untrack(isActive)){
      awaitingServerPending=false;
      setHandoffId(undefined);
      watchActive(reconciled.activeSession);
     }else{
      awaitingServerPending=true;
     }
    }else if(awaitingServerPending&&!asking&&!reconciled.activeSession){
     let inflightLaunch:Promise<void>|undefined;
     try{inflightLaunch=btwMod.btwLaunchPending?.(missionId);}catch{}
     if(inflightLaunch){
      setBusy(true);setRunStatus('Starting side agent…');
      void inflightLaunch.then(()=>{
       if(stale||key()!==current)return;
       const launched=btwSession(missionId);
       if(launched?.active&&untrack(isActive)){
        awaitingServerPending=false;
        watchActive(launched);
        return;
       }
       resync?.();
      });
     }else if(reconciled.authoritative===false){
      setBusy(true);setRunStatus('Connection interrupted — reconnecting…');
     }else{
      let launchErr:{error:string;notSent:boolean}|undefined;
      try{launchErr=btwMod.btwLastLaunchError?.(missionId);}catch{}
      awaitingServerPending=false;
      setBusy(false);setStartedAt(undefined);setRunStatus('');
      setNotSent(!!launchErr?.notSent);setError(launchErr?.error||interruptedError);
     }
    }
   };
    const follow=(id:string|undefined)=>{
     if(!id||id===following||stale||!untrack(isActive))return;
     stopFollow?.();following=id;
     const onFollowEvent=(event:StreamEvent)=>{
      if(stale||!untrack(isActive))return;
      if(event.type==='user_message'&&event.data?.queued&&typeof event.data.id==='string'&&typeof event.data.content==='string'){
       const qid=event.data.id,qcontent=event.data.content;
       setSideLiveEdits(rows=>[...rows,{id:qid,content:qcontent,at:++sideLiveClock}]);
      }
      if(!['user_message','assistant_message','assistant_message_canonical','mission_status_changed'].includes(event.type))return;
      if(isMultiplexSyncActive()&&'peekWarmBtwState' in btwMod&&typeof btwMod.peekWarmBtwState==='function'){
       queueMicrotask(()=>{
        if(stale||key()!==current||!untrack(isActive))return;
        const warmCurrent=btwMod.peekWarmBtwState(missionId);
        if(warmCurrent&&warmCurrent.clean){
         applyReconciled({...warmCurrent,authoritative:true});
         return;
        }
        clearTimeout(again);again=setTimeout(()=>{if(!stale&&untrack(isActive))sync(history(),true);},300);
       });
       return;
      }
      clearTimeout(again);again=setTimeout(()=>{if(!stale&&untrack(isActive))sync(history(),true);},300);
     };
     stopFollow=attachMissionStream(id,{
      onEvent:onFollowEvent,
      onBatch:evs=>{for(const ev of evs)onFollowEvent(ev);},
      onLagged:()=>{if(!stale&&untrack(isActive))sync(history(),true);},
      onReady:()=>{},
      onDisconnected:()=>{},
     });
    };
   let generation=0;
   // Only the newest read applies: an older, slower one never rolls back history.
   const sync=(local:Parameters<typeof reconcile>[1],force=false,background=false,initialCold=false)=>{
    resumePending=false;
    const mine=++generation;inFlight++;
    if(initialCold)setInitialSyncPending(true);
    const opts=force&&background?{force:true,priority:'p2' as const}:force?{force:true}:background?{priority:'p2' as const}:undefined;
    let pointer:Awaited<ReturnType<typeof activeBtwForOpen>>;
    const read = async () => {
     pointer = await activeBtwForOpen(missionId);
     // Only a full read can say what became of a restored question.
     if(awaitingServerPending)pointer=undefined;
     if(stale || key()!==current || mine!==generation)return;
     return reconcile(missionId,local,undefined,pointer ? {...opts, pointer} : opts);
    };
    void read().then(reconciled=>{
     if(!reconciled)return;
     if(stale||key()!==current||mine!==generation)return;
     if(pointer&&awaitingServerPending){resync?.();return;}
     // A discarded read hands back the history it started from: keep any answer shown since.
     applyReconciled(reconciled.authoritative===false&&reconciled.history===local?{...reconciled,history:history()}:reconciled);
    }).catch(e=>{
     if(!stale&&key()===current&&mine===generation&&awaitingServerPending&&!asking){
      if(isTransientNetworkError(e)){
       setBusy(true);setRunStatus('Connection interrupted — reconnecting…');
      }else{
       awaitingServerPending=false;
       setBusy(false);setStartedAt(undefined);setRunStatus('');setError(interruptedError);
      }
     }
     swallow("sideQuestions.reconcile")(e);
    }).finally(()=>{
     inFlight=Math.max(0,inFlight-1);
     if(resumePending&&inFlight===0){
      resumePending=false;
      if(document.visibilityState!=='hidden'&&key()===current)resync?.();
     }
     // A resume can supersede the first read. Only its newest successor may finish hydration.
     if(!stale&&key()===current&&mine===generation)setInitialSyncPending(false);
    });
   };
   resync=()=>{if(!stale&&untrack(isActive))sync(history(),true);};
   const coldEmpty=!initialHistory.length&&!(warmNow&&warmNow.clean);
   const needsImmediateSync=Boolean(
    shouldOpen||
    (untrack(isActive)&&side?.visible())||
    launching||
    agent?.active||
    awaitingServerPending||
    unmigratedLegacyQueue.length||
    (saved?.pending&&!warmAnsweredPending)||
    (warmNow&&(!warmNow.clean||Boolean(warmNow.activeSession))),
   );
   let syncedInitially=false;
   let wasDeactivated=false;
   registerEffect(()=>{
    if(!isActive()){
     wasDeactivated=true;
     stopForeground();
     return;
    }
    if(latestId)follow(latestId);
    // The live stream can sit on a dead cursor (sleep, proxy, reconnect):
    // re-read Core periodically when SSE is used or a turn is busy; skip idle HTTP
    // polling when the heartbeat-monitored multiplex WebSocket is active.
    const refresh=(resume:boolean)=>{
     if(stale||!untrack(isActive)||(isMultiplexSyncActive()&&!untrack(busy)&&!awaitingServerPending))return;
     if(inFlight===0)resync?.();
     else if(resume)resumePending=true;
    };
    stopPoll=visibleInterval(15000,()=>refresh(false),()=>refresh(true));
    onCleanup(()=>{
     stopFollow?.();stopFollow=undefined;following='';
     clearTimeout(again);again=undefined;
     stopPoll?.();stopPoll=undefined;resumePending=false;
    });
    if(!syncedInitially){
     syncedInitially=true;
     wasDeactivated=false;
     sync(initialHistory,Boolean((saved?.pending&&!warmAnsweredPending)||(warmNow&&(!warmNow.clean||Boolean(warmNow.activeSession)))),!needsImmediateSync,coldEmpty);
    }else if(wasDeactivated){
     wasDeactivated=false;
     sync(untrack(history),Boolean(untrack(busy)||awaitingServerPending||!isMultiplexSyncActive()),!untrack(open));
    }
   });
  }
  };
  if(cachedSaved){
   hydrateSaved(cachedSaved);
   ready=Promise.resolve();
  }else{
   ready=readSideQuestion(current).then(hydrateSaved);
  }
 }));
 createEffect(()=>{
  const missionId=p.mission;
  const visible=isActive()&&(side?side.visible()&&open():open());
  if(!visible||!missionId)return;
  let stopOpen:(()=>void)|undefined;
  try{
   if('noteBtwPanelOpen' in btwMod&&typeof btwMod.noteBtwPanelOpen==='function'){
    stopOpen=btwMod.noteBtwPanelOpen(missionId,true);
   }
  }catch{}
  onCleanup(()=>stopOpen?.());
 });
 createEffect(()=>{
  const current=key();
  const snapshot={history:history(),draft:draft(),model:model(),open:open(),docked:true,
    pending:(busy()||error())?{question:question(),answer:answer(),error:error(),attachments:pendingAttachments(),turnId:turnId(),...(startedAt()?{startedAt:startedAt()}:{}),...(notSent()?{notSent:true}:{})}:undefined,
    queue:queue()};
  if(loadedKey()===current){
   void writeSideQuestion(current,snapshot).then(saved=>{if(key()===current)setStorageError(!saved);});
  }
 });
 const showQueueReceipt=(
  missionId:string,text:string,attachments:SideAttachment[],
  res:Awaited<ReturnType<typeof btwMod.queueBtwFollowUp>>,
  running?:NonNullable<ReturnType<typeof btwSession>>,
 )=>{
   setSideSessionId(res.missionId);
   setSideSessionLocal(res.local);
   if(running&&res.queued&&res.missionId===running.id){
    setTurnId(crypto.randomUUID());
    setStartedAt(running.startedAt);
    watchActiveSession?.(running,[]);
   }
   if(!res.local){
    if(res.queued){
     setConfirmedQueued(rows=>[...rows.filter(r=>r.id!==res.id),{id:res.id,content:res.prompt,attached:attachments.length>0||undefined}]);
    }else{
     // The running turn finished right before Core admitted our message, so Core started this turn immediately.
     setDeliveredQueuedIds(rows=>rows.includes(res.id)?rows:[...rows,res.id]);
     const existing=refreshSideSession(missionId);
     const active={...(existing??{id:res.missionId,question:text,harness:btwConfig().harness,model:btwConfig().model,local:false,active:true,baseline:0}),question:text,active:true,startedAt:existing?.startedAt??new Date().toISOString()};
     setStartedAt(active.startedAt);
     setTurnId(res.id as ReturnType<typeof crypto.randomUUID>);
     watchActiveSession?.(active,attachments);
    }
   }
 };
 const submitQueuedFollowUp=async(
  text:string,
  images:DraftImage[],
  files:UploadedFile[],
  retryAttachments:SideAttachment[]|undefined,
  clientMessageId:ReturnType<typeof crypto.randomUUID>=crypto.randomUUID(),
  replace:LocalQueueEdit|false=false,
 )=>{
  const selected=key(),missionId=p.mission;
  const attachments=retryAttachments??await sideAttachments(images,files);
  if(selected!==key())return false;
  for(const file of files)text=text.replaceAll(uploadToken(file.path),`[File: ${file.source.name}]`);
  if(replace&&(!replace.current()||!hasQueueFollowUp()))return false;
  if(!hasQueueFollowUp()){
   setQueue(rows=>[...rows,{id:clientMessageId,question:text,attachments}].slice(0,20));
   markOpen();showSide();setDraft('');
   revealSentQuestion();
   return true;
  }
  const queueFn=btwMod.queueBtwFollowUp;
  if(!replace){
   setPendingQueued(rows=>{
    const step=stepFollowupEnqueueOptimistic({
     serverRev:1,
     clientMsgId:clientMessageId,
     trackedMsgId:rows.find(r=>r.id===clientMessageId)?.id,
     postedAfterSeq:history().length,
     alreadyDelivered:deliveredQueuedIds().includes(clientMessageId),
    });
    return step.admitted&&step.optimisticLiveNext
     ? [...rows,{id:clientMessageId,content:text,attached:attachments.length>0||undefined}]
     : rows;
   });
  }
  markOpen();showSide();setDraft('');
  revealSentQuestion();
  try{
   const res=await queueFn(missionId,text,sideContext(p.items,true),history(),attachments,clientMessageId,replace);
   if(selected!==key())return true;
   setPendingQueued(rows=>rows.filter(r=>r.id!==clientMessageId));
   showQueueReceipt(missionId,text,attachments,res);
   return true;
  }catch(e){
   setPendingQueued(rows=>rows.filter(r=>r.id!==clientMessageId));
   if(selected===key())setQueueToast(e instanceof Error?e.message:String(e));
   return false;
  }
 };
 const ask=async(text:string,images:DraftImage[]=[],files:UploadedFile[]=[],retryAttachments?:SideAttachment[],retryTurn=false,clientMessageId?:ReturnType<typeof crypto.randomUUID>)=>{
  text=text.trim();if(!text)return false;
  const selected=key();await ready;if(selected!==key())return false;
  if(busy()){
   return submitQueuedFollowUp(text,images,files,retryAttachments,clientMessageId);
  }
  if(retryTurn&&!notSent()&&'reconcileBtwServerHistory' in btwMod&&typeof btwMod.reconcileBtwServerHistory==='function'){
   const current=key(),missionId=p.mission;
   setBusy(true);setError('');setRunStatus('Reconnecting…');
   const check=()=>btwMod.reconcileBtwServerHistory(missionId,history(),undefined,{force:true}).catch(()=>({history:history(),authoritative:false} as Awaited<ReturnType<typeof btwMod.reconcileBtwServerHistory>>));
   let reconciled=await check();
   if(reconciled?.authoritative===false&&current===key())reconciled=await check();
   if(current!==key())return false;
   if(reconciled){
    if(reconciled.latest)setSideSessionId(prev=>prev||reconciled.latest!);
    refreshSideSession(missionId,reconciled.activeSession);
    const changed=reconciled.history.length!==history().length||reconciled.history.some((row,i)=>row.question!==history()[i]?.question||row.answer!==history()[i]?.answer);
    if(changed)setHistory(reconciled.history);
    if(doesTurnAnswerPending({question:text,turnId:turnId(),startedAt:startedAt()},reconciled.history,pendingBaselineHistory,BTW_HISTORY_LIMIT)&&!reconciled.activeSession){
     pendingBaselineHistory=[];
     setBusy(false);setStartedAt(undefined);setRunStatus('');setError('');setNotSent(false);
     setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);setTurnId(crypto.randomUUID());
     queueMicrotask(sendNext);
     return true;
    }
    if(reconciled.activeSession&&reconciled.activeSession.question.trim()===text){
     watchActiveSession?.(reconciled.activeSession,retryAttachments);
     return true;
    }
    // The answer may exist: never ask twice on an unfinished check.
    if(reconciled.authoritative===false){
     setBusy(false);setRunStatus('');setError('Couldn’t check whether this was already answered. Retry in a moment.');
     return false;
    }
   }
  }
  if(clientMessageId)setTurnId(clientMessageId);
  else if(!preparing()&&(!retryTurn||!notSent()||error().includes('idempotency_conflict')))setTurnId(crypto.randomUUID());
  setPreparing(false);
  const current=key(),missionId=p.mission,activeTurnId=turnId(),context=sideContext(p.items,true),controller=new AbortController(),launchController=new AbortController();abort=controller;launchAbort=launchController;
  let attachments:SideAttachment[];
  const askedAt=new Date().toISOString();
  setStartedAt(askedAt);setBusy(true);setRunStatus('Sending…');
  try { attachments=retryAttachments??await sideAttachments(images,files); }
  catch(e){setBusy(false);setStartedAt(undefined);setRunStatus('');throw e;}
  if(launchController.signal.aborted)return false;
  for(const file of files)text=text.replaceAll(uploadToken(file.path),`[File: ${file.source.name}]`);
  if(current===key()){
   pendingBaselineHistory=history();
   setPendingAttachments(attachments);
   markOpen();showSide();setBusy(true);setQuestion(text);setAnswer('');setNarration([]);setError('');setNotSent(false);setDraft('');
   revealSentQuestion();
  }
  asking=true;
  let currentQuestion=text;
  void askBtwAgent(missionId,text,context,history(),controller.signal,event=>{
   if(current!==key()||controller.signal.aborted)return;
   refreshSideSession(missionId);
   if(event.type==='start'){setModel(event.model);if(event.startedAt)setStartedAt(event.startedAt);setRunStatus('Starting side agent…');}
   if(event.type==='status')setRunStatus(event.text);
   if(event.type==='snapshot'){setAnswer(event.text);setNarration(event.narration??[]);}
   if(event.type==='delta')setAnswer(value=>value+event.text);
   if(event.type==='turn'){
    if(event.completed){
     const doneTurn=event.completed;
     setHistory(rows=>rows.some(row=>row.answer.trim()===doneTurn.answer.trim()&&row.question.trim()===doneTurn.question.trim())?rows:appendTurn(rows,{id:turnId(),at:doneTurn.at??startedAt(),answeredAt:doneTurn.answeredAt,question:doneTurn.question,answer:doneTurn.answer,...(doneTurn.narration?.length?{narration:doneTurn.narration}:{})}));
    }
    pendingBaselineHistory=history();
    currentQuestion=event.question;
    if(event.messageId){
     const deliveredId=event.messageId;
     setDeliveredQueuedIds(prev=>{
      if(prev.includes(deliveredId))return prev;
      return [...prev,deliveredId];
     });
     setPendingQueued(prev=>prev.filter(item=>item.id!==deliveredId));
     if(handoffId()===deliveredId)setHandoffId(undefined);
     setTurnId(deliveredId as ReturnType<typeof crypto.randomUUID>);
    }else setTurnId(crypto.randomUUID());
    setStartedAt(event.startedAt??new Date().toISOString());
    setQuestion(event.question);setAnswer('');setNarration([]);setError('');setNotSent(false);setPendingAttachments([]);
    setRunStatus('Starting side agent…');
   }
   if(event.type==='done'){
    const next=appendTurn(history(),{id:turnId(),at:startedAt(),answeredAt:event.answeredAt??new Date().toISOString(),question:currentQuestion,answer:event.answer,...(event.narration?.length?{narration:event.narration}:{}),...(currentQuestion===text?{attachments}:{})});
    pendingBaselineHistory=[];
    setHistory(next);setBusy(false);setStartedAt(undefined);setRunStatus('');
    setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);setTurnId(crypto.randomUUID());
   }
  },attachments,launchController.signal,activeTurnId).then(result=>{
   if(!result||current!==key()||controller.signal.aborted||launchController.signal.aborted)return;
   asking=false;
   showQueueReceipt(missionId,text,attachments,result.receipt,result.running);
  }).catch(e=>{
   if(current!==key()||controller.signal.aborted)return;
   if(handoffId())return;
   setNotSent((e as {notSent?:unknown})?.notSent===true);setError(e instanceof Error?e.message:String(e));
  })
  .finally(()=>{
   if(abort===controller)asking=false;
   refreshSideSession(missionId);
   if(current===key()&&abort===controller&&!handoffId()){setBusy(false);setStartedAt(undefined);setRunStatus('');queueMicrotask(sendNext);}
  });
  return true;
 };
 // The side agent owns a separate mission and a private wrapped prompt.
 // Never render that prompt or allow the main mission to retry it.
 const sideScope=createMemo(()=>{
  const id=sideSessionId();
  if(!id||sideSessionLocal())return;
  const scope=remoteSendScope(id);
  return scope&&JSON.stringify(["btw",p.mission,scope]);
 });
 const [pendingTransfers,setPendingTransfers]=createSignal<RemoteSend[]>([]);
 const [transferTick,reloadTransfers]=createSignal(0);
 const [postingTransfer,setPostingTransfer]=createSignal(false);
 const refreshTransfers=()=>reloadTransfers(n=>n+1);
 createEffect(on([sideScope,transferTick],([scope])=>{
  setPendingTransfers([]);
  if(!scope)return;
  onCleanup(observeQueueSettlement(scope,refreshTransfers));
  let live=true;
  onCleanup(()=>{live=false;});
  void recoverRemoteSends(scope).then(rows=>{
   if(live)setPendingTransfers(rows);
  }).catch(swallow("btw.recoverTransfers"));
 }));
 const [claimedSources,setClaimedSources]=createSignal<string[]>();
 const pendingTransfer=()=>pendingTransfers().find(row=>!row.awaitingRemoval||
  (claimedSources()&&!remoteQueuedIds().includes(row.sourceId!)));
 createEffect(()=>{
  const scope=sideScope();
  if(!scope)return;
  const delivered=new Set([...deliveredQueuedIds(),...history().flatMap(turn=>turn.userEventId?[turn.userEventId]:[])]);
  for(const row of pendingTransfers()){
   if(row.awaitingRemoval&&row.sourceId&&(delivered.has(row.sourceId)||claimedSources()?.includes(row.sourceId)))
    void retireQueueTransferBySource(scope,row.sourceId,row.id).catch(swallow("btw.retireQueueTransfer"));
  }
  const known=new Set([...remoteQueuedIds(),...delivered]);
  const confirmed=pendingTransfers().filter(row=>!row.awaitingRemoval&&known.has(row.id));
  if(!confirmed.length)return;
  setPendingTransfers(rows=>rows.filter(row=>!confirmed.includes(row)));
  for(const row of confirmed)void retireRemoteSend(scope,row.id,row.id).catch(swallow("btw.confirmEcho"));
 });
 const prepareSideImmediate=async(row:PendingRemoteQueueItem)=>{
  const scope=sideScope();
  if(!scope)throw new Error("Wait for the original side session before sending.");
  const parent=p.mission,target=sideSessionId();
  const {release,retire}=await prepareQueueTransfer(scope,row.id,row.content,[]);
  return {retire,release:async()=>{
   const transfer=await release();
   if(!disposed&&scope===sideScope())btwMod.rekeyBtwQueuedCursor(parent,target,row.id,transfer.id);
   return {...row,id:transfer.id};
  }};
 };
 const sendSideImmediate=async(
  ordered:PendingRemoteQueueItem[],
  liveInjected?:PendingRemoteQueueItem[],
  retry=false,
 )=>{
  const targetId=sideSessionId();
  if(!targetId)return;
  if(liveInjected?.length){
   const first=liveInjected[0];
   setHandoffId(first.id);
   setConfirmedQueued(rows=>rows.filter(r=>r.id!==first.id));
   return;
  }
  if(!ordered.length||postingTransfer())return;
  const scope=sideScope(),version=connectionVersion(),parent=p.mission;
  if(!scope)throw new Error("Wait for the original side session before sending.");
  const current=()=>!disposed&&sideScope()===scope&&connectionVersion()===version&&p.mission===parent&&sideSessionId()===targetId;
  setPostingTransfer(true);
  try{
   const records=await recoverRemoteSends(scope);
   const batch=ordered.map(item=>{
    const row=records.find(candidate=>candidate.id===item.id&&!candidate.awaitingRemoval);
    if(!row)throw new Error("This side question is no longer pending.");
    return row;
   });
   if(!current())return;
   if(!retry){
    abort?.abort();
    setBusy(false);setStartedAt(undefined);setHandoffId(undefined);setRunStatus('');
    await stopBtw(parent,targetId);
   }
   let watching=false;
   for(const row of batch){
    if(!current())return;
    if(!await reserveRemoteSend(scope,row,true))continue;
    if(!current())return;
    if(row.sourceId)btwMod.rekeyBtwQueuedCursor(parent,targetId,row.sourceId,row.id);
    const receipt=await sendMissionMessage(targetId,row.staged,undefined,row.id);
    await retireRemoteSend(scope,row.id,receipt.id).catch(swallow("btw.confirmTransfer"));
    if(!current())return;
    if(receipt.replacement){
     await reconnectSession(receipt.replacement.id);
     return;
    }
    if(receipt.queued){
     setConfirmedQueued(rows=>[...rows.filter(r=>r.id!==row.id),{id:row.id,mission_id:targetId,content:row.staged}]);
     continue;
    }
    const session=btwSession(parent);
    if(!watching&&session?.id===targetId){
     watching=true;
     pendingBaselineHistory=history();
     setTurnId(row.id);
     watchActiveSession?.({...session,question:messagePresentation(row.text).text,active:true,startedAt:new Date().toISOString()});
    }
   }
  }finally{
   setPostingTransfer(false);
   if(retry)refreshTransfers();
  }
 };
 const discardTransfer=async(row:RemoteSend)=>{
  const scope=sideScope();
  if(!scope||!pendingTransfers().includes(row))return;
  await retireRemoteSend(scope,row.id,null);
  if(scope===sideScope()){
   if(!row.awaitingRemoval)dropBtwQueuedCursor(p.mission,row.id);
   refreshTransfers();
  }
 };
 const sendQueueFromSideComposer=()=>{
  if(editingQueued())return;
  if(sideSessionLocal()){
   const id=sideSessionId();
   const next=id?queuedLocalMessages(id).find(row=>row.waiting&&row.state==='queued'):undefined;
   if(next&&id)void sendQueuedNow(id,next.id).catch(e=>setQueueToast(e instanceof Error?e.message:String(e)));
   return;
  }
  if(remoteQueue?.hasQueued())void remoteQueue.sendNow();
 };
 const editFirstSideQueued=()=>{
  if(editingQueued())return;
  if(sideSessionLocal()){
   const id=sideSessionId();
   const first=id?queuedLocalMessages(id).find(row=>row.waiting&&row.state==='queued'):undefined;
   if(first)void queuedEdit.start({id:first.id,text:first.text});
   return;
  }
  remoteQueue?.editFirst();
 };
 const reveal=()=>{markOpen();showSide({focus:true});};
 p.ref({ask,open:reveal});
 const escape=(event:KeyboardEvent)=>{
  if(event.key==='Escape'&&!event.defaultPrevented&&open()&&isActive()&&!side){
   event.preventDefault();markClosed();
  }
 };
 onMount(()=>window.addEventListener('keydown',escape));
 onCleanup(()=>window.removeEventListener('keydown',escape));
 const cancel=()=>{
  const controller=abort,turn=turnId(),parent=p.mission;
  const current=()=>parent===p.mission&&controller===abort&&turn===turnId()&&busy();
  launchAbort?.abort();
  void stopBtw(parent).then(result=>{
   if(result==='terminal'||!current())return;
   asking=false;controller?.abort();abort=undefined;
   setConfirmedQueued([]);setSideLiveEdits([]);setPendingQueued([]);
   setBusy(false);setStartedAt(undefined);setRunStatus('');setError('Side agent stopped.');
  }).catch(e=>{if(current())setError(String(e));});
 };
 const retry=()=>{const asked=question(),files=pendingAttachments();void ask(asked,[],[],files,true);};
 const dismiss=()=>{pendingBaselineHistory=[];setError('');setNotSent(false);setStartedAt(undefined);setQuestion('');setAnswer('');setNarration([]);setPendingAttachments([]);queueMicrotask(sendNext);};
 // Reconcile the same turn through preparation, streaming and persistence,
 // bounded to the visible window (`visibleTurnCount`, parity with iOS/Android)
 // so opening `/btw` on a 200-turn campaign never blocks on 200 Markdown mounts.
 const [turns,setTurns]=createStore<Array<SideExchange & {id:string;pending?:boolean;error?:string}>>([]);
 createEffect(()=>{
  const allHistory=history();
  const limit=visibleLimit();
  const start=Math.max(0,allHistory.length-limit);
  const windowed=allHistory.slice(start);
  const uniqueIds=ensureUniqueIds(windowed.map((row,index)=>row.id??`saved:${loadedKey()}:${start+index}`));
  const rows=windowed.map((row,index)=>({...row,id:uniqueIds[index]}));
  if((preparing()||busy()||error())&&!rows.some(row=>row.id===turnId()))rows.push({id:turnId(),at:startedAt(),question:question(),answer:answer(),narration:narration(),attachments:pendingAttachments(),pending:preparing()||busy(),error:error()} as typeof rows[number]);
  setTurns(reconcile(rows,{key:'id'}));
 });
 const coldHydrating=()=>!history().length&&!question()&&!busy()&&!error()&&(loadedKey()!==key()||initialSyncPending());
 const prepareSend=(draft:{text:string}|null)=>{
  if(!draft){setPreparing(false);return;}
  if(busy()||editingQueued())return;
  setTurnId(crypto.randomUUID());setQuestion(draft.text);setAnswer('');setNarration([]);setError('');setPreparing(true);
  markOpen();showSide();revealSentQuestion();
 };
 let inline!:HTMLDivElement;
 // Keep a live stage and elapsed time visible throughout an active turn, anchored to the turn's start timestamp.
 const now=useNow(1000);
 const elapsedMs=()=>{
  if(!busy())return 0;
  const raw=startedAt();
  const ms=raw?Date.parse(raw):NaN;
  return Number.isFinite(ms)?Math.max(0,now()-ms):0;
 };
 const activeSideInteraction=createMemo(
  ()=>{
   if(!busy())return undefined;
   const s=btwSession(p.mission);
   return s?{id:s.id,local:Boolean(s.local)}:undefined;
  },
  undefined,
  {equals:(a,b)=>a?.id===b?.id&&a?.local===b?.local},
 );
 return <>
  <div ref={inline}/>
  <Show when={!side&&!open()&&isActive()&&(history().length||busy()||error())}><button class="btw-reopen" onClick={reveal}>Side questions {busy()?'· Answering…':`· ${history().length}`}</button></Show>
  <Show when={open()&&isActive()}><Portal mount={side ? side.target() : inline}><section class="btw-panel" ref={el=>queueMicrotask(()=>{if(el.isConnected)p.onPanelMount?.();})} aria-label="Side questions">
   <header data-orb-drag-region><div><strong>Side question</strong></div><div class="btw-actions"><Show when={canStartFreshSession()}><button class="icon-btn" aria-label="New side session" title={freshSession()?"Next question starts a new side session":"New side session"} disabled={busy()||!btwSession(p.mission)||freshSession()} onClick={startFreshSession}><Ic.PlusIcon size={15}/></button></Show><button class="icon-btn" aria-label="Close side questions" onClick={()=>{markClosed();hideSide();}}><Ic.CloseIcon size={16}/></button></div></header>
   <div class="btw-thread" ref={pin.ref} onScroll={pin.onScroll}>
    <Show when={hiddenCount()>0}><button type="button" class="btw-load-earlier" onClick={loadEarlierTurns}>Load earlier side questions ({hiddenCount()})</button></Show>
    <TurnTimes id="btw-turn-time-tip"><For each={turns}>{exchange=>{
     const content=()=>remoteLog(exchange.answer);
     return <article data-side-turn={exchange.id}>
     <div class="btw-question"><UserTurn text={exchange.question} pending={exchange.pending&&!exchange.answer} onSend={text=>ask(text,[],[],exchange.attachments??[])}/>
      <Show when={turnTiming(undefined,exchange.at)} keyed>{t=><div class="response-actions"><TurnTime timing={t} sent/></div>}</Show>
     </div>
     <Show when={exchange.pending}><ThoughtSequence items={btwThoughts(p.mission)}/></Show>
     <Show when={exchange.narration?.length}><details class="btw-narration"><summary>{(exchange.narration?.length??0)===1?'1 progress update':`${exchange.narration?.length??0} progress updates`}</summary><For each={exchange.narration}>{note=><MdView compact text={note}/>}</For></details></Show>
     <div class="btw-answer"><Show when={content().text}><MdView compact searchable text={content().text}/></Show>
     <Show when={content().details}><details class="legacy-log"><summary>Original execution log</summary><pre>{content().details}</pre></details></Show>
     <Show when={exchange.pending}><p class="sr-only" role="status">{preparing()?'Sending…':'Side agent is working…'}</p></Show>
     <Show when={exchange.error}><ErrorNotice error={exchange.error??''} title={notSent()?"Question not sent":"Couldn’t complete side question"}><button type="button" class="error-notice-link" onClick={retry} disabled={busy()}>Retry</button><button type="button" class="error-notice-link" onClick={dismiss} disabled={busy()}>Dismiss</button><Show when={exchange.error?.match(/A side agent is already queued or running for this conversation \(([0-9a-f-]{36})\)/)?.[1]}>{id=><button type="button" class="error-notice-link" onClick={()=>{void Promise.resolve(reconnectSession(id())).catch(e=>setError(String(e)));}}>Open existing side agent</button>}</Show></ErrorNotice></Show>
     <Show when={!exchange.pending&&!exchange.error}><button class="btw-transfer" onClick={()=>p.onTransfer(`About this side question: ${exchange.question}\n\n${content().text||exchange.answer}`)}>Use in agent draft ↗</button>
      <Show when={turnTiming(exchange.at,exchange.answeredAt)} keyed>{t=><div class="response-actions"><TurnTime timing={t}/></div>}</Show>
     </Show>
    </div></article>;}}</For></TurnTimes>
    <Show when={queue().length&&!hasQueueFollowUp()}><section class="followup-queue btw-queue" aria-label="Queued side questions" aria-live="polite">
     <header><span class="queue-count">{queue().length} Queued</span></header>
     <ol><For each={queue()}>{row=><li class="queue-row"><div class="queue-line"><span class="queue-text" title={row.question}>{row.question}</span><span class="queue-row-actions"><button type="button" title="Remove" aria-label={`Remove queued side question: ${row.question}`} onClick={()=>setQueue(rows=>rows.filter(other=>other.id!==row.id))}><Ic.TrashIcon size={14}/></button></span></div></li>}</For></ol>
    </section></Show>
    <Show when={!history().length&&!question()&&!busy()&&!error()}>
     <Show when={coldHydrating()} fallback={<p class="dim">Ask a question or give the side agent a task. It shares the main agent’s workspace.</p>}>
      <SideQuestionSkeleton/>
     </Show>
    </Show>
    <Show when={busy()}><p class="dim btw-progress" role="status">{
      // Queue states ("Waiting to start…") are stale once the side agent has acted.
      btwActivities(p.mission).some(a => a.kind !== "status" && a.id !== "antigravity:status") || answer() || narration().length ? "Working…" : runStatus() || "Thinking…"
    }<Show when={elapsedMs() >= 3000}> · {formatElapsed(elapsedMs())}</Show></p></Show>
    <AgentActivity items={btwActivities(p.mission)} running={busy()} completed={!busy() && !error()}/>
    <Show when={activeSideInteraction()} keyed>{session=><Suspense><NativeInteraction mission={session.id} active={busy()} remote={!session.local} items={btwItems(p.mission)}/></Suspense>}</Show>
   </div>
   <div class="btw-composer-dock" ref={floatingDock}>
    <Show when={storageError()}><p class="dim" role="status">Local storage is unavailable. This side conversation may be lost on refresh.</p></Show>
    <Show keyed when={!postingTransfer()&&pendingTransfer()}>{row=>
     <div class="resend-status" role="status">{row.awaitingRemoval?"Queue removal unconfirmed":"Side send unconfirmed"} · {messagePresentation(row.text).text.slice(0,100)}
      <Show when={!row.awaitingRemoval} fallback={<button type="button" onClick={()=>void copyText(messagePresentation(row.text).text)}>Copy question</button>}>
       <button type="button" onClick={()=>void sendSideImmediate([{id:row.id,content:row.staged}],undefined,true).catch(e=>setQueueToast(String(e)))}>Retry</button>
      </Show>
      <button type="button" onClick={()=>void discardTransfer(row).catch(e=>setQueueToast(String(e)))}>Discard copy</button>
     </div>}
    </Show>
    <Show when={hasQueueFollowUp()&&(sideSessionId()||pendingQueued().length)}>
     <Show when={!sideSessionLocal()} fallback={
      <QueuedMessages
       mission={sideSessionId()}
       editing={editingQueued()} editDisabled={queuedEdit.sendBusy()}
       pending={!editingQueued()?pendingQueued().map(item=>({id:item.id,text:item.content})):undefined}
       onCancel={id=>dropBtwQueuedCursor(p.mission,id)}
       onCancelPending={id=>{dropBtwQueuedCursor(p.mission,id);setPendingQueued(rows=>rows.filter(r=>r.id!==id));}}
       onEdit={row=>void queuedEdit.start(row)}
      />
     }>
      <RemoteQueue
       mission={sideSessionId()}
       ref={handle=>remoteQueue=handle}
       editing={editingQueued()} editDisabled={queuedEdit.sendBusy()}
       onEdit={row=>void queuedEdit.start(row)}
       prepareImmediate={prepareSideImmediate}
       transferScope={sideScope()}
       onSendImmediate={sendSideImmediate}
       pending={!editingQueued()?pendingQueued():undefined}
        confirmed={confirmedQueued()}
        liveEdit={sideLiveEdits()}
       delivered={deliveredQueuedIds()}
       onRetract={id=>{if(handoffId()===id)setHandoffId(undefined);}}
       onSendNowAccepted={(id,live)=>{if(live&&handoffId()===id)setHandoffId(undefined);}}
       onEdited={(id,content)=>setConfirmedQueued(rows=>rows.map(r=>r.id===id?{...r,content}:r))}
       onPoll={setClaimedSources}
       onRows={setRemoteQueuedIds}
       onRemove={id=>dropBtwQueuedCursor(p.mission,id)}
       onCancel={id=>{
        setConfirmedQueued(rows=>rows.filter(r=>r.id!==id));
        setPendingQueued(rows=>rows.filter(r=>r.id!==id));
       }}
      />
     </Show>
    </Show>
    <Composer
     active={isActive()&&open()}
     allowConcurrentSend
     sideQuestion
     revision={draftRevision()}
     onPending={prepareSend}
     picker={false}
     placeholder={busy()?"Queue a side question…":freshSession()?"Ask in a new side session…":"Ask a side question…"}
     busy={busy()}
     scope={key()}
     uploadTarget="side"
     onSendBusy={queuedEdit.setSendBusy} editingQueued={queuedEdit.composerEdit()}
     onEmptySubmit={sendQueueFromSideComposer}
     onEditFirstQueued={editFirstSideQueued}
     onDraft={(val,_hasAttach,images)=>{setDraft(val);queuedEdit.trackDraft(val,images);}}
     onSend={async(text,images,files)=>{
      const id=editingQueued();
      if(!id)return ask(text,images,files);
      usageTelemetry.action('message_edit','queue');
       if(queuedEdit.editingRemote()&&remoteQueue){
        const queueRef=remoteQueue;
        if(files?.length){
         const saved=await queueRef.replaceEdited(
          id,
          ()=>submitQueuedFollowUp(text,images,files??[],undefined),
          async after=>{
           for(const r of after){
            const target=sideSessionId()||btwSession(p.mission)?.id;
            if(target)await sendMissionMessage(target,r.content,undefined,crypto.randomUUID());
           }
          },
         );
         if(saved)queuedEdit.finish(false);
         return saved;
        }
        const version=connectionVersion(), parent=p.mission, target=sideSessionId();
        let stagedText=text;
        if(images.length){
         try{
          const paths=await stageRemoteImages(images,undefined,btwSession(p.mission)?.placement);
          if(disposed||p.mission!==parent||sideSessionId()!==target||version!==connectionVersion())return false;
          stagedText=imagePrompt(text,paths,images);
         }catch(e){
          if(!disposed&&p.mission===parent&&sideSessionId()===target&&version===connectionVersion()){
           setQueueToast(e instanceof Error?e.message:String(e));
          }
          return false;
         }
        }
        const revertFinish=queuedEdit.finish(false);
        const result=await queueRef.editInPlace(id,stagedText);
        if(disposed||p.mission!==parent||sideSessionId()!==target||version!==connectionVersion())return false;
        if(result==='failed'){
         revertFinish(text,images);
         return false;
        }
        if(result!=='unsupported')return true;
        revertFinish(text,images);
        const saved=await queueRef.replaceEdited(
         id,
         ()=>submitQueuedFollowUp(text,images,files??[],undefined),
         async after=>{
          for(const r of after){
           const target=sideSessionId()||btwSession(p.mission)?.id;
           if(target)await sendMissionMessage(target,r.content,undefined,crypto.randomUUID());
          }
         },
        );
        if(saved)queuedEdit.finish(false);
        return saved;
       }
      const existingUploaded=images.filter(img=>img.uploadedPath);
      const localText=existingUploaded.length?imagePrompt(text,existingUploaded.map(img=>img.uploadedPath!),existingUploaded):text;
      return queuedEdit.saveLocal(edit=>submitQueuedFollowUp(localText,images,files??[],undefined,id as ReturnType<typeof crypto.randomUUID>,edit));
     }}
     onStop={cancel}
    />
    <ErrorToast error={queueToast()} title="Couldn’t queue side question" onDismiss={()=>setQueueToast('')} />
    <div class="btw-footer"><span class="btw-footer-tag">/btw</span><span class="under-sep" aria-hidden="true">·</span><span class="btw-footer-model" title="Independent agent sharing the main workspace">{model()||`${btwConfig().harness} · ${btwConfig().model}`}</span></div>
   </div>
  </section></Portal></Show>
 </>;
}
