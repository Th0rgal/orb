import { swallow } from "./log";
import { api, connectionVersion, isClientPlacement, type Mission } from './api';
import { machineIdentity, nativeInvoke } from './clientRuns';
import { localBinding, localDirectory, recordLocalFailure, refreshLocalAgents, rememberBinding, restoreLocalBindings } from './localAgents';
import { captureWakeupFences, enqueueLocalMessage } from './localMessageQueue';

type Delivery = {id:ReturnType<typeof crypto.randomUUID>;target_mission_id?:string;content:string;scheduled?:boolean};
let unsupportedClientRunVersion: number | null = null;
/** One inbox poll per computer, independent of the number of sessions.
 * Acknowledge only after saving locally; receipt tombstones prevent replays. */
export function startClientDelegations(missions: () => Mission[]) {
  const invoke = nativeInvoke();
  if (!invoke) return () => {};
  let stopped = false, busy = false;
  const version = connectionVersion();
  const missingAnchors = new Set<string>();
  const valid = () => !stopped && version === connectionVersion();
  const tick = async () => {
    if (!valid() || busy) return;
    if (unsupportedClientRunVersion !== null && unsupportedClientRunVersion === version) return;
    busy = true;
    try {
      if (typeof invoke === 'function') {
        try {
          const synced = await invoke('local_inbox_sync', {}) as { changed?: boolean; skipped?: string } | null;
          if (!synced?.skipped || synced.skipped !== 'not_connected') {
            if (valid() && synced?.changed) window.dispatchEvent(new Event('orb:refresh'));
            return;
          }
        } catch (error) {
          if (!/unknown desktop command|not supported|not allowed/i.test(String(error))) throw error;
        }
      }
      const [clientId] = await Promise.all([machineIdentity(), restoreLocalBindings()]);
      const anchor = missions().find(mission => isClientPlacement(mission) &&
        !mission.local_sync_pending && !mission.local_sync_local_only && !missingAnchors.has(mission.id) &&
        (mission.tags?.includes(`client-device:${clientId}`) || mission.tags?.includes(`worker-client:${clientId}`) || !!localBinding(mission.id)));
      if (!anchor || !valid()) return;
      const post = <T>(id:string,body:object) => api<T>(`/api/control/missions/${id}/client-run`, {
        method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({client_id:clientId,...body}),
      });
      const fences = await captureWakeupFences();
      if (!valid()) return;
      let inbox: {messages:Delivery[]};
      try {
        inbox = await post<{messages:Delivery[]}>(anchor.id,{op:'inbox_all'});
      } catch (error) {
        const status = (error as {status?: number} | undefined)?.status;
        if (status === 405 || status === 501) { unsupportedClientRunVersion = version; return; }
        if (status === 404 || /\b404\b|Mission .*not found|Mission not found/i.test(String(error))) {
          missingAnchors.add(anchor.id);
          return;
        }
        throw error;
      }
      for (const message of inbox.messages ?? []) {
        if (!valid()) return;
        const id = message.target_mission_id ?? anchor.id;
        try {
          const mission = missions().find(m => m.id === id) ?? await api<Mission>(`/api/control/missions/${encodeURIComponent(id)}?include_history=false`);
          if (!valid()) return;
          let binding = localBinding(id);
          if (!binding) {
            if (!mission.working_directory || !mission.backend) throw new Error('Worker needs a working directory and harness before it can start.');
            const [rows, cwd] = await Promise.all([
              refreshLocalAgents(),
              localDirectory(mission.working_directory),
            ]);
            const harness = rows.find(row => row.id === mission.backend && row.installed && row.path);
            if (!valid()) return;
            if (!harness?.path) throw new Error(`Install ${mission.backend} on this computer to start this worker.`);
            binding = {cwd,harness:mission.backend,bin:harness.path,model:mission.model_override??undefined};
            await rememberBinding(id,binding);
            if (!valid()) return;
          }
          await enqueueLocalMessage({id,...binding,prompt:message.content},message.content,{id:message.id,delegated:true,waiting:false,scheduled:message.scheduled,wakeupFence:fences[id]});
          if (!valid()) return;
          await post(id,{op:'received',message_id:message.id});
        } catch (error) { if (valid()) recordLocalFailure(id,error); }
      }
    } finally { busy = false; }
  };
  let unfocusedSkips = 0;
  const run = () => { unfocusedSkips = 0; void tick().catch(swallow("clientDelegations.tick")); };
  const onTimer = () => {
    if (document.documentElement?.dataset?.windowFocused === 'false' && ++unfocusedSkips % 3 !== 0) return;
    run();
  };
  run();
  const timer = setInterval(onTimer, 10000);
  window.addEventListener('orb:refresh', run);
  window.addEventListener('focus', run);
  return () => { stopped=true;clearInterval(timer);window.removeEventListener('orb:refresh',run);window.removeEventListener('focus',run); };
}
