import { jsonSignal } from "./storage";

/** Whose provider accounts a mission on this computer uses: Orb Core's (through Core's model
 * router, see docs/CREDENTIAL_OWNERSHIP.md) or this computer's own CLI login. */
export type LocalAccountSource = "core" | "local";

/** Harnesses `orb-locald` can run on Core's accounts. Claude Code, Codex and OpenCode use
 * Core's model router; Antigravity runs on a per-turn grant for an account Core chooses
 * (docs/ANTIGRAVITY.md, "Local missions on Core accounts"). */
export const CORE_ACCOUNT_HARNESSES = ["claudecode", "codex", "opencode", "antigravity"] as const;

/** Antigravity's relay ties itself to `agy` with a Linux-only signal, so on macOS it keeps the
 * local sign-in for now. */
export const ANTIGRAVITY_LINUX_ONLY =
  "Antigravity on Core accounts runs only on Linux for now, so here it uses this computer's Google sign-in.";

const onMac = (): boolean => {
  const nav = typeof navigator === "undefined" ? undefined
    : navigator as Navigator & { userAgentData?: { platform?: string } };
  return /mac/i.test(nav?.userAgentData?.platform ?? nav?.platform ?? "");
};

const validChoices = (value: unknown) =>
  !!value && typeof value === "object" && !Array.isArray(value) &&
  Object.values(value as Record<string, unknown>).every(v => v === "core" || v === "local");

/** Choice per harness for new missions on this computer; persisted per user. Defaults to the
 * local login, which is how local missions have always run. */
const [choices, setChoices] = jsonSignal<Record<string, LocalAccountSource>>("orb.localAccountSource", {}, validChoices);

export const supportsCoreAccounts = (harness?: string | null): boolean =>
  !!harness && (CORE_ACCOUNT_HARNESSES as readonly string[]).includes(harness) &&
  !(harness === "antigravity" && onMac());

export const localAccountSource = (harness?: string | null): LocalAccountSource =>
  supportsCoreAccounts(harness) && choices()[harness!] === "core" ? "core" : "local";

export function setLocalAccountSource(harness: string, source: LocalAccountSource): void {
  if (source === "core" && !supportsCoreAccounts(harness)) return;
  setChoices({ ...choices(), [harness]: source });
}

export const localAccountLabel = (source: LocalAccountSource): string =>
  source === "core" ? "Core accounts" : "Local login";
