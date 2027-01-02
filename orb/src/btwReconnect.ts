import {getMission,isClientPlacement} from './api';
import {getMissionEvents,type StoredEvent} from './stream';
import {BTW_DEFAULT_HARNESS,BTW_ROUTED_MODEL} from './sideQuestionStorage';
import {ACTIVE,BTW_EVENT_TYPES,btwSession,extractBtwUserQuestion,isSyntheticRemoteAssistantNote,isTurnUserEvent,save,type BtwSession} from './btwAgent';

export async function reconnectBtwSession(parent:string,sideId:string):Promise<BtwSession>{
 const existing=btwSession(parent);
 const [mission, events]=await Promise.all([
  getMission(sideId,{coreOnly:true,includeHistory:false}),
  getMissionEvents(sideId,{view:'history',types:BTW_EVENT_TYPES}).catch(()=>[] as StoredEvent[]),
 ]);
 const ordered=[...events].sort((a,b)=>a.sequence-b.sequence);
 let question=existing?.id===mission.id?existing.question:'';
 let startedAt=existing?.id===mission.id?existing.startedAt:undefined;
 let sawPriorReply=false;
 for(const ev of ordered){
  if(isTurnUserEvent(ev)){
   question=extractBtwUserQuestion(ev.content)||question;
   if(ev.timestamp)startedAt=ev.timestamp;
  }else if(ev.event_type==='assistant_message'&&!isSyntheticRemoteAssistantNote(ev.content)&&ev.content.trim()){
   sawPriorReply=true;
  }
 }
 const isActive=ACTIVE.includes(mission.status);
 if(!startedAt&&isActive&&!sawPriorReply&&mission.created_at)startedAt=mission.created_at;
 const local=isClientPlacement(mission);
 const session:BtwSession={
  id:mission.id,
  question:question||'Side question',
  harness:mission.backend||existing?.harness||BTW_DEFAULT_HARNESS,
  model:mission.model_override||existing?.model||BTW_ROUTED_MODEL,
  local,
  active:isActive,
  baseline:0,
  ...(isActive&&startedAt?{startedAt}:{}),
  placement:existing?.placement,
  contextVersion:existing?.contextVersion,
  conversationCursor:existing?.conversationCursor,
 };
 save(parent,session);
 return session;
}
