import { createSignal } from "solid-js";
import { machineIdentity, nativeInvoke } from "./clientRuns";
import { localBinding } from "./localAgents";
import { clientMachineLabel, isOnThisDevice } from "./missionTree";

/** This computer's machine id (`local_machine_identity`), loaded once. Null
 * until it is known, and in the browser, where no mission runs here. */
const [deviceId, setDeviceId] = createSignal<string | null>(null);
let requested = false;
export function thisDeviceId(): string | null {
  if (!requested && nativeInvoke()) {
    requested = true;
    machineIdentity().then(setDeviceId, () => { /* Unknown: only local bindings count as this computer. */ });
  }
  return deviceId();
}

type ClientMission = Parameters<typeof clientMachineLabel>[0] & { id?: string };
const bound = (mission: ClientMission | null | undefined) => !!(mission?.id && localBinding(mission.id));

/** Whether a mission runs on this computer (docs/client-placement-device.md). */
export function runsOnThisDevice(mission: ClientMission | null | undefined): boolean {
  return isOnThisDevice(mission, thisDeviceId(), bound(mission));
}

/** "This computer", the other device's label, or null for a mission on a server. */
export function missionClientLabel(mission: ClientMission | null | undefined): string | null {
  return clientMachineLabel(mission, thisDeviceId(), bound(mission));
}
