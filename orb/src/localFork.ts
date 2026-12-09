import { connectionVersion, forkMission, getMission, type Mission } from "./api";
import { machineIdentity, nativeInvoke } from "./clientRuns";
import { isHarness } from "./harnesses";
import { insertForkBinding, localAgentForLaunch, localBinding, refreshLocalBindings } from "./localAgents";
import { log } from "./log";
import { clientPlacementDevice, isClientPlacement } from "./missionTree";

const missionId = /^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i;
const detail = { coreOnly: true, fresh: true, includeHistory: false };

function tag(mission: Mission, prefix: string) {
  const matches = mission.tags?.filter(t => t.startsWith(prefix));
  return matches?.length === 1 ? matches[0].slice(prefix.length) : undefined;
}

function sharedParent(child: Mission) {
  const id = child.parent_mission_id;
  return id && missionId.test(id) && child.id !== id && tag(child, "fork-of:") === id &&
    tag(child, "forked-from:") === id ? id : undefined;
}

function ownedHere(mission: Mission, device: string) {
  return mission.viewer_role === "owner" && !!mission.owner_username && !!device &&
    clientPlacementDevice(mission)?.id === device && tag(mission, "client-device:") === device;
}

/** Reconnect only from a device-owned binding. Core metadata never supplies executable or path. */
export async function reconnectLocalFork(hint: Mission) {
  if (!nativeInvoke() || !isClientPlacement(hint) || !sharedParent(hint) || localBinding(hint.id)) return;
  const version = connectionVersion();
  const device = await machineIdentity();
  if (clientPlacementDevice(hint)?.id !== device) return;
  const child = await getMission(hint.id, detail);
  await reconnectVerified(child, device, version);
}

async function reconnectVerified(child: Mission, device: string, version: number) {
  const parentId = sharedParent(child);
  if (version !== connectionVersion() || !parentId || !ownedHere(child, device) || !isHarness(child.backend)) return;
  const parent = await getMission(parentId, detail);
  if (parent.id !== parentId || !ownedHere(parent, device) || parent.owner_username !== child.owner_username ||
      parent.project !== child.project || parent.working_directory !== child.working_directory ||
      tag(child, "fork-workspace:") !== (tag(parent, "fork-workspace:") || parent.id)) return;
  await refreshLocalBindings();
  const source = localBinding(parent.id);
  if (!source?.cwd || !source.bin || source.harness !== parent.backend || localBinding(child.id)) return;
  let bin = source.bin;
  if (source.harness !== child.backend) {
    const cli = await localAgentForLaunch(child.backend);
    if (!cli?.installed || !cli.path) throw new Error(`${child.backend} is not installed on this computer.`);
    bin = cli.path;
  }
  if (version !== connectionVersion() || localBinding(parent.id) !== source) return;
  await insertForkBinding(child.id, {
    harness: child.backend, bin, cwd: source.cwd, model: child.model_override || undefined,
    effort: child.model_effort || undefined, permissionMode: source.permissionMode,
    planMode: source.planMode, worktreeMode: source.worktreeMode, accountSource: source.accountSource,
  });
}

/** All desktop conversation fork entry points attach the destination to its local workspace. */
export async function forkWithLocalBinding(source: Mission, body: Parameters<typeof forkMission>[1]) {
  const version = connectionVersion();
  const child = await forkMission(source.id, body);
  if (isClientPlacement(source) && nativeInvoke() && version === connectionVersion()) {
    // Core's creation response can be a summary without ownership or placement fields.
    try {
      const [dest, device] = await Promise.all([getMission(child.id, detail), machineIdentity()]);
      if (sharedParent(dest) === source.id) await reconnectVerified(dest, device, version);
    } catch {
      // Creation has committed. Open the child; its view retries reconnect without creating another fork.
      log.warn("mission.fork", "Local workspace reconnect deferred until the fork opens.");
    }
  }
  return child;
}
