import {
  api, ApiError, connectionVersion, getMission, noteMissionMutated, transferFence,
  transferRouteError, withIdempotencyKey, type CodexServiceTier, type Mission, type TransferFence,
} from "./api";
import { isArchived } from "./missionStatus";

/** Dedicated routes ensure a rolled-back Core cannot silently ignore the fence. */
export async function cancelTransferSource(source: Mission): Promise<TransferFence | null> {
  const expected = transferFence(source);
  const cloud = source.backend?.startsWith("cloud_");
  const path = cloud ? "cloud/transfer-stop" : "transfer-stop";
  noteMissionMutated(source.id);
  const receipt = await api<{
    ok?: boolean; mission_id?: string; state_revision?: number; run_generation?: number; cancel_requested?: boolean;
  }>(`/api/control/missions/${encodeURIComponent(source.id)}/${path}`, withIdempotencyKey({
    manualTransferRetry: true, method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(expected),
  })).catch(transferRouteError);
  if (cloud && receipt?.cancel_requested === true) return null;
  if (cloud || receipt?.ok !== true || receipt.mission_id !== source.id ||
      receipt.run_generation !== expected.expected_run_generation + 1 ||
      !(receipt.state_revision != null && receipt.state_revision > expected.expected_state_revision)) {
    throw new Error("Core did not confirm stopping the original conversation.");
  }
  return transferFence(receipt);
}

/** Detail GET has a direct parent. The creation summary only carries forked_from. */
export function isForkOf(child: Mission, sourceId: string) {
  return child.parent_mission_id === sourceId && Array.isArray(child.tags) && child.tags.includes(`fork-of:${sourceId}`);
}

export class ForkConflict extends Error {}

/** A confirmed or duplicate ID must never fall back to another creation attempt. */
export async function readExistingFork(id: string, sourceId: string, request: Parameters<typeof forkMission>[1]) {
  const child = await getMission(id, { fresh: true, coreOnly: true, includeHistory: false }).catch(error => {
    if (error instanceof ApiError && error.status === 404) throw new ForkConflict("The destination no longer exists.");
    throw new Error("Could not verify the existing fork. Retry this transfer.");
  });
  const model = request.model_override.trim();
  const effort = request.model_effort.trim().toLowerCase();
  const matches = child.id === request.id && isForkOf(child, sourceId) &&
    child.backend === request.backend && (!model || child.model_override === model) &&
    (!effort || child.model_effort === effort) && !isArchived(child.status) &&
    (child.superseded_by_mission_id ?? "") === "";
  if (!matches) throw new ForkConflict("Existing mission does not match the requested fork.");
  return child;
}

/** A conversation fork preserves the source workspace (or hands off a cloud conversation into a fresh workspace) and never switches the source harness. */
export async function forkMission(id: string, body: { id?: string; archive_after_fork?: TransferFence; backend: string; model_override: string; model_effort: string; service_tier?: CodexServiceTier; idempotency_key: string; /** Edit-and-resend: keep the history before this message and continue with `replacement`. */ replace_message_id?: string; replacement?: string; remote_node_id?: string | null; workspace_id?: string | null; working_directory?: string | null }): Promise<Mission> {
  if (body.id !== undefined && (!body.id.trim() || body.id === id || body.id !== body.idempotency_key)) {
    throw new Error("Invalid destination identity.");
  }
  const version = connectionVersion();
  try {
    const created = await api<Mission>(`/api/control/missions/${encodeURIComponent(id)}/fork`, {
      manualTransferRetry: body.id ? true : undefined, method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
    });
    if (body.id && (created?.id !== body.id || created.backend !== body.backend ||
        !created.tags?.includes(`fork-of:${id}`))) throw new Error("Core returned a different fork.");
    return created;
  } catch (e) {
    // Core creates by explicit id. Its 409 is not a receipt: verify the
    // authorized child before resuming a request whose response was lost.
    if (body.id && e instanceof ApiError && e.status === 409 && version === connectionVersion()) {
      let code: unknown;
      try { code = JSON.parse(e.detail)?.error; } catch { /* preserve the refusal */ }
      if (code === "mission_already_exists") {
        const child = await readExistingFork(body.id, id, body);
        if (version !== connectionVersion()) throw new Error("Connection changed.");
        return child;
      }
    }
    if (e instanceof ApiError && [404, 405].includes(e.status)) throw new Error("This backend needs the conversation-fork update. The original mission has not been changed.");
    throw e;
  }
}
