import { jsonSignal } from "./storage";

/** Whose provider accounts a mission on this computer uses: Orb Core's (through Core's model
 * router, see docs/CREDENTIAL_OWNERSHIP.md) or this computer's own CLI login. */
export type LocalAccountSource = "core" | "local";

/** Harnesses `orb-locald` can point at Core's router. Antigravity cannot take a custom
 * endpoint, so it always uses this computer's Google sign-in. */
export const CORE_ACCOUNT_HARNESSES = ["claudecode", "codex", "opencode"] as const;

export const ANTIGRAVITY_LOCAL_ONLY =
  "Antigravity can't be pointed at Orb Core yet, so it uses this computer's Google sign-in.";

const validChoices = (value: unknown) =>
  !!value && typeof value === "object" && !Array.isArray(value) &&
  Object.values(value as Record<string, unknown>).every(v => v === "core" || v === "local");

/** Choice per harness for new missions on this computer; persisted per user. Defaults to the
 * local login, which is how local missions have always run. */
const [choices, setChoices] = jsonSignal<Record<string, LocalAccountSource>>("orb.localAccountSource", {}, validChoices);

export const supportsCoreAccounts = (harness?: string | null): boolean =>
  !!harness && (CORE_ACCOUNT_HARNESSES as readonly string[]).includes(harness);

export const localAccountSource = (harness?: string | null): LocalAccountSource =>
  supportsCoreAccounts(harness) && choices()[harness!] === "core" ? "core" : "local";

export function setLocalAccountSource(harness: string, source: LocalAccountSource): void {
  if (source === "core" && !supportsCoreAccounts(harness)) return;
  setChoices({ ...choices(), [harness]: source });
}

export const localAccountLabel = (source: LocalAccountSource): string =>
  source === "core" ? "Core accounts" : "Local login";
