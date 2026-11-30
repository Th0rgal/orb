// What client state may reach a persistent cache (docs/specs/client-persistence.md).
// Shared rule with iOS (`OrbPersistable`) and Android (`OrbPersistable`), checked
// against shared/orb-spec/fixtures/persistable-missions.json on every platform.

/** Id prefix of a launch placeholder row: it exists only while this tab waits for its create. */
export const OPTIMISTIC_MISSION_PREFIX = "pending:";

export function isOptimisticMissionId(id: string | null | undefined): boolean {
  return Boolean(id && id.startsWith(OPTIMISTIC_MISSION_PREFIX));
}

/**
 * A row the client made up, which Core never listed: a launch placeholder
 * (`pending:` id) or a stand-in parent (`orb_placeholder: true`). Restored
 * after a restart it would sit in the list with nothing able to remove it
 * (PR #2354). Only these explicit markers count, so the rule is safe on any
 * list a cache writes; anything else (including non-objects) is kept.
 */
export function isEphemeralMissionRow(row: unknown): boolean {
  if (!row || typeof row !== "object" || Array.isArray(row)) return false;
  const { id, orb_placeholder } = row as { id?: unknown; orb_placeholder?: unknown };
  return (typeof id === "string" && isOptimisticMissionId(id)) || orb_placeholder === true;
}

/** The rows a persistent cache may hold. Returns the same array when nothing is dropped. */
export function persistableMissionRows<T>(rows: readonly T[]): T[] {
  return rows.some(isEphemeralMissionRow) ? rows.filter((row) => !isEphemeralMissionRow(row)) : (rows as T[]);
}
