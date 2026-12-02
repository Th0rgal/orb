// Version-skew notice (docs/specs/version-skew.md): is this app's build far
// behind the Core it talks to? Same rule and names as iOS and Android
// (`OrbBuildSkew`), checked against shared/orb-spec/fixtures/version-skew.json.

/** Commit stamp of a build. null means unknown; unknown never shows a notice. Core's stamp may
 * also say how far behind this app's build is (`client_commits_behind`, from its history),
 * which counts when the app does not know its own commit count. */
export type BuildStamp = { sha: string | null; time: number | null; commits: number | null; clientCommitsBehind?: number | null };
export type BuildSkew = { reason: "commits" | "age"; commitsBehind: number | null; hoursBehind: number | null };

export const SKEW_COMMITS = 5;
export const SKEW_AGE_SECONDS = 24 * 60 * 60;

const SHA = /^[0-9a-f]{7,40}$/i;

/** null when the builds match, the app is newer, or too little is known to tell. */
export function buildSkew(client: BuildStamp, core: BuildStamp): BuildSkew | null {
  const a = client.sha?.trim().toLowerCase() ?? "", b = core.sha?.trim().toLowerCase() ?? "";
  if (!SHA.test(a) || !SHA.test(b) || a.startsWith(b) || b.startsWith(a)) return null;
  const commitsBehind = client.commits != null && core.commits != null ? core.commits - client.commits
    : core.clientCommitsBehind ?? null;
  const ageSeconds = client.time != null && core.time != null ? core.time - client.time : null;
  const hoursBehind = ageSeconds != null && ageSeconds >= 0 ? Math.floor(ageSeconds / 3600) : null;
  if (commitsBehind != null && commitsBehind >= SKEW_COMMITS) return { reason: "commits", commitsBehind, hoursBehind };
  if (ageSeconds != null && ageSeconds >= SKEW_AGE_SECONDS) return { reason: "age", commitsBehind, hoursBehind };
  return null;
}

export function buildSkewMessage(skew: BuildSkew): string {
  const days = Math.max(1, Math.floor((skew.hoursBehind ?? 24) / 24));
  const behind = skew.reason === "commits"
    ? `${skew.commitsBehind} commits behind`
    : `about ${days} ${days === 1 ? "day" : "days"} older than`;
  return `This app is ${behind} Orb on the server. Update it to get the latest fixes.`;
}

/** A positive integer from a build-time define or a health field; anything else is unknown. */
export function stampNumber(value: unknown): number | null {
  const n = typeof value === "number" ? value : typeof value === "string" && value.trim() ? Number(value) : NaN;
  return Number.isSafeInteger(n) && n > 0 ? n : null;
}
