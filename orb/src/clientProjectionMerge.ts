/**
 * Pure client-projection & merge functions mirroring the proved Category C6
 * contracts in `lean/OrbClient/OrbClient/Spec.lean` and cross-checked against
 * `shared/orb-spec/client_projection_merge_fixtures.json`.
 */

export interface MergedTitle {
  title: string;
  updatedAt: number | null;
}

export type TranscriptBlockKind = "thinking" | "tool" | "text";

export interface TranscriptBlock {
  id: string;
  kind: TranscriptBlockKind;
  isOpen: boolean;
}

export type AuthErrorSource = "coreSession" | "upstreamProvider";

const TERMINAL_OR_STOPPED_STATUSES: ReadonlySet<string> = new Set([
  "stopped",
  "interrupted",
  "cancelled",
  "canceled",
  "failed",
  "not_feasible",
  "error",
  "errored",
  "timed_out",
  "completed",
  "succeeded",
  "acknowledged",
  "archived",
]);

/**
 * Parse an ISO timestamp string into a non-negative finite epoch millisecond
 * stamp, or `null` when missing/invalid.
 */
export function parseMetadataUpdatedAt(iso: string | null | undefined): number | null {
  if (!iso) return null;
  const parsed = Date.parse(iso);
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : null;
}

/**
 * Mirrors `OrbClient.Spec.mergeConfirmedTitle`:
 * Never overwrites a stamped/confirmed title (`curUpdatedAt !== null`) with an
 * unstamped (`incomingUpdatedAt === null`) or strictly older
 * (`incomingUpdatedAt < curUpdatedAt`) response.
 */
export function mergeConfirmedTitle(
  curTitle: string,
  curUpdatedAt: number | null,
  incomingTitle: string,
  incomingUpdatedAt: number | null,
): MergedTitle {
  if (curUpdatedAt !== null) {
    if (incomingUpdatedAt === null || incomingUpdatedAt < curUpdatedAt) {
      return { title: curTitle, updatedAt: curUpdatedAt };
    }
    return { title: incomingTitle, updatedAt: incomingUpdatedAt };
  }
  return { title: incomingTitle, updatedAt: incomingUpdatedAt };
}

/**
 * Mirrors `OrbClient.Spec.filterQueuedAgainstTranscript`:
 * Returns queued follow-up IDs strictly disjoint from active transcript IDs,
 * preserving relative order.
 */
export function filterQueuedAgainstTranscript(
  queuedIds: readonly string[],
  transcriptIds: readonly string[],
): string[] {
  const active = new Set(transcriptIds);
  return queuedIds.filter((id) => !active.has(id));
}

/**
 * Mirrors `OrbClient.Spec.isTerminalOrStoppedStatus` over lowercase Core status strings.
 */
export function isTerminalOrStoppedStatus(missionStatus: string): boolean {
  return TERMINAL_OR_STOPPED_STATUSES.has(missionStatus);
}

/**
 * Mirrors `OrbClient.Spec.settleBlocksForStatus`:
 * On any terminal/stopped/interrupted/failed/completed status, every block is
 * settled with `isOpen = false`; on live/non-terminal statuses blocks are preserved.
 */
export function settleBlocksForStatus(
  missionStatus: string,
  blocks: readonly TranscriptBlock[],
): TranscriptBlock[] {
  if (!isTerminalOrStoppedStatus(missionStatus)) {
    return blocks.map((b) => ({ ...b }));
  }
  return blocks.map((b) => (b.isOpen ? { ...b, isOpen: false } : { ...b }));
}

/**
 * Mirrors `OrbClient.Spec.shouldDisconnectOn401`:
 * Returns `true` ONLY when the 401 came from Core session verification
 * (`source === "coreSession"`) AND Core confirmed the session expired.
 */
export function shouldDisconnectOn401(
  source: AuthErrorSource,
  coreSessionConfirmedExpired: boolean,
): boolean {
  return source === "coreSession" && coreSessionConfirmedExpired;
}
