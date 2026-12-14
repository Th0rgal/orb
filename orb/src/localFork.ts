import { forkMission } from "./forkApi";
import { connectionVersion, getMission, type Mission } from "./api";
import { machineIdentity, nativeInvoke } from "./clientRuns";
import { isHarness } from "./harnesses";
import { supportsCoreAccounts } from "./localAccounts";
import { insertForkBinding, localAgentForLaunch, localBinding, refreshLocalBindings } from "./localAgents";
import { missionClientLabel } from "./thisDevice";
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
  if (!nativeInvoke() || !isClientPlacement(hint) || localBinding(hint.id)) return;
  const version = connectionVersion();
  const device = await machineIdentity();
  const hintedDevice = clientPlacementDevice(hint)?.id;
  if (hintedDevice && hintedDevice !== device) return;
  const child = await getMission(hint.id, detail);
  await reconnectVerified(child, device, version);
}

async function reconnectVerified(child: Mission, device: string, version: number) {
  const parentId = sharedParent(child);
  if (version !== connectionVersion() || !parentId || !ownedHere(child, device) || !isHarness(child.backend)) return;
  const parent = await getMission(parentId, detail);
  const workspaceTags = parent.tags?.filter(t => t.startsWith("fork-workspace:")) ?? [];
  const workspaceOwner = workspaceTags.length ? tag(parent, "fork-workspace:") : parent.id;
  if (!workspaceOwner || parent.id !== parentId || !ownedHere(parent, device) || parent.owner_username !== child.owner_username ||
      parent.project !== child.project || parent.working_directory !== child.working_directory ||
      tag(child, "fork-workspace:") !== workspaceOwner) return;
  await refreshLocalBindings();
  let source = localBinding(parent.id);
  if (!source?.cwd || !source.bin || source.harness !== parent.backend || localBinding(child.id)) return;
  const sameHarness = source.harness === child.backend;
  let bin = source.bin;
  if (!sameHarness) {
    const cli = await localAgentForLaunch(child.backend);
    if (!cli?.installed || !cli.path) throw new Error(`${child.backend} is not installed on this computer.`);
    bin = cli.path;
  }
  const latest = localBinding(parent.id);
  if (version !== connectionVersion() || localBinding(child.id) || !latest ||
      latest.harness !== source.harness || latest.cwd !== source.cwd || latest.bin !== source.bin) return;
  source = latest;
  await insertForkBinding(child.id, {
    harness: child.backend, bin, cwd: source.cwd, model: child.model_override || undefined,
    effort: child.model_effort || undefined, worktreeMode: source.worktreeMode,
    ...(sameHarness && child.backend === "claudecode" && { permissionMode: source.permissionMode }),
    ...(sameHarness && { planMode: source.planMode }),
    ...(sameHarness && supportsCoreAccounts(child.backend) && { accountSource: source.accountSource }),
  });
}

/** Validate a harness change before stopping the source or committing a resumed transfer. */
export async function checkLocalForkHarness(source: Mission, backend: string) {
  if (!isClientPlacement(source) || source.backend === backend || !nativeInvoke()) return;
  if (!localBinding(source.id) && clientPlacementDevice(source)?.id !== await machineIdentity()) return;
  const cli = await localAgentForLaunch(backend);
  if (!cli?.installed || !cli.path) throw new Error(`${backend} is not installed on this computer.`);
}

/** All desktop conversation fork entry points attach the destination to its local workspace. */
export async function forkWithLocalBinding(source: Mission, body: Parameters<typeof forkMission>[1], check?: () => void) {
  const version = connectionVersion();
  if (!body.remote_node_id) await checkLocalForkHarness(source, body.backend);
  if (version !== connectionVersion()) throw new Error("Connection changed before creating the fork.");
  check?.();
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


/** Fork at the edited transcript message, preserving the selected harness settings. */
export function forkEditedMessage(source: Mission, messageId: string, text: string) {
  if (!source.backend) throw new Error("Conversation backend unavailable.");
  return forkWithLocalBinding(source, {
    backend: source.backend, model_override: source.model_override ?? "", model_effort: source.model_effort ?? "",
    service_tier: source.backend === "codex" ? source.service_tier : undefined,
    idempotency_key: `edit:${source.id}:${messageId}:${crypto.randomUUID()}`,
    replace_message_id: messageId, replacement: text,
  });
}

/** Resolve binding errors before the composer commits its draft to a local run. */
export async function localBindingError(mission: Mission): Promise<string | null> {
  try {
    await refreshLocalBindings();
    if (!localBinding(mission.id)) await reconnectLocalFork(mission);
  } catch (error) {
    if (!localBinding(mission.id)) {
      return `Couldn’t restore this computer’s session: ${error instanceof Error ? error.message : String(error)}. Your draft is kept.`;
    }
  }
  if (localBinding(mission.id)) return null;
  const device = missionClientLabel(mission);
  return device === "This computer" ? "This computer’s workspace binding is missing. Your draft is kept." :
    `This session runs on ${device || "the device that started it"}. Open Orb there to continue. Your draft is kept.`;
}
